#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{
    FindingsApplyAnswer, FindingsApplyRequest, FindingsApplyStep, FindingsFate, FindingsListAnswer,
    FindingsLookQuery, FindingsNumbersQuery, FindingsRecordRequest, FindingsTriageRequest,
};
use team_clock::{Clock, FakeClock, Timestamp};
use team_core::bodies::STORE;
use team_core::ledger::ledger_path;
use team_core::writer::Writer;
use team_model::ids::BodyHash;
use team_model::lifecycle::TABLE;
use team_model::registry::Triage;
use team_platform::fake::FakePlatform;
use team_platform::{Environment, Platform};
use teamd::findings::{self, Change, Changed};
use tempfile::TempDir;

const WAIT: Duration = Duration::from_secs(20);
const HEAD: &str = "abcdef1234567890abcdef1234567890abcdef12";
const AT: &str = "2026-11-15T10:00:00Z";
const REVIEW: &str = "3. note: the first.\nIts line.\n5. note: the second.\n";

fn opened(task: &str, project: &str) -> Value {
    json!({
        "ts": "2026-11-01T00:00:00Z", "task": task, "event": "opened", "project": project,
        "path": "feature", "type": "feat", "title": "X", "branch": format!("feat/{task}-x"),
        "base": "dev", "base_sha": "0".repeat(40), "worktree": format!("/w/{task}"),
    })
}

