#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError, Events};
use team_api::wire::{
    AnswerAskRequest, DoorJobKind, DoorJobResult, PreferenceProposeRequest, PreferenceSettleAnswer,
    PreferenceSettleRequest, StreamFrame,
};
use team_core::ledger::ledger_path;
use tempfile::TempDir;

const WAIT: Duration = Duration::from_secs(20);
const THREE: &str = r#"
[[preference]]
topic = "code"
projects = ["proj"]
text = "Name a constant for what its number means."
words = "call it by what it means"
said = "2026-12-01"
source = "1001"

[[preference]]
topic = "writing"
projects = ["all"]
text = "Write a plain dash."
words = ""
said = 2026-12-02
source = "a note in notes.md"

[[preference]]
topic = "tools-and-cost"
projects = ["proj", "other"]
text = "Run one test file at a time."
words = "one at a time, please"
said = "2026-12-03"
source = "1003"
"#;

fn stub(path: &Path, script: &str) {
    fs::create_dir_all(path.parent().expect("its directory")).expect("the directory");
    fs::write(path, format!("#!/bin/sh\n{script}\n")).expect("the stub");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("its mode");
}

const DISCORD_EPOCH_MS: u64 = 1_420_070_400_000;

const fn message_id(milliseconds: u64, sequence: u64) -> u64 {
    ((milliseconds - DISCORD_EPOCH_MS) << 22) + sequence
}

const QUESTION: u64 = message_id(1_793_195_476_293, 5);
const REPLY: u64 = message_id(1_793_195_476_293, 99);
const QUESTION_TIME: &str = "2026-10-28T13:51:16Z";
const REPLY_TIME: &str = "2026-10-28T13:52:00Z";

const LATER: &str = "2099-01-01T00:00:00Z";

fn team_ask(id: &str, question: u64) -> Value {
    team_ask_numbered("request/team/0a1b2c", id, question)
}

fn team_ask_numbered(item: &str, id: &str, question: u64) -> Value {
    json!({"ts": QUESTION_TIME, "task": "team", "event": "item-opened",
        "item": item, "kind": "request", "owes": "daniel",
        "waits": "coordinator", "text": "3 preferences", "where": format!("Discord {question}"),
        "since": QUESTION_TIME, "key": format!("ask {id}")})
}

fn opened_task() -> Value {
    json!({"ts": "2026-10-28T13:00:00Z", "task": "T1", "event": "opened", "project": "proj",
        "path": "feature", "type": "feat", "title": "X", "branch": "feat/T1-x", "base": "dev",
        "base_sha": "0123456", "worktree": "/nowhere"})
}

fn task_asked(id: &str) -> Value {
    json!({"ts": QUESTION_TIME, "task": "T1", "event": "asked", "id": id, "text": "Which?",
        "tickets": [], "message": {"door": "discord", "id": QUESTION.to_string()}})
}

struct Door {
    client: Client,
    events: Events,
}

impl Door {
    fn reads(&mut self, content: &str) {
        self.reads_with(content, |_| {});
    }

    fn reads_with(&mut self, content: &str, unlike: fn(&mut Value)) {
        let job = loop {
            match self
                .client
                .next_frame(&mut self.events, WAIT)
                .expect("a frame")
            {
                Some(StreamFrame::Job { data }) => break data,
                Some(StreamFrame::Ledger { .. }) => {}
                None => panic!("the door's stream ended"),
            }
        };
        assert_eq!(job.kind(), DoorJobKind::ReadSource);
        let since = job.work.fields().expect("its fields").get("since").cloned();
        let mut found = json!({
            "read": "found",
            "from_owner": true,
            "author": "daniel (111)",
            "place": {"conversation": {"door": "discord", "id": "900"}, "role": "coordinator"},
            "created": REPLY_TIME,
            "edited": false,
            "content": content,
        });
        if let Some(since) = since {
            found["since"] = json!(QUESTION_TIME);
            assert_eq!(since["id"], QUESTION.to_string());
        }
        unlike(&mut found);
        let result = DoorJobResult(found.as_object().expect("an object").clone());
        self.client
            .door_result(&job.id, &result)
            .expect("the result");
    }
}

struct Home {
    root: PathBuf,
    _removed_on_drop: TempDir,
}

