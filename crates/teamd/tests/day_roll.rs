#![cfg(test)]

mod support;

use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use support::{Layout, Served};
use team_api::client::{Client, ClientError, Next};
use team_api::door::{
    ConversationArchiveAnswer, ConversationOpenAnswer, DoorFailure, DoorFailureClass, DoorWork,
    PostAnswer, result,
};
use team_api::wire::{
    DayAddRequest, DayAnswer, DayDateRequest, DayNumberRequest, DoorJob, DoorJobResult, StreamFrame,
};
use team_clock::{Clock, FakeClock, SystemClock, Timestamp};
use team_core::door_post;
use team_core::items::todos;
use team_core::sessions::Listed;
use team_harness::listing::SessionListing;
use team_model::error::Class;
use team_model::ids::{DoorKind, DoorRef};
use team_platform::Platform;
use teamd::background::{Asked, Background};
use teamd::{day_roll, doors};

const SAT: &str = "2026-12-05";
const MON: &str = "2026-12-07";
const TUE: &str = "2026-12-08";
const WED: &str = "2026-12-09";
const THU: &str = "2026-12-10";

const HERE: &str = "here";
const DENTIST: &str = "Call the dentist";
const PASSPORT: &str = "Renew the passport";
const TICKETS: &str = "Book the tickets";
const OVERLAP: Duration = Duration::from_millis(300);
const DOWN: &str = "Discord is down";

fn at(day: &str, time: &str) -> String {
    format!("{day}T{time}:00Z")
}

fn head_of(day: &str) -> String {
    format!("{}00000000001", day.replace('-', ""))
}

fn new_head(n: u64) -> String {
    format!("17{n:017}")
}

fn item(stem: &str) -> String {
    format!("todo/20261201T000000Z-{stem:0>6}")
}

fn discord(id: &str) -> Value {
    json!({"door": "discord", "id": id})
}

fn line(event: &str, mut fields: Value) -> Value {
    let line = fields.as_object_mut().expect("fields");
    line.insert("ts".to_owned(), json!(at(MON, "00:00")));
    line.insert("task".to_owned(), json!("team"));
    line.insert("event".to_owned(), json!(event));
    fields
}

fn opened(stem: &str, text: &str, since: &str) -> Value {
    line(
        "item-opened",
        json!({"item": item(stem), "kind": "todo", "owes": "daniel", "waits": "daniel",
            "text": text, "since": since}),
    )
}

fn surfaced(stem: &str, number: u64, message: &str) -> Value {
    line(
        "item-surfaced",
        json!({"item": item(stem), "place": "assistant", "messages": [discord(message)],
            "number": number}),
    )
}

fn closed(stem: &str) -> Value {
    line("item-closed", json!({"item": item(stem), "reason": "done"}))
}

fn claimed(effect: &str, target: &str, key: &str) -> Value {
    line(
        "effect-claimed",
        json!({"effect": effect, "target": target, "key": key}),
    )
}

fn settled(effect: &str, target: &str, key: &str, message: &str) -> Value {
    line(
        "effect-settled",
        json!({"effect": effect, "target": target, "key": key, "outcome": "done",
            "messages": [discord(message)]}),
    )
}

fn post_claim(day: &str) -> Value {
    claimed("door-post", "assistant", &format!("day-post/{day}"))
}

fn open_claim(day: &str) -> Value {
    claimed(
        "conversation-open",
        "assistant",
        &format!("day-thread/{day}"),
    )
}

fn posted(day: &str) -> [Value; 2] {
    [
        post_claim(day),
        settled(
            "door-post",
            "assistant",
            &format!("day-post/{day}"),
            &head_of(day),
        ),
    ]
}

fn threaded(day: &str) -> [Value; 2] {
    let key = format!("day-thread/{day}");
    [
        open_claim(day),
        line(
            "effect-settled",
            json!({"effect": "conversation-open", "target": "assistant", "key": key,
                "outcome": "done"}),
        ),
    ]
}

fn archived(day: &str) -> [Value; 2] {
    let (target, key) = (head_of(day), format!("day-archive/{day}"));
    [
        claimed("conversation-archive", &target, &key),
        line(
            "effect-settled",
            json!({"effect": "conversation-archive", "target": target, "key": key,
                "outcome": "done"}),
        ),
    ]
}

fn listed_on_monday(rows: &[(&str, &str, &str)]) -> Vec<Value> {
    let head = head_of(MON);
    let mut lines: Vec<Value> = rows
        .iter()
        .map(|(stem, text, since)| opened(stem, text, since))
        .collect();
    lines.extend(posted(MON));
    lines.extend(
        rows.iter()
            .zip(1..)
            .map(|((stem, _, _), number)| surfaced(stem, number, &head)),
    );
    lines.extend(threaded(MON));
    lines
}

fn monday() -> Vec<Value> {
    listed_on_monday(&[("a1", DENTIST, SAT), ("b2", PASSPORT, MON)])
}

fn monday_and(more: impl IntoIterator<Item = Value>) -> Vec<Value> {
    let mut lines = monday();
    lines.extend(more);
    lines
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Job {
    Post(String),
    Open(String, String),
    Archive(String),
}

fn archive_of(day: &str) -> Job {
    Job::Archive(head_of(day))
}

fn open_of(name: &str, head: &str) -> Job {
    Job::Open(format!("Day: {name}"), head.to_owned())
}

#[derive(Default)]
struct Script {
    jobs: Vec<Job>,
    posts: u64,
    post: Option<DoorFailureClass>,
    open: Option<DoorFailureClass>,
    archive: Option<DoorFailureClass>,
    already: bool,
    words: HashMap<String, String>,
}

fn failure(class: DoorFailureClass) -> DoorFailure {
    DoorFailure::new(class, DOWN)
}

impl Script {
    fn answer(&mut self, work: &DoorWork) -> DoorJobResult {
        match work {
            DoorWork::ReadSource(job) => {
                let id = job.message.id().to_owned();
                let created = self.words.get(&id).expect("a message the test sent");
                result(
                    &json!({"read": "found", "from_owner": true, "author": "daniel (111)",
                    "place": {"conversation": discord("900"), "role": "assistant"},
                    "created": created, "edited": false, "content": "a to-do"}),
                )
            }
            DoorWork::Post(job) => {
                self.jobs.push(Job::Post(job.text.clone()));
                let failed = self.post.map(failure);
                let mut messages = Vec::new();
                if failed.is_none() {
                    let head = job.text.starts_with("**Day: ");
                    self.posts += u64::from(head);
                    let id = if head {
                        new_head(self.posts)
                    } else {
                        "800".to_owned()
                    };
                    messages.push(DoorRef::discord(&id).expect("an id"));
                }
                result(&PostAnswer {
                    messages,
                    attachments: Vec::new(),
                    failure: failed,
                    sectioned: false,
                })
            }
            DoorWork::ConversationOpen(job) => {
                let from = job.from_message.clone().expect("a thread of a post");
                self.jobs
                    .push(Job::Open(job.name.clone(), from.id().to_owned()));
                let failed = self.open.map(failure);
                result(&ConversationOpenAnswer {
                    conversation: failed.is_none().then_some(from),
                    failure: failed,
                })
            }
            DoorWork::ConversationArchive(job) => {
                self.jobs
                    .push(Job::Archive(job.conversation.id().to_owned()));
                result(&ConversationArchiveAnswer {
                    already: self.already,
                    failure: self.archive.map(failure),
                })
            }
            other @ (DoorWork::Edit(_) | DoorWork::Retract(_)) => {
                panic!("the day's rule sends no {other:?}")
            }
        }
    }
}

fn locked(script: &Mutex<Script>) -> MutexGuard<'_, Script> {
    script.lock().expect("the script")
}

