use std::ffi::OsString;
use std::path::PathBuf;

use team_clock::Clock;
use team_core::items::todos::{Plan, label};
use team_core::ledger::{LEDGER, read_ledger};
use team_core::replay::replay;
use team_model::error::Error;
use team_model::lease::Time;
use team_model::zone::Shown;
use team_platform::Platform;

use crate::{Out, zone};

const USAGE: &str = "usage: team day roll --dry-run [--at <UTC time>] [--home <team home>]";

pub const HELP: &str = r#"Forms:
team day roll --dry-run [--at <UTC time>] [--home <team home>]
                    replays the team home's ledger itself and prints what the day's roll-over at that instant would
                    do, writing and posting nothing: the lines, each only when it applies,
                      dry run at <UTC time>: <ddd YYYY-MM-DD> in <zone>   the day the instant falls on in Daniel's zone
                      day ended: <ddd YYYY-MM-DD>                          the last list's day, when it is before that day
                      archive: the thread of <ddd YYYY-MM-DD>, <door ref>       one for each earlier day whose thread is still to archive
                      carry: <n>. <text> (day <k>[, asked])                one for each to-do on the new list, in its new number
                      question: <n>. <text>                                one for each to-do the 3-day question asks
                      post:                                                the head post's text, each line indented two spaces
                      thread: open on that post | open on <door ref>            the day's thread is to be opened
                    or "nothing to roll" under the first line when the roll does nothing
--at                the instant, an RFC 3339 time with an offset in whole seconds; the time now when left out
--home              the team home to read, whose ledger.jsonl and zone.json it reads; $TEAM_HOME, else the usual home, when left out

A roll that is not a dry run is the day's rule at a beat or in a day verb, which teamd runs; this command has no other form yet.
Exit 0 done, 1 the ledger or zone.json could not be read or broke a rule, 2 a malformed command line."#;

struct Roll {
    at: Option<String>,
    home: Option<PathBuf>,
}

fn roll(words: &[String]) -> Result<Roll, String> {
    let mut dry = false;
    let mut at = None;
    let mut home = None;
    let mut words = words.iter();
    while let Some(word) = words.next() {
        match word.as_str() {
            "--dry-run" => dry = true,
            "--at" | "--home" => {
                let slot = if word == "--at" { &mut at } else { &mut home };
                if slot.is_some() {
                    return Err(format!("{word} is given once"));
                }
                let value = words
                    .next()
                    .ok_or_else(|| format!("{word} takes a value"))?;
                *slot = Some(value.clone());
            }
            _ if word.starts_with('-') => return Err(format!("unknown option '{word}'")),
            _ => return Err(format!("unexpected word '{word}'")),
        }
    }
    if !dry {
        return Err("roll takes --dry-run: the roll itself is teamd's".to_owned());
    }
    if let Some(text) = &at
        && Time::parse(text).is_none()
    {
        return Err(format!(
            "--at {text:?} is not an RFC 3339 time with an offset in whole seconds"
        ));
    }
    Ok(Roll {
        at,
        home: home.map(PathBuf::from),
    })
}

fn form(words: &[String]) -> Result<Roll, String> {
    match words {
        [word, rest @ ..] if word == "roll" => roll(rest),
        [word, ..] if word.starts_with('-') => Err(format!("unknown option '{word}'")),
        [word, ..] => Err(format!("unknown command '{word}'")),
        [] => Err("a command is needed".to_owned()),
    }
}

fn indented(text: &str) -> impl Iterator<Item = String> + '_ {
    text.lines().map(|line| format!("  {line}"))
}

fn lines(at: &str, zone: &Shown, ended: Option<&str>, plan: &Plan) -> Vec<String> {
    let mut lines = vec![format!(
        "dry run at {at}: {} in {}",
        label(&plan.today),
        zone.name()
    )];
    if plan.is_empty() {
        lines.push("nothing to roll".to_owned());
        return lines;
    }
    lines.extend(ended.map(|day| format!("day ended: {}", label(day))));
    for archive in &plan.archives {
        lines.push(format!(
            "archive: the thread of {}, {}",
            label(&archive.day),
            archive.thread
        ));
    }
    if let Some(head) = &plan.head {
        for row in &head.rows {
            let asked = if row.asked { ", asked" } else { "" };
            lines.push(format!(
                "carry: {}. {} (day {}{asked})",
                row.number, row.text, row.count
            ));
        }
        for row in head.rows.iter().filter(|row| row.asking) {
            lines.push(format!("question: {}. {}", row.number, row.text));
        }
        lines.push("post:".to_owned());
        lines.extend(indented(&head.text));
    }
    if let Some(open) = &plan.open {
        lines.push(match &open.from {
            Some(post) => format!("thread: open on {post}"),
            None => "thread: open on that post".to_owned(),
        });
    }
    lines
}

fn dry_run(
    platform: &dyn Platform,
    clock: &dyn Clock,
    asked: &Roll,
) -> Result<Vec<String>, String> {
    let home = match &asked.home {
        Some(home) => home.clone(),
        None => platform.team_home().map_err(|error| error.to_string())?,
    };
    let ledger = read_ledger(platform, &home.join(LEDGER)).map_err(|error| error.to_string())?;
    let replayed = replay(&ledger).map_err(|error| error.to_string())?;
    let read = |name: &str| zone::file_in(platform, &home, name);
    let daniel = team_clock::zone::daniel(&read).map_err(|problem| problem.to_string())?;
    let (text, now) = match &asked.at {
        Some(text) => (
            text.clone(),
            Time::parse(text).ok_or_else(|| format!("--at {text:?} is not a time"))?,
        ),
        None => {
            let now = Time::from_seconds(clock.now().as_second());
            (now.iso(), now)
        }
    };
    let plan = replayed.todos.plan(now, &daniel.shown);
    let ended = replayed
        .todos
        .list_day()
        .filter(|day| *day < plan.today.as_str());
    Ok(lines(&text, &daniel.shown, ended, &plan))
}

pub fn run(
    platform: impl FnOnce() -> Result<Box<dyn Platform>, Error>,
    clock: &dyn Clock,
    words: &[OsString],
    out: &mut Out<'_>,
) -> u8 {
    let words: Vec<String> = words
        .iter()
        .map(|word| word.to_string_lossy().into_owned())
        .collect();
    let asked = match form(&words) {
        Ok(asked) => asked,
        Err(message) => {
            let _ignored = writeln!(out.stderr, "team day: {message}\n{USAGE}");
            return 2;
        }
    };
    let platform = match platform() {
        Ok(platform) => platform,
        Err(error) => {
            let _ignored = writeln!(out.stderr, "team day: {error}");
            return error.exit_code();
        }
    };
    match dry_run(platform.as_ref(), clock, &asked) {
        Ok(lines) => {
            let said: String = lines.iter().map(|line| format!("{line}\n")).collect();
            match out.stdout.write_all(said.as_bytes()) {
                Ok(()) => 0,
                Err(error) => {
                    let _ignored = writeln!(out.stderr, "team day: {error}");
                    1
                }
            }
        }
        Err(message) => {
            for line in message.lines() {
                let _ignored = writeln!(out.stderr, "team day: {line}");
            }
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use super::*;

    #[test]
    fn the_home_path_is_taken_whole() {
        let words = ["roll", "--dry-run", "--home", "/a b/c"].map(str::to_owned);
        let asked = roll(&words[1..]).expect("a roll");
        assert_eq!(asked.home.as_deref(), Some(Path::new("/a b/c")));
    }
}
