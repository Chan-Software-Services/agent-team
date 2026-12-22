use std::sync::Arc;

use jiff::ToSpan;
use jiff::civil::Date;
use serde_json::{Map, Value, json};
use team_api::wire::{
    DayAddRequest, DayAnswer, DayDateRequest, DayNumberRequest, DayTodo, DayUnsettled,
    ReadWordAnswer, ReadWordRequest,
};
use team_clock::{Timestamp, zone};
use team_core::items::todos::{Resolved, Todos};
use team_core::items::{self, Act};
use team_core::sessions::{ASSISTANT, COORDINATOR};
use team_model::contract::ACT_KEY_FIELD;
use team_model::error::{Error, ItemReason, TeamdReason, WordReason};
use team_model::ids::{ActKey, DoorRef, ItemId, TaskId};
use team_model::lease::Time;
use team_model::zone::Shown;
use tokio::sync::{Mutex, oneshot};

use crate::api::{Job, Shared};
use crate::{day_roll, inbox_post, post_sender, posts, words};

const DOES: &str = "keeps no day list";
const READ_KIND: &str = "assistant";
const WORD_AGE_SECONDS: i64 = 24 * 60 * 60;
const TEXT_LONGEST: usize = 200;
const ITEM_LARGEST: u64 = 10;

pub(crate) static DAY: Mutex<()> = Mutex::const_new(());

#[derive(Clone, Copy, PartialEq, Eq)]
enum Caller {
    Daniel,
    Assistant,
    Coordinator,
}

enum Change {
    Add { text: String, item: u64 },
    Done { n: u64 },
    Keep { n: u64 },
    Drop { n: u64 },
    Date { n: u64, date: String },
}

impl Change {
    fn verb(&self) -> &'static str {
        match self {
            Change::Add { .. } => "add",
            Change::Done { .. } => "done",
            Change::Keep { .. } => "keep",
            Change::Drop { .. } => "drop",
            Change::Date { .. } => "date",
        }
    }

    fn args(&self) -> Value {
        match self {
            Change::Add { item, .. } => json!({"item": item}),
            Change::Done { n } | Change::Keep { n } | Change::Drop { n } => json!({"n": n}),
            Change::Date { n, date } => json!({"n": n, "date": date}),
        }
    }
}

struct Sent {
    message: String,
    created: Time,
    link: String,
}

pub async fn list(shared: Arc<Shared>, pid: Option<u32>) -> Result<DayAnswer, Error> {
    caller(&shared, pid).await?;
    posts::lease_refusal(&shared, DOES).await?;
    let _day = DAY.lock().await;
    let zone = zone_of(&shared).await?;
    let now = now(&shared);
    day_roll::roll(&shared, now, &zone).await?;
    let todos = read_todos(&shared).await?;
    Ok(answer(None, &todos, now, &zone))
}

pub async fn add(
    shared: Arc<Shared>,
    pid: Option<u32>,
    request: DayAddRequest,
) -> Result<DayAnswer, Error> {
    let text = text(&request.text)?;
    let item = request.item.unwrap_or(1);
    if !(1..=ITEM_LARGEST).contains(&item) {
        return Err(refused(&format!(
            "--item is 1 to {ITEM_LARGEST}, the place of the item in Daniel's message, not {item}"
        )));
    }
    run(shared, pid, request.from, Change::Add { text, item }).await
}

pub async fn done(
    shared: Arc<Shared>,
    pid: Option<u32>,
    request: DayNumberRequest,
) -> Result<DayAnswer, Error> {
    run(shared, pid, request.from, Change::Done { n: request.n }).await
}

pub async fn keep(
    shared: Arc<Shared>,
    pid: Option<u32>,
    request: DayNumberRequest,
) -> Result<DayAnswer, Error> {
    run(shared, pid, request.from, Change::Keep { n: request.n }).await
}

pub async fn drop(
    shared: Arc<Shared>,
    pid: Option<u32>,
    request: DayNumberRequest,
) -> Result<DayAnswer, Error> {
    run(shared, pid, request.from, Change::Drop { n: request.n }).await
}

