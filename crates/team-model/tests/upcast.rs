#![cfg(test)]

use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};

use serde_json::{Map, Value, json};
use team_model::contract::CONTRACT;
use team_model::error::{Class, LedgerReason, Reason};
use team_model::event::{
    AttachmentRetracted, Closed, Conversation, HistoryRewritten, Merged, Review, ReviewVerdict,
};
use team_model::event::{EventKind, LEGACY_GAPS, LegacyKind, Recorded};
use team_model::ids::{TaskId, Ts};
use team_model::rename::wire_upcast;
use team_model::upcast::{CURRENT_VERSION, upcast, version};

#[test]
#[ignore = "reads the real ledger named by TEAM_REAL_LEDGER, by hand on home-pc"]
fn every_line_of_the_real_ledger_upcasts() {
    let path = std::env::var("TEAM_REAL_LEDGER").unwrap_or_default();
    assert!(
        !path.is_empty(),
        "set TEAM_REAL_LEDGER to the ledger's path"
    );
    let text = std::fs::read_to_string(&path).expect("the ledger at TEAM_REAL_LEDGER reads");
    let mut lines = 0;
    let mut failures: Vec<String> = Vec::new();
    for (index, raw) in text.lines().enumerate() {
        lines += 1;
        let number = index + 1;
        match serde_json::from_str::<Value>(raw) {
            Ok(line) => {
                if let Err(error) = upcast(number, &line) {
                    failures.push(format!("line {number}: {:?}", error.class));
                }
            }
            Err(_) => failures.push(format!("line {number}: not JSON")),
        }
    }
    assert!(lines > 0, "the ledger at TEAM_REAL_LEDGER holds no line");
    assert!(
        failures.is_empty(),
        "{} lines do not upcast: {failures:?}",
        failures.len()
    );
    println!("{lines} lines upcast");
}

fn read(line: &Value) -> EventKind {
    upcast(1, line).expect("the line upcasts").kind
}

fn refusal(number: usize, line: &Value) -> (Class, String) {
    let error = upcast(number, line).expect_err("the line is refused");
    (error.class, error.to_string())
}

#[test]
fn the_current_version_is_7_and_a_line_with_no_v_is_version_0() {
    assert_eq!(CURRENT_VERSION, 7);
    assert_eq!(version(1, &json!({"ts": "x"})).ok(), Some(0));
    assert_eq!(version(1, &json!({"v": 1})).ok(), Some(1));
    assert_eq!(
        version(2, &json!({"v": "1"})).map_err(|error| error.to_string()),
        Err(
            "line 2 does not read as an event: v is \"1\", not a schema version, a whole number"
                .to_owned()
        )
    );
}

#[test]
fn a_version_0_line_reads_with_its_ts_task_and_its_kind_in_version_2s_name() {
    let event = upcast(
        1,
        &json!({"ts": "2026-10-22T01:00:00Z", "task": "T12", "event": "thread", "discord_thread": "11"}),
    )
    .expect("the line upcasts");
    assert_eq!(event.ts, Ts::new("2026-10-22T01:00:00Z").expect("a ts"));
    assert_eq!(event.task, TaskId::new("T12").expect("a task id"));
    assert_eq!(event.kind.kind(), "conversation");
}

#[test]
fn a_version_0_discord_id_written_as_a_whole_number_becomes_a_discord_reference() {
    let id = u64::MAX;
    let line: Value = serde_json::from_str(&format!(
        r#"{{"ts": "2026-10-22T01:00:00Z", "task": "T1", "event": "thread", "discord_thread": {id}}}"#
    ))
    .expect("JSON");
    let EventKind::Conversation(boxed) = read(&line) else {
        panic!("a thread reads as a Conversation");
    };
    let Conversation { conversation, .. } = *boxed;
    assert_eq!(conversation.id(), id.to_string());
    assert_eq!(
        conversation.adapter(),
        team_model::ids::Adapter::DoorDiscord
    );
    let line = json!({"ts": "2026-10-22T01:00:00Z", "task": "T1", "event": "image-retracted",
        "thread": "interview", "discord_thread": 5, "discord_message": 6});
    let EventKind::AttachmentRetracted(boxed) = read(&line) else {
        panic!("an image-retracted reads as an attachment-retracted");
    };
    let AttachmentRetracted {
        conversation,
        message,
        ..
    } = *boxed;
    assert_eq!((conversation.id(), message.id()), ("5", "6"));
}

