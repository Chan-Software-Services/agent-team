use std::collections::BTreeSet;
use std::error::Error;
use std::fmt;

use jiff::Timestamp;
use serde::Deserialize;
use serde_json::Value;

use crate::consult::{self, Label, Mode, Packet};
use crate::decider::{self, Current, Facts, Inputs, Question, Reading, Route, Undo};
use crate::ids::TaskId;
use crate::{preference, time};

const TASK_LINE: &str = "Task:";
const MUST_KINDS: std::ops::RangeInclusive<u64> = 1..=5;
const DAY_LEN: usize = "2026-01-01".len();
const ID_MARKS: &str = "._-";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Answer {
    Label(Label),
    Other,
    Unrecorded,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Group {
    Look,
    Handover,
    Unmarked,
}

#[derive(Debug, Clone)]
pub struct Case {
    pub id: String,
    pub facts: Facts,
    pub project: String,
    pub question: Question,
    pub recommended: Label,
    pub asked: Timestamp,
    pub answered: Option<Timestamp>,
    pub daniel: Answer,
    pub must: Option<u8>,
    pub undo: Undo,
    pub seen: bool,
    pub turned: bool,
    pub group: Group,
    pub preferences: Vec<String>,
    pub question_text: String,
    judge: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Packets {
    pub classifier: String,
    pub judge: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refused {
    pub line: usize,
    pub why: Fault,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fault {
    NotACase(String),
    SecondId(String),
    Id(String),
    Task(String),
    Time {
        field: &'static str,
        text: String,
    },
    AnsweredEarly(String),
    PlanSpoken,
    Question,
    Packet(consult::Refusal),
    PacketMode(Mode),
    Unlettered,
    Label {
        field: &'static str,
        text: String,
        labels: Vec<Label>,
    },
    NoRecommendation(Label),
    Turned,
    Must(String),
    Undo(String),
    Group(String),
    Entries(Unlike),
    EarlierScore,
    Tokens(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Unlike {
    Extra(String),
    Lacking(String),
    Order,
}

impl fmt::Display for Fault {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Fault::NotACase(why) => formatter.write_str(why),
            Fault::Tokens(why) => write!(formatter, "the tokens file: {why}"),
            Fault::SecondId(id) => write!(formatter, "a second case with the id {id}"),
            Fault::Id(id) => write!(
                formatter,
                "id: {id} is not letters, digits, {ID_MARKS} with no leading dot"
            ),
            Fault::Task(task) => write!(formatter, "task: {task} is not T<n> or team"),
            Fault::Time { field, text } => {
                write!(formatter, "{field}: {text} is not YYYY-MM-DDTHH:MM:SSZ")
            }
            Fault::AnsweredEarly(text) => {
                write!(formatter, "answered: {text} is before asked")
            }
            Fault::PlanSpoken => formatter
                .write_str("ask: plan_spoken is for a plan case, and each plan case has it"),
            Fault::Question => formatter.write_str("question: it is not one question"),
            Fault::Packet(why) => write!(formatter, "judge_packet: {why}"),
            Fault::PacketMode(mode) => {
                write!(formatter, "judge_packet: it is not a Mode: {mode} packet")
            }
            Fault::Unlettered => formatter.write_str("question: it has no lettered options"),
            Fault::Label {
                field,
                text,
                labels,
            } => {
                let names: Vec<String> = labels.iter().map(Label::to_string).collect();
                write!(
                    formatter,
                    "{field}: {text} is not one of {}",
                    names.join(", ")
                )
            }
            Fault::NoRecommendation(label) => write!(
                formatter,
                "question: it has no one {} line that names {label}",
                consult::RECOMMENDED
            ),
            Fault::Turned => {
                formatter.write_str("a turned case has daniel: none and an empty answered")
            }
            Fault::Must(value) => write!(formatter, "must: {value} is not 1 to 5 or none"),
            Fault::Undo(undo) => write!(formatter, "undo: {undo} is not task, later or never"),
            Fault::Group(group) => {
                write!(formatter, "group: {group} is not look, handover or none")
            }
            Fault::Entries(unlike) => {
                write!(formatter, "judge_packet: its Preferences: section {unlike}")
            }
            Fault::EarlierScore => {
                formatter.write_str("the earlier score: it holds no table of where each case went")
            }
        }
    }
}

impl fmt::Display for Unlike {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Unlike::Extra(line) => write!(
                formatter,
                "holds {line}, which is no entry of the project said before the day asked"
            ),
            Unlike::Lacking(line) => write!(formatter, "lacks {line}"),
            Unlike::Order => {
                formatter.write_str("does not list the entries once each, in the file's order")
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refusals {
    pub lines: Vec<Refused>,
}

impl fmt::Display for Refusals {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let lines: Vec<String> = self
            .lines
            .iter()
            .map(|refused| format!("line {}: {}", refused.line, refused.why))
            .collect();
        formatter.write_str(&lines.join("\n"))
    }
}

impl Error for Refusals {}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Written {
    id: String,
    ask: WrittenAsk,
    task: String,
    project: String,
    asked: String,
    question: String,
    recommended: String,
    answered: String,
    daniel: String,
    must: Value,
    undo: String,
    seen: bool,
    turned: bool,
    group: String,
    judge_packet: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WrittenAsk {
    id: String,
    path: String,
    script: bool,
    ops: bool,
    held: bool,
    plan_spoken: Option<bool>,
}

impl Case {
    #[must_use]
    pub fn packets(&self, test: &TaskId) -> Packets {
        let judge = with_task(&self.judge, test);
        let classifier = decider::classify_packet(
            test,
            &self.project,
            &self.question.id(&self.facts.id),
            &self.question.text,
            Some(&judge),
        );
        Packets { classifier, judge }
    }

    #[must_use]
    pub fn is_plan(&self) -> bool {
        consult::is_plan_ask(&self.facts.id)
    }

    #[must_use]
    pub fn stopped_by_rule_1(&self) -> Option<String> {
        let none = Current {
            mark: "",
            model: None,
        };
        let unrecorded = Inputs {
            question: &self.question,
            facts: &self.facts,
            packet: "",
            classifier: none,
            consultant: none,
            records: &[],
            cite: None,
            judged: &[],
            preferences: &[],
            reading: Reading::Live,
        };
        match decider::route(&unrecorded) {
            Route::Daniel { rule: 1, why } => Some(why),
            Route::Daniel { .. } | Route::Judge { .. } => None,
        }
    }
}

fn with_task(packet: &str, task: &TaskId) -> String {
    let lines: Vec<&str> = packet.split_inclusive('\n').collect();
    let mut filled = lines
        .iter()
        .enumerate()
        .filter(|(_, line)| !line.trim().is_empty());
    let mode = filled.next().map(|(at, _)| at);
    let had = filled
        .next()
        .filter(|(_, line)| line.starts_with(TASK_LINE))
        .map(|(at, _)| at);
    let task_line = format!("{TASK_LINE} {}\n", task.as_str());
    lines
        .iter()
        .enumerate()
        .map(|(at, line)| match had {
            Some(had) if at == had => task_line.clone(),
            None if mode == Some(at) => format!("{line}{task_line}"),
            Some(_) | None => (*line).to_owned(),
        })
        .collect()
}

pub fn read(file: &str, preferences: &str) -> Result<Vec<Case>, Refusals> {
    let mut cases = Vec::new();
    let mut refused = Vec::new();
    let mut ids = BTreeSet::new();
    for (line, text) in (1..).zip(file.lines()) {
        if text.trim().is_empty() {
            continue;
        }
        match case(text, preferences) {
            Ok(case) if ids.insert(case.id.clone()) => cases.push(case),
            Ok(case) => refused.push(Refused {
                line,
                why: Fault::SecondId(case.id),
            }),
            Err(why) => refused.push(Refused { line, why }),
        }
    }
    if refused.is_empty() {
        Ok(cases)
    } else {
        Err(Refusals { lines: refused })
    }
}

fn case(text: &str, preferences: &str) -> Result<Case, Fault> {
    let written: Written =
        serde_json::from_str(text).map_err(|why| Fault::NotACase(why.to_string()))?;
    let id = file_name(written.id)?;
    let task = TaskId::new(&written.task).map_err(|_| Fault::Task(written.task.clone()))?;
    let asked = utc("asked", &written.asked)?;
    let answered = Some(written.answered.as_str())
        .filter(|answered| !answered.is_empty())
        .map(|answered| utc("answered", answered))
        .transpose()?;
    if answered.is_some_and(|answered| answered < asked) {
        return Err(Fault::AnsweredEarly(written.answered));
    }
    let plan = consult::is_plan_ask(&written.ask.id);
    if plan != written.ask.plan_spoken.is_some() {
        return Err(Fault::PlanSpoken);
    }
    let question = one_question(&written.question)?;
    let packet = Packet::parse(&written.judge_packet).map_err(Fault::Packet)?;
    let mode = if plan { Mode::Audit } else { Mode::Choose };
    if packet.mode() != mode {
        return Err(Fault::PacketMode(mode));
    }
    let labels = if plan {
        vec![Label::Claim]
    } else {
        lettered(&question)?
    };
    let recommended = label("recommended", &written.recommended, &labels)?;
    if !plan {
        names_recommended(&question, &recommended)?;
    }
    let daniel = match written.daniel.as_str() {
        "none" => Answer::Unrecorded,
        "other" => Answer::Other,
        answer => Answer::Label(label("daniel", answer, &labels)?),
    };
    if written.turned && (daniel != Answer::Unrecorded || answered.is_some()) {
        return Err(Fault::Turned);
    }
    let must = must(&written.must)?;
    let undo = match written.undo.as_str() {
        "task" => Undo::Task,
        "later" => Undo::Later,
        "never" => Undo::Never,
        other => return Err(Fault::Undo(other.to_owned())),
    };
    let group = match written.group.as_str() {
        "look" => Group::Look,
        "handover" => Group::Handover,
        "none" => Group::Unmarked,
        other => return Err(Fault::Group(other.to_owned())),
    };
    let preferences = entries_before(preferences, &written.project, &written.asked);
    same_entries(&written.judge_packet, &preferences)?;
    let facts = Facts {
        task: Some(task).filter(|task| !task.is_team()),
        id: written.ask.id,
        path: Some(written.ask.path).filter(|path| !path.is_empty()),
        script: written.ask.script,
        ops: written.ask.ops,
        held: written.ask.held,
        plan_spoken: written.ask.plan_spoken.unwrap_or_default(),
        daniels: Vec::new(),
        unrouted: Vec::new(),
        overturned: Vec::new(),
    };
    Ok(Case {
        id,
        facts,
        project: written.project,
        question,
        recommended,
        asked,
        answered,
        daniel,
        must,
        undo,
        seen: written.seen,
        turned: written.turned,
        group,
        preferences,
        question_text: written.question,
        judge: written.judge_packet,
    })
}

fn file_name(id: String) -> Result<String, Fault> {
    let plain = id
        .chars()
        .all(|char| char.is_ascii_alphanumeric() || ID_MARKS.contains(char));
    if plain && !id.is_empty() && !id.starts_with('.') {
        Ok(id)
    } else {
        Err(Fault::Id(id))
    }
}

fn utc(field: &'static str, text: &str) -> Result<Timestamp, Fault> {
    time::utc(text).ok_or_else(|| Fault::Time {
        field,
        text: text.to_owned(),
    })
}

fn one_question(text: &str) -> Result<Question, Fault> {
    let mut questions = decider::questions(text).into_iter();
    match (questions.next(), questions.next()) {
        (Some(question), None) => Ok(question),
        (None, _) | (Some(_), Some(_)) => Err(Fault::Question),
    }
}

fn lettered(question: &Question) -> Result<Vec<Label>, Fault> {
    if question.options.is_empty() {
        return Err(Fault::Unlettered);
    }
    Ok(question
        .options
        .iter()
        .map(|choice| Label::Option(choice.letter))
        .collect())
}

fn label(field: &'static str, text: &str, labels: &[Label]) -> Result<Label, Fault> {
    labels
        .iter()
        .copied()
        .find(|label| label.to_string() == text)
        .ok_or_else(|| Fault::Label {
            field,
            text: text.to_owned(),
            labels: labels.to_vec(),
        })
}

fn names_recommended(question: &Question, label: &Label) -> Result<(), Fault> {
    if decider::recommends(question, &label.to_string()) {
        Ok(())
    } else {
        Err(Fault::NoRecommendation(*label))
    }
}

fn must(value: &Value) -> Result<Option<u8>, Fault> {
    if value.as_str() == Some("none") {
        return Ok(None);
    }
    value
        .as_u64()
        .filter(|kind| MUST_KINDS.contains(kind))
        .and_then(|kind| u8::try_from(kind).ok())
        .map(Some)
        .ok_or_else(|| Fault::Must(value.to_string()))
}

pub(crate) fn day(stamp: &str) -> &str {
    stamp.get(..DAY_LEN).unwrap_or(stamp)
}

fn entries_before(file: &str, project: &str, asked: &str) -> Vec<String> {
    let asked_day = day(asked);
    preference::listed_lines(file, Some(project), None)
        .into_iter()
        .filter(|entry| preference::said_day(entry).is_some_and(|said| said < asked_day))
        .map(|entry| entry.trim_end().to_owned())
        .collect()
}

fn same_entries(packet: &str, entries: &[String]) -> Result<(), Fault> {
    let quoted = consult::quoted_preferences(packet);
    if quoted == entries {
        return Ok(());
    }
    let extra = quoted.iter().find(|line| !entries.contains(line));
    let lacked = entries.iter().find(|line| !quoted.contains(line));
    let unlike = match (extra, lacked) {
        (Some(line), _) => Unlike::Extra(line.to_string()),
        (None, Some(line)) => Unlike::Lacking(line.clone()),
        (None, None) => Unlike::Order,
    };
    Err(Fault::Entries(unlike))
}
