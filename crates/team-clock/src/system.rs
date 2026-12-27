use std::thread;
use std::time::{Duration, Instant};

use jiff::Timestamp;

use crate::Clock;

const LONGEST_NAP: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn now(&self) -> Timestamp {
        Timestamp::now()
    }

    fn monotonic(&self) -> Instant {
        Instant::now()
    }

    fn sleep_until(&self, at: Timestamp) {
        loop {
            let left = Duration::try_from(Timestamp::now().duration_until(at)).unwrap_or_default();
            if left.is_zero() {
                return;
            }
            thread::sleep(left.min(LONGEST_NAP));
        }
    }
}
