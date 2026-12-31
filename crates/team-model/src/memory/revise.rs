use std::collections::BTreeMap;

use super::due::End;
use super::{
    ASKED, Directory, Front, INDEX, Keys, METADATA, TOPIC, UNTIL, WORD, bare, file, is_topic_file,
    links, mark, read, valid_name, value, without_own_lines,
};
use crate::event::ProposalKind;
use crate::ids::{ProposalId, TaskId};
use crate::proposal::ProposalState;

const VERBS: &str = "keep, replace, retire, ask, file, ticket or drop";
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RuleVerb {
    File,
    Ticket,
    Drop,
}

impl RuleVerb {
    fn of(word: &str) -> Option<Self> {
        match word {
            "file" => Some(Self::File),
            "ticket" => Some(Self::Ticket),
            "drop" => Some(Self::Drop),
            _ => None,
        }
    }

    fn fields(self) -> &'static [&'static str] {
        match self {
            Self::File => &["file", "proposal", "topic or index"],
            Self::Ticket => &["ticket", "proposal", "summary"],
            Self::Drop => &["drop", "proposal", "reason"],
        }
    }

    fn becomes(self) -> &'static str {
        match self {
            Self::File => "filed",
            Self::Ticket => "made work",
            Self::Drop => "dropped",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuleRow {
    pub line: usize,
    pub verb: RuleVerb,
    pub proposal: ProposalId,
    pub argument: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    pub kind: ProposalKind,
    pub ticketed: bool,
    pub state: ProposalState,
    pub project: String,
    pub name: Option<String>,
    pub unfiled: bool,
    pub barred: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Changes {
    rows: Vec<Row>,
    rules: Vec<RuleRow>,
    problems: Vec<(usize, String)>,
}

pub struct Against<'a> {
    pub task: &'a TaskId,
    pub project: &'a str,
    pub directories: &'a [Directory],
    pub replacements: &'a BTreeMap<String, String>,
    pub findings: &'a BTreeMap<String, String>,
    pub candidates: &'a BTreeMap<String, Candidate>,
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
    Unlist,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Step {
    Memory {
        directory: String,
        memory: String,
        mark: String,
        act: Act,
    },
    Rule(RuleRow),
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
    mark: String,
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

enum Parsed {
    Memory(Row),
    Rule(RuleRow),
}

fn filled(fields: &[&str], named: &[&str]) -> Result<(), String> {
    let word = fields.first().copied().unwrap_or_default();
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
    Ok(())
}

fn row(line: usize, text: &str) -> Result<Parsed, String> {
    let fields: Vec<&str> = text.split('\t').map(str::trim).collect();
    let word = fields.first().copied().unwrap_or_default();
    if let Some(verb) = Verb::of(word) {
        filled(&fields, verb.fields())?;
        return memory_row(line, verb, &fields).map(Parsed::Memory);
    }
    if let Some(verb) = RuleVerb::of(word) {
        filled(&fields, verb.fields())?;
        return rule_row(line, verb, &fields).map(Parsed::Rule);
    }
    Err(format!("{word:?} is no verb of a changes file: {VERBS}"))
}

fn rule_row(line: usize, verb: RuleVerb, fields: &[&str]) -> Result<RuleRow, String> {
    let field = |at: usize| fields.get(at).copied().unwrap_or_default();
    let (proposal, argument) = (field(1), field(2));
    if argument.contains('\r') {
        return Err("field 3 is one line of text".to_owned());
    }
    Ok(RuleRow {
        line,
        verb,
        proposal: ProposalId::new(proposal)
            .map_err(|_| format!("{proposal:?} is no proposal id"))?,
        argument: argument.to_owned(),
    })
}

fn memory_row(line: usize, verb: Verb, fields: &[&str]) -> Result<Row, String> {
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

fn marks(lines: &[&str], key: &str) -> bool {
    lines
        .iter()
        .filter_map(|line| value(line, key))
        .any(|held| !held.trim().is_empty())
}

fn carries(text: &str, key: &str) -> bool {
    Front::of(text).is_some_and(|front| marks(&front.lines, key))
}

#[must_use]
pub fn unlisted_warning(memory: &str) -> String {
    format!(
        "no line of MEMORY.md or a topic note links {memory}, so its new description is in no listing"
    )
}

#[must_use]
pub fn is_daniels(text: &str) -> bool {
    let lines = Front::of(text).map_or_else(|| text.lines().collect(), |front| front.lines);
    marks(&lines, WORD) || marks(&lines, ASKED)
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
        let mark_held = held.mark();
        let ((act, done), note) = match row.verb {
            Verb::Keep => ((self.kept(row, &held, Act::Stamp)?, false), None),
            Verb::Ask => ((self.kept(row, &held, Act::Ask)?, false), None),
            Verb::Retire if matches!(held, Held::Missing) => ((Act::Unlist, true), None),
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
            mark: mark_held,
            act,
            done,
            note,
        })
    }

    fn ruled(&self, row: &RuleRow, rules: &[RuleRow]) -> Result<Change, String> {
        let id = &row.proposal;
        let Some(candidate) = self.candidates.get(id.as_str()) else {
            return Err(format!("{id} was never proposed"));
        };
        if candidate.kind != ProposalKind::Rule && !candidate.ticketed {
            return Err(format!(
                "{id} is a {} proposal, not a rule",
                candidate.kind.as_str()
            ));
        }
        if candidate.project != self.project {
            return Err(format!(
                "{id} is a rule of {}, not of {}",
                candidate.project, self.project
            ));
        }
        let done = candidate.is_done(row.verb);
        let is_refiled = candidate.unfiled && row.verb == RuleVerb::File;
        if !done && !candidate.waits() && !is_refiled {
            let state = candidate.state.name();
            let article = if state.starts_with(['a', 'e', 'o']) {
                "an"
            } else {
                "a"
            };
            return Err(format!(
                "{id} is {article} {state} {} proposal: only a proposed rule is {}",
                candidate.kind.as_str(),
                row.verb.becomes()
            ));
        }
        let path = candidate
            .name
            .as_deref()
            .and_then(|name| file(self.project, name).ok())
            .map(|path| path.display().to_string());
        if row.verb == RuleVerb::File && !done {
            self.fileable(row, candidate, path.as_deref(), rules)?;
        }
        let said = match row.verb {
            RuleVerb::File => match path {
                Some(path) => format!("filed {id} as {path}"),
                None => format!("filed {id}"),
            },
            RuleVerb::Ticket => format!("ticketed {id}"),
            RuleVerb::Drop => format!("dropped {id}"),
        };
        Ok(Change {
            turn: Turn::Rule,
            lines: vec![if done {
                format!("{said}: already done")
            } else {
                said
            }],
            warning: None,
            step: (!done).then(|| Step::Rule(row.clone())),
        })
    }

    fn fileable(
        &self,
        row: &RuleRow,
        candidate: &Candidate,
        path: Option<&str>,
        rules: &[RuleRow],
    ) -> Result<(), String> {
        let id = &row.proposal;
        if let (false, Some(name), Some(path)) = (candidate.unfiled, &candidate.name, path) {
            let is_held = self.directories.iter().any(|directory| {
                directory.project == self.project
                    && !matches!(Held::of(directory, name), Held::Missing)
            });
            if is_held {
                return Err(format!(
                    "{path} is there already: replace that memory with the right text and drop the rule"
                ));
            }
            let twin = rules.iter().find(|other| {
                other.verb == RuleVerb::File
                    && other.proposal != *id
                    && self
                        .candidates
                        .get(other.proposal.as_str())
                        .is_some_and(|other| {
                            (other.waits() || other.unfiled)
                                && other.project == self.project
                                && other.name.as_ref() == Some(name)
                        })
            });
            if let Some(twin) = twin {
                return Err(format!(
                    "{id} and the rule at line {} are both named {name}",
                    twin.line
                ));
            }
        }
        if let Some(why) = &candidate.barred {
            return Err(why.clone());
        }
        match self.findings.get(id.as_str()) {
            Some(found) => Err(format!("the content scan refuses {id}: {found}")),
            None => Ok(()),
        }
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

fn rule_counts(rules: &[RuleRow]) -> Option<String> {
    let count = |verb: RuleVerb| rules.iter().filter(|row| row.verb == verb).count();
    let [filed, ticketed, dropped] = [RuleVerb::File, RuleVerb::Ticket, RuleVerb::Drop].map(count);
    (!rules.is_empty())
        .then(|| format!("rules: {filed} filed, {ticketed} ticketed, {dropped} dropped"))
}

impl Candidate {
    pub fn waits(&self) -> bool {
        self.kind == ProposalKind::Rule && self.state == ProposalState::Proposed
    }

    fn is_done(&self, verb: RuleVerb) -> bool {
        let is_over = matches!(self.state, ProposalState::Dropped | ProposalState::Expired);
        match verb {
            RuleVerb::File => {
                self.kind == ProposalKind::Rule
                    && self.state == ProposalState::Approved
                    && !self.unfiled
            }
            RuleVerb::Ticket => self.ticketed && !is_over,
            RuleVerb::Drop => self.state == ProposalState::Dropped,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Turn {
    Replace,
    Stamp,
    Rule,
    Retire,
}

struct Change {
    turn: Turn,
    lines: Vec<String>,
    warning: Option<String>,
    step: Option<Step>,
}

impl Judged<'_> {
    fn turn(&self) -> Turn {
        match self.act {
            Act::Replace(_) => Turn::Replace,
            Act::Stamp | Act::Ask => Turn::Stamp,
            Act::Retire | Act::Unlist => Turn::Retire,
        }
    }

    fn change(self, against: &Against<'_>) -> Change {
        Change {
            turn: self.turn(),
            lines: self.lines(),
            warning: (self.row.verb == Verb::Replace && against.unlisted(self.row))
                .then(|| unlisted_warning(&self.row.key())),
            step: Some(Step::Memory {
                directory: self.row.directory.clone(),
                memory: self.row.memory.clone(),
                mark: self.mark,
                act: self.act,
            }),
        }
    }

    fn lines(&self) -> Vec<String> {
        let key = self.row.key();
        let said = match (&self.act, self.done) {
            (Act::Replace(_), false) => Some(format!("replaced {key}")),
            (Act::Replace(_), true) => Some(format!("replaced {key}: already replaced")),
            (Act::Stamp, _) => None,
            (Act::Ask, _) => Some(format!("asked {key}")),
            (Act::Retire, _) => Some(format!("retired {key}: {}", self.row.reason)),
            (Act::Unlist, _) => Some(format!("retired {key}: already gone")),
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
            let (key, row) = match row(line, raw) {
                Ok(Parsed::Memory(row)) => (row.key(), Parsed::Memory(row)),
                Ok(Parsed::Rule(row)) => (row.proposal.to_string(), Parsed::Rule(row)),
                Err(why) => {
                    changes.problems.push((line, why));
                    continue;
                }
            };
            if let Some(first) = row_at.get(&key) {
                let why = format!("{key} has two rows, the first at line {first}");
                changes.problems.push((line, why));
                continue;
            }
            row_at.insert(key, line);
            match row {
                Parsed::Memory(row) => changes.rows.push(row),
                Parsed::Rule(row) => changes.rules.push(row),
            }
        }
        changes
    }

    pub fn replaces(&self) -> impl Iterator<Item = &Row> {
        self.rows.iter().filter(|row| row.verb == Verb::Replace)
    }

    pub fn rules(&self) -> impl Iterator<Item = &RuleRow> {
        self.rules.iter()
    }

    pub fn plan(&self, against: &Against<'_>) -> Result<Plan, Vec<String>> {
        let mut problems = self.problems.clone();
        let mut changes = Vec::new();
        for row in &self.rows {
            match against.judged(row) {
                Ok(fit) => changes.push(fit.change(against)),
                Err(whys) => problems.extend(whys.into_iter().map(|why| (row.line, why))),
            }
        }
        for row in &self.rules {
            match against.ruled(row, &self.rules) {
                Ok(change) => changes.push(change),
                Err(why) => problems.push((row.line, why)),
            }
        }
        if !problems.is_empty() {
            problems.sort_by_key(|(line, _)| *line);
            return Err(problems
                .into_iter()
                .map(|(line, why)| format!("line {line}: {why}"))
                .collect());
        }
        changes.sort_by_key(|change| change.turn);
        let mut plan = Plan::default();
        if against.dry_run {
            plan.lines.push("dry run: nothing written".to_owned());
        }
        for change in changes {
            plan.lines.extend(change.lines);
            plan.warnings.extend(change.warning);
            plan.steps.extend(change.step.filter(|_| !against.dry_run));
        }
        plan.lines.extend(against.counts(&self.rows));
        plan.lines.extend(rule_counts(&self.rules));
        Ok(plan)
    }
}
