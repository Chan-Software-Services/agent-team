#![cfg(test)]

use serde_json::{Map, Value, json};
use team_model::cases;
use team_model::consult::{Mode, Packet, Subject};
use team_model::ids::TaskId;

const QUESTION: &str = "**Q3** - **Where the retry count lives**: Which file holds it?

A. In the engine's config file
B. In the project registry

Recommended: B";

const JUDGE_PACKET: &str = "Mode: choose
Task: T7
Question: Where the retry count lives: Which file holds it?
Options:
A. In the engine's config file
B. In the project registry

Decisions:
D1. \"One home for each setting.\" - docs/adr/2026-11-01-settings.md

Preferences:
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)

Evidence:
E1. \"the engine reads the registry\" - docs/engine.md
";

const PREFERENCES: &str = "# Preferences

## code
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)
- P4 [shop] Ship small changes. (2026-11-02, 1001)
- P5 [all] Name a setting after what it changes. (2026-12-01, 1002)
";

fn a_case() -> Map<String, Value> {
    let case = json!({
        "id": "c1",
        "ask": {
            "id": "question-1", "path": "feature",
            "script": false, "ops": false, "held": false
        },
        "task": "T7",
        "project": "proj",
        "asked": "2026-11-20T10:00:00Z",
        "question": QUESTION,
        "recommended": "B",
        "answered": "2026-11-20T12:00:00Z",
        "daniel": "B",
        "must": "none",
        "undo": "later",
        "seen": false,
        "turned": false,
        "group": "none",
        "judge_packet": JUDGE_PACKET,
    });
    case.as_object().cloned().unwrap_or_default()
}

fn line(case: Map<String, Value>) -> String {
    Value::Object(case).to_string()
}

fn refusals(file: &str) -> Vec<(usize, String)> {
    match cases::read(file, PREFERENCES) {
        Ok(_) => Vec::new(),
        Err(refused) => refused
            .lines
            .into_iter()
            .map(|refused| (refused.line, refused.why.to_string()))
            .collect(),
    }
}

#[test]
fn both_packets_of_a_case_carry_the_tests_task() -> Result<(), String> {
    let cases = cases::read(&line(a_case()), PREFERENCES).map_err(|why| why.to_string())?;
    let [case] = cases.as_slice() else {
        return Err(format!("{} cases", cases.len()));
    };
    let test = TaskId::new("T830").map_err(|why| why.to_string())?;
    let packets = case.packets(&test);

    assert_eq!(
        packets.judge,
        JUDGE_PACKET.replace("Task: T7\n", "Task: T830\n")
    );
    let judge = Packet::parse(&packets.judge).map_err(|why| why.to_string())?;
    assert_eq!(judge.task(), Some(&test));

    let classifier = Packet::parse(&packets.classifier).map_err(|why| why.to_string())?;
    assert_eq!(classifier.mode(), Mode::Classify);
    assert_eq!(classifier.task(), Some(&test));
    assert_eq!(
        classifier.subject(),
        &Subject::Classify {
            id: "question-1.Q3".to_owned(),
            project: "proj".to_owned(),
            question: QUESTION.to_owned(),
            judge: Some(packets.judge.trim_end().to_owned()),
        }
    );
    Ok(())
}

#[test]
fn a_judge_packet_with_no_task_line_gets_the_tests() -> Result<(), String> {
    let mut case = a_case();
    case.insert(
        "judge_packet".to_owned(),
        json!(JUDGE_PACKET.replace("Task: T7\n", "")),
    );
    let cases = cases::read(&line(case), PREFERENCES).map_err(|why| why.to_string())?;
    let test = TaskId::new("T830").map_err(|why| why.to_string())?;
    let packets = cases.first().ok_or("no case")?.packets(&test);
    assert_eq!(
        packets.judge,
        JUDGE_PACKET.replace("Task: T7\n", "Task: T830\n")
    );
    Ok(())
}

#[test]
fn a_case_with_a_field_of_no_use_is_refused_by_its_line() {
    let mut extra = a_case();
    extra.insert("id".to_owned(), json!("c2"));
    extra.insert("from".to_owned(), json!("ops"));
    let file = format!("{}\n{}\n", line(a_case()), line(extra));

    let refused = refusals(&file);
    assert!(
        matches!(refused.as_slice(), [(2, why)] if why.contains("unknown field `from`")),
        "{refused:?}"
    );
}

fn with(field: &str, value: Value) -> Map<String, Value> {
    let mut case = a_case();
    case.insert(field.to_owned(), value);
    case
}

fn refused_for(case: Map<String, Value>, part: &str) {
    let refused = refusals(&line(case));
    assert!(
        matches!(refused.as_slice(), [(1, why)] if why.contains(part)),
        "{part}: {refused:?}"
    );
}

