use std::collections::HashSet;

use serde::Serialize;
use serde_json::{Map, Value, json};
use team_model::effect::{EffectKey, Effects};
use team_model::error::{Error, Reason};
use team_model::event::{Event, EventKind, ItemOpened, ItemSurfacedPlace};
use team_model::ids::{DoorRef, ItemId, ItemKind, TaskId};
use team_model::item::{NoticeEnd, NoticePost, NoticeSource, notice_id, notice_source};
use team_model::lease::Time;

use crate::door_post;
use crate::effects::{self, Settle};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum State {
    Open,
    Posted,
    Ended,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Notice {
    pub id: ItemId,
    pub source: String,
    pub key: String,
    pub state: State,
    pub since: Option<String>,
    pub text: String,
    pub detail: Option<Value>,
    pub opened: String,
    pub tried: Option<String>,
    pub posted: Option<String>,
    pub message: Option<DoorRef>,
    pub reminded: Option<String>,
    pub ended: Option<String>,
    pub holding: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Wanted {
    pub key: String,
    pub since: Option<String>,
    pub text: String,
    pub detail: Option<Value>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Do {
    Post,
    Remind,
    End,
}

impl Do {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Do::Post => "post",
            Do::Remind => "remind",
            Do::End => "end",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Why {
    EarlierHolding,
    Unposted,
    Ended,
    NoMessage,
    Dropped,
}

impl Why {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Why::EarlierHolding => "earlier-holding",
            Why::Unposted => "unposted",
            Why::Ended => "ended",
            Why::NoMessage => "no-message",
            Why::Dropped => "dropped",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Action {
    #[serde(rename = "do")]
    pub act: Do,
    pub notice: Notice,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Closed {
    pub notice: Notice,
    pub why: Why,
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Plan {
    pub notices: Vec<Notice>,
    pub actions: Vec<Action>,
    pub closed: Vec<Closed>,
    pub opened: Vec<ItemId>,
    pub retexted: Vec<Notice>,
}

pub const POST_KEY: &str = "post";
pub const END_KEY: &str = "end";
pub const REMIND_KEY: &str = "remind";

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Notices {
    held: Vec<Notice>,
    used: HashSet<ItemId>,
}

impl Notices {
    #[must_use]
    pub fn new() -> Notices {
        Notices::default()
    }

    pub fn apply(&mut self, event: &Event) {
        let at = event.ts.as_str();
        if let EventKind::ItemOpened(opened) = &event.kind {
            self.opened(opened, at);
        } else if let EventKind::ItemSurfaced(surfaced) = &event.kind {
            if let Some(notice) = self.get_mut(&surfaced.item)
                && surfaced.place == ItemSurfacedPlace::Digest
            {
                if let Some(text) = &surfaced.text {
                    notice.text.clone_from(text);
                }
            } else if let Some(notice) = self.get_mut(&surfaced.item) {
                notice.state = State::Posted;
                notice.posted = Some(at.to_owned());
                notice.message = surfaced.messages.first().cloned();
                notice.tried = None;
                notice.ended = None;
                if let Some(text) = &surfaced.text {
                    notice.text.clone_from(text);
                }
            }
        } else if let EventKind::ItemReminded(reminded) = &event.kind {
            if let Some(notice) = self.get_mut(&reminded.item) {
                notice.reminded = Some(at.to_owned());
            }
        } else if let EventKind::ItemClosed(closed) = &event.kind {
            self.held.retain(|notice| notice.id != closed.item);
        } else if let EventKind::EffectSettled(settled) = &event.kind
            && settled.outcome.as_str() == "failed"
            && let Some((item, what)) = settled.key.rsplit_once('/')
            && let Ok(item) = ItemId::new(item)
            && let Some(notice) = self.get_mut(&item)
        {
            if what == POST_KEY {
                notice.tried = Some(at.to_owned());
            } else if what == END_KEY {
                notice.state = State::Ended;
                notice.ended.get_or_insert_with(|| at.to_owned());
            }
        }
    }

    fn opened(&mut self, opened: &ItemOpened, at: &str) {
        if opened.item.kind() != ItemKind::Notice {
            return;
        }
        self.used.insert(opened.item.clone());
        let (Some(source), Some(key)) = (&opened.source, &opened.key) else {
            return;
        };
        self.held.retain(|notice| notice.id != opened.item);
        self.held.push(Notice {
            id: opened.item.clone(),
            source: source.clone(),
            key: key.clone(),
            state: State::Open,
            since: opened.since.clone(),
            text: opened.text.clone(),
            detail: opened
                .detail
                .as_deref()
                .and_then(|detail| serde_json::from_str(detail).ok()),
            opened: at.to_owned(),
            tried: None,
            posted: None,
            message: None,
            reminded: None,
            ended: None,
            holding: opened.holding.clone(),
        });
    }

    fn get_mut(&mut self, id: &ItemId) -> Option<&mut Notice> {
        self.held.iter_mut().find(|notice| notice.id == *id)
    }

    #[must_use]
    pub fn standing(&self) -> &[Notice] {
        &self.held
    }

    #[must_use]
    pub fn used(&self, id: &ItemId) -> bool {
        self.used.contains(id)
    }
}

pub fn row(source: &str) -> Result<&'static NoticeSource, Error> {
    notice_source(source)
        .ok_or_else(|| Error::refused(Reason::NoticeSourceUnknown(source.to_owned())))
}

#[must_use]
pub fn past(notice: &Notice, taken_at: Option<&str>) -> bool {
    let Some(taken_at) = taken_at else {
        return false;
    };
    match &notice.holding {
        Some(holding) => holding != taken_at,
        None => notice.posted.as_deref().unwrap_or(notice.opened.as_str()) < taken_at,
    }
}

pub fn fresh_id(
    source: &str,
    key: &str,
    now: &str,
    used: &dyn Fn(&ItemId) -> bool,
) -> Result<ItemId, Error> {
    let plain = notice_id(source, key)?;
    if !used(&plain) {
        return Ok(plain);
    }
    let again = ItemId::new(format!("notice/{source}/{key}@{now}"))?;
    if used(&again) {
        return Err(Error::refused(Reason::ItemOpenedAlready(again.to_string())));
    }
    Ok(again)
}

pub struct Judging<'judging> {
    pub row: &'judging NoticeSource,
    pub wanted: &'judging [Wanted],
    pub taken_at: Option<&'judging str>,
    pub now: &'judging str,
    pub remind_minutes: Option<u64>,
    pub dropped: &'judging [String],
}

pub fn plan(
    held: &[Notice],
    judging: &Judging<'_>,
    used: &dyn Fn(&ItemId) -> bool,
) -> Result<Plan, Error> {
    let row = judging.row;
    let source = row.name;
    let now = judging.now;
    let mut plan = Plan {
        notices: held.to_vec(),
        ..Plan::default()
    };
    let earlier: Vec<Notice> = plan
        .notices
        .iter()
        .filter(|notice| notice.source == source && past(notice, judging.taken_at))
        .cloned()
        .collect();
    for notice in earlier {
        plan.notices.retain(|kept| kept.id != notice.id);
        plan.closed.push(Closed {
            notice,
            why: Why::EarlierHolding,
        });
    }
    let dropped: Vec<Notice> = plan
        .notices
        .iter()
        .filter(|notice| notice.source == source && judging.dropped.contains(&notice.key))
        .cloned()
        .collect();
    for notice in dropped {
        plan.notices.retain(|kept| kept.id != notice.id);
        plan.closed.push(Closed {
            notice,
            why: Why::Dropped,
        });
    }
    for wanted in judging.wanted {
        let at = plan
            .notices
            .iter()
            .position(|notice| notice.source == source && notice.key == wanted.key);
        let Some(at) = at else {
            let id = fresh_id(source, &wanted.key, now, &|id| {
                used(id)
                    || plan.opened.contains(id)
                    || plan.notices.iter().any(|kept| kept.id == *id)
            })?;
            let notice = Notice {
                id: id.clone(),
                source: source.to_owned(),
                key: wanted.key.clone(),
                state: State::Open,
                since: wanted.since.clone(),
                text: wanted.text.clone(),
                detail: wanted.detail.clone(),
                opened: now.to_owned(),
                tried: None,
                posted: None,
                message: None,
                reminded: None,
                ended: None,
                holding: judging.taken_at.map(str::to_owned),
            };
            plan.notices.push(notice.clone());
            plan.actions.push(Action {
                act: Do::Post,
                notice,
            });
            plan.opened.push(id);
            continue;
        };
        let Some(notice) = plan.notices.get_mut(at) else {
            continue;
        };
        if notice.state == State::Open {
            if row.retry_open || notice.tried.is_none() {
                notice.text.clone_from(&wanted.text);
                notice.detail.clone_from(&wanted.detail);
                plan.actions.push(Action {
                    act: Do::Post,
                    notice: notice.clone(),
                });
            }
            continue;
        }
        if notice.state == State::Ended {
            notice.state = State::Posted;
            notice.ended = None;
        }
        let last = notice.reminded.as_deref().or(notice.posted.as_deref());
        if let (Some(minutes), Some(last)) = (judging.remind_minutes, last)
            && let (Some(at), Some(last)) = (Time::parse(now), Time::parse(last))
            && at.seconds() - last.seconds()
                >= i64::try_from(minutes)
                    .unwrap_or(i64::MAX)
                    .saturating_mul(60)
        {
            plan.actions.push(Action {
                act: Do::Remind,
                notice: notice.clone(),
            });
        }
    }
    let mut ends = Vec::new();
    let mut closed = Vec::new();
    for notice in &mut plan.notices {
        if notice.source != source || judging.wanted.iter().any(|wanted| wanted.key == notice.key) {
            continue;
        }
        if notice.state == State::Open && !row.unposted_end {
            closed.push((notice.id.clone(), Why::Unposted));
        } else if notice.state != State::Open && row.end.is_none() {
            closed.push((notice.id.clone(), Why::Ended));
        } else if notice.state != State::Open
            && row.end == Some(NoticeEnd::Edit)
            && notice.message.is_none()
        {
            closed.push((notice.id.clone(), Why::NoMessage));
        } else {
            notice.state = State::Ended;
            notice.ended.get_or_insert_with(|| now.to_owned());
            ends.push(Action {
                act: Do::End,
                notice: notice.clone(),
            });
        }
    }
    for (id, why) in closed {
        if let Some(at) = plan.notices.iter().position(|notice| notice.id == id) {
            let notice = plan.notices.remove(at);
            plan.closed.push(Closed { notice, why });
        }
    }
    plan.actions.extend(ends);
    if row.post == NoticePost::Digest {
        plan.actions.clear();
        for notice in &mut plan.notices {
            let was = held.iter().find(|old| old.id == notice.id);
            let wanted = judging
                .wanted
                .iter()
                .find(|wanted| notice.source == source && wanted.key == notice.key);
            if let (Some(was), Some(wanted)) = (was, wanted)
                && was.text != wanted.text
            {
                notice.text.clone_from(&wanted.text);
                plan.retexted.push(notice.clone());
            }
        }
    }
    Ok(plan)
}

pub fn done(
    notices: &mut Vec<Notice>,
    id: &ItemId,
    act: Do,
    ok: bool,
    (message, at): (Option<DoorRef>, &str),
) {
    let Some(position) = notices.iter().position(|notice| notice.id == *id) else {
        return;
    };
    let retry_end = notices
        .get(position)
        .and_then(|notice| notice_source(&notice.source))
        .is_some_and(|row| row.retry_end);
    match act {
        Do::Post => {
            if let Some(notice) = notices.get_mut(position) {
                if ok {
                    notice.state = State::Posted;
                    notice.posted = Some(at.to_owned());
                    notice.message = message;
                    notice.tried = None;
                } else {
                    notice.tried = Some(at.to_owned());
                }
            }
        }
        Do::Remind => {
            if ok && let Some(notice) = notices.get_mut(position) {
                notice.reminded = Some(at.to_owned());
            }
        }
        Do::End => {
            if ok || !retry_end {
                notices.remove(position);
            }
        }
    }
}

#[must_use]
pub fn effect_key(id: &ItemId, act: Do, at: &str) -> String {
    match act {
        Do::Post => format!("{id}/{POST_KEY}"),
        Do::End => format!("{id}/{END_KEY}"),
        Do::Remind => format!("{id}/{REMIND_KEY}@{at}"),
    }
}

#[must_use]
pub fn opened_line(notice: &Notice) -> Value {
    let mut line = Map::new();
    line.insert("ts".to_owned(), json!(notice.opened));
    line.insert("task".to_owned(), json!(TaskId::team().as_str()));
    line.insert("event".to_owned(), json!("item-opened"));
    line.insert("item".to_owned(), json!(notice.id.as_str()));
    line.insert("kind".to_owned(), json!("notice"));
    line.insert("owes".to_owned(), json!("coordinator"));
    line.insert("waits".to_owned(), json!("team"));
    line.insert("text".to_owned(), json!(notice.text));
    line.insert("source".to_owned(), json!(notice.source));
    line.insert("key".to_owned(), json!(notice.key));
    if let Some(since) = &notice.since {
        line.insert("since".to_owned(), json!(since));
    }
    if let Some(detail) = &notice.detail {
        line.insert("detail".to_owned(), json!(detail.to_string()));
    }
    if let Some(holding) = &notice.holding {
        line.insert("holding".to_owned(), json!(holding));
    }
    Value::Object(line)
}

#[must_use]
pub fn closed_line(id: &ItemId, why: Why, at: &str) -> Value {
    let reason = if why == Why::EarlierHolding {
        "superseded"
    } else {
        "ended"
    };
    json!({"ts": at, "task": TaskId::team().as_str(), "event": "item-closed", "item": id.as_str(),
        "reason": reason, "note": why.name()})
}

#[must_use]
pub fn surfaced_line(notice: &Notice, messages: &[DoorRef], posted: &str, at: &str) -> Value {
    let mut line = json!({"ts": at, "task": TaskId::team().as_str(), "event": "item-surfaced",
        "item": notice.id.as_str(), "place": "coordinator", "messages": messages});
    if posted != notice.text
        && let Some(fields) = line.as_object_mut()
    {
        fields.insert("text".to_owned(), json!(posted));
    }
    line
}

#[must_use]
pub fn digest_line(notice: &Notice, at: &str) -> Value {
    json!({"ts": at, "task": TaskId::team().as_str(), "event": "item-surfaced",
        "item": notice.id.as_str(), "place": "digest", "messages": [], "text": notice.text})
}

#[must_use]
pub fn reminded_line(id: &ItemId, message: &DoorRef, at: &str) -> Value {
    json!({"ts": at, "task": TaskId::team().as_str(), "event": "item-reminded", "item": id.as_str(),
        "message": message})
}

#[must_use]
pub fn ended_line(id: &ItemId, at: &str, failed: bool) -> Value {
    let mut line = json!({"ts": at, "task": TaskId::team().as_str(), "event": "item-closed",
        "item": id.as_str(), "reason": "ended"});
    if failed && let Some(fields) = line.as_object_mut() {
        fields.insert("note".to_owned(), json!("its end action failed"));
    }
    line
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Moved {
    pub lines: Vec<String>,
    pub opened: Vec<ItemId>,
    pub skipped: Vec<(String, &'static str)>,
    pub kept: Value,
}

pub const TEAMD_UPGRADED: [&str; 3] = ["health", "offline", "login-refused"];
pub const KEPT_SOURCE: &str = "uptime";

fn text_of(value: Option<&Value>) -> Option<String> {
    value.and_then(Value::as_str).map(str::to_owned)
}

fn moved_past(old: &Value, taken_at: Option<&str>) -> bool {
    let Some(taken_at) = taken_at else {
        return false;
    };
    if let Some(holding) = old.get("holding").and_then(Value::as_str) {
        return holding != taken_at;
    }
    old.get("posted")
        .and_then(Value::as_str)
        .or_else(|| old.get("opened").and_then(Value::as_str))
        .is_some_and(|at| at < taken_at)
}

pub fn moved(
    record: &Value,
    standing: &Notices,
    effects: &mut Effects,
    taken_at: Option<&str>,
    now: &str,
) -> Result<Moved, Error> {
    let mut moved = Moved::default();
    let mut kept = Map::new();
    let empty = Map::new();
    let olds = record
        .get("notices")
        .and_then(Value::as_object)
        .unwrap_or(&empty);
    for (old_id, old) in olds {
        let (Some(source), Some(key)) = (
            old.get("source").and_then(Value::as_str),
            old.get("key").and_then(Value::as_str),
        ) else {
            moved.skipped.push((old_id.clone(), "no source or key"));
            continue;
        };
        if source == KEPT_SOURCE {
            kept.insert(old_id.clone(), old.clone());
            continue;
        }
        let Some(row) = notice_source(source).filter(|row| !row.judged_by_teamd) else {
            moved.skipped.push((old_id.clone(), "no such source"));
            continue;
        };
        if moved_past(old, taken_at.filter(|_| row.holding)) {
            moved.skipped.push((old_id.clone(), "earlier-holding"));
            continue;
        }
        if standing
            .standing()
            .iter()
            .any(|notice| notice.source == source && notice.key == key)
        {
            moved.skipped.push((old_id.clone(), "standing already"));
            continue;
        }
        let id = fresh_id(source, key, now, &|item| {
            standing.used(item) || moved.opened.contains(item)
        })?;
        let notice = Notice {
            id: id.clone(),
            source: source.to_owned(),
            key: key.to_owned(),
            state: State::Open,
            since: text_of(old.get("since")),
            text: text_of(old.get("text")).unwrap_or_default(),
            detail: old
                .get("detail")
                .filter(|detail| !detail.is_null())
                .cloned(),
            opened: now.to_owned(),
            tried: None,
            posted: None,
            message: None,
            reminded: None,
            ended: None,
            holding: taken_at.filter(|_| row.holding).map(str::to_owned),
        };
        moved.lines.push(opened_line(&notice).to_string());
        let state = old.get("state").and_then(Value::as_str).unwrap_or("open");
        let failed =
            |effects: &mut Effects, act: Do, lines: &mut Vec<String>| -> Result<(), Error> {
                let key = EffectKey {
                    effect: door_post::EFFECT.to_owned(),
                    target: "coordinator".to_owned(),
                    key: effect_key(&id, act, now),
                };
                lines.push(effects::claim(effects, TaskId::team().as_str(), &key, now)?);
                lines.push(effects::settle(
                    effects,
                    TaskId::team().as_str(),
                    &key,
                    &Settle::Failed("moved from notices.json".to_owned()),
                    now,
                )?);
                Ok(())
            };
        if state == "open" {
            if old.get("tried").and_then(Value::as_str).is_some() {
                failed(effects, Do::Post, &mut moved.lines)?;
            }
        } else {
            let messages: Vec<DoorRef> = old
                .get("message")
                .and_then(Value::as_str)
                .and_then(|message| DoorRef::discord(message).ok())
                .into_iter()
                .collect();
            moved
                .lines
                .push(surfaced_line(&notice, &messages, &notice.text, now).to_string());
            if state == "ended" {
                failed(effects, Do::End, &mut moved.lines)?;
            }
        }
        moved.opened.push(id);
    }
    let mut record = record.as_object().cloned().unwrap_or_default();
    let mut upgraded: Vec<Value> = record
        .get("upgraded")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    for source in TEAMD_UPGRADED {
        if !upgraded.iter().any(|known| known.as_str() == Some(source)) {
            upgraded.push(json!(source));
        }
    }
    record.insert("upgraded".to_owned(), Value::Array(upgraded));
    record.insert("notices".to_owned(), Value::Object(kept));
    record.insert("written".to_owned(), json!(now));
    moved.kept = Value::Object(record);
    Ok(moved)
}
