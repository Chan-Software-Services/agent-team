#![cfg(test)]
#![cfg(unix)]

use std::cell::{Cell, RefCell};
use std::ffi::OsString;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::wire::{API_VERSION, ErrorEnvelope, Hello, http_status, socket_path};
use team_cli::mcp::{Clock, Server, Sleeper, SystemClock, ThreadSleeper};
use team_model::error::{Error, LedgerReason, ReportReason};
use team_model::ids::TaskId;
use team_model::report::{Outcome, Verdict};
use team_platform::fake::FakePlatform;
use team_platform::paths::Environment;

type Posts = Arc<Mutex<Vec<Value>>>;
type Answer = fn(usize, &Value) -> (u16, String);

const HOLD: u16 = 0;

struct Fixture {
    root: tempfile::TempDir,
    platform: FakePlatform,
    posts: Posts,
}

fn fixture(answer: Answer) -> Fixture {
    let root = tempfile::tempdir().expect("tempdir");
    let home = root.path().join("records");
    let runtime = root.path().join("run");
    std::fs::create_dir_all(&home).expect("home");
    std::fs::create_dir_all(runtime.join("agent-team")).expect("runtime");
    let environment = Environment {
        team_home: Some(OsString::from(&home)),
        runtime: Some(runtime),
        ..Environment::inside(root.path())
    };
    let platform = FakePlatform::with_environment(root.path(), environment).expect("platform");
    let posts = serve(&platform, &home, answer);
    Fixture {
        root,
        platform,
        posts,
    }
}

fn serve(platform: &FakePlatform, home: &Path, answer: Answer) -> Posts {
    let runtime = team_platform::Platform::runtime_dir(platform);
    let socket = socket_path(&runtime, home).expect("socket");
    let hello = serde_json::to_string(&Hello {
        api: API_VERSION,
        team_home: home.canonicalize().expect("canonical"),
        machine: "test-pc".to_owned(),
        pid: 7,
        started_at: "2026-12-05T10:00:00Z".to_owned(),
        version: "0.1.0".to_owned(),
    })
    .expect("hello");
    let listener = UnixListener::bind(&socket).expect("bind");
    let posts: Posts = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&posts);
    std::thread::spawn(move || {
        let mut held = Vec::new();
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { return };
            let mut reader = BufReader::new(stream.try_clone().expect("clone"));
            let mut request = String::new();
            reader.read_line(&mut request).expect("request line");
            let mut length = 0;
            let mut header = String::new();
            while reader.read_line(&mut header).expect("header") > 2 {
                if let Some(value) = header.to_ascii_lowercase().strip_prefix("content-length:") {
                    length = value.trim().parse().expect("a length");
                }
                header.clear();
            }
            let mut body = vec![0; length];
            reader.read_exact(&mut body).expect("body");
            let (code, text) = match request.split(' ').take(2).collect::<Vec<_>>()[..] {
                [_, "/v1/hello"] => (200, hello.clone()),
                ["POST", "/v1/reports"] => {
                    let report: Value = serde_json::from_slice(&body).expect("a report");
                    let mut posts = seen.lock().expect("posts");
                    let answered = answer(posts.len(), &report);
                    posts.push(report);
                    answered
                }
                _ => (404, String::new()),
            };
            if code == HOLD {
                held.push(stream);
                continue;
            }
            let _ = write!(
                stream,
                "HTTP/1.1 {code} X\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{text}",
                text.len()
            );
        }
    });
    posts
}

struct Time {
    start: Instant,
    passed: Cell<Duration>,
    waits: RefCell<Vec<u64>>,
}

impl Time {
    fn new() -> Self {
        Self {
            start: Instant::now(),
            passed: Cell::new(Duration::ZERO),
            waits: RefCell::new(Vec::new()),
        }
    }

    fn waits(&self) -> Vec<u64> {
        self.waits.take()
    }
}

impl Clock for Time {
    fn now(&self) -> Instant {
        self.start + self.passed.get()
    }
}

impl Sleeper for Time {
    fn sleep(&self, wait: Duration) {
        self.waits.borrow_mut().push(wait.as_secs());
        self.passed.set(self.passed.get() + wait);
    }
}

