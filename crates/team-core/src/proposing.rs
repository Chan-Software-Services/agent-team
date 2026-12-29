use std::collections::{BTreeMap, BTreeSet, HashSet};

use jiff::Timestamp;
use serde_json::{Map, Value, json};
use team_model::error::{Error, ItemReason};
use team_model::event::{
    FindingFate, FindingNote, ProposalApprovedBy, ProposalKind, ProposalSize, proposal_paths,
};
use team_model::ids::{BodyHash, DoorRef, FindingId, ProposalId, TEAM_TASK, TaskId, Ts};
use team_model::proposal::{ProposalInput, ProposalState, Readiness};
use team_model::registry::Triage;

use crate::queue::{self, Cleared, Outside, View, after_form};
use crate::replay::Replay;

pub const EXPIRE_DAYS: i64 = 30;
pub const PRIORITY: u64 = 2;
pub const SIZE: ProposalSize = ProposalSize::Medium;
pub const QUEUED: &str = "tasks/queued";
pub const INDEX: &str = "index.md";
pub const KEYS: &[&str] = &[
    "kind", "project", "summary", "priority", "size", "after", "waits", "from", "guarded", "alone",
    "takes",
];
const FILE_KEYS: &[&str] = &[
    "summary", "project", "priority", "size", "after", "waits", "from", "opened", "takes", "alone",
    "guarded",
];

pub type Projects = Result<BTreeMap<String, Triage>, String>;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Fields {
    pub kind: Option<ProposalKind>,
    pub project: Option<String>,
    pub summary: Option<String>,
    pub priority: Option<u64>,
    pub size: Option<ProposalSize>,
    pub path: Option<String>,
    pub after: Option<Vec<String>>,
    pub waits: Option<String>,
    pub from: Option<Vec<TaskId>>,
    pub guarded: Option<String>,
    pub alone: Option<bool>,
    pub takes: Option<Vec<ProposalId>>,
}

impl Fields {
    #[must_use]
    pub fn is_empty(&self) -> bool {
        *self == Fields::default()
    }

    fn write(&self, line: &mut Map<String, Value>, every: bool) {
        let mut put = |key: &str, value: Value| {
            line.insert(key.to_owned(), value);
        };
        if let Some(kind) = self.kind {
            put("kind", json!(kind.as_str()));
        }
        if let Some(project) = &self.project {
            put("project", json!(project));
        }
        if let Some(summary) = &self.summary {
            put("summary", json!(summary));
        }
        if let Some(priority) = self.priority {
            put("priority", json!(priority));
        }
        if let Some(size) = self.size {
            put("size", json!(size.as_str()));
        }
        if let Some(path) = self.path.as_ref().filter(|path| every || !path.is_empty()) {
            put("path", json!(path));
        }
        let listed = |values: &[String]| every || !values.is_empty();
        if let Some(after) = self.after.as_ref().filter(|after| listed(after)) {
            put("after", json!(after));
        }
        if let Some(waits) = self
            .waits
            .as_ref()
            .filter(|waits| every || !waits.is_empty())
        {
            put("waits", json!(waits));
        }
        if let Some(from) = self.from.as_ref().filter(|from| every || !from.is_empty()) {
            put("from", json!(from));
        }
        if let Some(guarded) = self
            .guarded
            .as_ref()
            .filter(|guarded| every || !guarded.is_empty())
        {
            put("guarded", json!(guarded));
        }
        if let Some(alone) = self.alone.filter(|alone| every || *alone) {
            put("alone", json!(alone));
        }
        if let Some(takes) = self
            .takes
            .as_ref()
            .filter(|takes| every || !takes.is_empty())
        {
            put("takes", json!(takes));
        }
    }

