#![cfg(test)]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a test fails loudly on a time it cannot read"
)]

use std::sync::LazyLock;
use std::time::{Duration, UNIX_EPOCH};

use proptest::prelude::*;
use team_model::ids::Ts;
use team_model::lease::Time;
use team_model::time::utc;

const LAST_YEAR: i64 = 2100;

fn leap(year: i64) -> bool {
    (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

fn days_in(year: i64, month: i64) -> i64 {
    match month {
        2 if leap(year) => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

static DAYS: LazyLock<Vec<(i64, i64, i64)>> = LazyLock::new(|| {
    let mut days = Vec::new();
    for year in 1970..=LAST_YEAR {
        for month in 1..=12 {
            for day in 1..=days_in(year, month) {
                days.push((year, month, day));
            }
        }
    }
    days
});

fn text(day: (i64, i64, i64), second: i64) -> String {
    let (year, month, of_month) = day;
    format!(
        "{year:04}-{month:02}-{of_month:02}T{:02}:{:02}:{:02}Z",
        second / 3600,
        second % 3600 / 60,
        second % 60
    )
}

fn seconds(text: &str) -> Option<i64> {
    utc(text).map(|time| time.as_second())
}

#[test]
fn utc_takes_a_whole_utc_second_and_gives_its_seconds() {
    assert_eq!(seconds("1970-01-01T00:00:00Z"), Some(0));
    assert_eq!(seconds("2026-10-22T01:00:00Z"), Some(1_792_630_800));
    assert_eq!(seconds("2028-02-29T00:00:00Z"), Some(1_835_395_200));
    assert_eq!(seconds("2100-12-31T23:59:59Z"), Some(4_133_980_799));
}

#[test]
fn utc_refuses_a_time_no_clock_shows() {
    for bad in [
        "2026-13-01T00:00:00Z",
        "2026-00-01T00:00:00Z",
        "2026-10-00T00:00:00Z",
        "2026-02-31T00:00:00Z",
        "2026-02-29T00:00:00Z",
        "2100-02-29T00:00:00Z",
        "2026-04-31T00:00:00Z",
        "2026-10-22T24:00:00Z",
        "2026-10-22T01:60:00Z",
        "2026-10-22T01:00:60Z",
        "2026-13-99T99:99:99Z",
    ] {
        assert_eq!(utc(bad), None, "{bad}");
    }
}

#[test]
fn utc_refuses_any_other_way_of_writing_a_time() {
    for bad in [
        "",
        "yesterday",
        "2026-10-22T01:00:00",
        "2026-10-22 01:00:00Z",
        "2026-10-22t01:00:00z",
        "2026-10-22T01:00:00.5Z",
        "2026-10-22T01:00:00.000Z",
        "2026-10-22T01:00:00+00:00",
        "2026-10-22T01:00Z",
        "26-10-22T01:00:00Z",
        "+002026-10-22T01:00:00Z",
        "-000001-01-01T00:00:00Z",
        " 2026-10-22T01:00:00Z",
        "2026-10-22T01:00:00Z ",
    ] {
        assert_eq!(utc(bad), None, "{bad:?}");
    }
}

#[test]
fn utc_takes_every_day_from_1970_to_2100_at_its_seconds() {
    assert_eq!(DAYS.len(), 47_847);
    for (index, day) in DAYS.iter().enumerate() {
        let index = i64::try_from(index).expect("a day count fits");
        for second in [0, 86_399] {
            let written = text(*day, second);
            assert_eq!(
                seconds(&written),
                Some(index * 86_400 + second),
                "{written}"
            );
        }
    }
}

proptest! {
    #[test]
    fn utc_takes_each_second_of_each_day_from_1970_to_2100(
        index in 0..DAYS.len(),
        second in 0_i64..86_400,
    ) {
        let written = text(DAYS[index], second);
        let at = i64::try_from(index).expect("a day count fits") * 86_400 + second;
        prop_assert_eq!(seconds(&written), Some(at));
        prop_assert_eq!(Time::parse(&written).map(Time::seconds), Some(at));
        prop_assert_eq!(Time::from_seconds(at).iso(), written.clone());
        prop_assert_eq!(Ts::new(&written).map(|ts| ts.to_string()).ok(), Some(written));
    }

    #[test]
    fn utc_never_panics_on_digits_in_the_shape(
        written in "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z",
    ) {
        if let Some(time) = utc(&written) {
            prop_assert_eq!(time.to_string(), written);
        }
    }
}

#[test]
fn ts_at_gives_the_whole_second_and_the_epoch_before_1970() {
    let at = |time| Ts::at(time).to_string();
    assert_eq!(at(UNIX_EPOCH), "1970-01-01T00:00:00Z");
    assert_eq!(
        at(UNIX_EPOCH + Duration::from_millis(1_792_630_800_999)),
        "2026-10-22T01:00:00Z"
    );
    assert_eq!(
        at(UNIX_EPOCH - Duration::from_secs(1)),
        "1970-01-01T00:00:00Z"
    );
    assert_eq!(
        at(UNIX_EPOCH - Duration::from_nanos(1)),
        "1970-01-01T00:00:00Z"
    );
    assert_eq!(
        at(UNIX_EPOCH - Duration::from_secs(86_400 * 365 * 100)),
        "1970-01-01T00:00:00Z"
    );
}

#[test]
fn ts_at_gives_jiffs_last_whole_second_past_its_range() {
    let last = jiff::Timestamp::MAX.as_second();
    let past = UNIX_EPOCH
        + Duration::from_secs(u64::try_from(last).expect("the last second is after 1970") + 86_400);
    let written = Ts::at(past).to_string();
    assert_eq!(written, "9999-12-30T22:00:00Z");
    assert_eq!(
        Ts::new(&written).ok().map(|ts| ts.to_string()),
        Some(written)
    );
}

#[test]
fn time_iso_gives_a_parsed_time_back() {
    for written in [
        "1970-01-01T00:00:00Z",
        "2026-12-04T12:00:00Z",
        "2028-02-29T23:59:59Z",
        "9999-12-30T22:00:00Z",
    ] {
        let time = Time::parse(written).expect("a time");
        assert_eq!(time.iso(), written);
    }
}

#[test]
fn time_iso_gives_the_nearest_whole_second_of_jiffs_range() {
    assert_eq!(Time::from_seconds(i64::MAX).iso(), "9999-12-30T22:00:00Z");
    assert_eq!(
        Time::from_seconds(i64::MIN).iso(),
        jiff::Timestamp::MIN.to_string()
    );
}

#[test]
fn time_parse_refuses_what_utc_refuses() {
    for bad in [
        "2026-02-31T10:00:00Z",
        "2026-10-22T01:00:60Z",
        "2026-10-22T24:00:00Z",
        "-000001-01-01T00:00:00Z",
    ] {
        assert_eq!(Time::parse(bad), None, "{bad}");
    }
}
