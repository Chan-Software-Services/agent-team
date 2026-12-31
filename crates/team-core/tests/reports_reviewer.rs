#![cfg(test)]

mod common;
mod logged_values;

use std::collections::BTreeMap;

use logged_values::values;
use serde_json::{Value, json};
use team_core::reports::intake::{self, Caller, Handling, Review};
use team_core::reports::recorded::fold;
use team_core::reports::reviewer::{Facts, Reviewed, sends_back, verdict};
use team_core::reports::{Sender, Unlogged, events};
use team_model::contract::{REPORT_ID_FIELD, REPORT_KIND_FIELD, REPORT_SESSION_FIELD};
use team_model::ids::TaskId;
use team_model::report::{Body, ReviewVerdict};
use team_model::role::Role;
use team_model::session::{SessionLife, TaskSession};

const HEAD: &str = "0123456789abcdef0123456789abcdef01234567";

fn task() -> TaskId {
    TaskId::new("T7").unwrap()
}

fn launch(role: &str, session: &str, project: Option<&str>, brief: Option<&str>) -> TaskSession {
    TaskSession {
        task: task(),
        session: session.to_owned(),
        role: Role::from_word(role).expect("a role"),
        ticket: None,
        worktree: format!("/w/{session}"),
        project: project.map(str::to_owned),
        brief: brief.map(str::to_owned),
        life: SessionLife::Launched,
    }
}

fn reviewer() -> TaskSession {
    launch("reviewer", "r0000001", Some("proj"), Some("brief-review"))
}

fn facts() -> Facts {
    Facts {
        reviewers: vec![reviewer()],
        heads: BTreeMap::from([("brief-review".to_owned(), HEAD.to_owned())]),
        outside_scope: BTreeMap::from([(
            "brief-review".to_owned(),
            vec!["src/a.rs".to_owned(), "docs/b c.md".to_owned()],
        )]),
        apps: Vec::new(),
        pr_project: String::new(),
    }
}

fn report(fields: Value) -> ReviewVerdict {
    serde_json::from_value(fields).unwrap()
}

fn clean(word: &str, target: &str) -> Value {
    json!({
        "verdict": word, "target": target,
        "findings": {"blocking": 0, "correctness": 0, "security": 0, "real-data": 0, "note-change": 0, "note-before": 0},
        "guarded": []
    })
}

fn with(mut fields: Value, extra: Value) -> Value {
    for (key, value) in extra.as_object().unwrap() {
        fields[key] = value.clone();
    }
    fields
}

fn refusal(sender: &TaskSession, facts: &Facts, fields: Value) -> Vec<String> {
    verdict(sender, facts, &report(fields)).unwrap_err()
}

fn sender(role: &str, session: &str) -> Sender {
    Sender {
        role: Role::from_word(role).expect("a role"),
        session: session.to_owned(),
    }
}

fn body(kind: &str, fields: Value) -> Body {
    serde_json::from_value(json!({"kind": kind, "fields": fields})).unwrap()
}

fn logged(from: &Sender, kind: &str, fields: Value) -> Vec<Value> {
    let reported =
        common::with_context(|context| events(context, &task(), from, &body(kind, fields)));
    values("T7", &reported.unwrap())
}

fn dones(reviewed: &Reviewed) -> Vec<Value> {
    values("T7", &reviewed.events)
}

fn refused(from: &Sender, kind: &str, fields: Value) -> Vec<String> {
    match common::with_context(|context| events(context, &task(), from, &body(kind, fields))) {
        Err(Unlogged::Refused(problems)) => problems,
        other => panic!("not refused: {other:?}"),
    }
}

fn gate(pairs: Value) -> Result<Vec<Value>, Vec<String>> {
    common::with_context(|context| {
        events(
            context,
            &task(),
            &sender("coordinator", ""),
            &body("gate", json!({"pairs": pairs})),
        )
        .map(|reported| values("T7", &reported))
        .map_err(|unlogged| match unlogged {
            Unlogged::Refused(problems) => problems,
            Unlogged::Later(error) => panic!("answered later: {error}"),
        })
    })
}

