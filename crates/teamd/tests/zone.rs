#![cfg(test)]

mod home;

use std::fs;
use std::sync::Arc;
use std::thread;

use home::{Engine, Home, door_job};
use serde_json::{Value, json};
use team_api::client::{Client, ClientError};
use team_api::wire::{DoorJobResult, ZoneSetAnswer, ZoneSetRequest};
use team_clock::{Clock, SystemClock, Timestamp};
use team_core::sessions::Listed;
use team_harness::listing::SessionListing;
use team_model::error::Class;
use team_platform::Platform;

const SESSION_ID: &str = "aaaa1111-0000-4000-8000-000000000000";
const RECORDED_WORKTREE: &str = "/home/someone/work/T1";
const THE_FILE: &str = "zone.json";
const THE_DIGEST: &str = "assistant/digest.json";

fn message() -> String {
    format!("15{}1", "0".repeat(16))
}

enum Session<'name> {
    CommandLine,
    Named(&'name str),
    Worker(&'name str),
}

impl Home {
    fn write(&self, name: &str, text: &str) {
        let path = self.records().join(name);
        fs::create_dir_all(path.parent().expect("a parent")).expect("its directory");
        fs::write(path, text).expect("the file");
    }

    fn read(&self, name: &str) -> Option<String> {
        fs::read_to_string(self.records().join(name)).ok()
    }

    fn json(&self, name: &str) -> Value {
        serde_json::from_str(&self.read(name).expect("the file")).expect("its JSON")
    }
}

fn zone_home() -> Home {
    let home = Home::new();
    home.registry(&[("proj", "")]);
    home.write(
        "projects/proj/real-data-markers.json",
        r#"{"schema": "team-real-data-markers/1", "markers": []}"#,
    );
    home.released();
    home
}

fn launches(home: &Home, role: &str) {
    let ledger = [
        json!({"ts": "2026-12-07T10:00:00Z", "task": "T1", "event": "opened", "project": "proj",
            "path": "feature", "type": "feat", "title": "X", "branch": "feat/T1-x", "base": "dev",
            "base_sha": "0123456", "worktree": RECORDED_WORKTREE}),
        json!({"ts": "2026-12-07T10:00:04Z", "task": "T1", "event": "launch", "role": role,
            "session": "aaaa1111", "toolkits": [], "worktree": RECORDED_WORKTREE}),
    ]
    .iter()
    .map(|line| format!("{line}\n"))
    .collect::<String>();
    home.write_ledger(&ledger);
}

fn serve(home: &Home, session: &Session) -> Engine {
    let name = match session {
        Session::CommandLine => None,
        Session::Named(name) => Some(*name),
        Session::Worker(role) => {
            launches(home, role);
            Some("T1-worker")
        }
    };
    let listing = name.map(|name| {
        json!({"id": "aaaa1111", "name": name, "state": "working", "sessionId": SESSION_ID,
            "pid": std::process::id()})
    });
    home.serve_with(&[], |parts| {
        parts.observe = Arc::new(move || {
            Ok(listing
                .iter()
                .map(|listing| Listed {
                    listing: SessionListing::from_value(listing).expect("a listing"),
                    transcript: None,
                })
                .collect())
        });
    })
}

fn set(engine: &Engine, zone: &str) -> Result<ZoneSetAnswer, ClientError> {
    engine.client().zone_set(&request(zone, None, None))
}

fn request(zone: &str, machine: Option<&str>, from: Option<&str>) -> ZoneSetRequest {
    ZoneSetRequest {
        zone: zone.to_owned(),
        machine: machine.map(str::to_owned),
        from: from.map(str::to_owned),
    }
}

fn assert_refused(error: &ClientError, words: &str) {
    assert_eq!(
        (error.class(), error.to_string()),
        (Class::Refused, words.to_owned())
    );
}

fn hours_ago(hours: i64) -> String {
    let at = Timestamp::from_second(SystemClock.now().as_second() - hours * 3600).expect("a time");
    format!("{at:.0}")
}

fn found(from_owner: bool, edited: bool, created: &str) -> Value {
    json!({
        "read": "found",
        "from_owner": from_owner,
        "author": if from_owner { "daniel (111)" } else { "bot (7)" },
        "place": {"conversation": {"door": "discord", "id": "900"}, "role": "assistant"},
        "created": created,
        "edited": edited,
        "content": "Set my zone to Asia/Taipei.",
    })
}

fn set_on_message(engine: &Engine, zone: &str, read: &Value) -> Result<ZoneSetAnswer, ClientError> {
    let (door, mut jobs) = engine.door();
    let runtime = engine.platform().runtime_dir();
    let records = engine.home().clone();
    let asked = request(zone, None, Some(&message()));
    let caller = thread::spawn(move || Client::connect(&runtime, &records)?.zone_set(&asked));
    let job = door_job(&door, &mut jobs);
    assert_eq!(
        job.work.fields().expect("its fields")["message"],
        json!({"door": "discord", "id": message()})
    );
    door.door_result(
        &job.id,
        &DoorJobResult(read.as_object().expect("an object").clone()),
    )
    .expect("the result is taken");
    caller.join().expect("the caller ends")
}

fn unchanged(home: &Home, zone: Option<&str>, digest: Option<&str>) {
    assert_eq!(home.read(THE_FILE).as_deref(), zone);
    assert_eq!(home.read(THE_DIGEST).as_deref(), digest);
}

const OLD_ZONE: &str =
    "{\n  \"zone\": \"Pacific/Kiritimati\",\n  \"machines\": {\"box-2\": \"Europe/Paris\"}\n}\n";
const OLD_DIGEST: &str = "{\"zone\": \"Pacific/Kiritimati\", \"times\": {\"wake\": \"07:00\"}}\n";

#[test]
fn daniels_set_from_their_command_line_writes_the_zone_and_keeps_the_machines() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    let engine = serve(&home, &Session::CommandLine);
    let answer = set(&engine, "Pacific/Pago_Pago").expect("the set");
    assert_eq!(
        home.json(THE_FILE),
        json!({"zone": "Pacific/Pago_Pago", "machines": {"box-2": "Europe/Paris"}})
    );
    assert_eq!(
        answer.push.message,
        "chore: Daniel's zone Pacific/Pago_Pago"
    );
    assert_eq!(answer.push.paths, [THE_FILE]);
    assert!(
        answer.lines[0].starts_with("Daniel's zone: Pacific/Kiritimati -> Pacific/Pago_Pago; now ")
            && answer.lines[0].ends_with(" Pacific/Pago_Pago"),
        "{:?}",
        answer.lines
    );
    assert!(
        answer.lines[1].starts_with("the day is now "),
        "{:?}",
        answer.lines
    );
    assert_eq!(answer.lines.len(), 2);
}