#[derive(Default)]
struct Setup {
    assistant: bool,
    holder: Option<&'static str>,
    zone: Option<&'static str>,
    asked: Option<Asked>,
}

struct Town {
    served: Served,
    clock: Arc<FakeClock>,
    script: Arc<Mutex<Script>>,
    runtime: tokio::runtime::Runtime,
    stop: Arc<AtomicBool>,
    held: Arc<AtomicBool>,
    door: Option<JoinHandle<()>>,
}

impl Drop for Town {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(door) = self.door.take() {
            let ended = door.join();
            if !thread::panicking() {
                ended.expect("the fake door ran");
            }
        }
    }
}

fn hold(platform: &dyn Platform, holder: &str) {
    let state = platform.state_dir();
    fs::create_dir_all(&state).expect("the state directory");
    let holder = if holder == HERE {
        platform.machine().expect("this machine's name")
    } else {
        holder.to_owned()
    };
    let since = format!("{:.0}", SystemClock.now());
    fs::write(
        state.join("probe.json"),
        json!({"checked_at": since, "reachable": true, "tip": null, "lease": null}).to_string(),
    )
    .expect("the lease watch's probe");
    fs::write(
        state.join("lease.json"),
        json!({"commit": "c0ffee", "holder": holder, "epoch": 1, "state": "held",
            "taken_at": since, "written_at": since})
        .to_string(),
    )
    .expect("the lease record");
}

fn assistant() -> Listed {
    let listing = SessionListing::from_value(&json!(
        {"id": "aaaa1111", "name": "assistant", "state": "working",
            "sessionId": "11111111-1111-4111-8111-111111111111", "pid": std::process::id()}
    ))
    .expect("a listing");
    Listed {
        listing,
        transcript: None,
    }
}

fn set_zone(home: &Path, zone: &str) {
    fs::write(
        home.join("zone.json"),
        json!({"zone": zone, "machines": {}}).to_string(),
    )
    .expect("Daniel's zone");
}

fn wait_for(what: &str, done: impl Fn() -> bool) {
    let limit = Instant::now() + Duration::from_secs(30);
    while !done() {
        assert!(Instant::now() < limit, "{what} never came");
        thread::sleep(Duration::from_millis(5));
    }
}

fn time(text: &str) -> Timestamp {
    text.parse().expect("a time")
}

impl Town {
    fn new(lines: &[Value], now: &str) -> Town {
        Town::set_up(lines, now, &Setup::default())
    }

    fn with_assistant(lines: &[Value], now: &str) -> Town {
        let setup = Setup {
            assistant: true,
            ..Setup::default()
        };
        Town::set_up(lines, now, &setup)
    }

