#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{
    InboxAnswer, OweAddRequest, OweAdding, OweDoneRequest, OweEnd, OweRenewRequest,
};
use team_model::error::Class;

const START_WAIT: Duration = Duration::from_secs(20);
const PR_URL: &str = "https://github.com/owner/proj/pull/12";
const ASK: &str = "- ask T3 which way | https://discord.com/channels/1/2/3 | review 2026-12-11 | added 2026-12-08T10:00:00Z";

fn discord_place(number: u64) -> String {
    format!("Discord 1{number:016}")
}

fn owe_line() -> String {
    format!(
        "- owe - the weekly digest | {} | until task T4 closed | added 2026-12-08T10:00:00Z",
        discord_place(3)
    )
}

struct Home {
    root: PathBuf,
    _removed_on_drop: tempfile::TempDir,
}

impl Home {
    fn new() -> Home {
        let directory = common::home();
        let root = directory.path().to_path_buf();
        fs::create_dir_all(root.join("records")).expect("the team home");
        fs::create_dir_all(root.join("code/bin/lib")).expect("the code checkout");
        fs::create_dir_all(root.join("bin")).expect("the stub directory");
        fs::create_dir_all(common::xdg_runtime_dir(&root)).expect("the runtime directory");
        let home = Home {
            root,
            _removed_on_drop: directory,
        };
        home.stub("bin/claude", "#!/bin/sh\nprintf '%s\\n' '[]'\n");
        home.stub(
            "code/bin/lib/inbox-rules",
            "#!/bin/sh\n# Triggers:\n#   ran\n#\nprintf '%s\\n' '[]'\n",
        );
        fs::write(
            home.root.join("code/bin/lib/discord-channels"),
            "coordinator=1\nassistant=1005\n",
        )
        .expect("the channels");
        let config = home.root.join(".config/agent-team");
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), "m1\n").expect("the machine is named");
        home.watched();
        home
    }

    fn watched(&self) {
        let state = self.root.join(".local/state/agent-team");
        fs::create_dir_all(&state).expect("the state directory");
        fs::write(
            state.join("probe.json"),
            json!({"checked_at": format!("{:.0}", team_clock::Timestamp::now()),
                "reachable": true, "tip": null, "lease": null})
            .to_string(),
        )
        .expect("the lease watch's probe");
    }

    fn unwatched(&self) {
        fs::remove_file(self.root.join(".local/state/agent-team/probe.json"))
            .expect("the probe goes");
    }

    fn lease(&self, state: &str) {
        let at = format!("{:.0}", team_clock::Timestamp::now());
        fs::write(
            self.root.join(".local/state/agent-team/lease.json"),
            json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": state,
                "taken_at": at, "written_at": at})
            .to_string(),
        )
        .expect("the machine's record");
    }

    fn stub(&self, path: &str, script: &str) {
        let path = self.root.join(path);
        fs::write(&path, script).expect("the stub");
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("its mode");
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn events(&self) -> Vec<Value> {
        fs::read_to_string(self.records().join("ledger.jsonl"))
            .unwrap_or_default()
            .lines()
            .map(|line| {
                let mut event: Value = serde_json::from_str(line).expect("a ledger line");
                if let Some(fields) = event.as_object_mut() {
                    for noise in ["ts", "v", "prev", "writer", "machine"] {
                        fields.remove(noise);
                    }
                }
                event
            })
            .collect()
    }

    fn serve(&self, inbox: bool) -> Child {
        let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
        command
            .args([
                "serve",
                "--idle-exit",
                "60",
                "--no-heartbeat",
                "--no-lease-watch",
            ])
            .args(if inbox { &[][..] } else { &["--no-inbox"][..] })
            .arg("--code")
            .arg(self.root.join("code"))
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .env(
                "PATH",
                format!(
                    "{}:{}",
                    self.root.join("bin").display(),
                    std::env::var("PATH").expect("the tests' PATH")
                ),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        command.spawn().expect("teamd serve starts")
    }

    fn connect(&self, service: &mut Child) -> Client {
        let started = Instant::now();
        loop {
            match Client::connect(&common::runtime_dir(&self.root), &self.records()) {
                Ok(client) => return client,
                Err(error) => {
                    assert!(
                        service.try_wait().expect("the service's state").is_none(),
                        "teamd serve ended before answering"
                    );
                    assert!(
                        started.elapsed() < START_WAIT,
                        "teamd serve did not answer: {error}"
                    );
                    thread::sleep(Duration::from_millis(20));
                }
            }
        }
    }
}

fn stop(service: &mut Child) {
    let _ignored = service.kill();
    let _ignored = service.wait();
}

fn adding(by: &str, list: Option<&str>, task: &str, text: &str, end: OweEnd) -> OweAddRequest {
    OweAddRequest {
        by: by.to_owned(),
        list: list.map(str::to_owned),
        adding: OweAdding::New {
            task: task.to_owned(),
            text: text.to_owned(),
            place: discord_place(2),
            end,
        },
    }
}

fn importing(list: &str, line: &str) -> OweAddRequest {
    OweAddRequest {
        by: "coordinator".to_owned(),
        list: Some(list.to_owned()),
        adding: OweAdding::Import {
            line: line.to_owned(),
        },
    }
}

fn owed(answer: &InboxAnswer) -> Vec<(String, Option<String>)> {
    answer
        .owes
        .iter()
        .map(|line| (line.line.clone(), line.item.clone()))
        .collect()
}

fn closes(home: &Home) -> Vec<Value> {
    home.events()
        .into_iter()
        .filter(|event| event["event"] == "item-closed")
        .collect()
}

#[test]
fn an_owe_is_added_owed_in_the_inbox_renewed_and_doned_by_its_lists_session_alone() {
    let home = Home::new();
    let mut service = home.serve(false);
    let client = home.connect(&mut service);

    let added = client
        .owe_add(&adding(
            "coordinator",
            None,
            "T5",
            "the plan",
            OweEnd::Review,
        ))
        .expect("the owe is added");
    assert_eq!(added.id.len(), 6);
    assert_eq!(added.item, format!("request/T5/{}", added.id));
    assert!(added.moved);
    let place = discord_place(2);
    assert!(
        added
            .line
            .starts_with(&format!("owe T5 the plan | {place} | review ")),
        "{}",
        added.line
    );
    let opened = &home.events()[0];
    assert_eq!(
        (
            &opened["task"],
            &opened["event"],
            &opened["owes"],
            &opened["waits"],
            &opened["where"]
        ),
        (
            &json!("team"),
            &json!("item-opened"),
            &json!("coordinator"),
            &json!("daniel"),
            &json!(place)
        )
    );

    let inbox = client.list_inbox().expect("the inbox");
    assert_eq!(
        owed(&inbox),
        [(
            "-# Owed you: T5 the plan".to_owned(),
            Some(added.item.clone())
        )]
    );
    assert!(
        inbox.text.contains("-# Owed you: T5 the plan\n"),
        "{}",
        inbox.text
    );
    let review = added
        .line
        .split(" | ")
        .nth(2)
        .and_then(|end| end.strip_prefix("review "));
    assert_eq!(
        (
            inbox.owes[0].by.as_deref(),
            inbox.owes[0].review.as_deref(),
            inbox.owes[0].listed.as_deref()
        ),
        (Some("coordinator"), review, Some(added.line.as_str()))
    );
    assert!(review.is_some(), "{}", added.line);

    let theirs = client
        .owe_done(&OweDoneRequest {
            by: "assistant".to_owned(),
            id: added.id.clone(),
        })
        .expect_err("the assistant dones no coordinator's owe");
    assert_eq!(theirs.class(), Class::Refused);
    assert!(
        theirs
            .to_string()
            .starts_with("tasks/current.md's owes are the coordinator's"),
        "{theirs}"
    );
    let unlisted = client
        .owe_add(&adding(
            "coordinator",
            Some("assistant"),
            "-",
            "x",
            OweEnd::Review,
        ))
        .expect_err("the coordinator keeps no assistant's owe");
    assert!(
        unlisted
            .to_string()
            .starts_with("assistant/current.md's owes are the assistant's"),
        "{unlisted}"
    );
    let ungrammatical = client
        .owe_add(&adding(
            "coordinator",
            None,
            "T5",
            "x",
            OweEnd::Until("merged T5".to_owned()),
        ))
        .expect_err("a condition outside the grammar is refused");
    assert_eq!(ungrammatical.class(), Class::Refused);

    thread::sleep(Duration::from_millis(1100));
    let renewed = client
        .owe_renew(&OweRenewRequest {
            by: "coordinator".to_owned(),
            id: added.id[..4].to_owned(),
            end: OweEnd::Review,
            reason: "Daniel asked for a day more".to_owned(),
        })
        .expect("the owe is renewed");
    assert_eq!(renewed.old, added.id);
    assert_ne!(renewed.id, added.id);
    let done = client
        .owe_done(&OweDoneRequest {
            by: "coordinator".to_owned(),
            id: renewed.id.clone(),
        })
        .expect("the owe is done");
    assert_eq!((done.id, done.line), (renewed.id.clone(), renewed.line));
    assert_eq!(owed(&client.list_inbox().expect("the inbox")), []);
    assert_eq!(
        closes(&home)
            .iter()
            .map(|event| (event["item"].clone(), event["reason"].clone()))
            .collect::<Vec<_>>(),
        [
            (json!(added.item), json!("superseded")),
            (json!(renewed.item), json!("done")),
        ]
    );
    stop(&mut service);
}

#[test]
fn a_renew_in_the_second_its_owe_was_added_is_refused() {
    let home = Home::new();
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let same_second = (0..20).find_map(|attempt| {
        let added = client
            .owe_add(&adding(
                "coordinator",
                None,
                "T5",
                &format!("the plan {attempt}"),
                OweEnd::Review,
            ))
            .expect("the owe is added");
        client
            .owe_renew(&OweRenewRequest {
                by: "coordinator".to_owned(),
                id: added.id.clone(),
                end: OweEnd::Review,
                reason: "later".to_owned(),
            })
            .err()
            .map(|refused| (added.id, refused))
    });
    let (id, refused) = same_second.expect("one of 20 renews falls in its add's second");
    assert_eq!(refused.class(), Class::Refused);
    assert_eq!(
        refused.to_string(),
        format!("{id} is already open: run it again in a second")
    );
    stop(&mut service);
}

#[test]
fn an_owe_closes_done_once_its_records_condition_holds_at_the_next_listing() {
    let home = Home::new();
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let added = client
        .owe_add(&adding(
            "coordinator",
            None,
            "-",
            "the notes",
            OweEnd::Until("file notes/sent.md".to_owned()),
        ))
        .expect("the owe is added");
    assert_eq!(added.item, format!("request/team/{}", added.id));
    assert_eq!(
        owed(&client.list_inbox().expect("the inbox")),
        [(
            "-# Owed you: the notes".to_owned(),
            Some(added.item.clone())
        )]
    );

    fs::create_dir_all(home.records().join("notes")).expect("the notes directory");
    fs::write(home.records().join("notes/sent.md"), "sent\n").expect("the file");
    assert_eq!(owed(&client.list_inbox().expect("the inbox")), []);
    assert_eq!(
        closes(&home),
        [
            json!({"task": "team", "event": "item-closed", "item": added.item, "reason": "done",
            "note": "met: until file notes/sent.md"})
        ]
    );
    stop(&mut service);
}

#[test]
fn an_imported_ask_is_a_numbered_item_an_imported_owe_is_owed_and_a_rerun_moves_nothing() {
    let home = Home::new();
    let mut service = home.serve(false);
    let client = home.connect(&mut service);

    home.unwatched();
    let unread = client
        .owe_add(&importing("coordinator", ASK))
        .expect_err("no line moves while the lease cannot be read")
        .to_string();
    assert!(
        unread.starts_with("m1 cannot tell whether it still holds the lease (")
            && unread.contains(" keeps no owe; "),
        "{unread}"
    );
    assert_eq!(home.events(), Vec::<Value>::new());
    home.watched();

    let ask = client
        .owe_add(&importing("coordinator", ASK))
        .expect("the ask moves");
    assert_eq!(
        (ask.moved, ask.line.as_str()),
        (true, ASK.trim_start_matches("- "))
    );
    let old_owe = owe_line();
    let owe = client
        .owe_add(&importing("assistant", &old_owe))
        .expect("the owe moves");
    assert_eq!(owe.item, format!("request/team/{}", owe.id));

    let inbox = client.list_inbox().expect("the inbox");
    assert_eq!(
        inbox
            .items
            .iter()
            .map(|item| (item.number, item.item.as_str(), item.name.clone()))
            .collect::<Vec<_>>(),
        [(1, ask.item.as_str(), format!("note T3 {}", ask.id))]
    );
    assert_eq!(
        inbox.items[0].link.as_deref(),
        Some("https://discord.com/channels/1/2/3")
    );
    assert_eq!(
        owed(&inbox),
        [(
            "-# Owed you: Assistant: the weekly digest".to_owned(),
            Some(owe.item.clone())
        )]
    );
    let owes = &inbox.owes[0];
    assert_eq!(
        (
            owes.by.as_deref(),
            owes.review.as_deref(),
            owes.listed.as_deref()
        ),
        (
            Some("assistant"),
            None,
            Some(old_owe.trim_start_matches("- "))
        )
    );

    let again = client
        .owe_add(&importing("coordinator", ASK))
        .expect("a rerun");
    assert!(!again.moved);
    let opened = home
        .events()
        .iter()
        .filter(|event| event["event"] == "item-opened")
        .count();
    assert_eq!(opened, 2);
    stop(&mut service);
}

#[test]
fn a_keeping_service_closes_done_an_owe_whose_pr_github_says_merged_at_its_start_and_on_the_lease_alone()
 {
    let home = Home::new();
    home.lease("held");
    let merged = json!({
        "html_url": PR_URL, "number": 12, "state": "closed",
        "merged_at": "2026-12-08T11:00:00Z",
        "head": {"sha": "0123456789abcdef0123456789abcdef01234567", "ref": "feat/T1-x"},
        "base": {"ref": "dev", "repo": {"full_name": "owner/proj"}},
    });
    home.stub(
        "bin/gh",
        &format!(
            "#!/bin/sh\n[ \"$1\" = probe ] && exit 0\ncase $2 in\nrepos/owner/proj/pulls/12) printf '%s\\n' '{merged}' ;;\n*) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;\nesac\n"
        ),
    );
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let added = client
        .owe_add(&adding(
            "coordinator",
            None,
            "T1",
            "the release note",
            OweEnd::Until(format!("pr {PR_URL} merged")),
        ))
        .expect("the owe is added");
    assert_eq!(closes(&home), Vec::<Value>::new());
    stop(&mut service);

    home.lease("released");
    let shown = home.records().join("waiting.md");
    let _ignored = fs::remove_file(&shown);
    let before = home.events();
    home.stub(
        "code/bin/lib/inbox-rules",
        &format!(
            "#!/bin/sh\n# Triggers:\n#   ran\n#\nprintf '%s\\n' '{}'\necho ran >>'{}'\n",
            json!([{"key": "interview T9 9999", "rule": "interview", "item": "request/interview/T9/9999",
                "task": "T9", "text": "T9 Nine: interview under way", "link": "#9999",
                "since": "2026-12-08T08:00:00Z", "unblocks": {"tasks": 1, "tickets": 0, "prs": 0},
                "name": "interview T9 9999"}]),
            home.root.join("rules-ran").display()
        ),
    );
    let mut off = home.serve(true);
    let client = home.connect(&mut off);
    let started = Instant::now();
    while !home.root.join("rules-ran").exists() {
        assert!(started.elapsed() < START_WAIT, "the rules never ran");
        thread::sleep(Duration::from_millis(50));
    }
    thread::sleep(Duration::from_millis(300));
    assert!(!shown.exists());
    let read = client.list_inbox().expect("the inbox reads off the lease");
    assert_eq!(read.items.len(), 1, "{read:?}");
    assert_eq!(read.failure, None);
    assert_eq!(owed(&read).len(), 1);
    assert!(
        !shown.exists(),
        "an asked listing off the lease writes no waiting.md"
    );
    assert_eq!(home.events(), before);
    stop(&mut off);
    home.stub(
        "code/bin/lib/inbox-rules",
        "#!/bin/sh\n# Triggers:\n#   ran\n#\nprintf '%s\\n' '[]'\n",
    );

    home.lease("held");
    let mut keeping = home.serve(true);
    home.connect(&mut keeping);
    let started = Instant::now();
    while closes(&home).is_empty() {
        assert!(started.elapsed() < START_WAIT, "{:?}", home.events());
        thread::sleep(Duration::from_millis(50));
    }
    assert_eq!(
        closes(&home),
        [
            json!({"task": "team", "event": "item-closed", "item": added.item, "reason": "done",
            "note": format!("met: until pr {PR_URL} merged")})
        ]
    );
    stop(&mut keeping);
}

#[test]
fn owe_list_answers_with_list_inboxs_owes_while_a_run_of_the_rules_is_held_open() {
    let home = Home::new();
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    client
        .owe_add(&adding(
            "coordinator",
            None,
            "T5",
            "the plan",
            OweEnd::Review,
        ))
        .expect("the owe is added");
    client
        .owe_add(&importing("assistant", &owe_line()))
        .expect("the assistant's owe moves");
    let met = client
        .owe_add(&adding(
            "coordinator",
            None,
            "-",
            "the notes",
            OweEnd::Until("file notes/sent.md".to_owned()),
        ))
        .expect("the owe is added");
    stop(&mut service);
    let started = home.root.join("rules-started");
    let released = home.root.join("rules-released");
    home.stub(
        "code/bin/lib/inbox-rules",
        &format!(
            "#!/bin/sh\n# Triggers:\n#   ran\n#\necho ran >>'{}'\nwhile [ ! -e '{}' ]; do sleep 0.05; done\nprintf '%s\\n' '[]'\n",
            started.display(),
            released.display()
        ),
    );
    fs::create_dir_all(home.records().join("notes")).expect("the notes directory");
    fs::write(home.records().join("notes/sent.md"), "sent\n").expect("the file");

    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let asking = home.connect(&mut service);
    let inbox = thread::spawn(move || asking.list_inbox().expect("the inbox"));
    let waited = Instant::now();
    while !started.exists() {
        assert!(waited.elapsed() < START_WAIT, "the rules never ran");
        thread::sleep(Duration::from_millis(20));
    }

    let listed = client.owe_list().expect("the owes");
    assert!(!inbox.is_finished(), "list_inbox waits for the run");
    assert_eq!(
        closes(&home),
        [
            json!({"task": "team", "event": "item-closed", "item": met.item, "reason": "done",
            "note": "met: until file notes/sent.md"})
        ]
    );
    assert!(!home.records().join("waiting.md").exists());

    fs::write(&released, "").expect("the run is let go");
    let inbox = inbox.join().expect("the asking thread");
    assert_eq!(listed.owes.len(), 2, "{listed:?}");
    assert_eq!(listed.owes, inbox.owes);
    assert_eq!(
        fs::read_to_string(&started)
            .expect("the runs")
            .lines()
            .count(),
        1,
        "owe_list starts no run of the rules"
    );
    stop(&mut service);
}

#[test]
fn owe_list_closes_a_met_owe_on_the_lease_alone_and_lists_one_it_cannot_close() {
    let home = Home::new();
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let added = client
        .owe_add(&adding(
            "coordinator",
            None,
            "-",
            "the notes",
            OweEnd::Until("file notes/sent.md".to_owned()),
        ))
        .expect("the owe is added");
    fs::create_dir_all(home.records().join("notes")).expect("the notes directory");
    fs::write(home.records().join("notes/sent.md"), "sent\n").expect("the file");
    let items = |client: &Client| -> Vec<Option<String>> {
        client
            .owe_list()
            .expect("the owes")
            .owes
            .into_iter()
            .map(|line| line.item)
            .collect()
    };

    home.lease("released");
    assert_eq!(items(&client), [Some(added.item.clone())]);
    assert_eq!(closes(&home), Vec::<Value>::new());

    home.lease("held");
    let ledger = home.records().join("ledger.jsonl");
    let mode = |mode| fs::set_permissions(&ledger, fs::Permissions::from_mode(mode)).expect("mode");
    mode(0o444);
    assert_eq!(items(&client), [Some(added.item.clone())]);
    assert_eq!(closes(&home), Vec::<Value>::new());

    mode(0o644);
    assert_eq!(items(&client), []);
    assert_eq!(closes(&home).len(), 1);
    stop(&mut service);
}
