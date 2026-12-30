#![cfg(test)]

mod support;

use std::fs;
use std::io::Write;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use support::{Layout, Served};
use team_api::client::{Client, ClientError, Events};
use team_api::wire::{
    ConversationKind, ConversationOpenRequest, DoorJob, DoorJobResult, PostAnswer, PostRequest,
    PostTo, StreamFrame,
};
use team_clock::{Clock, SystemClock};
use team_core::sessions::Listed;
use team_core::writer::Writer;
use team_harness::fake::FakeHarness;
use team_harness::listing::SessionListing;
use team_model::chain;
use team_model::error::Class;
use team_model::ids::DoorKind;
use team_model::lease::{PROBE, Probe, RECORD, State};
use team_model::lifecycle::TABLE;
use team_model::report::Report;
use team_model::upcast::CURRENT_VERSION;
use team_platform::Platform;
use team_platform::fake::{FakePlatform, Operation};
use team_platform::socket::Hangup;
use teamd::api::{Job, Snapshot};
use teamd::background::{Asked, Background};
use teamd::words::Rechecks;
use teamd::{doors, posts, staged};
use tokio::sync::{mpsc, watch};

const CAP: Duration = Duration::from_millis(600);
const ONE_SECOND: Duration = Duration::from_secs(1);
const MINE: &str = "aaaa1111-0000-4000-8000-000000000000";
const REPORT_ID: &str = "20261202T213300Z-0a1b2c";
const CONVERSATION: &str = r#"{"ts":"2026-12-07T10:00:00Z","task":"T1","event":"conversation","conversation":{"door":"discord","id":"500"}}"#;

fn layout(pid: Option<u32>) -> Layout {
    let layout = Layout::new(pid);
    let config = layout.platform.config_dir();
    fs::create_dir_all(&config).expect("the config directory");
    fs::write(config.join("home"), format!("{}\n", layout.home.display()))
        .expect("the team home's name");
    fs::write(config.join("machine"), "box-1\n").expect("the machine");
    layout
}

fn chained(before: &str, event: &str) -> String {
    let mut object: serde_json::Map<String, Value> = serde_json::from_str(event).expect("an event");
    object.insert("writer".to_owned(), Value::from("team-log"));
    object.insert("v".to_owned(), Value::from(CURRENT_VERSION));
    object.insert(
        "prev".to_owned(),
        Value::from(chain::prev(before.as_bytes())),
    );
    format!("{before}{}\n", Value::Object(object))
}

fn hold_the_ledger_lock(served: &Served) -> fs::File {
    let lock = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(served.home().join("ledger.jsonl.lock"))
        .expect("the lock file opens");
    lock.lock().expect("the test takes the lock");
    lock
}

fn files_under(directory: &Path) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(directory) else {
        return Vec::new();
    };
    let mut files = Vec::new();
    for entry in entries {
        let path = entry.expect("an entry").path();
        if path.is_dir() {
            files.extend(files_under(&path));
        } else {
            files.push(path);
        }
    }
    files.sort();
    files
}

fn assert_no_report_file(served: &Served, worktree: &Path) {
    let home = served.home();
    let kept: Vec<PathBuf> = files_under(home)
        .into_iter()
        .filter(|path| {
            ![
                home.join("ledger.jsonl"),
                home.join("ledger.jsonl.lock"),
                home.join("projects.toml"),
            ]
            .contains(path)
        })
        .collect();
    assert_eq!(
        kept,
        Vec::<PathBuf>::new(),
        "teamd kept a file in the team home"
    );
    assert_eq!(
        files_under(worktree),
        Vec::<PathBuf>::new(),
        "teamd wrote into {}",
        worktree.display()
    );
}

