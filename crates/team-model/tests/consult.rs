#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

use team_model::consult::{
    Attachment, Checked, Citation, Cited, Consulted, Judgement, Label, Margin, Mode, Outcome,
    Packet, PlanFile, Purpose, Record, RecordFields, Request, Stronger, Subject, Verdict, check,
    is_plan_ask, resolve_ref,
};
use team_model::ids::{BodyHash, TaskId, Ts};

const CHOOSE_TWO: &str = "Mode: choose\n\nQuestion: Which store holds the records?\nOptions:\nA. The team home\nB. The code checkout\n\nEvidence:\nE1. \"records live in the team home\" - CLAUDE.md\n\nReasoning:\nThe records are private.\n";

const CHOOSE_FIVE: &str = "Mode: choose\nTask: T830\nQuestion: Which name?\nOptions:\nA. alpha\nB. beta\nC. gamma\nD. delta\nE. epsilon\n";

const AUDIT: &str = "Mode: audit\nTask: T830\nClaim: The plan covers every story\nNegation: The plan leaves a story out\nEvidence:\nE1. \"story 4\" - spec.md\nReasoning:\nNone.\n";

const AUDIT_NO_TASK: &str =
    "\n\nMode: audit\nClaim: The ledger is append only\nNegation: The ledger is rewritten\n";

fn packet(text: &str) -> Result<Packet, String> {
    Packet::parse(text).map_err(|refusal| refusal.to_string())
}

fn refusal_of_packet(text: &str) -> String {
    match Packet::parse(text) {
        Ok(_) => String::from("accepted"),
        Err(refusal) => refusal.to_string(),
    }
}

fn verdict_of(packet_text: &str, answer: &str) -> Result<Verdict, String> {
    let packet = packet(packet_text)?;
    Verdict::parse(answer, &packet).map_err(|refusal| refusal.to_string())
}

fn refusal_of_verdict(packet_text: &str, answer: &str) -> Result<String, String> {
    let packet = packet(packet_text)?;
    Ok(match Verdict::parse(answer, &packet) {
        Ok(_) => String::from("accepted"),
        Err(refusal) => refusal.to_string(),
    })
}

fn choose_answer(ranking: &str, margin: &str) -> String {
    format!(
        "My reading.\n\n```verdict\nranking: {ranking}\nmargin: {margin}\nreason: the first is simpler\nweakest: the evidence is one quote\n```\n"
    )
}

fn audit_answer(stronger: &str) -> String {
    format!(
        "```verdict\nstronger: {stronger}\nreason: the quote supports it\nweakest: one source only\n```\n"
    )
}

fn task(text: &str) -> Result<TaskId, String> {
    TaskId::new(text).map_err(|error| error.to_string())
}

fn ts(text: &str) -> Result<Ts, String> {
    Ts::new(text).map_err(|error| error.to_string())
}

fn fields() -> Result<RecordFields, String> {
    Ok(RecordFields {
        task: Some(task("T830")?),
        session: String::from("0a1b2c3d"),
        role: Some(String::from("coordinator")),
        model: Some(String::from("claude-opus-5-5")),
        recorded: ts("2026-12-15T10:20:30Z")?,
    })
}

fn record(packet_text: &str, answer: &str) -> Result<Record, String> {
    Record::new(fields()?, packet_text, answer).map_err(|refusal| refusal.to_string())
}

#[test]
fn a_choose_packet_with_two_options_and_no_task_parses() -> Result<(), String> {
    let packet = packet(CHOOSE_TWO)?;
    assert_eq!(packet.mode(), Mode::Choose);
    assert_eq!(packet.task(), None);
    assert_eq!(packet.text(), CHOOSE_TWO);
    assert_eq!(
        packet.subject(),
        &Subject::Choose {
            question: String::from("Which store holds the records?"),
            options: vec![
                String::from("The team home"),
                String::from("The code checkout")
            ],
        }
    );
    assert_eq!(
        packet.labels(),
        vec![Label::Option('A'), Label::Option('B')]
    );
    Ok(())
}

#[test]
fn a_choose_packet_with_five_options_and_a_task_parses() -> Result<(), String> {
    let packet = packet(CHOOSE_FIVE)?;
    assert_eq!(packet.mode(), Mode::Choose);
    assert_eq!(packet.task(), Some(&task("T830")?));
    assert_eq!(
        packet.subject(),
        &Subject::Choose {
            question: String::from("Which name?"),
            options: ["alpha", "beta", "gamma", "delta", "epsilon"]
                .iter()
                .map(|text| String::from(*text))
                .collect(),
        }
    );
    assert_eq!(
        packet.labels(),
        ['A', 'B', 'C', 'D', 'E'].map(Label::Option).to_vec()
    );
    Ok(())
}

#[test]
fn an_audit_packet_with_a_task_parses() -> Result<(), String> {
    let packet = packet(AUDIT)?;
    assert_eq!(packet.mode(), Mode::Audit);
    assert_eq!(packet.task(), Some(&task("T830")?));
    assert_eq!(
        packet.subject(),
        &Subject::Audit {
            claim: String::from("The plan covers every story"),
            negation: String::from("The plan leaves a story out"),
        }
    );
    assert_eq!(packet.labels(), vec![Label::Claim, Label::Negation]);
    Ok(())
}

#[test]
fn an_audit_packet_with_no_task_and_leading_blank_lines_parses() -> Result<(), String> {
    let packet = packet(AUDIT_NO_TASK)?;
    assert_eq!(packet.mode(), Mode::Audit);
    assert_eq!(packet.task(), None);
    assert_eq!(packet.text(), AUDIT_NO_TASK);
    Ok(())
}

#[test]
fn a_packet_without_a_mode_line_is_refused() {
    assert_eq!(
        refusal_of_packet("Question: Which?\nOptions:\nA. one\nB. two\n"),
        "not a consult packet: the first line is not Mode: choose, Mode: audit or Mode: classify"
    );
    assert_eq!(
        refusal_of_packet(""),
        "not a consult packet: the first line is not Mode: choose, Mode: audit or Mode: classify"
    );
    assert_eq!(
        refusal_of_packet("Mode: review\nQuestion: Which?\n"),
        "not a consult packet: the first line is not Mode: choose, Mode: audit or Mode: classify"
    );
}

#[test]
fn a_packet_with_a_task_that_is_not_a_task_id_is_refused() {
    assert_eq!(
        refusal_of_packet("Mode: audit\nTask: soon\nClaim: a\nNegation: b\n"),
        "not a consult packet: Task: soon is not T<n>"
    );
    assert_eq!(
        refusal_of_packet("Mode: audit\nTask: team\nClaim: a\nNegation: b\n"),
        "not a consult packet: Task: team is not T<n>"
    );
}

#[test]
fn a_choose_packet_without_a_question_is_refused() {
    assert_eq!(
        refusal_of_packet("Mode: choose\nOptions:\nA. one\nB. two\n"),
        "not a consult packet: no Question: line"
    );
    assert_eq!(
        refusal_of_packet("Mode: choose\nQuestion:   \nOptions:\nA. one\nB. two\n"),
        "not a consult packet: no Question: line"
    );
}

#[test]
fn a_choose_packet_without_an_options_line_is_refused() {
    assert_eq!(
        refusal_of_packet("Mode: choose\nQuestion: Which?\nA. one\nB. two\n"),
        "not a consult packet: no Options: line"
    );
}

#[test]
fn a_choose_packet_with_fewer_than_two_options_is_refused() {
    assert_eq!(
        refusal_of_packet("Mode: choose\nQuestion: Which?\nOptions:\nA. one\n"),
        "not a consult packet: Options: needs two or more options"
    );
    assert_eq!(
        refusal_of_packet("Mode: choose\nQuestion: Which?\nOptions:\n\nEvidence:\n"),
        "not a consult packet: Options: needs two or more options"
    );
}

