#![cfg(test)]
#![cfg(unix)]

use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{self, Receiver};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

const INSTRUCTIONS: &str = "CodeGraph indexes this worktree's code. Its one tool, codegraph_explore, answers a question about the code with the verbatim, line-numbered source of the relevant symbols, grouped by file, and the call paths among them, so one call usually replaces a grep and several file reads. Each call runs CodeGraph afresh and, for this worktree, first syncs its index with the files as they are now, so it takes a second or two. When a call fails, go on with grep and reads, or run codegraph explore in the shell.";

const TOOL_DESCRIPTION: &str = "Find and understand code before grep, find or reading whole files: returns the verbatim, line-numbered source of the symbols relevant to a question, grouped by file, with the call paths among them, in one call. Treat the source it returns as already read. The query can be a natural-language question or symbol and file names. Each call on this worktree first syncs the index with the files as they are now.";

const SYNC_NOTE: &str = "CodeGraph's sync before this answer failed";

const GO_ON: &str = "Go on with grep and reads.";

const STUB: &str = r#"#!/bin/sh
here="$(dirname "$0")"
sub="$1"
line="$sub pid=$$ cwd=$(pwd) telemetry=$CODEGRAPH_TELEMETRY dnt=$DO_NOT_TRACK args="
for argument in "$@"; do line="$line[$argument]"; done
printf '%s\n' "$line" >> "$here/log"
if [ -f "$here/$sub.sleep" ]; then sleep "$(cat "$here/$sub.sleep")"; fi
if [ -f "$here/$sub.out" ]; then cat "$here/$sub.out"; fi
if [ -f "$here/$sub.err" ]; then cat "$here/$sub.err" >&2; fi
if [ -f "$here/$sub.code" ]; then exit "$(cat "$here/$sub.code")"; fi
exit 0
"#;

struct Run {
    sub: String,
    pid: u32,
    cwd: String,
    telemetry: String,
    dnt: String,
    args: String,
}

struct Tree {
    _root: tempfile::TempDir,
    path: PathBuf,
}

impl Tree {
    fn new() -> Self {
        let root = tempfile::tempdir().expect("tempdir");
        let path = root.path().canonicalize().expect("canonical");
        for dir in ["worktree/sub", "elsewhere", "stub"] {
            fs::create_dir_all(path.join(dir)).expect("dir");
        }
        let stub = path.join("stub/codegraph");
        fs::write(&stub, STUB).expect("stub");
        fs::set_permissions(&stub, fs::Permissions::from_mode(0o755)).expect("mode");
        Self { _root: root, path }
    }

    fn worktree(&self) -> PathBuf {
        self.path.join("worktree")
    }

    fn elsewhere(&self) -> PathBuf {
        self.path.join("elsewhere")
    }

    fn program(&self) -> PathBuf {
        self.path.join("stub/codegraph")
    }

    fn set(&self, sub: &str, kind: &str, content: &str) {
        fs::write(self.path.join(format!("stub/{sub}.{kind}")), content).expect("fixture");
    }

    fn unset(&self, sub: &str, kind: &str) {
        let _ignored = fs::remove_file(self.path.join(format!("stub/{sub}.{kind}")));
    }

    fn runs(&self) -> Vec<Run> {
        let log = fs::read_to_string(self.path.join("stub/log")).unwrap_or_default();
        log.lines()
            .map(|line| {
                let (sub, rest) = line.split_once(' ').expect("sub");
                let (head, args) = rest.split_once("args=").expect("args");
                let field = |name: &str| {
                    head.split_whitespace()
                        .find_map(|word| word.strip_prefix(&format!("{name}=")))
                        .expect("field")
                        .to_owned()
                };
                Run {
                    sub: sub.to_owned(),
                    pid: field("pid").parse().expect("pid"),
                    cwd: field("cwd"),
                    telemetry: field("telemetry"),
                    dnt: field("dnt"),
                    args: args.to_owned(),
                }
            })
            .collect()
    }

    fn subs(&self) -> Vec<String> {
        self.runs().into_iter().map(|run| run.sub).collect()
    }

    fn wait_for_runs(&self, count: usize) {
        let until = Instant::now() + Duration::from_secs(15);
        while self.runs().len() < count {
            assert!(Instant::now() < until, "stub runs: {:?}", self.subs());
            thread::sleep(Duration::from_millis(20));
        }
    }