struct Served {
    service: Child,
    client: Client,
}

impl Drop for Served {
    fn drop(&mut self) {
        let _ignored = self.service.kill();
        let _ignored = self.service.wait();
    }
}

impl Home {
    fn new(events: &[Value]) -> Home {
        let directory = common::home();
        let root = directory.path().to_path_buf();
        for made in [
            "records",
            "code/bin/lib",
            "bin",
            ".config/agent-team",
            ".local/state/agent-team",
        ] {
            fs::create_dir_all(root.join(made)).expect("the directory");
        }
        fs::create_dir_all(common::xdg_runtime_dir(&root)).expect("the runtime directory");
        fs::write(root.join(".config/agent-team/machine"), "m1\n").expect("the machine");
        let home = Home {
            root,
            _removed_on_drop: directory,
        };
        stub(&home.root.join("bin/claude"), "printf '%s\\n' '[]'");
        common::write_registry(&home.records(), &[("proj", ""), ("other", "")]);
        stub(
            &home.root.join("code/bin/lib/content-scan"),
            "printf '%s\\n' \"$*\" >>\"$HOME/scanned\"\nfor word; do last=$word; done\nif grep -q REFUSE \"$last\"; then echo 'content-scan checks: secrets; refused at secrets:x.' >&2; exit 2; fi",
        );
        let at = format!("{:.0}", team_clock::Timestamp::now());
        let state = |name: &str, record: &Value| {
            fs::write(
                home.root.join(".local/state/agent-team").join(name),
                record.to_string(),
            )
            .expect("the state file");
        };
        state(
            "probe.json",
            &json!({"checked_at": at, "reachable": true, "tip": null, "lease": null}),
        );
        state(
            "lease.json",
            &json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": "held",
                "taken_at": at, "written_at": at}),
        );
        let text: String = events.iter().map(|event| format!("{event}\n")).collect();
        fs::write(ledger_path(&home.records()), text).expect("the ledger");
        home
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn scanned(&self) -> String {
        fs::read_to_string(self.root.join("scanned")).unwrap_or_default()
    }

    fn events(&self, kind: &str) -> Vec<Value> {
        fs::read_to_string(ledger_path(&self.records()))
            .unwrap_or_default()
            .lines()
            .map(|line| serde_json::from_str::<Value>(line).expect("a ledger line"))
            .filter(|event| event["event"] == kind)
            .map(|mut event| {
                if let Some(fields) = event.as_object_mut() {
                    for noise in ["ts", "v", "prev", "writer", "machine"] {
                        fields.remove(noise);
                    }
                }
                event
            })
            .collect()
    }

    fn door_token(&self) -> String {
        let made = Command::new(env!("CARGO_BIN_EXE_teamd"))
            .args(["door", "token", "--door", "discord"])
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .output()
            .expect("teamd runs");
        assert!(made.status.success(), "{made:?}");
        let token = fs::read_to_string(
            self.root
                .join(".local/state/agent-team/doors/discord.token"),
        )
        .expect("the token");
        token.trim().to_owned()
    }

    fn door(&self, token: &str) -> Door {
        let client =
            Client::connect_as_door(&common::runtime_dir(&self.root), &self.records(), token)
                .expect("the door");
        let events = client.events(None).expect("the door's stream");
        Door { client, events }
    }

    fn settle(
        &self,
        ask: &str,
        message: u64,
    ) -> JoinHandle<Result<PreferenceSettleAnswer, ClientError>> {
        let runtime = common::runtime_dir(&self.root);
        let records = self.records();
        let request = PreferenceSettleRequest {
            ask: ask.to_owned(),
            message: message.to_string(),
        };
        thread::spawn(move || Client::connect(&runtime, &records)?.preference_settle(&request))
    }

    fn record(&self) -> String {
        fs::read_to_string(self.records().join("preferences.md")).unwrap_or_default()
    }

    fn serve(&self) -> Served {
        let path = std::env::var("PATH").expect("the tests' PATH");
        let mut service = Command::new(env!("CARGO_BIN_EXE_teamd"))
            .args(["serve", "--idle-exit", "60", "--no-heartbeat"])
            .args(["--no-lease-watch", "--no-inbox", "--code"])
            .arg(self.root.join("code"))
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .env(
                "PATH",
                format!("{}:{path}", self.root.join("bin").display()),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .expect("teamd serve starts");
        let started = Instant::now();
        let client = loop {
            match Client::connect(&common::runtime_dir(&self.root), &self.records()) {
                Ok(client) => break client,
                Err(error) => {
                    let running = service.try_wait().expect("the service's state").is_none();
                    assert!(running && started.elapsed() < WAIT, "no answer: {error}");
                    thread::sleep(Duration::from_millis(20));
                }
            }
        };
        Served { service, client }
    }
}

