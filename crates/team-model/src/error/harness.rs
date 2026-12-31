use std::path::PathBuf;
use std::time::Duration;

use super::Limit;

reasons! {
    HarnessReason {
        PromptAfterManyValuedOption => "prompt_after_many_valued_option", Refused, |formatter| {
            write!(
                formatter,
                "--mcp-config and --tools may not come right before the prompt"
            )
        };
        LaunchDirectoryMissing(PathBuf)
            as (directory)
            => "launch_directory_missing", Refused, |formatter| {
            write!(
                formatter,
                "cannot launch a session in {}: it is not a directory",
                directory.display()
            )
        };
        NoSuchSession(String) as (id) => "no_such_session", Refused, |formatter| {
            write!(formatter, "no session {id} is in the session list")
        };
        NoLiveProcess(String) as (name) => "no_live_process", Unavailable, |formatter| {
            write!(formatter, "{name} has no live process to send to")
        };
        SendFailed { socket: PathBuf, cause: String }
            as { socket, cause }
            => "send_failed", Unavailable, |formatter| {
            write!(
                formatter,
                "cannot send to the session's socket {}: {cause}",
                socket.display()
            )
        };
        SessionListNotJson { from: String, cause: String }
            as { from, cause }
            => "session_list_not_json", Unavailable, |formatter| {
            write!(formatter, "the session list {from} is not JSON: {cause}")
        };
        SessionListNotArray(String) as (from) => "session_list_not_array", Unavailable, |formatter| {
            write!(formatter, "the session list {from} is not a JSON array")
        };
        NoStartedAt(String) as (session) => "no_started_at", Refused, |formatter| {
            write!(
                formatter,
                "session {session} has no startedAt in epoch milliseconds in the session list, which tells its running tool calls from an earlier process's"
            )
        };
        UnknownLaunchRole(String) as (text) => "unknown_launch_role", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a launch's role: planner, builder, reviewer, ops or topic"
            )
        };
        PathNotAbsolute { option: String, path: PathBuf }
            as { option, path }
            => "path_not_absolute", Refused, |formatter| {
            write!(
                formatter,
                "{option} names {}, which is not an absolute path",
                path.display()
            )
        };
        SessionListFromStdinNotJson(String)
            as (cause)
            => "session_list_from_stdin_not_json", Refused, |formatter| {
            write!(formatter, "the session list on stdin is not JSON: {cause}")
        };
        SessionListFromStdinNotArray => "session_list_from_stdin_not_array", Refused, |formatter| {
            formatter.write_str("the session list on stdin is not a JSON array")
        };
        LaunchFromStdinUnreadable(String)
            as (cause)
            => "launch_from_stdin_unreadable", Refused, |formatter| {
            write!(formatter, "the launch on stdin cannot be read: {cause}")
        };
        LaunchWithoutSessionId(String)
            as (said)
            => "launch_without_session_id", Unavailable, |formatter| {
            write!(formatter, "could not read the session id from: {said}")
        };
        LaunchUnanswered { name: Option<String>, limit: Duration }
            as { name, limit }
            => "launch_unanswered", Unavailable, |formatter| {
            write!(
                formatter,
                "the launch gave no answer in {}; look for {} in the session list before launching again",
                Limit(*limit),
                name.as_deref().unwrap_or("it")
            )
        };
    }
}
