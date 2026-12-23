use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

use serde::Serialize;
use team_clock::Clock;
use team_harness::harness::Harness;
use team_harness::listing::SessionListing;
use team_model::error::{Error, FileAction, LeaseReason, PlatformReason, Reason};
use team_model::lease::{
    self as model, Accepted, Ask, Fenced, Lease, LeaseView, LocalLease, LocalRecords, Offline,
    Outcome, Probe, Reading, Seen, Time, Typed,
};
use team_platform::files::unavailable;
use team_platform::{Platform, ProcessSpec, Stdio};
use team_vcs::types::{Record, RecordRead, RecordWrite};
use team_vcs::vcs::Vcs;

use crate::ledger::LEDGER;
use crate::writer::FENCE;

pub use team_model::lease::{LOCK, OFFLINE, PROBE, RECORD};
pub const REMOTE: &str = "origin";
pub const BRANCH: &str = "lease";
pub const LOCK_WAIT: Duration = Duration::from_secs(120);
pub const ATTEMPTS: u32 = 10;
pub const PAUSE: Duration = Duration::from_millis(200);
pub const LIMIT: Duration = Duration::from_secs(60);

const UNCHANGED: &str = "nothing changed";
const UNANSWERED: &str =
    "the lease may or may not have changed; run team lease status once GitHub answers";
const UNCONFIRMED: &str = "showing the last known lease, unconfirmed";

