use std::collections::BTreeSet;
use std::fmt;
use std::ops::Range;

use pulldown_cmark::{Event, Options, Parser, Tag};

use crate::rules::{self, Home, Row, Rule};

pub mod doc;
pub mod tables;
pub mod toolkits;

pub trait Tree {
    fn files(&self) -> Vec<String>;
    fn text(&self, path: &str) -> Option<String>;
    fn has_symbol(&self, path: &str, symbol: &str) -> bool;

    fn bytes(&self, path: &str) -> Option<Vec<u8>> {
        self.text(path).map(String::into_bytes)
    }

    fn irregular(&self, _path: &str) -> bool {
        false
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem {
    pub path: String,
    pub line: usize,
    pub rule: String,
    pub problem: String,
}

impl fmt::Display for Problem {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            formatter,
            "{}:{}: {}: {}",
            self.path, self.line, self.rule, self.problem
        )
    }
}

fn at_rule(rule: &Rule, problem: String) -> Problem {
    Problem {
        path: rule.path(),
        line: rule.line,
        rule: rule.id.clone(),
        problem,
    }
}

fn listed(files: &BTreeSet<String>, path: &str) -> bool {
    files.contains(path)
}

#[must_use]
pub fn home_problem(
    rule: &Rule,
    files: &BTreeSet<String>,
    rows: &[Row],
    tree: &dyn Tree,
) -> Option<Problem> {
    match &rule.home {
        Home::Table(table) => {
            let held = rows
                .iter()
                .any(|row| row.table == table && row.rule == rule.id);
            let known = rows.iter().any(|row| row.table == table);
            if held {
                None
            } else if known {
                Some(at_rule(
                    rule,
                    format!("its home, the table {table}, holds no row carrying this id"),
                ))
            } else {
                Some(at_rule(
                    rule,
                    format!(
                        "its home names the table {table}, which no module of team-model holds"
                    ),
                ))
            }
        }
        Home::Symbol { file, symbol } => symbol_problem(rule, "home", file, symbol, files, tree),
    }
}

#[must_use]
pub fn test_problem(rule: &Rule, files: &BTreeSet<String>, tree: &dyn Tree) -> Option<Problem> {
    symbol_problem(rule, "test", &rule.test.file, &rule.test.name, files, tree)
}

fn symbol_problem(
    rule: &Rule,
    what: &str,
    file: &str,
    symbol: &str,
    files: &BTreeSet<String>,
    tree: &dyn Tree,
) -> Option<Problem> {
    if !listed(files, file) {
        Some(at_rule(
            rule,
            format!("its {what}'s file {file} is not in the tree"),
        ))
    } else if !tree.has_symbol(file, symbol) {
        Some(at_rule(
            rule,
            format!("its {what}, {file}, defines no {symbol}"),
        ))
    } else {
        None
    }
}

