#![cfg(test)]

mod home;

use std::fs;
use std::path::Path;
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use home::Home;
use serde_json::json;
use team_api::client::{Client, ClientError};
use team_api::wire::{AppendRequest, SessionsAnswer};
use team_model::error::Class;

const RUN_WAIT: Duration = Duration::from_secs(10);
const AT_ONCE: Duration = Duration::from_secs(5);
const WITHIN: Duration = Duration::from_secs(28);
const PAST_THE_LAST_READ: Duration = Duration::from_secs(11);
const ASKED_AFTER: [Duration; 3] = [
    Duration::ZERO,
    Duration::from_secs(11),
    Duration::from_secs(12),
];

impl Home {
    fn hang_claude(&self) {
        fs::write(self.root().join("hang"), "").expect("the stub hangs");
        let root = self.root().display();
        self.stub(
            "claude",
            &format!(
                "#!/bin/sh\necho \"$$ $*\" >> '{root}/calls'\n\
                 [ -e '{root}/hang' ] && exec sleep 300\nprintf '[]\\n'\n"
            ),
        );
    }

    fn mend_claude(&self) {
        fs::remove_file(self.root().join("hang")).expect("the stub answers again");
    }

    fn calls(&self) -> Vec<(u32, String)> {
        fs::read_to_string(self.root().join("calls"))
            .unwrap_or_default()
            .lines()
            .map(|line| {
                let (pid, words) = line.split_once(' ').expect("a pid and the words");
                (pid.parse().expect("a pid"), words.to_owned())
            })
            .collect()
    }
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

fn ask(runtime: &Path, records: &Path) -> Asked {
    let started = Instant::now();
    let answer = Client::connect(runtime, records).and_then(|client| client.sessions());
    Asked {
        answer,
        waited: started.elapsed(),
    }
}

#[test]
fn a_hung_session_list_ends_at_its_limit_for_every_caller_and_stops_nobody_else() {
    let home = Home::new();
    home.hang_claude();
    let program = home.program();
    let _service = program.serve_with(&["--no-inbox", "--idle-exit", "60"]);
    let (runtime, records) = (program.runtime(), home.records());

    let callers: Vec<_> = ASKED_AFTER
        .into_iter()
        .map(|after| {
            let (runtime, records) = (runtime.clone(), records.clone());
            thread::spawn(move || {
                thread::sleep(after);
                ask(&runtime, &records)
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
    let client = Client::connect(&runtime, &records).expect("hello is answered");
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
    ask(&runtime, &records)
        .answer
        .expect("a later question reads again, and claude answers");
    assert_eq!(home.calls().len(), before + 1);
}
