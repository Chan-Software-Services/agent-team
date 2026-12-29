#![cfg(test)]

mod common;

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{
    QueueAmendRequest, QueueApproveRequest, QueueDropRequest, QueueFields, QueueProposeRequest,
    QueueReadyRequest, QueueTakeRequest,
};
use team_clock::{Clock, FakeClock, Timestamp};
use team_core::bodies::STORE;
use team_core::ledger::ledger_path;
use team_core::proposing::{Approver, Fields, Projects};
use team_core::writer::Writer;
use team_model::event::{ProposalKind, ProposalSize};
use team_model::ids::{BodyHash, DoorRef, ProposalId, TaskId};
use team_model::lifecycle::TABLE;
use team_model::registry::Triage;
use team_platform::Environment;
use team_platform::fake::FakePlatform;
use teamd::queue_verbs::{self, Change, Changed};
use tempfile::TempDir;

const WAIT: Duration = Duration::from_secs(20);

fn opened(task: &str, project: &str) -> Value {
    json!({
        "ts": "2026-11-01T00:00:00Z", "task": task, "event": "opened", "project": project,
        "path": "feature", "type": "feat", "title": "X", "branch": format!("feat/{task}-x"),
        "base": "dev", "base_sha": "0".repeat(40), "worktree": format!("/w/{task}"),
    })
}

fn closed(task: &str) -> Value {
    json!({"ts": "2026-11-02T00:00:00Z", "task": task, "event": "closed", "reason": "done"})
}

fn stub(path: &Path, script: &str) {
    fs::create_dir_all(path.parent().expect("its directory")).expect("the directory");
    fs::write(path, format!("#!/bin/sh\n{script}\n")).expect("the stub");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("its mode");
}

fn lines(path: &Path) -> Vec<Value> {
    fs::read_to_string(path)
        .unwrap_or_default()
        .lines()
        .map(|line| {
            let mut event: Value = serde_json::from_str(line).expect("a JSON line");
            if let Some(fields) = event.as_object_mut() {
                fields.remove("v");
                fields.remove("writer");
                fields.remove("prev");
            }
            event
        })
        .collect()
}

fn kinds(events: &[Value]) -> Vec<String> {
    events
        .iter()
        .map(|event| event["event"].as_str().unwrap_or_default().to_owned())
        .collect()
}

fn id(text: &str) -> ProposalId {
    ProposalId::new(text).expect("an id")
}

fn task(text: &str) -> TaskId {
    TaskId::new(text).expect("a task")
}

fn projects() -> Projects {
    Ok(BTreeMap::from([
        ("proj".to_owned(), Triage::Architecture),
        ("other".to_owned(), Triage::Nobody),
    ]))
}

fn fields(project: &str, summary: &str) -> Fields {
    Fields {
        project: Some(project.to_owned()),
        summary: Some(summary.to_owned()),
        ..Fields::default()
    }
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
        fs::create_dir_all(home.join(STORE)).expect("the store");
        let text: String = events.iter().map(|event| format!("{event}\n")).collect();
        fs::write(ledger_path(&home), text).expect("the ledger");
        Local {
            _root: root,
            platform: Arc::new(platform),
            home,
        }
    }

    fn writer(&self) -> Writer {
        Writer::open(
            self.platform.as_ref(),
            &self.home,
            TABLE.lifecycle_from.map(str::to_owned),
        )
        .expect("the writer")
    }

    fn ledger(&self) -> Vec<Value> {
        lines(&ledger_path(&self.home))
    }

    fn queued(&self, name: &str, text: &str) {
        let directory = self.home.join("tasks/queued");
        fs::create_dir_all(&directory).expect("tasks/queued");
        fs::write(directory.join(name), text).expect("the queue file");
    }

    fn logged(&self, event: &Value) -> Writer {
        let path = ledger_path(&self.home);
        let ledger = fs::read_to_string(&path).expect("the ledger");
        fs::write(&path, format!("{ledger}{event}\n")).expect("the event");
        self.writer()
    }

    fn change(&self, writer: &mut Writer, change: Change, clock: &FakeClock) -> Changed {
        queue_verbs::changed(self.platform.as_ref(), writer, change, clock).expect("changed")
    }

    fn refusal(&self, writer: &mut Writer, change: Change, clock: &FakeClock) -> String {
        queue_verbs::changed(self.platform.as_ref(), writer, change, clock)
            .expect_err("refused")
            .to_string()
    }
}

fn clock() -> FakeClock {
    FakeClock::new("2026-12-01T10:00:00Z".parse().expect("a time"))
}

fn propose(local: &Local, writer: &mut Writer, proposal: &str, clock: &FakeClock) {
    local.change(
        writer,
        Change::Propose {
            proposal: id(proposal),
            fields: fields("proj", &format!("the {proposal} work")),
            body: format!("# {proposal}\n").into_bytes(),
            projects: projects(),
        },
        clock,
    );
}

fn approve(local: &Local, writer: &mut Writer, proposal: &str, clock: &FakeClock) {
    local.change(
        writer,
        Change::Approve {
            proposal: id(proposal),
            approver: Approver::Coordinator("Daniel said so in the call".to_owned()),
        },
        clock,
    );
}

