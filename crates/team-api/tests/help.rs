#![cfg(test)]

use std::ffi::OsString;

use clap::{Arg, ArgAction, Command};
use serde_json::{Value, json};
use team_api::help::{
    Asked, Detail, Request, answer, asked, gaps, paths, render, without_clap_help,
};

fn tool() -> Command {
    without_clap_help(
        Command::new("tool")
            .about("Run the tool's drills and read its status")
            .subcommand(
                Command::new("drill")
                    .about("Run and record drills")
                    .subcommand(
                        Command::new("record")
                            .about("Record a drill's outcome")
                            .after_long_help("Reads the task's drills.\nWrites one ledger event.\nRefuses a task that is not open.")
                            .arg(
                                Arg::new("task")
                                    .required(true)
                                    .value_name("TASK")
                                    .help("The task, as T<n>"),
                            )
                            .arg(
                                Arg::new("wait")
                                    .long("wait")
                                    .value_name("SECONDS")
                                    .help("Wait at most this long"),
                            )
                            .arg(
                                Arg::new("json")
                                    .long("json")
                                    .action(ArgAction::SetTrue)
                                    .help("Print one JSON object"),
                            ),
                    ),
            )
            .subcommand(
                Command::new("status")
                    .about("Print the tool's status")
                    .after_long_help("Reads the status file.\nWrites nothing.\nRefuses nothing.")
                    .arg(
                        Arg::new("file")
                            .value_name("FILE")
                            .help("The status file, by default the home's"),
                    ),
            ),
    )
}

fn args(words: &[&str]) -> Vec<OsString> {
    words.iter().map(OsString::from).collect()
}

fn request(path: &[&str], detail: Detail, json: bool) -> Request {
    Request {
        path: path.iter().map(|word| (*word).to_owned()).collect(),
        detail,
        json,
    }
}

#[test]
fn a_command_line_without_a_help_flag_asks_for_nothing() {
    let tool = tool();
    for words in [
        &["tool"][..],
        &["tool", "status"],
        &["tool", "drill", "record", "T1", "--json"],
        &["tool", "status", "--", "--help"],
        &["tool", "nowhere", "--help"],
    ] {
        assert_eq!(asked(&tool, &args(words)), Asked::Nothing, "{words:?}");
    }
}

#[test]
fn help_brief_is_asked_by_help_h_and_help_brief_anywhere_on_the_line() {
    let tool = tool();
    for words in [
        &["tool", "drill", "record", "--help"][..],
        &["tool", "drill", "record", "-h"],
        &["tool", "drill", "record", "--help=brief"],
        &["tool", "drill", "--help", "record"],
        &["tool", "drill", "record", "T1", "--wait", "5", "-h"],
    ] {
        assert_eq!(
            asked(&tool, &args(words)),
            Asked::Help(request(&["tool", "drill", "record"], Detail::Brief, false)),
            "{words:?}"
        );
    }
    assert_eq!(
        asked(&tool, &args(&["tool", "--help"])),
        Asked::Help(request(&["tool"], Detail::Brief, false))
    );
}

#[test]
fn help_full_and_json_are_asked_as_their_flags_say() {
    let tool = tool();
    assert_eq!(
        asked(&tool, &args(&["tool", "status", "--help=full"])),
        Asked::Help(request(&["tool", "status"], Detail::Full, false))
    );
    assert_eq!(
        asked(&tool, &args(&["tool", "status", "--json", "--help=full"])),
        Asked::Help(request(&["tool", "status"], Detail::Full, true))
    );
    assert_eq!(
        asked(&tool, &args(&["tool", "drill", "--help", "--json"])),
        Asked::Help(request(&["tool", "drill"], Detail::Brief, true))
    );
}

