use std::collections::HashSet;
use std::hash::Hash;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_model::chain;
use team_model::error::{Error, LeaseReason, LedgerReason};
use team_model::event::NewEvent;
use team_model::ids::Ts;
use team_model::lease::{Anchor, PROBE, Probe, RECORD, Reading, State, append_refusal};
use team_platform::{FileState, Platform};

use crate::fence::reading;
use crate::ledger::{self, Appended, Locked};
use crate::replay::{self, Replay, Report};

pub use team_model::lease::FENCE;

pub const THIS_MACHINE: &str = "this machine";

#[derive(Debug, Clone, PartialEq)]
pub struct Request {
    pub writer: String,
    pub event: NewEvent,
    pub wait: Option<Duration>,
    pub key: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Answer {
    pub appended: Appended,
    pub already: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Batch {
    pub writer: String,
    pub events: Vec<NewEvent>,
    pub wait: Option<Duration>,
    pub key: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Batched {
    pub appended: Vec<Appended>,
    pub already: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fenced {
    pub since: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unextended {
    pub anchor: Anchor,
    pub ledger: Anchor,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mark {
    pub lines: u64,
    pub chain_head: String,
    pub unextended: bool,
    pub replays: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cause {
    Outside,
    Stale,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Replayed {
    pub lines: u64,
    pub cause: Cause,
}

#[derive(Debug)]
pub struct Writer {
    home: PathBuf,
    lifecycle_from: Option<String>,
    replay: Replay,
    state: Option<FileState>,
    stale: bool,
    checked: Option<Anchor>,
    unextended: Option<Unextended>,
    replays: u64,
}

impl Writer {
    pub fn open(
        platform: &dyn Platform,
        home: &Path,
        lifecycle_from: Option<String>,
    ) -> Result<Writer, Error> {
        let mut writer = Writer {
            home: home.to_path_buf(),
            lifecycle_from,
            replay: Replay::empty(),
            state: None,
            stale: false,
            checked: None,
            unextended: None,
            replays: 0,
        };
        writer.replay_whole(platform)?;
        writer.checked = held_anchor(platform)?;
        writer.unextended = extending(platform, home, writer.checked.clone())?;
        if let Some(held) = &writer.unextended {
            tracing::warn!(
                "{}",
                Error::from(LeaseReason::LedgerNotExtending {
                    anchor: held.anchor.clone(),
                    ledger: held.ledger.clone(),
                    stealing: false,
                })
            );
        }
        Ok(writer)
    }

    #[must_use]
    pub fn unextended(&self) -> Option<&Unextended> {
        self.unextended.as_ref()
    }

    #[must_use]
    pub fn home(&self) -> &Path {
        &self.home
    }

    #[must_use]
    pub fn replay(&self) -> &Replay {
        &self.replay
    }

    #[must_use]
    pub fn mark(&self) -> Mark {
        Mark {
            lines: self.replay.report.total,
            chain_head: self.replay.prev.clone(),
            unextended: self.unextended.is_some(),
            replays: self.replays,
        }
    }

    pub fn refresh(&mut self, platform: &dyn Platform) -> Result<Option<Replayed>, Error> {
        let cause = if self.stale {
            Cause::Stale
        } else if platform.file_state(&self.ledger())? == self.state {
            return Ok(None);
        } else {
            Cause::Outside
        };
        self.replayed(platform, cause).map(Some)
    }

    fn replayed(&mut self, platform: &dyn Platform, cause: Cause) -> Result<Replayed, Error> {
        self.replay_whole(platform)?;
        let lines = self.replay.report.total;
        match cause {
            Cause::Outside => {
                tracing::info!("the ledger changed outside teamd: replayed {lines} lines");
            }
            Cause::Stale => {
                tracing::info!("the writer's own state was stale: replayed {lines} lines");
            }
        }
        Ok(Replayed { lines, cause })
    }

    pub fn append(&mut self, platform: &dyn Platform, request: &Request) -> Result<Answer, Error> {
        self.append_unless_gone(platform, request, &|| false)
    }

    pub fn append_unless_gone(
        &mut self,
        platform: &dyn Platform,
        request: &Request,
        gone: &dyn Fn() -> bool,
    ) -> Result<Answer, Error> {
        let batch = Batch {
            writer: request.writer.clone(),
            events: vec![request.event.clone()],
            wait: request.wait,
            key: request.key.clone(),
        };
        let Batched {
            mut appended,
            already,
        } = self.append_all_unless_gone(platform, &batch, gone)?;
        let appended = appended.pop().ok_or_else(|| {
            Error::from(LedgerReason::EventRefused(vec![
                "the append answered no line".to_owned(),
            ]))
        })?;
        Ok(Answer { appended, already })
    }

    pub fn append_all_unless_gone(
        &mut self,
        platform: &dyn Platform,
        batch: &Batch,
        gone: &dyn Fn() -> bool,
    ) -> Result<Batched, Error> {
        let mut objects = Vec::with_capacity(batch.events.len());
        for event in &batch.events {
            objects.push(ledger::contracted(event, &batch.writer)?);
        }
        if objects.is_empty() {
            return Ok(Batched {
                appended: Vec::new(),
                already: false,
            });
        }
        let locked = Locked::take(platform, &self.home, batch.wait, gone)?;
        holding(platform)?;
        self.catch_up(platform, &locked)?;
        self.hold_unextended(platform)?;
        if let Some(held) = batch.key.as_ref().and_then(|key| self.replay.keys.get(key)) {
            return Ok(Batched {
                appended: vec![held.clone()],
                already: true,
            });
        }
        let warnings = ledger::lifecycle_warnings(
            &self.replay.lifecycles,
            &batch.writer,
            &objects,
            self.lifecycle_from.as_deref(),
        )?;
        if gone() {
            return Err(Error::from(LedgerReason::CallerGone));
        }
        let written = locked.write(
            platform,
            &batch.events,
            warnings,
            &batch.writer,
            self.replay.prev.clone(),
        )?;
        self.settle(platform.file_state(&self.ledger()), &written.lines);
        if let (Some(key), Some(first)) = (&batch.key, written.appended.first()) {
            self.replay
                .keys
                .entry(key.clone())
                .or_insert_with(|| first.clone());
        }
        Ok(Batched {
            appended: written.appended,
            already: false,
        })
    }

    fn catch_up(&mut self, platform: &dyn Platform, locked: &Locked) -> Result<(), Error> {
        if self.refresh(platform)?.is_none() && locked.tail_head(platform)? != self.replay.prev {
            self.stale = true;
            self.replayed(platform, Cause::Outside)?;
        }
        Ok(())
    }

    fn settle(&mut self, state: Result<Option<FileState>, Error>, lines: &[String]) {
        if let Err(error) = state.and_then(|state| self.fold_written(state, lines)) {
            tracing::warn!("the ledger lines were written but not folded in: {error}");
            self.stale = true;
        }
    }

    fn fold_written(&mut self, state: Option<FileState>, lines: &[String]) -> Result<(), Error> {
        for line in lines {
            self.replay.fold_line(line.as_bytes())?;
            self.replay.prev = chain::sha256_hex(line.as_bytes());
        }
        self.state = state;
        Ok(())
    }

    fn ledger(&self) -> PathBuf {
        ledger::ledger_path(&self.home)
    }

    fn hold_unextended(&mut self, platform: &dyn Platform) -> Result<(), Error> {
        let anchor = held_anchor(platform)?;
        if self.unextended.is_none() && anchor == self.checked {
            return Ok(());
        }
        let was = self.unextended.is_some();
        self.unextended = extending(platform, &self.home, anchor.clone())?;
        self.checked = anchor;
        match &self.unextended {
            None => {
                if was {
                    tracing::info!("the ledger extends the lease's anchor: appends pass");
                }
                Ok(())
            }
            Some(held) => {
                let refusal = Error::from(LeaseReason::LedgerNotExtending {
                    anchor: held.anchor.clone(),
                    ledger: held.ledger.clone(),
                    stealing: false,
                });
                if !was {
                    tracing::warn!("{refusal}");
                }
                Err(refusal)
            }
        }
    }

    fn replay_whole(&mut self, platform: &dyn Platform) -> Result<(), Error> {
        let state = platform.file_state(&self.ledger())?;
        let ledger = platform.read(&self.ledger())?.unwrap_or_default();
        let mut replayed = replay::replay(&ledger)?;
        for (key, appended) in self.replay.keys.drain() {
            replayed.keys.entry(key).or_insert(appended);
        }
        warn_of_new_breaks_and_unreadable(&self.replay.report, &replayed.report);
        self.replay = replayed;
        self.state = state;
        self.stale = false;
        self.checked = None;
        self.replays += 1;
        Ok(())
    }
}

fn warn_of_new_breaks_and_unreadable(held: &Report, found: &Report) {
    for broken in not_held(&held.breaks, &found.breaks) {
        tracing::warn!("line {} breaks the chain: {}", broken.line, broken.problem);
    }
    for skipped in not_held(&held.unreadable, &found.unreadable) {
        tracing::warn!("line {} is unreadable: {}", skipped.line, skipped.problem);
    }
}

fn not_held<'found, T: Eq + Hash>(
    held: &'found [T],
    found: &'found [T],
) -> impl Iterator<Item = &'found T> {
    let held: HashSet<&T> = held.iter().collect();
    found.iter().filter(move |item| !held.contains(item))
}

pub fn unextended(platform: &dyn Platform, home: &Path) -> Result<Option<Unextended>, Error> {
    extending(platform, home, held_anchor(platform)?)
}

fn held_anchor(platform: &dyn Platform) -> Result<Option<Anchor>, Error> {
    let Ok(machine) = platform.machine() else {
        return Ok(None);
    };
    let probe = platform.read(&platform.state_dir().join(PROBE))?;
    Ok(Reading::<Probe>::of(probe.as_deref())
        .read()
        .and_then(|probe| probe.lease.clone())
        .filter(|lease| lease.state == State::Held && lease.holder.as_deref() == Some(&machine))
        .map(|lease| lease.anchor_or_unanchored()))
}

fn extending(
    platform: &dyn Platform,
    home: &Path,
    anchor: Option<Anchor>,
) -> Result<Option<Unextended>, Error> {
    let Some(anchor) = anchor else {
        return Ok(None);
    };
    let bytes = platform
        .read(&ledger::ledger_path(home))?
        .unwrap_or_default();
    if anchor.extends(&bytes) {
        return Ok(None);
    }
    Ok(Some(Unextended {
        anchor,
        ledger: Anchor::of(&bytes),
    }))
}

pub fn holding(platform: &dyn Platform) -> Result<(), Error> {
    let machine = platform.machine().ok();
    let name = || machine.clone().unwrap_or_else(|| THIS_MACHINE.to_owned());
    if let Some(fence) = fenced(platform)? {
        return Err(Error::from(LeaseReason::MachineFenced {
            machine: name(),
            since: fence.since,
        }));
    }
    let directory = platform.state_dir();
    let record = reading(platform, &directory.join(RECORD));
    let probe = reading(platform, &directory.join(PROBE));
    match append_refusal(machine.as_deref(), &record, &probe, &directory) {
        None => Ok(()),
        Some(why) => Err(Error::from(LeaseReason::AppendWithoutLease {
            machine: name(),
            why,
        })),
    }
}

pub fn fenced(platform: &dyn Platform) -> Result<Option<Fenced>, Error> {
    let path = platform.state_dir().join(FENCE);
    let Some(mark) = platform.file_state(&path)? else {
        return Ok(None);
    };
    let since = platform
        .read(&path)
        .ok()
        .flatten()
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
        .and_then(|value| {
            value
                .get("since")
                .and_then(Value::as_str)
                .map(str::to_owned)
        })
        .unwrap_or_else(|| Ts::at(mark.modified).to_string());
    Ok(Some(Fenced { since }))
}

#[cfg(test)]
mod tests {
    use std::fs;

    use team_model::lifecycle::TABLE;
    use team_platform::fake::FakePlatform;
    use tempfile::TempDir;

    use super::*;

    #[test]
    fn a_state_that_cannot_be_read_after_the_write_leaves_the_writer_stale() {
        let root = TempDir::new().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("the fake platform");
        let from = TABLE.lifecycle_from.map(str::to_owned);
        let mut writer = Writer::open(&platform, root.path(), from).expect("the writer");
        let line = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":1,"v":2,"prev":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}"#;
        fs::write(writer.ledger(), format!("{line}\n")).expect("the written line");
        platform.fail_next_file_state();
        writer.settle(platform.file_state(&writer.ledger()), &[line.to_owned()]);
        assert!(writer.stale);
        assert_eq!(writer.replay().report.total, 0);
        assert_eq!(
            writer.refresh(&platform).expect("the refresh"),
            Some(Replayed {
                lines: 1,
                cause: Cause::Stale
            })
        );
        assert!(!writer.stale);
    }
}
