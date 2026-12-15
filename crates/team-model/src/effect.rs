use std::fmt;

use crate::error::{EffectReason, Error};
use crate::event::{EffectClaimed, EffectSettled, EffectSettledOutcome, EventKind};
use crate::lifecycle::named;
use crate::store::{Store, stepped};

named! {
    EffectState {
        Claimed = "claimed",
        Done = "done",
        Failed = "failed",
    },
    EffectInput {
        Claim = "claim",
        SettleDone = "settle-done",
        SettleFailed = "settle-failed",
    },
    EffectRefusal {
        DoneAlready = "done-already",
        NoClaimStanding = "no-claim-standing",
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum EffectKind {
    SessionSend,
    DoorPost,
    ConversationOpen,
    ConversationArchive,
    AttachmentRetract,
}

impl EffectKind {
    pub const ALL: &[EffectKind] = &[
        EffectKind::SessionSend,
        EffectKind::DoorPost,
        EffectKind::ConversationOpen,
        EffectKind::ConversationArchive,
        EffectKind::AttachmentRetract,
    ];

    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            EffectKind::SessionSend => "session-send",
            EffectKind::DoorPost => "door-post",
            EffectKind::ConversationOpen => "conversation-open",
            EffectKind::ConversationArchive => "conversation-archive",
            EffectKind::AttachmentRetract => "attachment-retract",
        }
    }

    #[must_use]
    pub fn from_word(word: &str) -> Option<EffectKind> {
        EffectKind::ALL
            .iter()
            .copied()
            .find(|kind| kind.word() == word)
    }
}

impl fmt::Display for EffectKind {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.word())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum EffectName {
    Kind(EffectKind),
    Unnamed(String),
}

impl EffectName {
    #[must_use]
    pub fn from_word(word: &str) -> EffectName {
        EffectKind::from_word(word)
            .map_or_else(|| EffectName::Unnamed(word.to_owned()), EffectName::Kind)
    }

    #[must_use]
    pub fn word(&self) -> &str {
        match self {
            EffectName::Kind(kind) => kind.word(),
            EffectName::Unnamed(word) => word,
        }
    }

    #[must_use]
    pub fn kind(&self) -> Option<EffectKind> {
        match self {
            EffectName::Kind(kind) => Some(*kind),
            EffectName::Unnamed(_) => None,
        }
    }
}

impl From<EffectKind> for EffectName {
    fn from(kind: EffectKind) -> EffectName {
        EffectName::Kind(kind)
    }
}

impl PartialEq<EffectKind> for EffectName {
    fn eq(&self, kind: &EffectKind) -> bool {
        self.kind() == Some(*kind)
    }
}

impl fmt::Display for EffectName {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.word())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct EffectKey {
    pub effect: EffectName,
    pub target: String,
    pub key: String,
}

impl fmt::Display for EffectKey {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{} {} {}", self.effect, self.target, self.key)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transition {
    pub from: Option<EffectState>,
    pub input: EffectInput,
    pub to: Result<EffectState, EffectRefusal>,
}

const fn row(
    from: Option<EffectState>,
    input: EffectInput,
    to: Result<EffectState, EffectRefusal>,
) -> Transition {
    Transition { from, input, to }
}

pub static TABLE: &[Transition] = &[
    row(None, EffectInput::Claim, Ok(EffectState::Claimed)),
    row(
        Some(EffectState::Claimed),
        EffectInput::Claim,
        Ok(EffectState::Claimed),
    ),
    row(
        Some(EffectState::Failed),
        EffectInput::Claim,
        Ok(EffectState::Claimed),
    ),
    row(
        Some(EffectState::Done),
        EffectInput::Claim,
        Err(EffectRefusal::DoneAlready),
    ),
    row(
        None,
        EffectInput::SettleDone,
        Err(EffectRefusal::NoClaimStanding),
    ),
    row(
        Some(EffectState::Claimed),
        EffectInput::SettleDone,
        Ok(EffectState::Done),
    ),
    row(
        Some(EffectState::Done),
        EffectInput::SettleDone,
        Err(EffectRefusal::NoClaimStanding),
    ),
    row(
        Some(EffectState::Failed),
        EffectInput::SettleDone,
        Err(EffectRefusal::NoClaimStanding),
    ),
    row(
        None,
        EffectInput::SettleFailed,
        Err(EffectRefusal::NoClaimStanding),
    ),
    row(
        Some(EffectState::Claimed),
        EffectInput::SettleFailed,
        Ok(EffectState::Failed),
    ),
    row(
        Some(EffectState::Done),
        EffectInput::SettleFailed,
        Err(EffectRefusal::NoClaimStanding),
    ),
    row(
        Some(EffectState::Failed),
        EffectInput::SettleFailed,
        Err(EffectRefusal::NoClaimStanding),
    ),
];

