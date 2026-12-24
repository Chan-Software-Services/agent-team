#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

mod common;

use std::fs;
use std::os::fd::OwnedFd;
use std::path::{Path, PathBuf};
use std::process::ExitStatus;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use harness_claude_code::send;
use harness_claude_code::verbs::ClaudeCode;
use rustix::io::Errno;
use rustix::net::{AddressFamily, SocketAddrUnix, SocketType};
use team_harness::harness::{Harness, LaunchSpec, Launched, Permissions};
use team_harness::listing::SessionListing;
use team_model::error::{Class, Error, HarnessReason, PlatformReason, Reason, VcsReason};
use team_platform::fake::FakePlatform;
use team_platform::{
    Capabilities, Child, FileState, Listener, LockGuard, Notice, Peer, Platform, ProcessSpec,
    ServiceSpec, ServiceStatus, Signal, UnixStream,
};
use tempfile::TempDir;

const ID: &str = "4d5e6f70";
const LIMIT: Duration = Duration::from_secs(30);
const STARTED: &str =
    "Started background session 4d5e6f70 (n). Attach with: claude attach 4d5e6f70";

struct Stub {
    root: TempDir,
    claude: ClaudeCode,
}

impl Stub {
    fn new() -> Self {
        Self::scripted(|_| {})
    }

    fn scripted(script: impl FnOnce(&FakePlatform)) -> Self {
        Self::on(|platform| {
            script(&platform);
            Box::new(platform)
        })
    }

    fn on(wrap: impl FnOnce(FakePlatform) -> Box<dyn Platform>) -> Self {
        let root = tempfile::tempdir().expect("a temporary directory");
        let record = root.path().join("record");
        fs::create_dir_all(&record).expect("the record directory");
        let script = format!(
            r#"#!/bin/bash
record='{record}'
printf '%s\n' "$PWD" > "$record/cwd"
printf '%s\0' "$@" > "$record/argv"
printf 'x' >> "$record/calls"
if [ -e "$record/sleep" ]; then exec sleep 10; fi
if [ -e "$record/delay" ]; then sleep "$(cat "$record/delay")"; fi
if [ -e "$record/stdout" ]; then cat "$record/stdout"; else echo "out $*"; fi
echo "err $*" >&2
exit "$(cat "$record/rc" 2>/dev/null || echo 0)"
"#,
            record = record.display()
        );
        let claude = common::claude_code_on(root.path(), &script, wrap);
        Self { root, claude }
    }

    fn record(&self, name: &str) -> PathBuf {
        self.root.path().join("record").join(name)
    }

    fn answer(&self, stdout: &str, rc: i32) -> &Self {
        fs::write(self.record("stdout"), stdout).expect("the stub's output");
        fs::write(self.record("rc"), rc.to_string()).expect("the stub's exit code");
        self
    }

    fn exit(&self, rc: i32) -> &Self {
        let _ = fs::remove_file(self.record("stdout"));
        fs::write(self.record("rc"), rc.to_string()).expect("the stub's exit code");
        self
    }

    fn hang(&self) -> &Self {
        fs::write(self.record("sleep"), "").expect("the stub's hang");
        self
    }

    fn delay(&self, seconds: &str) -> &Self {
        fs::write(self.record("delay"), seconds).expect("the stub's delay");
        self
    }

    fn argv(&self) -> Vec<String> {
        let raw = fs::read(self.record("argv")).expect("the stub's argv");
        let text = String::from_utf8(raw).expect("UTF-8 words");
        text.split_terminator('\0').map(str::to_owned).collect()
    }

    fn calls(&self) -> usize {
        fs::read(self.record("calls")).map_or(0, |calls| calls.len())
    }

    fn cwd(&self) -> PathBuf {
        let text = fs::read_to_string(self.record("cwd")).expect("the stub's cwd");
        PathBuf::from(text.trim_end_matches('\n'))
    }

    fn ran_in_work(&self) -> bool {
        let real = |path: PathBuf| fs::canonicalize(path).expect("a real path");
        real(self.cwd()) == real(self.work())
    }

