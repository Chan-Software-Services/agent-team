mod due;
mod revise;

use std::collections::{BTreeMap, HashSet};
use std::ffi::OsStr;
use std::path::Path;
use std::sync::Arc;
use std::time::SystemTime;

use jiff::civil::Date;
use serde_json::{Map, Value, json};
use team_api::staging::{Unread, read_once};
use team_api::wire::{
    MemoryApproveAnswer, MemoryApproveRequest, MemoryCollectAnswer, MemoryCollectRequest,
    MemoryDropAnswer, MemoryDropRequest, MemoryDueAnswer, MemoryDueQuery, MemoryFile, MemoryItem,
    MemoryListAnswer, MemoryRegroupAnswer, MemoryRegroupRequest, MemoryReviseAnswer,
    MemoryReviseRequest, MemoryTicketAnswer, MemoryTicketRequest,
};
use team_clock::{Clock, SystemClock};
use team_core::bodies;
use team_core::fence::{self, Holds};
use team_core::held::Text;
use team_core::ledger::task_events;
use team_core::memory::gather::day_of;
use team_core::memory::{self, Checker, Filing, Memory, Place};
use team_core::proposing;
use team_core::queue::filed;
use team_core::replay::Replay;
use team_core::writer::{Batch, Writer};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::event::{
    ProposalAmended, ProposalApproved, ProposalDropped, ProposalKind, ProposalProposed,
};
use team_model::ids::{BodyHash, ProposalId, TEAM_TASK, TaskId, Ts};
use team_model::lease::MEMORIES;
use team_model::memory::revise::{Changes, RuleVerb, is_daniels, unlisted_warning};
use team_model::proposal::{Proposal, ProposalInput, ProposalState};
use team_platform::Platform;
use tokio::sync::oneshot;

use crate::api::{Job, Shared};
use crate::posts::{self, APPEND_WAIT, WRITER, lease_refusal};
use crate::staged::Staged;

pub const SURFACE: &str = "team-memory";
const PRIORITY: u64 = 3;
const SIZE: &str = "S";
const REVIEW: &str = "memory review";

#[derive(Debug)]
pub enum Change {
    Collect {
        task: TaskId,
        files: Vec<MemoryFile>,
    },
    List,
    Due(MemoryDueQuery),
    Read {
        id: ProposalId,
        rule: bool,
        route: Route,
    },
    Approve {
        id: ProposalId,
        rule: bool,
        route: Route,
        body: BodyHash,
    },
    Drop {
        id: ProposalId,
        reason: String,
    },
    Regroup {
        project: String,
        map: String,
        dry_run: bool,
    },
    Waiting(Vec<ProposalId>),
    Revise(revise::Revision),
    Ticket {
        id: ProposalId,
        summary: String,
    },
    Finish,
}

#[derive(Debug, Clone, Default)]
pub struct Route {
    pub topic: Option<String>,
    pub standalone: bool,
    pub replace: bool,
}

#[derive(Debug)]
pub enum Changed {
    Collected(MemoryCollectAnswer),
    Listed(MemoryListAnswer),
    Due(MemoryDueAnswer),
    Read {
        body: BodyHash,
        text: String,
        task: Option<TaskId>,
    },
    Approved(MemoryApproveAnswer),
    Dropped(MemoryDropAnswer),
    Regrouped(MemoryRegroupAnswer),
    Waiting(Vec<revise::Waiting>),
    Revised(MemoryReviseAnswer),
    Ticketed(MemoryTicketAnswer),
    Finished(Vec<String>),
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::MemoryRefused(why))
}

fn one_task(named: &str) -> Result<TaskId, Error> {
    match TaskId::new(named) {
        Ok(task) if !task.is_team() => Ok(task),
        _ => Err(refused(format!("the task is T<n>, not {named:?}"))),
    }
}

