use std::path::{Path, PathBuf};

use jiff::Timestamp;
use team_api::client::ClientError;
use team_api::wire::{QueueAnswer, QueueAudit, QueueItem};
use team_core::bodies::STORE;
use team_core::queue::rows::{self, Earlier, Entry, List, Problem};
use team_model::error::ItemReason;
use team_model::memory::due::Stage;
use team_platform::Platform;

use crate::queue::read_file;
use crate::queue_list::Finding;
use crate::queue_review::{Basis, stamp, turn};

const ROWS: &str = "queue-audit/rows.tsv";

pub const NEXT: &str = "run the queue-audit skill";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Said {
    pub due: bool,
    pub line: String,
}

pub(crate) fn opened(audit: &QueueAudit) -> Option<Timestamp> {
    audit.opened.parse().ok()
}

pub(crate) fn running(audit: &QueueAudit) -> bool {
    audit.stage != Stage::Closed.name() && audit.stage != Stage::WaitsOnDaniel.name()
}

#[must_use]
pub fn audit(reading: Option<Timestamp>, audits: &[QueueAudit], now: Timestamp) -> Said {
    if let Some(open) = audits
        .iter()
        .filter(|audit| running(audit))
        .max_by_key(|audit| opened(audit))
    {
        return Said {
            due: false,
            line: format!("queue audit open: {}, opened {}", open.task, open.opened),
        };
    }
    let last = audits.iter().max_by_key(|audit| opened(audit));
    let Some(turn) = turn(reading, last.and_then(opened), now) else {
        return Said {
            due: false,
            line: "queue audit not due: no quota reading and no audit yet".to_owned(),
        };
    };
    let named = last.map_or_else(
        || "none".to_owned(),
        |last| format!("{} opened {}", last.task, last.opened),
    );
    let since = stamp(turn.since);
    let next = stamp(turn.next);
    let line = match (turn.basis, turn.due) {
        (Basis::Reset, true) => {
            format!("queue audit due since {since} (the week's reset; last audit {named})")
        }
        (Basis::Weekly, true) => {
            let after = last.map_or_else(String::new, |last| {
                format!("{} opened at {}", last.task, last.opened)
            });
            format!("queue audit due since {since} (no quota reading: 7 days after {after})")
        }
        (Basis::Reset, false) => {
            format!("queue audit not due: last audit {named}, the next after the reset at {next}")
        }
        (Basis::Weekly, false) => format!(
            "queue audit not due: last audit {named}, the next from {next} (no quota reading)"
        ),
    };
    Said {
        due: turn.due,
        line,
    }
}

#[must_use]
pub fn finding(said: &Said) -> Option<Finding> {
    said.due.then(|| Finding {
        task: None,
        kind: "queue-audit-due".to_owned(),
        session: None,
        name: None,
        next: NEXT.to_owned(),
        text: format!("{}: {NEXT}", said.line),
    })
}

fn task_dirs(platform: &dyn Platform, team_home: &Path) -> Result<Vec<String>, String> {
    let registry =
        team_platform::config::registry(platform, team_home).map_err(|error| error.to_string())?;
    let mut dirs: Vec<String> = registry
        .projects
        .into_iter()
        .map(|project| project.task_dir)
        .collect();
    dirs.sort_unstable();
    dirs.dedup();
    Ok(dirs)
}

fn rows_file(
    platform: &dyn Platform,
    team_home: &Path,
    audit: &QueueAudit,
) -> Result<PathBuf, String> {
    if audit.stage == Stage::Closed.name() {
        return Ok(team_home
            .join("tasks")
            .join(&audit.task)
            .join("scratch")
            .join(ROWS));
    }
    let Some(worktree) = &audit.worktree else {
        return Err(format!("{} has no worktree", audit.task));
    };
    task_dirs(platform, team_home)?
        .iter()
        .map(|dir| Path::new(worktree).join(dir).join(ROWS))
        .find(|file| file.is_file())
        .ok_or_else(|| format!("no task directory in {worktree} holds {ROWS}"))
}

fn earlier(platform: &dyn Platform, team_home: &Path, audits: &[QueueAudit]) -> Earlier {
    let newest = audits.iter().filter_map(opened).max();
    let Some(last) = audits
        .iter()
        .filter(|audit| audit.done && !(running(audit) && opened(audit) == newest))
        .max_by_key(|audit| opened(audit))
    else {
        return Earlier::None;
    };
    let task = last.task.clone();
    let opened = last.opened.clone();
    let read = rows_file(platform, team_home, last)
        .and_then(|file| read_file(&file).map_err(|error| error.to_string()))
        .and_then(|text| rows::verdicts(&text).map_err(|problem| problem.to_string()));
    match read {
        Ok(verdicts) => Earlier::Read {
            task,
            opened,
            verdicts,
        },
        Err(why) => Earlier::Unread { task, opened, why },
    }
}

fn entry(team_home: &Path, item: &QueueItem) -> Entry {
    let body = format!("{STORE}/{}.md", item.body);
    let bytes = std::fs::File::open(team_home.join(&body))
        .and_then(|file| file.metadata())
        .map_or(0, |facts| facts.len());
    Entry {
        item: item.proposal.clone(),
        project: item.project.clone(),
        readiness: item.readiness.clone(),
        state: item.state.clone(),
        kind: item.kind.clone(),
        priority: item.priority.to_string(),
        size: item.size.clone(),
        opened: item.opened.clone(),
        takes: item.takes.clone(),
        moved: item.moved.clone(),
        waits: item.reasons.clone(),
        body,
        bytes,
        summary: item.summary.clone(),
    }
}

