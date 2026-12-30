use std::collections::HashMap;
use std::fmt;
use std::path::{Component, Path, PathBuf};

use jiff::civil::Date;
use serde_json::Value;
use team_model::chain::sha256_hex;
use team_model::contract::CONTRACT;
use team_model::error::{ClockReason, Error, ItemReason};
use team_model::event::{
    Answered, Event, EventKind, ItemClosed, ItemClosedReason, ItemOpened, ItemOpenedKind,
    ItemOpenedOwes, ItemOpenedWaits, NewEvent,
};
use team_model::ids::{DoorRef, ItemId, TEAM_TASK, TaskId, Ts};
use team_platform::{FileKind, Platform};

use crate::items::Items;
use crate::items::inbox::{Candidate, Unblocks};

pub const REVIEW_DAYS: i64 = 3;
pub const MAX_REVIEW_DAYS: i64 = 7;
pub const MAX_LENGTH: usize = 300;
pub const SHOWN: usize = 150;
pub const NOTE: &str = "note";
pub const GRAMMAR: &str = "handoff H<n> answered, task T<n> opened|closed|merged, ledger T<n> <kind>, pr <GitHub PR URL> merged, or file <path>";
const HANDOFFS: &str = "assistant/handoffs.jsonl";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum List {
    Coordinator,
    Assistant,
}

impl List {
    pub fn parse(text: &str) -> Result<List, Error> {
        match text {
            "coordinator" => Ok(List::Coordinator),
            "assistant" => Ok(List::Assistant),
            other => Err(refused(format!(
                "the list is coordinator or assistant, not '{other}'"
            ))),
        }
    }

    fn owing(self) -> ItemOpenedOwes {
        match self {
            List::Coordinator => ItemOpenedOwes::Coordinator,
            List::Assistant => ItemOpenedOwes::Assistant,
        }
    }