    fn assert_no_stub_left(&self) {
        let until = Instant::now() + Duration::from_secs(5);
        loop {
            let alive: Vec<u32> = self
                .runs()
                .into_iter()
                .map(|run| run.pid)
                .filter(|pid| alive(*pid))
                .collect();
            if alive.is_empty() {
                return;
            }
            assert!(Instant::now() < until, "stub processes left: {alive:?}");
            thread::sleep(Duration::from_millis(50));
        }
    }
}

fn alive(pid: u32) -> bool {
    Command::new("kill")
        .args(["-0", &pid.to_string()])
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
}

struct Server {
    child: Child,
    stdin: Option<ChildStdin>,
    lines: Receiver<String>,
}

impl Server {
    fn start(tree: &Tree, extra: &[&str]) -> Self {
        Self::start_with(tree, &tree.program(), extra)
    }

    fn start_with(tree: &Tree, program: &Path, extra: &[&str]) -> Self {
        let mut child = Command::new(env!("CARGO_BIN_EXE_team"))
            .arg("codegraph-mcp")
            .arg("--worktree")
            .arg(tree.worktree())
            .arg("--program")
            .arg(program)
            .args(extra)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .expect("team runs");
        let stdin = child.stdin.take();
        let stdout = child.stdout.take().expect("stdout");
        let (sender, lines) = mpsc::channel();
        thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { return };
                if sender.send(line).is_err() {
                    return;
                }
            }
        });
        Self {
            child,
            stdin,
            lines,
        }
    }

    fn send(&mut self, message: &Value) {
        let stdin = self.stdin.as_mut().expect("stdin open");
        writeln!(stdin, "{message}")
            .and_then(|()| stdin.flush())
            .expect("write");
    }

    fn recv(&self, within: Duration) -> Option<Value> {
        let line = self.lines.recv_timeout(within).ok()?;
        Some(serde_json::from_str(&line).expect("one JSON answer a line"))
    }

    fn answer(&self) -> Value {
        self.recv(Duration::from_secs(20)).expect("an answer")
    }

    fn ask(&mut self, message: &Value) -> Value {
        self.send(message);
        self.answer()
    }

    fn call(&mut self, id: i64, arguments: &Value) {
        self.send(&json!({"jsonrpc": "2.0", "id": id, "method": "tools/call",
            "params": {"name": "codegraph_explore", "arguments": arguments}}));
    }

    fn explore(&mut self, arguments: &Value) -> Value {
        self.call(1, arguments);
        self.answer()
    }

    fn cancel(&mut self, id: i64) {
        self.send(
            &json!({"jsonrpc": "2.0", "method": "notifications/cancelled",
            "params": {"requestId": id}}),
        );
    }

    fn close(&mut self) {
        self.stdin = None;
    }

    fn exit_within(&mut self, within: Duration) -> Option<std::process::ExitStatus> {
        let until = Instant::now() + within;
        while Instant::now() < until {
            if let Some(status) = self.child.try_wait().expect("wait") {
                return Some(status);
            }
            thread::sleep(Duration::from_millis(20));
        }
        None
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ignored = self.child.kill();
        let _ignored = self.child.wait();
    }
}

fn words(answer: &Value) -> String {
    assert_eq!(
        answer["result"]["content"].as_array().map(Vec::len),
        Some(1),
        "{answer}"
    );
    assert_eq!(answer["result"]["content"][0]["type"], json!("text"));
    answer["result"]["content"][0]["text"]
        .as_str()
        .expect("text")
        .to_owned()
}

fn is_error(answer: &Value) -> bool {
    answer["result"]["isError"].as_bool().expect("isError")
}

#[test]
fn initialize_answers_the_name_the_version_the_capabilities_and_the_instructions() {
    let tree = Tree::new();
    let mut server = Server::start(&tree, &[]);

    let answer = server.ask(&json!({"jsonrpc": "2.0", "id": 0, "method": "initialize",
        "params": {"protocolVersion": "2025-03-26", "capabilities": {}}}));

    assert_eq!(
        answer,
        json!({"jsonrpc": "2.0", "id": 0, "result": {
            "protocolVersion": "2025-03-26",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "codegraph", "version": env!("CARGO_PKG_VERSION")},
            "instructions": INSTRUCTIONS,
        }})
    );
    assert!(tree.runs().is_empty());
}

