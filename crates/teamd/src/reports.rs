use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use team_clock::{Clock, SystemClock};
use team_core::reports::outbox::{self, Handling, event_line, recorded, refused, waiting};
use team_core::writer::Batch;
use team_model::error::{Class, Error};
use team_model::report::{self, Verdict, report_path, verdict_path};
use team_model::session::TaskSession;
use team_platform::watch::Watch;
use tokio::sync::{mpsc, oneshot, watch};

use crate::serve::{Job, SharedPlatform, Snapshot};

pub const WRITER: &str = "teamd";
const TICK: Duration = Duration::from_secs(1);
const RESCAN: Duration = Duration::from_secs(10);
const APPEND_WAIT: Duration = Duration::from_secs(30);

type Outboxes = BTreeMap<String, Vec<TaskSession>>;

pub async fn watch_outboxes(
    platform: SharedPlatform,
    jobs: mpsc::Sender<Job>,
    mut snapshot: watch::Receiver<Arc<Snapshot>>,
    mut stopping: watch::Receiver<bool>,
) {
    let mut outboxes = Outboxes::new();
    let mut watch = Watch::new(Vec::new(), TICK);
    let mut rescan = tokio::time::interval(RESCAN);
    let mut tick = tokio::time::interval(TICK);
    loop {
        let now = outboxes_of(&snapshot.borrow_and_update().sessions);
        let mut due: Vec<String> = Vec::new();
        if now.keys().ne(outboxes.keys()) {
            watch = Watch::new(
                now.keys().map(|worktree| outbox_of(worktree)).collect(),
                TICK,
            );
            due.extend(
                now.keys()
                    .filter(|worktree| !outboxes.contains_key(*worktree))
                    .cloned(),
            );
        }
        outboxes = now;
        tokio::select! {
            _ = stopping.wait_for(|stop| *stop) => return,
            _ = snapshot.changed() => {}
            _ = rescan.tick() => due.extend(outboxes.keys().cloned()),
            _ = tick.tick() => {
                due.extend(watch.changes().iter().filter_map(|changed| {
                    outboxes.keys().find(|worktree| outbox_of(worktree) == *changed).cloned()
                }));
            }
        }
        due.sort();
        due.dedup();
        for worktree in due {
            if *stopping.borrow() {
                return;
            }
            let Some(sessions) = outboxes.get(&worktree) else {
                continue;
            };
            if !handle_outbox(&platform, &jobs, &worktree, sessions).await {
                return;
            }
        }
    }
}

fn outbox_of(worktree: &str) -> PathBuf {
    report::outbox(Path::new(worktree))
}

fn outboxes_of(sessions: &[TaskSession]) -> Outboxes {
    let mut outboxes = Outboxes::new();
    for session in sessions.iter().filter(|session| outbox::live(session)) {
        outboxes
            .entry(session.worktree.clone())
            .or_default()
            .push(session.clone());
    }
    outboxes
}

async fn handle_outbox(
    platform: &SharedPlatform,
    jobs: &mpsc::Sender<Job>,
    worktree: &str,
    sessions: &[TaskSession],
) -> bool {
    let directory = outbox_of(worktree);
    for id in waiting(&directory) {
        let bytes = match platform.read(&report_path(&directory, &id)) {
            Ok(Some(bytes)) => bytes,
            Ok(None) => continue,
            Err(error) => {
                tracing::warn!("teamd could not read the report {id} in {worktree}: {error}");
                continue;
            }
        };
        let verdict = match outbox::handle(&id, &bytes, worktree, sessions) {
            Handling::Refused(verdict) => verdict,
            Handling::Append { task, id, events } => match append(jobs, &id, &events).await {
                Appended::Done => recorded(&task, &id, events),
                Appended::Refused(error) => refused(task.as_str(), &id, vec![error.to_string()]),
                Appended::Later(error) => {
                    tracing::warn!("the report {id} in {worktree} waits for a later try: {error}");
                    continue;
                }
                Appended::Stopped => return false,
            },
        };
        write_verdict(platform, &directory, &verdict);
    }
    true
}

enum Appended {
    Done,
    Refused(Error),
    Later(Error),
    Stopped,
}

async fn append(jobs: &mpsc::Sender<Job>, id: &str, events: &[serde_json::Value]) -> Appended {
    let ts = format!("{:.0}", SystemClock.now());
    let batch = Batch {
        writer: WRITER.to_owned(),
        events: events
            .iter()
            .map(|event| event_line(event, id, &ts))
            .collect(),
        wait: Some(APPEND_WAIT),
        key: Some(id.to_owned()),
    };
    let (reply, answer) = oneshot::channel();
    if jobs.send(Job::AppendAll(batch, reply)).await.is_err() {
        return Appended::Stopped;
    }
    match answer.await {
        Err(_) => Appended::Stopped,
        Ok(Err(error)) if error.class == Class::Refused => Appended::Refused(error),
        Ok(Err(error)) => Appended::Later(error),
        Ok(Ok(batched)) => {
            for warning in batched
                .appended
                .iter()
                .flat_map(|appended| &appended.warnings)
            {
                tracing::info!("the report {id}: {warning}");
            }
            Appended::Done
        }
    }
}

fn write_verdict(platform: &SharedPlatform, directory: &Path, verdict: &Verdict) {
    let path = verdict_path(directory, &verdict.id);
    let text = match serde_json::to_vec(verdict) {
        Ok(text) => text,
        Err(error) => {
            tracing::warn!("the verdict on {} does not write: {error}", verdict.id);
            return;
        }
    };
    if let Err(error) = platform.replace_atomically(&path, &text) {
        tracing::warn!("teamd could not write {}: {error}", path.display());
    }
}
