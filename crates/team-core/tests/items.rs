#![cfg(test)]

use std::path::{Path, PathBuf};

use serde_json::{Value, json};
use team_core::items;
use team_core::items::pictures::{self, Section};
use team_core::replay::{self, Machine, Replay};
use team_model::ids::{ItemId, TaskId, WordId};

const T12_ASK: &str = "request/T12/plan/2026-12-07T10:00:00Z";
const T12_REASK: &str = "request/T12/plan/2026-12-07T10:04:00Z";
const NOTICE: &str = "notice/door-discord";
const OWE: &str = "request/team/a0f3c9";

const LEDGER: &[(&str, &[&str], &[&str])] = &[
    (
        r#"{"ts":"2026-12-07T10:00:00Z","task":"T12","event":"asked","id":"plan","text":"Approve?","message":{"door":"discord","id":"100"}}"#,
        &["request/T12/plan/2026-12-07T10:00:00Z opened"],
        &[],
    ),
    (
        r#"{"ts":"2026-12-07T10:01:00Z","task":"T12","event":"item-surfaced","item":"request/T12/plan/2026-12-07T10:00:00Z","place":"conversation","messages":[{"door":"discord","id":"100"}]}"#,
        &["request/T12/plan/2026-12-07T10:00:00Z surfaced"],
        &[],
    ),
    (
        r#"{"ts":"2026-12-07T10:02:00Z","task":"team","event":"item-opened","item":"notice/door-discord","kind":"notice","owes":"daniel","waits":"team","text":"the door is down"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z surfaced",
            "notice/door-discord opened",
        ],
        &[],
    ),
    (
        r#"{"ts":"2026-12-07T10:02:30Z","task":"team","event":"item-reminded","item":"notice/door-discord","message":{"door":"discord","id":"101"}}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z surfaced",
            "notice/door-discord opened",
        ],
        &[],
    ),
    (
        r#"{"ts":"2026-12-07T10:03:00Z","task":"T12","event":"answered","id":"plan","answer":"yes","message":{"door":"discord","id":"102"}}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
        ],
        &["answered/T12/102 logged"],
    ),
    (
        r#"{"ts":"2026-12-07T10:04:00Z","task":"T12","event":"asked","id":"plan","text":"Approve again?"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &["answered/T12/102 logged"],
    ),
    (
        r#"{"ts":"2026-12-07T10:05:00Z","task":"T12","event":"merge-approved","url":"https://github.com/o/r/pull/1","message":{"door":"discord","id":"103"}}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &["answered/T12/102 logged", "merge-approved/T12/103 logged"],
    ),
    (
        r#"{"ts":"2026-12-07T10:05:30Z","task":"T12","event":"merge-approved","url":"https://github.com/o/r/pull/2","message":"103"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &["answered/T12/102 logged", "merge-approved/T12/103 logged"],
    ),
    (
        r#"{"ts":"2026-12-07T10:06:00Z","task":"T12","event":"plan-approved","by":"coordinator"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &["answered/T12/102 logged", "merge-approved/T12/103 logged"],
    ),
    (
        r#"{"ts":"2026-12-07T10:07:00Z","task":"T12","event":"plan-approved","by":"Daniel","ask":"plan","message":{"door":"discord","id":"104"}}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 logged",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:08:00Z","task":"T12","event":"word-deferred","word":"merge-approved/T12/103","reason":"door-discord is not connected"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 deferred",
            "plan-approved/T12/104 logged",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:09:00Z","task":"T12","event":"word-confirmed","word":"merge-approved/T12/103"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 logged",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:10:00Z","task":"T12","event":"word-voided","word":"plan-approved/T12/104","reason":"edited"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 voided",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:11:00Z","task":"T12","event":"word-confirmed","word":"plan-approved/T12/104"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord opened",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 voided",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:12:00Z","task":"team","event":"item-closed","item":"notice/door-discord","reason":"ended"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord closed",
            "request/T12/plan/2026-12-07T10:04:00Z opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 voided",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:13:00Z","task":"T12","event":"item-expired","item":"request/T12/plan/2026-12-07T10:04:00Z"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord closed",
            "request/T12/plan/2026-12-07T10:04:00Z expired",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 voided",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:14:00Z","task":"team","event":"item-opened","item":"request/team/a0f3c9","kind":"request","owes":"coordinator","waits":"daniel","text":"the retro's date"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord closed",
            "request/T12/plan/2026-12-07T10:04:00Z expired",
            "request/team/a0f3c9 opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 voided",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:15:00Z","task":"T12","event":"resumed","id":"held-1","message":"105"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord closed",
            "request/T12/plan/2026-12-07T10:04:00Z expired",
            "request/team/a0f3c9 opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 voided",
            "resumed/T12/105 logged",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:16:00Z","task":"T12","event":"answered","id":"nothing","answer":"no"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord closed",
            "request/T12/plan/2026-12-07T10:04:00Z expired",
            "request/team/a0f3c9 opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 voided",
            "resumed/T12/105 logged",
        ],
    ),
    (
        r#"{"ts":"2026-12-07T10:17:00Z","task":"team","event":"item-answered-by-nobody"}"#,
        &[
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord closed",
            "request/T12/plan/2026-12-07T10:04:00Z expired",
            "request/team/a0f3c9 opened",
        ],
        &[
            "answered/T12/102 logged",
            "merge-approved/T12/103 logged",
            "plan-approved/T12/104 voided",
            "resumed/T12/105 logged",
        ],
    ),
];

