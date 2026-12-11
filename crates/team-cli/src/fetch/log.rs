use std::collections::BTreeMap;
use std::fmt;

use fetch_sites::pins::YT_DLP;
use jiff::tz::TimeZone;
use serde::{Deserialize, Serialize};
use team_clock::Timestamp;
use team_fetch::failure::Failure;
use team_fetch::link::Link;
use team_fetch::record::Fetched;
use team_model::error::Error;
use team_model::ids::Ts;
use team_platform::Platform;

use super::kept::log_file;

#[derive(Debug, Serialize, Deserialize)]
pub(super) struct Entry {
    fetched_at: Ts,
    kind: String,
    host: String,
    way: Option<String>,
    result: String,
    milliseconds: u64,
    yt_dlp: String,
}

impl Entry {
    pub(super) fn new(
        fetched_at: &Ts,
        link: &Link,
        fetched: &Result<Fetched, Failure>,
        milliseconds: u64,
    ) -> Self {
        let result = match fetched {
            Ok(fetched) if fetched.missing.is_empty() && !fetched.text.was_cut() => "whole",
            Ok(_) => "partial",
            Err(failure) => failure.name(),
        };
        Self {
            fetched_at: fetched_at.clone(),
            kind: link.kind().as_str().to_owned(),
            host: link.host().as_str().to_owned(),
            way: fetched
                .as_ref()
                .ok()
                .map(|fetched| fetched.source.to_owned()),
            result: result.to_owned(),
            milliseconds,
            yt_dlp: YT_DLP.version.to_owned(),
        }
    }

    pub(super) fn not_kept(&mut self) {
        self.way = None;
        "not_kept".clone_into(&mut self.result);
    }

    fn week(&self) -> Option<String> {
        let at: Timestamp = self.fetched_at.as_str().parse().ok()?;
        let week = at.to_zoned_datetime(TimeZone::UTC).iso_week_date();
        Some(format!("{}-W{:02}", week.year(), week.week()))
    }
}

#[derive(Debug, Default, Serialize)]
pub(super) struct Stats {
    weeks: Vec<Week>,
    unread_lines: usize,
}

#[derive(Debug, Default, Serialize)]
struct Week {
    week: String,
    kind: String,
    fetches: usize,
    fetched: usize,
    ways: BTreeMap<String, usize>,
    failures: BTreeMap<String, usize>,
}

pub(super) fn stats(platform: &dyn Platform) -> Result<Stats, Error> {
    let log = platform.read(&log_file(platform))?.unwrap_or_default();
    let mut weeks: BTreeMap<(String, String), Week> = BTreeMap::new();
    let mut unread_lines = 0;
    for line in log
        .split(|byte| *byte == b'\n')
        .filter(|line| !line.is_empty())
    {
        let read = serde_json::from_slice::<Entry>(line)
            .ok()
            .and_then(|entry| Some((entry.week()?, entry)));
        let Some((week, entry)) = read else {
            unread_lines += 1;
            continue;
        };
        let counted = weeks
            .entry((week.clone(), entry.kind.clone()))
            .or_insert_with(|| Week {
                week,
                kind: entry.kind,
                ..Week::default()
            });
        counted.fetches += 1;
        let count = if let Some(way) = entry.way {
            counted.fetched += 1;
            counted.ways.entry(way)
        } else {
            counted.failures.entry(entry.result)
        };
        *count.or_default() += 1;
    }
    Ok(Stats {
        weeks: weeks.into_values().collect(),
        unread_lines,
    })
}

impl fmt::Display for Stats {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.weeks.is_empty() && self.unread_lines == 0 {
            writeln!(formatter, "no fetch is logged yet")?;
        }
        for week in &self.weeks {
            write!(
                formatter,
                "{} {}: {} of {} fetched",
                week.week, week.kind, week.fetched, week.fetches
            )?;
            if !week.ways.is_empty() {
                write!(formatter, " ({})", listed(&week.ways))?;
            }
            if !week.failures.is_empty() {
                let failed = week.fetches - week.fetched;
                write!(formatter, ", {failed} not ({})", listed(&week.failures))?;
            }
            writeln!(formatter)?;
        }
        match self.unread_lines {
            0 => Ok(()),
            1 => writeln!(formatter, "1 line of the log could not be read"),
            many => writeln!(formatter, "{many} lines of the log could not be read"),
        }
    }
}

fn listed(counts: &BTreeMap<String, usize>) -> String {
    let counts: Vec<String> = counts
        .iter()
        .map(|(name, count)| format!("{name} {count}"))
        .collect();
    counts.join(", ")
}
