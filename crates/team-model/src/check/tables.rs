use std::collections::{BTreeMap, BTreeSet};

use super::doc::{DOC, data_rows, problem};
use super::{Problem, Tree, at_rule};
use crate::contract::CONTRACT;
use crate::event::KINDS;
use crate::machines;
use crate::rules::Rule;

pub const GENERATED_COLUMNS: &str = "doc.generated-columns";
pub const PORT_MAP_PATHS: &str = "doc.port-map-paths";
pub const BIN_HAS_ROW: &str = "doc.bin-has-row";
pub const RECORDS_PATHS: &str = "doc.records-paths";
pub const NEW_KINDS: &str = "doc.new-kinds";

pub const KINDS_TABLE: &str = "port-map-kinds";
pub const MACHINES_TABLE: &str = "machines";
pub const NEW_KINDS_TABLE: &str = "port-map-new-kinds";
pub const RECORDS_TABLE: &str = "port-map-records";
pub const PATH_TABLES: [&str; 3] = ["port-map-commands", "port-map-hooks", "port-map-library"];

const WRITE: &str = "run team check --write";
const BIN: &str = "bin/";
const VENDOR: &str = "bin/lib/vendor/";
const THE_CODE: &str = "the code";
const RETIRED: &str = "none: retired";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KindRow {
    pub name: String,
    pub written: String,
    pub retired: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MachineRow {
    pub name: String,
    pub states: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Source {
    pub kinds: Vec<KindRow>,
    pub machines: Vec<MachineRow>,
}

impl Source {
    #[must_use]
    pub fn real() -> Source {
        let mut kinds: Vec<KindRow> = KINDS
            .iter()
            .map(|(name, _, _)| KindRow {
                name: (*name).to_owned(),
                written: written_cell(name),
                retired: CONTRACT
                    .kind(name)
                    .is_some_and(|spec| spec.retired.is_some()),
            })
            .collect();
        kinds.sort_by(|left, right| left.name.cmp(&right.name));
        let machines = machines::built()
            .iter()
            .map(|machine| MachineRow {
                name: machine.name.to_owned(),
                states: machine.states_cell(),
            })
            .collect();
        Source { kinds, machines }
    }
}

fn written_cell(kind: &str) -> String {
    match CONTRACT.kind(kind) {
        Some(spec) if spec.retired.is_none() && !spec.writers().is_empty() => spec
            .writers()
            .iter()
            .map(|writer| format!("`{writer}`"))
            .collect::<Vec<_>>()
            .join(", "),
        _ => RETIRED.to_owned(),
    }
}

struct Row {
    line: usize,
    text: String,
}

impl Row {
    fn segments(&self) -> Vec<&str> {
        self.text.split('|').collect()
    }

    fn cells(&self) -> Vec<String> {
        let segments = self.segments();
        if segments.len() < 3 {
            return Vec::new();
        }
        segments[1..segments.len() - 1]
            .iter()
            .map(|cell| cell.trim_matches(' ').to_owned())
            .collect()
    }
}

struct Read {
    open: usize,
    header: Vec<String>,
    rows: Vec<Row>,
}

impl Read {
    fn column(&self, name: &str) -> Option<usize> {
        self.header.iter().position(|cell| cell == name)
    }

    fn cell(&self, row: &Row, name: &str) -> String {
        self.column(name)
            .and_then(|index| row.cells().get(index).cloned())
            .unwrap_or_default()
    }
}

fn open_line(text: &str, name: &str) -> usize {
    let open = format!("<!-- data: {name} -->");
    text.lines()
        .position(|line| line == open)
        .map_or(0, |index| index + 1)
}

fn read(text: &str, name: &str, columns: &[&str]) -> Result<Read, Vec<(usize, String)>> {
    let table = data_rows(text, name);
    if !table.problems.is_empty() {
        return Err(table.problems);
    }
    let open = open_line(text, name);
    let mut rows = table
        .rows
        .into_iter()
        .map(|(line, text)| Row { line, text });
    let Some(first) = rows.next() else {
        return Err(vec![(open, format!("the table {name} has no header row"))]);
    };
    let read = Read {
        open,
        header: first.cells(),
        rows: rows.collect(),
    };
    let missing: Vec<(usize, String)> = columns
        .iter()
        .filter(|column| read.column(column).is_none())
        .map(|column| {
            (
                first.line,
                format!("the table {name} has no {column} column"),
            )
        })
        .collect();
    if missing.is_empty() {
        Ok(read)
    } else {
        Err(missing)
    }
}

fn in_code(cell: &str) -> Vec<&str> {
    let mut spans = Vec::new();
    let mut rest = cell;
    while let Some(start) = rest.find('`') {
        let after = &rest[start + 1..];
        let Some(end) = after.find('`') else {
            break;
        };
        spans.push(&after[..end]);
        rest = &after[end + 1..];
    }
    spans
}

fn is_retired_row(cell: &str, retired: usize) -> bool {
    const COUNTS: [&str; 10] = [
        "no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
    ];
    retired > 0
        && !cell.starts_with('`')
        && COUNTS
            .get(retired)
            .is_some_and(|count| cell.starts_with(&format!("The {count} retired")))
}

fn kind_of(cell: &str) -> Option<&str> {
    let name = cell.strip_prefix('`')?.strip_suffix('`')?;
    (!name.is_empty() && !name.contains('`')).then_some(name)
}

struct Cell {
    line: usize,
    column: usize,
    text: String,
}

struct Found {
    problems: Vec<(usize, String)>,
    cells: Vec<Cell>,
}

fn generated_kinds(source: &Source, text: &str) -> Found {
    let mut found = Found {
        problems: Vec::new(),
        cells: Vec::new(),
    };
    let table = match read(text, KINDS_TABLE, &["Kind", "Writers the contract allows"]) {
        Ok(table) => table,
        Err(problems) => {
            found.problems = problems;
            return found;
        }
    };
    let written = table
        .column("Writers the contract allows")
        .unwrap_or_default();
    let by_name: BTreeMap<&str, &KindRow> = source
        .kinds
        .iter()
        .map(|kind| (kind.name.as_str(), kind))
        .collect();
    let mut seen: BTreeSet<String> = BTreeSet::new();
    let mut last: Option<String> = None;
    let retired = source.kinds.iter().filter(|kind| kind.retired).count();
    let mut group = false;
    for row in &table.rows {
        let cell = table.cell(row, "Kind");
        if is_retired_row(&cell, retired) {
            if group {
                found
                    .problems
                    .push((row.line, "the retired kinds have a second row".to_owned()));
                continue;
            }
            group = true;
            let have = table.cell(row, "Writers the contract allows");
            if have != RETIRED {
                found.problems.push((
                    row.line,
                    format!(
                        "the Writers the contract allows cell of the retired kinds is {have}, and the contract says {RETIRED}: {WRITE}"
                    ),
                ));
                found.cells.push(Cell {
                    line: row.line,
                    column: written,
                    text: RETIRED.to_owned(),
                });
            }
            continue;
        }
        let Some(name) = kind_of(&cell) else {
            found.problems.push((
                row.line,
                format!("the Kind cell {cell} is not one kind of the event enum in code quotes"),
            ));
            continue;
        };
        let Some(kind) = by_name.get(name) else {
            found.problems.push((
                row.line,
                format!("the kind {name} is not in the event enum, so the row goes"),
            ));
            continue;
        };
        if !seen.insert(name.to_owned()) {
            found
                .problems
                .push((row.line, format!("the kind {name} has a second row")));
            continue;
        }
        if let Some(before) = &last
            && before.as_str() > name
        {
            found.problems.push((
                row.line,
                format!("the kind {name} comes after {before}, and the rows are in the order of their Kind"),
            ));
        }
        last = Some(name.to_owned());
        let have = table.cell(row, "Writers the contract allows");
        if have != kind.written {
            found.problems.push((
                row.line,
                format!(
                    "the Writers the contract allows cell of {name} is {have}, and the contract's writers say {}: {WRITE}",
                    kind.written
                ),
            ));
            found.cells.push(Cell {
                line: row.line,
                column: written,
                text: kind.written.clone(),
            });
        }
    }
    for kind in &source.kinds {
        if !seen.contains(&kind.name) && !(kind.retired && group) {
            found.problems.push((
                table.open,
                format!(
                    "the event enum's kind {} has no row in {KINDS_TABLE}",
                    kind.name
                ),
            ));
        }
    }
    found
}

fn generated_machines(source: &Source, text: &str) -> Found {
    let mut found = Found {
        problems: Vec::new(),
        cells: Vec::new(),
    };
    let table = match read(text, MACHINES_TABLE, &["Machine", "States"]) {
        Ok(table) => table,
        Err(problems) => {
            found.problems = problems;
            return found;
        }
    };
    let states = table.column("States").unwrap_or_default();
    for machine in &source.machines {
        let rows: Vec<&Row> = table
            .rows
            .iter()
            .filter(|row| table.cell(row, "Machine") == machine.name)
            .collect();
        if rows.is_empty() {
            found.problems.push((
                table.open,
                format!(
                    "the machine {} that team-model holds has no row in {MACHINES_TABLE}",
                    machine.name
                ),
            ));
        }
        for row in rows {
            let have = table.cell(row, "States");
            if have != machine.states {
                found.problems.push((
                    row.line,
                    format!(
                        "the States cell of {} is {have}, and its table says {}: {WRITE}",
                        machine.name, machine.states
                    ),
                ));
                found.cells.push(Cell {
                    line: row.line,
                    column: states,
                    text: machine.states.clone(),
                });
            }
        }
    }
    found
}

#[must_use]
pub fn generated_problems(source: &Source, doc_path: &str, text: &str) -> Vec<Problem> {
    let mut found = generated_kinds(source, text).problems;
    found.extend(generated_machines(source, text).problems);
    found.sort_by_key(|(line, _)| *line);
    found
        .into_iter()
        .map(|(line, reason)| problem(doc_path, GENERATED_COLUMNS, line, reason))
        .collect()
}

#[must_use]
pub fn written(source: &Source, text: &str) -> String {
    let mut cells = generated_kinds(source, text).cells;
    cells.extend(generated_machines(source, text).cells);
    let mut by_line: BTreeMap<usize, Vec<&Cell>> = BTreeMap::new();
    for cell in &cells {
        by_line.entry(cell.line).or_default().push(cell);
    }
    let mut out = String::with_capacity(text.len());
    for (index, line) in text.split_inclusive('\n').enumerate() {
        let Some(replaced) = by_line.get(&(index + 1)) else {
            out.push_str(line);
            continue;
        };
        let (body, ending) = match line.strip_suffix('\n') {
            Some(body) => (body, "\n"),
            None => (line, ""),
        };
        let mut segments: Vec<String> = body.split('|').map(str::to_owned).collect();
        for cell in replaced {
            if let Some(segment) = segments.get_mut(cell.column + 1) {
                *segment = format!(" {} ", cell.text);
            }
        }
        out.push_str(&segments.join("|"));
        out.push_str(ending);
    }
    out
}

fn glob_matches(pattern: &str, path: &str) -> bool {
    fn within(pattern: &[u8], path: &[u8]) -> bool {
        match pattern.split_first() {
            None => path.is_empty(),
            Some((b'*', rest)) => {
                let reach = path
                    .iter()
                    .position(|byte| *byte == b'/')
                    .unwrap_or(path.len());
                (0..=reach).any(|skip| within(rest, &path[skip..]))
            }
            Some((byte, rest)) => path
                .split_first()
                .is_some_and(|(first, after)| first == byte && within(rest, after)),
        }
    }
    within(pattern.as_bytes(), path.as_bytes())
}

fn covers(row_path: &str, file: &str) -> bool {
    if row_path.ends_with('/') {
        file.starts_with(row_path)
    } else if row_path.contains('*') {
        glob_matches(row_path, file)
    } else {
        row_path == file
    }
}

fn exists(files: &[String], row_path: &str) -> bool {
    files.iter().any(|file| covers(row_path, file))
}

fn path_cells(table: &Read, column: &str) -> Vec<(usize, String)> {
    let mut paths = Vec::new();
    for row in &table.rows {
        for span in in_code(&table.cell(row, column)) {
            paths.push((row.line, span.to_owned()));
        }
    }
    paths
}

#[must_use]
pub fn path_problems(doc_path: &str, text: &str, files: &[String]) -> Vec<Problem> {
    let mut found = Vec::new();
    for name in PATH_TABLES {
        let column = if name == "port-map-library" {
            "Path"
        } else {
            "Script"
        };
        let table = match read(text, name, &[column]) {
            Ok(table) => table,
            Err(problems) => {
                found.extend(problems);
                continue;
            }
        };
        for row in &table.rows {
            let cell = table.cell(row, column);
            let paths = in_code(&cell);
            if paths.is_empty() {
                found.push((
                    row.line,
                    format!("the row of {name} names no path in code quotes"),
                ));
            }
            for path in paths {
                if !exists(files, path) {
                    found.push((
                        row.line,
                        format!("the path {path} of {name} is not in the tree"),
                    ));
                }
            }
        }
    }
    found.sort_by_key(|(line, _)| *line);
    found
        .into_iter()
        .map(|(line, reason)| problem(doc_path, PORT_MAP_PATHS, line, reason))
        .collect()
}

#[must_use]
pub fn bin_problems(doc_path: &str, text: &str, files: &[String]) -> Vec<Problem> {
    let mut rows: Vec<String> = Vec::new();
    let mut found: Vec<(usize, String)> = Vec::new();
    for name in PATH_TABLES {
        let column = if name == "port-map-library" {
            "Path"
        } else {
            "Script"
        };
        match read(text, name, &[column]) {
            Ok(table) => rows.extend(path_cells(&table, column).into_iter().map(|(_, path)| path)),
            Err(problems) => found.extend(problems),
        }
    }
    for file in files {
        if !file.starts_with(BIN) || file.starts_with(VENDOR) {
            continue;
        }
        if rows.iter().any(|row| covers(row, file)) {
            continue;
        }
        let table = if file.starts_with("bin/hooks/") {
            PATH_TABLES[1]
        } else if file.starts_with("bin/lib/") {
            PATH_TABLES[2]
        } else {
            PATH_TABLES[0]
        };
        found.push((
            open_line(text, table),
            format!("the file {file} has no row in {table} and is under no directory's row"),
        ));
    }
    found.sort_by_key(|(line, _)| *line);
    found
        .into_iter()
        .map(|(line, reason)| problem(doc_path, BIN_HAS_ROW, line, reason))
        .collect()
}

#[must_use]
pub fn record_problems(doc_path: &str, text: &str, files: &[String]) -> Vec<Problem> {
    let table = match read(text, RECORDS_TABLE, &["File", "Where"]) {
        Ok(table) => table,
        Err(problems) => {
            return problems
                .into_iter()
                .map(|(line, reason)| problem(doc_path, RECORDS_PATHS, line, reason))
                .collect();
        }
    };
    let mut found = Vec::new();
    for row in &table.rows {
        if table.cell(row, "Where") != THE_CODE {
            continue;
        }
        for path in in_code(&table.cell(row, "File")) {
            if !exists(files, path) {
                found.push(problem(
                    doc_path,
                    RECORDS_PATHS,
                    row.line,
                    format!("the path {path} of the code is not in the tree"),
                ));
            }
        }
    }
    found
}

fn says_what_is_to_build(step: &str) -> bool {
    step.find('(')
        .is_some_and(|open| step[open + 1..].contains(')') && !step[open + 1..].starts_with(')'))
}

#[must_use]
pub fn new_kind_problems(source: &Source, doc_path: &str, text: &str) -> Vec<Problem> {
    let table = match read(text, NEW_KINDS_TABLE, &["Kinds", "For", "Step"]) {
        Ok(table) => table,
        Err(problems) => {
            return problems
                .into_iter()
                .map(|(line, reason)| problem(doc_path, NEW_KINDS, line, reason))
                .collect();
        }
    };
    let known: BTreeSet<&str> = source.kinds.iter().map(|kind| kind.name.as_str()).collect();
    let mut found = Vec::new();
    for row in &table.rows {
        let mut named: Vec<String> = Vec::new();
        for column in ["Kinds", "For"] {
            let cell = table.cell(row, column);
            for span in in_code(&cell) {
                if known.contains(span) && !named.iter().any(|kind| kind == span) {
                    named.push(span.to_owned());
                }
            }
        }
        if named.is_empty() || says_what_is_to_build(&table.cell(row, "Step")) {
            continue;
        }
        found.push(problem(
            doc_path,
            NEW_KINDS,
            row.line,
            format!(
                "the kind {} is in the enum, and the Step cell of its row does not say in parentheses what is still to build",
                named.join(", ")
            ),
        ));
    }
    found
}

#[must_use]
pub fn problems_from(source: &Source, rules: &[Rule], tree: &dyn Tree) -> Vec<Problem> {
    let mut found = Vec::new();
    let doc = tree.text(DOC);
    let files = tree.files();
    for rule in rules {
        let mut of_doc = |check: &dyn Fn(&str) -> Vec<Problem>| match &doc {
            Some(text) => found.extend(check(text)),
            None => found.push(at_rule(rule, format!("its doc {DOC} is not in the tree"))),
        };
        match rule.id.as_str() {
            GENERATED_COLUMNS => of_doc(&|text| generated_problems(source, DOC, text)),
            PORT_MAP_PATHS => of_doc(&|text| path_problems(DOC, text, &files)),
            BIN_HAS_ROW => of_doc(&|text| bin_problems(DOC, text, &files)),
            RECORDS_PATHS => of_doc(&|text| record_problems(DOC, text, &files)),
            NEW_KINDS => of_doc(&|text| new_kind_problems(source, DOC, text)),
            _ => {}
        }
    }
    found
}

#[must_use]
pub fn problems(rules: &[Rule], tree: &dyn Tree) -> Vec<Problem> {
    problems_from(&Source::real(), rules, tree)
}
