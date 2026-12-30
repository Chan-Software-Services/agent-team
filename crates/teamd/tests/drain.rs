#![cfg(test)]

mod home;

use std::fs;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError};
use team_api::wire::{
    AppendRequest, AskAnswer, AskRequest, DoorJobKind, PostAnswer, PostInboxAnswer,
    PostInboxRequest, PostRequest, PostTo,
};
use team_model::error::Class;

use home::{END_WAIT, Home, answer, door_job, posted};

const DOOR_LATE: Duration = Duration::from_secs(1);
const CUT_WITHIN: Duration = Duration::from_secs(2);
const AS_FAST_AS_TODAY: Duration = Duration::from_secs(2);
const SETTLED_WAIT: Duration = Duration::from_secs(10);
const INTERRUPTED: &str = "interrupted at teamd's start: the post may have gone";
const CONVERSATION: &str = r#"{"ts":"2026-12-07T10:00:00Z","task":"T1","event":"conversation","conversation":{"door":"discord","id":"500"}}"#;
const OPENED: &str = r#"{"ts":"2026-12-07T10:00:01Z","task":"T1","event":"opened","project":"proj","path":"feature","type":"feat","title":"X","branch":"feat/T1-x","base":"dev","base_sha":"0123456","worktree":"/work/T1"}"#;
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;

fn built() -> Home {
    let home = Home::new();
    home.released();
    home.registry(&[("proj", "")]);
    fs::create_dir_all(home.records().join("projects/proj")).expect("the project's records");
    fs::write(
        home.records().join("projects/proj/real-data-markers.json"),
        r#"{"schema": "team-real-data-markers/1", "markers": []}"#,
    )
    .expect("its markers");
    home.append_outside(CONVERSATION);
    home.append_outside(OPENED);
    home
}

impl Home {
    fn post_request(&self) -> PostRequest {
        let file = self.root().join("post.txt");
        fs::write(&file, "the text").expect("the post's text");
        PostRequest {
            to: PostTo::Task,
            task: Some("T1".to_owned()),
            file: Some(file),
            attach: Vec::new(),
            retract: None,
            call: None,
            thread: None,
            release: false,
        }
    }

    fn post(&self) -> thread::JoinHandle<Result<PostAnswer, ClientError>> {
        let (runtime, records, request) = (
            self.program().runtime(),
            self.records(),
            self.post_request(),
        );
        thread::spawn(move || Client::connect(&runtime, &records)?.post(&request))
    }

    fn ask(&self) -> thread::JoinHandle<Result<AskAnswer, ClientError>> {
        let file = self.root().join("question.md");
        fs::write(&file, "Which name?\n").expect("the question");
        let request = AskRequest {
            task: "T1".to_owned(),
            id: "q1".to_owned(),
            file,
            from: None,
            script: None,
            tickets: Vec::new(),
            attach: Vec::new(),
            call: None,
        };
        let (runtime, records) = (self.program().runtime(), self.records());
        thread::spawn(move || Client::connect(&runtime, &records)?.ask(&request))
    }
}

impl Home {
    fn team_ask(&self) -> thread::JoinHandle<Result<AskAnswer, ClientError>> {
        let file = self.root().join("team-question.md");
        fs::write(&file, "Which name?\n").expect("the question");
        let request = AskRequest {
            task: "team".to_owned(),
            id: "q1".to_owned(),
            file,
            from: None,
            script: None,
            tickets: Vec::new(),
            call: None,
            attach: Vec::new(),
        };
        let (runtime, records) = (self.program().runtime(), self.records());
        thread::spawn(move || Client::connect(&runtime, &records)?.ask(&request))
    }

    fn inbox_post(&self) -> thread::JoinHandle<Result<PostInboxAnswer, ClientError>> {
        let (runtime, records) = (self.program().runtime(), self.records());
        thread::spawn(move || {
            Client::connect(&runtime, &records)?.post_inbox(&PostInboxRequest::default())
        })
    }
}

fn until(limit: Duration, done: impl Fn() -> bool) -> bool {
    let started = Instant::now();
    while started.elapsed() < limit {
        if done() {
            return true;
        }
        thread::sleep(Duration::from_millis(20));
    }
    done()
}