fn items(replay: &Replay) -> Vec<String> {
    replay
        .items
        .all()
        .iter()
        .map(|item| format!("{} {}", item.id, item.state.name()))
        .collect()
}

fn words(replay: &Replay) -> Vec<String> {
    replay
        .words
        .all()
        .iter()
        .map(|word| format!("{} {}", word.id, word.state.name()))
        .collect()
}

fn ledger() -> String {
    LEDGER
        .iter()
        .map(|(line, _, _)| format!("{line}\n"))
        .collect()
}

#[test]
fn the_replay_holds_each_items_and_words_state_after_each_line() {
    let mut replay = Replay::empty();
    for (number, (line, expected_items, expected_words)) in LEDGER.iter().enumerate() {
        replay.fold_line(line.as_bytes()).expect("the line folds");
        assert_eq!(
            items(&replay),
            *expected_items,
            "items after line {}",
            number + 1
        );
        assert_eq!(
            words(&replay),
            *expected_words,
            "words after line {}",
            number + 1
        );
    }
    let whole = replay::replay(ledger().as_bytes()).expect("the whole ledger replays");
    assert_eq!(items(&whole), items(&replay));
    assert_eq!(words(&whole), words(&replay));
}

#[test]
fn each_item_and_word_keeps_its_task_and_the_lines_that_opened_and_last_changed_it() {
    let replay = replay::replay(ledger().as_bytes()).expect("the replay");
    let item = |id: &str| {
        let item = replay
            .items
            .get(&ItemId::new(id).expect("an item id"))
            .expect("the item is held");
        (item.task.to_string(), item.opened, item.changed)
    };
    assert_eq!(item(T12_ASK), ("T12".to_owned(), 1, 5));
    assert_eq!(item(NOTICE), ("team".to_owned(), 3, 15));
    assert_eq!(item(T12_REASK), ("T12".to_owned(), 6, 16));
    assert_eq!(item(OWE), ("team".to_owned(), 17, 17));
    let word = |id: &str| {
        let word = replay
            .words
            .get(&WordId::new(id).expect("a word id"))
            .expect("the word is held");
        (word.task.to_string(), word.logged, word.changed)
    };
    assert_eq!(word("answered/T12/102"), ("T12".to_owned(), 5, 5));
    assert_eq!(word("merge-approved/T12/103"), ("T12".to_owned(), 7, 12));
    let first: String = LEDGER
        .iter()
        .take(8)
        .map(|(line, _, _)| format!("{line}\n"))
        .collect();
    let before = replay::replay(first.as_bytes()).expect("the first eight lines");
    let held = before
        .words
        .get(&WordId::new("merge-approved/T12/103").expect("a word id"))
        .expect("the word is held");
    assert_eq!((held.logged, held.changed), (7, 7));
    assert_eq!(word("plan-approved/T12/104"), ("T12".to_owned(), 10, 13));
    assert_eq!(word("resumed/T12/105"), ("T12".to_owned(), 18, 18));
    assert!(
        replay
            .items
            .get(&ItemId::new("notice/ci").expect("an item id"))
            .is_none()
    );
}

