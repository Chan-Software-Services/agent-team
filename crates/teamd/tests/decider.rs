#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{
    ConsultRecordRequest, DeciderPacketRequest, DeciderScoreRequest, PreferenceProposeRequest,
};
use team_core::ledger::ledger_path;
use team_model::cases;
use team_model::decider;
use team_model::ids::{BodyHash, TaskId};
use tempfile::TempDir;

const WAIT: Duration = Duration::from_secs(20);
const CHOOSE: &str = "Mode: choose\nTask: T830\nQuestion: Which store holds the records?\nOptions:\nA. The team home\nB. The code checkout\n\nEvidence:\nE1. \"records live in the team home\" - CLAUDE.md\n";
const CHOOSE_VERDICT: &str = "```verdict\nranking: A, B\nmargin: clear\nreason: the first is simpler\nweakest: one quote\n```\n";
const ONE_QUESTION: &str = "Which log is kept?\n\nA. The daily log\nB. The weekly log\n";
const ONE_PACKET: &str = "Mode: classify\nTask: T830\nProject: proj\nQuestion id: question-1\n\n--- question a711f39e83dd ---\nWhich log is kept?\n\nA. The daily log\nB. The weekly log\n--- end of question a711f39e83dd ---\n\n--- judge's packet 140bedbf9c3f ---\nnone\n--- end of judge's packet 140bedbf9c3f ---\n";
const PREFERENCES: &str =
    "# Preferences\n\n## code\n- P3 [all] Keep one home for each setting. (2026-11-02, 1001)\n";
const SCORED_QUESTION: &str = "**Q1** - **Count**: Where does the count live?\n\nA. In the config file\nB. In the registry\n\nRecommended: B";
const SCORED_JUDGE: &str = "Mode: choose\nTask: T7\nQuestion: Count: Where does the count live?\nOptions:\nA. In the config file\nB. In the registry\n\nPreferences:\n- P3 [all] Keep one home for each setting. (2026-11-02, 1001)\n\nEvidence:\nE1. \"the engine reads the registry\" - docs/engine.md\n";
const CITED_JUDGE: &str = "\n\n--- judge's packet 8086d35e52da ---\nMode: choose\nTask: T830\nQuestion: Which store holds the records?\nOptions:\nA. The team home\nB. The code checkout\n\nEvidence:\nE1. \"records live in the team home\" - CLAUDE.md\n--- end of judge's packet 8086d35e52da ---\n";

struct Served {
    service: Child,
    client: Client,
    root: PathBuf,
    _removed_on_drop: TempDir,
}

impl Drop for Served {
    fn drop(&mut self) {
        let _ignored = self.service.kill();
        let _ignored = self.service.wait();
    }
}

fn serve() -> Served {
    serve_listing("[]", "")
}

fn serve_listing(sessions: &str, more: &str) -> Served {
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
    let claude = root.join("bin/claude");
    fs::write(&claude, format!("#!/bin/sh\nprintf '%s\\n' '{sessions}'\n")).expect("the stub");
    fs::set_permissions(&claude, fs::Permissions::from_mode(0o755)).expect("its mode");
    let records = root.join("records");
    common::write_registry(&records, &[("proj", "")]);
    let at = format!("{:.0}", team_clock::Timestamp::now());
    for (name, record) in [
        (
            "probe.json",
            json!({"checked_at": at, "reachable": true, "tip": null, "lease": null}),
        ),
        (
            "lease.json",
            json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": "held",
                "taken_at": at, "written_at": at}),
        ),
    ] {
        fs::write(
            root.join(".local/state/agent-team").join(name),
            record.to_string(),
        )
        .expect("the state file");
    }
    let opened = json!({"ts": "2026-11-01T00:00:00Z", "task": "T830", "event": "opened",
        "project": "proj", "path": "feature", "type": "feat", "title": "X",
        "branch": "feat/T830-x", "base": "dev", "base_sha": "0".repeat(40),
        "worktree": "/w/T830"});
    fs::write(ledger_path(&records), format!("{opened}\n{more}")).expect("the ledger");
    let path = std::env::var("PATH").expect("the tests' PATH");
    let service = Command::new(env!("CARGO_BIN_EXE_teamd"))
        .args(["serve", "--idle-exit", "60", "--no-heartbeat"])
        .args(["--no-lease-watch", "--no-inbox", "--code"])
        .arg(root.join("code"))
        .env_clear()
        .env("HOME", &root)
        .env("TEAM_HOME", &records)
        .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&root))
        .env("PATH", format!("{}:{path}", root.join("bin").display()))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("teamd serve starts");
    let started = Instant::now();
    let client = loop {
        match Client::connect(&common::runtime_dir(&root), &records) {
            Ok(client) => break client,
            Err(error) => {
                assert!(started.elapsed() < WAIT, "teamd does not answer: {error}");
                thread::sleep(Duration::from_millis(20));
            }
        }
    };
    while !records.join("preferences.md").is_file() {
        assert!(
            started.elapsed() < WAIT,
            "teamd writes no preferences.md at its start"
        );
        thread::sleep(Duration::from_millis(20));
    }
    Served {
        service,
        client,
        root,
        _removed_on_drop: directory,
    }
}

