use std::path::PathBuf;

use super::LastLook;
use super::write_last_look;

reasons! {
    TeamdReason {
        TeamdNotRunning(PathBuf) as (home) => "teamd_not_running", Unavailable, |formatter| {
            write!(
                formatter,
                "teamd is not running for {}: teamd service start, or team-timers enable to install it",
                home.display()
            )
        };
        TeamdAlreadyServes { home: PathBuf, pid: String }
            as { home, pid }
            => "teamd_already_serves", Unavailable, |formatter| {
            write!(
                formatter,
                "another teamd serves {} (pid {pid})",
                home.display()
            )
        };
        PeerNotTeamdUser(String) as (user) => "peer_not_teamd_user", Refused, |formatter| {
            write!(formatter, "the teamd API answers only {user}")
        };
        TeamdServesOtherHome { socket: PathBuf, serves: PathBuf, home: PathBuf }
            as { socket, serves, home }
            => "teamd_serves_other_home", Unavailable, |formatter| {
            write!(
                formatter,
                "the teamd at {} serves {}, not {}",
                socket.display(),
                serves.display(),
                home.display()
            )
        };
        TeamdUnreachable { socket: PathBuf, cause: String }
            as { socket, cause }
            => "teamd_unreachable", Unavailable, |formatter| {
            write!(
                formatter,
                "could not reach the teamd at {}: {cause}",
                socket.display()
            )
        };
        SendUnanswered { what: String, seconds: u64, cause: String }
            as { what, seconds, cause }
            => "send_unanswered", Refused, |formatter| {
            write!(
                formatter,
                "teamd has not answered the {what} in {seconds}s: {cause}; it may have gone, so look there before you run the command again"
            )
        };
        TeamdAnswerUnreadable { socket: PathBuf, problem: String }
            as { socket, problem }
            => "teamd_answer_unreadable", Bug, |formatter| {
            write!(
                formatter,
                "the teamd at {} answered what this client cannot read: {problem}",
                socket.display()
            )
        };
        NoSuchRoute { method: String, path: String }
            as { method, path }
            => "no_such_route", Refused, |formatter| {
            write!(formatter, "the teamd API has no {method} {path}")
        };
        RequestUnreadable(String) as (problem) => "request_unreadable", Refused, |formatter| {
            write!(
                formatter,
                "the teamd API could not read the request: {problem}"
            )
        };
        RuntimeFailed(String) as (cause) => "runtime_failed", Bug, |formatter| {
            write!(formatter, "teamd's runtime failed: {cause}")
        };
        TeamdEndedAtStart { log: PathBuf, socket: LastLook }
            as { log, socket }
            => "teamd_ended_at_start", Unavailable, |formatter| {
            write!(
                formatter,
                "teamd ended before it served its socket; its log is in {}",
                log.display()
            )?;
            write_last_look(formatter, socket)
        };
        TeamdServesLate { seconds: u64, log: PathBuf, socket: LastLook }
            as { seconds, log, socket }
            => "teamd_serves_late", Unavailable, |formatter| {
            write!(
                formatter,
                "teamd did not serve its socket within {seconds} s; its log is in {}",
                log.display()
            )?;
            write_last_look(formatter, socket)
        };
        ServiceBinaryMissing { binary: String, checkout: PathBuf }
            as { binary, checkout }
            => "service_binary_missing", Refused, |formatter| {
            write!(
                formatter,
                "target/release/{binary} is not built; run cargo build --release --locked --bin {binary} in {}",
                checkout.display()
            )
        };
        ServiceRoleRefused(String) as (role) => "service_role_refused", Refused, |formatter| {
            let article = if role.starts_with(['a', 'e', 'i', 'o', 'u']) { "an" } else { "a" };
            write!(
                formatter,
                "{article} {role} session starts no service of the team's: that is the coordinator's; send it your message"
            )
        };
        ServiceNeedsInstall(String) as (program) => "service_needs_install", Refused, |formatter| {
            write!(formatter, "{program} is not installed, and an install is Daniel's to allow")
        };
        UptimeUnread(String) as (why) => "uptime_unread", Refused, |formatter| {
            write!(formatter, "the production checks cannot be read: {why}")
        };
        WriterIsTeamd => "writer_is_teamd", Refused, |formatter| {
            formatter.write_str("teamd writes its own lines: no caller appends as teamd")
        };
        AppendKeyReserved(String) as (key) => "append_key_reserved", Refused, |formatter| {
            write!(
                formatter,
                "append key {key} is a report's id, which only that report's own path appends under"
            )
        };
        RequestNotSerialized { socket: PathBuf, cause: String }
            as { socket, cause }
            => "request_not_serialized", Bug, |formatter| {
            write!(
                formatter,
                "could not reach the teamd at {}: the request did not serialize: {cause}",
                socket.display()
            )
        };
        AnswerNotSerialized(String) as (cause) => "answer_not_serialized", Bug, |formatter| {
            write!(formatter, "an answer did not serialize: {cause}")
        };
        OutputUnwritable(String) as (cause) => "output_unwritable", Bug, |formatter| {
            write!(formatter, "could not write the command's output: {cause}")
        };
        WriterAnswerUnexpected(String) as (what) => "writer_answer_unexpected", Bug, |formatter| {
            formatter.write_str(what)
        };
        RuntimeNotBuilt(String) as (cause) => "runtime_not_built", Bug, |formatter| {
            write!(formatter, "teamd's runtime did not start: {cause}")
        };
        SignalHandlerFailed(String) as (cause) => "signal_handler_failed", Bug, |formatter| {
            write!(formatter, "teamd could not listen for signals: {cause}")
        };
        NotStaged { path: PathBuf, cause: String }
            as { path, cause }
            => "not_staged", Unavailable, |formatter| {
            write!(
                formatter,
                "cannot stage a file at {}: {cause}",
                path.display()
            )
        };
    }
}
