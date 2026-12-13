#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::json;
use team_api::client::{Client, ClientError};
use team_api::wire::{AppendRequest, SessionsAnswer};
use team_model::error::Class;
use tempfile::TempDir;

const START_WAIT: Duration = Duration::from_secs(20);
const END_WAIT: Duration = Duration::from_secs(20);
const RUN_WAIT: Duration = Duration::from_secs(10);
const AT_ONCE: Duration = Duration::from_secs(5);
const WITHIN: Duration = Duration::from_secs(28);
const PAST_THE_LAST_READ: Duration = Duration::from_secs(11);
const ASKED_AFTER: [Duration; 3] = [
    Duration::ZERO,
    Duration::from_secs(11),
    Duration::from_secs(12),
];

struct Service(Child);

impl Drop for Service {
    fn drop(&mut self) {
        let _ignored = Command::new("kill")
            .args(["-TERM", &self.0.id().to_string()])
            .status();
        if !until(END_WAIT, || matches!(self.0.try_wait(), Ok(Some(_)))) {
            let _ignored = self.0.kill();
            let _ignored = self.0.wait();
        }
    }
}

struct Home {
    root: PathBuf,
    _removed_on_drop: TempDir,
}

impl Home {
    fn new() -> Home {
        let directory = common::home();
        let root = directory.path().to_path_buf();
        for made in [
            root.join("records"),
            root.join("bin"),
            common::xdg_runtime_dir(&root),
        ] {
            fs::create_dir_all(made).expect("a directory of the home");
        }
        Home {
            root,
            _removed_on_drop: directory,
        }
    }

    fn hang_claude(&self) {
        fs::write(self.root.join("hang"), "").expect("the stub hangs");
        let claude = self.root.join("bin/claude");
        let root = self.root.display();
        fs::write(
            &claude,
            format!(
                "#!/bin/sh\necho \"$$ $*\" >> '{root}/calls'\n\
                 [ -e '{root}/hang' ] && exec sleep 300\nprintf '[]\\n'\n"
            ),
        )
        .expect("the stub claude");
        fs::set_permissions(&claude, fs::Permissions::from_mode(0o755)).expect("its mode");
    }

    fn mend_claude(&self) {
        fs::remove_file(self.root.join("hang")).expect("the stub answers again");
    }

    fn calls(&self) -> Vec<(u32, String)> {
        fs::read_to_string(self.root.join("calls"))
            .unwrap_or_default()
            .lines()
            .map(|line| {
                let (pid, words) = line.split_once(' ').expect("a pid and the words");
                (pid.parse().expect("a pid"), words.to_owned())
            })
            .collect()
    }

    fn serve(&self) -> Service {
        Service(
            Command::new(env!("CARGO_BIN_EXE_teamd"))
                .args(["serve", "--no-inbox", "--idle-exit", "60"])
                .env_clear()
                .env("HOME", &self.root)
                .env("TEAM_HOME", self.root.join("records"))
                .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
                .env("TMPDIR", common::xdg_runtime_dir(&self.root))
                .env(
                    "PATH",
                    format!("{}:/usr/bin:/bin", self.root.join("bin").display()),
                )
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .expect("teamd serve starts"),
        )
    }
}

fn connect(root: &Path) -> Result<Client, ClientError> {
    Client::connect(&common::runtime_dir(root), &root.join("records"))
}

fn until(limit: Duration, done: impl FnMut() -> bool) -> bool {
    let mut done = done;
    let started = Instant::now();
    while !done() {
        if started.elapsed() > limit {
            return false;
        }
        thread::sleep(Duration::from_millis(20));
    }
    true
}

fn runs(pid: u32) -> bool {
    Command::new("kill")
        .args(["-0", &pid.to_string()])
        .stderr(Stdio::null())
        .status()
        .expect("kill runs")
        .success()
}

struct Asked {
    answer: Result<SessionsAnswer, ClientError>,
    waited: Duration,
}

fn ask(root: &Path) -> Asked {
    let started = Instant::now();
    let answer = connect(root).and_then(|client| client.sessions());
    Asked {
        answer,
        waited: started.elapsed(),
    }
}

#[test]
fn a_hung_session_list_ends_at_its_limit_for_every_caller_and_stops_nobody_else() {
    let home = Home::new();
    home.hang_claude();
    let _service = home.serve();
    assert!(
        until(START_WAIT, || connect(&home.root).is_ok()),
        "teamd serve did not answer"
    );

    let callers: Vec<_> = ASKED_AFTER
        .into_iter()
        .map(|after| {
            let root = home.root.clone();
            thread::spawn(move || {
                thread::sleep(after);
                ask(&root)
            })
        })
        .collect();
    assert!(
        until(RUN_WAIT, || !home.calls().is_empty()),
        "claude never ran"
    );
    let (listing, words) = home.calls().remove(0);
    assert_eq!(words, "agents --json");

    let other = Instant::now();
    let client = connect(&home.root).expect("hello is answered");
    client.status().expect("status is answered");
    client
        .append(&AppendRequest {
            writer: "team-run-approved".to_owned(),
            event: json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "ran", "id": "a1", "exit": 0}),
            wait_seconds: Some(5),
            key: None,
        })
        .expect("an append is answered");
    assert!(
        other.elapsed() < AT_ONCE,
        "they waited {:?}",
        other.elapsed()
    );
    assert!(
        runs(listing),
        "claude ended before the others were answered"
    );

    let mut ended = Instant::now();
    for (caller, after) in callers.into_iter().zip(ASKED_AFTER) {
        let Asked { answer, waited } = caller.join().expect("the caller's thread");
        ended = Instant::now();
        let error = answer.expect_err("claude hangs");
        assert_eq!(error.class(), Class::Unavailable, "{after:?}: {error}");
        assert_eq!(
            error.to_string(),
            "claude agents --json did not end within 20s",
            "the caller after {after:?}, which waited {waited:?}"
        );
        assert!(waited < WITHIN, "the caller after {after:?}: {waited:?}");
    }
    assert!(
        home.calls().len() <= 2,
        "claude ran {} times",
        home.calls().len()
    );
    for (pid, _) in home.calls() {
        assert!(!runs(pid), "claude {pid} outlived its read");
    }

    let before = home.calls().len();
    home.mend_claude();
    thread::sleep(PAST_THE_LAST_READ.saturating_sub(ended.elapsed()));
    ask(&home.root)
        .answer
        .expect("a later question reads again, and claude answers");
    assert_eq!(home.calls().len(), before + 1);
}
