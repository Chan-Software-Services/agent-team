use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use team_model::error::{Error, FileAction, PlatformReason};

use crate::files::{self, FileIdentity};

pub const STOP_LIMIT: Duration = Duration::from_secs(330);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServiceSpec {
    pub name: String,
    pub description: String,
    pub program: PathBuf,
    pub args: Vec<String>,
    pub environment: Vec<(String, String)>,
    pub working_directory: Option<PathBuf>,
    pub watchdog: Option<Duration>,
    pub stop_limit: Option<Duration>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ServiceStatus {
    pub installed: bool,
    pub active: bool,
    pub stopping: bool,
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
        stopping: false,
        main_pid: None,
        since: None,
        watchdog: None,
        program: None,
    };
}

pub fn definition_is_current(
    path: &Path,
    wanted: &[u8],
    status: impl FnOnce() -> Result<ServiceStatus, Error>,
) -> Result<bool, Error> {
    if files::read(path)?.is_none_or(|installed| installed != wanted) {
        return Ok(false);
    }
    let Some(started) = status()?.since else {
        return Ok(true);
    };
    let written = fs::metadata(path)
        .and_then(|metadata| metadata.modified())
        .map_err(|error| files::unavailable(FileAction::Read, path, &error))?;
    Ok(whole_seconds(started) >= whole_seconds(written))
}

fn whole_seconds(time: SystemTime) -> u64 {
    time.duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs())
}

pub fn check_name(name: &str) -> Result<(), Error> {
    let allowed =
        |character: char| character.is_ascii_alphanumeric() || matches!(character, '-' | '_' | '.');
    if name.is_empty() || name.starts_with('.') || !name.chars().all(allowed) {
        return Err(Error::from(PlatformReason::InvalidServiceName(
            name.to_owned(),
        )));
    }
    Ok(())
}
