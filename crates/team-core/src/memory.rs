use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};

use jiff::civil::Date;
use team_model::error::{Error, FileAction};
use team_model::ids::{ProposalId, TaskId};
use team_model::memory::revise::is_daniels;
use team_platform::Platform;
use team_platform::files::unavailable;

pub use team_model::memory::*;

pub mod gather;

pub const STAGED: &str = ".scratch/memory-filing";

const TOPIC_MARK: char = '@';
const REPLACE_MARK: char = '=';

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Place {
    Index,
    Topic(String),
    Replace,
}

#[must_use]
pub fn staged(proposal: &ProposalId, place: &Place) -> PathBuf {
    let name = match place {
        Place::Index => format!("{proposal}.md"),
        Place::Topic(topic) => format!("{proposal}{TOPIC_MARK}{topic}.md"),
        Place::Replace => format!("{proposal}{REPLACE_MARK}.md"),
    };
    Path::new(STAGED).join(name)
}

fn judged_mark(proposal: &ProposalId) -> PathBuf {
    Path::new(STAGED).join(format!("{proposal}{REPLACE_MARK}.mark"))
}

fn staged_name(file: &str) -> Option<(ProposalId, Place)> {
    let stem = file.strip_suffix(".md")?;
    if let Some(proposal) = stem.strip_suffix(REPLACE_MARK) {
        return Some((ProposalId::new(proposal).ok()?, Place::Replace));
    }
    match stem.split_once(TOPIC_MARK) {
        Some((proposal, topic)) if valid_name(topic) => Some((
            ProposalId::new(proposal).ok()?,
            Place::Topic(topic.to_owned()),
        )),
        Some(_) => None,
        None => Some((ProposalId::new(stem).ok()?, Place::Index)),
    }
}

pub struct Filing<'a> {
    pub platform: &'a dyn Platform,
    pub home: &'a Path,
}

