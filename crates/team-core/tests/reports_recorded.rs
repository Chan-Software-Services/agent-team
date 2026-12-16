#![cfg(test)]
#![allow(
    clippy::unreachable,
    reason = "a failed expectation is the test's report"
)]

use serde_json::{Value, json};
use team_core::replay::Replay;
use team_core::reports::recorded::Recorded;
use team_model::report::{Outcome, Verdict};

const FAILED: &str = "20261202T213300Z-0a1b2c";
const DONE: &str = "20261202T213400Z-1b2c3d";
const VERDICT: &str = "20261202T213500Z-2c3d4e";
const PR: &str = "20261202T213600Z-3d4e5f";

fn replayed(lines: &[Value]) -> Replay {
    let mut replay = Replay::empty();
    for line in lines {
        replay.fold_line(line.to_string().as_bytes()).unwrap();
    }
    replay
}

fn stamped(mut line: Value, ts: &str, id: &str, kind: &str, session: &str) -> Value {
    let Some(fields) = line.as_object_mut() else {
        unreachable!("a line is an object");
    };
    let mut stamped = serde_json::Map::new();
    stamped.insert("ts".to_owned(), json!(ts));
    stamped.extend(std::mem::take(fields));
    stamped.insert("report_id".to_owned(), json!(id));
    stamped.insert("report_kind".to_owned(), json!(kind));
    stamped.insert("report_session".to_owned(), json!(session));
    stamped.insert("v".to_owned(), json!(1));
    stamped.insert("prev".to_owned(), json!("0123abcd"));
    Value::Object(stamped)
}

fn review() -> Value {
    json!({
        "verdict": "findings", "head": "abc1234def",
        "findings": {"blocking": 1, "correctness": 0, "security": 0, "real-data": 0, "note-change": 0, "note-before": 0},
        "change": [2], "guarded": []
    })
}

#[test]
fn a_ledger_of_two_reports_and_unrelated_lines_folds_to_their_two_records() {
    let replay = replayed(&[
        json!({"ts": "2026-12-02T21:32:00Z", "task": "T7", "event": "note", "text": "unrelated"}),
        stamped(
            json!({"task": "T7", "event": "failed", "reason": "gone"}),
            "2026-12-02T21:33:01Z",
            FAILED,
            "failed",
            "5eb003da-bfb3-402f-8475-d809ef932113",
        ),
        json!({"ts": "2026-12-02T21:33:30Z", "task": "T8", "event": "note", "text": "also unrelated"}),
        stamped(
            json!({"task": "T8", "event": "done", "role": "builder", "session": "b0000001", "report": "all green"}),
            "2026-12-02T21:34:01Z",
            DONE,
            "done",
            "b0000001-0000-4000-8000-000000000000",
        ),
    ]);
    assert_eq!(
        replay
            .reports
            .keys()
            .map(String::as_str)
            .collect::<Vec<_>>(),
        [FAILED, DONE]
    );
    assert_eq!(
        replay.reports[FAILED],
        Recorded {
            id: FAILED.to_owned(),
            task: "T7".to_owned(),
            kind: "failed".to_owned(),
            session: "5eb003da-bfb3-402f-8475-d809ef932113".to_owned(),
            at: "2026-12-02T21:33:01Z".to_owned(),
            events: vec![json!({
                "task": "T7", "event": "failed", "reason": "gone", "report_id": FAILED,
                "report_kind": "failed", "report_session": "5eb003da-bfb3-402f-8475-d809ef932113"
            })],
            review: None,
            target: None,
        }
    );
    let done = &replay.reports[DONE];
    assert_eq!(
        (done.task.as_str(), done.kind.as_str(), done.at.as_str()),
        ("T8", "done", "2026-12-02T21:34:01Z")
    );
    assert_eq!(done.session, "b0000001-0000-4000-8000-000000000000");
    assert_eq!(done.events.len(), 1);
    assert_eq!(done.events[0]["report"], "all green");
    assert_eq!(
        done.verdict(),
        Verdict {
            id: DONE.to_owned(),
            outcome: Outcome::Recorded,
            events: done.events.clone(),
            pending: Vec::new(),
            problems: Vec::new(),
            next: format!("team-next T8 --report {DONE}"),
        }
    );
}

#[test]
fn a_verdict_reports_record_gives_its_pending_review_its_target_and_a_next_that_sends_back() {
    let replay = replayed(&[stamped(
        json!({
            "task": "T7", "event": "done", "role": "reviewer", "session": "r0000001",
            "review": review(), "target": " .scratch/task/findings.md "
        }),
        "2026-12-02T21:35:01Z",
        VERDICT,
        "verdict",
        "r0000001-0000-4000-8000-000000000000",
    )]);
    let recorded = &replay.reports[VERDICT];
    assert_eq!(recorded.review, Some(review()));
    assert_eq!(
        recorded.target.as_deref(),
        Some(" .scratch/task/findings.md ")
    );
    let verdict = recorded.verdict();
    assert_eq!(verdict.outcome, Outcome::Recorded);
    assert_eq!(verdict.events, recorded.events);
    assert!(verdict.problems.is_empty());
    let mut pending = json!({"task": "T7", "event": "review"});
    for (key, value) in review().as_object().into_iter().flatten() {
        pending[key] = value.clone();
    }
    assert_eq!(verdict.pending, [pending]);
    assert_eq!(
        verdict.next,
        format!("team-next T7 --report {VERDICT} --sent-back <the numbers you send back, or none>")
    );
}

#[test]
fn a_review_on_a_done_of_another_kind_of_report_leaves_nothing_pending() {
    let replay = replayed(&[stamped(
        json!({"task": "T7", "event": "done", "role": "reviewer", "session": "r0000001", "review": review()}),
        "2026-12-02T21:35:01Z",
        DONE,
        "done",
        "r0000001",
    )]);
    let verdict = replay.reports[DONE].verdict();
    assert!(verdict.pending.is_empty());
    assert_eq!(verdict.next, format!("team-next T7 --report {DONE}"));
}

#[test]
fn a_pr_reports_ticket_done_branch_renamed_and_pr_lines_are_one_record() {
    let session = "b0000002-0000-4000-8000-000000000000";
    let replay = replayed(&[
        stamped(
            json!({"task": "T7", "event": "ticket-done", "ticket": "03", "commits": ["abc1234"]}),
            "2026-12-02T21:36:01Z",
            PR,
            "pr",
            session,
        ),
        stamped(
            json!({"task": "T7", "event": "branch-renamed", "from": "feat/a", "to": "feat/b"}),
            "2026-12-02T21:36:01Z",
            PR,
            "pr",
            session,
        ),
        stamped(
            json!({"task": "T7", "event": "pr", "url": "https://github.com/owner/proj/pull/5"}),
            "2026-12-02T21:36:02Z",
            PR,
            "pr",
            session,
        ),
    ]);
    assert_eq!(replay.reports.len(), 1);
    let recorded = &replay.reports[PR];
    assert_eq!(recorded.at, "2026-12-02T21:36:01Z");
    assert_eq!(recorded.kind, "pr");
    assert_eq!(
        recorded
            .events
            .iter()
            .map(|event| event["event"].as_str().unwrap_or_default())
            .collect::<Vec<_>>(),
        ["ticket-done", "branch-renamed", "pr"]
    );
    for event in &recorded.events {
        assert!(event.get("ts").is_none());
        assert!(event.get("v").is_none());
        assert!(event.get("prev").is_none());
        assert_eq!(event["report_id"], PR);
        assert_eq!(event["report_kind"], "pr");
        assert_eq!(event["report_session"], session);
        assert_eq!(event["task"], "T7");
    }
}
