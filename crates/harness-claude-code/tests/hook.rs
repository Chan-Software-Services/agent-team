#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

use std::fs;
use std::time::Duration;

use harness_claude_code::hook::{
    BashCall, Caller, HookEvent, SubagentStop, ToolCall, ToolUse, additional_context,
    event as read, pre_tool_bash, starting_context, subagent_stop, updated_input,
};
use harness_claude_code::transcript::{AgentRun, agent_run};
use serde_json::{Value, json};

fn event(value: &Value) -> Vec<u8> {
    serde_json::to_vec(value).expect("the event serialises")
}

#[test]
fn a_bash_event_gives_its_command_and_cwd() {
    let bytes = event(&json!({
        "session_id": "s",
        "hook_event_name": "PreToolUse",
        "tool_name": "Bash",
        "tool_input": {"command": "grep -rn foo src", "description": "Search"},
        "cwd": "/work/tree",
    }));
    assert_eq!(
        pre_tool_bash(&bytes),
        Some(BashCall {
            command: "grep -rn foo src".to_owned(),
            cwd: "/work/tree".into(),
        })
    );
}

#[test]
fn any_other_tool_or_a_malformed_event_gives_none() {
    let cases = [
        event(&json!({"tool_name": "Read", "tool_input": {"command": "x"}, "cwd": "/w"})),
        event(&json!({"tool_name": "Bash", "tool_input": {}, "cwd": "/w"})),
        event(&json!({"tool_name": "Bash", "tool_input": {"command": 3}, "cwd": "/w"})),
        event(&json!({"tool_name": "Bash", "tool_input": {"command": "x"}})),
        event(&json!({"tool_name": "Bash", "tool_input": {"command": "x"}, "cwd": ""})),
        event(&json!({"tool_name": "Bash", "tool_input": {"command": "x"}, "cwd": "rel"})),
        event(&json!({"tool_input": {"command": "x"}, "cwd": "/w"})),
        event(&json!(["Bash"])),
        b"{not json".to_vec(),
        Vec::new(),
        vec![0xff, 0xfe],
    ];
    for bytes in cases {
        assert_eq!(
            pre_tool_bash(&bytes),
            None,
            "{}",
            String::from_utf8_lossy(&bytes)
        );
    }
}

#[test]
fn additional_context_is_the_pre_tool_use_output_with_no_permission_decision() {
    let text = "CodeGraph: \"quoted\" \\ and\ttab";
    let output = additional_context(text);
    assert!(!output.contains('\n'));
    let value: Value = serde_json::from_str(&output).expect("the output is JSON");
    assert_eq!(
        value,
        json!({
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "additionalContext": text,
            }
        })
    );
    assert!(!output.contains("permissionDecision"));
    assert!(!output.contains("decision"));
}

fn stop(extra: &Value) -> Vec<u8> {
    let mut input = json!({
        "session_id": "5f0e1a2b-0000-4000-8000-000000000001",
        "transcript_path": "/p/main.jsonl",
        "cwd": "/work/tree",
        "agent_id": "a1b2c3",
        "agent_type": "consultant",
        "agent_transcript_path": "/p/subagents/agent-a1b2c3.jsonl",
        "last_assistant_message": "the verdict",
        "stop_hook_active": false,
        "hook_event_name": "SubagentStop",
    });
    if let (Some(input), Some(extra)) = (input.as_object_mut(), extra.as_object()) {
        for (key, value) in extra {
            input.insert(key.clone(), value.clone());
        }
    }
    event(&input)
}

#[test]
fn a_subagent_stop_event_gives_each_field_the_hook_reads() {
    assert_eq!(
        subagent_stop(&stop(&json!({}))).expect("the event parses"),
        Some(SubagentStop {
            session: Some("5f0e1a2b-0000-4000-8000-000000000001".to_owned()),
            agent_id: Some("a1b2c3".to_owned()),
            agent_type: "consultant".to_owned(),
            transcript: Some("/p/subagents/agent-a1b2c3.jsonl".into()),
            last_message: Some("the verdict".to_owned()),
        })
    );
}