#[test]
fn propose_writes_the_body_and_logs_its_defaults_and_amend_changes_and_clears_fields() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    let proposed = local.change(
        &mut writer,
        Change::Propose {
            proposal: id("a-slug"),
            fields: Fields {
                after: Some(vec!["T7 merged".to_owned()]),
                ..fields("proj", "the work")
            },
            body: b"# The work\n".to_vec(),
            projects: projects(),
        },
        &clock,
    );
    assert_eq!(proposed.lines, ["proposed a-slug"]);
    let hash = BodyHash::of(b"# The work\n");
    let ledger = local.ledger();
    assert_eq!(
        ledger[0],
        json!({"ts": "2026-12-01T10:00:00Z", "task": "team", "event": "proposal-proposed",
            "proposal": "a-slug", "kind": "work", "project": "proj", "summary": "the work",
            "priority": 2, "size": "M", "after": ["T7 merged"], "body": hash})
    );
    assert_eq!(
        fs::read(local.home.join(STORE).join(format!("{hash}.md"))).expect("the body"),
        b"# The work\n"
    );

    let amended = local.change(
        &mut writer,
        Change::Amend {
            proposal: id("a-slug"),
            fields: Fields {
                after: Some(Vec::new()),
                size: Some(ProposalSize::Large),
                ..Fields::default()
            },
            body: Some(b"# The work, longer\n".to_vec()),
            projects: Ok(BTreeMap::new()),
        },
        &clock,
    );
    assert_eq!(amended.lines, ["amended a-slug"]);
    let amend = &local.ledger()[1];
    assert_eq!(amend["event"], "proposal-amended");
    assert_eq!(amend["after"], json!([]));
    assert_eq!(amend["size"], "L");
    assert_eq!(amend["body"], json!(BodyHash::of(b"# The work, longer\n")));
    assert!(amend.get("project").is_none(), "{amend}");
}

#[test]
fn an_amend_that_leaves_every_field_as_it_was_is_refused_and_logs_nothing() {
    let local = Local::new(&[opened("T7", "proj")]);
    let mut writer = local.writer();
    let clock = clock();
    let whole = Fields {
        kind: Some(ProposalKind::Work),
        priority: Some(3),
        size: Some(ProposalSize::Small),
        path: Some("feature".to_owned()),
        after: Some(vec!["T7 merged".to_owned()]),
        waits: Some("Daniel's word".to_owned()),
        from: Some(vec![task("T7")]),
        guarded: Some("bin/team-merge".to_owned()),
        alone: Some(true),
        takes: Some(vec![id("another")]),
        ..fields("proj", "the work")
    };
    propose(&local, &mut writer, "another", &clock);
    local.change(
        &mut writer,
        Change::Propose {
            proposal: id("a-slug"),
            fields: whole.clone(),
            body: b"# The work\n".to_vec(),
            projects: projects(),
        },
        &clock,
    );
    propose(&local, &mut writer, "bare", &clock);
    let before = local.ledger();
    let emptied = Fields {
        path: Some(String::new()),
        after: Some(Vec::new()),
        waits: Some(String::new()),
        from: Some(Vec::new()),
        guarded: Some(String::new()),
        alone: Some(false),
        takes: Some(Vec::new()),
        ..Fields::default()
    };
    for (proposal, fields, body) in [
        ("a-slug", whole.clone(), Some(b"# The work\n".to_vec())),
        (
            "a-slug",
            Fields {
                waits: Some("Daniel's word".to_owned()),
                ..Fields::default()
            },
            None,
        ),
        ("a-slug", Fields::default(), Some(b"# The work\n".to_vec())),
        ("bare", emptied, None),
    ] {
        let refused = local.refusal(
            &mut writer,
            Change::Amend {
                proposal: id(proposal),
                fields,
                body,
                projects: projects(),
            },
            &clock,
        );
        assert!(
            refused.contains(&format!(
                "{proposal}: the amend leaves every field as it was, so nothing is logged"
            )),
            "{refused}"
        );
    }
    assert_eq!(local.ledger(), before);

    let one_changed = local.change(
        &mut writer,
        Change::Amend {
            proposal: id("a-slug"),
            fields: Fields {
                priority: Some(1),
                ..whole
            },
            body: None,
            projects: projects(),
        },
        &clock,
    );
    assert_eq!(one_changed.lines, ["amended a-slug"]);
}

fn take(local: &Local, writer: &mut Writer, task_id: &str, proposal: &str, clock: &FakeClock) {
    local.change(
        writer,
        Change::Take {
            task: task(task_id),
            proposals: vec![id(proposal)],
            part: false,
        },
        clock,
    );
}

fn ready(proposal: &str) -> Change {
    Change::Ready {
        proposal: id(proposal),
        projects: projects(),
        now: SystemTime::UNIX_EPOCH + Duration::from_secs(1_796_119_200),
    }
}

fn wait(local: &Local, writer: &mut Writer, proposal: &str, clock: &FakeClock) {
    local.change(
        writer,
        Change::Amend {
            proposal: id(proposal),
            fields: Fields {
                after: Some(vec!["T7 merged".to_owned(), "another".to_owned()]),
                waits: Some("Daniel's word on step 5b".to_owned()),
                ..Fields::default()
            },
            body: None,
            projects: projects(),
        },
        clock,
    );
}

