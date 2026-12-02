use jiff::Timestamp;
use team_clock::contract;
use team_clock::{FakeClock, SystemClock};

fn fake() -> Result<FakeClock, jiff::Error> {
    Ok(FakeClock::new("2026-12-01T00:00:00Z".parse::<Timestamp>()?))
}

#[test]
fn the_fake_steps_a_schedule_across_the_2026_changes() {
    contract::a_schedule_steps_across_the_2026_changes(&fake().expect("the fake clock"));
}

#[test]
fn the_fakes_deadline_falls_due_once_however_it_moves() {
    contract::a_deadline_falls_due_once_however_the_clock_moves(&fake().expect("the fake clock"));
}

#[test]
fn the_fakes_deadline_falls_due_once() {
    contract::a_deadline_falls_due_once(&fake().expect("the fake clock"));
}

#[test]
fn the_systems_deadline_falls_due_once() {
    contract::a_deadline_falls_due_once(&SystemClock);
}

#[test]
fn the_fakes_next_instant_is_ahead() {
    contract::the_next_instant_is_ahead(&fake().expect("the fake clock"));
}

#[test]
fn the_systems_next_instant_is_ahead() {
    contract::the_next_instant_is_ahead(&SystemClock);
}

#[test]
fn the_fakes_monotonic_time_never_goes_back() {
    contract::monotonic_never_goes_back(&fake().expect("the fake clock"));
}

#[test]
fn the_systems_monotonic_time_never_goes_back() {
    contract::monotonic_never_goes_back(&SystemClock);
}
