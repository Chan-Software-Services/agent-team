use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::sync::LazyLock;

use regex::Regex;

use super::{Problem, Tree, at_rule};
use crate::rules::Rule;

pub const DOC: &str = "docs/rust-core.md";
pub const GLOSSARY: &str = "CONTEXT.md";

pub const NO_RETIRED_NAME: &str = "doc.no-retired-name";
pub const DECISIONS_INDEX: &str = "doc.decisions-index";
pub const PORT_TEMPLATE: &str = "doc.port-template";
pub const STEPS: &str = "doc.steps";
pub const NO_ATTRIBUTION: &str = "doc.no-attribution";

static ATTRIBUTION: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r"\b(?:T[0-9]+(?:'s add| built| adds| added| makes)|[Ss]tep [0-9]+[a-z]?(?:'s add| built| added))\b",
    )
    .ok()
});

type Found = (usize, String);

pub(super) fn problem(path: &str, rule: &str, line: usize, text: String) -> Problem {
    Problem {
        path: path.to_owned(),
        line,
        rule: rule.to_owned(),
        problem: text,
    }
}

fn sorted(path: &str, rule: &str, mut found: Vec<Found>) -> Vec<Problem> {
    found.sort_by_key(|(line, _)| *line);
    found
        .into_iter()
        .map(|(line, text)| problem(path, rule, line, text))
        .collect()
}

fn is_separator(row: &str) -> bool {
    let Some(mut rest) = row.strip_prefix('|') else {
        return false;
    };
    let mut groups = 0;
    loop {
        let trimmed = rest.trim_start_matches(' ');
        let trimmed = trimmed.strip_prefix(':').unwrap_or(trimmed);
        let after = trimmed.trim_start_matches('-');
        if after.len() == trimmed.len() {
            break;
        }
        let trimmed = after.strip_prefix(':').unwrap_or(after);
        match trimmed.trim_start_matches(' ').strip_prefix('|') {
            Some(next) => {
                rest = next;
                groups += 1;
            }
            None => break,
        }
    }
    groups > 0 && rest.trim_start_matches(' ').is_empty()
}

pub(super) struct Table {
    pub rows: Vec<(usize, String)>,
    pub problems: Vec<(usize, String)>,
}

pub(super) fn data_rows(text: &str, name: &str) -> Table {
    let open = format!("<!-- data: {name} -->");
    let close = format!("<!-- /data: {name} -->");
    let (mut pending, mut first, mut inside) = (0, 0, false);
    let mut held: Vec<(usize, String)> = Vec::new();
    let mut shown: Vec<(usize, String)> = Vec::new();
    let mut problems: Vec<Found> = Vec::new();
    let no_closing = |line: usize| {
        (
            line,
            format!("the marker <!-- data: {name} --> has no closing marker"),
        )
    };
    for (index, line) in text.lines().enumerate() {
        let number = index + 1;
        if line == open {
            if pending != 0 {
                problems.push(no_closing(pending));
            }
            if first != 0 {
                problems.push((
                    number,
                    format!("the marker name {name} is used again, first on line {first}"),
                ));
            } else {
                first = number;
                inside = true;
            }
            pending = number;
        } else if line == close {
            if pending == 0 {
                problems.push((
                    number,
                    format!("the marker <!-- /data: {name} --> has no opening marker"),
                ));
                continue;
            }
            if inside {
                shown.append(&mut held);
                inside = false;
            }
            pending = 0;
        } else if inside && line.starts_with('|') && !is_separator(line) {
            held.push((number, line.to_owned()));
        }
    }
    if pending != 0 {
        problems.push(no_closing(pending));
    }
    if first == 0 && problems.is_empty() {
        problems.push((0, format!("no table sits between markers named {name}")));
    }
    Table {
        rows: shown,
        problems,
    }
}

struct Reader {
    want: &'static [&'static str],
    columns: HashMap<String, usize>,
    seen_header: bool,
    broken: bool,
}

struct Cells(Vec<String>);

