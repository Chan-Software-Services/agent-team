use team_model::ids::TaskId;
use team_model::memory::due::Stage;

use super::{facts, stage};
use crate::replay::Replay;

const AUDIT_PATH: &str = "queue-audit";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Audit {
    pub task: TaskId,
    pub opened: String,
    pub stage: Stage,
    pub done: bool,
    pub worktree: Option<String>,
}

#[must_use]
pub fn audits(replay: &Replay) -> Vec<Audit> {
    on_path(replay, AUDIT_PATH, None)
}

pub(super) fn on_path(replay: &Replay, path: &str, project: Option<&str>) -> Vec<Audit> {
    let counted: Vec<Audit> = replay
        .queue
        .openings
        .iter()
        .filter_map(|task| audit(replay, task, path, project))
        .collect();
    let newest = counted.iter().rposition(|audit| {
        audit.done && matches!(audit.stage, Stage::Closed | Stage::WaitsOnDaniel)
    });
    counted
        .into_iter()
        .enumerate()
        .filter(|(at, audit)| Some(*at) == newest || audit.stage != Stage::Closed)
        .map(|(_, audit)| audit)
        .collect()
}

pub(super) fn audit(
    replay: &Replay,
    task: &str,
    path: &str,
    project: Option<&str>,
) -> Option<Audit> {
    let (facts, state) = facts(replay, task)?;
    if state.path.as_str() != Some(path)
        || project.is_some_and(|project| facts.opened.as_deref() != Some(project))
    {
        return None;
    }
    Some(Audit {
        task: TaskId::new(task).ok()?,
        opened: facts.opened_at.clone()?,
        stage: stage(facts, state)?,
        done: facts.planned,
        worktree: facts.worktree.clone(),
    })
}