fn reviewed(task: &str, notes: &[u64]) -> Value {
    json!({"ts": AT, "task": task, "event": "review", "verdict": "pass", "head": HEAD, "change": notes})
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
        .map(|line| serde_json::from_str(line).expect("a JSON line"))
        .collect()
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
        common::write_registry(
            &home.records(),
            &[("proj", "design_watch = true\n"), ("other", "")],
        );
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

    fn held(self) -> Home {
        self.lease("held");
        self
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

fn recording(task: &str, project: &str) -> FindingsRecordRequest {
    FindingsRecordRequest {
        task: task.to_owned(),
        project: project.to_owned(),
        review: AT.to_owned(),
        file: Some("/home/u/wt/.scratch/task/review.md".to_owned()),
        text: Some(REVIEW.to_owned()),
        home: Some("/home/u".to_owned()),
    }
}

#[test]
fn record_keeps_the_body_in_the_store_logs_the_findings_and_lists_them_with_their_text() {
    let home = Home::new(&[opened("T7", "proj"), reviewed("T7", &[3, 5])]).held();
    let served = home.serve();
    let answer = served
        .client
        .findings_record(&recording("T7", "proj"))
        .expect("recorded");
    assert_eq!(answer.proposals, ["proj-t7-review-notes"]);
    assert_eq!(
        answer.lines,
        ["recorded notes 3 and 5 of T7's review of abcdef12 in proposal proj-t7-review-notes"]
    );
    let ledger = home.ledger();
    let written: Vec<&str> = ledger[2..]
        .iter()
        .map(|event| event["event"].as_str().unwrap_or_default())
        .collect();
    assert_eq!(
        written,
        ["proposal-proposed", "finding-recorded", "finding-recorded"]
    );
    let body = format!(
        "# T7's review notes

## The review of abcdef12, pass

Review: {AT}, head {HEAD}, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch/review.md)

- Note 3 (change): note: the first.
    Its line.
- Note 5 (change): note: the second.
"
    );
    let hash = BodyHash::of(body.as_bytes());
    assert_eq!(ledger[2]["body"], json!(hash));
    assert_eq!(
        fs::read_to_string(home.records().join(STORE).join(format!("{hash}.md")))
            .expect("the body"),
        body
    );

    let again = served
        .client
        .findings_record(&recording("T7", "proj"))
        .expect("answered");
    assert_eq!(
        again.lines,
        ["already recorded T7's review of abcdef12 in proposal proj-t7-review-notes"]
    );
    assert_eq!(home.ledger().len(), ledger.len());

    let listed = served.client.findings_list().expect("the findings");
    assert_eq!(
        serde_json::to_value(&listed).expect("JSON"),
        json!({"findings": [
            {"finding": format!("T7/{AT}/3"), "task": "T7", "review": AT, "number": 3,
             "state": "pending", "note": "change", "design": false, "user": false,
             "recorded_in": "proj-t7-review-notes", "proposal": "proj-t7-review-notes",
             "proposal_state": "proposed", "project": "proj", "head": "abcdef12",
             "text": "note: the first."},
            {"finding": format!("T7/{AT}/5"), "task": "T7", "review": AT, "number": 5,
             "state": "pending", "note": "change", "design": false, "user": false,
             "recorded_in": "proj-t7-review-notes", "proposal": "proj-t7-review-notes",
             "proposal_state": "proposed", "project": "proj", "head": "abcdef12",
             "text": "note: the second."},
        ]})
    );
}

#[test]
fn a_notes_look_projects_review_stores_two_bodies_and_lists_the_users_mark() {
    let marked = json!({"ts": AT, "task": "T7", "event": "review", "verdict": "pass",
        "head": HEAD, "change": [3, 5], "user": [3]});
    let home = Home::new(&[opened("T7", "looked"), marked]).held();
    common::write_registry(&home.records(), &[("looked", "notes_look = true\n")]);
    let served = home.serve();
    let answer = served
        .client
        .findings_record(&recording("T7", "looked"))
        .expect("recorded");
    assert_eq!(
        answer.proposals,
        ["looked-t7-user-notes", "looked-t7-review-notes"]
    );
    assert_eq!(
        answer.lines,
        [
            "recorded notes 3 of T7's review of abcdef12 in proposal looked-t7-user-notes",
            "recorded notes 5 of T7's review of abcdef12 in proposal looked-t7-review-notes",
        ]
    );
    let bodies: Vec<String> = home
        .ledger()
        .iter()
        .filter(|event| event["event"] == "proposal-proposed")
        .map(|event| {
            let hash = event["body"].as_str().expect("a hash");
            fs::read_to_string(home.records().join(STORE).join(format!("{hash}.md")))
                .expect("the body")
        })
        .collect();
    assert_eq!(bodies.len(), 2);
    assert!(bodies[0].contains("note: the first."), "{}", bodies[0]);
    assert!(bodies[1].contains("note: the second."), "{}", bodies[1]);

    let listed = served.client.findings_list().expect("the findings");
    let marks: Vec<(u64, bool, &str)> = listed
        .findings
        .iter()
        .map(|found| (found.number, found.user, found.state.as_str()))
        .collect();
    assert_eq!(marks, [(3, true, "kept"), (5, false, "pending")]);
}

#[test]
fn the_look_answers_a_list_to_read_only_when_it_is_asked_for_one() {
    let marked = json!({"ts": AT, "task": "T7", "event": "review", "verdict": "pass",
        "head": HEAD, "change": [3, 5]});
    let closed = json!({"ts": AT, "task": "T7", "event": "closed", "worktree": "/w/T7"});
    let home = Home::new(&[opened("T7", "looked"), marked, closed]).held();
    common::write_registry(&home.records(), &[("looked", "notes_look = true\n")]);
    let served = home.serve();
    served
        .client
        .findings_record(&recording("T7", "looked"))
        .expect("recorded");
    let asked = |list| {
        served
            .client
            .findings_look(&FindingsLookQuery {
                project: "looked".to_owned(),
                list,
            })
            .expect("the answer")
    };

    assert_eq!(asked(false).list, None);
    let answer = asked(true);
    assert_eq!(answer.look.project, "looked");
    assert_eq!(answer.look.waiting, 2);
    let list = answer.list.expect("the list");
    assert!(list.starts_with("# notes look list "), "{list}");
    assert!(
        list.contains("\n# project looked\n") && list.contains("\n# notes 2, shards 1\n"),
        "{list}"
    );
    assert!(
        list.contains(&format!("T7/{AT}/3\t")) && list.contains("note: the first."),
        "{list}"
    );
}

#[test]
fn triage_gives_a_finding_its_fate_once_and_the_list_shows_it() {
    let home = Home::new(&[opened("T7", "proj"), reviewed("T7", &[3, 5])]).held();
    let served = home.serve();
    served
        .client
        .findings_record(&recording("T7", "proj"))
        .expect("recorded");
    let triage = |finding: u64, fate, proposal: Option<&str>| {
        served.client.findings_triage(&FindingsTriageRequest {
            finding: format!("T7/{AT}/{finding}"),
            fate,
            proposal: proposal.map(str::to_owned),
            pattern: None,
        })
    };
    assert_eq!(
        triage(3, FindingsFate::Patch, Some("proj-t7-review-notes"))
            .expect("kept")
            .line,
        format!("kept finding T7/{AT}/3 as patch in proposal proj-t7-review-notes")
    );
    assert_eq!(
        triage(5, FindingsFate::Drop, None).expect("let go").line,
        format!("let go finding T7/{AT}/5")
    );
    assert_eq!(
        triage(5, FindingsFate::Drop, None)
            .expect_err("refused")
            .to_string(),
        format!("finding T7/{AT}/5 has its fate already")
    );
    let listed: FindingsListAnswer = served.client.findings_list().expect("the findings");
    let states: Vec<(&str, Option<&str>)> = listed
        .findings
        .iter()
        .map(|found| (found.state.as_str(), found.fate.as_deref()))
        .collect();
    assert_eq!(states, [("kept", Some("patch")), ("let-go", Some("drop"))]);
}

#[test]
fn another_projects_findings_are_kept_at_once_and_an_unknown_project_is_refused_in_the_registrys_words()
 {
    let home = Home::new(&[opened("T7", "other"), reviewed("T7", &[3])]).held();
    let served = home.serve();
    served
        .client
        .findings_record(&recording("T7", "other"))
        .expect("recorded");
    let written: Vec<String> = home.ledger()[2..]
        .iter()
        .map(|event| event["event"].as_str().unwrap_or_default().to_owned())
        .collect();
    assert_eq!(
        written,
        [
            "proposal-proposed",
            "proposal-approved",
            "finding-recorded",
            "finding-triaged"
        ]
    );
    let before = home.ledger().len();
    let refused = served
        .client
        .findings_record(&recording("T7", "nope"))
        .expect_err("refused");
    assert_eq!(
        (refused.reason_id(), refused.to_string()),
        (
            "findings_refused",
            "unknown project 'nope'; known: proj, other".to_owned()
        )
    );
    assert_eq!(home.ledger().len(), before);
}

#[test]
fn numbers_count_the_projects_window_from_the_ledger_and_refuse_an_unknown_project() {
    let home = Home::new(&[opened("T7", "proj"), reviewed("T7", &[3, 5])]).held();
    let served = home.serve();
    served
        .client
        .findings_record(&recording("T7", "proj"))
        .expect("recorded");
    let asked = |project: &str, until: Option<&str>| {
        served.client.findings_numbers(&FindingsNumbersQuery {
            project: project.to_owned(),
            since: "2026-11-01T00:00:00Z".to_owned(),
            until: until.map(str::to_owned),
        })
    };
    let now = asked("proj", None).expect("the numbers");
    assert_eq!(
        (now.tasks_opened, now.notes_recorded, now.reviews),
        (1, 2, 0)
    );
    assert!(now.until > now.since, "{}", now.until);
    let before = home.ledger().len();
    let then = asked("proj", Some("2026-11-02T00:00:00Z")).expect("the numbers");
    assert_eq!(
        serde_json::to_value(&then).expect("JSON"),
        json!({"schema": "team-findings-numbers/1", "project": "proj",
            "since": "2026-11-01T00:00:00Z", "until": "2026-11-02T00:00:00Z",
            "tasks_opened": 1, "fix_notes": 0, "fix_notes_percent": 0,
            "fix_notes_per_hundred_notes": null, "fix_notes_after_another": 0,
            "deepest_chain": 0, "deepest_chain_task": null, "notes_recorded": 0,
            "notes_user": 0, "notes_dropped": 0, "notes_expired": 0, "notes_taken": 0,
            "notes_taken_left": 0, "notes_taken_left_percent": null,
            "notes_left_by_their_reviews": 0, "tasks_merged": 0, "reviews": 0, "looks": []})
    );
    assert_eq!(
        asked("nope", None).expect_err("refused").to_string(),
        "unknown project 'nope'; known: proj, other"
    );
    assert_eq!(home.ledger().len(), before);
}

#[test]
fn record_and_triage_are_refused_off_the_lease_and_while_it_cannot_be_read() {
    let home = Home::new(&[opened("T7", "proj"), reviewed("T7", &[3])]);
    home.lease("released");
    let served = home.serve();
    let refused = served
        .client
        .findings_record(&recording("T7", "proj"))
        .expect_err("refused")
        .to_string();
    assert!(
        refused.starts_with("m1 released the lease: teamd appends nothing here"),
        "{refused}"
    );
    home.lease("held");
    fs::remove_file(home.root.join(".local/state/agent-team/probe.json")).expect("the probe goes");
    let refused = served
        .client
        .findings_triage(&FindingsTriageRequest {
            finding: format!("T7/{AT}/3"),
            fate: FindingsFate::Drop,
            proposal: None,
            pattern: None,
        })
        .expect_err("refused")
        .to_string();
    assert!(
        refused.starts_with("m1 cannot tell whether it still holds the lease (")
            && refused.contains(" records and triages no finding; "),
        "{refused}"
    );
    assert_eq!(home.ledger().len(), 2);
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
        let config = platform.config_dir();
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), "m1\n").expect("the machine");
        let state = platform.state_dir();
        fs::create_dir_all(&state).expect("the state directory");
        let at = format!("{:.0}", Timestamp::now());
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
}

