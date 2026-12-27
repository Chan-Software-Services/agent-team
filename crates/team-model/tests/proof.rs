#![cfg(test)]

use team_model::consult::{Outcome, Packet, Record, RecordFields, Subject};
use team_model::ids::{TaskId, Ts};
use team_model::proof::{Audit, Proof, audit_of, claim_of, negation_of, packet_head};

const PATH: &str = "docs/proofs/scan-cost.md";
const BLOB: &str = "0123456789abcdef0123456789abcdef01234567";
const OTHER_BLOB: &str = "fedcba9876543210fedcba9876543210fedcba98";
const HEAD: &str = "89abcdef0123456789abcdef0123456789abcdef";

const GOOD: &str = "---\nkind: proof\ncovers: [crates/team-model/src/proof.rs, bin/lib/]\ntask: T895\nverified: 2026-12-17\n---\n\n# A scan reads each byte at least once\n\n## Metric\nBytes read, on one repository.\n\n## Model\nThe disk is read once, nothing is cached.\n\n## Bound\nAny answer depends on every byte, so every byte is read.\n\n## Measurement\nRun `scan .` on the repository.\n\n## Gap\n1.0, since the scan reads each byte once.\n";

fn problems(text: &str) -> Vec<String> {
    match Proof::parse(text) {
        Ok(_) => Vec::new(),
        Err(problems) => problems,
    }
}

fn first_problem(text: &str) -> String {
    problems(text)
        .into_iter()
        .next()
        .unwrap_or_else(|| String::from("accepted"))
}

fn with(from: &str, to: &str) -> String {
    assert!(GOOD.contains(from), "{from:?} is not in the good proof");
    GOOD.replacen(from, to, 1)
}

#[test]
fn a_proof_of_the_shape_parses_and_gives_its_covers_task_and_date() -> Result<(), Vec<String>> {
    let proof = Proof::parse(GOOD)?;
    assert_eq!(
        proof.covers(),
        ["crates/team-model/src/proof.rs", "bin/lib/"]
    );
    assert_eq!(proof.task().as_str(), "T895");
    assert_eq!(proof.verified(), "2026-12-17");
    Ok(())
}

#[test]
fn the_frontmatter_keys_come_in_any_order() {
    let text = "---\nverified: 2026-12-17\ntask: T895\ncovers: [a.rs]\nkind: proof\n---\n";
    let body = GOOD.split_once("---\n\n").map_or("", |(_, body)| body);
    assert_eq!(problems(&format!("{text}\n{body}")), Vec::<String>::new());
}

#[test]
fn a_file_that_does_not_start_with_the_frontmatter_is_refused_at_line_1() {
    assert_eq!(
        first_problem("# Title\n"),
        "line 1: the file does not start with a --- line"
    );
}

#[test]
fn a_frontmatter_never_closed_is_refused() {
    assert_eq!(
        first_problem("---\nkind: proof\ncovers: [a.rs]\ntask: T1\nverified: 2026-12-17\n"),
        "line 1: the frontmatter has no closing --- line"
    );
}

#[test]
fn a_missing_key_is_refused() {
    assert_eq!(
        first_problem(&with("task: T895\n", "")),
        "the frontmatter has no task: key"
    );
}

#[test]
fn an_unknown_key_is_refused_at_its_line() {
    assert_eq!(
        first_problem(&with("task: T895\n", "task: T895\nowner: me\n")),
        "line 5: the frontmatter key owner is not kind, covers, task or verified"
    );
}

#[test]
fn a_key_given_twice_is_refused_at_its_second_line() {
    assert_eq!(
        first_problem(&with("task: T895\n", "task: T895\ntask: T896\n")),
        "line 5: the frontmatter key task is given twice"
    );
}

#[test]
fn a_frontmatter_line_that_is_not_a_key_and_a_value_is_refused() {
    assert_eq!(
        first_problem(&with("task: T895\n", "task: T895\nnonsense\n")),
        "line 5: the frontmatter line is not <key>: <value>"
    );
}

