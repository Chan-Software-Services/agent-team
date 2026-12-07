use std::collections::HashMap;

use team_model::error::Error;
use team_model::event::Event;
use team_model::ids::{ItemId, TaskId};
use team_model::item::{self, ItemState};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    pub id: ItemId,
    pub task: TaskId,
    pub state: ItemState,
    pub opened: u64,
    pub changed: u64,
}

#[derive(Debug, Clone, Default)]
pub struct Items {
    machine: item::Items,
    held: Vec<Item>,
    index: HashMap<ItemId, usize>,
}

impl Items {
    #[must_use]
    pub fn new() -> Items {
        Items::default()
    }

    pub fn apply(&mut self, line: u64, event: &Event) -> Option<Result<ItemState, Error>> {
        let (id, _) = self.machine.input(event)?;
        let stepped = self.machine.apply(event)?;
        if let Ok(state) = &stepped {
            match self.index.get(&id) {
                Some(&at) => {
                    if let Some(item) = self.held.get_mut(at) {
                        item.state = *state;
                        item.changed = line;
                    }
                }
                None => {
                    self.index.insert(id.clone(), self.held.len());
                    self.held.push(Item {
                        id,
                        task: event.task.clone(),
                        state: *state,
                        opened: line,
                        changed: line,
                    });
                }
            }
        }
        Some(stepped)
    }

    #[must_use]
    pub fn get(&self, id: &ItemId) -> Option<&Item> {
        self.index.get(id).and_then(|&at| self.held.get(at))
    }

    #[must_use]
    pub fn all(&self) -> &[Item] {
        &self.held
    }
}
