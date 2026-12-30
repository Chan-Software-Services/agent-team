#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

mod support;

use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{Map, Value, json};
use support::{Layout, Served};
use team_api::client::{Client, Events};
use team_api::door::{DoorWork, ReadSourceJob};
use team_api::wire::{DoorJob, DoorJobKind, DoorJobResult, StreamFrame, socket_path};
use team_core::door::ANSWER_GRACE;
use team_core::ledger::{self, ledger_path};
use team_core::writer::{self, Writer};
use team_model::error::{Class, Error};
use team_model::ids::{DoorKind, DoorRef};
use team_model::lifecycle::TABLE;
use team_platform::fake::FakePlatform;
use team_platform::{Environment, Platform};
use teamd::api::{Job, Publisher, Snapshot};
use teamd::doors::{self, Request};
use teamd::owes::{Asking, Change, Changed};
use teamd::stream::KEEP_ALIVE;
use tempfile::TempDir;

const FRAME_WAIT: Duration = Duration::from_secs(10);

fn line(number: u64) -> String {
    format!(
        r#"{{"v":2,"ts":"2026-12-07T10:00:{number:02}Z","task":"T1","event":"noted","n":{number}}}"#
    )
}

struct Teamd {
    served: Served,
}

impl Teamd {
    fn start(ledger: &[String], keep_alive: Duration) -> Teamd {
        Teamd::start_graced(ledger, keep_alive, ANSWER_GRACE)
    }

    fn start_graced(ledger: &[String], keep_alive: Duration, grace: Duration) -> Teamd {
        let text: String = ledger.iter().map(|line| format!("{line}\n")).collect();
        let layout = Layout::new(None).ledger(&text);
        let mut parts = layout.parts();
        parts.keep_alive = keep_alive;
        parts.door_grace = grace;
        Teamd {
            served: layout.serve(parts),
        }
    }

    fn append(&mut self, text: &str) {
        let mut ledger = OpenOptions::new()
            .append(true)
            .open(ledger_path(&self.home()))
            .expect("the ledger opens");
        ledger
            .write_all(format!("{text}\n").as_bytes())
            .expect("the line is written");
        self.served.refresh();
    }

    fn home(&self) -> PathBuf {
        self.served.home().clone()
    }

    fn platform(&self) -> Arc<FakePlatform> {
        Arc::clone(self.served.platform())
    }

    fn client(&self) -> Client {
        self.served.client()
    }

    fn token(&self) -> String {
        let platform = self.platform();
        doors::write_token(platform.as_ref(), DoorKind::Discord, false)
            .expect("the token is written");
        assert!(
            self.served
                .shared
                .doors
                .reload(platform.as_ref())
                .is_empty()
        );
        fs::read_to_string(doors::token_path(platform.as_ref(), DoorKind::Discord))
            .expect("the token reads")
            .trim()
            .to_owned()
    }

    fn door(&self) -> Client {
        Client::connect_as_door(&self.platform().runtime_dir(), &self.home(), &self.token())
            .expect("the door connects")
    }

    fn run(&self, what: &str, wait: Duration) -> JoinHandle<Result<DoorJobResult, Error>> {
        let shared = Arc::clone(&self.served.shared);
        let request = Request {
            door: DoorKind::Discord,
            what: what.to_owned(),
            work: DoorWork::ReadSource(ReadSourceJob {
                message: DoorRef::discord("7").expect("a Discord id"),
                places: Vec::new(),
                since: None,
            }),
            wait,
        };
        thread::spawn(move || {
            tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .expect("a runtime")
                .block_on(shared.doors.run(request))
        })
    }

    fn socket(&self) -> PathBuf {
        socket_path(&self.platform().runtime_dir(), &self.home()).expect("the socket path")
    }

    fn root(&self) -> &Path {
        self.served.layout.root.path()
    }
}

fn next(client: &Client, events: &mut Events) -> StreamFrame {
    client
        .next_frame(events, FRAME_WAIT)
        .expect("a frame comes")
        .expect("the stream is open")
}

