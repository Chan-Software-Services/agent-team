use std::ffi::OsString;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use team_model::error::{Class, Reason};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{
    Environment, Peer, Platform, ProcessSpec, ServiceSpec, ServiceStatus, Signal, Stdio, process,
};

fn spec(name: &str) -> ServiceSpec {
    ServiceSpec {
        name: name.to_owned(),
        description: "a fake service".to_owned(),
        program: PathBuf::from("/usr/bin/teamd"),
        args: vec!["run".to_owned()],
        environment: vec![("TEAM_HOME".to_owned(), "/srv/team".to_owned())],
        working_directory: None,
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
    fake.replace_atomically(&file, b"two\n").expect("a replace");
    drop(guard);
    fake.team_home().expect_err("no team home is named");
    fake.machine().expect_err("no machine is named");
    let _ = (
        fake.config_dir(),
        fake.state_dir(),
        fake.runtime_dir(),
        fake.temp_dir(),
    );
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
    let watched = vec![file.clone()];
    fake.watch(&watched, Duration::from_secs(2))
        .expect("a watch");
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
            Operation::ReplaceAtomically {
                path: file,
                bytes: b"two\n".to_vec()
            },
            Operation::TeamHome,
            Operation::Machine,
            Operation::ConfigDir,
            Operation::StateDir,
            Operation::RuntimeDir,
            Operation::TempDir,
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
            Operation::Watch {
                paths: watched,
                interval: Duration::from_secs(2)
            },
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
        Reason::InvalidServiceName("../teamd".to_owned())
    );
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
fn a_stat_line_gives_its_parent_even_when_the_command_holds_a_parenthesis() {
    assert_eq!(
        process::parent_in_stat("4242 (claude) S 4141 4242 4242 0 -1"),
        Some(4141)
    );
    assert_eq!(
        process::parent_in_stat("4242 (a) b (c) R 77 4242"),
        Some(77)
    );
    assert_eq!(process::parent_in_stat("4242 claude S 4141"), None);
    assert_eq!(process::parent_in_stat("4242 (claude) S"), None);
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
fn the_fake_refuses_a_socket_watch_or_spawn_path_outside_its_root() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let outside = tempfile::tempdir().expect("another temporary directory");
    let path = outside.path().join("teamd.sock");
    let expected = Reason::OutsideFakeRoot {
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
        fake.watch(std::slice::from_ref(&path), Duration::from_secs(1))
            .map(drop)
            .expect_err("a watch"),
        fake.spawn(&directory).map(drop).expect_err("a directory"),
        fake.spawn(&output).map(drop).expect_err("an output file"),
    ];
    for refused in refusals {
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(refused.reason, expected);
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
            fake.replace_atomically(&path, b"x").expect_err("a replace"),
            fake.lock_exclusive(&path, None)
                .map(drop)
                .expect_err("a lock"),
        ];
        for refused in refusals {
            assert_eq!(refused.class, Class::Refused);
            assert_eq!(
                refused.reason,
                Reason::OutsideFakeRoot {
                    path: path.clone(),
                    root: root.path().to_path_buf()
                }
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
        Reason::OutsideFakeRoot {
            path: outside.path().to_path_buf(),
            root: root.path().to_path_buf()
        }
    );
}
