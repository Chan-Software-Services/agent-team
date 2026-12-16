//! The shape of a proof doc and the match of its audit, as pure functions over text.
//!
//! A proof lives in the project's repository at `docs/proofs/<slug>.md`, one file per bound.
//! Its frontmatter is the file's first lines, between two `---` lines, and holds exactly the keys
//! `kind` (`proof`), `covers` (a non-empty bracketed list of clean repository paths, a directory
//! ending in `/`), `task` (`T<n>`) and `verified` (`YYYY-MM-DD`), in any order.
//! Then come one `# ` title line and the five `## ` sections Metric, Model, Bound, Measurement and
//! Gap in that order, each with a line of text that is neither blank nor only an HTML comment;
//! any further `## ` section may follow Gap, and none comes between the five.
//!
//! An audit is a recorded audit-mode consult (`crate::consult::Record`) bound to the proof's
//! bytes: its packet's claim and negation are the ones [`claim_of`] and [`negation_of`] word for
//! `<path>@<the first 12 characters of the blob>`, and its evidence item `E1` quotes the proof
//! whole.
//! [`packet_head`] writes such a packet's fixed head, and [`audit_of`] reads records against it,
//! so the claim and negation are worded here and nowhere else.

use std::collections::BTreeSet;

use crate::consult::{Label, Outcome, Record, Subject};
use crate::ids::{TaskId, Ts};

const BLOB_LEN: usize = 40;
const TOKEN_LEN: usize = 12;
const KEYS: [&str; 4] = ["kind", "covers", "task", "verified"];
const SECTIONS: [&str; 5] = ["Metric", "Model", "Bound", "Measurement", "Gap"];
const FENCES: [&str; 2] = ["```", "~~~"];
const E1_OPEN: &str = "E1. \"";
const CLAIM_WHY: &str = "words its claim or negation otherwise than team proof packet writes them";
const QUOTE_WHY: &str = "quotes as E1 other bytes than the proof at the head";

/// A proof of the shape, as far as the file itself shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Proof {
    covers: Vec<String>,
    task: TaskId,
    verified: String,
}

impl Proof {
    /// Every problem of the shape, each a sentence naming the line where one applies.
    pub fn parse(text: &str) -> Result<Proof, Vec<String>> {
        let lines: Vec<&str> = text.lines().collect();
        let mut problems = Vec::new();
        let Some(close) = frontmatter_end(&lines) else {
            return Err(vec![match lines.first() {
                Some(&"---") => String::from("line 1: the frontmatter has no closing --- line"),
                _ => String::from("line 1: the file does not start with a --- line"),
            }]);
        };
        let front = frontmatter(&lines[1..close], &mut problems);
        body(&lines, close + 1, &mut problems);
        match (front, problems.is_empty()) {
            (Some(front), true) => Ok(front),
            _ => Err(problems),
        }
    }

    #[must_use]
    pub fn covers(&self) -> &[String] {
        &self.covers
    }

    #[must_use]
    pub fn task(&self) -> &TaskId {
        &self.task
    }

    #[must_use]
    pub fn verified(&self) -> &str {
        &self.verified
    }
}

/// Why a path is not a clean repository path, a directory's one trailing `/` allowed.
#[must_use]
pub fn path_problem(path: &str) -> Option<&'static str> {
    if path.is_empty() {
        return Some("it is empty");
    }
    if path.starts_with('/') {
        return Some("it starts with /");
    }
    if path.chars().any(char::is_whitespace) {
        return Some("it holds white space");
    }
    if path.chars().any(|one| "*?[]{}\\".contains(one)) {
        return Some("it holds a glob character");
    }
    let bare = path.strip_suffix('/').unwrap_or(path);
    let mut segments = bare.split('/');
    if segments.any(str::is_empty) {
        return Some("it has an empty segment");
    }
    if bare
        .split('/')
        .any(|segment| segment == "." || segment == "..")
    {
        return Some("it has a . or .. segment");
    }
    None
}

fn frontmatter_end(lines: &[&str]) -> Option<usize> {
    if lines.first() != Some(&"---") {
        return None;
    }
    lines
        .iter()
        .enumerate()
        .skip(1)
        .find_map(|(at, line)| (*line == "---").then_some(at))
}

fn date_ok(value: &str) -> bool {
    value.len() == "2026-12-17".len()
        && value
            .parse::<jiff::civil::Date>()
            .is_ok_and(|date| date.to_string() == value)
}

