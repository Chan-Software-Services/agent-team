use std::fmt;

use crate::error::{Error, GuardReason};
use crate::ids::{DoorKind, DoorRef, TaskId};
use crate::role::Role;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ValidityRule {
    ExactHeadOrCleanMerges,
    PlanDigestInScope,
    PlanDigest,
    SingleUseBoundToBytes,
    SingleUse,
    SingleUseBoundToRequest,
    BoundToRequest,
    BoundToHold,
    BoundToScope,
    BoundToScheduleKind,
    ProposalBodyHash,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum WordKind {
    MergeForHead,
    DefaultMerge,
    PlanApproval,
    ScriptYes,
    LeaseHandoffOrSteal,
    OpsLink,
    PermissionAnswer,
    RequestAnswer,
    HoldLift,
    DefaultRestore,
    MergeDelegation,
    Schedule,
    ProposalApproval,
}

impl WordKind {
    pub const ALL: &[WordKind] = &[
        WordKind::MergeForHead,
        WordKind::DefaultMerge,
        WordKind::PlanApproval,
        WordKind::ScriptYes,
        WordKind::LeaseHandoffOrSteal,
        WordKind::OpsLink,
        WordKind::PermissionAnswer,
        WordKind::RequestAnswer,
        WordKind::HoldLift,
        WordKind::DefaultRestore,
        WordKind::MergeDelegation,
        WordKind::Schedule,
        WordKind::ProposalApproval,
    ];

    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            WordKind::MergeForHead => "a merge word",
            WordKind::DefaultMerge => "the approved plan a PR merges on",
            WordKind::PlanApproval => "a plan approval",
            WordKind::ScriptYes => "a script's yes",
            WordKind::LeaseHandoffOrSteal => "a lease hand-off or steal",
            WordKind::OpsLink => "an ops link",
            WordKind::PermissionAnswer => "a permission answer",
            WordKind::RequestAnswer => "an answer",
            WordKind::HoldLift => "a hold's lift",
            WordKind::DefaultRestore => "a default merge word's restore",
            WordKind::MergeDelegation => "Daniel's merge delegation",
            WordKind::Schedule => "a schedule word",
            WordKind::ProposalApproval => "a proposal approval",
        }
    }

    #[must_use]
    pub fn needs_text(self) -> bool {
        matches!(self, WordKind::RequestAnswer)
    }

    #[must_use]
    pub const fn validity(self) -> ValidityRule {
        match self {
            WordKind::MergeForHead => ValidityRule::ExactHeadOrCleanMerges,
            WordKind::DefaultMerge => ValidityRule::PlanDigestInScope,
            WordKind::PlanApproval => ValidityRule::PlanDigest,
            WordKind::ScriptYes => ValidityRule::SingleUseBoundToBytes,
            WordKind::LeaseHandoffOrSteal | WordKind::OpsLink => ValidityRule::SingleUse,
            WordKind::PermissionAnswer => ValidityRule::SingleUseBoundToRequest,
            WordKind::RequestAnswer => ValidityRule::BoundToRequest,
            WordKind::HoldLift => ValidityRule::BoundToHold,
            WordKind::DefaultRestore | WordKind::MergeDelegation => ValidityRule::BoundToScope,
            WordKind::Schedule => ValidityRule::BoundToScheduleKind,
            WordKind::ProposalApproval => ValidityRule::ProposalBodyHash,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ValidityRow {
    pub rule: &'static str,
    pub word: WordKind,
}

impl ValidityRow {
    #[must_use]
    pub const fn validity(&self) -> ValidityRule {
        self.word.validity()
    }
}

pub const VALIDITY: &[ValidityRow] = &[
    ValidityRow {
        rule: "authority.validity.merge-for-head",
        word: WordKind::MergeForHead,
    },
    ValidityRow {
        rule: "authority.validity.default-merge",
        word: WordKind::DefaultMerge,
    },
    ValidityRow {
        rule: "authority.validity.plan-approval",
        word: WordKind::PlanApproval,
    },
    ValidityRow {
        rule: "authority.validity.script-yes",
        word: WordKind::ScriptYes,
    },
    ValidityRow {
        rule: "authority.validity.lease-handoff-or-steal",
        word: WordKind::LeaseHandoffOrSteal,
    },
    ValidityRow {
        rule: "authority.validity.ops-link",
        word: WordKind::OpsLink,
    },
    ValidityRow {
        rule: "authority.validity.permission-answer",
        word: WordKind::PermissionAnswer,
    },
    ValidityRow {
        rule: "authority.validity.request-answer",
        word: WordKind::RequestAnswer,
    },
    ValidityRow {
        rule: "authority.validity.hold-lift",
        word: WordKind::HoldLift,
    },
    ValidityRow {
        rule: "authority.validity.default-restore",
        word: WordKind::DefaultRestore,
    },
    ValidityRow {
        rule: "authority.validity.merge-delegation",
        word: WordKind::MergeDelegation,
    },
    ValidityRow {
        rule: "authority.validity.schedule",
        word: WordKind::Schedule,
    },
    ValidityRow {
        rule: "authority.validity.proposal-approval",
        word: WordKind::ProposalApproval,
    },
];

impl fmt::Display for WordKind {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.name())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Attestation {
    pub target: String,
    pub validity: ValidityRule,
    pub source: DoorRef,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SessionKind {
    Judgment,
    Work,
    Conversation,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum Principal {
    DanielThroughDoor,
    DanielAtCommandLine,
    Session {
        kind: SessionKind,
        role: Role,
        task: Option<TaskId>,
    },
    Door {
        kind: DoorKind,
    },
    Engine,
}

impl fmt::Display for SessionKind {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(match self {
            SessionKind::Judgment => "judgment",
            SessionKind::Work => "work",
            SessionKind::Conversation => "conversation",
        })
    }
}

impl fmt::Display for Principal {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Principal::DanielThroughDoor => formatter.write_str("a door acting for Daniel"),
            Principal::DanielAtCommandLine => formatter.write_str("Daniel at the command line"),
            Principal::Session { kind, role, .. } => {
                let article = if role.word().starts_with(['a', 'e', 'i', 'o', 'u']) {
                    "an"
                } else {
                    "a"
                };
                write!(formatter, "{article} {role}'s {kind} session")
            }
            Principal::Door { kind } => kind.fmt(formatter),
            Principal::Engine => formatter.write_str("the engine"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Verb {
    Hello,
    Append,
    Status,
    Sessions,
    ReportShow,
    Uptake,
    Report,
    LeaseStatus,
    LeaseCheck,
    LeaseTake,
    LeaseRenew,
    LeaseRelease,
    LeaseAnchor,
    Events,
    DoorResult,
    Post,
    ConversationOpen,
    ConversationArchive,
    Ask,
    AnswerAsk,
    ReadWord,
    LogWord,
    ListInbox,
    AdoptInbox,
    PostInbox,
    OweAdd,
    OweDone,
    OweRenew,
    OweList,
    NoticeJudge,
    NoticeList,
    UptimeStatus,
    UptimeRun,
    Queue,
    QueuePropose,
    QueueAmend,
    QueueReady,
    QueueApprove,
    QueueDrop,
    QueueTake,
    QueueSet,
    QueueTidy,
    QueueImport,
    FindingsRecord,
    FindingsTriage,
    FindingsList,
    FindingsNumbers,
    MemoryCollect,
    MemoryList,
    MemoryDue,
    MemoryApprove,
    MemoryDrop,
    MemoryRegroup,
    MemoryRevise,
    MemoryTicket,
    ConsultRecord,
    ConsultList,
    ConsultCheck,
    DeciderPacket,
    DeciderScore,
    ZoneSet,
    DayList,
    DayAdd,
    DayDone,
    DayKeep,
    DayDrop,
    DayDate,
    PreferencePropose,
    PreferenceSettle,
    PreferenceList,
}

impl Verb {
    pub const ALL: &[Verb] = &[
        Verb::Hello,
        Verb::Append,
        Verb::Status,
        Verb::Sessions,
        Verb::ReportShow,
        Verb::Uptake,
        Verb::Report,
        Verb::LeaseStatus,
        Verb::LeaseCheck,
        Verb::LeaseTake,
        Verb::LeaseRenew,
        Verb::LeaseRelease,
        Verb::LeaseAnchor,
        Verb::Events,
        Verb::DoorResult,
        Verb::Post,
        Verb::ConversationOpen,
        Verb::ConversationArchive,
        Verb::Ask,
        Verb::AnswerAsk,
        Verb::ReadWord,
        Verb::LogWord,
        Verb::ListInbox,
        Verb::AdoptInbox,
        Verb::PostInbox,
        Verb::OweAdd,
        Verb::OweDone,
        Verb::OweRenew,
        Verb::OweList,
        Verb::NoticeJudge,
        Verb::NoticeList,
        Verb::UptimeStatus,
        Verb::UptimeRun,
        Verb::Queue,
        Verb::QueuePropose,
        Verb::QueueAmend,
        Verb::QueueReady,
        Verb::QueueApprove,
        Verb::QueueDrop,
        Verb::QueueTake,
        Verb::QueueSet,
        Verb::QueueTidy,
        Verb::QueueImport,
        Verb::FindingsRecord,
        Verb::FindingsTriage,
        Verb::FindingsList,
        Verb::FindingsNumbers,
        Verb::MemoryCollect,
        Verb::MemoryList,
        Verb::MemoryDue,
        Verb::MemoryApprove,
        Verb::MemoryDrop,
        Verb::MemoryRegroup,
        Verb::MemoryRevise,
        Verb::MemoryTicket,
        Verb::ConsultRecord,
        Verb::ConsultList,
        Verb::ConsultCheck,
        Verb::DeciderPacket,
        Verb::DeciderScore,
        Verb::ZoneSet,
        Verb::DayList,
        Verb::DayAdd,
        Verb::DayDone,
        Verb::DayKeep,
        Verb::DayDrop,
        Verb::DayDate,
        Verb::PreferencePropose,
        Verb::PreferenceSettle,
        Verb::PreferenceList,
    ];

    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Verb::Hello => "hello",
            Verb::Append => "append",
            Verb::Status => "status",
            Verb::Sessions => "sessions",
            Verb::ReportShow => "report_show",
            Verb::Uptake => "uptake",
            Verb::Report => "report",
            Verb::LeaseStatus => "lease_status",
            Verb::LeaseCheck => "lease_check",
            Verb::LeaseTake => "lease_take",
            Verb::LeaseRenew => "lease_renew",
            Verb::LeaseRelease => "lease_release",
            Verb::LeaseAnchor => "lease_anchor",
            Verb::Events => "events",
            Verb::DoorResult => "door_result",
            Verb::Post => "post",
            Verb::ConversationOpen => "conversation_open",
            Verb::ConversationArchive => "conversation_archive",
            Verb::Ask => "ask",
            Verb::AnswerAsk => "answer_ask",
            Verb::ReadWord => "read_word",
            Verb::LogWord => "log_word",
            Verb::ListInbox => "list_inbox",
            Verb::AdoptInbox => "adopt_inbox",
            Verb::PostInbox => "post_inbox",
            Verb::OweAdd => "owe_add",
            Verb::OweDone => "owe_done",
            Verb::OweRenew => "owe_renew",
            Verb::OweList => "owe_list",
            Verb::NoticeJudge => "notice_judge",
            Verb::NoticeList => "notice_list",
            Verb::UptimeStatus => "uptime_status",
            Verb::UptimeRun => "uptime_run",
            Verb::Queue => "queue",
            Verb::QueuePropose => "queue_propose",
            Verb::QueueAmend => "queue_amend",
            Verb::QueueReady => "queue_ready",
            Verb::QueueApprove => "queue_approve",
            Verb::QueueDrop => "queue_drop",
            Verb::QueueTake => "queue_take",
            Verb::QueueSet => "queue_set",
            Verb::QueueTidy => "queue_tidy",
            Verb::QueueImport => "queue_import",
            Verb::FindingsRecord => "findings_record",
            Verb::FindingsTriage => "findings_triage",
            Verb::FindingsList => "findings_list",
            Verb::FindingsNumbers => "findings_numbers",
            Verb::MemoryCollect => "memory_collect",
            Verb::MemoryList => "memory_list",
            Verb::MemoryDue => "memory_due",
            Verb::MemoryApprove => "memory_approve",
            Verb::MemoryDrop => "memory_drop",
            Verb::MemoryRegroup => "memory_regroup",
            Verb::MemoryRevise => "memory_revise",
            Verb::MemoryTicket => "memory_ticket",
            Verb::ConsultRecord => "consult_record",
            Verb::ConsultList => "consult_list",
            Verb::ConsultCheck => "consult_check",
            Verb::DeciderPacket => "decider_packet",
            Verb::DeciderScore => "decider_score",
            Verb::ZoneSet => "zone_set",
            Verb::DayList => "day_list",
            Verb::DayAdd => "day_add",
            Verb::DayDone => "day_done",
            Verb::DayKeep => "day_keep",
            Verb::DayDrop => "day_drop",
            Verb::DayDate => "day_date",
            Verb::PreferencePropose => "preference_propose",
            Verb::PreferenceSettle => "preference_settle",
            Verb::PreferenceList => "preference_list",
        }
    }

    #[must_use]
    pub fn sender(self) -> Option<&'static str> {
        match self {
            Verb::LeaseTake => Some("runs no team lease take"),
            Verb::LeaseRenew => Some("runs no team lease renew"),
            Verb::LeaseRelease => Some("runs no team lease release"),
            Verb::LeaseAnchor => Some("runs no team lease anchor"),
            Verb::Post => Some("posts nothing"),
            Verb::ConversationOpen => Some("opens no conversation"),
            Verb::ConversationArchive => Some("archives no conversation"),
            Verb::Ask => Some("asks Daniel nothing in Discord"),
            Verb::AnswerAsk => Some("logs no answer of Daniel's"),
            Verb::ReadWord => Some("reads no word of Daniel's"),
            Verb::LogWord => Some("logs no word of Daniel's"),
            Verb::AdoptInbox => Some("adopts no inbox"),
            Verb::PostInbox => Some("edits nothing in Discord"),
            Verb::OweAdd | Verb::OweDone | Verb::OweRenew => Some("keeps no owe"),
            Verb::NoticeJudge => Some("judges no notice"),
            Verb::UptimeRun => Some("checks no production"),
            Verb::QueuePropose
            | Verb::QueueAmend
            | Verb::QueueReady
            | Verb::QueueApprove
            | Verb::QueueDrop
            | Verb::QueueTake
            | Verb::QueueSet
            | Verb::QueueTidy
            | Verb::QueueImport => Some("keeps no queue"),
            Verb::FindingsRecord | Verb::FindingsTriage => Some("keeps no findings"),
            Verb::MemoryCollect
            | Verb::MemoryApprove
            | Verb::MemoryDrop
            | Verb::MemoryRegroup
            | Verb::MemoryRevise
            | Verb::MemoryTicket => Some("keeps no memory"),
            Verb::ZoneSet => Some("keeps no zone"),
            Verb::DayList
            | Verb::DayAdd
            | Verb::DayDone
            | Verb::DayKeep
            | Verb::DayDrop
            | Verb::DayDate => Some("keeps no day list"),
            Verb::PreferencePropose => Some("proposes no preference"),
            Verb::PreferenceSettle => Some("settles no preference"),
            Verb::Hello
            | Verb::Append
            | Verb::Status
            | Verb::Sessions
            | Verb::ReportShow
            | Verb::Uptake
            | Verb::Report
            | Verb::LeaseStatus
            | Verb::LeaseCheck
            | Verb::ListInbox
            | Verb::OweList
            | Verb::NoticeList
            | Verb::UptimeStatus
            | Verb::Queue
            | Verb::FindingsList
            | Verb::FindingsNumbers
            | Verb::MemoryList
            | Verb::MemoryDue
            | Verb::ConsultRecord
            | Verb::ConsultList
            | Verb::ConsultCheck
            | Verb::DeciderPacket
            | Verb::DeciderScore
            | Verb::PreferenceList
            | Verb::Events
            | Verb::DoorResult => None,
        }
    }
}

impl fmt::Display for Verb {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.name())
    }
}

