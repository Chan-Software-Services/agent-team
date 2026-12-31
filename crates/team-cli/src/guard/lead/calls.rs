use std::collections::BTreeSet;
use std::fs::OpenOptions;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use team_guard::lead::Moment;
use team_model::error::{Error, PlatformReason, Reason};
use team_platform::{LockGuard, Platform};

use super::tree::changed_at;

const PRIVATE: u32 = 0o600;

pub(super) struct Calls<'a> {
    pub(super) platform: &'a dyn Platform,
    pub(super) dir: PathBuf,
}

impl Calls<'_> {
    pub(super) fn open(&self, call: &str) -> Result<Moment, String> {
        let path = self.lock(call);
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(PRIVATE)
            .open(&path)
            .and_then(|lock| lock.metadata())
            .map(|made| changed_at(&made))
            .map_err(|error| format!("{} could not be made ({error})", path.display()))
    }

    pub(super) fn keep(&self, call: &str, text: &str) -> Result<(), String> {
        self.write(&self.text(call), text)
    }

    pub(super) fn keep_files(&self, call: &str, files: &BTreeSet<String>) -> Result<(), String> {
        let names: Vec<&str> = files.iter().map(String::as_str).collect();
        self.write(&self.files(call), &names.join("\0"))
    }

    pub(super) fn files_before(&self, call: &str) -> Result<BTreeSet<String>, String> {
        let path = self.files(call);
        let shown = path.display();
        let bytes = self
            .platform
            .read(&path)
            .map_err(|error| format!("{shown} could not be read ({error})"))?
            .ok_or_else(|| format!("{shown} is missing"))?;
        let text = String::from_utf8(bytes).map_err(|_| format!("{shown} is not UTF-8"))?;
        Ok(text
            .split('\0')
            .filter(|name| !name.is_empty())
            .map(str::to_owned)
            .collect())
    }

    pub(super) fn free(&self, call: &str) -> Result<Option<LockGuard>, String> {
        let path = self.lock(call);
        match self.platform.lock_exclusive(&path, Some(Duration::ZERO)) {
            Ok(lock) => Ok(Some(lock)),
            Err(error) if lock_wait_expired(&error) => Ok(None),
            Err(error) => Err(format!("{} could not be taken ({error})", path.display())),
        }
    }

    pub(super) fn remove(&self, call: &str) {
        for path in [self.text(call), self.lock(call), self.files(call)] {
            let _ = self.platform.remove(&path);
        }
    }

    fn write(&self, path: &Path, text: &str) -> Result<(), String> {
        self.platform
            .replace_private(path, text.as_bytes())
            .map_err(|error| format!("{} could not be written ({error})", path.display()))
    }

    fn text(&self, call: &str) -> PathBuf {
        self.dir.join(format!("{call}.json"))
    }

    fn lock(&self, call: &str) -> PathBuf {
        self.dir.join(format!("{call}.lock"))
    }

    fn files(&self, call: &str) -> PathBuf {
        self.dir.join(format!("{call}.files"))
    }
}

pub(super) fn lock_wait_expired(error: &Error) -> bool {
    matches!(
        error.reason,
        Reason::Platform(PlatformReason::LockWaitExpired { .. })
    )
}
