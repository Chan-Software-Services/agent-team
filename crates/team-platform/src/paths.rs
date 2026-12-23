use std::env;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use team_model::error::{Error, FileAction, IdReason, PlatformReason};

use crate::files::unavailable;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Environment {
    pub home: PathBuf,
    pub team_home: Option<OsString>,
    pub runtime: Option<PathBuf>,
    pub temp: Option<PathBuf>,
    pub search_path: Option<OsString>,
}

impl Environment {
    #[must_use]
    pub fn inside(root: &Path) -> Self {
        Self {
            home: root.join("home"),
            team_home: None,
            runtime: Some(root.join("run")),
            temp: Some(root.join("tmp")),
            search_path: None,
        }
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
    pub fn data_dir(&self) -> PathBuf {
        self.home.join(".local").join("share").join("agent-team")
    }

    #[must_use]
    pub fn runtime_dir(&self) -> PathBuf {
        match &self.runtime {
            Some(runtime) if runtime.is_absolute() => runtime.join("agent-team"),
            Some(_) | None => self.state_dir().join("run"),
        }
    }

    #[must_use]
    pub fn temp_dir(&self) -> PathBuf {
        match &self.temp {
            Some(temp) if temp.is_absolute() => temp.clone(),
            Some(_) | None => PathBuf::from("/tmp"),
        }
    }

    pub fn team_home(&self) -> Result<PathBuf, Error> {
        if let Some(named) = self.team_home.as_ref().filter(|named| !named.is_empty()) {
            let named = PathBuf::from(named);
            return if named.is_dir() {
                Ok(named)
            } else {
                Err(PlatformReason::TeamHomeVariableNotADirectory(named).into())
            };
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

    pub fn machine(&self) -> Result<String, Error> {
        let setting = self.config_dir().join("machine");
        if !setting.is_file() {
            return Err(Error::from(PlatformReason::MachineUnnamed));
        }
        let name = first_line(&setting)?;
        if is_kebab_case(&name) {
            Ok(name)
        } else {
            Err(Error::from(IdReason::InvalidMachineName(name)))
        }
    }

    #[must_use]
    pub fn find_program(&self, name: &str) -> Option<PathBuf> {
        find_program(self.search_path.as_deref(), name)
    }
}

#[must_use]
pub fn find_program(search_path: Option<&OsStr>, name: &str) -> Option<PathBuf> {
    if name.is_empty() || name.contains('/') {
        return None;
    }
    env::split_paths(search_path?)
        .filter(|entry| entry.is_absolute())
        .map(|entry| entry.join(name))
        .find(|candidate| is_executable_file(candidate))
}

fn is_executable_file(path: &Path) -> bool {
    fs::metadata(path)
        .is_ok_and(|metadata| metadata.is_file() && metadata.permissions().mode() & 0o111 != 0)
}

fn first_line(path: &Path) -> Result<String, Error> {
    let bytes =
        fs::read(path).map_err(|error: io::Error| unavailable(FileAction::Read, path, &error))?;
    let line = bytes
        .split(|byte| *byte == b'\n')
        .next()
        .unwrap_or_default();
    Ok(String::from_utf8_lossy(line).into_owned())
}

fn is_kebab_case(name: &str) -> bool {
    !name.is_empty()
        && name.split('-').all(|word| {
            !word.is_empty()
                && word
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit())
        })
}
