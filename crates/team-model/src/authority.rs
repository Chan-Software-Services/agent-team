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
        let source = DoorRef::discord("1577206429800992840").unwrap();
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
