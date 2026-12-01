use std::fmt;

use crate::ids::Adapter;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Class {
    Refused,
    Conflict,
    Unavailable,
    Bug,
}

impl Class {
    pub const ALL: &[Class] = &[
        Class::Refused,
        Class::Conflict,
        Class::Unavailable,
        Class::Bug,
    ];

    #[must_use]
    pub fn exit_code(self) -> u8 {
        match self {
            Class::Refused => 1,
            Class::Conflict | Class::Unavailable => 75,
            Class::Bug => 70,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reason {
    InvalidTaskId(String),
    InvalidTicketNumber(String),
    InvalidAskId(String),
    InvalidParkId(String),
    InvalidHandoffId(String),
    InvalidTs(String),
    UnknownAdapter(String),
    InvalidExternalId { adapter: Adapter, id: String },
    NotADoor(Adapter),
    NewerSchema { line: usize, version: u64 },
    UnreadableLine { line: usize, problem: String },
    EffectDoneAlready(String),
    EffectNoClaimStanding(String),
}

impl fmt::Display for Reason {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Reason::InvalidTaskId(text) => {
                write!(
                    formatter,
                    "'{text}' is not a task id, which looks like T<n>"
                )
            }
            Reason::InvalidTicketNumber(text) => write!(
                formatter,
                "'{text}' is not a ticket number, which is two digits"
            ),
            Reason::InvalidAskId(_) => formatter.write_str("an ask's id must not be empty"),
            Reason::InvalidParkId(text) => write!(
                formatter,
                "'{text}' is not a park id, which looks like <kind>-<n>, kind held, blocked, waiting, paused or asked"
            ),
            Reason::InvalidHandoffId(text) => {
                write!(
                    formatter,
                    "'{text}' is not a hand-off id, which looks like H<n>"
                )
            }
            Reason::InvalidTs(text) => write!(
                formatter,
                "'{text}' is not a UTC time like 2026-10-22T01:00:00Z"
            ),
            Reason::UnknownAdapter(text) => write!(
                formatter,
                "'{text}' is not an adapter: door-discord, harness-claude-code or vcs-github"
            ),
            Reason::InvalidExternalId { adapter, id } => match adapter {
                Adapter::DoorDiscord => write!(
                    formatter,
                    "'{id}' is not a {adapter} id, which is a string of digits"
                ),
                Adapter::HarnessClaudeCode | Adapter::VcsGithub => {
                    write!(formatter, "a {adapter} id must not be empty")
                }
            },
            Reason::NotADoor(adapter) => write!(
                formatter,
                "a door's reference needs a door's adapter, not {adapter}"
            ),
            Reason::NewerSchema { line, version } => write!(
                formatter,
                "line {line} is schema version {version}, newer than this team-model's {}: build the current teamd",
                crate::upcast::CURRENT_VERSION
            ),
            Reason::UnreadableLine { line, problem } => {
                write!(
                    formatter,
                    "line {line} does not read as an event: {problem}"
                )
            }
            Reason::EffectDoneAlready(key) => write!(formatter, "effect {key} is done already"),
            Reason::EffectNoClaimStanding(key) => {
                write!(formatter, "effect {key} has no claim standing")
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error {
    pub class: Class,
    pub reason: Reason,
}

impl Error {
    #[must_use]
    pub fn new(class: Class, reason: Reason) -> Self {
        Self { class, reason }
    }

    #[must_use]
    pub fn refused(reason: Reason) -> Self {
        Self::new(Class::Refused, reason)
    }

    #[must_use]
    pub fn conflict(reason: Reason) -> Self {
        Self::new(Class::Conflict, reason)
    }

    #[must_use]
    pub fn unavailable(reason: Reason) -> Self {
        Self::new(Class::Unavailable, reason)
    }

    #[must_use]
    pub fn bug(reason: Reason) -> Self {
        Self::new(Class::Bug, reason)
    }

    #[must_use]
    pub fn exit_code(&self) -> u8 {
        self.class.exit_code()
    }
}

impl fmt::Display for Error {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.reason.fmt(formatter)
    }
}

impl std::error::Error for Error {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_class_exits_with_its_code() {
        let codes: Vec<(Class, u8)> = Class::ALL
            .iter()
            .map(|class| (*class, class.exit_code()))
            .collect();
        assert_eq!(
            codes,
            vec![
                (Class::Refused, 1),
                (Class::Conflict, 75),
                (Class::Unavailable, 75),
                (Class::Bug, 70),
            ]
        );
    }

    #[test]
    fn each_constructor_gives_its_class() {
        let reason = Reason::InvalidTaskId("T0".to_owned());
        assert_eq!(Error::refused(reason.clone()).class, Class::Refused);
        assert_eq!(Error::conflict(reason.clone()).class, Class::Conflict);
        assert_eq!(Error::unavailable(reason.clone()).class, Class::Unavailable);
        assert_eq!(Error::bug(reason.clone()).exit_code(), 70);
        assert_eq!(Error::new(Class::Refused, reason).exit_code(), 1);
    }

    #[test]
    fn an_error_says_its_reason_alone() {
        let error = Error::conflict(Reason::InvalidTaskId("T0".to_owned()));
        assert_eq!(
            error.to_string(),
            "'T0' is not a task id, which looks like T<n>"
        );
        assert_eq!(error.to_string(), error.reason.to_string());
    }

    #[test]
    fn each_reason_says_its_words() {
        let cases = [
            (
                Reason::InvalidTicketNumber("1".to_owned()),
                "'1' is not a ticket number, which is two digits",
            ),
            (
                Reason::InvalidAskId(String::new()),
                "an ask's id must not be empty",
            ),
            (
                Reason::InvalidParkId("x".to_owned()),
                "'x' is not a park id, which looks like <kind>-<n>, kind held, blocked, waiting, paused or asked",
            ),
            (
                Reason::InvalidHandoffId("H0".to_owned()),
                "'H0' is not a hand-off id, which looks like H<n>",
            ),
            (
                Reason::InvalidTs("now".to_owned()),
                "'now' is not a UTC time like 2026-10-22T01:00:00Z",
            ),
            (
                Reason::UnknownAdapter("door-slack".to_owned()),
                "'door-slack' is not an adapter: door-discord, harness-claude-code or vcs-github",
            ),
            (
                Reason::InvalidExternalId {
                    adapter: Adapter::DoorDiscord,
                    id: "12a".to_owned(),
                },
                "'12a' is not a door-discord id, which is a string of digits",
            ),
            (
                Reason::InvalidExternalId {
                    adapter: Adapter::VcsGithub,
                    id: String::new(),
                },
                "a vcs-github id must not be empty",
            ),
            (
                Reason::NotADoor(Adapter::HarnessClaudeCode),
                "a door's reference needs a door's adapter, not harness-claude-code",
            ),
            (
                Reason::NewerSchema {
                    line: 3,
                    version: 2,
                },
                "line 3 is schema version 2, newer than this team-model's 1: build the current teamd",
            ),
            (
                Reason::UnreadableLine {
                    line: 4,
                    problem: "missing ts".to_owned(),
                },
                "line 4 does not read as an event: missing ts",
            ),
            (
                Reason::EffectDoneAlready("merge T1 pr-1".to_owned()),
                "effect merge T1 pr-1 is done already",
            ),
            (
                Reason::EffectNoClaimStanding("merge T1 pr-1".to_owned()),
                "effect merge T1 pr-1 has no claim standing",
            ),
        ];
        for (reason, words) in cases {
            assert_eq!(reason.to_string(), words);
        }
    }
}