    fn work(&self) -> PathBuf {
        let work = self.root.path().join("work");
        fs::create_dir_all(&work).expect("the work directory");
        work
    }

    fn launch(&self, spec: LaunchSpec) -> Result<Launched, Error> {
        self.claude.launch(
            &LaunchSpec {
                directory: Some(self.work()),
                ..spec
            },
            LIMIT,
        )
    }
}

fn words(words: &[&str]) -> Vec<String> {
    words.iter().map(|word| (*word).to_owned()).collect()
}

fn failed(command: &str, cause: &str) -> Reason {
    Reason::from(VcsReason::CommandFailed {
        command: command.to_owned(),
        cause: cause.to_owned(),
    })
}

#[test]
fn each_verb_runs_claude_with_its_own_words() {
    let stub = Stub::new();
    stub.answer("[]", 0);
    stub.claude.list(false, LIMIT).expect("the list");
    assert_eq!(stub.argv(), words(&["agents", "--json"]));
    stub.claude.list(true, LIMIT).expect("the whole list");
    assert_eq!(stub.argv(), words(&["agents", "--json", "--all"]));
    stub.claude.stop(ID, LIMIT).expect("the stop");
    assert_eq!(stub.argv(), words(&["stop", ID]));
    stub.claude.remove(ID, LIMIT).expect("the removal");
    assert_eq!(stub.argv(), words(&["rm", ID]));
    stub.claude.logs(ID, LIMIT).expect("the logs");
    assert_eq!(stub.argv(), words(&["logs", ID]));
}

#[test]
fn a_verb_that_exits_non_zero_is_unavailable_with_its_last_error_line() {
    let stub = Stub::new();
    stub.exit(0);
    stub.claude.stop(ID, LIMIT).expect("exit 0 succeeds");
    for rc in [1, 3] {
        stub.exit(rc);
        let failures = [
            (
                stub.claude.stop(ID, LIMIT).expect_err("stop"),
                "claude stop 4d5e6f70",
                "stop 4d5e6f70",
            ),
            (
                stub.claude.remove(ID, LIMIT).expect_err("rm"),
                "claude rm 4d5e6f70",
                "rm 4d5e6f70",
            ),
            (
                stub.claude.logs(ID, LIMIT).expect_err("logs"),
                "claude logs 4d5e6f70",
                "logs 4d5e6f70",
            ),
            (
                stub.claude.list(true, LIMIT).expect_err("list"),
                "claude agents --json --all",
                "agents --json --all",
            ),
        ];
        for (failure, command, said) in failures {
            assert_eq!(failure.class, Class::Unavailable, "{failure}");
            assert_eq!(
                failure.reason,
                failed(command, &format!("exit {rc}: err {said}"))
            );
        }
    }
}

#[test]
fn logs_are_claude_s_output_as_it_wrote_it() {
    let stub = Stub::new();
    let text = "first line\n  second: \"quoted\" é\n\n";
    stub.answer(text, 0);
    assert_eq!(stub.claude.logs(ID, LIMIT).expect("the logs"), text);
}

#[test]
fn a_list_reads_each_session_object_and_skips_the_rest() {
    let stub = Stub::new();
    stub.answer(
        r#"[{"id":"4d5e6f70","name":"T7-builder","state":"running","sessionId":"s-1","startedAt":1700000000000,"pid":4242,"cwd":"/w","kind":"bg","status":"busy"},"text",{"id":"0badc0de","state":"stopped"}]"#,
        0,
    );
    let sessions = stub.claude.list(true, LIMIT).expect("the list");
    assert_eq!(
        sessions,
        vec![
            SessionListing {
                id: Some(ID.to_owned()),
                name: Some("T7-builder".to_owned()),
                state: Some("running".to_owned()),
                session_id: Some("s-1".to_owned()),
                started_at: Some(1_700_000_000_000),
                pid: Some(4242),
                cwd: Some("/w".to_owned()),
                kind: Some("bg".to_owned()),
                status: Some("busy".to_owned()),
            },
            SessionListing {
                id: Some("0badc0de".to_owned()),
                state: Some("stopped".to_owned()),
                ..SessionListing::default()
            },
        ]
    );
}

