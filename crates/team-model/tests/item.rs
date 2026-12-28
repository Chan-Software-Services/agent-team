#![cfg(test)]

use proptest::prelude::*;
use serde_json::{Value, json};
use team_model::error::{Class, IdReason, Reason};
use team_model::event::{Event, EventKind, Recorded};
use team_model::ids::{ItemId, ItemKind, TaskId, Ts};
use team_model::item::{ItemInput, ItemRefusal, ItemState, Items, TABLE, transition};

fn froms() -> Vec<Option<ItemState>> {
    std::iter::once(None)
        .chain(ItemState::ALL.iter().copied().map(Some))
        .collect()
}

fn id(text: &str) -> Result<ItemId, String> {
    ItemId::new(text).map_err(|error| error.to_string())
}

fn event(ts: &str, task: &str, kind: &str, fields: &Value) -> Result<Event, String> {
    Ok(Event {
        ts: Ts::new(ts).map_err(|error| error.to_string())?,
        task: TaskId::new(task).map_err(|error| error.to_string())?,
        writer: Recorded::NotRecorded,
        kind: EventKind::read(kind, fields).map_err(|error| error.to_string())?,
    })
}

#[test]
fn the_table_has_one_row_for_each_state_and_input_and_names_every_state_input_and_refusal() {
    assert_eq!(TABLE.len(), froms().len() * ItemInput::ALL.len());
    for from in froms() {
        for input in ItemInput::ALL {
            let rows = TABLE
                .iter()
                .filter(|row| row.from == from && row.input == *input)
                .count();
            assert_eq!(rows, 1, "{from:?} {input:?}");
        }
    }
    for state in ItemState::ALL {
        assert!(TABLE.iter().any(|row| row.to == Ok(*state)), "{state:?}");
        assert_eq!(ItemState::from_name(state.name()), Some(*state));
    }
    for refusal in ItemRefusal::ALL {
        assert!(
            TABLE.iter().any(|row| row.to == Err(*refusal)),
            "{refusal:?}"
        );
        assert_eq!(ItemRefusal::from_name(refusal.name()), Some(*refusal));
    }
    for input in ItemInput::ALL {
        assert_eq!(ItemInput::from_name(input.name()), Some(*input));
    }
}

#[test]
fn each_transition_of_the_item_machine_is_the_specs() {
    let rows: Vec<String> = froms()
        .into_iter()
        .flat_map(|from| {
            ItemInput::ALL.iter().map(move |input| {
                let to = match transition(from, *input) {
                    Some(Ok(state)) => state.name(),
                    Some(Err(refusal)) => refusal.name(),
                    None => "none",
                };
                format!(
                    "{} {} {to}",
                    from.map_or("none", ItemState::name),
                    input.name()
                )
            })
        })
        .collect();
    assert_eq!(
        rows,
        [
            "none open opened",
            "none surface never-opened",
            "none remind never-opened",
            "none answer never-opened",
            "none expire never-opened",
            "none close never-opened",
            "opened open opened-already",
            "opened surface surfaced",
            "opened remind not-surfaced",
            "opened answer answered",
            "opened expire expired",
            "opened close closed",
            "surfaced open opened-already",
            "surfaced surface surfaced",
            "surfaced remind reminded",
            "surfaced answer answered",
            "surfaced expire expired",
            "surfaced close closed",
            "reminded open opened-already",
            "reminded surface surfaced",
            "reminded remind reminded",
            "reminded answer answered",
            "reminded expire expired",
            "reminded close closed",
            "answered open opened-already",
            "answered surface answered-already",
            "answered remind answered-already",
            "answered answer answered",
            "answered expire answered-already",
            "answered close closed",
            "expired open opened-already",
            "expired surface expired-already",
            "expired remind expired-already",
            "expired answer expired-already",
            "expired expire expired-already",
            "expired close closed",
            "closed open opened-already",
            "closed surface closed-already",
            "closed remind closed-already",
            "closed answer closed-already",
            "closed expire closed-already",
            "closed close closed-already",
        ]
    );
}

