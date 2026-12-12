use std::fs;
use std::path::{Path, PathBuf};

use team_clock::{Clock, Timestamp};
use team_fetch::failure::Failure;
use team_platform::{LockGuard, Platform};

use crate::stage::local_error;

pub struct Held {
    pub state: PathBuf,
    _lock: LockGuard,
}

pub(crate) fn directory(platform: &dyn Platform) -> PathBuf {
    platform.state_dir().join("fetch")
}

pub fn hold(platform: &dyn Platform, lock: &str) -> Result<Held, Failure> {
    let state = directory(platform);
    fs::create_dir_all(&state).map_err(local_error)?;
    let lock = platform
        .lock_exclusive(&state.join(lock), None)
        .map_err(local_error)?;
    Ok(Held { state, _lock: lock })
}

pub(crate) fn last(platform: &dyn Platform, place: &Path) -> Result<Option<Timestamp>, Failure> {
    let kept = platform.read(place).map_err(local_error)?;
    Ok(kept.and_then(|bytes| str::from_utf8(&bytes).ok()?.trim().parse().ok()))
}

pub(crate) fn keep(
    platform: &dyn Platform,
    clock: &dyn Clock,
    place: &Path,
) -> Result<(), Failure> {
    let now = format!("{}\n", clock.now());
    platform
        .replace_atomically(place, now.as_bytes())
        .map_err(local_error)
}