    fn problems(&self, proposal: &ProposalId, projects: &Projects) -> Vec<String> {
        let mut problems = Vec::new();
        let one_line = |key: &str, text: &str, problems: &mut Vec<String>| {
            if text.contains(['\n', '\r']) {
                problems.push(format!("its {key} is more than one line"));
            }
        };
        if let Some(project) = &self.project {
            if project.is_empty() {
                problems.push("it names no project".to_owned());
            } else if let Ok(known) = projects
                && !known.contains_key(project)
            {
                problems.push(format!("project {project} is not in projects.toml"));
            }
            one_line("project", project, &mut problems);
        }
        if let Some(summary) = &self.summary {
            if summary.trim().is_empty() {
                problems.push("its summary is empty".to_owned());
            }
            one_line("summary", summary, &mut problems);
        }
        if let Some(priority) = self.priority
            && !(1..=4).contains(&priority)
        {
            problems.push(format!("priority {priority} is not 1, 2, 3 or 4"));
        }
        if let Some(path) = &self.path
            && !path.is_empty()
            && !proposal_paths().contains(&path.as_str())
        {
            problems.push(format!(
                "path {path} is not {}",
                proposal_paths().join(", ")
            ));
        }
        if let Some(waits) = &self.waits {
            one_line("waits line", waits, &mut problems);
        }
        if let Some(guarded) = &self.guarded {
            one_line("guarded line", guarded, &mut problems);
        }
        if let Some(after) = &self.after {
            for condition in after {
                if condition.trim().is_empty() || condition.contains([',', '\n', '\r']) {
                    problems.push(format!("after condition '{condition}' is no one condition"));
                } else {
                    problems.extend(after_form(condition));
                }
            }
        }
        if self
            .takes
            .as_ref()
            .is_some_and(|takes| takes.contains(proposal))
        {
            problems.push("it takes itself".to_owned());
        }
        problems
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Approver {
    Coordinator(String),
    Daniel { message: DoorRef, body: BodyHash },
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Changes {
    pub events: Vec<Value>,
    pub lines: Vec<String>,
}

fn refused(why: impl Into<String>) -> Error {
    Error::from(ItemReason::QueueRefused(why.into()))
}

fn refused_all(problems: &[String]) -> Error {
    refused(problems.join("\n"))
}

fn named(proposal: &ProposalId, problems: Vec<String>) -> Vec<String> {
    problems
        .into_iter()
        .map(|problem| format!("{proposal}: {problem}"))
        .collect()
}

fn line(at: &Ts, task: &str, event: &str, proposal: &ProposalId) -> Map<String, Value> {
    let mut line = Map::new();
    line.insert("ts".to_owned(), json!(at));
    line.insert("task".to_owned(), json!(task));
    line.insert("event".to_owned(), json!(event));
    line.insert("proposal".to_owned(), json!(proposal));
    line
}

#[must_use]
pub fn kind_of(name: &str) -> Option<ProposalKind> {
    serde_json::from_value(Value::String(name.to_owned())).ok()
}

pub fn propose(
    replay: &Replay,
    proposal: &ProposalId,
    fields: &Fields,
    body: &BodyHash,
    projects: &Projects,
    at: &Ts,
) -> Result<Value, Error> {
    replay
        .queue
        .proposals()
        .next(proposal, ProposalInput::Propose)?;
    let mut fields = fields.clone();
    let mut missing = Vec::new();
    if fields.project.is_none() {
        missing.push(format!("{proposal}: it names no project"));
    }
    if fields.summary.is_none() {
        missing.push(format!("{proposal}: its summary is empty"));
    }
    fields.kind.get_or_insert(ProposalKind::Work);
    fields.priority.get_or_insert(PRIORITY);
    fields.size.get_or_insert(SIZE);
    let mut problems = missing;
    problems.extend(named(proposal, fields.problems(proposal, projects)));
    if !problems.is_empty() {
        return Err(refused_all(&problems));
    }
    let mut event = line(at, TEAM_TASK, "proposal-proposed", proposal);
    fields.write(&mut event, false);
    event.insert("body".to_owned(), json!(body));
    Ok(Value::Object(event))
}

pub fn amend(
    replay: &Replay,
    proposal: &ProposalId,
    fields: &Fields,
    body: Option<&BodyHash>,
    projects: &Projects,
    at: &Ts,
) -> Result<Option<Value>, Error> {
    replay
        .queue
        .proposals()
        .next(proposal, ProposalInput::Amend)?;
    if fields.is_empty() && body.is_none() {
        return Err(refused(format!(
            "{proposal}: an amend changes at least one field or the body"
        )));
    }
    let event = amended(replay, proposal, fields, body, projects, at)?;
    Ok((!replay.queue.unchanged_by(proposal, fields, body)).then_some(event))
}

#[must_use]
pub fn unchanged(proposal: &ProposalId) -> Error {
    refused(format!(
        "{proposal}: the amend leaves every field as it was, so nothing is logged"
    ))
}

fn amended(
    replay: &Replay,
    proposal: &ProposalId,
    fields: &Fields,
    body: Option<&BodyHash>,
    projects: &Projects,
    at: &Ts,
) -> Result<Value, Error> {
    replay
        .queue
        .proposals()
        .next(proposal, ProposalInput::Amend)?;
    let mut problems = Vec::new();
    for (key, emptied) in [
        ("project", fields.project.as_deref() == Some("")),
        ("summary", fields.summary.as_deref() == Some("")),
    ] {
        if emptied {
            problems.push(format!("{proposal}: its {key} cannot be emptied"));
        }
    }
    if problems.is_empty() {
        problems.extend(named(proposal, fields.problems(proposal, projects)));
    }
    if !problems.is_empty() {
        return Err(refused_all(&problems));
    }
    let mut event = line(at, TEAM_TASK, "proposal-amended", proposal);
    fields.write(&mut event, true);
    if let Some(body) = body {
        event.insert("body".to_owned(), json!(body));
    }
    Ok(Value::Object(event))
}

pub fn ready(
    replay: &Replay,
    outside: &Outside,
    proposal: &ProposalId,
    at: &Ts,
) -> Result<Changes, Error> {
    if replay.queue.proposals().state(proposal) == Some(ProposalState::Opened)
        && let Some(task) = replay.queue.opened_by(proposal)
    {
        return Err(refused(format!(
            "{proposal}: {task} opened it, so it is ready for no other task"
        )));
    }
    replay
        .queue
        .proposals()
        .next(proposal, ProposalInput::Amend)?;
    let Some(Cleared { now, without_waits }) = queue::cleared(replay, outside, proposal) else {
        return Err(refused(format!(
            "{proposal}: no task opens it: it is filed, or it left the queue with the proposal that takes it"
        )));
    };
    if now.readiness == Readiness::Ready {
        return Ok(Changes {
            events: Vec::new(),
            lines: vec![format!("{proposal} is ready already: it waits on nothing")],
        });
    }
    let mut blockers = Vec::new();
    if !without_waits.reasons.is_empty() {
        blockers.push(format!("it waits for {}", listing(&without_waits.reasons)));
    }
    blockers.extend(without_waits.problems.iter().cloned());
    blockers.extend(
        takers(replay, proposal)
            .iter()
            .map(|taker| format!("{taker} takes it")),
    );
    if without_waits.readiness != Readiness::Ready {
        return Err(refused(format!(
            "{proposal}: it would still not be ready, so nothing is logged: {}",
            blockers.join("; ")
        )));
    }
    let mut event = line(at, TEAM_TASK, "proposal-amended", proposal);
    Fields {
        after: (!now.after.is_empty()).then(Vec::new),
        waits: now.waits.as_ref().map(|_| String::new()),
        ..Fields::default()
    }
    .write(&mut event, true);
    Ok(Changes {
        events: vec![Value::Object(event)],
        lines: vec![format!("{proposal} is ready: its waits are cleared")],
    })
}

pub fn approve(
    replay: &Replay,
    proposal: &ProposalId,
    approver: &Approver,
    at: &Ts,
) -> Result<Value, Error> {
    not_memory(
        replay,
        proposal,
        &format!("team memory approve {proposal} files it"),
    )?;
    let proposals = replay.queue.proposals();
    proposals.next(proposal, ProposalInput::Approve)?;
    let mut event = line(at, TEAM_TASK, "proposal-approved", proposal);
    match approver {
        Approver::Coordinator(reason) => {
            if reason.trim().is_empty() {
                return Err(refused(format!(
                    "{proposal}: the coordinator's approval names its reason"
                )));
            }
            event.insert("by".to_owned(), json!("coordinator"));
            event.insert("note".to_owned(), json!(reason));
        }
        Approver::Daniel { message, body } => {
            let current = proposals.get(proposal).map(|known| &known.body);
            if current != Some(body) {
                return Err(refused(format!(
                    "{proposal}: its body changed while message {} was read, so the word approves a body it no longer has: ask Daniel to approve it as it is now",
                    message.id()
                )));
            }
            event.insert("by".to_owned(), json!("daniel"));
            event.insert("message".to_owned(), json!(message));
        }
    }
    Ok(Value::Object(event))
}

pub fn droppable(replay: &Replay, proposal: &ProposalId) -> Result<(), Error> {
    let proposals = replay.queue.proposals();
    proposals.next(proposal, ProposalInput::Drop)?;
    if proposals.state(proposal) != Some(ProposalState::Opened) {
        return Ok(());
    }
    let task = replay.queue.opened_by(proposal);
    if task.is_some_and(|task| crate::queue::unbuilt(replay, task.as_str()).is_some()) {
        return Ok(());
    }
    let task = task.map_or_else(|| "its task".to_owned(), ToString::to_string);
    Err(refused(format!(
        "proposal {proposal} is opened already: a task builds it; only once {task} closes with no whole merge may it be dropped"
    )))
}

fn not_memory(replay: &Replay, proposal: &ProposalId, command: &str) -> Result<(), Error> {
    let Some(kind) = replay
        .queue
        .proposals()
        .get(proposal)
        .map(|known| known.kind)
        .filter(|kind| matches!(kind, ProposalKind::Fact | ProposalKind::Rule))
    else {
        return Ok(());
    };
    Err(refused(format!(
        "{proposal} is a {} proposal, a memory: {command}",
        kind.as_str()
    )))
}

pub fn drop(replay: &Replay, proposal: &ProposalId, reason: &str, at: &Ts) -> Result<Value, Error> {
    not_memory(
        replay,
        proposal,
        &format!("team memory drop {proposal} --reason <text> drops it"),
    )?;
    droppable(replay, proposal)?;
    if reason.trim().is_empty() {
        return Err(refused(format!("{proposal}: a drop names its reason")));
    }
    let mut event = line(at, TEAM_TASK, "proposal-dropped", proposal);
    event.insert("reason".to_owned(), json!(reason));
    Ok(Value::Object(event))
}

fn opened(replay: &Replay, task: &TaskId) -> bool {
    replay
        .lifecycles
        .get(task.as_str())
        .is_some_and(|state| !state.opened_at.is_null())
}

fn takers(replay: &Replay, proposal: &ProposalId) -> Vec<ProposalId> {
    let queue = &replay.queue;
    queue
        .proposals()
        .proposals()
        .iter()
        .filter(|other| {
            other.id != *proposal
                && matches!(
                    other.state,
                    ProposalState::Proposed | ProposalState::Approved | ProposalState::Opened
                )
                && queue.takes(&other.id).contains(proposal)
        })
        .map(|other| other.id.clone())
        .collect()
}

fn listing(names: &[String]) -> String {
    match names {
        [] => String::new(),
        [one] => one.clone(),
        [rest @ .., last] => format!("{} and {last}", rest.join(", ")),
    }
}

pub fn take(
    replay: &Replay,
    task: &TaskId,
    proposals: &[ProposalId],
    part: bool,
    at: &Ts,
) -> Result<Changes, Error> {
    let queue = &replay.queue;
    let mut refusals = Vec::new();
    let opened_task = opened(replay, task);
    if !opened_task {
        refusals.push(format!("{task} has no opened in the ledger"));
    } else if let Some(closed) = queue.closed_at(task) {
        refusals.push(format!("{task} closed at {closed}"));
    }
    let projects: Vec<String> = queue
        .task_projects(task)
        .map(|projects| projects.iter().cloned().collect())
        .unwrap_or_default();
    let mut seen = HashSet::new();
    let mut changes = Changes::default();
    for proposal in proposals {
        if !seen.insert(proposal) {
            continue;
        }
        let state = queue.proposals().state(proposal);
        if !matches!(
            state,
            Some(ProposalState::Proposed | ProposalState::Approved | ProposalState::Opened)
        ) {
            refusals.push(format!("{proposal} is not queued"));
            continue;
        }
        let project = queue.project(proposal).unwrap_or_default();
        if opened_task && !projects.iter().any(|known| known == project) {
            let theirs = if projects.is_empty() {
                "none".to_owned()
            } else {
                projects.join(", ")
            };
            refusals.push(format!(
                "{proposal}: its project {project} is none of {task}'s ({theirs})"
            ));
        }
        let opener = queue.opened_by(proposal);
        if part {
            let from = queue.from(proposal);
            changes
                .lines
                .push(format!("{task} builds part of {proposal}"));
            if state != Some(ProposalState::Opened) && !from.contains(task) {
                let mut from = from.to_vec();
                from.push(task.clone());
                let mut event = line(at, TEAM_TASK, "proposal-amended", proposal);
                event.insert("from".to_owned(), json!(from));
                changes.events.push(Value::Object(event));
            }
            continue;
        }
        if let Some(opener) = opener.filter(|opener| *opener != task) {
            refusals.push(format!(
                "{proposal}: {opener} opened it; give --part when {task} builds part of it"
            ));
            continue;
        }
        let takers: Vec<String> = takers(replay, proposal)
            .iter()
            .map(ToString::to_string)
            .collect();
        if !takers.is_empty() {
            let verb = if takers.len() == 1 { "takes" } else { "take" };
            refusals.push(format!(
                "{proposal}: {} {verb} it; give --part when {task} builds part of it",
                listing(&takers)
            ));
            continue;
        }
        changes.lines.push(format!("took {proposal} for {task}"));
        if opener.is_none() {
            if let Err(error) = queue.proposals().next(proposal, ProposalInput::Open) {
                refusals.push(error.to_string());
                continue;
            }
            changes.events.push(Value::Object(line(
                at,
                task.as_str(),
                "proposal-opened",
                proposal,
            )));
        }
    }
    if refusals.is_empty() {
        Ok(changes)
    } else {
        Err(refused_all(&refusals))
    }
}

fn row_value(key: &str, cell: &str) -> Result<Fields, String> {
    let list = |cell: &str| -> Vec<String> {
        cell.split(',')
            .map(str::trim)
            .filter(|part| !part.is_empty())
            .map(str::to_owned)
            .collect()
    };
    let required = |what: &str| -> Result<(), String> {
        if cell.is_empty() {
            Err(format!("its {what} cannot be emptied"))
        } else {
            Ok(())
        }
    };
    let mut fields = Fields::default();
    match key {
        "kind" => {
            required("kind")?;
            fields.kind = Some(kind_of(cell).ok_or_else(|| {
                format!("kind {cell} is not {}", ProposalKind::CHOICES.join(", "))
            })?);
        }
        "project" => {
            required("project")?;
            fields.project = Some(cell.to_owned());
        }
        "summary" => {
            required("summary")?;
            fields.summary = Some(cell.to_owned());
        }
        "priority" => {
            required("priority")?;
            fields.priority = Some(
                cell.parse()
                    .map_err(|_| format!("priority {cell} is not 1, 2, 3 or 4"))?,
            );
        }
        "size" => {
            required("size")?;
            fields.size = Some(ProposalSize::from_name(cell).ok_or_else(|| {
                format!("size {cell} is not {}", ProposalSize::CHOICES.join(", "))
            })?);
        }
        "after" => fields.after = Some(list(cell)),
        "waits" => fields.waits = Some(cell.to_owned()),
        "from" => {
            fields.from = Some(
                list(cell)
                    .iter()
                    .map(|task| TaskId::new(task).map_err(|error| error.to_string()))
                    .collect::<Result<_, _>>()?,
            );
        }
        "guarded" => fields.guarded = Some(cell.to_owned()),
        "alone" => {
            fields.alone = Some(match cell {
                "yes" => true,
                "" | "no" => false,
                _ => return Err(format!("alone {cell} is not yes or no")),
            });
        }
        "takes" => {
            fields.takes = Some(
                list(cell)
                    .iter()
                    .map(|id| ProposalId::new(id).map_err(|error| error.to_string()))
                    .collect::<Result<_, _>>()?,
            );
        }
        _ => return Err(format!("{key} is no field of a proposal")),
    }
    Ok(fields)
}

fn merge(into: &mut Fields, from: Fields) {
    let Fields {
        kind,
        project,
        summary,
        priority,
        size,
        path,
        after,
        waits,
        from: tasks,
        guarded,
        alone,
        takes,
    } = from;
    into.kind = kind.or(into.kind);
    into.project = project.or(into.project.take());
    into.summary = summary.or(into.summary.take());
    into.priority = priority.or(into.priority);
    into.size = size.or(into.size);
    into.path = path.or(into.path.take());
    into.after = after.or(into.after.take());
    into.waits = waits.or(into.waits.take());
    into.from = tasks.or(into.from.take());
    into.guarded = guarded.or(into.guarded.take());
    into.alone = alone.or(into.alone);
    into.takes = takes.or(into.takes.take());
}

pub fn set(replay: &Replay, table: &str, projects: &Projects, at: &Ts) -> Result<Changes, Error> {
    let mut rows = table
        .split('\n')
        .enumerate()
        .map(|(at, text)| (at + 1, text.strip_suffix('\r').unwrap_or(text)));
    let Some((_, header)) = rows.next() else {
        return Err(refused("1: the table has no header"));
    };
    let columns: Vec<&str> = header.split('\t').map(str::trim).collect();
    let mut seen = HashSet::new();
    let header_problem = match columns.split_first() {
        Some((&"proposal", keys)) if !keys.is_empty() => keys.iter().find_map(|key| {
            if !KEYS.contains(key) {
                Some(format!(
                    "1: {key} is no field of a proposal, which are {}",
                    KEYS.join(", ")
                ))
            } else if !seen.insert(*key) {
                Some(format!("1: {key} is a column twice"))
            } else {
                None
            }
        }),
        _ => Some(format!(
            "1: the header is not proposal, then the fields to set, tab-separated: {}",
            KEYS.join(", ")
        )),
    };
    if let Some(problem) = header_problem {
        return Err(refused(problem));
    }
    let mut refusals = Vec::new();
    let mut done = HashSet::new();
    let mut changes = Changes::default();
    for (number, text) in rows {
        if text.trim().is_empty() {
            continue;
        }
        let cells: Vec<&str> = text.split('\t').map(str::trim).collect();
        if cells.len() != columns.len() {
            refusals.push(format!(
                "{number}: the row has {} cells, the header {}",
                cells.len(),
                columns.len()
            ));
            continue;
        }
        let id = cells.first().copied().unwrap_or_default();
        let Ok(proposal) = ProposalId::new(id) else {
            refusals.push(format!("{number}: {id} is no proposal id"));
            continue;
        };
        if !done.insert(proposal.clone()) {
            refusals.push(format!("{number}: {proposal} is on two rows"));
            continue;
        }
        let mut fields = Fields::default();
        let mut problems = Vec::new();
        for (key, cell) in columns.iter().zip(&cells).skip(1) {
            match row_value(key, cell) {
                Ok(value) => merge(&mut fields, value),
                Err(problem) => problems.push(problem),
            }
        }
        if problems.is_empty() {
            match amended(replay, &proposal, &fields, None, projects, at) {
                Ok(event) => changes.events.push(event),
                Err(error) => problems.extend(error.to_string().lines().map(|line| {
                    line.strip_prefix(&format!("{proposal}: "))
                        .unwrap_or(line)
                        .to_owned()
                })),
            }
        }
        refusals.extend(
            problems
                .into_iter()
                .map(|problem| format!("{number}: {proposal}: {problem}")),
        );
    }
    if !refusals.is_empty() {
        return Err(refused_all(&refusals));
    }
    let count = changes.events.len();
    changes.lines.push(format!(
        "set {count} {}",
        if count == 1 { "proposal" } else { "proposals" }
    ));
    Ok(changes)
}

#[must_use]
pub fn tidy(view: &View, at: &Ts) -> Changes {
    let mut changes = Changes::default();
    for item in &view.ready {
        if item.state != ProposalState::Approved || item.opened.is_some() {
            continue;
        }
        let [task] = item.citing.as_slice() else {
            continue;
        };
        changes.events.push(Value::Object(line(
            at,
            task.as_str(),
            "proposal-opened",
            &item.id,
        )));
        changes
            .lines
            .push(format!("linked {} to {task}: its plan cites it", item.id));
    }
    changes
}

pub fn expiries(replay: &Replay, now: Timestamp) -> Result<Changes, Error> {
    let at = Ts::new(format!("{now:.0}"))?;
    let queue = &replay.queue;
    let mut changes = Changes::default();
    for proposal in queue.proposals().proposals() {
        if proposal.state != ProposalState::Proposed {
            continue;
        }
        let due = queue
            .proposed_at(&proposal.id)
            .and_then(|ts| ts.as_str().parse::<Timestamp>().ok())
            .is_some_and(|then| {
                now.as_second().saturating_sub(then.as_second()) >= EXPIRE_DAYS * 86_400
            });
        if due {
            changes.events.push(Value::Object(line(
                &at,
                TEAM_TASK,
                "proposal-expired",
                &proposal.id,
            )));
            changes.lines.push(format!(
                "proposal {} expired: nobody approved it in {EXPIRE_DAYS} days",
                proposal.id
            ));
        }
    }
    Ok(changes)
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Queued {
    pub files: BTreeSet<String>,
    pub taken: BTreeMap<String, TaskId>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Imported {
    pub proposal: ProposalId,
    pub body: Vec<u8>,
    pub events: Vec<Value>,
    pub lines: Vec<String>,
}

struct Front {
    keys: Vec<(String, String)>,
    body: String,
}

fn front(text: &str) -> Result<Front, String> {
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    let Some(rest) = text.strip_prefix("---\n") else {
        return Err("it opens with no front matter, a \"---\" line".to_owned());
    };
    let mut keys: Vec<(String, String)> = Vec::new();
    let mut rest = rest;
    while !rest.is_empty() {
        let (line, after) = rest.split_once('\n').unwrap_or((rest, ""));
        rest = after;
        if line == "---" {
            return Ok(Front {
                keys,
                body: rest.to_owned(),
            });
        }
        let Some((key, value)) = line.split_once(':') else {
            return Err(format!(
                "front matter line '{line}' is no \"<key>: <value>\""
            ));
        };
        let key = key.trim();
        if !FILE_KEYS.contains(&key) {
            return Err(format!("front matter key {key} is no key of a queue file"));
        }
        if keys.iter().any(|(known, _)| known == key) {
            return Err(format!("front matter key {key} is given twice"));
        }
        keys.push((key.to_owned(), value.trim().to_owned()));
    }
    Err("its front matter has no closing \"---\" line".to_owned())
}

fn parts(value: &str) -> Vec<String> {
    value
        .split(',')
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .map(str::to_owned)
        .collect()
}

fn unfiled(name: &str) -> &str {
    name.strip_suffix(".md").unwrap_or(name)
}

fn numberless(stem: &str) -> &str {
    match stem.rsplit_once('-') {
        Some((head, tail))
            if !tail.is_empty() && tail.bytes().all(|byte| byte.is_ascii_digit()) =>
        {
            head
        }
        _ => stem,
    }
}

#[must_use]
pub fn review_notes(name: &str) -> bool {
    numberless(unfiled(name)).ends_with("-review-notes")
}

fn redesign(name: &str) -> bool {
    unfiled(name)
        .rsplit_once("-redesign-t")
        .is_some_and(|(_, task)| !task.is_empty() && task.bytes().all(|byte| byte.is_ascii_digit()))
}

fn free_review_notes(replay: &Replay, file: &str, queued: &Queued) -> Option<ProposalId> {
    let base = numberless(unfiled(file));
    (2..).map(|k| format!("{base}-{k}")).find_map(|name| {
        let proposal = ProposalId::new(&name).ok()?;
        (replay.queue.proposals().get(&proposal).is_none() && !queued.files.contains(&name))
            .then_some(proposal)
    })
}

fn reviewed_task(name: &str, from: &[TaskId]) -> Option<TaskId> {
    from.first().cloned().or_else(|| {
        unfiled(name).split('-').find_map(|word| {
            word.strip_prefix('t')
                .and_then(|n| TaskId::new(format!("T{n}")).ok())
        })
    })
}

struct Note {
    review: Ts,
    number: u64,
    note: FindingNote,
    design: bool,
}

fn notes(body: &str, file: &str) -> (Vec<Note>, Vec<String>) {
    let mut found = Vec::new();
    let mut lines = Vec::new();
    let mut review: Option<Ts> = None;
    for text in body.lines() {
        if text.starts_with("## ") {
            review = None;
            continue;
        }
        if let Some(rest) = text.strip_prefix("Review: ") {
            review = rest
                .split(',')
                .next()
                .and_then(|ts| Ts::new(ts.trim()).ok());
            continue;
        }
        let Some(rest) = text.strip_prefix("- Note ") else {
            continue;
        };
        let Some((number, rest)) = rest.split_once(' ') else {
            continue;
        };
        let Ok(number) = number.parse::<u64>() else {
            continue;
        };
        let scope = rest
            .strip_prefix('(')
            .and_then(|rest| rest.split_once(')'))
            .map(|(scope, _)| scope);
        let parsed = scope.and_then(|scope| {
            let (note, design) = match scope.split_once(", ") {
                Some((note, "design")) => (note, true),
                Some(_) => return None,
                None => (scope, false),
            };
            let note = match note {
                "change" => FindingNote::Change,
                "before" => FindingNote::Before,
                _ => return None,
            };
            Some((note, design))
        });
        match (review.clone(), parsed) {
            (Some(review), Some((note, design))) => found.push(Note {
                review,
                number,
                note,
                design,
            }),
            (None, _) => lines.push(format!(
                "{QUEUED}/{file}: note {number} is under no \"Review: <ts>\" line, so it is no finding; the body keeps it"
            )),
            (Some(_), None) => lines.push(format!(
                "{QUEUED}/{file}: note {number}'s scope is not change or before, so it is no finding; the body keeps it"
            )),
        }
    }
    (found, lines)
}

fn value<'front>(front: &'front Front, key: &str) -> Option<&'front str> {
    front
        .keys
        .iter()
        .find(|(known, _)| known == key)
        .map(|(_, value)| value.as_str())
        .filter(|value| !value.is_empty())
}

fn triage_waiting(kind: ProposalKind, waits: Option<&str>) -> bool {
    kind == ProposalKind::ReviewNotes && waits.is_some_and(|waits| waits.contains("triage"))
}

#[must_use]
pub fn imported(replay: &Replay, file: &str, text: &str) -> bool {
    let hash = front(text)
        .ok()
        .map(|front| BodyHash::of(front.body.as_bytes()));
    let proposals = replay.queue.proposals();
    if let Some(known) = ProposalId::new(unfiled(file))
        .ok()
        .and_then(|proposal| proposals.get(&proposal))
        && (known
            .approval
            .as_ref()
            .is_some_and(|approval| approval.by == ProposalApprovedBy::Import)
            || hash.as_ref() == Some(&known.body))
    {
        return true;
    }
    let base = numberless(unfiled(file));
    review_notes(file)
        && proposals.proposals().iter().any(|known| {
            known.kind == ProposalKind::ReviewNotes
                && numberless(known.id.as_str()) == base
                && hash.as_ref() == Some(&known.body)
        })
}

pub fn import(
    replay: &Replay,
    file: &str,
    text: &str,
    queued: &Queued,
    at: &Ts,
) -> Result<Imported, String> {
    let front = front(text)?;
    let named = ProposalId::new(unfiled(file)).map_err(|error| error.to_string())?;
    let proposals = replay.queue.proposals();
    let (proposal, taken) = match proposals.next(&named, ProposalInput::Propose) {
        Ok(_) => (named, None),
        Err(_)
            if review_notes(file)
                && proposals
                    .get(&named)
                    .is_some_and(|known| known.kind == ProposalKind::ReviewNotes) =>
        {
            let free = free_review_notes(replay, file, queued).ok_or_else(|| {
                format!("proposal {named} was proposed already, and no free id follows it")
            })?;
            (free, Some(named))
        }
        Err(error) => return Err(format!("{error}; remove or rename the file")),
    };
    let required =
        |key: &str| value(&front, key).ok_or_else(|| format!("its front matter has no {key}"));
    let summary = required("summary")?.to_owned();
    let project = required("project")?.to_owned();
    let priority = required("priority")?;
    let priority: u64 = priority
        .parse()
        .ok()
        .filter(|priority| (1..=4).contains(priority))
        .ok_or_else(|| format!("priority {priority} is not 1, 2, 3 or 4"))?;
    let size = required("size")?;
    let size = ProposalSize::from_name(size)
        .ok_or_else(|| format!("size {size} is not {}", ProposalSize::CHOICES.join(", ")))?;
    let tasks = |key: &str| -> Result<Vec<TaskId>, String> {
        value(&front, key)
            .map(parts)
            .unwrap_or_default()
            .iter()
            .map(|task| {
                TaskId::new(task)
                    .ok()
                    .filter(|task| !task.is_team())
                    .ok_or_else(|| format!("{key} names {task}, which is no task"))
            })
            .collect()
    };
    let from = tasks("from")?;
    let opened = tasks("opened")?;
    let opened = match opened.as_slice() {
        [] => None,
        [task] => Some(task.clone()),
        _ => return Err("opened names more than one task".to_owned()),
    };
    let takes = value(&front, "takes")
        .map(parts)
        .unwrap_or_default()
        .iter()
        .map(|name| ProposalId::new(unfiled(name)).map_err(|error| error.to_string()))
        .collect::<Result<Vec<_>, _>>()?;
    let alone = match value(&front, "alone") {
        None => false,
        Some("yes") => true,
        Some(other) => return Err(format!("alone {other} is not yes")),
    };
    let kind = if review_notes(file) {
        ProposalKind::ReviewNotes
    } else if redesign(file) {
        ProposalKind::Redesign
    } else {
        ProposalKind::Work
    };
    let mut lines = Vec::new();
    let mut after = Vec::new();
    for condition in value(&front, "after").map(parts).unwrap_or_default() {
        let name = unfiled(&condition);
        match queued.taken.get(name) {
            Some(task) if condition.ends_with(".md") => lines.push(format!(
                "{QUEUED}/{file}: after {condition} is met, since {task} took it (tasks/{task}/queued/{condition}), so it is not kept"
            )),
            _ => after.push(name.to_owned()),
        }
    }
    let waits = value(&front, "waits");
    let waiting = triage_waiting(kind, waits);
    let fields = Fields {
        kind: Some(kind),
        project: Some(project),
        summary: Some(summary),
        priority: Some(priority),
        size: Some(size),
        path: None,
        after: Some(after),
        waits: waits.filter(|_| !waiting).map(str::to_owned),
        from: Some(from.clone()),
        guarded: value(&front, "guarded").map(str::to_owned),
        alone: Some(alone),
        takes: Some(takes),
    };
    let body = front.body.into_bytes();
    let hash = BodyHash::of(&body);
    let mut events = Vec::new();
    let mut proposed = line(at, TEAM_TASK, "proposal-proposed", &proposal);
    fields.write(&mut proposed, false);
    proposed.insert("body".to_owned(), json!(hash));
    events.push(Value::Object(proposed));
    let approved = !waiting || opened.is_some();
    if approved {
        let mut approval = line(at, TEAM_TASK, "proposal-approved", &proposal);
        approval.insert("by".to_owned(), json!("import"));
        events.push(Value::Object(approval));
    }
    if let Some(task) = &opened {
        events.push(Value::Object(line(
            at,
            task.as_str(),
            "proposal-opened",
            &proposal,
        )));
    }
    let mut recorded = 0;
    if kind == ProposalKind::ReviewNotes {
        let (found, said) = notes(&String::from_utf8_lossy(&body), file);
        lines.extend(said);
        let task = reviewed_task(file, &from);
        let mut seen = HashSet::new();
        for note in found {
            let Some(task) = &task else {
                lines.push(format!(
                    "{QUEUED}/{file}: note {} names no reviewed task (no from: and no t<n> in its name), so it is no finding; the body keeps it",
                    note.number
                ));
                continue;
            };
            let finding = FindingId::of(task, &note.review, note.number)
                .map_err(|error| error.to_string())?;
            if !seen.insert(finding.clone()) || replay.findings.state(&finding).is_some() {
                lines.push(format!(
                    "{QUEUED}/{file}: finding {finding} is recorded already, so it is not recorded again"
                ));
                continue;
            }
            events.push(json!({
                "ts": at, "task": task, "event": "finding-recorded", "finding": finding,
                "proposal": proposal, "note": note.note.as_str(), "design": note.design,
            }));
            if approved {
                events.push(json!({
                    "ts": at, "task": task, "event": "finding-triaged", "finding": finding,
                    "fate": FindingFate::Patch.as_str(), "proposal": proposal,
                }));
            }
            recorded += 1;
        }
    }
    let state = match (&opened, approved) {
        (Some(task), _) => format!("opened by {task}"),
        (None, true) => "approved".to_owned(),
        (None, false) => "proposed, for the architecture review's triage".to_owned(),
    };
    let findings = match recorded {
        0 => String::new(),
        1 => ", with 1 finding".to_owned(),
        n => format!(", with {n} findings"),
    };
    let since = taken.map_or_else(String::new, |taken| format!(", since {taken} was taken"));
    lines.insert(
        0,
        format!("imported {QUEUED}/{file} as proposal {proposal}{since}, {state}{findings}"),
    );
    Ok(Imported {
        proposal,
        body,
        events,
        lines,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_queue_files_front_matter_may_close_on_its_last_line_with_no_newline_after_it() {
        let Ok(closed) = front("---\nsummary: one\n---") else {
            panic!("a closing line with no newline after it closes the front matter");
        };
        assert_eq!(closed.keys, [("summary".to_owned(), "one".to_owned())]);
        assert_eq!(closed.body, "");
        let Ok(with_body) = front("---\nsummary: one\n---\nthe body\nno newline") else {
            panic!("a body follows the closing line");
        };
        assert_eq!(with_body.body, "the body\nno newline");
        assert_eq!(
            front("---\nsummary: one").err().as_deref(),
            Some("its front matter has no closing \"---\" line")
        );
    }
}