#[test]
fn each_refusal_is_refused_with_its_words_and_moves_nothing() -> Result<(), String> {
    let item = id("notice/door/outage")?;
    let mut items = Items::new();
    let words = |error: Result<ItemState, team_model::error::Error>| {
        error
            .err()
            .map(|error| (error.class, error.reason.id().to_owned(), error.to_string()))
    };
    assert_eq!(
        words(items.step(&item, ItemInput::Surface)),
        Some((
            Class::Refused,
            "item_never_opened".to_owned(),
            "item notice/door/outage was never opened".to_owned()
        ))
    );
    assert_eq!(items.state(&item), None);
    assert_eq!(items.step(&item, ItemInput::Open), Ok(ItemState::Opened));
    assert_eq!(
        words(items.step(&item, ItemInput::Remind)),
        Some((
            Class::Refused,
            "item_not_surfaced".to_owned(),
            "item notice/door/outage was never surfaced, so it cannot be reminded".to_owned()
        ))
    );
    assert_eq!(
        words(items.step(&item, ItemInput::Open)),
        Some((
            Class::Refused,
            "item_opened_already".to_owned(),
            "item notice/door/outage was opened already".to_owned()
        ))
    );
    assert_eq!(
        items.step(&item, ItemInput::Answer),
        Ok(ItemState::Answered)
    );
    assert_eq!(
        words(items.step(&item, ItemInput::Expire)),
        Some((
            Class::Refused,
            "item_answered_already".to_owned(),
            "item notice/door/outage is answered already".to_owned()
        ))
    );
    let lapsed = id("notice/door")?;
    assert_eq!(items.step(&lapsed, ItemInput::Open), Ok(ItemState::Opened));
    assert_eq!(
        items.step(&lapsed, ItemInput::Expire),
        Ok(ItemState::Expired)
    );
    assert_eq!(
        words(items.step(&lapsed, ItemInput::Answer)),
        Some((
            Class::Refused,
            "item_expired_already".to_owned(),
            "item notice/door has expired".to_owned()
        ))
    );
    assert_eq!(items.step(&lapsed, ItemInput::Close), Ok(ItemState::Closed));
    assert_eq!(
        words(items.step(&lapsed, ItemInput::Close)),
        Some((
            Class::Refused,
            "item_closed_already".to_owned(),
            "item notice/door is closed".to_owned()
        ))
    );
    assert_eq!(items.state(&lapsed), Some(ItemState::Closed));
    Ok(())
}

#[test]
fn an_item_id_takes_each_of_the_specs_forms_and_refuses_the_rest() -> Result<(), String> {
    for (text, kind) in [
        ("request/T12/plan/2026-12-07T10:00:00Z", ItemKind::Request),
        ("request/T12/q 3/2026-12-07T10:00:00Z", ItemKind::Request),
        ("request/T12/a0f3c9", ItemKind::Request),
        ("request/team/0123ab", ItemKind::Request),
        (
            "request/pr/https://github.com/Chan-Software-Services/agent-team/pull/360",
            ItemKind::Request,
        ),
        ("request/interview/T7/1001", ItemKind::Request),
        ("request/topic/T7/1001", ItemKind::Request),
        ("request/walk/T7/2026-12-07T09:30:00Z", ItemKind::Request),
        (
            "request/pr/https://github.com/Chan-Software-Services/agent-team/pull/360/2026-12-08T01:00:00Z",
            ItemKind::Request,
        ),
        (
            "request/interview/T7/1001/2026-12-08T01:00:00Z",
            ItemKind::Request,
        ),
        (
            "request/topic/T7/1001/2026-12-08T01:00:00Z",
            ItemKind::Request,
        ),
        (
            "request/walk/T7/2026-12-07T09:30:00Z/2026-12-08T01:00:00Z",
            ItemKind::Request,
        ),
        ("notice/door-discord/outage", ItemKind::Notice),
        ("notice/ci/run:42", ItemKind::Notice),
        ("notice/janitor", ItemKind::Notice),
        ("todo/20261209T093000Z-a0f3c9", ItemKind::Todo),
        ("todo/20261231T235959Z-000000", ItemKind::Todo),
    ] {
        let item = id(text)?;
        assert_eq!(item.as_str(), text);
        assert_eq!(item.kind(), kind, "{text}");
        assert_eq!(
            text.parse::<ItemId>().map_err(|error| error.to_string())?,
            item
        );
        assert_eq!(
            serde_json::from_value::<ItemId>(json!(text)).map_err(|error| error.to_string())?,
            item
        );
    }
    for text in [
        "",
        "request",
        "request/T12",
        "request/T0/plan/2026-12-07T10:00:00Z",
        "request/T12//2026-12-07T10:00:00Z",
        "request/T12/plan/2026-12-07",
        "request/team/plan/2026-12-07T10:00:00Z",
        "request/T12/a0f3c",
        "request/T12/A0F3C9",
        "request/T12/a0f3g9",
        "request/x1/a0f3c9",
        "request/pr/https://gitlab.com/a/b/pull/1",
        "request/pr/https://github.com/a/b/pull/0",
        "request/pr/https://github.com/a/b/pull/1/files",
        "request/pr/https://github.com/a/../pull/1",
        "request/interview/T7/abc",
        "request/interview/team/1",
        "request/topic/T7",
        "request/walk/T7/yesterday",
        "request/pr/https://github.com/a/b/pull/1/yesterday",
        "request/pr/https://github.com/a/b/pull/1/2026-12-08T01:00:00Z/2026-12-08T02:00:00Z",
        "request/interview/T7/1562/later",
        "request/walk/T7/2026-12-07T09:30:00Z/",
        "request/T12/plan/2026-12-07T10:00:00Z/2026-12-08T01:00:00Z",
        "notice/",
        "notice/Door/outage",
        "notice/door/",
        "notice/door/two words",
        "question/T1/a0f3c9",
        "todo/",
        "todo/20261209T093000Z",
        "todo/20261209T093000Z-a0f3c",
        "todo/20261209T093000Z-A0F3C9",
        "todo/2026-12-09T09:30:00Z-a0f3c9",
        "todo/20261309T093000Z-a0f3c9",
        "todo/20261209T093000-a0f3c9",
        "todo/20261209T093000Z-a0f3c9/2026-12-08T01:00:00Z",
    ] {
        assert_eq!(
            ItemId::new(text).map_err(|error| (error.class, error.reason)),
            Err((
                Class::Refused,
                Reason::from(IdReason::InvalidItemId(text.to_owned()))
            )),
            "{text}"
        );
    }
    let refused = ItemId::new("request").map_err(|error| error.to_string());
    assert_eq!(
        refused,
        Err("'request' is not an item id, which looks like request/<task>/<ask id>/<asked's time>, request/<task or team>/<6 hex>, request/pr/<PR url>, request/interview/<task>/<conversation>, request/topic/<task>/<conversation>, request/walk/<task>/<walk's start>, any of the last four followed by /<time it opened again>, notice/<source>, notice/<source>/<key> or todo/<day and time>-<6 hex>".to_owned())
    );
    Ok(())
}

