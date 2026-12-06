#![cfg(test)]
#![cfg(target_os = "linux")]

use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use team_api::wire::{
    API_VERSION, EffectsStatus, ErrorEnvelope, Hello, LedgerStatus, ReplayStatus, ScheduleStatus,
    Status, exit_code, http_status, socket_path,
};
use team_model::error::{Class, Error, Reason};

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

fn hello_for(home: &Path) -> Hello {
    Hello {
        api: API_VERSION,
        team_home: home.to_path_buf(),
        machine: "test-pc".to_owned(),
        pid: 7,
        started_at: "2026-12-02T10:00:00Z".to_owned(),
        version: "0.1.0".to_owned(),
    }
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

fn serve(fixture: &Fixture, on_status: (u16, String)) -> PathBuf {
    let socket = socket_path(&fixture.runtime, &fixture.home).expect("socket");
    let hello = json(&hello_for(&fixture.home.canonicalize().expect("canonical")));
    let listener = UnixListener::bind(&socket).expect("bind");
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { return };
            let mut reader = BufReader::new(stream.try_clone().expect("clone"));
            let mut request = String::new();
            reader.read_line(&mut request).expect("request line");
            let mut header = String::new();
            while reader.read_line(&mut header).expect("header") > 2 {
                header.clear();
            }
            let (code, body) = match request.split(' ').nth(1) {
                Some("/v1/hello") => (200, hello.clone()),
                Some("/v1/status") => on_status.clone(),
                _ => (404, String::new()),
            };
            let _ = write!(
                stream,
                "HTTP/1.1 {code} X\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                body.len()
            );
        }
    });
    socket
}

#[test]
fn status_prints_the_services_status_as_lines() {
    let fixture = fixture();
    let socket = serve(&fixture, (200, json(&status())));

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
    serve(&fixture, (200, json(&status())));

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
        let error = Error::new(class, Reason::LedgerTorn(9));
        serve(
            &fixture,
            (http_status(class), json(&ErrorEnvelope::from(&error))),
        );

        let output = team(&fixture, &["status"]);

        assert_eq!(output.status.code(), Some(i32::from(code)), "{class:?}");
        assert_eq!(exit_code(&error), code);
        assert_eq!(text(&output.stdout), "");
        assert_eq!(text(&output.stderr), format!("{error}\n"), "{class:?}");
    }
}

#[test]
fn a_command_not_built_yet_exits_70_naming_itself() {
    let fixture = fixture();
    for (words, command) in [
        (&["sessions"][..], "team sessions"),
        (
            &["report", "show", "T1", "r1", "--json"],
            "team report show",
        ),
        (
            &["mcp", "--task", "T1", "--session", "s", "--outbox", "/o"],
            "team mcp",
        ),
    ] {
        let output = team(&fixture, words);

        assert_eq!(output.status.code(), Some(70), "{words:?}");
        assert_eq!(
            text(&output.stderr),
            format!("{command} is not built yet\n")
        );
    }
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
