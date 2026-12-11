use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde_json::{Value, json};
use team_api::wire::{
    OweAddAnswer, OweAddRequest, OweAdding, OweDoneAnswer, OweDoneRequest, OweEnd, OweRenewAnswer,
    OweRenewRequest,
};
use team_core::fence::{self, Holds};
use team_core::items::owes::{self, Adding, Ending, Kind, List, Opened, Owe, Places};
use team_core::writer::{Batch, Writer};
use team_model::error::{Error, Reason};
use team_model::ids::{DoorRef, TEAM_TASK, TaskId, Ts};
use team_model::lease::OWES;
use team_platform::Platform;
use team_vcs::types::PrState;
use tokio::sync::oneshot;

use crate::api::{Job, Shared};
use crate::posts::{self, APPEND_WAIT, WRITER, lease_refusal};

#[derive(Debug)]
pub enum Change {
    Add(Box<Adding>),
    Import {
        list: List,
        line: String,
    },
    Done {
        prefix: String,
        by: List,
    },
    Renew {
        prefix: String,
        by: List,
        ending: Ending,
        reason: String,
    },
    Ask(Asking),
    Unasked(String),
    Prs,
    Merged(Vec<(Owe, String)>),
}

#[derive(Debug)]
pub struct Asking {
    pub key: String,
    pub text: String,
    pub place: String,
    pub messages: Vec<DoorRef>,
    pub after: Vec<String>,
}

#[derive(Debug)]
pub enum Changed {
    Opened(Box<Opened>),
    Kept,
    Done(Box<Owe>),
    Renewed { old: Box<Owe>, owe: Box<Owe> },
    Prs(Vec<(Owe, String)>),
    Closed,
}

pub async fn add(shared: Arc<Shared>, request: OweAddRequest) -> Result<OweAddAnswer, Error> {
    let by = List::parse(&request.by)?;
    let list = match &request.list {
        Some(list) => List::parse(list)?,
        None => by,
    };
    let change = match request.adding {
        OweAdding::New {
            task,
            text,
            place,
            end,
        } => Change::Add(Box::new(Adding {
            kind: Kind::Owe,
            list,
            by,
            task: task_of(&task)?,
            text,
            place,
            ending: ending(end),
            key: None,
        })),
        OweAdding::Import { line } => Change::Import { list, line },
    };
    lease_refusal(&shared, OWES).await?;
    if matches!(change, Change::Import { .. })
        && let Some(why) = posts::on_lease(&shared, fence::held_or_unleased)
            .await
            .why_not()
    {
        return Err(Error::refused(Reason::OweRefused(format!(
            "the line is kept, since {why}"
        ))));
    }
    match run(&shared, change).await? {
        Changed::Opened(opened) => Ok(OweAddAnswer {
            id: opened.owe.hex().to_owned(),
            item: opened.owe.id.as_str().to_owned(),
            line: opened.owe.line(),
            moved: true,
        }),
        Changed::Kept => Ok(OweAddAnswer {
            id: String::new(),
            item: String::new(),
            line: String::new(),
            moved: false,
        }),
        other
        @ (Changed::Done(_) | Changed::Renewed { .. } | Changed::Prs(_) | Changed::Closed) => {
            Err(unexpected(&other))
        }
    }
}

pub async fn done(shared: Arc<Shared>, request: OweDoneRequest) -> Result<OweDoneAnswer, Error> {
    let by = List::parse(&request.by)?;
    lease_refusal(&shared, OWES).await?;
    match run(
        &shared,
        Change::Done {
            prefix: request.id,
            by,
        },
    )
    .await?
    {
        Changed::Done(owe) => Ok(OweDoneAnswer {
            id: owe.hex().to_owned(),
            item: owe.id.as_str().to_owned(),
            line: owe.line(),
        }),
        other @ (Changed::Opened(_)
        | Changed::Kept
        | Changed::Renewed { .. }
        | Changed::Prs(_)
        | Changed::Closed) => Err(unexpected(&other)),
    }
}

