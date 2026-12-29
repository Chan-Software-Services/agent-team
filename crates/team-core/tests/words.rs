#![cfg(test)]

use std::sync::Arc;

use serde_json::{Value, json};
use team_core::held::Text;
use team_core::replay::replay;
use team_core::words::{Found, InForce, Skipped, Words};
use team_model::ids::DoorRef;
use team_model::verify::ReadKind;
use team_model::word::{WordInput, WordState};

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

fn replayed(tasks: &[(String, Vec<Value>)]) -> Words {
    let ledger: String = tasks
        .iter()
        .flat_map(|(_, events)| events)
        .map(|event| format!("{event}\n"))
        .collect();
    let replayed = replay(ledger.as_bytes()).unwrap_or_else(|error| panic!("{error}"));
    assert_eq!(replayed.report.unreadable, Vec::new());
    replayed.words.as_ref().clone()
}

fn in_force(tasks: &[(String, Vec<Value>)], replayed: &Words) -> Found {
    let mut found = Found::default();
    for (task, events) in tasks {
        found.add(task, events, replayed);
    }
    found
}

fn found(tasks: &[(String, Vec<Value>)]) -> Found {
    in_force(tasks, &replayed(tasks))
}

fn held(tasks: &[(String, Vec<Value>)]) -> Vec<InForce> {
    let found = found(tasks);
    assert_eq!(found.skipped, Vec::new());
    found.words
}

fn listed(tasks: &[(String, Vec<Value>)]) -> Vec<(String, ReadKind, WordState, String)> {
    held(tasks)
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
        json!({"by": "Daniel", "ask": "plan", "message": "102", "plan": {"plan.md": "a"}}),
    );
    let asked = line(
        "T1",
        "asked",
        json!({"id": "go", "text": "Run it?", "script": "run.sh"}),
    );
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
    let conversations: Vec<String> = held(&[("T1".to_owned(), task.clone())])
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
            json!({"by": "coordinator", "plan": {"plan.md": "a"}}),
        ),
        line("T2", "asked", json!({"id": "q", "text": "Fine?"})),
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

#[test]
fn a_words_since_is_the_time_of_the_line_that_gave_it_its_state() {
    let at = |minute: u32, event: &str, fields: Value| {
        let mut line = line("T3", event, fields);
        line["ts"] = json!(format!("2026-12-07T10:0{minute}:00Z"));
        line
    };
    let word = json!({"word": "merge-approved/T3/201"});
    let merge = json!({"url": URL, "head": "abcdef1", "message": "201"});
    let down = json!({"word": "merge-approved/T3/201", "reason": "down"});
    let lines = [
        opened("T3"),
        at(1, "merge-approved", merge.clone()),
        at(2, "word-confirmed", word.clone()),
        at(3, "word-deferred", down.clone()),
        at(4, "word-deferred", down),
        at(5, "merge-approved", merge),
        at(6, "word-confirmed", word),
    ];
    let since = |count: usize| {
        let words = replayed(&[("T3".to_owned(), lines[..count].to_vec())]);
        let [word] = words.all() else {
            panic!("one word, not {:?}", words.all());
        };
        word.since.to_string()
    };
    for (count, minute, why) in [
        (2, 1, "the granting line's"),
        (3, 1, "a confirmation of a word not deferred is refused"),
        (4, 3, "the deferral's"),
        (5, 3, "a second deferral is refused"),
        (
            6,
            3,
            "the word logged again while deferred stays in its state",
        ),
        (7, 6, "the confirmation's"),
    ] {
        assert_eq!(
            since(count),
            format!("2026-12-07T10:0{minute}:00Z"),
            "{why}"
        );
    }
}

fn skipped(task: &str, kind: &str, reason: &str) -> Skipped {
    Skipped {
        task: task.to_owned(),
        kind: kind.to_owned(),
        reason: reason.to_owned(),
    }
}

#[test]
fn a_line_that_should_be_a_word_and_does_not_read_is_skipped_with_its_task_kind_and_reason() {
    let unnumbered = "https://github.com/o/r/pull/twelve";
    let open = vec![
        opened("T4"),
        line(
            "T4",
            "merge-approved",
            json!({"url": unnumbered, "head": "abcdef1", "message": "301"}),
        ),
        line(
            "T4",
            "merge-approved",
            json!({"head": "abcdef1", "message": "302"}),
        ),
        line(
            "T4",
            "merge-approved",
            json!({"url": URL, "head": "abcdef1", "message": "x303"}),
        ),
        line(
            "T4",
            "merge-approved",
            json!({"url": URL, "head": "abcdef1"}),
        ),
        line("T4", "answered", json!({"answer": "yes", "message": "304"})),
        line(
            "T4",
            "plan-approved",
            json!({"by": "Daniel", "ask": "plan", "plan": {"plan.md": "a"}}),
        ),
        line("T4", "ran", json!({"id": "go", "exit": 0})),
        line(
            "T4",
            "merge-approved",
            json!({"url": URL, "head": "abcdef1", "message": "305"}),
        ),
    ];
    let mut closed = vec![
        opened("T5"),
        line(
            "T5",
            "merge-approved",
            json!({"url": unnumbered, "head": "abcdef1", "message": "306"}),
        ),
    ];
    closed.push(line("T5", "closed", json!({"outcome": "merged"})));
    let unnamed = vec![
        opened("t6"),
        line(
            "t6",
            "merge-approved",
            json!({"url": URL, "head": "abcdef1", "message": "307"}),
        ),
    ];
    let found = in_force(
        &[
            ("T4".to_owned(), open),
            ("T5".to_owned(), closed),
            ("t6".to_owned(), unnamed),
        ],
        &Words::new(),
    );
    let words: Vec<String> = found
        .words
        .iter()
        .map(|word| word.word.to_string())
        .collect();
    assert_eq!(words, ["merge-approved/T4/305"]);
    assert_eq!(found.skipped.len(), 6, "{:?}", found.skipped);
    assert_eq!(
        found.skipped[..2],
        [
            skipped(
                "T4",
                "merge-approved",
                "its url https://github.com/o/r/pull/twelve does not end in a pull request's number"
            ),
            skipped("T4", "merge-approved", "it names no url"),
        ]
    );
    assert_eq!(
        (&found.skipped[2].task, found.skipped[2].kind.as_str()),
        (&"T4".to_owned(), "merge-approved")
    );
    assert!(
        found.skipped[2]
            .reason
            .starts_with("its message x303 does not read: "),
        "{:?}",
        found.skipped[2]
    );
    assert_eq!(
        found.skipped[3..5],
        [
            skipped("T4", "merge-approved", "it names no message"),
            skipped("T4", "answered", "it names no ask id"),
        ]
    );
    assert_eq!(
        (&found.skipped[5].task, found.skipped[5].kind.as_str()),
        (&"t6".to_owned(), "merge-approved")
    );
    assert!(
        found.skipped[5]
            .reason
            .starts_with("its task does not read: "),
        "{:?}",
        found.skipped[5]
    );
}

