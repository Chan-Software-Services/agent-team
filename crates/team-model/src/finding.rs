use crate::error::{Error, ItemReason};
use crate::event::{Event, EventKind, FindingFate};
use crate::ids::{FindingId, ProposalId};
use crate::lifecycle::named;

named! {
    FindingState {
        Pending = "pending",
        Kept = "kept",
        LetGo = "let-go",
        Expired = "expired",
        SentBack = "sent-back",
    },
    FindingInput {
        Record = "record",
        Keep = "keep",
        LetGo = "let-go",
        Expire = "expire",
        SendBack = "send-back",
    },
    FindingRefusal {
        NeverRecorded = "never-recorded",
        RecordedAlready = "recorded-already",
        TriagedAlready = "triaged-already",
        ExpiredAlready = "expired-already",
        WentBack = "went-back",
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transition {
    pub from: Option<FindingState>,
    pub input: FindingInput,
    pub to: Result<FindingState, FindingRefusal>,
}

const fn row(
    from: Option<FindingState>,
    input: FindingInput,
    to: Result<FindingState, FindingRefusal>,
) -> Transition {
    Transition { from, input, to }
}

const NONE: Option<FindingState> = None;
const PENDING: Option<FindingState> = Some(FindingState::Pending);
const KEPT: Option<FindingState> = Some(FindingState::Kept);
const LET_GO: Option<FindingState> = Some(FindingState::LetGo);
const EXPIRED: Option<FindingState> = Some(FindingState::Expired);
const SENT_BACK: Option<FindingState> = Some(FindingState::SentBack);

pub static TABLE: &[Transition] = &[
    row(NONE, FindingInput::Record, Ok(FindingState::Pending)),
    row(NONE, FindingInput::Keep, Err(FindingRefusal::NeverRecorded)),
    row(
        NONE,
        FindingInput::LetGo,
        Err(FindingRefusal::NeverRecorded),
    ),
    row(
        NONE,
        FindingInput::Expire,
        Err(FindingRefusal::NeverRecorded),
    ),
    row(NONE, FindingInput::SendBack, Ok(FindingState::SentBack)),
    row(
        PENDING,
        FindingInput::Record,
        Err(FindingRefusal::RecordedAlready),
    ),
    row(PENDING, FindingInput::Keep, Ok(FindingState::Kept)),
    row(PENDING, FindingInput::LetGo, Ok(FindingState::LetGo)),
    row(PENDING, FindingInput::Expire, Ok(FindingState::Expired)),
    row(
        PENDING,
        FindingInput::SendBack,
        Err(FindingRefusal::RecordedAlready),
    ),
    row(
        KEPT,
        FindingInput::Record,
        Err(FindingRefusal::RecordedAlready),
    ),
    row(
        KEPT,
        FindingInput::Keep,
        Err(FindingRefusal::TriagedAlready),
    ),
    row(
        KEPT,
        FindingInput::LetGo,
        Err(FindingRefusal::TriagedAlready),
    ),
    row(
        KEPT,
        FindingInput::Expire,
        Err(FindingRefusal::TriagedAlready),
    ),
    row(
        KEPT,
        FindingInput::SendBack,
        Err(FindingRefusal::RecordedAlready),
    ),
    row(
        LET_GO,
        FindingInput::Record,
        Err(FindingRefusal::RecordedAlready),
    ),
    row(
        LET_GO,
        FindingInput::Keep,
        Err(FindingRefusal::TriagedAlready),
    ),
    row(
        LET_GO,
        FindingInput::LetGo,
        Err(FindingRefusal::TriagedAlready),
    ),
    row(
        LET_GO,
        FindingInput::Expire,
        Err(FindingRefusal::TriagedAlready),
    ),
    row(
        LET_GO,
        FindingInput::SendBack,
        Err(FindingRefusal::RecordedAlready),
    ),
    row(
        EXPIRED,
        FindingInput::Record,
        Err(FindingRefusal::RecordedAlready),
    ),
    row(
        EXPIRED,
        FindingInput::Keep,
        Err(FindingRefusal::ExpiredAlready),
    ),
    row(
        EXPIRED,
        FindingInput::LetGo,
        Err(FindingRefusal::ExpiredAlready),
    ),
    row(
        EXPIRED,
        FindingInput::Expire,
        Err(FindingRefusal::ExpiredAlready),
    ),
    row(
        EXPIRED,
        FindingInput::SendBack,
        Err(FindingRefusal::RecordedAlready),
    ),
    row(
        SENT_BACK,
        FindingInput::Record,
        Err(FindingRefusal::WentBack),
    ),
    row(SENT_BACK, FindingInput::Keep, Err(FindingRefusal::WentBack)),
    row(
        SENT_BACK,
        FindingInput::LetGo,
        Err(FindingRefusal::WentBack),
    ),
    row(
        SENT_BACK,
        FindingInput::Expire,
        Err(FindingRefusal::WentBack),
    ),
    row(
        SENT_BACK,
        FindingInput::SendBack,
        Err(FindingRefusal::WentBack),
    ),
];

#[must_use]
pub fn transition(
    from: Option<FindingState>,
    input: FindingInput,
) -> Option<Result<FindingState, FindingRefusal>> {
    TABLE
        .iter()
        .find(|row| row.from == from && row.input == input)
        .map(|row| row.to)
}

impl FindingRefusal {
    #[must_use]
    pub fn error(self, finding: &FindingId) -> Error {
        let finding = finding.to_string();
        Error::from(match self {
            FindingRefusal::NeverRecorded => ItemReason::FindingNeverRecorded(finding),
            FindingRefusal::RecordedAlready => ItemReason::FindingRecordedAlready(finding),
            FindingRefusal::TriagedAlready => ItemReason::FindingTriagedAlready(finding),
            FindingRefusal::ExpiredAlready => ItemReason::FindingExpiredAlready(finding),
            FindingRefusal::WentBack => ItemReason::FindingWentBack(finding),
        })
    }
}

impl FindingInput {
    #[must_use]
    pub fn of(event: &Event) -> Vec<(FindingId, FindingInput)> {
        if let EventKind::FindingRecorded(recorded) = &event.kind {
            return vec![(recorded.finding.clone(), FindingInput::Record)];
        }
        if let EventKind::FindingTriaged(triaged) = &event.kind {
            let input = match triaged.fate {
                FindingFate::Patch | FindingFate::Design => FindingInput::Keep,
                FindingFate::Drop => FindingInput::LetGo,
            };
            return vec![(triaged.finding.clone(), input)];
        }
        if let EventKind::FindingExpired(expired) = &event.kind {
            return vec![(expired.finding.clone(), FindingInput::Expire)];
        }
        if let EventKind::Review(review) = &event.kind {
            return review
                .sent_back
                .iter()
                .flatten()
                .filter_map(|number| FindingId::of(&event.task, &event.ts, *number).ok())
                .map(|finding| (finding, FindingInput::SendBack))
                .collect();
        }
        Vec::new()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Finding {
    pub id: FindingId,
    pub state: FindingState,
    pub proposal: Option<ProposalId>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Findings {
    findings: Vec<Finding>,
}

impl Findings {
    #[must_use]
    pub fn new() -> Findings {
        Findings::default()
    }

    #[must_use]
    pub fn fold<'event>(events: impl IntoIterator<Item = &'event Event>) -> Findings {
        let mut findings = Findings::new();
        for event in events {
            let _refused = findings.apply(event);
        }
        findings
    }

    #[must_use]
    pub fn get(&self, finding: &FindingId) -> Option<&Finding> {
        self.findings.iter().find(|known| known.id == *finding)
    }

    #[must_use]
    pub fn state(&self, finding: &FindingId) -> Option<FindingState> {
        self.get(finding).map(|known| known.state)
    }

    pub fn next(&self, finding: &FindingId, input: FindingInput) -> Result<FindingState, Error> {
        transition(self.state(finding), input)
            .unwrap_or(Err(FindingRefusal::NeverRecorded))
            .map_err(|refusal| refusal.error(finding))
    }

    pub fn apply(&mut self, event: &Event) -> Vec<(FindingId, Result<FindingState, Error>)> {
        FindingInput::of(event)
            .into_iter()
            .map(|(finding, input)| {
                let stepped = self.next(&finding, input);
                if let Ok(to) = stepped {
                    self.put(&finding, to, named_proposal(event));
                }
                (finding, stepped)
            })
            .collect()
    }

    fn put(&mut self, finding: &FindingId, to: FindingState, proposal: Option<&ProposalId>) {
        match self.findings.iter_mut().find(|known| known.id == *finding) {
            Some(known) => {
                known.state = to;
                if let Some(proposal) = proposal {
                    known.proposal = Some(proposal.clone());
                }
            }
            None => self.findings.push(Finding {
                id: finding.clone(),
                state: to,
                proposal: proposal.cloned(),
            }),
        }
    }

    #[must_use]
    pub fn findings(&self) -> &[Finding] {
        &self.findings
    }
}

fn named_proposal(event: &Event) -> Option<&ProposalId> {
    if let EventKind::FindingRecorded(recorded) = &event.kind {
        return Some(&recorded.proposal);
    }
    if let EventKind::FindingTriaged(triaged) = &event.kind {
        return triaged.proposal.as_ref();
    }
    None
}