pub async fn date(
    shared: Arc<Shared>,
    pid: Option<u32>,
    request: DayDateRequest,
) -> Result<DayAnswer, Error> {
    date_of(&request.date)?;
    run(
        shared,
        pid,
        request.from,
        Change::Date {
            n: request.n,
            date: request.date,
        },
    )
    .await
}

async fn run(
    shared: Arc<Shared>,
    pid: Option<u32>,
    from: Option<String>,
    change: Change,
) -> Result<DayAnswer, Error> {
    let caller = caller(&shared, pid).await?;
    match caller {
        Caller::Coordinator => {
            return Err(refused(
                "a coordinator session keeps no change of Daniel's day list: Daniel's word changes it, through the assistant, or Daniel at their own command line",
            ));
        }
        Caller::Assistant if from.is_none() => {
            return Err(refused(
                "the assistant changes Daniel's day list only on Daniel's own message: pass --from <the message's id>",
            ));
        }
        Caller::Assistant | Caller::Daniel => {}
    }
    posts::lease_refusal(&shared, DOES).await?;
    let sent = match (caller, from) {
        (Caller::Assistant, Some(message)) => Some(word(&shared, &message).await?),
        _ => None,
    };
    let _day = DAY.lock().await;
    let zone = zone_of(&shared).await?;
    let now = now(&shared);
    let unposted = day_roll::roll(&shared, now, &zone).await?;
    let todos = read_todos(&shared).await?;
    let today = todos.today(now, &zone);
    within(&change, &today)?;
    let key = sent.as_ref().map(|sent| key(sent, &change)).transpose()?;
    if let Some(key) = &key
        && let Some(did) = logged(&shared, &todos, key, &change, &today).await?
    {
        if let (Some(why), Change::Add { text, .. }) = (&unposted, &change) {
            return Err(added_unposted(text, why));
        }
        return Ok(answer(Some(did), &todos, now, &zone));
    }
    if let Some(why) = unposted {
        return Err(Error::from(ItemReason::DayNotPosted(format!(
            "today's list could not be posted: {why}; nothing was changed, try again"
        ))));
    }
    let at = shared.clock.now();
    let ts = stamp(&shared);
    let lines = Lines {
        at,
        now: &ts,
        todos: &todos,
        today: &today,
        sent: sent.as_ref(),
        key: key.as_ref().map(ActKey::as_str),
    };
    let (events, did) = lines.build(&change)?;
    posts::append_all(&shared, events, key.as_ref().map(ActKey::as_str)).await?;
    let mut todos = read_todos(&shared).await?;
    if let Change::Add { text, .. } = &change
        && todos.list_day() != Some(today.as_str())
    {
        if let Some(why) = day_roll::roll(&shared, now, &zone).await? {
            return Err(added_unposted(text, &why));
        }
        todos = read_todos(&shared).await?;
    }
    let did = did.numbered(&todos, &today);
    Ok(answer(Some(did), &todos, now, &zone))
}

fn added_unposted(text: &str, why: &str) -> Error {
    Error::from(ItemReason::DayNotPosted(format!(
        "added \"{text}\", but the day's list could not be posted: {why}; the next beat posts it"
    )))
}

struct Lines<'a> {
    at: Timestamp,
    now: &'a str,
    todos: &'a Todos,
    today: &'a str,
    sent: Option<&'a Sent>,
    key: Option<&'a str>,
}

struct Did {
    verb: &'static str,
    text: String,
    item: Option<ItemId>,
    number: Option<u64>,
    date: Option<String>,
}

impl Did {
    fn numbered(mut self, todos: &Todos, today: &str) -> String {
        if let Some(item) = &self.item {
            self.number = todos.number_on(item, today).or(self.number);
        }
        self.line()
    }

    fn line(&self) -> String {
        let named = match self.number {
            Some(number) => format!("{number}. {}", self.text),
            None => self.text.clone(),
        };
        match (self.verb, &self.date) {
            ("date", Some(date)) => format!("put off {named} to {date}"),
            ("add", _) => format!("added {named}"),
            ("done", _) => format!("done {named}"),
            ("keep", _) => format!("kept {named}"),
            ("drop", _) => format!("dropped {named}"),
            (other, _) => format!("{other} {named}"),
        }
    }
}