#[test]
fn a_list_that_is_not_a_json_array_is_unavailable() {
    let stub = Stub::new();
    stub.answer("Not logged in\n", 0);
    let failure = stub.claude.list(false, LIMIT).expect_err("not JSON");
    assert_eq!(failure.class, Class::Unavailable);
    assert!(
        matches!(&failure.reason, Reason::Harness(HarnessReason::SessionListNotJson { from, .. }) if from == "from claude agents --json"),
        "{failure:?}"
    );
    stub.answer("{\"sessions\":[]}", 0);
    let failure = stub.claude.list(true, LIMIT).expect_err("not an array");
    assert_eq!(failure.class, Class::Unavailable);
    assert_eq!(
        failure.reason,
        Reason::from(HarnessReason::SessionListNotArray(
            "from claude agents --json --all".to_owned()
        ))
    );
}

#[test]
fn a_verb_past_its_time_limit_is_ended_and_unavailable() {
    let stub = Stub::new();
    stub.hang();
    let limit = Duration::from_millis(200);
    let started = Instant::now();
    let failures = [
        (
            "claude stop 4d5e6f70",
            stub.claude.stop(ID, limit).expect_err("stop"),
        ),
        (
            "claude rm 4d5e6f70",
            stub.claude.remove(ID, limit).expect_err("rm"),
        ),
        (
            "claude logs 4d5e6f70",
            stub.claude.logs(ID, limit).expect_err("logs"),
        ),
        (
            "claude agents --json",
            stub.claude.list(false, limit).expect_err("list"),
        ),
        (
            "claude --bg",
            stub.claude
                .launch(&LaunchSpec::default(), limit)
                .expect_err("launch"),
        ),
    ];
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "{:?}",
        started.elapsed()
    );
    for (command, failure) in failures {
        assert_eq!(failure.class, Class::Unavailable);
        assert_eq!(
            failure.reason,
            Reason::from(PlatformReason::CommandTimedOut {
                command: command.to_owned(),
                limit: Duration::from_millis(200),
            })
        );
    }
}

#[test]
fn a_launch_passes_every_option_in_one_fixed_order_and_the_prompt_last() {
    let stub = Stub::new();
    stub.answer(STARTED, 0);
    let launched = stub
        .launch(LaunchSpec {
            name: Some("T7-builder".to_owned()),
            model: Some("opus".to_owned()),
            effort: Some("high".to_owned()),
            compact_at: Some(400_000),
            settings: Some("/s.json".to_owned()),
            user_settings_only: true,
            mcp_config: Some("/m.json".to_owned()),
            mcp_only: true,
            toolkit_dirs: vec![PathBuf::from("/k1"), PathBuf::from("/k 2")],
            system_prompt_file: Some(PathBuf::from("/role.md")),
            permissions: Some(Permissions::Auto),
            channel: Some("plugin:discord".to_owned()),
            restricted: true,
            tools: Some("Read,Bash".to_owned()),
            directory: None,
            prompt: Some("Read your brief at /x.md".to_owned()),
        })
        .expect("the launch");
    assert_eq!(
        launched,
        Launched {
            id: Some(ID.to_owned()),
            promptless: false,
            untrusted: false
        }
    );
    assert_eq!(
        stub.argv(),
        words(&[
            "--bg",
            "--restricted",
            "--tools",
            "Read,Bash",
            "--strict-mcp-config",
            "--mcp-config",
            "/m.json",
            "--name",
            "T7-builder",
            "--model",
            "opus",
            "--effort",
            "high",
            "--autocompact",
            "400000",
            "--settings",
            "/s.json",
            "--setting-sources",
            "user",
            "--plugin-dir",
            "/k1",
            "--plugin-dir",
            "/k 2",
            "--append-system-prompt-file",
            "/role.md",
            "--permission-mode",
            "auto",
            "--channels",
            "plugin:discord",
            "Read your brief at /x.md",
        ])
    );
    assert!(stub.ran_in_work(), "claude ran in {}", stub.cwd().display());
    stub.launch(LaunchSpec {
        permissions: Some(Permissions::Bypass),
        ..LaunchSpec::default()
    })
    .expect("the launch");
    assert_eq!(
        stub.argv(),
        words(&["--bg", "--dangerously-skip-permissions"])
    );
}

