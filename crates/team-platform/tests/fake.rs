#![cfg(test)]

use std::ffi::OsString;
use std::fs;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use team_model::error::{Class, FileAction, PlatformReason, Reason};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{
    Capabilities, Environment, FileIdentity, Notice, Peer, Platform, ProcessSpec, ServiceSpec,
    ServiceStatus, Signal, Stdio, process,
};

fn spec(name: &str) -> ServiceSpec {
    ServiceSpec {
        name: name.to_owned(),
        description: "a fake service".to_owned(),
        program: PathBuf::from("/usr/bin/teamd"),
        args: vec!["run".to_owned()],
        environment: vec![("TEAM_HOME".to_owned(), "/srv/team".to_owned())],
        working_directory: None,
        watchdog: None,
        stop_limit: None,
    }
}

#[test]
fn the_fake_records_each_operation() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let file = root.path().join("ledger.jsonl");
    let lock = root.path().join("ledger.jsonl.lock");
    let wait = Some(Duration::from_secs(1));
    let guard = fake.lock_exclusive(&lock, wait).expect("the lock");
    fake.append_line(&file, b"one").expect("an append");
    fake.append_lines(&file, &[b"two", b"three"])
        .expect("an append of lines");
    fake.read(&file).expect("a read");
    fake.read_tail(&file, 2).expect("a tail");
    fake.read_from(&file, 4, &mut |_| ())
        .expect("a read from an offset");
    fake.replace_atomically(&file, b"two\n").expect("a replace");
    let directory = root.path().join("doors");
    let token = directory.join("discord.token");
    fake.file_state(&file).expect("a state");
    fake.create_dir_all(&directory).expect("a directory");
    fake.replace_private(&token, b"token\n")
        .expect("a private replace");
    fake.make_private(&token).expect("a private file");
    fake.remove(&token).expect("a removal");
    drop(guard);
    fake.team_home().expect_err("no team home is named");
    fake.machine().expect_err("no machine is named");
    let _ = (
        fake.config_dir(),
        fake.state_dir(),
        fake.data_dir(),
        fake.runtime_dir(),
        fake.temp_dir(),
    );
    assert_eq!(fake.find_program("codegraph"), None);
    let _ = fake.capabilities();
    let service = spec("teamd");
    fake.service_install(&service).expect("an install");
    fake.service_start("teamd").expect("a start");
    fake.service_restart("teamd").expect("a restart");
    fake.service_stop("teamd").expect("a stop");
    fake.service_status("teamd").expect("a status");
    fake.service_uninstall("teamd").expect("an uninstall");
    let socket = root.path().join("teamd.sock");
    let listener = fake.listen(&socket).expect("a listener");
    drop(listener);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_io()
        .build()
        .expect("a runtime");
    let entered = runtime.enter();
    let (near, far) = fake.socket_pair().expect("a socket pair");
    fake.peer(&near).expect("a peer");
    drop((near, far, entered));
    let program = PathBuf::from("/usr/bin/heartbeat");
    fake.script_exit(&program, 0);
    let process = ProcessSpec::new(&program);
    let mut child = fake.spawn(&process).expect("a spawn");
    let pid = child.id();
    fake.signal(&child, Signal::Terminate).expect("a signal");
    fake.wait(&mut child, Duration::ZERO).expect("a wait");
    fake.reap(child).expect("a reap");
    assert_eq!(
        fake.operations(),
        vec![
            Operation::LockExclusive { path: lock, wait },
            Operation::AppendLine {
                path: file.clone(),
                bytes: b"one".to_vec()
            },
            Operation::AppendLines {
                path: file.clone(),
                lines: vec![b"two".to_vec(), b"three".to_vec()]
            },
            Operation::Read { path: file.clone() },
            Operation::ReadTail {
                path: file.clone(),
                max: 2
            },
            Operation::ReadFrom {
                path: file.clone(),
                from: 4
            },
            Operation::ReplaceAtomically {
                path: file.clone(),
                bytes: b"two\n".to_vec()
            },
            Operation::FileState { path: file },
            Operation::CreateDirAll { path: directory },
            Operation::ReplacePrivate {
                path: token.clone(),
                bytes: b"token\n".to_vec()
            },
            Operation::MakePrivate {
                path: token.clone()
            },
            Operation::Remove { path: token },
            Operation::TeamHome,
            Operation::Machine,
            Operation::ConfigDir,
            Operation::StateDir,
            Operation::DataDir,
            Operation::RuntimeDir,
            Operation::TempDir,
            Operation::FindProgram {
                name: "codegraph".to_owned()
            },
            Operation::Capabilities,
            Operation::ServiceInstall { spec: service },
            Operation::ServiceStart {
                name: "teamd".to_owned()
            },
            Operation::ServiceRestart {
                name: "teamd".to_owned()
            },
            Operation::ServiceStop {
                name: "teamd".to_owned()
            },
            Operation::ServiceStatus {
                name: "teamd".to_owned()
            },
            Operation::ServiceUninstall {
                name: "teamd".to_owned()
            },
            Operation::Listen { path: socket },
            Operation::Peer,
            Operation::Spawn { spec: process },
            Operation::Signal {
                pid,
                signal: Signal::Terminate
            },
            Operation::Wait {
                pid,
                timeout: Duration::ZERO
            },
            Operation::Reap { pid },
        ]
    );
}

