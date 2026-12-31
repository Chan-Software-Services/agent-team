#![cfg(test)]

mod fake;

use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use door_discord::config::{Channels, Discord};
use door_discord::discord::{Api, CALL};
use door_discord::jobs::{DISCORD_EPOCH_MS, Door};
use fake::{Answer, FakeDiscord, limited, lost, ok, slow, status};
use serde_json::{Map, Value, json};
use team_api::door::DoorChannel;
use team_api::door::DoorWork;
use team_api::wire::{DoorJob, DoorJobKind, DoorJobResult, FrameFault};
use tempfile::TempDir;

const TOKEN: &str = "fake-bot-token-0123456789";
const DANIEL: &str = "1001";
const BOT: &str = "1002";
const COORDINATOR: &str = "1003";
const INTERVIEW: &str = "1004";
const ASSISTANT: &str = "1005";
const GUILD: &str = "1009";
const MESSAGE: u64 = message_id(1_462_015_105_796, 131_079);
const SHORT: Duration = Duration::from_millis(200);
const PNG: &[u8] = &[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13];

struct Fixture {
    root: TempDir,
    discord: FakeDiscord,
    door: Door,
    jobs: AtomicU64,
}

impl Fixture {
    fn new() -> Fixture {
        Fixture::bounded(CALL)
    }

    fn bounded(call: Duration) -> Fixture {
        let root = TempDir::new().expect("a temporary directory");
        let dir = root.path().join("discord");
        fs::create_dir_all(&dir).expect("the Discord directory");
        fs::create_dir(root.path().join("staged")).expect("the staging directory");
        fs::write(
            dir.join(".env"),
            format!("OTHER=1\nDISCORD_BOT_TOKEN={TOKEN}\n"),
        )
        .expect("the .env");
        fs::write(
            dir.join("access.json"),
            json!({"allowFrom": [DANIEL, 300], "groups": {}}).to_string(),
        )
        .expect("the access file");
        let discord = FakeDiscord::start();
        let door = door_on(
            root.path(),
            Api::new(discord.base(), call).expect("the client"),
        );
        Fixture {
            root,
            discord,
            door,
            jobs: AtomicU64::new(0),
        }
    }

    fn file(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let path = self.root.path().join("staged").join(name);
        fs::write(&path, bytes).expect("the file");
        path
    }

    fn run(&self, kind: DoorJobKind, fields: Value, wait: Duration) -> Map<String, Value> {
        let number = self.jobs.fetch_add(1, Ordering::Relaxed);
        self.run_on(
            &self.door,
            &format!("job-{number:08x}cafecafecafe{number:012x}"),
            kind,
            fields,
            wait,
        )
    }

    fn run_on(
        &self,
        door: &Door,
        id: &str,
        kind: DoorJobKind,
        fields: Value,
        wait: Duration,
    ) -> Map<String, Value> {
        let Value::Object(mut data) = fields else {
            panic!("the fields are an object");
        };
        let deadline = jiff::Timestamp::now()
            .checked_add(wait)
            .expect("a deadline");
        data.insert("id".to_owned(), Value::from(id));
        data.insert("kind".to_owned(), Value::from(kind.name()));
        data.insert("deadline".to_owned(), Value::from(format!("{deadline:.3}")));
        let DoorJobResult(answer) = match DoorJob::read(Value::Object(data)) {
            Ok(job) => door.answer(&job),
            Err(FrameFault::UnreadJob(unread)) => door.answer_unread(&unread),
            Err(FrameFault::Unreadable(problem)) => panic!("the job has no id: {problem}"),
        };
        assert!(
            !Value::Object(answer.clone()).to_string().contains(TOKEN),
            "{answer:?}"
        );
        answer
    }

    fn post(&self, fields: Value) -> Map<String, Value> {
        self.run(DoorJobKind::Post, fields, Duration::from_secs(20))
    }
}

fn client(discord: &FakeDiscord) -> Api {
    Api::new(discord.base(), CALL).expect("the client")
}

fn door_on(root: &Path, api: Api) -> Door {
    let channels = Channels::parse(&format!(
        "# the channels\ncoordinator={COORDINATOR}\ninterview={INTERVIEW}\ntopic={INTERVIEW}\nassistant={ASSISTANT}\n"
    ));
    Door::new(
        api,
        channels,
        Discord::new(root.join("discord")),
        root.join("staged"),
    )
}

const fn message_id(milliseconds: u64, sequence: u64) -> u64 {
    ((milliseconds - DISCORD_EPOCH_MS.unsigned_abs()) << 22) + sequence
}

fn discord(id: impl ToString) -> Value {
    json!({"door": "discord", "id": id.to_string()})
}

fn message(id: impl ToString, author: &str, extra: Value) -> Value {
    let mut found = json!({
        "id": id.to_string(),
        "content": "approve",
        "author": {"id": author, "username": "daniel"},
        "edited_timestamp": null,
    });
    if let (Value::Object(found), Value::Object(extra)) = (&mut found, extra) {
        found.extend(extra);
    }
    found
}

fn failure(answer: &Map<String, Value>) -> (String, String) {
    let failure = answer.get("failure").expect("a failure");
    (
        failure["class"].as_str().expect("a class").to_owned(),
        failure["reason"].as_str().expect("a reason").to_owned(),
    )
}

fn two_parts() -> String {
    format!("{}\n\n{}", "a".repeat(1500), "b".repeat(1500))
}

#[test]
fn every_call_carries_the_bot_token_and_no_answer_holds_it() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "900"}))],
    );
    let answer = fixture.post(json!({"place": "coordinator", "text": "hello"}));
    assert_eq!(answer["messages"], json!([discord("900")]));
    let calls = fixture.discord.calls();
    assert_eq!(calls.len(), 1);
    assert_eq!(
        calls[0].authorization.as_deref(),
        Some(format!("Bot {TOKEN}").as_str())
    );
    let debug = format!("{:?}", Discord::new(PathBuf::from("/nowhere")).bot_token());
    assert!(!debug.contains(TOKEN));
}

#[test]
fn read_source_reads_each_place_in_turn_and_answers_what_daniel_said_there() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("GET channels/{INTERVIEW}/messages/{MESSAGE}"),
        vec![status(
            404,
            json!({"message": "Unknown Message", "code": 10008}),
        )],
    );
    fixture.discord.on(
        &format!("GET channels/{COORDINATOR}/messages/{MESSAGE}"),
        vec![ok(message(MESSAGE, DANIEL, json!({})))],
    );
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": ["interview", "coordinator"]}),
        Duration::from_secs(20),
    );
    assert_eq!(
        Value::Object(answer),
        json!({
            "read": "found",
            "from_owner": true,
            "author": format!("daniel ({DANIEL})"),
            "place": {"conversation": discord(COORDINATOR), "role": "coordinator"},
            "created": "2016-04-30T11:18:25Z",
            "edited": false,
            "content": "approve",
        })
    );
    assert_eq!(
        fixture.discord.lines(),
        vec![
            format!("GET channels/{INTERVIEW}/messages/{MESSAGE}"),
            format!("GET channels/{COORDINATOR}/messages/{MESSAGE}"),
        ]
    );
}

#[test]
fn read_source_gives_the_time_of_the_message_its_job_is_bound_by_as_it_gives_the_read_ones() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("GET channels/{COORDINATOR}/messages/{MESSAGE}"),
        vec![ok(message(MESSAGE, DANIEL, json!({})))],
    );
    let earlier = message_id(1_462_015_045_000, 3);
    let same_second = MESSAGE + 1;
    let mut answers = Vec::new();
    for bound in [earlier, same_second] {
        let answer = fixture.run(
            DoorJobKind::ReadSource,
            json!({"message": discord(MESSAGE), "places": ["coordinator"], "since": discord(bound)}),
            Duration::from_secs(20),
        );
        answers.push((answer["created"].clone(), answer["since"].clone()));
    }
    assert_eq!(
        answers,
        vec![
            (json!("2016-04-30T11:18:25Z"), json!("2016-04-30T11:17:25Z")),
            (json!("2016-04-30T11:18:25Z"), json!("2016-04-30T11:18:25Z")),
        ]
    );
    assert_eq!(
        fixture.discord.lines(),
        vec![format!("GET channels/{COORDINATOR}/messages/{MESSAGE}"); 2]
    );
}

