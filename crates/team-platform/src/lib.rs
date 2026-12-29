#![forbid(unsafe_code)]

pub mod capabilities;
pub mod config;
pub mod contract;
pub mod fake;
pub mod files;
pub mod lock;
pub mod paths;
pub mod process;
pub mod service;
pub mod socket;

use std::path::{Path, PathBuf};
use std::process::ExitStatus;
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use team_model::error::Error;

pub use capabilities::Capabilities;
pub use files::{FileIdentity, FileKind, FileState};
pub use lock::LockGuard;
pub use paths::Environment;
pub use process::{AFTER_TERMINATE, Child, Finished, ProcessSpec, Signal, Stdio};
pub use service::{Notice, STOP_LIMIT, ServiceSpec, ServiceStatus};
pub use socket::{Listener, Peer, UnixListener, UnixStream};

pub trait Platform {
    fn team_home(&self) -> Result<PathBuf, Error>;
    fn machine(&self) -> Result<String, Error>;
    fn config_dir(&self) -> PathBuf;
    fn state_dir(&self) -> PathBuf;
    fn data_dir(&self) -> PathBuf;
    fn runtime_dir(&self) -> PathBuf;
    fn temp_dir(&self) -> PathBuf;
    fn find_program(&self, name: &str) -> Option<PathBuf>;
    fn lock_exclusive(&self, path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error>;
    fn append_line(&self, path: &Path, bytes: &[u8]) -> Result<(), Error>;
    fn append_lines(&self, path: &Path, lines: &[&[u8]]) -> Result<(), Error>;
    fn read(&self, path: &Path) -> Result<Option<Vec<u8>>, Error>;
    fn read_tail(&self, path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error>;
    fn read_from(
        &self,
        path: &Path,
        from: u64,
        take: &mut dyn FnMut(&[u8]),
    ) -> Result<Option<FileState>, Error>;
    fn replace_atomically(&self, path: &Path, bytes: &[u8]) -> Result<(), Error>;
    fn file_state(&self, path: &Path) -> Result<Option<FileState>, Error>;
    fn real_path(&self, path: &Path) -> Result<Option<PathBuf>, Error>;
    fn files_in(&self, directory: &Path) -> Result<Vec<PathBuf>, Error>;
    fn directories_in(&self, directory: &Path) -> Result<Vec<PathBuf>, Error>;
    fn remove(&self, path: &Path) -> Result<(), Error>;
    fn create_dir_all(&self, path: &Path) -> Result<(), Error>;
    fn make_private(&self, path: &Path) -> Result<(), Error>;
    fn replace_private(&self, path: &Path, bytes: &[u8]) -> Result<(), Error>;
    fn capabilities(&self) -> Capabilities;
    fn service_install(&self, spec: &ServiceSpec) -> Result<(), Error>;
    fn service_uninstall(&self, name: &str) -> Result<(), Error>;
    fn service_start(&self, name: &str) -> Result<(), Error>;
    fn service_stop(&self, name: &str) -> Result<(), Error>;
    fn service_restart(&self, name: &str) -> Result<(), Error>;
    fn service_status(&self, name: &str) -> Result<ServiceStatus, Error>;
    fn service_matches(&self, spec: &ServiceSpec) -> Result<bool, Error>;
    fn service_environment(&self, name: &str) -> Result<Option<Vec<(String, String)>>, Error>;
    fn service_notify(&self, notice: Notice) -> Result<(), Error>;
    fn socket_path_max(&self) -> usize;
    fn listen(&self, path: &Path) -> Result<Listener, Error>;
    fn peer(&self, stream: &UnixStream) -> Result<Peer, Error>;
    fn ancestry(&self, pid: u32) -> Result<Vec<u32>, Error>;
    fn process_started(&self, pid: u32) -> Result<Option<String>, Error>;
    fn bound_sockets(&self, pid: u32, limit: Duration) -> Result<Vec<PathBuf>, Error>;
    fn spawn(&self, spec: &ProcessSpec) -> Result<Child, Error>;
    fn signal(&self, child: &Child, signal: Signal) -> Result<(), Error>;
    fn wait(&self, child: &mut Child, timeout: Duration) -> Result<Option<ExitStatus>, Error>;
    fn reap(&self, child: Child) -> Result<ExitStatus, Error>;
    fn finish(&self, child: Child, limit: Option<Duration>) -> Result<Finished, Error> {
        self.finish_or_stop(child, limit, &AtomicBool::new(false))
    }
    fn finish_or_stop(
        &self,
        child: Child,
        limit: Option<Duration>,
        stop: &AtomicBool,
    ) -> Result<Finished, Error> {
        process::finish_or_stop(self, child, limit, stop)
    }
}