#[must_use]
pub fn row_problems(rules: &[Rule], rows: &[Row], tree: &dyn Tree) -> Vec<Problem> {
    rows.iter()
        .filter(|row| !rules.iter().any(|rule| rule.id == row.rule))
        .map(|row| {
            let path = rules::table_file(row.table).unwrap_or_else(|| row.table.to_owned());
            let line = tree
                .text(&path)
                .and_then(|text| {
                    text.lines()
                        .position(|line| line.contains(&format!("\"{}\"", row.rule)))
                })
                .map_or(1, |index| index + 1);
            Problem {
                path,
                line,
                rule: row.rule.to_owned(),
                problem: format!(
                    "a row of {} names a rule the registry does not hold",
                    row.table
                ),
            }
        })
        .collect()
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Citation {
    pub id: String,
    pub line: usize,
    pub starts_line: bool,
    pub after: String,
}

fn begins_its_line(text: &str, at: usize) -> bool {
    text.get(..at).is_some_and(|before| {
        before
            .rsplit('\n')
            .next()
            .is_some_and(|indent| indent.trim().is_empty())
    })
}

fn past_marker(text: &str, marker: usize) -> Option<usize> {
    let mut rest = text
        .get(marker..)?
        .trim_start_matches(|next: char| next.is_ascii_digit())
        .chars();
    rest.next()?;
    Some(text.len() - rest.as_str().trim_start_matches([' ', '\t']).len())
}

struct Reading {
    code: Vec<Range<usize>>,
    after_marker: BTreeSet<usize>,
}

fn reading_of(text: &str) -> Reading {
    let mut code = Vec::new();
    let mut after_marker = BTreeSet::new();
    for (event, range) in Parser::new_ext(text, Options::ENABLE_TABLES).into_offset_iter() {
        if matches!(event, Event::Start(Tag::Item))
            && let Some(marker) = text
                .get(range.start..)
                .map(|rest| text.len() - rest.trim_start().len())
            && begins_its_line(text, marker)
        {
            after_marker.extend(past_marker(text, marker));
        }
        if matches!(event, Event::Code(_) | Event::Start(Tag::CodeBlock(_))) {
            code.push(range);
        }
    }
    Reading { code, after_marker }
}

fn blanked(text: &str, code: &[Range<usize>]) -> String {
    let mut ahead = code.iter().peekable();
    let mut kept = String::with_capacity(text.len());
    for (at, next) in text.char_indices() {
        while ahead.next_if(|range| range.end <= at).is_some() {}
        let in_code = ahead.peek().is_some_and(|range| range.contains(&at));
        if in_code && !matches!(next, '\n' | '\r') {
            kept.extend(std::iter::repeat_n(' ', next.len_utf8()));
        } else {
            kept.push(next);
        }
    }
    kept
}

#[must_use]
pub fn citations(text: &str) -> Vec<Citation> {
    let reading = reading_of(text);
    let outside_code = blanked(text, &reading.code);
    let mut found = Vec::new();
    let mut line_start = 0;
    let lines = text
        .split_inclusive('\n')
        .zip(outside_code.split_inclusive('\n'));
    for (index, (line, shown)) in lines.enumerate() {
        let mut rest = shown;
        while let Some((before, cited)) = rest.split_once("[R:")
            && let Some((id, after)) = cited.split_once(']')
        {
            let column = shown.len() - rest.len() + before.len();
            let starts_line = begins_its_line(line, column)
                || reading.after_marker.contains(&(line_start + column));
            found.push(Citation {
                id: id.to_owned(),
                line: index + 1,
                starts_line,
                after: match line.get(line.len() - after.len()..) {
                    Some(stated) if starts_line => stated.trim().to_owned(),
                    _ => String::new(),
                },
            });
            rest = after;
        }
        line_start += line.len();
    }
    found
}

#[must_use]
pub fn citation_problems(rules: &[Rule], files: &[String], tree: &dyn Tree) -> Vec<Problem> {
    let mut problems = Vec::new();
    for path in files.iter().filter(|path| path.ends_with(".md")) {
        let Some(text) = tree.text(path) else {
            continue;
        };
        for citation in citations(&text) {
            let problem = match rules.iter().find(|rule| rule.id == citation.id) {
                None => Some("a citation names no rule of the registry".to_owned()),
                Some(rule) if citation.starts_line && citation.after != rule.sentence => {
                    Some(format!(
                        "a line stating the rule is not its sentence, \"{}\"",
                        rule.sentence
                    ))
                }
                Some(_) => None,
            };
            if let Some(problem) = problem {
                problems.push(Problem {
                    path: path.clone(),
                    line: citation.line,
                    rule: citation.id,
                    problem,
                });
            }
        }
    }
    problems
}

#[must_use]
pub fn problems(rules: &[Rule], rows: &[Row], tree: &dyn Tree) -> Vec<Problem> {
    let files = tree.files();
    let held: BTreeSet<String> = files.iter().cloned().collect();
    let mut problems = Vec::new();
    for rule in rules {
        problems.extend(home_problem(rule, &held, rows, tree));
        problems.extend(test_problem(rule, &held, tree));
    }
    problems.extend(row_problems(rules, rows, tree));
    problems.extend(citation_problems(rules, &files, tree));
    problems.extend(doc::problems(rules, tree));
    problems.extend(tables::problems(rules, tree));
    problems.extend(toolkits::problems(rules, tree));
    problems.extend(crate::guide::kept_problems(rules, tree));
    problems
}

#[must_use]
pub fn problems_of_rule(rules: &[Rule], rows: &[Row], tree: &dyn Tree, id: &str) -> Vec<Problem> {
    problems(rules, rows, tree)
        .into_iter()
        .filter(|problem| problem.rule == id)
        .collect()
}