#[test]
fn read_source_is_from_the_owner_only_for_an_allowed_author_who_is_no_bot_and_says_an_edit() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("GET channels/{COORDINATOR}/messages/{MESSAGE}"),
        vec![
            ok(message(
                MESSAGE,
                "300",
                json!({"author": {"id": "300", "username": "bot", "bot": true}}),
            )),
            ok(message(
                MESSAGE,
                "999",
                json!({"edited_timestamp": "2026-12-07T10:00:00.000000+00:00"}),
            )),
        ],
    );
    let job = json!({"message": discord(MESSAGE), "places": ["coordinator"]});
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        job.clone(),
        Duration::from_secs(20),
    );
    assert_eq!(
        (answer["from_owner"].clone(), answer["edited"].clone()),
        (json!(false), json!(false))
    );
    assert_eq!(answer["author"], json!("bot (300)"));
    let answer = fixture.run(DoorJobKind::ReadSource, job, Duration::from_secs(20));
    assert_eq!(
        (answer["from_owner"].clone(), answer["edited"].clone()),
        (json!(false), json!(true))
    );
}

#[test]
fn read_source_in_a_thread_takes_its_parent_channels_role() {
    let fixture = Fixture::new();
    let thread = "1006";
    fixture.discord.on(
        &format!("GET channels/{thread}/messages/{MESSAGE}"),
        vec![ok(message(MESSAGE, DANIEL, json!({})))],
    );
    fixture.discord.on(
        &format!("GET channels/{thread}"),
        vec![ok(
            json!({"id": thread, "type": 11, "parent_id": ASSISTANT}),
        )],
    );
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": [discord(thread)]}),
        Duration::from_secs(20),
    );
    assert_eq!(
        answer["place"],
        json!({"conversation": discord(thread), "role": "assistant"})
    );
}

fn active_threads(fixture: &Fixture, threads: Value) {
    fixture.discord.on(
        &format!("GET channels/{ASSISTANT}"),
        vec![ok(
            json!({"id": ASSISTANT, "type": 0, "guild_id": GUILD, "parent_id": null}),
        )],
    );
    fixture.discord.on(
        &format!("GET guilds/{GUILD}/threads/active"),
        vec![ok(json!({"threads": threads, "members": []}))],
    );
    archived_pages(fixture, vec![ok(archived_page(json!([]), false))]);
}

fn archived_pages(fixture: &Fixture, pages: Vec<Answer>) {
    fixture.discord.on(&archived_line(), pages);
}

fn archived_line() -> String {
    format!("GET channels/{ASSISTANT}/threads/archived/public")
}

fn archived_page(threads: Value, has_more: bool) -> Value {
    json!({"threads": threads, "members": [], "has_more": has_more})
}

fn archived(mut thread: Value, milliseconds_after_the_message: i64) -> Value {
    let at = jiff::Timestamp::from_millisecond(
        i64::try_from(MESSAGE >> 22).expect("the message's milliseconds")
            + DISCORD_EPOCH_MS
            + milliseconds_after_the_message,
    )
    .expect("a time");
    thread["thread_metadata"] = json!({
        "archived": true,
        "archive_timestamp": format!("{}+00:00", at.to_string().trim_end_matches('Z')),
    });
    thread
}

fn thread_holding_the_message(fixture: &Fixture, thread: &str, parent: &str) -> Value {
    let channel = json!({
        "id": thread,
        "type": 11,
        "parent_id": parent,
        "last_message_id": (MESSAGE + 1).to_string(),
    });
    fixture.discord.on(
        &format!("GET channels/{thread}/messages/{MESSAGE}"),
        vec![ok(message(MESSAGE, DANIEL, json!({})))],
    );
    fixture
        .discord
        .on(&format!("GET channels/{thread}"), vec![ok(channel.clone())]);
    channel
}

#[test]
fn read_source_in_the_assistant_channel_finds_a_message_in_a_thread_under_it() {
    let fixture = Fixture::new();
    let thread = "1006";
    let holding = thread_holding_the_message(&fixture, thread, ASSISTANT);
    let quiet_since = json!({
        "id": "1007",
        "parent_id": ASSISTANT,
        "last_message_id": (MESSAGE - 1).to_string(),
    });
    let opened_after = json!({
        "id": (MESSAGE + 1).to_string(),
        "parent_id": ASSISTANT,
        "last_message_id": null,
    });
    active_threads(&fixture, json!([quiet_since, opened_after, holding]));
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": ["assistant"]}),
        Duration::from_secs(20),
    );
    assert_eq!(answer["read"], json!("found"), "{answer:?}");
    assert_eq!(
        answer["place"],
        json!({"conversation": discord(thread), "role": "assistant"})
    );
    assert_eq!(
        fixture.discord.lines(),
        [
            format!("GET channels/{ASSISTANT}/messages/{MESSAGE}"),
            format!("GET channels/{ASSISTANT}"),
            format!("GET guilds/{GUILD}/threads/active"),
            format!("GET channels/{thread}/messages/{MESSAGE}"),
            format!("GET channels/{thread}"),
        ]
    );
}

#[test]
fn read_source_never_looks_in_a_thread_under_another_channel() {
    let fixture = Fixture::new();
    let threads = [("1006", COORDINATOR), ("1007", INTERVIEW), ("1008", "1010")]
        .map(|(thread, parent)| thread_holding_the_message(&fixture, thread, parent));
    active_threads(&fixture, json!(threads));
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": ["assistant"]}),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({"read": "not-found"}));
    assert_eq!(
        fixture.discord.lines(),
        [
            format!("GET channels/{ASSISTANT}/messages/{MESSAGE}"),
            format!("GET channels/{ASSISTANT}"),
            format!("GET guilds/{GUILD}/threads/active"),
            archived_line(),
        ]
    );
}

#[test]
fn read_source_in_the_assistant_channel_finds_the_last_message_of_a_thread_and_one_of_no_known_last()
 {
    for last in [json!(MESSAGE.to_string()), Value::Null] {
        let fixture = Fixture::new();
        let mut holding = thread_holding_the_message(&fixture, "1006", ASSISTANT);
        holding["last_message_id"] = last.clone();
        active_threads(&fixture, json!([holding]));
        let answer = fixture.run(
            DoorJobKind::ReadSource,
            json!({"message": discord(MESSAGE), "places": ["assistant"]}),
            Duration::from_secs(20),
        );
        assert_eq!(answer["read"], json!("found"), "{last}: {answer:?}");
    }
}

#[test]
fn read_source_in_the_assistant_channel_finds_a_message_in_a_thread_archived_since() {
    let fixture = Fixture::new();
    let thread = "1006";
    let mut holding = thread_holding_the_message(&fixture, thread, ASSISTANT);
    holding["last_message_id"] = json!(MESSAGE.to_string());
    let quiet_since = json!({
        "id": "1007",
        "parent_id": ASSISTANT,
        "last_message_id": (MESSAGE - 1).to_string(),
    });
    active_threads(&fixture, json!([]));
    archived_pages(
        &fixture,
        vec![
            ok(archived_page(
                json!([archived(quiet_since, 7_200_000)]),
                true,
            )),
            ok(archived_page(json!([archived(holding, 3_600_000)]), false)),
        ],
    );
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": ["assistant"]}),
        Duration::from_secs(20),
    );
    assert_eq!(answer["read"], json!("found"), "{answer:?}");
    assert_eq!(
        answer["place"],
        json!({"conversation": discord(thread), "role": "assistant"})
    );
    let calls = fixture.discord.calls();
    let queries: Vec<_> = calls
        .iter()
        .filter(|call| call.line() == archived_line())
        .map(|call| call.query.clone().unwrap_or_default())
        .collect();
    let (first, second) = (&queries[0], &queries[1]);
    assert_eq!((queries.len(), first.as_str()), (2, "limit=100"));
    let before = second
        .strip_prefix("limit=100&before=")
        .expect("the second page's bound");
    assert_eq!(
        before
            .parse::<jiff::Timestamp>()
            .expect("a time")
            .as_millisecond(),
        i64::try_from(MESSAGE >> 22).expect("milliseconds") + DISCORD_EPOCH_MS + 7_200_000
    );
    assert!(
        !fixture
            .discord
            .lines()
            .contains(&format!("GET channels/1007/messages/{MESSAGE}"))
    );
}

