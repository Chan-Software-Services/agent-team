use std::ffi::OsString;
use std::path::Path;
use std::time::Duration;

use team_model::error::{Class, Reason};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{Environment, Platform};

#[test]
fn the_fake_records_each_operation() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let fake = FakePlatform::new(root.path()).expect("the fake");
    let file = root.path().join("ledger.jsonl");
    let lock = root.path().join("ledger.jsonl.lock");
    let wait = Some(Duration::from_secs(1));
    let guard = fake.lock_exclusive(&lock, wait).expect("the lock");
    fake.append_line(&file, b"one").expect("an append");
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
    assert_eq!(
        fake.operations(),
        vec![
            Operation::LockExclusive { path: lock, wait },
            Operation::AppendLine {
                path: file.clone(),
                bytes: b"one".to_vec()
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
        ]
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
