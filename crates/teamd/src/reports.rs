use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use team_clock::{Clock, SystemClock};
use team_core::notice;
use team_core::reports::outbox::{self, Handling, event_line, recorded, refused, waiting};
use team_core::sessions::POLL_EVERY;
use team_core::writer::Request;
use team_model::error::{Class, Error, Reason};
use team_model::report::{self, Verdict, report_path, verdict_path};
use team_model::session::TaskSession;
use team_platform::watch::Watch;
use teamd::schedule::Notices;
use tokio::sync::{mpsc, oneshot, watch};

use crate::api::{self, Shared};
use crate::serve::{Job, SharedPlatform, Snapshot};
use crate::session;

pub const WRITER: &str = "teamd";
const TICK: Duration = Duration::from_secs(1);
const RESCAN: Duration = Duration::from_secs(10);
pub const APPEND_WAIT: Duration = Duration::from_secs(30);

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
    for event in events {
        let request = Request {
            writer: WRITER.to_owned(),
            event: event_line(event, id, &ts),
            wait: Some(APPEND_WAIT),
            key: Some(id.to_owned()),
        };
        let (reply, answer) = oneshot::channel();
        if jobs.send(Job::Append(request, None, reply)).await.is_err() {
            return Appended::Stopped;
        }
        match answer.await {
            Err(_) => return Appended::Stopped,
            Ok(Err(error)) if error.class == Class::Refused => return Appended::Refused(error),
            Ok(Err(error)) => return Appended::Later(error),
            Ok(Ok(answer)) => {
                for warning in &answer.appended.warnings {
                    tracing::info!("the report {id}: {warning}");
                }
            }
        }
    }
    Appended::Done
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

/// At each session poll, sends the coordinator the notice of each verdict it
/// is owed, by the session list the poll read. The list is read only while a
/// notice or a claim is pending, so a quiet `teamd` runs no harness command.
pub async fn send_notices(
    shared: Arc<Shared>,
    mut notices: Notices,
    mut stopping: watch::Receiver<bool>,
) {
    let mut poll = tokio::time::interval(POLL_EVERY);
    loop {
        tokio::select! {
            _ = stopping.wait_for(|stop| *stop) => return,
            _ = poll.tick() => {}
        }
        let snapshot = Arc::clone(&shared.snapshot.borrow());
        let known = Arc::clone(&snapshot);
        let found = match tokio::task::spawn_blocking(move || notice::found_in(&known.known)).await
        {
            Ok(found) => found,
            Err(error) => {
                tracing::warn!("the notices to the coordinator stopped: {error}");
                return;
            }
        };
        if !notices.pending(&found, &snapshot.effects) {
            continue;
        }
        let listings: Vec<_> =
            match api::polled(&shared.poll, &shared.observe, std::time::Instant::now()).await {
                Ok(listed) => listed.into_iter().map(|listed| listed.listing).collect(),
                Err(error) => {
                    tracing::warn!("notices wait: the session list is unread: {error}");
                    continue;
                }
            };
        let jobs = shared.jobs.clone();
        let ticked = tokio::task::spawn_blocking(move || {
            let lines = match session::adapter(std::env::consts::OS) {
                Ok(harness) => notices.tick(
                    SystemClock.now(),
                    &listings,
                    &harness,
                    found,
                    snapshot.effects.clone(),
                    &mut |event| append_blocking(&jobs, event),
                ),
                Err(error) => vec![format!("notices wait: no harness: {error}")],
            };
            (notices, lines)
        })
        .await;
        match ticked {
            Ok((kept, lines)) => {
                notices = kept;
                for line in lines {
                    tracing::info!("{line}");
                }
            }
            Err(error) => {
                tracing::warn!("the notices to the coordinator stopped: {error}");
                return;
            }
        }
    }
}

fn append_blocking(jobs: &mpsc::Sender<Job>, event: String) -> Result<(), Error> {
    let stopped = || {
        Error::bug(Reason::RuntimeFailed(
            "the ledger writer stopped".to_owned(),
        ))
    };
    let request = Request {
        writer: WRITER.to_owned(),
        event,
        wait: Some(APPEND_WAIT),
        key: None,
    };
    let (reply, answer) = oneshot::channel();
    jobs.blocking_send(Job::Append(request, None, reply))
        .map_err(|_| stopped())?;
    answer.blocking_recv().map_err(|_| stopped())?.map(|_| ())
}