fn text(path: &Path) -> &str {
    path.to_str().expect("a path of the test")
}

impl Served {
    fn replay(&self, words: &[&str]) -> String {
        let cli = std::env::var_os("TEAM_CLI").expect("TEAM_CLI, the team binary under test");
        let ran = Command::new(cli)
            .args(["decider", "replay"])
            .args(words)
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.root.join("records"))
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .env("AGENT_TEAM_TASK", "T830")
            .output()
            .expect("the team binary runs");
        assert!(
            ran.status.success(),
            "{}",
            String::from_utf8_lossy(&ran.stderr)
        );
        String::from_utf8(ran.stdout).expect("its report")
    }

    fn consult(&self) -> String {
        self.record(CHOOSE, CHOOSE_VERDICT)
    }

    fn record(&self, packet: &str, verdict: &str) -> String {
        let request = ConsultRecordRequest {
            packet: Some(packet.to_owned()),
            verdict: Some(verdict.to_owned()),
            tools: Some(0),
            prompts: Some(1),
            model: Some("claude-opus-5-5".to_owned()),
            agent: Some("a1b2c3".to_owned()),
            session: "0a1b2c3d-4e5f-6789-abcd-ef0123456789".to_owned(),
            role: Some("coordinator".to_owned()),
            task: Some("T830".to_owned()),
        };
        let answer = self.client.consult_record(&request).expect("recorded");
        answer.reference.expect("its reference")
    }

    fn packet(&self, task: &str, text: &str, question: Option<u32>) -> Result<String, String> {
        let request = DeciderPacketRequest {
            task: task.to_owned(),
            id: "question-1".to_owned(),
            text: text.to_owned(),
            question,
        };
        self.client
            .decider_packet(&request)
            .map(|answer| answer.text)
            .map_err(|error| error.to_string())
    }
}

#[test]
fn the_packet_of_a_question_with_no_consult_holds_it_whole_and_none() {
    let served = serve();
    assert_eq!(
        served.packet("T830", ONE_QUESTION, None),
        Ok(ONE_PACKET.to_owned())
    );
}

#[test]
fn a_work_session_is_printed_the_packet_of_a_question() {
    let list = json!([{"id": "aaaa1111", "name": "T830-worker", "state": "working",
        "sessionId": "aaaa1111-0000-4000-8000-000000000000", "pid": std::process::id()}]);
    let launched = json!({"ts": "2026-11-01T00:01:00Z", "task": "T830", "event": "launch",
        "role": "builder", "session": "aaaa1111", "toolkits": [], "worktree": "/nowhere"});
    let served = serve_listing(&list.to_string(), &format!("{launched}\n"));
    let proposal = PreferenceProposeRequest {
        ask: "preferences-1".to_owned(),
        tables: None,
        again: true,
    };

    let refused = served
        .client
        .preference_propose(&proposal)
        .expect_err("a work session proposes no preference")
        .to_string();

    assert!(refused.contains("proposes no preference"), "{refused}");
    assert_eq!(
        served.packet("T830", ONE_QUESTION, None),
        Ok(ONE_PACKET.to_owned())
    );
}

#[test]
fn the_packet_of_a_question_is_the_same_whoever_raised_it() {
    let served = serve();
    let ledger = ledger_path(&served.root.join("records"));
    for role in ["builder", "planner"] {
        let raised = json!({"ts": "2026-11-01T00:01:00Z", "task": "T830", "event": "question",
            "role": role, "text": ONE_QUESTION});
        let held = fs::read_to_string(&ledger).expect("the ledger");
        fs::write(&ledger, format!("{held}{raised}\n")).expect("the raised question");
        assert_eq!(
            served.packet("T830", ONE_QUESTION, None),
            Ok(ONE_PACKET.to_owned()),
            "{role}"
        );
    }
}

