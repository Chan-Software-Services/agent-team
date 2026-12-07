use std::fmt;

use crate::authority::{Attestation, WordKind};
use crate::error::{Error, Reason};
use crate::event::WordVoidedReason;
use crate::ids::{DoorRef, Ts};
use crate::lifecycle::named;

named! {
    Role {
        Coordinator = "#coordinator",
        Assistant = "#assistant",
        Interview = "an interview",
        Topic = "a topic",
        Other = "another channel",
    },
    Check {
        NotFound = "not-found",
        NotDaniels = "not-daniels",
        Deleted = "deleted",
        Edited = "edited",
        BeforeBound = "before-bound",
        OutOfPlace = "out-of-place",
        NoText = "no-text",
        Unreachable = "unreachable",
    },
    Stage {
        First = "first",
        Recheck = "recheck",
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Place {
    pub conversation: DoorRef,
    pub role: Role,
}

impl fmt::Display for Place {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            formatter,
            "conversation {} ({})",
            self.conversation.id(),
            self.role.name()
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SourceRead {
    Found {
        from_owner: bool,
        author: String,
        place: Place,
        created: Ts,
        edited: bool,
        content: String,
    },
    NotFound,
    Unreachable {
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PlaceRule {
    TaskConversation,
    LatestConversation,
    Conversation(DoorRef),
    Role(Role),
}

impl PlaceRule {
    fn holds(&self, place: &Place, conversations: &[DoorRef]) -> bool {
        match self {
            PlaceRule::TaskConversation => conversations.contains(&place.conversation),
            PlaceRule::LatestConversation => conversations.last() == Some(&place.conversation),
            PlaceRule::Conversation(conversation) => *conversation == place.conversation,
            PlaceRule::Role(role) => *role == place.role,
        }
    }
}

impl fmt::Display for PlaceRule {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            PlaceRule::TaskConversation => formatter.write_str("the task's conversation"),
            PlaceRule::LatestConversation => formatter.write_str("the task's latest conversation"),
            PlaceRule::Conversation(conversation) => {
                write!(formatter, "conversation {}", conversation.id())
            }
            PlaceRule::Role(Role::Assistant) => {
                formatter.write_str("#assistant or a conversation under it")
            }
            PlaceRule::Role(role) => formatter.write_str(role.name()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Bound {
    At(Ts),
    Message { message: DoorRef, created: Ts },
}

impl Bound {
    #[must_use]
    pub fn time(&self) -> &Ts {
        match self {
            Bound::At(time) | Bound::Message { created: time, .. } => time,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Since {
    pub bound: Bound,
    pub what: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WordContext {
    pub message: DoorRef,
    pub stage: Stage,
    pub target: String,
    pub conversations: Vec<DoorRef>,
    pub since: Option<Since>,
    pub places: Vec<PlaceRule>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Verified {
    pub attestation: Attestation,
    pub place: Place,
    pub author: String,
    pub content: String,
    pub created: Ts,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refusal {
    pub check: Check,
    pub error: Error,
}

impl Refusal {
    fn new(check: Check, error: Error) -> Refusal {
        Refusal { check, error }
    }

    #[must_use]
    pub fn void(&self) -> Option<WordVoidedReason> {
        match self.check {
            Check::NotDaniels => Some(WordVoidedReason::NotDaniels),
            Check::Deleted => Some(WordVoidedReason::Deleted),
            Check::Edited => Some(WordVoidedReason::Edited),
            Check::OutOfPlace => Some(WordVoidedReason::Moved),
            Check::NotFound | Check::BeforeBound | Check::NoText | Check::Unreachable => None,
        }
    }
}

#[must_use]
pub fn places_text(places: &[PlaceRule]) -> String {
    let words: Vec<String> = places.iter().map(ToString::to_string).collect();
    match words.split_last() {
        None => "no place".to_owned(),
        Some((last, [])) => last.clone(),
        Some((last, rest)) => format!("{} or {last}", rest.join(", ")),
    }
}

pub fn verify(
    kind: WordKind,
    read: &SourceRead,
    context: &WordContext,
) -> Result<Verified, Refusal> {
    match read {
        SourceRead::Unreachable { reason } => Err(unreachable(context, reason)),
        SourceRead::NotFound => Err(match context.stage {
            Stage::First => not_found(context),
            Stage::Recheck => deleted(context),
        }),
        SourceRead::Found {
            from_owner,
            author,
            place,
            created,
            edited,
            content,
        } => {
            not_daniels(context, *from_owner, author)
                .or_else(|| edited_word(context, *edited))
                .or_else(|| before_bound(context, created))
                .or_else(|| out_of_place(kind, context, place))
                .or_else(|| no_text(kind, context, content))
                .map_or(Ok(()), Err)?;
            Ok(Verified {
                attestation: Attestation {
                    target: context.target.clone(),
                    validity: kind.validity(),
                    source: context.message.clone(),
                },
                place: place.clone(),
                author: author.clone(),
                content: content.clone(),
                created: created.clone(),
            })
        }
    }
}

fn message(context: &WordContext) -> String {
    context.message.id().to_owned()
}

fn not_found(context: &WordContext) -> Refusal {
    Refusal::new(
        Check::NotFound,
        Error::refused(Reason::WordNotFound {
            message: message(context),
            places: places_text(&context.places),
        }),
    )
}

fn not_daniels(context: &WordContext, from_owner: bool, author: &str) -> Option<Refusal> {
    (!from_owner).then(|| {
        Refusal::new(
            Check::NotDaniels,
            Error::refused(Reason::WordNotDaniels {
                message: message(context),
                author: author.to_owned(),
            }),
        )
    })
}

fn deleted(context: &WordContext) -> Refusal {
    Refusal::new(
        Check::Deleted,
        Error::refused(Reason::WordDeleted(message(context))),
    )
}

fn edited_word(context: &WordContext, edited: bool) -> Option<Refusal> {
    edited.then(|| {
        Refusal::new(
            Check::Edited,
            Error::refused(Reason::WordEdited(message(context))),
        )
    })
}

fn before_bound(context: &WordContext, created: &Ts) -> Option<Refusal> {
    let since = context.since.as_ref()?;
    (created < since.bound.time()).then(|| {
        Refusal::new(
            Check::BeforeBound,
            Error::refused(Reason::WordBeforeBound {
                message: message(context),
                what: since.what.clone(),
            }),
        )
    })
}

fn out_of_place(kind: WordKind, context: &WordContext, place: &Place) -> Option<Refusal> {
    let allowed = context
        .places
        .iter()
        .any(|rule| rule.holds(place, &context.conversations));
    (!allowed).then(|| {
        Refusal::new(
            Check::OutOfPlace,
            Error::refused(Reason::WordOutOfPlace {
                message: message(context),
                place: place.to_string(),
                kind: kind.name().to_owned(),
                places: places_text(&context.places),
            }),
        )
    })
}

fn no_text(kind: WordKind, context: &WordContext, content: &str) -> Option<Refusal> {
    (kind.needs_text() && content.trim().is_empty()).then(|| {
        Refusal::new(
            Check::NoText,
            Error::refused(Reason::WordHasNoText(message(context))),
        )
    })
}

fn unreachable(context: &WordContext, reason: &str) -> Refusal {
    Refusal::new(
        Check::Unreachable,
        Error::unavailable(Reason::WordUnreadable {
            door: format!("door-{}", context.message.door()),
            message: message(context),
            reason: reason.to_owned(),
        }),
    )
}