fn server<'a>(fixture: &'a Fixture, time: &'a Time, resend_for: u64) -> Server<'a> {
    Server {
        platform: &fixture.platform,
        task: Some(TaskId::new("T1").expect("task")),
        session: "T1-builder-01".to_owned(),
        session_id: None,
        resend_for: Duration::from_secs(resend_for),
        clock: time,
        sleeper: time,
        unanswered: Vec::new(),
    }
}

fn call(server: &mut Server<'_>, kind: &str, fields: Value) -> (String, bool) {
    let request = json!({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
        "params": {"name": "report", "arguments": {"kind": kind, "fields": fields}}});
    let mut output = Vec::new();
    server
        .serve(&mut format!("{request}\n").as_bytes(), &mut output)
        .expect("serves");
    let answer: Value = serde_json::from_slice(&output).expect("one JSON answer");
    (
        answer["result"]["content"][0]["text"]
            .as_str()
            .expect("text")
            .to_owned(),
        answer["result"]["isError"].as_bool().expect("isError"),
    )
}

fn posts(fixture: &Fixture) -> Vec<Value> {
    fixture.posts.lock().expect("posts").clone()
}

fn envelope(error: &Error) -> (u16, String) {
    (
        http_status(error.class),
        serde_json::to_string(&ErrorEnvelope::from(error)).expect("envelope"),
    )
}

fn unavailable() -> Error {
    Error::from(LedgerReason::LedgerLockHeld(Some(Duration::from_secs(10))))
}

fn recorded(report: &Value) -> (u16, String) {
    let id = report["id"].as_str().expect("id").to_owned();
    let verdict = Verdict {
        next: format!("team-next T1 --report {id}"),
        events: vec![json!({"kind": report["kind"], "report_id": id})],
        id,
        outcome: Outcome::Recorded,
        pending: Vec::new(),
        problems: Vec::new(),
    };
    (200, serde_json::to_string(&verdict).expect("verdict"))
}

fn identity(post: &Value) -> (Value, Value) {
    (post["id"].clone(), post["at"].clone())
}

#[test]
fn a_report_answered_on_its_third_attempt_is_sent_three_times_under_one_id() {
    let fixture = fixture(|count, report| match count {
        0 => envelope(&unavailable()),
        1 => envelope(&Error::from(LedgerReason::LedgerTorn(9))),
        _ => recorded(report),
    });
    let time = Time::new();
    let mut server = server(&fixture, &time, 300);

    let (said, error) = call(&mut server, "paused", json!({"why": "the base moved"}));

    let posts = posts(&fixture);
    assert_eq!(posts.len(), 3, "{posts:?}");
    assert!(
        posts
            .iter()
            .all(|post| identity(post) == identity(&posts[0])),
        "{posts:?}"
    );
    assert_eq!(time.waits(), [1, 2]);
    assert_eq!(
        (said, error),
        (
            format!(
                "recorded: {{\"kind\":\"paused\",\"report_id\":{}}}",
                posts[0]["id"]
            ),
            false
        )
    );
    assert!(server.unanswered.is_empty());
}

#[test]
fn a_refused_answer_is_not_sent_again() {
    let fixture =
        fixture(|_, _| envelope(&Error::from(ReportReason::ReportFromNoLaunch(Some(42)))));
    let time = Time::new();
    let mut server = server(&fixture, &time, 300);

    let (said, error) = call(&mut server, "paused", json!({"why": "the base moved"}));

    assert_eq!(posts(&fixture).len(), 1);
    assert_eq!(time.waits(), Vec::<u64>::new());
    let refusal = Error::from(ReportReason::ReportFromNoLaunch(Some(42)));
    assert_eq!((said, error), (format!("refused: {refusal}"), true));
    assert!(server.unanswered.is_empty());
}

fn from_a_newer_teamd(class: &str) -> (u16, String) {
    let class_of = match class {
        "refused" => 403,
        "conflict" => 409,
        "unavailable" => 503,
        _ => 500,
    };
    (
        class_of,
        json!({"error": {"class": class, "reason": "a_reason_a_newer_teamd_made", "message": "its words"}})
            .to_string(),
    )
}