fn ledger_ids(client: &Client, events: &mut Events, count: usize) -> Vec<u64> {
    (0..count)
        .map(|_| match next(client, events) {
            StreamFrame::Ledger { id, .. } => id,
            StreamFrame::Job { data } => panic!("a job frame {data:?} came on Daniel's stream"),
        })
        .collect()
}

fn job(client: &Client, events: &mut Events) -> DoorJob {
    match next(client, events) {
        StreamFrame::Job { data } => data,
        StreamFrame::Ledger { id, .. } => panic!("ledger line {id} came before the job"),
    }
}

fn result(found: &str) -> DoorJobResult {
    let mut result = Map::new();
    result.insert("found".to_owned(), Value::from(found));
    DoorJobResult(result)
}

#[test]
fn the_stream_sends_each_line_after_the_given_one_upcast_with_its_number() {
    let legacy = r#"{"ts":"2026-12-07T10:00:03Z","task":"T1","event":"answered","id":"plan","answer":"yes","message":"103"}"#;
    let teamd = Teamd::start(
        &[
            line(1),
            line(2),
            legacy.to_owned(),
            "not json".to_owned(),
            line(5),
        ],
        KEEP_ALIVE,
    );
    let client = teamd.client();
    let mut events = client.events(Some(1)).expect("the stream opens");
    let frames: Vec<StreamFrame> = (0..3).map(|_| next(&client, &mut events)).collect();
    let ids: Vec<u64> = frames
        .iter()
        .map(|frame| match frame {
            StreamFrame::Ledger { id, .. } => *id,
            StreamFrame::Job { .. } => 0,
        })
        .collect();
    assert_eq!(
        ids,
        [2, 3, 5],
        "the line that is not JSON is counted and skipped"
    );
    let StreamFrame::Ledger { data, .. } = &frames[1] else {
        panic!("line 3 is a ledger frame");
    };
    assert_eq!(data["message"], json!({"door": "discord", "id": "103"}));
    let StreamFrame::Ledger { data, .. } = &frames[0] else {
        panic!("line 2 is a ledger frame");
    };
    assert_eq!(
        data,
        &serde_json::from_str::<Value>(&line(2)).expect("JSON")
    );
}

#[test]
fn a_reconnect_with_after_misses_no_line_and_no_after_starts_at_the_next_line() {
    let mut teamd = Teamd::start(&[line(1), line(2)], KEEP_ALIVE);
    let client = teamd.client();
    let mut events = client.events(Some(0)).expect("the stream opens");
    assert_eq!(ledger_ids(&client, &mut events, 2), [1, 2]);
    teamd.append(&line(3));
    assert_eq!(ledger_ids(&client, &mut events, 1), [3]);
    drop(events);
    teamd.append(&line(4));
    teamd.append(&line(5));
    let mut events = client.events(Some(3)).expect("the stream opens again");
    assert_eq!(ledger_ids(&client, &mut events, 2), [4, 5]);
    let mut fresh = client.events(None).expect("a stream with no after");
    teamd.append(&line(6));
    assert_eq!(ledger_ids(&client, &mut fresh, 1), [6]);
    assert_eq!(ledger_ids(&client, &mut events, 1), [6]);
}

#[test]
fn an_after_past_the_ledgers_end_or_not_a_number_is_refused() {
    let teamd = Teamd::start(&[line(1), line(2)], KEEP_ALIVE);
    let client = teamd.client();
    let error = client.events(Some(3)).expect_err("past the end");
    assert_eq!(
        (error.class(), error.to_string()),
        (
            Class::Refused,
            "the ledger has 2 lines, so there is no line 3 to stream after".to_owned()
        )
    );
    let answer = raw(
        &teamd.socket(),
        "GET /v1/events?after=two HTTP/1.1\r\nHost: teamd\r\n\r\n",
    );
    assert!(answer.starts_with("HTTP/1.1 403"), "{answer}");
    assert!(
        answer.contains("after=two is not a ledger line's number"),
        "{answer}"
    );
}

