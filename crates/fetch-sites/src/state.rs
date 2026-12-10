use std::fs;
use std::path::PathBuf;

use team_fetch::failure::Failure;
use team_platform::{LockGuard, Platform};

use crate::stage::not_started;

pub struct Held {
    pub state: PathBuf,
    _lock: LockGuard,
}

pub fn hold(platform: &dyn Platform, lock: &str) -> Result<Held, Failure> {
    let state = platform.state_dir().join("fetch");
    fs::create_dir_all(&state).map_err(not_started)?;
    let lock = platform
        .lock_exclusive(&state.join(lock), None)
        .map_err(not_started)?;
    Ok(Held { state, _lock: lock })
}
