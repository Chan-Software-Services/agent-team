use std::collections::{BTreeSet, HashMap, HashSet};

use serde::{Deserialize, Serialize};
use team_model::event::{
    Event, EventKind, InboxShown, ItemClosed, ItemClosedReason, ItemNumbered, ItemOpened,
    ItemOpenedKind, ItemOpenedOwes, ItemOpenedWaits, NewEvent,
};
use team_model::ids::{ItemId, Ts};
use team_model::item::ItemState;

use crate::items::{Items, owes};

pub const TITLE: &str = "**Waiting on you**";
pub const NOTHING: &str = "Nothing waits on you.";
pub const RANKING: &str = "-# Ranked by what each answer unblocks: its task while that waits on it, the open tasks blocked on that task, the task's ready tickets and a PR to merge; ties oldest first.";
pub const WITHDRAWAL: &str = "withdrawal";
pub const ASK: &str = "ask";

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Unblocks {
    #[serde(default)]
    pub tasks: u64,
    #[serde(default)]
    pub tickets: u64,
    #[serde(default)]
    pub prs: u64,
}

impl Unblocks {
    #[must_use]
    pub fn sum(&self) -> u64 {
        self.tasks + self.tickets + self.prs
    }

    #[must_use]
    pub fn parts(&self) -> String {
        let count = |count: u64, what: &str| {
            (count > 0).then(|| format!("{count} {what}{}", if count == 1 { "" } else { "s" }))
        };
        [
            count(self.tasks, "task"),
            count(self.tickets, "ticket"),
            count(self.prs, "PR"),
        ]
        .into_iter()
        .flatten()
        .collect::<Vec<_>>()
        .join(", ")
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Candidate {
    pub key: String,
    pub rule: String,
    pub item: Option<String>,
    pub task: String,
    pub text: String,
    pub link: Option<String>,
    pub since: Option<String>,
    pub unblocks: Unblocks,
    pub name: Option<String>,
}

impl Candidate {
    #[must_use]
    pub fn shown(&self) -> String {
        match &self.link {
            Some(link) => format!("{} <{link}>", self.text),
            None => self.text.clone(),
        }
    }

    #[must_use]
    pub fn is_withdrawal(&self) -> bool {
        self.rule == WITHDRAWAL
    }

    #[must_use]
    pub fn is_derived(&self) -> bool {
        self.rule != ASK && self.rule != owes::NOTE && !self.is_withdrawal()
    }
}

pub fn candidates(stdout: &str) -> Result<Vec<Candidate>, String> {
    serde_json::from_str(stdout.trim())
        .map_err(|error| format!("its answer does not read: {error}"))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Posted {
    pub at: Ts,
    pub place: String,
    pub items: Vec<InboxShown>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Numbered {
    number: u32,
    line: u64,
}

#[derive(Debug, Clone, Default)]
pub struct Inbox {
    numbers: HashMap<ItemId, Numbered>,
    derived: HashMap<ItemId, ItemId>,
    posted: Option<Posted>,
    seen: HashMap<String, u64>,
}

impl Inbox {
    #[must_use]
    pub fn new() -> Inbox {
        Inbox::default()
    }

    pub fn apply(&mut self, line: u64, event: &Event) {
        if let EventKind::ItemNumbered(numbered) = &event.kind {
            if let Some(number) = numbered
                .number
                .as_u64()
                .and_then(|number| u32::try_from(number).ok())
            {
                self.numbers
                    .insert(numbered.item.clone(), Numbered { number, line });
            }
        } else if let EventKind::ItemClosed(closed) = &event.kind {
            self.numbers.remove(&closed.item);
        } else if let EventKind::ItemOpened(opened) = &event.kind
            && opened.rule.is_some()
        {
            self.derived.insert(opened.item.base(), opened.item.clone());
        } else if let EventKind::InboxPosted(posted) = &event.kind {
            self.posted = Some(Posted {
                at: event.ts.clone(),
                place: posted.place.as_str().to_owned(),
                items: posted.items.clone(),
            });
        }
    }

    pub fn saw(&mut self, kind: &str, line: u64) {
        if let Some(seen) = self.seen.get_mut(kind) {
            *seen = line;
        } else {
            self.seen.insert(kind.to_owned(), line);
        }
    }

    #[must_use]
    pub fn seen(&self) -> &HashMap<String, u64> {
        &self.seen
    }

    #[must_use]
    pub fn number(&self, item: &ItemId) -> Option<u32> {
        self.numbers.get(item).map(|numbered| numbered.number)
    }

    #[must_use]
    pub fn posted(&self) -> Option<&Posted> {
        self.posted.as_ref()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Listed {
    pub number: u32,
    pub item: ItemId,
    pub candidate: Candidate,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Adoption {
    pub numbers: HashMap<String, u32>,
    pub shown: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Plan {
    pub events: Vec<NewEvent>,
    pub listed: Vec<Listed>,
    pub withdrawals: Vec<Candidate>,
    pub adopted: Vec<Listed>,
    pub warnings: Vec<String>,
}

#[must_use]
pub fn plan(
    candidates: &[Candidate],
    items: &Items,
    inbox: &Inbox,
    at: &Ts,
    adoption: Option<&Adoption>,
    showing: &[u32],
) -> Plan {
    let mut plan = Plan::default();
    let mut opened = Vec::new();
    let mut taken: HashSet<ItemId> = HashSet::new();
    let mut chosen: Vec<(ItemId, &Candidate)> = Vec::new();
    for candidate in candidates {
        if candidate.is_withdrawal() {
            plan.withdrawals.push(candidate.clone());
            continue;
        }
        let Some(item) = listed_item(candidate, items, inbox, at, &mut plan.warnings) else {
            continue;
        };
        if !taken.insert(item.id.clone()) {
            continue;
        }
        if item.opens {
            opened.push((item.id.clone(), candidate));
        }
        chosen.push((item.id, candidate));
    }
    let numbers = numbered(&chosen, inbox, adoption, showing);
    let mut events: Vec<NewEvent> = opened
        .iter()
        .map(|(id, candidate)| opening(at, id, candidate))
        .collect();
    let mut closing: BTreeSet<&ItemId> = inbox.derived.values().collect();
    closing.extend(inbox.numbers.keys());
    for id in closing {
        let open = items
            .get(id)
            .is_some_and(|item| item.state != ItemState::Closed);
        if open && !taken.contains(id) {
            let settled = ItemClosed::new(id.clone(), ItemClosedReason::Settled);
            events.push(NewEvent::team(at, settled));
        }
    }
    for ((id, candidate), (number, logged, adopted)) in chosen.into_iter().zip(numbers) {
        if logged {
            let numbered = ItemNumbered {
                item: id.clone(),
                number: number.into(),
                note: None,
            };
            events.push(NewEvent::team(at, numbered));
        }
        let listed = Listed {
            number,
            item: id,
            candidate: candidate.clone(),
        };
        if adopted {
            plan.adopted.push(listed.clone());
        }
        plan.listed.push(listed);
    }
    plan.events = events;
    plan
}

struct Chosen {
    id: ItemId,
    opens: bool,
}

fn listed_item(
    candidate: &Candidate,
    items: &Items,
    inbox: &Inbox,
    at: &Ts,
    warnings: &mut Vec<String>,
) -> Option<Chosen> {
    let Some(text) = candidate.item.as_deref() else {
        warnings.push(format!(
            "{} names no item, so it is left out",
            candidate.key
        ));
        return None;
    };
    let base = match ItemId::new(text) {
        Ok(base) => base,
        Err(error) => {
            warnings.push(format!("{} is left out: {error}", candidate.key));
            return None;
        }
    };
    if !candidate.is_derived() {
        return Some(Chosen {
            id: base,
            opens: false,
        });
    }
    let latest = inbox.derived.get(&base).unwrap_or(&base);
    match items.get(latest).map(|item| item.state) {
        None => Some(Chosen {
            id: latest.clone(),
            opens: true,
        }),
        Some(ItemState::Closed) => {
            let again = match base.again(at) {
                Ok(again) => again,
                Err(error) => {
                    warnings.push(format!("{} is left out: {error}", candidate.key));
                    return None;
                }
            };
            if items.get(&again).is_some() {
                warnings.push(format!(
                    "{} is left out until the next run: {again} closed this second",
                    candidate.key
                ));
                return None;
            }
            Some(Chosen {
                id: again,
                opens: true,
            })
        }
        Some(_) => Some(Chosen {
            id: latest.clone(),
            opens: false,
        }),
    }
}

fn numbered(
    chosen: &[(ItemId, &Candidate)],
    inbox: &Inbox,
    adoption: Option<&Adoption>,
    showing: &[u32],
) -> Vec<(u32, bool, bool)> {
    let claims: Vec<Option<(u32, u64, bool)>> = chosen
        .iter()
        .map(|(id, candidate)| {
            adoption
                .and_then(|adoption| adoption.numbers.get(&candidate.key))
                .map(|&number| (number, u64::MAX, true))
                .or_else(|| {
                    inbox
                        .numbers
                        .get(id)
                        .map(|numbered| (numbered.number, numbered.line, false))
                })
                .filter(|(number, _, _)| *number > 0)
        })
        .collect();
    let mut winners: HashMap<u32, (usize, u64)> = HashMap::new();
    for (at, claim) in claims.iter().enumerate() {
        if let Some((number, line, _)) = claim {
            let wins = winners.get(number).is_none_or(|&(_, held)| *line > held);
            if wins {
                winners.insert(*number, (at, *line));
            }
        }
    }
    let mut held: BTreeSet<u32> = winners.keys().copied().collect();
    let shown: Vec<u32> = match adoption {
        Some(adoption) => adoption.shown.clone(),
        None => inbox
            .posted
            .iter()
            .flat_map(|posted| posted.items.iter().map(|shown| shown.number))
            .collect(),
    };
    held.extend(shown);
    held.extend(showing);
    claims
        .iter()
        .enumerate()
        .map(|(at, claim)| match claim {
            Some((number, _, adopted))
                if winners.get(number).is_some_and(|&(won, _)| won == at) =>
            {
                (*number, *adopted, *adopted)
            }
            _ => {
                let number = (1..).find(|number| !held.contains(number)).unwrap_or(1);
                held.insert(number);
                (number, true, false)
            }
        })
        .collect()
}

fn opening(at: &Ts, id: &ItemId, candidate: &Candidate) -> NewEvent {
    let opened = ItemOpened {
        rule: Some(candidate.rule.clone()),
        key: Some(candidate.key.clone()),
        since: candidate.since.clone(),
        ..ItemOpened::new(
            id.clone(),
            ItemOpenedKind::Request,
            ItemOpenedOwes::Daniel,
            ItemOpenedWaits::Team,
            candidate.shown(),
        )
    };
    NewEvent::team(at, opened)
}

#[must_use]
pub fn line(listed: &Listed) -> String {
    let unblocks = listed.candidate.unblocks;
    let parts = unblocks.parts();
    format!(
        "- **{}** {} - unblocks {}{}",
        listed.number,
        listed.candidate.shown(),
        unblocks.sum(),
        if parts.is_empty() {
            String::new()
        } else {
            format!(" ({parts})")
        }
    )
}

#[must_use]
pub fn withdrawal_line(candidate: &Candidate) -> String {
    format!("-# {}", candidate.shown())
}

#[must_use]
pub fn owed_line(owe: &str) -> String {
    format!("-# Owed you: {owe}")
}

#[must_use]
pub fn text(listed: &[Listed], owes: &[String], withdrawals: &[Candidate]) -> String {
    let mut lines = vec![TITLE.to_owned()];
    if listed.is_empty() {
        lines.push(NOTHING.to_owned());
    } else {
        lines.extend(listed.iter().map(line));
        lines.push(RANKING.to_owned());
    }
    lines.extend(owes.iter().map(|owe| owed_line(owe)));
    lines.extend(withdrawals.iter().map(withdrawal_line));
    lines.join("\n") + "\n"
}
