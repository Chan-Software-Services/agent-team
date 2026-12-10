#![cfg(test)]

use std::fs::{self, Permissions};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::{Value, json};
use team_core::ledger::{
    self, Appended, LOCK, TAIL_BYTES, check, check_contract, check_lifecycle, compact, fold,
    lifecycle_from, task_events, written,
};
use team_core::writer::{Batch, Request, Writer};
use team_model::chain::{self, sha256_hex};
use team_model::contract::CONTRACT;
use team_model::error::{Class, Reason};
use team_model::lifecycle::TABLE;
use team_model::plan::Plan;
use team_model::rename::wire_upcast;
use team_model::upcast::upcast;
use team_platform::Platform;
use team_platform::fake::{FakePlatform, Operation};
use tempfile::TempDir;

const NOTHING: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
const RAN: &str =
    r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":1.50}"#;
const QUEUED: &str = r#"{"task":"T2","event":"queued","ts":"2026-12-01T00:00:01Z","url":"https://github.com/o/r/pull/1","head":"abc"}"#;
const DONE: &str =
    r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"done","role":"builder","session":"s1"}"#;
const DONE_PROBLEM: &str = "T1 is not opened (no opened event), and it takes only conversation and opened before its opened, not done";

struct Home {
    _root: TempDir,
    platform: FakePlatform,
    home: PathBuf,
}

impl Home {
    fn new() -> Home {
        let root = TempDir::new().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("the fake platform");
        let home = root.path().join("records");
        fs::create_dir(&home).expect("the team home");
        Home {
            _root: root,
            platform,
            home,
        }
    }

    fn ledger(&self) -> PathBuf {
        ledger::ledger_path(&self.home)
    }

    fn write(&self, text: &str) {
        fs::write(self.ledger(), text).expect("the ledger is written");
    }

    fn text(&self) -> String {
        fs::read_to_string(self.ledger()).expect("the ledger reads")
    }

    fn open(&self, lifecycle_from: Option<&str>) -> Writer {
        Writer::open(
            &self.platform,
            &self.home,
            lifecycle_from.map(str::to_owned),
        )
        .expect("the writer")
    }

    fn append_with(
        &self,
        writer: &mut Writer,
        name: &str,
        input: &str,
    ) -> Result<Appended, team_model::error::Error> {
        writer
            .append(
                &self.platform,
                &Request {
                    writer: name.to_owned(),
                    event: input.to_owned(),
                    wait: None,
                    key: None,
                },
            )
            .map(|answer| answer.appended)
    }

    fn append(&self, name: &str, input: &str) -> Result<Appended, team_model::error::Error> {
        self.append_with(&mut self.open(TABLE.lifecycle_from), name, input)
    }

    fn batch(
        &self,
        lifecycle_from: Option<&str>,
        writer: &str,
        events: &[&str],
    ) -> Result<Vec<Appended>, team_model::error::Error> {
        let batch = Batch {
            writer: writer.to_owned(),
            events: events.iter().map(|&event| event.to_owned()).collect(),
            wait: None,
            key: None,
        };
        self.open(lifecycle_from)
            .append_all_unless_gone(&self.platform, &batch, &|| false)
            .map(|batched| batched.appended)
    }

    fn ledger_reads_after(&self, seen: usize) -> Vec<Operation> {
        let ledger = self.ledger();
        self.platform
            .operations()
            .into_iter()
            .skip(seen)
            .filter(|operation| {
                matches!(
                    operation,
                    Operation::Read { path } | Operation::ReadTail { path, .. } if *path == ledger
                )
            })
            .collect()
    }
}

fn chained(event: &str, prev: &str) -> String {
    let mut value: Value = serde_json::from_str(event).expect("the event is JSON");
    if let Value::Object(object) = &mut value {
        object.insert("v".to_owned(), json!(2));
        object.insert("prev".to_owned(), json!(prev));
    }
    compact(&value)
}

fn refusal<T: std::fmt::Debug>(result: Result<T, team_model::error::Error>) -> (Class, String) {
    let error = result.expect_err("the append is refused");
    (error.class, error.to_string())
}

#[test]
fn the_ledger_and_its_lock_sit_in_the_team_home() {
    let home = Path::new("/r");
    assert_eq!(ledger::ledger_path(home), PathBuf::from("/r/ledger.jsonl"));
    assert_eq!(
        ledger::lock_path(home),
        PathBuf::from("/r/ledger.jsonl.lock")
    );
    assert_eq!(LOCK, "ledger.jsonl.lock");
}