#[test]
fn a_kind_other_than_proof_is_refused() {
    assert_eq!(
        first_problem(&with("kind: proof", "kind: note")),
        "line 2: kind is note, not proof"
    );
}

#[test]
fn a_task_that_is_not_t_and_a_number_is_refused() {
    for value in ["team", "895", "T", "T8x", ""] {
        assert_eq!(
            first_problem(&with("task: T895", &format!("task: {value}"))),
            format!("line 4: task is {value:?}, not T<n>"),
            "{value:?}"
        );
    }
}

#[test]
fn a_verified_that_is_not_a_date_is_refused() {
    for value in [
        "2026-13-01",
        "2026-02-30",
        "17-12-2026",
        "2026-1-5",
        "today",
    ] {
        assert_eq!(
            first_problem(&with("verified: 2026-12-17", &format!("verified: {value}"))),
            format!("line 5: verified is {value:?}, not a date YYYY-MM-DD"),
            "{value:?}"
        );
    }
}

#[test]
fn covers_must_be_a_non_empty_bracketed_list() {
    for value in ["a.rs", "[]", "[ ]", "[a.rs", "a.rs]"] {
        assert_eq!(
            first_problem(&with(
                "covers: [crates/team-model/src/proof.rs, bin/lib/]",
                &format!("covers: {value}")
            )),
            format!("line 3: covers is {value:?}, not a non-empty list in brackets"),
            "{value:?}"
        );
    }
}

#[test]
fn covers_paths_must_be_clean_repository_paths() {
    for path in [
        "/abs.rs",
        "./a.rs",
        "a/../b.rs",
        "a//b.rs",
        "a/*.rs",
        "a?.rs",
        "a[1].rs",
        "a b.rs",
        "a{b}.rs",
    ] {
        let text = with(
            "covers: [crates/team-model/src/proof.rs, bin/lib/]",
            &format!("covers: [ok.rs, {path}]"),
        );
        let found = first_problem(&text);
        assert!(
            found.starts_with("line 3: covers path ") && found.contains(&format!("{path:?}")),
            "{path:?} gave {found:?}"
        );
    }
}

#[test]
fn a_directory_in_covers_ends_in_one_slash() {
    let text = with("bin/lib/]", "bin/lib/]");
    assert_eq!(problems(&text), Vec::<String>::new());
    let text = with("bin/lib/]", "bin//]");
    assert!(first_problem(&text).starts_with("line 3: covers path "));
}

#[test]
fn a_proof_with_no_title_is_refused() {
    assert_eq!(
        first_problem(&with("# A scan reads each byte at least once\n", "")),
        "line 9: no # title line before ## Metric"
    );
}

#[test]
fn a_second_title_is_refused() {
    assert_eq!(
        first_problem(&with("## Model\n", "# Another\n\n## Model\n")),
        "line 13: a second # title line"
    );
}

#[test]
fn text_between_the_title_and_metric_is_refused() {
    assert_eq!(
        first_problem(&with("\n## Metric\n", "\nIntroduction.\n\n## Metric\n")),
        "line 10: text between the title and ## Metric"
    );
}

#[test]
fn each_of_the_five_sections_is_needed() {
    for name in ["Metric", "Model", "Bound", "Measurement", "Gap"] {
        let heading = format!("## {name}");
        let mut skipping = false;
        let mut text = String::new();
        for line in GOOD.split_inclusive('\n') {
            if line.starts_with("## ") {
                skipping = line.trim_end() == heading;
            }
            if !skipping {
                text.push_str(line);
            }
        }
        let found = problems(&text);
        assert!(
            found
                .iter()
                .any(|problem| problem.contains(&format!("## {name}"))),
            "{name}: {found:?}"
        );
    }
}

