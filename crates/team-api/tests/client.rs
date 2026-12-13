#![cfg(test)]

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use team_api::client::{Client, ClientError, Events, Next, UPTAKE_WAIT};
use team_api::fake::{Call, Fake, Reply, hello_of};
use team_api::wire::{
    Activity, AppendAnswer, AppendRequest, EffectsStatus, ErrorEnvelope, LedgerStatus,
    NamedSession, ReplayStatus, ReportShowAnswer, ScheduleStatus, SessionsAnswer, Status,
    StreamFrame, UnreadJob, UptakeAnswer, UptakeQuery, UptakeStopRule, UptakeTool, socket_path,
};
use team_model::error::{Class, Error, FileAction, IdReason, LedgerReason, PlatformReason};
use team_model::ids::TaskId;
use team_model::report::Report;

struct Fixture {
    _root: tempfile::TempDir,
    runtime: PathBuf,
    home: PathBuf,
    fake: Option<Fake>,
}

impl Fixture {
    fn seen(&self) -> Vec<Call> {
        self.fake.as_ref().expect("a served fixture").seen().all()
    }
}

fn fixture() -> Fixture {
    let root = tempfile::tempdir().expect("tempdir");
    let runtime = root.path().join("run");
    let home = root.path().join("records");
    std::fs::create_dir(&runtime).expect("runtime");
    std::fs::create_dir(&home).expect("home");
    Fixture {
        runtime,
        home,
        _root: root,
        fake: None,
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
            breaks: 0,
            unreadable: 0,
        },
        effects: EffectsStatus { standing: 0 },
        schedule: ScheduleStatus {
            last_run: None,
            last_exit: None,
        },
        started_at: "2026-12-02T10:00:00Z".to_owned(),
        unextended: None,
    }
}

fn sessions() -> SessionsAnswer {
    let named = |name: &str| NamedSession {
        name: name.to_owned(),
        session: None,
        activity: Activity::Gone,
        quiet: None,
        running: None,
    };
    SessionsAnswer {
        sessions: Vec::new(),
        coordinator: named("coordinator"),
        assistant: named("assistant"),
    }
}

const REPORT_ID: &str = "20261202T213300Z-0a1b2c";

fn report_shown() -> ReportShowAnswer {
    ReportShowAnswer {
        id: REPORT_ID.to_owned(),
        task: "T1".to_owned(),
        kind: "failed".to_owned(),
        session: "aaaa1111".to_owned(),
        name: Some("T1-builder-01".to_owned()),
        at: "2026-12-02T21:33:01Z".to_owned(),
        events: vec![serde_json::json!({"task": "T1", "event": "failed"})],
        pending: Vec::new(),
        target: None,
        next: format!("team-next T1 --report {REPORT_ID}"),
    }
}

fn uptake_answer() -> UptakeAnswer {
    UptakeAnswer {
        groups: Vec::new(),
        stop_rule: UptakeStopRule {
            read: 0,
            using: 0,
            share: None,
            under_a_third: false,
        },
    }
}

fn json(value: &impl serde::Serialize) -> String {
    serde_json::to_string(value).expect("serializes")
}

fn envelope(error: &Error) -> String {
    json(&ErrorEnvelope::from(error))
}

fn serve(fixture: &mut Fixture, script: impl Fn(&Call) -> Reply + Send + Sync + 'static) {
    fixture.fake =
        Some(Fake::serve(&fixture.runtime, &fixture.home, script).expect("the fake serves"));
}

fn healthy(call: &Call) -> Reply {
    match (call.method.as_str(), call.path.as_str()) {
        ("GET", "/v1/status") => Reply::json(200, json(&status())),
        ("GET", "/v1/sessions") => Reply::json(200, json(&sessions())),
        ("GET", "/v1/reports/T1/20261202T213300Z-0a1b2c") => {
            Reply::json(200, json(&report_shown()))
        }
        ("POST", "/v1/uptake") => Reply::json(200, json(&uptake_answer())),
        ("POST", "/v1/ledger/append") => {
            let request: AppendRequest = serde_json::from_str(&call.body).expect("request");
            Reply::json(
                200,
                json(&AppendAnswer {
                    push: true,
                    inbox: false,
                    task: "T1".to_owned(),
                    kind: request.event["kind"].as_str().unwrap_or("").to_owned(),
                    warnings: Vec::new(),
                    already: request.key.is_some(),
                }),
            )
        }
        _ => Reply::status(404),
    }
}

