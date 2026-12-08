#![cfg(test)]
#![cfg(target_os = "linux")]

use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::json;
use team_api::client::Client;
use team_api::wire::{canonical_home, socket_path};
use team_model::chain::sha256_hex;

const NOTHING: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;
const DONE: &str =
    r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"done","role":"builder","session":"s1"}"#;
const DONE_PROBLEM: &str = "T1 is not opened (no opened event), and it takes only conversation and opened before its opened, not done";
const SAFETY_IDLE: &str = "60";
const START_WAIT: Duration = Duration::from_secs(20);
const END_WAIT: Duration = Duration::from_secs(20);

static HOMES: AtomicUsize = AtomicUsize::new(0);

struct Home {
    root: PathBuf,
    runtime: PathBuf,
}

impl Drop for Home {
    fn drop(&mut self) {
        let _ignored = fs::remove_dir_all(&self.root);
        let _ignored = fs::remove_dir_all(&self.runtime);
    }
}

struct Service(Child);

impl Drop for Service {
    fn drop(&mut self) {
        let _ignored = Command::new("kill")
            .args(["-TERM", &self.0.id().to_string()])
            .status();
        let started = Instant::now();
        while started.elapsed() < END_WAIT {
            if let Ok(Some(_)) = self.0.try_wait() {
                return;
            }
            thread::sleep(Duration::from_millis(20));
        }
        let _ignored = self.0.kill();
        let _ignored = self.0.wait();
    }
}