#[test]
fn any_other_level_an_empty_one_included_is_unknown() {
    let tool = tool();
    for level in ["", "long", "FULL", "brief,full"] {
        let flag = format!("--help={level}");
        assert_eq!(
            asked(&tool, &args(&["tool", "status", &flag])),
            Asked::UnknownLevel {
                path: vec!["tool".to_owned(), "status".to_owned()],
                level: level.to_owned(),
            },
            "{flag}"
        );
    }
    assert!(matches!(
        asked(&tool, &args(&["tool", "status", "--help=full", "--help=x"])),
        Asked::UnknownLevel { .. }
    ));
}

const RECORD_BRIEF: &str = "Record a drill's outcome

Usage:
  tool drill record [--wait <SECONDS>] [--json] <TASK>

Full help: tool drill record --help=full
";

const RECORD_ADDED: &str = "
Flags:
  <TASK>            The task, as T<n>
  --wait <SECONDS>  Wait at most this long
  --json            Print one JSON object
  -h, --help[=brief|full] [--json]
                    Print this help at brief or full detail, as one JSON object with --json

Exit codes:
  0   it did what was asked
  1   refused: the request breaks a rule, and asking again will not help
  2   the command line is malformed
  70  a bug in the agent team's code
  75  a conflict, or something it needs is unavailable: try again later

Reads the task's drills.
Writes one ledger event.
Refuses a task that is not open.
";

#[test]
fn brief_is_the_sentence_the_forms_of_the_call_and_a_last_line_naming_full() {
    let tool = tool();
    assert_eq!(
        render(
            &tool,
            &request(&["tool", "drill", "record"], Detail::Brief, false)
        ),
        RECORD_BRIEF
    );
    assert_eq!(
        render(&tool, &request(&["tool", "drill"], Detail::Brief, false)),
        "Run and record drills

Usage:
  tool drill record [--wait <SECONDS>] [--json] <TASK>

Full help: tool drill --help=full
"
    );
    assert_eq!(
        render(&tool, &request(&["tool"], Detail::Brief, false)),
        "Run the tool's drills and read its status

Usage:
  tool drill <command>
  tool status [FILE]

Full help: tool --help=full
"
    );
}

#[test]
fn full_is_brief_without_its_last_line_then_flags_exit_codes_and_what_it_reads_writes_and_refuses()
{
    let tool = tool();
    let full = render(
        &tool,
        &request(&["tool", "drill", "record"], Detail::Full, false),
    );
    let without_last_line =
        RECORD_BRIEF.trim_end_matches("\nFull help: tool drill record --help=full\n");
    assert_eq!(full, format!("{without_last_line}{RECORD_ADDED}"));
}

#[test]
fn full_for_a_group_lists_its_commands() {
    let tool = tool();
    let full = render(&tool, &request(&["tool"], Detail::Full, false));
    assert!(
        full.contains(
            "\nCommands:\n  drill   Run and record drills\n  status  Print the tool's status\n"
        ),
        "{full}"
    );
    assert!(full.contains("\nExit codes:\n"), "{full}");
}

fn parse(text: &str) -> Value {
    assert!(text.ends_with('\n') && text.lines().count() == 1, "{text}");
    serde_json::from_str(text).unwrap_or_else(|error| panic!("not JSON: {error}: {text}"))
}

#[test]
fn json_is_one_object_with_the_skills_keys_and_text_only_at_full() {
    let tool = tool();
    let brief = parse(&render(
        &tool,
        &request(&["tool", "drill", "record"], Detail::Brief, true),
    ));
    assert_eq!(
        brief,
        json!({
            "command": "tool drill record",
            "detail": "brief",
            "summary": "Record a drill's outcome",
            "usage": ["tool drill record [--wait <SECONDS>] [--json] <TASK>"]
        })
    );
    let full = parse(&render(
        &tool,
        &request(&["tool", "drill", "record"], Detail::Full, true),
    ));
    assert_eq!(
        full,
        json!({
            "command": "tool drill record",
            "detail": "full",
            "summary": "Record a drill's outcome",
            "usage": ["tool drill record [--wait <SECONDS>] [--json] <TASK>"],
            "text": RECORD_ADDED.trim_start_matches('\n')
        })
    );
}

