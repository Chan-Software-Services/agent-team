//! The notice `teamd` owes the coordinator after each report's verdict: one
//! line naming the report and the one command that takes it on.

use std::fs;
use std::path::Path;

use team_model::effect::{EffectKey, EffectState, Effects};
use team_model::report::{
    self, Body, Outcome, Report, ReviewWord, VERDICT_SUFFIX, Verdict, report_path, verdict_path,
};
use team_model::session::TaskSession;

use crate::sessions::COORDINATOR;

pub const EFFECT: &str = "session-send";
pub const TARGET: &str = COORDINATOR;
pub const REFUSED: &str = "nothing: refused, the worker was told";
/// After this many failed settles in a row, a notice waits for a new
/// coordinator session.
pub const FAILED_SETTLES: u32 = 3;
pub const SUMMARY_CHARS: usize = 200;
const CUT: &str = "...";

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
    /// The notice of a report and its verdict; `report` is `None` when the
    /// report's file does not read, as for a report refused for that.
    #[must_use]
    pub fn of(task: &str, report: Option<&Report>, verdict: &Verdict) -> Notice {
        let (outcome, command) = match verdict.outcome {
            Outcome::Recorded => ("recorded", verdict.next.as_str()),
            Outcome::Refused => ("refused", REFUSED),
        };
        let about = match report {
            Some(report) => {
                let summary = summary(&report.body);
                let kind = report.body.kind();
                let what = if summary.is_empty() {
                    kind.to_owned()
                } else {
                    format!("{kind} {summary}")
                };
                format!(" from {}: {what}", one_line(&report.session))
            }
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

#[must_use]
pub fn summary(body: &Body) -> String {
    let text = match body {
        Body::Question(question) => question.text.clone(),
        Body::Blocked(blocked) => format!("{}: {}", blocked.what, blocked.why),
        Body::AllowedWay(allowed) => match &allowed.way {
            Some(way) => format!("{}: {} (took {way})", allowed.what, allowed.why),
            None => format!("{}: {}", allowed.what, allowed.why),
        },
        Body::NeedToolkit(need) => need.name.clone(),
        Body::Paused(paused) => paused.why.clone(),
        Body::Failed(failed) => failed.why.clone(),
        Body::Injection(injection) => format!("{}: {}", injection.place, injection.what),
        Body::TicketDone(done) => match &done.line {
            Some(line) => format!("{} {line}", done.ticket),
            None => done.ticket.clone(),
        },
        Body::ReviewReady(ready) => ready.sha.clone(),
        Body::MergedBase(merged) => format!("{} at {}", merged.base, merged.sha),
        Body::Pr(pr) => pr.url.clone(),
        Body::Verdict(verdict) => format!(
            "{} on {}",
            match verdict.verdict {
                ReviewWord::Pass => "pass",
                ReviewWord::Findings => "findings",
            },
            verdict.target
        ),
        Body::Gate(gate) => format!("{} pairs", gate.pairs.len()),
        Body::Done(done) => done.report.clone(),
    };
    cut(&one_line(&text))
}

fn one_line(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn cut(text: &str) -> String {
    if text.chars().count() <= SUMMARY_CHARS {
        return text.to_owned();
    }
    let kept: String = text
        .chars()
        .take(SUMMARY_CHARS - CUT.chars().count())
        .collect();
    format!("{}{CUT}", kept.trim_end())
}

/// The notice of each verdict in `outbox`, for the task whose worktree it is,
/// oldest first.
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
            Some(Notice::of(task, report.as_ref(), &verdict))
        })
        .collect()
}

/// The notices in the outbox of each worktree `sessions` name, the ended
/// sessions' included, since a verdict's notice is owed after its sender ends.
#[must_use]
pub fn found_in(sessions: &[TaskSession]) -> Vec<Notice> {
    let mut seen: Vec<&str> = Vec::new();
    let mut notices = Vec::new();
    for session in sessions {
        if session.worktree.is_empty() || seen.contains(&session.worktree.as_str()) {
            continue;
        }
        seen.push(&session.worktree);
        notices.extend(found(
            &report::outbox(Path::new(&session.worktree)),
            session.task.as_str(),
        ));
    }
    notices
}

/// The notices with no `session-send` settled `done` of their id, by id.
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
