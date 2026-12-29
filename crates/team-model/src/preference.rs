use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use toml::{Table, Value};

use crate::decider::PERMANENT;
use crate::event::PreferenceTopic;
use crate::proof::date_ok;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    In,
    Out,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reading {
    pub verdicts: BTreeMap<u32, Verdict>,
    pub bare: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Unreadable {
    NoForm,
    NotListed(u32),
    InAndOut(u32),
    NumbersAlone,
    CoversEvery,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unread {
    pub clause: String,
    pub why: Unreadable,
}

impl fmt::Display for Unread {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let clause = &self.clause;
        match self.why {
            Unreadable::NoForm => write!(formatter, "\"{clause}\" is in none of the forms"),
            Unreadable::NotListed(number) => write!(
                formatter,
                "\"{clause}\" names {number}, which this list does not hold"
            ),
            Unreadable::InAndOut(number) => {
                write!(formatter, "\"{clause}\" puts {number} both in and out")
            }
            Unreadable::NumbersAlone => write!(
                formatter,
                "\"{clause}\" is numbers alone, which could go with more than one clause or with none"
            ),
            Unreadable::CoversEvery => write!(
                formatter,
                "\"{clause}\" stands with a clause that covers every entry, which only numbers put out may"
            ),
        }
    }
}

type Span = (u32, u32);

#[derive(Debug, Clone)]
enum Scope {
    Named(Vec<Span>),
    Every(Vec<Span>),
    Rest,
}

#[derive(Debug, Clone)]
struct Form {
    scope: Scope,
    verdict: Verdict,
    text: String,
    opens_with_numbers: bool,
    closes_with_numbers: bool,
}

enum Clause {
    Numbers { spans: Vec<Span>, text: String },
    Form(Form),
}

fn unread(clause: &str, why: Unreadable) -> Unread {
    Unread {
        clause: clause.to_owned(),
        why,
    }
}

fn number(word: &str) -> Option<u32> {
    if word.bytes().all(|byte| byte.is_ascii_digit()) {
        word.parse().ok()
    } else {
        None
    }
}

fn span(word: &str) -> Option<Span> {
    match word.split_once('-') {
        Some((from, to)) => {
            let (from, to) = (number(from)?, number(to)?);
            (from <= to).then_some((from, to))
        }
        None => number(word).map(|one| (one, one)),
    }
}

fn spans(words: &[&str]) -> Option<Vec<Span>> {
    match words {
        [one] => span(one).map(|found| vec![found]),
        [one, "and", rest @ ..] => {
            let mut found = vec![span(one)?];
            found.extend(spans(rest)?);
            Some(found)
        }
        _ => None,
    }
}

fn verdict_of(word: &str) -> Option<Verdict> {
    match word {
        "yes" => Some(Verdict::In),
        "no" | "drop" => Some(Verdict::Out),
        _ => None,
    }
}

fn every(words: &[&str]) -> Option<(Verdict, Vec<Span>, bool)> {
    let (verdict, rest) = match words {
        ["yes", "to", "all", rest @ ..] | ["all", "yes", rest @ ..] => (Verdict::In, rest),
        ["all" | "yes", rest @ ..] => (Verdict::In, rest),
        ["no", "to", "all"] | ["none" | "no"] => return Some((Verdict::Out, Vec::new(), false)),
        _ => return None,
    };
    match rest {
        [] => Some((verdict, Vec::new(), false)),
        ["but" | "except", excepted @ ..] => Some((verdict, spans(excepted)?, true)),
        _ => None,
    }
}

fn form(words: &[&str]) -> Option<(Scope, Verdict, bool, bool)> {
    if let Some((verdict, excepted, closes)) = every(words) {
        return Some((Scope::Every(excepted), verdict, false, closes));
    }
    if let ["the", "rest", word @ ("yes" | "no")] | ["others", word @ ("yes" | "no")] = words {
        return Some((Scope::Rest, verdict_of(word)?, false, false));
    }
    if let [first, rest @ ..] = words
        && let Some(verdict) = verdict_of(first)
    {
        return Some((Scope::Named(spans(rest)?), verdict, false, true));
    }
    let (last, rest) = words.split_last()?;
    Some((Scope::Named(spans(rest)?), verdict_of(last)?, true, false))
}

fn clauses(message: &str) -> Result<Vec<Clause>, Unread> {
    message
        .split([',', ';', '.', '\n', '\r'])
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(|text| {
            let lowered = text.to_lowercase();
            let words: Vec<&str> = lowered.split_whitespace().collect();
            if let Some(spans) = spans(&words) {
                return Ok(Clause::Numbers {
                    spans,
                    text: text.to_owned(),
                });
            }
            let (scope, verdict, opens_with_numbers, closes_with_numbers) =
                form(&words).ok_or_else(|| unread(text, Unreadable::NoForm))?;
            Ok(Clause::Form(Form {
                scope,
                verdict,
                text: text.to_owned(),
                opens_with_numbers,
                closes_with_numbers,
            }))
        })
        .collect()
}

fn add(scope: &mut Scope, more: Vec<Span>) {
    match scope {
        Scope::Named(spans) | Scope::Every(spans) => spans.extend(more),
        Scope::Rest => {}
    }
}

fn is_bare(text: &str) -> bool {
    text.eq_ignore_ascii_case("yes") || text.eq_ignore_ascii_case("no")
}

fn joined(clauses: Vec<Clause>) -> Result<Vec<Form>, Unread> {
    let mut forms: Vec<Form> = Vec::new();
    let mut alone: Option<(Vec<Span>, String)> = None;
    for clause in clauses {
        match clause {
            Clause::Numbers { spans, text } => match &mut alone {
                Some((held, _)) => held.extend(spans),
                None => alone = Some((spans, text)),
            },
            Clause::Form(mut next) => {
                if let Some((spans, text)) = alone.take() {
                    let ambiguous = || unread(&text, Unreadable::NumbersAlone);
                    let before = forms.last_mut();
                    if before.as_ref().is_some_and(|form| is_bare(&form.text)) {
                        return Err(ambiguous());
                    }
                    match before.filter(|form| form.closes_with_numbers) {
                        Some(form) if !next.opens_with_numbers => add(&mut form.scope, spans),
                        None if next.opens_with_numbers => add(&mut next.scope, spans),
                        Some(_) | None => return Err(ambiguous()),
                    }
                }
                forms.push(next);
            }
        }
    }
    if let Some((spans, text)) = alone {
        match forms.last_mut().filter(|form| form.closes_with_numbers) {
            Some(form) => add(&mut form.scope, spans),
            None => return Err(unread(&text, Unreadable::NumbersAlone)),
        }
    }
    Ok(forms)
}

fn only_numbers_beside_every(forms: &[Form]) -> Result<(), Unread> {
    let Some(anchor) = forms
        .iter()
        .position(|form| matches!(form.scope, Scope::Every(_)))
    else {
        return Ok(());
    };
    let offender = forms.iter().enumerate().find(|(index, form)| {
        let puts_out = match form.scope {
            Scope::Named(_) => form.verdict == Verdict::Out,
            Scope::Every(_) | Scope::Rest => false,
        };
        *index != anchor && !puts_out
    });
    match offender {
        Some((_, form)) => Err(unread(&form.text, Unreadable::CoversEvery)),
        None => Ok(()),
    }
}

fn put(
    verdicts: &mut BTreeMap<u32, Verdict>,
    number: u32,
    verdict: Verdict,
    clause: &str,
) -> Result<(), Unread> {
    match verdicts.insert(number, verdict) {
        Some(before) if before != verdict => Err(unread(clause, Unreadable::InAndOut(number))),
        Some(_) | None => Ok(()),
    }
}

pub fn read_answer(
    message: &str,
    listed: &BTreeSet<u32>,
    settled: &BTreeSet<u32>,
) -> Result<Reading, Unread> {
    let forms = joined(clauses(message)?)?;
    let [first, others @ ..] = forms.as_slice() else {
        return Err(unread("", Unreadable::NoForm));
    };
    let bare = others.is_empty() && is_bare(&first.text);
    only_numbers_beside_every(&forms)?;
    let mut verdicts = BTreeMap::new();
    for form in &forms {
        let (spans, verdict) = match &form.scope {
            Scope::Named(spans) => (spans, form.verdict),
            Scope::Every(excepted) => (excepted, Verdict::Out),
            Scope::Rest => continue,
        };
        for &(from, to) in spans {
            for number in from..=to {
                if !listed.contains(&number) {
                    return Err(unread(&form.text, Unreadable::NotListed(number)));
                }
                put(&mut verdicts, number, verdict, &form.text)?;
            }
        }
    }
    let mut filled: BTreeMap<u32, Verdict> = BTreeMap::new();
    for form in &forms {
        let takes_settled = match form.scope {
            Scope::Every(_) => true,
            Scope::Rest => false,
            Scope::Named(_) => continue,
        };
        for &number in listed.iter().filter(|number| {
            !verdicts.contains_key(number) && (takes_settled || !settled.contains(number))
        }) {
            put(&mut filled, number, form.verdict, &form.text)?;
        }
    }
    verdicts.extend(filled);
    Ok(Reading { verdicts, bare })
}

pub const TEXT_CHARACTERS: usize = 200;
pub const WORDS_CHARACTERS: usize = 300;
pub const SOURCE_CHARACTERS: usize = 200;
pub const EVERY_PROJECT: &str = "all";
pub const SET_ENTRIES: usize = 60;
pub const ASK_PREFIX: &str = "preferences-";
const TABLES: &str = "preference";
const CONTENT_KEYS: &[&str] = &[
    "topic",
    "projects",
    "text",
    "words",
    "said",
    "source",
    "replaces",
    "permanent",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct PreferenceId(u32);

impl PreferenceId {
    #[must_use]
    pub fn new(number: u32) -> PreferenceId {
        PreferenceId(number)
    }

    #[must_use]
    pub fn parse(text: &str) -> Option<PreferenceId> {
        let digits = text.strip_prefix('P')?;
        number(digits)
            .filter(|found| *found > 0 && found.to_string() == digits)
            .map(PreferenceId)
    }

    #[must_use]
    pub fn number(self) -> u32 {
        self.0
    }
}

impl fmt::Display for PreferenceId {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "P{}", self.0)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Content {
    pub topic: PreferenceTopic,
    pub projects: Vec<String>,
    pub text: String,
    pub words: String,
    pub said: String,
    pub source: String,
    pub replaces: Option<PreferenceId>,
    pub permanent: bool,
}

impl Content {
    #[must_use]
    pub fn shown_text(&self) -> String {
        shown_text(&self.text, self.permanent)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Proposal {
    Enter(Content),
    Retire(PreferenceId),
}

impl Proposal {
    #[must_use]
    pub fn old(&self) -> Option<PreferenceId> {
        match self {
            Proposal::Enter(content) => content.replaces,
            Proposal::Retire(old) => Some(*old),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fault {
    NotToml(String),
    NoTables,
    NoKeyOfTheFile(String),
    NotATable,
    NoKey(String),
    Missing(&'static str),
    NotAString(&'static str),
    PermanentNotABoolean,
    PermanentWithoutWords,
    MarkedText,
    Topic(String),
    Projects,
    NoProject(String),
    AllAndOthers,
    Empty(&'static str),
    Lines(&'static str),
    TooLong(&'static str, usize),
    Said,
    SaidInSource,
    NotAnId(&'static str),
    NotAlone(String),
}

impl fmt::Display for Fault {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Fault::NotToml(why) => write!(formatter, "the file is not TOML: {why}"),
            Fault::NoTables => formatter.write_str("the file holds no [[preference]] table"),
            Fault::NoKeyOfTheFile(key) => write!(
                formatter,
                "{key} is no key of the file, which holds [[preference]] tables"
            ),
            Fault::NotATable => formatter.write_str("it is not a table"),
            Fault::NoKey(key) => write!(formatter, "{key} is no key of a preference"),
            Fault::Missing(key) => write!(formatter, "{key} is missing"),
            Fault::NotAString(key) => write!(formatter, "{key} is not a string"),
            Fault::PermanentNotABoolean => formatter.write_str("permanent is not true or false"),
            Fault::PermanentWithoutWords => formatter.write_str(
                "permanent is true, and words is empty: a permanent entry takes Daniel's words",
            ),
            Fault::MarkedText => write!(
                formatter,
                "text starts with \"{PERMANENT}\", the mark that permanent = true writes"
            ),
            Fault::Topic(found) => write!(
                formatter,
                "topic \"{found}\" is none of {}",
                PreferenceTopic::CHOICES.join(", ")
            ),
            Fault::Projects => {
                formatter.write_str("projects is not a list of registry names, or [\"all\"]")
            }
            Fault::NoProject(name) => write!(
                formatter,
                "projects names \"{name}\", which the registry does not hold"
            ),
            Fault::AllAndOthers => formatter.write_str("projects holds \"all\" beside other names"),
            Fault::Empty(key) => write!(formatter, "{key} is empty"),
            Fault::Lines(key) => write!(formatter, "{key} is on more than one line"),
            Fault::TooLong(key, cap) => write!(formatter, "{key} is over {cap} characters"),
            Fault::Said => formatter.write_str("said is not a date such as 2026-12-01"),
            Fault::SaidInSource => formatter.write_str(
                "source starts with \"(\", or holds \" (\", before a date and \", \", which reads as the day the entry was said",
            ),
            Fault::NotAnId(key) => write!(formatter, "{key} is not an entry's id such as P3"),
            Fault::NotAlone(key) => write!(
                formatter,
                "retires stands alone, so {key} is not taken with it"
            ),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem {
    pub table: Option<usize>,
    pub fault: Fault,
}

impl fmt::Display for Problem {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.table {
            Some(table) => write!(formatter, "table {table}: {}", self.fault),
            None => write!(formatter, "{}", self.fault),
        }
    }
}

fn line(table: &Table, key: &'static str, cap: usize) -> Result<String, Fault> {
    let found = table.get(key).ok_or(Fault::Missing(key))?;
    let text = found.as_str().ok_or(Fault::NotAString(key))?.trim();
    if text.contains(['\n', '\r']) {
        return Err(Fault::Lines(key));
    }
    if text.chars().count() > cap {
        return Err(Fault::TooLong(key, cap));
    }
    Ok(text.to_owned())
}

fn filled(table: &Table, key: &'static str, cap: usize) -> Result<String, Fault> {
    let text = line(table, key, cap)?;
    if text.is_empty() {
        return Err(Fault::Empty(key));
    }
    Ok(text)
}

fn topic(table: &Table) -> Result<PreferenceTopic, Fault> {
    let found = table.get("topic").ok_or(Fault::Missing("topic"))?;
    let name = found.as_str().ok_or(Fault::NotAString("topic"))?;
    found
        .clone()
        .try_into()
        .map_err(|_| Fault::Topic(name.to_owned()))
}

fn projects(table: &Table, registry: &[&str]) -> Result<Vec<String>, Fault> {
    let names: Vec<String> = table
        .get("projects")
        .ok_or(Fault::Missing("projects"))?
        .as_array()
        .filter(|names| !names.is_empty())
        .and_then(|names| {
            names
                .iter()
                .map(|name| name.as_str().map(str::to_owned))
                .collect()
        })
        .ok_or(Fault::Projects)?;
    if names.iter().any(|name| name == EVERY_PROJECT) {
        return match names.len() {
            1 => Ok(names),
            _ => Err(Fault::AllAndOthers),
        };
    }
    match names.iter().find(|name| !registry.contains(&name.as_str())) {
        Some(unknown) => Err(Fault::NoProject(unknown.clone())),
        None => Ok(names),
    }
}

fn said(table: &Table) -> Result<String, Fault> {
    let date = match table.get("said").ok_or(Fault::Missing("said"))? {
        Value::String(text) => text.clone(),
        Value::Datetime(date) => date.to_string(),
        Value::Integer(_)
        | Value::Float(_)
        | Value::Boolean(_)
        | Value::Array(_)
        | Value::Table(_) => return Err(Fault::Said),
    };
    if date_ok(&date) {
        Ok(date)
    } else {
        Err(Fault::Said)
    }
}

fn permanent(table: &Table) -> Result<bool, Fault> {
    table
        .get("permanent")
        .map_or(Some(false), Value::as_bool)
        .ok_or(Fault::PermanentNotABoolean)
}

fn unmarked(text: String) -> Result<String, Fault> {
    if text.starts_with(PERMANENT) {
        Err(Fault::MarkedText)
    } else {
        Ok(text)
    }
}

fn undated(source: String) -> Result<String, Fault> {
    match said_day(&format!(" {source}")) {
        Some(_) => Err(Fault::SaidInSource),
        None => Ok(source),
    }
}

fn named_entry(table: &Table, key: &'static str) -> Result<PreferenceId, Fault> {
    table
        .get(key)
        .and_then(Value::as_str)
        .and_then(PreferenceId::parse)
        .ok_or(Fault::NotAnId(key))
}

fn kept<T>(found: Result<T, Fault>, faults: &mut Vec<Fault>) -> Option<T> {
    found.map_err(|fault| faults.push(fault)).ok()
}

fn proposal(table: &Table, registry: &[&str]) -> Result<Proposal, Vec<Fault>> {
    let mut faults = Vec::new();
    if table.contains_key("retires") {
        faults.extend(
            table
                .keys()
                .filter(|key| *key != "retires")
                .map(|key| Fault::NotAlone(key.clone())),
        );
        return match named_entry(table, "retires") {
            Ok(id) if faults.is_empty() => Ok(Proposal::Retire(id)),
            Ok(_) => Err(faults),
            Err(fault) => {
                faults.push(fault);
                Err(faults)
            }
        };
    }
    let topic = kept(topic(table), &mut faults);
    let projects = kept(projects(table, registry), &mut faults);
    let text = kept(
        filled(table, "text", TEXT_CHARACTERS).and_then(unmarked),
        &mut faults,
    );
    let words = kept(line(table, "words", WORDS_CHARACTERS), &mut faults);
    let said = kept(said(table), &mut faults);
    let source = kept(
        filled(table, "source", SOURCE_CHARACTERS).and_then(undated),
        &mut faults,
    );
    let replaces = if table.contains_key("replaces") {
        kept(named_entry(table, "replaces"), &mut faults)
    } else {
        None
    };
    let permanent = kept(permanent(table), &mut faults);
    if permanent == Some(true) && words.as_deref() == Some("") {
        faults.push(Fault::PermanentWithoutWords);
    }
    faults.extend(
        table
            .keys()
            .filter(|key| !CONTENT_KEYS.contains(&key.as_str()))
            .map(|key| Fault::NoKey(key.clone())),
    );
    match (topic, projects, text, words, said, source, permanent) {
        (
            Some(topic),
            Some(projects),
            Some(text),
            Some(words),
            Some(said),
            Some(source),
            Some(permanent),
        ) if faults.is_empty() => Ok(Proposal::Enter(Content {
            topic,
            projects,
            text,
            words,
            said,
            source,
            replaces,
            permanent,
        })),
        _ => Err(faults),
    }
}

pub fn read_proposals(file: &str, registry: &[&str]) -> Result<Vec<Proposal>, Vec<Problem>> {
    let of_file = |fault| Problem { table: None, fault };
    let document: Table = file.parse().map_err(|error: toml::de::Error| {
        vec![of_file(Fault::NotToml(error.message().to_owned()))]
    })?;
    let mut problems: Vec<Problem> = document
        .keys()
        .filter(|key| *key != TABLES)
        .map(|key| of_file(Fault::NoKeyOfTheFile(key.clone())))
        .collect();
    let tables = document
        .get(TABLES)
        .and_then(Value::as_array)
        .map_or(&[][..], Vec::as_slice);
    if tables.is_empty() {
        problems.push(of_file(Fault::NoTables));
    }
    let mut proposals = Vec::new();
    for (at, value) in (1..).zip(tables) {
        let found = match value.as_table() {
            Some(table) => proposal(table, registry),
            None => Err(vec![Fault::NotATable]),
        };
        match found {
            Ok(one) => proposals.push(one),
            Err(faults) => problems.extend(faults.into_iter().map(|fault| Problem {
                table: Some(at),
                fault,
            })),
        }
    }
    if problems.is_empty() {
        Ok(proposals)
    } else {
        Err(problems)
    }
}

pub const FILE: &str = "preferences.md";
const FILE_FIRST_LINE: &str =
    "`teamd` writes this file from the ledger, and a hand edit is overwritten.";
const ANSWER_FORMS: &str = "Answer in clauses cut by commas, semicolons, full stops or lines, such as \"1-3 yes\", \"no 4\", \"drop 2\", \"all yes\", \"all but 4\", \"none\" or \"the rest no\". A number you do not name stays open.";

pub struct Listed<'a> {
    pub id: PreferenceId,
    pub proposal: &'a Proposal,
    pub old: Option<&'a Content>,
}

#[must_use]
pub fn shown_projects(projects: &[String]) -> String {
    format!("[{}]", projects.join(", "))
}

#[must_use]
pub fn entry_line(id: &str, projects: &[String], text: &str, said: &str, source: &str) -> String {
    format!(
        "- {id} {} {text} ({said}, {source})",
        shown_projects(projects)
    )
}

#[must_use]
pub fn shown_text(text: &str, permanent: bool) -> String {
    if permanent {
        format!("{PERMANENT} {text}")
    } else {
        text.to_owned()
    }
}

#[must_use]
pub fn said_day(entry: &str) -> Option<&str> {
    entry.rmatch_indices(" (").find_map(|(at, open)| {
        let (said, _) = entry.get(at + open.len()..)?.split_once(", ")?;
        date_ok(said).then_some(said)
    })
}

#[must_use]
pub fn record_line(id: PreferenceId, content: &Content) -> String {
    entry_line(
        &id.to_string(),
        &content.projects,
        &content.shown_text(),
        &content.said,
        &content.source,
    )
}

#[must_use]
pub fn record_file(set: &[(PreferenceId, &Content)]) -> String {
    let mut file = format!("{FILE_FIRST_LINE}\n");
    for topic in PreferenceTopic::CHOICES {
        let lines: Vec<String> = set
            .iter()
            .filter(|(_, content)| content.topic.as_str() == *topic)
            .map(|(id, content)| record_line(*id, content))
            .collect();
        if !lines.is_empty() {
            file.push_str(&format!("\n## {topic}\n\n{}\n", lines.join("\n")));
        }
    }
    file
}

#[must_use]
pub fn covers_project<'a>(projects: impl IntoIterator<Item = &'a str>, project: &str) -> bool {
    projects
        .into_iter()
        .any(|name| name == EVERY_PROJECT || name == project)
}

fn covers(line: &str, project: &str) -> bool {
    line.split_once('[')
        .and_then(|(_, rest)| rest.split_once(']'))
        .is_some_and(|(names, _)| covers_project(names.split(", "), project))
}

#[must_use]
pub fn listed_lines<'a>(
    file: &'a str,
    project: Option<&str>,
    topic: Option<PreferenceTopic>,
) -> Vec<&'a str> {
    let mut under = None;
    let mut lines = Vec::new();
    for line in file.lines() {
        if let Some(heading) = line.strip_prefix("## ") {
            under = Some(heading);
        } else if line.starts_with("- P")
            && topic.is_none_or(|topic| under == Some(topic.as_str()))
            && project.is_none_or(|project| covers(line, project))
        {
            lines.push(line);
        }
    }
    lines
}

fn words_line(content: &Content) -> String {
    if content.words.is_empty() {
        format!(
            "I have no words of yours for this, only a note of {}.",
            content.said
        )
    } else {
        format!("Your words: \"{}\" ({})", content.words, content.said)
    }
}

fn entry_lines(listed: &Listed<'_>) -> String {
    let number = listed.id.number();
    match listed.proposal {
        Proposal::Enter(content) => {
            let replaced = match (content.replaces, listed.old) {
                (Some(id), Some(old)) => format!("   It replaces {id}: {}\n", old.shown_text()),
                (Some(id), None) => format!("   It replaces {id}.\n"),
                (None, _) => String::new(),
            };
            format!(
                "{number}. {} {}\n{replaced}   {}\n",
                shown_projects(&content.projects),
                content.shown_text(),
                words_line(content)
            )
        }
        Proposal::Retire(id) => match listed.old {
            Some(old) => format!(
                "{number}. {} Retire {id}: {}\n",
                shown_projects(&old.projects),
                old.shown_text()
            ),
            None => format!("{number}. Retire {id}.\n"),
        },
    }
}

#[must_use]
pub fn question(listed: &[Listed<'_>]) -> String {
    let count = match listed.len() {
        1 => "1 preference".to_owned(),
        many => format!("{many} preferences"),
    };
    let entries: String = listed.iter().map(entry_lines).collect();
    format!("{count} for you to say yes or no to.\n{ANSWER_FORMS}\n\n{entries}")
}
