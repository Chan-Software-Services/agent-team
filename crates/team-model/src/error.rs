use std::fmt;
use std::path::PathBuf;
use std::time::Duration;

use crate::authority::{Principal, Verb};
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
    InvalidExternalId {
        adapter: Adapter,
        id: String,
    },
    NotADoor(Adapter),
    NewerSchema {
        line: usize,
        version: u64,
    },
    UnreadableLine {
        line: usize,
        problem: String,
    },
    HomeUnset,
    TeamHomeUnnamed,
    TeamHomeSettingEmpty,
    TeamHomeNotADirectory(PathBuf),
    MachineUnnamed,
    InvalidMachineName(String),
    LockWaitExpired {
        path: PathBuf,
        wait: Duration,
    },
    PathUnavailable {
        action: FileAction,
        path: PathBuf,
        cause: String,
    },
    LineHoldsNewline(PathBuf),
    OutsideFakeRoot {
        path: PathBuf,
        root: PathBuf,
    },
    UnknownTimeZone(String),
    InvalidScheduleTime(String),
    EmptySchedule,
    EffectDoneAlready(String),
    EffectNoClaimStanding(String),
    NotAJsonObject(String),
    NotOneJsonObject(String),
    EventRefused(Vec<String>),
    LifecycleRefused(Vec<String>),
    LedgerLockHeld(Option<Duration>),
    CallerGone,
    LedgerTorn(u64),
    LedgerUnwritable(PathBuf),
    NoPlatformAdapter(String),
    VerbNotGranted {
        principal: Principal,
        verb: Verb,
    },
    TeamdNotRunning(PathBuf),
    TeamdAlreadyServes {
        home: PathBuf,
        pid: String,
    },
    MachineFenced {
        machine: String,
        since: String,
    },
    PeerNotTeamdUser(String),
    TeamdServesOtherHome {
        socket: PathBuf,
        serves: PathBuf,
        home: PathBuf,
    },
    TeamdUnreachable {
        socket: PathBuf,
        cause: String,
    },
    TeamdAnswerUnreadable {
        socket: PathBuf,
        problem: String,
    },
    Remote {
        id: String,
        message: String,
    },
    SocketPathTooLong {
        path: PathBuf,
        limit: usize,
    },
    SocketServed(PathBuf),
    PeerUnreadable(String),
    NoSuchRoute {
        method: String,
        path: String,
    },
    RequestUnreadable(String),
    RuntimeFailed(String),
    SpawnFailed {
        program: PathBuf,
        cause: String,
    },
    SignalFailed {
        group: u32,
        signal: String,
        cause: String,
    },
    WaitFailed {
        pid: u32,
        cause: String,
    },
    InvalidServiceName(String),
    ServiceNotInstalled(String),
    ServiceCommandFailed {
        command: String,
        cause: String,
    },
    UnitPathUnwritable(PathBuf),
    PlistUnwritable(String),
    InvalidVariableName(String),
    PromptAfterManyValuedOption,
    LaunchDirectoryMissing(PathBuf),
    NoSuchSession(String),
    NoSuchReport {
        task: String,
        id: String,
    },
    ReportUnreadable {
        path: PathBuf,
        problem: String,
    },
    ReportFromNoLaunch(Option<u32>),
    ReportIdUnsafe(String),
    ReportIdTaken {
        task: String,
        id: String,
    },
    NoLiveProcess(String),
    SendFailed {
        socket: PathBuf,
        cause: String,
    },
    SessionListNotJson {
        from: String,
        cause: String,
    },
    SessionListNotArray(String),
    NoStartedAt(String),
    NotAPrUrl(String),
    NoPr(String),
    CommandTimedOut {
        command: String,
        limit: Duration,
    },
    CommandFailed {
        command: String,
        cause: String,
    },
    UnreadableAnswer {
        command: String,
        cause: String,
    },
    InvalidWorkerLogin(PathBuf),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum FileAction {
    Lock,
    Append,
    Read,
    Replace,
    CreateDirectory,
    Listen,
    Remove,
}

impl fmt::Display for FileAction {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(match self {
            FileAction::Lock => "lock",
            FileAction::Append => "append to",
            FileAction::Read => "read",
            FileAction::Replace => "replace",
            FileAction::CreateDirectory => "create the directory",
            FileAction::Listen => "listen on",
            FileAction::Remove => "remove",
        })
    }
}

