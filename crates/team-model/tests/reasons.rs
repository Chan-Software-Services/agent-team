use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;
use std::time::Duration;

use team_model::authority::{Principal, Verb};
use team_model::error::{
    Class, ClockReason, ConfigReason, DoorReason, EffectReason, Error, FileAction, GuardReason,
    HarnessReason, IdReason, ItemReason, LastLook, LeaseReason, LedgerReason, MachineReason,
    PlatformReason, Reason, ReportReason, TABLES, TeamdReason, VcsReason, WordReason,
};
use team_model::ids::{Adapter, BodyHash, DoorKind};
use team_model::lease::{Anchor, NotHolding};
use team_model::upcast::CURRENT_VERSION;

fn cases() -> Vec<(Reason, &'static str, Class, &'static str)> {
    vec![
        (
            Reason::from(IdReason::InvalidTicketNumber("1".to_owned())),
            "invalid_ticket_number",
            Class::Refused,
            "'1' is not a ticket number, which is two digits",
        ),
        (
            Reason::from(IdReason::InvalidAskId("q 1".to_owned())),
            "invalid_ask_id",
            Class::Refused,
            "'q 1' is not an ask's id, which is a letter or digit, then letters, digits, dots, dashes and underscores, or the lone - some old lines carry",
        ),
        (
            Reason::from(IdReason::InvalidParkId("x".to_owned())),
            "invalid_park_id",
            Class::Refused,
            "'x' is not a park id, which looks like <kind>-<n>, kind held, blocked, waiting, paused or asked",
        ),
        (
            Reason::from(IdReason::InvalidHandoffId("H0".to_owned())),
            "invalid_handoff_id",
            Class::Refused,
            "'H0' is not a hand-off id, which looks like H<n>",
        ),
        (
            Reason::from(IdReason::InvalidTs("now".to_owned())),
            "invalid_ts",
            Class::Refused,
            "'now' is not a UTC time like 2026-10-22T01:00:00Z",
        ),
        (
            Reason::from(IdReason::UnknownAdapter("door-slack".to_owned())),
            "unknown_adapter",
            Class::Refused,
            "'door-slack' is not an adapter: door-discord, harness-claude-code or vcs-github",
        ),
        (
            Reason::from(IdReason::InvalidExternalId {
                    adapter: Adapter::DoorDiscord,
                    id: "12a".to_owned(),
                }),
            "invalid_external_id",
            Class::Refused,
            "'12a' is not a door-discord id, which is a string of digits",
        ),
        (
            Reason::from(IdReason::InvalidExternalId {
                    adapter: Adapter::VcsGithub,
                    id: String::new(),
                }),
            "invalid_external_id",
            Class::Refused,
            "a vcs-github id must not be empty",
        ),
        (
            Reason::from(IdReason::NotADoor(Adapter::HarnessClaudeCode)),
            "not_a_door",
            Class::Refused,
            "a door's reference needs a door's adapter, not harness-claude-code",
        ),
        (
            Reason::from(PlatformReason::HomeUnset),
            "home_unset",
            Class::Refused,
            "HOME names no directory, so the team's paths have no home to start from",
        ),
        (
            Reason::from(PlatformReason::RuntimeDirUnnamed),
            "runtime_dir_unnamed",
            Class::Refused,
            "TEAM_RUNTIME_DIR names no absolute directory, so the door cannot find teamd; run teamd service ensure, which writes it into the door's unit",
        ),
        (
            Reason::from(PlatformReason::TeamHomeUnnamed),
            "team_home_unnamed",
            Class::Refused,
            "neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home",
        ),
        (
            Reason::from(PlatformReason::TeamHomeSettingEmpty),
            "team_home_setting_empty",
            Class::Refused,
            "the setting ~/.config/agent-team/home names no team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home",
        ),
        (
            Reason::from(PlatformReason::TeamHomeNotADirectory(PathBuf::from("/home/x/records"))),
            "team_home_not_a_directory",
            Class::Refused,
            "the team home /home/x/records, named by ~/.config/agent-team/home, is not a directory; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home",
        ),
        (
            Reason::from(PlatformReason::TeamHomeVariableNotADirectory(PathBuf::from("/srv/records"))),
            "team_home_variable_not_a_directory",
            Class::Refused,
            "the team home /srv/records is not a directory",
        ),
        (
            Reason::from(PlatformReason::MachineUnnamed),
            "machine_unnamed",
            Class::Refused,
            "this machine has no team name; write one with: echo <name> > ~/.config/agent-team/machine",
        ),
        (
            Reason::from(IdReason::InvalidMachineName("Home PC".to_owned())),
            "invalid_machine_name",
            Class::Refused,
            "~/.config/agent-team/machine names 'Home PC', not a lower-case kebab-case name like home-pc; write one with: echo <name> > ~/.config/agent-team/machine",
        ),
        (
            Reason::from(PlatformReason::LockWaitExpired {
                    path: PathBuf::from("/r/ledger.jsonl.lock"),
                    wait: Duration::from_secs(1),
                }),
            "lock_wait_expired",
            Class::Conflict,
            "could not take the lock on /r/ledger.jsonl.lock within 1s",
        ),
        (
            Reason::from(PlatformReason::LockWaitExpired {
                    path: PathBuf::from("/r/x.lock"),
                    wait: Duration::from_millis(250),
                }),
            "lock_wait_expired",
            Class::Conflict,
            "could not take the lock on /r/x.lock within 250ms",
        ),
        (
            Reason::from(PlatformReason::PathUnavailable {
                    action: FileAction::Append,
                    path: PathBuf::from("/r/ledger.jsonl"),
                    cause: "Permission denied (os error 13)".to_owned(),
                }),
            "path_unavailable",
            Class::Unavailable,
            "could not append to /r/ledger.jsonl: Permission denied (os error 13)",
        ),
        (
            Reason::from(PlatformReason::LineHoldsNewline(PathBuf::from("/r/ledger.jsonl"))),
            "line_holds_newline",
            Class::Bug,
            "a line appended to /r/ledger.jsonl must hold no newline",
        ),
        (
            Reason::from(PlatformReason::OutsideFakeRoot {
                    path: PathBuf::from("/etc/passwd"),
                    root: PathBuf::from("/tmp/fake"),
                }),
            "outside_fake_root",
            Class::Refused,
            "the fake platform refuses /etc/passwd, which is outside its root /tmp/fake",
        ),
        (
            Reason::from(ClockReason::UnknownTimeZone("Mars/Olympus".to_owned())),
            "unknown_time_zone",
            Class::Refused,
            "'Mars/Olympus' is not an IANA time zone like Europe/London",
        ),
        (
            Reason::from(ClockReason::InvalidScheduleTime("9:30".to_owned())),
            "invalid_schedule_time",
            Class::Refused,
            "'9:30' is not a time of day like 09:30",
        ),
        (
            Reason::from(ClockReason::EmptySchedule),
            "empty_schedule",
            Class::Refused,
            "a schedule needs at least one time of day",
        ),
        (
            Reason::from(LedgerReason::NewerSchema {
                    line: 3,
                    version: 999,
                }),
            "newer_schema",
            Class::Unavailable,
            format!(
                "line 3 is schema version 999, newer than this team-model's {CURRENT_VERSION}: \
                 build the current teamd"
            )
            .leak(),
        ),
        (
            Reason::from(LedgerReason::UnreadableLine {
                    line: 4,
                    problem: "missing ts".to_owned(),
                }),
            "unreadable_line",
            Class::Bug,
            "line 4 does not read as an event: missing ts",
        ),
        (
            Reason::from(EffectReason::EffectDoneAlready("merge T1 pr-1".to_owned())),
            "effect_done_already",
            Class::Refused,
            "effect merge T1 pr-1 is done already",
        ),
        (
            Reason::from(EffectReason::EffectNoClaimStanding("merge T1 pr-1".to_owned())),
            "effect_no_claim_standing",
            Class::Refused,
            "effect merge T1 pr-1 has no claim standing",
        ),
        (
            Reason::from(MachineReason::NoTableRow {
                machine: "word",
                from: "voided",
                input: "log",
            }),
            "no_table_row",
            Class::Bug,
            "the word table has no row for log from voided",
        ),
        (
            Reason::from(LedgerReason::NotAJsonObject("[1]".to_owned())),
            "not_a_json_object",
            Class::Refused,
            "not a JSON object for the ledger: [1]",
        ),
        (
            Reason::from(LedgerReason::NotOneJsonObject("{} {}".to_owned())),
            "not_one_json_object",
            Class::Refused,
            "not one JSON object for the ledger: {} {}",
        ),
        (
            Reason::from(LedgerReason::EventRefused(vec![
                    "missing ts".to_owned(),
                    "queued needs task".to_owned(),
                ])),
            "event_refused",
            Class::Refused,
            "refusing a ledger event: missing ts; queued needs task",
        ),
        (
            Reason::from(LedgerReason::LifecycleRefused(vec!["a".to_owned(), "b".to_owned()])),
            "lifecycle_refused",
            Class::Refused,
            "refusing a ledger event: lifecycle: a; b",
        ),
        (
            Reason::from(LedgerReason::LedgerLockHeld(Some(Duration::from_secs(1)))),
            "ledger_lock_held",
            Class::Conflict,
            "could not take the ledger's lock within 1s",
        ),
        (
            Reason::from(LedgerReason::LedgerLockHeld(None)),
            "ledger_lock_held",
            Class::Conflict,
            "could not take the ledger's lock",
        ),
        (
            Reason::from(LedgerReason::CallerGone),
            "caller_gone",
            Class::Conflict,
            "the caller hung up before the ledger's lock was taken, so nothing was appended",
        ),
        (
            Reason::from(LedgerReason::LedgerTorn(812)),
            "ledger_torn",
            Class::Bug,
            "the ledger's last line is torn at byte 812: nothing is appended until teamd starts again (teamd service stop, then teamd service start), which cuts the line and keeps its bytes",
        ),
        (
            Reason::from(LedgerReason::LedgerUnwritable {
                    action: FileAction::Append,
                    path: PathBuf::from("/r/ledger.jsonl"),
                    cause: "No space left on device (os error 28)".to_owned(),
                }),
            "ledger_unwritable",
            Class::Unavailable,
            "could not append the event to the ledger under its lock: could not append to /r/ledger.jsonl: No space left on device (os error 28)",
        ),
        (
            Reason::from(PlatformReason::NoPlatformAdapter("windows".to_owned())),
            "no_platform_adapter",
            Class::Unavailable,
            "no platform adapter for windows",
        ),
        (
            Reason::from(GuardReason::VerbNotGranted {
                    principal: Principal::Door {
                        kind: DoorKind::Discord,
                    },
                    verb: Verb::Append,
                }),
            "verb_not_granted",
            Class::Refused,
            "door-discord may not call append",
        ),
        (
            Reason::from(TeamdReason::TeamdNotRunning(PathBuf::from("/h/records"))),
            "teamd_not_running",
            Class::Unavailable,
            "teamd is not running for /h/records: teamd service start, or team-timers enable to install it",
        ),
        (
            Reason::from(TeamdReason::TeamdAlreadyServes {
                    home: PathBuf::from("/h/records"),
                    pid: "4242".to_owned(),
                }),
            "teamd_already_serves",
            Class::Unavailable,
            "another teamd serves /h/records (pid 4242)",
        ),
        (
            Reason::from(LeaseReason::MachineFenced {
                    machine: "laptop".to_owned(),
                    since: "2026-12-01T00:00:00Z".to_owned(),
                }),
            "machine_fenced",
            Class::Refused,
            "laptop is fenced since 2026-12-01T00:00:00Z: teamd appends nothing until a take clears the fence",
        ),
        (
            Reason::from(LeaseReason::AppendWithoutLease {
                    machine: "laptop".to_owned(),
                    why: NotHolding::Elsewhere {
                        holder: "box".to_owned(),
                    },
                }),
            "append_without_lease",
            Class::Refused,
            "laptop does not hold the lease: its lease record names box; teamd appends nothing here until team-resume takes the lease on laptop",
        ),
        (
            Reason::from(LeaseReason::AppendWithoutLease {
                    machine: "laptop".to_owned(),
                    why: NotHolding::Released,
                }),
            "append_without_lease",
            Class::Refused,
            "laptop released the lease: teamd appends nothing here until team-resume, or team lease take, takes it again",
        ),
        (
            Reason::from(LeaseReason::AppendWithoutLease {
                    machine: "laptop".to_owned(),
                    why: NotHolding::Unreadable(PathBuf::from("/s/lease.json")),
                }),
            "append_without_lease",
            Class::Refused,
            "laptop cannot tell whether it holds the lease: /s/lease.json cannot be read, and teamd appends nothing while it cannot; if its text is damaged, team lease take writes it again, and if the file itself cannot be read, make it readable first",
        ),
        (
            Reason::from(LeaseReason::AppendWithoutLease {
                    machine: "this machine".to_owned(),
                    why: NotHolding::Unnamed,
                }),
            "append_without_lease",
            Class::Refused,
            "this machine has a lease record and no team name, so teamd cannot tell whether it holds the lease; write its name with: echo <name> > ~/.config/agent-team/machine",
        ),
        (
            Reason::from(LeaseReason::AppendWithoutLease {
                    machine: "laptop".to_owned(),
                    why: NotHolding::NeverTaken,
                }),
            "append_without_lease",
            Class::Refused,
            "laptop has never taken the lease, and origin holds one: teamd appends nothing here until team-resume takes it",
        ),
        (
            Reason::from(TeamdReason::PeerNotTeamdUser("daniel".to_owned())),
            "peer_not_teamd_user",
            Class::Refused,
            "the teamd API answers only daniel",
        ),
        (
            Reason::from(TeamdReason::TeamdServesOtherHome {
                    socket: PathBuf::from("/run/agent-team/teamd-0123456789ab.sock"),
                    serves: PathBuf::from("/h/other"),
                    home: PathBuf::from("/h/records"),
                }),
            "teamd_serves_other_home",
            Class::Unavailable,
            "the teamd at /run/agent-team/teamd-0123456789ab.sock serves /h/other, not /h/records",
        ),
        (
            Reason::from(TeamdReason::TeamdUnreachable {
                    socket: PathBuf::from("/r/teamd.sock"),
                    cause: "permission denied".to_owned(),
                }),
            "teamd_unreachable",
            Class::Unavailable,
            "could not reach the teamd at /r/teamd.sock: permission denied",
        ),
        (
            Reason::from(TeamdReason::SendUnanswered {
                what: "post".to_owned(),
                seconds: 60,
                cause: "could not reach the teamd at /r/teamd.sock: connection closed before message completed".to_owned(),
            }),
            "send_unanswered",
            Class::Refused,
            "teamd has not answered the post in 60s: could not reach the teamd at /r/teamd.sock: connection closed before message completed; it may have gone, so look there before you run the command again",
        ),
        (
            Reason::from(TeamdReason::TeamdAnswerUnreadable {
                    socket: PathBuf::from("/r/teamd.sock"),
                    problem: "not JSON".to_owned(),
                }),
            "teamd_answer_unreadable",
            Class::Bug,
            "the teamd at /r/teamd.sock answered what this client cannot read: not JSON",
        ),
        (
            Reason::from(PlatformReason::SocketPathTooLong {
                    path: PathBuf::from("/run/user/1000/agent-team/teamd.sock"),
                    limit: 103,
                }),
            "socket_path_too_long",
            Class::Unavailable,
            "the socket path /run/user/1000/agent-team/teamd.sock is longer than a Unix socket takes (103 bytes)",
        ),
        (
            Reason::from(PlatformReason::SocketServed(PathBuf::from("/run/user/1000/agent-team/teamd.sock"))),
            "socket_served",
            Class::Conflict,
            "a process already answers on the socket /run/user/1000/agent-team/teamd.sock",
        ),
        (
            Reason::from(PlatformReason::PeerUnreadable(
                "the sockets process 4242 has bound could not be read: /proc/4242/fd: Permission denied (os error 13)".to_owned(),
            )),
            "peer_unreadable",
            Class::Unavailable,
            "the sockets process 4242 has bound could not be read: /proc/4242/fd: Permission denied (os error 13)",
        ),
        (
            Reason::from(TeamdReason::NoSuchRoute {
                    method: "DELETE".to_owned(),
                    path: "/v1/ledger".to_owned(),
                }),
            "no_such_route",
            Class::Refused,
            "the teamd API has no DELETE /v1/ledger",
        ),
        (
            Reason::from(TeamdReason::RequestUnreadable("missing field `writer`".to_owned())),
            "request_unreadable",
            Class::Refused,
            "the teamd API could not read the request: missing field `writer`",
        ),
        (
            Reason::from(TeamdReason::RuntimeFailed("task panicked".to_owned())),
            "runtime_failed",
            Class::Bug,
            "teamd's runtime failed: task panicked",
        ),
        (
            Reason::from(PlatformReason::SpawnFailed {
                    program: PathBuf::from("claude"),
                    cause: "No such file or directory (os error 2)".to_owned(),
                }),
            "spawn_failed",
            Class::Unavailable,
            "could not start claude: No such file or directory (os error 2)",
        ),
        (
            Reason::from(PlatformReason::SignalFailed {
                    group: 4242,
                    signal: "TERM".to_owned(),
                    cause: "Operation not permitted (os error 1)".to_owned(),
                }),
            "signal_failed",
            Class::Unavailable,
            "could not send SIGTERM to process group 4242: Operation not permitted (os error 1)",
        ),
        (
            Reason::from(PlatformReason::WaitFailed {
                    pid: 4242,
                    cause: "No child processes (os error 10)".to_owned(),
                }),
            "wait_failed",
            Class::Unavailable,
            "could not wait for process 4242: No child processes (os error 10)",
        ),
        (
            Reason::from(PlatformReason::InvalidServiceName("../x".to_owned())),
            "invalid_service_name",
            Class::Refused,
            "'../x' is not a service name, which is letters, digits, '-', '_' and '.', not starting with '.'",
        ),
        (
            Reason::from(PlatformReason::ServiceNotInstalled("agent-team".to_owned())),
            "service_not_installed",
            Class::Refused,
            "no service named agent-team is installed",
        ),
        (
            Reason::from(PlatformReason::ServiceCommandFailed {
                    command: "systemctl --user start agent-team".to_owned(),
                    cause: "Failed to connect to bus: No medium found".to_owned(),
                }),
            "service_command_failed",
            Class::Unavailable,
            "systemctl --user start agent-team failed: Failed to connect to bus: No medium found",
        ),
        (
            Reason::from(PlatformReason::ServiceNotifyFailed {
                    cause: "Connection refused (os error 111)".to_owned(),
                }),
            "service_notify_failed",
            Class::Unavailable,
            "could not notify the service manager: Connection refused (os error 111)",
        ),
        (
            Reason::from(PlatformReason::ServiceStillActive {
                    name: "agent-team-teamd".to_owned(),
                    pid: Some(4242),
                }),
            "service_still_active",
            Class::Unavailable,
            "agent-team-teamd is still active after its stop (pid 4242)",
        ),
        (
            Reason::from(PlatformReason::ServiceStillActive {
                    name: "agent-team-teamd".to_owned(),
                    pid: None,
                }),
            "service_still_active",
            Class::Unavailable,
            "agent-team-teamd is still active after its stop",
        ),
        (
            Reason::from(TeamdReason::TeamdEndedAtStart {
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::NotRunning,
                }),
            "teamd_ended_at_start",
            Class::Unavailable,
            "teamd ended before it served its socket; its log is in /h/state/teamd",
        ),
        (
            Reason::from(TeamdReason::TeamdEndedAtStart {
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::Teamd(17),
                }),
            "teamd_ended_at_start",
            Class::Unavailable,
            "teamd ended before it served its socket; its log is in /h/state/teamd; a teamd the service does not run answers there (pid 17)",
        ),
        (
            Reason::from(TeamdReason::TeamdServesLate {
                    seconds: 90,
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::NotRunning,
                }),
            "teamd_serves_late",
            Class::Unavailable,
            "teamd did not serve its socket within 90 s; its log is in /h/state/teamd",
        ),
        (
            Reason::from(TeamdReason::TeamdServesLate {
                    seconds: 90,
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::Failed("no answer".to_owned()),
                }),
            "teamd_serves_late",
            Class::Unavailable,
            "teamd did not serve its socket within 90 s; its log is in /h/state/teamd; the last look at its socket: no answer",
        ),
        (
            Reason::from(TeamdReason::TeamdServesLate {
                    seconds: 90,
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::Teamd(17),
                }),
            "teamd_serves_late",
            Class::Unavailable,
            "teamd did not serve its socket within 90 s; its log is in /h/state/teamd; a teamd the service does not run answers there (pid 17)",
        ),
        (
            Reason::from(TeamdReason::ServiceBinaryMissing {
                    binary: "door-discord".to_owned(),
                    checkout: PathBuf::from("/home/you/agent-team"),
                }),
            "service_binary_missing",
            Class::Refused,
            "target/release/door-discord is not built; run cargo build --release --locked --bin door-discord in /home/you/agent-team",
        ),
        (
            Reason::from(TeamdReason::ServiceRoleRefused("ops".to_owned())),
            "service_role_refused",
            Class::Refused,
            "an ops session starts no service of the team's: that is the coordinator's; send it your message",
        ),
        (
            Reason::from(TeamdReason::ServiceNeedsInstall("door-discord".to_owned())),
            "service_needs_install",
            Class::Refused,
            "door-discord is not installed, and an install is Daniel's to allow",
        ),
        (
            Reason::from(PlatformReason::UnitPathUnwritable(PathBuf::from("opt/teamd"))),
            "unit_path_unwritable",
            Class::Refused,
            "the path opt/teamd cannot go in a unit file, which takes an absolute UTF-8 path with no control character and no trailing space or backslash",
        ),
        (
            Reason::from(PlatformReason::PlistUnwritable("a\rb".to_owned())),
            "plist_unwritable",
            Class::Refused,
            "\"a\\rb\" cannot go in a launchd plist, which takes UTF-8 text with no control character but a tab or a newline, and an absolute path for the program and the working directory",
        ),
        (
            Reason::from(PlatformReason::InvalidVariableName("TEAM-HOME".to_owned())),
            "invalid_variable_name",
            Class::Refused,
            "'TEAM-HOME' is not an environment variable name, which is letters, digits and '_', not starting with a digit",
        ),
        (
            Reason::from(HarnessReason::PromptAfterManyValuedOption),
            "prompt_after_many_valued_option",
            Class::Refused,
            "--mcp-config and --tools may not come right before the prompt",
        ),
        (
            Reason::from(HarnessReason::LaunchDirectoryMissing(PathBuf::from("/srv/gone"))),
            "launch_directory_missing",
            Class::Refused,
            "cannot launch a session in /srv/gone: it is not a directory",
        ),
        (
            Reason::from(HarnessReason::NoSuchSession("4d5e6f70".to_owned())),
            "no_such_session",
            Class::Refused,
            "no session 4d5e6f70 is in the session list",
        ),
        (
            Reason::from(ReportReason::NoSuchReport {
                    task: "T7".to_owned(),
                    id: "20261202T213300Z-0a1b2c".to_owned(),
                }),
            "no_such_report",
            Class::Refused,
            "no report 20261202T213300Z-0a1b2c is logged in T7: teamd logs a report before its notice names it, and a refused report logs nothing",
        ),
        (
            Reason::from(ReportReason::ReportFromNoLaunch(Some(4242))),
            "report_from_no_launch",
            Class::Refused,
            "the report's sender (pid 4242) runs in no launch's process tree, so teamd takes no report from it",
        ),
        (
            Reason::from(ReportReason::ReportFromNoLaunch(None)),
            "report_from_no_launch",
            Class::Refused,
            "the report's sender (pid unknown) runs in no launch's process tree, so teamd takes no report from it",
        ),
        (
            Reason::from(ReportReason::ReportIdUnsafe("../x".to_owned())),
            "report_id_unsafe",
            Class::Refused,
            "\"../x\" is no report id, which is the report's UTC second as YYYYMMDDTHHMMSSZ, '-' and six lowercase hex digits",
        ),
        (
            Reason::from(ReportReason::ReportIdTaken("20261202T213300Z-0a1b2c".to_owned())),
            "report_id_taken",
            Class::Refused,
            "report id 20261202T213300Z-0a1b2c is another report's in the ledger",
        ),
        (
            Reason::from(HarnessReason::NoLiveProcess("T7-builder".to_owned())),
            "no_live_process",
            Class::Unavailable,
            "T7-builder has no live process to send to",
        ),
        (
            Reason::from(HarnessReason::SendFailed {
                    socket: PathBuf::from("/run/user/1000/cc-socks/41.sock"),
                    cause: "Connection refused (os error 111)".to_owned(),
                }),
            "send_failed",
            Class::Unavailable,
            "cannot send to the session's socket /run/user/1000/cc-socks/41.sock: Connection refused (os error 111)",
        ),
        (
            Reason::from(HarnessReason::SessionListNotJson {
                    from: "on stdin".to_owned(),
                    cause: "EOF while parsing a value at line 1 column 0".to_owned(),
                }),
            "session_list_not_json",
            Class::Unavailable,
            "the session list on stdin is not JSON: EOF while parsing a value at line 1 column 0",
        ),
        (
            Reason::from(HarnessReason::SessionListNotArray("on stdin".to_owned())),
            "session_list_not_array",
            Class::Unavailable,
            "the session list on stdin is not a JSON array",
        ),
        (
            Reason::from(HarnessReason::NoStartedAt("77777777".to_owned())),
            "no_started_at",
            Class::Refused,
            "session 77777777 has no startedAt in epoch milliseconds in the session list, which tells its running tool calls from an earlier process's",
        ),
        (
            Reason::from(VcsReason::NotAPrUrl("https://github.com/o/r/issues/1".to_owned())),
            "not_a_pr_url",
            Class::Refused,
            "'https://github.com/o/r/issues/1' is not a PR's URL, which looks like https://github.com/<owner>/<name>/pull/<number>",
        ),
        (
            Reason::from(VcsReason::NoPr("https://github.com/o/r/pull/1".to_owned())),
            "no_pr",
            Class::Refused,
            "no PR https://github.com/o/r/pull/1 on GitHub",
        ),
        (
            Reason::from(PlatformReason::CommandTimedOut {
                    command: "gh api rate_limit".to_owned(),
                    limit: Duration::from_secs(20),
                }),
            "command_timed_out",
            Class::Unavailable,
            "gh api rate_limit did not end within 20s",
        ),
        (
            Reason::from(VcsReason::CommandFailed {
                    command: "gh api user".to_owned(),
                    cause: "gh: Server Error (HTTP 502)".to_owned(),
                }),
            "command_failed",
            Class::Unavailable,
            "gh api user failed: gh: Server Error (HTTP 502)",
        ),
        (
            Reason::from(VcsReason::UnreadableAnswer {
                    command: "gh api user".to_owned(),
                    cause: "missing field `login`".to_owned(),
                }),
            "unreadable_answer",
            Class::Unavailable,
            "gh api user answered what cannot be read: missing field `login`",
        ),
        (
            Reason::from(VcsReason::InvalidWorkerLogin(PathBuf::from("/code/bin/lib/worker-login"))),
            "invalid_worker_login",
            Class::Refused,
            "/code/bin/lib/worker-login is not one login=<a GitHub login> line",
        ),
        (
            Reason::from(VcsReason::ReviewerAppMalformed(PathBuf::from("/code/bin/lib/review-app"))),
            "reviewer_app_malformed",
            Class::Refused,
            "/code/bin/lib/review-app is not one id=<n> line and one slug=<s> line",
        ),
        (
            Reason::from(VcsReason::ReviewerAppReposMalformed(PathBuf::from("/code/bin/lib/review-app-repos"))),
            "reviewer_app_repos_malformed",
            Class::Refused,
            "/code/bin/lib/review-app-repos is not one <owner>/<name> line per repository",
        ),
        (
            Reason::from(LeaseReason::LeaseMalformed {
                    tip: "0123456789abcdef".to_owned(),
                }),
            "lease_malformed",
            Class::Refused,
            "origin's lease branch at 0123456789ab holds no lease: lease.json is missing or malformed",
        ),
        (
            Reason::from(LeaseReason::LeaseHeld {
                    holder: "mac".to_owned(),
                    epoch: 4,
                    age_minutes: Some(3),
                    unchanged_minutes: 2,
                    accepting: false,
                }),
            "lease_held",
            Class::Conflict,
            "the lease is held by mac (epoch 4), fresh: renewed 3 minutes ago, seen unchanged here for 2 minutes; release it there first (team lease release, or a handoff), or steal it with team lease take --steal in your own terminal",
        ),
        (
            Reason::from(LeaseReason::LeaseHeldStale {
                    holder: "mac".to_owned(),
                    epoch: 4,
                    age_minutes: Some(90),
                    unchanged_minutes: 75,
                    accepting: true,
                }),
            "lease_held_stale",
            Class::Refused,
            "the lease is held by mac (epoch 4), stale: renewed 90 minutes ago, seen unchanged here for 75 minutes; release it there first (team lease release, or a handoff), or steal it with team lease take --steal --accept-ledger in your own terminal",
        ),
        (
            Reason::from(LeaseReason::StealMistyped {
                    typed: "mca".to_owned(),
                    holder: "mac".to_owned(),
                }),
            "steal_mistyped",
            Class::Refused,
            "'mca' is not the holder's name, mac; nothing stolen",
        ),
        (
            Reason::from(LeaseReason::StealNoTerminal("not a tty".to_owned())),
            "steal_no_terminal",
            Class::Refused,
            "no terminal to confirm the steal on (not a tty); steal only from your own terminal",
        ),
        (
            Reason::from(LeaseReason::AcceptNoTerminal("/dev/tty".to_owned())),
            "accept_no_terminal",
            Class::Refused,
            "no terminal to confirm the ledger on (/dev/tty); accept it only from your own terminal",
        ),
        (
            Reason::from(LeaseReason::AssistantRefused("runs no team lease take".to_owned())),
            "assistant_refused",
            Class::Refused,
            "an assistant session runs no team lease take: that is the coordinator's; send it your message",
        ),
        (
            Reason::from(LeaseReason::LeaseUnconfirmed("no teamd serves /h".to_owned())),
            "lease_unconfirmed",
            Class::Unavailable,
            "no teamd serves /h; showing the last known lease, unconfirmed",
        ),
        (
            Reason::from(LeaseReason::LeaseNoRemote(PathBuf::from("/h"))),
            "lease_no_remote",
            Class::Refused,
            "the team home /h has no git remote origin, where the lease lives",
        ),
        (
            Reason::from(LeaseReason::LeaseFenced {
                    machine: "arch".to_owned(),
                    why: "fenced since 2026-12-01T00:00:00Z".to_owned(),
                }),
            "lease_fenced",
            Class::Refused,
            "arch is fenced since 2026-12-01T00:00:00Z; team lease take clears it",
        ),
        (
            Reason::from(LeaseReason::LeaseReleased {
                    holder: None,
                    epoch: 2,
                }),
            "lease_released",
            Class::Refused,
            "the lease is released (last held by nobody, epoch 2); take it with team lease take",
        ),
        (
            Reason::from(LeaseReason::LeaseHeldElsewhere {
                    machine: "arch".to_owned(),
                    holder: "mac".to_owned(),
                    epoch: 5,
                    age_minutes: None,
                    was_mine: true,
                }),
            "lease_held_elsewhere",
            Class::Refused,
            "arch no longer holds the lease: mac holds it (epoch 5, renewed  minutes ago)",
        ),
        (
            Reason::from(LeaseReason::LeaseUnrecorded {
                    machine: "arch".to_owned(),
                    epoch: 5,
                }),
            "lease_unrecorded",
            Class::Refused,
            "the lease names arch at epoch 5, but this machine has no record of taking it; run team lease take to take it again",
        ),
        (
            Reason::from(LeaseReason::LeaseEpochUnwritten {
                    machine: "arch".to_owned(),
                    epoch: 5,
                    written: 4,
                }),
            "lease_epoch_unwritten",
            Class::Refused,
            "the lease names arch at epoch 5, but this machine last wrote epoch 4; run team lease take to take it again",
        ),
        (
            Reason::from(LeaseReason::LeaseLostFenced {
                    machine: "arch".to_owned(),
                    seen: "mac holds it (epoch 6)".to_owned(),
                    outcome: "no team session was live".to_owned(),
                }),
            "lease_lost_fenced",
            Class::Refused,
            "arch no longer holds the lease: mac holds it (epoch 6); fenced arch: no team session was live; team lease take clears the fence",
        ),
        (
            Reason::from(LeaseReason::AnchorNotExtended {
                    commit: "fedcba9876543210".to_owned(),
                    line: 12,
                }),
            "anchor_not_extended",
            Class::Refused,
            "the ledger at fedcba987654 does not extend the lease's anchor, line 12",
        ),
        (
            Reason::from(LeaseReason::LedgerNotExtending {
                    anchor: Anchor {
                        lines: 3,
                        head: "aaaaaaaaaaaaaaaa".to_owned(),
                    },
                    ledger: Anchor {
                        lines: 2,
                        head: "bbbbbbbbbbbbbbbb".to_owned(),
                    },
                    stealing: false,
                }),
            "ledger_not_extending",
            Class::Refused,
            "the team home's ledger does not extend the lease's anchor (line 3, head aaaaaaaaaaaa): it has 2 lines, the last with head bbbbbbbbbbbb; pull the team home, or pass it with team lease take --accept-ledger on Daniel's terminal",
        ),
        (
            Reason::from(LeaseReason::LedgerNotExtending {
                    anchor: Anchor {
                        lines: 3,
                        head: "aaaaaaaaaaaaaaaa".to_owned(),
                    },
                    ledger: Anchor {
                        lines: 2,
                        head: "bbbbbbbbbbbbbbbb".to_owned(),
                    },
                    stealing: true,
                }),
            "ledger_not_extending",
            Class::Refused,
            "the team home's ledger does not extend the lease's anchor (line 3, head aaaaaaaaaaaa): it has 2 lines, the last with head bbbbbbbbbbbb; pull the team home, or pass it with team lease take --steal --accept-ledger on Daniel's terminal",
        ),
        (
            Reason::from(LeaseReason::AcceptLedgerMiscount {
                    typed: "40".to_owned(),
                    lines: 41,
                }),
            "accept_ledger_miscount",
            Class::Refused,
            "'40' is not the ledger's line count, 41; nothing taken",
        ),
        (
            Reason::from(LeaseReason::GithubUnreachable {
                    reason: "git fetch timed out".to_owned(),
                    what: "nothing changed".to_owned(),
                }),
            "github_unreachable",
            Class::Unavailable,
            "GitHub is unreachable (git fetch timed out); nothing changed",
        ),
        (
            Reason::from(LeaseReason::RecordsLoginRefused {
                    reason: "git ls-remote: records login: no token".to_owned(),
                    what: "nothing changed".to_owned(),
                }),
            "records_login_refused",
            Class::Refused,
            "the records login was refused (git ls-remote: records login: no token); nothing changed; team-doctor names what to fix",
        ),
        (
            Reason::from(LeaseReason::LeaseMoved {
                    attempts: 10,
                    last: "stale info".to_owned(),
                }),
            "lease_moved",
            Class::Unavailable,
            "the lease moved under each of 10 attempts (last: stale info); nothing changed",
        ),
        (
            Reason::from(LeaseReason::LeaseLockHeld {
                    path: PathBuf::from("/state/lease.lock"),
                    wait: Duration::from_secs(120),
                }),
            "lease_lock_held",
            Class::Unavailable,
            "another lease command has held /state/lease.lock for 120s; try again",
        ),
        (
            Reason::from(LeaseReason::LeaseRefusalFenced {
                    machine: "arch".to_owned(),
                    why: "fenced since 2026-12-01T00:00:00Z".to_owned(),
                    does: "pushes nothing; commit locally and stop.".to_owned(),
                }),
            "lease_refusal_fenced",
            Class::Refused,
            "arch is fenced since 2026-12-01T00:00:00Z: a fenced machine pushes nothing; commit locally and stop.",
        ),
        (
            Reason::from(LeaseReason::LeaseRefusalLost {
                    machine: "arch".to_owned(),
                    holder: "mac".to_owned(),
                    state: "held".to_owned(),
                    epoch: 7,
                    does: "archives no thread; the coordinator on the holder does.".to_owned(),
                }),
            "lease_refusal_lost",
            Class::Refused,
            "arch no longer holds the lease: origin names mac (held, epoch 7): a machine that lost the lease archives no thread; the coordinator on the holder does.",
        ),
        (
            Reason::from(LeaseReason::LeaseRefusalUnread {
                    machine: "arch".to_owned(),
                    cause: "this machine has no team name".to_owned(),
                    does: "archives no thread; the coordinator on the holder does.".to_owned(),
                    remedy: "Name this machine in ~/.config/agent-team/machine, then try again."
                        .to_owned(),
                }),
            "lease_refusal_unread",
            Class::Refused,
            "arch cannot tell whether it still holds the lease (this machine has no team name), and until it can it archives no thread; the coordinator on the holder does. Name this machine in ~/.config/agent-team/machine, then try again.",
        ),
        (
            Reason::from(GuardReason::OfflineHold {
                    clock: "09:15".to_owned(),
                    assistant: false,
                }),
            "offline_hold",
            Class::Refused,
            "GitHub is unreachable (since 09:15); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait.",
        ),
        (
            Reason::from(GuardReason::GuardHomeless {
                    machine: "arch".to_owned(),
                    homeless: "the team home is missing".to_owned(),
                }),
            "guard_homeless",
            Class::Refused,
            "team guard fence cannot tell whether arch holds the lease, since the team home is missing; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.",
        ),
        (
            Reason::from(GuardReason::GuardLeaseUnread {
                    machine: "arch".to_owned(),
                    cause: "origin did not answer".to_owned(),
                    blocked: false,
                }),
            "guard_lease_unread",
            Class::Refused,
            "team guard fence cannot read the lease (origin did not answer), so it cannot tell whether arch still holds it; a guard that cannot decide refuses, so wait for GitHub to answer and do not reach it another way.",
        ),
        (
            Reason::from(HarnessReason::UnknownLaunchRole("coordinator".to_owned())),
            "unknown_launch_role",
            Class::Refused,
            "'coordinator' is not a launch's role: planner, builder, reviewer, ops or topic",
        ),
        (
            Reason::from(HarnessReason::PathNotAbsolute {
                    option: "--worktree".to_owned(),
                    path: PathBuf::from("work/tree"),
                }),
            "path_not_absolute",
            Class::Refused,
            "--worktree names work/tree, which is not an absolute path",
        ),
        (
            Reason::from(IdReason::InvalidProposalId("x".to_owned())),
            "invalid_proposal_id",
            Class::Refused,
            "'x' is not a proposal id, which is letters, digits, dots, underscores and dashes, starts with a letter or digit and does not end in .md",
        ),
        (
            Reason::from(IdReason::InvalidFindingId("x".to_owned())),
            "invalid_finding_id",
            Class::Refused,
            "'x' is not a finding id, which looks like <task>/<its review's time>/<its number>",
        ),
        (
            Reason::from(IdReason::InvalidCallId("ABC".to_owned())),
            "invalid_call_id",
            Class::Refused,
            "'ABC' is not a call id: a call id is 32 lowercase hex digits",
        ),
        (
            Reason::from(IdReason::InvalidBodyHash("x".to_owned())),
            "invalid_body_hash",
            Class::Refused,
            "'x' is not a body's sha256, which is 64 lowercase hex digits",
        ),
        (
            Reason::from(ItemReason::ProposalNeverProposed("a-slug".to_owned())),
            "proposal_never_proposed",
            Class::Refused,
            "proposal a-slug was never proposed",
        ),
        (
            Reason::from(ItemReason::ProposalProposedAlready("a-slug".to_owned())),
            "proposal_proposed_already",
            Class::Refused,
            "proposal a-slug was proposed already; its id is taken for good",
        ),
        (
            Reason::from(ItemReason::ProposalNotApproved("a-slug".to_owned())),
            "proposal_not_approved",
            Class::Refused,
            "proposal a-slug is not approved, so no task may open it",
        ),
        (
            Reason::from(ItemReason::ProposalApprovedAlready("a-slug".to_owned())),
            "proposal_approved_already",
            Class::Refused,
            "proposal a-slug is approved already",
        ),
        (
            Reason::from(ItemReason::ProposalOpenedAlready("a-slug".to_owned())),
            "proposal_opened_already",
            Class::Refused,
            "proposal a-slug is opened already: a task builds it",
        ),
        (
            Reason::from(ItemReason::ProposalDroppedAlready("a-slug".to_owned())),
            "proposal_dropped_already",
            Class::Refused,
            "proposal a-slug was dropped",
        ),
        (
            Reason::from(ItemReason::ProposalExpiredAlready("a-slug".to_owned())),
            "proposal_expired_already",
            Class::Refused,
            "proposal a-slug has expired",
        ),
        (
            Reason::from(ItemReason::FindingNeverRecorded("T1/2026-12-10T09:30:00Z/3".to_owned())),
            "finding_never_recorded",
            Class::Refused,
            "finding T1/2026-12-10T09:30:00Z/3 was never recorded",
        ),
        (
            Reason::from(ItemReason::FindingRecordedAlready("T1/2026-12-10T09:30:00Z/3".to_owned())),
            "finding_recorded_already",
            Class::Refused,
            "finding T1/2026-12-10T09:30:00Z/3 is recorded already",
        ),
        (
            Reason::from(ItemReason::FindingTriagedAlready("T1/2026-12-10T09:30:00Z/3".to_owned())),
            "finding_triaged_already",
            Class::Refused,
            "finding T1/2026-12-10T09:30:00Z/3 has its fate already",
        ),
        (
            Reason::from(ItemReason::FindingExpiredAlready("T1/2026-12-10T09:30:00Z/3".to_owned())),
            "finding_expired_already",
            Class::Refused,
            "finding T1/2026-12-10T09:30:00Z/3 has expired",
        ),
        (
            Reason::from(ItemReason::FindingWentBack("T1/2026-12-10T09:30:00Z/3".to_owned())),
            "finding_went_back",
            Class::Refused,
            "finding T1/2026-12-10T09:30:00Z/3 was sent back to the builder, so it waits on no triage",
        ),
        (
            Reason::from(IdReason::InvalidItemId("request/T1".to_owned())),
            "invalid_item_id",
            Class::Refused,
            "'request/T1' is not an item id, which looks like request/<task>/<ask id>/<asked's time>, request/<task or team>/<6 hex>, request/pr/<PR url>, request/interview/<task>/<conversation>, request/topic/<task>/<conversation>, request/walk/<task>/<walk's start>, any of the last four followed by /<time it opened again>, notice/<source>, notice/<source>/<key> or todo/<day and time>-<6 hex>",
        ),
        (
            Reason::from(IdReason::InvalidWordId("held/T1/2".to_owned())),
            "invalid_word_id",
            Class::Refused,
            "'held/T1/2' is not a word id, which looks like <the word's kind>/<task>/<its message id>",
        ),
        (
            Reason::from(ItemReason::ItemNeverOpened("notice/ci".to_owned())),
            "item_never_opened",
            Class::Refused,
            "item notice/ci was never opened",
        ),
        (
            Reason::from(ItemReason::ItemOpenedAlready("notice/ci".to_owned())),
            "item_opened_already",
            Class::Refused,
            "item notice/ci was opened already",
        ),
        (
            Reason::from(ItemReason::ItemNotSurfaced("notice/ci".to_owned())),
            "item_not_surfaced",
            Class::Refused,
            "item notice/ci was never surfaced, so it cannot be reminded",
        ),
        (
            Reason::from(ItemReason::ItemAnsweredAlready("notice/ci".to_owned())),
            "item_answered_already",
            Class::Refused,
            "item notice/ci is answered already",
        ),
        (
            Reason::from(ItemReason::ItemExpiredAlready("notice/ci".to_owned())),
            "item_expired_already",
            Class::Refused,
            "item notice/ci has expired",
        ),
        (
            Reason::from(ItemReason::ItemClosedAlready("notice/ci".to_owned())),
            "item_closed_already",
            Class::Refused,
            "item notice/ci is closed",
        ),
        (
            Reason::from(ItemReason::NoticeRefused("no text".to_owned())),
            "notice_refused",
            Class::Refused,
            "team notice judge refused: no text",
        ),
        (
            Reason::from(LeaseReason::NotLeaseHolder {
                    machine: "laptop".to_owned(),
                    does: "checks no production; the holder's teamd checks it.".to_owned(),
                }),
            "not_lease_holder",
            Class::Refused,
            "laptop does not hold the lease: a machine that does not hold it checks no production; the holder's teamd checks it.",
        ),
        (
            Reason::from(TeamdReason::UptimeUnread("team project: no registry".to_owned())),
            "uptime_unread",
            Class::Refused,
            "the production checks cannot be read: team project: no registry",
        ),
        (
            Reason::from(ConfigReason::RegistryMissing(PathBuf::from("/t/projects.toml"))),
            "registry_missing",
            Class::Refused,
            "no registry at /t/projects.toml",
        ),
        (
            Reason::from(ConfigReason::RegistryUnreadable {
                path: PathBuf::from("/t/projects.toml"),
                cause: "Permission denied".to_owned(),
            }),
            "registry_unreadable",
            Class::Refused,
            "cannot read the registry /t/projects.toml: Permission denied",
        ),
        (
            Reason::from(ConfigReason::RepoMovesUnreadable {
                path: PathBuf::from("/t/repo-moves.json"),
                cause: "Permission denied".to_owned(),
            }),
            "repo_moves_unreadable",
            Class::Refused,
            "cannot read the repository moves /t/repo-moves.json: Permission denied",
        ),
        (
            Reason::from(ConfigReason::RegistryNotToml {
                path: PathBuf::from("/t/projects.toml"),
                line: 2,
                column: 8,
                why: "string is missing the closing quote".to_owned(),
            }),
            "registry_not_toml",
            Class::Refused,
            "/t/projects.toml: not valid TOML at line 2, column 8: string is missing the closing quote",
        ),
        (
            Reason::from(ConfigReason::RegistryProblems {
                path: PathBuf::from("/t/projects.toml"),
                problems: vec!["a.base: must be a string".to_owned(), "a: unknown key 'x'".to_owned()],
            }),
            "registry_problems",
            Class::Refused,
            "/t/projects.toml: a.base: must be a string\n/t/projects.toml: a: unknown key 'x'\n/t/projects.toml: 2 problems",
        ),
        (
            Reason::from(ConfigReason::RegistryProblems {
                path: PathBuf::from("/t/projects.toml"),
                problems: vec!["defines no projects".to_owned()],
            }),
            "registry_problems",
            Class::Refused,
            "/t/projects.toml: defines no projects\n/t/projects.toml: 1 problem",
        ),
        (
            Reason::from(ConfigReason::ModelsMissing {
                path: PathBuf::from("/t/models.toml"),
                home: Some(PathBuf::from("/t")),
            }),
            "models_missing",
            Class::Refused,
            "no models.toml in /t",
        ),
        (
            Reason::from(ConfigReason::ModelsMissing {
                path: PathBuf::from("/s/staged.toml"),
                home: None,
            }),
            "models_missing",
            Class::Refused,
            "no file /s/staged.toml",
        ),
        (
            Reason::from(ConfigReason::ModelsNotToml {
                line: 2,
                column: 24,
                why: "invalid literal string".to_owned(),
            }),
            "models_not_toml",
            Class::Refused,
            "models.toml: line 2, column 24: not valid TOML: invalid literal string",
        ),
        (
            Reason::from(ConfigReason::ModelsProblems(vec![
                "\"x\": unknown category 'x'".to_owned(),
                "\"y\": names no field".to_owned(),
            ])),
            "models_problems",
            Class::Refused,
            "models.toml: \"x\": unknown category 'x'\nmodels.toml: \"y\": names no field",
        ),
        (
            Reason::from(ConfigReason::ProjectUnknown {
                name: "nope".to_owned(),
                known: vec!["a".to_owned(), "b".to_owned()],
            }),
            "project_unknown",
            Class::Refused,
            "unknown project 'nope'; known: a, b",
        ),
        (
            Reason::from(ConfigReason::ProjectKeyMissing {
                name: "a".to_owned(),
                key: "pool.size".to_owned(),
                at: "pool".to_owned(),
                has: Some(vec!["provider".to_owned(), "slots".to_owned()]),
            }),
            "project_key_missing",
            Class::Refused,
            "a has no key 'pool.size'; pool has: provider, slots",
        ),
        (
            Reason::from(ConfigReason::ProjectKeyMissing {
                name: "a".to_owned(),
                key: "base.x".to_owned(),
                at: "base".to_owned(),
                has: None,
            }),
            "project_key_missing",
            Class::Refused,
            "a has no key 'base.x'; base is not a table",
        ),
        (
            Reason::from(ConfigReason::NoProjectHasKey("zzz".to_owned())),
            "no_project_has_key",
            Class::Refused,
            "no project has a key 'zzz'",
        ),
        (
            Reason::from(ItemReason::NoticeSourceUnknown("disk".to_owned())),
            "notice_source_unknown",
            Class::Refused,
            "'disk' is no notice source: a source is one of health, offline, login-refused, quota, github or tmp, which team notice judge takes, or teamd's own uptime, door and word",
        ),
        (
            Reason::from(WordReason::WordNeverLogged("resumed/T1/2".to_owned())),
            "word_never_logged",
            Class::Refused,
            "word resumed/T1/2 was never logged",
        ),
        (
            Reason::from(WordReason::WordDeferredAlready("resumed/T1/2".to_owned())),
            "word_deferred_already",
            Class::Refused,
            "word resumed/T1/2 is deferred already",
        ),
        (
            Reason::from(WordReason::WordNotDeferred("resumed/T1/2".to_owned())),
            "word_not_deferred",
            Class::Refused,
            "word resumed/T1/2 is not deferred, so there is nothing to confirm",
        ),
        (
            Reason::from(WordReason::WordVoidedAlready("resumed/T1/2".to_owned())),
            "word_voided_already",
            Class::Refused,
            "word resumed/T1/2 is void",
        ),
        (
            Reason::from(WordReason::WordNotFound {
                    message: "2".to_owned(),
                    places: "the task's conversation or #coordinator".to_owned(),
                }),
            "word_not_found",
            Class::Refused,
            "message 2 is not in the task's conversation or #coordinator",
        ),
        (
            Reason::from(WordReason::WordNotDaniels {
                    message: "2".to_owned(),
                    author: "bot (7)".to_owned(),
                }),
            "word_not_daniels",
            Class::Refused,
            "message 2 is not Daniel's: its author is bot (7)",
        ),
        (
            Reason::from(WordReason::WordDeleted("2".to_owned())),
            "word_deleted",
            Class::Refused,
            "message 2 was deleted",
        ),
        (
            Reason::from(WordReason::WordEdited("2".to_owned())),
            "word_edited",
            Class::Refused,
            "message 2 was edited, so it is not the text Daniel sent; ask for the word again in a new message",
        ),
        (
            Reason::from(WordReason::WordBeforeBound {
                    message: "2".to_owned(),
                    what: "the asked plan at 2026-12-07T10:00:00Z".to_owned(),
                }),
            "word_before_bound",
            Class::Refused,
            "message 2 was sent before the asked plan at 2026-12-07T10:00:00Z",
        ),
        (
            Reason::from(WordReason::WordOutOfPlace {
                    message: "2".to_owned(),
                    place: "conversation 9 (another channel)".to_owned(),
                    kind: "a plan approval".to_owned(),
                    places: "#coordinator".to_owned(),
                }),
            "word_out_of_place",
            Class::Refused,
            "message 2 is in conversation 9 (another channel), and a plan approval counts only in #coordinator",
        ),
        (
            Reason::from(WordReason::WordHasNoText("2".to_owned())),
            "word_has_no_text",
            Class::Refused,
            "message 2 has no text",
        ),
        (
            Reason::from(WordReason::WordUnreadable {
                    door: "door-discord".to_owned(),
                    message: "2".to_owned(),
                    reason: "Discord answered 503".to_owned(),
                }),
            "word_unreadable",
            Class::Unavailable,
            "door-discord could not read message 2: Discord answered 503; nothing is logged",
        ),
        (
            Reason::from(DoorReason::DoorNotConnected {
                    door: DoorKind::Discord,
                    what: "the read of message 2".to_owned(),
                }),
            "door_not_connected",
            Class::Unavailable,
            "door-discord is not connected: the read of message 2 was not done; nothing is logged",
        ),
        (
            Reason::from(DoorReason::DoorDidNotAnswer {
                    door: DoorKind::Discord,
                    what: "the post to T1's conversation".to_owned(),
                    seconds: 30,
                }),
            "door_did_not_answer",
            Class::Unavailable,
            "door-discord took the post to T1's conversation but did not answer within 30 seconds, so it may or may not be done",
        ),
        (
            Reason::from(DoorReason::NoSuchDoorJob("job-0a1b2c3d4e5f60718293a4b5c6d7e8f9".to_owned())),
            "no_such_door_job",
            Class::Refused,
            "no door job job-0a1b2c3d4e5f60718293a4b5c6d7e8f9 waits for its result: it was answered already, its caller stopped waiting, or teamd restarted since",
        ),
        (
            Reason::from(DoorReason::TokenNamesNoDoor),
            "token_names_no_door",
            Class::Refused,
            "the token names no door",
        ),
        (
            Reason::from(TeamdReason::WriterIsTeamd),
            "writer_is_teamd",
            Class::Refused,
            "teamd writes its own lines: no caller appends as teamd",
        ),
        (
            Reason::from(TeamdReason::AppendKeyReserved("20261202T213300Z-0a1b2c".to_owned())),
            "append_key_reserved",
            Class::Refused,
            "append key 20261202T213300Z-0a1b2c is a report's id, which only that report's own path appends under",
        ),
        (
            Reason::from(LedgerReason::EventsPastTheLedger { after: 9, lines: 4 }),
            "events_past_the_ledger",
            Class::Refused,
            "the ledger has 4 lines, so there is no line 9 to stream after",
        ),
        (
            Reason::from(DoorReason::SentAlready {
                what: "the post".to_owned(),
                detail: "teamd stopped before the post's result was logged".to_owned(),
            }),
            "sent_already",
            Class::Refused,
            "the post was sent once already and is not sent again: teamd stopped before the post's result was logged; look there before you run the command again",
        ),
        (
            Reason::from(DoorReason::CallIdOthers("0123456789abcdef0123456789abcdef".to_owned())),
            "call_id_others",
            Class::Refused,
            "call id 0123456789abcdef0123456789abcdef is another call's in the ledger",
        ),
        (
            Reason::from(DoorReason::PostRefused("nothing to post: /t/post is blank".to_owned())),
            "post_refused",
            Class::Refused,
            "nothing to post: /t/post is blank",
        ),
        (
            Reason::from(ItemReason::InboxRefused(
                    "waiting.json cannot be read: its schema is not team-waiting/1".to_owned(),
                )),
            "inbox_refused",
            Class::Refused,
            "waiting.json cannot be read: its schema is not team-waiting/1",
        ),
        (
            Reason::from(ItemReason::MemoryRefused(
                    "memory/proj/one.md is there already: drop the memory or rename it".to_owned(),
                )),
            "memory_refused",
            Class::Refused,
            "memory/proj/one.md is there already: drop the memory or rename it",
        ),
        (
            Reason::from(ItemReason::PreferenceRefused("P3 is no set entry".to_owned())),
            "preference_refused",
            Class::Refused,
            "P3 is no set entry",
        ),
        (
            Reason::from(DoorReason::LinkRefused("example.org has nothing public at this link (404)".to_owned())),
            "link_refused",
            Class::Refused,
            "example.org has nothing public at this link (404)",
        ),
        (
            Reason::from(DoorReason::FetchUnavailable("example.org took longer than 60 seconds".to_owned())),
            "fetch_unavailable",
            Class::Unavailable,
            "example.org took longer than 60 seconds",
        ),
        (
            Reason::from(DoorReason::ConversationRefused("T7 has no interview conversation".to_owned())),
            "conversation_refused",
            Class::Refused,
            "T7 has no interview conversation",
        ),
        (
            Reason::from(ItemReason::AskRefused(
                    "T7 is a topic: its questions are its own, in its thread".to_owned(),
                )),
            "ask_refused",
            Class::Refused,
            "T7 is a topic: its questions are its own, in its thread",
        ),
        (
            Reason::from(ItemReason::AskNotLogged(
                    "the question was not posted, so nothing is logged".to_owned(),
                )),
            "ask_not_logged",
            Class::Refused,
            "the question was not posted, so nothing is logged",
        ),
        (
            Reason::from(ItemReason::AnswerRefused("T7 never asked port; it has asked nothing".to_owned())),
            "answer_refused",
            Class::Refused,
            "T7 never asked port; it has asked nothing",
        ),
        (
            Reason::from(WordReason::WordRefused(
                    "a plan approval counts only in #coordinator, so no --place names another place for it".to_owned(),
                )),
            "word_refused",
            Class::Refused,
            "a plan approval counts only in #coordinator, so no --place names another place for it",
        ),
        (
            Reason::from(DoorReason::DoorFailed {
                    door: DoorKind::Discord,
                    what: "the post to T1's thread".to_owned(),
                    reason: "Discord answered 403; nothing was posted".to_owned(),
                }),
            "door_failed",
            Class::Refused,
            "door-discord could not do the post to T1's thread: Discord answered 403; nothing was posted",
        ),
        (
            Reason::from(IdReason::InvalidTaskId("T0".to_owned())),
            "invalid_task_id",
            Class::Refused,
            "'T0' is not a task id, which looks like T<n>",
        ),
        (
            Reason::from(ClockReason::NoDate("soon".to_owned())),
            "no_date",
            Class::Bug,
            "soon has no date",
        ),
        (
            Reason::from(ClockReason::DateOutOfRange("out of range".to_owned())),
            "date_out_of_range",
            Class::Bug,
            "out of range",
        ),
        (
            Reason::from(LedgerReason::LedgerLockOutwaited(Some(Duration::from_secs(1)))),
            "ledger_lock_outwaited",
            Class::Unavailable,
            "could not take the ledger's lock within 1s",
        ),
        (
            Reason::from(LedgerReason::WriterStopped),
            "writer_stopped",
            Class::Bug,
            "the ledger writer stopped",
        ),
        (
            Reason::from(PlatformReason::ListenerNotAdopted {
 path: PathBuf::from("/s/t.sock"),
 cause: "no reactor".to_owned(),
 }),
            "listener_not_adopted",
            Class::Bug,
            "could not hand the listener at /s/t.sock to the runtime: no reactor",
        ),
        (
            Reason::from(PlatformReason::CurrentDirectoryUnreadable("gone".to_owned())),
            "current_directory_unreadable",
            Class::Bug,
            "could not read the current directory: gone",
        ),
        (
            Reason::from(PlatformReason::RandomBytesUnavailable {
 what: "a post's id".to_owned(),
 cause: "no entropy".to_owned(),
 }),
            "random_bytes_unavailable",
            Class::Unavailable,
            "no random bytes for a post's id: no entropy",
        ),
        (
            Reason::from(TeamdReason::RequestNotSerialized {
 socket: PathBuf::from("/s/t.sock"),
 cause: "too deep".to_owned(),
 }),
            "request_not_serialized",
            Class::Bug,
            "could not reach the teamd at /s/t.sock: the request did not serialize: too deep",
        ),
        (
            Reason::from(TeamdReason::AnswerNotSerialized("too deep".to_owned())),
            "answer_not_serialized",
            Class::Bug,
            "an answer did not serialize: too deep",
        ),
        (
            Reason::from(TeamdReason::OutputUnwritable("broken pipe".to_owned())),
            "output_unwritable",
            Class::Bug,
            "could not write the command's output: broken pipe",
        ),
        (
            Reason::from(TeamdReason::WriterAnswerUnexpected("the writer answered another job".to_owned())),
            "writer_answer_unexpected",
            Class::Bug,
            "the writer answered another job",
        ),
        (
            Reason::from(TeamdReason::RuntimeNotBuilt("no threads".to_owned())),
            "runtime_not_built",
            Class::Bug,
            "teamd's runtime did not start: no threads",
        ),
        (
            Reason::from(TeamdReason::SignalHandlerFailed("no signals".to_owned())),
            "signal_handler_failed",
            Class::Bug,
            "teamd could not listen for signals: no signals",
        ),
        (
            Reason::from(TeamdReason::NotStaged {
 path: PathBuf::from("/s/a.md"),
 cause: "read-only".to_owned(),
 }),
            "not_staged",
            Class::Unavailable,
            "cannot stage a file at /s/a.md: read-only",
        ),
        (
            Reason::from(HarnessReason::SessionListFromStdinNotJson("expected value".to_owned())),
            "session_list_from_stdin_not_json",
            Class::Refused,
            "the session list on stdin is not JSON: expected value",
        ),
        (
            Reason::from(HarnessReason::SessionListFromStdinNotArray),
            "session_list_from_stdin_not_array",
            Class::Refused,
            "the session list on stdin is not a JSON array",
        ),
        (
            Reason::from(HarnessReason::LaunchFromStdinUnreadable("expected value".to_owned())),
            "launch_from_stdin_unreadable",
            Class::Refused,
            "the launch on stdin cannot be read: expected value",
        ),
        (
            Reason::from(HarnessReason::LaunchWithoutSessionId("Something went wrong".to_owned())),
            "launch_without_session_id",
            Class::Unavailable,
            "could not read the session id from: Something went wrong",
        ),
        (
            Reason::from(HarnessReason::LaunchUnanswered {
 name: Some("T7-builder".to_owned()),
 limit: Duration::from_secs(600),
 }),
            "launch_unanswered",
            Class::Unavailable,
            "the launch gave no answer in 10 minutes; look for T7-builder in the session list before launching again",
        ),
        (
            Reason::from(HarnessReason::LaunchUnanswered {
 name: None,
 limit: Duration::from_secs(90),
 }),
            "launch_unanswered",
            Class::Unavailable,
            "the launch gave no answer in 90s; look for it in the session list before launching again",
        ),
        (
            Reason::from(ReportReason::AppendedButMissing("20261204T101500Z-0a1b2c".to_owned())),
            "appended_but_missing",
            Class::Bug,
            "the report 20261204T101500Z-0a1b2c was appended, and the ledger holds none of it",
        ),
        (
            Reason::from(VcsReason::GitFailed {
 command: "git fetch".to_owned(),
 cause: "no remote".to_owned(),
 }),
            "git_failed",
            Class::Refused,
            "git fetch failed: no remote",
        ),
        (
            Reason::from(ItemReason::OweRefused("T7 owes nothing".to_owned())),
            "owe_refused",
            Class::Refused,
            "T7 owes nothing",
        ),
        (
            Reason::from(ItemReason::FindingsRefused("no such finding".to_owned())),
            "findings_refused",
            Class::Refused,
            "no such finding",
        ),
        (
            Reason::from(ItemReason::ConsultsRefused(
                "ref 0123456789ab names two consults: give more of it".to_owned(),
            )),
            "consults_refused",
            Class::Refused,
            "ref 0123456789ab names two consults: give more of it",
        ),
        (
            Reason::from(ItemReason::QueueRefused("nothing queued".to_owned())),
            "queue_refused",
            Class::Refused,
            "nothing queued",
        ),
        (
            Reason::from(ItemReason::DayNotPosted(
                "today's list could not be posted".to_owned(),
            )),
            "day_not_posted",
            Class::Unavailable,
            "today's list could not be posted",
        ),
        (
            Reason::from(ItemReason::AskLineUnreadable("expected value".to_owned())),
            "ask_line_unreadable",
            Class::Bug,
            "a line to log with the ask does not read: expected value",
        ),
        (
            Reason::from(DoorReason::FetchFailedHere("the fetch broke".to_owned())),
            "fetch_failed_here",
            Class::Bug,
            "the fetch broke",
        ),
        (
            Reason::from(DoorReason::DoorFailedUnavailable {
 door: DoorKind::Discord,
 what: "the post to T1's thread".to_owned(),
 reason: "Discord answered 503".to_owned(),
 }),
            "door_failed_unavailable",
            Class::Unavailable,
            "door-discord could not do the post to T1's thread: Discord answered 503",
        ),
        (
            Reason::from(DoorReason::DoorFailedBug {
 door: DoorKind::Discord,
 what: "the post to T1's thread".to_owned(),
 reason: "Discord answered 500".to_owned(),
 }),
            "door_failed_bug",
            Class::Bug,
            "door-discord could not do the post to T1's thread: Discord answered 500",
        ),
        (
            Reason::from(DoorReason::JobLost("job-0a1b2c3d".to_owned())),
            "job_lost",
            Class::Bug,
            "door job job-0a1b2c3d was neither answered nor pending",
        ),
        (
            Reason::from(DoorReason::JobNotAnObject("the post".to_owned())),
            "job_not_an_object",
            Class::Bug,
            "the post's door job did not serialize as an object",
        ),
        (
            Reason::from(DoorReason::AnswerUnreadable {
 what: "the post".to_owned(),
 cause: "missing field".to_owned(),
 }),
            "answer_unreadable",
            Class::Bug,
            "door-discord's answer to the post does not read: missing field",
        ),
        (
            Reason::from(DoorReason::AnswerNamesNoMessage("T1's thread".to_owned())),
            "answer_names_no_message",
            Class::Bug,
            "door-discord's answer to T1's thread names no message",
        ),
        (
            Reason::from(ItemReason::BodyChanged {
 named: BodyHash::of(b""),
 holds: BodyHash::of(b"a body\n"),
 }),
            "body_changed",
            Class::Refused,
            "proposals/e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855.md was changed by hand: its bytes hash to 88675a64728ff85f9b63ebc5d907f450f3607050c8cd6445bc878bd11c0fa120",
        ),
    ]
}

