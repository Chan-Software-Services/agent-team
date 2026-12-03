use std::path::PathBuf;
use std::time::SystemTime;

use team_model::error::{Error, Reason};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServiceSpec {
    pub name: String,
    pub description: String,
    pub program: PathBuf,
    pub args: Vec<String>,
    pub environment: Vec<(String, String)>,
    pub working_directory: Option<PathBuf>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ServiceStatus {
    pub installed: bool,
    pub active: bool,
    pub main_pid: Option<u32>,
    pub since: Option<SystemTime>,
}

impl ServiceStatus {
    pub const NOT_INSTALLED: ServiceStatus = ServiceStatus {
        installed: false,
        active: false,
        main_pid: None,
        since: None,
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
