use std::collections::BTreeSet;
use std::fmt;
use std::sync::OnceLock;

use serde::Deserialize;

use crate::authority;

pub const AREAS: &[(&str, &str)] = &[
    ("authority", include_str!("../rules/authority.toml")),
    ("config", include_str!("../rules/config.toml")),
    ("doc", include_str!("../rules/doc.toml")),
    ("effects", include_str!("../rules/effects.toml")),
    ("guide", include_str!("../rules/guide.toml")),
    ("registry", include_str!("../rules/registry.toml")),
    ("toolkits", include_str!("../rules/toolkits.toml")),
];

pub const DIRECTORY: &str = "crates/team-model/rules";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Home {
    Table(String),
    Symbol { file: String, symbol: String },
}

impl fmt::Display for Home {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Home::Table(table) => write!(formatter, "the table {table}"),
            Home::Symbol { file, symbol } => write!(formatter, "{symbol} of {file}"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TestRef {
    pub file: String,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rule {
    pub id: String,
    pub area: String,
    pub sentence: String,
    pub decisions: Vec<String>,
    pub home: Home,
    pub test: TestRef,
    pub line: usize,
}

impl Rule {
    #[must_use]
    pub fn path(&self) -> String {
        area_path(&self.area)
    }
}

#[must_use]
pub fn area_path(area: &str) -> String {
    format!("{DIRECTORY}/{area}.toml")
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuleProblem {
    pub area: String,
    pub line: usize,
    pub text: String,
}

impl RuleProblem {
    #[must_use]
    pub fn path(&self) -> String {
        area_path(&self.area)
    }
}

impl fmt::Display for RuleProblem {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}:{}: {}", self.path(), self.line, self.text)
    }
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawFile {
    #[serde(default)]
    rule: Vec<RawRule>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawRule {
    id: String,
    sentence: String,
    decisions: Vec<String>,
    home: RawHome,
    test: RawTest,
}

#[derive(Debug, Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum RawHome {
    Table { table: String },
    Symbol { file: String, symbol: String },
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawTest {
    file: String,
    name: String,
}

fn name_like(text: &str) -> bool {
    let mut characters = text.chars();
    characters
        .next()
        .is_some_and(|first| first.is_ascii_lowercase())
        && characters.all(|next| next.is_ascii_lowercase() || next.is_ascii_digit() || next == '-')
}

#[must_use]
pub fn id_like(text: &str) -> bool {
    let mut parts = text.split('.');
    parts.next().is_some_and(name_like) && {
        let rest: Vec<&str> = parts.collect();
        !rest.is_empty() && rest.into_iter().all(name_like)
    }
}

fn table_like(text: &str) -> bool {
    text.split_once("::").is_some_and(|(module, table)| {
        !module.is_empty()
            && module.chars().all(|letter| {
                letter.is_ascii_lowercase() || letter.is_ascii_digit() || letter == '_'
            })
            && !table.is_empty()
            && table.chars().all(|letter| {
                letter.is_ascii_uppercase() || letter.is_ascii_digit() || letter == '_'
            })
    })
}

fn header_lines(text: &str) -> Vec<usize> {
    text.lines()
        .enumerate()
        .filter(|(_, line)| line.trim() == "[[rule]]")
        .map(|(index, _)| index + 1)
        .collect()
}

pub fn parse_area(area: &str, text: &str) -> Result<Vec<Rule>, Vec<RuleProblem>> {
    let problem = |line: usize, text: String| RuleProblem {
        area: area.to_owned(),
        line,
        text,
    };
    let file: RawFile = toml::from_str(text).map_err(|error| {
        let start = error.span().map_or(0, |span| span.start).min(text.len());
        let line = text.get(..start).unwrap_or("").matches('\n').count() + 1;
        vec![problem(
            line,
            format!("not a rules file: {}", error.message()),
        )]
    })?;
    let lines = header_lines(text);
    let mut rules = Vec::new();
    let mut problems = Vec::new();
    for (index, raw) in file.rule.into_iter().enumerate() {
        let line = lines.get(index).copied().unwrap_or(1);
        let mut say = |what: String| problems.push(problem(line, format!("{}: {what}", raw.id)));
        if !id_like(&raw.id) {
            say(
                "an id is lowercase words joined by dots, each of letters, digits and dashes"
                    .to_owned(),
            );
        } else if raw.id.split('.').next() != Some(area) {
            say(format!("its id's area is not this file's name, {area}"));
        }
        if rules.iter().any(|seen: &Rule| seen.id == raw.id) {
            say("another rule of this file has this id".to_owned());
        }
        let sentence = raw.sentence.trim();
        if sentence.is_empty() || sentence.contains('\n') || !sentence.ends_with('.') {
            say("a sentence is one line that ends in a full stop".to_owned());
        }
        let home = match raw.home {
            RawHome::Table { table } => {
                if !table_like(&table) {
                    say(format!("the table '{table}' is not <module>::<TABLE>"));
                }
                Home::Table(table)
            }
            RawHome::Symbol { file, symbol } => Home::Symbol { file, symbol },
        };
        rules.push(Rule {
            id: raw.id.clone(),
            area: area.to_owned(),
            sentence: sentence.to_owned(),
            decisions: raw.decisions,
            home,
            test: TestRef {
                file: raw.test.file,
                name: raw.test.name,
            },
            line,
        });
    }
    if problems.is_empty() {
        Ok(rules)
    } else {
        Err(problems)
    }
}

fn read_all() -> Result<Vec<Rule>, Vec<RuleProblem>> {
    let mut rules: Vec<Rule> = Vec::new();
    let mut problems = Vec::new();
    for (area, text) in AREAS {
        match parse_area(area, text) {
            Ok(found) => rules.extend(found),
            Err(found) => problems.extend(found),
        }
    }
    if problems.is_empty() {
        Ok(rules)
    } else {
        Err(problems)
    }
}

pub fn all() -> Result<&'static [Rule], &'static [RuleProblem]> {
    static RULES: OnceLock<Result<Vec<Rule>, Vec<RuleProblem>>> = OnceLock::new();
    match RULES.get_or_init(read_all) {
        Ok(rules) => Ok(rules),
        Err(problems) => Err(problems),
    }
}

#[must_use]
pub fn unindexed<'a>(rules: &'a [Rule], index: &BTreeSet<String>) -> Vec<(&'a str, &'a str)> {
    rules
        .iter()
        .flat_map(|rule| {
            rule.decisions
                .iter()
                .filter(|decision| !index.contains(*decision))
                .map(|decision| (rule.id.as_str(), decision.as_str()))
        })
        .collect()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Row {
    pub table: &'static str,
    pub rule: &'static str,
}

#[must_use]
pub fn rows() -> Vec<Row> {
    let mut rows = Vec::new();
    rows.extend(authority::VERBS.iter().map(|row| Row {
        table: "authority::VERBS",
        rule: row.rule,
    }));
    rows.extend(authority::VALIDITY.iter().map(|row| Row {
        table: "authority::VALIDITY",
        rule: row.rule,
    }));
    rows.extend(authority::REPORTS.iter().filter_map(|row| {
        row.rule.map(|rule| Row {
            table: "authority::REPORTS",
            rule,
        })
    }));
    rows
}

#[must_use]
pub fn table_file(table: &str) -> Option<String> {
    let (module, _) = table.split_once("::")?;
    Some(format!("crates/team-model/src/{module}.rs"))
}
