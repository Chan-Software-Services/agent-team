use std::cmp::Ordering;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use jiff::Timestamp;
use jiff::civil::Date;
use serde_json::{Number, Value};
use team_model::check::doc::StepRow;
use team_model::error::Error;
use team_model::event::{
    Closed, Done, Event, EventKind, Launch, Merged, Opened, ProposalKind, ProposalSize,
    WorktreeAdded,
};
use team_model::ids::{BodyHash, ProposalId, TaskId, Ts};
use team_model::lifecycle::{
    Cause, LifecycleState, ParkOrigin, PathRow, Phase, Status, StowState, TABLE,
};
use team_model::proposal::{Fact, Proposal, ProposalState, Proposals, Rank, Readiness, readiness};
use team_model::registry::Triage;

use crate::bodies::Store;
use crate::proposing::{self, Projects};
use crate::replay::Replay;

mod audits;
pub mod health;
mod looks;
mod memory;
pub mod rows;
pub mod steps;
mod waits;

pub use audits::{Audit, audits};
use health::{Blocker, Hold, Target};
pub(crate) use looks::on_look_path;
pub use looks::{
    ApplyError, ApplyStep, Applying, COUNTED_DAYS, CauseFault, DUE_TASKS, EXPIRED_UNLOOKED_DAYS,
    Look, LookFiles, LookProblem, RowFault, SMALL_CAUSE_NOTES, SearchFault, apply, check, list,
    look,
};
use memory::stage;
pub use memory::{is_open, open_review, reviews, until};
pub use waits::{Clock, Named};

pub const FILE: &str = "tasks/queue.md";
pub const GRACE: Duration = Duration::from_secs(900);
const CITED: &str = "From the queue: `";
const CITED_FILE: &str = "tasks/queued/";
const HEADER: &str = "# Queued work\n\nWritten by `teamd` from the ledger, after each proposal event and at each heartbeat mark; change a proposal with `team queue`, never this file.\n";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wait {
    pub text: String,
    pub since: Ts,
}

