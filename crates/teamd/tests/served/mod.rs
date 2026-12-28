#![allow(dead_code, reason = "each test file uses its own part of this module")]

use std::fs;
use std::io::Read;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, Events};
use team_api::wire::{DoorJob, DoorJobResult, StreamFrame};
use team_clock::{Clock, SystemClock};
use team_model::chain;
use team_model::lease::{Anchor, Lease, PROBE, Probe, RECORD, State};
use team_model::upcast::CURRENT_VERSION;
use tempfile::TempDir;

use crate::common;

pub const START_WAIT: Duration = Duration::from_secs(20);
pub const END_WAIT: Duration = Duration::from_secs(20);
pub const MACHINE: &str = "box-1";

pub struct Home {
    pub root: PathBuf,
    pub token: String,
    _removed_on_drop: TempDir,
}

impl Home {
    pub fn with(lines: &[&str]) -> Home {
        let directory = common::home();
        let root = directory.path().to_path_buf();
        for made in [
            root.join("records/projects/proj"),
            root.join(".config/agent-team"),
            root.join(".local/state/agent-team"),
            root.join("bin"),
            common::xdg_runtime_dir(&root),
        ] {
            fs::create_dir_all(made).expect("a directory of the home");
        }
        let mut home = Home {
            root,
            token: String::new(),
            _removed_on_drop: directory,
        };
        home.write_config();
        for line in lines {
            home.append_outside(line);
        }
        let made = home
            .command(&["door", "token", "--door", "discord"])
            .output()
            .expect("teamd door token runs");
        assert!(
            made.status.success(),
            "{}",
            String::from_utf8_lossy(&made.stderr)
        );
        home.token = fs::read_to_string(home.state().join("doors/discord.token"))
            .expect("the token")
            .trim()
            .to_owned();
        home
    }

    fn write_config(&self) {
        let details = self.root.join(".config/agent-team/owner-details.json");
        fs::write(
            &details,
            r#"{"schema": "team-owner-details/1", "details": []}"#,
        )
        .expect("the owner's details");
        fs::set_permissions(&details, fs::Permissions::from_mode(0o600)).expect("their mode");
        fs::write(
            self.root.join(".config/agent-team/machine"),
            format!("{MACHINE}\n"),
        )
        .expect("the machine");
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
        self.probe(None);
        let claude = self.root.join("bin/claude");
        fs::write(&claude, "#!/bin/sh\nprintf '[]\\n'\n").expect("the stub claude");
        fs::set_permissions(&claude, fs::Permissions::from_mode(0o755)).expect("its mode");
    }

    fn probe(&self, lease: Option<Lease>) {
        fs::write(
            self.state().join(PROBE),
            serde_json::to_vec(&Probe {
                checked_at: format!("{:.0}", SystemClock.now()),
                reachable: true,
                tip: None,
                lease,
                unchanged_seconds: 0,
            })
            .expect("the probe's bytes"),
        )
        .expect("the probe");
    }

    pub fn hold_lease(&self) {
        fs::write(
            self.state().join(RECORD),
            json!({
                "commit": "c1", "holder": MACHINE, "epoch": 3, "state": State::Held,
                "taken_at": "2026-12-01T09:00:00Z", "written_at": "2026-12-01T09:00:00Z",
            })
            .to_string(),
        )
        .expect("the lease record");
        self.probe(Some(Lease {
            holder: Some(MACHINE.to_owned()),
            epoch: 3,
            state: State::Held,
            anchor: Some(Anchor::unanchored()),
            ..Lease::released()
        }));
    }

    pub fn fence(&self, since: &str) {
        fs::write(
            self.state().join("fenced"),
            json!({"since": since, "holder": "box-2", "epoch": 4}).to_string(),
        )
        .expect("the fence");
    }

    pub fn state(&self) -> PathBuf {
        self.root.join(".local/state/agent-team")
    }

    pub fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    pub fn ledger(&self) -> PathBuf {
        self.records().join("ledger.jsonl")
    }

    pub fn text(&self) -> String {
        fs::read_to_string(self.ledger()).unwrap_or_default()
    }

    pub fn lines(&self) -> Vec<Value> {
        self.text()
            .lines()
            .map(|line| serde_json::from_str(line).expect("a ledger line"))
            .collect()
    }

    pub fn events(&self, named: &str) -> Vec<Value> {
        self.lines()
            .into_iter()
            .filter(|line| line["event"] == json!(named))
            .collect()
    }

    pub fn effects(&self) -> Vec<Value> {
        self.lines()
            .into_iter()
            .filter(|line| {
                line["event"]
                    .as_str()
                    .is_some_and(|event| event.starts_with("effect-"))
            })
            .collect()
    }

