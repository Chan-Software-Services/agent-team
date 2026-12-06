#![cfg(test)]
#![cfg(target_os = "linux")]

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixListener;
use std::path::PathBuf;
use std::process::{Command, Output};
use std::sync::{Arc, Mutex};

use team_api::wire::{
    API_VERSION, ErrorEnvelope, Hello, UptakeAnswer, UptakeArm, UptakeGroup, UptakePeriod,
    UptakeQuery, UptakeSpread, UptakeStopRule, UptakeTool, http_status, socket_path,
};
use team_model::error::{Error, Reason};

struct Fixture {
    _root: tempfile::TempDir,
    user: PathBuf,
    xdg_runtime: PathBuf,
    runtime: PathBuf,
    home: PathBuf,
}

fn fixture() -> Fixture {
    let root = tempfile::tempdir().expect("tempdir");
    let user = root.path().join("user");
    let xdg_runtime = root.path().join("run");
    let runtime = xdg_runtime.join("agent-team");
    let home = root.path().join("records");
    for dir in [&user, &runtime, &home] {
        std::fs::create_dir_all(dir).expect("dir");
    }
    Fixture {
        _root: root,
        user,
        xdg_runtime,
        runtime,
        home,
    }
}

fn team(fixture: &Fixture, words: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_team"))
        .args(words)
        .env_clear()
        .env("HOME", &fixture.user)
        .env("TEAM_HOME", &fixture.home)
        .env("XDG_RUNTIME_DIR", &fixture.xdg_runtime)
        .output()
        .expect("team runs")
}

fn text(bytes: &[u8]) -> String {
    String::from_utf8(bytes.to_vec()).expect("utf-8")
}

fn json(value: &impl serde::Serialize) -> String {
    serde_json::to_string(value).expect("serializes")
}

#[derive(Clone, Default)]
struct Asked(Arc<Mutex<Vec<String>>>);

impl Asked {
    fn queries(&self) -> Vec<UptakeQuery> {
        self.0
            .lock()
            .expect("asked")
            .iter()
            .map(|body| serde_json::from_str(body).expect("an UptakeQuery"))
            .collect()
    }
}

fn serve(fixture: &Fixture, answer: (u16, String)) -> Asked {
    let socket = socket_path(&fixture.runtime, &fixture.home).expect("socket");
    let hello = json(&Hello {
        api: API_VERSION,
        team_home: fixture.home.canonicalize().expect("canonical"),
        machine: "box".to_owned(),
        pid: 7,
        started_at: "2026-12-02T10:00:00Z".to_owned(),
        version: "0.1.0".to_owned(),
    });
    let listener = UnixListener::bind(&socket).expect("bind");
    let asked = Asked::default();
    let seen = asked.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { return };
            let mut reader = BufReader::new(stream.try_clone().expect("clone"));
            let mut request = String::new();
            reader.read_line(&mut request).expect("request line");
            let mut length = 0_usize;
            loop {
                let mut header = String::new();
                if reader.read_line(&mut header).expect("header") <= 2 {
                    break;
                }
                if let Some((name, value)) = header.split_once(':')
                    && name.eq_ignore_ascii_case("content-length")
                {
                    length = value.trim().parse().expect("a length");
                }
            }
            let mut body = vec![0; length];
            reader.read_exact(&mut body).expect("body");
            let (code, text) = match request.split(' ').nth(1) {
                Some("/v1/hello") => (200, hello.clone()),
                Some("/v1/uptake") => {
                    seen.0
                        .lock()
                        .expect("asked")
                        .push(String::from_utf8(body).expect("utf-8"));
                    answer.clone()
                }
                _ => (404, String::new()),
            };
            let _ = write!(
                stream,
                "HTTP/1.1 {code} X\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{text}",
                text.len()
            );
        }
    });
    asked
}

fn rate(text: &str) -> Option<String> {
    Some(text.to_owned())
}

