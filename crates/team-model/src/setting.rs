use serde::{Deserialize, Serialize};

use crate::contract::FieldType;
use crate::event::WireField;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub enum MachineSetting {
    #[serde(rename = "capacity")]
    Capacity,
    #[serde(rename = "stack")]
    Stack,
}

impl MachineSetting {
    pub const ALL: [MachineSetting; 2] = [MachineSetting::Capacity, MachineSetting::Stack];
    pub const CHOICES: &[&str] = &["capacity", "stack"];

    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            MachineSetting::Capacity => "capacity",
            MachineSetting::Stack => "stack",
        }
    }

    #[must_use]
    pub fn file(self) -> &'static str {
        match self {
            MachineSetting::Capacity => "capacity.json",
            MachineSetting::Stack => "stack.json",
        }
    }
}

impl WireField for MachineSetting {
    const FIELD_TYPE: FieldType = FieldType::OneOf(Self::CHOICES);
}
