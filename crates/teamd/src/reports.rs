use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use team_clock::{Clock, SystemClock};
use team_core::ledger;
use team_core::reports::Context;
use team_core::reports::facts;
use team_core::reports::intake::{self, Caller, Handling, Review, Stamp, event_line, refused};
use team_core::reports::reviewer::{self, Facts, Reviewed};
use team_core::writer::{Batch, Request};
use team_model::error::{Class, Error, LedgerReason, Reason, ReportReason, TeamdReason};
use team_model::event::NewEvent;
use team_model::ids::TaskId;
use team_model::models::RESUMES;
use team_model::report::{Outcome, Report, ReviewVerdict, Verdict, is_report_id};
use team_model::role::Role;
use team_model::session::TaskSession;
use team_vcs::types::{
    Capabilities, ChangedFile, Login, Pr, RateLimit, Record, RecordRead, RecordWrite,
};
use team_vcs::vcs::Vcs;
use tokio::sync::{OwnedMutexGuard, mpsc, oneshot, watch};

use crate::api::{self, Found, Job, OwedRead, Shared};
use crate::post_sender;
use crate::schedule::Notices;

pub const WRITER: &str = "teamd";
pub const APPEND_WAIT: Duration = Duration::from_secs(30);

#[derive(Default)]
pub struct Intake {
    tasks: Mutex<HashMap<TaskId, TaskLock>>,
}

#[derive(Default)]
struct TaskLock {
    lock: Arc<tokio::sync::Mutex<()>>,
    users: usize,
}

impl Intake {
    pub async fn judging(&self, task: &TaskId) -> Judging<'_> {
        let lock = {
            let mut tasks = self.tasks.lock().unwrap_or_else(PoisonError::into_inner);
            let entry = tasks.entry(task.clone()).or_default();
            entry.users += 1;
            Arc::clone(&entry.lock)
        };
        let mut judging = Judging {
            intake: self,
            task: task.clone(),
            held: None,
        };
        judging.held = Some(lock.lock_owned().await);
        judging
    }
}

pub struct Judging<'intake> {
    intake: &'intake Intake,
    task: TaskId,
    held: Option<OwnedMutexGuard<()>>,
}

impl Drop for Judging<'_> {
    fn drop(&mut self) {
        drop(self.held.take());
        let mut tasks = self
            .intake
            .tasks
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if let Some(entry) = tasks.get_mut(&self.task) {
            entry.users -= 1;
            if entry.users == 0 {
                tasks.remove(&self.task);
            }
        }
    }
}

pub async fn take(shared: &Shared, pid: Option<u32>, report: Report) -> Result<Verdict, Error> {
    if !is_report_id(&report.id) {
        return Err(Error::from(ReportReason::ReportIdUnsafe(report.id)));
    }
    let (launch, session_id, known) = launch_of(shared, pid).await?;
    let _judging = shared.intake.judging(&launch.task).await;
    if let Some(Found { recorded, .. }) = api::recorded(shared, &report.id).await? {
        let same = recorded.task == launch.task.as_str()
            && recorded.session == launch.session
            && recorded.kind == report.body.kind();
        return if same {
            Ok(recorded.verdict())
        } else {
            Err(Error::from(ReportReason::ReportIdTaken(report.id)))
        };
    }
    let from = Caller {
        launch: &launch,
        session_id,
    };
    let verdict = judged(shared, &report, &from, &known).await?;
    if verdict.outcome == Outcome::Refused {
        tracing::info!(
            "report {} from {} ({}) was refused: {}",
            report.id,
            launch.name(),
            report.body.kind(),
            verdict.problems.first().map_or("", String::as_str)
        );
    }
    Ok(verdict)
}

async fn judged(
    shared: &Shared,
    report: &Report,
    from: &Caller<'_>,
    known: &[TaskSession],
) -> Result<Verdict, Error> {
    let task = &from.launch.task;
    let events = match judge(shared, report, from, known).await? {
        Handling::Refused(verdict) => return Ok(verdict),
        Handling::Append(events) => events,
        Handling::Review(held) => {
            let Review {
                task,
                id,
                launch,
                verdict,
            } = *held;
            match review(shared, &task, &launch, &verdict, known).await? {
                Err(problems) => return Ok(refused(task.as_str(), &id, problems)),
                Ok(done) => done.events,
            }
        }
    };
    let stamp = Stamp {
        id: &report.id,
        kind: report.body.kind(),
        session: &from.launch.session,
    };
    match append(&shared.jobs, &stamp, &events).await {
        Appended::Done => {}
        Appended::Refused(error) => {
            return Ok(refused(task.as_str(), &report.id, vec![error.to_string()]));
        }
        Appended::Later(error) => return Err(error),
        Appended::Stopped => {
            return Err(Error::from(TeamdReason::TeamdNotRunning(
                shared.identity.team_home.clone(),
            )));
        }
    }
    api::recorded(shared, &report.id)
        .await?
        .map(|found| found.recorded.verdict())
        .ok_or_else(|| Error::from(ReportReason::AppendedButMissing(report.id.to_string())))
}

