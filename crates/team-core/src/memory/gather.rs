use std::path::Path;

use jiff::Timestamp;
use jiff::civil::Date;
use jiff::tz::TimeZone;
use team_model::error::{ConfigReason, Error};
use team_model::event::ProposalKind;
use team_model::memory::due::{End, Found, Judged, Project, Rule, judge};
use team_model::memory::{DIRECTORY, INDEX, Keys, is_topic_file, valid_name};
use team_model::proposal::ProposalState;
use team_model::registry::{OWN, Registry};
use team_platform::Platform;

use super::read_directory;
use crate::queue;
use crate::replay::Replay;

const OWN_BESIDES_ITS_NAME: [&str; 2] = ["coordinator", "assistant"];
const HOURS_A_DAY: i64 = 24;

pub struct Facts<'a> {
    pub platform: &'a dyn Platform,
    pub home: &'a Path,
    pub registry: &'a Registry,
    pub replay: &'a Replay,
    pub now: Timestamp,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Gathered {
    pub project: Project,
    pub directories: Vec<String>,
}

#[must_use]
pub fn day_of(now: Timestamp) -> Date {
    TimeZone::UTC.to_datetime(now).date()
}

impl Facts<'_> {
    #[must_use]
    pub fn today(&self) -> Date {
        day_of(self.now)
    }

    pub fn gather(&self, project: &str) -> Result<Gathered, Error> {
        if self.registry.get(project).is_none() {
            return Err(Error::from(ConfigReason::ProjectUnknown {
                name: project.to_owned(),
                known: self
                    .registry
                    .names()
                    .into_iter()
                    .map(str::to_owned)
                    .collect(),
            }));
        }
        let directories = self.directories(project)?;
        let mut memories = Vec::new();
        for directory in &directories {
            memories.extend(self.memories(directory)?);
        }
        Ok(Gathered {
            project: Project {
                name: project.to_owned(),
                own: project == OWN,
                memories,
                rules: self.rules(project),
                reviews: queue::reviews(self.replay, project),
            },
            directories,
        })
    }

    pub fn directories(&self, project: &str) -> Result<Vec<String>, Error> {
        let there = self.platform.directories_in(&self.home.join(DIRECTORY))?;
        let mut taken = vec![project.to_owned()];
        if project != OWN {
            return Ok(taken);
        }
        let mut unowned: Vec<&str> = OWN_BESIDES_ITS_NAME
            .into_iter()
            .chain(
                there
                    .iter()
                    .filter_map(|path| path.file_name()?.to_str())
                    .filter(|name| valid_name(name)),
            )
            .filter(|name| self.registry.get(name).is_none())
            .collect();
        unowned.sort_unstable();
        unowned.dedup();
        taken.extend(unowned.into_iter().map(str::to_owned));
        Ok(taken)
    }

    fn memories(&self, directory: &str) -> Result<Vec<Judged>, Error> {
        let read = read_directory(self.platform, self.home, directory)?;
        let texts = read
            .files
            .iter()
            .map(|(file, text)| (file.as_str(), Some(text.as_str())));
        let unread = read.unread.iter().map(|file| (file.as_str(), None));
        Ok(texts
            .chain(unread)
            .filter(|(file, _)| *file != INDEX && !is_topic_file(file))
            .map(|(file, text)| self.judged(directory, file, text))
            .collect())
    }

    fn judged(&self, directory: &str, file: &str, text: Option<&str>) -> Judged {
        let keys = text.map(Keys::of).unwrap_or_default();
        let today = self.today();
        judge(
            &Found {
                directory,
                name: file.strip_suffix(".md").unwrap_or(file),
                text,
                end: keys
                    .until
                    .map_or(End::None, |until| queue::until(self.replay, &until, today)),
                asked_open: keys
                    .asked
                    .is_some_and(|task| queue::is_open(self.replay, &task)),
            },
            today,
        )
    }

    fn rules(&self, project: &str) -> Vec<Rule> {
        let queue = &self.replay.queue;
        queue
            .proposals()
            .proposals()
            .iter()
            .filter(|proposal| {
                proposal.kind == ProposalKind::Rule
                    && proposal.state == ProposalState::Proposed
                    && queue.project(&proposal.id) == Some(project)
            })
            .map(|proposal| Rule {
                id: proposal.id.clone(),
                summary: queue.summary(&proposal.id).unwrap_or_default().to_owned(),
                days: queue
                    .proposed_at(&proposal.id)
                    .and_then(|ts| ts.as_str().parse::<Timestamp>().ok())
                    .map_or(0, |then| self.days_since(then)),
                body: proposal.body.clone(),
            })
            .collect()
    }

    fn days_since(&self, then: Timestamp) -> i64 {
        (self.now.duration_since(then).as_hours() / HOURS_A_DAY).max(0)
    }
}
