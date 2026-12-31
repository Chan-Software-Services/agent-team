use std::cell::RefCell;
use std::collections::BTreeMap;
use std::path::Path;

use jiff::Timestamp;
use team_api::client::{Client, ClientError};
use team_api::wire::{FindingsApplyRequest, FindingsApplyStep, QueueLook};
use team_core::queue;
use team_model::error::ItemReason;
use team_model::ids::TaskId;

use crate::queue_audit::{opened, running};
use crate::queue_list::Finding;
use crate::queue_review::{Basis, Turn, stamp, turn};

pub const NEXT: &str = "run the notes-look skill";

enum Said<'a> {
    Open { task: &'a str, opened: &'a str },
    Empty,
    Held { turn: Turn, oldest: &'a str },
}

fn said<'a>(reading: Option<Timestamp>, look: &'a QueueLook, now: Timestamp) -> Said<'a> {
    if let Some(open) = look
        .looks
        .iter()
        .filter(|look| running(look))
        .max_by_key(|look| opened(look))
    {
        return Said::Open {
            task: &open.task,
            opened: &open.opened,
        };
    }
    let Some(oldest) = look.oldest.as_deref() else {
        return Said::Empty;
    };
    let anchor = look
        .looks
        .iter()
        .filter_map(opened)
        .chain(oldest.parse().ok())
        .max();
    match turn(reading, anchor, now) {
        Some(turn) => Said::Held { turn, oldest },
        None => Said::Empty,
    }
}

#[must_use]
pub fn line(reading: Option<Timestamp>, look: &QueueLook, now: Timestamp) -> String {
    let waiting = look.waiting;
    match said(reading, look, now) {
        Said::Open { task, opened } => format!("notes look open: {task}, opened {opened}"),
        Said::Empty => "notes look not due: no note waits".to_owned(),
        Said::Held { turn, .. } if turn.due => {
            let last = look
                .looks
                .iter()
                .max_by_key(|look| opened(look))
                .map_or_else(
                    || "no look yet".to_owned(),
                    |last| format!("last look {}, opened {}", last.task, last.opened),
                );
            let since = stamp(turn.since);
            format!("notes look due since {since}: {waiting} notes wait ({last})")
        }
        Said::Held { turn, oldest } => {
            let next = stamp(turn.next);
            let after = match turn.basis {
                Basis::Reset => format!("the next look after the reset at {next}"),
                Basis::Weekly => format!("the next from {next} (no quota reading)"),
            };
            format!("notes look not due: {waiting} notes wait, the oldest from {oldest}; {after}")
        }
    }
}

#[must_use]
pub fn finding(reading: Option<Timestamp>, look: &QueueLook, now: Timestamp) -> Option<Finding> {
    let Said::Held { turn, .. } = said(reading, look, now) else {
        return None;
    };
    let project = &look.project;
    let since = stamp(turn.since);
    let waiting = look.waiting;
    turn.due.then(|| Finding {
        task: None,
        kind: "notes-look-due".to_owned(),
        session: Some(project.clone()),
        name: None,
        next: NEXT.to_owned(),
        text: format!("notes look due for {project} since {since}: {waiting} notes wait: {NEXT}"),
    })
}

fn refused(why: String) -> ClientError {
    ClientError::local(ItemReason::FindingsRefused(why))
}

struct Files {
    list: String,
    rows: String,
    causes: String,
    bodies: BTreeMap<String, String>,
}

fn files(project: &str, directory: &Path) -> Result<(Files, Result<String, String>), ClientError> {
    let read = |name: &str| {
        let path = directory.join(name);
        std::fs::read(&path)
            .map(|bytes| String::from_utf8_lossy(&bytes).into_owned())
            .map_err(|error| refused(format!("cannot read {}: {error}", path.display())))
    };
    let (list, rows, causes) = (read("list.tsv")?, read("rows.tsv")?, read("causes.tsv")?);
    let bodies = RefCell::new(BTreeMap::new());
    let has_body = |cause: &str| {
        read(&format!("causes/{cause}.md"))
            .map(|body| bodies.borrow_mut().insert(cause.to_owned(), body))
            .is_ok()
    };
    let checked = queue::check(project, &list, &rows, &causes, &has_body).map_err(|problems| {
        problems
            .iter()
            .map(|problem| format!("{problem}\n"))
            .collect()
    });
    let files = Files {
        list,
        rows,
        causes,
        bodies: bodies.into_inner(),
    };
    Ok((files, checked))
}