#[test]
fn tools_list_answers_the_one_tool_with_its_schema_annotations_and_meta() {
    let tree = Tree::new();
    let mut server = Server::start(&tree, &[]);

    let answer = server.ask(&json!({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}));

    assert_eq!(
        answer,
        json!({"jsonrpc": "2.0", "id": 1, "result": {"tools": [{
            "name": "codegraph_explore",
            "description": TOOL_DESCRIPTION,
            "inputSchema": {
                "type": "object",
                "properties": {
                    "query": {
                        "type": "string",
                        "description": "Symbol names, file names or short code terms (\"AuthService loginUser session.ts\"), or a natural-language question.",
                    },
                    "maxFiles": {
                        "type": "number",
                        "description": "How many files to return source from, 1 to 20; CodeGraph sizes it to the project when it is left out.",
                    },
                    "projectPath": {
                        "type": "string",
                        "description": "Another indexed project to explore instead of this worktree; an absolute path, or one relative to the worktree.",
                    },
                },
                "required": ["query"],
                "additionalProperties": false,
            },
            "annotations": {"readOnlyHint": true, "openWorldHint": false},
            "_meta": {"anthropic/alwaysLoad": true},
        }]}})
    );
    assert!(tree.runs().is_empty());
}

#[test]
fn ping_unknown_methods_and_unknown_tools_answer_as_team_mcp_does() {
    let tree = Tree::new();
    let mut server = Server::start(&tree, &[]);

    let ping = server.ask(&json!({"jsonrpc": "2.0", "id": 1, "method": "ping"}));
    let method = server.ask(&json!({"jsonrpc": "2.0", "id": 2, "method": "resources/list"}));
    let tool = server.ask(&json!({"jsonrpc": "2.0", "id": 3, "method": "tools/call",
        "params": {"name": "report", "arguments": {}}}));
    server.send(&json!({"jsonrpc": "2.0", "method": "notifications/initialized"}));
    let after = server.ask(&json!({"jsonrpc": "2.0", "id": 4, "method": "ping"}));

    assert_eq!(ping, json!({"jsonrpc": "2.0", "id": 1, "result": {}}));
    assert_eq!(
        method,
        json!({"jsonrpc": "2.0", "id": 2, "error": {
            "code": -32601, "message": "no method resources/list"}})
    );
    assert_eq!(
        tool,
        json!({"jsonrpc": "2.0", "id": 3, "error": {
            "code": -32602, "message": "no tool report: the one tool is codegraph_explore"}})
    );
    assert_eq!(after, json!({"jsonrpc": "2.0", "id": 4, "result": {}}));
    assert!(tree.runs().is_empty());
}

#[test]
fn a_call_syncs_then_explores_in_the_worktree_with_telemetry_off_and_answers_explores_text() {
    let tree = Tree::new();
    tree.set("explore", "out", "**Exploration: where**\nfound it\n");
    let mut server = Server::start(&tree, &[]);

    let answer = server.explore(&json!({"query": "where is X"}));

    assert_eq!(answer["id"], json!(1));
    assert!(!is_error(&answer), "{answer}");
    assert_eq!(words(&answer), "**Exploration: where**\nfound it");
    let runs = tree.runs();
    let worktree = tree.worktree();
    assert_eq!(
        runs.iter().map(|run| run.args.as_str()).collect::<Vec<_>>(),
        [
            format!("[sync][{}]", worktree.display()),
            format!("[explore][-p][{}][--][where is X]", worktree.display()),
        ]
    );
    for run in &runs {
        assert_eq!(run.cwd, worktree.display().to_string());
        assert_eq!(run.telemetry, "0");
        assert_eq!(run.dnt, "1");
    }
    tree.assert_no_stub_left();
}

#[test]
fn max_files_is_given_for_a_number_floored_and_left_out_when_absent() {
    let tree = Tree::new();
    let mut server = Server::start(&tree, &[]);

    server.explore(&json!({"query": "a", "maxFiles": 5}));
    server.explore(&json!({"query": "b", "maxFiles": 2.7}));
    server.explore(&json!({"query": "c"}));

    let explores: Vec<String> = tree
        .runs()
        .into_iter()
        .filter(|run| run.sub == "explore")
        .map(|run| run.args)
        .collect();
    let root = tree.worktree().display().to_string();
    assert_eq!(
        explores,
        [
            format!("[explore][-p][{root}][--max-files][5][--][a]"),
            format!("[explore][-p][{root}][--max-files][2][--][b]"),
            format!("[explore][-p][{root}][--][c]"),
        ]
    );
}