#[test]
fn a_first_append_creates_the_ledger_with_prev_the_hash_of_nothing() {
    let home = Home::new();
    let appended = home.append("team-run-approved", RAN).expect("appended");
    assert_eq!(
        appended,
        Appended {
            push: true,
            inbox: false,
            task: "T1".to_owned(),
            kind: "ran".to_owned(),
            warnings: vec![],
        }
    );
    assert_eq!(
        home.text(),
        format!(
            "{{\"ts\":\"2026-12-01T00:00:00Z\",\"task\":\"T1\",\"event\":\"ran\",\"id\":\"a1\",\"exit\":1.50,\"v\":2,\"prev\":\"{NOTHING}\"}}\n"
        )
    );
}

#[test]
fn an_append_keeps_the_keys_in_the_order_given() {
    let home = Home::new();
    let appended = home.append("team-merge", QUEUED).expect("appended");
    assert_eq!((appended.push, appended.inbox), (false, true));
    assert_eq!(home.text(), format!("{}\n", chained(QUEUED, NOTHING)));
    assert!(
        home.text()
            .starts_with(r#"{"task":"T2","event":"queued","ts":"#)
    );
}

#[test]
fn an_append_in_version_1s_names_is_refused_naming_each_and_appends_nothing() {
    let home = Home::new();
    let old = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"image-posted","thread":"task","discord_thread":"11","discord_message":22,"file":"a.png"}"#;
    let words = "refusing a ledger event: image-posted is version 1's name; write attachment-posted; image-posted.thread is version 1's name; write conversation_kind; image-posted.discord_thread is version 1's name; write conversation; image-posted.discord_message is version 1's name; write message";
    assert_eq!(
        refusal(home.append("team-post", old)),
        (Class::Refused, words.to_owned())
    );
    assert_eq!(
        refusal(check("team-post", old)),
        (Class::Refused, words.to_owned())
    );
    assert_eq!(
        refusal(home.append(
            "team-log",
            r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"held","reason":"r","discord_message":"22"}"#
        )),
        (
            Class::Refused,
            "refusing a ledger event: held.discord_message is version 1's name; write message"
                .to_owned()
        )
    );
    assert!(!home.ledger().exists());
}

#[test]
fn an_append_in_version_2s_names_is_written_as_given_with_an_id_as_its_doors_reference() {
    let home = Home::new();
    let given = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"attachment-posted","conversation_kind":"task","conversation":"11","message":{"door":"discord","id":"22"},"file":"a.png"}"#;
    let new = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"attachment-posted","conversation_kind":"task","conversation":{"door":"discord","id":"11"},"message":{"door":"discord","id":"22"},"file":"a.png"}"#;
    let appended = home.append("teamd", given).expect("appended");
    assert_eq!(appended.kind, "attachment-posted");
    assert_eq!(home.text(), format!("{}\n", chained(new, NOTHING)));
    let refused = home
        .append(
            "team-thread",
            r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"walk-message","message":"2a"}"#,
        )
        .expect_err("a reference that is not one is refused");
    assert_eq!(
        refused.to_string(),
        "refusing a ledger event: message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a string"
    );
}

#[test]
fn the_compact_form_is_jqs() {
    let value: Value =
        serde_json::from_str("{\"a\": \"x\\u007fy\\n\\u0001\", \"b\": 1.0, \"c\": 100000000000000000001, \"d\": [1, {\"e\": null}]}")
            .expect("JSON");
    assert_eq!(
        compact(&value),
        "{\"a\":\"x\\u007fy\\n\\u0001\",\"b\":1.0,\"c\":100000000000000000001,\"d\":[1,{\"e\":null}]}"
    );
}

#[test]
fn an_append_after_version_0_lines_hashes_every_byte_before() {
    let home = Home::new();
    let legacy = "{\"ts\":\"2026-10-01T00:00:00Z\",\"task\":\"T1\",\"event\":\"queued\"}\n\n";
    home.write(legacy);
    home.append("team-run-approved", RAN).expect("appended");
    assert_eq!(
        home.text(),
        format!("{legacy}{}\n", chained(RAN, &sha256_hex(legacy.as_bytes())))
    );
}

#[test]
fn two_appends_chain() {
    let home = Home::new();
    home.write("{\"task\":\"T1\"}\n");
    home.append("team-run-approved", RAN).expect("appended");
    home.append("team-merge", QUEUED).expect("appended");
    let text = home.text();
    let first = text.lines().nth(1).expect("the first appended line");
    assert_eq!(
        text.lines().nth(2),
        Some(chained(QUEUED, &sha256_hex(first.as_bytes())).as_str())
    );
    assert_eq!(chain::verify(text.as_bytes()), vec![]);
}

