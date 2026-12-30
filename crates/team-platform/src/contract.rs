#![cfg(feature = "contract-suite")]
#![allow(
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing,
    reason = "the contract suite is test code, whose failed check panics"
)]

use std::env;
use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::{self, Child, Command};
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use team_model::error::{Class, Error, FileAction, IdReason, PlatformReason, Reason};
use tempfile::TempDir;

use crate::{
    AFTER_TERMINATE, Capabilities, Environment, FileIdentity, FileKind, FileState, Notice,
    Platform, ProcessSpec, STOP_LIMIT, ServiceSpec, ServiceStatus, Signal, Stdio, UnixStream,
};

pub const CHILD_CASE: &str = "TEAM_PLATFORM_CONTRACT_CHILD";
const CHILD_ROOT: &str = "TEAM_PLATFORM_CONTRACT_ROOT";
const CHILD_FILE: &str = "TEAM_PLATFORM_CONTRACT_FILE";
const CHILD_MARK: &str = "TEAM_PLATFORM_CONTRACT_MARK";
const CASE_APPEND_FOREVER: &str = "append-forever";
const CASE_APPEND_MANY: &str = "append-many";
const CASE_FIND_FROM_HERE: &str = "find-from-here";
const PROGRAM: &str = "team-contract-program";
const KILL_ROUNDS: usize = 4;
const KILLED_LINE_PADDING: usize = 2000;
const INTERLEAVE_LINES: usize = 300;
const INTERLEAVE_LINE_BYTES: usize = 4000;
const REPLACE_BYTES: usize = 256 * 1024;
const REPLACE_ROUNDS: usize = 200;
const CHILD_PATIENCE: Duration = Duration::from_secs(60);
const SHORT_WAIT: Duration = Duration::from_millis(150);
const STOP_WITHIN: Duration = Duration::from_secs(3);
const LONG_CHILD: Duration = Duration::from_secs(30);
const LATE_CHILD: Duration = AFTER_TERMINATE.saturating_add(Duration::from_secs(1));
const START_WITHIN: Duration = Duration::from_secs(15);
const LONG_STARTERS: usize = 2;
const LONG_CHILDREN: usize = 100;
const SHORT_RUNNERS: usize = 8;
const SHORT_AT_ONCE: usize = 10;
const PAST_A_WHOLE_SECOND: Duration = Duration::from_millis(1100);
const TEAM_HOME_FIX: &str = "name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home";

pub trait Subject {
    type Platform: Platform + Sync;
    const RUNS_PROGRAMS: bool = true;
    const LONG_ROUNDS: usize = 1;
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
        fn a_paths_state_says_what_is_there() {
            $crate::contract::a_paths_state_says_what_is_there::<$subject>();
        }

        #[test]
        fn a_real_path_follows_every_link() {
            $crate::contract::a_real_path_follows_every_link::<$subject>();
        }

        #[test]
        fn a_removed_file_is_gone_and_an_absent_one_is_no_error() {
            $crate::contract::a_removed_file_is_gone_and_an_absent_one_is_no_error::<$subject>();
        }

        #[test]
        fn a_directorys_files_are_listed_in_name_order_without_its_links_and_directories() {
            $crate::contract::a_directorys_files_are_listed_in_name_order_without_its_links_and_directories::<$subject>();
        }

        #[test]
        fn a_directorys_directories_are_listed_in_name_order_with_those_it_links() {
            $crate::contract::a_directorys_directories_are_listed_in_name_order_with_those_it_links::<$subject>();
        }

        #[test]
        fn missing_directories_are_created_and_present_ones_kept() {
            $crate::contract::missing_directories_are_created_and_present_ones_kept::<$subject>();
        }

        #[test]
        fn a_path_made_private_is_its_users_alone() {
            $crate::contract::a_path_made_private_is_its_users_alone::<$subject>();
        }

