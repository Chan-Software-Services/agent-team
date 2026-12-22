use std::io::Write;

use team_api::client::{Client, ClientError};
use team_api::wire::{UptimeCheckShown, UptimeRunAnswer, UptimeStatusAnswer};
use team_model::error::TeamdReason;
use team_model::lease::Time;
use team_model::zone::Shown;
use team_platform::Platform;

use crate::ask::after;

fn json_line<T: serde::Serialize>(answer: &T) -> Result<String, ClientError> {
    serde_json::to_string(answer)
        .map(|json| json + "\n")
        .map_err(|error| ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string())))
}

pub fn status(platform: &dyn Platform, json: bool) -> Result<String, ClientError> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.uptime_status()?;
    if json {
        return json_line(&answer);
    }
    Ok(shown(&answer, &crate::zone::shown(platform)))
}

#[must_use]
pub fn shown(answer: &UptimeStatusAnswer, zone: &Shown) -> String {
    let clock = |at: &str| Time::parse(at).map_or_else(|| at.to_owned(), |time| time.clock(zone));
    answer
        .checks
        .iter()
        .map(|check| check_line(check, &clock))
        .collect()
}

fn check_line(check: &UptimeCheckShown, clock: &dyn Fn(&str) -> String) -> String {
    let Some(checked) = &check.checked else {
        return format!(
            "{}/{} not checked yet ({})\n",
            check.project, check.name, check.url
        );
    };
    let failing = if check.state == "up" {
        String::new()
    } else {
        let since = check
            .alert
            .as_ref()
            .and_then(|alert| alert.since.as_deref())
            .or(check.since.as_deref())
            .map_or_else(String::new, |at| format!(" since {}", clock(at)));
        format!("{since}: {}", check.reason.as_deref().unwrap_or_default())
    };
    format!(
        "{}/{} {}{failing}, checked {} ({})\n",
        check.project,
        check.name,
        check.state,
        clock(checked),
        check.url
    )
}

pub fn run(platform: &dyn Platform, stderr: &mut dyn Write) -> Result<(String, u8), ClientError> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.uptime_run()?;
    after("team uptime run", answer.push.as_ref(), stderr);
    for problem in &answer.problems {
        let _ignored = writeln!(stderr, "team uptime: {problem}");
    }
    Ok((ran(&answer), u8::from(!answer.problems.is_empty())))
}

#[must_use]
pub fn ran(answer: &UptimeRunAnswer) -> String {
    answer
        .lines
        .iter()
        .map(|line| format!("{line}\n"))
        .collect()
}
