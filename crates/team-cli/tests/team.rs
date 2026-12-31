#![cfg(test)]
#![cfg(unix)]

mod common;

use std::collections::HashSet;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::sync::{Arc, Mutex};

use serde_json::Value;
use team_api::fake::{Call, Fake, Reply};
use team_api::report_tool::tool_schema;
use team_api::verbs::{Method, Target};
use team_api::wire::{
    Activity, CallLimit, EffectsStatus, ErrorEnvelope, FindingsApplyAnswer, FindingsApplyStep,
    LedgerStatus, Life, NamedSession, QueueDropRequest, ReplayStatus, ReportShowAnswer, Running,
    ScheduleStatus, SessionRow, SessionsAnswer, Status, http_status,
};
use team_model::authority::Verb;
use team_model::error::{Class, Error, IdReason, LedgerReason, ReportReason, TeamdReason};
use team_model::report::{Outcome, Verdict};

struct Fixture {
    _root: tempfile::TempDir,
    user: PathBuf,
    runtime: PathBuf,
    home: PathBuf,
}

fn fixture() -> Fixture {
    let root = common::home();
    let user = root.path().join("user");
    let runtime = common::runtime_dir(&user);
    let home = root.path().join("records");
    for dir in [&user, &runtime, &home] {
        std::fs::create_dir_all(dir).expect("dir");
    }
    Fixture {
        _root: root,
        user,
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
        .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&fixture.user))
        .output()
        .expect("team runs")
}

fn text(bytes: &[u8]) -> String {
    String::from_utf8(bytes.to_vec()).expect("utf-8")
}

fn status() -> Status {
    Status {
        serving: true,
        fenced: None,
        ledger: LedgerStatus {
            lines: 3,
            chain_head: Some("ab12".to_owned()),
        },
        replay: ReplayStatus {
            total: 3,
            bad: 0,
            versions: [("1".to_owned(), 3)].into_iter().collect(),
            breaks: 1,
            unreadable: 4,
        },
        effects: EffectsStatus { standing: 2 },
        schedule: ScheduleStatus {
            last_run: None,
            last_exit: None,
        },
        started_at: "2026-12-02T10:00:00Z".to_owned(),
        unextended: None,
    }
}

fn json(value: &impl serde::Serialize) -> String {
    serde_json::to_string(value).expect("serializes")
}

fn serving(fixture: &Fixture, script: impl Fn(&Call) -> Reply + Send + Sync + 'static) -> PathBuf {
    let fake = Fake::serve(&fixture.runtime, &fixture.home, script).expect("the fake serves");
    let socket = fake.socket().to_path_buf();
    fake.detach();
    socket
}

fn serve(fixture: &Fixture, path: &'static str, answer: (u16, String)) -> PathBuf {
    serving(fixture, move |call| {
        if call.path == path {
            Reply::json(answer.0, answer.1.clone())
        } else {
            Reply::status(404)
        }
    })
}

