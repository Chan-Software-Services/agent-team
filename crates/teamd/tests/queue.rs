#![cfg(test)]

mod support;

mod common;

use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{QueueAnswer, QueueAudit, QueueItem, QueueLook};
use team_core::ledger::{self, ledger_path};
use team_core::writer::{Request, Writer};
use team_model::ids::BodyHash;
use team_model::lifecycle::TABLE;
use team_model::registry::Triage;
use team_platform::fake::FakePlatform;
use team_platform::{Environment, Platform};
use teamd::api::{Job, Shared, Snapshot};
use teamd::queue::{self, Pass, Reading, Seen};
use tempfile::TempDir;
use tokio::runtime::Runtime;
use tokio::sync::{Notify, mpsc, watch};
use tokio::task::JoinHandle;
use tracing_subscriber::fmt::MakeWriter;

const WAIT: Duration = Duration::from_secs(20);
const DAY: Duration = Duration::from_secs(24 * 60 * 60);
const START: &str = "2026-12-12T09:00:00Z";
const HEADER: &str = "# Queued work

Written by `teamd` from the ledger, after each proposal event and at each heartbeat mark; change a proposal with `team queue`, never this file.
";

fn body_of(proposal: &str) -> Vec<u8> {
    format!("# {proposal}\n").into_bytes()
}

fn hash_of(proposal: &str) -> BodyHash {
    BodyHash::of(&body_of(proposal))
}

fn proposed(proposal: &str, fields: &Value) -> Value {
    let mut event = json!({
        "ts": START, "task": "team", "event": "proposal-proposed", "proposal": proposal,
        "kind": "work", "project": "proj", "summary": format!("do {proposal}"), "priority": 2,
        "size": "S", "body": hash_of(proposal),
    });
    event
        .as_object_mut()
        .expect("an object")
        .extend(fields.as_object().expect("the fields").clone());
    event
}

fn approved(proposal: &str) -> Value {
    json!({"ts": START, "task": "team", "event": "proposal-approved", "proposal": proposal, "by": "rule"})
}

fn opened(task: &str) -> Value {
    json!({
        "ts": START, "task": task, "event": "opened", "project": "proj", "path": "feature",
        "type": "feat", "title": "X", "branch": format!("feat/{task}-x"), "base": "dev",
        "base_sha": "0".repeat(40), "worktree": format!("/w/{task}"),
    })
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
    fn new() -> Home {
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
        let at = format!("{:.0}", team_clock::Timestamp::now());
        home.state(
            "probe.json",
            &json!({"checked_at": at, "reachable": true, "tip": null, "lease": null}),
        );
        home
    }

    fn state(&self, name: &str, record: &Value) {
        fs::write(
            self.root.join(".local/state/agent-team").join(name),
            record.to_string(),
        )
        .expect("the state file");
    }

    fn held(&self) {
        let at = format!("{:.0}", team_clock::Timestamp::now());
        self.state(
            "lease.json",
            &json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": "held",
                "taken_at": at, "written_at": at}),
        );
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn ledger(&self, events: &[Value]) {
        let text: String = events.iter().map(|event| format!("{event}\n")).collect();
        fs::write(ledger_path(&self.records()), text).expect("the ledger");
    }

    fn body(&self, proposal: &str, bytes: &[u8]) {
        let file = format!("proposals/{}.md", hash_of(proposal));
        fs::write(self.records().join(file), bytes).expect("the body");
    }

    fn view(&self) -> Option<String> {
        fs::read_to_string(self.records().join("tasks/queue.md")).ok()
    }

    fn log(&self) -> String {
        fs::read_dir(self.root.join(".local/state/agent-team/teamd"))
            .into_iter()
            .flatten()
            .filter_map(|entry| fs::read_to_string(entry.ok()?.path()).ok())
            .collect()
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
    fn queue(&self) -> QueueAnswer {
        self.client.queue().expect("the queue")
    }

    fn item(&self, proposal: &str) -> QueueItem {
        self.queue()
            .items
            .into_iter()
            .find(|item| item.proposal == proposal)
            .expect("the proposal is queued")
    }
}

