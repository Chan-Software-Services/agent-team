use std::ffi::OsString;
use std::path::PathBuf;

use team_clock::Clock;
use team_model::error::{Error, FileAction, PlatformReason, Reason};
use team_model::registry::python_json;
use team_model::zone::Daniel;
use team_platform::Platform;

use crate::Out;

const USAGE: &str = "usage: team zone [--name | --json]";

pub const HELP: &str = r#"Forms:
team zone           three lines: "Daniel's zone: <zone> (<source>)", "now: <ddd YYYY-MM-DD HH:MM> <zone> = <HH:MM> UTC", and "machines: <name> <zone>, ..." or "machines: none named"
team zone --name    the zone's name alone, one line (the form scripts read, daniel_zone in bin/lib/team.sh)
team zone --json    one JSON object: zone, source, now ("<ddd YYYY-MM-DD HH:MM>" in the zone), offset ("+HH:MM", the zone's now), day ("YYYY-MM-DD" in the zone) and machines (machine name to its intended zone, {} when none)

Daniel's zone is the one time zone every time shown to Daniel is in (sops/zone.md). It is zone.json at the
team home's root, {"zone": "<IANA name>", "machines": {"<machine>": "<IANA name>"}}; machines is optional.
A name is letters, digits, _, -, + and / only and one the zone database the binary bundles knows, as
Asia/Taipei: an offset such as +08:00 and a short name such as Taipei are refused.
The source is zone.json; with no zone.json, assistant/digest.json's zone when it has one (the bridge, source
assistant/digest.json), else UTC (source default), which a time shown to Daniel then marks with no label.
A file that exists and breaks a rule is exit 1 and one line on stderr, "team zone: <file>: <field>: <why>",
never UTC: the zone.json's, or with no zone.json the digest's zone.
Exit 0 done, 1 a file broke a rule or could not be read, 2 a malformed command line."#;

enum Form {
    Lines,
    Name,
    Json,
}

fn form(words: &[String]) -> Result<Form, String> {
    match words {
        [] => Ok(Form::Lines),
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

fn file(platform: &dyn Platform, name: &str) -> Result<Option<String>, String> {
    let path = platform
        .team_home()
        .map_err(|error| error.to_string())?
        .join(name);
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
