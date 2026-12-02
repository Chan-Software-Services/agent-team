#![cfg(feature = "contract-suite")]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "the contract suite is test code, whose failed check panics"
)]

use std::env;
use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::thread;
use std::time::{Duration, Instant};

use team_model::error::{Class, Error, Reason};
use tempfile::TempDir;

use crate::{Capabilities, Environment, Platform};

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
    fn platform(root: &Path, environment: Environment) -> Result<Self::Platform, Error>;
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
    assert_eq!(
        subject.capabilities(),
        Capabilities {
            advisory_locks: true,
            durable_append: true,
            atomic_replace: true,
        }
    );
}