#[test]
fn a_line_either_machine_refuses_is_reported_naming_the_machine_and_its_words() {
    let replay = replay::replay(ledger().as_bytes()).expect("the replay");
    let refused: Vec<(u64, Machine, Vec<String>)> = replay
        .report
        .bad
        .iter()
        .filter(|bad| matches!(bad.machine, Machine::Item | Machine::Word))
        .map(|bad| (bad.line, bad.machine, bad.problems.clone()))
        .collect();
    assert_eq!(
        refused,
        [
            (
                4,
                Machine::Item,
                vec![
                    "item notice/door-discord was never surfaced, so it cannot be reminded"
                        .to_owned()
                ]
            ),
            (
                14,
                Machine::Word,
                vec!["word plan-approved/T12/104 is void".to_owned()]
            ),
        ]
    );
}

#[test]
fn an_append_after_the_start_steps_the_held_item_as_a_replay_from_the_start_does() {
    let lines: Vec<&str> = LEDGER.iter().map(|(line, _, _)| *line).collect();
    let (first, rest) = lines.split_at(9);
    let mut replay =
        replay::replay(format!("{}\n", first.join("\n")).as_bytes()).expect("the first part");
    for line in rest {
        replay
            .fold_line(line.as_bytes())
            .expect("a later line folds");
    }
    let whole = replay::replay(ledger().as_bytes()).expect("the whole ledger");
    assert_eq!(items(&replay), items(&whole));
    assert_eq!(words(&replay), words(&whole));
}

#[test]
fn an_ask_refused_as_open_already_leaves_the_answer_with_the_item_that_stands() {
    let lines = [
        r#"{"ts":"2026-12-07T10:00:00Z","task":"T12","event":"asked","id":"plan","text":"Approve?"}"#,
        r#"{"ts":"2026-12-07T10:04:00Z","task":"T12","event":"asked","id":"plan","text":"Approve again?"}"#,
        r#"{"ts":"2026-12-07T10:00:00Z","task":"T12","event":"asked","id":"plan","text":"Approve?"}"#,
        r#"{"ts":"2026-12-07T10:05:00Z","task":"T12","event":"answered","id":"plan","answer":"yes"}"#,
    ];
    let replay = replay::replay(format!("{}\n", lines.join("\n")).as_bytes()).expect("the replay");
    assert_eq!(
        items(&replay),
        [
            "request/T12/plan/2026-12-07T10:00:00Z opened",
            "request/T12/plan/2026-12-07T10:04:00Z answered",
        ]
    );
    let held = replay
        .items
        .get(&ItemId::new(T12_REASK).expect("an item id"))
        .expect("the item is held");
    assert_eq!((held.opened, held.changed), (2, 4));
    let refused: Vec<(u64, Machine)> = replay
        .report
        .bad
        .iter()
        .filter(|bad| bad.machine == Machine::Item)
        .map(|bad| (bad.line, bad.machine))
        .collect();
    assert_eq!(refused, [(3, Machine::Item)]);
}

