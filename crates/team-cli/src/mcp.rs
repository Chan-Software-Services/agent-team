use std::hash::{BuildHasher, Hasher};
use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError, REPORT_WAIT};
use team_api::report_tool::tool_schema;
use team_model::error::{Class, Error, FileAction, PlatformReason};
use team_model::ids::{TaskId, Ts};
use team_model::report::{Body, Outcome, Report, Verdict, report_id};
use team_platform::Platform;

const PROTOCOL: &str = "2025-06-18";

const TOOL: &str = "report";

const LOAD_CHECK_TASK: &str = "T0";

const LOAD_CHECK_REFUSAL: &str =
    "refused: T0 is the load check, which has no task to report to: nothing was sent";

const RESEND_WAITS: [u64; 5] = [1, 2, 4, 8, 15];

const LAST_RESEND_WAIT: u64 = 15;

const SEND_AT_LEAST: Duration = Duration::from_secs(1);

const TOOL_DESCRIPTION: &str = "Send the coordinator a report: its kind and that kind's fields. The answer says what was recorded, or each problem that refused it.";

pub trait Clock {
    fn now(&self) -> Instant;
}

pub trait Sleeper {
    fn sleep(&self, wait: Duration);
}

pub struct SystemClock;

impl Clock for SystemClock {
    fn now(&self) -> Instant {
        Instant::now()
    }
}

pub struct ThreadSleeper;

impl Sleeper for ThreadSleeper {
    fn sleep(&self, wait: Duration) {
        std::thread::sleep(wait);
    }
}

pub struct Server<'a> {
    pub platform: &'a dyn Platform,
    pub task: Option<TaskId>,
    pub session: String,
    pub session_id: Option<String>,
    pub resend_for: Duration,
    pub clock: &'a dyn Clock,
    pub sleeper: &'a dyn Sleeper,
    pub unanswered: Vec<Report>,
}

pub fn task_of(text: String) -> Result<Option<TaskId>, Error> {
    if text == LOAD_CHECK_TASK {
        return Ok(None);
    }
    TaskId::new(text).map(Some)
}

