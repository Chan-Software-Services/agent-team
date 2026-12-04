#![cfg(feature = "contract-suite")]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "the contract suite is test code, whose failed check panics"
)]

use std::env;
use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::{self, Child, Command};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use team_model::error::{Class, Error, FileAction, Reason};
use tempfile::TempDir;

use crate::watch::DEFAULT_INTERVAL;
use crate::{
    AFTER_TERMINATE, Capabilities, Environment, Platform, ProcessSpec, ServiceSpec, ServiceStatus,
    Signal, Stdio, UnixStream,
};

pub const CHILD_CASE: &str = "TEAM_PLATFORM_CONTRACT_CHILD";
const CHILD_ROOT: &str = "TEAM_PLATFORM_CONTRACT_ROOT";
const CHILD_FILE: &str = "TEAM_PLATFORM_CONTRACT_FILE";
const CHILD_MARK: &str = "TEAM_PLATFORM_CONTRACT_MARK";
const CASE_APPEND_FOREVER: &str = "append-forever";
const CASE_APPEND_MANY: &str = "append-many";
const KILL_ROUNDS: usize = 4;
const KILLED_LINE_PADDING: usize = 2000;
const INTERLEAVE_LINES: usize = 300;
const INTERLEAVE_LINE_BYTES: usize = 4000;
const REPLACE_BYTES: usize = 256 * 1024;
const REPLACE_ROUNDS: usize = 200;
const CHILD_PATIENCE: Duration = Duration::from_secs(60);
const SHORT_WAIT: Duration = Duration::from_millis(150);
const TEAM_HOME_FIX: &str = "name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home";

pub trait Subject {
    type Platform: Platform + Sync;
    const INSTALL_STARTS: bool = false;
    fn platform(root: &Path, environment: Environment) -> Result<Self::Platform, Error>;
    fn service_platform(root: &Path) -> Result<Self::Platform, String>;
}

#[macro_export]
macro_rules! contract_suite {
    ($subject:ty) => {
        #[test]
        fn lockers_exclude_each_other() {
            $crate::contract::lockers_exclude_each_other::<$subject>();
        }

        #[test]
        fn a_wait_ends_as_conflict() {
            $crate::contract::a_wait_ends_as_conflict::<$subject>();
        }

        #[test]
        fn a_waiter_takes_the_lock_once_released() {
            $crate::contract::a_waiter_takes_the_lock_once_released::<$subject>();
        }

        #[test]
        fn a_killed_appender_tears_at_most_its_last_line() {
            $crate::contract::a_killed_appender_tears_at_most_its_last_line::<$subject>(
                &$crate::contract::test_name(
                    module_path!(),
                    "a_killed_appender_tears_at_most_its_last_line",
                ),
            );
        }

        #[test]
        fn two_processes_appends_never_interleave() {
            $crate::contract::two_processes_appends_never_interleave::<$subject>(
                &$crate::contract::test_name(
                    module_path!(),
                    "two_processes_appends_never_interleave",
                ),
            );
        }

        #[test]
        fn an_appended_line_holds_no_newline() {
            $crate::contract::an_appended_line_holds_no_newline::<$subject>();
        }

        #[test]
        fn appended_lines_land_together_or_not_at_all() {
            $crate::contract::appended_lines_land_together_or_not_at_all::<$subject>();
        }

        #[test]
        fn an_unwritable_path_is_unavailable() {
            $crate::contract::an_unwritable_path_is_unavailable::<$subject>();
        }

        #[test]
        fn reads_give_the_file_or_none() {
            $crate::contract::reads_give_the_file_or_none::<$subject>();
        }

        #[test]
        fn replace_atomically_leaves_old_or_new() {
            $crate::contract::replace_atomically_leaves_old_or_new::<$subject>();
        }

        #[test]
        fn team_home_follows_its_rules() {
            $crate::contract::team_home_follows_its_rules::<$subject>();
        }

        #[test]
        fn machine_follows_its_rules() {
            $crate::contract::machine_follows_its_rules::<$subject>();
        }

        #[test]
        fn paths_follow_the_environment() {
            $crate::contract::paths_follow_the_environment::<$subject>();
        }

        #[test]
        fn capabilities_report_every_group() {
            $crate::contract::capabilities_report_every_group::<$subject>();
        }

        #[test]
        fn a_spawned_tree_is_signalled_and_reaped_whole() {
            $crate::contract::a_spawned_tree_is_signalled_and_reaped_whole::<$subject>();
        }

        #[test]
        fn a_wait_past_its_timeout_leaves_the_child_running() {
            $crate::contract::a_wait_past_its_timeout_leaves_the_child_running::<$subject>();
        }

        #[test]
        fn a_finished_child_gives_its_captured_output_and_status() {
            $crate::contract::a_finished_child_gives_its_captured_output_and_status::<$subject>();
        }

        #[test]
        fn a_finish_past_its_limit_stops_the_child() {
            $crate::contract::a_finish_past_its_limit_stops_the_child::<$subject>();
        }

        #[test]
        fn a_finish_past_its_limit_kills_a_lingering_grandchild() {
            $crate::contract::a_finish_past_its_limit_kills_a_lingering_grandchild::<$subject>();
        }

        #[test]
        fn a_processs_ancestry_runs_through_its_parents() {
            $crate::contract::a_processs_ancestry_runs_through_its_parents::<$subject>();
        }

        #[test]
        fn the_socket_names_its_peers_uid_and_pid() {
            $crate::contract::the_socket_names_its_peers_uid_and_pid::<$subject>();
        }

        #[test]
        fn a_socket_path_past_the_limit_is_refused() {
            $crate::contract::a_socket_path_past_the_limit_is_refused::<$subject>();
        }

        #[test]
        fn a_stale_socket_is_replaced_and_a_served_one_refused() {
            $crate::contract::a_stale_socket_is_replaced_and_a_served_one_refused::<$subject>();
        }

        #[test]
        fn a_watched_files_append_replace_and_removal_each_show_once() {
            $crate::contract::a_watched_files_append_replace_and_removal_each_show_once::<
                $subject,
            >();
        }

        #[test]
        fn a_service_name_is_checked_and_an_unknown_one_not_installed() {
            $crate::contract::a_service_name_is_checked_and_an_unknown_one_not_installed::<
                $subject,
            >();
        }

        #[test]
        fn an_installed_service_reads_back() {
            $crate::contract::an_installed_service_reads_back::<$subject>();
        }
    };
}

