use std::fs;
use std::io;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use serde_json::Value;
use team_model::chain;
use team_model::error::{Error, FileAction, Reason};
use team_model::ids::Ts;
use team_model::lease::{Anchor, PROBE, Probe, Reading, State};
use team_platform::Platform;

use crate::ledger::{self, Appended, chained_line, one_object};
use crate::replay::{self, Replay};

pub use team_model::lease::FENCE;

pub const THIS_MACHINE: &str = "this machine";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    pub writer: String,
    pub event: String,
    pub wait: Option<Duration>,
    pub key: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Answer {
    pub appended: Appended,
    pub already: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Batch {
    pub writer: String,
    pub events: Vec<String>,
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct FileState {
    device: u64,
    inode: u64,
    length: u64,
    modified: Option<SystemTime>,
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
        };
        writer.replay_whole(platform)?;
        writer.checked = held_anchor(platform)?;
        writer.unextended = extending(platform, home, writer.checked.clone())?;
        if let Some(held) = &writer.unextended {
            tracing::warn!(
                "{}",
                Error::refused(Reason::LedgerNotExtending {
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

    pub fn refresh(&mut self, platform: &dyn Platform) -> Result<Option<u64>, Error> {
        if !self.stale && file_state(&self.ledger())? == self.state {
            return Ok(None);
        }
        self.replay_whole(platform)?;
        let total = self.replay.report.total;
        tracing::info!("the ledger changed outside teamd: replayed {total} lines");
        Ok(Some(total))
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
        let appended = appended
            .pop()
            .ok_or_else(|| Error::refused(Reason::NotAJsonObject(request.event.clone())))?;
        Ok(Answer { appended, already })
    }

    pub fn append_all_unless_gone(
        &mut self,
        platform: &dyn Platform,
        batch: &Batch,
        gone: &dyn Fn() -> bool,
    ) -> Result<Batched, Error> {
        if let Some(fence) = fenced(platform)? {
            let machine = platform
                .machine()
                .unwrap_or_else(|_| THIS_MACHINE.to_owned());
            return Err(Error::refused(Reason::MachineFenced {
                machine,
                since: fence.since,
            }));
        }
        self.hold_unextended(platform)?;
        self.refresh(platform)?;
        if let Some(held) = batch.key.as_ref().and_then(|key| self.replay.keys.get(key)) {
            return Ok(Batched {
                appended: vec![held.clone()],
                already: true,
            });
        }
        let mut prev = self.replay.prev.clone();
        let mut lines = Vec::with_capacity(batch.events.len());
        for event in &batch.events {
            let line = chained_line(one_object(event)?, prev);
            prev = chain::sha256_hex(line.as_bytes());
            lines.push(line);
        }
        let before = self.state;
        let events: Vec<&str> = batch.events.iter().map(String::as_str).collect();
        let appended = ledger::append_all_unless_gone(
            platform,
            &self.home,
            &batch.writer,
            &events,
            batch.wait,
            self.lifecycle_from.as_deref(),
            gone,
        )?;
        if let Err(error) = self.fold_in(platform, before, &lines) {
            tracing::warn!("the ledger lines were written but not folded in: {error}");
            self.stale = true;
        }
        if let (Some(key), Some(first)) = (&batch.key, appended.first()) {
            self.replay
                .keys
                .entry(key.clone())
                .or_insert_with(|| first.clone());
        }
        Ok(Batched {
            appended,
            already: false,
        })
    }

    fn fold_in(
        &mut self,
        platform: &dyn Platform,
        before: Option<FileState>,
        lines: &[String],
    ) -> Result<(), Error> {
        let after = file_state(&self.ledger())?;
        if self.wrote_only(platform, before, after, lines)? {
            for line in lines {
                self.replay.fold_line(line.as_bytes())?;
                self.replay.prev = chain::sha256_hex(line.as_bytes());
            }
            self.state = after;
        } else {
            self.refresh(platform)?;
        }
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
        self.checked = anchor.clone();
        self.unextended = extending(platform, &self.home, anchor)?;
        match &self.unextended {
            None => {
                if was {
                    tracing::info!("the ledger extends the lease's anchor: appends pass");
                }
                Ok(())
            }
            Some(held) => {
                let refusal = Error::refused(Reason::LedgerNotExtending {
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

    fn wrote_only(
        &self,
        platform: &dyn Platform,
        before: Option<FileState>,
        after: Option<FileState>,
        lines: &[String],
    ) -> Result<bool, Error> {
        let Some(after) = after else {
            return Ok(false);
        };
        let mut joined = Vec::with_capacity(lines.iter().map(|line| line.len() + 1).sum());
        for line in lines {
            joined.extend_from_slice(line.as_bytes());
            joined.push(b'\n');
        }
        let written = joined.len() as u64;
        let same_file = before
            .is_none_or(|before| before.device == after.device && before.inode == after.inode);
        let length = before.map_or(0, |before| before.length) + written;
        if !same_file || after.length != length {
            return Ok(false);
        }
        let tail = platform.read_tail(&self.ledger(), written)?;
        Ok(tail.is_some_and(|tail| tail == joined))
    }

    fn replay_whole(&mut self, platform: &dyn Platform) -> Result<(), Error> {
        let state = file_state(&self.ledger())?;
        let ledger = platform.read(&self.ledger())?.unwrap_or_default();
        let mut replayed = replay::replay(&ledger)?;
        for (key, appended) in self.replay.keys.drain() {
            replayed.keys.entry(key).or_insert(appended);
        }
        self.replay = replayed;
        self.state = state;
        self.stale = false;
        Ok(())
    }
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

fn file_state(path: &Path) -> Result<Option<FileState>, Error> {
    match fs::metadata(path) {
        Ok(metadata) => Ok(Some(FileState {
            device: metadata.dev(),
            inode: metadata.ino(),
            length: metadata.len(),
            modified: metadata.modified().ok(),
        })),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(unreadable(path, &error)),
    }
}

fn unreadable(path: &Path, error: &io::Error) -> Error {
    Error::unavailable(Reason::PathUnavailable {
        action: FileAction::Read,
        path: path.to_path_buf(),
        cause: error.to_string(),
    })
}

pub fn fenced(platform: &dyn Platform) -> Result<Option<Fenced>, Error> {
    let path = platform.state_dir().join(FENCE);
    let modified = match fs::metadata(&path) {
        Ok(metadata) => metadata
            .modified()
            .map_err(|error| unreadable(&path, &error))?,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(unreadable(&path, &error)),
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
        .unwrap_or_else(|| Ts::at(modified).to_string());
    Ok(Some(Fenced { since }))
}
