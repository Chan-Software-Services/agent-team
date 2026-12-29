use std::collections::{BTreeMap, BTreeSet};
use std::io;
use std::path::{Path, PathBuf};

use jiff::civil::Date;
use serde::{Deserialize, Deserializer, Serialize};
use team_model::error::{Error, FileAction};
use team_model::ids::{ProposalId, TaskId};
use team_model::memory::revise::is_daniels;
use team_platform::Platform;
use team_platform::files::unavailable;

pub use team_model::memory::*;

pub mod gather;

pub const STAGED: &str = ".scratch/memory-filing";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "place", rename_all = "lowercase", deny_unknown_fields)]
pub enum Place {
    Index {},
    Topic {
        #[serde(deserialize_with = "topic_name")]
        topic: String,
    },
    Replace {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        judged: Option<String>,
    },
}

fn topic_name<'de, D: Deserializer<'de>>(deserializer: D) -> Result<String, D::Error> {
    let topic = String::deserialize(deserializer)?;
    if valid_name(&topic) {
        Ok(topic)
    } else {
        Err(serde::de::Error::custom(format!(
            "{topic:?} is no topic name"
        )))
    }
}

#[must_use]
pub fn staged(proposal: &ProposalId) -> PathBuf {
    Path::new(STAGED).join(format!("{proposal}.md"))
}

fn record(proposal: &ProposalId) -> PathBuf {
    Path::new(STAGED).join(format!("{proposal}.json"))
}

enum OldName {
    Topic(String),
    Replace,
    Mark,
}

fn old_name(file: &str) -> Option<(ProposalId, OldName)> {
    if let Some(proposal) = file.strip_suffix("=.mark") {
        return Some((ProposalId::new(proposal).ok()?, OldName::Mark));
    }
    let stem = file.strip_suffix(".md")?;
    if let Some(proposal) = stem.strip_suffix('=') {
        return Some((ProposalId::new(proposal).ok()?, OldName::Replace));
    }
    let (proposal, topic) = stem.split_once('@')?;
    valid_name(topic).then_some(())?;
    Some((
        ProposalId::new(proposal).ok()?,
        OldName::Topic(topic.to_owned()),
    ))
}

fn line_in(listing: &Path, memory: &Memory) -> String {
    if listing.ends_with(INDEX) {
        index_line(memory)
    } else {
        topic_line(memory)
    }
}

