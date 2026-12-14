#![cfg(test)]

use proptest::prelude::*;
use team_model::effect::{
    EffectInput, EffectKey, EffectKind, EffectName, EffectRefusal, EffectState, Effects, TABLE,
    transition,
};
use team_model::error::{Class, EffectReason, Reason};
use team_model::event::{EffectClaimed, EffectSettled, EffectSettledOutcome, EventKind};

fn key(effect: &str, target: &str, name: &str) -> EffectKey {
    EffectKey {
        effect: EffectName::from_word(effect),
        target: target.to_owned(),
        key: name.to_owned(),
    }
}

fn claimed(key: &EffectKey) -> EventKind {
    EventKind::EffectClaimed(Box::new(EffectClaimed {
        effect: key.effect.word().to_owned(),
        target: key.target.clone(),
        key: key.key.clone(),
        note: None,
    }))
}

fn settled(key: &EffectKey, outcome: EffectSettledOutcome) -> EventKind {
    EventKind::EffectSettled(Box::new(EffectSettled {
        effect: key.effect.word().to_owned(),
        target: key.target.clone(),
        key: key.key.clone(),
        outcome,
        detail: None,
        note: None,
        messages: None,
    }))
}

fn froms() -> Vec<Option<EffectState>> {
    std::iter::once(None)
        .chain(EffectState::ALL.iter().copied().map(Some))
        .collect()
}

#[test]
fn the_table_has_one_row_for_each_state_and_input_and_names_every_state_input_and_refusal() {
    assert_eq!(TABLE.len(), froms().len() * EffectInput::ALL.len());
    for from in froms() {
        for input in EffectInput::ALL {
            let rows = TABLE
                .iter()
                .filter(|row| row.from == from && row.input == *input)
                .count();
            assert_eq!(rows, 1, "{from:?} {input:?}");
        }
    }
    for state in EffectState::ALL {
        assert!(TABLE.iter().any(|row| row.to == Ok(*state)), "{state:?}");
        assert_eq!(EffectState::from_name(state.name()), Some(*state));
    }
    for refusal in EffectRefusal::ALL {
        assert!(
            TABLE.iter().any(|row| row.to == Err(*refusal)),
            "{refusal:?}"
        );
        assert_eq!(EffectRefusal::from_name(refusal.name()), Some(*refusal));
    }
    for input in EffectInput::ALL {
        assert_eq!(EffectInput::from_name(input.name()), Some(*input));
    }
    assert_eq!(
        EffectState::ALL
            .iter()
            .map(|state| state.name())
            .collect::<Vec<_>>(),
        ["claimed", "done", "failed"]
    );
}

#[test]
fn each_transition_of_the_effect_machine() {
    let rows: Vec<String> = froms()
        .into_iter()
        .flat_map(|from| {
            EffectInput::ALL.iter().map(move |input| {
                let to = match transition(from, *input) {
                    Some(Ok(state)) => state.name(),
                    Some(Err(refusal)) => refusal.name(),
                    None => "none",
                };
                format!(
                    "{} {} {to}",
                    from.map_or("unclaimed", EffectState::name),
                    input.name()
                )
            })
        })
        .collect();
    assert_eq!(
        rows,
        [
            "unclaimed claim claimed",
            "unclaimed settle-done no-claim-standing",
            "unclaimed settle-failed no-claim-standing",
            "claimed claim claimed",
            "claimed settle-done done",
            "claimed settle-failed failed",
            "done claim done-already",
            "done settle-done no-claim-standing",
            "done settle-failed no-claim-standing",
            "failed claim claimed",
            "failed settle-done no-claim-standing",
            "failed settle-failed no-claim-standing"
        ]
    );
}

#[test]
fn a_refused_step_is_refused_naming_the_effect_key_and_moves_nothing() {
    let merge = key("merge", "T1", "pr-1");
    assert_eq!(merge.to_string(), "merge T1 pr-1");
    let mut effects = Effects::new();
    let error = effects.step(&merge, EffectInput::SettleDone);
    assert!(
        error
            .as_ref()
            .is_err_and(|error| error.class == Class::Refused
                && error.reason
                    == Reason::from(EffectReason::EffectNoClaimStanding(
                        "merge T1 pr-1".to_owned()
                    ))
                && error.to_string() == "effect merge T1 pr-1 has no claim standing")
    );
    assert_eq!(effects.state(&merge), None);
    assert_eq!(
        effects.step(&merge, EffectInput::Claim),
        Ok(EffectState::Claimed)
    );
    assert_eq!(
        effects.step(&merge, EffectInput::SettleDone),
        Ok(EffectState::Done)
    );
    let again = effects.step(&merge, EffectInput::Claim);
    assert!(
        again
            .as_ref()
            .is_err_and(|error| error.class == Class::Refused
                && error.to_string() == "effect merge T1 pr-1 is done already"
                && error.exit_code() == 1)
    );
    assert_eq!(effects.state(&merge), Some(EffectState::Done));
}

