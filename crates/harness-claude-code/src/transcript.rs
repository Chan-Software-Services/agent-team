use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsString;
use std::fs::{self, File};
use std::io::{self, BufRead, BufReader};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value};
use team_harness::harness::{SessionCalls, ToolCall, transcript_timed_out};
use team_harness::listing::{
    Activity, RunningCall, SessionListing, StallLimit, is_space, shown_command,
};
use team_model::error::{Error, FileAction, HarnessReason};
use team_platform::files::unavailable;

use crate::iso::epoch_seconds;

const NOTICE_OPEN: &str = "<tool-use-id>";
const NOTICE_CLOSE: &str = "</tool-use-id>";
const LONGEST_NOTICED_ID: usize = 200;
const STOPPER: &str = "TaskStop";
const LONGEST_LINE: usize = 64 * 1024 * 1024;

struct TimeLeft<'session> {
    session: &'session str,
    started: Instant,
    limit: Duration,
}

impl<'session> TimeLeft<'session> {
    fn of(session: &'session str, limit: Duration) -> TimeLeft<'session> {
        TimeLeft {
            session,
            started: Instant::now(),
            limit,
        }
    }

    fn check(&self) -> Result<(), Error> {
        if self.started.elapsed() < self.limit {
            Ok(())
        } else {
            Err(transcript_timed_out(self.session, self.limit))
        }
    }
}

struct Call {
    tool: String,
    command: Option<String>,
    limit: Option<StallLimit>,
    since: String,
    at: f64,
    agent: Option<String>,
}

#[derive(Default)]
struct Calls {
    order: Vec<String>,
    by_id: BTreeMap<String, Call>,
    background: BTreeSet<String>,
    call_of_task: BTreeMap<String, String>,
    stopped_tasks: BTreeMap<String, String>,
    ended: BTreeSet<String>,
    ended_agents: BTreeMap<String, f64>,
}

impl Calls {
    fn start(&mut self, id: &str, call: Call) {
        if self.by_id.insert(id.to_owned(), call).is_none() {
            self.order.push(id.to_owned());
        }
    }

