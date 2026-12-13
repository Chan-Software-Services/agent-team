#![cfg(test)]

use proptest::prelude::*;
use team_model::chain::{Break, carries_v, last_line, prev, sha256_hex, verify};

const NOTHING: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

fn legacy(ledger: &mut Vec<u8>, task: &str) {
    ledger.extend_from_slice(
        format!(r#"{{"ts":"2026-11-01T00:00:00Z","task":"{task}","event":"queued"}}"#).as_bytes(),
    );
    ledger.push(b'\n');
}

fn chained(ledger: &mut Vec<u8>, task: &str) -> String {
    let line = format!(
        r#"{{"ts":"2026-12-01T00:00:00Z","task":"{task}","event":"queued","v":1,"prev":"{}"}}"#,
        prev(ledger)
    );
    ledger.extend_from_slice(line.as_bytes());
    ledger.push(b'\n');
    line
}

fn breaks(ledger: &[u8]) -> Vec<(usize, String)> {
    verify(ledger)
        .into_iter()
        .map(|Break { line, problem }| (line, problem))
        .collect()
}

#[test]
fn sha256_hex_is_lowercase_hex_of_the_bytes() {
    assert_eq!(sha256_hex(b""), NOTHING);
    assert_eq!(
        sha256_hex(b"abc"),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    );
}

#[test]
fn a_line_carries_v_when_it_is_an_object_holding_v() {
    assert!(carries_v(br#"{"v":1,"prev":"x"}"#));
    assert!(carries_v(br#"{"ts":"x","v":"odd"}"#));
    assert!(!carries_v(br#"{"ts":"x"}"#));
    assert!(!carries_v(br#"["v"]"#));
    assert!(!carries_v(b"not json, v"));
    assert!(!carries_v(b""));
}

#[test]
fn the_last_line_is_the_last_whole_line_without_its_newline() {
    assert_eq!(last_line(b""), None);
    assert_eq!(last_line(b"a\n"), Some(&b"a"[..]));
    assert_eq!(last_line(b"a\nbc\n"), Some(&b"bc"[..]));
    assert_eq!(last_line(b"a\n\n"), Some(&b""[..]));
}

#[test]
fn an_empty_ledger_gives_the_hash_of_nothing() {
    assert_eq!(prev(b""), NOTHING);
}

#[test]
fn after_a_version_0_line_prev_hashes_every_byte_before() {
    let mut ledger = Vec::new();
    legacy(&mut ledger, "T1");
    legacy(&mut ledger, "T2");
    assert_eq!(prev(&ledger), sha256_hex(&ledger));
}

#[test]
fn after_a_chained_line_prev_hashes_that_line_alone() {
    let mut ledger = Vec::new();
    legacy(&mut ledger, "T1");
    let line = chained(&mut ledger, "T1");
    assert_eq!(prev(&ledger), sha256_hex(line.as_bytes()));
    assert_ne!(prev(&ledger), sha256_hex(&ledger));
}

#[test]
fn an_empty_ledger_verifies() {
    assert_eq!(breaks(b""), vec![]);
}

#[test]
fn a_chain_after_version_0_lines_verifies() {
    let mut ledger = Vec::new();
    legacy(&mut ledger, "T1");
    legacy(&mut ledger, "T2");
    chained(&mut ledger, "T1");
    chained(&mut ledger, "T2");
    chained(&mut ledger, "T3");
    assert_eq!(breaks(&ledger), vec![]);
}

#[test]
fn a_chain_from_the_first_line_verifies() {
    let mut ledger = Vec::new();
    chained(&mut ledger, "T1");
    chained(&mut ledger, "T2");
    assert_eq!(breaks(&ledger), vec![]);
}

#[test]
fn a_rewritten_middle_line_is_named_at_the_line_after_it() {
    let mut ledger = Vec::new();
    legacy(&mut ledger, "T1");
    chained(&mut ledger, "T1");
    let middle = chained(&mut ledger, "T2");
    let after = chained(&mut ledger, "T3");
    let held = after
        .split(r#""prev":""#)
        .nth(1)
        .and_then(|rest| rest.split('"').next())
        .expect("the line holds its prev")
        .to_owned();
    let rewritten = middle.replace("T2", "T9");
    let text = String::from_utf8(ledger)
        .expect("the ledger is text")
        .replace(&middle, &rewritten);
    assert_eq!(
        breaks(text.as_bytes()),
        vec![(
            4,
            format!(
                "prev is {held}, but the line before hashes to {}",
                sha256_hex(rewritten.as_bytes())
            )
        )]
    );
}

#[test]
fn a_rewritten_version_0_line_is_named_at_the_first_chained_line() {
    let mut ledger = Vec::new();
    legacy(&mut ledger, "T1");
    legacy(&mut ledger, "T2");
    let held = sha256_hex(&ledger);
    chained(&mut ledger, "T1");
    let text = String::from_utf8(ledger)
        .expect("the ledger is text")
        .replacen("T2", "T8", 1);
    let mut rewritten = Vec::new();
    legacy(&mut rewritten, "T1");
    legacy(&mut rewritten, "T8");
    assert_eq!(
        breaks(text.as_bytes()),
        vec![(
            3,
            format!(
                "prev is {held}, but the ledger before it hashes to {}",
                sha256_hex(&rewritten)
            )
        )]
    );
}

#[test]
fn a_version_0_line_after_the_chain_began_is_named() {
    let mut ledger = Vec::new();
    legacy(&mut ledger, "T1");
    chained(&mut ledger, "T1");
    chained(&mut ledger, "T2");
    legacy(&mut ledger, "T3");
    chained(&mut ledger, "T4");
    legacy(&mut ledger, "T5");
    assert_eq!(
        breaks(&ledger),
        vec![
            (
                4,
                "carries no v after the chain began at line 2, so it was written outside the Rust append"
                    .to_owned()
            ),
            (
                6,
                "carries no v after the chain began at line 2, so it was written outside the Rust append"
                    .to_owned()
            ),
        ]
    );
}

#[test]
fn a_line_that_is_not_json_after_the_chain_began_carries_no_v() {
    let mut ledger = Vec::new();
    chained(&mut ledger, "T1");
    ledger.extend_from_slice(b"\n");
    chained(&mut ledger, "T2");
    assert_eq!(
        breaks(&ledger),
        vec![(
            2,
            "carries no v after the chain began at line 1, so it was written outside the Rust append"
                .to_owned()
        )]
    );
}

#[test]
fn a_chained_line_with_no_prev_or_one_not_a_string_says_so() {
    let mut ledger = Vec::new();
    ledger.extend_from_slice(b"{\"task\":\"T1\",\"v\":1}\n");
    ledger.extend_from_slice(b"{\"task\":\"T1\",\"v\":1,\"prev\":7}\n");
    let first = b"{\"task\":\"T1\",\"v\":1}";
    assert_eq!(
        breaks(&ledger),
        vec![
            (
                1,
                format!("prev is null, but the ledger before it hashes to {NOTHING}")
            ),
            (
                2,
                format!(
                    "prev is 7, but the line before hashes to {}",
                    sha256_hex(first)
                )
            ),
        ]
    );
}

#[test]
fn a_torn_last_line_counts_as_a_line() {
    let mut ledger = Vec::new();
    chained(&mut ledger, "T1");
    ledger.extend_from_slice(b"{\"task\":\"T2\",\"v\"");
    assert_eq!(
        breaks(&ledger),
        vec![(
            2,
            "carries no v after the chain began at line 1, so it was written outside the Rust append"
                .to_owned()
        )]
    );
}

proptest! {
    #[test]
    fn any_one_byte_changed_gives_a_break_or_another_chain_head(
        legacy_lines in 0_usize..4,
        chained_lines in 1_usize..5,
        at in any::<prop::sample::Index>(),
        byte in prop_oneof![any::<u8>(), Just(b'\n'), Just(b' '), Just(b'"')],
    ) {
        let mut ledger = Vec::new();
        for task in 0..legacy_lines {
            legacy(&mut ledger, &format!("T{task}"));
        }
        for task in 0..chained_lines {
            chained(&mut ledger, &format!("T{task}"));
        }
        prop_assert_eq!(breaks(&ledger), vec![]);
        let head = prev(&ledger);
        let at = at.index(ledger.len());
        prop_assume!(ledger[at] != byte);
        ledger[at] = byte;
        prop_assert!(!breaks(&ledger).is_empty() || prev(&ledger) != head);
    }
}

proptest! {
    #[test]
    fn a_flipped_byte_before_the_head_line_breaks_the_chain(
        legacy_lines in 0_usize..4,
        chained_lines in 1_usize..5,
        at in any::<prop::sample::Index>(),
        mask in 1_u8..=255,
    ) {
        prop_assume!(legacy_lines + chained_lines >= 2);
        let mut ledger = Vec::new();
        for task in 0..legacy_lines {
            legacy(&mut ledger, &format!("T{task}"));
        }
        for task in 0..chained_lines {
            chained(&mut ledger, &format!("T{task}"));
        }
        prop_assert_eq!(breaks(&ledger), vec![]);
        let head = last_line(&ledger).expect("a head line").to_vec();
        let before = ledger.len() - head.len() - 2;
        let at = at.index(before);
        ledger[at] ^= mask;
        prop_assert!(!breaks(&ledger).is_empty(), "byte {at} xor {mask}");
        prop_assert_eq!(last_line(&ledger), Some(&head[..]));
    }
}

const SHA256SUM_LEDGER: &str = include_str!("fixtures/chain-sha256sum.jsonl");

#[test]
fn a_ledger_hashed_by_sha256sum_verifies_and_its_head_is_what_sha256sum_gave() {
    assert_eq!(breaks(SHA256SUM_LEDGER.as_bytes()), vec![]);
    assert_eq!(
        sha256_hex(SHA256SUM_LEDGER.as_bytes()),
        "243d2ffb6c459d9eb81caa6d726901d01a228d417dade49b561cbf5e44fd21a7"
    );
    assert_eq!(
        prev(SHA256SUM_LEDGER.as_bytes()),
        "3f1d399492b0c2445029da8554cd3811d79aea9662f789931baaafb36b30ef97"
    );
}