#[test]
fn a_prompt_is_the_last_word_with_no_separator_and_a_blank_one_is_still_passed() {
    let stub = Stub::new();
    stub.answer(STARTED, 0);
    let spec =
        |mcp: Option<&str>, tools: Option<&str>, name: Option<&str>, prompt: Option<&str>| {
            LaunchSpec {
                mcp_config: mcp.map(str::to_owned),
                tools: tools.map(str::to_owned),
                name: name.map(str::to_owned),
                prompt: prompt.map(str::to_owned),
                ..LaunchSpec::default()
            }
        };
    let cases = [
        (
            spec(None, None, Some("n"), Some("Read your brief at /x.md")),
            words(&["--bg", "--name", "n", "Read your brief at /x.md"]),
        ),
        (
            spec(Some("m"), None, Some("n"), Some("")),
            words(&["--bg", "--mcp-config", "m", "--name", "n", ""]),
        ),
        (
            spec(None, None, Some("n"), None),
            words(&["--bg", "--name", "n"]),
        ),
        (
            spec(Some("m"), None, None, None),
            words(&["--bg", "--mcp-config", "m"]),
        ),
        (
            spec(None, Some("Read"), None, None),
            words(&["--bg", "--tools", "Read"]),
        ),
        (spec(None, None, None, None), words(&["--bg"])),
    ];
    for (spec, argv) in cases {
        stub.launch(spec).expect("the launch");
        assert_eq!(stub.argv(), argv);
    }
}

#[test]
fn a_prompt_right_after_a_many_valued_option_is_refused_before_claude_runs() {
    let stub = Stub::new();
    for spec in [
        LaunchSpec {
            mcp_config: Some("m".to_owned()),
            prompt: Some("p".to_owned()),
            ..LaunchSpec::default()
        },
        LaunchSpec {
            tools: Some("Read".to_owned()),
            prompt: Some("p".to_owned()),
            ..LaunchSpec::default()
        },
    ] {
        let refused = stub.launch(spec).expect_err("refused");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(
            refused.reason,
            Reason::from(HarnessReason::PromptAfterManyValuedOption)
        );
    }
    assert_eq!(stub.calls(), 0);
}

#[test]
fn a_launch_into_a_missing_directory_never_runs_claude() {
    let stub = Stub::new();
    let missing = stub.root.path().join("missing");
    let refused = stub
        .claude
        .launch(
            &LaunchSpec {
                directory: Some(missing.clone()),
                ..LaunchSpec::default()
            },
            LIMIT,
        )
        .expect_err("refused");
    assert_eq!(refused.class, Class::Refused);
    assert_eq!(
        refused.reason,
        Reason::from(HarnessReason::LaunchDirectoryMissing(missing))
    );
    assert_eq!(stub.calls(), 0);
}

#[test]
fn a_launch_reads_its_promptless_and_untrusted_answers() {
    let stub = Stub::new();
    stub.answer(
        "Started background session 4d5e6f70; send a prompt to start it\n",
        0,
    );
    assert_eq!(
        stub.launch(LaunchSpec::default()).expect("the launch"),
        Launched {
            id: Some(ID.to_owned()),
            promptless: true,
            untrusted: false
        }
    );
    stub.answer("Error: Workspace not trusted. Run claude in it first.\n", 1);
    assert_eq!(
        stub.launch(LaunchSpec::default())
            .expect("an untrusted launch is an answer"),
        Launched {
            id: None,
            promptless: false,
            untrusted: true
        }
    );
    stub.exit(2);
    let failure = stub
        .launch(LaunchSpec::default())
        .expect_err("a failed launch");
    assert_eq!(failure.class, Class::Unavailable);
    assert_eq!(failure.reason, failed("claude --bg", "exit 2: err --bg"));
}

