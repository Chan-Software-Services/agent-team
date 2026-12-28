use std::pin::pin;
use std::time::Duration;

use tokio::time::{Instant, sleep_until, timeout, timeout_at};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Pace {
    pub every: Duration,
    pub misses: u32,
    pub longest: Duration,
    pub job_ends: Duration,
}

pub const PACE: Pace = Pace {
    every: Duration::from_secs(30),
    misses: 3,
    longest: Duration::from_secs(60 * 60),
    job_ends: Duration::from_secs(35),
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum GaveUp {
    Silent { misses: u32, silent: Duration },
    TooLong(Duration),
}

pub(crate) async fn watched<T>(
    pace: Pace,
    answer: impl Future<Output = T>,
    check: impl AsyncFn() -> bool,
) -> Result<T, GaveUp> {
    let began = Instant::now();
    timeout_at(began + pace.longest, async {
        let mut answer = pin!(answer);
        let mut heard = began;
        let mut misses = 0;
        let mut next = began + pace.every;
        loop {
            tokio::select! {
                biased;
                done = answer.as_mut() => return Ok(done),
                () = sleep_until(next) => {}
            }
            next = Instant::now() + pace.every;
            let answered = tokio::select! {
                biased;
                done = answer.as_mut() => return Ok(done),
                answered = timeout(pace.every, check()) => answered.unwrap_or(false),
            };
            if answered {
                misses = 0;
                heard = Instant::now();
            } else {
                misses += 1;
            }
            if misses >= pace.misses {
                return Err(GaveUp::Silent {
                    misses,
                    silent: heard.elapsed(),
                });
            }
        }
    })
    .await
    .unwrap_or(Err(GaveUp::TooLong(pace.longest)))
}

#[cfg(test)]
mod tests {
    use std::cell::Cell;
    use std::future::{pending, ready};
    use std::time::Duration;

    use tokio::time::{Instant, sleep};

    use super::{GaveUp, PACE, watched};

    #[tokio::test(start_paused = true)]
    async fn an_answer_is_waited_for_while_every_check_is_answered() {
        let answer = async {
            sleep(Duration::from_secs(1351)).await;
            7
        };

        assert_eq!(watched(PACE, answer, || ready(true)).await, Ok(7));
    }

    #[tokio::test(start_paused = true)]
    async fn checks_that_are_never_answered_end_the_wait_after_120_seconds() {
        let began = Instant::now();

        let answer = watched(PACE, pending::<()>(), pending::<bool>).await;

        assert_eq!(
            answer,
            Err(GaveUp::Silent {
                misses: 3,
                silent: Duration::from_secs(120)
            })
        );
        assert_eq!(began.elapsed(), Duration::from_secs(120));
    }

    #[tokio::test(start_paused = true)]
    async fn checks_refused_at_once_end_the_wait_after_90_seconds() {
        let began = Instant::now();

        let answer = watched(PACE, pending::<()>(), || ready(false)).await;

        assert_eq!(
            answer,
            Err(GaveUp::Silent {
                misses: 3,
                silent: Duration::from_secs(90)
            })
        );
        assert_eq!(began.elapsed(), Duration::from_secs(90));
    }

    #[tokio::test(start_paused = true)]
    async fn an_answered_check_starts_the_count_of_misses_again() {
        let asked = Cell::new(0);
        let every_third = || {
            asked.set(asked.get() + 1);
            ready(asked.get() % 3 == 0)
        };
        let answer = async {
            sleep(Duration::from_secs(600)).await;
            7
        };

        assert_eq!(watched(PACE, answer, every_third).await, Ok(7));
        assert!(asked.get() > 6, "asked {} times", asked.get());
    }

    #[tokio::test(start_paused = true)]
    async fn the_long_limit_ends_a_wait_whose_checks_are_answered() {
        let began = Instant::now();

        let answer = watched(PACE, pending::<()>(), || ready(true)).await;

        assert_eq!(answer, Err(GaveUp::TooLong(Duration::from_secs(3600))));
        assert_eq!(began.elapsed(), Duration::from_secs(3600));
    }
}
