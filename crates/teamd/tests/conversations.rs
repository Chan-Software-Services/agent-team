#![cfg(test)]

mod home;

use std::io::Write;
use std::os::unix::net::UnixStream;
use std::panic::{self, AssertUnwindSafe};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError, Events, Next};
use team_api::wire::{
    ConversationArchiveAnswer, ConversationArchiveRequest, ConversationKind,
    ConversationOpenAnswer, ConversationOpenRequest, DoorJob, DoorJobKind, PostAnswer, PostRequest,
    PostTo,
};
use team_model::error::Class;
use teamd::background::Background;
use teamd::posts::OPENINGS_WAIT;

use home::{END_WAIT, Home, OPENED, Service, answer, door_job, posted, seen};

const CONVERSATION: &str = r#"{"ts":"2026-12-07T10:00:02Z","task":"T1","event":"conversation","conversation":{"door":"discord","id":"500"}}"#;
const INTERVIEW: &str = r#"{"ts":"2026-12-07T10:00:03Z","task":"T1","event":"interview-conversation","conversation":{"door":"discord","id":"800"}}"#;
const IMAGE: &str = r#"{"ts":"2026-12-07T10:00:04Z","task":"T1","event":"attachment-posted","conversation_kind":"interview","conversation":{"door":"discord","id":"800"},"message":{"door":"discord","id":"901"},"file":"a.png"}"#;
const OPEN_INTERRUPTED: &str =
    "interrupted at teamd's start: a thread may have been opened that no line names";
const ARCHIVE_INTERRUPTED: &str =
    "interrupted at teamd's start: the conversation may have been archived";
const RETRACT_INTERRUPTED: &str =
    "interrupted at teamd's start: the message may have been retracted";
const SETTLED_WAIT: Duration = Duration::from_secs(10);
const QUIET: Duration = Duration::from_millis(500);

fn held(lines: &[&str]) -> Home {
    let home = Home::new();
    home.registry(&[("proj", "")]);
    home.accept_every_scan();
    home.mark_no_real_data();
    for line in lines {
        home.append_outside(line);
    }
    home
}

fn opening(kind: ConversationKind, task: Option<&str>) -> ConversationOpenRequest {
    ConversationOpenRequest {
        kind,
        task: task.map(str::to_owned),
        name: "T1: the thread".to_owned(),
        from: None,
    }
}

fn open(
    client: Client,
    request: ConversationOpenRequest,
) -> thread::JoinHandle<Result<ConversationOpenAnswer, ClientError>> {
    thread::spawn(move || client.conversation_open(&request))
}