#[test]
fn an_answered_id_this_client_does_not_know_is_sent_again_or_not_by_its_class() {
    let refused = fixture(|_, _| from_a_newer_teamd("refused"));
    let time = Time::new();
    let mut stops = server(&refused, &time, 300);
    let (said, error) = call(&mut stops, "paused", json!({"why": "the base moved"}));
    assert_eq!(posts(&refused).len(), 1);
    assert_eq!((said, error), ("refused: its words".to_owned(), true));

    let held = fixture(|count, report| match count {
        0 => from_a_newer_teamd("conflict"),
        1 => from_a_newer_teamd("unavailable"),
        2 => from_a_newer_teamd("bug"),
        _ => recorded(report),
    });
    let time = Time::new();
    let mut again = server(&held, &time, 300);
    let (said, error) = call(&mut again, "paused", json!({"why": "the base moved"}));
    assert_eq!(posts(&held).len(), 4);
    assert!(said.starts_with("recorded: "), "{said}");
    assert!(!error);
}

#[test]
fn the_give_up_answer_names_the_id_and_the_true_seconds_and_a_same_fields_call_sends_it_again() {
    let fixture = fixture(|count, report| {
        if count < 10 {
            envelope(&unavailable())
        } else {
            recorded(report)
        }
    });
    let time = Time::new();
    let mut server = server(&fixture, &time, 10);

    let (first, first_error) = call(&mut server, "paused", json!({"why": "the base moved"}));
    let sent = posts(&fixture);
    let id = sent[0]["id"].as_str().expect("id").to_owned();
    assert_eq!(sent.len(), 5, "{sent:?}");
    assert!(sent.iter().all(|post| identity(post) == identity(&sent[0])));
    assert_eq!(time.waits(), [1, 2, 4, 3]);
    assert_eq!(
        (first, first_error),
        (
            format!(
                "teamd has not answered report {id} in 10s: {}; it is not recorded yet; report it again with the same kind and fields once teamd serves, which sends it under the same id so it is logged once, and meanwhile follow sops/worker-events.md's \"Report tool\"",
                serde_json::from_str::<ErrorEnvelope>(&envelope(&unavailable()).1)
                    .expect("envelope")
                    .error
                    .message
            ),
            true
        )
    );
    assert_eq!(server.unanswered.len(), 1);

    let (other, other_error) = call(&mut server, "paused", json!({"why": "another reason"}));
    let sent = posts(&fixture);
    assert_eq!(sent.len(), 10);
    assert_ne!(sent[5]["id"], json!(id));
    assert!(
        sent[5..]
            .iter()
            .all(|post| identity(post) == identity(&sent[5]))
    );
    assert_eq!(time.waits(), [1, 2, 4, 3]);
    assert!(
        other.starts_with(&format!(
            "teamd has not answered report {} in 10s: ",
            sent[5]["id"].as_str().expect("id")
        )),
        "{other}"
    );
    assert!(other_error);
    assert_eq!(server.unanswered.len(), 2);

    let (again, again_error) = call(&mut server, "paused", json!({"why": "the base moved"}));
    let sent = posts(&fixture);
    assert_eq!(sent.len(), 11);
    assert_eq!(identity(&sent[10]), identity(&sent[0]));
    assert_eq!(time.waits(), Vec::<u64>::new());
    assert_eq!(
        (again, again_error),
        (
            format!("recorded: {{\"kind\":\"paused\",\"report_id\":\"{id}\"}}"),
            false
        )
    );
    assert_eq!(server.unanswered.len(), 1);
    assert_eq!(server.unanswered[0].id, sent[5]["id"].as_str().expect("id"));
    assert!(fixture.root.path().join("records").is_dir());
}

