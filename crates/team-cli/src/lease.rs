use std::fmt::Write as _;
use std::fs::{File, OpenOptions};
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use team_api::client::{Client, ClientError};
use team_api::wire::{
    LeaseAccept, LeaseAnchorRequest, LeaseAnswer, LeaseOutcome, LeaseReleaseRequest, LeaseStatus,
    LeaseSteal, LeaseTakeRequest,
};
use team_model::error::{
    Class, Error, FileAction, LeaseReason, PlatformReason, Reason, TeamdReason,
};
use team_model::lease::{FENCE, LocalRecords, OFFLINE, PROBE, RECORD, Time};
use team_platform::Platform;

const DEFAULT_TTY: &str = "/dev/tty";
const GITHUB_UNCONFIRMED: &str = "UNCONFIRMED: GitHub is unreachable; this is the last known lease";
const LOGIN_UNCONFIRMED: &str =
    "UNCONFIRMED: the records login was refused; this is the last known lease";
const TEAMD_UNCONFIRMED: &str = "UNCONFIRMED: teamd does not answer; this is the last known lease";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Env {
    pub assistant: bool,
    pub tty: PathBuf,
}

impl Env {
    #[must_use]
    pub fn from_process() -> Self {
        Self {
            assistant: std::env::var_os("AGENT_TEAM_ROLE").is_some_and(|role| role == "assistant"),
            tty: std::env::var_os("TEAM_LEASE_TTY")
                .filter(|tty| cfg!(debug_assertions) && !tty.is_empty())
                .map_or_else(|| PathBuf::from(DEFAULT_TTY), PathBuf::from),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Verb {
    Status { json: bool },
    Check,
    Take { steal: bool, accept_ledger: bool },
    Renew,
    Release { commit: Option<String> },
    Anchor { commit: String },
}

impl Verb {
    fn name(&self) -> &'static str {
        match self {
            Verb::Status { .. } => "status",
            Verb::Check => "check",
            Verb::Take { .. } => "take",
            Verb::Renew => "renew",
            Verb::Release { .. } => "release",
            Verb::Anchor { .. } => "anchor",
        }
    }
}

pub struct Out<'a> {
    pub stdout: &'a mut dyn Write,
    pub stderr: &'a mut dyn Write,
}

impl Out<'_> {
    fn print(&mut self, text: &str) -> Result<(), Error> {
        self.stdout
            .write_all(text.as_bytes())
            .map_err(|error| written(Path::new("/dev/stdout"), &error))
    }

    fn warn(&mut self, text: &str) -> Result<(), Error> {
        self.stderr
            .write_all(text.as_bytes())
            .map_err(|error| written(Path::new("/dev/stderr"), &error))
    }
}

pub fn refusal(verb: &Verb, env: &Env) -> Option<Error> {
    let acts = matches!(verb, Verb::Take { .. } | Verb::Renew | Verb::Release { .. });
    (env.assistant && acts).then(|| {
        Error::from(LeaseReason::AssistantRefused(format!(
            "runs no team lease {}",
            verb.name()
        )))
    })
}

pub fn run(
    platform: &dyn Platform,
    env: &Env,
    verb: Verb,
    out: &mut Out,
) -> Result<(), ClientError> {
    let home = platform.team_home()?;
    let connected = Client::connect(&platform.runtime_dir(), &home);
    if let Verb::Status { json } = verb {
        return status(platform, connected, json, out);
    }
    let client = connected?;
    match verb {
        Verb::Status { .. } => Ok(()),
        Verb::Check => Ok(out.print(&(client.lease_check()?.line + "\n"))?),
        Verb::Take {
            steal,
            accept_ledger,
        } => take(&client, env, steal, accept_ledger, out),
        Verb::Renew => answered(&client.lease_renew()?, out),
        Verb::Release { commit } => {
            answered(&client.lease_release(&LeaseReleaseRequest { commit })?, out)
        }
        Verb::Anchor { commit } => {
            answered(&client.lease_anchor(&LeaseAnchorRequest { commit })?, out)
        }
    }
}

