use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;
use std::time::SystemTime;

use serde_json::Value;
use team_api::wire::{
    PushDue, QueueAmendRequest, QueueApproveRequest, QueueChangeAnswer, QueueDropRequest,
    QueueFields, QueueProposeRequest, QueueReadyRequest, QueueSetRequest, QueueTakeRequest,
};
use team_clock::{Clock, SystemClock, Timestamp};
use team_core::bodies;
use team_core::fence::{self, Holds};
use team_core::proposing::{self, Approver, Changes, Fields, INDEX, Projects, QUEUED};
use team_core::writer::{Batch, Batched, Writer};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::event::ProposalSize;
use team_model::ids::{BodyHash, ProposalId, TaskId, Ts};
use team_model::lease::QUEUE;
use team_platform::Platform;
use tokio::sync::oneshot;

use crate::api::{Job, Shared};
use crate::asks::push_due;
use crate::posts::{self, APPEND_WAIT, WRITER, lease_refusal};
use crate::queue::{self, Pass, Reading};
use crate::words;

pub const IMPORT_KEY: &str = "import/";

#[derive(Debug)]
pub enum Change {
    Propose {
        proposal: ProposalId,
        fields: Fields,
        body: Vec<u8>,
        projects: Projects,
    },
    Amend {
        proposal: ProposalId,
        fields: Fields,
        body: Option<Vec<u8>>,
        projects: Projects,
    },
    Ready {
        proposal: ProposalId,
        projects: Projects,
        now: SystemTime,
    },
    Body(ProposalId),
    Approve {
        proposal: ProposalId,
        approver: Approver,
    },
    Drop {
        proposal: ProposalId,
        reason: String,
    },
    Take {
        task: TaskId,
        proposals: Vec<ProposalId>,
        part: bool,
    },
    Set {
        table: String,
        projects: Projects,
    },
    Tidy(Reading),
    Import,
    Expire(Timestamp),
}

#[derive(Debug, Default)]
pub struct Changed {
    pub lines: Vec<String>,
    pub problems: Vec<String>,
    pub body: Option<(BodyHash, Ts)>,
    pub push: Option<PushDue>,
}

impl Changed {
    fn pushed(&mut self, batched: &Batched) {
        let Some(due) = push_due(batched) else {
            return;
        };
        let push = self.push.get_or_insert_with(|| PushDue {
            tasks: Vec::new(),
            kinds: Vec::new(),
        });
        for task in due.tasks {
            if !push.tasks.contains(&task) {
                push.tasks.push(task);
            }
        }
        for kind in due.kinds {
            if !push.kinds.contains(&kind) {
                push.kinds.push(kind);
            }
        }
    }
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::QueueRefused(why))
}

fn proposal(text: &str) -> Result<ProposalId, Error> {
    ProposalId::new(text)
}

fn fields(given: QueueFields) -> Result<Fields, Error> {
    let kind = given
        .kind
        .map(|kind| {
            proposing::kind_of(&kind).ok_or_else(|| {
                refused(format!(
                    "kind {kind} is not {}",
                    team_model::event::ProposalKind::CHOICES.join(", ")
                ))
            })
        })
        .transpose()?;
    let size = given
        .size
        .map(|size| {
            ProposalSize::from_name(&size).ok_or_else(|| {
                refused(format!(
                    "size {size} is not {}",
                    ProposalSize::CHOICES.join(", ")
                ))
            })
        })
        .transpose()?;
    let from = given
        .from
        .map(|tasks| tasks.iter().map(TaskId::new).collect::<Result<Vec<_>, _>>())
        .transpose()?;
    let takes = given
        .takes
        .map(|ids| {
            ids.iter()
                .map(ProposalId::new)
                .collect::<Result<Vec<_>, _>>()
        })
        .transpose()?;
    Ok(Fields {
        kind,
        project: given.project,
        summary: given.summary,
        priority: given.priority,
        size,
        path: given.path,
        after: given.after,
        waits: given.waits,
        from,
        guarded: given.guarded,
        alone: given.alone,
        takes,
    })
}

pub fn wire_fields(fields: Fields) -> QueueFields {
    let Fields {
        kind,
        project,
        summary,
        priority,
        size,
        path,
        after,
        waits,
        from,
        guarded,
        alone,
        takes,
    } = fields;
    QueueFields {
        kind: kind.map(|kind| kind.as_str().to_owned()),
        project,
        summary,
        priority,
        size: size.map(|size| size.as_str().to_owned()),
        path,
        after,
        waits,
        from: from.map(|tasks| tasks.iter().map(ToString::to_string).collect()),
        guarded,
        alone,
        takes: takes.map(|ids| ids.iter().map(ToString::to_string).collect()),
    }
}

