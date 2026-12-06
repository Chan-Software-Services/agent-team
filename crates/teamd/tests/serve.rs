#![cfg(test)]
#![cfg(target_os = "linux")]

use std::fs;
use std::io::{Read, Write};
use std::os::linux::net::SocketAddrExt;
use std::os::unix::net::{SocketAddr, UnixDatagram, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Output, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{
    AppendRequest, Fenced, LeaseAnchor, ReplayStatus, Unextended, canonical_home, socket_path,
};
use team_model::chain;
use team_model::error::{Class, Error};
use team_model::lease::{Anchor, Lease, PROBE, Probe, State};
use team_model::upcast::CURRENT_VERSION;

const FIXTURE: &str = include_str!("../../../tests/fixtures/fold/ledger.jsonl");
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;
const QUEUED: &str = r#"{"ts":"2026-12-01T00:00:01Z","task":"T2","event":"queued","url":"https://github.com/o/r/pull/1","head":"abc"}"#;
const NEWER: &str = r#"{"ts":"2026-12-01T00:00:01Z","task":"T1","event":"thread","v":2}"#;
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

impl Home {
    fn new() -> Home {
        let number = HOMES.fetch_add(1, Ordering::SeqCst);
        let name = format!("teamd-serve-{}-{number}", std::process::id());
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

    fn state(&self) -> PathBuf {
        self.root.join(".local/state/agent-team")
    }

    fn agent_runtime(&self) -> PathBuf {
        self.runtime.join("agent-team")
    }

    fn socket(&self) -> PathBuf {
        socket_path(&self.agent_runtime(), &self.records()).expect("the socket path")
    }

    fn name_machine(&self, name: &str) {
        let config = self.root.join(".config/agent-team");
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), format!("{name}\n")).expect("the machine");
    }

    fn fence(&self, since: &str) {
        fs::create_dir_all(self.state()).expect("the state directory");
        fs::write(
            self.state().join("fenced"),
            json!({"since": since, "holder": "box-2", "epoch": 4}).to_string(),
        )
        .expect("the fence");
    }

    fn probe(&self, anchor: Anchor) {
        fs::create_dir_all(self.state()).expect("the state directory");
        let probe = Probe {
            checked_at: "2026-12-01T09:30:00Z".to_owned(),
            reachable: true,
            tip: Some("c1".to_owned()),
            lease: Some(Lease {
                holder: Some("box-1".to_owned()),
                epoch: 3,
                state: State::Held,
                anchor: Some(anchor),
                ..Lease::released()
            }),
        };
        fs::write(
            self.state().join(PROBE),
            serde_json::to_vec(&probe).expect("the probe's bytes"),
        )
        .expect("the probe");
    }

    fn command(&self, arguments: &[&str]) -> Command {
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
        command
    }

    fn serving(&self, idle_exit: &str) -> Command {
        let mut command = self.command(&["serve", "--idle-exit", idle_exit]);
        command.stdin(Stdio::null());
        command
    }

    fn serve(&self, idle_exit: &str) -> Child {
        self.serving(idle_exit).spawn().expect("teamd serve starts")
    }

    fn connect(&self, service: &mut Child) -> Client {
        let started = Instant::now();
        loop {
            match Client::connect(&self.agent_runtime(), &self.records()) {
                Ok(client) => return client,
                Err(error) => {
                    if let Some(status) = service.try_wait().expect("the service's state") {
                        panic!(
                            "teamd serve ended with {status} before answering: {}",
                            said(&finish(service)).2
                        );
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

    fn one_shot(&self, arguments: &[&str], stdin: &str) -> Output {
        let mut child = self.command(arguments).spawn().expect("teamd runs");
        child
            .stdin
            .take()
            .expect("its stdin")
            .write_all(stdin.as_bytes())
            .expect("the input is written");
        child.wait_with_output().expect("teamd ends")
    }

    fn append_outside(&self, event: &str) {
        let text = self.text();
        let mut object: serde_json::Map<String, Value> =
            serde_json::from_str(event).expect("an event");
        object.insert("v".to_owned(), Value::from(CURRENT_VERSION));
        object.insert("prev".to_owned(), Value::from(chain::prev(text.as_bytes())));
        let mut file = fs::OpenOptions::new()
            .append(true)
            .open(self.ledger())
            .expect("the ledger opens");
        writeln!(file, "{}", Value::Object(object)).expect("the outside line is written");
    }

    fn log(&self) -> String {
        let directory = self.state().join("teamd");
        let mut text = String::new();
        for entry in fs::read_dir(&directory).expect("the log directory") {
            let path = entry.expect("a log file").path();
            let name = path.file_name().expect("a name").to_string_lossy();
            assert!(name.starts_with("teamd.log."), "{name}");
            text.push_str(&fs::read_to_string(&path).expect("the log reads"));
        }
        text
    }

    fn raw(&self, request: &str) -> (u16, Value) {
        let mut stream = UnixStream::connect(self.socket()).expect("the socket answers");
        stream
            .write_all(request.as_bytes())
            .expect("the request is written");
        let mut answer = String::new();
        stream
            .read_to_string(&mut answer)
            .expect("the answer reads");
        let status = answer
            .split(' ')
            .nth(1)
            .and_then(|code| code.parse().ok())
            .expect("an HTTP status");
        let body = answer.split("\r\n\r\n").nth(1).expect("a body");
        (status, serde_json::from_str(body).expect("a JSON body"))
    }
}

fn wait_for(service: &mut Child, limit: Duration) -> ExitStatus {
    let started = Instant::now();
    loop {
        if let Some(status) = service.try_wait().expect("the service's state") {
            return status;
        }
        if started.elapsed() > limit {
            let _ignored = service.kill();
            panic!("teamd serve did not end within {limit:?}");
        }
        thread::sleep(Duration::from_millis(20));
    }
}

fn finish(service: &mut Child) -> Output {
    wait_for(service, END_WAIT);
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    if let Some(mut out) = service.stdout.take() {
        out.read_to_end(&mut stdout).expect("stdout reads");
    }
    if let Some(mut err) = service.stderr.take() {
        err.read_to_end(&mut stderr).expect("stderr reads");
    }
    Output {
        status: service.wait().expect("the service ended"),
        stdout,
        stderr,
    }
}

fn terminate(service: &mut Child) -> Output {
    let status = Command::new("kill")
        .args(["-TERM", &service.id().to_string()])
        .status()
        .expect("kill runs");
    assert!(status.success());
    finish(service)
}

fn said(output: &Output) -> (Option<i32>, String, String) {
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

fn append(event: &str, key: Option<&str>) -> AppendRequest {
    let writer = if event == QUEUED {
        "team-merge"
    } else {
        "team-run-approved"
    };
    AppendRequest {
        writer: writer.to_owned(),
        event: serde_json::from_str(event).expect("a JSON event"),
        wait_seconds: Some(5),
        key: key.map(str::to_owned),
    }
}

fn replay_check(home: &Home, file: &Path) -> Value {
    let output = home.one_shot(&["ledger", "replay-check", &file.to_string_lossy()], "");
    let (code, stdout, stderr) = said(&output);
    assert_eq!(code, Some(0), "{stderr}");
    assert_eq!(stdout.lines().count(), 1, "{stdout}");
    serde_json::from_str(&stdout).expect("one JSON line")
}

fn distinct_bad_lines(report: &Value) -> u64 {
    let mut lines: Vec<u64> = report["bad"]
        .as_array()
        .expect("bad")
        .iter()
        .map(|bad| bad["line"].as_u64().expect("a line number"))
        .collect();
    lines.dedup();
    lines.len() as u64
}

#[test]
fn replay_check_prints_total_versions_and_bad_and_leaves_the_ledger_as_it_was() {
    let home = Home::new();
    fs::write(home.ledger(), FIXTURE).expect("the ledger");
    let report = replay_check(&home, &home.ledger());
    assert_eq!(
        report
            .as_object()
            .expect("an object")
            .keys()
            .collect::<Vec<_>>(),
        ["total", "versions", "bad"]
    );
    assert_eq!(report["total"], json!(FIXTURE.lines().count()));
    let lifecycle = report["bad"]
        .as_array()
        .expect("bad")
        .iter()
        .filter(|bad| bad["machine"] == json!("lifecycle"))
        .count();
    assert!(lifecycle > 0, "{report}");
    assert_eq!(home.text(), FIXTURE);
    let missing = home.one_shot(&["ledger", "replay-check", "/nowhere/ledger.jsonl"], "");
    assert_eq!(said(&missing).0, Some(75));
}

#[test]
fn hello_status_and_append_answer_as_the_spec_says_and_a_term_exits_0() {
    let home = Home::new();
    home.name_machine("box-1");
    fs::write(home.ledger(), FIXTURE).expect("the ledger");
    let report = replay_check(&home, &home.ledger());
    let mut service = home.serve(SAFETY_IDLE);
    let client = home.connect(&mut service);

    let hello = client.hello();
    assert_eq!(hello.api, 1);
    assert_eq!(
        hello.team_home,
        canonical_home(&home.records()).expect("the home")
    );
    assert_eq!(hello.machine, "box-1");
    assert_eq!(hello.pid, service.id());
    assert_eq!(hello.version, env!("CARGO_PKG_VERSION"));
    assert!(hello.started_at.ends_with('Z'), "{}", hello.started_at);

    let status = client.status().expect("the status");
    assert!(status.serving);
    assert_eq!(status.fenced, None);
    assert_eq!(status.started_at, hello.started_at);
    assert_eq!(status.ledger.lines, FIXTURE.lines().count() as u64);
    assert_eq!(
        status.ledger.chain_head,
        Some(chain::prev(FIXTURE.as_bytes()))
    );
    assert_eq!(
        status.replay,
        ReplayStatus {
            total: FIXTURE.lines().count() as u64,
            bad: distinct_bad_lines(&report),
            versions: serde_json::from_value(report["versions"].clone()).expect("versions"),
        }
    );
    assert_eq!(status.effects.standing, 0);
    assert_eq!(
        (status.schedule.last_run, status.schedule.last_exit),
        (None, None)
    );

    let answer = client.append(&append(RAN, None)).expect("the append");
    assert_eq!(
        (answer.task.as_str(), answer.kind.as_str(), answer.already),
        ("T1", "ran", false)
    );
    let text = home.text();
    assert_eq!(text.lines().count(), FIXTURE.lines().count() + 1);
    assert!(text.starts_with(FIXTURE));
    let status = client.status().expect("the status after the append");
    assert_eq!(status.ledger.lines, FIXTURE.lines().count() as u64 + 1);
    assert_eq!(status.ledger.chain_head, Some(chain::prev(text.as_bytes())));

    let first = client
        .append(&append(QUEUED, Some("k-1")))
        .expect("the keyed append");
    assert!(!first.already);
    let written = home.text();
    let again = client
        .append(&append(RAN, Some("k-1")))
        .expect("the keyed append again");
    assert!(again.already);
    assert_eq!((again.task.as_str(), again.kind.as_str()), ("T2", "queued"));
    assert_eq!(home.text(), written);

    let output = terminate(&mut service);
    assert_eq!(said(&output).0, Some(0), "{}", said(&output).2);
    assert!(!home.socket().exists());
    let log = home.log();
    assert!(log.contains("replayed"), "{log}");
    for line in log.lines() {
        assert!(!home.text().contains(line), "{line}");
    }
    assert!(home.text().lines().all(|line| !line.contains("INFO")));
}

struct NotifySocket {
    socket: UnixDatagram,
    name: String,
}

impl NotifySocket {
    fn bind() -> NotifySocket {
        let name = format!("teamd-serve-notify-{}", std::process::id());
        let address = SocketAddr::from_abstract_name(&name).expect("an abstract name");
        let socket = UnixDatagram::bind_addr(&address).expect("the notify socket");
        socket
            .set_read_timeout(Some(END_WAIT))
            .expect("a read timeout");
        NotifySocket { socket, name }
    }

    fn serve(&self, home: &Home) -> Child {
        home.serving(SAFETY_IDLE)
            .env("NOTIFY_SOCKET", format!("@{}", self.name))
            .spawn()
            .expect("teamd serve starts")
    }

    fn next_skipping_alive(&self) -> String {
        let mut buffer = [0; 64];
        loop {
            let length = self.socket.recv(&mut buffer).expect("a notice");
            let notice = String::from_utf8_lossy(&buffer[..length]);
            if notice != "WATCHDOG=1" {
                return notice.into_owned();
            }
        }
    }
}

#[test]
fn serve_notifies_ready_and_stopping_and_a_second_start_keeps_the_ledger_whole() {
    let home = Home::new();
    let notices = NotifySocket::bind();
    let mut first = notices.serve(&home);
    assert_eq!(notices.next_skipping_alive(), "READY=1");
    let client = Client::connect(&home.agent_runtime(), &home.records())
        .expect("the socket answers once teamd is ready");
    client.append(&append(RAN, None)).expect("the first append");
    let output = terminate(&mut first);
    assert_eq!(said(&output).0, Some(0), "{}", said(&output).2);
    assert_eq!(notices.next_skipping_alive(), "STOPPING=1");
    let kept = home.text();

    let mut second = notices.serve(&home);
    assert_eq!(notices.next_skipping_alive(), "READY=1");
    let client = Client::connect(&home.agent_runtime(), &home.records())
        .expect("the socket answers once teamd is ready again");
    assert_eq!(home.text(), kept);
    client
        .append(&append(QUEUED, None))
        .expect("an append to the second start");
    let output = terminate(&mut second);
    assert_eq!(said(&output).0, Some(0), "{}", said(&output).2);
    assert_eq!(notices.next_skipping_alive(), "STOPPING=1");

    let text = home.text();
    assert!(text.starts_with(&kept), "{text}");
    assert_eq!(text.lines().count(), 2);
    let checked = home.one_shot(&["ledger", "check-contract"], "");
    assert_eq!(
        (said(&checked).0, said(&checked).1.as_str()),
        (Some(0), "{\"total\":2,\"bad\":[]}\n"),
        "{}",
        said(&checked).2
    );
}

#[test]
fn a_second_service_for_the_same_home_exits_75_naming_the_first() {
    let home = Home::new();
    let mut first = home.serve(SAFETY_IDLE);
    home.connect(&mut first);
    let mut second = home.serve(SAFETY_IDLE);
    let output = finish(&mut second);
    let (code, _, stderr) = said(&output);
    assert_eq!(code, Some(75));
    assert!(
        stderr.contains(&format!(
            "another teamd serves {} (pid {})",
            home.records().display(),
            first.id()
        )),
        "{stderr}"
    );
    assert!(home.socket().exists());
    assert_eq!(said(&terminate(&mut first)).0, Some(0));
}

#[test]
fn an_outside_append_between_two_service_appends_is_replayed_first() {
    let home = Home::new();
    let mut service = home.serve(SAFETY_IDLE);
    let client = home.connect(&mut service);
    client.append(&append(RAN, None)).expect("the first append");
    home.append_outside(QUEUED);
    client
        .append(&append(RAN, None))
        .expect("the second append");
    let text = home.text();
    assert_eq!(text.lines().count(), 3);
    assert!(chain::verify(text.as_bytes()).is_empty());
    let status = client.status().expect("the status");
    assert_eq!(status.ledger.lines, 3);
    assert_eq!(status.ledger.chain_head, Some(chain::prev(text.as_bytes())));
    assert_eq!(said(&terminate(&mut service)).0, Some(0));
    let log = home.log();
    assert!(
        log.contains("the ledger changed outside teamd: replayed 2 lines"),
        "{log}"
    );
}

#[test]
fn a_torn_last_line_at_start_exits_70_and_a_newer_version_exits_75() {
    let home = Home::new();
    fs::write(home.ledger(), format!("{RAN}\n{{\"ts\":")).expect("a torn ledger");
    let mut torn = home.serve(SAFETY_IDLE);
    let output = finish(&mut torn);
    assert_eq!(said(&output).0, Some(70), "{}", said(&output).2);
    assert!(!home.socket().exists());

    fs::write(home.ledger(), format!("{RAN}\n{NEWER}\n")).expect("a newer ledger");
    let mut newer = home.serve(SAFETY_IDLE);
    let output = finish(&mut newer);
    assert_eq!(said(&output).0, Some(75), "{}", said(&output).2);
    assert!(said(&output).2.contains("line 2"), "{}", said(&output).2);
    assert!(!home.socket().exists());
}

#[test]
fn idle_exit_ends_the_service_with_0_after_its_seconds_with_no_request() {
    let home = Home::new();
    let mut service = home.serve("1");
    home.connect(&mut service);
    let asked = Instant::now();
    let status = wait_for(&mut service, END_WAIT);
    assert_eq!(status.code(), Some(0));
    assert!(asked.elapsed() >= Duration::from_millis(900));
    assert!(!home.socket().exists());
}

#[test]
fn no_heartbeat_runs_no_heartbeat_even_when_heartbeat_enabled_says_to() {
    let home = Home::new();
    fs::create_dir_all(home.state()).expect("the state directory");
    fs::write(home.state().join("heartbeat-enabled"), "").expect("the flag");
    let mut service = home
        .command(&["serve", "--idle-exit", SAFETY_IDLE, "--no-heartbeat"])
        .stdin(Stdio::null())
        .spawn()
        .expect("teamd serve starts");
    let status = home.connect(&mut service).status().expect("the status");
    assert_eq!(
        (status.schedule.last_run, status.schedule.last_exit),
        (None, None)
    );
    let (code, _, stderr) = said(&terminate(&mut service));
    assert_eq!(code, Some(0), "{stderr}");
    assert!(!home.log().contains("heartbeat:"), "{}", home.log());
}

#[test]
fn a_fenced_machine_shows_its_fence_and_refuses_an_append_with_the_spec_words() {
    let home = Home::new();
    home.name_machine("box-1");
    let mut service = home.serve(SAFETY_IDLE);
    let client = home.connect(&mut service);
    home.fence("2026-12-01T09:30:00Z");
    assert_eq!(
        client.status().expect("the status").fenced,
        Some(Fenced {
            since: "2026-12-01T09:30:00Z".to_owned()
        })
    );
    let error: Error = client.append(&append(RAN, None)).expect_err("fenced");
    assert_eq!(error.class, Class::Refused);
    assert_eq!(
        error.to_string(),
        "box-1 is fenced since 2026-12-01T09:30:00Z: teamd appends nothing until a take clears the fence"
    );
    assert_eq!(home.text(), "");
    assert_eq!(said(&terminate(&mut service)).0, Some(0));
}

fn unreachable_origin(home: &Home) {
    for arguments in [
        &["init", "-q", "-b", "dev"][..],
        &[
            "remote",
            "add",
            "origin",
            "http://127.0.0.1:9/agent-team.git",
        ],
    ] {
        let status = Command::new("git")
            .arg("-C")
            .arg(home.records())
            .args(arguments)
            .status()
            .expect("git runs");
        assert!(status.success(), "git {arguments:?}");
    }
}

fn watched(home: &Home, arguments: &[&str]) -> Child {
    let mut command = home.command(arguments);
    if let Some(path) = std::env::var_os("PATH") {
        command.env("PATH", path);
    }
    command
        .stdin(Stdio::null())
        .spawn()
        .expect("teamd serve starts")
}

#[test]
fn serves_lease_watch_reads_origin_at_once_writing_an_unreachable_probe() {
    let home = Home::new();
    home.name_machine("box-1");
    unreachable_origin(&home);
    let mut service = watched(
        &home,
        &["serve", "--idle-exit", SAFETY_IDLE, "--no-heartbeat"],
    );
    let _client = home.connect(&mut service);
    let probe = home.state().join(PROBE);
    let started = Instant::now();
    while !probe.exists() {
        assert!(started.elapsed() < START_WAIT, "no probe: {}", home.log());
        thread::sleep(Duration::from_millis(20));
    }
    let read: Probe =
        serde_json::from_slice(&fs::read(&probe).expect("the probe")).expect("a probe");
    assert!(!read.reachable);
    assert!(!home.state().join("fenced").exists());
    let (code, _, stderr) = said(&terminate(&mut service));
    assert_eq!(code, Some(0), "{stderr}");
}

#[test]
fn no_lease_watch_reads_no_origin_and_writes_no_probe() {
    let home = Home::new();
    home.name_machine("box-1");
    unreachable_origin(&home);
    let mut service = watched(
        &home,
        &[
            "serve",
            "--idle-exit",
            SAFETY_IDLE,
            "--no-heartbeat",
            "--no-lease-watch",
        ],
    );
    let client = home.connect(&mut service);
    client.append(&append(RAN, None)).expect("the append");
    client.status().expect("the status");
    thread::sleep(Duration::from_millis(500));
    let (code, _, stderr) = said(&terminate(&mut service));
    assert_eq!(code, Some(0), "{stderr}");
    assert!(!home.state().join(PROBE).exists(), "{}", home.log());
}

#[test]
fn a_holder_whose_ledger_does_not_extend_the_anchor_refuses_appends_and_says_so_until_re_anchored()
{
    let home = Home::new();
    home.name_machine("box-1");
    let head = "a".repeat(64);
    home.probe(Anchor {
        lines: 2,
        head: head.clone(),
    });
    let mut service = home.serve(SAFETY_IDLE);
    let client = home.connect(&mut service);
    let error: Error = client
        .append(&append(RAN, None))
        .expect_err("not extending");
    assert_eq!(error.class, Class::Refused);
    assert_eq!(
        error.to_string(),
        "the team home's ledger does not extend the lease's anchor (line 2, head aaaaaaaaaaaa): it has 0 lines, the last with head ; pull the team home, or pass it with team lease take --accept-ledger on Daniel's terminal"
    );
    assert_eq!(
        client.status().expect("the status").unextended,
        Some(Unextended {
            anchor: LeaseAnchor { lines: 2, head },
            ledger: LeaseAnchor {
                lines: 0,
                head: String::new()
            },
        })
    );
    assert_eq!(home.text(), "");
    home.probe(Anchor::of(b""));
    assert_eq!(client.status().expect("the status").unextended, None);
    client.append(&append(RAN, None)).expect("the append");
    assert_eq!(home.text().lines().count(), 1);
    assert_eq!(said(&terminate(&mut service)).0, Some(0));
}

fn git(directory: &Path, arguments: &[&str], input: Option<&[u8]>) -> String {
    let mut child = Command::new("git")
        .arg("-C")
        .arg(directory)
        .args(arguments)
        .env("GIT_AUTHOR_NAME", "test")
        .env("GIT_AUTHOR_EMAIL", "test@example.invalid")
        .env("GIT_COMMITTER_NAME", "test")
        .env("GIT_COMMITTER_EMAIL", "test@example.invalid")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("git runs");
    let mut stdin = child.stdin.take().expect("git's stdin");
    if let Some(input) = input {
        stdin.write_all(input).expect("git's input is written");
    }
    drop(stdin);
    let output = child.wait_with_output().expect("git ends");
    assert!(
        output.status.success(),
        "git {arguments:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout)
        .expect("git says text")
        .trim()
        .to_owned()
}

fn lease_on_origin(home: &Home, lease: &Lease) {
    let origin = home.root.join("origin.git");
    fs::create_dir_all(&origin).expect("the origin directory");
    git(&origin, &["init", "-q", "--bare"], None);
    let records = home.records();
    git(&records, &["init", "-q", "-b", "dev"], None);
    git(
        &records,
        &["remote", "add", "origin", &origin.to_string_lossy()],
        None,
    );
    let bytes = serde_json::to_vec_pretty(lease).expect("the lease encodes");
    let blob = git(&records, &["hash-object", "-w", "--stdin"], Some(&bytes));
    let tree = git(
        &records,
        &["mktree"],
        Some(format!("100644 blob {blob}\tlease.json\n").as_bytes()),
    );
    let commit = git(&records, &["commit-tree", &tree, "-m", "lease"], None);
    git(
        &records,
        &[
            "push",
            "-q",
            "origin",
            &format!("{commit}:refs/heads/lease"),
        ],
        None,
    );
}

#[test]
fn a_holder_unprobed_at_start_whose_watch_then_reads_an_anchor_the_ledger_does_not_extend_refuses_appends()
 {
    let home = Home::new();
    home.name_machine("box-1");
    fs::write(home.ledger(), "").expect("the ledger");
    for event in [RAN, QUEUED, NEWER] {
        home.append_outside(event);
    }
    let head = "b".repeat(64);
    lease_on_origin(
        &home,
        &Lease {
            holder: Some("box-1".to_owned()),
            epoch: 3,
            state: State::Held,
            taken_at: Some("2026-12-01T09:00:00Z".to_owned()),
            renewed_at: Some("2026-12-01T09:00:00Z".to_owned()),
            anchor: Some(Anchor {
                lines: 5,
                head: head.clone(),
            }),
            ..Lease::released()
        },
    );
    assert!(!home.state().join(PROBE).exists());
    let mut service = watched(
        &home,
        &["serve", "--idle-exit", SAFETY_IDLE, "--no-heartbeat"],
    );
    let client = home.connect(&mut service);
    let probe = home.state().join(PROBE);
    let started = Instant::now();
    while !probe.exists() {
        assert!(started.elapsed() < START_WAIT, "no probe: {}", home.log());
        thread::sleep(Duration::from_millis(20));
    }
    let read: Probe =
        serde_json::from_slice(&fs::read(&probe).expect("the probe")).expect("a probe");
    assert!(read.reachable, "{}", home.log());
    let error: Error = client
        .append(&append(RAN, None))
        .expect_err("not extending");
    assert_eq!(error.class, Class::Refused, "{error}\n{}", home.log());
    assert!(
        error
            .to_string()
            .starts_with("the team home's ledger does not extend the lease's anchor (line 5, head bbbbbbbbbbbb): it has 3 lines"),
        "{error}"
    );
    let status = client.status().expect("the status");
    assert_eq!(
        status.unextended.map(|held| held.anchor),
        Some(LeaseAnchor { lines: 5, head })
    );
    assert_eq!(home.text().lines().count(), 3);
    assert!(!home.state().join("fenced").exists());
    assert_eq!(said(&terminate(&mut service)).0, Some(0));
}

#[test]
fn a_route_teamd_lacks_and_an_unreadable_request_are_refused_with_an_error_envelope() {
    let home = Home::new();
    let mut service = home.serve(SAFETY_IDLE);
    home.connect(&mut service);
    let (status, body) =
        home.raw("DELETE /v1/ledger HTTP/1.1\r\nHost: teamd\r\nConnection: close\r\n\r\n");
    assert_eq!(status, 403);
    assert_eq!(
        body,
        json!({"error": {
            "class": "refused",
            "reason": "no_such_route",
            "message": "the teamd API has no DELETE /v1/ledger"
        }})
    );
    let request = "{\"event\":{}}";
    let (status, body) = home.raw(&format!(
        "POST /v1/ledger/append HTTP/1.1\r\nHost: teamd\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{request}",
        request.len()
    ));
    assert_eq!(status, 403);
    assert_eq!(body["error"]["reason"], json!("request_unreadable"));
    assert!(
        body["error"]["message"]
            .as_str()
            .expect("a message")
            .starts_with("the teamd API could not read the request: missing field `writer`"),
        "{body}"
    );
    assert_eq!(home.text(), "");
    assert_eq!(said(&terminate(&mut service)).0, Some(0));
}

#[test]
fn an_append_in_flight_at_a_term_is_answered_or_never_written() {
    let home = Home::new();
    let mut service = home.serve(SAFETY_IDLE);
    home.connect(&mut service);
    let lock = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(home.records().join("ledger.jsonl.lock"))
        .expect("the lock file opens");
    lock.lock().expect("the test takes the lock");
    let mut client = home
        .command(&[
            "ledger",
            "append",
            "--writer",
            "team-run-approved",
            "--wait",
            "20",
        ])
        .spawn()
        .expect("teamd ledger append runs");
    client
        .stdin
        .take()
        .expect("its stdin")
        .write_all(RAN.as_bytes())
        .expect("the input is written");
    thread::sleep(Duration::from_secs(1));
    let killed = Command::new("kill")
        .args(["-TERM", &service.id().to_string()])
        .status()
        .expect("kill runs");
    assert!(killed.success());
    thread::sleep(Duration::from_millis(300));
    drop(lock);
    let output = finish(&mut client);
    let (code, stdout, stderr) = said(&output);
    let lines = home.text().lines().count();
    if code == Some(0) {
        assert_eq!(
            (stdout.as_str(), lines),
            ("true false T1 ran\n", 1),
            "{stderr}"
        );
    } else {
        assert_eq!(
            lines, 0,
            "the line was written, yet the client exited {code:?}: {stderr}"
        );
    }
    assert_eq!(said(&finish(&mut service)).0, Some(0));
}

fn cpu_ticks(pid: u32) -> u64 {
    let stat = fs::read_to_string(format!("/proc/{pid}/stat")).expect("the service's stat");
    let fields: Vec<&str> = stat
        .rsplit_once(')')
        .expect("the stat's command")
        .1
        .split_whitespace()
        .collect();
    fields[11].parse::<u64>().expect("utime") + fields[12].parse::<u64>().expect("stime")
}

fn ticks_per_second() -> u64 {
    let output = Command::new("getconf")
        .arg("CLK_TCK")
        .output()
        .expect("getconf runs");
    String::from_utf8_lossy(&output.stdout)
        .trim()
        .parse()
        .expect("CLK_TCK")
}

#[test]
fn a_request_that_outlasts_the_idle_time_leaves_the_service_asleep_while_it_waits() {
    let home = Home::new();
    let mut service = home.serve("1");
    home.connect(&mut service);
    let lock = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(home.records().join("ledger.jsonl.lock"))
        .expect("the lock file opens");
    lock.lock().expect("the test takes the lock");
    let mut client = home
        .command(&[
            "ledger",
            "append",
            "--writer",
            "team-run-approved",
            "--wait",
            "10",
        ])
        .spawn()
        .expect("teamd ledger append runs");
    client
        .stdin
        .take()
        .expect("its stdin")
        .write_all(RAN.as_bytes())
        .expect("the input is written");
    thread::sleep(Duration::from_millis(1500));
    let before = cpu_ticks(service.id());
    thread::sleep(Duration::from_secs(3));
    let spent = cpu_ticks(service.id()) - before;
    drop(lock);
    let (code, stdout, stderr) = said(&finish(&mut client));
    assert_eq!(
        (code, stdout.as_str()),
        (Some(0), "true false T1 ran\n"),
        "{stderr}"
    );
    assert!(
        spent * 10 < ticks_per_second() * 3,
        "the service spent {spent} ticks of CPU in 3 seconds of waiting"
    );
    assert_eq!(wait_for(&mut service, END_WAIT).code(), Some(0));
}

#[test]
fn an_append_with_no_wait_gives_up_after_30_seconds_of_a_held_lock_and_is_never_written() {
    let home = Home::new();
    let mut service = home.serve(SAFETY_IDLE);
    home.connect(&mut service);
    let lock = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(home.records().join("ledger.jsonl.lock"))
        .expect("the lock file opens");
    lock.lock().expect("the test takes the lock");
    let started = Instant::now();
    let mut client = home
        .command(&["ledger", "append", "--writer", "team-run-approved"])
        .spawn()
        .expect("teamd ledger append runs");
    client
        .stdin
        .take()
        .expect("its stdin")
        .write_all(RAN.as_bytes())
        .expect("the input is written");
    let ended = wait_for(&mut client, Duration::from_secs(40));
    let waited = started.elapsed();
    let (code, _, stderr) = said(&finish(&mut client));
    assert_eq!(ended.code(), code);
    assert_eq!(code, Some(75), "{stderr}");
    assert!(stderr.contains("no answer within 30 seconds"), "{stderr}");
    assert!(
        waited >= Duration::from_secs(30) && waited < Duration::from_secs(35),
        "the append gave up after {waited:?}"
    );
    drop(lock);
    home.connect(&mut service)
        .append(&append(RAN, None))
        .expect("an append after the lock is let go");
    assert_eq!(
        home.text().lines().count(),
        1,
        "the dropped append was written"
    );
    assert_eq!(said(&terminate(&mut service)).0, Some(0));
}
