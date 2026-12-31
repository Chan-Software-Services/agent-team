use std::fmt;

use serde::de::IntoDeserializer;
use serde::de::value::{Error as NameUnread, StrDeserializer};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Number, Value};

use crate::contract::FieldType;
use crate::ids::{BodyHash, DoorRef, FindingId, ItemId, ProposalId, TaskId, Ts, WordId, digits};
use crate::lifecycle::TABLE;
use crate::role::Role;
use crate::setting::MachineSetting;

mod line;
mod reported;
mod required;

pub use line::{NewEvent, compact};
pub use reported::{GatePairs, ReportEvent, ReportStamp, Reported};

pub trait WireField {
    const FIELD_TYPE: FieldType;
    const OPTIONAL: bool = false;

    fn absent(&self) -> bool {
        false
    }
}

impl WireField for String {
    const FIELD_TYPE: FieldType = FieldType::String;
}

impl WireField for Number {
    const FIELD_TYPE: FieldType = FieldType::Number;
}

impl WireField for Vec<Value> {
    const FIELD_TYPE: FieldType = FieldType::Array;
}

impl WireField for Vec<DoorRef> {
    const FIELD_TYPE: FieldType = FieldType::Array;
}

impl WireField for Vec<u64> {
    const FIELD_TYPE: FieldType = FieldType::Numbers;
}

impl WireField for Vec<InboxShown> {
    const FIELD_TYPE: FieldType = FieldType::Array;
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InboxShown {
    pub number: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item: Option<ItemId>,
    pub line: String,
}

impl WireField for Map<String, Value> {
    const FIELD_TYPE: FieldType = FieldType::Object;
}

impl WireField for bool {
    const FIELD_TYPE: FieldType = FieldType::Boolean;
}

impl WireField for DoorRef {
    const FIELD_TYPE: FieldType = FieldType::Id;
}

impl WireField for ItemId {
    const FIELD_TYPE: FieldType = FieldType::String;
}

impl WireField for WordId {
    const FIELD_TYPE: FieldType = FieldType::String;
}

impl WireField for ProposalId {
    const FIELD_TYPE: FieldType = FieldType::String;
}

impl WireField for FindingId {
    const FIELD_TYPE: FieldType = FieldType::String;
}

impl WireField for BodyHash {
    const FIELD_TYPE: FieldType = FieldType::String;
}

impl WireField for Vec<String> {
    const FIELD_TYPE: FieldType = FieldType::Array;
}

impl WireField for Vec<TaskId> {
    const FIELD_TYPE: FieldType = FieldType::Array;
}

impl WireField for Vec<ProposalId> {
    const FIELD_TYPE: FieldType = FieldType::Array;
}

impl WireField for Digits {
    const FIELD_TYPE: FieldType = FieldType::Digits;
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct ReportKind(pub String);

impl WireField for ReportKind {
    const FIELD_TYPE: FieldType = FieldType::OneOf(&crate::report::KINDS);
}

impl<T: WireField> WireField for Option<T> {
    const FIELD_TYPE: FieldType = T::FIELD_TYPE;
    const OPTIONAL: bool = true;

