use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use team_clock::{Clock, SystemClock};
use team_core::notice;
use team_core::reports::Context;
use team_core::reports::outbox::{
    self, Handling, Review, event_line, recorded, refused, reviewed, waiting,
};
use team_core::reports::reviewer::{self, Facts, Reviewed};
use team_core::sessions::POLL_EVERY;
use team_core::writer::{Batch, Request};
use team_model::error::{Class, Error, Reason};
use team_model::ids::TaskId;
use team_model::report::{self, ReviewVerdict, ReviewWord, Verdict, report_path, verdict_path};
use team_model::session::TaskSession;
use team_platform::watch::Watch;
use team_platform::{ProcessSpec, Stdio};
use team_vcs::vcs::Vcs;
use teamd::schedule::Notices;
use tokio::sync::{mpsc, oneshot, watch};

use crate::api::{self, Shared};
use crate::serve::{Job, SharedPlatform, Snapshot};
use crate::session;
use crate::vcs;

pub const WRITER: &str = "teamd";
const TICK: Duration = Duration::from_secs(1);
const RESCAN: Duration = Duration::from_secs(10);
pub const APPEND_WAIT: Duration = Duration::from_secs(30);
const FACTS_WAIT: Duration = Duration::from_secs(60);
const VERDICT_FACTS: &str = "bin/lib/verdict-facts";

type Outboxes = BTreeMap<String, Vec<TaskSession>>;

