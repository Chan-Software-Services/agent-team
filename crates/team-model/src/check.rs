use std::collections::BTreeSet;
use std::fmt;

use crate::rules::{self, Home, Row, Rule};

pub mod doc;
pub mod tables;
pub mod toolkits;

pub trait Tree {
    fn files(&self) -> Vec<String>;
    fn text(&self, path: &str) -> Option<String>;
    fn has_symbol(&self, path: &str, symbol: &str) -> bool;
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

fn list_marker(line: &str) -> usize {
    let rest = line.trim_start();
    let indent = line.len() - rest.len();
    if thematic_break(rest) {
        return indent;
    }
    let numbered = rest.trim_start_matches(|digit: char| digit.is_ascii_digit());
    let after = if numbered.len() < rest.len() {
        numbered.strip_prefix(['.', ')'])
    } else {
        rest.strip_prefix(['-', '*', '+'])
    };
    let Some(after) = after.filter(|after| after.starts_with(' ')) else {
        return indent;
    };
    let spaces = after.len() - after.trim_start_matches(' ').len();
    line.len() - after.len() + if spaces > 4 { 1 } else { spaces }
}

fn thematic_break(text: &str) -> bool {
    let mut marks = text.chars().filter(|next| !next.is_whitespace());
    marks.next().is_some_and(|first| {
        matches!(first, '-' | '*' | '_')
            && marks.clone().count() >= 2
            && marks.all(|next| next == first)
    })
}

fn fence_of(line: &str) -> Option<(char, usize)> {
    let trimmed = line.trim_start();
    if line.len() - trimmed.len() > 3 {
        return None;
    }
    let mark = trimmed
        .chars()
        .next()
        .filter(|mark| matches!(mark, '`' | '~'))?;
    let info = trimmed.trim_start_matches(mark);
    let run = trimmed.len() - info.len();
    (run >= 3 && !(mark == '`' && info.contains('`'))).then_some((mark, run))
}

struct Fence {
    mark: char,
    run: usize,
    column: usize,
}

impl Fence {
    fn opened(line: &str, column: usize) -> Option<Self> {
        line.get(column..)
            .and_then(fence_of)
            .map(|(mark, run)| Self { mark, run, column })
    }

    fn closed_by(&self, line: &str) -> bool {
        line.get(self.column..).is_some_and(|inside| {
            fence_of(inside).is_some_and(|(mark, run)| mark == self.mark && run >= self.run)
                && inside
                    .trim_start()
                    .trim_start_matches(self.mark)
                    .trim()
                    .is_empty()
        })
    }
}

fn without_code_spans(line: &str) -> String {
    let mut kept = String::new();
    let mut rest = line;
    while let Some((before, opened)) = rest.split_once('`') {
        kept.push_str(before);
        let body = opened.trim_start_matches('`');
        let run = opened.len() - body.len() + 1;
        match body.split_once("`".repeat(run).as_str()) {
            Some((inside, after)) => {
                kept.push_str(&" ".repeat(run + inside.len() + run));
                rest = after;
            }
            None => {
                kept.push('`');
                kept.push_str(opened);
                rest = "";
            }
        }
    }
    kept.push_str(rest);
    kept
}

#[must_use]
pub fn citations(text: &str) -> Vec<Citation> {
    let mut found = Vec::new();
    let mut item_columns: Vec<usize> = Vec::new();
    let mut fence: Option<Fence> = None;
    for (index, line) in text.lines().enumerate() {
        let indent = line.len() - line.trim_start().len();
        let blank = line.trim().is_empty();
        if let Some(open) = &fence
            && (blank || indent >= open.column)
        {
            if open.closed_by(line) {
                fence = None;
            }
            continue;
        }
        if !blank {
            item_columns.retain(|column| *column <= indent);
        }
        let start = list_marker(line);
        if start > indent {
            item_columns.push(start);
        }
        fence = Fence::opened(line, item_columns.last().copied().unwrap_or(0));
        if fence.is_some() {
            continue;
        }
        let plain = without_code_spans(line);
        let mut rest = plain.as_str();
        while let Some((before, cited)) = rest.split_once("[R:")
            && let Some((id, after)) = cited.split_once(']')
        {
            let starts_line = plain.len() - rest.len() + before.len() == start;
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
    problems
}

#[must_use]
pub fn problems_of_rule(rules: &[Rule], rows: &[Row], tree: &dyn Tree, id: &str) -> Vec<Problem> {
    problems(rules, rows, tree)
        .into_iter()
        .filter(|problem| problem.rule == id)
        .collect()
}