#[test]
fn a_version_0_numbers_field_holding_whole_numbers_as_strings_reads_them_as_numbers() {
    let line = json!({"ts": "2026-10-23T01:00:00Z", "task": "T1", "event": "review", "verdict": "findings",
        "head": "h", "sent_back": ["1", 2, "30"], "change": ["4"], "before": []});
    let EventKind::Review(boxed) = read(&line) else {
        panic!("a review reads as a Review");
    };
    let Review {
        verdict,
        sent_back,
        change,
        before,
        widening,
        ..
    } = *boxed;
    assert_eq!(verdict, ReviewVerdict::Findings);
    assert_eq!(sent_back, Some(vec![1, 2, 30]));
    assert_eq!(change, Some(vec![4]));
    assert_eq!(before, Some(vec![]));
    assert_eq!(widening, None);
}

#[test]
fn a_version_0_line_missing_a_legacy_gap_reads_it_as_none() {
    assert_eq!(LEGACY_GAPS.len(), 6);
    let closed = json!({"ts": "2026-10-20T01:00:00Z", "task": "T1", "event": "closed"});
    let EventKind::Closed(boxed) = read(&closed) else {
        panic!("a closed reads as a Closed");
    };
    let Closed {
        archive,
        returned,
        kept,
        conversations,
        ..
    } = *boxed;
    assert_eq!(
        (archive, returned, kept, conversations),
        (None, None, None, None)
    );
    let merged = json!({"ts": "2026-10-20T01:00:00Z", "task": "T1", "event": "merged", "pr": 3,
        "merge": "m", "by": "Daniel"});
    let EventKind::Merged(boxed) = read(&merged) else {
        panic!("a merged reads as a Merged");
    };
    let Merged { head, pr, .. } = *boxed;
    assert_eq!((head, pr.to_string()), (None, "3".to_owned()));
    let rewritten = json!({"ts": "2026-10-20T01:00:00Z", "task": "T1", "event": "history-rewritten", "head": "h"});
    let EventKind::HistoryRewritten(boxed) = read(&rewritten) else {
        panic!("a history-rewritten reads as a HistoryRewritten");
    };
    let HistoryRewritten {
        old_head,
        branch,
        head,
        ..
    } = *boxed;
    assert_eq!((old_head, branch, head.as_str()), (None, None, "h"));
}

#[test]
fn a_historical_kind_reads_on_a_version_0_line_alone_and_any_other_unknown_kind_is_refused_by_name()
{
    for (kind, legacy) in [
        ("plan-ready", LegacyKind::PlanReady),
        ("ticket-partial", LegacyKind::TicketPartial),
    ] {
        let mut line = json!({"ts": "2026-10-20T01:00:00Z", "task": "T1", "event": kind, "any": 1});
        let read = read(&line);
        assert_eq!(read, EventKind::Legacy(legacy));
        assert_eq!(read.kind(), kind);
        line["v"] = json!(1);
        assert_eq!(
            refusal(8, &line),
            (
                Class::Bug,
                format!("line 8 does not read as an event: unknown event kind '{kind}'")
            )
        );
    }
    for version in 0..=CURRENT_VERSION {
        let line = json!({"ts": "2026-10-20T01:00:00Z", "task": "T1", "event": "plan-reddy",
            "v": version, "writer": "w", "prev": "00"});
        assert_eq!(
            refusal(9, &line).1,
            "line 9 does not read as an event: unknown event kind 'plan-reddy'"
        );
    }
}

#[test]
fn a_version_1_line_reads_strictly_but_for_its_door_references() {
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "thread", "discord_thread": "11",
        "v": 1, "prev": "00"});
    assert_eq!(read(&line).kind(), "conversation");
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "thread", "discord_thread": 11,
        "v": 1, "prev": "00"});
    let EventKind::Conversation(boxed) = read(&line) else {
        panic!("a thread reads as a conversation");
    };
    assert_eq!(boxed.conversation.id(), "11");
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "thread", "discord_thread": "1a",
        "v": 1, "prev": "00"});
    let (class, words) = refusal(4, &line);
    assert_eq!(class, Class::Bug);
    assert!(
        words.starts_with("line 4 does not read as an event: a conversation: "),
        "{words}"
    );
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "review", "verdict": "pass",
        "head": "h", "sent_back": ["1"], "v": 1, "prev": "00"});
    assert_eq!(refusal(5, &line).0, Class::Bug);
}

