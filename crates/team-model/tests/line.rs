#![cfg(test)]

use std::collections::BTreeSet;
use std::path::PathBuf;

use serde_json::{Map, Value};
use team_model::event::{NewEvent, compact};
use team_model::upcast::{CURRENT_VERSION, upcast};

const TS_LAST: &str = "its writer put ts after the fields";
const MESSAGE_LAST: &str = "its writer put the message, then ts, after the optional fields";
const POSTED_LAST: &str = "its writer put ts, then the message, after the fields";
const NUMBER_LAST: &str = "its writer put the item's number after the act's key";
const WORD_FIRST: &str = "its writer put the word before the kind";
const PLACE_FIRST: &str = "an owe's writer put where before since and key last";
const BODY_LAST: &str = "the queue's writer put the body after the optional fields";
const LINE_FIRST: &str = "the move of waiting.json put an item's line before its id";
const PAIRS_GIVEN: &str = "a gate report's pairs are read and written as given, never typed first";
const NOTE_FIRST: &str = "its writer put the note before the report's fields";

const REORDERED: [(&str, &str, &str); 21] = [
    ("answered", "id answer message act_key item", NUMBER_LAST),
    ("asked", "id text message", TS_LAST),
    ("asked", "id text script sha256 message", MESSAGE_LAST),
    ("asked", "id text tickets message", MESSAGE_LAST),
    (
        "attachment-posted",
        "conversation_kind conversation message file",
        TS_LAST,
    ),
    (
        "gate-run",
        "approved cause head minutes note outcome run report_id report_kind report_session",
        PAIRS_GIVEN,
    ),
    (
        "gate-run",
        "head outcome run report_id report_kind report_session",
        PAIRS_GIVEN,
    ),
    ("inbox-posted", "place messages items note", LINE_FIRST),
    (
        "item-opened",
        "item kind owes waits text where since close key",
        PLACE_FIRST,
    ),
    (
        "item-opened",
        "item kind owes waits text where since key",
        PLACE_FIRST,
    ),
    (
        "item-opened",
        "item kind owes waits text where since review key",
        PLACE_FIRST,
    ),
    (
        "proposal-amended",
        "proposal path after waits from body",
        BODY_LAST,
    ),
    (
        "proposal-proposed",
        "proposal kind project summary priority size after from guarded alone takes body",
        BODY_LAST,
    ),
    (
        "proposal-proposed",
        "proposal kind project summary priority size from body",
        BODY_LAST,
    ),
    (
        "proposal-proposed",
        "proposal kind project summary priority size from guarded alone body",
        BODY_LAST,
    ),
    ("question", "role chars message", POSTED_LAST),
    ("question", "role text", TS_LAST),
    (
        "ticket-done",
        "ticket commits note report_id report_kind report_session",
        NOTE_FIRST,
    ),
    ("word-confirmed", "word", WORD_FIRST),
    ("word-deferred", "word reason", WORD_FIRST),
    ("word-voided", "word reason", WORD_FIRST),
];

fn written() -> Vec<String> {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../tests/fixtures/ledger-shapes/written-v3.jsonl");
    std::fs::read_to_string(&path)
        .expect("the fixture reads")
        .lines()
        .map(|line| {
            line.replace(
                r#","v":3,"prev":"#,
                &format!(r#","v":{CURRENT_VERSION},"prev":"#),
            )
        })
        .collect()
}

fn object(line: &str) -> Map<String, Value> {
    match serde_json::from_str(line) {
        Ok(Value::Object(object)) => object,
        other => panic!("not a JSON object: {other:?}"),
    }
}

fn text(object: &Map<String, Value>, key: &str) -> String {
    object[key].as_str().expect("a string").to_owned()
}

fn serialized(line: &str) -> String {
    let given = object(line);
    let event = upcast(1, &Value::Object(given.clone())).expect("the line reads");
    NewEvent::new(&event.ts, &event.task, event.kind)
        .line(&text(&given, "writer"), &text(&given, "prev"))
        .expect("the event serializes")
}

fn shape(line: &str) -> (String, String) {
    let given = object(line);
    let fields: Vec<&str> = given
        .keys()
        .map(String::as_str)
        .filter(|key| !["ts", "task", "event", "writer", "v", "prev"].contains(key))
        .collect();
    (text(&given, "event"), fields.join(" "))
}

#[test]
fn the_one_serializer_new_events_line_keeps_each_written_lines_bytes_but_the_reordered_kinds() {
    let mut reordered = BTreeSet::new();
    for line in written() {
        let now = serialized(&line);
        assert_eq!(
            Value::Object(object(&now)),
            Value::Object(object(&line)),
            "the fields and values"
        );
        if now != line {
            reordered.insert(shape(&line));
        }
    }
    let named: BTreeSet<(String, String)> = REORDERED
        .iter()
        .map(|(kind, fields, _)| ((*kind).to_owned(), (*fields).to_owned()))
        .collect();
    assert_eq!(reordered, named);
}

#[test]
fn a_line_read_from_bash_keeps_its_own_order_its_nulls_and_its_unknown_fields() {
    for line in written() {
        let mut given = object(&line);
        let (writer, prev) = (text(&given, "writer"), text(&given, "prev"));
        for stamped in ["writer", "v", "prev"] {
            given.shift_remove(stamped);
        }
        let event = NewEvent::read(&given, &writer).expect("the line reads");
        assert_eq!(event.line(&writer, &prev).expect("the line writes"), line);
    }
    let given = object(
        r#"{"reason":"done","event":"proposal-dropped","extra":null,"task":"team","proposal":"a","ts":"2026-10-01T00:00:00Z"}"#,
    );
    let event = NewEvent::read(&given, "team-queue").expect("the line reads");
    assert_eq!(
        event.line("team-queue", "0").expect("the line writes"),
        format!(
            r#"{{"reason":"done","event":"proposal-dropped","extra":null,"task":"team","proposal":"a","ts":"2026-10-01T00:00:00Z","writer":"team-queue","v":{CURRENT_VERSION},"prev":"0"}}"#
        )
    );
}

#[test]
fn the_compact_form_is_jqs() {
    let past_u64 = format!("1{}1", "0".repeat(19));
    let value: Value = serde_json::from_str(&format!(
        r#"{{"a": "x\u007fy\n\u0001", "b": 1.0, "c": {past_u64}, "d": [1, {{"e": null}}]}}"#
    ))
    .expect("JSON");
    assert_eq!(
        compact(&value),
        format!(r#"{{"a":"x\u007fy\n\u0001","b":1.0,"c":{past_u64},"d":[1,{{"e":null}}]}}"#)
    );
}