#[test]
fn sections_out_of_order_are_refused_at_the_line_that_breaks_the_order() {
    let text = GOOD
        .replacen("## Model", "## Tmp", 1)
        .replacen("## Bound", "## Model", 1)
        .replacen("## Tmp", "## Bound", 1);
    assert_eq!(
        first_problem(&text),
        "line 13: ## Bound where ## Model belongs, since the five sections run Metric, Model, Bound, Measurement and Gap with none between"
    );
}

#[test]
fn a_section_between_the_five_is_refused() {
    assert_eq!(
        first_problem(&with("## Bound\n", "## Notes\nsomething\n\n## Bound\n")),
        "line 16: ## Notes where ## Bound belongs, since the five sections run Metric, Model, Bound, Measurement and Gap with none between"
    );
}

#[test]
fn a_section_after_gap_is_allowed() {
    let text = format!("{GOOD}\n## Superseded\nBy another proof.\n");
    assert_eq!(problems(&text), Vec::<String>::new());
}

#[test]
fn an_empty_section_is_refused_at_its_heading() {
    assert_eq!(
        first_problem(&with("Bytes read, on one repository.\n", "")),
        "line 10: the section ## Metric has no text"
    );
}

#[test]
fn a_section_of_blank_lines_or_only_a_comment_is_empty() {
    assert_eq!(
        first_problem(&with(
            "Bytes read, on one repository.\n",
            "\n<!-- what is counted -->\n\n"
        )),
        "line 10: the section ## Metric has no text"
    );
    assert_eq!(
        first_problem(&with(
            "Bytes read, on one repository.\n",
            "<!-- one\ntwo\n-->\n"
        )),
        "line 10: the section ## Metric has no text"
    );
}

#[test]
fn a_comment_beside_text_leaves_the_section_with_text() {
    assert_eq!(
        problems(&with(
            "Bytes read, on one repository.\n",
            "<!-- what is counted -->\nBytes read.\n"
        )),
        Vec::<String>::new()
    );
}

#[test]
fn headings_inside_a_code_fence_are_text() {
    let text = with(
        "Run `scan .` on the repository.\n",
        "```sh\n# count\n## not a section\nscan .\n```\n",
    );
    assert_eq!(problems(&text), Vec::<String>::new());
}

#[test]
fn a_line_that_ends_the_audit_packets_quote_is_refused_at_its_line() {
    let reasoning = with(
        "## Bound\n",
        "## Bound\nReasoning: any answer depends on every byte.\n",
    );
    assert_eq!(
        problems(&reasoning),
        [
            "line 17: the line starts with \"Reasoning:\", which the audit packet or its consult record uses to end the proof's quote as E1, so no audit could bind this proof"
        ]
    );
    let second = with(
        "## Bound\n",
        "## Bound\nE2. \"scan . read 10 bytes\" - a run\n",
    );
    assert_eq!(
        problems(&second),
        [
            "line 17: the line starts with \"E2. \", which the audit packet or its consult record uses to end the proof's quote as E1, so no audit could bind this proof"
        ]
    );
    let verdict = format!("{GOOD}\n## Verdict\n\nThe bound holds.\n");
    assert_eq!(
        problems(&verdict),
        [
            "line 25: the line is \"## Verdict\", which the audit packet or its consult record uses to end the proof's quote as E1, so no audit could bind this proof"
        ]
    );
}

#[test]
fn an_audit_never_binds_a_proof_with_a_line_the_packet_ends_its_quote_at() {
    for line in [
        "Reasoning: any answer depends on every byte.",
        "E2. \"a run\" - the run",
    ] {
        let text = with("## Bound\n", &format!("## Bound\n{line}\n"));
        let record = record_of(
            &audit_packet(PATH, BLOB, &text),
            "claim",
            "2026-12-16T10:00:00Z",
        );
        let audit = audit_of(PATH, BLOB, &text, std::slice::from_ref(&record));
        assert!(!matches!(audit, Audit::Found { .. }), "{line}: {audit:?}");
    }
}