    pub fn log(&self) -> String {
        let directory = self.state().join("teamd");
        let mut text = String::new();
        for entry in fs::read_dir(&directory).expect("the log directory") {
            let path = entry.expect("a log file").path();
            text.push_str(&fs::read_to_string(&path).expect("the log reads"));
        }
        text
    }

    pub fn append_outside(&self, event: &str) {
        let mut object: serde_json::Map<String, Value> =
            serde_json::from_str(event).expect("an event");
        object.insert("writer".to_owned(), Value::from("team-log"));
        object.insert("v".to_owned(), Value::from(CURRENT_VERSION));
        object.insert(
            "prev".to_owned(),
            Value::from(chain::prev(self.text().as_bytes())),
        );
        let mut text = self.text();
        text.push_str(&Value::Object(object).to_string());
        text.push('\n');
        fs::write(self.ledger(), text).expect("the outside line is written");
    }

    pub fn agent_runtime(&self) -> PathBuf {
        common::runtime_dir(&self.root)
    }

    pub fn command(&self, arguments: &[&str]) -> Command {
        let bin = self.root.join("bin");
        let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
        command
            .args(arguments)
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .envs(common::team_cli_env())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .env("TMPDIR", common::xdg_runtime_dir(&self.root))
            .env("TEAM_PATH_FIRST", &bin)
            .env(
                "PATH",
                format!(
                    "{}:{}",
                    bin.display(),
                    std::env::var("PATH").expect("the tests' PATH")
                ),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        command
    }

    pub fn serve(&self) -> Service {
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
        let mut service = Service(Some(child));
        let started = Instant::now();
        loop {
            if Client::connect(&self.agent_runtime(), &self.records()).is_ok() {
                return service;
            }
            if let Some(status) = service.child().try_wait().expect("the service's state") {
                panic!(
                    "teamd serve ended with {status} before answering: {}",
                    service.stderr()
                );
            }
            assert!(started.elapsed() < START_WAIT, "teamd serve did not answer");
            thread::sleep(Duration::from_millis(20));
        }
    }

    pub fn client(&self) -> Client {
        Client::connect(&self.agent_runtime(), &self.records()).expect("teamd answers")
    }

    pub fn door(&self) -> (Client, Events) {
        let door = Client::connect_as_door(&self.agent_runtime(), &self.records(), &self.token)
            .expect("the door");
        let events = door.events(None).expect("the door's stream");
        (door, events)
    }
}

pub struct Service(Option<Child>);

impl Service {
    pub fn child(&mut self) -> &mut Child {
        self.0.as_mut().expect("the service")
    }

    pub fn signal(&mut self, name: &str) {
        let status = Command::new("kill")
            .args([&format!("-{name}"), &self.child().id().to_string()])
            .status()
            .expect("kill runs");
        assert!(status.success());
    }

    pub fn ended(&mut self) -> Option<ExitStatus> {
        self.child().try_wait().expect("the service's state")
    }

    pub fn wait(&mut self, limit: Duration) -> ExitStatus {
        let started = Instant::now();
        loop {
            if let Some(status) = self.ended() {
                return status;
            }
            assert!(
                started.elapsed() < limit,
                "teamd serve did not end within {limit:?}: {}",
                self.stderr()
            );
            thread::sleep(Duration::from_millis(20));
        }
    }

    pub fn stderr(&mut self) -> String {
        if self.ended().is_none() {
            return String::from("(still running)");
        }
        let mut text = String::new();
        if let Some(mut stderr) = self.child().stderr.take() {
            let _read = stderr.read_to_string(&mut text);
        }
        text
    }

    pub fn stop(&mut self) -> ExitStatus {
        self.signal("TERM");
        self.wait(END_WAIT)
    }

    pub fn kill(&mut self) {
        let child = self.child();
        child.kill().expect("teamd is killed");
        child.wait().expect("teamd is reaped");
    }
}

impl Drop for Service {
    fn drop(&mut self) {
        if let Some(mut child) = self.0.take()
            && matches!(child.try_wait(), Ok(None))
        {
            let _ignored = child.kill();
            let _ignored = child.wait();
        }
    }
}

pub fn door_job(door: &Client, events: &mut Events) -> DoorJob {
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

pub fn answer(fields: &Value) -> DoorJobResult {
    DoorJobResult(fields.as_object().expect("an object").clone())
}

pub fn posted(id: &str) -> DoorJobResult {
    answer(&json!({"messages": [{"door": "discord", "id": id}]}))
}

pub fn until(limit: Duration, done: impl Fn() -> bool) -> bool {
    let started = Instant::now();
    while started.elapsed() < limit {
        if done() {
            return true;
        }
        thread::sleep(Duration::from_millis(20));
    }
    done()
}