#[test]
fn a_keep_alive_comment_comes_every_interval_and_the_interval_is_15_seconds() {
    assert_eq!(KEEP_ALIVE, Duration::from_secs(15));
    let teamd = Teamd::start(&[line(1)], Duration::from_millis(200));
    let mut stream = UnixStream::connect(teamd.socket()).expect("the socket");
    stream
        .set_read_timeout(Some(FRAME_WAIT))
        .expect("a read timeout");
    stream
        .write_all(b"GET /v1/events HTTP/1.1\r\nHost: teamd\r\n\r\n")
        .expect("the request");
    let started = Instant::now();
    let mut seen = String::new();
    let mut buffer = [0_u8; 512];
    while seen.matches(": keep-alive\n\n").count() < 2 {
        let read = stream.read(&mut buffer).expect("the stream sends");
        assert_ne!(read, 0, "the stream ended: {seen}");
        seen.push_str(&String::from_utf8_lossy(&buffer[..read]));
    }
    assert!(seen.contains("content-type: text/event-stream"), "{seen}");
    assert!(started.elapsed() >= Duration::from_millis(400), "{seen}");
}

#[test]
fn a_job_goes_to_its_doors_stream_alone_and_its_answer_reaches_the_caller() {
    let teamd = Teamd::start(&[line(1)], KEEP_ALIVE);
    let door = teamd.door();
    let mut jobs = door.events(None).expect("the door's stream");
    let daniel = teamd.client();
    let mut ledger = daniel.events(None).expect("Daniel's stream");
    let caller = teamd.run("the read of message 7", Duration::from_secs(20));
    let taken = job(&door, &mut jobs);
    assert_eq!(taken.kind(), DoorJobKind::ReadSource);
    assert_eq!(
        taken.work.fields().expect("its fields").get("message"),
        Some(&json!({"door": "discord", "id": "7"}))
    );
    assert!(taken.id.starts_with("job-"), "{}", taken.id);
    let answer = door
        .door_result(&taken.id, &result("yes"))
        .expect("the result is taken");
    assert_eq!(answer.id, taken.id);
    let done = caller
        .join()
        .expect("the caller ends")
        .expect("the job is done");
    assert_eq!(done, result("yes"));
    let again = door
        .door_result(&taken.id, &result("twice"))
        .expect_err("a second answer");
    assert_eq!(
        (again.class(), again.to_string()),
        (
            Class::Refused,
            format!(
                "no door job {} waits for its result: it was answered already, its caller stopped waiting, or teamd restarted since",
                taken.id
            )
        )
    );
    assert!(
        daniel
            .next_frame(&mut ledger, Duration::from_millis(300))
            .is_err(),
        "Daniel's stream carries no job"
    );
    assert_eq!(teamd.served.shared.doors.pending(), 0);
}

#[test]
fn a_jobs_id_is_job_and_32_random_hex_digits_sharing_nothing_with_another_jobs() {
    let teamd = Teamd::start(&[line(1)], KEEP_ALIVE);
    let door = teamd.door();
    let mut jobs = door.events(None).expect("the door's stream");
    let mut digits = Vec::new();
    for what in ["the read of message 7", "the read of message 8"] {
        let caller = teamd.run(what, Duration::from_secs(20));
        let taken = job(&door, &mut jobs);
        door.door_result(&taken.id, &result("yes"))
            .expect("the result is taken");
        caller
            .join()
            .expect("the caller ends")
            .expect("the job is done");
        let random = taken
            .id
            .strip_prefix("job-")
            .unwrap_or_else(|| panic!("{} is no job's id", taken.id))
            .to_owned();
        assert_eq!(random.len(), 32, "{random}");
        assert!(
            random
                .chars()
                .all(|digit| matches!(digit, '0'..='9' | 'a'..='f')),
            "{random}"
        );
        digits.push(random);
    }
    for half in [0..16, 16..32] {
        assert_ne!(digits[0][half.clone()], digits[1][half], "{digits:?}");
    }
}