fn answer() -> UptakeAnswer {
    UptakeAnswer {
        groups: vec![
            UptakeGroup {
                role: "builder".to_owned(),
                period: UptakePeriod::Before,
                arm: UptakeArm::Codegraph,
                sessions: 3,
                read: 2,
                missing: 1,
                using: 1,
                share: rate("50.0"),
                calls: 4,
                mcp: 3,
                cli: 1,
                calls_per_session: rate("2.00"),
                calls_per_using: rate("4.00"),
                first: Some(UptakeSpread {
                    median: 7,
                    min: 2,
                    max: 12,
                }),
                after_search: 2,
                searches_per_session: rate("1.50"),
                reads_per_session: rate("6.00"),
                end_context: Some(81_234),
                subagent_calls: 1,
            },
            UptakeGroup {
                role: "builder".to_owned(),
                period: UptakePeriod::After,
                arm: UptakeArm::Without,
                sessions: 2,
                read: 2,
                missing: 0,
                using: 0,
                share: rate("0.0"),
                calls: 0,
                mcp: 0,
                cli: 0,
                calls_per_session: rate("0.00"),
                calls_per_using: None,
                first: None,
                after_search: 0,
                searches_per_session: rate("0.50"),
                reads_per_session: rate("3.00"),
                end_context: Some(1_210),
                subagent_calls: 0,
            },
            UptakeGroup {
                role: "reviewer".to_owned(),
                period: UptakePeriod::After,
                arm: UptakeArm::Codegraph,
                sessions: 1,
                read: 0,
                missing: 1,
                using: 0,
                share: None,
                calls: 0,
                mcp: 0,
                cli: 0,
                calls_per_session: None,
                calls_per_using: None,
                first: None,
                after_search: 0,
                searches_per_session: None,
                reads_per_session: None,
                end_context: None,
                subagent_calls: 0,
            },
        ],
        stop_rule: UptakeStopRule {
            read: 2,
            using: 0,
            share: rate("0.0"),
            under_a_third: true,
        },
    }
}

const HEADER: &[&str] = &[
    "role",
    "period",
    "arm",
    "sessions",
    "read",
    "missing",
    "using",
    "share",
    "calls",
    "mcp",
    "cli",
    "calls_per_session",
    "calls_per_using",
    "first",
    "after_search",
    "searches_per_session",
    "reads_per_session",
    "end_context",
    "subagent_calls",
];

const NOTE: &str = "query calls exclude codegraph sync, status, init and index";

fn starts(line: &str) -> Vec<usize> {
    line.char_indices()
        .filter(|(index, character)| {
            !character.is_whitespace()
                && (*index == 0 || line[..*index].ends_with(char::is_whitespace))
        })
        .map(|(index, _)| index)
        .collect()
}

fn table(stdout: &str) -> Vec<Vec<String>> {
    let lines: Vec<&str> = stdout.lines().collect();
    let rows: Vec<&str> = lines
        .iter()
        .take_while(|line| !line.starts_with("stop rule: "))
        .copied()
        .collect();
    for row in &rows {
        assert_eq!(starts(row), starts(rows[0]), "aligned: {stdout}");
        assert_eq!(row.trim_end(), *row, "no trailing space: {stdout}");
    }
    rows.iter()
        .map(|row| row.split_whitespace().map(str::to_owned).collect())
        .collect()
}

fn words(line: &str) -> Vec<String> {
    line.split_whitespace().map(str::to_owned).collect()
}

#[test]
fn uptake_prints_a_header_one_aligned_row_a_group_the_stop_rule_and_the_note() {
    let fixture = fixture();
    let asked = serve(&fixture, (200, json(&answer())));

    let output = team(
        &fixture,
        &[
            "uptake",
            "codegraph",
            "--project",
            "conventioner",
            "--since",
            "2026-11-14T01:18:18+01:00",
            "--until",
            "2026-12-07T00:00:00Z",
            "--split",
            "2026-12-01T09:30:00-02:30",
        ],
    );

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(text(&output.stderr), "");
    let stdout = text(&output.stdout);
    assert_eq!(
        table(&stdout),
        vec![
            HEADER.iter().map(|word| (*word).to_owned()).collect(),
            words(
                "builder before codegraph 3 2 1 1 50.0% 4 3 1 2.00 4.00 7/2/12 2 1.50 6.00 81234 1"
            ),
            words("builder after - 2 2 0 0 0.0% 0 0 0 0.00 - - 0 0.50 3.00 1210 0"),
            words("reviewer after codegraph 1 0 1 0 - 0 0 0 - - - 0 - - - 0"),
        ]
    );
    assert!(
        stdout.ends_with(&format!(
            "\nstop rule: 0.0% of 2 sessions after used CodeGraph: under a third\n{NOTE}\n"
        )),
        "{stdout}"
    );
    assert_eq!(
        asked.queries(),
        vec![UptakeQuery {
            tool: UptakeTool::Codegraph,
            project: Some("conventioner".to_owned()),
            since: Some("2026-11-14T00:18:18Z".to_owned()),
            until: Some("2026-12-07T00:00:00Z".to_owned()),
            split: Some("2026-12-01T12:00:00Z".to_owned()),
        }]
    );
}

