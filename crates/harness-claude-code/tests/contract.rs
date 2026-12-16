#![allow(
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

mod common;

use std::fs::{self, File};
use std::io::Read;
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use harness_claude_code::verbs::ClaudeCode;
use serde_json::{Value, json};
use team_harness::contract::Subject;
use team_harness::fake::{ScriptedCall, ScriptedTranscript};
use team_harness::harness::{Harness, SessionCalls, ToolCall};
use team_harness::listing::{RunningCall, SessionListing, StallLimit};
use team_model::error::{Class, Error, FileAction, PlatformReason, Reason};

const LIMIT: Duration = Duration::from_secs(30);
const STUB: &str = r#"#!/bin/bash
set -euo pipefail
store='@STATE@'
mkdir -p "$store/sessions" "$store/logs"
unknown() { echo "No session found with id $1" >&2; exit 1; }
row() {
  local id=$1 name state pid session_id started
  { read -r name; read -r state; read -r pid; read -r session_id; read -r started; } < "$store/sessions/$id"
  local live=""
  [ -n "$pid" ] && live=",\"pid\":$pid"
  printf '{"id":"%s","name":"%s","state":"%s","sessionId":"%s","startedAt":%s%s,"kind":"bg"}' \
    "$id" "$name" "$state" "$session_id" "$started" "$live"
}
case "$1" in
  --bg)
    shift
    name="" prompt="" prompted=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --name) name=$2; shift 2 ;;
        *) prompt=$1; prompted=1; shift ;;
      esac
    done
    count=$(cat "$store/count" 2>/dev/null || echo 0)
    echo $((count + 1)) > "$store/count"
    id=$(printf '%08x' $((0x4d5e6f70 + count)))
    printf '%s\n' "$name" running $((40000 + count)) "$id-0000-4000-8000-000000000000" "$(($(date +%s) * 1000))" \
      > "$store/sessions/$id"
    echo "Started background session $id ($name). Attach with: claude attach $id"
    [ -n "$prompted" ] && [ -n "$prompt" ] || echo "The session is waiting: send a prompt to start it."
    ;;
  agents)
    printf '['
    comma=""
    for file in "$store"/sessions/*; do
      [ -e "$file" ] || continue
      id=${file##*/}
      if [ "${2:-}" = --json ] && [ "${3:-}" != --all ] && [ "$(sed -n 2p "$file")" = stopped ]; then continue; fi
      printf '%s' "$comma"; row "$id"; comma=,
    done
    printf ']\n'
    ;;
  stop)
    [ -e "$store/sessions/$2" ] || unknown "$2"
    sed -e '2s/.*/stopped/' -e '3s/.*//' "$store/sessions/$2" > "$store/sessions/$2.next"
    mv "$store/sessions/$2.next" "$store/sessions/$2"
    ;;
  rm)
    [ -e "$store/sessions/$2" ] || unknown "$2"
    rm "$store/sessions/$2"
    ;;
  logs)
    [ -e "$store/sessions/$2" ] || unknown "$2"
    cat "$store/logs/$2" 2>/dev/null || true
    ;;
  *) echo "unknown command $1" >&2; exit 2 ;;
esac
"#;

struct ClaudeCodeStub;

fn tool_use(call: &ScriptedCall) -> Value {
    let mut part = json!({"type": "tool_use", "id": call.id, "name": call.tool});
    if let Some(command) = &call.command {
        part["input"] = json!({"command": command, "description": "a call"});
    }
    json!({
        "type": "assistant",
        "timestamp": call.since,
        "message": {"role": "assistant", "content": [part]},
    })
}

fn tool_result(call: &ScriptedCall) -> Value {
    let mut line = json!({
        "type": "user",
        "message": {
            "role": "user",
            "content": [{"type": "tool_result", "tool_use_id": call.id, "content": "done"}],
        },
    });
    if call.background {
        line["toolUseResult"] = json!({"backgroundTaskId": "b7"});
    }
    line
}

fn write_lines(path: &Path, lines: &[Value]) {
    let text: String = lines.iter().map(|line| format!("{line}\n")).collect();
    fs::write(path, text).expect("the transcript");
}

impl Subject for ClaudeCodeStub {
    type Harness = ClaudeCode;
    type Inbox = JoinHandle<Vec<u8>>;

