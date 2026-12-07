use std::collections::HashMap;

use serde_json::Value;
use team_model::error::Error;
use team_model::event::Event;
use team_model::ids::{DoorRef, TaskId, WordId};
use team_model::lifecycle::{Status, TABLE};
use team_model::verify::ReadKind;
use team_model::word::{self, WordInput, WordState};

use crate::items;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Word {
    pub id: WordId,
    pub task: TaskId,
    pub state: WordState,
    pub logged: u64,
    pub changed: u64,
}

#[derive(Debug, Clone, Default)]
pub struct Words {
    machine: word::Words,
    held: Vec<Word>,
    index: HashMap<WordId, usize>,
}

impl Words {
    #[must_use]
    pub fn new() -> Words {
        Words::default()
    }

    pub fn apply(&mut self, line: u64, event: &Event) -> Option<Result<WordState, Error>> {
        let (id, input) = WordInput::of(event)?;
        let stepped = self.machine.step(&id, input);
        if let Ok(state) = &stepped {
            match self.index.get(&id) {
                Some(&at) => {
                    if let Some(word) = self.held.get_mut(at)
                        && word.state != *state
                    {
                        word.state = *state;
                        word.changed = line;
                    }
                }
                None => {
                    self.index.insert(id.clone(), self.held.len());
                    self.held.push(Word {
                        id,
                        task: event.task.clone(),
                        state: *state,
                        logged: line,
                        changed: line,
                    });
                }
            }
        }
        Some(stepped)
    }

    #[must_use]
    pub fn get(&self, id: &WordId) -> Option<&Word> {
        self.index.get(id).and_then(|&at| self.held.get(at))
    }

    #[must_use]
    pub fn all(&self) -> &[Word] {
        &self.held
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InForce {
    pub word: WordId,
    pub task: TaskId,
    pub kind: ReadKind,
    pub message: DoorRef,
    pub state: WordState,
    pub conversations: Vec<DoorRef>,
}

#[must_use]
pub fn in_force(tasks: &[(String, Vec<Value>)]) -> Vec<InForce> {
    let mut held = Vec::new();
    for (task, events) in tasks {
        let Ok(task) = TaskId::new(task) else {
            continue;
        };
        if task.is_team() || TABLE.fold(events).status != Status::Open {
            continue;
        }
        let conversations: Vec<DoorRef> = items::conversations(events)
            .into_iter()
            .filter_map(|conversation| DoorRef::discord(conversation).ok())
            .collect();
        let states = states(events);
        for (at, event) in events.iter().enumerate() {
            let Some(kind) = standing(events, at, event) else {
                continue;
            };
            let Some(message) = event.get("message").map(items::door_id) else {
                continue;
            };
            let Ok(message) = DoorRef::discord(message) else {
                continue;
            };
            let Some(name) = text(event, "event") else {
                continue;
            };
            let Ok(word) = WordId::of(name, &task, &message) else {
                continue;
            };
            let state = states
                .iter()
                .find(|(known, _)| *known == word)
                .map_or(WordState::Logged, |(_, state)| *state);
            if state == WordState::Voided || held.iter().any(|known: &InForce| known.word == word) {
                continue;
            }
            held.push(InForce {
                word,
                task: task.clone(),
                kind,
                message,
                state,
                conversations: conversations.clone(),
            });
        }
    }
    held
}

fn standing(events: &[Value], at: usize, event: &Value) -> Option<ReadKind> {
    let later = events.get(at + 1..).unwrap_or_default();
    match text(event, "event")? {
        "merge-approved" => {
            let pr = text(event, "url")?
                .trim_end_matches('/')
                .rsplit('/')
                .next()?
                .parse::<u64>()
                .ok()?;
            let merged = later.iter().any(|after| {
                text(after, "event") == Some("merged")
                    && after.get("pr").and_then(Value::as_u64) == Some(pr)
            });
            (!merged).then_some(ReadKind::Merge)
        }
        "plan-approved" => {
            let latest = later.iter().any(|after| {
                matches!(
                    text(after, "event"),
                    Some("plan-approved" | "plan-approval-withdrawn")
                )
            });
            (!latest
                && text(event, "by") == Some("Daniel")
                && event.get("plan").is_some_and(|plan| !plan.is_null()))
            .then_some(ReadKind::Plan)
        }
        "answered" => {
            let id = text(event, "id")?;
            let script = items::latest_asked(&events[..at], id)
                .is_some_and(|asked| asked.get("script").is_some());
            let ran = later
                .iter()
                .any(|after| text(after, "event") == Some("ran") && text(after, "id") == Some(id));
            (script && !ran).then_some(ReadKind::ScriptYes)
        }
        _ => None,
    }
}

fn states(events: &[Value]) -> Vec<(WordId, WordState)> {
    let mut states: Vec<(WordId, WordState)> = Vec::new();
    for event in events {
        let input = match text(event, "event") {
            Some("word-voided") => WordInput::Void,
            Some("word-deferred") => WordInput::Defer,
            Some("word-confirmed") => WordInput::Confirm,
            _ => continue,
        };
        let Some(word) = text(event, "word").and_then(|word| WordId::new(word).ok()) else {
            continue;
        };
        let from = states
            .iter()
            .find(|(known, _)| *known == word)
            .map_or(WordState::Logged, |(_, state)| *state);
        let Some(Ok(to)) = word::transition(Some(from), input) else {
            continue;
        };
        match states.iter_mut().find(|(known, _)| *known == word) {
            Some(entry) => entry.1 = to,
            None => states.push((word, to)),
        }
    }
    states
}

fn text<'event>(event: &'event Value, field: &str) -> Option<&'event str> {
    event.get(field).and_then(Value::as_str)
}