fn pending(reviewed: &Reviewed) -> Value {
    let mut reports = BTreeMap::new();
    for mut line in dones(reviewed) {
        line[REPORT_ID_FIELD.0] = json!("r1");
        line[REPORT_KIND_FIELD.0] = json!("verdict");
        line[REPORT_SESSION_FIELD.0] = json!("T7-reviewer");
        line["ts"] = json!("2026-01-01T00:00:00Z");
        fold(&mut reports, &line);
    }
    let mut pending = reports["r1"].verdict().pending;
    assert_eq!(pending.len(), 1);
    pending.remove(0)
}

#[test]
fn a_pass_logs_the_reviewers_done_and_leaves_its_review_pending_on_the_brief_head() {
    let reviewed = verdict(&reviewer(), &facts(), &report(clean("pass", "abc1234"))).unwrap();
    assert_eq!(
        dones(&reviewed),
        [json!({
            "task": "T7", "event": "done", "role": "reviewer", "session": "r0000001",
            "review": {
                "verdict": "pass", "head": HEAD,
                "findings": {"blocking": 0, "correctness": 0, "security": 0, "real-data": 0, "note-change": 0, "note-before": 0},
                "guarded": []
            },
            "target": "abc1234"
        })]
    );
    assert_eq!(
        pending(&reviewed),
        json!({
            "task": "T7", "event": "review", "verdict": "pass", "head": HEAD,
            "findings": {"blocking": 0, "correctness": 0, "security": 0, "real-data": 0, "note-change": 0, "note-before": 0},
            "guarded": []
        })
    );
    assert!(!sends_back(&[pending(&reviewed)]));
}

#[test]
fn findings_carry_their_lists_memory_and_guarded_areas_and_send_back() {
    let fields = json!({
        "verdict": "findings", "target": ".scratch/task/findings.md",
        "findings": {"blocking": 1, "correctness": 0, "security": 0, "real-data": 0, "note-change": 2, "note-before": 1},
        "change": [2, 3], "before": [4], "design": [3], "user": [2, 4], "guarded": ["ci", "secrets"], "widening": [1],
        "memory": "  .scratch/task/memories.md "
    });
    let reviewed = verdict(&reviewer(), &facts(), &report(fields)).unwrap();
    assert_eq!(
        pending(&reviewed),
        json!({
            "task": "T7", "event": "review", "verdict": "findings", "head": HEAD,
            "findings": {"blocking": 1, "correctness": 0, "security": 0, "real-data": 0, "note-change": 2, "note-before": 1},
            "change": [2, 3], "before": [4], "design": [3], "user": [2, 4], "guarded": ["ci", "secrets"], "widening": [1],
            "memory": ".scratch/task/memories.md"
        })
    );
    assert!(pending(&reviewed).get("sent_back").is_none());
    let mut carried = pending(&reviewed);
    if let Some(fields) = carried.as_object_mut() {
        fields.remove("task");
        fields.remove("event");
    }
    assert_eq!(reviewed.events.len(), 1);
    assert_eq!(dones(&reviewed)[0]["review"], carried);
    assert_eq!(dones(&reviewed)[0]["target"], ".scratch/task/findings.md");
    assert!(sends_back(&[pending(&reviewed)]));
}

#[test]
fn the_done_carries_the_target_as_sent_and_the_review_less_its_task_and_event() {
    let mut fields = clean("pass", " abc1234 ");
    fields["memory"] = json!(" .scratch/task/memories.md ");
    let reviewed = verdict(&reviewer(), &facts(), &report(fields)).unwrap();
    assert_eq!(dones(&reviewed)[0]["target"], " abc1234 ");
    assert_eq!(
        dones(&reviewed)[0]["review"]["memory"],
        ".scratch/task/memories.md"
    );
    assert_eq!(pending(&reviewed)["memory"], ".scratch/task/memories.md");
    assert!(dones(&reviewed)[0]["review"].get("task").is_none());
    assert!(dones(&reviewed)[0]["review"].get("event").is_none());
}

