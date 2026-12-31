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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Method {
    Get,
    Post,
}

impl Method {
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Method::Get => "GET",
            Method::Post => "POST",
        }
    }

    #[must_use]
    pub fn from_wire(text: &str) -> Option<Method> {
        [Method::Get, Method::Post]
            .into_iter()
            .find(|method| method.as_str() == text)
    }
}

impl fmt::Display for Method {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Holder {
    CommandLine,
    Readers,
    Work,
    Door,
}

macro_rules! verbs {
    ($($verb:ident $name:literal $method:ident $path:literal [$($holder:ident)*];)+) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
        pub enum Verb {
            $($verb,)+
        }

        impl Verb {
            pub const ALL: &[Verb] = &[$(Verb::$verb,)+];

            #[must_use]
            pub const fn name(self) -> &'static str {
                match self {
                    $(Verb::$verb => $name,)+
                }
            }

            #[must_use]
            pub const fn method(self) -> Method {
                match self {
                    $(Verb::$verb => Method::$method,)+
                }
            }

            #[must_use]
            pub const fn path(self) -> &'static str {
                match self {
                    $(Verb::$verb => $path,)+
                }
            }

            #[must_use]
            pub const fn holders(self) -> &'static [Holder] {
                match self {
                    $(Verb::$verb => &[$(Holder::$holder),*],)+
                }
            }
        }
    };
}

verbs! {
    Hello "hello" Get "/v1/hello" [CommandLine Readers Door];
    Append "append" Post "/v1/ledger/append" [CommandLine];
    Status "status" Get "/v1/status" [CommandLine Readers];
    Sessions "sessions" Get "/v1/sessions" [CommandLine Readers];
    ReportShow "report_show" Get "/v1/reports/{task}/{id}" [CommandLine Readers];
    Uptake "uptake" Post "/v1/uptake" [CommandLine Readers];
    Report "report" Post "/v1/reports" [CommandLine];
    LeaseStatus "lease_status" Get "/v1/lease/status" [CommandLine];
    LeaseCheck "lease_check" Get "/v1/lease/check" [CommandLine];
    LeaseTake "lease_take" Post "/v1/lease/take" [CommandLine];
    LeaseRenew "lease_renew" Post "/v1/lease/renew" [CommandLine];
    LeaseRelease "lease_release" Post "/v1/lease/release" [CommandLine];
    LeaseAnchor "lease_anchor" Post "/v1/lease/anchor" [CommandLine];
    Events "events" Get "/v1/events" [CommandLine Door];
    DoorResult "door_result" Post "/v1/door/jobs/{id}" [Door];
    Post "post" Post "/v1/posts" [CommandLine Work];
    ConversationOpen "conversation_open" Post "/v1/conversations/open" [CommandLine];
    ConversationArchive "conversation_archive" Post "/v1/conversations/archive" [CommandLine];
    Ask "ask" Post "/v1/asks" [CommandLine];
    AnswerAsk "answer_ask" Post "/v1/answers" [CommandLine];
    ReadWord "read_word" Post "/v1/words/read" [CommandLine];
    LogWord "log_word" Post "/v1/words/log" [CommandLine];
    ListInbox "list_inbox" Get "/v1/inbox" [CommandLine Readers];
    AdoptInbox "adopt_inbox" Post "/v1/inbox/adopt" [CommandLine];
    PostInbox "post_inbox" Post "/v1/inbox/post" [CommandLine];
    OweAdd "owe_add" Post "/v1/owes" [CommandLine];
    OweDone "owe_done" Post "/v1/owes/done" [CommandLine];
    OweRenew "owe_renew" Post "/v1/owes/renew" [CommandLine];
    OweList "owe_list" Get "/v1/owes" [CommandLine Readers];
    NoticeJudge "notice_judge" Post "/v1/notices/judge" [CommandLine];
    NoticeList "notice_list" Get "/v1/notices" [CommandLine Readers];
    UptimeStatus "uptime_status" Get "/v1/uptime" [CommandLine Readers];
    UptimeRun "uptime_run" Post "/v1/uptime/run" [CommandLine];
    Queue "queue" Get "/v1/queue" [CommandLine Readers];
    QueuePropose "queue_propose" Post "/v1/queue/propose" [CommandLine];
    QueueAmend "queue_amend" Post "/v1/queue/amend" [CommandLine];
    QueueReady "queue_ready" Post "/v1/queue/ready" [CommandLine];
    QueueApprove "queue_approve" Post "/v1/queue/approve" [CommandLine];
    QueueDrop "queue_drop" Post "/v1/queue/drop" [CommandLine];
    QueueTake "queue_take" Post "/v1/queue/take" [CommandLine];
    QueueSet "queue_set" Post "/v1/queue/set" [CommandLine];
    QueueTidy "queue_tidy" Post "/v1/queue/tidy" [CommandLine];
    QueueImport "queue_import" Post "/v1/queue/import" [CommandLine];
    FindingsRecord "findings_record" Post "/v1/findings/record" [CommandLine];
    FindingsTriage "findings_triage" Post "/v1/findings/triage" [CommandLine];
    FindingsList "findings_list" Get "/v1/findings" [CommandLine];
    FindingsNumbers "findings_numbers" Get "/v1/findings/numbers" [CommandLine];
    FindingsLook "findings_look" Get "/v1/findings/look" [CommandLine];
    FindingsApply "findings_apply" Post "/v1/findings/apply" [CommandLine];
    MemoryCollect "memory_collect" Post "/v1/memory/collect" [CommandLine];
    MemoryList "memory_list" Get "/v1/memory" [CommandLine];
    MemoryDue "memory_due" Get "/v1/memory/due" [CommandLine];
    MemoryApprove "memory_approve" Post "/v1/memory/approve" [CommandLine];
    MemoryDrop "memory_drop" Post "/v1/memory/drop" [CommandLine];
    MemoryRegroup "memory_regroup" Post "/v1/memory/regroup" [CommandLine];
    MemoryRevise "memory_revise" Post "/v1/memory/revise" [CommandLine];
    MemoryTicket "memory_ticket" Post "/v1/memory/ticket" [CommandLine];
    ConsultRecord "consult_record" Post "/v1/consults/record" [CommandLine Readers Work];
    ConsultList "consult_list" Get "/v1/consults" [CommandLine Readers Work];
    ConsultCheck "consult_check" Post "/v1/consults/check" [CommandLine Readers];
    ZoneSet "zone_set" Post "/v1/zone/set" [CommandLine];
    DayList "day_list" Get "/v1/day" [CommandLine];
    DayAdd "day_add" Post "/v1/day/add" [CommandLine];
    DayDone "day_done" Post "/v1/day/done" [CommandLine];
    DayKeep "day_keep" Post "/v1/day/keep" [CommandLine];
    DayDrop "day_drop" Post "/v1/day/drop" [CommandLine];
    DayDate "day_date" Post "/v1/day/date" [CommandLine];
    PreferencePropose "preference_propose" Post "/v1/preferences/propose" [CommandLine];
    PreferenceSettle "preference_settle" Post "/v1/preferences/settle" [CommandLine];
    PreferenceList "preference_list" Get "/v1/preferences" [CommandLine Readers];
}

