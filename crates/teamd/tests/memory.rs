#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError};
use team_api::wire::{
    MemoryApproveAnswer, MemoryApproveRequest, MemoryCollectAnswer, MemoryCollectRequest,
    MemoryDropRequest, MemoryDueAnswer, MemoryDueQuery, MemoryDueReview, MemoryFile,
    MemoryReviseAnswer, MemoryReviseRequest, MemoryTicketRequest, QueueAmendRequest, QueueFields,
};
use team_core::ledger::ledger_path;
use team_model::error::Class;
use team_model::ids::BodyHash;
use team_model::memory::{Checker, mark, stamp};
use team_platform::fake::FakePlatform;
use tempfile::TempDir;

const WAIT: Duration = Duration::from_secs(20);
const START: &str = "2026-12-12T09:00:00Z";
const FACT: &str = "---
name: drain-at-the-claim
description: count effects from claim to settle
metadata:
  type: project
---

A handler cut before its claim has done nothing.
";
const RULE: &str = "---
name: schema-binds
description: the schema test binds every version
metadata:
  type: feedback
---

Compare every published version.
";
const TICKET: &str = "---
name: ticket-scratch
description: a ticket's scratch is archived with its number
---

scratch--03 holds ticket 03's notes.
";

fn opened(task: &str) -> Value {
    json!({
        "ts": START, "task": task, "event": "opened", "project": "proj", "path": "feature",
        "type": "feat", "title": "X", "branch": format!("feat/{task}-x"), "base": "dev",
        "base_sha": "0".repeat(40), "worktree": format!("/w/{task}"),
    })
}

fn ticket_added(task: &str, ticket: &str) -> Value {
    json!({
        "ts": START, "task": task, "event": "worktree-added", "project": "proj",
        "branch": format!("feat/{task}-x--{ticket}"), "worktree": format!("/w/{task}-{ticket}"),
        "ticket": ticket,
    })
}

fn proposed(proposal: &str, kind: &str, text: &str) -> Value {
    json!({
        "ts": START, "task": "team", "event": "proposal-proposed", "proposal": proposal,
        "kind": kind, "project": "proj", "summary": "s", "priority": 3, "size": "S",
        "body": BodyHash::of(text.as_bytes()), "from": ["T7"],
    })
}

fn approved(proposal: &str) -> Value {
    json!({"ts": START, "task": "team", "event": "proposal-approved", "proposal": proposal, "by": "coordinator"})
}

fn stub(path: &Path, script: &str) {
    fs::create_dir_all(path.parent().expect("its directory")).expect("the directory");
    fs::write(path, format!("#!/bin/sh\n{script}\n")).expect("the stub");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("its mode");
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
            "records/proposals",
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
            "printf '%s\\n' \"$*\" >>\"$HOME/scanned\"\nfor word; do\nif [ \"$before\" = --file ] && grep -q REFUSE \"$word\"; then echo 'content-scan checks: secrets; refused at secrets:x.' >&2; exit 2; fi\nbefore=$word\ndone",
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

    fn write(&self, path: &str, text: &str) {
        let path = self.records().join(path);
        fs::create_dir_all(path.parent().expect("its directory")).expect("the directory");
        fs::write(path, text).expect("the file");
    }

    fn body(&self, text: &str) {
        self.write(
            &format!("proposals/{}.md", BodyHash::of(text.as_bytes())),
            text,
        );
    }

    fn text(&self, path: &str) -> Option<String> {
        fs::read_to_string(self.records().join(path)).ok()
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

    fn staged(&self) -> Vec<String> {
        let mut names: Vec<String> = fs::read_dir(self.records().join(".scratch/memory-filing"))
            .into_iter()
            .flatten()
            .filter_map(|entry| entry.ok()?.file_name().into_string().ok())
            .collect();
        names.sort();
        names
    }

    fn serve_started(&self) -> Served {
        self.stage_file("proj-t7-memory-sentinel.json", INDEX_RECORD);
        let served = self.serve();
        until("the start's job has begun", || self.staged().is_empty());
        served
            .client
            .memory_list()
            .expect("the list, once the start's one job has run");
        served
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

fn until(what: &str, holds: impl Fn() -> bool) {
    let started = Instant::now();
    while !holds() {
        assert!(started.elapsed() < WAIT, "{what}");
        thread::sleep(Duration::from_millis(20));
    }
}

impl Served {
    fn collect(&self, files: &[(&str, &str)]) -> Result<MemoryCollectAnswer, ClientError> {
        self.client.memory_collect(&MemoryCollectRequest {
            task: "T7".to_owned(),
            files: files
                .iter()
                .map(|(path, text)| MemoryFile {
                    project: "proj".to_owned(),
                    path: (*path).to_owned(),
                    text: (*text).to_owned(),
                })
                .collect(),
        })
    }

    fn approve(&self, id: &str, rule: bool) -> Result<String, ClientError> {
        self.approve_into(id, rule, None, false)
            .map(|answer| format!("{} {}", answer.file, answer.line))
    }

    fn approve_into(
        &self,
        id: &str,
        rule: bool,
        topic: Option<&str>,
        standalone: bool,
    ) -> Result<MemoryApproveAnswer, ClientError> {
        self.client.memory_approve(&MemoryApproveRequest {
            id: id.to_owned(),
            rule,
            topic: topic.map(str::to_owned),
            standalone,
            replace: false,
        })
    }

    fn approve_over(
        &self,
        id: &str,
        rule: bool,
        topic: Option<&str>,
        standalone: bool,
    ) -> Result<MemoryApproveAnswer, ClientError> {
        self.client.memory_approve(&MemoryApproveRequest {
            id: id.to_owned(),
            rule,
            topic: topic.map(str::to_owned),
            standalone,
            replace: true,
        })
    }
}

fn checked_by(text: &str, by: &str) -> String {
    let today = day(jiff::Timestamp::now());
    let checked = format!("metadata:\n  checked: {today} {} {by}\n", mark(Some(text)));
    text.replacen("metadata:\n", &checked, 1)
}

fn by_approve(text: &str) -> String {
    checked_by(text, "approve")
}

fn by_t7(text: &str) -> String {
    checked_by(text, "T7")
}

const FACT_ID: &str = "proj-t7-memory-drain-at-the-claim";
const RULE_ID: &str = "proj-t7-memory-schema-binds";
const TICKET_ID: &str = "proj-t7-memory-ticket-scratch";

fn collected() -> (Home, Served) {
    let home = Home::new(&[opened("T7"), ticket_added("T7", "03")]);
    home.write(
        "tasks/T7/scratch--03/memory.md",
        &format!("{TICKET}---\nname: no-description\n---\nb\n"),
    );
    let served = home.serve();
    let answer = served
        .collect(&[("/w/T7/.scratch/task/memory.md", &format!("{FACT}\n{RULE}"))])
        .expect("collected");
    assert_eq!(answer.opened, [FACT_ID, RULE_ID, TICKET_ID]);
    (home, served)
}

#[test]
fn collect_opens_one_proposal_per_memory_of_the_files_and_the_archive_and_a_rerun_opens_none() {
    let (home, served) = collected();
    let proposals = home.events("proposal-proposed");
    let shown: Vec<(&Value, &Value, &Value, &Value)> = proposals
        .iter()
        .map(|event| {
            (
                &event["proposal"],
                &event["kind"],
                &event["summary"],
                &event["from"],
            )
        })
        .collect();
    assert_eq!(
        shown,
        [
            (
                &json!(FACT_ID),
                &json!("fact"),
                &json!("count effects from claim to settle"),
                &json!(["T7"])
            ),
            (
                &json!(RULE_ID),
                &json!("rule"),
                &json!("the schema test binds every version"),
                &json!(["T7"])
            ),
            (
                &json!(TICKET_ID),
                &json!("fact"),
                &json!("a ticket's scratch is archived with its number"),
                &json!(["T7"])
            ),
        ]
    );
    assert_eq!(
        (
            &proposals[0]["task"],
            &proposals[0]["priority"],
            &proposals[0]["size"],
            &proposals[0]["project"]
        ),
        (&json!("team"), &json!(3), &json!("S"), &json!("proj"))
    );
    let body = proposals[0]["body"].as_str().expect("a body");
    assert_eq!(
        home.text(&format!("proposals/{body}.md")).as_deref(),
        Some(FACT)
    );

    let again = served
        .collect(&[("/w/T7/.scratch/task/memory.md", &format!("{FACT}\n{RULE}"))])
        .expect("collected again");
    assert_eq!(again.opened, Vec::<String>::new());
    assert_eq!(again.kept, [FACT_ID, RULE_ID, TICKET_ID]);
    assert_eq!(
        again.unread,
        ["tasks/T7/scratch--03/memory.md: the memory no-description has no description"]
    );
    assert_eq!(home.events("proposal-proposed").len(), 3);

    let changed = served
        .collect(&[("/w/m.md", &FACT.replace("nothing", "little"))])
        .expect("collected with a change");
    assert_eq!(
        changed.unread[0],
        format!(
            "/w/m.md: {FACT_ID} was collected already with another body; rename the memory to propose it"
        )
    );
    let unknown = served.client.memory_collect(&MemoryCollectRequest {
        task: "T9".to_owned(),
        files: Vec::new(),
    });
    assert_eq!(
        unknown.map_err(|error| error.to_string()),
        Err("T9 is no task of the ledger".to_owned())
    );

    let listed = served.client.memory_list().expect("the list");
    let states: Vec<(&str, &str, &str)> = listed
        .items
        .iter()
        .map(|item| {
            (
                item.proposal.as_str(),
                item.kind.as_str(),
                item.state.as_str(),
            )
        })
        .collect();
    assert_eq!(
        states,
        [
            (FACT_ID, "fact", "proposed"),
            (RULE_ID, "rule", "proposed"),
            (TICKET_ID, "fact", "proposed")
        ]
    );
}

#[test]
fn collect_reads_no_archived_memory_md_that_is_a_link_naming_it_and_nothing_it_points_at() {
    let home = Home::new(&[opened("T7"), ticket_added("T7", "03")]);
    let outside = home.root.join("outside.md");
    fs::write(&outside, format!("fixture-secret-line\n{TICKET}")).expect("the target");
    fs::create_dir_all(home.records().join("tasks/T7/scratch--03")).expect("the archive");
    std::os::unix::fs::symlink(
        &outside,
        home.records().join("tasks/T7/scratch--03/memory.md"),
    )
    .expect("the link");
    let served = home.serve();
    let answer = served.collect(&[]).expect("collected");
    assert_eq!(answer.opened, Vec::<String>::new());
    assert_eq!(
        answer.unread,
        ["tasks/T7/scratch--03/memory.md: it is a link, so no memory of it is proposed"]
    );
    assert!(home.events("proposal-proposed").is_empty());
}

#[test]
fn collect_names_an_archived_memory_md_that_is_there_but_cannot_be_read_and_none_that_is_not_there()
{
    let home = Home::new(&[
        opened("T7"),
        ticket_added("T7", "03"),
        ticket_added("T7", "04"),
    ]);
    fs::create_dir_all(home.records().join("tasks/T7/scratch--03/memory.md"))
        .expect("a directory where the file goes");
    fs::create_dir_all(home.records().join("tasks/T7/scratch--04")).expect("the archive");
    let served = home.serve();
    let answer = served.collect(&[]).expect("collected");
    assert_eq!(answer.opened, Vec::<String>::new());
    assert_eq!(
        answer.unread,
        ["tasks/T7/scratch--03/memory.md: it cannot be read, so no memory of it is proposed"]
    );
    assert!(home.events("proposal-proposed").is_empty());
}

#[test]
fn collect_names_an_archived_memory_md_it_cannot_look_at() {
    let home = Home::new(&[opened("T7"), ticket_added("T7", "03")]);
    let scratch = home.records().join("tasks/T7/scratch--03");
    fs::create_dir_all(&scratch).expect("the archive");
    fs::write(
        scratch.join("memory.md"),
        "---\nname: kept\ndescription: a fact\n---\n",
    )
    .expect("memory.md");
    let served = home.serve();
    fs::set_permissions(&scratch, fs::Permissions::from_mode(0o000)).expect("closed");
    let answer = served.collect(&[]);
    fs::set_permissions(&scratch, fs::Permissions::from_mode(0o700)).expect("opened again");
    let answer = answer.expect("collected");
    assert_eq!(answer.opened, Vec::<String>::new());
    assert_eq!(
        answer.unread,
        ["tasks/T7/scratch--03/memory.md: it cannot be read, so no memory of it is proposed"]
    );
}

#[test]
fn approve_scans_and_files_a_fact_and_a_rule_only_with_rule_and_refuses_a_name_filed_already() {
    let (home, served) = collected();
    let refused = served.approve(RULE_ID, false).expect_err("a rule");
    assert_eq!(refused.class(), Class::Refused);
    assert_eq!(
        refused.to_string(),
        format!(
            "{RULE_ID} is a rule, which the memory review decides: team memory revise files it from a review's changes, team memory approve {RULE_ID} --rule files it alone, team memory ticket {RULE_ID} makes it work"
        )
    );
    assert_eq!(
        served
            .approve(FACT_ID, true)
            .map_err(|error| error.to_string()),
        Err(format!(
            "{FACT_ID} is a fact: team memory approve {FACT_ID} files it, without --rule"
        ))
    );
    assert_eq!(home.scanned(), "");

    let filed = served.approve(FACT_ID, false).expect("the fact is filed");
    assert_eq!(
        filed,
        "memory/proj/drain-at-the-claim.md - [count effects from claim to settle](drain-at-the-claim.md) - A handler cut before its claim has done nothing."
    );
    assert!(
        home.scanned()
            .starts_with("--what team-memory --task T7 --file "),
        "{}",
        home.scanned()
    );
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md"),
        Some(by_approve(FACT))
    );
    served.approve(RULE_ID, true).expect("the rule is filed");
    assert_eq!(
        home.text("memory/proj/schema-binds.md"),
        Some(by_approve(RULE))
    );
    assert_eq!(
        home.text("memory/proj/MEMORY.md").as_deref(),
        Some(
            "- [count effects from claim to settle](drain-at-the-claim.md) - A handler cut before its claim has done nothing.\n- [the schema test binds every version](schema-binds.md) - Compare every published version.\n"
        )
    );
    assert_eq!(
        home.events("proposal-approved"),
        [
            json!({"task": "team", "event": "proposal-approved", "proposal": FACT_ID, "by": "coordinator"}),
            json!({"task": "team", "event": "proposal-approved", "proposal": RULE_ID, "by": "coordinator", "note": "memory review"}),
        ]
    );
    assert_eq!(home.staged(), Vec::<String>::new());
    assert_eq!(
        served
            .approve(FACT_ID, false)
            .map(|_| ())
            .map_err(|error| error.class()),
        Err(Class::Refused)
    );

    home.write("memory/proj/ticket-scratch.md", "by hand\n");
    assert_eq!(
        served
            .approve(TICKET_ID, false)
            .map_err(|error| error.to_string()),
        Err(format!(
            "memory/proj/ticket-scratch.md is there already: while {TICKET_ID} still waits, to put it in that one's place, read both and, unless the old one records a decision of Daniel's, run team memory approve {TICKET_ID} --replace, with --rule for a rule; to file it as a new memory, give it another name with team queue amend {TICKET_ID} --body <file> and approve it then"
        ))
    );
    let listed = served.client.memory_list().expect("the list");
    let files: Vec<Option<&str>> = listed
        .items
        .iter()
        .map(|item| item.file.as_deref())
        .collect();
    assert_eq!(
        files,
        [
            Some("memory/proj/drain-at-the-claim.md"),
            Some("memory/proj/schema-binds.md"),
            None
        ]
    );
}

#[test]
fn approve_drops_a_proposals_own_checked_and_asked_lines_before_its_stamp() {
    let home = Home::new(&[opened("T7")]);
    home.write("memory/proj/MEMORY.md", "");
    let served = home.serve();
    let own = FACT.replacen(
        "metadata:\n",
        "metadata:\n  checked: 2026-01-01 00000000 T3\n  asked: T3\n  until: T9 closed\n",
        1,
    );
    served
        .collect(&[("/w/memory.md", &own)])
        .expect("collected");
    served.approve(FACT_ID, false).expect("filed");
    let bare = FACT.replacen("metadata:\n", "metadata:\n  until: T9 closed\n", 1);
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md"),
        Some(by_approve(&bare))
    );
}

#[test]
fn a_memory_the_scan_refuses_is_neither_approved_nor_filed() {
    let home = Home::new(&[opened("T7")]);
    let served = home.serve();
    let secret = FACT.replace("nothing", "REFUSE");
    served
        .collect(&[("/w/memory.md", &secret)])
        .expect("collected");
    let refused = served.approve(FACT_ID, false).expect_err("scanned");
    assert_eq!(refused.class(), Class::Refused);
    assert!(
        refused.to_string().contains("refused at secrets:x"),
        "{refused}"
    );
    assert_eq!(home.events("proposal-approved"), Vec::<Value>::new());
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
    assert_eq!(home.staged(), Vec::<String>::new());
}

#[test]
fn the_list_names_an_approved_memorys_file_only_once_it_is_there() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
    ]);
    home.body(FACT);
    let served = home.serve();
    let listed = served.client.memory_list().expect("the list");
    let shown: Vec<(&str, Option<&str>)> = listed
        .items
        .iter()
        .map(|item| (item.state.as_str(), item.file.as_deref()))
        .collect();
    assert_eq!(shown, [("approved", None)]);
    home.write("memory/proj/drain-at-the-claim.md", FACT);
    let listed = served.client.memory_list().expect("the list");
    assert_eq!(
        listed.items[0].file.as_deref(),
        Some("memory/proj/drain-at-the-claim.md")
    );
}

