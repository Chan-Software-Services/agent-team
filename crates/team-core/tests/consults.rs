#![cfg(test)]

use team_core::replay;
use team_model::ids::{BodyHash, TaskId};

fn record() -> String {
    "0f".repeat(32)
}

fn ledger() -> String {
    let record = record();
    [
        r#"{"ts":"2026-12-01T10:00:00Z","task":"T7","event":"opened","project":"agent-team"}"#.to_owned(),
        format!(
            r#"{{"ts":"2026-12-01T10:01:00Z","task":"T7","event":"consult-cited","record":"{record}","recommends":"A","by":"q1"}}"#
        ),
        format!(
            r#"{{"ts":"2026-12-01T10:02:00Z","task":"team","event":"consult-cited","record":"{record}","recommends":"claim","by":"plan"}}"#
        ),
    ]
    .join("\n")
        + "\n"
}

#[test]
fn a_consult_cited_line_is_kept_with_its_task_label_and_asker() {
    let replayed = replay::replay(ledger().as_bytes()).expect("the ledger replays");
    let cited = replayed.consults.cited();
    assert_eq!(cited.len(), 2);
    assert_eq!(cited[0].task, TaskId::new("T7").expect("a task"));
    assert_eq!(cited[0].record, BodyHash::new(record()).expect("a hash"));
    assert_eq!(cited[0].recommends, "A");
    assert_eq!(cited[0].by, "q1");
    assert!(cited[1].task.is_team());
    assert_eq!(cited[1].ts.as_str(), "2026-12-01T10:02:00Z");
}
