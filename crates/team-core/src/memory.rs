use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use jiff::civil::Date;
use team_model::error::Error;
use team_model::ids::{ProposalId, TaskId};
use team_platform::Platform;

pub use team_model::memory::*;

pub mod gather;

pub const STAGED: &str = ".scratch/memory-filing";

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
                let note = self.topic_note_file(project, topic)?;
                let path = directory(project)?.join(note);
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
        text: &str,
        day: Date,
        by: &Checker,
    ) -> Result<(), Error> {
        let memory = read(text)?;
        let filed = file(project, name)?;
        let bare = without_own_lines(text);
        let kept = match self.text(&filed) {
            Ok(Some(old)) => keep_asked(&old, &bare)?,
            Ok(None) | Err(_) => bare,
        };
        let stamped = stamp(&kept, day, by)?;
        for listing in self.listings(project)? {
            let Some(there) = self.text(&listing)? else {
                continue;
            };
            let line = if listing.ends_with(INDEX) {
                index_line(&memory)
            } else {
                topic_line(&memory)
            };
            let wanted = relisted(&there, name, &line);
            if wanted != there {
                self.platform
                    .replace_atomically(&self.home.join(&listing), wanted.as_bytes())?;
            }
        }
        self.platform
            .replace_atomically(&self.home.join(&filed), stamped.as_bytes())
    }

    pub fn stamp(&self, project: &str, name: &str, day: Date, by: &Checker) -> Result<(), Error> {
        self.rewrite(project, name, |text| stamp(text, day, by))
    }

    pub fn ask(&self, project: &str, name: &str, task: &TaskId) -> Result<(), Error> {
        self.rewrite(project, name, |text| ask(text, task))
    }

    fn rewrite(
        &self,
        project: &str,
        name: &str,
        change: impl FnOnce(&str) -> Result<String, Error>,
    ) -> Result<(), Error> {
        let filed = file(project, name)?;
        let Some(text) = self.text(&filed)? else {
            return Err(refused(format!("{} is not there", filed.display())));
        };
        self.platform
            .replace_atomically(&self.home.join(&filed), change(&text)?.as_bytes())
    }

    pub fn unfile(&self, project: &str, name: &str) -> Result<Option<PathBuf>, Error> {
        for listing in self.listings(project)? {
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
    let index = directory.join(INDEX);
    if platform.file_state(&index)?.is_some() {
        return Ok(true);
    }
    refuse_dead_link(platform, &directory)?;
    refuse_dead_link(platform, &index)?;
    Ok(false)
}

fn refuse_dead_link(platform: &dyn Platform, path: &Path) -> Result<(), Error> {
    if platform.file_state(path)?.is_none() {
        platform.directories_in(path)?;
    }
    Ok(())
}

pub fn read_directory(
    platform: &dyn Platform,
    home: &Path,
    project: &str,
) -> Result<Directory, Error> {
    let path = home.join(directory(project)?);
    refuse_dead_link(platform, &path)?;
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
