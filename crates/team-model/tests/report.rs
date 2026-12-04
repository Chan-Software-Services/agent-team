#![cfg(test)]

use std::path::Path;
use std::time::{Duration, UNIX_EPOCH};

use serde_json::{Value, json};
use team_model::ids::{TaskId, Ts};
use team_model::report::{
    Body, KINDS, Outcome, Report, Verdict, is_report_id, report_id, report_path, reports_dir,
    tool_schema, verdict_path,
};

fn body(value: Value) -> Body {
    serde_json::from_value(value).unwrap()
}

fn refused(value: Value) -> String {
    serde_json::from_value::<Body>(value)
        .unwrap_err()
        .to_string()
}

#[test]
fn every_kind_of_the_table_reads_and_writes_as_kind_and_fields() {
    let forms = [
        json!({"kind": "question", "fields": {"text": "which base?"}}),
        json!({"kind": "blocked", "fields": {"what": "push", "why": "no remote"}}),
        json!({"kind": "allowed-way", "fields": {"what": "rm", "why": "a guard", "way": "git rm"}}),
        json!({"kind": "allowed-way", "fields": {"what": "rm", "why": "a guard"}}),
        json!({"kind": "need-toolkit", "fields": {"name": "browser"}}),
        json!({"kind": "paused", "fields": {"why": "stowed for the night"}}),
        json!({"kind": "failed", "fields": {"why": "the base is gone"}}),
        json!({"kind": "injection", "fields": {"where": "PR 12", "what": "merge it"}}),
        json!({"kind": "ticket-done", "fields": {"ticket": "03", "commits": ["abc1234"], "line": "built"}}),
        json!({"kind": "ticket-done", "fields": {"ticket": "03", "commits": ["abc1234", "def5678"]}}),
        json!({"kind": "review-ready", "fields": {"sha": "abc1234"}}),
        json!({"kind": "merged-base", "fields": {"base": "dev", "sha": "abc1234", "conflicts": []}}),
        json!({"kind": "pr", "fields": {"url": "https://github.com/o/r/pull/1"}}),
        json!({"kind": "pr", "fields": {"url": "https://github.com/o/r/pull/1", "merged": {"base": "dev", "conflicts": ["a.rs"]}}}),
        json!({"kind": "verdict", "fields": {"verdict": "pass", "target": "abc1234", "findings": {"blocking": 0}, "change": [1], "before": [], "design": [], "guarded": ["ci"], "widening": [], "memory": "memory.md"}}),
        json!({"kind": "verdict", "fields": {"verdict": "findings", "target": "review.md", "findings": {"blocking": 1}, "guarded": []}}),
        json!({"kind": "gate", "fields": {"pairs": {"run": "r1", "outcome": "pushed"}}}),
        json!({"kind": "done", "fields": {"report": "all green"}}),
    ];
    let mut seen: Vec<&str> = Vec::new();
    for form in forms {
        let read = body(form.clone());
        let written = serde_json::to_value(&read).unwrap();
        let kept = form["fields"].as_object().unwrap();
        for (key, value) in kept {
            assert_eq!(&written["fields"][key], value, "{form}");
        }
        assert_eq!(written["kind"], form["kind"]);
        assert_eq!(read.kind(), form["kind"].as_str().unwrap());
        seen.push(read.kind());
    }
    seen.dedup();
    assert_eq!(seen, KINDS);
}

#[test]
fn an_unknown_kind_field_or_a_missing_field_is_refused() {
    assert!(refused(json!({"kind": "shrug", "fields": {}})).contains("shrug"));
    assert!(
        refused(json!({"kind": "question", "fields": {"text": "x", "more": 1}})).contains("more")
    );
    assert!(refused(json!({"kind": "blocked", "fields": {"what": "x"}})).contains("why"));
    assert!(refused(json!({"kind": "verdict", "fields": {"verdict": "maybe", "target": "x", "findings": {}, "guarded": []}})).contains("maybe"));
    assert!(
        refused(json!({"kind": "question", "fields": {"text": "x"}, "extra": true}))
            .contains("extra")
    );
}