impl Server<'_> {
    pub fn serve(&mut self, input: &mut dyn BufRead, output: &mut dyn Write) -> Result<(), Error> {
        let mut line = String::new();
        loop {
            line.clear();
            let read = input
                .read_line(&mut line)
                .map_err(|error| stream_failed(FileAction::Read, "/dev/stdin", &error))?;
            if read == 0 {
                return Ok(());
            }
            if line.trim().is_empty() {
                continue;
            }
            if let Some(answer) = self.answer(&line) {
                writeln!(output, "{answer}")
                    .and_then(|()| output.flush())
                    .map_err(|error| stream_failed(FileAction::Append, "/dev/stdout", &error))?;
            }
        }
    }

    fn answer(&mut self, line: &str) -> Option<Value> {
        let request: Value = match serde_json::from_str(line) {
            Ok(request) => request,
            Err(cause) => {
                return Some(failure(
                    &Value::Null,
                    -32700,
                    &format!("parse error: {cause}"),
                ));
            }
        };
        let id = request.get("id")?.clone();
        let params = request.get("params").cloned().unwrap_or(Value::Null);
        let result = match request.get("method").and_then(Value::as_str) {
            Some("initialize") => json!({
                "protocolVersion": params
                    .get("protocolVersion")
                    .and_then(Value::as_str)
                    .unwrap_or(PROTOCOL),
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "team", "version": env!("CARGO_PKG_VERSION")},
            }),
            Some("ping") => json!({}),
            Some("tools/list") => json!({
                "tools": [{
                    "name": TOOL,
                    "description": TOOL_DESCRIPTION,
                    "inputSchema": tool_schema(),
                }],
            }),
            Some("tools/call") => match params.get("name").and_then(Value::as_str) {
                Some(TOOL) => self.call(params.get("arguments").cloned().unwrap_or(Value::Null)),
                other => {
                    return Some(failure(
                        &id,
                        -32602,
                        &format!(
                            "no tool {}: the one tool is {TOOL}",
                            other.unwrap_or("named")
                        ),
                    ));
                }
            },
            other => {
                return Some(failure(
                    &id,
                    -32601,
                    &format!("no method {}", other.unwrap_or("named")),
                ));
            }
        };
        Some(json!({"jsonrpc": "2.0", "id": id, "result": result}))
    }

    fn call(&mut self, arguments: Value) -> Value {
        let body: Body = match serde_json::from_value(arguments) {
            Ok(body) => body,
            Err(cause) => return text(&format!("refused: {cause}"), true),
        };
        let Some(task) = self.task.clone() else {
            return text(LOAD_CHECK_REFUSAL, true);
        };
        let report = self.unanswered_or_new(&task, body);
        let began = self.clock.now();
        let mut waits = RESEND_WAITS
            .into_iter()
            .chain(std::iter::repeat(LAST_RESEND_WAIT));
        loop {
            let left = self
                .resend_for
                .saturating_sub(self.clock.now().saturating_duration_since(began));
            let error = match self.send(&report, left.clamp(SEND_AT_LEAST, REPORT_WAIT)) {
                Ok(verdict) => {
                    self.answered(&report);
                    return said(&verdict);
                }
                Err(error) if error.class() == Class::Refused => {
                    self.answered(&report);
                    return text(&format!("refused: {error}"), true);
                }
                Err(error) => error,
            };
            let passed = self.clock.now().saturating_duration_since(began);
            match waits.next() {
                Some(wait) if passed < self.resend_for => {
                    self.sleeper
                        .sleep(Duration::from_secs(wait).min(self.resend_for - passed));
                }
                Some(_) | None => {
                    return text(
                        &format!(
                            "teamd has not answered report {id} in {seconds}s: {error}; it is not recorded yet; report it again with the same kind and fields once teamd serves, which sends it under the same id so it is logged once, and meanwhile follow sops/worker-events.md's \"Report tool\"",
                            id = report.id,
                            seconds = passed.as_secs(),
                        ),
                        true,
                    );
                }
            }
        }
    }

    fn unanswered_or_new(&mut self, task: &TaskId, body: Body) -> Report {
        if let Some(kept) = self.unanswered.iter().find(|kept| kept.body == body) {
            return kept.clone();
        }
        let report = self.report(task, body);
        self.unanswered.push(report.clone());
        report
    }

    fn answered(&mut self, report: &Report) {
        self.unanswered.retain(|kept| kept.id != report.id);
    }

    fn report(&self, task: &TaskId, body: Body) -> Report {
        let now = SystemTime::now();
        let at = Ts::at(now);
        Report {
            id: report_id(&at, random(now)),
            task: task.to_string(),
            session: self.session.clone(),
            session_id: self.session_id.clone(),
            body,
            at: at.to_string(),
        }
    }

    fn send(&self, report: &Report, wait: Duration) -> Result<Verdict, ClientError> {
        let began = self.clock.now();
        let client = Client::connect_within(
            &self.platform.runtime_dir(),
            &self.platform.team_home()?,
            wait,
        )?;
        let spent = self.clock.now().saturating_duration_since(began);
        client.report(report, wait.saturating_sub(spent).max(SEND_AT_LEAST))
    }
}

fn said(verdict: &Verdict) -> Value {
    match verdict.outcome {
        Outcome::Recorded => {
            let events: Vec<String> = verdict.events.iter().map(Value::to_string).collect();
            text(&format!("recorded: {}", events.join("; ")), false)
        }
        Outcome::Refused => text(&format!("refused: {}", verdict.problems.join("; ")), true),
    }
}

fn text(words: &str, error: bool) -> Value {
    json!({"content": [{"type": "text", "text": words}], "isError": error})
}

fn failure(id: &Value, code: i64, message: &str) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})
}

