#![cfg(test)]
#![cfg(unix)]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

mod common;

use std::fs;
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Output, Stdio};

use serde_json::{Value, json};
use team_api::fake::{Fake, Reply, Seen};
use team_api::wire::{ConsultRecordAnswer, ConsultRecordRequest};

const MIB: usize = 1 << 20;

fn silent(output: &Output, case: &str) {
    assert_eq!(
        (
            output.status.code(),
            output.stdout.as_slice(),
            output.stderr.as_slice()
        ),
        (Some(0), &b""[..], &b""[..]),
        "{case}"
    );
}

#[test]
fn a_malformed_hook_line_adds_nothing_and_exits_0() {
    for words in [
        &["hook"][..],
        &["hook", "consult-record", "--json"],
        &["hook", "other"],
    ] {
        let mut child = Command::new(env!("CARGO_BIN_EXE_team"))
            .args(words)
            .env_clear()
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("team runs");
        let _ignored = child.stdin.take().expect("stdin").write_all(b"{}");
        silent(
            &child.wait_with_output().expect("team ends"),
            &words.join(" "),
        );
    }
}

const PACKET: &str =
    "Mode: choose\nTask: T830\nQuestion: Which way?\nOptions:\nA. first\nB. second\n";

struct Consult {
    _root: tempfile::TempDir,
    user: PathBuf,
    runtime: PathBuf,
    home: PathBuf,
    transcript: PathBuf,
}

fn consult() -> Consult {
    let root = common::home();
    let user = root.path().join("user");
    let runtime = common::runtime_dir(&user);
    let home = root.path().join("records");
    let config = user.join(".config/agent-team");
    for dir in [&user, &runtime, &home, &config] {
        fs::create_dir_all(dir).expect("dir");
    }
    fs::write(config.join("machine"), "box\n").expect("machine");
    let transcript = root.path().join("agent.jsonl");
    Consult {
        _root: root,
        user,
        runtime,
        home,
        transcript,
    }
}

impl Consult {
    fn transcript(&self, lines: &[Value]) {
        let text: Vec<String> = lines.iter().map(Value::to_string).collect();
        fs::write(&self.transcript, text.join("\n") + "\n").expect("transcript");
    }

    fn serve(&self, answer: ConsultRecordAnswer) -> Seen {
        self.serve_reply(200, serde_json::to_string(&answer).expect("serializes"))
    }

    fn serve_reply(&self, status: u16, body: String) -> Seen {
        Fake::serve(&self.runtime, &self.home, move |call| {
            if call.path == "/v1/consults/record" {
                Reply::json(status, body.clone())
            } else {
                Reply::json(404, String::new())
            }
        })
        .expect("the fake serves")
        .detach()
    }

    fn run(&self, env: &[(&str, &str)], input: &[u8]) -> Output {
        let mut command = Command::new(env!("CARGO_BIN_EXE_team"));
        command
            .args(["hook", "consult-record"])
            .env_clear()
            .env("HOME", &self.user)
            .env("TEAM_HOME", &self.home)
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.user))
            .envs(env.iter().copied())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let mut child = command.spawn().expect("team runs");
        let written = child.stdin.take().expect("stdin").write_all(input);
        if let Err(error) = written {
            assert_eq!(
                error.kind(),
                std::io::ErrorKind::BrokenPipe,
                "input written"
            );
        }
        child.wait_with_output().expect("team ends")
    }

    fn stop(&self, extra: Value) -> Vec<u8> {
        let mut value = json!({
            "session_id": "sess-1",
            "hook_event_name": "SubagentStop",
            "agent_id": "a1",
            "agent_type": "consultant",
            "agent_transcript_path": self.transcript,
            "last_assistant_message": "Take the second way.",
        });
        for (key, field) in extra.as_object().expect("an object") {
            value[key] = field.clone();
        }
        value.to_string().into_bytes()
    }
}

fn answered() -> ConsultRecordAnswer {
    ConsultRecordAnswer {
        outcome: "recorded".to_owned(),
        reference: Some("consults/T830/1.md".to_owned()),
        why: None,
        task: "T830".to_owned(),
    }
}

fn sent(seen: &Seen) -> Vec<ConsultRecordRequest> {
    seen.except_hello()
        .into_iter()
        .map(|call| {
            assert_eq!(call.path, "/v1/consults/record");
            serde_json::from_str(&call.body).expect("a consult_record body")
        })
        .collect()
}