#[test]
fn an_empty_change_before_design_user_or_widening_list_is_left_out_of_the_review() {
    let mut fields = with(
        clean("findings", ".scratch/task/findings.md"),
        json!({"change": [], "before": [], "design": [], "user": [], "widening": []}),
    );
    fields["findings"]["blocking"] = json!(1);
    let reviewed = verdict(&reviewer(), &facts(), &report(fields)).unwrap();
    assert_eq!(
        pending(&reviewed),
        json!({
            "task": "T7", "event": "review", "verdict": "findings", "head": HEAD,
            "findings": {"blocking": 1, "correctness": 0, "security": 0, "real-data": 0, "note-change": 0, "note-before": 0},
            "guarded": []
        })
    );
}

#[test]
fn a_review_with_either_verdict_carries_the_paths_it_confirms_with_their_reasons() {
    let confirmed = json!({"confirmed": [
        {"path": "docs/b c.md", "reason": " it names the renamed flag "},
        {"path": "src/a.rs", "reason": "the change calls it"},
    ]});
    let kept = json!([
        {"path": "docs/b c.md", "reason": "it names the renamed flag"},
        {"path": "src/a.rs", "reason": "the change calls it"},
    ]);
    let pass = with(clean("pass", "abc1234"), confirmed.clone());
    let reviewed = verdict(&reviewer(), &facts(), &report(pass)).unwrap();
    assert_eq!(pending(&reviewed)["confirmed"], kept);
    assert_eq!(dones(&reviewed)[0]["review"]["confirmed"], kept);
    let mut findings = with(clean("findings", "f.md"), confirmed);
    findings["findings"]["blocking"] = json!(1);
    let reviewed = verdict(&reviewer(), &facts(), &report(findings)).unwrap();
    assert_eq!(pending(&reviewed)["confirmed"], kept);
    let none = with(clean("pass", "abc1234"), json!({"confirmed": []}));
    let reviewed = verdict(&reviewer(), &facts(), &report(none)).unwrap();
    assert!(pending(&reviewed).get("confirmed").is_none());
}

#[test]
fn a_confirmed_path_is_one_of_the_briefs_list_once_with_a_reason_of_one_line() {
    let confirmed = json!({"confirmed": [
        {"path": "src/a.rs", "reason": "one\ntwo"},
        {"path": "src/a.rs", "reason": "the change calls it"},
        {"path": "docs/b c.md", "reason": " "},
        {"path": "src/other.rs", "reason": "the change calls it"},
    ]});
    assert_eq!(
        refusal(
            &reviewer(),
            &facts(),
            with(clean("pass", "abc1234"), confirmed)
        ),
        [
            "confirmed lists the paths of the brief's Files outside the approved scope that the change needs, each once as {path, reason} with a reason of one line:\n  \"src/other.rs\": not in the brief's list\n  \"src/a.rs\": its reason is not one line of text\n  \"docs/b c.md\": its reason is not one line of text\n  \"src/a.rs\": named 2 times"
        ]
    );
    let unlisted = Facts {
        outside_scope: BTreeMap::new(),
        ..facts()
    };
    let one = json!({"confirmed": [{"path": "src/a.rs", "reason": "the change calls it"}]});
    assert_eq!(
        refusal(&reviewer(), &unlisted, with(clean("pass", "abc1234"), one)),
        [
            "confirmed lists the paths of the brief's Files outside the approved scope that the change needs, each once as {path, reason} with a reason of one line:\n  \"src/a.rs\": not in the brief's list"
        ]
    );
}

