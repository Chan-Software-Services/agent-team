use std::fs;
use std::path::Path;

use serde_json::{Map, Value};
use team_model::ids::TaskId;
use team_model::report::{
    Body, Outcome, REPORT_SUFFIX, Report, ReviewVerdict, VERDICT_SUFFIX, Verdict, verdict_path,
};
use team_model::session::{SessionLife, TaskSession};

use super::reviewer::Reviewed;
use super::{Context, Sender, events};

#[derive(Debug, Clone, PartialEq)]
pub enum Handling {
    Append {
        task: TaskId,
        id: String,
        events: Vec<Value>,
    },
    Review(Box<Review>),
    Refused(Verdict),
}

#[derive(Debug, Clone, PartialEq)]
pub struct Review {
    pub task: TaskId,
    pub id: String,
    pub launch: TaskSession,
    pub verdict: ReviewVerdict,
}

#[must_use]
pub fn waiting(outbox: &Path) -> Vec<String> {
    let Ok(entries) = fs::read_dir(outbox) else {
        return Vec::new();
    };
    let mut ids: Vec<String> = entries
        .filter_map(Result::ok)
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_file()))
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter(|name| !name.starts_with('.') && !name.ends_with(VERDICT_SUFFIX))
        .filter_map(|name| name.strip_suffix(REPORT_SUFFIX).map(str::to_owned))
        .filter(|id| !verdict_path(outbox, id).exists())
        .collect();
    ids.sort();
    ids
}

#[must_use]
pub fn live(session: &TaskSession) -> bool {
    matches!(session.life, SessionLife::Launched | SessionLife::Resumed)
}

#[must_use]
pub fn worktree_sessions<'a>(sessions: &'a [TaskSession], worktree: &str) -> Vec<&'a TaskSession> {
    sessions
        .iter()
        .filter(|session| live(session) && session.worktree == worktree)
        .collect()
}

#[must_use]
pub fn next(task: &str, id: &str) -> String {
    if task.is_empty() {
        format!("team-next --report {id}")
    } else {
        format!("team-next {task} --report {id}")
    }
}

/// The task a verdict was handled under, which `next` wrote into its command.
#[must_use]
pub fn task_of(verdict: &Verdict) -> Option<TaskId> {
    let word = verdict.next.strip_prefix("team-next ")?.split(' ').next()?;
    TaskId::new(word).ok()
}

#[must_use]
pub fn recorded(task: &TaskId, id: &str, events: Vec<Value>) -> Verdict {
    Verdict {
        id: id.to_owned(),
        outcome: Outcome::Recorded,
        events,
        pending: Vec::new(),
        problems: Vec::new(),
        next: next(task.as_str(), id),
    }
}

#[must_use]
pub fn reviewed(task: &TaskId, id: &str, reviewed: Reviewed) -> Verdict {
    let next = next(task.as_str(), id);
    Verdict {
        id: id.to_owned(),
        outcome: Outcome::Recorded,
        events: reviewed.events,
        pending: vec![reviewed.review],
        problems: Vec::new(),
        next: if reviewed.sends_back {
            format!("{next} --sent-back <the numbers you send back, or none>")
        } else {
            next
        },
    }
}

#[must_use]
pub fn refused(task: &str, id: &str, problems: Vec<String>) -> Verdict {
    Verdict {
        id: id.to_owned(),
        outcome: Outcome::Refused,
        events: Vec::new(),
        pending: Vec::new(),
        problems,
        next: next(task, id),
    }
}

#[must_use]
pub fn handle(
    context: &Context<'_>,
    id: &str,
    bytes: &[u8],
    worktree: &str,
    candidates: &[TaskSession],
) -> Handling {
    let worktree_task = candidates
        .iter()
        .find(|session| live(session))
        .map(|session| session.task.as_str().to_owned());
    let report: Report = match serde_json::from_slice(bytes) {
        Ok(report) => report,
        Err(error) => {
            let task = worktree_task
                .or_else(|| named_task(bytes))
                .unwrap_or_default();
            return Handling::Refused(refused(
                &task,
                id,
                vec![format!("the report does not read: {error}")],
            ));
        }
    };
    let task = worktree_task.unwrap_or_else(|| report.task.clone());
    if report.id != id {
        return Handling::Refused(refused(
            &task,
            id,
            vec![format!(
                "the report's id is {}, and its file is {id}{REPORT_SUFFIX}",
                report.id
            )],
        ));
    }
    let launch = match sender(&report, candidates) {
        Found::Live(launch) => launch,
        Found::Ended(ended) => {
            let now = candidates
                .iter()
                .find(|session| live(session) && session.name() == ended.name())
                .map(|session| format!("; {} is now {}", ended.name(), session.session))
                .unwrap_or_default();
            return Handling::Refused(refused(
                &task,
                id,
                vec![format!(
                    "{} ({}) is a launch of {} that has ended, so its report is not taken{now}",
                    ended.name(),
                    ended.session,
                    ended.task
                )],
            ));
        }
        Found::Nothing => {
            return Handling::Refused(refused(
                &task,
                id,
                vec![format!(
                    "{} is no live launch of {} in {worktree}",
                    report.session, report.task
                )],
            ));
        }
    };
    if report.task != launch.task.as_str() {
        return Handling::Refused(refused(
            launch.task.as_str(),
            id,
            vec![format!(
                "the report's task is {}, and {}'s launch is of {}",
                report.task,
                launch.name(),
                launch.task
            )],
        ));
    }
    if let Body::Verdict(verdict) = &report.body {
        return Handling::Review(Box::new(Review {
            task: launch.task.clone(),
            id: id.to_owned(),
            launch: launch.clone(),
            verdict: verdict.clone(),
        }));
    }
    let from = Sender {
        role: launch.role.clone(),
        session: launch.session.clone(),
    };
    match events(context, &launch.task, &from, &report.body) {
        Ok(events) => Handling::Append {
            task: launch.task.clone(),
            id: id.to_owned(),
            events,
        },
        Err(problems) => Handling::Refused(refused(launch.task.as_str(), id, problems)),
    }
}

enum Found<'a> {
    Live(&'a TaskSession),
    Ended(&'a TaskSession),
    Nothing,
}

fn sender<'a>(report: &Report, candidates: &'a [TaskSession]) -> Found<'a> {
    let by_id = |alive: bool| {
        report.session_id.as_deref().and_then(|full| {
            candidates.iter().find(|session| {
                live(session) == alive
                    && !session.session.is_empty()
                    && full.starts_with(&session.session)
            })
        })
    };
    if let Some(launch) = by_id(true) {
        return Found::Live(launch);
    }
    if let Some(ended) = by_id(false) {
        return Found::Ended(ended);
    }
    candidates
        .iter()
        .find(|session| live(session) && session.name() == report.session)
        .map_or(Found::Nothing, Found::Live)
}

fn named_task(bytes: &[u8]) -> Option<String> {
    let value: Value = serde_json::from_slice(bytes).ok()?;
    let task = value.get("task")?.as_str()?;
    TaskId::new(task).ok().map(|task| task.as_str().to_owned())
}

#[must_use]
pub fn event_line(event: &Value, id: &str, ts: &str) -> String {
    let mut line = Map::new();
    line.insert("ts".to_owned(), Value::from(ts));
    if let Some(fields) = event.as_object() {
        line.extend(
            fields
                .iter()
                .filter(|(key, _)| key.as_str() != "ts" && key.as_str() != "report_id")
                .map(|(key, value)| (key.clone(), value.clone())),
        );
    }
    line.insert("report_id".to_owned(), Value::from(id));
    Value::Object(line).to_string()
}
