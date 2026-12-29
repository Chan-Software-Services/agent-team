#![cfg(test)]

use proptest::prelude::*;
use serde_json::{Value, json};
use team_model::error::{Class, IdReason, Reason};
use team_model::event::{Event, EventKind, Recorded};
use team_model::ids::{ActKey, AskId, DoorRef, TaskId, Ts, WORD_KINDS, WordId};
use team_model::word::{TABLE, WordInput, WordRefusal, WordState, Words, transition};

fn froms() -> Vec<Option<WordState>> {
    std::iter::once(None)
        .chain(WordState::ALL.iter().copied().map(Some))
        .collect()
}

fn id(text: &str) -> Result<WordId, String> {
    WordId::new(text).map_err(|error| error.to_string())
}

fn event(task: &str, kind: &str, fields: &Value) -> Result<Event, String> {
    Ok(Event {
        ts: Ts::new("2026-12-07T10:00:00Z").map_err(|error| error.to_string())?,
        task: TaskId::new(task).map_err(|error| error.to_string())?,
        writer: Recorded::NotRecorded,
        kind: EventKind::read(kind, fields).map_err(|error| error.to_string())?,
    })
}

fn message(id: &str) -> Value {
    json!({"door": "discord", "id": id})
}

#[test]
fn the_table_has_one_row_for_each_state_and_input_and_names_every_state_input_and_refusal() {
    assert_eq!(TABLE.len(), froms().len() * WordInput::ALL.len());
    for from in froms() {
        for input in WordInput::ALL {
            let rows = TABLE
                .iter()
                .filter(|row| row.from == from && row.input == *input)
                .count();
            assert_eq!(rows, 1, "{from:?} {input:?}");
        }
    }
    for state in WordState::ALL {
        assert!(TABLE.iter().any(|row| row.to == Ok(*state)), "{state:?}");
        assert_eq!(WordState::from_name(state.name()), Some(*state));
    }
    for refusal in WordRefusal::ALL {
        assert!(
            TABLE.iter().any(|row| row.to == Err(*refusal)),
            "{refusal:?}"
        );
        assert_eq!(WordRefusal::from_name(refusal.name()), Some(*refusal));
    }
    for input in WordInput::ALL {
        assert_eq!(WordInput::from_name(input.name()), Some(*input));
    }
}

#[test]
fn each_transition_of_the_word_machine_is_the_specs() {
    let rows: Vec<String> = froms()
        .into_iter()
        .flat_map(|from| {
            WordInput::ALL.iter().map(move |input| {
                let to = match transition(from, *input) {
                    Some(Ok(state)) => state.name(),
                    Some(Err(refusal)) => refusal.name(),
                    None => "none",
                };
                format!(
                    "{} {} {to}",
                    from.map_or("none", WordState::name),
                    input.name()
                )
            })
        })
        .collect();
    assert_eq!(
        rows,
        [
            "none log logged",
            "none defer never-logged",
            "none confirm never-logged",
            "none void never-logged",
            "logged log logged",
            "logged defer deferred",
            "logged confirm not-deferred",
            "logged void voided",
            "deferred log deferred",
            "deferred defer deferred-already",
            "deferred confirm logged",
            "deferred void voided",
            "voided log voided-already",
            "voided defer voided-already",
            "voided confirm voided-already",
            "voided void voided-already",
        ]
    );
}

#[test]
fn each_refusal_is_refused_with_its_words_and_moves_nothing() -> Result<(), String> {
    let word = id("merge-approved/T12/1001")?;
    let mut words = Words::new();
    let refused = |outcome: Result<WordState, team_model::error::Error>| {
        outcome
            .err()
            .map(|error| (error.class, error.reason.id().to_owned(), error.to_string()))
    };
    let said =
        |reason: &str, words: &str| Some((Class::Refused, reason.to_owned(), words.to_owned()));
    assert_eq!(
        refused(words.step(&word, WordInput::Void)),
        said(
            "word_never_logged",
            "word merge-approved/T12/1001 was never logged"
        )
    );
    assert_eq!(words.state(&word), None);
    assert_eq!(words.step(&word, WordInput::Log), Ok(WordState::Logged));
    assert_eq!(
        refused(words.step(&word, WordInput::Confirm)),
        said(
            "word_not_deferred",
            "word merge-approved/T12/1001 is not deferred, so there is nothing to confirm"
        )
    );
    assert_eq!(words.step(&word, WordInput::Defer), Ok(WordState::Deferred));
    assert_eq!(
        refused(words.step(&word, WordInput::Defer)),
        said(
            "word_deferred_already",
            "word merge-approved/T12/1001 is deferred already"
        )
    );
    assert_eq!(words.step(&word, WordInput::Void), Ok(WordState::Voided));
    assert_eq!(
        refused(words.step(&word, WordInput::Log)),
        said(
            "word_voided_already",
            "word merge-approved/T12/1001 is void"
        )
    );
    assert_eq!(
        refused(words.step(&word, WordInput::Confirm)),
        said(
            "word_voided_already",
            "word merge-approved/T12/1001 is void"
        )
    );
    assert_eq!(words.state(&word), Some(WordState::Voided));
    Ok(())
}