impl Home {
    fn new() -> Home {
        let number = HOMES.fetch_add(1, Ordering::SeqCst);
        let name = format!("teamd-client-{}-{number}", std::process::id());
        let root = Path::new(env!("CARGO_TARGET_TMPDIR")).join(&name);
        let runtime = std::env::temp_dir().join(&name);
        let _ignored = fs::remove_dir_all(&root);
        let _ignored = fs::remove_dir_all(&runtime);
        fs::create_dir_all(root.join("records")).expect("the team home");
        fs::create_dir_all(&runtime).expect("the runtime directory");
        Home { root, runtime }
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn ledger(&self) -> PathBuf {
        self.records().join("ledger.jsonl")
    }

    fn text(&self) -> String {
        fs::read_to_string(self.ledger()).unwrap_or_default()
    }

    fn agent_runtime(&self) -> PathBuf {
        self.runtime.join("agent-team")
    }

    fn socket(&self) -> PathBuf {
        socket_path(&self.agent_runtime(), &self.records()).expect("the socket path")
    }

    fn fence(&self, since: &str) {
        let state = self.root.join(".local/state/agent-team");
        fs::create_dir_all(&state).expect("the state directory");
        fs::write(
            state.join("fenced"),
            json!({"since": since, "holder": "box-2", "epoch": 4}).to_string(),
        )
        .expect("the fence");
    }

    fn command(&self, arguments: &[&str], environment: &[(&str, &str)]) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
        command
            .args(arguments)
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", &self.runtime)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        for (name, value) in environment {
            command.env(name, value);
        }
        command
    }

    fn spawn(&self, environment: &[(&str, &str)]) -> Service {
        Service(
            self.command(
                &["serve", "--no-inbox", "--idle-exit", SAFETY_IDLE],
                environment,
            )
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .expect("teamd serve starts"),
        )
    }

    fn serve(&self, environment: &[(&str, &str)]) -> Service {
        let mut service = self.spawn(environment);
        self.answered(&mut service);
        service
    }

    fn answered(&self, service: &mut Service) {
        let started = Instant::now();
        loop {
            match Client::connect(&self.agent_runtime(), &self.records()) {
                Ok(_client) => return,
                Err(error) => {
                    if let Some(status) = service.0.try_wait().expect("the service's state") {
                        let mut stderr = String::new();
                        if let Some(mut err) = service.0.stderr.take() {
                            let _ignored = err.read_to_string(&mut stderr);
                        }
                        panic!("teamd serve ended with {status} before answering: {stderr}");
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

    fn append(&self, writer: &str, wait: Option<&str>, stdin: &str) -> Output {
        self.append_with(writer, wait, stdin, &[])
    }

    fn append_with(
        &self,
        writer: &str,
        wait: Option<&str>,
        stdin: &str,
        environment: &[(&str, &str)],
    ) -> Output {
        let mut arguments = vec!["ledger", "append", "--writer", writer];
        if let Some(seconds) = wait {
            arguments.extend(["--wait", seconds]);
        }
        let mut child = self
            .command(&arguments, environment)
            .spawn()
            .expect("teamd runs");
        child
            .stdin
            .take()
            .expect("its stdin")
            .write_all(stdin.as_bytes())
            .expect("the input is written");
        child.wait_with_output().expect("teamd ends")
    }
}

fn said(output: &Output) -> (Option<i32>, String, String) {
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

fn hold(path: &Path) -> File {
    let file = OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
        .expect("the lock file opens");
    file.lock().expect("the test takes the lock");
    file
}

fn not_running(home: &Home) -> String {
    format!(
        "teamd is not running for {}: teamd service start, or team-timers enable to install it\n",
        home.records().display()
    )
}

#[test]
fn append_prints_the_bookkeeping_and_writes_a_chained_line_through_the_service() {
    let home = Home::new();
    let _service = home.serve(&[]);
    assert_eq!(
        said(&home.append("team-run-approved", None, &format!("{RAN}\n"))),
        (Some(0), "true false T1 ran\n".to_owned(), String::new())
    );
    let line = format!(
        "{},\"v\":2,\"prev\":\"{NOTHING}\"}}",
        RAN.trim_end_matches('}')
    );
    assert_eq!(home.text(), format!("{line}\n"));
    assert_eq!(
        said(&home.append("team-run-approved", Some("1"), RAN)).0,
        Some(0)
    );
    assert!(
        home.text()
            .ends_with(&format!("\"prev\":\"{}\"}}\n", sha256_hex(line.as_bytes())))
    );
}

#[test]
fn a_refused_append_says_why_on_stderr_and_exits_1() {
    let home = Home::new();
    let _service = home.serve(&[]);
    assert_eq!(
        said(&home.append("team-log", None, RAN)),
        (
            Some(1),
            String::new(),
            "refusing a ledger event: ran events are written by team-run-approved, not team-log\n"
                .to_owned()
        )
    );
    assert!(!home.ledger().exists());
}

#[test]
fn lifecycle_warnings_go_to_stderr_and_lifecycle_from_is_the_services_environment() {
    let home = Home::new();
    let service = home.serve(&[("TEAM_LIFECYCLE_FROM", "null")]);
    assert_eq!(
        said(&home.append_with(
            "team-log",
            None,
            DONE,
            &[("TEAM_LIFECYCLE_FROM", "2026-11-30T00:00:00Z")]
        )),
        (
            Some(0),
            "false true T1 done\n".to_owned(),
            format!(
                "team-log: lifecycle: {DONE_PROBLEM} (logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, not set yet)\n"
            )
        )
    );
    drop(service);
    let service = home.serve(&[("TEAM_LIFECYCLE_FROM", "2026-11-30T00:00:00Z")]);
    assert_eq!(
        said(&home.append("team-log", None, &DONE.replace("T1", "T2"))).0,
        Some(1)
    );
    drop(service);
    let _service = home.serve(&[]);
    assert_eq!(
        said(&home.append("team-log", None, &DONE.replace("T1", "T3"))),
        (
            Some(1),
            String::new(),
            format!(
                "refusing a ledger event: lifecycle: {}\n",
                DONE_PROBLEM.replace("T1", "T3")
            )
        )
    );
    assert_eq!(home.text().lines().count(), 1);
}

#[test]
fn a_lock_held_past_the_wait_exits_75() {
    let home = Home::new();
    let _service = home.serve(&[]);
    let held = hold(&home.records().join("ledger.jsonl.lock"));
    assert_eq!(
        said(&home.append("team-run-approved", Some("1"), RAN)),
        (
            Some(75),
            String::new(),
            "could not take the ledger's lock within 1s\n".to_owned()
        )
    );
    drop(held);
    assert_eq!(
        said(&home.append("team-run-approved", Some("1"), RAN)).0,
        Some(0)
    );
}

#[test]
fn with_no_service_past_its_wait_an_append_exits_75_with_the_not_running_words() {
    let home = Home::new();
    let started = Instant::now();
    assert_eq!(
        said(&home.append("team-run-approved", Some("1"), RAN)),
        (Some(75), String::new(), not_running(&home))
    );
    let took = started.elapsed();
    assert!(
        took >= Duration::from_millis(800) && took < Duration::from_secs(5),
        "{took:?}"
    );
    assert!(!home.ledger().exists());
}

#[test]
fn an_append_waits_for_a_service_that_starts_within_its_wait() {
    let home = Home::new();
    let mut child = home
        .command(&["ledger", "append", "--writer", "team-run-approved"], &[])
        .spawn()
        .expect("teamd runs");
    child
        .stdin
        .take()
        .expect("its stdin")
        .write_all(RAN.as_bytes())
        .expect("the input is written");
    thread::sleep(Duration::from_secs(1));
    let _service = home.serve(&[]);
    let output = child.wait_with_output().expect("teamd ends");
    assert_eq!(
        said(&output),
        (Some(0), "true false T1 ran\n".to_owned(), String::new())
    );
    assert_eq!(home.text().lines().count(), 1);
}

#[test]
fn the_service_of_another_home_is_refused_at_once() {
    let home = Home::new();
    let other = Home::new();
    let _service = other.serve(&[]);
    fs::create_dir_all(home.agent_runtime()).expect("the runtime directory");
    symlink(other.socket(), home.socket()).expect("the socket links to the other home's");
    let started = Instant::now();
    assert_eq!(
        said(&home.append("team-run-approved", None, RAN)),
        (
            Some(75),
            String::new(),
            format!(
                "the teamd at {} serves {}, not {}\n",
                home.socket().display(),
                canonical_home(&other.records())
                    .expect("its home")
                    .display(),
                canonical_home(&home.records()).expect("the home").display()
            )
        )
    );
    assert!(started.elapsed() < Duration::from_secs(5));
    assert!(!home.ledger().exists());
    assert!(!other.ledger().exists());
}

#[test]
fn an_event_that_is_not_one_object_is_refused_in_its_words_with_no_service() {
    let home = Home::new();
    for (input, words) in [
        ("[1]", "not a JSON object for the ledger: [1]\n"),
        ("{\"a\":", "not a JSON object for the ledger: {\"a\":\n"),
        (
            "{\"a\":1}\n{\"b\":2}\n",
            "not one JSON object for the ledger: {\"a\":1}\n{\"b\":2}\n",
        ),
    ] {
        assert_eq!(
            said(&home.append("team-run-approved", Some("1"), input)),
            (Some(1), String::new(), words.to_owned()),
            "{input}"
        );
    }
}

#[test]
fn a_team_home_that_is_gone_exits_75_at_once_naming_it() {
    let home = Home::new();
    let gone = home.records().join("gone");
    let started = Instant::now();
    assert_eq!(
        said(&home.append_with(
            "team-run-approved",
            None,
            RAN,
            &[("TEAM_HOME", gone.to_str().expect("a UTF-8 path"))]
        )),
        (
            Some(75),
            String::new(),
            format!(
                "could not read {}: No such file or directory (os error 2)\n",
                gone.display()
            )
        )
    );
    assert!(started.elapsed() < Duration::from_secs(5));
}

#[test]
fn a_fenced_machine_is_refused_with_the_fences_words() {
    let home = Home::new();
    let _service = home.serve(&[]);
    home.fence("2026-12-01T09:00:00Z");
    assert_eq!(
        said(&home.append("team-run-approved", Some("1"), RAN)),
        (
            Some(1),
            String::new(),
            "this machine is fenced since 2026-12-01T09:00:00Z: teamd appends nothing until a take clears the fence\n".to_owned()
        )
    );
    assert!(!home.ledger().exists());
}
