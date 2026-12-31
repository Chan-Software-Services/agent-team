#![cfg(test)]

use serde_json::{Value, json};
use team_core::numbers::{self, LookNumbers, Numbers};
use team_core::replay::Replay;
use team_model::ids::{TaskId, Ts};

const SINCE: &str = "2026-12-01T00:00:00Z";
const UNTIL: &str = "2026-12-10T00:00:00Z";
const BEFORE: &str = "2026-11-25T00:00:00Z";
const DAY2: &str = "2026-12-02T00:00:00Z";
const DAY3: &str = "2026-12-03T00:00:00Z";

struct Ledger {
    replay: Replay,
}

impl Ledger {
    fn new() -> Ledger {
        Ledger {
            replay: Replay::empty(),
        }
    }

    fn event(&mut self, task: &str, event: &str, ts: &str, fields: &Value) {
        let mut line = json!({"ts": ts, "task": task, "event": event});
        let object = line.as_object_mut().expect("an object");
        object.extend(fields.as_object().expect("the fields").clone());
        self.replay
            .fold_line(line.to_string().as_bytes())
            .expect("the line folds");
    }

    fn task(&mut self, task: &str, title: &str, ts: &str) {
        self.event(
            task,
            "opened",
            ts,
            &json!({
                "project": "proj", "path": "/w", "type": "feat", "title": title,
                "branch": format!("feat/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
                "worktree": format!("/w/{task}"),
            }),
        );
    }

    fn proposal(&mut self, id: &str, ts: &str) {
        self.event(
            "team",
            "proposal-proposed",
            ts,
            &json!({
                "proposal": id, "kind": "work", "project": "proj", "summary": "s",
                "priority": 3, "size": "S", "body": "0".repeat(64),
            }),
        );
        self.event(
            "team",
            "proposal-approved",
            ts,
            &json!({"proposal": id, "by": "daniel"}),
        );
    }

    fn opens(&mut self, task: &str, proposal: &str, ts: &str) {
        self.event(task, "proposal-opened", ts, &json!({"proposal": proposal}));
    }

    fn note(&mut self, source: &str, number: u32, proposal: &str, ts: &str) -> String {
        let finding = format!("{source}/{ts}/{number}");
        self.event(
            source,
            "finding-recorded",
            ts,
            &json!({"finding": finding, "proposal": proposal, "note": "change", "design": false}),
        );
        finding
    }

    fn kept(&mut self, finding: &str, proposal: &str, ts: &str) {
        self.event(
            "team",
            "finding-triaged",
            ts,
            &json!({"finding": finding, "fate": "patch", "proposal": proposal}),
        );
    }

    fn holds(&mut self, proposal: &str, source: &str, count: u32, ts: &str) {
        self.proposal(proposal, ts);
        for number in 1..=count {
            let finding = self.note(source, number, proposal, ts);
            self.kept(&finding, proposal, ts);
        }
    }

    fn numbers(&self) -> Numbers {
        numbers::numbers(
            &self.replay,
            "proj",
            &Ts::new(SINCE).expect("a time"),
            &Ts::new(UNTIL).expect("a time"),
        )
    }
}

#[test]
fn a_task_counts_by_the_notes_its_proposals_hold_never_by_its_title() {
    let mut ledger = Ledger::new();
    ledger.task("T1", "the source", BEFORE);
    ledger.task("T2", "review notes", DAY2);
    ledger.proposal("plain", DAY2);
    ledger.opens("T2", "plain", DAY2);
    ledger.task("T3", "tidy the queue", DAY2);
    ledger.holds("held", "T1", 3, DAY2);
    ledger.opens("T3", "held", DAY3);

    let numbers = ledger.numbers();

    assert_eq!(numbers.opened, 2);
    assert_eq!(numbers.fixing, 1);
    assert_eq!(numbers.taken, 3);
}

fn chain_of_three(ledger: &mut Ledger) {
    ledger.task("T1", "the source", DAY2);
    ledger.task("T2", "the first fix", DAY2);
    ledger.holds("first", "T1", 1, DAY2);
    ledger.opens("T2", "first", DAY2);
    ledger.task("T3", "the second fix", DAY3);
    ledger.holds("second", "T2", 1, DAY3);
    ledger.opens("T3", "second", DAY3);
}

fn deepest(numbers: &Numbers) -> (usize, Option<&str>) {
    (
        numbers.deepest,
        numbers.deepest_task.as_ref().map(TaskId::as_str),
    )
}

#[test]
fn a_chain_is_counted_in_tasks() {
    let mut ledger = Ledger::new();
    chain_of_three(&mut ledger);

    let numbers = ledger.numbers();

    assert_eq!(deepest(&numbers), (3, Some("T3")));
    assert_eq!(numbers.after_another, 1);
}

#[test]
fn a_task_that_fixes_the_notes_of_two_tasks_takes_the_deeper_one() {
    let mut ledger = Ledger::new();
    chain_of_three(&mut ledger);
    ledger.task("T4", "a fresh source", DAY3);
    ledger.task("T5", "fixes both", "2026-12-04T00:00:00Z");
    ledger.holds("shallow", "T4", 1, DAY3);
    ledger.holds("deep", "T3", 1, DAY3);
    ledger.opens("T5", "shallow", "2026-12-04T00:00:00Z");
    ledger.opens("T5", "deep", "2026-12-04T00:00:00Z");

    assert_eq!(deepest(&ledger.numbers()), (4, Some("T5")));
}

#[test]
fn a_task_that_takes_a_note_of_a_task_opened_after_it_counts_that_task_s_chain() {
    let mut ledger = Ledger::new();
    ledger.task("T1", "the source", DAY2);
    ledger.task("T2", "takes its notes late", DAY2);
    ledger.task("T3", "the first fix", DAY3);
    ledger.holds("first", "T1", 1, DAY3);
    ledger.opens("T3", "first", DAY3);
    ledger.holds("second", "T3", 1, DAY3);
    ledger.opens("T2", "second", DAY3);

    assert_eq!(deepest(&ledger.numbers()), (3, Some("T2")));
}

#[test]
fn tasks_that_fix_each_other_s_notes_count_once_each_in_a_chain() {
    let mut ledger = Ledger::new();
    ledger.task("T1", "the one", DAY2);
    ledger.task("T2", "the other", DAY3);
    ledger.holds("first", "T1", 1, DAY3);
    ledger.holds("second", "T2", 1, DAY3);
    ledger.opens("T2", "first", DAY3);
    ledger.opens("T1", "second", DAY3);

    assert_eq!(deepest(&ledger.numbers()), (2, Some("T1")));
}

#[test]
fn a_chain_begun_before_the_window_counts_whole_when_its_last_task_is_in_it() {
    let mut ledger = Ledger::new();
    ledger.task("T1", "the source", BEFORE);
    ledger.task("T2", "the first fix", BEFORE);
    ledger.holds("first", "T1", 1, BEFORE);
    ledger.opens("T2", "first", BEFORE);
    ledger.task("T3", "the second fix", DAY2);
    ledger.holds("second", "T2", 1, BEFORE);
    ledger.opens("T3", "second", DAY2);

    let numbers = ledger.numbers();

    assert_eq!((numbers.opened, numbers.fixing), (1, 1));
    assert_eq!(deepest(&numbers), (3, Some("T3")));
}

#[test]
fn a_window_with_no_fixing_task_has_no_chain_and_one_with_no_task_no_share() {
    let mut ledger = Ledger::new();

    let empty = ledger.numbers();

    assert_eq!(empty.fixing_percent, None);
    assert_eq!(empty.fixing_per_hundred_notes, None);
    assert_eq!(empty.taken_left_percent, None);
    assert_eq!(deepest(&empty), (0, None));

    ledger.task("T1", "plain", DAY2);
    ledger.proposal("plain", DAY2);
    ledger.opens("T1", "plain", DAY2);

    let plain = ledger.numbers();

    assert_eq!((plain.opened, plain.fixing), (1, 0));
    assert_eq!(plain.fixing_percent, Some(0));
    assert_eq!(deepest(&plain), (0, None));
}

#[test]
fn the_taken_notes_another_such_task_left_are_counted_by_their_source() {
    let mut ledger = Ledger::new();
    ledger.task("T1", "the source", BEFORE);
    ledger.task("T2", "a fix before the window", BEFORE);
    ledger.holds("earlier", "T1", 1, BEFORE);
    ledger.opens("T2", "earlier", BEFORE);
    ledger.task("T3", "takes five", DAY2);
    ledger.holds("plain", "T1", 4, DAY2);
    ledger.holds("chained", "T2", 1, DAY2);
    ledger.opens("T3", "plain", DAY2);
    ledger.opens("T3", "chained", DAY2);

    let numbers = ledger.numbers();

    assert_eq!(numbers.taken, 5);
    assert_eq!(numbers.taken_left, 1);
    assert_eq!(numbers.taken_left_percent, Some(20));
    assert_eq!(numbers.after_another, 1);
}

#[test]
fn a_task_takes_the_notes_of_a_proposal_its_own_takes_over() {
    let mut ledger = Ledger::new();
    ledger.task("T1", "the source", BEFORE);
    ledger.holds("taken", "T1", 2, BEFORE);
    ledger.task("T2", "takes it over", DAY2);
    ledger.event(
        "team",
        "proposal-proposed",
        DAY2,
        &json!({
            "proposal": "taker", "kind": "work", "project": "proj", "summary": "s",
            "priority": 3, "size": "S", "body": "0".repeat(64), "takes": ["taken"],
        }),
    );
    ledger.event(
        "team",
        "proposal-approved",
        DAY2,
        &json!({"proposal": "taker", "by": "daniel"}),
    );
    ledger.opens("T2", "taker", DAY2);

    let numbers = ledger.numbers();

    assert_eq!((numbers.fixing, numbers.taken), (1, 2));
}

#[test]
fn the_notes_line_counts_what_the_window_recorded_dropped_and_expired() {
    let mut ledger = Ledger::new();
    ledger.task("T1", "the source", BEFORE);
    ledger.proposal("notes", BEFORE);
    let early = ledger.note("T1", 1, "notes", BEFORE);
    let dropped = ledger.note("T1", 2, "notes", DAY2);
    let expired = ledger.note("T1", 3, "notes", DAY2);
    ledger.event(
        "T1",
        "finding-recorded",
        DAY2,
        &json!({
            "finding": format!("T1/{DAY2}/4"), "proposal": "notes", "note": "change",
            "design": false, "user": true,
        }),
    );
    ledger.event(
        "team",
        "finding-triaged",
        DAY3,
        &json!({"finding": early, "fate": "drop"}),
    );
    ledger.event(
        "team",
        "finding-triaged",
        DAY3,
        &json!({"finding": dropped, "fate": "drop"}),
    );
    ledger.event(
        "team",
        "finding-expired",
        DAY3,
        &json!({"finding": expired}),
    );

    let numbers = ledger.numbers();

    assert_eq!(
        (
            numbers.recorded,
            numbers.user,
            numbers.dropped,
            numbers.expired
        ),
        (3, 1, 2, 1)
    );
}

#[test]
fn the_fixing_tasks_own_reviews_merges_and_the_notes_they_left_are_counted() {
    let mut ledger = Ledger::new();
    chain_of_three(&mut ledger);
    for ts in [DAY2, DAY3] {
        ledger.event(
            "T2",
            "review",
            ts,
            &json!({"verdict": "pass", "head": "a".repeat(40)}),
        );
    }
    ledger.event(
        "T2",
        "merged",
        DAY3,
        &json!({"project": "proj", "url": "https://github.com/o/proj/pull/1"}),
    );
    ledger.proposal("left", DAY3);
    ledger.note("T3", 1, "left", DAY3);

    let numbers = ledger.numbers();

    assert_eq!(numbers.fixing, 2);
    assert_eq!((numbers.merged, numbers.reviews), (1, 2));
    assert_eq!(numbers.own_left, 2);
    assert_eq!(numbers.recorded, 3);
    assert_eq!(numbers.fixing_per_hundred_notes, Some(67));
}

#[test]
fn another_projects_tasks_and_notes_are_not_counted() {
    let mut ledger = Ledger::new();
    chain_of_three(&mut ledger);
    let ts = Ts::new(SINCE).expect("a time");
    let until = Ts::new(UNTIL).expect("a time");

    let other = numbers::numbers(&ledger.replay, "other", &ts, &until);

    assert_eq!((other.opened, other.fixing, other.recorded), (0, 0, 0));
}

const AFTER_UNTIL: &str = "2026-12-10T00:00:01Z";

fn late(change: fn(&mut Ledger, &str)) {
    let mut ledger = Ledger::new();
    chain_of_three(&mut ledger);
    ledger.task("T4", "not yet fixing", DAY3);
    ledger.proposal("pending", DAY3);
    ledger.note("T3", 1, "pending", DAY3);
    ledger.proposal("untaken", DAY3);
    let settled = ledger.note("T3", 2, "untaken", DAY3);
    ledger.kept(&settled, "untaken", DAY3);
    let unchanged = ledger.numbers();

    let mut a_second_later = Ledger {
        replay: ledger.replay.clone(),
    };
    change(&mut a_second_later, AFTER_UNTIL);
    change(&mut ledger, UNTIL);

    assert_eq!(a_second_later.numbers(), unchanged);
    assert_ne!(ledger.numbers(), unchanged);
}

#[test]
fn a_note_recorded_after_until_changes_nothing() {
    late(|ledger, ts| {
        ledger.note("T3", 3, "pending", ts);
    });
}

#[test]
fn a_fate_given_after_until_changes_nothing() {
    late(|ledger, ts| {
        ledger.event(
            "team",
            "finding-triaged",
            ts,
            &json!({"finding": format!("T3/{DAY3}/1"), "fate": "drop"}),
        );
    });
}

#[test]
fn a_task_opened_after_until_changes_nothing() {
    late(|ledger, ts| ledger.task("T5", "new", ts));
}

#[test]
fn a_proposal_opened_after_until_changes_nothing() {
    late(|ledger, ts| ledger.opens("T4", "untaken", ts));
}

#[test]
fn a_merge_after_until_changes_nothing() {
    late(|ledger, ts| {
        ledger.event(
            "T3",
            "merged",
            ts,
            &json!({"project": "proj", "url": "https://github.com/o/proj/pull/1"}),
        );
    });
}

#[test]
fn a_proposal_moved_to_another_project_after_until_changes_nothing() {
    late(|ledger, ts| {
        ledger.event(
            "team",
            "proposal-amended",
            ts,
            &json!({"proposal": "pending", "project": "other"}),
        );
    });
}

#[test]
fn a_review_after_until_changes_nothing() {
    late(|ledger, ts| {
        ledger.event(
            "T3",
            "review",
            ts,
            &json!({"verdict": "pass", "head": "a".repeat(40)}),
        );
    });
}

impl Ledger {
    fn look(&mut self, task: &str, project: &str, ts: &str) {
        self.event(
            task,
            "opened",
            ts,
            &json!({
                "project": project, "path": "notes-look", "type": "research", "title": "look",
                "branch": format!("research/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
                "worktree": format!("/w/{task}"),
            }),
        );
    }

    fn cause(&mut self, id: &str, look: &str, ts: &str) {
        self.event(
            "team",
            "proposal-proposed",
            ts,
            &json!({
                "proposal": id, "kind": "work", "project": "proj", "summary": "s",
                "priority": 3, "size": "S", "body": "0".repeat(64), "from": [look],
            }),
        );
        self.event(
            "team",
            "proposal-approved",
            ts,
            &json!({"proposal": id, "by": "daniel"}),
        );
    }
}

#[test]
fn each_look_opened_in_the_window_counts_its_causes_and_what_their_tasks_left() {
    let mut ledger = Ledger::new();
    ledger.look("T1", "proj", BEFORE);
    ledger.cause("old", "T1", BEFORE);
    ledger.look("T2", "other", DAY2);
    ledger.look("T3", "proj", DAY3);
    ledger.look("T4", "proj", DAY2);
    for cause in ["one", "two", "three"] {
        ledger.cause(cause, "T3", DAY3);
    }
    ledger.event(
        "team",
        "proposal-proposed",
        DAY3,
        &json!({
            "proposal": "lesson", "kind": "fact", "project": "proj", "summary": "s",
            "priority": 3, "size": "S", "body": "0".repeat(64), "from": ["T3"],
        }),
    );
    ledger.task("T5", "one cause", DAY3);
    ledger.opens("T5", "one", DAY3);
    ledger.task("T6", "another cause", DAY3);
    ledger.opens("T6", "two", DAY3);
    ledger.task("T7", "no cause", DAY3);
    ledger.proposal("left", DAY3);
    for (task, number) in [("T5", 1), ("T5", 2), ("T6", 1), ("T7", 1), ("T3", 1)] {
        ledger.note(task, number, "left", DAY3);
    }
    ledger.cause("late", "T3", AFTER_UNTIL);
    ledger.task("T8", "opened late", AFTER_UNTIL);
    ledger.opens("T8", "three", AFTER_UNTIL);
    ledger.note("T5", 3, "left", AFTER_UNTIL);

    let looks = ledger.numbers().looks;

    let look = |task: &str, ts: &str, causes, tasks, left| LookNumbers {
        task: TaskId::new(task).expect("a task"),
        opened: Ts::new(ts).expect("a time"),
        causes,
        tasks,
        left,
    };
    assert_eq!(
        looks,
        [look("T4", DAY2, 0, 0, 0), look("T3", DAY3, 3, 2, 3)]
    );
}
