use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;
use std::time::SystemTime;

use team_api::wire::{
    QueueAfter, QueueAnswer, QueueAudit, QueueFinding, QueueFindingsClock, QueueItem, QueueLeft,
    QueueLook, QueueNamed, QueueProblem, QueueReviewed, QueueRoot, QueueTask, QueueWait,
};
use team_core::bodies::{self, Changed, STORE};
use team_core::fence::{self, Holds};
use team_core::proposing::Projects;
use team_core::queue::health::health;
use team_core::queue::{self, Audit, FILE, Item, Look, OpenTask, Outside, View};
use team_core::replay::Replay;
use team_model::check::doc::{DOC, StepRow, step_rows};
use team_model::error::{Error, TeamdReason};
use team_model::event::{
    ProposalAmended, ProposalApproved, ProposalDropped, ProposalExpired, ProposalOpened,
    ProposalProposed,
};
use team_model::ids::{ProposalId, TaskId};
use team_model::proposal::Readiness;
use team_platform::Platform;
use tokio::sync::{Notify, oneshot, watch};

use crate::api::{Job, Shared, Snapshot};
use crate::posts;

const KINDS: [&str; 6] = [
    ProposalProposed::KIND,
    ProposalAmended::KIND,
    ProposalApproved::KIND,
    ProposalOpened::KIND,
    ProposalDropped::KIND,
    ProposalExpired::KIND,
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Pass {
    Read,
    Keep,
    Beat,
}

#[derive(Debug)]
pub struct Reading {
    pub projects: Projects,
    pub steps: Vec<StepRow>,
    pub pass: Pass,
    pub now: SystemTime,
}

#[derive(Debug)]
pub struct Seen {
    pub view: View,
    pub changed: Vec<Changed>,
    pub tasks: Vec<OpenTask>,
    pub reviewed: Option<QueueReviewed>,
    pub audits: Vec<Audit>,
    pub looks: Vec<(String, Look)>,
}

fn cites(
    platform: &dyn Platform,
    home: &Path,
    replay: &Replay,
) -> Result<Vec<(TaskId, ProposalId)>, Error> {
    let mut cites = Vec::new();
    for task in queue::open_tasks(replay) {
        let plan = home.join(format!("tasks/{task}/plan.md"));
        if let Some(plan) = platform.read(&plan)? {
            let cited = queue::cited(&String::from_utf8_lossy(&plan));
            cites.extend(cited.into_iter().map(|proposal| (task.clone(), proposal)));
        }
    }
    Ok(cites)
}

pub fn outside(
    platform: &dyn Platform,
    replay: &Replay,
    projects: Projects,
    now: SystemTime,
) -> Result<Outside, Error> {
    let written = platform.read(&platform.team_home()?.join(FILE))?;
    around(
        platform,
        replay,
        projects,
        Vec::new(),
        now,
        written.as_deref(),
    )
}

fn around(
    platform: &dyn Platform,
    replay: &Replay,
    projects: Projects,
    steps: Vec<StepRow>,
    now: SystemTime,
    written: Option<&[u8]>,
) -> Result<Outside, Error> {
    let home = platform.team_home()?;
    Ok(Outside {
        projects,
        cites: cites(platform, &home, replay)?,
        listed: written
            .map(|text| queue::listed(&String::from_utf8_lossy(text)))
            .unwrap_or_default(),
        store: bodies::check(platform, &home)?,
        steps,
        now,
    })
}

pub fn read(platform: &dyn Platform, replay: &Replay, reading: Reading) -> Result<Seen, Error> {
    let home = platform.team_home()?;
    let Reading {
        projects,
        steps,
        pass,
        now,
    } = reading;
    let keeps = pass != Pass::Read && fence::holds_here(platform) == Holds::Here;
    if keeps && pass == Pass::Beat {
        let mut said = |removed: &str| {
            tracing::info!("{removed} was removed: no event names it, and it is over 24 hours old");
        };
        if let Err(error) = bodies::sweep(platform, &home, replay.queue.named(), now, &mut said) {
            tracing::warn!("{STORE} was not swept of the bodies no event names: {error}");
        }
    }
    let file = home.join(FILE);
    let written = platform.read(&file)?;
    let outside = around(platform, replay, projects, steps, now, written.as_deref())?;
    let view = queue::view(replay, &outside);
    let text = view.text();
    let wanted = written.is_some() || !replay.queue.proposals().proposals().is_empty();
    if keeps && wanted && written.as_deref() != Some(text.as_bytes()) {
        platform.create_dir_all(&home.join("tasks"))?;
        platform.replace_atomically(&file, text.as_bytes())?;
    }
    let looks = view
        .looked
        .iter()
        .map(|project| (project.clone(), queue::look(replay, project)))
        .collect();
    Ok(Seen {
        looks,
        view,
        changed: outside.store.changed,
        tasks: queue::open_task_facts(replay),
        reviewed: replay.queue.reviewed().map(|reviewed| QueueReviewed {
            ts: reviewed.ts.clone(),
            handoff: reviewed.handoff.clone(),
        }),
        audits: queue::audits(replay),
    })
}

fn mark(snapshot: &Snapshot) -> Option<u64> {
    KINDS
        .iter()
        .filter_map(|kind| snapshot.kinds.get(*kind))
        .max()
        .copied()
}

pub async fn keep(shared: Arc<Shared>, beat: Arc<Notify>, mut stopping: watch::Receiver<bool>) {
    let mut appended = shared.snapshot.clone();
    let mut warned = Vec::new();
    let mut pass = Some(Pass::Keep);
    let mut kept = None;
    loop {
        if *stopping.borrow() {
            break;
        }
        let last = mark(&Arc::clone(&appended.borrow_and_update()));
        if last != kept {
            pass = pass.or(Some(Pass::Keep));
        }
        if let Some(pass) = pass.take() {
            kept = last;
            match seen(&shared, pass).await {
                Ok(seen) => said(seen, &mut warned),
                Err(error) => tracing::warn!("{FILE} could not be kept: {error}"),
            }
        }
        tokio::select! {
            changed = appended.changed() => if changed.is_err() { break },
            () = beat.notified() => pass = Some(Pass::Beat),
            _ = stopping.changed() => break,
        }
    }
}

fn said(seen: Seen, warned: &mut Vec<Changed>) {
    for changed in &seen.changed {
        if !warned.contains(changed) {
            tracing::warn!("{changed}");
        }
    }
    *warned = seen.changed;
}

async fn seen(shared: &Arc<Shared>, pass: Pass) -> Result<Seen, Error> {
    let proposed = mark(&Arc::clone(&shared.snapshot.borrow())).is_some();
    let reading = Reading {
        projects: if proposed {
            projects(shared).await
        } else {
            Ok(BTreeMap::new())
        },
        steps: if proposed && pass == Pass::Read {
            steps(shared).await
        } else {
            Vec::new()
        },
        pass,
        now: SystemTime::now(),
    };
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::Queue(reading, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

pub(crate) async fn projects(shared: &Arc<Shared>) -> Projects {
    let registry = posts::registry(shared)
        .await
        .unwrap_or_else(|error| Err(error.to_string()))?;
    Ok(registry
        .projects
        .iter()
        .map(|project| (project.name.clone(), project.triage()))
        .collect())
}

async fn steps(shared: &Arc<Shared>) -> Vec<StepRow> {
    let running = Arc::clone(&shared.platform);
    let doc = shared.code.join(DOC);
    let read = tokio::task::spawn_blocking(move || match running.read(&doc) {
        Ok(Some(text)) => step_rows(&String::from_utf8_lossy(&text)),
        Ok(None) => Err(format!("{} is missing", doc.display())),
        Err(error) => Err(error.to_string()),
    })
    .await
    .unwrap_or_else(|error| Err(error.to_string()));
    read.unwrap_or_else(|why| {
        tracing::warn!("the steps table was not read, so each step reads as undone: {why}");
        Vec::new()
    })
}

pub async fn list(shared: Arc<Shared>) -> Result<QueueAnswer, Error> {
    let seen = seen(&shared, Pass::Read).await?;
    Ok(answer(&seen, SystemTime::now()))
}

fn audit_of(audit: &Audit) -> QueueAudit {
    QueueAudit {
        task: audit.task.to_string(),
        opened: audit.opened.clone(),
        stage: audit.stage.name().to_owned(),
        done: audit.done,
        worktree: audit.worktree.clone(),
    }
}

pub(crate) fn look_of(project: &str, look: &Look) -> QueueLook {
    QueueLook {
        project: project.to_owned(),
        looks: look.looks.iter().map(audit_of).collect(),
        waiting: look.waiting,
        oldest: look.oldest.as_ref().map(|ts| ts.as_str().to_owned()),
    }
}

fn answer(seen: &Seen, now: SystemTime) -> QueueAnswer {
    let Seen {
        view,
        changed: _,
        tasks,
        reviewed,
        audits,
        looks,
    } = seen;
    let health = health(view, now);
    QueueAnswer {
        reviewed: reviewed.clone(),
        audits: audits.iter().map(audit_of).collect(),
        looks: looks
            .iter()
            .map(|(project, look)| look_of(project, look))
            .collect(),
        findings: health
            .findings
            .iter()
            .map(|finding| QueueFinding {
                kind: finding.name(),
                owner: finding.owner.as_str().to_owned(),
                proposals: texts(&finding.proposals),
                next: finding.next.clone(),
                text: finding.text.clone(),
            })
            .collect(),
        roots: health
            .roots
            .iter()
            .map(|root| QueueRoot {
                target: root.target.to_string(),
                proposals: texts(&root.proposals),
                since: root.since.as_ref().map(|since| since.as_str().to_owned()),
            })
            .collect(),
        tasks: tasks
            .iter()
            .map(|open| QueueTask {
                task: open.task.to_string(),
                projects: open.projects.clone(),
                opened: open.opened.clone(),
                unstaffed: open.unstaffed,
            })
            .collect(),
        items: view
            .items()
            .map(|item| {
                let rank = view
                    .ready
                    .iter()
                    .position(|ready| ready.id == item.id)
                    .filter(|_| item.readiness == Readiness::Ready);
                shown(item, rank.map(|index| index + 1), now)
            })
            .collect(),
        left: view
            .left
            .iter()
            .map(|(proposal, end)| QueueLeft {
                proposal: proposal.to_string(),
                task: end.task.to_string(),
                event: end.event.to_owned(),
                ts: end.ts.clone(),
            })
            .collect(),
        problems: view
            .problems
            .iter()
            .map(|found| QueueProblem {
                proposal: found.proposal.as_ref().map(ToString::to_string),
                problem: found.problem.clone(),
            })
            .collect(),
        text: view.text(),
    }
}

fn texts<T: ToString>(values: &[T]) -> Vec<String> {
    values.iter().map(ToString::to_string).collect()
}

fn shown(item: &Item, rank: Option<usize>, now: SystemTime) -> QueueItem {
    QueueItem {
        proposal: item.id.to_string(),
        kind: item.kind.as_str().to_owned(),
        state: item.state.name().to_owned(),
        readiness: item.readiness.name().to_owned(),
        rank,
        body: item.body.to_string(),
        project: item.project.clone(),
        summary: item.summary.clone(),
        proposed: item.proposed.as_str().to_owned(),
        moved: Some(item.moved.clone()),
        priority: item.priority.clone(),
        size: item.size.as_str().to_owned(),
        path: item.path.clone(),
        after: item
            .after
            .iter()
            .map(|after| QueueAfter {
                condition: after.condition.clone(),
                met: after.met,
                never: after.never,
            })
            .collect(),
        waits: item.waits.as_ref().map(|wait| QueueWait {
            text: wait.text.clone(),
            since: wait.since.as_str().to_owned(),
            days: wait.days(now),
        }),
        named: item
            .named
            .iter()
            .map(|named| QueueNamed {
                text: named.text.clone(),
                kind: named.kind.to_owned(),
                state: named.state.map(str::to_owned),
                merges: named.merges,
            })
            .collect(),
        expires: item.expires.clone(),
        findings: item.findings.as_ref().map(|clock| QueueFindingsClock {
            pending: clock.pending,
            first: clock.first.clone(),
        }),
        from: texts(&item.from),
        opened: item.opened.as_ref().map(ToString::to_string),
        takes: texts(&item.takes),
        alone: item.alone,
        guarded: item.guarded.clone(),
        citing: texts(&item.citing),
        unblocks: item.unblocks,
        reasons: item.reasons.clone(),
        problems: item.problems.clone(),
    }
}
