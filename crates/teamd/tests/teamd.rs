#![cfg(test)]
#![cfg(target_os = "linux")]

use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};

use serde_json::{Value, json};
use team_model::chain::sha256_hex;

const CONTRACT: &str = include_str!("../../../bin/lib/ledger-contract.json");
const LIFECYCLE: &str = include_str!("../../../bin/lib/lifecycle.json");
const NOTHING: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;
const DONE: &str =
    r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"done","role":"builder","session":"s1"}"#;
const DONE_PROBLEM: &str = "T1 is not opened (no opened event), and it takes only thread and opened before its opened, not done";

static HOMES: AtomicUsize = AtomicUsize::new(0);

struct Root(PathBuf);

impl Root {
    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for Root {
    fn drop(&mut self) {
        let _ignored = fs::remove_dir_all(&self.0);
    }
}

struct Home {
    root: Root,
}

impl Home {
    fn new() -> Home {
        let number = HOMES.fetch_add(1, Ordering::SeqCst);
        let path = Path::new(env!("CARGO_TARGET_TMPDIR"))
            .join(format!("teamd-{}-{number}", std::process::id()));
        let _ignored = fs::remove_dir_all(&path);
        fs::create_dir_all(path.join("records")).expect("the team home");
        Home { root: Root(path) }
    }

    fn records(&self) -> PathBuf {
        self.root.path().join("records")
    }

    fn ledger(&self) -> PathBuf {
        self.records().join("ledger.jsonl")
    }

    fn text(&self) -> String {
        fs::read_to_string(self.ledger()).expect("the ledger reads")
    }

