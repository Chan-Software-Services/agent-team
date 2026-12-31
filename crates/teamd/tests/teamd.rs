#![cfg(test)]

mod common;
mod home;

use std::fs;
use std::io::Write;
use std::process::{Output, Stdio};

use serde_json::{Value, json};
use team_model::upcast::CURRENT_VERSION;

use home::{DONE, DONE_PROBLEM, Home, RAN, said};

const CONTRACT: &str = include_str!("../../../bin/lib/ledger-contract.json");
const LIFECYCLE: &str = include_str!("../../../bin/lib/lifecycle.json");

impl Home {
    fn teamd(&self, arguments: &[&str], stdin: &str, environment: &[(&str, &str)]) -> Output {
        let mut command = self.program().command(arguments);
        command
            .stdin(Stdio::piped())
            .envs(environment.iter().copied());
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
fn no_team_home_refuses_with_team_shs_words() {
    let home = Home::new();
    let output = home
        .program()
        .command(&["ledger", "check-contract"])
        .env_remove("TEAM_HOME")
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
    let other = home.root().join("other.jsonl");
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
    let newer = CURRENT_VERSION + 1;
    fs::write(
        home.ledger(),
        format!("{{\"task\":\"T1\",\"event\":\"x\",\"v\":{newer}}}\n"),
    )
    .expect("written");
    let words = format!(
        "line 1 is schema version {newer}, newer than this team-model's {CURRENT_VERSION}: build the current teamd\n"
    );
    for (arguments, stdin) in [
        (&["ledger", "check-contract"][..], ""),
        (&["ledger", "check-lifecycle"], ""),
        (&["ledger", "fold"], ""),
    ] {
        assert_eq!(
            said(&home.teamd(arguments, stdin, &[])),
            (Some(75), String::new(), words.clone()),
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
    home.stub(name, script);
    common::wait_until_runnable(&home.bin().join(name));
    format!("{}:/usr/bin:/bin", home.bin().display())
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
    let calls = home.root().join("calls");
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

const LAUNCHING_CLAUDE: &str = r#"#!/bin/bash
[ "$1" = probe ] && exit 0
printf '%s\n' "$PWD" "$@" >"${0%/*}/../launched"
[ -p /dev/stdin ] && echo "stdin: inherited" >>"${0%/*}/../launched"
case "${!#}" in
  hang) sleep 60 ;;
  fail) printf 'warning: odd\nError: no such model\n' >&2; exit 3 ;;
  unasked) echo 'backgrounded · 4d5e6f70 · T7-builder (send a prompt to start)' ;;
  untrusted) echo 'Workspace not trusted' >&2; exit 1 ;;
  *) echo 'backgrounded · 4d5e6f70 · T7-builder' ;;
esac
"#;

#[test]
fn session_launch_starts_the_session_stdin_names_and_prints_what_started() {
    let home = Home::new();
    let path = stubbed(&home, "claude", LAUNCHING_CLAUDE);
    let environment = [("PATH", path.as_str())];
    let directory = home.root().display().to_string();
    let launch = |prompt: &str| {
        json!({
            "name": "T7-builder",
            "model": "opus",
            "effort": "high",
            "compact_at": 120_000,
            "settings": "/s.json",
            "user_settings_only": true,
            "mcp_config": "/m.json",
            "mcp_only": true,
            "toolkit_dirs": ["/k1", "/k 2"],
            "system_prompt_file": "/role.md",
            "permissions": "auto",
            "directory": directory,
            "prompt": prompt,
        })
        .to_string()
    };
    let answer = |id: Option<&str>, promptless: bool, untrusted: bool| {
        let id = id.map_or("null".to_owned(), |id| format!("\"{id}\""));
        (
            Some(0),
            format!("{{\"id\":{id},\"promptless\":{promptless},\"untrusted\":{untrusted}}}\n"),
            String::new(),
        )
    };
    for (prompt, answered) in [
        ("Read your brief", answer(Some("4d5e6f70"), false, false)),
        ("unasked", answer(Some("4d5e6f70"), true, false)),
        ("untrusted", answer(None, false, true)),
    ] {
        assert_eq!(
            said(&home.teamd(&["session", "launch"], &launch(prompt), &environment)),
            answered
        );
        assert_eq!(
            fs::read_to_string(home.root().join("launched")).expect("the stub's words"),
            format!(
                "{directory}\n--bg\n--setting-sources\nuser\n--strict-mcp-config\n--mcp-config\n/m.json\n--plugin-dir\n/k1\n--plugin-dir\n/k 2\n--settings\n/s.json\n--append-system-prompt-file\n/role.md\n--permission-mode\nauto\n--model\nopus\n--effort\nhigh\n--autocompact\n120k\n--name\nT7-builder\n{prompt}\n"
            )
        );
    }
}

#[test]
fn session_launch_refuses_in_one_line_what_it_cannot_start() {
    let home = Home::new();
    let path = stubbed(&home, "claude", LAUNCHING_CLAUDE);
    let environment = [("PATH", path.as_str())];
    let launched = home.root().join("launched");
    let missing = home.root().join("nowhere");
    let logged = format!("{DONE}\n");
    fs::write(home.ledger(), &logged).expect("written");
    let ledger = || fs::read_to_string(home.ledger()).expect("the ledger");
    for (stdin, line) in [
        (
            json!({"name": "n", "colour": "red"}).to_string(),
            "the launch on stdin cannot be read: unknown field `colour`".to_owned(),
        ),
        (
            json!({"permissions": "all"}).to_string(),
            "the launch on stdin cannot be read: unknown variant `all`".to_owned(),
        ),
        (
            "not json".to_owned(),
            "the launch on stdin cannot be read: expected ident".to_owned(),
        ),
        (
            json!({"name": "n", "directory": missing}).to_string(),
            format!(
                "cannot launch a session in {}: it is not a directory",
                missing.display()
            ),
        ),
    ] {
        let (code, stdout, stderr) =
            said(&home.teamd(&["session", "launch"], &stdin, &environment));
        assert_eq!((code, stdout.as_str()), (Some(1), ""), "{stdin}");
        assert!(stderr.starts_with(&line), "{stderr}");
        assert_eq!(stderr.lines().count(), 1, "{stderr}");
        assert!(!launched.exists(), "{stdin}");
        assert_eq!(ledger(), logged, "{stdin}");
    }
    let failing = json!({"name": "n", "prompt": "fail"}).to_string();
    let (_, stdout, stderr) = said(&home.teamd(&["session", "launch"], &failing, &environment));
    assert_eq!(
        (stdout.as_str(), stderr.as_str()),
        ("", "claude --bg failed: exit 3: Error: no such model\n")
    );
    assert_eq!(ledger(), logged);
}

#[test]
fn session_launch_ends_a_harness_that_gives_no_answer_and_names_the_session_to_look_for() {
    let home = Home::new();
    let path = stubbed(&home, "claude", LAUNCHING_CLAUDE);
    let environment = [("PATH", path.as_str())];
    let hanging = json!({"name": "T7-builder", "prompt": "hang"}).to_string();
    assert_eq!(
        said(&home.teamd(
            &["session", "launch", "--limit", "1"],
            &hanging,
            &environment
        )),
        (
            Some(75),
            String::new(),
            "the launch gave no answer in 1s; look for T7-builder in the session list before launching again\n"
                .to_owned()
        )
    );
}
