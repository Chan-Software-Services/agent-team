use std::fmt;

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
}

impl Mode {
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Mode::Choose => "choose",
            Mode::Audit => "audit",
        }
    }

    fn article(self) -> &'static str {
        match self {
            Mode::Choose => "a choose's",
            Mode::Audit => "an audit's",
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
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Packet {
    task: Option<TaskId>,
    subject: Subject,
    text: String,
}

fn value_of<'a>(lines: &[&'a str], key: &str) -> Option<&'a str> {
    lines
        .iter()
        .find_map(|line| line.strip_prefix(key))
        .map(str::trim)
        .filter(|value| !value.is_empty())
}

fn option_line(line: &str) -> Option<(char, &str)> {
    let letter = line.chars().next().filter(char::is_ascii_uppercase)?;
    let text = line.get(1..)?.strip_prefix(". ")?.trim();
    (!text.is_empty()).then_some((letter, text))
}

fn options_of(lines: &[&str]) -> Result<Vec<String>, Refusal> {
    let start = lines
        .iter()
        .position(|line| line.trim() == "Options:")
        .ok_or_else(|| packet_refusal("no Options: line"))?;
    let listed: Vec<(char, &str)> = lines
        .iter()
        .skip(start + 1)
        .map_while(|line| option_line(line))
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
            Some(_) | None => {
                return Err(packet_refusal(
                    "the first line is not Mode: choose or Mode: audit",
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
    pub fn labels(&self) -> Vec<Label> {
        match &self.subject {
            Subject::Choose { options, .. } => {
                ('A'..='Z').take(options.len()).map(Label::Option).collect()
            }
            Subject::Audit { .. } => vec![Label::Claim, Label::Negation],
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

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Judgement {
    Choose { ranking: Vec<char>, margin: Margin },
    Audit { stronger: Stronger },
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
    text: String,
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
    pub fn parse(text: &str, packet: &Packet) -> Result<Verdict, Refusal> {
        let block = last_verdict_block(text)?;
        let keys = Keys::of(&block);
        let mode = packet.mode();
        let other_mode = match mode {
            Mode::Choose => keys.get("ranking").is_none() && keys.get("stronger").is_some(),
            Mode::Audit => keys.get("stronger").is_none() && keys.get("ranking").is_some(),
        };
        if other_mode {
            let theirs = match mode {
                Mode::Choose => Mode::Audit,
                Mode::Audit => Mode::Choose,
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
        };
        Ok(Verdict {
            judgement,
            reason: keys.need("reason")?.to_owned(),
            weakest: keys.need("weakest")?.to_owned(),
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
            | (Judgement::Audit { .. }, Label::Option(_)) => Err(Refusal::Label(format!(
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
