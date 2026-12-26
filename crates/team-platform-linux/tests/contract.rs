#![cfg(test)]
#![cfg(target_os = "linux")]

use std::env;
use std::fs;
use std::io::ErrorKind;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::process::Command;
use std::thread;
use std::time::Duration;

use team_model::error::Error;
use team_platform::Environment;
use team_platform::contract::Subject;
use team_platform_linux::LinuxPlatform;

const NO_PLATFORM: &str = "AGENT_TEAM_LIVE_SYSTEMD=1 asks for the live service case, and this process gives no platform to run it on";
const NO_MANAGER: &str = "AGENT_TEAM_LIVE_SYSTEMD=1 asks for the live service case, and no systemd user manager answers systemctl --user: start one (loginctl enable-linger) or unset it";

struct Linux;

impl Subject for Linux {
    type Platform = LinuxPlatform;

    fn platform(_root: &Path, environment: Environment) -> Result<LinuxPlatform, Error> {
        Ok(LinuxPlatform::new(environment))
    }

    fn service_platform(_root: &Path) -> Result<LinuxPlatform, String> {
        if env::var_os("AGENT_TEAM_LIVE_SYSTEMD").is_none_or(|value| value != "1") {
            return Err(
                "it installs a unit in the live systemd user manager, so it runs only with AGENT_TEAM_LIVE_SYSTEMD=1"
                    .to_owned(),
            );
        }
        let platform = LinuxPlatform::from_process().expect(NO_PLATFORM);
        assert!(platform.user_manager_answers(), "{NO_MANAGER}");
        Ok(platform)
    }
}

team_platform::contract_suite!(Linux);

#[test]
fn a_processs_bound_sockets_are_the_paths_it_listens_on() {
    team_platform::contract::a_processs_bound_sockets_are_the_paths_it_listens_on::<Linux>();
}

#[test]
fn the_live_service_case_is_skipped_unless_it_is_asked_for() {
    if env::var_os("AGENT_TEAM_LIVE_SYSTEMD").is_some_and(|value| value == "1") {
        return;
    }
    let root = tempfile::tempdir().expect("a temporary directory");
    match Linux::service_platform(root.path()) {
        Ok(_) => panic!("the live service case ran with AGENT_TEAM_LIVE_SYSTEMD unset"),
        Err(reason) => assert!(reason.contains("AGENT_TEAM_LIVE_SYSTEMD=1"), "{reason}"),
    }
}

fn failing_systemctl(bin: &Path) {
    fs::create_dir_all(bin).expect("the stub's directory");
    let program = bin.join("systemctl");
    fs::write(&program, "#!/bin/sh\nexit 1\n").expect("the stub is written");
    fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).expect("the stub runs");
    for _ in 0..500 {
        match Command::new(&program).status() {
            Err(error) if error.kind() == ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            status => {
                assert!(
                    !status.expect("the stub starts").success(),
                    "the stub fails"
                );
                return;
            }
        }
    }
    panic!("{} stayed open for writing", program.display());
}

const CHILD: &str = "TEAM_PLATFORM_LINUX_LIVE_CHILD";

fn asked_for_in_a_child(test: &str, home: Option<&Path>) -> Option<String> {
    let root = tempfile::tempdir().expect("a temporary directory");
    if env::var_os(CHILD).is_some() {
        let _ = Linux::service_platform(root.path());
        return None;
    }
    let bin = root.path().join("bin");
    failing_systemctl(&bin);
    let mut child = Command::new(env::current_exe().expect("this test binary"));
    child
        .args(["--exact", test])
        .env(CHILD, "1")
        .env("AGENT_TEAM_LIVE_SYSTEMD", "1")
        .env("PATH", &bin);
    match home {
        Some(home) => child.env("HOME", home),
        None => child.env_remove("HOME"),
    };
    let output = child.output().expect("the child test runs");
    let said = format!(
        "{}{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(!output.status.success(), "{said}");
    Some(said)
}

#[test]
fn an_asked_for_live_case_with_no_user_manager_fails() {
    let home = tempfile::tempdir().expect("a temporary directory");
    if let Some(said) = asked_for_in_a_child(
        "an_asked_for_live_case_with_no_user_manager_fails",
        Some(home.path()),
    ) {
        assert!(said.contains(NO_MANAGER), "{said}");
    }
}

#[test]
fn an_asked_for_live_case_whose_platform_cannot_be_read_fails() {
    if let Some(said) = asked_for_in_a_child(
        "an_asked_for_live_case_whose_platform_cannot_be_read_fails",
        None,
    ) {
        assert!(said.contains(NO_PLATFORM), "{said}");
    }
}
