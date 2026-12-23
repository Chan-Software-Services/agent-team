use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;

use jiff::Timestamp;
use team_api::wire::MemoryReviseAnswer;
use team_core::ledger::{ledger_path, task_events};
use team_core::memory::gather::Facts;
use team_core::memory::{Filing, read_directory};
use team_core::replay::Replay;
use team_core::{items, queue};
use team_model::error::{DoorReason, Error, Reason};
use team_model::ids::TaskId;
use team_model::memory::Checker;
use team_model::memory::revise::{Act, Against, Changes};
use team_platform::{Platform, config};

use super::{SURFACE, refused};
use crate::api::Shared;
use crate::posts;
use crate::staged::Staged;

const ANSWER: &str = "memory";

#[derive(Debug)]
pub struct Revision {
    pub task: TaskId,
    pub changes: Changes,
    pub replacements: BTreeMap<String, String>,
    pub findings: BTreeMap<String, String>,
    pub dry_run: bool,
}

pub async fn findings(
    shared: &Arc<Shared>,
    task: &TaskId,
    changes: &Changes,
    replacements: &BTreeMap<String, String>,
) -> Result<BTreeMap<String, String>, Error> {
    let mut staged: Vec<(String, Staged)> = Vec::new();
    for row in changes.replaces() {
        let key = row.key();
        if let Some(text) = replacements.get(&key) {
            staged.push((key, Staged::write(shared, text.as_bytes())?));
        }
    }
    let mut found = BTreeMap::new();
    let files: Vec<&Path> = staged.iter().map(|(_, file)| file.path.as_path()).collect();
    if files.is_empty() {
        return Ok(found);
    }
    let Some(whole) = finding(shared, task, &files).await? else {
        return Ok(found);
    };
    for (key, file) in &staged {
        if let Some(said) = finding(shared, task, &[&file.path]).await? {
            found.insert(key.clone(), said);
        }
    }
    if found.is_empty() {
        return Err(posts::refused(&whole));
    }
    Ok(found)
}

async fn finding(
    shared: &Arc<Shared>,
    task: &TaskId,
    files: &[&Path],
) -> Result<Option<String>, Error> {
    let Err(error) = posts::scan_files(shared, SURFACE, Some(task), files).await else {
        return Ok(None);
    };
    if let Reason::Door(DoorReason::PostRefused(said)) = &error.reason {
        return Ok(Some(said.lines().collect::<Vec<_>>().join(" ")));
    }
    Err(error)
}

impl Revision {
    pub fn applied(
        &self,
        platform: &dyn Platform,
        home: &Path,
        replay: &Replay,
        now: Timestamp,
    ) -> Result<MemoryReviseAnswer, Error> {
        let task = &self.task;
        let Some(project) = queue::open_review(replay, task) else {
            return Err(refused(format!(
                "{task} is no open task of the path memory-review"
            )));
        };
        let registry = config::registry(platform, home)?;
        let facts = Facts {
            platform,
            home,
            registry: &registry,
            replay,
            now,
        };
        let today = facts.today();
        let directories = facts
            .directories(project)?
            .iter()
            .map(|name| read_directory(platform, home, name))
            .collect::<Result<Vec<_>, _>>()?;
        let events = task_events(platform, &ledger_path(home), task.as_str())?;
        let plan = self
            .changes
            .plan(&Against {
                task,
                project,
                directories: &directories,
                replacements: &self.replacements,
                findings: &self.findings,
                until: &|text| queue::until(replay, text, today),
                answered: items::holds_answer(&events, task, ANSWER),
                dry_run: self.dry_run,
            })
            .map_err(|problems| refused(problems.join("\n")))?;
        let filing = Filing { platform, home };
        let by = Checker::Task(task.clone());
        for step in &plan.steps {
            let (directory, name) = (step.directory.as_str(), step.memory.as_str());
            match &step.act {
                Act::Replace(text) => filing.replace(directory, name, text, today, &by)?,
                Act::Stamp => filing.stamp(directory, name, today, &by)?,
                Act::Ask => filing.ask(directory, name, task)?,
                Act::Retire => {
                    filing.unfile(directory, name)?;
                }
            }
        }
        Ok(MemoryReviseAnswer {
            lines: plan.lines,
            warnings: plan.warnings,
        })
    }
}
