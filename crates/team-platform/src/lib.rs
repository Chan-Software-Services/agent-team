#![forbid(unsafe_code)]

pub mod capabilities;
pub mod contract;
pub mod fake;
pub mod files;
pub mod lock;
pub mod paths;
pub mod process;
pub mod service;
pub mod socket;
pub mod watch;

use std::path::{Path, PathBuf};
use std::time::Duration;

use team_model::error::Error;

pub use capabilities::Capabilities;
pub use lock::LockGuard;
pub use paths::Environment;

pub trait Platform {
    fn team_home(&self) -> Result<PathBuf, Error>;
    fn machine(&self) -> Result<String, Error>;
    fn config_dir(&self) -> PathBuf;
    fn state_dir(&self) -> PathBuf;
    fn runtime_dir(&self) -> PathBuf;
    fn temp_dir(&self) -> PathBuf;
    fn lock_exclusive(&self, path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error>;
    fn append_line(&self, path: &Path, bytes: &[u8]) -> Result<(), Error>;
    fn read(&self, path: &Path) -> Result<Option<Vec<u8>>, Error>;
    fn read_tail(&self, path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error>;
    fn replace_atomically(&self, path: &Path, bytes: &[u8]) -> Result<(), Error>;
    fn capabilities(&self) -> Capabilities;
}