#[test]
fn the_queue_is_read_with_the_registry_the_plans_and_the_bodies() {
    let home = Home::new();
    home.ledger(&[
        opened("T2"),
        opened("T5"),
        proposed(
            "a-one",
            &json!({"priority": 1, "size": "L", "guarded": "ci"}),
        ),
        approved("a-one"),
        proposed("b-nope", &json!({"project": "nope"})),
        proposed("c-cited", &json!({})),
        proposed(
            "d-waits",
            &json!({"waits": "Daniel's word", "after": ["T5 merged"], "from": ["T2"]}),
        ),
    ]);
    for proposal in ["a-one", "b-nope", "c-cited", "d-waits"] {
        home.body(proposal, &body_of(proposal));
    }
    for (task, plan) in [
        ("T2", "From the queue: `c-cited`: do it\n"),
        (
            "T5",
            "From the queue: `tasks/queued/c-cited.md`: do it\n\n## Not in scope\n\n- `a-one`\n",
        ),
    ] {
        let directory = home.records().join("tasks").join(task);
        fs::create_dir_all(&directory).expect("the task's directory");
        fs::write(directory.join("plan.md"), plan).expect("the plan");
    }
    let served = home.serve();
    let answer = served.queue();
    let order: Vec<(&str, &str, Option<usize>)> = answer
        .items
        .iter()
        .map(|item| (item.proposal.as_str(), item.readiness.as_str(), item.rank))
        .collect();
    assert_eq!(
        order,
        [
            ("a-one", "ready", Some(1)),
            ("d-waits", "waiting", None),
            ("b-nope", "unranked", None),
            ("c-cited", "unranked", None),
        ]
    );
    let problems: Vec<(Option<&str>, &str)> = answer
        .problems
        .iter()
        .map(|found| (found.proposal.as_deref(), found.problem.as_str()))
        .collect();
    assert_eq!(
        problems,
        [
            (Some("b-nope"), "project \"nope\" is not in projects.toml"),
            (
                Some("c-cited"),
                "cited by T2's and T5's plans: link it to one with team queue take and give the other --part"
            ),
        ]
    );
    let first = &answer.items[0];
    assert_eq!(
        (
            first.state.as_str(),
            first.kind.as_str(),
            first.size.as_str(),
            first.guarded.as_deref()
        ),
        ("approved", "work", "L", Some("ci"))
    );
    assert_eq!(first.body, hash_of("a-one").to_string());
    let waits = &answer.items[1];
    assert_eq!(
        waits.reasons,
        ["Daniel's word", "T5 merged", "its approval"]
    );
    assert_eq!(waits.waits.as_ref().expect("its wait").since, START);
    assert!(!waits.after[0].met);
    assert_eq!(waits.from, ["T2"]);
    assert_eq!(answer.items[3].citing, ["T2", "T5"]);
    assert!(answer.text.starts_with(HEADER), "{}", answer.text);
    assert_eq!(
        home.view(),
        None,
        "a machine without the lease writes no view"
    );
}

#[test]
fn the_answer_carries_the_latest_queue_review_with_its_hand_off_and_none_before() {
    let before = Home::new();
    before.ledger(&[opened("T2")]);
    assert_eq!(before.serve().queue().reviewed, None);
    let home = Home::new();
    let review = |ts: &str, fields: &Value| {
        let mut event = json!({"ts": ts, "task": "team", "event": "queue-reviewed"});
        event
            .as_object_mut()
            .expect("an object")
            .extend(fields.as_object().expect("the fields").clone());
        event
    };
    home.ledger(&[
        opened("T2"),
        review("2026-12-01T10:00:00Z", &json!({"handoff": "H3"})),
        review("2026-12-08T11:30:00Z", &json!({})),
    ]);
    let reviewed = home.serve().queue().reviewed.expect("a review is kept");
    assert_eq!(reviewed.ts, "2026-12-08T11:30:00Z");
    assert_eq!(reviewed.handoff, None);
}

