use std::collections::BTreeMap;

use super::due::End;
use super::{
    ASKED, Directory, Front, INDEX, Keys, METADATA, TOPIC, UNTIL, WORD, bare, is_topic_file, links,
    mark, read, valid_name, value, without_own_lines,
};
use crate::ids::TaskId;

const VERBS: &str = "keep, replace, retire or ask";
const INDEX_STEM: &str = "memory";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verb {
    Keep,
    Replace,
    Retire,
    Ask,
}

impl Verb {
    fn of(word: &str) -> Option<Self> {
        match word {
            "keep" => Some(Self::Keep),
            "replace" => Some(Self::Replace),
            "retire" => Some(Self::Retire),
            "ask" => Some(Self::Ask),
            _ => None,
        }
    }

    fn fields(self) -> &'static [&'static str] {
        match self {
            Self::Keep => &["keep", "directory", "memory", "mark"],
            Self::Replace => &["replace", "directory", "memory", "mark", "reason"],
            Self::Retire => &["retire", "directory", "memory", "mark", "reason"],
            Self::Ask => &["ask", "directory", "memory", "mark", "question"],
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    pub line: usize,
    pub verb: Verb,
    pub directory: String,
    pub memory: String,
    pub mark: String,
    pub reason: String,
}

impl Row {
    #[must_use]
    pub fn key(&self) -> String {
        format!("{}/{}", self.directory, self.memory)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Changes {
    rows: Vec<Row>,
    problems: Vec<(usize, String)>,
}

pub struct Against<'a> {
    pub task: &'a TaskId,
    pub project: &'a str,
    pub directories: &'a [Directory],
    pub replacements: &'a BTreeMap<String, String>,
    pub findings: &'a BTreeMap<String, String>,
    pub until: &'a dyn Fn(&str) -> End,
    pub answered: bool,
    pub dry_run: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Act {
    Replace(String),
    Stamp,
    Ask,
    Retire,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Step {
    pub directory: String,
    pub memory: String,
    pub act: Act,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Plan {
    pub steps: Vec<Step>,
    pub lines: Vec<String>,
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Note {
    Unguarded,
    Waits,
}

struct Judged<'a> {
    row: &'a Row,
    act: Act,
    done: bool,
    note: Option<Note>,
}

enum Held<'a> {
    Missing,
    Unread,
    Broken(&'a str, String),
    Readable(&'a str),
}

impl<'a> Held<'a> {
    fn of(directory: &'a Directory, name: &str) -> Self {
        let file = format!("{name}.md");
        if directory.unread.contains(&file) {
            return Self::Unread;
        }
        let Some(text) = directory.files.get(&file) else {
            return Self::Missing;
        };
        match read(text) {
            Ok(memory) if memory.name == name => Self::Readable(text),
            Ok(memory) => Self::Broken(text, format!("names {}", memory.name)),
            Err(why) => Self::Broken(text, format!("is not one memory ({why})")),
        }
    }

    fn mark(&self) -> String {
        match self {
            Self::Missing | Self::Unread => mark(None),
            Self::Broken(text, _) | Self::Readable(text) => mark(Some(text)),
        }
    }
}

fn row(line: usize, text: &str) -> Result<Row, String> {
    let fields: Vec<&str> = text.split('\t').map(str::trim).collect();
    let word = fields.first().copied().unwrap_or_default();
    let verb =
        Verb::of(word).ok_or_else(|| format!("{word:?} is no verb of a changes file: {VERBS}"))?;
    let named = verb.fields();
    if fields.len() != named.len() {
        return Err(format!(
            "a {word} row has {} fields ({}), not {}",
            named.len(),
            named.join(", "),
            fields.len()
        ));
    }
    if let Some(empty) = fields.iter().position(|field| field.is_empty()) {
        return Err(format!("field {} is empty", empty + 1));
    }
    let field = |at: usize| fields.get(at).copied().unwrap_or_default().to_owned();
    let (directory, memory) = (field(1), field(2));
    if !valid_name(&directory) {
        return Err(format!("{directory:?} is no directory name"));
    }
    if !valid_name(&memory) {
        return Err(format!(
            "{memory:?} is no memory name: letters, digits, dots, dashes and underscores"
        ));
    }
    let lower = memory.to_ascii_lowercase();
    if lower == INDEX_STEM {
        return Err(format!("{memory} is the directory's index, not a memory"));
    }
    if lower.starts_with(TOPIC) {
        return Err(format!(
            "{memory} starts with {TOPIC}, which names a topic note, not a memory"
        ));
    }
    Ok(Row {
        line,
        verb,
        directory,
        memory,
        mark: field(3),
        reason: field(4),
    })
}

fn has_line(front: &Front<'_>, key: &str) -> bool {
    front.lines.iter().any(|line| value(line, key).is_some())
}

fn carries(text: &str, key: &str) -> bool {
    Front::of(text).is_some_and(|front| {
        front
            .lines
            .iter()
            .filter_map(|line| value(line, key))
            .any(|held| !held.trim().is_empty())
    })
}

#[must_use]
pub fn unlisted_warning(memory: &str) -> String {
    format!(
        "no line of MEMORY.md or a topic note links {memory}, so its new description is in no listing"
    )
}

#[must_use]
pub fn is_daniels(text: &str) -> bool {
    carries(text, WORD) || carries(text, ASKED)
}

fn is_label(old: &str, new: &str) -> bool {
    let (old, new) = (without_own_lines(old), without_own_lines(new));
    let (Some(before), Some(mut after)) = (Front::of(&old), Front::of(&new)) else {
        return false;
    };
    let mut added = false;
    for key in [WORD, UNTIL] {
        let at = after
            .lines
            .iter()
            .position(|line| value(line, key).is_some_and(|held| !held.trim().is_empty()));
        if let Some(at) = at.filter(|_| !has_line(&before, key)) {
            after.lines.remove(at);
            added = true;
        }
    }
    if before.block_at().is_none()
        && let Some(at) = after
            .lines
            .iter()
            .position(|line| bare(line).trim_end().strip_suffix(':') == Some(METADATA))
    {
        after.lines.remove(at);
    }
    added
        && before.opening == after.opening
        && before.lines == after.lines
        && before.rest == after.rest
}

fn is_listed(directory: &Directory, name: &str) -> bool {
    directory
        .files
        .iter()
        .filter(|(file, _)| *file == INDEX || is_topic_file(file))
        .any(|(_, text)| text.lines().any(|line| links(line, name)))
}

impl Against<'_> {
    fn unfit(&self, row: &Row, new: &str) -> Option<String> {
        match read(new) {
            Err(why) => return Some(format!("its replacement is not one memory: {why}")),
            Ok(memory) if memory.name != row.memory => {
                return Some(format!(
                    "its replacement names {}, not {}",
                    memory.name, row.memory
                ));
            }
            Ok(_) => {}
        }
        let until = Keys::of(new).until?;
        match (self.until)(&until) {
            End::Unreadable => Some(format!("its replacement's until is no condition: {until}")),
            End::None | End::NotYet | End::Met => None,
        }
    }

    fn unanswered(&self, row: &Row, old: &str, new: Option<&str>) -> Option<String> {
        let key = row.key();
        let task = self.task;
        if self.answered || new.is_some_and(|new| is_label(old, new)) {
            return None;
        }
        if is_daniels(old) {
            let ended = new.is_none()
                && Keys::of(old)
                    .until
                    .is_some_and(|until| (self.until)(&until) == End::Met);
            return (!ended).then(|| {
                format!("{key} is Daniel's (word or asked): {task} holds no answer of theirs to the ask memory")
            });
        }
        new.filter(|new| carries(new, WORD)).map(|_| {
            format!("it adds word to {key} and is no label, which changes no other line: {task} holds no answer of Daniel's to the ask memory")
        })
    }

    fn guarded(
        &self,
        row: &Row,
        held: &Held<'_>,
        new: Option<&str>,
    ) -> Result<Option<Note>, Vec<String>> {
        match held {
            Held::Missing => Ok(None),
            Held::Unread | Held::Broken(..) => Ok(Some(Note::Unguarded)),
            Held::Readable(old) => match self.unanswered(row, old, new) {
                None => Ok(None),
                Some(_) if self.dry_run => Ok(Some(Note::Waits)),
                Some(why) => Err(vec![why]),
            },
        }
    }

    fn kept(&self, row: &Row, held: &Held<'_>, act: Act) -> Result<Act, Vec<String>> {
        let key = row.key();
        let only = "so it takes only a replace or a retire";
        let text = match held {
            Held::Missing => return Err(vec![format!("{key} is not there")]),
            Held::Unread => return Err(vec![format!("{key} cannot be read, {only}")]),
            Held::Broken(_, why) => return Err(vec![format!("{key} {why}, {only}")]),
            Held::Readable(text) => text,
        };
        if let Some(why) = changed(row, held) {
            return Err(vec![why]);
        }
        let until = match row.verb {
            Verb::Keep => Keys::of(text).until,
            Verb::Replace | Verb::Retire | Verb::Ask => None,
        };
        let then = "replace it with another until, retire it or ask";
        match until.map(|until| ((self.until)(&until), until)) {
            Some((End::Met, until)) => Err(vec![format!("{key}'s until is met ({until}): {then}")]),
            Some((End::Unreadable, until)) => Err(vec![format!(
                "{key}'s until is no condition ({until}): {then}"
            )]),
            Some((End::None | End::NotYet, _)) | None => Ok(act),
        }
    }

    fn judged<'a>(&self, row: &'a Row) -> Result<Judged<'a>, Vec<String>> {
        let key = row.key();
        let Some(directory) = self
            .directories
            .iter()
            .find(|directory| directory.project == row.directory)
        else {
            let names: Vec<&str> = self
                .directories
                .iter()
                .map(|directory| directory.project.as_str())
                .collect();
            return Err(vec![format!(
                "{:?} is not one of {}'s memory directories: {}",
                row.directory,
                self.project,
                names.join(", ")
            )]);
        };
        let held = Held::of(directory, &row.memory);
        let ((act, done), note) = match row.verb {
            Verb::Keep => ((self.kept(row, &held, Act::Stamp)?, false), None),
            Verb::Ask => ((self.kept(row, &held, Act::Ask)?, false), None),
            Verb::Retire if matches!(held, Held::Missing) => ((Act::Retire, true), None),
            Verb::Retire => {
                if let Some(why) = changed(row, &held) {
                    return Err(vec![why]);
                }
                ((Act::Retire, false), self.guarded(row, &held, None)?)
            }
            Verb::Replace => {
                if matches!(held, Held::Missing) {
                    return Err(vec![format!("{key} is not there")]);
                }
                let Some(new) = self.replacements.get(&key) else {
                    let mut problems: Vec<String> = changed(row, &held).into_iter().collect();
                    problems.push(format!("its replacement {key}.md is missing"));
                    return Err(problems);
                };
                if let Held::Readable(old) = held
                    && mark(Some(old)) == mark(Some(new))
                {
                    ((Act::Replace(old.to_owned()), true), None)
                } else {
                    let scanned = self
                        .findings
                        .get(&key)
                        .map(|found| format!("the content scan refuses {key}: {found}"));
                    let problems: Vec<String> =
                        [changed(row, &held), self.unfit(row, new), scanned]
                            .into_iter()
                            .flatten()
                            .collect();
                    if !problems.is_empty() {
                        return Err(problems);
                    }
                    let note = self.guarded(row, &held, Some(new))?;
                    ((Act::Replace(new.clone()), false), note)
                }
            }
        };
        Ok(Judged {
            row,
            act,
            done,
            note,
        })
    }

    fn counts(&self, rows: &[Row]) -> Vec<String> {
        self.directories
            .iter()
            .filter_map(|directory| {
                let count = |verb: Verb| {
                    rows.iter()
                        .filter(|row| row.directory == directory.project && row.verb == verb)
                        .count()
                };
                let [kept, replaced, retired, asked] =
                    [Verb::Keep, Verb::Replace, Verb::Retire, Verb::Ask].map(count);
                (kept + replaced + retired + asked > 0).then(|| {
                    format!(
                        "{}: {kept} kept, {replaced} replaced, {retired} retired, {asked} asked",
                        directory.project
                    )
                })
            })
            .collect()
    }

    fn unlisted(&self, row: &Row) -> bool {
        self.directories.iter().any(|directory| {
            directory.project == row.directory && !is_listed(directory, &row.memory)
        })
    }
}

fn changed(row: &Row, held: &Held<'_>) -> Option<String> {
    (held.mark() != row.mark).then(|| format!("{} changed since it was read", row.key()))
}

impl Judged<'_> {
    fn turn(&self) -> u8 {
        match self.act {
            Act::Replace(_) => 0,
            Act::Stamp | Act::Ask => 1,
            Act::Retire => 2,
        }
    }

    fn lines(&self) -> Vec<String> {
        let key = self.row.key();
        let said = match (&self.act, self.done) {
            (Act::Replace(_), false) => Some(format!("replaced {key}")),
            (Act::Replace(_), true) => Some(format!("replaced {key}: already replaced")),
            (Act::Stamp, _) => None,
            (Act::Ask, _) => Some(format!("asked {key}")),
            (Act::Retire, false) => Some(format!("retired {key}: {}", self.row.reason)),
            (Act::Retire, true) => Some(format!("retired {key}: already gone")),
        };
        let note = self.note.map(|note| match note {
            Note::Unguarded => format!("unguarded: {key} was no readable memory"),
            Note::Waits => format!("waits for Daniel's answer: {key}"),
        });
        said.into_iter().chain(note).collect()
    }
}

impl Changes {
    #[must_use]
    pub fn parse(text: &str) -> Self {
        let mut changes = Self::default();
        let mut row_at: BTreeMap<String, usize> = BTreeMap::new();
        for (at, raw) in text.lines().enumerate() {
            let line = at + 1;
            if raw.trim().is_empty() || raw.starts_with('#') {
                continue;
            }
            let row = match row(line, raw) {
                Ok(row) => row,
                Err(why) => {
                    changes.problems.push((line, why));
                    continue;
                }
            };
            if let Some(first) = row_at.get(&row.key()) {
                let why = format!("{} has two rows, the first at line {first}", row.key());
                changes.problems.push((line, why));
                continue;
            }
            row_at.insert(row.key(), line);
            changes.rows.push(row);
        }
        changes
    }

    pub fn replaces(&self) -> impl Iterator<Item = &Row> {
        self.rows.iter().filter(|row| row.verb == Verb::Replace)
    }

    pub fn plan(&self, against: &Against<'_>) -> Result<Plan, Vec<String>> {
        let mut problems = self.problems.clone();
        let mut judged = Vec::new();
        for row in &self.rows {
            match against.judged(row) {
                Ok(fit) => judged.push(fit),
                Err(whys) => problems.extend(whys.into_iter().map(|why| (row.line, why))),
            }
        }
        if !problems.is_empty() {
            problems.sort_by_key(|(line, _)| *line);
            return Err(problems
                .into_iter()
                .map(|(line, why)| format!("line {line}: {why}"))
                .collect());
        }
        judged.sort_by_key(Judged::turn);
        let mut plan = Plan::default();
        if against.dry_run {
            plan.lines.push("dry run: nothing written".to_owned());
        }
        for change in judged {
            plan.lines.extend(change.lines());
            if change.row.verb == Verb::Replace && against.unlisted(change.row) {
                plan.warnings.push(unlisted_warning(&change.row.key()));
            }
            if !against.dry_run {
                plan.steps.push(Step {
                    directory: change.row.directory.clone(),
                    memory: change.row.memory.clone(),
                    act: change.act,
                });
            }
        }
        plan.lines.extend(against.counts(&self.rows));
        Ok(plan)
    }
}
