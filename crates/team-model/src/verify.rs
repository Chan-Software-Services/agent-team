use std::fmt;

use crate::authority::{Attestation, WordKind};
use crate::error::{Error, WordReason};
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
    ReadKind {
        Answer = "answer",
        ScriptYes = "script-yes",
        Merge = "merge",
        Plan = "plan",
        Restore = "restore",
        Delegate = "delegate",
        Lift = "lift",
        Schedule = "schedule",
        Ops = "ops",
        LoadCheck = "load-check",
        Topic = "topic",
        Optimize = "optimize",
        Assistant = "assistant",
        ProductionRead = "production-read",
        Reseed = "reseed",
    },
}

enum Named {
    Refused,
    Reads,
    Replaces(&'static [PlaceRule]),
    Counts,
}

const TASK_OR_COORDINATOR: &[PlaceRule] = &[
    PlaceRule::TaskConversation,
    PlaceRule::Role(Role::Coordinator),
];
const COORDINATOR_OR_LATEST: &[PlaceRule] = &[
    PlaceRule::Role(Role::Coordinator),
    PlaceRule::LatestConversation,
];
const ASSISTANT: &[PlaceRule] = &[PlaceRule::Role(Role::Assistant)];

impl ReadKind {
    #[must_use]
    pub fn word(self) -> WordKind {
        match self {
            ReadKind::Answer
            | ReadKind::Topic
            | ReadKind::Optimize
            | ReadKind::Assistant
            | ReadKind::Reseed => WordKind::RequestAnswer,
            ReadKind::ScriptYes => WordKind::ScriptYes,
            ReadKind::Merge => WordKind::MergeForHead,
            ReadKind::Plan => WordKind::PlanApproval,
            ReadKind::Restore => WordKind::DefaultRestore,
            ReadKind::Delegate => WordKind::MergeDelegation,
            ReadKind::Lift => WordKind::HoldLift,
            ReadKind::Schedule => WordKind::Schedule,
            ReadKind::Ops | ReadKind::LoadCheck | ReadKind::ProductionRead => WordKind::OpsLink,
        }
    }

    #[must_use]
    pub fn words(self) -> &'static str {
        match self {
            ReadKind::Ops => "an ops request",
            ReadKind::LoadCheck => "a load check's request",
            ReadKind::Topic => "a topic's request",
            ReadKind::Optimize => "an optimize request",
            ReadKind::Assistant => "Daniel's word to the assistant",
            ReadKind::ProductionRead => "a production read's request",
            ReadKind::Reseed => "a reseed word",
            ReadKind::Answer
            | ReadKind::ScriptYes
            | ReadKind::Merge
            | ReadKind::Plan
            | ReadKind::Restore
            | ReadKind::Delegate
            | ReadKind::Lift
            | ReadKind::Schedule => self.word().name(),
        }
    }

    fn table(self) -> (&'static [PlaceRule], Named) {
        match self {
            ReadKind::Answer => (TASK_OR_COORDINATOR, Named::Replaces(ASSISTANT)),
            ReadKind::ScriptYes
            | ReadKind::Merge
            | ReadKind::Plan
            | ReadKind::Lift
            | ReadKind::Schedule => (TASK_OR_COORDINATOR, Named::Refused),
            ReadKind::Delegate => (&[PlaceRule::Role(Role::Coordinator)], Named::Refused),
            ReadKind::Restore => (COORDINATOR_OR_LATEST, Named::Counts),
            ReadKind::Ops => (COORDINATOR_OR_LATEST, Named::Reads),
            ReadKind::LoadCheck => (&[PlaceRule::Role(Role::Coordinator)], Named::Reads),
            ReadKind::Topic | ReadKind::ProductionRead => (ASSISTANT, Named::Reads),
            ReadKind::Optimize => (
                &[
                    PlaceRule::Role(Role::Assistant),
                    PlaceRule::Role(Role::Coordinator),
                ],
                Named::Reads,
            ),
            ReadKind::Assistant => (
                &[
                    PlaceRule::Role(Role::Assistant),
                    PlaceRule::Role(Role::Topic),
                ],
                Named::Reads,
            ),
            ReadKind::Reseed => (
                &[
                    PlaceRule::LatestConversation,
                    PlaceRule::Role(Role::Coordinator),
                ],
                Named::Refused,
            ),
        }
    }

    pub fn own_rules(self, interview: Option<&DoorRef>) -> Vec<PlaceRule> {
        let (places, _) = self.table();
        let mut rules: Vec<PlaceRule> = match self {
            ReadKind::Reseed => interview
                .map(|interview| PlaceRule::Conversation(interview.clone()))
                .into_iter()
                .collect(),
            ReadKind::Answer
            | ReadKind::ScriptYes
            | ReadKind::Merge
            | ReadKind::Plan
            | ReadKind::Restore
            | ReadKind::Delegate
            | ReadKind::Lift
            | ReadKind::Schedule
            | ReadKind::Ops
            | ReadKind::LoadCheck
            | ReadKind::Topic
            | ReadKind::Optimize
            | ReadKind::Assistant
            | ReadKind::ProductionRead => Vec::new(),
        };
        rules.extend(places.iter().cloned());
        rules
    }

