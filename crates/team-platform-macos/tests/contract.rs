#![cfg(target_os = "macos")]

use std::path::Path;

use team_model::error::Error;
use team_platform::Environment;
use team_platform::contract::Subject;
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
