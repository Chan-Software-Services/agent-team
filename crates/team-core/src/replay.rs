use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path;
use std::sync::Arc;

use serde::Serialize;
use serde_json::Value;
use team_model::canonical::as_read;
use team_model::chain::{self, Break, Verifier};
use team_model::contract::CONTRACT;
use team_model::effect::{EffectInput, EffectKey, EffectKind, Effects};
use team_model::error::Error;
use team_model::event::{EffectClaimed, Event, EventKind};
use team_model::lifecycle::{LifecycleState, Status, TABLE};
use team_model::plan::{Plan, PlanEvent};
use team_model::session::Sessions;
use team_model::upcast;
use team_model::word::WordInput;
use team_platform::Platform;

use crate::consults::Consults;
use crate::conversations::Conversations;
use crate::findings::Findings;
use crate::items::Items;
use crate::items::inbox::Inbox;
use crate::items::notices::Notices;
use crate::items::owes::Owes;
use crate::items::todos::Todos;
use crate::ledger::{Appended, not_newer, read_ledger, reader_problem, torn};
use crate::preferences::Preferences;
use crate::queue::Queue;
use crate::reports::recorded::{self, Recorded};
use crate::settings::Settings;
use crate::words::Words;

const NOT_JSON: &str = "not JSON";

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Machine {
    Lifecycle,
    Plan,
    Effect,
    Item,
    Word,
    Proposal,
    Finding,
    Session,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct BadEvent {
    pub line: u64,
    pub task: String,
    pub event: String,
    pub ts: Value,
    pub machine: Machine,
    pub problems: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
pub struct Unreadable {
    pub line: u64,
    pub problem: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Report {
    pub total: u64,
    pub versions: BTreeMap<String, u64>,
    pub bad: Vec<BadEvent>,
    pub breaks: Vec<Break>,
    pub unreadable: Vec<Unreadable>,
}

impl Report {
    #[must_use]
    pub fn bad_lines(&self) -> u64 {
        let mut lines: Vec<u64> = self.bad.iter().map(|bad| bad.line).collect();
        lines.dedup();
        lines.len() as u64
    }
}

#[derive(Debug, Clone)]
pub struct Replay {
    pub report: Report,
    pub prev: String,
    chain: Verifier,
    pub effects: Arc<Effects>,
    pub effect_tasks: HashMap<EffectKey, String>,
    pub plans: HashMap<String, Plan>,
    pub lifecycles: HashMap<String, LifecycleState>,
    pub keys: HashMap<String, Appended>,
    pub sessions: Arc<Sessions>,
    pub reports: BTreeMap<String, Recorded>,
    pub items: Items,
    pub notices: Arc<Notices>,
    pub inbox: Inbox,
    pub owes: Owes,
    pub todos: Todos,
    pub words: Arc<Words>,
    pub conversations: Conversations,
    pub queue: Queue,
    pub findings: Findings,
    pub consults: Consults,
    pub preferences: Preferences,
    pub settings: Settings,
}

impl Replay {
    #[must_use]
    pub fn over(&self) -> HashSet<String> {
        self.lifecycles
            .iter()
            .filter(|(_, state)| state.status == Status::Closed)
            .map(|(task, _)| task.clone())
            .collect()
    }

    #[must_use]
    pub fn empty() -> Replay {
        Replay {
            report: Report {
                total: 0,
                versions: BTreeMap::new(),
                bad: Vec::new(),
                breaks: Vec::new(),
                unreadable: Vec::new(),
            },
            prev: chain::prev(b""),
            chain: Verifier::new(),
            effects: Arc::new(Effects::new()),
            effect_tasks: HashMap::new(),
            plans: HashMap::new(),
            lifecycles: HashMap::new(),
            keys: HashMap::new(),
            sessions: Arc::new(Sessions::new()),
            reports: BTreeMap::new(),
            items: Items::new(),
            notices: Arc::new(Notices::new()),
            inbox: Inbox::new(),
            owes: Owes::new(),
            todos: Todos::new(),
            words: Arc::new(Words::new()),
            conversations: Conversations::new(),
            queue: Queue::new(),
            findings: Findings::new(),
            consults: Consults::new(),
            preferences: Preferences::new(),
            settings: Settings::new(),
        }
    }

    #[must_use]
    pub fn chain_head(&self) -> Option<&str> {
        (self.report.total > 0).then_some(self.prev.as_str())
    }

    pub fn fold_line(&mut self, line: &[u8]) -> Result<(), Error> {
        self.report.total += 1;
        let number = self.report.total;
        let parsed = serde_json::from_slice::<Value>(line).ok();
        if let Some(value) = &parsed {
            not_newer(usize::try_from(number).unwrap_or(usize::MAX), value)?;
        }
        self.report
            .breaks
            .extend(self.chain.step(line, parsed.as_ref()));
        self.chain.prev().clone_into(&mut self.prev);
        match &parsed {
            Some(value) => self.fold(number, value),
            None => self.note_unreadable(number, NOT_JSON.to_owned()),
        }
        Ok(())
    }

    fn note_unreadable(&mut self, line: u64, problem: String) {
        self.report.unreadable.push(Unreadable { line, problem });
    }

    fn fold(&mut self, number: u64, value: &Value) {
        if value.is_object()
            && let Ok(version) = upcast::version(0, value)
        {
            *self.report.versions.entry(version.to_string()).or_default() += 1;
        }
        let value = &as_read(value);
        let task = text(value, "task");
        let kind = text(value, "event");
        if !kind.is_empty() {
            self.inbox.saw(kind, number);
        }
        if let Some(report) = value.get("report_id").and_then(Value::as_str) {
            self.keys
                .entry(report.to_owned())
                .or_insert_with(|| answered(task, kind));
            recorded::fold(&mut self.reports, value);
        }
        if let Some(act) = value.get("act_key").and_then(Value::as_str) {
            self.keys
                .entry(act.to_owned())
                .or_insert_with(|| answered(task, kind));
        }
        if kind == EffectClaimed::KIND
            && text(value, "effect") == EffectKind::DoorPost.word()
            && let Some(key) = value.get("key").and_then(Value::as_str)
        {
            self.keys
                .entry(key.to_owned())
                .or_insert_with(|| answered(task, kind));
        }
        self.queue.mark(value);
        let mut refusal = |machine: Machine, problems: Vec<String>| {
            self.report.bad.push(BadEvent {
                line: number,
                task: task.to_owned(),
                event: kind.to_owned(),
                ts: value.get("ts").cloned().unwrap_or(Value::Null),
                machine,
                problems,
            });
        };
        if value.get("task").is_some_and(Value::is_string) {
            let state = self.lifecycles.entry(task.to_owned()).or_default();
            let problems = if value.get("event").is_some_and(Value::is_string) {
                TABLE.problems(state, value)
            } else {
                Vec::new()
            };
            TABLE.step(state, value);
            self.queue.step(task, value, state);
            if !problems.is_empty() {
                refusal(Machine::Lifecycle, problems);
            }
        }
        if PlanEvent::from_name(kind).is_some() && !task.is_empty() {
            let plan = self.plans.entry(task.to_owned()).or_default();
            let from = plan.state;
            if plan.step(value).is_none() {
                refusal(
                    Machine::Plan,
                    vec![format!("{kind} has no row from plan state {}", from.name())],
                );
            }
        }
        match upcast::upcast(usize::try_from(number).unwrap_or(usize::MAX), value) {
            Ok(event) => {
                if let Some((key, EffectInput::Claim)) = EffectInput::of(&event.kind) {
                    self.effect_tasks.insert(key, task.to_owned());
                }
                if EffectInput::of(&event.kind).is_some()
                    && let Some(Err(error)) = Arc::make_mut(&mut self.effects).apply(&event.kind)
                {
                    refusal(Machine::Effect, vec![error.to_string()]);
                }
                if moves_sessions(&event)
                    && let Err(error) = Arc::make_mut(&mut self.sessions).apply(&event)
                {
                    refusal(Machine::Session, vec![error.to_string()]);
                }
                self.conversations.apply(&event);
                if let Some(Err(error)) = self.items.apply(number, &event) {
                    refusal(Machine::Item, vec![error.to_string()]);
                }
                if moves_notices(&event) {
                    Arc::make_mut(&mut self.notices).apply(&event);
                }
                self.inbox.apply(number, &event);
                self.owes.apply(&event);
                if moves_todos(&event) {
                    self.todos.apply(&event);
                }
                if WordInput::of(&event).is_some()
                    && let Some(Err(error)) = Arc::make_mut(&mut self.words).apply(number, &event)
                {
                    refusal(Machine::Word, vec![error.to_string()]);
                }
                if let Some(Err(error)) = self.queue.apply(&event) {
                    refusal(Machine::Proposal, vec![error.to_string()]);
                }
                for error in self.findings.apply(&event) {
                    refusal(Machine::Finding, vec![error.to_string()]);
                }
                self.consults.apply(&event);
                self.preferences.apply(&event);
                self.settings.apply(&event);
            }
            Err(error) => self.note_unreadable(number, reader_problem(&error)),
        }
    }
}

fn moves_sessions(event: &Event) -> bool {
    matches!(
        event.kind,
        EventKind::Launch(_) | EventKind::Stowed(_) | EventKind::Closed(_)
    )
}

fn moves_notices(event: &Event) -> bool {
    matches!(
        event.kind,
        EventKind::ItemOpened(_)
            | EventKind::ItemSurfaced(_)
            | EventKind::ItemReminded(_)
            | EventKind::ItemClosed(_)
            | EventKind::EffectSettled(_)
    )
}

fn moves_todos(event: &Event) -> bool {
    matches!(
        event.kind,
        EventKind::ItemOpened(_)
            | EventKind::ItemSurfaced(_)
            | EventKind::ItemReminded(_)
            | EventKind::ItemClosed(_)
            | EventKind::EffectClaimed(_)
            | EventKind::EffectSettled(_)
    )
}

fn text<'value>(value: &'value Value, key: &str) -> &'value str {
    value.get(key).and_then(Value::as_str).unwrap_or_default()
}

fn answered(task: &str, kind: &str) -> Appended {
    let spec = CONTRACT.kind(kind);
    Appended {
        push: spec.is_some_and(|spec| spec.push),
        inbox: spec.is_some_and(|spec| spec.inbox),
        task: task.to_owned(),
        kind: kind.to_owned(),
        warnings: Vec::new(),
    }
}

pub fn replay(ledger: &[u8]) -> Result<Replay, Error> {
    torn(ledger)?;
    replay_lines(chain::lines(ledger))
}

pub fn replay_lines<'l>(lines: impl Iterator<Item = &'l [u8]>) -> Result<Replay, Error> {
    let mut replayed = Replay::empty();
    for line in lines {
        replayed.fold_line(line)?;
    }
    Ok(replayed)
}

pub fn check(platform: &dyn Platform, path: &Path) -> Result<Report, Error> {
    let ledger = read_ledger(platform, path)?;
    replay(&ledger).map(|replayed| replayed.report)
}