    fn end_stopped(&mut self) {
        for (stop, task) in &self.stopped_tasks {
            let is_stop = self
                .by_id
                .get(stop)
                .is_some_and(|call| call.tool == STOPPER);
            if let Some(id) = self.call_of_task.get(task).filter(|_| is_stop) {
                self.ended.insert(id.clone());
            }
        }
    }
}

#[must_use]
pub fn is_session_id(text: &str) -> bool {
    !text.is_empty()
        && text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
}

fn epoch(time: SystemTime) -> f64 {
    match time.duration_since(UNIX_EPOCH) {
        Ok(since) => since.as_secs_f64(),
        Err(before) => -before.duration().as_secs_f64(),
    }
}

fn whole_seconds(seconds: f64) -> u64 {
    if seconds > 0.0 { seconds as u64 } else { 0 }
}

fn visible(name: &OsString) -> bool {
    name.as_bytes().first() != Some(&b'.')
}

fn names(directory: &Path) -> Vec<OsString> {
    let Ok(entries) = fs::read_dir(directory) else {
        return Vec::new();
    };
    let mut names: Vec<OsString> = entries
        .filter_map(Result::ok)
        .map(|entry| entry.file_name())
        .filter(visible)
        .collect();
    names.sort();
    names
}

fn transcript_paths(projects: &Path, session_id: &str) -> Vec<PathBuf> {
    let projects_names = names(projects);
    let own = projects_names
        .iter()
        .map(|project| projects.join(project).join(format!("{session_id}.jsonl")));
    let subagents = projects_names.iter().flat_map(|project| {
        let directory = projects.join(project).join(session_id).join("subagents");
        names(&directory)
            .into_iter()
            .filter(|name| name.as_bytes().ends_with(b".jsonl"))
            .map(move |name| directory.join(name))
    });
    own.chain(subagents).collect()
}

fn subagent_id(projects: &Path, path: &Path) -> Option<String> {
    let tail = path
        .as_os_str()
        .as_bytes()
        .get(projects.as_os_str().len()..)
        .unwrap_or_default();
    if !tail
        .windows(b"/subagents/".len())
        .any(|window| window == b"/subagents/")
    {
        return None;
    }
    let stem = path.file_stem().and_then(|stem| stem.to_str());
    Some(stem.map_or_else(String::new, |stem| {
        stem.strip_prefix("agent-").unwrap_or(stem).to_owned()
    }))
}

fn truthy(value: &Value) -> bool {
    match value {
        Value::Null => false,
        Value::Bool(flag) => *flag,
        Value::Number(number) => number.as_f64().is_none_or(|number| number != 0.0),
        Value::String(text) => !text.is_empty(),
        Value::Array(items) => !items.is_empty(),
        Value::Object(fields) => !fields.is_empty(),
    }
}

fn noticed_ids(text: &str) -> Vec<String> {
    let mut found = Vec::new();
    let mut rest = text;
    while let Some((_, inside)) = rest.split_once(NOTICE_OPEN) {
        let length = inside
            .find(|character: char| character == '<' || is_space(character))
            .unwrap_or(inside.len());
        if let Some((id, after)) = inside.split_at_checked(length)
            && (1..=LONGEST_NOTICED_ID).contains(&id.chars().count())
            && let Some(after) = after.strip_prefix(NOTICE_CLOSE)
        {
            found.push(id.to_owned());
            rest = after;
        } else {
            rest = inside;
        }
    }
    found
}

fn notice_texts(line: &Map<String, Value>) -> Vec<&str> {
    let content = || {
        line.get("message")
            .and_then(Value::as_object)
            .and_then(|message| message.get("content"))
    };
    match line.get("type").and_then(Value::as_str) {
        Some("queue-operation") => line
            .get("content")
            .and_then(Value::as_str)
            .into_iter()
            .collect(),
        Some("user") => match content() {
            Some(Value::String(text)) => vec![text.as_str()],
            Some(Value::Array(parts)) => parts
                .iter()
                .filter_map(Value::as_object)
                .filter(|part| part.get("type").and_then(Value::as_str) == Some("text"))
                .filter_map(|part| part.get("text").and_then(Value::as_str))
                .collect(),
            Some(_) | None => Vec::new(),
        },
        Some(_) | None => Vec::new(),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Line {
    Kept,
    Skipped,
    End,
}

fn next_line(reader: &mut impl BufRead, longest: usize, raw: &mut Vec<u8>) -> io::Result<Line> {
    raw.clear();
    let mut started = false;
    let mut over = false;
    loop {
        let available = match reader.fill_buf() {
            Ok(available) => available,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        };
        if available.is_empty() {
            return Ok(match (started, over) {
                (false, _) => Line::End,
                (true, true) => Line::Skipped,
                (true, false) => Line::Kept,
            });
        }
        started = true;
        let end = available.iter().position(|byte| *byte == b'\n');
        let used = end.map_or(available.len(), |end| end + 1);
        let content = available.get(..end.unwrap_or(used)).unwrap_or_default();
        if !over && raw.len() + content.len() > longest {
            over = true;
            raw.clear();
            raw.shrink_to(0);
        }
        if !over {
            raw.extend_from_slice(available.get(..used).unwrap_or_default());
        }
        reader.consume(used);
        if end.is_some() {
            return Ok(if over { Line::Skipped } else { Line::Kept });
        }
    }
}

fn each_line(
    path: &Path,
    longest: usize,
    time_left: &TimeLeft<'_>,
    mut each: impl FnMut(&[u8]),
) -> Result<(), Error> {
    let file = match File::open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(unavailable(FileAction::Read, path, &error)),
    };
    let mut reader = BufReader::new(file);
    let mut raw = Vec::new();
    loop {
        time_left.check()?;
        match next_line(&mut reader, longest, &mut raw)
            .map_err(|error| unavailable(FileAction::Read, path, &error))?
        {
            Line::End => return Ok(()),
            Line::Kept => each(&raw),
            Line::Skipped => tracing::warn!(
                file = %path.display(),
                longest,
                "a transcript line longer than the longest kept is skipped"
            ),
        }
    }
}

fn read_line(raw: &[u8], started: f64, agent: Option<&str>, calls: &mut Calls) {
    let names_a_call = |needle: &[u8]| raw.windows(needle.len()).any(|window| window == needle);
    if !names_a_call(b"tool_use") && !names_a_call(b"tool-use-id") {
        return;
    }
    let Ok(Value::Object(line)) = serde_json::from_slice::<Value>(raw) else {
        return;
    };
    let written_as = line.get("type").and_then(Value::as_str);
    let parts = line
        .get("message")
        .and_then(Value::as_object)
        .and_then(|message| message.get("content"))
        .and_then(Value::as_array);
    for part in parts.into_iter().flatten().filter_map(Value::as_object) {
        let kind = part.get("type").and_then(Value::as_str);
        if kind == Some("tool_use") && written_as == Some("assistant") {
            let since = line.get("timestamp").and_then(Value::as_str);
            let at = since.and_then(epoch_seconds);
            let (Some(since), Some(at), Some(Value::String(id)), Some(Value::String(tool))) =
                (since, at, part.get("id"), part.get("name"))
            else {
                continue;
            };
            if at < started {
                continue;
            }
            let command = part
                .get("input")
                .and_then(Value::as_object)
                .filter(|_| tool == "Bash")
                .and_then(|input| input.get("command"))
                .and_then(Value::as_str);
            calls.start(
                id,
                Call {
                    tool: tool.clone(),
                    command: command.map(shown_command),
                    limit: command.and_then(StallLimit::of),
                    since: since.to_owned(),
                    at,
                    agent: agent.map(str::to_owned),
                },
            );
        } else if kind == Some("tool_result")
            && written_as == Some("user")
            && let Some(Value::String(id)) = part.get("tool_use_id")
        {
            let result = line.get("toolUseResult").and_then(Value::as_object);
            let field = |name: &str| result.and_then(|result| result.get(name));
            if let Some(task) = field("backgroundTaskId").filter(|task| truthy(task)) {
                calls.background.insert(id.clone());
                if let Some(task) = task.as_str() {
                    calls.call_of_task.insert(task.to_owned(), id.clone());
                }
            } else {
                calls.ended.insert(id.clone());
                if field("status").and_then(Value::as_str) == Some("completed")
                    && let Some(agent) = field("agentId").and_then(Value::as_str)
                {
                    let stamp = line
                        .get("timestamp")
                        .and_then(Value::as_str)
                        .and_then(epoch_seconds)
                        .unwrap_or(f64::INFINITY);
                    let latest = calls.ended_agents.entry(agent.to_owned()).or_insert(stamp);
                    *latest = latest.max(stamp);
                }
                if let Some(task) = field("task_id").and_then(Value::as_str) {
                    calls.stopped_tasks.insert(id.clone(), task.to_owned());
                }
            }
        }
    }
    for text in notice_texts(&line) {
        if text.contains("<task-notification>") {
            calls.ended.extend(noticed_ids(text));
        }
    }
}

fn read_calls(
    path: &Path,
    started: f64,
    agent: Option<&str>,
    longest: usize,
    time_left: &TimeLeft<'_>,
    calls: &mut Calls,
) -> Result<(), Error> {
    each_line(path, longest, time_left, |raw| {
        read_line(raw, started, agent, calls);
    })
}

fn main_transcript(projects: &Path, harness_id: &str) -> Option<(PathBuf, OsString)> {
    let mut found = Vec::new();
    for project in names(projects) {
        let directory = projects.join(project);
        for name in names(&directory) {
            let bytes = name.as_bytes();
            if bytes.starts_with(harness_id.as_bytes())
                && bytes.ends_with(b".jsonl")
                && directory.join(&name).is_file()
            {
                found.push((directory.clone(), name));
            }
        }
    }
    let [one] = <[_; 1]>::try_from(found).ok()?;
    Some(one)
}

fn usage_sum(message: &Map<String, Value>) -> Option<u64> {
    let usage = message.get("usage").and_then(Value::as_object)?;
    Some(
        [
            "input_tokens",
            "cache_read_input_tokens",
            "cache_creation_input_tokens",
        ]
        .iter()
        .filter_map(|field| usage.get(*field).and_then(Value::as_u64))
        .fold(0, u64::saturating_add),
    )
}

fn tool_call_line(
    raw: &[u8],
    subagent: bool,
    calls: &mut Vec<ToolCall>,
    end_context: &mut Option<u64>,
) {
    if !raw
        .windows(b"assistant".len())
        .any(|window| window == b"assistant")
    {
        return;
    }
    let Ok(Value::Object(line)) = serde_json::from_slice::<Value>(raw) else {
        return;
    };
    if line.get("type").and_then(Value::as_str) != Some("assistant") {
        return;
    }
    let Some(message) = line.get("message").and_then(Value::as_object) else {
        return;
    };
    if let Some(sum) = usage_sum(message) {
        *end_context = Some(sum);
    }
    let parts = message.get("content").and_then(Value::as_array);
    for part in parts.into_iter().flatten().filter_map(Value::as_object) {
        if part.get("type").and_then(Value::as_str) != Some("tool_use") {
            continue;
        }
        let Some(Value::String(tool)) = part.get("name") else {
            continue;
        };
        let command = part
            .get("input")
            .and_then(Value::as_object)
            .filter(|_| tool == "Bash")
            .and_then(|input| input.get("command"))
            .and_then(Value::as_str);
        calls.push(ToolCall {
            tool: tool.clone(),
            command: command.map(str::to_owned),
            subagent,
        });
    }
}

fn read_tool_calls(
    path: &Path,
    subagent: bool,
    longest: usize,
    time_left: &TimeLeft<'_>,
    calls: &mut Vec<ToolCall>,
) -> Result<Option<u64>, Error> {
    let mut end_context = None;
    each_line(path, longest, time_left, |raw| {
        tool_call_line(raw, subagent, calls, &mut end_context);
    })?;
    Ok(end_context)
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AgentRun {
    pub prompts: Vec<String>,
    pub tool_uses: u64,
    pub model: Option<String>,
    pub last_reply: Option<String>,
    pub handback: Option<String>,
}

const HANDBACK_TOOL: &str = "SubagentHandback";
const HANDBACK_REMINDER: &str =
    "<system-reminder>\nYour final report is delivered through SubagentHandback";
const HANDBACK_BOUNCE: &str = "[handback-send-enforce] Your report has not been delivered.";
const RETRY_NUDGE: &str =
    "The previous response failed to produce a valid tool call. Please retry the tool call now.";
const TASK_NOTIFICATION: &str = "task-notification";

fn harness_note(line: &Map<String, Value>, content: &Value) -> bool {
    if line.get("isMeta") != Some(&Value::Bool(true)) {
        return false;
    }
    let from_a_task = line
        .get("origin")
        .and_then(|origin| origin.get("kind"))
        .and_then(Value::as_str)
        == Some(TASK_NOTIFICATION);
    let text = content.as_str().map(str::trim);
    from_a_task
        || text == Some(RETRY_NUDGE)
        || text.is_some_and(|text| {
            text.starts_with(HANDBACK_REMINDER) || text.starts_with(HANDBACK_BOUNCE)
        })
}

fn text_of(content: &Value) -> Option<String> {
    let text = match content {
        Value::String(text) => text.clone(),
        Value::Array(parts) => parts
            .iter()
            .filter_map(Value::as_object)
            .filter(|part| part.get("type").and_then(Value::as_str) == Some("text"))
            .filter_map(|part| part.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join("\n"),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::Object(_) => return None,
    };
    (!text.trim().is_empty()).then_some(text)
}

fn read_agent_line(raw: &[u8], run: &mut AgentRun) {
    let Ok(Value::Object(line)) = serde_json::from_slice::<Value>(raw) else {
        return;
    };
    let Some(message) = line.get("message").and_then(Value::as_object) else {
        return;
    };
    let Some(content) = message.get("content") else {
        return;
    };
    let parts = content.as_array().map_or(&[][..], Vec::as_slice);
    let has = |kind: &str| {
        parts
            .iter()
            .filter_map(Value::as_object)
            .any(|part| part.get("type").and_then(Value::as_str) == Some(kind))
    };
    let is_harness_note = harness_note(&line, content);
    match line.get("type").and_then(Value::as_str) {
        Some("user") if !has("tool_result") && !is_harness_note => {
            run.prompts.extend(text_of(content));
        }
        Some("assistant") => {
            let mut uses = 0_u64;
            for part in parts
                .iter()
                .filter_map(Value::as_object)
                .filter(|part| part.get("type").and_then(Value::as_str) == Some("tool_use"))
            {
                if part.get("name").and_then(Value::as_str) == Some(HANDBACK_TOOL) {
                    let report = part
                        .get("input")
                        .and_then(|input| input.get("message"))
                        .and_then(Value::as_str)
                        .filter(|report| !report.trim().is_empty());
                    if let Some(report) = report {
                        run.handback = Some(report.to_owned());
                    }
                } else {
                    uses = uses.saturating_add(1);
                }
            }
            run.tool_uses = run.tool_uses.saturating_add(uses);
            if let Some(model) = message
                .get("model")
                .and_then(Value::as_str)
                .filter(|model| !model.is_empty() && !model.starts_with('<'))
            {
                run.model = Some(model.to_owned());
            }
            if let Some(text) = text_of(content) {
                run.last_reply = Some(text);
            }
        }
        _ => {}
    }
}

pub fn agent_run(path: &Path, limit: Duration) -> Result<AgentRun, Error> {
    fs::metadata(path).map_err(|error| unavailable(FileAction::Read, path, &error))?;
    let time_left = TimeLeft::of("the agent transcript", limit);
    let mut run = AgentRun::default();
    each_line(path, LONGEST_LINE, &time_left, |raw| {
        read_agent_line(raw, &mut run);
    })?;
    Ok(run)
}

pub fn tool_calls(
    projects: &Path,
    harness_id: &str,
    limit: Duration,
) -> Result<Option<SessionCalls>, Error> {
    let time_left = TimeLeft::of(harness_id, limit);
    if !is_session_id(harness_id) {
        return Ok(None);
    }
    let Some((directory, name)) = main_transcript(projects, harness_id) else {
        return Ok(None);
    };
    let main = directory.join(&name);
    let mut calls = Vec::new();
    let end_context = read_tool_calls(&main, false, LONGEST_LINE, &time_left, &mut calls)?;
    if let Some(stem) = main.file_stem() {
        let subagents = directory.join(stem).join("subagents");
        for name in names(&subagents) {
            if name.as_bytes().ends_with(b".jsonl") {
                read_tool_calls(
                    &subagents.join(name),
                    true,
                    LONGEST_LINE,
                    &time_left,
                    &mut calls,
                )?;
            }
        }
    }
    Ok(Some(SessionCalls { calls, end_context }))
}

pub fn activity(
    projects: &Path,
    session: &SessionListing,
    parse_after: Duration,
    limit: Duration,
    now: SystemTime,
) -> Result<Option<Activity>, Error> {
    let Some(session_id) = session.session_id.as_deref().filter(|id| is_session_id(id)) else {
        return Ok(None);
    };
    let time_left = TimeLeft::of(session_id, limit);
    let mut paths = Vec::new();
    let mut newest: Option<f64> = None;
    for path in transcript_paths(projects, session_id) {
        let modified = match fs::metadata(&path).and_then(|metadata| metadata.modified()) {
            Ok(modified) => modified,
            Err(error) if error.kind() == io::ErrorKind::NotFound => continue,
            Err(error) => return Err(unavailable(FileAction::Read, &path, &error)),
        };
        let modified = epoch(modified);
        newest = Some(newest.map_or(modified, |newest| newest.max(modified)));
        paths.push(path);
    }
    let Some(newest) = newest else {
        return Ok(None);
    };
    let Some(started_at) = session.started_at else {
        return Err(Error::from(HarnessReason::NoStartedAt(
            session_id.chars().take(8).collect(),
        )));
    };
    let now = epoch(now);
    let quiet = whole_seconds(now - newest);
    if (quiet as f64) < parse_after.as_secs_f64() {
        return Ok(Some(Activity {
            quiet,
            running: None,
        }));
    }
    let started = started_at as f64 / 1000.0;
    let mut calls = Calls::default();
    for path in &paths {
        read_calls(
            path,
            started,
            subagent_id(projects, path).as_deref(),
            LONGEST_LINE,
            &time_left,
            &mut calls,
        )?;
    }
    calls.end_stopped();
    let Calls {
        order,
        mut by_id,
        background,
        ended,
        ended_agents,
        ..
    } = calls;
    let mut running: Vec<(String, Call)> = order
        .into_iter()
        .filter(|id| !ended.contains(id))
        .filter_map(|id| by_id.remove(&id).map(|call| (id, call)))
        .filter(|(_, call)| {
            call.agent
                .as_ref()
                .and_then(|agent| ended_agents.get(agent))
                .is_none_or(|ended_at| call.at > *ended_at)
        })
        .collect();
    running.sort_by(|(_, one), (_, other)| one.at.total_cmp(&other.at));
    Ok(Some(Activity {
        quiet,
        running: Some(
            running
                .into_iter()
                .map(|(id, call)| RunningCall {
                    tool: call.tool,
                    command: call.command,
                    limit: call.limit,
                    background: background.contains(&id),
                    since: call.since,
                    seconds: whole_seconds(now - call.at),
                    subagent: call.agent.is_some(),
                })
                .collect(),
        ),
    }))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        clippy::panic,
        reason = "a failed expectation is the test's report"
    )]

    use std::fs;
    use std::io::{self, BufReader, Read};
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Duration;

    use serde_json::json;
    use tracing::{Level, Metadata, Subscriber, span};

    use super::{
        Calls, Line, TimeLeft, is_session_id, next_line, noticed_ids, read_calls, read_tool_calls,
        truthy,
    };

    const LONGEST: usize = 64;

    #[derive(Clone, Default)]
    struct Warnings(Arc<AtomicUsize>);

    impl Subscriber for Warnings {
        fn enabled(&self, _: &Metadata<'_>) -> bool {
            true
        }

        fn new_span(&self, _: &span::Attributes<'_>) -> span::Id {
            span::Id::from_u64(1)
        }

        fn record(&self, _: &span::Id, _: &span::Record<'_>) {}

        fn record_follows_from(&self, _: &span::Id, _: &span::Id) {}

        fn event(&self, event: &tracing::Event<'_>) {
            if *event.metadata().level() == Level::WARN {
                self.0.fetch_add(1, Ordering::SeqCst);
            }
        }

        fn enter(&self, _: &span::Id) {}

        fn exit(&self, _: &span::Id) {}
    }

    struct BreaksAfter(&'static [u8]);

    impl Read for BreaksAfter {
        fn read(&mut self, into: &mut [u8]) -> io::Result<usize> {
            if self.0.is_empty() {
                return Err(io::Error::other("the disk went away"));
            }
            let read = self.0.len().min(into.len());
            into[..read].copy_from_slice(&self.0[..read]);
            self.0 = &self.0[read..];
            Ok(read)
        }
    }

    fn lines(reader: impl Read, longest: usize) -> Vec<(Line, String)> {
        let mut reader = BufReader::with_capacity(4, reader);
        let mut raw = Vec::new();
        let mut read = Vec::new();
        loop {
            let line = next_line(&mut reader, longest, &mut raw).expect("a line");
            read.push((line, String::from_utf8_lossy(&raw).into_owned()));
            if line == Line::End {
                return read;
            }
        }
    }

    fn call(id: &str, tool: &str, filler: usize) -> String {
        let line = json!({
            "type": "assistant",
            "timestamp": "2026-12-10T01:00:00.000Z",
            "filler": "x".repeat(filler),
            "message": {
                "role": "assistant",
                "content": [{"type": "tool_use", "id": id, "name": tool, "input": {}}],
            },
        });
        format!("{line}\n")
    }

    fn calls_around_a_long_line() -> (tempfile::TempDir, std::path::PathBuf, usize) {
        let root = tempfile::tempdir().expect("a temporary directory");
        let path = root.path().join("s.jsonl");
        let short = call("toolu_1", "Read", 0);
        let longest = short.len() + 8;
        let text = [
            short,
            call("toolu_2", "Grep", longest),
            call("toolu_3", "Bash", 0),
        ]
        .concat();
        fs::write(&path, text).expect("the transcript");
        (root, path, longest)
    }

    #[test]
    fn a_line_past_the_longest_is_skipped_and_the_lines_around_it_are_read() {
        assert_eq!(
            lines(&b"ab\n0123456789\ncdef"[..], 4),
            [
                (Line::Kept, "ab\n".to_owned()),
                (Line::Skipped, String::new()),
                (Line::Kept, "cdef".to_owned()),
                (Line::End, String::new()),
            ]
        );
        assert_eq!(
            lines(&b"abcd\nabcde"[..], 4),
            [
                (Line::Kept, "abcd\n".to_owned()),
                (Line::Skipped, String::new()),
                (Line::End, String::new()),
            ]
        );
    }

    #[test]
    fn a_read_that_fails_part_way_is_an_error() {
        let mut reader = BufReader::with_capacity(4, BreaksAfter(b"one\ntw"));
        let mut raw = Vec::new();
        assert_eq!(
            next_line(&mut reader, LONGEST, &mut raw).expect("the first line"),
            Line::Kept
        );
        assert_eq!(raw, b"one\n");
        let failure = next_line(&mut reader, LONGEST, &mut raw).expect_err("the broken read");
        assert_eq!(failure.to_string(), "the disk went away");
    }

    #[test]
    fn the_tool_calls_before_and_after_a_line_past_the_longest_are_read_with_a_warning() {
        let (_root, path, longest) = calls_around_a_long_line();
        let time_left = TimeLeft::of("0b5e7a1d", Duration::from_secs(30));
        let mut calls = Vec::new();
        let warnings = Warnings::default();
        tracing::subscriber::with_default(warnings.clone(), || {
            read_tool_calls(&path, false, longest, &time_left, &mut calls).expect("the read")
        });
        let tools: Vec<&str> = calls.iter().map(|call| call.tool.as_str()).collect();
        assert_eq!(tools, ["Read", "Bash"]);
        assert_eq!(warnings.0.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn the_running_calls_before_and_after_a_line_past_the_longest_are_read() {
        let (_root, path, longest) = calls_around_a_long_line();
        let time_left = TimeLeft::of("0b5e7a1d", Duration::from_secs(30));
        let mut calls = Calls::default();
        let warnings = Warnings::default();
        tracing::subscriber::with_default(warnings.clone(), || {
            read_calls(&path, 0.0, None, longest, &time_left, &mut calls).expect("the read");
        });
        assert_eq!(calls.order, ["toolu_1", "toolu_3"]);
        assert_eq!(warnings.0.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn a_notice_names_each_tool_call_id_between_its_tags() {
        assert_eq!(
            noticed_ids(
                "<task-notification><tool-use-id>toolu_01</tool-use-id> and \
                 <tool-use-id>toolu_02</tool-use-id></task-notification>"
            ),
            ["toolu_01", "toolu_02"]
        );
    }

    #[test]
    fn a_notice_id_with_space_or_markup_or_past_200_characters_is_not_read() {
        let long = "x".repeat(201);
        let longest = "é".repeat(200);
        for text in [
            "<tool-use-id></tool-use-id>".to_owned(),
            "<tool-use-id>a b</tool-use-id>".to_owned(),
            "<tool-use-id>a\u{1f}b</tool-use-id>".to_owned(),
            "<tool-use-id>a<b</tool-use-id>".to_owned(),
            "<tool-use-id>open".to_owned(),
            format!("<tool-use-id>{long}</tool-use-id>"),
        ] {
            assert_eq!(noticed_ids(&text), Vec::<String>::new(), "{text}");
        }
        assert_eq!(
            noticed_ids(&format!("<tool-use-id>{longest}</tool-use-id>")),
            [longest]
        );
        assert_eq!(
            noticed_ids("<tool-use-id><tool-use-id>inner</tool-use-id>"),
            ["inner"]
        );
    }

    #[test]
    fn a_background_task_id_counts_when_python_would_call_it_true() {
        for value in [
            json!("t1"),
            json!(1),
            json!(-0.5),
            json!(true),
            json!([0]),
            json!({"a": 0}),
        ] {
            assert!(truthy(&value), "{value}");
        }
        for value in [
            json!(null),
            json!(""),
            json!(0),
            json!(0.0),
            json!(false),
            json!([]),
            json!({}),
        ] {
            assert!(!truthy(&value), "{value}");
        }
    }

    #[test]
    fn a_session_id_is_letters_digits_and_dashes() {
        assert!(is_session_id("0b5e7a1d-2c3d-4e5f-8a9b-0c1d2e3f4a5b"));
        for text in ["", "../x", "a/b", "a.b", "a b", "é"] {
            assert!(!is_session_id(text), "{text}");
        }
    }
}
