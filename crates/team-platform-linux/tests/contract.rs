#![cfg(target_os = "linux")]

use std::path::Path;

use team_model::error::Error;
use team_platform::Environment;
use team_platform::contract::Subject;
use team_platform_linux::LinuxPlatform;

struct Linux;

impl Subject for Linux {
    type Platform = LinuxPlatform;

    fn platform(_root: &Path, environment: Environment) -> Result<LinuxPlatform, Error> {
        Ok(LinuxPlatform::new(environment))
    }
}

team_platform::contract_suite!(Linux);
