mod apply;
mod check;
mod list;
mod patterns;

pub use apply::{ApplyError, ApplyStep, Applying, LookFiles, apply};
pub use check::{CauseFault, LookProblem, RowFault, SMALL_CAUSE_NOTES, SearchFault, check};
pub use list::{EXPIRED_UNLOOKED_DAYS, list};
pub use patterns::{COUNTED_DAYS, DUE_TASKS};

use team_model::event::ProposalKind;
use team_model::finding::FindingState;
use team_model::ids::{ProposalId, TaskId, Ts};
use team_model::proposal::ProposalState;

use super::audits::{Audit, on_path};
use super::{Condition, facts, met};
use crate::findings::Listed;
use crate::replay::Replay;

const LOOK_PATH: &str = "notes-look";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Look {
    pub looks: Vec<Audit>,
    pub waiting: usize,
    pub oldest: Option<Ts>,
}

fn held(replay: &Replay, proposal: &ProposalId, project: &str) -> bool {
    replay.queue.project(proposal) == Some(project)
        && replay.queue.proposals().get(proposal).is_some_and(|found| {
            found.kind == ProposalKind::ReviewNotes && found.state == ProposalState::Proposed
        })
}

pub(crate) fn on_look_path(replay: &Replay, task: &TaskId) -> bool {
    facts(replay, task.as_str()).is_some_and(|(_, state)| state.path.as_str() == Some(LOOK_PATH))
}

fn pending(replay: &Replay, project: &str) -> Vec<Listed> {
    replay
        .findings
        .listed()
        .into_iter()
        .filter(|found| found.state == FindingState::Pending)
        .filter(|found| {
            let holder = found.proposal.as_ref().unwrap_or(&found.recorded_in);
            held(replay, holder, project)
        })
        .collect()
}

fn merged_since(replay: &Replay, found: &Listed) -> bool {
    let merged_after = Condition::MergedAfter(found.task.to_string(), found.review.clone());
    met(replay, "", &merged_after)
}

#[must_use]
pub fn look(replay: &Replay, project: &str) -> Look {
    let reviews: Vec<Ts> = pending(replay, project)
        .into_iter()
        .filter(|found| merged_since(replay, found))
        .map(|found| found.review)
        .collect();
    Look {
        looks: on_path(replay, LOOK_PATH, Some(project)),
        waiting: reviews.len(),
        oldest: reviews
            .into_iter()
            .min_by(|one, other| one.as_str().cmp(other.as_str())),
    }
}