#[test]
fn a_choose_packet_with_options_out_of_order_or_repeated_is_refused() {
    let message =
        "not a consult packet: the options are not lettered A, B, ... in order, once each";
    assert_eq!(
        refusal_of_packet("Mode: choose\nQuestion: Which?\nOptions:\nA. one\nC. two\n"),
        message
    );
    assert_eq!(
        refusal_of_packet("Mode: choose\nQuestion: Which?\nOptions:\nB. one\nA. two\n"),
        message
    );
    assert_eq!(
        refusal_of_packet("Mode: choose\nQuestion: Which?\nOptions:\nA. one\nA. two\n"),
        message
    );
}

#[test]
fn an_audit_packet_without_a_claim_or_a_negation_is_refused() {
    assert_eq!(
        refusal_of_packet("Mode: audit\nNegation: b\n"),
        "not a consult packet: no Claim: line"
    );
    assert_eq!(
        refusal_of_packet("Mode: audit\nClaim: a\n"),
        "not a consult packet: no Negation: line"
    );
    assert_eq!(
        refusal_of_packet("Mode: audit\n"),
        "not a consult packet: no Claim: line"
    );
}

#[test]
fn a_choose_verdict_reads_its_four_keys() -> Result<(), String> {
    let verdict = verdict_of(CHOOSE_TWO, &choose_answer("B, A", "clear"))?;
    assert_eq!(
        verdict.judgement(),
        &Judgement::Choose {
            ranking: vec!['B', 'A'],
            margin: Margin::Clear,
        }
    );
    assert_eq!(verdict.reason(), "the first is simpler");
    assert_eq!(verdict.weakest(), "the evidence is one quote");
    assert_eq!(verdict.text(), choose_answer("B, A", "clear"));
    let close = verdict_of(CHOOSE_TWO, &choose_answer("A,B", "close"))?;
    assert_eq!(
        close.judgement(),
        &Judgement::Choose {
            ranking: vec!['A', 'B'],
            margin: Margin::Close,
        }
    );
    Ok(())
}

#[test]
fn a_choose_verdict_ranks_five_options() -> Result<(), String> {
    let verdict = verdict_of(CHOOSE_FIVE, &choose_answer("C, E, A, D, B", "clear"))?;
    assert_eq!(
        verdict.judgement(),
        &Judgement::Choose {
            ranking: vec!['C', 'E', 'A', 'D', 'B'],
            margin: Margin::Clear,
        }
    );
    Ok(())
}

#[test]
fn an_audit_verdict_reads_each_stronger_value() -> Result<(), String> {
    for (word, stronger) in [
        ("claim", Stronger::Claim),
        ("negation", Stronger::Negation),
        ("neither", Stronger::Neither),
    ] {
        let verdict = verdict_of(AUDIT, &audit_answer(word))?;
        assert_eq!(verdict.judgement(), &Judgement::Audit { stronger });
        assert_eq!(verdict.reason(), "the quote supports it");
        assert_eq!(verdict.weakest(), "one source only");
    }
    Ok(())
}

#[test]
fn the_last_verdict_block_wins_over_an_earlier_one() -> Result<(), String> {
    let answer = format!(
        "{}\nOn reflection:\n\n{}",
        choose_answer("A, B", "clear"),
        choose_answer("B, A", "close")
    );
    let verdict = verdict_of(CHOOSE_TWO, &answer)?;
    assert_eq!(
        verdict.judgement(),
        &Judgement::Choose {
            ranking: vec!['B', 'A'],
            margin: Margin::Close,
        }
    );
    assert_eq!(verdict.text(), answer);
    Ok(())
}

#[test]
fn a_verdict_inside_another_fenced_block_is_not_a_verdict_block() -> Result<(), String> {
    let answer = format!(
        "{}\n```text\n```verdict\nranking: A, B\n```\n",
        choose_answer("B, A", "clear")
    );
    let verdict = verdict_of(CHOOSE_TWO, &answer)?;
    assert_eq!(
        verdict.judgement(),
        &Judgement::Choose {
            ranking: vec!['B', 'A'],
            margin: Margin::Clear,
        }
    );
    Ok(())
}

#[test]
fn a_repeated_key_in_the_last_block_takes_its_last_value() -> Result<(), String> {
    let answer = "```verdict\nstronger: claim\nstronger: negation\nreason: r\nweakest: w\n```\n";
    let verdict = verdict_of(AUDIT, answer)?;
    assert_eq!(
        verdict.judgement(),
        &Judgement::Audit {
            stronger: Stronger::Negation
        }
    );
    Ok(())
}

#[test]
fn an_answer_with_no_verdict_block_is_refused() -> Result<(), String> {
    for answer in [
        "",
        "B is better.\n",
        "```text\nranking: A, B\n```\n",
        "```json\n{\"ranking\": \"A, B\"}\n```\n",
    ] {
        assert_eq!(
            refusal_of_verdict(CHOOSE_TWO, answer)?,
            "no readable verdict: no fenced block with the info string verdict"
        );
    }
    Ok(())
}

#[test]
fn a_verdict_block_that_never_closes_is_refused() -> Result<(), String> {
    assert_eq!(
        refusal_of_verdict(
            AUDIT,
            "```verdict\nstronger: claim\nreason: r\nweakest: w\n"
        )?,
        "no readable verdict: the last verdict block is not closed"
    );
    let later_unclosed = format!("{}\n```verdict\nstronger: neither\n", audit_answer("claim"));
    assert_eq!(
        refusal_of_verdict(AUDIT, &later_unclosed)?,
        "no readable verdict: the last verdict block is not closed"
    );
    Ok(())
}

#[test]
fn a_verdict_missing_a_key_is_refused() -> Result<(), String> {
    let cases = [
        (
            CHOOSE_TWO,
            "```verdict\nmargin: clear\nreason: r\nweakest: w\n```\n",
            "no ranking: line",
        ),
        (
            CHOOSE_TWO,
            "```verdict\nranking: A, B\nreason: r\nweakest: w\n```\n",
            "no margin: line",
        ),
        (
            CHOOSE_TWO,
            "```verdict\nranking: A, B\nmargin: clear\nweakest: w\n```\n",
            "no reason: line",
        ),
        (
            CHOOSE_TWO,
            "```verdict\nranking: A, B\nmargin: clear\nreason: r\n```\n",
            "no weakest: line",
        ),
        (
            AUDIT,
            "```verdict\nreason: r\nweakest: w\n```\n",
            "no stronger: line",
        ),
        (
            AUDIT,
            "```verdict\nstronger: claim\nweakest: w\n```\n",
            "no reason: line",
        ),
        (
            AUDIT,
            "```verdict\nstronger: claim\nreason: r\nweakest:   \n```\n",
            "no weakest: line",
        ),
    ];
    for (packet_text, answer, why) in cases {
        assert_eq!(
            refusal_of_verdict(packet_text, answer)?,
            format!("no readable verdict: {why}")
        );
    }
    Ok(())
}

#[test]
fn a_verdict_value_outside_its_set_is_refused() -> Result<(), String> {
    assert_eq!(
        refusal_of_verdict(CHOOSE_TWO, &choose_answer("A, B", "wide"))?,
        "no readable verdict: margin: wide is not clear or close"
    );
    assert_eq!(
        refusal_of_verdict(AUDIT, &audit_answer("both"))?,
        "no readable verdict: stronger: both is not claim, negation or neither"
    );
    assert_eq!(
        refusal_of_verdict(AUDIT, &audit_answer("Claim"))?,
        "no readable verdict: stronger: Claim is not claim, negation or neither"
    );
    Ok(())
}