pub async fn watch_outboxes(
    platform: SharedPlatform,
    code: PathBuf,
    jobs: mpsc::Sender<Job>,
    mut snapshot: watch::Receiver<Arc<Snapshot>>,
    mut stopping: watch::Receiver<bool>,
) {
    let mut outboxes = Outboxes::new();
    let mut all: Vec<TaskSession> = Vec::new();
    let mut watch = Watch::new(Vec::new(), TICK);
    let mut rescan = tokio::time::interval(RESCAN);
    let mut tick = tokio::time::interval(TICK);
    loop {
        all.clone_from(&snapshot.borrow_and_update().known);
        let now = outboxes_of(&all);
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
            if !outboxes.contains_key(&worktree) {
                continue;
            }
            if !handle_outbox(&platform, &code, &jobs, &worktree, &all).await {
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
    code: &Path,
    jobs: &mpsc::Sender<Job>,
    worktree: &str,
    all: &[TaskSession],
) -> bool {
    let directory = outbox_of(worktree);
    let launches: Vec<TaskSession> = all
        .iter()
        .filter(|session| session.worktree == worktree)
        .cloned()
        .collect();
    for id in waiting(&directory) {
        let bytes = match platform.read(&report_path(&directory, &id)) {
            Ok(Some(bytes)) => bytes,
            Ok(None) => continue,
            Err(error) => {
                tracing::warn!("teamd could not read the report {id} in {worktree}: {error}");
                continue;
            }
        };
        let handling = match judge(platform, code, &id, bytes, worktree, &launches).await {
            Ok(handling) => handling,
            Err(error) => {
                tracing::warn!("the report {id} in {worktree} waits for a later try: {error}");
                continue;
            }
        };
        let verdict = match handling {
            Handling::Refused(verdict) => verdict,
            Handling::Append {
                task,
                id,
                events,
                problems,
            } => match append(jobs, &id, &events).await {
                Appended::Done => recorded(&task, &id, events, problems),
                Appended::Refused(error) => refused(task.as_str(), &id, vec![error.to_string()]),
                Appended::Later(error) => {
                    tracing::warn!("the report {id} in {worktree} waits for a later try: {error}");
                    continue;
                }
                Appended::Stopped => return false,
            },
            Handling::Review(held) => {
                let Review {
                    task,
                    id,
                    launch,
                    verdict,
                } = *held;
                match review(platform, code, &task, &launch, &verdict, all).await {
                    Ok(Err(problems)) => refused(task.as_str(), &id, problems),
                    Err(error) => {
                        tracing::warn!(
                            "the verdict {id} in {worktree} waits for a later try: {error}"
                        );
                        continue;
                    }
                    Ok(Ok(done)) => match append(jobs, &id, &done.events).await {
                        Appended::Done => reviewed(&task, &id, done),
                        Appended::Refused(error) => {
                            refused(task.as_str(), &id, vec![error.to_string()])
                        }
                        Appended::Later(error) => {
                            tracing::warn!(
                                "the report {id} in {worktree} waits for a later try: {error}"
                            );
                            continue;
                        }
                        Appended::Stopped => return false,
                    },
                }
            }
        };
        write_verdict(platform, &directory, &verdict);
    }
    true
}

async fn review(
    platform: &SharedPlatform,
    code: &Path,
    task: &TaskId,
    launch: &TaskSession,
    verdict: &ReviewVerdict,
    all: &[TaskSession],
) -> Result<Result<Reviewed, Vec<String>>, Error> {
    let home = platform.team_home()?;
    let word = match verdict.verdict {
        ReviewWord::Pass => "pass",
        ReviewWord::Findings => "findings",
    };
    let mut spec = ProcessSpec::new(code.join(VERDICT_FACTS)).args([
        task.as_str(),
        word,
        verdict.target.trim(),
    ]);
    spec.environment = vec![("TEAM_HOME".into(), home.clone().into_os_string())];
    spec.stdin = Stdio::Null;
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let running = Arc::clone(platform);
    let finished = tokio::task::spawn_blocking(move || {
        let child = running.spawn(&spec)?;
        running.finish(child, Some(FACTS_WAIT))
    })
    .await
    .unwrap_or_else(|error| Err(Error::bug(Reason::RuntimeFailed(error.to_string()))))?;
    let Some(status) = finished.status else {
        return Err(Error::unavailable(Reason::CommandTimedOut {
            command: format!("{VERDICT_FACTS} {} {word}", task.as_str()),
            limit: FACTS_WAIT,
        }));
    };
    if !status.success() {
        let said = finished.stderr.trim();
        return Ok(Err(vec![format!(
            "the reviewer's facts on {} do not read: {said}",
            task.as_str()
        )]));
    }
    let read: FactsRead = match serde_json::from_str(&finished.stdout) {
        Ok(read) => read,
        Err(error) => {
            return Ok(Err(vec![format!(
                "the reviewer's facts on {} do not read: {error}",
                task.as_str()
            )]));
        }
    };
    let heads = launch
        .brief
        .iter()
        .filter(|brief| brief.starts_with("brief") && !brief.contains('/'))
        .filter_map(|brief| {
            let path = home
                .join("tasks")
                .join(task.as_str())
                .join(format!("{brief}.json"));
            let bytes = platform.read(&path).ok().flatten()?;
            let record: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
            let head = record.pointer("/values/head")?.as_str()?.to_owned();
            Some((brief.clone(), head))
        })
        .collect();
    let facts = Facts {
        reviewers: all
            .iter()
            .filter(|session| session.task == *task && session.role == "reviewer")
            .cloned()
            .collect(),
        heads,
        apps: read.apps,
        pr_project: read.pr_project,
    };
    Ok(reviewer::verdict(launch, &facts, verdict))
}

#[derive(serde::Deserialize)]
struct FactsRead {
    apps: Vec<String>,
    pr_project: String,
}

async fn judge(
    platform: &SharedPlatform,
    code: &Path,
    id: &str,
    bytes: Vec<u8>,
    worktree: &str,
    sessions: &[TaskSession],
) -> Result<Handling, String> {
    let platform = Arc::clone(platform);
    let (code, id, worktree, sessions) = (
        code.to_path_buf(),
        id.to_owned(),
        worktree.to_owned(),
        sessions.to_vec(),
    );
    tokio::task::spawn_blocking(move || {
        let home = platform.team_home().map_err(|error| error.to_string())?;
        let github = vcs::github(Arc::clone(&platform));
        let unready;
        let vcs: &dyn Vcs = match &github {
            Ok(github) => github,
            Err(error) => {
                unready = vcs::Unready(error.clone());
                &unready
            }
        };
        let context = Context {
            platform: platform.as_ref(),
            home: &home,
            code: &code,
            vcs,
        };
        Ok(outbox::handle(&context, &id, &bytes, &worktree, &sessions))
    })
    .await
    .map_err(|error| error.to_string())?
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
