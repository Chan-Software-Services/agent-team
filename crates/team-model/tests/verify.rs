#![cfg(test)]

use team_model::authority::{Attestation, WordKind};
use team_model::error::Class;
use team_model::event::WordVoidedReason;
use team_model::ids::{DoorRef, Ts};
use team_model::verify::{
    Bound, Check, Place, PlaceRule, ReadKind, Role, Since, SourceRead, Stage, Verified,
    WordContext, places_text, verify, verify_read,
};

const MESSAGE: &str = "1001";
const TASK_CONVERSATION: &str = "1100";
const LATEST_CONVERSATION: &str = "1101";
const COORDINATOR: &str = "1200";
const ASSISTANT: &str = "1300";
const ELSEWHERE: &str = "1999";
const BOUND: &str = "2026-12-07T10:00:00Z";

type Outcome = Result<(Class, Check, String), String>;

fn door(id: &str) -> Result<DoorRef, String> {
    DoorRef::discord(id).map_err(|error| error.to_string())
}

fn ts(text: &str) -> Result<Ts, String> {
    Ts::new(text).map_err(|error| error.to_string())
}

fn place(id: &str, role: Role) -> Result<Place, String> {
    Ok(Place {
        conversation: door(id)?,
        role,
    })
}

struct Kind {
    kind: WordKind,
    target: &'static str,
    places: Vec<PlaceRule>,
    places_words: &'static str,
    what: &'static str,
    since_message: bool,
    good: (&'static str, Role),
}

fn kinds() -> Vec<Kind> {
    let task_or_coordinator = || {
        vec![
            PlaceRule::TaskConversation,
            PlaceRule::Role(Role::Coordinator),
        ]
    };
    vec![
        Kind {
            kind: WordKind::RequestAnswer,
            target: "request/T12/plan/2026-12-07T10:00:00Z",
            places: task_or_coordinator(),
            places_words: "the task's conversation or #coordinator",
            what: "the asked plan at 2026-12-07T10:00:00Z",
            since_message: false,
            good: (TASK_CONVERSATION, Role::Other),
        },
        Kind {
            kind: WordKind::ScriptYes,
            target: "request/T12/deploy/2026-12-07T10:00:00Z",
            places: task_or_coordinator(),
            places_words: "the task's conversation or #coordinator",
            what: "the asked deploy at 2026-12-07T10:00:00Z",
            since_message: false,
            good: (COORDINATOR, Role::Coordinator),
        },
        Kind {
            kind: WordKind::MergeForHead,
            target: "0123456789abcdef0123456789abcdef01234567",
            places: task_or_coordinator(),
            places_words: "the task's conversation or #coordinator",
            what: "the pr event that first logged head 0123456789abcdef0123456789abcdef01234567 at 2026-12-07T10:00:00Z",
            since_message: false,
            good: (COORDINATOR, Role::Coordinator),
        },
        Kind {
            kind: WordKind::PlanApproval,
            target: "sha256:plan",
            places: task_or_coordinator(),
            places_words: "the task's conversation or #coordinator",
            what: "the asked plan at 2026-12-07T10:00:00Z",
            since_message: false,
            good: (TASK_CONVERSATION, Role::Other),
        },
        Kind {
            kind: WordKind::DefaultRestore,
            target: "agent-team",
            places: vec![
                PlaceRule::Role(Role::Coordinator),
                PlaceRule::LatestConversation,
            ],
            places_words: "#coordinator or the task's latest conversation",
            what: "the merge-default-withdrawn it restores, at 2026-12-07T10:00:00Z",
            since_message: false,
            good: (LATEST_CONVERSATION, Role::Other),
        },
        Kind {
            kind: WordKind::HoldLift,
            target: "held-2",
            places: task_or_coordinator(),
            places_words: "the task's conversation or #coordinator",
            what: "the hold it lifts, in message 1050",
            since_message: true,
            good: (TASK_CONVERSATION, Role::Other),
        },
        Kind {
            kind: WordKind::Schedule,
            target: "retro-schedule",
            places: vec![PlaceRule::Role(Role::Coordinator)],
            places_words: "#coordinator",
            what: "the coordinator's ask for it at 2026-12-07T10:00:00Z",
            since_message: false,
            good: (COORDINATOR, Role::Coordinator),
        },
        Kind {
            kind: WordKind::ProposalApproval,
            target: "sha256:body",
            places: task_or_coordinator(),
            places_words: "the task's conversation or #coordinator",
            what: "the proposal's body at 2026-12-07T10:00:00Z",
            since_message: false,
            good: (COORDINATOR, Role::Coordinator),
        },
    ]
}

fn context(kind: &Kind, stage: Stage) -> Result<WordContext, String> {
    let bound = if kind.since_message {
        Bound::Message {
            message: door("1050")?,
            created: ts(BOUND)?,
        }
    } else {
        Bound::At(ts(BOUND)?)
    };
    Ok(WordContext {
        message: door(MESSAGE)?,
        stage,
        target: kind.target.to_owned(),
        conversations: vec![door(TASK_CONVERSATION)?, door(LATEST_CONVERSATION)?],
        since: Some(Since {
            bound,
            what: kind.what.to_owned(),
        }),
        places: kind.places.clone(),
    })
}

#[derive(Clone)]
struct Fields {
    from_owner: bool,
    author: String,
    place: Place,
    created: Ts,
    edited: bool,
    content: String,
}

impl Fields {
    fn read(self) -> SourceRead {
        SourceRead::Found {
            from_owner: self.from_owner,
            author: self.author,
            place: self.place,
            created: self.created,
            edited: self.edited,
            content: self.content,
        }
    }
}

fn good(kind: &Kind) -> Result<Fields, String> {
    Ok(Fields {
        from_owner: true,
        author: "danielc (42)".to_owned(),
        place: place(kind.good.0, kind.good.1)?,
        created: ts("2026-12-07T10:05:00Z")?,
        edited: false,
        content: "yes, go ahead".to_owned(),
    })
}

fn refused(kind: &Kind, read: &SourceRead, stage: Stage) -> Outcome {
    match verify(kind.kind, read, &context(kind, stage)?) {
        Ok(verified) => Err(format!("{:?} passed: {verified:?}", kind.kind)),
        Err(refusal) => Ok((
            refusal.error.class,
            refusal.check,
            refusal.error.to_string(),
        )),
    }
}

#[test]
fn each_check_refuses_a_word_that_breaks_it_alone_with_its_words_for_each_kind_phase_two_verifies()
-> Result<(), String> {
    let mut cases = 0;
    let mut blanks = 0;
    for kind in kinds() {
        let name = kind.kind.name();
        let mut expect = |read: SourceRead,
                          stage: Stage,
                          class: Class,
                          check: Check,
                          words: String|
         -> Result<(), String> {
            assert_eq!(
                refused(&kind, &read, stage)?,
                (class, check, words),
                "{name}"
            );
            cases += 1;
            Ok(())
        };
        expect(
            SourceRead::NotFound,
            Stage::First,
            Class::Refused,
            Check::NotFound,
            format!("message {MESSAGE} is not in {}", kind.places_words),
        )?;
        expect(
            Fields {
                from_owner: false,
                author: "agent-team-bot (7)".to_owned(),
                ..good(&kind)?
            }
            .read(),
            Stage::First,
            Class::Refused,
            Check::NotDaniels,
            format!("message {MESSAGE} is not Daniel's: its author is agent-team-bot (7)"),
        )?;
        expect(
            SourceRead::NotFound,
            Stage::Recheck,
            Class::Refused,
            Check::Deleted,
            format!("message {MESSAGE} was deleted"),
        )?;
        expect(
            Fields {
                edited: true,
                ..good(&kind)?
            }
            .read(),
            Stage::First,
            Class::Refused,
            Check::Edited,
            format!(
                "message {MESSAGE} was edited, so it is not the text Daniel sent; ask for the word again in a new message"
            ),
        )?;
        expect(
            Fields {
                created: ts("2026-12-07T09:59:59Z")?,
                ..good(&kind)?
            }
            .read(),
            Stage::First,
            Class::Refused,
            Check::BeforeBound,
            format!("message {MESSAGE} was sent before {}", kind.what),
        )?;
        expect(
            Fields {
                place: place(ELSEWHERE, Role::Other)?,
                ..good(&kind)?
            }
            .read(),
            Stage::First,
            Class::Refused,
            Check::OutOfPlace,
            format!(
                "message {MESSAGE} is in conversation {ELSEWHERE} (another channel), and {name} counts only in {}",
                kind.places_words
            ),
        )?;
        if kind.kind.needs_text() {
            expect(
                Fields {
                    content: " \n".to_owned(),
                    ..good(&kind)?
                }
                .read(),
                Stage::First,
                Class::Refused,
                Check::NoText,
                format!("message {MESSAGE} has no text"),
            )?;
        } else {
            let blank = Fields {
                content: " \n".to_owned(),
                ..good(&kind)?
            }
            .read();
            assert!(
                verify(kind.kind, &blank, &context(&kind, Stage::First)?).is_ok(),
                "{name} needs no text"
            );
            blanks += 1;
        }
        expect(
            SourceRead::Unreachable {
                reason: "Discord answered 503".to_owned(),
            },
            Stage::First,
            Class::Unavailable,
            Check::Unreachable,
            format!(
                "door-discord could not read message {MESSAGE}: Discord answered 503; nothing is logged"
            ),
        )?;
        let passing = good(&kind)?.read();
        for stage in Stage::ALL {
            assert_eq!(
                verify(kind.kind, &passing, &context(&kind, *stage)?),
                Ok(Verified {
                    attestation: Attestation {
                        target: kind.target.to_owned(),
                        validity: kind.kind.validity(),
                        source: door(MESSAGE)?,
                    },
                    place: place(kind.good.0, kind.good.1)?,
                    author: "danielc (42)".to_owned(),
                    content: "yes, go ahead".to_owned(),
                    created: ts("2026-12-07T10:05:00Z")?,
                }),
                "{name}"
            );
            cases += 1;
        }
    }
    assert!(cases >= 32, "{cases}");
    assert_eq!((cases, blanks), (8 * 9 + 1, 7));
    Ok(())
}

#[test]
fn the_checks_run_in_the_specs_order() -> Result<(), String> {
    let kind = &kinds()[0];
    let passing = good(kind)?;
    let mut fields = Fields {
        from_owner: false,
        author: "someone (9)".to_owned(),
        place: place(ELSEWHERE, Role::Other)?,
        created: ts("2026-12-07T09:00:00Z")?,
        edited: true,
        content: String::new(),
    };
    let mut order = Vec::new();
    for undo in 0..6 {
        let outcome = verify(
            kind.kind,
            &fields.clone().read(),
            &context(kind, Stage::First)?,
        );
        order.push(outcome.err().map(|refusal| refusal.check.name()));
        match undo {
            0 => {
                fields.from_owner = passing.from_owner;
                fields.author = passing.author.clone();
            }
            1 => fields.edited = passing.edited,
            2 => fields.created = passing.created.clone(),
            3 => fields.place = passing.place.clone(),
            _ => fields.content = passing.content.clone(),
        }
    }
    assert_eq!(
        order,
        [
            Some("not-daniels"),
            Some("edited"),
            Some("before-bound"),
            Some("out-of-place"),
            Some("no-text"),
            None
        ]
    );
    Ok(())
}

#[test]
fn a_word_sent_in_the_bounds_own_second_passes_and_a_word_with_no_bound_is_never_too_early()
-> Result<(), String> {
    let kind = &kinds()[2];
    let mut context = context(kind, Stage::First)?;
    let at_bound = Fields {
        created: ts(BOUND)?,
        ..good(kind)?
    }
    .read();
    assert!(verify(kind.kind, &at_bound, &context).is_ok());
    let long_before = Fields {
        created: ts("2020-01-01T00:00:00Z")?,
        ..good(kind)?
    }
    .read();
    assert!(verify(kind.kind, &long_before, &context).is_err());
    context.since = None;
    assert!(verify(kind.kind, &long_before, &context).is_ok());
    Ok(())
}

#[test]
fn an_answer_counts_under_assistant_only_when_its_command_names_it_and_a_restore_only_in_the_latest_conversation()
-> Result<(), String> {
    let answer = &kinds()[0];
    let under_assistant = Fields {
        place: place(ASSISTANT, Role::Assistant)?,
        ..good(answer)?
    }
    .read();
    assert_eq!(
        refused(answer, &under_assistant, Stage::First)?,
        (
            Class::Refused,
            Check::OutOfPlace,
            format!(
                "message {MESSAGE} is in conversation {ASSISTANT} (#assistant), and an answer counts only in the task's conversation or #coordinator"
            )
        )
    );
    let mut named = context(answer, Stage::First)?;
    named.places.push(PlaceRule::Role(Role::Assistant));
    assert_eq!(
        places_text(&named.places),
        "the task's conversation, #coordinator, or #assistant or a conversation under it"
    );
    assert!(verify(answer.kind, &under_assistant, &named).is_ok());
    let restore = &kinds()[4];
    let older = Fields {
        place: place(TASK_CONVERSATION, Role::Other)?,
        ..good(restore)?
    }
    .read();
    assert_eq!(refused(restore, &older, Stage::First)?.1, Check::OutOfPlace);
    let mut channel = context(restore, Stage::First)?;
    channel.places = vec![PlaceRule::Conversation(door(TASK_CONVERSATION)?)];
    assert_eq!(
        places_text(&channel.places),
        format!("conversation {TASK_CONVERSATION}")
    );
    assert!(verify(restore.kind, &older, &channel).is_ok());
    assert_eq!(places_text(&[]), "no place");
    Ok(())
}

#[test]
fn a_recheck_voids_a_word_for_each_check_but_an_outage_a_bound_and_no_text() -> Result<(), String> {
    let kind = &kinds()[0];
    let void_of = |read: SourceRead| -> Result<Option<WordVoidedReason>, String> {
        Ok(verify(kind.kind, &read, &context(kind, Stage::Recheck)?)
            .err()
            .and_then(|refusal| refusal.void()))
    };
    assert_eq!(
        void_of(SourceRead::NotFound)?,
        Some(WordVoidedReason::Deleted)
    );
    assert_eq!(
        void_of(
            Fields {
                from_owner: false,
                ..good(kind)?
            }
            .read()
        )?,
        Some(WordVoidedReason::NotDaniels)
    );
    assert_eq!(
        void_of(
            Fields {
                edited: true,
                ..good(kind)?
            }
            .read()
        )?,
        Some(WordVoidedReason::Edited)
    );
    assert_eq!(
        void_of(
            Fields {
                place: place(ELSEWHERE, Role::Other)?,
                ..good(kind)?
            }
            .read()
        )?,
        Some(WordVoidedReason::Moved)
    );
    assert_eq!(
        void_of(
            Fields {
                created: ts("2026-12-07T09:00:00Z")?,
                ..good(kind)?
            }
            .read()
        )?,
        None
    );
    assert_eq!(
        void_of(
            Fields {
                content: String::new(),
                ..good(kind)?
            }
            .read()
        )?,
        None
    );
    assert_eq!(
        void_of(SourceRead::Unreachable {
            reason: "timed out".to_owned()
        })?,
        None
    );
    Ok(())
}

#[test]
fn a_kinds_own_rules_are_its_rules_when_no_place_is_named_with_or_without_an_interview()
-> Result<(), String> {
    let interview = door("1102")?;
    for kind in ReadKind::ALL {
        for interview in [None, Some(&interview)] {
            assert_eq!(
                kind.rules(&[], interview)
                    .map_err(|error| error.to_string())?,
                kind.own_rules(interview),
                "{}",
                kind.name()
            );
        }
    }
    Ok(())
}

#[test]
fn each_kind_team_word_read_takes_lists_its_places_from_the_scripts_and_refuses_a_word_elsewhere()
-> Result<(), String> {
    const INTERVIEW: &str = "1102";
    let interview = door(INTERVIEW)?;
    let table: Vec<(&str, WordKind, &str, String)> = ReadKind::ALL
        .iter()
        .map(|kind| {
            kind.rules(&[], Some(&interview))
                .map(|rules| (kind.name(), kind.word(), kind.words(), places_text(&rules)))
                .map_err(|error| error.to_string())
        })
        .collect::<Result<_, _>>()?;
    let task_or_coordinator = || "the task's conversation or #coordinator".to_owned();
    assert_eq!(
        table,
        vec![
            (
                "answer",
                WordKind::RequestAnswer,
                "an answer",
                task_or_coordinator()
            ),
            (
                "script-yes",
                WordKind::ScriptYes,
                "a script's yes",
                task_or_coordinator()
            ),
            (
                "merge",
                WordKind::MergeForHead,
                "a merge word",
                task_or_coordinator()
            ),
            (
                "plan",
                WordKind::PlanApproval,
                "a plan approval",
                task_or_coordinator()
            ),
            (
                "restore",
                WordKind::DefaultRestore,
                "a default merge word's restore",
                "#coordinator or the task's latest conversation".to_owned()
            ),
            (
                "delegate",
                WordKind::MergeDelegation,
                "Daniel's standing merge word",
                "#coordinator".to_owned()
            ),
            (
                "lift",
                WordKind::HoldLift,
                "a hold's lift",
                task_or_coordinator()
            ),
            (
                "schedule",
                WordKind::Schedule,
                "a schedule word",
                task_or_coordinator()
            ),
            (
                "ops",
                WordKind::OpsLink,
                "an ops request",
                "#coordinator or the task's latest conversation".to_owned()
            ),
            (
                "load-check",
                WordKind::OpsLink,
                "a load check's request",
                "#coordinator".to_owned()
            ),
            (
                "topic",
                WordKind::RequestAnswer,
                "a topic's request",
                "#assistant or a conversation under it".to_owned()
            ),
            (
                "optimize",
                WordKind::RequestAnswer,
                "an optimize request",
                "#assistant or a conversation under it, or #coordinator".to_owned()
            ),
            (
                "assistant",
                WordKind::RequestAnswer,
                "Daniel's word to the assistant",
                "#assistant or a conversation under it, or a topic's conversation".to_owned()
            ),
            (
                "production-read",
                WordKind::OpsLink,
                "a production read's request",
                "#assistant or a conversation under it".to_owned()
            ),
            (
                "reseed",
                WordKind::RequestAnswer,
                "a reseed word",
                format!("conversation {INTERVIEW}, the task's latest conversation or #coordinator")
            ),
        ]
    );
    let named = [door(ELSEWHERE)?];
    let with_place = |kind: ReadKind| -> Result<String, String> {
        match kind.rules(&named, None) {
            Ok(rules) => Ok(places_text(&rules)),
            Err(error) => Err(error.to_string()),
        }
    };
    assert_eq!(
        with_place(ReadKind::Answer)?,
        "#assistant or a conversation under it"
    );
    assert_eq!(
        with_place(ReadKind::Restore)?,
        format!("conversation {ELSEWHERE}")
    );
    for kind in [
        ReadKind::Ops,
        ReadKind::LoadCheck,
        ReadKind::Topic,
        ReadKind::Optimize,
        ReadKind::Assistant,
        ReadKind::ProductionRead,
    ] {
        assert_eq!(
            with_place(kind)?,
            places_text(&kind.rules(&[], None).map_err(|error| error.to_string())?),
            "{}",
            kind.name()
        );
    }
    for (kind, places) in [
        (ReadKind::ScriptYes, task_or_coordinator()),
        (ReadKind::Merge, task_or_coordinator()),
        (ReadKind::Plan, task_or_coordinator()),
        (ReadKind::Delegate, "#coordinator".to_owned()),
        (ReadKind::Lift, task_or_coordinator()),
        (ReadKind::Schedule, task_or_coordinator()),
        (
            ReadKind::Reseed,
            "the task's latest conversation or #coordinator".to_owned(),
        ),
    ] {
        assert_eq!(
            with_place(kind),
            Err(format!(
                "{} counts only in {places}, so no --place names another place for it",
                kind.words()
            ))
        );
    }
    let refusal = kind_of_read(ReadKind::Merge, &named)
        .err()
        .map(|error| (error.class, error.reason.id().to_owned()));
    assert_eq!(refusal, Some((Class::Refused, "word_refused".to_owned())));
    for kind in ReadKind::ALL {
        let rules = kind
            .rules(&[], Some(&interview))
            .map_err(|error| error.to_string())?;
        let context = WordContext {
            message: door(MESSAGE)?,
            stage: Stage::First,
            target: kind.name().to_owned(),
            conversations: vec![door(TASK_CONVERSATION)?, door(LATEST_CONVERSATION)?],
            since: None,
            places: rules.clone(),
        };
        let elsewhere = Fields {
            place: place(ELSEWHERE, Role::Interview)?,
            ..good(&kinds()[0])?
        }
        .read();
        let refused = verify_read(*kind, &elsewhere, &context)
            .err()
            .map(|refusal| (refusal.check, refusal.error.to_string()));
        assert_eq!(
            refused,
            Some((
                Check::OutOfPlace,
                format!(
                    "message {MESSAGE} is in conversation {ELSEWHERE} (an interview), and {} counts only in {}",
                    kind.words(),
                    places_text(&rules)
                )
            )),
            "{}",
            kind.name()
        );
    }
    Ok(())
}

fn kind_of_read(
    kind: ReadKind,
    named: &[DoorRef],
) -> Result<Vec<PlaceRule>, team_model::error::Error> {
    kind.rules(named, None)
}

#[test]
fn a_message_in_its_bound_messages_second_is_before_it_only_when_its_id_is_lower()
-> Result<(), String> {
    let bound = Bound::Message {
        message: door("1100")?,
        created: ts(BOUND)?,
    };
    assert!(bound.excludes(&door("1099")?, &ts(BOUND)?));
    assert!(!bound.excludes(&door("1100")?, &ts(BOUND)?));
    assert!(!bound.excludes(&door("1101")?, &ts(BOUND)?));
    assert!(bound.excludes(&door("1101")?, &ts("2026-12-07T09:59:59Z")?));
    assert!(!bound.excludes(&door("1099")?, &ts("2026-12-07T10:00:01Z")?));
    let at = Bound::At(ts(BOUND)?);
    assert!(at.excludes(&door("1101")?, &ts("2026-12-07T09:59:59Z")?));
    assert!(!at.excludes(&door("1099")?, &ts(BOUND)?));
    Ok(())
}