#[test]
fn read_source_asks_no_archived_thread_or_page_past_one_archived_before_the_message() {
    let fixture = Fixture::new();
    let holding = thread_holding_the_message(&fixture, "1006", ASSISTANT);
    active_threads(&fixture, json!([]));
    archived_pages(
        &fixture,
        vec![ok(archived_page(json!([archived(holding, -60_000)]), true))],
    );
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": ["assistant"]}),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({"read": "not-found"}));
    assert_eq!(fixture.discord.lines().split_off(3), [archived_line()]);
}

#[test]
fn read_source_is_unreachable_when_the_archived_threads_are_not_read_to_their_needed_end() {
    let quiet = |thread: &str| {
        json!({
            "id": thread,
            "parent_id": ASSISTANT,
            "last_message_id": (MESSAGE - 1).to_string(),
        })
    };
    let newer = archived(quiet("1007"), 7_200_000);
    let failed = || status(502, json!({"message": "Bad Gateway"}));
    for (pages, what) in [
        (vec![failed()], "a list that fails"),
        (
            vec![status(403, json!({"message": "Missing Access"}))],
            "a list the bot may not read",
        ),
        (
            vec![ok(archived_page(json!([newer]), true)), failed()],
            "a second page that fails",
        ),
        (
            vec![ok(json!({"threads": [newer]}))],
            "a page that does not say whether more follow",
        ),
        (
            vec![ok(archived_page(json!([]), true))],
            "an empty page that says more follow",
        ),
        (
            vec![ok(archived_page(json!([quiet("1007")]), false))],
            "a thread with no archive time",
        ),
        (vec![ok(json!({"has_more": false}))], "a page of no threads"),
    ] {
        let fixture = Fixture::new();
        active_threads(&fixture, json!([]));
        archived_pages(&fixture, pages);
        let answer = fixture.run(
            DoorJobKind::ReadSource,
            json!({"message": discord(MESSAGE), "places": ["assistant"]}),
            Duration::from_secs(20),
        );
        assert_eq!(answer["read"], json!("unreachable"), "{what}: {answer:?}");
    }
}

#[test]
fn read_source_never_looks_in_an_archived_thread_under_another_channel() {
    let fixture = Fixture::new();
    let holding = thread_holding_the_message(&fixture, "1006", COORDINATOR);
    active_threads(&fixture, json!([]));
    archived_pages(
        &fixture,
        vec![ok(archived_page(json!([archived(holding, 60_000)]), false))],
    );
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": ["assistant"]}),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({"read": "not-found"}));
}

#[test]
fn read_source_in_the_coordinator_channel_looks_in_no_thread_under_it() {
    let fixture = Fixture::new();
    let holding = thread_holding_the_message(&fixture, "1006", COORDINATOR);
    active_threads(&fixture, json!([holding]));
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": ["coordinator"]}),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({"read": "not-found"}));
    assert_eq!(
        fixture.discord.lines(),
        [format!("GET channels/{COORDINATOR}/messages/{MESSAGE}")]
    );
}

#[test]
fn read_source_is_unreachable_when_the_assistant_channels_threads_cannot_be_listed() {
    let fixture = Fixture::new();
    let job = json!({"message": discord(MESSAGE), "places": ["assistant"]});
    active_threads(&fixture, json!([]));
    fixture.discord.on(
        &format!("GET guilds/{GUILD}/threads/active"),
        vec![status(502, json!({"message": "Bad Gateway"}))],
    );
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        job.clone(),
        Duration::from_secs(20),
    );
    assert_eq!(answer["read"], json!("unreachable"), "{answer:?}");
    fixture.discord.on(
        &format!("GET channels/{ASSISTANT}"),
        vec![ok(json!({"id": ASSISTANT}))],
    );
    let answer = fixture.run(DoorJobKind::ReadSource, job, Duration::from_secs(20));
    assert!(
        answer["reason"]
            .as_str()
            .expect("a reason")
            .contains("names no guild"),
        "{answer:?}"
    );
}

#[test]
fn read_source_is_not_found_when_every_place_answers_404_and_unreachable_when_one_cannot_be_read() {
    let fixture = Fixture::new();
    active_threads(&fixture, json!([]));
    let job = json!({"message": discord(MESSAGE), "places": ["coordinator", "assistant"]});
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        job.clone(),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({"read": "not-found"}));
    fixture.discord.on(
        &format!("GET channels/{ASSISTANT}/messages/{MESSAGE}"),
        vec![status(502, json!({"message": "Bad Gateway"}))],
    );
    let answer = fixture.run(DoorJobKind::ReadSource, job, Duration::from_secs(20));
    assert_eq!(answer["read"], json!("unreachable"));
    assert!(
        answer["reason"].as_str().expect("a reason").contains("502"),
        "{answer:?}"
    );
}

#[test]
fn read_source_with_no_token_is_unreachable() {
    let fixture = Fixture::new();
    fs::remove_file(fixture.root.path().join("discord/.env")).expect("the .env goes");
    let answer = fixture.run(
        DoorJobKind::ReadSource,
        json!({"message": discord(MESSAGE), "places": ["coordinator"]}),
        Duration::from_secs(20),
    );
    assert_eq!(answer["read"], json!("unreachable"));
    assert!(fixture.discord.calls().is_empty());
}

#[test]
fn post_cuts_a_long_text_into_messages_posted_in_order() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "901"})), ok(json!({"id": "902"}))],
    );
    let first = "a".repeat(1500);
    let text = format!("{first}\n\n{}\n\n  \n", "b".repeat(700));
    let answer =
        fixture.post(json!({"place": "coordinator", "text": text, "flags": 4, "mentions": "none"}));
    assert_eq!(
        Value::Object(answer),
        json!({"messages": [discord("901"), discord("902")], "attachments": []})
    );
    let bodies: Vec<Value> = fixture
        .discord
        .calls()
        .iter()
        .map(fake::Call::json)
        .collect();
    assert_eq!(
        bodies,
        vec![
            json!({
                "content": first, "allowed_mentions": {"parse": []}, "flags": 4,
                "nonce": "00000000cafecafecafe-0", "enforce_nonce": true,
            }),
            json!({
                "content": "b".repeat(700), "allowed_mentions": {"parse": []}, "flags": 4,
                "nonce": "00000000cafecafecafe-1", "enforce_nonce": true,
            }),
        ]
    );
}