#[test]
fn connect_reads_hello_and_status_and_sessions_read_the_services_answers() {
    let mut fixture = fixture();
    serve(&mut fixture, healthy);

    let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");

    assert_eq!(
        client.hello(),
        &hello_of(&fixture.home.canonicalize().expect("canonical"))
    );
    assert_eq!(client.status(), Ok(status()));
    assert_eq!(client.sessions(), Ok(sessions()));
    assert_eq!(
        client.report_show(&TaskId::new("T1").expect("task"), REPORT_ID),
        Ok(report_shown())
    );
    let seen: Vec<(String, String)> = fixture
        .seen()
        .into_iter()
        .map(|call| (call.method, call.path))
        .collect();
    assert_eq!(
        seen,
        [
            ("GET", "/v1/hello"),
            ("GET", "/v1/status"),
            ("GET", "/v1/sessions"),
            ("GET", "/v1/reports/T1/20261202T213300Z-0a1b2c")
        ]
        .map(|(method, path)| (method.to_owned(), path.to_owned()))
    );
}

#[test]
fn uptake_posts_the_query_and_waits_up_to_ten_minutes_for_the_answer() {
    let mut fixture = fixture();
    serve(&mut fixture, healthy);
    let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");
    let query = UptakeQuery {
        tool: UptakeTool::Codegraph,
        project: Some("conventioner".to_owned()),
        since: Some("2026-11-14T00:18:18Z".to_owned()),
        until: None,
        split: None,
    };

    assert_eq!(client.uptake(&query), Ok(uptake_answer()));

    let posted = fixture.seen()[1].clone();
    assert_eq!(
        (posted.method.as_str(), posted.path.as_str()),
        ("POST", "/v1/uptake")
    );
    assert_eq!(
        serde_json::from_str::<UptakeQuery>(&posted.body).expect("posted"),
        query
    );
    assert_eq!(UPTAKE_WAIT.as_secs(), 10 * 60);
}

#[test]
fn a_doors_client_shows_that_it_holds_a_token_and_never_the_token() {
    let mut fixture = fixture();
    serve(&mut fixture, healthy);
    let token = "ab".repeat(32);
    let door = Client::connect_as_door(&fixture.runtime, &fixture.home, &token).expect("connects");
    let shown = format!("{door:?}");
    assert!(!shown.contains(&token), "the token shows in {shown}");
    assert!(shown.contains("token: Some(..)"), "{shown}");
    let plain = Client::connect(&fixture.runtime, &fixture.home).expect("connects");
    assert!(format!("{plain:?}").contains("token: None"));
}

#[test]
fn append_posts_the_request_and_reads_the_answer() {
    let mut fixture = fixture();
    serve(&mut fixture, healthy);
    let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");
    let request = AppendRequest {
        writer: "team-log".to_owned(),
        event: serde_json::json!({"kind": "note"}),
        wait_seconds: Some(5),
        key: Some("k1".to_owned()),
    };

    let answer = client.append(&request).expect("appends");

    assert_eq!(answer.kind, "note");
    assert!(answer.already);
    let posted = fixture.seen()[1].clone();
    assert_eq!(posted.method, "POST");
    assert_eq!(posted.path, "/v1/ledger/append");
    assert_eq!(
        serde_json::from_str::<AppendRequest>(&posted.body).expect("posted"),
        request
    );
}

fn stream_of(fixture: &mut Fixture, chunks: Vec<Vec<u8>>) -> (Client, Events) {
    serve(fixture, move |call| {
        if call.path.starts_with("/v1/events") {
            Reply::chunked(chunks.clone())
        } else {
            Reply::status(404)
        }
    });
    let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");
    let events = client.events(None).expect("the stream opens");
    (client, events)
}

const FRAME_WAIT: Duration = Duration::from_secs(20);

#[test]
fn a_frame_cut_inside_its_characters_and_its_blank_line_is_read_whole() {
    let frame = StreamFrame::Ledger {
        id: 4,
        data: serde_json::json!({"text": "café 🎉 done"}),
    };
    let sent = frame.to_sse().expect("the frame is written").into_bytes();
    let inside = |character: &str, bytes: usize| {
        let character = character.as_bytes();
        sent.windows(character.len())
            .position(|window| window == character)
            .expect("the character")
            + bytes
    };
    let cuts = [inside("é", 1), inside("🎉", 2), sent.len() - 1];
    let mut chunks = Vec::new();
    let mut from = 0;
    for cut in cuts {
        chunks.push(sent[from..cut].to_vec());
        from = cut;
    }
    chunks.push(sent[from..].to_vec());
    let mut fixture = fixture();
    let (client, mut events) = stream_of(&mut fixture, chunks);

    assert_eq!(client.next_frame(&mut events, FRAME_WAIT), Ok(Some(frame)));
    assert_eq!(client.next_frame(&mut events, FRAME_WAIT), Ok(None));
}

