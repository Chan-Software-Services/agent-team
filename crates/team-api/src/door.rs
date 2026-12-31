use std::path::PathBuf;

use schemars::JsonSchema;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
pub use team_model::ids::DoorRef;

use crate::wire::{DoorJobKind, DoorJobResult};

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

#[must_use]
pub fn markdown_type(name: &str, bytes: &[u8]) -> Option<&'static str> {
    (name.ends_with(".md") && std::str::from_utf8(bytes).is_ok()).then_some("text/markdown")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(untagged)]
pub enum DoorPlace {
    Channel(DoorChannel),
    Conversation(DoorRef),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ReadSourceJob {
    pub message: DoorRef,
    pub places: Vec<DoorPlace>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since: Option<DoorRef>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
pub enum DoorMentions {
    #[default]
    Users,
    None,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DoorAttachment {
    pub path: PathBuf,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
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
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub followed_by: Vec<PostSection>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PostSection {
    pub text: String,
    #[serde(default)]
    pub attachments: Vec<DoorAttachment>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct EditJob {
    pub message: DoorRef,
    pub place: DoorPlace,
    pub text: String,
    #[serde(default)]
    pub mentions: DoorMentions,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct RetractJob {
    pub message: DoorRef,
    pub place: DoorPlace,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConversationOpenJob {
    pub parent: DoorChannel,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from_message: Option<DoorRef>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConversationArchiveJob {
    pub conversation: DoorRef,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
pub enum DoorFailureClass {
    Unavailable,
    Refused,
    NotFound,
    Bug,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
pub enum PlaceRole {
    Coordinator,
    Assistant,
    Interview,
    Topic,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FoundPlace {
    pub conversation: DoorRef,
    pub role: PlaceRole,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PostedAttachment {
    pub message: DoorRef,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[schemars(rename = "DoorPostAnswer")]
pub struct PostAnswer {
    pub messages: Vec<DoorRef>,
    #[serde(default)]
    pub attachments: Vec<PostedAttachment>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<DoorFailure>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub sectioned: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct DoneAnswer {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<DoorFailure>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[schemars(rename = "DoorConversationOpenAnswer")]
pub struct ConversationOpenAnswer {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub conversation: Option<DoorRef>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<DoorFailure>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[schemars(rename = "DoorConversationArchiveAnswer")]
pub struct ConversationArchiveAnswer {
    pub already: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<DoorFailure>,
}

pub trait DoorJobType: Into<DoorWork> {
    const KIND: DoorJobKind;
    type Answer: Serialize + DeserializeOwned + JsonSchema;
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "kebab-case")]
pub enum DoorWork {
    ReadSource(ReadSourceJob),
    Post(PostJob),
    Edit(EditJob),
    Retract(RetractJob),
    ConversationOpen(ConversationOpenJob),
    ConversationArchive(ConversationArchiveJob),
}

macro_rules! door_jobs {
    ($($job:ident => $variant:ident, $answer:ty;)*) => {
        $(
            impl DoorJobType for $job {
                const KIND: DoorJobKind = DoorJobKind::$variant;
                type Answer = $answer;
            }

            impl From<$job> for DoorWork {
                fn from(job: $job) -> DoorWork {
                    DoorWork::$variant(job)
                }
            }
        )*

        impl DoorWork {
            #[must_use]
            pub fn kind(&self) -> DoorJobKind {
                match self {
                    $(DoorWork::$variant(_) => DoorJobKind::$variant,)*
                }
            }

            pub fn fields(&self) -> Result<Map<String, Value>, String> {
                let written = match self {
                    $(DoorWork::$variant(job) => serde_json::to_value(job),)*
                };
                match written {
                    Ok(Value::Object(fields)) => Ok(fields),
                    Ok(other) => Err(format!("a {} job's fields are not an object: {other}", self.kind().name())),
                    Err(cause) => Err(format!("a {} job's fields do not serialize: {cause}", self.kind().name())),
                }
            }

            pub fn read(kind: DoorJobKind, fields: Map<String, Value>) -> Result<DoorWork, String> {
                let fields = Value::Object(fields);
                match kind {
                    $(DoorJobKind::$variant => serde_json::from_value::<$job>(fields).map(DoorWork::$variant),)*
                }
                .map_err(|cause| cause.to_string())
            }
        }
    };
}

door_jobs! {
    ReadSourceJob => ReadSource, SourceAnswer;
    PostJob => Post, PostAnswer;
    EditJob => Edit, DoneAnswer;
    RetractJob => Retract, DoneAnswer;
    ConversationOpenJob => ConversationOpen, ConversationOpenAnswer;
    ConversationArchiveJob => ConversationArchive, ConversationArchiveAnswer;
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
