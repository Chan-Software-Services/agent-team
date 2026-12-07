use std::collections::HashMap;

use team_model::error::Error;
use team_model::event::Event;
use team_model::ids::{TaskId, WordId};
use team_model::word::{self, WordInput, WordState};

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
                    if let Some(word) = self.held.get_mut(at) {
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
