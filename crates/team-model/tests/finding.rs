#![cfg(test)]

use proptest::prelude::*;
use serde_json::{Value, json};
use team_model::error::{Class, Error, IdReason, ItemReason, Reason};
use team_model::event::{Event, EventKind, FindingFate, FindingNote, Recorded};
use team_model::finding::{
    FindingInput, FindingRefusal, FindingState, Findings, TABLE, transition,
};
use team_model::ids::{FindingId, ProposalId, TaskId, Ts};

const REVIEW: &str = "2026-12-10T09:30:00Z";

fn froms() -> Vec<Option<FindingState>> {
    std::iter::once(None)
        .chain(FindingState::ALL.iter().copied().map(Some))
        .collect()
}

fn id(text: &str) -> Result<FindingId, String> {
    FindingId::new(text).map_err(|error| error.to_string())
}

fn event(ts: &str, kind: &str, fields: &Value) -> Result<Event, String> {
    Ok(Event {
        ts: Ts::new(ts).map_err(|error| error.to_string())?,
        task: TaskId::new("T7").map_err(|error| error.to_string())?,
        writer: Recorded::NotRecorded,
        kind: EventKind::read(kind, fields).map_err(|error| error.to_string())?,
    })
}

fn line(number: u64, input: FindingInput) -> Result<Event, String> {
    let finding = format!("T7/{REVIEW}/{number}");
    let later = "2026-12-11T10:00:00Z";
    match input {
        FindingInput::Record => event(
            later,
            "finding-recorded",
            &json!({"finding": finding, "proposal": "notes", "note": "change", "design": false}),
        ),
        FindingInput::Keep => event(
            later,
            "finding-triaged",
            &json!({"finding": finding, "fate": "patch", "proposal": "batch"}),
        ),
        FindingInput::LetGo => event(
            later,
            "finding-triaged",
            &json!({"finding": finding, "fate": "drop"}),
        ),
        FindingInput::Expire => event(later, "finding-expired", &json!({"finding": finding})),
        FindingInput::SendBack => review(REVIEW, &json!([number])),
    }
}

fn review(ts: &str, sent_back: &Value) -> Result<Event, String> {
    event(
        ts,
        "review",
        &json!({"url": "https://github.com/o/r/pull/1", "verdict": "findings",
                "head": "0123456789abcdef0123456789abcdef01234567", "sent_back": sent_back}),
    )
}

#[test]
fn the_table_has_one_row_for_each_state_and_input_and_names_every_state_input_and_refusal() {
    assert_eq!(TABLE.len(), froms().len() * FindingInput::ALL.len());
    for from in froms() {
        for input in FindingInput::ALL {
            let rows = TABLE
                .iter()
                .filter(|row| row.from == from && row.input == *input)
                .count();
            assert_eq!(rows, 1, "{from:?} {input:?}");
        }
    }
    for state in FindingState::ALL {
        assert!(TABLE.iter().any(|row| row.to == Ok(*state)), "{state:?}");
        assert_eq!(FindingState::from_name(state.name()), Some(*state));
    }
    for refusal in FindingRefusal::ALL {
        assert!(
            TABLE.iter().any(|row| row.to == Err(*refusal)),
            "{refusal:?}"
        );
        assert_eq!(FindingRefusal::from_name(refusal.name()), Some(*refusal));
    }
    for input in FindingInput::ALL {
        assert_eq!(FindingInput::from_name(input.name()), Some(*input));
    }
}

#[test]
fn each_transition_of_the_finding_machine_is_the_specs() {
    let rows: Vec<String> = froms()
        .into_iter()
        .flat_map(|from| {
            FindingInput::ALL.iter().map(move |input| {
                let to = match transition(from, *input) {
                    Some(Ok(state)) => state.name(),
                    Some(Err(refusal)) => refusal.name(),
                    None => "none",
                };
                format!(
                    "{} {} {to}",
                    from.map_or("none", FindingState::name),
                    input.name()
                )
            })
        })
        .collect();
    assert_eq!(
        rows,
        [
            "none record pending",
            "none keep never-recorded",
            "none let-go never-recorded",
            "none expire never-recorded",
            "none send-back sent-back",
            "pending record recorded-already",
            "pending keep kept",
            "pending let-go let-go",
            "pending expire expired",
            "pending send-back recorded-already",
            "kept record recorded-already",
            "kept keep triaged-already",
            "kept let-go triaged-already",
            "kept expire triaged-already",
            "kept send-back recorded-already",
            "let-go record recorded-already",
            "let-go keep triaged-already",
            "let-go let-go triaged-already",
            "let-go expire triaged-already",
            "let-go send-back recorded-already",
            "expired record recorded-already",
            "expired keep expired-already",
            "expired let-go expired-already",
            "expired expire expired-already",
            "expired send-back recorded-already",
            "sent-back record went-back",
            "sent-back keep went-back",
            "sent-back let-go went-back",
            "sent-back expire went-back",
            "sent-back send-back went-back",
        ]
    );
}