#[test]
fn a_whole_frame_that_is_not_utf_8_is_unreadable_and_the_next_is_read() {
    let after = StreamFrame::Ledger {
        id: 5,
        data: serde_json::json!({"text": "whole"}),
    };
    let mut fixture = fixture();
    let (client, mut events) = stream_of(
        &mut fixture,
        vec![
            b"event: ledger\nid: 4\ndata: {\"text\":\"caf\xc3\"}\n\n".to_vec(),
            after.to_sse().expect("the frame is written").into_bytes(),
        ],
    );

    let error = client
        .next_frame(&mut events, FRAME_WAIT)
        .expect_err("unreadable");

    assert_eq!(error.class(), Class::Bug);
    assert_eq!(error.reason_id(), "teamd_answer_unreadable");
    assert!(error.to_string().contains("not UTF-8"), "{error}");
    assert!(!error.to_string().contains('\u{fffd}'), "{error}");
    assert_eq!(client.next_frame(&mut events, FRAME_WAIT), Ok(Some(after)));
}

#[test]
fn a_job_whose_id_reads_and_whose_fields_do_not_is_an_unread_job_and_the_stream_goes_on() {
    let after = StreamFrame::Ledger {
        id: 5,
        data: serde_json::json!({"text": "after"}),
    };
    let mut fixture = fixture();
    let (client, mut events) = stream_of(
        &mut fixture,
        vec![
            b"event: job\ndata: {\"id\":\"job-1\",\"kind\":\"wave\",\"deadline\":\"2026-12-07T10:00:30.000Z\"}\n\n".to_vec(),
            after.to_sse().expect("the frame is written").into_bytes(),
        ],
    );

    assert_eq!(
        client.next_within(&mut events, FRAME_WAIT),
        Ok(Next::UnreadJob(UnreadJob {
            id: "job-1".to_owned(),
            reason: r#"door job job-1's kind "wave" is not one this door knows"#.to_owned(),
        }))
    );
    assert_eq!(
        client.next_within(&mut events, FRAME_WAIT),
        Ok(Next::Frame(after))
    );
}

#[test]
fn every_error_envelope_comes_back_as_its_error() {
    for class in [
        Class::Refused,
        Class::Conflict,
        Class::Unavailable,
        Class::Bug,
    ] {
        let mut fixture = fixture();
        serve(&mut fixture, move |call| answer_status_with(call, class));
        let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");

        let error = client.status().expect_err("refused");

        let sent = sent_error(class);
        assert!(
            matches!(&error, ClientError::Answered { class: answered, reason, message }
                if *answered == class && *reason == sent.reason.id() && *message == sent.to_string()),
            "{error:?}"
        );
        assert_eq!(error.class(), class);
        assert_eq!(error.reason_id(), sent.reason.id());
        assert_eq!(error.to_string(), sent.to_string());
        assert_eq!(error.exit_code(), class.exit_code());
    }
}

#[test]
fn an_answered_id_this_client_does_not_know_keeps_its_class_message_and_exit_code() {
    let mut fixture = fixture();
    serve(&mut fixture, |call| {
        if call.path == "/v1/status" {
            Reply::json(
                team_api::wire::http_status(Class::Conflict),
                r#"{"error":{"class":"conflict","reason":"a_reason_a_newer_teamd_made","message":"its own words"}}"#,
            )
        } else {
            healthy(call)
        }
    });
    let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");

    let error = client.status().expect_err("answered");

    assert!(
        matches!(&error, ClientError::Answered { class: Class::Conflict, reason, message }
            if reason == "a_reason_a_newer_teamd_made" && message == "its own words"),
        "{error:?}"
    );
    assert_eq!(error.to_string(), "its own words");
    assert_eq!(error.exit_code(), Class::Conflict.exit_code());
}

fn sent_error(class: Class) -> Error {
    match class {
        Class::Refused => Error::from(IdReason::InvalidTaskId("t".to_owned())),
        Class::Conflict => Error::from(LedgerReason::LedgerLockHeld(None)),
        Class::Unavailable => Error::from(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: PathBuf::from("/h/records/ledger.jsonl"),
            cause: "gone".to_owned(),
        }),
        Class::Bug => Error::from(LedgerReason::LedgerTorn(9)),
    }
}

fn answer_status_with(call: &Call, class: Class) -> Reply {
    if call.path == "/v1/status" {
        Reply::json(
            team_api::wire::http_status(class),
            envelope(&sent_error(class)),
        )
    } else {
        healthy(call)
    }
}

