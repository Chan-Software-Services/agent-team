#![cfg(test)]
#![cfg(unix)]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

use serde_json::{Value, json};

const MIB: usize = 1 << 20;

type Case<'a> = (&'a str, Option<&'a str>, Option<&'a Path>, Vec<u8>);

struct Tree {
    dir: tempfile::TempDir,
}

impl Tree {
    fn git() -> Self {
        let dir = tempfile::tempdir().expect("tempdir");
        let status = Command::new("git")
            .args(["init", "-q"])
            .arg(dir.path().join("tree"))
            .status()
            .expect("git runs");
        assert!(status.success(), "git init");
        fs::create_dir_all(dir.path().join("home")).expect("home");
        fs::create_dir_all(dir.path().join("tree/src/deep")).expect("src");
        Self { dir }
    }

    fn indexed() -> Self {
        let tree = Self::git();
        tree.index();
        tree
    }

    fn index(&self) {
        fs::create_dir_all(self.root().join(".codegraph")).expect(".codegraph");
        fs::write(self.root().join(".codegraph/codegraph.db"), b"").expect("db");
    }

    fn root(&self) -> PathBuf {
        self.dir.path().join("tree")
    }

    fn home(&self) -> PathBuf {
        self.dir.path().join("home")
    }
}

fn event(tool: &str, command: &str, cwd: &Path) -> String {
    json!({
        "session_id": "s",
        "hook_event_name": "PreToolUse",
        "tool_name": tool,
        "tool_input": {"command": command},
        "cwd": cwd,
    })
    .to_string()
}

fn run(role: Option<&str>, home: Option<&Path>, input: &[u8]) -> Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_team"));
    command
        .args(["hook", "codegraph-reminder"])
        .env_remove("AGENT_TEAM_ROLE")
        .env_remove("HOME")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(role) = role {
        command.env("AGENT_TEAM_ROLE", role);
    }
    if let Some(home) = home {
        command.env("HOME", home);
    }
    let mut child = command.spawn().expect("team runs");
    let written = child.stdin.take().expect("stdin").write_all(input);
    if let Err(error) = written {
        assert_eq!(
            error.kind(),
            std::io::ErrorKind::BrokenPipe,
            "input written"
        );
    }
    child.wait_with_output().expect("team ends")
}

fn reminded(output: &Output) -> Value {
    assert_eq!(output.status.code(), Some(0));
    assert!(output.stderr.is_empty(), "{output:?}");
    let stdout = String::from_utf8(output.stdout.clone()).expect("utf-8");
    let line = stdout.strip_suffix('\n').expect("one line and a newline");
    assert!(!line.contains('\n'), "{stdout}");
    serde_json::from_str(line).expect("one JSON object")
}

fn silent(output: &Output, case: &str) {
    assert_eq!(
        (
            output.status.code(),
            output.stdout.as_slice(),
            output.stderr.as_slice()
        ),
        (Some(0), &b""[..], &b""[..]),
        "{case}"
    );
}

#[test]
fn a_workers_recursive_search_of_an_indexed_worktree_gets_the_reminder() {
    let tree = Tree::indexed();
    for role in ["builder", "planner", "reviewer"] {
        let output = run(
            Some(role),
            Some(&tree.home()),
            event("Bash", "grep -rn foo src", &tree.root()).as_bytes(),
        );
        let value = reminded(&output);
        assert_eq!(
            value,
            json!({
                "hookSpecificOutput": {
                    "hookEventName": "PreToolUse",
                    "additionalContext": "CodeGraph: this worktree is indexed, so the codegraph_explore tool, or codegraph explore \"foo\", finds where code is and what calls it in one call; grep stays right for literal text, config and files CodeGraph does not index (bash, Markdown).",
                }
            }),
            "{role}"
        );
        assert!(!String::from_utf8_lossy(&output.stdout).contains("permissionDecision"));
    }
}

#[test]
fn the_root_is_the_nearest_ancestor_holding_git_as_a_directory_or_a_file() {
    let tree = Tree::indexed();
    let output = run(
        Some("builder"),
        Some(&tree.home()),
        event("Bash", "rg foo", &tree.root().join("src/deep")).as_bytes(),
    );
    reminded(&output);

    let linked = tree.dir.path().join("linked");
    fs::create_dir_all(linked.join(".codegraph")).expect("linked");
    fs::create_dir_all(linked.join("src")).expect("linked src");
    fs::write(linked.join(".git"), "gitdir: /elsewhere/.git/worktrees/x\n").expect(".git file");
    fs::write(linked.join(".codegraph/codegraph.db"), b"").expect("db");
    let output = run(
        Some("builder"),
        Some(&tree.home()),
        event("Bash", "grep -r foo .", &linked.join("src")).as_bytes(),
    );
    reminded(&output);
}

