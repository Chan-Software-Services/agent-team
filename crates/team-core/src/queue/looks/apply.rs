use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use team_model::event::{FindingFate, ProposalKind, ProposalSize};
use team_model::finding::FindingState;
use team_model::ids::{BodyHash, FindingId, ProposalId, TaskId};
use team_model::proposal::ProposalState;

use super::super::{facts, whole};
use super::check::{Cause, Checked, LookProblem, REPEAT, Row, named_note, parsed};
use super::list::unfinished;
use super::patterns::SEARCH_CAUSE;
use crate::findings::{Listed, noted};
use crate::proposing::Fields;
use crate::replay::Replay;

const LINE_CUT: usize = 120;
const HARMLESS: &str = "harmless";
const NOTES: &str = "\n\n## Notes\n";
const EMPTIED: &str = "its notes were all left";

type Bodies<'held> = &'held dyn Fn(&BodyHash) -> Option<String>;

#[derive(Debug, Clone, Copy)]
pub struct LookFiles<'text> {
    pub list: &'text str,
    pub rows: &'text str,
    pub causes: &'text str,
    pub bodies: &'text BTreeMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ApplyStep {
    Propose {
        proposal: ProposalId,
        fields: Box<Fields>,
        body: String,
    },
    Triage {
        finding: FindingId,
        fate: FindingFate,
        proposal: Option<ProposalId>,
        pattern: Option<String>,
    },
    Amend {
        proposal: ProposalId,
        fields: Box<Fields>,
        body: String,
    },
    Approve {
        proposal: ProposalId,
        reason: String,
    },
    Drop {
        proposal: ProposalId,
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Applying {
    pub steps: Vec<ApplyStep>,
    pub left: Vec<String>,
    pub report: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ApplyError {
    NoTask(TaskId),
    Problems(Vec<LookProblem>),
    Id(String),
    Taken {
        proposal: ProposalId,
        from: Vec<TaskId>,
    },
    NoNote(FindingId),
}

impl std::error::Error for ApplyError {}

impl fmt::Display for ApplyError {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ApplyError::NoTask(task) => write!(to, "the ledger holds no task {task}"),
            ApplyError::Problems(problems) => {
                let lines: Vec<String> = problems.iter().map(ToString::to_string).collect();
                write!(to, "{}", lines.join("\n"))
            }
            ApplyError::Id(id) => write!(to, "'{id}' is not a proposal id"),
            ApplyError::Taken { proposal, from } => {
                let from: Vec<&str> = from.iter().map(TaskId::as_str).collect();
                write!(
                    to,
                    "{proposal}: this id is taken by a proposal that is not this look's, from '{}'",
                    from.join(" ")
                )
            }
            ApplyError::NoNote(finding) => {
                write!(to, "{finding}: the note's text is not in the ledger")
            }
        }
    }
}

struct Planned<'text> {
    cause: Cause<'text>,
    id: ProposalId,
    state: Option<ProposalState>,
}

enum Standing {
    Made,
    Due,
    Left(String),
}

impl Standing {
    fn in_look(&self) -> bool {
        match self {
            Standing::Made | Standing::Due => true,
            Standing::Left(_) => false,
        }
    }
}

fn heading(finding: &FindingId) -> String {
    format!("\n### {finding}\n")
}

struct Planner<'held, 'text> {
    replay: &'held Replay,
    held: Bodies<'held>,
    rows: Vec<Row<'text>>,
    planned: Vec<Planned<'text>>,
    listed: BTreeMap<FindingId, Listed>,
}