#[test]
fn a_project_path_inside_the_worktree_is_synced_one_outside_it_is_not_and_a_relative_one_is_from_the_worktree()
 {
    let tree = Tree::new();
    let inside = tree.worktree().join("sub");
    let outside = tree.elsewhere();
    let mut server = Server::start(&tree, &[]);

    server.explore(&json!({"query": "a", "projectPath": inside}));
    server.explore(&json!({"query": "b", "projectPath": outside}));
    server.explore(&json!({"query": "c", "projectPath": "sub"}));

    let seen: Vec<(String, String)> = tree
        .runs()
        .into_iter()
        .map(|run| (run.sub, run.args))
        .collect();
    let inside = inside.display().to_string();
    let outside = outside.display().to_string();
    assert_eq!(
        seen,
        [
            ("sync".to_owned(), format!("[sync][{inside}]")),
            (
                "explore".to_owned(),
                format!("[explore][-p][{inside}][--][a]")
            ),
            (
                "explore".to_owned(),
                format!("[explore][-p][{outside}][--][b]")
            ),
            ("sync".to_owned(), format!("[sync][{inside}]")),
            (
                "explore".to_owned(),
                format!("[explore][-p][{inside}][--][c]")
            ),
        ]
    );
}

#[test]
fn a_query_that_starts_with_a_dash_stays_a_query() {
    let tree = Tree::new();
    let mut server = Server::start(&tree, &[]);

    server.explore(&json!({"query": "--max-files weird"}));

    let explore = tree.runs().pop().expect("explore ran");
    assert!(
        explore.args.ends_with("[--][--max-files weird]"),
        "{}",
        explore.args
    );
}

#[test]
fn a_missing_non_string_or_blank_query_answers_the_error_and_runs_nothing() {
    let tree = Tree::new();
    let mut server = Server::start(&tree, &[]);

    for arguments in [
        json!({}),
        json!({"query": 7}),
        json!({"query": "  \n "}),
        Value::Null,
    ] {
        let answer = server.explore(&arguments);
        assert!(is_error(&answer), "{answer}");
        assert_eq!(
            words(&answer),
            format!(
                "codegraph_explore needs a query: symbol names, file names or a question. {GO_ON}"
            )
        );
    }

    assert!(tree.runs().is_empty());
}

#[test]
fn a_failed_sync_puts_its_note_first_and_the_explore_answer_follows() {
    let tree = Tree::new();
    tree.set("sync", "code", "1");
    tree.set(
        "sync",
        "err",
        "starting\n\u{1b}[31mdatabase is locked\u{1b}[0m\n\n",
    );
    tree.set("explore", "out", "the source\n");
    let mut server = Server::start(&tree, &[]);

    let answer = server.explore(&json!({"query": "q"}));

    assert!(!is_error(&answer), "{answer}");
    assert_eq!(
        words(&answer),
        format!(
            "{SYNC_NOTE} (database is locked), so a file changed since its last sync may show its older indexed source.\n\nthe source"
        )
    );
    assert_eq!(tree.subs(), ["sync", "explore"]);
}

#[test]
fn a_sync_with_no_words_says_its_exit_and_a_long_reason_is_cut() {
    let tree = Tree::new();
    tree.set("sync", "code", "3");
    let mut server = Server::start(&tree, &[]);

    let bare = words(&server.explore(&json!({"query": "q"})));
    tree.set("sync", "err", &format!("{}\n", "x".repeat(400)));
    let long = words(&server.explore(&json!({"query": "q"})));

    assert!(
        bare.starts_with(&format!("{SYNC_NOTE} (exit 3), so ")),
        "{bare}"
    );
    assert!(
        long.starts_with(&format!("{SYNC_NOTE} ({}), so ", "x".repeat(300))),
        "{long}"
    );
}

