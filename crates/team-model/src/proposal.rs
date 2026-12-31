use std::cmp::Reverse;

use crate::error::{Error, ItemReason};
use crate::event::{Event, EventKind, ProposalApprovedBy, ProposalKind, ProposalSize};
use crate::ids::{BodyHash, ProposalId, Ts, WordId};
use crate::lifecycle::named;
use crate::word::WordInput;

named! {
    ProposalState {
        Proposed = "proposed",
        Approved = "approved",
        Opened = "opened",
        Dropped = "dropped",
        Expired = "expired",
    },
    ProposalInput {
        Propose = "propose",
        Amend = "amend",
        Approve = "approve",
        Open = "open",
        Drop = "drop",
        Expire = "expire",
    },
    ProposalRefusal {
        NeverProposed = "never-proposed",
        ProposedAlready = "proposed-already",
        NotApproved = "not-approved",
        ApprovedAlready = "approved-already",
        OpenedAlready = "opened-already",
        DroppedAlready = "dropped-already",
        ExpiredAlready = "expired-already",
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transition {
    pub from: Option<ProposalState>,
    pub input: ProposalInput,
    pub to: Result<ProposalState, ProposalRefusal>,
}

const fn row(
    from: Option<ProposalState>,
    input: ProposalInput,
    to: Result<ProposalState, ProposalRefusal>,
) -> Transition {
    Transition { from, input, to }
}

const NONE: Option<ProposalState> = None;
const PROPOSED: Option<ProposalState> = Some(ProposalState::Proposed);
const APPROVED: Option<ProposalState> = Some(ProposalState::Approved);
const OPENED: Option<ProposalState> = Some(ProposalState::Opened);
const DROPPED: Option<ProposalState> = Some(ProposalState::Dropped);
const EXPIRED: Option<ProposalState> = Some(ProposalState::Expired);

pub static TABLE: &[Transition] = &[
    row(NONE, ProposalInput::Propose, Ok(ProposalState::Proposed)),
    row(
        NONE,
        ProposalInput::Amend,
        Err(ProposalRefusal::NeverProposed),
    ),
    row(
        NONE,
        ProposalInput::Approve,
        Err(ProposalRefusal::NeverProposed),
    ),
    row(
        NONE,
        ProposalInput::Open,
        Err(ProposalRefusal::NeverProposed),
    ),
    row(
        NONE,
        ProposalInput::Drop,
        Err(ProposalRefusal::NeverProposed),
    ),
    row(
        NONE,
        ProposalInput::Expire,
        Err(ProposalRefusal::NeverProposed),
    ),
    row(
        PROPOSED,
        ProposalInput::Propose,
        Err(ProposalRefusal::ProposedAlready),
    ),
    row(PROPOSED, ProposalInput::Amend, Ok(ProposalState::Proposed)),
    row(
        PROPOSED,
        ProposalInput::Approve,
        Ok(ProposalState::Approved),
    ),
    row(
        PROPOSED,
        ProposalInput::Open,
        Err(ProposalRefusal::NotApproved),
    ),
    row(PROPOSED, ProposalInput::Drop, Ok(ProposalState::Dropped)),
    row(PROPOSED, ProposalInput::Expire, Ok(ProposalState::Expired)),
    row(
        APPROVED,
        ProposalInput::Propose,
        Err(ProposalRefusal::ProposedAlready),
    ),
    row(APPROVED, ProposalInput::Amend, Ok(ProposalState::Approved)),
    row(
        APPROVED,
        ProposalInput::Approve,
        Err(ProposalRefusal::ApprovedAlready),
    ),
    row(APPROVED, ProposalInput::Open, Ok(ProposalState::Opened)),
    row(APPROVED, ProposalInput::Drop, Ok(ProposalState::Dropped)),
    row(
        APPROVED,
        ProposalInput::Expire,
        Err(ProposalRefusal::ApprovedAlready),
    ),
    row(
        OPENED,
        ProposalInput::Propose,
        Err(ProposalRefusal::ProposedAlready),
    ),
    row(
        OPENED,
        ProposalInput::Amend,
        Err(ProposalRefusal::OpenedAlready),
    ),
    row(
        OPENED,
        ProposalInput::Approve,
        Err(ProposalRefusal::OpenedAlready),
    ),
    row(
        OPENED,
        ProposalInput::Open,
        Err(ProposalRefusal::OpenedAlready),
    ),
    row(OPENED, ProposalInput::Drop, Ok(ProposalState::Dropped)),
    row(
        OPENED,
        ProposalInput::Expire,
        Err(ProposalRefusal::OpenedAlready),
    ),
    row(
        DROPPED,
        ProposalInput::Propose,
        Err(ProposalRefusal::ProposedAlready),
    ),
    row(
        DROPPED,
        ProposalInput::Amend,
        Err(ProposalRefusal::DroppedAlready),
    ),
    row(
        DROPPED,
        ProposalInput::Approve,
        Err(ProposalRefusal::DroppedAlready),
    ),
    row(
        DROPPED,
        ProposalInput::Open,
        Err(ProposalRefusal::DroppedAlready),
    ),
    row(
        DROPPED,
        ProposalInput::Drop,
        Err(ProposalRefusal::DroppedAlready),
    ),
    row(
        DROPPED,
        ProposalInput::Expire,
        Err(ProposalRefusal::DroppedAlready),
    ),
    row(
        EXPIRED,
        ProposalInput::Propose,
        Err(ProposalRefusal::ProposedAlready),
    ),
    row(
        EXPIRED,
        ProposalInput::Amend,
        Err(ProposalRefusal::ExpiredAlready),
    ),
    row(
        EXPIRED,
        ProposalInput::Approve,
        Err(ProposalRefusal::ExpiredAlready),
    ),
    row(
        EXPIRED,
        ProposalInput::Open,
        Err(ProposalRefusal::ExpiredAlready),
    ),
    row(
        EXPIRED,
        ProposalInput::Drop,
        Err(ProposalRefusal::ExpiredAlready),
    ),
    row(
        EXPIRED,
        ProposalInput::Expire,
        Err(ProposalRefusal::ExpiredAlready),
    ),
];

#[must_use]
pub fn transition(
    from: Option<ProposalState>,
    input: ProposalInput,
) -> Option<Result<ProposalState, ProposalRefusal>> {
    TABLE
        .iter()
        .find(|row| row.from == from && row.input == input)
        .map(|row| row.to)
}

impl ProposalRefusal {
    #[must_use]
    pub fn error(self, proposal: &ProposalId) -> Error {
        let proposal = proposal.to_string();
        Error::from(match self {
            ProposalRefusal::NeverProposed => ItemReason::ProposalNeverProposed(proposal),
            ProposalRefusal::ProposedAlready => ItemReason::ProposalProposedAlready(proposal),
            ProposalRefusal::NotApproved => ItemReason::ProposalNotApproved(proposal),
            ProposalRefusal::ApprovedAlready => ItemReason::ProposalApprovedAlready(proposal),
            ProposalRefusal::OpenedAlready => ItemReason::ProposalOpenedAlready(proposal),
            ProposalRefusal::DroppedAlready => ItemReason::ProposalDroppedAlready(proposal),
            ProposalRefusal::ExpiredAlready => ItemReason::ProposalExpiredAlready(proposal),
        })
    }
}

impl ProposalInput {
    #[must_use]
    pub fn of(event: &Event) -> Option<(&ProposalId, ProposalInput)> {
        let kind = &event.kind;
        if let EventKind::ProposalProposed(proposed) = kind {
            return Some((&proposed.proposal, ProposalInput::Propose));
        }
        if let EventKind::ProposalAmended(amended) = kind {
            return Some((&amended.proposal, ProposalInput::Amend));
        }
        if let EventKind::ProposalApproved(approved) = kind {
            return Some((&approved.proposal, ProposalInput::Approve));
        }
        if let EventKind::ProposalOpened(opened) = kind {
            return Some((&opened.proposal, ProposalInput::Open));
        }
        if let EventKind::ProposalDropped(dropped) = kind {
            return Some((&dropped.proposal, ProposalInput::Drop));
        }
        if let EventKind::ProposalExpired(expired) = kind {
            return Some((&expired.proposal, ProposalInput::Expire));
        }
        None
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Approval {
    pub by: ProposalApprovedBy,
    pub word: Option<WordId>,
    pub body: BodyHash,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Proposal {
    pub id: ProposalId,
    pub kind: ProposalKind,
    pub ticketed: bool,
    pub state: ProposalState,
    pub body: BodyHash,
    pub approval: Option<Approval>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Proposals {
    proposals: Vec<Proposal>,
}

impl Proposals {
    #[must_use]
    pub fn new() -> Proposals {
        Proposals::default()
    }

    #[must_use]
    pub fn fold<'event>(events: impl IntoIterator<Item = &'event Event>) -> Proposals {
        let mut proposals = Proposals::new();
        for event in events {
            let _refused = proposals.apply(event);
        }
        proposals
    }

    #[must_use]
    pub fn get(&self, proposal: &ProposalId) -> Option<&Proposal> {
        self.proposals.iter().find(|known| known.id == *proposal)
    }

    #[must_use]
    pub fn state(&self, proposal: &ProposalId) -> Option<ProposalState> {
        self.get(proposal).map(|known| known.state)
    }

    pub fn next(
        &self,
        proposal: &ProposalId,
        input: ProposalInput,
    ) -> Result<ProposalState, Error> {
        transition(self.state(proposal), input)
            .unwrap_or(Err(ProposalRefusal::NeverProposed))
            .map_err(|refusal| refusal.error(proposal))
    }

    pub fn apply(&mut self, event: &Event) -> Option<Result<ProposalState, Error>> {
        let (proposal, input) = ProposalInput::of(event)?;
        Some(self.next(proposal, input).inspect(|to| {
            if let EventKind::ProposalProposed(proposed) = &event.kind {
                self.proposals.push(Proposal {
                    id: proposed.proposal.clone(),
                    kind: proposed.kind,
                    ticketed: false,
                    state: *to,
                    body: proposed.body.clone(),
                    approval: None,
                });
            } else if let Some(known) = self
                .proposals
                .iter_mut()
                .find(|known| known.id == *proposal)
            {
                known.take(event, *to);
            }
        }))
    }

    #[must_use]
    pub fn proposals(&self) -> &[Proposal] {
        &self.proposals
    }
}

impl Proposal {
    fn take(&mut self, event: &Event, to: ProposalState) {
        self.state = to;
        if let EventKind::ProposalAmended(amended) = &event.kind {
            if let Some(body) = &amended.body {
                self.body = body.clone();
            }
            if let Some(kind) = amended.kind {
                self.ticketed = kind == ProposalKind::Work
                    && (self.ticketed || self.kind == ProposalKind::Rule);
                self.kind = kind;
            }
        }
        if let EventKind::ProposalApproved(approved) = &event.kind {
            self.approval = Some(Approval {
                by: approved.by,
                word: WordInput::of(event).map(|(word, _)| word),
                body: self.body.clone(),
            });
        }
    }
}

named! {
    Readiness {
        Unranked = "unranked",
        Finished = "finished",
        Opened = "opened",
        Taken = "taken",
        Waiting = "waiting",
        Ready = "ready",
    },
    Fact {
        Problem = "problem",
        Finished = "finished",
        Taken = "taken",
        Waits = "waits",
    },
}

#[must_use]
pub fn readiness(state: ProposalState, facts: &[Fact]) -> Option<Readiness> {
    let holds = |fact| facts.contains(&fact);
    let approved = match state {
        ProposalState::Dropped | ProposalState::Expired => return None,
        _ if holds(Fact::Problem) => return Some(Readiness::Unranked),
        ProposalState::Opened if holds(Fact::Finished) => return Some(Readiness::Finished),
        ProposalState::Opened => return Some(Readiness::Opened),
        ProposalState::Proposed => false,
        ProposalState::Approved => true,
    };
    Some(if holds(Fact::Taken) {
        Readiness::Taken
    } else if holds(Fact::Waits) || !approved {
        Readiness::Waiting
    } else {
        Readiness::Ready
    })
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
enum FirstApproval {
    At(Ts),
    Never,
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Rank {
    priority: u64,
    unblocks: Reverse<usize>,
    size: ProposalSize,
    approved: FirstApproval,
    proposal: ProposalId,
}

impl Rank {
    #[must_use]
    pub fn new(
        priority: u64,
        unblocks: usize,
        size: ProposalSize,
        approved: Option<Ts>,
        proposal: ProposalId,
    ) -> Rank {
        Rank {
            priority,
            unblocks: Reverse(unblocks),
            size,
            approved: approved.map_or(FirstApproval::Never, FirstApproval::At),
            proposal,
        }
    }
}