#[test]
fn each_reason_keeps_its_id_class_and_words() {
    for (reason, id, class, words) in cases() {
        assert_eq!(reason.id(), id, "{reason:?}");
        assert_eq!(reason.class(), class, "{id}");
        assert_eq!(reason.to_string(), words, "{id}");
        let error = Error::from(reason);
        assert_eq!(error.class, class, "{id}");
        assert_eq!(error.to_string(), words, "{id}");
    }
}

fn rows() -> Vec<(&'static str, &'static str, Class)> {
    TABLES
        .iter()
        .flat_map(|(owner, rows)| rows.iter().map(|(id, class)| (*owner, *id, *class)))
        .collect()
}

#[test]
fn every_id_in_every_owner_table_is_snake_case() {
    for (_, id, _) in rows() {
        assert!(
            !id.is_empty()
                && id
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte == b'_'),
            "{id} is not a snake_case reason id"
        );
    }
}

#[test]
fn no_id_is_in_a_table_twice() {
    let mut seen = BTreeSet::new();
    for (_, id, _) in rows() {
        assert!(seen.insert(id), "the id {id} is in the tables twice");
    }
}

#[test]
fn every_reason_in_the_tables_has_a_case_that_pins_its_words() {
    let pinned: BTreeSet<&str> = cases().iter().map(|case| case.1).collect();
    let missing: Vec<&str> = rows()
        .iter()
        .map(|row| row.1)
        .filter(|id| !pinned.contains(id))
        .collect();
    assert_eq!(missing, Vec::<&str>::new(), "no case pins these reasons");
}