#[test]
fn a_sync_past_its_limit_is_stopped_and_noted_and_the_explore_still_runs() {
    let tree = Tree::new();
    tree.set("sync", "sleep", "30");
    tree.set("explore", "out", "answer\n");
    let mut server = Server::start(&tree, &["--sync-seconds", "1"]);
    let began = Instant::now();

    let answer = server.explore(&json!({"query": "q"}));

    assert!(
        began.elapsed() < Duration::from_secs(8),
        "{:?}",
        began.elapsed()
    );
    assert!(
        words(&answer).starts_with(&format!(
            "{SYNC_NOTE} (it did not end within 1 seconds), so "
        )),
        "{answer}"
    );
    assert!(words(&answer).ends_with("\n\nanswer"));
    assert_eq!(tree.subs(), ["sync", "explore"]);
    tree.assert_no_stub_left();
}

#[test]
fn a_failed_explore_is_an_error_with_codegraphs_reason_and_its_own_words() {
    let tree = Tree::new();
    tree.set("explore", "code", "1");
    tree.set("explore", "err", "no index here\n");
    tree.set("explore", "out", "Run codegraph init first.\n");
    let mut server = Server::start(&tree, &[]);

    let answer = server.explore(&json!({"query": "q"}));

    assert!(is_error(&answer), "{answer}");
    assert_eq!(
        words(&answer),
        format!(
            "CodeGraph's explore failed (no index here).\n\nRun codegraph init first.\n\n{GO_ON}"
        )
    );
}

#[test]
fn a_failed_explore_with_no_words_says_its_exit() {
    let tree = Tree::new();
    tree.set("explore", "code", "2");
    let mut server = Server::start(&tree, &[]);

    let answer = server.explore(&json!({"query": "q"}));

    assert!(is_error(&answer), "{answer}");
    assert_eq!(
        words(&answer),
        format!("CodeGraph's explore failed (exit 2). {GO_ON}")
    );
}

#[test]
fn an_explore_past_its_limit_is_stopped_and_answered_as_an_error() {
    let tree = Tree::new();
    tree.set("explore", "sleep", "30");
    let mut server = Server::start(&tree, &["--explore-seconds", "1"]);
    let began = Instant::now();

    let answer = server.explore(&json!({"query": "q"}));

    assert!(
        began.elapsed() < Duration::from_secs(8),
        "{:?}",
        began.elapsed()
    );
    assert!(is_error(&answer), "{answer}");
    assert_eq!(
        words(&answer),
        format!("CodeGraph's explore did not answer within 1 seconds, so it was stopped. {GO_ON}")
    );
    tree.assert_no_stub_left();
}

#[test]
fn two_calls_past_the_call_budget_answer_the_first_and_tell_the_second_to_call_again() {
    let tree = Tree::new();
    tree.set("explore", "sleep", "3");
    tree.set("explore", "out", "first answer\n");
    let mut server = Server::start(&tree, &["--call-seconds", "4"]);
    let began = Instant::now();

    server.call(1, &json!({"query": "one"}));
    server.call(2, &json!({"query": "two"}));
    let first = server.answer();
    let second = server.answer();

    assert!(
        began.elapsed() < Duration::from_secs(6),
        "{:?}",
        began.elapsed()
    );
    assert_eq!(first["id"], json!(1));
    assert!(!is_error(&first), "{first}");
    assert!(words(&first).ends_with("first answer"), "{first}");
    assert_eq!(second["id"], json!(2));
    assert!(is_error(&second), "{second}");
    let said = words(&second);
    assert!(said.starts_with("This call waited "), "{said}");
    assert!(
        said.ends_with(&format!(
            " seconds behind this session's earlier CodeGraph calls, too long to run within its time; call it again. {GO_ON}"
        )),
        "{said}"
    );
    assert_eq!(
        tree.runs()
            .iter()
            .filter(|run| run.sub == "explore")
            .count(),
        1
    );
    tree.assert_no_stub_left();
}

#[test]
fn a_cancelled_running_call_is_stopped_and_unanswered_and_the_next_call_runs_at_once() {
    let tree = Tree::new();
    tree.set("explore", "sleep", "30");
    let mut server = Server::start(&tree, &[]);
    server.call(1, &json!({"query": "slow"}));
    tree.wait_for_runs(2);

    server.cancel(1);
    tree.unset("explore", "sleep");
    tree.set("explore", "out", "quick\n");
    server.call(2, &json!({"query": "quick"}));
    let answer = server
        .recv(Duration::from_secs(5))
        .expect("the next answer");

    assert_eq!(answer["id"], json!(2), "{answer}");
    assert_eq!(words(&answer), "quick");
    assert!(server.recv(Duration::from_millis(300)).is_none());
    tree.assert_no_stub_left();
}