#[test]
fn a_start_leaves_staged_a_memory_whose_name_another_memory_filed_since() {
    const OTHER_ID: &str = "proj-t8-memory-drain-at-the-claim";
    const LATER_ID: &str = "proj-t7-memory-later";
    let other = FACT.replace("nothing", "little");
    let later = FACT.replace("drain-at-the-claim", "later");
    let home = Home::new(&[
        opened("T7"),
        opened("T8"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
        proposed(OTHER_ID, "fact", &other),
        proposed(LATER_ID, "fact", &later),
        approved(LATER_ID),
    ]);
    for text in [FACT, &other, &later] {
        home.body(text);
    }
    let served = home.serve();
    served.approve(OTHER_ID, false).expect("filed");
    drop(served);
    home.stage(FACT_ID, INDEX_RECORD, FACT);
    home.stage(LATER_ID, INDEX_RECORD, &later);

    let again = home.serve();
    until("the start files the later memory", || {
        home.text("memory/proj/later.md").is_some()
    });
    again
        .client
        .memory_list()
        .expect("the list, after the start's one job");
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md"),
        Some(by_approve(&other))
    );
    assert_eq!(home.staged(), record_and_text(FACT_ID));
}

#[test]
fn approve_refuses_a_memory_whose_project_is_no_directory_name() {
    let home = Home::new(&[
        opened("T7"),
        json!({
            "ts": START, "task": "team", "event": "proposal-proposed", "proposal": "a-fact",
            "kind": "fact", "project": "../outside", "summary": "s", "priority": 3, "size": "S",
            "body": BodyHash::of(FACT.as_bytes()),
        }),
    ]);
    home.body(FACT);
    let served = home.serve();
    assert_eq!(
        served.approve("a-fact", false).map_err(|error| error.to_string()),
        Err("the project \"../outside\" is no directory name: letters, digits, dots, dashes and underscores".to_owned())
    );
    assert!(!home.root.join("outside").exists());
    assert_eq!(home.events("proposal-approved"), Vec::<Value>::new());
}

const NOTE: &str = "---
name: topic-ci
description: \"CI: runs and results\"
metadata:
  type: reference
---
";

fn two_topics(home: &Home) {
    home.write("memory/proj/topic-ci.md", NOTE);
    home.write(
        "memory/proj/topic-tests.md",
        &NOTE.replace("topic-ci", "topic-tests"),
    );
    home.write(
        "memory/proj/MEMORY.md",
        "- [CI: runs and results](topic-ci.md)\n- [CI: runs and results](topic-tests.md)\n",
    );
}

#[test]
fn approve_warns_when_the_index_is_past_what_a_session_loads() {
    let (home, served) = collected();
    home.write("memory/proj/MEMORY.md", &"- [a](a.md)\n".repeat(200));
    home.write("memory/proj/topic-ci.md", NOTE);
    let answer = served
        .approve_into(FACT_ID, false, Some("ci"), false)
        .expect("filed");
    assert_eq!(answer.warnings.len(), 1, "{:?}", answer.warnings);
    assert!(
        answer.warnings[0].starts_with("memory/proj/MEMORY.md holds 200 lines and "),
        "{:?}",
        answer.warnings
    );
    assert!(
        answer.warnings[0].contains("past the headroom of 150 lines or 18750 characters"),
        "{:?}",
        answer.warnings
    );
    home.write("memory/proj/MEMORY.md", &"- [a](a.md)\n".repeat(201));
    let answer = served
        .approve_into(RULE_ID, true, Some("ci"), false)
        .expect("filed");
    assert!(
        answer.warnings[0].starts_with("memory/proj/MEMORY.md holds 201 lines and "),
        "{:?}",
        answer.warnings
    );
    assert!(
        answer.warnings[0].contains("past the 200 lines or 25000 characters a session loads"),
        "{:?}",
        answer.warnings
    );
}

#[test]
fn approve_with_a_topic_files_its_line_in_the_note_and_leaves_memory_md_as_it_was() {
    let (home, served) = collected();
    two_topics(&home);
    let index = home.text("memory/proj/MEMORY.md");
    let answer = served
        .approve_into(FACT_ID, false, Some("ci"), false)
        .expect("filed");
    assert_eq!(answer.file, "memory/proj/drain-at-the-claim.md");
    assert_eq!(
        answer.line,
        "- [count effects from claim to settle](drain-at-the-claim.md)"
    );
    assert_eq!(answer.warnings, Vec::<String>::new());
    assert_eq!(
        home.text("memory/proj/topic-ci.md"),
        Some(format!(
            "{NOTE}\n- [count effects from claim to settle](drain-at-the-claim.md)\n"
        ))
    );
    assert_eq!(
        home.text("memory/proj/topic-tests.md").as_deref(),
        Some(NOTE.replace("topic-ci", "topic-tests").as_str())
    );
    assert_eq!(home.text("memory/proj/MEMORY.md"), index);
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md"),
        Some(by_approve(FACT))
    );
    assert_eq!(home.staged(), Vec::<String>::new());
    assert_eq!(home.events("proposal-approved").len(), 1);
}

#[test]
fn approve_files_into_a_note_with_a_capital_prefix_and_warns_about_that_file() {
    let (home, served) = collected();
    home.write(
        "memory/proj/Topic-ci.md",
        &format!("{NOTE}\n{}", "- [a](a.md)\n".repeat(400)),
    );
    let answer = served
        .approve_into(FACT_ID, false, Some("ci"), false)
        .expect("filed");
    let note = home.text("memory/proj/Topic-ci.md").expect("the note");
    assert!(note.contains("](drain-at-the-claim.md)"), "{note}");
    let listed: Vec<String> = fs::read_dir(home.records().join("memory/proj"))
        .expect("the project's directory")
        .filter_map(|entry| entry.ok()?.file_name().into_string().ok())
        .filter(|name| name.to_ascii_lowercase().starts_with("topic-"))
        .collect();
    assert_eq!(listed, ["Topic-ci.md"]);
    assert!(
        answer
            .warnings
            .iter()
            .any(|warning| warning.starts_with("memory/proj/Topic-ci.md is ")),
        "{:?}",
        answer.warnings
    );
}

#[test]
fn approve_on_a_project_with_topic_notes_refuses_what_names_no_place_and_stages_and_logs_nothing() {
    let (home, served) = collected();
    two_topics(&home);
    let refused = |topic: Option<&str>, standalone: bool| {
        served
            .approve_into(FACT_ID, false, topic, standalone)
            .map(|_| ())
            .map_err(|error| (error.class(), error.to_string()))
    };
    assert_eq!(
        refused(None, false),
        Err((
            Class::Refused,
            format!(
                "proj keeps topic notes: file {FACT_ID} with --topic <name> (ci, tests), or with --standalone for a line in MEMORY.md"
            )
        ))
    );
    assert_eq!(
        refused(Some("nope"), false),
        Err((
            Class::Refused,
            "memory/proj/topic-nope.md is no topic note; its topics are ci, tests: file it with --topic <one of them>, or add the topic with team memory regroup proj".to_owned()
        ))
    );
    assert_eq!(
        refused(Some("ci"), true),
        Err((
            Class::Refused,
            format!(
                "--topic and --standalone are exclusive: file {FACT_ID} in one topic note, or in MEMORY.md"
            )
        ))
    );
    assert_eq!(home.events("proposal-approved"), Vec::<Value>::new());
    assert_eq!(home.staged(), Vec::<String>::new());
    assert_eq!(home.scanned(), "");
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
}

#[test]
fn approve_with_a_topic_on_a_project_with_no_note_is_refused_naming_the_regroup() {
    let (home, served) = collected();
    let refused = served
        .approve_into(FACT_ID, false, Some("ci"), false)
        .map(|_| ())
        .map_err(|error| error.to_string());
    assert_eq!(
        refused,
        Err("memory/proj/topic-ci.md is no topic note; proj keeps no topic notes: file it with --topic <one of them>, or add the topic with team memory regroup proj".to_owned())
    );
    assert_eq!(home.events("proposal-approved"), Vec::<Value>::new());
    assert_eq!(home.staged(), Vec::<String>::new());
}

#[test]
fn approve_standalone_files_in_memory_md_and_is_refused_once_the_index_would_pass_its_headroom() {
    let (home, served) = collected();
    two_topics(&home);
    let answer = served
        .approve_into(FACT_ID, false, None, true)
        .expect("standalone");
    assert!(answer.line.contains(" - A handler cut"), "{}", answer.line);
    let index = home.text("memory/proj/MEMORY.md").expect("the index");
    assert!(index.contains("(drain-at-the-claim.md)"), "{index}");
    assert!(
        !home
            .text("memory/proj/topic-ci.md")
            .expect("the note")
            .contains("drain-at-the-claim")
    );

    let full = "- [a](a.md)\n".repeat(150);
    home.write("memory/proj/MEMORY.md", &full);
    let refused = served
        .approve_into(RULE_ID, true, None, true)
        .map(|_| ())
        .map_err(|error| (error.class(), error.to_string()));
    let Err((Class::Refused, why)) = refused else {
        panic!("not refused: {refused:?}");
    };
    assert!(
        why.starts_with("memory/proj/MEMORY.md would hold 151 lines and "),
        "{why}"
    );
    assert!(
        why.ends_with(
            "past the headroom of 150 lines or 18750 characters: file it with --topic <name>, or move lines into topic notes with team memory regroup proj"
        ),
        "{why}"
    );
    assert_eq!(home.text("memory/proj/MEMORY.md"), Some(full));
    assert_eq!(home.events("proposal-approved").len(), 1);
    assert_eq!(home.text("memory/proj/schema-binds.md"), None);
    assert_eq!(home.staged(), Vec::<String>::new());
}

#[test]
fn approve_with_neither_flag_on_a_project_with_no_note_files_as_before_while_there_is_room_and_refuses_past_it()
 {
    let (home, served) = collected();
    served.approve(FACT_ID, false).expect("filed in MEMORY.md");
    assert!(
        home.text("memory/proj/MEMORY.md")
            .expect("the index")
            .contains("(drain-at-the-claim.md)")
    );
    home.write("memory/proj/MEMORY.md", &"- [a](a.md)\n".repeat(150));
    let refused = served
        .approve(RULE_ID, true)
        .expect_err("past the headroom");
    assert_eq!(refused.class(), Class::Refused);
    assert!(
        refused
            .to_string()
            .starts_with("memory/proj/MEMORY.md would hold 151 lines and "),
        "{refused}"
    );
    assert_eq!(home.events("proposal-approved").len(), 1);
}

#[test]
fn approve_warns_when_the_note_it_wrote_passes_4096_bytes_naming_the_regroup() {
    let (home, served) = collected();
    let filler: String = (0..40)
        .map(|at| format!("- [{}](m{at}.md)\n", "x".repeat(100)))
        .collect();
    home.write("memory/proj/topic-ci.md", &format!("{NOTE}\n{filler}"));
    let answer = served
        .approve_into(FACT_ID, false, Some("ci"), false)
        .expect("filed");
    assert_eq!(answer.warnings.len(), 1, "{:?}", answer.warnings);
    assert!(
        answer.warnings[0].starts_with("memory/proj/topic-ci.md is 4"),
        "{:?}",
        answer.warnings
    );
    assert!(
        answer.warnings[0].ends_with(
            "bytes, past the 4096 bytes recall shows: split it with team memory regroup proj"
        ),
        "{:?}",
        answer.warnings
    );
}

#[test]
fn drop_refuses_a_memory_a_task_opened_and_did_not_close() {
    let home = Home::new(&[
        opened("T7"),
        proposed("a-fact", "fact", FACT),
        approved("a-fact"),
        json!({"ts": START, "task": "T7", "event": "proposal-opened", "proposal": "a-fact"}),
    ]);
    let served = home.serve();
    let refused = served
        .client
        .memory_drop(&MemoryDropRequest {
            id: "a-fact".to_owned(),
            reason: "wrong".to_owned(),
        })
        .map(|_| ())
        .map_err(|error| error.to_string());
    assert_eq!(
        refused,
        Err("proposal a-fact is opened already: a task builds it; only once T7 closes with no whole merge may it be dropped".to_owned())
    );
    assert_eq!(home.events("proposal-dropped"), Vec::<Value>::new());
}

#[test]
fn drop_unfiles_a_filed_memory_and_ticket_turns_a_proposed_rule_into_work() {
    let (home, served) = collected();
    served.approve(FACT_ID, false).expect("filed");
    let dropped = served
        .client
        .memory_drop(&MemoryDropRequest {
            id: FACT_ID.to_owned(),
            reason: "wrong".to_owned(),
        })
        .expect("dropped");
    assert_eq!(
        dropped.unfiled.as_deref(),
        Some("memory/proj/drain-at-the-claim.md")
    );
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
    assert_eq!(home.text("memory/proj/MEMORY.md").as_deref(), Some(""));
    let unfiled = served
        .client
        .memory_drop(&MemoryDropRequest {
            id: TICKET_ID.to_owned(),
            reason: "not needed".to_owned(),
        })
        .expect("dropped");
    assert_eq!(unfiled.unfiled, None);
    assert_eq!(
        home.events("proposal-dropped"),
        [
            json!({"task": "team", "event": "proposal-dropped", "proposal": FACT_ID, "reason": "wrong"}),
            json!({"task": "team", "event": "proposal-dropped", "proposal": TICKET_ID, "reason": "not needed"}),
        ]
    );

    let ticket = |id: &str| {
        served.client.memory_ticket(&MemoryTicketRequest {
            id: id.to_owned(),
            summary: "check it in team-close".to_owned(),
        })
    };
    assert_eq!(
        ticket(FACT_ID)
            .map(|_| ())
            .map_err(|error| error.to_string()),
        Err(format!(
            "{FACT_ID} is a dropped fact proposal: only a proposed rule is made work"
        ))
    );
    assert_eq!(ticket(RULE_ID).expect("made work").kind, "work");
    assert_eq!(
        home.events("proposal-amended"),
        [
            json!({"task": "team", "event": "proposal-amended", "proposal": RULE_ID, "kind": "work", "summary": "check it in team-close"})
        ]
    );
    let listed = served.client.memory_list().expect("the list");
    assert!(listed.items.iter().all(|item| item.proposal != RULE_ID));
    let queued = served.client.queue().expect("the queue");
    let work = queued
        .items
        .iter()
        .find(|item| item.proposal == RULE_ID)
        .expect("the rule is queued work");
    assert_eq!(
        (work.kind.as_str(), work.state.as_str()),
        ("work", "proposed")
    );
}