fn opened_and_launched(worktree: &Path) -> String {
    let opened = json!({
        "ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "opened", "project": "proj",
        "path": "feature", "type": "feat", "title": "X", "branch": "feat/T1-x", "base": "dev",
        "base_sha": "0123456", "worktree": worktree.to_string_lossy(),
    })
    .to_string();
    let launch = json!({
        "ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "launch", "role": "builder",
        "session": "aaaa1111", "toolkits": [], "worktree": worktree.to_string_lossy(),
        "ticket": "01", "brief": "brief-build-01",
    })
    .to_string();
    chained(&chained("", &opened), &launch)
}

fn session_of(pid: u32) -> Listed {
    let listing = SessionListing::from_value(&json!(
        {"id": "aaaa1111", "name": "T1-builder-01", "state": "working", "sessionId": MINE, "pid": pid}
    ))
    .expect("a listing");
    Listed {
        listing,
        transcript: None,
    }
}

fn coordinator() -> Listed {
    let listing = SessionListing::from_value(&json!(
        {"id": "eeee5555", "name": "coordinator", "state": "idle", "sessionId": "eeee5555-0000", "pid": 1}
    ))
    .expect("a listing");
    Listed {
        listing,
        transcript: None,
    }
}

fn sent() -> Report {
    serde_json::from_value(json!({
        "id": REPORT_ID,
        "task": "T1",
        "session": "T1-builder-01",
        "session_id": MINE,
        "kind": "failed",
        "fields": {"why": "the base is gone"},
        "at": "2026-12-02T21:33:00Z",
    }))
    .expect("a report")
}

fn lines_of_report(served: &Served) -> usize {
    ledger_lines(served)
        .iter()
        .filter(|line| line["report_id"] == REPORT_ID && line["event"] == "failed")
        .count()
}

fn ledger_lines(served: &Served) -> Vec<Value> {
    fs::read_to_string(served.home().join("ledger.jsonl"))
        .unwrap_or_default()
        .lines()
        .map(|line| serde_json::from_str(line).expect("a ledger line"))
        .collect()
}

#[test]
fn a_report_whose_append_outwaited_a_held_lock_is_unavailable_and_recorded_once_when_sent_again() {
    let pid = std::process::id();
    let layout = layout(Some(pid));
    let worktree = layout.root.path().join("work/T1-01");
    let layout = layout.ledger(&opened_and_launched(&worktree));
    let mut parts = layout.parts();
    parts.wait_cap = Some(CAP);
    parts.observe = Arc::new(move || Ok(vec![session_of(pid)]));
    let served = layout.serve(parts);
    let client = served.client();
    let before = fs::read_to_string(served.home().join("ledger.jsonl")).expect("the ledger");
    let lock = hold_the_ledger_lock(&served);

    let started = Instant::now();
    let later = client
        .report(&sent(), ONE_SECOND * 10)
        .expect_err("a report whose append outwaits the lock");
    assert_eq!(later.class(), Class::Unavailable, "{later}");
    assert_eq!(later.reason_id(), "ledger_lock_outwaited", "{later}");
    assert!(started.elapsed() >= CAP, "{:?}", started.elapsed());
    assert_eq!(
        fs::read_to_string(served.home().join("ledger.jsonl")).expect("the ledger"),
        before
    );
    assert_no_report_file(&served, &worktree);
    drop(lock);

    let verdict = client
        .report(&sent(), ONE_SECOND * 10)
        .expect("the verdict once sent again");
    let verdict = serde_json::to_value(&verdict).expect("the verdict");
    assert_eq!(verdict["outcome"], "recorded", "{verdict}");
    assert_eq!(lines_of_report(&served), 1);
    assert_no_report_file(&served, &worktree);
}

fn ledger_lock_asks(served: &Served) -> usize {
    let lock = served.home().join("ledger.jsonl.lock");
    served
        .platform()
        .operations()
        .iter()
        .filter(
            |operation| matches!(operation, Operation::LockExclusive { path, .. } if *path == lock),
        )
        .count()
}

