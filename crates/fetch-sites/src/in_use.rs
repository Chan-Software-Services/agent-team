use std::fs::{File, TryLockError};
use std::io;
use std::path::Path;

#[derive(Debug)]
pub struct InUse {
    _directory: File,
}

impl InUse {
    pub fn mark(directory: &Path) -> io::Result<Self> {
        let directory = File::open(directory)?;
        directory.lock()?;
        Ok(Self {
            _directory: directory,
        })
    }
}

#[must_use]
pub fn is_in_use(directory: &Path) -> bool {
    File::open(directory)
        .is_ok_and(|directory| matches!(directory.try_lock(), Err(TryLockError::WouldBlock)))
}
