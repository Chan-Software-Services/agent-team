#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "the contract suite is test code, whose failed check panics"
)]

use std::time::Duration;

use jiff::Timestamp;

use crate::{Clock, Deadline, FakeClock, Schedule};

const SHORT_WAIT: Duration = Duration::from_millis(50);
const HALF_A_DAY_AND_AN_HOUR: Duration = Duration::from_secs(13 * 60 * 60);

pub trait MovableClock: Clock {
    fn set(&self, now: Timestamp);
}

impl MovableClock for FakeClock {
    fn set(&self, now: Timestamp) {
        FakeClock::set(self, now);
    }
}

fn instant(text: &str) -> Timestamp {
    text.parse().expect("a UTC instant")
}

fn later(at: Timestamp, by: Duration) -> Timestamp {
    at.checked_add(by).expect("a later instant")
}

fn steps<C: Clock>(clock: &C, schedule: &Schedule, start: &str, count: usize) -> Vec<String> {
    let mut seen = Vec::with_capacity(count);
    for _ in 0..count {
        let next = schedule.next_after(clock.now()).expect("a next instant");
        clock.sleep_until(next);
        assert_eq!(clock.now(), next, "the clock slept until the instant");
        seen.push(next.to_string());
    }
    assert!(
        seen.first().is_none_or(|first| first.as_str() > start),
        "every instant is after the start"
    );
    seen
}

fn walk<C: MovableClock>(
    clock: &C,
    zone: &str,
    times: &[&str],
    start: &str,
    count: usize,
) -> Vec<String> {
    let schedule = Schedule::parse(zone, times).expect("the schedule");
    clock.set(instant(start));
    steps(clock, &schedule, start, count)
}

pub fn a_schedule_steps_across_the_2026_changes<C: MovableClock>(clock: &C) {
    assert_eq!(
        walk(
            clock,
            "Europe/London",
            &["01:30", "09:00"],
            "2026-03-28T12:00:00Z",
            4
        ),
        [
            "2026-03-29T01:00:00Z",
            "2026-03-29T08:00:00Z",
            "2026-03-30T00:30:00Z",
            "2026-03-30T08:00:00Z",
        ],
        "London's skipped 01:30 falls when the gap ends, 02:00 BST"
    );
    assert_eq!(
        walk(
            clock,
            "Europe/London",
            &["01:30", "09:00"],
            "2026-10-24T12:00:00Z",
            4
        ),
        [
            "2026-10-25T00:30:00Z",
            "2026-10-25T09:00:00Z",
            "2026-10-26T01:30:00Z",
            "2026-10-26T09:00:00Z",
        ],
        "London's repeated 01:30 falls once, at its first, in BST"
    );
    assert_eq!(
        walk(
            clock,
            "America/New_York",
            &["02:30", "07:00"],
            "2026-03-07T17:00:00Z",
            4
        ),
        [
            "2026-03-08T07:00:00Z",
            "2026-03-08T11:00:00Z",
            "2026-03-09T06:30:00Z",
            "2026-03-09T11:00:00Z",
        ],
        "New York's skipped 02:30 falls when the gap ends, 03:00 EDT"
    );
    assert_eq!(
        walk(
            clock,
            "America/New_York",
            &["01:30", "07:00"],
            "2026-10-31T16:00:00Z",
            4
        ),
        [
            "2026-11-01T05:30:00Z",
            "2026-11-01T12:00:00Z",
            "2026-11-02T06:30:00Z",
            "2026-11-02T12:00:00Z",
        ],
        "New York's repeated 01:30 falls once, at its first, in EDT"
    );
}

pub fn a_deadline_falls_due_once_however_the_clock_moves<C: MovableClock>(clock: &C) {
    let at = instant("2026-10-25T01:00:00Z");
    let mut deadline = Deadline::new(at);
    for (now, due) in [
        ("2026-10-25T00:00:00Z", false),
        ("2026-10-25T00:59:59Z", false),
        ("2026-10-25T01:00:00Z", true),
        ("2026-10-25T01:00:00Z", false),
        ("2026-10-25T02:00:00Z", false),
        ("2026-10-24T00:00:00Z", false),
        ("2026-10-26T00:00:00Z", false),
    ] {
        clock.set(instant(now));
        assert_eq!(deadline.take_due(clock.now()), due, "at {now}");
    }

    let mut jumped = Deadline::new(at);
    clock.set(instant("2026-10-24T00:00:00Z"));
    assert!(!jumped.take_due(clock.now()), "not yet");
    clock.set(instant("2026-11-30T00:00:00Z"));
    assert!(
        jumped.take_due(clock.now()),
        "due once the clock jumps past it"
    );
    clock.set(instant("2026-10-24T00:00:00Z"));
    assert!(
        !jumped.take_due(clock.now()),
        "not again when the clock goes back"
    );
    clock.set(at);
    assert!(!jumped.take_due(clock.now()), "not again at its instant");
}

pub fn a_deadline_falls_due_once<C: Clock>(clock: &C) {
    let at = later(clock.now(), SHORT_WAIT);
    let mut deadline = Deadline::new(at);
    assert!(
        !deadline.take_due(clock.now()),
        "not due before its instant"
    );
    clock.sleep_until(at);
    assert!(clock.now() >= at, "the clock slept until the instant");
    assert!(deadline.take_due(clock.now()), "due at its instant");
    assert!(!deadline.take_due(clock.now()), "not due twice");
    assert!(!deadline.take_due(later(at, SHORT_WAIT)), "not due later");
    assert!(deadline.is_taken());
}

pub fn the_next_instant_is_ahead<C: Clock>(clock: &C) {
    let schedule = Schedule::parse("Europe/London", &["00:00", "12:00"]).expect("the schedule");
    let now = clock.now();
    let next = schedule.next_after(now).expect("a next instant");
    assert!(next > now, "the next instant is after now");
    assert!(
        next <= later(now, HALF_A_DAY_AND_AN_HOUR),
        "within half a day and an hour"
    );
    let local = schedule.zone.to_datetime(next).time();
    assert!(
        schedule.times.contains(&local),
        "at one of the schedule's times: {local}"
    );
}

pub fn monotonic_never_goes_back<C: Clock>(clock: &C) {
    let first = clock.monotonic();
    clock.sleep_until(later(clock.now(), SHORT_WAIT));
    let second = clock.monotonic();
    assert!(second >= first, "the monotonic time went back");
    assert!(
        second.duration_since(first) >= SHORT_WAIT,
        "the monotonic time moved with the sleep"
    );
}
