use std::collections::HashMap;
use std::sync::Arc;

use serde_json::Value;
use team_model::canonical::RepoMoves;
use team_model::chain;
use team_model::error::Error;
use team_model::event::Event;
use team_model::ids::{DoorRef, TEAM_TASK, TaskId, WordId};
use team_model::lifecycle::{Status, TABLE};
use team_model::rename::wire_upcast;
use team_model::upcast::upcast;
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

    pub fn next(&self, id: &WordId, input: WordInput) -> Result<WordState, Error> {
        self.machine.next(id, input)
    }

    #[must_use]
    pub fn caught_up(replayed: &Arc<Words>, folded: u64, ledger: &[u8]) -> Arc<Words> {
        let total = chain::lines(ledger).count() as u64;
        if total == folded {
            return Arc::clone(replayed);
        }
        let (mut words, from) = if total > folded {
            (replayed.as_ref().clone(), folded)
        } else {
            (Words::new(), 0)
        };
        for (number, line) in (1..)
            .zip(chain::lines(ledger))
            .skip(usize::try_from(from).unwrap_or(usize::MAX))
        {
            let Ok(value) = serde_json::from_slice::<Value>(line) else {
                continue;
            };
            let value = RepoMoves::embedded().canonical_event(&wire_upcast(&value));
            if let Ok(event) = upcast(usize::try_from(number).unwrap_or(usize::MAX), &value)
                && WordInput::of(&event).is_some()
            {
                let _refused = words.apply(number, &event);
            }
        }
        Arc::new(words)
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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Skipped {
    pub task: String,
    pub kind: String,
    pub reason: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Found {
    pub words: Vec<InForce>,
    pub skipped: Vec<Skipped>,
}

#[must_use]
pub fn in_force(tasks: &[(String, Vec<Value>)], replayed: &Words) -> Found {
    let mut found = Found::default();
    for (named, events) in tasks {
        if named == TEAM_TASK || TABLE.fold(events).status != Status::Open {
            continue;
        }
        let task = TaskId::new(named);
        let mut conversations = Vec::new();
        let mut unread = Vec::new();
        for conversation in items::conversations(events) {
            match DoorRef::discord(conversation.as_str()) {
                Ok(reference) => conversations.push(reference),
                Err(error) => unread.push(Skipped {
                    task: named.clone(),
                    kind: "conversation".to_owned(),
                    reason: format!("its conversation {conversation} does not read: {error}"),
                }),
            }
        }
        let words_before = found.words.len();
        for (at, event) in events.iter().enumerate() {
            let (kind, message, word) = match word_of(task.as_ref(), events, at, event) {
                Ok(Some(word)) => word,
                Ok(None) => continue,
                Err(reason) => {
                    found.skipped.push(Skipped {
                        task: named.clone(),
                        kind: text(event, "event").unwrap_or_default().to_owned(),
                        reason,
                    });
                    continue;
                }
            };
            let state = replayed
                .get(&word)
                .map_or(WordState::Logged, |held| held.state);
            if state == WordState::Voided || found.words.iter().any(|known| known.word == word) {
                continue;
            }
            if let Ok(task) = &task {
                found.words.push(InForce {
                    word,
                    task: task.clone(),
                    kind,
                    message,
                    state,
                    conversations: conversations.clone(),
                });
            }
        }
        if found.words.len() > words_before {
            found.skipped.extend(unread);
        }
    }
    found
}

fn word_of(
    task: Result<&TaskId, &Error>,
    events: &[Value],
    at: usize,
    event: &Value,
) -> Result<Option<(ReadKind, DoorRef, WordId)>, String> {
    let Some(kind) = standing(events, at, event)? else {
        return Ok(None);
    };
    let message = match event.get("message") {
        None | Some(Value::Null) if kind == ReadKind::Merge => {
            return Err("it names no message".to_owned());
        }
        None | Some(Value::Null) => return Ok(None),
        Some(message) => items::door_id(message),
    };
    let message = DoorRef::discord(message.as_str())
        .map_err(|error| format!("its message {message} does not read: {error}"))?;
    let task = task.map_err(|error| format!("its task does not read: {error}"))?;
    let name = text(event, "event").unwrap_or_default();
    let word = WordId::of(name, task, &message)
        .map_err(|error| format!("its word's id does not read: {error}"))?;
    Ok(Some((kind, message, word)))
}

fn standing(events: &[Value], at: usize, event: &Value) -> Result<Option<ReadKind>, String> {
    let later = events.get(at + 1..).unwrap_or_default();
    Ok(match text(event, "event") {
        Some("merge-approved") => {
            let url = text(event, "url").ok_or("it names no url")?;
            let pr = url
                .trim_end_matches('/')
                .rsplit('/')
                .next()
                .and_then(|last| last.parse::<u64>().ok())
                .ok_or_else(|| format!("its url {url} does not end in a pull request's number"))?;
            let merged = later.iter().any(|after| {
                text(after, "event") == Some("merged")
                    && after.get("pr").and_then(Value::as_u64) == Some(pr)
            });
            (!merged).then_some(ReadKind::Merge)
        }
        Some("plan-approved") => {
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
        Some("answered") => {
            let id = text(event, "id").ok_or("it names no ask id")?;
            let script = items::latest_asked(events.get(..at).unwrap_or_default(), id)
                .is_some_and(|asked| asked.get("script").is_some());
            let ran = later
                .iter()
                .any(|after| text(after, "event") == Some("ran") && text(after, "id") == Some(id));
            (script && !ran).then_some(ReadKind::ScriptYes)
        }
        _ => None,
    })
}

fn text<'event>(event: &'event Value, field: &str) -> Option<&'event str> {
    event.get(field).and_then(Value::as_str)
}