#[test]
fn a_derived_item_listed_again_after_it_closed_is_its_id_and_the_time_it_opened_again()
-> Result<(), String> {
    let at: Ts = "2026-12-08T01:00:00Z"
        .parse()
        .map_err(|error: team_model::error::Error| error.to_string())?;
    for base in [
        "request/pr/https://github.com/a/b/pull/1",
        "request/interview/T7/1562",
        "request/topic/T7/1562",
        "request/walk/T7/2026-12-07T09:30:00Z",
    ] {
        let again = id(base)?.again(&at).map_err(|error| error.to_string())?;
        assert_eq!(again.as_str(), format!("{base}/2026-12-08T01:00:00Z"));
        assert_eq!(again.base().as_str(), base);
        assert_eq!(id(base)?.base().as_str(), base);
    }
    for ask in [
        "request/T12/plan/2026-12-07T10:00:00Z",
        "request/T12/a0f3c9",
        "notice/ci",
    ] {
        assert_eq!(
            id(ask)?.again(&at).map_err(|error| error.reason),
            Err(Reason::from(IdReason::InvalidItemId(format!(
                "{ask}/2026-12-08T01:00:00Z"
            ))))
        );
        assert_eq!(id(ask)?.base().as_str(), ask);
    }
    Ok(())
}