        #[test]
        fn a_private_replace_is_never_readable_by_another_user() {
            $crate::contract::a_private_replace_is_never_readable_by_another_user::<$subject>();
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
        fn a_program_is_found_on_the_first_path_entry_holding_it() {
            $crate::contract::a_program_is_found_on_the_first_path_entry_holding_it::<$subject>(
                &$crate::contract::test_name(
                    module_path!(),
                    "a_program_is_found_on_the_first_path_entry_holding_it",
                ),
            );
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
        fn a_group_with_only_an_ended_member_is_signalled_without_error() {
            $crate::contract::a_group_with_only_an_ended_member_is_signalled_without_error::<
                $subject,
            >();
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
        fn children_started_at_once_each_finish_when_they_end() {
            $crate::contract::children_started_at_once_each_finish_when_they_end::<$subject>();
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
        fn a_stop_set_while_a_child_runs_ends_it() {
            $crate::contract::a_stop_set_while_a_child_runs_ends_it::<$subject>();
        }

        #[test]
        fn a_stop_set_kills_a_lingering_grandchild() {
            $crate::contract::a_stop_set_kills_a_lingering_grandchild::<$subject>();
        }

        #[test]
        fn a_stop_never_set_changes_nothing() {
            $crate::contract::a_stop_never_set_changes_nothing::<$subject>();
        }

        #[test]
        fn a_processs_ancestry_runs_through_its_parents() {
            $crate::contract::a_processs_ancestry_runs_through_its_parents::<$subject>();
        }

        #[test]
        fn a_processs_start_is_read_until_the_process_ends() {
            $crate::contract::a_processs_start_is_read_until_the_process_ends::<$subject>();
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
        fn a_service_name_is_checked_and_an_unknown_one_not_installed() {
            $crate::contract::a_service_name_is_checked_and_an_unknown_one_not_installed::<
                $subject,
            >();
        }

        #[test]
        fn a_notice_with_no_service_manager_does_nothing() {
            $crate::contract::a_notice_with_no_service_manager_does_nothing::<$subject>();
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
    let copy = held
        .file()
        .try_clone()
        .expect("a copy of its file, as a child being spawned holds until it execs");
    drop(held);
    let taken = second
        .lock_exclusive(&path, Some(Duration::ZERO))
        .expect("the lock once released");
    first
        .lock_exclusive(&path, Some(Duration::ZERO))
        .expect_err("the first locker is excluded in turn");
    drop((taken, copy));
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
        Reason::Platform(PlatformReason::LockWaitExpired {
            path,
            wait: SHORT_WAIT
        })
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
    assert_eq!(
        refused.reason,
        Reason::from(PlatformReason::LineHoldsNewline(file.clone()))
    );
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
    assert_eq!(
        refused.reason,
        Reason::from(PlatformReason::LineHoldsNewline(file.clone()))
    );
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
            matches!(&refused.reason, Reason::Platform(PlatformReason::PathUnavailable { path, .. }) if *path == missing),
            "the refusal names the path: {refused}"
        );
    }
}

fn read_from(platform: &impl Platform, file: &Path, from: u64) -> Option<(FileState, Vec<u8>)> {
    let mut bytes = Vec::new();
    let state = platform
        .read_from(file, from, &mut |part| bytes.extend_from_slice(part))
        .expect("the bytes from an offset");
    state.map(|state| (state, bytes))
}

pub fn reads_give_the_file_or_none<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let file = root.path().join("ledger.jsonl");
    assert_eq!(subject.read(&file).expect("a missing file"), None);
    assert_eq!(subject.read_tail(&file, 4).expect("a missing file"), None);
    assert_eq!(read_from(&subject, &file, 4), None);
    subject.append_line(&file, b"first").expect("a line");
    subject.append_line(&file, b"second").expect("a line");
    assert_eq!(
        subject.read(&file).expect("the file"),
        Some(b"first\nsecond\n".to_vec())
    );
    let state = subject
        .file_state(&file)
        .expect("the state")
        .expect("a file");
    for (from, bytes) in [
        (0, b"first\nsecond\n".as_slice()),
        (6, b"second\n"),
        (13, b""),
        (100, b""),
    ] {
        assert_eq!(
            read_from(&subject, &file, from),
            Some((state, bytes.to_vec())),
            "from byte {from}"
        );
    }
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
    assert_eq!(
        names_in(root.path()),
        [OsString::from("lifecycle.json")],
        "no temporary file is left"
    );
}

fn state_of(subject: &impl Platform, path: &Path) -> FileState {
    subject
        .file_state(path)
        .expect("the path's state")
        .expect("something is there")
}

fn refused_at(refused: Error, expected_action: FileAction, expected_path: &Path) {
    assert_eq!(refused.class, Class::Unavailable);
    assert!(
        matches!(
            &refused.reason,
            Reason::Platform(PlatformReason::PathUnavailable { action, path, .. })
                if *action == expected_action && path == expected_path
        ),
        "the refusal names the action and the path: {refused}"
    );
}

pub fn a_paths_state_says_what_is_there<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let file = root.path().join("ledger.jsonl");
    assert_eq!(subject.file_state(&file).expect("an absent path"), None);
    subject.append_line(&file, b"first").expect("a line");
    let state = state_of(&subject, &file);
    assert_eq!(state.kind, FileKind::File);
    assert_eq!(state.length, 6);
    assert_eq!(Some(state.identity), FileIdentity::of(&file));
    assert_eq!(
        state.modified,
        fs::metadata(&file)
            .and_then(|metadata| metadata.modified())
            .expect("the file's modification time")
    );

    assert_eq!(state_of(&subject, root.path()).kind, FileKind::Directory);
    let socket = subject.runtime_dir().join("state.sock");
    let _listener = subject.listen(&socket).expect("a socket");
    assert_eq!(state_of(&subject, &socket).kind, FileKind::Other);

    let link = root.path().join("link");
    symlink(&file, &link).expect("a link");
    assert_eq!(state_of(&subject, &link), state, "a link is followed");
    let dangling = root.path().join("dangling");
    symlink(root.path().join("gone"), &dangling).expect("a link to nothing");
    let refused = subject
        .file_state(&dangling)
        .expect_err("a link to nothing cannot be read");
    refused_at(refused, FileAction::Read, &dangling);
    assert_eq!(subject.read(&dangling).expect("its bytes"), None);

    subject
        .replace_atomically(&file, b"a longer content\n")
        .expect("a replace");
    let replaced = state_of(&subject, &file);
    assert_eq!(replaced.length, 17);
    assert_ne!(replaced.identity, state.identity, "a replace is a new file");

    let under_a_file = file.join("child");
    let refused = subject
        .file_state(&under_a_file)
        .expect_err("a path under a file cannot be read");
    refused_at(refused, FileAction::Read, &under_a_file);
}

pub fn a_real_path_follows_every_link<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let real = fs::canonicalize(root.path()).expect("the root's real path");
    let directory = root.path().join("tasks");
    fs::create_dir(&directory).expect("a directory");
    let file = directory.join("spec.md");
    fs::write(&file, "spec\n").expect("a file");
    let expected = Some(real.join("tasks").join("spec.md"));
    assert_eq!(subject.real_path(&file).expect("a plain path"), expected);

    let link = root.path().join("link");
    symlink(&directory, &link).expect("a link to the directory");
    assert_eq!(
        subject
            .real_path(&link.join("spec.md"))
            .expect("a path through a link"),
        expected
    );
    let absent = directory.join("absent");
    assert_eq!(subject.real_path(&absent).expect("an absent path"), None);
    let dangling = root.path().join("dangling");
    symlink(&absent, &dangling).expect("a link to nothing");
    assert_eq!(subject.real_path(&dangling).expect("its real path"), None);

    let under_a_file = file.join("child");
    let refused = subject
        .real_path(&under_a_file)
        .expect_err("a path under a file has no real path");
    refused_at(refused, FileAction::Read, &under_a_file);
}

pub fn a_removed_file_is_gone_and_an_absent_one_is_no_error<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let file = root.path().join("lease.json");
    subject.append_line(&file, b"held").expect("a line");
    subject.remove(&file).expect("a removal");
    assert_eq!(subject.read(&file).expect("the removed file"), None);
    subject.remove(&file).expect("a file already gone");