    fn harness(root: &Path) -> ClaudeCode {
        let state = root.join("state");
        common::claude_code(root, &STUB.replace("@STATE@", &state.display().to_string()))
    }

    fn script_logs(_harness: &ClaudeCode, root: &Path, id: &str, text: &str) {
        let logs = root.join("state").join("logs");
        fs::create_dir_all(&logs).expect("the logs directory");
        fs::write(logs.join(id), text).expect("the log");
    }

    fn script_transcript(
        harness: &ClaudeCode,
        _root: &Path,
        session: &SessionListing,
        transcript: &ScriptedTranscript,
    ) {
        let session_id = session.session_id.as_deref().expect("a session id");
        let project = harness.places().projects.join("-home-w");
        let subagents = project.join(session_id).join("subagents");
        fs::create_dir_all(&subagents).expect("the subagents directory");
        let (mut own, mut theirs) = (Vec::new(), Vec::new());
        for call in &transcript.calls {
            let lines = if call.subagent { &mut theirs } else { &mut own };
            lines.push(tool_use(call));
            if call.ended || call.background {
                lines.push(tool_result(call));
            }
        }
        let paths: [PathBuf; 2] = [
            project.join(format!("{session_id}.jsonl")),
            subagents.join("agent-a1.jsonl"),
        ];
        write_lines(&paths[0], &own);
        write_lines(&paths[1], &theirs);
        for path in paths {
            File::options()
                .write(true)
                .open(&path)
                .and_then(|file| file.set_modified(transcript.written))
                .expect("the transcript's time");
        }
    }

    fn script_calls(harness: &ClaudeCode, _root: &Path, harness_id: &str, calls: &SessionCalls) {
        common::write_session(&harness.places().projects, harness_id, calls);
    }

    fn listen(harness: &ClaudeCode, _root: &Path, session: &SessionListing) -> JoinHandle<Vec<u8>> {
        let sockets = &harness.places().sockets;
        fs::create_dir_all(sockets).expect("the sockets directory");
        let pid = session.pid.expect("a live session's pid");
        let listener =
            UnixListener::bind(sockets.join(format!("{pid}.sock"))).expect("the session's socket");
        thread::spawn(move || {
            let (mut stream, _) = listener.accept().expect("the sender");
            let mut bytes = Vec::new();
            stream.read_to_end(&mut bytes).expect("the sent bytes");
            bytes
        })
    }

    fn received(_harness: &ClaudeCode, inbox: JoinHandle<Vec<u8>>) -> Vec<String> {
        let bytes = inbox.join().expect("the listener");
        let text = String::from_utf8(bytes).expect("UTF-8 lines");
        text.lines()
            .map(|line| {
                let message: Value = serde_json::from_str(line).expect("a JSON line");
                assert_eq!(message["type"], "user");
                assert_eq!(message["message"]["role"], "user");
                message["message"]["content"]
                    .as_str()
                    .expect("the content as text")
                    .to_owned()
            })
            .collect()
    }
}

team_harness::contract_suite!(ClaudeCodeStub);

fn assistant(tool: &str, input: &Value) -> Value {
    json!({
        "type": "assistant",
        "message": {
            "role": "assistant",
            "content": [{"type": "tool_use", "id": "toolu_1", "name": tool, "input": input}],
        },
    })
}

fn stub_harness() -> (tempfile::TempDir, ClaudeCode) {
    let root = tempfile::tempdir().expect("a temporary directory");
    let harness = ClaudeCodeStub::harness(root.path());
    (root, harness)
}

#[test]
fn a_prefix_that_names_two_transcripts_has_no_tool_calls() {
    let (_root, harness) = stub_harness();
    let projects = &harness.places().projects;
    let line = [assistant("Bash", &json!({"command": "ls"}))];
    for (project, name) in [
        ("-home-w", "0b5e7a1d-0000-4000-8000-000000000000.jsonl"),
        ("-home-x", "0b5e7a1d-1111-4000-8000-000000000000.jsonl"),
    ] {
        fs::create_dir_all(projects.join(project)).expect("the project directory");
        write_lines(&projects.join(project).join(name), &line);
    }
    assert_eq!(
        harness.tool_calls("0b5e7a1d", LIMIT).expect("the read"),
        None
    );
    assert!(
        harness
            .tool_calls("0b5e7a1d-1111", LIMIT)
            .expect("the read")
            .is_some()
    );
}