#[test]
fn the_fold_opens_a_tasks_ask_by_its_asked_time_and_steps_the_item_lines() -> Result<(), String> {
    let events = [
        event(
            "2026-12-07T10:00:00Z",
            "T12",
            "asked",
            &json!({"id": "plan", "text": "Approve?"}),
        )?,
        event(
            "2026-12-07T10:01:00Z",
            "T12",
            "item-surfaced",
            &json!({"item": "request/T12/plan/2026-12-07T10:00:00Z", "place": "conversation", "messages": [{"door": "discord", "id": "1"}]}),
        )?,
        event(
            "2026-12-07T10:02:00Z",
            "team",
            "item-opened",
            &json!({"item": "notice/door-discord", "kind": "notice", "owes": "daniel", "waits": "team", "text": "the door is down"}),
        )?,
        event(
            "2026-12-07T10:03:00Z",
            "T12",
            "answered",
            &json!({"id": "plan", "answer": "yes"}),
        )?,
        event(
            "2026-12-07T10:04:00Z",
            "T12",
            "asked",
            &json!({"id": "plan", "text": "Approve again?"}),
        )?,
        event(
            "2026-12-07T10:05:00Z",
            "T12",
            "answered",
            &json!({"id": "nothing", "answer": "no"}),
        )?,
        event(
            "2026-12-07T10:06:00Z",
            "team",
            "item-reminded",
            &json!({"item": "notice/door-discord", "message": {"door": "discord", "id": "2"}}),
        )?,
        event(
            "2026-12-07T10:07:00Z",
            "team",
            "item-closed",
            &json!({"item": "notice/door-discord", "reason": "ended"}),
        )?,
        event(
            "2026-12-07T10:08:00Z",
            "T12",
            "item-expired",
            &json!({"item": "request/T12/plan/2026-12-07T10:04:00Z"}),
        )?,
        event(
            "2026-12-07T10:09:00Z",
            "T12",
            "failed",
            &json!({"reason": "x"}),
        )?,
    ];
    let items = Items::fold(&events);
    assert_eq!(
        items
            .items()
            .map(|(item, state)| format!("{item} {}", state.name()))
            .collect::<Vec<_>>(),
        [
            "request/T12/plan/2026-12-07T10:00:00Z answered",
            "notice/door-discord closed",
            "request/T12/plan/2026-12-07T10:04:00Z expired",
        ]
    );
    let mut stepped = Items::new();
    let outcomes: Vec<Option<bool>> = events
        .iter()
        .map(|event| stepped.apply(event).map(|outcome| outcome.is_ok()))
        .collect();
    assert_eq!(stepped, items);
    assert_eq!(
        outcomes,
        [
            Some(true),
            Some(true),
            Some(true),
            Some(true),
            Some(true),
            None,
            Some(false),
            Some(true),
            Some(true),
            None,
        ]
    );
    Ok(())
}

#[test]
fn a_refused_ask_leaves_the_answer_with_the_tasks_latest_opened_ask() -> Result<(), String> {
    let events = [
        event(
            "2026-12-07T10:00:00Z",
            "T12",
            "asked",
            &json!({"id": "plan", "text": "Approve?"}),
        )?,
        event(
            "2026-12-07T10:04:00Z",
            "T12",
            "asked",
            &json!({"id": "plan", "text": "Approve again?"}),
        )?,
        event(
            "2026-12-07T10:00:00Z",
            "T12",
            "asked",
            &json!({"id": "plan", "text": "Approve?"}),
        )?,
        event(
            "2026-12-07T10:05:00Z",
            "T12",
            "answered",
            &json!({"id": "plan", "answer": "yes"}),
        )?,
    ];
    let mut items = Items::new();
    let outcomes: Vec<Option<bool>> = events
        .iter()
        .map(|event| items.apply(event).map(|outcome| outcome.is_ok()))
        .collect();
    assert_eq!(outcomes, [Some(true), Some(true), Some(false), Some(true)]);
    assert_eq!(
        items
            .items()
            .map(|(item, state)| format!("{item} {}", state.name()))
            .collect::<Vec<_>>(),
        [
            "request/T12/plan/2026-12-07T10:00:00Z opened",
            "request/T12/plan/2026-12-07T10:04:00Z answered",
        ]
    );
    assert_eq!(Items::fold(&events), items);
    Ok(())
}

proptest! {
    #[test]
    fn the_machine_moves_only_along_its_table(
        steps in prop::collection::vec((0..3usize, 0..6usize), 0..80),
    ) {
        let keys = [
            ItemId::new("request/T1/a0f3c9"),
            ItemId::new("notice/ci"),
            ItemId::new("request/walk/T2/2026-12-07T09:30:00Z"),
        ];
        let keys: Vec<ItemId> = keys.into_iter().filter_map(Result::ok).collect();
        prop_assert_eq!(keys.len(), 3);
        let mut items = Items::new();
        let mut model: Vec<Option<ItemState>> = vec![None; keys.len()];
        for (which, input) in steps {
            let input = ItemInput::ALL[input];
            let row = TABLE.iter().find(|row| row.from == model[which] && row.input == input);
            prop_assert!(row.is_some());
            let outcome = items.step(&keys[which], input);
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
                prop_assert_eq!(items.state(known), *state);
            }
        }
    }
}