#[test]
fn the_answer_carries_the_audits_and_when_each_item_last_moved() {
    let before = Home::new();
    before.ledger(&[opened("T2")]);
    assert_eq!(before.serve().queue().audits, []);
    let home = Home::new();
    let audit = |task: &str| {
        let mut opened = opened(task);
        opened["path"] = json!("queue-audit");
        opened
    };
    home.ledger(&[
        opened("T2"),
        audit("T3"),
        json!({"ts": START, "task": "T3", "event": "done", "role": "planner"}),
        json!({"ts": START, "task": "T3", "event": "closed"}),
        audit("T4"),
        proposed("a-item", &json!({})),
        json!({
            "ts": "2026-12-08T11:30:00Z", "task": "team", "event": "proposal-amended",
            "proposal": "a-item", "size": "M",
        }),
    ]);
    home.body("a-item", &body_of("a-item"));
    let served = home.serve();
    let of = |task: &str, stage: &str, done: bool| QueueAudit {
        task: task.to_owned(),
        opened: START.to_owned(),
        stage: stage.to_owned(),
        done,
        worktree: Some(format!("/w/{task}")),
    };
    assert_eq!(
        served.queue().audits,
        [of("T3", "closed", true), of("T4", "open", false)]
    );
    assert_eq!(
        served.item("a-item").moved.as_deref(),
        Some("2026-12-08T11:30:00Z")
    );
}

#[test]
fn the_answer_carries_a_look_for_each_project_that_sets_notes_look() {
    let home = Home::new();
    common::write_registry(
        &home.records(),
        &[("proj", "notes_look = true\n"), ("other", "")],
    );
    let mut look = opened("T3");
    look["path"] = json!("notes-look");
    home.ledger(&[
        opened("T2"),
        look,
        proposed("held", &json!({"kind": "review-notes"})),
        json!({
            "ts": START, "task": "T2", "event": "finding-recorded",
            "finding": "T2/2026-12-02T09:00:00Z/1", "proposal": "held",
            "note": "before", "design": false,
        }),
        json!({"ts": START, "task": "T2", "event": "closed"}),
    ]);
    home.body("held", &body_of("held"));
    assert_eq!(
        home.serve().queue().looks,
        [QueueLook {
            project: "proj".to_owned(),
            looks: vec![QueueAudit {
                task: "T3".to_owned(),
                opened: START.to_owned(),
                stage: "open".to_owned(),
                done: false,
                worktree: Some("/w/T3".to_owned()),
            }],
            waiting: 1,
            oldest: Some("2026-12-02T09:00:00Z".to_owned()),
        }]
    );
}

#[test]
fn the_answer_carries_each_waits_facts_on_an_item() {
    let home = Home::new();
    let event = |task: &str, kind: &str, ts: &str, fields: Value| {
        let mut event = json!({"ts": ts, "task": task, "event": kind});
        event
            .as_object_mut()
            .expect("an object")
            .extend(fields.as_object().expect("the fields").clone());
        event
    };
    home.ledger(&[
        opened("T5"),
        event("T5", "closed", START, json!({})),
        proposed(
            "d-waits",
            &json!({"waits": "Daniel's word on T5, then 2099-12-20", "after": ["T5 merged", "T5 closed"]}),
        ),
        event(
            "T5",
            "finding-recorded",
            "2026-11-09T08:00:00Z",
            json!({
                "finding": "T5/2026-11-09T08:00:00Z/1", "proposal": "d-waits",
                "note": "before", "design": false,
            }),
        ),
        proposed("e-plain", &json!({})),
        approved("e-plain"),
    ]);
    for proposal in ["d-waits", "e-plain"] {
        home.body(proposal, &body_of(proposal));
    }
    let served = home.serve();
    let item = served.item("d-waits");
    assert_eq!(
        item.after
            .iter()
            .map(|after| (after.condition.as_str(), after.met, after.never))
            .collect::<Vec<_>>(),
        [("T5 merged", false, true), ("T5 closed", true, false)]
    );
    assert_eq!(
        item.named
            .iter()
            .map(|named| (
                named.text.as_str(),
                named.kind.as_str(),
                named.state.as_deref()
            ))
            .collect::<Vec<_>>(),
        [
            ("Daniel", "daniel", None),
            ("T5", "task", Some("unbuilt")),
            ("2099-12-20", "date", Some("ahead")),
        ]
    );
    assert_eq!(item.expires.as_deref(), Some("2027-01-11T09:00:00Z"));
    let clock = item.findings.expect("a finding is pending");
    assert_eq!(
        (clock.pending, clock.first.as_str()),
        (1, "2026-11-23T08:00:00Z")
    );
    let plain = serde_json::to_value(served.item("e-plain")).expect("the item");
    for field in ["named", "expires", "findings"] {
        assert_eq!(plain.get(field), None, "{field} is left out when empty");
    }
}