fn answered(changed: Changed) -> QueueChangeAnswer {
    QueueChangeAnswer {
        lines: changed.lines,
        problems: changed.problems,
        push: changed.push,
    }
}

pub async fn propose(
    shared: Arc<Shared>,
    request: QueueProposeRequest,
) -> Result<QueueChangeAnswer, Error> {
    let proposal = proposal(&request.proposal)?;
    let fields = fields(request.fields)?;
    lease_refusal(&shared, QUEUE).await?;
    let change = Change::Propose {
        proposal,
        fields,
        body: request.body.into_bytes(),
        projects: queue::projects(&shared).await,
    };
    run(&shared, change).await.map(answered)
}

pub async fn amend(
    shared: Arc<Shared>,
    request: QueueAmendRequest,
) -> Result<QueueChangeAnswer, Error> {
    let proposal = proposal(&request.proposal)?;
    let fields = fields(request.fields)?;
    lease_refusal(&shared, QUEUE).await?;
    let projects = if fields.project.is_some() {
        queue::projects(&shared).await
    } else {
        Ok(BTreeMap::new())
    };
    let change = Change::Amend {
        proposal,
        fields,
        body: request.body.map(String::into_bytes),
        projects,
    };
    run(&shared, change).await.map(answered)
}

pub async fn ready(
    shared: Arc<Shared>,
    request: QueueReadyRequest,
) -> Result<QueueChangeAnswer, Error> {
    let proposal = proposal(&request.proposal)?;
    lease_refusal(&shared, QUEUE).await?;
    let change = Change::Ready {
        proposal,
        projects: queue::projects(&shared).await,
        now: SystemTime::now(),
    };
    run(&shared, change).await.map(answered)
}

pub async fn approve(
    shared: Arc<Shared>,
    request: QueueApproveRequest,
) -> Result<QueueChangeAnswer, Error> {
    let proposal = proposal(&request.proposal)?;
    lease_refusal(&shared, QUEUE).await?;
    let approver = match (request.message, request.reason) {
        (Some(message), None) => {
            let Some((body, set)) = run(&shared, Change::Body(proposal.clone())).await?.body else {
                return Err(Error::from(ItemReason::ProposalNeverProposed(
                    proposal.to_string(),
                )));
            };
            let message = words::proposal_word(&shared, &message, &proposal, &set).await?;
            Approver::Daniel { message, body }
        }
        (None, Some(reason)) => Approver::Coordinator(reason),
        _ => {
            return Err(refused(format!(
                "{proposal}: an approval gives Daniel's message or the coordinator's reason, one of them"
            )));
        }
    };
    run(&shared, Change::Approve { proposal, approver })
        .await
        .map(answered)
}

pub async fn drop(
    shared: Arc<Shared>,
    request: QueueDropRequest,
) -> Result<QueueChangeAnswer, Error> {
    let proposal = proposal(&request.proposal)?;
    lease_refusal(&shared, QUEUE).await?;
    let change = Change::Drop {
        proposal,
        reason: request.reason,
    };
    run(&shared, change).await.map(answered)
}

pub async fn take(
    shared: Arc<Shared>,
    request: QueueTakeRequest,
) -> Result<QueueChangeAnswer, Error> {
    let task = TaskId::new(&request.task)?;
    let proposals = request
        .proposals
        .iter()
        .map(|id| proposal(id))
        .collect::<Result<Vec<_>, _>>()?;
    if proposals.is_empty() {
        return Err(refused(format!("{task} takes at least one proposal")));
    }
    lease_refusal(&shared, QUEUE).await?;
    let change = Change::Take {
        task,
        proposals,
        part: request.part,
    };
    run(&shared, change).await.map(answered)
}

pub async fn set(
    shared: Arc<Shared>,
    request: QueueSetRequest,
) -> Result<QueueChangeAnswer, Error> {
    lease_refusal(&shared, QUEUE).await?;
    let change = Change::Set {
        table: request.table,
        projects: queue::projects(&shared).await,
    };
    run(&shared, change).await.map(answered)
}

pub async fn tidy(shared: Arc<Shared>) -> Result<QueueChangeAnswer, Error> {
    lease_refusal(&shared, QUEUE).await?;
    let reading = Reading {
        projects: queue::projects(&shared).await,
        steps: Vec::new(),
        pass: Pass::Read,
        now: SystemTime::now(),
    };
    run(&shared, Change::Tidy(reading)).await.map(answered)
}