#[test]
fn a_word_id_takes_a_word_kind_a_task_or_team_and_a_message_id() -> Result<(), String> {
    assert_eq!(
        WORD_KINDS,
        [
            "answered",
            "merge-approved",
            "plan-approved",
            "merge-default-restored",
            "merge-delegated",
            "resumed",
            "retro-schedule",
            "architecture-schedule",
            "proposal-approved",
        ]
    );
    for kind in WORD_KINDS {
        for task in ["T12", "team"] {
            let text = format!("{kind}/{task}/1001");
            let word = id(&text)?;
            assert_eq!(word.as_str(), text);
            assert_eq!(word.kind(), *kind);
            assert_eq!(
                serde_json::from_value::<WordId>(json!(text)).map_err(|error| error.to_string())?,
                word
            );
        }
    }
    let task = TaskId::new("T12").map_err(|error| error.to_string())?;
    let source = DoorRef::discord("1001").map_err(|error| error.to_string())?;
    assert_eq!(
        WordId::of("resumed", &task, &source).map_err(|error| error.to_string())?,
        id("resumed/T12/1001")?
    );
    for text in [
        "",
        "merge-approved",
        "merge-approved/T12",
        "held/T12/1",
        "plan-approval-withdrawn/T12/1",
        "merge-approved/T0/1",
        "merge-approved/x/1",
        "merge-approved/T12/",
        "merge-approved/T12/12a",
        "merge-approved/T12/1/2",
    ] {
        assert_eq!(
            WordId::new(text).map_err(|error| (error.class, error.reason)),
            Err((
                Class::Refused,
                Reason::from(IdReason::InvalidWordId(text.to_owned()))
            )),
            "{text}"
        );
    }
    assert_eq!(
        WordId::new("held/T12/1").map_err(|error| error.to_string()),
        Err("'held/T12/1' is not a word id, which looks like <the word's kind>/<task>/<its message id>".to_owned())
    );
    Ok(())
}

#[test]
fn a_words_act_key_is_its_word_id_and_a_digest_of_its_line_less_ts_in_any_field_order()
-> Result<(), String> {
    let word = id("merge-approved/T12/1001")?;
    let line = json!({
        "ts": "2026-12-07T10:00:00Z",
        "task": "T12",
        "event": "merge-approved",
        "url": "https://github.com/a/b/pull/1",
        "head": "0123456789abcdef0123456789abcdef01234567",
        "message": {"door": "discord", "id": "1001"},
    });
    let key = ActKey::word(&word, &line);
    let (prefix, digest) = key
        .as_str()
        .rsplit_once('/')
        .ok_or_else(|| key.to_string())?;
    assert_eq!(prefix, word.as_str());
    assert_eq!(digest.len(), 12);
    assert!(
        digest
            .chars()
            .all(|digit| digit.is_ascii_hexdigit() && !digit.is_ascii_uppercase())
    );
    assert_eq!(key.to_string(), key.as_str());
    let reordered = json!({
        "message": {"id": "1001", "door": "discord"},
        "head": "0123456789abcdef0123456789abcdef01234567",
        "url": "https://github.com/a/b/pull/1",
        "event": "merge-approved",
        "task": "T12",
        "ts": "2026-12-08T11:30:00Z",
    });
    assert_eq!(ActKey::word(&word, &reordered), key);
    let mut without_ts = line.clone();
    if let Some(fields) = without_ts.as_object_mut() {
        fields.remove("ts");
    }
    assert_eq!(ActKey::word(&word, &without_ts), key);
    for (field, other) in [
        ("url", json!("https://github.com/a/b/pull/2")),
        ("head", json!("1123456789abcdef0123456789abcdef01234567")),
        ("message", json!({"door": "discord", "id": "1002"})),
        ("note", json!("again")),
    ] {
        let mut changed = line.clone();
        if let Some(fields) = changed.as_object_mut() {
            fields.insert(field.to_owned(), other);
        }
        assert_ne!(ActKey::word(&word, &changed), key, "{field}");
    }
    Ok(())
}

