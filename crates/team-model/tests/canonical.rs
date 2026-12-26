#![cfg(test)]

use std::path::PathBuf;

use serde_json::{Value, json};
use team_model::canonical::{REPO_MOVES_JSON, RepoMoves, as_read};

fn fixture() -> Value {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/canonical.json");
    let text = std::fs::read_to_string(&path)
        .unwrap_or_else(|error| panic!("cannot read {}: {error}", path.display()));
    serde_json::from_str(&text).unwrap_or_else(|error| panic!("not JSON: {error}"))
}

fn pairs(section: &str) -> Vec<(Value, Value)> {
    fixture()[section]
        .as_array()
        .into_iter()
        .flatten()
        .map(|pair| (pair[0].clone(), pair[1].clone()))
        .collect()
}

fn text(value: &Value) -> &str {
    value
        .as_str()
        .unwrap_or_else(|| panic!("{value} is no string"))
}

#[test]
fn the_embedded_moves_are_bin_lib_repo_moves_json_and_parse() {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib/repo-moves.json");
    assert_eq!(
        std::fs::read_to_string(path).unwrap_or_default(),
        REPO_MOVES_JSON
    );
    let moves = RepoMoves::embedded();
    assert!(RepoMoves::parse(REPO_MOVES_JSON).is_ok_and(|parsed| &parsed == moves));
    assert!(!moves.moves.is_empty());
    for one in &moves.moves {
        assert_eq!(RepoMoves::embedded().canonical_repo(&one.from), one.to);
        assert_eq!(RepoMoves::embedded().canonical_repo(&one.to), one.to);
    }
}

#[test]
fn canonical_repo_gives_jqs_answer_in_any_case() {
    let cases = pairs("repos");
    assert!(!cases.is_empty());
    for (repo, want) in cases {
        assert_eq!(
            RepoMoves::embedded().canonical_repo(text(&repo)),
            text(&want),
            "{repo}"
        );
    }
}

#[test]
fn canonical_url_rewrites_a_moved_github_repo_keeping_the_rest_and_leaves_every_other_string() {
    let cases = pairs("urls");
    assert!(cases.len() > 10);
    for (url, want) in cases {
        assert_eq!(
            RepoMoves::embedded().canonical_url(text(&url)),
            text(&want),
            "{url}"
        );
    }
}

#[test]
fn canonical_text_rewrites_a_moved_repo_only_where_its_name_ends() {
    let cases = pairs("texts");
    assert!(cases.len() > 10);
    for (line, want) in cases {
        assert_eq!(
            RepoMoves::embedded().canonical_text(text(&line)),
            text(&want),
            "{line}"
        );
    }
}

#[test]
fn canonical_event_rewrites_only_an_events_url_string() {
    let cases = pairs("events");
    assert!(!cases.is_empty());
    for (event, want) in cases {
        assert_eq!(
            RepoMoves::embedded().canonical_event(&event),
            want,
            "{event}"
        );
    }
}

fn chain() -> RepoMoves {
    RepoMoves::parse(
        r#"{"moves": [
            {"from": "a/one", "to": "b/one", "on": "2026-11-01"},
            {"from": "b/one", "to": "c/one", "on": "2026-11-02"},
            {"from": "x/loop", "to": "y/loop", "on": "2026-11-03"},
            {"from": "y/loop", "to": "x/loop", "on": "2026-11-04"},
            {"from": "d.e/f.g", "to": "h/i", "on": "2026-11-05"}
        ]}"#,
    )
    .unwrap_or_default()
}

#[test]
fn a_chain_of_moves_ends_at_its_last_repo_and_a_cycle_ends_after_one_step_per_move() {
    let moves = chain();
    assert_eq!(moves.moves.len(), 5);
    assert_eq!(moves.canonical_repo("a/one"), "c/one");
    assert_eq!(moves.canonical_repo("A/One"), "c/one");
    assert_eq!(moves.canonical_repo("b/one"), "c/one");
    assert_eq!(moves.canonical_repo("x/loop"), "y/loop");
    assert_eq!(moves.canonical_repo("y/loop"), "x/loop");
    assert_eq!(
        moves.canonical_url("https://github.com/a/one/pull/1"),
        "https://github.com/c/one/pull/1"
    );
    assert_eq!(
        moves.canonical_text("https://github.com/a/one and https://github.com/b/one."),
        "https://github.com/c/one and https://github.com/c/one."
    );
    assert_eq!(
        moves.canonical_text("https://github.com/d.e/f.g/ https://github.com/dxe/fxg/"),
        "https://github.com/h/i/ https://github.com/dxe/fxg/"
    );
    assert_eq!(
        moves.canonical_event(&json!({"url": "https://github.com/b/one/pull/2", "head": "1"})),
        json!({"url": "https://github.com/c/one/pull/2", "head": "1"})
    );
}

#[test]
fn no_moves_leave_every_string_as_it_is() {
    let moves = RepoMoves::default();
    assert_eq!(moves.canonical_repo("a/one"), "a/one");
    assert_eq!(
        moves.canonical_url("https://github.com/a/one"),
        "https://github.com/a/one"
    );
    assert_eq!(
        moves.canonical_text("https://github.com/a/one"),
        "https://github.com/a/one"
    );
    assert!(RepoMoves::parse("{}").is_err());
}

#[test]
fn a_line_reads_in_the_current_names_with_its_url_under_the_current_owner() {
    let line = json!({"ts": "2026-10-22T01:00:00Z", "task": "T12", "event": "thread",
        "discord_thread": "11", "url": "https://github.com/chanjdaniel/agent-team/pull/7"});
    let read = as_read(&line);
    assert_eq!(read["event"], json!("conversation"));
    assert_eq!(
        read["url"],
        json!("https://github.com/Chan-Software-Services/agent-team/pull/7")
    );
}
