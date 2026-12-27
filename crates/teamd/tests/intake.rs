#![cfg(test)]

mod common;

use std::fs;
use std::io::{Read, Write};
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Barrier};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, REPORT_WAIT};
use team_model::error::Class;
use team_model::report::Report;
use tempfile::TempDir;

const START_WAIT: Duration = Duration::from_secs(20);
const END_WAIT: Duration = Duration::from_secs(20);
const FACTS_WAIT: Duration = Duration::from_secs(60);
const SHORT: Duration = Duration::from_secs(2);
const REVIEWER: (&str, &str, &str) = (
    "aaaa1111",
    "T1-reviewer",
    "aaaa1111-0000-4000-8000-000000000000",
);
const T1_BUILDER: (&str, &str, &str) = (
    "bbbb2222",
    "T1-builder-01",
    "bbbb2222-0000-4000-8000-000000000000",
);
const T2_BUILDER: (&str, &str, &str) = (
    "cccc3333",
    "T2-builder-01",
    "cccc3333-0000-4000-8000-000000000000",
);
const HEAD: &str = "0123456789abcdef0123456789abcdef01234567";
const VERDICT_ID: &str = "20261202T213300Z-0a1b2c";
const PAUSED_ID: &str = "20261202T213301Z-0d0d0d";
const SENDER: &str = "a_report_sender_in_a_process_of_its_own";

struct Home {
    root: PathBuf,
    _dir: TempDir,
}