    let refused = subject
        .remove(root.path())
        .expect_err("a directory is not removed");
    refused_at(refused, FileAction::Remove, root.path());
    assert!(root.path().is_dir(), "the directory stays");
}

pub fn a_directorys_files_are_listed_in_name_order_without_its_links_and_directories<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let store = root.path().join("proposals");
    assert_eq!(
        subject.files_in(&store).expect("an absent directory"),
        Vec::<PathBuf>::new()
    );
    fs::create_dir(&store).expect("the directory");
    fs::create_dir(store.join("nested")).expect("a directory in it");
    for name in ["b.md", "a.md", ".a.md.1.tmp"] {
        fs::write(store.join(name), name).expect("a file in it");
    }
    symlink(store.join("a.md"), store.join("link.md")).expect("a link in it");
    assert_eq!(
        subject.files_in(&store).expect("its files"),
        [".a.md.1.tmp", "a.md", "b.md"].map(|name| store.join(name))
    );

    let file = store.join("a.md");
    let refused = subject.files_in(&file).expect_err("a file holds no files");
    refused_at(refused, FileAction::Read, &file);
}

pub fn a_directorys_directories_are_listed_in_name_order_with_those_it_links<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let memory = root.path().join("memory");
    assert_eq!(
        subject
            .directories_in(&memory)
            .expect("an absent directory"),
        Vec::<PathBuf>::new()
    );
    fs::create_dir(&memory).expect("the directory");
    for name in ["b", "a"] {
        fs::create_dir(memory.join(name)).expect("a directory in it");
    }
    let file = memory.join("c.md");
    fs::write(&file, "c").expect("a file in it");
    for (target, link) in [("a", "d"), ("c.md", "e"), ("gone", "f")] {
        symlink(memory.join(target), memory.join(link)).expect("a link in it");
    }
    assert_eq!(
        subject.directories_in(&memory).expect("its directories"),
        ["a", "b", "d", "f"].map(|name| memory.join(name))
    );
    let dangling = memory.join("f");
    let refused = subject
        .directories_in(&dangling)
        .expect_err("a link to nothing holds no directories");
    refused_at(refused, FileAction::Read, &dangling);

    let refused = subject
        .directories_in(&file)
        .expect_err("a file holds no directories");
    refused_at(refused, FileAction::Read, &file);
    set_mode(&memory, 0o000);
    let refused = subject.directories_in(&memory);
    set_mode(&memory, 0o700);
    refused_at(
        refused.expect_err("an unreadable directory"),
        FileAction::Read,
        &memory,
    );
}

pub fn missing_directories_are_created_and_present_ones_kept<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let usual = root.path().join("usual");
    fs::create_dir(&usual).expect("a directory made the usual way");
    let nested = root.path().join("state").join("agent-team").join("doors");
    subject.create_dir_all(&nested).expect("nested directories");
    assert_eq!(state_of(&subject, &nested).kind, FileKind::Directory);
    assert_eq!(mode(&nested), mode(&usual), "the user's usual mode");

    let kept = nested.join("kept");
    fs::write(&kept, "kept").expect("a file inside");
    subject
        .create_dir_all(&nested)
        .expect("a directory already there");
    assert_eq!(fs::read_to_string(&kept).expect("the file"), "kept");

    let refused = subject
        .create_dir_all(&kept)
        .expect_err("a file is no directory");
    refused_at(refused, FileAction::CreateDirectory, &kept);
}

