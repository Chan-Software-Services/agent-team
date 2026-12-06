use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::ExitStatus;
use std::time::Duration;

use team_api::wire::ScheduleStatus;
use team_clock::Timestamp;
use team_platform::{Child, Platform, ProcessSpec, Stdio};

pub const JOB: &str = "agent-team-teamd";
pub const ENABLED: &str = "heartbeat-enabled";
const HEALTH: &str = "health.json";
const PERIOD_SECONDS: i64 = 300;
const POLL: Duration = Duration::from_secs(1);
const SIGNALLED: i32 = 128;

struct Running {
    child: Child,
    start: Timestamp,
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
        if !enabled(platform) {
            return Vec::new();
        }
        let why = match health_last_run(platform) {
            None => "the health record holds no last run".to_owned(),
            Some(last) if now.as_second() - last.as_second() > PERIOD_SECONDS => format!(
                "the last run started at {}, over five minutes ago",
                text(last)
            ),
            Some(_) => return Vec::new(),
        };
        let mut lines = vec![format!("heartbeat: {why}, so one runs now")];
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
                let line = format!(
                    "heartbeat: team-timers run started at {}, pid {}",
                    text(now),
                    child.id()
                );
                self.running = Some(Running { child, start: now });
                self.last_run = Some(now);
                self.last_exit = None;
                vec![line]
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
        match platform.wait(&mut running.child, Duration::ZERO) {
            Ok(None) => Vec::new(),
            Ok(Some(status)) => {
                let code = exit_code(status);
                let line = format!(
                    "heartbeat: the run started at {} ended at {} with exit {code}",
                    text(running.start),
                    text(now)
                );
                self.last_exit = Some(code);
                self.running = None;
                vec![line]
            }
            Err(error) => {
                let line = format!(
                    "heartbeat: the run started at {} could not be waited for: {error}",
                    text(running.start)
                );
                self.running = None;
                vec![line]
            }
        }
    }
}
