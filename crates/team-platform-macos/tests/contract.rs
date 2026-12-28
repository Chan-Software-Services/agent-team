#![cfg(test)]
#![cfg(target_os = "macos")]

use std::env;
use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::{self, Command};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use team_model::error::Error;
use team_platform::contract::Subject;
use team_platform::{Environment, Platform, ServiceSpec, ServiceStatus};
use team_platform_macos::MacPlatform;

const NO_PLATFORM: &str = "AGENT_TEAM_LIVE_LAUNCHD=1 asks for the live service case, and this process gives no platform to run it on: set HOME, or unset AGENT_TEAM_LIVE_LAUNCHD";
const NO_DOMAIN: &str = "AGENT_TEAM_LIVE_LAUNCHD=1 asks for the live service case, and no launchd GUI domain answers launchctl print gui/<uid>: run it in a logged-in desktop session, or unset AGENT_TEAM_LIVE_LAUNCHD";

struct Mac;

impl Subject for Mac {
    type Platform = MacPlatform;
    const LONG_ROUNDS: usize = 10;

    fn platform(_root: &Path, environment: Environment) -> Result<MacPlatform, Error> {
        Ok(MacPlatform::new(environment))
    }

    fn service_platform(_root: &Path) -> Result<MacPlatform, String> {
        if env::var_os("AGENT_TEAM_LIVE_LAUNCHD").is_none_or(|value| value != "1") {
            return Err(
                "it installs a job in the live launchd GUI domain, so it runs only with AGENT_TEAM_LIVE_LAUNCHD=1"
                    .to_owned(),
            );
        }
        let platform = MacPlatform::from_process().expect(NO_PLATFORM);
        assert!(platform.gui_domain_answers(), "{NO_DOMAIN}");
        Ok(platform)
    }
}

team_platform::contract_suite!(Mac);

#[test]
fn a_processs_bound_sockets_are_the_paths_it_listens_on() {
    team_platform::contract::a_processs_bound_sockets_are_the_paths_it_listens_on::<Mac>();
}

#[test]
fn the_live_service_case_is_skipped_unless_it_is_asked_for() {
    if env::var_os("AGENT_TEAM_LIVE_LAUNCHD").is_some_and(|value| value == "1") {
        return;
    }
    let root = tempfile::tempdir().expect("a temporary directory");
    match Mac::service_platform(root.path()) {
        Ok(_) => panic!("the live service case ran with AGENT_TEAM_LIVE_LAUNCHD unset"),
        Err(reason) => assert!(reason.contains("AGENT_TEAM_LIVE_LAUNCHD=1"), "{reason}"),
    }
}

const CHILD: &str = "TEAM_PLATFORM_MACOS_LIVE_CHILD";

fn asked_for_in_a_child(test: &str, home: Option<&Path>) -> Option<String> {
    let root = tempfile::tempdir().expect("a temporary directory");
    if env::var_os(CHILD).is_some() {
        let _ = Mac::service_platform(root.path());
        return None;
    }
    let bin = root.path().join("bin");
    fs::create_dir(&bin).expect("the stub's directory");
    symlink("/usr/bin/false", bin.join("launchctl")).expect("the failing stub");
    let mut child = Command::new(env::current_exe().expect("this test binary"));
    child
        .args(["--exact", test])
        .env(CHILD, "1")
        .env("AGENT_TEAM_LIVE_LAUNCHD", "1")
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
fn an_asked_for_live_case_with_no_gui_domain_fails() {
    let home = tempfile::tempdir().expect("a temporary directory");
    if let Some(said) = asked_for_in_a_child(
        "an_asked_for_live_case_with_no_gui_domain_fails",
        Some(home.path()),
    ) {
        assert!(said.contains(NO_DOMAIN), "{said}");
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

struct Installed<'a> {
    platform: &'a MacPlatform,
    name: String,
}

impl Drop for Installed<'_> {
    fn drop(&mut self) {
        let _ = self.platform.service_uninstall(&self.name);
    }
}

fn job_name(case: &str) -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("a clock after 1970")
        .subsec_nanos();
    format!("agent-team-contract-{case}-{}-{nanos}", process::id())
}

