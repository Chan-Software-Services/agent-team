#![cfg(test)]

use serde_json::{Value, json};
use team_model::error::{Class, Reason};
use team_model::event::{
    AttachmentRetracted, Closed, Conversation, HistoryRewritten, Merged, Review, ReviewVerdict,
};
use team_model::event::{EventKind, LEGACY_GAPS};
use team_model::ids::{TaskId, Ts};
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
fn the_current_version_is_1_and_a_line_with_no_v_is_version_0() {
    assert_eq!(CURRENT_VERSION, 1);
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
fn a_version_0_line_reads_with_its_ts_task_and_kind() {
    let event = upcast(
        1,
        &json!({"ts": "2026-10-22T01:00:00Z", "task": "T12", "event": "thread", "discord_thread": "11"}),
    )
    .expect("the line upcasts");
    assert_eq!(event.ts, Ts::new("2026-10-22T01:00:00Z").expect("a ts"));
    assert_eq!(event.task, TaskId::new("T12").expect("a task id"));
    assert_eq!(event.kind.kind(), "thread");
}

#[test]
fn a_version_0_discord_id_written_as_a_whole_number_becomes_its_digits() {
    let line: Value = serde_json::from_str(
        r#"{"ts": "2026-10-22T01:00:00Z", "task": "T1", "event": "thread", "discord_thread": 1234567890123456789}"#,
    )
    .expect("JSON");
    let EventKind::Conversation(boxed) = read(&line) else {
        panic!("a thread reads as a Conversation");
    };
    let Conversation { conversation, .. } = *boxed;
    assert_eq!(conversation.id(), "1234567890123456789");
    assert_eq!(
        conversation.adapter(),
        team_model::ids::Adapter::DoorDiscord
    );
    let line = json!({"ts": "2026-10-22T01:00:00Z", "task": "T1", "event": "image-retracted",
        "thread": "interview", "discord_thread": 5, "discord_message": 6});
    let EventKind::AttachmentRetracted(boxed) = read(&line) else {
        panic!("an image-retracted reads as an AttachmentRetracted");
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
        threads,
        ..
    } = *boxed;
    assert_eq!((archive, returned, kept, threads), (None, None, None, None));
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
fn a_version_0_line_of_a_kind_the_contract_lacks_reads_as_unknown() {
    for kind in ["plan-ready", "ticket-partial"] {
        let line = json!({"ts": "2026-10-20T01:00:00Z", "task": "T1", "event": kind, "any": 1});
        assert_eq!(
            read(&line),
            EventKind::Unknown {
                kind: kind.to_owned()
            }
        );
    }
}

#[test]
fn a_version_1_line_reads_strictly() {
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "thread", "discord_thread": "11",
        "v": 1, "prev": "00"});
    assert_eq!(read(&line).kind(), "thread");
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "thread", "discord_thread": 11,
        "v": 1, "prev": "00"});
    let (class, words) = refusal(4, &line);
    assert_eq!(class, Class::Bug);
    assert!(
        words.starts_with("line 4 does not read as an event: a thread: "),
        "{words}"
    );
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "review", "verdict": "pass",
        "head": "h", "sent_back": ["1"], "v": 1, "prev": "00"});
    assert_eq!(refusal(5, &line).0, Class::Bug);
}

#[test]
fn a_version_above_the_current_is_unavailable_naming_the_line_and_the_build() {
    let line = json!({"ts": "2026-12-01T01:00:00Z", "task": "T1", "event": "thread", "discord_thread": "11",
        "v": 2, "prev": "00"});
    let error = upcast(7, &line).expect_err("a newer line is refused");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(
        error.reason,
        Reason::NewerSchema {
            line: 7,
            version: 2
        }
    );
    assert_eq!(
        error.to_string(),
        "line 7 is schema version 2, newer than this team-model's 1: build the current teamd"
    );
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