fn steps_table(home: &Home, rows: &str) {
    let docs = home.root.join("code/docs");
    fs::create_dir_all(&docs).expect("the docs directory");
    fs::write(
        docs.join("rust-core.md"),
        format!(
            "<!-- data: steps -->\n\n| Step | Done by |\n| - | - |\n{rows}\n<!-- /data: steps -->\n"
        ),
    )
    .expect("the steps table");
}

fn health_of(served: &Served) -> Value {
    let answer = serde_json::to_value(served.queue()).expect("the answer");
    json!({"findings": answer["findings"], "roots": answer["roots"]})
}

#[test]
fn the_answer_names_the_roots_and_findings_with_the_steps_table_of_its_code() {
    let home = Home::new();
    steps_table(&home, "| 7 | - |\n| 8 | T9 |\n");
    home.ledger(&[
        proposed("a-undone", &json!({"waits": "step 7"})),
        approved("a-undone"),
        proposed("b-landed", &json!({"waits": "step 8"})),
        approved("b-landed"),
        proposed("c-asked", &json!({})),
    ]);
    for proposal in ["a-undone", "b-landed", "c-asked"] {
        home.body(proposal, &body_of(proposal));
    }
    let served = home.serve();
    assert_eq!(
        health_of(&served),
        json!({
            "findings": [{
                "kind": "approvals-waiting", "owner": "daniel", "proposals": ["c-asked"],
                "next": "ask Daniel about each",
                "text": "queue: 1 proposal waits on Daniel's approval: c-asked; next: ask Daniel about each",
            }],
            "roots": [
                {"target": "step 7", "proposals": ["a-undone"], "since": START},
                {"target": "\"step 8\"", "proposals": ["b-landed"], "since": START},
            ],
        })
    );
}

#[test]
fn a_steps_table_that_cannot_be_read_is_named_in_the_log_and_leaves_each_step_undone() {
    let home = Home::new();
    home.ledger(&[
        proposed("b-landed", &json!({"waits": "step 8"})),
        approved("b-landed"),
    ]);
    home.body("b-landed", &body_of("b-landed"));
    let served = home.serve();
    assert_eq!(
        health_of(&served),
        json!({
            "findings": [],
            "roots": [{"target": "step 8", "proposals": ["b-landed"], "since": START}],
        })
    );
    until("the log names the steps table", || {
        home.log().contains("the steps table was not read")
    });
}

#[test]
fn a_registry_that_cannot_be_read_is_a_problem_of_no_proposal() {
    let home = Home::new();
    home.ledger(&[proposed("a-one", &json!({"project": "nope"}))]);
    home.body("a-one", &body_of("a-one"));
    fs::remove_file(home.records().join("projects.toml")).expect("the registry goes");
    let served = home.serve();
    let problems = served.queue().problems;
    assert_eq!(problems.len(), 1);
    assert_eq!(problems[0].proposal, None);
    assert_eq!(
        problems[0].problem,
        format!(
            "projects not checked: no registry at {}",
            home.records().join("projects.toml").display()
        )
    );
}

#[test]
fn a_registry_with_a_problem_is_read_as_the_check_names_it() {
    let home = Home::new();
    home.ledger(&[proposed("a-one", &json!({"project": "nope"}))]);
    home.body("a-one", &body_of("a-one"));
    fs::write(
        home.records().join("projects.toml"),
        "[proj]\nrepo = \"nope\"\n",
    )
    .expect("the registry");
    let served = home.serve();
    let problems = served.queue().problems;
    assert_eq!(problems.len(), 1);
    assert!(
        problems[0].problem.starts_with(&format!(
            "projects not checked: {}: ",
            home.records().join("projects.toml").display()
        )),
        "{problems:?}"
    );
    assert!(
        problems[0]
            .problem
            .contains("proj.repo: 'nope' is not owner/name")
    );
}

#[test]
fn the_view_is_written_as_teamd_starts() {
    let home = Home::new();
    home.held();
    home.ledger(&[proposed("a-one", &json!({}))]);
    home.body("a-one", &body_of("a-one"));
    let _served = home.serve();
    let wanted = format!(
        "{HEADER}\n## Waiting\n\n- a-one (proj, priority 2, S): do a-one; waits for its approval\n"
    );
    until("tasks/queue.md is not as wanted", || {
        home.view().as_ref() == Some(&wanted)
    });
}

