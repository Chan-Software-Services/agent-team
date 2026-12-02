use std::time::Instant;

use jiff::Timestamp;

pub trait Clock {
    fn now(&self) -> Timestamp;
    fn monotonic(&self) -> Instant;
    fn sleep_until(&self, at: Timestamp);
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Deadline {
    pub at: Timestamp,
    taken: bool,
}

impl Deadline {
    #[must_use]
    pub fn new(at: Timestamp) -> Self {
        Self { at, taken: false }
    }

    pub fn take_due(&mut self, now: Timestamp) -> bool {
        if self.taken || now < self.at {
            return false;
        }
        self.taken = true;
        true
    }

    #[must_use]
    pub fn is_taken(&self) -> bool {
        self.taken
    }
}