#[test]
fn the_fake_plays_a_scripted_exit_and_records_each_spawn() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let program = PathBuf::from("/usr/bin/heartbeat");
    fake.script_exit(&program, 3);
    let first = ProcessSpec::new(&program).args(["--once"]);
    let second = ProcessSpec::new(&program);
    let mut child = fake.spawn(&first).expect("the first spawn");
    assert_eq!(child.group(), None, "a scripted child has no group");
    let status = fake
        .wait(&mut child, Duration::ZERO)
        .expect("a wait")
        .expect("a scripted child has exited");
    assert_eq!(status.code(), Some(3));
    let first_pid = child.id();
    assert_eq!(fake.reap(child).expect("a reap").code(), Some(3));
    let other = fake.spawn(&second).expect("the second spawn");
    assert_ne!(other.id(), first_pid, "each spawn gets its own pid");
    fake.signal(&other, Signal::Kill)
        .expect("signalling an exited child does nothing");
    assert_eq!(
        fake.processes(),
        vec![(first_pid, first), (other.id(), second)]
    );
    assert!(
        fake.reap(other).expect("a reap").signal().is_none(),
        "a scripted exit is not a signal"
    );
}

#[test]
fn a_child_sees_only_the_environment_the_fake_was_given_and_the_calls_own() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let mut call = ProcessSpec::new("/usr/bin/env");
    call.environment = vec![("CALLS_OWN".into(), "call".into())];
    call.unset_environment = vec!["UNSET_BY_THE_CALL".into()];
    call.stdout = Stdio::Capture;
    let seen = || {
        let child = fake.spawn(&call).expect("a spawn");
        let finished = fake.finish(child, None).expect("env ends");
        let mut lines: Vec<String> = finished.stdout.lines().map(str::to_owned).collect();
        lines.sort();
        lines
    };
    let mine = std::env::var("CARGO_MANIFEST_DIR").expect("cargo names the crate");
    let mine = format!("CARGO_MANIFEST_DIR={mine}");

    let inherited = seen();
    assert!(inherited.contains(&mine), "{inherited:?}");
    assert!(
        inherited.contains(&"CALLS_OWN=call".to_owned()),
        "{inherited:?}"
    );

    fake.give_children(vec![
        ("GIVEN".into(), "given".into()),
        ("UNSET_BY_THE_CALL".into(), "given".into()),
    ]);
    assert_eq!(seen(), ["CALLS_OWN=call", "GIVEN=given"]);
}