#[test]
fn an_empty_or_absent_field_is_none_but_for_the_agent_type() {
    let empty = subagent_stop(&stop(&json!({
        "agent_transcript_path": "",
        "last_assistant_message": "",
        "agent_id": "",
        "session_id": "",
    })))
    .expect("the event parses")
    .expect("a consultant stop");
    assert_eq!(empty.transcript, None);
    assert_eq!(empty.last_message, None);
    assert_eq!(empty.agent_id, None);
    assert_eq!(empty.session, None);
    let bare = event(&json!({"hook_event_name": "SubagentStop", "agent_type": "consultant"}));
    let bare = subagent_stop(&bare)
        .expect("the event parses")
        .expect("a consultant stop");
    assert_eq!(bare.transcript, None);
    assert_eq!(bare.last_message, None);
}

#[test]
fn another_event_or_no_agent_type_is_not_a_subagent_stop() {
    for extra in [
        json!({"hook_event_name": "Stop"}),
        json!({"hook_event_name": "PreToolUse"}),
        json!({"hook_event_name": null}),
        json!({"agent_type": ""}),
        json!({"agent_type": null}),
    ] {
        assert_eq!(subagent_stop(&stop(&extra)).expect("it parses"), None);
    }
    assert_eq!(subagent_stop(b"{}").expect("it parses"), None);
}

#[test]
fn input_that_is_not_an_object_of_strings_is_an_error() {
    let cases = [
        b"{not json".to_vec(),
        Vec::new(),
        event(&json!(["SubagentStop"])),
        stop(&json!({"agent_type": 3})),
        stop(&json!({"agent_transcript_path": ["x"]})),
        vec![0xff, 0xfe],
    ];
    for bytes in cases {
        assert!(
            subagent_stop(&bytes).is_err(),
            "{}",
            String::from_utf8_lossy(&bytes)
        );
    }
}

fn user(content: &Value) -> Value {
    json!({"type": "user", "message": {"role": "user", "content": content}})
}

fn reply(model: &str, content: &Value) -> Value {
    json!({"type": "assistant", "message": {"role": "assistant", "model": model, "content": content}})
}

fn run_of(lines: &[Value]) -> AgentRun {
    let directory = tempfile::tempdir().expect("a temporary directory");
    let path = directory.path().join("agent.jsonl");
    let mut text = String::new();
    for line in lines {
        text.push_str(&line.to_string());
        text.push('\n');
    }
    fs::write(&path, text).expect("the transcript is written");
    agent_run(&path, Duration::from_secs(5)).expect("the transcript reads")
}

#[test]
fn a_prompt_given_as_a_string_is_the_packet_and_the_reply_the_last_text() {
    let run = run_of(&[
        user(&json!("Question: which?\nMode: choose")),
        reply(
            "claude-opus-5-5",
            &json!([{"type": "text", "text": "thinking"}]),
        ),
        reply(
            "claude-opus-5-5",
            &json!([{"type": "text", "text": "the verdict"}]),
        ),
    ]);
    assert_eq!(
        run,
        AgentRun {
            prompts: vec!["Question: which?\nMode: choose".to_owned()],
            tool_uses: 0,
            model: Some("claude-opus-5-5".to_owned()),
            last_reply: Some("the verdict".to_owned()),
            handback: None,
        }
    );
}

#[test]
fn a_prompt_given_as_text_blocks_is_their_text_in_order() {
    let run = run_of(&[
        user(&json!([
            {"type": "text", "text": "first block"},
            {"type": "image", "source": {}},
            {"type": "text", "text": "second block"},
        ])),
        reply(
            "m",
            &json!([{"type": "text", "text": "a"}, {"type": "text", "text": "b"}]),
        ),
    ]);
    assert_eq!(run.prompts, vec!["first block\nsecond block".to_owned()]);
    assert_eq!(run.last_reply.as_deref(), Some("a\nb"));
}

