use std::hash::{BuildHasher, Hasher};
use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};
use team_model::error::{Error, FileAction, Reason};
use team_model::ids::{TaskId, Ts};
use team_model::report::{
    Body, Outcome, Report, Verdict, report_id, report_path, tool_schema, verdict_path,
};
use team_platform::Platform;

pub const VERDICT_WAIT: Duration = Duration::from_secs(30);

const POLL: Duration = Duration::from_millis(100);

const PROTOCOL: &str = "2025-06-18";

const TOOL: &str = "report";

const TOOL_DESCRIPTION: &str = "Send the coordinator a report: its kind and that kind's fields. The answer says what was recorded, or each problem that refused it.";

pub struct Server<'a> {
    pub platform: &'a dyn Platform,
    pub task: TaskId,
    pub session: String,
    pub session_id: Option<String>,
    pub outbox: PathBuf,
    pub wait: Duration,
}

impl Server<'_> {
    pub fn serve(&self, input: &mut dyn BufRead, output: &mut dyn Write) -> Result<(), Error> {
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

    fn answer(&self, line: &str) -> Option<Value> {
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

    fn call(&self, arguments: Value) -> Value {
        let body: Body = match serde_json::from_value(arguments) {
            Ok(body) => body,
            Err(cause) => return text(&format!("refused: {cause}"), true),
        };
        let id = match self.write(body) {
            Ok(id) => id,
            Err(error) => return text(&format!("refused: {error}"), true),
        };
        match self.verdict(&id) {
            Ok(Some(verdict)) => said(&verdict),
            Ok(None) => text(
                &format!(
                    "teamd has not answered in {}s: your report {id} stays in the outbox and is recorded once teamd is up; nothing more to do",
                    self.wait.as_secs()
                ),
                false,
            ),
            Err(error) => text(&format!("refused: {error}"), true),
        }
    }

    fn write(&self, body: Body) -> Result<String, Error> {
        std::fs::create_dir_all(&self.outbox)
            .map_err(|error| stream_failed(FileAction::CreateDirectory, &self.outbox, &error))?;
        let now = SystemTime::now();
        let at = Ts::at(now);
        let id = report_id(&at, random(now));
        let report = Report {
            id: id.clone(),
            task: self.task.to_string(),
            session: self.session.clone(),
            session_id: self.session_id.clone(),
            body,
            at: at.to_string(),
        };
        let mut bytes = serde_json::to_vec(&report).map_err(|cause| {
            Error::bug(Reason::ReportUnreadable {
                path: report_path(&self.outbox, &id),
                problem: cause.to_string(),
            })
        })?;
        bytes.push(b'\n');
        self.platform
            .replace_atomically(&report_path(&self.outbox, &id), &bytes)?;
        Ok(id)
    }

    fn verdict(&self, id: &str) -> Result<Option<Verdict>, Error> {
        let path = verdict_path(&self.outbox, id);
        let until = Instant::now() + self.wait;
        loop {
            if let Some(bytes) = self.platform.read(&path)? {
                return serde_json::from_slice(&bytes).map(Some).map_err(|cause| {
                    Error::unavailable(Reason::ReportUnreadable {
                        path: path.clone(),
                        problem: cause.to_string(),
                    })
                });
            }
            let left = until.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Ok(None);
            }
            std::thread::sleep(left.min(POLL));
        }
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
    Error::unavailable(Reason::PathUnavailable {
        action,
        path: path.into(),
        cause: error.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use team_platform::fake::FakePlatform;

    use super::*;

    fn exchange(platform: &FakePlatform, outbox: &Path, lines: &[Value]) -> Vec<Value> {
        let server = Server {
            platform,
            task: TaskId::new("T4").expect("task"),
            session: "T4-builder-02".to_owned(),
            session_id: None,
            outbox: outbox.to_path_buf(),
            wait: Duration::ZERO,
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

    fn files(dir: &Path) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(dir)
            .map(|entries| {
                entries
                    .map(|entry| {
                        entry
                            .expect("entry")
                            .file_name()
                            .to_string_lossy()
                            .into_owned()
                    })
                    .collect()
            })
            .unwrap_or_default();
        names.sort();
        names
    }

    #[test]
    fn a_report_no_verdict_answers_in_the_wait_stays_in_the_outbox() {
        let root = tempfile::tempdir().expect("tempdir");
        let platform = FakePlatform::new(root.path()).expect("platform");
        let outbox = root.path().join("worktree/.scratch/task/outbox");

        let answers = exchange(
            &platform,
            &outbox,
            &[
                json!({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
                    "name": "report",
                    "arguments": {"kind": "paused", "fields": {"why": "the base moved"}},
                }}),
            ],
        );

        let names = files(&outbox);
        assert_eq!(names.len(), 1, "{names:?}");
        let id = names[0].strip_suffix(".json").expect("a report file");
        assert_eq!(
            answers[0],
            json!({"jsonrpc": "2.0", "id": 3, "result": {
                "content": [{"type": "text", "text": format!("teamd has not answered in 0s: your report {id} stays in the outbox and is recorded once teamd is up; nothing more to do")}],
                "isError": false,
            }})
        );
        let report: Value =
            serde_json::from_slice(&std::fs::read(outbox.join(&names[0])).expect("report"))
                .expect("JSON");
        assert_eq!(
            report,
            json!({
                "id": id,
                "task": "T4",
                "session": "T4-builder-02",
                "kind": "paused",
                "fields": {"why": "the base moved"},
                "at": report["at"],
            })
        );
    }

    #[test]
    fn arguments_no_report_kind_takes_are_refused_and_write_nothing() {
        let root = tempfile::tempdir().expect("tempdir");
        let platform = FakePlatform::new(root.path()).expect("platform");
        let outbox = root.path().join("outbox");
        let call = |arguments: Value| {
            json!({"jsonrpc": "2.0", "id": "c", "method": "tools/call",
                "params": {"name": "report", "arguments": arguments}})
        };

        let answers = exchange(
            &platform,
            &outbox,
            &[
                call(json!({"kind": "paused", "fields": {"why": "x", "more": 1}})),
                call(json!({"kind": "shrug", "fields": {}})),
                call(json!({"kind": "blocked", "fields": {"what": "push"}})),
            ],
        );

        assert_eq!(files(&outbox), Vec::<String>::new());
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
            &root.path().join("outbox"),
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