#[test]
fn a_first_set_with_no_zone_json_writes_one_with_empty_machines() {
    let home = zone_home();
    let engine = serve(&home, &Session::CommandLine);
    let answer = set(&engine, "Asia/Taipei").expect("the set");
    assert_eq!(
        home.json(THE_FILE),
        json!({"zone": "Asia/Taipei", "machines": {}})
    );
    assert_eq!(answer.push.paths, [THE_FILE]);
    assert!(
        answer.lines[0].starts_with("Daniel's zone: "),
        "{:?}",
        answer.lines
    );
}

#[test]
fn a_machine_set_changes_that_machines_zone_alone() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    home.write(THE_DIGEST, OLD_DIGEST);
    let engine = serve(&home, &Session::CommandLine);
    let answer = engine
        .client()
        .zone_set(&request("Asia/Taipei", Some("box-1"), None))
        .expect("the set");
    assert_eq!(
        home.json(THE_FILE),
        json!({"zone": "Pacific/Kiritimati",
            "machines": {"box-2": "Europe/Paris", "box-1": "Asia/Taipei"}})
    );
    assert_eq!(home.read(THE_DIGEST).as_deref(), Some(OLD_DIGEST));
    assert_eq!(answer.lines, ["box-1's intended zone: none -> Asia/Taipei"]);
    assert_eq!(
        answer.push.message,
        "chore: box-1's intended zone Asia/Taipei"
    );
    assert_eq!(answer.push.paths, [THE_FILE]);
    let again = engine
        .client()
        .zone_set(&request("Asia/Tokyo", Some("box-1"), None))
        .expect("the second set");
    assert_eq!(
        again.lines,
        ["box-1's intended zone: Asia/Taipei -> Asia/Tokyo"]
    );
}

#[test]
fn a_machine_set_with_no_zone_json_writes_nothing_and_says_to_set_daniels_zone_first() {
    let home = zone_home();
    let engine = serve(&home, &Session::CommandLine);
    let refused = engine
        .client()
        .zone_set(&request("Asia/Taipei", Some("box-1"), None))
        .expect_err("a machine's zone before Daniel's");
    assert_refused(
        &refused,
        "zone.json does not exist yet, so Daniel's zone is not set: run team zone set <zone> first",
    );
    unchanged(&home, None, None);
}