#[test]
fn a_batch_chains_its_lines_and_lands_in_one_write() {
    let home = Home::new();
    home.write("{\"task\":\"T1\"}\n");
    let appended = home
        .batch(
            TABLE.lifecycle_from,
            "team-merge",
            &[QUEUED, &QUEUED.replace("T2", "T3")],
        )
        .expect("appended");
    assert_eq!(
        appended
            .iter()
            .map(|one| (one.task.as_str(), one.kind.as_str()))
            .collect::<Vec<_>>(),
        vec![("T2", "queued"), ("T3", "queued")]
    );
    let text = home.text();
    let first = chained(QUEUED, &sha256_hex(b"{\"task\":\"T1\"}\n"));
    let second = chained(&QUEUED.replace("T2", "T3"), &sha256_hex(first.as_bytes()));
    assert_eq!(text, format!("{{\"task\":\"T1\"}}\n{first}\n{second}\n"));
    assert_eq!(chain::verify(text.as_bytes()), vec![]);
    assert_eq!(
        home.platform
            .operations()
            .iter()
            .filter(|operation| matches!(
                operation,
                Operation::AppendLine { .. } | Operation::AppendLines { .. }
            ))
            .count(),
        1
    );
}

#[test]
fn a_batch_with_one_refused_event_appends_none_of_it() {
    let home = Home::new();
    let result = home.batch(
        TABLE.lifecycle_from,
        "team-merge",
        &[
            QUEUED,
            r#"{"ts":"2026-12-01T00:00:00Z","task":"T2","event":"queued"}"#,
        ],
    );
    assert_eq!(
        result.map_err(|error| (error.class, error.to_string())),
        Err((
            Class::Refused,
            "refusing a ledger event: queued needs url; queued needs head".to_owned()
        ))
    );
    assert!(!home.ledger().exists());
}

#[test]
fn a_refusing_writers_batch_is_refused_whole_when_one_event_breaks_the_lifecycle() {
    let home = Home::new();
    let opened = r#"{"ts":"2026-11-30T00:00:00Z","task":"T1","event":"opened","path":"small","project":"p","type":"feature","title":"t","branch":"b","base":"dev","base_sha":"s","worktree":"w"}"#;
    home.write(&format!("{opened}\n"));
    let result = home.batch(
        Some("2026-12-01T00:00:00Z"),
        "team-log",
        &[DONE, &DONE.replace("T1", "T3")],
    );
    assert_eq!(
        result.map_err(|error| error.to_string()),
        Err(format!(
            "refusing a ledger event: lifecycle: {}",
            DONE_PROBLEM.replace("T1", "T3")
        ))
    );
    assert_eq!(home.text(), format!("{opened}\n"));
}

#[test]
fn an_empty_batch_appends_nothing() {
    let home = Home::new();
    let appended = home
        .batch(TABLE.lifecycle_from, "team-merge", &[])
        .expect("nothing to append");
    assert_eq!(appended, vec![]);
    assert!(!home.ledger().exists());
    assert!(
        !home
            .platform
            .operations()
            .iter()
            .any(|operation| matches!(operation, Operation::LockExclusive { .. }))
    );
}

#[test]
fn after_a_chained_last_line_only_the_tail_is_read() {
    let home = Home::new();
    let filler = format!(
        "{{\"task\":\"T9\",\"note\":\"{}\"}}\n",
        "x".repeat(usize::try_from(TAIL_BYTES).expect("small"))
    );
    home.write(&filler);
    let mut writer = home.open(TABLE.lifecycle_from);
    let path = home.ledger();
    let opened = home.platform.operations().len();
    home.append_with(&mut writer, "team-run-approved", RAN)
        .expect("appended");
    assert_eq!(
        home.ledger_reads_after(opened),
        vec![
            Operation::ReadTail {
                path: path.clone(),
                max: TAIL_BYTES
            },
            Operation::Read { path: path.clone() }
        ]
    );
    let first = home.platform.operations().len();
    home.append_with(&mut writer, "team-merge", QUEUED)
        .expect("appended");
    assert_eq!(
        home.ledger_reads_after(first),
        vec![Operation::ReadTail {
            path,
            max: TAIL_BYTES
        }]
    );
    assert_eq!(chain::verify(home.text().as_bytes()), vec![]);
}

#[test]
fn a_chained_last_line_longer_than_the_tail_reads_the_whole_ledger() {
    let home = Home::new();
    let note = "y".repeat(usize::try_from(TAIL_BYTES).expect("small"));
    let long = format!(
        r#"{{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0,"note":"{note}"}}"#
    );
    let mut writer = home.open(TABLE.lifecycle_from);
    home.append_with(&mut writer, "team-run-approved", &long)
        .expect("appended");
    let first = home.platform.operations().len();
    home.append_with(&mut writer, "team-merge", QUEUED)
        .expect("appended");
    let path = home.ledger();
    assert_eq!(
        home.ledger_reads_after(first),
        vec![
            Operation::ReadTail {
                path: path.clone(),
                max: TAIL_BYTES
            },
            Operation::Read { path }
        ]
    );
    assert_eq!(chain::verify(home.text().as_bytes()), vec![]);
}