    fn waiting(self) -> ItemOpenedWaits {
        match self {
            List::Coordinator => ItemOpenedWaits::Coordinator,
            List::Assistant => ItemOpenedWaits::Assistant,
        }
    }

    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            List::Coordinator => "coordinator",
            List::Assistant => "assistant",
        }
    }

    #[must_use]
    pub fn file(self) -> &'static str {
        match self {
            List::Coordinator => "tasks/current.md",
            List::Assistant => "assistant/current.md",
        }
    }

    fn of_owes(owes: ItemOpenedOwes) -> Option<List> {
        match owes {
            ItemOpenedOwes::Coordinator => Some(List::Coordinator),
            ItemOpenedOwes::Assistant => Some(List::Assistant),
            ItemOpenedOwes::Daniel => None,
        }
    }

    fn of_waits(waits: ItemOpenedWaits) -> Option<List> {
        match waits {
            ItemOpenedWaits::Coordinator => Some(List::Coordinator),
            ItemOpenedWaits::Assistant => Some(List::Assistant),
            ItemOpenedWaits::Daniel | ItemOpenedWaits::Team => None,
        }
    }

    fn ownership(self, by: List) -> Result<(), Error> {
        match (self, by) {
            (List::Coordinator, List::Assistant) => Err(refused(
                "tasks/current.md's owes are the coordinator's: the assistant keeps its own (--list assistant), and hands the coordinator a note for its".to_owned(),
            )),
            (List::Assistant, List::Coordinator) => Err(refused(
                "assistant/current.md's owes are the assistant's, which only the assistant keeps; the coordinator keeps its own (--list coordinator)".to_owned(),
            )),
            (List::Coordinator, List::Coordinator) | (List::Assistant, List::Assistant) => Ok(()),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Owe,
    Ask,
}

impl Kind {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Kind::Owe => "owe",
            Kind::Ask => "ask",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Condition {
    Handoff(String),
    Task { task: String, event: String },
    Ledger { task: String, kind: String },
    Pr(String),
    File(String),
}

impl Condition {
    pub fn parse(text: &str) -> Result<Condition, String> {
        let words: Vec<&str> = text.split(' ').collect();
        match words.as_slice() {
            ["handoff", id, "answered"] if ordinal(id, 'H') => {
                Ok(Condition::Handoff((*id).to_owned()))
            }
            ["task", task, event @ ("opened" | "closed" | "merged")] if ordinal(task, 'T') => {
                Ok(Condition::Task {
                    task: (*task).to_owned(),
                    event: (*event).to_owned(),
                })
            }
            ["pr", url, "merged"] if pr_url(url) => Ok(Condition::Pr((*url).to_owned())),
            ["ledger", task, kind] if ordinal(task, 'T') && !kind.is_empty() => {
                if CONTRACT.kind(kind).is_some() {
                    Ok(Condition::Ledger {
                        task: (*task).to_owned(),
                        kind: (*kind).to_owned(),
                    })
                } else {
                    Err(format!(
                        "the condition's kind '{kind}' is not a ledger kind (team-log --help lists them)"
                    ))
                }
            }
            _ => match text.strip_prefix("file ").filter(|path| !path.is_empty()) {
                Some(path) => {
                    if path.split('/').any(|part| part == "..") {
                        Err(format!(
                            "the condition's path '{path}' is not in the team home: it holds '..'"
                        ))
                    } else if path.starts_with('/') || path.starts_with('~') {
                        Err(format!(
                            "the condition's path '{path}' is not relative to the team home"
                        ))
                    } else {
                        Ok(Condition::File(path.to_owned()))
                    }
                }
                None => Err(format!("the condition '{text}' is not one of: {GRAMMAR}")),
            },
        }
    }
}

fn ordinal(text: &str, prefix: char) -> bool {
    text.strip_prefix(prefix).is_some_and(|digits| {
        !digits.is_empty()
            && !digits.starts_with('0')
            && digits.bytes().all(|byte| byte.is_ascii_digit())
    })
}

fn pr_url(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://github.com/") else {
        return false;
    };
    let rest = rest.strip_suffix('/').unwrap_or(rest);
    let parts: Vec<&str> = rest.split('/').collect();
    matches!(parts.as_slice(), [owner, repo, "pull", number]
        if !owner.is_empty() && !repo.is_empty()
            && !owner.contains(char::is_whitespace) && !repo.contains(char::is_whitespace)
            && ordinal(&format!("T{number}"), 'T'))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum End {
    Until(String),
    Review(String),
}

impl fmt::Display for End {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            End::Until(condition) => write!(formatter, "until {condition}"),
            End::Review(date) => write!(formatter, "review {date}"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ending {
    Until(String),
    Review,
    ReviewBy(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Owe {
    pub id: ItemId,
    pub task: TaskId,
    pub kind: Kind,
    pub list: List,
    pub text: String,
    pub place: String,
    pub end: Option<End>,
    pub added: String,
    pub key: Option<String>,
}

impl Owe {
    #[must_use]
    pub fn hex(&self) -> &str {
        self.id.as_str().rsplit('/').next().unwrap_or_default()
    }

    #[must_use]
    pub fn short(&self) -> String {
        short(self.kind, &self.task, &self.text, &self.place)
    }

    #[must_use]
    pub fn line(&self) -> String {
        line(&self.short(), self.end.as_ref(), &self.added)
    }

    #[must_use]
    pub fn review(&self) -> Option<&str> {
        match &self.end {
            Some(End::Review(date)) => Some(date.as_str()),
            Some(End::Until(_)) | None => None,
        }
    }

    #[must_use]
    pub fn shown_task(&self) -> Option<&str> {
        (!self.task.is_team()).then(|| self.task.as_str())
    }

    #[must_use]
    pub fn link(&self) -> Option<&str> {
        (self.place.starts_with("http://") || self.place.starts_with("https://"))
            .then_some(self.place.as_str())
    }

    #[must_use]
    pub fn shown(&self) -> String {
        let mut words = Vec::new();
        if self.list == List::Assistant {
            words.push("Assistant:".to_owned());
        }
        if let Some(task) = self.shown_task() {
            words.push(task.to_owned());
        }
        words.push(clip(&self.text, SHOWN));
        words.join(" ")
    }

    #[must_use]
    pub fn owed(&self) -> String {
        match self.link() {
            Some(link) => format!("{} <{link}>", self.shown()),
            None => self.shown(),
        }
    }

    #[must_use]
    pub fn name(&self) -> String {
        let mut name = format!("{NOTE} {} {}", self.task, self.hex());
        if self.list == List::Assistant {
            name.push_str(" assistant");
        }
        name
    }

    #[must_use]
    pub fn candidate(&self) -> Candidate {
        Candidate {
            key: format!("{NOTE} {}", self.hex()),
            rule: NOTE.to_owned(),
            item: Some(self.id.as_str().to_owned()),
            task: self.task.as_str().to_owned(),
            text: self.shown(),
            link: self.link().map(str::to_owned),
            since: None,
            unblocks: Unblocks::default(),
            name: Some(self.name()),
        }
    }

    fn opening(&self, at: &Ts) -> NewEvent {
        let (owes, waits) = match self.kind {
            Kind::Owe => (self.list.owing(), ItemOpenedWaits::Daniel),
            Kind::Ask => (ItemOpenedOwes::Daniel, self.list.waiting()),
        };
        let (close, review) = match &self.end {
            Some(End::Until(condition)) => (Some(condition.to_string()), None),
            Some(End::Review(date)) => (None, Some(date.to_string())),
            None => (None, None),
        };
        let opened = ItemOpened {
            r#where: Some(self.place.clone()),
            close,
            review,
            key: self.key.clone(),
            since: Some(self.added.clone()),
            ..ItemOpened::new(
                self.id.clone(),
                ItemOpenedKind::Request,
                owes,
                waits,
                self.text.clone(),
            )
        };
        NewEvent::team(at, opened)
    }
}

#[must_use]
pub fn short(kind: Kind, task: &TaskId, text: &str, place: &str) -> String {
    let task = if task.is_team() { "-" } else { task.as_str() };
    format!("{} {task} {text} | {place}", kind.name())
}

#[must_use]
pub fn line(short: &str, end: Option<&End>, added: &str) -> String {
    match end {
        Some(end) => format!("{short} | {end} | added {added}"),
        None => format!("{short} | added {added}"),
    }
}

pub const TEAM_ASK_KEY: &str = "ask ";

#[must_use]
pub fn team_ask_key(id: &str) -> String {
    format!("{TEAM_ASK_KEY}{id}")
}

#[must_use]
pub fn hex(line: &str) -> String {
    sha256_hex(line.as_bytes()).chars().take(6).collect()
}

fn item_of(task: &TaskId, line: &str) -> Result<ItemId, Error> {
    ItemId::new(format!("request/{task}/{}", hex(line)))
}

#[derive(Debug, Clone, Default)]
pub struct Owes {
    open: Vec<Owe>,
    latest: HashMap<String, HashMap<String, String>>,
}

impl Owes {
    #[must_use]
    pub fn new() -> Owes {
        Owes::default()
    }

    pub fn apply(&mut self, event: &Event) {
        let task = event.task.as_str();
        if task != TEAM_TASK {
            let kinds = self.latest.entry(task.to_owned()).or_default();
            kinds.insert(event.kind.kind().to_owned(), event.ts.as_str().to_owned());
        }
        if let EventKind::ItemClosed(closed) = &event.kind {
            self.open.retain(|owe| owe.id != closed.item);
        } else if let EventKind::ItemOpened(opened) = &event.kind {
            if opened.kind != ItemOpenedKind::Request
                || opened.rule.is_some()
                || self.get(&opened.item).is_some()
                || !listed_form(&opened.item)
            {
                return;
            }
            let (kind, list) = match (List::of_owes(opened.owes), List::of_waits(opened.waits)) {
                (Some(list), None) if opened.waits == ItemOpenedWaits::Daniel => (Kind::Owe, list),
                (None, Some(list)) => (Kind::Ask, list),
                _ => return,
            };
            let end = match (&opened.close, &opened.review) {
                (Some(condition), _) => Some(End::Until(condition.clone())),
                (None, Some(date)) => Some(End::Review(date.clone())),
                (None, None) => None,
            };
            let Some(task) = task_of(&opened.item) else {
                return;
            };
            self.open.push(Owe {
                id: opened.item.clone(),
                task,
                kind,
                list,
                text: opened.text.clone(),
                place: opened.r#where.clone().unwrap_or_default(),
                end,
                added: opened
                    .since
                    .clone()
                    .unwrap_or_else(|| event.ts.as_str().to_owned()),
                key: opened.key.clone(),
            });
        }
    }

    #[must_use]
    pub fn open(&self) -> &[Owe] {
        &self.open
    }

    #[must_use]
    pub fn get(&self, id: &ItemId) -> Option<&Owe> {
        self.open.iter().find(|owe| owe.id == *id)
    }

    #[must_use]
    pub fn owed(&self) -> Vec<&Owe> {
        self.open
            .iter()
            .filter(|owe| owe.kind == Kind::Owe)
            .collect()
    }

    #[must_use]
    pub fn asks(&self) -> Vec<Candidate> {
        self.open
            .iter()
            .filter(|owe| owe.kind == Kind::Ask)
            .map(Owe::candidate)
            .collect()
    }

    #[must_use]
    pub fn keyed(&self, task: &TaskId, key: &str) -> Option<&Owe> {
        self.open
            .iter()
            .find(|owe| owe.task == *task && owe.key.as_deref() == Some(key))
    }

    #[must_use]
    pub fn team_ask_ids(&self) -> Vec<&str> {
        self.open
            .iter()
            .filter(|owe| owe.kind == Kind::Ask && owe.task.is_team())
            .filter_map(|owe| owe.key.as_deref()?.strip_prefix(TEAM_ASK_KEY))
            .collect()
    }

    #[must_use]
    pub fn team_ask(&self, id: &str) -> Option<&Owe> {
        self.keyed(&TaskId::team(), &team_ask_key(id))
    }

    #[must_use]
    pub fn team_ask_of_note(&self, hex: &str) -> Option<&Owe> {
        self.open.iter().find(|owe| {
            owe.kind == Kind::Ask
                && owe.task.is_team()
                && owe.hex() == hex
                && owe
                    .key
                    .as_deref()
                    .is_some_and(|key| key.starts_with(TEAM_ASK_KEY))
        })
    }

    #[must_use]
    pub fn answered(
        &self,
        id: &str,
        message: &DoorRef,
        answer: &str,
        at: &Ts,
    ) -> Option<(Owe, NewEvent)> {
        let owe = self.team_ask(id)?;
        let closed = ItemClosed {
            message: Some(message.clone()),
            answer: Some(answer.to_owned()),
            ..ItemClosed::new(owe.id.clone(), ItemClosedReason::Answered)
        };
        Some((owe.clone(), NewEvent::team(at, closed)))
    }

    pub fn add(&self, adding: &Adding, places: &Places<'_>, at: &Ts) -> Result<Opened, Error> {
        adding.list.ownership(adding.by)?;
        let end = match &adding.ending {
            Ending::Until(condition) => {
                Condition::parse(condition)
                    .map_err(|why| refused(format!("refusing the item: {why}")))?;
                End::Until(condition.clone())
            }
            Ending::Review => End::Review(days_out(at, REVIEW_DAYS)?),
            Ending::ReviewBy(date) => End::Review(review_by(at, date)?),
        };
        let mut problems = Vec::new();
        text_problems(&adding.text, &mut problems);
        if adding.place.contains(" | ") {
            problems.push("the where holds ' | '".to_owned());
        } else if adding.place.contains('\n') {
            problems.push("the where holds a newline".to_owned());
        } else if let Some(why) = places.problem(&adding.place) {
            problems.push(why);
        }
        let short = short(adding.kind, &adding.task, &adding.text, &adding.place);
        let length = short.chars().count() + 2;
        if length > MAX_LENGTH {
            problems.push(format!(
                "the line is {length} characters, over {MAX_LENGTH}"
            ));
        }
        if self
            .open
            .iter()
            .any(|owe| owe.list == adding.list && owe.short() == short)
        {
            problems.push(format!(
                "the item is already open on {}'s list",
                adding.list.name()
            ));
        }
        if !problems.is_empty() {
            return Err(refused(format!(
                "refusing the item: {}",
                problems.join("; ")
            )));
        }
        let owe = self.made(
            adding.kind,
            adding.list,
            &adding.task,
            &adding.text,
            &adding.place,
            Some(end),
            at.as_str(),
            adding.key.clone(),
        )?;
        Ok(Opened {
            event: owe.opening(at),
            owe,
        })
    }

    #[allow(
        clippy::too_many_arguments,
        reason = "an owed line's parts, given once by each of its callers"
    )]
    fn made(
        &self,
        kind: Kind,
        list: List,
        task: &TaskId,
        text: &str,
        place: &str,
        end: Option<End>,
        added: &str,
        key: Option<String>,
    ) -> Result<Owe, Error> {
        let whole = line(&short(kind, task, text, place), end.as_ref(), added);
        let id = item_of(task, &whole)?;
        if self.get(&id).is_some() {
            return Err(refused(format!(
                "{} is already open: run it again in a second",
                hex(&whole)
            )));
        }
        Ok(Owe {
            id,
            task: task.clone(),
            kind,
            list,
            text: text.to_owned(),
            place: place.to_owned(),
            end,
            added: added.to_owned(),
            key,
        })
    }

    pub fn ask(
        &self,
        task: &TaskId,
        key: &str,
        text: &str,
        place: &str,
        at: &Ts,
    ) -> Result<Opened, Error> {
        let mut problems = Vec::new();
        text_problems(text, &mut problems);
        if !problems.is_empty() {
            return Err(refused(format!(
                "refusing the ask: {}",
                problems.join("; ")
            )));
        }
        let owe = self.made(
            Kind::Ask,
            List::Coordinator,
            task,
            text,
            place,
            None,
            at.as_str(),
            Some(key.to_owned()),
        )?;
        Ok(Opened {
            event: owe.opening(at),
            owe,
        })
    }

    pub fn import(
        &self,
        list: List,
        text: &str,
        items: &Items,
        at: &Ts,
    ) -> Result<Option<Opened>, Error> {
        let item = text.strip_prefix("- ").unwrap_or(text);
        let parts: Vec<&str> = item.split(" | ").collect();
        let (head, place, end, added) = match parts.as_slice() {
            [head, place] => (
                *head,
                *place,
                Some(End::Review(days_out(at, REVIEW_DAYS)?)),
                at.as_str().to_owned(),
            ),
            [head, place, end, added] => {
                let added = added
                    .strip_prefix("added ")
                    .filter(|time| Ts::new(*time).is_ok())
                    .ok_or_else(|| {
                        refused(format!("the added '{added}' is not added <UTC time>"))
                    })?;
                (*head, *place, Some(end_of(end)?), added.to_owned())
            }
            _ => {
                return Err(refused(format!(
                    "'{item}' is no item as team-current writes one: team-current check says why"
                )));
            }
        };
        let mut words = head.splitn(3, ' ');
        let kind = match words.next() {
            Some("owe") => Kind::Owe,
            Some("ask") => Kind::Ask,
            other => {
                return Err(refused(format!(
                    "kind '{}' is not ask or owe, so it stays on the list",
                    other.unwrap_or_default()
                )));
            }
        };
        let task = match words.next() {
            Some("-") => TaskId::team(),
            Some(task) if ordinal(task, 'T') => TaskId::new(task)?,
            other => {
                return Err(refused(format!(
                    "task '{}' is not T<n> or -",
                    other.unwrap_or_default()
                )));
            }
        };
        let text = words.next().unwrap_or_default();
        if text.is_empty() {
            return Err(refused("the line has no text".to_owned()));
        }
        let whole = line(&short(kind, &task, text, place), end.as_ref(), &added);
        let id = item_of(&task, &whole)?;
        if items.get(&id).is_some() {
            return Ok(None);
        }
        let owe = Owe {
            id,
            task,
            kind,
            list,
            text: text.to_owned(),
            place: place.to_owned(),
            end,
            added,
            key: None,
        };
        Ok(Some(Opened {
            event: owe.opening(at),
            owe,
        }))
    }

    pub fn matched(&self, prefix: &str, by: List) -> Result<&Owe, Error> {
        if !(4..=6).contains(&prefix.len())
            || !prefix
                .bytes()
                .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
        {
            return Err(refused(format!(
                "an id is 4 to 6 hex digits, not '{prefix}'"
            )));
        }
        let matches: Vec<&Owe> = self
            .open
            .iter()
            .filter(|owe| owe.hex().starts_with(prefix))
            .collect();
        match matches.as_slice() {
            [] => Err(refused(format!("{prefix} matches no open owe or ask"))),
            [owe] => {
                owe.list.ownership(by)?;
                Ok(owe)
            }
            many => Err(refused(format!(
                "{prefix} matches {} items: {}",
                many.len(),
                many.iter()
                    .map(|owe| format!("{} {}", owe.hex(), owe.line()))
                    .collect::<Vec<_>>()
                    .join("; ")
            ))),
        }
    }

    pub fn done(&self, prefix: &str, by: List, at: &Ts) -> Result<(Owe, NewEvent), Error> {
        let owe = self.matched(prefix, by)?;
        Ok((owe.clone(), closing(at, owe, ItemClosedReason::Done, None)))
    }

    pub fn renew(
        &self,
        prefix: &str,
        by: List,
        ending: &Ending,
        reason: &str,
        at: &Ts,
    ) -> Result<Renewed, Error> {
        let owe = self.matched(prefix, by)?;
        if let Some(End::Until(condition)) = &owe.end {
            return Err(refused(format!(
                "{} closes on its condition (until {condition}), so it takes no review date; done it once it is done",
                owe.hex()
            )));
        }
        if reason.trim().is_empty() {
            return Err(refused(
                "the reason is empty: say why the item still stands".to_owned(),
            ));
        }
        if reason.contains('\n') {
            return Err(refused("the reason holds a newline".to_owned()));
        }
        let review = match ending {
            Ending::Review => days_out(at, REVIEW_DAYS)?,
            Ending::ReviewBy(date) => review_by(at, date)?,
            Ending::Until(_) => {
                return Err(refused(
                    "renew takes one new review date: --review (3 days out) or --review-by <YYYY-MM-DD> (at most 7)".to_owned(),
                ));
            }
        };
        let renewed = self.made(
            owe.kind,
            owe.list,
            &owe.task,
            &owe.text,
            &owe.place,
            Some(End::Review(review.clone())),
            at.as_str(),
            owe.key.clone(),
        )?;
        let note = format!("renewed as {} to {review}: {reason}", renewed.hex());
        Ok(Renewed {
            events: vec![
                closing(at, owe, ItemClosedReason::Superseded, Some(&note)),
                renewed.opening(at),
            ],
            old: owe.clone(),
            owe: renewed,
        })
    }

    #[must_use]
    pub fn met(&self, platform: &dyn Platform, home: &Path) -> Vec<(Owe, String)> {
        let handoffs = platform
            .read(&home.join(HANDOFFS))
            .ok()
            .flatten()
            .and_then(|bytes| String::from_utf8(bytes).ok())
            .unwrap_or_default();
        let answered: Vec<String> = handoffs
            .lines()
            .filter_map(|line| serde_json::from_str::<Value>(line).ok())
            .filter(|line| line.get("event").and_then(Value::as_str) == Some(Answered::KIND))
            .filter_map(|line| line.get("id").and_then(Value::as_str).map(str::to_owned))
            .collect();
        self.open
            .iter()
            .filter_map(|owe| {
                let Some(End::Until(text)) = &owe.end else {
                    return None;
                };
                let held = match Condition::parse(text).ok()? {
                    Condition::Handoff(id) => answered.contains(&id),
                    Condition::Task { task, event } => self.seen(&task, &event).is_some(),
                    Condition::Ledger { task, kind } => self
                        .seen(&task, &kind)
                        .is_some_and(|ts| ts >= owe.added.as_str()),
                    Condition::File(path) => there(platform, &home.join(path)).is_some(),
                    Condition::Pr(_) => false,
                };
                held.then(|| (owe.clone(), text.clone()))
            })
            .collect()
    }

    #[must_use]
    pub fn prs(&self) -> Vec<(Owe, String)> {
        self.open
            .iter()
            .filter_map(|owe| match &owe.end {
                Some(End::Until(text)) => match Condition::parse(text) {
                    Ok(Condition::Pr(url)) => Some((owe.clone(), url)),
                    _ => None,
                },
                _ => None,
            })
            .collect()
    }

    fn seen(&self, task: &str, kind: &str) -> Option<&str> {
        self.latest
            .get(task)
            .and_then(|kinds| kinds.get(kind))
            .map(String::as_str)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Adding {
    pub kind: Kind,
    pub list: List,
    pub by: List,
    pub task: TaskId,
    pub text: String,
    pub place: String,
    pub ending: Ending,
    pub key: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Opened {
    pub owe: Owe,
    pub event: NewEvent,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Renewed {
    pub old: Owe,
    pub owe: Owe,
    pub events: Vec<NewEvent>,
}

#[must_use]
pub fn closing(at: &Ts, owe: &Owe, reason: ItemClosedReason, note: Option<&str>) -> NewEvent {
    let closed = ItemClosed {
        note: note.map(str::to_owned),
        ..ItemClosed::new(owe.id.clone(), reason)
    };
    NewEvent::team(at, closed)
}

fn task_of(item: &ItemId) -> Option<TaskId> {
    item.as_str()
        .split('/')
        .nth(1)
        .and_then(|task| TaskId::new(task).ok())
}

fn listed_form(item: &ItemId) -> bool {
    let parts: Vec<&str> = item.as_str().split('/').collect();
    matches!(parts.as_slice(), ["request", _, key] if key.len() == 6)
}

fn text_problems(text: &str, problems: &mut Vec<String>) {
    if text.trim().is_empty() {
        problems.push("the line has no text".to_owned());
    }
    if text.contains(" | ") {
        problems.push("the text holds ' | '".to_owned());
    }
    if text.contains('\n') {
        problems.push("the text holds a newline".to_owned());
    }
}

fn end_of(text: &str) -> Result<End, Error> {
    if let Some(condition) = text.strip_prefix("until ") {
        Ok(End::Until(condition.to_owned()))
    } else if let Some(date) = text
        .strip_prefix("review ")
        .filter(|date| date.parse::<Date>().is_ok())
    {
        Ok(End::Review(date.to_owned()))
    } else {
        Err(refused(format!(
            "the end '{text}' is not until <condition> or review <YYYY-MM-DD>"
        )))
    }
}

fn today(at: &Ts) -> Result<Date, Error> {
    at.as_str()
        .get(..10)
        .and_then(|day| day.parse::<Date>().ok())
        .ok_or_else(|| Error::from(ClockReason::NoDate(at.to_string())))
}

fn days_out(at: &Ts, days: i64) -> Result<String, Error> {
    let date = today(at)?
        .checked_add(jiff::Span::new().days(days))
        .map_err(|error| Error::from(ClockReason::DateOutOfRange(error.to_string())))?;
    Ok(date.to_string())
}

fn review_by(at: &Ts, text: &str) -> Result<String, Error> {
    let well_formed = text.len() == 10
        && text.bytes().enumerate().all(|(at, byte)| {
            if at == 4 || at == 7 {
                byte == b'-'
            } else {
                byte.is_ascii_digit()
            }
        });
    let date = text
        .parse::<Date>()
        .ok()
        .filter(|_| well_formed)
        .ok_or_else(|| refused(format!("the review date '{text}' is not a YYYY-MM-DD date")))?;
    let today = today(at)?;
    if date < today {
        return Err(refused(format!(
            "the review date {text} is before today ({today})"
        )));
    }
    let last = days_out(at, MAX_REVIEW_DAYS)?;
    if text > last.as_str() {
        return Err(refused(format!(
            "the review date {text} is more than {MAX_REVIEW_DAYS} days out (at most {last})"
        )));
    }
    Ok(text.to_owned())
}

pub struct Places<'a> {
    platform: &'a dyn Platform,
    pub home: PathBuf,
    pub user_home: PathBuf,
    pub temp: Vec<PathBuf>,
}

impl<'a> Places<'a> {
    #[must_use]
    pub fn new(
        platform: &'a dyn Platform,
        home: &Path,
        user_home: &Path,
        tmpdir: Option<&Path>,
    ) -> Places<'a> {
        let mut roots = vec![
            PathBuf::from("/tmp"),
            PathBuf::from("/var/tmp"),
            PathBuf::from("/var/folders"),
            PathBuf::from("/private/var/folders"),
            user_home.join(".claude/jobs"),
        ];
        roots.extend(tmpdir.map(Path::to_path_buf));
        Places {
            platform,
            home: resolved(platform, home),
            user_home: user_home.to_path_buf(),
            temp: roots
                .iter()
                .map(|root| resolved(platform, root))
                .filter(|root| root != Path::new("/"))
                .collect(),
        }
    }

    #[must_use]
    pub fn problem(&self, place: &str) -> Option<String> {
        let url = (place.starts_with("http://") || place.starts_with("https://"))
            && place.len() > "https://".len()
            && !place.contains(char::is_whitespace);
        let digits = |text: &str| {
            (17..=20).contains(&text.len()) && text.bytes().all(|byte| byte.is_ascii_digit())
        };
        let discord = digits(place.strip_prefix("Discord ").unwrap_or(place));
        let ledger = place
            .strip_prefix("ledger ")
            .is_some_and(|time| Ts::new(time).is_ok());
        if url || discord || ledger {
            return None;
        }
        let path = match place.strip_prefix("~/") {
            Some(rest) => self.user_home.join(rest),
            None if place.starts_with('/') => PathBuf::from(place),
            None => self.home.join(place),
        };
        let path = resolved(self.platform, &path);
        let inside = path.starts_with(&self.home) && path != self.home;
        if inside && there(self.platform, &path) == Some(FileKind::File) {
            None
        } else if !inside && self.temp.iter().any(|root| path.starts_with(root)) {
            Some(format!("the where '{place}' is a temp path"))
        } else {
            Some(format!(
                "the where '{place}' is not a file in the team home"
            ))
        }
    }
}

fn there(platform: &dyn Platform, path: &Path) -> Option<FileKind> {
    platform
        .file_state(path)
        .ok()
        .flatten()
        .map(|state| state.kind)
}

fn resolved(platform: &dyn Platform, path: &Path) -> PathBuf {
    let mut kept = PathBuf::new();
    for component in path.components() {
        match component {
            Component::ParentDir => {
                kept.pop();
            }
            Component::CurDir => {}
            Component::Prefix(_) | Component::RootDir | Component::Normal(_) => {
                kept.push(component)
            }
        }
    }
    let mut ancestor = kept.as_path();
    let mut rest = Vec::new();
    loop {
        if let Ok(Some(real)) = platform.real_path(ancestor) {
            return rest
                .iter()
                .rev()
                .fold(real, |path: PathBuf, part| path.join(part));
        }
        match (ancestor.parent(), ancestor.file_name()) {
            (Some(parent), Some(name)) => {
                rest.push(name.to_owned());
                ancestor = parent;
            }
            _ => return kept,
        }
    }
}

fn clip(text: &str, most: usize) -> String {
    if text.chars().count() > most {
        let kept: String = text.chars().take(most - 3).collect();
        format!("{kept}...")
    } else {
        text.to_owned()
    }
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::OweRefused(why))
}
