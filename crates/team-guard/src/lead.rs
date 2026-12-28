use std::collections::{BTreeMap, BTreeSet};
use std::error::Error;
use std::fmt;
use std::path::Path;

use serde_json::{Map, Value, json};

pub const HELPER: &str = "lead:helper";
pub const MARK: &str = "# team-agent";
pub const LATE_START_SECONDS: i64 = 30;

const VERSION: u64 = 1;
const WHOLE: &str = "whole";
const WRAPPER: &str = "confine.py";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Caller<'a> {
    Lead,
    Helper(&'a str),
}

impl<'a> Caller<'a> {
    #[must_use]
    pub fn of(agent_id: Option<&'a str>, agent_type: Option<&str>) -> Self {
        match (agent_id, agent_type) {
            (Some(id), Some(HELPER)) => Caller::Helper(id),
            (_, _) => Caller::Lead,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refusal {
    pub at: &'static str,
    pub said: String,
    pub left_running_by: Option<String>,
}

impl Refusal {
    fn new(at: &'static str, said: String) -> Self {
        Self {
            at,
            said: format!("Blocked: {said}"),
            left_running_by: None,
        }
    }

    #[must_use]
    pub fn naming(mut self, processes: &[u32]) -> Self {
        let ids = processes
            .iter()
            .map(u32::to_string)
            .collect::<Vec<_>>()
            .join(", ");
        match processes {
            [] => {}
            [_] => self.said.push_str(&format!(" (process {ids})")),
            [_, ..] => self.said.push_str(&format!(" (processes {ids})")),
        }
        self
    }
}

pub fn lead_write(path: &Path, scratch: &Path) -> Result<(), Refusal> {
    if path != scratch && path.starts_with(scratch) {
        return Ok(());
    }
    Err(Refusal::new(
        "path",
        format!(
            "the lead writes no code; give this change to a helper (Agent, subagent_type {HELPER})"
        ),
    ))
}

pub fn helper_write(path: &Path, confinement: &Path) -> Result<(), Refusal> {
    if !path.starts_with(confinement) {
        return Ok(());
    }
    Err(Refusal::new(
        "path",
        "this file is in the session's confinement directory, which no helper writes".to_owned(),
    ))
}

pub fn lead_shell(command: &str) -> Result<(), Refusal> {
    if !command.contains(MARK) {
        return Ok(());
    }
    Err(Refusal::new(
        "mark",
        format!(
            "the lead's command holds \"{MARK}\", the mark of a helper's call; write it without that text"
        ),
    ))
}

pub fn agent(
    subagent_type: Option<&str>,
    model: Option<&str>,
    isolation: Option<&str>,
) -> Result<(), Refusal> {
    if subagent_type == Some(HELPER) && model.is_none() && isolation.is_none() {
        return Ok(());
    }
    Err(Refusal::new(
        "agent",
        format!(
            "the lead starts only helpers: Agent with subagent_type {HELPER}, no model and no isolation"
        ),
    ))
}

#[must_use]
pub fn monitor() -> Refusal {
    Refusal::new("tool", "run it with Bash".to_owned())
}

#[must_use]
pub fn call_id(id: &str) -> bool {
    !id.is_empty()
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
}

#[must_use]
pub fn marked(command: &str, call: &str) -> String {
    let end = match command.as_bytes() {
        [.., b'\\'] => "\n\n",
        [.., b'\\', b'\n'] => "\n",
        [.., b'\n'] => "",
        _ => "\n",
    };
    format!("{command}{end}{MARK} {call}")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Moment {
    pub secs: i64,
    pub nanos: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Grant {
    Whole,
    Files(BTreeSet<String>),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ShellSet {
    Whole,
    Beside(BTreeSet<String>),
    LeadsAlone,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Call {
    helper: String,
    grant: Grant,
    background: bool,
    start: Moment,
    over: Option<i64>,
    seen_running: bool,
    helper_ended: bool,
}

impl Call {
    fn end(&mut self, now: i64) {
        self.over.get_or_insert(now);
        self.helper_ended = true;
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct State {
    session: String,
    helpers: BTreeMap<String, BTreeSet<String>>,
    calls: BTreeMap<String, Call>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StateError {
    NotJson,
    Version,
    Shape,
}

impl fmt::Display for StateError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(match self {
            StateError::NotJson => "it is no JSON",
            StateError::Version => "it is of another version",
            StateError::Shape => "it lacks a key or has one of another type",
        })
    }
}

impl Error for StateError {}

impl State {
    pub fn read(bytes: Option<&[u8]>) -> Result<Self, StateError> {
        let Some(bytes) = bytes else {
            return Ok(Self::default());
        };
        let value: Value = serde_json::from_slice(bytes).map_err(|_| StateError::NotJson)?;
        if value.get("version").and_then(Value::as_u64) != Some(VERSION) {
            return Err(StateError::Version);
        }
        parsed(&value).ok_or(StateError::Shape)
    }

    #[must_use]
    pub fn text(&self) -> String {
        let helpers: Map<String, Value> = self
            .helpers
            .iter()
            .map(|(id, files)| (id.clone(), json!(files)))
            .collect();
        let calls: Map<String, Value> = self
            .calls
            .iter()
            .map(|(id, call)| {
                let grant = match &call.grant {
                    Grant::Whole => json!(WHOLE),
                    Grant::Files(files) => json!(files),
                };
                let value = json!({
                    "helper": call.helper,
                    "grant": grant,
                    "background": call.background,
                    "start": [call.start.secs, call.start.nanos],
                    "over": call.over,
                    "seen_running": call.seen_running,
                    "helper_ended": call.helper_ended,
                });
                (id.clone(), value)
            })
            .collect();
        format!(
            "{}\n",
            json!({"version": VERSION, "session": self.session, "helpers": helpers, "calls": calls})
        )
    }

    pub fn of_session(&mut self, session: &str, now: i64) {
        if self.session == session {
            return;
        }
        session.clone_into(&mut self.session);
        self.helpers.clear();
        for call in self.calls.values_mut() {
            call.end(now);
        }
    }

    pub fn live(&mut self, helper: &str) {
        self.helpers.entry(helper.to_owned()).or_default();
    }

    pub fn end(&mut self, helper: &str, now: i64) {
        self.helpers.remove(helper);
        for call in self.calls.values_mut().filter(|call| call.helper == helper) {
            call.end(now);
        }
    }

    pub fn returned(&mut self, call: &str, now: i64) {
        if let Some(call) = self.calls.get_mut(call) {
            call.over.get_or_insert(now);
        }
    }

    #[must_use]
    pub fn over(&self) -> Vec<String> {
        self.calls
            .iter()
            .filter(|(_, call)| call.over.is_some())
            .map(|(id, _)| id.clone())
            .collect()
    }

    pub fn still_running(&mut self, call: &str) {
        if let Some(call) = self.calls.get_mut(call) {
            call.seen_running = true;
        }
    }

    #[must_use]
    pub fn may_still_start(&self, call: &str, now: i64) -> bool {
        self.calls.get(call).is_some_and(|call| {
            call.background
                && !call.seen_running
                && !call.helper_ended
                && call
                    .over
                    .is_some_and(|over| now.saturating_sub(over) < LATE_START_SECONDS)
        })
    }

    #[must_use]
    pub fn changes_wanted_since(&self, call: &str) -> Option<Moment> {
        self.calls
            .get(call)
            .filter(|call| match call.grant {
                Grant::Whole => !call.helper_ended,
                Grant::Files(_) => false,
            })
            .map(|call| call.start)
    }

    pub fn settled(&mut self, call: &str, changed: impl IntoIterator<Item = String>) {
        if let Some(call) = self.calls.remove(call)
            && let Some(files) = self.helpers.get_mut(&call.helper)
        {
            files.extend(changed);
        }
    }

    pub fn write(&mut self, helper: &str, path: &str) -> Result<(), Refusal> {
        let others = || self.calls.iter().filter(|(_, call)| call.helper != helper);
        let has = |call: &Call| match &call.grant {
            Grant::Whole => true,
            Grant::Files(files) => covering(files, path),
        };
        if let Some((id, call)) = others().find(|(_, call)| call.over.is_some() && has(call)) {
            let what = match &call.grant {
                Grant::Whole => "the whole tree",
                Grant::Files(_) => path,
            };
            let mut refusal = Refusal::new(
                "holds",
                format!(
                    "a process that helper {} left running still has {what}; have it ended",
                    call.helper
                ),
            );
            refusal.left_running_by = Some(id.clone());
            return Err(refusal);
        }
        if let Some((_, call)) = others().find(|(_, call)| call.grant == Grant::Whole) {
            let holder = &call.helper;
            return Err(Refusal::new(
                "holds",
                format!(
                    "helper {holder} holds the whole tree until its shell call ends; wait for it, or tell the lead. {}",
                    freed(holder)
                ),
            ));
        }
        if let Some((holder, _)) = self
            .helpers
            .iter()
            .find(|(id, files)| *id != helper && covering(files, path))
        {
            return Err(Refusal::new(
                "holds",
                format!(
                    "helper {holder} holds {path} until it ends; work on another file, or tell the lead. {}",
                    freed(holder)
                ),
            ));
        }
        self.helpers
            .entry(helper.to_owned())
            .or_default()
            .insert(path.to_owned());
        Ok(())
    }

    #[must_use]
    pub fn shell(&self, helper: &str, background: bool) -> ShellSet {
        let mut others = self.calls.values().filter(|call| call.helper != helper);
        if others.clone().any(|call| call.grant == Grant::Whole) {
            return ShellSet::LeadsAlone;
        }
        let alone = others.next().is_none() && self.helpers.keys().all(|id| id == helper);
        if alone && !background {
            return ShellSet::Whole;
        }
        ShellSet::Beside(self.helpers.get(helper).cloned().unwrap_or_default())
    }

    pub fn open(
        &mut self,
        call: &str,
        helper: &str,
        grant: Grant,
        background: bool,
        start: Moment,
    ) {
        self.calls.insert(
            call.to_owned(),
            Call {
                helper: helper.to_owned(),
                grant,
                background,
                start,
                over: None,
                seen_running: false,
                helper_ended: false,
            },
        );
    }
}

fn freed(helper: &str) -> String {
    format!(
        "The lead frees it with TaskStop {helper}, or, if {helper} has ended, with a message to it, so that it ends again"
    )
}

fn covering(files: &BTreeSet<String>, path: &str) -> bool {
    Path::new(path)
        .ancestors()
        .filter_map(Path::to_str)
        .any(|ancestor| files.contains(ancestor))
}

fn parsed(value: &Value) -> Option<State> {
    let session = value.get("session")?.as_str()?.to_owned();
    let helpers = value
        .get("helpers")?
        .as_object()?
        .iter()
        .map(|(id, files)| Some((id.clone(), names(files)?)))
        .collect::<Option<_>>()?;
    let calls = value
        .get("calls")?
        .as_object()?
        .iter()
        .map(|(id, call)| Some((id.clone(), parsed_call(call)?)))
        .collect::<Option<_>>()?;
    Some(State {
        session,
        helpers,
        calls,
    })
}

fn parsed_call(value: &Value) -> Option<Call> {
    let flag = |key: &str| value.get(key)?.as_bool();
    let grant = value.get("grant")?;
    let start = value.get("start")?;
    let over = value.get("over")?;
    Some(Call {
        helper: value.get("helper")?.as_str()?.to_owned(),
        grant: if grant.as_str() == Some(WHOLE) {
            Grant::Whole
        } else {
            Grant::Files(names(grant)?)
        },
        background: flag("background")?,
        start: Moment {
            secs: start.get(0)?.as_i64()?,
            nanos: start.get(1)?.as_i64()?,
        },
        over: if over.is_null() {
            None
        } else {
            Some(over.as_i64()?)
        },
        seen_running: flag("seen_running")?,
        helper_ended: flag("helper_ended")?,
    })
}

fn names(value: &Value) -> Option<BTreeSet<String>> {
    value
        .as_array()?
        .iter()
        .map(|name| name.as_str().map(str::to_owned))
        .collect()
}

struct Process<'a> {
    id: u32,
    parent: u32,
    words: &'a str,
}

impl<'a> Process<'a> {
    fn read(line: &'a str) -> Option<Self> {
        let (id, rest) = line.trim_start().split_once(char::is_whitespace)?;
        let (parent, words) = rest.trim_start().split_once(char::is_whitespace)?;
        Some(Self {
            id: id.parse().ok()?,
            parent: parent.parse().ok()?,
            words,
        })
    }

    fn marked(&self, mark: &str) -> bool {
        self.words
            .match_indices(mark)
            .filter_map(|(at, _)| self.words.get(at + mark.len()..))
            .any(|rest| !rest.starts_with(|next: char| call_id(next.encode_utf8(&mut [0; 4]))))
    }

    fn wrapper(&self) -> bool {
        self.words
            .split_whitespace()
            .take(3)
            .any(|word| Path::new(word).ends_with(WRAPPER))
    }
}

#[must_use]
pub fn left_running(processes: &str, call: &str) -> Vec<u32> {
    let mark = format!("{MARK} {call}");
    let processes: Vec<Process<'_>> = processes.lines().filter_map(Process::read).collect();
    let keepers: BTreeSet<u32> = processes
        .iter()
        .filter(|process| process.wrapper() && process.marked(&mark))
        .map(|process| process.id)
        .collect();
    processes
        .iter()
        .filter(|process| keepers.contains(&process.parent) && !process.wrapper())
        .map(|process| process.id)
        .collect()
}

#[cfg(test)]
mod tests;