#[test]
fn an_answers_act_key_is_answered_its_task_its_message_and_its_ask_with_no_digest()
-> Result<(), String> {
    let task = TaskId::new("T12").map_err(|error| error.to_string())?;
    let ask = AskId::new("sign-in").map_err(|error| error.to_string())?;
    let message = DoorRef::discord("1001").map_err(|error| error.to_string())?;
    let key = ActKey::answer(&task, &ask, &message);
    assert_eq!(key.as_str(), "answered/T12/1001/sign-in");
    let team = TaskId::new("team").map_err(|error| error.to_string())?;
    assert_eq!(
        ActKey::answer(&team, &ask, &message).as_str(),
        "answered/team/1001/sign-in"
    );
    Ok(())
}

#[test]
fn a_day_verbs_act_key_is_day_its_message_its_verb_and_the_digest_of_its_arguments_sorted()
-> Result<(), String> {
    let message = DoorRef::discord("1001").map_err(|error| error.to_string())?;
    let add = ActKey::day(&message, "add", &json!({"item": 1}));
    assert_eq!(add.as_str(), "day/1001/add/8a90f2b60908");
    let date = ActKey::day(
        &message,
        "date",
        &json!({"number": 2, "date": "2026-12-20"}),
    );
    assert_eq!(date.as_str(), "day/1001/date/ade5a729c14b");
    assert_eq!(
        ActKey::day(
            &message,
            "date",
            &json!({"date": "2026-12-20", "number": 2})
        ),
        date
    );
    let other = DoorRef::discord("1002").map_err(|error| error.to_string())?;
    assert_ne!(ActKey::day(&other, "add", &json!({"item": 1})), add);
    assert_ne!(ActKey::day(&message, "done", &json!({"item": 1})), add);
    assert_ne!(ActKey::day(&message, "add", &json!({"item": 2})), add);
    Ok(())
}

#[test]
fn a_second_line_of_a_word_held_logs_nothing_new_and_leaves_its_state() -> Result<(), String> {
    let approved = |pr: &str| {
        event(
            "T12",
            "merge-approved",
            &json!({"url": format!("https://github.com/a/b/pull/{pr}"), "message": message("12")}),
        )
    };
    let word = id("merge-approved/T12/12")?;
    let mut words = Words::new();
    for pr in ["1", "2"] {
        assert_eq!(words.apply(&approved(pr)?), Some(Ok(WordState::Logged)));
    }
    assert_eq!(words.step(&word, WordInput::Defer), Ok(WordState::Deferred));
    assert_eq!(words.apply(&approved("3")?), Some(Ok(WordState::Deferred)));
    assert_eq!(words.state(&word), Some(WordState::Deferred));
    let other = id("merge-approved/T12/13")?;
    let another = event(
        "T12",
        "merge-approved",
        &json!({"url": "https://github.com/a/b/pull/4", "message": message("13")}),
    )?;
    assert_eq!(words.apply(&another), Some(Ok(WordState::Logged)));
    assert_eq!(words.state(&word), Some(WordState::Deferred));
    assert_eq!(words.step(&word, WordInput::Void), Ok(WordState::Voided));
    let refused = words
        .apply(&approved("5")?)
        .and_then(Result::err)
        .map(|error| error.reason.id().to_owned());
    assert_eq!(refused.as_deref(), Some("word_voided_already"));
    assert_eq!(words.state(&word), Some(WordState::Voided));
    assert_eq!(words.state(&other), Some(WordState::Logged));
    Ok(())
}

