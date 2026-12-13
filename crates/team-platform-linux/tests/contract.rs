#![cfg(target_os = "linux")]

use std::path::Path;

use team_model::error::Error;
use team_platform::Environment;
use team_platform::contract::Subject;
use team_platform_linux::LinuxPlatform;
use team_platform_linux::systemd::user_manager_answers;

struct Linux;

impl Subject for Linux {
    type Platform = LinuxPlatform;

    fn platform(_root: &Path, environment: Environment) -> Result<LinuxPlatform, Error> {
        Ok(LinuxPlatform::new(environment))
    }

    fn service_platform(_root: &Path) -> Result<LinuxPlatform, String> {
        if std::env::var_os("AGENT_TEAM_LIVE_SYSTEMD").is_none_or(|value| value != "1") {
            return Err(
                "it installs a unit in the live systemd user manager, so it runs only with AGENT_TEAM_LIVE_SYSTEMD=1"
                    .to_owned(),
            );
        }
        let platform = LinuxPlatform::from_process().map_err(|error| error.to_string())?;
        if !user_manager_answers(&platform) {
            return Err("no systemd user manager answers systemctl --user".to_owned());
        }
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
    if std::env::var_os("AGENT_TEAM_LIVE_SYSTEMD").is_some_and(|value| value == "1") {
        return;
    }
    let root = tempfile::tempdir().expect("a temporary directory");
    match Linux::service_platform(root.path()) {
        Ok(_) => panic!("the live service case ran with AGENT_TEAM_LIVE_SYSTEMD unset"),
        Err(reason) => assert!(reason.contains("AGENT_TEAM_LIVE_SYSTEMD=1"), "{reason}"),
    }
}
