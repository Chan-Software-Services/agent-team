#![cfg(test)]

use proptest::prelude::*;
use serde_json::{Value, json};
use team_model::error::{Class, Error, IdReason, ItemReason, Reason};
use team_model::event::{
    Event, EventKind, ProposalApprovedBy, ProposalKind, ProposalSize, Recorded,
};
use team_model::ids::{BodyHash, ProposalId, TaskId, Ts};
use team_model::proposal::{
    Fact, ProposalInput, ProposalRefusal, ProposalState, Proposals, Rank, Readiness, TABLE,
    readiness, transition,
};

const FIRST_BODY: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const SECOND_BODY: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

fn froms() -> Vec<Option<ProposalState>> {
    std::iter::once(None)
        .chain(ProposalState::ALL.iter().copied().map(Some))
        .collect()
}

fn id(text: &str) -> Result<ProposalId, String> {
    ProposalId::new(text).map_err(|error| error.to_string())
}

fn body(text: &str) -> Result<BodyHash, String> {
    BodyHash::new(text).map_err(|error| error.to_string())
}

fn event(task: &str, kind: &str, fields: &Value) -> Result<Event, String> {
    Ok(Event {
        ts: Ts::new("2026-12-11T10:00:00Z").map_err(|error| error.to_string())?,
        task: TaskId::new(task).map_err(|error| error.to_string())?,
        writer: Recorded::NotRecorded,
        kind: EventKind::read(kind, fields).map_err(|error| error.to_string())?,
    })
}

fn proposed(proposal: &str, kind: &str) -> Result<Event, String> {
    event(
        "team",
        "proposal-proposed",
        &json!({"proposal": proposal, "kind": kind, "project": "agent-team", "summary": "Do it",
                "priority": 2, "size": "M", "body": FIRST_BODY}),
    )
}

fn line(proposal: &str, input: ProposalInput) -> Result<Event, String> {
    match input {
        ProposalInput::Propose => proposed(proposal, "work"),
        ProposalInput::Amend => event(
            "team",
            "proposal-amended",
            &json!({"proposal": proposal, "summary": "Do it well"}),
        ),
        ProposalInput::Approve => event(
            "team",
            "proposal-approved",
            &json!({"proposal": proposal, "by": "coordinator"}),
        ),
        ProposalInput::Open => event("T7", "proposal-opened", &json!({"proposal": proposal})),
        ProposalInput::Drop => event(
            "team",
            "proposal-dropped",
            &json!({"proposal": proposal, "reason": "built elsewhere"}),
        ),
        ProposalInput::Expire => event("team", "proposal-expired", &json!({"proposal": proposal})),
    }
}

#[test]
fn the_table_has_one_row_for_each_state_and_input_and_names_every_state_input_and_refusal() {
    assert_eq!(TABLE.len(), froms().len() * ProposalInput::ALL.len());
    for from in froms() {
        for input in ProposalInput::ALL {
            let rows = TABLE
                .iter()
                .filter(|row| row.from == from && row.input == *input)
                .count();
            assert_eq!(rows, 1, "{from:?} {input:?}");
        }
    }
    for state in ProposalState::ALL {
        assert!(TABLE.iter().any(|row| row.to == Ok(*state)), "{state:?}");
        assert_eq!(ProposalState::from_name(state.name()), Some(*state));
    }
    for refusal in ProposalRefusal::ALL {
        assert!(
            TABLE.iter().any(|row| row.to == Err(*refusal)),
            "{refusal:?}"
        );
        assert_eq!(ProposalRefusal::from_name(refusal.name()), Some(*refusal));
    }
    for input in ProposalInput::ALL {
        assert_eq!(ProposalInput::from_name(input.name()), Some(*input));
    }
}

