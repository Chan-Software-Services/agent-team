use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use team_model::event::FindingFate;
use team_model::ids::{FindingId, TaskId, Ts, slug};

use super::super::awaited_task;
use super::super::rows::evidence::holds_reference;
use super::super::rows::lines;
use super::list::{Read, Unread, read};
use super::patterns::{DUE_TASKS, SEARCH_CAUSE, Search, counts};

pub const SMALL_CAUSE_NOTES: usize = 10;

const NONE: &str = "-";
const USER: &str = "user";
pub(super) const REPEAT: &str = "repeat";
const GROUNDS: [&str; 4] = ["gone", "no-effect", REPEAT, "harmless"];
const SMALL: &str = "S";
const MEDIUM: &str = "M";
const USER_PRIORITY: &str = "2";
const PRIORITY: &str = "3";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LookProblem {
    NotAList,
    ListLine { line: usize },
    Project { of: String, asked: String },
    Cut { rows: usize, stated: usize },
    Row { line: usize, fault: RowFault },
    Missing { finding: FindingId },
    Cause { line: usize, fault: CauseFault },
    Unsearched { pattern: String, tasks: Vec<TaskId> },
    Search { pattern: String, fault: SearchFault },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RowFault {
    Shape,
    Finding(String),
    NotListed(FindingId),
    Second(FindingId),
    Fate(String),
    Cause(String),
    Pattern(String),
    Ground(String),
    Reason,
    NoCause(String),
    NoReference,
    Repeat,
    UserPriority(String),
    UserPattern,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CauseFault {
    Shape,
    Slug(String),
    Second(String),
    Size(String),
    Path {
        path: String,
        expected: &'static str,
    },
    Priority(String),
    After(String),
    NotOpen(String),
    Summary,
    TooMany(usize),
    NoNote(String),
    NoBody(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SearchFault {
    NotDue,
    Second(String),
}

fn named(tasks: &[TaskId], by: &str) -> String {
    tasks
        .iter()
        .map(TaskId::as_str)
        .collect::<Vec<_>>()
        .join(by)
}

impl std::error::Error for LookProblem {}

impl fmt::Display for LookProblem {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            LookProblem::NotAList => write!(to, "list.tsv: not the list of a notes look"),
            LookProblem::ListLine { line } => write!(to, "list.tsv:{line}: not a line of the list"),
            LookProblem::Project { of, asked } => {
                write!(to, "list.tsv: the list of {of}, not of {asked}")
            }
            LookProblem::Cut { rows, stated } => {
                write!(
                    to,
                    "list.tsv: {rows} rows, and its first lines say {stated}"
                )
            }
            LookProblem::Row { line, fault } => write!(to, "rows.tsv:{line}: {fault}"),
            LookProblem::Missing { finding } => write!(to, "{finding}: on the list, with no row"),
            LookProblem::Cause { line, fault } => write!(to, "causes.tsv:{line}: {fault}"),
            LookProblem::Unsearched { pattern, tasks } => write!(
                to,
                "pattern {pattern} is in the notes of {} tasks ({}): its notes go into the cause \
                 {SEARCH_CAUSE}{pattern}",
                tasks.len(),
                named(tasks, ", ")
            ),
            LookProblem::Search { pattern, fault } => {
                write!(to, "{SEARCH_CAUSE}{pattern}: {fault}")
            }
        }
    }
}

impl fmt::Display for RowFault {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            RowFault::Shape => write!(to, "not six tab-separated fields"),
            RowFault::Finding(text) => write!(to, "'{text}' is not a finding"),
            RowFault::NotListed(finding) => write!(to, "{finding} is not on the list"),
            RowFault::Second(finding) => write!(to, "a second row for {finding}"),
            RowFault::Fate(text) => write!(to, "the fate is patch or drop, not '{text}'"),
            RowFault::Cause(text) => write!(
                to,
                "a patch names its cause's slug and a drop '-', not '{text}'"
            ),
            RowFault::Pattern(text) => write!(
                to,
                "a patch names a pattern's slug or '-' and a drop '-', not '{text}'"
            ),
            RowFault::Ground(text) => write!(
                to,
                "the ground is gone, no-effect, repeat or harmless for a drop, user or '-' for a \
                 patch, not '{text}'"
            ),
            RowFault::Reason => write!(to, "no reason"),
            RowFault::NoCause(cause) => write!(to, "no row for the cause {cause} in causes.tsv"),
            RowFault::NoReference => write!(to, "the reason names nothing a reader can open"),
            RowFault::Repeat => write!(to, "a repeat names the finding that stays"),
            RowFault::UserPriority(cause) => {
                write!(to, "{cause} holds a user fault, so its priority is 2")
            }
            RowFault::UserPattern => write!(
                to,
                "a user fault has no pattern and does not wait for a search"
            ),
        }
    }
}

