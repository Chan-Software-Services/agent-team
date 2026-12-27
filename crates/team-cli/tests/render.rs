#![cfg(test)]
#![cfg(unix)]
#![allow(
    clippy::expect_used,
    reason = "a failed expectation is the test's report"
)]

use std::process::{Command, Output};

use serde_json::{Value, json};

const LAUNCHER: &str = "/code/bin/team";

fn render(role: &str, launcher: &str) -> Output {
    Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["render-config", "mcp", "--role", role])
        .args(["--task", "T7", "--session", "T7-builder-04"])
        .args(["--launcher", launcher])
        .env_clear()
        .output()
        .expect("team runs")
}

fn printed(output: &Output, case: &str) -> Value {
    assert_eq!(output.status.code(), Some(0), "{case}: {output:?}");
    assert!(output.stderr.is_empty(), "{case}: {output:?}");
    let stdout = String::from_utf8(output.stdout.clone()).expect("utf-8");
    let line = stdout.strip_suffix('\n').expect("one line and a newline");
    assert!(!line.contains('\n'), "{case}: {stdout}");
    serde_json::from_str(line).expect("one JSON object")
}

fn refused(output: &Output, words: &str, case: &str) {
    assert_eq!(
        (output.status.code(), output.stdout.as_slice()),
        (Some(1), &b""[..]),
        "{case}: {output:?}"
    );
    let stderr = String::from_utf8(output.stderr.clone()).expect("utf-8");
    assert_eq!(stderr, format!("{words}\n"), "{case}");
}

fn team_server() -> Value {
    json!({
        "command": LAUNCHER,
        "args": ["mcp", "--task", "T7", "--session", "T7-builder-04"]
    })
}

#[test]
fn every_launched_role_but_topic_gets_the_team_server_alone() {
    let only_team = json!({"mcpServers": {"team": team_server()}});
    for (role, expected) in [
        ("planner", &only_team),
        ("builder", &only_team),
        ("reviewer", &only_team),
        ("ops", &only_team),
        ("topic", &json!({"mcpServers": {}})),
    ] {
        assert_eq!(printed(&render(role, LAUNCHER), role), *expected, "{role}");
    }
}

#[test]
fn an_unknown_role_or_a_relative_launcher_is_refused_with_one_line() {
    for word in [
        "coordinator",
        "assistant",
        "assistant-read",
        "Builder",
        "worker",
        "",
    ] {
        refused(
            &render(word, LAUNCHER),
            &format!("'{word}' is not a launch's role: planner, builder, reviewer, ops or topic"),
            word,
        );
    }
    refused(
        &render("builder", "bin/team"),
        "--launcher names bin/team, which is not an absolute path",
        "a relative launcher",
    );
}

#[test]
fn a_malformed_line_exits_2() {
    for words in [
        &["render-config"][..],
        &["render-config", "settings"],
        &["render-config", "mcp", "--role", "builder"],
        &[
            "render-config",
            "mcp",
            "--role",
            "builder",
            "--task",
            "T7",
            "--session",
            "T7-builder",
            "--worktree",
            "/work/tree",
            "--launcher",
            LAUNCHER,
        ],
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_team"))
            .args(words)
            .env_clear()
            .output()
            .expect("team runs");
        assert_eq!(output.status.code(), Some(2), "{words:?}");
        assert!(output.stdout.is_empty(), "{words:?}");
        assert!(!output.stderr.is_empty(), "{words:?}");
    }
}