#[test]
fn every_problem_is_listed_not_only_the_first() {
    let text = with("kind: proof", "kind: note").replacen("verified: 2026-12-17", "verified: x", 1);
    assert_eq!(problems(&text).len(), 2);
}

fn proof_text() -> &'static str {
    GOOD
}

fn head_for(path: &str, blob: &str, text: &str) -> String {
    packet_head(&task(), path, blob, HEAD, text)
}

fn task() -> TaskId {
    TaskId::new("T895").unwrap_or_else(|_| TaskId::team())
}

fn audit_packet(path: &str, blob: &str, text: &str) -> String {
    format!(
        "{}E2. \"scan . read 10 bytes\" - the run\nReasoning:\nNone.\n",
        head_for(path, blob, text)
    )
}

fn answer(stronger: &str) -> String {
    format!(
        "```verdict\nstronger: {stronger}\nreason: the bound holds\nweakest: one run only\n```\n"
    )
}

fn at(recorded: &str) -> RecordFields {
    RecordFields {
        task: Some(task()),
        session: String::from("0a1b2c3d"),
        role: Some(String::from("builder")),
        model: Some(String::from("claude-opus-5-5")),
        recorded: Ts::new(recorded).expect("a fixed time"),
    }
}

fn record_of(packet: &str, stronger: &str, recorded: &str) -> Record {
    Record::new(at(recorded), packet, &answer(stronger))
        .unwrap_or_else(|refusal| panic!("{refusal}"))
}

fn bound(stronger: &str, recorded: &str) -> Record {
    record_of(&audit_packet(PATH, BLOB, proof_text()), stronger, recorded)
}

#[test]
fn the_claim_and_negation_name_the_path_and_the_first_12_of_the_blob() {
    assert_eq!(
        claim_of(PATH, BLOB),
        "The proof docs/proofs/scan-cost.md@0123456789ab, quoted whole as E1, proves its bound under its stated model, and its measurement and gap are what its evidence shows."
    );
    assert_eq!(
        negation_of(PATH, BLOB),
        "The proof docs/proofs/scan-cost.md@0123456789ab does not prove its bound under its stated model, or its measurement or gap is not what its evidence shows."
    );
}

#[test]
fn the_packet_head_is_the_fixed_head_of_an_audit_packet() -> Result<(), String> {
    let head = head_for(PATH, BLOB, proof_text());
    assert!(head.starts_with(
        "Mode: audit\nTask: T895\nClaim: The proof docs/proofs/scan-cost.md@0123456789ab, "
    ));
    assert!(head.contains("\nEvidence:\nE1. \"---\nkind: proof\n"));
    assert!(head.ends_with(&format!("\" - {PATH} at {HEAD}\n")));
    let packet = Packet::parse(&head).map_err(|refusal| refusal.to_string())?;
    assert_eq!(
        packet.subject(),
        &Subject::Audit {
            claim: claim_of(PATH, BLOB),
            negation: negation_of(PATH, BLOB),
        }
    );
    assert_eq!(packet.task().map(TaskId::as_str), Some("T895"));
    Ok(())
}

#[test]
fn a_record_of_the_packet_head_holds_the_audit_of_that_blob() {
    let audit = audit_of(
        PATH,
        BLOB,
        proof_text(),
        &[bound("claim", "2026-12-16T10:00:00Z")],
    );
    assert!(
        matches!(&audit, Audit::Found { outcome: Outcome::Holds, weakest, reason, .. } if weakest == "one run only" && reason == "the bound holds"),
        "{audit:?}"
    );
}