#[test]
fn a_missing_ledger_is_created_and_an_empty_one_hashes_to_nothing() {
    let home = Home::new();
    home.write("");
    home.append("team-merge", QUEUED).expect("appended");
    assert_eq!(home.text(), format!("{}\n", chained(QUEUED, NOTHING)));
}

#[test]
fn input_that_is_not_one_json_object_is_refused() {
    let home = Home::new();
    for (input, words) in [
        ("[1]\n", "not a JSON object for the ledger: [1]"),
        ("nope", "not a JSON object for the ledger: nope"),
        ("", "not a JSON object for the ledger: "),
        (
            "{\"a\":1} {",
            "not a JSON object for the ledger: {\"a\":1} {",
        ),
        ("{} {}", "not one JSON object for the ledger: {} {}"),
    ] {
        assert_eq!(
            refusal(home.append("team-merge", input)),
            (Class::Refused, words.to_owned())
        );
    }
    let only: &str = "1 \"x\" {\"task\":\"T2\",\"event\":\"queued\",\"ts\":\"2026-12-01T00:00:01Z\",\"url\":\"u\",\"head\":\"h\"}";
    home.append("team-merge", only)
        .expect("the one object is appended");
    assert_eq!(home.text().lines().count(), 1);
}

#[test]
fn an_event_the_contract_refuses_is_refused_before_the_lock() {
    let home = Home::new();
    for (writer, input, words) in [
        (
            "team-log",
            QUEUED,
            "refusing a ledger event: queued events are written by team-merge, not team-log",
        ),
        (
            "team-merge",
            r#"{"ts":"2026-12-01T00:00:00Z","task":"T2","event":"queued"}"#,
            "refusing a ledger event: queued needs url; queued needs head",
        ),
        (
            "team-merge",
            r#"{"ts":"2026-12-01T00:00:00Z","task":"T2","event":"queued","url":"u","head":"h","v":1}"#,
            "refusing a ledger event: v and prev are written by the Rust append, not given",
        ),
        (
            "team-merge",
            r#"{"ts":"2026-12-01T00:00:00Z","task":"T2","event":"queued","url":"u","head":"h","prev":"x"}"#,
            "refusing a ledger event: v and prev are written by the Rust append, not given",
        ),
    ] {
        assert_eq!(
            refusal(home.append(writer, input)),
            (Class::Refused, words.to_owned())
        );
    }
    assert!(!home.ledger().exists());
    assert!(
        !home
            .platform
            .operations()
            .iter()
            .any(|operation| matches!(operation, Operation::LockExclusive { .. }))
    );
}

fn assert_the_gate_refuses(writer: &str, input: &Value, problem: &str) {
    let home = Home::new();
    let words = (
        Class::Refused,
        format!("refusing a ledger event: {problem}"),
    );
    let input = input.to_string();
    assert_eq!(refusal(home.append(writer, &input)), words, "{input}");
    assert_eq!(refusal(check(writer, &input)), words, "{input}");
    assert!(!home.ledger().exists());
}

fn merged_with(field: &str, value: &str) -> Value {
    let mut event = json!({
        "ts": "2026-12-01T00:00:00Z", "task": "T2", "event": "merged",
        "pr": 7, "merge": "abc", "head": "def", "by": "Daniel",
    });
    event[field] = serde_json::from_str(value).expect("the value is JSON");
    event
}

#[test]
fn a_ts_ending_in_a_newline_is_refused() {
    assert_the_gate_refuses(
        "team-merge",
        &json!({"ts": "2026-12-01T00:00:00Z\n", "task": "T2", "event": "queued", "url": "u", "head": "h"}),
        "ts must be a UTC time like 2026-10-22T01:00:00Z",
    );
}

#[test]
fn a_task_ending_in_a_newline_is_refused() {
    assert_the_gate_refuses(
        "team-merge",
        &json!({"ts": "2026-12-01T00:00:00Z", "task": "T2\n", "event": "queued", "url": "u", "head": "h"}),
        "task must look like T<n>",
    );
}

#[test]
fn a_run_id_ending_in_a_newline_is_refused() {
    assert_the_gate_refuses(
        "team-log",
        &json!({"ts": "2026-12-01T00:00:00Z", "task": "T2", "event": "ci-rerun", "url": "u",
                "head": "h", "check": "c", "run": "12\n", "job": "34"}),
        "run must be a whole number written in digits, got a string that is not one",
    );
}

