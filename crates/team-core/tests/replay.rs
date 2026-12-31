#![cfg(test)]

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::PathBuf;
use std::sync::Arc;

use serde_json::{Value, json};
use team_core::ledger::Appended;
use team_core::replay::{self, Machine, Replay};
use team_model::chain;
use team_model::error::{Class, LedgerReason, Reason};
use team_model::lifecycle::TABLE;
use team_model::rename::wire_upcast;
use team_model::role::Role;
use team_model::upcast::CURRENT_VERSION;
use team_platform::fake::FakePlatform;
use tempfile::TempDir;

const FIXTURE: &str = include_str!("../../../tests/fixtures/fold/ledger.jsonl");
const OPENED: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"opened","base":"dev","base_sha":"b0b0b0b","branch":"feat/T1-x","path":"feature","project":"example-app","title":"x","type":"feature","worktree":"/work/T1"}"#;

fn replayed(ledger: &str) -> Replay {
    replay::replay(ledger.as_bytes()).expect("the replay")
}

fn effect(kind: &str, extra: &Value) -> String {
    let mut event = json!({
        "ts": "2026-12-01T00:00:02Z",
        "task": "T1",
        "event": kind,
        "effect": "merge",
        "target": "T1",
        "key": "pr-1",
    });
    if let (Value::Object(event), Value::Object(extra)) = (&mut event, extra) {
        event.extend(extra.clone());
    }
    event.to_string()
}

#[test]
fn the_lifecycle_part_of_the_fixture_is_check_lifecycles_line_for_line() {
    let replay = replayed(FIXTURE);
    let oracle = TABLE.check_lifecycle(FIXTURE, None);
    assert_eq!(replay.report.total, oracle.total);
    let lifecycle: Vec<_> = replay
        .report
        .bad
        .iter()
        .filter(|bad| bad.machine == Machine::Lifecycle)
        .map(|bad| {
            (
                bad.line,
                bad.task.clone(),
                bad.event.clone(),
                bad.ts.clone(),
                bad.problems.clone(),
            )
        })
        .collect();
    let expected: Vec<_> = oracle
        .bad
        .iter()
        .map(|bad| {
            (
                bad.line,
                bad.task.clone(),
                bad.event.clone(),
                bad.ts.clone(),
                bad.problems.clone(),
            )
        })
        .collect();
    assert_eq!(lifecycle, expected);
    assert!(!expected.is_empty());
    assert_eq!(
        replay.chain_head(),
        Some(chain::prev(FIXTURE.as_bytes()).as_str())
    );
}

#[test]
fn the_fixture_holds_every_schema_version_in_one_unbroken_chain() {
    let replay = replayed(FIXTURE);
    let objects: Vec<(u64, Value)> = (1..)
        .zip(FIXTURE.lines())
        .filter_map(|(number, line)| Some((number, serde_json::from_str::<Value>(line).ok()?)))
        .filter(|(_, value)| value.is_object())
        .collect();
    assert!((objects.len() as u64) < replay.report.total);
    let every: BTreeSet<String> = (0..=CURRENT_VERSION).map(|held| held.to_string()).collect();
    assert_eq!(
        replay
            .report
            .versions
            .keys()
            .cloned()
            .collect::<BTreeSet<_>>(),
        every
    );
    assert_eq!(
        replay.report.versions.values().sum::<u64>(),
        objects.len() as u64
    );
    let first_chained = objects
        .iter()
        .find(|(_, value)| value.get("v").is_some())
        .map(|(number, _)| *number)
        .expect("a chained line");
    assert_eq!(replay.report.breaks, []);
    assert!(
        replay
            .report
            .unreadable
            .iter()
            .all(|skipped| skipped.line < first_chained),
        "{:?}",
        replay.report.unreadable
    );
}

#[test]
fn every_task_of_the_fixture_has_the_lifecycle_state_its_events_fold_to() {
    let replay = replayed(FIXTURE);
    let mut tasks: BTreeMap<String, Vec<Value>> = BTreeMap::new();
    for line in FIXTURE.lines() {
        let Ok(value) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        let event = wire_upcast(&value);
        if let Some(task) = event["task"].as_str() {
            tasks.entry(task.to_owned()).or_default().push(event);
        }
    }
    assert_eq!(replay.lifecycles.len(), tasks.len());
    for (task, events) in &tasks {
        assert_eq!(
            replay.lifecycles.get(task),
            Some(&TABLE.fold(events)),
            "{task}"
        );
    }
}

