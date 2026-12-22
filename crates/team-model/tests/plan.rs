#![cfg(test)]

use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};

use proptest::prelude::*;
use serde_json::{Value, json};
use team_model::plan::{
    Plan, PlanEvent, PlanFile, PlanState, TABLE, VersionState, transition, whole_by_its_pr,
};

fn fixture(name: &str) -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name);
    std::fs::read_to_string(&path)
        .unwrap_or_else(|error| panic!("cannot read {}: {error}", path.display()))
}

fn parse(text: &str) -> Value {
    serde_json::from_str(text).unwrap_or_else(|error| panic!("not JSON: {error}: {text}"))
}

fn event(minute: u32, kind: &str, fields: Value) -> Value {
    let mut event =
        json!({"ts": format!("2026-11-01T00:{minute:02}:00Z"), "task": "T1", "event": kind});
    if let (Value::Object(event), Value::Object(fields)) = (&mut event, fields) {
        event.extend(fields);
    }
    event
}

fn approved(minute: u32, fields: Value) -> Value {
    event(minute, "plan-approved", fields)
}

fn withdrawn(minute: u32) -> Value {
    event(
        minute,
        "plan-approval-withdrawn",
        json!({"message": {"door": "discord", "id": "9"}}),
    )
}

fn versions(plan: &Plan) -> Vec<String> {
    plan.versions
        .iter()
        .map(|version| {
            format!(
                "{} {} {} {}",
                version.number,
                version.state.name(),
                version.plan,
                version.ts
            )
        })
        .collect()
}

#[test]
fn the_table_has_one_row_for_each_state_and_event_and_names_every_state() {
    assert_eq!(TABLE.len(), PlanState::ALL.len() * PlanEvent::ALL.len());
    for from in PlanState::ALL {
        for event in PlanEvent::ALL {
            assert_eq!(
                TABLE
                    .iter()
                    .filter(|row| row.from == *from && row.event == *event)
                    .count(),
                1,
                "{from:?} {event:?}"
            );
        }
        assert!(TABLE.iter().any(|row| row.from == *from));
        assert_eq!(PlanState::from_name(from.name()), Some(*from));
    }
    for event in PlanEvent::ALL {
        assert_eq!(PlanEvent::from_name(event.name()), Some(*event));
    }
    for state in VersionState::ALL {
        assert_eq!(VersionState::from_name(state.name()), Some(*state));
    }
    assert_eq!(
        PlanEvent::ALL
            .iter()
            .map(|event| event.name())
            .collect::<Vec<_>>(),
        ["plan-approved", "plan-approval-withdrawn"]
    );
}

#[test]
fn each_transition_of_the_plan_machine() {
    let rows: Vec<String> = PlanState::ALL
        .iter()
        .flat_map(|from| {
            PlanEvent::ALL.iter().map(move |event| {
                let row = transition(*from, *event);
                format!(
                    "{} {} {} {}",
                    from.name(),
                    event.name(),
                    row.map_or("none", |row| row.to.name()),
                    row.is_some_and(|row| row.replaces_another_plan)
                )
            })
        })
        .collect();
    assert_eq!(
        rows,
        [
            "drafted plan-approved approved false",
            "drafted plan-approval-withdrawn withdrawn false",
            "approved plan-approved approved true",
            "approved plan-approval-withdrawn withdrawn false",
            "withdrawn plan-approved approved false",
            "withdrawn plan-approval-withdrawn withdrawn false"
        ]
    );
}

#[test]
fn a_plan_with_no_approval_is_drafted_and_other_events_move_nothing() {
    let plan = Plan::fold(&[
        event(0, "opened", json!({"path": "feature"})),
        event(1, "pr", json!({"url": "https://github.com/o/r/pull/1"})),
        json!("not an event"),
    ]);
    assert_eq!(plan, Plan::new());
    assert_eq!(plan.state, PlanState::Drafted);
    assert_eq!(plan.approval_json(), Value::Null);
    assert_eq!(plan.current(), None);
}