#[test]
fn each_transition_of_the_proposal_machine_is_the_specs() {
    let rows: Vec<String> = froms()
        .into_iter()
        .flat_map(|from| {
            ProposalInput::ALL.iter().map(move |input| {
                let to = match transition(from, *input) {
                    Some(Ok(state)) => state.name(),
                    Some(Err(refusal)) => refusal.name(),
                    None => "none",
                };
                format!(
                    "{} {} {to}",
                    from.map_or("none", ProposalState::name),
                    input.name()
                )
            })
        })
        .collect();
    assert_eq!(
        rows,
        [
            "none propose proposed",
            "none amend never-proposed",
            "none approve never-proposed",
            "none open never-proposed",
            "none drop never-proposed",
            "none expire never-proposed",
            "proposed propose proposed-already",
            "proposed amend proposed",
            "proposed approve approved",
            "proposed open not-approved",
            "proposed drop dropped",
            "proposed expire expired",
            "approved propose proposed-already",
            "approved amend approved",
            "approved approve approved-already",
            "approved open opened",
            "approved drop dropped",
            "approved expire approved-already",
            "opened propose proposed-already",
            "opened amend opened-already",
            "opened approve opened-already",
            "opened open opened-already",
            "opened drop dropped",
            "opened expire opened-already",
            "dropped propose proposed-already",
            "dropped amend dropped-already",
            "dropped approve dropped-already",
            "dropped open dropped-already",
            "dropped drop dropped-already",
            "dropped expire dropped-already",
            "expired propose proposed-already",
            "expired amend expired-already",
            "expired approve expired-already",
            "expired open expired-already",
            "expired drop expired-already",
            "expired expire expired-already",
        ]
    );
}

#[test]
fn each_refusal_is_refused_with_its_words_and_moves_nothing() -> Result<(), String> {
    use ProposalInput::{Amend, Approve, Drop, Expire, Open, Propose};
    for (before, input, reason, words) in [
        (
            &[][..],
            Amend,
            "proposal_never_proposed",
            "proposal a-slug was never proposed",
        ),
        (
            &[Propose],
            Propose,
            "proposal_proposed_already",
            "proposal a-slug was proposed already; its id is taken for good",
        ),
        (
            &[Propose],
            Open,
            "proposal_not_approved",
            "proposal a-slug is not approved, so no task may open it",
        ),
        (
            &[Propose, Approve],
            Expire,
            "proposal_approved_already",
            "proposal a-slug is approved already",
        ),
        (
            &[Propose, Approve, Open],
            Amend,
            "proposal_opened_already",
            "proposal a-slug is opened already: a task builds it",
        ),
        (
            &[Propose, Drop],
            Amend,
            "proposal_dropped_already",
            "proposal a-slug was dropped",
        ),
        (
            &[Propose, Expire],
            Approve,
            "proposal_expired_already",
            "proposal a-slug has expired",
        ),
    ] {
        let events = before
            .iter()
            .map(|input| line("a-slug", *input))
            .collect::<Result<Vec<_>, _>>()?;
        let mut proposals = Proposals::fold(&events);
        let held = proposals.clone();
        assert_eq!(
            proposals
                .apply(&line("a-slug", input)?)
                .and_then(Result::err)
                .map(|error| (error.class, error.reason.id().to_owned(), error.to_string())),
            Some((Class::Refused, reason.to_owned(), words.to_owned()))
        );
        assert_eq!(proposals, held);
    }
    Ok(())
}

#[test]
fn a_proposal_id_is_a_queued_files_name_without_its_md() -> Result<(), String> {
    for text in [
        "agent-team-t680-review-notes",
        "agent-team-emptied-env-reads-joined-C-as-i",
        "t277-ticket-02",
        "0021_a.b",
        "x",
    ] {
        assert_eq!(id(text)?.as_str(), text);
        assert_eq!(
            serde_json::from_value::<ProposalId>(json!(text)).map_err(|error| error.to_string())?,
            id(text)?
        );
    }
    for text in [
        "",
        "-a",
        ".hidden",
        "..",
        "a b",
        "a/b",
        "a\n",
        "\u{e9}",
        "agent-team-knowledge-graph.md",
    ] {
        assert_eq!(
            ProposalId::new(text).map_err(|error| (error.class, error.reason)),
            Err((
                Class::Refused,
                Reason::from(IdReason::InvalidProposalId(text.to_owned()))
            )),
            "{text}"
        );
    }
    assert_eq!(
        id("a.md"),
        Err("'a.md' is not a proposal id, which is letters, digits, dots, underscores and dashes, starts with a letter or digit and does not end in .md".to_owned())
    );
    Ok(())
}