#[test]
fn versions_count_each_schema_present_and_an_empty_ledger_has_no_head() {
    let chained = format!(
        "{OPENED}\n{}\n",
        json!({"ts": "2026-12-01T00:00:01Z", "task": "T1", "event": "thread", "v": 1, "prev": chain::sha256_hex(OPENED.as_bytes())})
    );
    let replay = replayed(&chained);
    assert_eq!(
        replay.report.versions,
        BTreeMap::from([("0".to_owned(), 1), ("1".to_owned(), 1)])
    );
    let empty = replayed("");
    assert_eq!(empty.report.total, 0);
    assert_eq!(empty.chain_head(), None);
    assert!(empty.report.bad.is_empty());
    assert!(empty.report.versions.is_empty());
}

#[test]
fn a_torn_last_line_stops_the_replay_as_the_append_does() {
    let error =
        replay::replay(format!("{OPENED}\n{{\"ts\":").as_bytes()).expect_err("a torn ledger");
    assert_eq!(error.class, Class::Bug);
    assert_eq!(
        error.reason,
        Reason::from(LedgerReason::LedgerTorn(OPENED.len() as u64 + 1))
    );
}

#[test]
fn a_line_of_a_newer_schema_stops_the_replay_as_the_append_does() {
    let newer = format!(
        "{OPENED}\n{}\n",
        json!({"ts": "2026-12-01T00:00:01Z", "task": "T1", "event": "conversation", "v": CURRENT_VERSION + 1})
    );
    let error = replay::replay(newer.as_bytes()).expect_err("a newer line");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(
        error.reason,
        Reason::from(LedgerReason::NewerSchema {
            line: 2,
            version: CURRENT_VERSION + 1
        })
    );
}

#[test]
fn the_effect_table_names_a_settle_with_no_claim_and_counts_the_standing_claims() {
    let ledger = format!(
        "{OPENED}\n{}\n{}\n{}\n",
        effect("effect-settled", &json!({"outcome": "done"})),
        effect("effect-claimed", &json!({"key": "pr-2"})),
        effect("effect-claimed", &json!({"key": "pr-3"})),
    );
    let replay = replayed(&ledger);
    let effects: Vec<_> = replay
        .report
        .bad
        .iter()
        .filter(|bad| bad.machine == Machine::Effect)
        .collect();
    assert_eq!(effects.len(), 1);
    assert_eq!(effects[0].line, 2);
    assert_eq!(effects[0].task, "T1");
    assert_eq!(effects[0].event, "effect-settled");
    assert_eq!(effects[0].ts, json!("2026-12-01T00:00:02Z"));
    assert_eq!(effects[0].problems.len(), 1);
    assert!(
        effects[0].problems[0].contains("merge T1 pr-1"),
        "{:?}",
        effects[0].problems
    );
    assert_eq!(replay.effects.interrupted().len(), 2);
}

#[test]
fn a_voided_word_logged_again_is_listed_as_void() {
    let approved = r#"{"ts":"2026-12-01T00:00:02Z","task":"T1","event":"merge-approved","url":"https://github.com/o/r/pull/1","message":{"door":"discord","id":"103"}}"#;
    let voided = r#"{"ts":"2026-12-01T00:00:03Z","task":"T1","event":"word-voided","word":"merge-approved/T1/103","reason":"edited"}"#;
    let ledger = format!("{OPENED}\n{approved}\n{voided}\n{approved}\n");
    let replay = replayed(&ledger);
    let words: Vec<_> = replay
        .report
        .bad
        .iter()
        .filter(|bad| bad.machine == Machine::Word)
        .collect();
    assert_eq!(words.len(), 1, "{:?}", replay.report.bad);
    assert_eq!(words[0].line, 4);
    assert_eq!(words[0].event, "merge-approved");
    assert_eq!(words[0].problems, ["word merge-approved/T1/103 is void"]);
}