    pub fn rules(
        self,
        named: &[DoorRef],
        interview: Option<&DoorRef>,
    ) -> Result<Vec<PlaceRule>, Error> {
        if named.is_empty() {
            return Ok(self.own_rules(interview));
        }
        let (places, taken) = self.table();
        match taken {
            Named::Refused => Err(Error::from(WordReason::WordRefused(format!(
                "{} counts only in {}, so no --place names another place for it",
                self.words(),
                places_text(places)
            )))),
            Named::Reads => Ok(self.own_rules(interview)),
            Named::Replaces(replaced) => Ok(replaced.to_vec()),
            Named::Counts => Ok(named.iter().cloned().map(PlaceRule::Conversation).collect()),
        }
    }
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
            PlaceRule::Role(Role::Topic) => formatter.write_str("a topic's conversation"),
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

    #[must_use]
    pub fn excludes(&self, message: &DoorRef, created: &Ts) -> bool {
        match self {
            Bound::At(time) => created < time,
            Bound::Message {
                message: bound,
                created: time,
            } => {
                created < time
                    || (created == time
                        && match (
                            message.id().parse::<u64>().ok(),
                            bound.id().parse::<u64>().ok(),
                        ) {
                            (Some(sent), Some(bound)) => sent < bound,
                            (None, _) | (_, None) => false,
                        })
            }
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
        Some((last, rest)) => {
            let or = if words.iter().any(|word| word.contains(" or ")) {
                ", or"
            } else {
                " or"
            };
            format!("{}{or} {last}", rest.join(", "))
        }
    }
}

pub fn verify(
    kind: WordKind,
    read: &SourceRead,
    context: &WordContext,
) -> Result<Verified, Refusal> {
    check(kind, kind.name(), read, context)
}

pub fn verify_read(
    kind: ReadKind,
    read: &SourceRead,
    context: &WordContext,
) -> Result<Verified, Refusal> {
    check(kind.word(), kind.words(), read, context)
}

fn check(
    kind: WordKind,
    words: &str,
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
                .or_else(|| out_of_place(words, context, place))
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
        Error::from(WordReason::WordNotFound {
            message: message(context),
            places: places_text(&context.places),
        }),
    )
}

fn not_daniels(context: &WordContext, from_owner: bool, author: &str) -> Option<Refusal> {
    (!from_owner).then(|| {
        Refusal::new(
            Check::NotDaniels,
            Error::from(WordReason::WordNotDaniels {
                message: message(context),
                author: author.to_owned(),
            }),
        )
    })
}

fn deleted(context: &WordContext) -> Refusal {
    Refusal::new(
        Check::Deleted,
        Error::from(WordReason::WordDeleted(message(context))),
    )
}

fn edited_word(context: &WordContext, edited: bool) -> Option<Refusal> {
    edited.then(|| {
        Refusal::new(
            Check::Edited,
            Error::from(WordReason::WordEdited(message(context))),
        )
    })
}

fn before_bound(context: &WordContext, created: &Ts) -> Option<Refusal> {
    let since = context.since.as_ref()?;
    since.bound.excludes(&context.message, created).then(|| {
        Refusal::new(
            Check::BeforeBound,
            Error::from(WordReason::WordBeforeBound {
                message: message(context),
                what: since.what.clone(),
            }),
        )
    })
}

fn out_of_place(words: &str, context: &WordContext, place: &Place) -> Option<Refusal> {
    let allowed = context
        .places
        .iter()
        .any(|rule| rule.holds(place, &context.conversations));
    (!allowed).then(|| {
        Refusal::new(
            Check::OutOfPlace,
            Error::from(WordReason::WordOutOfPlace {
                message: message(context),
                place: place.to_string(),
                kind: words.to_owned(),
                places: places_text(&context.places),
            }),
        )
    })
}

fn no_text(kind: WordKind, context: &WordContext, content: &str) -> Option<Refusal> {
    (kind.needs_text() && content.trim().is_empty()).then(|| {
        Refusal::new(
            Check::NoText,
            Error::from(WordReason::WordHasNoText(message(context))),
        )
    })
}

fn unreachable(context: &WordContext, reason: &str) -> Refusal {
    Refusal::new(
        Check::Unreachable,
        Error::from(WordReason::WordUnreadable {
            door: format!("door-{}", context.message.door()),
            message: message(context),
            reason: reason.to_owned(),
        }),
    )
}
