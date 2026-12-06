use std::fmt;

use crate::error::{Error, Reason};
use crate::ids::{DoorRef, TaskId};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ValidityRule {
    ExactHeadOrCleanMerges,
    PlanDigestInScope,
    PlanDigest,
    SingleUseBoundToBytes,
    SingleUse,
    SingleUseBoundToRequest,
    BoundToRequest,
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
    ];

    #[must_use]
    pub fn validity(self) -> ValidityRule {
        match self {
            WordKind::MergeForHead => ValidityRule::ExactHeadOrCleanMerges,
            WordKind::DefaultMerge => ValidityRule::PlanDigestInScope,
            WordKind::PlanApproval => ValidityRule::PlanDigest,
            WordKind::ScriptYes => ValidityRule::SingleUseBoundToBytes,
            WordKind::LeaseHandoffOrSteal | WordKind::OpsLink => ValidityRule::SingleUse,
            WordKind::PermissionAnswer => ValidityRule::SingleUseBoundToRequest,
            WordKind::RequestAnswer => ValidityRule::BoundToRequest,
        }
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
        role: String,
        task: Option<TaskId>,
    },
    Door,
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
                let article = if role.starts_with(['a', 'e', 'i', 'o', 'u']) {
                    "an"
                } else {
                    "a"
                };
                write!(formatter, "{article} {role}'s {kind} session")
            }
            Principal::Door => formatter.write_str("a door"),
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
        }
    }
}

impl fmt::Display for Verb {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.name())
    }
}

const READERS: &[Verb] = &[
    Verb::Hello,
    Verb::Status,
    Verb::Sessions,
    Verb::ReportShow,
    Verb::Uptake,
];

#[must_use]
pub fn verbs(principal: &Principal) -> &'static [Verb] {
    match principal {
        Principal::Engine | Principal::DanielAtCommandLine => Verb::ALL,
        Principal::Session {
            kind: SessionKind::Judgment | SessionKind::Conversation,
            ..
        } => READERS,
        Principal::Session {
            kind: SessionKind::Work,
            ..
        }
        | Principal::DanielThroughDoor
        | Principal::Door => &[],
    }
}

pub fn authorize(principal: &Principal, verb: Verb) -> Result<(), Error> {
    if verbs(principal).contains(&verb) {
        Ok(())
    } else {
        Err(Error::refused(Reason::VerbNotGranted {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_word_has_the_docs_validity_rule() {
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
            ]
        );
    }

    #[test]
    fn an_attestation_carries_its_target_rule_and_source() {
        let source = DoorRef::discord("1234567890123456789").unwrap();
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
            role: "builder".to_owned(),
            task: Some(TaskId::new("T674").unwrap()),
        };
        assert_ne!(builder, Principal::Engine);
        assert_ne!(Tier::Free, Tier::Banned);
        assert_ne!(Tier::ApproveEachTime, Tier::Banned);
    }
}