#[test]
fn a_launch_runs_claude_in_the_session_s_directory() {
    let stub = Stub::new();
    stub.answer(STARTED, 0);
    stub.launch(LaunchSpec::default()).expect("the launch");
    assert!(stub.ran_in_work(), "claude ran in {}", stub.cwd().display());
    assert_ne!(stub.cwd(), Path::new("/"));
}

struct Full {
    _listener: OwnedFd,
    _waiting: Vec<OwnedFd>,
}

fn full_socket(stub: &Stub, pid: u32) -> Full {
    let path = send::socket(stub.claude.places(), pid);
    let directory = path.parent().expect("the sockets directory");
    fs::create_dir_all(directory).expect("the sockets directory");
    let address = SocketAddrUnix::new(&path).expect("a socket address");
    let listener =
        rustix::net::socket(AddressFamily::UNIX, SocketType::STREAM, None).expect("a socket");
    rustix::net::bind(&listener, &address).expect("the session's socket");
    rustix::net::listen(&listener, 1)
        .expect("a listen with the smallest backlog both systems keep");
    let mut waiting = Vec::new();
    loop {
        let sender =
            rustix::net::socket(AddressFamily::UNIX, SocketType::STREAM, None).expect("a sender");
        rustix::io::ioctl_fionbio(&sender, true).expect("a sender that does not block");
        match rustix::net::connect(&sender, &address) {
            Ok(()) => waiting.push(sender),
            Err(Errno::AGAIN | Errno::CONNREFUSED) => break,
            Err(error) => panic!("a waiting connection: {error}"),
        }
        assert!(waiting.len() < 64, "the backlog never filled");
    }
    Full {
        _listener: listener,
        _waiting: waiting,
    }
}

fn listed(pid: u32) -> String {
    format!(
        "[{{\"id\":\"{ID}\",\"name\":\"n\",\"state\":\"running\",\"pid\":{pid},\
         \"sessionId\":\"{ID}-0000-4000-8000-000000000000\",\"startedAt\":1,\"kind\":\"bg\"}}]"
    )
}

fn send_failed(failure: &Error) {
    assert_eq!(failure.class, Class::Unavailable, "{failure}");
    assert!(
        matches!(
            failure.reason,
            Reason::Harness(HarnessReason::SendFailed { .. })
        ),
        "{failure}"
    );
}

#[test]
fn a_send_to_a_socket_that_takes_no_connection_ends_by_its_limit() {
    let stub = Stub::new();
    let pid = 7101;
    stub.answer(&listed(pid), 0);
    let _full = full_socket(&stub, pid);
    let started = Instant::now();
    let failure = stub
        .claude
        .send(ID, "hello", Duration::from_secs(1))
        .expect_err("a socket that takes no connection");
    let took = started.elapsed();
    send_failed(&failure);
    assert!(took < Duration::from_secs(2), "{took:?}");
}

struct RecordsSocketLimits {
    inner: FakePlatform,
    bound_sockets_limits: Arc<Mutex<Vec<Duration>>>,
}

macro_rules! passed_to_the_fake {
    ($(fn $name:ident($($argument:ident: $type:ty),*) -> $answer:ty;)*) => {
        $(fn $name(&self, $($argument: $type),*) -> $answer {
            self.inner.$name($($argument),*)
        })*
    };
}

impl Platform for RecordsSocketLimits {
    fn bound_sockets(&self, pid: u32, limit: Duration) -> Result<Vec<PathBuf>, Error> {
        self.bound_sockets_limits
            .lock()
            .expect("the limits")
            .push(limit);
        self.inner.bound_sockets(pid, limit)
    }