fn one_line(output: &Output, line: &str) {
    assert_eq!(
        (
            output.status.code(),
            output.stdout.as_slice(),
            String::from_utf8_lossy(&output.stderr).into_owned()
        ),
        (Some(0), &b""[..], format!("{line}\n"))
    );
}

fn quiet(output: &Output) {
    assert_eq!(
        (
            output.status.code(),
            output.stdout.as_slice(),
            output.stderr.as_slice()
        ),
        (Some(0), &b""[..], &b""[..]),
        "{output:?}"
    );
}

fn user_line(content: &Value) -> Value {
    json!({"type": "user", "message": {"role": "user", "content": content}})
}

fn reply_line(model: &str, content: &Value) -> Value {
    json!({"type": "assistant", "message": {"role": "assistant", "model": model, "content": content}})
}

#[test]
fn a_finished_consultant_is_sent_to_teamd_as_one_consult_record() {
    let consult = consult();
    consult.transcript(&[
        user_line(&json!(PACKET)),
        reply_line(
            "claude-opus-5-5",
            &json!([{"type": "text", "text": "Take it."}]),
        ),
    ]);
    let seen = consult.serve(answered());

    let output = consult.run(
        &[("AGENT_TEAM_ROLE", "builder"), ("AGENT_TEAM_TASK", "T1")],
        &consult.stop(json!({})),
    );

    quiet(&output);
    assert_eq!(
        sent(&seen),
        vec![ConsultRecordRequest {
            packet: Some(PACKET.to_owned()),
            verdict: Some("Take the second way.".to_owned()),
            tools: Some(0),
            prompts: Some(1),
            model: Some("claude-opus-5-5".to_owned()),
            agent: Some("a1".to_owned()),
            session: "sess-1".to_owned(),
            role: Some("builder".to_owned()),
            task: Some("T830".to_owned()),
        }]
    );
}

#[test]
fn the_task_session_and_verdict_fall_back_to_the_environment_and_the_last_reply() {
    let consult = consult();
    consult.transcript(&[
        user_line(&json!([{"type": "text", "text": "Mode: choose\nQuestion: Which way?\nOptions:\nA. first\nB. second\n"}])),
        reply_line(
            "claude-opus-5-5",
            &json!([{"type": "text", "text": "Take it."}]),
        ),
    ]);
    let seen = consult.serve(answered());
    let input = consult.stop(json!({"session_id": "", "last_assistant_message": ""}));

    let output = consult.run(
        &[
            ("AGENT_TEAM_TASK", "T1"),
            ("CLAUDE_CODE_SESSION_ID", "from-env"),
        ],
        &input,
    );

    quiet(&output);
    let requests = sent(&seen);
    assert_eq!(requests.len(), 1);
    assert_eq!(
        (
            requests[0].session.as_str(),
            requests[0].task.as_deref(),
            requests[0].verdict.as_deref(),
            requests[0].role.as_deref(),
            requests[0].packet.as_deref(),
        ),
        (
            "from-env",
            Some("T1"),
            Some("Take it."),
            None,
            Some("Mode: choose\nQuestion: Which way?\nOptions:\nA. first\nB. second\n")
        )
    );
}

#[test]
fn tool_calls_and_a_second_prompt_are_counted_for_teamd_to_refuse() {
    let consult = consult();
    consult.transcript(&[
        user_line(&json!(PACKET)),
        reply_line(
            "m",
            &json!([{"type": "tool_use", "id": "t", "name": "Read", "input": {}}]),
        ),
        user_line(&json!([{"type": "tool_result", "tool_use_id": "t", "content": "x"}])),
        user_line(&json!("More?")),
        reply_line("m", &json!([{"type": "text", "text": "Done."}])),
    ]);
    let seen = consult.serve(ConsultRecordAnswer {
        outcome: "refused".to_owned(),
        reference: None,
        why: Some("the consultant used 1 tool\nsecond line".to_owned()),
        task: "T830".to_owned(),
    });

    let output = consult.run(&[], &consult.stop(json!({})));

    one_line(&output, "consult not recorded: the consultant used 1 tool");
    let requests = sent(&seen);
    assert_eq!((requests[0].tools, requests[0].prompts), (Some(1), Some(2)));
}