#[must_use]
pub fn test_name(module_path: &str, function: &str) -> String {
    match module_path.split_once("::") {
        Some((_crate_name, inner)) => format!("{inner}::{function}"),
        None => function.to_owned(),
    }
}

fn root() -> TempDir {
    tempfile::tempdir().expect("a temporary directory")
}

fn platform<S: Subject>(root: &Path) -> S::Platform {
    S::platform(root, Environment::inside(root)).expect("the subject's platform")
}

fn platform_with<S: Subject>(root: &Path, environment: Environment) -> S::Platform {
    S::platform(root, environment).expect("the subject's platform")
}

pub fn lockers_exclude_each_other<S: Subject>() {
    let root = root();
    let first = platform::<S>(root.path());
    let second = platform::<S>(root.path());
    let path = root.path().join("ledger.jsonl.lock");
    let held = first.lock_exclusive(&path, None).expect("the first lock");
    let refused = second
        .lock_exclusive(&path, Some(Duration::ZERO))
        .expect_err("a second locker is excluded");
    assert_eq!(refused.class, Class::Conflict);
    drop(held);
    let taken = second
        .lock_exclusive(&path, Some(Duration::ZERO))
        .expect("the lock once released");
    first
        .lock_exclusive(&path, Some(Duration::ZERO))
        .expect_err("the first locker is excluded in turn");
    drop(taken);
}

pub fn a_wait_ends_as_conflict<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let path = root.path().join("held.lock");
    let _held = subject.lock_exclusive(&path, None).expect("the lock");
    let started = Instant::now();
    let refused = subject
        .lock_exclusive(&path, Some(SHORT_WAIT))
        .expect_err("a wait past the holder");
    assert!(
        started.elapsed() >= SHORT_WAIT,
        "the locker waited its wait"
    );
    assert_eq!(refused.class, Class::Conflict);
    assert_eq!(
        refused.reason,
        Reason::LockWaitExpired {
            path,
            wait: SHORT_WAIT
        }
    );
}

pub fn a_waiter_takes_the_lock_once_released<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let path = root.path().join("passed.lock");
    let held = subject.lock_exclusive(&path, None).expect("the lock");
    thread::scope(|scope| {
        let waiter = scope.spawn(|| subject.lock_exclusive(&path, None).map(drop));
        thread::sleep(SHORT_WAIT);
        assert!(!waiter.is_finished(), "the waiter waits for the holder");
        drop(held);
        waiter
            .join()
            .expect("the waiter's thread")
            .expect("the waiter takes the lock");
    });
}

fn spawn_child(test_name: &str, case: &str, root: &Path, file: &Path, mark: char) -> Child {
    Command::new(env::current_exe().expect("the test binary"))
        .args([test_name, "--exact", "--nocapture", "--test-threads=1"])
        .env(CHILD_CASE, case)
        .env(CHILD_ROOT, root)
        .env(CHILD_FILE, file)
        .env(CHILD_MARK, mark.to_string())
        .spawn()
        .expect("the child test process")
}

fn child_case() -> Option<(String, PathBuf, PathBuf, char)> {
    let case = env::var(CHILD_CASE).ok()?;
    let root = PathBuf::from(env::var_os(CHILD_ROOT).expect("the child's root"));
    let file = PathBuf::from(env::var_os(CHILD_FILE).expect("the child's file"));
    let mark = env::var(CHILD_MARK)
        .expect("the child's mark")
        .chars()
        .next()
        .expect("a mark");
    Some((case, root, file, mark))
}

