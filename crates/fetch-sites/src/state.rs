use std::fs;
use std::path::PathBuf;

use team_fetch::failure::Failure;
use team_platform::{LockGuard, Platform};

use crate::stage::local_error;

pub struct Held {
    pub state: PathBuf,
    _lock: LockGuard,
}

pub fn hold(platform: &dyn Platform, lock: &str) -> Result<Held, Failure> {
    let state = platform.state_dir().join("fetch");
    fs::create_dir_all(&state).map_err(local_error)?;
    let lock = platform
        .lock_exclusive(&state.join(lock), None)
        .map_err(local_error)?;
    Ok(Held { state, _lock: lock })
}