#[test]
fn every_case_is_in_the_table_of_its_owner_with_the_class_it_says() {
    let table: BTreeMap<&str, Class> = rows().iter().map(|row| (row.1, row.2)).collect();
    for (reason, id, class, _) in cases() {
        assert_eq!(table.get(id), Some(&class), "{reason:?}");
    }
}

#[test]
fn a_reason_with_two_classes_is_two_reasons() {
    let fresh = Error::from(LeaseReason::LeaseHeld {
        holder: "mac".to_owned(),
        epoch: 4,
        age_minutes: Some(3),
        unchanged_minutes: 2,
        accepting: false,
    });
    let stale = Error::from(LeaseReason::LeaseHeldStale {
        holder: "mac".to_owned(),
        epoch: 4,
        age_minutes: Some(90),
        unchanged_minutes: 75,
        accepting: false,
    });
    assert_eq!(
        (fresh.class, fresh.reason.id()),
        (Class::Conflict, "lease_held")
    );
    assert_eq!(
        (stale.class, stale.reason.id()),
        (Class::Refused, "lease_held_stale")
    );
}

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
fn an_error_takes_its_class_from_its_reason_and_says_its_words_alone() {
    let error = Error::from(IdReason::InvalidTaskId("T0".to_owned()));
    assert_eq!(error.class, Class::Refused);
    assert_eq!(error.exit_code(), 1);
    assert_eq!(
        error.to_string(),
        "'T0' is not a task id, which looks like T<n>"
    );
    assert_eq!(error.to_string(), error.reason.to_string());
    assert_eq!(Error::from(LedgerReason::LedgerTorn(9)).exit_code(), 70);
}