#[test]
fn the_fake_keeps_a_service_table() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let service = spec("teamd");
    fake.service_install(&service).expect("an install");
    fake.service_start("teamd").expect("a start");
    let started = fake.service_status("teamd").expect("a status");
    assert!(started.installed && started.active);
    let first_pid = started.main_pid.expect("a started service has a pid");
    assert!(started.since.is_some());
    fake.service_install(&spec("teamd")).expect("a reinstall");
    assert_eq!(
        fake.service_status("teamd").expect("a status"),
        started,
        "a reinstall leaves a running service running"
    );
    fake.service_restart("teamd").expect("a restart");
    let restarted = fake.service_status("teamd").expect("a status");
    assert_ne!(
        restarted.main_pid,
        Some(first_pid),
        "a restart gives a new pid"
    );
    assert_eq!(fake.services()["teamd"].spec, service);
    fake.service_stop("teamd").expect("a stop");
    assert_eq!(
        fake.service_status("teamd").expect("a status"),
        ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    fake.service_uninstall("teamd").expect("an uninstall");
    assert!(fake.services().is_empty());
    let refused = fake
        .service_install(&spec("../teamd"))
        .expect_err("a name with a slash");
    assert_eq!(
        refused.reason,
        Reason::from(PlatformReason::InvalidServiceName("../teamd".to_owned()))
    );
}

#[test]
fn the_fake_takes_a_real_path_it_gave_when_its_root_is_reached_through_a_link() {
    let base = tempfile::tempdir().expect("a temporary directory");
    let real = base.path().join("real");
    std::fs::create_dir(&real).expect("a directory");
    let root = base.path().join("link");
    std::os::unix::fs::symlink(&real, &root).expect("a link to it");
    let fake = FakePlatform::new(&root).expect("the fake");
    let file = root.join("notes.md");
    fake.replace_atomically(&file, b"notes\n").expect("a file");
    let given = fake
        .real_path(&file)
        .expect("its real path")
        .expect("something is there");
    assert!(!given.starts_with(&root), "{}", given.display());
    assert_eq!(
        fake.read(&given).expect("the real path is read"),
        Some(b"notes\n".to_vec())
    );
    let beside = given.with_file_name("..").join("beside.md");
    assert_eq!(
        fake.read(&beside).expect_err("outside the root").class,
        Class::Refused
    );
}

#[test]
fn the_fake_fails_the_next_file_state_alone_once_told_to() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let file = root.path().join("lease.json");
    fake.append_line(&file, b"held").expect("an append");
    fake.fail_next_file_state();
    fake.read(&file).expect("a read is no state");
    let failed = fake.file_state(&file).expect_err("a failed state");
    assert_eq!(failed.class, Class::Unavailable);
    assert_eq!(
        failed.reason,
        Reason::from(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: file.clone(),
            cause: "the fake platform fails this read".to_owned()
        })
    );
    assert!(fake.file_state(&file).expect("the next state").is_some());
    assert_eq!(
        fake.operations().last(),
        Some(&Operation::FileState { path: file })
    );
}

#[test]
fn the_fake_fails_the_next_append_of_the_named_file_alone_once_told_to() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let file = root.path().join("ledger.jsonl");
    let other = root.path().join("teamd.log");
    fake.append_line(&file, b"first").expect("an append");
    fake.fail_next_append(&file);
    fake.append_line(&other, b"elsewhere")
        .expect("another file");
    let failed = fake
        .append_line(&file, b"lost")
        .expect_err("a failed append");
    assert_eq!(failed.class, Class::Unavailable);
    assert_eq!(
        failed.reason,
        Reason::from(PlatformReason::PathUnavailable {
            action: FileAction::Append,
            path: file.clone(),
            cause: "the fake platform fails this append".to_owned()
        })
    );
    fake.append_line(&file, b"second").expect("the next append");
    fake.fail_next_append(&file);
    fake.append_lines(&file, &[b"lost too".as_slice()])
        .expect_err("a failed group");
    assert_eq!(
        fake.read(&file).expect("a read"),
        Some(b"first\nsecond\n".to_vec())
    );
}

