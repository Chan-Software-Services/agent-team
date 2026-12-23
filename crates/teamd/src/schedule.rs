use std::collections::HashMap;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::ExitStatus;
use std::time::Duration;

use team_api::wire::ScheduleStatus;
use team_clock::Timestamp;
use team_core::effects::{self, Claim, Settle};
use team_core::notice::{self, FAILED_SETTLES, Notice};
use team_core::sessions::COORDINATOR;
use team_harness::harness::Harness;
use team_harness::listing::SessionListing;
use team_model::effect::Effects;
use team_model::error::Error;
use team_platform::{Child, Platform, ProcessSpec, Stdio};

pub const JOB: &str = "agent-team-teamd";
pub const ENABLED: &str = "heartbeat-enabled";
const HEALTH: &str = "health.json";
const RUN: &str = "heartbeat-run.json";
const PERIOD_SECONDS: i64 = 300;
const UNREAD_LIMIT_SECONDS: i64 = PERIOD_SECONDS;
const POLL: Duration = Duration::from_secs(1);
const SIGNALLED: i32 = 128;
const SEND_LIMIT: Duration = Duration::from_secs(10);

enum Run {
    Spawned(Child),
    Adopted {
        pid: u32,
        process_started: String,
        confirmed: bool,
        unread_since: Option<Timestamp>,
    },
}

struct Running {
    run: Run,
    start: Timestamp,
}

impl Running {
    fn caller(&self) -> Option<u32> {
        match &self.run {
            Run::Spawned(child) => Some(child.id()),
            Run::Adopted { pid, confirmed, .. } => confirmed.then_some(*pid),
        }
    }
}

#[derive(Debug)]
pub struct Ticked {
    pub lines: Vec<String>,
    pub beat: bool,
}

pub struct Scheduler {
    program: PathBuf,
    next_mark: Timestamp,
    running: Option<Running>,
    last_run: Option<Timestamp>,
    last_exit: Option<i32>,
}

fn text(at: Timestamp) -> String {
    format!("{at:.0}")
}

fn mark_after(now: Timestamp) -> Timestamp {
    let seconds = now.as_second().div_euclid(PERIOD_SECONDS) * PERIOD_SECONDS + PERIOD_SECONDS;
    Timestamp::from_second(seconds).unwrap_or(Timestamp::MAX)
}

fn exit_code(status: ExitStatus) -> i32 {
    status
        .code()
        .or_else(|| status.signal().map(|signal| SIGNALLED + signal))
        .unwrap_or(SIGNALLED)
}

fn enabled(platform: &dyn Platform) -> bool {
    platform
        .read(&platform.state_dir().join(ENABLED))
        .is_ok_and(|flag| flag.is_some())
}

fn health_last_run(platform: &dyn Platform) -> Option<Timestamp> {
    let bytes = platform
        .read(&platform.state_dir().join(HEALTH))
        .ok()
        .flatten()?;
    let record: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    record
        .pointer("/last_run/start")
        .and_then(serde_json::Value::as_str)
        .and_then(|start| start.parse().ok())
}

fn noted_run(platform: &dyn Platform) -> Option<(u32, String, Timestamp)> {
    let bytes = platform
        .read(&platform.state_dir().join(RUN))
        .ok()
        .flatten()?;
    let record: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    let field = |name: &str| record.get(name).and_then(serde_json::Value::as_str);
    let pid = record.get("pid").and_then(serde_json::Value::as_u64)?;
    Some((
        u32::try_from(pid).ok()?,
        field("process_started")?.to_owned(),
        field("start")?.parse().ok()?,
    ))
}

fn note_run(platform: &dyn Platform, pid: u32, start: Timestamp) -> Result<(), Error> {
    let Some(process_started) = platform.process_started(pid)? else {
        return Ok(());
    };
    let record = serde_json::json!({
        "pid": pid,
        "process_started": process_started,
        "start": text(start),
    });
    platform.replace_atomically(
        &platform.state_dir().join(RUN),
        record.to_string().as_bytes(),
    )
}

