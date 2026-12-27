#![cfg(test)]
#![cfg(unix)]

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

const AFTER_MIDNIGHT: &str = "2026-12-17T16:30:00Z";
const BEFORE_MIDNIGHT: &str = "2026-12-15T17:00:00Z";

fn fixture() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/day")
}

fn snapshot(home: &Path) -> BTreeMap<PathBuf, Vec<u8>> {
    let mut files = BTreeMap::new();
    let mut pending = vec![home.to_path_buf()];
    while let Some(dir) = pending.pop() {
        for entry in std::fs::read_dir(&dir).expect("a directory") {
            let path = entry.expect("an entry").path();
            if path.is_dir() {
                pending.push(path);
            } else {
                let bytes = std::fs::read(&path).expect("a file");
                files.insert(path, bytes);
            }
        }
    }
    files
}

type Run = (Option<i32>, String, String);

fn team(words: &[&str], team_home: Option<&Path>) -> Run {
    let user = tempfile::tempdir().expect("tempdir");
    let mut command = Command::new(env!("CARGO_BIN_EXE_team"));
    command
        .arg("day")
        .args(words)
        .env("HOME", user.path())
        .env_remove("XDG_RUNTIME_DIR")
        .env_remove("TEAM_HOME");
    if let Some(home) = team_home {
        command.env("TEAM_HOME", home);
    }
    let output: Output = command.output().expect("team runs");
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

fn roll(at: &str) -> Run {
    let home = fixture();
    team(
        &[
            "roll",
            "--dry-run",
            "--at",
            at,
            "--home",
            home.to_str().expect("a path"),
        ],
        None,
    )
}

#[test]
fn a_roll_after_midnight_prints_what_it_would_do_and_writes_nothing() {
    let before = snapshot(&fixture());
    let (code, out, err) = roll(AFTER_MIDNIGHT);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert_eq!(
        out,
        "dry run at 2026-12-17T16:30:00Z: Fri 2026-12-18 in Asia/Taipei\n\
         day ended: Wed 2026-12-16\n\
         archive: the thread of Wed 2026-12-16, door-discord:100000000000001\n\
         carry: 1. call the landlord (day 6, asked)\n\
         carry: 2. renew the passport (day 4)\n\
         carry: 3. book the dentist (day 3)\n\
         carry: 4. file the taxes (day 1)\n\
         question: 2. renew the passport\n\
         post:\n\
         \x20 **Day: Fri 2026-12-18**\n\
         \x20 1. call the landlord (day 6, asked)\n\
         \x20 2. renew the passport (day 4)\n\
         \x20 3. book the dentist (day 3)\n\
         \x20 4. file the taxes (day 1)\n\
         \x20 -# Open 3 days: 2. Keep, drop or a date?\n\
         thread: open on that post\n"
    );
    assert_eq!(snapshot(&fixture()), before);
}

#[test]
fn a_to_do_put_off_stays_off_the_list_and_a_done_or_dropped_one_is_not_carried() {
    let (_, out, _) = roll(AFTER_MIDNIGHT);
    for gone in ["banjo", "rent", "gift"] {
        assert!(!out.contains(gone), "{gone} is carried: {out}");
    }
}

#[test]
fn a_roll_before_midnight_has_nothing_to_do() {
    let before = snapshot(&fixture());
    let (code, out, err) = roll(BEFORE_MIDNIGHT);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert_eq!(
        out,
        "dry run at 2026-12-15T17:00:00Z: Wed 2026-12-16 in Asia/Taipei\n\
         nothing to roll\n"
    );
    assert_eq!(snapshot(&fixture()), before);
}

#[test]
fn the_home_is_the_team_home_when_it_is_not_given() {
    let home = fixture();
    let (code, out, err) = team(
        &["roll", "--dry-run", "--at", AFTER_MIDNIGHT],
        Some(home.as_path()),
    );
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert!(out.contains("day ended: Wed 2026-12-16\n"), "{out}");
}

#[test]
fn without_a_ledger_it_says_so_and_exits_1() {
    let empty = tempfile::tempdir().expect("tempdir");
    let (code, out, err) = team(
        &[
            "roll",
            "--dry-run",
            "--home",
            empty.path().to_str().expect("a path"),
        ],
        None,
    );
    assert_eq!((code, out.as_str()), (Some(1), ""));
    assert!(err.starts_with("team day: "), "{err}");
    assert!(err.contains("ledger.jsonl"), "{err}");
}

#[test]
fn a_roll_without_dry_run_or_with_a_bad_time_is_a_usage_error() {
    let (code, out, err) = team(&["roll"], Some(&fixture()));
    assert_eq!((code, out.as_str()), (Some(2), ""));
    assert!(err.contains("--dry-run"), "{err}");
    let (code, out, err) = team(&["roll", "--dry-run", "--at", "noon"], Some(&fixture()));
    assert_eq!((code, out.as_str()), (Some(2), ""));
    assert!(err.contains("--at"), "{err}");
    let (code, _, err) = team(&["frobnicate"], Some(&fixture()));
    assert_eq!(code, Some(2));
    assert!(err.contains("usage: team day"), "{err}");
}

const USAGE: &str = "usage: team day [--json]\n       team day add <text> [--item <1-10>] [--from <message id>]\n       team day done|keep|drop <n> [--from <message id>]\n       team day date <n> <YYYY-MM-DD> [--from <message id>]\n       team day roll --dry-run [--at <UTC time>] [--home <team home>]\n";

#[test]
fn a_malformed_change_is_exit_2_with_the_usage() {
    for words in [
        &["add"][..],
        &["add", "two", "words"],
        &["add", "Buy", "--item"],
        &["add", "Buy", "--item", "x"],
        &["add", "Buy", "--item", "1", "--item", "2"],
        &["add", "Buy", "--bogus"],
        &["done"],
        &["done", "0"],
        &["done", "x"],
        &["keep", "1", "2"],
        &["drop", "1", "--item", "2"],
        &["done", "1", "--from", "0123"],
        &["done", "1", "--from", "1", "--from", "2"],
        &["date", "1"],
        &["date", "1", "2026-12-31", "extra"],
        &["--bogus"],
        &["--json", "extra"],
    ] {
        let (code, out, err) = team(words, Some(&fixture()));
        assert_eq!((code, out.as_str()), (Some(2), ""), "{words:?}: {err}");
        assert!(err.starts_with("team day: "), "{words:?}: {err}");
        assert!(err.ends_with(USAGE), "{words:?}: {err}");
    }
}

#[test]
fn the_list_and_each_change_with_no_teamd_answering_exit_75_and_write_nothing() {
    let before = snapshot(&fixture());
    for words in [
        &[][..],
        &["--json"],
        &["add", "Buy stamps", "--from", "123456789"],
        &["done", "1"],
        &["keep", "1"],
        &["drop", "1"],
        &["date", "1", "2026-12-31"],
    ] {
        let (code, out, err) = team(words, Some(&fixture()));
        assert_eq!((code, out.as_str()), (Some(75), ""), "{words:?}: {err}");
        assert!(err.starts_with("team day: "), "{words:?}: {err}");
    }
    assert_eq!(snapshot(&fixture()), before);
}

#[test]
fn the_help_names_each_form_its_refusals_and_the_head_post() {
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["day", "--help=full"])
        .output()
        .expect("team runs");
    let help = String::from_utf8_lossy(&output.stdout);
    for text in [
        "team day [--json]",
        "team day add <text> [--item <1-10>] [--from <message id>]",
        "team day done <n> [--from <message id>]",
        "team day keep <n> [--from <message id>]",
        "team day drop <n> [--from <message id>]",
        "team day date <n> <YYYY-MM-DD> [--from <message id>]",
        "team day roll --dry-run",
        "the assistant with no\n--from is refused",
        "a <role> session\nkeeps no day list",
        "**Day: <ddd YYYY-MM-DD>**",
        "-# Open 3 days: <n>, <n>. Keep, drop or a\ndate?",
        "- and <n> more",
        "the same add sent again after the day has ended prints the to-do with the number the new list gave it, or",
        "with none when it was finished, dropped, kept or given a date before the day ended",
    ] {
        assert!(help.contains(text), "{text}: {help}");
    }
}