fn status(
    platform: &dyn Platform,
    connected: Result<Client, ClientError>,
    json: bool,
    out: &mut Out,
) -> Result<(), ClientError> {
    let answer = connected.and_then(|client| client.lease_status());
    match answer {
        Ok(answer) => {
            let marker = answer.unconfirmed.as_ref().map(|error| {
                if error.reason == "records_login_refused" {
                    LOGIN_UNCONFIRMED
                } else {
                    GITHUB_UNCONFIRMED
                }
            });
            let unconfirmed = answer.unconfirmed.map(|error| ClientError::Answered {
                class: error.class.into(),
                reason: error.reason,
                message: error.message,
            });
            shown(&answer.lease, json, marker, out)?;
            unconfirmed.map_or(Ok(()), Err)
        }
        Err(error) if unanswered(&error) => {
            let lease =
                LeaseStatus::of(&local_records(platform)?.last_known(&platform.machine()?, now()));
            shown(&lease, json, Some(TEAMD_UNCONFIRMED), out)?;
            Err(ClientError::local(LeaseReason::LeaseUnconfirmed(
                error.to_string(),
            )))
        }
        Err(error) => Err(error),
    }
}

fn unanswered(error: &ClientError) -> bool {
    matches!(
        error.as_local(),
        Some(Error {
            class: Class::Unavailable,
            reason: Reason::Teamd(
                TeamdReason::TeamdNotRunning(..)
                    | TeamdReason::TeamdUnreachable { .. }
                    | TeamdReason::TeamdServesOtherHome { .. }
            ),
        })
    )
}

fn shown(
    lease: &LeaseStatus,
    json: bool,
    marker: Option<&str>,
    out: &mut Out,
) -> Result<(), Error> {
    if json {
        return out.print(&pretty(lease)?);
    }
    let mut text = String::new();
    if let Some(marker) = marker {
        let _infallible = writeln!(text, "{marker}");
    }
    text.push_str(&lines(lease)?);
    out.print(&text)
}

pub fn pretty(lease: &LeaseStatus) -> Result<String, Error> {
    serde_json::to_string_pretty(lease)
        .map(|text| text + "\n")
        .map_err(|error| Error::from(TeamdReason::AnswerNotSerialized(error.to_string())))
}

pub fn lines(lease: &LeaseStatus) -> Result<String, Error> {
    let value = serde_json::to_value(lease)
        .map_err(|error| Error::from(TeamdReason::AnswerNotSerialized(error.to_string())))?;
    let mut text = String::new();
    if let serde_json::Value::Object(fields) = value {
        for (key, value) in fields {
            let shown = match value {
                serde_json::Value::Null => "none".to_owned(),
                serde_json::Value::String(text) => text,
                other @ (serde_json::Value::Bool(_)
                | serde_json::Value::Number(_)
                | serde_json::Value::Array(_)
                | serde_json::Value::Object(_)) => other.to_string(),
            };
            let _infallible = writeln!(text, "{key}: {shown}");
        }
    }
    Ok(text)
}

fn local_records(platform: &dyn Platform) -> Result<LocalRecords, Error> {
    let directory = platform.state_dir();
    let now = now();
    let stamped = |name: &str| -> Result<Option<(Vec<u8>, Time)>, Error> {
        let path = directory.join(name);
        Ok(platform
            .read(&path)?
            .map(|bytes| (bytes, modified(&path).unwrap_or(now))))
    };
    Ok(LocalRecords {
        record: platform.read(&directory.join(RECORD))?,
        probe: platform.read(&directory.join(PROBE))?,
        fenced: stamped(FENCE)?,
        offline: stamped(OFFLINE)?,
    })
}

pub(crate) fn now() -> Time {
    seconds(SystemTime::now()).map_or_else(|| Time::from_seconds(0), Time::from_seconds)
}