impl Filing<'_> {
    pub fn text(&self, path: &Path) -> Result<Option<String>, Error> {
        Ok(self
            .platform
            .read(&self.home.join(path))?
            .map(|bytes| String::from_utf8_lossy(&bytes).into_owned()))
    }

    pub fn taken(&self, proposal: &ProposalId, project: &str, name: &str) -> Result<(), Error> {
        let path = file(project, name)?;
        if self.platform.read(&self.home.join(&path))?.is_some() {
            return Err(refused(format!(
                "{} is there already: while {proposal} still waits, to put it in that one's place, read both and, unless the old one records a decision of Daniel's, run team memory approve {proposal} --replace, with --rule for a rule; to file it as a new memory, give it another name with team queue amend {proposal} --body <file> and approve it then",
                path.display()
            )));
        }
        Ok(())
    }

    pub fn stage(
        &self,
        proposal: &ProposalId,
        memory: &Memory,
        place: &Place,
        judged: Option<&str>,
    ) -> Result<(), Error> {
        self.platform.create_dir_all(&self.home.join(STAGED))?;
        self.platform.replace_atomically(
            &self.home.join(staged(proposal, place)),
            memory.text.as_bytes(),
        )?;
        match judged {
            Some(judged) => self
                .platform
                .replace_atomically(&self.home.join(judged_mark(proposal)), judged.as_bytes()),
            None => Ok(()),
        }
    }

    pub fn unstage(&self, proposal: &ProposalId) -> Result<(), Error> {
        for staged in [judged_mark(proposal)]
            .into_iter()
            .chain(self.staged_of(proposal)?)
        {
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
        Ok(self.topic_notes(project)?.into_keys().collect())
    }

    pub fn topic_note_file(&self, project: &str, topic: &str) -> Result<String, Error> {
        Ok(self
            .topic_notes(project)?
            .remove(topic)
            .unwrap_or_else(|| topic_file(topic)))
    }

    fn topic_notes(&self, project: &str) -> Result<BTreeMap<String, String>, Error> {
        let mut notes = BTreeMap::new();
        for path in self
            .platform
            .files_in(&self.home.join(directory(project)?))?
        {
            let Some(file) = path.file_name().and_then(|file| file.to_str()) else {
                continue;
            };
            let Some(topic) = topic_of(file) else {
                continue;
            };
            if file == topic_file(topic) {
                notes.insert(topic.to_owned(), file.to_owned());
            } else {
                notes
                    .entry(topic.to_owned())
                    .or_insert_with(|| file.to_owned());
            }
        }
        Ok(notes)
    }

    pub fn ready(
        &self,
        proposal: &ProposalId,
        project: &str,
        place: &Place,
    ) -> Result<Option<(Memory, PathBuf)>, Error> {
        let Some(text) = self.text(&staged(proposal, place))? else {
            return Ok(None);
        };
        let memory = read(&text)?;
        let filed = file(project, &memory.name)?;
        match place {
            Place::Index => self.untaken(proposal, &filed, &memory)?,
            Place::Topic(topic) => {
                self.untaken(proposal, &filed, &memory)?;
                self.note(proposal, project, topic, &memory)?;
            }
            Place::Replace => self.unovertaken(proposal, &filed, &memory)?,
        }
        Ok(Some((memory, filed)))
    }

    pub fn finish(
        &self,
        proposal: &ProposalId,
        project: &str,
        place: &Place,
    ) -> Result<Option<PathBuf>, Error> {
        let Some((memory, filed)) = self.ready(proposal, project, place)? else {
            return Ok(None);
        };
        match place {
            Place::Index => {
                let path = index(project)?;
                let there = self.text(&path)?;
                let wanted = indexed(there.as_deref(), &memory);
                self.platform
                    .create_dir_all(&self.home.join(directory(project)?))?;
                self.listed(&path, there.as_deref(), &wanted)?;
            }
            Place::Topic(topic) => {
                let (path, there, wanted) = self.note(proposal, project, topic, &memory)?;
                self.listed(&path, Some(&there), &wanted)?;
            }
            Place::Replace => self.relist(project, &memory.name, &memory)?,
        }
        self.platform
            .replace_atomically(&self.home.join(&filed), memory.text.as_bytes())?;
        self.unstage(proposal)?;
        Ok(Some(filed))
    }

    fn note(
        &self,
        proposal: &ProposalId,
        project: &str,
        topic: &str,
        memory: &Memory,
    ) -> Result<(PathBuf, String, String), Error> {
        let path = directory(project)?.join(self.topic_note_file(project, topic)?);
        let Some(there) = self.text(&path)? else {
            return Err(refused(format!(
                "{} is gone: the topic {topic} was dropped before {proposal} was filed; add it with team memory regroup {project}, or drop the proposal",
                path.display()
            )));
        };
        let wanted = noted(&path, &there, memory)?;
        Ok((path, there, wanted))
    }

    fn unovertaken(
        &self,
        proposal: &ProposalId,
        filed: &Path,
        memory: &Memory,
    ) -> Result<(), Error> {
        let held = self.text(filed)?;
        if held.as_ref() == Some(&memory.text) {
            return Ok(());
        }
        let why = match held.as_deref() {
            None => "is gone".to_owned(),
            Some(held) if is_daniels(held) => "is a memory of Daniel's word".to_owned(),
            Some(held) => {
                let judged = self.text(&judged_mark(proposal))?;
                if judged.is_some_and(|judged| judged.trim() == mark(Some(held))) {
                    return Ok(());
                }
                format!("holds a text that {proposal}'s approval is not known to have judged")
            }
        };
        Err(refused(format!(
            "{} {why}: read both, and drop {proposal}, which removes its staged copy alone",
            filed.display()
        )))
    }

    pub fn waits(&self, proposal: &ProposalId, project: &str, name: &str) -> Result<bool, Error> {
        let Some((_, place)) = self.left()?.into_iter().find(|(left, _)| left == proposal) else {
            return Ok(false);
        };
        let own = self.text(&staged(proposal, &place))?;
        let Some(held) = self.text(&file(project, name)?)? else {
            return Ok(match place {
                Place::Replace => true,
                Place::Index | Place::Topic(_) => false,
            });
        };
        Ok(own.as_ref() != Some(&held))
    }

    fn untaken(&self, proposal: &ProposalId, filed: &Path, memory: &Memory) -> Result<(), Error> {
        if self.text(filed)?.is_some_and(|there| there != memory.text) {
            return Err(refused(format!(
                "{} is there already: read both, and drop {proposal}, which removes its staged copy alone",
                filed.display()
            )));
        }
        Ok(())
    }

    fn listed(&self, path: &Path, there: Option<&str>, wanted: &str) -> Result<(), Error> {
        if there == Some(wanted) {
            return Ok(());
        }
        self.platform
            .replace_atomically(&self.home.join(path), wanted.as_bytes())
    }

    pub fn left(&self) -> Result<Vec<(ProposalId, Place)>, Error> {
        Ok(self
            .platform
            .files_in(&self.home.join(STAGED))?
            .iter()
            .filter_map(|path| staged_name(path.file_name()?.to_str()?))
            .collect())
    }

    fn listings(&self, project: &str) -> Result<Vec<PathBuf>, Error> {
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
        Ok(listings)
    }

    pub fn replace(
        &self,
        project: &str,
        name: &str,
        judged: &str,
        text: &str,
        day: Date,
        by: &Checker,
    ) -> Result<(), Error> {
        let old = self.unchanged(project, name, judged)?;
        let memory = read(text)?;
        let filed = file(project, name)?;
        let bare = without_own_lines(text);
        let kept = match old {
            Some(old) => keep_asked(&old, &bare)?,
            None => bare,
        };
        let stamped = stamp(&kept, day, by)?;
        self.relist(project, name, &memory)?;
        self.platform
            .replace_atomically(&self.home.join(&filed), stamped.as_bytes())
    }

    fn unchanged(&self, project: &str, name: &str, judged: &str) -> Result<Option<String>, Error> {
        let (is_there, held) = match self.text(&file(project, name)?) {
            Ok(held) => (held.is_some(), held),
            Err(_) => (true, None),
        };
        if is_there && mark(held.as_deref()) == judged {
            return Ok(held);
        }
        Err(refused(format!(
            "{project}/{name} changed since it was read"
        )))
    }

    pub fn listed_in(&self, project: &str, name: &str) -> Result<Option<(PathBuf, String)>, Error> {
        for listing in self.listings(project)? {
            let there = self.text(&listing)?.unwrap_or_default();
            if let Some(line) = there.lines().find(|line| links(line, name)) {
                return Ok(Some((listing, line.to_owned())));
            }
        }
        Ok(None)
    }

    fn relist(&self, project: &str, name: &str, memory: &Memory) -> Result<(), Error> {
        for listing in self.listings(project)? {
            let Some(there) = self.text(&listing)? else {
                continue;
            };
            let line = if listing.ends_with(INDEX) {
                index_line(memory)
            } else {
                topic_line(memory)
            };
            self.listed(&listing, Some(&there), &relisted(&there, name, &line))?;
        }
        Ok(())
    }

    pub fn stamp(
        &self,
        project: &str,
        name: &str,
        judged: &str,
        day: Date,
        by: &Checker,
    ) -> Result<(), Error> {
        self.rewrite(project, name, judged, |text| stamp(text, day, by))
    }

    pub fn ask(&self, project: &str, name: &str, judged: &str, task: &TaskId) -> Result<(), Error> {
        self.rewrite(project, name, judged, |text| ask(text, task))
    }

    fn rewrite(
        &self,
        project: &str,
        name: &str,
        judged: &str,
        change: impl FnOnce(&str) -> Result<String, Error>,
    ) -> Result<(), Error> {
        let filed = file(project, name)?;
        let Some(text) = self.unchanged(project, name, judged)? else {
            return Err(refused(format!("{} cannot be read", filed.display())));
        };
        self.platform
            .replace_atomically(&self.home.join(&filed), change(&text)?.as_bytes())
    }

    pub fn retire(&self, project: &str, name: &str, judged: &str) -> Result<(), Error> {
        self.unchanged(project, name, judged)?;
        self.unfile(project, name).map(|_| ())
    }

    pub fn unlist_gone(&self, project: &str, name: &str) -> Result<(), Error> {
        let filed = file(project, name)?;
        if self.platform.file_state(&self.home.join(&filed))?.is_some() {
            return Err(refused(format!(
                "{} is there, but was read as gone: take it away by hand, then run the same file again",
                filed.display()
            )));
        }
        self.unlist(project, name)
    }

    fn unlist(&self, project: &str, name: &str) -> Result<(), Error> {
        for listing in self.listings(project)? {
            if let Some(text) = self.text(&listing)? {
                let kept = unindexed(&text, name);
                if kept != text {
                    self.platform
                        .replace_atomically(&self.home.join(&listing), kept.as_bytes())?;
                }
            }
        }
        Ok(())
    }

    pub fn unfile(&self, project: &str, name: &str) -> Result<Option<PathBuf>, Error> {
        self.unlist(project, name)?;
        let filed = file(project, name)?;
        let path = self.home.join(&filed);
        if self.platform.file_state(&path)?.is_none() {
            return Ok(None);
        }
        self.platform.remove(&path)?;
        Ok(Some(filed))
    }
}

