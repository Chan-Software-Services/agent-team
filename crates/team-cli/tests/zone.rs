#![cfg(test)]
#![cfg(unix)]

use std::path::PathBuf;
use std::process::{Command, Output};

const RULE: &str = "is not an IANA zone name (letters, digits, _, -, + and / only, one the zone database knows, in the database's own spelling, as Asia/Taipei)";

const ZONE: &str =
    r#"{"zone": "Asia/Taipei", "machines": {"home-pc": "Asia/Taipei", "air": "Europe/London"}}"#;

struct Fixture {
    root: tempfile::TempDir,
}

type Run = (Option<i32>, String, String);

impl Fixture {
    fn new(zone: Option<&str>, digest: Option<&str>) -> Self {
        let root = tempfile::tempdir().expect("tempdir");
        std::fs::create_dir_all(root.path().join("records/assistant")).expect("dir");
        std::fs::create_dir_all(root.path().join("user")).expect("dir");
        for (name, text) in [("zone.json", zone), ("assistant/digest.json", digest)] {
            if let Some(text) = text {
                std::fs::write(root.path().join("records").join(name), text).expect("file");
            }
        }
        Self { root }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.root.path().join(name)
    }

    fn run(&self, words: &[&str]) -> Run {
        let output: Output = Command::new(env!("CARGO_BIN_EXE_team"))
            .arg("zone")
            .args(words)
            .env("HOME", self.path("user"))
            .env("TEAM_HOME", self.path("records"))
            .env_remove("XDG_RUNTIME_DIR")
            .output()
            .expect("team runs");
        (
            output.status.code(),
            String::from_utf8_lossy(&output.stdout).into_owned(),
            String::from_utf8_lossy(&output.stderr).into_owned(),
        )
    }
}

fn lines(text: &str) -> Vec<&str> {
    text.lines().collect()
}

fn is_now_line(line: &str, zone: &str) -> bool {
    let Some(rest) = line.strip_prefix("now: ") else {
        return false;
    };
    let Some((left, utc)) = rest.split_once(" = ") else {
        return false;
    };
    let Some(stamp) = left.strip_suffix(&format!(" {zone}")) else {
        return false;
    };
    let shape = |text: &str, pattern: &str| {
        text.len() == pattern.len()
            && text.chars().zip(pattern.chars()).all(|(c, p)| match p {
                '9' => c.is_ascii_digit(),
                'a' => c.is_ascii_alphabetic(),
                other => c == other,
            })
    };
    shape(stamp, "aaa 9999-99-99 99:99") && shape(utc, "99:99 UTC")
}

#[test]
fn zone_json_gives_the_three_lines() {
    let (code, out, err) = Fixture::new(Some(ZONE), None).run(&[]);
    let got = lines(&out);
    assert_eq!((code, err.as_str(), got.len()), (Some(0), "", 3));
    assert_eq!(got[0], "Daniel's zone: Asia/Taipei (zone.json)");
    assert!(is_now_line(got[1], "Asia/Taipei"), "{}", got[1]);
    assert_eq!(got[2], "machines: home-pc Asia/Taipei, air Europe/London");
}

#[test]
fn name_is_the_name_alone() {
    let (code, out, err) = Fixture::new(Some(ZONE), None).run(&["--name"]);
    assert_eq!(
        (code, out.as_str(), err.as_str()),
        (Some(0), "Asia/Taipei\n", "")
    );
}

#[test]
fn json_has_every_field() {
    let (code, out, err) = Fixture::new(Some(ZONE), None).run(&["--json"]);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    let value: serde_json::Value = serde_json::from_str(&out).expect("one JSON object");
    let keys: Vec<&str> = value
        .as_object()
        .expect("object")
        .keys()
        .map(String::as_str)
        .collect();
    assert_eq!(keys, ["zone", "source", "now", "offset", "day", "machines"]);
    assert_eq!(value["zone"], "Asia/Taipei");
    assert_eq!(value["source"], "zone.json");
    assert_eq!(value["offset"], "+08:00");
    assert_eq!(
        value["machines"],
        serde_json::json!({"home-pc": "Asia/Taipei", "air": "Europe/London"})
    );
    let now = value["now"].as_str().expect("now");
    assert!(
        now.get(4..)
            .is_some_and(|rest| rest.starts_with(value["day"].as_str().expect("day"))),
        "{now}"
    );
}