pub(crate) fn modified(path: &Path) -> Option<Time> {
    seconds(std::fs::metadata(path).ok()?.modified().ok()?).map(Time::from_seconds)
}

fn seconds(at: SystemTime) -> Option<i64> {
    i64::try_from(at.duration_since(UNIX_EPOCH).ok()?.as_secs()).ok()
}

fn take(
    client: &Client,
    env: &Env,
    steal: bool,
    accept_ledger: bool,
    out: &mut Out,
) -> Result<(), ClientError> {
    let mut request = LeaseTakeRequest {
        steal: steal.then(LeaseSteal::default),
        accept_ledger: accept_ledger.then(LeaseAccept::default),
    };
    let mut counted = None;
    loop {
        let answer = client.lease_take(&request)?;
        if answer.outcome != LeaseOutcome::Ask {
            return answered(&answer, out);
        }
        let unreadable = |problem: String| {
            ClientError::local(TeamdReason::TeamdAnswerUnreadable {
                socket: client.socket().to_owned(),
                problem,
            })
        };
        let asked_again = || unreadable(format!("teamd asked again: {}", answer.text));
        match (
            &answer.holder,
            answer.lines,
            &mut request.steal,
            &mut request.accept_ledger,
        ) {
            (Some(holder), _, Some(steal), _) => {
                if steal.shown.as_ref() == Some(holder) {
                    return Err(asked_again());
                }
                steal.holder = Some(ask(&env.tty, &answer.text, LeaseReason::StealNoTerminal)?);
                steal.shown = Some(holder.clone());
            }
            (_, Some(lines), _, Some(accept)) => {
                if counted == Some(lines) {
                    return Err(asked_again());
                }
                accept.lines = Some(ask(&env.tty, &answer.text, LeaseReason::AcceptNoTerminal)?);
                counted = Some(lines);
            }
            _ => {
                let unnamed = match (steal, accept_ledger) {
                    (true, true) => "holder or line count",
                    (_, false) => "holder",
                    (false, true) => "line count",
                };
                return Err(unreadable(format!(
                    "its ask names no {unnamed}, as a teamd of another build's may not: {}",
                    answer.text
                )));
            }
        }
    }
}

pub fn ask(tty: &Path, prompt: &str, terminal: fn(String) -> LeaseReason) -> Result<String, Error> {
    let no_terminal = || Error::from(terminal(tty.display().to_string()));
    let reading = File::open(tty).map_err(|_| no_terminal())?;
    OpenOptions::new()
        .append(true)
        .open(tty)
        .and_then(|mut writing| writing.write_all(prompt.as_bytes()))
        .map_err(|_| no_terminal())?;
    let mut typed = String::new();
    let _read = BufReader::new(reading).read_line(&mut typed);
    if typed.ends_with('\n') {
        typed.pop();
    }
    Ok(typed)
}

fn answered(answer: &LeaseAnswer, out: &mut Out) -> Result<(), ClientError> {
    for warning in &answer.warnings {
        out.warn(&format!("{warning}\n"))?;
    }
    out.print(&format!("{}\n", answer.text))?;
    Ok(())
}

