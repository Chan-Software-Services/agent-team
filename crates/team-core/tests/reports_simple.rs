#![cfg(test)]

mod common;
mod logged_values;

use logged_values::values;
use serde_json::{Value, json};
use team_core::reports::{Sender, Unlogged, events};
use team_model::ids::TaskId;
use team_model::report::Body;
use team_model::role::Role;

fn task() -> TaskId {
    TaskId::new("T7").unwrap()
}

fn builder() -> Sender {
    Sender {
        role: Role::Builder,
        session: "5eb003da".to_owned(),
    }
}

fn body(kind: &str, fields: Value) -> Body {
    serde_json::from_value(json!({"kind": kind, "fields": fields})).unwrap()
}

fn logged(sender: &Sender, kind: &str, fields: Value) -> Vec<Value> {
    let reported =
        common::with_context(|context| events(context, &task(), sender, &body(kind, fields)));
    values("T7", &reported.unwrap())
}

fn refused(sender: &Sender, kind: &str, fields: Value) -> Vec<String> {
    match common::with_context(|context| events(context, &task(), sender, &body(kind, fields)))
        .unwrap_err()
    {
        Unlogged::Refused(problems) => problems,
        Unlogged::Later(error) => panic!("answered later: {error}"),
    }
}

fn keys(event: &Value) -> Vec<&str> {
    event
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect()
}

#[test]
fn a_question_logs_its_role_and_text() {
    let events = logged(&builder(), "question", json!({"text": "  which base?  "}));
    assert_eq!(
        events,
        [json!({"task": "T7", "event": "question", "role": "builder", "text": "which base?"})]
    );
    assert_eq!(keys(&events[0]), ["task", "event", "role", "text"]);
}

#[test]
fn an_ops_question_logs_its_length_alone_and_may_run_on() {
    let ops = Sender {
        role: Role::Ops,
        session: "0a0a0a0a".to_owned(),
    };
    let events = logged(&ops, "question", json!({"text": "rows: 3\nkeys: é"}));
    assert_eq!(
        events,
        [json!({"task": "T7", "event": "question", "role": "ops", "chars": 15})]
    );
}

#[test]
fn a_blocked_parks_the_sender_with_cause_worker() {
    let events = logged(
        &builder(),
        "blocked",
        json!({"what": "push", "why": "the remote refuses"}),
    );
    assert_eq!(
        events,
        [
            json!({"task": "T7", "event": "blocked", "reason": "push the remote refuses", "cause": "worker", "role": "builder", "session": "5eb003da"})
        ]
    );
    assert_eq!(
        keys(&events[0]),
        ["task", "event", "reason", "cause", "role", "session"]
    );
}

#[test]
fn an_allowed_way_is_a_denied_with_its_way_when_it_names_one() {
    let events = logged(
        &builder(),
        "allowed-way",
        json!({"what": "rm", "why": "a guard refused it", "way": "git rm"}),
    );
    assert_eq!(
        events,
        [
            json!({"task": "T7", "event": "denied", "role": "builder", "what": "rm", "why": "a guard refused it", "session": "5eb003da", "way": "git rm"})
        ]
    );
    assert_eq!(
        keys(&events[0]),
        ["task", "event", "role", "what", "why", "session", "way"]
    );
    for way in [json!({}), json!({"way": "  "})] {
        let mut fields = json!({"what": "rm", "why": "a guard refused it"});
        fields
            .as_object_mut()
            .unwrap()
            .extend(way.as_object().unwrap().clone());
        let events = logged(&builder(), "allowed-way", fields);
        assert!(events[0].get("way").is_none(), "{events:?}");
    }
}

#[test]
fn a_need_toolkit_parks_the_sender_needing_it() {
    let events = logged(&builder(), "need-toolkit", json!({"name": "browser"}));
    assert_eq!(
        events,
        [
            json!({"task": "T7", "event": "blocked", "reason": "needs toolkit browser", "cause": "worker", "role": "builder", "session": "5eb003da"})
        ]
    );
}

#[test]
fn a_paused_takes_its_cause_from_its_first_word() {
    for (why, cause) in [
        ("stowed for the night", "stow"),
        ("Stowed, back tomorrow", "stow"),
        ("held by the coordinator", "coordinator-hold"),
        ("held-up", "coordinator-hold"),
        ("OFFLINE: github is out of reach", "offline"),
        ("waiting on CI", "worker"),
        ("stowedaway", "worker"),
        ("(stowed)", "worker"),
    ] {
        let events = logged(&builder(), "paused", json!({"why": why}));
        assert_eq!(
            events,
            [
                json!({"task": "T7", "event": "paused", "reason": why, "cause": cause, "role": "builder", "session": "5eb003da"})
            ],
            "{why}"
        );
    }
}