    passed_to_the_fake! {
        fn team_home() -> Result<PathBuf, Error>;
        fn machine() -> Result<String, Error>;
        fn config_dir() -> PathBuf;
        fn state_dir() -> PathBuf;
        fn data_dir() -> PathBuf;
        fn runtime_dir() -> PathBuf;
        fn temp_dir() -> PathBuf;
        fn find_program(name: &str) -> Option<PathBuf>;
        fn lock_exclusive(path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error>;
        fn append_line(path: &Path, bytes: &[u8]) -> Result<(), Error>;
        fn append_lines(path: &Path, lines: &[&[u8]]) -> Result<(), Error>;
        fn read(path: &Path) -> Result<Option<Vec<u8>>, Error>;
        fn read_tail(path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error>;
        fn replace_atomically(path: &Path, bytes: &[u8]) -> Result<(), Error>;
        fn file_state(path: &Path) -> Result<Option<FileState>, Error>;
        fn real_path(path: &Path) -> Result<Option<PathBuf>, Error>;
        fn files_in(directory: &Path) -> Result<Vec<PathBuf>, Error>;
        fn directories_in(directory: &Path) -> Result<Vec<PathBuf>, Error>;
        fn remove(path: &Path) -> Result<(), Error>;
        fn create_dir_all(path: &Path) -> Result<(), Error>;
        fn make_private(path: &Path) -> Result<(), Error>;
        fn replace_private(path: &Path, bytes: &[u8]) -> Result<(), Error>;
        fn capabilities() -> Capabilities;
        fn service_install(spec: &ServiceSpec) -> Result<(), Error>;
        fn service_uninstall(name: &str) -> Result<(), Error>;
        fn service_start(name: &str) -> Result<(), Error>;
        fn service_stop(name: &str) -> Result<(), Error>;
        fn service_restart(name: &str) -> Result<(), Error>;
        fn service_status(name: &str) -> Result<ServiceStatus, Error>;
        fn service_matches(spec: &ServiceSpec) -> Result<bool, Error>;
        fn service_environment(name: &str) -> Result<Option<Vec<(String, String)>>, Error>;
        fn service_notify(notice: Notice) -> Result<(), Error>;
        fn socket_path_max() -> usize;
        fn listen(path: &Path) -> Result<Listener, Error>;
        fn peer(stream: &UnixStream) -> Result<Peer, Error>;
        fn ancestry(pid: u32) -> Result<Vec<u32>, Error>;
        fn process_started(pid: u32) -> Result<Option<String>, Error>;
        fn spawn(spec: &ProcessSpec) -> Result<Child, Error>;
        fn signal(child: &Child, signal: Signal) -> Result<(), Error>;
        fn wait(child: &mut Child, timeout: Duration) -> Result<Option<ExitStatus>, Error>;
        fn reap(child: Child) -> Result<ExitStatus, Error>;
    }
}

#[test]
fn a_send_whose_list_took_most_of_the_limit_has_only_the_rest_for_the_socket() {
    let limits = Arc::new(Mutex::new(Vec::new()));
    let bound_sockets_limits = Arc::clone(&limits);
    let stub = Stub::on(|inner| {
        Box::new(RecordsSocketLimits {
            inner,
            bound_sockets_limits,
        })
    });
    let pid = 7102;
    stub.answer(&listed(pid), 0).delay("1.5");
    let _full = full_socket(&stub, pid);
    let started = Instant::now();
    let failure = stub
        .claude
        .send(ID, "hello", Duration::from_secs(3))
        .expect_err("a socket that takes no connection");
    let took = started.elapsed();
    send_failed(&failure);
    assert!(took >= Duration::from_millis(1500), "{took:?}");
    assert!(took < Duration::from_millis(3800), "{took:?}");
    let given = limits.lock().expect("the limits").clone();
    assert!(
        matches!(given[..], [limit] if limit <= Duration::from_millis(1500)),
        "{given:?}"
    );
}

#[test]
fn a_send_whose_bound_sockets_read_took_most_of_the_limit_has_only_the_rest_for_the_socket() {
    let pid = 7104;
    let stub = Stub::scripted(|platform| platform.delay_bound_sockets(Duration::from_millis(1500)));
    stub.answer(&listed(pid), 0);
    let _full = full_socket(&stub, pid);
    let started = Instant::now();
    let failure = stub
        .claude
        .send(ID, "hello", Duration::from_secs(3))
        .expect_err("a socket that takes no connection");
    let took = started.elapsed();
    send_failed(&failure);
    assert!(took >= Duration::from_millis(1500), "{took:?}");
    assert!(took < Duration::from_millis(3800), "{took:?}");
}

#[test]
fn a_send_whose_bound_sockets_read_outlasts_the_limit_fails_by_it() {
    let pid = 7105;
    let stub = Stub::scripted(|platform| platform.delay_bound_sockets(Duration::from_millis(1500)));
    stub.answer(&listed(pid), 0);
    let _full = full_socket(&stub, pid);
    let started = Instant::now();
    let failure = stub
        .claude
        .send(ID, "hello", Duration::from_secs(1))
        .expect_err("a read that took the whole limit");
    let took = started.elapsed();
    send_failed(&failure);
    assert!(
        failure.to_string().contains("the send's 1 s ran out"),
        "{failure}"
    );
    assert!(took < Duration::from_millis(2500), "{took:?}");
}

const SESSION_PID: u32 = 7103;

fn listen_at(path: &Path) -> std::os::unix::net::UnixListener {
    fs::create_dir_all(path.parent().expect("a directory")).expect("the socket directory");
    std::os::unix::net::UnixListener::bind(path).expect("the session's socket")
}

#[test]
fn a_send_goes_to_the_socket_the_session_bound_wherever_that_is() {
    let elsewhere = tempfile::tempdir().expect("another temporary directory");
    let bound = elsewhere
        .path()
        .join("cc-socks")
        .join(format!("{SESSION_PID}.sock"));
    let stub = Stub::scripted(|platform| {
        platform.set_bound_sockets(
            SESSION_PID,
            vec![PathBuf::from("/x/other.sock"), bound.clone()],
        );
    });
    assert!(!bound.starts_with(&stub.claude.places().sockets));
    stub.answer(&listed(SESSION_PID), 0);
    let listener = listen_at(&bound);
    let heard = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().expect("a send");
        let mut line = String::new();
        std::io::Read::read_to_string(&mut stream, &mut line).expect("the sent line");
        line
    });
    stub.claude.send(ID, "hello", LIMIT).expect("the send");
    assert!(heard.join().expect("the listener").contains("hello"));
}