fn written(path: &Path, error: &std::io::Error) -> Error {
    Error::from(PlatformReason::PathUnavailable {
        action: FileAction::Append,
        path: path.to_path_buf(),
        cause: error.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use team_api::wire::{LeaseAnchor, LeaseState};

    use super::*;

    fn lease() -> LeaseStatus {
        LeaseStatus {
            holder: Some("mac".to_owned()),
            epoch: 5,
            state: LeaseState::Held,
            taken_at: Some("2026-12-04T10:00:00Z".to_owned()),
            renewed_at: Some("2026-12-04T11:00:00Z".to_owned()),
            ttl_minutes: 60,
            stolen_from: None,
            anchor: Some(LeaseAnchor {
                lines: 3,
                head: "ab12".to_owned(),
            }),
            stale: false,
            age_minutes: Some(5),
            unchanged_minutes: Some(4),
            mine: false,
            lost: false,
            fenced: None,
            offline_since: None,
            confirmed: true,
            fenced_now: None,
        }
    }

    fn env(assistant: bool, tty: &Path) -> Env {
        Env {
            assistant,
            tty: tty.to_path_buf(),
        }
    }

    #[test]
    fn lines_print_each_field_with_none_for_null_as_team_lease_does() {
        assert_eq!(
            lines(&lease()).expect("lines"),
            "\
holder: mac
epoch: 5
state: held
taken_at: 2026-12-04T10:00:00Z
renewed_at: 2026-12-04T11:00:00Z
ttl_minutes: 60
stolen_from: none
anchor: {\"lines\":3,\"head\":\"ab12\"}
stale: false
age_minutes: 5
unchanged_minutes: 4
mine: false
lost: false
fenced: none
offline_since: none
confirmed: true
fenced_now: none
"
        );
    }

    #[test]
    fn json_is_one_pretty_object_in_the_fields_order() {
        let text = pretty(&lease()).expect("json");
        assert!(
            text.starts_with("{\n  \"holder\": \"mac\",\n  \"epoch\": 5,\n"),
            "{text}"
        );
        assert!(
            text.ends_with("  \"confirmed\": true,\n  \"fenced_now\": null\n}\n"),
            "{text}"
        );
        assert_eq!(
            serde_json::from_str::<LeaseStatus>(&text).expect("a lease"),
            lease()
        );
    }

    #[test]
    fn the_assistant_is_refused_take_renew_and_release_only() {
        let tty = Path::new("/dev/null");
        for verb in [
            Verb::Take {
                steal: false,
                accept_ledger: false,
            },
            Verb::Renew,
            Verb::Release { commit: None },
        ] {
            let error = refusal(&verb, &env(true, tty)).expect("refused");
            assert_eq!(
                (error.class, error.to_string()),
                (
                    Class::Refused,
                    format!(
                        "an assistant session runs no team lease {}: that is the coordinator's; send it your message",
                        verb.name()
                    )
                )
            );
            assert_eq!(refusal(&verb, &env(false, tty)), None);
        }
        for verb in [
            Verb::Status { json: false },
            Verb::Check,
            Verb::Anchor {
                commit: "c".to_owned(),
            },
        ] {
            assert_eq!(refusal(&verb, &env(true, tty)), None);
        }
    }

    #[test]
    fn ask_appends_the_prompt_and_reads_the_first_line() {
        let dir = tempfile::tempdir().expect("tempdir");
        let tty = dir.path().join("tty");
        std::fs::write(&tty, "mac\nother\n").expect("tty");
        assert_eq!(
            ask(&tty, "Type: ", LeaseReason::StealNoTerminal).expect("typed"),
            "mac"
        );
        assert_eq!(
            std::fs::read_to_string(&tty).expect("tty"),
            "mac\nother\nType: "
        );
        let empty = dir.path().join("empty");
        std::fs::write(&empty, "").expect("tty");
        assert_eq!(
            ask(&empty, "Type: ", LeaseReason::StealNoTerminal).expect("typed"),
            "Type: "
        );
    }

    #[test]
    fn ask_without_a_terminal_refuses_naming_it() {
        let missing = Path::new("/nonexistent/tty");
        for (terminal, words) in [
            (
                LeaseReason::StealNoTerminal as fn(String) -> LeaseReason,
                "no terminal to confirm the steal on (/nonexistent/tty); steal only from your own terminal",
            ),
            (
                LeaseReason::AcceptNoTerminal,
                "no terminal to confirm the ledger on (/nonexistent/tty); accept it only from your own terminal",
            ),
        ] {
            let error = ask(missing, "Type: ", terminal).expect_err("refused");
            assert_eq!(
                (error.class, error.to_string()),
                (Class::Refused, words.to_owned())
            );
        }
    }
}