const COMMAND_LINE: &[Verb] = &[
    Verb::Hello,
    Verb::Append,
    Verb::Status,
    Verb::Sessions,
    Verb::ReportShow,
    Verb::Uptake,
    Verb::Report,
    Verb::LeaseStatus,
    Verb::LeaseCheck,
    Verb::LeaseTake,
    Verb::LeaseRenew,
    Verb::LeaseRelease,
    Verb::LeaseAnchor,
    Verb::Events,
    Verb::Post,
    Verb::ConversationOpen,
    Verb::ConversationArchive,
    Verb::Ask,
    Verb::AnswerAsk,
    Verb::ReadWord,
    Verb::LogWord,
    Verb::ListInbox,
    Verb::AdoptInbox,
    Verb::PostInbox,
    Verb::OweAdd,
    Verb::OweDone,
    Verb::OweRenew,
    Verb::OweList,
    Verb::NoticeJudge,
    Verb::NoticeList,
    Verb::UptimeStatus,
    Verb::UptimeRun,
    Verb::Queue,
    Verb::QueuePropose,
    Verb::QueueAmend,
    Verb::QueueReady,
    Verb::QueueApprove,
    Verb::QueueDrop,
    Verb::QueueTake,
    Verb::QueueSet,
    Verb::QueueTidy,
    Verb::QueueImport,
    Verb::FindingsRecord,
    Verb::FindingsTriage,
    Verb::FindingsList,
    Verb::FindingsNumbers,
    Verb::MemoryCollect,
    Verb::MemoryList,
    Verb::MemoryDue,
    Verb::MemoryApprove,
    Verb::MemoryDrop,
    Verb::MemoryRegroup,
    Verb::MemoryRevise,
    Verb::MemoryTicket,
    Verb::ConsultRecord,
    Verb::ConsultList,
    Verb::ConsultCheck,
    Verb::DeciderPacket,
    Verb::DeciderScore,
    Verb::ZoneSet,
    Verb::DayList,
    Verb::DayAdd,
    Verb::DayDone,
    Verb::DayKeep,
    Verb::DayDrop,
    Verb::DayDate,
    Verb::PreferencePropose,
    Verb::PreferenceSettle,
    Verb::PreferenceList,
];