#[test]
fn a_job_no_door_takes_within_its_deadline_answers_unavailable_with_the_specs_words() {
    let teamd = Teamd::start(&[line(1)], KEEP_ALIVE);
    let started = Instant::now();
    let error = teamd
        .run("the read of message 7", Duration::from_millis(300))
        .join()
        .expect("the caller ends")
        .expect_err("no door");
    assert!(started.elapsed() >= Duration::from_millis(300));
    assert_eq!(
        (error.class, error.exit_code(), error.to_string()),
        (
            Class::Unavailable,
            75,
            "door-discord is not connected: the read of message 7 was not done; nothing is logged"
                .to_owned()
        )
    );
    assert_eq!(teamd.served.shared.doors.pending(), 0);
    let door = teamd.door();
    let mut jobs = door.events(None).expect("the door's stream");
    assert!(
        door.next_frame(&mut jobs, Duration::from_millis(300))
            .is_err(),
        "an expired job is not sent"
    );
}

#[test]
fn a_job_taken_and_not_answered_is_sent_again_when_the_door_reconnects() {
    let teamd = Teamd::start(&[line(1)], KEEP_ALIVE);
    let door = teamd.door();
    let mut jobs = door.events(None).expect("the door's stream");
    let caller = teamd.run("the read of message 7", Duration::from_secs(20));
    let first = job(&door, &mut jobs);
    drop(jobs);
    let mut jobs = door.events(None).expect("the door reconnects");
    let again = job(&door, &mut jobs);
    assert_eq!(again, first);
    door.door_result(&again.id, &result("late"))
        .expect("the result is taken");
    assert_eq!(
        caller
            .join()
            .expect("the caller ends")
            .expect("the job is done"),
        result("late")
    );
}

#[test]
fn a_job_taken_and_not_answered_by_its_deadline_says_it_may_be_done() {
    let teamd = Teamd::start_graced(&[line(1)], KEEP_ALIVE, Duration::from_millis(100));
    let door = teamd.door();
    let mut jobs = door.events(None).expect("the door's stream");
    let caller = teamd.run("the read of message 7", Duration::from_secs(1));
    let taken = job(&door, &mut jobs);
    let error = caller
        .join()
        .expect("the caller ends")
        .expect_err("no answer");
    assert_eq!(
        (error.class, error.to_string()),
        (
            Class::Unavailable,
            "door-discord took the read of message 7 but did not answer within 1 seconds, so it may or may not be done"
                .to_owned()
        )
    );
    assert!(door.door_result(&taken.id, &result("late")).is_err());
}

#[test]
fn a_token_names_its_door_whose_principal_reaches_only_its_verbs_and_another_is_refused() {
    let teamd = Teamd::start(&[line(1)], KEEP_ALIVE);
    let token = teamd.token();
    let status = |authorization: &str| {
        raw(
            &teamd.socket(),
            &format!("GET /v1/status HTTP/1.1\r\nHost: teamd\r\n{authorization}\r\n"),
        )
    };
    let door = status(&format!("Authorization: Bearer {token}\r\n"));
    assert!(door.starts_with("HTTP/1.1 403"), "{door}");
    assert!(door.contains("door-discord may not call status"), "{door}");
    for wrong in [
        format!("Authorization: Bearer {}0\r\n", &token[1..]),
        "Authorization: Bearer \r\n".to_owned(),
        format!("Authorization: Basic {token}\r\n"),
    ] {
        let refused = status(&wrong);
        assert!(refused.starts_with("HTTP/1.1 403"), "{refused}");
        assert!(refused.contains("the token names no door"), "{refused}");
    }
    let daniel = status("");
    assert!(daniel.starts_with("HTTP/1.1 200"), "{daniel}");
    let hello = raw(
        &teamd.socket(),
        &format!("GET /v1/hello HTTP/1.1\r\nHost: teamd\r\nAuthorization: Bearer {token}\r\n\r\n"),
    );
    assert!(hello.starts_with("HTTP/1.1 200"), "{hello}");
    assert!(teamd.root().exists());
}

