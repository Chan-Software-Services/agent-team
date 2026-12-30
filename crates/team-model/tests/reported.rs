#![cfg(test)]

use serde_json::{Map, Value, json};
use team_model::event::{
    Done, Failed, GatePairs, NewEvent, Pr, ReportStamp, Reported, Review, ReviewVerdict, TicketDone,
};
use team_model::ids::{TaskId, Ts};

const TS: &str = "2026-12-02T21:33:01Z";

fn stamp(kind: &str) -> ReportStamp {
    ReportStamp::new("rep-0001", kind, "5eb003da")
}

fn line(reported: impl Into<Reported>, kind: &str) -> String {
    let ts = Ts::new(TS).unwrap();
    let task = TaskId::new("T7").unwrap();
    let event = match reported.into() {
        Reported::Typed(event) => event.stamped(&ts, &task, &stamp(kind)),
        Reported::Gate(pairs) => {
            let Value::Object(given) = pairs.given(&ts, &task, &stamp(kind)) else {
                panic!("a gate's line is an object");
            };
            NewEvent::read(&given, "teamd").unwrap()
        }
    };
    event.line("teamd", "p").unwrap()
}

fn pairs(value: Value) -> Map<String, Value> {
    match value {
        Value::Object(pairs) => pairs,
        other => panic!("no object: {other}"),
    }
}

#[test]
fn a_reported_event_carries_its_reports_id_kind_and_session_after_its_own_fields() {
    assert_eq!(
        line(Failed::new("gone".to_owned()), "failed"),
        compact(
            r#"{"ts":"2026-12-02T21:33:01Z","task":"T7","event":"failed","reason":"gone","report_id":"rep-0001","report_kind":"failed","report_session":"5eb003da""#
        )
    );
    assert_eq!(
        line(
            Pr::new("https://github.com/o/p/pull/1".to_owned(), "abc".to_owned()),
            "pr"
        ),
        compact(
            r#"{"ts":"2026-12-02T21:33:01Z","task":"T7","event":"pr","url":"https://github.com/o/p/pull/1","head":"abc","report_id":"rep-0001","report_kind":"pr","report_session":"5eb003da""#
        )
    );
}

fn compact(start: &str) -> String {
    let version = team_model::upcast::CURRENT_VERSION;
    format!(r#"{start},"writer":"teamd","v":{version},"prev":"p"}}"#)
}

#[test]
fn a_reports_stamp_replaces_one_its_event_already_held() {
    let mut forged = Done::new("ops".to_owned(), "5eb003da".to_owned());
    forged.report_id = Some("another".to_owned());
    forged.report_session = Some("other".to_owned());
    let stamped: Value = serde_json::from_str(&line(forged, "done")).unwrap();
    assert_eq!(stamped["report_id"], "rep-0001");
    assert_eq!(stamped["report_kind"], "done");
    assert_eq!(stamped["report_session"], "5eb003da");
}

#[test]
fn a_gates_pairs_are_written_in_the_order_given_with_the_pairs_no_field_names() {
    let given = pairs(json!({"extra": "kept", "head": "abc", "outcome": "pushed", "run": "r1"}));
    let gate = GatePairs::read(given).unwrap();
    assert_eq!(
        line(gate, "gate"),
        compact(
            r#"{"ts":"2026-12-02T21:33:01Z","task":"T7","event":"gate-run","extra":"kept","head":"abc","outcome":"pushed","run":"r1","report_id":"rep-0001","report_kind":"gate","report_session":"5eb003da""#
        )
    );
}

#[test]
fn a_gates_pairs_are_held_to_the_contract_and_cannot_name_another_event() {
    let problems = GatePairs::read(pairs(
        json!({"head": "abc", "outcome": "maybe", "run": "r1"}),
    ))
    .unwrap_err();
    assert_eq!(problems.len(), 1, "{problems:?}");
    assert!(problems[0].contains("outcome"), "{problems:?}");
    let forged = pairs(json!({
        "event": "failed", "task": "T9", "ts": "x", "report_id": "y",
        "head": "abc", "outcome": "pushed", "run": "r1"
    }));
    let stamped: Value =
        serde_json::from_str(&line(GatePairs::read(forged).unwrap(), "gate")).unwrap();
    assert_eq!(stamped["event"], "gate-run");
    assert_eq!(stamped["task"], "T7");
    assert_eq!(stamped["ts"], TS);
    assert_eq!(stamped["report_id"], "rep-0001");
}

#[test]
fn a_reported_event_shows_its_kind_and_fields_with_no_stamp() {
    let ticket = TicketDone::new("03".to_owned(), vec![Value::from("abc1234")]);
    let shown = Reported::from(ticket);
    assert_eq!(shown.kind(), "ticket-done");
    assert_eq!(
        shown.fields().unwrap(),
        pairs(json!({"ticket": "03", "commits": ["abc1234"]}))
    );
    let gate = GatePairs::read(pairs(json!({"head": "a", "outcome": "pushed", "run": "r"})));
    let gate = Reported::from(gate.unwrap());
    assert_eq!(gate.kind(), "gate-run");
    assert_eq!(
        gate.fields().unwrap(),
        pairs(json!({"head": "a", "outcome": "pushed", "run": "r"}))
    );
}

#[test]
fn a_pending_review_is_its_task_and_kind_then_the_fields_the_verdict_recorded() {
    let mut review = Review::new(ReviewVerdict::Pass, "abc".to_owned());
    review.guarded = Some(Vec::new());
    let pending = Review::pending("T7", &review.recorded().unwrap());
    assert_eq!(
        pending.to_string(),
        r#"{"task":"T7","event":"review","verdict":"pass","head":"abc","guarded":[]}"#
    );
}
