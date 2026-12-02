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
        if !user_manager_answers() {
            return Err("no systemd user manager answers systemctl --user".to_owned());
        }
        LinuxPlatform::from_process().map_err(|error| error.to_string())
    }
}

team_platform::contract_suite!(Linux);