fn propose(ask: &str, tables: &str) -> PreferenceProposeRequest {
    PreferenceProposeRequest {
        ask: ask.to_owned(),
        tables: Some(tables.to_owned()),
        again: false,
    }
}

#[test]
fn three_valid_tables_log_three_proposals_and_print_them_numbered() {
    let home = Home::new(&[]);
    let served = home.serve();

    let answer = served
        .client
        .preference_propose(&propose("preferences-1", THREE))
        .expect("the proposals");

    assert_eq!(answer.ask, "preferences-1");
    let lines: Vec<&str> = answer.question.lines().collect();
    assert_eq!(lines[0], "3 preferences for you to say yes or no to.");
    assert!(lines[1].contains("\"all but 4\""), "{}", lines[1]);
    assert_eq!(
        &lines[2..],
        [
            "",
            "1. [proj] Name a constant for what its number means.",
            "   Your words: \"call it by what it means\" (2026-12-01)",
            "2. [all] Write a plain dash.",
            "   I have no words of yours for this, only a note of 2026-12-02.",
            "3. [proj, other] Run one test file at a time.",
            "   Your words: \"one at a time, please\" (2026-12-03)",
        ]
    );
    assert_eq!(
        home.events("preference"),
        [
            json!({"task": "team", "event": "preference", "id": "P1", "state": "proposed",
                "topic": "code", "projects": ["proj"],
                "text": "Name a constant for what its number means.",
                "words": "call it by what it means", "said": "2026-12-01", "source": "1001",
                "ask": "preferences-1"}),
            json!({"task": "team", "event": "preference", "id": "P2", "state": "proposed",
                "topic": "writing", "projects": ["all"], "text": "Write a plain dash.",
                "words": "", "said": "2026-12-02", "source": "a note in notes.md",
                "ask": "preferences-1"}),
            json!({"task": "team", "event": "preference", "id": "P3", "state": "proposed",
                "topic": "tools-and-cost", "projects": ["proj", "other"],
                "text": "Run one test file at a time.", "words": "one at a time, please",
                "said": "2026-12-03", "source": "1003", "ask": "preferences-1"}),
        ]
    );
    assert!(
        home.scanned().contains("team-preference"),
        "the entries were not scanned: {}",
        home.scanned()
    );
}

fn refusal<T: std::fmt::Debug>(answer: Result<T, ClientError>) -> String {
    match answer {
        Err(ClientError::Answered { message, .. }) => message,
        other => panic!("not refused by teamd: {other:?}"),
    }
}

fn again(ask: &str) -> PreferenceProposeRequest {
    PreferenceProposeRequest {
        ask: ask.to_owned(),
        tables: None,
        again: true,
    }
}

const ONE: &str = r#"
[[preference]]
topic = "process"
projects = ["proj"]
text = "Ask before a new dependency."
words = "ask me first"
said = "2026-12-04"
source = "1004"
"#;