fn gone_caller(client: Client, request: &ConversationOpenRequest) {
    let body = serde_json::to_string(request).expect("the opening");
    let request = format!(
        "POST /v1/conversations/open HTTP/1.1\r\nHost: teamd\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    );
    let mut caller = UnixStream::connect(client.socket()).expect("the socket");
    caller.write_all(request.as_bytes()).expect("the request");
    thread::sleep(QUIET);
    drop(caller);
}

fn archive(
    client: Client,
    id: &str,
) -> thread::JoinHandle<Result<ConversationArchiveAnswer, ClientError>> {
    let request = ConversationArchiveRequest {
        conversation: id.to_owned(),
    };
    thread::spawn(move || client.conversation_archive(&request))
}

fn retract(client: Client, message: &str) -> thread::JoinHandle<Result<PostAnswer, ClientError>> {
    let request = PostRequest {
        to: PostTo::Interview,
        task: Some("T1".to_owned()),
        file: None,
        attach: Vec::new(),
        retract: Some(message.to_owned()),
        call: None,
        thread: None,
        release: false,
    };
    thread::spawn(move || client.post(&request))
}

fn post(home: &Home, client: Client) -> thread::JoinHandle<Result<PostAnswer, ClientError>> {
    let request = home.post_to_t1();
    thread::spawn(move || client.post(&request))
}

fn opened_as(id: &str) -> team_api::wire::DoorJobResult {
    answer(&json!({"conversation": {"door": "discord", "id": id}}))
}

fn failed(class: &str, reason: &str) -> team_api::wire::DoorJobResult {
    answer(&json!({"failure": {"class": class, "reason": reason}}))
}

fn job_of(door: &Client, events: &mut Events, kind: DoorJobKind) -> DoorJob {
    let job = door_job(door, events);
    assert_eq!(job.kind(), kind, "{job:?}");
    job
}

fn no_job_within(door: &Client, events: &mut Events, wait: Duration) {
    loop {
        match door.next_within(events, wait).expect("the stream") {
            Next::Quiet | Next::Ended => return,
            Next::Frame(team_api::wire::StreamFrame::Job { data }) => {
                panic!("a door job came: {data:?}")
            }
            Next::UnreadJob(unread) => panic!("an unread door job came: {unread:?}"),
            Next::Frame(_) => {}
        }
    }
}

fn killed_with(home: &Home, service: &mut Service) {
    let child = service.child();
    child.kill().expect("teamd is killed");
    child.wait().expect("teamd is reaped");
    assert_eq!(home.effects().len(), 1, "{}", home.text());
}

fn settled(home: &Home, effect: &str) -> Vec<Value> {
    home.events("effect-settled")
        .into_iter()
        .filter(|line| line["effect"] == json!(effect))
        .collect()
}

fn effect_lines(home: &Home, effect: &str) -> Vec<Value> {
    home.effects()
        .into_iter()
        .filter(|line| line["effect"] == json!(effect))
        .collect()
}

fn notices(home: &Home) -> Vec<Value> {
    home.events("item-opened")
}

#[test]
fn an_opening_cut_off_after_the_doors_act_is_settled_as_interrupted_with_a_notice_that_closes_once_it_is_opened()
 {
    let home = held(&[OPENED]);
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = open(
        home.program().client(),
        opening(ConversationKind::Task, Some("T1")),
    );
    job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    killed_with(&home, &mut service);
    let _cut = caller.join().expect("the caller ends");
    let claimed = home.effects().remove(0);
    assert_eq!(
        (
            &claimed["event"],
            &claimed["task"],
            &claimed["effect"],
            &claimed["target"],
            &claimed["key"]
        ),
        (
            &json!("effect-claimed"),
            &json!("T1"),
            &json!("conversation-open"),
            &json!("coordinator"),
            &json!("open-T1-task")
        )
    );

    let again = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let notice = job_of(&door, &mut jobs, DoorJobKind::Post);
    let settles = settled(&home, "conversation-open");
    assert_eq!(settles.len(), 1, "{}", home.text());
    assert_eq!(
        (
            &settles[0]["key"],
            &settles[0]["outcome"],
            &settles[0]["detail"]
        ),
        (
            &json!("open-T1-task"),
            &json!("failed"),
            &json!(OPEN_INTERRUPTED)
        )
    );
    let opened = notices(&home);
    assert_eq!(opened.len(), 1, "{}", home.text());
    assert_eq!(
        (&opened[0]["source"], &opened[0]["key"]),
        (&json!("door"), &json!("coordinator/open-T1-task"))
    );
    let text = opened[0]["text"].as_str().expect("the notice's text");
    for said in [
        "may have opened a thread no line names",
        "T1",
        "#coordinator",
    ] {
        assert!(text.contains(said), "{text}");
    }
    assert!(
        notice.work.fields().expect("its fields")["text"]
            .as_str()
            .is_some_and(|posted| posted.contains("may have opened a thread no line names")),
        "{notice:?}"
    );
    door.door_result(&notice.id, &answer(&posted("601")))
        .expect("the notice's post is taken");
    assert!(
        seen(SETTLED_WAIT, || !home.events("item-surfaced").is_empty()),
        "{}",
        home.text()
    );

    let caller = open(
        home.program().client(),
        opening(ConversationKind::Task, Some("T1")),
    );
    let job = job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    door.door_result(&job.id, &opened_as("700"))
        .expect("the opening's answer is taken");
    let answered = caller.join().expect("the caller ends").expect("opened");
    assert_eq!(
        (answered.conversation.as_str(), answered.opened),
        ("700", true)
    );
    let lines = home.lines();
    let last = &lines[lines.len() - 2..];
    assert_eq!(
        (
            &last[0]["event"],
            &last[0]["key"],
            &last[0]["outcome"],
            &last[1]["event"],
            &last[1]["conversation"]
        ),
        (
            &json!("effect-settled"),
            &json!("open-T1-task"),
            &json!("done"),
            &json!("conversation"),
            &json!({"door": "discord", "id": "700"})
        ),
        "{}",
        home.text()
    );
    assert_eq!(again.stop().code(), Some(0));

    let third = home.program().serve();
    let (_door, _jobs) = home.program().door();
    assert!(
        seen(SETTLED_WAIT, || !home.events("item-closed").is_empty()),
        "{}",
        home.text()
    );
    assert_eq!(home.events("item-closed")[0]["item"], opened[0]["item"]);
    assert_eq!(third.stop().code(), Some(0));
}

#[test]
fn two_openings_of_one_tasks_conversation_at_once_make_one_door_job_and_the_second_answers_the_firsts_id()
 {
    let home = held(&[OPENED]);
    let engine = home.serve(&[]);
    let (door, mut jobs) = engine.door();
    let first = open(
        engine.client(),
        opening(ConversationKind::Interview, Some("T1")),
    );
    let job = job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    let second = open(
        engine.client(),
        opening(ConversationKind::Interview, Some("T1")),
    );
    no_job_within(&door, &mut jobs, QUIET);
    door.door_result(&job.id, &opened_as("700"))
        .expect("the opening's answer is taken");
    let answers: Vec<(String, bool)> = [first, second]
        .into_iter()
        .map(|caller| {
            let answer = caller.join().expect("the caller ends").expect("opened");
            (answer.conversation, answer.opened)
        })
        .collect();
    assert_eq!(
        answers,
        [("700".to_owned(), true), ("700".to_owned(), false)]
    );
    no_job_within(&door, &mut jobs, QUIET);
    assert_eq!(home.events("interview-conversation").len(), 1);
    assert_eq!(effect_lines(&home, "conversation-open").len(), 2);
    engine.stop();
}

#[test]
fn an_opening_that_waits_out_the_openings_bound_behind_another_is_refused_and_never_made_later() {
    let home = held(&[OPENED]);
    let engine = home.serve(&[]);
    let (door, mut jobs) = engine.door();
    let first = open(
        engine.client(),
        opening(ConversationKind::Interview, Some("T1")),
    );
    let job = job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    let asked = std::time::Instant::now();
    let second = open(engine.client(), opening(ConversationKind::Assistant, None));
    let refused = second
        .join()
        .expect("the caller ends")
        .expect_err("the second opening is refused");
    let waited = asked.elapsed();
    assert_eq!(
        (refused.class(), refused.exit_code()),
        (Class::Refused, 1),
        "{refused}"
    );
    assert!(
        refused.to_string().contains(&format!(
            "another opening held the openings' turn for {} seconds",
            OPENINGS_WAIT.as_secs()
        )),
        "{refused}"
    );
    assert!(
        waited >= OPENINGS_WAIT && waited < OPENINGS_WAIT + Duration::from_secs(5),
        "{waited:?}"
    );
    door.door_result(&job.id, &opened_as("700"))
        .expect("the opening's answer is taken");
    let answer = first.join().expect("the caller ends").expect("opened");
    assert_eq!((answer.conversation.as_str(), answer.opened), ("700", true));
    no_job_within(&door, &mut jobs, QUIET);
    assert_eq!(effect_lines(&home, "conversation-open").len(), 2);
    engine.stop();
}

#[test]
fn an_opening_whose_caller_goes_while_it_waits_for_its_turn_is_never_made() {
    let home = held(&[OPENED]);
    let engine = home.serve(&[]);
    let (door, mut jobs) = engine.door();
    let first = open(
        engine.client(),
        opening(ConversationKind::Interview, Some("T1")),
    );
    let job = job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    gone_caller(engine.client(), &opening(ConversationKind::Assistant, None));
    let third = open(
        engine.client(),
        ConversationOpenRequest {
            name: "the next one".to_owned(),
            ..opening(ConversationKind::Assistant, None)
        },
    );
    thread::sleep(QUIET);
    door.door_result(&job.id, &opened_as("700"))
        .expect("the first opening's answer is taken");
    first.join().expect("the caller ends").expect("opened");
    let job = job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    assert_eq!(
        job.work.fields().expect("its fields")["name"],
        json!("the next one")
    );
    door.door_result(&job.id, &opened_as("701"))
        .expect("the next opening's answer is taken");
    third.join().expect("the caller ends").expect("opened");
    no_job_within(&door, &mut jobs, QUIET);
    assert_eq!(effect_lines(&home, "conversation-open").len(), 4);
    engine.stop();
}

const UNSETTLED_STOP_WAIT: Duration = Duration::from_secs(3);

#[test]
fn a_stop_fails_with_teamds_log_while_an_effect_it_began_is_not_settled() {
    let home = held(&[OPENED]);
    let engine = home.serve(&[]);
    let (door, mut jobs) = engine.door();
    let _caller = open(
        engine.client(),
        opening(ConversationKind::Interview, Some("T1")),
    );
    job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    let stopping = Instant::now();
    let failure = panic::catch_unwind(AssertUnwindSafe(|| {
        engine.stop_within(UNSETTLED_STOP_WAIT);
    }))
    .expect_err("the stop passed with the opening unanswered");
    let waited = stopping.elapsed();
    let said = failure
        .downcast_ref::<String>()
        .expect("the failure's words");
    assert!(
        said.contains("stops once the 1 begun are settled"),
        "{said}"
    );
    assert!(waited < END_WAIT, "{waited:?}");
}

#[test]
fn an_engine_dropped_with_an_effect_it_began_still_open_does_not_wait_for_it() {
    let home = held(&[OPENED]);
    let engine = home.serve(&[]);
    let (door, mut jobs) = engine.door();
    let _caller = open(
        engine.client(),
        opening(ConversationKind::Interview, Some("T1")),
    );
    job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    let dropping = Instant::now();
    drop(engine);
    let waited = dropping.elapsed();
    assert!(waited < END_WAIT, "{waited:?}");
}

#[test]
fn an_opening_the_door_refuses_is_settled_failed_with_its_reason_and_the_next_one_may_try_again() {
    let home = held(&[OPENED]);
    let engine = home.serve(&[]);
    let (door, mut jobs) = engine.door();
    let caller = open(engine.client(), opening(ConversationKind::Task, Some("T1")));
    let job = job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    door.door_result(&job.id, &failed("refused", "Missing Permissions"))
        .expect("the refusal is taken");
    let refused = caller
        .join()
        .expect("the caller ends")
        .expect_err("the door refused it");
    assert_eq!(refused.class(), Class::Refused, "{refused}");
    let settles = settled(&home, "conversation-open");
    assert_eq!(
        (&settles[0]["outcome"], &settles[0]["detail"]),
        (&json!("failed"), &json!("Missing Permissions"))
    );

    let caller = open(engine.client(), opening(ConversationKind::Task, Some("T1")));
    let job = job_of(&door, &mut jobs, DoorJobKind::ConversationOpen);
    door.door_result(&job.id, &opened_as("700"))
        .expect("the opening's answer is taken");
    let answered = caller.join().expect("the caller ends").expect("opened");
    assert_eq!(
        (answered.conversation.as_str(), answered.opened),
        ("700", true)
    );
    let outcomes: Vec<Value> = settled(&home, "conversation-open")
        .into_iter()
        .map(|line| line["outcome"].clone())
        .collect();
    assert_eq!(outcomes, [json!("failed"), json!("done")]);
    assert_eq!(home.events("conversation").len(), 1);
    engine.stop();
}

#[test]
fn a_conversation_archived_opened_again_in_discord_and_archived_again_is_claimed_and_settled_twice()
{
    let home = held(&[OPENED, CONVERSATION]);
    let engine = home.serve(&[]);
    let (door, mut jobs) = engine.door();
    for _ in 0..2 {
        let caller = archive(engine.client(), "500");
        let job = job_of(&door, &mut jobs, DoorJobKind::ConversationArchive);
        door.door_result(&job.id, &answer(&json!({"already": false})))
            .expect("the archive's answer is taken");
        let answered = caller.join().expect("the caller ends").expect("archived");
        assert!(!answered.already);
    }
    let lines = effect_lines(&home, "conversation-archive");
    let shown: Vec<(Value, Value, Value, Value)> = lines
        .iter()
        .map(|line| {
            (
                line["event"].clone(),
                line["task"].clone(),
                line["target"].clone(),
                line["outcome"].clone(),
            )
        })
        .collect();
    let claimed = (
        json!("effect-claimed"),
        json!("team"),
        json!("500"),
        Value::Null,
    );
    let done = (
        json!("effect-settled"),
        json!("team"),
        json!("500"),
        json!("done"),
    );
    assert_eq!(shown, [claimed.clone(), done.clone(), claimed, done]);
    assert_eq!(lines[0]["key"], lines[1]["key"]);
    assert_eq!(lines[2]["key"], lines[3]["key"]);
    assert_ne!(lines[0]["key"], lines[2]["key"]);
    for line in &lines {
        assert!(
            line["key"]
                .as_str()
                .is_some_and(|key| key.starts_with("archive-")),
            "{line}"
        );
    }
    engine.stop();
}

#[test]
fn an_archiving_is_claimed_before_its_door_job_so_one_cut_off_after_it_is_settled_as_interrupted_with_no_notice()
 {
    let home = held(&[OPENED, CONVERSATION]);
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = archive(home.program().client(), "500");
    job_of(&door, &mut jobs, DoorJobKind::ConversationArchive);
    killed_with(&home, &mut service);
    let _cut = caller.join().expect("the caller ends");
    let claimed = home.effects().remove(0);
    assert_eq!(
        (
            &claimed["event"],
            &claimed["task"],
            &claimed["effect"],
            &claimed["target"]
        ),
        (
            &json!("effect-claimed"),
            &json!("team"),
            &json!("conversation-archive"),
            &json!("500")
        )
    );
    assert!(
        claimed["key"]
            .as_str()
            .is_some_and(|key| key.starts_with("archive-")),
        "{claimed}"
    );

    let again = home.program().serve();
    assert!(
        seen(SETTLED_WAIT, || !settled(&home, "conversation-archive")
            .is_empty()),
        "{}",
        home.text()
    );
    let settles = settled(&home, "conversation-archive");
    assert_eq!(
        (
            &settles[0]["key"],
            &settles[0]["outcome"],
            &settles[0]["detail"]
        ),
        (
            &claimed["key"],
            &json!("failed"),
            &json!(ARCHIVE_INTERRUPTED)
        )
    );
    assert_eq!(notices(&home), Vec::<Value>::new());
    assert_eq!(again.stop().code(), Some(0));
}

#[test]
fn a_retract_cut_off_after_its_act_is_logged_as_retracted_by_its_retry() {
    let home = held(&[OPENED, INTERVIEW, IMAGE]);
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = retract(home.program().client(), "901");
    job_of(&door, &mut jobs, DoorJobKind::Retract);
    killed_with(&home, &mut service);
    let _cut = caller.join().expect("the caller ends");

    let again = home.program().serve();
    let (door, mut jobs) = home.program().door();
    assert!(
        seen(SETTLED_WAIT, || !settled(&home, "attachment-retract")
            .is_empty()),
        "{}",
        home.text()
    );
    assert_eq!(
        settled(&home, "attachment-retract")[0]["detail"],
        json!(RETRACT_INTERRUPTED)
    );
    let caller = retract(home.program().client(), "901");
    let job = job_of(&door, &mut jobs, DoorJobKind::Retract);
    door.door_result(
        &job.id,
        &failed("not-found", "Unknown Message; nothing was retracted"),
    )
    .expect("the door's answer is taken");
    let answered = caller.join().expect("the caller ends").expect("retracted");
    assert_eq!(answered.retracted.as_deref(), Some("901"));
    let lines = home.lines();
    let last = &lines[lines.len() - 2..];
    assert_eq!(
        (
            &last[0]["key"],
            &last[0]["target"],
            &last[0]["outcome"],
            &last[1]["event"],
            &last[1]["message"]
        ),
        (
            &json!("retract-901"),
            &json!("800"),
            &json!("done"),
            &json!("attachment-retracted"),
            &json!({"door": "discord", "id": "901"})
        ),
        "{}",
        home.text()
    );
    assert!(notices(&home).is_empty(), "{}", home.text());
    assert_eq!(again.stop().code(), Some(0));
}

#[test]
fn of_an_interrupted_opening_archiving_and_retract_only_the_opening_opens_a_notice() {
    let home = held(&[OPENED, INTERVIEW, IMAGE]);
    for (effect, target, key) in [
        ("conversation-archive", "800", "archive-0a1b2c3d"),
        ("attachment-retract", "800", "retract-901"),
        ("conversation-open", "assistant", "open-assistant-0a1b2c3d"),
    ] {
        home.append_outside(
            &json!({"ts": "2026-12-07T10:01:00Z", "task": "team", "event": "effect-claimed",
                "effect": effect, "target": target, "key": key})
            .to_string(),
        );
    }
    let engine = home.serve(&[Background::OwnNotices]);
    let (door, mut jobs) = engine.door();
    let notice = job_of(&door, &mut jobs, DoorJobKind::Post);
    let details: Vec<(Value, Value)> = home
        .events("effect-settled")
        .into_iter()
        .map(|line| (line["effect"].clone(), line["detail"].clone()))
        .collect();
    assert_eq!(
        details,
        [
            (json!("conversation-archive"), json!(ARCHIVE_INTERRUPTED)),
            (json!("attachment-retract"), json!(RETRACT_INTERRUPTED)),
            (json!("conversation-open"), json!(OPEN_INTERRUPTED)),
        ]
    );
    let opened = notices(&home);
    assert_eq!(opened.len(), 1, "{}", home.text());
    assert_eq!(opened[0]["key"], json!("assistant/open-assistant-0a1b2c3d"));
    assert!(
        opened[0]["text"]
            .as_str()
            .is_some_and(|text| text.contains("#assistant")),
        "{}",
        opened[0]
    );
    door.door_result(&notice.id, &answer(&posted("601")))
        .expect("the notice's post is taken");
    engine.stop();
}

#[test]
fn during_a_drain_an_opening_is_refused_as_teamd_not_running_and_logs_nothing() {
    let home = held(&[OPENED, CONVERSATION]);
    let mut service = home.program().serve();
    let (door, mut jobs) = home.program().door();
    let caller = post(&home, home.program().client());
    let job = job_of(&door, &mut jobs, DoorJobKind::Post);
    service.signal("TERM");
    assert!(
        seen(SETTLED_WAIT, || home.program().log().contains("SIGTERM")),
        "{}",
        home.program().log()
    );

    let before = home.text();
    let refused = home
        .program()
        .client()
        .conversation_open(&opening(ConversationKind::Assistant, None))
        .expect_err("an opening during a drain is refused");
    assert_eq!(
        (refused.class(), refused.exit_code()),
        (Class::Unavailable, 75),
        "{refused}"
    );
    assert!(
        refused.to_string().starts_with("teamd is not running"),
        "{refused}"
    );
    assert_eq!(home.text(), before);

    door.door_result(&job.id, &answer(&posted("601")))
        .expect("the post's result is taken");
    caller.join().expect("the caller ends").expect("the post");
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
}

#[test]
fn a_fenced_machine_opens_no_conversation_of_any_kind_and_makes_no_door_job() {
    let home = held(&[OPENED]);
    home.fence("2026-12-07T09:00:00Z");
    let engine = home.serve(&[]);
    let (door, mut jobs) = engine.door();
    let before = home.text();
    for (kind, task, says) in [
        (
            ConversationKind::Task,
            Some("T1"),
            "posts nothing to Discord; the coordinator on the holder answers there.",
        ),
        (
            ConversationKind::Assistant,
            None,
            "posts nothing to Discord; the assistant on the holder answers #assistant.",
        ),
        (
            ConversationKind::Interview,
            Some("T1"),
            "opens no interview thread; the coordinator on the holder does.",
        ),
    ] {
        let refused = open(engine.client(), opening(kind, task))
            .join()
            .expect("the caller ends")
            .expect_err("a fenced machine opens nothing");
        assert_eq!(refused.class(), Class::Refused, "{kind:?}: {refused}");
        assert!(refused.to_string().ends_with(says), "{kind:?}: {refused}");
        no_job_within(&door, &mut jobs, QUIET);
    }
    assert_eq!(home.text(), before);
    engine.stop();
}
