use serde_json::Value;

use super::{
    Blocked, BranchRenamed, ConsultMode, ConsultOutcome, Consulted, Denied, Done, Failed,
    Injection, ItemClosed, ItemClosedReason, ItemOpened, ItemOpenedKind, ItemOpenedOwes,
    ItemOpenedWaits, ItemSurfaced, ItemSurfacedPlace, Paused, Pr, Preference, PreferenceState,
    ProposalAmended, ProposalKind, ProposalProposed, ProposalSize, Question, Review, ReviewVerdict,
    TicketDone,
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

impl Done {
    #[must_use]
    pub fn new(role: String, session: String) -> Done {
        Done {
            role,
            session,
            report: None,
            report_chars: None,
            relay: None,
            review: None,
            target: None,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl TicketDone {
    #[must_use]
    pub fn new(ticket: String, commits: Vec<Value>) -> TicketDone {
        TicketDone {
            ticket,
            commits,
            repo: None,
            head: None,
            pr: None,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl Question {
    #[must_use]
    pub fn new(role: String) -> Question {
        Question {
            role,
            text: None,
            chars: None,
            message: None,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl Paused {
    #[must_use]
    pub fn new(reason: String) -> Paused {
        Paused {
            reason,
            cause: None,
            role: None,
            session: None,
            brief: None,
            since: None,
            work_left: None,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl Blocked {
    #[must_use]
    pub fn new(reason: String) -> Blocked {
        Blocked {
            reason,
            cause: None,
            role: None,
            session: None,
            since: None,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl Denied {
    #[must_use]
    pub fn new(role: String, what: String, why: String) -> Denied {
        Denied {
            role,
            what,
            why,
            session: None,
            way: None,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl Pr {
    #[must_use]
    pub fn new(url: String, head: String) -> Pr {
        Pr {
            url,
            head,
            on_pass: None,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl BranchRenamed {
    #[must_use]
    pub fn new(project: String, branch: String) -> BranchRenamed {
        BranchRenamed {
            project,
            branch,
            replaces: None,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl Failed {
    #[must_use]
    pub fn new(reason: String) -> Failed {
        Failed {
            reason,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl Injection {
    #[must_use]
    pub fn new(role: String, source: String, text: String) -> Injection {
        Injection {
            role,
            source,
            text,
            report_id: None,
            report_kind: None,
            report_session: None,
            note: None,
        }
    }
}

impl Review {
    #[must_use]
    pub fn new(verdict: ReviewVerdict, head: String) -> Review {
        Review {
            verdict,
            head,
            agent_review: None,
            sent_back: None,
            findings: None,
            change: None,
            before: None,
            design: None,
            user: None,
            guarded: None,
            widening: None,
            checks: None,
            confirmed: None,
            memory: None,
            report: None,
            note: None,
        }
    }
}