fn covers_of(value: &str, number: usize, problems: &mut Vec<String>) -> Option<Vec<String>> {
    let Some(inner) = value
        .strip_prefix('[')
        .and_then(|rest| rest.strip_suffix(']'))
        .filter(|inner| !inner.trim().is_empty())
    else {
        problems.push(format!(
            "line {number}: covers is {value:?}, not a non-empty list in brackets"
        ));
        return None;
    };
    let mut paths = Vec::new();
    let mut clean = true;
    for path in inner.split(',').map(str::trim) {
        if let Some(why) = path_problem(path) {
            problems.push(format!(
                "line {number}: covers path {path:?} is not a clean repository path, since {why}"
            ));
            clean = false;
        }
        paths.push(path.to_owned());
    }
    clean.then_some(paths)
}

fn frontmatter(lines: &[&str], problems: &mut Vec<String>) -> Option<Proof> {
    let mut seen: BTreeSet<&str> = BTreeSet::new();
    let mut covers = None;
    let mut task = None;
    let mut verified = None;
    for (at, line) in lines.iter().enumerate() {
        let number = at + 2;
        let Some((key, value)) = line.split_once(':') else {
            problems.push(format!(
                "line {number}: the frontmatter line is not <key>: <value>"
            ));
            continue;
        };
        let (key, value) = (key.trim(), value.trim());
        let Some(known) = KEYS.iter().find(|known| **known == key) else {
            problems.push(format!(
                "line {number}: the frontmatter key {key} is not kind, covers, task or verified"
            ));
            continue;
        };
        if !seen.insert(known) {
            problems.push(format!(
                "line {number}: the frontmatter key {key} is given twice"
            ));
            continue;
        }
        match *known {
            "kind" if value != "proof" => {
                problems.push(format!("line {number}: kind is {value}, not proof"));
            }
            "covers" => covers = covers_of(value, number, problems),
            "task" => match TaskId::new(value).ok().filter(|task| !task.is_team()) {
                Some(found) => task = Some(found),
                None => problems.push(format!("line {number}: task is {value:?}, not T<n>")),
            },
            "verified" if date_ok(value) => verified = Some(value.to_owned()),
            "verified" => problems.push(format!(
                "line {number}: verified is {value:?}, not a date YYYY-MM-DD"
            )),
            _ => {}
        }
    }
    for key in KEYS {
        if !seen.contains(key) {
            problems.push(format!("the frontmatter has no {key}: key"));
        }
    }
    Some(Proof {
        covers: covers?,
        task: task?,
        verified: verified?,
    })
}

/// What a body line is, once fences and comments are told apart from text.
enum Line {
    Title(String),
    Section(String),
    Text(bool),
}

struct Scan {
    fence: Option<&'static str>,
    comment: bool,
}

impl Scan {
    fn line(&mut self, line: &str) -> Line {
        let trimmed = line.trim_start();
        if let Some(open) = self.fence {
            if trimmed.starts_with(open) {
                self.fence = None;
            }
            return Line::Text(true);
        }
        if !self.comment {
            if let Some(fence) = FENCES.iter().find(|fence| trimmed.starts_with(**fence)) {
                self.fence = Some(fence);
                return Line::Text(true);
            }
            if let Some(title) = line.strip_prefix("# ") {
                return Line::Title(title.trim().to_owned());
            }
            if let Some(name) = line.strip_prefix("## ") {
                return Line::Section(name.trim().to_owned());
            }
        }
        Line::Text(self.has_text(line))
    }

    fn has_text(&mut self, line: &str) -> bool {
        let mut rest = line;
        let mut text = false;
        loop {
            if self.comment {
                match rest.split_once("-->") {
                    Some((_, after)) => {
                        rest = after;
                        self.comment = false;
                    }
                    None => return text,
                }
            } else if let Some((before, after)) = rest.split_once("<!--") {
                text |= !before.trim().is_empty();
                rest = after;
                self.comment = true;
            } else {
                return text || !rest.trim().is_empty();
            }
        }
    }
}

struct Heading {
    number: usize,
    name: String,
    text: bool,
}