#[test]
fn a_version_2_line_reads_in_the_door_neutral_names_with_its_references_as_objects() {
    let line = json!({"ts": "2026-12-06T01:00:00Z", "task": "T1", "event": "attachment-posted",
        "conversation_kind": "task", "conversation": {"door": "discord", "id": "11"},
        "message": {"door": "discord", "id": "22"}, "file": "a.png", "v": 2, "prev": "00"});
    let EventKind::AttachmentPosted(boxed) = read(&line) else {
        panic!("an attachment-posted reads as an AttachmentPosted");
    };
    assert_eq!(
        (
            boxed.conversation.id(),
            boxed.message.id(),
            boxed.file.as_str()
        ),
        ("11", "22", "a.png")
    );
    let fields = EventKind::AttachmentPosted(boxed)
        .fields()
        .expect("the fields serialize");
    assert_eq!(
        fields,
        json!({"conversation_kind": "task", "conversation": {"door": "discord", "id": "11"},
            "message": {"door": "discord", "id": "22"}, "file": "a.png"})
    );
    let line = json!({"ts": "2026-12-06T01:00:00Z", "task": "T1", "event": "walk-message",
        "message": {"door": "slack", "id": "22"}, "v": 2, "prev": "00"});
    assert_eq!(refusal(6, &line).0, Class::Bug);
}

#[test]
fn a_version_3_line_names_its_writer_and_one_without_a_writer_is_refused() {
    let line = json!({"ts": "2026-12-27T01:00:00Z", "task": "T1", "event": "conversation",
        "conversation": {"door": "discord", "id": "11"}, "v": 3, "writer": "team-stow", "prev": "00"});
    let event = upcast(1, &line).expect("the line upcasts");
    assert_eq!(event.writer, Recorded::Known("team-stow".to_owned()));
    assert_eq!(event.writer.to_string(), "team-stow");
    let mut missing = line.clone();
    missing.as_object_mut().expect("an object").remove("writer");
    assert_eq!(
        refusal(3, &missing).1,
        "line 3 does not read as an event: missing writer"
    );
    for held in [json!(7), Value::Null] {
        let mut wrong = line.clone();
        wrong["writer"] = held.clone();
        assert_eq!(
            refusal(3, &wrong).1,
            format!("line 3 does not read as an event: writer is {held}, not a string")
        );
    }
}

#[test]
fn a_version_7_line_carries_a_stow_answers_work_left_and_a_version_6_line_reads_unchanged() {
    let line = |version: u64| {
        json!({"ts": "2026-12-29T01:00:00Z", "task": "T1", "event": "paused",
            "reason": "stowed", "cause": "stow", "role": "builder", "session": "a1a1a1a1",
            "v": version, "writer": "teamd", "prev": "00"})
    };
    for (version, left) in [(6, None), (7, None), (7, Some(false)), (7, Some(true))] {
        let mut line = line(version);
        let mut want =
            json!({"reason": "stowed", "cause": "stow", "role": "builder", "session": "a1a1a1a1"});
        if let Some(left) = left {
            line["work_left"] = json!(left);
            want["work_left"] = json!(left);
        }
        let event = upcast(1, &line).expect("the line upcasts");
        assert_eq!(event.writer, Recorded::Known("teamd".to_owned()));
        assert_eq!(
            event.kind.fields().expect("the fields serialize"),
            want,
            "version {version}"
        );
    }
}

#[test]
fn a_line_below_version_3_answers_not_recorded_for_its_writer_even_where_it_holds_one() {
    for version in [0, 1, 2] {
        let line = json!({"ts": "2026-12-20T01:00:00Z", "task": "T1", "event": "conversation",
            "conversation": {"door": "discord", "id": "11"}, "v": version, "writer": "team-stow", "prev": "00"});
        let event = upcast(1, &line).expect("the line upcasts");
        assert_eq!(event.writer, Recorded::NotRecorded, "version {version}");
        assert_eq!(event.writer.to_string(), "not recorded");
    }
}

#[test]
fn a_line_takes_the_steps_from_its_own_version_on_and_no_step_before_it() {
    let line = |version: u64, writer: &str| {
        json!({"ts": "2026-12-20T01:00:00Z", "task": "T1", "event": "thread",
            "discord_thread": "11", "v": version, "writer": writer, "prev": "00"})
    };
    for version in [0, 1] {
        assert_eq!(read(&line(version, "w")).kind(), "conversation");
    }
    for version in 2..=CURRENT_VERSION {
        assert_eq!(
            refusal(1, &line(version, "w")).1,
            "line 1 does not read as an event: unknown event kind 'thread'"
        );
    }
}