impl Wait {
    #[must_use]
    pub fn days(&self, now: SystemTime) -> u64 {
        elapsed(self.since.as_str(), now).map_or(0, |since| since.as_secs() / (24 * 60 * 60))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Fields {
    project: String,
    former_projects: Vec<(Ts, String)>,
    summary: String,
    priority: Number,
    size: ProposalSize,
    path: Option<String>,
    after: Vec<String>,
    waits: Option<Wait>,
    from: Vec<TaskId>,
    guarded: Option<String>,
    alone: bool,
    takes: Vec<ProposalId>,
    opened: Option<TaskId>,
    opened_at: Option<Ts>,
    proposed: Ts,
    body_set: Ts,
    approved: Option<Ts>,
    dropped: Option<Ts>,
    waits_set: Ts,
    freed: Option<Ts>,
    targets: Vec<(Target, Ts)>,
}

impl Fields {
    fn flaws(&self) -> Vec<String> {
        let mut flaws = Vec::new();
        if self.summary.is_empty() {
            flaws.push("its summary is empty".to_owned());
        }
        for (name, text) in [
            ("summary", Some(&self.summary)),
            ("waits", self.waits.as_ref().map(|wait| &wait.text)),
            ("guarded", self.guarded.as_ref()),
        ] {
            if text.is_some_and(|text| text.contains(['\n', '\r'])) {
                flaws.push(format!("its {name} is more than one line"));
            }
        }
        flaws
    }

    fn misranked(&self) -> Option<String> {
        (!matches!(self.priority.as_u64(), Some(1..=4)))
            .then(|| format!("priority {} is not 1, 2, 3 or 4", self.priority))
    }

    fn sound(&self) -> bool {
        self.flaws().is_empty() && self.misranked().is_none()
    }

    fn unchanged_by(&self, given: &proposing::Fields) -> bool {
        fn kept<T: PartialEq>(given: Option<&T>, held: &T) -> bool {
            given.is_none_or(|given| given == held)
        }
        let same = |given: Option<&String>, held: Option<&String>| {
            given.is_none_or(|given| said(given).as_ref() == held)
        };
        let proposing::Fields {
            kind: _,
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
        } = given;
        kept(project.as_ref(), &self.project)
            && kept(summary.as_ref(), &self.summary)
            && priority.is_none_or(|priority| self.priority.as_u64() == Some(priority))
            && kept(size.as_ref(), &self.size)
            && same(path.as_ref(), self.path.as_ref())
            && kept(after.as_ref(), &self.after)
            && same(waits.as_ref(), self.waits.as_ref().map(|wait| &wait.text))
            && kept(from.as_ref(), &self.from)
            && same(guarded.as_ref(), self.guarded.as_ref())
            && kept(alone.as_ref(), &self.alone)
            && kept(takes.as_ref(), &self.takes)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
struct TaskFacts {
    opened: Option<String>,
    archives: Vec<(String, String)>,
    projects: BTreeSet<String>,
    opened_at: Option<String>,
    worktree: Option<String>,
    launched: bool,
    planned: bool,
    merges: Vec<String>,
    merged_with_none_left: bool,
    left: Vec<(String, Vec<u64>)>,
    closed: Vec<String>,
}

impl TaskFacts {
    fn place(&mut self, line: &Value) {
        let text = |key: &str| line.get(key).and_then(Value::as_str).unwrap_or_default();
        if self.opened.as_deref() != Some(text("project")) || !text("ticket").is_empty() {
            return;
        }
        let worktree = said(text("worktree"));
        match text("event") {
            "worktree-added" | "worktree-moved" => self.worktree = worktree,
            "worktree-returned" if self.worktree == worktree => self.worktree = None,
            _ => {}
        }
    }

    fn merged_after(&self, since: &Ts) -> Option<&String> {
        self.merges
            .iter()
            .find(|merged| merged.as_str() > since.as_str())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct End {
    pub task: TaskId,
    pub event: &'static str,
    pub ts: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reviewed {
    pub ts: String,
    pub handoff: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Queue {
    reviewed: Option<Reviewed>,
    proposals: Proposals,
    fields: HashMap<ProposalId, Fields>,
    named: HashSet<BodyHash>,
    tasks: HashMap<String, TaskFacts>,
    openings: Vec<String>,
    last: HashMap<String, String>,
    moved: HashMap<ProposalId, String>,
}

fn said(text: &str) -> Option<String> {
    (!text.is_empty()).then(|| text.to_owned())
}

impl Queue {
    #[must_use]
    pub fn new() -> Queue {
        Queue::default()
    }

    #[must_use]
    pub fn reviewed(&self) -> Option<&Reviewed> {
        self.reviewed.as_ref()
    }

    #[must_use]
    pub fn proposals(&self) -> &Proposals {
        &self.proposals
    }

    #[must_use]
    pub fn project(&self, proposal: &ProposalId) -> Option<&str> {
        self.fields
            .get(proposal)
            .map(|fields| fields.project.as_str())
    }

    #[must_use]
    pub fn project_at(&self, proposal: &ProposalId, at: &Ts) -> Option<&str> {
        self.fields.get(proposal).map(|fields| {
            fields
                .former_projects
                .iter()
                .find(|(left, _)| left > at)
                .map_or(fields.project.as_str(), |(_, former)| former.as_str())
        })
    }

    #[must_use]
    pub fn proposed_at(&self, proposal: &ProposalId) -> Option<&Ts> {
        self.fields.get(proposal).map(|fields| &fields.proposed)
    }

    #[must_use]
    pub fn body_set_at(&self, proposal: &ProposalId) -> Option<&Ts> {
        self.fields.get(proposal).map(|fields| &fields.body_set)
    }

    #[must_use]
    pub fn takes(&self, proposal: &ProposalId) -> &[ProposalId] {
        self.fields
            .get(proposal)
            .map_or(&[], |fields| fields.takes.as_slice())
    }

    #[must_use]
    pub fn from(&self, proposal: &ProposalId) -> &[TaskId] {
        self.fields
            .get(proposal)
            .map_or(&[], |fields| fields.from.as_slice())
    }

    #[must_use]
    pub fn opened_by(&self, proposal: &ProposalId) -> Option<&TaskId> {
        self.fields
            .get(proposal)
            .and_then(|fields| fields.opened.as_ref())
    }

    fn priority(&self, proposal: &ProposalId) -> Option<&Number> {
        self.fields.get(proposal).map(|fields| &fields.priority)
    }

    fn dropped_at(&self, proposal: &ProposalId) -> Option<&Ts> {
        self.fields
            .get(proposal)
            .and_then(|fields| fields.dropped.as_ref())
    }

    #[must_use]
    pub fn opened_at(&self, proposal: &ProposalId) -> Option<&Ts> {
        self.fields
            .get(proposal)
            .and_then(|fields| fields.opened_at.as_ref())
    }

    #[must_use]
    pub fn merged_by(&self, task: &TaskId, until: &Ts) -> bool {
        self.tasks.get(task.as_str()).is_some_and(|facts| {
            facts
                .merges
                .iter()
                .any(|merged| merged.as_str() <= until.as_str())
        })
    }

    #[must_use]
    pub fn task_projects(&self, task: &TaskId) -> Option<&BTreeSet<String>> {
        self.tasks.get(task.as_str()).map(|facts| &facts.projects)
    }

    #[must_use]
    pub fn closed_at(&self, task: &TaskId) -> Option<&str> {
        self.tasks
            .get(task.as_str())
            .and_then(|facts| facts.closed.last())
            .map(String::as_str)
    }

    #[must_use]
    pub fn named(&self) -> &HashSet<BodyHash> {
        &self.named
    }

    #[must_use]
    pub fn summary(&self, proposal: &ProposalId) -> Option<&str> {
        self.fields
            .get(proposal)
            .map(|fields| fields.summary.as_str())
    }

    #[must_use]
    pub fn opened_project(&self, task: &str) -> Option<&str> {
        self.tasks.get(task)?.opened.as_deref()
    }

    #[must_use]
    pub fn archives(&self, task: &str) -> Vec<(String, String)> {
        self.tasks
            .get(task)
            .map(|facts| facts.archives.clone())
            .unwrap_or_default()
    }

    pub(crate) fn unchanged_by(
        &self,
        id: &ProposalId,
        given: &proposing::Fields,
        body: Option<&BodyHash>,
    ) -> bool {
        self.proposals
            .get(id)
            .zip(self.fields.get(id))
            .is_some_and(|(proposal, fields)| {
                given.kind.is_none_or(|kind| kind == proposal.kind)
                    && body.is_none_or(|body| *body == proposal.body)
                    && fields.unchanged_by(given)
            })
    }

    pub(crate) fn mark(&mut self, line: &Value) {
        let text = |key: &str| line.get(key).and_then(Value::as_str);
        if let Some(ts) = text("ts")
            && let Some(Ok(proposal)) = text("proposal").map(ProposalId::new)
        {
            self.moved.insert(proposal, ts.to_owned());
        }
        if let Some(body) = text("body")
            && let Ok(hash) = BodyHash::new(body)
        {
            self.named.insert(hash);
        }
    }

    pub(crate) fn step(&mut self, task: &str, line: &Value, state: &LifecycleState) {
        let text = |key: &str| line.get(key).and_then(Value::as_str).unwrap_or_default();
        let kind = text("event");
        self.last.insert(task.to_owned(), text("ts").to_owned());
        if kind == Done::KIND && text("role") == "planner" {
            if let Some(facts) = self.tasks.get_mut(task) {
                facts.planned = true;
            }
            return;
        }
        if kind == Opened::KIND {
            self.openings.retain(|opened| opened != task);
            self.openings.push(task.to_owned());
        }
        if let Some(facts) = self.tasks.get_mut(task) {
            facts.place(line);
        }
        if !matches!(
            kind,
            Opened::KIND | WorktreeAdded::KIND | Merged::KIND | Closed::KIND | Launch::KIND
        ) {
            return;
        }
        let facts = self.tasks.entry(task.to_owned()).or_default();
        let ts = text("ts").to_owned();
        match kind {
            Merged::KIND => {
                let left = line.get("phases_left").and_then(Value::as_array);
                facts.merges.push(ts.clone());
                facts.merged_with_none_left |= left.is_none_or(Vec::is_empty);
                if let Some(left) = left
                    && state.prs.iter().all(|pr| pr.merged)
                {
                    let left = left.iter().filter_map(Value::as_u64).collect();
                    facts.left.push((ts, left));
                }
            }
            Closed::KIND => facts.closed.push(ts),
            Launch::KIND => facts.launched = true,
            _ => {
                if kind == Opened::KIND {
                    facts.opened_at = Some(ts);
                    facts.worktree = said(text("worktree"));
                    facts.launched = false;
                    facts.planned = false;
                }
                if kind == Opened::KIND && facts.opened.is_none() {
                    facts.opened = said(text("project"));
                }
                if let Some(project) = said(text("project")) {
                    let mut folder = if facts.opened.as_ref() == Some(&project) {
                        "scratch".to_owned()
                    } else {
                        format!("scratch-{project}")
                    };
                    if let Some(ticket) = said(text("ticket")) {
                        folder = format!("{folder}--{ticket}");
                    }
                    if !facts.archives.iter().any(|(known, _)| *known == folder) {
                        facts.archives.push((folder, project.clone()));
                    }
                    facts.projects.insert(project);
                }
            }
        }
    }

    pub(crate) fn apply(&mut self, event: &Event) -> Option<Result<ProposalState, Error>> {
        if let EventKind::QueueReviewed(reviewed) = &event.kind {
            self.reviewed = Some(Reviewed {
                ts: event.ts.as_str().to_owned(),
                handoff: reviewed.handoff.clone(),
            });
        }
        let applied = self.proposals.apply(event)?;
        if applied.is_ok() {
            self.take(event);
        }
        Some(applied)
    }

    fn take(&mut self, event: &Event) {
        let wait = |text: &str| {
            Some(Wait {
                text: said(text)?,
                since: event.ts.clone(),
            })
        };
        if let EventKind::ProposalProposed(proposed) = &event.kind {
            self.fields.insert(
                proposed.proposal.clone(),
                Fields {
                    project: proposed.project.clone(),
                    former_projects: Vec::new(),
                    summary: proposed.summary.clone(),
                    priority: proposed.priority.clone(),
                    size: proposed.size,
                    path: proposed.path.as_deref().and_then(said),
                    after: proposed.after.clone().unwrap_or_default(),
                    waits: proposed.waits.as_deref().and_then(wait),
                    from: proposed.from.clone().unwrap_or_default(),
                    guarded: proposed.guarded.as_deref().and_then(said),
                    alone: proposed.alone.unwrap_or_default(),
                    takes: proposed.takes.clone().unwrap_or_default(),
                    opened: None,
                    opened_at: None,
                    proposed: event.ts.clone(),
                    body_set: event.ts.clone(),
                    approved: None,
                    dropped: None,
                    waits_set: event.ts.clone(),
                    freed: None,
                    targets: Vec::new(),
                },
            );
            self.date_targets(&proposed.proposal, &event.ts);
        }
        if let EventKind::ProposalAmended(amended) = &event.kind
            && let Some(fields) = self.fields.get_mut(&amended.proposal)
        {
            let waited = (fields.after.clone(), fields.waits.clone());
            let (sound, mut released) = (fields.sound(), fields.takes.clone());
            if let Some(project) = &amended.project
                && *project != fields.project
            {
                let former = std::mem::replace(&mut fields.project, project.clone());
                fields.former_projects.push((event.ts.clone(), former));
            }
            set(&mut fields.summary, amended.summary.as_ref());
            set(&mut fields.priority, amended.priority.as_ref());
            set(&mut fields.size, amended.size.as_ref());
            set(&mut fields.after, amended.after.as_ref());
            set(&mut fields.from, amended.from.as_ref());
            set(&mut fields.alone, amended.alone.as_ref());
            set(&mut fields.takes, amended.takes.as_ref());
            if let Some(guarded) = &amended.guarded {
                fields.guarded = said(guarded);
            }
            if let Some(path) = &amended.path {
                fields.path = said(path);
            }
            if amended.body.is_some() {
                fields.body_set = event.ts.clone();
            }
            if let Some(waits) = &amended.waits
                && fields.waits.as_ref().map(|wait| &wait.text) != Some(waits)
            {
                fields.waits = wait(waits);
            }
            if waited != (fields.after.clone(), fields.waits.clone()) {
                fields.waits_set = event.ts.clone();
            }
            if !sound && fields.sound() {
                fields.freed = Some(event.ts.clone());
            }
            released.retain(|id| !fields.takes.contains(id));
            self.free(&released, &event.ts);
            self.date_targets(&amended.proposal, &event.ts);
        }
        if let EventKind::ProposalDropped(dropped) = &event.kind {
            if let Some(fields) = self.fields.get_mut(&dropped.proposal) {
                fields.dropped = Some(event.ts.clone());
            }
            self.release(&dropped.proposal, &event.ts);
        }
        if let EventKind::ProposalExpired(expired) = &event.kind {
            self.release(&expired.proposal, &event.ts);
        }
        if let EventKind::ProposalApproved(approved) = &event.kind
            && let Some(fields) = self.fields.get_mut(&approved.proposal)
        {
            fields.approved = Some(event.ts.clone());
            if self.proposals.get(&approved.proposal).is_some_and(filed) {
                self.release(&approved.proposal, &event.ts);
            }
        }
        if let EventKind::ProposalOpened(opened) = &event.kind
            && let Some(fields) = self.fields.get_mut(&opened.proposal)
        {
            fields.opened = Some(event.task.clone());
            fields.opened_at = Some(event.ts.clone());
        }
    }

    fn release(&mut self, taker: &ProposalId, ts: &Ts) {
        let released = self.fields.get(taker).map(|fields| fields.takes.clone());
        self.free(&released.unwrap_or_default(), ts);
    }

    fn free(&mut self, released: &[ProposalId], ts: &Ts) {
        for id in released {
            if let Some(fields) = self.fields.get_mut(id) {
                fields.freed = Some(ts.clone());
            }
        }
    }

    fn date_targets(&mut self, proposal: &ProposalId, ts: &Ts) {
        if let Some(fields) = self.fields.get_mut(proposal) {
            let targets = fields
                .after
                .iter()
                .map(|condition| Condition::of(condition).target(condition))
                .chain(
                    fields
                        .waits
                        .iter()
                        .flat_map(|wait| waits::targets(&wait.text)),
                );
            fields.targets = targets
                .map(|target| {
                    let known = fields.targets.iter().find(|(known, _)| *known == target);
                    let since = known.map_or(ts, |(_, since)| since).clone();
                    (target, since)
                })
                .collect();
        }
    }
}

fn set<T: Clone>(field: &mut T, given: Option<&T>) {
    if let Some(given) = given {
        field.clone_from(given);
    }
}

fn elapsed(ts: &str, now: SystemTime) -> Option<Duration> {
    let then: Timestamp = ts.parse().ok()?;
    let since_epoch = Duration::from_secs(u64::try_from(then.as_second()).ok()?);
    now.duration_since(UNIX_EPOCH + since_epoch).ok()
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Condition {
    Merged(String),
    MergedAfter(String, Ts),
    Phase(String, u64),
    Closed(String),
    Date(String),
    Left(ProposalId),
    Malformed,
}

fn dated(text: &str) -> bool {
    let shape = b"0000-00-00";
    text.len() == shape.len()
        && text.bytes().zip(shape).all(|(byte, shape)| match shape {
            b'0' => byte.is_ascii_digit(),
            _ => byte == *shape,
        })
}

impl Condition {
    fn of(text: &str) -> Condition {
        if dated(text) {
            return match text.parse::<Date>() {
                Ok(_) => Condition::Date(text.to_owned()),
                Err(_) => Condition::Malformed,
            };
        }
        let words: Vec<&str> = text.split(' ').collect();
        let task = |task: &str| {
            TaskId::new(task)
                .ok()
                .filter(|task| !task.is_team())
                .map(String::from)
        };
        let phase = |phase: &str| {
            (!phase.starts_with('0') && phase.bytes().all(|byte| byte.is_ascii_digit()))
                .then(|| phase.parse().ok())
                .flatten()
        };
        let parsed = match words.as_slice() {
            [named, "merged"] => task(named).map(Condition::Merged),
            [named, "closed"] => task(named).map(Condition::Closed),
            [named, "merged", "after", ts] => task(named)
                .zip(Ts::new(*ts).ok())
                .map(|(task, ts)| Condition::MergedAfter(task, ts)),
            [named, "phase", number, "merged"] => task(named)
                .zip(phase(number))
                .map(|(task, phase)| Condition::Phase(task, phase)),
            [id] => ProposalId::new(*id).ok().map(Condition::Left),
            _ => None,
        };
        parsed.unwrap_or(Condition::Malformed)
    }

    fn target(&self, text: &str) -> Target {
        match self {
            Condition::Merged(task)
            | Condition::MergedAfter(task, _)
            | Condition::Phase(task, _)
            | Condition::Closed(task) => Target::Task(task.clone()),
            Condition::Date(date) => Target::Date(date.clone()),
            Condition::Left(id) => Target::Proposal(id.clone()),
            Condition::Malformed => Target::Words(text.to_owned()),
        }
    }

    fn task(&self) -> Option<&str> {
        match self {
            Condition::Merged(task)
            | Condition::MergedAfter(task, _)
            | Condition::Phase(task, _)
            | Condition::Closed(task) => Some(task),
            Condition::Date(_) | Condition::Left(_) | Condition::Malformed => None,
        }
    }
}

fn awaited_task(after: &str) -> Option<String> {
    match Condition::of(after) {
        Condition::Merged(task) | Condition::Phase(task, _) => Some(task),
        Condition::MergedAfter(..)
        | Condition::Closed(_)
        | Condition::Date(_)
        | Condition::Left(_)
        | Condition::Malformed => None,
    }
}

#[must_use]
pub fn after_form(text: &str) -> Option<String> {
    (Condition::of(text) == Condition::Malformed).then(|| {
        format!(
            "after {} is not T<n> merged, T<n> merged after <ts>, T<n> phase <k> merged, T<n> closed, a YYYY-MM-DD date or a proposal's id",
            quoted(text)
        )
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Outside {
    pub projects: Projects,
    pub cites: Vec<(TaskId, ProposalId)>,
    pub listed: HashSet<ProposalId>,
    pub store: Store,
    pub steps: Vec<StepRow>,
    pub now: SystemTime,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct After {
    pub condition: String,
    pub met: bool,
    pub never: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    pub id: ProposalId,
    pub kind: ProposalKind,
    pub state: ProposalState,
    pub body: BodyHash,
    pub project: String,
    pub summary: String,
    pub proposed: Ts,
    pub priority: Number,
    pub size: ProposalSize,
    pub path: Option<String>,
    pub after: Vec<After>,
    pub waits: Option<Wait>,
    pub from: Vec<TaskId>,
    pub opened: Option<TaskId>,
    pub takes: Vec<ProposalId>,
    pub alone: bool,
    pub guarded: Option<String>,
    pub citing: Vec<TaskId>,
    pub unblocks: usize,
    pub reasons: Vec<String>,
    pub problems: Vec<String>,
    pub named: Vec<Named>,
    pub expires: Option<String>,
    pub findings: Option<Clock>,
    pub readiness: Readiness,
    pub approved: Option<Ts>,
    pub free_since: String,
    pub holds: Vec<Hold>,
    pub moved: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem {
    pub proposal: Option<ProposalId>,
    pub problem: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct View {
    pub ready: Vec<Item>,
    pub waiting: Vec<Item>,
    pub opened: Vec<Item>,
    pub unranked: Vec<Item>,
    pub taken: Vec<Item>,
    pub left: BTreeMap<ProposalId, End>,
    pub problems: Vec<Problem>,
    pub blockers: BTreeMap<String, Blocker>,
    pub triage: bool,
    pub looked: BTreeSet<String>,
}

#[must_use]
pub fn cited(plan: &str) -> Vec<ProposalId> {
    plan.lines()
        .filter_map(|line| line.strip_prefix(CITED)?.split_once('`'))
        .filter_map(|(named, _)| {
            let id = match named.strip_prefix(CITED_FILE) {
                Some(file) => file.strip_suffix(".md")?,
                None => named,
            };
            ProposalId::new(id).ok()
        })
        .collect()
}

#[must_use]
pub fn listed(view: &str) -> HashSet<ProposalId> {
    view.lines()
        .filter_map(|line| {
            let line = line.trim_start();
            let item = line.strip_prefix("- ").or_else(|| {
                line.trim_start_matches(|digit: char| digit.is_ascii_digit())
                    .strip_prefix(". ")
            })?;
            let item = item.strip_prefix("takes ").unwrap_or(item);
            let id = item.split([' ', ':']).next()?;
            ProposalId::new(id).ok()
        })
        .collect()
}

#[must_use]
pub fn open_tasks(replay: &Replay) -> Vec<TaskId> {
    replay
        .lifecycles
        .iter()
        .filter(|(_, state)| matches!(state.status, Status::Open | Status::Legacy))
        .filter_map(|(task, _)| TaskId::new(task.as_str()).ok())
        .filter(|task| !task.is_team())
        .collect()
}

pub const OFF_TEAM: [Cause; 4] = [Cause::Ask, Cause::Daniel, Cause::DanielHold, Cause::Outside];
const ON_DANIEL: [Cause; 3] = [Cause::Ask, Cause::Daniel, Cause::DanielHold];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OpenTask {
    pub task: TaskId,
    pub projects: Vec<String>,
    pub opened: Option<String>,
    pub unstaffed: bool,
}

fn waits_off_team(state: &LifecycleState) -> bool {
    parked(state, &OFF_TEAM)
}

fn parked(state: &LifecycleState, causes: &[Cause]) -> bool {
    let idle = state.running.iter().all(|running| running.stowed);
    state.parks.iter().any(|park| {
        let tickets = match &park.origin {
            ParkOrigin::Asked { tickets } => !tickets.is_null(),
            ParkOrigin::Event { .. } => false,
        };
        !park.passed
            && park.ticket.is_none()
            && (!tickets || idle)
            && causes.iter().any(|cause| park.cause.is(*cause))
    })
}

#[must_use]
pub fn open_task_facts(replay: &Replay) -> Vec<OpenTask> {
    let mut open: Vec<OpenTask> = open_tasks(replay)
        .into_iter()
        .map(|task| {
            let facts = replay.queue.tasks.get(task.as_str());
            let state = replay.lifecycles.get(task.as_str());
            let opened = facts.and_then(|facts| facts.opened_at.clone());
            let unstaffed = opened.is_some()
                && !facts.is_some_and(|facts| facts.launched)
                && !state.is_some_and(waits_off_team);
            OpenTask {
                projects: facts
                    .map(|facts| facts.projects.iter().cloned().collect())
                    .unwrap_or_default(),
                task,
                opened,
                unstaffed,
            }
        })
        .collect();
    open.sort_by_key(|open| number(&open.task));
    open
}

struct Standing<'fold> {
    proposal: &'fold Proposal,
    fields: &'fold Fields,
}

#[must_use]
pub fn filed(proposal: &Proposal) -> bool {
    proposal.state == ProposalState::Approved
        && matches!(proposal.kind, ProposalKind::Fact | ProposalKind::Rule)
}

struct Fold<'fold> {
    replay: &'fold Replay,
    outside: &'fold Outside,
    today: String,
    open: HashSet<TaskId>,
    queued: BTreeMap<&'fold ProposalId, Standing<'fold>>,
    left: HashMap<&'fold ProposalId, End>,
    clocks: HashMap<ProposalId, Clock>,
}

#[must_use]
pub fn view(replay: &Replay, outside: &Outside) -> View {
    let fold = Fold::new(replay, outside);
    let mut items: Vec<Item> = fold
        .queued
        .values()
        .map(|standing| fold.item(standing))
        .collect();
    let problems = fold.problems(&items);
    let blockers = fold.blockers(&items);
    let mut of = |wanted: Readiness| -> Vec<Item> {
        items
            .extract_if(.., |item| item.readiness == wanted)
            .collect()
    };
    let mut view = View {
        ready: of(Readiness::Ready),
        waiting: of(Readiness::Waiting),
        opened: of(Readiness::Opened),
        unranked: of(Readiness::Unranked),
        taken: of(Readiness::Taken),
        left: fold
            .left
            .iter()
            .map(|(id, end)| ((*id).clone(), end.clone()))
            .collect(),
        problems,
        blockers,
        triage: fold.triage(),
        looked: fold.looked(),
    };
    view.ready.sort_by_key(Item::rank);
    view.waiting.sort_by_key(Item::rank);
    view.opened.sort_by(by_opener);
    view
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cleared {
    pub now: Item,
    pub without_waits: Item,
}

#[must_use]
pub fn cleared(replay: &Replay, outside: &Outside, proposal: &ProposalId) -> Option<Cleared> {
    let fold = Fold::new(replay, outside);
    let standing = fold.queued.get(proposal)?;
    let fields = Fields {
        after: Vec::new(),
        waits: None,
        ..standing.fields.clone()
    };
    Some(Cleared {
        now: fold.item(standing),
        without_waits: fold.item(&Standing {
            proposal: standing.proposal,
            fields: &fields,
        }),
    })
}

fn by_opener(one: &Item, other: &Item) -> Ordering {
    let number = |item: &Item| item.opened.as_ref().map(number);
    number(one)
        .cmp(&number(other))
        .then_with(|| one.id.cmp(&other.id))
}

fn number(task: &TaskId) -> u64 {
    task.as_str()
        .trim_start_matches('T')
        .parse()
        .unwrap_or(u64::MAX)
}

fn facts<'replay>(
    replay: &'replay Replay,
    task: &str,
) -> Option<(&'replay TaskFacts, &'replay LifecycleState)> {
    replay
        .queue
        .tasks
        .get(task)
        .zip(replay.lifecycles.get(task))
}

fn whole(replay: &Replay, task: &str) -> bool {
    facts(replay, task).is_some_and(|(facts, state)| {
        state.phase == Phase::Merged || (!facts.closed.is_empty() && facts.merged_with_none_left)
    })
}

fn builds_by_merging(state: &LifecycleState) -> bool {
    state
        .path
        .as_str()
        .is_some_and(|path| TABLE.path(path).is_some_and(PathRow::merges_a_pr))
}

#[must_use]
pub fn unbuilt<'replay>(replay: &'replay Replay, task: &str) -> Option<&'replay str> {
    let (facts, state) = facts(replay, task)?;
    (builds_by_merging(state) && !whole(replay, task))
        .then(|| facts.closed.last().map(String::as_str))
        .flatten()
}

fn met(replay: &Replay, today: &str, condition: &Condition) -> bool {
    match condition {
        Condition::Merged(task) => whole(replay, task),
        Condition::MergedAfter(task, since) => facts(replay, task).is_some_and(|(facts, _)| {
            !facts.closed.is_empty() || facts.merged_after(since).is_some()
        }),
        Condition::Phase(task, phase) => {
            whole(replay, task)
                || facts(replay, task).is_some_and(|(facts, _)| {
                    facts.left.iter().any(|(_, left)| !left.contains(phase))
                })
        }
        Condition::Closed(task) => {
            facts(replay, task).is_some_and(|(facts, _)| !facts.closed.is_empty())
        }
        Condition::Date(date) => today >= date.as_str(),
        Condition::Left(_) | Condition::Malformed => false,
    }
}

pub(crate) fn awaited_merge(
    replay: &Replay,
    proposal: &ProposalId,
    task: &TaskId,
) -> Option<(Ts, Vec<String>)> {
    let after = &replay.queue.fields.get(proposal)?.after;
    after.iter().find_map(|text| {
        let condition = Condition::of(text);
        if let Condition::MergedAfter(named, since) = &condition
            && named == task.as_str()
            && !met(replay, "", &condition)
        {
            let others = after
                .iter()
                .filter(|other| *other != text)
                .cloned()
                .collect();
            Some((since.clone(), others))
        } else {
            None
        }
    })
}

impl<'fold> Fold<'fold> {
    fn new(replay: &'fold Replay, outside: &'fold Outside) -> Fold<'fold> {
        let mut fold = Fold {
            replay,
            outside,
            today: Ts::at(outside.now).as_str().chars().take(10).collect(),
            open: open_tasks(replay).into_iter().collect(),
            queued: BTreeMap::new(),
            left: HashMap::new(),
            clocks: waits::clocks(replay),
        };
        for proposal in replay.queue.proposals.proposals() {
            if matches!(
                proposal.state,
                ProposalState::Dropped | ProposalState::Expired
            ) || filed(proposal)
            {
                continue;
            }
            let Some(fields) = replay.queue.fields.get(&proposal.id) else {
                continue;
            };
            if let Some(end) = fields.opened.as_ref().and_then(|task| fold.end(task)) {
                fold.left.insert(&proposal.id, end);
            }
            fold.queued
                .insert(&proposal.id, Standing { proposal, fields });
        }
        let carried: Vec<(&ProposalId, End)> = fold
            .queued
            .iter()
            .filter_map(|(id, standing)| Some((standing, fold.left.get(id)?)))
            .flat_map(|(standing, end)| {
                standing
                    .fields
                    .takes
                    .iter()
                    .map(move |taken| (taken, end.clone()))
            })
            .filter(|(taken, _)| fold.carried(taken))
            .collect();
        for (taken, end) in carried {
            fold.left.entry(taken).or_insert(end);
        }
        let left = &fold.left;
        fold.queued.retain(|id, _| !left.contains_key(id));
        fold
    }

    fn carried(&self, taken: &ProposalId) -> bool {
        let opened = self
            .queued
            .get(taken)
            .is_some_and(|standing| standing.fields.opened.is_some());
        let held = self.queued.iter().any(|(id, standing)| {
            !self.left.contains_key(id) && standing.fields.takes.contains(taken)
        });
        !opened && !held
    }

    fn facts(&self, task: &str) -> Option<(&TaskFacts, &LifecycleState)> {
        self.replay
            .queue
            .tasks
            .get(task)
            .zip(self.replay.lifecycles.get(task))
    }

    fn whole(&self, task: &str) -> bool {
        whole(self.replay, task)
    }

    fn merges(&self, task: &str) -> bool {
        self.replay
            .lifecycles
            .get(task)
            .is_none_or(builds_by_merging)
    }

    fn landed(&self, task: &str) -> Option<&String> {
        let (facts, state) = self.facts(task)?;
        let closed = facts.closed.first();
        if self.whole(task) {
            return facts.merges.last().or(closed);
        }
        let path = state.path.as_str().and_then(|path| TABLE.path(path))?;
        closed.filter(|_| !path.merges_a_pr())
    }

    fn met_at(&self, condition: &Condition) -> Option<String> {
        match condition {
            Condition::Merged(task) => self.landed(task).cloned(),
            Condition::MergedAfter(task, since) => self.facts(task).and_then(|(facts, _)| {
                facts
                    .merged_after(since)
                    .or_else(|| facts.closed.first())
                    .cloned()
            }),
            Condition::Phase(task, phase) => self
                .facts(task)
                .and_then(|(facts, _)| {
                    facts
                        .left
                        .iter()
                        .find(|(_, left)| !left.contains(phase))
                        .map(|(ts, _)| ts.clone())
                })
                .or_else(|| self.landed(task).cloned()),
            Condition::Closed(task) => self
                .facts(task)
                .and_then(|(facts, _)| facts.closed.first().cloned()),
            Condition::Date(date) => Some(format!("{date}T00:00:00Z")),
            Condition::Left(id) => self.left.get(id).map(|end| end.ts.clone()),
            Condition::Malformed => None,
        }
    }

    fn free_since(&self, fields: &Fields, conditions: &[(&String, Condition)]) -> String {
        [&fields.waits_set]
            .into_iter()
            .chain(&fields.approved)
            .chain(&fields.freed)
            .map(Ts::to_string)
            .chain(
                conditions
                    .iter()
                    .filter_map(|(_, condition)| self.met_at(condition)),
            )
            .max()
            .unwrap_or_default()
    }

    fn blockers(&self, items: &[Item]) -> BTreeMap<String, Blocker> {
        let openers = items
            .iter()
            .filter_map(|item| item.opened.as_ref().map(TaskId::as_str));
        let waited = items
            .iter()
            .flat_map(|item| &item.holds)
            .filter_map(|hold| match &hold.target {
                Target::Task(task) => Some(task.as_str()),
                Target::Step(_)
                | Target::Proposal(_)
                | Target::Date(_)
                | Target::Daniel
                | Target::Words(_) => None,
            });
        openers
            .chain(waited)
            .filter_map(|task| {
                let state = self.replay.lifecycles.get(task)?;
                let blocker = Blocker {
                    open: self.open.iter().any(|open| open.as_str() == task),
                    last: self
                        .replay
                        .queue
                        .last
                        .get(task)
                        .cloned()
                        .unwrap_or_default(),
                    stowed: state.stow.as_ref().is_some_and(|stow| match stow.state {
                        StowState::Stowing | StowState::Stowed => true,
                        StowState::Failed => false,
                    }),
                    parked: parked(state, &ON_DANIEL),
                    pr: state
                        .prs
                        .last()
                        .and_then(|pr| pr.url.as_str())
                        .map(str::to_owned),
                };
                Some((task.to_owned(), blocker))
            })
            .collect()
    }

    fn triage(&self) -> bool {
        self.open.iter().any(|task| {
            self.replay
                .lifecycles
                .get(task.as_str())
                .is_some_and(|state| state.path.as_str() == Some("architecture"))
        })
    }

    fn looked(&self) -> BTreeSet<String> {
        self.outside
            .projects
            .iter()
            .flatten()
            .filter(|(_, triage)| match triage {
                Triage::Notes => true,
                Triage::Architecture | Triage::Nobody => false,
            })
            .map(|(project, _)| project.clone())
            .collect()
    }

    fn unbuilt(&self, task: &str) -> Option<&str> {
        unbuilt(self.replay, task)
    }

    fn end(&self, task: &TaskId) -> Option<End> {
        let name = task.as_str();
        let (facts, _) = self.facts(name)?;
        if self.unbuilt(name).is_some() {
            return None;
        }
        let end = |event: &'static str, ts: &String| End {
            task: task.clone(),
            event,
            ts: ts.clone(),
        };
        let merged = facts
            .merges
            .last()
            .filter(|_| self.whole(name))
            .map(|ts| end("merged", ts));
        let closed = facts.closed.iter().map(|ts| end("closed", ts));
        merged
            .into_iter()
            .chain(closed)
            .min_by(|one, other| one.ts.cmp(&other.ts))
    }

    fn met(&self, condition: &Condition) -> bool {
        match condition {
            Condition::Left(id) => self.left.contains_key(id),
            Condition::Merged(task) => self.landed(task).is_some(),
            Condition::Phase(task, _) => {
                self.landed(task).is_some() || met(self.replay, &self.today, condition)
            }
            Condition::MergedAfter(..)
            | Condition::Closed(_)
            | Condition::Date(_)
            | Condition::Malformed => met(self.replay, &self.today, condition),
        }
    }

    fn awaited_triage(&self, project: &str) -> String {
        let triage = self
            .outside
            .projects
            .as_ref()
            .ok()
            .and_then(|projects| projects.get(project));
        match triage {
            Some(Triage::Architecture) => "the next architecture review's triage".to_owned(),
            Some(Triage::Notes) => "the next notes look".to_owned(),
            Some(Triage::Nobody) => {
                format!("a triage: {project} sets neither notes_look nor design_watch")
            }
            None => "its triage".to_owned(),
        }
    }

    fn item(&self, standing: &Standing<'_>) -> Item {
        let Standing { proposal, fields } = standing;
        let conditions: Vec<(&String, Condition)> = fields
            .after
            .iter()
            .map(|text| (text, Condition::of(text)))
            .collect();
        let after: Vec<After> = conditions
            .iter()
            .map(|(text, condition)| {
                let met = self.met(condition);
                After {
                    condition: (*text).clone(),
                    met,
                    never: !met && fields.opened.is_none() && self.never(condition),
                }
            })
            .collect();
        let taken = self
            .queued
            .iter()
            .any(|(id, taker)| **id != proposal.id && taker.fields.takes.contains(&proposal.id));
        let citing = self.citing(&proposal.id, fields);
        let mut problems = self.malformed(proposal, fields, &conditions);
        problems.extend(self.mistaken_takes(proposal, fields));
        if citing.len() > 1
            && fields.opened.is_none()
            && !taken
            && fields.waits.is_none()
            && after.iter().all(|after| after.met)
        {
            let plans: Vec<String> = citing.iter().map(|task| format!("{task}'s")).collect();
            problems.push(format!(
                "cited by {} plans: link it to one with team queue take and give the other --part",
                listing(&plans)
            ));
        }
        let mut reasons: Vec<String> = fields.waits.iter().map(|wait| wait.text.clone()).collect();
        reasons.extend(
            after
                .iter()
                .filter(|after| !after.met)
                .map(|after| after.condition.clone()),
        );
        let waits = !reasons.is_empty();
        if proposal.state == ProposalState::Proposed {
            reasons.push(match proposal.kind {
                ProposalKind::ReviewNotes => self.awaited_triage(&fields.project),
                ProposalKind::Rule => "the next memory review".to_owned(),
                ProposalKind::Work | ProposalKind::Redesign | ProposalKind::Fact => {
                    "its approval".to_owned()
                }
            });
        }
        let facts: Vec<Fact> = [
            (!problems.is_empty(), Fact::Problem),
            (taken, Fact::Taken),
            (waits, Fact::Waits),
        ]
        .into_iter()
        .filter_map(|(holds, fact)| holds.then_some(fact))
        .collect();
        let unopened = fields.opened.is_none();
        let named = fields
            .waits
            .as_ref()
            .filter(|_| unopened)
            .map(|wait| self.named(&proposal.id, &wait.text))
            .unwrap_or_default();
        let unmet: Vec<(&String, &Condition)> = conditions
            .iter()
            .zip(&after)
            .filter(|(_, after)| !after.met)
            .map(|((text, condition), _)| (*text, condition))
            .collect();
        let holds = if unopened {
            self.holds(&proposal.id, fields, &unmet)
        } else {
            Vec::new()
        };
        let expires = (unopened && proposal.state == ProposalState::Proposed)
            .then(|| waits::expires(&fields.proposed))
            .flatten();
        let findings = unopened
            .then(|| self.clocks.get(&proposal.id).cloned())
            .flatten();
        Item {
            id: proposal.id.clone(),
            kind: proposal.kind,
            state: proposal.state,
            body: proposal.body.clone(),
            project: fields.project.clone(),
            summary: fields.summary.clone(),
            proposed: fields.proposed.clone(),
            priority: fields.priority.clone(),
            size: fields.size,
            path: fields.path.clone(),
            after,
            waits: fields.waits.clone(),
            from: fields.from.clone(),
            opened: fields.opened.clone(),
            takes: fields.takes.clone(),
            alone: fields.alone,
            guarded: fields.guarded.clone(),
            citing,
            unblocks: self.unblocks(&proposal.id),
            reasons,
            problems,
            named,
            expires,
            findings,
            readiness: readiness(proposal.state, &facts).unwrap_or(Readiness::Unranked),
            approved: fields.approved.clone(),
            free_since: self.free_since(fields, &conditions),
            holds,
            moved: self.moved(&proposal.id, fields),
        }
    }

    fn moved(&self, id: &ProposalId, fields: &Fields) -> String {
        let queue = &self.replay.queue;
        let task = fields.opened.as_ref();
        let last = task.and_then(|task| queue.last.get(task.as_str()));
        let own = queue.moved.get(id);
        own.max(last)
            .map_or_else(|| fields.proposed.as_str().to_owned(), String::clone)
    }

    fn unblocks(&self, id: &ProposalId) -> usize {
        self.queued
            .values()
            .filter(|other| other.fields.after.iter().any(|after| after == id.as_str()))
            .count()
    }

    fn citing(&self, id: &ProposalId, fields: &Fields) -> Vec<TaskId> {
        let mut citing: Vec<TaskId> = self
            .outside
            .cites
            .iter()
            .filter(|(task, cited)| {
                cited == id
                    && self.open.contains(task)
                    && !fields.from.contains(task)
                    && self
                        .facts(task.as_str())
                        .is_some_and(|(facts, _)| facts.projects.contains(&fields.project))
            })
            .map(|(task, _)| task.clone())
            .collect();
        citing.sort_by_key(number);
        citing.dedup();
        citing
    }

    fn unknown(&self, key: &str, task: &str) -> Option<String> {
        (!self.replay.lifecycles.contains_key(task))
            .then(|| format!("{key} names {task}, which the ledger does not hold"))
    }

    fn malformed(
        &self,
        proposal: &Proposal,
        fields: &Fields,
        conditions: &[(&String, Condition)],
    ) -> Vec<String> {
        let mut problems = fields.flaws();
        if let Ok(projects) = &self.outside.projects
            && !projects.contains_key(&fields.project)
        {
            problems.push(format!(
                "project {} is not in projects.toml",
                quoted(&fields.project)
            ));
        }
        problems.extend(fields.misranked());
        for (text, condition) in conditions {
            problems.extend(self.unmeetable(text, condition));
        }
        for task in &fields.from {
            problems.extend(self.unknown("from", task.as_str()));
        }
        if let Some(task) = &fields.opened {
            let name = task.as_str();
            let opened = self
                .replay
                .lifecycles
                .get(name)
                .is_some_and(|state| !state.opened_at.is_null());
            if !opened {
                problems.push(format!("opened names {task}, which was never opened"));
            }
            if let Some(ts) = self.unbuilt(name) {
                problems.push(format!(
                    "opened names {task}, which closed at {ts} with no whole merge: drop it with team queue drop {} --reason <text>, then propose its work again under a new id",
                    proposal.id
                ));
            }
        } else {
            problems.extend(self.outside.store.fault(&proposal.body));
        }
        problems
    }

    fn unmeetable(&self, text: &str, condition: &Condition) -> Option<String> {
        if let Some(task) = condition.task() {
            return self.unknown("after", task);
        }
        match condition {
            Condition::Merged(_)
            | Condition::MergedAfter(..)
            | Condition::Phase(..)
            | Condition::Closed(_)
            | Condition::Date(_) => None,
            Condition::Malformed => after_form(text),
            Condition::Left(id) if self.queued.contains_key(id) || self.left.contains_key(id) => {
                None
            }
            Condition::Left(id) => Some(format!(
                "after names {id}, which {}",
                match self.replay.queue.proposals.get(id) {
                    Some(proposal) if filed(proposal) => "was filed as a memory",
                    Some(proposal) if proposal.state == ProposalState::Dropped => "was dropped",
                    Some(proposal) if proposal.state == ProposalState::Expired => "has expired",
                    _ => "was never proposed",
                }
            )),
        }
    }

    fn mistaken_takes(&self, proposal: &Proposal, fields: &Fields) -> Vec<String> {
        fields
            .takes
            .iter()
            .filter_map(|taken| {
                let Some(standing) = self.queued.get(taken) else {
                    return Some(format!("takes {taken}, which is not queued"));
                };
                if *taken == proposal.id {
                    Some("takes itself".to_owned())
                } else if !standing.fields.takes.is_empty() {
                    Some(format!("takes {taken}, which takes others"))
                } else {
                    let task = standing.fields.opened.as_ref()?;
                    Some(format!("takes {taken}, which {task} opened"))
                }
            })
            .collect()
    }

    fn problems(&self, items: &[Item]) -> Vec<Problem> {
        let of_queue = |problem: String| Problem {
            proposal: None,
            problem,
        };
        let mut problems = Vec::new();
        if let Err(why) = &self.outside.projects {
            problems.push(of_queue(format!("projects not checked: {why}")));
        }
        for changed in &self.outside.store.changed {
            let named = items
                .iter()
                .any(|item| item.opened.is_none() && item.body == changed.named);
            if !named {
                problems.push(of_queue(changed.to_string()));
            }
        }
        for item in items {
            problems.extend(item.problems.iter().map(|problem| Problem {
                proposal: Some(item.id.clone()),
                problem: problem.clone(),
            }));
        }
        let mut stale: Vec<(&&ProposalId, &End)> = self
            .left
            .iter()
            .filter(|(id, end)| {
                self.outside.listed.contains(**id)
                    && elapsed(&end.ts, self.outside.now).is_some_and(|since| since > GRACE)
            })
            .collect();
        stale.sort_by_key(|(id, _)| **id);
        problems.extend(stale.into_iter().map(|(id, end)| Problem {
            proposal: Some((*id).clone()),
            problem: format!(
                "{} {} at {} but {FILE} still lists it; teamd rewrites it at each heartbeat mark",
                end.task, end.event, end.ts
            ),
        }));
        problems
    }
}

fn quoted(text: &str) -> String {
    Value::from(text).to_string()
}

fn listing(words: &[String]) -> String {
    match words.split_last() {
        None => String::new(),
        Some((last, [])) => last.clone(),
        Some((last, rest)) => format!("{} and {last}", rest.join(", ")),
    }
}

impl Item {
    fn rank(&self) -> Rank {
        Rank::new(
            self.priority.as_u64().unwrap_or(u64::MAX),
            self.unblocks,
            self.size,
            self.approved.clone(),
            self.id.clone(),
        )
    }

    fn label(&self) -> String {
        let guarded = self
            .guarded
            .as_ref()
            .map_or(String::new(), |guarded| format!(", guarded: {guarded}"));
        let path = self
            .path
            .as_ref()
            .map_or(String::new(), |path| format!(", path: {path}"));
        let alone = if self.alone { ", alone" } else { "" };
        format!(
            "({}, priority {}, {}{path}{guarded}{alone})",
            self.project,
            self.priority,
            self.size.as_str()
        )
    }
}

impl View {
    pub fn items(&self) -> impl Iterator<Item = &Item> {
        [
            &self.ready,
            &self.waiting,
            &self.opened,
            &self.unranked,
            &self.taken,
        ]
        .into_iter()
        .flatten()
    }

    #[must_use]
    pub fn text(&self) -> String {
        let mut text = HEADER.to_owned();
        self.section(&mut text, "Ready, ranked", &self.ready, &|index, item| {
            format!(
                "{}. {} {}: {}",
                index + 1,
                item.id,
                item.label(),
                item.summary
            )
        });
        self.section(&mut text, "Waiting", &self.waiting, &|_, item| {
            format!(
                "- {} {}: {}; waits for {}",
                item.id,
                item.label(),
                item.summary,
                item.reasons.join(", ")
            )
        });
        self.section(&mut text, "Opened", &self.opened, &|_, item| {
            let task = item.opened.as_ref().map(ToString::to_string);
            format!(
                "- {} ({}, {}): {}",
                item.id,
                item.project,
                task.unwrap_or_default(),
                item.summary
            )
        });
        self.section(&mut text, "Unranked", &self.unranked, &|_, item| {
            format!("- {}: {}", item.id, item.problems.join("; "))
        });
        text
    }

    fn section(
        &self,
        text: &mut String,
        title: &str,
        items: &[Item],
        line: &dyn Fn(usize, &Item) -> String,
    ) {
        if items.is_empty() {
            return;
        }
        text.push_str(&format!("\n## {title}\n\n"));
        for (index, item) in items.iter().enumerate() {
            text.push_str(&line(index, item));
            text.push('\n');
            for taken in &item.takes {
                if let Some(taken) = self.items().find(|known| known.id == *taken) {
                    let summary = taken.summary.lines().next().unwrap_or_default();
                    text.push_str(&format!("   - takes {}: {summary}\n", taken.id));
                }
            }
        }
    }
}