#[test]
fn an_append_whose_caller_hangs_up_behind_a_next_request_while_it_waits_for_the_lock_is_never_written()
 {
    let layout = layout(None);
    let parts = layout.parts();
    let served = layout.serve(parts);
    let lock = hold_the_ledger_lock(&served);
    let asked = ledger_lock_asks(&served);
    let body = json!({
        "writer": "team-run-approved",
        "event": serde_json::from_str::<Value>(RAN).expect("an event"),
    })
    .to_string();
    let mut caller = UnixStream::connect(served.client().socket()).expect("the socket");
    let request = format!(
        "POST /v1/ledger/append HTTP/1.1\r\nHost: teamd\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}GET ",
        body.len()
    );
    caller.write_all(request.as_bytes()).expect("the request");
    let started = Instant::now();
    while ledger_lock_asks(&served) == asked {
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "the append never asked for the lock: {}",
            served.log.text()
        );
        thread::sleep(Duration::from_millis(10));
    }

    drop(caller);
    drop(lock);
    served.refresh();

    assert_eq!(ledger_lines(&served), Vec::<Value>::new());
}

#[test]
fn an_opening_whose_caller_goes_once_its_claim_is_written_queues_no_door_job_and_is_settled_failed()
{
    let layout = layout(None);
    let platform = Arc::clone(&layout.platform);
    probed(&platform);
    let mut parts = layout.parts();
    parts.code = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    platform.script_exit(&parts.code.join("bin/lib/content-scan"), 0);
    parts.wait_cap = Some(CAP);
    staged::prepare(&layout.home.join("staged")).expect("the staging directory");
    let mut writer = Writer::open(
        platform.as_ref(),
        &layout.home,
        TABLE.lifecycle_from.map(str::to_owned),
    )
    .expect("the writer");
    let (_published, snapshot) = watch::channel(Arc::new(Snapshot::of(&writer)));
    let (jobs, mut queued) = mpsc::channel(4);
    let shared = Arc::new(parts.detached(jobs, snapshot, Rechecks::channel().0));
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime");

    let refused = runtime.block_on(async {
        let (watched, caller) = tokio::net::UnixStream::pair().expect("a pair");
        let hangup = Arc::new(Hangup::of(&watched).expect("a watched caller"));
        let request = ConversationOpenRequest {
            kind: ConversationKind::Assistant,
            task: None,
            name: "the gone caller's".to_owned(),
            from: None,
        };
        let opening = tokio::spawn(posts::open(shared, request, Some(hangup)));
        let Some(Job::Append(claim, _, reply)) = queued.recv().await else {
            panic!("the claim was not queued first");
        };
        let claimed = writer.append(platform.as_ref(), &claim);
        drop(caller);
        assert!(reply.send(claimed).is_ok());
        let Some(Job::AppendAll(settle, reply)) = queued.recv().await else {
            panic!("the claim was not settled");
        };
        let settled = writer.append_all_unless_gone(platform.as_ref(), &settle, &|| false);
        assert!(reply.send(settled).is_ok());
        opening.await.expect("the opening's task")
    });

    let refused = refused.expect_err("an opening whose caller has gone");
    assert!(
        refused.to_string().contains(
            "the caller hung up before the opening of a thread under #assistant was sent to the door, so it was not made"
        ),
        "{refused}"
    );
    let ledger = fs::read_to_string(layout.home.join("ledger.jsonl")).expect("the ledger");
    let lines: Vec<(Value, Value)> = ledger
        .lines()
        .map(|line| serde_json::from_str::<Value>(line).expect("a ledger line"))
        .map(|line| (line["event"].clone(), line["outcome"].clone()))
        .collect();
    assert_eq!(
        lines,
        [
            (json!("effect-claimed"), Value::Null),
            (json!("effect-settled"), json!("failed")),
        ],
        "{ledger}"
    );
}