#[test]
fn a_judge_packet_must_quote_the_entries_said_before_the_day_asked_and_no_other() {
    let entry = "- P3 [all] Keep one home for each setting. (2026-11-02, 1001)";
    let later = "- P5 [all] Name a setting after what it changes. (2026-12-01, 1002)";
    let more = JUDGE_PACKET.replace(entry, &format!("{entry}\n{later}"));
    refused_for(with("judge_packet", json!(more)), "holds - P5");
    let fewer = JUDGE_PACKET.replace(&format!("{entry}\n"), "");
    refused_for(with("judge_packet", json!(fewer)), "lacks - P3");
    let twice = JUDGE_PACKET.replace(entry, &format!("{entry}\n{entry}"));
    refused_for(with("judge_packet", json!(twice)), "once each");
    refused_for(with("asked", json!("2026-11-02T23:00:00Z")), "holds - P3");
    let sourced =
        "- P3 [all] Keep one home for each setting. (2026-11-02, docs/settings.md (limits))";
    let case = with("judge_packet", json!(JUDGE_PACKET.replace(entry, sourced)));
    let read = cases::read(&line(case), &PREFERENCES.replace(entry, sourced));
    assert_eq!(
        read.map(|cases| cases.len()).map_err(|why| why.to_string()),
        Ok(1)
    );
}

#[test]
fn a_value_outside_a_fields_list_is_refused() {
    refused_for(with("must", json!(6)), "must: 6");
    refused_for(with("must", json!("3")), "must:");
    refused_for(with("group", json!("seen")), "group: seen");
    let mut no_group = a_case();
    no_group.remove("group");
    refused_for(no_group, "missing field `group`");
    refused_for(with("undo", json!("soon")), "undo: soon");
    refused_for(with("id", json!("../c1")), "id:");
    refused_for(with("task", json!("830")), "task:");
    refused_for(with("asked", json!("2026-11-20")), "asked:");
    refused_for(with("answered", json!("noon")), "answered:");
    refused_for(
        with("answered", json!("2026-11-20T09:59:59Z")),
        "answered: 2026-11-20T09:59:59Z is before asked",
    );
    refused_for(with("daniel", json!("C")), "daniel: C is not one of A, B");
    refused_for(with("recommended", json!("claim")), "recommended: claim");
    let mut ask = a_case();
    ask["ask"]["words"] = json!("go");
    refused_for(ask, "unknown field `words`");
}

#[test]
fn a_question_not_in_the_live_form_is_refused() {
    let unlettered = "**Q3** - **Where the retry count lives**: Which file holds it?";
    refused_for(with("question", json!(unlettered)), "no lettered options");
    let other = QUESTION.replace("Recommended: B", "Recommended: A");
    refused_for(with("question", json!(other)), "names B");
    let twice = format!("{QUESTION}\nRecommended: B");
    refused_for(with("question", json!(twice)), "names B");
    let two = format!("{QUESTION}\n\n**Q4** - **Another**: Which?\n\nA. One\nB. Two");
    refused_for(with("question", json!(two)), "not one question");
}

#[test]
fn a_turned_case_has_no_answer_of_daniels() -> Result<(), String> {
    refused_for(with("turned", json!(true)), "a turned case");
    let mut turned = with("turned", json!(true));
    turned.insert("daniel".to_owned(), json!("none"));
    refused_for(turned.clone(), "a turned case");
    turned.insert("answered".to_owned(), json!(""));
    cases::read(&line(turned), PREFERENCES).map_err(|why| why.to_string())?;
    Ok(())
}

#[test]
fn a_second_case_with_one_id_is_refused_and_a_blank_line_is_no_case() {
    let file = format!("{}\n\n{}\n", line(a_case()), line(a_case()));
    let refused = refusals(&file);
    assert!(
        matches!(refused.as_slice(), [(3, why)] if why.contains("a second case with the id c1")),
        "{refused:?}"
    );
}

const PLAN_QUESTION: &str = "Approve the plan for T7: one home for the retry count.";

const AUDIT_PACKET: &str = "Mode: audit
Task: T7
Claim: The plan for T7 is ready to build.
Negation: The plan for T7 is not ready to build.

Decisions: none

Preferences:
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)

Evidence: none
";

fn a_plan_case() -> Map<String, Value> {
    let mut case = a_case();
    case.insert(
        "ask".to_owned(),
        json!({
            "id": "plan-1", "path": "feature",
            "script": false, "ops": false, "held": false, "plan_spoken": true
        }),
    );
    case.insert("question".to_owned(), json!(PLAN_QUESTION));
    case.insert("recommended".to_owned(), json!("claim"));
    case.insert("daniel".to_owned(), json!("other"));
    case.insert("judge_packet".to_owned(), json!(AUDIT_PACKET));
    case
}

#[test]
fn a_plan_case_recommends_its_claim_and_says_whether_daniel_had_spoken() -> Result<(), String> {
    let cases = cases::read(&line(a_plan_case()), PREFERENCES).map_err(|why| why.to_string())?;
    let case = cases.first().ok_or("no case")?;
    assert!(case.is_plan());
    assert!(case.facts.plan_spoken);

    let mut unsaid = a_plan_case();
    unsaid.insert(
        "ask".to_owned(),
        json!({"id": "plan-1", "path": "", "script": false, "ops": false, "held": false}),
    );
    refused_for(unsaid, "plan_spoken");
    let mut spoken = a_case();
    spoken["ask"]["plan_spoken"] = json!(false);
    refused_for(spoken, "plan_spoken");

    let mut choice = a_plan_case();
    choice.insert("daniel".to_owned(), json!("B"));
    refused_for(choice, "daniel: B is not one of claim");
    let mut chosen = a_plan_case();
    chosen.insert("judge_packet".to_owned(), json!(JUDGE_PACKET));
    refused_for(chosen, "not a Mode: audit packet");
    Ok(())
}