#[test]
fn a_command_line_caller_may_not_answer_a_doors_job_and_the_doors_own_answer_still_arrives() {
    let teamd = Teamd::start(&[line(1)], KEEP_ALIVE);
    let door = teamd.door();
    let mut jobs = door.events(None).expect("the door's stream");
    let caller = teamd.run("the read of message 7", Duration::from_secs(20));
    let taken = job(&door, &mut jobs);
    let refused = teamd
        .client()
        .door_result(&taken.id, &result("made up"))
        .expect_err("the command line is no door");
    assert_eq!(
        (
            refused.class(),
            refused.reason_id().to_owned(),
            refused.to_string()
        ),
        (
            Class::Refused,
            "verb_not_granted".to_owned(),
            "Daniel at the command line may not call door_result".to_owned()
        )
    );
    door.door_result(&taken.id, &result("yes"))
        .expect("the door answers its own job");
    assert_eq!(
        caller
            .join()
            .expect("the caller ends")
            .expect("the job is done"),
        result("yes")
    );
}

fn raw(socket: &Path, request: &str) -> String {
    let mut stream = UnixStream::connect(socket).expect("the socket");
    stream
        .set_read_timeout(Some(FRAME_WAIT))
        .expect("a read timeout");
    let request = request.replacen("\r\n\r\n", "\r\nConnection: close\r\n\r\n", 1);
    stream.write_all(request.as_bytes()).expect("the request");
    let mut answer = String::new();
    let _read = stream.read_to_string(&mut answer);
    answer
}

const RAN: &str = r#"{"ts":"2026-12-07T10:00:00Z","task":"T1","event":"ran","id":"a1","exit":1}"#;
const CLAIMED: &str = r#"{"ts":"2026-12-07T10:00:01Z","task":"T1","event":"effect-claimed","effect":"merge","target":"T1","key":"pr-1"}"#;

fn writer_of(event: &str) -> &'static str {
    if event == RAN {
        "team-run-approved"
    } else {
        "teamd"
    }
}

struct Written {
    _root: TempDir,
    platform: FakePlatform,
    writer: Writer,
}

impl Written {
    fn new() -> Written {
        let root = TempDir::new().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("the fake platform");
        let home = root.path().join("records");
        fs::create_dir_all(&home).expect("the team home");
        let writer = Writer::open(&platform, &home, TABLE.lifecycle_from.map(str::to_owned))
            .expect("the writer");
        Written {
            _root: root,
            platform,
            writer,
        }
    }

    fn append(&mut self, event: &str) -> Result<(), Error> {
        self.append_as(writer_of(event), event, None)
    }

    fn append_keyed(&mut self, event: &str, key: Option<&str>) -> Result<(), Error> {
        self.append_as(writer_of(event), event, key)
    }

    fn append_as(&mut self, by: &str, event: &str, key: Option<&str>) -> Result<(), Error> {
        let request = writer::Request {
            writer: by.to_owned(),
            event: ledger::read(event, writer_of(event))?,
            wait: None,
            key: key.map(str::to_owned),
        };
        self.writer.append(&self.platform, &request).map(|_| ())
    }
}

#[test]
fn a_refused_append_publishes_no_snapshot_and_an_append_does() {
    let mut written = Written::new();
    let (mut publisher, mut snapshot) = Publisher::new(&written.writer);
    written
        .append_as("teamd", RAN, None)
        .expect_err("an event of another writer's");
    assert!(!publisher.moved(&written.writer));
    assert!(!snapshot.has_changed().expect("the publisher is there"));
    written.append(RAN).expect("the append");
    assert!(publisher.moved(&written.writer));
    assert!(snapshot.has_changed().expect("the publisher is there"));
    assert_eq!(snapshot.borrow_and_update().lines, 1);
    assert!(!publisher.moved(&written.writer));
    assert!(!snapshot.has_changed().expect("the publisher is there"));
}

