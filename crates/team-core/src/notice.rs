use std::fs;
use std::path::Path;

use crate::sessions::COORDINATOR;
use team_model::effect::{EffectKey, EffectState, Effects};
use team_model::ids::TaskId;
use team_model::report::{
    Outcome, Report, VERDICT_SUFFIX, Verdict, report_path, reports_dir, verdict_path,
};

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

/// The notice of each verdict teamd keeps in `directory`, one task's reports, oldest first.
#[must_use]
pub fn found(directory: &Path, task: &str) -> Vec<Notice> {
    let Ok(entries) = fs::read_dir(directory) else {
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
            let bytes = fs::read(verdict_path(directory, id)).ok()?;
            let verdict: Verdict = serde_json::from_slice(&bytes).ok()?;
            if verdict.id != *id {
                return None;
            }
            let report: Option<Report> = fs::read(report_path(directory, id))
                .ok()
                .and_then(|bytes| serde_json::from_slice(&bytes).ok());
            Some(Notice::of(task, report.as_ref(), &verdict))
        })
        .collect()
}

/// The notice of each verdict teamd keeps under the team home, task by task.
#[must_use]
pub fn found_in(home: &Path) -> Vec<Notice> {
    let Ok(entries) = fs::read_dir(home.join("tasks")) else {
        return Vec::new();
    };
    let mut tasks: Vec<TaskId> = entries
        .filter_map(Result::ok)
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter_map(|name| TaskId::new(name).ok())
        .collect();
    tasks.sort_by(|left, right| left.as_str().cmp(right.as_str()));
    tasks
        .iter()
        .flat_map(|task| found(&reports_dir(home, task), task.as_str()))
        .collect()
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
