use std::io::Write;
use std::path::{Component, Path, PathBuf};
use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use team_model::error::{Error, FileAction, Reason};

use crate::files::{self, unavailable};
use crate::{Capabilities, Environment, LockGuard, Platform, lock};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Operation {
    TeamHome,
    Machine,
    ConfigDir,
    StateDir,
    RuntimeDir,
    TempDir,
    LockExclusive {
        path: PathBuf,
        wait: Option<Duration>,
    },
    AppendLine {
        path: PathBuf,
        bytes: Vec<u8>,
    },
    Read {
        path: PathBuf,
    },
    ReadTail {
        path: PathBuf,
        max: u64,
    },
    ReplaceAtomically {
        path: PathBuf,
        bytes: Vec<u8>,
    },
    Capabilities,
}

#[derive(Debug)]
pub struct FakePlatform {
    root: PathBuf,
    environment: Environment,
    operations: Mutex<Vec<Operation>>,
}

impl FakePlatform {
    pub fn new(root: &Path) -> Result<Self, Error> {
        Self::with_environment(root, Environment::inside(root))
    }

    pub fn with_environment(root: &Path, environment: Environment) -> Result<Self, Error> {
        let fake = Self {
            root: root.to_path_buf(),
            environment,
            operations: Mutex::new(Vec::new()),
        };
        fake.inside(&fake.environment.home)?;
        fake.inside(&fake.environment.runtime_dir())?;
        fake.inside(&fake.environment.temp_dir())?;
        if let Some(team_home) = fake
            .environment
            .team_home
            .as_ref()
            .filter(|team_home| !team_home.is_empty())
        {
            fake.inside(Path::new(team_home))?;
        }
        Ok(fake)
    }

    #[must_use]
    pub fn root(&self) -> &Path {
        &self.root
    }

    #[must_use]
    pub fn environment(&self) -> &Environment {
        &self.environment
    }

    #[must_use]
    pub fn operations(&self) -> Vec<Operation> {
        self.operations
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    fn record(&self, operation: Operation) {
        self.operations
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(operation);
    }

    fn inside(&self, path: &Path) -> Result<(), Error> {
        let plain = path.components().all(|component| match component {
            Component::Normal(_) | Component::RootDir | Component::CurDir => true,
            Component::ParentDir | Component::Prefix(_) => false,
        });
        if path.is_absolute() && plain && path.starts_with(&self.root) {
            Ok(())
        } else {
            Err(Error::refused(Reason::OutsideFakeRoot {
                path: path.to_path_buf(),
                root: self.root.clone(),
            }))
        }
    }
}

impl Platform for FakePlatform {
    fn team_home(&self) -> Result<PathBuf, Error> {
        self.record(Operation::TeamHome);
        let team_home = self.environment.team_home()?;
        self.inside(&team_home)?;
        Ok(team_home)
    }

    fn machine(&self) -> Result<String, Error> {
        self.record(Operation::Machine);
        self.environment.machine()
    }

    fn config_dir(&self) -> PathBuf {
        self.record(Operation::ConfigDir);
        self.environment.config_dir()
    }

    fn state_dir(&self) -> PathBuf {
        self.record(Operation::StateDir);
        self.environment.state_dir()
    }

    fn runtime_dir(&self) -> PathBuf {
        self.record(Operation::RuntimeDir);
        self.environment.runtime_dir()
    }

    fn temp_dir(&self) -> PathBuf {
        self.record(Operation::TempDir);
        self.environment.temp_dir()
    }

    fn lock_exclusive(&self, path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error> {
        self.record(Operation::LockExclusive {
            path: path.to_path_buf(),
            wait,
        });
        self.inside(path)?;
        lock::exclusive(path, wait)
    }

    fn append_line(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.record(Operation::AppendLine {
            path: path.to_path_buf(),
            bytes: bytes.to_vec(),
        });
        self.inside(path)?;
        let line = files::line(path, bytes)?;
        files::open_append(path)?
            .write_all(&line)
            .map_err(|error| unavailable(FileAction::Append, path, &error))
    }

    fn read(&self, path: &Path) -> Result<Option<Vec<u8>>, Error> {
        self.record(Operation::Read {
            path: path.to_path_buf(),
        });
        self.inside(path)?;
        files::read(path)
    }

    fn read_tail(&self, path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error> {
        self.record(Operation::ReadTail {
            path: path.to_path_buf(),
            max,
        });
        self.inside(path)?;
        files::read_tail(path, max)
    }

    fn replace_atomically(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.record(Operation::ReplaceAtomically {
            path: path.to_path_buf(),
            bytes: bytes.to_vec(),
        });
        self.inside(path)?;
        let temporary = files::write_temporary_beside(path, bytes)?;
        files::rename_over(&temporary, path)
    }

    fn capabilities(&self) -> Capabilities {
        self.record(Operation::Capabilities);
        Capabilities::ALL
    }
}