#[test]
fn a_staged_approval_is_filed_once_at_the_next_start_and_a_memory_deleted_by_hand_stays_deleted() {
    let gone = FACT.replace("drain-at-the-claim", "deleted-by-hand");
    let unapproved = FACT.replace("drain-at-the-claim", "not-approved");
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
        proposed("proj-t7-memory-deleted-by-hand", "fact", &gone),
        approved("proj-t7-memory-deleted-by-hand"),
        proposed("proj-t7-memory-not-approved", "fact", &unapproved),
    ]);
    for text in [FACT, &gone, &unapproved] {
        home.body(text);
    }
    home.write(&format!(".scratch/memory-filing/{FACT_ID}.md"), FACT);
    home.write(
        ".scratch/memory-filing/proj-t7-memory-not-approved.md",
        &unapproved,
    );
    let served = home.serve();
    until("the staged memories are finished", || {
        home.staged().is_empty()
    });
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md").as_deref(),
        Some(FACT)
    );
    let index = "- [count effects from claim to settle](drain-at-the-claim.md) - A handler cut before its claim has done nothing.\n";
    assert_eq!(home.text("memory/proj/MEMORY.md").as_deref(), Some(index));
    assert_eq!(home.text("memory/proj/deleted-by-hand.md"), None);
    assert_eq!(home.text("memory/proj/not-approved.md"), None);
    drop(served);

    home.write(
        ".scratch/memory-filing/proj-t7-memory-not-approved.md",
        &unapproved,
    );
    let again = home.serve();
    until("the second start's job has begun", || {
        home.staged().is_empty()
    });
    again
        .client
        .memory_list()
        .expect("the list, once the start's one job has run");
    assert_eq!(home.text("memory/proj/MEMORY.md").as_deref(), Some(index));
    assert_eq!(home.text("memory/proj/deleted-by-hand.md"), None);
    assert_eq!(home.events("proposal-approved").len(), 2);
}

#[test]
fn drop_removes_a_filed_memorys_line_from_the_topic_note_that_lists_it_and_its_file() {
    let (home, served) = collected();
    two_topics(&home);
    served
        .approve_into(FACT_ID, false, Some("ci"), false)
        .expect("filed in a topic");
    served
        .approve_into(RULE_ID, true, Some("ci"), false)
        .expect("filed in the same topic");
    let dropped = served
        .client
        .memory_drop(&MemoryDropRequest {
            id: FACT_ID.to_owned(),
            reason: "wrong".to_owned(),
        })
        .expect("dropped");
    assert_eq!(
        dropped.unfiled.as_deref(),
        Some("memory/proj/drain-at-the-claim.md")
    );
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
    assert_eq!(
        home.text("memory/proj/topic-ci.md"),
        Some(format!(
            "{NOTE}\n- [the schema test binds every version](schema-binds.md)\n"
        ))
    );
    assert!(
        home.text("memory/proj/schema-binds.md").is_some(),
        "the other memory stays"
    );
}

#[test]
fn a_staged_copy_with_a_topic_is_finished_into_that_topic_at_the_next_start_and_one_with_the_topic_gone_stays()
 {
    const LATER_ID: &str = "proj-t7-memory-later";
    let later = FACT.replace("drain-at-the-claim", "later");
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
        proposed(LATER_ID, "fact", &later),
        approved(LATER_ID),
    ]);
    for text in [FACT, &later] {
        home.body(text);
    }
    two_topics(&home);
    let index = home.text("memory/proj/MEMORY.md");
    home.stage(FACT_ID, CI_RECORD, FACT);
    home.stage(LATER_ID, r#"{"place":"topic","topic":"gone"}"#, &later);
    let served = home.serve();
    until("the staged memory is finished", || {
        home.text("memory/proj/drain-at-the-claim.md").is_some()
    });
    served
        .client
        .memory_list()
        .expect("the list, once the start's one job has run");
    assert_eq!(
        home.text("memory/proj/topic-ci.md"),
        Some(format!(
            "{NOTE}\n- [count effects from claim to settle](drain-at-the-claim.md)\n"
        ))
    );
    assert_eq!(home.text("memory/proj/MEMORY.md"), index);
    assert_eq!(home.text("memory/proj/later.md"), None);
    assert_eq!(home.staged(), record_and_text(LATER_ID));
}

const HELD: &str = "---
name: drain-at-the-claim
description: an old account
metadata:
  type: project
---

The old text.
";

const FACT_INDEX_LINE: &str = "- [count effects from claim to settle](drain-at-the-claim.md) - A handler cut before its claim has done nothing.";
const HELD_INDEX_LINE: &str = "- [an old account](drain-at-the-claim.md) - The old text.";

fn held(home: &Home) {
    two_topics(home);
    home.write("memory/proj/drain-at-the-claim.md", HELD);
    home.write(
        "memory/proj/topic-ci.md",
        &format!("{NOTE}\n- [an old account](drain-at-the-claim.md)\n- [stays](other.md)\n"),
    );
}

#[test]
fn approve_replace_files_the_proposal_over_the_memory_of_its_name_and_rewrites_its_line_in_place() {
    let (home, served) = collected();
    held(&home);
    let before = tree(&home);
    let answer = served
        .approve_over(FACT_ID, false, None, false)
        .expect("filed");
    assert_eq!(answer.file, "memory/proj/drain-at-the-claim.md");
    assert_eq!(
        answer.line,
        "- [count effects from claim to settle](drain-at-the-claim.md)"
    );
    assert_eq!(answer.warnings, Vec::<String>::new());
    let expected: Vec<(String, String)> = before
        .into_iter()
        .map(|(path, text)| {
            let text = if path.ends_with("drain-at-the-claim.md") {
                by_approve(FACT)
            } else {
                text.replace("an old account", "count effects from claim to settle")
            };
            (path, text)
        })
        .collect();
    assert_eq!(tree(&home), expected);
    assert_eq!(home.staged(), Vec::<String>::new());
    let events = home.events("proposal-approved");
    assert_eq!(events.len(), 1);
    assert_eq!(events[0]["proposal"], FACT_ID);
    assert_eq!(events[0]["by"], "coordinator");
    assert_eq!(events[0].get("note"), None);

    home.write("memory/proj/schema-binds.md", HELD);
    let answer = served
        .approve_over(RULE_ID, true, None, false)
        .expect("filed over a memory no line lists");
    assert_eq!(answer.line, "");
    assert_eq!(
        answer.warnings,
        [
            "no line of MEMORY.md or a topic note links memory/proj/schema-binds.md, so its new description is in no listing"
        ]
    );
    assert_eq!(
        home.text("memory/proj/schema-binds.md"),
        Some(by_approve(RULE))
    );
}

#[test]
fn approve_replace_is_refused_for_no_memory_of_the_name_for_one_of_daniels_word_and_with_a_place() {
    let (home, served) = collected();
    two_topics(&home);
    let path = "memory/proj/drain-at-the-claim.md";
    let refused = |topic: Option<&str>, standalone: bool| {
        served
            .approve_over(FACT_ID, false, topic, standalone)
            .expect_err("refused")
            .to_string()
    };
    assert_eq!(
        refused(None, false),
        format!(
            "{path} is not there: --replace files {FACT_ID} over the memory of its name, so run team memory approve {FACT_ID} without it"
        )
    );
    held(&home);
    let with_place = format!(
        "--replace files {FACT_ID} where the old memory is listed: it takes no --topic and no --standalone"
    );
    assert_eq!(refused(Some("ci"), false), with_place);
    assert_eq!(refused(None, true), with_place);
    for key in ["word: 2026-07-01", "asked: T3"] {
        home.write(
            path,
            &HELD.replacen("metadata:\n", &format!("metadata:\n  {key}\n"), 1),
        );
        let before = tree(&home);
        assert_eq!(
            refused(None, false),
            format!(
                "{path} is a memory of Daniel's word, which changes through a memory review's ask: drop {FACT_ID}, or give it another name with team queue amend {FACT_ID} --body <file>"
            )
        );
        assert_eq!(tree(&home), before);
    }
    assert_eq!(home.staged(), Vec::<String>::new());
    assert!(home.events("proposal-approved").is_empty());
}

#[test]
fn an_approve_stopped_between_its_event_and_its_filing_files_the_stamped_bytes_at_the_next_start() {
    let home = Home::new(&[opened("T7"), proposed(FACT_ID, "fact", FACT)]);
    home.body(FACT);
    home.write("memory/proj/other.md", "by hand\n");
    let directory = home.records().join("memory/proj");
    let writable = |mode: u32| {
        std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(mode))
            .expect("the directory's mode");
    };
    let served = home.serve();
    writable(0o555);
    let stopped = served.approve(FACT_ID, false);
    writable(0o755);
    stopped.expect_err("the filing fails");
    assert_eq!(home.events("proposal-approved").len(), 1);
    assert_eq!(home.staged(), record_and_text(FACT_ID));
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
    drop(served);

    let _served = home.serve();
    until("the staged memory is finished", || home.staged().is_empty());
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md"),
        Some(by_approve(FACT))
    );
}

#[test]
fn an_approved_memory_is_not_counted_as_never_checked() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        proposed(RULE_ID, "rule", RULE),
    ]);
    home.body(FACT);
    home.body(RULE);
    home.memory("proj", "never", "", None);
    let served = home.serve();
    served.approve(FACT_ID, false).expect("the fact is filed");
    served.approve(RULE_ID, true).expect("the rule is filed");
    let answer = served.due(&["proj"]).expect("answered");
    assert_eq!(answer.projects[0].due.unchecked, 1);
}

#[test]
fn a_replace_stopped_before_its_filing_is_finished_over_the_old_memory_at_the_next_start() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
        proposed(RULE_ID, "rule", RULE),
        approved(RULE_ID),
    ]);
    held(&home);
    home.write("memory/proj/schema-binds.md", "by hand\n");
    let stamped = by_approve(FACT);
    home.stage_replace(&stamped, Some(HELD));
    home.stage(RULE_ID, INDEX_RECORD, RULE);
    let served = home.serve();
    until("the staged replace is finished", || {
        home.staged() == record_and_text(RULE_ID)
    });
    served
        .client
        .memory_list()
        .expect("the list, once the start's one job has run");
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md"),
        Some(stamped)
    );
    assert_eq!(
        home.text("memory/proj/topic-ci.md"),
        Some(format!(
            "{NOTE}\n- [count effects from claim to settle](drain-at-the-claim.md)\n- [stays](other.md)\n"
        ))
    );
    assert_eq!(
        home.text("memory/proj/schema-binds.md").as_deref(),
        Some("by hand\n")
    );
    assert_eq!(home.staged(), record_and_text(RULE_ID));
}

impl Home {
    fn stage_replace(&self, stamped: &str, judged: Option<&str>) {
        let record = judged.map_or_else(|| r#"{"place":"replace"}"#.to_owned(), replace_record);
        self.stage(FACT_ID, &record, stamped);
    }

    fn with_directory_closed<T>(&self, act: impl FnOnce() -> T) -> T {
        let directory = self.records().join("memory/proj");
        let mode = |mode: u32| {
            std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(mode))
                .expect("the directory's mode");
        };
        mode(0o555);
        let done = act();
        mode(0o755);
        done
    }
}

#[test]
fn a_staged_replace_never_lands_at_a_start_on_what_its_approval_did_not_judge() {
    let keyed = |key: &str| HELD.replacen("---\n", &format!("---\n{key}\n"), 1);
    let newer = HELD.replace("\n---\n\n", "\n---\n\nIt changed since. ");
    assert_ne!(newer, HELD);
    let asked = keyed("asked: T3");
    let word = keyed("word: H1");
    for (what, judged, there) in [
        ("a word given since", Some(HELD), Some(word.as_str())),
        ("a word in the judged text", Some(&*word), Some(&*word)),
        ("an ask since", Some(HELD), Some(&*asked)),
        ("a memory gone since", Some(HELD), None),
        ("a newer text", Some(HELD), Some(&*newer)),
        ("no record of the judged text", None, Some(HELD)),
    ] {
        let home = Home::new(&[
            opened("T7"),
            proposed(FACT_ID, "fact", FACT),
            approved(FACT_ID),
            proposed(RULE_ID, "rule", RULE),
            approved(RULE_ID),
        ]);
        held(&home);
        match there {
            Some(text) => home.write("memory/proj/drain-at-the-claim.md", text),
            None => std::fs::remove_file(home.records().join("memory/proj/drain-at-the-claim.md"))
                .expect("the memory goes"),
        }
        home.stage(RULE_ID, INDEX_RECORD, &by_approve(RULE));
        home.stage_replace(&by_approve(FACT), judged);
        let staged: Vec<String> = home
            .staged()
            .into_iter()
            .filter(|file| file.starts_with(FACT_ID))
            .collect();
        let listed = home.text("memory/proj/topic-ci.md");
        let served = home.serve();
        until("the other staged memory is finished", || {
            home.text("memory/proj/schema-binds.md").is_some()
        });
        served
            .client
            .memory_list()
            .expect("the list, once the start's one job has run");
        assert_eq!(
            home.text("memory/proj/drain-at-the-claim.md").as_deref(),
            there,
            "{what}"
        );
        assert_eq!(home.text("memory/proj/topic-ci.md"), listed, "{what}");
        assert_eq!(home.staged(), staged, "{what}");
    }
}

#[test]
fn a_staged_replace_already_over_the_old_memory_is_unstaged_at_the_next_start() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
    ]);
    held(&home);
    let stamped = by_approve(FACT);
    home.write("memory/proj/drain-at-the-claim.md", &stamped);
    home.stage_replace(&stamped, Some(HELD));
    let _served = home.serve();
    until("the finished replace is unstaged", || {
        home.staged().is_empty()
    });
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md"),
        Some(stamped)
    );
}

#[test]
fn dropping_a_replace_that_was_approved_and_not_filed_leaves_the_old_memory() {
    let (home, served) = collected();
    held(&home);
    let before = tree(&home);
    home.with_directory_closed(|| served.approve_over(FACT_ID, false, None, false))
        .expect_err("the filing fails");
    assert_eq!(home.staged(), record_and_text(FACT_ID));
    let dropped = served
        .client
        .memory_drop(&MemoryDropRequest {
            id: FACT_ID.to_owned(),
            reason: "it is wrong".to_owned(),
        })
        .expect("dropped");
    assert_eq!(dropped.unfiled, None);
    assert_eq!(tree(&home), before);
    assert_eq!(home.staged(), Vec::<String>::new());
    assert_eq!(home.events("proposal-dropped").len(), 1);
}

#[test]
fn dropping_a_replace_whose_filing_wrote_its_line_and_not_its_file_puts_the_old_line_back() {
    let (home, served) = collected();
    held(&home);
    home.with_directory_closed(|| served.approve_over(FACT_ID, false, None, false))
        .expect_err("the filing fails");
    let note = home.text("memory/proj/topic-ci.md").expect("the note");
    let index = home.text("memory/proj/MEMORY.md").expect("the index");
    let relisted = note.replace("an old account", "count effects from claim to settle");
    assert_ne!(relisted, note);
    home.write("memory/proj/topic-ci.md", &relisted);
    home.write(
        "memory/proj/MEMORY.md",
        &format!("{index}{FACT_INDEX_LINE}\n"),
    );
    let dropped = served
        .client
        .memory_drop(&MemoryDropRequest {
            id: FACT_ID.to_owned(),
            reason: "it is wrong".to_owned(),
        })
        .expect("dropped");
    assert_eq!(dropped.unfiled, None);
    assert_eq!(home.text("memory/proj/topic-ci.md"), Some(note));
    assert_eq!(
        home.text("memory/proj/MEMORY.md"),
        Some(format!("{index}{HELD_INDEX_LINE}\n"))
    );
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md").as_deref(),
        Some(HELD)
    );
    assert_eq!(home.staged(), Vec::<String>::new());
}

#[test]
fn dropping_an_approved_memory_that_was_never_filed_leaves_the_one_that_took_its_name() {
    for (record, there) in [
        (CI_RECORD.to_owned(), HELD),
        (INDEX_RECORD.to_owned(), HELD),
        (CI_RECORD.to_owned(), FACT),
        (replace_record(FACT), HELD),
    ] {
        let home = Home::new(&[
            opened("T7"),
            proposed(FACT_ID, "fact", FACT),
            approved(FACT_ID),
        ]);
        home.body(FACT);
        held(&home);
        home.write("memory/proj/drain-at-the-claim.md", there);
        let before = tree(&home);
        home.stage(FACT_ID, &record, &by_approve(FACT));
        let served = home.serve();
        let dropped = served
            .client
            .memory_drop(&MemoryDropRequest {
                id: FACT_ID.to_owned(),
                reason: "another took its name".to_owned(),
            })
            .expect("dropped");
        assert_eq!(dropped.unfiled, None, "{record} {there}");
        assert_eq!(tree(&home), before, "{record} {there}");
        assert_eq!(home.staged(), Vec::<String>::new(), "{record} {there}");
        assert_eq!(home.events("proposal-dropped").len(), 1, "{record} {there}");
    }
}

