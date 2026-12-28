use std::fmt;

use crate::decider::{self, Classification};
use crate::event::{ConsultMargin, ConsultStronger};
use crate::ids::{BodyHash, TaskId, Ts};

const FENCE: &str = "```";
const VERDICT_INFO: &str = "verdict";
const VERDICT_HEADING: &str = "## Verdict";
const RECORD_HEADING: &str = "# Consult";
const PACKET_HEADING: &str = "## Packet";
const VERDICT_SEPARATOR: &str = "\n\n## Verdict\n\n";
const REF_LEN: usize = 12;
const NO_TASK: &str = "none";
const NO_ROLE: &str = "none";
const NO_MODEL: &str = "unknown";
const LETTERS: u8 = 26;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Refusal {
    Packet(String),
    Verdict(String),
    Record(String),
    Ref(String),
    Label(String),
}

impl fmt::Display for Refusal {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Refusal::Packet(why) => write!(formatter, "not a consult packet: {why}"),
            Refusal::Verdict(why) => write!(formatter, "no readable verdict: {why}"),
            Refusal::Record(why) => write!(formatter, "not a consult record: {why}"),
            Refusal::Ref(why) | Refusal::Label(why) => formatter.write_str(why),
        }
    }
}

impl std::error::Error for Refusal {}

fn packet_refusal(why: impl Into<String>) -> Refusal {
    Refusal::Packet(why.into())
}

fn verdict_refusal(why: impl Into<String>) -> Refusal {
    Refusal::Verdict(why.into())
}

fn record_refusal(why: impl Into<String>) -> Refusal {
    Refusal::Record(why.into())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Choose,
    Audit,
    Classify,
}

impl Mode {
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Mode::Choose => "choose",
            Mode::Audit => "audit",
            Mode::Classify => "classify",
        }
    }

    fn article(self) -> &'static str {
        match self {
            Mode::Choose => "a choose's",
            Mode::Audit => "an audit's",
            Mode::Classify => "a classify's",
        }
    }
}

