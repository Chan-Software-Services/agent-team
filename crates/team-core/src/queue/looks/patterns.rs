use jiff::Timestamp;
use team_model::ids::{ProposalId, TaskId, Ts};
use team_model::lifecycle::Phase;
use team_model::proposal::{Proposal, ProposalState};

use super::super::facts;
use crate::replay::Replay;

pub const DUE_TASKS: usize = 3;
pub const COUNTED_DAYS: i64 = 28;
pub const SEARCH_CAUSE: &str = "search-";

const NEVER: &str = "-";
const STANDING: &str = "standing";
const ENDED: &str = "ended";

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) enum Search {
    Never,
    Standing {
        proposal: ProposalId,
        task: Option<TaskId>,
    },
    Ended {
        proposal: ProposalId,
        at: Ts,
        task: Option<TaskId>,
    },
}

impl Search {
    pub(super) fn stands(&self) -> bool {
        match self {
            Search::Standing { .. } => true,
            Search::Never | Search::Ended { .. } => false,
        }
    }

    fn ended(&self) -> Option<&Ts> {
        match self {
            Search::Ended { at, .. } => Some(at),
            Search::Never | Search::Standing { .. } => None,
        }
    }

    pub(super) fn text(&self) -> String {
        let (words, task) = match self {
            Search::Never => return NEVER.to_owned(),
            Search::Standing { proposal, task } => (format!("{proposal} {STANDING}"), task),
            Search::Ended { proposal, at, task } => (format!("{proposal} {ENDED} {at}"), task),
        };
        match task {
            Some(task) => format!("{words} {task}"),
            None => words,
        }
    }

    pub(super) fn read(text: &str) -> Option<Search> {
        if text == NEVER {
            return Some(Search::Never);
        }
        let words: Vec<&str> = text.split(' ').collect();
        let (proposal, state, rest) = match words.as_slice() {
            [proposal, state, rest @ ..] => (ProposalId::new(*proposal).ok()?, *state, rest),
            _ => return None,
        };
        let task = |rest: &[&str]| match rest {
            [] => Some(None),
            [task] => TaskId::new(*task).ok().map(Some),
            _ => None,
        };
        match (state, rest) {
            (STANDING, rest) => Some(Search::Standing {
                proposal,
                task: task(rest)?,
            }),
            (ENDED, [at, rest @ ..]) => Some(Search::Ended {
                proposal,
                at: Ts::new(*at).ok()?,
                task: task(rest)?,
            }),
            _ => None,
        }
    }
}

pub(super) fn counts(review: &Ts, at: &Ts, search: &Search) -> bool {
    let time = |ts: &Ts| ts.as_str().parse::<Timestamp>().ok();
    let (Some(reviewed), Some(now)) = (time(review), time(at)) else {
        return false;
    };
    !search.stands()
        && now.as_second().saturating_sub(reviewed.as_second()) <= COUNTED_DAYS * 86_400
        && search
            .ended()
            .and_then(time)
            .is_none_or(|ended| reviewed > ended)
}

pub(super) fn searched(replay: &Replay, project: &str, pattern: &str) -> Search {
    let start = format!("{project}-{SEARCH_CAUSE}{pattern}-t");
    let searches = replay.queue.proposals().proposals().iter().filter(|found| {
        found
            .id
            .as_str()
            .strip_prefix(&start)
            .is_some_and(|number| {
                !number.is_empty() && number.bytes().all(|byte| byte.is_ascii_digit())
            })
    });
    let mut last = Search::Never;
    for found in searches {
        let search = state_of(replay, found);
        if search.stands() {
            return search;
        }
        if search.ended().map(Ts::as_str) > last.ended().map(Ts::as_str) {
            last = search;
        }
    }
    last
}

fn state_of(replay: &Replay, found: &Proposal) -> Search {
    let proposal = found.id.clone();
    let task = replay.queue.opened_by(&found.id).cloned();
    match found.state {
        ProposalState::Approved => Search::Standing { proposal, task },
        ProposalState::Opened => match task.as_ref().and_then(|task| ended(replay, task)) {
            Some(at) => Search::Ended { proposal, at, task },
            None => Search::Standing { proposal, task },
        },
        ProposalState::Dropped => match replay.queue.dropped_at(&found.id) {
            Some(at) if found.approval.is_some() => Search::Ended {
                proposal,
                at: at.clone(),
                task,
            },
            Some(_) | None => Search::Never,
        },
        ProposalState::Proposed | ProposalState::Expired => Search::Never,
    }
}

pub(super) fn ended(replay: &Replay, task: &TaskId) -> Option<Ts> {
    let (facts, state) = facts(replay, task.as_str())?;
    let at = if state.phase == Phase::Merged {
        facts.merges.last()
    } else {
        facts.closed.last()
    };
    at.and_then(|at| Ts::new(at.clone()).ok())
}