fn set_mode(path: &Path, mode: u32) {
    fs::set_permissions(path, fs::Permissions::from_mode(mode)).expect("the path's mode");
}

pub fn a_path_made_private_is_its_users_alone<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let directory = root.path().join("doors");
    fs::create_dir(&directory).expect("a directory");
    set_mode(&directory, 0o755);
    let file = directory.join("discord.token");
    fs::write(&file, "token\n").expect("a file");
    set_mode(&file, 0o644);

    subject.make_private(&file).expect("a private file");
    assert_eq!(mode(&file), 0o600);
    assert_eq!(fs::read_to_string(&file).expect("the file"), "token\n");
    subject
        .make_private(&directory)
        .expect("a private directory");
    assert_eq!(mode(&directory), 0o700);

    let absent = directory.join("absent");
    let refused = subject
        .make_private(&absent)
        .expect_err("nothing is there to make private");
    refused_at(refused, FileAction::Replace, &absent);
    assert!(!absent.exists(), "nothing was made");
}

fn names_in(directory: &Path) -> Vec<OsString> {
    fs::read_dir(directory)
        .expect("the directory")
        .map(|entry| entry.expect("an entry").file_name())
        .collect()
}

fn modes_in(directory: &Path) -> Vec<u32> {
    fs::read_dir(directory)
        .expect("the directory")
        .filter_map(|entry| entry.expect("an entry").metadata().ok())
        .map(|metadata| metadata.permissions().mode() & 0o777)
        .collect()
}

pub fn a_private_replace_is_never_readable_by_another_user<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let directory = root.path().join("doors");
    fs::create_dir(&directory).expect("a directory");
    let file = directory.join("discord.token");
    fs::write(&file, "old\n").expect("a file");
    set_mode(&file, 0o644);

    subject
        .replace_private(&file, b"new\n")
        .expect("a private replace");
    assert_eq!(mode(&file), 0o600);
    assert_eq!(
        subject.read(&file).expect("the file"),
        Some(b"new\n".to_vec())
    );
    assert_eq!(
        names_in(&directory),
        [OsString::from("discord.token")],
        "no temporary file is left"
    );

    let content = vec![b'n'; REPLACE_BYTES];
    thread::scope(|scope| {
        let writer = scope.spawn(|| {
            for _ in 0..REPLACE_ROUNDS {
                subject
                    .replace_private(&file, &content)
                    .expect("a private replace");
            }
        });
        while !writer.is_finished() {
            let modes = modes_in(&directory);
            assert!(
                modes.iter().all(|mode| mode & 0o077 == 0),
                "another user could read a file: {modes:?}"
            );
        }
        writer.join().expect("the writer");
    });

    let fresh = directory.join("fresh.token");
    subject
        .replace_private(&fresh, b"fresh\n")
        .expect("a private write of a new file");
    assert_eq!(mode(&fresh), 0o600);

    let missing = directory.join("missing").join("discord.token");
    let refused = subject
        .replace_private(&missing, b"x")
        .expect_err("a replace under a missing directory");
    refused_at(refused, FileAction::Replace, &missing);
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

    let file = root.path().join("a-file");
    fs::write(&file, b"").expect("a file");
    for no_directory in [root.path().join("no-records"), file] {
        let variable = Environment {
            team_home: Some(no_directory.clone().into_os_string()),
            ..base.clone()
        };
        let refused =
            team_home_of::<S>(root.path(), variable).expect_err("a variable naming no directory");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(
            refused.to_string(),
            format!(
                "the team home {} is not a directory",
                no_directory.display()
            )
        );
    }
    let link = root.path().join("linked-records");
    std::os::unix::fs::symlink(&named, &link).expect("a link");
    let linked = Environment {
        team_home: Some(link.clone().into_os_string()),
        ..base.clone()
    };
    assert_eq!(
        team_home_of::<S>(root.path(), linked).expect("a link to a directory"),
        link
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
    assert_eq!(unnamed.reason, Reason::from(PlatformReason::MachineUnnamed));
    write_setting(&environment, "machine", "home-pc\nlaptop\n");
    assert_eq!(subject.machine().expect("the name"), "home-pc");
    write_setting(&environment, "machine", "Home PC\n");
    assert_eq!(
        subject.machine().expect_err("not kebab case").reason,
        Reason::from(IdReason::InvalidMachineName("Home PC".to_owned()))
    );
}

