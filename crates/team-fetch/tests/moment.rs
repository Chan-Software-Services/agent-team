#![cfg(test)]

use std::time::Duration;

use team_fetch::moment::{Malformed, Moment, Moments};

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

#[test]
fn a_moment_is_read_as_the_transcript_writes_it() {
    let read = [
        ("0:00", 0),
        ("0:12", 12),
        ("9:59", 599),
        ("12:34", 754),
        ("59:59", 3599),
        ("1:00:00", 3600),
        ("1:04:30", 3870),
        ("10:00:00", 36_000),
    ];
    for (spelling, second) in read {
        let moment: Moment = spelling.parse().unwrap();
        assert_eq!(moment, Moment::from_second(second), "{spelling}");
        assert_eq!(moment.to_string(), spelling);
    }
}

#[test]
fn a_moment_written_any_other_way_is_not_read() {
    for spelling in [
        "",
        "12",
        "0:1",
        "0:012",
        "1:60",
        "60:00",
        "0:12.5",
        "0:12.",
        " 0:12",
        "0:12 ",
        "+0:12",
        "-0:12",
        "0:-1",
        "1:5:00",
        "1:00:60",
        "1:60:00",
        "a:12",
        "0:1a",
        "1::00",
        ":12",
        "0:12:",
        "١:٢٣",
        "99999999999999999999:00:00",
    ] {
        assert_eq!(spelling.parse::<Moment>(), Err(Malformed), "{spelling:?}");
    }
}

#[test]
fn moments_are_sorted_and_each_taken_once() {
    let moments = Moments::parse("0:47,0:12,1:04:30,0:12").unwrap();
    assert_eq!(
        moments.iter().map(Moment::second).collect::<Vec<_>>(),
        [12, 47, 3870]
    );
}

#[test]
fn one_to_ten_moments_are_read_and_no_other_list() {
    let ten = (0..10)
        .map(|second| format!("0:{second:02}"))
        .collect::<Vec<_>>();
    assert_eq!(Moments::parse(&ten.join(",")).unwrap().iter().count(), 10);
    let mut twice = ten.clone();
    twice.push("0:09".to_owned());
    assert_eq!(Moments::parse(&twice.join(",")).unwrap().iter().count(), 10);

    let mut eleven = ten;
    eleven.push("0:10".to_owned());
    for list in [
        eleven.join(","),
        String::new(),
        "12".to_owned(),
        "1:60".to_owned(),
        "0:12.5".to_owned(),
        "0:12, 0:47".to_owned(),
        "0:12,,0:47".to_owned(),
        "0:12,".to_owned(),
        ",0:12".to_owned(),
    ] {
        assert_eq!(Moments::parse(&list), Err(Malformed), "{list:?}");
    }
    assert_eq!(Malformed.to_string(), "give 1 to 10 times, as 0:12,1:04:30");
}

#[test]
fn a_moment_is_written_in_json_as_it_is_spelled() {
    assert_eq!(
        serde_json::to_value(Moment::from_second(3870)).unwrap(),
        serde_json::json!("1:04:30")
    );
}