fn remedy(proposal: &ProposalId) -> String {
    format!(
        "drop {proposal}, which removes its staged copy and puts the index right, unless the file there does not read as a memory of that name"
    )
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
    ) -> Result<(), Error> {
        self.platform.create_dir_all(&self.home.join(STAGED))?;
        self.write_record(proposal, place)?;
        self.platform
            .replace_atomically(&self.home.join(staged(proposal)), memory.text.as_bytes())
    }

    fn write_record(&self, proposal: &ProposalId, place: &Place) -> Result<(), Error> {
        let path = record(proposal);
        let written = serde_json::to_string(place)
            .map_err(|error| refused(format!("{}: {error}", path.display())))?;
        self.platform
            .replace_atomically(&self.home.join(path), written.as_bytes())
    }

    fn placed(&self, proposal: &ProposalId) -> Result<Place, Error> {
        let path = record(proposal);
        let written = self.text(&path)?.unwrap_or_default();
        serde_json::from_str(&written).map_err(|error| {
            refused(format!(
                "{} does not read as the record of a staged memory ({error}): {}",
                path.display(),
                remedy(proposal)
            ))
        })
    }

    pub fn unstage(&self, proposal: &ProposalId) -> Result<(), Error> {
        self.discard(&staged(proposal))?;
        self.discard(&record(proposal))
    }

    fn discard(&self, path: &Path) -> Result<(), Error> {
        let path = self.home.join(path);
        if self.platform.file_state(&path)?.is_some() {
            self.platform.remove(&path)?;
        }
        Ok(())
    }

    fn staged_files(&self) -> Result<Vec<String>, Error> {
        Ok(self
            .platform
            .files_in(&self.home.join(STAGED))?
            .iter()
            .filter_map(|path| path.file_name()?.to_str().map(str::to_owned))
            .collect())
    }

    pub fn staged_proposals(&self) -> Result<BTreeSet<ProposalId>, Error> {
        Ok(self
            .staged_files()?
            .iter()
            .filter_map(|file| {
                let stem = file
                    .strip_suffix(".md")
                    .or_else(|| file.strip_suffix(".json"))?;
                ProposalId::new(stem).ok()
            })
            .collect())
    }

    pub fn turn(&self, only: Option<&ProposalId>) -> Result<BTreeMap<ProposalId, Error>, Error> {
        let mut found: BTreeMap<ProposalId, Vec<(String, OldName)>> = self
            .staged_proposals()?
            .into_iter()
            .map(|proposal| (proposal, Vec::new()))
            .collect();
        for file in self.staged_files()? {
            if let Some((proposal, old)) = old_name(&file) {
                found.entry(proposal).or_default().push((file, old));
            }
        }
        Ok(found
            .into_iter()
            .filter(|(proposal, _)| only.is_none_or(|only| only == proposal))
            .filter_map(|(proposal, old)| {
                let why = self.turned(&proposal, old).err()?;
                Some((proposal, why))
            })
            .collect())
    }

    fn turned(&self, proposal: &ProposalId, old: Vec<(String, OldName)>) -> Result<(), Error> {
        let mark = Path::new(STAGED).join(format!("{proposal}=.mark"));
        for (file, name) in old {
            let place = match name {
                OldName::Topic(topic) => Place::Topic { topic },
                OldName::Replace => Place::Replace {
                    judged: self.text(&mark)?,
                },
                OldName::Mark => continue,
            };
            let copy = self.home.join(STAGED).join(file);
            let Some(text) = self.platform.read(&copy)? else {
                continue;
            };
            self.write_record(proposal, &place)?;
            self.platform
                .replace_atomically(&self.home.join(staged(proposal)), &text)?;
            self.platform.remove(&copy)?;
        }
        self.discard(&mark)?;
        if self
            .platform
            .file_state(&self.home.join(staged(proposal)))?
            .is_some()
            && self
                .platform
                .file_state(&self.home.join(record(proposal)))?
                .is_none()
        {
            self.write_record(proposal, &Place::Index {})?;
        }
        Ok(())
    }

    pub fn no_old_copy(&self, proposal: &ProposalId) -> Result<(), Error> {
        if self
            .staged_files()?
            .iter()
            .any(|file| old_name(file).is_some_and(|(of, _)| of == *proposal))
        {
            return Err(refused(format!(
                "{STAGED} holds a copy of {proposal} under an old name: nothing of it is filed until a start of teamd has turned it, whose log names why one could not be"
            )));
        }
        Ok(())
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
    ) -> Result<Option<(Memory, Place, PathBuf)>, Error> {
        self.no_old_copy(proposal)?;
        let Some(text) = self.text(&staged(proposal))? else {
            return Ok(None);
        };
        let place = self.placed(proposal)?;
        let memory = read(&text)?;
        let filed = file(project, &memory.name)?;
        match &place {
            Place::Index {} => self.untaken(proposal, &filed, &memory)?,
            Place::Topic { topic } => {
                self.untaken(proposal, &filed, &memory)?;
                self.note(proposal, project, topic, &memory)?;
            }
            Place::Replace { judged } => {
                self.unovertaken(proposal, &filed, &memory, judged.as_deref())?;
            }
        }
        Ok(Some((memory, place, filed)))
    }

    pub fn finish(&self, proposal: &ProposalId, project: &str) -> Result<Option<PathBuf>, Error> {
        let Some((memory, place, filed)) = self.ready(proposal, project)? else {
            return Ok(None);
        };
        match &place {
            Place::Index {} => {
                let path = index(project)?;
                let there = self.text(&path)?;
                let wanted = indexed(there.as_deref(), &memory);
                self.platform
                    .create_dir_all(&self.home.join(directory(project)?))?;
                self.listed(&path, there.as_deref(), &wanted)?;
            }
            Place::Topic { topic } => {
                let (path, there, wanted) = self.note(proposal, project, topic, &memory)?;
                self.listed(&path, Some(&there), &wanted)?;
            }
            Place::Replace { .. } => self.relist(project, &memory.name, &memory)?,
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
        judged: Option<&str>,
    ) -> Result<(), Error> {
        let held = self.text(filed)?;
        if held.as_ref() == Some(&memory.text) {
            return Ok(());
        }
        let why = match held.as_deref() {
            None => "is gone".to_owned(),
            Some(held) if is_daniels(held) => "is a memory of Daniel's word".to_owned(),
            Some(held) => {
                if judged.is_some_and(|judged| judged.trim() == mark(Some(held))) {
                    return Ok(());
                }
                format!("holds a text that {proposal}'s approval is not known to have judged")
            }
        };
        Err(refused(format!(
            "{} {why}: read both, and {}",
            filed.display(),
            remedy(proposal)
        )))
    }

    fn untaken(&self, proposal: &ProposalId, filed: &Path, memory: &Memory) -> Result<(), Error> {
        if self.text(filed)?.is_some_and(|there| there != memory.text) {
            return Err(refused(format!(
                "{} is there already: read both, and {}",
                filed.display(),
                remedy(proposal)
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

    pub fn put_right(&self, project: &str, dropped: &str) -> Result<(), Error> {
        let Ok(dropped) = read(dropped) else {
            return Ok(());
        };
        let name = &dropped.name;
        let Some(held) = self.text(&file(project, name)?)? else {
            return self.unlist(project, name);
        };
        let Ok(held) = read(&held) else {
            return Ok(());
        };
        if held.name != *name {
            return Ok(());
        }
        for listing in self.listings(project)? {
            let Some(there) = self.text(&listing)? else {
                continue;
            };
            let wanted = replaced(
                &there,
                &line_in(&listing, &dropped),
                &line_in(&listing, &held),
            );
            self.listed(&listing, Some(&there), &wanted)?;
        }
        Ok(())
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
            let line = line_in(&listing, memory);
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

fn replaced(text: &str, dropped: &str, right: &str) -> String {
    if dropped == right {
        return text.to_owned();
    }
    let mut listed = text.lines().any(|line| line == right);
    text.split_inclusive('\n')
        .filter_map(|there| {
            let line = there.trim_end_matches(['\r', '\n']);
            if line != dropped {
                return Some(there.to_owned());
            }
            if listed {
                return None;
            }
            listed = true;
            Some(format!(
                "{right}{}",
                there.get(line.len()..).unwrap_or_default()
            ))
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
            &io::Error::other(
                "it is no plain file, so the memories are not checked: put a plain file there",
            ),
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