fn expire(local: &Local, writer: &mut Writer, clock: &FakeClock) -> Vec<String> {
    let change = Change::Expire(clock.now());
    match findings::changed(local.platform.as_ref(), writer, change, clock).expect("expired") {
        Changed::Expired(lines) => lines,
        Changed::Recorded { .. }
        | Changed::Triaged(_)
        | Changed::Listed(_)
        | Changed::Looked { .. }
        | Changed::Planned(_)
        | Changed::Numbered { .. } => {
            panic!("another answer")
        }
    }
}

#[test]
fn at_a_heartbeat_mark_a_pending_finding_14_days_past_its_review_expires_and_its_proposal_is_dropped()
 {
    let local = Local::new(&[opened("T7", "proj"), reviewed("T7", &[3])]);
    let mut writer = local.writer();
    let clock = FakeClock::new("2026-11-15T12:00:00Z".parse().expect("a time"));
    let recording = team_core::findings::Recording {
        task: "T7".parse().expect("a task"),
        project: "proj".to_owned(),
        review: AT.parse().expect("a time"),
        file: team_core::findings::Shown {
            path: None,
            text: None,
            home: None,
        },
        task_dir: ".scratch/task".to_owned(),
        triage: Triage::Architecture,
    };
    findings::changed(
        local.platform.as_ref(),
        &mut writer,
        Change::Record(Box::new(recording)),
        &clock,
    )
    .expect("recorded");
    let recorded = local.ledger().len();

    clock.set("2026-11-29T09:59:59Z".parse().expect("a time"));
    assert_eq!(expire(&local, &mut writer, &clock), Vec::<String>::new());
    assert_eq!(local.ledger().len(), recorded);

    clock.advance(Duration::from_secs(1));
    assert_eq!(
        expire(&local, &mut writer, &clock),
        [
            format!("finding T7/{AT}/3 expired: no triage reached it in 14 days"),
            "proposal proj-t7-review-notes was dropped: its findings were all let go or expired"
                .to_owned(),
        ]
    );
    let ledger = local.ledger();
    assert_eq!(
        ledger[recorded..]
            .iter()
            .map(|event| (event["ts"].clone(), event["event"].clone()))
            .collect::<Vec<_>>(),
        [
            (json!("2026-11-29T10:00:00Z"), json!("finding-expired")),
            (json!("2026-11-29T10:00:00Z"), json!("proposal-dropped")),
        ]
    );
    assert_eq!(
        ledger[recorded + 1]["reason"],
        json!("its findings were all let go or expired")
    );
    clock.advance(Duration::from_secs(7 * 24 * 60 * 60));
    assert_eq!(expire(&local, &mut writer, &clock), Vec::<String>::new());
    assert_eq!(local.ledger().len(), recorded + 2);
}