fn drained_once(home: &Home) -> bool {
    until(SETTLED_WAIT, || home.program().log().contains("SIGTERM"))
}

fn claimed_and_settled(home: &Home) -> (Value, Value) {
    let effects = home.effects();
    assert_eq!(effects.len(), 2, "{effects:?}");
    (effects[0].clone(), effects[1].clone())
}

fn started_again_opens_no_notice(home: &Home) {
    let before = home.text();
    let again = home.program().serve();
    assert_eq!(home.text(), before);
    assert!(
        !home.program().log().contains(INTERRUPTED),
        "{}",
        home.program().log()
    );
    assert_eq!(again.stop().code(), Some(0));
}

#[test]
fn a_post_the_door_answers_after_a_term_reaches_its_caller_settled_done_and_teamd_exits_0() {
    let home = built();
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = home.post();
    let job = door_job(&door, &mut jobs);
    assert_eq!(job.kind(), DoorJobKind::Post);

    service.signal("TERM");
    assert!(drained_once(&home), "{}", home.program().log());
    thread::sleep(DOOR_LATE);
    assert_eq!(service.ended(), None, "{}", service.stderr());
    door.door_result(&job.id, &answer(&posted("601")))
        .expect("the result is taken");

    let answer = caller.join().expect("the caller ends").expect("the post");
    assert_eq!(answer.messages, ["601"]);
    let (claimed, settled) = claimed_and_settled(&home);
    assert_eq!(claimed["key"], json!(answer.post));
    assert_eq!(settled["key"], json!(answer.post));
    assert_eq!(settled["outcome"], json!("done"));
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
    started_again_opens_no_notice(&home);
}

fn an_ask_through_a_term(term_at_the_ping: bool) {
    let home = built();
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = home.ask();
    let question = door_job(&door, &mut jobs);
    if !term_at_the_ping {
        service.signal("TERM");
        assert!(drained_once(&home), "{}", home.program().log());
        thread::sleep(DOOR_LATE);
    }
    door.door_result(&question.id, &answer(&posted("602")))
        .expect("the question's result is taken");
    let ping = door_job(&door, &mut jobs);
    assert_eq!(
        ping.work.fields().expect("its fields")["place"],
        json!("coordinator")
    );
    if term_at_the_ping {
        service.signal("TERM");
        assert!(drained_once(&home), "{}", home.program().log());
        thread::sleep(DOOR_LATE);
    }
    assert_eq!(service.ended(), None, "{}", service.stderr());
    door.door_result(&ping.id, &answer(&posted("603")))
        .expect("the ping's result is taken");

    let answer = caller.join().expect("the caller ends").expect("the ask");
    assert_eq!(
        (answer.question, answer.ping),
        (vec!["602".to_owned()], "603".to_owned())
    );
    let (_claimed, settled) = claimed_and_settled(&home);
    assert_eq!(settled["outcome"], json!("done"));
    assert!(
        home.lines()
            .iter()
            .any(|line| line["event"] == json!("asked")),
        "{}",
        home.text()
    );
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
    started_again_opens_no_notice(&home);
}

#[test]
fn an_asks_question_the_door_answers_after_a_term_is_asked_and_settled_done() {
    an_ask_through_a_term(false);
}

#[test]
fn an_asks_ping_the_door_answers_after_a_term_is_asked_and_settled_done() {
    an_ask_through_a_term(true);
}

#[test]
fn a_team_asks_post_the_door_answers_after_a_term_is_asked_and_settled_done() {
    let home = built();
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = home.team_ask();
    let post = door_job(&door, &mut jobs);
    assert_eq!(post.kind(), DoorJobKind::Post);

    service.signal("TERM");
    assert!(drained_once(&home), "{}", home.program().log());
    thread::sleep(DOOR_LATE);
    assert_eq!(service.ended(), None, "{}", service.stderr());
    door.door_result(&post.id, &answer(&posted("604")))
        .expect("the result is taken");

    let answer = caller.join().expect("the caller ends").expect("the ask");
    assert_eq!(answer.question, ["604"]);
    let (claimed, settled) = claimed_and_settled(&home);
    assert_eq!(claimed["key"], settled["key"]);
    assert_eq!(settled["outcome"], json!("done"));
    assert!(
        home.lines()
            .iter()
            .any(|line| line["event"] == json!("item-opened")),
        "{}",
        home.text()
    );
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
    started_again_opens_no_notice(&home);
}