#[test]
fn a_machine_set_over_a_broken_zone_json_is_refused_naming_its_fix() {
    for (text, fault, fix) in [
        (
            "{\"zone\": \"Mars/Olympus\"}\n",
            "zone.json: zone: \"Mars/Olympus\" is not an IANA zone name",
            ": run team zone set <zone> first",
        ),
        (
            "{\"zone\": \"Asia/Taipei\", \"machines\": {\"box-2\": \"Taipei\"}}\n",
            "zone.json: machines.box-2: ",
            ": fix it by hand in the records, then run team zone set",
        ),
    ] {
        let home = zone_home();
        home.write(THE_FILE, text);
        let engine = serve(&home, &Session::CommandLine);
        let refused = engine
            .client()
            .zone_set(&request("Asia/Taipei", Some("box-2"), None))
            .expect_err("a machine's zone in a broken file");
        assert_eq!(refused.class(), Class::Refused, "{refused}");
        let words = refused.to_string();
        assert!(words.starts_with(fault) && words.ends_with(fix), "{words}");
        assert_eq!(home.read(THE_FILE).as_deref(), Some(text));
    }
}

#[test]
fn a_set_drops_the_digests_zone_key_and_keeps_its_times() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    home.write(THE_DIGEST, OLD_DIGEST);
    let engine = serve(&home, &Session::CommandLine);
    let answer = set(&engine, "Asia/Taipei").expect("the set");
    assert_eq!(home.json(THE_DIGEST), json!({"times": {"wake": "07:00"}}));
    assert_eq!(answer.push.paths, [THE_FILE, THE_DIGEST]);
}

#[test]
fn two_sets_at_once_leave_one_whole_file_holding_one_of_the_two_zones() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    let engine = serve(&home, &Session::CommandLine);
    let zones = ["Asia/Taipei", "Europe/Paris"];
    thread::scope(|scope| {
        let runs: Vec<_> = zones
            .iter()
            .map(|zone| scope.spawn(|| set(&engine, zone)))
            .collect();
        for run in runs {
            run.join().expect("a set ends").expect("the set");
        }
    });
    let file = home.json(THE_FILE);
    assert!(
        zones.contains(&file["zone"].as_str().expect("a zone")),
        "{file}"
    );
    assert_eq!(file["machines"], json!({"box-2": "Europe/Paris"}));
    let leftovers: Vec<_> = fs::read_dir(home.records())
        .expect("the team home")
        .map(|entry| entry.expect("an entry").file_name())
        .filter(|name| name.to_string_lossy().contains("zone.json."))
        .collect();
    assert!(leftovers.is_empty(), "{leftovers:?}");
}

#[test]
fn an_unknown_zone_or_an_offset_is_refused_with_nothing_written() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    home.write(THE_DIGEST, OLD_DIGEST);
    let engine = serve(&home, &Session::CommandLine);
    for zone in [
        "Mars/Olympus",
        "+08:00",
        "Taipei",
        "Asia/Taipei ",
        "",
        "asia/taipei",
        "ASIA/TAIPEI",
        "Etc/Unknown",
    ] {
        let refused = set(&engine, zone).expect_err("a zone teamd cannot use");
        assert_eq!(refused.class(), Class::Refused, "{zone:?}: {refused}");
        unchanged(&home, Some(OLD_ZONE), Some(OLD_DIGEST));
    }
}

#[test]
fn a_set_replaces_an_old_zone_that_is_no_longer_a_zone_and_keeps_the_machines() {
    let home = zone_home();
    home.write(
        THE_FILE,
        "{\"zone\": \"Mars/Olympus\", \"machines\": {\"box-2\": \"Europe/Paris\"}}\n",
    );
    let engine = serve(&home, &Session::CommandLine);
    let answer = set(&engine, "Asia/Taipei").expect("the set");
    assert_eq!(
        home.json(THE_FILE),
        json!({"zone": "Asia/Taipei", "machines": {"box-2": "Europe/Paris"}})
    );
    assert!(
        answer.lines[0].starts_with(
            "Daniel's zone: zone.json: zone: \"Mars/Olympus\" is not an IANA zone name"
        ) && answer.lines[0].contains(" -> Asia/Taipei; now "),
        "{:?}",
        answer.lines
    );
    assert_eq!(answer.push.paths, [THE_FILE]);
}

#[test]
fn a_set_does_not_carry_another_fault_of_zone_json_into_the_new_file() {
    let home = zone_home();
    let both = "{\"zone\": \"Mars/Olympus\", \"machines\": {\"box-2\": \"Taipei\"}}\n";
    home.write(THE_FILE, both);
    let engine = serve(&home, &Session::CommandLine);
    let refused = set(&engine, "Asia/Taipei").expect_err("a file with two faults");
    assert_eq!(refused.class(), Class::Refused, "{refused}");
    assert!(
        refused.to_string().contains("machines.box-2")
            && refused.to_string().contains("fix it by hand"),
        "{refused}"
    );
    assert_eq!(home.read(THE_FILE).as_deref(), Some(both));
}

