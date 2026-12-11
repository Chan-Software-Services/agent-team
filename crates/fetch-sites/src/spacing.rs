use std::path::Path;
use std::time::Duration;

use team_clock::Clock;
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
        if let Some(at) = state::last(self.platform, &last)? {
            let from = at.min(self.clock.now());
            self.clock
                .sleep_until(from.saturating_add(APART).map_err(local_error)?);
        }
        state::keep(self.platform, self.clock, &last)?;
        let answer = ask();
        state::keep(self.platform, self.clock, &last)?;
        answer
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