fn answered(words: &[&str]) -> (Option<u8>, String, String) {
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let code = answer(&tool(), &args(words), &mut stdout, &mut stderr);
    (
        code,
        String::from_utf8(stdout).unwrap_or_default(),
        String::from_utf8(stderr).unwrap_or_default(),
    )
}

#[test]
fn answer_prints_help_to_stdout_with_0_and_refuses_another_level_with_2() {
    assert_eq!(
        answered(&["tool", "drill", "record", "--help"]),
        (Some(0), RECORD_BRIEF.to_owned(), String::new())
    );
    let (code, stdout, stderr) = answered(&["tool", "status", "--help=full", "--json"]);
    assert_eq!((code, stderr), (Some(0), String::new()));
    assert_eq!(parse(&stdout)["detail"], json!("full"));
    assert_eq!(
        answered(&["tool", "status", "--help="]),
        (
            Some(2),
            String::new(),
            "tool status: --help= is not a help level: give --help, --help=brief or --help=full\n"
                .to_owned()
        )
    );
    assert_eq!(
        answered(&["tool", "status"]),
        (None, String::new(), String::new())
    );
}

#[test]
fn without_clap_help_clap_itself_answers_no_help_flag_at_any_level() {
    for words in [
        &["tool", "--help"][..],
        &["tool", "status", "-h"],
        &["tool", "drill", "record", "T1", "--help"],
        &["tool", "help"],
    ] {
        let error = tool()
            .try_get_matches_from(args(words))
            .expect_err("no clap help");
        assert!(
            matches!(
                error.kind(),
                clap::error::ErrorKind::UnknownArgument | clap::error::ErrorKind::InvalidSubcommand
            ),
            "{words:?}: {:?}",
            error.kind()
        );
    }
}

#[test]
fn paths_walks_every_command_and_subcommand() {
    assert_eq!(
        paths(&tool()),
        [
            vec!["tool"],
            vec!["tool", "drill"],
            vec!["tool", "drill", "record"],
            vec!["tool", "status"],
        ]
    );
}

#[test]
fn gaps_names_a_missing_summary_flag_help_or_reads_writes_refuses_paragraph() {
    assert_eq!(gaps(&tool()), Vec::<String>::new());
    let gappy = without_clap_help(Command::new("tool").about("Two\nlines").subcommand(
        Command::new("bare").arg(Arg::new("quiet").long("quiet").action(ArgAction::SetTrue)),
    ));
    assert_eq!(
        gaps(&gappy),
        [
            "tool: its summary is not one line",
            "tool bare: it has no summary",
            "tool bare: --quiet has no help",
            "tool bare: it does not say what it reads, writes and refuses",
        ]
    );
}

#[test]
fn a_groups_own_positional_comes_before_its_commands_in_every_usage_line() {
    let tool = without_clap_help(
        Command::new("tool").about("Run the tool").subcommand(
            Command::new("case")
                .about("Settle a case")
                .subcommand_required(true)
                .arg(
                    Arg::new("case")
                        .required(true)
                        .value_name("CASE")
                        .help("The case"),
                )
                .subcommand(
                    Command::new("close").about("Close it").arg(
                        Arg::new("reason")
                            .required(true)
                            .value_name("REASON")
                            .help("Why"),
                    ),
                )
                .subcommand(Command::new("drop").about("Drop it")),
        ),
    );
    let usage = |path: &[&str]| {
        let text = render(&tool, &request(path, Detail::Brief, false));
        text.lines()
            .filter_map(|line| line.strip_prefix("  "))
            .map(str::to_owned)
            .collect::<Vec<_>>()
    };
    assert_eq!(usage(&["tool"]), ["tool case <CASE> <command>"]);
    assert_eq!(
        usage(&["tool", "case"]),
        ["tool case <CASE> close <REASON>", "tool case <CASE> drop"]
    );
}
