use std::fmt;

use serde::Serialize;
use team_model::error::{DoorReason, Error};

use crate::link::{Host, Kind};
use crate::text::Line;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Tool {
    pub name: &'static str,
    pub installable: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChromeWas {
    Missing,
    NoReel,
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
    LocalError {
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
    ShareNotResolved {
        host: Host,
        chrome: ChromeWas,
    },
    NothingReadable,
    NoVideo(Kind),
    NoSuchVideo {
        videos: usize,
        asked: usize,
    },
    PastTheEnd,
    NoFrame,
    NoChanges,
}

impl Failure {
    #[must_use]
    pub fn reason(&self) -> DoorReason {
        let words = self.to_string();
        match self {
            Failure::NotALink
            | Failure::PrivateAddress { .. }
            | Failure::LoginWall { .. }
            | Failure::NothingThere { .. }
            | Failure::UnreadableFile { .. }
            | Failure::KindNotRead(_)
            | Failure::NoVideo(_)
            | Failure::NoSuchVideo { .. }
            | Failure::PastTheEnd => DoorReason::LinkRefused(words),
            Failure::RateLimit { .. }
            | Failure::MissingTool { .. }
            | Failure::SandboxNotStarted { .. }
            | Failure::LocalError { .. }
            | Failure::NoSandboxHere { .. }
            | Failure::TookTooLong { .. }
            | Failure::NoUsableAnswer { .. }
            | Failure::ShareNotResolved { .. }
            | Failure::NothingReadable
            | Failure::NoFrame
            | Failure::NoChanges => DoorReason::FetchUnavailable(words),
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
            Failure::LocalError { .. } => "local_error",
            Failure::NoSandboxHere { .. } => "no_sandbox_here",
            Failure::TookTooLong { .. } => "took_too_long",
            Failure::NoUsableAnswer { .. } | Failure::ShareNotResolved { .. } => "no_usable_answer",
            Failure::NothingReadable => "nothing_readable",
            Failure::NoVideo(_) => "no_video",
            Failure::NoSuchVideo { .. } => "no_such_video",
            Failure::PastTheEnd => "past_the_end",
            Failure::NoFrame => "no_frame",
            Failure::NoChanges => "no_changes",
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
                because(formatter, line.as_ref())
            }
            Failure::LocalError { line } => {
                formatter.write_str(
                    "the fetcher's own work failed on this machine, so the fetch ended",
                )?;
                because(formatter, line.as_ref())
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
            Failure::ShareNotResolved { host, chrome } => {
                write!(formatter, "{host} gave no usable answer (curl exited 0)")?;
                formatter.write_str(match chrome {
                    ChromeWas::Missing => {
                        ", and Chrome is not installed here, so the share link could not be resolved"
                    }
                    ChromeWas::NoReel => ", and Chrome gave no reel address for it",
                })
            }
            Failure::NothingReadable => {
                formatter.write_str("nothing readable was found at this link")
            }
            Failure::NoVideo(kind) => write!(
                formatter,
                "frames come from a reel or a YouTube video, and this link is a {}",
                kind.noun()
            ),
            Failure::NoSuchVideo { videos: 0, .. } => {
                formatter.write_str("this link has no video to look at")
            }
            Failure::NoSuchVideo { videos: 1, asked } => write!(
                formatter,
                "this link has one video, so there is no video {asked}"
            ),
            Failure::NoSuchVideo { videos, asked } => write!(
                formatter,
                "this link has {videos} videos, so there is no video {asked}"
            ),
            Failure::PastTheEnd => {
                formatter.write_str("the video ends before every time asked for")
            }
            Failure::NoFrame => formatter.write_str("no frame could be read from this video"),
            Failure::NoChanges => {
                formatter.write_str("the changes of this video's picture could not be read")
            }
        }
    }
}

fn because(formatter: &mut fmt::Formatter<'_>, line: Option<&Line>) -> fmt::Result {
    match line {
        Some(line) => write!(formatter, ": {line}"),
        None => Ok(()),
    }
}

impl std::error::Error for Failure {}

impl From<Failure> for Error {
    fn from(failure: Failure) -> Self {
        Error::from(failure.reason())
    }
}