    fn teamd(&self, arguments: &[&str], stdin: &str, environment: &[(&str, &str)]) -> Output {
        let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
        command
            .args(arguments)
            .env_clear()
            .env("HOME", self.root.path())
            .env("TEAM_HOME", self.records())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        for (name, value) in environment {
            command.env(name, value);
        }
        let mut child = command.spawn().expect("teamd runs");
        child
            .stdin
            .take()
            .expect("its stdin")
            .write_all(stdin.as_bytes())
            .expect("the input is written");
        child.wait_with_output().expect("teamd ends")
    }
}

fn said(output: &Output) -> (Option<i32>, String, String) {
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

fn hold(path: &Path) -> File {
    let file = OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
        .expect("the lock file opens");
    file.lock().expect("the test takes the lock");
    file
}

#[test]
fn generate_prints_the_committed_files_exactly() {
    let home = Home::new();
    assert_eq!(
        said(&home.teamd(&["generate", "contract"], "", &[])),
        (Some(0), CONTRACT.to_owned(), String::new())
    );
    assert_eq!(
        said(&home.teamd(&["generate", "lifecycle"], "", &[])),
        (Some(0), LIFECYCLE.to_owned(), String::new())
    );
}

#[test]
fn append_prints_the_bookkeeping_and_writes_a_chained_line() {
    let home = Home::new();
    let output = home.teamd(
        &["ledger", "append", "--writer", "team-run-approved"],
        &format!("{RAN}\n"),
        &[],
    );
    assert_eq!(
        said(&output),
        (Some(0), "true false T1 ran\n".to_owned(), String::new())
    );
    let line = format!(
        "{},\"v\":1,\"prev\":\"{NOTHING}\"}}",
        RAN.trim_end_matches('}')
    );
    assert_eq!(home.text(), format!("{line}\n"));
    let output = home.teamd(
        &[
            "ledger",
            "append",
            "--writer",
            "team-run-approved",
            "--wait",
            "1",
        ],
        RAN,
        &[],
    );
    assert_eq!(said(&output).0, Some(0));
    assert!(
        home.text()
            .ends_with(&format!("\"prev\":\"{}\"}}\n", sha256_hex(line.as_bytes())))
    );
}

#[test]
fn a_refused_append_says_why_on_stderr_and_exits_1() {
    let home = Home::new();
    let output = home.teamd(&["ledger", "append", "--writer", "team-log"], RAN, &[]);
    assert_eq!(
        said(&output),
        (
            Some(1),
            String::new(),
            "refusing a ledger event: ran events are written by team-run-approved, not team-log\n"
                .to_owned()
        )
    );
    assert!(!home.ledger().exists());
}

#[test]
fn lifecycle_warnings_go_to_stderr_and_lifecycle_from_comes_from_the_environment() {
    let home = Home::new();
    let output = home.teamd(
        &["ledger", "append", "--writer", "team-log"],
        DONE,
        &[("TEAM_LIFECYCLE_FROM", "null")],
    );
    assert_eq!(
        said(&output),
        (
            Some(0),
            "false true T1 done\n".to_owned(),
            format!(
                "team-log: lifecycle: {DONE_PROBLEM} (logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, not set yet)\n"
            )
        )
    );
    let output = home.teamd(
        &["ledger", "append", "--writer", "team-log"],
        &DONE.replace("T1", "T2"),
        &[("TEAM_LIFECYCLE_FROM", "2026-11-30T00:00:00Z")],
    );
    assert_eq!(said(&output).0, Some(1));
    let output = home.teamd(
        &["ledger", "append", "--writer", "team-log"],
        &DONE.replace("T1", "T3"),
        &[],
    );
    assert_eq!(
        said(&output),
        (
            Some(1),
            String::new(),
            format!(
                "refusing a ledger event: lifecycle: {}\n",
                DONE_PROBLEM.replace("T1", "T3")
            )
        )
    );
    assert_eq!(home.text().lines().count(), 1);
}

#[test]
fn a_lock_held_past_the_wait_exits_75() {
    let home = Home::new();
    let held = hold(&home.records().join("ledger.jsonl.lock"));
    let output = home.teamd(
        &[
            "ledger",
            "append",
            "--writer",
            "team-run-approved",
            "--wait",
            "1",
        ],
        RAN,
        &[],
    );
    assert_eq!(
        said(&output),
        (
            Some(75),
            String::new(),
            "could not take the ledger's lock within 1s\n".to_owned()
        )
    );
    drop(held);
}

#[test]
fn a_torn_last_line_exits_70() {
    let home = Home::new();
    fs::write(home.ledger(), "{\"task\":\"T1\"}\n{\"ta").expect("written");
    let output = home.teamd(
        &["ledger", "append", "--writer", "team-run-approved"],
        RAN,
        &[],
    );
    assert_eq!(
        said(&output),
        (
            Some(70),
            String::new(),
            "the ledger's last line is torn at byte 14: append nothing until it is mended by hand\n"
                .to_owned()
        )
    );
}

#[test]
fn a_team_home_that_cannot_be_written_exits_75() {
    let home = Home::new();
    let gone = home.records().join("gone");
    let output = home.teamd(
        &["ledger", "append", "--writer", "team-run-approved"],
        RAN,
        &[("TEAM_HOME", gone.to_str().expect("a UTF-8 path"))],
    );
    assert_eq!(
        said(&output),
        (
            Some(75),
            String::new(),
            format!(
                "could not append the event to the ledger under its lock, {}/ledger.jsonl.lock\n",
                gone.display()
            )
        )
    );
}

#[test]
fn no_team_home_refuses_with_team_shs_words() {
    let home = Home::new();
    let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
    let output = command
        .args(["ledger", "check-contract"])
        .env_clear()
        .env("HOME", home.root.path())
        .output()
        .expect("teamd runs");
    assert_eq!(
        said(&output),
        (
            Some(1),
            String::new(),
            "neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home\n".to_owned()
        )
    );
}

#[test]
fn a_malformed_command_line_exits_2() {
    let home = Home::new();
    for arguments in [
        &["ledger", "append"][..],
        &["ledger", "append", "--writer", "team-log", "--wait", "soon"],
        &["ledger"],
        &["nope"],
        &[],
        &["generate", "contract", "extra"],
    ] {
        let output = home.teamd(arguments, "", &[]);
        assert_eq!(output.status.code(), Some(2), "{arguments:?}");
        assert!(output.stdout.is_empty());
    }
}

#[test]
fn check_prints_each_line_compact_or_the_first_refusal() {
    let home = Home::new();
    let output = home.teamd(
        &["ledger", "check", "--writer", "team-run-approved"],
        &format!("{}\n{RAN}\n", RAN.replace(',', ", ")),
        &[],
    );
    assert_eq!(
        said(&output),
        (Some(0), format!("{RAN}\n{RAN}\n"), String::new())
    );
    let output = home.teamd(
        &["ledger", "check", "--writer", "team-run-approved"],
        &format!("{RAN}\n{{\"ts\":\"x\"}}\n"),
        &[],
    );
    assert_eq!(
        said(&output),
        (
            Some(1),
            String::new(),
            "refusing a ledger event: missing task; missing event; ts must be a UTC time like 2026-10-22T01:00:00Z\n"
                .to_owned()
        )
    );
}

#[test]
fn the_reports_are_one_json_line_of_the_team_homes_ledger_or_the_file_given() {
    let home = Home::new();
    fs::write(home.ledger(), format!("{DONE}\nnot json\n")).expect("written");
    let contract = home.teamd(&["ledger", "check-contract"], "", &[]);
    assert_eq!(
        said(&contract),
        (
            Some(0),
            "{\"total\":2,\"bad\":[{\"line\":2,\"problems\":[\"not JSON\"]}]}\n".to_owned(),
            String::new()
        )
    );
    let other = home.root.path().join("other.jsonl");
    fs::write(&other, "").expect("written");
    let output = home.teamd(
        &["ledger", "check-contract", other.to_str().expect("UTF-8")],
        "",
        &[],
    );
    assert_eq!(said(&output).1, "{\"total\":0,\"bad\":[]}\n");
    let lifecycle = home.teamd(
        &["ledger", "check-lifecycle"],
        "",
        &[("TEAM_LIFECYCLE_FROM", "2026-01-01T00:00:00Z")],
    );
    let report: Value = serde_json::from_slice(&lifecycle.stdout).expect("one JSON line");
    assert_eq!(
        report,
        json!({
            "total": 2,
            "from": "2026-01-01T00:00:00Z",
            "bad": [{"line": 1, "task": "T1", "event": "done", "ts": "2026-12-01T00:00:00Z", "problems": [DONE_PROBLEM]}]
        })
    );
    assert_eq!(
        String::from_utf8_lossy(&lifecycle.stdout).lines().count(),
        1
    );
}

#[test]
fn fold_prints_one_json_line_per_task() {
    let home = Home::new();
    fs::write(
        home.ledger(),
        format!("{DONE}\n{}\n{RAN}\n", RAN.replace("T1", "T2")),
    )
    .expect("written");
    let output = home.teamd(&["ledger", "fold"], "", &[]);
    assert_eq!(output.status.code(), Some(0));
    let tasks: Vec<(String, String, Value)> = String::from_utf8_lossy(&output.stdout)
        .lines()
        .map(|line| {
            let value: Value = serde_json::from_str(line).expect("a JSON line");
            let keys: Vec<String> = value
                .as_object()
                .expect("an object")
                .keys()
                .cloned()
                .collect();
            (
                value["task"].as_str().expect("its task").to_owned(),
                keys.join(" "),
                value["lifecycle"]["seen"].clone(),
            )
        })
        .collect();
    assert_eq!(
        tasks,
        vec![
            (
                "T1".to_owned(),
                "task lifecycle plan_approval".to_owned(),
                json!(2)
            ),
            (
                "T2".to_owned(),
                "task lifecycle plan_approval".to_owned(),
                json!(1)
            ),
        ]
    );
}

#[test]
fn a_newer_version_line_exits_75_for_every_ledger_command() {
    let home = Home::new();
    fs::write(home.ledger(), "{\"task\":\"T1\",\"event\":\"x\",\"v\":2}\n").expect("written");
    let words =
        "line 1 is schema version 2, newer than this team-model's 1: build the current teamd\n";
    for (arguments, stdin) in [
        (
            &["ledger", "append", "--writer", "team-run-approved"][..],
            RAN,
        ),
        (&["ledger", "check-contract"], ""),
        (&["ledger", "check-lifecycle"], ""),
        (&["ledger", "fold"], ""),
    ] {
        assert_eq!(
            said(&home.teamd(arguments, stdin, &[])),
            (Some(75), String::new(), words.to_owned()),
            "{arguments:?}"
        );
    }
}

const SERVING_GH: &str = r#"#!/bin/sh
[ "$1" = probe ] && exit 0
case $2 in
repos/some-owner/a-repo/pulls/7)
  printf '%s\n' '{"html_url":"https://github.com/some-owner/a-repo/pull/7","number":7,"state":"closed","merged_at":"2026-12-01T00:00:00Z","head":{"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","ref":"feat/a-branch"},"base":{"ref":"dev","repo":{"full_name":"some-owner/a-repo"}}}'
  ;;
repos/some-owner/a-repo/pulls/9)
  echo 'gh: Server Error (HTTP 502)' >&2
  exit 1
  ;;