fn recorded(events: &[Value]) -> (Local, Writer, FakeClock) {
    let local = Local::new(events);
    let mut writer = local.writer();
    let clock = FakeClock::new("2026-11-15T12:00:00Z".parse().expect("a time"));
    let recording = team_core::findings::Recording {
        task: "T7".parse().expect("a task"),
        project: "proj".to_owned(),
        review: AT.parse().expect("a time"),
        file: team_core::findings::Shown {
            path: None,
            text: None,
            home: None,
        },
        task_dir: ".scratch/task".to_owned(),
        triage: Triage::Architecture,
    };
    findings::changed(
        local.platform.as_ref(),
        &mut writer,
        Change::Record(Box::new(recording)),
        &clock,
    )
    .expect("recorded");
    (local, writer, clock)
}

fn body_reads(local: &Local) -> usize {
    let store = local.home.join(STORE);
    local
        .platform
        .operations()
        .into_iter()
        .filter(|operation| {
            matches!(operation, team_platform::fake::Operation::Read { path } if path.starts_with(&store))
        })
        .count()
}

#[test]
fn the_list_reads_each_proposals_body_once_however_many_findings_it_holds() {
    let (local, mut writer, clock) = recorded(&[opened("T7", "proj"), reviewed("T7", &[3, 5])]);
    let before = body_reads(&local);
    let Changed::Listed(listed) =
        findings::changed(local.platform.as_ref(), &mut writer, Change::List, &clock)
            .expect("listed")
    else {
        panic!("another answer");
    };
    assert_eq!(listed.len(), 2);
    assert!(
        listed
            .iter()
            .all(|found| found.head.as_deref() == Some(&HEAD[..8])),
        "each finding is noted from the body"
    );
    assert_eq!(body_reads(&local) - before, 1);
}

