use std::time::{Duration, Instant};

use team_api::client::{Client, ClientError};
use team_model::error::TeamdReason;
use team_platform::Platform;

pub const RESEND_WAITS: [u64; 5] = [1, 2, 4, 8, 15];

pub const LAST_RESEND_WAIT: u64 = 15;

pub const RESEND_FOR: Duration = Duration::from_secs(60);

pub trait Clock {
    fn now(&self) -> Instant;
}

pub trait Sleeper {
    fn sleep(&self, wait: Duration);
}

pub struct SystemClock;

impl Clock for SystemClock {
    fn now(&self) -> Instant {
        Instant::now()
    }
}

pub struct ThreadSleeper;

impl Sleeper for ThreadSleeper {
    fn sleep(&self, wait: Duration) {
        std::thread::sleep(wait);
    }
}

pub enum Sent<T, E> {
    Answered(T),
    Lost(E),
}

pub struct Unanswered<E> {
    pub cause: E,
    pub passed: Duration,
}

#[derive(Clone, Copy)]
pub struct Resend<'a> {
    pub clock: &'a dyn Clock,
    pub sleeper: &'a dyn Sleeper,
    pub resend_for: Duration,
}

impl Resend<'_> {
    pub fn send<T, E>(
        &self,
        mut attempt: impl FnMut(Duration) -> Sent<T, E>,
    ) -> Result<T, Unanswered<E>> {
        let began = self.clock.now();
        match attempt(self.resend_for) {
            Sent::Answered(answer) => Ok(answer),
            Sent::Lost(cause) => self.after_loss(began, cause, attempt),
        }
    }

    pub fn after_loss<T, E>(
        &self,
        began: Instant,
        mut cause: E,
        mut attempt: impl FnMut(Duration) -> Sent<T, E>,
    ) -> Result<T, Unanswered<E>> {
        let mut waits = RESEND_WAITS
            .into_iter()
            .chain(std::iter::repeat(LAST_RESEND_WAIT));
        loop {
            let passed = self.clock.now().saturating_duration_since(began);
            match waits.next() {
                Some(wait) if passed < self.resend_for => {
                    self.sleeper
                        .sleep(Duration::from_secs(wait).min(self.resend_for - passed));
                }
                Some(_) | None => return Err(Unanswered { cause, passed }),
            }
            let left = self
                .resend_for
                .saturating_sub(self.clock.now().saturating_duration_since(began));
            match attempt(left) {
                Sent::Answered(answer) => return Ok(answer),
                Sent::Lost(lost) => cause = lost,
            }
        }
    }
}

#[must_use]
pub fn lost(error: &ClientError) -> bool {
    matches!(error.reason_id(), "teamd_unreachable" | "teamd_not_running")
}

pub fn once<T>(
    platform: &dyn Platform,
    resend: Resend<'_>,
    what: &str,
    send: impl Fn(&Client) -> Result<T, ClientError>,
) -> Result<T, ClientError> {
    let runtime = platform.runtime_dir();
    let home = platform.team_home()?;
    let client = Client::connect(&runtime, &home)?;
    let cause = match send(&client) {
        Err(error) if lost(&error) => error,
        answered => return answered,
    };
    drop(client);
    let began = resend.clock.now();
    resend
        .after_loss(began, cause, |_| {
            match Client::connect(&runtime, &home).and_then(|client| send(&client)) {
                Err(error) if lost(&error) => Sent::Lost(error),
                answered => Sent::Answered(answered),
            }
        })
        .unwrap_or_else(|unanswered| {
            Err(ClientError::local(TeamdReason::SendUnanswered {
                what: what.to_owned(),
                seconds: unanswered.passed.as_secs(),
                cause: unanswered.cause.to_string(),
            }))
        })
}