pub async fn renew(shared: Arc<Shared>, request: OweRenewRequest) -> Result<OweRenewAnswer, Error> {
    let by = List::parse(&request.by)?;
    lease_refusal(&shared, OWES).await?;
    match run(
        &shared,
        Change::Renew {
            prefix: request.id,
            by,
            ending: ending(request.end),
            reason: request.reason,
        },
    )
    .await?
    {
        Changed::Renewed { old, owe } => Ok(OweRenewAnswer {
            old: old.hex().to_owned(),
            id: owe.hex().to_owned(),
            item: owe.id.as_str().to_owned(),
            line: owe.line(),
        }),
        other @ (Changed::Opened(_)
        | Changed::Kept
        | Changed::Done(_)
        | Changed::Prs(_)
        | Changed::Closed) => Err(unexpected(&other)),
    }
}

pub async fn ask(shared: &Arc<Shared>, asking: Asking) -> Result<Owe, Error> {
    match run(shared, Change::Ask(asking)).await? {
        Changed::Opened(opened) => Ok(opened.owe),
        other @ (Changed::Kept
        | Changed::Done(_)
        | Changed::Renewed { .. }
        | Changed::Prs(_)
        | Changed::Closed) => Err(unexpected(&other)),
    }
}

pub async fn unasked(shared: &Arc<Shared>, key: &str) -> Result<(), Error> {
    match run(shared, Change::Unasked(key.to_owned())).await? {
        Changed::Kept => Ok(()),
        other @ (Changed::Opened(_)
        | Changed::Done(_)
        | Changed::Renewed { .. }
        | Changed::Prs(_)
        | Changed::Closed) => Err(unexpected(&other)),
    }
}

pub async fn merged(shared: Arc<Shared>) {
    match posts::on_lease(&shared, fence::holds_here).await {
        Holds::Here => {}
        Holds::Elsewhere | Holds::Unread => return,
    }
    let prs = match run(&shared, Change::Prs).await {
        Ok(Changed::Prs(prs)) => prs,
        Ok(other) => {
            tracing::warn!("the owes' PRs could not be listed: {}", unexpected(&other));
            return;
        }
        Err(error) => {
            tracing::warn!("the owes' PRs could not be listed: {error}");
            return;
        }
    };
    if prs.is_empty() {
        return;
    }
    let github = Arc::clone(&shared.vcs);
    let checked = tokio::task::spawn_blocking(move || {
        let vcs = match github() {
            Ok(vcs) => vcs,
            Err(error) => {
                tracing::warn!("the owes' PRs are not checked: {error}");
                return Vec::new();
            }
        };
        prs.into_iter()
            .filter(|(_, url)| match vcs.pr(url) {
                Ok(pr) => pr.state == PrState::Merged,
                Err(error) => {
                    tracing::warn!("an owe's PR {url} is not checked: {error}");
                    false
                }
            })
            .collect::<Vec<_>>()
    })
    .await
    .unwrap_or_default();
    if checked.is_empty() {
        return;
    }
    if let Err(error) = run(&shared, Change::Merged(checked)).await {
        tracing::warn!("the owes whose PRs merged could not be closed: {error}");
    }
}