#[test]
fn each_tool_use_block_is_counted() {
    let run = run_of(&[
        user(&json!("packet")),
        reply(
            "m",
            &json!([
                {"type": "tool_use", "id": "t1", "name": "Read", "input": {}},
                {"type": "text", "text": "looking"},
                {"type": "tool_use", "id": "t2", "name": "Bash", "input": {}},
            ]),
        ),
        reply(
            "m",
            &json!([{"type": "tool_use", "id": "t3", "name": "Read", "input": {}}]),
        ),
    ]);
    assert_eq!(run.tool_uses, 3);
    assert_eq!(run.last_reply.as_deref(), Some("looking"));
}

fn hand_back(id: &str, report: &str) -> Value {
    reply(
        "m",
        &json!([{"type": "tool_use", "id": id, "name": "SubagentHandback", "input": {"message": report, "kind": "report"}}]),
    )
}

#[test]
fn a_subagents_hand_back_call_is_no_tool_use_and_its_message_is_the_report() {
    let run = run_of(&[
        user(&json!("packet")),
        reply("m", &json!([{"type": "text", "text": "thinking"}])),
        hand_back("h1", "the verdict, in full"),
        user(&json!([{"type": "tool_result", "tool_use_id": "h1", "content": "sent"}])),
    ]);
    assert_eq!(
        (
            run.tool_uses,
            run.handback.as_deref(),
            run.last_reply.as_deref()
        ),
        (0, Some("the verdict, in full"), Some("thinking"))
    );
    assert_eq!(run.prompts, vec!["packet".to_owned()]);
}

fn meta_line(origin: &Value, content: &str) -> Value {
    json!({"type": "user", "isMeta": true, "origin": origin, "isSidechain": true, "promptId": "p1", "message": {"role": "user", "content": content}})
}

const REMINDER: &str = "<system-reminder>\nYour final report is delivered through SubagentHandback: when your work is complete, call SubagentHandback({message: <your full report>}).\n</system-reminder>";
const NUDGE: &str =
    "The previous response failed to produce a valid tool call. Please retry the tool call now.";

#[test]
fn the_harness_hand_back_reminder_after_the_packet_is_no_second_prompt() {
    let run = run_of(&[
        json!({"type": "user", "isMeta": null, "origin": null, "rowSource": "recorded", "isSidechain": true, "promptId": "p1", "message": {"role": "user", "content": "packet"}}),
        meta_line(&Value::Null, REMINDER),
        reply("m", &json!([{"type": "text", "text": "the verdict"}])),
        hand_back("h1", "the verdict"),
        user(&json!([{"type": "tool_result", "tool_use_id": "h1", "content": "sent"}])),
    ]);
    assert_eq!(run.prompts, vec!["packet".to_owned()]);
    assert_eq!(run.tool_uses, 0);
    assert_eq!(run.handback.as_deref(), Some("the verdict"));
}

#[test]
fn the_retry_nudge_and_a_task_notification_are_no_prompts() {
    let run = run_of(&[
        user(&json!("packet")),
        meta_line(&Value::Null, NUDGE),
        meta_line(
            &json!({"kind": "task-notification", "producer": "session-task"}),
            "[SYSTEM NOTIFICATION - NOT USER INPUT]\na task ended",
        ),
        reply("m", &json!([{"type": "text", "text": "a verdict"}])),
    ]);
    assert_eq!(run.prompts, vec!["packet".to_owned()]);
}

#[test]
fn a_meta_line_of_no_known_shape_is_a_prompt_so_a_continuation_is_counted() {
    let run = run_of(&[
        user(&json!("packet")),
        reply("m", &json!([{"type": "text", "text": "a verdict"}])),
        meta_line(&json!({"kind": "human"}), "and what about C?"),
        meta_line(&Value::Null, "a note nobody knows"),
        meta_line(&json!({"kind": "human"}), &format!("{NUDGE} Again.")),
        reply("m", &json!([{"type": "text", "text": "another"}])),
    ]);
    assert_eq!(
        run.prompts,
        vec![
            "packet".to_owned(),
            "and what about C?".to_owned(),
            "a note nobody knows".to_owned(),
            format!("{NUDGE} Again."),
        ]
    );
}

const BOUNCE: &str = "[handback-send-enforce] Your report has not been delivered. Call SubagentHandback({message: <your full report>}) now; the call ends your run.";

