#![cfg(test)]

mod common;

use std::fs;

use serde_json::{Value, json};
use team_core::reports::outbox::{self, Handling, event_line, waiting, worktree_sessions};
use team_model::ids::TaskId;
use team_model::report::Outcome;
use team_model::session::{SessionLife, TaskSession};

const WORKTREE: &str = "/work/T7-03";
const ID: &str = "20261202T213300Z-0a1b2c";

fn session(task: &str, role: &str, ticket: Option<&str>, id: &str, worktree: &str) -> TaskSession {
    TaskSession {
        task: TaskId::new(task).unwrap(),
        session: id.to_owned(),
        role: role.to_owned(),
        ticket: ticket.map(str::to_owned),
        worktree: worktree.to_owned(),
        project: Some("agent-team".to_owned()),
        brief: None,
        life: SessionLife::Launched,
    }
}

fn builder() -> TaskSession {
    session("T7", "builder", Some("03"), "5eb003da", WORKTREE)
}

fn report(fields: Value) -> Vec<u8> {
    let mut report = json!({
        "id": ID,
        "task": "T7",
        "session": "T7-builder-03",
        "session_id": "5eb003da-bfb3-402f-8475-d809ef932113",
        "kind": "failed",
        "fields": {"why": "the base is gone"},
        "at": "2026-12-02T21:33:00Z"
    });
    for (key, value) in fields.as_object().unwrap() {
        if value.is_null() {
            report.as_object_mut().unwrap().remove(key);
        } else {
            report[key] = value.clone();
        }
    }
    serde_json::to_vec(&report).unwrap()
}

fn handle(id: &str, bytes: &[u8], worktree: &str, candidates: &[TaskSession]) -> Handling {
    common::with_context(|context| outbox::handle(context, id, bytes, worktree, candidates))
}

fn problems(handling: Handling) -> Vec<String> {
    match handling {
        Handling::Refused(verdict) => {
            assert_eq!(verdict.outcome, Outcome::Refused);
            assert!(verdict.events.is_empty());
            verdict.problems
        }
        Handling::Append { events, .. } => panic!("appended {events:?}"),
        Handling::Review(review) => panic!("held for review {review:?}"),
    }
}

#[test]
fn the_reports_waiting_are_those_with_no_verdict_oldest_first() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path();
    for name in [
        "20261202T213301Z-000002.json",
        "20261202T213300Z-000001.json",
        "20261202T213302Z-000003.json",
        "20261202T213302Z-000003.verdict.json",
        ".20261202T213303Z-000004.json.1.tmp",
        ".hidden.json",
        "notes.txt",
    ] {
        fs::write(dir.join(name), "{}").unwrap();
    }
    fs::create_dir(dir.join("folder.json")).unwrap();
    assert_eq!(
        waiting(dir),
        ["20261202T213300Z-000001", "20261202T213301Z-000002"]
    );
    assert!(waiting(&dir.join("missing")).is_empty());
}

#[test]
fn the_sessions_of_a_worktree_are_the_live_launches_in_it() {
    let sessions = [
        builder(),
        session("T7", "reviewer", None, "0b0b0b0b", "/work/T7-review"),
        session("T8", "builder", Some("01"), "0c0c0c0c", WORKTREE),
    ];
    let found = worktree_sessions(&sessions, WORKTREE);
    assert_eq!(found.len(), 2);
    assert_eq!(found[0].session, "5eb003da");
    assert_eq!(found[1].session, "0c0c0c0c");
}

#[test]
fn a_report_from_its_worktrees_launch_appends_its_events_by_its_id() {
    let handling = handle(ID, &report(json!({})), WORKTREE, &[builder()]);
    let Handling::Append { task, id, events } = handling else {
        panic!("{handling:?}");
    };
    assert_eq!(task.as_str(), "T7");
    assert_eq!(id, ID);
    assert_eq!(
        events,
        [json!({"task": "T7", "event": "failed", "reason": "the base is gone"})]
    );
}

#[test]
fn the_sender_is_found_by_session_id_else_by_session_name() {
    let other = session("T7", "builder", Some("04"), "0d0d0d0d", WORKTREE);
    let by_id = report(
        json!({"session": "T7-builder-04", "kind": "need-toolkit", "fields": {"name": "browser"}}),
    );
    let Handling::Append { events, .. } = handle(ID, &by_id, WORKTREE, &[other.clone(), builder()])
    else {
        panic!("not appended");
    };
    assert_eq!(events[0]["session"], "5eb003da");
    let by_name =
        report(json!({"session_id": null, "kind": "need-toolkit", "fields": {"name": "browser"}}));
    let Handling::Append { events, .. } = handle(ID, &by_name, WORKTREE, &[other, builder()])
    else {
        panic!("not appended");
    };
    assert_eq!(events[0]["session"], "5eb003da");
}