#[test]
fn the_fold_logs_each_word_line_with_a_message_and_steps_the_word_lines() -> Result<(), String> {
    let events = [
        event(
            "T12",
            "answered",
            &json!({"id": "plan", "answer": "yes", "message": message("11")}),
        )?,
        event(
            "T12",
            "answered",
            &json!({"id": "q", "answer": "no message"}),
        )?,
        event(
            "T12",
            "merge-approved",
            &json!({"url": "https://github.com/a/b/pull/1", "message": message("12")}),
        )?,
        event(
            "T12",
            "plan-approved",
            &json!({"by": "Daniel", "ask": "plan", "message": message("13")}),
        )?,
        event("T12", "plan-approved", &json!({"by": "coordinator"}))?,
        event(
            "T12",
            "merge-default-restored",
            &json!({"scope": "agent-team", "message": message("14"), "channel": message("99")}),
        )?,
        event(
            "T12",
            "merge-delegated",
            &json!({"message": message("18"), "channel": message("99")}),
        )?,
        event(
            "T12",
            "resumed",
            &json!({"id": "held-1", "message": message("15")}),
        )?,
        event("T12", "resumed", &json!({"id": "paused-1"}))?,
        event(
            "team",
            "retro-schedule",
            &json!({"every_hours": 24, "message": message("16")}),
        )?,
        event(
            "team",
            "architecture-schedule",
            &json!({"every_hours": 168, "message": message("17")}),
        )?,
        event(
            "team",
            "proposal-approved",
            &json!({"proposal": "a-slug", "by": "daniel", "message": message("20")}),
        )?,
        event(
            "team",
            "proposal-approved",
            &json!({"proposal": "a-slug", "by": "coordinator"}),
        )?,
        event(
            "T12",
            "held",
            &json!({"reason": "wait", "message": message("18")}),
        )?,
        event(
            "T12",
            "plan-approval-withdrawn",
            &json!({"message": message("19")}),
        )?,
        event(
            "T12",
            "word-deferred",
            &json!({"word": "merge-approved/T12/12", "reason": "door-discord is down"}),
        )?,
        event(
            "T12",
            "word-confirmed",
            &json!({"word": "merge-approved/T12/12"}),
        )?,
        event(
            "T12",
            "word-voided",
            &json!({"word": "plan-approved/T12/13", "reason": "edited"}),
        )?,
        event(
            "T12",
            "word-deferred",
            &json!({"word": "resumed/T12/15", "reason": "door-discord is down"}),
        )?,
        event("T12", "word-confirmed", &json!({"word": "answered/T12/11"}))?,
        event(
            "T12",
            "word-voided",
            &json!({"word": "answered/T12/99", "reason": "deleted"}),
        )?,
    ];
    let words = Words::fold(&events);
    assert_eq!(
        words
            .words()
            .map(|(word, state)| format!("{word} {}", state.name()))
            .collect::<Vec<_>>(),
        [
            "answered/T12/11 logged",
            "merge-approved/T12/12 logged",
            "plan-approved/T12/13 voided",
            "merge-default-restored/T12/14 logged",
            "merge-delegated/T12/18 logged",
            "resumed/T12/15 deferred",
            "retro-schedule/team/16 logged",
            "architecture-schedule/team/17 logged",
            "proposal-approved/team/20 logged",
        ]
    );
    let mut stepped = Words::new();
    let outcomes: Vec<Option<bool>> = events
        .iter()
        .map(|event| stepped.apply(event).map(|outcome| outcome.is_ok()))
        .collect();
    assert_eq!(stepped, words);
    assert_eq!(
        outcomes,
        [
            Some(true),
            None,
            Some(true),
            Some(true),
            None,
            Some(true),
            Some(true),
            Some(true),
            None,
            Some(true),
            Some(true),
            Some(true),
            None,
            None,
            None,
            Some(true),
            Some(true),
            Some(true),
            Some(true),
            Some(false),
            Some(false),
        ]
    );
    Ok(())
}

proptest! {
    #[test]
    fn the_machine_moves_only_along_its_table(
        steps in prop::collection::vec((0..3usize, 0..4usize), 0..80),
    ) {
        let keys: Vec<WordId> = [
            "merge-approved/T1/1",
            "answered/T1/2",
            "retro-schedule/team/3",
        ]
        .into_iter()
        .filter_map(|text| WordId::new(text).ok())
        .collect();
        prop_assert_eq!(keys.len(), 3);
        let mut words = Words::new();
        let mut model: Vec<Option<WordState>> = vec![None; keys.len()];
        for (which, input) in steps {
            let input = WordInput::ALL[input];
            let row = TABLE.iter().find(|row| row.from == model[which] && row.input == input);
            prop_assert!(row.is_some());
            let outcome = words.step(&keys[which], input);
            match row.map(|row| row.to) {
                Some(Ok(state)) => {
                    prop_assert_eq!(outcome, Ok(state));
                    model[which] = Some(state);
                }
                Some(Err(refusal)) => {
                    prop_assert_eq!(outcome, Err(refusal.error(&keys[which])));
                }
                None => prop_assert!(false),
            }
            for (known, state) in keys.iter().zip(&model) {
                prop_assert_eq!(words.state(known), *state);
            }
        }
    }
}
