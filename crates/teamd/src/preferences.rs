use std::collections::BTreeSet;
use std::sync::Arc;
use std::time::SystemTime;

use serde_json::Value;
use team_api::wire::{
    PreferenceItem, PreferenceListAnswer, PreferenceProposeAnswer, PreferenceProposeRequest,
    PreferenceSettleAnswer, PreferenceSettleRequest, PushDue,
};
use team_core::fence::{self, Holds};
use team_core::preferences::{self, Entry, Preferences};
use team_core::writer::{Batch, Batched, Writer};
use team_core::{items, ledger};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::event::PreferenceState;
use team_model::ids::{ActKey, AskId, DoorRef, TEAM_TASK, TaskId, Ts};
use team_model::lease::PREFERENCES;
use team_model::preference::{
    ASK_PREFIX, Content, FILE, Listed, PreferenceId, Proposal, question, read_answer,
    read_proposals, record_file, shown_text,
};
use team_model::verify::ReadKind;
use team_platform::Platform;
use tokio::sync::oneshot;

use crate::api::{Job, Shared};
use crate::asks::{self, Answered, Heard};
use crate::posts::{self, APPEND_WAIT, WRITER, lease_refusal};
use crate::staged::Staged;

pub const SURFACE: &str = "team-preference";

#[derive(Debug)]
pub enum Change {
    Propose {
        ask: String,
        proposals: Vec<Proposal>,
    },
    Again {
        ask: String,
    },
    Reading {
        task: TaskId,
        id: AskId,
    },
    Settle(Box<Reply>),
    List,
    Write,
}

#[derive(Debug)]
pub struct Reply {
    task: TaskId,
    id: AskId,
    message: DoorRef,
    content: String,
    written: Ts,
    waits: Vec<String>,
}

#[derive(Debug)]
pub enum Changed {
    Asked(PreferenceProposeAnswer),
    Settled(PreferenceSettleAnswer),
    Listed(PreferenceListAnswer),
    Written,
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::PreferenceRefused(why))
}

