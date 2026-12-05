#![cfg(test)]
#![cfg(target_os = "linux")]

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

const GH: &str = r#"{"tool_name":"Bash","tool_input":{"command":"gh pr list"}}"#;
const PUSH: &str = r#"{"tool_name":"Bash","tool_input":{"command":"git push origin HEAD"}}"#;
const DISCORD: &str = r#"{"tool_name":"mcp__plugin_discord_discord__reply","tool_input":{}}"#;

struct Fixture {
    root: tempfile::TempDir,
}

impl Fixture {
    fn new() -> Self {
        let root = tempfile::tempdir().expect("tempdir");
        for dir in ["user/.local/state/agent-team", "records", "tmp"] {
            std::fs::create_dir_all(root.path().join(dir)).expect("dir");
        }
        Self { root }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.root.path().join(name)
    }

    fn state(&self, name: &str) -> PathBuf {
        self.path("user/.local/state/agent-team").join(name)
    }

    fn report(&self) -> String {
        std::fs::read_to_string(self.path("report.jsonl")).unwrap_or_default()
    }
}

fn lib() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib")
}

fn guard(fixture: &Fixture, words: &[&str], input: &str) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(words)
        .env("HOME", fixture.path("user"))
        .env("TEAM_HOME", fixture.path("records"))
        .env("TMPDIR", fixture.path("tmp"))
        .env("TEAM_LIB", lib())
        .env("TEAM_GUARD_REPORT", fixture.path("report.jsonl"))
        .env_remove("XDG_RUNTIME_DIR")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("team runs");
    let written = child
        .stdin
        .take()
        .expect("stdin")
        .write_all(input.as_bytes());
    if let Err(error) = written {
        assert_eq!(
            error.kind(),
            std::io::ErrorKind::BrokenPipe,
            "input written"
        );
    }
    child.wait_with_output().expect("team ends")
}

fn text(bytes: &[u8]) -> String {
    String::from_utf8(bytes.to_vec()).expect("utf-8")
}

#[test]
fn a_call_outside_the_fence_passes_with_no_words() {
    let fixture = Fixture::new();
    let output = guard(
        &fixture,
        &["guard", "fence"],
        r#"{"tool_name":"Read","tool_input":{"file_path":"/x"}}"#,
    );
    assert_eq!(output.status.code(), Some(0));
    assert_eq!(text(&output.stdout), "");
    assert_eq!(text(&output.stderr), "");
    assert_eq!(
        fixture.report(),
        "{\"guard\": \"team guard fence\", \"verdict\": \"pass\", \"checks\": [\"arguments\", \"input\"], \"at\": null}\n"
    );
}

#[test]
fn a_bash_call_with_no_trigger_passes_before_the_reader_runs() {
    let fixture = Fixture::new();
    let output = guard(
        &fixture,
        &["guard", "fence", "--coordinator"],
        r#"{"tool_name":"Bash","tool_input":{"command":"ls -la"}}"#,
    );
    assert_eq!(output.status.code(), Some(0));
    assert_eq!(text(&output.stderr), "");
    assert!(
        fixture
            .report()
            .contains("\"checks\": [\"arguments\", \"input\", \"command\", \"triggers\"]"),
        "{}",
        fixture.report()
    );
}

#[test]
fn unreadable_input_cannot_decide_at_input() {
    let fixture = Fixture::new();
    let output = guard(&fixture, &["guard", "fence"], "not json");
    assert_eq!(output.status.code(), Some(2));
    assert_eq!(
        text(&output.stderr),
        "Blocked: team guard fence could not read the hook's input (JSON with a tool_name); \
         a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.\n\
         team guard fence checks: arguments, input; could not decide at input.\n"
    );
}

#[test]
fn a_fenced_machine_refuses_the_lease_decided_calls_by_role() {
    let fixture = Fixture::new();
    std::fs::write(fixture.state("fenced"), "").expect("fenced");
    for (words, input) in [
        (&["guard", "fence"][..], PUSH),
        (&["guard", "fence", "--coordinator"][..], PUSH),
        (&["guard", "fence", "--assistant"][..], DISCORD),
    ] {
        let output = guard(&fixture, words, input);
        let said = text(&output.stderr);
        assert_eq!(output.status.code(), Some(2), "{words:?}: {said}");
        assert!(said.starts_with("Blocked: "), "{words:?}: {said}");
        assert!(
            said.lines()
                .nth(1)
                .is_some_and(|line| line.starts_with("team guard fence checks: ")),
            "{words:?}: {said}"
        );
    }
}

#[test]
fn malformed_arguments_print_the_usage_and_exit_2() {
    let fixture = Fixture::new();
    for words in [
        &["guard", "fence", "--worker"][..],
        &["guard", "fence", "--coordinator", "--assistant"][..],
        &["guard", "fence", "extra"][..],
    ] {
        let output = guard(&fixture, words, GH);
        assert_eq!(output.status.code(), Some(2), "{words:?}");
        assert_eq!(
            text(&output.stderr),
            "team guard fence: usage: team guard fence [--coordinator | --assistant]\n\
             team guard fence checks: arguments; could not decide at arguments.\n",
            "{words:?}"
        );
    }
}

#[test]
fn guard_fence_help_exits_0() {
    let fixture = Fixture::new();
    let output = guard(&fixture, &["guard", "fence", "--help"], "");
    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert!(text(&output.stdout).contains("--coordinator"));
}
