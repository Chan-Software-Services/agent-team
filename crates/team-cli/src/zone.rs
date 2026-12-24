use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use team_api::client::{Client, ClientError};
use team_api::wire::{ZonePush, ZoneSetRequest};
use team_clock::Clock;
use team_model::error::{Error, FileAction, PlatformReason, Reason};
use team_model::registry::python_json;
use team_model::zone::{Daniel, Shown};
use team_platform::Platform;

use crate::{Out, ask};

const USAGE: &str = "usage: team zone [--name | --json]\n       team zone set <zone> [--machine <name>] [--from <message id>]";

pub const HELP: &str = r#"Forms:
team zone           three lines: "Daniel's zone: <zone> (<source>)", "now: <ddd YYYY-MM-DD HH:MM> <zone> = <HH:MM> UTC", and "machines: <name> <zone>, ..." or "machines: none named"
team zone --name    the zone's name alone, one line (the form scripts read, daniel_zone in bin/lib/team.sh)
team zone --json    one JSON object: zone, source, now ("<ddd YYYY-MM-DD HH:MM>" in the zone), offset ("+HH:MM", the zone's now), day ("YYYY-MM-DD" in the zone) and machines (machine name to its intended zone, {} when none)
team zone set <zone> [--machine <name>] [--from <message id>]
                    sets Daniel's zone through teamd: it writes zone.json whole and keeps its machines, drops
                    assistant/digest.json's zone, commits "chore: Daniel's zone <zone>" and pushes, then prints
                    "Daniel's zone: <old> -> <new>; now <ddd HH:MM> <new>" (with "the day is now <date>" when the
                    date moved); it logs no ledger event
team zone set <zone> --machine <name>
                    sets that machine's intended zone alone, leaving Daniel's zone and the digest as they are, and
                    commits "chore: <name>'s intended zone <zone>"; with no zone.json yet it writes nothing and exits 1
                    ("zone.json does not exist yet, so Daniel's zone is not set: run team zone set <zone> first")

Daniel's zone is the one time zone every time shown to Daniel is in (sops/zone.md). It is zone.json at the
team home's root, {"zone": "<IANA name>", "machines": {"<machine>": "<IANA name>"}}; machines is optional.
A name is letters, digits, _, -, + and / only and one the zone database the binary bundles knows, as
Asia/Taipei: an offset such as +08:00 and a short name such as Taipei are refused.
The source is zone.json; with no zone.json, assistant/digest.json's zone when it has one (the bridge, source
assistant/digest.json), else UTC (source default), which a time shown to Daniel then marks with no label.
A file that exists and breaks a rule is exit 1 and one line on stderr, "team zone: <file>: <field>: <why>",
never UTC: the zone.json's, or with no zone.json the digest's zone.
Who may set it: Daniel at their own command line, and the assistant on Daniel's own message, which it names with
--from: teamd reads that message back and takes it only when it is Daniel's, unedited, in #assistant or a thread
under it, and sent at most 24 hours before; the assistant with no --from is refused. A work session is refused
("a <role> session keeps no zone: that is the coordinator's; send it your message"), as are the coordinator and any
session but the assistant's. A machine that is fenced or no longer holds the lease is refused as a post is, with the
fence's words. A zone the database does not know is refused with nothing written. A set whose commit or push fails
keeps the file and says so in one line on stderr; the next checkpoint pushes it.
Exit 0 done, 1 a file broke a rule, could not be read or a set was refused, 2 a malformed command line, 75 teamd
did not answer."#;

enum Form {
    Lines,
    Name,
    Json,
    Set(ZoneSetRequest),
}

fn set(words: &[String]) -> Result<Form, String> {
    let mut zone = None;
    let mut machine = None;
    let mut from = None;
    let mut words = words.iter();
    while let Some(word) = words.next() {
        match word.as_str() {
            "--machine" | "--from" => {
                let slot = if word == "--machine" {
                    &mut machine
                } else {
                    &mut from
                };
                if slot.is_some() {
                    return Err(format!("{word} is given once"));
                }
                let value = words
                    .next()
                    .ok_or_else(|| format!("{word} takes a value"))?;
                *slot = Some(if word == "--from" {
                    ask::discord_id(value)?
                } else {
                    value.clone()
                });
            }
            _ if word.starts_with('-') => return Err(format!("unknown option '{word}'")),
            _ if zone.is_none() => zone = Some(word.clone()),
            _ => return Err(format!("unexpected word '{word}'")),
        }
    }
    zone.map(|zone| {
        Form::Set(ZoneSetRequest {
            zone,
            machine,
            from,
        })
    })
    .ok_or_else(|| "set takes the zone to set".to_owned())
}