#[test]
fn numbered_parts_read_a_reply_as_daniel_types_it() {
    let table: &[(&str, u32, &[&str])] = &[
        ("3 yes, 5 no", 3, &["yes"]),
        ("3 yes\n5 no", 3, &["yes"]),
        ("3 yes\r\n5 no", 3, &["yes"]),
        ("#3 yes", 3, &["yes"]),
        ("3. yes", 3, &["yes"]),
        ("3) yes", 3, &["yes"]),
        ("3: yes", 3, &["yes"]),
        ("3 - yes", 3, &["yes"]),
        ("- 3 yes", 3, &["yes"]),
        ("* 3 yes", 3, &["yes"]),
        ("3 yes, run it, 5 no", 3, &["yes, run it"]),
        ("3 and 5 yes", 3, &["yes"]),
        ("3 and 5 yes", 5, &["yes"]),
        ("3 AND 5 yes", 5, &["yes"]),
        ("3, 5: yes", 3, &["yes"]),
        ("5 no; 3 & 4 yes", 3, &["yes"]),
        ("3 yes\n3 and run it twice", 3, &["yes", "and run it twice"]),
        ("approve 3 and 5", 5, &[""]),
        ("approve 3 and 5", 3, &[]),
        ("yes, 3 more questions first", 3, &["more questions first"]),
        ("ok, 3 minutes", 3, &["minutes"]),
        ("3, yes", 3, &[]),
        ("yes", 3, &[]),
        ("T7 yes", 3, &[]),
        ("yes to 3", 3, &[]),
        ("1-2 yes", 1, &[]),
        ("2026 was busy", 2, &[]),
        ("3yes", 3, &[]),
        ("band 5 yes", 5, &[]),
        ("0 yes", 0, &[]),
        ("3 :yes", 3, &[":yes"]),
    ];
    for (reply, n, want) in table {
        let mine: Vec<String> = items::numbered_parts(reply)
            .into_iter()
            .filter(|part| part.n == *n)
            .map(|part| part.text)
            .collect();
        assert_eq!(mine, *want, "{reply:?} for {n}");
    }
    let named: Vec<u32> = items::numbered_parts("5 yes, 4 no, 5 again")
        .into_iter()
        .map(|part| part.n)
        .collect();
    assert_eq!(named, [5, 4, 5]);
}

#[test]
fn and_text_joins_the_last_two_with_and_and_the_rest_with_commas() {
    let text = |words: &[&str]| {
        items::and_text(
            &words
                .iter()
                .map(|word| (*word).to_owned())
                .collect::<Vec<_>>(),
        )
    };
    assert_eq!(text(&[]), "");
    assert_eq!(text(&["1"]), "1");
    assert_eq!(text(&["1", "2"]), "1 and 2");
    assert_eq!(text(&["1", "2", "4"]), "1, 2 and 4");
}

#[test]
fn a_question_is_its_files_text_trimmed_and_its_ping_line_is_its_first_or_the_ops_line() {
    assert_eq!(
        items::question_text("\n\n  Which port?  \nThe second line.\n\n"),
        "Which port?  \nThe second line."
    );
    assert_eq!(items::question_text(" \n\t\n"), "");
    assert_eq!(
        items::first_line("Which port?  \nThe second line."),
        "Which port?"
    );
    let task = TaskId::new("T7").expect("a task");
    assert_eq!(
        items::ops_line("Row 4 é holds\nmore", &task),
        "An ops question of 18 characters, in T7's thread."
    );
    assert_eq!(
        items::with_script("Run it?", Path::new("/w/run.sh"), "ab12"),
        "Run it?\n\nScript: /w/run.sh\nsha256: ab12\nIt runs only on a reply in Discord that plainly approves it, such as \"yes\", \"approved\" or \"do it as recommended\", or, by its number on the waiting list, \"<number> yes\"."
    );
}

#[test]
fn the_ping_names_its_task_and_thread_and_cuts_the_line_at_200_characters() {
    let task = TaskId::new("T7").expect("a task");
    assert_eq!(
        items::ping(&task, "500", "Which port?"),
        "T7 has a question for you in <#500>: Which port?"
    );
    let long = "é".repeat(201);
    let cut = items::ping(&task, "500", &long);
    assert!(cut.ends_with(&format!("{}...", "é".repeat(197))), "{cut}");
    let exact = "a".repeat(200);
    assert!(items::ping(&task, "500", &exact).ends_with(&format!(": {exact}")));
}

#[test]
fn a_recorded_path_under_a_home_is_read_under_this_machines_home() {
    assert_eq!(
        items::local_path("/home/dan/w/1", "/Users/d/"),
        "/Users/d/w/1"
    );
    assert_eq!(items::local_path("/Users/dan", "/home/d"), "/home/d");
    assert_eq!(items::local_path("/srv/w", "/home/d"), "/srv/w");
}

