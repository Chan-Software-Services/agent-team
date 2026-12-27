#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError, Events};
use team_api::wire::{DoorJob, DoorJobResult, StreamFrame, ZoneSetAnswer, ZoneSetRequest};
use team_clock::{Clock, SystemClock, Timestamp};
use team_model::error::Class;
use team_model::lease::{Lease, PROBE, Probe, State};
use tempfile::TempDir;

const START_WAIT: Duration = Duration::from_secs(20);
const END_WAIT: Duration = Duration::from_secs(20);
const SESSION_ID: &str = "aaaa1111-0000-4000-8000-000000000000";
const RECORDED_WORKTREE: &str = "/home/someone/work/T1";
const THE_FILE: &str = "zone.json";
const THE_DIGEST: &str = "assistant/digest.json";

fn message() -> String {
    format!("15{}1", "0".repeat(16))
}

struct Home {
    root: PathBuf,
    _dir: TempDir,
}

enum Session<'name> {
    CommandLine,
    Named(&'name str),
    Worker(&'name str),
}

impl Home {
    fn new(session: &Session) -> Home {
        let dir = common::home();
        let root = dir.path().to_path_buf();
        fs::create_dir_all(root.join("records/projects/proj")).expect("the team home");
        fs::create_dir_all(common::xdg_runtime_dir(&root)).expect("the runtime directory");
        let home = Home { root, _dir: dir };
        home.scannable();
        home.launches(session);
        home.stub_claude(session);
        home.probed(None);
        home
    }

    fn scannable(&self) {
        let config = self.root.join(".config/agent-team");
        fs::create_dir_all(&config).expect("the config directory");
        let details = config.join("owner-details.json");
        fs::write(
            &details,
            r#"{"schema": "team-owner-details/1", "details": []}"#,
        )
        .expect("the owner's details");
        fs::set_permissions(&details, fs::Permissions::from_mode(0o600)).expect("their mode");
        fs::write(config.join("machine"), "box-1\n").expect("the machine");
        fs::write(
            self.records().join("projects.toml"),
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
        fs::write(
            self.records().join("projects/proj/real-data-markers.json"),
            r#"{"schema": "team-real-data-markers/1", "markers": []}"#,
        )
        .expect("its markers");
    }

    fn launches(&self, session: &Session) {
        let Session::Worker(role) = session else {
            return;
        };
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
        fs::write(self.records().join("ledger.jsonl"), ledger).expect("the ledger");
    }

    fn stub_claude(&self, session: &Session) {
        let name = match session {
            Session::CommandLine => None,
            Session::Named(name) => Some(*name),
            Session::Worker(_) => Some("T1-worker"),
        };
        let list = match name {
            Some(name) => json!([
                {"id": "aaaa1111", "name": name, "state": "working", "sessionId": SESSION_ID,
                    "pid": std::process::id()},
            ]),
            None => json!([]),
        };
        let bin = self.bin();
        fs::create_dir_all(&bin).expect("the stub directory");
        let claude = bin.join("claude");
        fs::write(&claude, format!("#!/bin/sh\nprintf '%s\\n' '{list}'\n")).expect("the stub");
        fs::set_permissions(&claude, fs::Permissions::from_mode(0o755)).expect("its mode");
    }

    fn probed(&self, holder: Option<&str>) {
        let state = self.state();
        fs::create_dir_all(&state).expect("the state directory");
        let now = format!("{:.0}", SystemClock.now());
        let probe = Probe {
            checked_at: now.clone(),
            reachable: true,
            tip: holder.map(|_| "0123456789abcdef".to_owned()),
            lease: holder.map(|holder| Lease {
                holder: Some(holder.to_owned()),
                epoch: 4,
                state: State::Held,
                taken_at: Some(now.clone()),
                renewed_at: Some(now),
                ttl_minutes: 60,
                stolen_from: None,
                anchor: None,
            }),
            unchanged_seconds: 0,
        };
        fs::write(
            state.join(PROBE),
            serde_json::to_vec(&probe).expect("the probe's bytes"),
        )
        .expect("the probe");
    }

    fn fence(&self, since: &str) {
        fs::create_dir_all(self.state()).expect("the state directory");
        fs::write(
            self.state().join("fenced"),
            json!({"since": since, "holder": "box-2", "epoch": 4}).to_string(),
        )
        .expect("the fence");
    }

    fn state(&self) -> PathBuf {
        self.root.join(".local/state/agent-team")
    }

    fn bin(&self) -> PathBuf {
        self.root.join("bin")
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn agent_runtime(&self) -> PathBuf {
        common::runtime_dir(&self.root)
    }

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

    fn command(&self, arguments: &[&str]) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
        command
            .args(arguments)
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .envs(common::team_cli_env())
            .env(
                "PATH",
                format!(
                    "{}:{}",
                    self.bin().display(),
                    std::env::var("PATH").expect("the tests' PATH")
                ),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        command
    }

    fn token(&self) -> String {
        let made = self
            .command(&["door", "token", "--door", "discord"])
            .output()
            .expect("teamd door token runs");
        assert!(
            made.status.success(),
            "{}",
            String::from_utf8_lossy(&made.stderr)
        );
        fs::read_to_string(self.state().join("doors/discord.token"))
            .expect("the token")
            .trim()
            .to_owned()
    }

    fn serve(&self) -> Service {
        let child = self
            .command(&[
                "serve",
                "--no-inbox",
                "--no-lease-watch",
                "--idle-exit",
                "60",
            ])
            .spawn()
            .expect("teamd serve starts");
        let mut service = Service { child };
        let started = Instant::now();
        loop {
            if Client::connect(&self.agent_runtime(), &self.records()).is_ok() {
                return service;
            }
            if let Some(status) = service.child.try_wait().expect("the service's state") {
                panic!("teamd serve ended with {status} before answering");
            }
            assert!(started.elapsed() < START_WAIT, "teamd serve did not answer");
            thread::sleep(Duration::from_millis(20));
        }
    }

    fn client(&self) -> Client {
        Client::connect(&self.agent_runtime(), &self.records()).expect("the client")
    }

    fn set(&self, zone: &str) -> Result<ZoneSetAnswer, ClientError> {
        self.client().zone_set(&request(zone, None, None))
    }
}

struct Service {
    child: Child,
}

impl Drop for Service {
    fn drop(&mut self) {
        let _ = Command::new("kill")
            .args(["-TERM", &self.child.id().to_string()])
            .status();
        let started = Instant::now();
        while self.child.try_wait().ok().flatten().is_none() && started.elapsed() < END_WAIT {
            thread::sleep(Duration::from_millis(20));
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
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

fn door_job(door: &Client, events: &mut Events) -> DoorJob {
    loop {
        match door
            .next_frame(events, Duration::from_secs(60))
            .expect("a frame")
        {
            Some(StreamFrame::Job { data }) => return data,
            Some(StreamFrame::Ledger { .. }) => {}
            None => panic!("the door's stream ended"),
        }
    }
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

fn set_on_message(
    home: &Home,
    token: &str,
    zone: &str,
    read: &Value,
) -> Result<ZoneSetAnswer, ClientError> {
    let door =
        Client::connect_as_door(&home.agent_runtime(), &home.records(), token).expect("the door");
    let mut jobs = door.events(None).expect("the door's stream");
    let runtime = home.agent_runtime();
    let records = home.records();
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
    let home = Home::new(&Session::CommandLine);
    home.write(THE_FILE, OLD_ZONE);
    let _service = home.serve();
    let answer = home.set("Pacific/Pago_Pago").expect("the set");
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
    let home = Home::new(&Session::CommandLine);
    let _service = home.serve();
    let answer = home.set("Asia/Taipei").expect("the set");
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
    let home = Home::new(&Session::CommandLine);
    home.write(THE_FILE, OLD_ZONE);
    home.write(THE_DIGEST, OLD_DIGEST);
    let _service = home.serve();
    let answer = home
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
    let again = home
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
    let home = Home::new(&Session::CommandLine);
    let _service = home.serve();
    let refused = home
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
        let home = Home::new(&Session::CommandLine);
        home.write(THE_FILE, text);
        let _service = home.serve();
        let refused = home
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
    let home = Home::new(&Session::CommandLine);
    home.write(THE_FILE, OLD_ZONE);
    home.write(THE_DIGEST, OLD_DIGEST);
    let _service = home.serve();
    let answer = home.set("Asia/Taipei").expect("the set");
    assert_eq!(home.json(THE_DIGEST), json!({"times": {"wake": "07:00"}}));
    assert_eq!(answer.push.paths, [THE_FILE, THE_DIGEST]);
}

#[test]
fn two_sets_at_once_leave_one_whole_file_holding_one_of_the_two_zones() {
    let home = Home::new(&Session::CommandLine);
    home.write(THE_FILE, OLD_ZONE);
    let _service = home.serve();
    let zones = ["Asia/Taipei", "Europe/Paris"];
    thread::scope(|scope| {
        let runs: Vec<_> = zones
            .iter()
            .map(|zone| scope.spawn(|| home.set(zone)))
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
    let home = Home::new(&Session::CommandLine);
    home.write(THE_FILE, OLD_ZONE);
    home.write(THE_DIGEST, OLD_DIGEST);
    let _service = home.serve();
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
        let refused = home.set(zone).expect_err("a zone teamd cannot use");
        assert_eq!(refused.class(), Class::Refused, "{zone:?}: {refused}");
        unchanged(&home, Some(OLD_ZONE), Some(OLD_DIGEST));
    }
}

#[test]
fn a_set_replaces_an_old_zone_that_is_no_longer_a_zone_and_keeps_the_machines() {
    let home = Home::new(&Session::CommandLine);
    home.write(
        THE_FILE,
        "{\"zone\": \"Mars/Olympus\", \"machines\": {\"box-2\": \"Europe/Paris\"}}\n",
    );
    let _service = home.serve();
    let answer = home.set("Asia/Taipei").expect("the set");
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
    let home = Home::new(&Session::CommandLine);
    let both = "{\"zone\": \"Mars/Olympus\", \"machines\": {\"box-2\": \"Taipei\"}}\n";
    home.write(THE_FILE, both);
    let _service = home.serve();
    let refused = home.set("Asia/Taipei").expect_err("a file with two faults");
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
    let home = Home::new(&Session::Worker("builder"));
    home.write(THE_FILE, OLD_ZONE);
    let _service = home.serve();
    let refused = home.set("Asia/Taipei").expect_err("a builder's set");
    assert_refused(
        &refused,
        "a builder session keeps no zone: that is the coordinator's; send it your message",
    );
    unchanged(&home, Some(OLD_ZONE), None);
}

#[test]
fn the_coordinator_is_refused_with_nothing_written() {
    let home = Home::new(&Session::Named("coordinator"));
    home.write(THE_FILE, OLD_ZONE);
    let _service = home.serve();
    let refused = home.set("Asia/Taipei").expect_err("the coordinator's set");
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
    let home = Home::new(&Session::Named("assistant"));
    home.write(THE_FILE, OLD_ZONE);
    let _service = home.serve();
    let refused = home.set("Asia/Taipei").expect_err("the assistant's set");
    assert_refused(
        &refused,
        "the assistant sets Daniel's zone only on Daniel's own message: pass --from <the message's id>",
    );
    unchanged(&home, Some(OLD_ZONE), None);
}

#[test]
fn the_assistant_sets_the_zone_on_daniels_own_unedited_recent_message() {
    let home = Home::new(&Session::Named("assistant"));
    home.write(THE_FILE, OLD_ZONE);
    let token = home.token();
    let _service = home.serve();
    let answer = set_on_message(
        &home,
        &token,
        "Asia/Taipei",
        &found(true, false, &hours_ago(2)),
    )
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
    let home = Home::new(&Session::Named("assistant"));
    home.write(THE_FILE, OLD_ZONE);
    home.write(THE_DIGEST, OLD_DIGEST);
    let token = home.token();
    let _service = home.serve();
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
        let refused = set_on_message(&home, &token, "Asia/Taipei", &read)
            .expect_err("a message that is no word");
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
    let home = Home::new(&Session::CommandLine);
    home.write(THE_FILE, OLD_ZONE);
    home.probed(Some("box-2"));
    let _service = home.serve();
    let refused = home.set("Asia/Taipei").expect_err("a set off the lease");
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
    let home = Home::new(&Session::CommandLine);
    home.write(THE_FILE, OLD_ZONE);
    home.fence("2026-12-01T09:00:00Z");
    let _service = home.serve();
    let refused = home
        .set("Asia/Taipei")
        .expect_err("a set on a fenced machine");
    assert_refused(
        &refused,
        "box-1 is fenced since 2026-12-01T09:00:00Z (holder seen box-2, epoch 4): a fenced machine sets no zone",
    );
    unchanged(&home, Some(OLD_ZONE), None);
}