impl Reader {
    fn new(want: &'static [&'static str]) -> Self {
        Self {
            want,
            columns: HashMap::new(),
            seen_header: false,
            broken: false,
        }
    }

    fn row(&mut self, line: usize, text: &str, found: &mut Vec<Found>) -> Option<Cells> {
        let cells: Vec<String> = text
            .split('|')
            .map(|cell| cell.trim_matches(' ').to_owned())
            .collect();
        if self.seen_header {
            return (!self.broken).then_some(Cells(cells));
        }
        self.seen_header = true;
        for (index, cell) in cells.iter().enumerate() {
            self.columns.insert(cell.clone(), index);
        }
        for name in self.want {
            if !self.columns.contains_key(*name) {
                found.push((line, format!("the table has no {name} column")));
                self.broken = true;
            }
        }
        None
    }

    fn cell(&self, cells: &Cells, name: &str) -> String {
        self.columns
            .get(name)
            .and_then(|index| cells.0.get(*index))
            .cloned()
            .unwrap_or_default()
    }
}

fn after_markers<'a>(text: &'a str, name: &str) -> Vec<(usize, &'a str)> {
    let open = format!("<!-- data: {name} -->");
    let close = format!("<!-- /data: {name} -->");
    let mut skip = false;
    let mut kept = Vec::new();
    for (index, line) in text.lines().enumerate() {
        if line == open {
            skip = true;
        } else if line == close {
            skip = false;
        } else if !skip {
            kept.push((index + 1, line));
        }
    }
    kept
}

#[must_use]
pub fn retired_name_problems(
    glossary_path: &str,
    glossary: Option<&str>,
    doc_path: &str,
    doc: &str,
) -> Vec<Problem> {
    let Some(glossary) = glossary else {
        return vec![problem(
            glossary_path,
            NO_RETIRED_NAME,
            0,
            "no such glossary".to_owned(),
        )];
    };
    let terms: Vec<String> = glossary
        .lines()
        .filter_map(|line| line.strip_prefix("_Avoid_:"))
        .flat_map(|entries| entries.split(','))
        .map(|entry| entry.replace('`', "").trim_matches(' ').to_owned())
        .filter(|term| !term.is_empty())
        .collect();
    if terms.is_empty() {
        return vec![problem(
            glossary_path,
            NO_RETIRED_NAME,
            0,
            "no line begins _Avoid_:, so no name is retired".to_owned(),
        )];
    }
    let lowered: Vec<String> = terms.iter().map(|term| term.to_lowercase()).collect();
    let mut found = Vec::new();
    let mut scan = |path: &str, lines: Vec<(usize, &str)>| {
        for (number, line) in lines {
            let text = line.to_lowercase();
            for (term, lower) in terms.iter().zip(&lowered) {
                if text.contains(lower.as_str()) {
                    found.push(problem(
                        path,
                        NO_RETIRED_NAME,
                        number,
                        format!("{term} is a retired name"),
                    ));
                }
            }
        }
    };
    scan(doc_path, after_markers(doc, "decisions"));
    scan(
        glossary_path,
        glossary
            .lines()
            .enumerate()
            .filter(|(_, line)| !line.starts_with("_Avoid_:"))
            .map(|(index, line)| (index + 1, line))
            .collect(),
    );
    found
}

fn slug(text: &str) -> String {
    text.to_ascii_lowercase()
        .chars()
        .filter(|letter| {
            letter.is_ascii_lowercase() || letter.is_ascii_digit() || " -".contains(*letter)
        })
        .map(|letter| if letter == ' ' { '-' } else { letter })
        .collect()
}

fn cites(line: &str) -> Vec<String> {
    let mut found = Vec::new();
    let mut rest = line;
    while let Some((_, opened)) = rest.split_once('(') {
        rest = match opened.split_once(')') {
            Some((inside, after)) if is_cite(inside) => {
                found.push(inside.to_owned());
                after
            }
            _ => opened,
        };
    }
    found
}