#[test]
fn the_fold_reads_claims_and_settles_by_key_skips_refused_ones_and_other_events_and_names_the_interrupted()
 {
    let merge = key("merge", "T1", "pr-1");
    let post = key("post", "T1", "m-2");
    let label = key("label", "T2", "x");
    let events = [
        claimed(&merge),
        EventKind::Unknown {
            kind: "thread".to_owned(),
        },
        settled(&post, EffectSettledOutcome::Done),
        claimed(&post),
        settled(&merge, EffectSettledOutcome::Done),
        claimed(&merge),
        claimed(&label),
        settled(&label, EffectSettledOutcome::Failed),
        settled(&label, EffectSettledOutcome::Done),
        EventKind::Unknown {
            kind: "effect-claimed".to_owned(),
        },
    ];
    let effects = Effects::fold(&events);
    assert_eq!(
        effects.keys(),
        [
            (merge.clone(), EffectState::Done),
            (post.clone(), EffectState::Claimed),
            (label.clone(), EffectState::Failed)
        ]
    );
    assert_eq!(effects.interrupted(), [&post]);
    let mut stepped = Effects::new();
    for event in &events {
        let _outcome = stepped.apply(event);
    }
    assert_eq!(stepped, effects);
    let mut more = effects.clone();
    assert_eq!(
        more.apply(&claimed(&label)).and_then(Result::ok),
        Some(EffectState::Claimed)
    );
    assert_eq!(more.interrupted(), [&post, &label]);
    assert!(
        more.apply(&EventKind::Unknown {
            kind: "x".to_owned()
        })
        .is_none()
    );
}

proptest! {
    #[test]
    fn the_machine_moves_only_along_its_table(
        steps in prop::collection::vec((0..3usize, 0..3usize), 0..60),
    ) {
        let keys = [key("merge", "T1", "a"), key("merge", "T1", "b"), key("post", "T2", "a")];
        let mut effects = Effects::new();
        let mut model: Vec<Option<EffectState>> = vec![None; keys.len()];
        for (which, input) in steps {
            let input = EffectInput::ALL[input];
            let before = model[which];
            let row = TABLE.iter().find(|row| row.from == before && row.input == input);
            prop_assert!(row.is_some());
            let outcome = effects.step(&keys[which], input);
            match row.map(|row| row.to) {
                Some(Ok(state)) => {
                    prop_assert_eq!(outcome, Ok(state));
                    model[which] = Some(state);
                }
                Some(Err(refusal)) => {
                    prop_assert_eq!(outcome, Err(refusal.error(&keys[which])));
                }
                None => prop_assert!(false),
            }
            for (known, state) in keys.iter().zip(&model) {
                prop_assert_eq!(effects.state(known), *state);
            }
        }
        let interrupted: Vec<&EffectKey> = keys
            .iter()
            .zip(&model)
            .filter(|(_, state)| **state == Some(EffectState::Claimed))
            .map(|(known, _)| known)
            .collect();
        let mut got = effects.interrupted();
        got.sort();
        prop_assert_eq!(got, interrupted);
    }
}

#[test]
fn a_later_effect_counts_only_once_done_and_claimed_after_the_first_was_settled() {
    let first = key("door-post", "coordinator", "ask-0a1b");
    let second = key("door-post", "coordinator", "ask-3e4f");
    let done = EffectSettledOutcome::Done;
    let failed = EffectSettledOutcome::Failed;
    let since = |events: &[EventKind]| {
        Effects::fold(events).done_since_settled(&first, |later| *later == second)
    };
    let unsettled = [claimed(&first), claimed(&second), settled(&second, done)];
    assert!(!since(&unsettled), "the first has no settlement yet");
    let claimed_before = [
        claimed(&first),
        claimed(&second),
        settled(&first, failed),
        settled(&second, done),
    ];
    assert!(!since(&claimed_before));
    let mut claimed_after = vec![
        claimed(&second),
        settled(&second, failed),
        claimed(&first),
        settled(&first, failed),
        claimed(&second),
    ];
    assert!(!since(&claimed_after), "the second is not done yet");
    claimed_after.push(settled(&second, done));
    assert!(since(&claimed_after), "the second's last claim counts");
    claimed_after.push(claimed(&first));
    assert!(!since(&claimed_after), "the first is claimed again");
}

#[test]
fn an_effect_kind_is_one_of_the_five_the_team_makes_and_any_other_word_is_unnamed() {
    let words: Vec<&str> = EffectKind::ALL.iter().map(|kind| kind.word()).collect();
    assert_eq!(
        words,
        [
            "session-send",
            "door-post",
            "conversation-open",
            "conversation-archive",
            "attachment-retract"
        ]
    );
    for kind in EffectKind::ALL {
        assert_eq!(EffectKind::from_word(kind.word()), Some(*kind));
        assert_eq!(EffectName::from_word(kind.word()), EffectName::Kind(*kind));
        let name = EffectName::from(*kind);
        assert_eq!(name.kind(), Some(*kind));
        assert!(name == *kind);
    }
    for word in ["merge", "", "Door-Post", "door-post "] {
        assert_eq!(EffectKind::from_word(word), None, "{word:?}");
        let name = EffectName::from_word(word);
        assert_eq!(name, EffectName::Unnamed(word.to_owned()));
        assert_eq!(name.kind(), None);
        assert_eq!(name.word(), word);
    }
}

#[test]
fn a_claim_of_an_unnamed_kind_stands_and_is_settled_like_any_other() {
    let unnamed = key("merge", "T9", "pr-1");
    let mut effects = Effects::new();
    effects.apply(&claimed(&unnamed));
    assert_eq!(effects.interrupted(), [&unnamed]);
    effects.apply(&settled(&unnamed, EffectSettledOutcome::Failed));
    assert_eq!(effects.state(&unnamed), Some(EffectState::Failed));
    assert!(effects.interrupted().is_empty());
}