#[test]
fn status_prints_the_services_status_as_lines() {
    let fixture = fixture();
    let socket = serve(&fixture, "/v1/status", (200, json(&status())));

    let output = team(&fixture, &["status"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    let stdout = text(&output.stdout);
    for line in [
        "teamd:    serving, pid 7 on test-pc, version 0.1.0, started 2026-12-02T10:00:00Z\n"
            .to_owned(),
        format!(
            "home:     {}\n",
            fixture.home.canonicalize().expect("canonical").display()
        ),
        format!("socket:   {}\n", socket.display()),
        "ledger:   3 lines, chain head ab12\n".to_owned(),
        "replay:   3 events, 0 bad, 1 chain breaks, 4 unreadable, versions 1: 3\n".to_owned(),
        "effects:  2 standing\n".to_owned(),
        "schedule: never run\n".to_owned(),
    ] {
        assert!(stdout.contains(&line), "{line}: {stdout}");
    }
    assert_eq!(text(&output.stderr), "");
}

#[test]
fn status_json_prints_the_answer_as_one_object() {
    let fixture = fixture();
    serve(&fixture, "/v1/status", (200, json(&status())));

    let output = team(&fixture, &["status", "--json"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    let stdout = text(&output.stdout);
    assert!(
        stdout.ends_with('\n') && stdout.lines().count() == 1,
        "{stdout}"
    );
    assert_eq!(
        serde_json::from_str::<Status>(&stdout).expect("a Status"),
        status()
    );
}

fn sessions() -> SessionsAnswer {
    SessionsAnswer {
        sessions: vec![
            SessionRow {
                task: "T1".to_owned(),
                name: "T1-builder-01".to_owned(),
                session: "bbbb2222".to_owned(),
                role: "builder".to_owned(),
                ticket: Some("01".to_owned()),
                worktree: "/w/3".to_owned(),
                life: Life::Resumed,
                activity: Activity::Busy,
                quiet: Some(12),
                running: Some(vec![Running {
                    tool: "Bash".to_owned(),
                    command: Some("team-ci-run".to_owned()),
                    limit: Some(CallLimit::CiRun),
                    background: false,
                    since: "2026-12-04T10:00:00Z".to_owned(),
                    seconds: 40,
                    subagent: false,
                }]),
            },
            SessionRow {
                task: "T2".to_owned(),
                name: "T2-reviewer".to_owned(),
                session: "cccc3333".to_owned(),
                role: "reviewer".to_owned(),
                ticket: None,
                worktree: "/w/4".to_owned(),
                life: Life::Stowed,
                activity: Activity::Gone,
                quiet: None,
                running: None,
            },
        ],
        coordinator: NamedSession {
            name: "coordinator".to_owned(),
            session: Some("eeee5555".to_owned()),
            activity: Activity::WaitingOnPermission,
            quiet: Some(3),
            running: None,
        },
        assistant: NamedSession {
            name: "assistant".to_owned(),
            session: None,
            activity: Activity::Gone,
            quiet: None,
            running: None,
        },
    }
}

#[test]
fn sessions_prints_one_line_a_session_then_the_coordinator_and_the_assistant() {
    let fixture = fixture();
    serve(&fixture, "/v1/sessions", (200, json(&sessions())));

    let output = team(&fixture, &["sessions"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        text(&output.stdout),
        "\
T1-builder-01 bbbb2222 resumed busy, quiet 12s, running Bash 40s
T2-reviewer cccc3333 stowed gone
coordinator eeee5555 waiting-on-permission, quiet 3s
assistant - gone
"
    );
    assert_eq!(text(&output.stderr), "");
}

#[test]
fn sessions_json_prints_the_answer_as_one_object() {
    let fixture = fixture();
    serve(&fixture, "/v1/sessions", (200, json(&sessions())));

    let output = team(&fixture, &["sessions", "--json"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    let stdout = text(&output.stdout);
    assert!(
        stdout.ends_with('\n') && stdout.lines().count() == 1,
        "{stdout}"
    );
    assert_eq!(
        serde_json::from_str::<SessionsAnswer>(&stdout).expect("a SessionsAnswer"),
        sessions()
    );
}

#[test]
fn sessions_without_a_service_exits_75() {
    let fixture = fixture();

    let output = team(&fixture, &["sessions"]);

    assert_eq!(output.status.code(), Some(75));
    assert_eq!(text(&output.stdout), "");
    assert!(
        text(&output.stderr).starts_with("teamd is not running for "),
        "{}",
        text(&output.stderr)
    );
}

#[test]
fn status_without_a_service_says_teamd_is_not_running_and_exits_75() {
    let fixture = fixture();

    let output = team(&fixture, &["status"]);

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
fn each_error_class_the_service_answers_exits_by_its_code() {
    for (class, code) in [
        (Class::Refused, 1_u8),
        (Class::Conflict, 75),
        (Class::Unavailable, 75),
        (Class::Bug, 70),
    ] {
        let fixture = fixture();
        let error = match class {
            Class::Refused => Error::from(IdReason::InvalidTaskId("t".to_owned())),
            Class::Conflict => Error::from(LedgerReason::LedgerLockHeld(None)),
            Class::Unavailable => Error::from(TeamdReason::TeamdNotRunning(PathBuf::from("/run"))),
            Class::Bug => Error::from(LedgerReason::LedgerTorn(9)),
        };
        assert_eq!(error.class, class);
        serve(
            &fixture,
            "/v1/status",
            (http_status(class), json(&ErrorEnvelope::from(&error))),
        );

        let output = team(&fixture, &["status"]);

        assert_eq!(output.status.code(), Some(i32::from(code)), "{class:?}");
        assert_eq!(error.exit_code(), code);
        assert_eq!(text(&output.stdout), "");
        assert_eq!(text(&output.stderr), format!("{error}\n"), "{class:?}");
    }
}

fn serve_whatever_is_asked(fixture: &Fixture, answer: (u16, String)) -> PathBuf {
    serving(fixture, move |_| Reply::json(answer.0, answer.1.clone()))
}

const EVERY_COMMAND_THAT_CALLS_TEAMD: &[&[&str]] = &[
    &["conversation", "open", "--name", "talk", "T1"],
    &["lease", "status"],
    &["answer", "T1", "plan", "1562"],
    &["memory", "collect", "T1"],
    &["findings", "triage", "T1/2026-12-04T10:15:00Z/1", "drop"],
    &["preference", "list", "--proposed"],
    &["preference", "propose", "--ask", "preferences-1", "--again"],
    &[
        "preference",
        "settle",
        "--ask",
        "T1/preferences-1",
        "--message",
        "1562",
    ],
    &["memory", "ticket", "--summary", "a summary", "M1"],
    &["queue", "review", "--json"],
    &["queue", "audit"],
    &["status"],
    &["sessions"],
    &["report", "show", "T1", "20261204T101500Z-0a1b2c"],
    &["uptake", "codegraph"],
    &["lease", "check"],
    &["lease", "take"],
    &["lease", "renew"],
    &["lease", "release"],
    &["lease", "anchor", "--commit", "abc1234"],
    &["word", "read", "--kind", "merge", "1562"],
    &["word", "log", "{}"],
    &["conversation", "archive", "1"],
    &["inbox", "--json"],
    &["inbox", "--adopt"],
    &["owe", "done", "1"],
    &["owe", "renew", "--review", "--reason", "still open", "1"],
    &["owe", "add", "--where", "here", "--review", "T1", "a text"],
    &["notice", "list"],
    &["uptime", "run"],
    &["queue", "list", "--json"],
    &["queue", "tidy"],
    &["queue", "import"],
    &["queue", "drop", "--reason", "gone", "Q1"],
    &[
        "queue",
        "approve",
        "--by",
        "coordinator",
        "--reason",
        "agreed",
        "Q1",
    ],
    &["findings", "list"],
    &[
        "findings",
        "numbers",
        "proj",
        "--since",
        "2026-12-04T10:15:00Z",
    ],
    &["findings", "look", "proj"],
    &["consult", "list"],
    &["consult", "show", "0123456789ab"],
    &["memory", "list"],
    &["memory", "due"],
    &["memory", "approve", "M1"],
    &["memory", "drop", "--reason", "gone", "M1"],
    &["queue", "amend", "--summary", "s", "Q1"],
    &["queue", "ready", "Q1"],
    &["queue", "take", "T1", "Q1"],
    &["queue", "check"],
    &["queue", "review", "--done"],
    &["uptime"],
    &["inbox"],
    &["inbox", "--lines"],
    &["inbox", "--item", "1"],
    &["inbox", "--post"],
    &["owe", "import", "--list", "coordinator", "- a line"],
    &["owe", "list"],
    &["zone", "set", "Europe/London"],
    &["day"],
    &["day", "add", "a to-do"],
    &["day", "done", "1"],
    &["day", "keep", "1"],
    &["day", "drop", "1"],
    &["day", "date", "1", "2026-12-30"],
];

const VERBS_NO_LISTED_COMMAND_ASKS: &[Verb] = &[
    Verb::Hello,
    Verb::Report,
    Verb::Events,
    Verb::DoorResult,
    Verb::ConsultRecord,
];

fn answered_error(class: Class, reason: &str, message: &str) -> (u16, String) {
    let body = serde_json::json!({
        "error": {"class": format!("{class:?}").to_lowercase(), "reason": reason, "message": message}
    });
    (http_status(class), body.to_string())
}

#[test]
fn ask_prints_teamds_answer_as_one_json_line_with_its_item_only_when_it_has_one() {
    for (item, printed) in [
        (
            None,
            r#"{"task":"T1","id":"q1","question":["which base?"],"ping":"<@1>"}"#,
        ),
        (
            Some("3"),
            r#"{"task":"T1","id":"q1","question":["which base?"],"ping":"<@1>","item":"3"}"#,
        ),
    ] {
        let fixture = fixture();
        let answer = serde_json::json!({
            "task": "T1", "id": "q1", "question": ["which base?"], "ping": "<@1>", "item": item,
        });
        serve(&fixture, "/v1/asks", (200, answer.to_string()));
        let file = fixture.user.join("text.md");
        std::fs::write(&file, "which base?\n").expect("a file");

        let output = team(
            &fixture,
            &["ask", "--file", &file.display().to_string(), "T1", "q1"],
        );

        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
        assert_eq!(text(&output.stdout), format!("{printed}\n"));
    }
}

#[test]
fn every_command_that_calls_teamd_prints_what_an_answered_error_says_and_exits_by_its_class() {
    let asked = Arc::new(Mutex::new(HashSet::new()));
    for (class, code) in [
        (Class::Refused, 1_u8),
        (Class::Conflict, 75),
        (Class::Unavailable, 75),
        (Class::Bug, 70),
    ] {
        let fixture = fixture();
        let answer = answered_error(
            class,
            "a_reason_a_newer_teamd_made",
            "a newer teamd's words",
        );
        let record = Arc::clone(&asked);
        serving(&fixture, move |call| {
            let target = [Method::Get, Method::Post]
                .into_iter()
                .find(|method| method.as_str() == call.method)
                .and_then(|method| Target::parse(method, &call.path));
            record
                .lock()
                .expect("the verbs asked")
                .extend(target.map(|target| target.verb()));
            Reply::json(answer.0, answer.1.clone())
        });
        let file = fixture.user.join("text.md");
        std::fs::write(&file, "a text\n").expect("a file");
        let file = file.display().to_string();
        let problems = fixture.user.join("problems.json");
        std::fs::write(&problems, "[]\n").expect("a file");
        let problems = problems.display().to_string();
        let rows = fixture.user.join("rows.tsv");
        std::fs::write(&rows, "keep\tproj\ta\t0123456789ab\n").expect("a file");
        let rows = rows.display().to_string();
        let look = fixture.user.join("look");
        std::fs::create_dir_all(&look).expect("a directory");
        for (name, text) in [
            (
                "list.tsv",
                "# notes look list 2026-12-04T10:15:00Z\n# project agent-team\n# notes 0, shards 0\n# still open: none\n",
            ),
            ("rows.tsv", ""),
            ("causes.tsv", ""),
        ] {
            std::fs::write(look.join(name), text).expect("a file");
        }
        let look = look.display().to_string();
        let with_a_file: Vec<Vec<&str>> = vec![
            vec!["ask", "--file", &file, "T1", "q1"],
            vec!["post", "--coordinator", "--file", &file],
            vec!["notice", "judge", "--source", "s", "--problems", &problems],
            vec![
                "findings",
                "record",
                "T1",
                "agent-team",
                "2026-12-04T10:15:00Z",
                &file,
            ],
            vec![
                "queue",
                "propose",
                "--project",
                "agent-team",
                "--summary",
                "s",
                "--body",
                &file,
                "Q1",
            ],
            vec![
                "consult", "check", "--for", "handoff", "research", "--file", &file,
            ],
            vec!["queue", "set", &file],
            vec![
                "findings",
                "look",
                "agent-team",
                "--apply",
                &look,
                "--task",
                "T1",
            ],
            vec!["memory", "regroup", "--map", &file, "agent-team"],
            vec!["memory", "revise", "T1", "--file", &rows],
            vec![
                "proof",
                "check",
                "--task",
                "T1",
                "--path",
                "docs/proofs/a.md",
                "--blob",
                "0123456789abcdef0123456789abcdef01234567",
                "--file",
                &file,
            ],
        ];
        let lines = EVERY_COMMAND_THAT_CALLS_TEAMD
            .iter()
            .map(|words| words.to_vec())
            .chain(with_a_file);
        for words in lines {
            let output = team(&fixture, &words);
            let seen = format!("{class:?} {words:?}: {}", text(&output.stderr));
            assert_eq!(output.status.code(), Some(i32::from(code)), "{seen}");
            assert!(
                text(&output.stderr).ends_with("a newer teamd's words\n"),
                "{seen}"
            );
        }
    }
    let asked = asked.lock().expect("the verbs asked");
    let unasked: Vec<Verb> = Verb::ALL
        .iter()
        .copied()
        .filter(|verb| !asked.contains(verb))
        .collect();
    assert_eq!(unasked, VERBS_NO_LISTED_COMMAND_ASKS);
}

#[test]
fn findings_apply_stops_at_the_first_refused_write_and_sends_no_later_one() {
    let fixture = fixture();
    let drop_of = |proposal: &str| {
        FindingsApplyStep::Drop(QueueDropRequest {
            proposal: proposal.to_owned(),
            reason: "its notes were all left".to_owned(),
        })
    };
    let planned = FindingsApplyAnswer {
        steps: vec![drop_of("proj-notes-one-t9"), drop_of("proj-notes-two-t9")],
        ..FindingsApplyAnswer::default()
    };
    let calls = Arc::new(Mutex::new(Vec::new()));
    let record = Arc::clone(&calls);
    serving(&fixture, move |call| {
        record.lock().expect("the calls").push(call.path.clone());
        if call.path == "/v1/findings/apply" {
            Reply::json(200, json(&planned))
        } else {
            let (status, body) = answered_error(Class::Refused, "a_reason", "the write is refused");
            Reply::json(status, body)
        }
    });
    let look = fixture.user.join("look");
    std::fs::create_dir_all(&look).expect("a directory");
    for (name, text) in [
        (
            "list.tsv",
            "# notes look list 2026-12-04T10:15:00Z\n# project agent-team\n# notes 0, shards 0\n# still open: none\n",
        ),
        ("rows.tsv", ""),
        ("causes.tsv", ""),
    ] {
        std::fs::write(look.join(name), text).expect("a file");
    }
    let look = look.display().to_string();

    let output = team(
        &fixture,
        &[
            "findings",
            "look",
            "agent-team",
            "--apply",
            &look,
            "--task",
            "T9",
        ],
    );

    assert_eq!(output.status.code(), Some(1), "{}", text(&output.stderr));
    assert_eq!(text(&output.stdout), "");
    assert_eq!(text(&output.stderr), "the write is refused\n");
    assert_eq!(
        *calls.lock().expect("the calls"),
        ["/v1/findings/apply", "/v1/queue/drop", "/v1/findings/apply",]
    );
}

const REPORT_ID: &str = "20261204T101500Z-0a1b2c";

fn report_answer() -> ReportShowAnswer {
    ReportShowAnswer {
        id: REPORT_ID.to_owned(),
        task: "T1".to_owned(),
        kind: "question".to_owned(),
        session: "aaaa1111".to_owned(),
        name: Some("T1-builder-01".to_owned()),
        at: "2026-12-04T10:15:00Z".to_owned(),
        events: vec![serde_json::json!({"event": "question", "task": "T1", "text": "which base?"})],
        pending: Vec::new(),
        target: None,
        next: format!("team-next T1 --report {REPORT_ID}"),
    }
}

#[test]
fn report_show_prints_the_recorded_report_as_lines() {
    let fixture = fixture();
    serve(
        &fixture,
        "/v1/reports/T1/20261204T101500Z-0a1b2c",
        (200, json(&report_answer())),
    );

    let output = team(&fixture, &["report", "show", "T1", REPORT_ID]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        text(&output.stdout),
        format!(
            "\
report:   {REPORT_ID}
task:     T1
session:  T1-builder-01, session aaaa1111
at:       2026-12-04T10:15:00Z
kind:     question
event:    {{\"event\":\"question\",\"task\":\"T1\",\"text\":\"which base?\"}}
next:     team-next T1 --report {REPORT_ID}
"
        )
    );
}

#[test]
fn report_show_json_prints_the_answer_as_one_object() {
    let fixture = fixture();
    serve(
        &fixture,
        "/v1/reports/T1/20261204T101500Z-0a1b2c",
        (200, json(&report_answer())),
    );

    let output = team(&fixture, &["report", "show", "T1", REPORT_ID, "--json"]);
    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    let printed: ReportShowAnswer = serde_json::from_slice(&output.stdout).expect("one object");
    assert_eq!(printed, report_answer());
    assert_eq!(
        output.stdout.iter().filter(|byte| **byte == b'\n').count(),
        1
    );
}

#[test]
fn report_show_of_a_report_the_ledger_does_not_hold_exits_1_naming_it() {
    let fixture = fixture();
    let error = Error::from(ReportReason::NoSuchReport {
        task: "T1".to_owned(),
        id: REPORT_ID.to_owned(),
    });
    serve(
        &fixture,
        "/v1/reports/T1/20261204T101500Z-0a1b2c",
        (
            http_status(Class::Refused),
            json(&ErrorEnvelope::from(&error)),
        ),
    );

    let output = team(&fixture, &["report", "show", "T1", REPORT_ID]);

    assert_eq!(output.status.code(), Some(1));
    assert_eq!(text(&output.stdout), "");
    assert_eq!(text(&output.stderr), format!("{error}\n"));
}

#[test]
fn report_show_without_a_service_exits_75() {
    let fixture = fixture();

    let output = team(&fixture, &["report", "show", "T1", REPORT_ID]);

    assert_eq!(output.status.code(), Some(75));
    assert_eq!(text(&output.stdout), "");
}

fn verdict_for(report: &Value, outcome: Outcome) -> Verdict {
    let id = report["id"].as_str().expect("id").to_owned();
    let (events, problems) = match outcome {
        Outcome::Recorded => (
            vec![serde_json::json!({"kind": report["kind"], "report_id": id})],
            Vec::new(),
        ),
        Outcome::Refused => (
            Vec::new(),
            vec!["first problem".to_owned(), "second".to_owned()],
        ),
    };
    Verdict {
        next: format!("team-next T1 --report {id}"),
        id,
        outcome,
        events,
        pending: Vec::new(),
        problems,
    }
}

fn serve_reports(fixture: &Fixture, outcomes: Vec<Outcome>) -> std::sync::mpsc::Receiver<Value> {
    let (sent, received) = std::sync::mpsc::channel();
    let outcomes = std::sync::Mutex::new(outcomes.into_iter());
    serving(fixture, move |call| {
        if (call.method.as_str(), call.path.as_str()) != ("POST", "/v1/reports") {
            return Reply::status(404);
        }
        let report: Value = serde_json::from_str(&call.body).expect("a report");
        let outcome = outcomes
            .lock()
            .expect("outcomes")
            .next()
            .expect("an outcome");
        let verdict = verdict_for(&report, outcome);
        sent.send(report).expect("the test listens");
        Reply::json(200, json(&verdict))
    });
    received
}

fn mcp(fixture: &Fixture, more: &[&str]) -> std::process::Child {
    Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["mcp", "--task", "T1", "--session", "T1-builder-01"])
        .args(more)
        .env_clear()
        .env("HOME", &fixture.user)
        .env("TEAM_HOME", &fixture.home)
        .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&fixture.user))
        .env("CLAUDE_CODE_SESSION_ID", "abcd1234-5678")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .expect("team mcp starts")
}

fn ask(child: &mut std::process::Child, requests: &[Value]) -> Vec<Value> {
    let mut stdin = child.stdin.take().expect("stdin");
    let mut stdout = BufReader::new(child.stdout.take().expect("stdout"));
    let mut answers = Vec::new();
    for request in requests {
        writeln!(stdin, "{request}").expect("request");
        if request.get("id").is_none() {
            continue;
        }
        let mut line = String::new();
        stdout.read_line(&mut line).expect("answer");
        answers.push(serde_json::from_str(&line).expect("one JSON answer"));
    }
    drop(stdin);
    let status = child.wait().expect("team mcp ends");
    assert!(status.success(), "{status:?}");
    answers
}

fn everything_under(dir: &Path) -> Vec<PathBuf> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(dir).expect("a directory") {
        let path = entry.expect("an entry").path();
        if path.is_dir() {
            found.extend(everything_under(&path));
        }
        found.push(path);
    }
    found.sort();
    found
}

fn report_call(id: u32, kind: &str, fields: Value) -> Value {
    serde_json::json!({"jsonrpc": "2.0", "id": id, "method": "tools/call",
        "params": {"name": "report", "arguments": {"kind": kind, "fields": fields}}})
}

#[test]
fn mcp_with_a_project_and_a_worktree_refuses_a_pr_its_docs_check_fails() {
    let fixture = fixture();
    let reports = serve_reports(&fixture, vec![Outcome::Recorded]);
    let worktree = fixture.user.join("worktree");
    std::fs::create_dir_all(worktree.join("docs")).expect("worktree");
    std::fs::write(worktree.join("docs/a.md"), "a wrong line\n").expect("doc");
    std::fs::write(
        fixture.home.join("projects.toml"),
        r#"[proj]
repo = "owner/proj"
path = "proj"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
docs_check = "read -r line < docs/a.md; echo \"docs/a.md: $line\"; exit 1"

[proj.pool]
provider = "git"
slots = ["proj/.claude/worktrees/1"]
"#,
    )
    .expect("registry");
    let worktree = worktree.to_str().expect("utf-8");
    let mut child = mcp(&fixture, &["--project", "proj", "--worktree", worktree]);

    let answers = ask(
        &mut child,
        &[
            report_call(
                1,
                "pr",
                serde_json::json!({"url": "https://github.com/owner/proj/pull/7"}),
            ),
            report_call(2, "paused", serde_json::json!({"why": "the base moved"})),
        ],
    );

    let refusal = answers[0]["result"]["content"][0]["text"]
        .as_str()
        .expect("text");
    assert!(
        refusal.starts_with("refused: proj's docs check failed, so nothing was sent; ")
            && refusal.ends_with("said:\ndocs/a.md: a wrong line"),
        "{refusal}"
    );
    assert_eq!(answers[0]["result"]["isError"], true);
    assert_eq!(answers[1]["result"]["isError"], false);
    let kinds: Vec<Value> = reports
        .try_iter()
        .map(|report| report["kind"].clone())
        .collect();
    assert_eq!(kinds, ["paused"]);
}

#[test]
fn mcp_takes_a_project_and_a_worktree_together_or_neither() {
    let fixture = fixture();
    for alone in [["--project", "proj"], ["--worktree", "/w"]] {
        let mut line = vec!["mcp", "--task", "T1", "--session", "s"];
        line.extend(alone);
        let output = team(&fixture, &line);
        assert_eq!(output.status.code(), Some(2), "{alone:?}: {output:?}");
        assert!(output.stdout.is_empty(), "{alone:?}: {output:?}");
    }
}

#[test]
fn mcp_over_stdio_sends_each_report_to_teamd_and_answers_its_verdict() {
    let fixture = fixture();
    let reports = serve_reports(&fixture, vec![Outcome::Recorded, Outcome::Refused]);
    let before = everything_under(&fixture.user);
    let mut child = mcp(&fixture, &[]);

    let answers = ask(
        &mut child,
        &[
            serde_json::json!({"jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "claude-code"}}}),
            serde_json::json!({"jsonrpc": "2.0", "method": "notifications/initialized"}),
            serde_json::json!({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}),
            report_call(3, "question", serde_json::json!({"text": "which base?"})),
            report_call(
                4,
                "blocked",
                serde_json::json!({"what": "push", "why": "denied"}),
            ),
        ],
    );
    let reports: Vec<Value> = reports.try_iter().collect();

    assert_eq!(answers[0]["result"]["serverInfo"]["name"], "team");
    assert_eq!(answers[1]["result"]["tools"][0]["name"], "report");
    assert_eq!(
        answers[1]["result"]["tools"][0]["inputSchema"],
        tool_schema()
    );
    assert_eq!(reports.len(), 2, "{reports:?}");
    for (report, (kind, fields)) in reports.iter().zip([
        ("question", serde_json::json!({"text": "which base?"})),
        (
            "blocked",
            serde_json::json!({"what": "push", "why": "denied"}),
        ),
    ]) {
        let id = report["id"].as_str().expect("id");
        let (stamp, random) = id.split_once('-').expect("stamp-random");
        assert!(
            stamp.len() == 16
                && stamp.ends_with('Z')
                && random.len() == 6
                && random.chars().all(|digit| digit.is_ascii_hexdigit()),
            "{id}"
        );
        assert_eq!(
            report,
            &serde_json::json!({
                "id": id,
                "task": "T1",
                "session": "T1-builder-01",
                "session_id": "abcd1234-5678",
                "kind": kind,
                "fields": fields,
                "at": report["at"],
            })
        );
        let at = report["at"].as_str().expect("at");
        assert_eq!(at.replace(['-', ':'], ""), stamp, "{report}");
    }
    let first = reports[0]["id"].as_str().expect("id");
    assert_eq!(
        answers[2]["result"],
        serde_json::json!({"content": [{"type": "text",
            "text": format!("recorded: {{\"kind\":\"question\",\"report_id\":\"{first}\"}}")}],
            "isError": false})
    );
    assert_eq!(
        answers[3]["result"],
        serde_json::json!({"content": [{"type": "text", "text": "refused: first problem; second"}],
            "isError": true})
    );
    assert_eq!(
        everything_under(&fixture.user),
        before,
        "team mcp writes no file"
    );
}

#[test]
fn mcp_with_no_teamd_sends_again_for_resend_for_then_names_the_report_not_recorded() {
    let fixture = fixture();
    let mut child = mcp(&fixture, &["--resend-for", "1"]);

    let answers = ask(
        &mut child,
        &[report_call(
            1,
            "paused",
            serde_json::json!({"why": "the base moved"}),
        )],
    );

    let said = answers[0]["result"]["content"][0]["text"]
        .as_str()
        .expect("text");
    let id = said
        .strip_prefix("teamd has not answered report ")
        .and_then(|rest| rest.split_once(' '))
        .map(|(id, _)| id)
        .expect(said);
    assert!(
        said.starts_with(&format!(
            "teamd has not answered report {id} in 1s: teamd is not running for "
        )),
        "{said}"
    );
    assert!(
        said.ends_with("; it is not recorded yet; report it again with the same kind and fields once teamd serves, which sends it under the same id so it is logged once, and meanwhile follow sops/worker-events.md's \"Report tool\""),
        "{said}"
    );
    assert_eq!(answers[0]["result"]["isError"], serde_json::json!(true));
}

#[test]
fn a_malformed_line_exits_2_and_help_exits_0() {
    let fixture = fixture();

    let malformed = team(&fixture, &["status", "--yaml"]);
    assert_eq!(malformed.status.code(), Some(2));
    assert!(!malformed.stderr.is_empty());

    let help = team(&fixture, &["status", "--help"]);
    assert_eq!(help.status.code(), Some(0));
    assert!(
        text(&help.stdout).ends_with("Full help: team status --help=full\n"),
        "{}",
        text(&help.stdout)
    );
}

fn serve_posts(fixture: &Fixture, closed: usize) -> team_api::fake::Seen {
    let fake = Fake::serve(&fixture.runtime, &fixture.home, move |call| {
        if call.path != "/v1/posts" {
            return Reply::status(404);
        }
        if call.nth < closed {
            return Reply::close();
        }
        Reply::json(
            200,
            r#"{"post":"post-1","messages":["1501","1502"]}"#.to_owned(),
        )
    })
    .expect("the fake serves");
    fake.detach()
}

fn call_ids(seen: &team_api::fake::Seen) -> Vec<String> {
    seen.except_hello()
        .iter()
        .map(|call| {
            let body: Value = serde_json::from_str(&call.body).expect("a post");
            body["call"].as_str().unwrap_or("none").to_owned()
        })
        .collect()
}

fn a_text(fixture: &Fixture) -> String {
    let file = fixture.user.join("text.md");
    std::fs::write(&file, "a text\n").expect("a file");
    file.display().to_string()
}

#[test]
fn post_whose_connection_teamd_drops_is_sent_again_under_its_call_id_and_prints_the_messages() {
    let fixture = fixture();
    let seen = serve_posts(&fixture, 1);
    let file = a_text(&fixture);

    let output = team(&fixture, &["post", "--coordinator", "--file", &file]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(text(&output.stdout), "1501\n1502\n");
    let ids = call_ids(&seen);
    assert_eq!(ids.len(), 2, "{ids:?}");
    assert_eq!(ids[0], ids[1]);
    assert_eq!(ids[0].len(), 32, "{ids:?}");
    assert!(
        ids[0]
            .chars()
            .all(|digit| digit.is_ascii_digit() || ('a'..='f').contains(&digit)),
        "{ids:?}"
    );
}

#[test]
fn two_runs_of_post_carry_two_call_ids() {
    let fixture = fixture();
    let seen = serve_posts(&fixture, 0);
    let file = a_text(&fixture);

    for _ in 0..2 {
        let output = team(&fixture, &["post", "--coordinator", "--file", &file]);
        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    }

    let ids = call_ids(&seen);
    assert_eq!(ids.len(), 2, "{ids:?}");
    assert_ne!(ids[0], ids[1]);
}

#[test]
fn post_with_no_teamd_exits_75_at_once_sending_nothing() {
    let fixture = fixture();
    let file = a_text(&fixture);
    let began = std::time::Instant::now();

    let output = team(&fixture, &["post", "--coordinator", "--file", &file]);

    assert_eq!(output.status.code(), Some(75), "{}", text(&output.stderr));
    assert!(
        text(&output.stderr).starts_with("teamd is not running"),
        "{}",
        text(&output.stderr)
    );
    assert!(began.elapsed() < std::time::Duration::from_secs(1));
}

#[test]
fn post_teamd_answers_with_an_error_is_sent_once_and_exits_by_its_class() {
    let fixture = fixture();
    let refused = team_model::error::Error::from(team_model::error::DoorReason::SentAlready {
        what: "the post".to_owned(),
        detail: "door-discord refused it".to_owned(),
    });
    let fake = Fake::serve(&fixture.runtime, &fixture.home, move |_| {
        Reply::json(
            team_api::wire::http_status(refused.class),
            serde_json::to_string(&team_api::wire::ErrorEnvelope::from(&refused))
                .expect("an envelope"),
        )
    })
    .expect("the fake serves");
    let seen = fake.detach();
    let file = a_text(&fixture);

    let output = team(&fixture, &["post", "--coordinator", "--file", &file]);

    assert_eq!(output.status.code(), Some(1), "{}", text(&output.stderr));
    assert_eq!(call_ids(&seen).len(), 1);
}

#[test]
fn post_retract_carries_no_call_id_and_is_not_sent_again() {
    let fixture = fixture();
    let seen = serve_posts(&fixture, usize::MAX);

    let output = team(
        &fixture,
        &["post", "--interview", "T1", "--retract", "1562"],
    );

    assert_eq!(output.status.code(), Some(75), "{}", text(&output.stderr));
    assert_eq!(call_ids(&seen), vec!["none".to_owned()]);
}

fn serve_asks(fixture: &Fixture, closed: usize) -> team_api::fake::Seen {
    let fake = Fake::serve(&fixture.runtime, &fixture.home, move |call| {
        if call.path != "/v1/asks" {
            return Reply::status(404);
        }
        if call.nth < closed {
            return Reply::close();
        }
        Reply::json(
            200,
            r#"{"task":"T1","id":"q1","question":["1501","1502"],"ping":"1503","push":{"tasks":["T1"],"kinds":["asked"]}}"#
                .to_owned(),
        )
    })
    .expect("the fake serves");
    fake.detach()
}

#[test]
fn ask_whose_connection_teamd_drops_is_sent_again_under_its_call_id_and_runs_the_push() {
    let fixture = fixture();
    let seen = serve_asks(&fixture, 1);
    let file = a_text(&fixture);
    let lib = fixture.user.join("lib");
    std::fs::create_dir_all(&lib).expect("the lib");
    let push = lib.join("ledger-push");
    std::fs::write(
        &push,
        "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"${0%/*}/pushed\"\n",
    )
    .expect("the push");
    std::fs::set_permissions(&push, std::os::unix::fs::PermissionsExt::from_mode(0o755))
        .expect("the push runs");

    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["ask", "--file", &file, "T1", "q1"])
        .env_clear()
        .env("HOME", &fixture.user)
        .env("TEAM_HOME", &fixture.home)
        .env("TEAM_LIB", &lib)
        .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&fixture.user))
        .output()
        .expect("team runs");

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        text(&output.stdout),
        "{\"task\":\"T1\",\"id\":\"q1\",\"question\":[\"1501\",\"1502\"],\"ping\":\"1503\"}\n"
    );
    assert_eq!(
        std::fs::read_to_string(lib.join("pushed")).expect("the push ran"),
        "T1\n--\nasked\n"
    );
    let ids = call_ids(&seen);
    assert_eq!(ids.len(), 2, "{ids:?}");
    assert_eq!(ids[0], ids[1]);
    assert_eq!(ids[0].len(), 32, "{ids:?}");
}

#[test]
fn two_runs_of_ask_carry_two_call_ids() {
    let fixture = fixture();
    let seen = serve_asks(&fixture, 0);
    let file = a_text(&fixture);

    for _ in 0..2 {
        let output = team(&fixture, &["ask", "--file", &file, "T1", "q1"]);
        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    }

    let ids = call_ids(&seen);
    assert_eq!(ids.len(), 2, "{ids:?}");
    assert_ne!(ids[0], ids[1]);
}

#[test]
fn ask_with_no_teamd_exits_75_at_once_sending_nothing() {
    let fixture = fixture();
    let file = a_text(&fixture);
    let began = std::time::Instant::now();

    let output = team(&fixture, &["ask", "--file", &file, "T1", "q1"]);

    assert_eq!(output.status.code(), Some(75), "{}", text(&output.stderr));
    assert!(
        text(&output.stderr).starts_with("teamd is not running"),
        "{}",
        text(&output.stderr)
    );
    assert!(began.elapsed() < std::time::Duration::from_secs(1));
}

fn team_as_session(fixture: &Fixture, session: &str, words: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_team"))
        .args(words)
        .env_clear()
        .env("HOME", &fixture.user)
        .env("TEAM_HOME", &fixture.home)
        .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&fixture.user))
        .env("CLAUDE_CODE_SESSION_ID", session)
        .output()
        .expect("team runs")
}

fn consult_answer() -> String {
    serde_json::json!({"consults": [
        {
            "reference": "0123456789ab", "record": "0123456789abcdef", "task": "T7",
            "recorded": "2026-12-14T10:00:00Z", "mode": "choose", "outcome": "recorded",
            "session": "0a1b2c3d", "first": "B", "margin": "clear",
            "summary": "Which store should hold the records?"
        },
        {
            "task": "team", "recorded": "2026-12-13T09:00:00Z", "mode": "unknown",
            "outcome": "refused", "session": "0a1b2c3d",
            "summary": "the consultant used 2 tools"
        }
    ]})
    .to_string()
}

#[test]
fn consult_list_prints_a_line_a_consult_and_sends_the_filters() {
    let fixture = fixture();
    let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let log = seen.clone();
    let answer = consult_answer();
    serving(&fixture, move |call| {
        log.lock()
            .expect("lock")
            .push((call.path.clone(), call.query.clone()));
        Reply::json(200, answer.clone())
    });

    let output = team_as_session(
        &fixture,
        "0a1b2c3d-1111-2222-3333-444455556666",
        &["consult", "list", "--task", "T7", "--mine"],
    );

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        text(&output.stdout),
        "0123456789ab 2026-12-14T10:00:00Z choose recorded Which store should hold the records?\n\
         - 2026-12-13T09:00:00Z unknown refused the consultant used 2 tools\n"
    );
    let seen = seen.lock().expect("lock");
    assert_eq!(seen[0].0, "/v1/consults");
    assert_eq!(seen[0].1.as_deref(), Some("task=T7&session=0a1b2c3d"));
}

fn due_project(name: &str, last: &Value, open: &Value, reason: &Value) -> Value {
    serde_json::json!({
        "project": name, "directories": [name], "memories": 12, "waiting_rules": 6,
        "due": {"ended": 1, "unreadable": 2, "unchecked": 3, "aged": 4, "rules": 5},
        "late_days": 9, "asked": 7, "standing": null, "last": last, "open": open,
        "review_due": !reason.is_null(), "reason": reason,
    })
}

fn due_answer(list: Option<&str>) -> Value {
    let review = serde_json::json!({"task": "T8", "opened": "2026-12-01"});
    let mut answer = serde_json::json!({
        "schema": "team-memory-due/1",
        "limits": {
            "days_between_checks": 21, "days_a_rule_waits": 8, "rows_a_review": 120,
            "days_between_reviews": 3,
        },
        "projects": [
            due_project("proj", &review, &serde_json::json!("T9"), &serde_json::json!("a memory has ended")),
            due_project("other", &Value::Null, &serde_json::json!("T9"), &Value::Null),
            due_project("third", &Value::Null, &Value::Null, &Value::Null),
        ],
        "findings": [{
            "task": null, "kind": "memory-due", "session": "proj", "name": null,
            "next": "run the memory-review skill", "text": "memory review due for proj",
        }],
    });
    if let Some(list) = list {
        answer["list"] = serde_json::json!(list);
    }
    answer
}

fn numbers_answer(percent: Option<usize>, chain: usize, task: Option<&str>) -> Value {
    serde_json::json!({
        "schema": "team-findings-numbers/1", "project": "proj",
        "since": "2026-12-01T00:00:00Z", "until": "2026-12-12T18:00:00Z",
        "tasks_opened": 40, "fix_notes": 10, "fix_notes_percent": percent,
        "fix_notes_per_hundred_notes": percent.map(|_| 5), "fix_notes_after_another": 6,
        "deepest_chain": chain, "deepest_chain_task": task, "notes_recorded": 200,
        "notes_user": 7, "notes_dropped": 12, "notes_expired": 9, "notes_taken": 80,
        "notes_taken_left": 16, "notes_taken_left_percent": percent.map(|_| 20),
        "notes_left_by_their_reviews": 35, "tasks_merged": 8, "reviews": 21, "looks": [],
    })
}

#[test]
fn findings_numbers_prints_its_lines_with_a_dash_for_nothing_to_divide_by() {
    let mut looked = numbers_answer(Some(25), 4, Some("T31"));
    looked["looks"] = serde_json::json!([
        {"task": "T9", "opened": "2026-12-02T00:00:00Z", "causes": 4, "tasks_opened": 3, "notes_left": 2},
        {"task": "T12", "opened": "2026-12-09T00:00:00Z", "causes": 0, "tasks_opened": 0, "notes_left": 0},
    ]);
    for (answer, printed) in [
        (
            numbers_answer(Some(25), 4, Some("T31")),
            "proj, 2026-12-01T00:00:00Z to 2026-12-12T18:00:00Z\n\
             tasks opened: 40; fix review notes: 10 (25%, 5 for each 100 notes recorded); of those, fix notes another such task left: 6\n\
             deepest chain: 4 tasks, ending in T31\n\
             notes: 200 recorded, 7 marked user, 12 dropped, 9 expired; taken by those tasks: 80, 16 of them left by such tasks (20%); left by their reviews: 35\n\
             those tasks: 8 merged, 21 reviews\n",
        ),
        (
            looked,
            "proj, 2026-12-01T00:00:00Z to 2026-12-12T18:00:00Z\n\
             tasks opened: 40; fix review notes: 10 (25%, 5 for each 100 notes recorded); of those, fix notes another such task left: 6\n\
             deepest chain: 4 tasks, ending in T31\n\
             notes: 200 recorded, 7 marked user, 12 dropped, 9 expired; taken by those tasks: 80, 16 of them left by such tasks (20%); left by their reviews: 35\n\
             those tasks: 8 merged, 21 reviews\n\
             look T9, opened 2026-12-02T00:00:00Z: 4 causes, 3 opened as tasks, whose reviews left 2 notes\n\
             look T12, opened 2026-12-09T00:00:00Z: 0 causes, 0 opened as tasks, whose reviews left 0 notes\n",
        ),
        (
            numbers_answer(None, 0, None),
            "proj, 2026-12-01T00:00:00Z to 2026-12-12T18:00:00Z\n\
             tasks opened: 40; fix review notes: 10 (-, - for each 100 notes recorded); of those, fix notes another such task left: 6\n\
             deepest chain: 0 tasks\n\
             notes: 200 recorded, 7 marked user, 12 dropped, 9 expired; taken by those tasks: 80, 16 of them left by such tasks (-); left by their reviews: 35\n\
             those tasks: 8 merged, 21 reviews\n",
        ),
    ] {
        let fixture = fixture();
        serve(&fixture, "/v1/findings/numbers", (200, answer.to_string()));
        let words = [
            "findings",
            "numbers",
            "proj",
            "--since",
            "2026-12-01T00:00:00Z",
        ];

        let output = team(&fixture, &words);
        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
        assert_eq!(text(&output.stdout), printed);

        let output = team(&fixture, &[&words[..], &["--json"]].concat());
        let json: Value = serde_json::from_str(&text(&output.stdout)).expect("json");
        assert_eq!(json, answer);
    }
}

#[test]
fn findings_numbers_sends_its_window_and_refuses_a_backwards_one_and_a_name_no_project_has() {
    let fixture = fixture();
    let seen = Arc::new(Mutex::new(Vec::new()));
    let log = Arc::clone(&seen);
    serving(&fixture, move |call| {
        log.lock().expect("lock").push(call.query.clone());
        Reply::json(200, numbers_answer(Some(25), 4, Some("T31")).to_string())
    });
    let asked = |project: &str, since: &str, until: &str| {
        team(
            &fixture,
            &[
                "findings", "numbers", project, "--since", since, "--until", until,
            ],
        )
    };
    let (early, late) = ("2026-12-01T00:00:00Z", "2026-12-12T18:00:00Z");

    for until in [late, early] {
        let output = asked("proj", early, until);
        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    }
    let backwards = asked("proj", late, early);
    assert_eq!(backwards.status.code(), Some(2));
    assert_eq!(text(&backwards.stdout), "");
    let stderr = text(&backwards.stderr);
    assert!(
        stderr.contains("--until is before --since")
            && stderr.contains("Usage: team findings numbers"),
        "{stderr}"
    );
    let unnamed = asked("a&since=x", early, late);
    assert_eq!(unnamed.status.code(), Some(1));
    assert!(text(&unnamed.stderr).contains("a&since=x"));
    assert_eq!(
        team(&fixture, &["findings", "numbers", "proj"])
            .status
            .code(),
        Some(2)
    );
    assert_eq!(
        *seen.lock().expect("lock"),
        [late, early].map(|until| Some(format!("project=proj&since={early}&until={until}")))
    );
}

#[test]
fn memory_due_prints_a_line_a_project_with_its_counts_its_last_review_and_its_state() {
    let fixture = fixture();
    let answer = due_answer(None);
    serve(&fixture, "/v1/memory/due", (200, answer.to_string()));

    let output = team(&fixture, &["memory", "due"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    let counts = "15 due of 12 memories and 6 waiting rules (1 ended, 2 unreadable, 3 never checked or edited since, 4 checked 21 days ago or more, 5 rules waiting 8 days), oldest check 9 days late, 7 asked of Daniel";
    assert_eq!(
        text(&output.stdout),
        format!(
            "proj: {counts}; last review T8, opened 2026-12-01; review due: a memory has ended\n\
             other: {counts}; last review none; review open: T9\n\
             third: {counts}; last review none; not due\n"
        )
    );
    let output = team(&fixture, &["memory", "due", "--json"]);
    let printed: Value = serde_json::from_str(&text(&output.stdout)).expect("json");
    assert_eq!(printed, answer);
}

#[test]
fn memory_due_with_no_teamd_exits_75_and_prints_nothing_on_stdout() {
    let fixture = fixture();
    for words in [
        &["memory", "due"][..],
        &["memory", "due", "--json"],
        &["memory", "due", "proj", "--list"],
    ] {
        let output = team(&fixture, words);
        assert_eq!(output.status.code(), Some(75), "{words:?}");
        assert_eq!(text(&output.stdout), "", "{words:?}");
        assert!(text(&output.stderr).contains("teamd"), "{words:?}");
    }
}

#[test]
fn memory_due_list_prints_the_answers_rows_and_sends_the_project_and_the_limit() {
    let fixture = fixture();
    let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let log = seen.clone();
    let rows = "# project proj\nmemory\tproj\ta\tm\tended\n";
    serving(&fixture, move |call| {
        log.lock()
            .expect("lock")
            .push((call.path.clone(), call.query.clone()));
        Reply::json(200, due_answer(Some(rows)).to_string())
    });

    for words in [
        &["memory", "due", "proj", "--list"][..],
        &["memory", "due", "--list", "--limit", "5", "proj"],
        &["memory", "due", "proj", "other"],
    ] {
        let output = team(&fixture, words);
        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
        assert_eq!(text(&output.stdout), rows);
    }
    let seen = seen.lock().expect("lock");
    let sent: Vec<&str> = seen
        .iter()
        .map(|(_, query)| query.as_deref().unwrap_or_default())
        .collect();
    assert_eq!(seen[0].0, "/v1/memory/due");
    assert_eq!(
        sent,
        [
            "project=proj&list=true",
            "project=proj&list=true&limit=5",
            "project=proj&project=other"
        ]
    );
}

#[test]
fn memory_due_takes_a_list_of_exactly_one_project_and_refuses_a_name_no_project_has() {
    let fixture = fixture();
    for words in [
        &["memory", "due", "--list"][..],
        &["memory", "due", "--list", "proj", "other"],
        &["memory", "due", "proj", "--limit", "5"],
        &["memory", "mark"],
        &["memory", "revise", "T7"],
        &["memory", "revise", "--file", "rows.tsv"],
    ] {
        let output = team(&fixture, words);
        assert_eq!(output.status.code(), Some(2), "{words:?}");
        assert_eq!(text(&output.stdout), "", "{words:?}");
        assert!(
            text(&output.stderr).contains(&format!("Usage: team memory {}", words[1])),
            "{}",
            text(&output.stderr)
        );
    }
    let output = team(&fixture, &["memory", "due", "a&list=true"]);
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(text(&output.stdout), "");
    assert!(text(&output.stderr).contains("a&list=true"));
}

const REVISE_ROWS: &str = "# the review of T7\nkeep\tproj\ta\t0123456789ab\nreplace\tproj\tb\t123456789abc\tits day was wrong\nretire\tproj\tc\t-\tnobody can read it\nreplace\tother\tb\t23456789abcd\tthe same name elsewhere\nfile\tproj-t1-memory-told\tindex\nticket\tproj-t2-memory-told\tsay it in the lint\ndrop\tproj-t3-memory-told\tthe code does it\n";

fn revising(fixture: &Fixture) -> (String, Arc<Mutex<Vec<Value>>>) {
    let review = fixture.user.join("review");
    std::fs::create_dir_all(review.join("proj")).expect("a directory");
    std::fs::create_dir_all(review.join("other")).expect("a directory");
    let rows = review.join("changes.tsv");
    std::fs::write(&rows, REVISE_ROWS).expect("a file");
    let asked = Arc::new(Mutex::new(Vec::new()));
    let record = Arc::clone(&asked);
    serving(fixture, move |call| {
        if (call.method.as_str(), call.path.as_str()) != ("POST", "/v1/memory/revise") {
            return Reply::status(404);
        }
        record
            .lock()
            .expect("the bodies")
            .push(serde_json::from_str(&call.body).expect("a body"));
        Reply::json(
            200,
            serde_json::json!({
                "lines": ["replaced proj/b", "proj: 1 kept, 1 replaced, 1 retired, 0 asked"],
                "warnings": ["no line links proj/b"],
            })
            .to_string(),
        )
    });
    (rows.display().to_string(), asked)
}

#[test]
fn memory_revise_sends_the_rows_with_each_replacement_beside_them_and_prints_the_answer() {
    let fixture = fixture();
    let (rows, asked) = revising(&fixture);
    let review = fixture.user.join("review");
    std::fs::write(review.join("proj/b.md"), "the new b\n").expect("a file");
    std::fs::write(review.join("other/b.md"), "the other b\n").expect("a file");
    std::fs::write(review.join("proj/a.md"), "no row replaces it\n").expect("a file");
    for words in [
        &["memory", "revise", "T7", "--file", &rows][..],
        &["memory", "revise", "--dry-run", "--file", &rows, "T7"],
    ] {
        let output = team(&fixture, words);
        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
        assert_eq!(
            text(&output.stdout),
            "replaced proj/b\nproj: 1 kept, 1 replaced, 1 retired, 0 asked\n"
        );
        assert_eq!(
            text(&output.stderr),
            "team memory revise: no line links proj/b\n"
        );
    }
    let sent = |dry_run: bool| {
        serde_json::json!({
            "task": "T7",
            "changes": REVISE_ROWS,
            "replacements": {"other/b": "the other b\n", "proj/b": "the new b\n"},
            "dry_run": dry_run,
        })
    };
    assert_eq!(
        *asked.lock().expect("the bodies"),
        [sent(false), sent(true)]
    );
}

#[test]
fn memory_revise_asks_nothing_while_a_replacement_or_the_file_itself_is_missing() {
    let fixture = fixture();
    let (rows, asked) = revising(&fixture);
    let output = team(&fixture, &["memory", "revise", "T7", "--file", &rows]);
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(text(&output.stdout), "");
    let beside = fixture.user.join("review");
    assert_eq!(
        text(&output.stderr),
        format!(
            "line 3: its replacement {0}/proj/b.md is not there\nline 5: its replacement {0}/other/b.md is not there\n",
            beside.display()
        )
    );
    let gone = beside.join("gone.tsv").display().to_string();
    let output = team(&fixture, &["memory", "revise", "T7", "--file", &gone]);
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(text(&output.stderr), format!("{gone} is not there\n"));
    assert_eq!(*asked.lock().expect("the bodies"), Vec::<Value>::new());
}

#[test]
fn consult_list_json_is_a_list_of_the_same_fields() {
    let fixture = fixture();
    serve(&fixture, "/v1/consults", (200, consult_answer()));

    let output = team(&fixture, &["consult", "list", "--json"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    let listed: Value = serde_json::from_str(&text(&output.stdout)).expect("json");
    let listed = listed.as_array().expect("a list");
    assert_eq!(listed.len(), 2);
    assert_eq!(listed[0]["reference"], "0123456789ab");
    assert_eq!(listed[0]["first"], "B");
    assert_eq!(listed[1]["outcome"], "refused");
}

#[test]
fn consult_list_with_no_consult_says_so_and_mine_needs_a_session() {
    let fixture = fixture();
    serve(
        &fixture,
        "/v1/consults",
        (200, r#"{"consults":[]}"#.to_owned()),
    );

    let none = team(&fixture, &["consult", "list"]);
    assert_eq!(none.status.code(), Some(0), "{}", text(&none.stderr));
    assert_eq!(text(&none.stdout), "No consult is recorded.\n");

    let mine = team(&fixture, &["consult", "list", "--mine"]);
    assert_eq!(mine.status.code(), Some(1));
    assert!(
        text(&mine.stderr).contains("CLAUDE_CODE_SESSION_ID"),
        "{}",
        text(&mine.stderr)
    );
}

#[test]
fn consult_show_prints_the_record_file() {
    let fixture = fixture();
    let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let log = seen.clone();
    let answer = serde_json::json!({"consults": [{
        "reference": "0123456789ab", "task": "T7", "recorded": "2026-12-14T10:00:00Z",
        "mode": "choose", "outcome": "recorded", "session": "0a1b2c3d",
        "summary": "q", "text": "# Consult\nthe record\n"
    }]})
    .to_string();
    serving(&fixture, move |call| {
        log.lock().expect("lock").push(call.query.clone());
        Reply::json(200, answer.clone())
    });

    let output = team(&fixture, &["consult", "show", "0123456789ab"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(text(&output.stdout), "# Consult\nthe record\n");
    assert_eq!(
        seen.lock().expect("lock")[0].as_deref(),
        Some("ref=0123456789ab")
    );
}

#[test]
fn consult_check_sends_the_files_and_prints_the_rendered_text() {
    let fixture = fixture();
    let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let log = seen.clone();
    serving(&fixture, move |call| {
        log.lock()
            .expect("lock")
            .push((call.method.clone(), call.path.clone(), call.body.clone()));
        Reply::json(200, r#"{"text":"Consulted (choose): holds\n"}"#.to_owned())
    });
    let text_file = fixture.user.join("body.md");
    std::fs::write(
        &text_file,
        "Recommended: A\nConsult: 0123456789ab recommends A\n",
    )
    .expect("a file");
    let report = fixture.user.join("report.md");
    std::fs::write(&report, "findings\n").expect("a file");

    let output = team(
        &fixture,
        &[
            "consult",
            "check",
            "--for",
            "handoff",
            "research",
            "--file",
            &text_file.display().to_string(),
            "--report",
            &report.display().to_string(),
            "--task",
            "T7",
        ],
    );

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(text(&output.stdout), "Consulted (choose): holds\n");
    let seen = seen.lock().expect("lock");
    assert_eq!(seen[0].0, "POST");
    assert_eq!(seen[0].1, "/v1/consults/check");
    let sent: Value = serde_json::from_str(&seen[0].2).expect("json");
    assert_eq!(
        sent,
        serde_json::json!({
            "purpose": "handoff", "of": "research",
            "text": "Recommended: A\nConsult: 0123456789ab recommends A\n",
            "report": "findings\n", "task": "T7"
        })
    );
}

#[test]
fn consult_check_prints_a_refusal_on_stderr_and_exits_1() {
    let fixture = fixture();
    serve_whatever_is_asked(
        &fixture,
        answered_error(
            Class::Refused,
            "consults_refused",
            "the consult lines are refused:\n- line 1: Recommended: has no Consult: line",
        ),
    );
    let text_file = fixture.user.join("body.md");
    std::fs::write(&text_file, "Recommended: A\n").expect("a file");

    let output = team(
        &fixture,
        &[
            "consult",
            "check",
            "--for",
            "ask",
            "q1",
            "--file",
            &text_file.display().to_string(),
        ],
    );

    assert_eq!(output.status.code(), Some(1));
    assert_eq!(text(&output.stdout), "");
    assert_eq!(
        text(&output.stderr),
        "the consult lines are refused:\n- line 1: Recommended: has no Consult: line\n"
    );
}

#[test]
fn consult_check_names_a_file_it_cannot_read_and_a_missing_service_exits_75() {
    let fixture = fixture();
    let missing = fixture.user.join("none.md");

    let unread = team(
        &fixture,
        &[
            "consult",
            "check",
            "--for",
            "handoff",
            "decision",
            "--file",
            &missing.display().to_string(),
        ],
    );
    assert_eq!(unread.status.code(), Some(1));
    assert!(
        text(&unread.stderr).contains("cannot read"),
        "{}",
        text(&unread.stderr)
    );

    let present = fixture.user.join("body.md");
    std::fs::write(&present, "x\n").expect("a file");
    let down = team(
        &fixture,
        &[
            "consult",
            "check",
            "--for",
            "handoff",
            "decision",
            "--file",
            &present.display().to_string(),
        ],
    );
    assert_eq!(down.status.code(), Some(75));
}

mod proof_commands {
    use super::{Fixture, Value, fixture, serving, team, text};
    use std::path::PathBuf;
    use std::sync::{Arc, Mutex};

    use team_api::fake::Reply;
    use team_model::consult::{Record, RecordFields};
    use team_model::ids::{TaskId, Ts};
    use team_model::proof::packet_head;

    const PATH: &str = "docs/proofs/scan-cost.md";
    const BLOB: &str = "0123456789abcdef0123456789abcdef01234567";
    const OTHER_BLOB: &str = "fedcba9876543210fedcba9876543210fedcba98";
    const HEAD: &str = "89abcdef0123456789abcdef0123456789abcdef";
    const GOOD: &str = "---\nkind: proof\ncovers: [crates/team-model/src/proof.rs, bin/lib/]\ntask: T895\nverified: 2026-12-17\n---\n\n# A scan reads each byte at least once\n\n## Metric\nBytes read, on one repository.\n\n## Model\nThe disk is read once, nothing is cached.\n\n## Bound\nAny answer depends on every byte, so every byte is read.\n\n## Measurement\nRun `scan .` on the repository.\n\n## Gap\n1.0, since the scan reads each byte once.\n";

    fn task() -> TaskId {
        TaskId::new("T895").expect("a task id")
    }

    fn record(packet: &str, stronger: &str, recorded: &str) -> Record {
        let fields = RecordFields {
            task: Some(task()),
            session: String::from("0a1b2c3d"),
            role: Some(String::from("builder")),
            model: Some(String::from("claude-opus-5-5")),
            recorded: Ts::new(recorded).expect("a time"),
        };
        let verdict = format!(
            "```verdict\nstronger: {stronger}\nreason: the bound holds\nweakest: one run only\n```\n"
        );
        Record::new(fields, packet, &verdict).expect("a record")
    }

    fn audit_packet(blob: &str, text: &str) -> String {
        format!(
            "{}E2. \"scan . read 10 bytes\" - the run\nReasoning:\nNone.\n",
            packet_head(&task(), PATH, blob, HEAD, text)
        )
    }

    fn proof_file(fixture: &Fixture, text: &str) -> String {
        let file = fixture.user.join("proof.md");
        std::fs::write(&file, text).expect("a file");
        file.display().to_string()
    }

    fn serve_records(
        fixture: &Fixture,
        records: Vec<Record>,
        extra: Vec<Value>,
    ) -> Arc<Mutex<Vec<Option<String>>>> {
        let seen = Arc::new(Mutex::new(Vec::new()));
        let log = seen.clone();
        serving(fixture, move |call| {
            log.lock().expect("lock").push(call.query.clone());
            let query = call.query.clone().unwrap_or_default();
            let listed = |record: &Record, with_text: bool| {
                let mut one = serde_json::json!({
                    "reference": record.reference(), "task": "T895",
                    "recorded": record.fields.recorded.to_string(), "mode": "audit",
                    "outcome": "recorded", "session": "0a1b2c3d", "summary": "an audit"
                });
                if with_text {
                    one["text"] = Value::String(record.render());
                }
                one
            };
            let consults: Vec<Value> = match query.strip_prefix("ref=") {
                Some(reference) => records
                    .iter()
                    .filter(|record| record.reference() == reference)
                    .map(|record| listed(record, true))
                    .collect(),
                None => records
                    .iter()
                    .map(|record| listed(record, false))
                    .chain(extra.iter().cloned())
                    .collect(),
            };
            Reply::json(200, serde_json::json!({ "consults": consults }).to_string())
        });
        seen
    }

    fn check(fixture: &Fixture, text: &str, blob: &str) -> std::process::Output {
        let file = proof_file(fixture, text);
        team(
            fixture,
            &[
                "proof", "check", "--task", "T895", "--path", PATH, "--blob", blob, "--file", &file,
            ],
        )
    }

    fn answer(output: &std::process::Output) -> Value {
        serde_json::from_str(&text(&output.stdout)).expect("one JSON object")
    }

    fn problems(answer: &Value) -> Vec<String> {
        answer["problems"]
            .as_array()
            .expect("a list")
            .iter()
            .map(|one| one.as_str().expect("a string").to_owned())
            .collect()
    }

    #[test]
    fn a_proof_with_a_bound_audit_exits_0_and_prints_the_audit() {
        let fixture = fixture();
        let found = record(&audit_packet(BLOB, GOOD), "claim", "2026-12-16T10:00:00Z");
        let seen = serve_records(&fixture, vec![found.clone()], Vec::new());

        let output = check(&fixture, GOOD, BLOB);

        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
        let answer = answer(&output);
        assert_eq!(answer["path"], PATH);
        assert_eq!(answer["blob"], BLOB);
        assert_eq!(
            answer["covers"],
            serde_json::json!(["crates/team-model/src/proof.rs", "bin/lib/"])
        );
        assert_eq!(answer["problems"], serde_json::json!([]));
        assert_eq!(
            answer["audit"],
            serde_json::json!({
                "ref": found.reference(), "recorded": "2026-12-16T10:00:00Z",
                "outcome": "holds", "weakest": "one run only", "reason": "the bound holds"
            })
        );
        let seen = seen.lock().expect("lock");
        assert_eq!(seen[0].as_deref(), Some("task=T895"));
        assert_eq!(
            seen[1].as_deref(),
            Some(format!("ref={}", found.reference()).as_str())
        );
    }

    #[test]
    fn the_json_keys_come_in_the_specs_order() {
        let fixture = fixture();
        serve_records(
            &fixture,
            vec![record(
                &audit_packet(BLOB, GOOD),
                "negation",
                "2026-12-16T10:00:00Z",
            )],
            Vec::new(),
        );

        let output = check(&fixture, GOOD, BLOB);

        let line = text(&output.stdout);
        let at = |key: &str| line.find(&format!("\"{key}\":")).expect("a key");
        assert!(
            at("path") < at("blob")
                && at("blob") < at("covers")
                && at("covers") < at("problems")
                && at("problems") < at("audit"),
            "{line}"
        );
        assert_eq!(line.matches('\n').count(), 1, "{line:?}");
    }

    #[test]
    fn a_found_audit_of_any_outcome_is_not_a_problem() {
        for (stronger, outcome) in [("negation", "reversed"), ("neither", "split")] {
            let fixture = fixture();
            serve_records(
                &fixture,
                vec![record(
                    &audit_packet(BLOB, GOOD),
                    stronger,
                    "2026-12-16T10:00:00Z",
                )],
                Vec::new(),
            );

            let output = check(&fixture, GOOD, BLOB);

            assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
            assert_eq!(answer(&output)["audit"]["outcome"], outcome);
        }
    }

    #[test]
    fn a_proof_with_no_audit_exits_1_and_names_team_proof_packet() {
        let fixture = fixture();
        serve_records(&fixture, Vec::new(), Vec::new());

        let output = check(&fixture, GOOD, BLOB);

        assert_eq!(output.status.code(), Some(1), "{}", text(&output.stderr));
        let answer = answer(&output);
        assert_eq!(answer["audit"], Value::Null);
        assert_eq!(
            problems(&answer),
            [format!(
                "no audit of {PATH}@0123456789ab: write its packet with team proof packet and audit it by the consult skill"
            )]
        );
    }

    #[test]
    fn an_audit_of_an_older_blob_is_stale_and_names_both_blobs() {
        let fixture = fixture();
        let old = record(
            &audit_packet(OTHER_BLOB, GOOD),
            "claim",
            "2026-12-16T10:00:00Z",
        );
        serve_records(&fixture, vec![old.clone()], Vec::new());

        let output = check(&fixture, GOOD, BLOB);

        assert_eq!(output.status.code(), Some(1));
        let answer = answer(&output);
        assert_eq!(answer["audit"], Value::Null);
        assert_eq!(
            problems(&answer),
            [format!(
                "the newest audit of {PATH}, {}, names blob fedcba987654, not the head's 0123456789ab: write its packet with team proof packet and audit it again",
                old.reference()
            )]
        );
    }

    #[test]
    fn an_audit_of_other_bytes_is_unbound_and_names_the_packet() {
        let fixture = fixture();
        let other = GOOD.replacen("Bytes read", "Words read", 1);
        let loose = record(&audit_packet(BLOB, &other), "claim", "2026-12-16T10:00:00Z");
        serve_records(&fixture, vec![loose.clone()], Vec::new());

        let output = check(&fixture, GOOD, BLOB);

        assert_eq!(output.status.code(), Some(1));
        let answer = answer(&output);
        assert_eq!(answer["audit"], Value::Null);
        assert_eq!(
            problems(&answer),
            [format!(
                "the audit {} of {PATH}@0123456789ab quotes as E1 other bytes than the proof at the head: write its packet with team proof packet and audit it again",
                loose.reference()
            )]
        );
    }

    #[test]
    fn a_refused_and_a_choose_consult_are_not_audits() {
        let fixture = fixture();
        let extra = vec![
            serde_json::json!({
                "task": "T895", "recorded": "2026-12-16T11:00:00Z", "mode": "audit",
                "outcome": "refused", "session": "0a1b2c3d", "summary": "the consultant used 2 tools"
            }),
            serde_json::json!({
                "reference": "ffffffffffff", "task": "T895", "recorded": "2026-12-16T12:00:00Z",
                "mode": "choose", "outcome": "recorded", "session": "0a1b2c3d", "summary": "q"
            }),
        ];
        let seen = serve_records(&fixture, Vec::new(), extra);

        let output = check(&fixture, GOOD, BLOB);

        assert_eq!(output.status.code(), Some(1));
        assert_eq!(answer(&output)["audit"], Value::Null);
        assert_eq!(seen.lock().expect("lock").len(), 1, "no consult is fetched");
    }

    #[test]
    fn a_broken_proof_lists_its_shape_problems_before_the_audit_ones() {
        let fixture = fixture();
        serve_records(&fixture, Vec::new(), Vec::new());
        let broken = GOOD.replacen("## Gap\n1.0, since the scan reads each byte once.\n", "", 1);

        let output = check(&fixture, &broken, BLOB);

        assert_eq!(output.status.code(), Some(1));
        let answer = answer(&output);
        let problems = problems(&answer);
        assert_eq!(problems.len(), 2, "{problems:?}");
        assert_eq!(problems[0], "no ## Gap section");
        assert!(problems[1].starts_with("no audit of"), "{problems:?}");
        assert_eq!(answer["covers"], serde_json::json!([]));
    }

    #[test]
    fn a_file_it_cannot_read_exits_1_and_a_missing_service_exits_75() {
        let fixture = fixture();
        let missing: PathBuf = fixture.user.join("none.md");
        let unread = team(
            &fixture,
            &[
                "proof",
                "check",
                "--task",
                "T895",
                "--path",
                PATH,
                "--blob",
                BLOB,
                "--file",
                &missing.display().to_string(),
            ],
        );
        assert_eq!(unread.status.code(), Some(1));
        assert_eq!(text(&unread.stdout), "");
        assert!(
            text(&unread.stderr).contains("cannot read"),
            "{}",
            text(&unread.stderr)
        );

        let down = check(&fixture, GOOD, BLOB);
        assert_eq!(down.status.code(), Some(75));
        assert_eq!(text(&down.stdout), "");
    }

    #[test]
    fn the_packet_is_the_fixed_head_and_an_audit_of_it_is_found() {
        let fixture = fixture();
        let file = proof_file(&fixture, GOOD);

        let output = team(
            &fixture,
            &[
                "proof", "packet", "--task", "T895", "--path", PATH, "--blob", BLOB, "--head",
                HEAD, "--file", &file,
            ],
        );

        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
        let head = text(&output.stdout);
        assert_eq!(head, packet_head(&task(), PATH, BLOB, HEAD, GOOD));
        assert!(head.starts_with("Mode: audit\nTask: T895\nClaim: The proof "));
        assert!(head.contains("\nEvidence:\nE1. \"---\nkind: proof\n"));
        assert!(head.ends_with(&format!("\" - {PATH} at {HEAD}\n")));

        let written = format!("{head}E2. \"scan . read 10 bytes\" - the run\nReasoning:\nNone.\n");
        serve_records(
            &fixture,
            vec![record(&written, "claim", "2026-12-16T10:00:00Z")],
            Vec::new(),
        );
        let checked = check(&fixture, GOOD, BLOB);
        assert_eq!(checked.status.code(), Some(0), "{}", text(&checked.stderr));
        assert_eq!(answer(&checked)["audit"]["outcome"], "holds");
    }

    #[test]
    fn the_packet_reads_no_service() {
        let fixture = fixture();
        let file = proof_file(&fixture, GOOD);

        let output = team(
            &fixture,
            &[
                "proof", "packet", "--task", "T895", "--path", PATH, "--blob", OTHER_BLOB,
                "--head", HEAD, "--file", &file,
            ],
        );

        assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
        assert!(text(&output.stdout).contains("@fedcba987654"));
    }
}

#[test]
fn queue_review_done_logs_a_queue_reviewed_line_naming_its_handoff_after_the_common_fields() {
    let fixture = fixture();
    let fake = Fake::serve(&fixture.runtime, &fixture.home, |call| {
        if call.path != "/v1/ledger/append" {
            return Reply::status(404);
        }
        Reply::json(
            200,
            r#"{"push":false,"inbox":false,"task":"team","kind":"queue-reviewed","warnings":[],"already":false}"#
                .to_owned(),
        )
    })
    .expect("the fake serves");
    let seen = fake.detach();

    let bare = team(&fixture, &["queue", "review", "--done"]);
    let named = team(&fixture, &["queue", "review", "--done", "--handoff", "H3"]);

    assert_eq!(bare.status.code(), Some(0), "{}", text(&bare.stderr));
    assert_eq!(named.status.code(), Some(0), "{}", text(&named.stderr));
    assert!(
        text(&named.stdout).ends_with(", hand-off H3\n"),
        "{}",
        text(&named.stdout)
    );
    let events: Vec<Value> = seen
        .except_hello()
        .iter()
        .map(|call| {
            let body: Value = serde_json::from_str(&call.body).expect("an append");
            assert_eq!(body["writer"], "team");
            body["event"].clone()
        })
        .collect();
    let keys = |event: &Value| -> Vec<String> {
        event
            .as_object()
            .map(|fields| fields.keys().cloned().collect())
            .unwrap_or_default()
    };
    assert_eq!(events.len(), 2, "{events:?}");
    assert_eq!(keys(&events[0]), ["ts", "task", "event"]);
    assert_eq!(keys(&events[1]), ["ts", "task", "event", "handoff"]);
    assert_eq!(events[1]["task"], "team");
    assert_eq!(events[1]["event"], "queue-reviewed");
    assert_eq!(events[1]["handoff"], "H3");
}

fn approves(fixture: &Fixture, words: &[&str], answer: &[u8]) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["word", "approves"])
        .args(words)
        .env_clear()
        .env("HOME", &fixture.user)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("team runs");
    let mut stdin = child.stdin.take().expect("stdin");
    let _closed_early = stdin.write_all(answer);
    drop(stdin);
    child.wait_with_output().expect("team ends")
}

#[test]
fn word_approves_exits_0_on_an_approval_and_1_saying_why_on_any_other_answer() {
    let fixture = fixture();
    let cases: &[(&[&str], &str, &str)] = &[
        (&["T7"], "approved", ""),
        (&["T7"], "T7 yes\n", ""),
        (&["T7", "--item", "5"], "3 no\n5 do it", ""),
        (
            &["T7"],
            "approved, but wait until Monday",
            "it is neither a yes nor a plain approval",
        ),
        (
            &["T8"],
            "T7 yes",
            "it is neither a yes nor a plain approval",
        ),
        (&["T7", "--item", "5"], "3 yes", "it has no part numbered 5"),
        (
            &["T7", "--item", "5"],
            "5 no",
            "its part 5 is neither a yes nor a plain approval",
        ),
        (
            &["T7", "--item", "5"],
            "Not now, 5 ok",
            "it holds text outside its numbered parts, so part 5 needs \"5 yes\"",
        ),
    ];

    for (words, answer, why) in cases {
        let output = approves(&fixture, words, answer.as_bytes());

        let (code, said) = if why.is_empty() {
            (0, String::new())
        } else {
            (1, format!("team word approves: {why}\n"))
        };
        assert_eq!(
            (output.status.code(), text(&output.stderr)),
            (Some(code), said),
            "{words:?} {answer:?}"
        );
        assert_eq!(text(&output.stdout), "", "{words:?} {answer:?}");
    }
}

#[test]
fn word_approves_reads_at_most_64_kib_of_utf_8() {
    let fixture = fixture();
    let mut full = "yes\n".to_owned();
    full.push_str(&" ".repeat(64 * 1024 - full.len()));
    let over = format!("{full} ");
    let cases: &[(&[u8], i32, &str)] = &[
        (full.as_bytes(), 0, ""),
        (
            over.as_bytes(),
            1,
            "team word approves: the answer is over 64 KiB\n",
        ),
        (
            b"yes\n\xff",
            1,
            "team word approves: the answer is not UTF-8\n",
        ),
    ];

    for (answer, code, said) in cases {
        let output = approves(&fixture, &["T7"], answer);

        assert_eq!(
            (output.status.code(), text(&output.stderr)),
            (Some(*code), (*said).to_owned()),
            "{} bytes",
            answer.len()
        );
    }
}

#[test]
fn word_approves_exits_2_on_a_malformed_line() {
    let fixture = fixture();

    for words in [
        &[][..],
        &["7"],
        &["T7", "--item", "0"],
        &["T7", "--item"],
        &["T7", "yes"],
    ] {
        let output = approves(&fixture, words, b"yes");

        assert_eq!(output.status.code(), Some(2), "{words:?}");
    }
}