fn killed_line(mark: char, number: usize) -> String {
    format!("{mark}:{number:010}:{}", "x".repeat(KILLED_LINE_PADDING))
}

fn is_killed_line(line: &str) -> bool {
    let mut parts = line.splitn(3, ':');
    let mark = parts.next().unwrap_or_default();
    let number = parts.next().unwrap_or_default();
    let padding = parts.next().unwrap_or_default();
    mark.len() == 1
        && number.len() == 10
        && number.bytes().all(|byte| byte.is_ascii_digit())
        && padding.len() == KILLED_LINE_PADDING
        && padding.bytes().all(|byte| byte == b'x')
}

fn file_length(path: &Path) -> u64 {
    fs::metadata(path)
        .map(|metadata| metadata.len())
        .unwrap_or(0)
}

pub fn a_killed_appender_tears_at_most_its_last_line<S: Subject>(test_name: &str) {
    if let Some((case, root, file, mark)) = child_case() {
        assert_eq!(case, CASE_APPEND_FOREVER);
        let subject = platform::<S>(&root);
        for number in 0..=usize::MAX {
            subject
                .append_line(&file, killed_line(mark, number).as_bytes())
                .expect("the child's append");
        }
        return;
    }
    let root = root();
    for (round, mark) in ('a'..).take(KILL_ROUNDS).enumerate() {
        let file = root.path().join(format!("ledger-{mark}.jsonl"));
        let mut child = spawn_child(test_name, CASE_APPEND_FOREVER, root.path(), &file, mark);
        let started = Instant::now();
        let wanted = u64::try_from(KILLED_LINE_PADDING * (round + 1) * 8).unwrap_or(0);
        while file_length(&file) < wanted {
            if let Some(status) = child.try_wait().expect("the child's status") {
                panic!("the appending child ended by itself: {status}");
            }
            assert!(
                started.elapsed() < CHILD_PATIENCE,
                "the child appended too little"
            );
            thread::sleep(Duration::from_millis(1));
        }
        child.kill().expect("SIGKILL to the child");
        let status = child.wait().expect("the killed child");
        assert!(!status.success(), "the child was killed, not ended");
        let bytes = fs::read(&file).expect("the appended file");
        let whole_end = bytes
            .iter()
            .rposition(|byte| *byte == b'\n')
            .map_or(0, |newline| newline + 1);
        let (whole, last) = bytes.split_at(whole_end);
        let text = std::str::from_utf8(whole).expect("text");
        let mut count = 0;
        for line in text.lines() {
            assert!(
                is_killed_line(line),
                "a torn line before the last: {line:.40}"
            );
            count += 1;
        }
        assert!(
            killed_line(mark, count).as_bytes().starts_with(last),
            "the last line is neither whole nor a prefix of the line being written"
        );
    }
}

pub fn two_processes_appends_never_interleave<S: Subject>(test_name: &str) {
    if let Some((case, root, file, mark)) = child_case() {
        assert_eq!(case, CASE_APPEND_MANY);
        let subject = platform::<S>(&root);
        let line = mark.to_string().repeat(INTERLEAVE_LINE_BYTES);
        for _ in 0..INTERLEAVE_LINES {
            subject
                .append_line(&file, line.as_bytes())
                .expect("the child's append");
        }
        return;
    }
    let root = root();
    let file = root.path().join("ledger.jsonl");
    let children =
        ['a', 'b'].map(|mark| spawn_child(test_name, CASE_APPEND_MANY, root.path(), &file, mark));
    for mut child in children {
        assert!(
            child.wait().expect("the child").success(),
            "the child appended"
        );
    }
    let text = fs::read_to_string(&file).expect("the appended file");
    let mut counts = [0_usize; 2];
    for line in text.lines() {
        let whole_a = line.len() == INTERLEAVE_LINE_BYTES && line.bytes().all(|byte| byte == b'a');
        let whole_b = line.len() == INTERLEAVE_LINE_BYTES && line.bytes().all(|byte| byte == b'b');
        assert!(whole_a || whole_b, "an interleaved line: {line:.40}");
        counts[usize::from(whole_b)] += 1;
    }
    assert_eq!(counts, [INTERLEAVE_LINES, INTERLEAVE_LINES]);
}

pub fn an_appended_line_holds_no_newline<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let file = root.path().join("ledger.jsonl");
    let refused = subject
        .append_line(&file, b"{\"kind\":\"a\"}\n{\"kind\":\"b\"}")
        .expect_err("a line with a newline");
    assert_eq!(refused.class, Class::Bug);
    assert_eq!(refused.reason, Reason::LineHoldsNewline(file.clone()));
    subject
        .append_line(&file, b"{\"kind\":\"a\"}")
        .expect("a line");
    subject
        .append_line(&file, b"{\"kind\":\"b\"}")
        .expect("a second line");
    assert_eq!(
        subject.read(&file).expect("the file"),
        Some(b"{\"kind\":\"a\"}\n{\"kind\":\"b\"}\n".to_vec())
    );
}