    fn set_up(lines: &[Value], now: &str, setup: &Setup) -> Town {
        let text: String = lines.iter().map(|line| format!("{line}\n")).collect();
        let layout = Layout::new(Some(std::process::id())).ledger(&text);
        symlink(
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib"),
            layout.code.join("bin/lib"),
        )
        .expect("the scanner");
        let config = layout.platform.config_dir();
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), "box-1\n").expect("the machine is named");
        fs::write(config.join("home"), format!("{}\n", layout.home.display()))
            .expect("the team home is named");
        hold(layout.platform.as_ref(), setup.holder.unwrap_or(HERE));
        if let Some(zone) = setup.zone {
            set_zone(&layout.home, zone);
        }
        let clock = Arc::new(FakeClock::new(time(now)));
        let mut parts = layout.parts();
        parts.clock = Arc::clone(&clock) as _;
        if setup.assistant {
            parts.observe = Arc::new(|| Ok(vec![assistant()]));
        }
        if let Some(asked) = &setup.asked {
            parts.asked = asked.clone();
        }
        let served = layout.serve(parts);
        let platform = Arc::clone(served.platform());
        doors::write_token(platform.as_ref(), DoorKind::Discord, false)
            .expect("the token is written");
        assert!(served.shared.doors.reload(platform.as_ref()).is_empty());
        let token = fs::read_to_string(doors::token_path(platform.as_ref(), DoorKind::Discord))
            .expect("the token reads");
        let door = Client::connect_as_door(&platform.runtime_dir(), served.home(), token.trim())
            .expect("the door connects");
        let script = Arc::new(Mutex::new(Script::default()));
        let stop = Arc::new(AtomicBool::new(false));
        let held = Arc::new(AtomicBool::new(false));
        let door = {
            let (script, stop) = (Arc::clone(&script), Arc::clone(&stop));
            let held = Arc::clone(&held);
            thread::spawn(move || {
                let mut events = door.events(None).expect("the job stream");
                while !stop.load(Ordering::SeqCst) {
                    match door.next_within(&mut events, Duration::from_millis(20)) {
                        Ok(Next::Frame(StreamFrame::Job { data })) => {
                            let DoorJob { id, work, .. } = data;
                            let answer = locked(&script).answer(&work);
                            while held.load(Ordering::SeqCst) && !stop.load(Ordering::SeqCst) {
                                thread::sleep(Duration::from_millis(5));
                            }
                            door.door_result(&id, &answer).expect("teamd takes it");
                        }
                        Ok(Next::Ended) | Err(_) => break,
                        Ok(_) => {}
                    }
                }
            })
        };
        wait_for("the door's stream", || {
            served.shared.doors.connected(DoorKind::Discord)
        });
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("a runtime");
        Town {
            served,
            clock,
            script,
            runtime,
            stop,
            held,
            door: Some(door),
        }
    }

    fn script(&self) -> MutexGuard<'_, Script> {
        locked(&self.script)
    }

    fn jobs(&self) -> Vec<Job> {
        self.script()
            .jobs
            .iter()
            .filter(|job| !matches!(job, Job::Post(text) if !text.starts_with("**Day: ")))
            .cloned()
            .collect()
    }

    fn heads(&self) -> Vec<String> {
        self.jobs()
            .into_iter()
            .filter_map(|job| match job {
                Job::Post(text) => Some(text),
                Job::Open(..) | Job::Archive(_) => None,
            })
            .collect()
    }

    fn says(&self, message: &str, created: &str) {
        self.script()
            .words
            .insert(message.to_owned(), created.to_owned());
    }

    fn hold_door(&self) {
        self.held.store(true, Ordering::SeqCst);
    }

    fn release_door(&self) {
        self.held.store(false, Ordering::SeqCst);
    }

    fn set(&self, now: &str) {
        self.clock.set(time(now));
    }

    fn beat(&self) {
        let log = self.served.log.clone();
        let logging = tracing_subscriber::fmt()
            .with_ansi(false)
            .with_writer(move || log.clone())
            .finish();
        tracing::subscriber::with_default(logging, || {
            self.runtime
                .block_on(day_roll::beat(Arc::clone(&self.served.shared)));
        });
    }

    fn events(&self) -> Vec<Value> {
        fs::read_to_string(self.served.home().join("ledger.jsonl"))
            .expect("the ledger")
            .lines()
            .map(|line| {
                let mut event: Value = serde_json::from_str(line).expect("a ledger line");
                let fields = event.as_object_mut().expect("an object");
                for noise in ["ts", "v", "prev", "writer", "machine"] {
                    fields.remove(noise);
                }
                event
            })
            .collect()
    }

    fn todos_opened(&self) -> usize {
        self.events()
            .iter()
            .filter(|line| line["event"] == "item-opened")
            .filter(|line| {
                line["item"]
                    .as_str()
                    .is_some_and(|item| item.starts_with("todo/"))
            })
            .count()
    }

    fn count(&self, event: &str) -> usize {
        self.events()
            .iter()
            .filter(|line| line["event"] == event)
            .count()
    }

    fn settles(&self, key: &str) -> Vec<(String, Option<String>)> {
        self.events()
            .iter()
            .filter(|line| line["event"] == "effect-settled" && line["key"] == key)
            .map(|line| {
                (
                    line["outcome"].as_str().expect("an outcome").to_owned(),
                    line["detail"].as_str().map(str::to_owned),
                )
            })
            .collect()
    }

    fn done_once(&self, key: &str) {
        let done = self
            .settles(key)
            .iter()
            .filter(|(outcome, _)| outcome == "done")
            .count();
        assert_eq!(done, 1, "{key}: {:?}", self.settles(key));
    }

    fn client(&self) -> Client {
        self.served.client()
    }

    fn list(&self) -> DayAnswer {
        self.client().day_list().expect("the list")
    }

    fn add(&self, text: &str, from: Option<&str>) -> Result<DayAnswer, ClientError> {
        self.client().day_add(&DayAddRequest {
            text: text.to_owned(),
            item: None,
            from: from.map(str::to_owned),
        })
    }

    fn keep(&self, n: u64, from: Option<&str>) -> Result<DayAnswer, ClientError> {
        self.client().day_keep(&DayNumberRequest {
            n,
            from: from.map(str::to_owned),
        })
    }

    fn date(&self, n: u64, date: &str, from: Option<&str>) -> Result<DayAnswer, ClientError> {
        self.client().day_date(&DayDateRequest {
            n,
            date: date.to_owned(),
            from: from.map(str::to_owned),
        })
    }

    fn done(&self, n: u64, from: Option<&str>) -> Result<DayAnswer, ClientError> {
        self.client().day_done(&DayNumberRequest {
            n,
            from: from.map(str::to_owned),
        })
    }
}

fn rows(answer: &DayAnswer) -> Vec<(u64, &str, i64, bool)> {
    answer
        .todos
        .iter()
        .map(|todo| (todo.number, todo.text.as_str(), todo.count, todo.asked))
        .collect()
}

fn not_done(answer: &DayAnswer) -> Vec<String> {
    answer
        .not_done
        .iter()
        .map(|step| format!("{}: {}", step.step, step.reason))
        .collect()
}

fn refused(result: Result<DayAnswer, ClientError>) -> String {
    match result {
        Err(ClientError::Answered {
            class,
            reason,
            message,
        }) => {
            assert_eq!(
                (class, reason.as_str()),
                (Class::Unavailable, "day_not_posted"),
                "{message}"
            );
            message
        }
        other => panic!("not refused for the day's post: {other:?}"),
    }
}

const TUESDAY: &str = "**Day: Tue 2026-12-08**\n1. Call the dentist (day 4)\n\
    2. Renew the passport (day 2)\n-# Open 3 days: 1. Keep, drop or a date?";

fn rolled_to_tuesday() -> Vec<Job> {
    vec![
        archive_of(MON),
        Job::Post(TUESDAY.to_owned()),
        open_of("Tue 2026-12-08", &new_head(1)),
    ]
}

#[test]
fn the_beat_after_midnight_archives_yesterdays_thread_and_posts_todays_list_once() {
    let town = Town::new(&monday(), &at(TUE, "00:01"));
    let before = town.events().len();

    town.beat();

    assert_eq!(town.jobs(), rolled_to_tuesday());
    let (old, head) = (head_of(MON), new_head(1));
    let archive = format!("day-archive/{MON}");
    let post = format!("day-post/{TUE}");
    let thread = format!("day-thread/{TUE}");
    assert_eq!(
        town.events()[before..],
        [
            json!({"task": "team", "event": "effect-claimed", "effect": "conversation-archive",
                "target": old, "key": archive}),
            json!({"task": "team", "event": "effect-settled", "effect": "conversation-archive",
                "target": old, "key": archive, "outcome": "done"}),
            json!({"task": "team", "event": "effect-claimed", "effect": "door-post",
                "target": "assistant", "key": post}),
            json!({"task": "team", "event": "effect-settled", "effect": "door-post",
                "target": "assistant", "key": post, "outcome": "done",
                "messages": [discord(&head)]}),
            json!({"task": "team", "event": "item-surfaced", "item": item("a1"),
                "place": "assistant", "messages": [discord(&head)], "number": 1}),
            json!({"task": "team", "event": "item-surfaced", "item": item("b2"),
                "place": "assistant", "messages": [discord(&head)], "number": 2}),
            json!({"task": "team", "event": "item-reminded", "item": item("a1"),
                "message": discord(&head)}),
            json!({"task": "team", "event": "effect-claimed", "effect": "conversation-open",
                "target": "assistant", "key": thread}),
            json!({"task": "team", "event": "effect-settled", "effect": "conversation-open",
                "target": "assistant", "key": thread, "outcome": "done"}),
        ]
    );

    let after = town.events();
    town.set(&at(TUE, "00:02"));
    town.beat();

    assert_eq!(town.jobs(), rolled_to_tuesday());
    assert_eq!(town.events(), after);
}