impl Lines<'_> {
    fn build(&self, change: &Change) -> Result<(Vec<String>, Did), Error> {
        match change {
            Change::Add { text, .. } => self.add(text),
            Change::Done { n } => self.close(*n, "done", "done"),
            Change::Drop { n } => self.close(*n, "dropped", "drop"),
            Change::Keep { n } => self.again(*n, self.today, "keep"),
            Change::Date { n, date } => self.again(*n, date, "date"),
        }
    }

    fn add(&self, text: &str) -> Result<(Vec<String>, Did), Error> {
        let item = self.fresh()?;
        let ts = self.now.to_owned();
        let mut events = vec![self.opened(&ts, &item, text, self.today, true)];
        let mut number = None;
        if self.todos.list_day() == Some(self.today) {
            let given = self.todos.next_number(self.today);
            let message = match self.sent {
                Some(sent) => DoorRef::discord(&sent.message).ok(),
                None => self
                    .todos
                    .day(self.today)
                    .and_then(|day| day.message().cloned()),
            };
            if let Some(message) = message {
                events.push(surfaced(&ts, &item, given, &message));
                number = Some(given);
            }
        }
        Ok((
            events,
            Did {
                verb: "add",
                text: text.to_owned(),
                item: Some(item),
                number,
                date: None,
            },
        ))
    }

    fn close(&self, n: u64, reason: &str, verb: &'static str) -> Result<(Vec<String>, Did), Error> {
        let resolved = self.resolve(n)?;
        let ts = self.now.to_owned();
        let events = vec![self.closed(&ts, &resolved.item, reason, true)];
        Ok((
            events,
            Did {
                verb,
                text: resolved.text,
                item: None,
                number: Some(resolved.number),
                date: None,
            },
        ))
    }

    fn again(&self, n: u64, since: &str, verb: &'static str) -> Result<(Vec<String>, Did), Error> {
        let resolved = self.resolve(n)?;
        let item = self.fresh()?;
        let ts = self.now.to_owned();
        let mut events = vec![
            self.closed(&ts, &resolved.item, "superseded", true),
            self.opened(&ts, &item, &resolved.text, since, false),
        ];
        let mut number = None;
        if verb == "keep"
            && let Some(held) = self.todos.number_on(&resolved.item, self.today)
            && let Some(message) = self
                .todos
                .day(self.today)
                .and_then(|day| day.message().cloned())
        {
            events.push(surfaced(&ts, &item, held, &message));
            number = Some(held);
        }
        Ok((
            events,
            Did {
                verb,
                text: resolved.text,
                item: Some(item),
                number: number.or(Some(resolved.number)),
                date: (verb == "date").then(|| since.to_owned()),
            },
        ))
    }

    fn resolve(&self, n: u64) -> Result<Resolved, Error> {
        self.todos
            .resolve(n, self.sent.map(|sent| sent.created))
            .map_err(|why| refused(&why))
    }

    fn fresh(&self) -> Result<ItemId, Error> {
        let stamp = self.at.strftime("%Y%m%dT%H%M%SZ").to_string();
        let hex = posts::random_hex()?;
        ItemId::new(format!("todo/{stamp}-{}", hex.get(..6).unwrap_or(&hex)))
    }

    fn opened(&self, ts: &str, item: &ItemId, text: &str, since: &str, keyed: bool) -> String {
        let mut line = Map::new();
        line.insert("ts".to_owned(), json!(ts));
        line.insert("task".to_owned(), json!("team"));
        line.insert("event".to_owned(), json!("item-opened"));
        line.insert("item".to_owned(), json!(item.as_str()));
        line.insert("kind".to_owned(), json!("todo"));
        line.insert("owes".to_owned(), json!("daniel"));
        line.insert("waits".to_owned(), json!("daniel"));
        line.insert("text".to_owned(), json!(text));
        if let Some(sent) = self.sent {
            line.insert("where".to_owned(), json!(sent.link));
        }
        line.insert("since".to_owned(), json!(since));
        if keyed && let Some(key) = self.key {
            line.insert(ACT_KEY_FIELD.0.to_owned(), json!(key));
        }
        Value::Object(line).to_string()
    }

    fn closed(&self, ts: &str, item: &ItemId, reason: &str, keyed: bool) -> String {
        let mut line = Map::new();
        line.insert("ts".to_owned(), json!(ts));
        line.insert("task".to_owned(), json!("team"));
        line.insert("event".to_owned(), json!("item-closed"));
        line.insert("item".to_owned(), json!(item.as_str()));
        line.insert("reason".to_owned(), json!(reason));
        if keyed && let Some(key) = self.key {
            line.insert(ACT_KEY_FIELD.0.to_owned(), json!(key));
        }
        Value::Object(line).to_string()
    }
}