#[test]
fn the_packet_of_one_question_of_a_round_holds_it_alone_and_the_consult_it_cites() {
    let served = serve();
    let reference = served.consult();
    let asked = format!(
        "**Q2** - **Store**: Which store holds the records?\nA. The team home\nB. The code checkout\nRecommended: A\nConsult: {reference} recommends A"
    );
    let round = format!("**Q1** - **Log**: Which log is kept?\nA. The daily log\n\n{asked}\n");
    let packet = served.packet("T830", &round, Some(2)).expect("a packet");
    assert!(
        packet.starts_with(
            "Mode: classify\nTask: T830\nProject: proj\nQuestion id: question-1.Q2\n\n--- question "
        ),
        "{packet}"
    );
    assert!(
        packet.contains(&format!("\n{asked}\n--- end of question ")),
        "{packet}"
    );
    assert!(!packet.contains("Which log"), "{packet}");
    assert!(packet.ends_with(CITED_JUDGE), "{packet}");

    fs::write(
        served.root.join("records/preferences.md"),
        "[[preference]]\ntopic = \"code\"\nprojects = [\"all\"]\ntext = \"Keep one store.\"\n",
    )
    .expect("a changed record");
    assert_eq!(served.packet("T830", &round, Some(2)), Ok(packet));
}

#[test]
fn the_packet_of_a_question_keeps_the_mark_of_a_permanent_entry_its_consult_quotes() {
    let served = serve();
    let quoted = "\nPreferences:\n- P4 [all] permanent: Ship no splash screen. (\"never a splash screen\", 2026-11-02, 1001)\n";
    let judged = CHOOSE.replace("\nEvidence:\n", &format!("{quoted}\nEvidence:\n"));
    let reference = served.record(&judged, CHOOSE_VERDICT);
    let asked = format!("{ONE_QUESTION}Consult: {reference} recommends A\n");
    let packet = served.packet("T830", &asked, None).expect("a packet");
    assert!(packet.contains(quoted), "{packet}");
}

#[test]
fn a_packet_is_refused_for_a_task_never_opened_and_a_question_the_file_lacks() {
    let served = serve();
    let round = "**Q1** - **Log**: Which log is kept?\n**Q2** - **Store**: Which store?\n";
    for (task, question, said) in [
        ("T999", Some(1), "T999 was never opened"),
        (
            "T830",
            None,
            "the file holds 2 questions: name one with --question",
        ),
        ("T830", Some(3), "the file holds no question Q3"),
    ] {
        let refused = served.packet(task, round, question).expect_err("no packet");
        assert!(refused.contains(said), "{refused}");
    }
}

fn case_file() -> String {
    json!({
        "id": "count",
        "ask": {"id": "question-1", "path": "feature", "script": false, "ops": false, "held": false},
        "task": "T7",
        "project": "proj",
        "asked": "2026-11-20T10:00:00Z",
        "question": SCORED_QUESTION,
        "recommended": "B",
        "answered": "2026-11-20T12:00:00Z",
        "daniel": "B",
        "must": "none",
        "undo": "later",
        "seen": false,
        "turned": false,
        "group": "none",
        "judge_packet": SCORED_JUDGE,
    })
    .to_string()
}

fn installed_consultant(served: &Served) -> String {
    let code = served.root.join("code");
    let agents = served.root.join(decider::INSTALLED_AGENTS);
    fs::create_dir_all(&agents).expect("the agents directory");
    let mut marks = Vec::new();
    for agent in [decider::CLASSIFIER, decider::CONSULTANT] {
        let text = format!(
            "---\nname: {agent}\n---\nversion: @VERSION@\nRead {}/bin.\n",
            code.display()
        );
        fs::write(agents.join(format!("{agent}.md")), &text).expect("the agent file");
        marks.push(decider::installed_mark(&text, &code.to_string_lossy()));
    }
    marks.pop().expect("the consultant's mark")
}