#[test]
fn ready_clears_every_wait_of_a_proposal_once_and_only_when_nothing_else_holds_it() {
    let local = Local::new(&[opened("T7", "proj"), opened("T8", "proj")]);
    let mut writer = local.writer();
    let clock = clock();
    for proposal in ["a-slug", "another", "taker", "built"] {
        propose(&local, &mut writer, proposal, &clock);
    }
    wait(&local, &mut writer, "a-slug", &clock);
    let before = local.ledger();
    let refused = local.refusal(&mut writer, ready("a-slug"), &clock);
    assert!(
        refused.contains(
            "a-slug: it would still not be ready, so nothing is logged: it waits for its approval"
        ),
        "{refused}"
    );
    assert_eq!(local.ledger(), before);

    approve(&local, &mut writer, "a-slug", &clock);
    let changed = local.change(&mut writer, ready("a-slug"), &clock);
    assert_eq!(changed.lines, ["a-slug is ready: its waits are cleared"]);
    assert_eq!(
        local.ledger().last().expect("a line"),
        &json!({"ts": "2026-12-01T10:00:00Z", "task": "team", "event": "proposal-amended",
            "proposal": "a-slug", "after": [], "waits": ""})
    );

    let before = local.ledger();
    let again = local.change(&mut writer, ready("a-slug"), &clock);
    assert_eq!(
        again.lines,
        ["a-slug is ready already: it waits on nothing"]
    );
    assert_eq!(local.ledger(), before);

    for proposal in ["taker", "built"] {
        approve(&local, &mut writer, proposal, &clock);
    }
    local.change(
        &mut writer,
        Change::Amend {
            proposal: id("taker"),
            fields: Fields {
                takes: Some(vec![id("a-slug")]),
                ..Fields::default()
            },
            body: None,
            projects: projects(),
        },
        &clock,
    );
    local.change(
        &mut writer,
        Change::Take {
            task: task("T8"),
            proposals: vec![id("built")],
            part: false,
        },
        &clock,
    );
    let before = local.ledger();
    for (proposal, refusal) in [
        (
            "a-slug",
            "a-slug: it would still not be ready, so nothing is logged: taker takes it",
        ),
        (
            "built",
            "built: T8 opened it, so it is ready for no other task",
        ),
        ("never", "proposal never was never proposed"),
    ] {
        assert_eq!(local.refusal(&mut writer, ready(proposal), &clock), refusal);
    }
    assert_eq!(local.ledger(), before);
}

#[test]
fn ready_names_a_missing_body_two_citing_plans_a_drop_and_a_filed_memory_and_logs_nothing() {
    let local = Local::new(&[opened("T7", "proj"), opened("T8", "proj")]);
    let mut writer = local.writer();
    let clock = clock();
    for proposal in ["lost", "cited", "dropped"] {
        propose(&local, &mut writer, proposal, &clock);
    }
    for proposal in ["lost", "cited"] {
        approve(&local, &mut writer, proposal, &clock);
        wait(&local, &mut writer, proposal, &clock);
    }
    local.change(
        &mut writer,
        Change::Drop {
            proposal: id("dropped"),
            reason: "no longer wanted".to_owned(),
        },
        &clock,
    );
    let lost = BodyHash::of(b"# lost\n");
    fs::remove_file(local.home.join(STORE).join(format!("{lost}.md"))).expect("the body removed");
    for citing in ["T7", "T8"] {
        let directory = local.home.join("tasks").join(citing);
        fs::create_dir_all(&directory).expect("the task's directory");
        fs::write(directory.join("plan.md"), "From the queue: `cited`\n").expect("the plan");
    }
    local.logged(
        &json!({"ts": "2026-12-01T10:00:00Z", "task": "team", "event": "proposal-proposed",
            "proposal": "a-fact", "kind": "fact", "project": "proj", "summary": "a fact",
            "priority": 3, "size": "S", "body": BodyHash::of(b"a fact\n"), "from": ["T7"]}),
    );
    let mut writer = local.logged(
        &json!({"ts": "2026-12-01T10:00:00Z", "task": "team", "event": "proposal-approved",
            "proposal": "a-fact", "by": "coordinator"}),
    );
    let before = local.ledger();
    for (proposal, refusal) in [
        (
            "lost",
            format!(
                "lost: it would still not be ready, so nothing is logged: {STORE}/{lost}.md is missing"
            ),
        ),
        (
            "cited",
            "cited: it would still not be ready, so nothing is logged: cited by T7's and T8's plans: link it to one with team queue take and give the other --part".to_owned(),
        ),
        ("dropped", "proposal dropped was dropped".to_owned()),
        (
            "a-fact",
            "a-fact: no task opens it: it is filed, or it left the queue with the proposal that takes it".to_owned(),
        ),
    ] {
        assert_eq!(
            local.refusal(&mut writer, ready(proposal), &clock),
            refusal
        );
    }
    assert_eq!(local.ledger(), before);
}

#[test]
fn an_amend_that_only_reorders_a_list_is_a_change() {
    let local = Local::new(&[opened("T7", "proj")]);
    let mut writer = local.writer();
    let clock = clock();
    for proposal in ["a-slug", "another"] {
        propose(&local, &mut writer, proposal, &clock);
    }
    wait(&local, &mut writer, "a-slug", &clock);
    let changed = local.change(
        &mut writer,
        Change::Amend {
            proposal: id("a-slug"),
            fields: Fields {
                after: Some(vec!["another".to_owned(), "T7 merged".to_owned()]),
                ..Fields::default()
            },
            body: None,
            projects: projects(),
        },
        &clock,
    );
    assert_eq!(changed.lines, ["amended a-slug"]);
    assert_eq!(
        local.ledger().last().expect("a line")["after"],
        json!(["another", "T7 merged"])
    );
}

#[test]
fn ready_refuses_a_proposal_dropped_after_a_task_opened_it_by_its_drop() {
    let local = Local::new(&[opened("T8", "proj")]);
    let mut writer = local.writer();
    let clock = clock();
    propose(&local, &mut writer, "b-slug", &clock);
    approve(&local, &mut writer, "b-slug", &clock);
    take(&local, &mut writer, "T8", "b-slug", &clock);
    let mut writer = local.logged(&closed("T8"));
    local.change(
        &mut writer,
        Change::Drop {
            proposal: id("b-slug"),
            reason: "its task closed unbuilt".to_owned(),
        },
        &clock,
    );
    let before = local.ledger();
    assert_eq!(
        local.refusal(&mut writer, ready("b-slug"), &clock),
        "proposal b-slug was dropped"
    );
    assert_eq!(local.ledger(), before);
}