#[test]
fn a_conversation_line_whose_reference_does_not_read_is_skipped_for_a_task_with_a_word_in_force() {
    let conversation = |task: &str, id: &str| {
        line(
            task,
            "conversation",
            json!({"conversation": {"door": "discord", "id": id}}),
        )
    };
    let with_word = vec![
        opened("T4"),
        conversation("T4", "x501"),
        conversation("T4", "502"),
        line(
            "T4",
            "merge-approved",
            json!({"url": URL, "head": "abcdef1", "message": "305"}),
        ),
    ];
    let without_word = vec![opened("T8"), conversation("T8", "x503")];
    let found = in_force(
        &[
            ("T4".to_owned(), with_word),
            ("T8".to_owned(), without_word),
        ],
        &Words::new(),
    );
    assert_eq!(found.words.len(), 1, "{:?}", found.words);
    assert_eq!(
        found.words[0].conversations,
        [DoorRef::discord("502").expect("a Discord id")]
    );
    assert_eq!(found.skipped.len(), 1, "{:?}", found.skipped);
    assert_eq!(
        (&found.skipped[0].task, found.skipped[0].kind.as_str()),
        (&"T4".to_owned(), "conversation")
    );
    assert!(
        found.skipped[0]
            .reason
            .starts_with("its conversation x501 does not read: "),
        "{:?}",
        found.skipped[0]
    );
}

#[test]
fn a_word_the_replay_does_not_hold_is_read_again_as_logged_whatever_its_lines_say() {
    let voided = vec![
        opened("T7"),
        line(
            "T7",
            "merge-approved",
            json!({"url": URL, "head": "abcdef1", "message": "401"}),
        ),
        line(
            "T7",
            "word-voided",
            json!({"word": "merge-approved/T7/401", "reason": "edited"}),
        ),
    ];
    let tasks = [("T7".to_owned(), voided)];
    assert_eq!(listed(&tasks), vec![]);
    let unheld: Vec<(String, WordState)> = in_force(&tasks, &Words::new())
        .words
        .into_iter()
        .map(|word| (word.word.to_string(), word.state))
        .collect();
    assert_eq!(
        unheld,
        [("merge-approved/T7/401".to_owned(), WordState::Logged)]
    );
}

#[test]
fn words_caught_up_fold_the_lines_past_the_snapshot_or_all_lines_when_the_ledger_is_shorter() {
    let logged = vec![
        opened("T3"),
        line(
            "T3",
            "merge-approved",
            json!({"url": URL, "head": "abcdef1", "message": "201"}),
        ),
    ];
    let mut voided = logged.clone();
    voided.push(line(
        "T3",
        "word-voided",
        json!({"word": "merge-approved/T3/201", "reason": "edited"}),
    ));
    let text = |events: &[Value]| -> Text {
        let lines: String = events.iter().map(|event| format!("{event}\n")).collect();
        Text::of(lines.as_bytes())
    };
    let word = held(&[("T3".to_owned(), logged.clone())])[0].word.clone();
    let state = |words: &Words| words.get(&word).map(|held| held.state);
    let before = Arc::new(replayed(&[("T3".to_owned(), logged.clone())]));
    let after = Arc::new(replayed(&[("T3".to_owned(), voided.clone())]));

    let unchanged = Words::caught_up(&before, 2, &text(&logged));
    assert!(Arc::ptr_eq(&unchanged, &before), "nothing new is folded");
    let caught = Words::caught_up(&before, 2, &text(&voided));
    assert_eq!(state(&caught), Some(WordState::Voided));
    assert!(caught.next(&word, WordInput::Void).is_err());
    assert_eq!(state(&before), Some(WordState::Logged));
    assert!(before.next(&word, WordInput::Void).is_ok());
    let shorter = Words::caught_up(&after, 3, &text(&logged));
    assert_eq!(state(&shorter), Some(WordState::Logged));
}
