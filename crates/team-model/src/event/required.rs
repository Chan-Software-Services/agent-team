use super::{
    ConsultMode, ConsultOutcome, Consulted, ItemClosed, ItemClosedReason, ItemOpened,
    ItemOpenedKind, ItemOpenedOwes, ItemOpenedWaits, ItemSurfaced, ItemSurfacedPlace, Preference,
    PreferenceState, ProposalAmended, ProposalKind, ProposalProposed, ProposalSize,
};
use crate::ids::{BodyHash, DoorRef, ItemId, ProposalId};

impl ItemOpened {
    #[must_use]
    pub fn new(
        item: ItemId,
        kind: ItemOpenedKind,
        owes: ItemOpenedOwes,
        waits: ItemOpenedWaits,
        text: String,
    ) -> ItemOpened {
        ItemOpened {
            item,
            kind,
            owes,
            waits,
            text,
            r#where: None,
            close: None,
            review: None,
            priority: None,
            rule: None,
            source: None,
            key: None,
            since: None,
            detail: None,
            holding: None,
            act_key: None,
            note: None,
        }
    }
}

impl ItemSurfaced {
    #[must_use]
    pub fn new(item: ItemId, place: ItemSurfacedPlace, messages: Vec<DoorRef>) -> ItemSurfaced {
        ItemSurfaced {
            item,
            place,
            messages,
            conversation: None,
            number: None,
            text: None,
            note: None,
        }
    }
}

impl ItemClosed {
    #[must_use]
    pub fn new(item: ItemId, reason: ItemClosedReason) -> ItemClosed {
        ItemClosed {
            item,
            reason,
            message: None,
            answer: None,
            act_key: None,
            note: None,
        }
    }
}

impl ProposalProposed {
    #[must_use]
    pub fn new(
        proposal: ProposalId,
        kind: ProposalKind,
        project: String,
        summary: String,
        priority: u64,
        size: ProposalSize,
        body: BodyHash,
    ) -> ProposalProposed {
        ProposalProposed {
            proposal,
            kind,
            project,
            summary,
            priority: priority.into(),
            size,
            body,
            path: None,
            after: None,
            waits: None,
            from: None,
            guarded: None,
            alone: None,
            takes: None,
            note: None,
        }
    }
}

impl ProposalAmended {
    #[must_use]
    pub fn new(proposal: ProposalId) -> ProposalAmended {
        ProposalAmended {
            proposal,
            kind: None,
            project: None,
            summary: None,
            priority: None,
            size: None,
            path: None,
            body: None,
            after: None,
            waits: None,
            from: None,
            guarded: None,
            alone: None,
            takes: None,
            note: None,
        }
    }
}

impl Consulted {
    #[must_use]
    pub fn new(outcome: ConsultOutcome, mode: ConsultMode, session: String) -> Consulted {
        Consulted {
            outcome,
            mode,
            session,
            role: None,
            model: None,
            agent: None,
            record: None,
            first: None,
            margin: None,
            stronger: None,
            why: None,
            note: None,
        }
    }
}

impl Preference {
    #[must_use]
    pub fn new(id: String, state: PreferenceState) -> Preference {
        Preference {
            id,
            state,
            topic: None,
            projects: None,
            text: None,
            words: None,
            said: None,
            source: None,
            ask: None,
            replaces: None,
            retires: None,
            message: None,
            note: None,
        }
    }
}