#[derive(Clone, Copy)]
pub struct Ports<'a> {
    pub platform: &'a dyn Platform,
    pub vcs: &'a dyn Vcs,
    pub clock: &'a dyn Clock,
    pub harness: &'a dyn Harness,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Place {
    pub home: PathBuf,
    pub machine: String,
    pub code: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Done {
    Written {
        done: String,
        accepted: Option<Box<Accepted>>,
    },
    Nothing(String),
    Ask {
        ask: Ask,
        prompt: String,
        fenced_now: Option<String>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Shown {
    pub view: LeaseView,
    pub unconfirmed: Option<Error>,
    pub fenced_now: Option<String>,
}

enum Read {
    Origin { tip: String, lease: Lease },
    Unreachable(String),
    LoginRefused(String),
}

pub struct Leases<'a> {
    ports: Ports<'a>,
    place: Place,
    lock_wait: Duration,
    attempts: u32,
    pause: Duration,
    limit: Duration,
}

impl<'a> Leases<'a> {
    #[must_use]
    pub fn new(ports: Ports<'a>, place: Place) -> Self {
        Self {
            ports,
            place,
            lock_wait: LOCK_WAIT,
            attempts: ATTEMPTS,
            pause: PAUSE,
            limit: LIMIT,
        }
    }

    #[must_use]
    pub fn with_lock_wait(mut self, wait: Duration) -> Self {
        self.lock_wait = wait;
        self
    }

    #[must_use]
    pub fn with_attempts(mut self, attempts: u32, pause: Duration) -> Self {
        self.attempts = attempts.max(1);
        self.pause = pause;
        self
    }

    pub fn status(&self) -> Result<Shown, Error> {
        let _lock = self.lock()?;
        let offline = self.offline()?;
        let (lease, unconfirmed) = self.newest()?;
        let mut seen = self.seen(lease)?;
        let mut fenced_now = None;
        if unconfirmed.is_none()
            && seen.fenced.is_none()
            && seen.lost()
            && let Outcome::Fence { fenced, seen: held } = model::fence_of(&seen)
        {
            let fence = Error::from(LeaseReason::LeaseLostFenced {
                machine: self.place.machine.clone(),
                seen: held,
                outcome: self.fence(&fenced)?,
            });
            fenced_now = Some(fence.to_string());
            seen.fenced = Some(fenced);
        }
        Ok(Shown {
            view: LeaseView::of(&seen, offline.as_ref(), unconfirmed.is_none()),
            unconfirmed,
            fenced_now,
        })
    }

    pub fn held_by_no_other(&self, does: &str) -> Result<(), Error> {
        let _lock = self.lock()?;
        let (lease, _) = self.newest()?;
        match lease.holder {
            Some(holder) if holder != self.place.machine => {
                Err(Error::from(LeaseReason::LeaseRefusalLost {
                    machine: self.place.machine.clone(),
                    holder,
                    state: lease.state.name().to_owned(),
                    epoch: lease.epoch,
                    does: does.to_owned(),
                }))
            }
            _ => Ok(()),
        }
    }

    fn newest(&self) -> Result<(Lease, Option<Error>), Error> {
        Ok(match self.read()? {
            Read::Origin { lease, .. } => (lease, None),
            answer @ (Read::Unreachable(_) | Read::LoginRefused(_)) => (
                self.last_known()?.unwrap_or_else(Lease::released),
                Some(unanswered(answer, UNCONFIRMED)),
            ),
        })
    }

    pub fn check(&self) -> Result<String, Error> {
        match self.run(model::observe)? {
            Done::Nothing(text)
            | Done::Ask { prompt: text, .. }
            | Done::Written { done: text, .. } => Ok(text),
        }
    }

    pub fn take(&self) -> Result<Done, Error> {
        let ledger = self.ledger_on_disk()?;
        self.run(|seen| model::take(seen, &ledger))
    }

    pub fn steal(&self, typed: Option<&Typed>) -> Result<Done, Error> {
        let ledger = self.ledger_on_disk()?;
        self.run(|seen| model::steal(seen, &ledger, typed))
    }

    pub fn renew(&self) -> Result<Done, Error> {
        self.run(model::renew)
    }

    pub fn release(&self, anchor_at: Option<&str>) -> Result<Done, Error> {
        let Some(commit) = anchor_at else {
            return self.run(|seen| model::release(seen, None));
        };
        let ledger = self.ledger_at(commit)?;
        self.run(|seen| model::release(seen, Some((commit, &ledger))))
    }

    pub fn anchor(&self, commit: &str) -> Result<Done, Error> {
        let ledger = self.ledger_at(commit)?;
        self.run(|seen| model::anchor(seen, commit, &ledger))
    }

    pub fn accept_ledger(&self, typed: Option<&str>) -> Result<Done, Error> {
        let ledger = self.ledger_on_disk()?;
        self.run(|seen| match typed {
            None => model::accept_ledger_ask(seen, &ledger),
            Some(typed) => model::accept_ledger(seen, &ledger, typed),
        })
    }

    pub fn steal_accepting(
        &self,
        holder: Option<&Typed>,
        lines: Option<&str>,
    ) -> Result<Done, Error> {
        let ledger = self.ledger_on_disk()?;
        self.run(|seen| model::steal_accepting(seen, &ledger, holder, lines))
    }

    pub fn probe(&self) -> Result<Done, Error> {
        self.run(model::observe)
    }

    pub fn watch(&self) -> Result<Done, Error> {
        self.run(|seen| match &seen.fenced {
            Some(fenced) => Ok(Outcome::Nothing(format!(
                "fenced since {}, so the watch fences nothing more",
                fenced.since
            ))),
            None => model::watch(seen),
        })
    }

    fn run(&self, decide: impl Fn(&Seen) -> Result<Outcome, Error>) -> Result<Done, Error> {
        let _lock = self.lock()?;
        let mut last = String::new();
        for attempt in 1..=self.attempts {
            let (tip, lease) = match self.read()? {
                Read::Origin { tip, lease } => (tip, lease),
                answer @ (Read::Unreachable(_) | Read::LoginRefused(_)) => {
                    return Err(unanswered(answer, UNCHANGED));
                }
            };
            let seen = self.seen(lease)?;
            match decide(&seen)? {
                Outcome::Write {
                    lease,
                    message,
                    done,
                    accepted,
                } => match self.write(&tip, &lease, &message)? {
                    RecordWrite::Written(commit) => {
                        self.written(&lease, &commit, seen.now)?;
                        return Ok(Done::Written { done, accepted });
                    }
                    RecordWrite::Rejected(reason) => last = reason,
                    RecordWrite::Unreachable(reason) => {
                        return Err(unreachable(reason, UNANSWERED));
                    }
                    RecordWrite::LoginRefused(reason) => {
                        return Err(refused_login(reason, UNANSWERED));
                    }
                },
                Outcome::Nothing(text) => return Ok(Done::Nothing(text)),
                Outcome::Ask(ask) => {
                    return Ok(Done::Ask {
                        prompt: ask.prompt(),
                        ask,
                        fenced_now: None,
                    });
                }
                Outcome::FenceAndAsk {
                    fenced,
                    seen: held,
                    ask,
                } => {
                    let fence = Error::from(LeaseReason::LeaseLostFenced {
                        machine: self.place.machine.clone(),
                        seen: held,
                        outcome: self.fence(&fenced)?,
                    });
                    let fence = fence.to_string();
                    return Ok(Done::Ask {
                        prompt: format!("{fence}\n{}", ask.prompt()),
                        ask,
                        fenced_now: Some(fence),
                    });
                }
                Outcome::Fence { fenced, seen: held } => {
                    return Err(Error::from(LeaseReason::LeaseLostFenced {
                        machine: self.place.machine.clone(),
                        seen: held,
                        outcome: self.fence(&fenced)?,
                    }));
                }
            }
            if attempt < self.attempts {
                self.pause();
            }
        }
        Err(Error::from(LeaseReason::LeaseMoved {
            attempts: self.attempts,
            last,
        }))
    }

    fn state(&self, name: &str) -> PathBuf {
        self.ports.platform.state_dir().join(name)
    }

    fn lock(&self) -> Result<team_platform::LockGuard, Error> {
        let directory = self.ports.platform.state_dir();
        self.ports.platform.create_dir_all(&directory)?;
        let path = directory.join(LOCK);
        self.ports
            .platform
            .lock_exclusive(&path, Some(self.lock_wait))
            .map_err(|error| match error {
                Error {
                    reason: Reason::Platform(PlatformReason::LockWaitExpired { path, wait }),
                    ..
                } => Error::from(LeaseReason::LeaseLockHeld { path, wait }),
                other => other,
            })
    }

    fn now(&self) -> Time {
        Time::from_seconds(self.ports.clock.now().as_second())
    }

    fn pause(&self) {
        let now = self.ports.clock.now();
        if let Ok(at) = now.saturating_add(self.pause) {
            self.ports.clock.sleep_until(at);
        }
    }

    fn read(&self) -> Result<Read, Error> {
        let answer = self
            .ports
            .vcs
            .read_record(&self.place.home, REMOTE, BRANCH, RECORD)?;
        let last = self.last_probe();
        let probed = |reachable: bool, tip: Option<String>, lease: Option<Lease>| {
            let probe = Probe {
                checked_at: self.now().iso(),
                reachable,
                tip,
                lease,
                unchanged_seconds: 0,
            };
            self.write_probe(&probe.counted_from(last.as_ref().ok().and_then(Option::as_ref)))
        };
        let refused = matches!(answer, RecordRead::LoginRefused(_));
        let (tip, lease) = match answer {
            RecordRead::Unreachable(reason) | RecordRead::LoginRefused(reason) => {
                let (tip, lease) = last
                    .clone()?
                    .map_or((None, None), |probe| (probe.tip, probe.lease));
                probed(false, tip, lease)?;
                return Ok(if refused {
                    Read::LoginRefused(reason)
                } else {
                    Read::Unreachable(reason)
                });
            }
            RecordRead::NoRemote => {
                return Err(Error::from(LeaseReason::LeaseNoRemote(
                    self.place.home.clone(),
                )));
            }
            RecordRead::Absent => (String::new(), Lease::released()),
            RecordRead::Found { tip, bytes } => match Lease::parse(&tip, &bytes) {
                Ok(lease) => (tip, lease),
                Err(error) => {
                    probed(true, Some(tip), None)?;
                    return Err(error);
                }
            },
        };
        probed(
            true,
            Some(tip.clone()).filter(|tip| !tip.is_empty()),
            Some(lease.clone()),
        )?;
        Ok(Read::Origin { tip, lease })
    }

    fn write(&self, tip: &str, lease: &Lease, message: &str) -> Result<RecordWrite, Error> {
        let bytes = line(lease, true, Path::new(RECORD))?;
        self.ports.vcs.write_record(
            &self.place.home,
            REMOTE,
            BRANCH,
            Record {
                file: RECORD,
                bytes: &bytes,
                parent: Some(tip).filter(|tip| !tip.is_empty()),
                message,
            },
        )
    }

    fn written(&self, lease: &Lease, commit: &str, now: Time) -> Result<(), Error> {
        let path = self.state(RECORD);
        let record = line(&LocalLease::of(lease, commit, now), false, &path)?;
        self.ports.platform.replace_atomically(&path, &record)?;
        self.write_probe(&Probe {
            checked_at: now.iso(),
            reachable: true,
            tip: Some(commit.to_owned()),
            lease: Some(lease.clone()),
            unchanged_seconds: 0,
        })?;
        self.ports.platform.remove(&self.state(FENCE))
    }

    fn records(&self) -> Result<LocalRecords, Error> {
        let now = self.now();
        let stamped = |name: &str| -> Result<Option<(Vec<u8>, Time)>, Error> {
            let path = self.state(name);
            let platform = self.ports.platform;
            Ok(platform
                .read(&path)?
                .map(|bytes| (bytes, modified(platform, &path).unwrap_or(now))))
        };
        Ok(LocalRecords {
            record: self.ports.platform.read(&self.state(RECORD))?,
            probe: self.ports.platform.read(&self.state(PROBE))?,
            fenced: stamped(FENCE)?,
            offline: stamped(OFFLINE)?,
        })
    }

    fn seen(&self, lease: Lease) -> Result<Seen, Error> {
        Ok(self.records()?.seen(&self.place.machine, self.now(), lease))
    }

    fn offline(&self) -> Result<Option<Offline>, Error> {
        Ok(self.records()?.offline())
    }

    fn last_probe(&self) -> Result<Option<Probe>, Error> {
        Ok(
            Reading::<Probe>::of(self.ports.platform.read(&self.state(PROBE))?.as_deref())
                .read()
                .cloned(),
        )
    }

    fn last_known(&self) -> Result<Option<Lease>, Error> {
        Ok(self.records()?.last_known_lease())
    }

    fn write_probe(&self, probe: &Probe) -> Result<(), Error> {
        let path = self.state(PROBE);
        let bytes = line(probe, false, &path)?;
        self.ports.platform.replace_atomically(&path, &bytes)
    }

    fn ledger_on_disk(&self) -> Result<Vec<u8>, Error> {
        Ok(self
            .ports
            .platform
            .read(&self.place.home.join(LEDGER))?
            .unwrap_or_default())
    }

    fn ledger_at(&self, commit: &str) -> Result<Vec<u8>, Error> {
        self.ports.vcs.file_at(&self.place.home, commit, LEDGER)
    }

    fn fence(&self, fenced: &Fenced) -> Result<String, Error> {
        let path = self.state(FENCE);
        let bytes = line(fenced, false, &path)?;
        self.ports.platform.replace_atomically(&path, &bytes)?;
        let mut problems = Vec::new();
        let sessions = self.live_sessions(&mut problems);
        let mut stopped = Vec::new();
        for (id, name) in sessions.iter().filter_map(team_session) {
            if let Some(task) = name.strip_suffix("-ops").filter(|task| ops_task(task)) {
                match self.script("team-ops-end", &[task]) {
                    Ok(_) => {
                        stopped.push(format!("{name} ({id}, ended by team-ops-end)"));
                        continue;
                    }
                    Err(said) => problems.push(format!(
                        "could not end {name} ({id}) with team-ops-end ({}), so its transcript is kept: run team-ops-end {task}",
                        said.unwrap_or_else(|| "it failed".to_owned())
                    )),
                }
            }
            match self.ports.harness.stop(&id, self.limit) {
                Ok(()) => stopped.push(format!("{name} ({id})")),
                Err(error) => problems.push(format!(
                    "could not stop {name} ({id}): {}",
                    first_line(&error.to_string()).unwrap_or("claude stop failed")
                )),
            }
        }
        let mut outcome = if stopped.is_empty() {
            "no team session was live".to_owned()
        } else {
            format!("stopped {}", stopped.join(", "))
        };
        match self.script("team-timers", &["disable"]) {
            Ok(out) => {
                outcome.push_str("; ");
                outcome.push_str(out.trim());
            }
            Err(said) => problems.push(format!(
                "could not disable the heartbeat ({}); run team-timers disable",
                said.unwrap_or_else(|| "team-timers disable failed".to_owned())
            )),
        }
        for problem in problems {
            outcome.push_str("; ");
            outcome.push_str(&problem);
        }
        Ok(outcome)
    }

    fn live_sessions(&self, problems: &mut Vec<String>) -> Vec<SessionListing> {
        let harness = self.ports.harness;
        if let Ok(all) = harness.list(true, self.limit) {
            return all.into_iter().filter(SessionListing::is_live).collect();
        }
        if let Ok(live) = harness.list(false, self.limit) {
            problems.push("could not read the session list with --all (claude agents --json --all), so a session whose turn is done may still run: stop it with claude stop <id>".to_owned());
            return live;
        }
        problems.push(
            "could not read the live session list (claude agents --json), so no session was stopped"
                .to_owned(),
        );
        Vec::new()
    }

    fn script(&self, name: &str, args: &[&str]) -> Result<String, Option<String>> {
        let mut spec = ProcessSpec::new(self.place.code.join("bin").join(name)).args(args);
        spec.environment
            .push(("TEAM_HOME".into(), self.place.home.clone().into_os_string()));
        spec.stdout = Stdio::Capture;
        spec.stderr = Stdio::Capture;
        let platform = self.ports.platform;
        let finished = platform
            .spawn(&spec)
            .and_then(|child| platform.finish(child, Some(self.limit)))
            .map_err(|error| first_line(&error.to_string()).map(str::to_owned))?;
        if finished.status.is_some_and(|status| status.success()) {
            Ok(finished.stdout)
        } else {
            Err(first_line(&finished.stderr).map(str::to_owned))
        }
    }
}

fn team_session(session: &SessionListing) -> Option<(String, String)> {
    let name = session.name.clone()?;
    if !(name == "coordinator" || name == "assistant" || role_session(&name)) {
        return None;
    }
    let id = session.id.clone().unwrap_or_else(|| {
        session
            .session_id
            .as_deref()
            .unwrap_or_default()
            .chars()
            .take(8)
            .collect()
    });
    Some((id, name))
}

fn ops_task(task: &str) -> bool {
    task.strip_prefix('T').is_some_and(|digits| {
        !digits.is_empty() && digits.bytes().all(|byte| byte.is_ascii_digit())
    })
}

fn role_session(name: &str) -> bool {
    let Some((task, role)) = name.split_once('-') else {
        return false;
    };
    let mut role = role.bytes();
    ops_task(task)
        && role.next().is_some_and(|first| first.is_ascii_lowercase())
        && role.all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
}

fn first_line(text: &str) -> Option<&str> {
    text.lines().find(|line| !line.is_empty())
}

fn unreachable(reason: String, what: &str) -> Error {
    Error::from(LeaseReason::GithubUnreachable {
        reason,
        what: what.to_owned(),
    })
}

fn refused_login(reason: String, what: &str) -> Error {
    Error::from(LeaseReason::RecordsLoginRefused {
        reason,
        what: what.to_owned(),
    })
}

fn unanswered(answer: Read, what: &str) -> Error {
    match answer {
        Read::LoginRefused(reason) => refused_login(reason, what),
        Read::Unreachable(reason) => unreachable(reason, what),
        Read::Origin { .. } => unreachable(String::new(), what),
    }
}

fn line(value: &impl Serialize, pretty: bool, path: &Path) -> Result<Vec<u8>, Error> {
    let written = if pretty {
        serde_json::to_vec_pretty(value)
    } else {
        serde_json::to_vec(value)
    };
    let mut bytes = written
        .map_err(|error| unavailable(FileAction::Replace, path, &io::Error::other(error)))?;
    bytes.push(b'\n');
    Ok(bytes)
}

fn modified(platform: &dyn Platform, path: &Path) -> Option<Time> {
    let at = platform.file_state(path).ok()??.modified;
    let seconds = at.duration_since(UNIX_EPOCH).ok()?.as_secs();
    i64::try_from(seconds).ok().map(Time::from_seconds)
}