#[test]
fn the_harness_hand_back_bounce_note_after_a_reply_is_no_second_prompt() {
    let run = run_of(&[
        json!({"type": "user", "isMeta": null, "isSidechain": true, "promptId": "p1", "message": {"role": "user", "content": "packet"}}),
        meta_line(&Value::Null, REMINDER),
        reply("m", &json!([{"type": "text", "text": "a verdict"}])),
        meta_line(&Value::Null, BOUNCE),
        hand_back("h1", "the verdict, in full"),
        user(
            &json!([{"type": "tool_result", "tool_use_id": "h1", "content": "Report delivered to your caller."}]),
        ),
    ]);
    assert_eq!(run.prompts, vec!["packet".to_owned()]);
    assert_eq!(run.tool_uses, 0);
    assert_eq!(run.handback.as_deref(), Some("the verdict, in full"));
}

#[test]
fn only_a_meta_line_that_starts_with_the_bounce_tag_is_the_bounce_note() {
    let run = run_of(&[
        user(&json!("packet")),
        reply("m", &json!([{"type": "text", "text": "a verdict"}])),
        user(&json!(BOUNCE)),
        meta_line(&Value::Null, &format!("and then: {BOUNCE}")),
        meta_line(&Value::Null, BOUNCE),
    ]);
    assert_eq!(
        run.prompts,
        vec![
            "packet".to_owned(),
            BOUNCE.to_owned(),
            format!("and then: {BOUNCE}"),
        ]
    );
}

#[test]
fn a_real_second_prompt_is_counted_beside_a_known_harness_note() {
    let run = run_of(&[
        user(&json!("packet")),
        meta_line(&Value::Null, REMINDER),
        reply("m", &json!([{"type": "text", "text": "a verdict"}])),
        user(&json!("and what about C?")),
        reply("m", &json!([{"type": "text", "text": "another"}])),
    ]);
    assert_eq!(
        run.prompts,
        vec!["packet".to_owned(), "and what about C?".to_owned()]
    );
}

#[test]
fn a_hand_back_among_real_tool_calls_leaves_the_real_ones_counted() {
    let run = run_of(&[
        user(&json!("packet")),
        reply(
            "m",
            &json!([
                {"type": "tool_use", "id": "t1", "name": "Read", "input": {}},
                {"type": "tool_use", "id": "h1", "name": "SubagentHandback", "input": {"message": "report", "kind": "report"}},
            ]),
        ),
        reply(
            "m",
            &json!([{"type": "tool_use", "id": "t2", "name": "Bash", "input": {}}]),
        ),
    ]);
    assert_eq!(
        (run.tool_uses, run.handback.as_deref()),
        (2, Some("report"))
    );
}

#[test]
fn only_the_exact_hand_back_name_is_left_out_and_a_blank_message_is_no_report() {
    let run = run_of(&[
        user(&json!("packet")),
        reply(
            "m",
            &json!([
                {"type": "tool_use", "id": "a", "name": "subagenthandback", "input": {"message": "x"}},
                {"type": "tool_use", "id": "b", "name": "mcp__x__SubagentHandback", "input": {"message": "y"}},
                {"type": "tool_use", "id": "c", "name": "SubagentHandback", "input": {"message": "  ", "kind": "report"}},
                {"type": "tool_use", "id": "d", "name": "SubagentHandback", "input": {}},
            ]),
        ),
    ]);
    assert_eq!((run.tool_uses, run.handback), (2, None));
}

#[test]
fn the_last_hand_back_is_the_report() {
    let run = run_of(&[
        user(&json!("packet")),
        hand_back("h1", "first"),
        hand_back("h2", "second"),
    ]);
    assert_eq!(
        (run.tool_uses, run.handback.as_deref()),
        (0, Some("second"))
    );
}

#[test]
fn two_user_prompts_are_two_prompts() {
    let run = run_of(&[
        user(&json!("packet")),
        reply("m", &json!([{"type": "text", "text": "verdict"}])),
        user(&json!([{"type": "text", "text": "are you sure?"}])),
        reply("m", &json!([{"type": "text", "text": "yes"}])),
    ]);
    assert_eq!(
        run.prompts,
        vec!["packet".to_owned(), "are you sure?".to_owned()]
    );
}