#[test]
fn a_body_changed_by_hand_is_named_in_the_log_and_the_queue_until_the_proposal_is_amended() {
    let home = Home::new();
    let mut events = vec![proposed("a-one", &json!({})), approved("a-one")];
    home.ledger(&events);
    home.body("a-one", b"edited by hand\n");
    home.body("b-two", &body_of("b-two"));
    let said = format!(
        "proposals/{}.md was changed by hand: its bytes hash to {}",
        hash_of("a-one"),
        BodyHash::of(b"edited by hand\n")
    );
    let served = home.serve();
    until("the log does not name the body", || {
        home.log().contains(&said)
    });
    let item = served.item("a-one");
    assert_eq!(item.readiness, "unranked");
    assert_eq!(item.problems, std::slice::from_ref(&said));
    drop(served);

    events.push(json!({
        "ts": START, "task": "team", "event": "proposal-amended", "proposal": "a-one",
        "body": hash_of("b-two"),
    }));
    home.ledger(&events);
    let served = home.serve();
    assert_eq!(served.item("a-one").readiness, "ready");
    let problems = served.queue().problems;
    assert_eq!(problems.len(), 1, "the file stays a problem of no proposal");
    assert_eq!(
        (&problems[0].proposal, &problems[0].problem),
        (&None, &said)
    );
    assert_eq!(
        fs::read(
            home.records()
                .join(format!("proposals/{}.md", hash_of("a-one")))
        )
        .expect("the file"),
        b"edited by hand\n"
    );
}

struct Local {
    _root: TempDir,
    platform: Arc<FakePlatform>,
    home: PathBuf,
}

impl Local {
    fn new(events: &[Value]) -> Local {
        let root = TempDir::new().expect("a temporary directory");
        let home = root.path().join("records");
        let mut environment = Environment::inside(root.path());
        environment.team_home = Some(home.clone().into_os_string());
        let platform =
            FakePlatform::with_environment(root.path(), environment).expect("the fake platform");
        fs::create_dir_all(home.join("proposals")).expect("the store");
        let text: String = events.iter().map(|event| format!("{event}\n")).collect();
        fs::write(ledger_path(&home), text).expect("the ledger");
        Local {
            _root: root,
            platform: Arc::new(platform),
            home,
        }
    }
}

impl Local {
    fn held(self) -> Local {
        let config = self.platform.config_dir();
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), "m1\n").expect("the machine");
        let state = self.platform.state_dir();
        fs::create_dir_all(&state).expect("the state directory");
        let at = format!("{:.0}", team_clock::Timestamp::now());
        for (name, record) in [
            (
                "lease.json",
                json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": "held",
                    "taken_at": at, "written_at": at}),
            ),
            (
                "probe.json",
                json!({"checked_at": at, "reachable": true, "tip": null, "lease": null}),
            ),
        ] {
            fs::write(state.join(name), record.to_string()).expect("the state file");
        }
        self
    }

    fn file(&self, name: &str, age: Duration) -> PathBuf {
        let path = self.home.join("proposals").join(name);
        fs::write(&path, "left\n").expect("the file");
        File::options()
            .write(true)
            .open(&path)
            .and_then(|file| file.set_modified(SystemTime::now() - age))
            .expect("the file's time");
        path
    }

    fn writer(&self) -> Writer {
        Writer::open(
            self.platform.as_ref(),
            &self.home,
            TABLE.lifecycle_from.map(str::to_owned),
        )
        .expect("the writer")
    }

    fn read(&self, pass: Pass) -> Seen {
        let reading = Reading {
            projects: Ok(BTreeMap::from([("proj".to_owned(), Triage::Architecture)])),
            steps: Vec::new(),
            pass,
            now: SystemTime::now(),
        };
        queue::read(self.platform.as_ref(), self.writer().replay(), reading).expect("the read")
    }

    fn left(&self) -> HashSet<String> {
        fs::read_dir(self.home.join("proposals"))
            .expect("the store")
            .map(|entry| {
                let name = entry.expect("an entry").file_name();
                name.to_string_lossy().into_owned()
            })
            .collect()
    }
}