#[test]
fn a_whole_number_the_reader_cannot_hold_as_one_is_refused() {
    for number in ["1e3", "2.0", "18446744073709551616"] {
        let event = merged_with("phases_left", &format!("[{number}]"));
        let shown = event["phases_left"][0].to_string();
        assert_the_gate_refuses(
            "team-merge",
            &event,
            &format!("phases_left must be a list of whole numbers, got {shown}"),
        );
    }
}

#[test]
fn an_empty_string_in_an_optional_reference_is_refused() {
    assert_the_gate_refuses(
        "team-merge",
        &merged_with("message", r#""""#),
        "message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a string",
    );
}

#[test]
fn an_item_that_is_no_item_id_is_refused_with_the_readers_words() {
    let event = json!({"ts": "2026-12-01T00:00:00Z", "task": "T2", "event": "item-opened",
        "item": "bogus", "kind": "request", "owes": "daniel", "waits": "team", "text": "t"});
    assert!(reader_problem(&event).starts_with("a item-opened: 'bogus' is not an item id"));
    assert_the_gate_refuses(
        "teamd",
        &event,
        &format!("teamd could not read it back: {}", reader_problem(&event)),
    );
}

#[test]
fn messages_that_hold_no_reference_are_refused_with_the_readers_words() {
    let event = json!({"ts": "2026-12-01T00:00:00Z", "task": "T2", "event": "item-surfaced",
        "item": "request/T2/a0f3c9", "place": "coordinator", "messages": ["no reference"]});
    assert!(reader_problem(&event).starts_with("a item-surfaced: "));
    assert_the_gate_refuses(
        "teamd",
        &event,
        &format!("teamd could not read it back: {}", reader_problem(&event)),
    );
}

#[test]
fn a_bare_message_id_in_messages_is_stored_as_a_door_reference() {
    let home = Home::new();
    home.append(
        "teamd",
        r#"{"ts":"2026-12-01T00:00:00Z","task":"T2","event":"item-surfaced","item":"request/T2/a0f3c9","place":"coordinator","messages":["1234567890123456",{"door":"discord","id":"22"}]}"#,
    )
    .expect("the event is appended");
    let line: Value = serde_json::from_str(home.text().trim_end()).expect("a line of JSON");
    assert_eq!(
        line["messages"],
        json!([{"door": "discord", "id": "1234567890123456"}, {"door": "discord", "id": "22"}])
    );
}

fn reader_problem(event: &Value) -> String {
    let mut stored = event.clone();
    stored["v"] = json!(2);
    let reason = upcast(1, &stored)
        .expect_err("the reader cannot read it")
        .reason;
    let Reason::UnreadableLine { problem, .. } = reason else {
        panic!("not a line the reader cannot read: {reason:?}");
    };
    problem
}

fn taking_writer(event: &Value) -> Option<&'static str> {
    let spec = CONTRACT.kind(event.get("event")?.as_str()?)?;
    spec.writers()
        .iter()
        .chain(spec.field_writers.iter().map(|(_, only)| only))
        .copied()
        .find(|writer| CONTRACT.append_problems(event, writer).is_empty())
}

#[test]
#[ignore = "reads the real ledger named by TEAM_REAL_LEDGER, by hand on home-pc"]
fn the_gate_takes_every_real_line_the_contract_takes() {
    let path = std::env::var("TEAM_REAL_LEDGER").unwrap_or_default();
    assert!(
        !path.is_empty(),
        "set TEAM_REAL_LEDGER to the ledger's path"
    );
    let text = fs::read_to_string(&path).expect("the ledger at TEAM_REAL_LEDGER reads");
    let (mut lines, mut taken, mut refused) = (0, 0, 0);
    for raw in text.lines() {
        lines += 1;
        let line: Value = serde_json::from_str(raw).expect("a line is JSON");
        let mut event = wire_upcast(&line);
        if let Value::Object(fields) = &mut event {
            fields.retain(|name, _| name != "v" && name != "prev");
        }
        let Some(writer) = taking_writer(&event) else {
            continue;
        };
        taken += 1;
        if written(event, writer).is_err() {
            refused += 1;
        }
    }
    println!("{lines} lines, the contract takes {taken}, the gate refuses {refused} of those");
    assert!(taken > 0, "the contract takes no line of the ledger");
    assert_eq!(refused, 0, "lines the contract takes and the gate refuses");
}

#[test]
fn a_lock_held_past_the_wait_is_a_conflict() {
    let home = Home::new();
    let mut writer = home.open(None);
    let held = home
        .platform
        .lock_exclusive(&ledger::lock_path(&home.home), None)
        .expect("the test holds the lock");
    let result = writer.append(
        &home.platform,
        &Request {
            writer: "team-merge".to_owned(),
            event: QUEUED.to_owned(),
            wait: Some(Duration::from_secs(1)),
            key: None,
        },
    );
    assert_eq!(
        refusal(result),
        (
            Class::Conflict,
            "could not take the ledger's lock within 1s".to_owned()
        )
    );
    drop(held);
    assert!(!home.ledger().exists());
}