#[test]
fn tool_results_among_user_lines_are_not_prompts() {
    let run = run_of(&[
        user(&json!("packet")),
        reply(
            "m",
            &json!([{"type": "tool_use", "id": "t1", "name": "Read", "input": {}}]),
        ),
        user(&json!([{"type": "tool_result", "tool_use_id": "t1", "content": "file text"}])),
        user(&json!([
            {"type": "text", "text": "note"},
            {"type": "tool_result", "tool_use_id": "t1", "content": "more"},
        ])),
        reply("m", &json!([{"type": "text", "text": "verdict"}])),
    ]);
    assert_eq!(run.prompts, vec!["packet".to_owned()]);
    assert_eq!(run.tool_uses, 1);
}

#[test]
fn a_transcript_with_no_reply_has_no_model_or_last_text_and_odd_lines_are_skipped() {
    let directory = tempfile::tempdir().expect("a temporary directory");
    let path = directory.path().join("agent.jsonl");
    let lines = [
        "not json".to_owned(),
        json!({"type": "summary", "summary": "x"}).to_string(),
        json!({"type": "user"}).to_string(),
        json!({"type": "user", "message": {"content": 3}}).to_string(),
        user(&json!("   ")).to_string(),
        user(&json!("packet")).to_string(),
        reply("<synthetic>", &json!([{"type": "text", "text": "  "}])).to_string(),
    ];
    fs::write(&path, lines.join("\n")).expect("the transcript is written");
    assert_eq!(
        agent_run(&path, Duration::from_secs(5)).expect("it reads"),
        AgentRun {
            prompts: vec!["packet".to_owned()],
            ..AgentRun::default()
        }
    );
}

#[test]
fn a_transcript_that_is_missing_is_an_error_naming_the_path() {
    let directory = tempfile::tempdir().expect("a temporary directory");
    let path = directory.path().join("gone.jsonl");
    let error = agent_run(&path, Duration::from_secs(5)).expect_err("a missing file");
    assert!(error.to_string().contains("gone.jsonl"), "{error}");
}

fn tool_event(name: &str, tool: &str, input: &Value) -> Vec<u8> {
    event(&json!({
        "session_id": "s",
        "hook_event_name": name,
        "tool_name": tool,
        "tool_input": input,
        "tool_use_id": "toolu_1",
        "cwd": "/work/tree",
    }))
}

fn used(tool: &str, input: &Value) -> Option<ToolUse> {
    match read(&tool_event("PreToolUse", tool, input))? {
        HookEvent::PreTool(call) => Some(call.tool),
        HookEvent::ToolReturned(_)
        | HookEvent::ToolFailed(_)
        | HookEvent::SubagentStart(_)
        | HookEvent::SubagentStop(_) => {
            panic!("a PreToolUse reads as one")
        }
    }
}

fn words(words: &[&str]) -> Vec<Option<String>> {
    words
        .iter()
        .map(|word| (!word.is_empty()).then(|| (*word).to_owned()))
        .collect()
}

#[test]
fn a_tool_call_gives_its_caller_its_id_and_what_it_does() {
    let input = json!({"command": "ls", "run_in_background": true, "timeout": 5});
    let call = |agent_id: Option<&str>, agent_type: Option<&str>| ToolCall {
        caller: Caller {
            agent_id: agent_id.map(str::to_owned),
            agent_type: agent_type.map(str::to_owned),
        },
        id: "toolu_1".to_owned(),
        cwd: "/work/tree".into(),
        tool: ToolUse::Shell {
            command: "ls".to_owned(),
            background: true,
            input: input.clone(),
        },
    };
    assert_eq!(
        read(&tool_event("PreToolUse", "Bash", &input)),
        Some(HookEvent::PreTool(call(None, None)))
    );
    let mut helper: Value =
        serde_json::from_slice(&tool_event("PostToolUse", "Bash", &input)).expect("an event");
    helper["agent_id"] = json!("a1");
    helper["agent_type"] = json!("lead:helper");
    let of_helper = call(Some("a1"), Some("lead:helper"));
    assert_eq!(
        read(&event(&helper)),
        Some(HookEvent::ToolReturned(of_helper.clone()))
    );
    helper["hook_event_name"] = json!("PostToolUseFailure");
    assert_eq!(
        read(&event(&helper)),
        Some(HookEvent::ToolFailed(of_helper))
    );
}