#[test]
fn plan_approval_is_jqs_object_for_a_full_a_legacy_and_a_withdrawn_approval() {
    let full = Plan::fold(&[approved(
        1,
        json!({"by": "Daniel", "plan": {"plan.md": "aa11"}, "ask": "a1", "message": {"door": "discord", "id": "77"},
            "scope": "phase 1", "parallel": "2"}),
    )]);
    assert_eq!(
        serde_json::to_string(&full.approval_json()).unwrap_or_default(),
        r#"{"state":"approved","by":"Daniel","ask":"a1","message":{"door":"discord","id":"77"},"plan":{"plan.md":"aa11"},"scope":"phase 1","parallel":"2","ts":"2026-11-01T00:01:00Z","legacy":false,"word":"logged"}"#
    );
    let legacy = Plan::fold(&[approved(1, json!({"by": "Daniel"}))]);
    assert_eq!(
        serde_json::to_string(&legacy.approval_json()).unwrap_or_default(),
        r#"{"state":"approved","by":"coordinator","ask":null,"message":null,"plan":null,"scope":null,"parallel":null,"ts":"2026-11-01T00:01:00Z","legacy":true,"word":null}"#
    );
    let gone = Plan::fold(&[approved(1, json!({"by": "Daniel"})), withdrawn(2)]);
    assert_eq!(
        serde_json::to_string(&gone.approval_json()).unwrap_or_default(),
        r#"{"state":"withdrawn","by":null,"ask":null,"message":{"door":"discord","id":"9"},"plan":null,"scope":null,"parallel":null,"ts":"2026-11-01T00:02:00Z","legacy":false,"word":null}"#
    );
    let unsaid = Plan::fold(&[event(1, "plan-approval-withdrawn", json!({}))]);
    assert_eq!(unsaid.approval_json()["message"], Value::Null);
    assert_eq!(unsaid.state, PlanState::Withdrawn);
}

#[test]
fn daniels_approval_carries_its_words_state_which_a_deferral_a_confirmation_and_a_voiding_move() {
    let word = |minute: u32, kind: &str, id: &str| {
        event(
            minute,
            kind,
            json!({"word": format!("plan-approved/T1/{id}"), "reason": "edited"}),
        )
    };
    let daniels = approved(
        1,
        json!({"by": "Daniel", "plan": {"plan.md": "aa11"}, "ask": "a1", "message": {"door": "discord", "id": "77"}}),
    );
    let state = |events: &[Value]| Plan::fold(events).approval_json()["word"].clone();
    assert_eq!(state(std::slice::from_ref(&daniels)), json!("logged"));
    assert_eq!(
        state(&[daniels.clone(), word(2, "word-deferred", "77")]),
        json!("deferred")
    );
    assert_eq!(
        state(&[
            daniels.clone(),
            word(2, "word-deferred", "77"),
            word(3, "word-confirmed", "77")
        ]),
        json!("logged")
    );
    assert_eq!(
        state(&[
            daniels.clone(),
            word(2, "word-voided", "77"),
            word(3, "word-confirmed", "77")
        ]),
        json!("voided")
    );
    assert_eq!(
        state(&[daniels.clone(), word(2, "word-voided", "78")]),
        json!("logged"),
        "another message's word"
    );
    assert_eq!(
        state(&[
            daniels.clone(),
            word(2, "word-voided", "77"),
            approved(
                3,
                json!({"by": "Daniel", "plan": {"plan.md": "aa11"}, "ask": "a2", "message": {"door": "discord", "id": "79"}}),
            ),
        ]),
        json!("logged"),
        "a new approval is a new word"
    );
    let coordinators = approved(4, json!({"by": "coordinator", "plan": {"plan.md": "aa11"}}));
    assert_eq!(state(&[coordinators]), Value::Null);
}

#[test]
fn an_approvals_word_steps_by_the_word_table_as_the_replay_and_jq_step_it() {
    let word = |minute: u32, kind: &str| {
        event(
            minute,
            kind,
            json!({"word": "plan-approved/T1/77", "reason": "edited"}),
        )
    };
    let daniels = |minute: u32| {
        approved(
            minute,
            json!({"by": "Daniel", "plan": {"plan.md": "aa11"}, "ask": "a1", "message": {"door": "discord", "id": "77"}}),
        )
    };
    let state = |events: &[Value]| Plan::fold(events).approval_json()["word"].clone();
    assert_eq!(
        state(&[daniels(1), word(2, "word-voided"), daniels(3)]),
        json!("voided"),
        "a voided word logged again stays voided"
    );
    assert_eq!(
        state(&[
            daniels(1),
            word(2, "word-deferred"),
            daniels(3),
            word(4, "word-confirmed")
        ]),
        json!("logged"),
        "a deferred word logged again stays deferred until it is confirmed"
    );
    assert_eq!(
        state(&[daniels(1), word(2, "word-deferred"), daniels(3)]),
        json!("deferred")
    );
}

