use std::fs;
use std::path::Path;

use team_model::effect::{EffectKey, EffectState, Effects};
use team_model::ids::TaskId;
use team_model::report::{
    self, Outcome, Report, VERDICT_SUFFIX, Verdict, report_path, verdict_path,
};
use team_model::session::TaskSession;

use crate::reports::outbox;
use crate::sessions::COORDINATOR;

pub const EFFECT: &str = "session-send";
pub const TARGET: &str = COORDINATOR;
pub const REFUSED: &str = "nothing: refused, the worker was told";
pub const FAILED_SETTLES: u32 = 3;
const ROLE_CHARS: usize = 12;
const TICKET_CHARS: usize = 8;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Notice {
    pub task: String,
    pub id: String,
    pub text: String,
}

#[must_use]
pub fn key(id: &str) -> EffectKey {
    EffectKey {
        effect: EFFECT.to_owned(),
        target: TARGET.to_owned(),
        key: id.to_owned(),
    }
}

impl Notice {
    #[must_use]
    pub fn of(task: &str, report: Option<&Report>, verdict: &Verdict) -> Notice {
        let (outcome, command) = match verdict.outcome {
            Outcome::Recorded => ("recorded", verdict.next.as_str()),
            Outcome::Refused => ("refused", REFUSED),
        };
        let about = match report {
            Some(report) => match sender_name(&report.session) {
                Some(session) => format!(" from {session}: {}", report.body.kind()),
                None => format!(": {}", report.body.kind()),
            },
            None => ": an unreadable report".to_owned(),
        };
        Notice {
            task: task.to_owned(),
            id: verdict.id.clone(),
            text: format!(
                "{task} report {}{about} {outcome}; next: {command}",
                verdict.id
            ),
        }
    }

    #[must_use]
    pub fn key(&self) -> EffectKey {
        key(&self.id)
    }
}

/// The report's `session` when it reads as a launch's name, `T<n>-<role>` or
/// `T<n>-<role>-<ticket>`. The field is the worker's own text, and the notice
/// arrives as a turn in the coordinator's session, so any other text is left out.
fn sender_name(session: &str) -> Option<&str> {
    let mut words = session.split('-');
    TaskId::new(words.next()?).ok()?;
    let role = words.next()?;
    if role.is_empty()
        || role.len() > ROLE_CHARS
        || !role.bytes().all(|byte| byte.is_ascii_lowercase())
    {
        return None;
    }
    if let Some(ticket) = words.next()
        && (ticket.is_empty()
            || ticket.len() > TICKET_CHARS
            || !ticket.bytes().all(|byte| byte.is_ascii_alphanumeric()))
    {
        return None;
    }
    words.next().is_none().then_some(session)
}

#[must_use]
pub fn found(outbox: &Path, task: &str) -> Vec<Notice> {
    let Ok(entries) = fs::read_dir(outbox) else {
        return Vec::new();
    };
    let mut ids: Vec<String> = entries
        .filter_map(Result::ok)
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_file()))
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter(|name| !name.starts_with('.'))
        .filter_map(|name| name.strip_suffix(VERDICT_SUFFIX).map(str::to_owned))
        .collect();
    ids.sort();
    ids.iter()
        .filter_map(|id| {
            let bytes = fs::read(verdict_path(outbox, id)).ok()?;
            let verdict: Verdict = serde_json::from_slice(&bytes).ok()?;
            if verdict.id != *id {
                return None;
            }
            let report: Option<Report> = fs::read(report_path(outbox, id))
                .ok()
                .and_then(|bytes| serde_json::from_slice(&bytes).ok());
            let task = outbox::task_of(&verdict)
                .map_or_else(|| task.to_owned(), |task| task.as_str().to_owned());
            Some(Notice::of(&task, report.as_ref(), &verdict))
        })
        .collect()
}

#[must_use]
pub fn found_in(sessions: &[TaskSession]) -> Vec<Notice> {
    let mut seen: Vec<&str> = Vec::new();
    let mut notices = Vec::new();
    for session in sessions {
        if session.worktree.is_empty() || seen.contains(&session.worktree.as_str()) {
            continue;
        }
        seen.push(&session.worktree);
        let latest = sessions
            .iter()
            .rfind(|later| later.worktree == session.worktree)
            .unwrap_or(session);
        notices.extend(found(
            &report::outbox(Path::new(&session.worktree)),
            latest.task.as_str(),
        ));
    }
    notices
}

#[must_use]
pub fn owed(notices: Vec<Notice>, effects: &Effects) -> Vec<Notice> {
    let mut owed: Vec<Notice> = notices
        .into_iter()
        .filter(|notice| effects.state(&notice.key()) != Some(EffectState::Done))
        .collect();
    owed.sort_by(|left, right| left.id.cmp(&right.id));
    owed.dedup_by(|left, right| left.id == right.id);
    owed
}