#[test]
fn dropping_an_approved_memory_whose_line_was_written_and_its_file_not_removes_the_line() {
    let (home, served) = collected();
    two_topics(&home);
    let before = tree(&home);
    let listed = format!("{NOTE}\n- [count effects from claim to settle](drain-at-the-claim.md)\n");
    home.with_directory_closed(|| served.approve_into(FACT_ID, false, Some("ci"), false))
        .expect_err("the filing fails");
    assert_eq!(home.staged(), record_and_text(FACT_ID));
    home.write("memory/proj/topic-ci.md", &listed);
    let dropped = served
        .client
        .memory_drop(&MemoryDropRequest {
            id: FACT_ID.to_owned(),
            reason: "it is wrong".to_owned(),
        })
        .expect("dropped");
    assert_eq!(dropped.unfiled, None);
    assert_eq!(
        home.text("memory/proj/topic-ci.md").as_deref(),
        Some(format!("{NOTE}\n").as_str())
    );
    assert_eq!(tree(&home).len(), before.len());
    assert_eq!(home.staged(), Vec::<String>::new());
}

const INDEX_RECORD: &str = r#"{"place":"index"}"#;
const CI_RECORD: &str = r#"{"place":"topic","topic":"ci"}"#;
const FACT_NOTE_LINE: &str = "- [count effects from claim to settle](drain-at-the-claim.md)";
const HELD_NOTE_LINE: &str = "- [an old account](drain-at-the-claim.md)";

fn record_and_text(id: &str) -> [String; 2] {
    [format!("{id}.json"), format!("{id}.md")]
}

fn replace_record(judged: &str) -> String {
    format!(r#"{{"place":"replace","judged":"{}"}}"#, mark(Some(judged)))
}

fn parsed(text: &str) -> Value {
    serde_json::from_str(text).expect("it parses")
}

fn newer() -> String {
    HELD.replace("The old text.", "Another text.")
}

fn held_and_listed(home: &Home) {
    held(home);
    let index = home.text("memory/proj/MEMORY.md").expect("the index");
    home.write(
        "memory/proj/MEMORY.md",
        &format!("{index}{HELD_INDEX_LINE}\n"),
    );
}

fn list_the_dropped_memory(home: &Home) {
    for (path, old, new) in [
        ("memory/proj/topic-ci.md", HELD_NOTE_LINE, FACT_NOTE_LINE),
        ("memory/proj/MEMORY.md", HELD_INDEX_LINE, FACT_INDEX_LINE),
    ] {
        let text = home.text(path).expect("the listing");
        assert!(text.contains(old), "{text}");
        home.write(path, &text.replace(old, new));
    }
}

type Files = Vec<(&'static str, String)>;

fn old_forms() -> Vec<(&'static str, Files, String)> {
    let stamped = by_approve(FACT);
    let judged = replace_record(HELD);
    let marked = mark(Some(HELD));
    let file = |suffix: &'static str, text: &str| (suffix, text.to_owned());
    vec![
        (
            "index, the copy alone",
            vec![file(".md", &stamped)],
            INDEX_RECORD.to_owned(),
        ),
        (
            "topic, the copy alone",
            vec![file("@ci.md", &stamped)],
            CI_RECORD.to_owned(),
        ),
        (
            "topic, cut off after the record",
            vec![file(".json", CI_RECORD), file("@ci.md", &stamped)],
            CI_RECORD.to_owned(),
        ),
        (
            "topic, cut off after the new text",
            vec![
                file(".json", CI_RECORD),
                file(".md", &stamped),
                file("@ci.md", &stamped),
            ],
            CI_RECORD.to_owned(),
        ),
        (
            "replace, the copy and its mark",
            vec![file("=.md", &stamped), file("=.mark", &marked)],
            judged.clone(),
        ),
        (
            "replace, cut off after the record",
            vec![
                file(".json", &judged),
                file("=.md", &stamped),
                file("=.mark", &marked),
            ],
            judged.clone(),
        ),
        (
            "replace, cut off after the new text",
            vec![
                file(".json", &judged),
                file(".md", &stamped),
                file("=.md", &stamped),
                file("=.mark", &marked),
            ],
            judged.clone(),
        ),
        (
            "replace, cut off after the old copy's removal",
            vec![
                file(".json", &judged),
                file(".md", &stamped),
                file("=.mark", &marked),
            ],
            judged.clone(),
        ),
    ]
}

#[test]
fn a_start_turns_each_old_staged_copy_and_files_it_to_the_place_its_name_says() {
    for (what, files, record) in old_forms() {
        let home = Home::new(&[
            opened("T7"),
            proposed(FACT_ID, "fact", FACT),
            approved(FACT_ID),
        ]);
        home.body(FACT);
        let replace = parsed(&record)["place"] == "replace";
        if replace {
            held(&home);
        } else {
            two_topics(&home);
        }
        let note = home.text("memory/proj/topic-ci.md").expect("the note");
        let index = home.text("memory/proj/MEMORY.md").expect("the index");
        for (suffix, text) in &files {
            home.stage_file(&format!("{FACT_ID}{suffix}"), text);
        }
        let served = home.serve();
        until(what, || home.staged().is_empty());
        served.client.memory_list().expect("the list");
        assert_eq!(
            home.text("memory/proj/drain-at-the-claim.md"),
            Some(by_approve(FACT)),
            "{what}"
        );
        let wanted = match parsed(&record)["place"].as_str() {
            Some("index") => (note, format!("{index}{FACT_INDEX_LINE}\n")),
            Some("topic") => (format!("{note}\n{FACT_NOTE_LINE}\n"), index),
            _ => (note.replace(HELD_NOTE_LINE, FACT_NOTE_LINE), index),
        };
        assert_eq!(
            (
                home.text("memory/proj/topic-ci.md").expect("the note"),
                home.text("memory/proj/MEMORY.md").expect("the index"),
            ),
            wanted,
            "{what}"
        );
    }
}

#[test]
fn a_start_turns_each_old_staged_copy_into_the_same_record_when_its_filing_is_refused() {
    for (what, files, record) in old_forms() {
        let home = Home::new(&[
            opened("T7"),
            proposed(FACT_ID, "fact", FACT),
            approved(FACT_ID),
        ]);
        home.body(FACT);
        held(&home);
        home.write("memory/proj/drain-at-the-claim.md", &newer());
        let before = tree(&home);
        for (suffix, text) in &files {
            home.stage_file(&format!("{FACT_ID}{suffix}"), text);
        }
        let served = home.serve();
        until(what, || home.service_log().contains("is not filed"));
        served.client.memory_list().expect("the list");
        assert_eq!(
            home.staged(),
            [format!("{FACT_ID}.json"), format!("{FACT_ID}.md")],
            "{what}"
        );
        assert_eq!(home.record(FACT_ID), parsed(&record), "{what}");
        assert_eq!(
            home.text(&format!(".scratch/memory-filing/{FACT_ID}.md")),
            Some(by_approve(FACT)),
            "{what}"
        );
        assert_eq!(tree(&home), before, "{what}");
    }
}

#[test]
fn a_stray_mark_is_removed_and_changes_no_record() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
    ]);
    home.body(FACT);
    held(&home);
    home.stage(FACT_ID, CI_RECORD, &by_approve(FACT));
    home.stage_file(&format!("{FACT_ID}=.mark"), &mark(Some(HELD)));
    let served = home.serve();
    until("the mark is removed", || {
        home.service_log().contains("is not filed")
    });
    served.client.memory_list().expect("the list");
    assert_eq!(
        home.staged(),
        [format!("{FACT_ID}.json"), format!("{FACT_ID}.md")]
    );
    assert_eq!(home.record(FACT_ID), parsed(CI_RECORD));
}

#[test]
fn a_stage_for_each_place_leaves_the_text_and_its_record_alone() {
    for (topic, standalone, replace, record) in [
        (None, true, false, INDEX_RECORD.to_owned()),
        (Some("ci"), false, false, CI_RECORD.to_owned()),
        (None, false, true, replace_record(HELD)),
    ] {
        let (home, served) = collected();
        if replace {
            held(&home);
        } else {
            two_topics(&home);
        }
        home.with_directory_closed(|| {
            if replace {
                served.approve_over(FACT_ID, false, None, false)
            } else {
                served.approve_into(FACT_ID, false, topic, standalone)
            }
        })
        .expect_err("the filing fails");
        assert_eq!(
            home.staged(),
            [format!("{FACT_ID}.json"), format!("{FACT_ID}.md")],
            "{record}"
        );
        assert_eq!(home.record(FACT_ID), parsed(&record));
        assert_eq!(
            home.text(&format!(".scratch/memory-filing/{FACT_ID}.md")),
            Some(by_approve(FACT)),
            "{record}"
        );
    }
}

fn staged_forms(judged: &str) -> Vec<(&'static str, Files)> {
    let stamped = by_approve(FACT);
    let file = |suffix: &'static str, text: &str| (suffix, text.to_owned());
    vec![
        (
            "a record of a replacement",
            vec![
                file(".json", &replace_record(judged)),
                file(".md", &stamped),
            ],
        ),
        (
            "a record of MEMORY.md",
            vec![file(".json", INDEX_RECORD), file(".md", &stamped)],
        ),
        (
            "an old replacement",
            vec![file("=.md", &stamped), file("=.mark", &mark(Some(judged)))],
        ),
        ("an old copy for MEMORY.md", vec![file(".md", &stamped)]),
        ("an old copy for a topic", vec![file("@ci.md", &stamped)]),
    ]
}

#[test]
fn dropping_a_half_filed_memory_puts_back_the_line_of_the_memory_in_the_file() {
    let daniels = HELD.replacen("metadata:\n", "metadata:\n  word: H1\n", 1);
    assert_ne!(daniels, HELD);
    for held_there in [HELD, &daniels] {
        for (what, files) in staged_forms(held_there) {
            let home = Home::new(&[
                opened("T7"),
                proposed(FACT_ID, "fact", FACT),
                approved(FACT_ID),
            ]);
            home.body(FACT);
            held_and_listed(&home);
            home.write("memory/proj/drain-at-the-claim.md", held_there);
            let before = tree(&home);
            let served = home.serve_started();
            for (suffix, text) in &files {
                home.stage_file(&format!("{FACT_ID}{suffix}"), text);
            }
            list_the_dropped_memory(&home);
            assert_eq!(served.discard(FACT_ID).expect("dropped"), None, "{what}");
            assert_eq!(tree(&home), before, "{what}");
            assert_eq!(home.staged(), Vec::<String>::new(), "{what}");
            assert_eq!(home.events("proposal-dropped").len(), 1, "{what}");
        }
    }
}

#[test]
fn dropping_a_half_filed_memory_leaves_a_line_changed_since_and_lists_no_line_twice() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
    ]);
    home.body(FACT);
    held(&home);
    let served = home.serve_started();
    home.stage(FACT_ID, &replace_record(HELD), &by_approve(FACT));
    let index = home.text("memory/proj/MEMORY.md").expect("the index");
    let changed = "- [a later hook](drain-at-the-claim.md)";
    home.write(
        "memory/proj/topic-ci.md",
        &format!("{NOTE}\n{changed}\n- [stays](other.md)\n"),
    );
    home.write(
        "memory/proj/topic-tests.md",
        &format!("{NOTE}\n{HELD_NOTE_LINE}\n{FACT_NOTE_LINE}\n"),
    );
    home.write(
        "memory/proj/MEMORY.md",
        &format!("{index}{FACT_INDEX_LINE}\n{HELD_INDEX_LINE}\n"),
    );
    served.discard(FACT_ID).expect("dropped");
    assert_eq!(
        home.text("memory/proj/topic-ci.md"),
        Some(format!("{NOTE}\n{changed}\n- [stays](other.md)\n"))
    );
    assert_eq!(
        home.text("memory/proj/topic-tests.md"),
        Some(format!("{NOTE}\n{HELD_NOTE_LINE}\n"))
    );
    assert_eq!(
        home.text("memory/proj/MEMORY.md"),
        Some(format!("{index}{HELD_INDEX_LINE}\n"))
    );
}

#[test]
fn dropping_a_replace_whose_old_file_is_gone_leaves_no_line_on_its_name() {
    for written in [true, false] {
        let home = Home::new(&[
            opened("T7"),
            proposed(FACT_ID, "fact", FACT),
            approved(FACT_ID),
        ]);
        home.body(FACT);
        held_and_listed(&home);
        let served = home.serve_started();
        home.stage(FACT_ID, &replace_record(HELD), &by_approve(FACT));
        if written {
            list_the_dropped_memory(&home);
        }
        fs::remove_file(home.records().join("memory/proj/drain-at-the-claim.md"))
            .expect("the memory goes");
        assert_eq!(served.discard(FACT_ID).expect("dropped"), None);
        let listings = tree(&home);
        for (path, text) in &listings {
            assert!(!text.contains("drain-at-the-claim"), "{written}: {path}");
        }
        assert!(
            listings.iter().any(|(_, text)| text.contains("(other.md)")),
            "{written}"
        );
        assert_eq!(home.staged(), Vec::<String>::new(), "{written}");
    }
}

#[test]
fn dropping_a_half_filed_memory_over_a_file_that_is_not_its_memory_leaves_its_line() {
    for (what, held_there) in [
        ("no memory", "no memory\n".to_owned()),
        (
            "a memory of another name",
            HELD.replace("name: drain-at-the-claim", "name: another"),
        ),
    ] {
        let home = Home::new(&[
            opened("T7"),
            proposed(FACT_ID, "fact", FACT),
            approved(FACT_ID),
        ]);
        home.body(FACT);
        held_and_listed(&home);
        let served = home.serve_started();
        home.stage(FACT_ID, &replace_record(HELD), &by_approve(FACT));
        list_the_dropped_memory(&home);
        home.write("memory/proj/drain-at-the-claim.md", &held_there);
        let before = tree(&home);
        assert_eq!(served.discard(FACT_ID).expect("dropped"), None, "{what}");
        assert_eq!(tree(&home), before, "{what}");
        assert_eq!(home.staged(), Vec::<String>::new(), "{what}");
        assert_eq!(home.events("proposal-dropped").len(), 1, "{what}");
    }
}

#[test]
fn dropping_a_half_filed_memory_after_an_amend_of_its_name_puts_back_the_staged_memorys_lines() {
    for (what, another_there) in [("a file of the amended name", true), ("none", false)] {
        let home = Home::new(&[
            opened("T7"),
            proposed(FACT_ID, "fact", FACT),
            approved(FACT_ID),
        ]);
        home.body(FACT);
        held_and_listed(&home);
        if another_there {
            home.write(
                "memory/proj/another.md",
                &HELD.replace("name: drain-at-the-claim", "name: another"),
            );
        }
        let served = home.serve_started();
        let before = tree(&home);
        home.stage(FACT_ID, &replace_record(HELD), &by_approve(FACT));
        list_the_dropped_memory(&home);
        served
            .client
            .queue_amend(&QueueAmendRequest {
                proposal: FACT_ID.to_owned(),
                fields: QueueFields::default(),
                body: Some(FACT.replace("name: drain-at-the-claim", "name: another")),
            })
            .expect("amended");
        assert_eq!(served.discard(FACT_ID).expect("dropped"), None, "{what}");
        assert_eq!(tree(&home), before, "{what}");
        assert_eq!(home.staged(), Vec::<String>::new(), "{what}");
    }
}

#[test]
fn dropping_a_memory_of_daniels_word_is_refused_and_keeps_its_staged_copy() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
    ]);
    home.body(FACT);
    let served = home.serve_started();
    let words = FACT.replacen("metadata:\n", "metadata:\n  word: H1\n", 1);
    assert_ne!(words, FACT);
    home.write("memory/proj/drain-at-the-claim.md", &words);
    home.write("memory/proj/MEMORY.md", &format!("{FACT_INDEX_LINE}\n"));
    home.stage(FACT_ID, INDEX_RECORD, &words);
    let before = tree(&home);
    let staged = home.staged();
    let refusal = served
        .discard(FACT_ID)
        .expect_err("a memory of Daniel's word")
        .to_string();
    assert!(
        refusal.contains("memory/proj/drain-at-the-claim.md is a memory of Daniel's word"),
        "{refusal}"
    );
    assert_eq!(tree(&home), before);
    assert_eq!(home.staged(), staged);
    assert!(home.events("proposal-dropped").is_empty());
}

