#![cfg(test)]

use jiff::Timestamp;
use serde_json::json;
use team_model::zone::{Config, Daniel, Shown, Source};

fn at(text: &str) -> Timestamp {
    text.parse().expect("a timestamp")
}

fn refused(text: &str) -> String {
    Config::parse(text).expect_err("a bad file").to_string()
}

const RULE: &str = "is not an IANA zone name (letters, digits, _, -, + and / only, one the zone database knows, in the database's own spelling, as Asia/Taipei)";

#[test]
fn a_config_has_the_zone_and_the_machines_in_file_order() {
    let config = Config::parse(
        r#"{"zone": "Asia/Taipei", "machines": {"home-pc": "Asia/Taipei", "air": "Europe/London"}}"#,
    )
    .expect("a good file");
    assert_eq!(config.zone, "Asia/Taipei");
    assert_eq!(
        config.machines,
        vec![
            ("home-pc".to_owned(), "Asia/Taipei".to_owned()),
            ("air".to_owned(), "Europe/London".to_owned()),
        ]
    );
}

#[test]
fn machines_is_optional_and_may_be_empty() {
    for text in [r#"{"zone": "UTC"}"#, r#"{"zone": "UTC", "machines": {}}"#] {
        let config = Config::parse(text).expect(text);
        assert_eq!(config.zone, "UTC");
        assert!(config.machines.is_empty(), "{text}");
    }
}

