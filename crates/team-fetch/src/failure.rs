use std::fmt;

use serde::Serialize;
use team_model::error::{Class, Error, Reason};

use crate::link::{Host, Kind};
use crate::text::Line;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Tool {
    pub name: &'static str,
    pub installable: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Failure {
    NotALink,
    PrivateAddress {
        host: Host,
    },
    LoginWall {
        host: Host,
    },
    NothingThere {
        host: Host,
        status: u16,
    },
    UnreadableFile {
        file_type: &'static str,
    },
    KindNotRead(Kind),
    RateLimit {
        host: Host,
    },
    MissingTool {
        kind: Kind,
        tool: Tool,
    },
    SandboxNotStarted {
        line: Option<Line>,
    },
    NoSandboxHere {
        os: &'static str,
    },
    TookTooLong {
        host: Host,
        seconds: u64,
    },
    NoUsableAnswer {
        host: Host,
        tool: &'static str,
        code: i32,
    },
    NothingReadable,
}

impl Failure {
    #[must_use]
    pub fn class(&self) -> Class {
        match self {
            Failure::NotALink
            | Failure::PrivateAddress { .. }
            | Failure::LoginWall { .. }
            | Failure::NothingThere { .. }
            | Failure::UnreadableFile { .. }
            | Failure::KindNotRead(_) => Class::Refused,
            Failure::RateLimit { .. }
            | Failure::MissingTool { .. }
            | Failure::SandboxNotStarted { .. }
            | Failure::NoSandboxHere { .. }
            | Failure::TookTooLong { .. }
            | Failure::NoUsableAnswer { .. }
            | Failure::NothingReadable => Class::Unavailable,
        }
    }

    #[must_use]
    pub fn name(&self) -> &'static str {
        match self {
            Failure::NotALink => "not_a_link",
            Failure::PrivateAddress { .. } => "private_address",
            Failure::LoginWall { .. } => "login_wall",
            Failure::NothingThere { .. } => "nothing_there",
            Failure::UnreadableFile { .. } => "unreadable_file",
            Failure::KindNotRead(_) => "kind_not_read",
            Failure::RateLimit { .. } => "rate_limit",
            Failure::MissingTool { .. } => "missing_tool",
            Failure::SandboxNotStarted { .. } => "sandbox_not_started",
            Failure::NoSandboxHere { .. } => "no_sandbox_here",
            Failure::TookTooLong { .. } => "took_too_long",
            Failure::NoUsableAnswer { .. } => "no_usable_answer",
            Failure::NothingReadable => "nothing_readable",
        }
    }
}

impl fmt::Display for Failure {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Failure::NotALink => {
                formatter.write_str("this is no web link: give one http or https address")
            }
            Failure::PrivateAddress { host } => write!(
                formatter,
                "{host} is an address of this machine or a private network, which the fetcher never reads"
            ),
            Failure::LoginWall { host } => write!(
                formatter,
                "{host} asks for a login to show this, and the fetcher never logs in: paste the text instead"
            ),
            Failure::NothingThere { host, status } => {
                write!(
                    formatter,
                    "{host} has nothing public at this link ({status})"
                )
            }
            Failure::UnreadableFile { file_type } => write!(
                formatter,
                "this link gives a {file_type} file, which the fetcher does not read"
            ),
            Failure::KindNotRead(kind) => {
                write!(formatter, "the fetcher reads no {} yet", kind.noun())
            }
            Failure::RateLimit { host } => write!(
                formatter,
                "{host} limits reads without a login for now: try again later"
            ),
            Failure::MissingTool { kind, tool } => {
                write!(
                    formatter,
                    "fetching a {} needs {}, which this machine lacks",
                    kind.noun(),
                    tool.name
                )?;
                if tool.installable {
                    formatter.write_str(": run team fetch --install")?;
                }
                Ok(())
            }
            Failure::SandboxNotStarted { line } => {
                formatter.write_str("the sandbox does not start here, so nothing was fetched")?;
                match line {
                    Some(line) => write!(formatter, ": {line}"),
                    None => Ok(()),
                }
            }
            Failure::NoSandboxHere { os } => {
                write!(formatter, "no sandbox on {os} yet, so nothing was fetched")
            }
            Failure::TookTooLong { host, seconds } => {
                write!(formatter, "{host} took longer than {seconds} seconds")
            }
            Failure::NoUsableAnswer { host, tool, code } => {
                write!(
                    formatter,
                    "{host} gave no usable answer ({tool} exited {code})"
                )
            }
            Failure::NothingReadable => {
                formatter.write_str("nothing readable was found at this link")
            }
        }
    }
}

impl std::error::Error for Failure {}

impl From<Failure> for Error {
    fn from(failure: Failure) -> Self {
        let words = failure.to_string();
        let class = failure.class();
        let reason = match class {
            Class::Refused => Reason::LinkRefused(words),
            Class::Unavailable | Class::Conflict | Class::Bug => Reason::FetchUnavailable(words),
        };
        Error::new(class, reason)
    }
}