#[test]
fn a_ledger_that_cannot_be_written_is_unavailable() {
    let home = Home::new();
    let gone = home.home.join("gone");
    let mut writer = Writer::open(&home.platform, &gone, None).expect("the writer");
    let result = home.append_with(&mut writer, "team-merge", QUEUED);
    assert_eq!(
        refusal(result),
        (
            Class::Unavailable,
            format!(
                "could not append the event to the ledger under its lock: could not lock {}: No such file or directory (os error 2)",
                gone.join(LOCK).display()
            )
        )
    );
}

#[test]
fn a_ledger_that_cannot_be_appended_to_names_the_ledger_and_the_cause() {
    let home = Home::new();
    home.write("");
    fs::set_permissions(home.ledger(), Permissions::from_mode(0o444))
        .expect("the ledger is made read only");

    let error = home
        .append("team-merge", QUEUED)
        .expect_err("the append is refused");

    assert_eq!(error.reason.id(), "ledger_unwritable");
    assert_eq!(
        (error.class, error.to_string()),
        (
            Class::Unavailable,
            format!(
                "could not append the event to the ledger under its lock: could not append to {}: Permission denied (os error 13)",
                home.ledger().display()
            )
        )
    );
    assert_eq!(home.text(), "");
}

#[test]
fn a_torn_last_line_refuses_as_a_bug_and_appends_nothing() {
    let home = Home::new();
    let torn = "{\"task\":\"T1\"}\n{\"task\":\"T1\",\"ev";
    let mut merging = home.open(TABLE.lifecycle_from);
    let mut logging = home.open(None);
    home.write(torn);
    assert_eq!(
        refusal(home.append_with(&mut merging, "team-merge", QUEUED)),
        (
            Class::Bug,
            "the ledger's last line is torn at byte 14: append nothing until it is mended by hand"
                .to_owned()
        )
    );
    let refusing = home.append_with(&mut logging, "team-log", DONE);
    assert_eq!(refusal(refusing).0, Class::Bug);
    assert_eq!(home.text(), torn);
}

#[test]
fn a_torn_line_after_a_long_ledger_names_its_byte() {
    let home = Home::new();
    let filler = format!(
        "{{\"note\":\"{}\"}}\n",
        "z".repeat(usize::try_from(TAIL_BYTES).expect("small"))
    );
    let mut writer = home.open(TABLE.lifecycle_from);
    home.write(&format!("{filler}{{\"a\""));
    assert_eq!(
        refusal(home.append_with(&mut writer, "team-merge", QUEUED)).1,
        format!(
            "the ledger's last line is torn at byte {}: append nothing until it is mended by hand",
            filler.len()
        )
    );
}

#[test]
fn a_newer_version_last_line_is_unavailable_and_appends_nothing() {
    let home = Home::new();
    let text = "{\"task\":\"T1\"}\n{\"task\":\"T1\",\"v\":3,\"prev\":\"x\"}\n";
    let mut writer = home.open(TABLE.lifecycle_from);
    home.write(text);
    assert_eq!(
        refusal(home.append_with(&mut writer, "team-merge", QUEUED)),
        (
            Class::Unavailable,
            "line 2 is schema version 3, newer than this team-model's 2: build the current teamd"
                .to_owned()
        )
    );
    assert_eq!(home.text(), text);
}

#[test]
fn a_newer_version_line_above_the_last_one_refuses_the_append() {
    let home = Home::new();
    let text = "{\"ts\":\"2026-12-01T00:00:00Z\",\"task\":\"T1\",\"event\":\"opened\",\"v\":3}\n{\"task\":\"T2\"}\n";
    let mut writer = home.open(TABLE.lifecycle_from);
    home.write(text);
    assert_eq!(
        refusal(home.append_with(&mut writer, "team-log", DONE)).1,
        "line 1 is schema version 3, newer than this team-model's 2: build the current teamd"
    );
    assert_eq!(home.text(), text);
}

#[test]
fn a_refusing_writer_is_refused_from_lifecycle_from_on() {
    let home = Home::new();
    let mut writer = home.open(Some("2026-12-01T00:00:00Z"));
    let result = home.append_with(&mut writer, "team-log", DONE);
    assert_eq!(
        refusal(result),
        (
            Class::Refused,
            format!("refusing a ledger event: lifecycle: {DONE_PROBLEM}")
        )
    );
    assert!(!home.ledger().exists());
}

