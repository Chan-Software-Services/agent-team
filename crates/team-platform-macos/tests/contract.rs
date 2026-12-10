#![cfg(target_os = "macos")]

use std::path::{Path, PathBuf};
use std::process::{self, Command};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use team_model::error::Error;
use team_platform::contract::Subject;
use team_platform::{Environment, Platform, ServiceSpec, ServiceStatus};
use team_platform_macos::MacPlatform;

struct Mac;

impl Subject for Mac {
    type Platform = MacPlatform;

    fn platform(_root: &Path, environment: Environment) -> Result<MacPlatform, Error> {
        Ok(MacPlatform::new(environment))
    }

    fn service_platform(_root: &Path) -> Result<MacPlatform, String> {
        if std::env::var_os("AGENT_TEAM_LIVE_LAUNCHD").is_none_or(|value| value != "1") {
            return Err(
                "it installs a job in the live launchd GUI domain, so it runs only with AGENT_TEAM_LIVE_LAUNCHD=1"
                    .to_owned(),
            );
        }
        let platform = MacPlatform::from_process().map_err(|error| error.to_string())?;
        if !platform.gui_domain_answers() {
            return Err("no launchd GUI domain answers launchctl print gui/<uid>".to_owned());
        }
        Ok(platform)
    }
}

team_platform::contract_suite!(Mac);

#[test]
fn the_live_service_case_is_skipped_unless_it_is_asked_for() {
    if std::env::var_os("AGENT_TEAM_LIVE_LAUNCHD").is_some_and(|value| value == "1") {
        return;
    }
    let root = tempfile::tempdir().expect("a temporary directory");
    match Mac::service_platform(root.path()) {
        Ok(_) => panic!("the live service case ran with AGENT_TEAM_LIVE_LAUNCHD unset"),
        Err(reason) => assert!(reason.contains("AGENT_TEAM_LIVE_LAUNCHD=1"), "{reason}"),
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
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("a clock after 1970")
        .subsec_nanos();
    let name = format!("agent-team-contract-killed-{}-{nanos}", process::id());
    platform
        .service_install(&ServiceSpec {
            name: name.clone(),
            description: "agent-team's contract suite, 100% temporary".to_owned(),
            program: PathBuf::from("/bin/sh"),
            args: vec!["-c".to_owned(), "exec sleep 600".to_owned()],
            environment: Vec::new(),
            working_directory: Some(root.path().to_path_buf()),
            watchdog: None,
        })
        .expect("the install");
    let installed = Installed {
        platform: &platform,
        name: name.clone(),
    };
    platform.service_start(&name).expect("the start");
    let await_new_process = |old: Option<u32>| {
        let deadline = Instant::now() + Duration::from_secs(20);
        loop {
            let status = platform.service_status(&name).expect("the status");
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
    };
    let first = await_new_process(None);
    let killed = Command::new("/bin/kill")
        .args(["-KILL", &first.to_string()])
        .status()
        .expect("kill runs");
    assert!(killed.success(), "{killed}");
    await_new_process(Some(first));
    drop(installed);
    assert_eq!(
        platform.service_status(&name).expect("the status"),
        ServiceStatus::NOT_INSTALLED
    );
}
