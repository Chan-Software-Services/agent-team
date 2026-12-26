use std::io::Write;
use std::path::Path;
use std::time::Duration;

use jiff::Timestamp;
use serde::Serialize;
use serde_json::{Number, Value};
use team_api::wire::{
    QueueAfter, QueueAnswer, QueueFindingsClock, QueueItem, QueueNamed, QueueReviewed, QueueWait,
};
use team_model::check::doc::{StepRow, step_rows};
use team_platform::Platform;

use crate::queue_list::{self, Finding};

pub const SCHEMA: &str = "team-queue-review/1";
const QUOTA_SCHEMA: &str = "team-quota/1";
const QUOTA_LIMIT: Duration = Duration::from_secs(30);
const DAY: i64 = 24 * 60 * 60;
const WEEK: i64 = 7 * DAY;
const WINDOW_DAYS: i64 = 8;
const DOC: &str = "docs/rust-core.md";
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Hint {
    Ready,
    Daniel,
    Team,
    Stale,
}

fn names_a_task(cell: &str) -> bool {
    let bytes = cell.as_bytes();
    bytes.iter().enumerate().any(|(at, byte)| {
        *byte == b'T'
            && bytes.get(at + 1).is_some_and(u8::is_ascii_digit)
            && at
                .checked_sub(1)
                .and_then(|before| bytes.get(before))
                .is_none_or(|before| !before.is_ascii_alphanumeric())
    })
}

fn step_state(rows: &[StepRow], text: &str) -> &'static str {
    let key = text
        .split_whitespace()
        .last()
        .unwrap_or_default()
        .to_lowercase();
    let landed = |row: &StepRow| names_a_task(&row.done_by);
    let whole = key.chars().all(|letter| letter.is_ascii_digit());
    let lettered: Vec<&StepRow> = rows
        .iter()
        .filter(|row| {
            let step = row.step.to_lowercase();
            whole
                && step.len() == key.len() + 1
                && step.starts_with(&key)
                && step.ends_with(|letter: char| letter.is_ascii_alphabetic())
        })
        .collect();
    if !lettered.is_empty() {
        return if lettered.iter().all(|row| landed(row)) {
            "landed"
        } else {
            "not landed"
        };
    }
    match rows.iter().find(|row| row.step.to_lowercase() == key) {
        Some(row) if landed(row) => "landed",
        Some(_) => "not landed",
        None => "unknown",
    }
}

#[must_use]
pub fn steps(code: &Path, stderr: &mut dyn Write) -> Vec<StepRow> {
    let path = code.join(DOC);
    let read = std::fs::read_to_string(&path)
        .map_err(|error| format!("{}: {error}", path.display()))
        .and_then(|doc| step_rows(&doc));
    read.unwrap_or_else(|why| {
        let _ignored = writeln!(stderr, "team queue review: steps table not read: {why}");
        Vec::new()
    })
}

#[must_use]
pub fn filled(item: &QueueItem, rows: &[StepRow]) -> QueueItem {
    let mut item = item.clone();
    for named in item.named.iter_mut().filter(|named| named.kind == "step") {
        named.state = Some(step_state(rows, &named.text).to_owned());
    }
    item
}

fn ended(named: &QueueNamed) -> bool {
    matches!(
        (named.kind.as_str(), named.state.as_deref()),
        ("task", Some("merged" | "closed")) | ("proposal", Some("left")) | ("step", Some("landed"))
    )
}