#[test]
fn the_open_worktrees_follow_adds_moves_and_returns() {
    let events: Vec<Value> = [
        json!({"task": "T7", "event": "opened", "project": "p", "branch": "b", "worktree": "/home/x/p/1"}),
        json!({"task": "T7", "event": "worktree-added", "project": "q", "branch": "b", "worktree": "/home/x/q/1"}),
        json!({"task": "T7", "event": "worktree-added", "project": "p", "branch": "b2", "worktree": "/home/x/p/2", "ticket": "03"}),
        json!({"task": "T7", "event": "worktree-moved", "project": "q", "worktree": "/home/x/q/9", "from": "/home/x/q/1"}),
        json!({"task": "T7", "event": "worktree-returned", "project": "p", "worktree": "/home/x/p/2", "ticket": "03"}),
    ]
    .into();
    assert_eq!(
        items::open_worktrees(&events, "/home/d"),
        ["/home/d/p/1", "/home/d/q/9"]
    );
}

#[test]
fn the_open_worktrees_by_project_pair_each_worktree_with_its_project_in_order() {
    let events: Vec<Value> = [
        json!({"task": "T7", "event": "opened", "project": "p", "branch": "b", "worktree": "/home/x/p/1"}),
        json!({"task": "T7", "event": "worktree-added", "project": "q", "branch": "b", "worktree": "/home/x/q/1"}),
    ]
    .into();
    assert_eq!(
        items::open_worktrees_by_project(&events, "/home/d"),
        [
            ("p".to_owned(), "/home/d/p/1".to_owned()),
            ("q".to_owned(), "/home/d/q/1".to_owned())
        ]
    );
}

#[test]
fn an_asks_record_reads_its_ids_its_answers_and_its_old_untyped_waits() {
    let events: Vec<Value> = [
        json!({"ts": "2026-12-07T10:00:00Z", "task": "T7", "event": "opened", "path": "standard"}),
        json!({"ts": "2026-12-07T10:00:01Z", "task": "T7", "event": "waiting", "reason": "ask port"}),
        json!({"ts": "2026-12-07T10:00:02Z", "task": "T7", "event": "asked", "id": "port", "text": "Which?"}),
        json!({"ts": "2026-12-07T10:00:03Z", "task": "T7", "event": "asked", "id": "login", "text": "Who?", "message": {"door": "discord", "id": "9"}}),
        json!({"ts": "2026-12-07T10:00:04Z", "task": "T7", "event": "answered", "id": "port", "answer": "1", "message": {"door": "discord", "id": "11"}}),
    ]
    .into();
    assert_eq!(items::asked_ids(&events), ["login", "port"]);
    assert_eq!(
        items::latest_asked(&events, "login").and_then(|asked| asked.get("message")),
        Some(&json!({"door": "discord", "id": "9"}))
    );
    assert!(items::latest_asked(&events, "plan").is_none());
    assert!(items::answered_from(&events, "port", "11"));
    assert!(!items::answered_from(&events, "port", "12"));
    assert!(!items::answered_from(&events, "login", "11"));
    assert_eq!(items::old_waits(&events, "port"), ["waiting-1"]);
    assert_eq!(items::old_waits(&events, "login"), Vec::<String>::new());
    assert!(!items::is_topic(&events));
    let topic = [json!({"task": "T8", "event": "opened", "path": "topic"})];
    assert!(items::is_topic(&topic));
}

#[test]
fn an_answers_text_is_the_whole_answer_or_with_an_item_that_numbers_parts_else_the_numbers_it_names()
 {
    assert_eq!(
        items::answer_text("3 yes, 5 no", None),
        Ok(vec!["3 yes, 5 no".to_owned()])
    );
    assert_eq!(
        items::answer_text("3 yes, 5 no\n3 and run it", Some(3)),
        Ok(vec!["yes".to_owned(), "and run it".to_owned()])
    );
    assert_eq!(
        items::answer_text("5 yes, 4 no, 5 again", Some(3)),
        Err(vec![4, 5])
    );
    assert_eq!(items::answer_text("yes", Some(3)), Err(vec![]));
}