#[test]
fn before_lifecycle_from_or_with_none_each_problem_is_a_warning() {
    for (from, said) in [
        (Some("2026-12-02T00:00:00Z"), "2026-12-02T00:00:00Z"),
        (None, "not set yet"),
    ] {
        let home = Home::new();
        let appended = home
            .append_with(&mut home.open(from), "team-log", DONE)
            .expect("appended");
        assert_eq!(
            appended.warnings,
            vec![format!(
                "team-log: lifecycle: {DONE_PROBLEM} (logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, {said})"
            )]
        );
        assert_eq!(home.text(), format!("{}\n", chained(DONE, NOTHING)));
    }
}

#[test]
fn the_lifecycle_check_folds_the_tasks_own_lines_alone() {
    let home = Home::new();
    let opened = r#"{"ts":"2026-11-30T00:00:00Z","task":"T1","event":"opened","path":"small","project":"p","type":"feature","title":"t","branch":"b","base":"dev","base_sha":"s","worktree":"w"}"#;
    let other = r#"{"ts":"2026-11-30T00:00:00Z","task":"T12","event":"closed","note":"T1"}"#;
    home.write(&format!("{opened}\nnot json T1\n{other}\n"));
    let appended = home.append("team-log", DONE).expect("appended");
    assert_eq!(appended.warnings, Vec::<String>::new());
}

#[test]
fn a_non_refusing_writer_appends_whatever_the_lifecycle() {
    let home = Home::new();
    let appended = home
        .append("team-merge", &QUEUED.replace("T2", "T1"))
        .expect("appended");
    assert_eq!(appended.warnings, Vec::<String>::new());
}

#[test]
fn lifecycle_from_is_the_tables_unless_the_setting_gives_one() {
    assert_eq!(lifecycle_from(None), TABLE.lifecycle_from);
    assert_eq!(lifecycle_from(Some("")), TABLE.lifecycle_from);
    assert_eq!(lifecycle_from(Some("null")), None);
    assert_eq!(
        lifecycle_from(Some("2026-01-01T00:00:00Z")),
        Some("2026-01-01T00:00:00Z")
    );
}

#[test]
fn check_prints_each_line_compact_or_the_first_refusal() {
    let lines = format!("{QUEUED}\n\n{}\n", QUEUED.replace(",", ", "));
    assert_eq!(
        check("team-merge", &lines),
        Ok(vec![QUEUED.to_owned(), QUEUED.to_owned()])
    );
    let error = check(
        "team-merge",
        &format!("{QUEUED}\n{{\"task\":\"T1\"}}\n[1]\n"),
    )
    .expect_err("refused");
    assert_eq!(
        (error.class, error.to_string()),
        (
            Class::Refused,
            "refusing a ledger event: missing ts; missing event".to_owned()
        )
    );
    let error = check("team-merge", "{nope\n").expect_err("refused");
    assert_eq!(error.to_string(), "not a JSON object for the ledger: {nope");
    let error = check("team-merge", "[1]\n").expect_err("refused");
    assert_eq!(error.to_string(), "not a JSON object for the ledger: [1]");
    let error = check("team-merge", &format!("{QUEUED} {QUEUED}\n")).expect_err("refused");
    assert_eq!(
        error.to_string(),
        format!("not a JSON object for the ledger: {QUEUED} {QUEUED}")
    );
}

#[test]
fn check_contract_reports_contract_problems_and_chain_breaks_at_their_lines() {
    let home = Home::new();
    let legacy = r#"{"ts":"2026-10-01T00:00:00Z","task":"T1","event":"closed"}"#;
    let strict = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"closed"}"#;
    home.write(&format!("{legacy}\n\n"));
    home.append("team-merge", QUEUED).expect("appended");
    let text = format!("{}{strict}\n", home.text());
    home.write(&text);
    let report = check_contract(&home.platform, &home.ledger()).expect("the report");
    assert_eq!(
        serde_json::to_value(report).expect("JSON"),
        json!({
            "total": 4,
            "bad": [
                {"line": 2, "problems": ["not JSON"]},
                {"line": 4, "problems": [
                    "closed needs archive",
                    "closed needs returned",
                    "closed needs kept",
                    "carries no v after the chain began at line 3, so it was written outside the Rust append"
                ]}
            ]
        })
    );
}

#[test]
fn check_contract_of_a_clean_or_empty_ledger_has_nothing_bad() {
    let home = Home::new();
    home.write("");
    let report = check_contract(&home.platform, &home.ledger()).expect("the report");
    assert_eq!(
        serde_json::to_value(report).expect("JSON"),
        json!({"total": 0, "bad": []})
    );
}