#[test]
fn a_to_do_asked_once_shows_asked_from_then_on_and_is_not_asked_again() {
    let town = Town::new(&monday(), &at(TUE, "00:01"));
    town.beat();

    let tuesday = town.list();
    assert_eq!(tuesday.day, TUE);
    assert_eq!(
        rows(&tuesday),
        [(1, DENTIST, 4, true), (2, PASSPORT, 2, false)]
    );
    assert_eq!(not_done(&tuesday), Vec::<String>::new());

    town.set(&at(WED, "00:01"));
    town.beat();

    assert_eq!(
        town.heads()[1],
        "**Day: Wed 2026-12-09**\n1. Call the dentist (day 5, asked)\n\
            2. Renew the passport (day 3)"
    );
    assert_eq!(
        rows(&town.list()),
        [(1, DENTIST, 5, true), (2, PASSPORT, 3, false)]
    );
    assert_eq!(town.count("item-reminded"), 1);
}

#[test]
fn a_beat_before_midnight_does_nothing() {
    let town = Town::new(&monday(), &at(MON, "23:59"));
    let before = town.events();

    town.beat();

    assert_eq!(town.jobs(), []);
    assert_eq!(town.events(), before);
}

#[test]
fn a_day_ending_with_nothing_open_archives_its_thread_and_posts_nothing() {
    let town = Town::new(&monday_and([closed("a1"), closed("b2")]), &at(TUE, "00:01"));

    town.beat();
    town.beat();

    assert_eq!(town.jobs(), [archive_of(MON)]);
}

#[test]
fn a_day_that_had_no_thread_archives_nothing() {
    let lines = [opened("a1", DENTIST, MON), closed("a1")];
    let town = Town::new(&lines, &at(TUE, "00:01"));
    let before = town.events();

    town.beat();

    assert_eq!(town.jobs(), []);
    assert_eq!(town.events(), before);
}

#[test]
fn a_machine_that_does_not_hold_the_lease_does_nothing() {
    let setup = Setup {
        holder: Some("box-2"),
        ..Setup::default()
    };
    let town = Town::set_up(&monday(), &at(TUE, "00:01"), &setup);
    let before = town.events();

    town.beat();

    assert_eq!(town.jobs(), []);
    assert_eq!(town.events(), before);
}

#[test]
fn a_roll_two_days_late_posts_once() {
    let town = Town::new(&monday(), &at(WED, "08:00"));

    town.beat();
    town.beat();

    let jobs = town.jobs();
    assert_eq!(jobs.len(), 3, "{jobs:?}");
    assert_eq!(jobs[0], archive_of(MON));
    assert!(town.heads()[0].starts_with("**Day: Wed 2026-12-09**"));
    assert_eq!(jobs[2], open_of("Wed 2026-12-09", &new_head(1)));
}

#[test]
fn a_roll_stopped_after_each_step_is_finished_by_the_next_beat() {
    let archive_done = monday_and(archived(MON));
    let head_surfaced = |lines: &mut Vec<Value>| {
        lines.extend(posted(TUE));
        lines.push(surfaced("a1", 1, &head_of(TUE)));
        lines.push(surfaced("b2", 2, &head_of(TUE)));
    };
    let mut claim_left = archive_done.clone();
    claim_left.push(post_claim(TUE));
    let mut post_done = archive_done.clone();
    head_surfaced(&mut post_done);
    let mut thread_done = post_done.clone();
    thread_done.extend(threaded(TUE));

    let whole = |head: &str| {
        vec![
            Job::Post(TUESDAY.to_owned()),
            open_of("Tue 2026-12-08", head),
        ]
    };
    for (stopped_after, lines, expected) in [
        ("the archive", archive_done, whole(&new_head(1))),
        ("the post's claim", claim_left, whole(&new_head(1))),
        (
            "the post's settle",
            post_done,
            vec![open_of("Tue 2026-12-08", &head_of(TUE))],
        ),
        ("the thread", thread_done, Vec::new()),
    ] {
        let town = Town::new(&lines, &at(TUE, "00:05"));

        town.beat();
        town.beat();

        assert_eq!(town.jobs(), expected, "stopped after {stopped_after}");
        town.done_once(&format!("day-post/{TUE}"));
    }
}

#[test]
fn a_failed_post_is_posted_at_the_next_beat() {
    let town = Town::new(&monday(), &at(TUE, "00:01"));
    town.script().post = Some(DoorFailureClass::Unavailable);

    town.beat();

    assert_eq!(
        town.jobs(),
        [archive_of(MON), Job::Post(TUESDAY.to_owned())]
    );
    assert_eq!(town.count("item-surfaced"), 2);
    town.script().post = None;
    town.set(&at(TUE, "00:02"));
    town.beat();

    assert_eq!(
        town.jobs()[2..],
        [
            Job::Post(TUESDAY.to_owned()),
            open_of("Tue 2026-12-08", &new_head(1))
        ]
    );
    town.done_once(&format!("day-post/{TUE}"));
    assert_eq!(town.count("item-reminded"), 1);
}

#[test]
fn a_claim_left_open_waits_for_the_reconciler() {
    let town = Town::new(&monday_and(archived(MON)), &at(TUE, "00:05"));
    let mut ledger = fs::OpenOptions::new()
        .append(true)
        .open(town.served.home().join("ledger.jsonl"))
        .expect("the ledger");
    writeln!(ledger, "{}", post_claim(TUE)).expect("another writer's claim");
    let before = town.events();

    town.beat();
    town.beat();

    assert_eq!(town.jobs(), []);
    assert_eq!(town.events(), before);
}

#[test]
fn an_open_interrupted_after_the_thread_was_made_is_opened_again_at_the_next_beat() {
    let mut lines = monday_and(archived(MON));
    lines.extend(posted(TUE));
    lines.push(open_claim(TUE));
    let town = Town::new(&lines, &at(TUE, "00:05"));

    town.beat();
    town.beat();

    assert_eq!(town.jobs(), [open_of("Tue 2026-12-08", &head_of(TUE))]);
    let settles = town.settles(&format!("day-thread/{TUE}"));
    assert_eq!(
        settles,
        [
            (
                "failed".to_owned(),
                Some(team_core::door_act::OPEN_INTERRUPTED.to_owned())
            ),
            ("done".to_owned(), None)
        ]
    );
    assert_eq!(town.list().thread, Some(head_of(TUE)));
}

