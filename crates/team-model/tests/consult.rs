#![cfg(test)]

use team_model::consult::{
    Judgement, Label, Margin, Mode, Outcome, Packet, Record, RecordFields, Stronger, Subject,
    Verdict, resolve_ref,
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
        "not a consult packet: the first line is not Mode: choose or Mode: audit"
    );
    assert_eq!(
        refusal_of_packet(""),
        "not a consult packet: the first line is not Mode: choose or Mode: audit"
    );
    assert_eq!(
        refusal_of_packet("Mode: review\nQuestion: Which?\n"),
        "not a consult packet: the first line is not Mode: choose or Mode: audit"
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