#[test]
fn a_background_consultant_that_ends_in_a_hand_back_is_sent_with_no_tools_and_its_report_as_the_verdict()
 {
    let consult = consult();
    consult.transcript(&[
        user_line(&json!(PACKET)),
        json!({"type": "user", "isMeta": true, "message": {"role": "user", "content": "<system-reminder>\nYour final report is delivered through SubagentHandback.\n</system-reminder>"}}),
        reply_line(
            "claude-opus-5-5",
            &json!([{"type": "tool_use", "id": "h1", "name": "SubagentHandback", "input": {"message": "Take the first way.", "kind": "report"}}]),
        ),
        user_line(&json!([{"type": "tool_result", "tool_use_id": "h1", "content": "sent"}])),
    ]);
    let seen = consult.serve(answered());

    let output = consult.run(
        &[("AGENT_TEAM_ROLE", "builder")],
        &consult.stop(json!({"last_assistant_message": ""})),
    );

    quiet(&output);
    let requests = sent(&seen);
    assert_eq!(requests.len(), 1);
    assert_eq!(
        (
            requests[0].tools,
            requests[0].prompts,
            requests[0].verdict.as_deref()
        ),
        (Some(0), Some(1), Some("Take the first way."))
    );
}

#[test]
fn another_agent_type_and_another_event_send_nothing() {
    let consult = consult();
    consult.transcript(&[user_line(&json!(PACKET))]);
    let seen = consult.serve(answered());

    for extra in [
        json!({"agent_type": "Explore"}),
        json!({"agent_type": ""}),
        json!({"hook_event_name": "Stop"}),
    ] {
        quiet(&consult.run(&[], &consult.stop(extra.clone())));
        assert_eq!(sent(&seen), Vec::new(), "{extra}");
    }
}

#[test]
fn a_hook_that_cannot_record_exits_0_silent_on_stdout_with_one_stderr_line() {
    let consult = consult();
    consult.transcript(&[user_line(&json!(PACKET))]);

    one_line(
        &consult.run(&[], &consult.stop(json!({}))),
        "consult not recorded: teamd did not answer",
    );

    let seen = consult.serve(answered());
    let output = consult.run(&[], b"{not json");
    let stderr = String::from_utf8_lossy(&output.stderr).into_owned();
    assert_eq!(
        (output.status.code(), output.stdout.as_slice()),
        (Some(0), &b""[..])
    );
    assert!(
        stderr.starts_with("consult not recorded: ") && stderr.matches('\n').count() == 1,
        "{stderr}"
    );
    assert_eq!(sent(&seen), Vec::new());

    let missing = consult.stop(json!({"agent_transcript_path": consult.home.join("nope")}));
    let output = consult.run(&[], &missing);
    let stderr = String::from_utf8_lossy(&output.stderr).into_owned();
    assert_eq!(
        (output.status.code(), output.stdout.as_slice()),
        (Some(0), &b""[..])
    );
    assert!(
        stderr.starts_with("consult not recorded: ") && stderr.contains("nope"),
        "{stderr}"
    );
    assert_eq!(stderr.matches('\n').count(), 1, "{stderr}");
    let requests = sent(&seen);
    assert_eq!(requests.len(), 1);
    assert_eq!((requests[0].tools, requests[0].prompts), (None, None));
}

#[test]
fn a_hook_that_teamd_refuses_prints_teamds_own_words_on_stderr() {
    let consult = consult();
    consult.transcript(&[user_line(&json!(PACKET))]);
    let refusal = json!({"error": {
        "class": "refused",
        "reason": "a_newer_teamds_reason",
        "message": "a newer teamd's words",
    }});
    let seen = consult.serve_reply(403, refusal.to_string());

    one_line(
        &consult.run(&[], &consult.stop(json!({}))),
        "consult not recorded: a newer teamd's words",
    );
    assert_eq!(sent(&seen).len(), 1);
}

#[test]
fn an_input_over_a_mebibyte_is_refused_with_the_stderr_line() {
    let consult = consult();
    let output = consult.run(&[], &vec![b' '; MIB + 1]);
    one_line(
        &output,
        "consult not recorded: the hook input is over 1 MiB",
    );
}

#[test]
fn the_hook_is_named_in_its_group_help() {
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["hook", "--help"])
        .output()
        .expect("team runs");
    let help = String::from_utf8_lossy(&output.stdout).into_owned();
    assert!(help.contains("consult-record"), "{help}");
}