pub fn paths_follow_the_environment<S: Subject>() {
    let root = root();
    let environment = Environment::inside(root.path());
    let subject = platform::<S>(root.path());
    let home = &environment.home;
    assert_eq!(subject.config_dir(), home.join(".config/agent-team"));
    assert_eq!(subject.state_dir(), home.join(".local/state/agent-team"));
    assert_eq!(subject.data_dir(), home.join(".local/share/agent-team"));
    assert_eq!(subject.runtime_dir(), root.path().join("run/agent-team"));
    assert_eq!(subject.temp_dir(), root.path().join("tmp"));
}

fn make_program(path: &Path, mode: u32) {
    fs::create_dir_all(path.parent().expect("a directory")).expect("the directory");
    fs::write(path, "#!/bin/sh\nexit 0\n").expect("the program");
    fs::set_permissions(path, fs::Permissions::from_mode(mode)).expect("its mode");
}

fn search_path(entries: &[&Path]) -> OsString {
    let mut joined = OsString::new();
    for (index, entry) in entries.iter().enumerate() {
        if index > 0 {
            joined.push(":");
        }
        joined.push(entry.as_os_str());
    }
    joined
}

fn found<S: Subject>(root: &Path, search_path: Option<OsString>, name: &str) -> Option<PathBuf> {
    platform_with::<S>(
        root,
        Environment {
            search_path,
            ..Environment::inside(root)
        },
    )
    .find_program(name)
}

pub fn a_program_is_found_on_the_first_path_entry_holding_it<S: Subject>(test_name: &str) {
    if let Some((case, root, here, _mark)) = child_case() {
        assert_eq!(case, CASE_FIND_FROM_HERE);
        assert_eq!(
            env::current_dir().expect("the child's directory"),
            here.canonicalize().expect("the program's directory"),
            "the child runs where the program is"
        );
        let second = root.join("second");
        let unset = found::<S>(&root, None, PROGRAM);
        assert_eq!(unset, None, "an unset PATH finds nothing");
        let empty = found::<S>(&root, Some(OsString::new()), PROGRAM);
        assert_eq!(empty, None, "an empty PATH is not the current directory");
        let colon = found::<S>(&root, Some(OsString::from(":")), PROGRAM);
        assert_eq!(colon, None, "empty entries are not the current directory");
        let dot = found::<S>(&root, Some(OsString::from(".")), PROGRAM);
        assert_eq!(dot, None, "a relative entry is skipped");
        let after = found::<S>(&root, Some(search_path(&[Path::new(""), &second])), PROGRAM);
        assert_eq!(after, Some(second.join(PROGRAM)), "past an empty entry");
        return;
    }
    let root = root();
    let first = root.path().join("first");
    let second = root.path().join("second");
    let third = root.path().join("third");
    let gone = root.path().join("gone");
    fs::create_dir_all(&first).expect("the first entry");
    fs::create_dir_all(&third).expect("the third entry");
    make_program(&second.join(PROGRAM), 0o755);
    let both = Some(search_path(&[&gone, &first, &second]));

    assert_eq!(
        found::<S>(root.path(), both.clone(), PROGRAM),
        Some(second.join(PROGRAM)),
        "a program in the second entry is found there"
    );
    assert_eq!(
        found::<S>(root.path(), both.clone(), "team-contract-absent"),
        None,
        "an absent program"
    );
    assert_eq!(
        found::<S>(root.path(), Some(search_path(&[&first, &third])), PROGRAM),
        None,
        "no entry holds it"
    );
    assert_eq!(
        found::<S>(
            root.path(),
            Some(search_path(&[root.path()])),
            "second/team-contract-program"
        ),
        None,
        "a name holding a slash is no program name"
    );
    assert_eq!(
        found::<S>(root.path(), Some(search_path(&[&first, &second])), ""),
        None,
        "an empty name"
    );

    make_program(&first.join(PROGRAM), 0o644);
    assert_eq!(
        found::<S>(root.path(), both.clone(), PROGRAM),
        Some(second.join(PROGRAM)),
        "a file that is not executable is skipped"
    );
    fs::remove_file(first.join(PROGRAM)).expect("the plain file goes");

    fs::create_dir_all(first.join(PROGRAM)).expect("a directory of that name");
    fs::set_permissions(first.join(PROGRAM), fs::Permissions::from_mode(0o755))
        .expect("a searchable directory");
    assert_eq!(
        found::<S>(root.path(), both.clone(), PROGRAM),
        Some(second.join(PROGRAM)),
        "a directory of that name is skipped"
    );
    fs::remove_dir(first.join(PROGRAM)).expect("the directory goes");

    symlink(second.join(PROGRAM), third.join(PROGRAM)).expect("a link");
    assert_eq!(
        found::<S>(root.path(), Some(search_path(&[&third, &second])), PROGRAM),
        Some(third.join(PROGRAM)),
        "a link to an executable file is found where the link is"
    );

    make_program(&first.join(PROGRAM), 0o755);
    assert_eq!(
        found::<S>(root.path(), both, PROGRAM),
        Some(first.join(PROGRAM)),
        "the first entry wins when both hold it"
    );

    let here = root.path().join("here");
    make_program(&here.join(PROGRAM), 0o755);
    let status = Command::new(env::current_exe().expect("the test binary"))
        .args([test_name, "--exact", "--nocapture", "--test-threads=1"])
        .current_dir(&here)
        .env(CHILD_CASE, CASE_FIND_FROM_HERE)
        .env(CHILD_ROOT, root.path())
        .env(CHILD_FILE, &here)
        .env(CHILD_MARK, "f")
        .status()
        .expect("the child test process");
    assert!(
        status.success(),
        "the child skipped the program in its own directory: {status}"
    );
}

