use std::path::PathBuf;
use std::time::{Duration, SystemTime};

use team_model::error::{Error, Reason};

use crate::files::FileIdentity;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServiceSpec {
    pub name: String,
    pub description: String,
    pub program: PathBuf,
    pub args: Vec<String>,
    pub environment: Vec<(String, String)>,
    pub working_directory: Option<PathBuf>,
    pub watchdog: Option<Duration>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ServiceStatus {
    pub installed: bool,
    pub active: bool,
    pub main_pid: Option<u32>,
    pub since: Option<SystemTime>,
    pub watchdog: Option<Duration>,
    pub program: Option<FileIdentity>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Notice {
    Ready,
    Alive,
    Stopping,
}

impl ServiceStatus {
    pub const NOT_INSTALLED: ServiceStatus = ServiceStatus {
        installed: false,
        active: false,
        main_pid: None,
        since: None,
        watchdog: None,
        program: None,
    };
}

pub fn check_name(name: &str) -> Result<(), Error> {
    let allowed =
        |character: char| character.is_ascii_alphanumeric() || matches!(character, '-' | '_' | '.');
    if name.is_empty() || name.starts_with('.') || !name.chars().all(allowed) {
        return Err(Error::refused(Reason::InvalidServiceName(name.to_owned())));
    }
    Ok(())
}