pub fn appended_lines_land_together_or_not_at_all<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let file = root.path().join("ledger.jsonl");
    subject
        .append_line(&file, b"{\"kind\":\"a\"}")
        .expect("a line");
    let refused = subject
        .append_lines(&file, &[b"{\"kind\":\"b\"}", b"{\"kind\":\"c\"}\n"])
        .expect_err("a batch with a newline in a line");
    assert_eq!(refused.class, Class::Bug);
    assert_eq!(refused.reason, Reason::LineHoldsNewline(file.clone()));
    assert_eq!(
        subject.read(&file).expect("the file"),
        Some(b"{\"kind\":\"a\"}\n".to_vec())
    );
    subject
        .append_lines(&file, &[b"{\"kind\":\"b\"}", b"{\"kind\":\"c\"}"])
        .expect("two lines");
    subject.append_lines(&file, &[]).expect("no lines");
    assert_eq!(
        subject.read(&file).expect("the file"),
        Some(b"{\"kind\":\"a\"}\n{\"kind\":\"b\"}\n{\"kind\":\"c\"}\n".to_vec())
    );
    let missing = root.path().join("missing").join("ledger.jsonl");
    let unwritable = subject
        .append_lines(&missing, &[b"x"])
        .expect_err("an append under a missing directory");
    assert_eq!(unwritable.class, Class::Unavailable);
}

pub fn an_unwritable_path_is_unavailable<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let missing = root.path().join("missing").join("ledger.jsonl");
    for refused in [
        subject.append_line(&missing, b"x").expect_err("an append"),
        subject
            .replace_atomically(&missing, b"x")
            .expect_err("a replace"),
        subject
            .lock_exclusive(&missing, None)
            .map(drop)
            .expect_err("a lock"),
    ] {
        assert_eq!(refused.class, Class::Unavailable);
        assert!(
            matches!(&refused.reason, Reason::PathUnavailable { path, .. } if *path == missing),
            "the refusal names the path: {refused}"
        );
    }
}

pub fn reads_give_the_file_or_none<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let file = root.path().join("ledger.jsonl");
    assert_eq!(subject.read(&file).expect("a missing file"), None);
    assert_eq!(subject.read_tail(&file, 4).expect("a missing file"), None);
    subject.append_line(&file, b"first").expect("a line");
    subject.append_line(&file, b"second").expect("a line");
    assert_eq!(
        subject.read(&file).expect("the file"),
        Some(b"first\nsecond\n".to_vec())
    );
    assert_eq!(
        subject.read_tail(&file, 7).expect("the tail"),
        Some(b"second\n".to_vec())
    );
    assert_eq!(
        subject.read_tail(&file, 100).expect("the whole file"),
        Some(b"first\nsecond\n".to_vec())
    );
    assert_eq!(
        subject.read_tail(&file, 0).expect("no bytes"),
        Some(Vec::new())
    );
}

pub fn replace_atomically_leaves_old_or_new<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let file = root.path().join("lifecycle.json");
    let old = vec![b'o'; REPLACE_BYTES];
    let new = vec![b'n'; REPLACE_BYTES];
    subject
        .replace_atomically(&file, &old)
        .expect("the first content");
    thread::scope(|scope| {
        let writer = scope.spawn(|| {
            for round in 0..REPLACE_ROUNDS {
                let content = if round % 2 == 0 { &new } else { &old };
                subject
                    .replace_atomically(&file, content)
                    .expect("a replace");
            }
        });
        let mut reads = 0_usize;
        while !writer.is_finished() || reads == 0 {
            let seen = fs::read(&file).expect("the replaced file is always there");
            assert!(
                seen == old || seen == new,
                "a mixed content of {} bytes",
                seen.len()
            );
            reads += 1;
        }
        writer.join().expect("the writer");
    });
    assert_eq!(subject.read(&file).expect("the last content"), Some(old));
    let names: Vec<OsString> = fs::read_dir(root.path())
        .expect("the root")
        .map(|entry| entry.expect("an entry").file_name())
        .collect();
    assert_eq!(
        names,
        [OsString::from("lifecycle.json")],
        "no temporary file is left"
    );
}

fn write_setting(environment: &Environment, name: &str, content: &str) {
    let config = environment.config_dir();
    fs::create_dir_all(&config).expect("the config directory");
    fs::write(config.join(name), content).expect("the setting");
}

fn team_home_of<S: Subject>(root: &Path, environment: Environment) -> Result<PathBuf, Error> {
    platform_with::<S>(root, environment).team_home()
}