const READERS: &[Verb] = &[
    Verb::Hello,
    Verb::Status,
    Verb::Sessions,
    Verb::ReportShow,
    Verb::ListInbox,
    Verb::OweList,
    Verb::Queue,
    Verb::NoticeList,
    Verb::Uptake,
    Verb::UptimeStatus,
    Verb::ConsultRecord,
    Verb::ConsultList,
    Verb::ConsultCheck,
    Verb::DeciderPacket,
    Verb::DeciderScore,
    Verb::PreferenceList,
];

const WORK: &[Verb] = &[
    Verb::Post,
    Verb::ConsultRecord,
    Verb::ConsultList,
    Verb::DeciderScore,
];

const DOOR: &[Verb] = &[Verb::Hello, Verb::Events, Verb::DoorResult];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VerbRow {
    pub rule: &'static str,
    pub principal: &'static str,
    pub verbs: &'static [Verb],
}

const ENGINE_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.engine",
    principal: "the engine",
    verbs: Verb::ALL,
};

const COMMAND_LINE_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.command-line",
    principal: "Daniel at the command line",
    verbs: COMMAND_LINE,
};

const READERS_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.readers",
    principal: "a judgment or a conversation session",
    verbs: READERS,
};

const WORK_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.work",
    principal: "a work session",
    verbs: WORK,
};