#[test]
fn a_send_with_no_socket_found_names_where_it_looked() {
    let stub = Stub::scripted(|platform| {
        platform.set_bound_sockets(SESSION_PID, vec![PathBuf::from("/x/other.sock")]);
    });
    stub.answer(&listed(SESSION_PID), 0);
    let failure = stub
        .claude
        .send(ID, "hello", LIMIT)
        .expect_err("no socket anywhere");
    send_failed(&failure);
    let derived = send::socket(stub.claude.places(), SESSION_PID);
    let text = failure.to_string();
    assert!(text.contains(&derived.display().to_string()), "{text}");
    assert!(
        text.contains(
            "process 7103 has bound no socket named 7103.sock (it has bound: /x/other.sock)"
        ),
        "{text}"
    );
}

#[test]
fn a_bound_sockets_read_that_failed_is_named_once_with_the_socket_tried() {
    let stub = Stub::scripted(|platform| platform.fail_next_bound_sockets());
    stub.answer(&listed(SESSION_PID), 0);
    let failure = stub
        .claude
        .send(ID, "hello", LIMIT)
        .expect_err("no socket anywhere");
    send_failed(&failure);
    let derived = send::socket(stub.claude.places(), SESSION_PID);
    let text = failure.to_string();
    assert!(text.contains(&derived.display().to_string()), "{text}");
    assert_eq!(text.matches("could not be read").count(), 1, "{text}");
    assert!(
        text.contains("the sockets process 7103 has bound could not be read: "),
        "{text}"
    );
    assert!(!text.contains("peer's credentials"), "{text}");
}