#[test]
fn an_inbox_posts_message_the_door_answers_after_a_term_is_posted_and_settled_done() {
    let home = built();
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = home.inbox_post();
    let job = door_job(&door, &mut jobs);
    assert_eq!(job.kind(), DoorJobKind::Post);

    service.signal("TERM");
    assert!(drained_once(&home), "{}", home.program().log());
    thread::sleep(DOOR_LATE);
    assert_eq!(service.ended(), None, "{}", service.stderr());
    door.door_result(&job.id, &answer(&posted("605")))
        .expect("the result is taken");

    let answer = caller
        .join()
        .expect("the caller ends")
        .expect("the inbox post");
    assert_eq!(answer.messages, ["605"]);
    let (claimed, settled) = claimed_and_settled(&home);
    assert_eq!(claimed["key"], settled["key"]);
    assert_eq!(settled["outcome"], json!("done"));
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
    started_again_opens_no_notice(&home);
}

#[test]
fn during_a_drain_a_new_post_is_refused_as_teamd_not_running_while_appends_and_status_are_answered()
{
    let home = built();
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = home.post();
    let job = door_job(&door, &mut jobs);
    service.signal("TERM");
    assert!(drained_once(&home), "{}", home.program().log());

    let before = home.text();
    let client = home.program().client();
    let error = client
        .post(&home.post_request())
        .expect_err("a post during a drain is refused");
    assert_eq!((error.class(), error.exit_code()), (Class::Unavailable, 75));
    assert!(
        error.to_string().starts_with("teamd is not running"),
        "{error}"
    );
    assert_eq!(home.text(), before);

    client
        .append(&AppendRequest {
            writer: "team-run-approved".to_owned(),
            event: serde_json::from_str(RAN).expect("a JSON event"),
            wait_seconds: Some(5),
            key: None,
        })
        .expect("an append during a drain is answered");
    let status = client.status().expect("the status during a drain");
    assert_eq!(status.ledger.lines, 4);
    assert_eq!(
        home.lines().last().expect("the append")["event"],
        json!("ran")
    );
    assert_eq!(service.ended(), None, "{}", service.stderr());

    door.door_result(&job.id, &answer(&posted("601")))
        .expect("the result is taken");
    caller.join().expect("the caller ends").expect("the post");
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
}

#[test]
fn a_second_term_ends_the_drain_at_once_and_the_next_start_settles_the_claim_as_interrupted() {
    let home = built();
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = home.post();
    let job = door_job(&door, &mut jobs);
    service.signal("TERM");
    assert!(drained_once(&home), "{}", home.program().log());
    let cut = Instant::now();
    service.signal("TERM");
    service.wait(CUT_WITHIN);
    assert!(cut.elapsed() < CUT_WITHIN, "{:?}", cut.elapsed());
    let error = caller
        .join()
        .expect("the caller ends")
        .expect_err("the caller's post was cut");
    assert_eq!((error.class(), error.exit_code()), (Class::Unavailable, 75));
    let _late = door.door_result(&job.id, &answer(&posted("601")));
    let effects = home.effects();
    assert_eq!(effects.len(), 1, "{effects:?}");
    assert_eq!(effects[0]["event"], json!("effect-claimed"));

    let again = home.program().serve();
    let settled = home.effects().pop().expect("the settle");
    assert_eq!(settled["event"], json!("effect-settled"));
    assert_eq!(settled["key"], effects[0]["key"]);
    assert_eq!(settled["detail"], json!(INTERRUPTED));
    assert_eq!(again.stop().code(), Some(0));
}

#[test]
fn with_no_effect_begun_a_term_ends_teamd_at_once() {
    let home = built();
    let service = home.program().serve();
    let (_door, _jobs) = home.program().door();
    let started = Instant::now();
    assert_eq!(service.stop().code(), Some(0));
    assert!(
        started.elapsed() < AS_FAST_AS_TODAY,
        "{:?}",
        started.elapsed()
    );
}