async fn launch_of(
    shared: &Shared,
    pid: Option<u32>,
) -> Result<(TaskSession, Option<String>, Vec<TaskSession>), Error> {
    let refused = || Error::from(ReportReason::ReportFromNoLaunch(pid));
    let Some(pid) = pid else {
        return Err(refused());
    };
    if let Some(found) = post_sender::launch_under(shared, pid).await? {
        return Ok((found.launch, found.session_id, found.known));
    }
    tracing::info!("a report from process {pid} was refused: it runs in no launch");
    Err(refused())
}

async fn review(
    shared: &Shared,
    task: &TaskId,
    launch: &TaskSession,
    verdict: &ReviewVerdict,
    all: &[TaskSession],
) -> Result<Result<Reviewed, Vec<String>>, Error> {
    let platform = &shared.platform;
    let home = platform.team_home()?;
    let read = {
        let running = Arc::clone(platform);
        let held = Arc::clone(&shared.held);
        let github = Arc::clone(&shared.vcs);
        let (code, home, task, word, target) = (
            shared.code.clone(),
            home.clone(),
            task.clone(),
            verdict.verdict,
            verdict.target.trim().to_owned(),
        );
        tokio::task::spawn_blocking(move || {
            let vcs: Box<dyn Vcs> = github().unwrap_or_else(|error| Box::new(Unready(error)));
            let context = Context {
                platform: running.as_ref(),
                held: &held,
                home: &home,
                code: &code,
                vcs: vcs.as_ref(),
            };
            facts::registered(&context, &task, word, &target)
        })
        .await
        .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))
    };
    let read = match read {
        Ok(read) => read,
        Err(error) if error.class == Class::Refused => {
            return Ok(Err(vec![format!(
                "the reviewer's facts on {} do not read: {error}",
                task.as_str()
            )]));
        }
        Err(error) => return Err(error),
    };
    let record = |brief: &str| -> Option<serde_json::Value> {
        if !brief.starts_with("brief") || brief.contains('/') {
            return None;
        }
        let path = home
            .join("tasks")
            .join(task.as_str())
            .join(format!("{brief}.json"));
        let bytes = platform.read(&path).ok().flatten()?;
        serde_json::from_slice(&bytes).ok()
    };
    let heads = launch
        .brief
        .iter()
        .filter_map(|brief| {
            let worked_from = record_worked_from(brief, record)?;
            let head = worked_from.pointer("/values/head")?.as_str()?.to_owned();
            Some((brief.clone(), head))
        })
        .collect();
    let outside_scope = launch
        .brief
        .iter()
        .filter_map(|brief| Some((brief.clone(), paths_outside_scope(brief, record)?)))
        .collect();
    let facts = Facts {
        reviewers: all
            .iter()
            .filter(|session| session.task == *task && session.role == Role::Reviewer)
            .cloned()
            .collect(),
        heads,
        outside_scope,
        apps: read.apps,
        pr_project: read.pr_project,
    };
    Ok(reviewer::verdict(launch, &facts, verdict))
}

fn paths_outside_scope(
    brief: &str,
    record: impl Fn(&str) -> Option<serde_json::Value>,
) -> Option<Vec<String>> {
    let worked_from = record_worked_from(brief, record)?;
    let paths = worked_from.get("outside_scope")?.as_array()?.iter();
    Some(
        paths
            .filter_map(|path| path.as_str().map(str::to_owned))
            .collect(),
    )
}

fn record_worked_from(
    brief: &str,
    record: impl Fn(&str) -> Option<serde_json::Value>,
) -> Option<serde_json::Value> {
    let mut read = HashSet::new();
    let mut brief = brief.to_owned();
    while read.insert(brief.clone()) {
        let record = record(&brief)?;
        let template = record.get("template").and_then(serde_json::Value::as_str);
        if !template.is_some_and(|template| RESUMES.contains(&template)) {
            return Some(record);
        }
        let resumed = Path::new(record.pointer("/values/brief")?.as_str()?);
        brief = resumed.file_stem()?.to_str()?.to_owned();
    }
    None
}