#[test]
fn a_malformed_transcript_line_is_skipped() {
    let (_root, harness) = stub_harness();
    let project = harness.places().projects.join("-home-w");
    fs::create_dir_all(&project).expect("the project directory");
    let path = project.join("0b5e7a1d-0000-4000-8000-000000000000.jsonl");
    let first = assistant("Bash", &json!({"command": "ls"}));
    let last = assistant("Read", &json!({"file_path": "/home/w/a"}));
    fs::write(
        &path,
        format!("{first}\n{{\"type\": \"assistant\", tool_use\n{last}\n"),
    )
    .expect("the transcript");
    assert_eq!(
        harness.tool_calls("0b5e7a1d", LIMIT).expect("the read"),
        Some(SessionCalls {
            calls: vec![
                ToolCall {
                    tool: "Bash".to_owned(),
                    command: Some("ls".to_owned()),
                    subagent: false,
                },
                ToolCall {
                    tool: "Read".to_owned(),
                    command: None,
                    subagent: false,
                },
            ],
            end_context: None,
        })
    );
}

#[test]
fn a_command_is_read_only_from_a_bash_call() {
    let (_root, harness) = stub_harness();
    let project = harness.places().projects.join("-home-w");
    fs::create_dir_all(&project).expect("the project directory");
    write_lines(
        &project.join("0b5e7a1d-0000-4000-8000-000000000000.jsonl"),
        &[
            assistant("Monitor", &json!({"command": "tail -f /w/log"})),
            assistant("Bash", &json!({"command": ["ls"]})),
        ],
    );
    let read = harness
        .tool_calls("0b5e7a1d", LIMIT)
        .expect("the read")
        .expect("the session's calls");
    let commands: Vec<Option<String>> = read.calls.into_iter().map(|call| call.command).collect();
    assert_eq!(commands, [None, None]);
}

const SESSION_ID: &str = "0b5e7a1d-0000-4000-8000-000000000000";
const CI_RUN: &str = "team-ci-run agent-team fix/T8-x 1234";

fn started_call(id: &str, tool: &str, input: &Value) -> Value {
    json!({
        "type": "assistant",
        "timestamp": "2026-12-10T01:00:00.000Z",
        "message": {
            "role": "assistant",
            "content": [{"type": "tool_use", "id": id, "name": tool, "input": input}],
        },
    })
}

fn background_call(id: &str, command: &str) -> Value {
    started_call(
        id,
        "Bash",
        &json!({"command": command, "run_in_background": true}),
    )
}

fn call_result(id: &str, text: &str, tool_use_result: &Value) -> Value {
    json!({
        "type": "user",
        "timestamp": "2026-12-10T01:00:01.000Z",
        "message": {
            "role": "user",
            "content": [{"type": "tool_result", "tool_use_id": id, "content": text}],
        },
        "toolUseResult": tool_use_result,
    })
}

fn background_result(id: &str, task: &str) -> Value {
    call_result(
        id,
        &format!("Command running in background with ID: {task}."),
        &json!({"stdout": "", "stderr": "", "backgroundTaskId": task}),
    )
}

fn request_copy(line: &Value) -> Value {
    json!({
        "type": "api-request-blob",
        "sessionId": SESSION_ID,
        "hash": "0f1e2d3c",
        "message": line["message"],
    })
}

fn running_calls(own: &[Value], subagent: &[Value]) -> Vec<RunningCall> {
    let (_root, harness) = stub_harness();
    let project = harness.places().projects.join("-home-w");
    let subagents = project.join(SESSION_ID).join("subagents");
    fs::create_dir_all(&subagents).expect("the subagents directory");
    write_lines(&project.join(format!("{SESSION_ID}.jsonl")), own);
    write_lines(&subagents.join("agent-a1.jsonl"), subagent);
    let session = SessionListing {
        session_id: Some(SESSION_ID.to_owned()),
        started_at: Some(0),
        ..SessionListing::default()
    };
    harness
        .read_transcript(&session, Duration::ZERO, LIMIT)
        .expect("the read")
        .expect("an activity")
        .running
        .expect("the running calls")
}