fn random(now: SystemTime) -> u32 {
    let mut hasher = std::collections::hash_map::RandomState::new().build_hasher();
    hasher.write_u128(
        now.duration_since(SystemTime::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos(),
    );
    hasher.write_u32(std::process::id());
    u32::try_from(hasher.finish() & 0x00ff_ffff).unwrap_or(0)
}

fn stream_failed(action: FileAction, path: impl Into<PathBuf>, error: &std::io::Error) -> Error {
    Error::from(PlatformReason::PathUnavailable {
        action,
        path: path.into(),
        cause: error.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use team_platform::fake::{FakePlatform, Operation};

    use super::*;

    fn exchange(platform: &FakePlatform, lines: &[Value]) -> Vec<Value> {
        let mut server = Server {
            platform,
            task: Some(TaskId::new("T4").expect("task")),
            session: "T4-builder-02".to_owned(),
            session_id: None,
            resend_for: Duration::from_secs(1),
            clock: &SystemClock,
            sleeper: &ThreadSleeper,
            unanswered: Vec::new(),
        };
        let mut input: Vec<u8> = Vec::new();
        for line in lines {
            input.extend(format!("{line}\n").bytes());
        }
        input.extend(b"\n{not json\n");
        let mut output = Vec::new();
        server
            .serve(&mut input.as_slice(), &mut output)
            .expect("serves");
        String::from_utf8(output)
            .expect("utf-8")
            .lines()
            .map(|line| serde_json::from_str(line).expect("one JSON answer a line"))
            .collect()
    }

    #[test]
    fn arguments_no_report_kind_takes_are_refused_and_sent_nowhere() {
        let root = tempfile::tempdir().expect("tempdir");
        let platform = FakePlatform::new(root.path()).expect("platform");
        let call = |arguments: Value| {
            json!({"jsonrpc": "2.0", "id": "c", "method": "tools/call",
                "params": {"name": "report", "arguments": arguments}})
        };

        let answers = exchange(
            &platform,
            &[
                call(json!({"kind": "paused", "fields": {"why": "x", "more": 1}})),
                call(json!({"kind": "shrug", "fields": {}})),
                call(json!({"kind": "blocked", "fields": {"what": "push"}})),
            ],
        );

        assert!(
            !platform
                .operations()
                .iter()
                .any(|operation| matches!(operation, Operation::RuntimeDir | Operation::TeamHome)),
            "{:?}",
            platform.operations()
        );
        for answer in &answers[..3] {
            let said = answer["result"]["content"][0]["text"]
                .as_str()
                .expect("text");
            assert!(said.starts_with("refused: "), "{said}");
            assert_eq!(answer["result"]["isError"], json!(true), "{answer}");
        }
    }

    #[test]
    fn the_handshake_lists_the_one_tool_and_refuses_what_is_no_method_or_tool() {
        let root = tempfile::tempdir().expect("tempdir");
        let platform = FakePlatform::new(root.path()).expect("platform");

        let answers = exchange(
            &platform,
            &[
                json!({"jsonrpc": "2.0", "id": 0, "method": "initialize",
                    "params": {"protocolVersion": "2025-03-26", "capabilities": {}}}),
                json!({"jsonrpc": "2.0", "method": "notifications/initialized"}),
                json!({"jsonrpc": "2.0", "id": 1, "method": "ping"}),
                json!({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}),
                json!({"jsonrpc": "2.0", "id": 3, "method": "resources/list"}),
                json!({"jsonrpc": "2.0", "id": 4, "method": "tools/call",
                    "params": {"name": "send", "arguments": {}}}),
                json!({"jsonrpc": "2.0", "id": 5, "method": "initialize"}),
            ],
        );

        assert_eq!(
            answers[..6],
            [
                json!({"jsonrpc": "2.0", "id": 0, "result": {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "team", "version": env!("CARGO_PKG_VERSION")},
                }}),
                json!({"jsonrpc": "2.0", "id": 1, "result": {}}),
                json!({"jsonrpc": "2.0", "id": 2, "result": {"tools": [{
                    "name": "report",
                    "description": TOOL_DESCRIPTION,
                    "inputSchema": tool_schema(),
                }]}}),
                json!({"jsonrpc": "2.0", "id": 3, "error": {
                    "code": -32601, "message": "no method resources/list"}}),
                json!({"jsonrpc": "2.0", "id": 4, "error": {
                    "code": -32602, "message": "no tool send: the one tool is report"}}),
                json!({"jsonrpc": "2.0", "id": 5, "result": {
                    "protocolVersion": PROTOCOL,
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "team", "version": env!("CARGO_PKG_VERSION")},
                }}),
            ]
        );
        assert_eq!(answers.len(), 7);
        assert_eq!(answers[6]["id"], Value::Null);
        assert_eq!(answers[6]["error"]["code"], json!(-32700));
    }
}