#[test]
fn with_only_the_digest_its_zone_is_the_bridge() {
    let fixture = Fixture::new(
        None,
        Some(r#"{"zone": "Europe/London", "times": ["08:00"]}"#),
    );
    let (code, out, err) = fixture.run(&[]);
    let got = lines(&out);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert_eq!(
        got[0],
        "Daniel's zone: Europe/London (assistant/digest.json)"
    );
    assert_eq!(got[2], "machines: none named");
    let (_, name, _) = fixture.run(&["--name"]);
    assert_eq!(name, "Europe/London\n");
}

#[test]
fn with_neither_file_it_is_utc_from_the_default() {
    let fixture = Fixture::new(None, None);
    let (code, out, err) = fixture.run(&[]);
    let got = lines(&out);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert_eq!(got[0], "Daniel's zone: UTC (default)");
    assert!(is_now_line(got[1], "UTC"), "{}", got[1]);
    assert_eq!(got[2], "machines: none named");
    let (code, out, _) = fixture.run(&["--name"]);
    assert_eq!((code, out.as_str()), (Some(0), "UTC\n"));
    let (_, json, _) = fixture.run(&["--json"]);
    let value: serde_json::Value = serde_json::from_str(&json).expect("json");
    assert_eq!(value["source"], "default");
    assert_eq!(value["machines"], serde_json::json!({}));
}

#[test]
fn a_bad_zone_json_is_one_line_and_exit_1_in_every_form() {
    let cases: [(&str, String); 8] = [
        (
            "not json",
            "team zone: zone.json: file: not JSON: ".to_owned(),
        ),
        (
            r#"{"machines": {}}"#,
            "team zone: zone.json: zone: missing, Daniel's zone is one IANA name\n".to_owned(),
        ),
        (
            r#"{"zone": "+08:00"}"#,
            format!("team zone: zone.json: zone: \"+08:00\" {RULE}\n"),
        ),
        (
            r#"{"zone": "Mars/Olympus"}"#,
            format!("team zone: zone.json: zone: \"Mars/Olympus\" {RULE}\n"),
        ),
        (
            r#"{"zone": "asia/taipei"}"#,
            format!("team zone: zone.json: zone: \"asia/taipei\" {RULE}\n"),
        ),
        (
            r#"{"zone": "ASIA/TAIPEI"}"#,
            format!("team zone: zone.json: zone: \"ASIA/TAIPEI\" {RULE}\n"),
        ),
        (
            r#"{"zone": "Etc/Unknown"}"#,
            format!("team zone: zone.json: zone: \"Etc/Unknown\" {RULE}\n"),
        ),
        (
            r#"{"zone": "Asia/Taipei", "machines": {"home-pc": "Taipei"}}"#,
            format!("team zone: zone.json: machines.home-pc: \"Taipei\" {RULE}\n"),
        ),
    ];
    for (text, expected) in &cases {
        let fixture = Fixture::new(Some(text), Some(r#"{"zone": "Europe/London"}"#));
        for form in [&[][..], &["--name"], &["--json"]] {
            let (code, out, err) = fixture.run(form);
            assert_eq!((code, out.as_str()), (Some(1), ""), "{text} {form:?}");
            assert!(err.starts_with(expected.as_str()), "{text}: {err}");
            assert_eq!(err.lines().count(), 1, "{text}: {err}");
        }
    }
}

#[test]
fn a_bad_digest_zone_with_no_zone_json_is_exit_1_never_utc() {
    let fixture = Fixture::new(None, Some(r#"{"zone": "Taipei"}"#));
    let (code, out, err) = fixture.run(&["--name"]);
    assert_eq!(
        (code, out.as_str(), err.as_str()),
        (
            Some(1),
            "",
            format!("team zone: assistant/digest.json: zone: \"Taipei\" {RULE}\n").as_str()
        )
    );
}

const USAGE: &str = "usage: team zone [--name | --json]\n       team zone set <zone> [--machine <name>] [--from <message id>]\n";

#[test]
fn a_malformed_command_line_is_exit_2_with_the_usage() {
    let fixture = Fixture::new(Some(ZONE), None);
    for words in [
        &["--bogus"][..],
        &["--name", "--json"],
        &["set"],
        &["set", "Asia/Taipei", "Europe/London"],
        &["set", "Asia/Taipei", "--bogus"],
        &["set", "Asia/Taipei", "--machine"],
        &["set", "Asia/Taipei", "--machine", "a", "--machine", "b"],
        &["set", "Asia/Taipei", "--from", "0123"],
        &["set", "Asia/Taipei", "--from", "12ab"],
        &["set", "Asia/Taipei", "--from", "1", "--from", "2"],
    ] {
        let (code, out, err) = fixture.run(words);
        assert_eq!((code, out.as_str()), (Some(2), ""), "{words:?}");
        assert!(err.starts_with("team zone: "), "{err}");
        assert!(err.ends_with(USAGE), "{err}");
    }
}

#[test]
fn set_with_no_teamd_answering_refuses_and_writes_nothing() {
    let fixture = Fixture::new(Some(ZONE), None);
    let (code, out, err) = fixture.run(&["set", "Europe/London", "--from", "123456789"]);
    assert_eq!((code, out.as_str()), (Some(75), ""), "{err}");
    assert!(err.starts_with("team zone set: "), "{err}");
    assert_eq!(
        std::fs::read_to_string(fixture.path("records/zone.json")).expect("file"),
        ZONE
    );
}

#[test]
fn the_help_names_set_and_its_refusals() {
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["zone", "--help=full"])
        .output()
        .expect("team runs");
    let help = String::from_utf8_lossy(&output.stdout);
    for words in [
        "team zone set <zone> [--machine <name>] [--from <message id>]",
        "chore: Daniel's zone <zone>",
        "<name>'s intended zone <zone>",
        "zone.json does not exist yet, so Daniel's zone is not set: run team zone set <zone> first",
        "a <role> session keeps no zone: that is the coordinator's; send it your message",
        "at most 24 hours before",
        "as are the coordinator",
        "fenced or no longer holds the lease",
        "logs no ledger event",
    ] {
        assert!(help.contains(words), "{words}\n{help}");
    }
}
