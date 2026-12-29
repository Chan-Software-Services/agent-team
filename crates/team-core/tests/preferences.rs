#![cfg(test)]

use std::collections::BTreeMap;

use serde_json::Value;
use team_core::preferences::{self, Change, Preferences, Unsettled};
use team_core::replay;
use team_model::event::{PreferenceState, PreferenceTopic};
use team_model::ids::{DoorRef, Ts};
use team_model::preference::{Content, PreferenceId, Proposal, Verdict};

fn ts() -> Ts {
    Ts::new("2026-12-01T10:00:00Z").expect("a ts")
}

fn id(number: u32) -> PreferenceId {
    PreferenceId::new(number)
}

fn content(text: &str) -> Content {
    Content {
        topic: PreferenceTopic::Ui,
        projects: vec!["all".to_owned()],
        text: text.to_owned(),
        words: "square".to_owned(),
        said: "2026-12-01".to_owned(),
        source: "7001".to_owned(),
        replaces: None,
        permanent: false,
    }
}

fn enter(text: &str) -> Proposal {
    Proposal::Enter(content(text))
}

fn message() -> DoorRef {
    DoorRef::discord("7002").expect("a message")
}

#[derive(Default)]
struct Ledger {
    lines: Vec<Value>,
}

impl Ledger {
    fn propose(&mut self, number: u32, ask: &str, proposal: &Proposal) {
        self.lines
            .push(preferences::proposed_line(&ts(), id(number), ask, proposal));
    }

    fn settle(&mut self, changes: &[Change]) {
        for change in changes {
            self.lines
                .push(preferences::settled_line(&ts(), *change, &message()));
        }
    }

    fn replay(&self) -> Preferences {
        let text: String = self.lines.iter().map(|line| format!("{line}\n")).collect();
        replay::replay(text.as_bytes())
            .expect("the ledger replays")
            .preferences
    }
}

fn verdicts(found: &[(u32, Verdict)]) -> BTreeMap<u32, Verdict> {
    found.iter().copied().collect()
}

fn change(number: u32, state: PreferenceState) -> Change {
    Change {
        id: id(number),
        state,
    }
}

fn settle(ledger: &mut Ledger, ask: &str, found: &[(u32, Verdict)]) -> Vec<Change> {
    let changes = ledger
        .replay()
        .plan(ask, &verdicts(found))
        .expect("within the cap");
    ledger.settle(&changes);
    changes
}

fn set_texts(preferences: &Preferences) -> Vec<String> {
    preferences
        .set()
        .iter()
        .map(|(id, content)| format!("{id} {}", content.text))
        .collect()
}

#[test]
fn a_proposed_line_reads_back_as_the_entry_it_was_written_from() {
    let mut ledger = Ledger::default();
    let mut replacing = content("Second.");
    replacing.replaces = Some(id(1));
    ledger.propose(1, "preferences-1", &enter("First."));
    ledger.propose(2, "preferences-1", &Proposal::Enter(replacing.clone()));
    ledger.propose(3, "preferences-1", &Proposal::Retire(id(1)));
    let mut permanent = content("Fourth.");
    permanent.permanent = true;
    ledger.propose(4, "preferences-1", &Proposal::Enter(permanent.clone()));
    let marks: Vec<Option<&Value>> = ledger
        .lines
        .iter()
        .map(|line| line.get("permanent"))
        .collect();
    assert_eq!(marks, [None, None, None, Some(&Value::Bool(true))]);
    let replayed = ledger.replay();
    let found: Vec<(PreferenceState, Proposal)> = replayed
        .listed_by("preferences-1")
        .iter()
        .map(|entry| (entry.state, entry.proposal.clone()))
        .collect();
    assert_eq!(
        found,
        [
            (PreferenceState::Proposed, enter("First.")),
            (PreferenceState::Proposed, Proposal::Enter(replacing)),
            (PreferenceState::Proposed, Proposal::Retire(id(1))),
            (PreferenceState::Proposed, Proposal::Enter(permanent)),
        ]
    );
    assert_eq!(replayed.next_id(), id(5));
    assert!(set_texts(&replayed).is_empty());
}

#[test]
fn settling_sets_the_numbers_put_in_drops_those_put_out_and_leaves_the_rest_open() {
    let mut ledger = Ledger::default();
    for (number, text) in [(1, "First."), (2, "Second."), (3, "Third."), (4, "Fourth.")] {
        ledger.propose(number, "preferences-1", &enter(text));
    }
    let changes = settle(
        &mut ledger,
        "preferences-1",
        &[(1, Verdict::In), (2, Verdict::In), (3, Verdict::Out)],
    );
    assert_eq!(
        changes,
        [
            change(1, PreferenceState::Set),
            change(2, PreferenceState::Set),
            change(3, PreferenceState::Dropped),
        ]
    );
    let replayed = ledger.replay();
    assert_eq!(set_texts(&replayed), ["P1 First.", "P2 Second."]);
    assert_eq!(
        replayed
            .open()
            .iter()
            .map(|entry| entry.id)
            .collect::<Vec<_>>(),
        [id(4)]
    );
    assert_eq!(
        replayed.get(id(3)).and_then(|entry| entry.message.clone()),
        Some(message())
    );
}