#[test]
fn an_append_that_writes_nothing_after_a_whole_replay_publishes_the_replayed_ledger() {
    let mut written = Written::new();
    let (mut publisher, mut snapshot) = Publisher::new(&written.writer);
    written.append(CLAIMED).expect("the claim");
    written
        .append_keyed(RAN, Some("k-1"))
        .expect("the keyed append");
    assert!(publisher.moved(&written.writer));
    assert_eq!(snapshot.borrow_and_update().standing, 1);
    let ledger = ledger_path(written.writer.home());
    let text = fs::read_to_string(&ledger).expect("the ledger");
    let edited = text.replacen(
        r#""event":"effect-claimed","effect":"merge","target":"T1","key":"pr-1""#,
        r#""event":"ran","id":"a0","exit":0"#,
        1,
    );
    assert_ne!(edited, text, "the first line is the claim");
    fs::write(&ledger, edited).expect("the ledger edited");
    written
        .append_keyed(RAN, Some("k-1"))
        .expect("the keyed append answered already");
    assert_eq!(written.writer.replay().report.total, 2);
    assert_eq!(Snapshot::of(&written.writer).standing, 0);
    assert!(publisher.moved(&written.writer));
    assert!(snapshot.has_changed().expect("the publisher is there"));
    assert_eq!(snapshot.borrow_and_update().standing, 0);
}

#[test]
fn a_snapshot_before_an_append_that_changes_no_effect_shares_the_effects_with_the_one_after() {
    let mut written = Written::new();
    let (mut publisher, snapshot) = Publisher::new(&written.writer);
    let before = Arc::clone(&snapshot.borrow());
    written.append(RAN).expect("the append");
    assert!(publisher.moved(&written.writer));
    let after = Arc::clone(&snapshot.borrow());
    assert_eq!(after.lines, 1);
    assert!(Arc::ptr_eq(&before.effects, &after.effects));
    assert!(Arc::ptr_eq(&before.sessions, &after.sessions));
    assert!(Arc::ptr_eq(&before.notices, &after.notices));
    assert!(Arc::ptr_eq(&before.words, &after.words));

    written.append(CLAIMED).expect("the claim");
    assert!(publisher.moved(&written.writer));
    let claimed = Arc::clone(&snapshot.borrow());
    assert!(!Arc::ptr_eq(&after.effects, &claimed.effects));
    assert_eq!((after.standing, claimed.standing), (0, 1));
    assert!(after.effects.interrupted().is_empty());
}

const QUIET: Duration = Duration::from_secs(2);

fn candidate() -> Value {
    json!({"key": "interview T9 9999", "rule": "interview",
        "item": "request/interview/T9/9999", "task": "T9",
        "text": "T9 Nine: interview under way", "link": "#9999", "since": "2026-12-08T08:00:00Z",
        "unblocks": {"tasks": 1, "tickets": 2, "prs": 0}, "name": "interview T9 9999"})
}

