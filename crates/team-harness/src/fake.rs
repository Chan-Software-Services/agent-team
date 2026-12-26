use std::collections::BTreeMap;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use team_model::error::{Error, HarnessReason, VcsReason};

use crate::harness::{
    Harness, HarnessCapabilities, LaunchSpec, Launched, SessionCalls, ToolCall,
    transcript_timed_out,
};
use crate::listing::{Activity, RunningCall, SessionListing, StallLimit, shown_command};

const FIRST_ID: u32 = 0x4d5e_6f70;
const FIRST_PID: u32 = 40_000;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScriptedCall {
    pub id: String,
    pub tool: String,
    pub command: Option<String>,
    pub at: SystemTime,
    pub since: String,
    pub ended: bool,
    pub background: bool,
    pub subagent: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScriptedTranscript {
    pub written: SystemTime,
    pub calls: Vec<ScriptedCall>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sent {
    pub id: String,
    pub text: String,
}

#[derive(Debug, Default)]
struct Tables {
    sessions: Vec<SessionListing>,
    logs: BTreeMap<String, String>,
    transcripts: BTreeMap<String, ScriptedTranscript>,
    calls: BTreeMap<String, SessionCalls>,
    launches: Vec<LaunchSpec>,
    sent: Vec<Sent>,
    failing_sends: u32,
    launched: u32,
}

#[derive(Debug, Default)]
pub struct FakeHarness {
    tables: Mutex<Tables>,
}

impl FakeHarness {
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    #[must_use]
    pub fn with_sessions(sessions: Vec<SessionListing>) -> Self {
        Self {
            tables: Mutex::new(Tables {
                sessions,
                ..Tables::default()
            }),
        }
    }

    pub fn script_logs(&self, id: &str, text: &str) {
        self.tables().logs.insert(id.to_owned(), text.to_owned());
    }

    pub fn script_transcript(&self, session_id: &str, transcript: ScriptedTranscript) {
        self.tables()
            .transcripts
            .insert(session_id.to_owned(), transcript);
    }

    pub fn script_calls(&self, harness_id: &str, calls: SessionCalls) {
        self.tables().calls.insert(harness_id.to_owned(), calls);
    }

    #[must_use]
    pub fn launches(&self) -> Vec<LaunchSpec> {
        self.tables().launches.clone()
    }

    pub fn fail_sends(&self, count: u32) {
        self.tables().failing_sends = count;
    }

    #[must_use]
    pub fn sent(&self) -> Vec<Sent> {
        self.tables().sent.clone()
    }

    fn tables(&self) -> MutexGuard<'_, Tables> {
        self.tables.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn change(
        &self,
        verb: &str,
        id: &str,
        change: impl FnOnce(&mut Vec<SessionListing>, usize),
    ) -> Result<(), Error> {
        let mut tables = self.tables();
        let index = tables
            .sessions
            .iter()
            .position(|session| session.id.as_deref() == Some(id))
            .ok_or_else(|| no_such_session(verb, id))?;
        change(&mut tables.sessions, index);
        Ok(())
    }
}

fn no_such_session(verb: &str, id: &str) -> Error {
    Error::from(VcsReason::CommandFailed {
        command: format!("claude {verb} {id}"),
        cause: format!("exit 1: no session {id}"),
    })
}

fn epoch_milliseconds(time: SystemTime) -> u64 {
    time.duration_since(UNIX_EPOCH).map_or(0, |since| {
        u64::try_from(since.as_millis()).unwrap_or(u64::MAX)
    })
}

fn whole_seconds_since(now: SystemTime, then: SystemTime) -> u64 {
    now.duration_since(then).map_or(0, |since| since.as_secs())
}

impl Harness for FakeHarness {
    fn launch(&self, spec: &LaunchSpec, _limit: Duration) -> Result<Launched, Error> {
        if let Some(directory) = spec
            .directory
            .as_ref()
            .filter(|directory| !directory.is_dir())
        {
            return Err(Error::from(HarnessReason::LaunchDirectoryMissing(
                directory.clone(),
            )));
        }
        let mut tables = self.tables();
        let number = tables.launched;
        tables.launched += 1;
        let id = format!("{:08x}", FIRST_ID.wrapping_add(number));
        tables.launches.push(spec.clone());
        tables.sessions.push(SessionListing {
            id: Some(id.clone()),
            name: spec.name.clone(),
            state: Some("running".to_owned()),
            session_id: Some(format!("{id}-0000-4000-8000-000000000000")),
            started_at: Some(epoch_milliseconds(SystemTime::now())),
            pid: Some(FIRST_PID + number),
            cwd: spec
                .directory
                .as_ref()
                .map(|directory| directory.display().to_string()),
            kind: Some("bg".to_owned()),
            status: Some("busy".to_owned()),
        });
        Ok(Launched {
            id: Some(id),
            promptless: spec.prompt.as_deref().is_none_or(str::is_empty),
            untrusted: false,
        })
    }

    fn list(&self, all: bool, _limit: Duration) -> Result<Vec<SessionListing>, Error> {
        Ok(self
            .tables()
            .sessions
            .iter()
            .filter(|session| all || session.is_live())
            .cloned()
            .collect())
    }

    fn stop(&self, id: &str, _limit: Duration) -> Result<(), Error> {
        self.change("stop", id, |sessions, index| {
            if let Some(session) = sessions.get_mut(index) {
                session.state = Some("stopped".to_owned());
                session.pid = None;
            }
        })
    }

    fn remove(&self, id: &str, _limit: Duration) -> Result<(), Error> {
        self.change("rm", id, |sessions, index| {
            sessions.remove(index);
        })
    }

    fn logs(&self, id: &str, _limit: Duration) -> Result<String, Error> {
        let tables = self.tables();
        if !tables
            .sessions
            .iter()
            .any(|session| session.id.as_deref() == Some(id))
        {
            return Err(no_such_session("logs", id));
        }
        Ok(tables.logs.get(id).cloned().unwrap_or_default())
    }

    fn send(&self, id: &str, text: &str, _limit: Duration) -> Result<(), Error> {
        let mut tables = self.tables();
        let session = tables
            .sessions
            .iter()
            .find(|session| session.id.as_deref() == Some(id))
            .ok_or_else(|| Error::from(HarnessReason::NoSuchSession(id.to_owned())))?;
        if session.pid.is_none() {
            return Err(Error::from(HarnessReason::NoLiveProcess(
                session.named().to_owned(),
            )));
        }
        if tables.failing_sends > 0 {
            tables.failing_sends -= 1;
            return Err(Error::from(HarnessReason::SendFailed {
                socket: format!("/fake/{id}.sock").into(),
                cause: "scripted failure".to_owned(),
            }));
        }
        tables.sent.push(Sent {
            id: id.to_owned(),
            text: text.to_owned(),
        });
        Ok(())
    }

    fn read_transcript(
        &self,
        session: &SessionListing,
        parse_after: Duration,
        limit: Duration,
    ) -> Result<Option<Activity>, Error> {
        let Some(session_id) = session.session_id.as_deref() else {
            return Ok(None);
        };
        let Some(transcript) = self.tables().transcripts.get(session_id).cloned() else {
            return Ok(None);
        };
        if limit.is_zero() {
            return Err(transcript_timed_out(session_id, limit));
        }
        let Some(started_at) = session.started_at else {
            return Err(Error::from(HarnessReason::NoStartedAt(
                session_id.chars().take(8).collect(),
            )));
        };
        let now = SystemTime::now();
        let quiet = whole_seconds_since(now, transcript.written);
        if quiet < parse_after.as_secs() {
            return Ok(Some(Activity {
                quiet,
                running: None,
            }));
        }
        let mut calls: Vec<ScriptedCall> = transcript
            .calls
            .into_iter()
            .filter(|call| !call.ended && epoch_milliseconds(call.at) >= started_at)
            .collect();
        calls.sort_by_key(|call| call.at);
        let running = calls
            .into_iter()
            .map(|call| {
                let command = call.command.filter(|_| call.tool == "Bash");
                RunningCall {
                    limit: command.as_deref().and_then(StallLimit::of),
                    command: command.as_deref().map(shown_command),
                    tool: call.tool,
                    background: call.background,
                    since: call.since,
                    seconds: whole_seconds_since(now, call.at),
                    subagent: call.subagent,
                }
            })
            .collect();
        Ok(Some(Activity {
            quiet,
            running: Some(running),
        }))
    }

    fn tool_calls(&self, harness_id: &str, limit: Duration) -> Result<Option<SessionCalls>, Error> {
        let Some(scripted) = self.tables().calls.get(harness_id).cloned() else {
            return Ok(None);
        };
        if limit.is_zero() {
            return Err(transcript_timed_out(harness_id, limit));
        }
        let (main, subagents): (Vec<ToolCall>, Vec<ToolCall>) = scripted
            .calls
            .into_iter()
            .map(|call| ToolCall {
                command: call.command.filter(|_| call.tool == "Bash"),
                ..call
            })
            .partition(|call| !call.subagent);
        Ok(Some(SessionCalls {
            calls: main.into_iter().chain(subagents).collect(),
            end_context: scripted.end_context,
        }))
    }

    fn capabilities(&self) -> HarnessCapabilities {
        HarnessCapabilities {
            permission_answered_from_outside: false,
            compaction_can_be_held: true,
            pre_tool_hook_covers_every_tool: true,
            session_is_its_own_process: true,
            text_to_idle_session: true,
            toolkit_lazy_load: false,
        }
    }
}