#[test]
fn an_amend_with_the_text_the_ledger_names_puts_a_missing_body_file_back_and_logs_nothing() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    propose(&local, &mut writer, "a-slug", &clock);
    let file = local
        .home
        .join(STORE)
        .join(format!("{}.md", BodyHash::of(b"# a-slug\n")));
    fs::remove_file(&file).expect("the body removed");
    let before = local.ledger();
    let same_text = || Change::Amend {
        proposal: id("a-slug"),
        fields: Fields::default(),
        body: Some(b"# a-slug\n".to_vec()),
        projects: projects(),
    };
    let restored = local.change(&mut writer, same_text(), &clock);
    assert_eq!(
        restored.lines,
        ["a-slug: its missing body file is back; every field is as it was, so nothing is logged"]
    );
    assert_eq!(fs::read(&file).expect("the body"), b"# a-slug\n");
    assert_eq!(local.ledger(), before);
    assert_eq!(
        local.refusal(&mut writer, same_text(), &clock),
        "a-slug: the amend leaves every field as it was, so nothing is logged"
    );
    assert_eq!(local.ledger(), before);
}

#[test]
fn propose_refuses_a_taken_id_an_unknown_project_a_priority_outside_one_to_four_and_a_proposal_that_takes_itself()
 {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    propose(&local, &mut writer, "a-slug", &clock);
    let again = local.refusal(
        &mut writer,
        Change::Propose {
            proposal: id("a-slug"),
            fields: fields("proj", "again"),
            body: b"x".to_vec(),
            projects: projects(),
        },
        &clock,
    );
    assert!(again.contains("a-slug"), "{again}");
    let refused = local.refusal(
        &mut writer,
        Change::Propose {
            proposal: id("b-slug"),
            fields: Fields {
                priority: Some(5),
                takes: Some(vec![id("b-slug")]),
                ..fields("nope", "the work")
            },
            body: b"x".to_vec(),
            projects: projects(),
        },
        &clock,
    );
    for said in [
        "b-slug: project nope is not in projects.toml",
        "b-slug: priority 5 is not 1, 2, 3 or 4",
        "b-slug: it takes itself",
    ] {
        assert!(refused.contains(said), "{said} in {refused}");
    }
    assert_eq!(local.ledger().len(), 1);
}

#[test]
fn approve_binds_daniels_word_to_the_body_it_was_given_for() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    propose(&local, &mut writer, "a-slug", &clock);
    let Changed {
        body: Some((body, set)),
        ..
    } = local.change(&mut writer, Change::Body(id("a-slug")), &clock)
    else {
        panic!("no body")
    };
    assert_eq!(body, BodyHash::of(b"# a-slug\n"));
    assert_eq!(set.as_str(), "2026-12-01T10:00:00Z");
    local.change(
        &mut writer,
        Change::Amend {
            proposal: id("a-slug"),
            fields: Fields::default(),
            body: Some(b"# another body\n".to_vec()),
            projects: Ok(BTreeMap::new()),
        },
        &clock,
    );
    let message = DoorRef::discord("12345").expect("a message");
    let refused = local.refusal(
        &mut writer,
        Change::Approve {
            proposal: id("a-slug"),
            approver: Approver::Daniel {
                message: message.clone(),
                body: body.clone(),
            },
        },
        &clock,
    );
    assert!(refused.contains("a-slug"), "{refused}");
    assert_eq!(local.ledger().len(), 2);
    let approved = local.change(
        &mut writer,
        Change::Approve {
            proposal: id("a-slug"),
            approver: Approver::Daniel {
                message,
                body: BodyHash::of(b"# another body\n"),
            },
        },
        &clock,
    );
    assert_eq!(approved.lines, ["approved a-slug on message 12345"]);
    let approval = &local.ledger()[2];
    assert_eq!(approval["by"], "daniel");
    assert_eq!(approval["message"]["id"], "12345");
}

#[test]
fn take_opens_approved_proposals_for_an_open_task_and_part_adds_the_task_to_from_once() {
    let local = Local::new(&[opened("T7", "proj"), opened("T8", "other")]);
    let mut writer = local.writer();
    let clock = clock();
    for proposal in ["a-slug", "b-slug"] {
        propose(&local, &mut writer, proposal, &clock);
        approve(&local, &mut writer, proposal, &clock);
    }
    let start = local.ledger().len();
    let took = local.change(
        &mut writer,
        Change::Take {
            task: task("T7"),
            proposals: vec![id("a-slug")],
            part: false,
        },
        &clock,
    );
    assert_eq!(took.lines, ["took a-slug for T7"]);
    let again = local.change(
        &mut writer,
        Change::Take {
            task: task("T7"),
            proposals: vec![id("a-slug")],
            part: false,
        },
        &clock,
    );
    assert_eq!(again.lines, ["took a-slug for T7"]);
    let refused = local.refusal(
        &mut writer,
        Change::Take {
            task: task("T8"),
            proposals: vec![id("b-slug"), id("nope")],
            part: false,
        },
        &clock,
    );
    assert!(
        refused.contains("b-slug: its project proj is none of T8's (other)")
            && refused.contains("nope is not queued"),
        "{refused}"
    );
    let part = |proposal: &str| Change::Take {
        task: task("T7"),
        proposals: vec![id(proposal)],
        part: true,
    };
    assert_eq!(
        local.change(&mut writer, part("b-slug"), &clock).lines,
        ["T7 builds part of b-slug"]
    );
    local.change(&mut writer, part("b-slug"), &clock);
    assert_eq!(
        local.change(&mut writer, part("a-slug"), &clock).lines,
        ["T7 builds part of a-slug"]
    );
    let ledger = local.ledger();
    assert_eq!(
        kinds(&ledger[start..]),
        ["proposal-opened", "proposal-amended"]
    );
    assert_eq!(ledger[start]["task"], "T7");
    assert_eq!(ledger[start + 1]["from"], json!(["T7"]));
}