pub fn team_home_follows_its_rules<S: Subject>() {
    let root = root();
    let base = Environment::inside(root.path());
    let home = base.home.clone();
    fs::create_dir_all(home.join("agent-team-records")).expect("the records");
    let named = root.path().join("named-records");
    fs::create_dir_all(&named).expect("the named records");

    let unnamed = team_home_of::<S>(root.path(), base.clone()).expect_err("nothing names one");
    assert_eq!(unnamed.class, Class::Refused);
    assert_eq!(
        unnamed.to_string(),
        format!(
            "neither TEAM_HOME nor ~/.config/agent-team/home names the team home; {TEAM_HOME_FIX}"
        )
    );

    let from_variable = Environment {
        team_home: Some(named.clone().into_os_string()),
        ..base.clone()
    };
    assert_eq!(
        team_home_of::<S>(root.path(), from_variable.clone()).expect("the variable"),
        named
    );

    write_setting(&base, "home", "agent-team-records\nignored\n");
    assert_eq!(
        team_home_of::<S>(root.path(), base.clone()).expect("the setting"),
        home.join("agent-team-records")
    );
    assert_eq!(
        team_home_of::<S>(root.path(), from_variable).expect("the variable over the setting"),
        named
    );
    let empty_variable = Environment {
        team_home: Some(OsString::new()),
        ..base.clone()
    };
    assert_eq!(
        team_home_of::<S>(root.path(), empty_variable).expect("an empty variable is unset"),
        home.join("agent-team-records")
    );

    write_setting(&base, "home", &format!("{}\n", named.display()));
    assert_eq!(
        team_home_of::<S>(root.path(), base.clone()).expect("an absolute setting"),
        named
    );

    write_setting(&base, "home", "\n");
    let empty = team_home_of::<S>(root.path(), base.clone()).expect_err("an empty setting");
    assert_eq!(empty.class, Class::Refused);
    assert_eq!(
        empty.to_string(),
        format!("the setting ~/.config/agent-team/home names no team home; {TEAM_HOME_FIX}")
    );

    write_setting(&base, "home", "gone");
    let gone = team_home_of::<S>(root.path(), base).expect_err("a setting naming no directory");
    assert_eq!(gone.class, Class::Refused);
    assert_eq!(
        gone.to_string(),
        format!(
            "the team home {}, named by ~/.config/agent-team/home, is not a directory; {TEAM_HOME_FIX}",
            home.join("gone").display()
        )
    );
}

pub fn machine_follows_its_rules<S: Subject>() {
    let root = root();
    let environment = Environment::inside(root.path());
    let subject = platform::<S>(root.path());
    let unnamed = subject.machine().expect_err("no machine file");
    assert_eq!(unnamed.class, Class::Refused);
    assert_eq!(unnamed.reason, Reason::MachineUnnamed);
    write_setting(&environment, "machine", "home-pc\nlaptop\n");
    assert_eq!(subject.machine().expect("the name"), "home-pc");
    write_setting(&environment, "machine", "Home PC\n");
    assert_eq!(
        subject.machine().expect_err("not kebab case").reason,
        Reason::InvalidMachineName("Home PC".to_owned())
    );
}

pub fn paths_follow_the_environment<S: Subject>() {
    let root = root();
    let environment = Environment::inside(root.path());
    let subject = platform::<S>(root.path());
    let home = &environment.home;
    assert_eq!(subject.config_dir(), home.join(".config/agent-team"));
    assert_eq!(subject.state_dir(), home.join(".local/state/agent-team"));
    assert_eq!(subject.runtime_dir(), root.path().join("run/agent-team"));
    assert_eq!(subject.temp_dir(), root.path().join("tmp"));
}

pub fn capabilities_report_every_group<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let reported = subject.capabilities();
    assert_eq!(
        reported,
        Capabilities {
            service_survives_logout: reported.service_survives_logout,
            ..Capabilities::ALL
        }
    );
}

fn shell(script: &str, words: &[&OsString]) -> ProcessSpec {
    let mut args = vec![
        OsString::from("-c"),
        OsString::from(script),
        OsString::from("sh"),
    ];
    args.extend(words.iter().map(|word| (*word).clone()));
    ProcessSpec::new("/bin/sh").args(args)
}

fn process_exists(pid: u32) -> bool {
    Command::new("kill")
        .args(["-0", &pid.to_string()])
        .stderr(process::Stdio::null())
        .status()
        .expect("kill -0 runs")
        .success()
}

fn until<T>(what: &str, mut check: impl FnMut() -> Option<T>) -> T {
    let deadline = Instant::now() + CHILD_PATIENCE;
    loop {
        if let Some(value) = check() {
            return value;
        }
        assert!(
            Instant::now() < deadline,
            "{what} within {CHILD_PATIENCE:?}"
        );
        thread::sleep(Duration::from_millis(10));
    }
}

pub fn a_spawned_tree_is_signalled_and_reaped_whole<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let record = root.path().join("grandchild");
    let mut child = subject
        .spawn(&shell(
            "sleep 600 & echo $! > \"$1.part\" && mv \"$1.part\" \"$1\"; wait",
            &[&record.clone().into_os_string()],
        ))
        .expect("the child spawns");
    let grandchild: u32 = until("the grandchild's pid", || {
        fs::read_to_string(&record)
            .ok()
            .and_then(|text| text.trim().parse().ok())
    });
    assert!(process_exists(grandchild), "the grandchild runs");
    subject
        .signal(&child, Signal::Kill)
        .expect("the group is signalled");
    let waited = subject
        .wait(&mut child, CHILD_PATIENCE)
        .expect("the wait")
        .expect("the child ends within the wait");
    assert_eq!(waited.signal(), Some(9));
    let status = subject.reap(child).expect("the child is reaped");
    assert_eq!(status.signal(), Some(9));
    until("the grandchild gone", || {
        (!process_exists(grandchild)).then_some(())
    });
}