impl fmt::Display for CauseFault {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            CauseFault::Shape => write!(to, "not six tab-separated fields"),
            CauseFault::Slug(text) => write!(
                to,
                "a cause is a slug of lower-case letters, digits and hyphens, not '{text}'"
            ),
            CauseFault::Second(cause) => write!(to, "a second row for the cause {cause}"),
            CauseFault::Size(text) => {
                write!(to, "the size is S or M, and M for a search, not '{text}'")
            }
            CauseFault::Path { path, expected } => {
                write!(to, "this cause's path is {expected}, not '{path}'")
            }
            CauseFault::Priority(text) => write!(
                to,
                "the priority is 3, or 2 with a user's fault, not '{text}'"
            ),
            CauseFault::After(text) => write!(
                to,
                "after is '-', 'T<n> merged' or 'T<n> phase <k> merged', not '{text}'"
            ),
            CauseFault::NotOpen(task) => {
                write!(to, "{task} is not on the list's '# still open' line")
            }
            CauseFault::Summary => write!(to, "no summary"),
            CauseFault::TooMany(notes) => write!(
                to,
                "size S holds up to {SMALL_CAUSE_NOTES} notes, not {notes}"
            ),
            CauseFault::NoNote(cause) => write!(to, "no note's cause is {cause}"),
            CauseFault::NoBody(cause) => write!(to, "no file causes/{cause}.md"),
        }
    }
}

impl fmt::Display for SearchFault {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            SearchFault::NotDue => write!(to, "this search is not due"),
            SearchFault::Second(first) => {
                write!(to, "a second search: this look's is {SEARCH_CAUSE}{first}")
            }
        }
    }
}

pub(super) struct Row<'text> {
    line: usize,
    pub(super) finding: FindingId,
    pub(super) cause: Option<&'text str>,
    pub(super) pattern: Option<&'text str>,
    pub(super) ground: &'text str,
    pub(super) reason: &'text str,
}

impl Row<'_> {
    pub(super) fn user(&self) -> bool {
        self.ground == USER
    }
}

fn row<'text>(line: usize, text: &'text str) -> (Option<Row<'text>>, Vec<RowFault>) {
    let cells: Vec<&str> = text.split('\t').collect();
    let [finding, fate, cause, pattern, ground, reason] = cells.as_slice() else {
        return (None, vec![RowFault::Shape]);
    };
    let Ok(finding) = FindingId::new(*finding) else {
        return (None, vec![RowFault::Finding((*finding).to_owned())]);
    };
    let mut faults = Vec::new();
    let patch = if *fate == FindingFate::Patch.as_str() {
        Some(true)
    } else if *fate == FindingFate::Drop.as_str() {
        Some(false)
    } else {
        faults.push(RowFault::Fate((*fate).to_owned()));
        None
    };
    if let Some(patch) = patch {
        let fits = |value: &str| {
            if patch { slug(value) } else { value == NONE }
        };
        if !fits(cause) {
            faults.push(RowFault::Cause((*cause).to_owned()));
        }
        if !(fits(pattern) || *pattern == NONE) {
            faults.push(RowFault::Pattern((*pattern).to_owned()));
        }
        let grounded = if patch {
            *ground == USER || *ground == NONE
        } else {
            GROUNDS.contains(ground)
        };
        if !grounded {
            faults.push(RowFault::Ground((*ground).to_owned()));
        }
    }
    if reason.trim().is_empty() {
        faults.push(RowFault::Reason);
    } else if patch == Some(false) && !holds_reference(reason) {
        faults.push(RowFault::NoReference);
    }
    let given = |value: &'text str| (value != NONE && patch != Some(false)).then_some(value);
    let row = Row {
        line,
        finding,
        cause: given(cause),
        pattern: given(pattern),
        ground,
        reason,
    };
    (Some(row), faults)
}

