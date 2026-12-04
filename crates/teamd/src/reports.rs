use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use team_clock::{Clock, SystemClock};
use team_core::notice;
use team_core::reports::Context;
use team_core::reports::intake::{
    self, Caller, Handling, Review, attributed, caller, event_line, recorded, refused, reviewed,
};
use team_core::reports::reviewer::{self, Facts, Reviewed};
use team_core::reports::store::{self, Prior};
use team_core::sessions::{Listed, POLL_EVERY};
use team_core::writer::{Batch, Request};
use team_harness::listing::SessionListing;
use team_model::error::{Class, Error, Reason};
use team_model::ids::TaskId;
use team_model::report::{Report, ReviewVerdict, ReviewWord, Verdict, is_report_id};
use team_model::session::TaskSession;
use team_platform::{ProcessSpec, Stdio};
use team_vcs::vcs::Vcs;
use teamd::schedule::Notices;
use tokio::sync::{mpsc, oneshot, watch};

use crate::api::{self, Shared};
use crate::serve::{Job, SharedPlatform};
use crate::session;
use crate::vcs;

pub const WRITER: &str = "teamd";
pub const APPEND_WAIT: Duration = Duration::from_secs(30);
const FACTS_WAIT: Duration = Duration::from_secs(60);
const VERDICT_FACTS: &str = "bin/lib/verdict-facts";

/// Judges a report sent over the socket by process `pid`, as the launch whose Claude process is
/// `pid` or one of its parents, and keeps it and its verdict under the team home.
pub async fn take(shared: &Shared, pid: Option<u32>, report: Report) -> Result<Verdict, Error> {
    if !is_report_id(&report.id) {
        return Err(Error::refused(Reason::ReportIdUnsafe(report.id)));
    }
    let _judging = shared.intake.lock().await;
    let (launch, session_id, known) = launch_of(shared, pid).await?;
    let home = shared.platform.team_home()?;
    let platform = shared.platform.as_ref();
    let from = Caller {
        launch: &launch,
        session_id,
    };
    let kept = attributed(&report, &from);
    match store::prior(platform, &home, &launch.task, &kept)? {
        Prior::Judged(verdict) => return Ok(verdict),
        Prior::New => store::keep(platform, &home, &launch.task, &kept, None)?,
        Prior::Unjudged => {}
    }
    let stopped = || Error::unavailable(Reason::TeamdNotRunning(home.clone()));
    let handling = judge(shared, &report, &from, &known).await?;
    let verdict = match handling {
        Handling::Refused(verdict) => verdict,
        Handling::Append {
            task,
            id,
            events,
            problems,
        } => match append(&shared.jobs, &id, &events).await {
            Appended::Done => recorded(&task, &id, events, problems),
            Appended::Refused(error) => refused(task.as_str(), &id, vec![error.to_string()]),
            Appended::Later(error) => return Err(error),
            Appended::Stopped => return Err(stopped()),
        },
        Handling::Review(held) => {
            let Review {
                task,
                id,
                launch,
                verdict,
            } = *held;
            match review(
                &shared.platform,
                &shared.code,
                &task,
                &launch,
                &verdict,
                &known,
            )
            .await?
            {
                Err(problems) => refused(task.as_str(), &id, problems),
                Ok(done) => match append(&shared.jobs, &id, &done.events).await {
                    Appended::Done => reviewed(&task, &id, done),
                    Appended::Refused(error) => {
                        refused(task.as_str(), &id, vec![error.to_string()])
                    }
                    Appended::Later(error) => return Err(error),
                    Appended::Stopped => return Err(stopped()),
                },
            }
        }
    };
    store::keep(platform, &home, &launch.task, &kept, Some(&verdict))?;
    Ok(verdict)
}

/// The launch process `pid` runs in, its Claude process's session id, and every launch teamd
/// knows; the session list is read again once when the last read holds no launch of `pid`.
async fn launch_of(
    shared: &Shared,
    pid: Option<u32>,
) -> Result<(TaskSession, Option<String>, Vec<TaskSession>), Error> {
    let refused = || Error::refused(Reason::ReportFromNoLaunch(pid));
    let Some(pid) = pid else {
        return Err(refused());
    };
    let platform = Arc::clone(&shared.platform);
    let ancestry = tokio::task::spawn_blocking(move || platform.ancestry(pid))
        .await
        .unwrap_or_else(|error| Err(Error::bug(Reason::RuntimeFailed(error.to_string()))))?;
    let now = std::time::Instant::now();
    for fresh in [false, true] {
        let listed = if fresh {
            api::refreshed(&shared.poll, &shared.observe, now).await?
        } else {
            api::polled(&shared.poll, &shared.observe, now).await?
        };
        let known = shared.snapshot.borrow().known.clone();
        let found = caller(&ancestry, &listings(listed), &known)
            .map(|found| (found.launch.clone(), found.session_id));
        if let Some((launch, session_id)) = found {
            return Ok((launch, session_id, known));
        }
    }
    tracing::info!("a report from process {pid} was refused: it runs in no launch");
    Err(refused())
}

fn listings(listed: Vec<Listed>) -> Vec<SessionListing> {
    listed.into_iter().map(|listed| listed.listing).collect()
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
    shared: &Shared,
    report: &Report,
    from: &Caller<'_>,
    known: &[TaskSession],
) -> Result<Handling, Error> {
    let platform = Arc::clone(&shared.platform);
    let (code, report, launch, session_id, known) = (
        shared.code.clone(),
        report.clone(),
        from.launch.clone(),
        from.session_id.clone(),
        known.to_vec(),
    );
    tokio::task::spawn_blocking(move || {
        let home = platform.team_home()?;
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
        let from = Caller {
            launch: &launch,
            session_id,
        };
        Ok(intake::handle(&context, &report, &from, &known))
    })
    .await
    .unwrap_or_else(|error| Err(Error::bug(Reason::RuntimeFailed(error.to_string()))))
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

pub async fn send_notices(
    shared: Arc<Shared>,
    mut notices: Notices,
    mut stopping: watch::Receiver<bool>,
) {
    let home = match shared.platform.team_home() {
        Ok(home) => home,
        Err(error) => {
            tracing::warn!("the notices to the coordinator stopped: {error}");
            return;
        }
    };
    let mut poll = tokio::time::interval(POLL_EVERY);
    loop {
        tokio::select! {
            _ = stopping.wait_for(|stop| *stop) => return,
            _ = poll.tick() => {}
        }
        let snapshot = Arc::clone(&shared.snapshot.borrow());
        let reading = home.clone();
        let found = match tokio::task::spawn_blocking(move || notice::found_in(&reading)).await {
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