pub fn a_wait_past_its_timeout_leaves_the_child_running<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let mut child = subject
        .spawn(&shell("exec sleep 600", &[]))
        .expect("the child spawns");
    let started = Instant::now();
    let waited = subject.wait(&mut child, SHORT_WAIT).expect("the wait");
    assert_eq!(waited, None);
    assert!(
        started.elapsed() >= SHORT_WAIT,
        "the wait lasts its timeout"
    );
    assert!(process_exists(child.id()), "the child still runs");
    subject
        .signal(&child, Signal::Terminate)
        .expect("the group is signalled");
    let status = subject.reap(child).expect("the child is reaped");
    assert_eq!(status.signal(), Some(15));

    let mut ending = subject
        .spawn(&shell("exit 3", &[]))
        .expect("the child spawns");
    let ended = subject
        .wait(&mut ending, CHILD_PATIENCE)
        .expect("the wait")
        .expect("the child ends within the wait");
    assert_eq!(ended.code(), Some(3));
    assert_eq!(subject.reap(ending).expect("the reap").code(), Some(3));
}

fn captured(script: &str, words: &[&OsString]) -> ProcessSpec {
    ProcessSpec {
        stdout: Stdio::Capture,
        stderr: Stdio::Capture,
        ..shell(script, words)
    }
}

pub fn a_finished_child_gives_its_captured_output_and_status<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let child = subject
        .spawn(&captured("echo out; echo err >&2; exit 4", &[]))
        .expect("the child spawns");
    let finished = subject
        .finish(child, Some(CHILD_PATIENCE))
        .expect("the finish");
    assert_eq!(finished.status.and_then(|status| status.code()), Some(4));
    assert_eq!(finished.stdout, "out\n");
    assert_eq!(finished.stderr, "err\n");

    let child = subject
        .spawn(&captured(
            "i=0; while [ $i -lt 4000 ]; do echo 0123456789012345678901234567890123456789012345678; i=$((i+1)); done; echo done >&2",
            &[],
        ))
        .expect("the child spawns");
    let finished = subject.finish(child, None).expect("the finish");
    assert_eq!(finished.status.and_then(|status| status.code()), Some(0));
    assert_eq!(finished.stdout.len(), 4000 * 50);
    assert_eq!(finished.stderr, "done\n");

    let refused = subject
        .spawn(&ProcessSpec {
            stdin: Stdio::Capture,
            ..shell("exit 0", &[])
        })
        .expect_err("a captured stdin");
    assert!(
        matches!(refused.reason, Reason::SpawnFailed { .. }),
        "{refused}"
    );
}

pub fn a_finish_past_its_limit_stops_the_child<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let child = subject
        .spawn(&captured("echo started; exec sleep 600", &[]))
        .expect("the child spawns");
    let id = child.id();
    let started = Instant::now();
    let finished = subject.finish(child, Some(SHORT_WAIT)).expect("the finish");
    assert_eq!(finished.status, None);
    assert!(
        started.elapsed() >= SHORT_WAIT,
        "the finish lasts its limit"
    );
    assert!(
        started.elapsed() < AFTER_TERMINATE,
        "a child that ends on TERM is not waited for past it"
    );
    assert_eq!(finished.stdout, "started\n");
    assert!(!process_exists(id), "the child is gone");
}

pub fn a_finish_past_its_limit_kills_a_lingering_grandchild<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let record = root.path().join("grandchild");
    let child = subject
        .spawn(&captured(
            "trap '' TERM; sleep 600 & echo $! > \"$1.part\" && mv \"$1.part\" \"$1\"; echo started; wait",
            &[&record.clone().into_os_string()],
        ))
        .expect("the child spawns");
    let id = child.id();
    let grandchild: u32 = until("the grandchild's pid", || {
        fs::read_to_string(&record)
            .ok()
            .and_then(|text| text.trim().parse().ok())
    });
    let started = Instant::now();
    let finished = subject.finish(child, Some(SHORT_WAIT)).expect("the finish");
    assert_eq!(finished.status, None);
    assert!(
        started.elapsed() < AFTER_TERMINATE + CHILD_PATIENCE,
        "the finish ends though the child ignores TERM"
    );
    assert_eq!(finished.stdout, "started\n");
    assert!(!process_exists(id), "the child is gone");
    until("the grandchild gone", || {
        (!process_exists(grandchild)).then_some(())
    });
}

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_io()
        .enable_time()
        .build()
        .expect("a tokio runtime")
}

fn mode(path: &Path) -> u32 {
    fs::symlink_metadata(path)
        .expect("the path's metadata")
        .permissions()
        .mode()
        & 0o777
}