#[test]
fn a_plan_stands_only_while_daniels_word_for_it_does_as_jqs_plan_stands_says() {
    let word = |minute: u32, kind: &str| {
        event(
            minute,
            kind,
            json!({"word": "plan-approved/T1/77", "reason": "edited"}),
        )
    };
    let daniels = approved(
        1,
        json!({"by": "Daniel", "plan": {"plan.md": "aa11"}, "ask": "a1", "message": {"door": "discord", "id": "77"}}),
    );
    let current = |events: &[Value]| {
        let plan = Plan::fold(events);
        (
            plan.stands(),
            plan.current().map(|version| version.plan.clone()),
        )
    };
    let standing = (true, Some(json!({"plan.md": "aa11"})));
    let fallen = (false, None);
    assert_eq!(current(std::slice::from_ref(&daniels)), standing);
    assert_eq!(
        current(&[daniels.clone(), word(2, "word-voided")]),
        fallen,
        "a voided approval"
    );
    assert_eq!(
        current(&[daniels.clone(), word(2, "word-deferred")]),
        fallen,
        "a deferred approval"
    );
    assert_eq!(
        current(&[
            daniels.clone(),
            word(2, "word-deferred"),
            word(3, "word-confirmed")
        ]),
        standing,
        "an approval confirmed after it was deferred"
    );
    assert_eq!(
        current(&[
            daniels.clone(),
            word(2, "word-voided"),
            word(3, "word-confirmed")
        ]),
        fallen,
        "a voided word is not confirmed"
    );
    assert_eq!(
        current(&[
            approved(1, json!({"by": "coordinator", "plan": {"plan.md": "aa11"}})),
            word(2, "word-voided"),
        ]),
        standing,
        "a coordinator's approval has no word"
    );
    assert_eq!(
        current(&[approved(1, json!({"by": "Daniel"})), word(2, "word-voided")]),
        (true, Some(Value::Null)),
        "a legacy approval has no word"
    );
    assert_eq!(
        current(&[daniels.clone(), withdrawn(2)]),
        fallen,
        "a withdrawn plan"
    );
    assert_eq!(current(&[]), fallen, "a plan never approved");
}

#[test]
fn an_approval_whose_message_makes_no_word_id_is_still_logged_and_stands() {
    let plan = Plan::fold(&[approved(
        1,
        json!({"by": "Daniel", "plan": {"plan.md": "aa11"}, "message": {"door": "discord", "id": ""}}),
    )]);
    assert_eq!(plan.approval_json()["word"], json!("logged"));
    assert_eq!(
        plan.approval
            .as_ref()
            .and_then(|approval| approval.word_id.clone()),
        None
    );
    assert!(plan.stands());
    let plan = Plan::fold(&[approved(
        1,
        json!({"by": "Daniel", "plan": {"plan.md": "aa11"}, "message": "77"}),
    )]);
    assert_eq!(
        plan.approval
            .as_ref()
            .and_then(|approval| approval.word_id.as_ref())
            .map(|word| word.as_str().to_owned()),
        Some("plan-approved/T1/77".to_owned())
    );
}

#[test]
fn plan_approval_is_jqs_on_every_generated_ledger() {
    let approvals: Vec<Value> = fixture("plan-approvals.jsonl").lines().map(parse).collect();
    let cases: Vec<Value> = fixture("lifecycle-folds.jsonl")
        .lines()
        .map(parse)
        .collect();
    assert_eq!(approvals.len(), cases.len());
    for (case, want) in cases.iter().zip(&approvals) {
        assert_eq!(case["name"], want["name"]);
        let events = case["events"].as_array().cloned().unwrap_or_default();
        assert_eq!(
            serde_json::to_string(&Plan::fold(&events).approval_json()).unwrap_or_default(),
            serde_json::to_string(&want["approval"]).unwrap_or_default(),
            "{}",
            case["name"]
        );
    }
}

#[test]
fn a_new_plan_replaces_the_approved_one_and_keeps_each_files_hash() {
    let plan = Plan::fold(&[
        approved(1, json!({"by": "Daniel", "plan": {"plan.md": "aa11"}})),
        approved(
            2,
            json!({"by": "Daniel", "plan": {"plan.md": "bb22", "spec.md": "cc33"}, "scope": "phase 2"}),
        ),
    ]);
    assert_eq!(plan.state, PlanState::Approved);
    assert_eq!(
        versions(&plan),
        [
            r#"1 replaced {"plan.md":"aa11"} "2026-11-01T00:01:00Z""#,
            r#"2 approved {"plan.md":"bb22","spec.md":"cc33"} "2026-11-01T00:02:00Z""#
        ]
    );
    let current = plan.current();
    assert_eq!(
        current.map(|version| version.files.clone()),
        Some(vec![
            PlanFile {
                path: "plan.md".to_owned(),
                sha256: json!("bb22")
            },
            PlanFile {
                path: "spec.md".to_owned(),
                sha256: json!("cc33")
            }
        ])
    );
    assert_eq!(
        current.map(|version| version.scope.clone()),
        Some(json!("phase 2"))
    );
    assert_eq!(current.map(|version| version.legacy), Some(false));
}

