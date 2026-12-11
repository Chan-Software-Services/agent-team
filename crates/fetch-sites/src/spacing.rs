use std::path::Path;
use std::time::Duration;

use team_clock::{Clock, Timestamp};
use team_fetch::failure::Failure;
use team_platform::Platform;

use crate::stage::{Ran, Runner, Stage, local_error};
use crate::state;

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
        let held = state::hold(self.platform, LOCK)?;
        let last = held.state.join(LAST);
        if let Some(at) = self.last(&last)? {
            let from = at.min(self.clock.now());
            self.clock
                .sleep_until(from.saturating_add(APART).map_err(local_error)?);
        }
        self.keep(&last)?;
        let answer = ask();
        self.keep(&last)?;
        answer
    }

    fn last(&self, place: &Path) -> Result<Option<Timestamp>, Failure> {
        let kept = self.platform.read(place).map_err(local_error)?;
        Ok(kept.and_then(|bytes| str::from_utf8(&bytes).ok()?.trim().parse().ok()))
    }

    fn keep(&self, place: &Path) -> Result<(), Failure> {
        let now = format!("{}\n", self.clock.now());
        self.platform
            .replace_atomically(place, now.as_bytes())
            .map_err(local_error)
    }
}

pub(crate) struct Spaced<'a> {
    pub(crate) spacing: &'a Spacing<'a>,
    pub(crate) runner: &'a dyn Runner,
}

impl Runner for Spaced<'_> {
    fn ready(&self) -> Result<(), Failure> {
        self.runner.ready()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        self.spacing.asked(|| self.runner.run(stage, work))
    }
}
