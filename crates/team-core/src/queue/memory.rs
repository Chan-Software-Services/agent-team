use jiff::civil::Date;
use team_model::ids::TaskId;
use team_model::lifecycle::{Cause, LifecycleState, Status};
use team_model::memory::due::{End, Review, Stage};

use super::{Condition, TaskFacts, facts, met};
use crate::replay::Replay;

const REVIEW_PATH: &str = "memory-review";

#[must_use]
pub fn until(replay: &Replay, text: &str, today: Date) -> End {
    let condition = Condition::of(text);
    if met(replay, &today.to_string(), &condition) {
        return End::Met;
    }
    let known = |task: &str| facts(replay, task).is_some();
    match &condition {
        Condition::Merged(task) | Condition::MergedAfter(task, _) | Condition::Phase(task, _)
            if known(task) && !shut(replay, task) =>
        {
            End::NotYet
        }
        Condition::Closed(task) if known(task) => End::NotYet,
        Condition::Date(_) => End::NotYet,
        Condition::Merged(_)
        | Condition::MergedAfter(..)
        | Condition::Phase(..)
        | Condition::Closed(_)
        | Condition::Left(_)
        | Condition::Malformed => End::Unreadable,
    }
}

fn shut(replay: &Replay, task: &str) -> bool {
    replay
        .lifecycles
        .get(task)
        .is_some_and(|state| match state.status {
            Status::Closed | Status::ClosedOwnRetro => true,
            Status::Unknown | Status::Legacy | Status::Open => false,
        })
}

#[must_use]
pub fn is_open(replay: &Replay, task: &TaskId) -> bool {
    replay
        .lifecycles
        .get(task.as_str())
        .is_some_and(|state| match state.status {
            Status::Open | Status::Legacy => true,
            Status::Unknown | Status::Closed | Status::ClosedOwnRetro => false,
        })
}

#[must_use]
pub fn open_review<'a>(replay: &'a Replay, task: &TaskId) -> Option<&'a str> {
    let (facts, state) = facts(replay, task.as_str())?;
    (is_open(replay, task) && state.path.as_str() == Some(REVIEW_PATH))
        .then_some(facts.opened.as_deref())
        .flatten()
}

#[must_use]
pub fn reviews(replay: &Replay, project: &str) -> Vec<Review> {
    replay
        .queue
        .openings
        .iter()
        .filter_map(|task| {
            let (facts, state) = facts(replay, task)?;
            let ours = facts.opened.as_deref() == Some(project)
                && state.path.as_str() == Some(REVIEW_PATH);
            ours.then(|| review(task, facts, state)).flatten()
        })
        .collect()
}

fn review(task: &str, facts: &TaskFacts, state: &LifecycleState) -> Option<Review> {
    let task = TaskId::new(task).ok()?;
    let opened = facts.opened_at.as_deref()?.get(..10)?.parse().ok()?;
    let stage = stage(facts, state)?;
    Some(Review {
        task,
        opened,
        stage,
    })
}

pub(super) fn stage(facts: &TaskFacts, state: &LifecycleState) -> Option<Stage> {
    let waits = state
        .parks
        .iter()
        .any(|park| !park.passed && park.cause.is(Cause::Ask));
    match state.status {
        Status::Closed | Status::ClosedOwnRetro => facts.planned.then_some(Stage::Closed),
        Status::Unknown | Status::Legacy | Status::Open if waits => Some(Stage::WaitsOnDaniel),
        Status::Unknown | Status::Legacy | Status::Open => Some(Stage::Open),
    }
}