#[test]
fn post_sends_attachments_on_the_first_message_as_multipart() {
    let fixture = Fixture::new();
    let image = fixture.file("shot.png", PNG);
    let other = fixture.file("notes.gif", b"GIF89a notes");
    fixture.discord.on(
        &format!("POST channels/{INTERVIEW}/messages"),
        vec![ok(json!({"id": "903"}))],
    );
    let answer = fixture.post(json!({
        "place": "interview",
        "text": "look",
        "attachments": [{"path": image, "name": "shot.png"}, {"path": other, "name": "notes \"1\".gif"}],
    }));
    assert_eq!(
        answer["attachments"],
        json!([{"message": discord("903"), "name": "shot.png"}, {"message": discord("903"), "name": "notes \"1\".gif"}])
    );
    let calls = fixture.discord.calls();
    let content_type = calls[0].content_type.clone().expect("a content type");
    let boundary = content_type
        .strip_prefix("multipart/form-data; boundary=")
        .expect("multipart");
    let text = calls[0].text();
    assert!(text.contains(&format!(
        "--{boundary}\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n{}\r\n",
        json!({
            "content": "look", "allowed_mentions": {"parse": ["users"]},
            "nonce": "00000000cafecafecafe-0", "enforce_nonce": true,
        })
    )));
    assert!(
        text.contains("name=\"files[0]\"; filename=\"shot.png\"\r\nContent-Type: image/png\r\n")
    );
    assert!(text.contains(
        "name=\"files[1]\"; filename=\"notes \\\"1\\\".gif\"\r\nContent-Type: image/gif\r\n\r\nGIF89a notes\r\n"
    ));
    assert!(text.ends_with(&format!("--{boundary}--\r\n")));
}

#[test]
fn each_section_of_a_post_starts_its_own_message_and_the_owner_is_mentioned_on_the_first() {
    let fixture = Fixture::new();
    let names = ["1A.png", "1B.png", "2A.png"];
    let [first, second, third] = names.map(|name| fixture.file(name, PNG));
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![
            ok(json!({"id": "911"})),
            ok(json!({"id": "912"})),
            ok(json!({"id": "913"})),
            ok(json!({"id": "914"})),
        ],
    );
    let long = format!("{}\n\n{}", "a".repeat(1500), "b".repeat(700));
    let answer = fixture.post(json!({
        "place": "coordinator",
        "text": "before the questions",
        "mention_owner": true,
        "followed_by": [
            {"text": long, "attachments": [{"path": first, "name": "1A.png"}, {"path": second, "name": "1B.png"}]},
            {"text": "Q2", "attachments": [{"path": third, "name": "2A.png"}]},
        ],
    }));
    assert_eq!(answer.get("failure"), None, "{answer:?}");
    assert_eq!(answer["sectioned"], json!(true), "{answer:?}");
    assert_eq!(
        answer["messages"],
        json!([
            discord("911"),
            discord("912"),
            discord("913"),
            discord("914")
        ])
    );
    assert_eq!(
        answer["attachments"],
        json!([
            {"message": discord("912"), "name": "1A.png"},
            {"message": discord("912"), "name": "1B.png"},
            {"message": discord("914"), "name": "2A.png"},
        ])
    );
    let calls = fixture.discord.calls();
    let sent: Vec<(String, String, usize)> = calls
        .iter()
        .map(|call| {
            let payload = call.payload().expect("a payload");
            (
                payload["content"].as_str().unwrap_or_default().to_owned(),
                payload["nonce"].as_str().unwrap_or_default().to_owned(),
                call.text().matches("name=\"files[").count(),
            )
        })
        .collect();
    let nonce = |part: usize| format!("00000000cafecafecafe-{part}");
    assert_eq!(
        sent,
        vec![
            (
                format!("<@{DANIEL}> <@300> before the questions"),
                nonce(0),
                0
            ),
            ("a".repeat(1500), nonce(1), 2),
            ("b".repeat(700), nonce(2), 0),
            ("Q2".to_owned(), nonce(3), 1),
        ]
    );
}

#[test]
fn a_section_that_fails_says_how_many_of_the_messages_went() {
    let fixture = Fixture::new();
    let image = fixture.file("1A.png", PNG);
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "911"})), status(403, json!({}))],
    );
    let answer = fixture.post(json!({
        "place": "coordinator",
        "text": "Q1",
        "followed_by": [
            {"text": "Q2", "attachments": [{"path": image, "name": "1A.png"}]},
            {"text": "Q3"},
        ],
    }));
    assert_eq!(answer["messages"], json!([discord("911")]));
    assert_eq!(answer["attachments"], json!([]));
    let (_, reason) = failure(&answer);
    assert!(reason.ends_with("1 of 3 parts was posted"), "{reason}");
}

#[test]
fn a_post_with_a_blank_section_or_a_missing_picture_posts_nothing() {
    let fixture = Fixture::new();
    let missing = fixture.root.path().join("staged").join("gone.png");
    for (followed_by, why) in [
        (json!([{"text": "  "}]), "the text is blank"),
        (
            json!([{"text": "Q2", "attachments": [{"path": missing, "name": "gone.png"}]}]),
            "no image to attach",
        ),
    ] {
        let answer = fixture.post(json!({
            "place": "coordinator", "text": "Q1", "followed_by": followed_by,
        }));
        let (class, reason) = failure(&answer);
        assert_eq!(class, "refused");
        assert!(reason.contains(why), "{reason}");
    }
    assert!(fixture.discord.calls().is_empty());
}

#[test]
fn post_sends_a_markdown_record_but_not_other_plain_bytes() {
    let fixture = Fixture::new();
    let record = fixture.file("0f0f.md", b"# verdict\n");
    fixture.discord.on(
        &format!("POST channels/{INTERVIEW}/messages"),
        vec![ok(json!({"id": "903"}))],
    );
    let answer = fixture.post(json!({
        "place": "interview",
        "text": "look",
        "attachments": [{"path": record, "name": "0f0f.md"}],
    }));
    assert_eq!(
        answer["attachments"],
        json!([{"message": discord("903"), "name": "0f0f.md"}])
    );
    let text = fixture.discord.calls()[0].text();
    assert!(text.contains(
        "name=\"files[0]\"; filename=\"0f0f.md\"\r\nContent-Type: text/markdown\r\n\r\n# verdict\n\r\n"
    ));
    let binary = fixture.file("1a1a.md", &[0xff, 0xfe, 0x00]);
    let refused = fixture.post(json!({
        "place": "interview",
        "text": "look",
        "attachments": [{"path": binary, "name": "1a1a.md"}],
    }));
    let (class, reason) = failure(&refused);
    assert_eq!(class, "refused");
    assert!(reason.contains("not a PNG, JPEG, WebP or GIF"), "{reason}");
}

fn form_files(call: &fake::Call) -> Vec<String> {
    call.text()
        .split("name=\"files[")
        .skip(1)
        .map(|part| {
            let (index, rest) = part.split_once("]\"; filename=\"").expect("a file part");
            let (name, _) = rest.split_once('"').expect("a file name");
            format!("{index} {name}")
        })
        .collect()
}

#[test]
fn post_puts_at_most_ten_files_on_a_message_and_the_rest_on_the_next() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{INTERVIEW}/messages"),
        vec![ok(json!({"id": "911"})), ok(json!({"id": "912"}))],
    );
    let attachments: Vec<Value> = (1..=11)
        .map(|number| {
            let name = format!("{number}.png");
            json!({"path": fixture.file(&name, PNG), "name": name})
        })
        .collect();
    let answer =
        fixture.post(json!({"place": "interview", "text": "look", "attachments": attachments}));
    assert_eq!(answer["messages"], json!([discord("911"), discord("912")]));
    let calls = fixture.discord.calls();
    assert_eq!(calls.len(), 2);
    assert_eq!(
        form_files(&calls[0]),
        (1..=10)
            .map(|number| format!("{} {number}.png", number - 1))
            .collect::<Vec<_>>()
    );
    assert_eq!(form_files(&calls[1]), ["0 11.png"]);
    assert_eq!(
        answer["attachments"][10],
        json!({"message": discord("912"), "name": "11.png"})
    );
}