pub fn check(project: &str, directory: &Path) -> Result<(String, u8), ClientError> {
    Ok(match files(project, directory)?.1 {
        Ok(summary) => (summary, 0),
        Err(problems) => (problems, 1),
    })
}

fn send(client: &Client, step: &FindingsApplyStep) -> Result<(), ClientError> {
    match step {
        FindingsApplyStep::Propose(request) => client.queue_propose(request).map(drop),
        FindingsApplyStep::Triage(request) => client.findings_triage(request).map(drop),
        FindingsApplyStep::Amend(request) => client.queue_amend(request).map(drop),
        FindingsApplyStep::Approve(request) => client.queue_approve(request).map(drop),
        FindingsApplyStep::Drop(request) => client.queue_drop(request).map(drop),
    }
}

pub fn apply(
    client: &Client,
    project: String,
    task: &TaskId,
    directory: &Path,
) -> Result<(String, u8), ClientError> {
    let (files, checked) = files(&project, directory)?;
    if let Err(problems) = checked {
        return Ok((problems, 1));
    }
    let request = FindingsApplyRequest {
        project,
        task: task.to_string(),
        list: files.list,
        rows: files.rows,
        causes: files.causes,
        bodies: files.bodies,
    };
    let mut sent = Vec::new();
    let mut refusal = None;
    loop {
        let planned = client.findings_apply(&request)?;
        if planned.steps.is_empty() {
            let code = u8::from(!planned.left.is_empty());
            let left: String = planned
                .left
                .iter()
                .map(|line| format!("{line}\n"))
                .collect();
            return Ok((left + &planned.report, code));
        }
        if planned.steps == sent {
            return Err(
                refusal.unwrap_or_else(|| refused("teamd planned the same steps again".to_owned()))
            );
        }
        refusal = planned
            .steps
            .iter()
            .try_for_each(|step| send(client, step))
            .err();
        sent = planned.steps;
    }
}

#[cfg(test)]
mod tests {
    use team_api::wire::QueueAudit;
    use team_model::memory::due::Stage;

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

    fn waiting(notes: usize, oldest: Option<&str>, looks: &[QueueAudit]) -> QueueLook {
        QueueLook {
            project: "proj".to_owned(),
            looks: looks.to_vec(),
            waiting: notes,
            oldest: oldest.map(ToOwned::to_owned),
        }
    }

    fn said(reading: Option<&str>, look: &QueueLook, now: &str) -> String {
        line(reading.map(at), look, at(now))
    }

    fn noted(oldest: &str, looks: &[QueueAudit]) -> QueueLook {
        waiting(2, Some(oldest), looks)
    }

    #[test]
    fn a_first_look_is_due_once_a_note_is_older_than_the_reset() {
        assert_eq!(
            said(Some(RESET), &noted("2026-12-17T08:59:59Z", &[]), NOW),
            "notes look due since 2026-12-17T09:00:00Z: 2 notes wait (no look yet)"
        );
        assert_eq!(
            said(Some(RESET), &noted(RESET, &[]), NOW),
            "notes look not due: 2 notes wait, the oldest from 2026-12-17T09:00:00Z; the next look after the reset at 2026-12-24T09:00:00Z"
        );
    }