const TEAM_HOME_FIX: &str = "name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home";
const MACHINE_FIX: &str = "write one with: echo <name> > ~/.config/agent-team/machine";

struct Wait(Duration);

impl fmt::Display for Wait {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.0.subsec_nanos() == 0 {
            write!(formatter, "{}s", self.0.as_secs())
        } else {
            write!(formatter, "{}ms", self.0.as_millis())
        }
    }
}

impl Reason {
    #[must_use]
    pub fn id(&self) -> &str {
        match self {
            Reason::InvalidTaskId(..) => "invalid_task_id",
            Reason::InvalidTicketNumber(..) => "invalid_ticket_number",
            Reason::InvalidAskId(..) => "invalid_ask_id",
            Reason::InvalidParkId(..) => "invalid_park_id",
            Reason::InvalidHandoffId(..) => "invalid_handoff_id",
            Reason::InvalidTs(..) => "invalid_ts",
            Reason::UnknownAdapter(..) => "unknown_adapter",
            Reason::InvalidExternalId { .. } => "invalid_external_id",
            Reason::NotADoor(..) => "not_a_door",
            Reason::NewerSchema { .. } => "newer_schema",
            Reason::UnreadableLine { .. } => "unreadable_line",
            Reason::HomeUnset => "home_unset",
            Reason::TeamHomeUnnamed => "team_home_unnamed",
            Reason::TeamHomeSettingEmpty => "team_home_setting_empty",
            Reason::TeamHomeNotADirectory(..) => "team_home_not_a_directory",
            Reason::MachineUnnamed => "machine_unnamed",
            Reason::InvalidMachineName(..) => "invalid_machine_name",
            Reason::LockWaitExpired { .. } => "lock_wait_expired",
            Reason::PathUnavailable { .. } => "path_unavailable",
            Reason::LineHoldsNewline(..) => "line_holds_newline",
            Reason::OutsideFakeRoot { .. } => "outside_fake_root",
            Reason::UnknownTimeZone(..) => "unknown_time_zone",
            Reason::InvalidScheduleTime(..) => "invalid_schedule_time",
            Reason::EmptySchedule => "empty_schedule",
            Reason::EffectDoneAlready(..) => "effect_done_already",
            Reason::EffectNoClaimStanding(..) => "effect_no_claim_standing",
            Reason::NotAJsonObject(..) => "not_a_json_object",
            Reason::NotOneJsonObject(..) => "not_one_json_object",
            Reason::EventRefused(..) => "event_refused",
            Reason::LifecycleRefused(..) => "lifecycle_refused",
            Reason::LedgerLockHeld(..) => "ledger_lock_held",
            Reason::CallerGone => "caller_gone",
            Reason::LedgerTorn(..) => "ledger_torn",
            Reason::LedgerUnwritable(..) => "ledger_unwritable",
            Reason::NoPlatformAdapter(..) => "no_platform_adapter",
            Reason::VerbNotGranted { .. } => "verb_not_granted",
            Reason::TeamdNotRunning(..) => "teamd_not_running",
            Reason::TeamdAlreadyServes { .. } => "teamd_already_serves",
            Reason::MachineFenced { .. } => "machine_fenced",
            Reason::PeerNotTeamdUser(..) => "peer_not_teamd_user",
            Reason::TeamdServesOtherHome { .. } => "teamd_serves_other_home",
            Reason::TeamdUnreachable { .. } => "teamd_unreachable",
            Reason::TeamdAnswerUnreadable { .. } => "teamd_answer_unreadable",
            Reason::Remote { id, .. } => id,
            Reason::SocketPathTooLong { .. } => "socket_path_too_long",
            Reason::SocketServed(..) => "socket_served",
            Reason::PeerUnreadable(..) => "peer_unreadable",
            Reason::NoSuchRoute { .. } => "no_such_route",
            Reason::RequestUnreadable(..) => "request_unreadable",
            Reason::RuntimeFailed(..) => "runtime_failed",
            Reason::SpawnFailed { .. } => "spawn_failed",
            Reason::SignalFailed { .. } => "signal_failed",
            Reason::WaitFailed { .. } => "wait_failed",
            Reason::InvalidServiceName(..) => "invalid_service_name",
            Reason::ServiceNotInstalled(..) => "service_not_installed",
            Reason::ServiceCommandFailed { .. } => "service_command_failed",
            Reason::UnitPathUnwritable(..) => "unit_path_unwritable",
            Reason::PlistUnwritable(..) => "plist_unwritable",
            Reason::InvalidVariableName(..) => "invalid_variable_name",
            Reason::PromptAfterManyValuedOption => "prompt_after_many_valued_option",
            Reason::LaunchDirectoryMissing(..) => "launch_directory_missing",
            Reason::NoSuchSession(..) => "no_such_session",
            Reason::NoSuchReport { .. } => "no_such_report",
            Reason::ReportUnreadable { .. } => "report_unreadable",
            Reason::ReportFromNoLaunch(..) => "report_from_no_launch",
            Reason::ReportIdUnsafe(..) => "report_id_unsafe",
            Reason::ReportIdTaken { .. } => "report_id_taken",
            Reason::NoLiveProcess(..) => "no_live_process",
            Reason::SendFailed { .. } => "send_failed",
            Reason::SessionListNotJson { .. } => "session_list_not_json",
            Reason::SessionListNotArray(..) => "session_list_not_array",
            Reason::NoStartedAt(..) => "no_started_at",
            Reason::NotAPrUrl(..) => "not_a_pr_url",
            Reason::NoPr(..) => "no_pr",
            Reason::CommandTimedOut { .. } => "command_timed_out",
            Reason::CommandFailed { .. } => "command_failed",
            Reason::UnreadableAnswer { .. } => "unreadable_answer",
            Reason::InvalidWorkerLogin(..) => "invalid_worker_login",
        }
    }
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
            Reason::HomeUnset => formatter.write_str(
                "HOME names no directory, so the team's paths have no home to start from",
            ),
            Reason::TeamHomeUnnamed => write!(
                formatter,
                "neither TEAM_HOME nor ~/.config/agent-team/home names the team home; {TEAM_HOME_FIX}"
            ),
            Reason::TeamHomeSettingEmpty => write!(
                formatter,
                "the setting ~/.config/agent-team/home names no team home; {TEAM_HOME_FIX}"
            ),
            Reason::TeamHomeNotADirectory(path) => write!(
                formatter,
                "the team home {}, named by ~/.config/agent-team/home, is not a directory; {TEAM_HOME_FIX}",
                path.display()
            ),
            Reason::MachineUnnamed => {
                write!(formatter, "this machine has no team name; {MACHINE_FIX}")
            }
            Reason::InvalidMachineName(name) => write!(
                formatter,
                "~/.config/agent-team/machine names '{name}', not a lower-case kebab-case name like home-pc; {MACHINE_FIX}"
            ),
            Reason::LockWaitExpired { path, wait } => write!(
                formatter,
                "could not take the lock on {} within {}",
                path.display(),
                Wait(*wait)
            ),
            Reason::PathUnavailable {
                action,
                path,
                cause,
            } => write!(formatter, "could not {action} {}: {cause}", path.display()),
            Reason::LineHoldsNewline(path) => write!(
                formatter,
                "a line appended to {} must hold no newline",
                path.display()
            ),
            Reason::OutsideFakeRoot { path, root } => write!(
                formatter,
                "the fake platform refuses {}, which is outside its root {}",
                path.display(),
                root.display()
            ),
            Reason::UnknownTimeZone(name) => write!(
                formatter,
                "'{name}' is not an IANA time zone like Europe/London"
            ),
            Reason::InvalidScheduleTime(text) => {
                write!(formatter, "'{text}' is not a time of day like 09:30")
            }
            Reason::EmptySchedule => {
                formatter.write_str("a schedule needs at least one time of day")
            }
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
            Reason::NotAJsonObject(input) => {
                write!(formatter, "not a JSON object for the ledger: {input}")
            }
            Reason::NotOneJsonObject(input) => {
                write!(formatter, "not one JSON object for the ledger: {input}")
            }
            Reason::EventRefused(problems) => {
                write!(
                    formatter,
                    "refusing a ledger event: {}",
                    problems.join("; ")
                )
            }
            Reason::LifecycleRefused(problems) => write!(
                formatter,
                "refusing a ledger event: lifecycle: {}",
                problems.join("; ")
            ),
            Reason::LedgerLockHeld(Some(wait)) => write!(
                formatter,
                "could not take the ledger's lock within {}",
                Wait(*wait)
            ),
            Reason::LedgerLockHeld(None) => formatter.write_str("could not take the ledger's lock"),
            Reason::CallerGone => formatter.write_str(
                "the caller hung up before the ledger's lock was taken, so nothing was appended",
            ),
            Reason::LedgerTorn(byte) => write!(
                formatter,
                "the ledger's last line is torn at byte {byte}: append nothing until it is mended by hand"
            ),
            Reason::LedgerUnwritable(lock) => write!(
                formatter,
                "could not append the event to the ledger under its lock, {}",
                lock.display()
            ),
            Reason::NoPlatformAdapter(os) => {
                write!(formatter, "no platform adapter for {os}")
            }
            Reason::VerbNotGranted { principal, verb } => {
                write!(formatter, "{principal} may not call {verb}")
            }
            Reason::TeamdNotRunning(home) => write!(
                formatter,
                "teamd is not running for {}: teamd service start, or team-timers enable to install it",
                home.display()
            ),
            Reason::TeamdAlreadyServes { home, pid } => write!(
                formatter,
                "another teamd serves {} (pid {pid})",
                home.display()
            ),
            Reason::MachineFenced { machine, since } => write!(
                formatter,
                "{machine} is fenced since {since}: teamd appends nothing until a take clears the fence"
            ),
            Reason::PeerNotTeamdUser(user) => {
                write!(formatter, "the teamd API answers only {user}")
            }
            Reason::TeamdServesOtherHome {
                socket,
                serves,
                home,
            } => write!(
                formatter,
                "the teamd at {} serves {}, not {}",
                socket.display(),
                serves.display(),
                home.display()
            ),
            Reason::TeamdUnreachable { socket, cause } => {
                write!(
                    formatter,
                    "could not reach the teamd at {}: {cause}",
                    socket.display()
                )
            }
            Reason::TeamdAnswerUnreadable { socket, problem } => write!(
                formatter,
                "the teamd at {} answered what this client cannot read: {problem}",
                socket.display()
            ),
            Reason::Remote { message, .. } => formatter.write_str(message),
            Reason::SocketPathTooLong { path, limit } => write!(
                formatter,
                "the socket path {} is longer than a Unix socket takes ({limit} bytes)",
                path.display()
            ),
            Reason::SocketServed(path) => write!(
                formatter,
                "a process already answers on the socket {}",
                path.display()
            ),
            Reason::PeerUnreadable(cause) => write!(
                formatter,
                "could not read the socket peer's credentials: {cause}"
            ),
            Reason::NoSuchRoute { method, path } => {
                write!(formatter, "the teamd API has no {method} {path}")
            }
            Reason::RequestUnreadable(problem) => {
                write!(
                    formatter,
                    "the teamd API could not read the request: {problem}"
                )
            }
            Reason::RuntimeFailed(cause) => write!(formatter, "teamd's runtime failed: {cause}"),
            Reason::SpawnFailed { program, cause } => {
                write!(formatter, "could not start {}: {cause}", program.display())
            }
            Reason::SignalFailed {
                group,
                signal,
                cause,
            } => write!(
                formatter,
                "could not send SIG{signal} to process group {group}: {cause}"
            ),
            Reason::WaitFailed { pid, cause } => {
                write!(formatter, "could not wait for process {pid}: {cause}")
            }
            Reason::InvalidServiceName(name) => write!(
                formatter,
                "'{name}' is not a service name, which is letters, digits, '-', '_' and '.', not starting with '.'"
            ),
            Reason::ServiceNotInstalled(name) => {
                write!(formatter, "no service named {name} is installed")
            }
            Reason::ServiceCommandFailed { command, cause } => {
                write!(formatter, "{command} failed: {cause}")
            }
            Reason::UnitPathUnwritable(path) => write!(
                formatter,
                "the path {} cannot go in a unit file, which takes an absolute UTF-8 path with no control character and no trailing space or backslash",
                path.display()
            ),
            Reason::PlistUnwritable(text) => write!(
                formatter,
                "{text:?} cannot go in a launchd plist, which takes UTF-8 text with no control character but a tab or a newline, and an absolute path for the program and the working directory"
            ),
            Reason::InvalidVariableName(name) => write!(
                formatter,
                "'{name}' is not an environment variable name, which is letters, digits and '_', not starting with a digit"
            ),
            Reason::PromptAfterManyValuedOption => write!(
                formatter,
                "--mcp-config and --tools may not come right before the prompt"
            ),
            Reason::LaunchDirectoryMissing(directory) => write!(
                formatter,
                "cannot launch a session in {}: it is not a directory",
                directory.display()
            ),
            Reason::NoSuchSession(id) => {
                write!(formatter, "no session {id} is in the session list")
            }
            Reason::ReportUnreadable { path, problem } => {
                write!(formatter, "{} does not read: {problem}", path.display())
            }
            Reason::NoSuchReport { task, id } => {
                write!(
                    formatter,
                    "no report {id} is logged in {task}: teamd logs a report before its notice names it, and a refused report logs nothing"
                )
            }
            Reason::ReportFromNoLaunch(pid) => {
                let pid = pid.map_or_else(|| "unknown".to_owned(), |pid| pid.to_string());
                write!(
                    formatter,
                    "the report's sender (pid {pid}) runs in no launch's process tree, so teamd takes no report from it"
                )
            }
            Reason::ReportIdUnsafe(id) => write!(
                formatter,
                "{id:?} is no report id, which is the report's UTC second as YYYYMMDDTHHMMSSZ, '-' and six lowercase hex digits"
            ),
            Reason::ReportIdTaken { task, id } => write!(
                formatter,
                "{task}'s report {id} is another report, so this one is not taken under its id"
            ),
            Reason::NoLiveProcess(name) => {
                write!(formatter, "{name} has no live process to send to")
            }
            Reason::SendFailed { socket, cause } => write!(
                formatter,
                "cannot send to the session's socket {}: {cause}",
                socket.display()
            ),
            Reason::SessionListNotJson { from, cause } => {
                write!(formatter, "the session list {from} is not JSON: {cause}")
            }
            Reason::SessionListNotArray(from) => {
                write!(formatter, "the session list {from} is not a JSON array")
            }
            Reason::NoStartedAt(session) => write!(
                formatter,
                "session {session} has no startedAt in epoch milliseconds in the session list, which tells its running tool calls from an earlier process's"
            ),
            Reason::NotAPrUrl(url) => write!(
                formatter,
                "'{url}' is not a PR's URL, which looks like https://github.com/<owner>/<name>/pull/<number>"
            ),
            Reason::NoPr(url) => write!(formatter, "no PR {url} on GitHub"),
            Reason::CommandTimedOut { command, limit } => {
                write!(formatter, "{command} did not end within {}", Wait(*limit))
            }
            Reason::CommandFailed { command, cause } => {
                write!(formatter, "{command} failed: {cause}")
            }
            Reason::UnreadableAnswer { command, cause } => {
                write!(formatter, "{command} answered what cannot be read: {cause}")
            }
            Reason::InvalidWorkerLogin(path) => write!(
                formatter,
                "{} is not one login=<a GitHub login> line",
                path.display()
            ),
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
    fn each_file_action_says_its_verb() {
        let words: Vec<String> = [
            FileAction::Lock,
            FileAction::Read,
            FileAction::Replace,
            FileAction::CreateDirectory,
            FileAction::Listen,
            FileAction::Remove,
        ]
        .iter()
        .map(ToString::to_string)
        .collect();
        assert_eq!(
            words,
            [
                "lock",
                "read",
                "replace",
                "create the directory",
                "listen on",
                "remove"
            ]
        );
    }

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
                Reason::HomeUnset,
                "HOME names no directory, so the team's paths have no home to start from",
            ),
            (
                Reason::TeamHomeUnnamed,
                "neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home",
            ),
            (
                Reason::TeamHomeSettingEmpty,
                "the setting ~/.config/agent-team/home names no team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home",
            ),
            (
                Reason::TeamHomeNotADirectory(PathBuf::from("/home/x/records")),
                "the team home /home/x/records, named by ~/.config/agent-team/home, is not a directory; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home",
            ),
            (
                Reason::MachineUnnamed,
                "this machine has no team name; write one with: echo <name> > ~/.config/agent-team/machine",
            ),
            (
                Reason::InvalidMachineName("Home PC".to_owned()),
                "~/.config/agent-team/machine names 'Home PC', not a lower-case kebab-case name like home-pc; write one with: echo <name> > ~/.config/agent-team/machine",
            ),
            (
                Reason::LockWaitExpired {
                    path: PathBuf::from("/r/ledger.jsonl.lock"),
                    wait: Duration::from_secs(1),
                },
                "could not take the lock on /r/ledger.jsonl.lock within 1s",
            ),
            (
                Reason::LockWaitExpired {
                    path: PathBuf::from("/r/x.lock"),
                    wait: Duration::from_millis(250),
                },
                "could not take the lock on /r/x.lock within 250ms",
            ),
            (
                Reason::PathUnavailable {
                    action: FileAction::Append,
                    path: PathBuf::from("/r/ledger.jsonl"),
                    cause: "Permission denied (os error 13)".to_owned(),
                },
                "could not append to /r/ledger.jsonl: Permission denied (os error 13)",
            ),
            (
                Reason::LineHoldsNewline(PathBuf::from("/r/ledger.jsonl")),
                "a line appended to /r/ledger.jsonl must hold no newline",
            ),
            (
                Reason::OutsideFakeRoot {
                    path: PathBuf::from("/etc/passwd"),
                    root: PathBuf::from("/tmp/fake"),
                },
                "the fake platform refuses /etc/passwd, which is outside its root /tmp/fake",
            ),
            (
                Reason::UnknownTimeZone("Mars/Olympus".to_owned()),
                "'Mars/Olympus' is not an IANA time zone like Europe/London",
            ),
            (
                Reason::InvalidScheduleTime("9:30".to_owned()),
                "'9:30' is not a time of day like 09:30",
            ),
            (
                Reason::EmptySchedule,
                "a schedule needs at least one time of day",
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
            (
                Reason::NotAJsonObject("[1]".to_owned()),
                "not a JSON object for the ledger: [1]",
            ),
            (
                Reason::NotOneJsonObject("{} {}".to_owned()),
                "not one JSON object for the ledger: {} {}",
            ),
            (
                Reason::EventRefused(vec![
                    "missing ts".to_owned(),
                    "queued needs task".to_owned(),
                ]),
                "refusing a ledger event: missing ts; queued needs task",
            ),
            (
                Reason::LifecycleRefused(vec!["a".to_owned(), "b".to_owned()]),
                "refusing a ledger event: lifecycle: a; b",
            ),
            (
                Reason::LedgerLockHeld(Some(Duration::from_secs(1))),
                "could not take the ledger's lock within 1s",
            ),
            (
                Reason::LedgerLockHeld(None),
                "could not take the ledger's lock",
            ),
            (
                Reason::CallerGone,
                "the caller hung up before the ledger's lock was taken, so nothing was appended",
            ),
            (
                Reason::LedgerTorn(812),
                "the ledger's last line is torn at byte 812: append nothing until it is mended by hand",
            ),
            (
                Reason::LedgerUnwritable(PathBuf::from("/r/ledger.jsonl.lock")),
                "could not append the event to the ledger under its lock, /r/ledger.jsonl.lock",
            ),
            (
                Reason::NoPlatformAdapter("windows".to_owned()),
                "no platform adapter for windows",
            ),
            (
                Reason::VerbNotGranted {
                    principal: Principal::Door,
                    verb: Verb::Append,
                },
                "a door may not call append",
            ),
            (
                Reason::TeamdNotRunning(PathBuf::from("/h/records")),
                "teamd is not running for /h/records: teamd service start, or team-timers enable to install it",
            ),
            (
                Reason::TeamdAlreadyServes {
                    home: PathBuf::from("/h/records"),
                    pid: "4242".to_owned(),
                },
                "another teamd serves /h/records (pid 4242)",
            ),
            (
                Reason::MachineFenced {
                    machine: "laptop".to_owned(),
                    since: "2026-12-01T00:00:00Z".to_owned(),
                },
                "laptop is fenced since 2026-12-01T00:00:00Z: teamd appends nothing until a take clears the fence",
            ),
            (
                Reason::PeerNotTeamdUser("daniel".to_owned()),
                "the teamd API answers only daniel",
            ),
            (
                Reason::TeamdServesOtherHome {
                    socket: PathBuf::from("/run/agent-team/teamd-0123456789ab.sock"),
                    serves: PathBuf::from("/h/other"),
                    home: PathBuf::from("/h/records"),
                },
                "the teamd at /run/agent-team/teamd-0123456789ab.sock serves /h/other, not /h/records",
            ),
            (
                Reason::TeamdUnreachable {
                    socket: PathBuf::from("/r/teamd.sock"),
                    cause: "permission denied".to_owned(),
                },
                "could not reach the teamd at /r/teamd.sock: permission denied",
            ),
            (
                Reason::TeamdAnswerUnreadable {
                    socket: PathBuf::from("/r/teamd.sock"),
                    problem: "not JSON".to_owned(),
                },
                "the teamd at /r/teamd.sock answered what this client cannot read: not JSON",
            ),
            (
                Reason::Remote {
                    id: "a_newer_teamds_reason".to_owned(),
                    message: "words a newer teamd says".to_owned(),
                },
                "words a newer teamd says",
            ),
            (
                Reason::SocketPathTooLong {
                    path: PathBuf::from("/run/user/1000/agent-team/teamd.sock"),
                    limit: 103,
                },
                "the socket path /run/user/1000/agent-team/teamd.sock is longer than a Unix socket takes (103 bytes)",
            ),
            (
                Reason::SocketServed(PathBuf::from("/run/user/1000/agent-team/teamd.sock")),
                "a process already answers on the socket /run/user/1000/agent-team/teamd.sock",
            ),
            (
                Reason::PeerUnreadable("Bad file descriptor (os error 9)".to_owned()),
                "could not read the socket peer's credentials: Bad file descriptor (os error 9)",
            ),
            (
                Reason::NoSuchRoute {
                    method: "DELETE".to_owned(),
                    path: "/v1/ledger".to_owned(),
                },
                "the teamd API has no DELETE /v1/ledger",
            ),
            (
                Reason::RequestUnreadable("missing field `writer`".to_owned()),
                "the teamd API could not read the request: missing field `writer`",
            ),
            (
                Reason::RuntimeFailed("task panicked".to_owned()),
                "teamd's runtime failed: task panicked",
            ),
            (
                Reason::SpawnFailed {
                    program: PathBuf::from("/usr/bin/claude"),
                    cause: "No such file or directory (os error 2)".to_owned(),
                },
                "could not start /usr/bin/claude: No such file or directory (os error 2)",
            ),
            (
                Reason::SignalFailed {
                    group: 4242,
                    signal: "TERM".to_owned(),
                    cause: "Operation not permitted (os error 1)".to_owned(),
                },
                "could not send SIGTERM to process group 4242: Operation not permitted (os error 1)",
            ),
            (
                Reason::WaitFailed {
                    pid: 4242,
                    cause: "No child processes (os error 10)".to_owned(),
                },
                "could not wait for process 4242: No child processes (os error 10)",
            ),
            (
                Reason::InvalidServiceName("../x".to_owned()),
                "'../x' is not a service name, which is letters, digits, '-', '_' and '.', not starting with '.'",
            ),
            (
                Reason::ServiceNotInstalled("agent-team".to_owned()),
                "no service named agent-team is installed",
            ),
            (
                Reason::ServiceCommandFailed {
                    command: "systemctl --user start agent-team".to_owned(),
                    cause: "Failed to connect to bus: No medium found".to_owned(),
                },
                "systemctl --user start agent-team failed: Failed to connect to bus: No medium found",
            ),
            (
                Reason::UnitPathUnwritable(PathBuf::from("opt/teamd")),
                "the path opt/teamd cannot go in a unit file, which takes an absolute UTF-8 path with no control character and no trailing space or backslash",
            ),
            (
                Reason::PlistUnwritable("a\rb".to_owned()),
                "\"a\\rb\" cannot go in a launchd plist, which takes UTF-8 text with no control character but a tab or a newline, and an absolute path for the program and the working directory",
            ),
            (
                Reason::InvalidVariableName("TEAM-HOME".to_owned()),
                "'TEAM-HOME' is not an environment variable name, which is letters, digits and '_', not starting with a digit",
            ),
            (
                Reason::PromptAfterManyValuedOption,
                "--mcp-config and --tools may not come right before the prompt",
            ),
            (
                Reason::LaunchDirectoryMissing(PathBuf::from("/srv/gone")),
                "cannot launch a session in /srv/gone: it is not a directory",
            ),
            (
                Reason::NoSuchSession("4d5e6f70".to_owned()),
                "no session 4d5e6f70 is in the session list",
            ),
            (
                Reason::NoSuchReport {
                    task: "T7".to_owned(),
                    id: "20261202T213300Z-0a1b2c".to_owned(),
                },
                "no report 20261202T213300Z-0a1b2c is logged in T7: teamd logs a report before its notice names it, and a refused report logs nothing",
            ),
            (
                Reason::ReportUnreadable {
                    path: PathBuf::from("/h/.scratch/reports/T7/r.json"),
                    problem: "expected value at line 1 column 1".to_owned(),
                },
                "/h/.scratch/reports/T7/r.json does not read: expected value at line 1 column 1",
            ),
            (
                Reason::ReportFromNoLaunch(Some(4242)),
                "the report's sender (pid 4242) runs in no launch's process tree, so teamd takes no report from it",
            ),
            (
                Reason::ReportFromNoLaunch(None),
                "the report's sender (pid unknown) runs in no launch's process tree, so teamd takes no report from it",
            ),
            (
                Reason::ReportIdUnsafe("../x".to_owned()),
                "\"../x\" is no report id, which is the report's UTC second as YYYYMMDDTHHMMSSZ, '-' and six lowercase hex digits",
            ),
            (
                Reason::ReportIdTaken {
                    task: "T7".to_owned(),
                    id: "20261202T213300Z-0a1b2c".to_owned(),
                },
                "T7's report 20261202T213300Z-0a1b2c is another report, so this one is not taken under its id",
            ),
            (
                Reason::NoLiveProcess("T7-builder".to_owned()),
                "T7-builder has no live process to send to",
            ),
            (
                Reason::SendFailed {
                    socket: PathBuf::from("/run/user/1000/cc-socks/41.sock"),
                    cause: "Connection refused (os error 111)".to_owned(),
                },
                "cannot send to the session's socket /run/user/1000/cc-socks/41.sock: Connection refused (os error 111)",
            ),
            (
                Reason::SessionListNotJson {
                    from: "on stdin".to_owned(),
                    cause: "EOF while parsing a value at line 1 column 0".to_owned(),
                },
                "the session list on stdin is not JSON: EOF while parsing a value at line 1 column 0",
            ),
            (
                Reason::SessionListNotArray("on stdin".to_owned()),
                "the session list on stdin is not a JSON array",
            ),
            (
                Reason::NoStartedAt("77777777".to_owned()),
                "session 77777777 has no startedAt in epoch milliseconds in the session list, which tells its running tool calls from an earlier process's",
            ),
            (
                Reason::NotAPrUrl("https://github.com/o/r/issues/1".to_owned()),
                "'https://github.com/o/r/issues/1' is not a PR's URL, which looks like https://github.com/<owner>/<name>/pull/<number>",
            ),
            (
                Reason::NoPr("https://github.com/o/r/pull/1".to_owned()),
                "no PR https://github.com/o/r/pull/1 on GitHub",
            ),
            (
                Reason::CommandTimedOut {
                    command: "gh api rate_limit".to_owned(),
                    limit: Duration::from_secs(20),
                },
                "gh api rate_limit did not end within 20s",
            ),
            (
                Reason::CommandFailed {
                    command: "gh api user".to_owned(),
                    cause: "gh: Server Error (HTTP 502)".to_owned(),
                },
                "gh api user failed: gh: Server Error (HTTP 502)",
            ),
            (
                Reason::UnreadableAnswer {
                    command: "gh api user".to_owned(),
                    cause: "missing field `login`".to_owned(),
                },
                "gh api user answered what cannot be read: missing field `login`",
            ),
            (
                Reason::InvalidWorkerLogin(PathBuf::from("/code/bin/lib/worker-login")),
                "/code/bin/lib/worker-login is not one login=<a GitHub login> line",
            ),
        ];
        let mut ids = std::collections::BTreeMap::new();
        for (reason, words) in &cases {
            assert_eq!(reason.to_string(), *words);
            let id = reason.id();
            assert!(
                !id.is_empty()
                    && id
                        .bytes()
                        .all(|byte| byte.is_ascii_lowercase() || byte == b'_'),
                "{id} is not a snake_case reason id"
            );
            let variant = std::mem::discriminant(reason);
            assert_eq!(
                *ids.entry(id.to_owned()).or_insert(variant),
                variant,
                "two reasons share the id {id}"
            );
        }
    }
}