struct Rows<'text> {
    rows: Vec<Row<'text>>,
    problems: Vec<LookProblem>,
}

fn rows<'text>(list: &Read, text: &'text str) -> Rows<'text> {
    let listed: BTreeSet<&FindingId> = list.findings.iter().collect();
    let mut seen = BTreeSet::new();
    let mut rows = Vec::new();
    let mut problems = Vec::new();
    for (line, text) in lines(text) {
        let mut fault = |fault| problems.push(LookProblem::Row { line, fault });
        let named = text
            .split('\t')
            .next()
            .and_then(|finding| FindingId::new(finding).ok());
        if let Some(finding) = named {
            if !listed.contains(&finding) {
                fault(RowFault::NotListed(finding));
                continue;
            }
            if !seen.insert(finding.clone()) {
                fault(RowFault::Second(finding));
                continue;
            }
        }
        let (row, faults) = row(line, text);
        rows.extend(row);
        faults.into_iter().for_each(fault);
    }
    problems.extend(
        list.findings
            .iter()
            .filter(|finding| !seen.contains(finding))
            .map(|finding| LookProblem::Missing {
                finding: finding.clone(),
            }),
    );
    Rows { rows, problems }
}

pub(super) fn stays(reason: &str) -> Option<FindingId> {
    reason.split_whitespace().find_map(|word| {
        let word = word.trim_matches(|mark: char| !mark.is_ascii_alphanumeric());
        FindingId::new(word).ok()
    })
}

fn repeats(list: &Read, rows: &[Row<'_>]) -> Vec<LookProblem> {
    let patched: BTreeSet<&FindingId> = rows
        .iter()
        .filter(|row| row.cause.is_some())
        .map(|row| &row.finding)
        .collect();
    rows.iter()
        .filter(|row| row.ground == REPEAT)
        .filter(|row| {
            stays(row.reason)
                .is_none_or(|stays| !patched.contains(&stays) && !list.kept.contains(&stays))
        })
        .map(|row| LookProblem::Row {
            line: row.line,
            fault: RowFault::Repeat,
        })
        .collect()
}

fn faults_of_users(rows: &[Row<'_>]) -> Vec<LookProblem> {
    rows.iter()
        .filter(|row| row.user())
        .filter(|row| {
            row.pattern.is_some()
                || row
                    .cause
                    .is_some_and(|cause| cause.starts_with(SEARCH_CAUSE))
        })
        .map(|row| LookProblem::Row {
            line: row.line,
            fault: RowFault::UserPattern,
        })
        .collect()
}

pub(super) struct Cause<'text> {
    pub(super) slug: &'text str,
    pub(super) size: &'text str,
    pub(super) path: &'text str,
    pub(super) priority: &'text str,
    pub(super) after: Option<&'text str>,
    pub(super) summary: &'text str,
}

fn causes<'text>(
    list: &Read,
    rows: &[Row<'_>],
    text: &'text str,
    has_body: &dyn Fn(&str) -> bool,
) -> (Vec<Cause<'text>>, Vec<LookProblem>) {
    let mut known = BTreeSet::new();
    let mut causes = Vec::new();
    let mut problems = Vec::new();
    for (line, text) in lines(text) {
        let cells: Vec<&str> = text.split('\t').collect();
        let [cause, size, path, priority, after, summary] = cells.as_slice() else {
            problems.push(LookProblem::Cause {
                line,
                fault: CauseFault::Shape,
            });
            known.extend(cells.first().copied());
            continue;
        };
        let mut faults = Vec::new();
        if !slug(cause) {
            faults.push(CauseFault::Slug((*cause).to_owned()));
        }
        if !known.insert(*cause) {
            faults.push(CauseFault::Second((*cause).to_owned()));
        }
        let notes: Vec<&Row<'_>> = rows
            .iter()
            .filter(|row| row.cause == Some(*cause))
            .collect();
        let user = notes.iter().find(|row| row.user());
        let search = cause.starts_with(SEARCH_CAUSE);
        if !(*size == MEDIUM || *size == SMALL && !search) {
            faults.push(CauseFault::Size((*size).to_owned()));
        }
        let expected = if user.is_some() {
            "bug"
        } else if search || *size == MEDIUM {
            "feature"
        } else {
            "small"
        };
        if *path != expected {
            faults.push(CauseFault::Path {
                path: (*path).to_owned(),
                expected,
            });
        }
        match user {
            Some(row) if *priority != USER_PRIORITY => problems.push(LookProblem::Row {
                line: row.line,
                fault: RowFault::UserPriority((*cause).to_owned()),
            }),
            None if *priority != PRIORITY => {
                faults.push(CauseFault::Priority((*priority).to_owned()));
            }
            Some(_) | None => {}
        }
        if *after != NONE {
            match awaited_task(after) {
                None => faults.push(CauseFault::After((*after).to_owned())),
                Some(task) if !list.open.iter().any(|open| open.as_str() == task) => {
                    faults.push(CauseFault::NotOpen(task));
                }
                Some(_) => {}
            }
        }
        if summary.trim().is_empty() {
            faults.push(CauseFault::Summary);
        }
        if *size == SMALL && notes.len() > SMALL_CAUSE_NOTES {
            faults.push(CauseFault::TooMany(notes.len()));
        }
        if slug(cause) && notes.is_empty() {
            faults.push(CauseFault::NoNote((*cause).to_owned()));
        }
        if slug(cause) && !has_body(cause) {
            faults.push(CauseFault::NoBody((*cause).to_owned()));
        }
        problems.extend(
            faults
                .into_iter()
                .map(|fault| LookProblem::Cause { line, fault }),
        );
        causes.push(Cause {
            slug: cause,
            size,
            path,
            priority,
            after: (*after != NONE).then_some(*after),
            summary,
        });
    }
    problems.extend(
        rows.iter()
            .filter_map(|row| Some((row.line, row.cause?)))
            .filter(|(_, cause)| slug(cause) && !known.contains(cause))
            .map(|(line, cause)| LookProblem::Row {
                line,
                fault: RowFault::NoCause(cause.to_owned()),
            }),
    );
    (causes, problems)
}

struct Due<'text> {
    pattern: &'text str,
    tasks: Vec<TaskId>,
}