#[test]
fn a_version_above_the_current_is_unavailable_naming_the_line_and_the_build() {
    let newer = CURRENT_VERSION + 1;
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "conversation",
        "conversation": {"door": "discord", "id": "11"}, "v": newer, "writer": "w", "prev": "00"});
    let error = upcast(7, &line).expect_err("a newer line is refused");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(
        error.reason,
        Reason::from(LedgerReason::NewerSchema {
            line: 7,
            version: newer
        })
    );
    assert_eq!(
        error.to_string(),
        format!(
            "line 7 is schema version {newer}, newer than this team-model's {CURRENT_VERSION}: \
             build the current teamd"
        )
    );
}

fn repo_file(path: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join(path)
}

fn jq_wire_upcast(lines: &str) -> Vec<Value> {
    let mut jq = Command::new("jq")
        .arg("-c")
        .arg("-L")
        .arg(repo_file("bin/lib"))
        .arg(r#"include "upcast"; wire_upcast"#)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .expect("jq runs");
    jq.stdin
        .take()
        .expect("jq's stdin")
        .write_all(lines.as_bytes())
        .expect("jq reads the fixture");
    let output = jq.wait_with_output().expect("jq ends");
    assert!(output.status.success(), "jq failed");
    String::from_utf8(output.stdout)
        .expect("jq writes UTF-8")
        .lines()
        .map(|line| serde_json::from_str(line).expect("jq writes JSON"))
        .collect()
}

#[test]
fn every_line_of_the_ledger_shapes_fixture_upcasts_as_wire_upcast_reads_it() {
    let text = std::fs::read_to_string(repo_file("tests/fixtures/ledger-shapes/v0-v1.jsonl"))
        .expect("the fixture reads");
    let lines: Vec<Value> = text
        .lines()
        .map(|line| serde_json::from_str(line).expect("a fixture line is JSON"))
        .collect();
    let by_jq = jq_wire_upcast(&text);
    assert_eq!(by_jq.len(), lines.len());
    assert!(lines.len() >= 48, "{} lines", lines.len());
    for (index, (line, jq)) in lines.iter().zip(&by_jq).enumerate() {
        let number = index + 1;
        assert_eq!(&wire_upcast(line), jq, "line {number}");
        assert_eq!(&wire_upcast(jq), jq, "line {number}: upcast twice is once");
        let event = upcast(number, line).unwrap_or_else(|error| panic!("line {number}: {error}"));
        assert_eq!(Some(event.ts.as_str()), jq["ts"].as_str(), "line {number}");
        assert_eq!(
            Some(event.task.as_str()),
            jq["task"].as_str(),
            "line {number}"
        );
        assert_eq!(
            Some(event.kind.kind()),
            jq["event"].as_str(),
            "line {number}"
        );
        let Ok(Value::Object(fields)) = event.kind.fields() else {
            panic!("line {number}: the fields serialize as an object");
        };
        let Some(spec) = CONTRACT.kind(event.kind.kind()) else {
            panic!(
                "line {number}: {} is a kind of the contract",
                event.kind.kind()
            );
        };
        let typed: Vec<&str> = spec.field_types().iter().map(|(name, _)| *name).collect();
        let Value::Object(read) = jq else {
            panic!("line {number}: jq read an object");
        };
        let untyped: Map<String, Value> = read
            .iter()
            .filter(|(name, _)| {
                !typed.contains(&name.as_str())
                    && !["ts", "task", "event", "v", "prev"].contains(&name.as_str())
            })
            .map(|(name, value)| (name.clone(), value.clone()))
            .collect();
        for (name, value) in &fields {
            assert_eq!(Some(value), read.get(name), "line {number}: {name}");
        }
        for (name, value) in read {
            if typed.contains(&name.as_str()) && !value.is_null() {
                assert_eq!(fields.get(name), Some(value), "line {number}: {name}");
            }
        }
        for name in untyped.keys() {
            assert!(
                !fields.contains_key(name),
                "line {number}: {name} is no field of the kind"
            );
        }
    }
}

#[test]
fn a_line_that_is_no_event_is_a_bug_naming_the_line() {
    let cases = [
        (
            json!([1]),
            "line 3 does not read as an event: not a JSON object",
        ),
        (
            json!({"task": "T1", "event": "failed"}),
            "line 3 does not read as an event: missing ts",
        ),
        (
            json!({"ts": "2026-12-01T01:00:00Z", "task": 1, "event": "failed"}),
            "line 3 does not read as an event: task is 1, not a string",
        ),
        (
            json!({"ts": "2026-12-01T01:00:00Z", "task": "T0", "event": "failed"}),
            "line 3 does not read as an event: 'T0' is not a task id, which looks like T<n>",
        ),
    ];
    for (line, words) in cases {
        assert_eq!(refusal(3, &line), (Class::Bug, words.to_owned()));
    }
}