fn is_cite(inside: &str) -> bool {
    let Some(numbered) = inside.strip_prefix(['H', 'T']) else {
        return false;
    };
    let after = numbered.trim_start_matches(|digit: char| digit.is_ascii_digit());
    if after.len() == numbered.len() {
        return false;
    }
    match after.strip_prefix(' ') {
        Some(word) => {
            !word.is_empty()
                && word
                    .chars()
                    .all(|letter| letter.is_ascii_alphanumeric() || letter == '-')
        }
        None => after.is_empty(),
    }
}

fn adr_sources(text: &str) -> HashSet<String> {
    let mut sources = HashSet::new();
    let mut fences = 0;
    for line in text.lines() {
        if line == "---" {
            fences += 1;
            if fences == 2 {
                break;
            }
            continue;
        }
        if fences != 1 {
            continue;
        }
        let Some(inner) = line
            .strip_prefix("sources: [")
            .and_then(|rest| rest.strip_suffix(']'))
        else {
            continue;
        };
        if inner.is_empty() {
            continue;
        }
        for entry in inner.split(',') {
            sources.insert(entry.trim_matches([' ', '\t', '"']).to_owned());
        }
    }
    sources
}

fn landing(cell: &str) -> (String, String, String) {
    if cell == "superseded" {
        return ("superseded".to_owned(), String::new(), String::new());
    }
    if let Some(inner) = cell
        .strip_prefix('[')
        .and_then(|rest| rest.strip_suffix(')'))
        && let Some((label, target)) = inner.rsplit_once("](#")
        && !label.contains(']')
        && !target.is_empty()
        && target
            .chars()
            .all(|letter| letter.is_ascii_lowercase() || letter.is_ascii_digit() || letter == '-')
    {
        return (target.to_owned(), String::new(), String::new());
    }
    if let Some(rest) = cell.strip_prefix("[ADR ")
        && let Some((label, link)) = rest.split_once("](adr/")
        && let Some(file) = link.strip_suffix(')')
        && let Some(stem) = file.strip_suffix(".md")
        && adr_label_names(label, stem)
    {
        return ("adr".to_owned(), format!("adr/{file}"), label.to_owned());
    }
    (String::new(), String::new(), String::new())
}

fn is_kebab(slug: &str) -> bool {
    !slug.is_empty()
        && slug.split('-').all(|word| {
            !word.is_empty()
                && word
                    .chars()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
        })
}

fn adr_label_names(label: &str, stem: &str) -> bool {
    let digits = |text: &str, length: usize| {
        text.len() == length && text.bytes().all(|byte| byte.is_ascii_digit())
    };
    if digits(label, 4) {
        return stem
            .strip_prefix(label)
            .and_then(|rest| rest.strip_prefix('-'))
            .is_some_and(is_kebab);
    }
    let parts: Vec<&str> = stem.splitn(4, '-').collect();
    label == stem
        && matches!(parts.as_slice(), [year, month, day, slug]
            if digits(year, 4) && digits(month, 2) && digits(day, 2) && is_kebab(slug))
}

fn names_id(cell: &str, id: &str) -> bool {
    let word = |letter: char| letter.is_ascii_alphanumeric() || letter == '-';
    cell.match_indices(id).any(|(at, _)| {
        !cell
            .get(..at)
            .and_then(|before| before.chars().next_back())
            .is_some_and(word)
            && !cell
                .get(at + id.len()..)
                .and_then(|after| after.chars().next())
                .is_some_and(word)
    })
}

struct Decision {
    id: String,
    line: usize,
    row: usize,
    lands: String,
    adr_path: String,
    adr_number: String,
    heading: String,
}