#[test]
fn dropping_a_memory_of_daniels_word_whose_front_matter_does_not_read_is_refused() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
    ]);
    home.body(FACT);
    let served = home.serve_started();
    let unclosed = FACT.replacen("metadata:\n", "metadata:\n  word: H1\n", 1);
    let unclosed = unclosed.replacen("\n---\n", "\n", 1);
    assert_eq!(unclosed.matches("---").count(), 1);
    home.write("memory/proj/drain-at-the-claim.md", &unclosed);
    home.write("memory/proj/MEMORY.md", &format!("{FACT_INDEX_LINE}\n"));
    let before = tree(&home);
    let refusal = served
        .discard(FACT_ID)
        .expect_err("a memory of Daniel's word")
        .to_string();
    assert!(
        refusal.contains("memory/proj/drain-at-the-claim.md is a memory of Daniel's word"),
        "{refusal}"
    );
    assert_eq!(tree(&home), before);
    assert!(home.events("proposal-dropped").is_empty());
}

#[test]
fn dropping_a_memory_whose_file_is_a_link_to_nothing_is_refused_and_changes_nothing() {
    let mut forms = staged_forms(HELD);
    forms.push(("nothing staged", Vec::new()));
    for (what, files) in forms {
        let home = Home::new(&[
            opened("T7"),
            proposed(FACT_ID, "fact", FACT),
            approved(FACT_ID),
        ]);
        home.body(FACT);
        held_and_listed(&home);
        let served = home.serve_started();
        let path = home.records().join("memory/proj/drain-at-the-claim.md");
        fs::remove_file(&path).expect("the memory goes");
        std::os::unix::fs::symlink("nowhere.md", &path).expect("the link");
        for (suffix, text) in &files {
            home.stage_file(&format!("{FACT_ID}{suffix}"), text);
        }
        list_the_dropped_memory(&home);
        let before = tree(&home);
        let staged = home.staged();
        let refusal = served.discard(FACT_ID).expect_err(what).to_string();
        assert!(refusal.contains("drain-at-the-claim.md"), "{refusal}");
        assert_eq!(tree(&home), before, "{what}");
        assert_eq!(home.staged(), staged, "{what}");
        assert!(fs::read_link(&path).is_ok(), "{what}");
        assert!(home.events("proposal-dropped").is_empty(), "{what}");
    }
}

#[test]
fn dropping_a_proposal_never_approved_passes_a_link_to_nothing() {
    let home = Home::new(&[opened("T7"), proposed(FACT_ID, "fact", FACT)]);
    home.body(FACT);
    two_topics(&home);
    std::os::unix::fs::symlink(
        "nowhere.md",
        home.records().join("memory/proj/drain-at-the-claim.md"),
    )
    .expect("the link");
    let served = home.serve();
    served.discard(FACT_ID).expect("dropped");
    assert_eq!(home.events("proposal-dropped").len(), 1);
}

#[test]
fn a_start_removes_a_record_with_no_text() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
    ]);
    home.body(FACT);
    two_topics(&home);
    let before = tree(&home);
    home.stage_file(&format!("{FACT_ID}.json"), INDEX_RECORD);
    let served = home.serve();
    until("the record is removed", || home.staged().is_empty());
    served.client.memory_list().expect("the list");
    assert_eq!(tree(&home), before);
}

#[test]
fn a_record_that_does_not_parse_is_named_stops_no_other_filing_and_is_no_bar_to_a_drop() {
    const LATER_ID: &str = "proj-t7-memory-later";
    let later = FACT.replace("drain-at-the-claim", "later");
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
        proposed(LATER_ID, "fact", &later),
        approved(LATER_ID),
    ]);
    for text in [FACT, &later] {
        home.body(text);
    }
    held_and_listed(&home);
    let before = tree(&home);
    home.stage(FACT_ID, r#"{"place":"index","x":1}"#, &by_approve(FACT));
    home.stage(LATER_ID, INDEX_RECORD, &later);
    let served = home.serve();
    until("the later memory is filed", || {
        home.text("memory/proj/later.md").is_some()
    });
    served.client.memory_list().expect("the list");
    assert_eq!(
        home.staged(),
        [format!("{FACT_ID}.json"), format!("{FACT_ID}.md")]
    );
    let log = home.service_log();
    assert!(log.contains(&format!("{FACT_ID}.json")), "{log}");
    list_the_dropped_memory(&home);
    served.discard(FACT_ID).expect("dropped");
    assert_eq!(home.staged(), Vec::<String>::new());
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md").as_deref(),
        Some(HELD)
    );
    for (path, text) in before {
        let now = home.text(&format!("memory/proj/{path}")).expect("it stays");
        for line in text.lines() {
            assert!(now.contains(line), "{path}: {now}");
        }
        assert!(!now.contains(FACT_INDEX_LINE), "{path}: {now}");
    }
}

#[test]
fn a_start_removes_the_staged_copy_of_a_proposal_not_approved_whose_record_does_not_parse() {
    let home = Home::new(&[opened("T7"), proposed(FACT_ID, "fact", FACT)]);
    home.body(FACT);
    home.stage(FACT_ID, "no record", &by_approve(FACT));
    let marked = format!("{FACT_ID}=.mark");
    fs::create_dir(
        home.records()
            .join(format!(".scratch/memory-filing/{marked}")),
    )
    .expect("a directory no file removal takes");
    let _served = home.serve();
    until("the staged copy is removed", || {
        home.staged() == [marked.clone()]
    });
}

#[test]
fn a_copy_whose_old_files_cannot_be_removed_is_filed_once_by_the_start_that_removes_them() {
    let home = Home::new(&[
        opened("T7"),
        proposed(FACT_ID, "fact", FACT),
        approved(FACT_ID),
    ]);
    home.body(FACT);
    held(&home);
    let before = tree(&home);
    home.stage(FACT_ID, &replace_record(HELD), &by_approve(FACT));
    let marked = home
        .records()
        .join(format!(".scratch/memory-filing/{FACT_ID}=.mark"));
    fs::create_dir(&marked).expect("a directory no file removal takes");
    let served = home.serve();
    until("the start names the mark", || {
        home.service_log().contains(&format!("{FACT_ID}=.mark"))
    });
    served.client.memory_list().expect("the list");
    assert_eq!(tree(&home), before);
    served
        .discard(FACT_ID)
        .expect_err("a drop that cannot turn the copy is refused");
    assert!(home.events("proposal-dropped").is_empty());
    assert_eq!(tree(&home), before);
    drop(served);
    fs::remove_dir(&marked).expect("the directory goes");
    home.stage_file(&format!("{FACT_ID}=.mark"), &mark(Some(HELD)));

    let served = home.serve();
    until("the memory is filed", || home.staged().is_empty());
    served.client.memory_list().expect("the list");
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md"),
        Some(by_approve(FACT))
    );
    let note = home.text("memory/proj/topic-ci.md").expect("the note");
    assert_eq!(note.matches("(drain-at-the-claim.md)").count(), 1, "{note}");
}

impl Served {
    fn discard(&self, id: &str) -> Result<Option<String>, ClientError> {
        self.client
            .memory_drop(&MemoryDropRequest {
                id: id.to_owned(),
                reason: "it is wrong".to_owned(),
            })
            .map(|answer| answer.unfiled)
    }
}

impl Home {
    fn stage_file(&self, name: &str, text: &str) {
        self.write(&format!(".scratch/memory-filing/{name}"), text);
    }

    fn stage(&self, id: &str, record: &str, text: &str) {
        self.stage_file(&format!("{id}.json"), record);
        self.stage_file(&format!("{id}.md"), text);
    }

    fn record(&self, id: &str) -> Value {
        parsed(
            &self
                .text(&format!(".scratch/memory-filing/{id}.json"))
                .expect("the record"),
        )
    }

    fn service_log(&self) -> String {
        fs::read_dir(self.root.join(".local/state/agent-team/teamd"))
            .into_iter()
            .flatten()
            .filter_map(|entry| fs::read_to_string(entry.ok()?.path()).ok())
            .collect()
    }
}

fn small(name: &str, description: &str) -> String {
    format!(
        "---\nname: {name}\ndescription: {description}\nmetadata:\n  type: project\n---\n\nThe fact of {name}.\n"
    )
}

const MAP: &str = "# the map
topic\tci\tCI: runs and results
topic\tguards\tGuard hooks
a\tci
b\tguards
c\tindex
d\tretire\tits fact has ended
gone\tretire\tnever there
";

fn regroup_home() -> (Home, Served) {
    let home = Home::new(&[]);
    for (name, description) in [
        ("a", "the a fact"),
        ("b", "the b fact"),
        ("c", "the c fact"),
        ("d", "the d fact"),
    ] {
        home.write(&format!("memory/proj/{name}.md"), &small(name, description));
    }
    home.write(
        "memory/proj/topic-old.md",
        "---\nname: topic-old\ndescription: \"Old\"\nmetadata:\n  type: reference\n---\n\n- [the a fact](a.md)\n",
    );
    home.write(
        "memory/proj/MEMORY.md",
        "- [Old](topic-old.md)\n- [the c fact: kept hook](c.md)\n- [the b fact](b.md)\n- [cut](b.m\n",
    );
    let served = home.serve();
    (home, served)
}

impl Served {
    fn regroup(
        &self,
        map: &str,
        dry_run: bool,
    ) -> Result<team_api::wire::MemoryRegroupAnswer, ClientError> {
        self.client
            .memory_regroup(&team_api::wire::MemoryRegroupRequest {
                project: "proj".to_owned(),
                map: map.to_owned(),
                dry_run,
            })
    }
}

fn tree(home: &Home) -> Vec<(String, String)> {
    let mut files: Vec<(String, String)> = fs::read_dir(home.records().join("memory/proj"))
        .expect("the directory")
        .filter_map(|entry| {
            let path = entry.ok()?.path();
            Some((
                path.file_name()?.to_str()?.to_owned(),
                fs::read_to_string(&path).ok()?,
            ))
        })
        .collect();
    files.sort();
    files
}

#[test]
fn regroup_writes_the_planned_notes_and_index_removes_what_the_map_drops_and_retires_and_says_so() {
    let (home, served) = regroup_home();
    let answer = served.regroup(MAP, false).expect("regrouped");
    assert_eq!(
        answer.lines,
        [
            "replaced a broken line of MEMORY.md: line 4",
            "topic-ci.md: 1 memories, 109 bytes",
            "topic-guards.md: 1 memories, 104 bytes",
            "MEMORY.md: 3 lines, 102 characters",
            "retired d: its fact has ended",
            "retired gone: already gone",
            "removed topic-old.md",
        ]
    );
    assert_eq!(answer.warnings, Vec::<String>::new());
    assert_eq!(
        home.text("memory/proj/topic-ci.md").as_deref(),
        Some(
            "---\nname: topic-ci\ndescription: \"CI: runs and results\"\nmetadata:\n  type: reference\n---\n\n- [the a fact](a.md)\n"
        )
    );
    assert_eq!(
        home.text("memory/proj/MEMORY.md").as_deref(),
        Some(
            "- [CI: runs and results](topic-ci.md)\n- [Guard hooks](topic-guards.md)\n- [the c fact: kept hook](c.md)\n"
        )
    );
    assert_eq!(home.text("memory/proj/topic-old.md"), None);
    assert_eq!(home.text("memory/proj/d.md"), None);
    assert!(home.text("memory/proj/a.md").is_some());
}

#[test]
fn regroup_dry_run_says_so_first_prints_the_same_lines_and_changes_no_file() {
    let (home, served) = regroup_home();
    let before = tree(&home);
    let dry = served.regroup(MAP, true).expect("planned");
    assert_eq!(
        dry.lines.first().map(String::as_str),
        Some("dry run: nothing written")
    );
    assert_eq!(tree(&home), before);
    let real = served.regroup(MAP, false).expect("regrouped");
    assert_eq!(dry.lines[1..], real.lines[..]);
}

#[test]
fn regroup_refuses_a_map_that_leaves_a_file_out_or_a_note_with_prose_and_writes_nothing() {
    let (home, served) = regroup_home();
    let before = tree(&home);
    let short = MAP.replace("c\tindex\n", "");
    let refused = served.regroup(&short, false).expect_err("refused");
    assert_eq!(refused.class(), Class::Refused);
    assert!(
        refused
            .to_string()
            .contains("memory/proj/c.md has no row in the map"),
        "{refused}"
    );
    home.write(
        "memory/proj/topic-old.md",
        "---\nname: topic-old\ndescription: \"Old\"\nmetadata:\n  type: reference\n---\n\nwords\n",
    );
    let prose = tree(&home);
    let refused = served.regroup(MAP, false).expect_err("refused");
    assert!(refused.to_string().contains("topic-old.md"), "{refused}");
    assert_eq!(tree(&home), prose);
    assert_ne!(prose, before);
}

#[test]
fn regroup_applied_twice_gives_the_same_files_and_after_a_partial_run_ends_the_same() {
    let (home, served) = regroup_home();
    served.regroup(MAP, false).expect("regrouped");
    let first = tree(&home);
    served.regroup(MAP, false).expect("regrouped again");
    assert_eq!(tree(&home), first);

    let (stopped, served) = regroup_home();
    fs::remove_file(stopped.records().join("memory/proj/d.md")).expect("d retired already");
    stopped.write(
        "memory/proj/topic-guards.md",
        "---\nname: topic-guards\ndescription: \"Guard hooks\"\nmetadata:\n  type: reference\n---\n\n- [the b fact](b.md)\n",
    );
    let answer = served.regroup(MAP, false).expect("finished");
    assert!(
        answer.lines.contains(&"retired d: already gone".to_owned()),
        "{:?}",
        answer.lines
    );
    assert_eq!(tree(&stopped), first);
}

#[test]
fn regroup_warns_of_a_topic_note_past_4096_bytes_and_still_writes_it() {
    let home = Home::new(&[]);
    let mut map = String::from("topic\tbig\tBig\n");
    for number in 0..40 {
        let name = format!("m{number}");
        home.write(
            &format!("memory/proj/{name}.md"),
            &small(&name, &format!("{}{number}", "w".repeat(120))),
        );
        map.push_str(&format!("{name}\tbig\n"));
    }
    let served = home.serve();
    let answer = served.regroup(&map, false).expect("regrouped");
    assert_eq!(answer.warnings.len(), 1, "{:?}", answer.warnings);
    assert!(
        answer.warnings[0].starts_with("topic-big.md is ")
            && answer.warnings[0].ends_with("split it with team memory regroup proj"),
        "{:?}",
        answer.warnings
    );
    assert!(home.text("memory/proj/topic-big.md").is_some());
}

fn ago(days: i64) -> jiff::Timestamp {
    jiff::Timestamp::now() - jiff::SignedDuration::from_hours(24 * days)
}

fn day(at: jiff::Timestamp) -> jiff::civil::Date {
    jiff::tz::TimeZone::UTC.to_datetime(at).date()
}

fn at(days: i64, task: &str, event: &str, fields: Value) -> Value {
    let mut line = json!({
        "ts": format!("{:.0}", ago(days)), "task": task, "event": event,
    });
    line.as_object_mut()
        .expect("an object")
        .extend(fields.as_object().expect("the fields").clone());
    line
}

