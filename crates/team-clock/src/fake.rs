use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use jiff::Timestamp;

use crate::Clock;

#[derive(Debug)]
pub struct FakeClock {
    origin: Instant,
    state: Mutex<State>,
}

#[derive(Debug, Clone, Copy)]
struct State {
    now: Timestamp,
    elapsed: Duration,
}

impl FakeClock {
    #[must_use]
    pub fn new(now: Timestamp) -> Self {
        Self {
            origin: Instant::now(),
            state: Mutex::new(State {
                now,
                elapsed: Duration::ZERO,
            }),
        }
    }

    pub fn set(&self, now: Timestamp) {
        self.with_state(|state| state.now = now);
    }

    pub fn advance(&self, by: Duration) {
        self.with_state(|state| {
            state.now = state.now.saturating_add(by).unwrap_or(Timestamp::MAX);
            state.elapsed = state.elapsed.saturating_add(by);
        });
    }

    fn with_state<T>(&self, change: impl FnOnce(&mut State) -> T) -> T {
        change(&mut self.state.lock().unwrap_or_else(PoisonError::into_inner))
    }
}

impl Clock for FakeClock {
    fn now(&self) -> Timestamp {
        self.with_state(|state| state.now)
    }

    fn monotonic(&self) -> Instant {
        let elapsed = self.with_state(|state| state.elapsed);
        self.origin.checked_add(elapsed).unwrap_or(self.origin)
    }

    fn sleep_until(&self, at: Timestamp) {
        let now = self.now();
        if let Ok(left) = Duration::try_from(now.duration_until(at)) {
            self.advance(left);
        }
    }
}