#[test]
fn drop_takes_an_opened_proposal_only_once_its_task_closed_with_no_whole_merge() {
    let local = Local::new(&[opened("T7", "proj"), opened("T8", "proj")]);
    let mut writer = local.writer();
    let clock = clock();
    for proposal in ["a-slug", "b-slug"] {
        propose(&local, &mut writer, proposal, &clock);
        approve(&local, &mut writer, proposal, &clock);
    }
    for (task_id, proposal) in [("T7", "a-slug"), ("T8", "b-slug")] {
        local.change(
            &mut writer,
            Change::Take {
                task: task(task_id),
                proposals: vec![id(proposal)],
                part: false,
            },
            &clock,
        );
    }
    let drop = |proposal: &str| Change::Drop {
        proposal: id(proposal),
        reason: "its task closed unbuilt".to_owned(),
    };
    let refused = local.refusal(&mut writer, drop("a-slug"), &clock);
    assert_eq!(
        refused,
        "proposal a-slug is opened already: a task builds it; only once T7 closes with no whole merge may it be dropped"
    );
    let start = local.ledger().len();
    fs::write(
        ledger_path(&local.home),
        format!(
            "{}{}\n",
            fs::read_to_string(ledger_path(&local.home)).expect("the ledger"),
            closed("T8")
        ),
    )
    .expect("T8's close");
    let mut writer = local.writer();
    local.change(&mut writer, drop("b-slug"), &clock);
    let ledger = local.ledger();
    assert_eq!(kinds(&ledger[start + 1..]), ["proposal-dropped"]);
    assert_eq!(ledger[start + 1]["proposal"], "b-slug");
}

#[test]
fn approve_and_drop_leave_a_fact_and_a_rule_to_team_memory() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    for (proposal, kind) in [
        ("a-fact", ProposalKind::Fact),
        ("a-rule", ProposalKind::Rule),
    ] {
        local.change(
            &mut writer,
            Change::Propose {
                proposal: id(proposal),
                fields: Fields {
                    kind: Some(kind),
                    ..fields("proj", "a memory")
                },
                body: format!("# {proposal}\n").into_bytes(),
                projects: projects(),
            },
            &clock,
        );
        let start = local.ledger().len();
        let approved = local.refusal(
            &mut writer,
            Change::Approve {
                proposal: id(proposal),
                approver: Approver::Coordinator("r".to_owned()),
            },
            &clock,
        );
        assert_eq!(
            approved,
            format!(
                "{proposal} is a {} proposal, a memory: team memory approve {proposal} files it",
                kind.as_str()
            )
        );
        let dropped = local.refusal(
            &mut writer,
            Change::Drop {
                proposal: id(proposal),
                reason: "r".to_owned(),
            },
            &clock,
        );
        assert_eq!(
            dropped,
            format!(
                "{proposal} is a {} proposal, a memory: team memory drop {proposal} --reason <text> drops it",
                kind.as_str()
            )
        );
        assert_eq!(local.ledger().len(), start);
    }
}

#[test]
fn take_refuses_a_task_with_no_opened_and_a_closed_one() {
    let local = Local::new(&[opened("T7", "proj"), closed("T7")]);
    let mut writer = local.writer();
    let clock = clock();
    propose(&local, &mut writer, "a-slug", &clock);
    approve(&local, &mut writer, "a-slug", &clock);
    for (task_id, said) in [
        ("T7", "T7 closed at 2026-11-02T00:00:00Z"),
        ("T9", "T9 has no opened in the ledger"),
    ] {
        let refused = local.refusal(
            &mut writer,
            Change::Take {
                task: task(task_id),
                proposals: vec![id("a-slug")],
                part: false,
            },
            &clock,
        );
        assert!(refused.contains(said), "{said} in {refused}");
    }
}

#[test]
fn drop_and_set_log_their_changes_and_set_judges_the_whole_table_first() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    for proposal in ["a-slug", "b-slug", "c-slug"] {
        propose(&local, &mut writer, proposal, &clock);
    }
    let refused = local.refusal(
        &mut writer,
        Change::Set {
            table: "proposal\tpriority\tsize\na-slug\t1\tS\nnope\t2\tM\n".to_owned(),
            projects: projects(),
        },
        &clock,
    );
    assert!(
        refused.contains("3: nope: proposal nope was never proposed"),
        "{refused}"
    );
    assert_eq!(local.ledger().len(), 3);
    let set = local.change(
        &mut writer,
        Change::Set {
            table: "proposal\tpriority\tsize\na-slug\t1\tS\n\nb-slug\t4\tL\n".to_owned(),
            projects: projects(),
        },
        &clock,
    );
    assert_eq!(set.lines, ["set 2 proposals"]);
    let dropped = local.change(
        &mut writer,
        Change::Drop {
            proposal: id("c-slug"),
            reason: "done elsewhere".to_owned(),
        },
        &clock,
    );
    assert_eq!(dropped.lines, ["dropped c-slug: done elsewhere"]);
    let ledger = local.ledger();
    assert_eq!(
        kinds(&ledger[3..]),
        ["proposal-amended", "proposal-amended", "proposal-dropped"]
    );
    assert_eq!(
        (ledger[3]["priority"].clone(), ledger[3]["size"].clone()),
        (json!(1), json!("S"))
    );
}

fn expire(local: &Local, writer: &mut Writer, clock: &FakeClock) -> Vec<String> {
    local
        .change(writer, Change::Expire(clock.now()), clock)
        .lines
}