#[test]
fn a_pass_with_no_brief_head_takes_its_own_head_and_else_is_refused_naming_head() {
    let no_head = Facts {
        heads: BTreeMap::new(),
        ..facts()
    };
    let reviewed = verdict(&reviewer(), &no_head, &report(clean("pass", "abc1234"))).unwrap();
    assert_eq!(pending(&reviewed)["head"], "abc1234");
    assert_eq!(
        refusal(
            &reviewer(),
            &no_head,
            clean("pass", "https://github.com/owner/proj/pull/5")
        ),
        [
            "the review's head is not known: the reviewer's latest launch (r0000001) read brief-review, which has no record with a head, and the verdict names https://github.com/owner/proj/pull/5, not a head; log the review by hand with head=<the full sha reviewed>"
        ]
    );
    let briefless = launch("reviewer", "r0000001", Some("proj"), None);
    assert_eq!(
        refusal(
            &briefless,
            &Facts {
                reviewers: vec![briefless.clone()],
                ..no_head
            },
            with(
                clean("findings", "f.md"),
                json!({"findings": {"blocking": 1, "correctness": 0, "security": 0, "real-data": 0, "note-change": 0, "note-before": 0}})
            )
        ),
        [
            "the review's head is not known: the reviewer's latest launch (r0000001) read no brief, and the verdict names no head; log the review by hand with head=<the full sha reviewed>"
        ]
    );
}

#[test]
fn a_pass_names_a_pr_url_or_a_head() {
    assert_eq!(
        refusal(&reviewer(), &facts(), clean("pass", "main")),
        ["the verdict report's pass takes a PR url or a head of 7 to 40 hex digits, got 'main'"]
    );
}

#[test]
fn on_an_app_project_the_verdict_is_taken_only_from_the_latest_reviewer_there() {
    let older = launch("reviewer", "r0000001", Some("proj"), Some("brief-review"));
    let latest = launch("reviewer", "r0000002", Some("proj"), Some("brief-review"));
    let app = Facts {
        reviewers: vec![older.clone(), latest.clone()],
        apps: vec!["proj".to_owned()],
        ..facts()
    };
    assert_eq!(
        refusal(&older, &app, clean("pass", "abc1234")),
        [
            "the report's session r0000001 is not T7's latest reviewer session, T7-reviewer (r0000002): the reviewer App posts agent-review on proj, so its verdict is taken only from that session"
        ]
    );
    assert!(verdict(&latest, &app, &report(clean("pass", "abc1234"))).is_ok());
    let other = launch("reviewer", "r0000003", Some("site"), Some("brief-review"));
    let two = Facts {
        reviewers: vec![latest.clone(), other.clone()],
        apps: vec!["proj".to_owned()],
        pr_project: "proj".to_owned(),
        ..facts()
    };
    assert_eq!(
        refusal(
            &other,
            &two,
            clean("pass", "https://github.com/owner/proj/pull/5")
        ),
        [
            "the report's session r0000003 is not T7's latest reviewer session in proj, T7-reviewer (r0000002): the reviewer App posts agent-review on proj, so its verdict is taken only from that session"
        ]
    );
    let none_there = Facts {
        reviewers: vec![other.clone()],
        apps: vec!["proj".to_owned()],
        pr_project: "proj".to_owned(),
        ..facts()
    };
    assert_eq!(
        refusal(
            &other,
            &none_there,
            clean("pass", "https://github.com/owner/proj/pull/5")
        ),
        [
            "the reviewer App posts agent-review on proj, so its verdict is taken only from a reviewer session in proj, and T7 has launched none there"
        ]
    );
}

#[test]
fn a_verdict_from_a_non_reviewer_is_refused_by_its_role_and_after_the_apps_latest_reviewer_rule() {
    let builder = launch("builder", "b0000001", Some("proj"), Some("brief-review"));
    assert_eq!(
        refusal(&builder, &facts(), clean("pass", "abc1234")),
        ["the verdict report is a reviewer's, and T7-builder (b0000001) is the task's builder"]
    );
    let app = Facts {
        reviewers: vec![reviewer()],
        apps: vec!["proj".to_owned()],
        ..facts()
    };
    assert_eq!(
        refusal(&builder, &app, clean("pass", "abc1234")),
        [
            "the report's session b0000001 is not T7's latest reviewer session, T7-reviewer (r0000001): the reviewer App posts agent-review on proj, so its verdict is taken only from that session"
        ]
    );
}