#[test]
fn a_verdict_of_the_other_mode_is_refused() -> Result<(), String> {
    assert_eq!(
        refusal_of_verdict(CHOOSE_TWO, &audit_answer("claim"))?,
        "no readable verdict: the verdict is an audit's but the packet's mode is choose"
    );
    assert_eq!(
        refusal_of_verdict(AUDIT, &choose_answer("A, B", "clear"))?,
        "no readable verdict: the verdict is a choose's but the packet's mode is audit"
    );
    Ok(())
}

#[test]
fn a_ranking_that_is_not_the_packets_labels_each_once_is_refused() -> Result<(), String> {
    assert_eq!(
        refusal_of_verdict(CHOOSE_FIVE, &choose_answer("A, B, C", "clear"))?,
        "no readable verdict: ranking misses option D"
    );
    assert_eq!(
        refusal_of_verdict(CHOOSE_FIVE, &choose_answer("A, B, B, C, D, E", "clear"))?,
        "no readable verdict: ranking repeats option B"
    );
    assert_eq!(
        refusal_of_verdict(CHOOSE_TWO, &choose_answer("A, B, C", "clear"))?,
        "no readable verdict: ranking adds C, which is not an option"
    );
    assert_eq!(
        refusal_of_verdict(CHOOSE_TWO, &choose_answer("a, B", "clear"))?,
        "no readable verdict: ranking adds a, which is not an option"
    );
    assert_eq!(
        refusal_of_verdict(CHOOSE_TWO, &choose_answer("A,, B", "clear"))?,
        "no readable verdict: ranking adds , which is not an option"
    );
    Ok(())
}

#[test]
fn a_label_is_read_against_the_packet() -> Result<(), String> {
    let choose = packet(CHOOSE_TWO)?;
    let audit = packet(AUDIT)?;
    assert_eq!(Label::parse("B", &choose), Ok(Label::Option('B')));
    assert_eq!(Label::parse("claim", &audit), Ok(Label::Claim));
    assert_eq!(Label::parse("negation", &audit), Ok(Label::Negation));
    for (text, packet) in [
        ("C", &choose),
        ("claim", &choose),
        ("A", &audit),
        ("Claim", &audit),
        ("", &audit),
    ] {
        let refusal = Label::parse(text, packet)
            .err()
            .ok_or_else(|| format!("{text} was accepted"))?;
        let expected = match packet.mode() {
            Mode::Choose => format!("label {text} is not one of A, B"),
            Mode::Audit => format!("label {text} is not one of claim, negation"),
            Mode::Classify => return Err("a classifier's packet here".to_owned()),
        };
        assert_eq!(refusal.to_string(), expected);
    }
    assert_eq!(Label::Option('A').to_string(), "A");
    assert_eq!(Label::Claim.to_string(), "claim");
    assert_eq!(Label::Negation.to_string(), "negation");
    Ok(())
}

fn outcome(packet_text: &str, answer: &str, label: &str) -> Result<Outcome, String> {
    let packet = packet(packet_text)?;
    let verdict = Verdict::parse(answer, &packet).map_err(|refusal| refusal.to_string())?;
    let label = Label::parse(label, &packet).map_err(|refusal| refusal.to_string())?;
    verdict
        .outcome(&label)
        .map_err(|refusal| refusal.to_string())
}

#[test]
fn a_clear_choose_verdict_holds_for_its_first_label() -> Result<(), String> {
    assert_eq!(
        outcome(CHOOSE_FIVE, &choose_answer("C, E, A, D, B", "clear"), "C")?,
        Outcome::Holds
    );
    Ok(())
}

#[test]
fn a_clear_choose_verdict_is_reversed_for_any_other_label() -> Result<(), String> {
    for label in ["A", "B", "D", "E"] {
        assert_eq!(
            outcome(CHOOSE_FIVE, &choose_answer("C, E, A, D, B", "clear"), label)?,
            Outcome::Reversed
        );
    }
    Ok(())
}

#[test]
fn a_close_choose_verdict_is_split_for_every_label() -> Result<(), String> {
    for label in ["A", "B", "C", "D", "E"] {
        assert_eq!(
            outcome(CHOOSE_FIVE, &choose_answer("C, E, A, D, B", "close"), label)?,
            Outcome::Split
        );
    }
    Ok(())
}

#[test]
fn an_audit_verdict_holds_when_the_stronger_side_is_the_label() -> Result<(), String> {
    assert_eq!(
        outcome(AUDIT, &audit_answer("claim"), "claim")?,
        Outcome::Holds
    );
    assert_eq!(
        outcome(AUDIT, &audit_answer("negation"), "negation")?,
        Outcome::Holds
    );
    Ok(())
}

#[test]
fn an_audit_verdict_is_reversed_when_the_other_side_is_stronger() -> Result<(), String> {
    assert_eq!(
        outcome(AUDIT, &audit_answer("claim"), "negation")?,
        Outcome::Reversed
    );
    assert_eq!(
        outcome(AUDIT, &audit_answer("negation"), "claim")?,
        Outcome::Reversed
    );
    Ok(())
}

#[test]
fn an_audit_verdict_of_neither_is_split_for_both_labels() -> Result<(), String> {
    assert_eq!(
        outcome(AUDIT, &audit_answer("neither"), "claim")?,
        Outcome::Split
    );
    assert_eq!(
        outcome(AUDIT, &audit_answer("neither"), "negation")?,
        Outcome::Split
    );
    Ok(())
}

#[test]
fn a_label_of_the_other_mode_has_no_outcome() -> Result<(), String> {
    let choose = packet(CHOOSE_TWO)?;
    let verdict = Verdict::parse(&choose_answer("A, B", "clear"), &choose)
        .map_err(|refusal| refusal.to_string())?;
    assert_eq!(
        verdict
            .outcome(&Label::Claim)
            .map_err(|refusal| refusal.to_string()),
        Err(String::from(
            "label claim is not one of the verdict's labels"
        ))
    );
    let audit = packet(AUDIT)?;
    let verdict =
        Verdict::parse(&audit_answer("claim"), &audit).map_err(|refusal| refusal.to_string())?;
    assert_eq!(
        verdict
            .outcome(&Label::Option('A'))
            .map_err(|refusal| refusal.to_string()),
        Err(String::from("label A is not one of the verdict's labels"))
    );
    assert_eq!(Outcome::Holds.as_str(), "holds");
    assert_eq!(Outcome::Split.as_str(), "split");
    assert_eq!(Outcome::Reversed.as_str(), "reversed");
    Ok(())
}

#[test]
fn a_record_renders_the_heading_the_fields_the_packet_and_the_verdict() -> Result<(), String> {
    let answer = choose_answer("B, A", "clear");
    let record = record(CHOOSE_TWO, &answer)?;
    let expected = format!(
        "# Consult\n\nMode: choose\nTask: T830\nSession: 0a1b2c3d\nRole: coordinator\nModel: claude-opus-5-5\nRecorded: 2026-12-15T10:20:30Z\n\n## Packet\n\n{CHOOSE_TWO}\n\n## Verdict\n\n{answer}\n"
    );
    assert_eq!(record.render(), expected);
    Ok(())
}

#[test]
fn a_record_with_no_task_role_or_model_renders_none_none_and_unknown() -> Result<(), String> {
    let fields = RecordFields {
        task: None,
        role: None,
        model: None,
        ..fields()?
    };
    let record = Record::new(fields, AUDIT_NO_TASK, &audit_answer("neither"))
        .map_err(|refusal| refusal.to_string())?;
    let text = record.render();
    assert!(text.contains("\nMode: audit\nTask: none\nSession: 0a1b2c3d\nRole: none\nModel: unknown\nRecorded: 2026-12-15T10:20:30Z\n"));
    let back = Record::parse(&text).map_err(|refusal| refusal.to_string())?;
    assert_eq!(back, record);
    Ok(())
}