impl Verb {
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
            Verb::FindingsRecord | Verb::FindingsTriage | Verb::FindingsApply => {
                Some("keeps no findings")
            }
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
            | Verb::FindingsLook
            | Verb::MemoryList
            | Verb::MemoryDue
            | Verb::ConsultRecord
            | Verb::ConsultList
            | Verb::ConsultCheck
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Holds {
    Every,
    Listed(Holder),
    Nothing,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VerbRow {
    pub rule: &'static str,
    pub principal: &'static str,
    holds: Holds,
}

impl VerbRow {
    #[must_use]
    pub fn verbs(&self) -> Vec<Verb> {
        Verb::ALL
            .iter()
            .copied()
            .filter(|verb| match self.holds {
                Holds::Every => true,
                Holds::Listed(holder) => verb.holders().contains(&holder),
                Holds::Nothing => false,
            })
            .collect()
    }
}

const ENGINE_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.engine",
    principal: "the engine",
    holds: Holds::Every,
};

const COMMAND_LINE_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.command-line",
    principal: "Daniel at the command line",
    holds: Holds::Listed(Holder::CommandLine),
};

const READERS_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.readers",
    principal: "a judgment or a conversation session",
    holds: Holds::Listed(Holder::Readers),
};

const WORK_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.work",
    principal: "a work session",
    holds: Holds::Listed(Holder::Work),
};

const DOOR_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.door",
    principal: "a door",
    holds: Holds::Listed(Holder::Door),
};

const THROUGH_DOOR_ROW: VerbRow = VerbRow {
    rule: "authority.verbs.through-door",
    principal: "Daniel through a door",
    holds: Holds::Nothing,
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
pub fn verbs(principal: &Principal) -> Vec<Verb> {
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
    .verbs()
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