#[test]
fn a_work_session_is_refused_in_the_coordinators_words_with_nothing_written() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    let engine = serve(&home, &Session::Worker("builder"));
    let refused = set(&engine, "Asia/Taipei").expect_err("a builder's set");
    assert_refused(
        &refused,
        "a builder session keeps no zone: that is the coordinator's; send it your message",
    );
    unchanged(&home, Some(OLD_ZONE), None);
}

#[test]
fn the_coordinator_is_refused_with_nothing_written() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    let engine = serve(&home, &Session::Named("coordinator"));
    let refused = set(&engine, "Asia/Taipei").expect_err("the coordinator's set");
    assert_eq!(refused.class(), Class::Refused);
    assert!(
        refused
            .to_string()
            .starts_with("a coordinator session keeps no zone"),
        "{refused}"
    );
    unchanged(&home, Some(OLD_ZONE), None);
}

#[test]
fn the_assistant_with_no_from_is_refused_with_nothing_written() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    let engine = serve(&home, &Session::Named("assistant"));
    let refused = set(&engine, "Asia/Taipei").expect_err("the assistant's set");
    assert_refused(
        &refused,
        "the assistant sets Daniel's zone only on Daniel's own message: pass --from <the message's id>",
    );
    unchanged(&home, Some(OLD_ZONE), None);
}

#[test]
fn the_assistant_sets_the_zone_on_daniels_own_unedited_recent_message() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    let engine = serve(&home, &Session::Named("assistant"));
    let answer = set_on_message(&engine, "Asia/Taipei", &found(true, false, &hours_ago(2)))
        .expect("the set");
    assert_eq!(
        home.json(THE_FILE),
        json!({"zone": "Asia/Taipei", "machines": {"box-2": "Europe/Paris"}})
    );
    assert_eq!(answer.push.message, "chore: Daniel's zone Asia/Taipei");
}

#[test]
fn the_assistant_is_refused_on_a_message_not_daniels_edited_too_old_or_under_another_channel() {
    let mut under_another_channel = found(true, false, &hours_ago(1));
    under_another_channel["place"]["role"] = json!("other");
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    home.write(THE_DIGEST, OLD_DIGEST);
    let engine = serve(&home, &Session::Named("assistant"));
    for (read, words) in [
        (
            found(false, false, &hours_ago(1)),
            format!(
                "message {} is not Daniel's: its author is bot (7)",
                message()
            ),
        ),
        (
            found(true, true, &hours_ago(1)),
            format!(
                "message {} was edited, so it is not the text Daniel sent; ask for the word again in a new message",
                message()
            ),
        ),
        (
            found(true, false, &hours_ago(30)),
            "was sent before".to_owned(),
        ),
        (
            under_another_channel,
            format!(
                "message {} is in conversation 900 (another channel), and Daniel's word to the assistant counts only in #assistant or a conversation under it, or a topic's conversation",
                message()
            ),
        ),
    ] {
        let refused =
            set_on_message(&engine, "Asia/Taipei", &read).expect_err("a message that is no word");
        assert_eq!(refused.class(), Class::Refused, "{refused}");
        assert!(
            refused.to_string().contains(&words),
            "{refused} does not hold {words}"
        );
        unchanged(&home, Some(OLD_ZONE), Some(OLD_DIGEST));
    }
}

#[test]
fn a_machine_not_holding_the_lease_is_refused_with_nothing_written() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    home.held_by("box-2");
    let engine = serve(&home, &Session::CommandLine);
    let refused = set(&engine, "Asia/Taipei").expect_err("a set off the lease");
    assert_eq!(refused.class(), Class::Refused);
    assert!(
        refused
            .to_string()
            .starts_with("box-1 no longer holds the lease: origin names box-2"),
        "{refused}"
    );
    assert!(
        refused
            .to_string()
            .ends_with("a machine that lost the lease sets no zone"),
        "{refused}"
    );
    unchanged(&home, Some(OLD_ZONE), None);
}

#[test]
fn a_fenced_machine_is_refused_with_the_fences_words_and_nothing_is_written() {
    let home = zone_home();
    home.write(THE_FILE, OLD_ZONE);
    home.fence("2026-12-01T09:00:00Z");
    let engine = serve(&home, &Session::CommandLine);
    let refused = set(&engine, "Asia/Taipei").expect_err("a set on a fenced machine");
    assert_refused(
        &refused,
        "box-1 is fenced since 2026-12-01T09:00:00Z (holder seen box-2, epoch 4): a fenced machine sets no zone",
    );
    unchanged(&home, Some(OLD_ZONE), None);
}