#[test]
fn a_record_rendered_and_parsed_back_gives_the_same_fields_packet_and_verdict() -> Result<(), String>
{
    let cases = [
        (CHOOSE_TWO, choose_answer("B, A", "clear")),
        (CHOOSE_FIVE, choose_answer("C, E, A, D, B", "close")),
        (AUDIT, audit_answer("negation")),
        (AUDIT_NO_TASK, audit_answer("neither")),
        (
            AUDIT,
            String::from("no newline\n```verdict\nstronger: claim\nreason: r\nweakest: w\n```"),
        ),
        (AUDIT, format!("\n\n{}\n\n", audit_answer("claim"))),
    ];
    for (packet_text, answer) in cases {
        let original = record(packet_text, &answer)?;
        let text = original.render();
        let back = Record::parse(&text).map_err(|refusal| refusal.to_string())?;
        assert_eq!(back, original);
        assert_eq!(back.fields, original.fields);
        assert_eq!(back.packet.text(), packet_text);
        assert_eq!(back.verdict.text(), answer);
        assert_eq!(back.render(), text);
        assert_eq!(back.hash(), original.hash());
    }
    Ok(())
}

#[test]
fn a_packet_ending_in_blank_lines_survives_the_round_trip_byte_for_byte() -> Result<(), String> {
    let packet_text = format!("{AUDIT}\n\n\n");
    let original = record(&packet_text, &audit_answer("claim"))?;
    let back = Record::parse(&original.render()).map_err(|refusal| refusal.to_string())?;
    assert_eq!(back.packet.text(), packet_text);
    Ok(())
}

#[test]
fn a_verdict_that_quotes_a_verdict_heading_survives_the_round_trip() -> Result<(), String> {
    let answer = format!("## Verdict\n\n{}", audit_answer("claim"));
    let original = record(AUDIT, &answer)?;
    let back = Record::parse(&original.render()).map_err(|refusal| refusal.to_string())?;
    assert_eq!(back.verdict.text(), answer);
    assert_eq!(back, original);
    Ok(())
}

#[test]
fn a_packet_holding_a_verdict_heading_is_not_recorded() -> Result<(), String> {
    let packet_text = format!("{AUDIT}\n## Verdict\n");
    let refusal = Record::new(fields()?, &packet_text, &audit_answer("claim"))
        .err()
        .ok_or_else(|| String::from("accepted"))?;
    assert_eq!(
        refusal.to_string(),
        "not a consult record: the packet holds a ## Verdict line"
    );
    Ok(())
}

#[test]
fn a_record_is_not_made_of_an_unreadable_packet_or_verdict() -> Result<(), String> {
    let by_packet = Record::new(fields()?, "Mode: choose\n", &audit_answer("claim"))
        .err()
        .ok_or_else(|| String::from("accepted"))?;
    assert_eq!(
        by_packet.to_string(),
        "not a consult packet: no Question: line"
    );
    let by_verdict = Record::new(fields()?, AUDIT, "claim")
        .err()
        .ok_or_else(|| String::from("accepted"))?;
    assert_eq!(
        by_verdict.to_string(),
        "no readable verdict: no fenced block with the info string verdict"
    );
    Ok(())
}

#[test]
fn a_record_field_that_would_not_read_back_is_refused() -> Result<(), String> {
    let cases = [
        (
            RecordFields {
                session: String::new(),
                ..fields()?
            },
            "not a consult record: Session: is empty or holds white space",
        ),
        (
            RecordFields {
                session: String::from("ab cd"),
                ..fields()?
            },
            "not a consult record: Session: is empty or holds white space",
        ),
        (
            RecordFields {
                role: Some(String::from("two words")),
                ..fields()?
            },
            "not a consult record: Role: is empty or holds white space",
        ),
        (
            RecordFields {
                role: Some(String::from("none")),
                ..fields()?
            },
            "not a consult record: Role: none stands for no role",
        ),
        (
            RecordFields {
                model: Some(String::from("line\nbreak")),
                ..fields()?
            },
            "not a consult record: Model: is empty or holds white space",
        ),
        (
            RecordFields {
                model: Some(String::from("unknown")),
                ..fields()?
            },
            "not a consult record: Model: unknown stands for no model",
        ),
        (
            RecordFields {
                task: Some(TaskId::team()),
                ..fields()?
            },
            "not a consult record: Task: team is not T<n>",
        ),
    ];
    for (fields, why) in cases {
        let refusal = Record::new(fields, AUDIT, &audit_answer("claim"))
            .err()
            .ok_or_else(|| String::from("accepted"))?;
        assert_eq!(refusal.to_string(), why);
    }
    Ok(())
}

#[test]
fn a_record_text_that_is_not_the_form_is_refused() -> Result<(), String> {
    let good = record(AUDIT, &audit_answer("claim"))?.render();
    let cases = [
        (String::new(), "not a consult record: no # Consult heading"),
        (
            good.replacen("# Consult\n", "# Review\n", 1),
            "not a consult record: no # Consult heading",
        ),
        (
            good.replacen("Mode: audit\n", "Kind: audit\n", 1),
            "not a consult record: no Mode: line after the heading",
        ),
        (
            good.replacen("Task: T830\n", "Job: T830\n", 1),
            "not a consult record: no Task: line after Mode:",
        ),
        (
            good.replacen("Session: 0a1b2c3d\n", "", 1),
            "not a consult record: no Session: line after Task:",
        ),
        (
            good.replacen("Role: coordinator\n", "", 1),
            "not a consult record: no Role: line after Session:",
        ),
        (
            good.replacen("Model: claude-opus-5-5\n", "", 1),
            "not a consult record: no Model: line after Role:",
        ),
        (
            good.replacen("Recorded: 2026-12-15T10:20:30Z\n", "", 1),
            "not a consult record: no Recorded: line after Model:",
        ),
        (
            good.replacen("2026-12-15T10:20:30Z", "yesterday", 1),
            "not a consult record: Recorded: yesterday is not a UTC time in seconds",
        ),
        (
            good.replacen("Task: T830\n", "Task: soon\n", 1),
            "not a consult record: Task: soon is not T<n> or none",
        ),
        (
            good.replacen("## Packet", "## Question", 1),
            "not a consult record: no ## Packet section",
        ),
        (
            good.replacen("\n\n## Verdict\n\n", "\n\n## Answer\n\n", 1),
            "not a consult record: no ## Verdict section",
        ),
        (
            good.trim_end().to_owned(),
            "not a consult record: it does not end in one new line",
        ),
        (
            good.replacen("Mode: audit\n", "Mode: choose\n", 1),
            "not a consult record: Mode: choose is not its packet's audit",
        ),
    ];
    for (text, why) in cases {
        let refusal = Record::parse(&text)
            .err()
            .ok_or_else(|| format!("accepted: {why}"))?;
        assert_eq!(refusal.to_string(), why);
    }
    Ok(())
}

#[test]
fn a_record_is_named_by_the_sha256_of_its_text_and_cited_by_twelve_characters() -> Result<(), String>
{
    let record = record(AUDIT, &audit_answer("claim"))?;
    assert_eq!(record.hash(), BodyHash::of(record.render().as_bytes()));
    assert_eq!(record.reference(), record.hash().as_str()[..12]);
    assert_eq!(record.reference().len(), 12);
    let other = self::record(AUDIT, &audit_answer("negation"))?;
    assert_ne!(record.hash(), other.hash());
    Ok(())
}

fn hash(text: &str) -> Result<BodyHash, String> {
    BodyHash::new(text).map_err(|error| error.to_string())
}

