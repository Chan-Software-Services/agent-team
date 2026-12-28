use std::collections::HashMap;
use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::ser::Formatter;
use serde_json::{Map, Value};
use team_model::canonical::{RepoMoves, as_read};
use team_model::chain::{self, lines};
use team_model::contract::CONTRACT;
use team_model::error::{Error, FileAction, LedgerReason, PlatformReason, Reason};
use team_model::lifecycle::{LifecycleReport, LifecycleState, TABLE};
use team_model::plan::Plan;
use team_model::rename::{version_1_names, wire_upcast};
use team_model::upcast::{CURRENT_VERSION, upcast};
use team_platform::Platform;
use team_platform::lock::LockGuard;

pub const LEDGER: &str = "ledger.jsonl";

pub const LOCK: &str = "ledger.jsonl.lock";

pub const LIFECYCLE_FROM_SETTING: &str = "TEAM_LIFECYCLE_FROM";

pub const TAIL_BYTES: u64 = 64 * 1024;

const NOT_JSON: &str = "not JSON";

const GONE_CHECK_EVERY: Duration = Duration::from_millis(100);

const TORN_WAIT: Duration = Duration::from_secs(10);

const TORN_NAME_DIGITS: usize = 12;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Appended {
    pub push: bool,
    pub inbox: bool,
    pub task: String,
    pub kind: String,
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cut {
    pub at: u64,
    pub bytes: u64,
    pub lines: u64,
    pub kept: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct BadLine {
    pub line: usize,
    pub problems: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ContractReport {
    pub total: usize,
    pub bad: Vec<BadLine>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct TaskFold {
    pub task: String,
    pub lifecycle: Value,
    pub plan_approval: Value,
}

#[must_use]
pub fn ledger_path(home: &Path) -> PathBuf {
    home.join(LEDGER)
}

#[must_use]
pub fn lock_path(home: &Path) -> PathBuf {
    home.join(LOCK)
}

#[must_use]
pub fn lifecycle_from(setting: Option<&str>) -> Option<&str> {
    match setting {
        Some("null") => None,
        Some(from) if !from.is_empty() => Some(from),
        Some(_) | None => TABLE.lifecycle_from,
    }
}

#[must_use]
pub fn lifecycle_from_environment() -> Option<String> {
    let setting = std::env::var(LIFECYCLE_FROM_SETTING).ok();
    lifecycle_from(setting.as_deref()).map(str::to_owned)
}

struct JqFormatter;

impl Formatter for JqFormatter {
    fn write_string_fragment<W>(&mut self, writer: &mut W, fragment: &str) -> io::Result<()>
    where
        W: ?Sized + io::Write,
    {
        let mut parts = fragment.split('\u{7f}');
        if let Some(first) = parts.next() {
            writer.write_all(first.as_bytes())?;
        }
        for part in parts {
            writer.write_all(b"\\u007f")?;
            writer.write_all(part.as_bytes())?;
        }
        Ok(())
    }
}

#[must_use]
pub fn compact(value: &Value) -> String {
    let mut bytes = Vec::new();
    let mut serializer = serde_json::Serializer::with_formatter(&mut bytes, JqFormatter);
    match value.serialize(&mut serializer) {
        Ok(()) => String::from_utf8(bytes).unwrap_or_else(|_| value.to_string()),
        Err(_) => value.to_string(),
    }
}

pub fn one_object(input: &str) -> Result<Map<String, Value>, Error> {
    let shown = input.strip_suffix('\n').unwrap_or(input).to_owned();
    let mut objects = Vec::new();
    for value in serde_json::Deserializer::from_str(input).into_iter::<Value>() {
        match value {
            Ok(Value::Object(object)) => objects.push(object),
            Ok(
                Value::Null
                | Value::Bool(_)
                | Value::Number(_)
                | Value::String(_)
                | Value::Array(_),
            ) => {}
            Err(_) => return Err(Error::from(LedgerReason::NotAJsonObject(shown))),
        }
    }
    let mut objects = objects.into_iter();
    match (objects.next(), objects.next()) {
        (Some(object), None) => Ok(object),
        (None, _) => Err(Error::from(LedgerReason::NotAJsonObject(shown))),
        (Some(_), Some(_)) => Err(Error::from(LedgerReason::NotOneJsonObject(shown))),
    }
}

fn holds(line: &[u8], text: &[u8]) -> bool {
    !text.is_empty() && line.windows(text.len()).any(|window| window == text)
}

pub(crate) fn not_newer(number: usize, line: &Value) -> Result<(), Error> {
    match line.get("v").and_then(Value::as_u64) {
        Some(version) if version > CURRENT_VERSION => Err(Error::from(LedgerReason::NewerSchema {
            line: number,
            version,
        })),
        Some(_) | None => Ok(()),
    }
}

fn not_newer_raw(number: usize, line: &[u8]) -> Result<(), Error> {
    if !holds(line, b"\"v\"") {
        return Ok(());
    }
    match serde_json::from_slice::<Value>(line) {
        Ok(value) => not_newer(number, &value),
        Err(_) => Ok(()),
    }
}

fn under_lock(wait: Option<Duration>) -> impl Fn(Error) -> Error {
    move |error| {
        if let Reason::Platform(PlatformReason::LockWaitExpired { .. }) = error.reason {
            Error::from(LedgerReason::LedgerLockHeld(wait))
        } else if let Reason::Platform(PlatformReason::PathUnavailable {
            action,
            path,
            cause,
        }) = error.reason
        {
            Error::from(LedgerReason::LedgerUnwritable {
                action,
                path,
                cause,
            })
        } else {
            error
        }
    }
}

fn lock_unless_gone(
    platform: &dyn Platform,
    lock: &Path,
    wait: Option<Duration>,
    gone: &dyn Fn() -> bool,
) -> Result<LockGuard, Error> {
    let deadline = wait.map(|wait| Instant::now() + wait);
    loop {
        if gone() {
            return Err(Error::from(LedgerReason::CallerGone));
        }
        let slice = deadline.map_or(GONE_CHECK_EVERY, |deadline| {
            deadline
                .saturating_duration_since(Instant::now())
                .min(GONE_CHECK_EVERY)
        });
        match platform.lock_exclusive(lock, Some(slice)) {
            Err(error)
                if matches!(
                    error.reason,
                    Reason::Platform(PlatformReason::LockWaitExpired { .. })
                ) && deadline.is_none_or(|deadline| Instant::now() < deadline) => {}
            Ok(_) if gone() => return Err(Error::from(LedgerReason::CallerGone)),
            taken => return taken,
        }
    }
}

fn text_of<'line>(object: &'line Map<String, Value>, key: &str) -> &'line str {
    object.get(key).and_then(Value::as_str).unwrap_or_default()
}

pub(crate) struct Locked {
    ledger: PathBuf,
    wait: Option<Duration>,
    _guard: LockGuard,
}

pub(crate) struct Written {
    pub(crate) lines: Vec<String>,
    pub(crate) appended: Vec<Appended>,
}

impl Locked {
    pub(crate) fn take(
        platform: &dyn Platform,
        home: &Path,
        wait: Option<Duration>,
        gone: &dyn Fn() -> bool,
    ) -> Result<Locked, Error> {
        let guard =
            lock_unless_gone(platform, &lock_path(home), wait, gone).map_err(under_lock(wait))?;
        Ok(Locked {
            ledger: ledger_path(home),
            wait,
            _guard: guard,
        })
    }

    pub(crate) fn tail_head(&self, platform: &dyn Platform) -> Result<String, Error> {
        prev_from_tail(platform, &self.ledger, &under_lock(self.wait))
    }

    pub(crate) fn write(
        &self,
        platform: &dyn Platform,
        events: Vec<Map<String, Value>>,
        warnings: Vec<Vec<String>>,
        writer: &str,
        mut prev: String,
    ) -> Result<Written, Error> {
        let mut appended = Vec::with_capacity(events.len());
        let mut lines = Vec::with_capacity(events.len());
        for (object, warnings) in events.into_iter().zip(warnings) {
            let task = text_of(&object, "task").to_owned();
            let kind = text_of(&object, "event").to_owned();
            let spec = CONTRACT.kind(&kind);
            let line = chained_line(object, writer, prev);
            prev = chain::sha256_hex(line.as_bytes());
            lines.push(line);
            appended.push(Appended {
                push: spec.is_some_and(|spec| spec.push),
                inbox: spec.is_some_and(|spec| spec.inbox),
                task,
                kind,
                warnings,
            });
        }
        let bytes: Vec<&[u8]> = lines.iter().map(String::as_bytes).collect();
        platform
            .append_lines(&self.ledger, &bytes)
            .map_err(under_lock(self.wait))?;
        Ok(Written { lines, appended })
    }
}

pub(crate) fn contracted(input: &str, writer: &str) -> Result<Map<String, Value>, Error> {
    let event = written(Value::Object(one_object(input)?), writer)?;
    let Value::Object(object) = event else {
        return Err(Error::from(LedgerReason::NotAJsonObject(input.to_owned())));
    };
    Ok(object)
}

pub fn written(event: Value, writer: &str) -> Result<Value, Error> {
    let old = version_1_names(&event);
    if !old.is_empty() {
        return Err(Error::from(LedgerReason::EventRefused(old)));
    }
    let event = wire_upcast(&event);
    let problems = CONTRACT.append_problems(&event, writer);
    if !problems.is_empty() {
        return Err(Error::from(LedgerReason::EventRefused(problems)));
    }
    reads_back(&event, writer)?;
    Ok(event)
}

fn reads_back(event: &Value, writer: &str) -> Result<(), Error> {
    let mut stored = event.clone();
    if let Value::Object(fields) = &mut stored {
        stamp(fields, writer);
    }
    let Err(error) = upcast(1, &stored) else {
        return Ok(());
    };
    Err(Error::from(LedgerReason::EventRefused(vec![format!(
        "teamd could not read it back: {}",
        reader_problem(&error)
    )])))
}

pub(crate) fn reader_problem(error: &Error) -> String {
    if let Reason::Ledger(LedgerReason::UnreadableLine { problem, .. }) = &error.reason {
        problem.clone()
    } else {
        error.to_string()
    }
}

pub(crate) fn lifecycle_warnings(
    lifecycles: &HashMap<String, LifecycleState>,
    writer: &str,
    events: &[Map<String, Value>],
    lifecycle_from: Option<&str>,
) -> Result<Vec<Vec<String>>, Error> {
    let held_to_lifecycle = TABLE.refusing_writers.contains(&writer)
        || events.iter().any(|event| event.contains_key("report_id"));
    if !held_to_lifecycle {
        return Ok(vec![Vec::new(); events.len()]);
    }
    let moves = RepoMoves::embedded();
    let mut states: HashMap<&str, LifecycleState> = HashMap::new();
    events
        .iter()
        .map(|object| {
            let task = text_of(object, "task");
            let state = states
                .entry(task)
                .or_insert_with(|| lifecycles.get(task).cloned().unwrap_or_default());
            let event = moves.canonical_event(&Value::Object(object.clone()));
            let problems = TABLE.problems(state, &event);
            TABLE.step(state, &event);
            refused_or_warned(writer, text_of(object, "ts"), problems, lifecycle_from)
        })
        .collect()
}

fn refused_or_warned(
    writer: &str,
    ts: &str,
    problems: Vec<String>,
    lifecycle_from: Option<&str>,
) -> Result<Vec<String>, Error> {
    match lifecycle_from {
        Some(from) if !problems.is_empty() && ts >= from => {
            Err(Error::from(LedgerReason::LifecycleRefused(problems)))
        }
        Some(_) | None => {
            let from = lifecycle_from.unwrap_or("not set yet");
            Ok(problems
                .into_iter()
                .map(|problem| {
                    format!(
                        "{writer}: lifecycle: {problem} (logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, {from})"
                    )
                })
                .collect())
        }
    }
}

fn stamp(object: &mut Map<String, Value>, writer: &str) {
    object.insert("writer".to_owned(), Value::from(writer));
    object.insert("v".to_owned(), Value::from(CURRENT_VERSION));
}

fn chained_line(mut object: Map<String, Value>, writer: &str, prev: String) -> String {
    stamp(&mut object, writer);
    object.insert("prev".to_owned(), Value::from(prev));
    compact(&Value::Object(object))
}

fn torn_at(ledger: &[u8]) -> Option<usize> {
    if ledger.is_empty() || ledger.ends_with(b"\n") {
        return None;
    }
    let newline = ledger.iter().rposition(|byte| *byte == b'\n');
    Some(newline.map_or(0, |newline| newline + 1))
}

pub(crate) fn torn(ledger: &[u8]) -> Result<(), Error> {
    match torn_at(ledger) {
        None => Ok(()),
        Some(start) => Err(Error::from(LedgerReason::LedgerTorn(start as u64))),
    }
}

pub fn cut_torn(platform: &dyn Platform, home: &Path) -> Result<Option<Cut>, Error> {
    let path = ledger_path(home);
    let read = || platform.read(&path).map(Option::unwrap_or_default);
    if torn_at(&read()?).is_none() {
        return Ok(None);
    }
    let _locked = Locked::take(platform, home, Some(TORN_WAIT), &|| false)?;
    let ledger = read()?;
    let Some(start) = torn_at(&ledger) else {
        return Ok(None);
    };
    let (whole, torn) = ledger.split_at(start);
    let hash = chain::sha256_hex(torn);
    let kept = platform.state_dir().join(format!(
        "ledger-torn-{start}-{}",
        hash.chars().take(TORN_NAME_DIGITS).collect::<String>()
    ));
    platform.replace_atomically(&kept, torn)?;
    platform.replace_atomically(&path, whole)?;
    Ok(Some(Cut {
        at: start as u64,
        bytes: torn.len() as u64,
        lines: lines(whole).count() as u64,
        kept,
    }))
}

fn prev_of_whole(ledger: &[u8]) -> Result<String, Error> {
    torn(ledger)?;
    if let Some(line) = chain::last_line(ledger) {
        let number = ledger.iter().filter(|byte| **byte == b'\n').count();
        not_newer_raw(number, line)?;
    }
    Ok(chain::prev(ledger))
}

fn prev_from_tail(
    platform: &dyn Platform,
    ledger: &Path,
    failed: &impl Fn(Error) -> Error,
) -> Result<String, Error> {
    let whole = || -> Result<String, Error> {
        let bytes = platform.read(ledger).map_err(failed)?.unwrap_or_default();
        prev_of_whole(&bytes)
    };
    let Some(tail) = platform.read_tail(ledger, TAIL_BYTES).map_err(failed)? else {
        return Ok(chain::prev(b""));
    };
    if (tail.len() as u64) < TAIL_BYTES {
        return prev_of_whole(&tail);
    }
    let Some(body) = tail.strip_suffix(b"\n") else {
        return whole();
    };
    let mut split = body.rsplitn(2, |byte| *byte == b'\n');
    let (Some(line), Some(_)) = (split.next(), split.next()) else {
        return whole();
    };
    if !chain::carries_v(line) {
        return whole();
    }
    match serde_json::from_slice::<Value>(line) {
        Ok(value) if not_newer(0, &value).is_err() => whole(),
        Ok(_) | Err(_) => Ok(chain::sha256_hex(line)),
    }
}

pub fn check(writer: &str, inputs: &str) -> Result<Vec<String>, Error> {
    let mut checked = Vec::new();
    for line in inputs.lines() {
        if line.trim().is_empty() {
            continue;
        }
        let value = match serde_json::from_str::<Value>(line) {
            Ok(Value::Object(object)) => Value::Object(object),
            Ok(
                Value::Null
                | Value::Bool(_)
                | Value::Number(_)
                | Value::String(_)
                | Value::Array(_),
            )
            | Err(_) => return Err(Error::from(LedgerReason::NotAJsonObject(line.to_owned()))),
        };
        checked.push(compact(&written(value, writer)?));
    }
    Ok(checked)
}

pub fn read_ledger(platform: &dyn Platform, path: &Path) -> Result<Vec<u8>, Error> {
    platform.read(path)?.ok_or_else(|| {
        Error::from(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: path.to_path_buf(),
            cause: "it does not exist".to_owned(),
        })
    })
}

pub fn check_contract(platform: &dyn Platform, path: &Path) -> Result<ContractReport, Error> {
    let ledger = read_ledger(platform, path)?;
    let mut breaks: HashMap<usize, Vec<String>> = HashMap::new();
    for found in chain::verify(&ledger) {
        breaks.entry(found.line).or_default().push(found.problem);
    }
    let mut total = 0;
    let mut bad = Vec::new();
    for (index, line) in lines(&ledger).enumerate() {
        total += 1;
        let number = index + 1;
        let mut problems = match serde_json::from_slice::<Value>(line) {
            Ok(value) => {
                not_newer(number, &value)?;
                CONTRACT.check_problems(&wire_upcast(&value))
            }
            Err(_) => vec![NOT_JSON.to_owned()],
        };
        problems.extend(breaks.remove(&number).unwrap_or_default());
        if !problems.is_empty() {
            bad.push(BadLine {
                line: number,
                problems,
            });
        }
    }
    Ok(ContractReport { total, bad })
}

pub fn check_lifecycle(
    platform: &dyn Platform,
    path: &Path,
    lifecycle_from: Option<&str>,
) -> Result<LifecycleReport, Error> {
    let ledger = read_ledger(platform, path)?;
    for (index, line) in lines(&ledger).enumerate() {
        not_newer_raw(index + 1, line)?;
    }
    Ok(TABLE.check_lifecycle(&String::from_utf8_lossy(&ledger), lifecycle_from))
}

pub fn task_events(platform: &dyn Platform, path: &Path, task: &str) -> Result<Vec<Value>, Error> {
    let Some(ledger) = platform.read(path)? else {
        return Ok(Vec::new());
    };
    let mut events = Vec::new();
    for (index, line) in lines(&ledger).enumerate() {
        let Ok(value) = serde_json::from_slice::<Value>(line) else {
            continue;
        };
        if value.get("task").and_then(Value::as_str) != Some(task) {
            continue;
        }
        not_newer(index + 1, &value)?;
        events.push(as_read(&value));
    }
    Ok(events)
}

pub fn last_event(
    platform: &dyn Platform,
    path: &Path,
    found: impl Fn(&Value) -> bool,
) -> Result<Option<Value>, Error> {
    let Some(ledger) = platform.read(path)? else {
        return Ok(None);
    };
    let mut last = None;
    for (index, line) in lines(&ledger).enumerate() {
        let Ok(value) = serde_json::from_slice::<Value>(line) else {
            continue;
        };
        not_newer(index + 1, &value)?;
        let value = wire_upcast(&value);
        if found(&value) {
            last = Some(value);
        }
    }
    Ok(last)
}

pub fn by_task(platform: &dyn Platform, path: &Path) -> Result<Vec<(String, Vec<Value>)>, Error> {
    tasks_of(&read_ledger(platform, path)?)
}

pub fn tasks_of(ledger: &[u8]) -> Result<Vec<(String, Vec<Value>)>, Error> {
    let mut order: Vec<String> = Vec::new();
    let mut tasks: HashMap<String, Vec<Value>> = HashMap::new();
    for (index, line) in lines(ledger).enumerate() {
        let Ok(value) = serde_json::from_slice::<Value>(line) else {
            continue;
        };
        let Some(task) = value.get("task").and_then(Value::as_str).map(str::to_owned) else {
            continue;
        };
        not_newer(index + 1, &value)?;
        let events = tasks.entry(task.clone()).or_insert_with(|| {
            order.push(task);
            Vec::new()
        });
        events.push(as_read(&value));
    }
    Ok(order
        .into_iter()
        .map(|task| {
            let events = tasks.remove(&task).unwrap_or_default();
            (task, events)
        })
        .collect())
}

pub fn fold(platform: &dyn Platform, path: &Path) -> Result<Vec<TaskFold>, Error> {
    Ok(by_task(platform, path)?
        .into_iter()
        .map(|(task, events)| TaskFold {
            lifecycle: TABLE.fold(&events).to_json(),
            plan_approval: Plan::fold(&events).approval_json(),
            task,
        })
        .collect())
}