#[test]
fn one_invalid_table_logs_nothing_and_each_problem_is_named() {
    let home = Home::new(&[]);
    let served = home.serve();
    let tables = format!(
        "{THREE}\n[[preference]]\ntopic = \"cooking\"\nprojects = [\"nowhere\"]\ntext = \"x\"\n\
         words = \"\"\nsaid = \"2026-12-04\"\nsource = \"1004\"\n"
    );

    let said = refusal(
        served
            .client
            .preference_propose(&propose("preferences-1", &tables)),
    );

    assert!(said.contains("table 4: topic \"cooking\""), "{said}");
    assert!(
        said.contains("table 4: projects names \"nowhere\""),
        "{said}"
    );
    let unset = refusal(served.client.preference_propose(&propose(
        "preferences-1",
        "[[preference]]\nretires = \"P9\"\n",
    )));
    assert!(unset.contains("P9 is no set entry"), "{unset}");
    let kept = refusal(served.client.preference_propose(&propose(
        "preferences-1",
        &ONE.replace("ask me first", "REFUSE this"),
    )));
    assert!(kept.contains("refused at secrets:x"), "{kept}");
    for written in [r#""RE\u0046USE""#, "\"\"\"RE\\\nFUSE\"\"\""] {
        let hidden = refusal(
            served
                .client
                .preference_propose(&propose("preferences-1", &ONE.replace("\"1004\"", written))),
        );
        assert!(hidden.contains("refused at secrets:x"), "{hidden}");
    }
    assert_eq!(home.events("preference"), Vec::<Value>::new());
}

#[test]
fn an_ask_id_lists_once_and_again_lists_the_open_entries_under_a_new_one() {
    let home = Home::new(&[]);
    let served = home.serve();
    let none = refusal(served.client.preference_propose(&again("preferences-0")));
    assert!(none.contains("no entry is open"), "{none}");
    let other = refusal(served.client.preference_propose(&propose("prefs-1", ONE)));
    assert!(other.contains("starts with \"preferences-\""), "{other}");
    served
        .client
        .preference_propose(&propose("preferences-1", ONE))
        .expect("the proposal");
    let used = refusal(
        served
            .client
            .preference_propose(&propose("preferences-1", ONE)),
    );
    assert!(used.contains("ask under a new ask id"), "{used}");

    let answer = served
        .client
        .preference_propose(&again("preferences-2"))
        .expect("the open entries again");

    assert!(
        answer
            .question
            .contains("1. [proj] Ask before a new dependency."),
        "{}",
        answer.question
    );
    let lines = home.events("preference");
    assert_eq!(lines.len(), 2);
    assert_eq!(lines[1]["id"], "P1");
    assert_eq!(lines[1]["ask"], "preferences-2");
    assert_eq!(lines[1]["state"], "proposed");
}