#[test]
fn a_cancelled_queued_call_leaves_the_queue_unanswered_and_an_unknown_id_is_ignored() {
    let tree = Tree::new();
    tree.set("explore", "sleep", "30");
    let mut server = Server::start(&tree, &[]);
    server.call(1, &json!({"query": "running"}));
    tree.wait_for_runs(2);
    server.call(2, &json!({"query": "queued"}));
    server.call(3, &json!({"query": "later"}));

    server.cancel(2);
    server.cancel(99);
    tree.unset("explore", "sleep");
    tree.set("explore", "out", "later answer\n");
    server.cancel(1);
    let answer = server
        .recv(Duration::from_secs(8))
        .expect("the later answer");

    assert_eq!(answer["id"], json!(3), "{answer}");
    assert_eq!(words(&answer), "later answer");
    assert!(server.recv(Duration::from_millis(300)).is_none());
    let queries: Vec<String> = tree
        .runs()
        .into_iter()
        .filter(|run| run.sub == "explore")
        .map(|run| run.args)
        .collect();
    assert_eq!(queries.len(), 2, "{queries:?}");
    assert!(queries[0].ends_with("[running]"), "{queries:?}");
    assert!(queries[1].ends_with("[later]"), "{queries:?}");
    tree.assert_no_stub_left();
}

#[test]
fn the_end_of_stdin_stops_the_running_step_and_the_server_exits_clean() {
    let tree = Tree::new();
    tree.set("explore", "sleep", "30");
    let mut server = Server::start(&tree, &[]);
    server.call(1, &json!({"query": "slow"}));
    server.call(2, &json!({"query": "queued"}));
    tree.wait_for_runs(2);

    server.close();
    let status = server.exit_within(Duration::from_secs(5));

    assert_eq!(status.and_then(|status| status.code()), Some(0));
    assert_eq!(tree.subs(), ["sync", "explore"]);
    tree.assert_no_stub_left();
}

#[test]
fn a_program_that_is_missing_fails_its_call_naming_it_and_the_server_keeps_serving() {
    let tree = Tree::new();
    let missing = tree.path.join("no/such/codegraph");
    let mut server = Server::start_with(&tree, &missing, &[]);

    let answer = server.explore(&json!({"query": "q"}));
    let after = server.ask(&json!({"jsonrpc": "2.0", "id": 2, "method": "ping"}));

    assert!(is_error(&answer), "{answer}");
    let said = words(&answer);
    assert!(
        said.starts_with(&format!(
            "CodeGraph could not be started ({}: ",
            missing.display()
        )),
        "{said}"
    );
    assert!(said.ends_with(&format!("). {GO_ON}")), "{said}");
    assert_eq!(after, json!({"jsonrpc": "2.0", "id": 2, "result": {}}));
}

#[test]
fn initialize_tools_list_and_ping_answer_while_a_call_runs() {
    let tree = Tree::new();
    tree.set("explore", "sleep", "3");
    let mut server = Server::start(&tree, &[]);
    server.call(1, &json!({"query": "slow"}));
    tree.wait_for_runs(2);

    let initialize = server.ask(&json!({"jsonrpc": "2.0", "id": 4, "method": "initialize",
        "params": {"protocolVersion": "2025-03-26", "capabilities": {}}}));
    let ping = server.ask(&json!({"jsonrpc": "2.0", "id": 2, "method": "ping"}));
    let list = server.ask(&json!({"jsonrpc": "2.0", "id": 3, "method": "tools/list"}));
    let call = server.answer();

    assert_eq!(initialize["id"], json!(4));
    assert_eq!(
        initialize["result"]["serverInfo"]["name"],
        json!("codegraph")
    );
    assert_eq!(ping["id"], json!(2));
    assert_eq!(
        list["result"]["tools"][0]["name"],
        json!("codegraph_explore")
    );
    assert_eq!(call["id"], json!(1));
}