#[test]
fn a_held_replace_is_not_on_the_disk_until_it_is_released() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let file = root.path().join("probe.json");
    let other = root.path().join("lease.json");
    fake.replace_atomically(&file, b"old").expect("a replace");
    let held = fake.hold_next_replace(&file);
    fake.replace_atomically(&other, b"elsewhere")
        .expect("another file");
    assert!(!held.reached(Duration::ZERO));
    std::thread::scope(|scope| {
        let writer = scope.spawn(|| fake.replace_atomically(&file, b"new"));
        assert!(held.reached(Duration::from_secs(30)));
        assert!(held.reached(Duration::ZERO));
        assert_eq!(fake.read(&file).expect("a read"), Some(b"old".to_vec()));
        held.release();
        writer.join().expect("the writer").expect("the held write");
    });
    assert_eq!(fake.read(&file).expect("a read"), Some(b"new".to_vec()));
    fake.replace_atomically(&file, b"after")
        .expect("a later replace is not held");
}

#[test]
fn the_fake_records_each_service_notice_in_order() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    for notice in [Notice::Ready, Notice::Alive, Notice::Stopping] {
        fake.service_notify(notice).expect("a notice");
    }
    assert_eq!(
        fake.operations(),
        [Notice::Ready, Notice::Alive, Notice::Stopping]
            .map(|notice| Operation::ServiceNotify { notice })
    );
}

#[test]
fn the_fake_fails_each_service_notice_once_told_to() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    fake.service_notify(Notice::Ready).expect("a notice");
    fake.fail_service_notify();
    for notice in [Notice::Alive, Notice::Stopping] {
        let failed = fake.service_notify(notice).expect_err("a failed notice");
        assert_eq!(failed.class, Class::Unavailable);
        assert_eq!(
            failed.to_string(),
            "could not notify the service manager: the fake platform fails this notice"
        );
    }
    assert_eq!(fake.operations().len(), 3, "a failed notice is recorded");
}

#[test]
fn the_fake_fails_a_signal_and_a_wait_once_told_to_and_records_both() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let program = PathBuf::from("/usr/bin/true");
    fake.script_exit(&program, 0);
    let mut child = fake.spawn(&ProcessSpec::new(&program)).expect("a process");
    fake.fail_signals();
    fake.fail_waits();
    let pid = child.id();

    let signalled = fake
        .signal(&child, Signal::Terminate)
        .expect_err("a failed signal");
    assert_eq!(signalled.class, Class::Unavailable);
    let waited = fake
        .wait(&mut child, Duration::ZERO)
        .expect_err("a failed wait");
    assert_eq!(waited.class, Class::Unavailable);

    let operations = fake.operations();
    for wanted in [
        Operation::Signal {
            pid,
            signal: Signal::Terminate,
        },
        Operation::Wait {
            pid,
            timeout: Duration::ZERO,
        },
    ] {
        assert!(operations.contains(&wanted), "{wanted:?} in {operations:?}");
    }
}

#[test]
fn the_fake_reports_the_capabilities_a_test_sets() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    assert_eq!(fake.capabilities(), Capabilities::ALL);
    let without = Capabilities {
        service_watchdog: false,
        ..Capabilities::ALL
    };
    fake.set_capabilities(without);
    assert_eq!(fake.capabilities(), without);
}

#[test]
fn the_fake_holds_the_watchdog_of_a_services_installed_spec() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let watched = ServiceSpec {
        watchdog: Some(Duration::from_secs(900)),
        ..spec("teamd")
    };
    let held = || fake.service_status("teamd").expect("a status").watchdog;
    assert_eq!(held(), None, "no service is installed");
    fake.service_install(&watched).expect("an install");
    assert_eq!(held(), watched.watchdog);
    fake.service_start("teamd").expect("a start");
    assert_eq!(held(), watched.watchdog);
    fake.service_restart("teamd").expect("a restart");
    assert_eq!(held(), watched.watchdog);
    fake.service_stop("teamd").expect("a stop");
    assert_eq!(held(), watched.watchdog);
    fake.service_install(&spec("teamd")).expect("a reinstall");
    assert_eq!(held(), None, "the reinstalled spec has no watchdog");
}

#[test]
fn the_fake_answers_a_test_set_peer_on_its_socket_pair() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_io()
        .build()
        .expect("a runtime");
    runtime.block_on(async {
        let (near, _far) = fake.socket_pair().expect("a socket pair");
        let own = fake.peer(&near).expect("the real peer");
        assert_eq!(own.pid, Some(std::process::id()));
        let set = Peer {
            uid: 4242,
            gid: 4343,
            pid: Some(4444),
        };
        fake.set_peer(Some(set));
        assert_eq!(fake.peer(&near).expect("the set peer"), set);
        fake.set_peer(None);
        assert_eq!(fake.peer(&near).expect("the real peer again"), own);
    });
}