async fn run(shared: &Shared, change: Change) -> Result<Changed, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || Error::unavailable(Reason::TeamdNotRunning(shared.identity.team_home.clone()));
    shared
        .jobs
        .send(Job::Owes(change, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

pub fn changed(
    platform: &dyn Platform,
    writer: &mut Writer,
    change: Change,
) -> Result<Changed, Error> {
    let at = Ts::at(std::time::SystemTime::now());
    let replay = writer.replay();
    let open = &replay.owes;
    let (events, changed) = match change {
        Change::Add(adding) => {
            let home = platform.team_home()?;
            let opened = open.add(&adding, &places(platform, &home), &at)?;
            (
                vec![opened.event.clone()],
                Changed::Opened(Box::new(opened)),
            )
        }
        Change::Import { list, line } => match open.import(list, &line, &replay.items, &at)? {
            Some(opened) => (
                vec![opened.event.clone()],
                Changed::Opened(Box::new(opened)),
            ),
            None => (Vec::new(), Changed::Kept),
        },
        Change::Done { prefix, by } => {
            let (owe, event) = open.done(&prefix, by, &at)?;
            (vec![event], Changed::Done(Box::new(owe)))
        }
        Change::Renew {
            prefix,
            by,
            ending,
            reason,
        } => {
            let renewed = open.renew(&prefix, by, &ending, &reason, &at)?;
            (
                renewed.events,
                Changed::Renewed {
                    old: Box::new(renewed.old),
                    owe: Box::new(renewed.owe),
                },
            )
        }
        Change::Ask(asking) => {
            let opened = open.ask(
                &TaskId::team(),
                &asking.key,
                &asking.text,
                &asking.place,
                &at,
            )?;
            let mut events = vec![
                opened.event.clone(),
                json!({
                    "ts": at.as_str(), "task": TEAM_TASK, "event": "item-surfaced",
                    "item": opened.owe.id.as_str(), "place": "coordinator",
                    "messages": asking.messages,
                }),
            ];
            for line in &asking.after {
                events.push(serde_json::from_str(line).map_err(|error| {
                    Error::bug(Reason::RuntimeFailed(format!(
                        "a line to log with the ask does not read: {error}"
                    )))
                })?);
            }
            (events, Changed::Opened(Box::new(opened)))
        }
        Change::Unasked(key) => {
            if open.keyed(&TaskId::team(), &key).is_some() {
                return Err(Error::refused(Reason::AskRefused(format!(
                    "the team's {key} is open still: team owe done its id first, or ask with another id"
                ))));
            }
            (Vec::new(), Changed::Kept)
        }
        Change::Prs => (Vec::new(), Changed::Prs(open.prs())),
        Change::Merged(merged) => {
            let events = merged
                .iter()
                .filter(|(owe, _)| open.get(&owe.id).is_some())
                .map(|(owe, url)| met(&at, owe, &format!("pr {url} merged")))
                .collect();
            (events, Changed::Closed)
        }
    };
    append(platform, writer, &events)?;
    Ok(changed)
}

pub fn close_met(platform: &dyn Platform, writer: &mut Writer) -> Result<(), Error> {
    let at = Ts::at(std::time::SystemTime::now());
    let home = platform.team_home()?;
    let events: Vec<Value> = writer
        .replay()
        .owes
        .met(platform, &home)
        .iter()
        .map(|(owe, condition)| met(&at, owe, condition))
        .collect();
    append(platform, writer, &events)
}

fn met(at: &Ts, owe: &Owe, condition: &str) -> Value {
    owes::closing(at, owe, "done", Some(&format!("met: until {condition}")))
}

fn append(platform: &dyn Platform, writer: &mut Writer, events: &[Value]) -> Result<(), Error> {
    if events.is_empty() {
        return Ok(());
    }
    let batch = Batch {
        writer: WRITER.to_owned(),
        events: events.iter().map(Value::to_string).collect(),
        wait: Some(APPEND_WAIT),
        key: None,
    };
    writer
        .append_all_unless_gone(platform, &batch, &|| false)
        .map(|_| ())
}

fn places<'a>(platform: &'a dyn Platform, home: &Path) -> Places<'a> {
    let user = std::env::var_os("HOME").map_or_else(PathBuf::new, PathBuf::from);
    let tmpdir = std::env::var_os("TMPDIR")
        .filter(|tmpdir| !tmpdir.is_empty())
        .map(PathBuf::from);
    Places::new(platform, home, &user, tmpdir.as_deref())
}

fn ending(end: OweEnd) -> Ending {
    match end {
        OweEnd::Until(condition) => Ending::Until(condition),
        OweEnd::Review => Ending::Review,
        OweEnd::ReviewBy(date) => Ending::ReviewBy(date),
    }
}

fn task_of(task: &str) -> Result<TaskId, Error> {
    if task == "-" {
        return Ok(TaskId::team());
    }
    match TaskId::new(task) {
        Ok(id) if !id.is_team() => Ok(id),
        _ => Err(Error::refused(Reason::OweRefused(format!(
            "the task is T<n> or -, not '{task}'"
        )))),
    }
}

fn unexpected(changed: &Changed) -> Error {
    Error::bug(Reason::RuntimeFailed(format!(
        "the owes' writer job answered {changed:?}"
    )))
}