#[test]
fn anything_else_adds_nothing_and_exits_0() {
    let tree = Tree::indexed();
    let home = tree.home();
    let root = tree.root();
    let bash = |command: &str| event("Bash", command, &root);
    let due = bash("grep -rn foo src");
    let cases: Vec<Case<'_>> = vec![
        ("an ops", Some("ops"), Some(&home), due.clone().into_bytes()),
        (
            "a topic",
            Some("topic"),
            Some(&home),
            due.clone().into_bytes(),
        ),
        ("an unset role", None, Some(&home), due.clone().into_bytes()),
        (
            "an empty role",
            Some(""),
            Some(&home),
            due.clone().into_bytes(),
        ),
        (
            "a coordinator",
            Some("coordinator"),
            Some(&home),
            due.clone().into_bytes(),
        ),
        (
            "a non-Bash tool",
            Some("builder"),
            Some(&home),
            event("Grep", "grep -rn foo src", &root).into_bytes(),
        ),
        (
            "a non-recursive grep",
            Some("builder"),
            Some(&home),
            bash("grep -n foo src/a.rs").into_bytes(),
        ),
        (
            "an outside path",
            Some("builder"),
            Some(&home),
            bash("grep -rn foo /etc").into_bytes(),
        ),
        (
            "a filtered-away search",
            Some("builder"),
            Some(&home),
            bash("grep -rn --include=*.md foo src").into_bytes(),
        ),
        (
            "malformed JSON",
            Some("builder"),
            Some(&home),
            b"{\"tool_name\": \"Bash\"".to_vec(),
        ),
        ("an empty input", Some("builder"), Some(&home), Vec::new()),
        (
            "a missing HOME",
            Some("builder"),
            None,
            due.clone().into_bytes(),
        ),
    ];
    for (case, role, home, input) in cases {
        silent(&run(role, home, &input), case);
    }
}

#[test]
fn input_over_1_mib_adds_nothing_and_input_at_it_is_read() {
    let tree = Tree::indexed();
    let due = event("Bash", "grep -rn foo src", &tree.root());
    let padded = |size: usize| {
        let mut bytes = due.clone().into_bytes();
        bytes.resize(size, b' ');
        bytes
    };
    reminded(&run(Some("builder"), Some(&tree.home()), &padded(MIB)));
    silent(
        &run(Some("builder"), Some(&tree.home()), &padded(MIB + 1)),
        "stdin over 1 MiB",
    );
}

#[test]
fn a_worktree_not_indexed_adds_nothing() {
    let tree = Tree::git();
    let due = event("Bash", "grep -rn foo src", &tree.root());
    silent(
        &run(Some("builder"), Some(&tree.home()), due.as_bytes()),
        "no .codegraph",
    );
    fs::create_dir_all(tree.root().join(".codegraph")).expect(".codegraph");
    silent(
        &run(Some("builder"), Some(&tree.home()), due.as_bytes()),
        ".codegraph with no codegraph.db",
    );
    fs::create_dir_all(tree.root().join(".codegraph/codegraph.db")).expect("a directory");
    silent(
        &run(Some("builder"), Some(&tree.home()), due.as_bytes()),
        "codegraph.db a directory",
    );
    fs::remove_dir(tree.root().join(".codegraph/codegraph.db")).expect("removed");
    tree.index();
    reminded(&run(Some("builder"), Some(&tree.home()), due.as_bytes()));
}

#[test]
fn a_cwd_under_no_git_entry_adds_nothing() {
    let dir = tempfile::tempdir().expect("tempdir");
    let plain = dir.path().join("plain");
    fs::create_dir_all(plain.join(".codegraph")).expect("plain");
    fs::write(plain.join(".codegraph/codegraph.db"), b"").expect("db");
    silent(
        &run(
            Some("builder"),
            Some(dir.path()),
            event("Bash", "grep -rn foo .", &plain).as_bytes(),
        ),
        "no .git above the cwd",
    );
}

#[test]
fn a_malformed_hook_line_adds_nothing_and_exits_0() {
    let tree = Tree::indexed();
    let due = event("Bash", "grep -rn foo src", &tree.root());
    for words in [
        &["hook"][..],
        &["hook", "codegraph-reminder", "--json"],
        &["hook", "other"],
    ] {
        let mut child = Command::new(env!("CARGO_BIN_EXE_team"))
            .args(words)
            .env("AGENT_TEAM_ROLE", "builder")
            .env("HOME", tree.home())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("team runs");
        let _ignored = child.stdin.take().expect("stdin").write_all(due.as_bytes());
        silent(
            &child.wait_with_output().expect("team ends"),
            &words.join(" "),
        );
    }
}
