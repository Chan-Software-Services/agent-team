#![cfg(test)]

mod common;

use serde_json::{Value, json};
use team_core::reports::intake::{self, Caller, Handling, Stamp, attributed, caller, event_line};
use team_harness::listing::SessionListing;
use team_model::ids::TaskId;
use team_model::report::{Outcome, Report};
use team_model::session::{SessionLife, TaskSession};

const WORKTREE: &str = "/work/T7-03";
const ID: &str = "20261202T213300Z-0a1b2c";
const FULL_ID: &str = "5eb003da-bfb3-402f-8475-d809ef932113";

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

fn listing(pid: u32, session_id: &str) -> SessionListing {
    SessionListing {
        id: Some(session_id.chars().take(8).collect()),
        name: None,
        state: None,
        session_id: Some(session_id.to_owned()),
        started_at: None,
        pid: Some(pid),
        cwd: None,
        kind: None,
        status: None,
    }
}

fn report(fields: Value) -> Report {
    let mut report = json!({
        "id": ID,
        "task": "T7",
        "session": "T7-builder-03",
        "session_id": FULL_ID,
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
    serde_json::from_value(report).unwrap()
}

fn from(launch: &TaskSession) -> Caller<'_> {
    Caller {
        launch,
        session_id: Some(FULL_ID.to_owned()),
    }
}

fn handle(report: &Report, caller: &Caller<'_>, known: &[TaskSession]) -> Handling {
    common::with_context(|context| intake::handle(context, report, caller, known))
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
fn the_caller_is_the_launch_whose_claude_process_is_the_nearest_ancestor_of_the_sender() {
    let known = [builder()];
    let listings = [
        listing(40, "0d0d0d0d-0000-4000-8000-000000000000"),
        listing(30, FULL_ID),
    ];
    let found = caller(&[50, 40, 30, 1], &listings, &known).expect("a caller");
    assert_eq!(found.launch, &known[0]);
    assert_eq!(found.session_id.as_deref(), Some(FULL_ID));
    let nearest = [
        listing(50, FULL_ID),
        listing(30, "0d0d0d0d-0000-4000-8000-000000000000"),
    ];
    let other = session("T7", "builder", Some("04"), "0d0d0d0d", WORKTREE);
    let known = [builder(), other];
    assert_eq!(
        caller(&[50, 30, 1], &nearest, &known)
            .expect("a caller")
            .launch,
        &known[0]
    );
}

#[test]
fn a_sender_outside_every_launchs_tree_has_no_caller() {
    let known = [builder()];
    assert!(caller(&[50, 40, 1], &[listing(30, FULL_ID)], &known).is_none());
    assert!(caller(&[50, 30, 1], &[listing(30, FULL_ID)], &[]).is_none());
    assert!(caller(&[], &[listing(30, FULL_ID)], &known).is_none());
}

#[test]
fn a_live_launch_is_preferred_to_an_ended_one_of_the_same_claude_process() {
    let ended = TaskSession {
        life: SessionLife::Ended,
        ..builder()
    };
    let resumed = TaskSession {
        life: SessionLife::Resumed,
        ..builder()
    };
    let known = [ended.clone(), resumed];
    let found = caller(&[30], &[listing(30, FULL_ID)], &known).expect("a caller");
    assert_eq!(found.launch.life, SessionLife::Resumed);
    let known = [ended];
    let found = caller(&[30], &[listing(30, FULL_ID)], &known).expect("a caller");
    assert_eq!(found.launch.life, SessionLife::Ended);
}

#[test]
fn a_report_from_its_launch_appends_its_events_by_its_id() {
    let launch = builder();
    let handling = handle(
        &report(json!({})),
        &from(&launch),
        std::slice::from_ref(&launch),
    );
    let Handling::Append {
        task,
        id,
        events,
        problems,
    } = handling
    else {
        panic!("{handling:?}");
    };
    assert_eq!(task.as_str(), "T7");
    assert_eq!(id, ID);
    assert_eq!(
        events,
        [json!({"task": "T7", "event": "failed", "reason": "the base is gone"})]
    );
    assert_eq!(problems, Vec::<String>::new());
}

#[test]
fn a_report_claiming_another_launchs_name_is_refused() {
    let launch = builder();
    assert_eq!(
        problems(handle(
            &report(json!({"session": "T7-builder-04"})),
            &from(&launch),
            std::slice::from_ref(&launch)
        )),
        ["the report names T7-builder-04, and its sender is T7-builder-03 (5eb003da)"]
    );
}

#[test]
fn a_report_claiming_another_session_id_is_refused() {
    let launch = builder();
    let claimed = "0d0d0d0d-0000-4000-8000-000000000000";
    assert_eq!(
        problems(handle(
            &report(json!({"session_id": claimed})),
            &from(&launch),
            std::slice::from_ref(&launch)
        )),
        [format!(
            "the report names session id {claimed}, and its sender's is {FULL_ID}"
        )]
    );
    let unlisted = Caller {
        launch: &launch,
        session_id: None,
    };
    assert_eq!(
        problems(handle(
            &report(json!({"session_id": claimed})),
            &unlisted,
            std::slice::from_ref(&launch)
        )),
        [format!(
            "the report names session id {claimed}, and its sender's is 5eb003da"
        )]
    );
    let Handling::Append { .. } = handle(&report(json!({"session_id": null})), &from(&launch), &[])
    else {
        panic!("a report naming no session id is taken as its sender's");
    };
}

#[test]
fn a_report_from_an_ended_launch_is_refused() {
    let ended = TaskSession {
        life: SessionLife::Ended,
        ..builder()
    };
    let later = session("T7", "builder", Some("03"), "0e0e0e0e", WORKTREE);
    assert_eq!(
        problems(handle(
            &report(json!({})),
            &from(&ended),
            &[ended.clone(), later]
        )),
        [
            "T7-builder-03 (5eb003da) is a launch of T7 that has ended, so its report is not taken; T7-builder-03 is now 0e0e0e0e"
        ]
    );
}

#[test]
fn a_report_naming_another_task_is_refused() {
    let launch = builder();
    let Handling::Refused(verdict) = handle(
        &report(json!({"task": "T8"})),
        &from(&launch),
        std::slice::from_ref(&launch),
    ) else {
        panic!("not refused");
    };
    assert_eq!(
        verdict.problems,
        ["the report's task is T8, and T7-builder-03's launch is of T7"]
    );
    assert_eq!(verdict.next, format!("team-next T7 --report {ID}"));
}

#[test]
fn a_kinds_own_refusals_are_the_verdicts_problems() {
    let launch = builder();
    assert_eq!(
        problems(handle(
            &report(json!({"fields": {"why": " "}})),
            &from(&launch),
            std::slice::from_ref(&launch)
        )),
        ["the failed report's why is empty"]
    );
}

#[test]
fn a_report_is_kept_as_its_callers_whatever_names_it_left_out() {
    let launch = builder();
    let kept = attributed(&report(json!({"session_id": null})), &from(&launch));
    assert_eq!(kept.session, "T7-builder-03");
    assert_eq!(kept.session_id.as_deref(), Some(FULL_ID));
}

#[test]
fn an_event_line_is_stamped_first_and_carries_the_reports_id_kind_and_session_last() {
    let stamp = Stamp {
        id: ID,
        kind: "failed",
        session: FULL_ID,
    };
    let line = event_line(
        &json!({"task": "T7", "event": "failed", "reason": "gone"}),
        &stamp,
        "2026-12-02T21:33:01Z",
    );
    assert_eq!(
        line,
        format!(
            r#"{{"ts":"2026-12-02T21:33:01Z","task":"T7","event":"failed","reason":"gone","report_id":"{ID}","report_kind":"failed","report_session":"{FULL_ID}"}}"#
        )
    );
    let forged = event_line(
        &json!({"ts": "x", "report_session": "other", "event": "failed", "report_kind": "done", "report_id": "y", "reason": "gone"}),
        &stamp,
        "2026-12-02T21:33:01Z",
    );
    assert_eq!(
        forged,
        format!(
            r#"{{"ts":"2026-12-02T21:33:01Z","event":"failed","reason":"gone","report_id":"{ID}","report_kind":"failed","report_session":"{FULL_ID}"}}"#
        )
    );
}
