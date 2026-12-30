use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use jiff::civil::Date;

use crate::chain::sha256_hex;
use crate::error::{Error, ItemReason};
use crate::event::ProposalKind;
use crate::ids::{ProposalId, TaskId};

pub mod due;
pub mod revise;

pub const DIRECTORY: &str = "memory";
pub const INDEX: &str = "MEMORY.md";
const FENCE: &str = "---";
pub const TOPIC: &str = "topic-";
pub const INDEX_LINES: usize = 200;
pub const INDEX_CHARACTERS: usize = 25_000;
pub const HEADROOM_LINES: usize = 150;
pub const HEADROOM_CHARACTERS: usize = 18_750;
pub const NOTE_BYTES: usize = 4_096;
const LINE_CAP: usize = 200;
const TOPIC_LINE_CAP: usize = 150;
const CUT: &str = "...";
const LINE_START: &str = "- [";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Memory {
    pub name: String,
    pub description: String,
    pub kind: Option<String>,
    pub text: String,
    pub first: Option<String>,
}

impl Memory {
    #[must_use]
    pub fn kind(&self) -> ProposalKind {
        if self.kind.as_deref() == Some("feedback") {
            ProposalKind::Rule
        } else {
            ProposalKind::Fact
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Split {
    pub memories: Vec<Memory>,
    pub unread: Vec<String>,
}

pub fn refused(why: String) -> Error {
    Error::from(ItemReason::MemoryRefused(why))
}

fn value(line: &str, key: &str) -> Option<String> {
    let text = line
        .trim_start()
        .strip_prefix(key)?
        .strip_prefix(':')?
        .trim();
    let unquoted = ['"', '\'']
        .iter()
        .find_map(|quote| text.strip_prefix(*quote)?.strip_suffix(*quote))
        .unwrap_or(text);
    Some(unquoted.to_owned())
}

#[must_use]
pub fn valid_name(name: &str) -> bool {
    ProposalId::new(name).is_ok()
}

fn block(body: &[&str]) -> Result<Memory, String> {
    let mut parts = body.splitn(2, |line| *line == FENCE);
    let front = parts.next().unwrap_or_default();
    let top = |key: &str| {
        front
            .iter()
            .filter(|line| !line.starts_with([' ', '\t']))
            .find_map(|line| value(line, key))
    };
    let name = top("name").unwrap_or_default();
    if !valid_name(&name) {
        return Err(format!(
            "a memory's name is letters, digits, dots, dashes and underscores, not {name:?}"
        ));
    }
    if Some(name.to_ascii_uppercase().as_str()) == INDEX.strip_suffix(".md") {
        return Err(format!(
            "a memory may not be named {name}, which is its directory's index"
        ));
    }
    if name.to_ascii_lowercase().starts_with(TOPIC) {
        return Err(format!(
            "a memory may not be named {name}: a name starting with {TOPIC} is a topic note's"
        ));
    }
    let Some(after) = parts.next() else {
        return Err(format!(
            "the memory {name}'s front matter has no closing ---"
        ));
    };
    let description = top("description").filter(|text| !text.is_empty());
    let Some(description) = description else {
        return Err(format!("the memory {name} has no description"));
    };
    let content = after
        .iter()
        .rposition(|line| !line.trim().is_empty())
        .map_or(0, |last| last + 1);
    let mut text = [FENCE]
        .iter()
        .chain(body)
        .take(front.len() + 2 + content)
        .copied()
        .collect::<Vec<&str>>()
        .join("\n");
    text.push('\n');
    Ok(Memory {
        name,
        description,
        kind: front.iter().find_map(|line| value(line, "type")),
        text,
        first: after
            .iter()
            .map(|line| line.trim())
            .find(|line| !line.is_empty())
            .map(str::to_owned),
    })
}

#[must_use]
pub fn split(text: &str) -> Split {
    let mut before = None;
    let mut bodies: Vec<Vec<&str>> = Vec::new();
    let mut lines = text.lines().peekable();
    while let Some(line) = lines.next() {
        if line == FENCE && lines.peek().is_some_and(|next| next.starts_with("name:")) {
            bodies.push(Vec::new());
        } else if let Some(body) = bodies.last_mut() {
            body.push(line);
        } else if before.is_none() && !line.trim().is_empty() {
            before = Some(line);
        }
    }
    let mut split = Split::default();
    if let Some(line) = before {
        split.unread.push(format!(
            "the text before the first memory is no memory: {}",
            line.trim()
        ));
    }
    for body in &bodies {
        match block(body) {
            Ok(memory) => split.memories.push(memory),
            Err(why) => split.unread.push(why),
        }
    }
    split
}

pub fn read(text: &str) -> Result<Memory, Error> {
    let mut split = split(text);
    if let Some(why) = split.unread.pop() {
        return Err(refused(why));
    }
    match split.memories.len() {
        1 => Ok(split.memories.remove(0)),
        count => Err(refused(format!("the body holds {count} memories, not one"))),
    }
}

const CHECKED: &str = "checked";
const UNTIL: &str = "until";
const WORD: &str = "word";
const ASKED: &str = "asked";
const APPROVE: &str = "approve";
const METADATA: &str = "metadata";
const MARK_DIGITS: usize = 12;
const UNREADABLE_MARK: &str = "-";

struct Front<'a> {
    opening: &'a str,
    lines: Vec<&'a str>,
    rest: &'a str,
}

fn bare(line: &str) -> &str {
    line.strip_suffix('\n')
        .map_or(line, |line| line.strip_suffix('\r').unwrap_or(line))
}

impl<'a> Front<'a> {
    fn of(text: &'a str) -> Option<Self> {
        let mut opened = 0;
        let mut at = 0;
        let mut lines = Vec::new();
        for line in text.split_inclusive('\n') {
            let end = at + line.len();
            let fence = bare(line) == FENCE;
            if opened > 0 && fence {
                return Some(Self {
                    opening: text.get(..opened)?,
                    lines,
                    rest: text.get(at..)?,
                });
            } else if opened > 0 {
                lines.push(line);
            } else if fence {
                opened = end;
            } else if !line.trim().is_empty() {
                return None;
            }
            at = end;
        }
        None
    }

    fn block_at(&self) -> Option<usize> {
        self.lines
            .iter()
            .position(|line| !line.starts_with([' ', '\t']) && value(line, METADATA).is_some())
    }

    fn value(&self, key: &str) -> Option<String> {
        self.lines
            .iter()
            .find_map(|line| value(line, key))
            .map(|text| text.trim().to_owned())
            .filter(|text| !text.is_empty())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Checker {
    Approve,
    Task(TaskId),
}

impl std::fmt::Display for Checker {
    fn fmt(&self, out: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Checker::Approve => out.write_str(APPROVE),
            Checker::Task(task) => write!(out, "{task}"),
        }
    }
}

fn numbered(text: &str) -> Option<TaskId> {
    TaskId::new(text).ok().filter(|task| !task.is_team())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Checked {
    pub day: Date,
    pub mark: String,
    pub by: Checker,
}

impl Checked {
    fn of(text: &str) -> Option<Self> {
        let mut words = text.split_whitespace();
        let (day, mark, by) = (words.next()?, words.next()?, words.next()?);
        if words.next().is_some() {
            return None;
        }
        let digit = |byte: u8| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte);
        if mark.len() != MARK_DIGITS || !mark.bytes().all(digit) {
            return None;
        }
        Some(Self {
            day: day
                .parse::<Date>()
                .ok()
                .filter(|date| date.to_string() == day)?,
            mark: mark.to_owned(),
            by: if by == APPROVE {
                Checker::Approve
            } else {
                Checker::Task(numbered(by)?)
            },
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Keys {
    pub checked: Option<Checked>,
    pub until: Option<String>,
    pub word: Option<String>,
    pub asked: Option<TaskId>,
}

impl Keys {
    #[must_use]
    pub fn of(text: &str) -> Self {
        let Some(front) = Front::of(text) else {
            return Self::default();
        };
        Self {
            checked: front.value(CHECKED).and_then(|text| Checked::of(&text)),
            until: front.value(UNTIL),
            word: front.value(WORD),
            asked: front.value(ASKED).and_then(|text| numbered(&text)),
        }
    }
}

fn own_line(line: &str) -> bool {
    [CHECKED, ASKED]
        .iter()
        .any(|key| value(line, key).is_some())
}

#[must_use]
pub fn mark(text: Option<&str>) -> String {
    let Some(text) = text else {
        return UNREADABLE_MARK.to_owned();
    };
    let hash = Front::of(text).map_or_else(
        || sha256_hex(text.as_bytes()),
        |front| {
            let block = front.block_at();
            let kept: String = front
                .lines
                .iter()
                .enumerate()
                .filter(|(at, line)| Some(*at) != block && !own_line(line))
                .map(|(_, line)| *line)
                .collect();
            sha256_hex(format!("{}{kept}{}", front.opening, front.rest).as_bytes())
        },
    );
    hash.chars().take(MARK_DIGITS).collect()
}

fn with_line(text: &str, key: &str, held: &str) -> Result<String, Error> {
    let front = Front::of(text).ok_or_else(|| {
        refused(format!(
            "the text has no front matter, so no {key} line can be written in it"
        ))
    })?;
    let block = front.block_at();
    let end = if front.opening.ends_with("\r\n") {
        "\r\n"
    } else {
        "\n"
    };
    let line = format!("  {key}: {held}{end}");
    let mut whole = front.opening.to_owned();
    for (at, old) in front.lines.iter().enumerate() {
        if Some(at) == block {
            whole.push_str(old);
            whole.push_str(&line);
        } else if value(old, key).is_none() {
            whole.push_str(old);
        }
    }
    if block.is_none() {
        whole.push_str(&format!("{METADATA}:{end}{line}"));
    }
    whole.push_str(front.rest);
    Ok(whole)
}

pub fn stamp(text: &str, day: Date, by: &Checker) -> Result<String, Error> {
    with_line(text, CHECKED, &format!("{day} {} {by}", mark(Some(text))))
}

pub fn ask(text: &str, task: &TaskId) -> Result<String, Error> {
    with_line(text, ASKED, task.as_str())
}

#[must_use]
pub fn without_own_lines(text: &str) -> String {
    let Some(front) = Front::of(text) else {
        return text.to_owned();
    };
    let kept: String = front
        .lines
        .iter()
        .filter(|line| !own_line(line))
        .copied()
        .collect();
    format!("{}{kept}{}", front.opening, front.rest)
}

pub fn keep_asked(old: &str, replacement: &str) -> Result<String, Error> {
    match Keys::of(old).asked {
        Some(task) => ask(replacement, &task),
        None => Ok(replacement.to_owned()),
    }
}

pub fn proposal(project: &str, task: &TaskId, name: &str) -> Result<ProposalId, Error> {
    ProposalId::new(format!(
        "{project}-{}-memory-{name}",
        task.as_str().to_ascii_lowercase()
    ))
}

pub fn directory(project: &str) -> Result<PathBuf, Error> {
    if !valid_name(project) {
        return Err(refused(format!(
            "the project {project:?} is no directory name: letters, digits, dots, dashes and underscores"
        )));
    }
    Ok(Path::new(DIRECTORY).join(project))
}

pub fn file(project: &str, name: &str) -> Result<PathBuf, Error> {
    Ok(directory(project)?.join(format!("{name}.md")))
}

pub fn index(project: &str) -> Result<PathBuf, Error> {
    Ok(directory(project)?.join(INDEX))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Load {
    pub lines: usize,
    pub characters: usize,
    pub kept: usize,
}

impl Load {
    #[must_use]
    pub fn past_cap(&self) -> bool {
        self.lines > INDEX_LINES || self.characters > INDEX_CHARACTERS
    }

    #[must_use]
    pub fn past_headroom(&self) -> bool {
        self.lines > HEADROOM_LINES || self.characters > HEADROOM_CHARACTERS
    }
}

fn units(text: &str) -> usize {
    text.encode_utf16().count()
}

#[must_use]
pub fn load(text: &str) -> Load {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Load {
            lines: 0,
            characters: 0,
            kept: 0,
        };
    }
    let sizes: Vec<usize> = trimmed.split('\n').map(units).collect();
    let mut kept = 0;
    let mut start = 0;
    for size in sizes.iter().take(INDEX_LINES) {
        let newline = start + size;
        if newline > INDEX_CHARACTERS {
            break;
        }
        kept += 1;
        start = newline + 1;
    }
    Load {
        lines: sizes.len(),
        characters: sizes.iter().sum::<usize>() + sizes.len() - 1,
        kept,
    }
}

#[must_use]
pub fn past_headroom(index: &str) -> bool {
    load(index).past_headroom()
}

#[must_use]
pub fn past_cap(path: &Path, index: &str) -> Option<String> {
    let load = load(index);
    load.past_cap().then(|| {
        format!(
            "{} holds {} lines and {} characters, past the {INDEX_LINES} lines or {INDEX_CHARACTERS} characters a session loads: merge or move lines out of it",
            path.display(),
            load.lines,
            load.characters
        )
    })
}

fn short_line(description: &str, stem: &str, cap: usize) -> String {
    let link = format!("]({stem}.md)");
    let room = cap.saturating_sub(LINE_START.chars().count() + link.chars().count());
    if description.chars().count() <= room {
        return format!("{LINE_START}{description}{link}");
    }
    let mut line = String::from(LINE_START);
    line.extend(description.chars().take(room.saturating_sub(CUT.len())));
    line.push_str(CUT);
    line.push_str(&link);
    line
}

#[must_use]
pub fn index_line(memory: &Memory) -> String {
    let link = format!("]({}.md)", memory.name);
    let fixed = LINE_START.chars().count() + link.chars().count();
    let text_room = LINE_CAP.saturating_sub(fixed);
    let description = memory.description.chars().count();
    if description > text_room {
        return short_line(&memory.description, &memory.name, LINE_CAP);
    }
    let mut line = format!("{LINE_START}{}{link}", memory.description);
    if let Some(first) = &memory.first {
        let room = text_room - description;
        let separator = " - ";
        if first.chars().count() + separator.len() <= room {
            line.push_str(separator);
            line.push_str(first);
        } else if room > separator.len() + CUT.len() {
            line.push_str(separator);
            line.extend(first.chars().take(room - separator.len() - CUT.len()));
            line.push_str(CUT);
        }
    }
    line
}

pub fn links(line: &str, name: &str) -> bool {
    target(line) == Some(name)
}

#[must_use]
pub fn indexed(index: Option<&str>, memory: &Memory) -> String {
    let mut text = index.unwrap_or_default().to_owned();
    if text.lines().any(|line| links(line, &memory.name)) {
        return text;
    }
    if !text.is_empty() && !text.ends_with('\n') {
        text.push('\n');
    }
    text.push_str(&index_line(memory));
    text.push('\n');
    text
}

#[must_use]
pub fn unindexed(index: &str, name: &str) -> String {
    index
        .lines()
        .filter(|line| !links(line, name))
        .map(|line| format!("{line}\n"))
        .collect()
}

#[must_use]
pub fn note_warning(project: &str, file: &str, bytes: usize) -> Option<String> {
    (bytes > NOTE_BYTES).then(|| {
        format!(
            "{} is {bytes} bytes, past the {NOTE_BYTES} bytes recall shows: split it with team memory regroup {project}",
            Path::new(DIRECTORY).join(project).join(file).display()
        )
    })
}

#[must_use]
pub fn headroom_warning(project: &str, index: &str) -> Option<String> {
    let load = load(index);
    load.past_headroom().then(|| {
        format!(
            "{} holds {} lines and {} characters, past the headroom of {HEADROOM_LINES} lines or {HEADROOM_CHARACTERS} characters: move lines into topic notes with team memory regroup {project}",
            Path::new(DIRECTORY).join(project).join(INDEX).display(),
            load.lines,
            load.characters
        )
    })
}

#[must_use]
pub fn topic_line(memory: &Memory) -> String {
    short_line(&memory.description, &memory.name, TOPIC_LINE_CAP)
}

#[must_use]
pub fn topic_index_line(name: &str, description: &str) -> String {
    short_line(description, &format!("{TOPIC}{name}"), LINE_CAP)
}

#[must_use]
pub fn topic_file(name: &str) -> String {
    format!("{TOPIC}{name}.md")
}

pub fn is_topic_file(file: &str) -> bool {
    file.to_ascii_lowercase().starts_with(TOPIC)
}

#[must_use]
pub fn topic_of(file: &str) -> Option<&str> {
    let name = file.strip_suffix(".md")?.get(TOPIC.len()..)?;
    (is_topic_file(file) && valid_name(name)).then_some(name)
}

pub fn topic_note(name: &str, description: &str, lines: &[String]) -> Result<String, String> {
    if !valid_name(name) {
        return Err(format!(
            "a topic's name is letters, digits, dots, dashes and underscores, not {name:?}"
        ));
    }
    if description.is_empty() || description.contains(['"', '\\', '\t', '\n', '\r']) {
        return Err(format!(
            "the topic {name}'s description is empty or holds a double quote, a backslash, a tab or a newline"
        ));
    }
    let mut text = format!(
        "{FENCE}\nname: {TOPIC}{name}\ndescription: \"{description}\"\nmetadata:\n  type: reference\n{FENCE}\n"
    );
    if !lines.is_empty() {
        text.push('\n');
        for line in lines {
            text.push_str(line);
            text.push('\n');
        }
    }
    Ok(text)
}

fn target(line: &str) -> Option<&str> {
    line.strip_prefix(LINE_START)?
        .split("](")
        .skip(1)
        .filter_map(|after| after.split_once(')').map(|(link, _)| link))
        .find_map(|link| {
            link.strip_suffix(".md")
                .filter(|stem| !stem.is_empty() && !link.contains(char::is_whitespace))
        })
}

enum Item<'a> {
    Link(&'a str),
    Broken,
    Prose,
}

fn classify(line: &str) -> Item<'_> {
    match target(line) {
        Some(stem) => Item::Link(stem),
        None if line.starts_with(LINE_START) => Item::Broken,
        None => Item::Prose,
    }
}

fn items(text: &str) -> Vec<(usize, Item<'_>)> {
    text.lines()
        .enumerate()
        .filter(|(_, line)| !line.trim().is_empty())
        .map(|(at, line)| (at + 1, classify(line)))
        .collect()
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub line: String,
    pub memory: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Topic {
    pub name: String,
    pub description: String,
    pub entries: Vec<Entry>,
    pub broken: Vec<usize>,
}

pub fn read_topic(file: &str, text: &str) -> Result<Topic, String> {
    let mut lines = text.lines();
    let mut front: Vec<&str> = Vec::new();
    let mut closed = false;
    if lines.next() == Some(FENCE) {
        for line in lines.by_ref() {
            if line == FENCE {
                closed = true;
                break;
            }
            front.push(line);
        }
    }
    if !closed {
        return Err(format!(
            "{file} has no front matter: a topic note starts with {FENCE}"
        ));
    }
    let key = |key: &str| {
        front
            .iter()
            .filter(|line| !line.starts_with([' ', '\t']))
            .find_map(|line| value(line, key))
    };
    let name = key("name")
        .as_deref()
        .and_then(|name| name.strip_prefix(TOPIC))
        .filter(|name| valid_name(name))
        .map(str::to_owned)
        .ok_or_else(|| format!("{file}'s name is not {TOPIC}<name>"))?;
    let description = key("description")
        .filter(|text| !text.is_empty())
        .ok_or_else(|| format!("{file} has no description"))?;
    let mut topic = Topic {
        name,
        description,
        entries: Vec::new(),
        broken: Vec::new(),
    };
    for (at, line) in lines.enumerate() {
        let number = front.len() + 3 + at;
        if line.trim().is_empty() {
            continue;
        }
        match classify(line) {
            Item::Link(memory) => topic.entries.push(Entry {
                line: line.to_owned(),
                memory: memory.to_owned(),
            }),
            Item::Broken => topic.broken.push(number),
            Item::Prose => {
                return Err(format!(
                    "{file} line {number} is prose, not a line starting {LINE_START:?}"
                ));
            }
        }
    }
    Ok(topic)
}

fn misnamed(file: &str, name: &str) -> String {
    format!("{file}'s front matter names it {name}, whose file is {name}.md")
}

fn read_note(file: &str, text: &str) -> Result<Topic, String> {
    let topic = read_topic(file, text)?;
    if file == topic_file(&topic.name) {
        Ok(topic)
    } else {
        Err(misnamed(file, &format!("{TOPIC}{}", topic.name)))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MapTopic {
    pub name: String,
    pub description: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Place {
    Topic(String),
    Index,
    Retire(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    pub memory: String,
    pub place: Place,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Map {
    pub topics: Vec<MapTopic>,
    pub rows: Vec<Row>,
}

const TOPIC_ROW: &str = "topic";
const INDEX_ROW: &str = "index";
const RETIRE_ROW: &str = "retire";

enum Parsed<'a> {
    Topic(&'a str, &'a str),
    Row(&'a str, &'a str),
    Retire(&'a str, &'a str),
}

fn parsed<'a>(fields: &[&'a str]) -> Result<Parsed<'a>, String> {
    match fields {
        [TOPIC_ROW, name, description] => Ok(Parsed::Topic(name, description)),
        [TOPIC_ROW, rest @ ..] => Err(format!(
            "a topic row has 3 fields (topic, name, description), not {}",
            rest.len() + 1
        )),
        [memory, RETIRE_ROW, reason] => Ok(Parsed::Retire(memory, reason)),
        [memory, place] => Ok(Parsed::Row(memory, place)),
        [_, second, _] => Err(format!(
            "the second field of a 3-field memory row must be {RETIRE_ROW}, not {second}"
        )),
        other => Err(format!(
            "a memory row has 2 fields (memory, topic or index) or 3 (memory, retire, reason), not {}",
            other.len()
        )),
    }
}

impl Map {
    pub fn parse(text: &str) -> Result<Map, Vec<String>> {
        let mut map = Map::default();
        let mut problems: Vec<(usize, String)> = Vec::new();
        let mut topic_at: BTreeMap<String, usize> = BTreeMap::new();
        let mut row_at: BTreeMap<String, usize> = BTreeMap::new();
        let mut named: Vec<(usize, String, String)> = Vec::new();
        for (at, raw) in text.lines().enumerate() {
            let number = at + 1;
            let line = raw.strip_suffix('\r').unwrap_or(raw);
            if line.trim().is_empty() || line.starts_with('#') {
                continue;
            }
            let fields: Vec<&str> = line.split('\t').collect();
            let mut refuse = |why: String| problems.push((number, format!("line {number}: {why}")));
            let row = match parsed(&fields) {
                Ok(row) => row,
                Err(why) => {
                    refuse(why);
                    continue;
                }
            };
            if let Some(empty) = fields.iter().position(|field| field.trim().is_empty()) {
                refuse(format!("field {} is empty", empty + 1));
                continue;
            }
            match row {
                Parsed::Topic(name, description) => {
                    if !valid_name(name) || name == INDEX_ROW || name == RETIRE_ROW {
                        refuse(format!(
                            "{name:?} is no topic name: letters, digits, dots, dashes and underscores, and not {INDEX_ROW} or {RETIRE_ROW}"
                        ));
                    } else if let Some(first) = topic_at.get(name) {
                        refuse(format!(
                            "the topic {name} is defined twice, first at line {first}"
                        ));
                    } else {
                        topic_at.insert(name.to_owned(), number);
                        map.topics.push(MapTopic {
                            name: name.to_owned(),
                            description: description.trim().to_owned(),
                        });
                    }
                }
                Parsed::Row(memory, place) | Parsed::Retire(memory, place) => {
                    if !valid_name(memory) {
                        refuse(format!(
                            "{memory:?} is no memory name: letters, digits, dots, dashes and underscores"
                        ));
                        continue;
                    }
                    if memory.to_ascii_lowercase().starts_with(TOPIC) {
                        refuse(format!(
                            "{memory} starts with {TOPIC}, which names a topic note, not a memory"
                        ));
                        continue;
                    }
                    if let Some(first) = row_at.get(memory) {
                        refuse(format!("{memory} has two rows, the first at line {first}"));
                        continue;
                    }
                    row_at.insert(memory.to_owned(), number);
                    let place = if matches!(row, Parsed::Retire(..)) {
                        Place::Retire(place.trim().to_owned())
                    } else if place == INDEX_ROW {
                        Place::Index
                    } else {
                        named.push((number, memory.to_owned(), place.to_owned()));
                        Place::Topic(place.to_owned())
                    };
                    map.rows.push(Row {
                        memory: memory.to_owned(),
                        place,
                    });
                }
            }
        }
        for (number, memory, topic) in named {
            if !topic_at.contains_key(&topic) {
                problems.push((
                    number,
                    format!(
                        "line {number}: {memory} is listed in the topic {topic}, which no row defines"
                    ),
                ));
            }
        }
        problems.sort_by_key(|(number, _)| *number);
        if problems.is_empty() {
            Ok(map)
        } else {
            Err(problems.into_iter().map(|(_, why)| why).collect())
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Directory {
    pub project: String,
    pub files: BTreeMap<String, String>,
    pub unread: Vec<String>,
}

impl Directory {
    #[must_use]
    pub fn wanted(name: &str) -> bool {
        !name.starts_with('.') && name.ends_with(".md")
    }

    pub fn new<I>(project: &str, files: I) -> Directory
    where
        I: IntoIterator<Item = (String, Option<String>)>,
    {
        let mut directory = Directory {
            project: project.to_owned(),
            ..Directory::default()
        };
        for (name, text) in files {
            if !Directory::wanted(&name) {
                continue;
            }
            match text {
                Some(text) => {
                    directory.files.insert(name, text);
                }
                None => directory.unread.push(name),
            }
        }
        directory
    }

    fn memory_files(&self) -> impl Iterator<Item = &str> {
        self.files
            .keys()
            .map(String::as_str)
            .filter(|file| *file != INDEX && !is_topic_file(file))
    }

    fn notes(&self) -> impl Iterator<Item = (&str, &String)> {
        self.files
            .iter()
            .map(|(file, text)| (file.as_str(), text))
            .filter(|(file, _)| is_topic_file(file))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Retired {
    pub name: String,
    pub reason: String,
    pub present: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    pub notes: Vec<(String, String)>,
    pub index: String,
    pub remove: Vec<String>,
    pub retire: Vec<Retired>,
    pub lines: Vec<String>,
    pub warnings: Vec<String>,
}

fn stem(file: &str) -> &str {
    file.strip_suffix(".md").unwrap_or(file)
}

fn says(file: &str, text: &str, description: &str, memories: &[&str]) -> bool {
    read_note(file, text).is_ok_and(|note| {
        let mut seen = BTreeSet::new();
        note.description.trim() == description
            && note.broken.is_empty()
            && note
                .entries
                .iter()
                .map(|entry| entry.memory.as_str())
                .filter(|memory| seen.insert(*memory))
                .eq(memories.iter().copied())
    })
}

fn outdated(file: &str, text: &str, memories: &[&Memory]) -> Vec<String> {
    let entries = read_note(file, text).map(|note| note.entries);
    entries
        .unwrap_or_default()
        .iter()
        .filter_map(|entry| {
            let memory = memories.iter().find(|memory| memory.name == entry.memory)?;
            let line = topic_line(memory);
            (entry.line.trim_end() != line).then(|| {
                format!(
                    "{file} keeps \"{}\", but the description of {} gives \"{line}\"",
                    entry.line.trim_end(),
                    memory.name
                )
            })
        })
        .collect()
}

fn unread(directory: &Directory) -> Vec<String> {
    directory
        .unread
        .iter()
        .map(|file| format!("{file} cannot be read"))
        .collect()
}

pub fn regroup(directory: &Directory, map: &Map) -> Result<Plan, Vec<String>> {
    let project = &directory.project;
    let mut problems = unread(directory);
    let mut replaced: Vec<String> = Vec::new();
    let kept: BTreeSet<String> = map
        .topics
        .iter()
        .map(|topic| topic_file(&topic.name))
        .collect();
    let existing = directory.files.get(INDEX);
    if let Some(text) = existing {
        for (number, item) in items(text) {
            match item {
                Item::Prose => problems.push(format!(
                    "{INDEX} line {number} is prose, not a line starting {LINE_START:?}: regroup rewrites this file, so move the text elsewhere first"
                )),
                Item::Broken => replaced.push(format!("replaced a broken line of {INDEX}: line {number}")),
                Item::Link(_) => {}
            }
        }
    }
    for (file, text) in directory.notes() {
        match read_note(file, text) {
            Ok(topic) if kept.contains(file) => replaced.extend(
                topic
                    .broken
                    .iter()
                    .map(|number| format!("replaced a broken line of {file}: line {number}")),
            ),
            Ok(_) => {}
            Err(why) => problems.push(why),
        }
    }
    let memories: BTreeSet<&str> = directory.memory_files().map(stem).collect();
    let row_of: BTreeMap<&str, &Row> = map
        .rows
        .iter()
        .map(|row| (row.memory.as_str(), row))
        .collect();
    for name in &memories {
        if !row_of.contains_key(name) {
            problems.push(format!("memory/{project}/{name}.md has no row in the map"));
        }
    }
    let mut described: BTreeMap<&str, Memory> = BTreeMap::new();
    for row in &map.rows {
        let file = format!("{}.md", row.memory);
        if matches!(row.place, Place::Retire(_)) {
            if directory
                .files
                .get(&file)
                .is_some_and(|text| revise::is_daniels(text))
            {
                problems.push(format!(
                    "memory/{project}/{file} is a memory of Daniel's word, which is retired only through a memory review's ask: give its row a topic or index"
                ));
            }
            continue;
        }
        match directory.files.get(&file) {
            None => problems.push(format!(
                "the map files {} but memory/{project}/{file} is not there",
                row.memory
            )),
            Some(text) => match read(text) {
                Ok(memory) if memory.name == row.memory => {
                    described.insert(&row.memory, memory);
                }
                Ok(memory) => {
                    problems.push(misnamed(&format!("memory/{project}/{file}"), &memory.name))
                }
                Err(why) => problems.push(format!("memory/{project}/{file} is no memory: {why}")),
            },
        }
    }
    let mut notes: Vec<(String, String)> = Vec::new();
    let mut lines: Vec<String> = Vec::new();
    let mut warnings: Vec<String> = Vec::new();
    let mut index_lines: Vec<String> = Vec::new();
    for topic in &map.topics {
        let filed: Vec<&Memory> = map
            .rows
            .iter()
            .filter(|row| row.place == Place::Topic(topic.name.clone()))
            .filter_map(|row| described.get(row.memory.as_str()))
            .collect();
        let entries: Vec<String> = filed.iter().copied().map(topic_line).collect();
        match topic_note(&topic.name, &topic.description, &entries) {
            Ok(built) => {
                let file = topic_file(&topic.name);
                let names: Vec<&str> = filed.iter().map(|memory| memory.name.as_str()).collect();
                let text = directory
                    .files
                    .get(&file)
                    .filter(|text| says(&file, text, &topic.description, &names))
                    .cloned()
                    .unwrap_or(built);
                warnings.extend(outdated(&file, &text, &filed));
                lines.push(format!(
                    "{file}: {} memories, {} bytes",
                    entries.len(),
                    text.len()
                ));
                if text.len() > NOTE_BYTES {
                    warnings.push(format!(
                        "{file} is {} bytes, past the {NOTE_BYTES} bytes recall shows: split it with team memory regroup {project}",
                        text.len()
                    ));
                }
                notes.push((file, text));
                index_lines.push(topic_index_line(&topic.name, &topic.description));
            }
            Err(why) => problems.push(why),
        }
    }
    for row in &map.rows {
        if row.place != Place::Index {
            continue;
        }
        let Some(memory) = described.get(row.memory.as_str()) else {
            continue;
        };
        let kept_line = existing
            .and_then(|text| text.lines().find(|line| links(line, &memory.name)))
            .map(str::to_owned);
        index_lines.push(kept_line.unwrap_or_else(|| index_line(memory)));
    }
    let mut index = index_lines.join("\n");
    if !index.is_empty() {
        index.push('\n');
    }
    let counted = load(&index);
    if counted.past_headroom() {
        problems.push(format!(
            "{INDEX} would hold {} lines and {} characters, past the headroom of {HEADROOM_LINES} lines or {HEADROOM_CHARACTERS} characters: file fewer memories in it, or put them in topics",
            counted.lines, counted.characters
        ));
    }
    if !problems.is_empty() {
        return Err(problems);
    }
    lines.splice(0..0, replaced);
    lines.push(format!(
        "{INDEX}: {} lines, {} characters",
        counted.lines, counted.characters
    ));
    let mut retire = Vec::new();
    for row in &map.rows {
        if let Place::Retire(reason) = &row.place {
            let present = directory.files.contains_key(&format!("{}.md", row.memory));
            lines.push(format!(
                "retired {}: {}",
                row.memory,
                if present {
                    reason.as_str()
                } else {
                    "already gone"
                }
            ));
            retire.push(Retired {
                name: row.memory.clone(),
                reason: reason.clone(),
                present,
            });
        }
    }
    let remove: Vec<String> = directory
        .notes()
        .map(|(file, _)| file)
        .filter(|file| !kept.contains(*file))
        .map(str::to_owned)
        .collect();
    lines.extend(remove.iter().map(|file| format!("removed {file}")));
    Ok(Plan {
        notes,
        index,
        remove,
        retire,
        lines,
        warnings,
    })
}

#[derive(Default)]
struct Walk {
    reached: BTreeSet<String>,
    missing: Vec<Missing>,
    broken: Vec<Broken>,
}

fn walk(directory: &Directory) -> Walk {
    let mut walk = Walk::default();
    let Some(index) = directory.files.get(INDEX) else {
        return walk;
    };
    let visit = |file: &str, text: &str, notes: bool, walk: &mut Walk| {
        let mut linked = Vec::new();
        for (number, item) in items(text) {
            match item {
                Item::Link(name) => {
                    let target = format!("{name}.md");
                    walk.reached.insert(target.clone());
                    if directory.files.contains_key(&target) || directory.unread.contains(&target) {
                        if notes && is_topic_file(&target) {
                            linked.push(target);
                        }
                    } else {
                        walk.missing.push(Missing {
                            file: file.to_owned(),
                            link: target,
                        });
                    }
                }
                Item::Broken => walk.broken.push(Broken {
                    file: file.to_owned(),
                    line: number,
                }),
                Item::Prose => {}
            }
        }
        linked
    };
    for note in visit(INDEX, index, true, &mut walk) {
        if let Some(text) = directory.files.get(&note) {
            visit(&note, text, false, &mut walk);
        }
    }
    walk
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Missing {
    pub file: String,
    pub link: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Broken {
    pub file: String,
    pub line: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Large {
    pub file: String,
    pub bytes: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Report {
    pub load: Option<Load>,
    pub unreachable: Vec<String>,
    pub missing: Vec<Missing>,
    pub broken: Vec<Broken>,
    pub large: Vec<Large>,
    pub unread: Vec<String>,
}

impl Report {
    #[must_use]
    pub fn clean(&self) -> bool {
        self.unreachable.is_empty()
            && self.missing.is_empty()
            && self.broken.is_empty()
            && self.large.is_empty()
            && self.unread.is_empty()
            && !self
                .load
                .is_some_and(|load| load.past_cap() || load.past_headroom())
    }
}

fn commas(number: usize) -> String {
    let digits = number.to_string();
    let mut text = String::new();
    for (place, digit) in digits.chars().enumerate() {
        if place > 0 && (digits.len() - place).is_multiple_of(3) {
            text.push(',');
        }
        text.push(digit);
    }
    text
}

impl Report {
    #[must_use]
    pub fn lines(&self, project: &str) -> Vec<String> {
        let mut lines = Vec::new();
        match self.load {
            Some(load) => {
                lines.push(format!(
                    "{project}: {INDEX} {} {}, {} characters",
                    commas(load.lines),
                    if load.lines == 1 { "line" } else { "lines" },
                    commas(load.characters)
                ));
                if load.past_cap() {
                    lines.push(format!(
                        "{project}: {INDEX} is past the load cap of {} lines or {} characters, so a session loads its first {} lines",
                        commas(INDEX_LINES),
                        commas(INDEX_CHARACTERS),
                        commas(load.kept)
                    ));
                } else if load.past_headroom() {
                    lines.push(format!(
                        "{project}: {INDEX} is past the headroom of {} lines or {} characters",
                        commas(HEADROOM_LINES),
                        commas(HEADROOM_CHARACTERS)
                    ));
                }
            }
            None => lines.push(format!("{project}: {INDEX} not read")),
        }
        for file in &self.unreachable {
            lines.push(format!("{project}: unreachable {file}"));
        }
        for missing in &self.missing {
            lines.push(format!(
                "{project}: {} links {}, which is missing",
                missing.file, missing.link
            ));
        }
        for broken in &self.broken {
            lines.push(format!(
                "{project}: {} line {} is an index line with no whole link",
                broken.file, broken.line
            ));
        }
        for large in &self.large {
            lines.push(format!(
                "{project}: {} is {} bytes, past the {} bytes recall shows",
                large.file,
                commas(large.bytes),
                commas(NOTE_BYTES)
            ));
        }
        for file in &self.unread {
            lines.push(format!("{project}: {file} cannot be read"));
        }
        lines
    }

    #[must_use]
    pub fn json(&self, project: &str) -> serde_json::Value {
        serde_json::json!({
            "project": project,
            "index": self.load.map(|load| serde_json::json!({
                "lines": load.lines,
                "characters": load.characters,
                "kept": load.kept,
                "past_cap": load.past_cap(),
                "past_headroom": load.past_headroom(),
            })),
            "unreachable": self.unreachable,
            "missing": self.missing.iter()
                .map(|missing| serde_json::json!({"file": missing.file, "link": missing.link}))
                .collect::<Vec<_>>(),
            "broken": self.broken.iter()
                .map(|broken| serde_json::json!({"file": broken.file, "line": broken.line}))
                .collect::<Vec<_>>(),
            "large": self.large.iter()
                .map(|large| serde_json::json!({"file": large.file, "bytes": large.bytes}))
                .collect::<Vec<_>>(),
            "unread": self.unread,
        })
    }
}

#[must_use]
pub fn limits() -> serde_json::Value {
    serde_json::json!({
        "lines": INDEX_LINES,
        "characters": INDEX_CHARACTERS,
        "headroom_lines": HEADROOM_LINES,
        "headroom_characters": HEADROOM_CHARACTERS,
        "note_bytes": NOTE_BYTES,
    })
}

#[must_use]
pub fn check(directory: &Directory) -> Report {
    let walk = walk(directory);
    let mut unreachable: Vec<String> = directory
        .memory_files()
        .chain(directory.notes().map(|(file, _)| file))
        .map(str::to_owned)
        .collect();
    unreachable.extend(
        directory
            .unread
            .iter()
            .filter(|file| !is_topic_file(file) && **file != INDEX)
            .cloned(),
    );
    unreachable.retain(|file| !walk.reached.contains(file));
    unreachable.sort();
    unreachable.dedup();
    Report {
        load: directory.files.get(INDEX).map(|text| load(text)),
        unreachable,
        missing: walk.missing,
        broken: walk.broken,
        large: directory
            .notes()
            .filter(|(_, text)| text.len() > NOTE_BYTES)
            .map(|(file, text)| Large {
                file: file.to_owned(),
                bytes: text.len(),
            })
            .collect(),
        unread: directory.unread.clone(),
    }
}

pub fn printed_map(directory: &Directory) -> Result<String, Vec<String>> {
    let mut linked_notes: Vec<(&str, &String)> = Vec::new();
    let mut topics: Vec<String> = Vec::new();
    let mut memories: Vec<String> = Vec::new();
    let mut standalone: Vec<&str> = Vec::new();
    let mut notes: Vec<String> = Vec::new();
    let mut listed: BTreeMap<String, String> = BTreeMap::new();
    let mut problems = unread(directory);
    let present = |name: &str| directory.files.contains_key(&format!("{name}.md"));
    if let Some(index) = directory.files.get(INDEX) {
        for (_, item) in items(index) {
            let Item::Link(name) = item else { continue };
            let file = format!("{name}.md");
            match directory.files.get_key_value(&file) {
                None => notes.push(format!("# {INDEX} links {file}, which is missing")),
                Some((file, text)) if is_topic_file(file) => {
                    linked_notes.push((file, text));
                }
                Some(_) => standalone.push(name),
            }
        }
    }
    let mut printed: BTreeSet<&str> = BTreeSet::new();
    for (file, text) in linked_notes.into_iter().chain(directory.notes()) {
        if !printed.insert(file) {
            continue;
        }
        match read_note(file, text) {
            Ok(topic) => {
                topics.push(format!(
                    "{TOPIC_ROW}\t{}\t{}",
                    topic.name, topic.description
                ));
                for entry in topic.entries {
                    let memory = entry.memory;
                    if !present(&memory) {
                        notes.push(format!(
                            "# {file} lists {memory}, which has no file: applying this map drops it from {file}"
                        ));
                        continue;
                    }
                    match listed.get(&memory) {
                        None => {
                            memories.push(format!("{memory}\t{}", topic.name));
                            listed.insert(memory, topic.name.clone());
                        }
                        Some(first) if *first != topic.name => notes.push(format!(
                            "# {file} lists {memory}, which {} lists already: applying this map drops it from {file}",
                            topic_file(first)
                        )),
                        Some(_) => {}
                    }
                }
            }
            Err(why) => problems.push(why),
        }
    }
    if !problems.is_empty() {
        return Err(problems);
    }
    let mut seen: BTreeSet<&str> = listed.keys().map(String::as_str).collect();
    let mut lines = topics;
    lines.extend(memories);
    for name in standalone {
        if seen.insert(name) {
            lines.push(format!("{name}\t{INDEX_ROW}"));
        }
    }
    lines.extend(notes);
    lines.push("# reached by no index line:".to_owned());
    lines.extend(
        directory
            .memory_files()
            .map(stem)
            .filter(|name| !seen.contains(name))
            .map(|name| format!("{name}\t{INDEX_ROW}")),
    );
    let mut text = lines.join("\n");
    text.push('\n');
    Ok(text)
}