    #[test]
    fn a_look_opened_after_the_reset_holds_the_next_back_and_one_before_it_does_not() {
        let old = "2026-12-10T08:00:00Z";
        let before = opened_at("T7", "2026-12-17T08:59:59Z", Stage::Closed);
        assert_eq!(
            said(Some(RESET), &noted(old, std::slice::from_ref(&before)), NOW),
            "notes look due since 2026-12-17T09:00:00Z: 2 notes wait (last look T7, opened 2026-12-17T08:59:59Z)"
        );
        let after = opened_at("T9", "2026-12-17T10:00:00Z", Stage::Closed);
        assert_eq!(
            said(Some(RESET), &noted(old, &[after, before]), NOW),
            "notes look not due: 2 notes wait, the oldest from 2026-12-10T08:00:00Z; the next look after the reset at 2026-12-24T09:00:00Z"
        );
    }

    #[test]
    fn with_no_waiting_note_no_look_is_due() {
        let last = [opened_at("T7", "2026-12-01T08:00:00Z", Stage::Closed)];
        for reading in [Some(RESET), None] {
            assert_eq!(
                said(reading, &waiting(0, None, &last), NOW),
                "notes look not due: no note waits"
            );
        }
    }

    #[test]
    fn an_open_look_is_named_and_none_is_due() {
        let looks = [
            opened_at("T7", "2026-12-01T08:00:00Z", Stage::Closed),
            opened_at("T9", "2026-12-10T08:00:00Z", Stage::Open),
        ];
        let open = "notes look open: T9, opened 2026-12-10T08:00:00Z";
        let old = "2026-12-02T08:00:00Z";
        assert_eq!(said(Some(RESET), &noted(old, &looks), NOW), open);
        assert_eq!(said(None, &noted(old, &looks), NOW), open);
        assert_eq!(said(Some(RESET), &waiting(0, None, &looks), NOW), open);
    }

    #[test]
    fn an_open_look_that_waits_on_daniel_does_not_hold_the_next_back() {
        let waits = [opened_at(
            "T9",
            "2026-12-10T08:00:00Z",
            Stage::WaitsOnDaniel,
        )];
        assert_eq!(
            said(Some(RESET), &noted("2026-12-11T08:00:00Z", &waits), NOW),
            "notes look due since 2026-12-17T09:00:00Z: 2 notes wait (last look T9, opened 2026-12-10T08:00:00Z)"
        );
    }

    #[test]
    fn with_no_reading_a_look_is_due_seven_days_after_the_later_of_the_last_look_and_the_oldest_note()
     {
        let note = "2026-12-10T08:00:00Z";
        assert_eq!(
            said(None, &noted(note, &[]), "2026-12-16T08:00:00Z"),
            "notes look not due: 2 notes wait, the oldest from 2026-12-10T08:00:00Z; the next from 2026-12-17T08:00:00Z (no quota reading)"
        );
        assert_eq!(
            said(None, &noted(note, &[]), "2026-12-18T08:00:00Z"),
            "notes look due since 2026-12-17T08:00:00Z: 2 notes wait (no look yet)"
        );
        let last = [opened_at("T9", "2026-12-12T08:00:00Z", Stage::Closed)];
        assert_eq!(
            said(None, &noted(note, &last), "2026-12-18T08:00:00Z"),
            "notes look not due: 2 notes wait, the oldest from 2026-12-10T08:00:00Z; the next from 2026-12-19T08:00:00Z (no quota reading)"
        );
        assert_eq!(
            said(None, &noted(note, &last), "2026-12-20T08:00:00Z"),
            "notes look due since 2026-12-19T08:00:00Z: 2 notes wait (last look T9, opened 2026-12-12T08:00:00Z)"
        );
    }

    #[test]
    fn only_a_due_look_is_a_finding_which_names_its_project_and_the_skill() {
        let look = noted("2026-12-10T08:00:00Z", &[]);
        assert_eq!(
            finding(Some(at(RESET)), &look, at(NOW)),
            Some(Finding {
                task: None,
                kind: "notes-look-due".to_owned(),
                session: Some("proj".to_owned()),
                name: None,
                next: "run the notes-look skill".to_owned(),
                text: "notes look due for proj since 2026-12-17T09:00:00Z: 2 notes wait: run the notes-look skill".to_owned(),
            })
        );
        assert_eq!(
            finding(Some(at(RESET)), &waiting(0, None, &[]), at(NOW)),
            None
        );
    }
}
