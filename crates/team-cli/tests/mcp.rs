#![cfg(test)]
#![cfg(unix)]

use std::cell::{Cell, RefCell};
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::fake::{Fake, Reply, Seen};
use team_api::wire::{ErrorEnvelope, http_status};
use team_cli::docs_check;
use team_cli::mcp::Server;
use team_cli::resend::{Clock, Sleeper, SystemClock, ThreadSleeper};
use team_model::error::{Error, LedgerReason, ReportReason};
use team_model::ids::TaskId;
use team_model::report::{Outcome, Verdict};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::paths::Environment;

type Posts = Seen;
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
    let fake = Fake::serve(&runtime, home, move |call| {
        if (call.method.as_str(), call.path.as_str()) != ("POST", "/v1/reports") {
            return Reply::status(404);
        }
        let report: Value = serde_json::from_str(&call.body).expect("a report");
        match answer(call.nth, &report) {
            (HOLD, _) => Reply::hold(),
            (code, text) => Reply::json(code, text),
        }
    })
    .expect("the fake serves");
    fake.detach()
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
        docs_check: None,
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
    fixture
        .posts
        .all()
        .iter()
        .filter(|call| call.path == "/v1/reports")
        .map(|call| serde_json::from_str(&call.body).expect("a report"))
        .collect()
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

fn registry(fixture: &Fixture, text: &str) {
    std::fs::write(fixture.root.path().join("records/projects.toml"), text).expect("registry");
}

fn project(more: &str) -> String {
    format!(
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
{more}
[proj.pool]
provider = "git"
slots = ["proj/.claude/worktrees/1"]
"#
    )
}

fn checked_by(fixture: &Fixture, command: &str) {
    registry(
        fixture,
        &project(&format!("docs_check = {}\n", json!(command))),
    );
}

fn docs_check_of(fixture: &Fixture) -> docs_check::Settings {
    let worktree = fixture.root.path().join("worktree");
    std::fs::create_dir_all(&worktree).expect("worktree");
    docs_check::Settings {
        project: "proj".to_owned(),
        worktree,
        limit: Duration::from_secs(30),
    }
}