#[test]
fn two_calls_at_once_run_one_after_the_other_in_arrival_order() {
    let tree = Tree::new();
    tree.set("explore", "sleep", "1");
    let mut server = Server::start(&tree, &[]);

    server.call(1, &json!({"query": "first"}));
    server.call(2, &json!({"query": "second"}));
    let one = server.answer();
    let two = server.answer();

    assert_eq!([one["id"].clone(), two["id"].clone()], [json!(1), json!(2)]);
    assert_eq!(tree.subs(), ["sync", "explore", "sync", "explore"]);
    let runs = tree.runs();
    assert!(runs[1].args.ends_with("[first]"));
    assert!(runs[3].args.ends_with("[second]"));
    tree.assert_no_stub_left();
}

#[test]
fn an_unknown_tool_is_refused_and_runs_nothing() {
    let tree = Tree::new();
    let mut server = Server::start(&tree, &[]);

    let answer = server.ask(&json!({"jsonrpc": "2.0", "id": 5, "method": "tools/call",
        "params": {"name": "codegraph_search", "arguments": {"query": "x"}}}));

    assert_eq!(
        answer,
        json!({"jsonrpc": "2.0", "id": 5, "error": {
            "code": -32602,
            "message": "no tool codegraph_search: the one tool is codegraph_explore"}})
    );
    assert!(tree.runs().is_empty());
}

#[test]
fn an_answer_past_200000_bytes_is_cut_on_a_character_boundary_with_its_last_line() {
    let tree = Tree::new();
    tree.set(
        "explore",
        "out",
        &format!("{}\n", "\u{20ac}".repeat(100_000)),
    );
    let mut server = Server::start(&tree, &[]);

    let answer = server.explore(&json!({"query": "q"}));

    assert!(!is_error(&answer), "{answer}");
    let said = words(&answer);
    assert_eq!(
        said,
        format!("{}\n[cut at 200,000 bytes]", "\u{20ac}".repeat(66_666))
    );
}

#[test]
fn an_answer_of_exactly_200000_bytes_is_not_cut() {
    let tree = Tree::new();
    tree.set("explore", "out", &format!("{}\n", "a".repeat(200_000)));
    let mut server = Server::start(&tree, &[]);

    let said = words(&server.explore(&json!({"query": "q"})));

    assert_eq!(said, "a".repeat(200_000));
}

fn refused(tree: &Tree, worktree: &str) -> (Option<i32>, String, String) {
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["codegraph-mcp", "--worktree", worktree, "--program"])
        .arg(tree.program())
        .stdin(Stdio::null())
        .output()
        .expect("team runs");
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

#[test]
fn a_relative_a_missing_or_a_file_worktree_is_refused_with_one_line() {
    let tree = Tree::new();
    fs::write(tree.path.join("file"), "x").expect("file");
    let file = tree.path.join("file").display().to_string();
    let missing = tree.path.join("missing").display().to_string();

    for worktree in ["worktree", missing.as_str(), file.as_str()] {
        let (code, out, err) = refused(&tree, worktree);

        assert_eq!(code, Some(1), "{worktree}: {err}");
        assert_eq!(out, "");
        assert_eq!(err.lines().count(), 1, "{worktree}: {err}");
        assert!(err.contains(worktree), "{err}");
    }
}

#[test]
fn a_second_count_that_is_not_a_whole_number_from_1_is_refused() {
    let tree = Tree::new();
    for option in ["--call-seconds", "--sync-seconds", "--explore-seconds"] {
        for value in ["0", "-1", "1.5", "soon"] {
            let output = Command::new(env!("CARGO_BIN_EXE_team"))
                .args(["codegraph-mcp", "--worktree"])
                .arg(tree.worktree())
                .arg("--program")
                .arg(tree.program())
                .args([option, value])
                .stdin(Stdio::null())
                .output()
                .expect("team runs");

            assert_eq!(output.status.code(), Some(2), "{option} {value}");
            assert!(output.stdout.is_empty());
        }
    }
}

#[test]
fn the_full_help_says_each_option_and_its_rule() {
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["codegraph-mcp", "--help=full"])
        .output()
        .expect("team runs");
    let help = String::from_utf8_lossy(&output.stdout);

    assert_eq!(output.status.code(), Some(0));
    for word in [
        "keeps no CodeGraph process between calls",
        "--worktree",
        "--program",
        "--call-seconds",
        "--sync-seconds",
        "--explore-seconds",
        "110",
        "40",
        "60",
        "codegraph_explore",
        "notifications/cancelled",
    ] {
        assert!(help.contains(word), "{word} in {help}");
    }
}
