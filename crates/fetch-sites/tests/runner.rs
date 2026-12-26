#![cfg(test)]

use std::fs::{self, File};
use std::path::Path;
use std::time::{Duration, SystemTime};

use fetch_sites::in_use::InUse;
use fetch_sites::sandbox::{Inside, Sandbox};
use fetch_sites::stage::{Runner, Stage};
use team_platform::Environment;
use team_platform::fake::{FakePlatform, Operation};

fn platform(root: &Path) -> FakePlatform {
    for directory in ["bin", "tmp", "work"] {
        fs::create_dir_all(root.join(directory)).unwrap();
    }
    FakePlatform::with_environment(
        root,
        Environment {
            search_path: Some(root.join("bin").into()),
            ..Environment::inside(root)
        },
    )
    .unwrap()
}

fn inside() -> Inside {
    Inside::program(env!("CARGO_BIN_EXE_fetch-inside"))
}

fn assert_unavailable(sandbox: &Sandbox<'_>, root: &Path, words: &str) {
    let stage = Stage::new("/usr/bin/true", Duration::from_secs(10));
    assert_eq!(sandbox.ready().unwrap_err().to_string(), words);
    assert_eq!(
        sandbox
            .run(&stage, &root.join("work"))
            .unwrap_err()
            .to_string(),
        words
    );
}

fn started(platform: &FakePlatform) -> usize {
    platform
        .operations()
        .iter()
        .filter(|operation| matches!(operation, Operation::Spawn { .. }))
        .count()
}

#[test]
fn on_macos_the_runner_says_there_is_no_sandbox_and_starts_nothing() {
    let root = tempfile::tempdir().unwrap();
    let platform = platform(root.path());
    let sandbox = Sandbox::new(&platform, inside()).on("macos");
    assert_unavailable(
        &sandbox,
        root.path(),
        "no sandbox on macos yet, so nothing was fetched",
    );
    assert_eq!(started(&platform), 0);
}

#[test]
fn with_no_bubblewrap_on_path_the_runner_is_unavailable_and_starts_nothing() {
    let root = tempfile::tempdir().unwrap();
    let platform = platform(root.path());
    let sandbox = Sandbox::new(&platform, inside()).on("linux");
    assert_unavailable(
        &sandbox,
        root.path(),
        "the sandbox does not start here, so nothing was fetched: bubblewrap (bwrap) is not on PATH",
    );
    assert_eq!(started(&platform), 0);
}

#[test]
fn what_a_killed_fetch_left_in_the_temporary_directory_goes_after_two_hours() {
    let root = tempfile::tempdir().unwrap();
    let platform = platform(root.path());
    let temporary = root.path().join("tmp");
    let planted = |name: &str, minutes: u64| {
        let directory = temporary.join(name);
        fs::create_dir(&directory).unwrap();
        fs::write(directory.join("output"), "what a stage said").unwrap();
        let at = SystemTime::now() - Duration::from_secs(minutes * 60);
        File::open(&directory).unwrap().set_modified(at).unwrap();
        directory
    };
    planted("team-fetch-killed", 121);
    planted("team-fetch-recent", 119);
    let _running = InUse::mark(&planted("team-fetch-active", 121)).unwrap();
    planted("team-fetch-my-notes", 121);
    planted("another-programs", 121);

    let sandbox = Sandbox::new(&platform, inside()).on("linux");
    sandbox.ready().unwrap_err();

    let mut left = fs::read_dir(&temporary)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect::<Vec<_>>();
    left.sort();
    assert_eq!(
        left,
        [
            "another-programs",
            "team-fetch-active",
            "team-fetch-my-notes",
            "team-fetch-recent"
        ]
    );
}

#[cfg(target_os = "linux")]
mod with_a_stand_in {
    use std::os::unix::fs::{PermissionsExt, symlink};

    use rustix::io::{FdFlags, fcntl_setfd};
    use team_fetch::failure::Failure;

    use super::*;

    fn stand_in(root: &Path, script: &str) {
        let program = root.join("bin/bwrap");
        fs::write(&program, format!("#!/usr/bin/bash\n{script}\n")).unwrap();
        fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).unwrap();
        symlink("/usr/bin/bash", root.join("bin/bash")).unwrap();
    }

    #[test]
    fn a_bubblewrap_that_does_not_start_is_named_by_its_first_line_and_tried_once() {
        let root = tempfile::tempdir().unwrap();
        let platform = platform(root.path());
        stand_in(
            root.path(),
            "printf 'bwrap: No permissions to create new namespace\\nsecond line\\n' >&2; exit 1",
        );
        let sandbox = Sandbox::new(&platform, inside()).on("linux");
        assert_unavailable(
            &sandbox,
            root.path(),
            "the sandbox does not start here, so nothing was fetched: bwrap: No permissions to create new namespace",
        );
        assert_eq!(started(&platform), 1);
    }

    #[test]
    fn a_temporary_directory_that_is_gone_is_not_called_a_sandbox_that_does_not_start() {
        let root = tempfile::tempdir().unwrap();
        let platform = platform(root.path());
        stand_in(root.path(), "exit 0");
        fs::remove_dir(root.path().join("tmp")).unwrap();
        let sandbox = Sandbox::new(&platform, inside()).on("linux");
        let failure = sandbox.ready().unwrap_err();
        assert!(
            matches!(failure, Failure::LocalError { line: Some(_) }),
            "{failure}"
        );
        assert_eq!(started(&platform), 0);
    }

    #[test]
    fn bubblewrap_starts_with_no_variable_and_no_descriptor_of_its_callers() {
        let root = tempfile::tempdir().unwrap();
        let platform = platform(root.path());
        stand_in(
            root.path(),
            r#"cd "${0%/*}/.."; /usr/bin/env > environment; for fd in /proc/$$/fd/*; do readlink "$fd"; done > descriptors; exit 0"#,
        );
        let planted = fs::File::create(root.path().join("planted")).unwrap();
        fcntl_setfd(&planted, FdFlags::empty()).unwrap();
        Sandbox::new(&platform, inside())
            .on("linux")
            .ready()
            .unwrap();

        let read = |name: &str| fs::read_to_string(root.path().join(name)).unwrap();
        let environment = read("environment");
        let names = environment
            .lines()
            .map(|line| line.split('=').next().unwrap())
            .filter(|name| !["PWD", "OLDPWD", "SHLVL", "_"].contains(name))
            .collect::<Vec<_>>();
        assert_eq!(names, Vec::<&str>::new());
        assert!(!read("descriptors").contains("/planted"));
        drop(planted);
    }
}