#[must_use]
pub fn transition(
    from: Option<EffectState>,
    input: EffectInput,
) -> Option<Result<EffectState, EffectRefusal>> {
    TABLE
        .iter()
        .find(|row| row.from == from && row.input == input)
        .map(|row| row.to)
}

impl EffectRefusal {
    #[must_use]
    pub fn error(self, key: &EffectKey) -> Error {
        let key = key.to_string();
        Error::from(match self {
            EffectRefusal::DoneAlready => EffectReason::EffectDoneAlready(key),
            EffectRefusal::NoClaimStanding => EffectReason::EffectNoClaimStanding(key),
        })
    }
}

impl EffectInput {
    #[must_use]
    pub fn of(kind: &EventKind) -> Option<(EffectKey, EffectInput)> {
        if let EventKind::EffectClaimed(claimed) = kind {
            let EffectClaimed {
                effect,
                target,
                key,
                ..
            } = claimed.as_ref();
            return Some((
                EffectKey {
                    effect: EffectName::from_word(effect),
                    target: target.clone(),
                    key: key.clone(),
                },
                EffectInput::Claim,
            ));
        }
        if let EventKind::EffectSettled(settled) = kind {
            let EffectSettled {
                effect,
                target,
                key,
                outcome,
                ..
            } = settled.as_ref();
            return Some((
                EffectKey {
                    effect: EffectName::from_word(effect),
                    target: target.clone(),
                    key: key.clone(),
                },
                match outcome {
                    EffectSettledOutcome::Done => EffectInput::SettleDone,
                    EffectSettledOutcome::Failed => EffectInput::SettleFailed,
                },
            ));
        }
        None
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Order {
    claimed: usize,
    settled: Option<usize>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Held {
    state: EffectState,
    order: Order,
}

pub fn step(
    from: Option<EffectState>,
    key: &EffectKey,
    input: EffectInput,
) -> Result<EffectState, Error> {
    stepped(
        "effect",
        from.map(EffectState::name),
        input.name(),
        transition(from, input),
        |refusal| refusal.error(key),
    )
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Effects {
    held: Store<EffectKey, Held>,
    steps: usize,
}

impl Effects {
    #[must_use]
    pub fn new() -> Effects {
        Effects::default()
    }

    #[must_use]
    pub fn fold<'event>(events: impl IntoIterator<Item = &'event EventKind>) -> Effects {
        let mut effects = Effects::new();
        for event in events {
            if let Some((key, input)) = EffectInput::of(event) {
                let _refused = effects.step(&key, input);
            }
        }
        effects
    }

    #[must_use]
    pub fn state(&self, key: &EffectKey) -> Option<EffectState> {
        self.held.get(key).map(|held| held.state)
    }

    pub fn step(&mut self, key: &EffectKey, input: EffectInput) -> Result<EffectState, Error> {
        let to = step(self.state(key), key, input)?;
        let at = self.steps;
        self.steps += 1;
        let claimed = Order {
            claimed: at,
            settled: None,
        };
        match self.held.get_mut(key) {
            Some(held) => {
                held.state = to;
                match input {
                    EffectInput::Claim => held.order = claimed,
                    EffectInput::SettleDone | EffectInput::SettleFailed => {
                        held.order.settled = Some(at);
                    }
                }
            }
            None => self.held.put(
                key.clone(),
                Held {
                    state: to,
                    order: claimed,
                },
            ),
        }
        Ok(to)
    }

    pub fn apply(&mut self, event: &EventKind) -> Option<Result<EffectState, Error>> {
        EffectInput::of(event).map(|(key, input)| self.step(&key, input))
    }

    pub fn keys(&self) -> impl Iterator<Item = (&EffectKey, EffectState)> {
        self.held.iter().map(|(key, held)| (key, held.state))
    }

    #[must_use]
    pub fn done_since_settled(&self, key: &EffectKey, again: impl Fn(&EffectKey) -> bool) -> bool {
        let Some(settled) = self.held.get(key).and_then(|held| held.order.settled) else {
            return false;
        };
        self.held.iter().any(|(later, held)| {
            held.state == EffectState::Done && held.order.claimed > settled && again(later)
        })
    }

    #[must_use]
    pub fn interrupted(&self) -> Vec<&EffectKey> {
        self.held
            .iter()
            .filter(|(_, held)| held.state == EffectState::Claimed)
            .map(|(key, _)| key)
            .collect()
    }
}