#[test]
fn a_body_hash_is_the_sha256_of_the_bodys_bytes_in_lowercase_hex() -> Result<(), String> {
    assert_eq!(
        BodyHash::of(b"").as_str(),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    );
    assert_eq!(
        body(BodyHash::of(b"a body\n").as_str())?,
        BodyHash::of(b"a body\n")
    );
    for text in [
        "",
        "e3b0c442",
        "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855",
        "../aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    ] {
        assert_eq!(
            BodyHash::new(text).map_err(|error| (error.class, error.to_string())),
            Err((
                Class::Refused,
                format!("'{text}' is not a body's sha256, which is 64 lowercase hex digits")
            ))
        );
    }
    Ok(())
}

#[test]
fn an_approval_stays_bound_to_the_body_it_was_given_for_when_a_later_amend_changes_it()
-> Result<(), String> {
    let slug = id("a-slug")?;
    let mut proposals = Proposals::new();
    let amended = event(
        "team",
        "proposal-amended",
        &json!({"proposal": "a-slug", "body": SECOND_BODY}),
    )?;
    let approved = event(
        "team",
        "proposal-approved",
        &json!({"proposal": "a-slug", "by": "daniel", "message": {"door": "discord", "id": "12"}}),
    )?;
    for (event, state, held, bound) in [
        (
            proposed("a-slug", "work")?,
            ProposalState::Proposed,
            FIRST_BODY,
            None,
        ),
        (
            line("a-slug", ProposalInput::Amend)?,
            ProposalState::Proposed,
            FIRST_BODY,
            None,
        ),
        (
            approved,
            ProposalState::Approved,
            FIRST_BODY,
            Some(FIRST_BODY),
        ),
        (
            amended,
            ProposalState::Approved,
            SECOND_BODY,
            Some(FIRST_BODY),
        ),
        (
            line("a-slug", ProposalInput::Open)?,
            ProposalState::Opened,
            SECOND_BODY,
            Some(FIRST_BODY),
        ),
    ] {
        assert_eq!(proposals.apply(&event), Some(Ok(state)));
        let proposal = proposals.get(&slug).ok_or("no proposal")?;
        assert_eq!(proposal.state, state);
        assert_eq!(proposal.body, body(held)?);
        assert_eq!(
            proposal
                .approval
                .as_ref()
                .map(|approval| approval.body.as_str()),
            bound
        );
    }
    let approval = proposals
        .get(&slug)
        .and_then(|proposal| proposal.approval.clone())
        .ok_or("no approval")?;
    assert_eq!(approval.by, ProposalApprovedBy::Daniel);
    assert_eq!(
        approval.word.map(|word| word.to_string()),
        Some("proposal-approved/team/12".to_owned())
    );
    Ok(())
}

#[test]
fn an_amend_of_the_kind_turns_the_proposal_into_that_kind() -> Result<(), String> {
    let slug = id("a-rule")?;
    let mut proposals = Proposals::new();
    assert_eq!(
        proposals.apply(&proposed("a-rule", "rule")?),
        Some(Ok(ProposalState::Proposed))
    );
    let summary_only = line("a-rule", ProposalInput::Amend)?;
    assert_eq!(
        proposals.apply(&summary_only),
        Some(Ok(ProposalState::Proposed))
    );
    assert_eq!(
        proposals
            .get(&slug)
            .map(|proposal| (proposal.kind, proposal.ticketed)),
        Some((ProposalKind::Rule, false))
    );
    let ticketed = event(
        "team",
        "proposal-amended",
        &json!({"proposal": "a-rule", "kind": "work", "summary": "Check it in team-close"}),
    )?;
    assert_eq!(
        proposals.apply(&ticketed),
        Some(Ok(ProposalState::Proposed))
    );
    assert_eq!(
        proposals
            .get(&slug)
            .map(|proposal| (proposal.kind, proposal.ticketed)),
        Some((ProposalKind::Work, true))
    );
    Ok(())
}