#[test]
fn only_a_beat_on_the_lease_removes_an_orphan_and_only_one_older_than_a_day() {
    let events = [proposed("a-one", &json!({}))];
    let orphan = format!("{}.md", BodyHash::of(b"orphan"));
    let young = format!("{}.md", BodyHash::of(b"young"));
    let named = format!("{}.md", hash_of("a-one"));
    let all = HashSet::from([orphan.clone(), young.clone(), named.clone()]);
    let filled = |local: &Local| {
        local.file(&orphan, DAY + Duration::from_secs(60));
        local.file(&young, DAY.saturating_sub(Duration::from_secs(60)));
        local.file(&named, DAY * 30);
    };
    let unheld = Local::new(&events);
    filled(&unheld);
    unheld.read(Pass::Beat);
    assert_eq!(unheld.left(), all);
    assert!(!unheld.home.join("tasks/queue.md").exists());

    let held = Local::new(&events).held();
    filled(&held);
    for pass in [Pass::Read, Pass::Keep] {
        held.read(pass);
    }
    assert_eq!(held.left(), all);
    held.read(Pass::Beat);
    assert_eq!(held.left(), HashSet::from([young, named]));
}

#[test]
fn a_read_writes_nothing_and_a_view_that_has_not_changed_is_not_written_again() {
    let local = Local::new(&[]).held();
    let view = local.home.join("tasks/queue.md");
    local.read(Pass::Beat);
    assert!(!view.exists(), "no proposal and no view writes none");

    let text = format!("{}\n", proposed("a-one", &json!({})));
    fs::write(ledger_path(&local.home), text).expect("the ledger");
    local.read(Pass::Read);
    assert!(!view.exists(), "a read writes none");
    local.read(Pass::Keep);
    let written = fs::metadata(&view).and_then(|file| file.modified());
    let inode =
        |path: &PathBuf| std::os::unix::fs::MetadataExt::ino(&fs::metadata(path).expect("it"));
    let first = inode(&view);
    local.read(Pass::Beat);
    assert_eq!(inode(&view), first);
    assert_eq!(
        fs::metadata(&view).and_then(|file| file.modified()).ok(),
        written.ok()
    );
    fs::write(&view, "a hand edit\n").expect("the edit");
    local.read(Pass::Beat);
    assert!(
        fs::read_to_string(&view)
            .expect("the view")
            .starts_with(HEADER)
    );
}

#[derive(Clone, Default)]
struct Log(Arc<Mutex<Vec<u8>>>);

impl Write for Log {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .write(bytes)
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl<'log> MakeWriter<'log> for Log {
    type Writer = Log;

    fn make_writer(&'log self) -> Log {
        self.clone()
    }
}

impl Log {
    fn text(&self) -> String {
        let bytes = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        String::from_utf8_lossy(&bytes).into_owned()
    }
}

fn shared(
    local: &Local,
    jobs: mpsc::Sender<Job>,
    snapshot: watch::Receiver<Arc<Snapshot>>,
) -> Arc<Shared> {
    let mut parts = support::parts(&local.platform, local.home.clone(), local.home.clone());
    parts.identity.started_at = START.to_owned();
    parts.keep_alive = Duration::from_secs(1);
    Arc::new(parts.detached(jobs, snapshot, teamd::words::Rechecks::channel().0))
}

struct Keeping {
    local: Local,
    writer: Writer,
    published: watch::Sender<Arc<Snapshot>>,
    queued: mpsc::Receiver<Job>,
    beat: Arc<Notify>,
    stop: watch::Sender<bool>,
    keeper: JoinHandle<()>,
}

impl Keeping {
    fn start(local: Local) -> Keeping {
        let writer = local.writer();
        let (published, snapshot) = watch::channel(Arc::new(Snapshot::of(&writer)));
        let (jobs, queued) = mpsc::channel(4);
        let shared = shared(&local, jobs, snapshot);
        let (stop, stopping) = watch::channel(false);
        let beat = Arc::new(Notify::new());
        let keeper = tokio::spawn(queue::keep(shared, Arc::clone(&beat), stopping));
        Keeping {
            local,
            writer,
            published,
            queued,
            beat,
            stop,
            keeper,
        }
    }

    async fn passes(&mut self, wanted: Pass) {
        let asked = tokio::time::timeout(WAIT, self.queued.recv()).await;
        let Ok(Some(Job::Queue(reading, reply))) = asked else {
            panic!("the keeper asks for no {wanted:?}");
        };
        assert_eq!(reading.pass, wanted);
        let platform = self.local.platform.as_ref();
        reply
            .send(queue::read(platform, self.writer.replay(), reading))
            .expect("the keeper waits");
    }

