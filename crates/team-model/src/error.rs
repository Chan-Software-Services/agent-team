use std::fmt;
use std::path::PathBuf;
use std::time::Duration;

use crate::authority::{Principal, Verb};
use crate::ids::{Adapter, BodyHash, DoorKind};
use crate::lease::{Anchor, NotHolding};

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
pub enum LastLook {
    NotRunning,
    Teamd(u32),
    Failed(String),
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
    LedgerUnwritable {
        action: FileAction,
        path: PathBuf,
        cause: String,
    },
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
    AppendWithoutLease {
        machine: String,
        why: NotHolding,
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
    ServiceNotifyFailed {
        cause: String,
    },
    ServiceStillActive {
        name: String,
        pid: Option<u32>,
    },
    TeamdEndedAtStart {
        log: PathBuf,
        socket: LastLook,
    },
    TeamdServesLate {
        seconds: u64,
        log: PathBuf,
        socket: LastLook,
    },
    ServiceBinaryMissing {
        binary: String,
        checkout: PathBuf,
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
    ReportFromNoLaunch(Option<u32>),
    ReportIdUnsafe(String),
    ReportIdTaken(String),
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
    LeaseMalformed {
        tip: String,
    },
    LeaseHeld {
        holder: String,
        epoch: u64,
        stale: bool,
        age_minutes: Option<i64>,
        unchanged_minutes: i64,
        accepting: bool,
    },
    StealMistyped {
        typed: String,
        holder: String,
    },
    StealNoTerminal(String),
    AcceptNoTerminal(String),
    AssistantRefused(String),
    LeaseUnconfirmed(String),
    LeaseNoRemote(PathBuf),
    LeaseFenced {
        machine: String,
        why: String,
    },
    LeaseReleased {
        holder: Option<String>,
        epoch: u64,
    },
    LeaseHeldElsewhere {
        machine: String,
        holder: String,
        epoch: u64,
        age_minutes: Option<i64>,
        was_mine: bool,
    },
    LeaseUnrecorded {
        machine: String,
        epoch: u64,
    },
    LeaseEpochUnwritten {
        machine: String,
        epoch: u64,
        written: u64,
    },
    LeaseLostFenced {
        machine: String,
        seen: String,
        outcome: String,
    },
    AnchorNotExtended {
        commit: String,
        line: u64,
    },
    LedgerNotExtending {
        anchor: Anchor,
        ledger: Anchor,
        stealing: bool,
    },
    AcceptLedgerMiscount {
        typed: String,
        lines: u64,
    },
    GithubUnreachable {
        reason: String,
        what: String,
    },
    LeaseMoved {
        attempts: u32,
        last: String,
    },
    LeaseLockHeld {
        path: PathBuf,
        wait: Duration,
    },
    LeaseRefusalFenced {
        machine: String,
        why: String,
        does: String,
    },
    LeaseRefusalLost {
        machine: String,
        holder: String,
        state: String,
        epoch: u64,
        does: String,
    },
    LeaseRefusalUnread {
        machine: String,
        cause: String,
        does: String,
        remedy: String,
    },
    OfflineHold {
        clock: String,
        assistant: bool,
    },
    GuardHomeless {
        machine: String,
        homeless: String,
    },
    GuardLeaseUnread {
        machine: String,
        cause: String,
        blocked: bool,
    },
    UnknownLaunchRole(String),
    PathNotAbsolute {
        option: String,
        path: PathBuf,
    },
    WorktreeNotADirectory(PathBuf),
    SplitOutsideWindow {
        split: String,
        since: Option<String>,
        until: String,
    },
    InvalidProposalId(String),
    InvalidFindingId(String),
    InvalidBodyHash(String),
    ProposalNeverProposed(String),
    ProposalProposedAlready(String),
    ProposalNotApproved(String),
    ProposalApprovedAlready(String),
    ProposalOpenedAlready(String),
    ProposalDroppedAlready(String),
    ProposalExpiredAlready(String),
    FindingNeverRecorded(String),
    FindingRecordedAlready(String),
    FindingTriagedAlready(String),
    FindingExpiredAlready(String),
    FindingWentBack(String),
    BodyChanged {
        named: BodyHash,
        holds: BodyHash,
    },
    InvalidItemId(String),
    InvalidWordId(String),
    ItemNeverOpened(String),
    ItemOpenedAlready(String),
    ItemNotSurfaced(String),
    ItemAnsweredAlready(String),
    ItemExpiredAlready(String),
    ItemClosedAlready(String),
    NoticeSourceUnknown(String),
    NoticeRefused(String),
    UptimeUnread(String),
    NotLeaseHolder {
        machine: String,
        does: String,
    },
    WordNeverLogged(String),
    WordLoggedAlready(String),
    WordDeferredAlready(String),
    WordNotDeferred(String),
    WordVoidedAlready(String),
    WordNotFound {
        message: String,
        places: String,
    },
    WordNotDaniels {
        message: String,
        author: String,
    },
    WordDeleted(String),
    WordEdited(String),
    WordBeforeBound {
        message: String,
        what: String,
    },
    WordOutOfPlace {
        message: String,
        place: String,
        kind: String,
        places: String,
    },
    WordHasNoText(String),
    WordUnreadable {
        door: String,
        message: String,
        reason: String,
    },
    DoorNotConnected {
        door: DoorKind,
        what: String,
    },
    DoorDidNotAnswer {
        door: DoorKind,
        what: String,
        seconds: u64,
    },
    NoSuchDoorJob(String),
    TokenNamesNoDoor,
    WriterIsTeamd,
    EventsPastTheLedger {
        after: u64,
        lines: u64,
    },
    PostRefused(String),
    LinkRefused(String),
    FetchUnavailable(String),
    ConversationRefused(String),
    AskRefused(String),
    AskNotLogged(String),
    AnswerRefused(String),
    WordRefused(String),
    InboxRefused(String),
    OweRefused(String),
    MemoryRefused(String),
    FindingsRefused(String),
    QueueRefused(String),
    DoorFailed {
        door: DoorKind,
        what: String,
        reason: String,
    },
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
const STEAL_ACCEPTING: &str = "team lease take --steal --accept-ledger";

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
            Reason::LedgerUnwritable { .. } => "ledger_unwritable",
            Reason::NoPlatformAdapter(..) => "no_platform_adapter",
            Reason::VerbNotGranted { .. } => "verb_not_granted",
            Reason::TeamdNotRunning(..) => "teamd_not_running",
            Reason::TeamdAlreadyServes { .. } => "teamd_already_serves",
            Reason::MachineFenced { .. } => "machine_fenced",
            Reason::AppendWithoutLease { .. } => "append_without_lease",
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
            Reason::ServiceNotifyFailed { .. } => "service_notify_failed",
            Reason::ServiceStillActive { .. } => "service_still_active",
            Reason::TeamdEndedAtStart { .. } => "teamd_ended_at_start",
            Reason::TeamdServesLate { .. } => "teamd_serves_late",
            Reason::ServiceBinaryMissing { .. } => "service_binary_missing",
            Reason::UnitPathUnwritable(..) => "unit_path_unwritable",
            Reason::PlistUnwritable(..) => "plist_unwritable",
            Reason::InvalidVariableName(..) => "invalid_variable_name",
            Reason::PromptAfterManyValuedOption => "prompt_after_many_valued_option",
            Reason::LaunchDirectoryMissing(..) => "launch_directory_missing",
            Reason::NoSuchSession(..) => "no_such_session",
            Reason::NoSuchReport { .. } => "no_such_report",
            Reason::ReportFromNoLaunch(..) => "report_from_no_launch",
            Reason::ReportIdUnsafe(..) => "report_id_unsafe",
            Reason::ReportIdTaken(..) => "report_id_taken",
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
            Reason::LeaseMalformed { .. } => "lease_malformed",
            Reason::LeaseHeld { .. } => "lease_held",
            Reason::StealMistyped { .. } => "steal_mistyped",
            Reason::StealNoTerminal(..) => "steal_no_terminal",
            Reason::AcceptNoTerminal(..) => "accept_no_terminal",
            Reason::AssistantRefused(..) => "assistant_refused",
            Reason::LeaseUnconfirmed(..) => "lease_unconfirmed",
            Reason::LeaseNoRemote(..) => "lease_no_remote",
            Reason::LeaseFenced { .. } => "lease_fenced",
            Reason::LeaseReleased { .. } => "lease_released",
            Reason::LeaseHeldElsewhere { .. } => "lease_held_elsewhere",
            Reason::LeaseUnrecorded { .. } => "lease_unrecorded",
            Reason::LeaseEpochUnwritten { .. } => "lease_epoch_unwritten",
            Reason::LeaseLostFenced { .. } => "lease_lost_fenced",
            Reason::AnchorNotExtended { .. } => "anchor_not_extended",
            Reason::LedgerNotExtending { .. } => "ledger_not_extending",
            Reason::AcceptLedgerMiscount { .. } => "accept_ledger_miscount",
            Reason::GithubUnreachable { .. } => "github_unreachable",
            Reason::LeaseMoved { .. } => "lease_moved",
            Reason::LeaseLockHeld { .. } => "lease_lock_held",
            Reason::LeaseRefusalFenced { .. } => "lease_refusal_fenced",
            Reason::LeaseRefusalLost { .. } => "lease_refusal_lost",
            Reason::LeaseRefusalUnread { .. } => "lease_refusal_unread",
            Reason::OfflineHold { .. } => "offline_hold",
            Reason::GuardHomeless { .. } => "guard_homeless",
            Reason::GuardLeaseUnread { .. } => "guard_lease_unread",
            Reason::UnknownLaunchRole(..) => "unknown_launch_role",
            Reason::PathNotAbsolute { .. } => "path_not_absolute",
            Reason::WorktreeNotADirectory(..) => "worktree_not_a_directory",
            Reason::SplitOutsideWindow { .. } => "split_outside_window",
            Reason::InvalidProposalId(..) => "invalid_proposal_id",
            Reason::InvalidFindingId(..) => "invalid_finding_id",
            Reason::InvalidBodyHash(..) => "invalid_body_hash",
            Reason::ProposalNeverProposed(..) => "proposal_never_proposed",
            Reason::ProposalProposedAlready(..) => "proposal_proposed_already",
            Reason::ProposalNotApproved(..) => "proposal_not_approved",
            Reason::ProposalApprovedAlready(..) => "proposal_approved_already",
            Reason::ProposalOpenedAlready(..) => "proposal_opened_already",
            Reason::ProposalDroppedAlready(..) => "proposal_dropped_already",
            Reason::ProposalExpiredAlready(..) => "proposal_expired_already",
            Reason::FindingNeverRecorded(..) => "finding_never_recorded",
            Reason::FindingRecordedAlready(..) => "finding_recorded_already",
            Reason::FindingTriagedAlready(..) => "finding_triaged_already",
            Reason::FindingExpiredAlready(..) => "finding_expired_already",
            Reason::FindingWentBack(..) => "finding_went_back",
            Reason::BodyChanged { .. } => "body_changed",
            Reason::InvalidItemId(..) => "invalid_item_id",
            Reason::InvalidWordId(..) => "invalid_word_id",
            Reason::ItemNeverOpened(..) => "item_never_opened",
            Reason::ItemOpenedAlready(..) => "item_opened_already",
            Reason::ItemNotSurfaced(..) => "item_not_surfaced",
            Reason::ItemAnsweredAlready(..) => "item_answered_already",
            Reason::ItemExpiredAlready(..) => "item_expired_already",
            Reason::ItemClosedAlready(..) => "item_closed_already",
            Reason::NoticeSourceUnknown(..) => "notice_source_unknown",
            Reason::NoticeRefused(..) => "notice_refused",
            Reason::UptimeUnread(..) => "uptime_unread",
            Reason::NotLeaseHolder { .. } => "not_lease_holder",
            Reason::WordNeverLogged(..) => "word_never_logged",
            Reason::WordLoggedAlready(..) => "word_logged_already",
            Reason::WordDeferredAlready(..) => "word_deferred_already",
            Reason::WordNotDeferred(..) => "word_not_deferred",
            Reason::WordVoidedAlready(..) => "word_voided_already",
            Reason::WordNotFound { .. } => "word_not_found",
            Reason::WordNotDaniels { .. } => "word_not_daniels",
            Reason::WordDeleted(..) => "word_deleted",
            Reason::WordEdited(..) => "word_edited",
            Reason::WordBeforeBound { .. } => "word_before_bound",
            Reason::WordOutOfPlace { .. } => "word_out_of_place",
            Reason::WordHasNoText(..) => "word_has_no_text",
            Reason::WordUnreadable { .. } => "word_unreadable",
            Reason::DoorNotConnected { .. } => "door_not_connected",
            Reason::DoorDidNotAnswer { .. } => "door_did_not_answer",
            Reason::NoSuchDoorJob(_) => "no_such_door_job",
            Reason::TokenNamesNoDoor => "token_names_no_door",
            Reason::WriterIsTeamd => "writer_is_teamd",
            Reason::PostRefused(_) => "post_refused",
            Reason::LinkRefused(_) => "link_refused",
            Reason::FetchUnavailable(_) => "fetch_unavailable",
            Reason::ConversationRefused(_) => "conversation_refused",
            Reason::AskRefused(_) => "ask_refused",
            Reason::AskNotLogged(_) => "ask_not_logged",
            Reason::AnswerRefused(_) => "answer_refused",
            Reason::WordRefused(_) => "word_refused",
            Reason::InboxRefused(_) => "inbox_refused",
            Reason::OweRefused(_) => "owe_refused",
            Reason::MemoryRefused(_) => "memory_refused",
            Reason::FindingsRefused(_) => "findings_refused",
            Reason::QueueRefused(_) => "queue_refused",
            Reason::DoorFailed { .. } => "door_failed",
            Reason::EventsPastTheLedger { .. } => "events_past_the_ledger",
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
            Reason::InvalidAskId(id) => write!(
                formatter,
                "'{id}' is not an ask's id, which is a letter or digit, then letters, digits, dots, dashes and underscores, or the lone - some old lines carry"
            ),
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
                "the ledger's last line is torn at byte {byte}: nothing is appended until teamd starts again (teamd service stop, then teamd service start), which cuts the line and keeps its bytes"
            ),
            Reason::LedgerUnwritable {
                action,
                path,
                cause,
            } => write!(
                formatter,
                "could not append the event to the ledger under its lock: could not {action} {}: {cause}",
                path.display()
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
            Reason::AppendWithoutLease { machine, why } => match why {
                NotHolding::Elsewhere { holder } => write!(
                    formatter,
                    "{machine} does not hold the lease: its lease record names {holder}; teamd appends nothing here until team-resume takes the lease on {machine}"
                ),
                NotHolding::Released => write!(
                    formatter,
                    "{machine} released the lease: teamd appends nothing here until team-resume, or team lease take, takes it again"
                ),
                NotHolding::Unreadable(path) => write!(
                    formatter,
                    "{machine} cannot tell whether it holds the lease: {} cannot be read, and teamd appends nothing while it cannot; if its text is damaged, team lease take writes it again, and if the file itself cannot be read, make it readable first",
                    path.display()
                ),
                NotHolding::Unnamed => formatter.write_str(
                    "this machine has a lease record and no team name, so teamd cannot tell whether it holds the lease; write its name with: echo <name> > ~/.config/agent-team/machine",
                ),
                NotHolding::NeverTaken => write!(
                    formatter,
                    "{machine} has never taken the lease, and origin holds one: teamd appends nothing here until team-resume takes it"
                ),
            },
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
            Reason::ServiceNotifyFailed { cause } => {
                write!(formatter, "could not notify the service manager: {cause}")
            }
            Reason::ServiceStillActive {
                name,
                pid: Some(pid),
            } => {
                write!(
                    formatter,
                    "{name} is still active after its stop (pid {pid})"
                )
            }
            Reason::ServiceStillActive { name, pid: None } => {
                write!(formatter, "{name} is still active after its stop")
            }
            Reason::TeamdEndedAtStart { log, socket } => {
                write!(
                    formatter,
                    "teamd ended before it served its socket; its log is in {}",
                    log.display()
                )?;
                write_last_look(formatter, socket)
            }
            Reason::TeamdServesLate {
                seconds,
                log,
                socket,
            } => {
                write!(
                    formatter,
                    "teamd did not serve its socket within {seconds} s; its log is in {}",
                    log.display()
                )?;
                write_last_look(formatter, socket)
            }
            Reason::ServiceBinaryMissing { binary, checkout } => write!(
                formatter,
                "target/release/{binary} is not built; run cargo build --release --locked --bin {binary} in {}",
                checkout.display()
            ),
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
            Reason::ReportIdTaken(id) => write!(
                formatter,
                "report id {id} is another report's in the ledger"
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
            Reason::LeaseMalformed { tip } => write!(
                formatter,
                "origin's lease branch at {} holds no lease: lease.json is missing or malformed",
                Short(tip)
            ),
            Reason::LeaseHeld {
                holder,
                epoch,
                stale,
                age_minutes,
                unchanged_minutes,
                accepting,
            } => write!(
                formatter,
                "the lease is held by {holder} (epoch {epoch}), {}: renewed {}, seen unchanged here for {unchanged_minutes} minutes; release it there first (team lease release, or a handoff), or steal it with {} in your own terminal",
                if *stale { "stale" } else { "fresh" },
                Age(*age_minutes),
                if *accepting {
                    STEAL_ACCEPTING
                } else {
                    "team lease take --steal"
                }
            ),
            Reason::StealMistyped { typed, holder } => write!(
                formatter,
                "'{typed}' is not the holder's name, {holder}; nothing stolen"
            ),
            Reason::StealNoTerminal(tty) => write!(
                formatter,
                "no terminal to confirm the steal on ({tty}); steal only from your own terminal"
            ),
            Reason::AcceptNoTerminal(tty) => write!(
                formatter,
                "no terminal to confirm the ledger on ({tty}); accept it only from your own terminal"
            ),
            Reason::AssistantRefused(does) => write!(
                formatter,
                "an assistant session {does}: that is the coordinator's; send it your message"
            ),
            Reason::LeaseUnconfirmed(cause) => write!(
                formatter,
                "{cause}; showing the last known lease, unconfirmed"
            ),
            Reason::LeaseNoRemote(home) => write!(
                formatter,
                "the team home {} has no git remote origin, where the lease lives",
                home.display()
            ),
            Reason::LeaseFenced { machine, why } => {
                write!(formatter, "{machine} is {why}; team lease take clears it")
            }
            Reason::LeaseReleased { holder, epoch } => write!(
                formatter,
                "the lease is released (last held by {}, epoch {epoch}); take it with team lease take",
                holder.as_deref().unwrap_or("nobody")
            ),
            Reason::LeaseHeldElsewhere {
                machine,
                holder,
                epoch,
                age_minutes,
                was_mine,
            } => write!(
                formatter,
                "{machine} {} the lease: {holder} holds it (epoch {epoch}, renewed {})",
                if *was_mine {
                    "no longer holds"
                } else {
                    "does not hold"
                },
                Age(*age_minutes)
            ),
            Reason::LeaseUnrecorded { machine, epoch } => write!(
                formatter,
                "the lease names {machine} at epoch {epoch}, but this machine has no record of taking it; run team lease take to take it again"
            ),
            Reason::LeaseEpochUnwritten {
                machine,
                epoch,
                written,
            } => write!(
                formatter,
                "the lease names {machine} at epoch {epoch}, but this machine last wrote epoch {written}; run team lease take to take it again"
            ),
            Reason::LeaseLostFenced {
                machine,
                seen,
                outcome,
            } => write!(
                formatter,
                "{machine} no longer holds the lease: {seen}; fenced {machine}: {outcome}; team lease take clears the fence"
            ),
            Reason::AnchorNotExtended { commit, line } => write!(
                formatter,
                "the ledger at {} does not extend the lease's anchor, line {line}",
                Short(commit)
            ),
            Reason::LedgerNotExtending {
                anchor,
                ledger,
                stealing,
            } => write!(
                formatter,
                "the team home's ledger does not extend the lease's anchor (line {}, head {}): it has {} lines, the last with head {}; pull the team home, or pass it with {} on Daniel's terminal",
                anchor.lines,
                Short(&anchor.head),
                ledger.lines,
                Short(&ledger.head),
                if *stealing {
                    STEAL_ACCEPTING
                } else {
                    "team lease take --accept-ledger"
                }
            ),
            Reason::AcceptLedgerMiscount { typed, lines } => write!(
                formatter,
                "'{typed}' is not the ledger's line count, {lines}; nothing taken"
            ),
            Reason::GithubUnreachable { reason, what } => {
                write!(formatter, "GitHub is unreachable ({reason}); {what}")
            }
            Reason::LeaseMoved { attempts, last } => write!(
                formatter,
                "the lease moved under each of {attempts} attempts (last: {last}); nothing changed"
            ),
            Reason::LeaseLockHeld { path, wait } => write!(
                formatter,
                "another lease command has held {} for {}; try again",
                path.display(),
                Wait(*wait)
            ),
            Reason::LeaseRefusalFenced { machine, why, does } => {
                write!(formatter, "{machine} is {why}: a fenced machine {does}")
            }
            Reason::LeaseRefusalLost {
                machine,
                holder,
                state,
                epoch,
                does,
            } => write!(
                formatter,
                "{machine} no longer holds the lease: origin names {holder} ({state}, epoch {epoch}): a machine that lost the lease {does}"
            ),
            Reason::LeaseRefusalUnread {
                machine,
                cause,
                does,
                remedy,
            } => write!(
                formatter,
                "{machine} cannot tell whether it still holds the lease ({cause}), and until it can it {does} {remedy}"
            ),
            Reason::OfflineHold { clock, assistant } => write!(
                formatter,
                "GitHub is unreachable (since {clock}); the team is holding: {}",
                if *assistant {
                    "keep talking with Daniel, and touch no GitHub (no gh, gh-axi or git push) until your Bash calls stop being held."
                } else {
                    "commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
                }
            ),
            Reason::GuardHomeless { machine, homeless } => write!(
                formatter,
                "team guard fence cannot tell whether {machine} holds the lease, since {homeless}; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
            ),
            Reason::GuardLeaseUnread {
                machine,
                cause,
                blocked,
            } => write!(
                formatter,
                "team guard fence cannot read the lease ({cause}), so it cannot tell whether {machine} still holds it; a guard that cannot decide refuses, so {}",
                if *blocked {
                    "report it as BLOCKED and do not reach it another way."
                } else {
                    "wait for GitHub to answer and do not reach it another way."
                }
            ),
            Reason::UnknownLaunchRole(text) => write!(
                formatter,
                "'{text}' is not a launch's role: planner, builder, reviewer, ops or topic"
            ),
            Reason::PathNotAbsolute { option, path } => write!(
                formatter,
                "{option} names {}, which is not an absolute path",
                path.display()
            ),
            Reason::WorktreeNotADirectory(path) => write!(
                formatter,
                "the worktree {} is not a directory",
                path.display()
            ),
            Reason::SplitOutsideWindow {
                split,
                since,
                until,
            } => match since {
                Some(since) => write!(
                    formatter,
                    "the split {split} is not strictly between --since {since} and --until {until}"
                ),
                None => write!(formatter, "the split {split} is not before --until {until}"),
            },
            Reason::InvalidProposalId(text) => write!(formatter, "'{text}' is not a proposal id, which is letters, digits, dots, underscores and dashes, starts with a letter or digit and does not end in .md"),
            Reason::InvalidFindingId(text) => write!(formatter, "'{text}' is not a finding id, which looks like <task>/<its review's time>/<its number>"),
            Reason::InvalidBodyHash(text) => write!(formatter, "'{text}' is not a body's sha256, which is 64 lowercase hex digits"),
            Reason::ProposalNeverProposed(text) => write!(formatter, "proposal {text} was never proposed"),
            Reason::ProposalProposedAlready(text) => write!(formatter, "proposal {text} was proposed already; its id is taken for good"),
            Reason::ProposalNotApproved(text) => write!(formatter, "proposal {text} is not approved, so no task may open it"),
            Reason::ProposalApprovedAlready(text) => write!(formatter, "proposal {text} is approved already"),
            Reason::ProposalOpenedAlready(text) => write!(formatter, "proposal {text} is opened already: a task builds it"),
            Reason::ProposalDroppedAlready(text) => write!(formatter, "proposal {text} was dropped"),
            Reason::ProposalExpiredAlready(text) => write!(formatter, "proposal {text} has expired"),
            Reason::FindingNeverRecorded(text) => write!(formatter, "finding {text} was never recorded"),
            Reason::FindingRecordedAlready(text) => write!(formatter, "finding {text} is recorded already"),
            Reason::FindingTriagedAlready(text) => write!(formatter, "finding {text} has its fate already"),
            Reason::FindingExpiredAlready(text) => write!(formatter, "finding {text} has expired"),
            Reason::FindingWentBack(text) => write!(formatter, "finding {text} was sent back to the builder, so it waits on no triage"),
            Reason::BodyChanged { named, holds } => write!(formatter, "proposals/{named}.md was changed by hand: its bytes hash to {holds}"),
            Reason::InvalidItemId(id) => write!(
                formatter,
                "'{id}' is not an item id, which looks like request/<task>/<ask id>/<asked's time>, request/<task or team>/<6 hex>, request/pr/<PR url>, request/interview/<task>/<conversation>, request/topic/<task>/<conversation>, request/walk/<task>/<walk's start>, any of the last four followed by /<time it opened again>, notice/<source> or notice/<source>/<key>"
            ),
            Reason::InvalidWordId(id) => write!(
                formatter,
                "'{id}' is not a word id, which looks like <the word's kind>/<task>/<its message id>"
            ),
            Reason::ItemNeverOpened(id) => write!(formatter, "item {id} was never opened"),
            Reason::ItemOpenedAlready(id) => write!(formatter, "item {id} was opened already"),
            Reason::ItemNotSurfaced(id) => write!(
                formatter,
                "item {id} was never surfaced, so it cannot be reminded"
            ),
            Reason::ItemAnsweredAlready(id) => write!(formatter, "item {id} is answered already"),
            Reason::ItemExpiredAlready(id) => write!(formatter, "item {id} has expired"),
            Reason::ItemClosedAlready(id) => write!(formatter, "item {id} is closed"),
            Reason::NoticeRefused(why) => write!(formatter, "team notice judge refused: {why}"),
            Reason::NotLeaseHolder { machine, does } => write!(
                formatter,
                "{machine} does not hold the lease: a machine that does not hold it {does}"
            ),
            Reason::UptimeUnread(why) => {
                write!(formatter, "the production checks cannot be read: {why}")
            }
            Reason::NoticeSourceUnknown(source) => write!(
                formatter,
                "'{source}' is no notice source: a source is one of health, offline, login-refused, quota, github or tmp, which team notice judge takes, or teamd's own uptime, door and word"
            ),
            Reason::WordNeverLogged(id) => write!(formatter, "word {id} was never logged"),
            Reason::WordLoggedAlready(id) => write!(formatter, "word {id} was logged already"),
            Reason::WordDeferredAlready(id) => write!(formatter, "word {id} is deferred already"),
            Reason::WordNotDeferred(id) => write!(
                formatter,
                "word {id} is not deferred, so there is nothing to confirm"
            ),
            Reason::WordVoidedAlready(id) => write!(formatter, "word {id} is void"),
            Reason::WordNotFound { message, places } => {
                write!(formatter, "message {message} is not in {places}")
            }
            Reason::WordNotDaniels { message, author } => write!(
                formatter,
                "message {message} is not Daniel's: its author is {author}"
            ),
            Reason::WordDeleted(message) => write!(formatter, "message {message} was deleted"),
            Reason::WordEdited(message) => write!(
                formatter,
                "message {message} was edited, so it is not the text Daniel sent; ask for the word again in a new message"
            ),
            Reason::WordBeforeBound { message, what } => {
                write!(formatter, "message {message} was sent before {what}")
            }
            Reason::WordOutOfPlace {
                message,
                place,
                kind,
                places,
            } => write!(
                formatter,
                "message {message} is in {place}, and {kind} counts only in {places}"
            ),
            Reason::WordHasNoText(message) => write!(formatter, "message {message} has no text"),
            Reason::WordUnreadable {
                door,
                message,
                reason,
            } => write!(
                formatter,
                "{door} could not read message {message}: {reason}; nothing is logged"
            ),
            Reason::DoorNotConnected { door, what } => write!(
                formatter,
                "{door} is not connected: {what} was not done; nothing is logged"
            ),
            Reason::DoorDidNotAnswer {
                door,
                what,
                seconds,
            } => write!(
                formatter,
                "{door} took {what} but did not answer within {seconds} seconds, so it may or may not be done"
            ),
            Reason::NoSuchDoorJob(id) => write!(
                formatter,
                "no door job {id} waits for its result: it was answered already, its caller stopped waiting, or teamd restarted since"
            ),
            Reason::TokenNamesNoDoor => formatter.write_str("the token names no door"),
            Reason::WriterIsTeamd => {
                formatter.write_str("teamd writes its own lines: no caller appends as teamd")
            }
            Reason::EventsPastTheLedger { after, lines } => write!(
                formatter,
                "the ledger has {lines} lines, so there is no line {after} to stream after"
            ),
            Reason::PostRefused(why)
            | Reason::LinkRefused(why)
            | Reason::FetchUnavailable(why)
            | Reason::ConversationRefused(why)
            | Reason::AskRefused(why)
            | Reason::AskNotLogged(why)
            | Reason::AnswerRefused(why)
            | Reason::WordRefused(why)
            | Reason::InboxRefused(why)
            | Reason::OweRefused(why)
            | Reason::FindingsRefused(why)
            | Reason::QueueRefused(why)
            | Reason::MemoryRefused(why) => formatter.write_str(why),
            Reason::DoorFailed { door, what, reason } => {
                write!(formatter, "{door} could not do {what}: {reason}")
            }
        }
    }
}

fn write_last_look(formatter: &mut fmt::Formatter<'_>, socket: &LastLook) -> fmt::Result {
    match socket {
        LastLook::NotRunning => Ok(()),
        LastLook::Teamd(pid) => write!(
            formatter,
            "; a teamd the service does not run answers there (pid {pid})"
        ),
        LastLook::Failed(why) => write!(formatter, "; the last look at its socket: {why}"),
    }
}

struct Short<'a>(&'a str);