    fn absent(&self) -> bool {
        self.is_none()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct Digits(String);

impl Digits {
    pub fn new(text: impl Into<String>) -> Result<Self, DigitsError> {
        let text = text.into();
        if digits(&text) {
            Ok(Self(text))
        } else {
            Err(DigitsError(text))
        }
    }

    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for Digits {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

impl TryFrom<String> for Digits {
    type Error = DigitsError;

    fn try_from(text: String) -> Result<Self, DigitsError> {
        Self::new(text)
    }
}

impl From<Digits> for String {
    fn from(digits: Digits) -> String {
        digits.0
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DigitsError(String);

impl fmt::Display for DigitsError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            formatter,
            "'{}' is not a whole number written in digits",
            self.0
        )
    }
}

impl std::error::Error for DigitsError {}

macro_rules! one_of {
    ($($name:ident { $($variant:ident = $wire:literal),+ $(,)? }),+ $(,)?) => {
        $(
            #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
            pub enum $name {
                $(
                    #[serde(rename = $wire)]
                    $variant,
                )+
            }

            impl $name {
                pub const CHOICES: &[&str] = &[$($wire),+];

                #[must_use]
                pub fn as_str(self) -> &'static str {
                    match self {
                        $($name::$variant => $wire,)+
                    }
                }
            }

            impl WireField for $name {
                const FIELD_TYPE: FieldType = FieldType::OneOf(Self::CHOICES);
            }
        )+
    };
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum ProposalSize {
    #[serde(rename = "S")]
    Small,
    #[serde(rename = "M")]
    Medium,
    #[serde(rename = "L")]
    Large,
}

impl ProposalSize {
    pub const CHOICES: &[&str] = &["S", "M", "L"];

    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            ProposalSize::Small => "S",
            ProposalSize::Medium => "M",
            ProposalSize::Large => "L",
        }
    }

    #[must_use]
    pub fn from_name(name: &str) -> Option<ProposalSize> {
        [
            ProposalSize::Small,
            ProposalSize::Medium,
            ProposalSize::Large,
        ]
        .into_iter()
        .find(|size| size.as_str() == name)
    }
}

impl WireField for ProposalSize {
    const FIELD_TYPE: FieldType = FieldType::OneOf(Self::CHOICES);
}

#[must_use]
pub fn proposal_paths() -> Vec<&'static str> {
    TABLE.proposal_paths()
}

pub type FieldSpec = (&'static str, FieldType, bool);

macro_rules! events {
    ($($variant:ident = $kind:literal { $($field:ident : $type:ty = $wire:literal),* $(,)? }),+ $(,)?) => {
        $(
            #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
            pub struct $variant {
                $(
                    #[serde(rename = $wire, skip_serializing_if = "WireField::absent")]
                    pub $field: $type,
                )*
            }

            impl $variant {
                pub const KIND: &str = $kind;
                pub const FIELDS: &[FieldSpec] = &[
                    $(($wire, <$type as WireField>::FIELD_TYPE, <$type as WireField>::OPTIONAL),)*
                ];
            }

            impl From<$variant> for EventKind {
                fn from(fields: $variant) -> EventKind {
                    EventKind::$variant(Box::new(fields))
                }
            }
        )+

        #[derive(Debug, Clone, PartialEq)]
        pub enum EventKind {
            $($variant(Box<$variant>),)+
            Legacy(LegacyKind),
        }

        pub const KINDS: &[(&str, &str, &[FieldSpec])] = &[$(($kind, stringify!($variant), $variant::FIELDS),)+];

        impl EventKind {
            #[must_use]
            pub fn kind(&self) -> &str {
                match self {
                    $(EventKind::$variant(_) => $kind,)+
                    EventKind::Legacy(kind) => kind.as_str(),
                }
            }

            #[must_use]
            pub fn variant(&self) -> &'static str {
                match self {
                    $(EventKind::$variant(_) => stringify!($variant),)+
                    EventKind::Legacy(_) => "Legacy",
                }
            }

            pub fn read(kind: &str, line: &Value) -> Result<EventKind, EventUnread> {
                match kind {
                    $($kind => $variant::deserialize(line)
                        .map(|fields| EventKind::$variant(Box::new(fields)))
                        .map_err(|error| EventUnread::Fields { kind: $kind, error }),)+
                    other => Err(EventUnread::UnknownKind { kind: other.to_owned() }),
                }
            }

            pub fn fields(&self) -> Result<Value, serde_json::Error> {
                match self {
                    $(EventKind::$variant(fields) => serde_json::to_value(fields),)+
                    EventKind::Legacy(_) => Ok(Value::Object(Map::new())),
                }
            }
        }
    };
}

#[derive(Debug)]
pub enum EventUnread {
    UnknownKind {
        kind: String,
    },
    Fields {
        kind: &'static str,
        error: serde_json::Error,
    },
}

impl fmt::Display for EventUnread {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            EventUnread::UnknownKind { kind } => write!(out, "unknown event kind '{kind}'"),
            EventUnread::Fields { kind, error } => write!(out, "a {kind}: {error}"),
        }
    }
}

impl std::error::Error for EventUnread {}

