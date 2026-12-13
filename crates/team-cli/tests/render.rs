#![cfg(test)]
#![cfg(unix)]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use serde_json::{Value, json};

const LAUNCHER: &str = "/code/bin/team";

struct Tree {
    dir: tempfile::TempDir,
}

impl Tree {
    fn new() -> Self {
        let dir = tempfile::tempdir().expect("tempdir");
        for sub in ["home", "tree", "bin", "empty-bin"] {
            fs::create_dir_all(dir.path().join(sub)).expect("directory");
        }
        let stub = dir.path().join("bin/codegraph");
        fs::write(&stub, "#!/bin/sh\nexit 0\n").expect("stub");
        fs::set_permissions(&stub, fs::Permissions::from_mode(0o755)).expect("mode");
        Self { dir }
    }

    fn indexed() -> Self {
        let tree = Self::new();
        fs::create_dir_all(tree.root().join(".codegraph")).expect(".codegraph");
        fs::write(tree.root().join(".codegraph/codegraph.db"), b"").expect("db");
        tree
    }

    fn root(&self) -> PathBuf {
        self.dir.path().join("tree")
    }

    fn home(&self) -> PathBuf {
        self.dir.path().join("home")
    }

    fn with_codegraph(&self) -> OsString {
        self.dir.path().join("bin").into_os_string()
    }

    fn without_codegraph(&self) -> OsString {
        self.dir.path().join("empty-bin").into_os_string()
    }

    fn stub(&self) -> PathBuf {
        self.dir.path().join("bin/codegraph")
    }
}

fn render(role: &str, worktree: &Path, launcher: &Path, home: &Path, path: &OsString) -> Output {
    Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["render-config", "mcp", "--role", role])
        .args(["--task", "T7", "--session", "T7-builder-04"])
        .arg("--worktree")
        .arg(worktree)
        .arg("--launcher")
        .arg(launcher)
        .env_clear()
        .env("HOME", home)
        .env("PATH", path)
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

fn codegraph_server(program: &Path, worktree: &Path) -> Value {
    json!({
        "command": program,
        "args": ["serve", "--mcp", "--path", worktree, "--no-telemetry"],
        "env": {"CODEGRAPH_TELEMETRY": "0", "DO_NOT_TRACK": "1"},
        "alwaysLoad": true
    })
}

#[test]
fn each_role_in_an_indexed_worktree_with_codegraph_on_path_gets_its_servers() {
    let tree = Tree::indexed();
    let launcher = PathBuf::from(LAUNCHER);
    let codegraph = codegraph_server(&tree.stub(), &tree.root());
    for (role, expected) in [
        (
            "planner",
            json!({"mcpServers": {"team": team_server(), "codegraph": codegraph}}),
        ),
        (
            "builder",
            json!({"mcpServers": {"team": team_server(), "codegraph": codegraph}}),
        ),
        (
            "reviewer",
            json!({"mcpServers": {"team": team_server(), "codegraph": codegraph}}),
        ),
        ("ops", json!({"mcpServers": {"team": team_server()}})),
        ("topic", json!({"mcpServers": {}})),
    ] {
        let output = render(
            role,
            &tree.root(),
            &launcher,
            &tree.home(),
            &tree.with_codegraph(),
        );
        assert_eq!(printed(&output, role), expected, "{role}");
    }
}

#[test]
fn a_worktree_not_indexed_or_a_path_without_codegraph_gets_no_codegraph_server() {
    let launcher = PathBuf::from(LAUNCHER);
    let only_team = json!({"mcpServers": {"team": team_server()}});

    let indexed = Tree::indexed();
    let output = render(
        "builder",
        &indexed.root(),
        &launcher,
        &indexed.home(),
        &indexed.without_codegraph(),
    );
    assert_eq!(printed(&output, "no codegraph on PATH"), only_team);

    let bare = Tree::new();
    let output = render(
        "builder",
        &bare.root(),
        &launcher,
        &bare.home(),
        &bare.with_codegraph(),
    );
    assert_eq!(printed(&output, "no .codegraph"), only_team);

    fs::create_dir_all(bare.root().join(".codegraph")).expect(".codegraph");
    let output = render(
        "reviewer",
        &bare.root(),
        &launcher,
        &bare.home(),
        &bare.with_codegraph(),
    );
    assert_eq!(
        printed(&output, ".codegraph with no codegraph.db"),
        only_team
    );

    fs::write(bare.root().join(".codegraph/codegraph.db"), b"").expect("db");
    let output = render(
        "reviewer",
        &bare.root(),
        &launcher,
        &bare.home(),
        &bare.with_codegraph(),
    );
    assert_eq!(
        printed(&output, "indexed at last"),
        json!({"mcpServers": {
            "team": team_server(),
            "codegraph": codegraph_server(&bare.stub(), &bare.root())
        }})
    );
}

#[test]
fn an_unknown_role_a_relative_path_or_a_worktree_not_a_directory_is_refused_with_one_line() {
    let tree = Tree::indexed();
    let launcher = PathBuf::from(LAUNCHER);
    let home = tree.home();
    let path = tree.with_codegraph();
    let file = tree.dir.path().join("a-file");
    fs::write(&file, b"").expect("file");
    let missing = tree.dir.path().join("missing");

    refused(
        &render("coordinator", &tree.root(), &launcher, &home, &path),
        "'coordinator' is not a launch's role: planner, builder, reviewer, ops or topic",
        "an unknown role",
    );
    for word in ["assistant", "assistant-read", "Builder", "worker"] {
        refused(
            &render(word, &tree.root(), &launcher, &home, &path),
            &format!("'{word}' is not a launch's role: planner, builder, reviewer, ops or topic"),
            "a word that is no task launch's role",
        );
    }
    refused(
        &render("", &tree.root(), &launcher, &home, &path),
        "'' is not a launch's role: planner, builder, reviewer, ops or topic",
        "an empty role",
    );
    refused(
        &render("builder", Path::new("tree"), &launcher, &home, &path),
        "--worktree names tree, which is not an absolute path",
        "a relative worktree",
    );
    refused(
        &render("builder", &tree.root(), Path::new("bin/team"), &home, &path),
        "--launcher names bin/team, which is not an absolute path",
        "a relative launcher",
    );
    refused(
        &render("builder", &file, &launcher, &home, &path),
        &format!("the worktree {} is not a directory", file.display()),
        "a worktree that is a file",
    );
    refused(
        &render("builder", &missing, &launcher, &home, &path),
        &format!("the worktree {} is not a directory", missing.display()),
        "a missing worktree",
    );
}

#[test]
fn a_malformed_line_exits_2() {
    let tree = Tree::new();
    for words in [
        &["render-config"][..],
        &["render-config", "settings"],
        &["render-config", "mcp", "--role", "builder"],
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_team"))
            .args(words)
            .env_clear()
            .env("HOME", tree.home())
            .output()
            .expect("team runs");
        assert_eq!(output.status.code(), Some(2), "{words:?}");
        assert!(output.stdout.is_empty(), "{words:?}");
        assert!(!output.stderr.is_empty(), "{words:?}");
    }
}
