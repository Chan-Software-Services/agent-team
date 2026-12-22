#![cfg(test)]
#![cfg(unix)]

use std::cell::{Cell, RefCell};
use std::ffi::OsString;
use std::time::{Duration, Instant};

use team_api::client::ClientError;
use team_api::fake::{Fake, Reply, Seen};
use team_api::wire::{ErrorEnvelope, PostAnswer, PostRequest, PostTo, http_status};
use team_cli::resend::{self, Clock, Resend, Sleeper};
use team_model::error::{Error, LedgerReason, TeamdReason};
use team_platform::fake::FakePlatform;
use team_platform::paths::Environment;

struct Fixture {
    _root: tempfile::TempDir,
    platform: FakePlatform,
    home: std::path::PathBuf,
}

fn fixture() -> Fixture {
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
    Fixture {
        _root: root,
        platform,
        home,
    }
}

fn serve(fixture: &Fixture, reply: impl Fn(usize) -> Reply + Send + Sync + 'static) -> Seen {
    let runtime = team_platform::Platform::runtime_dir(&fixture.platform);
    Fake::serve(&runtime, &fixture.home, move |call| {
        if call.path != "/v1/posts" {
            return Reply::status(404);
        }
        reply(call.nth)
    })
    .expect("the fake serves")
    .detach()
}

fn answered(error: &Error) -> Reply {
    Reply::json(
        http_status(error.class),
        serde_json::to_string(&ErrorEnvelope::from(error)).expect("an envelope"),
    )
}

fn served() -> Reply {
    Reply::json(200, r#"{"post":"post-1","messages":["1501"]}"#)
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

fn once(fixture: &Fixture, time: &Time) -> Result<PostAnswer, ClientError> {
    let resend = Resend {
        clock: time,
        sleeper: time,
        resend_for: resend::RESEND_FOR,
    };
    let request = PostRequest {
        to: PostTo::Coordinator,
        task: None,
        file: None,
        attach: Vec::new(),
        retract: None,
        call: Some("0123456789abcdef0123456789abcdef".to_owned()),
        thread: None,
        release: false,
    };
    resend::once(&fixture.platform, resend, "post", |client| {
        client.post(&request)
    })
}

#[test]
fn a_call_whose_answer_is_lost_for_60_seconds_ends_in_1_with_send_unanswered() {
    let fixture = fixture();
    let seen = serve(&fixture, |_| Reply::close());
    let time = Time::new();

    let error = once(&fixture, &time).expect_err("no answer comes");

    assert_eq!(time.waits.take(), vec![1, 2, 4, 8, 15, 15, 15]);
    assert_eq!(seen.except_hello().len(), 8);
    assert_eq!(error.reason_id(), "send_unanswered");
    assert_eq!(error.exit_code(), 1);
    let words = error.to_string();
    assert!(
        words.starts_with("teamd has not answered the post in 60s: "),
        "{words}"
    );
    assert!(
        words.ends_with("; it may have gone, so look there before you run the command again"),
        "{words}"
    );
}

#[test]
fn a_teamd_that_answers_it_is_stopping_is_sent_again() {
    let fixture = fixture();
    let stopping = Error::from(TeamdReason::TeamdNotRunning(fixture.home.clone()));
    let seen = serve(&fixture, move |nth| match nth {
        0 => answered(&stopping),
        _ => served(),
    });
    let time = Time::new();

    let answer = once(&fixture, &time).expect("the second send is answered");

    assert_eq!(answer.messages, vec!["1501".to_owned()]);
    assert_eq!(time.waits.take(), vec![1]);
    assert_eq!(seen.except_hello().len(), 2);
}

#[test]
fn an_answered_error_that_is_no_loss_is_not_sent_again() {
    let fixture = fixture();
    let held = Error::from(LedgerReason::LedgerLockHeld(None));
    let code = held.exit_code();
    let seen = serve(&fixture, move |_| answered(&held));
    let time = Time::new();

    let error = once(&fixture, &time).expect_err("the error is the answer");

    assert_eq!(error.reason_id(), "ledger_lock_held");
    assert_eq!(error.exit_code(), code);
    assert_eq!(time.waits.take(), Vec::<u64>::new());
    assert_eq!(seen.except_hello().len(), 1);
}

#[test]
fn a_first_connection_that_fails_sends_nothing_and_waits_for_nothing() {
    let fixture = fixture();
    let time = Time::new();

    let error = once(&fixture, &time).expect_err("no teamd");

    assert_eq!(error.reason_id(), "teamd_not_running");
    assert_eq!(error.exit_code(), 75);
    assert_eq!(time.waits.take(), Vec::<u64>::new());
}
