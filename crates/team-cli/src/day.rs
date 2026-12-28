use std::ffi::OsString;
use std::path::PathBuf;

use team_api::client::{Client, ClientError};
use team_api::wire::{DayAddRequest, DayAnswer, DayDateRequest, DayNumberRequest};
use team_clock::Clock;
use team_core::items::todos::{Plan, label, line};
use team_core::ledger::{LEDGER, read_ledger};
use team_core::replay::replay;
use team_model::error::Error;
use team_model::lease::Time;
use team_model::zone::Shown;
use team_platform::Platform;

use crate::{Out, ask, zone};

const USAGE: &str = "usage: team day [--json]\n       team day add <text> [--item <1-10>] [--from <message id>]\n       team day done|keep|drop <n> [--from <message id>]\n       team day date <n> <YYYY-MM-DD> [--from <message id>]\n       team day roll --dry-run [--at <UTC time>] [--home <team home>]";

pub const HELP: &str = r#"Forms:
team day [--json]   the day list, through teamd: "Day: <ddd YYYY-MM-DD>" (the day in Daniel's zone, with " UTC" after it only when
                    the zone could not be read and UTC is the fallback), "thread: <the thread's Discord id>" when the day's thread is open,
                    or "Thread: none, the day's post was deleted" when the head post it would open on is gone,
                    each open to-do as "<n>. <text> (day <k>[, asked])", "Done today:" with the to-dos finished since the
                    day began, and "Not done: <step>: <reason>" for each roll-over step still unsettled; --json is one object
                    with day, zone, fallback, thread (only when open), thread_gone (only when true), todos, done and not_done
team day add <text> [--item <1-10>] [--from <message id>]
                    adds a to-do, one line of at most 200 characters; --item is the place of the item in Daniel's message the
                    text came from, 1 to 10, 1 when left out; the same message and --item added again logs nothing and answers
                    with the first text. On a day whose head post is up, it takes the next number and prints "added <n>. <text>";
                    the same add sent again after the day has ended prints the to-do with the number the new list gave it, or
                    with none when it was finished, dropped, kept or given a date before the day ended
team day done <n> [--from <message id>]
team day keep <n> [--from <message id>]
team day drop <n> [--from <message id>]
                    finishes, keeps or drops the to-do with that number on the list Daniel read; keep restarts its count as day 1
                    today and prints "kept <n>. <text>"; a retry of the same message and number logs nothing
team day date <n> <YYYY-MM-DD> [--from <message id>]
                    puts the to-do off to that date, which is after today and at most a year away, and prints
                    "put off <n>. <text> to <date>"; the to-do stays off the list until then
--from              the id of Daniel's own message, which the assistant needs for each change: teamd reads it back and takes it
                    only when it is Daniel's, unedited, in #assistant or a thread under it, and sent at most 24 hours before;
                    Daniel at their own command line needs none