fn form(words: &[String]) -> Result<Form, String> {
    match words {
        [] => Ok(Form::Lines),
        [word, rest @ ..] if word == "set" => set(rest),
        [word] if word == "--name" => Ok(Form::Name),
        [word] if word == "--json" => Ok(Form::Json),
        [word, ..] if word.starts_with('-') => Err(format!("unknown option '{word}'")),
        [word, ..] => Err(format!("unknown command '{word}'")),
    }
}

fn strerror(cause: &str) -> String {
    cause
        .rsplit_once(" (os error ")
        .map_or(cause, |(words, _)| words)
        .to_owned()
}

pub(crate) fn shown(platform: &dyn Platform) -> Shown {
    team_clock::zone::shown(&|name: &str| file(platform, name))
}

fn file(platform: &dyn Platform, name: &str) -> Result<Option<String>, String> {
    let home = platform.team_home().map_err(|error| error.to_string())?;
    file_in(platform, &home, name)
}

pub(crate) fn file_in(
    platform: &dyn Platform,
    home: &Path,
    name: &str,
) -> Result<Option<String>, String> {
    let path = home.join(name);
    match platform.read(&path) {
        Ok(Some(bytes)) => String::from_utf8(bytes)
            .map(Some)
            .map_err(|_| "it is not UTF-8".to_owned()),
        Ok(None) => Ok(None),
        Err(error) => {
            if let Reason::Platform(PlatformReason::PathUnavailable { cause, .. }) = &error.reason {
                Err(strerror(cause))
            } else {
                Err(error.to_string())
            }
        }
    }
}

fn refuse(error: &Error, out: &mut Out<'_>) -> u8 {
    for line in error.to_string().lines() {
        let _ignored = writeln!(out.stderr, "team zone: {line}");
    }
    error.exit_code()
}

fn setting(platform: &dyn Platform, request: &ZoneSetRequest, out: &mut Out<'_>) -> u8 {
    let answered = platform
        .team_home()
        .map_err(ClientError::from)
        .and_then(|home| Client::connect(&platform.runtime_dir(), &home))
        .and_then(|client| client.zone_set(request));
    let answer = match answered {
        Ok(answer) => answer,
        Err(error) => {
            for line in error.to_string().lines() {
                let _ignored = writeln!(out.stderr, "team zone set: {line}");
            }
            return error.exit_code();
        }
    };
    let said: String = answer
        .lines
        .iter()
        .map(|line| format!("{line}\n"))
        .collect();
    if let Err(error) = out.stdout.write_all(said.as_bytes()) {
        let _ignored = writeln!(out.stderr, "team zone set: {error}");
        return 1;
    }
    push(platform, &answer.push, out);
    0
}

fn push(platform: &dyn Platform, due: &ZonePush, out: &mut Out<'_>) {
    let Ok(home) = platform.team_home() else {
        return;
    };
    let ran = Command::new(ask::lib().join("records-push"))
        .arg("the zone")
        .arg("commits and pushes no zone")
        .arg(&due.message)
        .args(&due.paths)
        .env("TEAM_HOME", home)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .output();
    match ran {
        Ok(output) => {
            let _ignored = out.stderr.write_all(&output.stderr);
        }
        Err(error) => {
            let _ignored = writeln!(
                out.stderr,
                "team zone set: the zone is not on origin yet (bin/lib/records-push could not run: {error}); the next checkpoint pushes it"
            );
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
            let _ignored = writeln!(out.stderr, "team zone: {message}\n{USAGE}");
            return 2;
        }
    };
    let platform = match platform() {
        Ok(platform) => platform,
        Err(error) => return refuse(&error, out),
    };
    if let Form::Set(request) = &form {
        return setting(platform.as_ref(), request, out);
    }
    let read = |name: &str| file(platform.as_ref(), name);
    let daniel: Daniel = match team_clock::zone::daniel(&read) {
        Ok(daniel) => daniel,
        Err(problem) => {
            let _ignored = writeln!(out.stderr, "team zone: {problem}");
            return 1;
        }
    };
    let now = clock.now();
    let said = match form {
        Form::Name => format!("{}\n", daniel.shown.name()),
        Form::Json => format!("{}\n", python_json(&daniel.json(now), false)),
        Form::Set(_) => String::new(),
        Form::Lines => daniel
            .lines(now)
            .iter()
            .map(|line| format!("{line}\n"))
            .collect(),
    };
    match out.stdout.write_all(said.as_bytes()) {
        Ok(()) => 0,
        Err(error) => refuse(
            &Error::from(PlatformReason::PathUnavailable {
                action: FileAction::Append,
                path: PathBuf::from("/dev/stdout"),
                cause: error.to_string(),
            }),
            out,
        ),
    }
}