fn counted(list: &Read, finding: &FindingId, search: &Search) -> Option<TaskId> {
    let mut parts = finding.as_str().split('/');
    let task = TaskId::new(parts.next()?).ok()?;
    let review = Ts::new(parts.next()?).ok()?;
    counts(&review, &list.at, search).then_some(task)
}

fn competing<'text>(list: &Read, rows: &[Row<'text>]) -> Vec<Due<'text>> {
    let mut patterns: BTreeMap<&str, Vec<&Row<'text>>> = BTreeMap::new();
    for row in rows.iter().filter(|row| !row.user()) {
        if let Some(pattern) = row.pattern {
            patterns.entry(pattern).or_default().push(row);
        }
    }
    let mut due: Vec<Due<'text>> = patterns
        .into_iter()
        .filter_map(|(pattern, notes)| {
            let known = list.patterns.get(pattern);
            let search = known.map_or(Search::Never, |known| known.search.clone());
            let mut tasks: Vec<TaskId> = known.map(|known| known.tasks.clone()).unwrap_or_default();
            tasks.extend(
                notes
                    .iter()
                    .filter_map(|row| counted(list, &row.finding, &search)),
            );
            tasks.sort_by_key(|task| (task.as_str().len(), task.clone()));
            tasks.dedup();
            (tasks.len() >= DUE_TASKS).then_some(Due { pattern, tasks })
        })
        .collect();
    due.sort_by_key(|due| std::cmp::Reverse(due.tasks.len()));
    due
}

