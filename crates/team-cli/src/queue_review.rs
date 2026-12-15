use std::path::Path;
use std::time::Duration;

use jiff::Timestamp;
use serde::Serialize;
use serde_json::Value;
use team_api::wire::QueueReviewed;
use team_platform::Platform;

use crate::queue_list::{self, Finding};

pub const SCHEMA: &str = "team-queue-review/1";
const QUOTA_SCHEMA: &str = "team-quota/1";
const QUOTA_LIMIT: Duration = Duration::from_secs(30);
const WEEK: i64 = 7 * 24 * 60 * 60;
pub const NEXT: &str = "run the queue-review skill";

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Last {
    pub ts: String,
    pub handoff: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Due {
    pub due: bool,
    pub since: Option<String>,
    pub basis: Option<&'static str>,
    pub reset: Option<String>,
    pub next: Option<String>,
    pub last: Option<Last>,
}

fn stamp(second: i64) -> String {
    Timestamp::from_second(second).map_or_else(|_| String::new(), |at| at.to_string())
}

#[must_use]
pub fn due(reading: Option<Timestamp>, last: Option<&QueueReviewed>, now: Timestamp) -> Due {
    let reviewed = last.and_then(|review| review.ts.parse::<Timestamp>().ok());
    let last_review = last.map(|review| Last {
        ts: review.ts.clone(),
        handoff: review.handoff.clone(),
    });
    if let Some(reading) = reading {
        let behind = now.as_second() - reading.as_second();
        let reset = reading.as_second() + behind.div_euclid(WEEK) * WEEK;
        let met = reviewed.is_some_and(|at| at.as_second() >= reset);
        return Due {
            due: !met,
            since: Some(stamp(reset)),
            basis: Some("reset"),
            reset: Some(stamp(reset)),
            next: Some(stamp(reset + WEEK)),
            last: last_review,
        };
    }
    match reviewed {
        Some(at) => {
            let from = at.as_second() + WEEK;
            Due {
                due: now.as_second() >= from,
                since: Some(stamp(from)),
                basis: Some("weekly"),
                reset: None,
                next: Some(stamp(from)),
                last: last_review,
            }
        }
        None => Due {
            due: false,
            since: None,
            basis: None,
            reset: None,
            next: None,
            last: last_review,
        },
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Review {
    pub schema: &'static str,
    pub due: Said,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Said {
    #[serde(flatten)]
    pub due: Due,
    pub says: String,
}

impl Review {
    #[must_use]
    pub fn of(due: Due) -> Self {
        Self {
            schema: SCHEMA,
            due: Said {
                says: says(&due),
                due,
            },
        }
    }
}

#[must_use]
pub fn now() -> String {
    stamp(Timestamp::now().as_second())
}

fn last_said(due: &Due) -> String {
    due.last
        .as_ref()
        .map_or_else(|| "none".to_owned(), |last| last.ts.clone())
}

#[must_use]
pub fn says(due: &Due) -> String {
    let since = due.since.clone().unwrap_or_default();
    match (due.due, due.basis) {
        (true, Some("reset")) => format!(
            "queue review due since {since} (the week's reset; last review {})",
            last_said(due)
        ),
        (true, _) => format!(
            "queue review due since {since} (no quota reading: 7 days after the last review at {})",
            last_said(due)
        ),
        (false, Some("reset")) => format!(
            "queue review not due: last review {}, the next after the reset at {}",
            last_said(due),
            due.next.clone().unwrap_or_default()
        ),
        (false, Some(_)) => format!(
            "queue review not due: last review {}, the next from {} (no quota reading)",
            last_said(due),
            due.next.clone().unwrap_or_default()
        ),
        (false, None) => "queue review not due: no quota reading and no review yet".to_owned(),
    }
}

#[must_use]
pub fn finding(due: &Due) -> Option<Finding> {
    due.due.then(|| Finding {
        task: None,
        kind: "queue-review-due".to_owned(),
        session: None,
        name: None,
        next: NEXT.to_owned(),
        text: format!("{}: {NEXT}", says(due)),
    })
}

fn reset_of(report: &Value) -> Option<Timestamp> {
    report
        .get("windows")?
        .get("seven_day")?
        .get("resets_at")?
        .as_str()?
        .parse()
        .ok()
}

#[must_use]
pub fn reading(platform: &dyn Platform, bin: &Path) -> Option<Timestamp> {
    let spec = queue_list::script(bin, "team-quota", &["status", "--json"]);
    let text = queue_list::ran(platform, spec, "team-quota status", QUOTA_LIMIT)
        .ok()?
        .ok()?;
    let report =
        queue_list::object(&text, "team-quota status --json's output", QUOTA_SCHEMA).ok()?;
    reset_of(&report)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(text: &str) -> Timestamp {
        text.parse().expect("a time")
    }

    fn review(ts: &str) -> QueueReviewed {
        QueueReviewed {
            ts: ts.to_owned(),
            handoff: None,
        }
    }

    #[test]
    fn a_passed_reset_with_no_review_is_due_since_that_reset() {
        let got = due(
            Some(at("2026-12-17T09:00:00Z")),
            None,
            at("2026-12-18T12:00:00Z"),
        );
        assert!(got.due);
        assert_eq!(got.basis, Some("reset"));
        assert_eq!(got.since.as_deref(), Some("2026-12-17T09:00:00Z"));
        assert_eq!(got.next.as_deref(), Some("2026-12-24T09:00:00Z"));
    }

    #[test]
    fn a_review_after_the_reset_is_not_due() {
        let last = review("2026-12-17T10:00:00Z");
        let got = due(
            Some(at("2026-12-17T09:00:00Z")),
            Some(&last),
            at("2026-12-18T12:00:00Z"),
        );
        assert!(!got.due);
        assert_eq!(got.reset.as_deref(), Some("2026-12-17T09:00:00Z"));
        assert_eq!(got.next.as_deref(), Some("2026-12-24T09:00:00Z"));
        assert_eq!(
            got.last.map(|last| last.ts).as_deref(),
            Some("2026-12-17T10:00:00Z")
        );
    }

    #[test]
    fn a_review_before_the_reset_is_due() {
        let last = review("2026-12-17T08:59:59Z");
        let got = due(
            Some(at("2026-12-17T09:00:00Z")),
            Some(&last),
            at("2026-12-17T09:00:01Z"),
        );
        assert!(got.due);
    }

    #[test]
    fn a_reading_three_weeks_old_gives_the_latest_reset_at_or_before_now() {
        let got = due(
            Some(at("2026-11-23T09:00:00Z")),
            None,
            at("2026-12-16T09:00:00Z"),
        );
        assert!(got.due);
        assert_eq!(got.since.as_deref(), Some("2026-12-14T09:00:00Z"));
        assert_eq!(got.next.as_deref(), Some("2026-12-21T09:00:00Z"));
    }

    #[test]
    fn a_reading_in_the_future_gives_the_reset_a_week_before_it() {
        let got = due(
            Some(at("2026-12-20T09:00:00Z")),
            None,
            at("2026-12-15T09:00:00Z"),
        );
        assert_eq!(got.since.as_deref(), Some("2026-12-13T09:00:00Z"));
        assert!(got.due);
    }

    #[test]
    fn a_reading_exactly_now_is_the_reset() {
        let got = due(
            Some(at("2026-12-15T09:00:00Z")),
            None,
            at("2026-12-15T09:00:00Z"),
        );
        assert!(got.due);
        assert_eq!(got.since.as_deref(), Some("2026-12-15T09:00:00Z"));
        let last = review("2026-12-15T09:00:00Z");
        let met = due(
            Some(at("2026-12-15T09:00:00Z")),
            Some(&last),
            at("2026-12-15T09:00:00Z"),
        );
        assert!(!met.due);
    }

    #[test]
    fn with_no_reading_a_review_eight_days_ago_is_due_from_a_week_after_it() {
        let last = review("2026-12-07T09:00:00Z");
        let got = due(None, Some(&last), at("2026-12-15T09:00:00Z"));
        assert!(got.due);
        assert_eq!(got.basis, Some("weekly"));
        assert_eq!(got.since.as_deref(), Some("2026-12-14T09:00:00Z"));
    }

    #[test]
    fn with_no_reading_a_review_two_days_ago_is_not_due() {
        let last = review("2026-12-13T09:00:00Z");
        let got = due(None, Some(&last), at("2026-12-15T09:00:00Z"));
        assert!(!got.due);
        assert_eq!(got.basis, Some("weekly"));
        assert_eq!(got.next.as_deref(), Some("2026-12-20T09:00:00Z"));
    }

    #[test]
    fn with_neither_it_is_not_due_and_has_no_basis() {
        let got = due(None, None, at("2026-12-15T09:00:00Z"));
        assert!(!got.due);
        assert_eq!(got.basis, None);
        assert_eq!(finding(&got), None);
        assert_eq!(
            says(&got),
            "queue review not due: no quota reading and no review yet"
        );
    }

    #[test]
    fn the_finding_and_the_lines_say_the_spec_texts() {
        let reset = due(
            Some(at("2026-12-17T09:00:00Z")),
            None,
            at("2026-12-18T12:00:00Z"),
        );
        assert_eq!(
            finding(&reset).map(|finding| finding.text).as_deref(),
            Some(
                "queue review due since 2026-12-17T09:00:00Z (the week's reset; last review none): run the queue-review skill"
            )
        );
        let last = review("2026-12-07T09:00:00Z");
        let weekly = due(None, Some(&last), at("2026-12-15T09:00:00Z"));
        assert_eq!(
            finding(&weekly).map(|finding| finding.text).as_deref(),
            Some(
                "queue review due since 2026-12-14T09:00:00Z (no quota reading: 7 days after the last review at 2026-12-07T09:00:00Z): run the queue-review skill"
            )
        );
    }
}