#[must_use]
pub fn decision_problems(tree: &dyn Tree, doc_path: &str, doc: &str) -> Vec<Problem> {
    let table = data_rows(doc, "decisions");
    let mut reader = Reader::new(&["Id", "Supersedes", "Lands in"]);
    let mut found: Vec<Found> = Vec::new();
    let mut decisions: Vec<Decision> = Vec::new();
    let mut supersedes: Vec<String> = Vec::new();
    for (line, text) in &table.rows {
        let Some(cells) = reader.row(*line, text, &mut found) else {
            continue;
        };
        supersedes.push(reader.cell(&cells, "Supersedes"));
        let row = supersedes.len() - 1;
        let (where_, adr_path, adr_number) = landing(&reader.cell(&cells, "Lands in"));
        let id_cell = reader.cell(&cells, "Id");
        if id_cell.is_empty() {
            continue;
        }
        for id in id_cell.split(", ") {
            if let Some(first) = decisions.iter().find(|decision| decision.id == id) {
                found.push((
                    *line,
                    format!("{id} is in two rows, first on line {}", first.line),
                ));
                continue;
            }
            decisions.push(Decision {
                id: id.to_owned(),
                line: *line,
                row,
                lands: where_.clone(),
                adr_path: adr_path.clone(),
                adr_number: adr_number.clone(),
                heading: String::new(),
            });
            if where_.is_empty() {
                found.push((
                    *line,
                    format!(
                        "{id} lands in neither a link to a section, an ADR's link nor superseded"
                    ),
                ));
            }
        }
    }
    found.extend(table.problems);

    let mut headings: HashMap<String, String> = HashMap::new();
    let mut section = String::new();
    let mut cited: Vec<(String, usize, String)> = Vec::new();
    for (number, line) in after_markers(doc, "decisions") {
        if let Some(title) = line.strip_prefix("## ") {
            section = slug(title);
            headings.insert(section.clone(), title.to_owned());
            continue;
        }
        for id in cites(line) {
            cited.push((id, number, section.clone()));
        }
    }

    let dir = doc_path.rsplit_once('/').map_or("", |(dir, _)| dir);
    let mut adr_read: HashMap<String, Option<HashSet<String>>> = HashMap::new();
    for decision in &mut decisions {
        let (id, line) = (&decision.id, decision.line);
        if decision.lands == "adr" {
            let path = &decision.adr_path;
            let sources = adr_read.entry(path.clone()).or_insert_with(|| {
                let full = if dir.is_empty() {
                    path.clone()
                } else {
                    format!("{dir}/{path}")
                };
                tree.text(&full).map(|text| adr_sources(&text))
            });
            match sources {
                None => found.push((line, format!("{id} lands in {path}, which does not exist"))),
                Some(sources) if !sources.contains(id) => found.push((
                    line,
                    format!("{id} lands in {path}, whose sources do not list it"),
                )),
                Some(_) => {}
            }
            continue;
        }
        if !decision.lands.is_empty() && decision.lands != "superseded" {
            match headings.get(&decision.lands) {
                Some(title) => decision.heading.clone_from(title),
                None => {
                    found.push((
                        line,
                        format!(
                            "{id} lands in #{}, which is no second-level heading",
                            decision.lands
                        ),
                    ));
                    decision.lands = String::new();
                }
            }
        }
    }

    let mut times: HashMap<String, usize> = HashMap::new();
    let mut cited_at: HashMap<String, usize> = HashMap::new();
    for (id, line, in_section) in &cited {
        let Some(decision) = decisions.iter().find(|decision| decision.id == *id) else {
            found.push((
                *line,
                format!("{id} is cited, but no row of the decisions index has it"),
            ));
            continue;
        };
        *times.entry(id.clone()).or_insert(0) += 1;
        let reason = match decision.lands.as_str() {
            "" => continue,
            "superseded" => format!("{id} is cited, but it is superseded"),
            "decisions-index" => format!("{id} is cited, but it lands in the decisions index"),
            "adr" => format!("{id} is cited, but it lands in ADR {}", decision.adr_number),
            where_ if in_section != where_ => {
                let here = match headings.get(in_section) {
                    Some(title) if !in_section.is_empty() => title.clone(),
                    _ => "the opening".to_owned(),
                };
                format!("{id} is cited in {here}, but lands in {}", decision.heading)
            }
            _ => match cited_at.get(id) {
                Some(first) => format!("{id} is cited again, first on line {first}"),
                None => {
                    cited_at.insert(id.clone(), *line);
                    continue;
                }
            },
        };
        found.push((*line, reason));
    }

    for decision in &decisions {
        let (id, where_) = (&decision.id, decision.lands.as_str());
        if !matches!(where_, "" | "superseded" | "decisions-index" | "adr")
            && !times.contains_key(id)
        {
            found.push((
                decision.line,
                format!("{id} is cited nowhere, but lands in {}", decision.heading),
            ));
        }
        if where_ != "superseded" {
            continue;
        }
        let named = supersedes
            .iter()
            .enumerate()
            .any(|(row, cell)| row != decision.row && names_id(cell, id));
        if !named {
            found.push((
                decision.line,
                format!("{id} is superseded, but no other row supersedes it"),
            ));
        }
    }
    sorted(doc_path, DECISIONS_INDEX, found)
}