fn not_looked_for(start: Timestamp, error: &Error) -> String {
    format!(
        "heartbeat: the run started at {} could not be looked for: {error}",
        text(start)
    )
}

fn forget_run(platform: &dyn Platform) -> Vec<String> {
    match platform.remove(&platform.state_dir().join(RUN)) {
        Ok(()) => Vec::new(),
        Err(error) => vec![format!(
            "heartbeat: the note of the ended run could not be removed: {error}"
        )],
    }
}

impl Scheduler {
    #[must_use]
    pub fn new(code: &Path, now: Timestamp) -> Self {
        Self {
            program: code.join("bin/team-timers"),
            next_mark: mark_after(now),
            running: None,
            last_run: None,
            last_exit: None,
        }
    }

    pub fn start(&mut self, platform: &dyn Platform, now: Timestamp) -> Vec<String> {
        let mut lines = self.adopt(platform, now);
        if self.running.is_some() || !enabled(platform) {
            return lines;
        }
        let why = match health_last_run(platform) {
            None => "the health record holds no last run".to_owned(),
            Some(last) if now.as_second() - last.as_second() > PERIOD_SECONDS => format!(
                "the last run started at {}, over five minutes ago",
                text(last)
            ),
            Some(_) => return lines,
        };
        lines.push(format!("heartbeat: {why}, so one runs now"));
        lines.extend(self.run(platform, now));
        lines.extend(self.poll(platform, now));
        lines
    }

    pub fn tick(&mut self, platform: &dyn Platform, now: Timestamp) -> Ticked {
        let mut lines = Vec::new();
        let went_back = self.went_back(now);
        if went_back {
            lines.push(format!(
                "heartbeat: the clock went back: the next mark, {}, is over five minutes after {}, so a mark is due now",
                text(self.next_mark),
                text(now)
            ));
        }
        lines.extend(self.poll(platform, now));
        let beat = went_back || now >= self.next_mark;
        if beat {
            let mark = if went_back { now } else { self.next_mark };
            self.next_mark = mark_after(now);
            if enabled(platform) {
                match &self.running {
                    Some(running) => lines.push(format!(
                        "heartbeat: the mark at {} was skipped: the run started at {} is still going",
                        text(mark),
                        text(running.start)
                    )),
                    None => {
                        lines.extend(self.run(platform, now));
                        lines.extend(self.poll(platform, now));
                    }
                }
            }
        }
        Ticked { lines, beat }
    }

    #[must_use]
    pub fn next_wake(&self, now: Timestamp) -> Duration {
        if self.went_back(now) {
            return Duration::ZERO;
        }
        let to_mark = self.to_mark(now);
        if self.running.is_some() {
            to_mark.min(POLL)
        } else {
            to_mark
        }
    }

    #[must_use]
    pub fn status(&self) -> ScheduleStatus {
        ScheduleStatus {
            last_run: self.last_run.map(text),
            last_exit: self.last_exit,
        }
    }

    #[must_use]
    pub fn beating(&self) -> Option<u32> {
        self.running.as_ref().and_then(Running::caller)
    }

    fn adopt(&mut self, platform: &dyn Platform, now: Timestamp) -> Vec<String> {
        let Some((pid, process_started, start)) = noted_run(platform) else {
            return Vec::new();
        };
        let (confirmed, line) = match platform.process_started(pid) {
            Ok(Some(found)) if found == process_started => (
                true,
                format!(
                    "heartbeat: the run started at {}, pid {pid}, is still going",
                    text(start)
                ),
            ),
            Ok(_) => return forget_run(platform),
            Err(error) => (false, not_looked_for(start, &error)),
        };
        self.running = Some(Running {
            run: Run::Adopted {
                pid,
                process_started,
                confirmed,
                unread_since: (!confirmed).then_some(now),
            },
            start,
        });
        self.last_run = Some(start);
        vec![line]
    }

    fn to_mark(&self, now: Timestamp) -> Duration {
        Duration::try_from(now.duration_until(self.next_mark)).unwrap_or_default()
    }