#[test]
fn at_a_heartbeat_mark_a_proposed_proposal_30_days_old_expires_and_an_approved_one_never() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    propose(&local, &mut writer, "a-slug", &clock);
    propose(&local, &mut writer, "b-slug", &clock);
    approve(&local, &mut writer, "b-slug", &clock);
    let start = local.ledger().len();

    clock.set("2026-12-31T09:59:59Z".parse().expect("a time"));
    assert_eq!(expire(&local, &mut writer, &clock), Vec::<String>::new());
    clock.advance(Duration::from_secs(1));
    assert_eq!(
        expire(&local, &mut writer, &clock),
        ["proposal a-slug expired: nobody approved it in 30 days"]
    );
    let ledger = local.ledger();
    assert_eq!(
        ledger[start..].to_vec(),
        [
            json!({"ts": "2026-12-31T10:00:00Z", "task": "team", "event": "proposal-expired",
            "proposal": "a-slug"})
        ]
    );
    clock.advance(Duration::from_secs(400 * 24 * 60 * 60));
    assert_eq!(expire(&local, &mut writer, &clock), Vec::<String>::new());
    assert_eq!(local.ledger().len(), start + 1);
}

const WORK: &str = "---
summary: Build the thing
project: proj
priority: 1
size: S
after: T7 merged, b-other.md
from: T5, T6
takes: b-other.md
alone: yes
guarded: ci
---
# Build the thing

The body.
";

const NOTES: &str = "---
summary: T9's review notes
project: proj
priority: 3
size: S
from: T9
waits: the next architecture review's triage
---
# T9's review notes

## The review of abcdef12, pass

Review: 2026-12-01T09:00:00Z, head abcdef12, .scratch/task/review.md

- Note 2 (change): fix the thing.
- Note 4 (before, design): rethink the other.
- Note 5 (pre-existing): an old one.
";

#[test]
fn import_logs_each_file_once_under_its_key_records_the_notes_and_removes_the_files() {
    let local = Local::new(&[opened("T6", "proj")]);
    let mut writer = local.writer();
    let clock = clock();
    local.queued("a-work.md", WORK);
    local.queued(
        "b-other.md",
        &WORK
            .replace("takes: b-other.md\n", "")
            .replace("after: T7 merged, b-other.md\n", ""),
    );
    local.queued("proj-t9-review-notes.md", NOTES);
    local.queued(
        "c-opened.md",
        "---\nsummary: Opened\nproject: proj\npriority: 2\nsize: M\nopened: T6\n---\n# Opened\n",
    );
    local.queued("index.md", "# Queued work\n");
    let imported = local.change(&mut writer, Change::Import, &clock);
    assert_eq!(
        imported.lines,
        [
            "imported tasks/queued/a-work.md as proposal a-work, approved",
            "imported tasks/queued/b-other.md as proposal b-other, approved",
            "imported tasks/queued/c-opened.md as proposal c-opened, opened by T6",
            "imported tasks/queued/proj-t9-review-notes.md as proposal proj-t9-review-notes, proposed, for the architecture review's triage, with 2 findings",
            "tasks/queued/proj-t9-review-notes.md: note 5's scope is not change or before, so it is no finding; the body keeps it",
            "removed 4 files from tasks/queued/",
        ]
    );
    assert!(imported.problems.is_empty(), "{:?}", imported.problems);
    let ledger = local.ledger();
    assert_eq!(
        kinds(&ledger[1..]),
        [
            "proposal-proposed",
            "proposal-approved",
            "proposal-proposed",
            "proposal-approved",
            "proposal-proposed",
            "proposal-approved",
            "proposal-opened",
            "proposal-proposed",
            "finding-recorded",
            "finding-recorded",
        ]
    );
    let work = &ledger[1];
    assert_eq!(
        (
            work["after"].clone(),
            work["from"].clone(),
            work["takes"].clone(),
            work["alone"].clone(),
            work["priority"].clone(),
            work["size"].clone()
        ),
        (
            json!(["T7 merged", "b-other"]),
            json!(["T5", "T6"]),
            json!(["b-other"]),
            json!(true),
            json!(1),
            json!("S")
        )
    );
    assert_eq!(ledger[2]["by"], "import");
    assert_eq!(ledger[7]["task"], "T6");
    let notes = &ledger[8];
    assert_eq!(notes["kind"], "review-notes");
    assert!(notes.get("waits").is_none(), "{notes}");
    assert_eq!(
        (ledger[9]["finding"].clone(), ledger[10]["design"].clone()),
        (json!("T9/2026-12-01T09:00:00Z/2"), json!(true))
    );
    let body = fs::read_to_string(
        local
            .home
            .join(STORE)
            .join(format!("{}.md", work["body"].as_str().expect("a hash"))),
    )
    .expect("the body");
    assert_eq!(body, "# Build the thing\n\nThe body.\n");
    let left: Vec<_> = fs::read_dir(local.home.join("tasks/queued"))
        .expect("the directory")
        .collect();
    assert!(left.is_empty(), "{left:?}");

    local.queued("a-work.md", WORK);
    let again = local.change(&mut writer, Change::Import, &clock);
    assert_eq!(
        again.lines,
        [
            "tasks/queued/a-work.md was imported already",
            "removed 1 file from tasks/queued/",
        ]
    );
    assert_eq!(local.ledger().len(), ledger.len());

    let mut restarted = local.writer();
    local.queued("a-work.md", WORK);
    local.queued("proj-t9-review-notes.md", NOTES);
    let again = local.change(&mut restarted, Change::Import, &clock);
    assert_eq!(
        again.lines,
        [
            "tasks/queued/a-work.md was imported already",
            "tasks/queued/proj-t9-review-notes.md was imported already",
            "removed 2 files from tasks/queued/",
        ]
    );
    assert!(again.problems.is_empty(), "{:?}", again.problems);
    assert_eq!(local.ledger().len(), ledger.len());
}