pub fn capabilities_report_every_group<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let reported = subject.capabilities();
    assert_eq!(
        reported,
        Capabilities {
            service_survives_logout: reported.service_survives_logout,
            service_watchdog: reported.service_watchdog,
            service_command_goes_on: reported.service_command_goes_on,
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

fn process_has_ended_unreaped(pid: u32) -> bool {
    let output = Command::new("ps")
        .args(["-o", "stat=", "-p", &pid.to_string()])
        .output()
        .expect("ps runs");
    String::from_utf8_lossy(&output.stdout)
        .trim()
        .starts_with('Z')
}

pub fn a_group_with_only_an_ended_member_is_signalled_without_error<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let mut child = subject
        .spawn(&shell("exit 0", &[]))
        .expect("the child spawns");
    until("the child ended and not reaped", || {
        process_has_ended_unreaped(child.id()).then_some(())
    });
    subject
        .signal(&child, Signal::Kill)
        .expect("a group of only ended members is signalled without error");
    let waited = subject
        .wait(&mut child, CHILD_PATIENCE)
        .expect("the wait")
        .expect("the child has ended");
    assert!(waited.success());
    subject.reap(child).expect("the child is reaped");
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
            "i=0; while [ $i -lt 4000 ]; do echo abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvw; i=$((i+1)); done; echo done >&2",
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
        matches!(
            refused.reason,
            Reason::Platform(PlatformReason::SpawnFailed { .. })
        ),
        "{refused}"
    );
}

fn long_children<P: Platform>(subject: &P) -> Vec<crate::Child> {
    let long = ProcessSpec::new("/bin/sleep").args([LONG_CHILD.as_secs().to_string()]);
    (0..LONG_CHILDREN)
        .map(|_| subject.spawn(&long).expect("a long child spawns"))
        .collect()
}

fn timed<T>(run: impl FnOnce() -> Result<T, Error>) -> (T, Duration) {
    let started = Instant::now();
    let value = run().expect("a short child's run");
    (value, started.elapsed())
}

#[derive(Debug, Default)]
struct ShortRuns {
    count: usize,
    slowest_start: Duration,
    slowest_finish: Duration,
}

impl ShortRuns {
    fn while_long_ones_start<P: Platform>(
        subject: &P,
        short: &ProcessSpec,
        starting: &AtomicBool,
    ) -> Self {
        let mut runs = Self::default();
        while starting.load(Ordering::Acquire) {
            runs = runs.and(&Self::at_once(subject, short));
        }
        runs
    }

    fn at_once<P: Platform>(subject: &P, short: &ProcessSpec) -> Self {
        let started: Vec<_> = (0..SHORT_AT_ONCE)
            .map(|_| timed(|| subject.spawn(short)))
            .collect();
        let mut runs = Self::default();
        for (mut child, start) in started {
            subject
                .wait(&mut child, CHILD_PATIENCE)
                .expect("the wait")
                .expect("a short child ends within the wait");
            let (finished, finish) = timed(|| subject.finish(child, Some(CHILD_PATIENCE)));
            assert_eq!(finished.stdout, "out\n");
            runs = runs.and(&Self {
                count: 1,
                slowest_start: start,
                slowest_finish: finish,
            });
        }
        runs
    }

    fn none_waited_on_another(&self) -> bool {
        self.slowest_start < START_WITHIN && self.slowest_finish < AFTER_TERMINATE
    }

    fn and(self, other: &Self) -> Self {
        Self {
            count: self.count + other.count,
            slowest_start: self.slowest_start.max(other.slowest_start),
            slowest_finish: self.slowest_finish.max(other.slowest_finish),
        }
    }
}

fn short_runs_beside_long_children<P: Platform + Sync>(
    subject: &P,
    shorts: &[ProcessSpec],
) -> ShortRuns {
    let starting = AtomicBool::new(true);
    let (runs, long) = thread::scope(|scope| {
        let runners: Vec<_> = shorts
            .iter()
            .cycle()
            .take(SHORT_RUNNERS)
            .map(|short| {
                scope.spawn(|| ShortRuns::while_long_ones_start(subject, short, &starting))
            })
            .collect();
        let starters: Vec<_> = (0..LONG_STARTERS)
            .map(|_| scope.spawn(|| long_children(subject)))
            .collect();
        let long: Vec<_> = starters
            .into_iter()
            .map(thread::ScopedJoinHandle::join)
            .collect();
        starting.store(false, Ordering::Release);
        let runs = runners
            .into_iter()
            .map(|runner| runner.join().expect("the short runs"))
            .fold(ShortRuns::default(), |all, runs| all.and(&runs));
        let long: Vec<crate::Child> = long
            .into_iter()
            .flat_map(|children| children.expect("the long children"))
            .collect();
        (runs, long)
    });
    Command::new("kill")
        .arg("-KILL")
        .args(long.iter().map(|child| child.id().to_string()))
        .stderr(process::Stdio::null())
        .status()
        .expect("kill runs");
    for child in long {
        subject.reap(child).expect("the child is reaped");
    }
    runs
}