#[test]
fn with_the_app_off_or_on_only_elsewhere_an_older_reviewers_verdict_is_taken() {
    let older = launch("reviewer", "r0000001", Some("proj"), Some("brief-review"));
    let latest = launch("reviewer", "r0000002", Some("proj"), Some("brief-review"));
    let off = Facts {
        reviewers: vec![older.clone(), latest.clone()],
        apps: Vec::new(),
        pr_project: "proj".to_owned(),
        ..facts()
    };
    let target = "https://github.com/owner/proj/pull/5";
    assert!(verdict(&older, &off, &report(clean("pass", target))).is_ok());
    let elsewhere = Facts {
        apps: vec!["site".to_owned()],
        ..off.clone()
    };
    assert!(verdict(&older, &elsewhere, &report(clean("pass", target))).is_ok());
    let by_launch = Facts {
        pr_project: String::new(),
        ..elsewhere
    };
    assert!(verdict(&older, &by_launch, &report(clean("pass", "abc1234"))).is_ok());
}

#[test]
fn a_pass_on_a_pr_of_another_project_than_the_reviewers_is_refused() {
    let other = Facts {
        pr_project: "site".to_owned(),
        ..facts()
    };
    assert_eq!(
        refusal(
            &reviewer(),
            &other,
            clean("pass", "https://github.com/owner/site/pull/5")
        ),
        [
            "the verdict names https://github.com/owner/site/pull/5, a PR of site, but T7-reviewer (r0000001) was launched in proj"
        ]
    );
}

#[test]
fn every_problem_of_a_reviews_lists_is_named_at_once() {
    let fields = json!({
        "verdict": "findings", "target": "f.md",
        "findings": {"blocking": 0, "correctness": 0, "security": 0, "note-change": 2, "note-before": 1, "style": 1},
        "change": [0, 2, 2], "before": [2, 4], "design": [4, 9], "user": [4, 8], "guarded": ["ci", "docs"], "widening": [0, 4]
    });
    assert_eq!(
        refusal(&reviewer(), &facts(), fields),
        [
            "findings holds the count of each finding kind, exactly blocking, correctness, security, real-data, note-change and note-before, each a whole number:\n  real-data: missing\n  style: not a finding kind",
            "change lists the numbers of the plain notes on lines the PR changes, each a whole number above 0, once:\n  0: not a finding number\n  2: listed twice",
            "change names note 2, which before lists as on code the PR did not change",
            "design names note 9, which neither change nor before lists: a design note is a plain note of one scope",
            "user names note 8, which neither change nor before lists: a user note is a plain note of one scope",
            "user names note 4, which design lists: a note is a design note or a user note, never both",
            "widening lists the numbers of the findings in what the last fix added, each a whole number above 0, once:\n  0: not a finding number",
            "widening names note 4, which before lists as on code the PR did not change",
            "guarded lists the guarded areas the change touches, each one of ci, migrations, deploy, permissions, secrets and guardrails:\n  \"docs\": not a guarded area"
        ]
    );
}

#[test]
fn a_count_of_plain_notes_needs_their_numbers_and_findings_need_a_serious_count() {
    let fields = with(
        clean("findings", "f.md"),
        json!({"findings": {"blocking": 0, "correctness": 0, "security": 0, "real-data": 0, "note-change": 2, "note-before": 0}}),
    );
    assert_eq!(
        refusal(&reviewer(), &facts(), fields),
        [
            "findings counts 2 plain notes on lines the PR changes: change lists their numbers",
            "T7's review counts no blocking, correctness, security or real-data finding, so it is a pass: report verdict pass (and, where you set agent-review yourself, success)"
        ]
    );
    let design_alone = with(clean("pass", "abc1234"), json!({"design": [0, 1, 1]}));
    assert_eq!(
        refusal(&reviewer(), &facts(), design_alone),
        [
            "design lists the numbers of the plain notes that name a design smell, each a whole number above 0, once:\n  0: not a finding number\n  1: listed twice"
        ]
    );
    let user_alone = with(clean("pass", "abc1234"), json!({"user": [0, 1, 1]}));
    assert_eq!(
        refusal(&reviewer(), &facts(), user_alone),
        [
            "user lists the numbers of the plain notes about a fault a user of the product would hit, each a whole number above 0, once:\n  0: not a finding number\n  1: listed twice"
        ]
    );
}