#[test]
fn the_fake_walks_a_test_set_parent_then_the_real_process_table() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let own = std::process::id();
    let real = fake.ancestry(own).expect("the real ancestry");
    assert_eq!(real.first(), Some(&own));
    fake.set_parent(4_100_001, 4_100_002);
    fake.set_parent(4_100_002, own);
    let set = fake.ancestry(4_100_001).expect("the set ancestry");
    assert_eq!(set[..2], [4_100_001, 4_100_002]);
    assert_eq!(set[2..], real[..]);
    fake.set_parent(4_100_003, 4_100_004);
    fake.set_parent(4_100_004, 4_100_003);
    assert_eq!(
        fake.ancestry(4_100_003).expect("a loop ends the walk"),
        [4_100_003, 4_100_004]
    );
    assert!(
        fake.operations()
            .contains(&Operation::Ancestry { pid: 4_100_001 })
    );
}

#[test]
fn a_walk_stops_at_no_parent_at_pid_0_and_at_a_pid_met_twice() {
    let table = [(5, 4), (4, 1), (1, 0), (9, 8), (8, 9)];
    let parent = |pid: u32| {
        Ok(table
            .iter()
            .find(|(child, _)| *child == pid)
            .map(|(_, parent)| *parent))
    };
    assert_eq!(process::walk(5, parent), Ok(vec![5, 4, 1]));
    assert_eq!(process::walk(9, parent), Ok(vec![9, 8]));
    assert_eq!(process::walk(7, parent), Ok(vec![7]));
}

#[test]
fn the_fake_refuses_a_socket_or_spawn_path_outside_its_root() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let outside = tempfile::tempdir().expect("another temporary directory");
    let path = outside.path().join("teamd.sock");
    let expected = PlatformReason::OutsideFakeRoot {
        path: path.clone(),
        root: root.path().to_path_buf(),
    };
    let directory = ProcessSpec {
        directory: Some(path.clone()),
        ..ProcessSpec::new("/bin/true")
    };
    let output = ProcessSpec {
        stdout: Stdio::File(path.clone()),
        ..ProcessSpec::new("/bin/true")
    };
    let refusals = [
        fake.listen(&path).map(drop).expect_err("a listen"),
        fake.spawn(&directory).map(drop).expect_err("a directory"),
        fake.spawn(&output).map(drop).expect_err("an output file"),
    ];
    for refused in refusals {
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(refused.reason, Reason::from(expected.clone()));
    }
    assert!(fake.processes().is_empty(), "no refused spawn ran");
    assert!(
        std::fs::read_dir(outside.path())
            .expect("the outside directory")
            .next()
            .is_none(),
        "nothing was made outside the root"
    );
}

#[test]
fn the_fake_refuses_a_path_outside_its_root() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let outside = tempfile::tempdir().expect("another temporary directory");
    let escaping = root.path().join("..").join("ledger.jsonl");
    for path in [
        outside.path().join("ledger.jsonl"),
        escaping,
        Path::new("ledger.jsonl").to_path_buf(),
    ] {
        let refusals = [
            fake.append_line(&path, b"x").expect_err("an append"),
            fake.read(&path).expect_err("a read"),
            fake.read_tail(&path, 1).expect_err("a tail"),
            fake.read_from(&path, 0, &mut |_| ())
                .expect_err("a read from an offset"),
            fake.replace_atomically(&path, b"x").expect_err("a replace"),
            fake.file_state(&path).expect_err("a state"),
            fake.real_path(&path).expect_err("a real path"),
            fake.remove(&path).expect_err("a removal"),
            fake.create_dir_all(&path).expect_err("a directory"),
            fake.make_private(&path).expect_err("a private path"),
            fake.replace_private(&path, b"x")
                .expect_err("a private replace"),
            fake.lock_exclusive(&path, None)
                .map(drop)
                .expect_err("a lock"),
        ];
        for refused in refusals {
            assert_eq!(refused.class, Class::Refused);
            assert_eq!(
                refused.reason,
                Reason::from(PlatformReason::OutsideFakeRoot {
                    path: path.clone(),
                    root: root.path().to_path_buf()
                })
            );
        }
    }
    assert!(
        std::fs::read_dir(outside.path())
            .expect("the outside directory")
            .next()
            .is_none(),
        "nothing was written outside the root"
    );
}