#[test]
fn an_opening_whose_caller_goes_while_its_claim_waits_for_the_lock_is_never_made() {
    let (served, token) = door_served();
    let door = Client::connect_as_door(&served.platform().runtime_dir(), served.home(), &token)
        .expect("the door");
    let mut jobs = door.events(None).expect("the door's stream");
    let lock = hold_the_ledger_lock(&served);
    let asked = ledger_lock_asks(&served);
    let body = json!({"kind": "assistant", "name": "the gone caller's"}).to_string();
    let request = format!(
        "POST /v1/conversations/open HTTP/1.1\r\nHost: teamd\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    );
    let mut caller = UnixStream::connect(served.client().socket()).expect("the socket");
    caller.write_all(request.as_bytes()).expect("the request");
    let started = Instant::now();
    while ledger_lock_asks(&served) == asked {
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "the claim never asked for the lock: {}",
            served.log.text()
        );
        thread::sleep(Duration::from_millis(10));
    }

    drop(caller);
    drop(lock);

    let client = served.client();
    let next = thread::spawn(move || {
        client.conversation_open(&ConversationOpenRequest {
            kind: ConversationKind::Assistant,
            task: None,
            name: "the next one".to_owned(),
            from: None,
        })
    });
    let job = door_job(&door, &mut jobs);
    assert_eq!(
        job.work.fields().expect("its fields")["name"],
        json!("the next one")
    );
    let opened = json!({"conversation": {"door": "discord", "id": "700"}});
    door.door_result(
        &job.id,
        &DoorJobResult(opened.as_object().expect("an object").clone()),
    )
    .expect("the result is taken");
    next.join().expect("the caller ends").expect("opened");
    let lines = effect_lines(&served);
    assert_eq!(lines.len(), 2, "{lines:?}");
}

fn probed(platform: &FakePlatform) -> PathBuf {
    let state = platform.state_dir();
    fs::create_dir_all(&state).expect("the state directory");
    let now = SystemClock.now();
    let probe = Probe {
        checked_at: format!("{now:.0}"),
        reachable: true,
        tip: None,
        lease: None,
        unchanged_seconds: 0,
    };
    fs::write(
        state.join(PROBE),
        serde_json::to_vec(&probe).expect("the probe's bytes"),
    )
    .expect("the probe");
    state
}

fn door_served() -> (Served, String) {
    door_served_with(&[], false, support::only([]))
}

fn door_served_with(more: &[&str], released: bool, asked: Asked) -> (Served, String) {
    let layout = layout(Some(std::process::id()));
    let platform = Arc::clone(&layout.platform);
    fs::write(
        layout.home.join("projects.toml"),
        concat!(
            "[proj]\n",
            "repo = \"owner/proj\"\n",
            "path = \"projects/proj\"\n",
            "base = \"dev\"\n",
            "delivery = \"direct-pr\"\n",
            "merge_method = \"merge\"\n",
            "required_checks = []\n",
            "task_dir = \".scratch/task\"\n",
            "docs = []\n",
            "toolkits = []\n",
            "pool = { provider = \"git\", slots = [\"slots/proj/1\"] }\n",
        ),
    )
    .expect("the registry");
    let state = probed(&platform);
    if released {
        lease_record(&state, State::Released);
    }
    let text = [CONVERSATION]
        .iter()
        .chain(more)
        .fold(String::new(), |text, event| chained(&text, event));
    let layout = layout.ledger(&text);
    let mut parts = layout.parts();
    parts.code = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    platform.script_exit(&parts.code.join("bin/lib/content-scan"), 0);
    parts.wait_cap = Some(CAP);
    parts.asked = asked;
    parts.notice_poll = Duration::from_millis(100);
    parts.harness = Arc::new(|| Ok(Box::new(FakeHarness::new())));
    parts.observe = Arc::new(|| Ok(vec![session_of(1), coordinator()]));
    let served = layout.serve(parts);
    doors::write_token(platform.as_ref(), DoorKind::Discord, false).expect("the token is written");
    assert!(served.shared.doors.reload(platform.as_ref()).is_empty());
    let token = fs::read_to_string(doors::token_path(platform.as_ref(), DoorKind::Discord))
        .expect("the token");
    (served, token.trim().to_owned())
}