pub(crate) fn surfaced(ts: &str, item: &ItemId, number: u64, message: &DoorRef) -> String {
    json!({
        "ts": ts, "task": "team", "event": "item-surfaced", "item": item.as_str(),
        "place": "assistant", "messages": [{"door": "discord", "id": message.id()}],
        "number": number
    })
    .to_string()
}

async fn logged(
    shared: &Arc<Shared>,
    todos: &Todos,
    key: &ActKey,
    change: &Change,
    today: &str,
) -> Result<Option<String>, Error> {
    let events = crate::asks::events_of(shared, &TaskId::team()).await?;
    let word = key
        .as_str()
        .rsplit_once('/')
        .and_then(|(rest, _)| rest.rsplit_once('/'))
        .map_or(key.as_str(), |(word, _)| word)
        .to_owned();
    let logged = match items::act(&events, key.as_str(), &word) {
        None => return Ok(None),
        Some(Act::Voided) => return Err(Error::from(WordReason::WordVoidedAlready(word))),
        Some(Act::Logged { event, .. }) => event,
    };
    let Some(item) = logged
        .get("item")
        .and_then(Value::as_str)
        .and_then(|item| ItemId::new(item).ok())
    else {
        return Ok(None);
    };
    let Some(first) = todos.get(&item) else {
        return Ok(None);
    };
    let kept = follow(todos, &events, &item, change);
    let (text, number) = match &kept {
        Some((later, text)) => (text.clone(), todos.number_on(later, today)),
        None => (first.text.clone(), todos.number_on(&item, today)),
    };
    let (number, date) = match change {
        Change::Date { n, date } => (number.or(Some(*n)), Some(date.clone())),
        Change::Keep { n } => (number.or(Some(*n)), None),
        Change::Add { .. } | Change::Done { .. } | Change::Drop { .. } => (number, None),
    };
    Ok(Some(
        Did {
            verb: change.verb(),
            text,
            item: None,
            number,
            date,
        }
        .line(),
    ))
}

fn follow(
    todos: &Todos,
    events: &[Value],
    item: &ItemId,
    change: &Change,
) -> Option<(ItemId, String)> {
    if !matches!(change, Change::Keep { .. } | Change::Date { .. }) {
        return None;
    }
    let closed = events.iter().position(|event| {
        event.get("event").and_then(Value::as_str) == Some("item-closed")
            && event.get("item").and_then(Value::as_str) == Some(item.as_str())
    })?;
    let stamp = events.get(closed)?.get("ts")?;
    let opened = events.get(closed + 1..)?.iter().find(|event| {
        event.get("event").and_then(Value::as_str) == Some("item-opened")
            && event.get("ts") == Some(stamp)
    })?;
    let later = ItemId::new(opened.get("item")?.as_str()?).ok()?;
    let text = todos.get(&later)?.text.clone();
    Some((later, text))
}

fn key(sent: &Sent, change: &Change) -> Result<ActKey, Error> {
    let message = DoorRef::discord(&sent.message)?;
    Ok(ActKey::day(&message, change.verb(), &change.args()))
}

async fn caller(shared: &Arc<Shared>, pid: Option<u32>) -> Result<Caller, Error> {
    let Some(pid) = pid else {
        return Err(refused(
            "teamd cannot tell who calls: the socket names no process",
        ));
    };
    match post_sender::named_under(shared, pid).await? {
        None => Ok(Caller::Daniel),
        Some(name) if name == ASSISTANT => Ok(Caller::Assistant),
        Some(name) if name == COORDINATOR => Ok(Caller::Coordinator),
        Some(name) => Err(refused(&format!(
            "a {name} session keeps no day list: that is the coordinator's; send it your message"
        ))),
    }
}