#[test]
fn the_record_is_written_at_start_even_with_no_entry() {
    let home = Home::new(&[]);

    let _served = home.serve();

    let file = home.records().join("preferences.md");
    let started = Instant::now();
    while !file.exists() {
        assert!(started.elapsed() < WAIT, "no preferences.md");
        thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn settle_enters_the_yeses_drops_the_noes_and_writes_the_record() {
    let home = Home::new(&[team_ask("preferences-1", QUESTION)]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", THREE))
        .expect("the proposals");
    let mut door = home.door(&token);

    let settling = home.settle("team/preferences-1", REPLY);
    door.reads("1-2 yes, 3 no");
    let answer = settling.join().expect("the settle").expect("settled");

    assert_eq!(
        answer.text,
        [
            "1. in: [proj] Name a constant for what its number means.",
            "2. in: [all] Write a plain dash.",
            "3. out: [proj, other] Run one test file at a time.",
        ]
    );
    let lines = home.events("preference");
    let settled: Vec<Value> = lines[3..].to_vec();
    let message = json!({"door": "discord", "id": REPLY.to_string()});
    assert_eq!(
        settled,
        [
            json!({"task": "team", "event": "preference", "id": "P1", "state": "set",
                "message": message}),
            json!({"task": "team", "event": "preference", "id": "P2", "state": "set",
                "message": message}),
            json!({"task": "team", "event": "preference", "id": "P3", "state": "dropped",
                "message": message}),
        ]
    );
    let closed = home.events("item-closed");
    assert_eq!(closed.len(), 1, "{closed:?}");
    assert_eq!(closed[0]["reason"], "answered");
    assert_eq!(closed[0]["message"], message);
    let record = home.record();
    let code = record.find("## code").expect("the code topic");
    let writing = record.find("## writing").expect("the writing topic");
    assert!(code < writing, "{record}");
    assert!(
        record.contains("Name a constant for what its number means."),
        "{record}"
    );
    assert!(record.contains("Write a plain dash."), "{record}");
    assert!(!record.contains("Run one test file"), "{record}");
}

type Refusal = (&'static str, fn(&mut Value), &'static str);

#[test]
fn a_refused_message_logs_nothing_and_the_next_one_settles_the_same_ask() {
    let home = Home::new(&[team_ask("preferences-1", QUESTION)]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", THREE))
        .expect("the proposals");
    let mut door = home.door(&token);
    let refusals: [Refusal; 6] = [
        (
            "all yes",
            |found| found["from_owner"] = json!(false),
            "not Daniel",
        ),
        (
            "all yes",
            |found| found["created"] = json!("2026-10-28T13:50:00Z"),
            "was sent before",
        ),
        (
            "all yes",
            |found| found["place"]["role"] = json!("other"),
            "an answer counts only in",
        ),
        ("4 yes", |_| {}, "names 4, which this list does not hold"),
        ("1 yes, 1 no", |_| {}, "puts 1 both in and out"),
        ("1 yes, let me think", |_| {}, "\"let me think\" is in none"),
    ];

    for (content, unlike, expected) in refusals {
        let settling = home.settle("team/preferences-1", REPLY);
        door.reads_with(content, unlike);
        let said = refusal(settling.join().expect("the settle"));
        assert!(said.contains(expected), "{content}: {said}");
    }

    assert_eq!(home.events("preference").len(), 3);
    assert_eq!(home.events("item-closed"), Vec::<Value>::new());
    let settling = home.settle("team/preferences-1", REPLY);
    door.reads("all yes");
    settling.join().expect("the settle").expect("settled");
    assert_eq!(home.events("preference").len(), 6);
}

#[test]
fn a_settle_past_sixty_set_entries_is_refused_whole() {
    let held: Vec<Value> = (1..=58)
        .flat_map(|number| {
            let id = format!("P{number}");
            [
                json!({"ts": QUESTION_TIME, "task": "team", "event": "preference", "id": id,
                    "state": "proposed", "topic": "code", "projects": ["proj"],
                    "text": format!("Rule {number}."), "words": "", "said": "2026-10-01",
                    "source": "a note", "ask": "preferences-0"}),
                json!({"ts": QUESTION_TIME, "task": "team", "event": "preference", "id": id,
                    "state": "set", "message": {"door": "discord", "id": "1001"}}),
            ]
        })
        .chain([team_ask("preferences-1", QUESTION)])
        .collect();
    let home = Home::new(&held);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", THREE))
        .expect("the proposals");
    let mut door = home.door(&token);

    let settling = home.settle("team/preferences-1", REPLY);
    door.reads("all yes");
    let said = refusal(settling.join().expect("the settle"));

    assert!(said.contains("at most 60"), "{said}");
    assert_eq!(home.events("preference").len(), 119);
    assert_eq!(home.events("item-closed"), Vec::<Value>::new());
}

fn settled(home: &Home, door: &mut Door, ask: &str, message: u64, content: &str) -> Vec<String> {
    let settling = home.settle(ask, message);
    door.reads(content);
    settling.join().expect("the settle").expect("settled").text
}

fn states(home: &Home) -> Vec<(String, String)> {
    home.events("preference")
        .iter()
        .map(|line| {
            let word = |key: &str| line[key].as_str().unwrap_or_default().to_owned();
            (word("id"), word("state"))
        })
        .collect()
}

fn pairs(expected: &[(&str, &str)]) -> Vec<(String, String)> {
    expected
        .iter()
        .map(|(id, state)| ((*id).to_owned(), (*state).to_owned()))
        .collect()
}

#[test]
fn a_bare_yes_is_taken_when_no_other_ask_was_open() {
    let home = Home::new(&[team_ask("preferences-1", QUESTION)]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", ONE))
        .expect("the proposal");
    let mut door = home.door(&token);

    let text = settled(&home, &mut door, "team/preferences-1", REPLY, "yes");

    assert_eq!(text, ["1. in: [proj] Ask before a new dependency."]);
}

#[test]
fn a_bare_yes_is_refused_when_it_may_answer_another_ask() {
    let home = Home::new(&[
        opened_task(),
        task_asked("q1"),
        team_ask("preferences-1", QUESTION),
    ]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", ONE))
        .expect("the proposal");
    let mut door = home.door(&token);

    let settling = home.settle("team/preferences-1", REPLY);
    door.reads("yes");
    let said = refusal(settling.join().expect("the settle"));

    assert!(said.contains("T1 ask q1 was open too"), "{said}");
    assert!(said.contains("\"all yes\""), "{said}");
    assert_eq!(states(&home), pairs(&[("P1", "proposed")]));
    let text = settled(&home, &mut door, "team/preferences-1", REPLY, "all yes");
    assert_eq!(text, ["1. in: [proj] Ask before a new dependency."]);
}

#[test]
fn a_bare_yes_counts_the_asks_that_were_open_when_it_was_written() {
    let listed = || team_ask("preferences-1", QUESTION);
    let mut later = task_asked("q1");
    later["ts"] = json!("2026-10-28T13:53:00Z");
    let answered_since = json!({"ts": "2026-10-28T13:53:00Z", "task": "T1", "event": "answered",
        "id": "q1", "answer": "no"});
    for (events, open) in [
        (vec![listed(), opened_task(), later], None),
        (
            vec![opened_task(), task_asked("q1"), listed(), answered_since],
            Some("T1 ask q1 was open too"),
        ),
        (
            vec![
                listed(),
                team_ask_numbered("request/team/0a1b2d", "q2", QUESTION),
            ],
            Some("team ask q2 was open too"),
        ),
    ] {
        let home = Home::new(&events);
        let token = home.door_token();
        let served = home.serve();
        served
            .client
            .preference_propose(&propose("preferences-1", ONE))
            .expect("the proposal");
        let mut door = home.door(&token);

        let settling = home.settle("team/preferences-1", REPLY);
        door.reads("yes");
        let answer = settling.join().expect("the settle");

        match open {
            None => assert_eq!(
                answer.expect("settled").text,
                ["1. in: [proj] Ask before a new dependency."]
            ),
            Some(named) => {
                let said = refusal(answer);
                assert!(said.contains(named), "{said}");
                assert_eq!(states(&home), pairs(&[("P1", "proposed")]));
            }
        }
    }
}

#[test]
fn a_later_list_leaves_an_open_entry_alone_until_it_is_asked_again() {
    let home = Home::new(&[
        team_ask("preferences-1", QUESTION),
        team_ask_numbered("request/team/0a1b2d", "preferences-2", QUESTION),
        team_ask_numbered("request/team/0a1b2e", "preferences-3", QUESTION),
    ]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", THREE))
        .expect("the proposals");
    let mut door = home.door(&token);
    let text = settled(&home, &mut door, "team/preferences-1", REPLY, "1 yes");
    assert_eq!(
        text,
        [
            "1. in: [proj] Name a constant for what its number means.",
            "2. not answered: [all] Write a plain dash.",
            "3. not answered: [proj, other] Run one test file at a time.",
        ]
    );
    served
        .client
        .preference_propose(&propose("preferences-2", ONE))
        .expect("the second list");

    settled(&home, &mut door, "team/preferences-2", REPLY + 1, "all yes");

    assert_eq!(
        states(&home)[3..],
        pairs(&[("P1", "set"), ("P4", "proposed"), ("P4", "set")])
    );
    let answer = served
        .client
        .preference_propose(&again("preferences-3"))
        .expect("the open entries again");
    assert!(
        answer.question.contains("2. [all] Write a plain dash."),
        "{}",
        answer.question
    );
    let settling = home.settle("team/preferences-3", REPLY + 2);
    door.reads_with("yes", |found| found["created"] = json!(LATER));
    settling.join().expect("the settle").expect("settled");
    assert_eq!(
        states(&home)[6..],
        pairs(&[
            ("P2", "proposed"),
            ("P3", "proposed"),
            ("P2", "set"),
            ("P3", "set")
        ])
    );
}

#[test]
fn a_bare_yes_or_all_to_a_second_list_leaves_the_first_lists_open_entries() {
    for word in ["yes", "all"] {
        let home = Home::new(&[
            team_ask("preferences-1", QUESTION),
            team_ask_numbered("request/team/0a1b2d", "preferences-2", QUESTION),
        ]);
        let token = home.door_token();
        let served = home.serve();
        served
            .client
            .preference_propose(&propose("preferences-1", THREE))
            .expect("the proposals");
        let mut door = home.door(&token);
        settled(&home, &mut door, "team/preferences-1", REPLY, "1 yes");
        served
            .client
            .preference_propose(&propose("preferences-2", ONE))
            .expect("the second list");

        let settling = home.settle("team/preferences-2", REPLY + 1);
        door.reads_with(word, |found| found["created"] = json!(LATER));
        settling.join().expect("the settle").expect("settled");

        assert_eq!(
            states(&home)[3..],
            pairs(&[("P1", "set"), ("P4", "proposed"), ("P4", "set")]),
            "{word}"
        );
    }
}

#[test]
fn two_proposals_filed_at_once_are_given_ids_of_their_own() {
    let home = Home::new(&[]);
    let _served = home.serve();

    let filing = ["preferences-1", "preferences-2"].map(|ask| {
        let runtime = common::runtime_dir(&home.root);
        let records = home.records();
        thread::spawn(move || {
            Client::connect(&runtime, &records)?.preference_propose(&propose(ask, THREE))
        })
    });
    for filed in filing {
        filed.join().expect("the proposer").expect("proposed");
    }

    let mut ids: Vec<String> = states(&home).into_iter().map(|(id, _)| id).collect();
    ids.sort();
    assert_eq!(ids, ["P1", "P2", "P3", "P4", "P5", "P6"]);
}

#[test]
fn a_yes_to_a_list_asked_again_since_says_that_nothing_went_in_or_out() {
    let home = Home::new(&[
        team_ask("preferences-1", QUESTION),
        team_ask_numbered("request/team/0a1b2d", "preferences-2", QUESTION),
    ]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", ONE))
        .expect("the proposal");
    served
        .client
        .preference_propose(&again("preferences-2"))
        .expect("the open entries again");
    let mut door = home.door(&token);

    let text = settled(&home, &mut door, "team/preferences-1", REPLY, "all yes");

    assert_eq!(
        text,
        [
            "preferences-1 lists no entry now, so nothing went in or out. Open entries are listed under preferences-2."
        ]
    );
    assert_eq!(states(&home)[1..], pairs(&[("P1", "proposed")]));
}

const CHANGES: &str = r#"
[[preference]]
replaces = "P1"
topic = "code"
projects = ["proj"]
text = "Name each constant."
words = "name them all"
said = "2026-12-05"
source = "1005"

[[preference]]
retires = "P2"

[[preference]]
replaces = "P3"
topic = "tools-and-cost"
projects = ["proj"]
text = "Run every test file."
words = ""
said = "2026-12-05"
source = "a note"
"#;

#[test]
fn a_yes_replaces_or_retires_the_old_entry_and_a_no_leaves_it_set() {
    let home = Home::new(&[
        team_ask("preferences-1", QUESTION),
        team_ask_numbered("request/team/0a1b2d", "preferences-2", QUESTION),
    ]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", THREE))
        .expect("the proposals");
    let mut door = home.door(&token);
    settled(&home, &mut door, "team/preferences-1", REPLY, "all yes");
    served
        .client
        .preference_propose(&propose("preferences-2", CHANGES))
        .expect("the changes");

    settled(
        &home,
        &mut door,
        "team/preferences-2",
        REPLY + 1,
        "4-5 yes, 6 no",
    );

    assert_eq!(
        states(&home)[9..],
        pairs(&[
            ("P4", "set"),
            ("P1", "retired"),
            ("P5", "set"),
            ("P2", "retired"),
            ("P6", "dropped")
        ])
    );
    let record = home.record();
    assert!(record.contains("Name each constant."), "{record}");
    assert!(record.contains("Run one test file at a time."), "{record}");
    for gone in [
        "what its number means",
        "Write a plain dash.",
        "Run every test file.",
        "Retire",
        "P5",
    ] {
        assert!(!record.contains(gone), "{gone}: {record}");
    }
}

#[test]
fn a_tasks_ask_is_settled_and_logged_answered_and_team_answer_is_refused() {
    let home = Home::new(&[opened_task(), task_asked("preferences-1")]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", ONE))
        .expect("the proposal");
    let said = refusal(served.client.answer_ask(&AnswerAskRequest {
        task: Some("T1".to_owned()),
        id: Some("preferences-1".to_owned()),
        item: None,
        message: REPLY.to_string(),
        channel: None,
    }));
    assert!(
        said.contains(&format!(
            "team preference settle --ask T1/preferences-1 --message {REPLY}"
        )),
        "{said}"
    );
    assert_eq!(home.events("answered"), Vec::<Value>::new());
    let mut door = home.door(&token);

    let text = settled(&home, &mut door, "T1/preferences-1", REPLY, "1 yes");

    let answered = home.events("answered");
    assert_eq!(answered.len(), 1, "{answered:?}");
    assert_eq!(answered[0]["id"], "preferences-1");
    assert_eq!(answered[0]["answer"], "1 yes");
    let again = home
        .settle("T1/preferences-1", REPLY)
        .join()
        .expect("the settle")
        .expect("its reading again");
    assert_eq!(again.text, text);
    assert_eq!(home.events("answered").len(), 1);
    assert_eq!(states(&home), pairs(&[("P1", "proposed"), ("P1", "set")]));
    let reversing = home.settle("T1/preferences-1", REPLY + 1);
    door.reads("1 no");
    let said = refusal(reversing.join().expect("the settle"));
    assert!(said.contains("number 1 was already answered yes"), "{said}");
    assert_eq!(home.events("answered").len(), 1);
    assert_eq!(states(&home), pairs(&[("P1", "proposed"), ("P1", "set")]));
}

#[test]
fn the_rest_after_a_first_answer_fills_only_the_entries_still_open() {
    let home = Home::new(&[opened_task(), task_asked("preferences-1")]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", THREE))
        .expect("the proposals");
    let mut door = home.door(&token);
    settled(&home, &mut door, "T1/preferences-1", REPLY, "1 no");

    let text = settled(
        &home,
        &mut door,
        "T1/preferences-1",
        REPLY + 1,
        "the rest yes",
    );

    assert_eq!(
        text,
        [
            "1. out: [proj] Name a constant for what its number means.",
            "2. in: [all] Write a plain dash.",
            "3. in: [proj, other] Run one test file at a time.",
        ]
    );
    assert_eq!(
        states(&home)[3..],
        pairs(&[("P1", "dropped"), ("P2", "set"), ("P3", "set")])
    );
}

fn rewritten(home: &Home, expected: &str) {
    let started = Instant::now();
    while home.record() != expected {
        assert!(started.elapsed() < WAIT, "{}", home.record());
        thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn a_record_edited_or_removed_is_written_again_at_the_next_start() {
    let home = Home::new(&[team_ask("preferences-1", QUESTION)]);
    let token = home.door_token();
    let served = home.serve();
    served
        .client
        .preference_propose(&propose("preferences-1", ONE))
        .expect("the proposal");
    let mut door = home.door(&token);
    settled(&home, &mut door, "team/preferences-1", REPLY, "1 yes");
    let written = home.record();
    assert!(
        written.contains("Ask before a new dependency."),
        "{written}"
    );
    drop(served);
    let file = home.records().join("preferences.md");

    fs::write(&file, "- P9 [all] Anything goes.\n").expect("the hand edit");
    let served = home.serve();
    rewritten(&home, &written);
    drop(served);
    fs::remove_file(&file).expect("the removal");
    let _served = home.serve();
    rewritten(&home, &written);
}

#[test]
fn a_work_session_proposes_and_settles_nothing() {
    let home = Home::new(&[
        opened_task(),
        json!({"ts": "2026-10-28T13:00:04Z", "task": "T1", "event": "launch", "role": "builder",
            "session": "aaaa1111", "toolkits": [], "worktree": "/nowhere"}),
    ]);
    let list = json!([{"id": "aaaa1111", "name": "T1-worker", "state": "working",
        "sessionId": "aaaa1111-0000-4000-8000-000000000000", "pid": std::process::id()}]);
    stub(
        &home.root.join("bin/claude"),
        &format!("printf '%s\\n' '{list}'"),
    );
    let served = home.serve();

    let proposed = refusal(
        served
            .client
            .preference_propose(&propose("preferences-1", ONE)),
    );
    let settling = refusal(
        home.settle("team/preferences-1", REPLY)
            .join()
            .expect("the settle"),
    );

    assert!(proposed.contains("proposes no preference"), "{proposed}");
    assert!(settling.contains("settles no preference"), "{settling}");
    assert_eq!(home.events("preference"), Vec::<Value>::new());
}