#[test]
fn a_ref_names_the_one_record_it_starts() -> Result<(), String> {
    let first = hash(&format!("abcdef012345{}", "0".repeat(52)))?;
    let second = hash(&format!("abcdef012399{}", "1".repeat(52)))?;
    let hashes = [first.clone(), second.clone()];
    assert_eq!(resolve_ref("abcdef012345", &hashes), Ok(Some(&first)));
    assert_eq!(resolve_ref("abcdef012399", &hashes), Ok(Some(&second)));
    assert_eq!(resolve_ref(first.as_str(), &hashes), Ok(Some(&first)));
    assert_eq!(resolve_ref("abcdef012300", &hashes), Ok(None));
    assert_eq!(resolve_ref("fedcba012345", &[]), Ok(None));
    Ok(())
}

#[test]
fn a_ref_matching_two_records_is_refused_until_it_gives_more() -> Result<(), String> {
    let first = hash(&format!("abcdef012345{}", "0".repeat(52)))?;
    let second = hash(&format!("abcdef012345{}", "1".repeat(52)))?;
    let hashes = [first.clone(), second.clone()];
    let refusal = resolve_ref("abcdef012345", &hashes)
        .err()
        .ok_or_else(|| String::from("accepted"))?;
    assert_eq!(
        refusal.to_string(),
        "ref abcdef012345 names two consults: give more of it"
    );
    let longer = format!("abcdef012345{}", "0".repeat(4));
    assert_eq!(resolve_ref(&longer, &hashes), Ok(Some(&first)));
    Ok(())
}

#[test]
fn a_ref_listed_twice_for_one_record_names_it_once() -> Result<(), String> {
    let first = hash(&format!("abcdef012345{}", "0".repeat(52)))?;
    let hashes = [first.clone(), first.clone()];
    assert_eq!(resolve_ref("abcdef012345", &hashes), Ok(Some(&first)));
    Ok(())
}

#[test]
fn a_ref_that_is_not_twelve_or_more_lowercase_hex_characters_is_refused() -> Result<(), String> {
    let first = hash(&format!("abcdef012345{}", "0".repeat(52)))?;
    for bad in [
        "",
        "abcdef01234",
        "ABCDEF012345",
        "abcdef01234g",
        "abcdef012345 ",
    ] {
        let refusal = resolve_ref(bad, std::slice::from_ref(&first))
            .err()
            .ok_or_else(|| format!("{bad:?} was accepted"))?;
        assert_eq!(
            refusal.to_string(),
            format!("ref {bad} is not 12 or more lowercase hex characters")
        );
    }
    let too_long = format!("{}0", first.as_str());
    assert!(resolve_ref(&too_long, std::slice::from_ref(&first)).is_err());
    Ok(())
}

struct Shelf {
    files: Vec<(BodyHash, String)>,
    consulted: Vec<Consulted>,
}

impl Shelf {
    fn new() -> Shelf {
        Shelf {
            files: Vec::new(),
            consulted: Vec::new(),
        }
    }

    fn add(
        &mut self,
        packet_text: &str,
        answer: &str,
        at: &str,
        on: Option<&str>,
    ) -> Result<String, String> {
        let record = record(packet_text, answer)?;
        let on = on.map(task).transpose()?;
        self.files.push((record.hash(), record.render()));
        self.consulted.push(Consulted {
            record: record.hash(),
            task: on,
            at: ts(at)?,
        });
        Ok(record.reference())
    }

    fn change(&mut self, reference: &str, text: &str) {
        for (hash, body) in &mut self.files {
            if hash.as_str().starts_with(reference) {
                *body = String::from(text);
            }
        }
    }

    fn remove(&mut self, reference: &str) {
        self.files
            .retain(|(hash, _)| !hash.as_str().starts_with(reference));
    }

    fn read(&self, consulted: &Consulted) -> Option<Vec<u8>> {
        self.files
            .iter()
            .find(|(hash, _)| *hash == consulted.record)
            .map(|(_, body)| body.clone().into_bytes())
    }

    fn hash_of(&self, reference: &str) -> Result<BodyHash, String> {
        self.files
            .iter()
            .map(|(hash, _)| hash.clone())
            .find(|hash| hash.as_str().starts_with(reference))
            .ok_or_else(|| format!("no record {reference}"))
    }
}

struct Case {
    purpose: Purpose,
    task: Option<TaskId>,
    report: Option<String>,
    cited: Vec<Citation>,
    plan: Vec<PlanFile>,
}

impl Case {
    fn ask(id: &str) -> Result<Case, String> {
        Ok(Case {
            purpose: Purpose::Ask {
                id: String::from(id),
            },
            task: Some(task("T830")?),
            report: None,
            cited: Vec::new(),
            plan: Vec::new(),
        })
    }

    fn handoff(kind: &str) -> Result<Case, String> {
        Ok(Case {
            purpose: Purpose::Handoff {
                kind: String::from(kind),
            },
            task: Some(task("T830")?),
            report: None,
            cited: Vec::new(),
            plan: Vec::new(),
        })
    }

    fn cited(
        mut self,
        shelf: &Shelf,
        reference: &str,
        label: &str,
        at: &str,
    ) -> Result<Case, String> {
        self.cited.push(Citation {
            record: shelf.hash_of(reference)?,
            recommends: String::from(label),
            at: ts(at)?,
        });
        Ok(self)
    }

    fn plan_file(mut self, name: &str, modified: &str) -> Result<Case, String> {
        self.plan.push(PlanFile {
            name: String::from(name),
            modified: ts(modified)?,
        });
        Ok(self)
    }

    fn check(&self, shelf: &Shelf, text: &str) -> Result<Checked, Vec<String>> {
        check(
            &Request {
                purpose: &self.purpose,
                task: self.task.as_ref(),
                text,
                report: self.report.as_deref(),
                consulted: &shelf.consulted,
                cited: &self.cited,
                plan: &self.plan,
            },
            &|consulted| shelf.read(consulted),
        )
    }
}

fn problems(result: Result<Checked, Vec<String>>) -> Result<Vec<String>, String> {
    match result {
        Ok(checked) => Err(format!("accepted: {}", checked.text)),
        Err(problems) => Ok(problems),
    }
}

fn accepted(result: Result<Checked, Vec<String>>) -> Result<Checked, String> {
    result.map_err(|problems| problems.join(" | "))
}

fn path_of(shelf: &Shelf, reference: &str) -> Result<String, String> {
    Ok(format!(
        "tasks/T830/consults/{}.md",
        shelf.hash_of(reference)?.as_str()
    ))
}

#[test]
fn a_text_with_no_consult_or_recommended_line_comes_back_unchanged_and_cites_nothing()
-> Result<(), String> {
    let shelf = Shelf::new();
    let text = "Which name?\n\n  1. alpha\n  2. beta\n\n";
    let checked = accepted(Case::ask("q1")?.check(&shelf, text))?;
    assert_eq!(checked.text, text);
    assert_eq!(checked.attach, Vec::new());
    assert_eq!(checked.cited, Vec::new());
    Ok(())
}

#[test]
fn a_recommended_line_with_no_consult_line_after_it_is_named_by_its_line() -> Result<(), String> {
    let shelf = Shelf::new();
    let case = Case::ask("q1")?;
    assert_eq!(
        problems(case.check(&shelf, "Which?\nRecommended: A\n"))?,
        vec![String::from(
            "line 2: Recommended: has no Consult: line after it; run a consult by the consult skill and cite it"
        )]
    );
    assert_eq!(
        problems(case.check(
            &shelf,
            "Recommended: A\nBecause.\nConsult: 0123456789ab recommends A\n"
        ))?[0],
        "line 1: Recommended: has no Consult: line after it; run a consult by the consult skill and cite it"
    );
    assert_eq!(
        problems(case.check(&shelf, "one\n    Recommended: B\n\n\n"))?,
        vec![String::from(
            "line 2: Recommended: has no Consult: line after it; run a consult by the consult skill and cite it"
        )]
    );
    Ok(())
}