#[test]
fn the_fake_refuses_an_environment_outside_its_root() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let outside = tempfile::tempdir().expect("another temporary directory");
    let homes = [
        Environment {
            home: outside.path().to_path_buf(),
            ..Environment::inside(root.path())
        },
        Environment {
            team_home: Some(OsString::from(outside.path())),
            ..Environment::inside(root.path())
        },
        Environment {
            temp: None,
            ..Environment::inside(root.path())
        },
        Environment {
            search_path: Some(std::env::join_paths([root.path(), outside.path()]).expect("a PATH")),
            ..Environment::inside(root.path())
        },
    ];
    for environment in homes {
        let refused = FakePlatform::with_environment(root.path(), environment)
            .expect_err("an environment outside the root");
        assert_eq!(refused.class, Class::Refused);
    }
}

#[test]
fn the_fake_refuses_a_setting_naming_a_team_home_outside_its_root() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let outside = tempfile::tempdir().expect("another temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let config = fake.environment().config_dir();
    std::fs::create_dir_all(&config).expect("the config directory");
    std::fs::write(
        config.join("home"),
        format!("{}\n", outside.path().display()),
    )
    .expect("the setting");
    let refused = fake.team_home().expect_err("a team home outside the root");
    assert_eq!(
        refused.reason,
        Reason::from(PlatformReason::OutsideFakeRoot {
            path: outside.path().to_path_buf(),
            root: root.path().to_path_buf()
        })
    );
}

fn installed_program(root: &Path, fake: &FakePlatform) -> PathBuf {
    let program = root.join("teamd");
    fs::write(&program, "first").expect("a program file");
    let service = ServiceSpec {
        program: program.clone(),
        ..spec("teamd")
    };
    fake.service_install(&service).expect("an install");
    program
}

#[test]
fn a_started_services_program_is_its_spec_programs_identity() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let program = installed_program(root.path(), &fake);
    assert_eq!(
        fake.service_status("teamd").expect("a status").program,
        None
    );
    fake.service_start("teamd").expect("a start");
    let identity = FileIdentity::of(&program).expect("the program's identity");
    assert_eq!(
        fake.service_status("teamd").expect("a status").program,
        Some(identity)
    );
}

#[test]
fn a_file_replaced_after_the_start_leaves_the_old_identity_and_a_restart_reads_the_new() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let program = installed_program(root.path(), &fake);
    fake.service_start("teamd").expect("a start");
    let old = FileIdentity::of(&program).expect("the old identity");
    let replacement = root.path().join("teamd.new");
    fs::write(&replacement, "second").expect("a replacement");
    fs::rename(&replacement, &program).expect("a replace");
    let new = FileIdentity::of(&program).expect("the new identity");
    assert_ne!(old, new, "the replacement is another file");
    assert_eq!(
        fake.service_status("teamd").expect("a status").program,
        Some(old)
    );
    fake.service_restart("teamd").expect("a restart");
    assert_eq!(
        fake.service_status("teamd").expect("a status").program,
        Some(new)
    );
}

#[test]
fn a_stop_clears_the_services_program() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    installed_program(root.path(), &fake);
    fake.service_start("teamd").expect("a start");
    fake.service_stop("teamd").expect("a stop");
    assert_eq!(
        fake.service_status("teamd").expect("a status").program,
        None
    );
}

#[test]
fn a_service_whose_program_is_missing_runs_with_no_identity() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let service = ServiceSpec {
        program: root.path().join("missing"),
        ..spec("teamd")
    };
    fake.service_install(&service).expect("an install");
    fake.service_start("teamd").expect("a start");
    let status = fake.service_status("teamd").expect("a status");
    assert!(status.active);
    assert_eq!(status.program, None);
}

