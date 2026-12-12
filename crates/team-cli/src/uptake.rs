use std::fmt::Write;

use team_api::client::{Client, ClientError};
use team_api::wire::{UptakeAnswer, UptakeArm, UptakeGroup, UptakePeriod, UptakeQuery};
use team_platform::Platform;

use crate::status::json_line;

pub const NOTE: &str = "query calls exclude codegraph sync, status, init and index";

const HEADER: &[&str] = &[
    "role",
    "period",
    "arm",
    "sessions",
    "read",
    "missing",
    "using",
    "share",
    "calls",
    "mcp",
    "cli",
    "calls_per_session",
    "calls_per_using",
    "first",
    "after_search",
    "searches_per_session",
    "reads_per_session",
    "end_context",
    "subagent_calls",
];

pub fn time(text: &str) -> Result<String, String> {
    let stamp: jiff::Timestamp = text
        .parse()
        .map_err(|error| format!("not an RFC 3339 time with an offset: {error}"))?;
    if stamp.subsec_nanosecond() != 0 {
        return Err("not in whole seconds".to_owned());
    }
    Ok(stamp.strftime("%Y-%m-%dT%H:%M:%SZ").to_string())
}

pub fn run(
    platform: &dyn Platform,
    query: &UptakeQuery,
    json: bool,
) -> Result<String, ClientError> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.uptake(query)?;
    if json {
        return json_line(&client, &answer);
    }
    Ok(lines(&answer, query.split.is_some()))
}

#[must_use]
pub fn lines(answer: &UptakeAnswer, split: bool) -> String {
    let mut rows = vec![HEADER.iter().map(|word| (*word).to_owned()).collect()];
    rows.extend(answer.groups.iter().map(row));
    let mut text = table(&rows);
    let rule = &answer.stop_rule;
    let period = if split { "after" } else { "in all" };
    let _infallible = match &rule.share {
        Some(share) => writeln!(
            text,
            "stop rule: {share}% of {} sessions {period} used CodeGraph: {}",
            rule.read,
            if rule.under_a_third {
                "under a third"
            } else {
                "at or over a third"
            }
        ),
        None => writeln!(
            text,
            "stop rule: no share, as {} sessions {period} were read",
            rule.read
        ),
    };
    let _infallible = writeln!(text, "{NOTE}");
    text
}

fn table(rows: &[Vec<String>]) -> String {
    let widths: Vec<usize> = (0..HEADER.len())
        .map(|column| {
            rows.iter()
                .map(|row| row[column].chars().count())
                .max()
                .unwrap_or_default()
        })
        .collect();
    let mut text = String::new();
    for row in rows {
        let mut line = String::new();
        for (cell, width) in row.iter().zip(&widths) {
            let _infallible = write!(line, "{cell:width$}  ");
        }
        let _infallible = writeln!(text, "{}", line.trim_end());
    }
    text
}

fn or_dash(value: Option<&String>) -> String {
    value.map_or_else(|| "-".to_owned(), Clone::clone)
}

fn row(group: &UptakeGroup) -> Vec<String> {
    vec![
        group.role.clone(),
        period(group.period).to_owned(),
        arm(group.arm).to_owned(),
        group.sessions.to_string(),
        group.read.to_string(),
        group.missing.to_string(),
        group.using.to_string(),
        group
            .share
            .as_ref()
            .map_or_else(|| "-".to_owned(), |share| format!("{share}%")),
        group.calls.to_string(),
        group.mcp.to_string(),
        group.cli.to_string(),
        or_dash(group.calls_per_session.as_ref()),
        or_dash(group.calls_per_using.as_ref()),
        group.first.as_ref().map_or_else(
            || "-".to_owned(),
            |first| format!("{}/{}/{}", first.median, first.min, first.max),
        ),
        group.after_search.to_string(),
        or_dash(group.searches_per_session.as_ref()),
        or_dash(group.reads_per_session.as_ref()),
        group
            .end_context
            .map_or_else(|| "-".to_owned(), |context| context.to_string()),
        group.subagent_calls.to_string(),
    ]
}

fn period(period: UptakePeriod) -> &'static str {
    match period {
        UptakePeriod::Before => "before",
        UptakePeriod::After => "after",
        UptakePeriod::All => "all",
    }
}

fn arm(arm: UptakeArm) -> &'static str {
    match arm {
        UptakeArm::Without => "-",
        UptakeArm::Codegraph => "codegraph",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_time_is_sent_in_utc_whole_seconds() {
        assert_eq!(
            time("2026-11-14T01:18:18+01:00"),
            Ok("2026-11-14T00:18:18Z".to_owned())
        );
        assert_eq!(
            time("2026-12-01T00:00:00Z"),
            Ok("2026-12-01T00:00:00Z".to_owned())
        );
        assert_eq!(
            time("2026-12-01T00:00:00.5Z"),
            Err("not in whole seconds".to_owned())
        );
        assert!(time("2026-12-01T00:00:00").is_err());
        assert!(time("yesterday").is_err());
    }
}
