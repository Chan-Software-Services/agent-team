use std::time::Duration;

use jiff::Timestamp;
use team_clock::{Clock, FakeClock, Schedule};
use team_model::error::{Class, ClockReason, Reason};

#[test]
fn a_schedule_refuses_an_unknown_zone() {
    let refused = Schedule::parse("Mars/Olympus", &["09:00"]).expect_err("no such zone");
    assert_eq!(refused.class, Class::Refused);
    assert_eq!(
        refused.reason,
        Reason::from(ClockReason::UnknownTimeZone("Mars/Olympus".to_owned()))
    );
}

#[test]
fn a_schedule_refuses_a_time_not_hh_mm() {
    for text in [
        "9:30", "09:3", "24:00", "12:60", "0930", "09:30:00", "+9:30", "ab:cd", "",
    ] {
        let refused = Schedule::parse("Europe/London", &["08:00", text]).expect_err(text);
        assert_eq!(
            refused.reason,
            Reason::from(ClockReason::InvalidScheduleTime(text.to_owned()))
        );
    }
}

#[test]
fn a_schedule_refuses_no_times() {
    let refused = Schedule::parse("Europe/London", &[]).expect_err("no times");
    assert_eq!(refused.reason, Reason::from(ClockReason::EmptySchedule));
}

#[test]
fn a_schedule_sorts_and_merges_its_times() {
    let schedule = Schedule::parse("UTC", &["18:00", "06:00", "18:00"]).expect("the schedule");
    let shown: Vec<String> = schedule.times.iter().map(ToString::to_string).collect();
    assert_eq!(shown, ["06:00:00", "18:00:00"]);
    let at: Timestamp = "2026-06-01T06:00:00Z".parse().expect("an instant");
    assert_eq!(
        schedule.next_after(at).map(|next| next.to_string()),
        Some("2026-06-01T18:00:00Z".to_owned()),
        "the next instant is strictly after the given one"
    );
}

#[test]
fn two_times_in_one_gap_fall_once_at_its_end() {
    let schedule = Schedule::parse("Europe/London", &["01:15", "01:45"]).expect("the schedule");
    let start: Timestamp = "2026-03-28T12:00:00Z".parse().expect("an instant");
    let first = schedule.next_after(start).expect("a first instant");
    let second = schedule.next_after(first).expect("a second instant");
    assert_eq!(first.to_string(), "2026-03-29T01:00:00Z");
    assert_eq!(second.to_string(), "2026-03-30T00:15:00Z");
}

#[test]
fn the_fakes_wall_clock_jumps_without_its_monotonic_time() {
    let clock = FakeClock::new("2026-12-01T00:00:00Z".parse().expect("an instant"));
    let before = clock.monotonic();
    clock.set("2026-01-01T00:00:00Z".parse().expect("an instant"));
    assert_eq!(clock.monotonic(), before);
    clock.advance(Duration::from_secs(5));
    assert_eq!(clock.now().to_string(), "2026-01-01T00:00:05Z");
    assert_eq!(
        clock.monotonic().duration_since(before),
        Duration::from_secs(5)
    );
    clock.sleep_until("2025-01-01T00:00:00Z".parse().expect("an instant"));
    assert_eq!(
        clock.now().to_string(),
        "2026-01-01T00:00:05Z",
        "sleeping into the past moves nothing"
    );
}