impl fmt::Display for Short<'_> {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.0.get(..12).unwrap_or(self.0))
    }
}

pub(crate) struct Age(pub(crate) Option<i64>);

impl fmt::Display for Age {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.0 {
            Some(minutes) if minutes < 0 => write!(
                formatter,
                "{} minutes ahead of this machine's clock",
                minutes.saturating_neg()
            ),
            Some(minutes) => write!(formatter, "{minutes} minutes ago"),
            None => formatter.write_str(" minutes ago"),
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
    fn a_failed_service_notice_is_unavailable_under_its_code() {
        let error = Error::unavailable(Reason::ServiceNotifyFailed {
            cause: "no listener".to_owned(),
        });
        assert_eq!(error.reason.id(), "service_notify_failed");
        assert_eq!(error.exit_code(), 75);
    }

    #[test]
    fn a_service_still_active_after_its_stop_is_unavailable_under_its_code() {
        let error = Error::unavailable(Reason::ServiceStillActive {
            name: "agent-team-teamd".to_owned(),
            pid: Some(4242),
        });
        assert_eq!(error.reason.id(), "service_still_active");
        assert_eq!(error.class, Class::Unavailable);
        assert_eq!(error.exit_code(), 75);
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
                Reason::InvalidAskId("q 1".to_owned()),
                "'q 1' is not an ask's id, which is a letter or digit, then letters, digits, dots, dashes and underscores, or the lone - some old lines carry",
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
                    version: 3,
                },
                "line 3 is schema version 3, newer than this team-model's 2: build the current teamd",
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
                "the ledger's last line is torn at byte 812: nothing is appended until teamd starts again (teamd service stop, then teamd service start), which cuts the line and keeps its bytes",
            ),
            (
                Reason::LedgerUnwritable {
                    action: FileAction::Append,
                    path: PathBuf::from("/r/ledger.jsonl"),
                    cause: "No space left on device (os error 28)".to_owned(),
                },
                "could not append the event to the ledger under its lock: could not append to /r/ledger.jsonl: No space left on device (os error 28)",
            ),
            (
                Reason::NoPlatformAdapter("windows".to_owned()),
                "no platform adapter for windows",
            ),
            (
                Reason::VerbNotGranted {
                    principal: Principal::Door {
                        kind: DoorKind::Discord,
                    },
                    verb: Verb::Append,
                },
                "door-discord may not call append",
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
                Reason::AppendWithoutLease {
                    machine: "laptop".to_owned(),
                    why: NotHolding::Elsewhere {
                        holder: "box".to_owned(),
                    },
                },
                "laptop does not hold the lease: its lease record names box; teamd appends nothing here until team-resume takes the lease on laptop",
            ),
            (
                Reason::AppendWithoutLease {
                    machine: "laptop".to_owned(),
                    why: NotHolding::Released,
                },
                "laptop released the lease: teamd appends nothing here until team-resume, or team lease take, takes it again",
            ),
            (
                Reason::AppendWithoutLease {
                    machine: "laptop".to_owned(),
                    why: NotHolding::Unreadable(PathBuf::from("/s/lease.json")),
                },
                "laptop cannot tell whether it holds the lease: /s/lease.json cannot be read, and teamd appends nothing while it cannot; if its text is damaged, team lease take writes it again, and if the file itself cannot be read, make it readable first",
            ),
            (
                Reason::AppendWithoutLease {
                    machine: "this machine".to_owned(),
                    why: NotHolding::Unnamed,
                },
                "this machine has a lease record and no team name, so teamd cannot tell whether it holds the lease; write its name with: echo <name> > ~/.config/agent-team/machine",
            ),
            (
                Reason::AppendWithoutLease {
                    machine: "laptop".to_owned(),
                    why: NotHolding::NeverTaken,
                },
                "laptop has never taken the lease, and origin holds one: teamd appends nothing here until team-resume takes it",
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
                    program: PathBuf::from("claude"),
                    cause: "No such file or directory (os error 2)".to_owned(),
                },
                "could not start claude: No such file or directory (os error 2)",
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
                Reason::ServiceNotifyFailed {
                    cause: "Connection refused (os error 111)".to_owned(),
                },
                "could not notify the service manager: Connection refused (os error 111)",
            ),
            (
                Reason::ServiceStillActive {
                    name: "agent-team-teamd".to_owned(),
                    pid: Some(4242),
                },
                "agent-team-teamd is still active after its stop (pid 4242)",
            ),
            (
                Reason::ServiceStillActive {
                    name: "agent-team-teamd".to_owned(),
                    pid: None,
                },
                "agent-team-teamd is still active after its stop",
            ),
            (
                Reason::TeamdEndedAtStart {
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::NotRunning,
                },
                "teamd ended before it served its socket; its log is in /h/state/teamd",
            ),
            (
                Reason::TeamdEndedAtStart {
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::Teamd(17),
                },
                "teamd ended before it served its socket; its log is in /h/state/teamd; a teamd the service does not run answers there (pid 17)",
            ),
            (
                Reason::TeamdServesLate {
                    seconds: 90,
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::NotRunning,
                },
                "teamd did not serve its socket within 90 s; its log is in /h/state/teamd",
            ),
            (
                Reason::TeamdServesLate {
                    seconds: 90,
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::Failed("no answer".to_owned()),
                },
                "teamd did not serve its socket within 90 s; its log is in /h/state/teamd; the last look at its socket: no answer",
            ),
            (
                Reason::TeamdServesLate {
                    seconds: 90,
                    log: PathBuf::from("/h/state/teamd"),
                    socket: LastLook::Teamd(17),
                },
                "teamd did not serve its socket within 90 s; its log is in /h/state/teamd; a teamd the service does not run answers there (pid 17)",
            ),
            (
                Reason::ServiceBinaryMissing {
                    binary: "door-discord".to_owned(),
                    checkout: PathBuf::from("/home/you/agent-team"),
                },
                "target/release/door-discord is not built; run cargo build --release --locked --bin door-discord in /home/you/agent-team",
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
                Reason::ReportIdTaken("20261202T213300Z-0a1b2c".to_owned()),
                "report id 20261202T213300Z-0a1b2c is another report's in the ledger",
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
            (
                Reason::LeaseMalformed {
                    tip: "0123456789abcdef".to_owned(),
                },
                "origin's lease branch at 0123456789ab holds no lease: lease.json is missing or malformed",
            ),
            (
                Reason::LeaseHeld {
                    holder: "mac".to_owned(),
                    epoch: 4,
                    stale: false,
                    age_minutes: Some(3),
                    unchanged_minutes: 2,
                    accepting: false,
                },
                "the lease is held by mac (epoch 4), fresh: renewed 3 minutes ago, seen unchanged here for 2 minutes; release it there first (team lease release, or a handoff), or steal it with team lease take --steal in your own terminal",
            ),
            (
                Reason::LeaseHeld {
                    holder: "mac".to_owned(),
                    epoch: 4,
                    stale: true,
                    age_minutes: Some(90),
                    unchanged_minutes: 75,
                    accepting: true,
                },
                "the lease is held by mac (epoch 4), stale: renewed 90 minutes ago, seen unchanged here for 75 minutes; release it there first (team lease release, or a handoff), or steal it with team lease take --steal --accept-ledger in your own terminal",
            ),
            (
                Reason::StealMistyped {
                    typed: "mca".to_owned(),
                    holder: "mac".to_owned(),
                },
                "'mca' is not the holder's name, mac; nothing stolen",
            ),
            (
                Reason::StealNoTerminal("not a tty".to_owned()),
                "no terminal to confirm the steal on (not a tty); steal only from your own terminal",
            ),
            (
                Reason::AcceptNoTerminal("/dev/tty".to_owned()),
                "no terminal to confirm the ledger on (/dev/tty); accept it only from your own terminal",
            ),
            (
                Reason::AssistantRefused("runs no team lease take".to_owned()),
                "an assistant session runs no team lease take: that is the coordinator's; send it your message",
            ),
            (
                Reason::LeaseUnconfirmed("no teamd serves /h".to_owned()),
                "no teamd serves /h; showing the last known lease, unconfirmed",
            ),
            (
                Reason::LeaseNoRemote(PathBuf::from("/h")),
                "the team home /h has no git remote origin, where the lease lives",
            ),
            (
                Reason::LeaseFenced {
                    machine: "arch".to_owned(),
                    why: "fenced since 2026-12-01T00:00:00Z".to_owned(),
                },
                "arch is fenced since 2026-12-01T00:00:00Z; team lease take clears it",
            ),
            (
                Reason::LeaseReleased {
                    holder: None,
                    epoch: 2,
                },
                "the lease is released (last held by nobody, epoch 2); take it with team lease take",
            ),
            (
                Reason::LeaseHeldElsewhere {
                    machine: "arch".to_owned(),
                    holder: "mac".to_owned(),
                    epoch: 5,
                    age_minutes: None,
                    was_mine: true,
                },
                "arch no longer holds the lease: mac holds it (epoch 5, renewed  minutes ago)",
            ),
            (
                Reason::LeaseUnrecorded {
                    machine: "arch".to_owned(),
                    epoch: 5,
                },
                "the lease names arch at epoch 5, but this machine has no record of taking it; run team lease take to take it again",
            ),
            (
                Reason::LeaseEpochUnwritten {
                    machine: "arch".to_owned(),
                    epoch: 5,
                    written: 4,
                },
                "the lease names arch at epoch 5, but this machine last wrote epoch 4; run team lease take to take it again",
            ),
            (
                Reason::LeaseLostFenced {
                    machine: "arch".to_owned(),
                    seen: "mac holds it (epoch 6)".to_owned(),
                    outcome: "no team session was live".to_owned(),
                },
                "arch no longer holds the lease: mac holds it (epoch 6); fenced arch: no team session was live; team lease take clears the fence",
            ),
            (
                Reason::AnchorNotExtended {
                    commit: "fedcba9876543210".to_owned(),
                    line: 12,
                },
                "the ledger at fedcba987654 does not extend the lease's anchor, line 12",
            ),
            (
                Reason::LedgerNotExtending {
                    anchor: Anchor {
                        lines: 3,
                        head: "aaaaaaaaaaaaaaaa".to_owned(),
                    },
                    ledger: Anchor {
                        lines: 2,
                        head: "bbbbbbbbbbbbbbbb".to_owned(),
                    },
                    stealing: false,
                },
                "the team home's ledger does not extend the lease's anchor (line 3, head aaaaaaaaaaaa): it has 2 lines, the last with head bbbbbbbbbbbb; pull the team home, or pass it with team lease take --accept-ledger on Daniel's terminal",
            ),
            (
                Reason::LedgerNotExtending {
                    anchor: Anchor {
                        lines: 3,
                        head: "aaaaaaaaaaaaaaaa".to_owned(),
                    },
                    ledger: Anchor {
                        lines: 2,
                        head: "bbbbbbbbbbbbbbbb".to_owned(),
                    },
                    stealing: true,
                },
                "the team home's ledger does not extend the lease's anchor (line 3, head aaaaaaaaaaaa): it has 2 lines, the last with head bbbbbbbbbbbb; pull the team home, or pass it with team lease take --steal --accept-ledger on Daniel's terminal",
            ),
            (
                Reason::AcceptLedgerMiscount {
                    typed: "40".to_owned(),
                    lines: 41,
                },
                "'40' is not the ledger's line count, 41; nothing taken",
            ),
            (
                Reason::GithubUnreachable {
                    reason: "git fetch timed out".to_owned(),
                    what: "nothing changed".to_owned(),
                },
                "GitHub is unreachable (git fetch timed out); nothing changed",
            ),
            (
                Reason::LeaseMoved {
                    attempts: 10,
                    last: "stale info".to_owned(),
                },
                "the lease moved under each of 10 attempts (last: stale info); nothing changed",
            ),
            (
                Reason::LeaseLockHeld {
                    path: PathBuf::from("/state/lease.lock"),
                    wait: Duration::from_secs(120),
                },
                "another lease command has held /state/lease.lock for 120s; try again",
            ),
            (
                Reason::LeaseRefusalFenced {
                    machine: "arch".to_owned(),
                    why: "fenced since 2026-12-01T00:00:00Z".to_owned(),
                    does: "pushes nothing; commit locally and stop.".to_owned(),
                },
                "arch is fenced since 2026-12-01T00:00:00Z: a fenced machine pushes nothing; commit locally and stop.",
            ),
            (
                Reason::LeaseRefusalLost {
                    machine: "arch".to_owned(),
                    holder: "mac".to_owned(),
                    state: "held".to_owned(),
                    epoch: 7,
                    does: "archives no thread; the coordinator on the holder does.".to_owned(),
                },
                "arch no longer holds the lease: origin names mac (held, epoch 7): a machine that lost the lease archives no thread; the coordinator on the holder does.",
            ),
            (
                Reason::LeaseRefusalUnread {
                    machine: "arch".to_owned(),
                    cause: "this machine has no team name".to_owned(),
                    does: "archives no thread; the coordinator on the holder does.".to_owned(),
                    remedy: "Name this machine in ~/.config/agent-team/machine, then try again."
                        .to_owned(),
                },
                "arch cannot tell whether it still holds the lease (this machine has no team name), and until it can it archives no thread; the coordinator on the holder does. Name this machine in ~/.config/agent-team/machine, then try again.",
            ),
            (
                Reason::OfflineHold {
                    clock: "09:15".to_owned(),
                    assistant: false,
                },
                "GitHub is unreachable (since 09:15); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait.",
            ),
            (
                Reason::GuardHomeless {
                    machine: "arch".to_owned(),
                    homeless: "the team home is missing".to_owned(),
                },
                "team guard fence cannot tell whether arch holds the lease, since the team home is missing; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.",
            ),
            (
                Reason::GuardLeaseUnread {
                    machine: "arch".to_owned(),
                    cause: "origin did not answer".to_owned(),
                    blocked: false,
                },
                "team guard fence cannot read the lease (origin did not answer), so it cannot tell whether arch still holds it; a guard that cannot decide refuses, so wait for GitHub to answer and do not reach it another way.",
            ),
            (
                Reason::UnknownLaunchRole("coordinator".to_owned()),
                "'coordinator' is not a launch's role: planner, builder, reviewer, ops or topic",
            ),
            (
                Reason::PathNotAbsolute {
                    option: "--worktree".to_owned(),
                    path: PathBuf::from("work/tree"),
                },
                "--worktree names work/tree, which is not an absolute path",
            ),
            (
                Reason::WorktreeNotADirectory(PathBuf::from("/work/tree")),
                "the worktree /work/tree is not a directory",
            ),
            (
                Reason::SplitOutsideWindow {
                    split: "2026-12-01T00:00:00Z".to_owned(),
                    since: Some("2026-12-02T00:00:00Z".to_owned()),
                    until: "2026-12-03T00:00:00Z".to_owned(),
                },
                "the split 2026-12-01T00:00:00Z is not strictly between --since 2026-12-02T00:00:00Z and --until 2026-12-03T00:00:00Z",
            ),
            (
                Reason::SplitOutsideWindow {
                    split: "2026-12-04T00:00:00Z".to_owned(),
                    since: None,
                    until: "2026-12-03T00:00:00Z".to_owned(),
                },
                "the split 2026-12-04T00:00:00Z is not before --until 2026-12-03T00:00:00Z",
            ),
            (
                Reason::InvalidProposalId("x".to_owned()),
                "'x' is not a proposal id, which is letters, digits, dots, underscores and dashes, starts with a letter or digit and does not end in .md",
            ),
            (
                Reason::InvalidFindingId("x".to_owned()),
                "'x' is not a finding id, which looks like <task>/<its review's time>/<its number>",
            ),
            (
                Reason::InvalidBodyHash("x".to_owned()),
                "'x' is not a body's sha256, which is 64 lowercase hex digits",
            ),
            (
                Reason::ProposalNeverProposed("a-slug".to_owned()),
                "proposal a-slug was never proposed",
            ),
            (
                Reason::ProposalProposedAlready("a-slug".to_owned()),
                "proposal a-slug was proposed already; its id is taken for good",
            ),
            (
                Reason::ProposalNotApproved("a-slug".to_owned()),
                "proposal a-slug is not approved, so no task may open it",
            ),
            (
                Reason::ProposalApprovedAlready("a-slug".to_owned()),
                "proposal a-slug is approved already",
            ),
            (
                Reason::ProposalOpenedAlready("a-slug".to_owned()),
                "proposal a-slug is opened already: a task builds it",
            ),
            (
                Reason::ProposalDroppedAlready("a-slug".to_owned()),
                "proposal a-slug was dropped",
            ),
            (
                Reason::ProposalExpiredAlready("a-slug".to_owned()),
                "proposal a-slug has expired",
            ),
            (
                Reason::FindingNeverRecorded("T1/2026-12-10T09:30:00Z/3".to_owned()),
                "finding T1/2026-12-10T09:30:00Z/3 was never recorded",
            ),
            (
                Reason::FindingRecordedAlready("T1/2026-12-10T09:30:00Z/3".to_owned()),
                "finding T1/2026-12-10T09:30:00Z/3 is recorded already",
            ),
            (
                Reason::FindingTriagedAlready("T1/2026-12-10T09:30:00Z/3".to_owned()),
                "finding T1/2026-12-10T09:30:00Z/3 has its fate already",
            ),
            (
                Reason::FindingExpiredAlready("T1/2026-12-10T09:30:00Z/3".to_owned()),
                "finding T1/2026-12-10T09:30:00Z/3 has expired",
            ),
            (
                Reason::FindingWentBack("T1/2026-12-10T09:30:00Z/3".to_owned()),
                "finding T1/2026-12-10T09:30:00Z/3 was sent back to the builder, so it waits on no triage",
            ),
            (
                Reason::InvalidItemId("request/T1".to_owned()),
                "'request/T1' is not an item id, which looks like request/<task>/<ask id>/<asked's time>, request/<task or team>/<6 hex>, request/pr/<PR url>, request/interview/<task>/<conversation>, request/topic/<task>/<conversation>, request/walk/<task>/<walk's start>, any of the last four followed by /<time it opened again>, notice/<source> or notice/<source>/<key>",
            ),
            (
                Reason::InvalidWordId("held/T1/2".to_owned()),
                "'held/T1/2' is not a word id, which looks like <the word's kind>/<task>/<its message id>",
            ),
            (
                Reason::ItemNeverOpened("notice/ci".to_owned()),
                "item notice/ci was never opened",
            ),
            (
                Reason::ItemOpenedAlready("notice/ci".to_owned()),
                "item notice/ci was opened already",
            ),
            (
                Reason::ItemNotSurfaced("notice/ci".to_owned()),
                "item notice/ci was never surfaced, so it cannot be reminded",
            ),
            (
                Reason::ItemAnsweredAlready("notice/ci".to_owned()),
                "item notice/ci is answered already",
            ),
            (
                Reason::ItemExpiredAlready("notice/ci".to_owned()),
                "item notice/ci has expired",
            ),
            (
                Reason::ItemClosedAlready("notice/ci".to_owned()),
                "item notice/ci is closed",
            ),
            (
                Reason::NoticeRefused("no text".to_owned()),
                "team notice judge refused: no text",
            ),
            (
                Reason::NotLeaseHolder {
                    machine: "laptop".to_owned(),
                    does: "checks no production; the holder's teamd checks it.".to_owned(),
                },
                "laptop does not hold the lease: a machine that does not hold it checks no production; the holder's teamd checks it.",
            ),
            (
                Reason::UptimeUnread("bin/team-project exited 1".to_owned()),
                "the production checks cannot be read: bin/team-project exited 1",
            ),
            (
                Reason::NoticeSourceUnknown("disk".to_owned()),
                "'disk' is no notice source: a source is one of health, offline, login-refused, quota, github or tmp, which team notice judge takes, or teamd's own uptime, door and word",
            ),
            (
                Reason::WordNeverLogged("resumed/T1/2".to_owned()),
                "word resumed/T1/2 was never logged",
            ),
            (
                Reason::WordLoggedAlready("resumed/T1/2".to_owned()),
                "word resumed/T1/2 was logged already",
            ),
            (
                Reason::WordDeferredAlready("resumed/T1/2".to_owned()),
                "word resumed/T1/2 is deferred already",
            ),
            (
                Reason::WordNotDeferred("resumed/T1/2".to_owned()),
                "word resumed/T1/2 is not deferred, so there is nothing to confirm",
            ),
            (
                Reason::WordVoidedAlready("resumed/T1/2".to_owned()),
                "word resumed/T1/2 is void",
            ),
            (
                Reason::WordNotFound {
                    message: "2".to_owned(),
                    places: "the task's conversation or #coordinator".to_owned(),
                },
                "message 2 is not in the task's conversation or #coordinator",
            ),
            (
                Reason::WordNotDaniels {
                    message: "2".to_owned(),
                    author: "bot (7)".to_owned(),
                },
                "message 2 is not Daniel's: its author is bot (7)",
            ),
            (Reason::WordDeleted("2".to_owned()), "message 2 was deleted"),
            (
                Reason::WordEdited("2".to_owned()),
                "message 2 was edited, so it is not the text Daniel sent; ask for the word again in a new message",
            ),
            (
                Reason::WordBeforeBound {
                    message: "2".to_owned(),
                    what: "the asked plan at 2026-12-07T10:00:00Z".to_owned(),
                },
                "message 2 was sent before the asked plan at 2026-12-07T10:00:00Z",
            ),
            (
                Reason::WordOutOfPlace {
                    message: "2".to_owned(),
                    place: "conversation 9 (another channel)".to_owned(),
                    kind: "a merge word".to_owned(),
                    places: "#coordinator".to_owned(),
                },
                "message 2 is in conversation 9 (another channel), and a merge word counts only in #coordinator",
            ),
            (
                Reason::WordHasNoText("2".to_owned()),
                "message 2 has no text",
            ),
            (
                Reason::WordUnreadable {
                    door: "door-discord".to_owned(),
                    message: "2".to_owned(),
                    reason: "Discord answered 503".to_owned(),
                },
                "door-discord could not read message 2: Discord answered 503; nothing is logged",
            ),
            (
                Reason::DoorNotConnected {
                    door: DoorKind::Discord,
                    what: "the read of message 2".to_owned(),
                },
                "door-discord is not connected: the read of message 2 was not done; nothing is logged",
            ),
            (
                Reason::DoorDidNotAnswer {
                    door: DoorKind::Discord,
                    what: "the post to T1's conversation".to_owned(),
                    seconds: 30,
                },
                "door-discord took the post to T1's conversation but did not answer within 30 seconds, so it may or may not be done",
            ),
            (
                Reason::NoSuchDoorJob("job-0a1b2c3d4e5f60718293a4b5c6d7e8f9".to_owned()),
                "no door job job-0a1b2c3d4e5f60718293a4b5c6d7e8f9 waits for its result: it was answered already, its caller stopped waiting, or teamd restarted since",
            ),
            (Reason::TokenNamesNoDoor, "the token names no door"),
            (
                Reason::WriterIsTeamd,
                "teamd writes its own lines: no caller appends as teamd",
            ),
            (
                Reason::EventsPastTheLedger { after: 9, lines: 4 },
                "the ledger has 4 lines, so there is no line 9 to stream after",
            ),
            (
                Reason::PostRefused("nothing to post: /t/post is blank".to_owned()),
                "nothing to post: /t/post is blank",
            ),
            (
                Reason::InboxRefused(
                    "waiting.json cannot be read: its schema is not team-waiting/1".to_owned(),
                ),
                "waiting.json cannot be read: its schema is not team-waiting/1",
            ),
            (
                Reason::MemoryRefused(
                    "memory/proj/one.md is there already: drop the memory or rename it".to_owned(),
                ),
                "memory/proj/one.md is there already: drop the memory or rename it",
            ),
            (
                Reason::LinkRefused("example.org has nothing public at this link (404)".to_owned()),
                "example.org has nothing public at this link (404)",
            ),
            (
                Reason::FetchUnavailable("example.org took longer than 60 seconds".to_owned()),
                "example.org took longer than 60 seconds",
            ),
            (
                Reason::ConversationRefused("T7 has no interview conversation".to_owned()),
                "T7 has no interview conversation",
            ),
            (
                Reason::AskRefused(
                    "T7 is a topic: its questions are its own, in its thread".to_owned(),
                ),
                "T7 is a topic: its questions are its own, in its thread",
            ),
            (
                Reason::AskNotLogged(
                    "the question was not posted, so nothing is logged".to_owned(),
                ),
                "the question was not posted, so nothing is logged",
            ),
            (
                Reason::AnswerRefused("T7 never asked port; it has asked nothing".to_owned()),
                "T7 never asked port; it has asked nothing",
            ),
            (
                Reason::WordRefused(
                    "a merge word counts only in #coordinator, so no --place names another place for it".to_owned(),
                ),
                "a merge word counts only in #coordinator, so no --place names another place for it",
            ),
            (
                Reason::DoorFailed {
                    door: DoorKind::Discord,
                    what: "the post to T1's thread".to_owned(),
                    reason: "Discord answered 403; nothing was posted".to_owned(),
                },
                "door-discord could not do the post to T1's thread: Discord answered 403; nothing was posted",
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