async fn judge(
    shared: &Shared,
    report: &Report,
    from: &Caller<'_>,
    known: &[TaskSession],
) -> Result<Handling, Error> {
    let platform = Arc::clone(&shared.platform);
    let held = Arc::clone(&shared.held);
    let github = Arc::clone(&shared.vcs);
    let (code, report, launch, session_id, known) = (
        shared.code.clone(),
        report.clone(),
        from.launch.clone(),
        from.session_id.clone(),
        known.to_vec(),
    );
    tokio::task::spawn_blocking(move || {
        let home = platform.team_home()?;
        let vcs: Box<dyn Vcs> = github().unwrap_or_else(|error| Box::new(Unready(error)));
        let context = Context {
            platform: platform.as_ref(),
            held: &held,
            home: &home,
            code: &code,
            vcs: vcs.as_ref(),
        };
        let from = Caller {
            launch: &launch,
            session_id,
        };
        intake::handle(&context, &report, &from, &known)
    })
    .await
    .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))
}

fn outwaited(error: Error) -> Error {
    if let Reason::Ledger(LedgerReason::LedgerLockHeld(waited)) = &error.reason {
        return Error::from(LedgerReason::LedgerLockOutwaited(*waited));
    }
    error
}

enum Appended {
    Done,
    Refused(Error),
    Later(Error),
    Stopped,
}

async fn append(
    jobs: &mpsc::Sender<Job>,
    stamp: &Stamp<'_>,
    events: &[serde_json::Value],
) -> Appended {
    let ts = format!("{:.0}", SystemClock.now());
    let read: Result<Vec<NewEvent>, Error> = events
        .iter()
        .map(|event| ledger::read(&event_line(event, stamp, &ts), WRITER))
        .collect();
    let events = match read {
        Ok(events) => events,
        Err(error) => return Appended::Refused(error),
    };
    let batch = Batch {
        writer: WRITER.to_owned(),
        events,
        wait: Some(APPEND_WAIT),
        key: Some(stamp.id.to_owned()),
    };
    let (reply, answer) = oneshot::channel();
    if jobs.send(Job::AppendAll(batch, reply)).await.is_err() {
        return Appended::Stopped;
    }
    match answer.await {
        Err(_) => Appended::Stopped,
        Ok(Err(error)) if error.class == Class::Refused => Appended::Refused(error),
        Ok(Err(error)) if error.class == Class::Conflict => Appended::Later(outwaited(error)),
        Ok(Err(error)) => Appended::Later(error),
        Ok(Ok(batched)) => {
            for warning in batched
                .appended
                .iter()
                .flat_map(|appended| &appended.warnings)
            {
                tracing::info!("the report {}: {warning}", stamp.id);
            }
            Appended::Done
        }
    }
}