#[test]
fn an_old_ledgers_merge_words_settle_the_asks_and_keep_the_words_they_did_when_they_were_logged() {
    let line = |second: u32, kind: &str, extra: &Value| {
        let mut event = json!({
            "ts": format!("2026-12-01T00:01:{second:02}Z"), "task": "T1", "event": kind,
        });
        if let (Value::Object(event), Value::Object(extra)) = (&mut event, extra) {
            event.extend(extra.clone());
        }
        event.to_string()
    };
    let url = "https://github.com/o/r/pull/1";
    let message = |id: &str| json!({"door": "discord", "id": id});
    let lines = [
        OPENED.to_owned(),
        line(1, "pr", &json!({"url": url, "head": "a".repeat(40)})),
        line(
            2,
            "asked",
            &json!({"id": "merge", "text": format!("Merge {url}?")}),
        ),
        line(
            3,
            "asked",
            &json!({"id": "other", "text": format!("Merge {url}2?")}),
        ),
        line(
            4,
            "merge-approved",
            &json!({"url": url, "message": message("1001"), "head": "a".repeat(40)}),
        ),
        line(
            5,
            "merge-delegated",
            &json!({"message": message("1002"), "channel": "2001"}),
        ),
        line(
            6,
            "merge-delegation-withdrawn",
            &json!({"message": message("1003"), "channel": "2001"}),
        ),
        line(
            7,
            "word-voided",
            &json!({"word": "merge-approved/T1/1001", "reason": "edited"}),
        ),
        line(
            8,
            "word-voided",
            &json!({"word": "merge-delegated/T1/1002", "reason": "deleted"}),
        ),
    ];
    let words_and_asks = |held: usize| {
        let replay = replayed(&format!("{}\n", lines[..held].join("\n")));
        assert!(replay.report.bad.is_empty(), "{:?}", replay.report.bad);
        assert!(replay.report.unreadable.is_empty());
        let words: Vec<String> = replay
            .words
            .all()
            .iter()
            .map(|word| format!("{} {}", word.id, word.state.name()))
            .collect();
        let state = &replay.lifecycles["T1"];
        let asks: Vec<String> = state
            .asks
            .iter()
            .map(|ask| ask.id.as_str().expect("an ask id").to_owned())
            .collect();
        let parks: Vec<String> = state.parks.iter().map(|park| park.id.clone()).collect();
        let items: Vec<String> = replay
            .items
            .all()
            .iter()
            .map(|item| format!("{} {}", item.id, item.state.name()))
            .collect();
        (
            words,
            asks,
            parks,
            items,
            format!("{:?} {:?}", state.status, state.phase),
        )
    };
    let expected = |words: &[&str], asks: &[&str], parks: &[&str]| {
        let owned = |names: &[&str]| {
            names
                .iter()
                .map(|&name| name.to_owned())
                .collect::<Vec<_>>()
        };
        (
            owned(words),
            owned(asks),
            owned(parks),
            owned(&[
                "request/T1/merge/2026-12-01T00:01:02Z opened",
                "request/T1/other/2026-12-01T00:01:03Z opened",
            ]),
            "Open InReview".to_owned(),
        )
    };
    assert_eq!(
        words_and_asks(4),
        expected(&[], &["merge", "other"], &["asked-1", "asked-2"])
    );
    assert_eq!(
        words_and_asks(5),
        expected(&["merge-approved/T1/1001 logged"], &["other"], &["asked-2"])
    );
    assert_eq!(
        words_and_asks(7),
        expected(
            &[
                "merge-approved/T1/1001 logged",
                "merge-delegated/T1/1002 logged",
            ],
            &["other"],
            &["asked-2"]
        )
    );
    assert_eq!(
        words_and_asks(9),
        expected(
            &[
                "merge-approved/T1/1001 voided",
                "merge-delegated/T1/1002 voided",
            ],
            &["other"],
            &["asked-2"]
        )
    );
}

#[test]
fn a_replay_shares_each_part_a_line_leaves_alone_and_copies_the_one_it_changes() {
    let mut replay = replayed(&format!("{OPENED}\n"));
    let held = replay.clone();
    replay
        .fold_line(effect("effect-claimed", &json!({})).as_bytes())
        .expect("the claim");
    assert!(!Arc::ptr_eq(&held.effects, &replay.effects));
    assert!(held.effects.interrupted().is_empty());
    assert_eq!(replay.effects.interrupted().len(), 1);
    assert!(Arc::ptr_eq(&held.sessions, &replay.sessions));
    assert!(Arc::ptr_eq(&held.notices, &replay.notices));
    assert!(Arc::ptr_eq(&held.words, &replay.words));

    let claimed = replay.clone();
    let launch = json!({
        "ts": "2026-12-01T00:00:03Z", "task": "T1", "event": "launch", "role": "builder",
        "session": "aaaa1111", "toolkits": [], "worktree": "/work/T1",
    });
    replay
        .fold_line(launch.to_string().as_bytes())
        .expect("the launch");
    assert!(!Arc::ptr_eq(&claimed.sessions, &replay.sessions));
    assert!(claimed.sessions.all().is_empty());
    assert_eq!(replay.sessions.all().len(), 1);
    assert!(Arc::ptr_eq(&claimed.effects, &replay.effects));
}

