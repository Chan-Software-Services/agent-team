#![cfg(test)]

mod home;

use std::path::PathBuf;
use std::time::Duration;

use home::{Home, place_of_root, until};
use serde_json::json;
use team_api::wire::AppendRequest;
use team_platform::{Platform, ProcessSpec, Stdio};
use teamd::background::Background;

const SEEN_WITHIN: Duration = Duration::from_secs(20);
const STALE: &str = "a view nobody kept\n";

fn ran(id: &str) -> AppendRequest {
    AppendRequest {
        writer: "team-run-approved".to_owned(),
        event: json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "ran", "id": id, "exit": 0}),
        wait_seconds: Some(5),
        key: None,
    }
}

#[test]
fn a_second_serve_on_one_root_sees_the_first_ones_ledger() {
    let home = Home::new();
    let first = home.serve(&[]);
    first
        .client()
        .append(&ran("a1"))
        .expect("the request is accepted");
    first.stop();

    let second = home.serve(&[]);

    assert_eq!(second.shared.snapshot.borrow().lines, 1);
    assert_eq!(home.events("ran").len(), 1);
}

#[test]
fn a_line_appended_outside_the_engine_is_one_the_engine_reads() {
    let home = Home::new();
    home.append_outside(&ran("a1").event.to_string());

    let engine = home.serve(&[]);

    let read = engine.shared.snapshot.borrow().replay.clone();
    assert_eq!((read.total, read.unreadable, read.breaks), (1, 0, 0));
    engine.stop();
}

#[test]
fn an_engine_started_with_no_job_named_has_run_none() {
    let home = Home::new();
    let preferences = home.records().join("preferences.md");
    let queue = home.records().join("tasks/queue.md");
    std::fs::create_dir_all(home.records().join("tasks")).expect("the tasks directory");
    std::fs::write(&queue, STALE).expect("a queue view nobody kept");

    let none = home.serve(&[]);
    none.client().status().expect("the engine answers");
    none.stop();

    assert!(!preferences.exists(), "{}", preferences.display());
    assert_eq!(
        std::fs::read_to_string(&queue).expect("the queue view"),
        STALE
    );

    let asked = home.serve(&[Background::PreferencesRecord, Background::Queue]);
    until(SEEN_WITHIN, || {
        preferences.exists() && std::fs::read_to_string(&queue).is_ok_and(|text| text != STALE)
    });
    asked.stop();
}

fn watching_a_site() -> (Home, PathBuf) {
    let home = Home::new();
    home.registry(&[(
        "proj",
        "uptime = [{ name = \"site\", url = \"https://site.example/health\", expect = \"200\" }]",
    )]);
    let fetched = home.root().join("curl-calls");
    home.stub(
        "curl",
        &format!(
            "#!/bin/sh\necho \"$*\" >>'{}'\nprintf 200\n",
            fetched.display()
        ),
    );
    (home, fetched)
}

#[test]
fn a_beat_runs_a_named_beat_job_and_no_other() {
    let (quiet, unfetched) = watching_a_site();
    let (watching, fetched) = watching_a_site();
    let other = quiet.serve(&[Background::Findings]);
    let named = watching.serve(&[Background::Uptime]);

    other.beat();
    other.client().status().expect("the engine answers");
    named.beat();
    until(SEEN_WITHIN, || fetched.exists() || unfetched.exists());

    assert!(!unfetched.exists(), "the uptime job ran unnamed");
    other.stop();
    named.stop();
}

#[test]
fn an_engine_whose_clock_stands_elsewhere_takes_a_request_that_needs_the_lease() {
    let home = Home::new();
    home.clock_at("2026-03-01T12:00:00Z");
    let engine = home.serve(&[]);

    assert_eq!(
        engine.client().day_list().expect("the day").day,
        "2026-03-01"
    );
    engine
        .client()
        .append(&ran("a1"))
        .expect("the request is accepted");

    home.move_clock("2026-03-02T12:00:00Z");

    assert_eq!(
        engine.client().day_list().expect("the day").day,
        "2026-03-02"
    );
    engine
        .client()
        .append(&ran("a2"))
        .expect("the request is accepted a day on");
}

#[test]
#[should_panic(expected = "clock_at")]
fn a_clock_that_was_never_set_cannot_be_moved() {
    Home::new().move_clock("2026-03-02T12:00:00Z");
}

#[test]
#[should_panic(expected = "the machine's clock")]
fn the_real_program_is_refused_on_a_home_whose_clock_was_set() {
    let home = Home::new();
    home.clock_at("2026-03-01T12:00:00Z");
    let _program = home.program();
}

#[test]
fn an_unstubbed_gh_exits_97_with_its_message() {
    let home = Home::new();
    let mut call = ProcessSpec::new("gh");
    call.stdout = Stdio::Capture;
    call.stderr = Stdio::Capture;

    let child = home.platform().spawn(&call).expect("gh starts");
    let ran = home.platform().finish(child, None).expect("gh ends");

    assert_eq!(ran.status.and_then(|status| status.code()), Some(97));
    assert_eq!(ran.stderr, "no stub for gh\n");
}

#[test]
fn the_homes_caller_has_no_process_above_it() {
    let home = Home::new();
    let caller = std::process::id();

    let line = home.platform().ancestry(caller).expect("the caller's line");

    assert_eq!(line, [caller]);
}

#[test]
fn a_temporary_directory_too_long_for_the_socket_sends_the_root_to_tmp() {
    let below_the_temporary_directory = if cfg!(target_os = "macos") {
        "/teamd-aaaaaa/home/.local/state/agent-team/run/teamd-0123456789ab.sock"
    } else {
        "/teamd-aaaaaa/run/agent-team/teamd-0123456789ab.sock"
    };
    let room = 103 - below_the_temporary_directory.len();
    let at_the_limit = PathBuf::from(format!("/{}", "a".repeat(room - 1)));
    let one_byte_over = PathBuf::from(format!("/{}", "a".repeat(room)));

    assert_eq!(place_of_root(&at_the_limit), at_the_limit);
    assert_eq!(place_of_root(&one_byte_over), PathBuf::from("/tmp"));
}

#[test]
fn a_dropped_program_is_asked_to_end_before_it_is_killed() {
    let home = Home::new();
    let program = home.program();

    drop(program.serve());

    let log = program.log();
    assert!(log.contains("teamd begins no effect"), "{log}");
}