    fn went_back(&self, now: Timestamp) -> bool {
        self.to_mark(now) > Duration::from_secs(PERIOD_SECONDS.unsigned_abs())
    }

    fn run(&mut self, platform: &dyn Platform, now: Timestamp) -> Vec<String> {
        let mut spec = ProcessSpec::new(&self.program).args(["run"]);
        spec.environment = vec![("TEAM_HEARTBEAT_JOB".into(), JOB.into())];
        spec.stdout = Stdio::Inherit;
        spec.stderr = Stdio::Inherit;
        match platform.spawn(&spec) {
            Ok(child) => {
                let pid = child.id();
                let mut lines = vec![format!(
                    "heartbeat: team-timers run started at {}, pid {pid}",
                    text(now)
                )];
                if let Err(error) = note_run(platform, pid, now) {
                    lines.push(format!(
                        "heartbeat: the run could not be noted for the next teamd: {error}"
                    ));
                }
                self.running = Some(Running {
                    run: Run::Spawned(child),
                    start: now,
                });
                self.last_run = Some(now);
                self.last_exit = None;
                lines
            }
            Err(error) => vec![format!(
                "heartbeat: team-timers run could not start: {error}"
            )],
        }
    }

    fn poll(&mut self, platform: &dyn Platform, now: Timestamp) -> Vec<String> {
        let Some(running) = &mut self.running else {
            return Vec::new();
        };
        let start = text(running.start);
        let ended = match &mut running.run {
            Run::Spawned(child) => platform.wait(child, Duration::ZERO).map(|status| {
                status.map(|status| {
                    let code = exit_code(status);
                    (Some(code), format!(" with exit {code}"))
                })
            }),
            Run::Adopted {
                pid,
                process_started,
                confirmed,
                unread_since,
            } => match platform.process_started(*pid) {
                Ok(found) if found.as_ref() == Some(process_started) => {
                    *confirmed = true;
                    *unread_since = None;
                    return Vec::new();
                }
                Ok(_) => {
                    let unknown = ", and it is not this teamd's child, so its exit is not known";
                    Ok(Some((None, unknown.to_owned())))
                }
                Err(error) => {
                    let Some(since) = unread_since else {
                        *unread_since = Some(now);
                        return vec![not_looked_for(running.start, &error)];
                    };
                    *since = (*since).min(now);
                    if now.as_second() - since.as_second() < UNREAD_LIMIT_SECONDS {
                        return Vec::new();
                    }
                    let given_up = format!(
                        "heartbeat: the run started at {start} has not been looked for since {}, so it is taken as ended",
                        text(*since)
                    );
                    self.running = None;
                    let mut lines = vec![given_up];
                    lines.extend(forget_run(platform));
                    return lines;
                }
            },
        };
        let line = match ended {
            Ok(None) => return Vec::new(),
            Ok(Some((code, how))) => {
                self.last_exit = code;
                format!(
                    "heartbeat: the run started at {start} ended at {}{how}",
                    text(now)
                )
            }
            Err(error) => {
                format!("heartbeat: the run started at {start} could not be waited for: {error}")
            }
        };
        self.running = None;
        let mut lines = vec![line];
        lines.extend(forget_run(platform));
        lines
    }
}

struct Retry {
    failures: u32,
    not_before: Timestamp,
    session: String,
}

pub struct Notices {
    resend: Vec<Claim>,
    retries: HashMap<String, Retry>,
}

pub type Append<'append> = dyn FnMut(String) -> Result<(), Error> + 'append;

fn coordinator(listings: &[SessionListing]) -> Option<(&str, String)> {
    listings
        .iter()
        .filter(|listing| listing.name.as_deref() == Some(COORDINATOR) && listing.is_live())
        .find_map(|listing| {
            listing.pid?;
            let id = listing.id.as_deref()?;
            Some((
                id,
                listing.session_id.clone().unwrap_or_else(|| id.to_owned()),
            ))
        })
}