Who may change the list: Daniel at their own command line, and the assistant on Daniel's own message; the assistant with no
--from is refused, as is the coordinator, which may read the list but not change it. A work session is refused ("a <role> session
keeps no day list: that is the coordinator's; send it your message"). A machine that is fenced or no longer holds the lease is
refused as a post is, with the fence's words. A number that is not on the list, a text that is empty, longer than one line or
over 200 characters, an --item out of 1 to 10 and a date that is not after today are refused with nothing logged.
The head post of a day reads "**Day: <ddd YYYY-MM-DD>**", each open to-do as a row, and "-# Open 3 days: <n>, <n>. Keep, drop or a
date?" for those open that long and not asked about yet; it is cut at 2000 characters with "- and <n> more" for the rows the
question does not name, and when the rows it names pass 2000 characters alone they all stay and the post goes in parts. A to-do
whose text the content scan refuses reads "(withheld: it looks like a secret)" there.
team day roll --dry-run [--at <UTC time>] [--home <team home>]
                    replays the team home's ledger itself and prints what the day's roll-over at that instant would
                    do, writing and posting nothing: the lines, each only when it applies,
                      dry run at <UTC time>: <ddd YYYY-MM-DD> in <zone>   the day the instant falls on in Daniel's zone
                      day ended: <ddd YYYY-MM-DD>                          the last list's day, when it is before that day
                      archive: the thread of <ddd YYYY-MM-DD>, <door ref>       one for each earlier day whose thread is still to archive,
                                                                                but one in flight or that failed within the hour
                      carry: <n>. <text> (day <k>[, asked])                one for each to-do on the new list, in its new number
                      question: <n>. <text>                                one for each to-do the 3-day question asks
                      post:                                                the head post's text, each line indented two spaces
                      thread: open on that post | open on <door ref>            the day's thread is to be opened
                    or "nothing to roll" under the first line when the roll does nothing
--at                the instant, an RFC 3339 time with an offset in whole seconds; the time now when left out
--home              the team home to read, whose ledger.jsonl and zone.json it reads; $TEAM_HOME, else the usual home, when left out

A roll that is not a dry run is the day's rule at a beat or in a day verb, which teamd runs; this command has no other form for it.
Every form above but roll runs that rule first. When today's head post fails, add, done, keep, drop and date change nothing and exit
75, and bare team day lists the failure under "Not done:"; an add on a day with nothing to post before it is logged, and when the
post it then asks for fails, it exits 75 saying so and the next beat posts it.
Exit 0 done, 1 the ledger or zone.json could not be read, broke a rule or a change was refused, 2 a malformed command line, 75 teamd
did not answer or today's list could not be posted."#;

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

enum Form {
    Roll(Roll),
    List {
        json: bool,
    },
    Add(DayAddRequest),
    Number {
        verb: &'static str,
        n: DayNumberRequest,
    },
    Date(DayDateRequest),
}

fn number(word: &str) -> Result<u64, String> {
    word.parse::<u64>()
        .ok()
        .filter(|n| *n >= 1 && !word.starts_with('0') && !word.starts_with('+'))
        .ok_or_else(|| format!("{word} is not a to-do's number, which is 1 or more"))
}

fn from(words: &mut std::slice::Iter<'_, String>, word: &str) -> Result<String, String> {
    let value = words
        .next()
        .ok_or_else(|| format!("{word} takes a value"))?;
    if word == "--from" {
        ask::discord_id(value)
    } else {
        Ok(value.clone())
    }
}

fn change(verb: &str, words: &[String]) -> Result<Form, String> {
    let mut plain = Vec::new();
    let mut from_id: Option<String> = None;
    let mut item: Option<u64> = None;
    let mut words = words.iter();
    while let Some(word) = words.next() {
        match word.as_str() {
            "--from" => {
                if from_id.is_some() {
                    return Err("--from is given once".to_owned());
                }
                from_id = Some(from(&mut words, word)?);
            }
            "--item" if verb == "add" => {
                if item.is_some() {
                    return Err("--item is given once".to_owned());
                }
                let value = from(&mut words, word)?;
                item = Some(
                    value
                        .parse::<u64>()
                        .map_err(|_| format!("--item takes a number from 1 to 10, not {value}"))?,
                );
            }
            _ if word.starts_with('-') => {
                return Err(format!("unknown option '{word}'"));
            }
            _ => plain.push(word.clone()),
        }
    }
    let [first, rest @ ..] = plain.as_slice() else {
        return Err(if verb == "add" {
            "add takes the text of the to-do".to_owned()
        } else {
            format!("{verb} takes the number of a to-do")
        });
    };
    match verb {
        "add" => match rest {
            [] => Ok(Form::Add(DayAddRequest {
                text: first.clone(),
                item,
                from: from_id,
            })),
            [extra, ..] => Err(format!(
                "unexpected word '{extra}': the text of a to-do is one word to the shell, so quote it"
            )),
        },
        "date" => match rest {
            [date] => Ok(Form::Date(DayDateRequest {
                n: number(first)?,
                date: date.clone(),
                from: from_id,
            })),
            [] => Err("date takes the number and the date, <n> <YYYY-MM-DD>".to_owned()),
            [_, extra, ..] => Err(format!("unexpected word '{extra}'")),
        },
        _ => match rest {
            [] => Ok(Form::Number {
                verb: match verb {
                    "done" => "done",
                    "keep" => "keep",
                    _ => "drop",
                },
                n: DayNumberRequest {
                    n: number(first)?,
                    from: from_id,
                },
            }),
            [extra, ..] => Err(format!("unexpected word '{extra}'")),
        },
    }
}

fn form(words: &[String]) -> Result<Form, String> {
    match words {
        [] => Ok(Form::List { json: false }),
        [word] if word == "--json" => Ok(Form::List { json: true }),
        [word, rest @ ..] if word == "roll" => roll(rest).map(Form::Roll),
        [word, rest @ ..] if matches!(word.as_str(), "add" | "done" | "keep" | "drop" | "date") => {
            change(word, rest)
        }
        [word, ..] if word.starts_with('-') => Err(format!("unknown option '{word}'")),
        [word, ..] => Err(format!("unknown command '{word}'")),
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

fn shown(answer: &DayAnswer) -> Vec<String> {
    let utc = if answer.fallback { " UTC" } else { "" };
    let mut lines = vec![format!("Day: {}{utc}", label(&answer.day))];
    if let Some(thread) = &answer.thread {
        lines.push(format!("thread: {thread}"));
    } else if answer.thread_gone {
        lines.push("Thread: none, the day's post was deleted".to_owned());
    }
    if answer.todos.is_empty() {
        lines.push("no open to-dos".to_owned());
    }
    for todo in &answer.todos {
        lines.push(line(todo.number, &todo.text, todo.count, todo.asked));
    }
    if !answer.done.is_empty() {
        lines.push("Done today:".to_owned());
        lines.extend(answer.done.iter().map(|text| format!("  {text}")));
    }
    for step in &answer.not_done {
        lines.push(format!("Not done: {}: {}", step.step, step.reason));
    }
    lines
}

fn asking(platform: &dyn Platform, form: &Form, out: &mut Out<'_>) -> u8 {
    let answered = platform
        .team_home()
        .map_err(ClientError::from)
        .and_then(|home| Client::connect(&platform.runtime_dir(), &home))
        .and_then(|client| match form {
            Form::Add(request) => client.day_add(request),
            Form::Number { verb, n } => match *verb {
                "done" => client.day_done(n),
                "keep" => client.day_keep(n),
                _ => client.day_drop(n),
            },
            Form::Date(request) => client.day_date(request),
            Form::Roll(_) | Form::List { .. } => client.day_list(),
        });
    let answer = match answered {
        Ok(answer) => answer,
        Err(error) => {
            for line in error.to_string().lines() {
                let _ignored = writeln!(out.stderr, "team day: {line}");
            }
            return error.exit_code();
        }
    };
    let said = if matches!(form, Form::List { json: true }) {
        match serde_json::to_string(&answer) {
            Ok(text) => format!("{text}\n"),
            Err(error) => {
                let _ignored = writeln!(out.stderr, "team day: {error}");
                return 1;
            }
        }
    } else {
        let mut lines = shown(&answer);
        if let Some(did) = &answer.did {
            lines.insert(0, did.clone());
        }
        lines.iter().map(|line| format!("{line}\n")).collect()
    };
    match out.stdout.write_all(said.as_bytes()) {
        Ok(()) => 0,
        Err(error) => {
            let _ignored = writeln!(out.stderr, "team day: {error}");
            1
        }
    }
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
    let form = match form(&words) {
        Ok(form) => form,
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
    let asked = match &form {
        Form::Roll(asked) => asked,
        Form::List { .. } | Form::Add(_) | Form::Number { .. } | Form::Date(_) => {
            return asking(platform.as_ref(), &form, out);
        }
    };
    match dry_run(platform.as_ref(), clock, asked) {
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

    use team_api::wire::{DayTodo, DayUnsettled};

    use super::*;

    fn answer() -> DayAnswer {
        DayAnswer {
            did: None,
            day: "2026-12-18".to_owned(),
            zone: "Asia/Taipei".to_owned(),
            fallback: false,
            thread: Some("123456789".to_owned()),
            thread_gone: false,
            todos: vec![
                DayTodo {
                    number: 1,
                    text: "call the landlord".to_owned(),
                    count: 6,
                    asked: true,
                },
                DayTodo {
                    number: 2,
                    text: "renew the passport".to_owned(),
                    count: 1,
                    asked: false,
                },
            ],
            done: vec!["file the taxes".to_owned()],
            not_done: vec![DayUnsettled {
                step: "head post".to_owned(),
                reason: "the guild is not known".to_owned(),
            }],
        }
    }

    #[test]
    fn the_list_reads_the_day_the_thread_the_rows_the_done_and_the_not_done() {
        assert_eq!(
            shown(&answer()),
            [
                "Day: Fri 2026-12-18",
                "thread: 123456789",
                "1. call the landlord (day 6, asked)",
                "2. renew the passport (day 1)",
                "Done today:",
                "  file the taxes",
                "Not done: head post: the guild is not known",
            ]
        );
    }

    #[test]
    fn a_thread_whose_post_was_deleted_is_said_to_be_none() {
        let mut gone = answer();
        gone.thread = None;
        gone.thread_gone = true;
        assert_eq!(shown(&gone)[1], "Thread: none, the day's post was deleted");
    }

    #[test]
    fn utc_follows_the_day_only_on_the_fallback() {
        let mut fallback = answer();
        fallback.fallback = true;
        fallback.thread = None;
        fallback.todos.clear();
        fallback.done.clear();
        fallback.not_done.clear();
        assert_eq!(
            shown(&fallback),
            ["Day: Fri 2026-12-18 UTC", "no open to-dos"]
        );
    }

    #[test]
    fn a_change_is_read_into_its_form() {
        let said = |line: &str| -> Result<Form, String> {
            let words: Vec<String> = line.split(' ').map(str::to_owned).collect();
            form(&words)
        };
        assert!(said("add").is_err());
        assert!(said("done 0").is_err());
        assert!(said("done 01").is_err());
        assert!(said("done 2 3").is_err());
        assert!(said("date 2").is_err());
        assert!(said("keep 2 --from 12ab").is_err());
        assert!(said("done 2 --item 1").is_err());
        assert!(said("add Buy --item").is_err());
        assert!(matches!(
            said("done 2 --from 9876"),
            Ok(Form::Number { verb: "done", n }) if n.n == 2 && n.from.as_deref() == Some("9876")
        ));
        assert!(matches!(
            said("add Buy --item 3"),
            Ok(Form::Add(request)) if request.item == Some(3) && request.text == "Buy"
        ));
        assert!(matches!(
            said("date 2 2026-12-31"),
            Ok(Form::Date(request)) if request.n == 2 && request.date == "2026-12-31"
        ));
    }

    #[test]
    fn the_home_path_is_taken_whole() {
        let words = ["roll", "--dry-run", "--home", "/a b/c"].map(str::to_owned);
        let asked = roll(&words[1..]).expect("a roll");
        assert_eq!(asked.home.as_deref(), Some(Path::new("/a b/c")));
    }
}
