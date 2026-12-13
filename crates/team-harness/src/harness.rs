use std::path::PathBuf;
use std::time::Duration;

use team_model::error::{Error, PlatformReason};

use crate::listing::{Activity, SessionListing};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Permissions {
    Auto,
    Bypass,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LaunchSpec {
    pub name: Option<String>,
    pub model: Option<String>,
    pub effort: Option<String>,
    pub compact_at: Option<u64>,
    pub settings: Option<String>,
    pub user_settings_only: bool,
    pub mcp_config: Option<String>,
    pub mcp_only: bool,
    pub toolkit_dirs: Vec<PathBuf>,
    pub system_prompt_file: Option<PathBuf>,
    pub permissions: Option<Permissions>,
    pub channel: Option<String>,
    pub restricted: bool,
    pub tools: Option<String>,
    pub directory: Option<PathBuf>,
    pub prompt: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Launched {
    pub id: Option<String>,
    pub promptless: bool,
    pub untrusted: bool,
}

impl Launched {
    #[must_use]
    pub fn read(output: &str) -> Self {
        Self {
            id: session_id(output),
            promptless: output.contains("send a prompt to start"),
            untrusted: output.contains("Workspace not trusted"),
        }
    }
}

#[must_use]
pub fn session_id(output: &str) -> Option<String> {
    let bytes = output.as_bytes();
    let word = |index: usize| {
        bytes
            .get(index)
            .is_some_and(|byte| byte.is_ascii_alphanumeric() || *byte == b'_')
    };
    let hex = |byte: &u8| byte.is_ascii_digit() || (b'a'..=b'f').contains(byte);
    (0..bytes.len()).find_map(|start| {
        let end = start + 8;
        let run = bytes.get(start..end)?;
        let bounded = (start == 0 || !word(start - 1)) && !word(end);
        (bounded && run.iter().all(hex)).then(|| String::from_utf8_lossy(run).into_owned())
    })
}

#[allow(
    clippy::struct_excessive_bools,
    reason = "each field is one yes-or-no answer of the capabilities report"
)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct HarnessCapabilities {
    pub permission_answered_from_outside: bool,
    pub compaction_can_be_held: bool,
    pub pre_tool_hook_covers_every_tool: bool,
    pub session_is_its_own_process: bool,
    pub text_to_idle_session: bool,
    pub toolkit_lazy_load: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToolCall {
    pub tool: String,
    pub command: Option<String>,
    pub subagent: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SessionCalls {
    pub calls: Vec<ToolCall>,
    pub end_context: Option<u64>,
}

#[must_use]
pub fn transcript_timed_out(session: &str, limit: Duration) -> Error {
    Error::from(PlatformReason::CommandTimedOut {
        command: format!("the read of session {session}'s transcript"),
        limit,
    })
}

pub trait Harness {
    fn launch(&self, spec: &LaunchSpec, limit: Duration) -> Result<Launched, Error>;
    fn list(&self, all: bool, limit: Duration) -> Result<Vec<SessionListing>, Error>;
    fn stop(&self, id: &str, limit: Duration) -> Result<(), Error>;
    fn remove(&self, id: &str, limit: Duration) -> Result<(), Error>;
    fn logs(&self, id: &str, limit: Duration) -> Result<String, Error>;
    fn send(&self, id: &str, text: &str, limit: Duration) -> Result<(), Error>;
    fn read_transcript(
        &self,
        session: &SessionListing,
        parse_after: Duration,
        limit: Duration,
    ) -> Result<Option<Activity>, Error>;
    fn tool_calls(&self, harness_id: &str, limit: Duration) -> Result<Option<SessionCalls>, Error>;
    fn capabilities(&self) -> HarnessCapabilities;
}

#[cfg(test)]
mod tests {
    use super::{Launched, session_id};

    #[test]
    fn the_session_id_is_the_first_standalone_eight_lowercase_hex_digits() {
        let cases = [
            (
                "Started background session 4d5e6f70 (assistant). Attach with: claude attach 4d5e6f70",
                Some("4d5e6f70"),
            ),
            (
                "banner\nsession a1b2c3d4 started; also 0f0f0f0f",
                Some("a1b2c3d4"),
            ),
            ("4d5e6f70", Some("4d5e6f70")),
            ("id:(deadbeef)", Some("deadbeef")),
            (
                "x4d5e6f70 4d5e6f701 4d5e6f7 _abcdef01 abcdef01_ 4D5E6F70 then 01234567",
                Some("01234567"),
            ),
            ("Workspace not trusted: abcdef012 x1234abcd", None),
            ("", None),
            ("é4d5e6f70é", Some("4d5e6f70")),
        ];
        for (output, id) in cases {
            assert_eq!(session_id(output).as_deref(), id, "{output:?}");
        }
    }

    #[test]
    fn a_launch_output_reads_its_two_refusals() {
        let untrusted = Launched::read("Error: Workspace not trusted. Run claude in it first.");
        assert!(untrusted.untrusted && !untrusted.promptless && untrusted.id.is_none());
        let promptless =
            Launched::read("Started background session 4d5e6f70; send a prompt to start it");
        assert_eq!(
            promptless,
            Launched {
                id: Some("4d5e6f70".to_owned()),
                promptless: true,
                untrusted: false
            }
        );
        assert_eq!(Launched::read("ok"), Launched::default());
    }
}