pub fn a_processs_ancestry_runs_through_its_parents<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let child = subject
        .spawn(&shell("exec sleep 600", &[]))
        .expect("the child spawns");
    let ancestry = subject.ancestry(child.id());
    subject
        .signal(&child, Signal::Terminate)
        .expect("the group is signalled");
    subject.reap(child).expect("the child is reaped");
    let ancestry = ancestry.expect("the child's ancestry");
    assert_eq!(ancestry.get(1), Some(&process::id()), "{ancestry:?}");
    let own = subject
        .ancestry(process::id())
        .expect("the test's own ancestry");
    assert_eq!(
        ancestry[1..],
        own[..],
        "the child's parents are the test's line"
    );
    let mut distinct = own.clone();
    distinct.sort_unstable();
    distinct.dedup();
    assert_eq!(distinct.len(), own.len(), "no pid twice: {own:?}");
    let gone = subject
        .ancestry(u32::try_from(i32::MAX).expect("a pid"))
        .expect_err("no process has that pid");
    assert_eq!(gone.class, Class::Unavailable);
}

pub fn the_socket_names_its_peers_uid_and_pid<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let directory = subject.runtime_dir();
    let path = directory.join("teamd-contract.sock");
    let listener = subject.listen(&path).expect("the socket listens");
    assert_eq!(listener.path(), path);
    assert_eq!(mode(&directory), 0o700);
    assert_eq!(mode(&path), 0o600);
    let owner = fs::metadata(root.path())
        .expect("the root's metadata")
        .uid();
    runtime().block_on(async {
        let listener = listener.into_tokio().expect("a tokio listener");
        let _client = UnixStream::connect(&path)
            .await
            .expect("the client connects");
        let (server, _) = listener.accept().await.expect("the server accepts");
        let peer = subject.peer(&server).expect("the peer's credentials");
        assert_eq!(peer.uid, owner);
        assert_eq!(peer.pid, Some(process::id()));
    });
}

pub fn a_socket_path_past_the_limit_is_refused<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let limit = subject.socket_path_max();
    let base = root.path().join("s");
    let padding = (limit + 1).saturating_sub(base.as_os_str().len());
    let path = PathBuf::from(format!("{}{}", base.display(), "x".repeat(padding)));
    assert_eq!(path.as_os_str().len(), limit + 1);
    let refused = subject.listen(&path).expect_err("a long path is refused");
    assert_eq!(refused.class, Class::Unavailable);
    assert_eq!(
        refused.reason,
        Reason::SocketPathTooLong {
            path: path.clone(),
            limit
        }
    );
    assert_eq!(
        refused.to_string(),
        format!(
            "the socket path {} is longer than a Unix socket takes ({limit} bytes)",
            path.display()
        )
    );
    assert!(!path.exists(), "nothing is bound");
}

pub fn a_stale_socket_is_replaced_and_a_served_one_refused<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let path = subject.runtime_dir().join("teamd-contract.sock");
    drop(subject.listen(&path).expect("the first listener"));
    assert!(path.exists(), "the stale socket file stays");
    until("no process answers on the dropped socket", || {
        std::os::unix::net::UnixStream::connect(&path)
            .err()
            .filter(|error| error.kind() == std::io::ErrorKind::ConnectionRefused)
    });
    let serving = subject.listen(&path).expect("a stale socket is replaced");
    let refused = subject
        .listen(&path)
        .expect_err("a served socket is not replaced");
    assert_eq!(refused.class, Class::Conflict);
    assert_eq!(refused.reason, Reason::SocketServed(path.clone()));
    drop(serving);

    let plain = root.path().join("plain");
    fs::write(&plain, "not a socket").expect("a plain file");
    let refused = subject.listen(&plain).expect_err("a plain file is kept");
    assert_eq!(refused.class, Class::Unavailable);
    assert_eq!(
        refused.reason,
        Reason::PathUnavailable {
            action: FileAction::Listen,
            path: plain.clone(),
            cause: "it is not a socket".to_owned(),
        }
    );
    assert_eq!(
        fs::read_to_string(&plain).expect("the plain file"),
        "not a socket"
    );
}

pub fn a_watched_files_append_replace_and_removal_each_show_once<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let file = root.path().join("outbox.jsonl");
    let still = root.path().join("still.jsonl");
    let absent = root.path().join("absent.jsonl");
    fs::write(&file, "one\n").expect("the watched file");
    fs::write(&still, "still\n").expect("the unchanged file");
    let mut watch = subject
        .watch(&[file.clone(), still.clone(), absent], DEFAULT_INTERVAL)
        .expect("the watch");
    assert_eq!(watch.interval(), DEFAULT_INTERVAL);
    assert_eq!(watch.changes(), Vec::<PathBuf>::new());
    subject.append_line(&file, b"two").expect("the append");
    assert_eq!(watch.changes(), vec![file.clone()]);
    assert_eq!(watch.changes(), Vec::<PathBuf>::new());
    subject
        .replace_atomically(&file, b"one\ntwo\n")
        .expect("the replace");
    assert_eq!(watch.changes(), vec![file.clone()]);
    assert_eq!(watch.changes(), Vec::<PathBuf>::new());
    fs::remove_file(&file).expect("the removal");
    assert_eq!(watch.changes(), vec![file.clone()]);
    assert_eq!(watch.changes(), Vec::<PathBuf>::new());
}