#[test]
fn without_a_split_the_stop_rule_reads_in_all_and_says_at_or_over_a_third() {
    let fixture = fixture();
    let answer = UptakeAnswer {
        groups: Vec::new(),
        stop_rule: UptakeStopRule {
            read: 3,
            using: 1,
            share: rate("33.3"),
            under_a_third: false,
        },
    };
    let asked = serve(&fixture, (200, json(&answer)));

    let output = team(&fixture, &["uptake", "codegraph"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        text(&output.stdout),
        format!(
            "{}\nstop rule: 33.3% of 3 sessions in all used CodeGraph: at or over a third\n{NOTE}\n",
            HEADER.join("  ")
        )
    );
    assert_eq!(
        asked.queries(),
        vec![UptakeQuery {
            tool: UptakeTool::Codegraph,
            project: None,
            since: None,
            until: None,
            split: None,
        }]
    );
}

#[test]
fn with_no_session_read_the_stop_rule_says_it_has_no_share() {
    for (words, period) in [
        (&["uptake", "codegraph"][..], "in all"),
        (
            &["uptake", "codegraph", "--split", "2026-12-01T00:00:00Z"],
            "after",
        ),
    ] {
        let fixture = fixture();
        let answer = UptakeAnswer {
            groups: Vec::new(),
            stop_rule: UptakeStopRule {
                read: 0,
                using: 0,
                share: None,
                under_a_third: false,
            },
        };
        serve(&fixture, (200, json(&answer)));

        let output = team(&fixture, words);

        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
        assert!(
            text(&output.stdout).ends_with(&format!(
                "\nstop rule: no share, as 0 sessions {period} were read\n{NOTE}\n"
            )),
            "{}",
            text(&output.stdout)
        );
    }
}

#[test]
fn uptake_json_prints_the_answer_as_one_line() {
    let fixture = fixture();
    serve(&fixture, (200, json(&answer())));

    let output = team(&fixture, &["uptake", "codegraph", "--json"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    let stdout = text(&output.stdout);
    assert!(
        stdout.ends_with('\n') && stdout.lines().count() == 1,
        "{stdout}"
    );
    assert_eq!(
        serde_json::from_str::<UptakeAnswer>(&stdout).expect("an UptakeAnswer"),
        answer()
    );
}

#[test]
fn uptake_without_a_service_exits_75() {
    let fixture = fixture();

    let output = team(&fixture, &["uptake", "codegraph"]);

    assert_eq!(output.status.code(), Some(75));
    assert_eq!(text(&output.stdout), "");
    assert_eq!(
        text(&output.stderr),
        format!(
            "teamd is not running for {}: teamd service start, or team-timers enable to install it\n",
            fixture.home.display()
        )
    );
}

#[test]
fn a_split_teamd_refuses_exits_1_naming_it() {
    let fixture = fixture();
    let error = Error::refused(Reason::SplitOutsideWindow {
        split: "2026-12-08T00:00:00Z".to_owned(),
        since: None,
        until: "2026-12-07T00:00:00Z".to_owned(),
    });
    serve(
        &fixture,
        (http_status(error.class), json(&ErrorEnvelope::from(&error))),
    );

    let output = team(
        &fixture,
        &["uptake", "codegraph", "--split", "2026-12-08T00:00:00Z"],
    );

    assert_eq!(output.status.code(), Some(1));
    assert_eq!(text(&output.stdout), "");
    assert_eq!(text(&output.stderr), format!("{error}\n"));
}

#[test]
fn a_time_not_rfc_3339_in_whole_seconds_or_a_missing_tool_exits_2() {
    let fixture = fixture();
    for line in [
        &["uptake"][..],
        &["uptake", "serena"],
        &["uptake", "codegraph", "--since", "yesterday"],
        &["uptake", "codegraph", "--until", "2026-12-01T00:00:00"],
        &["uptake", "codegraph", "--split", "2026-12-01"],
        &["uptake", "codegraph", "--since", "2026-12-01T00:00:00.5Z"],
        &["uptake", "codegraph", "--project"],
    ] {
        let output = team(&fixture, line);

        assert_eq!(output.status.code(), Some(2), "{line:?}");
        assert_eq!(text(&output.stdout), "", "{line:?}");
        assert!(!output.stderr.is_empty(), "{line:?}");
    }
}

#[test]
fn uptake_help_answers_at_both_levels() {
    let fixture = fixture();
    for (line, words) in [
        (&["uptake", "--help"][..], "team uptake"),
        (&["uptake", "codegraph", "--help"], "team uptake codegraph"),
    ] {
        let output = team(&fixture, line);

        assert_eq!(output.status.code(), Some(0), "{line:?}");
        assert!(
            text(&output.stdout).ends_with(&format!("Full help: {words} --help=full\n")),
            "{}",
            text(&output.stdout)
        );
    }
    let full = team(&fixture, &["uptake", "codegraph", "--help=full"]);
    assert_eq!(full.status.code(), Some(0));
    let stdout = text(&full.stdout);
    for flag in ["--project", "--since", "--until", "--split", "--json"] {
        assert!(stdout.contains(flag), "{flag}: {stdout}");
    }
}