#[test]
fn an_approval_by_another_than_daniel_holds_no_word() -> Result<(), String> {
    for by in ["coordinator", "rule", "import"] {
        let mut proposals = Proposals::fold(&[proposed("a-slug", "review-notes")?]);
        let approved = event(
            "team",
            "proposal-approved",
            &json!({"proposal": "a-slug", "by": by}),
        )?;
        assert_eq!(
            proposals.apply(&approved),
            Some(Ok(ProposalState::Approved))
        );
        let approval = proposals
            .get(&id("a-slug")?)
            .and_then(|proposal| proposal.approval.clone())
            .ok_or("no approval")?;
        assert_eq!((approval.by.as_str(), approval.word), (by, None));
    }
    Ok(())
}

#[test]
fn the_fold_keeps_each_proposal_in_the_order_proposed_and_passes_over_every_other_line()
-> Result<(), String> {
    let events = [
        proposed("second", "rule")?,
        line("first", ProposalInput::Approve)?,
        proposed("first", "redesign")?,
        event(
            "T7",
            "failed",
            &json!({"reason": "x", "proposal": "second"}),
        )?,
        line("second", ProposalInput::Expire)?,
    ];
    let proposals = Proposals::fold(&events);
    assert_eq!(
        proposals
            .proposals()
            .iter()
            .map(|proposal| format!(
                "{} {} {}",
                proposal.id,
                proposal.kind.as_str(),
                proposal.state.name()
            ))
            .collect::<Vec<_>>(),
        ["second rule expired", "first redesign proposed"]
    );
    assert_eq!(proposals.state(&id("third")?), None);
    Ok(())
}

#[test]
fn an_amend_that_names_a_kind_changes_the_kind_and_one_that_names_none_keeps_it()
-> Result<(), String> {
    let events = [
        proposed("turned", "fact")?,
        event(
            "team",
            "proposal-amended",
            &json!({"proposal": "turned", "kind": "rule"}),
        )?,
        proposed("kept", "redesign")?,
        line("kept", ProposalInput::Amend)?,
    ];
    let proposals = Proposals::fold(&events);
    assert_eq!(
        proposals
            .proposals()
            .iter()
            .map(|proposal| format!("{} {}", proposal.id, proposal.kind.as_str()))
            .collect::<Vec<_>>(),
        ["turned rule", "kept redesign"]
    );
    Ok(())
}

#[test]
fn a_proposals_next_state_is_told_before_its_line_is_written() -> Result<(), String> {
    let slug = id("a-slug")?;
    let proposals = Proposals::fold(&[proposed("a-slug", "work")?]);
    assert_eq!(
        proposals.next(&slug, ProposalInput::Approve),
        Ok(ProposalState::Approved)
    );
    assert_eq!(
        proposals.next(&slug, ProposalInput::Open),
        Err(Error::from(ItemReason::ProposalNotApproved(
            "a-slug".to_owned()
        )))
    );
    assert_eq!(proposals.state(&slug), Some(ProposalState::Proposed));
    Ok(())
}