#[test]
fn each_tool_gives_the_fields_a_guard_judges() {
    for tool in ["Edit", "Write", "MultiEdit"] {
        assert_eq!(
            used(tool, &json!({"file_path": "/a", "content": "x"})),
            Some(ToolUse::FileWrite {
                path: "/a".to_owned()
            }),
            "{tool}"
        );
    }
    assert_eq!(
        used("NotebookEdit", &json!({"notebook_path": "/n.ipynb"})),
        Some(ToolUse::FileWrite {
            path: "/n.ipynb".to_owned()
        })
    );
    for (tool, input, given) in [
        ("Agent", json!({"prompt": "x"}), ["", "", ""]),
        (
            "Task",
            json!({"subagent_type": "a", "model": null}),
            ["a", "", ""],
        ),
        (
            "Agent",
            json!({"subagent_type": "a", "model": "m", "isolation": "worktree"}),
            ["a", "m", "worktree"],
        ),
    ] {
        let mut given = words(&given).into_iter();
        assert_eq!(
            used(tool, &input),
            Some(ToolUse::Agent {
                subagent_type: given.next().flatten(),
                model: given.next().flatten(),
                isolation: given.next().flatten(),
            }),
            "{input}"
        );
    }
    for input in [json!({"task_id": "a1"}), json!({"shell_id": "a1"})] {
        assert_eq!(
            used("TaskStop", &input),
            Some(ToolUse::TaskStop {
                task: "a1".to_owned()
            }),
            "{input}"
        );
    }
    assert_eq!(used("Monitor", &json!({})), Some(ToolUse::Monitor));
    assert_eq!(
        used("Read", &json!({"file_path": "/a"})),
        Some(ToolUse::Other)
    );
}

#[test]
fn a_subagent_event_gives_the_subagent() {
    let given = |name: &str| {
        read(&event(&json!({
            "hook_event_name": name, "agent_id": "a1", "agent_type": "lead:helper",
        })))
    };
    let caller = Caller {
        agent_id: Some("a1".to_owned()),
        agent_type: Some("lead:helper".to_owned()),
    };
    assert_eq!(
        given("SubagentStart"),
        Some(HookEvent::SubagentStart(caller.clone()))
    );
    assert_eq!(given("SubagentStop"), Some(HookEvent::SubagentStop(caller)));
}

#[test]
fn an_event_that_cannot_be_judged_gives_none() {
    let mut no_id: Value =
        serde_json::from_slice(&tool_event("PreToolUse", "Bash", &json!({"command": "ls"})))
            .expect("an event");
    no_id["tool_use_id"] = json!("");
    for bytes in [
        b"not json".to_vec(),
        event(&json!({"tool_name": "Bash"})),
        event(&no_id),
        tool_event("Stop", "Bash", &json!({"command": "ls"})),
        tool_event("PreToolUse", "Bash", &json!({})),
        tool_event(
            "PreToolUse",
            "Bash",
            &json!({"command": "ls", "run_in_background": "yes"}),
        ),
        tool_event("PreToolUse", "Edit", &json!({"path": "/a"})),
        tool_event("PreToolUse", "Agent", &json!({"model": 5})),
        tool_event("PreToolUse", "TaskStop", &json!({})),
    ] {
        assert_eq!(read(&bytes), None, "{}", String::from_utf8_lossy(&bytes));
    }
}

#[test]
fn a_changed_input_and_a_starting_context_are_the_harness_s_answers() {
    let parsed = |text: String| serde_json::from_str::<Value>(&text).expect("JSON");
    assert_eq!(
        parsed(updated_input(&json!({"command": "ls", "timeout": 5}))),
        json!({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "updatedInput": {"command": "ls", "timeout": 5},
        }})
    );
    assert_eq!(
        parsed(starting_context("Read it")),
        json!({"hookSpecificOutput": {
            "hookEventName": "SubagentStart",
            "additionalContext": "Read it",
        }})
    );
}