#[test]
fn a_cancelled_call_teamd_answered_is_sent_again_under_a_new_id_by_a_same_fields_call() {
    let fixture = fixture(|count, report| match count {
        0 => envelope(&unavailable()),
        _ => recorded(report),
    });
    let time = Time::new();
    let mut server = server(&fixture, &time, 300);
    let request = |id: u64| {
        json!({"jsonrpc": "2.0", "id": id, "method": "tools/call",
            "params": {"name": "report", "arguments":
                {"kind": "paused", "fields": {"why": "the base moved"}}}})
    };
    let cancelled = json!({"jsonrpc": "2.0", "method": "notifications/cancelled",
        "params": {"requestId": 1, "reason": "the user stopped it"}});
    let mut output = Vec::new();

    server
        .serve(
            &mut format!("{}\n{cancelled}\n{}\n", request(1), request(2)).as_bytes(),
            &mut output,
        )
        .expect("serves");

    let answers: Vec<Value> = String::from_utf8(output)
        .expect("utf-8")
        .lines()
        .map(|line| serde_json::from_str(line).expect("one JSON answer a line"))
        .collect();
    assert_eq!(answers.len(), 2, "{answers:?}");
    let posts = posts(&fixture);
    assert_eq!(posts.len(), 3, "{posts:?}");
    assert_eq!(identity(&posts[1]), identity(&posts[0]));
    assert_ne!(posts[2]["id"], posts[0]["id"], "{posts:?}");
    assert_eq!(time.waits(), [1]);
    assert!(server.unanswered.is_empty());
}

#[test]
fn no_socket_at_all_is_resent_on_the_schedule_cut_to_the_window_then_given_up() {
    let root = tempfile::tempdir().expect("tempdir");
    let home: PathBuf = root.path().join("records");
    std::fs::create_dir_all(&home).expect("home");
    let environment = Environment {
        team_home: Some(OsString::from(&home)),
        ..Environment::inside(root.path())
    };
    let platform = FakePlatform::with_environment(root.path(), environment).expect("platform");
    let time = Time::new();
    let mut server = Server {
        platform: &platform,
        task: Some(TaskId::new("T1").expect("task")),
        session: "T1-builder-01".to_owned(),
        session_id: None,
        resend_for: Duration::from_secs(40),
        clock: &time,
        sleeper: &time,
        unanswered: Vec::new(),
    };

    let (said, error) = call(&mut server, "paused", json!({"why": "the base moved"}));

    assert_eq!(time.waits(), [1, 2, 4, 8, 15, 10]);
    let id = &server.unanswered[0].id;
    assert!(
        said.starts_with(&format!(
            "teamd has not answered report {id} in 40s: teamd is not running for "
        )),
        "{said}"
    );
    assert!(error);
}

#[test]
fn a_report_under_the_load_checks_task_is_refused_and_none_reaches_teamd() {
    let fixture = fixture(|_, report| recorded(report));
    let time = Time::new();
    let mut server = server(&fixture, &time, 5);
    server.task = team_cli::mcp::task_of("T0".to_owned()).expect("the load check's task");

    let (words, error) = call(&mut server, "paused", json!({"why": "x"}));

    assert_eq!(
        (words.as_str(), error),
        (
            "refused: T0 is the load check, which has no task to report to: nothing was sent",
            true
        )
    );
    assert!(posts(&fixture).is_empty());
}

#[test]
fn a_report_teamd_takes_and_never_answers_ends_by_its_window_and_goes_again_under_its_id() {
    let fixture = fixture(|count, report| match count {
        0 => (HOLD, String::new()),
        _ => recorded(report),
    });
    let mut server = Server {
        platform: &fixture.platform,
        task: Some(TaskId::new("T1").expect("task")),
        session: "T1-builder-01".to_owned(),
        session_id: None,
        resend_for: Duration::from_secs(3),
        clock: &SystemClock,
        sleeper: &ThreadSleeper,
        unanswered: Vec::new(),
    };
    let began = Instant::now();

    let (said, error) = call(&mut server, "paused", json!({"why": "the base moved"}));

    let took = began.elapsed();
    assert!(took < Duration::from_secs(5), "{took:?}");
    let sent = posts(&fixture);
    assert_eq!(sent.len(), 1, "{sent:?}");
    let id = sent[0]["id"].as_str().expect("id").to_owned();
    assert!(
        said.starts_with(&format!(
            "teamd has not answered report {id} in 3s: could not reach the teamd at "
        )),
        "{said}"
    );
    assert!(error);

    let (again, again_error) = call(&mut server, "paused", json!({"why": "the base moved"}));
    let sent = posts(&fixture);
    assert_eq!(sent.len(), 2, "{sent:?}");
    assert_eq!(identity(&sent[1]), identity(&sent[0]));
    assert_eq!(
        (again, again_error),
        (
            format!("recorded: {{\"kind\":\"paused\",\"report_id\":\"{id}\"}}"),
            false
        )
    );
    assert!(server.unanswered.is_empty());
}