const PORT_LABELS: [&str; 7] = [
    "Purpose",
    "Operations",
    "Adapters",
    "The fake",
    "The contract tests",
    "The capabilities report",
    "Known gaps",
];

fn item_label(line: &str) -> Option<&str> {
    let rest = line.trim_start_matches(' ');
    let rest = rest.strip_prefix(['-', '*'])?.strip_prefix(" **")?;
    let (label, after) = rest.split_once('*')?;
    (!label.is_empty() && after.starts_with('*')).then_some(label)
}

#[must_use]
pub fn port_problems(doc_path: &str, doc: &str) -> Vec<Problem> {
    let mut found: Vec<Found> = Vec::new();
    let (mut in_ports, mut section_line, mut ports) = (false, 0, 0);
    let mut port: Option<(String, usize)> = None;
    let mut seen: BTreeMap<&str, usize> = BTreeMap::new();
    let mut last: Option<(usize, &str)> = None;
    let finish = |port: &mut Option<(String, usize)>,
                  seen: &BTreeMap<&str, usize>,
                  found: &mut Vec<Found>| {
        if let Some((name, line)) = port.take() {
            for label in PORT_LABELS {
                if !seen.contains_key(label) {
                    found.push((line, format!("{name} has no {label}")));
                }
            }
        }
    };
    for (index, line) in doc.lines().enumerate() {
        let number = index + 1;
        if line.starts_with("## ") {
            finish(&mut port, &seen, &mut found);
            in_ports = line == "## Ports and adapters";
            if in_ports {
                section_line = number;
            }
            continue;
        }
        if !in_ports {
            continue;
        }
        if let Some(name) = line.strip_prefix("### ") {
            finish(&mut port, &seen, &mut found);
            if name != "The template" && name != "The API and its doors" {
                port = Some((name.to_owned(), number));
                ports += 1;
                seen.clear();
                last = None;
            }
            continue;
        }
        let Some((name, _)) = &port else { continue };
        let Some(label) = item_label(line) else {
            continue;
        };
        let Some((rank, known)) = PORT_LABELS
            .into_iter()
            .enumerate()
            .find(|(_, known)| *known == label)
        else {
            continue;
        };
        if let Some(first) = seen.get(known) {
            found.push((
                number,
                format!("{name} has {label} again, first on line {first}"),
            ));
            continue;
        }
        seen.insert(known, number);
        match last {
            Some((before, earlier)) if rank < before => {
                found.push((number, format!("{name} has {label} after {earlier}")))
            }
            _ => last = Some((rank, known)),
        }
    }
    finish(&mut port, &seen, &mut found);
    if section_line == 0 {
        found.push((0, "the doc has no Ports and adapters section".to_owned()));
    } else if ports == 0 {
        found.push((
            section_line,
            "Ports and adapters has no port subsection".to_owned(),
        ));
    }
    sorted(doc_path, PORT_TEMPLATE, found)
}

fn step_number(step: &str) -> Option<u64> {
    let digits = step
        .strip_suffix(|letter: char| letter.is_ascii_lowercase())
        .unwrap_or(step);
    (!digits.is_empty() && digits.bytes().all(|byte| byte.is_ascii_digit()))
        .then(|| digits.parse().unwrap_or(u64::MAX / 1000))
}

fn step_like(step: &str) -> bool {
    step_number(step).is_some()
}

