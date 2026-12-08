use serde_json::{Value, json};
use team_core::words::in_force;
use team_model::verify::ReadKind;
use team_model::word::WordState;

const URL: &str = "https://github.com/o/r/pull/12";

fn opened(task: &str) -> Value {
    json!({"ts": "2026-12-07T09:00:00Z", "task": task, "event": "opened", "path": "small", "project": "p", "type": "feature", "title": "t", "branch": "b", "base": "dev", "base_sha": "s", "worktree": "w"})
}

fn line(task: &str, event: &str, fields: Value) -> Value {
    let mut line = json!({"ts": "2026-12-07T10:00:00Z", "task": task, "event": event});
    if let (Some(line), Value::Object(fields)) = (line.as_object_mut(), fields) {
        line.extend(fields);
    }
    line
}

fn listed(tasks: &[(String, Vec<Value>)]) -> Vec<(String, ReadKind, WordState, String)> {
    in_force(tasks)
        .into_iter()
        .map(|word| {
            (
                word.word.to_string(),
                word.kind,
                word.state,
                word.message.id().to_owned(),
            )
        })
        .collect()
}

#[test]
fn the_words_in_force_are_an_unmerged_merge_word_a_standing_daniel_plan_approval_and_an_unrun_scripts_yes()
 {
    let merge = line(
        "T1",
        "merge-approved",
        json!({"url": URL, "head": "abcdef1", "message": "101"}),
    );
    let plan = line(
        "T1",
        "plan-approved",
        json!({"by": "Daniel", "ask": "plan", "message": "102", "plan": ["a"]}),
    );
    let asked = line("T1", "asked", json!({"id": "go", "script": "run.sh"}));
    let yes = line(
        "T1",
        "answered",
        json!({"id": "go", "answer": "yes", "message": "103"}),
    );
    let task = vec![
        opened("T1"),
        line("T1", "conversation", json!({"conversation": "900"})),
        merge.clone(),
        plan.clone(),
        asked.clone(),
        yes.clone(),
    ];
    assert_eq!(
        listed(&[("T1".to_owned(), task.clone())]),
        vec![
            (
                "merge-approved/T1/101".to_owned(),
                ReadKind::Merge,
                WordState::Logged,
                "101".to_owned()
            ),
            (
                "plan-approved/T1/102".to_owned(),
                ReadKind::Plan,
                WordState::Logged,
                "102".to_owned()
            ),
            (
                "answered/T1/103".to_owned(),
                ReadKind::ScriptYes,
                WordState::Logged,
                "103".to_owned()
            ),
        ]
    );
    let conversations: Vec<String> = in_force(&[("T1".to_owned(), task.clone())])
        .first()
        .map(|word| {
            word.conversations
                .iter()
                .map(|known| known.id().to_owned())
                .collect()
        })
        .unwrap_or_default();
    assert_eq!(conversations, vec!["900".to_owned()]);

    let mut ended = task.clone();
    ended.push(line(
        "T1",
        "merged",
        json!({"pr": 12, "merge": "m", "head": "abcdef1", "by": "x"}),
    ));
    ended.push(line(
        "T1",
        "plan-approval-withdrawn",
        json!({"message": "104"}),
    ));
    ended.push(line("T1", "ran", json!({"id": "go", "exit": 0})));
    assert_eq!(listed(&[("T1".to_owned(), ended)]), vec![]);

    let coordinators = vec![
        opened("T2"),
        line(
            "T2",
            "plan-approved",
            json!({"by": "coordinator", "plan": ["a"]}),
        ),
        line("T2", "asked", json!({"id": "q"})),
        line(
            "T2",
            "answered",
            json!({"id": "q", "answer": "fine", "message": "105"}),
        ),
    ];
    assert_eq!(listed(&[("T2".to_owned(), coordinators)]), vec![]);

    let mut closed = task;
    closed.push(line("T1", "closed", json!({"outcome": "merged"})));
    let closed_words = listed(&[("T1".to_owned(), closed)]);
    assert!(closed_words.is_empty(), "{closed_words:?}");
}

#[test]
fn a_voided_word_is_out_of_force_and_a_deferred_one_stands_deferred_until_it_is_confirmed() {
    let base = vec![
        opened("T3"),
        line(
            "T3",
            "merge-approved",
            json!({"url": URL, "head": "abcdef1", "message": "201"}),
        ),
    ];
    let mut deferred = base.clone();
    deferred.push(line(
        "T3",
        "word-deferred",
        json!({"word": "merge-approved/T3/201", "reason": "down"}),
    ));
    assert_eq!(
        listed(&[("T3".to_owned(), deferred.clone())]),
        vec![(
            "merge-approved/T3/201".to_owned(),
            ReadKind::Merge,
            WordState::Deferred,
            "201".to_owned()
        )]
    );
    let mut confirmed = deferred.clone();
    confirmed.push(line(
        "T3",
        "word-confirmed",
        json!({"word": "merge-approved/T3/201"}),
    ));
    assert_eq!(
        listed(&[("T3".to_owned(), confirmed)]),
        vec![(
            "merge-approved/T3/201".to_owned(),
            ReadKind::Merge,
            WordState::Logged,
            "201".to_owned()
        )]
    );
    let mut voided = deferred;
    voided.push(line(
        "T3",
        "word-voided",
        json!({"word": "merge-approved/T3/201", "reason": "edited"}),
    ));
    assert_eq!(listed(&[("T3".to_owned(), voided)]), vec![]);
}