#[test]
fn import_after_a_restart_refuses_a_file_whose_id_another_proposal_took() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    propose(&local, &mut writer, "a-work", &clock);
    let mut restarted = local.writer();
    local.queued("a-work.md", WORK);
    let imported = local.change(&mut restarted, Change::Import, &clock);
    assert_eq!(
        imported.problems,
        [
            "tasks/queued/a-work.md: proposal a-work was proposed already; its id is taken for good; remove or rename the file, so it is not imported: fix it and run team queue import again"
        ]
    );
    assert!(local.home.join("tasks/queued/a-work.md").exists());
}

#[test]
fn import_leaves_a_file_it_cannot_read_named_and_imports_the_rest() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    local.queued("a-work.md", WORK);
    local.queued(
        "bad.md",
        "---\nsummary: Bad\nproject: proj\npriority: 9\nsize: S\n---\n",
    );
    local.queued("index.md", "# Queued work\n");
    let imported = local.change(&mut writer, Change::Import, &clock);
    assert_eq!(
        imported.problems,
        [
            "tasks/queued/bad.md: priority 9 is not 1, 2, 3 or 4, so it is not imported: fix it and run team queue import again"
        ]
    );
    let mut left: Vec<String> = fs::read_dir(local.home.join("tasks/queued"))
        .expect("the directory")
        .map(|entry| {
            entry
                .expect("an entry")
                .file_name()
                .to_string_lossy()
                .into_owned()
        })
        .collect();
    left.sort();
    assert_eq!(left, ["bad.md", "index.md"]);
    assert_eq!(local.ledger().len(), 2);
}

#[test]
fn import_gives_a_redesign_file_the_kind_redesign_and_keeps_its_wait() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    local.queued(
        "agent-team-redesign-t9.md",
        "---\nsummary: Redesign T9's class\nproject: proj\npriority: 2\nsize: M\nfrom: T9\nwaits: the next architecture review's triage (bin/lib/architecture)\n---\n# Redesign\n",
    );
    let imported = local.change(&mut writer, Change::Import, &clock);
    assert!(imported.problems.is_empty(), "{:?}", imported.problems);
    let ledger = local.ledger();
    assert_eq!(kinds(&ledger), ["proposal-proposed", "proposal-approved"]);
    assert_eq!(
        (ledger[0]["kind"].clone(), ledger[0]["waits"].clone()),
        (
            json!("redesign"),
            json!("the next architecture review's triage (bin/lib/architecture)")
        )
    );
}

#[test]
fn import_counts_an_after_naming_a_file_a_task_took_before_as_met_and_keeps_the_rest() {
    let local = Local::new(&[opened("T1", "proj")]);
    let mut writer = local.writer();
    let clock = clock();
    let taken = local.home.join("tasks/T1/queued");
    fs::create_dir_all(&taken).expect("the task's queued folder");
    fs::write(taken.join("b.md"), "---\nsummary: B\n---\n").expect("the taken file");
    local.queued(
        "a.md",
        "---\nsummary: A\nproject: proj\npriority: 2\nsize: M\nafter: b.md, c.md, T7 merged\n---\n# A\n",
    );
    let imported = local.change(&mut writer, Change::Import, &clock);
    assert!(imported.problems.is_empty(), "{:?}", imported.problems);
    assert_eq!(
        imported.lines[..2],
        [
            "imported tasks/queued/a.md as proposal a, approved",
            "tasks/queued/a.md: after b.md is met, since T1 took it (tasks/T1/queued/b.md), so it is not kept",
        ]
    );
    assert_eq!(local.ledger()[1]["after"], json!(["c", "T7 merged"]));
}

#[test]
fn import_gives_a_review_notes_file_whose_id_a_record_took_the_next_free_id_with_its_findings() {
    let record = json!({
        "ts": "2026-12-01T09:30:00Z", "task": "team", "event": "proposal-proposed",
        "proposal": "proj-t9-review-notes", "kind": "review-notes", "project": "proj",
        "summary": "T9's review notes", "priority": 3, "size": "S", "from": ["T9"],
        "body": BodyHash::of(b"# recorded\n"),
    });
    let local = Local::new(&[opened("T9", "proj"), record]);
    let mut writer = local.writer();
    let clock = clock();
    local.queued("proj-t9-review-notes.md", NOTES);
    local.queued(
        "proj-t9-review-notes-2.md",
        &NOTES.replace("2026-12-01T09:00:00Z", "2026-12-01T08:00:00Z"),
    );
    let imported = local.change(&mut writer, Change::Import, &clock);
    assert!(imported.problems.is_empty(), "{:?}", imported.problems);
    assert_eq!(
        imported.lines[2],
        "imported tasks/queued/proj-t9-review-notes.md as proposal proj-t9-review-notes-3, since proj-t9-review-notes was taken, proposed, for the architecture review's triage, with 2 findings"
    );
    let ledger = local.ledger();
    let renamed: Vec<_> = ledger
        .iter()
        .filter(|event| event["proposal"] == "proj-t9-review-notes-3")
        .map(|event| event["event"].as_str().expect("a kind").to_owned())
        .collect();
    assert_eq!(
        renamed,
        ["proposal-proposed", "finding-recorded", "finding-recorded"]
    );
    let left: Vec<_> = fs::read_dir(local.home.join("tasks/queued"))
        .expect("the directory")
        .collect();
    assert!(left.is_empty(), "{left:?}");

    let mut restarted = local.writer();
    local.queued("proj-t9-review-notes.md", NOTES);
    let again = local.change(&mut restarted, Change::Import, &clock);
    assert_eq!(
        again.lines,
        [
            "tasks/queued/proj-t9-review-notes.md was imported already",
            "removed 1 file from tasks/queued/",
        ]
    );
    assert_eq!(local.ledger().len(), ledger.len());
}

