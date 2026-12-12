use std::fmt;

use serde::{Deserialize, Serialize};

use crate::contract::FieldType;
use crate::event::WireField;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Role {
    #[serde(rename = "coordinator")]
    Coordinator,
    #[serde(rename = "assistant")]
    Assistant,
    #[serde(rename = "assistant-read")]
    AssistantRead,
    #[serde(rename = "planner")]
    Planner,
    #[serde(rename = "builder")]
    Builder,
    #[serde(rename = "reviewer")]
    Reviewer,
    #[serde(rename = "ops")]
    Ops,
    #[serde(rename = "topic")]
    Topic,
}

impl Role {
    pub const ALL: &[Role] = &[
        Role::Coordinator,
        Role::Assistant,
        Role::AssistantRead,
        Role::Planner,
        Role::Builder,
        Role::Reviewer,
        Role::Ops,
        Role::Topic,
    ];

    pub const CHOICES: &[&str] = &[
        "coordinator",
        "assistant",
        "assistant-read",
        "planner",
        "builder",
        "reviewer",
        "ops",
        "topic",
    ];

    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            Role::Coordinator => "coordinator",
            Role::Assistant => "assistant",
            Role::AssistantRead => "assistant-read",
            Role::Planner => "planner",
            Role::Builder => "builder",
            Role::Reviewer => "reviewer",
            Role::Ops => "ops",
            Role::Topic => "topic",
        }
    }

    #[must_use]
    pub fn from_word(word: &str) -> Option<Role> {
        Role::ALL.iter().copied().find(|role| role.word() == word)
    }

    #[must_use]
    pub fn is_launched_in_a_task(self) -> bool {
        matches!(
            self,
            Role::Planner | Role::Builder | Role::Reviewer | Role::Ops | Role::Topic
        )
    }

    #[must_use]
    pub fn reads_code(self) -> bool {
        matches!(self, Role::Planner | Role::Builder | Role::Reviewer)
    }
}

impl fmt::Display for Role {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.word())
    }
}

impl WireField for Role {
    const FIELD_TYPE: FieldType = FieldType::OneOf(Role::CHOICES);
}