#[test]
fn a_request_s_copy_of_a_call_and_its_result_leaves_a_background_call_running() {
    let launch = background_call("toolu_1", CI_RUN);
    let result = background_result("toolu_1", "b1");
    let mut lines = vec![
        launch.clone(),
        result.clone(),
        request_copy(&launch),
        request_copy(&result),
    ];
    let running = running_calls(&lines, &[]);
    let [call] = running.as_slice() else {
        panic!("one call runs: {running:?}");
    };
    assert_eq!(call.command.as_deref(), Some(CI_RUN));
    assert_eq!(call.limit, Some(StallLimit::CiRun));
    assert!(call.background);

    lines.push(json!({
        "type": "queue-operation",
        "operation": "enqueue",
        "timestamp": "2026-12-10T01:30:00.000Z",
        "content": "<task-notification><tool-use-id>toolu_1</tool-use-id></task-notification>",
    }));
    assert_eq!(running_calls(&lines, &[]), []);
}

fn stop_call(id: &str, task: &str) -> Value {
    started_call(id, "TaskStop", &json!({"task_id": task}))
}

fn stop_result(id: &str, task: &str) -> Value {
    let message = format!("Successfully stopped task: {task} (make)");
    call_result(
        id,
        &message,
        &json!({"message": message, "task_id": task, "task_type": "local_bash", "command": "make"}),
    )
}

fn commands(running: &[RunningCall]) -> Vec<Option<&str>> {
    running.iter().map(|call| call.command.as_deref()).collect()
}

#[test]
fn a_stop_ends_the_background_call_whose_task_it_names_and_no_other() {
    let launches = [
        background_call("toolu_1", "make"),
        background_result("toolu_1", "b1"),
        background_call("toolu_2", CI_RUN),
        background_result("toolu_2", "b2"),
    ];
    let compaction = [
        json!({
            "type": "system",
            "subtype": "compact_boundary",
            "timestamp": "2026-12-10T01:10:00.000Z",
        }),
        json!({
            "type": "user",
            "isCompactSummary": true,
            "timestamp": "2026-12-10T01:10:00.000Z",
            "message": {"role": "user", "content": "The work so far."},
        }),
    ];
    let stop = [stop_call("toolu_3", "b1"), stop_result("toolu_3", "b1")];
    let straight = [&launches[..], &stop[..]].concat();
    let compacted = [&launches[..], &compaction[..], &stop[..]].concat();
    for lines in [straight, compacted] {
        assert_eq!(commands(&running_calls(&lines, &[])), [Some(CI_RUN)]);
    }
    assert_eq!(
        commands(&running_calls(&stop, &launches)),
        [Some(CI_RUN)],
        "a stop in one transcript ends a call launched in another of the session's"
    );
}

#[test]
fn only_a_stop_s_own_result_that_succeeded_ends_a_background_call() {
    let launch = [
        background_call("toolu_1", "make"),
        background_result("toolu_1", "b1"),
    ];
    let failed = [
        stop_call("toolu_2", "b1"),
        call_result(
            "toolu_2",
            "Could not stop task b1",
            &json!("Error: Could not stop task b1"),
        ),
    ];
    let read = [
        started_call("toolu_2", "Read", &json!({"file_path": "/home/w/a"})),
        stop_result("toolu_2", "b1"),
    ];
    for other in [failed, read] {
        let lines = [&launch[..], &other[..]].concat();
        assert_eq!(commands(&running_calls(&lines, &[])), [Some("make")]);
    }
}

fn agent_result(id: &str, status: &str, agent: &str) -> Value {
    call_result(
        id,
        "the agent's last word",
        &json!({"status": status, "agentId": agent, "prompt": "do it"}),
    )
}

#[test]
fn a_subagent_that_finished_takes_its_background_call_with_it_and_one_that_only_launched_does_not()
{
    let subagent = [
        background_call("toolu_9", "make"),
        background_result("toolu_9", "b9"),
    ];
    let finished = [
        started_call("toolu_1", "Agent", &json!({"prompt": "do it"})),
        agent_result("toolu_1", "completed", "a1"),
    ];
    assert_eq!(running_calls(&finished, &subagent), []);

    let launched = [
        started_call("toolu_1", "Agent", &json!({"prompt": "do it"})),
        agent_result("toolu_1", "async_launched", "a1"),
    ];
    assert_eq!(
        commands(&running_calls(&launched, &subagent)),
        [Some("make")]
    );

    let other = [
        started_call("toolu_1", "Agent", &json!({"prompt": "do it"})),
        agent_result("toolu_1", "completed", "a2"),
    ];
    assert_eq!(commands(&running_calls(&other, &subagent)), [Some("make")]);
}