pub fn list(
    platform: &dyn Platform,
    answer: &QueueAnswer,
    now: Timestamp,
) -> Result<String, ClientError> {
    let team_home = platform.team_home()?;
    Ok(rows::list(
        &stamp(now.as_second()),
        &earlier(platform, &team_home, &answer.audits),
        answer
            .items
            .iter()
            .map(|item| entry(&team_home, item))
            .collect(),
    ))
}

pub fn check(rows: &Path, against: &Path) -> Result<(String, u8), ClientError> {
    let list = List::read(&read_file(against)?).map_err(|fault| {
        ClientError::local(ItemReason::QueueRefused(format!(
            "{}: {fault}",
            against.display()
        )))
    })?;
    Ok(match rows::check(&list, &read_file(rows)?) {
        Ok(counts) => (format!("{counts}\n"), 0),
        Err(problems) => (problem_lines(&problems), 1),
    })
}

fn problem_lines(problems: &[Problem]) -> String {
    problems
        .iter()
        .map(|problem| format!("{problem}\n"))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const RESET: &str = "2026-12-17T09:00:00Z";
    const NOW: &str = "2026-12-18T12:00:00Z";

    fn at(text: &str) -> Timestamp {
        text.parse().expect("a time")
    }

    fn opened_at(task: &str, opened: &str, stage: Stage) -> QueueAudit {
        QueueAudit {
            task: task.to_owned(),
            opened: opened.to_owned(),
            stage: stage.name().to_owned(),
            done: true,
            worktree: None,
        }
    }

    fn said(reading: Option<&str>, audits: &[QueueAudit], now: &str) -> (bool, String) {
        let said = audit(reading.map(at), audits, at(now));
        (said.due, said.line)
    }

    fn line(due: bool, text: &str) -> (bool, String) {
        (due, text.to_owned())
    }

    #[test]
    fn a_first_audit_is_due_at_once_with_a_reading_and_never_without_one() {
        assert_eq!(
            said(Some(RESET), &[], NOW),
            line(
                true,
                "queue audit due since 2026-12-17T09:00:00Z (the week's reset; last audit none)"
            )
        );
        assert_eq!(
            said(None, &[], NOW),
            line(
                false,
                "queue audit not due: no quota reading and no audit yet"
            )
        );
    }

    #[test]
    fn an_audit_opened_before_the_reset_leaves_the_next_due_and_one_after_it_does_not() {
        let before = opened_at("T7", "2026-12-17T08:59:59Z", Stage::Closed);
        assert_eq!(
            said(Some(RESET), std::slice::from_ref(&before), NOW),
            line(
                true,
                "queue audit due since 2026-12-17T09:00:00Z (the week's reset; last audit T7 opened 2026-12-17T08:59:59Z)"
            )
        );
        let after = opened_at("T9", "2026-12-17T10:00:00Z", Stage::Closed);
        assert_eq!(
            said(Some(RESET), &[before, after], NOW),
            line(
                false,
                "queue audit not due: last audit T9 opened 2026-12-17T10:00:00Z, the next after the reset at 2026-12-24T09:00:00Z"
            )
        );
    }

    #[test]
    fn an_open_audit_is_named_and_none_is_due() {
        let audits = [
            opened_at("T7", "2026-12-01T08:00:00Z", Stage::Closed),
            opened_at("T9", "2026-12-10T08:00:00Z", Stage::Open),
        ];
        let open = line(false, "queue audit open: T9, opened 2026-12-10T08:00:00Z");
        assert_eq!(said(Some(RESET), &audits, NOW), open);
        assert_eq!(said(None, &audits, NOW), open);
    }

    #[test]
    fn an_open_audit_that_waits_on_daniel_counts_from_its_opening() {
        let waits = [opened_at(
            "T9",
            "2026-12-10T08:00:00Z",
            Stage::WaitsOnDaniel,
        )];
        assert_eq!(
            said(Some(RESET), &waits, NOW),
            line(
                true,
                "queue audit due since 2026-12-17T09:00:00Z (the week's reset; last audit T9 opened 2026-12-10T08:00:00Z)"
            )
        );
        assert_eq!(
            said(Some(RESET), &waits, "2026-12-10T08:30:00Z"),
            line(
                false,
                "queue audit not due: last audit T9 opened 2026-12-10T08:00:00Z, the next after the reset at 2026-12-10T09:00:00Z"
            )
        );
    }

    #[test]
    fn with_no_reading_an_audit_is_due_seven_days_after_the_last_was_opened() {
        let last = [opened_at("T9", "2026-12-10T08:00:00Z", Stage::Closed)];
        assert_eq!(
            said(None, &last, "2026-12-16T08:00:00Z"),
            line(
                false,
                "queue audit not due: last audit T9 opened 2026-12-10T08:00:00Z, the next from 2026-12-17T08:00:00Z (no quota reading)"
            )
        );
        assert_eq!(
            said(None, &last, "2026-12-18T08:00:00Z"),
            line(
                true,
                "queue audit due since 2026-12-17T08:00:00Z (no quota reading: 7 days after T9 opened at 2026-12-10T08:00:00Z)"
            )
        );
    }

    #[test]
    fn only_a_due_audit_is_a_finding_which_says_its_line_and_the_skill() {
        let due = audit(Some(at(RESET)), &[], at(NOW));
        assert_eq!(
            finding(&due),
            Some(Finding {
                task: None,
                kind: "queue-audit-due".to_owned(),
                session: None,
                name: None,
                next: "run the queue-audit skill".to_owned(),
                text: "queue audit due since 2026-12-17T09:00:00Z (the week's reset; last audit none): run the queue-audit skill".to_owned(),
            })
        );
        assert_eq!(finding(&audit(None, &[], at(NOW))), None);
    }
}