impl Notices {
    #[must_use]
    pub fn new(resend: Vec<Claim>) -> Self {
        Self {
            resend,
            retries: HashMap::new(),
        }
    }

    pub fn resend_late(&mut self, claims: Vec<Claim>) {
        self.resend.extend(claims);
    }

    #[must_use]
    pub fn pending(&self, owed: &[Notice], effects: &Effects) -> bool {
        !self.resend.is_empty() || !notice::owed(owed.to_vec(), effects).is_empty()
    }

    pub fn tick(
        &mut self,
        now: Timestamp,
        listings: &[SessionListing],
        harness: &dyn Harness,
        found: Vec<Notice>,
        mut effects: Effects,
        append: &mut Append<'_>,
    ) -> Vec<String> {
        let Some((id, session)) = coordinator(listings) else {
            return Vec::new();
        };
        let ts = text(now);
        let mut lines = Vec::new();
        for claim in std::mem::take(&mut self.resend) {
            if found.iter().any(|notice| notice.key() == claim.key) {
                continue;
            }
            let gone = Settle::Failed(format!(
                "the report {} owes no notice the ledger records",
                claim.key.key
            ));
            let written = effects::settle(&mut effects, &claim.task, &claim.key, &gone, &ts)
                .and_then(&mut *append);
            match written {
                Ok(()) => lines.push(format!(
                    "notice: {} report {} was left claimed and owes no notice the ledger records: settled failed",
                    claim.task, claim.key.key
                )),
                Err(error) => {
                    lines.push(format!(
                        "notice: {} report {} could not be settled: {error}",
                        claim.task, claim.key.key
                    ));
                    return lines;
                }
            }
        }
        let owed = notice::owed(found, &effects);
        self.retries
            .retain(|id, _| owed.iter().any(|notice| notice.id == *id));
        for notice in owed {
            if !self.due(&notice.id, now, &session) {
                continue;
            }
            let key = notice.key();
            if let Err(error) =
                effects::claim(&mut effects, &notice.task, &key, &ts).and_then(&mut *append)
            {
                lines.push(format!(
                    "notice: {} report {} could not be claimed: {error}",
                    notice.task, notice.id
                ));
                return lines;
            }
            let settle = match harness.send(id, &notice.text, SEND_LIMIT) {
                Ok(()) => Settle::Done,
                Err(error) => Settle::Failed(error.to_string()),
            };
            if let Err(error) = effects::settle(&mut effects, &notice.task, &key, &settle, &ts)
                .and_then(&mut *append)
            {
                lines.push(format!(
                    "notice: {} report {} was sent or tried but could not be settled: {error}",
                    notice.task, notice.id
                ));
                return lines;
            }
            match settle {
                Settle::Done => {
                    self.retries.remove(&notice.id);
                }
                Settle::Failed(detail) => {
                    lines.push(self.failed(&notice, &detail, now, &session));
                }
            }
        }
        lines
    }

    fn due(&self, id: &str, now: Timestamp, session: &str) -> bool {
        self.retries.get(id).is_none_or(|retry| {
            now >= retry.not_before && (retry.failures < FAILED_SETTLES || retry.session != session)
        })
    }

    fn failed(&mut self, notice: &Notice, detail: &str, now: Timestamp, session: &str) -> String {
        let not_before = mark_after(now);
        let retry = self.retries.entry(notice.id.clone()).or_insert(Retry {
            failures: 0,
            not_before,
            session: session.to_owned(),
        });
        if retry.session != session {
            retry.failures = 0;
            session.clone_into(&mut retry.session);
        }
        retry.failures += 1;
        retry.not_before = not_before;
        let then = if retry.failures >= FAILED_SETTLES {
            format!(
                "after {} failed sends it waits for a new coordinator session",
                retry.failures
            )
        } else {
            format!("it is tried again at {}", text(not_before))
        };
        format!(
            "notice: {} report {} could not be sent: {detail}; {then}",
            notice.task, notice.id
        )
    }
}