#[test]
fn a_looks_list_and_its_plan_each_read_a_body_once_however_many_notes_it_holds() {
    let (local, mut writer, clock) = recorded(&[
        opened("T7", "proj"),
        reviewed("T7", &[3, 5]),
        json!({"ts": AT, "task": "T7", "event": "closed", "worktree": "/w/T7"}),
        opened("T9", "proj"),
    ]);
    let before = body_reads(&local);
    let look = Change::Look {
        project: "proj".to_owned(),
        list: true,
    };
    let Changed::Looked {
        list: Some(list), ..
    } = findings::changed(local.platform.as_ref(), &mut writer, look, &clock).expect("listed")
    else {
        panic!("another answer");
    };
    assert_eq!(body_reads(&local) - before, 1, "{list}");

    let request = FindingsApplyRequest {
        project: "proj".to_owned(),
        task: "T9".to_owned(),
        rows: format!(
            "T7/{AT}/3\tpatch\tone\t-\t-\tit still stands\n\
             T7/{AT}/5\tdrop\t-\t-\tharmless\tbin/a:3 reads well\n"
        ),
        list,
        causes: "one\tS\tsmall\t3\t-\tmake one right\n".to_owned(),
        bodies: [("one".to_owned(), "Make one right.\n".to_owned())].into(),
    };
    let before = body_reads(&local);
    let Changed::Planned(plan) = findings::changed(
        local.platform.as_ref(),
        &mut writer,
        Change::Apply(Box::new(request)),
        &clock,
    )
    .expect("planned") else {
        panic!("another answer");
    };
    assert!(
        matches!(plan.steps.as_slice(), [FindingsApplyStep::Propose(_)]),
        "{:?}",
        plan.steps
    );
    assert!(plan.report.contains("(harmless)"), "{}", plan.report);
    assert_eq!(body_reads(&local) - before, 1);
}

struct Looked {
    served: Served,
    request: FindingsApplyRequest,
    _home: Home,
}

fn looked() -> Looked {
    let home = Home::new(&[
        opened("T7", "looked"),
        reviewed("T7", &[3, 5]),
        opened("T8", "looked"),
        reviewed("T8", &[3, 5]),
        json!({"ts": AT, "task": "T7", "event": "closed", "worktree": "/w/T7"}),
        json!({"ts": AT, "task": "T8", "event": "closed", "worktree": "/w/T8"}),
        opened("T9", "looked"),
    ])
    .held();
    common::write_registry(&home.records(), &[("looked", "notes_look = true\n")]);
    let served = home.serve();
    for task in ["T7", "T8"] {
        served
            .client
            .findings_record(&recording(task, "looked"))
            .expect("recorded");
    }
    let list = served
        .client
        .findings_look(&FindingsLookQuery {
            project: "looked".to_owned(),
            list: true,
        })
        .expect("the list")
        .list
        .expect("its text");
    let notes: Vec<&str> = list
        .lines()
        .filter(|line| !line.starts_with('#'))
        .filter_map(|line| line.split('\t').next())
        .collect();
    assert_eq!(notes.len(), 4, "{list}");
    let rows = notes
        .iter()
        .zip(["one", "two", "one", "two"])
        .map(|(note, cause)| format!("{note}\tpatch\t{cause}\t-\t-\tit still stands\n"))
        .collect();
    let causes = "one\tS\tsmall\t3\t-\tmake one right\ntwo\tS\tsmall\t3\t-\tmake two right\n";
    let request = FindingsApplyRequest {
        project: "looked".to_owned(),
        task: "T9".to_owned(),
        list,
        rows,
        causes: causes.to_owned(),
        bodies: ["one", "two"]
            .map(|cause| (cause.to_owned(), format!("Make {cause} right.\n")))
            .into(),
    };
    Looked {
        served,
        request,
        _home: home,
    }
}