#[test]
fn import_names_a_file_it_cannot_read_and_imports_the_files_after_it() {
    let local = Local::new(&[]);
    let mut writer = local.writer();
    let clock = clock();
    local.queued("a-unreadable.md", WORK);
    let unreadable = local.home.join("tasks/queued/a-unreadable.md");
    fs::set_permissions(&unreadable, fs::Permissions::from_mode(0o000)).expect("its mode");
    if fs::read(&unreadable).is_ok() {
        return;
    }
    local.queued(
        "b-work.md",
        WORK.replace("takes: b-other.md\n", "").as_str(),
    );
    let imported = local.change(&mut writer, Change::Import, &clock);
    assert_eq!(imported.problems.len(), 1, "{:?}", imported.problems);
    assert!(
        imported.problems[0].starts_with("tasks/queued/a-unreadable.md: could not read "),
        "{:?}",
        imported.problems
    );
    assert!(
        imported.problems[0]
            .ends_with(", so it is not imported: fix it and run team queue import again"),
        "{:?}",
        imported.problems
    );
    assert_eq!(
        imported.lines[0],
        "imported tasks/queued/b-work.md as proposal b-work, approved"
    );
    fs::set_permissions(&unreadable, fs::Permissions::from_mode(0o644)).expect("its mode");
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
        let at = format!("{:.0}", Timestamp::now());
        home.state(
            "probe.json",
            &json!({"checked_at": at, "reachable": true, "tip": null, "lease": null}),
        );
        let text: String = events.iter().map(|event| format!("{event}\n")).collect();
        fs::write(ledger_path(&home.records()), text).expect("the ledger");
        home
    }

    fn state(&self, name: &str, record: &Value) {
        fs::write(
            self.root.join(".local/state/agent-team").join(name),
            record.to_string(),
        )
        .expect("the state file");
    }

    fn lease(&self, state: &str) {
        let at = format!("{:.0}", Timestamp::now());
        self.state(
            "lease.json",
            &json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": state,
                "taken_at": at, "written_at": at}),
        );
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn ledger(&self) -> Vec<Value> {
        lines(&ledger_path(&self.records()))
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

fn proposing(proposal: &str) -> QueueProposeRequest {
    QueueProposeRequest {
        proposal: proposal.to_owned(),
        fields: QueueFields {
            project: Some("proj".to_owned()),
            summary: Some("the work".to_owned()),
            ..QueueFields::default()
        },
        body: "# The work\n".to_owned(),
    }
}

#[test]
fn the_verbs_run_through_the_socket_and_the_queue_lists_what_they_logged() {
    let home = Home::new(&[opened("T7", "proj")]);
    home.lease("held");
    let served = home.serve();
    let client = &served.client;
    assert_eq!(
        client
            .queue_propose(&proposing("a-slug"))
            .expect("proposed")
            .lines,
        ["proposed a-slug"]
    );
    assert_eq!(
        client
            .queue_approve(&QueueApproveRequest {
                proposal: "a-slug".to_owned(),
                message: None,
                reason: Some("asked for in the call".to_owned()),
            })
            .expect("approved")
            .lines,
        ["approved a-slug by the coordinator"]
    );
    client
        .queue_amend(&QueueAmendRequest {
            proposal: "a-slug".to_owned(),
            fields: QueueFields {
                waits: Some("a word from the makers".to_owned()),
                ..QueueFields::default()
            },
            body: None,
        })
        .expect("amended");
    assert_eq!(
        client
            .queue_ready(&QueueReadyRequest {
                proposal: "a-slug".to_owned(),
            })
            .expect("ready")
            .lines,
        ["a-slug is ready: its waits are cleared"]
    );
    let item = client
        .queue()
        .expect("the queue")
        .items
        .into_iter()
        .find(|item| item.proposal == "a-slug")
        .expect("listed");
    assert_eq!(item.readiness, "ready");
    assert_eq!(
        client
            .queue_take(&QueueTakeRequest {
                task: "T7".to_owned(),
                proposals: vec!["a-slug".to_owned()],
                part: false,
            })
            .expect("taken")
            .lines,
        ["took a-slug for T7"]
    );
    client
        .queue_propose(&proposing("b-slug"))
        .expect("proposed");
    assert_eq!(
        client
            .queue_drop(&QueueDropRequest {
                proposal: "b-slug".to_owned(),
                reason: "not needed".to_owned(),
            })
            .expect("dropped")
            .lines,
        ["dropped b-slug: not needed"]
    );
    let answer = client.queue().expect("the queue");
    assert_eq!(
        answer
            .tasks
            .iter()
            .map(|open| open.task.as_str())
            .collect::<Vec<_>>(),
        ["T7"]
    );
    assert!(answer.tasks[0].unstaffed);
    assert_eq!(
        kinds(&home.ledger()[1..]),
        [
            "proposal-proposed",
            "proposal-approved",
            "proposal-amended",
            "proposal-amended",
            "proposal-opened",
            "proposal-proposed",
            "proposal-dropped"
        ]
    );
}

#[test]
fn the_verbs_are_refused_off_the_lease() {
    let home = Home::new(&[]);
    home.lease("released");
    let served = home.serve();
    let refused = served
        .client
        .queue_propose(&proposing("a-slug"))
        .expect_err("refused")
        .to_string();
    let ready = served
        .client
        .queue_ready(&QueueReadyRequest {
            proposal: "a-slug".to_owned(),
        })
        .expect_err("refused")
        .to_string();
    for refused in [refused, ready] {
        assert!(
            refused.starts_with("m1 released the lease: teamd appends nothing here"),
            "{refused}"
        );
    }
    assert!(home.ledger().is_empty());
}