#[test]
fn post_sends_files_that_pass_twenty_five_mib_together_on_requests_of_their_own() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{INTERVIEW}/messages"),
        vec![ok(json!({"id": "913"})), ok(json!({"id": "914"}))],
    );
    let mut twenty = PNG.to_vec();
    twenty.resize(20 * 1024 * 1024, 0);
    let mut five = PNG.to_vec();
    five.resize(5 * 1024 * 1024, 0);
    let answer = fixture.post(json!({
        "place": "interview",
        "text": "look",
        "attachments": [
            {"path": fixture.file("twenty.png", &twenty), "name": "twenty.png"},
            {"path": fixture.file("five.png", &five), "name": "five.png"},
        ],
    }));
    assert_eq!(answer["messages"], json!([discord("913"), discord("914")]));
    let calls = fixture.discord.calls();
    assert_eq!(calls.len(), 2);
    assert_eq!(form_files(&calls[0]), ["0 twenty.png"]);
    assert_eq!(form_files(&calls[1]), ["0 five.png"]);
    assert!(
        calls
            .iter()
            .all(|call| (call.body.len() as u64) <= 25 * 1024 * 1024),
        "a request passed 25 MiB"
    );
}

#[test]
fn post_sends_only_an_image_teamd_staged_and_else_posts_nothing() {
    let fixture = Fixture::new();
    let staged = fixture.root.path().join("staged");
    let outside = fixture.root.path().join("outside.png");
    fs::write(&outside, PNG).expect("a file outside the staging directory");
    fs::create_dir(staged.join("inner")).expect("a directory in the staging directory");
    let link = staged.join("link.png");
    symlink(&outside, &link).expect("a link");
    let twice = fixture.file("twice.png", PNG);
    fs::hard_link(&twice, fixture.root.path().join("other.png")).expect("a second name");
    let mut long = PNG.to_vec();
    long.resize(20 * 1024 * 1024 + 1, 0);
    let cases = [
        (fixture.file("empty.png", b""), "it is empty"),
        (staged.join("missing.png"), "no image to attach"),
        (staged.join("inner"), "no image to attach"),
        (outside, "it is not a file teamd staged"),
        (
            staged.join("../outside.png"),
            "it is not a file teamd staged",
        ),
        (
            fixture.file("inner/deep.png", PNG),
            "it is not a file teamd staged",
        ),
        (link, "it is a link"),
        (twice, "it is a link"),
        (
            fixture.file("long.png", &long),
            "20971521 bytes is over Discord's 20971520 on one file",
        ),
        (
            fixture.file("notes.png", b"plain bytes"),
            "not a PNG, JPEG, WebP or GIF",
        ),
    ];
    let named = |(path, why)| (path, "x.png", why);
    let slashed = (
        fixture.file("slashed.png", PNG),
        "a/x.png",
        "its name holds a slash",
    );
    for (path, name, why) in cases.map(named).into_iter().chain([slashed]) {
        let answer = fixture.post(json!({
            "place": "coordinator",
            "text": "look",
            "attachments": [{"path": path, "name": name}],
        }));
        let (class, reason) = failure(&answer);
        assert_eq!(class, "refused");
        assert!(reason.contains(why), "{reason}");
        assert_eq!(answer["messages"], json!([]));
    }
    assert!(fixture.discord.calls().is_empty());
}

#[test]
fn post_waits_out_a_429_its_deadline_allows() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![limited("0.2"), ok(json!({"id": "904"}))],
    );
    let started = Instant::now();
    let answer = fixture.post(json!({"place": "coordinator", "text": "hello"}));
    assert_eq!(answer["messages"], json!([discord("904")]));
    assert!(started.elapsed() >= Duration::from_millis(200));
    assert_eq!(fixture.discord.calls().len(), 2);
}

#[test]
fn post_answers_unavailable_on_a_429_past_its_deadline() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![limited("30"), ok(json!({"id": "905"}))],
    );
    let answer = fixture.run(
        DoorJobKind::Post,
        json!({"place": "coordinator", "text": "hello"}),
        Duration::from_secs(5),
    );
    let (class, reason) = failure(&answer);
    assert_eq!(class, "unavailable");
    assert!(
        reason.contains("429") && reason.ends_with("nothing was posted"),
        "{reason}"
    );
    assert_eq!(fixture.discord.calls().len(), 1);
}

fn limited_saying(header: &str, body: Value) -> Answer {
    Answer {
        headers: vec![("retry-after".to_owned(), header.to_owned())],
        ..status(429, body)
    }
}

#[test]
fn post_after_a_429_whose_header_is_no_number_waits_what_the_body_says_or_one_second() {
    for (body, least) in [
        (json!({"retry_after": 1.2}), Duration::from_millis(1200)),
        (json!({"retry_after": -1}), Duration::from_secs(1)),
        (json!({}), Duration::from_secs(1)),
    ] {
        let fixture = Fixture::new();
        fixture.discord.on(
            &format!("POST channels/{COORDINATOR}/messages"),
            vec![
                limited_saying("nan", body.clone()),
                ok(json!({"id": "906"})),
            ],
        );
        let started = Instant::now();
        let answer = fixture.post(json!({"place": "coordinator", "text": "hello"}));
        assert_eq!(answer["messages"], json!([discord("906")]), "{body}");
        assert!(started.elapsed() >= least, "{body}");
        assert_eq!(fixture.discord.calls().len(), 2, "{body}");
    }
}

#[test]
fn a_429s_wait_is_the_first_usable_one_and_at_most_an_hour() {
    for (header, wait) in [
        ("nan", 30),
        ("inf", 30),
        ("-5", 30),
        ("soon", 30),
        ("40", 40),
        ("7200", 3600),
    ] {
        let fixture = Fixture::new();
        fixture.discord.on(
            &format!("POST channels/{COORDINATOR}/messages"),
            vec![
                limited_saying(header, json!({"retry_after": 30})),
                ok(json!({"id": "907"})),
            ],
        );
        let answer = fixture.run(
            DoorJobKind::Post,
            json!({"place": "coordinator", "text": "hello"}),
            Duration::from_secs(5),
        );
        let (class, reason) = failure(&answer);
        assert_eq!(class, "unavailable", "{header}");
        assert!(
            reason.contains(&format!("try again in {wait} s, past the job's deadline")),
            "{header}: {reason}"
        );
        assert_eq!(fixture.discord.calls().len(), 1, "{header}");
    }
}

#[test]
fn a_429_that_asks_for_no_wait_is_waited_out_a_tenth_of_a_second() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![limited("0"), ok(json!({"id": "908"}))],
    );
    let started = Instant::now();
    let answer = fixture.post(json!({"place": "coordinator", "text": "hello"}));
    assert_eq!(answer["messages"], json!([discord("908")]));
    assert!(started.elapsed() >= Duration::from_millis(100));
    assert_eq!(fixture.discord.calls().len(), 2);
}

#[test]
fn a_job_whose_deadline_passed_before_the_door_reached_it_is_unavailable_and_calls_nothing() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "905"}))],
    );
    let deadline = jiff::Timestamp::now()
        .checked_sub(Duration::from_secs(1))
        .expect("a deadline");
    let Value::Object(fields) = json!({"place": "coordinator", "text": "hello"}) else {
        panic!("the fields are an object");
    };
    let DoorJobResult(answer) = fixture.door.answer(&DoorJob {
        id: "job-0000000a-2".to_owned(),
        work: DoorWork::read(DoorJobKind::Post, fields).expect("the job's fields"),
        deadline: format!("{deadline:.0}"),
    });
    let (class, reason) = failure(&answer);
    assert_eq!(class, "unavailable");
    assert_eq!(
        reason,
        format!(
            "the post job's deadline, {deadline:.0}, passed before door-discord reached it, so nothing was done"
        )
    );
    assert!(fixture.discord.calls().is_empty());
}

#[test]
fn post_answers_the_ids_posted_before_a_5xx_and_sends_nothing_after_it() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![
            ok(json!({"id": "906"})),
            status(503, json!({"message": "down"})),
        ],
    );
    let text = format!(
        "{}\n\n{}\n\n{}",
        "a".repeat(1500),
        "b".repeat(1500),
        "c".repeat(1500)
    );
    let answer = fixture.post(json!({"place": "coordinator", "text": text}));
    assert_eq!(answer["messages"], json!([discord("906")]));
    let (class, reason) = failure(&answer);
    assert_eq!(class, "unavailable");
    assert!(reason.ends_with("1 of 3 parts was posted"), "{reason}");
    assert_eq!(fixture.discord.calls().len(), 2);
}

