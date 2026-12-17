use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use team_model::error::{Error, ItemReason};
use team_model::event::ProposalKind;
use team_model::ids::{ProposalId, TaskId};
use team_platform::Platform;

pub const DIRECTORY: &str = "memory";
pub const INDEX: &str = "MEMORY.md";
pub const STAGED: &str = ".scratch/memory-filing";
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

fn refused(why: String) -> Error {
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

pub fn proposal(project: &str, task: &TaskId, name: &str) -> Result<ProposalId, Error> {
    ProposalId::new(format!(
        "{project}-{}-memory-{name}",
        task.as_str().to_ascii_lowercase()
    ))
}

fn directory(project: &str) -> Result<PathBuf, Error> {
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

const TOPIC_MARK: char = '@';

#[must_use]
pub fn staged(proposal: &ProposalId, topic: Option<&str>) -> PathBuf {
    let name = match topic {
        Some(topic) => format!("{proposal}{TOPIC_MARK}{topic}.md"),
        None => format!("{proposal}.md"),
    };
    Path::new(STAGED).join(name)
}

fn staged_name(file: &str) -> Option<(ProposalId, Option<String>)> {
    let stem = file.strip_suffix(".md")?;
    match stem.split_once(TOPIC_MARK) {
        Some((proposal, topic)) if valid_name(topic) => {
            Some((ProposalId::new(proposal).ok()?, Some(topic.to_owned())))
        }
        Some(_) => None,
        None => Some((ProposalId::new(stem).ok()?, None)),
    }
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
        let room = LINE_CAP - fixed - description;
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

fn links(line: &str, name: &str) -> bool {
    line.starts_with("- [") && line.contains(&format!("]({name}.md)"))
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

fn taken(proposal: &ProposalId, path: &Path) -> Error {
    let path = path.display();
    refused(format!(
        "{path} is there already: to update it, drop this one with team memory drop {proposal} --reason <text> and edit {path} by hand; to file it as a new memory, give it another name with team queue amend {proposal} --body <file> and approve it again"
    ))
}

pub struct Filing<'a> {
    pub platform: &'a dyn Platform,
    pub home: &'a Path,
}

impl Filing<'_> {
    fn text(&self, path: &Path) -> Result<Option<String>, Error> {
        Ok(self
            .platform
            .read(&self.home.join(path))?
            .map(|bytes| String::from_utf8_lossy(&bytes).into_owned()))
    }

    pub fn taken(&self, proposal: &ProposalId, project: &str, name: &str) -> Result<(), Error> {
        let path = file(project, name)?;
        if self.platform.read(&self.home.join(&path))?.is_some() {
            return Err(taken(proposal, &path));
        }
        Ok(())
    }

    pub fn stage(
        &self,
        proposal: &ProposalId,
        memory: &Memory,
        topic: Option<&str>,
    ) -> Result<(), Error> {
        self.platform.create_dir_all(&self.home.join(STAGED))?;
        self.platform.replace_atomically(
            &self.home.join(staged(proposal, topic)),
            memory.text.as_bytes(),
        )
    }

    pub fn unstage(&self, proposal: &ProposalId) -> Result<(), Error> {
        for staged in self.staged_of(proposal)? {
            let path = self.home.join(staged);
            if self.platform.file_state(&path)?.is_some() {
                self.platform.remove(&path)?;
            }
        }
        Ok(())
    }

    fn staged_of(&self, proposal: &ProposalId) -> Result<Vec<PathBuf>, Error> {
        Ok(self
            .platform
            .files_in(&self.home.join(STAGED))?
            .iter()
            .filter_map(|path| {
                let file = path.file_name()?;
                let (found, _) = staged_name(file.to_str()?)?;
                (found == *proposal).then(|| Path::new(STAGED).join(file))
            })
            .collect())
    }

    pub fn topics(&self, project: &str) -> Result<Vec<String>, Error> {
        let mut topics: Vec<String> = self
            .platform
            .files_in(&self.home.join(directory(project)?))?
            .iter()
            .filter_map(|path| {
                let name = path.file_name()?.to_str()?.strip_suffix(".md")?;
                let topic = name.strip_prefix(TOPIC)?;
                valid_name(topic).then(|| topic.to_owned())
            })
            .collect();
        topics.sort();
        Ok(topics)
    }

    pub fn finish(
        &self,
        proposal: &ProposalId,
        project: &str,
        topic: Option<&str>,
    ) -> Result<Option<PathBuf>, Error> {
        let Some(text) = self.text(&staged(proposal, topic))? else {
            return Ok(None);
        };
        let memory = read(&text)?;
        let filed = file(project, &memory.name)?;
        if self.text(&filed)?.is_some_and(|there| there != memory.text) {
            return Err(taken(proposal, &filed));
        }
        let (listing_path, listing, wanted) = match topic {
            None => {
                let path = index(project)?;
                let there = self.text(&path)?;
                let wanted = indexed(there.as_deref(), &memory);
                (path, there, wanted)
            }
            Some(topic) => {
                let path = directory(project)?.join(topic_file(topic));
                let Some(there) = self.text(&path)? else {
                    return Err(refused(format!(
                        "{} is gone: the topic {topic} was dropped before {proposal} was filed; add it with team memory regroup {project}, or drop the proposal",
                        path.display()
                    )));
                };
                let wanted = noted(&path, &there, &memory)?;
                (path, Some(there), wanted)
            }
        };
        self.platform
            .create_dir_all(&self.home.join(directory(project)?))?;
        if listing.as_deref() != Some(wanted.as_str()) {
            self.platform
                .replace_atomically(&self.home.join(&listing_path), wanted.as_bytes())?;
        }
        self.platform
            .replace_atomically(&self.home.join(&filed), memory.text.as_bytes())?;
        self.unstage(proposal)?;
        Ok(Some(filed))
    }

    pub fn left(&self) -> Result<Vec<(ProposalId, Option<String>)>, Error> {
        Ok(self
            .platform
            .files_in(&self.home.join(STAGED))?
            .iter()
            .filter_map(|path| staged_name(path.file_name()?.to_str()?))
            .collect())
    }

    pub fn unfile(&self, project: &str, name: &str) -> Result<Option<PathBuf>, Error> {
        let directory = directory(project)?;
        let mut listings = vec![directory.join(INDEX)];
        for path in self.platform.files_in(&self.home.join(&directory))? {
            let Some(file) = path.file_name().and_then(|file| file.to_str()) else {
                continue;
            };
            if file.ends_with(".md") && is_topic_file(file) {
                listings.push(directory.join(file));
            }
        }
        for listing in listings {
            if let Some(text) = self.text(&listing)? {
                let kept = unindexed(&text, name);
                if kept != text {
                    self.platform
                        .replace_atomically(&self.home.join(&listing), kept.as_bytes())?;
                }
            }
        }
        let filed = file(project, name)?;
        let path = self.home.join(&filed);
        if self.platform.file_state(&path)?.is_none() {
            return Ok(None);
        }
        self.platform.remove(&path)?;
        Ok(Some(filed))
    }
}

fn noted(path: &Path, text: &str, memory: &Memory) -> Result<String, Error> {
    let name = path.display().to_string();
    let note = read_topic(&name, text).map_err(refused)?;
    if text.lines().any(|line| links(line, &memory.name)) {
        return Ok(text.to_owned());
    }
    let mut wanted = text.to_owned();
    if !wanted.ends_with('\n') {
        wanted.push('\n');
    }
    if note.entries.is_empty() && note.broken.is_empty() && !wanted.ends_with("\n\n") {
        wanted.push('\n');
    }
    wanted.push_str(&topic_line(memory));
    wanted.push('\n');
    Ok(wanted)
}

#[must_use]
pub fn note_warning(project: &str, file: &str, bytes: usize) -> Option<String> {
    (bytes > NOTE_BYTES).then(|| {
        format!(
            "{} is {bytes} bytes, past the {NOTE_BYTES} bytes Claude Code's recall shows: split it with team memory regroup {project}",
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

fn is_topic_file(file: &str) -> bool {
    file.to_ascii_lowercase().starts_with(TOPIC)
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
    pub fn read(platform: &dyn Platform, home: &Path, project: &str) -> Result<Directory, Error> {
        let mut directory = Directory {
            project: project.to_owned(),
            ..Directory::default()
        };
        for path in platform.files_in(&home.join(self::directory(project)?))? {
            let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
                continue;
            };
            if name.starts_with('.') || !name.ends_with(".md") {
                continue;
            }
            match platform.read(&path) {
                Ok(Some(bytes)) => {
                    directory.files.insert(
                        name.to_owned(),
                        String::from_utf8_lossy(&bytes).into_owned(),
                    );
                }
                Ok(None) => {}
                Err(_) => directory.unread.push(name.to_owned()),
            }
        }
        Ok(directory)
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

pub fn regroup(directory: &Directory, map: &Map) -> Result<Plan, Vec<String>> {
    let project = &directory.project;
    let mut problems: Vec<String> = Vec::new();
    let mut replaced: Vec<String> = Vec::new();
    for file in &directory.unread {
        problems.push(format!("{file} cannot be read"));
    }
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
        match read_topic(file, text) {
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
        if matches!(row.place, Place::Retire(_)) {
            continue;
        }
        let file = format!("{}.md", row.memory);
        match directory.files.get(&file) {
            None => problems.push(format!(
                "the map files {} but memory/{project}/{file} is not there",
                row.memory
            )),
            Some(text) => match read(text) {
                Ok(memory) => {
                    described.insert(&row.memory, memory);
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
        let entries: Vec<String> = map
            .rows
            .iter()
            .filter(|row| row.place == Place::Topic(topic.name.clone()))
            .filter_map(|row| described.get(row.memory.as_str()))
            .map(topic_line)
            .collect();
        match topic_note(&topic.name, &topic.description, &entries) {
            Ok(text) => {
                let file = topic_file(&topic.name);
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
    let mut topics: Vec<String> = Vec::new();
    let mut memories: Vec<String> = Vec::new();
    let mut standalone: Vec<String> = Vec::new();
    let mut notes: Vec<String> = Vec::new();
    let mut seen: BTreeSet<String> = BTreeSet::new();
    let mut problems: Vec<String> = Vec::new();
    let present = |name: &str| directory.files.contains_key(&format!("{name}.md"));
    if let Some(index) = directory.files.get(INDEX) {
        for (_, item) in items(index) {
            let Item::Link(name) = item else { continue };
            let file = format!("{name}.md");
            if is_topic_file(&file) {
                let Some(text) = directory.files.get(&file) else {
                    notes.push(format!("# {INDEX} links {file}, which is missing"));
                    continue;
                };
                match read_topic(&file, text) {
                    Ok(topic) => {
                        topics.push(format!(
                            "{TOPIC_ROW}\t{}\t{}",
                            topic.name, topic.description
                        ));
                        for entry in topic.entries {
                            if !present(&entry.memory) {
                                notes.push(format!(
                                    "# {file} lists {}, which has no file",
                                    entry.memory
                                ));
                            } else if seen.insert(entry.memory.clone()) {
                                memories.push(format!("{}\t{}", entry.memory, topic.name));
                            }
                        }
                    }
                    Err(why) => problems.push(why),
                }
            } else if present(name) {
                if seen.insert(name.to_owned()) {
                    standalone.push(format!("{name}\t{INDEX_ROW}"));
                }
            } else {
                notes.push(format!("# {INDEX} links {file}, which is missing"));
            }
        }
    }
    if !problems.is_empty() {
        return Err(problems);
    }
    let mut lines = topics;
    lines.extend(memories);
    lines.extend(standalone);
    lines.extend(notes);
    lines.push("# reached by no index line:".to_owned());
    lines.extend(
        directory
            .memory_files()
            .map(stem)
            .filter(|name| !seen.contains(*name))
            .map(|name| format!("{name}\t{INDEX_ROW}")),
    );
    let mut text = lines.join("\n");
    text.push('\n');
    Ok(text)
}
