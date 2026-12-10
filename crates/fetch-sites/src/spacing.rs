use std::fs;
use std::path::Path;
use std::time::Duration;

use team_clock::{Clock, Timestamp};
use team_fetch::failure::Failure;
use team_platform::Platform;

use crate::stage::not_started;

const LOCK: &str = "instagram.lock";
const LAST: &str = "instagram.last";
const APART: Duration = Duration::from_secs(5);

pub struct Spacing<'a> {
    platform: &'a dyn Platform,
    clock: &'a dyn Clock,
}

impl<'a> Spacing<'a> {
    #[must_use]
    pub fn new(platform: &'a dyn Platform, clock: &'a dyn Clock) -> Self {
        Self { platform, clock }
    }

    pub fn asked<T>(&self, ask: impl FnOnce() -> Result<T, Failure>) -> Result<T, Failure> {
        let state = self.platform.state_dir().join("fetch");
        fs::create_dir_all(&state).map_err(not_started)?;
        let _held = self
            .platform
            .lock_exclusive(&state.join(LOCK), None)
            .map_err(not_started)?;
        let last = state.join(LAST);
        if let Some(at) = self.last(&last)? {
            let from = at.min(self.clock.now());
            self.clock
                .sleep_until(from.saturating_add(APART).map_err(not_started)?);
        }
        self.keep(&last)?;
        let answer = ask();
        self.keep(&last)?;
        answer
    }

    fn last(&self, place: &Path) -> Result<Option<Timestamp>, Failure> {
        let kept = self.platform.read(place).map_err(not_started)?;
        Ok(kept.and_then(|bytes| str::from_utf8(&bytes).ok()?.trim().parse().ok()))
    }

    fn keep(&self, place: &Path) -> Result<(), Failure> {
        let now = format!("{}\n", self.clock.now());
        self.platform
            .replace_atomically(place, now.as_bytes())
            .map_err(not_started)
    }
}