pub fn children_started_at_once_each_finish_when_they_end<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let by_path = ProcessSpec {
        stdout: Stdio::Capture,
        stderr: Stdio::Capture,
        ..ProcessSpec::new("/bin/echo").args(["out"])
    };
    let by_name = ProcessSpec {
        program: PathBuf::from("echo"),
        environment: vec![("PATH".into(), "/usr/bin:/bin".into())],
        ..by_path.clone()
    };
    let shorts = [by_path, by_name];
    let mut runs = ShortRuns::default();
    for round in 1..=S::LONG_ROUNDS {
        runs = runs.and(&short_runs_beside_long_children(&subject, &shorts));
        assert!(
            runs.none_waited_on_another(),
            "a short child waited on a long one by round {round}: {runs:?}"
        );
    }
}

pub fn a_short_child_that_ends_late_is_not_read_as_held<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let script = format!("sleep {}; echo out", LATE_CHILD.as_secs());
    let runs = ShortRuns::at_once(&subject, &captured(&script, &[]));
    assert!(
        runs.none_waited_on_another(),
        "a short child that ended late reads as held by another: {runs:?}"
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

pub fn a_stop_set_while_a_child_runs_ends_it<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let child = subject
        .spawn(&captured("echo started; exec sleep 600", &[]))
        .expect("the child spawns");
    let id = child.id();
    let stop = AtomicBool::new(false);
    let started = Instant::now();
    let finished = thread::scope(|scope| {
        scope.spawn(|| {
            thread::sleep(SHORT_WAIT);
            stop.store(true, Ordering::Release);
        });
        subject
            .finish_or_stop(child, Some(CHILD_PATIENCE), &stop)
            .expect("the finish")
    });
    assert_eq!(finished.status, None);
    assert!(
        started.elapsed() >= SHORT_WAIT && started.elapsed() < STOP_WITHIN,
        "a stop ends the child at once, not at its limit"
    );
    assert_eq!(finished.stdout, "started\n");
    assert!(!process_exists(id), "the child is gone");
}

pub fn a_stop_set_kills_a_lingering_grandchild<S: Subject>() {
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
    let stop = AtomicBool::new(true);
    let started = Instant::now();
    let finished = subject
        .finish_or_stop(child, Some(CHILD_PATIENCE), &stop)
        .expect("the finish");
    assert_eq!(finished.status, None);
    assert!(
        started.elapsed() < STOP_WITHIN,
        "the stop ends the child though it ignores TERM"
    );
    assert_eq!(finished.stdout, "started\n");
    assert!(!process_exists(id), "the child is gone");
    until("the grandchild gone", || {
        (!process_exists(grandchild)).then_some(())
    });
}

pub fn a_stop_never_set_changes_nothing<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let stop = AtomicBool::new(false);
    let child = subject
        .spawn(&captured("echo out; echo err >&2; sleep 0.3; exit 4", &[]))
        .expect("the child spawns");
    let finished = subject
        .finish_or_stop(child, Some(CHILD_PATIENCE), &stop)
        .expect("the finish");
    assert_eq!(finished.status.and_then(|status| status.code()), Some(4));
    assert_eq!(finished.stdout, "out\n");
    assert_eq!(finished.stderr, "err\n");

    let child = subject
        .spawn(&captured("echo out; exit 0", &[]))
        .expect("the child spawns");
    let finished = subject
        .finish_or_stop(child, None, &stop)
        .expect("the finish");
    assert_eq!(finished.status.and_then(|status| status.code()), Some(0));
    assert_eq!(finished.stdout, "out\n");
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

pub fn a_processs_start_is_read_until_the_process_ends<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let child = subject
        .spawn(&shell("exec sleep 600", &[]))
        .expect("the child spawns");
    let running = subject.process_started(child.id());
    let again = subject.process_started(child.id());
    subject
        .signal(&child, Signal::Terminate)
        .expect("the group is signalled");
    until("the child ends", || {
        process_has_ended_unreaped(child.id()).then_some(())
    });
    let ended = subject.process_started(child.id());
    let pid = child.id();
    subject.reap(child).expect("the child is reaped");
    let running = running.expect("the read").expect("the child runs");
    assert_eq!(again.expect("the second read"), Some(running));
    assert_eq!(ended.expect("the read of an ended child"), None);
    assert_eq!(subject.process_started(pid).expect("the read"), None);
    assert!(
        subject
            .process_started(process::id())
            .expect("the test's own start")
            .is_some()
    );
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
        Reason::Platform(PlatformReason::SocketPathTooLong {
            path: path.clone(),
            limit
        })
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
    assert_eq!(
        refused.reason,
        Reason::from(PlatformReason::SocketServed(path.clone()))
    );
    drop(serving);

    let plain = root.path().join("plain");
    fs::write(&plain, "not a socket").expect("a plain file");
    let refused = subject.listen(&plain).expect_err("a plain file is kept");
    assert_eq!(refused.class, Class::Unavailable);
    assert_eq!(
        refused.reason,
        Reason::Platform(PlatformReason::PathUnavailable {
            action: FileAction::Listen,
            path: plain.clone(),
            cause: "it is not a socket".to_owned(),
        })
    );
    assert_eq!(
        fs::read_to_string(&plain).expect("the plain file"),
        "not a socket"
    );
}