fn holding() -> Served {
    let root = TempDir::new().expect("a temporary directory");
    let environment = Environment::inside(root.path());
    let records = root.path().join("records");
    let platform = Arc::new(
        FakePlatform::with_environment(
            root.path(),
            Environment {
                team_home: Some(records.clone().into_os_string()),
                ..environment.clone()
            },
        )
        .expect("the fake platform"),
    );
    platform.set_peer(Some(team_platform::socket::Peer {
        uid: support::UID,
        gid: support::UID,
        pid: None,
    }));
    let code = root.path().join("code");
    for directory in [
        platform.runtime_dir(),
        records.clone(),
        code.join("bin/lib"),
    ] {
        fs::create_dir_all(directory).expect("a directory");
    }
    fs::write(
        code.join("bin/lib/discord-channels"),
        "coordinator=1\nassistant=1005\n",
    )
    .expect("the channels");
    let rules = code.join("bin/lib/inbox-rules");
    fs::write(
        &rules,
        format!(
            "#!/bin/sh\n# Triggers:\n#   ran\n#\ncat <<'END'\n{}\nEND\n",
            json!([candidate()])
        ),
    )
    .expect("the rules program");
    fs::set_permissions(&rules, std::os::unix::fs::PermissionsExt::from_mode(0o755))
        .expect("its mode");
    let config = environment.config_dir();
    let state = environment.state_dir();
    for directory in [&config, &state] {
        fs::create_dir_all(directory).expect("a directory");
    }
    fs::write(config.join("machine"), "m1\n").expect("the machine is named");
    let at = format!("{:.0}", team_clock::Timestamp::now());
    fs::write(
        state.join("probe.json"),
        json!({"checked_at": at, "reachable": true, "tip": null, "lease": null}).to_string(),
    )
    .expect("the lease watch's probe");
    fs::write(
        state.join("lease.json"),
        json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": "held",
            "taken_at": at, "written_at": at})
        .to_string(),
    )
    .expect("the machine's record");
    fs::write(ledger_path(&records), format!("{}\n", line(1))).expect("the ledger");
    let layout = Layout {
        root,
        platform,
        home: records,
        code,
    };
    let parts = layout.parts();
    layout.serve(parts)
}

#[test]
fn an_inbox_list_that_appends_nothing_publishes_no_snapshot_and_one_that_appended_did() {
    let served = holding();
    let client = served.client();
    let mut snapshot = served.shared.snapshot.clone();
    snapshot.mark_unchanged();
    let numbered = client.list_inbox().expect("the inbox");
    assert_eq!(numbered.items.len(), 1);
    assert!(
        snapshot.has_changed().expect("teamd is there"),
        "the numbering is an append"
    );
    let lines = snapshot.borrow_and_update().lines;
    let again = client.list_inbox().expect("the inbox again");
    assert_eq!(again.items.len(), 1);
    let began = Instant::now();
    while began.elapsed() < QUIET {
        assert!(
            !snapshot.has_changed().expect("teamd is there"),
            "a listing that appended nothing published a snapshot"
        );
        thread::sleep(Duration::from_millis(50));
    }
    assert_eq!(snapshot.borrow().lines, lines);
}

#[test]
fn an_owes_job_that_appends_nothing_publishes_no_snapshot_and_one_that_appended_did() {
    let served = holding();
    let mut snapshot = served.shared.snapshot.clone();
    snapshot.mark_unchanged();
    let writer_answers = |change: Change| {
        let (reply, answered) = tokio::sync::oneshot::channel();
        served
            .shared
            .jobs
            .blocking_send(Job::Owes(change, reply))
            .expect("the writer takes the job");
        answered
            .blocking_recv()
            .expect("the writer answers")
            .expect("the change is made")
    };
    let asked = writer_answers(Change::Ask(Asking {
        key: "which-name".to_owned(),
        text: "Which name?".to_owned(),
        place: "coordinator".to_owned(),
        messages: Vec::new(),
        after: Vec::new(),
    }));
    assert!(matches!(asked, Changed::Opened(_)));
    assert!(
        snapshot.has_changed().expect("teamd is there"),
        "the owe is an append"
    );
    let lines = snapshot.borrow_and_update().lines;
    let read = writer_answers(Change::Prs);
    assert!(matches!(read, Changed::Prs(_)));
    let began = Instant::now();
    while began.elapsed() < QUIET {
        assert!(
            !snapshot.has_changed().expect("teamd is there"),
            "a job that appended nothing published a snapshot"
        );
        thread::sleep(Duration::from_millis(50));
    }
    assert_eq!(snapshot.borrow().lines, lines);
}
