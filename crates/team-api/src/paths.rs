use std::env;
use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};

use team_model::error::{Error, FileAction, PlatformReason};

#[must_use]
pub fn code_dir() -> PathBuf {
    let built = Path::new(match option_env!("TEAM_BUILD_CODE_DIR") {
        Some(checkout) => checkout,
        None => concat!(env!("CARGO_MANIFEST_DIR"), "/../.."),
    });
    built.canonicalize().unwrap_or_else(|_| built.to_path_buf())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Paths {
    pub home: PathBuf,
    pub team_home: Option<OsString>,
    pub runtime: Option<PathBuf>,
}

impl Paths {
    pub fn from_process() -> Result<Paths, Error> {
        let home = env::var_os("HOME")
            .filter(|home| !home.is_empty())
            .map(PathBuf::from)
            .ok_or_else(|| Error::from(PlatformReason::HomeUnset))?;
        Ok(Paths {
            home,
            team_home: env::var_os("TEAM_HOME"),
            runtime: runtime_from_process(),
        })
    }

    #[must_use]
    pub fn config_dir(&self) -> PathBuf {
        self.home.join(".config").join("agent-team")
    }

    #[must_use]
    pub fn state_dir(&self) -> PathBuf {
        self.home.join(".local").join("state").join("agent-team")
    }

    #[must_use]
    pub fn runtime_dir(&self) -> PathBuf {
        match &self.runtime {
            Some(runtime) if runtime.is_absolute() => runtime.join("agent-team"),
            Some(_) | None => self.state_dir().join("run"),
        }
    }

    pub fn team_home(&self) -> Result<PathBuf, Error> {
        if let Some(named) = self.team_home.as_ref().filter(|named| !named.is_empty()) {
            return Ok(PathBuf::from(named));
        }
        let setting = self.config_dir().join("home");
        if !setting.is_file() {
            return Err(Error::from(PlatformReason::TeamHomeUnnamed));
        }
        let named = first_line(&setting)?;
        if named.is_empty() {
            return Err(Error::from(PlatformReason::TeamHomeSettingEmpty));
        }
        let team_home = if named.starts_with('/') {
            PathBuf::from(named)
        } else {
            self.home.join(named)
        };
        if team_home.is_dir() {
            Ok(team_home)
        } else {
            Err(Error::from(PlatformReason::TeamHomeNotADirectory(
                team_home,
            )))
        }
    }
}

#[cfg(target_os = "linux")]
fn runtime_from_process() -> Option<PathBuf> {
    env::var_os("XDG_RUNTIME_DIR")
        .filter(|runtime| !runtime.is_empty())
        .map(PathBuf::from)
}

#[cfg(not(target_os = "linux"))]
fn runtime_from_process() -> Option<PathBuf> {
    None
}

fn first_line(path: &Path) -> Result<String, Error> {
    let bytes = fs::read(path).map_err(|error| {
        Error::from(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: path.to_path_buf(),
            cause: error.to_string(),
        })
    })?;
    let line = bytes
        .split(|byte| *byte == b'\n')
        .next()
        .unwrap_or_default();
    Ok(String::from_utf8_lossy(line).into_owned())
}
