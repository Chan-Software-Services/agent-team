use std::collections::{BTreeMap, HashMap};

use jiff::Timestamp;
use jiff::civil::Date;
use team_model::effect::EffectKind;
use team_model::event::{
    EffectSettled, EffectSettledOutcome, Event, EventKind, ItemClosed, ItemClosedReason,
    ItemOpened, ItemSurfaced, ItemSurfacedPlace,
};
use team_model::ids::{DoorRef, ItemId, ItemKind};
use team_model::lease::Time;
use team_model::zone::Shown;

use crate::door_act;

pub const LIMIT: usize = 2000;
pub const POST_GONE: &str = "the day's post is gone, so the day has no thread";
pub const RETRY_SECONDS: i64 = 3600;
pub const ASK_AT: i64 = 4;

pub const POST_KEY: &str = "day-post";
pub const THREAD_KEY: &str = "day-thread";
pub const ARCHIVE_KEY: &str = "day-archive";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    Open,
    Done,
    Dropped,
    Superseded,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Todo {
    pub id: ItemId,
    pub text: String,
    pub since: String,
    pub closed: Option<Time>,
    pub reminded: bool,
    pub state: State,
    closed_on: Option<String>,
    next: Option<usize>,
    dated: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Given {
    item: ItemId,
    day: String,
    number: u64,
    at: Time,
    message: Option<DoorRef>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Step {
    done: Option<Time>,
    failed: Option<(Time, String)>,
    pending: bool,
}

impl Step {
    #[must_use]
    pub fn done(&self) -> bool {
        self.done.is_some()
    }

    #[must_use]
    pub fn gone(&self) -> bool {
        self.done.is_none()
            && self
                .failed
                .as_ref()
                .is_some_and(|(_, detail)| detail == POST_GONE)
    }

    fn settled(&mut self, at: Time, outcome: EffectSettledOutcome, detail: Option<&String>) {
        self.pending = false;
        match outcome {
            EffectSettledOutcome::Done => {
                self.done.get_or_insert(at);
            }
            EffectSettledOutcome::Failed => {
                self.failed = Some((at, detail.cloned().unwrap_or_default()));
            }
        }
    }

    fn reason(&self) -> String {
        match &self.failed {
            Some((_, detail)) if !detail.is_empty() => detail.clone(),
            Some(_) => "it failed".to_owned(),
            None if self.pending => "it is in flight".to_owned(),
            None => "it is not tried yet".to_owned(),
        }
    }

    fn retryable(&self, now: Time) -> bool {
        !self.done()
            && !self.pending
            && self.failed.as_ref().is_none_or(|(at, why)| {
                why == door_act::OPEN_INTERRUPTED || now.seconds() - at.seconds() >= RETRY_SECONDS
            })
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Day {
    pub post: Step,
    pub thread: Step,
    pub archive: Step,
    message: Option<DoorRef>,
}

impl Day {
    #[must_use]
    pub fn thread(&self) -> Option<DoorRef> {
        if self.thread.done() {
            self.message.clone()
        } else {
            None
        }
    }

    #[must_use]
    pub fn message(&self) -> Option<&DoorRef> {
        self.message.as_ref()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    pub item: ItemId,
    pub number: u64,
    pub text: String,
    pub count: i64,
    pub asked: bool,
    pub asking: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Archive {
    pub day: String,
    pub thread: DoorRef,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Head {
    pub day: String,
    pub text: String,
    pub rows: Vec<Row>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Open {
    pub day: String,
    pub from: Option<DoorRef>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Plan {
    pub today: String,
    pub archives: Vec<Archive>,
    pub head: Option<Head>,
    pub open: Option<Open>,
}

impl Plan {
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.archives.is_empty() && self.head.is_none() && self.open.is_none()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Listing {
    pub day: String,
    pub rows: Vec<Row>,
    pub done: Vec<String>,
    pub thread: Option<DoorRef>,
    pub thread_gone: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unsettled {
    pub step: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Resolved {
    pub item: ItemId,
    pub text: String,
    pub day: String,
    pub number: u64,
}

#[derive(Debug, Clone, Default)]
pub struct Todos {
    held: Vec<Todo>,
    index: HashMap<ItemId, usize>,
    given: Vec<Given>,
    days: BTreeMap<String, Day>,
    pending_prev: Option<usize>,
}

impl Todos {
    #[must_use]
    pub fn new() -> Todos {
        Todos::default()
    }

    pub fn apply(&mut self, event: &Event) {
        let at = Time::parse(event.ts.as_str()).unwrap_or(Time::from_seconds(0));
        if let EventKind::ItemOpened(opened) = &event.kind {
            self.opened(opened, at);
        } else if let EventKind::ItemSurfaced(surfaced) = &event.kind {
            self.surfaced(surfaced, at);
        } else if let EventKind::ItemReminded(reminded) = &event.kind {
            if let Some(todo) = self.todo_mut(&reminded.item) {
                todo.reminded = true;
            }
        } else if let EventKind::ItemClosed(closed) = &event.kind {
            self.closed(closed, at);
        } else if let EventKind::EffectClaimed(claimed) = &event.kind {
            if let Some(step) = self.step(&claimed.effect, &claimed.key) {
                step.pending = true;
            }
        } else if let EventKind::EffectSettled(settled) = &event.kind {
            self.settled(settled, at);
        }
    }

    fn surfaced(&mut self, surfaced: &ItemSurfaced, at: Time) {
        if surfaced.item.kind() == ItemKind::Todo
            && surfaced.place == ItemSurfacedPlace::Assistant
            && let Some(number) = surfaced.number.as_ref().and_then(|n| n.as_u64())
        {
            let day = surfaced
                .messages
                .first()
                .and_then(|first| {
                    self.days
                        .iter()
                        .find(|(_, day)| day.message.as_ref() == Some(first))
                        .map(|(date, _)| date.clone())
                })
                .or_else(|| self.list_day().map(str::to_owned))
                .unwrap_or_else(|| date_of(at));
            self.given.push(Given {
                item: surfaced.item.clone(),
                day,
                number,
                at,
                message: surfaced.messages.first().cloned(),
            });
        }
    }

    fn closed(&mut self, closed: &ItemClosed, when: Time) {
        let Some(at) = self.index.get(&closed.item).copied() else {
            return;
        };
        let state = match closed.reason {
            ItemClosedReason::Dropped => State::Dropped,
            ItemClosedReason::Superseded => State::Superseded,
            ItemClosedReason::Answered
            | ItemClosedReason::Settled
            | ItemClosedReason::Done
            | ItemClosedReason::Ended
            | ItemClosedReason::Expired => State::Done,
        };
        let closed_on = self.list_day().map(str::to_owned);
        if let Some(todo) = self.held.get_mut(at) {
            todo.state = state;
            todo.closed = Some(when);
            todo.closed_on = closed_on;
        }
        self.pending_prev = (state == State::Superseded).then_some(at);
    }

    fn settled(&mut self, settled: &EffectSettled, at: Time) {
        let Some((which, date)) = which(&settled.effect, &settled.key) else {
            return;
        };
        let message = settled
            .messages
            .as_ref()
            .and_then(|messages| messages.first());
        let day = self.days.entry(date.to_owned()).or_default();
        let step = match which {
            Which::Post => &mut day.post,
            Which::Thread => &mut day.thread,
            Which::Archive => &mut day.archive,
        };
        step.settled(at, settled.outcome, settled.detail.as_ref());
        if which == Which::Post
            && settled.outcome == EffectSettledOutcome::Done
            && day.message.is_none()
        {
            day.message = message.cloned();
        }
    }

    fn opened(&mut self, opened: &ItemOpened, at: Time) {
        let previous = self.pending_prev.take();
        if opened.item.kind() != ItemKind::Todo || self.index.contains_key(&opened.item) {
            return;
        }
        let since = opened.since.clone().unwrap_or_else(|| date_of(at));
        let prev = previous.filter(|prev| {
            self.held
                .get(*prev)
                .is_some_and(|todo| todo.text == opened.text)
        });
        let dated = prev.is_some() && since.as_str() > self.list_day().unwrap_or_default();
        let at_index = self.held.len();
        if let Some(prev) = prev
            && let Some(todo) = self.held.get_mut(prev)
        {
            todo.next = Some(at_index);
        }
        self.index.insert(opened.item.clone(), at_index);
        self.held.push(Todo {
            id: opened.item.clone(),
            text: opened.text.clone(),
            since,
            closed: None,
            reminded: false,
            state: State::Open,
            closed_on: None,
            next: None,
            dated,
        });
    }

    fn todo_mut(&mut self, id: &ItemId) -> Option<&mut Todo> {
        let at = self.index.get(id).copied()?;
        self.held.get_mut(at)
    }

    fn step(&mut self, effect: &str, key: &str) -> Option<&mut Step> {
        let (which, date) = which(effect, key)?;
        let day = self.days.entry(date.to_owned()).or_default();
        Some(match which {
            Which::Post => &mut day.post,
            Which::Thread => &mut day.thread,
            Which::Archive => &mut day.archive,
        })
    }

    #[must_use]
    pub fn get(&self, id: &ItemId) -> Option<&Todo> {
        self.index.get(id).and_then(|at| self.held.get(*at))
    }

    #[must_use]
    pub fn day(&self, date: &str) -> Option<&Day> {
        self.days.get(date)
    }

    #[must_use]
    pub fn list_day(&self) -> Option<&str> {
        self.days
            .iter()
            .rev()
            .find(|(_, day)| day.post.done())
            .map(|(date, _)| date.as_str())
    }

    #[must_use]
    pub fn today(&self, now: Time, zone: &Shown) -> String {
        let shown = zone_day(now, zone);
        match self.list_day() {
            Some(list) if list > shown.as_str() => list.to_owned(),
            _ => shown,
        }
    }

    #[must_use]
    pub fn next_number(&self, day: &str) -> u64 {
        self.given
            .iter()
            .filter(|given| given.day == day)
            .map(|given| given.number)
            .max()
            .unwrap_or(0)
            + 1
    }

    #[must_use]
    pub fn number_on(&self, item: &ItemId, day: &str) -> Option<u64> {
        self.given
            .iter()
            .rfind(|given| given.day == day && &given.item == item)
            .map(|given| given.number)
    }

    #[must_use]
    pub fn message_on(&self, item: &ItemId, day: &str) -> Option<&DoorRef> {
        self.given
            .iter()
            .rfind(|given| given.day == day && &given.item == item)
            .and_then(|given| given.message.as_ref())
    }

    pub fn resolve(&self, number: u64, sent: Option<Time>) -> Result<Resolved, String> {
        let day = match sent {
            None => self.list_day(),
            Some(sent) => self
                .days
                .iter()
                .rev()
                .find(|(_, day)| day.post.done.is_some_and(|posted| posted <= sent))
                .map(|(date, _)| date.as_str()),
        }
        .ok_or_else(|| "there is no day list yet".to_owned())?;
        let label = label(day);
        let mut on_day = self
            .given
            .iter()
            .filter(|given| given.day == day && given.number == number);
        let has = sent.map_or_else(
            || on_day.clone().next().is_some(),
            |sent| on_day.clone().any(|given| given.at <= sent),
        );
        if !has {
            return Err(format!("{label}'s list has no {number}"));
        }
        let holder = on_day
            .next_back()
            .and_then(|given| self.get(&given.item))
            .ok_or_else(|| format!("{label}'s list has no {number}"))?;
        let refusal = |what: &str| {
            format!(
                "{number} on {label}'s list, \"{}\", is already {what}",
                holder.text
            )
        };
        let kept = self
            .later(holder)
            .take_while(|later| !later.dated)
            .last()
            .unwrap_or(holder);
        if let Some(put_off) = self.later(kept).filter(|later| later.dated).last() {
            return Err(refusal(&format!("put off to {}", put_off.since)));
        }
        match kept.state {
            State::Open => Ok(Resolved {
                item: kept.id.clone(),
                text: kept.text.clone(),
                day: day.to_owned(),
                number,
            }),
            State::Done | State::Superseded => Err(refusal("done")),
            State::Dropped => Err(refusal("dropped")),
        }
    }

    fn later<'held>(&'held self, todo: &'held Todo) -> impl Iterator<Item = &'held Todo> {
        std::iter::successors(Some(todo), |todo| {
            todo.next.and_then(|next| self.held.get(next))
        })
        .skip(1)
    }

    #[must_use]
    pub fn listing(&self, now: Time, zone: &Shown) -> Listing {
        let day = self.today(now, zone);
        let posted = self.days.get(&day).is_some_and(|day| day.post.done());
        let rows = if posted {
            self.posted_rows(&day)
        } else {
            self.rows(&day)
        };
        let done = self
            .held
            .iter()
            .filter(|todo| {
                todo.state == State::Done
                    && todo.closed.is_some_and(|closed| {
                        let shown = zone_day(closed, zone);
                        todo.closed_on.as_ref().max(Some(&shown)) == Some(&day)
                    })
            })
            .map(|todo| todo.text.clone())
            .collect();
        Listing {
            thread: self.days.get(&day).and_then(Day::thread),
            thread_gone: self.days.get(&day).is_some_and(|day| day.thread.gone()),
            day,
            rows,
            done,
        }
    }

    #[must_use]
    pub fn unsettled(&self, now: Time, zone: &Shown) -> Vec<Unsettled> {
        let today = self.today(now, zone);
        let mut steps = Vec::new();
        for (date, day) in &self.days {
            if date.as_str() < today.as_str() && day.thread.done() && !day.archive.done() {
                steps.push(Unsettled {
                    step: format!("archive {date}"),
                    reason: day.archive.reason(),
                });
            }
        }
        let none = Day::default();
        let day = self.days.get(&today).unwrap_or(&none);
        let carries = !self.rows(&today).is_empty();
        if !day.post.done() && (carries || day.post.pending) {
            steps.push(Unsettled {
                step: format!("post {today}"),
                reason: day.post.reason(),
            });
        }
        if (day.post.done() || carries) && !day.thread.done() && !day.thread.gone() {
            steps.push(Unsettled {
                step: format!("thread {today}"),
                reason: day.thread.reason(),
            });
        }
        steps
    }

    fn posted_rows(&self, day: &str) -> Vec<Row> {
        let mut numbers: Vec<u64> = self
            .given
            .iter()
            .filter(|given| given.day == day)
            .map(|given| given.number)
            .collect();
        numbers.sort_unstable();
        numbers.dedup();
        numbers
            .into_iter()
            .filter_map(|number| {
                let given = self
                    .given
                    .iter()
                    .rfind(|given| given.day == day && given.number == number)?;
                let todo = self.get(&given.item)?;
                (todo.state == State::Open && todo.since.as_str() <= day).then(|| {
                    let count = days(&todo.since, day) + 1;
                    Row {
                        item: todo.id.clone(),
                        number,
                        text: todo.text.clone(),
                        count,
                        asked: todo.reminded,
                        asking: count >= ASK_AT && !todo.reminded,
                    }
                })
            })
            .collect()
    }

    #[must_use]
    pub fn plan(&self, now: Time, zone: &Shown) -> Plan {
        let today = self.today(now, zone);
        let mut plan = Plan {
            today: today.clone(),
            ..Plan::default()
        };
        for (date, day) in &self.days {
            if date.as_str() < today.as_str()
                && let Some(thread) = day.thread()
                && day.archive.retryable(now)
            {
                plan.archives.push(Archive {
                    day: date.clone(),
                    thread,
                });
            }
        }
        let day = self.days.get(&today);
        let posted = day.is_some_and(|day| day.post.done());
        let posting = day.is_some_and(|day| day.post.pending);
        if !posted && !posting {
            let rows = self.rows(&today);
            if !rows.is_empty() {
                plan.head = Some(Head {
                    day: today.clone(),
                    text: head_text(&today, &rows),
                    rows,
                });
            }
        }
        if (posted || plan.head.is_some())
            && day.is_none_or(|day| !day.thread.gone() && day.thread.retryable(now))
        {
            plan.open = Some(Open {
                day: today,
                from: day.and_then(|day| day.message.clone()),
            });
        }
        plan
    }

    fn rows(&self, today: &str) -> Vec<Row> {
        let came: Vec<usize> = (0..self.held.len())
            .filter(|at| {
                self.held
                    .get(*at)
                    .is_some_and(|todo| todo.state == State::Open && todo.since.as_str() <= today)
            })
            .collect();
        let mut order: Vec<usize> = Vec::new();
        if let Some(previous) = self.list_day().filter(|list| *list < today) {
            let mut numbers: Vec<u64> = self
                .given
                .iter()
                .filter(|given| given.day == previous)
                .map(|given| given.number)
                .collect();
            numbers.sort_unstable();
            numbers.dedup();
            for number in numbers {
                let holder = self
                    .given
                    .iter()
                    .rfind(|given| given.day == previous && given.number == number)
                    .and_then(|given| self.index.get(&given.item).copied());
                if let Some(at) = holder
                    && came.contains(&at)
                    && !order.contains(&at)
                {
                    order.push(at);
                }
            }
        }
        for dated in [true, false] {
            for at in &came {
                if !order.contains(at) && self.held.get(*at).is_some_and(|todo| todo.dated == dated)
                {
                    order.push(*at);
                }
            }
        }
        order
            .iter()
            .zip(1_u64..)
            .filter_map(|(at, number)| {
                let todo = self.held.get(*at)?;
                let count = days(&todo.since, today) + 1;
                Some(Row {
                    item: todo.id.clone(),
                    number,
                    text: todo.text.clone(),
                    count,
                    asked: todo.reminded,
                    asking: count >= ASK_AT && !todo.reminded,
                })
            })
            .collect()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Which {
    Post,
    Thread,
    Archive,
}

fn which<'key>(effect: &str, key: &'key str) -> Option<(Which, &'key str)> {
    let (prefix, date) = key.split_once('/')?;
    date.parse::<Date>().ok()?;
    let kind = EffectKind::from_word(effect)?;
    match (prefix, kind) {
        (POST_KEY, EffectKind::DoorPost) => Some((Which::Post, date)),
        (THREAD_KEY, EffectKind::ConversationOpen) => Some((Which::Thread, date)),
        (ARCHIVE_KEY, EffectKind::ConversationArchive) => Some((Which::Archive, date)),
        _ => None,
    }
}

fn zone_day(at: Time, zone: &Shown) -> String {
    Timestamp::from_second(at.seconds()).map_or_else(|_| date_of(at), |stamp| zone.day(stamp))
}

fn date_of(at: Time) -> String {
    at.iso().chars().take(10).collect()
}

fn days(from: &str, to: &str) -> i64 {
    match (from.parse::<Date>(), to.parse::<Date>()) {
        (Ok(from), Ok(to)) => to.since(from).map_or(0, |span| i64::from(span.get_days())),
        _ => 0,
    }
}

#[must_use]
pub fn label(date: &str) -> String {
    date.parse::<Date>().map_or_else(
        |_| date.to_owned(),
        |date| date.strftime("%a %Y-%m-%d").to_string(),
    )
}

#[must_use]
pub fn row_line(row: &Row) -> String {
    line(row.number, &row.text, row.count, row.asked)
}

#[must_use]
pub fn line(number: u64, text: &str, count: i64, asked: bool) -> String {
    let asked = if asked { ", asked" } else { "" };
    format!("{number}. {text} (day {count}{asked})")
}

#[must_use]
pub fn head_text(day: &str, rows: &[Row]) -> String {
    let header = format!("**Day: {}**", label(day));
    let named: Vec<String> = rows
        .iter()
        .filter(|row| row.asking)
        .map(|row| row.number.to_string())
        .collect();
    let question = (!named.is_empty()).then(|| {
        format!(
            "-# Open 3 days: {}. Keep, drop or a date?",
            named.join(", ")
        )
    });
    let others: Vec<u64> = rows
        .iter()
        .filter(|row| !row.asking)
        .map(|row| row.number)
        .collect();
    let compose = |kept: usize| -> String {
        let shown: Vec<u64> = others.iter().copied().take(kept).collect();
        let mut lines = vec![header.clone()];
        lines.extend(
            rows.iter()
                .filter(|row| row.asking || shown.contains(&row.number))
                .map(row_line),
        );
        if kept < others.len() {
            lines.push(format!("- and {} more", others.len() - kept));
        }
        lines.extend(question.clone());
        lines.join("\n")
    };
    (0..=others.len())
        .rev()
        .map(compose)
        .find(|text| text.chars().count() <= LIMIT)
        .unwrap_or_else(|| compose(0))
}