#[test]
fn found_carries_the_ref_the_time_and_each_outcome() {
    for (stronger, outcome) in [
        ("claim", Outcome::Holds),
        ("neither", Outcome::Split),
        ("negation", Outcome::Reversed),
    ] {
        let record = bound(stronger, "2026-12-16T10:00:00Z");
        let audit = audit_of(PATH, BLOB, proof_text(), std::slice::from_ref(&record));
        assert_eq!(
            audit,
            Audit::Found {
                reference: record.reference(),
                recorded: record.fields.recorded.clone(),
                outcome,
                weakest: String::from("one run only"),
                reason: String::from("the bound holds"),
            }
        );
    }
}

#[test]
fn the_newest_of_two_bound_audits_is_found() {
    let older = bound("negation", "2026-12-16T09:00:00Z");
    let newer = bound("claim", "2026-12-16T11:00:00Z");
    for records in [
        vec![older.clone(), newer.clone()],
        vec![newer.clone(), older.clone()],
    ] {
        let audit = audit_of(PATH, BLOB, proof_text(), &records);
        assert!(
            matches!(&audit, Audit::Found { reference, outcome: Outcome::Holds, .. } if *reference == newer.reference()),
            "{audit:?}"
        );
    }
}

#[test]
fn no_record_is_missing() {
    assert_eq!(audit_of(PATH, BLOB, proof_text(), &[]), Audit::Missing);
}

#[test]
fn a_choose_consult_is_ignored() {
    let packet = "Mode: choose\nTask: T895\nQuestion: Which?\nOptions:\nA. one\nB. two\n";
    let record = Record::new(
        at("2026-12-16T10:00:00Z"),
        packet,
        "```verdict\nranking: A, B\nmargin: clear\nreason: r\nweakest: w\n```\n",
    )
    .unwrap_or_else(|refusal| panic!("{refusal}"));
    assert_eq!(
        audit_of(PATH, BLOB, proof_text(), &[record]),
        Audit::Missing
    );
}

#[test]
fn a_reworded_claim_is_unbound() {
    let head =
        audit_packet(PATH, BLOB, proof_text()).replacen("proves its bound", "proves a bound", 1);
    let record = record_of(&head, "claim", "2026-12-16T10:00:00Z");
    let audit = audit_of(PATH, BLOB, proof_text(), std::slice::from_ref(&record));
    assert_eq!(
        audit,
        Audit::Unbound {
            reference: record.reference(),
            why: String::from(
                "words its claim or negation otherwise than team proof packet writes them"
            ),
        }
    );
}

#[test]
fn a_reworded_negation_is_unbound() {
    let head =
        audit_packet(PATH, BLOB, proof_text()).replacen("does not prove", "fails to prove", 1);
    let record = record_of(&head, "claim", "2026-12-16T10:00:00Z");
    assert!(matches!(
        audit_of(PATH, BLOB, proof_text(), &[record]),
        Audit::Unbound { .. }
    ));
}

#[test]
fn an_e1_that_is_not_the_proofs_bytes_is_unbound() {
    let other = proof_text().replacen("Bytes read", "Words read", 1);
    let record = record_of(
        &audit_packet(PATH, BLOB, &other),
        "claim",
        "2026-12-16T10:00:00Z",
    );
    let audit = audit_of(PATH, BLOB, proof_text(), std::slice::from_ref(&record));
    assert_eq!(
        audit,
        Audit::Unbound {
            reference: record.reference(),
            why: String::from("quotes as E1 other bytes than the proof at the head"),
        }
    );
}

#[test]
fn a_reworded_claim_and_another_e1_are_both_named() {
    let other = proof_text().replacen("Bytes read", "Words read", 1);
    let head = audit_packet(PATH, BLOB, &other).replacen("proves its bound", "proves a bound", 1);
    let record = record_of(&head, "claim", "2026-12-16T10:00:00Z");
    let audit = audit_of(PATH, BLOB, proof_text(), &[record]);
    assert!(
        matches!(&audit, Audit::Unbound { why, .. } if why.contains("claim or negation") && why.contains("E1")),
        "{audit:?}"
    );
}