*)
  echo 'gh: Not Found (HTTP 404)' >&2
  exit 1
  ;;
esac
"#;

fn stubbed(home: &Home, name: &str, script: &str) -> String {
    let stubs = home.root.path().join("stubs");
    fs::create_dir_all(&stubs).expect("the stubs directory");
    let stub = stubs.join(name);
    fs::write(&stub, script).expect("the stub is written");
    fs::set_permissions(&stub, fs::Permissions::from_mode(0o755)).expect("the stub runs");
    for _ in 0..500 {
        match Command::new(&stub).arg("probe").status() {
            Err(error) if error.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            status => {
                assert!(
                    status.expect("the stub starts").success(),
                    "the stub probes"
                );
                return format!("{}:/usr/bin:/bin", stubs.display());
            }
        }
    }
    panic!("{} stayed open for writing", stub.display());
}

#[test]
fn vcs_pr_prints_what_gh_answers_as_one_json_line_or_exits_by_its_class() {
    let home = Home::new();
    let path = stubbed(&home, "gh", SERVING_GH);
    let environment = [("PATH", path.as_str())];
    let url = |number: u32| format!("https://github.com/some-owner/a-repo/pull/{number}");
    let sha = "a".repeat(40);
    assert_eq!(
        said(&home.teamd(&["vcs", "pr", &url(7)], "", &environment)),
        (
            Some(0),
            format!(
                "{{\"url\":\"{}\",\"number\":7,\"state\":\"merged\",\"head_sha\":\"{sha}\",\"head_branch\":\"feat/a-branch\",\"base_branch\":\"dev\",\"repo\":\"some-owner/a-repo\"}}\n",
                url(7)
            ),
            String::new()
        )
    );
    assert_eq!(
        said(&home.teamd(&["vcs", "pr", &url(8)], "", &environment)),
        (
            Some(1),
            String::new(),
            format!("no PR {} on GitHub\n", url(8))
        )
    );
    assert_eq!(
        said(&home.teamd(&["vcs", "pr", &url(9)], "", &environment)),
        (
            Some(75),
            String::new(),
            "gh api repos/some-owner/a-repo/pulls/9 failed: gh: Server Error (HTTP 502)\n"
                .to_owned()
        )
    );
}