fn relisted(text: &str, name: &str, line: &str) -> String {
    text.split_inclusive('\n')
        .map(|there| {
            let ending = there.trim_end_matches(['\r', '\n']).len();
            if links(there, name) {
                format!("{line}{}", there.get(ending..).unwrap_or_default())
            } else {
                there.to_owned()
            }
        })
        .collect()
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

pub fn indexed_projects(platform: &dyn Platform, home: &Path) -> Result<Vec<String>, Error> {
    let mut projects = Vec::new();
    for path in platform.directories_in(&home.join(DIRECTORY))? {
        let Some(project) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        if valid_name(project) && has_index(platform, home, project)? {
            projects.push(project.to_owned());
        }
    }
    Ok(projects)
}

pub fn has_index(platform: &dyn Platform, home: &Path, project: &str) -> Result<bool, Error> {
    let directory = home.join(directory(project)?);
    platform.file_state(&directory)?;
    let index = directory.join(INDEX);
    if platform.file_state(&index)?.is_none() {
        return Ok(false);
    }
    if !platform.files_in(&directory)?.contains(&index) {
        return Err(unavailable(
            FileAction::Read,
            &index,
            &io::Error::other("it is no plain file, so the memories are not checked"),
        ));
    }
    Ok(true)
}

pub fn read_directory(
    platform: &dyn Platform,
    home: &Path,
    project: &str,
) -> Result<Directory, Error> {
    let path = home.join(directory(project)?);
    platform.file_state(&path)?;
    let mut files = Vec::new();
    for path in platform.files_in(&path)? {
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        if !Directory::wanted(name) {
            continue;
        }
        match platform.read(&path) {
            Ok(Some(bytes)) => files.push((
                name.to_owned(),
                Some(String::from_utf8_lossy(&bytes).into_owned()),
            )),
            Ok(None) => {}
            Err(_) => files.push((name.to_owned(), None)),
        }
    }
    Ok(Directory::new(project, files))
}