#[test]
fn an_act_is_found_by_its_key_and_is_void_once_its_word_is_voided_after_it() {
    let answered = json!({"task": "T7", "event": "answered", "id": "port", "answer": "1", "message": {"door": "discord", "id": "11"}, "act_key": "answered/T7/11/port"});
    let voided = json!({"task": "T7", "event": "word-voided", "word": "answered/T7/11"});
    let other = json!({"task": "T7", "event": "word-voided", "word": "answered/T7/12"});
    let events: Vec<Value> = [voided.clone(), answered.clone(), other].into();
    assert_eq!(
        items::act(&events, "answered/T7/11/port", "answered/T7/11"),
        Some(items::Act::Logged {
            event: &events[1],
            after: &events[2..]
        })
    );
    assert_eq!(
        items::act(&events, "answered/T7/11/login", "answered/T7/11"),
        None
    );
    let events: Vec<Value> = [answered, voided].into();
    assert_eq!(
        items::act(&events, "answered/T7/11/port", "answered/T7/11"),
        Some(items::Act::Voided)
    );
}

#[test]
fn an_answer_by_number_is_matched_on_its_key_its_message_and_its_item() {
    let line = json!({"task": "T7", "event": "answered", "id": "port", "answer": "3 yes", "message": {"door": "discord", "id": "11"}, "item": 3, "act_key": "answered/T7/11/port"});
    assert!(items::answered_by_number(&line, "11", 3));
    assert!(!items::answered_by_number(&line, "11", 5));
    assert!(!items::answered_by_number(&line, "12", 3));
    let mut keyless = line.clone();
    keyless
        .as_object_mut()
        .expect("an object")
        .remove("act_key");
    assert!(!items::answered_by_number(&keyless, "11", 3));
    let mut asked = line;
    asked["event"] = json!("asked");
    assert!(!items::answered_by_number(&asked, "11", 3));
}

#[test]
fn a_task_holds_an_answer_to_an_ask_until_the_word_it_came_by_is_voided() {
    let task = team_model::ids::TaskId::new("T7").expect("a task");
    let answered =
        json!({"event": "answered", "task": "T7", "id": "memory", "answer": "ok", "message": "11"});
    let elsewhere =
        json!({"event": "answered", "task": "T7", "id": "plan", "answer": "ok", "message": "12"});
    let asked = json!({"event": "asked", "task": "T7", "id": "memory", "question": "?"});
    let voided = json!({"event": "word-voided", "task": "T7", "word": "answered/T7/11"});
    let again = json!({"event": "answered", "task": "T7", "id": "memory", "answer": "ok", "message": {"id": 13}});
    let holds = |events: &[&serde_json::Value]| {
        let events: Vec<serde_json::Value> = events.iter().map(|event| (*event).clone()).collect();
        items::holds_answer(&events, &task, "memory")
    };
    assert!(!holds(&[&asked, &elsewhere]));
    assert!(holds(&[&asked, &answered]));
    assert!(!holds(&[&asked, &answered, &voided]));
    assert!(holds(&[&asked, &answered, &voided, &again]));
}

fn at_root(named: &str) -> Option<PathBuf> {
    named.starts_with('/').then(|| PathBuf::from(named))
}

fn section(text: &str, pictures: &[&str]) -> Section {
    Section {
        text: text.to_owned(),
        pictures: pictures.iter().map(PathBuf::from).collect(),
    }
}

#[test]
fn a_text_with_no_pictures_line_is_left_whole() {
    let text = "Which name?\n\n**Q1** - **Name**: which one?\nThe Pictures: of last week are gone.";
    assert_eq!(pictures::read(text, 10, at_root), Ok(None));
}