fn step_key(step: &str) -> u64 {
    let number = step_number(step).unwrap_or(0);
    let letter = step
        .chars()
        .next_back()
        .filter(char::is_ascii_lowercase)
        .map_or(0, |letter| u64::from(letter) - u64::from(b'a') + 1);
    number.saturating_mul(100).saturating_add(letter)
}

fn task_id(done_by: &str) -> bool {
    done_by.strip_prefix('T').is_some_and(|rest| {
        !rest.starts_with('0') && !rest.is_empty() && rest.bytes().all(|byte| byte.is_ascii_digit())
    })
}

fn need_like(entry: &str) -> bool {
    let step = match entry.split_once("'s phase ") {
        Some((step, phase)) => {
            if phase.is_empty() || !phase.bytes().all(|byte| byte.is_ascii_digit()) {
                return false;
            }
            step
        }
        None => entry,
    };
    step_like(step)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StepRow {
    pub step: String,
    pub done_by: String,
}

pub fn step_rows(doc: &str) -> Result<Vec<StepRow>, String> {
    let table = data_rows(doc, "steps");
    let mut reader = Reader::new(&["Step", "Done by"]);
    let mut found: Vec<Found> = Vec::new();
    let mut rows = Vec::new();
    for (line, text) in &table.rows {
        let Some(cells) = reader.row(*line, text, &mut found) else {
            continue;
        };
        rows.push(StepRow {
            step: reader.cell(&cells, "Step"),
            done_by: reader.cell(&cells, "Done by"),
        });
    }
    found.extend(table.problems);
    match found.into_iter().next() {
        Some((_, why)) => Err(why),
        None => Ok(rows),
    }
}

#[must_use]
pub fn step_problems(doc_path: &str, doc: &str) -> Vec<Problem> {
    let table = data_rows(doc, "steps");
    let mut reader = Reader::new(&["Step", "Needs", "Done by"]);
    let mut found: Vec<Found> = Vec::new();
    let mut steps: Vec<(usize, String, String, String)> = Vec::new();
    let mut known: HashSet<String> = HashSet::new();
    let mut top: HashMap<u64, u64> = HashMap::new();
    for (line, text) in &table.rows {
        let Some(cells) = reader.row(*line, text, &mut found) else {
            continue;
        };
        let step = reader.cell(&cells, "Step");
        if let Some(number) = step_number(&step) {
            let key = step_key(&step);
            known.insert(step.clone());
            let entry = top.entry(number).or_insert(key);
            *entry = (*entry).max(key);
        }
        steps.push((
            *line,
            step,
            reader.cell(&cells, "Needs"),
            reader.cell(&cells, "Done by"),
        ));
    }
    found.extend(table.problems);

    let mut previous: Option<(String, u64)> = None;
    let mut lettered: BTreeSet<u64> = BTreeSet::new();
    let mut bare: BTreeSet<u64> = BTreeSet::new();
    for (line, step, needs, done_by) in &steps {
        if done_by != "-" && !task_id(done_by) {
            found.push((
                *line,
                format!("step {step} is done by {done_by}, which is neither - nor a task id T<n>"),
            ));
        }
        let Some(number) = step_number(step) else {
            found.push((
                *line,
                format!(
                    "step {step} is not a whole number or a whole number with a lower-case letter"
                ),
            ));
            continue;
        };
        let own = step_key(step);
        let with_letter = step.ends_with(|letter: char| letter.is_ascii_lowercase());
        let (mine, other) = if with_letter {
            (&mut lettered, &bare)
        } else {
            (&mut bare, &lettered)
        };
        if other.contains(&number) {
            found.push((
                *line,
                format!("step {number} has rows with and without a letter"),
            ));
        }
        mine.insert(number);
        if let Some((before, key)) = &previous
            && own <= *key
        {
            found.push((*line, format!("step {step} comes after step {before}")));
        }
        previous = Some((step.clone(), own));
        if needs == "-" {
            continue;
        }
        if !needs.split(", ").all(need_like) {
            found.push((
                *line,
                format!(
                    "step {step} needs {needs}, which is neither - nor steps joined by a comma"
                ),
            ));
            continue;
        }
        for entry in needs.split(", ") {
            let need = entry
                .split_once("'s phase ")
                .map_or(entry, |(step, _)| step);
            let held = if need.bytes().all(|byte| byte.is_ascii_digit()) {
                let number_needed = step_number(need).unwrap_or(0);
                if number_needed == number {
                    found.push((*line, format!("step {step} needs itself")));
                    continue;
                }
                top.get(&number_needed).copied()
            } else {
                if need == step {
                    found.push((*line, format!("step {step} needs itself")));
                    continue;
                }
                known.contains(need).then(|| step_key(need))
            };
            match held {
                None => found.push((
                    *line,
                    format!("step {step} needs step {need}, which is no step of the table"),
                )),
                Some(key) if key > own => found.push((
                    *line,
                    format!("step {step} needs step {need}, a later step"),
                )),
                Some(_) => {}
            }
        }
    }
    sorted(doc_path, STEPS, found)
}

#[must_use]
pub fn attribution_problems(doc_path: &str, doc: &str) -> Vec<Problem> {
    let Some(pattern) = ATTRIBUTION.as_ref() else {
        return vec![problem(
            doc_path,
            NO_ATTRIBUTION,
            0,
            "the rule's pattern is no regular expression".to_owned(),
        )];
    };
    after_markers(doc, "decisions")
        .into_iter()
        .flat_map(|(number, line)| {
            pattern.find_iter(line).map(move |found| {
                problem(
                    doc_path,
                    NO_ATTRIBUTION,
                    number,
                    format!(
                        "{} names the task or the done step that added a thing",
                        found.as_str()
                    ),
                )
            })
        })
        .collect()
}

#[must_use]
pub fn problems(rules: &[Rule], tree: &dyn Tree) -> Vec<Problem> {
    let mut found = Vec::new();
    let doc = tree.text(DOC);
    for rule in rules {
        let mut of_doc = |check: &dyn Fn(&str) -> Vec<Problem>| match &doc {
            Some(text) => found.extend(check(text)),
            None => found.push(at_rule(rule, format!("its doc {DOC} is not in the tree"))),
        };
        match rule.id.as_str() {
            NO_RETIRED_NAME => of_doc(&|text| {
                retired_name_problems(GLOSSARY, tree.text(GLOSSARY).as_deref(), DOC, text)
            }),
            DECISIONS_INDEX => of_doc(&|text| decision_problems(tree, DOC, text)),
            PORT_TEMPLATE => of_doc(&|text| port_problems(DOC, text)),
            STEPS => of_doc(&|text| step_problems(DOC, text)),
            NO_ATTRIBUTION => of_doc(&|text| attribution_problems(DOC, text)),
            _ => {}
        }
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_marker_name_used_again_reads_the_first_pairs_rows_and_the_four_marker_lines() {
        let doc = [
            "<!-- data: steps -->",
            "",
            "| Step | Needs | Done by |",
            "| - | - | - |",
            "| 0 | - | - |",
            "",
            "<!-- /data: steps -->",
            "<!-- data: steps -->",
            "| Step | Needs |",
            "<!-- /data: steps -->",
            "<!-- /data: steps -->",
            "<!-- data: steps -->",
        ]
        .join("\n");
        let table = data_rows(&doc, "steps");
        assert_eq!(
            table.rows,
            vec![
                (3, "| Step | Needs | Done by |".to_owned()),
                (5, "| 0 | - | - |".to_owned()),
            ]
        );
        assert_eq!(
            table.problems,
            vec![
                (
                    8,
                    "the marker name steps is used again, first on line 1".to_owned()
                ),
                (
                    11,
                    "the marker <!-- /data: steps --> has no opening marker".to_owned()
                ),
                (
                    12,
                    "the marker name steps is used again, first on line 1".to_owned()
                ),
                (
                    12,
                    "the marker <!-- data: steps --> has no closing marker".to_owned()
                ),
            ]
        );
    }
}