impl fmt::Display for Mode {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Subject {
    Choose {
        question: String,
        options: Vec<String>,
    },
    Audit {
        claim: String,
        negation: String,
    },
    Classify {
        id: String,
        project: String,
        question: String,
        judge: Option<String>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Packet {
    task: Option<TaskId>,
    subject: Subject,
    text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub id: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Grounds {
    pub entries: Vec<Entry>,
    pub preferences: Option<Vec<String>>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Section {
    Head,
    Decisions,
    Preferences,
    Evidence,
    Reasoning,
}

fn entry_id(id: &str, kind: char) -> Option<String> {
    let number = id.strip_prefix(kind)?;
    (!number.is_empty() && number.bytes().all(|byte| byte.is_ascii_digit())).then(|| id.to_owned())
}

fn quoted_entry(line: &str, kind: char) -> Option<Entry> {
    let (id, text) = line.split_once(". ")?;
    Some(Entry {
        id: entry_id(id, kind)?,
        text: text.to_owned(),
    })
}

fn preference_entry(line: &str) -> Option<Entry> {
    let (id, rest) = line.strip_prefix("- ")?.split_once(' ')?;
    let text = rest
        .strip_prefix('[')
        .and_then(|rest| rest.split_once("] "))
        .map_or(rest, |(_, text)| text);
    Some(Entry {
        id: entry_id(id, 'P')?,
        text: text.to_owned(),
    })
}

#[must_use]
pub fn quoted_preferences(text: &str) -> Vec<String> {
    let (_, grounds) = read_grounds(text);
    grounds.preferences.unwrap_or_default()
}

fn grounds_of(text: &str) -> Option<Grounds> {
    let (decisions, grounds) = read_grounds(text);
    decisions.then_some(grounds)
}

fn read_grounds(text: &str) -> (bool, Grounds) {
    let mut section = Section::Head;
    let mut fence = None;
    let mut decisions = false;
    let mut entries = Vec::new();
    let mut preferences: Option<Vec<String>> = None;
    for line in text.lines() {
        if let Some(open) = fence {
            if decider::fence_closes(line, open) {
                fence = None;
            }
            continue;
        }
        fence = decider::fence_opens(line);
        if fence.is_some() {
            continue;
        }
        let line = line.trim_end();
        let before_evidence = match section {
            Section::Head | Section::Decisions | Section::Preferences => true,
            Section::Evidence | Section::Reasoning => false,
        };
        match line {
            "Decisions:" | "Decisions: none" if before_evidence => {
                section = Section::Decisions;
                decisions = true;
            }
            "Preferences:" | "Preferences: none" if before_evidence => {
                section = Section::Preferences;
                preferences.get_or_insert_default();
            }
            "" => {}
            _ if line.starts_with("Evidence:") => section = Section::Evidence,
            _ if line.starts_with("Reasoning:") => section = Section::Reasoning,
            _ => match section {
                Section::Decisions => entries.extend(quoted_entry(line, 'D')),
                Section::Preferences => {
                    preferences.get_or_insert_default().push(line.to_owned());
                    entries.extend(preference_entry(line));
                }
                Section::Evidence => entries.extend(quoted_entry(line, 'E')),
                Section::Head | Section::Reasoning => {}
            },
        }
    }
    (
        decisions,
        Grounds {
            entries,
            preferences,
        },
    )
}

fn value_of<'a>(lines: &[&'a str], key: &str) -> Option<&'a str> {
    lines
        .iter()
        .find_map(|line| line.strip_prefix(key))
        .map(str::trim)
        .filter(|value| !value.is_empty())
}

fn options_of(lines: &[&str]) -> Result<Vec<String>, Refusal> {
    let start = lines
        .iter()
        .position(|line| line.trim() == "Options:")
        .ok_or_else(|| packet_refusal("no Options: line"))?;
    let listed: Vec<(char, &str)> = lines
        .iter()
        .skip(start + 1)
        .map_while(|line| decider::option_line(line))
        .collect();
    if listed.len() < 2 {
        return Err(packet_refusal("Options: needs two or more options"));
    }
    let in_order = listed
        .iter()
        .zip('A'..='Z')
        .all(|((letter, _), expected)| *letter == expected);
    if !in_order || listed.len() > usize::from(LETTERS) {
        return Err(packet_refusal(
            "the options are not lettered A, B, ... in order, once each",
        ));
    }
    Ok(listed.iter().map(|(_, text)| (*text).to_owned()).collect())
}

fn task_of(value: &str) -> Option<TaskId> {
    TaskId::new(value)
        .ok()
        .filter(|task| *task != TaskId::team())
}

impl Packet {
    pub fn parse(text: &str) -> Result<Packet, Refusal> {
        let mut lines = text.lines().skip_while(|line| line.trim().is_empty());
        let mode = match lines.next().map(str::trim) {
            Some("Mode: choose") => Mode::Choose,
            Some("Mode: audit") => Mode::Audit,
            Some("Mode: classify") => Mode::Classify,
            Some(_) | None => {
                return Err(packet_refusal(
                    "the first line is not Mode: choose, Mode: audit or Mode: classify",
                ));
            }
        };
        let mut rest: Vec<&str> = lines.collect();
        let task_line = rest
            .iter()
            .position(|line| !line.trim().is_empty())
            .filter(|at| rest.get(*at).is_some_and(|line| line.starts_with("Task:")));
        let task = match task_line {
            Some(at) => {
                let value = rest
                    .get(at)
                    .and_then(|line| line.strip_prefix("Task:"))
                    .map_or("", str::trim);
                let task = task_of(value)
                    .ok_or_else(|| packet_refusal(format!("Task: {value} is not T<n>")))?;
                rest.remove(at);
                Some(task)
            }
            None => None,
        };
        let subject = match mode {
            Mode::Choose => {
                let question = value_of(&rest, "Question:")
                    .ok_or_else(|| packet_refusal("no Question: line"))?;
                Subject::Choose {
                    question: question.to_owned(),
                    options: options_of(&rest)?,
                }
            }
            Mode::Audit => {
                let claim =
                    value_of(&rest, "Claim:").ok_or_else(|| packet_refusal("no Claim: line"))?;
                let negation = value_of(&rest, "Negation:")
                    .ok_or_else(|| packet_refusal("no Negation: line"))?;
                Subject::Audit {
                    claim: claim.to_owned(),
                    negation: negation.to_owned(),
                }
            }
            Mode::Classify => decider::classify_subject(&rest).ok_or_else(|| {
                packet_refusal("it is not a classifier's packet as team decider packet prints it")
            })?,
        };
        Ok(Packet {
            task,
            subject,
            text: text.to_owned(),
        })
    }

    #[must_use]
    pub fn mode(&self) -> Mode {
        match self.subject {
            Subject::Choose { .. } => Mode::Choose,
            Subject::Audit { .. } => Mode::Audit,
            Subject::Classify { .. } => Mode::Classify,
        }
    }

    #[must_use]
    pub fn task(&self) -> Option<&TaskId> {
        self.task.as_ref()
    }

    #[must_use]
    pub fn subject(&self) -> &Subject {
        &self.subject
    }

    #[must_use]
    pub fn text(&self) -> &str {
        &self.text
    }

    #[must_use]
    pub fn grounds(&self) -> Option<Grounds> {
        match self.subject {
            Subject::Choose { .. } | Subject::Audit { .. } => grounds_of(&self.text),
            Subject::Classify { .. } => None,
        }
    }