#[test]
fn each_question_takes_its_own_pictures_and_their_lines_name_the_looks() {
    let text = "Two shapes.\n\n**Q1** - **Shape**: which one?\n  - **Pictures:** /a/1A-phone.png, /a/1A-desk.png,/a/1B-phone.png, /a/1B-phone.png\n\n**Q2** - **Name**: which name?\n\n**Q3** - **Colour**: which one?\n- Pictures: /a/red.png\n";
    let pictured = pictures::read(text, 10, at_root)
        .expect("no fault")
        .expect("pictured");
    assert_eq!(
        pictured.text,
        "Two shapes.\n\n**Q1** - **Shape**: which one?\nPictures: 1A, 1B\n\n**Q2** - **Name**: which name?\n\n**Q3** - **Colour**: which one?\nPictures: red.png\n"
    );
    assert_eq!(pictured.first, section("Two shapes.", &[]));
    assert_eq!(
        pictured.followed_by,
        [
            section(
                "**Q1** - **Shape**: which one?\nPictures: 1A, 1B",
                &["/a/1A-phone.png", "/a/1A-desk.png", "/a/1B-phone.png"]
            ),
            section("**Q2** - **Name**: which name?", &[]),
            section(
                "**Q3** - **Colour**: which one?\nPictures: red.png",
                &["/a/red.png"]
            ),
        ]
    );
}

#[test]
fn a_round_with_no_text_before_its_first_question_starts_with_that_question() {
    let text = "**Q1** - **Shape**: which one?\nPictures: /a/A-phone.png";
    let pictured = pictures::read(text, 10, at_root)
        .expect("no fault")
        .expect("pictured");
    assert_eq!(
        pictured.first,
        section(
            "**Q1** - **Shape**: which one?\nPictures: A",
            &["/a/A-phone.png"]
        )
    );
    assert_eq!(pictured.followed_by, []);
}

#[test]
fn a_text_with_pictures_and_no_question_is_one_section() {
    let text = "Which shape?\nPictures: /a/A-phone.png\nSay the letter.";
    let pictured = pictures::read(text, 10, at_root)
        .expect("no fault")
        .expect("pictured");
    assert_eq!(
        pictured.first,
        section(
            "Which shape?\nPictures: A\nSay the letter.",
            &["/a/A-phone.png"]
        )
    );
    assert_eq!(pictured.followed_by, []);
}

#[test]
fn a_line_inside_a_code_fence_starts_no_question_and_names_no_picture() {
    let asked = "**Q1** - **Form**: does this form read well?\n```\n**Q2**\nPictures: gone.png\n```\n  ~~~\n**Q3**\n  ~~~";
    let text = format!("{asked}\nPictures: /a/A-phone.png");
    let pictured = pictures::read(&text, 10, at_root)
        .expect("no fault")
        .expect("pictured");
    assert_eq!(
        pictured.first,
        section(&format!("{asked}\nPictures: A"), &["/a/A-phone.png"])
    );
    assert_eq!(pictured.followed_by, []);
    assert_eq!(
        pictures::read("```\nPictures: /a/A-phone.png\n```", 10, at_root),
        Ok(None)
    );
}

fn faults_of(text: &str) -> Vec<String> {
    let faults = pictures::read(text, 10, at_root).expect_err("faults");
    faults.iter().map(ToString::to_string).collect()
}

#[test]
fn a_one_line_fence_and_the_other_fences_mark_hide_no_picture() {
    for before in ["```team x```", "```\n~~~\n```", "~~~\n```\n~~~"] {
        let text = format!("**Q1** - Run it?\n{before}\nPictures: /a/A-phone.png");
        let pictured = pictures::read(&text, 10, at_root)
            .expect("no fault")
            .expect("pictured");
        assert_eq!(
            pictured.first,
            section(
                &format!("**Q1** - Run it?\n{before}\nPictures: A"),
                &["/a/A-phone.png"]
            )
        );
        assert_eq!(pictured.followed_by, []);
    }
}

#[test]
fn a_fence_closes_only_on_a_bare_run_of_its_own_mark_at_least_as_long_as_its_opener() {
    for before in [
        "```\n```bash\n**Q2** - quoted\n```",
        "````\n```\n**Q2** - quoted\n```\n````",
        "```bash\n**Q2** - quoted\n  ````  ",
    ] {
        let text = format!("**Q1** - Run it?\n{before}\nPictures: /a/A-phone.png");
        let pictured = pictures::read(&text, 10, at_root)
            .expect("no fault")
            .expect("pictured");
        assert_eq!(
            pictured.first,
            section(
                &format!("**Q1** - Run it?\n{before}\nPictures: A"),
                &["/a/A-phone.png"]
            )
        );
        assert_eq!(pictured.followed_by, []);
    }
}