pub async fn send_notices(
    shared: Arc<Shared>,
    mut notices: Notices,
    mut stopping: watch::Receiver<bool>,
    every: Duration,
) {
    let mut poll = tokio::time::interval(every);
    let mut left_out_logged = HashSet::new();
    loop {
        tokio::select! {
            _ = stopping.wait_for(|stop| *stop) => return,
            _ = poll.tick() => {}
        }
        let (owed, effects, late) = match owed(&shared.jobs).await {
            None => {
                tracing::warn!("the notices to the coordinator stopped: the ledger writer stopped");
                return;
            }
            Some(Err(error)) => {
                tracing::info!("notices wait: the ledger is unread: {error}");
                continue;
            }
            Some(Ok(read)) => read,
        };
        notices.resend_late(late);
        for left_out in owed.left_out {
            if left_out_logged.insert((left_out.task.clone(), left_out.id.clone())) {
                tracing::info!(
                    "notice: {} report {:?} owes no notice: {}",
                    left_out.task,
                    left_out.id,
                    left_out.why
                );
            }
        }
        let found = owed.notices;
        if !notices.pending(&found, &effects) {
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
        let harness = Arc::clone(&shared.harness);
        let ticked = tokio::task::spawn_blocking(move || {
            let lines = match harness() {
                Ok(harness) => notices.tick(
                    SystemClock.now(),
                    &listings,
                    harness.as_ref(),
                    found,
                    effects,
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

async fn owed(jobs: &mpsc::Sender<Job>) -> Option<Result<OwedRead, Error>> {
    let (reply, answer) = oneshot::channel();
    jobs.send(Job::Owed(reply)).await.ok()?;
    answer.await.ok()
}

fn append_blocking(jobs: &mpsc::Sender<Job>, event: NewEvent) -> Result<(), Error> {
    let stopped = || Error::from(LedgerReason::WriterStopped);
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

struct Unready(Error);

impl Vcs for Unready {
    fn pr(&self, _url: &str) -> Result<Pr, Error> {
        Err(self.0.clone())
    }

    fn is_ancestor(
        &self,
        _repo_dir: &Path,
        _ancestor: &str,
        _descendant: &str,
    ) -> Result<bool, Error> {
        Err(self.0.clone())
    }

    fn adds_only_clean_merges(
        &self,
        _repo_dir: &Path,
        _from: &str,
        _to: &str,
        _base: &str,
    ) -> Result<bool, Error> {
        Err(self.0.clone())
    }

    fn rate_limit(&self) -> Result<RateLimit, Error> {
        Err(self.0.clone())
    }

    fn login(&self) -> Result<Login, Error> {
        Err(self.0.clone())
    }

    fn read_record(
        &self,
        _repo: &Path,
        _remote: &str,
        _ref_name: &str,
        _file: &str,
    ) -> Result<RecordRead, Error> {
        Err(self.0.clone())
    }

    fn write_record(
        &self,
        _repo: &Path,
        _remote: &str,
        _ref_name: &str,
        _record: Record<'_>,
    ) -> Result<RecordWrite, Error> {
        Err(self.0.clone())
    }

    fn file_at(&self, _repo: &Path, _commit: &str, _path: &str) -> Result<Vec<u8>, Error> {
        Err(self.0.clone())
    }

    fn capabilities(&self) -> Result<Capabilities, Error> {
        Err(self.0.clone())
    }

    fn origin(&self, _dir: &Path) -> Result<Option<String>, Error> {
        Err(self.0.clone())
    }

    fn main_worktree(&self, _dir: &Path) -> Result<Option<PathBuf>, Error> {
        Err(self.0.clone())
    }

    fn files(&self, _dir: &Path) -> Result<Vec<String>, Error> {
        Err(self.0.clone())
    }

    fn changed_files(
        &self,
        _repo: &Path,
        _before: &str,
        _after: &str,
        _under: &str,
    ) -> Result<Vec<ChangedFile>, Error> {
        Err(self.0.clone())
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use serde_json::json;
    use team_model::ids::TaskId;

    use std::collections::HashMap;

    use super::{Intake, paths_outside_scope};

    fn task(id: &str) -> TaskId {
        TaskId::new(id).expect("a task id")
    }

    fn held(intake: &Intake) -> usize {
        intake.tasks.lock().expect("the tasks").len()
    }

    #[test]
    fn a_resume_brief_lists_the_paths_of_the_brief_it_resumes() {
        let records = HashMap::from([
            (
                "brief-review",
                json!({"template": "reviewer-review", "outside_scope": ["src/a.rs"]}),
            ),
            (
                "brief-resume",
                json!({"template": "resume", "values": {"brief": "~/records/tasks/T7/brief-review.md"}}),
            ),
            (
                "brief-crash",
                json!({"template": "resume-crash", "values": {"brief": "brief-resume"}}),
            ),
            (
                "brief-itself",
                json!({"template": "resume", "values": {"brief": "tasks/T7/brief-itself.md"}}),
            ),
            (
                "brief-lost",
                json!({"template": "resume", "values": {"brief": "brief-gone"}}),
            ),
        ]);
        let paths = |brief| paths_outside_scope(brief, |name| records.get(name).cloned());
        for brief in ["brief-review", "brief-resume", "brief-crash"] {
            assert_eq!(paths(brief), Some(vec!["src/a.rs".to_owned()]), "{brief}");
        }
        for brief in ["brief-itself", "brief-lost", "brief-none"] {
            assert_eq!(paths(brief), None, "{brief}");
        }
    }

    #[tokio::test]
    async fn one_tasks_judging_waits_for_its_own_and_not_for_anothers() {
        let intake = Intake::default();
        let first = intake.judging(&task("T1")).await;
        let other = tokio::time::timeout(Duration::from_secs(5), intake.judging(&task("T2")))
            .await
            .expect("T2 is not held by T1");
        assert_eq!(held(&intake), 2);
        let one = task("T1");
        let waited = tokio::time::timeout(Duration::from_millis(50), intake.judging(&one));
        assert!(waited.await.is_err(), "a second judging of T1 waits");
        drop(first);
        let second = tokio::time::timeout(Duration::from_secs(5), intake.judging(&task("T1")))
            .await
            .expect("T1 once its first judging ends");
        drop((second, other));
        assert_eq!(held(&intake), 0);
    }

    #[tokio::test]
    async fn a_waiter_that_leaves_and_the_last_holder_leave_no_entry() {
        let intake = Intake::default();
        let first = intake.judging(&task("T1")).await;
        let one = task("T1");
        let left = tokio::time::timeout(Duration::from_millis(20), intake.judging(&one));
        assert!(left.await.is_err());
        assert_eq!(held(&intake), 1);
        drop(first);
        assert_eq!(held(&intake), 0);
    }
}
