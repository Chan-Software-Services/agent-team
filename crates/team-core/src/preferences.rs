use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use serde_json::{Map, Value, json};
use team_model::error::Error;
use team_model::event::{Event, EventKind, Preference, PreferenceState};
use team_model::ids::{DoorRef, TEAM_TASK, TaskId, Ts};
use team_model::lifecycle::{Status, TABLE};
use team_model::preference::{Content, Listed, PreferenceId, Proposal, SET_ENTRIES, Verdict};

use crate::held::Text;
use crate::ledger::task_events;
use crate::replay::replay_lines;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub id: PreferenceId,
    pub state: PreferenceState,
    pub ask: String,
    pub proposal: Proposal,
    pub message: Option<DoorRef>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Change {
    pub id: PreferenceId,
    pub state: PreferenceState,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Unsettled {
    Answered { number: u32, was: Verdict },
    OverCap { set: usize },
}

impl fmt::Display for Unsettled {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Answered { number, was } => {
                let was = match was {
                    Verdict::In => "yes",
                    Verdict::Out => "no",
                };
                write!(
                    formatter,
                    "number {number} was already answered {was}, and a later message does not change that: nothing of this one is logged"
                )
            }
            Self::OverCap { set } => write!(
                formatter,
                "that would set {set} entries, and the record holds at most {SET_ENTRIES}: retire or replace some first"
            ),
        }
    }
}

impl std::error::Error for Unsettled {}

