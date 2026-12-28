#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::json;
use team_api::client::Client;
use team_api::wire::{ConsultRecordRequest, DeciderPacketRequest};
use team_core::ledger::ledger_path;
use tempfile::TempDir;

const WAIT: Duration = Duration::from_secs(20);
const CHOOSE: &str = "Mode: choose\nTask: T830\nQuestion: Which store holds the records?\nOptions:\nA. The team home\nB. The code checkout\n\nEvidence:\nE1. \"records live in the team home\" - CLAUDE.md\n";
const CHOOSE_VERDICT: &str = "```verdict\nranking: A, B\nmargin: clear\nreason: the first is simpler\nweakest: one quote\n```\n";
const ONE_QUESTION: &str = "Which log is kept?\n\nA. The daily log\nB. The weekly log\n";
const ONE_PACKET: &str = "Mode: classify\nTask: T830\nProject: proj\nQuestion id: question-1\n\n--- question a711f39e83dd ---\nWhich log is kept?\n\nA. The daily log\nB. The weekly log\n--- end of question a711f39e83dd ---\n\n--- judge's packet 140bedbf9c3f ---\nnone\n--- end of judge's packet 140bedbf9c3f ---\n";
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
    fs::write(&claude, "#!/bin/sh\nprintf '%s\\n' '[]'\n").expect("the stub");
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
    fs::write(ledger_path(&records), format!("{opened}\n")).expect("the ledger");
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
    Served {
        service,
        client,
        root,
        _removed_on_drop: directory,
    }
}

impl Served {
    fn consult(&self) -> String {
        let request = ConsultRecordRequest {
            packet: Some(CHOOSE.to_owned()),
            verdict: Some(CHOOSE_VERDICT.to_owned()),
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