#[test]
fn every_recommended_line_without_its_consult_is_named() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let reference = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let text = format!(
        "Recommended: A\nConsult: {reference} recommends A\n\nRecommended: B\nRecommended: A\n"
    );
    assert_eq!(
        problems(Case::ask("q1")?.check(&shelf, &text))?,
        vec![
            String::from(
                "line 4: Recommended: has no Consult: line after it; run a consult by the consult skill and cite it"
            ),
            String::from(
                "line 5: Recommended: has no Consult: line after it; run a consult by the consult skill and cite it"
            ),
        ]
    );
    Ok(())
}

#[test]
fn a_blank_line_may_stand_between_a_recommended_line_and_its_consult_line() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let reference = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let text = format!("Recommended: A\n\n  \nConsult: {reference} recommends A\n");
    accepted(Case::ask("q1")?.check(&shelf, &text))?;
    Ok(())
}

#[test]
fn a_consult_line_that_is_not_the_form_is_named() -> Result<(), String> {
    let shelf = Shelf::new();
    for line in [
        "Consult:",
        "Consult: 0123456789ab",
        "Consult: 0123456789ab recommends",
        "Consult: 0123456789ab says A",
        "Consult: 0123456789ab recommends A B",
    ] {
        assert_eq!(
            problems(Case::ask("q1")?.check(&shelf, &format!("Which?\n{line}\n")))?,
            vec![String::from(
                "line 2: Consult: is not Consult: <ref> recommends <label>"
            )],
            "{line}"
        );
    }
    Ok(())
}

#[test]
fn a_consult_of_no_recorded_record_or_a_badly_shaped_ref_is_refused() -> Result<(), String> {
    let shelf = Shelf::new();
    let case = Case::ask("q1")?;
    assert_eq!(
        problems(case.check(&shelf, "Consult: 0123456789ab recommends A\n"))?,
        vec![String::from(
            "consult 0123456789ab is not a recorded consult; find its ref with team consult list --mine, or run a fresh consult by the consult skill"
        )]
    );
    assert_eq!(
        problems(case.check(&shelf, "Consult: 0123 recommends A\n"))?,
        vec![String::from(
            "ref 0123 is not 12 or more lowercase hex characters"
        )]
    );
    Ok(())
}

#[test]
fn a_consult_on_another_task_is_refused_and_one_on_team_or_the_asked_task_is_not()
-> Result<(), String> {
    let mut shelf = Shelf::new();
    let other = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T831"),
    )?;
    let own = shelf.add(
        CHOOSE_FIVE,
        &choose_answer("A, B, C, D, E", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let team = shelf.add(AUDIT, &audit_answer("claim"), "2026-12-15T10:21:00Z", None)?;
    let case = Case::ask("q1")?;
    assert_eq!(
        problems(case.check(&shelf, &format!("Consult: {other} recommends A\n")))?,
        vec![format!(
            "consult {other} is on T831, which is not T830 or team; run a consult for this task by the consult skill (a Task: line names it)"
        )]
    );
    accepted(case.check(
        &shelf,
        &format!("Consult: {own} recommends A\nConsult: {team} recommends claim\n"),
    ))?;
    let mut for_team = Case::ask("q1")?;
    for_team.task = None;
    assert_eq!(
        problems(for_team.check(&shelf, &format!("Consult: {own} recommends A\n")))?,
        vec![format!(
            "consult {own} is on T830, which is not team; run a consult with no Task: line by the consult skill"
        )]
    );
    accepted(for_team.check(&shelf, &format!("Consult: {team} recommends claim\n")))?;
    Ok(())
}

#[test]
fn a_record_whose_file_changed_or_is_missing_is_refused() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let edited = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let missing = shelf.add(
        CHOOSE_FIVE,
        &choose_answer("A, B, C, D, E", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    shelf.change(&edited, "a record edited by hand\n");
    shelf.remove(&missing);
    let case = Case::ask("q1")?;
    assert_eq!(
        problems(case.check(&shelf, &format!("Consult: {edited} recommends A\n")))?,
        vec![format!(
            "record {edited} does not match its hash: it was changed by hand; run a fresh consult"
        )]
    );
    assert_eq!(
        problems(case.check(&shelf, &format!("Consult: {missing} recommends A\n")))?,
        vec![format!("record {missing} has no file; run a fresh consult")]
    );
    Ok(())
}

#[test]
fn a_label_that_is_not_the_packets_is_refused() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let choose = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let audit = shelf.add(
        AUDIT,
        &audit_answer("claim"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let case = Case::ask("q1")?;
    assert_eq!(
        problems(case.check(&shelf, &format!("Consult: {choose} recommends C\n")))?,
        vec![format!("consult {choose}: label C is not one of A, B")]
    );
    assert_eq!(
        problems(case.check(&shelf, &format!("Consult: {choose} recommends claim\n")))?.len(),
        1
    );
    assert_eq!(
        problems(case.check(&shelf, &format!("Consult: {audit} recommends A\n")))?.len(),
        1
    );
    accepted(case.check(&shelf, &format!("Consult: {audit} recommends negation\n")))?;
    Ok(())
}

#[test]
fn a_record_cited_for_another_label_is_refused_and_for_the_same_label_passes() -> Result<(), String>
{
    let mut shelf = Shelf::new();
    let reference = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let case = Case::ask("q1")?.cited(&shelf, &reference, "A", "2026-12-15T10:30:00Z")?;
    assert_eq!(
        problems(case.check(&shelf, &format!("Consult: {reference} recommends B\n")))?,
        vec![format!(
            "consult {reference} was cited for A at 2026-12-15T10:30:00Z; the recommendation changed, so it needs a fresh consult"
        )]
    );
    let checked = accepted(case.check(&shelf, &format!("Consult: {reference} recommends A\n")))?;
    assert_eq!(checked.cited.len(), 1);
    Ok(())
}

#[test]
fn a_record_cited_for_two_labels_in_one_text_is_refused() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let reference = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let text = format!("Consult: {reference} recommends A\nConsult: {reference} recommends B\n");
    assert_eq!(
        problems(Case::ask("q1")?.check(&shelf, &text))?,
        vec![format!(
            "consult {reference} is cited for A and B in this text; the recommendation changed, so it needs a fresh consult"
        )]
    );
    Ok(())
}

#[test]
fn a_record_cited_twice_for_one_label_is_attached_and_cited_once() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let reference = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let text = format!(
        "Recommended: A\nConsult: {reference} recommends A\nAgain: A\nConsult: {reference} recommends A\n"
    );
    let checked = accepted(Case::ask("q1")?.check(&shelf, &text))?;
    assert_eq!(
        checked.attach,
        vec![Attachment {
            record: shelf.hash_of(&reference)?,
            path: path_of(&shelf, &reference)?,
        }]
    );
    assert_eq!(
        checked.cited,
        vec![Cited {
            task: Some(task("T830")?),
            record: shelf.hash_of(&reference)?,
            recommends: String::from("A"),
            by: String::from("ask q1"),
        }]
    );
    Ok(())
}

#[test]
fn a_consult_that_holds_renders_one_line_and_changes_nothing_else() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let reference = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let text = format!(
        "Which store?\n\n  Recommended: A\n  Consult: {reference} recommends A\n\nThanks.\n"
    );
    let checked = accepted(Case::ask("q1")?.check(&shelf, &text))?;
    assert_eq!(
        checked.text,
        format!(
            "Which store?\n\n  Recommended: A\n  Consulted (choose): holds; weakest point: the evidence is one quote; record {} (attached)\n\nThanks.\n",
            path_of(&shelf, &reference)?
        )
    );
    assert_eq!(
        checked.cited,
        vec![Cited {
            task: Some(task("T830")?),
            record: shelf.hash_of(&reference)?,
            recommends: String::from("A"),
            by: String::from("ask q1"),
        }]
    );
    Ok(())
}