#[test]
fn a_pictures_line_after_a_fence_that_never_closes_is_refused() {
    for before in ["```", "```\n```bash\n**Q2** - quoted\n```\n```"] {
        assert_eq!(
            faults_of(&format!(
                "**Q1** - Run it?\n{before}\nPictures: /a/A-phone.png"
            )),
            [
                "the line \"Pictures: /a/A-phone.png\" stands after a code fence that never closes, so close the fence"
            ]
        );
    }
}

fn second_line(place: &str, line: &str) -> String {
    format!(
        "{place} has a second Pictures: line, \"{line}\": a question starts with a line **Q<n>**, and one question names all its pictures on one line"
    )
}

#[test]
fn a_heading_that_starts_no_question_cannot_put_a_picture_on_another_questions_message() {
    let headings = [
        ("**1** - Shape?", "**2** - Colour?"),
        ("**Q1. Shape?**", "**Q2. Colour?**"),
        ("**Q1 - Shape?**", "**Q2 - Colour?**"),
        ("**1. Shape?**", "**2. Colour?**"),
        ("**1.** Shape?", "**2.** Colour?"),
        ("### Q1. Shape?", "### Q2. Colour?"),
    ];
    let read: Vec<(&str, Result<(), Vec<String>>)> = headings
        .iter()
        .map(|(first, second)| {
            let text =
                format!("{first}\nPictures: /a/A-phone.png\n\n{second}\nPictures: /a/A-desk.png");
            let faults = pictures::read(&text, 10, at_root)
                .map(|_| ())
                .map_err(|faults| faults.iter().map(ToString::to_string).collect());
            (*first, faults)
        })
        .collect();
    let refused: Vec<(&str, Result<(), Vec<String>>)> = headings
        .iter()
        .map(|(first, _)| {
            (
                *first,
                Err(vec![second_line("the round", "Pictures: /a/A-desk.png")]),
            )
        })
        .collect();
    assert_eq!(read, refused);
}

#[test]
fn a_part_takes_one_pictures_line_and_a_heading_alone_is_not_refused() {
    assert_eq!(
        faults_of("**Q1** - Shape?\nPictures: /a/A-phone.png\n  - **Pictures:** /a/B-phone.png  "),
        [second_line("Q1", "- **Pictures:** /a/B-phone.png")]
    );
    let text = "**1** - Shape?\n\n**Q2** - Colour?\nPictures: /a/A-desk.png\n\n**3** - Name?";
    let pictured = pictures::read(text, 10, at_root)
        .expect("no fault")
        .expect("pictured");
    assert_eq!(
        pictured.followed_by,
        [section(
            "**Q2** - Colour?\nPictures: A\n\n**3** - Name?",
            &["/a/A-desk.png"]
        )]
    );
}

#[test]
fn every_fault_of_the_pictures_is_given_together() {
    let text = "Pictures: gone.png\n\n**Q1**\nPictures: /a/A-1.png, /a/B-1.png, /a/C-1.png\n\n**Q2**\nPictures:\n\n**Q3**\nPictures: /b/A-2.png, /b/A-3.png";
    let faults = pictures::read(text, 2, at_root).expect_err("faults");
    assert_eq!(
        faults.iter().map(ToString::to_string).collect::<Vec<_>>(),
        [
            "the round names gone.png, which is no file at an absolute or ~/ path",
            "Q2 names an empty path, which is no file at an absolute or ~/ path",
            "Q1 names 3 pictures, and one question takes 2",
            "A is named under both Q1 and Q3, and a name means one look in the whole ask",
        ]
    );
}

#[test]
fn two_pictures_of_different_things_under_one_name_in_two_questions_are_refused() {
    let text = "**Q1** - **List**: better now?\nPictures: /a/before-list.png\n\n**Q2** - **Head**: better now?\nPictures: /a/before-head.png";
    let faults = pictures::read(text, 10, at_root).expect_err("faults");
    assert_eq!(
        faults.iter().map(ToString::to_string).collect::<Vec<_>>(),
        ["before is named under both Q1 and Q2, and a name means one look in the whole ask"]
    );
}