    fn append(&mut self, event: &Value) {
        let request = Request {
            writer: "teamd".to_owned(),
            event: ledger::read_value(event.clone(), "teamd").expect("an event"),
            wait: None,
            key: None,
        };
        self.writer
            .append(self.local.platform.as_ref(), &request)
            .expect("the event is logged");
        self.published
            .send_replace(Arc::new(Snapshot::of(&self.writer)));
    }

    async fn shows(&mut self, sections: &str) {
        self.passes(Pass::Keep).await;
        assert_eq!(
            fs::read_to_string(self.local.home.join("tasks/queue.md")).expect("the view"),
            format!("{HEADER}{sections}")
        );
    }

    async fn stop(self) {
        self.stop.send_replace(true);
        drop(self.queued);
        self.keeper.await.expect("the keeper ends");
    }
}

fn runtime() -> Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime")
}

#[test]
fn the_view_is_written_again_after_each_proposal_event() {
    let local = Local::new(&[opened("T5")]).held();
    for proposal in ["a-one", "b-two", "c-three"] {
        fs::write(
            local
                .home
                .join(format!("proposals/{}.md", hash_of(proposal))),
            body_of(proposal),
        )
        .expect("the body");
    }
    runtime().block_on(async {
        let mut keeping = Keeping::start(local);
        keeping.passes(Pass::Keep).await;
        assert!(!keeping.local.home.join("tasks/queue.md").exists());
        for (event, sections) in [
            (
                proposed("a-one", &json!({})),
                "\n## Waiting\n\n- a-one (proj, priority 2, S): do a-one; waits for its approval\n",
            ),
            (
                approved("a-one"),
                "\n## Ready, ranked\n\n1. a-one (proj, priority 2, S): do a-one\n",
            ),
            (
                proposed("b-two", &json!({"priority": 1})),
                "\n## Ready, ranked\n\n1. a-one (proj, priority 2, S): do a-one\n\n## Waiting\n\n- b-two (proj, priority 1, S): do b-two; waits for its approval\n",
            ),
            (
                approved("b-two"),
                "\n## Ready, ranked\n\n1. b-two (proj, priority 1, S): do b-two\n2. a-one (proj, priority 2, S): do a-one\n",
            ),
            (
                json!({"ts": START, "task": "team", "event": "proposal-amended",
                    "proposal": "b-two", "summary": "reworded", "priority": 3}),
                "\n## Ready, ranked\n\n1. a-one (proj, priority 2, S): do a-one\n2. b-two (proj, priority 3, S): reworded\n",
            ),
            (
                json!({"ts": START, "task": "T5", "event": "proposal-opened", "proposal": "b-two"}),
                "\n## Ready, ranked\n\n1. a-one (proj, priority 2, S): do a-one\n\n## Opened\n\n- b-two (proj, T5): reworded\n",
            ),
            (
                json!({"ts": START, "task": "team", "event": "proposal-dropped",
                    "proposal": "a-one", "reason": "no need"}),
                "\n## Opened\n\n- b-two (proj, T5): reworded\n",
            ),
            (
                proposed("c-three", &json!({})),
                "\n## Waiting\n\n- c-three (proj, priority 2, S): do c-three; waits for its approval\n\n## Opened\n\n- b-two (proj, T5): reworded\n",
            ),
            (
                json!({"ts": START, "task": "team", "event": "proposal-expired",
                    "proposal": "c-three"}),
                "\n## Opened\n\n- b-two (proj, T5): reworded\n",
            ),
        ] {
            keeping.append(&event);
            keeping.shows(sections).await;
        }
        keeping.stop().await;
    });
}

#[test]
fn a_heartbeat_mark_has_the_keeper_remove_an_orphan_and_name_it_in_the_log() {
    let local = Local::new(&[]).held();
    let orphan = format!("{}.md", BodyHash::of(b"orphan"));
    let path = local.file(&orphan, DAY * 2);
    let log = Log::default();
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_writer(log.clone())
        .finish();
    tracing::subscriber::with_default(subscriber, || {
        runtime().block_on(async {
            let mut keeping = Keeping::start(local);
            keeping.passes(Pass::Keep).await;
            assert!(path.exists());
            keeping.beat.notify_one();
            keeping.passes(Pass::Beat).await;
            keeping.stop().await;
        });
    });
    assert!(!path.exists());
    let said =
        format!("proposals/{orphan} was removed: no event names it, and it is over 24 hours old");
    assert!(log.text().contains(&said), "{}", log.text());
}
