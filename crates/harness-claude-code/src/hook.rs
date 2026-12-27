use std::path::PathBuf;

use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BashCall {
    pub command: String,
    pub cwd: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SubagentStop {
    pub session: Option<String>,
    pub agent_id: Option<String>,
    pub agent_type: String,
    pub transcript: Option<PathBuf>,
    pub last_message: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Caller {
    pub agent_id: Option<String>,
    pub agent_type: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ToolUse {
    FileWrite {
        path: String,
    },
    Shell {
        command: String,
        background: bool,
        input: Value,
    },
    Agent {
        subagent_type: Option<String>,
        model: Option<String>,
        isolation: Option<String>,
    },
    TaskStop {
        task: String,
    },
    Monitor,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToolCall {
    pub caller: Caller,
    pub id: String,
    pub cwd: PathBuf,
    pub tool: ToolUse,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HookEvent {
    PreTool(ToolCall),
    ToolReturned(ToolCall),
    ToolFailed(ToolCall),
    SubagentStart(Caller),
    SubagentStop(Caller),
}

#[derive(Deserialize)]
struct AnyEvent {
    hook_event_name: String,
    agent_id: Option<String>,
    agent_type: Option<String>,
    tool_name: Option<String>,
    tool_input: Option<Value>,
    tool_use_id: Option<String>,
    cwd: Option<PathBuf>,
}

#[derive(Deserialize)]
struct Stop {
    hook_event_name: Option<String>,
    session_id: Option<String>,
    agent_id: Option<String>,
    agent_type: Option<String>,
    agent_transcript_path: Option<String>,
    last_assistant_message: Option<String>,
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

fn given(text: Option<String>) -> Option<String> {
    text.filter(|text| !text.is_empty())
}

pub fn event(bytes: &[u8]) -> Option<HookEvent> {
    let event: AnyEvent = serde_json::from_slice(bytes).ok()?;
    let caller = Caller {
        agent_id: given(event.agent_id),
        agent_type: given(event.agent_type),
    };
    let call = |caller| {
        Some(ToolCall {
            caller,
            id: given(event.tool_use_id)?,
            cwd: event.cwd.filter(|cwd| cwd.is_absolute())?,
            tool: tool_use(&event.tool_name?, event.tool_input?)?,
        })
    };
    match event.hook_event_name.as_str() {
        "PreToolUse" => call(caller).map(HookEvent::PreTool),
        "PostToolUse" => call(caller).map(HookEvent::ToolReturned),
        "PostToolUseFailure" => call(caller).map(HookEvent::ToolFailed),
        "SubagentStart" => Some(HookEvent::SubagentStart(caller)),
        "SubagentStop" => Some(HookEvent::SubagentStop(caller)),
        _ => None,
    }
}

fn tool_use(tool: &str, input: Value) -> Option<ToolUse> {
    let text = |key: &str| match input.get(key) {
        None | Some(Value::Null) => Some(None),
        Some(Value::String(text)) => Some(given(Some(text.clone()))),
        Some(_) => None,
    };
    Some(match tool {
        "Edit" | "Write" | "MultiEdit" => ToolUse::FileWrite {
            path: text("file_path")??,
        },
        "NotebookEdit" => ToolUse::FileWrite {
            path: text("notebook_path")??,
        },
        "Bash" => ToolUse::Shell {
            command: input.get("command")?.as_str()?.to_owned(),
            background: match input.get("run_in_background") {
                None | Some(Value::Null) => false,
                Some(value) => value.as_bool()?,
            },
            input,
        },
        "Agent" | "Task" => ToolUse::Agent {
            subagent_type: text("subagent_type")?,
            model: text("model")?,
            isolation: text("isolation")?,
        },
        "TaskStop" => ToolUse::TaskStop {
            task: text("task_id")?.or(text("shell_id")?)?,
        },
        "Monitor" => ToolUse::Monitor,
        _ => ToolUse::Other,
    })
}

pub fn pre_tool_bash(event: &[u8]) -> Option<BashCall> {
    let event: Event = serde_json::from_slice(event).ok()?;
    let cwd = PathBuf::from(event.cwd);
    (event.tool_name == "Bash" && cwd.is_absolute()).then_some(BashCall {
        command: event.tool_input.command,
        cwd,
    })
}

pub fn subagent_stop(event: &[u8]) -> Result<Option<SubagentStop>, serde_json::Error> {
    let stop: Stop = serde_json::from_slice(event)?;
    if stop.hook_event_name.as_deref() != Some("SubagentStop") {
        return Ok(None);
    }
    Ok(given(stop.agent_type).map(|agent_type| SubagentStop {
        session: given(stop.session_id),
        agent_id: given(stop.agent_id),
        agent_type,
        transcript: given(stop.agent_transcript_path).map(PathBuf::from),
        last_message: given(stop.last_assistant_message),
    }))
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

pub fn starting_context(text: &str) -> String {
    json!({
        "hookSpecificOutput": {
            "hookEventName": "SubagentStart",
            "additionalContext": text,
        }
    })
    .to_string()
}

pub fn updated_input(input: &Value) -> String {
    json!({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "updatedInput": input,
        }
    })
    .to_string()
}