#[test]
fn post_stops_at_its_deadline_and_answers_the_ids_posted_before_it() {
    let fixture = Fixture::new();
    let late = |id: &str| slow(Duration::from_millis(1200), json!({"id": id}));
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![late("921"), late("922")],
    );
    let answer = fixture.run(
        DoorJobKind::Post,
        json!({"place": "coordinator", "text": two_parts()}),
        Duration::from_secs(2),
    );
    assert_eq!(answer["messages"], json!([discord("921")]));
    assert_eq!(
        failure(&answer),
        (
            "unavailable".to_owned(),
            format!(
                "Discord did not answer POST channels/{COORDINATOR}/messages before the job's deadline; 1 of 2 parts was posted"
            )
        )
    );
}

#[test]
fn a_part_whose_turn_comes_after_the_deadline_is_not_sent() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "924"})), ok(json!({"id": "925"}))],
    );
    let made = fixture.discord.message_count();
    let api = client(&fixture.discord).with_clock(Box::new(move || {
        let passed = Duration::from_secs(if made() == 0 { 0 } else { 60 });
        jiff::Timestamp::now().checked_add(passed).expect("a time")
    }));
    let answer = fixture.run_on(
        &door_on(fixture.root.path(), api),
        "job-0000000c1",
        DoorJobKind::Post,
        json!({"place": "coordinator", "text": two_parts()}),
        Duration::from_secs(20),
    );
    assert_eq!(answer["messages"], json!([discord("924")]));
    assert_eq!(
        failure(&answer),
        (
            "unavailable".to_owned(),
            format!(
                "the job's deadline passed before POST channels/{COORDINATOR}/messages was sent to Discord; 1 of 2 parts was posted"
            )
        )
    );
    assert_eq!(fixture.discord.calls().len(), 1);
}

#[test]
fn one_job_answered_by_two_doors_makes_one_message_for_each_part() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        ["926", "927", "928", "929"]
            .map(|id| ok(json!({"id": id})))
            .to_vec(),
    );
    let answers = [(); 2].map(|()| {
        fixture.run_on(
            &door_on(fixture.root.path(), client(&fixture.discord)),
            "job-0000000d1",
            DoorJobKind::Post,
            json!({"place": "coordinator", "text": two_parts()}),
            Duration::from_secs(20),
        )
    });
    for answer in &answers {
        assert_eq!(answer["messages"], json!([discord("926"), discord("927")]));
    }
    assert_eq!(fixture.discord.messages(), 2);
    assert_eq!(fixture.discord.calls().len(), 4);
}

#[test]
fn each_parts_nonce_is_its_own_and_at_most_twenty_five_characters() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "930"}))],
    );
    let image = fixture.file("shot.png", PNG);
    let fields = json!({
        "place": "coordinator",
        "text": two_parts(),
        "attachments": [{"path": image, "name": "shot.png"}],
    });
    for random in ["0123456789abcdef", "fedcba9876543210"] {
        fixture.run_on(
            &fixture.door,
            &format!("job-{random}{random}"),
            DoorJobKind::Post,
            fields.clone(),
            Duration::from_secs(20),
        );
    }
    let payloads: Vec<Value> = fixture
        .discord
        .calls()
        .iter()
        .map(|call| call.payload().expect("a payload"))
        .collect();
    let nonces: Vec<&str> = payloads
        .iter()
        .map(|payload| payload["nonce"].as_str().expect("a nonce"))
        .collect();
    assert_eq!(
        nonces,
        [
            "0123456789abcdef0123-0",
            "0123456789abcdef0123-1",
            "fedcba9876543210fedc-0",
            "fedcba9876543210fedc-1",
        ]
    );
    assert!(nonces.iter().all(|nonce| nonce.len() <= 25));
    assert!(
        payloads
            .iter()
            .all(|payload| payload["enforce_nonce"] == json!(true))
    );
}

#[test]
fn a_part_that_got_no_answer_is_sent_once_more_and_makes_one_message() {
    for unanswered in [
        lost(json!({"id": "931"})),
        slow(Duration::from_secs(2), json!({"id": "931"})),
    ] {
        let fixture = Fixture::bounded(SHORT);
        fixture.discord.on(
            &format!("POST channels/{COORDINATOR}/messages"),
            vec![unanswered, ok(json!({"id": "932"}))],
        );
        let answer = fixture.run(
            DoorJobKind::Post,
            json!({"place": "coordinator", "text": "hello"}),
            Duration::from_secs(60),
        );
        assert_eq!(
            Value::Object(answer),
            json!({"messages": [discord("931")], "attachments": []})
        );
        assert_eq!(fixture.discord.messages(), 1);
        let calls = fixture.discord.calls();
        assert_eq!(calls.len(), 2);
        assert_eq!(calls[0].body, calls[1].body);
    }
}

#[test]
fn a_part_sent_once_more_is_not_sent_a_third_time() {
    let gone = || Answer {
        status: 500,
        ..lost(Value::Null)
    };
    for (second, why) in [
        (gone(), "Discord could not be reached"),
        (status(503, json!({"message": "down"})), "Discord failed"),
    ] {
        let fixture = Fixture::new();
        fixture.discord.on(
            &format!("POST channels/{COORDINATOR}/messages"),
            vec![gone(), second, ok(json!({"id": "933"}))],
        );
        let answer = fixture.post(json!({"place": "coordinator", "text": "hello"}));
        let (class, reason) = failure(&answer);
        assert_eq!(class, "unavailable");
        assert!(
            reason.starts_with(why) && reason.ends_with("nothing was posted"),
            "{reason}"
        );
        assert_eq!(fixture.discord.calls().len(), 2);
    }
}

#[test]
fn only_a_posts_parts_are_sent_again() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/threads"),
        vec![lost(json!({"id": "800"})), ok(json!({"id": "801"}))],
    );
    let answer = fixture.run(
        DoorJobKind::ConversationOpen,
        json!({"parent": "coordinator", "name": "chat"}),
        Duration::from_secs(20),
    );
    assert_eq!(failure(&answer).0, "unavailable");
    assert_eq!(fixture.discord.calls().len(), 1);
}

#[test]
fn an_upload_that_hangs_ends_at_the_jobs_deadline() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![slow(Duration::from_secs(30), json!({"id": "923"}))],
    );
    let started = Instant::now();
    let answer = fixture.run(
        DoorJobKind::Post,
        json!({
            "place": "coordinator",
            "text": "look",
            "attachments": [{"path": fixture.file("shot.png", PNG), "name": "shot.png"}],
        }),
        Duration::from_secs(1),
    );
    let took = started.elapsed();
    let (class, reason) = failure(&answer);
    assert_eq!(class, "unavailable");
    assert!(
        reason.ends_with("before the job's deadline; nothing was posted"),
        "{reason}"
    );
    assert!(took < Duration::from_secs(10), "{took:?}");
    assert_eq!(fixture.discord.calls().len(), 1);
}

#[test]
fn post_to_a_missing_conversation_is_not_found() {
    let fixture = Fixture::new();
    let answer = fixture.post(json!({"place": discord("1007"), "text": "hello"}));
    assert_eq!(failure(&answer).0, "not-found");
}