fn send(client: &Client, step: &FindingsApplyStep) {
    match step {
        FindingsApplyStep::Propose(request) => client.queue_propose(request).map(drop),
        FindingsApplyStep::Triage(request) => client.findings_triage(request).map(drop),
        FindingsApplyStep::Amend(request) => client.queue_amend(request).map(drop),
        FindingsApplyStep::Approve(request) => client.queue_approve(request).map(drop),
        FindingsApplyStep::Drop(request) => client.queue_drop(request).map(drop),
    }
    .expect("the step is taken");
}

fn send_proposals(looked: &Looked) {
    let planned = looked
        .served
        .client
        .findings_apply(&looked.request)
        .expect("planned");
    assert_eq!(planned.steps.len(), 2, "{:?}", planned.steps);
    for step in &planned.steps {
        assert!(matches!(step, FindingsApplyStep::Propose(_)), "{step:?}");
        send(&looked.served.client, step);
    }
}

fn apply_whole(looked: &Looked) -> FindingsApplyAnswer {
    for _round in 0..5 {
        let planned = looked
            .served
            .client
            .findings_apply(&looked.request)
            .expect("planned");
        if planned.steps.is_empty() {
            return planned;
        }
        for step in &planned.steps {
            send(&looked.served.client, step);
        }
    }
    panic!("the apply did not end")
}

fn look_proposals(looked: &Looked) -> Vec<(String, String, String, String)> {
    let mut proposals: Vec<(String, String, String, String)> = looked
        .served
        .client
        .queue()
        .expect("the queue")
        .items
        .into_iter()
        .filter(|item| item.proposal.starts_with("looked-notes-"))
        .map(|item| (item.proposal, item.state, item.readiness, item.body))
        .collect();
    proposals.sort();
    proposals
}

fn note_fates(looked: &Looked) -> Vec<(String, Option<String>, Option<String>)> {
    looked
        .served
        .client
        .findings_list()
        .expect("the findings")
        .findings
        .into_iter()
        .map(|finding| (finding.finding, finding.fate, finding.proposal))
        .collect()
}

#[test]
fn an_apply_stopped_after_its_proposals_or_half_its_fates_readies_no_cause_and_reruns_to_the_same_end()
 {
    let unbroken = looked();
    let ended = apply_whole(&unbroken);
    assert_eq!(ended.left, Vec::<String>::new());
    assert!(
        look_proposals(&unbroken)
            .iter()
            .all(|(_, state, readiness, _)| state == "approved" && readiness == "ready"),
        "{:?}",
        look_proposals(&unbroken)
    );

    for fates_sent in [0, 2] {
        let stopped = looked();
        send_proposals(&stopped);
        if fates_sent > 0 {
            let fates = stopped
                .served
                .client
                .findings_apply(&stopped.request)
                .expect("planned");
            for step in fates.steps.iter().take(fates_sent) {
                assert!(matches!(step, FindingsApplyStep::Triage(_)), "{step:?}");
                send(&stopped.served.client, step);
            }
        }
        let fated = note_fates(&stopped)
            .iter()
            .filter(|(_, fate, _)| fate.is_some())
            .count();
        assert_eq!(fated, fates_sent);
        let half_done = look_proposals(&stopped);
        assert_eq!(half_done.len(), 2);
        assert!(
            half_done
                .iter()
                .all(|(_, state, readiness, _)| state == "proposed" && readiness != "ready"),
            "{half_done:?}"
        );

        assert_eq!(apply_whole(&stopped), ended);
        assert_eq!(look_proposals(&stopped), look_proposals(&unbroken));
        assert_eq!(note_fates(&stopped), note_fates(&unbroken));
    }
}

#[test]
fn a_note_given_another_fate_between_the_proposals_and_the_fates_is_left_out_of_the_approved_body()
{
    let stopped = looked();
    send_proposals(&stopped);
    let other = note_fates(&stopped)
        .into_iter()
        .map(|(finding, _, _)| finding)
        .find(|finding| finding.starts_with("T7/") && finding.ends_with("/3"))
        .expect("T7's note 3");
    stopped
        .served
        .client
        .findings_triage(&FindingsTriageRequest {
            finding: other.clone(),
            fate: FindingsFate::Drop,
            proposal: None,
            pattern: None,
        })
        .expect("dropped by hand");

    let ended = apply_whole(&stopped);
    assert_eq!(
        ended.left,
        [format!("left: {other}: drop looked-t7-review-notes")]
    );
    let proposals = look_proposals(&stopped);
    assert!(
        proposals
            .iter()
            .all(|(_, state, _, body)| state == "approved" && !body.contains(&other)),
        "{proposals:?}"
    );
}
