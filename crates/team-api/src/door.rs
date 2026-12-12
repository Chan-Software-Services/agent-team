use std::path::PathBuf;

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
pub use team_model::ids::DoorRef;

use crate::wire::{DoorJob, DoorJobResult};

pub const MAX_FILES: usize = 10;
pub const MAX_FILE: u64 = 20 * 1024 * 1024;
pub const MAX_REQUEST: u64 = 25 * 1024 * 1024;
pub const FRAMING: u64 = 64 * 1024;

#[must_use]
pub fn name_fault(name: &str) -> Option<&'static str> {
    if name.is_empty() {
        Some("its name is empty")
    } else if name.contains('/') {
        Some("its name holds a slash")
    } else if name.chars().any(char::is_control) {
        Some("its name holds a control character")
    } else {
        None
    }
}

#[must_use]
pub fn image_type(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]) {
        Some("image/png")
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        Some("image/jpeg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some("image/gif")
    } else if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        Some("image/webp")
    } else {
        None
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DoorChannel {
    Coordinator,
    Interview,
    Topic,
    Assistant,
}

impl DoorChannel {
    pub const ALL: &'static [DoorChannel] = &[
        DoorChannel::Coordinator,
        DoorChannel::Interview,
        DoorChannel::Topic,
        DoorChannel::Assistant,
    ];

    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            DoorChannel::Coordinator => "coordinator",
            DoorChannel::Interview => "interview",
            DoorChannel::Topic => "topic",
            DoorChannel::Assistant => "assistant",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum DoorPlace {
    Channel(DoorChannel),
    Conversation(DoorRef),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReadSourceJob {
    pub message: DoorRef,
    pub places: Vec<DoorPlace>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since: Option<DoorRef>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DoorMentions {
    #[default]
    Users,
    None,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DoorAttachment {
    pub path: PathBuf,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PostJob {
    pub place: DoorPlace,
    pub text: String,
    #[serde(default)]
    pub attachments: Vec<DoorAttachment>,
    #[serde(default)]
    pub mentions: DoorMentions,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub mention_owner: bool,
    #[serde(default)]
    pub flags: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EditJob {
    pub message: DoorRef,
    pub place: DoorPlace,
    pub text: String,
    #[serde(default)]
    pub mentions: DoorMentions,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RetractJob {
    pub message: DoorRef,
    pub place: DoorPlace,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationOpenJob {
    pub parent: DoorChannel,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from_message: Option<DoorRef>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationArchiveJob {
    pub conversation: DoorRef,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DoorFailureClass {
    Unavailable,
    Refused,
    NotFound,
    Bug,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DoorFailure {
    pub class: DoorFailureClass,
    pub reason: String,
}

impl DoorFailure {
    #[must_use]
    pub fn new(class: DoorFailureClass, reason: impl Into<String>) -> DoorFailure {
        DoorFailure {
            class,
            reason: reason.into(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum PlaceRole {
    Coordinator,
    Assistant,
    Interview,
    Topic,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FoundPlace {
    pub conversation: DoorRef,
    pub role: PlaceRole,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "read", rename_all = "kebab-case")]
pub enum SourceAnswer {
    Found {
        from_owner: bool,
        author: String,
        place: FoundPlace,
        created: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        since: Option<String>,
        edited: bool,
        content: String,
    },
    NotFound,
    Unreachable {
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PostedAttachment {
    pub message: DoorRef,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PostAnswer {
    pub messages: Vec<DoorRef>,
    #[serde(default)]
    pub attachments: Vec<PostedAttachment>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<DoorFailure>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct DoneAnswer {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<DoorFailure>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationOpenAnswer {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub conversation: Option<DoorRef>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<DoorFailure>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationArchiveAnswer {
    pub already: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<DoorFailure>,
}

pub fn fields<T: DeserializeOwned>(job: &DoorJob) -> Result<T, String> {
    serde_json::from_value(Value::Object(job.fields.clone())).map_err(|cause| {
        format!(
            "door job {}'s fields are not a {} job's: {cause}",
            job.id,
            job.kind.name()
        )
    })
}

#[must_use]
pub fn result(answer: &impl Serialize) -> DoorJobResult {
    match serde_json::to_value(answer) {
        Ok(Value::Object(map)) => DoorJobResult(map),
        Ok(other) => failed(&DoorFailure::new(
            DoorFailureClass::Bug,
            format!("the door's answer is not a JSON object: {other}"),
        )),
        Err(cause) => failed(&DoorFailure::new(
            DoorFailureClass::Bug,
            format!("the door's answer did not serialize: {cause}"),
        )),
    }
}

#[must_use]
pub fn failed(failure: &DoorFailure) -> DoorJobResult {
    let mut map = Map::new();
    let value =
        serde_json::to_value(failure).unwrap_or_else(|_| Value::from(failure.reason.clone()));
    map.insert("failure".to_owned(), value);
    DoorJobResult(map)
}