#[test]
fn a_discord_call_with_no_answer_within_its_bound_is_unavailable() {
    let fixture = Fixture::bounded(SHORT);
    fixture.discord.on(
        &format!("PATCH channels/{COORDINATOR}/messages/{MESSAGE}"),
        vec![slow(
            Duration::from_secs(2),
            json!({"id": MESSAGE.to_string()}),
        )],
    );
    let started = Instant::now();
    let answer = fixture.run(
        DoorJobKind::Edit,
        json!({"message": discord(MESSAGE), "place": "coordinator", "text": "fixed"}),
        Duration::from_secs(60),
    );
    let took = started.elapsed();
    assert_eq!(
        failure(&answer),
        (
            "unavailable".to_owned(),
            format!(
                "Discord did not answer PATCH channels/{COORDINATOR}/messages/{MESSAGE} within 0.2 seconds"
            )
        )
    );
    assert!(took >= SHORT, "{took:?}");
}

fn owners_on_record(fixture: &Fixture, access: &str) {
    fs::write(
        fixture.root.path().join("discord").join("access.json"),
        access,
    )
    .expect("the access file");
}

#[test]
fn a_post_that_mentions_the_owner_puts_their_mentions_and_a_space_before_the_text_and_then_cuts_it()
{
    let fixture = Fixture::new();
    owners_on_record(
        &fixture,
        r#"{"allowFrom": ["758", "@everyone", 757, "", null], "groups": {}}"#,
    );
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "901"})), ok(json!({"id": "902"}))],
    );
    let first = "a".repeat(1000);
    let second = "b".repeat(990);
    let answer = fixture.post(json!({
        "place": "coordinator", "text": format!("{first}\n\n{second}"), "mention_owner": true,
    }));
    assert_eq!(answer["messages"], json!([discord("901"), discord("902")]));
    let contents: Vec<Value> = fixture
        .discord
        .calls()
        .iter()
        .map(|call| call.json()["content"].clone())
        .collect();
    assert_eq!(
        contents,
        vec![json!(format!("<@758> <@757> {first}")), json!(second)]
    );
    assert_eq!(
        fixture.discord.calls()[0].json()["allowed_mentions"],
        json!({"parse": ["users"]})
    );
}

#[test]
fn a_post_that_mentions_the_owner_with_no_owner_on_record_is_refused_and_sends_nothing() {
    let fixture = Fixture::new();
    for access in [
        "",
        r#"{"allowFrom": []}"#,
        r#"{"allowFrom": "757"}"#,
        r#"{"allowFrom": ["@everyone"]}"#,
    ] {
        owners_on_record(&fixture, access);
        let answer = fixture.post(json!({
            "place": "coordinator", "text": "T1 has a question", "mention_owner": true,
        }));
        assert_eq!(answer["messages"], json!([]), "{access}");
        assert_eq!(
            failure(&answer),
            (
                "refused".to_owned(),
                "no Discord user id in allowFrom of ~/.claude/channels/discord/access.json, so the ping cannot name Daniel".to_owned()
            ),
            "{access}"
        );
    }
    fs::remove_file(fixture.root.path().join("discord").join("access.json"))
        .expect("the access file goes");
    let answer = fixture.post(json!({
        "place": "coordinator", "text": "T1 has a question", "mention_owner": true,
    }));
    assert_eq!(failure(&answer).0, "refused");
    assert!(fixture.discord.calls().is_empty());
}

#[test]
fn a_post_that_does_not_mention_the_owner_needs_no_owner_and_names_none() {
    let fixture = Fixture::new();
    owners_on_record(&fixture, r#"{"allowFrom": []}"#);
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "901"})), ok(json!({"id": "902"}))],
    );
    for fields in [
        json!({"place": "coordinator", "text": "hello"}),
        json!({"place": "coordinator", "text": "hello", "mention_owner": false}),
    ] {
        let answer = fixture.post(fields);
        assert!(answer.get("failure").is_none(), "{answer:?}");
    }
    let contents: Vec<Value> = fixture
        .discord
        .calls()
        .iter()
        .map(|call| call.json()["content"].clone())
        .collect();
    assert_eq!(contents, vec![json!("hello"), json!("hello")]);
}

#[test]
fn edit_patches_the_message_text() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("PATCH channels/{COORDINATOR}/messages/{MESSAGE}"),
        vec![ok(json!({"id": MESSAGE.to_string()}))],
    );
    let answer = fixture.run(
        DoorJobKind::Edit,
        json!({"message": discord(MESSAGE), "place": "coordinator", "text": "fixed\n"}),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({}));
    assert_eq!(
        fixture.discord.calls()[0].json(),
        json!({"content": "fixed", "allowed_mentions": {"parse": ["users"]}})
    );
}

#[test]
fn edit_with_no_mentions_parses_none() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("PATCH channels/{COORDINATOR}/messages/{MESSAGE}"),
        vec![ok(json!({"id": MESSAGE.to_string()}))],
    );
    let answer = fixture.run(
        DoorJobKind::Edit,
        json!({"message": discord(MESSAGE), "place": "coordinator", "text": "<@123> fixed", "mentions": "none"}),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({}));
    assert_eq!(
        fixture.discord.calls()[0].json(),
        json!({"content": "<@123> fixed", "allowed_mentions": {"parse": []}})
    );
}

#[test]
fn retract_deletes_only_the_bots_own_message_with_an_attachment() {
    let fixture = Fixture::new();
    let path = format!("channels/{INTERVIEW}/messages/{MESSAGE}");
    fixture
        .discord
        .on("GET users/@me", vec![ok(json!({"id": BOT}))]);
    fixture.discord.on(
        &format!("GET {path}"),
        vec![
            ok(message(MESSAGE, BOT, json!({"attachments": []}))),
            ok(message(MESSAGE, BOT, json!({"attachments": [{"id": "1"}]}))),
        ],
    );
    fixture
        .discord
        .on(&format!("DELETE {path}"), vec![status(204, Value::Null)]);
    let job = json!({"message": discord(MESSAGE), "place": "interview"});
    let answer = fixture.run(DoorJobKind::Retract, job.clone(), Duration::from_secs(20));
    let (class, reason) = failure(&answer);
    assert_eq!(class, "refused");
    assert!(reason.ends_with("so nothing was retracted"), "{reason}");
    assert!(!fixture.discord.lines().contains(&format!("DELETE {path}")));
    let answer = fixture.run(DoorJobKind::Retract, job, Duration::from_secs(20));
    assert_eq!(Value::Object(answer), json!({}));
    assert_eq!(
        fixture.discord.lines().last(),
        Some(&format!("DELETE {path}"))
    );
}

#[test]
fn conversation_open_opens_a_public_thread_or_one_from_a_message() {
    let fixture = Fixture::new();
    fixture.discord.on(
        &format!("POST channels/{COORDINATOR}/threads"),
        vec![ok(json!({"id": "800"}))],
    );
    fixture.discord.on(
        &format!("POST channels/{ASSISTANT}/messages/{MESSAGE}/threads"),
        vec![ok(json!({"id": "801"}))],
    );
    let long = "n".repeat(150);
    let answer = fixture.run(
        DoorJobKind::ConversationOpen,
        json!({"parent": "coordinator", "name": long}),
        Duration::from_secs(20),
    );
    assert_eq!(
        Value::Object(answer),
        json!({"conversation": discord("800")})
    );
    let answer = fixture.run(
        DoorJobKind::ConversationOpen,
        json!({"parent": "assistant", "name": "chat", "from_message": discord(MESSAGE)}),
        Duration::from_secs(20),
    );
    assert_eq!(answer["conversation"], discord("801"));
    let calls = fixture.discord.calls();
    assert_eq!(
        calls[0].json(),
        json!({"name": "n".repeat(100), "type": 11, "auto_archive_duration": 1440})
    );
    assert_eq!(
        calls[1].json(),
        json!({"name": "chat", "auto_archive_duration": 1440})
    );
}