pub async fn collect(
    shared: Arc<Shared>,
    request: MemoryCollectRequest,
) -> Result<MemoryCollectAnswer, Error> {
    let task = one_task(&request.task)?;
    let changed = run(
        &shared,
        Change::Collect {
            task,
            files: request.files,
        },
    )
    .await?;
    let Changed::Collected(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn list(shared: Arc<Shared>) -> Result<MemoryListAnswer, Error> {
    let changed = run(&shared, Change::List).await?;
    let Changed::Listed(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn due(shared: Arc<Shared>, query: MemoryDueQuery) -> Result<MemoryDueAnswer, Error> {
    let changed = run(&shared, Change::Due(query)).await?;
    let Changed::Due(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn approve(
    shared: Arc<Shared>,
    request: MemoryApproveRequest,
) -> Result<MemoryApproveAnswer, Error> {
    let id = ProposalId::new(&request.id)?;
    let rule = request.rule;
    let route = Route {
        topic: request.topic,
        standalone: request.standalone,
        replace: request.replace,
    };
    lease_refusal(&shared, MEMORIES).await?;
    let read = run(
        &shared,
        Change::Read {
            id: id.clone(),
            rule,
            route: route.clone(),
        },
    )
    .await?;
    let Changed::Read { body, text, task } = read else {
        return Err(unexpected(&read));
    };
    let staged = Staged::write(&shared, text.as_bytes())?;
    posts::scan_files(&shared, SURFACE, task.as_ref(), &[&staged.path]).await?;
    let changed = run(
        &shared,
        Change::Approve {
            id,
            rule,
            route,
            body,
        },
    )
    .await?;
    let Changed::Approved(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn drop(
    shared: Arc<Shared>,
    request: MemoryDropRequest,
) -> Result<MemoryDropAnswer, Error> {
    let id = ProposalId::new(&request.id)?;
    let reason = one_line("the reason", &request.reason)?;
    lease_refusal(&shared, MEMORIES).await?;
    let changed = run(&shared, Change::Drop { id, reason }).await?;
    let Changed::Dropped(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn regroup(
    shared: Arc<Shared>,
    request: MemoryRegroupRequest,
) -> Result<MemoryRegroupAnswer, Error> {
    lease_refusal(&shared, MEMORIES).await?;
    let changed = run(
        &shared,
        Change::Regroup {
            project: request.project,
            map: request.map,
            dry_run: request.dry_run,
        },
    )
    .await?;
    let Changed::Regrouped(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn revise(
    shared: Arc<Shared>,
    request: MemoryReviseRequest,
) -> Result<MemoryReviseAnswer, Error> {
    let task = one_task(&request.task)?;
    lease_refusal(&shared, MEMORIES).await?;
    let changes = Changes::parse(&request.changes);
    let filing: Vec<ProposalId> = changes
        .rules()
        .filter(|row| row.verb == RuleVerb::File)
        .map(|row| row.proposal.clone())
        .collect();
    let scanned = if filing.is_empty() {
        Vec::new()
    } else {
        let changed = run(&shared, Change::Waiting(filing)).await?;
        let Changed::Waiting(rules) = changed else {
            return Err(unexpected(&changed));
        };
        rules
    };
    let findings =
        revise::findings(&shared, &task, &changes, &request.replacements, &scanned).await?;
    let changed = run(
        &shared,
        Change::Revise(revise::Revision {
            task,
            changes,
            replacements: request.replacements,
            findings,
            scanned,
            dry_run: request.dry_run,
        }),
    )
    .await?;
    let Changed::Revised(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn ticket(
    shared: Arc<Shared>,
    request: MemoryTicketRequest,
) -> Result<MemoryTicketAnswer, Error> {
    let id = ProposalId::new(&request.id)?;
    let summary = one_line("the summary", &request.summary)?;
    lease_refusal(&shared, MEMORIES).await?;
    let changed = run(&shared, Change::Ticket { id, summary }).await?;
    let Changed::Ticketed(answer) = changed else {
        return Err(unexpected(&changed));
    };
    Ok(answer)
}

pub async fn finish(shared: Arc<Shared>) {
    match posts::on_lease(&shared, fence::holds_here).await {
        Holds::Here => {}
        Holds::Elsewhere | Holds::Unread => return,
    }
    match run(&shared, Change::Finish).await {
        Ok(Changed::Finished(said)) => {
            for line in said {
                tracing::info!("{line}");
            }
        }
        Ok(other) => tracing::warn!(
            "the staged memories were not finished: {}",
            unexpected(&other)
        ),
        Err(error) => tracing::warn!("the staged memories were not finished: {error}"),
    }
}

fn one_line(what: &str, text: &str) -> Result<String, Error> {
    let text = text.trim();
    if text.is_empty() || text.contains(['\n', '\r']) {
        return Err(refused(format!("{what} is one line of text")));
    }
    Ok(text.to_owned())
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
        .send(Job::Memory(change, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

pub fn changed(
    platform: &dyn Platform,
    writer: &mut Writer,
    change: Change,
) -> Result<Changed, Error> {
    let at = Ts::at(SystemTime::now());
    let home = writer.home().to_path_buf();
    match change {
        Change::Collect { task, files } => collected(platform, writer, &task, &files, &at),
        Change::List => Ok(Changed::Listed(listed(platform, &home, writer.replay()))),
        Change::Due(query) => {
            due::answer(platform, &home, writer.replay(), &query, SystemClock.now())
                .map(Changed::Due)
        }
        Change::Read { id, rule, route } => {
            let found = approvable(platform, &home, writer.replay(), &id, rule, &route)?;
            Ok(Changed::Read {
                body: found.body,
                text: found.memory.text,
                task: found.task,
            })
        }
        Change::Approve {
            id,
            rule,
            route,
            body,
        } => {
            let found = approvable(platform, &home, writer.replay(), &id, rule, &route)?;
            if found.body != body {
                return Err(refused(format!(
                    "{id}'s body changed while it was scanned: approve it again"
                )));
            }
            let approval = Approval {
                by: Checker::Approve,
                note: rule.then_some(REVIEW),
                day: day_of(SystemClock.now()),
                at: &at,
            };
            approved(platform, writer, &found, &approval).map(Changed::Approved)
        }
        Change::Drop { id, reason } => {
            dropped(platform, writer, &id, &reason, &at).map(Changed::Dropped)
        }
        Change::Regroup {
            project,
            map,
            dry_run,
        } => regrouped(platform, &home, &project, &map, dry_run),
        Change::Waiting(ids) => Ok(Changed::Waiting(revise::waiting(
            platform,
            &home,
            writer.replay(),
            &ids,
        ))),
        Change::Revise(revision) => revision
            .applied(platform, writer, SystemClock.now(), &at)
            .map(Changed::Revised),
        Change::Ticket { id, summary } => {
            ticketed(platform, writer, &id, &summary, &at).map(Changed::Ticketed)
        }
        Change::Finish => finished(platform, &home, writer.replay()).map(Changed::Finished),
    }
}

fn ticketed(
    platform: &dyn Platform,
    writer: &mut Writer,
    id: &ProposalId,
    summary: &str,
    at: &Ts,
) -> Result<MemoryTicketAnswer, Error> {
    let proposal = memory_proposal(writer.replay(), id)?;
    if proposal.kind != ProposalKind::Rule || proposal.state != ProposalState::Proposed {
        return Err(refused(format!(
            "{id} is a {} {} proposal: only a proposed rule is made work",
            proposal.state.name(),
            proposal.kind.as_str()
        )));
    }
    append(
        platform,
        writer,
        &[json!({
            "ts": at.as_str(), "task": TEAM_TASK, "event": ProposalAmended::KIND,
            "proposal": id.as_str(), "kind": ProposalKind::Work.as_str(), "summary": summary,
        })],
    )?;
    Ok(MemoryTicketAnswer {
        proposal: id.to_string(),
        kind: ProposalKind::Work.as_str().to_owned(),
    })
}

struct Source {
    project: String,
    place: String,
    text: String,
}

fn collected(
    platform: &dyn Platform,
    writer: &mut Writer,
    task: &TaskId,
    files: &[MemoryFile],
    at: &Ts,
) -> Result<Changed, Error> {
    let home = writer.home().to_path_buf();
    let replay = writer.replay();
    if !replay.lifecycles.contains_key(task.as_str()) {
        return Err(refused(format!("{task} is no task of the ledger")));
    }
    let mut sources: Vec<Source> = files
        .iter()
        .map(|file| Source {
            project: file.project.clone(),
            place: file.path.clone(),
            text: file.text.clone(),
        })
        .collect();
    let mut linked = Vec::new();
    for (folder, project) in replay.queue.archives(task.as_str()) {
        let place = format!("tasks/{task}/{folder}/memory.md");
        match read_once(&home.join(&place), u64::MAX) {
            Ok(opened) => sources.push(Source {
                project,
                place,
                text: String::from_utf8_lossy(&opened.bytes).into_owned(),
            }),
            Err(Unread::Link) => linked.push(format!(
                "{place}: it is a link, so no memory of it is proposed"
            )),
            Err(Unread::Missing) if matches!(platform.file_state(&home.join(&place)), Ok(None)) => {
            }
            Err(Unread::Missing) => linked.push(format!(
                "{place}: it cannot be read, so no memory of it is proposed"
            )),
            Err(Unread::TooLong(_)) => linked.push(format!(
                "{place}: it is over the size limit, so no memory of it is proposed"
            )),
        }
    }
    let mut answer = MemoryCollectAnswer {
        opened: Vec::new(),
        kept: Vec::new(),
        unread: linked,
    };
    let mut proposing: Vec<(Memory, Value)> = Vec::new();
    let mut seen = HashSet::new();
    for source in sources {
        let split = memory::split(&source.text);
        answer.unread.extend(
            split
                .unread
                .iter()
                .map(|why| format!("{}: {why}", source.place)),
        );
        for found in split.memories {
            let id = memory::proposal(&source.project, task, &found.name)?;
            let body = BodyHash::of(found.text.as_bytes());
            let known = replay.queue.proposals().get(&id).map(|known| &known.body);
            if known == Some(&body)
                || (known.is_none() && seen.contains(&(id.clone(), body.clone())))
            {
                if !answer.kept.contains(&id.to_string()) {
                    answer.kept.push(id.to_string());
                }
                continue;
            }
            if known.is_some() || seen.iter().any(|(other, _)| *other == id) {
                answer.unread.push(format!(
                    "{}: {id} was collected already with another body; rename the memory to propose it",
                    source.place
                ));
                continue;
            }
            seen.insert((id.clone(), body.clone()));
            let event = json!({
                "ts": at.as_str(), "task": TEAM_TASK, "event": ProposalProposed::KIND,
                "proposal": id.as_str(), "kind": found.kind().as_str(), "project": source.project,
                "summary": found.description, "priority": PRIORITY, "size": SIZE, "body": body,
                "from": [task.as_str()],
            });
            proposing.push((found, event));
        }
    }
    for (found, event) in proposing {
        let batch = Batch {
            writer: WRITER.to_owned(),
            events: vec![event.to_string()],
            wait: Some(APPEND_WAIT),
            key: None,
        };
        bodies::append(platform, writer, &[found.text.as_bytes()], &batch, &|| {
            false
        })?;
        if let Some(id) = event.get("proposal").and_then(Value::as_str) {
            answer.opened.push(id.to_owned());
        }
    }
    Ok(Changed::Collected(answer))
}

fn is_memory(proposal: &Proposal) -> bool {
    matches!(proposal.kind, ProposalKind::Fact | ProposalKind::Rule)
}

fn memory_proposal<'replay>(
    replay: &'replay Replay,
    id: &ProposalId,
) -> Result<&'replay Proposal, Error> {
    let Some(proposal) = replay.queue.proposals().get(id) else {
        return Err(refused(format!("{id} was never proposed")));
    };
    if !is_memory(proposal) {
        return Err(refused(format!(
            "{id} is a {} proposal, not a memory: team queue keeps it",
            proposal.kind.as_str()
        )));
    }
    Ok(proposal)
}

fn body_of(platform: &dyn Platform, home: &Path, proposal: &Proposal) -> Result<Memory, Error> {
    let Some(bytes) = bodies::read(platform, home, &proposal.body)? else {
        return Err(refused(format!(
            "{}'s body {} is missing or was changed by hand",
            proposal.id,
            Path::new(bodies::STORE)
                .join(bodies::name(&proposal.body))
                .display()
        )));
    };
    memory::read(&String::from_utf8_lossy(&bytes))
}

struct Approvable {
    id: ProposalId,
    body: BodyHash,
    project: String,
    memory: Memory,
    place: Place,
    task: Option<TaskId>,
}

struct Approval<'a> {
    by: Checker,
    note: Option<&'a str>,
    day: Date,
    at: &'a Ts,
}

fn joined(names: &[String]) -> String {
    names.join(", ")
}

fn routed(
    filing: &Filing<'_>,
    id: &ProposalId,
    project: &str,
    memory: &Memory,
    route: &Route,
) -> Result<Place, Error> {
    filing.taken(id, project, &memory.name)?;
    if route.topic.is_some() && route.standalone {
        return Err(refused(format!(
            "--topic and --standalone are exclusive: file {id} in one topic note, or in MEMORY.md"
        )));
    }
    let topics = filing.topics(project)?;
    if let Some(topic) = &route.topic {
        if !memory::valid_name(topic) || !topics.contains(topic) {
            let note = Path::new(memory::DIRECTORY)
                .join(project)
                .join(memory::topic_file(topic));
            let known = if topics.is_empty() {
                format!("{project} keeps no topic notes")
            } else {
                format!("its topics are {}", joined(&topics))
            };
            return Err(refused(format!(
                "{} is no topic note; {known}: file it with --topic <one of them>, or add the topic with team memory regroup {project}",
                note.display()
            )));
        }
        return Ok(Place::Topic {
            topic: topic.clone(),
        });
    }
    if !topics.is_empty() && !route.standalone {
        return Err(refused(format!(
            "{project} keeps topic notes: file {id} with --topic <name> ({}), or with --standalone for a line in MEMORY.md",
            joined(&topics)
        )));
    }
    let there = filing.text(&memory::index(project)?)?;
    roomy(project, &memory::indexed(there.as_deref(), memory))?;
    Ok(Place::Index {})
}

fn roomy(project: &str, index: &str) -> Result<(), Error> {
    let wanted = memory::load(index);
    if wanted.past_headroom() {
        return Err(refused(format!(
            "{} would hold {} lines and {} characters, past the headroom of {} lines or {} characters: file it with --topic <name>, or move lines into topic notes with team memory regroup {project}",
            memory::index(project)?.display(),
            wanted.lines,
            wanted.characters,
            memory::HEADROOM_LINES,
            memory::HEADROOM_CHARACTERS
        )));
    }
    Ok(())
}

fn replaced(
    filing: &Filing<'_>,
    id: &ProposalId,
    project: &str,
    memory: &Memory,
    route: &Route,
) -> Result<String, Error> {
    if route.topic.is_some() || route.standalone {
        return Err(refused(format!(
            "--replace files {id} where the old memory is listed: it takes no --topic and no --standalone"
        )));
    }
    let file = memory::file(project, &memory.name)?;
    let Some(old) = filing.text(&file)? else {
        return Err(refused(format!(
            "{} is not there: --replace files {id} over the memory of its name, so run team memory approve {id} without it",
            file.display()
        )));
    };
    if is_daniels(&old) {
        return Err(refused(format!(
            "{} is a memory of Daniel's word, which changes through a memory review's ask: drop {id}, or give it another name with team queue amend {id} --body <file>",
            file.display()
        )));
    }
    Ok(memory::mark(Some(&old)))
}

fn approvable(
    platform: &dyn Platform,
    home: &Path,
    replay: &Replay,
    id: &ProposalId,
    rule: bool,
    route: &Route,
) -> Result<Approvable, Error> {
    let proposal = memory_proposal(replay, id)?;
    replay.queue.proposals().next(id, ProposalInput::Approve)?;
    match (proposal.kind, rule) {
        (ProposalKind::Rule, false) => {
            return Err(refused(format!(
                "{id} is a rule, which the memory review decides: team memory revise files it from a review's changes, team memory approve {id} --rule files it alone, team memory ticket {id} makes it work"
            )));
        }
        (ProposalKind::Fact, true) => {
            return Err(refused(format!(
                "{id} is a fact: team memory approve {id} files it, without --rule"
            )));
        }
        _ => {}
    }
    let project = replay.queue.project(id).unwrap_or_default().to_owned();
    let memory = body_of(platform, home, proposal)?;
    let filing = Filing { platform, home };
    filing.no_old_copy(id)?;
    let place = if route.replace {
        Place::Replace {
            judged: Some(replaced(&filing, id, &project, &memory, route)?),
        }
    } else {
        routed(&filing, id, &project, &memory, route)?
    };
    Ok(Approvable {
        id: id.clone(),
        body: proposal.body.clone(),
        project,
        memory,
        place,
        task: replay.queue.from(id).first().cloned(),
    })
}

fn approved(
    platform: &dyn Platform,
    writer: &mut Writer,
    found: &Approvable,
    approval: &Approval<'_>,
) -> Result<MemoryApproveAnswer, Error> {
    let home = writer.home().to_path_buf();
    let filing = Filing {
        platform,
        home: &home,
    };
    let id = found.id.clone();
    let bare = memory::without_own_lines(&found.memory.text);
    let stamped = Memory {
        text: memory::stamp(&bare, approval.day, &approval.by)?,
        ..found.memory.clone()
    };
    filing.stage(&id, &stamped, &found.place)?;
    let mut event = Map::new();
    event.insert("ts".to_owned(), json!(approval.at.as_str()));
    event.insert("task".to_owned(), json!(TEAM_TASK));
    event.insert("event".to_owned(), json!(ProposalApproved::KIND));
    event.insert("proposal".to_owned(), json!(id.as_str()));
    event.insert("by".to_owned(), json!("coordinator"));
    if let Some(note) = approval.note {
        event.insert("note".to_owned(), json!(note));
    }
    if let Err(error) = append(platform, writer, &[Value::Object(event)]) {
        filing.unstage(&id)?;
        return Err(error);
    }
    let file = match filing.finish(&id, &found.project) {
        Ok(Some(file)) => file,
        Ok(None) => memory::file(&found.project, &found.memory.name)?,
        Err(error) => {
            return Err(refused(format!(
                "{id} is approved and not filed, which teamd tries again at its next start: {error}"
            )));
        }
    };
    let index = memory::index(&found.project)?;
    let mut warnings = Vec::new();
    let listing = match &found.place {
        Place::Index {} => Some((index.clone(), memory::index_line(&found.memory))),
        Place::Topic { topic } => {
            let note = filing.topic_note_file(&found.project, topic)?;
            let path = memory::directory(&found.project)?.join(note);
            Some((path, memory::topic_line(&found.memory)))
        }
        Place::Replace { .. } => filing.listed_in(&found.project, &found.memory.name)?,
    };
    match &listing {
        None => warnings.push(unlisted_warning(&file.display().to_string())),
        Some((path, _)) if *path == index => {}
        Some((path, _)) => {
            if let (Some(note), Some(bytes)) = (
                path.file_name().and_then(OsStr::to_str),
                platform.read(&home.join(path))?,
            ) {
                warnings.extend(memory::note_warning(&found.project, note, bytes.len()));
            }
        }
    }
    if let Some(bytes) = platform.read(&home.join(&index))? {
        let text = String::from_utf8_lossy(&bytes);
        warnings.extend(
            memory::past_cap(&index, &text)
                .or_else(|| memory::headroom_warning(&found.project, &text)),
        );
    }
    Ok(MemoryApproveAnswer {
        proposal: id.to_string(),
        file: file.display().to_string(),
        line: listing.map(|(_, line)| line).unwrap_or_default(),
        warnings,
    })
}

fn dropped(
    platform: &dyn Platform,
    writer: &mut Writer,
    id: &ProposalId,
    reason: &str,
    at: &Ts,
) -> Result<MemoryDropAnswer, Error> {
    let home = writer.home().to_path_buf();
    let replay = writer.replay();
    let proposal = memory_proposal(replay, id)?;
    proposing::droppable(replay, id)?;
    let filing = Filing {
        platform,
        home: &home,
    };
    let mut unfiled = None;
    let mut half_filed = false;
    if filed(proposal) {
        let project = replay.queue.project(id).unwrap_or_default().to_owned();
        let memory = body_of(platform, &home, proposal)?;
        let file = memory::file(&project, &memory.name)?;
        platform.file_state(&home.join(&file))?;
        if let Some(error) = filing.turn(Some(id))?.remove(id) {
            return Err(error);
        }
        let held = filing.text(&file)?;
        match filing.text(&memory::staged(id))? {
            Some(own) if held.as_ref() != Some(&own) => {
                half_filed = true;
                filing.put_right(&project, &own)?;
            }
            Some(_) | None => {
                let ledger = writer.held().look(platform)?;
                let shared = holds_another(&filing, &ledger, replay, proposal, &project, &memory)?;
                if !shared && held.as_deref().is_some_and(is_daniels) {
                    return Err(refused(format!(
                        "{} is a memory of Daniel's word, which is retired only through a memory review's ask: dropping {id} would remove it",
                        file.display()
                    )));
                }
                filing.unstage(id)?;
                if !shared {
                    unfiled = filing.unfile(&project, &memory.name)?;
                }
            }
        }
    }
    append(
        platform,
        writer,
        &[json!({
            "ts": at.as_str(), "task": TEAM_TASK, "event": ProposalDropped::KIND,
            "proposal": id.as_str(), "reason": reason,
        })],
    )?;
    if half_filed {
        filing.unstage(id)?;
    }
    Ok(MemoryDropAnswer {
        proposal: id.to_string(),
        unfiled: unfiled.map(|path| path.display().to_string()),
    })
}

fn holds_another(
    filing: &Filing<'_>,
    ledger: &Text,
    replay: &Replay,
    proposal: &Proposal,
    project: &str,
    memory: &Memory,
) -> Result<bool, Error> {
    let held = filing.text(&memory::file(project, &memory.name)?)?;
    if memory::mark(held.as_deref()) == memory::mark(Some(&memory.text)) {
        return Ok(false);
    }
    let approvals = approvals(ledger)?;
    let own = approvals.get(proposal.id.as_str());
    for other in replay.queue.proposals().proposals() {
        if other.id == proposal.id
            || !filed(other)
            || !is_memory(other)
            || replay.queue.project(&other.id) != Some(project)
            || approvals.get(other.id.as_str()) <= own
        {
            continue;
        }
        if body_of(filing.platform, filing.home, other).is_ok_and(|other| other.name == memory.name)
        {
            return Ok(true);
        }
    }
    Ok(false)
}

fn approvals(ledger: &Text) -> Result<BTreeMap<String, usize>, Error> {
    Ok(task_events(ledger, TEAM_TASK)?
        .iter()
        .enumerate()
        .filter(|(_, event)| {
            event.get("event").and_then(Value::as_str) == Some(ProposalApproved::KIND)
        })
        .filter_map(|(at, event)| {
            let id = event.get("proposal").and_then(Value::as_str)?;
            Some((id.to_owned(), at))
        })
        .collect())
}

fn regrouped(
    platform: &dyn Platform,
    home: &Path,
    project: &str,
    map: &str,
    dry_run: bool,
) -> Result<Changed, Error> {
    let directory_path = memory::index(project)?
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_default();
    let parsed = memory::Map::parse(map).map_err(|problems| refused(problems.join("\n")))?;
    let directory = memory::read_directory(platform, home, project)?;
    let plan =
        memory::regroup(&directory, &parsed).map_err(|problems| refused(problems.join("\n")))?;
    let mut lines = Vec::new();
    if dry_run {
        lines.push("dry run: nothing written".to_owned());
    } else {
        for (file, text) in &plan.notes {
            if directory.files.get(file) != Some(text) {
                platform
                    .replace_atomically(&home.join(&directory_path).join(file), text.as_bytes())?;
            }
        }
        if directory.files.get(memory::INDEX) != Some(&plan.index) {
            platform.replace_atomically(
                &home.join(&directory_path).join(memory::INDEX),
                plan.index.as_bytes(),
            )?;
        }
        for file in &plan.remove {
            remove_if_there(platform, &home.join(&directory_path).join(file))?;
        }
        for retired in plan.retire.iter().filter(|retired| retired.present) {
            remove_if_there(platform, &home.join(memory::file(project, &retired.name)?))?;
        }
    }
    lines.extend(plan.lines);
    Ok(Changed::Regrouped(MemoryRegroupAnswer {
        lines,
        warnings: plan.warnings,
    }))
}

fn remove_if_there(platform: &dyn Platform, path: &Path) -> Result<(), Error> {
    if platform.file_state(path)?.is_some() {
        platform.remove(path)?;
    }
    Ok(())
}

fn listed(platform: &dyn Platform, home: &Path, replay: &Replay) -> MemoryListAnswer {
    let queue = &replay.queue;
    MemoryListAnswer {
        items: queue
            .proposals()
            .proposals()
            .iter()
            .filter(|proposal| is_memory(proposal))
            .map(|proposal| {
                let project = queue.project(&proposal.id).unwrap_or_default().to_owned();
                let file = filed(proposal)
                    .then(|| body_of(platform, home, proposal).ok())
                    .flatten()
                    .and_then(|memory| memory::file(&project, &memory.name).ok())
                    .filter(|file| matches!(platform.file_state(&home.join(file)), Ok(Some(_))))
                    .map(|file| file.display().to_string());
                MemoryItem {
                    proposal: proposal.id.to_string(),
                    kind: proposal.kind.as_str().to_owned(),
                    state: proposal.state.name().to_owned(),
                    summary: queue.summary(&proposal.id).unwrap_or_default().to_owned(),
                    body: proposal.body.to_string(),
                    from: queue
                        .from(&proposal.id)
                        .iter()
                        .map(ToString::to_string)
                        .collect(),
                    project,
                    file,
                }
            })
            .collect(),
    }
}

fn finished(platform: &dyn Platform, home: &Path, replay: &Replay) -> Result<Vec<String>, Error> {
    let filing = Filing { platform, home };
    let mut said = Vec::new();
    let unturned = filing.turn(None)?;
    for (id, why) in &unturned {
        said.push(format!(
            "{id}'s staged copy cannot be turned from its old names, so nothing is filed from it: {why}"
        ));
    }
    for id in filing.staged_proposals()? {
        let proposal = replay.queue.proposals().get(&id);
        match (proposal, replay.queue.project(&id)) {
            (Some(proposal), Some(project)) if filed(proposal) => {
                if unturned.contains_key(&id) {
                    continue;
                }
                match filing.finish(&id, project) {
                    Ok(Some(file)) => said.push(format!(
                        "{id} was approved before teamd stopped: filed {}",
                        file.display()
                    )),
                    Ok(None) => filing.unstage(&id)?,
                    Err(error) => said.push(format!(
                        "{id} was approved before teamd stopped and is not filed: {error}"
                    )),
                }
            }
            _ => {
                filing.unstage(&id)?;
                said.push(format!(
                    "{id}'s staged memory was removed: its proposal is not approved"
                ));
            }
        }
    }
    Ok(said)
}

fn append(platform: &dyn Platform, writer: &mut Writer, events: &[Value]) -> Result<(), Error> {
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

fn unexpected(changed: &Changed) -> Error {
    Error::from(TeamdReason::WriterAnswerUnexpected(format!(
        "the memories' writer job answered {changed:?}"
    )))
}
