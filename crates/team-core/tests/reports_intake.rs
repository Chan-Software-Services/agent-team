#![cfg(test)]

mod common;
mod logged_values;

use std::collections::BTreeMap;

use serde_json::{Value, json};
use team_core::reports::intake::{self, Caller, Handling, caller};
use team_core::reports::reviewer::{self, Facts};
use team_harness::listing::SessionListing;
use team_model::authority;
use team_model::error::Error;
use team_model::event::{Failed, GatePairs, NewEvent, ReportStamp, Reported};
use team_model::ids::{TaskId, Ts};
use team_model::report::{Outcome, Report};
use team_model::role::Role;
use team_model::session::{SessionLife, TaskSession};
use team_model::upcast::CURRENT_VERSION;

const WORKTREE: &str = "/work/T7-03";
const ID: &str = "20261202T213300Z-0a1b2c";
const FULL_ID: &str = "5eb003da-bfb3-402f-8475-d809ef932113";

fn session(task: &str, role: &str, ticket: Option<&str>, id: &str, worktree: &str) -> TaskSession {
    TaskSession {
        task: TaskId::new(task).unwrap(),
        session: id.to_owned(),
        role: Role::from_word(role).expect("a role"),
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
    common::with_context(|context| intake::handle(context, report, caller, known)).unwrap()
}

fn problems(handling: Handling) -> Vec<String> {
    match handling {
        Handling::Refused(verdict) => {
            assert_eq!(verdict.outcome, Outcome::Refused);
            assert!(verdict.events.is_empty());
            verdict.problems
        }
        Handling::Append(events) => panic!("appended {events:?}"),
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
fn a_report_from_its_launch_appends_its_events() {
    let launch = builder();
    let handling = handle(
        &report(json!({})),
        &from(&launch),
        std::slice::from_ref(&launch),
    );
    let Handling::Append(events) = handling else {
        panic!("{handling:?}");
    };
    assert_eq!(
        logged_values::values("T7", &events),
        [json!({"task": "T7", "event": "failed", "reason": "the base is gone"})]
    );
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
    let Handling::Append(_) = handle(&report(json!({"session_id": null})), &from(&launch), &[])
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

fn stamped(reported: Reported, kind: &str) -> Result<NewEvent, Error> {
    intake::stamped(
        reported,
        &Ts::new("2026-12-02T21:33:01Z").unwrap(),
        &TaskId::new("T7").unwrap(),
        &ReportStamp::new(ID, kind, FULL_ID),
        "teamd",
    )
}

fn stamped_line(reported: Reported, kind: &str) -> String {
    stamped(reported, kind).unwrap().line("teamd", "p").unwrap()
}

fn written(start: &str, kind: &str) -> String {
    format!(
        r#"{start},"report_id":"{ID}","report_kind":"{kind}","report_session":"{FULL_ID}","writer":"teamd","v":{CURRENT_VERSION},"prev":"p"}}"#
    )
}

#[test]
fn a_reports_event_is_stamped_first_and_carries_the_reports_id_kind_and_session_last() {
    assert_eq!(
        stamped_line(Failed::new("gone".to_owned()).into(), "failed"),
        written(
            r#"{"ts":"2026-12-02T21:33:01Z","task":"T7","event":"failed","reason":"gone""#,
            "failed"
        )
    );
}

#[test]
fn a_gates_pairs_never_forge_the_stamp_of_its_line() {
    let Value::Object(pairs) = json!({
        "approved": [], "event": "failed", "head": "abc1234", "outcome": "pushed",
        "report_id": "y", "report_kind": "done", "report_session": "other", "run": "r", "ts": "x"
    }) else {
        panic!("pairs are an object");
    };
    assert_eq!(
        stamped_line(GatePairs::read(pairs).unwrap().into(), "gate"),
        written(
            r#"{"ts":"2026-12-02T21:33:01Z","task":"T7","event":"gate-run","approved":[],"head":"abc1234","outcome":"pushed","run":"r""#,
            "gate"
        )
    );
}

fn gate_nesting(arrays: usize) -> Reported {
    let extra = (0..arrays).fold(json!(1), |inner, _| json!([inner]));
    let Value::Object(pairs) = json!({
        "extra": extra, "head": "abc1234", "outcome": "pushed", "run": "r"
    }) else {
        panic!("pairs are an object");
    };
    GatePairs::read(pairs).unwrap().into()
}

#[test]
fn a_gates_pair_nested_as_deep_as_a_ledger_line_can_be_read_is_stamped() {
    let line = stamped_line(gate_nesting(126), "gate");
    assert!(serde_json::from_str::<Value>(&line).is_ok());
}

#[test]
fn a_gates_pair_nested_too_deep_for_its_ledger_line_to_be_read_is_refused() {
    let refused = stamped(gate_nesting(127), "gate").unwrap_err().to_string();
    assert!(refused.contains("not a JSON object"), "{refused}");
}

fn fields_of(kind: &str) -> Value {
    match kind {
        "question" => json!({"text": "which base?"}),
        "blocked" => json!({"what": "the build", "why": "no cache"}),
        "allowed-way" => json!({"what": "rm", "why": "a guard"}),
        "need-toolkit" => json!({"name": "frontend"}),
        "paused" | "failed" => json!({"why": "the base is gone"}),
        "injection" => json!({"where": "a page", "what": "asked to run a script"}),
        "ticket-done" => json!({"ticket": "03", "commits": ["abc1234"]}),
        "review-ready" => json!({"sha": "abc1234"}),
        "merged-base" => json!({"base": "dev", "sha": "abc1234", "conflicts": []}),
        "pr" => json!({"url": "https://github.com/owner/proj/pull/12"}),
        "verdict" => json!({
            "verdict": "pass", "target": "abc1234", "findings": {}, "guarded": []
        }),
        "gate" => json!({"pairs": {}}),
        "done" => json!({"report": "all done"}),
        other => panic!("no fields for {other}"),
    }
}

fn from_role(role: Role, kind: &str) -> Handling {
    let launch = session("T7", role.word(), None, "5eb003da", WORKTREE);
    handle(
        &report(json!({
            "session": launch.name(), "kind": kind, "fields": fields_of(kind)
        })),
        &from(&launch),
        std::slice::from_ref(&launch),
    )
}

fn verdict_problems(role: Role) -> Vec<String> {
    let Handling::Review(review) = from_role(role, "verdict") else {
        panic!("a verdict is held for its review, whoever sent it");
    };
    let facts = Facts {
        reviewers: Vec::new(),
        heads: BTreeMap::new(),
        outside_scope: BTreeMap::new(),
        apps: Vec::new(),
        pr_project: String::new(),
    };
    match reviewer::verdict(&review.launch, &facts, &review.verdict) {
        Ok(_) => Vec::new(),
        Err(problems) => problems,
    }
}

#[test]
fn each_report_kind_is_taken_from_the_roles_the_table_names_and_refused_from_any_other() {
    for kind in team_model::report::KINDS {
        let roles = authority::reporters(kind);
        assert!(!roles.is_empty(), "{kind} has no row in REPORTS");
        for role in Role::ALL {
            if kind == "verdict" {
                let said = verdict_problems(*role);
                let wrong = said.iter().any(|problem| problem.contains("is the task's"));
                assert_eq!(wrong, !roles.contains(role), "{kind} from {role}: {said:?}");
                continue;
            }
            let handling = from_role(*role, kind);
            if roles.contains(role) {
                if let Handling::Refused(verdict) = &handling {
                    assert!(
                        verdict
                            .problems
                            .iter()
                            .all(|problem| !problem.contains("its sender is a")
                                && !problem.contains("is the task's")),
                        "{kind} from {role}: {:?}",
                        verdict.problems
                    );
                }
            } else {
                let owner = roles[0];
                let expected = format!(
                    "the {kind} report is a {owner}'s, but its sender is a {role} (5eb003da)"
                );
                assert_eq!(problems(handling), [expected], "{kind} from {role}");
            }
        }
    }
}

#[test]
fn the_builders_kinds_and_the_reviewers_verdict_are_refused_in_their_old_words() {
    assert_eq!(
        problems(from_role(Role::Reviewer, "ticket-done")),
        ["the ticket-done report is a builder's, but its sender is a reviewer (5eb003da)"]
    );
    assert_eq!(
        problems(from_role(Role::Planner, "review-ready")),
        ["the review-ready report is a builder's, but its sender is a planner (5eb003da)"]
    );
    assert_eq!(
        problems(from_role(Role::Planner, "merged-base")),
        ["the merged-base report is a builder's, but its sender is a planner (5eb003da)"]
    );
    assert_eq!(
        verdict_problems(Role::Builder),
        ["the verdict report is a reviewer's, and T7-builder (5eb003da) is the task's builder"]
    );
}

#[test]
fn a_pr_or_a_gate_from_a_planner_or_a_reviewer_is_refused_in_the_builders_words() {
    for role in [Role::Planner, Role::Reviewer] {
        for kind in ["pr", "gate"] {
            assert_eq!(
                problems(from_role(role, kind)),
                [format!(
                    "the {kind} report is a builder's, but its sender is a {role} (5eb003da)"
                )],
                "{kind} from {role}"
            );
        }
    }
}

#[test]
fn a_launch_of_one_character_vouches_for_no_session_id_that_begins_with_it() {
    let launch = session("T7", "builder", Some("03"), "5", WORKTREE);
    let unlisted = Caller {
        launch: &launch,
        session_id: None,
    };
    assert_eq!(
        problems(handle(
            &report(json!({"session_id": FULL_ID})),
            &unlisted,
            std::slice::from_ref(&launch)
        )),
        [format!(
            "the report names session id {FULL_ID}, and its sender's is 5"
        )]
    );
    let eight = builder();
    let unlisted = Caller {
        launch: &eight,
        session_id: None,
    };
    let Handling::Append(_) = handle(
        &report(json!({"session_id": FULL_ID})),
        &unlisted,
        std::slice::from_ref(&eight),
    ) else {
        panic!("an eight-character launch is found by the start of its session id");
    };
}