#[test]
fn a_score_is_worked_out_from_the_records_of_the_tests_task_and_logged() {
    let served = serve();
    let mark = installed_consultant(&served);
    let records = served.root.join("records");
    fs::write(records.join("preferences.md"), PREFERENCES).expect("the preferences");
    let file = case_file();
    let test = TaskId::new("T830").expect("a task");
    let judge = cases::read(&file, PREFERENCES).expect("the case")[0]
        .packets(&test)
        .judge;
    let verdict = format!(
        "```verdict\nranking: B, A\nmargin: clear\nreason: one home\nweakest: one quote\ndaniel: no\nreplaces: none\nversion: {mark}\n```\n"
    );
    served.record(&judge, &verdict);

    let report = served
        .client
        .decider_score(&DeciderScoreRequest {
            task: "T830".to_owned(),
            cases: file.clone(),
            tokens: None,
            against: None,
        })
        .expect("a score")
        .text;

    assert!(report.contains("\nbar: not shown: "), "{report}");
    let ledger = fs::read_to_string(ledger_path(&records)).expect("the ledger");
    let scored: Vec<Value> = ledger
        .lines()
        .map(|line| serde_json::from_str::<Value>(line).expect("a ledger line"))
        .filter(|line| line["event"] == "decider-scored")
        .collect();
    assert_eq!(scored.len(), 1, "{ledger}");
    assert_eq!(scored[0]["task"], "team");
    assert_eq!(scored[0]["test"], "T830");
    assert_eq!(scored[0]["bar"], "not shown");
    assert_eq!(scored[0]["cases"], 1);
    assert_eq!(
        scored[0]["case_file"],
        BodyHash::of(file.as_bytes()).to_string()
    );
    assert_eq!(
        scored[0]["models"],
        json!({"consultant": "claude-opus-5-5"})
    );
    let fingerprint = scored[0]["fingerprint"].as_str().expect("the fingerprint");
    assert!(
        report.contains(&format!("\nFingerprint: {fingerprint}\n")),
        "{report}"
    );
}

#[test]
fn a_score_of_a_task_never_opened_is_refused_and_logs_nothing() {
    let served = serve();
    installed_consultant(&served);
    let records = served.root.join("records");
    fs::write(records.join("preferences.md"), PREFERENCES).expect("the preferences");

    let refused = served
        .client
        .decider_score(&DeciderScoreRequest {
            task: "T999".to_owned(),
            cases: case_file(),
            tokens: None,
            against: None,
        })
        .expect_err("no score")
        .to_string();

    assert!(refused.contains("T999 was never opened"), "{refused}");
    let ledger = fs::read_to_string(ledger_path(&records)).expect("the ledger");
    assert!(!ledger.contains("decider-scored"), "{ledger}");
}

#[test]
fn replay_with_score_sends_the_three_files_to_teamd_and_prints_its_report() {
    let served = serve();
    let mark = installed_consultant(&served);
    let records = served.root.join("records");
    fs::write(records.join("preferences.md"), PREFERENCES).expect("the preferences");
    let test = TaskId::new("T830").expect("a task");
    let judge = cases::read(&case_file(), PREFERENCES).expect("the case")[0]
        .packets(&test)
        .judge;
    let verdict = format!(
        "```verdict\nranking: B, A\nmargin: clear\nreason: one home\nweakest: one quote\ndaniel: no\nreplaces: none\nversion: {mark}\n```\n"
    );
    served.record(&judge, &verdict);
    let cases = served.root.join("cases.jsonl");
    fs::write(&cases, case_file()).expect("the case file");

    let first = served.replay(&["--cases", text(&cases), "--score"]);

    assert!(first.contains("\nbar: not shown: "), "{first}");
    assert!(!first.contains("## Cases whose route changed"), "{first}");
    let earlier = served.root.join("earlier.md");
    fs::write(&earlier, &first).expect("the earlier score");
    let tokens = served.root.join("tokens");
    fs::write(&tokens, format!("{} 1200\n", BodyHash::of(b"no record"))).expect("the tokens");
    let second = served.replay(&[
        "--cases",
        text(&cases),
        "--score",
        "--against",
        text(&earlier),
        "--tokens",
        text(&tokens),
    ]);
    assert!(second.contains("## Cases whose route changed"), "{second}");
    assert!(
        second.contains(&BodyHash::of(b"no record").to_string()),
        "{second}"
    );
    let ledger = fs::read_to_string(ledger_path(&records)).expect("the ledger");
    assert_eq!(
        ledger.matches("\"event\":\"decider-scored\"").count(),
        2,
        "{ledger}"
    );
}
