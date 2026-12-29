use serde::{Deserialize, Serialize};

use crate::contract::FieldType;
use crate::event::WireField;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub enum Setting {
    #[serde(rename = "capacity")]
    Capacity,
    #[serde(rename = "stack")]
    Stack,
}

impl Setting {
    pub const ALL: [Setting; 2] = [Setting::Capacity, Setting::Stack];
    pub const CHOICES: &[&str] = &["capacity", "stack"];

    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Setting::Capacity => "capacity",
            Setting::Stack => "stack",
        }
    }

    #[must_use]
    pub fn file(self) -> &'static str {
        match self {
            Setting::Capacity => "capacity.json",
            Setting::Stack => "stack.json",
        }
    }
}

impl WireField for Setting {
    const FIELD_TYPE: FieldType = FieldType::OneOf(Self::CHOICES);
}
