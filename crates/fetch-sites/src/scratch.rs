use std::fs;
use std::io;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::time::{Duration, SystemTime};

use rustix::process::getuid;
use tempfile::{Builder, TempDir};

use crate::in_use::{InUse, is_in_use};

const PREFIX: &str = "team-fetch-";
const RANDOM: usize = 6;
const LEFT_FOR: Duration = Duration::from_secs(2 * 60 * 60);

pub(crate) struct Scratch {
    directory: TempDir,
    _in_use: InUse,
}

impl Scratch {
    pub(crate) fn within(temporary: &Path) -> io::Result<Self> {
        let directory = Builder::new()
            .prefix(PREFIX)
            .rand_bytes(RANDOM)
            .tempdir_in(temporary)?;
        let in_use = InUse::mark(directory.path())?;
        Ok(Self {
            directory,
            _in_use: in_use,
        })
    }

    pub(crate) fn path(&self) -> &Path {
        self.directory.path()
    }
}

pub(crate) fn sweep(temporary: &Path) {
    let Some(before) = SystemTime::now().checked_sub(LEFT_FOR) else {
        return;
    };
    for entry in fs::read_dir(temporary).into_iter().flatten().flatten() {
        let is_ours = is_made_here(entry.file_name().as_encoded_bytes())
            && entry.metadata().is_ok_and(|found| {
                found.is_dir()
                    && found.uid() == getuid().as_raw()
                    && found.modified().is_ok_and(|at| at < before)
            });
        if is_ours && !is_in_use(&entry.path()) {
            let _ = fs::remove_dir_all(entry.path());
        }
    }
}

fn is_made_here(name: &[u8]) -> bool {
    name.strip_prefix(PREFIX.as_bytes())
        .is_some_and(|rest| rest.len() == RANDOM && rest.iter().all(u8::is_ascii_alphanumeric))
}