#[test]
fn a_key_the_reader_does_not_know_is_ignored() {
    let config = Config::parse(r#"{"zone": "UTC", "later": [1, 2]}"#).expect("ignored");
    assert_eq!(config.zone, "UTC");
}

#[test]
fn a_file_that_is_not_json_is_refused_naming_the_file() {
    let line = refused("zone = Asia/Taipei");
    assert!(line.starts_with("zone.json: file: not JSON: "), "{line}");
}

#[test]
fn a_file_that_is_not_an_object_is_refused() {
    assert_eq!(
        refused(r#"["Asia/Taipei"]"#),
        "zone.json: file: must be a JSON object"
    );
}

#[test]
fn a_file_with_no_zone_is_refused() {
    assert_eq!(
        refused(r#"{"machines": {}}"#),
        "zone.json: zone: missing, Daniel's zone is one IANA name"
    );
}

#[test]
fn a_zone_that_is_not_a_string_is_refused() {
    assert_eq!(
        refused(r#"{"zone": 8}"#),
        "zone.json: zone: must be a string, an IANA zone name"
    );
}

#[test]
fn an_offset_a_short_name_and_an_unknown_name_are_refused_naming_the_rule() {
    for name in [
        "+08:00",
        "Taipei",
        "Mars/Olympus",
        "",
        "Asia/Taipei ",
        "UTC+8",
    ] {
        let text = json!({ "zone": name }).to_string();
        assert_eq!(
            refused(&text),
            format!("zone.json: zone: {name:?} {RULE}"),
            "{name:?}"
        );
    }
}

#[test]
fn machines_must_be_an_object_of_names() {
    assert_eq!(
        refused(r#"{"zone": "UTC", "machines": ["home-pc"]}"#),
        "zone.json: machines: must be an object of machine name and zone"
    );
    assert_eq!(
        refused(r#"{"zone": "UTC", "machines": {"home-pc": 8}}"#),
        "zone.json: machines.home-pc: must be a string, an IANA zone name"
    );
    assert_eq!(
        refused(r#"{"zone": "UTC", "machines": {"home-pc": "Taipei"}}"#),
        format!("zone.json: machines.home-pc: \"Taipei\" {RULE}")
    );
}

#[test]
fn daniels_zone_comes_from_zone_json_before_the_digest() {
    let zone = r#"{"zone": "Asia/Taipei", "machines": {"air": "Europe/London"}}"#;
    let digest = r#"{"zone": "Europe/London", "times": ["09:00"]}"#;
    let daniel = Daniel::choose(Some(zone), Some(digest)).expect("zone.json");
    assert_eq!(daniel.source, Source::ZoneJson);
    assert_eq!(daniel.shown.name(), "Asia/Taipei");
    assert_eq!(
        daniel.machines,
        vec![("air".to_owned(), "Europe/London".to_owned())]
    );
}

#[test]
fn with_no_zone_json_the_digests_zone_is_the_bridge() {
    let digest = r#"{"zone": "Asia/Taipei", "times": ["09:00"]}"#;
    let daniel = Daniel::choose(None, Some(digest)).expect("the bridge");
    assert_eq!(daniel.source, Source::Digest);
    assert_eq!(daniel.shown.name(), "Asia/Taipei");
    assert!(daniel.machines.is_empty());
}

#[test]
fn with_neither_the_zone_is_utc_from_default_and_shows_no_label() {
    for digest in [None, Some(r#"{"times": ["09:00"]}"#)] {
        let daniel = Daniel::choose(None, digest).expect("the default");
        assert_eq!(daniel.source, Source::Default);
        assert_eq!(daniel.shown.name(), "UTC");
        assert!(!daniel.shown.is_fallback());
        assert_eq!(daniel.shown.clock(at("2026-12-17T05:05:00Z")), "05:05");
    }
}

#[test]
fn a_bad_zone_in_the_digest_is_a_bad_config_never_utc() {
    for (zone, shown) in [("Taipei", "\"Taipei\""), ("+08:00", "\"+08:00\"")] {
        let digest = json!({ "zone": zone, "times": ["09:00"] }).to_string();
        let problem = Daniel::choose(None, Some(&digest)).expect_err("a bad zone");
        assert_eq!(
            problem.to_string(),
            format!("assistant/digest.json: zone: {shown} {RULE}")
        );
    }
}

#[test]
fn a_bad_zone_json_is_refused_even_with_a_good_digest() {
    let problem = Daniel::choose(
        Some(r#"{"zone": "Taipei"}"#),
        Some(r#"{"zone": "Asia/Taipei", "times": []}"#),
    )
    .expect_err("zone.json breaks the rule");
    assert_eq!(
        problem.to_string(),
        format!("zone.json: zone: \"Taipei\" {RULE}")
    );
}

#[test]
fn a_digest_that_is_not_json_is_a_bad_config_when_zone_json_is_absent() {
    let problem = Daniel::choose(None, Some("not json")).expect_err("not JSON");
    assert!(
        problem
            .to_string()
            .starts_with("assistant/digest.json: file: not JSON: "),
        "{problem}"
    );
}

#[test]
fn a_clock_text_is_the_instants_wall_time_in_the_zone() {
    let kiritimati = Shown::named("Pacific/Kiritimati").expect("a zone");
    let instant = at("2026-12-17T10:30:00Z");
    assert_eq!(kiritimati.clock(instant), "00:30");
    assert_eq!(kiritimati.day(instant), "2026-12-18");
    assert_eq!(kiritimati.stamp(instant), "Fri 2026-12-18 00:30");
    assert_eq!(kiritimati.offset(instant), "+14:00");
    assert_eq!(kiritimati.offset_seconds(instant), 14 * 3600);
}

#[test]
fn an_offset_with_minutes_and_a_west_offset_are_signed_texts() {
    let instant = at("2026-12-17T10:30:00Z");
    let kolkata = Shown::named("Asia/Kolkata").expect("a zone");
    assert_eq!(kolkata.offset(instant), "+05:30");
    let lima = Shown::named("America/Lima").expect("a zone");
    assert_eq!(lima.offset(instant), "-05:00");
    assert_eq!(lima.stamp(instant), "Thu 2026-12-17 05:30");
}

#[test]
fn utc_shows_no_label_and_the_fallback_ends_every_clock_text_in_utc() {
    let instant = at("2026-12-17T10:30:00Z");
    let utc = Shown::utc();
    assert_eq!(utc.clock(instant), "10:30");
    assert!(!utc.is_fallback());
    let fallback = Shown::fallback();
    assert!(fallback.is_fallback());
    assert_eq!(fallback.name(), "UTC");
    assert_eq!(fallback.clock(instant), "10:30 UTC");
    assert_eq!(fallback.day(instant), "2026-12-17");
}

#[test]
fn the_three_lines_and_the_json_say_the_zone_its_source_and_the_machines() {
    let zone = r#"{"zone": "Asia/Taipei", "machines": {"home-pc": "Asia/Taipei", "air": "Europe/London"}}"#;
    let daniel = Daniel::choose(Some(zone), None).expect("a zone");
    let instant = at("2026-12-17T16:05:00Z");
    assert_eq!(
        daniel.lines(instant),
        [
            "Daniel's zone: Asia/Taipei (zone.json)".to_owned(),
            "now: Fri 2026-12-18 00:05 Asia/Taipei = 16:05 UTC".to_owned(),
            "machines: home-pc Asia/Taipei, air Europe/London".to_owned(),
        ]
    );
    assert_eq!(
        daniel.json(instant),
        json!({
            "zone": "Asia/Taipei",
            "source": "zone.json",
            "now": "Fri 2026-12-18 00:05",
            "offset": "+08:00",
            "day": "2026-12-18",
            "machines": {"home-pc": "Asia/Taipei", "air": "Europe/London"},
        })
    );
}

#[test]
fn with_no_machines_named_the_third_line_says_so() {
    let daniel = Daniel::choose(None, None).expect("the default");
    let lines = daniel.lines(at("2026-12-17T16:05:00Z"));
    assert_eq!(lines[0], "Daniel's zone: UTC (default)");
    assert_eq!(lines[1], "now: Thu 2026-12-17 16:05 UTC = 16:05 UTC");
    assert_eq!(lines[2], "machines: none named");
    assert_eq!(
        daniel.json(at("2026-12-17T16:05:00Z"))["machines"],
        json!({})
    );
}