#[test]
fn the_first_add_of_a_day_posts_one_head_and_opens_one_thread_and_a_second_posts_none() {
    let town = Town::new(&[], &at(MON, "10:00"));

    let first = town.add(DENTIST, None).expect("added");

    let expected = [
        Job::Post("**Day: Mon 2026-12-07**\n1. Call the dentist (day 1)".to_owned()),
        open_of("Mon 2026-12-07", &new_head(1)),
    ];
    assert_eq!(town.jobs(), expected);
    assert_eq!(rows(&first), [(1, DENTIST, 1, false)]);
    assert_eq!(first.thread, Some(new_head(1)));
    assert_eq!(not_done(&first), Vec::<String>::new());

    let second = town.add(PASSPORT, None).expect("added");

    assert_eq!(town.jobs(), expected);
    assert_eq!(
        rows(&second),
        [(1, DENTIST, 1, false), (2, PASSPORT, 1, false)]
    );
    assert_eq!(town.count("item-opened"), 2);
}

#[test]
fn two_first_adds_at_once_post_one_head() {
    let town = Town::new(&[], &at(MON, "10:00"));
    town.hold_door();

    thread::scope(|scope| {
        let add = |text: &'static str| {
            let client = town.client();
            scope.spawn(move || {
                client.day_add(&DayAddRequest {
                    text: text.to_owned(),
                    item: None,
                    from: None,
                })
            })
        };
        let first = add(DENTIST);
        wait_for("the head post", || !town.heads().is_empty());
        let second = add(PASSPORT);
        thread::sleep(OVERLAP);
        assert!(!second.is_finished(), "the second add waits for the first");
        town.release_door();
        for add in [first, second] {
            add.join().expect("an add ran").expect("added");
        }
    });

    let jobs = town.jobs();
    assert_eq!(jobs.len(), 2, "{jobs:?}");
    assert_eq!(town.heads().len(), 1);
    let numbers: Vec<u64> = town.list().todos.iter().map(|todo| todo.number).collect();
    assert_eq!(numbers, [1, 2]);
}

#[test]
fn a_first_add_whose_head_post_fails_logs_its_to_do_once_and_leaves_one_head() {
    let word = "9000000000000001";
    let town = Town::with_assistant(&[], &at(MON, "10:00"));
    town.says(word, &at(MON, "09:59"));
    town.script().post = Some(DoorFailureClass::Unavailable);

    let message = refused(town.add(DENTIST, Some(word)));

    assert_eq!(
        message,
        "added \"Call the dentist\", but the day's list could not be posted: \
            Discord is down; the next beat posts it"
    );
    assert_eq!(town.count("item-opened"), 1);
    assert_eq!(town.count("item-surfaced"), 0);
    assert_eq!(refused(town.add("Ring the dentist", Some(word))), message);
    assert_eq!(town.count("item-opened"), 1);

    town.script().post = None;
    let retried = town.add(DENTIST, Some(word)).expect("the retry answers");

    assert_eq!(rows(&retried), [(1, DENTIST, 1, false)]);
    assert_eq!(town.count("item-opened"), 1);
    town.beat();
    assert_eq!(town.heads().len(), 3, "two failed ones and the posted one");
    town.done_once(&format!("day-post/{MON}"));
    town.done_once(&format!("day-thread/{MON}"));
}

#[test]
fn a_retried_done_while_the_head_post_fails_answers_from_its_logged_line() {
    let word = "9000000000000001";
    let town = Town::with_assistant(&monday(), &at(MON, "10:00"));
    town.says(word, &at(MON, "09:59"));
    town.done(1, Some(word)).expect("done");

    town.set(&at(TUE, "00:05"));
    town.script().post = Some(DoorFailureClass::Unavailable);
    let retried = town.done(1, Some(word)).expect("the retry answers");

    assert_eq!(retried.did.as_deref(), Some("done Call the dentist"));
    assert_eq!(town.count("item-closed"), 1);
}

#[test]
fn a_first_add_whose_thread_fails_answers_with_a_not_done_line() {
    let town = Town::new(&[], &at(MON, "10:00"));
    town.script().open = Some(DoorFailureClass::Unavailable);

    let added = town.add(DENTIST, None).expect("added");

    assert_eq!(rows(&added), [(1, DENTIST, 1, false)]);
    assert_eq!(not_done(&added), [format!("thread {MON}: {DOWN}")]);

    town.script().open = None;
    town.set(&at(MON, "11:00"));
    town.beat();

    assert_eq!(town.heads().len(), 1);
    assert_eq!(town.jobs().len(), 3);
    town.done_once(&format!("day-thread/{MON}"));
    assert_eq!(town.count("item-opened"), 1);
}

#[test]
fn a_first_add_stopped_after_each_step_is_finished_by_the_next_beat() {
    let logged = vec![opened("a1", DENTIST, MON)];
    let mut claim_left = logged.clone();
    claim_left.push(post_claim(MON));
    let mut post_done = logged.clone();
    post_done.extend(posted(MON));
    post_done.push(surfaced("a1", 1, &head_of(MON)));
    let mut open_left = post_done.clone();
    open_left.push(open_claim(MON));

    for (stopped_after, lines, posts) in [
        ("the post's claim", claim_left, 1),
        ("the post's settle", post_done, 0),
        ("the open's claim", open_left, 0),
    ] {
        let town = Town::new(&lines, &at(MON, "10:00"));

        town.beat();
        town.beat();

        assert_eq!(town.heads().len(), posts, "stopped after {stopped_after}");
        assert_eq!(
            town.jobs().len(),
            posts + 1,
            "stopped after {stopped_after}"
        );
        town.done_once(&format!("day-post/{MON}"));
        town.done_once(&format!("day-thread/{MON}"));
        assert_eq!(town.todos_opened(), 1);
    }
}