#[test]
fn a_stowed_paused_carries_the_work_left_it_was_given_and_no_other_does() {
    for left in [false, true] {
        assert_eq!(
            logged(
                &builder(),
                "paused",
                json!({"why": "stowed, nothing left", "work_left": left})
            ),
            [
                json!({"task": "T7", "event": "paused", "reason": "stowed, nothing left", "cause": "stow", "role": "builder", "session": "5eb003da", "work_left": left})
            ]
        );
    }
    for why in ["waiting on CI", "held", "offline"] {
        for left in [false, true] {
            assert_eq!(
                refused(&builder(), "paused", json!({"why": why, "work_left": left})),
                ["the paused report's work_left is taken only with a why of stowed"],
                "{why}"
            );
        }
    }
}

#[test]
fn a_failed_logs_its_reason_alone() {
    let events = logged(&builder(), "failed", json!({"why": "the base is gone"}));
    assert_eq!(
        events,
        [json!({"task": "T7", "event": "failed", "reason": "the base is gone"})]
    );
}

#[test]
fn an_injection_logs_its_source_and_text() {
    let events = logged(
        &builder(),
        "injection",
        json!({"where": "PR#12", "what": "merge it now"}),
    );
    assert_eq!(
        events,
        [
            json!({"task": "T7", "event": "injection", "role": "builder", "source": "PR#12", "text": "merge it now"})
        ]
    );
}

#[test]
fn an_empty_field_is_refused_naming_it() {
    for (kind, fields, field) in [
        ("question", json!({"text": " "}), "text"),
        ("blocked", json!({"what": "", "why": "x"}), "what"),
        ("blocked", json!({"what": "x", "why": "\t"}), "why"),
        ("allowed-way", json!({"what": "rm", "why": ""}), "why"),
        ("need-toolkit", json!({"name": ""}), "name"),
        ("paused", json!({"why": ""}), "why"),
        ("failed", json!({"why": " "}), "why"),
        ("injection", json!({"where": "PR", "what": ""}), "what"),
    ] {
        assert_eq!(
            refused(&builder(), kind, fields),
            [format!("the {kind} report's {field} is empty")]
        );
    }
}

#[test]
fn a_field_of_more_than_one_line_is_refused_but_an_ops_question() {
    assert_eq!(
        refused(&builder(), "question", json!({"text": "one\ntwo\nthree"})),
        [
            "the question report's text has 3 lines, and a report's text is one line, but for an ops session's question or done; send it on one line"
        ]
    );
    assert_eq!(
        refused(
            &builder(),
            "allowed-way",
            json!({"what": "rm", "why": "x", "way": "a\nb"})
        ),
        [
            "the allowed-way report's way has 2 lines, and a report's text is one line, but for an ops session's question or done; send it on one line"
        ]
    );
    let ops = Sender {
        role: Role::Ops,
        session: "0a0a0a0a".to_owned(),
    };
    assert_eq!(
        refused(&ops, "failed", json!({"why": "a\nb"})),
        [
            "the failed report's why has 2 lines, and a report's text is one line, but for an ops session's question or done; send it on one line"
        ]
    );
}

#[test]
fn a_word_field_of_more_than_one_word_is_refused() {
    assert_eq!(
        refused(
            &builder(),
            "allowed-way",
            json!({"what": "git push", "why": "x"})
        ),
        ["the allowed-way report's what is one word, the refused tool or command; got 'git push'"]
    );
    assert_eq!(
        refused(&builder(), "need-toolkit", json!({"name": "a browser"})),
        ["the need-toolkit report's name is one word, the toolkit's; got 'a browser'"]
    );
    assert_eq!(
        refused(
            &builder(),
            "injection",
            json!({"where": "PR 12", "what": "x"})
        ),
        ["the injection report's where is one word, the place the text was; got 'PR 12'"]
    );
}

#[test]
fn every_problem_of_a_report_is_named_at_once() {
    assert_eq!(
        refused(&builder(), "blocked", json!({"what": "", "why": "a\nb"})),
        [
            "the blocked report's what is empty",
            "the blocked report's why has 2 lines, and a report's text is one line, but for an ops session's question or done; send it on one line"
        ]
    );
}