#[test]
fn the_report_serialises_with_the_machine_named() {
    let ledger = format!(
        "{OPENED}\n{}\n",
        effect("effect-settled", &json!({"outcome": "done"}))
    );
    let shown = serde_json::to_value(&replayed(&ledger).report).expect("a JSON report");
    assert_eq!(shown["total"], json!(2));
    assert_eq!(shown["versions"], json!({"0": 2}));
    let machines: Vec<&Value> = shown["bad"]
        .as_array()
        .expect("bad")
        .iter()
        .map(|bad| &bad["machine"])
        .collect();
    assert!(machines.contains(&&json!("effect")), "{shown}");
    let keys: Vec<&String> = shown["bad"][0]
        .as_object()
        .expect("a bad line")
        .keys()
        .collect();
    assert_eq!(keys, ["line", "task", "event", "ts", "machine", "problems"]);
}

#[test]
fn a_line_upcasting_fails_on_is_left_to_the_log_and_breaks_no_table() {
    let ledger = format!(
        "{OPENED}\nnot json\n{}\n{}\n",
        json!({"ts": "2026-12-01T00:00:01Z", "task": "T1", "event": "effect-claimed"}),
        json!({"ts": "2026-12-01T00:00:02Z", "event": "thread"})
    );
    let replay = replayed(&ledger);
    assert_eq!(replay.report.total, 4);
    assert!(
        replay
            .report
            .bad
            .iter()
            .all(|bad| bad.machine == Machine::Lifecycle),
        "{:?}",
        replay.report.bad
    );
    let skipped: Vec<(u64, &str)> = replay
        .report
        .unreadable
        .iter()
        .map(|skipped| (skipped.line, skipped.problem.as_str()))
        .collect();
    assert_eq!(skipped.len(), 3, "{skipped:?}");
    assert_eq!(skipped[0], (2, "not JSON"));
    assert_eq!(skipped[1].0, 3);
    assert!(
        skipped[1].1.starts_with("a effect-claimed: "),
        "{skipped:?}"
    );
    assert_eq!(skipped[2], (4, "missing task"));
}

#[test]
fn a_version_0_line_of_a_legacy_kind_is_read_and_one_of_an_unknown_kind_is_counted_unreadable() {
    let at = |second: u8, kind: &str| json!({"ts": format!("2026-12-01T00:00:0{second}Z"), "task": "T1", "event": kind});
    let legacy = format!(
        "{OPENED}\n{}\n{}\n{}",
        at(1, "plan-ready"),
        at(2, "ticket-partial"),
        at(3, "brand-new")
    );
    let mut late = at(4, "plan-ready");
    late["writer"] = json!("team-log");
    late["v"] = json!(3);
    late["prev"] = json!(chain::sha256_hex(format!("{legacy}\n").as_bytes()));
    let replay = replayed(&format!("{legacy}\n{late}\n"));
    let skipped: Vec<(u64, &str)> = replay
        .report
        .unreadable
        .iter()
        .map(|skipped| (skipped.line, skipped.problem.as_str()))
        .collect();
    assert_eq!(
        skipped,
        [
            (4, "unknown event kind 'brand-new'"),
            (5, "unknown event kind 'plan-ready'")
        ]
    );
    assert_eq!(replay.report.total, 5);
    assert_eq!(replay.report.breaks, []);
}

#[test]
fn a_launch_line_with_a_role_that_is_none_of_the_eight_is_unreadable_and_names_it() {
    let launch = |ts: &str, role: &str| {
        json!({"ts": ts, "task": "T1", "event": "launch", "role": role, "session": "aaaa1111",
               "worktree": "/w", "toolkits": []})
    };
    let ledger = format!(
        "{OPENED}\n{}\n{}\n",
        launch("2026-12-01T00:00:01Z", "worker"),
        launch("2026-12-01T00:00:02Z", "builder")
    );
    let replay = replayed(&ledger);
    let skipped: Vec<(u64, &str)> = replay
        .report
        .unreadable
        .iter()
        .map(|skipped| (skipped.line, skipped.problem.as_str()))
        .collect();
    assert_eq!(skipped.len(), 1, "{skipped:?}");
    assert_eq!(skipped[0].0, 2);
    assert!(skipped[0].1.contains("worker"), "{skipped:?}");
    assert_eq!(replay.sessions.all().len(), 1);
    assert_eq!(replay.sessions.all()[0].role, Role::Builder);
}