#[test]
fn check_lifecycle_gives_the_tables_report_with_the_from_given() {
    let home = Home::new();
    home.write(&format!("{DONE}\n"));
    let report = check_lifecycle(&home.platform, &home.ledger(), Some("2026-01-01T00:00:00Z"))
        .expect("the report");
    assert_eq!(
        serde_json::to_value(report).expect("JSON"),
        json!({
            "total": 1,
            "from": "2026-01-01T00:00:00Z",
            "bad": [{"line": 1, "task": "T1", "event": "done", "ts": "2026-12-01T00:00:00Z", "problems": [DONE_PROBLEM]}]
        })
    );
    let report = check_lifecycle(&home.platform, &home.ledger(), None).expect("the report");
    assert_eq!(report.from, None);
}

#[test]
fn fold_gives_each_task_in_the_order_of_its_first_line() {
    let home = Home::new();
    let approved =
        r#"{"ts":"2026-12-01T00:00:02Z","task":"T2","event":"plan-approved","by":"coordinator"}"#;
    home.write(&format!(
        "{QUEUED}\n{DONE}\n[1]\n{{\"task\":7}}\nnot json\n{approved}\n"
    ));
    let folds = fold(&home.platform, &home.ledger()).expect("the fold");
    let t2: Vec<Value> = [QUEUED, approved]
        .iter()
        .map(|line| serde_json::from_str(line).expect("JSON"))
        .collect();
    let t1: Vec<Value> = vec![serde_json::from_str(DONE).expect("JSON")];
    let lines: Vec<String> = folds
        .iter()
        .map(|task| serde_json::to_string(task).expect("JSON"))
        .collect();
    assert_eq!(
        lines,
        vec![
            serde_json::to_string(&json!({
                "task": "T2",
                "lifecycle": TABLE.fold(&t2).to_json(),
                "plan_approval": Plan::fold(&t2).approval_json(),
            }))
            .expect("JSON"),
            serde_json::to_string(&json!({
                "task": "T1",
                "lifecycle": TABLE.fold(&t1).to_json(),
                "plan_approval": null,
            }))
            .expect("JSON"),
        ]
    );
    assert_ne!(folds[0].plan_approval, Value::Null);
}

#[test]
fn task_events_gives_one_tasks_lines_in_ledger_order_and_none_with_no_ledger() {
    let home = Home::new();
    assert_eq!(
        task_events(&home.platform, &home.ledger(), "T1").expect("no ledger"),
        Vec::<Value>::new()
    );
    let approved =
        r#"{"ts":"2026-12-01T00:00:02Z","task":"T2","event":"plan-approved","by":"coordinator"}"#;
    home.write(&format!(
        "{QUEUED}\n{DONE}\n[1]\n{{\"task\":7}}\nnot json\n{approved}\n"
    ));
    let t2: Vec<Value> = [QUEUED, approved]
        .iter()
        .map(|line| serde_json::from_str(line).expect("JSON"))
        .collect();
    assert_eq!(
        task_events(&home.platform, &home.ledger(), "T2").expect("T2's lines"),
        t2
    );
    assert_eq!(
        task_events(&home.platform, &home.ledger(), "T3").expect("no lines"),
        Vec::<Value>::new()
    );
    home.write("{\"task\":\"T1\",\"event\":\"x\",\"v\":3}\n");
    assert_eq!(
        task_events(&home.platform, &home.ledger(), "T1")
            .expect_err("a newer line")
            .class,
        Class::Unavailable
    );
}

#[test]
fn every_reader_refuses_a_newer_version_line() {
    let home = Home::new();
    home.write("{\"task\":\"T1\"}\n{\"task\":\"T1\",\"event\":\"x\",\"v\":3}\n");
    let words =
        "line 2 is schema version 3, newer than this team-model's 2: build the current teamd";
    let errors = [
        check_contract(&home.platform, &home.ledger()).map(|_| ()),
        check_lifecycle(&home.platform, &home.ledger(), None).map(|_| ()),
        fold(&home.platform, &home.ledger()).map(|_| ()),
    ];
    for error in errors {
        let error = error.expect_err("refused");
        assert_eq!(
            (error.class, error.to_string()),
            (Class::Unavailable, words.to_owned())
        );
        assert!(matches!(
            error.reason,
            Reason::NewerSchema {
                line: 2,
                version: 3
            }
        ));
    }
}

#[test]
fn every_reader_refuses_a_ledger_that_does_not_exist() {
    let home = Home::new();
    let path = home.ledger();
    let errors = [
        check_contract(&home.platform, &path).map(|_| ()),
        check_lifecycle(&home.platform, &path, None).map(|_| ()),
        fold(&home.platform, &path).map(|_| ()),
    ];
    for error in errors {
        let error = error.expect_err("refused");
        assert_eq!(
            (error.class, error.to_string()),
            (
                Class::Unavailable,
                format!("could not read {}: it does not exist", path.display())
            )
        );
    }
}