impl LegacyKind {
    #[must_use]
    pub fn from_name(name: &str) -> Option<LegacyKind> {
        let name: StrDeserializer<'_, NameUnread> = name.into_deserializer();
        LegacyKind::deserialize(name).ok()
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Event {
    pub ts: Ts,
    pub task: TaskId,
    pub writer: Recorded<String>,
    pub kind: EventKind,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Recorded<T> {
    Known(T),
    NotRecorded,
}

impl<T: fmt::Display> fmt::Display for Recorded<T> {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Recorded::Known(fact) => fact.fmt(out),
            Recorded::NotRecorded => out.write_str("not recorded"),
        }
    }
}

pub const LEGACY_GAPS: &[(&str, &str)] = &[
    ("closed", "returned"),
    ("closed", "kept"),
    ("closed", "archive"),
    ("merged", "head"),
    ("history-rewritten", "old_head"),
    ("history-rewritten", "branch"),
];

one_of! {
    LegacyKind {
        PlanReady = "plan-ready",
        TicketPartial = "ticket-partial",
    },
    LaunchModelFrom {
        Task = "task",
        Launch = "launch",
        Config = "config",
        Registry = "registry",
        Settings = "settings",
        Default = "default",
    },
    LaunchEffortFrom {
        Config = "config",
        Settings = "settings",
        Default = "default",
    },
    MergedApproval {
        Head = "head",
        Default = "default",
        Plan = "plan",
        Standing = "standing",
    },
    MergeWordRefusedWord {
        Default = "default",
        Carried = "carried",
    },
    BuilderSetup {
        Sonnet = "sonnet",
        Opus = "opus",
        Lead = "lead",
    },
    TrialAct {
        Started = "started",
        Dropped = "dropped",
        Extended = "extended",
        Ended = "ended",
        Cause = "cause",
    },
    TrialUnmarkedChecks {
        Passed = "passed",
        Pending = "pending",
        Failed = "failed",
        Unknown = "unknown",
    },
    HandoffKind {
        Task = "task",
        Decision = "decision",
        Research = "research",
        Note = "note",
        Walkthrough = "walkthrough",
        Spike = "spike",
    },
    HandoffFrom {
        Assistant = "assistant",
        Coordinator = "coordinator",
    },
    HandoffState {
        Sent = "sent",
        Answered = "answered",
    },
    PlanApprovedBy {
        Daniel = "Daniel",
        Coordinator = "coordinator",
    },
    PausedCause {
        Worker = "worker",
        Room = "room",
        Stow = "stow",
        CoordinatorHold = "coordinator-hold",
        Offline = "offline",
        Limit = "limit",
        Machine = "machine",
        Shutdown = "shutdown",
    },
    BlockedCause {
        Task = "task",
        Worker = "worker",
        Denial = "denial",
    },
    ProposalKind {
        Work = "work",
        ReviewNotes = "review-notes",
        Redesign = "redesign",
        Fact = "fact",
        Rule = "rule",
    },
    ProposalApprovedBy {
        Daniel = "daniel",
        Coordinator = "coordinator",
        Rule = "rule",
        Import = "import",
    },
    FindingNote {
        Change = "change",
        Before = "before",
    },
    FindingFate {
        Patch = "patch",
        Design = "design",
        Drop = "drop",
    },
    ConsultOutcome {
        Recorded = "recorded",
        Refused = "refused",
    },
    ConsultMode {
        Choose = "choose",
        Audit = "audit",
        Unknown = "unknown",
    },
    ConsultMargin {
        Clear = "clear",
        Close = "close",
    },
    ConsultStronger {
        Claim = "claim",
        Negation = "negation",
        Neither = "neither",
    },
    PreferenceState {
        Proposed = "proposed",
        Set = "set",
        Dropped = "dropped",
        Retired = "retired",
    },
    PreferenceTopic {
        Design = "design",
        Code = "code",
        Testing = "testing",
        Writing = "writing",
        Ui = "ui",
        Process = "process",
        Asking = "asking",
        ToolsAndCost = "tools-and-cost",
        Safety = "safety",
    },
    SettingState {
        Good = "good",
        Broken = "broken",
        Repaired = "repaired",
    },
    SettingSettled {
        First = "first",
        Answer = "answer",
        Back = "back",
    },
    SettingWhy {
        NoGood = "no-good",
        Refused = "refused",
        Twice = "twice",
        Failed = "failed",
        CopyLost = "copy-lost",
        Unread = "unread",
        Still = "still",
    },
    HeldCause {
        DanielHold = "daniel-hold",
    },
    WaitingCause {
        Ask = "ask",
        Daniel = "daniel",
        Outside = "outside",
    },
    ReviewVerdict {
        Pass = "pass",
        Findings = "findings",
    },
    GateRunOutcome {
        Pushed = "pushed",
        Red = "red",
        Aborted = "aborted",
        StoppedGreen = "stopped-green",
    },
    GateRunCause {
        Review = "review",
        Notes = "notes",
        GateFinding = "gate-finding",
        Load = "load",
        Tooling = "tooling",
        BaseMerge = "base-merge",
        Other = "other",
    },
    CiOutcome {
        Passed = "passed",
        Failed = "failed",
        Infrastructure = "infrastructure",
        Pending = "pending",
        Conflict = "conflict",
    },
    StowingCause {
        Level = "level",
        Handoff = "handoff",
    },
    StowedCause {
        Level = "level",
        Handoff = "handoff",
    },
    StowStep {
        Stacks = "stacks",
        Sessions = "sessions",
    },
    RulingOn {
        Question = "question",
        Plan = "plan",
        PastAsk = "past-ask",
        Other = "other",
    },
    RulingLevel {
        Trivial = "trivial",
        Minor = "minor",
        Major = "major",
    },
    WalkState {
        On = "on",
        Off = "off",
    },
    WalkConversationKind {
        Interview = "interview",
    },
    AttachmentPostedConversationKind {
        Interview = "interview",
        Task = "task",
    },
    AttachmentRetractedConversationKind {
        Interview = "interview",
    },
    EffectSettledOutcome {
        Done = "done",
        Failed = "failed",
    },
    ItemOpenedKind {
        Request = "request",
        Notice = "notice",
        Todo = "todo",
    },
    ItemOpenedOwes {
        Daniel = "daniel",
        Coordinator = "coordinator",
        Assistant = "assistant",
    },
    ItemOpenedWaits {
        Daniel = "daniel",
        Coordinator = "coordinator",
        Assistant = "assistant",
        Team = "team",
    },
    ItemSurfacedPlace {
        Conversation = "conversation",
        Coordinator = "coordinator",
        Assistant = "assistant",
        Inbox = "inbox",
        Digest = "digest",
    },
    ItemClosedReason {
        Answered = "answered",
        Settled = "settled",
        Done = "done",
        Ended = "ended",
        Expired = "expired",
        Superseded = "superseded",
        Dropped = "dropped",
    },
    InboxPostedPlace {
        Coordinator = "coordinator",
        Assistant = "assistant",
    },
    WordVoidedReason {
        Edited = "edited",
        Deleted = "deleted",
        NotDaniels = "not-daniels",
        Moved = "moved",
    },
}

events! {
    Opened = "opened" {
        project: String = "project",
        path: String = "path",
        r#type: String = "type",
        title: String = "title",
        branch: String = "branch",
        base: String = "base",
        base_sha: String = "base_sha",
        worktree: String = "worktree",
        story: Option<String> = "story",
        builder_model: Option<String> = "builder_model",
        builder_setup: Option<BuilderSetup> = "builder_setup",
        caused_by: Option<String> = "caused_by",
        message: Option<DoorRef> = "message",
        channel: Option<DoorRef> = "channel",
        note: Option<String> = "note",
    },
    WorktreeAdded = "worktree-added" {
        project: String = "project",
        branch: String = "branch",
        base: String = "base",
        base_sha: String = "base_sha",
        worktree: String = "worktree",
        ticket: Option<String> = "ticket",
        note: Option<String> = "note",
    },
    Conversation = "conversation" {
        conversation: DoorRef = "conversation",
        note: Option<String> = "note",
    },
    InterviewConversation = "interview-conversation" {
        conversation: DoorRef = "conversation",
        note: Option<String> = "note",
    },
    Launch = "launch" {
        role: Role = "role",
        session: String = "session",
        worktree: String = "worktree",
        toolkits: Vec<Value> = "toolkits",
        project: Option<String> = "project",
        branch: Option<String> = "branch",
        machine: Option<String> = "machine",
        category: Option<String> = "category",
        model: Option<String> = "model",
        model_from: Option<LaunchModelFrom> = "model_from",
        effort: Option<String> = "effort",
        effort_from: Option<LaunchEffortFrom> = "effort_from",
        subagent_model: Option<String> = "subagent_model",
        subagent_effort: Option<String> = "subagent_effort",
        request: Option<String> = "request",
        message: Option<DoorRef> = "message",
        brief: Option<String> = "brief",
        template: Option<String> = "template",
        admission: Option<String> = "admission",
        past_ask: Option<Vec<Value>> = "past_ask",
        ticket: Option<String> = "ticket",
        autocompact: Option<String> = "autocompact",
        autocompact_arm: Option<String> = "autocompact_arm",
        rescue: Option<bool> = "rescue",
        tickets: Option<Number> = "tickets",
        note: Option<String> = "note",
    },
    WorktreeReturned = "worktree-returned" {
        project: String = "project",
        worktree: String = "worktree",
        branch: Option<String> = "branch",
        ticket: Option<String> = "ticket",
        note: Option<String> = "note",
    },
    Closed = "closed" {
        archive: Option<Vec<Value>> = "archive",
        returned: Option<Vec<Value>> = "returned",
        kept: Option<Vec<Value>> = "kept",
        conversations: Option<Vec<Value>> = "conversations",
        note: Option<String> = "note",
    },
    Merged = "merged" {
        pr: Number = "pr",
        merge: String = "merge",
        head: Option<String> = "head",
        by: String = "by",
        project: Option<String> = "project",
        branch: Option<String> = "branch",
        message: Option<DoorRef> = "message",
        channel: Option<DoorRef> = "channel",
        url: Option<String> = "url",
        local_checks: Option<Vec<Value>> = "local_checks",
        approval: Option<MergedApproval> = "approval",
        carried: Option<String> = "carried",
        delegation: Option<DoorRef> = "delegation",
        phases_left: Option<Vec<u64>> = "phases_left",
        check_run: Option<Number> = "check_run",
        note: Option<String> = "note",
    },
    Queued = "queued" {
        url: String = "url",
        head: String = "head",
        project: Option<String> = "project",
        note: Option<String> = "note",
    },
    Dequeued = "dequeued" {
        url: String = "url",
        head: String = "head",
        reason: String = "reason",
        failed: Option<Vec<Value>> = "failed",
        note: Option<String> = "note",
    },
    TrialUnmarked = "trial-unmarked" {
        url: String = "url",
        head: String = "head",
        trial: String = "trial",
        reason: String = "reason",
        since: String = "since",
        checks: TrialUnmarkedChecks = "checks",
        note: Option<String> = "note",
    },
    TrialMarked = "trial-marked" {
        url: String = "url",
        head: String = "head",
        trial: String = "trial",
        note: Option<String> = "note",
    },
    Trial = "trial" {
        act: TrialAct = "act",
        message: Option<DoorRef> = "message",
        setup: Option<BuilderSetup> = "setup",
        bug: Option<String> = "bug",
        cause: Option<String> = "cause",
        note: Option<String> = "note",
    },
    HistoryRewritten = "history-rewritten" {
        branch: Option<String> = "branch",
        old_head: Option<String> = "old_head",
        head: String = "head",
        project: Option<String> = "project",
        note: Option<String> = "note",
    },
    GateLaneCleared = "gate-lane-cleared" {
        branch: String = "branch",
        head: String = "head",
        tag: String = "tag",
        project: Option<String> = "project",
        note: Option<String> = "note",
    },
    CaughtUp = "caught-up" {
        url: String = "url",
        from: String = "from",
        head: String = "head",
        base: String = "base",
        note: Option<String> = "note",
    },
    Done = "done" {
        role: String = "role",
        session: String = "session",
        report: Option<String> = "report",
        report_chars: Option<Number> = "report_chars",
        relay: Option<DoorRef> = "relay",
        review: Option<Map<String, Value>> = "review",
        target: Option<String> = "target",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    TicketDone = "ticket-done" {
        ticket: String = "ticket",
        commits: Vec<Value> = "commits",
        repo: Option<String> = "repo",
        head: Option<String> = "head",
        pr: Option<String> = "pr",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    Question = "question" {
        role: String = "role",
        text: Option<String> = "text",
        chars: Option<Number> = "chars",
        message: Option<DoorRef> = "message",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    Asked = "asked" {
        id: String = "id",
        text: String = "text",
        message: Option<DoorRef> = "message",
        script: Option<String> = "script",
        sha256: Option<String> = "sha256",
        tickets: Option<Vec<Value>> = "tickets",
        note: Option<String> = "note",
    },
    Answered = "answered" {
        id: String = "id",
        answer: String = "answer",
        message: Option<DoorRef> = "message",
        item: Option<Number> = "item",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    Handoff = "handoff" {
        id: String = "id",
        kind: HandoffKind = "kind",
        from: HandoffFrom = "from",
        state: HandoffState = "state",
        note: Option<String> = "note",
    },
    Ran = "ran" {
        id: String = "id",
        exit: Number = "exit",
        note: Option<String> = "note",
    },
    PreMergeCheck = "pre-merge-check" {
        url: String = "url",
        head: String = "head",
        command: String = "command",
        exit: Number = "exit",
        note: Option<String> = "note",
    },
    PlanApproved = "plan-approved" {
        by: PlanApprovedBy = "by",
        ask: Option<String> = "ask",
        message: Option<DoorRef> = "message",
        plan: Option<Map<String, Value>> = "plan",
        scope: Option<Vec<Value>> = "scope",
        parallel: Option<String> = "parallel",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    PlanApprovalWithdrawn = "plan-approval-withdrawn" {
        message: DoorRef = "message",
        note: Option<String> = "note",
    },
    Paused = "paused" {
        reason: String = "reason",
        cause: Option<PausedCause> = "cause",
        role: Option<String> = "role",
        session: Option<String> = "session",
        brief: Option<String> = "brief",
        since: Option<String> = "since",
        work_left: Option<bool> = "work_left",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    Blocked = "blocked" {
        reason: String = "reason",
        cause: Option<BlockedCause> = "cause",
        role: Option<String> = "role",
        session: Option<String> = "session",
        since: Option<String> = "since",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    Denied = "denied" {
        role: String = "role",
        what: String = "what",
        why: String = "why",
        session: Option<String> = "session",
        way: Option<String> = "way",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    Held = "held" {
        reason: String = "reason",
        cause: Option<HeldCause> = "cause",
        message: Option<DoorRef> = "message",
        head: Option<String> = "head",
        since: Option<String> = "since",
        note: Option<String> = "note",
    },
    Waiting = "waiting" {
        on: String = "on",
        reason: String = "reason",
        cause: Option<WaitingCause> = "cause",
        ask: Option<String> = "ask",
        since: Option<String> = "since",
        note: Option<String> = "note",
    },
    Resumed = "resumed" {
        id: Option<String> = "id",
        all: Option<bool> = "all",
        message: Option<DoorRef> = "message",
        brief: Option<String> = "brief",
        week_back: Option<bool> = "week_back",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    Pr = "pr" {
        url: String = "url",
        head: String = "head",
        on_pass: Option<bool> = "on_pass",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    Review = "review" {
        verdict: ReviewVerdict = "verdict",
        head: String = "head",
        agent_review: Option<String> = "agent_review",
        sent_back: Option<Vec<u64>> = "sent_back",
        findings: Option<Map<String, Value>> = "findings",
        change: Option<Vec<u64>> = "change",
        before: Option<Vec<u64>> = "before",
        design: Option<Vec<u64>> = "design",
        user: Option<Vec<u64>> = "user",
        guarded: Option<Vec<Value>> = "guarded",
        widening: Option<Vec<u64>> = "widening",
        checks: Option<Vec<Value>> = "checks",
        confirmed: Option<Vec<Value>> = "confirmed",
        memory: Option<String> = "memory",
        report: Option<String> = "report",
        note: Option<String> = "note",
    },
    GateRun = "gate-run" {
        run: String = "run",
        head: String = "head",
        outcome: GateRunOutcome = "outcome",
        cause: Option<GateRunCause> = "cause",
        minutes: Option<Map<String, Value>> = "minutes",
        approved: Option<Vec<Value>> = "approved",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    Ci = "ci" {
        url: String = "url",
        head: String = "head",
        outcome: CiOutcome = "outcome",
        failed: Option<Vec<Value>> = "failed",
        look: Option<bool> = "look",
        note: Option<String> = "note",
    },
    CiRerun = "ci-rerun" {
        url: String = "url",
        head: String = "head",
        check: String = "check",
        run: Digits = "run",
        job: Digits = "job",
        note: Option<String> = "note",
    },
    MergeApproved = "merge-approved" {
        url: String = "url",
        message: DoorRef = "message",
        head: Option<String> = "head",
        item: Option<Number> = "item",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    MergePreapproved = "merge-preapproved" {
        project: String = "project",
        ask: String = "ask",
        message: DoorRef = "message",
        scope: Vec<Value> = "scope",
        note: Option<String> = "note",
    },
    MergePreapprovalWithdrawn = "merge-preapproval-withdrawn" {
        project: String = "project",
        message: DoorRef = "message",
        note: Option<String> = "note",
    },
    MergeStanding = "merge-standing" {
        project: String = "project",
        message: DoorRef = "message",
        channel: DoorRef = "channel",
        note: Option<String> = "note",
    },
    MergeStandingWithdrawn = "merge-standing-withdrawn" {
        project: String = "project",
        message: DoorRef = "message",
        channel: DoorRef = "channel",
        note: Option<String> = "note",
    },
    MergeDefaultWithdrawn = "merge-default-withdrawn" {
        scope: String = "scope",
        message: DoorRef = "message",
        channel: DoorRef = "channel",
        note: Option<String> = "note",
    },
    MergeDefaultRestored = "merge-default-restored" {
        scope: String = "scope",
        message: DoorRef = "message",
        channel: DoorRef = "channel",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    MergeDelegated = "merge-delegated" {
        message: DoorRef = "message",
        channel: DoorRef = "channel",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    MergeDelegationWithdrawn = "merge-delegation-withdrawn" {
        message: DoorRef = "message",
        channel: DoorRef = "channel",
        reason: Option<String> = "reason",
        note: Option<String> = "note",
    },
    MergeBreakerTripped = "merge-breaker-tripped" {
        scope: String = "scope",
        url: String = "url",
        merge: String = "merge",
        merged_at: String = "merged_at",
        revert: String = "revert",
        reverted_at: String = "reverted_at",
        note: Option<String> = "note",
    },
    MergeWordRefused = "merge-word-refused" {
        url: String = "url",
        head: String = "head",
        word: MergeWordRefusedWord = "word",
        reasons: Vec<Value> = "reasons",
        carried: Option<String> = "carried",
        note: Option<String> = "note",
    },
    BranchRenamed = "branch-renamed" {
        project: String = "project",
        branch: String = "branch",
        replaces: Option<String> = "replaces",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    Failed = "failed" {
        reason: String = "reason",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    RetroSchedule = "retro-schedule" {
        every_hours: Number = "every_hours",
        message: DoorRef = "message",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    ArchitectureSchedule = "architecture-schedule" {
        every_hours: Number = "every_hours",
        message: DoorRef = "message",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    RetroChange = "retro-change" {
        retro: String = "retro",
        proposals: String = "proposals",
        note: Option<String> = "note",
    },
    Ruling = "ruling" {
        on: RulingOn = "on",
        what: String = "what",
        why: String = "why",
        cost: String = "cost",
        level: RulingLevel = "level",
        reference: Option<String> = "ref",
        note: Option<String> = "note",
    },
    Stowing = "stowing" {
        machine: String = "machine",
        cause: StowingCause = "cause",
        roles: Vec<Value> = "roles",
        note: Option<String> = "note",
    },
    Stowed = "stowed" {
        machine: String = "machine",
        worktrees: Vec<Value> = "worktrees",
        roles: Vec<Value> = "roles",
        sessions: Option<Vec<Value>> = "sessions",
        cause: Option<StowedCause> = "cause",
        note: Option<String> = "note",
    },
    StowFailed = "stow-failed" {
        machine: String = "machine",
        reason: String = "reason",
        note: Option<String> = "note",
    },
    StowStepFailed = "stow-step-failed" {
        machine: String = "machine",
        step: StowStep = "step",
        reason: String = "reason",
        project: Option<String> = "project",
        note: Option<String> = "note",
    },
    WorktreeMoved = "worktree-moved" {
        project: String = "project",
        branch: String = "branch",
        from: String = "from",
        worktree: String = "worktree",
        machine: String = "machine",
        ticket: Option<String> = "ticket",
        note: Option<String> = "note",
    },
    Injection = "injection" {
        role: String = "role",
        source: String = "source",
        text: String = "text",
        report_id: Option<String> = "report_id",
        report_kind: Option<ReportKind> = "report_kind",
        report_session: Option<String> = "report_session",
        note: Option<String> = "note",
    },
    RehomeFailed = "rehome-failed" {
        project: String = "project",
        branch: String = "branch",
        machine: String = "machine",
        reason: String = "reason",
        ticket: Option<String> = "ticket",
        note: Option<String> = "note",
    },
    Rehomed = "rehomed" {
        project: String = "project",
        branch: String = "branch",
        worktree: String = "worktree",
        machine: String = "machine",
        ticket: Option<String> = "ticket",
        note: Option<String> = "note",
    },
    Walk = "walk" {
        state: WalkState = "state",
        conversation_kind: Option<WalkConversationKind> = "conversation_kind",
        reseeded: Option<DoorRef> = "reseeded",
        reseeded_port: Option<Number> = "reseeded_port",
        note: Option<String> = "note",
    },
    WalkMessage = "walk-message" {
        message: Option<DoorRef> = "message",
        note: Option<String> = "note",
    },
    AttachmentPosted = "attachment-posted" {
        conversation_kind: AttachmentPostedConversationKind = "conversation_kind",
        conversation: DoorRef = "conversation",
        message: DoorRef = "message",
        file: String = "file",
        note: Option<String> = "note",
    },
    AttachmentRetracted = "attachment-retracted" {
        conversation_kind: AttachmentRetractedConversationKind = "conversation_kind",
        conversation: DoorRef = "conversation",
        message: DoorRef = "message",
        note: Option<String> = "note",
    },
    EffectClaimed = "effect-claimed" {
        effect: String = "effect",
        target: String = "target",
        key: String = "key",
        note: Option<String> = "note",
    },
    EffectSettled = "effect-settled" {
        effect: String = "effect",
        target: String = "target",
        key: String = "key",
        outcome: EffectSettledOutcome = "outcome",
        detail: Option<String> = "detail",
        messages: Option<Vec<DoorRef>> = "messages",
        note: Option<String> = "note",
    },
    ItemOpened = "item-opened" {
        item: ItemId = "item",
        kind: ItemOpenedKind = "kind",
        owes: ItemOpenedOwes = "owes",
        waits: ItemOpenedWaits = "waits",
        text: String = "text",
        r#where: Option<String> = "where",
        close: Option<String> = "close",
        review: Option<String> = "review",
        priority: Option<Number> = "priority",
        rule: Option<String> = "rule",
        source: Option<String> = "source",
        key: Option<String> = "key",
        since: Option<String> = "since",
        detail: Option<String> = "detail",
        holding: Option<String> = "holding",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    ItemSurfaced = "item-surfaced" {
        item: ItemId = "item",
        place: ItemSurfacedPlace = "place",
        messages: Vec<DoorRef> = "messages",
        conversation: Option<DoorRef> = "conversation",
        number: Option<Number> = "number",
        text: Option<String> = "text",
        note: Option<String> = "note",
    },
    ItemReminded = "item-reminded" {
        item: ItemId = "item",
        message: DoorRef = "message",
        note: Option<String> = "note",
    },
    ItemExpired = "item-expired" {
        item: ItemId = "item",
        note: Option<String> = "note",
    },
    ItemClosed = "item-closed" {
        item: ItemId = "item",
        reason: ItemClosedReason = "reason",
        message: Option<DoorRef> = "message",
        answer: Option<String> = "answer",
        act_key: Option<String> = "act_key",
        note: Option<String> = "note",
    },
    ItemNumbered = "item-numbered" {
        item: ItemId = "item",
        number: Number = "number",
        note: Option<String> = "note",
    },
    InboxPosted = "inbox-posted" {
        place: InboxPostedPlace = "place",
        messages: Vec<DoorRef> = "messages",
        items: Vec<InboxShown> = "items",
        note: Option<String> = "note",
    },
    WordVoided = "word-voided" {
        word: WordId = "word",
        reason: WordVoidedReason = "reason",
        note: Option<String> = "note",
    },
    WordDeferred = "word-deferred" {
        word: WordId = "word",
        reason: String = "reason",
        note: Option<String> = "note",
    },
    WordConfirmed = "word-confirmed" {
        word: WordId = "word",
        note: Option<String> = "note",
    },
    ProposalProposed = "proposal-proposed" {
        proposal: ProposalId = "proposal",
        kind: ProposalKind = "kind",
        project: String = "project",
        summary: String = "summary",
        priority: Number = "priority",
        size: ProposalSize = "size",
        body: BodyHash = "body",
        path: Option<String> = "path",
        after: Option<Vec<String>> = "after",
        waits: Option<String> = "waits",
        from: Option<Vec<TaskId>> = "from",
        guarded: Option<String> = "guarded",
        alone: Option<bool> = "alone",
        takes: Option<Vec<ProposalId>> = "takes",
        note: Option<String> = "note",
    },
    ProposalAmended = "proposal-amended" {
        proposal: ProposalId = "proposal",
        kind: Option<ProposalKind> = "kind",
        project: Option<String> = "project",
        summary: Option<String> = "summary",
        priority: Option<Number> = "priority",
        size: Option<ProposalSize> = "size",
        path: Option<String> = "path",
        body: Option<BodyHash> = "body",
        after: Option<Vec<String>> = "after",
        waits: Option<String> = "waits",
        from: Option<Vec<TaskId>> = "from",
        guarded: Option<String> = "guarded",
        alone: Option<bool> = "alone",
        takes: Option<Vec<ProposalId>> = "takes",
        note: Option<String> = "note",
    },
    ProposalApproved = "proposal-approved" {
        proposal: ProposalId = "proposal",
        by: ProposalApprovedBy = "by",
        message: Option<DoorRef> = "message",
        note: Option<String> = "note",
    },
    ProposalOpened = "proposal-opened" {
        proposal: ProposalId = "proposal",
        note: Option<String> = "note",
    },
    ProposalDropped = "proposal-dropped" {
        proposal: ProposalId = "proposal",
        reason: String = "reason",
        note: Option<String> = "note",
    },
    ProposalExpired = "proposal-expired" {
        proposal: ProposalId = "proposal",
        note: Option<String> = "note",
    },
    QueueReviewed = "queue-reviewed" {
        handoff: Option<String> = "handoff",
        note: Option<String> = "note",
    },
    FindingRecorded = "finding-recorded" {
        finding: FindingId = "finding",
        proposal: ProposalId = "proposal",
        note: FindingNote = "note",
        design: bool = "design",
        user: Option<bool> = "user",
    },
    FindingTriaged = "finding-triaged" {
        finding: FindingId = "finding",
        fate: FindingFate = "fate",
        proposal: Option<ProposalId> = "proposal",
        pattern: Option<String> = "pattern",
        note: Option<String> = "note",
    },
    FindingExpired = "finding-expired" {
        finding: FindingId = "finding",
        note: Option<String> = "note",
    },
    Consulted = "consulted" {
        outcome: ConsultOutcome = "outcome",
        mode: ConsultMode = "mode",
        session: String = "session",
        role: Option<String> = "role",
        model: Option<String> = "model",
        agent: Option<String> = "agent",
        record: Option<BodyHash> = "record",
        first: Option<String> = "first",
        margin: Option<ConsultMargin> = "margin",
        stronger: Option<ConsultStronger> = "stronger",
        why: Option<String> = "why",
        note: Option<String> = "note",
    },
    ConsultCited = "consult-cited" {
        record: BodyHash = "record",
        recommends: String = "recommends",
        by: String = "by",
        note: Option<String> = "note",
    },
    LedgerAccepted = "ledger-accepted" {
        machine: String = "machine",
        epoch: Number = "epoch",
        anchor: Map<String, Value> = "anchor",
        ledger: Map<String, Value> = "ledger",
        note: Option<String> = "note",
    },
    Preference = "preference" {
        id: String = "id",
        state: PreferenceState = "state",
        topic: Option<PreferenceTopic> = "topic",
        projects: Option<Vec<String>> = "projects",
        text: Option<String> = "text",
        words: Option<String> = "words",
        said: Option<String> = "said",
        source: Option<String> = "source",
        ask: Option<String> = "ask",
        replaces: Option<String> = "replaces",
        retires: Option<String> = "retires",
        message: Option<DoorRef> = "message",
        note: Option<String> = "note",
    },
    Setting = "setting" {
        name: MachineSetting = "name",
        machine: String = "machine",
        state: SettingState = "state",
        sha: String = "sha",
        was: Option<String> = "was",
        settled: Option<SettingSettled> = "settled",
        problem: Option<String> = "problem",
        why: Option<SettingWhy> = "why",
        note: Option<String> = "note",
    },
}