#[test]
fn a_zone_change_that_moves_the_date_back_rolls_nothing_until_the_date_passes_the_list() {
    let setup = Setup {
        assistant: true,
        zone: Some("Pacific/Auckland"),
        ..Setup::default()
    };
    let town = Town::set_up(&monday(), &at(TUE, "20:00"), &setup);
    town.beat();
    assert_eq!(town.jobs().len(), 3);
    assert!(town.heads()[0].starts_with("**Day: Wed 2026-12-09**"));

    let (added, closing) = ("9000000000000001", "9000000000000002");
    town.says(added, &at(TUE, "20:30"));
    town.says(closing, &at(TUE, "20:30"));
    set_zone(town.served.home(), "UTC");
    town.set(&at(TUE, "21:00"));
    town.beat();

    let answer = town.add(TICKETS, Some(added)).expect("added");
    assert_eq!(answer.day, WED);
    assert_eq!(answer.todos.last().map(|todo| todo.number), Some(3));
    let answer = town.done(2, Some(closing)).expect("closed");
    let texts: Vec<&str> = answer.todos.iter().map(|todo| todo.text.as_str()).collect();
    assert_eq!(texts, [DENTIST, TICKETS]);

    for now in [at(TUE, "23:59"), at(WED, "12:00")] {
        town.set(&now);
        town.beat();
        assert_eq!(town.jobs().len(), 3, "at {now}");
    }
    town.set(&at(THU, "00:01"));
    town.beat();
    town.beat();

    let jobs = town.jobs();
    assert_eq!(jobs.len(), 6, "{jobs:?}");
    assert_eq!(jobs[3], Job::Archive(new_head(1)));
    assert!(town.heads()[1].starts_with("**Day: Thu 2026-12-10**"));
}

#[test]
fn a_zone_written_between_beats_rolls_a_date_once() {
    let town = Town::new(&monday(), &at(MON, "20:00"));
    town.beat();
    assert_eq!(town.jobs(), []);

    set_zone(town.served.home(), "Asia/Taipei");
    town.beat();
    town.beat();
    assert_eq!(town.jobs(), rolled_to_tuesday());

    for zone in ["UTC", "Asia/Taipei"] {
        set_zone(town.served.home(), zone);
        town.beat();
    }
    assert_eq!(town.jobs(), rolled_to_tuesday());
}

#[test]
fn a_beat_and_an_add_together_after_midnight_roll_once() {
    let town = Town::new(&monday(), &at(TUE, "00:01"));
    town.hold_door();

    thread::scope(|scope| {
        let client = town.client();
        let add = scope.spawn(move || {
            client.day_add(&DayAddRequest {
                text: TICKETS.to_owned(),
                item: None,
                from: None,
            })
        });
        wait_for("the archive", || !town.jobs().is_empty());
        let beat = scope.spawn(|| town.beat());
        thread::sleep(OVERLAP);
        assert!(!beat.is_finished(), "the beat waits for the add");
        town.release_door();
        beat.join().expect("the beat ran");
        add.join().expect("the add ran").expect("added");
    });

    assert_eq!(town.jobs(), rolled_to_tuesday());
    assert_eq!(
        rows(&town.list()),
        [
            (1, DENTIST, 4, true),
            (2, PASSPORT, 2, false),
            (3, TICKETS, 1, false)
        ]
    );
}

#[test]
fn team_day_with_no_beat_after_midnight_rolls_first() {
    let town = Town::new(&monday(), &at(TUE, "00:05"));

    let listed = town.list();

    assert_eq!(town.jobs(), rolled_to_tuesday());
    assert_eq!(listed.day, TUE);
}

#[test]
fn a_verb_that_midnight_overtakes_acts_on_the_day_its_rule_ran_for() {
    let town = Town::new(&monday(), &at(TUE, "23:59"));
    town.hold_door();

    thread::scope(|scope| {
        let client = town.client();
        let list = scope.spawn(move || client.day_list());
        wait_for("the archive", || !town.jobs().is_empty());
        town.set(&at(WED, "00:00"));
        town.release_door();
        let listed = list.join().expect("the list ran").expect("listed");
        assert_eq!(listed.day, TUE);
    });
}

#[test]
fn an_add_with_no_beat_after_midnight_rolls_first() {
    let town = Town::new(&monday(), &at(TUE, "00:05"));

    let added = town.add(TICKETS, None).expect("added");

    assert_eq!(town.jobs(), rolled_to_tuesday());
    assert_eq!(added.day, TUE);
    assert_eq!(
        rows(&added),
        [
            (1, DENTIST, 4, true),
            (2, PASSPORT, 2, false),
            (3, TICKETS, 1, false)
        ]
    );
    let after = town.events();
    town.beat();
    assert_eq!(town.events(), after);
    assert_eq!(town.jobs(), rolled_to_tuesday());
}

#[test]
fn a_done_sent_before_midnight_closes_the_number_of_yesterdays_list_after_the_roll() {
    let mut lines = listed_on_monday(&[
        ("a1", "Water the plants", MON),
        ("b2", PASSPORT, MON),
        ("c3", TICKETS, MON),
    ]);
    lines.push(closed("a1"));
    let word = "9000000000000001";
    let town = Town::with_assistant(&lines, &at(TUE, "00:05"));
    town.says(word, &at(MON, "23:59"));

    let answer = town.done(2, Some(word)).expect("closed");

    assert_eq!(
        town.heads(),
        ["**Day: Tue 2026-12-08**\n1. Renew the passport (day 2)\n\
            2. Book the tickets (day 2)"]
    );
    assert_eq!(town.jobs().len(), 3);
    assert_eq!(rows(&answer), [(2, TICKETS, 2, false)]);
    assert_eq!(answer.done, [PASSPORT]);
    town.beat();
    assert_eq!(town.jobs().len(), 3);
}

#[test]
fn a_date_to_tomorrow_retried_on_that_day_answers_as_it_did_first() {
    let word = "9000000000000001";
    let town = Town::with_assistant(&monday(), &at(MON, "23:59"));
    town.says(word, &at(MON, "23:58"));
    let first = town.date(2, TUE, Some(word)).expect("put off");

    town.set(&at(TUE, "00:01"));
    let retried = town.date(2, TUE, Some(word)).expect("the retry answers");

    assert_eq!(retried.did, first.did);
    assert_eq!(town.count("item-opened"), 3);
    assert_eq!(town.count("item-closed"), 1);
}

#[test]
fn an_add_sent_again_after_the_day_ended_prints_its_number_on_the_new_list() {
    let added = "9000000000000001";
    let town = Town::with_assistant(&monday(), &at(MON, "23:57"));
    town.says(added, &at(MON, "23:55"));
    town.add(TICKETS, Some(added)).expect("added");

    town.set(&at(TUE, "00:05"));
    let retried = town.add(TICKETS, Some(added)).expect("the retry answers");

    assert_eq!(retried.did.as_deref(), Some("added 3. Book the tickets"));
}

type Act = fn(&Town, &str) -> Result<DayAnswer, ClientError>;

