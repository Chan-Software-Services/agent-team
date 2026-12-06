#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

use harness_claude_code::hook::{BashCall, additional_context, pre_tool_bash};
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