fn searches(rows: &[Row<'_>], causes: &str, due: &[Due<'_>]) -> Vec<LookProblem> {
    let mut problems = Vec::new();
    let winner = due.first();
    if let Some(winner) = winner {
        let cause = format!("{SEARCH_CAUSE}{}", winner.pattern);
        if rows
            .iter()
            .filter(|row| row.pattern == Some(winner.pattern) && !row.user())
            .any(|row| row.cause != Some(cause.as_str()))
        {
            problems.push(LookProblem::Unsearched {
                pattern: winner.pattern.to_owned(),
                tasks: winner.tasks.clone(),
            });
        }
    }
    let named: BTreeSet<&str> = lines(causes)
        .filter_map(|(_, line)| line.split('\t').next())
        .chain(rows.iter().filter_map(|row| row.cause))
        .filter_map(|cause| cause.strip_prefix(SEARCH_CAUSE))
        .collect();
    for pattern in named {
        let fault = match winner {
            Some(winner) if winner.pattern == pattern => continue,
            Some(winner) if due.iter().any(|due| due.pattern == pattern) => {
                SearchFault::Second(winner.pattern.to_owned())
            }
            Some(_) | None => SearchFault::NotDue,
        };
        problems.push(LookProblem::Search {
            pattern: pattern.to_owned(),
            fault,
        });
    }
    problems
}

fn summary(list: &Read, rows: &[Row<'_>], due: &[Due<'_>]) -> String {
    let patched = rows.iter().filter(|row| row.cause.is_some()).count();
    let causes: BTreeSet<&str> = rows.iter().filter_map(|row| row.cause).collect();
    let dropped = |ground: &str| rows.iter().filter(|row| row.ground == ground).count();
    let [gone, no_effect, repeat, harmless] = GROUNDS.map(dropped);
    let mut lines = vec![
        format!(
            "{} notes: {patched} into {} causes, {} dropped",
            list.findings.len(),
            causes.len(),
            rows.len().saturating_sub(patched)
        ),
        format!(
            "dropped: {gone} gone, {no_effect} no effect now, {repeat} repeats, {harmless} \
             harmless wording"
        ),
        format!(
            "{} faults a user would hit that no reviewer had marked",
            rows.iter().filter(|row| row.user()).count()
        ),
    ];
    let mut due = due.iter();
    lines.push(due.next().map_or_else(
        || "search: none".to_owned(),
        |first| format!("search: {} ({})", first.pattern, named(&first.tasks, ", ")),
    ));
    let others: Vec<&str> = due.map(|due| due.pattern).collect();
    if !others.is_empty() {
        lines.push(format!("also due: {}", others.join(", ")));
    }
    lines.push(String::new());
    lines.join("\n")
}

pub(super) struct Checked<'text> {
    pub(super) summary: String,
    pub(super) rows: Vec<Row<'text>>,
    pub(super) causes: Vec<Cause<'text>>,
}

pub fn check(
    project: &str,
    list: &str,
    rows_text: &str,
    causes_text: &str,
    has_body: &dyn Fn(&str) -> bool,
) -> Result<String, Vec<LookProblem>> {
    parsed(project, list, rows_text, causes_text, has_body).map(|checked| checked.summary)
}

pub(super) fn parsed<'text>(
    project: &str,
    list: &str,
    rows_text: &'text str,
    causes_text: &'text str,
    has_body: &dyn Fn(&str) -> bool,
) -> Result<Checked<'text>, Vec<LookProblem>> {
    let list = read(list).map_err(|unread| {
        vec![match unread {
            Unread::Head => LookProblem::NotAList,
            Unread::Line(line) => LookProblem::ListLine { line },
        }]
    })?;
    let mut problems = Vec::new();
    if list.project != project {
        problems.push(LookProblem::Project {
            of: list.project.clone(),
            asked: project.to_owned(),
        });
    }
    if list.findings.len() != list.stated {
        problems.push(LookProblem::Cut {
            rows: list.findings.len(),
            stated: list.stated,
        });
    }
    let Rows {
        rows,
        problems: of_rows,
    } = rows(&list, rows_text);
    let due = competing(&list, &rows);
    problems.extend(of_rows);
    problems.extend(repeats(&list, &rows));
    problems.extend(faults_of_users(&rows));
    let (causes, of_causes) = causes(&list, &rows, causes_text, has_body);
    problems.extend(of_causes);
    problems.extend(searches(&rows, causes_text, &due));
    if problems.is_empty() {
        Ok(Checked {
            summary: summary(&list, &rows, &due),
            rows,
            causes,
        })
    } else {
        Err(problems)
    }
}