impl<'text> Planner<'_, 'text> {
    fn planned(&self, cause: &str) -> Option<&Planned<'text>> {
        self.planned
            .iter()
            .find(|planned| planned.cause.slug == cause)
    }

    fn merged(&self, proposal: &ProposalId) -> bool {
        self.replay
            .queue
            .opened_by(proposal)
            .is_some_and(|task| whole(self.replay, task.as_str()))
    }

    fn in_hand(&self, proposal: &ProposalId) -> bool {
        self.merged(proposal) || unfinished(self.replay, proposal)
    }

    fn held_notes(&self, proposal: &ProposalId) -> String {
        self.replay
            .queue
            .proposals()
            .get(proposal)
            .and_then(|held| (self.held)(&held.body))
            .and_then(|body| Some(body.rsplit_once(NOTES)?.1.to_owned()))
            .unwrap_or_default()
    }

    fn patched(&self, row: &Row<'text>) -> Standing {
        let Some(planned) = row.cause.and_then(|cause| self.planned(cause)) else {
            return Standing::Left(self.left_line(&row.finding));
        };
        let listed = self.listed.get(&row.finding);
        let made = listed.is_some_and(|listed| {
            listed.state == FindingState::Kept
                && listed.fate == Some(FindingFate::Patch)
                && listed.proposal.as_ref() == Some(&planned.id)
        });
        let takes = || match planned.state {
            None | Some(ProposalState::Proposed) => true,
            Some(ProposalState::Approved) => self
                .held_notes(&planned.id)
                .contains(&heading(&row.finding)),
            Some(ProposalState::Opened | ProposalState::Dropped | ProposalState::Expired) => false,
        };
        if made {
            Standing::Made
        } else if listed.is_some_and(|listed| listed.state == FindingState::Pending) && takes() {
            Standing::Due
        } else {
            Standing::Left(self.left_line(&row.finding))
        }
    }

    fn dropped(&self, row: &Row<'text>) -> Standing {
        let listed = self.listed.get(&row.finding);
        match listed.map(|listed| listed.state) {
            Some(FindingState::LetGo)
                if listed.and_then(|listed| listed.fate) == Some(FindingFate::Drop) =>
            {
                Standing::Made
            }
            Some(FindingState::Pending)
                if row.ground != REPEAT
                    || named_note(row.reason).is_some_and(|staying| self.stands(&staying)) =>
            {
                Standing::Due
            }
            Some(
                FindingState::Pending
                | FindingState::Kept
                | FindingState::LetGo
                | FindingState::Expired
                | FindingState::SentBack,
            )
            | None => Standing::Left(self.left_line(&row.finding)),
        }
    }

    fn standing(&self, row: &Row<'text>) -> Standing {
        if row.cause.is_some() {
            self.patched(row)
        } else {
            self.dropped(row)
        }
    }

    fn stands(&self, staying: &FindingId) -> bool {
        let kept_in = self.listed.get(staying).and_then(|listed| {
            (listed.state == FindingState::Kept)
                .then_some(listed.proposal.as_ref())
                .flatten()
        });
        let patch = self
            .rows
            .iter()
            .find(|row| row.cause.is_some() && row.finding == *staying);
        let Some(row) = patch else {
            return kept_in.is_some_and(|proposal| self.in_hand(proposal));
        };
        match self.patched(row) {
            Standing::Made | Standing::Due => row
                .cause
                .and_then(|cause| self.planned(cause))
                .is_some_and(|planned| planned.state.is_none() || self.in_hand(&planned.id)),
            Standing::Left(_) => kept_in.is_some_and(|proposal| self.merged(proposal)),
        }
    }

    fn left_line(&self, finding: &FindingId) -> String {
        let Some(listed) = self.listed.get(finding) else {
            return format!("left: {finding}: not recorded");
        };
        let state = match (listed.state, listed.fate) {
            (FindingState::Kept | FindingState::LetGo, Some(fate)) => match &listed.proposal {
                Some(proposal) => format!("{} {proposal}", fate.as_str()),
                None => fate.as_str().to_owned(),
            },
            (
                FindingState::Pending
                | FindingState::Kept
                | FindingState::LetGo
                | FindingState::Expired
                | FindingState::SentBack,
                _,
            ) => listed.state.name().to_owned(),
        };
        format!("left: {finding}: {state}")
    }

    fn note(&self, finding: &FindingId) -> Result<crate::findings::Noted, ApplyError> {
        self.listed
            .get(finding)
            .and_then(|listed| {
                let proposal = self.replay.queue.proposals().get(&listed.recorded_in)?;
                noted(&(self.held)(&proposal.body)?, &listed.review, listed.number)
            })
            .ok_or_else(|| ApplyError::NoNote(finding.clone()))
    }

    fn notes(&self, cause: &str) -> Vec<&Row<'text>> {
        self.rows
            .iter()
            .filter(|row| row.cause == Some(cause))
            .filter(|row| self.patched(row).in_look())
            .collect()
    }

    fn body(&self, said: &str, notes: &[&Row<'text>]) -> Result<String, ApplyError> {
        let mut body = format!("{}{NOTES}", said.trim_end());
        for row in notes {
            let block = self.note(&row.finding)?.block;
            body.push_str(&format!("{}\n{block}\n", heading(&row.finding)));
        }
        Ok(body)
    }

    fn from(&self, notes: &[&Row<'text>], task: &TaskId) -> Vec<TaskId> {
        let mut seen = BTreeSet::new();
        notes
            .iter()
            .filter_map(|row| self.listed.get(&row.finding))
            .map(|listed| &listed.task)
            .chain([task])
            .filter(|task| seen.insert(*task))
            .cloned()
            .collect()
    }

    fn proposals(
        &self,
        project: &str,
        task: &TaskId,
        said: &BTreeMap<String, String>,
    ) -> Result<Vec<ApplyStep>, ApplyError> {
        let mut steps = Vec::new();
        for planned in self
            .planned
            .iter()
            .filter(|planned| planned.state.is_none())
        {
            let cause = &planned.cause;
            let notes = self.notes(cause.slug);
            if notes.is_empty() {
                continue;
            }
            let text = said.get(cause.slug).map_or("", String::as_str);
            let fields = Fields {
                kind: Some(ProposalKind::Work),
                project: Some(project.to_owned()),
                summary: Some(cause.summary.to_owned()),
                priority: cause.priority.parse().ok(),
                size: ProposalSize::from_name(cause.size),
                path: Some(cause.path.to_owned()),
                after: cause.after.map(|after| vec![after.to_owned()]),
                from: Some(self.from(&notes, task)),
                ..Fields::default()
            };
            steps.push(ApplyStep::Propose {
                proposal: planned.id.clone(),
                fields: Box::new(fields),
                body: self.body(text, &notes)?,
            });
        }
        Ok(steps)
    }

    fn fates(&self) -> Vec<ApplyStep> {
        let due = |row: &&Row<'text>| match self.standing(row) {
            Standing::Due => true,
            Standing::Made | Standing::Left(_) => false,
        };
        let patches = self.rows.iter().filter(|row| row.cause.is_some());
        let drops = self.rows.iter().filter(|row| row.cause.is_none());
        patches
            .chain(drops)
            .filter(due)
            .map(|row| {
                let planned = row.cause.and_then(|cause| self.planned(cause));
                ApplyStep::Triage {
                    finding: row.finding.clone(),
                    fate: planned.map_or(FindingFate::Drop, |_| FindingFate::Patch),
                    proposal: planned.map(|planned| planned.id.clone()),
                    pattern: row.pattern.map(str::to_owned),
                }
            })
            .collect()
    }

    fn approvals(
        &self,
        task: &TaskId,
        said: &BTreeMap<String, String>,
    ) -> Result<Vec<ApplyStep>, ApplyError> {
        let mut steps = Vec::new();
        let proposed = self
            .planned
            .iter()
            .filter(|planned| planned.state == Some(ProposalState::Proposed));
        for planned in proposed {
            let slug = planned.cause.slug;
            let proposal = planned.id.clone();
            let notes = self.notes(slug);
            if notes.is_empty() {
                steps.push(ApplyStep::Drop {
                    proposal,
                    reason: EMPTIED.to_owned(),
                });
                continue;
            }
            let held = self.held_notes(&proposal);
            let stale = self.rows.iter().any(|row| {
                let noted = notes.iter().any(|note| note.finding == row.finding);
                held.contains(&heading(&row.finding)) != noted
            });
            if stale {
                let text = said.get(slug).map_or("", String::as_str);
                let fields = Fields {
                    from: Some(self.from(&notes, task)),
                    ..Fields::default()
                };
                steps.push(ApplyStep::Amend {
                    proposal: proposal.clone(),
                    fields: Box::new(fields),
                    body: self.body(text, &notes)?,
                });
            }
            steps.push(ApplyStep::Approve {
                proposal,
                reason: format!("notes look {task}"),
            });
        }
        Ok(steps)
    }

    fn never_approved(&self, planned: &Planned<'text>) -> Option<String> {
        let state = match planned.state {
            Some(state @ (ProposalState::Dropped | ProposalState::Expired)) => state,
            None
            | Some(ProposalState::Proposed | ProposalState::Approved | ProposalState::Opened) => {
                return None;
            }
        };
        let held = self.replay.queue.proposals().get(&planned.id)?;
        let holds_a_note = !self.notes(planned.cause.slug).is_empty();
        (held.approval.is_none() && holds_a_note)
            .then(|| format!("left: {}: {}", planned.id, state.name()))
    }

    fn report(&self, summary: String) -> Result<String, ApplyError> {
        let mut drops: Vec<&Row<'text>> = self
            .rows
            .iter()
            .filter(|row| row.cause.is_none())
            .filter(|row| self.dropped(row).in_look())
            .collect();
        drops.sort_by_key(|row| row.ground != HARMLESS);
        let mut report = summary;
        report.push_str("## Dropped\n");
        for row in drops {
            let text: String = self
                .note(&row.finding)?
                .text
                .chars()
                .take(LINE_CUT)
                .collect();
            report.push_str(&format!(
                "{} ({}): {text}: {}\n",
                row.finding, row.ground, row.reason
            ));
        }
        Ok(report)
    }
}