#[test]
fn conversation_open_from_a_message_that_has_a_thread_answers_that_thread() {
    let fixture = Fixture::new();
    let threads = format!("POST channels/{ASSISTANT}/messages/{MESSAGE}/threads");
    let refused = |code: u32, message: &str| status(400, json!({"message": message, "code": code}));
    fixture.discord.on(
        &threads,
        vec![
            refused(
                160_004,
                "A thread has already been created for this message",
            ),
            refused(50_035, "Invalid Form Body"),
            status(
                403,
                json!({"message": "Missing Permissions", "code": 50013}),
            ),
        ],
    );
    let open = || {
        fixture.run(
            DoorJobKind::ConversationOpen,
            json!({"parent": "assistant", "name": "chat", "from_message": discord(MESSAGE)}),
            Duration::from_secs(20),
        )
    };
    assert_eq!(
        Value::Object(open()),
        json!({"conversation": discord(MESSAGE)})
    );
    for _ in 0..2 {
        let answer = open();
        assert_eq!(failure(&answer).0, "refused");
        assert!(!answer.contains_key("conversation"));
    }
}

#[test]
fn conversation_archive_patches_an_open_thread_and_says_one_archived_already() {
    let fixture = Fixture::new();
    let open = "810";
    let closed = "811";
    fixture.discord.on(
        &format!("GET channels/{open}"),
        vec![ok(
            json!({"id": open, "thread_metadata": {"archived": false}}),
        )],
    );
    fixture.discord.on(
        &format!("PATCH channels/{open}"),
        vec![ok(json!({"id": open}))],
    );
    fixture.discord.on(
        &format!("GET channels/{closed}"),
        vec![ok(
            json!({"id": closed, "thread_metadata": {"archived": true}}),
        )],
    );
    let answer = fixture.run(
        DoorJobKind::ConversationArchive,
        json!({"conversation": discord(open)}),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({"already": false}));
    let answer = fixture.run(
        DoorJobKind::ConversationArchive,
        json!({"conversation": discord(closed)}),
        Duration::from_secs(20),
    );
    assert_eq!(Value::Object(answer), json!({"already": true}));
    let calls = fixture.discord.calls();
    assert_eq!(calls[1].line(), format!("PATCH channels/{open}"));
    assert_eq!(calls[1].json(), json!({"archived": true}));
    assert!(
        !fixture
            .discord
            .lines()
            .contains(&format!("PATCH channels/{closed}"))
    );
    let answer = fixture.run(
        DoorJobKind::ConversationArchive,
        json!({"conversation": discord("812")}),
        Duration::from_secs(20),
    );
    assert_eq!(failure(&answer).0, "not-found");
}

fn every_kind() -> Vec<(DoorJobKind, Value)> {
    vec![
        (
            DoorJobKind::ReadSource,
            json!({"message": discord(MESSAGE), "places": ["coordinator"]}),
        ),
        (
            DoorJobKind::Post,
            json!({"place": "coordinator", "text": "hello"}),
        ),
        (
            DoorJobKind::Edit,
            json!({"message": discord(MESSAGE), "place": "coordinator", "text": "fixed"}),
        ),
        (
            DoorJobKind::Retract,
            json!({"message": discord(MESSAGE), "place": "coordinator"}),
        ),
        (
            DoorJobKind::ConversationOpen,
            json!({"parent": "coordinator", "name": "chat"}),
        ),
        (
            DoorJobKind::ConversationArchive,
            json!({"conversation": discord("810")}),
        ),
    ]
}

fn only_a_bug(answer: &Map<String, Value>) -> String {
    assert_eq!(
        answer.keys().collect::<Vec<_>>(),
        vec!["failure"],
        "{answer:?}"
    );
    let (class, reason) = failure(answer);
    assert_eq!(class, "bug", "{reason}");
    reason
}

#[test]
fn a_deadline_that_is_no_time_is_answered_as_a_bug_for_every_kind_and_calls_nothing() {
    let fixture = Fixture::new();
    for (kind, fields) in every_kind() {
        let Value::Object(fields) = fields else {
            panic!("the fields are an object");
        };
        let DoorJobResult(answer) = fixture.door.answer(&DoorJob {
            id: "job-0000000b-1".to_owned(),
            work: DoorWork::read(kind, fields).expect("the job's fields"),
            deadline: "tomorrow".to_owned(),
        });
        let reason = only_a_bug(&answer);
        assert_eq!(
            reason,
            format!(
                "the {} job's deadline, tomorrow, is no time, so nothing was done",
                kind.name()
            )
        );
    }
    assert!(fixture.discord.calls().is_empty());
}

fn naming(wrong: &Value) -> Vec<(DoorJobKind, Value)> {
    vec![
        (
            DoorJobKind::ReadSource,
            json!({"message": wrong, "places": ["coordinator"]}),
        ),
        (
            DoorJobKind::ReadSource,
            json!({"message": discord(MESSAGE), "places": ["coordinator", wrong]}),
        ),
        (
            DoorJobKind::ReadSource,
            json!({"message": discord(MESSAGE), "places": ["coordinator"], "since": wrong}),
        ),
        (DoorJobKind::Post, json!({"place": wrong, "text": "hello"})),
        (
            DoorJobKind::Edit,
            json!({"message": wrong, "place": "coordinator", "text": "fixed"}),
        ),
        (
            DoorJobKind::Edit,
            json!({"message": discord(MESSAGE), "place": wrong, "text": "fixed"}),
        ),
        (
            DoorJobKind::Retract,
            json!({"message": wrong, "place": "coordinator"}),
        ),
        (
            DoorJobKind::Retract,
            json!({"message": discord(MESSAGE), "place": wrong}),
        ),
        (
            DoorJobKind::ConversationOpen,
            json!({"parent": "coordinator", "name": "chat", "from_message": wrong}),
        ),
        (
            DoorJobKind::ConversationArchive,
            json!({"conversation": wrong}),
        ),
    ]
}

#[test]
fn a_reference_that_is_no_discord_id_is_answered_as_a_bug_for_every_kind_and_calls_nothing() {
    let fixture = Fixture::new();
    let too_long = "9".repeat(21);
    for (id, said) in [("abc", "are not a"), (too_long.as_str(), "is no Discord")] {
        for (kind, fields) in naming(&discord(id)) {
            let answer = fixture.run(kind, fields, Duration::from_secs(20));
            let reason = only_a_bug(&answer);
            assert!(reason.contains(said), "{}: {reason}", kind.name());
        }
    }
    assert!(fixture.discord.calls().is_empty());
}

#[test]
fn a_message_discord_does_not_have_is_still_not_found() {
    let fixture = Fixture::new();
    let answer = fixture.run(
        DoorJobKind::Edit,
        json!({"message": discord("612"), "place": "coordinator", "text": "fixed"}),
        Duration::from_secs(20),
    );
    assert_eq!(failure(&answer).0, "not-found");
}

#[test]
fn a_job_whose_fields_do_not_fit_its_kind_is_answered_as_a_bug() {
    let fixture = Fixture::new();
    let answer = fixture.post(json!({"text": "no place"}));
    assert_eq!(failure(&answer).0, "bug");
    assert!(fixture.discord.calls().is_empty());
}

#[test]
fn the_channels_file_and_its_overrides_name_the_places() {
    let root = TempDir::new().expect("a temporary directory");
    let file: &Path = &root.path().join("discord-channels");
    fs::write(file, "coordinator=1\ninterview=2\ntopic=2\nassistant=3\n").expect("the file");
    let overrides = |name: &str| match name {
        "TEAM_COORDINATOR_CHANNEL" => Some(String::new()),
        "TEAM_TOPIC_CHANNEL" => Some("9".to_owned()),
        "TEAM_ASSISTANT_CHANNEL" => Some(String::new()),
        _ => None,
    };
    let channels = Channels::load(file, &overrides).expect("the channels");
    assert_eq!(channels.id(DoorChannel::Coordinator), Some("1"));
    assert_eq!(channels.id(DoorChannel::Interview), Some("2"));
    assert_eq!(channels.id(DoorChannel::Topic), Some("9"));
    assert_eq!(channels.id(DoorChannel::Assistant), None);
}