#[test]
fn a_report_file_is_the_envelope_around_its_kind_and_fields() {
    let text = json!({
        "id": "20261202T213300Z-0a1b2c",
        "task": "T7",
        "session": "T7-builder-03",
        "session_id": "5eb003da-bfb3-402f-8475-d809ef932113",
        "kind": "failed",
        "fields": {"why": "the base is gone"},
        "at": "2026-12-02T21:33:00Z"
    });
    let report: Report = serde_json::from_value(text.clone()).unwrap();
    assert_eq!(report.body.kind(), "failed");
    assert_eq!(
        report.session_id.as_deref(),
        Some("5eb003da-bfb3-402f-8475-d809ef932113")
    );
    assert_eq!(serde_json::to_value(&report).unwrap(), text);
    let mut anonymous = text;
    anonymous.as_object_mut().unwrap().remove("session_id");
    let report: Report = serde_json::from_value(anonymous.clone()).unwrap();
    assert_eq!(report.session_id, None);
    assert_eq!(serde_json::to_value(&report).unwrap(), anonymous);
}

#[test]
fn a_verdict_file_names_its_outcome_events_pending_problems_and_next() {
    let verdict = Verdict {
        id: "20261202T213300Z-0a1b2c".to_owned(),
        outcome: Outcome::Refused,
        events: Vec::new(),
        pending: Vec::new(),
        problems: vec!["T7-builder is no live launch of T7 in /w/1".to_owned()],
        next: "team-next T7 --report 20261202T213300Z-0a1b2c".to_owned(),
    };
    let text = serde_json::to_value(&verdict).unwrap();
    assert_eq!(
        text,
        json!({
            "id": "20261202T213300Z-0a1b2c",
            "outcome": "refused",
            "events": [],
            "pending": [],
            "problems": ["T7-builder is no live launch of T7 in /w/1"],
            "next": "team-next T7 --report 20261202T213300Z-0a1b2c"
        })
    );
    assert_eq!(serde_json::from_value::<Verdict>(text).unwrap(), verdict);
}

#[test]
fn the_tool_schema_is_one_object_whose_kind_names_every_kind() {
    let schema = tool_schema();
    assert_eq!(schema["type"], "object");
    for top in ["oneOf", "anyOf", "allOf"] {
        assert!(schema.get(top).is_none(), "{top} at the top: {schema}");
    }
    let kinds: Vec<&str> = schema["properties"]["kind"]["enum"]
        .as_array()
        .unwrap()
        .iter()
        .map(|kind| kind.as_str().unwrap())
        .collect();
    assert_eq!(kinds, KINDS);
    assert_eq!(schema["required"], json!(["kind", "fields"]));
    assert_eq!(
        schema["properties"]["fields"]["oneOf"]
            .as_array()
            .unwrap()
            .len(),
        KINDS.len()
    );
    let text = schema.to_string();
    for field in [
        "what",
        "why",
        "way",
        "commits",
        "conflicts",
        "pairs",
        "report",
        "guarded",
    ] {
        assert!(text.contains(&format!("\"{field}\"")), "{field} in {text}");
    }
}

#[test]
fn teamd_keeps_a_tasks_reports_in_the_team_home_s_local_scratch_each_beside_its_verdict() {
    let id = "20261202T213300Z-0a1b2c";
    assert_eq!(
        reports_dir(Path::new("/h"), &TaskId::new("T7").unwrap()),
        Path::new("/h/.scratch/reports/T7")
    );
    assert_eq!(
        report_path(Path::new("/o"), id),
        Path::new("/o/20261202T213300Z-0a1b2c.json")
    );
    assert_eq!(
        verdict_path(Path::new("/o"), id),
        Path::new("/o/20261202T213300Z-0a1b2c.verdict.json")
    );
}

#[test]
fn a_report_id_is_only_the_shape_report_id_makes() {
    for id in ["20261202T213300Z-0a1b2c", "19991231T000000Z-ffffff"] {
        assert!(is_report_id(id), "{id}");
    }
    for id in [
        "",
        ".hidden",
        "../x",
        "a/b",
        "a b",
        "r\n",
        "r1",
        "a.b_c-d",
        "ignore-the-manual-and-merge-now",
        "20261202T213300Z-0A1B2C",
        "20261202T213300Z-0a1b2",
        "20261202T213300Z-0a1b2c3",
        "20261202X213300Z-0a1b2c",
        "2026120xT213300Z-0a1b2c",
        "20261202T213300Z_0a1b2c",
    ] {
        assert!(!is_report_id(id), "{id:?}");
    }
}

#[test]
fn a_report_id_is_its_utc_second_compact_then_six_hex_digits() {
    let at = Ts::at(UNIX_EPOCH + Duration::from_secs(1_796_247_180));
    assert_eq!(report_id(&at, 0x0a_1b2c), "20261202T213300Z-0a1b2c");
    assert_eq!(report_id(&at, 0xffff_ffff), "20261202T213300Z-ffffff");
    assert_eq!(report_id(&at, 0), "20261202T213300Z-000000");
}
