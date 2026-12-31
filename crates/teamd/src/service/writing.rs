use std::mem;
use std::time::Duration;

use team_clock::{Clock, SystemClock};
use team_core::effects::{self, Claim, Settle, check};
use team_core::notice;
use team_core::replay::Replay;
use team_core::writer::{self, Request, Writer};
use team_model::error::Error;
use team_model::session::TaskSession;
use tokio::sync::{mpsc, oneshot};

use crate::api::{Found, Job, Publisher, SharedPlatform, VcsFactory};
use crate::inbox;
use crate::owes;
use crate::reports;

#[derive(Default)]
pub struct Standing {
    pub resend: Vec<Claim>,
    pub interrupted: Vec<Claim>,
}

pub fn reconcile(platform: &SharedPlatform, vcs: &VcsFactory, writer: &mut Writer) -> Standing {
    let standing = effects::standing(writer.replay());
    let reconciled = effects::reconcile(&standing, check, &**vcs);
    for line in &reconciled.logs {
        tracing::warn!("reconciler: {line}");
    }
    let mut machine = writer.replay().effects.as_ref().clone();
    let ts = format!("{:.0}", SystemClock.now());
    let mut interrupted = Vec::new();
    for (claim, settle) in reconciled.settles {
        let written = effects::settle(&mut machine, &claim.task, &claim.key, &settle, &ts)
            .and_then(|event| {
                writer.append(
                    platform.as_ref(),
                    &Request {
                        writer: reports::WRITER.to_owned(),
                        event,
                        wait: Some(reports::APPEND_WAIT),
                        key: None,
                    },
                )
            });
        match written {
            Ok(_) if matches!(settle, Settle::Failed(_)) => interrupted.push(claim),
            Ok(_) => {}
            Err(error) => tracing::warn!(
                "reconciler: {} {} stays claimed: its settle was not written: {error}",
                claim.task,
                claim.key
            ),
        }
    }
    Standing {
        resend: reconciled.resend,
        interrupted,
    }
}

pub struct Sinks<'a> {
    pub interrupts: &'a mpsc::UnboundedSender<Vec<Claim>>,
    pub cap: Option<Duration>,
}