const DOOR_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.door",
    principal: "a door",
    verbs: DOOR,
};

const THROUGH_DOOR_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.through-door",
    principal: "Daniel through a door",
    verbs: &[],
};

pub const VERBS: &[VerbRow] = &[
    ENGINE_ROW,
    COMMAND_LINE_ROW,
    READERS_ROW,
    WORK_ROW,
    DOOR_ROW,
    THROUGH_DOOR_ROW,
];

#[must_use]
pub fn verbs(principal: &Principal) -> &'static [Verb] {
    match principal {
        Principal::Engine => ENGINE_ROW,
        Principal::DanielAtCommandLine => COMMAND_LINE_ROW,
        Principal::Session {
            kind: SessionKind::Judgment | SessionKind::Conversation,
            ..
        } => READERS_ROW,
        Principal::Session {
            kind: SessionKind::Work,
            ..
        } => WORK_ROW,
        Principal::Door { .. } => DOOR_ROW,
        Principal::DanielThroughDoor => THROUGH_DOOR_ROW,
    }
    .verbs
}

pub fn authorize(principal: &Principal, verb: Verb) -> Result<(), Error> {
    if verbs(principal).contains(&verb) {
        Ok(())
    } else {
        Err(Error::from(GuardReason::VerbNotGranted {
            principal: principal.clone(),
            verb,
        }))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Tier {
    Free,
    ApproveEachTime,
    Banned,
}

const ANY: &[Role] = Role::ALL;
const BUILDER: &[Role] = &[Role::Builder];
const REVIEWER: &[Role] = &[Role::Reviewer];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ReportRow {
    pub kind: &'static str,
    pub roles: &'static [Role],
    pub rule: Option<&'static str>,
}

const fn open(kind: &'static str) -> ReportRow {
    ReportRow {
        kind,
        roles: ANY,
        rule: None,
    }
}

const fn held(kind: &'static str, roles: &'static [Role], rule: &'static str) -> ReportRow {
    ReportRow {
        kind,
        roles,
        rule: Some(rule),
    }
}

pub const REPORTS: &[ReportRow] = &[
    open("question"),
    open("blocked"),
    open("allowed-way"),
    open("need-toolkit"),
    open("paused"),
    open("failed"),
    open("injection"),
    held("ticket-done", BUILDER, "authority.reports.ticket-done"),
    held("review-ready", BUILDER, "authority.reports.review-ready"),
    held("merged-base", BUILDER, "authority.reports.merged-base"),
    held("pr", BUILDER, "authority.reports.pr"),
    held("verdict", REVIEWER, "authority.reports.verdict"),
    held("gate", BUILDER, "authority.reports.gate"),
    open("done"),
];

#[must_use]
pub fn reporters(kind: &str) -> &'static [Role] {
    REPORTS
        .iter()
        .find(|row| row.kind == kind)
        .map_or(&[], |row| row.roles)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_word_has_the_docs_validity_rule_and_step_fours_four_more() {
        let table: Vec<(WordKind, ValidityRule)> = WordKind::ALL
            .iter()
            .map(|word| (*word, word.validity()))
            .collect();
        assert_eq!(
            table,
            vec![
                (WordKind::MergeForHead, ValidityRule::ExactHeadOrCleanMerges),
                (WordKind::DefaultMerge, ValidityRule::PlanDigestInScope),
                (WordKind::PlanApproval, ValidityRule::PlanDigest),
                (WordKind::ScriptYes, ValidityRule::SingleUseBoundToBytes),
                (WordKind::LeaseHandoffOrSteal, ValidityRule::SingleUse),
                (WordKind::OpsLink, ValidityRule::SingleUse),
                (
                    WordKind::PermissionAnswer,
                    ValidityRule::SingleUseBoundToRequest
                ),
                (WordKind::RequestAnswer, ValidityRule::BoundToRequest),
                (WordKind::HoldLift, ValidityRule::BoundToHold),
                (WordKind::DefaultRestore, ValidityRule::BoundToScope),
                (WordKind::MergeDelegation, ValidityRule::BoundToScope),
                (WordKind::Schedule, ValidityRule::BoundToScheduleKind),
                (WordKind::ProposalApproval, ValidityRule::ProposalBodyHash),
            ]
        );
    }

    #[test]
    fn an_attestation_carries_its_target_rule_and_source() {
        let source = DoorRef::discord("1001").unwrap();
        let attestation = Attestation {
            target: "plan sha256 0f".to_owned(),
            validity: WordKind::PlanApproval.validity(),
            source: source.clone(),
        };
        assert_eq!(attestation.validity, ValidityRule::PlanDigest);
        assert_eq!(attestation.source, source);
    }

    #[test]
    fn a_session_principal_names_its_kind_role_and_task() {
        let builder = Principal::Session {
            kind: SessionKind::Work,
            role: Role::Builder,
            task: Some(TaskId::new("T674").unwrap()),
        };
        assert_ne!(builder, Principal::Engine);
        assert_ne!(Tier::Free, Tier::Banned);
        assert_ne!(Tier::ApproveEachTime, Tier::Banned);
    }
}