fn await_new_process(platform: &MacPlatform, name: &str, old: Option<u32>) -> u32 {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        let status = platform.service_status(name).expect("the status");
        if let Some(pid) = status.main_pid.filter(|pid| Some(*pid) != old) {
            assert!(status.installed && status.active, "{status:?}");
            return pid;
        }
        assert!(
            Instant::now() < deadline,
            "no process other than {old:?} came: {status:?}"
        );
        thread::sleep(Duration::from_millis(200));
    }
}

fn await_line(file: &Path) -> String {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        let written = fs::read_to_string(file).unwrap_or_default();
        if written.ends_with('\n') {
            return written;
        }
        assert!(
            Instant::now() < deadline,
            "nothing wrote {}",
            file.display()
        );
        thread::sleep(Duration::from_millis(200));
    }
}

fn kill(pid: u32) {
    let killed = Command::new("/bin/kill")
        .args(["-KILL", &pid.to_string()])
        .status()
        .expect("kill runs");
    assert!(killed.success(), "{killed}");
}

#[test]
fn a_killed_service_comes_back() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = match Mac::service_platform(root.path()) {
        Ok(platform) => platform,
        Err(reason) => {
            eprintln!("skipped: {reason}");
            return;
        }
    };
    let name = job_name("killed");
    platform
        .service_install(&ServiceSpec {
            name: name.clone(),
            description: "agent-team's contract suite, 100% temporary".to_owned(),
            program: PathBuf::from("/bin/sh"),
            args: vec!["-c".to_owned(), "exec sleep 600".to_owned()],
            environment: Vec::new(),
            working_directory: Some(root.path().to_path_buf()),
            watchdog: None,
            stop_limit: None,
        })
        .expect("the install");
    let installed = Installed {
        platform: &platform,
        name: name.clone(),
    };
    platform.service_start(&name).expect("the start");
    let first = await_new_process(&platform, &name, None);
    kill(first);
    await_new_process(&platform, &name, Some(first));
    drop(installed);
    assert_eq!(
        platform.service_status(&name).expect("the status"),
        ServiceStatus::NOT_INSTALLED
    );
}

#[test]
fn a_job_started_again_on_its_loaded_definition_does_not_match_a_newer_one() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = match Mac::service_platform(root.path()) {
        Ok(platform) => platform,
        Err(reason) => {
            eprintln!("skipped: {reason}");
            return;
        }
    };
    let name = job_name("loaded");
    let defined = |value: &str| ServiceSpec {
        name: name.clone(),
        description: "agent-team's contract suite, 100% temporary".to_owned(),
        program: PathBuf::from("/bin/sh"),
        args: vec![
            "-c".to_owned(),
            "echo \"$AGENT_TEAM_CONTRACT\" > ran; exec sleep 600".to_owned(),
        ],
        environment: vec![("AGENT_TEAM_CONTRACT".to_owned(), value.to_owned())],
        working_directory: Some(root.path().to_path_buf()),
        watchdog: None,
        stop_limit: None,
    };
    let (older, newer) = (defined("1"), defined("2"));
    platform.service_install(&older).expect("the install");
    let _installed = Installed {
        platform: &platform,
        name: name.clone(),
    };
    platform.service_start(&name).expect("the start");
    let first = await_new_process(&platform, &name, None);
    let ran = root.path().join("ran");
    assert_eq!(await_line(&ran), "1\n");
    assert!(platform.service_matches(&older).expect("the match"));
    thread::sleep(Duration::from_millis(1100));
    platform
        .service_install(&newer)
        .expect("the changed install");
    fs::remove_file(&ran).expect("ran removed");
    kill(first);
    let again = await_new_process(&platform, &name, Some(first));
    assert_eq!(await_line(&ran), "1\n", "launchd ran the file's definition");
    assert!(
        !platform.service_matches(&newer).expect("the match"),
        "a job running the older definition matches the newer one"
    );
    fs::remove_file(&ran).expect("ran removed");
    platform.service_restart(&name).expect("the restart");
    await_new_process(&platform, &name, Some(again));
    assert_eq!(await_line(&ran), "2\n");
    assert!(platform.service_matches(&newer).expect("the match"));
}