#[test]
fn a_report_from_no_live_launch_of_its_worktree_is_refused() {
    let stranger = report(json!({
        "session": "T7-builder-04",
        "session_id": "0d0d0d0d-0000-4000-8000-000000000000"
    }));
    assert_eq!(
        problems(handle(ID, &stranger, WORKTREE, &[builder()])),
        ["T7-builder-04 is no live launch of T7 in /work/T7-03"]
    );
    assert_eq!(
        problems(handle(ID, &report(json!({})), WORKTREE, &[])),
        ["T7-builder-03 is no live launch of T7 in /work/T7-03"]
    );
}

#[test]
fn a_report_whose_session_id_names_an_ended_launch_of_its_worktree_is_refused_not_taken_by_name() {
    let ended = TaskSession {
        life: SessionLife::Ended,
        ..builder()
    };
    let later = session("T7", "builder", Some("03"), "0e0e0e0e", WORKTREE);
    assert_eq!(
        problems(handle(
            ID,
            &report(json!({})),
            WORKTREE,
            &[ended, later.clone()]
        )),
        [
            "T7-builder-03 (5eb003da) is a launch of T7 that has ended, so its report is not taken; T7-builder-03 is now 0e0e0e0e"
        ]
    );
    let cleared = report(json!({"session_id": "0f0f0f0f-0000-4000-8000-000000000000"}));
    let Handling::Append { events, .. } = handle(ID, &cleared, WORKTREE, &[later]) else {
        panic!("not appended");
    };
    assert_eq!(events[0]["event"], "failed");
}

#[test]
fn a_report_naming_another_task_is_refused() {
    let verdict = handle(ID, &report(json!({"task": "T8"})), WORKTREE, &[builder()]);
    let Handling::Refused(verdict) = verdict else {
        panic!("{verdict:?}");
    };
    assert_eq!(
        verdict.problems,
        ["the report's task is T8, and T7-builder-03's launch is of T7"]
    );
    assert_eq!(verdict.next, format!("team-next T7 --report {ID}"));
}

#[test]
fn a_report_that_does_not_read_or_names_another_id_is_refused() {
    let unreadable = problems(handle(ID, b"{not json", WORKTREE, &[builder()]));
    assert_eq!(unreadable.len(), 1);
    assert!(
        unreadable[0].starts_with("the report does not read: "),
        "{unreadable:?}"
    );
    let unknown = problems(handle(
        ID,
        &report(json!({"kind": "shrug"})),
        WORKTREE,
        &[builder()],
    ));
    assert!(unknown[0].contains("shrug"), "{unknown:?}");
    assert_eq!(
        problems(handle(
            "20261202T213300Z-ffffff",
            &report(json!({})),
            WORKTREE,
            &[builder()]
        )),
        [format!(
            "the report's id is {ID}, and its file is 20261202T213300Z-ffffff.json"
        )]
    );
}

#[test]
fn a_refused_reports_verdict_names_the_task_of_its_worktree_when_it_names_none() {
    let Handling::Refused(verdict) = handle(ID, b"[]", WORKTREE, &[builder()]) else {
        panic!("not refused");
    };
    assert_eq!(verdict.id, ID);
    assert_eq!(verdict.next, format!("team-next T7 --report {ID}"));
}

#[test]
fn a_kinds_own_refusals_are_the_verdicts_problems() {
    assert_eq!(
        problems(handle(
            ID,
            &report(json!({"fields": {"why": " "}})),
            WORKTREE,
            &[builder()]
        )),
        ["the failed report's why is empty"]
    );
}

#[test]
fn an_event_line_is_stamped_first_and_carries_the_report_id_last() {
    let line = event_line(
        &json!({"task": "T7", "event": "failed", "reason": "gone"}),
        ID,
        "2026-12-02T21:33:01Z",
    );
    assert_eq!(
        line,
        format!(
            r#"{{"ts":"2026-12-02T21:33:01Z","task":"T7","event":"failed","reason":"gone","report_id":"{ID}"}}"#
        )
    );
}