#[test]
fn a_service_of_another_home_is_unavailable_naming_both() {
    let fixture = fixture();
    let _elsewhere = Fake::serve_as(
        &fixture.runtime,
        &fixture.home,
        &hello_of(Path::new("/elsewhere/records")),
        healthy,
    )
    .expect("the fake serves");
    let socket = socket_path(&fixture.runtime, &fixture.home).expect("socket");

    let error = Client::connect(&fixture.runtime, &fixture.home).expect_err("refused");

    assert_eq!(error.class(), Class::Unavailable);
    assert_eq!(
        error.to_string(),
        format!(
            "the teamd at {} serves /elsewhere/records, not {}",
            socket.display(),
            fixture.home.canonicalize().expect("canonical").display()
        )
    );
}

#[test]
fn a_missing_service_is_unavailable_with_the_specs_words() {
    let fixture = fixture();

    let error = Client::connect(&fixture.runtime, &fixture.home).expect_err("refused");

    assert_eq!(error.class(), Class::Unavailable);
    assert_eq!(error.reason_id(), "teamd_not_running");
    assert_eq!(
        error.to_string(),
        format!(
            "teamd is not running for {}: teamd service start, or team-timers enable to install it",
            fixture.home.display()
        )
    );
}

#[test]
fn a_socket_nobody_listens_on_is_not_running() {
    let fixture = fixture();
    let socket = socket_path(&fixture.runtime, &fixture.home).expect("socket");
    drop(std::os::unix::net::UnixListener::bind(&socket).expect("bind"));
    assert!(socket.exists());

    let error = Client::connect(&fixture.runtime, &fixture.home).expect_err("refused");

    assert_eq!(error.class(), Class::Unavailable);
    assert_eq!(error.reason_id(), "teamd_not_running");
}

#[test]
fn an_answer_that_is_not_the_api_is_a_bug_naming_the_socket() {
    let mut fixture = fixture();
    serve(&mut fixture, |call| {
        if call.path == "/v1/status" {
            Reply::json(200, "{\"serving\": \"yes\"}")
        } else {
            healthy(call)
        }
    });
    let socket = socket_path(&fixture.runtime, &fixture.home).expect("socket");
    let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");

    let error = client.status().expect_err("unreadable");

    assert_eq!(error.class(), Class::Bug);
    assert_eq!(error.reason_id(), "teamd_answer_unreadable");
    assert!(
        error.to_string().starts_with(&format!(
            "the teamd at {} answered what this client cannot read: ",
            socket.display()
        )),
        "{error}"
    );
}

#[test]
fn an_error_status_without_an_envelope_is_a_bug_naming_the_status() {
    let mut fixture = fixture();
    serve(&mut fixture, |call| {
        if call.path == "/v1/status" {
            Reply::status(404)
        } else {
            healthy(call)
        }
    });
    let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");

    let error = client.status().expect_err("unreadable");

    assert_eq!(error.class(), Class::Bug);
    assert!(error.to_string().contains("HTTP 404"), "{error}");
}

#[test]
fn a_home_that_does_not_exist_is_unavailable_before_any_connection() {
    let fixture = fixture();
    let missing = fixture.home.join("missing");

    let error = Client::connect(&fixture.runtime, &missing).expect_err("refused");

    assert_eq!(error.class(), Class::Unavailable);
    assert_eq!(error.reason_id(), "path_unavailable");
}

#[test]
fn a_report_waits_for_its_answer_only_as_long_as_it_is_given() {
    let mut fixture = fixture();
    serve(&mut fixture, |call| {
        if (call.method.as_str(), call.path.as_str()) == ("POST", "/v1/reports") {
            Reply::hold()
        } else {
            healthy(call)
        }
    });
    let client = Client::connect(&fixture.runtime, &fixture.home).expect("connects");
    let report: Report = serde_json::from_value(serde_json::json!({
        "id": REPORT_ID, "task": "T1", "session": "T1-builder-01",
        "kind": "paused", "fields": {"why": "the base moved"}, "at": "2026-12-02T21:33:00Z",
    }))
    .expect("a report");
    let began = Instant::now();

    let error = client
        .report(&report, Duration::from_millis(1_500))
        .expect_err("no answer");

    let took = began.elapsed();
    assert!(
        took >= Duration::from_millis(1_500) && took < Duration::from_secs(3),
        "{took:?}"
    );
    assert_eq!(error.class(), Class::Unavailable);
    assert!(
        error
            .to_string()
            .ends_with(": no answer within 1.500 seconds"),
        "{error}"
    );
}