#[test]
fn session_list_and_logs_print_the_adapter_s_answers() {
    let home = Home::new();
    let calls = home.root.path().join("calls");
    let stub = format!(
        r#"#!/bin/bash
[ "$1" = probe ] && exit 0
printf '%s\n' "$*" >>'{calls}'
case "$*" in
  'agents --json') echo '[{{"id":"4d5e6f70","name":"T1-builder","state":"running","pid":40000,"extra":1}}, "not a session"]' ;;
  'agents --json --all') echo '[{{"id":"4d5e6f70","state":"running"}},{{"id":"4d5e6f71","state":"stopped"}}]' ;;
  'logs 4d5e6f70') printf 'first line\nlast line\n' ;;
  *) echo "No session found with id $2" >&2; exit 1 ;;
esac
"#,
        calls = calls.display()
    );
    let path = stubbed(&home, "claude", &stub);
    let environment = [("PATH", path.as_str())];
    assert_eq!(
        said(&home.teamd(&["session", "list"], "", &environment)),
        (
            Some(0),
            "[{\"id\":\"4d5e6f70\",\"name\":\"T1-builder\",\"state\":\"running\",\"pid\":40000}]\n"
                .to_owned(),
            String::new()
        )
    );
    assert_eq!(
        said(&home.teamd(&["session", "list", "--all"], "", &environment)),
        (
            Some(0),
            "[{\"id\":\"4d5e6f70\",\"state\":\"running\"},{\"id\":\"4d5e6f71\",\"state\":\"stopped\"}]\n"
                .to_owned(),
            String::new()
        )
    );
    assert_eq!(
        said(&home.teamd(&["session", "logs", "4d5e6f70"], "", &environment)),
        (Some(0), "first line\nlast line\n".to_owned(), String::new())
    );
    assert_eq!(
        said(&home.teamd(&["session", "logs", "0badc0de"], "", &environment)),
        (
            Some(75),
            String::new(),
            "claude logs 0badc0de failed: exit 1: No session found with id 0badc0de\n".to_owned()
        )
    );
    assert_eq!(
        fs::read_to_string(&calls).expect("the stub's calls"),
        "agents --json\nagents --json --all\nlogs 4d5e6f70\nlogs 0badc0de\n"
    );
}