#[test]
fn an_add_sent_again_after_its_to_do_was_finished_or_dropped_and_the_day_ended_prints_no_number() {
    let added = "9000000000000001";
    let word = "9000000000000002";
    let acts: [Act; 2] = [
        |town, word| town.done(3, Some(word)),
        |town, word| {
            town.client().day_drop(&DayNumberRequest {
                n: 3,
                from: Some(word.to_owned()),
            })
        },
    ];
    for act in acts {
        let town = Town::with_assistant(&monday(), &at(MON, "23:57"));
        town.says(added, &at(MON, "23:55"));
        town.says(word, &at(MON, "23:58"));
        town.add(TICKETS, Some(added)).expect("added");
        town.set(&at(MON, "23:59"));
        act(&town, word).expect("acted on");
        town.set(&at(TUE, "00:05"));
        town.beat();

        let retried = town.add(TICKETS, Some(added)).expect("the retry answers");

        assert_eq!(retried.did.as_deref(), Some("added Book the tickets"));
    }
}

#[test]
fn an_add_sent_again_after_its_to_do_was_acted_on_on_the_new_list_prints_the_number_given_there() {
    let added = "9000000000000001";
    let word = "9000000000000002";
    let acts: [Act; 4] = [
        |town, word| town.done(3, Some(word)),
        |town, word| town.keep(3, Some(word)),
        |town, word| town.date(3, WED, Some(word)),
        |town, word| {
            town.client().day_drop(&DayNumberRequest {
                n: 3,
                from: Some(word.to_owned()),
            })
        },
    ];
    for act in acts {
        let town = Town::with_assistant(&monday(), &at(MON, "23:57"));
        town.says(added, &at(MON, "23:55"));
        town.add(TICKETS, Some(added)).expect("added");
        town.set(&at(TUE, "00:05"));
        town.beat();
        town.says(word, &at(TUE, "00:06"));
        town.set(&at(TUE, "00:07"));
        act(&town, word).expect("acted on");

        let retried = town.add(TICKETS, Some(added)).expect("the retry answers");

        assert_eq!(retried.did.as_deref(), Some("added 3. Book the tickets"));
    }
}

#[test]
fn an_add_sent_again_after_its_to_do_was_kept_and_the_day_ended_prints_no_number() {
    let added = "9000000000000001";
    let keep = "9000000000000002";
    let town = Town::with_assistant(&monday(), &at(MON, "23:57"));
    town.says(added, &at(MON, "23:55"));
    town.says(keep, &at(MON, "23:58"));
    town.add(TICKETS, Some(added)).expect("added");
    town.set(&at(MON, "23:59"));
    town.keep(3, Some(keep)).expect("kept");

    town.set(&at(TUE, "00:05"));
    town.beat();
    let retried = town.add(TICKETS, Some(added)).expect("the retry answers");

    assert_eq!(rows(&retried)[2].1, TICKETS);
    assert_eq!(retried.did.as_deref(), Some("added Book the tickets"));
}

#[test]
fn an_add_sent_again_after_its_to_do_was_given_a_date_and_the_day_ended_prints_no_number() {
    let added = "9000000000000001";
    let date = "9000000000000002";
    let town = Town::with_assistant(&monday(), &at(MON, "23:57"));
    town.says(added, &at(MON, "23:55"));
    town.says(date, &at(MON, "23:58"));
    town.add(TICKETS, Some(added)).expect("added");
    town.set(&at(MON, "23:59"));
    town.date(3, TUE, Some(date)).expect("put off");

    town.set(&at(TUE, "00:05"));
    town.beat();
    let retried = town.add(TICKETS, Some(added)).expect("the retry answers");

    assert_eq!(retried.did.as_deref(), Some("added Book the tickets"));
}

#[test]
fn a_keep_and_a_done_both_sent_before_midnight_and_run_after_it_close_the_kept_to_do() {
    let keep = "9000000000000001";
    let done = "9000000000000002";
    let town = Town::with_assistant(&monday(), &at(TUE, "00:05"));
    town.says(keep, &at(MON, "23:58"));
    town.says(done, &at(MON, "23:59"));
    town.keep(2, Some(keep)).expect("kept");

    let answer = town.done(2, Some(done)).expect("closed");

    assert_eq!(answer.done, [PASSPORT]);
    assert_eq!(rows(&answer), [(1, DENTIST, 4, true)]);
    assert_eq!(town.count("item-closed"), 2);
}

#[test]
fn a_verb_logs_nothing_when_todays_head_cannot_be_posted() {
    let town = Town::new(&monday(), &at(TUE, "00:05"));
    town.script().post = Some(DoorFailureClass::Unavailable);
    let nothing_changed = "today's list could not be posted: Discord is down; \
        nothing was changed, try again";

    assert_eq!(refused(town.add(TICKETS, None)), nothing_changed);
    assert_eq!(refused(town.done(1, None)), nothing_changed);
    assert_eq!(town.count("item-opened"), 2);
    assert_eq!(town.count("item-closed"), 0);
    let listed = town.list();
    assert_eq!(listed.day, TUE);
    assert_eq!(
        not_done(&listed),
        [
            format!("post {TUE}: {DOWN}"),
            format!("thread {TUE}: it is not tried yet")
        ]
    );

    town.script().post = None;
    let added = town.add(TICKETS, None).expect("added");

    assert_eq!(added.todos.len(), 3);
    town.done_once(&format!("day-post/{TUE}"));
}

#[test]
fn an_add_acts_when_only_the_archive_fails() {
    let town = Town::new(&monday(), &at(TUE, "00:05"));
    town.script().archive = Some(DoorFailureClass::Unavailable);

    let added = town.add(TICKETS, None).expect("added");

    assert_eq!(added.todos.len(), 3);
    assert_eq!(not_done(&added), [format!("archive {MON}: {DOWN}")]);
}

#[test]
fn a_refused_archive_gates_no_verb_and_is_tried_again_an_hour_later() {
    let town = Town::new(&monday(), &at(TUE, "00:01"));
    town.script().archive = Some(DoorFailureClass::Refused);
    town.beat();

    let answer = town.done(1, None).expect("closed");
    assert_eq!(not_done(&answer), [format!("archive {MON}: {DOWN}")]);
    for now in [at(TUE, "00:30"), at(TUE, "01:00")] {
        town.set(&now);
        town.beat();
        assert_eq!(town.jobs().len(), 3, "at {now}");
    }

    town.script().archive = None;
    town.set(&at(TUE, "01:01"));
    town.beat();

    assert_eq!(town.jobs()[3..], [archive_of(MON)]);
    assert_eq!(not_done(&town.list()), Vec::<String>::new());
}