#[test]
fn a_withdrawal_withdraws_the_approved_version_and_approving_the_same_plan_again_brings_it_back() {
    let mut events = vec![
        approved(1, json!({"by": "Daniel", "plan": {"plan.md": "aa11"}})),
        withdrawn(2),
    ];
    let plan = Plan::fold(&events);
    assert_eq!(plan.state, PlanState::Withdrawn);
    assert_eq!(
        versions(&plan),
        [r#"1 withdrawn {"plan.md":"aa11"} "2026-11-01T00:01:00Z""#]
    );
    assert_eq!(plan.current(), None);
    events.push(approved(
        3,
        json!({"by": "Daniel", "plan": {"plan.md": "aa11"}, "scope": "all"}),
    ));
    let plan = Plan::fold(&events);
    assert_eq!(
        versions(&plan),
        [r#"1 approved {"plan.md":"aa11"} "2026-11-01T00:03:00Z""#]
    );
    assert_eq!(
        plan.current().map(|version| version.scope.clone()),
        Some(json!("all"))
    );
    events.push(withdrawn(4));
    events.push(approved(
        5,
        json!({"by": "Daniel", "plan": {"plan.md": "dd44"}}),
    ));
    let plan = Plan::fold(&events);
    assert_eq!(
        versions(&plan),
        [
            r#"1 withdrawn {"plan.md":"aa11"} "2026-11-01T00:03:00Z""#,
            r#"2 approved {"plan.md":"dd44"} "2026-11-01T00:05:00Z""#
        ]
    );
}

#[test]
fn a_legacy_approval_is_a_version_with_no_files_and_a_second_one_renews_it() {
    let plan = Plan::fold(&[
        approved(1, json!({"by": "Daniel"})),
        approved(2, json!({"by": "Daniel"})),
    ]);
    assert_eq!(
        versions(&plan),
        ["1 approved null \"2026-11-01T00:02:00Z\""]
    );
    assert_eq!(plan.current().map(|version| version.legacy), Some(true));
    assert_eq!(
        plan.current().map(|version| version.by.clone()),
        Some(json!("coordinator"))
    );
    assert_eq!(plan.current().map(|version| version.files.len()), Some(0));
}

fn plan_event(choice: (bool, u8)) -> Value {
    let (approve, which) = choice;
    if !approve {
        return withdrawn(0);
    }
    let plans = [
        json!({"by": "Daniel"}),
        json!({"by": "Daniel", "plan": {"plan.md": "aa11"}}),
        json!({"by": "Daniel", "plan": {"plan.md": "bb22"}}),
        json!({"by": "Daniel", "plan": {}}),
    ];
    approved(0, plans[usize::from(which) % plans.len()].clone())
}

proptest! {
    #[test]
    fn the_plan_moves_only_along_its_table_with_at_most_one_approved_version_the_latest(
        choices in prop::collection::vec((any::<bool>(), any::<u8>()), 0..30),
    ) {
        let mut plan = Plan::new();
        for choice in choices {
            let event = plan_event(choice);
            let from = plan.state;
            let before = plan.versions.len();
            let row = plan.step(&event);
            let kind = PlanEvent::from_name(event["event"].as_str().unwrap_or_default());
            prop_assert!(kind.is_some());
            let want = kind.and_then(|kind| transition(from, kind));
            prop_assert_eq!(row, want);
            prop_assert_eq!(Some(plan.state), want.map(|row| row.to));
            prop_assert!(plan.versions.len() <= before + 1);
            let approved: Vec<usize> = plan
                .versions
                .iter()
                .filter(|version| version.state == VersionState::Approved)
                .map(|version| version.number)
                .collect();
            prop_assert!(approved.len() <= 1);
            if let Some(number) = approved.first() {
                prop_assert_eq!(*number, plan.versions.len());
                prop_assert_eq!(plan.state, PlanState::Approved);
            }
            for (i, version) in plan.versions.iter().enumerate() {
                prop_assert_eq!(version.number, i + 1);
            }
            let approval = plan.approval_json();
            prop_assert_eq!(approval["state"].as_str(), Some(plan.state.name()));
        }
    }
}

fn small_task_ledgers() -> Vec<(&'static str, Vec<Value>, bool)> {
    let opened = |path: &str| event(0, "opened", json!({"path": path}));
    let ticket_plan = |minute: u32| {
        approved(
            minute,
            json!({"by": "Daniel", "plan": {"plan.md": "aa11", "spec.md": "bb22"}}),
        )
    };
    let plain_plan =
        |minute: u32| approved(minute, json!({"by": "Daniel", "plan": {"plan.md": "aa11"}}));
    let launch = |minute: u32, role: &str| event(minute, "launch", json!({"role": role}));
    vec![
        ("no approval at all", vec![opened("small")], true),
        (
            "a legacy approval",
            vec![opened("small"), approved(1, json!({"by": "Daniel"}))],
            true,
        ),
        (
            "a plan with no spec",
            vec![opened("small"), plain_plan(1)],
            true,
        ),
        (
            "a ticket plan",
            vec![opened("small"), ticket_plan(1)],
            false,
        ),
        (
            "a withdrawal undoes no plan",
            vec![opened("small"), ticket_plan(1), withdrawn(2)],
            false,
        ),
        (
            "the latest approval decides, a plain one",
            vec![opened("small"), ticket_plan(1), plain_plan(2)],
            true,
        ),
        (
            "the latest approval decides, a ticket plan",
            vec![opened("small"), plain_plan(1), ticket_plan(2)],
            false,
        ),
        (
            "a spec in a directory",
            vec![
                opened("small"),
                approved(1, json!({"plan": {"tasks/T1/spec.md": "cc33"}})),
            ],
            false,
        ),
        (
            "its builder's own spec, approved again",
            vec![
                opened("small"),
                plain_plan(1),
                launch(2, "builder"),
                ticket_plan(3),
            ],
            true,
        ),
        (
            "its builder's own spec, first approved after the launch",
            vec![opened("small"), launch(1, "builder"), ticket_plan(2)],
            true,
        ),
        (
            "a ticket plan approved before its builder",
            vec![
                opened("small"),
                ticket_plan(1),
                launch(2, "builder"),
                ticket_plan(3),
            ],
            false,
        ),
        (
            "a planner's ticket plan",
            vec![
                opened("small"),
                launch(1, "planner"),
                ticket_plan(2),
                launch(3, "builder"),
            ],
            false,
        ),
        (
            "a planner launched after the builder",
            vec![
                opened("small"),
                plain_plan(1),
                launch(2, "builder"),
                launch(3, "planner"),
                ticket_plan(4),
            ],
            false,
        ),
        (
            "a reviewer's launch makes no builder's spec",
            vec![opened("small"), launch(1, "reviewer"), ticket_plan(2)],
            false,
        ),
        (
            "a feature whose builder was launched before its ticket plan",
            vec![opened("feature"), launch(1, "builder"), ticket_plan(2)],
            false,
        ),
        ("a feature", vec![opened("feature")], false),
        (
            "a bug with a plan",
            vec![opened("bug"), plain_plan(1)],
            false,
        ),
        ("no opened event", vec![plain_plan(1)], false),
        (
            "the first opened event decides",
            vec![opened("feature"), opened("small")],
            false,
        ),
    ]
}

#[test]
fn a_small_task_is_whole_by_its_pr_unless_its_latest_approval_names_a_spec_not_its_builders_own() {
    for (name, events, want) in small_task_ledgers() {
        assert_eq!(whole_by_its_pr(&events), want, "{name}");
    }
}

#[test]
fn whole_by_its_pr_is_jqs_on_each_small_task_ledger() {
    let bin_lib = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib");
    for (name, events, _) in small_task_ledgers() {
        let mut jq = Command::new("jq")
            .arg("-s")
            .arg("-c")
            .arg("-L")
            .arg(&bin_lib)
            .arg("--slurpfile")
            .arg("contract")
            .arg(bin_lib.join("ledger-contract.json"))
            .arg("--arg")
            .arg("home")
            .arg("/home")
            .arg(
                r#"include "ledger"; include "upcast"; $contract[0] as $contract | whole_by_its_pr"#,
            )
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .expect("jq runs");
        let lines: String = events.iter().map(|event| format!("{event}\n")).collect();
        jq.stdin
            .take()
            .expect("jq's stdin")
            .write_all(lines.as_bytes())
            .expect("jq reads the events");
        let output = jq.wait_with_output().expect("jq ends");
        assert!(output.status.success(), "jq failed on {name}");
        let by_jq: Value = parse(&String::from_utf8(output.stdout).expect("jq writes UTF-8"));
        assert_eq!(by_jq, json!(whole_by_its_pr(&events)), "{name}");
    }
}
