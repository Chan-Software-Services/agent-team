use std::path::PathBuf;

use serde::Deserialize;
use serde_json::json;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BashCall {
    pub command: String,
    pub cwd: PathBuf,
}

#[derive(Deserialize)]
struct Event {
    tool_name: String,
    tool_input: Input,
    cwd: String,
}

#[derive(Deserialize)]
struct Input {
    command: String,
}

pub fn pre_tool_bash(event: &[u8]) -> Option<BashCall> {
    let event: Event = serde_json::from_slice(event).ok()?;
    let cwd = PathBuf::from(event.cwd);
    (event.tool_name == "Bash" && cwd.is_absolute()).then_some(BashCall {
        command: event.tool_input.command,
        cwd,
    })
}

pub fn additional_context(text: &str) -> String {
    json!({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "additionalContext": text,
        }
    })
    .to_string()
}