pub fn write(
    platform: &SharedPlatform,
    vcs: &VcsFactory,
    mut writer: Writer,
    mut reconciled: bool,
    mut queue: mpsc::Receiver<Job>,
    published: &mut Publisher,
    sinks: &Sinks<'_>,
) {
    let (interrupts, cap) = (sinks.interrupts, sinks.cap);
    let capped = |wait: Option<Duration>| match (wait, cap) {
        (Some(wait), Some(cap)) => Some(wait.min(cap)),
        (wait, _) => wait,
    };
    let mut late = Vec::new();
    while let Some(job) = queue.blocking_recv() {
        let ready = if reconciled {
            Ok(())
        } else {
            reconcile_once_held(platform, vcs, &mut writer, published).map(|standing| {
                late = standing.resend;
                if !standing.interrupted.is_empty()
                    && interrupts.send(standing.interrupted).is_err()
                {
                    tracing::info!("teamd stops: the posts cut off open no notice");
                }
            })
        };
        reconciled = ready.is_ok();
        match job {
            Job::Append(mut request, hangup, reply) => {
                request.wait = capped(request.wait);
                let answer = ready.and_then(|()| {
                    writer.append_unless_gone(platform.as_ref(), &request, &|| {
                        reply.is_closed() || hangup.as_ref().is_some_and(|hangup| hangup.hung_up())
                    })
                });
                answered(&writer, published, &request.writer, answer, reply);
            }
            Job::AppendAll(mut batch, reply) => {
                batch.wait = capped(batch.wait);
                let answer = ready.and_then(|()| {
                    writer.append_all_unless_gone(platform.as_ref(), &batch, &|| reply.is_closed())
                });
                answered(&writer, published, &batch.writer, answer, reply);
            }
            Job::Recorded { id, reply } => {
                let answer = refreshed(platform, &mut writer, published).map(|replay| {
                    replay.reports.get(&id).map(|recorded| Found {
                        name: notice::sender(recorded, replay.sessions.all())
                            .map(TaskSession::name),
                        recorded: recorded.clone(),
                    })
                });
                if reply.send(answer).is_err() {
                    tracing::info!("a read of report {id:?} answered no one");
                }
            }
            Job::Owed(reply) => {
                let answer = refreshed(platform, &mut writer, published).map(|replay| {
                    (
                        notice::owed_in(replay),
                        replay.effects.as_ref().clone(),
                        mem::take(&mut late),
                    )
                });
                if reply.send(answer).is_err() {
                    tracing::info!("a read of the owed notices answered no one");
                }
            }
            Job::Conversations { task, reply } => {
                let answer = refreshed(platform, &mut writer, published)
                    .map(|replay| replay.conversations.of(&task).cloned());
                if reply.send(answer).is_err() {
                    tracing::info!("a read of {task}'s conversations answered no one");
                }
            }
            Job::Todos(reply) => {
                let answer =
                    refreshed(platform, &mut writer, published).map(|replay| replay.todos.clone());
                if reply.send(answer).is_err() {
                    tracing::info!("a read of the to-dos answered no one");
                }
            }
            Job::Settings(reply) => {
                let answer = refreshed(platform, &mut writer, published)
                    .map(|replay| replay.settings.clone());
                if reply.send(answer).is_err() {
                    tracing::info!("a read of the machine settings answered no one");
                }
            }
            Job::Inbox(planning, reply) => {
                let answer = refreshed(platform, &mut writer, published)
                    .map(|_| ())
                    .and_then(|()| inbox::planned(platform.as_ref(), &mut writer, planning, ready));
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a run of the inbox answered no one");
                }
            }
            Job::Owes(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| owes::changed(platform.as_ref(), &mut writer, change));
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the owes answered no one");
                }
            }
            Job::OweList(reply) => {
                let answer = refreshed(platform, &mut writer, published)
                    .map(|_| ())
                    .map(|()| owes::listed(platform.as_ref(), &mut writer, ready));
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a read of the owes answered no one");
                }
            }
            Job::Findings(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| {
                        crate::findings::changed(
                            platform.as_ref(),
                            &mut writer,
                            change,
                            &SystemClock,
                        )
                    });
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the findings answered no one");
                }
            }
            Job::Consults(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| {
                        crate::consults::changed(
                            platform.as_ref(),
                            &mut writer,
                            change,
                            &SystemClock,
                        )
                    });
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the consults answered no one");
                }
            }
            Job::QueueChange(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| {
                        crate::queue_verbs::changed(
                            platform.as_ref(),
                            &mut writer,
                            change,
                            &SystemClock,
                        )
                    });
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the queue answered no one");
                }
            }
            Job::Queue(reading, reply) => {
                let answer = refreshed(platform, &mut writer, published)
                    .and_then(|replay| crate::queue::read(platform.as_ref(), replay, reading));
                if reply.send(answer).is_err() {
                    tracing::info!("a read of the queue answered no one");
                }
            }
            Job::Memory(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| crate::memory::changed(platform.as_ref(), &mut writer, change));
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the memories answered no one");
                }
            }
            Job::Preference(change, reply) => {
                let ready = match change {
                    crate::preferences::Change::Reading { .. }
                    | crate::preferences::Change::List => Ok(()),
                    crate::preferences::Change::Propose { .. }
                    | crate::preferences::Change::Again { .. }
                    | crate::preferences::Change::Settle(_)
                    | crate::preferences::Change::Write => ready,
                };
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| {
                        crate::preferences::changed(platform.as_ref(), &mut writer, change)
                    });
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the preferences answered no one");
                }
            }
            Job::Stop => break,
        }
    }
}

fn reconcile_once_held(
    platform: &SharedPlatform,
    vcs: &VcsFactory,
    writer: &mut Writer,
    published: &mut Publisher,
) -> Result<Standing, Error> {
    writer::holding(platform.as_ref())?;
    refreshed(platform, writer, published)?;
    tracing::info!("this machine holds the lease now: the reconciler runs");
    let standing = reconcile(platform, vcs, writer);
    published.moved(writer);
    Ok(standing)
}

fn refreshed<'writer>(
    platform: &SharedPlatform,
    writer: &'writer mut Writer,
    published: &mut Publisher,
) -> Result<&'writer Replay, Error> {
    if writer.refresh(platform.as_ref())?.is_some() {
        published.publish(writer);
    }
    Ok(writer.replay())
}

fn answered<T>(
    writer: &Writer,
    published: &mut Publisher,
    from: &str,
    answer: Result<T, Error>,
    reply: oneshot::Sender<Result<T, Error>>,
) {
    if let Err(error) = &answer {
        tracing::info!("an append from {from} was refused: {error}");
    }
    published.moved(writer);
    if reply.send(answer).is_err() {
        tracing::info!("an append from {from} answered no one");
    }
}