    #[must_use]
    pub fn labels(&self) -> Vec<Label> {
        match &self.subject {
            Subject::Choose { options, .. } => {
                ('A'..='Z').take(options.len()).map(Label::Option).collect()
            }
            Subject::Audit { .. } => vec![Label::Claim, Label::Negation],
            Subject::Classify { .. } => Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Label {
    Option(char),
    Claim,
    Negation,
}

impl Label {
    pub fn parse(text: &str, packet: &Packet) -> Result<Label, Refusal> {
        let labels = packet.labels();
        let found = labels
            .iter()
            .copied()
            .find(|label| label.to_string() == text);
        found.ok_or_else(|| {
            let names: Vec<String> = labels.iter().map(Label::to_string).collect();
            Refusal::Label(format!("label {text} is not one of {}", names.join(", ")))
        })
    }
}

impl fmt::Display for Label {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Label::Option(letter) => write!(formatter, "{letter}"),
            Label::Claim => formatter.write_str("claim"),
            Label::Negation => formatter.write_str("negation"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Margin {
    Clear,
    Close,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stronger {
    Claim,
    Negation,
    Neither,
}

impl From<Margin> for ConsultMargin {
    fn from(margin: Margin) -> Self {
        match margin {
            Margin::Clear => ConsultMargin::Clear,
            Margin::Close => ConsultMargin::Close,
        }
    }
}

impl From<Stronger> for ConsultStronger {
    fn from(stronger: Stronger) -> Self {
        match stronger {
            Stronger::Claim => ConsultStronger::Claim,
            Stronger::Negation => ConsultStronger::Negation,
            Stronger::Neither => ConsultStronger::Neither,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Judgement {
    Choose { ranking: Vec<char>, margin: Margin },
    Audit { stronger: Stronger },
    Classify(Option<Classification>),
    Unreadable,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    Holds,
    Split,
    Reversed,
}

impl Outcome {
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Outcome::Holds => "holds",
            Outcome::Split => "split",
            Outcome::Reversed => "reversed",
        }
    }
}

impl fmt::Display for Outcome {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Verdict {
    judgement: Judgement,
    reason: String,
    weakest: String,
    daniel: Option<String>,
    replaces: Option<Vec<String>>,
    rests: Option<Vec<String>>,
    version: Option<String>,
    text: String,
}

fn why(refusal: Refusal) -> String {
    match refusal {
        Refusal::Packet(why)
        | Refusal::Verdict(why)
        | Refusal::Record(why)
        | Refusal::Ref(why)
        | Refusal::Label(why) => why,
    }
}

fn ids_of(value: &str) -> Vec<String> {
    match value {
        "none" => Vec::new(),
        listed => listed
            .split(',')
            .map(str::trim)
            .filter(|id| !id.is_empty())
            .map(str::to_owned)
            .collect(),
    }
}

fn last_verdict_block(text: &str) -> Result<Vec<&str>, Refusal> {
    let mut open: Option<(bool, Vec<&str>)> = None;
    let mut last: Option<(Vec<&str>, bool)> = None;
    for line in text.lines() {
        let trimmed = line.trim();
        open = match open {
            None => trimmed
                .strip_prefix(FENCE)
                .map(|info| (info.trim() == VERDICT_INFO, Vec::new())),
            Some((is_verdict, body)) if trimmed == FENCE => {
                if is_verdict {
                    last = Some((body, true));
                }
                None
            }
            Some((is_verdict, mut body)) => {
                body.push(line);
                Some((is_verdict, body))
            }
        };
    }
    if let Some((true, body)) = open {
        last = Some((body, false));
    }
    match last {
        Some((body, true)) => Ok(body),
        Some((_, false)) => Err(verdict_refusal("the last verdict block is not closed")),
        None => Err(verdict_refusal(
            "no fenced block with the info string verdict",
        )),
    }
}

const LINES_READ_ONCE: [&str; 14] = [
    "route", "kind", "undo", "doubt", "cost", "ranking", "margin", "stronger", "reason", "weakest",
    "daniel", "replaces", "rests", "version",
];

struct Keys<'a>(Vec<(&'a str, &'a str)>);

impl<'a> Keys<'a> {
    fn of(block: &[&'a str]) -> Keys<'a> {
        Keys(
            block
                .iter()
                .filter_map(|line| line.split_once(':'))
                .map(|(key, value)| (key.trim(), value.trim()))
                .collect(),
        )
    }

    fn get(&self, key: &str) -> Option<&'a str> {
        self.0
            .iter()
            .rev()
            .find(|(name, _)| *name == key)
            .map(|(_, value)| *value)
            .filter(|value| !value.is_empty())
    }

    fn once(&self) -> Result<(), Refusal> {
        let repeated = LINES_READ_ONCE
            .iter()
            .find(|key| self.0.iter().filter(|(name, _)| name == *key).count() > 1);
        match repeated {
            Some(key) => Err(verdict_refusal(format!("two {key}: lines"))),
            None => Ok(()),
        }
    }

    fn need(&self, key: &str) -> Result<&'a str, Refusal> {
        self.get(key)
            .ok_or_else(|| verdict_refusal(format!("no {key}: line")))
    }
}

fn ranking_of(value: &str, labels: &[Label]) -> Result<Vec<char>, Refusal> {
    let mut ranking: Vec<char> = Vec::new();
    for token in value.split(',').map(str::trim) {
        let mut chars = token.chars();
        let letter = chars
            .next()
            .filter(|letter| chars.next().is_none() && labels.contains(&Label::Option(*letter)));
        let Some(letter) = letter else {
            return Err(verdict_refusal(format!(
                "ranking adds {token}, which is not an option"
            )));
        };
        if ranking.contains(&letter) {
            return Err(verdict_refusal(format!("ranking repeats option {letter}")));
        }
        ranking.push(letter);
    }
    let missing = labels.iter().find_map(|label| match label {
        Label::Option(letter) if !ranking.contains(letter) => Some(*letter),
        Label::Option(_) | Label::Claim | Label::Negation => None,
    });
    match missing {
        Some(letter) => Err(verdict_refusal(format!("ranking misses option {letter}"))),
        None => Ok(ranking),
    }
}

impl Verdict {
    fn classified(text: &str) -> Verdict {
        let mut version = None;
        let read = last_verdict_block(text).map_err(why).and_then(|block| {
            let keys = Keys::of(&block);
            version = keys.get("version").map(str::to_owned);
            keys.once().map_err(why)?;
            decider::classification(|key| keys.get(key))
                .map(|(read, reason)| (read, reason.to_owned()))
        });
        let (classification, reason) = match read {
            Ok((read, reason)) => (Some(read), reason),
            Err(fault) => (None, fault),
        };
        Verdict {
            judgement: Judgement::Classify(classification),
            reason,
            weakest: String::new(),
            daniel: None,
            replaces: None,
            rests: None,
            version,
            text: text.to_owned(),
        }
    }

    pub fn parse(text: &str, packet: &Packet) -> Result<Verdict, Refusal> {
        match packet.mode() {
            Mode::Classify => return Ok(Verdict::classified(text)),
            Mode::Choose | Mode::Audit => {}
        }
        let judged = Verdict::judged(text, packet);
        if packet.grounds().is_none() {
            return judged;
        }
        let block = last_verdict_block(text).unwrap_or_default();
        let keys = Keys::of(&block);
        Ok(match keys.once().and(judged) {
            Ok(verdict) => Verdict {
                daniel: keys.get("daniel").map(str::to_owned),
                replaces: keys.get("replaces").map(ids_of),
                rests: keys.get("rests").map(ids_of),
                ..verdict
            },
            Err(refusal) => {
                let fault = why(refusal);
                Verdict {
                    judgement: Judgement::Unreadable,
                    reason: fault.clone(),
                    weakest: String::new(),
                    daniel: Some(fault),
                    replaces: None,
                    rests: None,
                    version: keys.get("version").map(str::to_owned),
                    text: text.to_owned(),
                }
            }
        })
    }

    fn judged(text: &str, packet: &Packet) -> Result<Verdict, Refusal> {
        let mode = packet.mode();
        let block = last_verdict_block(text)?;
        let keys = Keys::of(&block);
        let other_mode = match mode {
            Mode::Choose => keys.get("ranking").is_none() && keys.get("stronger").is_some(),
            Mode::Audit => keys.get("stronger").is_none() && keys.get("ranking").is_some(),
            Mode::Classify => false,
        };
        if other_mode {
            let theirs = match mode {
                Mode::Choose => Mode::Audit,
                Mode::Audit | Mode::Classify => Mode::Choose,
            };
            return Err(verdict_refusal(format!(
                "the verdict is {} but the packet's mode is {mode}",
                theirs.article()
            )));
        }
        let judgement = match mode {
            Mode::Choose => {
                let ranking = keys.need("ranking")?;
                let margin = keys.need("margin")?;
                keys.need("reason")?;
                keys.need("weakest")?;
                let ranking = ranking_of(ranking, &packet.labels())?;
                let margin = match margin {
                    "clear" => Margin::Clear,
                    "close" => Margin::Close,
                    other => {
                        return Err(verdict_refusal(format!(
                            "margin: {other} is not clear or close"
                        )));
                    }
                };
                Judgement::Choose { ranking, margin }
            }
            Mode::Audit => {
                let stronger = keys.need("stronger")?;
                keys.need("reason")?;
                keys.need("weakest")?;
                let stronger = match stronger {
                    "claim" => Stronger::Claim,
                    "negation" => Stronger::Negation,
                    "neither" => Stronger::Neither,
                    other => {
                        return Err(verdict_refusal(format!(
                            "stronger: {other} is not claim, negation or neither"
                        )));
                    }
                };
                Judgement::Audit { stronger }
            }
            Mode::Classify => Judgement::Classify(None),
        };
        Ok(Verdict {
            version: keys.get("version").map(str::to_owned),
            judgement,
            reason: keys.need("reason")?.to_owned(),
            weakest: keys.need("weakest")?.to_owned(),
            daniel: None,
            replaces: None,
            rests: None,
            text: text.to_owned(),
        })
    }

    #[must_use]
    pub fn judgement(&self) -> &Judgement {
        &self.judgement
    }

    #[must_use]
    pub fn reason(&self) -> &str {
        &self.reason
    }

    #[must_use]
    pub fn weakest(&self) -> &str {
        &self.weakest
    }

    #[must_use]
    pub fn daniel(&self) -> Option<&str> {
        self.daniel.as_deref()
    }

    #[must_use]
    pub fn replaces(&self) -> Option<Vec<&str>> {
        let ids = self.replaces.as_ref()?;
        Some(ids.iter().map(String::as_str).collect())
    }

    #[must_use]
    pub fn rests(&self) -> Option<Vec<&str>> {
        let ids = self.rests.as_ref()?;
        Some(ids.iter().map(String::as_str).collect())
    }

    #[must_use]
    pub fn version(&self) -> Option<&str> {
        self.version.as_deref()
    }

    #[must_use]
    pub fn text(&self) -> &str {
        &self.text
    }

    pub fn outcome(&self, label: &Label) -> Result<Outcome, Refusal> {
        match (&self.judgement, label) {
            (Judgement::Choose { margin, ranking }, Label::Option(letter)) => Ok(match margin {
                Margin::Close => Outcome::Split,
                Margin::Clear if ranking.first() == Some(letter) => Outcome::Holds,
                Margin::Clear => Outcome::Reversed,
            }),
            (Judgement::Audit { stronger }, Label::Claim) => Ok(match stronger {
                Stronger::Claim => Outcome::Holds,
                Stronger::Negation => Outcome::Reversed,
                Stronger::Neither => Outcome::Split,
            }),
            (Judgement::Audit { stronger }, Label::Negation) => Ok(match stronger {
                Stronger::Negation => Outcome::Holds,
                Stronger::Claim => Outcome::Reversed,
                Stronger::Neither => Outcome::Split,
            }),
            (Judgement::Choose { .. }, Label::Claim | Label::Negation)
            | (Judgement::Audit { .. }, Label::Option(_))
            | (
                Judgement::Classify(_) | Judgement::Unreadable,
                Label::Option(_) | Label::Claim | Label::Negation,
            ) => Err(Refusal::Label(format!(
                "label {label} is not one of the verdict's labels"
            ))),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecordFields {
    pub task: Option<TaskId>,
    pub session: String,
    pub role: Option<String>,
    pub model: Option<String>,
    pub recorded: Ts,
}

fn token_ok(name: &str, value: &str) -> Result<(), Refusal> {
    if value.is_empty() || value.chars().any(char::is_whitespace) {
        Err(record_refusal(format!(
            "{name}: is empty or holds white space"
        )))
    } else {
        Ok(())
    }
}

fn optional_token_ok(
    name: &str,
    value: Option<&str>,
    stands_for_none: &str,
) -> Result<(), Refusal> {
    match value {
        Some(value) => {
            token_ok(name, value)?;
            if value == stands_for_none {
                Err(record_refusal(format!(
                    "{name}: {value} stands for no {}",
                    name.to_lowercase()
                )))
            } else {
                Ok(())
            }
        }
        None => Ok(()),
    }
}

impl RecordFields {
    fn check(&self) -> Result<(), Refusal> {
        if self.task.as_ref() == Some(&TaskId::team()) {
            return Err(record_refusal("Task: team is not T<n>"));
        }
        token_ok("Session", &self.session)?;
        optional_token_ok("Role", self.role.as_deref(), NO_ROLE)?;
        optional_token_ok("Model", self.model.as_deref(), NO_MODEL)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Record {
    pub fields: RecordFields,
    pub packet: Packet,
    pub verdict: Verdict,
}

fn field<'a>(rest: &'a str, name: &str, after: &str) -> Result<(&'a str, &'a str), Refusal> {
    rest.strip_prefix(name)
        .and_then(|rest| rest.strip_prefix(": "))
        .and_then(|rest| rest.split_once('\n'))
        .ok_or_else(|| record_refusal(format!("no {name}: line after {after}")))
}

impl Record {
    pub fn new(
        fields: RecordFields,
        packet_text: &str,
        verdict_text: &str,
    ) -> Result<Record, Refusal> {
        let packet = Packet::parse(packet_text)?;
        let verdict = Verdict::parse(verdict_text, &packet)?;
        if packet_text.lines().any(|line| line == VERDICT_HEADING) {
            return Err(record_refusal("the packet holds a ## Verdict line"));
        }
        fields.check()?;
        Ok(Record {
            fields,
            packet,
            verdict,
        })
    }

    #[must_use]
    pub fn render(&self) -> String {
        let fields = &self.fields;
        format!(
            "{RECORD_HEADING}\n\nMode: {}\nTask: {}\nSession: {}\nRole: {}\nModel: {}\nRecorded: {}\n\n{PACKET_HEADING}\n\n{}{VERDICT_SEPARATOR}{}\n",
            self.packet.mode(),
            fields.task.as_ref().map_or(NO_TASK, TaskId::as_str),
            fields.session,
            fields.role.as_deref().unwrap_or(NO_ROLE),
            fields.model.as_deref().unwrap_or(NO_MODEL),
            fields.recorded,
            self.packet.text(),
            self.verdict.text(),
        )
    }

    pub fn parse(text: &str) -> Result<Record, Refusal> {
        let rest = text
            .strip_prefix(RECORD_HEADING)
            .and_then(|rest| rest.strip_prefix("\n\n"))
            .ok_or_else(|| record_refusal("no # Consult heading"))?;
        let (mode, rest) = field(rest, "Mode", "the heading")?;
        let (task, rest) = field(rest, "Task", "Mode:")?;
        let (session, rest) = field(rest, "Session", "Task:")?;
        let (role, rest) = field(rest, "Role", "Session:")?;
        let (model, rest) = field(rest, "Model", "Role:")?;
        let (recorded, rest) = field(rest, "Recorded", "Model:")?;
        let rest = rest
            .strip_prefix("\n## Packet\n\n")
            .ok_or_else(|| record_refusal("no ## Packet section"))?;
        let (packet_text, rest) = rest
            .split_once(VERDICT_SEPARATOR)
            .ok_or_else(|| record_refusal("no ## Verdict section"))?;
        let verdict_text = rest
            .strip_suffix('\n')
            .ok_or_else(|| record_refusal("it does not end in one new line"))?;
        let packet = Packet::parse(packet_text)?;
        if mode != packet.mode().as_str() {
            return Err(record_refusal(format!(
                "Mode: {mode} is not its packet's {}",
                packet.mode()
            )));
        }
        let verdict = Verdict::parse(verdict_text, &packet)?;
        let task = if task == NO_TASK {
            None
        } else {
            Some(
                task_of(task)
                    .ok_or_else(|| record_refusal(format!("Task: {task} is not T<n> or none")))?,
            )
        };
        let recorded = Ts::new(recorded).map_err(|_| {
            record_refusal(format!("Recorded: {recorded} is not a UTC time in seconds"))
        })?;
        let fields = RecordFields {
            task,
            session: session.to_owned(),
            role: (role != NO_ROLE).then(|| role.to_owned()),
            model: (model != NO_MODEL).then(|| model.to_owned()),
            recorded,
        };
        fields.check()?;
        Ok(Record {
            fields,
            packet,
            verdict,
        })
    }

    #[must_use]
    pub fn hash(&self) -> BodyHash {
        BodyHash::of(self.render().as_bytes())
    }

    #[must_use]
    pub fn reference(&self) -> String {
        ref_of(&self.hash())
    }
}

#[must_use]
pub fn ref_of(hash: &BodyHash) -> String {
    hash.as_str().chars().take(REF_LEN).collect()
}

pub fn resolve_ref<'a>(
    reference: &str,
    hashes: &'a [BodyHash],
) -> Result<Option<&'a BodyHash>, Refusal> {
    let shaped = (REF_LEN..=64).contains(&reference.len())
        && reference
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte));
    if !shaped {
        return Err(Refusal::Ref(format!(
            "ref {reference} is not {REF_LEN} or more lowercase hex characters"
        )));
    }
    let mut matching: Vec<&BodyHash> = hashes
        .iter()
        .filter(|hash| hash.as_str().starts_with(reference))
        .collect();
    matching.sort();
    matching.dedup();
    match matching.as_slice() {
        [] => Ok(None),
        [only] => Ok(Some(*only)),
        [_, _, ..] => Err(Refusal::Ref(format!(
            "ref {reference} names two consults: give more of it"
        ))),
    }
}

pub(crate) const RECOMMENDED: &str = "Recommended:";
pub(crate) const CONSULT: &str = "Consult:";
const PLAN_ASK: &str = "plan";
const RESEARCH: &str = "research";

#[must_use]
pub fn is_plan_ask(id: &str) -> bool {
    let Some(rest) = id.strip_prefix(PLAN_ASK) else {
        return false;
    };
    match rest.strip_prefix('-') {
        None => rest.bytes().all(|byte| byte.is_ascii_digit()),
        Some(word) => {
            word.bytes()
                .next()
                .is_some_and(|first| first.is_ascii_alphanumeric())
                && word
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || b"._-".contains(&byte))
        }
    }
}

#[must_use]
pub fn store_dir(task: Option<&TaskId>) -> String {
    task.map_or_else(
        || "consults".to_owned(),
        |task| format!("tasks/{}/consults", task.as_str()),
    )
}

#[must_use]
pub fn record_path(task: Option<&TaskId>, record: &BodyHash) -> String {
    format!("{}/{}.md", store_dir(task), record.as_str())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Consulted {
    pub record: BodyHash,
    pub task: Option<TaskId>,
    pub at: Ts,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Citation {
    pub record: BodyHash,
    pub recommends: String,
    pub at: Ts,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlanFile {
    pub name: String,
    pub modified: Ts,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Purpose {
    Ask { id: String },
    Handoff { kind: String },
}

impl Purpose {
    fn by(&self) -> String {
        match self {
            Purpose::Ask { id } => format!("ask {id}"),
            Purpose::Handoff { kind } => format!("handoff {kind}"),
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub struct Request<'a> {
    pub purpose: &'a Purpose,
    pub task: Option<&'a TaskId>,
    pub text: &'a str,
    pub report: Option<&'a str>,
    pub consulted: &'a [Consulted],
    pub cited: &'a [Citation],
    pub plan: &'a [PlanFile],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Attachment {
    pub record: BodyHash,
    pub path: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cited {
    pub task: Option<TaskId>,
    pub record: BodyHash,
    pub recommends: String,
    pub by: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Checked {
    pub text: String,
    pub attach: Vec<Attachment>,
    pub cited: Vec<Cited>,
}

fn lettered(subject: &Subject, letter: char) -> String {
    match subject {
        Subject::Choose { options, .. } => ('A'..='Z')
            .position(|candidate| candidate == letter)
            .and_then(|index| options.get(index))
            .map_or_else(|| letter.to_string(), |text| format!("{letter} ({text})")),
        Subject::Audit { .. } | Subject::Classify { .. } => letter.to_string(),
    }
}

struct Found<'a> {
    consulted: &'a Consulted,
    record: Record,
    label: Label,
}

struct Walk<'a, 'r> {
    request: &'r Request<'a>,
    read: &'r dyn Fn(&Consulted) -> Option<Vec<u8>>,
    problems: Vec<String>,
    found: Vec<Found<'a>>,
    attach: Vec<Attachment>,
    cited: Vec<Cited>,
    lines: usize,
}

pub fn check(
    request: &Request<'_>,
    read: &dyn Fn(&Consulted) -> Option<Vec<u8>>,
) -> Result<Checked, Vec<String>> {
    let mut walk = Walk {
        request,
        read,
        problems: Vec::new(),
        found: Vec::new(),
        attach: Vec::new(),
        cited: Vec::new(),
        lines: 0,
    };
    let text = walk.scan(request.text, "");
    if let Some(report) = request.report {
        walk.scan(report, "report ");
    }
    walk.needs();
    if walk.problems.is_empty() {
        Ok(Checked {
            text,
            attach: walk.attach,
            cited: walk.cited,
        })
    } else {
        let mut seen = Vec::new();
        for problem in walk.problems {
            if !seen.contains(&problem) {
                seen.push(problem);
            }
        }
        Err(seen)
    }
}

impl<'a> Walk<'a, '_> {
    fn scan(&mut self, text: &str, prefix: &str) -> String {
        let lines: Vec<&str> = text.split('\n').collect();
        let mut out: Vec<String> = Vec::with_capacity(lines.len());
        for (index, line) in lines.iter().enumerate() {
            let trimmed = line.trim_start();
            if trimmed.starts_with(RECOMMENDED) {
                let next = lines
                    .iter()
                    .skip(index + 1)
                    .find(|later| !later.trim().is_empty());
                if !next.is_some_and(|later| later.trim_start().starts_with(CONSULT)) {
                    self.problems.push(format!(
                        "{prefix}line {}: Recommended: has no Consult: line after it; run a consult by the consult skill and cite it",
                        index + 1
                    ));
                }
                out.push((*line).to_owned());
            } else if trimmed.starts_with(CONSULT) {
                let indent = line.strip_suffix(trimmed).unwrap_or_default();
                self.lines += 1;
                match self.consult(trimmed, prefix, index + 1) {
                    Some(rendered) => {
                        for rendered_line in rendered {
                            out.push(format!("{indent}{rendered_line}"));
                        }
                    }
                    None => out.push((*line).to_owned()),
                }
            } else {
                out.push((*line).to_owned());
            }
        }
        out.join("\n")
    }

    fn consult(&mut self, line: &str, prefix: &str, number: usize) -> Option<Vec<String>> {
        let rest = line.strip_prefix(CONSULT).unwrap_or(line);
        let parts: Vec<&str> = rest.split_whitespace().collect();
        let [reference, "recommends", label] = parts.as_slice() else {
            self.problems.push(format!(
                "{prefix}line {number}: Consult: is not Consult: <ref> recommends <label>"
            ));
            return None;
        };
        let found = self.resolve(reference, label)?;
        let label = found.label.to_string();
        let rendered = self.render(&found)?;
        self.remember(&found, &label);
        if !self.found.iter().any(|known| {
            known.consulted.record == found.consulted.record && known.label == found.label
        }) {
            self.found.push(found);
        }
        Some(rendered)
    }

    fn resolve(&mut self, reference: &str, label: &str) -> Option<Found<'a>> {
        let request = self.request;
        let hashes: Vec<BodyHash> = request
            .consulted
            .iter()
            .map(|consulted| consulted.record.clone())
            .collect();
        let hash = match resolve_ref(reference, &hashes) {
            Ok(Some(hash)) => hash.clone(),
            Ok(None) => {
                self.problems
                    .push(format!(
                        "consult {reference} is not a recorded consult; find its ref with team consult list --mine, or run a fresh consult by the consult skill"
                    ));
                return None;
            }
            Err(refusal) => {
                self.problems.push(refusal.to_string());
                return None;
            }
        };
        let consulted = request
            .consulted
            .iter()
            .find(|consulted| consulted.record == hash)?;
        if consulted.task.is_some() && consulted.task.as_ref() != request.task {
            let on = consulted.task.as_ref().map_or("team", TaskId::as_str);
            let allowed = request.task.map_or_else(
                || String::from("team"),
                |task| format!("{} or team", task.as_str()),
            );
            let fix = if request.task.is_some() {
                "run a consult for this task by the consult skill (a Task: line names it)"
            } else {
                "run a consult with no Task: line by the consult skill"
            };
            self.problems.push(format!(
                "consult {reference} is on {on}, which is not {allowed}; {fix}"
            ));
            return None;
        }
        let bytes = (self.read)(consulted);
        if bytes
            .as_ref()
            .is_none_or(|bytes| BodyHash::of(bytes) != hash)
        {
            self.problems.push(match bytes {
                None => format!("record {reference} has no file; run a fresh consult"),
                Some(_) => format!(
                    "record {reference} does not match its hash: it was changed by hand; run a fresh consult"
                ),
            });
            return None;
        }
        let record = bytes
            .and_then(|bytes| String::from_utf8(bytes).ok())
            .ok_or_else(|| record_refusal("it is not text"))
            .and_then(|text| Record::parse(&text));
        let record = match record {
            Ok(record) => record,
            Err(refusal) => {
                self.problems
                    .push(format!("record {reference} is not readable: {refusal}"));
                return None;
            }
        };
        match record.packet.mode() {
            Mode::Classify => {
                self.problems.push(format!(
                    "consult {reference} is a classifier's record, which no Consult: line cites; cite the consultant's verdict on the question"
                ));
                return None;
            }
            Mode::Choose | Mode::Audit => {}
        }
        match record.verdict.judgement() {
            Judgement::Unreadable => {
                self.problems.push(format!(
                    "consult {reference} has no readable verdict ({}), which no Consult: line cites; run a fresh consult by the consult skill",
                    record.verdict.reason()
                ));
                return None;
            }
            Judgement::Choose { .. } | Judgement::Audit { .. } | Judgement::Classify(_) => {}
        }
        let label_value = match Label::parse(label, &record.packet) {
            Ok(value) => value,
            Err(refusal) => {
                self.problems
                    .push(format!("consult {reference}: {refusal}"));
                return None;
            }
        };
        if let Some(old) = request
            .cited
            .iter()
            .find(|cited| cited.record == hash && cited.recommends != label_value.to_string())
        {
            self.problems.push(format!(
                "consult {reference} was cited for {} at {}; the recommendation changed, so it needs a fresh consult",
                old.recommends, old.at
            ));
            return None;
        }
        if let Some(old) = self
            .cited
            .iter()
            .find(|cited| cited.record == hash && cited.recommends != label_value.to_string())
        {
            self.problems.push(format!(
                "consult {reference} is cited for {} and {label_value} in this text; the recommendation changed, so it needs a fresh consult",
                old.recommends
            ));
            return None;
        }
        Some(Found {
            consulted,
            record,
            label: label_value,
        })
    }

    fn remember(&mut self, found: &Found<'_>, label: &str) {
        let hash = &found.consulted.record;
        if !self.attach.iter().any(|attached| attached.record == *hash) {
            self.attach.push(Attachment {
                record: hash.clone(),
                path: record_path(found.consulted.task.as_ref(), hash),
            });
        }
        if !self
            .cited
            .iter()
            .any(|cited| cited.record == *hash && cited.recommends == label)
        {
            self.cited.push(Cited {
                task: self.request.task.cloned(),
                record: hash.clone(),
                recommends: label.to_owned(),
                by: self.request.purpose.by(),
            });
        }
    }

    fn render(&mut self, found: &Found<'_>) -> Option<Vec<String>> {
        let verdict = &found.record.verdict;
        let outcome = match verdict.outcome(&found.label) {
            Ok(outcome) => outcome,
            Err(refusal) => {
                self.problems.push(refusal.to_string());
                return None;
            }
        };
        let mut lines = vec![format!(
            "Consulted ({}): {outcome}; weakest point: {}; record {} (attached)",
            found.record.packet.mode(),
            verdict.weakest(),
            record_path(found.consulted.task.as_ref(), &found.consulted.record)
        )];
        let side = match (outcome, verdict.judgement()) {
            (Outcome::Holds, _) => None,
            (Outcome::Reversed, Judgement::Choose { ranking, .. }) => {
                ranking.first().map(|first| {
                    format!(
                        "ranks {} first",
                        lettered(found.record.packet.subject(), *first)
                    )
                })
            }
            (Outcome::Split, Judgement::Choose { ranking, .. }) => match ranking.as_slice() {
                [first, second, ..] => Some(format!(
                    "{} and {} are close",
                    lettered(found.record.packet.subject(), *first),
                    lettered(found.record.packet.subject(), *second)
                )),
                _ => None,
            },
            (Outcome::Reversed, Judgement::Audit { stronger }) => Some(match stronger {
                Stronger::Claim => String::from("the claim is stronger"),
                Stronger::Negation | Stronger::Neither => String::from("the negation is stronger"),
            }),
            (Outcome::Split, Judgement::Audit { .. }) => {
                Some(String::from("neither side is stronger"))
            }
            (
                Outcome::Reversed | Outcome::Split,
                Judgement::Classify(_) | Judgement::Unreadable,
            ) => None,
        };
        if let Some(side) = side {
            lines.push(format!("Consultant: {side}, because {}", verdict.reason()));
        }
        Some(lines)
    }

    fn needs(&mut self) {
        let request = self.request;
        match request.purpose {
            Purpose::Handoff { kind } if kind == RESEARCH && self.lines == 0 => {
                self.problems.push(String::from(
                    "a research hand-off needs at least one Consult: line; run a consult by the consult skill and cite it",
                ));
            }
            Purpose::Ask { id } if is_plan_ask(id) => self.needs_audit(id),
            Purpose::Ask { .. } | Purpose::Handoff { .. } => {}
        }
    }

    fn needs_audit(&mut self, id: &str) {
        let audits: Vec<&Found<'_>> = self
            .found
            .iter()
            .filter(|found| {
                found.record.packet.mode() == Mode::Audit && found.label == Label::Claim
            })
            .collect();
        let Some(newest) = audits.iter().max_by_key(|found| found.consulted.at.clone()) else {
            self.problems.push(format!(
                "plan ask {id} needs a Consult: line of an audit that recommends claim; audit the plan by the consult skill and cite it"
            ));
            return;
        };
        let Some(latest) = self
            .request
            .plan
            .iter()
            .max_by_key(|file| file.modified.clone())
        else {
            return;
        };
        if newest.consulted.at < latest.modified {
            self.problems.push(format!(
                "the plan's {} changed at {}, after consult {} at {}: audit the plan again",
                latest.name,
                latest.modified,
                ref_of(&newest.consulted.record),
                newest.consulted.at
            ));
        }
    }
}