#[must_use]
pub fn hint(item: &QueueItem) -> Hint {
    let stale = item.after.iter().any(|after| after.never)
        || item.named.iter().any(|named| {
            matches!(
                (named.kind.as_str(), named.state.as_deref()),
                ("task", Some("unbuilt")) | ("proposal", Some("dropped" | "expired"))
            )
        });
    if stale {
        return Hint::Stale;
    }
    let proposed_work =
        item.state == "proposed" && matches!(item.kind.as_str(), "work" | "redesign");
    if proposed_work || item.named.iter().any(|named| named.kind == "daniel") {
        return Hint::Daniel;
    }
    let facts: Vec<&QueueNamed> = item
        .named
        .iter()
        .filter(|named| matches!(named.kind.as_str(), "task" | "proposal" | "step"))
        .collect();
    let dated = item
        .named
        .iter()
        .any(|named| named.kind == "date" && named.state.as_deref() == Some("ahead"));
    let ready = item.state == "approved"
        && item.after.iter().all(|after| after.met)
        && !facts.is_empty()
        && facts.iter().all(|named| ended(named))
        && !dated;
    if ready { Hint::Ready } else { Hint::Team }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Entry {
    pub proposal: String,
    pub kind: String,
    pub state: String,
    pub project: String,
    pub priority: Number,
    pub size: String,
    pub hint: Hint,
    pub reasons: Vec<String>,
    pub after: Vec<QueueAfter>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub waits: Option<QueueWait>,
    pub named: Vec<QueueNamed>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub expires: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub findings: Option<QueueFindingsClock>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Clock {
    pub proposal: String,
    pub kind: &'static str,
    pub at: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pending: Option<usize>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Counts {
    pub ready: usize,
    pub daniel: usize,
    pub team: usize,
    pub stale: usize,
    pub clocks: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Said {
    #[serde(flatten)]
    pub due: Due,
    pub says: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Review {
    pub schema: &'static str,
    pub due: Said,
    pub items: Vec<Entry>,
    pub clocks: Vec<Clock>,
    pub counts: Counts,
}

fn entry(item: &QueueItem) -> Entry {
    Entry {
        proposal: item.proposal.clone(),
        kind: item.kind.clone(),
        state: item.state.clone(),
        project: item.project.clone(),
        priority: item.priority.clone(),
        size: item.size.clone(),
        hint: hint(item),
        reasons: item.reasons.clone(),
        after: item.after.clone(),
        waits: item.waits.clone(),
        named: item.named.clone(),
        expires: item.expires.clone(),
        findings: item.findings.clone(),
    }
}

fn clocks(items: &[QueueItem], now: Timestamp) -> Vec<Clock> {
    let limit = now.as_second() + WINDOW_DAYS * DAY;
    let within = |at: &str| {
        at.parse::<Timestamp>()
            .is_ok_and(|at| at.as_second() <= limit)
    };
    let mut found: Vec<Clock> = Vec::new();
    for item in items {
        if let Some(findings) = item.findings.as_ref().filter(|held| within(&held.first)) {
            found.push(Clock {
                proposal: item.proposal.clone(),
                kind: "findings",
                at: findings.first.clone(),
                pending: Some(findings.pending),
            });
        }
        if let Some(expires) = item.expires.as_ref().filter(|at| within(at)) {
            found.push(Clock {
                proposal: item.proposal.clone(),
                kind: "proposal",
                at: expires.clone(),
                pending: None,
            });
        }
    }
    found.sort_by(|a, b| (&a.at, &a.proposal, a.kind).cmp(&(&b.at, &b.proposal, b.kind)));
    found
}

#[must_use]
pub fn review(answer: &QueueAnswer, due: Due, rows: &[StepRow], now: Timestamp) -> Review {
    let mut waiting: Vec<&QueueItem> = answer
        .items
        .iter()
        .filter(|item| item.readiness == "waiting")
        .collect();
    waiting.sort_by_key(|item| item.rank.unwrap_or(usize::MAX));
    let items: Vec<Entry> = waiting
        .into_iter()
        .map(|item| entry(&filled(item, rows)))
        .collect();
    let clocks = clocks(&answer.items, now);
    let count = |hint: Hint| items.iter().filter(|entry| entry.hint == hint).count();
    let counts = Counts {
        ready: count(Hint::Ready),
        daniel: count(Hint::Daniel),
        team: count(Hint::Team),
        stale: count(Hint::Stale),
        clocks: clocks.len(),
    };
    Review {
        schema: SCHEMA,
        due: Said {
            says: says(&due),
            due,
        },
        items,
        clocks,
        counts,
    }
}

fn facts(entry: &Entry) -> Vec<String> {
    let named = entry.named.iter().map(|named| {
        format!(
            "{} {}",
            named.text,
            named.state.as_deref().unwrap_or("named")
        )
    });
    let never = entry
        .after
        .iter()
        .filter(|after| after.never)
        .map(|after| format!("after {} can never be met", after.condition));
    named.chain(never).collect()
}

fn move_to_after(entry: &Entry) -> Option<String> {
    let conditions: Vec<String> = entry
        .named
        .iter()
        .filter_map(
            |named| match (named.kind.as_str(), named.state.as_deref()) {
                ("task", Some("open")) => Some(format!(
                    "{} {}",
                    named.text,
                    if named.merges { "merged" } else { "closed" }
                )),
                ("date", Some("ahead")) => Some(named.text.clone()),
                _ => None,
            },
        )
        .collect();
    (!conditions.is_empty()).then(|| conditions.join(", "))
}

fn line(entry: &Entry) -> String {
    let mut parts = vec![queue_list::reasons_of(&entry.reasons, entry.waits.as_ref())];
    parts.push(facts(entry).join(", "));
    if let Some(conditions) = move_to_after(entry) {
        parts.push(format!("move to --after: {conditions}"));
    }
    parts.retain(|part| !part.is_empty());
    format!(
        "- {} ({}, {}, priority {}, {}): {}",
        entry.proposal,
        entry.project,
        entry.state,
        entry.priority,
        entry.size,
        parts.join("; ")
    )
}

fn clock_line(clock: &Clock) -> String {
    match clock.pending {
        Some(pending) => format!(
            "- {}: {pending} pending findings, the first expires {}",
            clock.proposal, clock.at
        ),
        None => format!(
            "- {}: proposed, expires {} unless approved",
            clock.proposal, clock.at
        ),
    }
}

#[must_use]
pub fn text(review: &Review) -> String {
    let mut blocks = vec![review.due.says.clone()];
    for (hint, title) in [
        (Hint::Ready, "## Ready now"),
        (Hint::Daniel, "## Waits on Daniel"),
        (Hint::Team, "## Waits on the team"),
        (Hint::Stale, "## Stale"),
    ] {
        let lines: Vec<String> = review
            .items
            .iter()
            .filter(|entry| entry.hint == hint)
            .map(line)
            .collect();
        if !lines.is_empty() {
            blocks.push(format!("{title}\n{}", lines.join("\n")));
        }
    }
    if !review.clocks.is_empty() {
        let lines: Vec<String> = review.clocks.iter().map(clock_line).collect();
        blocks.push(format!("## Clocks\n{}", lines.join("\n")));
    }
    let counts = review.counts;
    blocks.push(format!(
        "{} ready now, {} on Daniel, {} on the team, {} stale; {} clocks within {WINDOW_DAYS} days",
        counts.ready, counts.daniel, counts.team, counts.stale, counts.clocks
    ));
    blocks.join("\n\n") + "\n"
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
        .as_array()?
        .iter()
        .find(|window| window.get("name").and_then(Value::as_str) == Some("seven_day"))?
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

    fn reviewed(ts: &str) -> QueueReviewed {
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
        let last = reviewed("2026-12-17T10:00:00Z");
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
        let last = reviewed("2026-12-17T08:59:59Z");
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
        let last = reviewed("2026-12-15T09:00:00Z");
        let met = due(
            Some(at("2026-12-15T09:00:00Z")),
            Some(&last),
            at("2026-12-15T09:00:00Z"),
        );
        assert!(!met.due);
    }

    #[test]
    fn with_no_reading_a_review_eight_days_ago_is_due_from_a_week_after_it() {
        let last = reviewed("2026-12-07T09:00:00Z");
        let got = due(None, Some(&last), at("2026-12-15T09:00:00Z"));
        assert!(got.due);
        assert_eq!(got.basis, Some("weekly"));
        assert_eq!(got.since.as_deref(), Some("2026-12-14T09:00:00Z"));
    }

    #[test]
    fn with_no_reading_a_review_two_days_ago_is_not_due() {
        let last = reviewed("2026-12-13T09:00:00Z");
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
        let last = reviewed("2026-12-07T09:00:00Z");
        let weekly = due(None, Some(&last), at("2026-12-15T09:00:00Z"));
        assert_eq!(
            finding(&weekly).map(|finding| finding.text).as_deref(),
            Some(
                "queue review due since 2026-12-14T09:00:00Z (no quota reading: 7 days after the last review at 2026-12-07T09:00:00Z): run the queue-review skill"
            )
        );
    }

    fn item(id: &str, state: &str) -> QueueItem {
        QueueItem {
            proposal: id.to_owned(),
            kind: "work".to_owned(),
            state: state.to_owned(),
            readiness: "waiting".to_owned(),
            rank: None,
            body: String::new(),
            project: "proj".to_owned(),
            summary: "a summary".to_owned(),
            proposed: String::new(),
            priority: Number::from(2),
            size: "M".to_owned(),
            path: None,
            after: Vec::new(),
            waits: None,
            named: Vec::new(),
            expires: None,
            findings: None,
            from: Vec::new(),
            opened: None,
            takes: Vec::new(),
            alone: false,
            guarded: None,
            citing: Vec::new(),
            unblocks: 0,
            reasons: Vec::new(),
            problems: Vec::new(),
        }
    }

    fn named(text: &str, kind: &str, state: Option<&str>) -> QueueNamed {
        QueueNamed {
            text: text.to_owned(),
            kind: kind.to_owned(),
            state: state.map(str::to_owned),
            merges: true,
        }
    }

    fn approved(facts: Vec<QueueNamed>) -> QueueItem {
        let mut got = item("p-one", "approved");
        got.named = facts;
        got
    }

    fn row(step: &str, done_by: &str) -> StepRow {
        StepRow {
            step: step.to_owned(),
            done_by: done_by.to_owned(),
        }
    }

    fn after(condition: &str, met: bool, never: bool) -> QueueAfter {
        QueueAfter {
            condition: condition.to_owned(),
            met,
            never,
        }
    }

    #[test]
    fn an_after_that_can_never_be_met_is_stale() {
        let mut got = approved(vec![]);
        got.after = vec![after("T9 merged", false, true)];
        assert_eq!(hint(&got), Hint::Stale);
    }

    #[test]
    fn an_unbuilt_task_a_dropped_proposal_and_an_expired_one_are_stale() {
        for fact in [
            named("T9", "task", Some("unbuilt")),
            named("p-gone", "proposal", Some("dropped")),
            named("p-late", "proposal", Some("expired")),
        ] {
            assert_eq!(hint(&approved(vec![fact])), Hint::Stale);
        }
    }

    #[test]
    fn stale_comes_before_daniel() {
        let mut got = approved(vec![named("Daniel", "daniel", None)]);
        got.after = vec![after("T9 merged", false, true)];
        assert_eq!(hint(&got), Hint::Stale);
        let mut proposed = item("p-two", "proposed");
        proposed.named = vec![named("T9", "task", Some("unbuilt"))];
        assert_eq!(hint(&proposed), Hint::Stale);
    }

    #[test]
    fn a_daniel_entry_is_daniels() {
        let got = approved(vec![named("Daniel", "daniel", None)]);
        assert_eq!(hint(&got), Hint::Daniel);
    }

    #[test]
    fn daniel_comes_before_ready() {
        let got = approved(vec![
            named("T5", "task", Some("merged")),
            named("Daniel", "daniel", None),
        ]);
        assert_eq!(hint(&got), Hint::Daniel);
    }

    #[test]
    fn a_proposed_work_or_redesign_proposal_waits_on_daniel() {
        for kind in ["work", "redesign"] {
            let mut got = item("p-three", "proposed");
            got.kind = kind.to_owned();
            assert_eq!(hint(&got), Hint::Daniel);
        }
    }

    #[test]
    fn a_proposed_fact_waits_on_the_team() {
        let mut got = item("p-four", "proposed");
        got.kind = "fact".to_owned();
        assert_eq!(hint(&got), Hint::Team);
    }

    #[test]
    fn an_approved_proposal_whose_named_facts_all_ended_is_ready() {
        let got = approved(vec![
            named("T5", "task", Some("merged")),
            named("T6", "task", Some("closed")),
            named("p-left", "proposal", Some("left")),
            named("step 5b", "step", Some("landed")),
            named("2026-10-01", "date", Some("past")),
        ]);
        assert_eq!(hint(&got), Hint::Ready);
    }

    #[test]
    fn one_fact_still_open_keeps_it_on_the_team() {
        for fact in [
            named("T5", "task", Some("open")),
            named("T5", "task", Some("unknown")),
            named("p-live", "proposal", Some("opened")),
            named("step 5b", "step", Some("not landed")),
            named("step 5b", "step", Some("unknown")),
        ] {
            let got = approved(vec![named("T4", "task", Some("merged")), fact]);
            assert_eq!(hint(&got), Hint::Team);
        }
    }

    #[test]
    fn a_date_still_ahead_keeps_it_on_the_team() {
        let got = approved(vec![
            named("T5", "task", Some("merged")),
            named("2026-12-19", "date", Some("ahead")),
        ]);
        assert_eq!(hint(&got), Hint::Team);
    }

    #[test]
    fn a_past_date_alone_never_makes_it_ready() {
        let got = approved(vec![named("2026-10-24", "date", Some("past"))]);
        assert_eq!(hint(&got), Hint::Team);
    }

    #[test]
    fn a_waits_text_naming_only_that_it_was_asked_on_a_past_date_is_the_teams() {
        let mut got = approved(vec![named("2026-10-24", "date", Some("past"))]);
        got.waits = Some(QueueWait {
            text: "asked 2026-10-24".to_owned(),
            since: "2026-10-24T00:00:00Z".to_owned(),
            days: 52,
        });
        got.reasons = vec!["asked 2026-10-24".to_owned()];
        assert_eq!(hint(&got), Hint::Team);
    }

    #[test]
    fn an_approved_proposal_naming_nothing_is_the_teams() {
        assert_eq!(hint(&approved(vec![])), Hint::Team);
    }

    #[test]
    fn an_after_not_yet_met_keeps_it_on_the_team() {
        let mut got = approved(vec![named("T5", "task", Some("merged"))]);
        got.after = vec![after("T7 merged", false, false)];
        assert_eq!(hint(&got), Hint::Team);
    }

    #[test]
    fn a_proposed_proposal_naming_ended_facts_is_not_ready() {
        let mut got = item("p-five", "proposed");
        got.kind = "fact".to_owned();
        got.named = vec![named("T5", "task", Some("merged"))];
        assert_eq!(hint(&got), Hint::Team);
    }

    #[test]
    fn a_step_is_landed_when_its_done_by_cell_names_a_task() {
        let rows = vec![row("5a", "T768"), row("5b", "-"), row("7a", "T716, T800")];
        assert_eq!(step_state(&rows, "step 5b"), "not landed");
        assert_eq!(step_state(&rows, "Step 5A"), "landed");
        assert_eq!(step_state(&rows, "step 7a"), "landed");
        assert_eq!(step_state(&rows, "step 9"), "unknown");
        let words = vec![row("8a", "PT8"), row("8b", "(T8)")];
        assert_eq!(step_state(&words, "step 8a"), "not landed");
        assert_eq!(step_state(&words, "step 8b"), "landed");
    }

    #[test]
    fn a_bare_step_is_landed_when_every_lettered_row_is() {
        let some = vec![row("5a", "T768"), row("5b", "-"), row("6", "-")];
        assert_eq!(step_state(&some, "step 5"), "not landed");
        let all = vec![row("5a", "T768"), row("5b", "T770"), row("6", "-")];
        assert_eq!(step_state(&all, "step 5"), "landed");
        assert_eq!(step_state(&all, "step 6"), "not landed");
    }

    #[test]
    fn a_bare_step_with_no_lettered_row_reads_its_own_row() {
        let rows = vec![row("4", "T400"), row("5a", "T768")];
        assert_eq!(step_state(&rows, "step 4"), "landed");
        assert_eq!(step_state(&rows, "step 5"), "landed");
        assert_eq!(step_state(&[], "step 4"), "unknown");
    }

    #[test]
    fn a_step_landed_by_its_done_by_cell_makes_the_item_ready() {
        let mut got = approved(vec![named("step 5a", "step", None)]);
        assert_eq!(hint(&filled(&got, &[row("5a", "-")])), Hint::Team);
        assert_eq!(hint(&filled(&got, &[row("5a", "T768")])), Hint::Ready);
        assert_eq!(hint(&filled(&got, &[])), Hint::Team);
        got.named[0].state = Some("landed".to_owned());
        assert_eq!(hint(&got), Hint::Ready);
    }

    #[test]
    fn an_unreadable_steps_table_leaves_every_step_unknown_and_says_why_once() {
        let dir = std::env::temp_dir().join("team-queue-review-no-doc");
        let mut said = Vec::new();
        let rows = steps(&dir, &mut said);
        assert!(rows.is_empty());
        let said = String::from_utf8(said).expect("text");
        assert_eq!(said.lines().count(), 1);
        assert!(
            said.starts_with("team queue review: steps table not read: "),
            "{said}"
        );
    }

    fn answer(items: Vec<QueueItem>) -> QueueAnswer {
        QueueAnswer {
            items,
            left: Vec::new(),
            problems: Vec::new(),
            text: String::new(),
            tasks: Vec::new(),
            reviewed: None,
        }
    }

    fn quiet() -> Due {
        due(None, None, at("2026-12-15T09:00:00Z"))
    }

    #[test]
    fn an_open_task_that_does_not_build_by_merging_is_moved_to_when_it_closes() {
        let mut research = named("T7", "task", Some("open"));
        research.merges = false;
        let mut team = approved(vec![research, named("T8", "task", Some("open"))]);
        team.reasons = vec!["after T7 and T8".to_owned()];
        let got = review(
            &answer(vec![team]),
            quiet(),
            &[],
            at("2026-12-15T09:00:00Z"),
        );
        assert!(
            text(&got).contains("move to --after: T7 closed, T8 merged"),
            "{}",
            text(&got)
        );
    }

    #[test]
    fn the_review_sorts_each_waiting_item_into_its_section_in_order() {
        let mut ready = approved(vec![named("T5", "task", Some("merged"))]);
        ready.proposal = "p-ready".to_owned();
        ready.reasons = vec!["T5 merged".to_owned()];
        let mut daniel = approved(vec![named("Daniel", "daniel", None)]);
        daniel.proposal = "p-daniel".to_owned();
        daniel.reasons = vec!["Daniel's word".to_owned()];
        let mut team = approved(vec![named("T7", "task", Some("open"))]);
        team.proposal = "p-team".to_owned();
        team.reasons = vec!["after T7".to_owned()];
        let mut stale = approved(vec![]);
        stale.proposal = "p-stale".to_owned();
        stale.after = vec![after("T9 merged", false, true)];
        stale.reasons = vec!["T9 merged".to_owned()];
        let mut ranked = item("p-ranked", "approved");
        ranked.readiness = "ready".to_owned();
        let got = review(
            &answer(vec![stale, team, daniel, ready, ranked]),
            quiet(),
            &[],
            at("2026-12-15T09:00:00Z"),
        );
        assert_eq!(
            text(&got),
            "queue review not due: no quota reading and no review yet\n\n\
## Ready now\n\
- p-ready (proj, approved, priority 2, M): T5 merged; T5 merged\n\n\
## Waits on Daniel\n\
- p-daniel (proj, approved, priority 2, M): Daniel's word; Daniel named\n\n\
## Waits on the team\n\
- p-team (proj, approved, priority 2, M): after T7; T7 open; move to --after: T7 merged\n\n\
## Stale\n\
- p-stale (proj, approved, priority 2, M): T9 merged; after T9 merged can never be met\n\n\
1 ready now, 1 on Daniel, 1 on the team, 1 stale; 0 clocks within 8 days\n"
        );
        assert_eq!(
            got.counts,
            Counts {
                ready: 1,
                daniel: 1,
                team: 1,
                stale: 1,
                clocks: 0
            }
        );
    }

    #[test]
    fn a_wait_age_follows_the_waits_reason_and_a_date_ahead_moves_to_after() {
        let mut got = approved(vec![named("2026-12-19", "date", Some("ahead"))]);
        got.reasons = vec!["until 2026-12-19".to_owned()];
        got.waits = Some(QueueWait {
            text: "until 2026-12-19".to_owned(),
            since: "2026-12-10T00:00:00Z".to_owned(),
            days: 5,
        });
        let said = text(&review(
            &answer(vec![got]),
            quiet(),
            &[],
            at("2026-12-15T09:00:00Z"),
        ));
        assert!(
            said.contains(
                "- p-one (proj, approved, priority 2, M): until 2026-12-19 (5 days); 2026-12-19 ahead; move to --after: 2026-12-19\n"
            ),
            "{said}"
        );
    }

    #[test]
    fn clocks_within_eight_days_are_listed_soonest_first_and_none_beyond() {
        let mut soon = item("p-soon", "proposed");
        soon.expires = Some("2026-12-18T09:00:00Z".to_owned());
        let mut far = item("p-far", "proposed");
        far.expires = Some("2027-01-04T09:00:00Z".to_owned());
        let mut held = approved(vec![]);
        held.proposal = "p-held".to_owned();
        held.findings = Some(QueueFindingsClock {
            pending: 2,
            first: "2026-12-16T09:00:00Z".to_owned(),
        });
        held.expires = Some("2026-12-23T09:00:00Z".to_owned());
        let got = review(
            &answer(vec![soon, far, held]),
            quiet(),
            &[],
            at("2026-12-15T09:00:00Z"),
        );
        let said = text(&got);
        assert!(
            said.contains(
                "## Clocks\n\
- p-held: 2 pending findings, the first expires 2026-12-16T09:00:00Z\n\
- p-soon: proposed, expires 2026-12-18T09:00:00Z unless approved\n\
- p-held: proposed, expires 2026-12-23T09:00:00Z unless approved\n\n"
            ),
            "{said}"
        );
        assert!(!said.contains("p-far:"), "{said}");
        assert_eq!(got.counts.clocks, 3);
        assert!(said.ends_with("; 3 clocks within 8 days\n"), "{said}");
    }

    #[test]
    fn the_json_carries_the_schema_the_due_and_the_counts() {
        let mut ready = approved(vec![named("step 5a", "step", None)]);
        ready.reasons = vec!["step 5a".to_owned()];
        let got = review(
            &answer(vec![ready]),
            due(
                Some(at("2026-12-17T09:00:00Z")),
                None,
                at("2026-12-18T12:00:00Z"),
            ),
            &[row("5a", "T768")],
            at("2026-12-18T12:00:00Z"),
        );
        let value = serde_json::to_value(&got).expect("json");
        assert_eq!(value["schema"], "team-queue-review/1");
        assert_eq!(value["due"]["due"], true);
        assert_eq!(value["due"]["basis"], "reset");
        assert_eq!(
            value["due"]["says"],
            "queue review due since 2026-12-17T09:00:00Z (the week's reset; last review none)"
        );
        assert_eq!(value["items"][0]["hint"], "ready");
        assert_eq!(value["items"][0]["proposal"], "p-one");
        assert_eq!(value["items"][0]["named"][0]["state"], "landed");
        assert_eq!(value["items"][0]["priority"], 2);
        assert_eq!(value["clocks"], serde_json::json!([]));
        assert_eq!(
            value["counts"],
            serde_json::json!({"ready": 1, "daniel": 0, "team": 0, "stale": 0, "clocks": 0})
        );
    }

    #[test]
    fn a_findings_clock_in_json_has_pending_and_a_proposal_clock_has_none() {
        let mut got = item("p-clock", "proposed");
        got.expires = Some("2026-12-18T09:00:00Z".to_owned());
        got.findings = Some(QueueFindingsClock {
            pending: 3,
            first: "2026-12-17T09:00:00Z".to_owned(),
        });
        let value = serde_json::to_value(review(
            &answer(vec![got]),
            quiet(),
            &[],
            at("2026-12-15T09:00:00Z"),
        ))
        .expect("json");
        assert_eq!(
            value["clocks"],
            serde_json::json!([
                {"proposal": "p-clock", "kind": "findings", "at": "2026-12-17T09:00:00Z", "pending": 3},
                {"proposal": "p-clock", "kind": "proposal", "at": "2026-12-18T09:00:00Z"}
            ])
        );
    }
}