async fn word(shared: &Arc<Shared>, message: &str) -> Result<Sent, Error> {
    let now = shared.clock.now();
    let since = Timestamp::from_second(now.as_second() - WORD_AGE_SECONDS)
        .map_err(|error| refused(&format!("cannot work out 24 hours back: {error}")))?;
    let read: ReadWordAnswer = words::read(
        Arc::clone(shared),
        ReadWordRequest {
            message: message.to_owned(),
            kind: READ_KIND.to_owned(),
            task: None,
            places: Vec::new(),
            since: Some(format!("{since:.0}")),
        },
    )
    .await?;
    let created = Time::parse(&read.message.created).ok_or_else(|| {
        refused(&format!(
            "message {message} gives no sending time, so its list cannot be read"
        ))
    })?;
    let guild = inbox_post::guild(shared, Some(&read.channel));
    Ok(Sent {
        message: message.to_owned(),
        created,
        link: inbox_post::link(guild.as_deref(), Some(&read.channel), ASSISTANT, message),
    })
}

fn text(given: &str) -> Result<String, Error> {
    let text = given.trim();
    if text.is_empty() {
        return Err(refused(
            "the text is empty: a to-do is 1 to 200 characters on one line",
        ));
    }
    if text.contains(['\n', '\r']) {
        return Err(refused(
            "the text is more than one line: a to-do is 1 to 200 characters on one line",
        ));
    }
    let length = text.chars().count();
    if length > TEXT_LONGEST {
        return Err(refused(&format!(
            "the text is {length} characters: a to-do is 1 to {TEXT_LONGEST} characters on one line"
        )));
    }
    Ok(text.to_owned())
}

fn date_of(given: &str) -> Result<Date, Error> {
    given.parse::<Date>().map_err(|_| {
        refused(&format!(
            "{given:?} is not a date: write it YYYY-MM-DD, after today and at most a year away"
        ))
    })
}

fn within(change: &Change, today: &str) -> Result<(), Error> {
    let Change::Date { date, .. } = change else {
        return Ok(());
    };
    let (date, today) = (date_of(date)?, date_of(today)?);
    if date <= today {
        return Err(refused(&format!(
            "{date} is not after today, {today}: a date puts a to-do off to a later day"
        )));
    }
    let limit = today
        .checked_add(1.year())
        .map_err(|error| refused(&format!("cannot work out a year ahead: {error}")))?;
    if date > limit {
        return Err(refused(&format!(
            "{date} is more than a year away: the latest date is {limit}"
        )));
    }
    Ok(())
}

pub(crate) fn now(shared: &Shared) -> Time {
    Time::from_seconds(shared.clock.now().as_second())
}

pub(crate) fn stamp(shared: &Shared) -> String {
    format!("{:.0}", shared.clock.now())
}

pub(crate) async fn zone_of(shared: &Arc<Shared>) -> Result<Shown, Error> {
    let platform = Arc::clone(&shared.platform);
    let home = shared.identity.team_home.clone();
    tokio::task::spawn_blocking(move || {
        let read = |name: &str| {
            platform
                .read(&home.join(name))
                .map(|bytes| bytes.map(|bytes| String::from_utf8_lossy(&bytes).into_owned()))
                .map_err(|error| error.to_string())
        };
        zone::shown(&read)
    })
    .await
    .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))
}

pub(crate) async fn read_todos(shared: &Arc<Shared>) -> Result<Todos, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::Todos(reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

fn answer(did: Option<String>, todos: &Todos, now: Time, zone: &Shown) -> DayAnswer {
    let listing = todos.listing(now, zone);
    DayAnswer {
        did,
        day: listing.day,
        zone: zone.name().to_owned(),
        fallback: zone.is_fallback(),
        thread: listing.thread.map(|thread| thread.id().to_owned()),
        thread_gone: listing.thread_gone,
        todos: listing
            .rows
            .into_iter()
            .map(|row| DayTodo {
                number: row.number,
                text: row.text,
                count: row.count,
                asked: row.asked,
            })
            .collect(),
        done: listing.done,
        not_done: todos
            .unsettled(now, zone)
            .into_iter()
            .map(|step| DayUnsettled {
                step: step.step,
                reason: step.reason,
            })
            .collect(),
    }
}

fn refused(why: &str) -> Error {
    Error::from(WordReason::WordRefused(why.to_owned()))
}
