use std::path::{Path, PathBuf};

use team_model::error::{Error, ItemReason};
use team_model::event::ProposalKind;
use team_model::ids::{ProposalId, TaskId};
use team_platform::Platform;

pub const DIRECTORY: &str = "memory";
pub const INDEX: &str = "MEMORY.md";
pub const STAGED: &str = ".scratch/memory-filing";
const FENCE: &str = "---";
const LINE_CAP: usize = 200;
const INDEX_LINES: usize = 200;
const INDEX_CHARACTERS: usize = 25_000;
const CUT: &str = "...";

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

fn starts(lines: &[&str], at: usize) -> bool {
    lines[at] == FENCE
        && lines
            .get(at + 1)
            .is_some_and(|next| next.starts_with("name:"))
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

fn block(lines: &[&str]) -> Result<Memory, String> {
    let close = lines[1..]
        .iter()
        .position(|line| *line == FENCE)
        .map(|index| index + 1);
    let front = &lines[1..close.unwrap_or(lines.len())];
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
    let Some(close) = close else {
        return Err(format!(
            "the memory {name}'s front matter has no closing ---"
        ));
    };
    let description = top("description").filter(|text| !text.is_empty());
    let Some(description) = description else {
        return Err(format!("the memory {name} has no description"));
    };
    let mut kept = lines.len();
    while kept > close + 1 && lines[kept - 1].trim().is_empty() {
        kept -= 1;
    }
    let mut text = lines[..kept].join("\n");
    text.push('\n');
    Ok(Memory {
        name,
        description,
        kind: front.iter().find_map(|line| value(line, "type")),
        text,
        first: lines[close + 1..kept]
            .iter()
            .map(|line| line.trim())
            .find(|line| !line.is_empty())
            .map(str::to_owned),
    })
}

#[must_use]
pub fn split(text: &str) -> Split {
    let lines: Vec<&str> = text.lines().collect();
    let begins: Vec<usize> = (0..lines.len()).filter(|at| starts(&lines, *at)).collect();
    let mut split = Split::default();
    let before = begins.first().copied().unwrap_or(lines.len());
    if let Some(line) = lines[..before].iter().find(|line| !line.trim().is_empty()) {
        split.unread.push(format!(
            "the text before the first memory is no memory: {}",
            line.trim()
        ));
    }
    for (index, begin) in begins.iter().enumerate() {
        let end = begins.get(index + 1).copied().unwrap_or(lines.len());
        match block(&lines[*begin..end]) {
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

#[must_use]
pub fn past_cap(path: &Path, index: &str) -> Option<String> {
    let lines = index.lines().count();
    let characters = index.encode_utf16().count();
    (lines > INDEX_LINES || characters > INDEX_CHARACTERS).then(|| {
        format!(
            "{} holds {lines} lines and {characters} characters, past the {INDEX_LINES} lines or {INDEX_CHARACTERS} characters a session loads: merge or move lines out of it",
            path.display()
        )
    })
}

#[must_use]
pub fn staged(proposal: &ProposalId) -> PathBuf {
    Path::new(STAGED).join(format!("{proposal}.md"))
}

#[must_use]
pub fn index_line(memory: &Memory) -> String {
    let link = format!("]({}.md)", memory.name);
    let fixed = "- [".chars().count() + link.chars().count();
    let text_room = LINE_CAP.saturating_sub(fixed);
    let description = memory.description.chars().count();
    if description > text_room {
        let keep = text_room.saturating_sub(CUT.len());
        let mut line = String::from("- [");
        line.extend(memory.description.chars().take(keep));
        line.push_str(CUT);
        line.push_str(&link);
        return line;
    }
    let mut line = format!("- [{}{link}", memory.description);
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

    pub fn stage(&self, proposal: &ProposalId, memory: &Memory) -> Result<(), Error> {
        self.platform.create_dir_all(&self.home.join(STAGED))?;
        self.platform
            .replace_atomically(&self.home.join(staged(proposal)), memory.text.as_bytes())
    }

    pub fn unstage(&self, proposal: &ProposalId) -> Result<(), Error> {
        let path = self.home.join(staged(proposal));
        if self.platform.file_state(&path)?.is_some() {
            self.platform.remove(&path)?;
        }
        Ok(())
    }

    pub fn finish(&self, proposal: &ProposalId, project: &str) -> Result<Option<PathBuf>, Error> {
        let Some(text) = self.text(&staged(proposal))? else {
            return Ok(None);
        };
        let memory = read(&text)?;
        let filed = file(project, &memory.name)?;
        if self.text(&filed)?.is_some_and(|there| there != memory.text) {
            return Err(taken(proposal, &filed));
        }
        let index_path = index(project)?;
        let index = self.text(&index_path)?;
        let wanted = indexed(index.as_deref(), &memory);
        self.platform
            .create_dir_all(&self.home.join(directory(project)?))?;
        if index.as_deref() != Some(wanted.as_str()) {
            self.platform
                .replace_atomically(&self.home.join(&index_path), wanted.as_bytes())?;
        }
        self.platform
            .replace_atomically(&self.home.join(&filed), memory.text.as_bytes())?;
        self.unstage(proposal)?;
        Ok(Some(filed))
    }

    pub fn left(&self) -> Result<Vec<ProposalId>, Error> {
        Ok(self
            .platform
            .files_in(&self.home.join(STAGED))?
            .iter()
            .filter_map(|path| {
                let name = path.file_name()?.to_str()?.strip_suffix(".md")?;
                ProposalId::new(name).ok()
            })
            .collect())
    }

    pub fn unfile(&self, project: &str, name: &str) -> Result<Option<PathBuf>, Error> {
        let index_path = index(project)?;
        if let Some(index) = self.text(&index_path)? {
            let kept = unindexed(&index, name);
            if kept != index {
                self.platform
                    .replace_atomically(&self.home.join(&index_path), kept.as_bytes())?;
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
