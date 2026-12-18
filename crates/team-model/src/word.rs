use crate::error::{Error, WordReason};
use crate::event::{Event, EventKind, PlanApprovedBy, ProposalApprovedBy};
use crate::ids::{DoorRef, WordId};
use crate::lifecycle::named;
use crate::store::{Store, stepped};

named! {
    WordState {
        Logged = "logged",
        Deferred = "deferred",
        Voided = "voided",
    },
    WordInput {
        Log = "log",
        Defer = "defer",
        Confirm = "confirm",
        Void = "void",
    },
    WordRefusal {
        NeverLogged = "never-logged",
        DeferredAlready = "deferred-already",
        NotDeferred = "not-deferred",
        VoidedAlready = "voided-already",
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transition {
    pub from: Option<WordState>,
    pub input: WordInput,
    pub to: Result<WordState, WordRefusal>,
}

const fn row(
    from: Option<WordState>,
    input: WordInput,
    to: Result<WordState, WordRefusal>,
) -> Transition {
    Transition { from, input, to }
}

const NONE: Option<WordState> = None;
const LOGGED: Option<WordState> = Some(WordState::Logged);
const DEFERRED: Option<WordState> = Some(WordState::Deferred);
const VOIDED: Option<WordState> = Some(WordState::Voided);

pub static TABLE: &[Transition] = &[
    row(NONE, WordInput::Log, Ok(WordState::Logged)),
    row(NONE, WordInput::Defer, Err(WordRefusal::NeverLogged)),
    row(NONE, WordInput::Confirm, Err(WordRefusal::NeverLogged)),
    row(NONE, WordInput::Void, Err(WordRefusal::NeverLogged)),
    row(LOGGED, WordInput::Log, Ok(WordState::Logged)),
    row(LOGGED, WordInput::Defer, Ok(WordState::Deferred)),
    row(LOGGED, WordInput::Confirm, Err(WordRefusal::NotDeferred)),
    row(LOGGED, WordInput::Void, Ok(WordState::Voided)),
    row(DEFERRED, WordInput::Log, Ok(WordState::Deferred)),
    row(
        DEFERRED,
        WordInput::Defer,
        Err(WordRefusal::DeferredAlready),
    ),
    row(DEFERRED, WordInput::Confirm, Ok(WordState::Logged)),
    row(DEFERRED, WordInput::Void, Ok(WordState::Voided)),
    row(VOIDED, WordInput::Log, Err(WordRefusal::VoidedAlready)),
    row(VOIDED, WordInput::Defer, Err(WordRefusal::VoidedAlready)),
    row(VOIDED, WordInput::Confirm, Err(WordRefusal::VoidedAlready)),
    row(VOIDED, WordInput::Void, Err(WordRefusal::VoidedAlready)),
];

#[must_use]
pub fn transition(
    from: Option<WordState>,
    input: WordInput,
) -> Option<Result<WordState, WordRefusal>> {
    TABLE
        .iter()
        .find(|row| row.from == from && row.input == input)
        .map(|row| row.to)
}

impl WordRefusal {
    #[must_use]
    pub fn error(self, word: &WordId) -> Error {
        let word = word.to_string();
        Error::from(match self {
            WordRefusal::NeverLogged => WordReason::WordNeverLogged(word),
            WordRefusal::DeferredAlready => WordReason::WordDeferredAlready(word),
            WordRefusal::NotDeferred => WordReason::WordNotDeferred(word),
            WordRefusal::VoidedAlready => WordReason::WordVoidedAlready(word),
        })
    }
}

impl WordInput {
    #[must_use]
    pub fn of(event: &Event) -> Option<(WordId, WordInput)> {
        let kind = &event.kind;
        if let EventKind::WordVoided(voided) = kind {
            return Some((voided.word.clone(), WordInput::Void));
        }
        if let EventKind::WordDeferred(deferred) = kind {
            return Some((deferred.word.clone(), WordInput::Defer));
        }
        if let EventKind::WordConfirmed(confirmed) = kind {
            return Some((confirmed.word.clone(), WordInput::Confirm));
        }
        let message = logged_message(kind)?;
        WordId::of(kind.kind(), &event.task, message)
            .ok()
            .map(|word| (word, WordInput::Log))
    }
}

fn logged_message(kind: &EventKind) -> Option<&DoorRef> {
    if let EventKind::Answered(answered) = kind {
        return answered.message.as_ref();
    }
    if let EventKind::MergeApproved(approved) = kind {
        return Some(&approved.message);
    }
    if let EventKind::PlanApproved(approved) = kind {
        return (approved.by == PlanApprovedBy::Daniel)
            .then_some(approved.message.as_ref())
            .flatten();
    }
    if let EventKind::MergeDefaultRestored(restored) = kind {
        return Some(&restored.message);
    }
    if let EventKind::MergeDelegated(delegated) = kind {
        return Some(&delegated.message);
    }
    if let EventKind::Resumed(resumed) = kind {
        return resumed.message.as_ref();
    }
    if let EventKind::RetroSchedule(schedule) = kind {
        return Some(&schedule.message);
    }
    if let EventKind::ArchitectureSchedule(schedule) = kind {
        return Some(&schedule.message);
    }
    if let EventKind::ProposalApproved(approved) = kind {
        return (approved.by == ProposalApprovedBy::Daniel)
            .then_some(approved.message.as_ref())
            .flatten();
    }
    None
}

pub fn step(from: Option<WordState>, word: &WordId, input: WordInput) -> Result<WordState, Error> {
    stepped(
        "word",
        from.map(WordState::name),
        input.name(),
        transition(from, input),
        |refusal| refusal.error(word),
    )
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Words {
    words: Store<WordId, WordState>,
}

impl Words {
    #[must_use]
    pub fn new() -> Words {
        Words::default()
    }

    #[must_use]
    pub fn fold<'event>(events: impl IntoIterator<Item = &'event Event>) -> Words {
        let mut words = Words::new();
        for event in events {
            let _refused = words.apply(event);
        }
        words
    }

    #[must_use]
    pub fn state(&self, word: &WordId) -> Option<WordState> {
        self.words.get(word).copied()
    }

    pub fn next(&self, word: &WordId, input: WordInput) -> Result<WordState, Error> {
        step(self.state(word), word, input)
    }

    pub fn step(&mut self, word: &WordId, input: WordInput) -> Result<WordState, Error> {
        let to = self.next(word, input)?;
        match self.words.get_mut(word) {
            Some(state) => *state = to,
            None => self.words.put(word.clone(), to),
        }
        Ok(to)
    }

    pub fn apply(&mut self, event: &Event) -> Option<Result<WordState, Error>> {
        WordInput::of(event).map(|(word, input)| self.step(&word, input))
    }

    pub fn words(&self) -> impl Iterator<Item = (&WordId, &WordState)> {
        self.words.iter()
    }
}
