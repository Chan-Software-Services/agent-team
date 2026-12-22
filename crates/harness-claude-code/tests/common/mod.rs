#![allow(
    clippy::indexing_slicing,
    reason = "a failed expectation is the test's report"
)]

use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

use harness_claude_code::verbs::{ClaudeCode, Places};
use serde_json::{Value, json};
use team_harness::harness::{SessionCalls, ToolCall};
use team_platform::fake::FakePlatform;
use team_platform::{Environment, Platform};

#[allow(
    dead_code,
    reason = "the verbs tests build theirs with a scripted platform"
)]
pub fn claude_code(root: &Path, stub: &str) -> ClaudeCode {
    claude_code_with(root, stub, |_| {})
}

pub fn claude_code_with(root: &Path, stub: &str, script: impl FnOnce(&FakePlatform)) -> ClaudeCode {
    claude_code_on(root, stub, |platform| {
        script(&platform);
        Box::new(platform)
    })
}

pub fn claude_code_on(
    root: &Path,
    stub: &str,
    wrap: impl FnOnce(FakePlatform) -> Box<dyn Platform>,
) -> ClaudeCode {
    let bin = root.join("bin");
    fs::create_dir_all(&bin).expect("the stub's directory");
    let program = bin.join("claude");
    fs::write(&program, stub).expect("the stub");
    fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).expect("the stub's mode");
    let mut places = Places::of(&Environment::inside(root), 1000);
    let mut path = OsString::from(&bin);
    path.push(":/usr/bin:/bin");
    places.environment = vec![(OsString::from("PATH"), path)];
    let platform = FakePlatform::new(root).expect("a fake platform inside the root");
    ClaudeCode::new(wrap(platform), places)
}

#[allow(
    dead_code,
    reason = "the verbs tests share this module and write no transcripts"
)]
pub fn write_session(projects: &Path, harness_id: &str, session: &SessionCalls) {
    let project = projects.join("-home-w");
    fs::create_dir_all(&project).expect("the project directory");
    let stem = format!("{harness_id}-0000-4000-8000-000000000000");
    let usage = |input: u64, read: u64, creation: u64| {
        session.end_context.map(|_| {
            json!({
                "input_tokens": input,
                "cache_read_input_tokens": read,
                "cache_creation_input_tokens": creation,
                "output_tokens": 7,
            })
        })
    };
    let line = |content: Value, usage: Option<Value>| {
        let mut message = json!({"role": "assistant", "content": content});
        if let Some(usage) = usage {
            message["usage"] = usage;
        }
        format!(
            "{}\n",
            json!({"type": "assistant", "sessionId": stem, "message": message})
        )
    };
    let tool_use = |call: &ToolCall| {
        let input = call.command.as_ref().map_or_else(
            || json!({"file_path": "/home/w/notes.md"}),
            |command| json!({"command": command, "description": "a call"}),
        );
        json!([{"type": "tool_use", "id": "toolu_1", "name": call.tool, "input": input}])
    };
    let mut own = String::new();
    let mut theirs = String::new();
    for call in &session.calls {
        if call.subagent {
            theirs.push_str(&line(tool_use(call), usage(1000, 1000, 1000)));
        } else {
            own.push_str(&line(tool_use(call), usage(1, 1, 1)));
        }
    }
    if let Some(end) = session.end_context {
        let input = end / 6;
        let creation = end / 3;
        own.push_str(&line(
            json!([{"type": "text", "text": "done"}]),
            usage(input, end - input - creation, creation),
        ));
    }
    let path = project.join(format!("{stem}.jsonl"));
    fs::write(&path, own).expect("the main transcript");
    let subagents = project.join(&stem).join("subagents");
    fs::create_dir_all(&subagents).expect("the subagents directory");
    fs::write(subagents.join("agent-a1.jsonl"), theirs).expect("the subagent's transcript");
}