fn body(lines: &[&str], from: usize, problems: &mut Vec<String>) {
    let mut scan = Scan {
        fence: None,
        comment: false,
    };
    let mut title: Option<usize> = None;
    let mut headings: Vec<Heading> = Vec::new();
    let mut stray: Option<usize> = None;
    for (at, line) in lines.iter().enumerate().skip(from) {
        let number = at + 1;
        match scan.line(line) {
            Line::Title(text) => {
                if title.is_some() {
                    problems.push(format!("line {number}: a second # title line"));
                } else if text.is_empty() {
                    problems.push(format!("line {number}: the # title is empty"));
                    title = Some(number);
                } else if !headings.is_empty() {
                    problems.push(format!(
                        "line {number}: the # title comes after a ## section"
                    ));
                    title = Some(number);
                } else {
                    title = Some(number);
                }
            }
            Line::Section(name) => headings.push(Heading {
                number,
                name,
                text: false,
            }),
            Line::Text(true) => match headings.last_mut() {
                Some(heading) => heading.text = true,
                None if stray.is_none() => stray = Some(number),
                None => {}
            },
            Line::Text(false) => {}
        }
    }
    if let Some(number) = stray {
        problems.push(if title.is_some_and(|at| at < number) {
            format!(
                "line {number}: text between the title and ## {}",
                SECTIONS[0]
            )
        } else {
            format!("line {number}: text before the title")
        });
    }
    if title.is_none() {
        problems.push(match headings.first() {
            Some(first) => format!(
                "line {}: no # title line before ## {}",
                first.number, first.name
            ),
            None => String::from("no # title line"),
        });
    }
    sections(&headings, problems);
}

fn sections(headings: &[Heading], problems: &mut Vec<String>) {
    for (at, expected) in SECTIONS.iter().enumerate() {
        let Some(heading) = headings.get(at) else {
            problems.push(format!("no ## {expected} section"));
            continue;
        };
        if heading.name != *expected {
            problems.push(format!(
                "line {}: ## {} where ## {expected} belongs, since the five sections run Metric, Model, Bound, Measurement and Gap with none between",
                heading.number, heading.name
            ));
            return;
        }
        if !heading.text {
            problems.push(format!(
                "line {}: the section ## {expected} has no text",
                heading.number
            ));
        }
    }
}

fn token(path: &str, blob: &str) -> String {
    format!(
        "{path}@{}",
        blob.chars().take(TOKEN_LEN).collect::<String>()
    )
}

/// The claim an audit of the proof is asked to weigh.
#[must_use]
pub fn claim_of(path: &str, blob: &str) -> String {
    format!(
        "The proof {}, quoted whole as E1, proves its bound under its stated model, and its measurement and gap are what its evidence shows.",
        token(path, blob)
    )
}

/// The negation of [`claim_of`].
#[must_use]
pub fn negation_of(path: &str, blob: &str) -> String {
    format!(
        "The proof {} does not prove its bound under its stated model, or its measurement or gap is not what its evidence shows.",
        token(path, blob)
    )
}

/// The fixed head of the audit packet of a proof: its mode, task, claim, negation and `E1`, the
/// proof's bytes at `head` with the one final new line dropped.
#[must_use]
pub fn packet_head(task: &TaskId, path: &str, blob: &str, head: &str, text: &str) -> String {
    format!(
        "Mode: audit\nTask: {task}\nClaim: {}\nNegation: {}\nEvidence:\n{E1_OPEN}{}\" - {path} at {head}\n",
        claim_of(path, blob),
        negation_of(path, blob),
        quote(text)
    )
}

fn quote(text: &str) -> &str {
    text.strip_suffix('\n').unwrap_or(text)
}

fn ends_the_quote(line: &str, tail: &str) -> Option<usize> {
    let cut = line.len().checked_sub(BLOB_LEN)?;
    let head = line.get(cut..)?;
    let hex = head
        .bytes()
        .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte));
    (hex && line.get(..cut)?.ends_with(tail)).then(|| cut - tail.len())
}

/// The text an audit packet quotes as `E1`: from the first line opening `E1. "` to the last line
/// ending `" - <path> at <40 hex>` before the next `E2. ` or `Reasoning:` line.
fn evidence_quote(packet: &str, path: &str) -> Option<String> {
    let lines: Vec<&str> = packet.split('\n').collect();
    let start = lines.iter().position(|line| line.starts_with(E1_OPEN))?;
    let stop = lines
        .iter()
        .enumerate()
        .skip(start + 1)
        .find(|(_, line)| line.starts_with("E2. ") || line.starts_with("Reasoning:"))
        .map_or(lines.len(), |(at, _)| at);
    let tail = format!("\" - {path} at ");
    let (end, cut) = (start..stop).rev().find_map(|at| {
        let line = lines.get(at)?;
        let line = if at == start {
            line.get(E1_OPEN.len()..)?
        } else {
            line
        };
        ends_the_quote(line, &tail).map(|cut| (at, cut))
    })?;
    let mut parts: Vec<&str> = Vec::new();
    for at in start..=end {
        let line = lines.get(at)?;
        let line = if at == start {
            line.get(E1_OPEN.len()..)?
        } else {
            line
        };
        parts.push(if at == end { line.get(..cut)? } else { line });
    }
    Some(parts.join("\n"))
}