#[test]
fn a_subagent_continued_after_it_completed_has_its_later_calls_running() {
    let own = [
        started_call("toolu_1", "Agent", &json!({"prompt": "do it"})),
        agent_result("toolu_1", "completed", "a1"),
    ];
    let mut later = background_call("toolu_9", "make");
    later["timestamp"] = json!("2026-12-10T01:05:00.000Z");
    let subagent = [
        background_call("toolu_8", "earlier"),
        background_result("toolu_8", "b8"),
        later,
        background_result("toolu_9", "b9"),
    ];
    assert_eq!(commands(&running_calls(&own, &subagent)), [Some("make")]);
}

fn unread(path: &Path, failure: &Error) {
    assert_eq!(failure.class, Class::Unavailable, "{failure}");
    let Reason::Platform(PlatformReason::PathUnavailable {
        action,
        path: named,
        ..
    }) = &failure.reason
    else {
        panic!("not a path's failure: {failure}");
    };
    assert_eq!(*action, FileAction::Read);
    assert_eq!(named, path);
}

#[test]
fn a_transcript_that_does_not_read_to_its_end_is_an_error_and_none_is_still_none() {
    let (_root, harness) = stub_harness();
    let project = harness.places().projects.join("-home-w");
    let subagents = project.join(SESSION_ID).join("subagents");
    let main = project.join(format!("{SESSION_ID}.jsonl"));
    let subagent = subagents.join("agent-a1.jsonl");
    let session = SessionListing {
        session_id: Some(SESSION_ID.to_owned()),
        started_at: Some(0),
        ..SessionListing::default()
    };
    assert_eq!(
        harness
            .read_transcript(&session, Duration::ZERO, LIMIT)
            .expect("no transcript"),
        None
    );
    assert_eq!(
        harness.tool_calls("0b5e7a1d", LIMIT).expect("no calls"),
        None
    );
    fs::create_dir_all(&subagent).expect("a subagent transcript that is a directory");
    write_lines(&main, &[background_call("toolu_1", "make")]);
    unread(
        &subagent,
        &harness
            .read_transcript(&session, Duration::ZERO, LIMIT)
            .expect_err("the subagent's transcript does not read"),
    );
    unread(
        &subagent,
        &harness
            .tool_calls("0b5e7a1d", LIMIT)
            .expect_err("the subagent's transcript does not read"),
    );
    fs::remove_file(&main).expect("the main transcript goes");
    fs::remove_dir(&subagent).expect("the subagent's goes");
    fs::create_dir_all(&main).expect("a main transcript that is a directory");
    unread(
        &main,
        &harness
            .read_transcript(&session, Duration::ZERO, LIMIT)
            .expect_err("the main transcript does not read"),
    );
}

#[test]
fn a_transcript_that_is_found_but_cannot_be_stat_ed_is_unavailable() {
    use std::os::unix::fs::PermissionsExt;

    let (_root, harness) = stub_harness();
    let project = harness.places().projects.join("-home-w");
    let main = project.join(format!("{SESSION_ID}.jsonl"));
    fs::create_dir_all(&project).expect("the project directory");
    write_lines(&main, &[background_call("toolu_1", "make")]);
    let session = SessionListing {
        session_id: Some(SESSION_ID.to_owned()),
        started_at: Some(0),
        ..SessionListing::default()
    };
    fs::set_permissions(&project, fs::Permissions::from_mode(0o644)).expect("no execute bit");
    let stat = fs::metadata(&main);
    let read = harness.read_transcript(&session, Duration::ZERO, LIMIT);
    fs::set_permissions(&project, fs::Permissions::from_mode(0o755)).expect("the bit back");
    if stat.is_ok() {
        return;
    }
    unread(
        &main,
        &read.expect_err("the main transcript cannot be stat'ed"),
    );
}