#[test]
fn a_choose_consult_that_reverses_or_splits_adds_the_consultants_side() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let reversed = shelf.add(
        CHOOSE_TWO,
        &choose_answer("B, A", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let split = shelf.add(
        CHOOSE_FIVE,
        &choose_answer("C, A, B, D, E", "close"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let case = Case::ask("q1")?;
    let text = format!(
        "Recommended: A\nConsult: {reversed} recommends A\nRecommended: B\nConsult: {split} recommends B\n"
    );
    let checked = accepted(case.check(&shelf, &text))?;
    assert_eq!(
        checked.text,
        format!(
            "Recommended: A\nConsulted (choose): reversed; weakest point: the evidence is one quote; record {} (attached)\nConsultant: ranks B (The code checkout) first, because the first is simpler\nRecommended: B\nConsulted (choose): split; weakest point: the evidence is one quote; record {} (attached)\nConsultant: C (gamma) and A (alpha) are close, because the first is simpler\n",
            path_of(&shelf, &reversed)?,
            path_of(&shelf, &split)?
        )
    );
    Ok(())
}

#[test]
fn an_audit_consult_renders_holds_reversed_and_split() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let holds = shelf.add(
        AUDIT,
        &audit_answer("claim"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let reversed_claim = shelf.add(
        AUDIT,
        &audit_answer("negation"),
        "2026-12-15T10:22:00Z",
        Some("T830"),
    )?;
    let split = shelf.add(
        AUDIT_NO_TASK,
        &audit_answer("neither"),
        "2026-12-15T10:23:00Z",
        None,
    )?;
    let case = Case::ask("q1")?;
    let text = format!(
        "Consult: {holds} recommends claim\nConsult: {reversed_claim} recommends claim\nConsult: {split} recommends negation\n"
    );
    let checked = accepted(case.check(&shelf, &text))?;
    assert_eq!(
        checked.text,
        format!(
            "Consulted (audit): holds; weakest point: one source only; record {} (attached)\nConsulted (audit): reversed; weakest point: one source only; record {} (attached)\nConsultant: the negation is stronger, because the quote supports it\nConsulted (audit): split; weakest point: one source only; record consults/{}.md (attached)\nConsultant: neither side is stronger, because the quote supports it\n",
            path_of(&shelf, &holds)?,
            path_of(&shelf, &reversed_claim)?,
            shelf.hash_of(&split)?.as_str()
        )
    );
    let negation = shelf.add(
        AUDIT,
        &audit_answer("claim"),
        "2026-12-15T10:24:00Z",
        Some("T830"),
    )?;
    let reversed_negation = accepted(case.check(
        &shelf,
        &format!("Consult: {negation} recommends negation\n"),
    ))?;
    assert!(
        reversed_negation
            .text
            .ends_with("Consultant: the claim is stronger, because the quote supports it\n"),
        "{}",
        reversed_negation.text
    );
    Ok(())
}

#[test]
fn a_consult_line_in_a_text_with_no_recommended_line_is_still_checked_and_rendered()
-> Result<(), String> {
    let mut shelf = Shelf::new();
    let reference = shelf.add(
        AUDIT,
        &audit_answer("claim"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let checked = accepted(Case::ask("q1")?.check(
        &shelf,
        &format!("Plan done.\nConsult: {reference} recommends claim\n"),
    ))?;
    assert!(checked.text.contains("Consulted (audit): holds"));
    assert_eq!(checked.cited.len(), 1);
    Ok(())
}

#[test]
fn every_problem_of_a_text_comes_back_each_once() -> Result<(), String> {
    let shelf = Shelf::new();
    let text = "Recommended: A\nConsult: 0123456789ab recommends A\nConsult: 0123456789ab recommends A\nRecommended: B\n";
    assert_eq!(
        problems(Case::ask("q1")?.check(&shelf, text))?,
        vec![
            String::from(
                "consult 0123456789ab is not a recorded consult; find its ref with team consult list --mine, or run a fresh consult by the consult skill"
            ),
            String::from(
                "line 4: Recommended: has no Consult: line after it; run a consult by the consult skill and cite it"
            ),
        ]
    );
    Ok(())
}

#[test]
fn a_plan_ask_is_an_id_of_plan_digits_or_a_word() {
    for id in ["plan", "plan2", "plan10", "plan-p5", "plan-fix_1.2"] {
        assert!(is_plan_ask(id), "{id}");
    }
    for id in [
        "", "q1", "planning", "plan-", "plan2x", "plan--", "xplan", "Plan", "plan-a b", "plan_2",
    ] {
        assert!(!is_plan_ask(id), "{id}");
    }
}

#[test]
fn a_plan_ask_with_no_audit_consult_is_refused() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let choose = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let negation = shelf.add(
        AUDIT,
        &audit_answer("negation"),
        "2026-12-15T10:22:00Z",
        Some("T830"),
    )?;
    let expected = |id: &str| {
        vec![format!(
            "plan ask {id} needs a Consult: line of an audit that recommends claim; audit the plan by the consult skill and cite it"
        )]
    };
    for id in ["plan", "plan2", "plan-p5"] {
        let case = Case::ask(id)?;
        assert_eq!(
            problems(case.check(&shelf, "The plan is ready.\n"))?,
            expected(id)
        );
        assert_eq!(
            problems(case.check(&shelf, &format!("Consult: {choose} recommends A\n")))?,
            expected(id)
        );
        assert_eq!(
            problems(case.check(
                &shelf,
                &format!("Consult: {negation} recommends negation\n")
            ))?,
            expected(id)
        );
    }
    Ok(())
}

#[test]
fn a_plan_ask_needs_its_audit_no_earlier_than_the_latest_plan_file() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let old = shelf.add(
        AUDIT,
        &audit_answer("claim"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let fresh = shelf.add(
        AUDIT_NO_TASK,
        &audit_answer("claim"),
        "2026-12-15T10:40:00Z",
        Some("T830"),
    )?;
    let case = Case::ask("plan2")?
        .plan_file("plan.md", "2026-12-15T10:10:00Z")?
        .plan_file("spec.md", "2026-12-15T10:30:00Z")?
        .plan_file("scope.txt", "2026-12-15T10:20:00Z")?;
    assert_eq!(
        problems(case.check(&shelf, &format!("Consult: {old} recommends claim\n")))?,
        vec![format!(
            "the plan's spec.md changed at 2026-12-15T10:30:00Z, after consult {old} at 2026-12-15T10:21:00Z: audit the plan again"
        )]
    );
    accepted(case.check(&shelf, &format!("Consult: {fresh} recommends claim\n")))?;
    accepted(case.check(
        &shelf,
        &format!("Consult: {old} recommends claim\nConsult: {fresh} recommends claim\n"),
    ))?;
    let same_second = Case::ask("plan")?.plan_file("spec.md", "2026-12-15T10:21:00Z")?;
    accepted(same_second.check(&shelf, &format!("Consult: {old} recommends claim\n")))?;
    Ok(())
}

#[test]
fn a_question_that_is_not_a_plan_ask_needs_no_audit() -> Result<(), String> {
    let shelf = Shelf::new();
    let case = Case::ask("q1")?.plan_file("spec.md", "2026-12-15T10:30:00Z")?;
    accepted(case.check(&shelf, "Which name?\n"))?;
    Ok(())
}

#[test]
fn a_research_handoff_needs_a_consult_line_in_its_body_or_its_report() -> Result<(), String> {
    let mut shelf = Shelf::new();
    let reference = shelf.add(
        CHOOSE_TWO,
        &choose_answer("A, B", "clear"),
        "2026-12-15T10:21:00Z",
        Some("T830"),
    )?;
    let mut case = Case::handoff("research")?;
    assert_eq!(
        problems(case.check(&shelf, "Findings.\n"))?,
        vec![String::from(
            "a research hand-off needs at least one Consult: line; run a consult by the consult skill and cite it"
        )]
    );
    accepted(case.check(
        &shelf,
        &format!("Findings.\nConsult: {reference} recommends A\n"),
    ))?;
    case.report = Some(format!("Report.\nConsult: {reference} recommends A\n"));
    let checked = accepted(case.check(&shelf, "Findings.\n"))?;
    assert_eq!(checked.text, "Findings.\n");
    assert_eq!(checked.cited.len(), 1);
    assert_eq!(checked.cited[0].by, "handoff research");
    assert_eq!(checked.attach.len(), 1);
    Ok(())
}

#[test]
fn a_report_that_is_not_in_order_is_named_by_its_own_line() -> Result<(), String> {
    let shelf = Shelf::new();
    let mut case = Case::handoff("decision")?;
    case.report = Some(String::from("Report.\nRecommended: A\n"));
    assert_eq!(
        problems(case.check(&shelf, "Body.\n"))?,
        vec![String::from(
            "report line 2: Recommended: has no Consult: line after it; run a consult by the consult skill and cite it"
        )]
    );
    Ok(())
}

#[test]
fn a_decision_handoff_needs_only_the_consults_its_recommended_lines_need() -> Result<(), String> {
    let shelf = Shelf::new();
    let case = Case::handoff("decision")?;
    accepted(case.check(&shelf, "Choose between A and B.\n"))?;
    assert_eq!(problems(case.check(&shelf, "Recommended: A\n"))?.len(), 1);
    Ok(())
}

#[test]
fn a_consult_line_that_cites_a_classifiers_record_is_refused() -> Result<(), String> {
    let packet_text = team_model::decider::classify_packet(
        &task("T830")?,
        "shop",
        "question-1",
        "Which log is kept?",
        None,
    );
    let answer = "```verdict
route: judge
kind: none
undo: later
doubt: none
cost: one setting is moved twice
reason: the count is internal
version: 0123456789ab
```
";
    let mut shelf = Shelf::new();
    let reference = shelf.add(&packet_text, answer, "2026-11-02T10:00:00Z", Some("T830"))?;
    for label in ["A", "claim"] {
        let text = format!("Which?\nConsult: {reference} recommends {label}\n");
        assert_eq!(
            problems(Case::ask("q1")?.check(&shelf, &text))?,
            vec![format!(
                "consult {reference} is a classifier's record, which no Consult: line cites; cite the consultant's verdict on the question"
            )]
        );
    }
    Ok(())
}

const GROUNDED: &str = "Mode: choose
Task: T830
Question: Where does the retry count live?
Options:
A. In the engine's config file
B. In the project registry

Decisions:
D1. \"Each setting has one home, the project registry\" - docs/adr/0031-settings.md
D2. \"no new service call\" - the plan of T7 that Daniel approved, a limit

Preferences:
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)
- P7 [all] permanent: The billing service is never deployed on a Friday. (2026-11-20, 1002)

Evidence:
E1. \"the engine reads its limits from engine.toml at start\" - docs/engine.md:41
E2. the file as it stands:
````
Decisions: none
D9. \"not an entry\"
```
E9. \"not an entry\"
````

Reasoning:
One number for every project.
";

const GROUNDED_ANSWER: &str = "```verdict
ranking: B, A
margin: clear
reason: one home
weakest: an old decision
daniel: no
replaces: none
rests: D1, P3
version: 0123456789ab
```
";

#[test]
fn a_packets_decisions_and_preferences_are_read_and_a_fenced_block_holds_none() -> Result<(), String>
{
    let grounds = packet(GROUNDED)?.grounds().ok_or("no grounds")?;
    let ids: Vec<&str> = grounds
        .entries
        .iter()
        .map(|entry| entry.id.as_str())
        .collect();
    assert_eq!(ids, ["D1", "D2", "P3", "P7", "E1", "E2"]);
    let permanent: Vec<&str> = grounds
        .entries
        .iter()
        .filter(|entry| entry.text.starts_with("permanent:"))
        .map(|entry| entry.id.as_str())
        .collect();
    assert_eq!(permanent, ["P7"]);
    assert_eq!(
        grounds.preferences,
        Some(vec![
            "- P3 [all] Keep one home for each setting. (2026-11-02, 1001)".to_owned(),
            "- P7 [all] permanent: The billing service is never deployed on a Friday. (2026-11-20, 1002)".to_owned(),
        ])
    );

    let none = GROUNDED
        .replace("D1. \"Each setting has one home, the project registry\" - docs/adr/0031-settings.md\n", "")
        .replace("D2. \"no new service call\" - the plan of T7 that Daniel approved, a limit\n", "")
        .replace("Decisions:\n\nPreferences:\n- P3 [all] Keep one home for each setting. (2026-11-02, 1001)\n- P7 [all] permanent: The billing service is never deployed on a Friday. (2026-11-20, 1002)\n", "Decisions: none\n\nPreferences: none\n");
    let grounds = packet(&none)?.grounds().ok_or("no grounds")?;
    assert_eq!(grounds.preferences, Some(Vec::new()));
    assert_eq!(grounds.entries.len(), 2);

    let without = "Mode: audit\nClaim: a\nNegation: b\n\nEvidence:\n";
    assert_eq!(packet(without)?.grounds(), None);
    Ok(())
}

#[test]
fn a_verdict_on_grounds_names_who_decides_what_it_replaces_and_what_it_rests_on()
-> Result<(), String> {
    let verdict = verdict_of(GROUNDED, GROUNDED_ANSWER)?;
    assert_eq!(verdict.daniel(), Some("no"));
    assert_eq!(verdict.replaces(), Some(Vec::new()));
    assert_eq!(verdict.rests(), Some(vec!["D1", "P3"]));
    assert_eq!(verdict.version(), Some("0123456789ab"));

    let short = GROUNDED_ANSWER
        .replace("daniel: no\n", "")
        .replace("replaces: none\n", "")
        .replace("rests: D1, P3\n", "");
    let verdict = verdict_of(GROUNDED, &short)?;
    assert_eq!(
        (verdict.daniel(), verdict.replaces(), verdict.rests()),
        (None, None, None)
    );
    assert_eq!(verdict.outcome(&Label::Option('B')), Ok(Outcome::Holds));
    Ok(())
}

#[test]
fn a_faulty_verdict_on_grounds_is_daniels_with_the_fault_and_no_consult_line_cites_it()
-> Result<(), String> {
    let cases = [
        (
            "I cannot say.".to_owned(),
            "no fenced block with the info string verdict",
        ),
        (
            GROUNDED_ANSWER.replace("margin: clear\n", ""),
            "no margin: line",
        ),
    ];
    for (answer, fault) in cases {
        let verdict = verdict_of(GROUNDED, &answer)?;
        assert_eq!(verdict.judgement(), &Judgement::Unreadable, "{fault}");
        assert_eq!(verdict.daniel(), Some(fault));

        let mut shelf = Shelf::new();
        let reference = shelf.add(GROUNDED, &answer, "2026-11-02T10:00:00Z", Some("T830"))?;
        let text = format!("Which?\nConsult: {reference} recommends B\n");
        assert_eq!(
            problems(Case::ask("q1")?.check(&shelf, &text))?,
            vec![format!(
                "consult {reference} has no readable verdict ({fault}), which no Consult: line cites; run a fresh consult by the consult skill"
            )]
        );
    }
    Ok(())
}