#[test]
fn an_empty_or_multi_line_memory_is_refused() {
    assert_eq!(
        refusal(
            &reviewer(),
            &facts(),
            with(clean("pass", "abc1234"), json!({"memory": "a\nb"}))
        ),
        [
            "the verdict report's memory has 2 lines, and a report's text is one line, but for an ops session's question or done; send it on one line"
        ]
    );
}

const CHECKS_REFUSED: &str = "the verdict's checks lists only the commands of check boxes a pass read, each once, on one line and with no backtick";

#[test]
fn a_passs_checks_are_recorded_in_the_dones_review_and_its_pending_review() {
    let commands = json!(["bin/check-a", "tests/probe --url=https://o.test/?a=1&b=2"]);
    let fields = with(clean("pass", "abc1234"), json!({"checks": commands}));
    let reviewed = verdict(&reviewer(), &facts(), &report(fields)).unwrap();
    assert_eq!(dones(&reviewed)[0]["review"]["checks"], commands);
    assert_eq!(pending(&reviewed)["checks"], commands);
}

#[test]
fn a_verdict_with_no_checks_or_an_empty_list_records_none() {
    for extra in [json!({}), json!({"checks": []})] {
        let fields = with(clean("pass", "abc1234"), extra);
        let reviewed = verdict(&reviewer(), &facts(), &report(fields)).unwrap();
        assert_eq!(dones(&reviewed)[0]["review"].get("checks"), None);
    }
}

#[test]
fn checks_that_are_not_distinct_one_line_commands_without_backticks_are_refused() {
    for checks in [
        json!([""]),
        json!(["bin/check\nrm"]),
        json!(["bin/check\rrm"]),
        json!(["bin/`check`"]),
        json!(["bin/check", "bin/check"]),
    ] {
        let fields = with(clean("pass", "abc1234"), json!({"checks": checks}));
        assert_eq!(
            refusal(&reviewer(), &facts(), fields),
            [CHECKS_REFUSED],
            "{checks}"
        );
    }
}

#[test]
fn a_findings_verdict_lists_no_checks() {
    let mut fields = with(
        clean("findings", ".scratch/task/findings.md"),
        json!({"checks": ["bin/check"]}),
    );
    fields["findings"]["blocking"] = json!(1);
    assert_eq!(refusal(&reviewer(), &facts(), fields), [CHECKS_REFUSED]);
}

#[test]
fn intake_hands_a_verdict_on_with_its_launch_and_its_review_reads_pending() {
    let sent = serde_json::from_value(json!({
        "id": "r1", "task": "T7", "session": "T7-reviewer", "kind": "verdict",
        "fields": clean("pass", "abc1234"), "at": "2026-12-04T00:00:00Z"
    }))
    .unwrap();
    let known = [reviewer()];
    let caller = Caller {
        launch: &known[0],
        session_id: None,
    };
    let Handling::Review(held) =
        common::with_context(|context| intake::handle(context, &sent, &caller, &known)).unwrap()
    else {
        panic!("a verdict is handed on");
    };
    let Review {
        task: of,
        id,
        launch: from,
        verdict: given,
    } = *held;
    assert_eq!(
        (of.as_str(), id.as_str(), from.session.as_str()),
        ("T7", "r1", "r0000001")
    );
    let done = verdict(&from, &facts(), &given).unwrap();
    assert_eq!(done.events.len(), 1, "{:?}", done.events);
    assert!(!sends_back(&[pending(&done)]));
    assert_eq!(
        intake::next("T7", "r1", &[pending(&done)]),
        "team-next T7 --report r1"
    );
    let sends = verdict(
        &reviewer(),
        &facts(),
        &report(json!({
            "verdict": "findings", "target": "f.md",
            "findings": {"blocking": 0, "correctness": 0, "security": 1, "real-data": 0, "note-change": 0, "note-before": 0},
            "guarded": []
        })),
    )
    .unwrap();
    assert_eq!(
        intake::next("T7", "r1", &[pending(&sends)]),
        "team-next T7 --report r1 --sent-back <the numbers you send back, or none>"
    );
}