pub async fn import(shared: Arc<Shared>) -> Result<QueueChangeAnswer, Error> {
    lease_refusal(&shared, QUEUE).await?;
    run(&shared, Change::Import).await.map(answered)
}

pub async fn beat(shared: Arc<Shared>) {
    if posts::on_lease(&shared, fence::holds_here).await != Holds::Here {
        return;
    }
    match run(&shared, Change::Expire(SystemClock.now())).await {
        Ok(changed) => {
            for line in changed.lines {
                tracing::info!("{line}");
            }
        }
        Err(error) => tracing::warn!(
            "the proposals nobody approved in {} days were not expired: {error}",
            proposing::EXPIRE_DAYS
        ),
    }
}

async fn run(shared: &Shared, change: Change) -> Result<Changed, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::QueueChange(change, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

fn batch(events: &[Value], key: Option<String>) -> Batch {
    Batch {
        writer: WRITER.to_owned(),
        events: events.iter().map(Value::to_string).collect(),
        wait: Some(APPEND_WAIT),
        key,
    }
}

fn appended(
    platform: &dyn Platform,
    writer: &mut Writer,
    changes: Changes,
) -> Result<Changed, Error> {
    let mut changed = Changed {
        lines: changes.lines,
        ..Changed::default()
    };
    if !changes.events.is_empty() {
        let batched =
            writer.append_all_unless_gone(platform, &batch(&changes.events, None), &|| false)?;
        changed.pushed(&batched);
    }
    Ok(changed)
}

fn with_body(
    platform: &dyn Platform,
    writer: &mut Writer,
    body: &[u8],
    event: Value,
    line: String,
) -> Result<Changed, Error> {
    let batched = bodies::append(platform, writer, &[body], &batch(&[event], None), &|| false)?;
    let mut changed = Changed {
        lines: vec![line],
        ..Changed::default()
    };
    changed.pushed(&batched);
    Ok(changed)
}

pub fn changed(
    platform: &dyn Platform,
    writer: &mut Writer,
    change: Change,
    clock: &dyn Clock,
) -> Result<Changed, Error> {
    let at = Ts::new(format!("{:.0}", clock.now()))?;
    match change {
        Change::Propose {
            proposal,
            fields,
            body,
            projects,
        } => {
            let hash = BodyHash::of(&body);
            let event =
                proposing::propose(writer.replay(), &proposal, &fields, &hash, &projects, &at)?;
            with_body(
                platform,
                writer,
                &body,
                event,
                format!("proposed {proposal}"),
            )
        }
        Change::Amend {
            proposal,
            fields,
            body,
            projects,
        } => {
            let hash = body.as_deref().map(BodyHash::of);
            let Some(event) = proposing::amend(
                writer.replay(),
                &proposal,
                &fields,
                hash.as_ref(),
                &projects,
                &at,
            )?
            else {
                return match body {
                    Some(body) if bodies::restored(platform, writer.home(), &body)? => {
                        Ok(Changed {
                            lines: vec![format!(
                                "{proposal}: its missing body file is back; every field is as it was, so nothing is logged"
                            )],
                            ..Changed::default()
                        })
                    }
                    Some(_) | None => Err(proposing::unchanged(&proposal)),
                };
            };
            let line = format!("amended {proposal}");
            match body {
                Some(body) => with_body(platform, writer, &body, event, line),
                None => appended(
                    platform,
                    writer,
                    Changes {
                        events: vec![event],
                        lines: vec![line],
                    },
                ),
            }
        }
        Change::Body(proposal) => {
            let queue = &writer.replay().queue;
            Ok(Changed {
                body: queue
                    .proposals()
                    .get(&proposal)
                    .map(|known| known.body.clone())
                    .zip(queue.body_set_at(&proposal).cloned()),
                ..Changed::default()
            })
        }
        Change::Approve { proposal, approver } => {
            let event = proposing::approve(writer.replay(), &proposal, &approver, &at)?;
            let line = match &approver {
                Approver::Coordinator(_) => format!("approved {proposal} by the coordinator"),
                Approver::Daniel { message, .. } => {
                    format!("approved {proposal} on message {}", message.id())
                }
            };
            appended(
                platform,
                writer,
                Changes {
                    events: vec![event],
                    lines: vec![line],
                },
            )
        }
        Change::Ready {
            proposal,
            projects,
            now,
        } => {
            let outside = queue::outside(platform, writer.replay(), projects, now)?;
            let changes = proposing::ready(writer.replay(), &outside, &proposal, &at)?;
            appended(platform, writer, changes)
        }
        Change::Drop { proposal, reason } => {
            let event = proposing::drop(writer.replay(), &proposal, &reason, &at)?;
            appended(
                platform,
                writer,
                Changes {
                    events: vec![event],
                    lines: vec![format!("dropped {proposal}: {reason}")],
                },
            )
        }
        Change::Take {
            task,
            proposals,
            part,
        } => {
            let changes = proposing::take(writer.replay(), &task, &proposals, part, &at)?;
            appended(platform, writer, changes)
        }
        Change::Set { table, projects } => {
            let changes = proposing::set(writer.replay(), &table, &projects, &at)?;
            appended(platform, writer, changes)
        }
        Change::Tidy(reading) => {
            let seen = queue::read(platform, writer.replay(), reading)?;
            appended(platform, writer, proposing::tidy(&seen.view, &at))
        }
        Change::Import => import_all(platform, writer, &at),
        Change::Expire(now) => {
            let changes = proposing::expiries(writer.replay(), now)?;
            appended(platform, writer, changes)
        }
    }
}

fn import_all(platform: &dyn Platform, writer: &mut Writer, at: &Ts) -> Result<Changed, Error> {
    let directory = writer.home().join(QUEUED);
    let mut files: Vec<String> = platform
        .files_in(&directory)?
        .iter()
        .filter_map(|path| path.file_name().and_then(|name| name.to_str()))
        .filter(|name| name.ends_with(".md") && *name != INDEX)
        .map(str::to_owned)
        .collect();
    files.sort();
    let mut queued = proposing::Queued {
        files: files
            .iter()
            .map(|file| file.trim_end_matches(".md").to_owned())
            .collect(),
        ..proposing::Queued::default()
    };
    let mut tasks: Vec<&String> = writer.replay().lifecycles.keys().collect();
    tasks.sort();
    for task in tasks {
        let Ok(task_id) = TaskId::new(task) else {
            continue;
        };
        if task_id.is_team() {
            continue;
        }
        for path in platform.files_in(&writer.home().join("tasks").join(task).join("queued"))? {
            if let Some(name) = path.file_name().and_then(|name| name.to_str())
                && let Some(stem) = name.strip_suffix(".md")
            {
                queued
                    .taken
                    .entry(stem.to_owned())
                    .or_insert_with(|| task_id.clone());
            }
        }
    }
    let mut changed = Changed::default();
    let mut removed = Vec::new();
    for file in &files {
        let key = format!("{IMPORT_KEY}{file}");
        let path = directory.join(file);
        let text = match platform.read(&path) {
            Ok(Some(text)) => text,
            Ok(None) => continue,
            Err(error) => {
                changed.problems.push(format!(
                    "{QUEUED}/{file}: {error}, so it is not imported: fix it and run team queue import again"
                ));
                continue;
            }
        };
        let text = String::from_utf8(text).map_err(|_| "it is not UTF-8 text".to_owned());
        let replay = writer.replay();
        if replay.keys.contains_key(&key)
            || text
                .as_deref()
                .is_ok_and(|text| proposing::imported(replay, file, text))
        {
            changed
                .lines
                .push(format!("{QUEUED}/{file} was imported already"));
            removed.push(file.clone());
            continue;
        }
        let imported =
            text.and_then(|text| proposing::import(writer.replay(), file, &text, &queued, at));
        match imported {
            Ok(imported) => {
                let batch = batch(&imported.events, Some(key));
                let batched = bodies::append(platform, writer, &[&imported.body], &batch, &|| false)?;
                changed.pushed(&batched);
                changed.lines.extend(imported.lines);
                removed.push(file.clone());
            }
            Err(problem) => changed.problems.push(format!(
                "{QUEUED}/{file}: {problem}, so it is not imported: fix it and run team queue import again"
            )),
        }
    }
    for file in &removed {
        remove(platform, &directory.join(file))?;
    }
    if changed.problems.is_empty() {
        remove(platform, &directory.join(INDEX))?;
    }
    if !removed.is_empty() {
        let count = removed.len();
        changed.lines.push(format!(
            "removed {count} {} from {QUEUED}/",
            if count == 1 { "file" } else { "files" }
        ));
    }
    Ok(changed)
}

fn remove(platform: &dyn Platform, path: &Path) -> Result<(), Error> {
    if platform.read(path)?.is_some() {
        platform.remove(path)?;
    }
    Ok(())
}
