use serde_json::{Map, Value};
use team_harness::listing::SessionListing;
use team_model::contract;
use team_model::ids::TaskId;
use team_model::report::{Body, Outcome, Report, ReviewVerdict, Verdict};
use team_model::session::{SessionLife, TaskSession};

use super::reviewer::{self, Reviewed};
use super::{Context, Sender, events};
use crate::sessions::listing_is;

#[derive(Debug, Clone, PartialEq)]
pub enum Handling {
    Append {
        task: TaskId,
        id: String,
        events: Vec<Value>,
        problems: Vec<String>,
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
pub fn live(session: &TaskSession) -> bool {
    matches!(session.life, SessionLife::Launched | SessionLife::Resumed)
}

#[must_use]
pub fn next(task: &str, id: &str, pending: &[Value]) -> String {
    let next = format!("team-next {task} --report {id}");
    if reviewer::sends_back(pending) {
        format!("{next} --sent-back <the numbers you send back, or none>")
    } else {
        next
    }
}

#[must_use]
pub fn recorded(task: &TaskId, id: &str, events: Vec<Value>, problems: Vec<String>) -> Verdict {
    Verdict {
        id: id.to_owned(),
        outcome: Outcome::Recorded,
        events,
        pending: Vec::new(),
        problems,
        next: next(task.as_str(), id, &[]),
    }
}

#[must_use]
pub fn reviewed(task: &TaskId, id: &str, reviewed: Reviewed) -> Verdict {
    let pending = vec![reviewed.review];
    Verdict {
        id: id.to_owned(),
        outcome: Outcome::Recorded,
        events: reviewed.events,
        next: next(task.as_str(), id, &pending),
        pending,
        problems: Vec::new(),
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
        next: next(task, id, &[]),
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Caller<'a> {
    pub launch: &'a TaskSession,
    pub session_id: Option<String>,
}

#[must_use]
pub fn caller<'a>(
    ancestry: &[u32],
    listings: &[SessionListing],
    known: &'a [TaskSession],
) -> Option<Caller<'a>> {
    ancestry.iter().find_map(|pid| {
        listings
            .iter()
            .filter(|listing| listing.pid == Some(*pid))
            .find_map(|listing| {
                let mut launches = known
                    .iter()
                    .rev()
                    .filter(|session| listing_is(listing, &session.session));
                let launch = launches
                    .clone()
                    .find(|session| live(session))
                    .or_else(|| launches.next())?;
                Some(Caller {
                    launch,
                    session_id: listing.session_id.clone(),
                })
            })
    })
}

#[must_use]
pub fn attributed(report: &Report, caller: &Caller<'_>) -> Report {
    Report {
        session: caller.launch.name(),
        session_id: caller
            .session_id
            .clone()
            .or_else(|| report.session_id.clone()),
        ..report.clone()
    }
}

#[must_use]
pub fn handle(
    context: &Context<'_>,
    report: &Report,
    caller: &Caller<'_>,
    known: &[TaskSession],
) -> Handling {
    let launch = caller.launch;
    let id = report.id.as_str();
    let refuse =
        |problem: String| Handling::Refused(refused(launch.task.as_str(), id, vec![problem]));
    if !live(launch) {
        let now = known
            .iter()
            .find(|session| live(session) && session.name() == launch.name())
            .map(|session| format!("; {} is now {}", launch.name(), session.session))
            .unwrap_or_default();
        return refuse(format!(
            "{} ({}) is a launch of {} that has ended, so its report is not taken{now}",
            launch.name(),
            launch.session,
            launch.task
        ));
    }
    if report.session != launch.name() {
        return refuse(format!(
            "the report names {}, and its sender is {} ({})",
            report.session,
            launch.name(),
            launch.session
        ));
    }
    if let Some(claimed) = report.session_id.as_deref() {
        let agrees = match caller.session_id.as_deref() {
            Some(known) => claimed == known,
            None => !launch.session.is_empty() && claimed.starts_with(&launch.session),
        };
        if !agrees {
            return refuse(format!(
                "the report names session id {claimed}, and its sender's is {}",
                caller.session_id.as_deref().unwrap_or(&launch.session)
            ));
        }
    }
    if report.task != launch.task.as_str() {
        return refuse(format!(
            "the report's task is {}, and {}'s launch is of {}",
            report.task,
            launch.name(),
            launch.task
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
        Ok(logged) => Handling::Append {
            task: launch.task.clone(),
            id: id.to_owned(),
            events: logged.events,
            problems: logged.problems,
        },
        Err(problems) => Handling::Refused(refused(launch.task.as_str(), id, problems)),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Stamp<'a> {
    pub id: &'a str,
    pub kind: &'a str,
    pub session: &'a str,
}

#[must_use]
pub fn event_line(event: &Value, stamp: &Stamp<'_>, ts: &str) -> String {
    let mut line = Map::new();
    line.insert("ts".to_owned(), Value::from(ts));
    if let Some(fields) = event.as_object() {
        line.extend(
            fields
                .iter()
                .filter(|(key, _)| {
                    key.as_str() != "ts"
                        && !contract::REPORT_FIELDS.iter().any(|(name, _)| name == key)
                })
                .map(|(key, value)| (key.clone(), value.clone())),
        );
    }
    for (name, value) in [
        (contract::REPORT_ID_FIELD.0, stamp.id),
        (contract::REPORT_KIND_FIELD.0, stamp.kind),
        (contract::REPORT_SESSION_FIELD.0, stamp.session),
    ] {
        line.insert(name.to_owned(), Value::from(value));
    }
    Value::Object(line).to_string()
}
