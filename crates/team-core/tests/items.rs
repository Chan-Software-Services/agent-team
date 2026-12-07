#![cfg(test)]

use team_core::replay::{self, Machine, Replay};
use team_model::ids::{ItemId, WordId};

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
        r#"{"ts":"2026-12-07T10:05:30Z","task":"T12","event":"merge-approved","url":"https://github.com/o/r/pull/1","message":"103"}"#,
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
                8,
                Machine::Word,
                vec!["word merge-approved/T12/103 was logged already".to_owned()]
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