#[test]
fn a_bound_audit_wins_over_a_newer_unbound_one() {
    let good = bound("claim", "2026-12-16T09:00:00Z");
    let head =
        audit_packet(PATH, BLOB, proof_text()).replacen("proves its bound", "proves a bound", 1);
    let loose = record_of(&head, "claim", "2026-12-16T12:00:00Z");
    let audit = audit_of(PATH, BLOB, proof_text(), &[loose, good.clone()]);
    assert!(
        matches!(&audit, Audit::Found { reference, .. } if *reference == good.reference()),
        "{audit:?}"
    );
}

#[test]
fn the_newest_unbound_audit_is_the_one_named() {
    let head = audit_packet(PATH, BLOB, proof_text());
    let older = record_of(
        &head.replacen("proves its bound", "proves a bound", 1),
        "claim",
        "2026-12-16T09:00:00Z",
    );
    let newer = record_of(
        &head.replacen("proves its bound", "proves bounds", 1),
        "claim",
        "2026-12-16T12:00:00Z",
    );
    let audit = audit_of(PATH, BLOB, proof_text(), &[newer.clone(), older]);
    assert!(
        matches!(&audit, Audit::Unbound { reference, .. } if *reference == newer.reference()),
        "{audit:?}"
    );
}

#[test]
fn an_audit_of_another_blob_is_stale() {
    let record = record_of(
        &audit_packet(PATH, OTHER_BLOB, proof_text()),
        "claim",
        "2026-12-16T10:00:00Z",
    );
    let audit = audit_of(PATH, BLOB, proof_text(), std::slice::from_ref(&record));
    assert_eq!(
        audit,
        Audit::Stale {
            reference: record.reference(),
            blob12: String::from("fedcba987654"),
        }
    );
}

#[test]
fn the_newest_stale_audit_is_the_one_named() {
    let older = record_of(
        &audit_packet(
            PATH,
            "1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a",
            proof_text(),
        ),
        "claim",
        "2026-12-16T09:00:00Z",
    );
    let newer = record_of(
        &audit_packet(PATH, OTHER_BLOB, proof_text()),
        "claim",
        "2026-12-16T12:00:00Z",
    );
    let audit = audit_of(PATH, BLOB, proof_text(), &[newer.clone(), older]);
    assert!(
        matches!(&audit, Audit::Stale { reference, .. } if *reference == newer.reference()),
        "{audit:?}"
    );
}

#[test]
fn an_audit_of_another_proof_is_missing() {
    let record = record_of(
        &audit_packet("docs/proofs/other.md", BLOB, proof_text()),
        "claim",
        "2026-12-16T10:00:00Z",
    );
    assert_eq!(
        audit_of(PATH, BLOB, proof_text(), &[record]),
        Audit::Missing
    );
}

#[test]
fn a_path_that_ends_in_this_path_is_another_proof() {
    let record = record_of(
        &audit_packet("docs/proofs/x-scan-cost.md", BLOB, proof_text()),
        "claim",
        "2026-12-16T10:00:00Z",
    );
    assert_eq!(
        audit_of(PATH, BLOB, proof_text(), &[record]),
        Audit::Missing
    );
    let record = record_of(
        &audit_packet("docs/proofs/scan-cost.md", BLOB, proof_text()),
        "claim",
        "2026-12-16T10:00:00Z",
    );
    assert!(matches!(
        audit_of("scan-cost.md", BLOB, proof_text(), &[record]),
        Audit::Missing
    ));
}

#[test]
fn a_proof_holding_quotes_and_blank_lines_is_quoted_whole_and_read_back_whole() {
    let text = with(
        "Run `scan .` on the repository.\n",
        "He said \"stop\" - then:\n\n\n\" - a line that looks like an end\n\nLast line.\n",
    );
    assert_eq!(problems(&text), Vec::<String>::new());
    let record = record_of(
        &audit_packet(PATH, BLOB, &text),
        "claim",
        "2026-12-16T10:00:00Z",
    );
    let audit = audit_of(PATH, BLOB, &text, &[record]);
    assert!(matches!(audit, Audit::Found { .. }), "{audit:?}");
}

