use std::path::PathBuf;

use serde::Deserialize;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SubagentStop {
    pub session: Option<String>,
    pub agent_id: Option<String>,
    pub agent_type: String,
    pub transcript: Option<PathBuf>,
    pub last_message: Option<String>,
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

pub fn subagent_stop(event: &[u8]) -> Result<Option<SubagentStop>, serde_json::Error> {
    let stop: Stop = serde_json::from_slice(event)?;
    let given = |text: Option<String>| text.filter(|text| !text.is_empty());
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
