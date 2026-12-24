use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;

use jiff::Timestamp;
use jiff::civil::Date;
use team_api::wire::MemoryReviseAnswer;
use team_core::ledger::{ledger_path, task_events};
use team_core::memory::gather::Facts;
use team_core::memory::{Filing, Place, read_directory};
use team_core::replay::Replay;
use team_core::writer::Writer;
use team_core::{items, queue};
use team_model::error::{DoorReason, Error, Reason};
use team_model::event::ProposalKind;
use team_model::ids::{BodyHash, ProposalId, TaskId, Ts};
use team_model::memory::revise::{Act, Against, Candidate, Changes, Plan, RuleRow, RuleVerb, Step};
use team_model::memory::{self, Checker};
use team_model::proposal::ProposalState;
use team_platform::{Platform, config};

use super::{
    Approvable, Approval, Route, SURFACE, approvable, approved, body_of, dropped, filed, is_memory,
    refused, roomy, ticketed,
};
use crate::api::Shared;
use crate::posts;
use crate::staged::Staged;

const ASK: &str = "memory";
const REVIEW: &str = "memory review";
const INDEX_ROW: &str = "index";

#[derive(Debug)]
pub struct Revision {
    pub task: TaskId,
    pub changes: Changes,
    pub replacements: BTreeMap<String, String>,
    pub findings: BTreeMap<String, String>,
    pub scanned: Vec<Waiting>,
    pub dry_run: bool,
}

#[derive(Debug)]
pub struct Waiting {
    pub id: ProposalId,
    pub body: BodyHash,
    pub text: String,
}

struct Planned {
    plan: Plan,
    fileable: BTreeMap<ProposalId, Approvable>,
    today: Date,
}

pub fn waiting(
    platform: &dyn Platform,
    home: &Path,
    replay: &Replay,
    ids: &[ProposalId],
) -> Vec<Waiting> {
    ids.iter()
        .filter_map(|id| {
            let proposal = replay.queue.proposals().get(id)?;
            if proposal.kind != ProposalKind::Rule || proposal.state != ProposalState::Proposed {
                return None;
            }
            Some(Waiting {
                id: id.clone(),
                body: proposal.body.clone(),
                text: body_of(platform, home, proposal).ok()?.text,
            })
        })
        .collect()
}

fn route(row: &RuleRow) -> Route {
    let is_standalone = row.argument == INDEX_ROW;
    Route {
        topic: (!is_standalone).then(|| row.argument.clone()),
        standalone: is_standalone,
        replace: false,
    }
}