#[test]
fn the_key_index_holds_each_words_act_key_as_its_append_answered() {
    let message = json!({"door": "discord", "id": "1001"});
    let first = json!({"ts": "2026-12-01T00:00:01Z", "task": "T1", "event": "merge-approved",
        "url": "https://github.com/o/r/pull/1", "message": message,
        "act_key": "merge-approved/T1/1001/0123456789ab"});
    let second = json!({"ts": "2026-12-01T00:00:02Z", "task": "T1", "event": "merge-approved",
        "url": "https://github.com/o/r/pull/2", "message": message,
        "act_key": "merge-approved/T1/1001/ba9876543210"});
    let unkeyed = json!({"ts": "2026-12-01T00:00:03Z", "task": "T1", "event": "resumed",
        "id": "hold", "message": {"door": "discord", "id": "1002"}});
    let ledger = format!("{OPENED}\n{first}\n{second}\n{unkeyed}\n");
    let replay = replayed(&ledger);
    let mut keys: Vec<&String> = replay.keys.keys().collect();
    keys.sort();
    assert_eq!(
        keys,
        [
            "merge-approved/T1/1001/0123456789ab",
            "merge-approved/T1/1001/ba9876543210"
        ]
    );
    for held in replay.keys.values() {
        assert_eq!(
            *held,
            Appended {
                push: true,
                inbox: true,
                task: "T1".to_owned(),
                kind: "merge-approved".to_owned(),
                warnings: Vec::new(),
            }
        );
    }
}

#[test]
fn the_key_index_holds_a_door_posts_claim_key_and_no_other_effects() {
    let post = json!({"ts": "2026-12-01T00:00:01Z", "task": "T1", "event": "effect-claimed",
        "effect": "door-post", "target": "1500", "key": "post-0123456789abcdef0123456789abcdef"});
    let settled = json!({"ts": "2026-12-01T00:00:02Z", "task": "T1", "event": "effect-settled",
        "effect": "door-post", "target": "1500", "key": "post-0123456789abcdef0123456789abcdef",
        "outcome": "done"});
    let notice = json!({"ts": "2026-12-01T00:00:03Z", "task": "T1", "event": "effect-claimed",
        "effect": "session-send", "target": "builder", "key": "notice-1"});
    let ledger = format!("{OPENED}\n{post}\n{settled}\n{notice}\n");
    let replay = replayed(&ledger);
    let keys: Vec<&String> = replay.keys.keys().collect();
    assert_eq!(keys, ["post-0123456789abcdef0123456789abcdef"]);
    let held = &replay.keys["post-0123456789abcdef0123456789abcdef"];
    assert_eq!(held.task, "T1");
    assert_eq!(held.kind, "effect-claimed");
}

#[test]
fn the_key_index_holds_each_reports_first_event_as_its_append_answered() {
    let first =
        json!({"ts": "2026-12-01T00:00:01Z", "task": "T1", "event": "thread", "report_id": "r-1"});
    let second =
        json!({"ts": "2026-12-01T00:00:02Z", "task": "T1", "event": "done", "report_id": "r-1"});
    let ledger = format!("{OPENED}\n{first}\n{second}\n");
    let replay = replayed(&ledger);
    assert_eq!(replay.keys.len(), 1);
    let held = replay.keys.get("r-1").expect("r-1");
    assert_eq!(held.task, "T1");
    assert_eq!(held.kind, "conversation");
    assert!(held.warnings.is_empty());
    assert_eq!(
        *held,
        Appended {
            push: held.push,
            inbox: held.inbox,
            task: "T1".to_owned(),
            kind: "conversation".to_owned(),
            warnings: Vec::new(),
        }
    );
}

#[test]
fn a_ledger_file_replays_read_only_and_a_missing_one_is_unavailable() {
    let root = TempDir::new().expect("a temporary directory");
    let platform = FakePlatform::new(root.path()).expect("the fake platform");
    let path: PathBuf = root.path().join("ledger.jsonl");
    fs::write(&path, FIXTURE).expect("the ledger");
    let report = replay::check(&platform, &path).expect("the check");
    assert_eq!(report, replayed(FIXTURE).report);
    assert_eq!(fs::read_to_string(&path).expect("the ledger"), FIXTURE);
    let missing =
        replay::check(&platform, &root.path().join("none.jsonl")).expect_err("a missing ledger");
    assert_eq!(missing.class, Class::Unavailable);
}