fn lease_record(state: &Path, held: State) {
    fs::create_dir_all(state).expect("the state directory");
    fs::write(
        state.join(RECORD),
        json!({
            "commit": "c1", "holder": "box-1", "epoch": 3, "state": held,
            "taken_at": "2026-12-01T09:00:00Z", "written_at": "2026-12-01T09:00:00Z",
        })
        .to_string(),
    )
    .expect("the lease record");
}

fn post_to_t1(served: &Served) -> PostRequest {
    let file = served.layout.root.path().join("post.txt");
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

fn effect_lines(served: &Served) -> Vec<Value> {
    ledger_lines(served)
        .into_iter()
        .skip(1)
        .map(|mut line| {
            let object = line.as_object_mut().expect("an object");
            for stamp in ["ts", "v", "writer", "prev", "key"] {
                if stamp != "key" || object.get("event") != Some(&json!("effect-claimed")) {
                    object.remove(stamp);
                }
            }
            line
        })
        .collect()
}

#[test]
fn with_no_door_a_post_waits_its_deadline_and_is_unavailable_with_only_its_failed_settle_logged() {
    let (served, _token) = door_served();
    let client = served.client();
    let started = Instant::now();
    let error = client
        .post(&post_to_t1(&served))
        .expect_err("no door posts nothing");
    assert!(started.elapsed() >= CAP, "{error}");
    assert!(started.elapsed() < ONE_SECOND * 2, "{error}");
    let words =
        "door-discord is not connected: the post to T1's thread was not done; nothing is logged";
    assert_eq!(
        (error.class(), error.exit_code(), error.to_string()),
        (Class::Unavailable, 75, words.to_owned())
    );
    let lines = effect_lines(&served);
    assert_eq!(lines.len(), 2, "{lines:?}");
    assert_eq!(lines[0]["event"], json!("effect-claimed"));
    assert_eq!(
        lines[1],
        json!({
            "task": "T1", "event": "effect-settled", "effect": "door-post", "target": "500",
            "outcome": "failed", "detail": words,
        })
    );
}

fn door_job(door: &Client, events: &mut Events) -> DoorJob {
    loop {
        match door
            .next_frame(events, Duration::from_secs(20))
            .expect("a frame")
        {
            Some(StreamFrame::Job { data }) => return data,
            Some(StreamFrame::Ledger { .. }) => {}
            None => panic!("the door's stream ended"),
        }
    }
}

fn sleep_past(deadline: &str, past: Duration) {
    let deadline: team_clock::Timestamp = deadline.parse().expect("the job's deadline is a time");
    let left = deadline.as_millisecond() - SystemClock.now().as_millisecond();
    let past = i64::try_from(past.as_millis()).expect("a short time");
    thread::sleep(Duration::from_millis(
        u64::try_from(left + past).unwrap_or(0),
    ));
}

#[test]
fn a_part_done_post_answered_just_past_its_deadline_is_refused_as_final_naming_the_part_that_went()
{
    let (served, token) = door_served();
    let client = served.client();
    let door = Client::connect_as_door(&served.platform().runtime_dir(), served.home(), &token)
        .expect("the door");
    let mut jobs = door.events(None).expect("the door's stream");
    let request = post_to_t1(&served);
    let caller =
        thread::spawn(move || -> Result<PostAnswer, ClientError> { client.post(&request) });
    let job = door_job(&door, &mut jobs);
    sleep_past(&job.deadline, Duration::from_millis(200));
    let reason = "Discord did not answer part 2 of the post before the job's deadline; 1 of 2 parts was posted";
    let answer = json!({
        "messages": [{"door": "discord", "id": "601"}],
        "failure": {"class": "unavailable", "reason": reason},
    });
    door.door_result(
        &job.id,
        &DoorJobResult(answer.as_object().expect("an object").clone()),
    )
    .expect("the result is taken");
    let error = caller
        .join()
        .expect("the caller ends")
        .expect_err("a part-done post fails");
    assert_eq!(
        (error.class(), error.exit_code(), error.to_string()),
        (
            Class::Refused,
            1,
            format!("door-discord could not do the post to T1's thread: {reason}: 601")
        )
    );
    let lines = effect_lines(&served);
    assert_eq!(
        lines.last(),
        Some(&json!({
            "task": "T1", "event": "effect-settled", "effect": "door-post", "target": "500",
            "outcome": "failed", "detail": format!("{reason}: 601"),
        }))
    );
}

const CLAIMED: &str = r#"{"ts":"2026-12-07T10:01:00Z","task":"T1","event":"effect-claimed","effect":"door-post","target":"500","key":"post-0a1b2c3d"}"#;
const OWES_NO_NOTICE: &str = r#"{"ts":"2026-12-07T10:02:00Z","task":"T1","event":"effect-claimed","effect":"session-send","target":"coordinator","key":"20261207T100200Z-0a1b2c"}"#;
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;
const INTERRUPTED: &str = "interrupted at teamd's start: the post may have gone";

fn wait_for_lines(served: &Served, lines: usize) {
    let started = Instant::now();
    while ledger_lines(served).len() < lines {
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "no {lines} lines: {}\n{:?}",
            served.log.text(),
            ledger_lines(served)
                .iter()
                .map(|l| l["event"].to_string() + &l["key"].to_string())
                .collect::<Vec<_>>()
        );
        thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn a_service_started_without_the_lease_settles_each_standing_claim_once_it_took_it() {
    let (served, _token) = door_served_with(
        &[CLAIMED, OWES_NO_NOTICE],
        true,
        support::only([Background::CoordinatorNotices]),
    );
    let client = served.client();
    let before = fs::read_to_string(served.home().join("ledger.jsonl")).expect("the ledger");
    assert_eq!(before.lines().count(), 3, "{before}");
    let waits = "the reconciler waits for the lease: box-1 released the lease: teamd appends nothing here until team-resume, or team lease take, takes it again";
    assert!(served.log.text().contains(waits), "{}", served.log.text());

    lease_record(&served.platform().state_dir(), State::Held);
    served.refresh();
    wait_for_lines(&served, 5);
    let settled: Vec<Value> = ledger_lines(&served).split_off(3);
    for (effect, key, detail) in [
        ("door-post", "post-0a1b2c3d", INTERRUPTED),
        (
            "session-send",
            "20261207T100200Z-0a1b2c",
            "the report 20261207T100200Z-0a1b2c owes no notice the ledger records",
        ),
    ] {
        let lines: Vec<&Value> = settled.iter().filter(|line| line["key"] == key).collect();
        assert_eq!(lines.len(), 1, "{settled:?}");
        assert_eq!(lines[0]["event"], "effect-settled");
        assert_eq!(lines[0]["effect"], effect);
        assert_eq!(lines[0]["outcome"], "failed");
        assert_eq!(lines[0]["detail"], detail);
    }

    let text = fs::read_to_string(served.home().join("ledger.jsonl")).expect("the ledger");
    let lock = hold_the_ledger_lock(&served);
    fs::write(served.home().join("ledger.jsonl"), chained(&text, RAN)).expect("an outside line");
    drop(lock);
    let started = Instant::now();
    while client.status().expect("the status").ledger.lines < 6 {
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "no second poll"
        );
        thread::sleep(Duration::from_millis(20));
    }
    let appended = team_api::wire::AppendRequest {
        writer: "team-run-approved".to_owned(),
        event: serde_json::from_str(RAN).expect("a JSON event"),
        wait_seconds: Some(5),
        key: None,
    };
    client
        .append(&appended)
        .expect("the append after the second poll");
    assert_eq!(ledger_lines(&served).len(), 7);
}