fn head_reports() -> [(&'static str, Value); 3] {
    [
        ("review-ready", json!({"sha": "a".repeat(40)})),
        (
            "merged-base",
            json!({"base": "b".repeat(40), "sha": "c".repeat(40), "conflicts": []}),
        ),
        ("pr", json!({"url": "https://github.com/owner/proj/pull/7"})),
    ]
}

fn proj_server<'a>(fixture: &'a Fixture, time: &'a Time) -> Server<'a> {
    let mut server = server(fixture, time, 300);
    server.docs_check = Some(docs_check_of(fixture));
    server
}

fn answer_of_today(report: &Value) -> String {
    format!(
        "recorded: {{\"kind\":{},\"report_id\":{}}}",
        report["kind"], report["id"]
    )
}

fn spawns(fixture: &Fixture) -> usize {
    fixture
        .platform
        .operations()
        .iter()
        .filter(|operation| matches!(operation, Operation::Spawn { .. }))
        .count()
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
        docs_check: None,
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
        docs_check: None,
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

#[test]
fn a_failing_docs_check_refuses_the_report_with_its_words_and_sends_nothing() {
    let fixture = fixture(|_, report| recorded(report));
    let failing = "echo 'docs/a.md names no such file'; echo 'one doc is wrong' >&2; exit 1";
    let time = Time::new();
    let mut server = proj_server(&fixture, &time);

    for (kind, fields) in head_reports() {
        checked_by(&fixture, failing);
        let before = posts(&fixture).len();

        let answer = call(&mut server, kind, fields.clone());

        assert_eq!(
            answer,
            (
                format!(
                    "refused: proj's docs check failed, so nothing was sent; fix what it says, commit, push where your brief has you push, and report again, or report blocked if the check itself is broken. `{failing}` said:\ndocs/a.md names no such file\none doc is wrong"
                ),
                true
            ),
            "{kind}"
        );
        assert_eq!(posts(&fixture).len(), before, "{kind}");
        assert!(server.unanswered.is_empty(), "{kind}");

        checked_by(
            &fixture,
            "test \"$GIT_TERMINAL_PROMPT\" = 0 && ! read -r line",
        );
        let answer = call(&mut server, kind, fields);

        let posts = posts(&fixture);
        assert_eq!(posts.len(), before + 1, "{kind}");
        assert_eq!(answer, (answer_of_today(&posts[before]), false));
    }
}

#[test]
fn a_docs_check_that_does_not_run_lets_the_report_through_and_says_why() {
    let fixture = fixture(|_, report| recorded(report));
    let time = Time::new();
    let mut server = proj_server(&fixture, &time);
    let long = "x".repeat(400);
    let ends = [
        (
            "echo first >&2; echo 'no network' >&2; echo >&2; exit 2".to_owned(),
            "it ended with exit 2: no network".to_owned(),
        ),
        ("exit 2".to_owned(), "it ended with exit 2".to_owned()),
        (
            format!("echo {long} >&2; exit 3"),
            format!("it ended with exit 3: {}", "x".repeat(300)),
        ),
        (
            "echo; echo 'it crashed' >&2; exit 1".to_owned(),
            "it ended with exit 1: it crashed".to_owned(),
        ),
        (
            "echo 'a doc is wrong'; kill -KILL $$".to_owned(),
            "it was stopped by a signal".to_owned(),
        ),
    ];

    for (command, why) in ends {
        checked_by(&fixture, &command);

        let (said, error) = call(&mut server, "review-ready", json!({"sha": "a".repeat(40)}));

        let post = posts(&fixture).pop().expect("the report was sent");
        assert_eq!(
            said,
            format!(
                "{}\nthe docs check did not run ({why}): run `{command}` in your worktree, and if it names a fault, fix it and report the new head",
                answer_of_today(&post)
            )
        );
        assert!(!error, "{command}");
    }
    assert_eq!(posts(&fixture).len(), 5);
}

#[test]
fn a_docs_check_that_cannot_start_lets_the_report_through_and_says_why() {
    let fixture = fixture(|_, report| recorded(report));
    let time = Time::new();
    let mut server = proj_server(&fixture, &time);
    let mut said_after = |worktree: &str, text: &str| {
        registry(&fixture, text);
        server.docs_check = Some(docs_check::Settings {
            worktree: fixture.root.path().join(worktree),
            ..docs_check_of(&fixture)
        });
        let (said, error) = call(&mut server, "review-ready", json!({"sha": "a".repeat(40)}));
        let post = posts(&fixture).pop().expect("the report was sent");
        assert!(!error, "{said}");
        said.strip_prefix(&format!(
            "{}\nthe docs check did not run (",
            answer_of_today(&post)
        ))
        .unwrap_or_else(|| panic!("no line of the check in {said}"))
        .to_owned()
    };
    let remedy = "in your worktree, and if it names a fault, fix it and report the new head";

    let absent = said_after(
        "worktree",
        &project("docs_check = \"no-such-program-of-proj\"\n"),
    );
    assert!(
        absent.starts_with("it ended with exit 127: ")
            && absent.ends_with(&format!(
                "not found): run `no-such-program-of-proj` {remedy}"
            )),
        "{absent}"
    );

    let unstarted = said_after("gone", &project("docs_check = \"exit 0\"\n"));
    assert!(
        unstarted.contains("bash") && unstarted.ends_with(&format!("): run `exit 0` {remedy}")),
        "{unstarted}"
    );

    let unread = said_after("worktree", "[proj\n");
    assert!(
        unread.starts_with("projects.toml does not read: ")
            && unread.ends_with(')')
            && !unread.contains('\n'),
        "{unread}"
    );

    let unheld = said_after("worktree", &project("").replace("[proj", "[other"));
    assert_eq!(unheld, "projects.toml holds no project proj)");
    assert_eq!(posts(&fixture).len(), 4);
}

#[test]
fn a_docs_check_past_its_limit_is_stopped_and_the_report_goes_through() {
    let fixture = fixture(|_, report| recorded(report));
    let time = Time::new();
    let mut server = server(&fixture, &time, 300);
    server.docs_check = Some(docs_check::Settings {
        limit: Duration::from_secs(1),
        ..docs_check_of(&fixture)
    });
    checked_by(&fixture, "echo $$ > pid; sleep 60; exit 1");

    let (said, error) = call(&mut server, "review-ready", json!({"sha": "a".repeat(40)}));

    let post = posts(&fixture).pop().expect("the report was sent");
    assert_eq!(
        (said, error),
        (
            format!(
                "{}\nthe docs check did not run (it ran past 1 seconds): run `echo $$ > pid; sleep 60; exit 1` in your worktree, and if it names a fault, fix it and report the new head",
                answer_of_today(&post)
            ),
            false
        )
    );
    let pid = std::fs::read_to_string(fixture.root.path().join("worktree/pid"))
        .expect("the check ran in the worktree");
    let alive = std::process::Command::new("bash")
        .args(["-c", "kill -0 \"$1\" 2>/dev/null", "alive", pid.trim()])
        .status()
        .expect("bash");
    assert!(!alive.success(), "{pid}");
}

#[test]
fn a_project_with_no_docs_check_or_a_server_with_no_project_sends_as_before() {
    let fixture = fixture(|_, report| recorded(report));
    let time = Time::new();
    let mut unnamed = server(&fixture, &time, 300);
    let mut unchecked = proj_server(&fixture, &time);

    checked_by(&fixture, "echo wrong; exit 1");
    let first = call(&mut unnamed, "review-ready", json!({"sha": "a".repeat(40)}));
    registry(&fixture, &project(""));
    let second = call(
        &mut unchecked,
        "review-ready",
        json!({"sha": "a".repeat(40)}),
    );

    let posts = posts(&fixture);
    assert_eq!(posts.len(), 2);
    assert_eq!(first, (answer_of_today(&posts[0]), false));
    assert_eq!(second, (answer_of_today(&posts[1]), false));
    assert_eq!(spawns(&fixture), 0);
}

#[test]
fn a_report_that_gives_no_head_to_review_starts_no_docs_check() {
    let fixture = fixture(|_, report| recorded(report));
    let time = Time::new();
    let mut server = proj_server(&fixture, &time);
    checked_by(&fixture, "echo wrong; exit 1");

    for (kind, fields) in [
        (
            "ticket-done",
            json!({"ticket": "01", "commits": ["a".repeat(40)]}),
        ),
        (
            "blocked",
            json!({"what": "01", "why": "the check is broken"}),
        ),
        ("question", json!({"text": "which way? | options: a, b"})),
        ("paused", json!({"why": "the base moved"})),
    ] {
        let answer = call(&mut server, kind, fields);
        let post = posts(&fixture).pop().expect("the report was sent");
        assert_eq!(answer, (answer_of_today(&post), false), "{kind}");
    }

    assert_eq!(posts(&fixture).len(), 4);
    assert_eq!(spawns(&fixture), 0);
}

#[test]
fn a_report_kept_unanswered_is_not_checked_again() {
    let fixture = fixture(|count, report| match count {
        0 | 1 => envelope(&unavailable()),
        _ => recorded(report),
    });
    let time = Time::new();
    let mut server = server(&fixture, &time, 1);
    server.docs_check = Some(docs_check_of(&fixture));
    let fields = json!({"sha": "a".repeat(40)});

    checked_by(&fixture, "exit 2");
    let (said, error) = call(&mut server, "review-ready", fields.clone());
    assert!(
        said.starts_with("teamd has not answered report ")
            && said.contains("\nthe docs check did not run (it ended with exit 2): run `exit 2` "),
        "{said}"
    );
    assert!(error);
    assert_eq!(posts(&fixture).len(), 2);

    checked_by(&fixture, "echo wrong; exit 1");
    let answer = call(&mut server, "review-ready", fields);

    let posts = posts(&fixture);
    assert_eq!(posts.len(), 3);
    assert_eq!(identity(&posts[2]), identity(&posts[0]));
    assert_eq!(answer, (answer_of_today(&posts[2]), false));
    assert_eq!(spawns(&fixture), 1);
}

#[test]
fn a_docs_check_s_words_over_8000_characters_are_cut_with_a_line_that_says_so() {
    let fixture = fixture(|_, report| recorded(report));
    let time = Time::new();
    let mut server = proj_server(&fixture, &time);

    for (over, cut) in [
        (0, ""),
        (1, "\n[cut at 8,000 characters: run it for the rest]"),
    ] {
        checked_by(
            &fixture,
            &format!("cat words; echo {} >&2; exit 1", "e".repeat(9 + over)),
        );
        let stdout = "\u{e9}".repeat(7_990);
        std::fs::write(
            fixture.root.path().join("worktree/words"),
            format!("{stdout}\n"),
        )
        .expect("words");

        let (said, error) = call(&mut server, "review-ready", json!({"sha": "a".repeat(40)}));

        let (_, words) = said.split_once("` said:\n").expect("the check's words");
        assert_eq!(words, format!("{stdout}\n{}{cut}", "e".repeat(9)));
        assert!(error);
    }
    assert!(posts(&fixture).is_empty());
}