/// What the task's recorded audits say of one proof at one blob.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Audit {
    /// The newest audit bound to the proof's bytes and claim.
    Found {
        reference: String,
        recorded: Ts,
        outcome: Outcome,
        weakest: String,
        reason: String,
    },
    /// The newest audit of this proof at this blob, which another wording or another `E1` leaves
    /// unbound.
    Unbound {
        reference: String,
        why: String,
    },
    /// The newest audit of this proof at another blob.
    Stale {
        reference: String,
        blob12: String,
    },
    Missing,
}

struct Candidate<'a> {
    record: &'a Record,
    claim: &'a str,
    negation: &'a str,
}

fn newest<'a>(candidates: impl Iterator<Item = &'a Candidate<'a>>) -> Option<&'a Candidate<'a>> {
    candidates.max_by(|one, other| {
        one.record
            .fields
            .recorded
            .as_str()
            .cmp(other.record.fields.recorded.as_str())
            .then_with(|| one.record.reference().cmp(&other.record.reference()))
    })
}

fn names(claim: &str, token: &str) -> bool {
    claim.match_indices(token).any(|(at, _)| {
        let before = claim[..at].chars().next_back();
        let after = claim[at + token.len()..].chars().next();
        before.is_none_or(char::is_whitespace) && after.is_none_or(|one| !one.is_alphanumeric())
    })
}

fn blob12_of(claim: &str, path: &str) -> Option<String> {
    let rest = claim.strip_prefix(&format!("The proof {path}@"))?;
    let blob12: String = rest.chars().take(TOKEN_LEN).collect();
    let hex = blob12.len() == TOKEN_LEN
        && blob12
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte));
    (hex && claim == claim_of(path, &blob12)).then_some(blob12)
}

/// Reads the audits among `records` for the proof at `path`, whose blob is `blob` and whose bytes
/// at the head are `text`.
#[must_use]
pub fn audit_of(path: &str, blob: &str, text: &str, records: &[Record]) -> Audit {
    let token = token(path, blob);
    let (claim, negation) = (claim_of(path, blob), negation_of(path, blob));
    let whole = quote(text);
    let audits: Vec<Candidate<'_>> = records
        .iter()
        .filter_map(|record| match record.packet.subject() {
            Subject::Audit { claim, negation } => Some(Candidate {
                record,
                claim,
                negation,
            }),
            Subject::Choose { .. } => None,
        })
        .collect();
    let worded = |one: &Candidate<'_>| one.claim == claim && one.negation == negation;
    let quoted = |one: &Candidate<'_>| {
        evidence_quote(one.record.packet.text(), path).is_some_and(|found| found == whole)
    };
    let bound = newest(audits.iter().filter(|one| worded(one) && quoted(one)));
    if let Some(one) = bound
        && let Ok(outcome) = one.record.verdict.outcome(&Label::Claim)
    {
        return Audit::Found {
            reference: one.record.reference(),
            recorded: one.record.fields.recorded.clone(),
            outcome,
            weakest: one.record.verdict.weakest().to_owned(),
            reason: one.record.verdict.reason().to_owned(),
        };
    }
    if let Some(one) = newest(audits.iter().filter(|one| names(one.claim, &token))) {
        let mut why = Vec::new();
        if !worded(one) {
            why.push(CLAIM_WHY);
        }
        if !quoted(one) {
            why.push(QUOTE_WHY);
        }
        return Audit::Unbound {
            reference: one.record.reference(),
            why: why.join(" and "),
        };
    }
    let other = |one: &&Candidate<'_>| {
        blob12_of(one.claim, path).is_some_and(|named| Some(named) != blob12_of(&claim, path))
    };
    match newest(audits.iter().filter(|one| other(one))) {
        Some(one) => Audit::Stale {
            reference: one.record.reference(),
            blob12: blob12_of(one.claim, path).unwrap_or_default(),
        },
        None => Audit::Missing,
    }
}
