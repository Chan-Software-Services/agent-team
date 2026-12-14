#![cfg(test)]

use std::time::Duration;

use team_fetch::moment::Moment;

#[test]
fn a_moment_is_spelled_as_minutes_and_seconds_until_an_hour() {
    let spelled = [
        (0, "0:00"),
        (12, "0:12"),
        (60, "1:00"),
        (599, "9:59"),
        (3599, "59:59"),
        (3600, "1:00:00"),
        (3725, "1:02:05"),
        (36_000, "10:00:00"),
    ];
    for (second, spelling) in spelled {
        assert_eq!(
            Moment::from_second(second).to_string(),
            spelling,
            "{second}"
        );
    }
}

#[test]
fn a_moment_is_a_whole_second_rounded_down() {
    let rounded = [
        (Duration::ZERO, 0),
        (Duration::from_millis(999), 0),
        (Duration::from_millis(12_000), 12),
        (Duration::from_millis(12_999), 12),
        (Duration::from_secs(3600), 3600),
    ];
    for (duration, second) in rounded {
        let moment = Moment::down_from(duration);
        assert_eq!(moment, Moment::from_second(second), "{duration:?}");
        assert_eq!(moment.second(), second, "{duration:?}");
    }
}

#[test]
fn moments_are_ordered_by_their_time() {
    assert!(Moment::from_second(59) < Moment::from_second(60));
    assert!(Moment::down_from(Duration::from_millis(1500)) == Moment::from_second(1));
}