impl Home {
    fn new() -> Home {
        let dir = common::home();
        let root = dir.path().to_path_buf();
        let home = Home { root, _dir: dir };
        fs::create_dir_all(home.records().join("projects/proj")).expect("the team home");
        fs::create_dir_all(common::xdg_runtime_dir(&home.root)).expect("the runtime directory");
        fs::create_dir_all(home.bin()).expect("the stub directory");
        fs::write(home.records().join("projects.toml"), PROJECTS).expect("the registry");
        fs::write(home.records().join("ledger.jsonl"), home.ledger_lines()).expect("the ledger");
        home.list(&[]);
        stub(
            &home.bin().join("claude"),
            &format!(
                "printf 'listed\\n' >> '{}'\ncat '{}'\n",
                home.root.join("listings").display(),
                home.root.join("listing.json").display()
            ),
        );
        home.serve_facts_that_wait();
        home
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn bin(&self) -> PathBuf {
        self.root.join("bin")
    }

    fn served(&self) -> PathBuf {
        self.root.join("served")
    }

    fn started(&self) -> PathBuf {
        self.root.join("facts-started")
    }

    fn go(&self) -> PathBuf {
        self.root.join("facts-go")
    }

    fn ledger_lines(&self) -> String {
        let worktree = |task: &str| self.root.join("work").join(task);
        let opened = |task: &str| {
            json!({
                "ts": "2026-12-01T00:00:00Z", "task": task, "event": "opened", "project": "proj",
                "path": "feature", "type": "feat", "title": "X", "branch": format!("feat/{task}-x"),
                "base": "dev", "base_sha": "0123456", "worktree": worktree(task).to_string_lossy(),
            })
        };
        let launch = |task: &str, role: &str, session: &str, ticket: Option<&str>| {
            let mut line = json!({
                "ts": "2026-12-01T00:01:00Z", "task": task, "event": "launch", "role": role,
                "session": session, "toolkits": [], "worktree": worktree(task).to_string_lossy(),
            });
            if role == "reviewer" {
                line["project"] = Value::from("proj");
            }
            if let Some(ticket) = ticket {
                line["ticket"] = Value::from(ticket);
                line["brief"] = Value::from(format!("brief-build-{ticket}"));
            }
            line
        };
        [
            opened("T1"),
            launch("T1", "builder", T1_BUILDER.0, Some("01")),
            launch("T1", "reviewer", REVIEWER.0, None),
            opened("T2"),
            launch("T2", "builder", T2_BUILDER.0, Some("01")),
        ]
        .iter()
        .map(|line| format!("{line}\n"))
        .collect()
    }

    fn list(&self, sessions: &[((&str, &str, &str), u32)]) {
        let listed: Vec<Value> = sessions
            .iter()
            .map(|((id, name, session_id), pid)| {
                json!({"id": id, "name": name, "state": "working", "sessionId": session_id, "pid": pid})
            })
            .collect();
        let path = self.root.join("listing.json");
        let next = self.root.join("listing.json.next");
        fs::write(&next, Value::from(listed).to_string()).expect("the listing");
        fs::rename(next, path).expect("the listing in place");
    }

    fn serve_facts_that_wait(&self) {
        let built = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../..")
            .canonicalize()
            .expect("the checkout teamd was built in")
            .join("bin");
        let served = self.served().join("bin");
        mirror(&built, &served, "lib");
        mirror(&built.join("lib"), &served.join("lib"), "review-app");
        fs::write(served.join("lib/review-app"), "id=7\nslug=a-reviewer\n")
            .expect("the reviewer App on");
        let real = Command::new("sh")
            .args(["-c", "command -v git"])
            .output()
            .expect("sh finds git");
        let real = String::from_utf8(real.stdout).expect("git's path");
        stub(
            &self.bin().join("git"),
            &format!(
                "case \"$*\" in\n*--git-common-dir*)\nprintf '%s\\n' \"$PWD\" >> '{started}'\nwhile [ ! -e '{go}' ]; do sleep 0.05; done;;\nesac\nexec '{real}' \"$@\"\n",
                started = self.started().display(),
                go = self.go().display(),
                real = real.trim(),
            ),
        );
    }

    fn serve(&self) -> (Child, Client) {
        let mut service = Command::new(env!("CARGO_BIN_EXE_teamd"))
            .args(["serve", "--no-inbox", "--idle-exit", "60", "--code"])
            .arg(self.served())
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .env(
                "PATH",
                format!(
                    "{}:{}",
                    self.bin().display(),
                    std::env::var("PATH").expect("the tests' PATH")
                ),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .expect("teamd serve starts");
        let started = Instant::now();
        loop {
            match Client::connect(&common::runtime_dir(&self.root), &self.records()) {
                Ok(client) => return (service, client),
                Err(error) => {
                    if let Some(status) = service.try_wait().expect("the service's state") {
                        panic!("teamd serve ended with {status} before answering");
                    }
                    assert!(
                        started.elapsed() < START_WAIT,
                        "teamd serve did not answer: {error}"
                    );
                    thread::sleep(Duration::from_millis(20));
                }
            }
        }
    }

    fn send_apart(&self, answer: &str) -> Child {
        Command::new(std::env::current_exe().expect("the test binary"))
            .args([SENDER, "--exact", "--ignored", "--nocapture"])
            .env("INTAKE_RUNTIME", common::runtime_dir(&self.root))
            .env("INTAKE_RECORDS", self.records())
            .env("INTAKE_ANSWER", self.root.join(answer))
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .expect("the sender starts")
    }

    fn release(child: &mut Child, report: &Report) {
        let mut stdin = child.stdin.take().expect("the sender's input");
        stdin
            .write_all(
                serde_json::to_string(report)
                    .expect("the report as JSON")
                    .as_bytes(),
            )
            .expect("the report reaches the sender");
    }

    fn answer(&self, name: &str, child: &mut Child) -> Value {
        let path = self.root.join(name);
        let started = Instant::now();
        loop {
            if let Ok(text) = fs::read_to_string(&path) {
                let status = child.wait().expect("the sender ends");
                assert!(status.success(), "the sender failed: {status}");
                return serde_json::from_str(&text).expect("the sender's answer");
            }
            assert!(
                started.elapsed() < FACTS_WAIT,
                "the sender got no answer from teamd"
            );
            thread::sleep(Duration::from_millis(20));
        }
    }

    fn wait_for_facts(&self) {
        let started = Instant::now();
        while fs::read_to_string(self.started())
            .unwrap_or_default()
            .is_empty()
        {
            assert!(
                started.elapsed() < START_WAIT,
                "the reviewer's facts never reached the git stub"
            );
            thread::sleep(Duration::from_millis(20));
        }
    }

    fn ledger(&self) -> String {
        fs::read_to_string(self.records().join("ledger.jsonl")).expect("the ledger")
    }

    fn reported_lines(&self) -> Vec<String> {
        self.ledger()
            .lines()
            .filter_map(|line| serde_json::from_str::<Value>(line).ok())
            .filter_map(|line| line["report_id"].as_str().map(str::to_owned))
            .collect()
    }
}

const PROJECTS: &str = concat!(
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
);

fn mirror(from: &Path, to: &Path, kept: &str) {
    fs::create_dir_all(to).expect("the mirrored directory");
    for entry in fs::read_dir(from).expect("the built directory") {
        let name = entry.expect("an entry").file_name();
        if name != kept {
            symlink(from.join(&name), to.join(&name)).expect("a mirrored entry");
        }
    }
}

fn stub(path: &Path, script: &str) {
    fs::write(
        path,
        format!("#!/bin/sh\n[ \"$1\" = probe ] && exit 0\n{script}"),
    )
    .expect("the stub");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("its mode");
    for _ in 0..500 {
        match Command::new(path).arg("probe").status() {
            Err(error) if error.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            status => {
                assert!(
                    status.expect("the stub starts").success(),
                    "{} probes",
                    path.display()
                );
                return;
            }
        }
    }
    panic!("{} stayed open for writing", path.display());
}

fn verdict() -> Report {
    serde_json::from_value(json!({
        "id": VERDICT_ID,
        "task": "T1",
        "session": REVIEWER.1,
        "session_id": REVIEWER.2,
        "kind": "verdict",
        "fields": {
            "verdict": "pass",
            "target": HEAD,
            "findings": {
                "blocking": 0, "correctness": 0, "security": 0, "real-data": 0,
                "note-change": 0, "note-before": 0,
            },
            "guarded": [],
        },
        "at": "2026-12-02T21:33:00Z",
    }))
    .expect("a verdict report")
}

fn paused(task: &str, (_, session, session_id): (&str, &str, &str)) -> Report {
    serde_json::from_value(json!({
        "id": PAUSED_ID,
        "task": task,
        "session": session,
        "session_id": session_id,
        "kind": "paused",
        "fields": {"why": "waiting on Daniel's word"},
        "at": "2026-12-02T21:33:01Z",
    }))
    .expect("a paused report")
}

fn outcome(answer: &Value) -> &str {
    answer["outcome"].as_str().unwrap_or_default()
}

fn terminate(service: &mut Child) {
    let status = Command::new("kill")
        .args(["-TERM", &service.id().to_string()])
        .status()
        .expect("kill runs");
    assert!(status.success());
    let started = Instant::now();
    loop {
        if let Some(status) = service.try_wait().expect("the service's state") {
            assert_eq!(status.code(), Some(0), "teamd serve ended with {status}");
            return;
        }
        assert!(started.elapsed() < END_WAIT, "teamd serve did not end");
        thread::sleep(Duration::from_millis(20));
    }
}

fn reviewer_holds_t1(home: &Home, builder: (&str, &str, &str)) -> Child {
    let report = verdict();
    let mut reviewer = home.send_apart("verdict-answer");
    home.list(&[(builder, std::process::id()), (REVIEWER, reviewer.id())]);
    Home::release(&mut reviewer, &report);
    home.wait_for_facts();
    reviewer
}

#[test]
#[ignore = "the other tests run it as a report's sender in a process of its own"]
fn a_report_sender_in_a_process_of_its_own() {
    let (Some(runtime), Some(records), Some(answer)) = (
        std::env::var_os("INTAKE_RUNTIME"),
        std::env::var_os("INTAKE_RECORDS"),
        std::env::var_os("INTAKE_ANSWER"),
    ) else {
        return;
    };
    let mut text = String::new();
    std::io::stdin()
        .read_to_string(&mut text)
        .expect("the report on input");
    let report: Report = serde_json::from_str(&text).expect("a report");
    let client = Client::connect(Path::new(&runtime), Path::new(&records)).expect("teamd answers");
    let answered = match client.report(&report, REPORT_WAIT) {
        Ok(verdict) => serde_json::to_value(&verdict).expect("the verdict as JSON"),
        Err(error) => json!({"error": error.to_string()}),
    };
    let answer = PathBuf::from(answer);
    let next = answer.with_extension("next");
    fs::write(&next, answered.to_string()).expect("the answer");
    fs::rename(next, answer).expect("the answer in place");
}

#[test]
fn a_verdict_whose_reviewers_facts_are_refused_is_refused_in_their_words_and_logs_nothing() {
    let home = Home::new();
    let app = home.served().join("bin").join("lib/review-app");
    fs::write(&app, "id=7\n").expect("a reviewer App half set up");
    fs::write(home.go(), "").expect("T1's facts may be read");
    let (mut service, _client) = home.serve();
    let mut reviewer = home.send_apart("verdict-answer");
    home.list(&[(REVIEWER, reviewer.id())]);
    let before = home.ledger();
    Home::release(&mut reviewer, &verdict());

    let judged = home.answer("verdict-answer", &mut reviewer);
    assert_eq!(outcome(&judged), "refused", "{judged}");
    assert_eq!(
        judged["problems"],
        json!([format!(
            "the reviewer's facts on T1 do not read: {} is not one id=<n> line and one slug=<s> line",
            app.display()
        )]),
        "{judged}"
    );
    assert_eq!(home.ledger(), before);
    terminate(&mut service);
}

#[test]
fn a_report_of_one_task_is_answered_while_another_tasks_facts_are_still_read() {
    let home = Home::new();
    home.list(&[(T2_BUILDER, std::process::id())]);
    let (mut service, client) = home.serve();
    let mut reviewer = reviewer_holds_t1(&home, T2_BUILDER);

    let answered = client
        .report(&paused("T2", T2_BUILDER), Duration::from_secs(10))
        .expect("T2's report is answered while T1's facts are read");
    let answered = serde_json::to_value(&answered).expect("the verdict");
    assert_eq!(outcome(&answered), "recorded", "{answered}");
    assert!(!home.go().exists());

    fs::write(home.go(), "").expect("T1's facts may be read");
    let judged = home.answer("verdict-answer", &mut reviewer);
    assert_eq!(outcome(&judged), "recorded", "{judged}");
    assert_eq!(home.reported_lines(), [PAUSED_ID, VERDICT_ID]);
    terminate(&mut service);
}

#[test]
fn two_reports_of_one_task_sent_at_once_are_logged_one_whole_after_the_other() {
    let home = Home::new();
    home.list(&[(T1_BUILDER, std::process::id())]);
    let (mut service, client) = home.serve();
    let mut reviewer = reviewer_holds_t1(&home, T1_BUILDER);

    let report = paused("T1", T1_BUILDER);
    let waited = client
        .report(&report, SHORT)
        .expect_err("a report of T1 waits while T1's verdict is judged");
    assert_eq!(waited.class(), Class::Unavailable, "{waited}");
    assert!(home.reported_lines().is_empty());

    fs::write(home.go(), "").expect("T1's facts may be read");
    let judged = home.answer("verdict-answer", &mut reviewer);
    assert_eq!(outcome(&judged), "recorded", "{judged}");
    let answered = client
        .report(&report, REPORT_WAIT)
        .expect("T1's report once its verdict is logged");
    let answered = serde_json::to_value(&answered).expect("the verdict");
    assert_eq!(outcome(&answered), "recorded", "{answered}");
    assert_eq!(home.reported_lines(), [VERDICT_ID, PAUSED_ID]);
    terminate(&mut service);
}

#[test]
fn one_report_sent_twice_at_once_is_logged_once_and_both_senders_get_its_answer() {
    let home = Home::new();
    home.list(&[(T1_BUILDER, std::process::id())]);
    let (mut service, _client) = home.serve();
    let report = paused("T1", T1_BUILDER);
    let together = Arc::new(Barrier::new(2));
    let senders: Vec<_> = (0..2)
        .map(|_| {
            let (runtime, records) = (common::runtime_dir(&home.root), home.records());
            let (report, together) = (report.clone(), Arc::clone(&together));
            thread::spawn(move || {
                let client = Client::connect(&runtime, &records).expect("teamd answers");
                together.wait();
                let verdict = client.report(&report, REPORT_WAIT).expect("the verdict");
                serde_json::to_value(&verdict).expect("the verdict as JSON")
            })
        })
        .collect();
    let answers: Vec<Value> = senders
        .into_iter()
        .map(|sender| sender.join().expect("the sender"))
        .collect();
    assert_eq!(outcome(&answers[0]), "recorded", "{}", answers[0]);
    assert_eq!(answers[0], answers[1]);
    assert_eq!(home.reported_lines(), [PAUSED_ID]);
    terminate(&mut service);
}