pub fn a_service_name_is_checked_and_an_unknown_one_not_installed<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    for name in ["", ".hidden", "../escape", "a b", "a/b"] {
        let refused = subject
            .service_status(name)
            .expect_err("a bad name is refused");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(
            refused.reason,
            Reason::from(PlatformReason::InvalidServiceName(name.to_owned()))
        );
        let refused = subject
            .service_environment(name)
            .expect_err("a bad name is refused");
        assert_eq!(
            refused.reason,
            Reason::from(PlatformReason::InvalidServiceName(name.to_owned()))
        );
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
        assert_eq!(
            refused.reason,
            Reason::from(PlatformReason::ServiceNotInstalled(name.to_owned()))
        );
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

pub fn a_notice_with_no_service_manager_does_nothing<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    for notice in [Notice::Ready, Notice::Alive, Notice::Stopping] {
        subject.service_notify(notice).expect("the notice");
    }
}

fn await_process<P: Platform>(subject: &P, name: &str, replaced: Option<u32>) -> ServiceStatus {
    until("the service runs a new process", || {
        let status = subject.service_status(name).expect("the status");
        let new = status.main_pid.is_some() && status.main_pid != replaced;
        (status.installed && status.active && new).then_some(status)
    })
}

fn await_written<S: Subject>(file: &Path, expected: &str) {
    if S::RUNS_PROGRAMS {
        until("the service's program writes its variable", || {
            (fs::read_to_string(file).ok()? == expected).then_some(())
        });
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
        args: vec![
            "-c".to_owned(),
            "echo \"$AGENT_TEAM_CONTRACT\" > ran; exec sleep 600".to_owned(),
        ],
        environment: vec![
            ("AGENT_TEAM_CONTRACT".to_owned(), "1".to_owned()),
            (
                "AGENT_TEAM_WORDS".to_owned(),
                "a b \"c\" 100% $d \\e\tf".to_owned(),
            ),
        ],
        working_directory: Some(root.path().to_path_buf()),
        watchdog: None,
        stop_limit: None,
    };
    assert!(!subject.service_matches(&spec).expect("the match"));
    assert_eq!(
        subject.service_environment(&name).expect("the environment"),
        None
    );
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
    let limited = ServiceSpec {
        stop_limit: Some(STOP_LIMIT),
        ..spec.clone()
    };
    assert!(!subject.service_matches(&limited).expect("the match"));
    assert_eq!(
        subject.service_status(&name).expect("the status"),
        ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    let before = SystemTime::now() - Duration::from_secs(2);
    subject.service_start(&name).expect("the start");
    let started = await_process(&subject, &name, None);
    assert!(
        started.since.is_some_and(|since| since >= before),
        "{started:?}"
    );
    assert!(subject.service_matches(&spec).expect("the match"));
    let ran = root.path().join("ran");
    await_written::<S>(&ran, "1\n");
    subject.service_start(&name).expect("the second start");
    assert_eq!(
        await_process(&subject, &name, None).main_pid,
        started.main_pid
    );
    thread::sleep(PAST_A_WHOLE_SECOND);
    subject
        .service_install(&changed)
        .expect("the changed install");
    assert_eq!(
        await_process(&subject, &name, None).main_pid,
        started.main_pid
    );
    assert!(!subject.service_matches(&changed).expect("the match"));
    subject.service_restart(&name).expect("the restart");
    await_process(&subject, &name, started.main_pid);
    assert!(subject.service_matches(&changed).expect("the match"));
    await_written::<S>(&ran, "2\n");
    subject.service_stop(&name).expect("the stop");
    let stopped = subject.service_status(&name).expect("the status");
    assert_eq!(
        stopped,
        ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    assert!(subject.service_matches(&changed).expect("the match"));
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

pub fn a_processs_bound_sockets_are_the_paths_it_listens_on<S: Subject>() {
    let root = root();
    let subject = platform::<S>(root.path());
    let path = root.path().join("elsewhere").join("held.sock");
    fs::create_dir_all(path.parent().expect("a directory")).expect("the directory");
    let _listener = std::os::unix::net::UnixListener::bind(&path).expect("the socket binds");
    let bound = subject
        .bound_sockets(process::id(), Duration::from_secs(30))
        .expect("the test's own bound sockets");
    let real = fs::canonicalize(&path).expect("the socket's real path");
    assert!(
        bound.iter().any(|found| found == &path || found == &real),
        "{path:?} not among {bound:?}"
    );
}