#[test]
fn the_verdict_kind_is_never_given_events_without_the_reviewers_facts() {
    assert_eq!(
        refused(
            &sender("reviewer", "r0000001"),
            "verdict",
            clean("pass", "abc1234")
        ),
        ["the verdict report is checked with the reviewer's facts, which teamd reads"]
    );
}

#[test]
fn a_gate_types_its_pairs_as_team_log_does() {
    let long_digits = "1".repeat(17);
    let events = gate(json!({
        "run": " r-17 ", "head": "abc1234", "outcome": "red", "cause": "review",
        "minutes": "build: 3, test : 4.5, note: slow", "approved": "a, b", "count": "12",
        "flag": "true", "big": long_digits, "data": "[1, 2]"
    }))
    .unwrap();
    assert_eq!(
        events,
        [json!({
            "task": "T7", "event": "gate-run", "run": "r-17", "head": "abc1234", "outcome": "red", "cause": "review",
            "minutes": {"build": 3, "test": 4.5, "note": "slow"}, "approved": ["a", "b"], "count": 12,
            "flag": true, "big": long_digits, "data": [1, 2]
        })]
    );
    let none = gate(json!({"run": "r", "head": "abc1234", "outcome": "pushed", "approved": "none", "minutes": "{\"a\": 1}"})).unwrap();
    assert_eq!(none[0]["approved"], json!([]));
    assert_eq!(none[0]["minutes"], json!({"a": 1}));
}

#[test]
fn a_gate_keeps_message_channel_and_conversation_as_strings_as_team_log_does() {
    let events = gate(json!({
        "run": "r", "head": "abc1234", "outcome": "pushed",
        "message": "41", "channel": "42", "conversation": "43"
    }))
    .unwrap();
    assert_eq!(events[0]["message"], json!("41"));
    assert_eq!(events[0]["channel"], json!("42"));
    assert_eq!(events[0]["conversation"], json!("43"));
}

#[test]
fn a_gates_malformed_pairs_are_each_refused() {
    assert_eq!(
        gate(json!({})).unwrap_err(),
        ["the gate report takes key=value pairs, and gives none"]
    );
    assert_eq!(
        gate(json!({
            "run": "", "Head": "x", "ts": "now", "report_id": "r", "report_kind": "gate",
            "report_session": "s", "outcome": "green",
            "approved": "a,,b", "minutes": "build, a: 1, a: 2", "data": "[1,"
        }))
        .unwrap_err(),
        [
            "the gate report's Head is not a key: a key is a lowercase letter, then lowercase letters, digits and _",
            "the gate report's approved has an empty item in 'a,,b'",
            "the gate report's minutes: build is not a key:value pair",
            "the gate report's minutes: a is given twice",
            "the gate report's outcome is one of pushed, red, aborted and stopped-green, got 'green'",
            "the gate report's report_id is set by teamd",
            "the gate report's report_kind is set by teamd",
            "the gate report's report_session is set by teamd",
            "the gate report's run= is empty",
            "the gate report's ts is set by teamd",
            "the gate report gives no head, which a gate-run needs"
        ]
    );
}

#[test]
fn a_done_logs_its_report_and_an_ops_done_its_length_alone() {
    assert_eq!(
        logged(
            &sender("builder", "b0000001"),
            "done",
            json!({"report": "  all green  "})
        ),
        [
            json!({"task": "T7", "event": "done", "role": "builder", "session": "b0000001", "report": "all green"})
        ]
    );
    assert_eq!(
        logged(
            &sender("ops", "o0000001"),
            "done",
            json!({"report": "rows: 3\nkeys: é"})
        ),
        [
            json!({"task": "T7", "event": "done", "role": "ops", "session": "o0000001", "report_chars": 15})
        ]
    );
    assert_eq!(
        refused(
            &sender("builder", "b0000001"),
            "done",
            json!({"report": "a\nb"})
        ),
        [
            "the done report's report has 2 lines, and a report's text is one line, but for an ops session's question or done; send it on one line"
        ]
    );
    assert_eq!(
        refused(&sender("ops", "o0000001"), "done", json!({"report": " "})),
        ["the done report's report is empty"]
    );
}