#[test]
fn an_archive_answered_already_or_not_found_settles_done() {
    for (already, gone) in [(true, None), (false, Some(DoorFailureClass::NotFound))] {
        let town = Town::new(&monday(), &at(TUE, "00:01"));
        town.script().already = already;
        town.script().archive = gone;

        town.beat();
        town.set(&at(TUE, "02:00"));
        town.beat();

        assert_eq!(town.jobs().len(), 3, "already {already}");
        town.done_once(&format!("day-archive/{MON}"));
        assert_eq!(not_done(&town.list()), Vec::<String>::new());
        if gone.is_some() {
            let log = town.served.log.text();
            assert!(log.contains(&head_of(MON)), "{log}");
        }
        town.add(TICKETS, None).expect("an add acts");
        town.done(1, None).expect("a done acts");
    }
}

#[test]
fn an_open_answered_not_found_is_never_tried_again() {
    let town = Town::new(&monday(), &at(TUE, "00:01"));
    town.script().open = Some(DoorFailureClass::NotFound);

    town.beat();

    assert_eq!(
        town.settles(&format!("day-thread/{TUE}")),
        [("failed".to_owned(), Some(todos::POST_GONE.to_owned()))]
    );
    let listed = town.list();
    assert!(listed.thread_gone);
    assert_eq!(listed.thread, None);
    assert_eq!(not_done(&listed), Vec::<String>::new());
    town.add(TICKETS, None).expect("an add acts");
    town.done(1, None).expect("a done acts");
    let claims = town.count("effect-claimed");
    town.set(&at(TUE, "02:00"));
    town.beat();
    town.beat();
    assert_eq!(town.count("effect-claimed"), claims);
    assert_eq!(town.jobs().len(), 3);
}

fn held_by_box_2(mut line: Value) -> Value {
    line["machine"] = json!("box-2");
    line
}

fn on_box_2(lines: Vec<Value>, now: &str, asked: Asked) -> Town {
    let lines: Vec<Value> = lines.into_iter().map(held_by_box_2).collect();
    let setup = Setup {
        holder: Some("box-2"),
        asked: Some(asked),
        ..Setup::default()
    };
    Town::set_up(&lines, now, &setup)
}

#[test]
fn a_takeover_posts_no_second_head_over_the_last_holders() {
    let mut lines = monday_and(archived(MON));
    lines.extend(posted(TUE));
    lines.push(surfaced("a1", 1, &head_of(TUE)));
    lines.push(surfaced("b2", 2, &head_of(TUE)));
    let town = on_box_2(lines, &at(TUE, "00:05"), support::only([]));
    town.beat();
    assert_eq!(town.jobs(), []);

    hold(town.served.platform().as_ref(), HERE);
    town.beat();

    assert_eq!(town.heads(), Vec::<String>::new());
}

#[test]
fn a_head_the_last_holder_claimed_and_left_open_is_not_posted_over_the_claim() {
    let town = Town::new(&monday_and(archived(MON)), &at(MON, "23:00"));
    town.beat();
    hold(town.served.platform().as_ref(), "box-2");
    let mut ledger = fs::OpenOptions::new()
        .append(true)
        .open(town.served.home().join("ledger.jsonl"))
        .expect("the ledger");
    writeln!(ledger, "{}", held_by_box_2(post_claim(TUE))).expect("the last holder's claim");
    town.set(&at(TUE, "00:05"));
    town.beat();

    hold(town.served.platform().as_ref(), HERE);
    town.beat();

    assert_eq!(town.jobs(), []);
}

#[test]
fn a_head_claim_the_takeovers_reconciler_settles_failed_is_posted_again_once() {
    let mut lines = monday_and(archived(MON));
    lines.push(post_claim(TUE));
    let town = on_box_2(
        lines,
        &at(TUE, "00:05"),
        support::only([Background::LateNotices]),
    );
    town.beat();
    assert_eq!(town.jobs(), []);

    hold(town.served.platform().as_ref(), HERE);
    town.beat();
    town.beat();

    assert_eq!(town.heads().len(), 1);
    assert_eq!(
        town.settles(&format!("day-post/{TUE}")),
        [
            ("failed".to_owned(), Some(door_post::INTERRUPTED.to_owned())),
            ("done".to_owned(), None)
        ]
    );
    wait_for("the notice that the first head may have gone out", || {
        town.events().iter().any(|line| {
            line["event"] == "item-opened"
                && line["key"] == format!("assistant/day-post/{TUE}")
                && line["text"].as_str().is_some_and(|text| {
                    text.starts_with(&format!(
                        "teamd stopped during a post to assistant (day-post/{TUE}), so it may not have gone out"
                    ))
                })
        })
    });
}

#[test]
fn a_scan_that_could_not_decide_on_a_row_fails_the_post_and_withholds_nothing() {
    let town = Town::new(&monday(), &at(TUE, "00:01"));
    let library = town.served.shared.code.join("bin/lib");
    fs::remove_file(&library).expect("the real scanner is unlinked");
    fs::create_dir(&library).expect("a library of the test's own");
    let scanner = library.join("content-scan");
    fs::write(
        &scanner,
        "#!/bin/sh\n\
         for file; do :; done\n\
         if grep -q '^[*][*]Day' \"$file\"; then\n\
         grep -q passport \"$file\" || exit 0\n\
         echo 'content-scan checks: arguments, input, secrets; refused at secrets:github-token.' >&2\n\
         exit 2\n\
         fi\n\
         echo 'content-scan checks: arguments, input; could not decide at input.' >&2\n\
         exit 2\n",
    )
    .expect("a scanner that cannot read a row");
    fs::set_permissions(&scanner, fs::Permissions::from_mode(0o755)).expect("its mode");

    town.beat();

    assert_eq!(town.heads(), Vec::<String>::new());
    let settled = town.settles(&format!("day-post/{TUE}"));
    assert_eq!(settled.len(), 1, "{settled:?}");
    assert_eq!(settled[0].0, "failed");
}

#[test]
fn a_row_that_looks_like_a_secret_is_withheld_from_the_head() {
    let token = ["ghp", "_", "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"].concat();
    let lines = listed_on_monday(&[
        ("a1", DENTIST, MON),
        ("b2", &format!("rotate {token}"), MON),
    ]);
    let town = Town::new(&lines, &at(TUE, "00:01"));

    town.beat();

    assert_eq!(
        town.heads(),
        ["**Day: Tue 2026-12-08**\n1. Call the dentist (day 2)\n\
            2. (withheld: it looks like a secret) (day 2)"]
    );
    town.done_once(&format!("day-post/{TUE}"));
}
