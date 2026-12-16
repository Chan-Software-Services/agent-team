use proptest::prelude::*;
use team_model::error::{Class, Error};
use team_model::ids::WordId;
use team_model::store::{Store, stepped};
use team_model::word::{WordInput, WordRefusal, WordState};

fn put(pairs: &mut Vec<(u8, u32)>, key: u8, value: u32) {
    match pairs.iter_mut().find(|(held, _)| *held == key) {
        Some(pair) => pair.1 = value,
        None => pairs.push((key, value)),
    }
}

proptest! {
    #[test]
    fn a_store_answers_as_a_plain_list_of_pairs(puts in prop::collection::vec((0u8..12, any::<u32>()), 0..64)) {
        let mut store: Store<u8, u32> = Store::new();
        let mut pairs: Vec<(u8, u32)> = Vec::new();
        for (key, value) in puts {
            store.put(key, value);
            put(&mut pairs, key, value);
            let held: Vec<(u8, u32)> = store.iter().map(|(key, value)| (*key, *value)).collect();
            prop_assert_eq!(&held, &pairs);
        }
        let keys: Vec<u8> = store.keys().copied().collect();
        let values: Vec<u32> = pairs.iter().map(|(_, value)| *value).collect();
        prop_assert_eq!(keys, pairs.iter().map(|(key, _)| *key).collect::<Vec<u8>>());
        prop_assert_eq!(store.values(), values.as_slice());
        prop_assert_eq!(store.len(), pairs.len());
        for key in 0u8..16 {
            let found = pairs.iter().find(|(held, _)| *held == key).map(|(_, value)| value);
            prop_assert_eq!(store.get(&key), found);
        }
    }

    #[test]
    fn a_change_through_get_mut_is_the_same_as_a_put(puts in prop::collection::vec((0u8..6, any::<u32>()), 1..32), key in 0u8..8) {
        let mut store: Store<u8, u32> = Store::new();
        let mut pairs: Vec<(u8, u32)> = Vec::new();
        for (key, value) in puts {
            store.put(key, value);
            put(&mut pairs, key, value);
        }
        if let Some(value) = store.get_mut(&key) {
            *value = 7;
            put(&mut pairs, key, 7);
        }
        let held: Vec<(u8, u32)> = store.iter().map(|(key, value)| (*key, *value)).collect();
        prop_assert_eq!(held, pairs);
    }
}

#[test]
fn a_clone_of_a_store_answers_as_the_store() {
    let mut store: Store<String, u32> = Store::new();
    store.put("b".to_owned(), 1);
    store.put("a".to_owned(), 2);
    let copy = store.clone();
    store.put("b".to_owned(), 3);
    let held: Vec<(&String, &u32)> = copy.iter().collect();
    assert_eq!(held, [(&"b".to_owned(), &1), (&"a".to_owned(), &2)]);
}

#[test]
fn stepped_gives_the_rows_state() {
    let word = WordId::new("resumed/T1/2").expect("a word id");
    let answer: Option<Result<WordState, WordRefusal>> = Some(Ok(WordState::Deferred));
    let state = stepped(
        "word",
        Some(WordState::Logged.name()),
        WordInput::Defer.name(),
        answer,
        |refusal| refusal.error(&word),
    );
    assert_eq!(state, Ok(WordState::Deferred));
}

#[test]
fn stepped_gives_the_rows_refusal_as_the_machines_error() {
    let word = WordId::new("resumed/T1/2").expect("a word id");
    let answer: Option<Result<WordState, WordRefusal>> = Some(Err(WordRefusal::VoidedAlready));
    let error = stepped(
        "word",
        Some(WordState::Voided.name()),
        WordInput::Void.name(),
        answer,
        |refusal| refusal.error(&word),
    )
    .expect_err("a refusal");
    assert_eq!(error, WordRefusal::VoidedAlready.error(&word));
}

#[test]
fn stepped_with_no_row_is_a_bug_of_the_core() {
    let word = WordId::new("resumed/T1/2").expect("a word id");
    let answer: Option<Result<WordState, WordRefusal>> = None;
    let error: Error = stepped(
        "word",
        Some(WordState::Voided.name()),
        WordInput::Log.name(),
        answer,
        |refusal| refusal.error(&word),
    )
    .expect_err("no row");
    assert_eq!(error.class, Class::Bug);
    assert_eq!(error.exit_code(), 70);
    assert_eq!(
        error.to_string(),
        "the word table has no row for log from voided"
    );
}

#[test]
fn stepped_names_no_state_when_the_machine_has_none() {
    let word = WordId::new("resumed/T1/2").expect("a word id");
    let answer: Option<Result<WordState, WordRefusal>> = None;
    let error = stepped("word", None, WordInput::Log.name(), answer, |refusal| {
        refusal.error(&word)
    })
    .expect_err("no row");
    assert_eq!(
        error.to_string(),
        "the word table has no row for log from no state"
    );
}