fn proposal_of(line: &Preference) -> Option<Proposal> {
    if let Some(retires) = &line.retires {
        return PreferenceId::parse(retires).map(Proposal::Retire);
    }
    Some(Proposal::Enter(Content {
        topic: line.topic?,
        projects: line.projects.clone()?,
        text: line.text.clone()?,
        words: line.words.clone()?,
        said: line.said.clone()?,
        source: line.source.clone()?,
        replaces: line.replaces.as_deref().and_then(PreferenceId::parse),
        permanent: line.permanent == Some(true),
    }))
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Preferences {
    entries: BTreeMap<PreferenceId, Entry>,
    asks: BTreeSet<String>,
}

impl Preferences {
    #[must_use]
    pub fn new() -> Preferences {
        Preferences::default()
    }

    pub fn apply(&mut self, event: &Event) {
        let EventKind::Preference(line) = &event.kind else {
            return;
        };
        let Some(id) = PreferenceId::parse(&line.id) else {
            return;
        };
        match line.state {
            PreferenceState::Proposed => {
                let (Some(ask), Some(proposal)) = (line.ask.clone(), proposal_of(line)) else {
                    return;
                };
                self.asks.insert(ask.clone());
                self.entries.insert(
                    id,
                    Entry {
                        id,
                        state: line.state,
                        ask,
                        proposal,
                        message: None,
                    },
                );
            }
            PreferenceState::Set | PreferenceState::Dropped | PreferenceState::Retired => {
                if let Some(entry) = self.entries.get_mut(&id) {
                    entry.state = line.state;
                    entry.message.clone_from(&line.message);
                }
            }
        }
    }

    #[must_use]
    pub fn get(&self, id: PreferenceId) -> Option<&Entry> {
        self.entries.get(&id)
    }

    #[must_use]
    pub fn next_id(&self) -> PreferenceId {
        PreferenceId::new(
            self.entries
                .keys()
                .next_back()
                .map_or(1, |last| last.number().saturating_add(1)),
        )
    }

    pub fn entries(&self) -> impl Iterator<Item = &Entry> {
        self.entries.values()
    }

    #[must_use]
    pub fn set(&self) -> Vec<(PreferenceId, &Content)> {
        self.entries()
            .filter(|entry| entry.state == PreferenceState::Set)
            .filter_map(|entry| Some((entry.id, self.content(entry.id)?)))
            .collect()
    }

    #[must_use]
    pub fn content(&self, id: PreferenceId) -> Option<&Content> {
        match &self.entries.get(&id)?.proposal {
            Proposal::Enter(content) => Some(content),
            Proposal::Retire(_) => None,
        }
    }

    #[must_use]
    pub fn open(&self) -> Vec<&Entry> {
        self.entries()
            .filter(|entry| entry.state == PreferenceState::Proposed)
            .collect()
    }

    #[must_use]
    pub fn listed_by(&self, ask: &str) -> Vec<&Entry> {
        self.open()
            .into_iter()
            .filter(|entry| entry.ask == ask)
            .collect()
    }

    #[must_use]
    pub fn has_asked(&self, ask: &str) -> bool {
        self.asks.contains(ask)
    }

    #[must_use]
    pub fn listed<'a>(&'a self, id: PreferenceId, proposal: &'a Proposal) -> Listed<'a> {
        Listed {
            id,
            proposal,
            old: proposal.old().and_then(|old| self.content(old)),
        }
    }

    pub fn plan(
        &self,
        ask: &str,
        verdicts: &BTreeMap<u32, Verdict>,
    ) -> Result<Vec<Change>, Unsettled> {
        for entry in self.entries().filter(|entry| entry.ask == ask) {
            let was = match entry.state {
                PreferenceState::Set | PreferenceState::Retired => Verdict::In,
                PreferenceState::Dropped => Verdict::Out,
                PreferenceState::Proposed => continue,
            };
            let number = entry.id.number();
            if verdicts.get(&number).is_some_and(|given| *given != was) {
                return Err(Unsettled::Answered { number, was });
            }
        }
        let mut changes = Vec::new();
        let mut retired = BTreeSet::new();
        let mut set: BTreeSet<PreferenceId> = self.set().into_iter().map(|(id, _)| id).collect();
        for entry in self.listed_by(ask) {
            let Some(verdict) = verdicts.get(&entry.id.number()) else {
                continue;
            };
            let (state, old) = match (verdict, &entry.proposal) {
                (Verdict::In, Proposal::Enter(content)) => {
                    set.insert(entry.id);
                    (PreferenceState::Set, content.replaces)
                }
                (Verdict::In, Proposal::Retire(old)) => (PreferenceState::Set, Some(*old)),
                (Verdict::Out, _) => (PreferenceState::Dropped, None),
            };
            changes.push(Change {
                id: entry.id,
                state,
            });
            let old = old.filter(|old| {
                self.get(*old)
                    .is_some_and(|found| found.state == PreferenceState::Set)
                    && retired.insert(*old)
            });
            if let Some(old) = old {
                set.remove(&old);
                changes.push(Change {
                    id: old,
                    state: PreferenceState::Retired,
                });
            }
        }
        if set.len() > SET_ENTRIES && !changes.is_empty() {
            return Err(Unsettled::OverCap { set: set.len() });
        }
        Ok(changes)
    }
}

fn line(ts: &Ts, id: PreferenceId, state: PreferenceState, fields: Value) -> Value {
    let mut line = Map::new();
    line.insert("ts".to_owned(), json!(ts.as_str()));
    line.insert("task".to_owned(), json!(TEAM_TASK));
    line.insert("event".to_owned(), json!(Preference::KIND));
    line.insert("id".to_owned(), json!(id.to_string()));
    line.insert("state".to_owned(), json!(state.as_str()));
    if let Value::Object(fields) = fields {
        line.extend(fields.into_iter().filter(|(_, value)| !value.is_null()));
    }
    Value::Object(line)
}

#[must_use]
pub fn proposed_line(ts: &Ts, id: PreferenceId, ask: &str, proposal: &Proposal) -> Value {
    let fields = match proposal {
        Proposal::Enter(content) => json!({
            "topic": content.topic.as_str(),
            "projects": content.projects,
            "text": content.text,
            "words": content.words,
            "said": content.said,
            "source": content.source,
            "ask": ask,
            "replaces": content.replaces.map(|old| old.to_string()),
            "permanent": content.permanent.then_some(true),
        }),
        Proposal::Retire(old) => json!({ "ask": ask, "retires": old.to_string() }),
    };
    line(ts, id, PreferenceState::Proposed, fields)
}

#[must_use]
pub fn settled_line(ts: &Ts, change: Change, message: &DoorRef) -> Value {
    line(ts, change.id, change.state, json!({ "message": message }))
}

pub fn other_ask(
    ledger: &Text,
    at: &Ts,
    asking: &TaskId,
    id: &str,
) -> Result<Option<(TaskId, String)>, Error> {
    let until = ledger
        .all()
        .map(|(_, line)| line)
        .filter(|line| written_by(line, at));
    let team = replay_lines(until)?
        .owes
        .team_ask_ids()
        .into_iter()
        .find(|open| !(asking.is_team() && *open == id))
        .map(|open| (TaskId::team(), open.to_owned()));
    if team.is_some() {
        return Ok(team);
    }
    for task in ledger.tasks() {
        if task == TEAM_TASK {
            continue;
        }
        let events: Vec<Value> = task_events(ledger, &task)?
            .into_iter()
            .filter(|event| dated_by(event, at))
            .collect();
        if events.is_empty() {
            continue;
        }
        let state = TABLE.fold(&events);
        match state.status {
            Status::Open => {}
            Status::Closed | Status::ClosedOwnRetro | Status::Unknown | Status::Legacy => continue,
        }
        let open = state
            .asks
            .iter()
            .filter_map(|ask| ask.id.as_str())
            .find(|open| !(task == asking.as_str() && *open == id));
        if let Some(open) = open {
            return Ok(Some((TaskId::new(&task)?, open.to_owned())));
        }
    }
    Ok(None)
}

fn written_by(line: &[u8], at: &Ts) -> bool {
    serde_json::from_slice::<Value>(line).map_or(true, |event| dated_by(&event, at))
}

fn dated_by(event: &Value, at: &Ts) -> bool {
    event
        .get("ts")
        .and_then(Value::as_str)
        .is_none_or(|ts| ts <= at.as_str())
}