pub async fn findings(
    shared: &Arc<Shared>,
    task: &TaskId,
    changes: &Changes,
    replacements: &BTreeMap<String, String>,
    rules: &[Waiting],
) -> Result<BTreeMap<String, String>, Error> {
    let mut staged: Vec<(String, Staged)> = Vec::new();
    for row in changes.replaces() {
        let key = row.key();
        if let Some(text) = replacements.get(&key) {
            staged.push((key, Staged::write(shared, text.as_bytes())?));
        }
    }
    for rule in rules {
        staged.push((
            rule.id.to_string(),
            Staged::write(shared, rule.text.as_bytes())?,
        ));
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

#[derive(Default)]
struct Candidates {
    candidates: BTreeMap<String, Candidate>,
    fileable: BTreeMap<ProposalId, Approvable>,
}

impl Revision {
    fn candidates(
        &self,
        platform: &dyn Platform,
        home: &Path,
        replay: &Replay,
        project: &str,
    ) -> Result<Candidates, Error> {
        let mut read = Candidates::default();
        let mut index = None;
        let filing = Filing { platform, home };
        let left = filing.left()?;
        for row in self.changes.rules() {
            let id = &row.proposal;
            let Some(proposal) = replay.queue.proposals().get(id) else {
                continue;
            };
            let mut candidate = Candidate {
                kind: proposal.kind,
                ticketed: proposal.ticketed,
                state: proposal.state,
                project: replay.queue.project(id).unwrap_or_default().to_owned(),
                name: None,
                unfiled: false,
                barred: None,
            };
            if row.verb == RuleVerb::File && is_memory(proposal) {
                candidate.name = body_of(platform, home, proposal)
                    .ok()
                    .map(|memory| memory.name);
            }
            if row.verb == RuleVerb::File && candidate.waits() && candidate.project == project {
                match self.fits(platform, home, replay, row, &mut index) {
                    Ok(found) => {
                        read.fileable.insert(id.clone(), found);
                    }
                    Err(why) => candidate.barred = Some(why.to_string()),
                }
            }
            if row.verb == RuleVerb::File
                && proposal.kind == ProposalKind::Rule
                && filed(proposal)
                && is_memory(proposal)
                && candidate.project == project
                && let Some((_, place)) = left.iter().find(|(staged, _)| staged == id)
            {
                candidate.unfiled = true;
                candidate.barred = filing
                    .ready(id, project, place)
                    .err()
                    .map(|why| why.to_string());
            }
            read.candidates.insert(id.to_string(), candidate);
        }
        Ok(read)
    }

    fn fits(
        &self,
        platform: &dyn Platform,
        home: &Path,
        replay: &Replay,
        row: &RuleRow,
        index: &mut Option<String>,
    ) -> Result<Approvable, Error> {
        let id = &row.proposal;
        let found = approvable(platform, home, replay, id, true, &route(row))?;
        if !self
            .scanned
            .iter()
            .any(|scanned| scanned.id == *id && scanned.body == found.body)
        {
            return Err(refused(format!(
                "{id}'s body changed while it was scanned: run team memory revise again"
            )));
        }
        if found.place == Place::Index {
            let filing = Filing { platform, home };
            let there = match index.take() {
                Some(text) => Some(text),
                None => filing.text(&memory::index(&found.project)?)?,
            };
            let text = memory::indexed(there.as_deref(), &found.memory);
            let fits = roomy(&found.project, &text);
            *index = Some(text);
            fits?;
        }
        Ok(found)
    }

    fn planned(
        &self,
        platform: &dyn Platform,
        home: &Path,
        replay: &Replay,
        now: Timestamp,
    ) -> Result<Planned, Error> {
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
        let Candidates {
            candidates,
            fileable,
        } = self.candidates(platform, home, replay, project)?;
        let plan = self
            .changes
            .plan(&Against {
                task,
                project,
                directories: &directories,
                replacements: &self.replacements,
                findings: &self.findings,
                candidates: &candidates,
                until: &|text| queue::until(replay, text, today),
                answered: items::holds_answer(&events, task, ASK),
                dry_run: self.dry_run,
            })
            .map_err(|problems| refused(problems.join("\n")))?;
        Ok(Planned {
            plan,
            fileable,
            today,
        })
    }

    pub fn applied(
        &self,
        platform: &dyn Platform,
        writer: &mut Writer,
        now: Timestamp,
        at: &Ts,
    ) -> Result<MemoryReviseAnswer, Error> {
        let home = writer.home().to_path_buf();
        let Planned {
            plan,
            fileable,
            today,
        } = self.planned(platform, &home, writer.replay(), now)?;
        let filing = Filing {
            platform,
            home: &home,
        };
        let by = Checker::Task(self.task.clone());
        let mut warnings = plan.warnings;
        for step in &plan.steps {
            let (directory, name, mark, act) = match step {
                Step::Memory {
                    directory,
                    memory,
                    mark,
                    act,
                } => (directory.as_str(), memory.as_str(), mark.as_str(), act),
                Step::Rule(row) => {
                    let approval = Approval {
                        by: by.clone(),
                        note: Some(REVIEW),
                        day: today,
                        at,
                    };
                    for warning in ruled(platform, writer, row, &fileable, &approval)? {
                        if !warnings.contains(&warning) {
                            warnings.push(warning);
                        }
                    }
                    continue;
                }
            };
            match act {
                Act::Replace(text) => {
                    filing.replace(directory, name, mark, text, today, &by)?;
                }
                Act::Stamp => filing.stamp(directory, name, mark, today, &by)?,
                Act::Ask => filing.ask(directory, name, mark, &self.task)?,
                Act::Retire => filing.retire(directory, name, mark)?,
                Act::Unlist => filing.unlist_gone(directory, name)?,
            }
        }
        Ok(MemoryReviseAnswer {
            lines: plan.lines,
            warnings,
        })
    }
}

fn ruled(
    platform: &dyn Platform,
    writer: &mut Writer,
    row: &RuleRow,
    fileable: &BTreeMap<ProposalId, Approvable>,
    approval: &Approval<'_>,
) -> Result<Vec<String>, Error> {
    let id = &row.proposal;
    match row.verb {
        RuleVerb::File => {
            let Some(found) = fileable.get(id) else {
                return refiled(platform, writer, id);
            };
            approved(platform, writer, found, approval).map(|answer| answer.warnings)
        }
        RuleVerb::Ticket => {
            ticketed(platform, writer, id, &row.argument, approval.at).map(|_| Vec::new())
        }
        RuleVerb::Drop => {
            dropped(platform, writer, id, &row.argument, approval.at).map(|_| Vec::new())
        }
    }
}

fn refiled(
    platform: &dyn Platform,
    writer: &Writer,
    id: &ProposalId,
) -> Result<Vec<String>, Error> {
    let filing = Filing {
        platform,
        home: writer.home(),
    };
    let place = filing.left()?.into_iter().find(|(staged, _)| staged == id);
    let project = writer.replay().queue.project(id);
    if let (Some((_, place)), Some(project)) = (place, project)
        && filing.finish(id, project, &place)?.is_some()
    {
        return Ok(Vec::new());
    }
    Err(refused(format!("{id} is not ready to be filed")))
}