#[test]
fn keep_running_on_stop_records_the_stop_and_leaves_the_service_active() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let program = installed_program(root.path(), &fake);
    fake.service_start("teamd").expect("a start");
    let before = fake.service_status("teamd").expect("a status");
    fake.keep_running_on_stop();
    fake.service_stop("teamd").expect("a stop");
    assert!(
        fake.operations().contains(&Operation::ServiceStop {
            name: "teamd".to_owned()
        }),
        "the stop is recorded"
    );
    assert_eq!(fake.service_status("teamd").expect("a status"), before);
    assert_eq!(before.program, FileIdentity::of(&program));
}

#[test]
fn a_draining_stop_or_restart_is_cut_and_shows_the_old_process_stopping_until_it_is_drained() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    installed_program(root.path(), &fake);
    fake.service_start("teamd").expect("a start");
    fake.drain_stops();
    for (verb, command) in [
        (
            FakePlatform::service_stop as fn(&FakePlatform, &str) -> _,
            "stop",
        ),
        (FakePlatform::service_restart, "restart"),
    ] {
        let old = fake.service_status("teamd").expect("a status").main_pid;
        let error = verb(&fake, "teamd").expect_err("cut");
        assert_eq!(
            error.reason,
            Reason::Platform(PlatformReason::CommandTimedOut {
                command: command.to_owned(),
                limit: Duration::from_secs(10),
            })
        );
        let stopping = fake.service_status("teamd").expect("a status");
        assert_eq!(
            (
                stopping.active,
                stopping.stopping,
                stopping.main_pid,
                stopping.program
            ),
            (false, true, old, None),
            "{command}"
        );
        if command == "stop" {
            fake.drained("teamd").expect("drained");
            assert_eq!(
                fake.service_status("teamd").expect("a status"),
                ServiceStatus {
                    installed: true,
                    ..ServiceStatus::NOT_INSTALLED
                }
            );
            fake.service_start("teamd").expect("a start");
        }
    }
    let restarted_from = fake.service_status("teamd").expect("a status").main_pid;
    fake.drained("teamd").expect("drained");
    let started = fake.service_status("teamd").expect("a status");
    assert!(started.active && !started.stopping, "{started:?}");
    assert!(started.main_pid.is_some() && started.main_pid != restarted_from);
}

#[test]
fn file_identity_of_a_missing_path_is_none() {
    let root = tempfile::tempdir().expect("a temporary directory");
    assert_eq!(FileIdentity::of(&root.path().join("missing")), None);
}

#[test]
fn the_fakes_bound_sockets_read_can_fail_once_and_be_slow_and_records_its_limit() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let socket = PathBuf::from("/x/42.sock");
    fake.set_bound_sockets(42, vec![socket.clone()]);
    fake.fail_next_bound_sockets();
    let failure = fake
        .bound_sockets(42, Duration::from_secs(3))
        .expect_err("the failing read");
    assert_eq!(failure.class, Class::Unavailable);
    assert_eq!(
        failure.to_string(),
        "the sockets process 42 has bound could not be read: the fake platform fails this read"
    );
    assert_eq!(
        fake.bound_sockets(42, Duration::from_secs(3))
            .expect("the next read"),
        [socket]
    );
    fake.delay_bound_sockets(Duration::from_millis(300));
    let began = std::time::Instant::now();
    fake.bound_sockets(42, Duration::from_millis(10))
        .expect("a slow read ignores the limit it is given");
    assert!(began.elapsed() >= Duration::from_millis(300));
    assert!(fake.operations().contains(&Operation::BoundSockets {
        pid: 42,
        limit: Duration::from_millis(10),
    }));
}

#[test]
fn an_unreadable_parent_and_unreadable_sockets_say_their_own_words_alone() {
    assert_eq!(
        process::ancestry_unreadable(7, "ps lists no such process").to_string(),
        "the parent of process 7 could not be read: ps lists no such process"
    );
    assert_eq!(
        process::sockets_unreadable(7, "lsof timed out").to_string(),
        "the sockets process 7 has bound could not be read: lsof timed out"
    );
}