#[test]
fn readiness_is_the_first_that_holds_of_the_queues_order() {
    use Fact::{Finished, Problem, Taken, Waits};
    use ProposalState::{Approved, Dropped, Expired, Opened, Proposed};
    for (state, facts, want) in [
        (Approved, &[][..], Some(Readiness::Ready)),
        (Approved, &[Waits], Some(Readiness::Waiting)),
        (Approved, &[Waits, Taken], Some(Readiness::Taken)),
        (
            Approved,
            &[Waits, Taken, Problem],
            Some(Readiness::Unranked),
        ),
        (Proposed, &[], Some(Readiness::Waiting)),
        (Proposed, &[Taken], Some(Readiness::Taken)),
        (Proposed, &[Problem], Some(Readiness::Unranked)),
        (Opened, &[], Some(Readiness::Opened)),
        (Opened, &[Waits, Taken], Some(Readiness::Opened)),
        (Opened, &[Finished, Taken], Some(Readiness::Finished)),
        (Opened, &[Finished, Problem], Some(Readiness::Unranked)),
        (Dropped, &[Problem], None),
        (Expired, &[], None),
    ] {
        assert_eq!(readiness(state, facts), want, "{state:?} {facts:?}");
    }
}

#[test]
fn the_rank_is_by_priority_then_waiters_then_size_then_approval_then_id() -> Result<(), String> {
    let rank = |priority, unblocks, size, approved: Option<&str>, proposal| {
        let approved = approved
            .map(Ts::new)
            .transpose()
            .map_err(|error| error.to_string())?;
        Ok::<_, String>(Rank::new(priority, unblocks, size, approved, id(proposal)?))
    };
    let early = Some("2026-12-01T00:00:00Z");
    let late = Some("2026-12-02T00:00:00Z");
    let ordered = [
        rank(1, 0, ProposalSize::Large, late, "z")?,
        rank(2, 3, ProposalSize::Large, None, "y")?,
        rank(2, 1, ProposalSize::Small, late, "x")?,
        rank(2, 1, ProposalSize::Medium, early, "d")?,
        rank(2, 1, ProposalSize::Medium, late, "b")?,
        rank(2, 1, ProposalSize::Medium, late, "c")?,
        rank(2, 1, ProposalSize::Medium, None, "a")?,
        rank(2, 1, ProposalSize::Large, early, "a")?,
        rank(4, 9, ProposalSize::Small, early, "a")?,
    ];
    let mut sorted: Vec<Rank> = ordered.iter().rev().cloned().collect();
    sorted.sort();
    assert_eq!(sorted, ordered);
    Ok(())
}

#[test]
fn the_kinds_and_sizes_are_the_specs() {
    assert_eq!(
        ProposalKind::CHOICES,
        ["work", "review-notes", "redesign", "fact", "rule"]
    );
    assert_eq!(ProposalSize::CHOICES, ["S", "M", "L"]);
    for name in ProposalSize::CHOICES {
        assert_eq!(
            ProposalSize::from_name(name).map(ProposalSize::as_str),
            Some(*name)
        );
    }
    assert_eq!(ProposalSize::from_name("XL"), None);
    assert_eq!(
        ProposalApprovedBy::CHOICES,
        ["daniel", "coordinator", "rule", "import"]
    );
}

proptest! {
    #[test]
    fn the_machine_moves_only_along_its_table(
        steps in prop::collection::vec((0..3usize, 0..6usize), 0..80),
    ) {
        let slugs = ["one", "two", "three"];
        let mut proposals = Proposals::new();
        let mut model: Vec<Option<ProposalState>> = vec![None; slugs.len()];
        for (which, input) in steps {
            let input = ProposalInput::ALL[input];
            let slug = id(slugs[which]).map_err(TestCaseError::fail)?;
            let row = TABLE.iter().find(|row| row.from == model[which] && row.input == input);
            let Some(row) = row else {
                return Err(TestCaseError::fail("no row"));
            };
            let event = line(slugs[which], input).map_err(TestCaseError::fail)?;
            let want = row.to.map_err(|refusal| refusal.error(&slug));
            prop_assert_eq!(proposals.next(&slug, input), want.clone());
            prop_assert_eq!(proposals.apply(&event), Some(want.clone()));
            if let Ok(state) = want {
                model[which] = Some(state);
            }
            for (slug, state) in slugs.iter().zip(&model) {
                let slug = id(slug).map_err(TestCaseError::fail)?;
                prop_assert_eq!(proposals.state(&slug), *state);
            }
        }
    }
}