#[test]
fn an_entry_listed_again_belongs_to_the_new_list_alone() {
    let mut ledger = Ledger::default();
    ledger.propose(1, "preferences-1", &enter("First."));
    ledger.propose(2, "preferences-2", &enter("Second."));
    let replayed = ledger.replay();
    let listed = |ask: &str| -> Vec<PreferenceId> {
        replayed
            .listed_by(ask)
            .iter()
            .map(|entry| entry.id)
            .collect()
    };
    assert_eq!(listed("preferences-2"), [id(2)]);
    ledger.propose(1, "preferences-3", &enter("First."));
    let replayed = ledger.replay();
    assert!(replayed.listed_by("preferences-1").is_empty());
    assert_eq!(replayed.listed_by("preferences-3").len(), 1);
    assert!(replayed.has_asked("preferences-1"));
    assert!(!replayed.has_asked("preferences-4"));
    assert_eq!(replayed.next_id(), id(3));
}

#[test]
fn a_yes_to_a_replacement_or_a_retirement_retires_the_old_entry_and_a_no_keeps_it() {
    let mut ledger = Ledger::default();
    for (number, text) in [(1, "First."), (2, "Second."), (3, "Third.")] {
        ledger.propose(number, "preferences-1", &enter(text));
    }
    settle(
        &mut ledger,
        "preferences-1",
        &[(1, Verdict::In), (2, Verdict::In), (3, Verdict::In)],
    );
    let mut fourth = content("Fourth.");
    fourth.replaces = Some(id(1));
    let mut fifth = content("Fifth.");
    fifth.replaces = Some(id(3));
    ledger.propose(4, "preferences-2", &Proposal::Enter(fourth));
    ledger.propose(5, "preferences-2", &Proposal::Enter(fifth));
    ledger.propose(6, "preferences-2", &Proposal::Retire(id(2)));
    let changes = settle(
        &mut ledger,
        "preferences-2",
        &[(4, Verdict::In), (5, Verdict::Out), (6, Verdict::In)],
    );
    assert_eq!(
        changes,
        [
            change(4, PreferenceState::Set),
            change(1, PreferenceState::Retired),
            change(5, PreferenceState::Dropped),
            change(6, PreferenceState::Set),
            change(2, PreferenceState::Retired),
        ]
    );
    assert_eq!(set_texts(&ledger.replay()), ["P3 Third.", "P4 Fourth."]);
}

#[test]
fn an_old_entry_two_yeses_replace_is_retired_once() {
    let mut ledger = Ledger::default();
    ledger.propose(1, "preferences-1", &enter("First."));
    settle(&mut ledger, "preferences-1", &[(1, Verdict::In)]);
    let mut second = content("Second.");
    second.replaces = Some(id(1));
    ledger.propose(2, "preferences-2", &Proposal::Enter(second));
    ledger.propose(3, "preferences-2", &Proposal::Retire(id(1)));
    let changes = settle(
        &mut ledger,
        "preferences-2",
        &[(2, Verdict::In), (3, Verdict::In)],
    );
    assert_eq!(
        changes,
        [
            change(2, PreferenceState::Set),
            change(1, PreferenceState::Retired),
            change(3, PreferenceState::Set),
        ]
    );
}

#[test]
fn a_later_message_settles_what_is_open_and_is_refused_whole_where_it_reverses() {
    let mut ledger = Ledger::default();
    for number in 1..=3 {
        ledger.propose(number, "preferences-1", &enter("One of three."));
    }
    settle(
        &mut ledger,
        "preferences-1",
        &[(1, Verdict::In), (2, Verdict::Out)],
    );
    let replayed = ledger.replay();

    for (number, given, was) in [
        (1, Verdict::Out, Verdict::In),
        (2, Verdict::In, Verdict::Out),
    ] {
        assert_eq!(
            replayed.plan(
                "preferences-1",
                &verdicts(&[(number, given), (3, Verdict::In)])
            ),
            Err(Unsettled::Answered { number, was })
        );
    }
    assert_eq!(
        replayed.plan(
            "preferences-1",
            &verdicts(&[(1, Verdict::In), (2, Verdict::Out), (3, Verdict::In)])
        ),
        Ok(vec![change(3, PreferenceState::Set)])
    );
}

#[test]
fn a_settle_past_the_cap_is_refused_whole_and_a_replacement_at_the_cap_is_taken() {
    let mut ledger = Ledger::default();
    let all: Vec<(u32, Verdict)> = (1..=60).map(|number| (number, Verdict::In)).collect();
    for (number, _) in &all {
        ledger.propose(*number, "preferences-1", &enter("One of many."));
    }
    settle(&mut ledger, "preferences-1", &all);
    ledger.propose(61, "preferences-2", &enter("One too many."));
    let mut swapped = content("Instead of the first.");
    swapped.replaces = Some(id(1));
    ledger.propose(62, "preferences-2", &Proposal::Enter(swapped));
    ledger.propose(63, "preferences-2", &Proposal::Retire(id(2)));
    let replayed = ledger.replay();
    let over = replayed
        .plan("preferences-2", &verdicts(&[(61, Verdict::In)]))
        .expect_err("past the cap");
    assert_eq!(over, Unsettled::OverCap { set: 61 });
    assert_eq!(
        over.to_string(),
        "that would set 61 entries, and the record holds at most 60: retire or replace some first"
    );
    assert!(
        replayed
            .plan("preferences-2", &verdicts(&[(62, Verdict::In)]))
            .is_ok()
    );
    assert!(
        replayed
            .plan(
                "preferences-2",
                &verdicts(&[(61, Verdict::In), (63, Verdict::In)])
            )
            .is_ok()
    );
}