fn named(project: &str, cause: &str, task: &TaskId) -> Result<ProposalId, ApplyError> {
    let task = task.as_str().to_ascii_lowercase();
    let id = if cause.starts_with(SEARCH_CAUSE) {
        format!("{project}-{cause}-{task}")
    } else {
        format!("{project}-notes-{cause}-{task}")
    };
    ProposalId::new(id.as_str()).map_err(|_| ApplyError::Id(id))
}

pub fn apply(
    replay: &Replay,
    project: &str,
    task: &TaskId,
    files: &LookFiles<'_>,
    held: Bodies<'_>,
) -> Result<Applying, ApplyError> {
    if facts(replay, task.as_str()).is_none() {
        return Err(ApplyError::NoTask(task.clone()));
    }
    let Checked {
        summary,
        rows,
        causes,
    } = parsed(project, files.list, files.rows, files.causes, &|cause| {
        files.bodies.contains_key(cause)
    })
    .map_err(ApplyError::Problems)?;
    let mut planned = Vec::new();
    for cause in causes {
        let id = named(project, cause.slug, task)?;
        let state = replay.queue.proposals().state(&id);
        if state.is_some() && !replay.queue.from(&id).contains(task) {
            return Err(ApplyError::Taken {
                from: replay.queue.from(&id).to_vec(),
                proposal: id,
            });
        }
        planned.push(Planned { cause, id, state });
    }
    let look = Planner {
        replay,
        held,
        rows,
        planned,
        listed: replay
            .findings
            .listed()
            .into_iter()
            .map(|listed| (listed.finding.clone(), listed))
            .collect(),
    };
    let mut steps = look.proposals(project, task, files.bodies)?;
    if steps.is_empty() {
        steps = look.fates();
        steps.extend(look.approvals(task, files.bodies)?);
    }
    let left = look
        .rows
        .iter()
        .filter_map(|row| match look.standing(row) {
            Standing::Left(line) => Some(line),
            Standing::Made | Standing::Due => None,
        })
        .chain(
            look.planned
                .iter()
                .filter_map(|planned| look.never_approved(planned)),
        )
        .collect();
    Ok(Applying {
        left,
        report: look.report(summary)?,
        steps,
    })
}