pub fn a_service_name_is_checked_and_an_unknown_one_not_installed<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    for name in ["", ".hidden", "../escape", "a b", "a/b"] {
        let refused = subject
            .service_status(name)
            .expect_err("a bad name is refused");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(refused.reason, Reason::InvalidServiceName(name.to_owned()));
        let refused = subject
            .service_environment(name)
            .expect_err("a bad name is refused");
        assert_eq!(refused.reason, Reason::InvalidServiceName(name.to_owned()));
    }
    let name = "agent-team-contract-unknown";
    assert_eq!(
        subject.service_environment(name).expect("the environment"),
        None
    );
    assert_eq!(
        subject.service_status(name).expect("the status"),
        ServiceStatus::NOT_INSTALLED
    );
    for refused in [
        subject.service_start(name),
        subject.service_stop(name),
        subject.service_restart(name),
    ] {
        let refused = refused.expect_err("an unknown service is refused");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(refused.reason, Reason::ServiceNotInstalled(name.to_owned()));
    }
    subject
        .service_uninstall(name)
        .expect("uninstalling an unknown service does nothing");
}

struct Installed<'platform, P: Platform> {
    platform: &'platform P,
    name: String,
}

impl<P: Platform> Drop for Installed<'_, P> {
    fn drop(&mut self) {
        let _ = self.platform.service_uninstall(&self.name);
    }
}

pub fn an_installed_service_reads_back<S: Subject>() {
    let root = root();
    let subject = match S::service_platform(root.path()) {
        Ok(subject) => subject,
        Err(reason) => {
            eprintln!("skipped: {reason}");
            return;
        }
    };
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("a clock after 1970")
        .subsec_nanos();
    let name = format!("agent-team-contract-{}-{nanos}", process::id());
    assert_eq!(
        subject.service_status(&name).expect("the status"),
        ServiceStatus::NOT_INSTALLED
    );
    let spec = ServiceSpec {
        name: name.clone(),
        description: "agent-team's contract suite, 100% temporary".to_owned(),
        program: PathBuf::from("/bin/sh"),
        args: vec!["-c".to_owned(), "exec sleep 600".to_owned()],
        environment: vec![
            ("AGENT_TEAM_CONTRACT".to_owned(), "1".to_owned()),
            (
                "AGENT_TEAM_WORDS".to_owned(),
                "a b \"c\" 100% $d \\e\tf".to_owned(),
            ),
        ],
        working_directory: Some(root.path().to_path_buf()),
    };
    assert!(!subject.service_matches(&spec).expect("the match"));
    assert_eq!(
        subject.service_environment(&name).expect("the environment"),
        None
    );
    let before_install = SystemTime::now() - Duration::from_secs(2);
    subject.service_install(&spec).expect("the install");
    let installed = Installed {
        platform: &subject,
        name: name.clone(),
    };
    assert!(subject.service_matches(&spec).expect("the match"));
    assert_eq!(
        subject.service_environment(&name).expect("the environment"),
        Some(spec.environment.clone())
    );
    let changed = ServiceSpec {
        environment: vec![("AGENT_TEAM_CONTRACT".to_owned(), "2".to_owned())],
        ..spec.clone()
    };
    assert!(!subject.service_matches(&changed).expect("the match"));
    let status = subject.service_status(&name).expect("the status");
    let before = if S::INSTALL_STARTS {
        assert!(
            status.installed && status.active == status.main_pid.is_some(),
            "{status:?}"
        );
        before_install
    } else {
        assert_eq!(
            status,
            ServiceStatus {
                installed: true,
                ..ServiceStatus::NOT_INSTALLED
            }
        );
        SystemTime::now() - Duration::from_secs(2)
    };
    subject.service_start(&name).expect("the start");
    let started = subject.service_status(&name).expect("the status");
    assert!(started.installed && started.active, "{started:?}");
    assert!(started.main_pid.is_some(), "{started:?}");
    assert!(
        started.since.is_some_and(|since| since >= before),
        "{started:?}"
    );
    subject.service_restart(&name).expect("the restart");
    let restarted = subject.service_status(&name).expect("the status");
    assert!(
        restarted.active && restarted.main_pid.is_some(),
        "{restarted:?}"
    );
    subject.service_stop(&name).expect("the stop");
    let stopped = subject.service_status(&name).expect("the status");
    assert_eq!(
        stopped,
        ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    drop(installed);
    assert_eq!(
        subject.service_status(&name).expect("the status"),
        ServiceStatus::NOT_INSTALLED
    );
    assert!(!subject.service_matches(&spec).expect("the match"));
    assert_eq!(
        subject.service_environment(&name).expect("the environment"),
        None
    );
}
