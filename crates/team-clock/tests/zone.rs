#![cfg(test)]

use std::cell::RefCell;

use jiff::Timestamp;
use team_clock::FakeClock;
use team_clock::zone;
use team_model::zone::{Shown, Source};

fn at(text: &str) -> Timestamp {
    text.parse().expect("an instant")
}

fn files<'a>(
    zone_json: Option<&'a str>,
    digest: Option<&'a str>,
) -> impl Fn(&str) -> Result<Option<String>, String> + 'a {
    move |name| match name {
        "zone.json" => Ok(zone_json.map(str::to_owned)),
        "assistant/digest.json" => Ok(digest.map(str::to_owned)),
        other => Err(format!("asked for {other}")),
    }
}

#[test]
fn the_zone_is_read_through_the_reader_from_zone_json() {
    let read = files(
        Some(r#"{"zone":"Asia/Taipei","machines":{"air":"Europe/London"}}"#),
        None,
    );
    let daniel = zone::daniel(&read).expect("a zone");
    assert_eq!(daniel.shown.name(), "Asia/Taipei");
    assert_eq!(daniel.source, Source::ZoneJson);
    assert_eq!(
        daniel.machines,
        vec![("air".to_owned(), "Europe/London".to_owned())]
    );
}

#[test]
fn with_no_zone_json_the_digest_is_read_and_with_neither_it_is_utc() {
    let read = files(None, Some(r#"{"zone":"Europe/London","times":["08:00"]}"#));
    assert_eq!(zone::daniel(&read).expect("bridge").source, Source::Digest);
    let read = files(None, None);
    let none = zone::daniel(&read).expect("default");
    assert_eq!((none.shown.name(), none.source), ("UTC", Source::Default));
}

#[test]
fn the_digest_is_not_read_once_zone_json_answers() {
    let asked = RefCell::new(Vec::new());
    let read = |name: &str| {
        asked.borrow_mut().push(name.to_owned());
        Ok(Some(r#"{"zone":"Asia/Taipei"}"#.to_owned()))
    };
    zone::daniel(&read).expect("a zone");
    assert_eq!(*asked.borrow(), ["zone.json"]);
}

#[test]
fn a_file_that_cannot_be_read_is_a_problem_naming_the_file() {
    let read = |name: &str| -> Result<Option<String>, String> {
        if name == "zone.json" {
            Err("permission denied".to_owned())
        } else {
            Ok(None)
        }
    };
    let problem = zone::daniel(&read).expect_err("unreadable");
    assert_eq!(
        problem.to_string(),
        "zone.json: file: cannot be read: permission denied"
    );
}

#[test]
fn a_problem_gives_the_utc_fallback_for_a_caller_that_must_go_on() {
    let read = files(Some(r#"{"zone":"+08:00"}"#), None);
    let shown = zone::shown(&read);
    assert!(shown.is_fallback());
    assert_eq!(shown.clock(at("2026-12-17T10:30:00Z")), "10:30 UTC");
    let read = files(Some(r#"{"zone":"Asia/Taipei"}"#), None);
    assert_eq!(
        zone::shown(&read),
        Shown::named("Asia/Taipei").expect("zone")
    );
}

#[test]
fn the_texts_follow_a_daylight_saving_change() {
    let york = Shown::named("America/New_York").expect("zone");
    let before = zone::texts(&FakeClock::new(at("2026-03-08T06:59:00Z")), &york);
    assert_eq!(
        (before.day.as_str(), before.clock.as_str()),
        ("2026-03-08", "01:59")
    );
    let after = zone::texts(&FakeClock::new(at("2026-03-08T07:00:00Z")), &york);
    assert_eq!(
        (after.day.as_str(), after.clock.as_str()),
        ("2026-03-08", "03:00")
    );
    let autumn = zone::texts(&FakeClock::new(at("2026-11-01T06:00:00Z")), &york);
    assert_eq!(
        (autumn.day.as_str(), autumn.clock.as_str()),
        ("2026-11-01", "01:00")
    );
}

#[test]
fn the_day_changes_at_the_zones_midnight_not_utcs() {
    let taipei = Shown::named("Asia/Taipei").expect("zone");
    let late = zone::texts(&FakeClock::new(at("2026-12-17T15:59:00Z")), &taipei);
    assert_eq!(
        (late.day.as_str(), late.clock.as_str()),
        ("2026-12-17", "23:59")
    );
    let past = zone::texts(&FakeClock::new(at("2026-12-17T16:00:00Z")), &taipei);
    assert_eq!(
        (past.day.as_str(), past.clock.as_str()),
        ("2026-12-18", "00:00")
    );
    let lima = Shown::named("America/Lima").expect("zone");
    let west = zone::texts(&FakeClock::new(at("2026-12-18T04:59:00Z")), &lima);
    assert_eq!(
        (west.day.as_str(), west.clock.as_str()),
        ("2026-12-17", "23:59")
    );
}