#[test]
fn a_proof_that_ends_a_line_like_the_evidence_end_is_read_back_whole() {
    let text = with(
        "Run `scan .` on the repository.\n",
        &format!("Look: \" - {PATH} at {HEAD}\nafter\n"),
    );
    let record = record_of(
        &audit_packet(PATH, BLOB, &text),
        "claim",
        "2026-12-16T10:00:00Z",
    );
    assert!(matches!(
        audit_of(PATH, BLOB, &text, &[record]),
        Audit::Found { .. }
    ));
}

#[test]
fn the_e1_drops_one_final_new_line_only() {
    let text = format!("{GOOD}\n");
    let record = record_of(
        &audit_packet(PATH, BLOB, &text),
        "claim",
        "2026-12-16T10:00:00Z",
    );
    assert!(matches!(
        audit_of(PATH, BLOB, &text, std::slice::from_ref(&record)),
        Audit::Found { .. }
    ));
    assert!(matches!(
        audit_of(PATH, BLOB, GOOD, &[record]),
        Audit::Unbound { .. }
    ));
}

#[test]
fn a_record_with_no_e1_is_unbound() {
    let packet = format!(
        "Mode: audit\nTask: T895\nClaim: {}\nNegation: {}\nEvidence:\nE1. \"something else\"\nReasoning:\nNone.\n",
        claim_of(PATH, BLOB),
        negation_of(PATH, BLOB)
    );
    let record = record_of(&packet, "claim", "2026-12-16T10:00:00Z");
    assert!(matches!(
        audit_of(PATH, BLOB, proof_text(), &[record]),
        Audit::Unbound { .. }
    ));
}

fn template() -> String {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../templates/proof.md");
    std::fs::read_to_string(&path).unwrap_or_else(|why| panic!("{}: {why}", path.display()))
}

fn filled(template: &str) -> String {
    let values = [
        ("covers", "crates/team-model/src/proof.rs, bin/lib/"),
        ("task", "T895"),
        ("verified", "2026-12-17"),
        ("title", "A scan reads each byte at least once"),
    ];
    let mut text = template.to_owned();
    for (name, value) in values {
        let placeholder = format!("{{{{{name}}}}}");
        assert!(
            text.contains(&placeholder),
            "no {placeholder} in the template"
        );
        text = text.replace(&placeholder, value);
    }
    assert!(!text.contains("{{"), "a placeholder is left unfilled");
    text
}

fn with_a_line_in_each_section(text: &str) -> String {
    let mut out = String::new();
    for line in text.lines() {
        out.push_str(line);
        out.push('\n');
        if line.starts_with("## ") {
            out.push_str("A line of text.\n");
        }
    }
    out
}

#[test]
fn the_template_filled_and_given_a_line_in_each_section_has_no_shape_problem() {
    let text = with_a_line_in_each_section(&filled(&template()));
    assert_eq!(problems(&text), Vec::<String>::new());
    let proof = Proof::parse(&text).expect("a proof of the shape");
    assert_eq!(proof.task().as_str(), "T895");
}

#[test]
fn the_template_filled_is_refused_for_its_five_comment_only_sections() {
    let found = problems(&filled(&template()));
    assert_eq!(found.len(), 5, "{found:?}");
    for (name, problem) in ["Metric", "Model", "Bound", "Measurement", "Gap"]
        .iter()
        .zip(&found)
    {
        assert!(
            problem.ends_with(&format!("the section ## {name} has no text")),
            "{problem}"
        );
    }
}

#[test]
fn the_template_as_committed_is_refused_for_its_comment_only_sections() {
    let found = problems(&template());
    assert!(
        found
            .iter()
            .any(|problem| problem.ends_with("the section ## Gap has no text")),
        "{found:?}"
    );
}