fn task_opened(days: i64, task: &str, project: &str, path: &str) -> Value {
    at(
        days,
        task,
        "opened",
        json!({
            "project": project, "path": path, "type": "feat", "title": "X",
            "branch": format!("feat/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
            "worktree": format!("/w/{task}"),
        }),
    )
}

fn reviewed(days: i64, task: &str, project: &str) -> [Value; 4] {
    [
        task_opened(days, task, project, "memory-review"),
        at(
            days,
            task,
            "launch",
            json!({"role": "planner", "session": "s1", "worktree": format!("/w/{task}"), "toolkits": []}),
        ),
        at(
            days,
            task,
            "done",
            json!({"role": "planner", "session": "s1"}),
        ),
        at(days, task, "closed", json!({})),
    ]
}

fn asked(task: &str) -> Value {
    at(
        0,
        task,
        "asked",
        json!({"id": format!("{task}-q"), "text": "which?"}),
    )
}

impl Home {
    fn memory(&self, directory: &str, name: &str, keys: &str, checked: Option<i64>) {
        let plain = format!(
            "---\nname: {name}\ndescription: a lesson\nmetadata:\n  type: project\n{keys}---\n\nA body.\n"
        );
        let text = checked.map_or(plain.clone(), |days| {
            stamp(&plain, day(ago(days)), &Checker::Approve).expect("stamped")
        });
        self.write(&format!("memory/{directory}/{name}.md"), &text);
    }

    fn own_project_too(&self) {
        common::write_registry(
            &self.records(),
            &[("proj", ""), ("agent-team", ""), ("other", "")],
        );
    }
}

impl Served {
    fn due(&self, projects: &[&str]) -> Result<MemoryDueAnswer, ClientError> {
        self.client.memory_due(&MemoryDueQuery {
            projects: projects.iter().map(|name| (*name).to_owned()).collect(),
            list: false,
            limit: None,
        })
    }

    fn due_list(&self, project: &str, limit: Option<usize>) -> String {
        self.client
            .memory_due(&MemoryDueQuery {
                projects: vec![project.to_owned()],
                list: true,
                limit,
            })
            .expect("the list")
            .list
            .expect("a list")
    }
}

#[test]
fn due_answers_for_every_project_in_the_registrys_order_and_writes_nothing() {
    let mut events = reviewed(20, "T1", "proj").to_vec();
    events.extend([
        task_opened(20, "T2", "proj", "feature"),
        at(
            10,
            "team",
            "proposal-proposed",
            json!({
                "proposal": "a-rule", "kind": "rule", "project": "proj", "summary": "a rule",
                "priority": 3, "size": "S", "body": BodyHash::of(RULE.as_bytes()), "from": ["T2"],
            }),
        ),
    ]);
    let home = Home::new(&events);
    home.own_project_too();
    home.body(RULE);
    home.memory("proj", "a-ended", "  until: T1 closed\n", None);
    home.memory("proj", "b-open", "  until: T2 merged\n", Some(1));
    home.memory("proj", "c-aged", "", Some(30));
    home.memory("proj", "d-asked", "  until: T1 closed\n  asked: T2\n", None);
    home.memory("proj", "e-new", "", None);
    home.write("memory/proj/f-broken.md", "---\nname: f-broken\n");
    for directory in ["agent-team", "assistant", "coordinator", "stray"] {
        home.memory(directory, "one", "", Some(1));
    }
    let ledger = fs::read(ledger_path(&home.records())).expect("the ledger");
    let served = home.serve();
    let answer = served.due(&[]).expect("answered");
    assert_eq!(answer.schema, "team-memory-due/1");
    let limits = serde_json::to_value(&answer.limits).expect("the limits");
    assert_eq!(
        limits,
        json!({
            "days_between_checks": 14, "days_a_rule_waits": 7, "rows_a_review": 120,
            "days_between_reviews": 3,
        })
    );
    let names: Vec<&str> = answer
        .projects
        .iter()
        .map(|project| project.project.as_str())
        .collect();
    assert_eq!(names, ["proj", "agent-team", "other"]);
    let review = MemoryDueReview {
        task: "T1".to_owned(),
        opened: day(ago(20)).to_string(),
    };
    let proj = &answer.projects[0];
    assert_eq!((proj.memories, proj.waiting_rules, proj.asked), (6, 1, 1));
    assert_eq!(
        serde_json::to_value(&proj.due).expect("the counts"),
        json!({"ended": 1, "unreadable": 1, "unchecked": 1, "aged": 1, "rules": 1})
    );
    assert_eq!(proj.late_days, 6);
    assert_eq!(proj.last.as_ref(), Some(&review));
    assert_eq!(proj.standing.as_ref(), Some(&review));
    assert_eq!(proj.open, None);
    assert_eq!(proj.reason.as_deref(), Some("a memory has ended"));
    let own = &answer.projects[1];
    assert_eq!(
        own.directories,
        ["agent-team", "assistant", "coordinator", "stray"]
    );
    assert_eq!((own.memories, own.review_due), (4, false));
    assert_eq!(answer.projects[2].directories, ["other"]);
    assert_eq!(
        serde_json::to_value(&answer.findings).expect("the findings"),
        json!([{
            "task": null, "kind": "memory-due", "session": "proj", "name": null,
            "next": "run the memory-review skill",
            "text": "memory review due for proj: 5 due of 6 memories and 1 waiting rules, oldest check 6 days late, a memory has ended: run the memory-review skill",
        }])
    );
    assert_eq!(answer.list, None);
    let named = served.due(&["other"]).expect("answered");
    assert_eq!(named.projects, answer.projects[2..]);
    assert_eq!(named.findings, []);
    assert_eq!(
        fs::read(ledger_path(&home.records())).expect("the ledger"),
        ledger
    );
}

#[test]
fn due_lists_one_projects_rows_with_the_file_that_holds_each_rule() {
    let mut events = reviewed(20, "T1", "proj").to_vec();
    events.extend([
        task_opened(1, "T2", "proj", "memory-review"),
        asked("T2"),
        proposed("a-rule", "rule", RULE),
    ]);
    let home = Home::new(&events);
    home.body(RULE);
    home.memory("proj", "b-new", "", None);
    home.memory("proj", "a-ended", "  until: T1 closed\n  asked: T1\n", None);
    home.memory("proj", "c-edited", "", Some(1));
    let edited = home.text("memory/proj/c-edited.md").expect("the memory");
    let edited = format!("{edited}More.\n");
    home.write("memory/proj/c-edited.md", &edited);
    let served = home.serve();
    let list = served.due_list("proj", None);
    let lines: Vec<&str> = list.lines().collect();
    assert_eq!(lines[..2], ["# project proj", "# previous review T1"]);
    assert_eq!(lines[2], "# standing text due: CLAUDE.md, AGENTS.md");
    let rows: Vec<Vec<&str>> = lines[3..]
        .iter()
        .map(|line| line.split('\t').collect())
        .collect();
    assert_eq!(
        rows.iter().map(|row| row[0]).collect::<Vec<&str>>(),
        ["memory", "rule", "memory", "memory"]
    );
    assert_eq!(rows[0][4], "ended; asked in T1");
    assert_eq!(home.text(rows[1][3]).as_deref(), Some(RULE));
    assert_eq!((rows[2][2], rows[2][4]), ("b-new", "never-checked"));
    assert_eq!((rows[3][2], rows[3][4]), ("c-edited", "edited"));
    assert_eq!(rows[3][3], team_model::memory::mark(Some(&edited)));
    assert_eq!(served.due_list("proj", Some(1)).lines().count(), 4);
    for projects in [vec![], vec!["proj".to_owned(), "other".to_owned()]] {
        let refused = served
            .client
            .memory_due(&MemoryDueQuery {
                projects,
                list: true,
                limit: None,
            })
            .expect_err("refused");
        assert_eq!(refused.class(), Class::Refused, "{refused}");
    }
}

#[test]
fn due_holds_the_next_review_back_while_one_is_open_and_not_waiting_on_daniel() {
    let task = |task| task_opened(1, task, "proj", "memory-review");
    let mut parked = vec![task("T1"), task("T2"), asked("T1"), asked("T2")];
    let mut launched_only = reviewed(1, "T3", "proj").to_vec();
    launched_only.remove(2);
    parked.extend(launched_only);
    parked.extend([task("T4"), at(0, "T4", "closed", json!({}))]);
    for (events, open, due) in [
        (vec![task("T1")], Some("T1"), false),
        (vec![task("T1"), task("T2"), asked("T2")], Some("T1"), false),
        (parked, Some("T2"), true),
        (reviewed(1, "T1", "proj").to_vec(), None, true),
    ] {
        let home = Home::new(&events);
        home.memory("proj", "ended", "  until: 2026-01-01\n", None);
        let answer = home.serve().due(&["proj"]).expect("answered");
        let proj = &answer.projects[0];
        assert_eq!((proj.open.as_deref(), proj.review_due), (open, due));
        assert_eq!(answer.findings.len(), usize::from(due));
    }
}

#[test]
fn due_refuses_an_unknown_project_and_a_memory_it_cannot_read_is_an_error_with_no_answer() {
    let home = Home::new(&[]);
    let served = home.serve();
    let unknown = served.due(&["proj", "nope"]).expect_err("refused");
    assert_eq!(unknown.class(), Class::Refused, "{unknown}");
    assert!(
        unknown.to_string().contains("unknown project 'nope'"),
        "{unknown}"
    );
    std::os::unix::fs::symlink("nowhere", home.records().join("memory")).expect("the link");
    let unread = served.due(&[]).expect_err("could not be read");
    assert_eq!(unread.class(), Class::Unavailable, "{unread}");
    assert!(unread.to_string().contains("could not read"), "{unread}");
    std::fs::remove_file(home.records().join("memory")).expect("the link goes");
    home.write("memory", "a file\n");
    for projects in [vec![], vec!["proj"], vec!["other"]] {
        let file = served.due(&projects).expect_err("memory/ is a file");
        assert_eq!(file.class(), Class::Unavailable, "{file}");
        assert!(file.to_string().contains("could not read"), "{file}");
    }
}

#[test]
fn due_lists_120_rows_when_no_limit_is_named_and_counts_every_due_memory() {
    let home = Home::new(&[]);
    for number in 0..123 {
        home.memory("proj", &format!("m-{number:03}"), "", None);
    }
    let served = home.serve();
    assert_eq!(served.due_list("proj", None).lines().count(), 3 + 120);
    assert_eq!(served.due_list("proj", Some(122)).lines().count(), 3 + 122);
    let answer = served.due(&["proj"]).expect("answered");
    assert_eq!(answer.projects[0].due.unchecked, 123);
}

const REVISED: &str = "---
name: b
description: the b fact, put right
metadata:
  type: project
---

What b says now.
";

fn answered(task: &str) -> [Value; 2] {
    answered_with(task, "yes")
}

fn answered_with(task: &str, answer: &str) -> [Value; 2] {
    [
        at(
            0,
            task,
            "asked",
            json!({"id": "memory", "text": "may it go?"}),
        ),
        at(
            0,
            task,
            "answered",
            json!({"id": "memory", "answer": answer,
                "message": {"door": "discord", "id": "1001"}}),
        ),
    ]
}

fn revise_home(events: &[Value]) -> (Home, Served) {
    let mut ledger = vec![task_opened(1, "T7", "proj", "memory-review")];
    ledger.extend(events.iter().cloned());
    let home = Home::new(&ledger);
    for name in ["a", "b", "c", "d"] {
        home.write(
            &format!("memory/proj/{name}.md"),
            &small(name, &format!("the {name} fact")),
        );
    }
    home.write(
        "memory/proj/topic-ci.md",
        "---\nname: topic-ci\ndescription: \"CI\"\nmetadata:\n  type: reference\n---\n\n- [the a fact](a.md)\n- [the b fact](b.md)\n- [the d fact](d.md)\n",
    );
    home.write(
        "memory/proj/MEMORY.md",
        "- [CI](topic-ci.md)\n- [the c fact](c.md)\n",
    );
    let served = home.serve();
    (home, served)
}

impl Home {
    fn mark(&self, name: &str) -> String {
        mark(self.text(&format!("memory/proj/{name}.md")).as_deref())
    }

    fn row(&self, verb: &str, name: &str, why: &str) -> String {
        let mark = self.mark(name);
        match verb {
            "keep" => format!("keep\tproj\t{name}\t{mark}\n"),
            _ => format!("{verb}\tproj\t{name}\t{mark}\t{why}\n"),
        }
    }

    fn four_rows(&self) -> String {
        [
            self.row("retire", "d", "its fact has ended"),
            self.row("ask", "c", "is it still so?"),
            self.row("keep", "a", ""),
            self.row("replace", "b", "it was wrong"),
        ]
        .concat()
    }
}

impl Served {
    fn revise_as(
        &self,
        task: &str,
        changes: &str,
        replacements: &[(&str, &str)],
        dry_run: bool,
    ) -> Result<MemoryReviseAnswer, ClientError> {
        self.client.memory_revise(&MemoryReviseRequest {
            task: task.to_owned(),
            changes: changes.to_owned(),
            replacements: replacements
                .iter()
                .map(|(name, text)| (format!("proj/{name}"), (*text).to_owned()))
                .collect(),
            dry_run,
        })
    }

    fn revise(
        &self,
        changes: &str,
        replacements: &[(&str, &str)],
    ) -> Result<MemoryReviseAnswer, ClientError> {
        self.revise_as("T7", changes, replacements, false)
    }
}

impl Home {
    fn checks_clean(&self) -> bool {
        let platform = FakePlatform::new(&self.root).expect("the platform");
        let directory = team_core::memory::read_directory(&platform, &self.records(), "proj");
        team_model::memory::check(&directory.expect("the directory")).clean()
    }
}

fn said(answer: Result<MemoryReviseAnswer, ClientError>) -> String {
    answer.expect_err("refused").to_string()
}

const FOUR_LINES: [&str; 4] = [
    "replaced proj/b",
    "asked proj/c",
    "retired proj/d: its fact has ended",
    "proj: 1 kept, 1 replaced, 1 retired, 1 asked",
];

#[test]
fn revise_stamps_a_kept_memory_marks_an_asked_one_replaces_one_in_place_and_retires_one() {
    let (home, served) = revise_home(&[]);
    let before = tree(&home);
    assert!(home.checks_clean());
    let (kept, held) = (small("a", "the a fact"), small("c", "the c fact"));
    let answer = served
        .revise(&home.four_rows(), &[("b", REVISED)])
        .expect("revised");
    assert_eq!(answer.lines, FOUR_LINES);
    assert_eq!(answer.warnings, Vec::<String>::new());
    assert_eq!(home.text("memory/proj/a.md"), Some(by_t7(&kept)));
    assert_eq!(home.text("memory/proj/b.md"), Some(by_t7(REVISED)));
    assert_eq!(
        home.text("memory/proj/c.md"),
        Some(held.replacen("metadata:\n", "metadata:\n  asked: T7\n", 1))
    );
    assert_eq!(home.text("memory/proj/d.md"), None);
    assert_eq!(
        home.text("memory/proj/topic-ci.md").as_deref(),
        Some(
            "---\nname: topic-ci\ndescription: \"CI\"\nmetadata:\n  type: reference\n---\n\n- [the a fact](a.md)\n- [the b fact, put right](b.md)\n"
        )
    );
    assert_eq!(
        home.text("memory/proj/MEMORY.md").as_deref(),
        Some("- [CI](topic-ci.md)\n- [the c fact](c.md)\n")
    );
    assert_ne!(tree(&home), before);
    assert!(home.checks_clean());
    let ledger = fs::read_to_string(ledger_path(&home.records())).expect("the ledger");
    assert_eq!(ledger.lines().count(), 1, "{ledger}");
}

const LABELLED: &str = "---
name: a
description: the a fact
metadata:
  word: \"keep to it\"
  type: project
---

What a says.
";

fn labelled(plain: &str) -> String {
    plain.replacen("metadata:\n", "metadata:\n  word: \"keep to it\"\n", 1)
}

#[test]
fn revise_applied_twice_or_finished_after_a_stop_leaves_what_one_whole_run_leaves() {
    let (home, served) = revise_home(&[]);
    let changes = home.four_rows();
    let texts = [("b", REVISED)];
    served.revise(&changes, &texts).expect("revised");
    let whole = tree(&home);
    let again = served.revise(&changes, &texts).expect("revised again");
    assert_eq!(
        again.lines,
        [
            "replaced proj/b: already replaced",
            "asked proj/c",
            "retired proj/d: already gone",
            FOUR_LINES[3],
        ]
    );
    assert_eq!(tree(&home), whole);

    let note = "memory/proj/topic-ci.md";
    let old_b = small("b", "the b fact");
    let old_d = small("d", "the d fact");
    let done_note = home.text(note).expect("the note");
    let note_with_d = format!("{done_note}- [the d fact](d.md)\n");
    let old_line = |text: &str| text.replace("the b fact, put right", "the b fact");
    let replaced = "replaced proj/b: already replaced";
    let gone = "retired proj/d: already gone";
    for (stop, b, d, listing, line) in [
        (
            "after the replaces",
            by_t7(REVISED),
            Some(&old_d),
            note_with_d.clone(),
            replaced,
        ),
        (
            "between a replace's line and its file",
            old_b.clone(),
            Some(&old_d),
            note_with_d.clone(),
            "replaced proj/b",
        ),
        (
            "between a retire's line and its file",
            by_t7(REVISED),
            Some(&old_d),
            done_note.clone(),
            replaced,
        ),
        (
            "after the last file",
            by_t7(REVISED),
            None,
            done_note.clone(),
            gone,
        ),
        (
            "with the new text under the old line",
            REVISED.to_owned(),
            Some(&old_d),
            old_line(&note_with_d),
            replaced,
        ),
    ] {
        let (stopped, served) = revise_home(&[]);
        stopped.write("memory/proj/b.md", &b);
        stopped.write(note, &listing);
        if d.is_none() {
            fs::remove_file(stopped.records().join("memory/proj/d.md")).expect("d gone");
        }
        let answer = served.revise(&changes, &texts).expect(stop);
        assert!(
            answer.lines.iter().any(|said| said == line),
            "{stop}: {answer:?}"
        );
        assert_eq!(tree(&stopped), whole, "{stop}");
    }
}

#[test]
fn revise_takes_a_label_it_already_wrote_as_already_replaced_without_an_answer() {
    let (home, served) = revise_home(&[]);
    let text = labelled(&small("a", "the a fact"));
    let changes = home.row("replace", "a", "Daniel's words");
    let first = served.revise(&changes, &[("a", &text)]).expect("a label");
    assert_eq!(first.lines[0], "replaced proj/a");
    let labelled = tree(&home);
    let again = served.revise(&changes, &[("a", &text)]).expect("again");
    assert_eq!(again.lines[0], "replaced proj/a: already replaced");
    assert_eq!(tree(&home), labelled);
}

#[test]
fn revise_dry_run_prints_the_same_lines_and_changes_no_file() {
    let (home, served) = revise_home(&[]);
    let before = tree(&home);
    let answer = served
        .revise_as("T7", &home.four_rows(), &[("b", REVISED)], true)
        .expect("a dry run");
    let mut lines = vec!["dry run: nothing written"];
    lines.extend(FOUR_LINES);
    assert_eq!(answer.lines, lines);
    assert_eq!(tree(&home), before);
}

#[test]
fn revise_changes_daniels_memory_only_once_the_task_holds_their_answer() {
    let run = |events: &[Value], dry_run: bool| {
        let (home, served) = revise_home(events);
        home.write("memory/proj/a.md", LABELLED);
        let reworded = LABELLED.replace("What a says.", "What a says now.");
        let changes = home.row("replace", "a", "reworded");
        let before = tree(&home);
        let answer = served.revise_as("T7", &changes, &[("a", &reworded)], dry_run);
        (answer, tree(&home) != before, home)
    };
    let (dry, changed, _home) = run(&[], true);
    let lines = dry.expect("a dry run").lines;
    assert!(
        lines.contains(&"waits for Daniel's answer: proj/a".to_owned()),
        "{lines:?}"
    );
    assert!(!changed);
    let (refused, changed, _home) = run(&[], false);
    let refused = said(refused);
    assert!(
        refused.contains("line 1: proj/a is Daniel's (word or asked): T7 holds no answer"),
        "{refused}"
    );
    assert!(!changed);
    let mut elsewhere = vec![task_opened(1, "T8", "proj", "memory-review")];
    elsewhere.extend(answered("T8"));
    let (refused, changed, _home) = run(&elsewhere, false);
    let refused = said(refused);
    assert!(refused.contains("T7 holds no answer"), "{refused}");
    assert!(!changed);
    let (applied, changed, home) = run(&answered("T7"), false);
    assert_eq!(applied.expect("answered").lines[0], "replaced proj/a");
    assert!(changed);
    let text = home.text("memory/proj/a.md").expect("a");
    assert!(text.contains("What a says now."), "{text}");
}

#[test]
fn revise_keeps_daniels_memory_whose_until_waits_on_the_merge_of_a_task_that_merges_nothing() {
    let (home, served) = revise_home(&[
        task_opened(2, "T5", "proj", "research"),
        at(1, "T5", "closed", json!({})),
    ]);
    let ended = LABELLED.replace("---\n\nWhat", "  until: T5 merged\n---\n\nWhat");
    assert_ne!(ended, LABELLED);
    home.write("memory/proj/a.md", &ended);
    let retire = home.row("retire", "a", "its task is over");
    let refused = said(served.revise(&retire, &[]));
    assert!(
        refused.contains("line 1: proj/a is Daniel's (word or asked): T7 holds no answer"),
        "{refused}"
    );
    assert_eq!(home.text("memory/proj/a.md"), Some(ended));
}

#[test]
fn revise_refuses_a_file_whole_with_a_line_for_each_wrong_row() {
    let (home, served) = revise_home(&[]);
    let before = tree(&home);
    let changes = format!(
        "{}keep\tother\ta\t{}\nretire\tproj\td\tffffffff\tended\nerase\tproj\tc\t-\n",
        home.row("replace", "b", "it was wrong"),
        home.mark("a")
    );
    let refused = served
        .revise(&changes, &[("b", REVISED)])
        .expect_err("refused");
    assert_eq!(refused.class(), Class::Refused);
    let refused = refused.to_string();
    let lines: Vec<&str> = refused.lines().collect();
    assert_eq!(lines.len(), 3, "{refused}");
    assert!(
        lines[0].contains("line 2: \"other\" is not one of proj's memory directories"),
        "{refused}"
    );
    assert!(
        lines[1].contains("line 3: proj/d changed since it was read"),
        "{refused}"
    );
    assert!(
        lines[2].contains("line 4: \"erase\" is no verb of a changes file"),
        "{refused}"
    );
    assert_eq!(tree(&home), before);
}

#[test]
fn revise_scans_each_replacement_and_names_the_row_the_scan_refuses() {
    let (home, served) = revise_home(&[]);
    let before = tree(&home);
    let secret = small("d", "REFUSE");
    let changes = [
        home.row("replace", "b", "it was wrong"),
        home.row("replace", "d", "reworded"),
    ]
    .concat();
    let refused = said(served.revise(&changes, &[("b", REVISED), ("d", &secret)]));
    assert!(
        refused.contains("line 2: the content scan refuses proj/d: "),
        "{refused}"
    );
    assert!(refused.contains("refused at secrets:x."), "{refused}");
    assert!(!refused.contains("proj/b"), "{refused}");
    assert_eq!(tree(&home), before);
    let scanned = home.scanned();
    assert!(scanned.contains("team-memory"), "{scanned:?}");
}

#[test]
fn revise_takes_only_an_open_task_of_the_path_memory_review() {
    let (home, served) = revise_home(&[
        task_opened(1, "T8", "proj", "build"),
        task_opened(1, "T9", "proj", "memory-review"),
        at(0, "T9", "closed", json!({})),
    ]);
    let before = tree(&home);
    for task in ["T8", "T9", "T10"] {
        let refused = said(served.revise_as(task, &home.row("keep", "a", ""), &[], false));
        assert!(
            refused.contains(&format!("{task} is no open task of the path memory-review")),
            "{refused}"
        );
    }
    assert_eq!(tree(&home), before);
}

#[test]
fn revise_is_refused_where_the_lease_is_held_elsewhere_as_regroup_is() {
    let (home, served) = revise_home(&[]);
    drop(served);
    let at = format!("{:.0}", team_clock::Timestamp::now());
    let lease = json!({"commit": "c0ffee", "holder": "m2", "epoch": 1, "state": "held",
        "taken_at": at, "renewed_at": at, "ttl_minutes": 60, "stolen_from": null});
    let state = home.root.join(".local/state/agent-team");
    let probe = json!({"checked_at": at, "reachable": true, "tip": "c0ffee", "lease": lease});
    fs::write(state.join("lease.json"), lease.to_string()).expect("the lease");
    fs::write(state.join("probe.json"), probe.to_string()).expect("the probe");
    let served = home.serve();
    let before = tree(&home);
    let revise = served
        .revise(&home.row("keep", "a", ""), &[])
        .expect_err("held elsewhere");
    let regroup = served
        .regroup("a\tindex\n", false)
        .expect_err("held elsewhere");
    assert_eq!(revise.class(), regroup.class());
    assert_eq!(revise.to_string(), regroup.to_string());
    assert!(revise.to_string().contains("m2"), "{revise}");
    assert_eq!(tree(&home), before);
}

#[test]
fn revise_replaces_a_file_that_cannot_be_read_and_says_so_once() {
    let (home, served) = revise_home(&[]);
    let file = home.records().join("memory/proj/b.md");
    fs::set_permissions(&file, fs::Permissions::from_mode(0o000)).expect("closed");
    let keep = said(served.revise("keep\tproj\tb\t-\n", &[]));
    assert!(keep.contains("line 1: "), "{keep}");
    let changes = "replace\tproj\tb\t-\tit was no text\n";
    let first = served.revise(changes, &[("b", REVISED)]).expect("replaced");
    let unguarded = "unguarded: proj/b was no readable memory".to_owned();
    assert!(first.lines.contains(&unguarded), "{first:?}");
    assert_eq!(home.text("memory/proj/b.md"), Some(by_t7(REVISED)));
    let again = served.revise(changes, &[("b", REVISED)]).expect("again");
    assert!(!again.lines.contains(&unguarded), "{again:?}");

    fs::set_permissions(&file, fs::Permissions::from_mode(0o000)).expect("closed again");
    let retire = "retire\tproj\tb\t-\tit was no text\n";
    let gone = served.revise(retire, &[]).expect("retired");
    assert!(gone.lines.contains(&unguarded), "{gone:?}");
    assert_eq!(home.text("memory/proj/b.md"), None);
    let index = home.text("memory/proj/MEMORY.md").expect("the index");
    assert!(!index.contains("](b.md)"), "{index}");
}

#[test]
fn revise_keeps_an_asked_line_until_another_task_asks() {
    let (home, served) = revise_home(&[task_opened(0, "T8", "proj", "memory-review")]);
    let asked = |name: &str, task: &str| {
        let text = home.text(&format!("memory/proj/{name}.md")).expect("it");
        assert_eq!(text.matches("  asked: ").count(), 1, "{text}");
        assert!(text.contains(&format!("\n  asked: {task}\n")), "{text}");
    };
    served
        .revise(&home.row("ask", "a", "is it so?"), &[])
        .expect("asked");
    asked("a", "T7");
    served
        .revise(&home.row("keep", "a", ""), &[])
        .expect("kept");
    asked("a", "T7");
    served
        .revise_as("T8", &home.row("ask", "a", "is it so?"), &[], false)
        .expect("asked again");
    asked("a", "T8");
    let word = labelled(&small("a", "the a fact"));
    served
        .revise(&home.row("replace", "a", "a label"), &[("a", &word)])
        .expect("a label");
    asked("a", "T8");
    let text = home.text("memory/proj/a.md").expect("a");
    assert!(
        text.contains(" T7\n") && text.contains("  word: "),
        "{text}"
    );
}

const RULE_ROWS: &str =
    "file\tr-1\tindex\nticket\tr-2\tmake the lint say it\ndrop\tr-3\tthe code does it\n";

fn rule_home(events: &[Value]) -> (Home, Served) {
    let ledger: Vec<Value> = [("r-1", "one"), ("r-2", "two"), ("r-3", "three")]
        .iter()
        .map(|(id, name)| proposed(id, "rule", &rule_text(name)))
        .chain(events.iter().cloned())
        .collect();
    let (home, served) = revise_home(&ledger);
    for name in ["one", "two", "three"] {
        home.body(&rule_text(name));
    }
    (home, served)
}

fn rule_text(name: &str) -> String {
    small(name, &format!("the {name} rule"))
}

impl Home {
    fn decisions(&self) -> usize {
        ["proposal-approved", "proposal-amended", "proposal-dropped"]
            .iter()
            .map(|kind| self.events(kind).len())
            .sum()
    }
}

#[test]
fn revise_files_a_rule_makes_one_work_and_drops_one_each_logged_as_its_own_command_logs_it() {
    let (home, served) = rule_home(&[proposed("r-4", "rule", &rule_text("four"))]);
    home.body(&rule_text("four"));
    let rows = format!(
        "{}{RULE_ROWS}file\tr-4\tci\n{}",
        home.row("retire", "d", "its fact has ended"),
        home.row("keep", "a", ""),
    );
    let lines = [
        "filed r-1 as memory/proj/one.md",
        "ticketed r-2",
        "dropped r-3",
        "filed r-4 as memory/proj/four.md",
        "retired proj/d: its fact has ended",
        "proj: 1 kept, 0 replaced, 1 retired, 0 asked",
        "rules: 2 filed, 1 ticketed, 1 dropped",
    ];
    let before = tree(&home);
    let dry = served.revise_as("T7", &rows, &[], true).expect("a dry run");
    assert_eq!(dry.lines[0], "dry run: nothing written");
    assert_eq!(dry.lines[1..], lines);
    assert_eq!(tree(&home), before);
    assert_eq!(home.decisions(), 0);
    assert!(home.staged().is_empty());

    let answer = served.revise(&rows, &[]).expect("revised");
    assert_eq!(answer.lines, lines);
    assert_eq!(
        home.text("memory/proj/one.md"),
        Some(by_t7(&rule_text("one")))
    );
    assert_eq!(
        home.text("memory/proj/four.md"),
        Some(by_t7(&rule_text("four")))
    );
    let index = home.text("memory/proj/MEMORY.md").expect("the index");
    let topic = home.text("memory/proj/topic-ci.md").expect("the topic");
    assert!(
        index.contains("(one.md)") && !index.contains("(four.md)"),
        "{index}"
    );
    assert!(
        topic.contains("(four.md)") && !topic.contains("(one.md)"),
        "{topic}"
    );
    assert!(!topic.contains("(d.md)"), "{topic}");
    assert!(home.checks_clean());
    assert!(home.staged().is_empty());

    let approvals = home.events("proposal-approved");
    assert_eq!(approvals.len(), 2);
    assert_eq!(approvals[0]["proposal"], "r-1");
    assert_eq!(approvals[0]["by"], "coordinator");
    assert_eq!(approvals[0]["note"], "memory review");
    let amended = home.events("proposal-amended");
    assert_eq!(amended.len(), 1);
    assert_eq!(amended[0]["proposal"], "r-2");
    assert_eq!(amended[0]["kind"], "work");
    assert_eq!(amended[0]["summary"], "make the lint say it");
    let dropped = home.events("proposal-dropped");
    assert_eq!(dropped.len(), 1);
    assert_eq!(dropped[0]["proposal"], "r-3");
    assert_eq!(dropped[0]["reason"], "the code does it");
    assert_eq!(home.text("memory/proj/two.md"), None);
    assert_eq!(home.text("memory/proj/three.md"), None);

    let filed = tree(&home);
    let again = served.revise(RULE_ROWS, &[]).expect("a rerun");
    assert_eq!(
        again.lines,
        [
            "filed r-1 as memory/proj/one.md: already done",
            "ticketed r-2: already done",
            "dropped r-3: already done",
            "rules: 1 filed, 1 ticketed, 1 dropped",
        ]
    );
    assert_eq!(tree(&home), filed);
    assert_eq!(home.decisions(), 4);
}

#[test]
fn revise_finishes_rule_rows_a_stop_left_half_applied() {
    let (home, served) = rule_home(&[]);
    served
        .revise("file\tr-1\tindex\n", &[])
        .expect("the first row alone");
    let answer = served.revise(RULE_ROWS, &[]).expect("the whole file");
    assert_eq!(
        answer.lines,
        [
            "filed r-1 as memory/proj/one.md: already done",
            "ticketed r-2",
            "dropped r-3",
            "rules: 1 filed, 1 ticketed, 1 dropped",
        ]
    );
    assert_eq!(home.decisions(), 3);
}

#[test]
fn revise_refuses_each_rule_row_that_cannot_be_applied_and_writes_nothing() {
    let other = |id: &str| {
        let mut event = proposed(id, "rule", &rule_text("five"));
        event["project"] = json!("other");
        event
    };
    let (home, served) = rule_home(&[
        proposed("f-1", "fact", &rule_text("fact")),
        other("r-5"),
        proposed("r-6", "rule", &rule_text("a")),
        proposed("r-7", "rule", &rule_text("d")),
        proposed("r-8", "rule", &rule_text("one")),
        proposed("r-9", "rule", &rule_text("nobody")),
    ]);
    for name in ["fact", "five", "a", "d"] {
        home.body(&rule_text(name));
    }
    let before = tree(&home);
    let rows = [
        &home.row("keep", "b", ""),
        "file\tf-1\tindex\n",
        "file\tr-5\tindex\n",
        "drop\tr-404\tgone\n",
        "file\tr-6\tci\n",
        &home.row("retire", "d", "its fact has ended"),
        "file\tr-7\tci\n",
        "file\tr-1\tindex\n",
        "file\tr-8\tci\n",
        "file\tr-9\tindex\n",
        "ticket\tr-2\tfine\n",
    ]
    .concat();
    let why = said(served.revise(&rows, &[]));
    for line in [
        "line 2: f-1 is a fact proposal, not a rule",
        "line 3: r-5 is a rule of other, not of proj",
        "line 4: r-404 was never proposed",
        "line 5: memory/proj/a.md is there already: replace that memory with the right text and drop the rule",
        "line 7: memory/proj/d.md is there already: replace that memory with the right text and drop the rule",
        "line 8: r-1 and the rule at line 9 are both named one",
        "line 9: r-8 and the rule at line 8 are both named one",
        "line 10: r-9's body",
    ] {
        assert!(why.contains(line), "{line} in {why}");
    }
    assert!(!why.contains("line 11"), "{why}");
    assert_eq!(tree(&home), before);
    assert_eq!(home.decisions(), 0);
    assert!(home.staged().is_empty());
}

#[test]
fn revise_refuses_a_rule_row_for_a_topic_the_directory_does_not_have_as_approve_does() {
    let (home, served) = rule_home(&[]);
    let before = tree(&home);
    let approve = served
        .approve_into("r-1", true, Some("nope"), false)
        .expect_err("no such topic")
        .to_string();
    let rows = format!("{}file\tr-1\tnope\n", home.row("keep", "a", ""));
    let why = said(served.revise(&rows, &[]));
    assert!(
        why.contains("memory/proj/topic-nope.md is no topic note; its topics are ci"),
        "{why}"
    );
    assert!(
        why.contains(&format!("line 2: {approve}")),
        "{approve} in {why}"
    );
    assert_eq!(tree(&home), before);
    assert_eq!(home.decisions(), 0);
}

#[test]
fn revise_refuses_the_whole_file_for_a_rule_the_content_scan_refuses() {
    let secret = small("four", "REFUSE this rule");
    let (home, served) = rule_home(&[proposed("r-4", "rule", &secret)]);
    home.body(&secret);
    let before = tree(&home);
    let rows = format!("{}{RULE_ROWS}file\tr-4\tindex\n", home.row("keep", "a", ""));
    let why = said(served.revise(&rows, &[]));
    assert!(
        why.contains("line 5: the content scan refuses r-4: "),
        "{why}"
    );
    assert!(!why.contains("line 2"), "{why}");
    assert_eq!(tree(&home), before);
    assert_eq!(home.decisions(), 0);
}

#[test]
fn revise_counts_every_index_row_against_the_headroom_of_memory_md() {
    let (home, served) = rule_home(&[]);
    let held = home.text("memory/proj/MEMORY.md").expect("the index");
    let room = team_model::memory::HEADROOM_LINES - held.lines().count() - 1;
    home.write(
        "memory/proj/MEMORY.md",
        &format!("{held}{}", "<!-- a line -->\n".repeat(room)),
    );
    let before = tree(&home);
    let rows = "file\tr-1\tindex\nfile\tr-2\tindex\nfile\tr-3\tindex\n";
    let why = said(served.revise(rows, &[]));
    assert!(!why.contains("line 1:"), "{why}");
    assert!(
        why.contains("line 3: memory/proj/MEMORY.md would hold"),
        "{why}"
    );
    assert_eq!(tree(&home), before);
    assert_eq!(home.decisions(), 0);
}

#[test]
fn dropping_a_memory_another_replaced_leaves_the_other_ones_file() {
    let (home, served) = rule_home(&[proposed("r-4", "rule", &small("one", "the newer rule"))]);
    home.body(&small("one", "the newer rule"));
    served.revise("file\tr-1\tindex\n", &[]).expect("filed");
    served
        .approve_over("r-4", true, None, false)
        .expect("replaced");
    let before = tree(&home);
    let drop = |id: &str| {
        served
            .client
            .memory_drop(&MemoryDropRequest {
                id: id.to_owned(),
                reason: "it was replaced".to_owned(),
            })
            .expect("dropped")
    };
    assert_eq!(drop("r-1").unfiled, None);
    assert_eq!(tree(&home), before);
    assert_eq!(drop("r-4").unfiled.as_deref(), Some("memory/proj/one.md"));
    assert_eq!(home.text("memory/proj/one.md"), None);
}

#[test]
fn dropping_a_memory_another_replaced_is_done_when_the_other_one_records_daniels_word() {
    let (home, served) = rule_home(&[proposed("r-4", "rule", &small("one", "the newer rule"))]);
    home.body(&small("one", "the newer rule"));
    served.revise("file\tr-1\tindex\n", &[]).expect("filed");
    served
        .approve_over("r-4", true, None, false)
        .expect("replaced");
    let held = home.text("memory/proj/one.md").expect("the memory");
    let daniels = held.replacen("metadata:\n", "metadata:\n  word: H1\n", 1);
    assert_ne!(daniels, held);
    home.write("memory/proj/one.md", &daniels);
    let before = tree(&home);
    assert_eq!(served.discard("r-1").expect("dropped"), None);
    assert_eq!(tree(&home), before);
}

#[test]
fn dropping_the_proposal_whose_file_a_review_rewrote_removes_that_file() {
    let (home, served) = rule_home(&[proposed("r-4", "rule", &small("one", "the newer rule"))]);
    home.body(&small("one", "the newer rule"));
    served.revise("file\tr-1\tindex\n", &[]).expect("filed");
    served
        .approve_over("r-4", true, None, false)
        .expect("replaced");
    let rewritten = small("one", "the rule as it stands");
    served
        .revise(
            &home.row("replace", "one", "it was wrong"),
            &[("one", &rewritten)],
        )
        .expect("rewritten");
    let dropped = served
        .client
        .memory_drop(&MemoryDropRequest {
            id: "r-4".to_owned(),
            reason: "it is over".to_owned(),
        })
        .expect("dropped");
    assert_eq!(dropped.unfiled.as_deref(), Some("memory/proj/one.md"));
    assert_eq!(home.text("memory/proj/one.md"), None);
}

#[test]
fn revise_removes_no_file_for_a_memory_it_says_is_gone() {
    let (home, served) = revise_home(&[]);
    let outside = home.records().join("outside.md");
    let kept = small("b", "the b fact").replacen("---\n", "---\nword: H1\n", 1);
    std::fs::write(&outside, &kept).expect("the file outside");
    let link = home.records().join("memory/proj/b.md");
    std::fs::remove_file(&link).expect("the plain file goes");
    std::os::unix::fs::symlink(&outside, &link).expect("the link");
    let listed = home.text("memory/proj/topic-ci.md");
    let stopped = said(served.revise("retire\tproj\tb\t-\tit has ended\n", &[]));
    assert!(link.is_symlink(), "{stopped}");
    assert_eq!(std::fs::read_to_string(&outside).expect("read"), kept);
    assert_eq!(home.text("memory/proj/topic-ci.md"), listed);
    assert!(stopped.contains("memory/proj/b.md"), "{stopped}");
}

#[test]
fn revise_run_again_files_a_rule_it_approved_and_could_not_file() {
    let (home, served) = rule_home(&[]);
    home.with_directory_closed(|| served.revise("file\tr-1\tindex\n", &[]))
        .expect_err("the filing fails");
    assert_eq!(home.staged(), record_and_text("r-1"));
    assert_eq!(home.text("memory/proj/one.md"), None);

    let before = tree(&home);
    let dry = served
        .revise_as("T7", "file\tr-1\tindex\n", &[], true)
        .expect("a dry run");
    assert_eq!(
        dry.lines,
        [
            "dry run: nothing written",
            "filed r-1 as memory/proj/one.md",
            "rules: 1 filed, 0 ticketed, 0 dropped",
        ]
    );
    assert_eq!(tree(&home), before);
    assert_eq!(home.staged(), record_and_text("r-1"));

    let again = served.revise("file\tr-1\tindex\n", &[]).expect("run again");
    assert_eq!(again.lines, dry.lines[1..]);
    assert_eq!(
        home.text("memory/proj/one.md"),
        Some(by_t7(&rule_text("one")))
    );
    let index = home.text("memory/proj/MEMORY.md").expect("the index");
    assert_eq!(index.matches("(one.md)").count(), 1, "{index}");
    assert!(home.staged().is_empty());
    assert_eq!(home.decisions(), 1);

    std::fs::remove_file(home.records().join("memory/proj/one.md")).expect("removed by hand");
    let done = served
        .revise("file\tr-1\tindex\n", &[])
        .expect("a third run");
    assert_eq!(
        done.lines[0],
        "filed r-1 as memory/proj/one.md: already done"
    );
    assert_eq!(home.text("memory/proj/one.md"), None);
}

#[test]
fn revise_turns_no_old_staged_copy_and_files_no_rule_from_one() {
    let (home, served) = rule_home(&[]);
    home.with_directory_closed(|| served.revise("file\tr-1\tindex\n", &[]))
        .expect_err("the filing fails");
    fs::remove_file(home.records().join(".scratch/memory-filing/r-1.json")).expect("the record");
    fs::rename(
        home.records().join(".scratch/memory-filing/r-1.md"),
        home.records().join(".scratch/memory-filing/r-1@ci.md"),
    )
    .expect("the old name");
    let before = tree(&home);

    for dry_run in [true, false] {
        let refused = said(served.revise_as("T7", "file\tr-1\tindex\n", &[], dry_run));
        assert!(refused.contains("old name"), "{refused}");
        assert_eq!(tree(&home), before);
        assert_eq!(home.staged(), ["r-1@ci.md"]);
    }
}

#[test]
fn approve_is_refused_while_a_copy_under_an_old_name_stands_and_a_start_then_removes_it() {
    let home = Home::new(&[opened("T7"), proposed(FACT_ID, "fact", FACT)]);
    home.body(FACT);
    two_topics(&home);
    let served = home.serve_started();
    home.stage_file(
        &format!("{FACT_ID}@ci.md"),
        &by_approve(&FACT.replace("has done nothing", "did something else")),
    );
    let before = tree(&home);

    let refused = served
        .approve_into(FACT_ID, false, None, true)
        .expect_err("refused")
        .to_string();
    assert!(refused.contains("under an old name"), "{refused}");
    assert_eq!(home.events("proposal-approved"), Vec::<Value>::new());
    assert_eq!(tree(&home), before);
    assert_eq!(home.staged(), [format!("{FACT_ID}@ci.md")]);

    drop(served);
    let _served = home.serve_started();
    assert_eq!(home.staged(), Vec::<String>::new());
    assert_eq!(tree(&home), before);
}

#[test]
fn an_ended_memory_of_daniels_answered_no_is_not_due_until_its_next_check_and_names_the_ask() {
    let (home, served) = revise_home(&[]);
    let ended = LABELLED.replace("---\n\nWhat", "  until: 2026-12-01\n---\n\nWhat");
    home.write("memory/proj/a.md", &ended);
    let row_of_a = |served: &Served| {
        let list = served.due_list("proj", None);
        let row = list.lines().find(|line| line.contains("\tproj\ta\t"));
        row.map(|row| row.split('\t').next_back().expect("a reason").to_owned())
    };
    assert_eq!(row_of_a(&served).as_deref(), Some("ended"));
    served
        .revise(&home.row("ask", "a", "may it go?"), &[])
        .expect("asked");
    assert_eq!(row_of_a(&served), None);

    let no = home.row("replace", "a", "Daniel keeps it");
    let kept = [("a", LABELLED)];
    let refused = said(served.revise(&no, &kept));
    assert!(refused.contains("T7 holds no answer"), "{refused}");
    drop(served);
    home.log(&answered_with("T7", "no"));
    let served = home.serve();
    let applied = served.revise(&no, &kept).expect("the no is applied");
    assert_eq!(applied.lines[0], "replaced proj/a");
    drop(served);
    home.log(&[at(0, "T7", "closed", json!({}))]);
    let text = home.text("memory/proj/a.md").expect("a");
    assert!(text.contains("  asked: T7\n"), "{text}");
    assert!(!text.contains("until:"), "{text}");
    let served = home.serve();
    assert_eq!(row_of_a(&served), None);

    let checked = day(ago(14));
    let by_review = Checker::Task("T7".parse().expect("a task"));
    let later = stamp(&text, checked, &by_review).expect("stamped");
    home.write("memory/proj/a.md", &later);
    assert_eq!(
        row_of_a(&served),
        Some(format!("checked {checked} by T7; asked in T7"))
    );
}

impl Home {
    fn log(&self, events: &[Value]) {
        let path = ledger_path(&self.records());
        let mut text = fs::read_to_string(&path).expect("the ledger");
        for event in events {
            text.push_str(&format!("{event}\n"));
        }
        fs::write(path, text).expect("the ledger");
    }

    fn hold_each_scan_until_two_have_begun(&self) {
        stub(
            &self.root.join("code/bin/lib/content-scan"),
            "echo scan >>\"$HOME/scanned\"\nfor _ in $(seq 200); do\n[ \"$(wc -l <\"$HOME/scanned\")\" -ge 2 ] && exit 0\nsleep 0.05\ndone\necho 'one scan ran alone' >&2\nexit 1",
        );
    }

    fn beside<A: Send, B: Send>(
        &self,
        one: impl FnOnce(&Served) -> A + Send,
        other: impl FnOnce(&Client) -> B + Send,
        served: &Served,
    ) -> (A, B) {
        self.hold_each_scan_until_two_have_begun();
        let client =
            Client::connect(&common::runtime_dir(&self.root), &self.records()).expect("a client");
        thread::scope(|scope| {
            let first = scope.spawn(|| one(served));
            let second = scope.spawn(|| other(&client));
            (
                first.join().expect("the first run"),
                second.join().expect("the second run"),
            )
        })
    }
}

fn b_replaced(changes: &str, text: &str) -> MemoryReviseRequest {
    MemoryReviseRequest {
        task: "T7".to_owned(),
        changes: changes.to_owned(),
        replacements: [("proj/b".to_owned(), text.to_owned())].into(),
        dry_run: false,
    }
}

#[test]
fn two_revises_at_once_leave_what_one_of_them_leaves_and_refuse_the_other_whole() {
    let (home, served) = revise_home(&[]);
    let first = [
        home.row("replace", "b", "it was wrong"),
        home.row("retire", "d", "its fact has ended"),
    ]
    .concat();
    let second = [
        home.row("replace", "b", "it was wrong"),
        home.row("retire", "a", "its fact has ended"),
    ]
    .concat();
    let other_text = REVISED.replace("What b says now.", "What the other review says.");
    let (one, other) = home.beside(
        |served| served.client.memory_revise(&b_replaced(&first, REVISED)),
        |client| client.memory_revise(&b_replaced(&second, &other_text)),
        &served,
    );
    let (won, lost, said_now, gone, still) = match (one, other) {
        (Ok(won), Err(lost)) => (won, lost, "What b says now.", "d", "a"),
        (Err(lost), Ok(won)) => (won, lost, "What the other review says.", "a", "d"),
        both => panic!("one is applied and one refused: {both:?}"),
    };
    assert_eq!(won.lines[0], "replaced proj/b");
    let lost = lost.to_string();
    assert!(
        lost.contains("line 1: proj/b changed since it was read"),
        "{lost}"
    );
    let text = home.text("memory/proj/b.md").expect("b");
    assert!(text.contains(said_now), "{text}");
    assert_eq!(home.text(&format!("memory/proj/{gone}.md")), None);
    let kept = home.text(&format!("memory/proj/{still}.md")).expect("kept");
    assert!(!kept.contains("checked:"), "{kept}");
    assert!(home.checks_clean());
}

#[test]
fn a_revise_beside_an_approve_leaves_what_the_two_leave_one_after_the_other() {
    let (home, served) = rule_home(&[]);
    let changes = [
        home.row("replace", "b", "it was wrong"),
        home.row("retire", "d", "its fact has ended"),
    ]
    .concat();
    let (revised, approved) = home.beside(
        |served| served.client.memory_revise(&b_replaced(&changes, REVISED)),
        |client| {
            client.memory_approve(&MemoryApproveRequest {
                id: "r-1".to_owned(),
                rule: true,
                topic: Some("ci".to_owned()),
                standalone: false,
                replace: false,
            })
        },
        &served,
    );
    assert_eq!(revised.expect("revised").lines[0], "replaced proj/b");
    approved.expect("approved");
    let topic = home.text("memory/proj/topic-ci.md").expect("the topic");
    for (listed, count) in [("(a.md)", 1), ("(b.md)", 1), ("(one.md)", 1), ("(d.md)", 0)] {
        assert_eq!(topic.matches(listed).count(), count, "{topic}");
    }
    assert!(topic.contains("the b fact, put right"), "{topic}");
    assert_eq!(home.text("memory/proj/d.md"), None);
    assert!(home.staged().is_empty());
    assert!(home.checks_clean());
}