#[test]
fn each_refusal_is_refused_with_its_words_and_moves_nothing() -> Result<(), String> {
    use FindingInput::{Expire, Keep, LetGo, Record, SendBack};
    for (before, input, reason, words) in [
        (
            &[][..],
            Keep,
            "finding_never_recorded",
            "finding T7/2026-12-10T09:30:00Z/3 was never recorded",
        ),
        (
            &[Record],
            Record,
            "finding_recorded_already",
            "finding T7/2026-12-10T09:30:00Z/3 is recorded already",
        ),
        (
            &[Record, Keep],
            LetGo,
            "finding_triaged_already",
            "finding T7/2026-12-10T09:30:00Z/3 has its fate already",
        ),
        (
            &[Record, Expire],
            Keep,
            "finding_expired_already",
            "finding T7/2026-12-10T09:30:00Z/3 has expired",
        ),
        (
            &[SendBack],
            Record,
            "finding_went_back",
            "finding T7/2026-12-10T09:30:00Z/3 was sent back to the builder, so it waits on no triage",
        ),
    ] {
        let events = before
            .iter()
            .map(|input| line(3, *input))
            .collect::<Result<Vec<_>, _>>()?;
        let mut findings = Findings::fold(&events);
        let held = findings.clone();
        let refused: Vec<(Class, String, String)> = findings
            .apply(&line(3, input)?)
            .into_iter()
            .filter_map(|(_, outcome)| outcome.err())
            .map(|error| (error.class, error.reason.id().to_owned(), error.to_string()))
            .collect();
        assert_eq!(
            refused,
            [(Class::Refused, reason.to_owned(), words.to_owned())]
        );
        assert_eq!(findings, held);
    }
    Ok(())
}

#[test]
fn a_finding_id_is_its_task_its_reviews_time_and_its_number() -> Result<(), String> {
    let task = TaskId::new("T680").map_err(|error| error.to_string())?;
    let at = Ts::new(REVIEW).map_err(|error| error.to_string())?;
    let finding = FindingId::of(&task, &at, 12).map_err(|error| error.to_string())?;
    assert_eq!(finding.as_str(), "T680/2026-12-10T09:30:00Z/12");
    assert_eq!(finding, id("T680/2026-12-10T09:30:00Z/12")?);
    assert_eq!(
        serde_json::from_value::<FindingId>(json!(finding.as_str()))
            .map_err(|error| error.to_string())?,
        finding
    );
    for text in [
        "",
        "T680",
        "T680/2026-12-10T09:30:00Z",
        "T680/2026-12-10T09:30:00Z/",
        "T680/2026-12-10T09:30:00Z/0",
        "T680/2026-12-10T09:30:00Z/01",
        "T680/2026-12-10T09:30:00Z/3a",
        "T680/2026-12-10T09:30:00Z/3/4",
        "T680/2026-12-10/3",
        "T0/2026-12-10T09:30:00Z/3",
        "team/2026-12-10T09:30:00Z/3",
    ] {
        assert_eq!(
            FindingId::new(text).map_err(|error| (error.class, error.reason)),
            Err((
                Class::Refused,
                Reason::from(IdReason::InvalidFindingId(text.to_owned()))
            )),
            "{text}"
        );
    }
    assert!(FindingId::of(&TaskId::team(), &at, 1).is_err());
    assert_eq!(
        id("T680"),
        Err(
            "'T680' is not a finding id, which looks like <task>/<its review's time>/<its number>"
                .to_owned()
        )
    );
    Ok(())
}