pub async fn propose(
    shared: Arc<Shared>,
    request: PreferenceProposeRequest,
) -> Result<PreferenceProposeAnswer, Error> {
    let PreferenceProposeRequest { ask, tables, again } = request;
    let ask = AskId::new(&ask)?;
    if !ask.as_str().starts_with(ASK_PREFIX) {
        return Err(refused(format!(
            "{:?} is no preference ask id: it starts with {ASK_PREFIX:?}",
            ask.as_str()
        )));
    }
    lease_refusal(&shared, PREFERENCES).await?;
    let change = match (tables, again) {
        (Some(tables), false) => Change::Propose {
            proposals: checked(&shared, &tables).await?,
            ask: ask.to_string(),
        },
        (None, true) => Change::Again {
            ask: ask.to_string(),
        },
        (Some(_), true) | (None, false) => {
            return Err(refused(
                "give new entries as tables, or ask the open ones again, one of the two".to_owned(),
            ));
        }
    };
    let changed = run(&shared, change).await?;
    let Changed::Asked(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

async fn checked(shared: &Arc<Shared>, tables: &str) -> Result<Vec<Proposal>, Error> {
    let registry = posts::registry(shared).await?.map_err(refused)?;
    let proposals = read_proposals(tables, &registry.names()).map_err(|problems| {
        let said: Vec<String> = problems.iter().map(ToString::to_string).collect();
        refused(said.join("\n"))
    })?;
    let staged = Staged::write(shared, logged_values(&proposals).as_bytes())?;
    posts::scan_files(shared, SURFACE, None, &[&staged.path]).await?;
    Ok(proposals)
}

fn logged_values(proposals: &[Proposal]) -> String {
    let mut values = Vec::new();
    for proposal in proposals {
        match proposal {
            Proposal::Enter(Content {
                topic,
                projects,
                text,
                words,
                said,
                source,
                replaces,
                permanent: _,
            }) => {
                values.push(topic.as_str().to_owned());
                values.extend(projects.iter().cloned());
                values.extend([text, words, said, source].map(Clone::clone));
                values.extend(replaces.map(|old| old.to_string()));
            }
            Proposal::Retire(old) => values.push(old.to_string()),
        }
    }
    values.join("\n")
}

pub async fn settle(
    shared: Arc<Shared>,
    request: PreferenceSettleRequest,
) -> Result<PreferenceSettleAnswer, Error> {
    let PreferenceSettleRequest { ask, message } = request;
    let (task, id) = named(&ask)?;
    if !asks::discord_id(&message) {
        return Err(refused(format!(
            "{message} is not a Discord message id, so it is not Daniel's answer"
        )));
    }
    let change = reply(&shared, task, id, DoorRef::discord(&message)?).await?;
    let changed = run(&shared, change).await?;
    let Changed::Settled(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

fn named(ask: &str) -> Result<(TaskId, AskId), Error> {
    let Some((task, id)) = ask.split_once('/') else {
        return Err(refused(format!(
            "{ask:?} names no ask: give it as <task>/<ask id>, team for an ask of the team's own"
        )));
    };
    let task = if task == TEAM_TASK {
        TaskId::team()
    } else {
        asks::task_of(task, |why| refused(why.to_owned()))?
    };
    let id = AskId::new(id)?;
    if !id.as_str().starts_with(ASK_PREFIX) {
        return Err(refused(format!(
            "{task} ask {} lists no preferences: log its answer with team answer",
            id.as_str()
        )));
    }
    Ok((task, id))
}

async fn reply(
    shared: &Arc<Shared>,
    task: TaskId,
    id: AskId,
    message: DoorRef,
) -> Result<Change, Error> {
    let mut conversations = Vec::new();
    let mut waits = Vec::new();
    let since = if task.is_team() {
        let asks::TeamAsked { since, open } =
            asks::team_asked(shared, id.as_str(), &message).await?;
        if !open {
            return Ok(Change::Reading { task, id });
        }
        since
    } else {
        let events = asks::events_of(shared, &task).await?;
        if items::answered_from(&events, id.as_str(), message.id()) {
            return Ok(Change::Reading { task, id });
        }
        asks::open(&task, &events, |why| refused(why.to_owned()))?;
        let asked = asks::asked_of(&task, id.as_str(), &events)?;
        conversations = items::conversations(&events)
            .iter()
            .filter_map(|conversation| DoorRef::discord(conversation).ok())
            .collect();
        waits = items::old_waits(&events, id.as_str());
        asks::since(&task, id.as_str(), asked)?
    };
    lease_refusal(shared, PREFERENCES).await?;
    let verified = asks::heard(
        shared,
        Heard {
            reference: &message,
            channel: None,
            conversations,
            kind: ReadKind::Answer,
            since,
            target: format!("{task} ask {}", id.as_str()),
        },
    )
    .await?;
    Ok(Change::Settle(Box::new(Reply {
        task,
        id,
        message,
        content: verified.content,
        written: verified.created,
        waits,
    })))
}

pub async fn list(shared: Arc<Shared>) -> Result<PreferenceListAnswer, Error> {
    let changed = run(&shared, Change::List).await?;
    let Changed::Listed(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn finish(shared: Arc<Shared>) {
    match posts::on_lease(&shared, fence::holds_here).await {
        Holds::Here => {}
        Holds::Elsewhere | Holds::Unread => return,
    }
    match run(&shared, Change::Write).await {
        Ok(Changed::Written) => {}
        Ok(other @ (Changed::Asked(_) | Changed::Settled(_) | Changed::Listed(_))) => {
            tracing::warn!("{FILE} was not written at start: {}", unexpected(&other));
        }
        Err(error) => tracing::warn!("{FILE} was not written at start: {error}"),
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
        .send(Job::Preference(change, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

fn unexpected(changed: &Changed) -> Error {
    Error::from(TeamdReason::WriterAnswerUnexpected(format!(
        "the preferences' writer job answered {changed:?}"
    )))
}

pub fn changed(
    platform: &dyn Platform,
    writer: &mut Writer,
    change: Change,
) -> Result<Changed, Error> {
    let at = Ts::at(SystemTime::now());
    match change {
        Change::Propose { ask, proposals } => {
            proposed(platform, writer, &ask, proposals, &at).map(Changed::Asked)
        }
        Change::Again { ask } => again(platform, writer, &ask, &at).map(Changed::Asked),
        Change::Reading { task, id } => Ok(Changed::Settled(reading(
            &writer.replay().preferences,
            &task,
            &id,
            None,
        ))),
        Change::Settle(reply) => settled(platform, writer, &reply, &at).map(Changed::Settled),
        Change::List => Ok(Changed::Listed(PreferenceListAnswer {
            preferences: writer.replay().preferences.entries().map(item).collect(),
        })),
        Change::Write => {
            write_file(platform, writer);
            Ok(Changed::Written)
        }
    }
}

fn unasked(held: &Preferences, ask: &str) -> Result<(), Error> {
    if held.has_asked(ask) {
        return Err(refused(format!(
            "{ask} has already listed preferences: ask under a new ask id"
        )));
    }
    Ok(())
}

fn proposed(
    platform: &dyn Platform,
    writer: &mut Writer,
    ask: &str,
    proposals: Vec<Proposal>,
    at: &Ts,
) -> Result<PreferenceProposeAnswer, Error> {
    let held = &writer.replay().preferences;
    unasked(held, ask)?;
    let set = held.set();
    let unset: Vec<String> = proposals
        .iter()
        .filter_map(Proposal::old)
        .filter(|old| !set.iter().any(|(id, _)| id == old))
        .map(|old| format!("{old} is no set entry, so nothing replaces or retires it"))
        .collect();
    if !unset.is_empty() {
        return Err(refused(unset.join("\n")));
    }
    let numbered: Vec<(PreferenceId, Proposal)> = (held.next_id().number()..)
        .map(PreferenceId::new)
        .zip(proposals)
        .collect();
    asked(platform, writer, ask, &numbered, at)
}

fn again(
    platform: &dyn Platform,
    writer: &mut Writer,
    ask: &str,
    at: &Ts,
) -> Result<PreferenceProposeAnswer, Error> {
    let held = &writer.replay().preferences;
    unasked(held, ask)?;
    let numbered: Vec<(PreferenceId, Proposal)> = held
        .open()
        .into_iter()
        .map(|entry| (entry.id, entry.proposal.clone()))
        .collect();
    if numbered.is_empty() {
        return Err(refused("no entry is open to ask again".to_owned()));
    }
    asked(platform, writer, ask, &numbered, at)
}

fn asked(
    platform: &dyn Platform,
    writer: &mut Writer,
    ask: &str,
    numbered: &[(PreferenceId, Proposal)],
    at: &Ts,
) -> Result<PreferenceProposeAnswer, Error> {
    let held = &writer.replay().preferences;
    let listed: Vec<Listed<'_>> = numbered
        .iter()
        .map(|(id, proposal)| held.listed(*id, proposal))
        .collect();
    let question = question(&listed);
    let lines: Vec<Value> = numbered
        .iter()
        .map(|(id, proposal)| preferences::proposed_line(at, *id, ask, proposal))
        .collect();
    append(platform, writer, &lines, None)?;
    write_file(platform, writer);
    Ok(PreferenceProposeAnswer {
        ask: ask.to_owned(),
        question,
    })
}

fn settled(
    platform: &dyn Platform,
    writer: &mut Writer,
    reply: &Reply,
    at: &Ts,
) -> Result<PreferenceSettleAnswer, Error> {
    let Reply {
        task,
        id,
        message,
        content,
        written,
        waits,
    } = reply;
    let act = ActKey::answer(task, id, message);
    let replay = writer.replay();
    if replay.keys.contains_key(act.as_str()) {
        return Ok(reading(&replay.preferences, task, id, None));
    }
    let listed: BTreeSet<u32> = replay
        .preferences
        .entries()
        .filter(|entry| entry.ask == id.as_str())
        .map(|entry| entry.id.number())
        .collect();
    let open: BTreeSet<u32> = replay
        .preferences
        .listed_by(id.as_str())
        .into_iter()
        .map(|entry| entry.id.number())
        .collect();
    let settled = &listed - &open;
    let read =
        read_answer(content, &listed, &settled).map_err(|unread| refused(unread.to_string()))?;
    if read.bare {
        alone(platform, writer, task, id, written)?;
    }
    let changes = writer
        .replay()
        .preferences
        .plan(id.as_str(), &read.verdicts)
        .map_err(|unsettled| refused(unsettled.to_string()))?;
    let mut lines: Vec<Value> = changes
        .into_iter()
        .map(|change| preferences::settled_line(at, change, message))
        .collect();
    if task.is_team() {
        let Some((_, answered)) = writer
            .replay()
            .owes
            .answered(id.as_str(), message, content, at)
        else {
            return Err(refused(format!(
                "team has no open ask {}: it was closed since it was read",
                id.as_str()
            )));
        };
        lines.push(answered);
    } else {
        let answered = Answered {
            ts: at.as_str(),
            task,
            id: id.as_str(),
            answer: content,
            message,
            act: &act,
            item: None,
            waits,
        };
        lines.extend(answered.lines());
    }
    let batched = append(platform, writer, &lines, Some(act.as_str()))?;
    write_file(platform, writer);
    Ok(reading(
        &writer.replay().preferences,
        task,
        id,
        asks::push_due(&batched),
    ))
}

fn alone(
    platform: &dyn Platform,
    writer: &Writer,
    task: &TaskId,
    id: &AskId,
    written: &Ts,
) -> Result<(), Error> {
    let bytes = ledger::read_ledger(platform, &ledger::ledger_path(writer.home()))?;
    let Some((other_task, other)) = preferences::other_ask(&bytes, written, task, id.as_str())?
    else {
        return Ok(());
    };
    Err(refused(format!(
        "{other_task} ask {other} was open too when this was written, so a bare yes or no may answer that one: ask Daniel for \"all yes\" or \"none\""
    )))
}

fn reading(
    held: &Preferences,
    task: &TaskId,
    id: &AskId,
    push: Option<PushDue>,
) -> PreferenceSettleAnswer {
    let mut text: Vec<String> = held
        .entries()
        .filter(|entry| entry.ask == id.as_str())
        .map(|entry| {
            let verdict = match entry.state {
                PreferenceState::Set | PreferenceState::Retired => "in",
                PreferenceState::Dropped => "out",
                PreferenceState::Proposed => "not answered",
            };
            format!(
                "{}. {verdict}: {}",
                entry.id.number(),
                summary(held, &entry.proposal)
            )
        })
        .collect();
    if text.is_empty() {
        text.push(emptied(held, id));
    }
    PreferenceSettleAnswer {
        task: task.to_string(),
        id: id.as_str().to_owned(),
        text,
        push,
    }
}

fn emptied(held: &Preferences, id: &AskId) -> String {
    let mut said = format!(
        "{} lists no entry now, so nothing went in or out.",
        id.as_str()
    );
    let elsewhere: BTreeSet<&str> = held.open().iter().map(|entry| entry.ask.as_str()).collect();
    if !elsewhere.is_empty() {
        let asks: Vec<&str> = elsewhere.into_iter().collect();
        said.push_str(&format!(
            " Open entries are listed under {}.",
            asks.join(", ")
        ));
    }
    said
}

fn summary(held: &Preferences, proposal: &Proposal) -> String {
    match proposal {
        Proposal::Enter(content) => {
            format!(
                "[{}] {}",
                content.projects.join(", "),
                shown_text(&content.text, content.permanent)
            )
        }
        Proposal::Retire(old) => held.content(*old).map_or_else(
            || format!("Retire {old}"),
            |content| {
                format!(
                    "[{}] Retire {old}: {}",
                    content.projects.join(", "),
                    shown_text(&content.text, content.permanent)
                )
            },
        ),
    }
}

fn append(
    platform: &dyn Platform,
    writer: &mut Writer,
    lines: &[Value],
    key: Option<&str>,
) -> Result<Batched, Error> {
    let batch = Batch {
        writer: WRITER.to_owned(),
        events: lines.iter().map(Value::to_string).collect(),
        wait: Some(APPEND_WAIT),
        key: key.map(str::to_owned),
    };
    writer.append_all_unless_gone(platform, &batch, &|| false)
}

fn write_file(platform: &dyn Platform, writer: &Writer) {
    let text = record_file(&writer.replay().preferences.set());
    if let Err(error) = platform.replace_atomically(&writer.home().join(FILE), text.as_bytes()) {
        tracing::warn!("{FILE} could not be written: {error}");
    }
}

fn item(entry: &Entry) -> PreferenceItem {
    let (content, retires) = match &entry.proposal {
        Proposal::Enter(content) => (Some(content), None),
        Proposal::Retire(old) => (None, Some(old.to_string())),
    };
    PreferenceItem {
        id: entry.id.to_string(),
        state: entry.state.as_str().to_owned(),
        topic: content.map(|content| content.topic.as_str().to_owned()),
        projects: content
            .map(|content| content.projects.clone())
            .unwrap_or_default(),
        text: content.map(|content| content.text.clone()),
        words: content.map(|content| content.words.clone()),
        said: content.map(|content| content.said.clone()),
        source: content.map(|content| content.source.clone()),
        ask: entry.ask.clone(),
        replaces: content
            .and_then(|content| content.replaces)
            .map(|old| old.to_string()),
        retires,
        permanent: content.and_then(|content| content.permanent.then_some(true)),
        message: entry
            .message
            .as_ref()
            .map(|message| message.id().to_owned()),
    }
}
