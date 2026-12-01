#![forbid(unsafe_code)]
#![cfg(target_os = "linux")]

use std::env;
use std::fs::File;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::Duration;

use team_model::error::{Error, FileAction, Reason};
use team_platform::files::{self, unavailable};
use team_platform::{Capabilities, Environment, LockGuard, Platform, lock};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LinuxPlatform {
    environment: Environment,
}

impl LinuxPlatform {
    #[must_use]
    pub fn new(environment: Environment) -> Self {
        Self { environment }
    }

    pub fn from_process() -> Result<Self, Error> {
        let home = env::var_os("HOME")
            .filter(|home| !home.is_empty())
            .map(PathBuf::from)
            .ok_or_else(|| Error::refused(Reason::HomeUnset))?;
        Ok(Self::new(Environment {
            home,
            team_home: env::var_os("TEAM_HOME"),
            runtime: env::var_os("XDG_RUNTIME_DIR")
                .filter(|runtime| !runtime.is_empty())
                .map(PathBuf::from),
            temp: env::var_os("TMPDIR")
                .filter(|temp| !temp.is_empty())
                .map(PathBuf::from),
        }))
    }

    #[must_use]
    pub fn environment(&self) -> &Environment {
        &self.environment
    }
}

fn sync_directory_of(path: &Path) -> Result<(), Error> {
    let directory = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        Some(_) | None => Path::new("."),
    };
    File::open(directory)
        .and_then(|directory| directory.sync_all())
        .map_err(|error| unavailable(FileAction::Replace, path, &error))
}

impl Platform for LinuxPlatform {
    fn team_home(&self) -> Result<PathBuf, Error> {
        self.environment.team_home()
    }

    fn machine(&self) -> Result<String, Error> {
        self.environment.machine()
    }

    fn config_dir(&self) -> PathBuf {
        self.environment.config_dir()
    }

    fn state_dir(&self) -> PathBuf {
        self.environment.state_dir()
    }

    fn runtime_dir(&self) -> PathBuf {
        self.environment.runtime_dir()
    }

    fn temp_dir(&self) -> PathBuf {
        self.environment.temp_dir()
    }

    fn lock_exclusive(&self, path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error> {
        lock::exclusive(path, wait)
    }

    fn append_line(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        let line = files::line(path, bytes)?;
        let mut file = files::open_append(path)?;
        file.write_all(&line)
            .and_then(|()| file.sync_data())
            .map_err(|error| unavailable(FileAction::Append, path, &error))
    }

    fn read(&self, path: &Path) -> Result<Option<Vec<u8>>, Error> {
        files::read(path)
    }

    fn read_tail(&self, path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error> {
        files::read_tail(path, max)
    }

    fn replace_atomically(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        let temporary = files::write_temporary_beside(path, bytes)?;
        files::rename_over(&temporary, path)?;
        sync_directory_of(path)
    }

    fn capabilities(&self) -> Capabilities {
        Capabilities::ALL
    }
}