#[test]
fn a_kept_finding_moves_into_the_proposal_its_triage_names_and_any_other_stays_in_its_own()
-> Result<(), String> {
    for (fate, named, state, held) in [
        ("patch", Some("batch"), FindingState::Kept, "batch"),
        ("design", Some("redesign"), FindingState::Kept, "redesign"),
        ("patch", None, FindingState::Kept, "notes"),
        ("drop", None, FindingState::LetGo, "notes"),
    ] {
        let mut findings = Findings::fold(&[line(3, FindingInput::Record)?]);
        let mut fields = json!({"finding": format!("T7/{REVIEW}/3"), "fate": fate});
        if let Some(named) = named {
            fields["proposal"] = json!(named);
        }
        let outcomes = findings.apply(&event("2026-12-11T10:00:00Z", "finding-triaged", &fields)?);
        assert_eq!(outcomes, [(id(&format!("T7/{REVIEW}/3"))?, Ok(state))]);
        let finding = findings
            .get(&id(&format!("T7/{REVIEW}/3"))?)
            .ok_or("no finding")?;
        assert_eq!(finding.state, state);
        assert_eq!(
            finding.proposal.as_ref().map(ProposalId::as_str),
            Some(held)
        );
    }
    Ok(())
}

#[test]
fn a_review_sends_back_each_finding_it_names_and_a_recorded_one_keeps_its_state()
-> Result<(), String> {
    let events = [
        line(2, FindingInput::Record)?,
        review(REVIEW, &json!([1, 2]))?,
        review("2026-12-11T09:30:00Z", &json!([]))?,
        line(3, FindingInput::Record)?,
        line(3, FindingInput::Expire)?,
        event(
            "2026-12-11T10:00:00Z",
            "failed",
            &json!({"reason": "T7/2026-12-10T09:30:00Z/9"}),
        )?,
    ];
    let findings = Findings::fold(&events);
    assert_eq!(
        findings
            .findings()
            .iter()
            .map(|finding| format!(
                "{} {} {}",
                finding.id,
                finding.state.name(),
                finding.proposal.as_ref().map_or("-", ProposalId::as_str)
            ))
            .collect::<Vec<_>>(),
        [
            "T7/2026-12-10T09:30:00Z/2 pending notes",
            "T7/2026-12-10T09:30:00Z/1 sent-back -",
            "T7/2026-12-10T09:30:00Z/3 expired notes",
        ]
    );
    Ok(())
}

#[test]
fn a_findings_next_state_is_told_before_its_line_is_written() -> Result<(), String> {
    let finding = id(&format!("T7/{REVIEW}/3"))?;
    let findings = Findings::fold(&[line(3, FindingInput::Record)?]);
    assert_eq!(
        findings.next(&finding, FindingInput::Keep),
        Ok(FindingState::Kept)
    );
    assert_eq!(
        findings.next(&id(&format!("T7/{REVIEW}/4"))?, FindingInput::Expire),
        Err(Error::from(ItemReason::FindingNeverRecorded(format!(
            "T7/{REVIEW}/4"
        ))))
    );
    assert_eq!(findings.state(&finding), Some(FindingState::Pending));
    Ok(())
}

#[test]
fn the_notes_and_fates_are_the_specs() {
    assert_eq!(FindingNote::CHOICES, ["change", "before"]);
    assert_eq!(FindingFate::CHOICES, ["patch", "design", "drop"]);
}

proptest! {
    #[test]
    fn the_machine_moves_only_along_its_table(
        steps in prop::collection::vec((1..4u64, 0..5usize), 0..80),
    ) {
        let mut findings = Findings::new();
        let mut model: Vec<Option<FindingState>> = vec![None; 3];
        for (number, input) in steps {
            let which = usize::try_from(number - 1).unwrap_or_default();
            let input = FindingInput::ALL[input];
            let finding = id(&format!("T7/{REVIEW}/{number}")).map_err(TestCaseError::fail)?;
            let Some(row) = TABLE.iter().find(|row| row.from == model[which] && row.input == input)
            else {
                return Err(TestCaseError::fail("no row"));
            };
            let event = line(number, input).map_err(TestCaseError::fail)?;
            let want = row.to.map_err(|refusal| refusal.error(&finding));
            prop_assert_eq!(findings.next(&finding, input), want.clone());
            prop_assert_eq!(findings.apply(&event), [(finding, want.clone())]);
            if let Ok(state) = want {
                model[which] = Some(state);
            }
            for (number, state) in (1u64..).zip(&model) {
                let finding = id(&format!("T7/{REVIEW}/{number}")).map_err(TestCaseError::fail)?;
                prop_assert_eq!(findings.state(&finding), *state);
            }
        }
    }
}
