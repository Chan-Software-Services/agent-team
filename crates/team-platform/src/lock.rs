use std::fs::{File, OpenOptions, TryLockError};
use std::path::Path;
use std::thread;
use std::time::{Duration, Instant};

use team_model::error::{Error, FileAction, PlatformReason};

use crate::files::unavailable;

const RETRY_EVERY: Duration = Duration::from_millis(10);

#[derive(Debug)]
pub struct LockGuard {
    file: File,
}

impl LockGuard {
    #[must_use]
    pub fn file(&self) -> &File {
        &self.file
    }
}

impl Drop for LockGuard {
    fn drop(&mut self) {
        let _closing_releases_it_too = self.file.unlock();
    }
}

pub fn exclusive(path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error> {
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)
        .map_err(|error| unavailable(FileAction::Lock, path, &error))?;
    match wait {
        None => {
            file.lock()
                .map_err(|error| unavailable(FileAction::Lock, path, &error))?;
            Ok(LockGuard { file })
        }
        Some(wait) => {
            let deadline = Instant::now() + wait;
            loop {
                match file.try_lock() {
                    Ok(()) => return Ok(LockGuard { file }),
                    Err(TryLockError::WouldBlock) => {
                        let now = Instant::now();
                        if now >= deadline {
                            return Err(Error::from(PlatformReason::LockWaitExpired {
                                path: path.to_path_buf(),
                                wait,
                            }));
                        }
                        thread::sleep(RETRY_EVERY.min(deadline - now));
                    }
                    Err(TryLockError::Error(error)) => {
                        return Err(unavailable(FileAction::Lock, path, &error));
                    }
                }
            }
        }
    }
}
