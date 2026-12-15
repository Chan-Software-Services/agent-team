use std::cell::OnceCell;

use serde_json::{Map, Value};
use team_model::effect::{EffectInput, EffectKey, EffectKind, Effects};
use team_model::error::Error;
use team_model::ids::DoorRef;
use team_vcs::vcs::Vcs;

use crate::replay::Replay;
use crate::{door_act, door_post};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Settle {
    Done,
    Failed(String),
}

#[derive(Clone, Copy)]
pub enum Check {
    Resend,
    Fail(&'static str),
    Vcs(fn(&dyn Vcs, &EffectKey) -> Result<Settle, Error>),
}

#[must_use]
pub fn check(kind: EffectKind) -> Check {
    match kind {
        EffectKind::SessionSend => Check::Resend,
        EffectKind::DoorPost => Check::Fail(door_post::INTERRUPTED),
        EffectKind::ConversationOpen => Check::Fail(door_act::OPEN_INTERRUPTED),
        EffectKind::ConversationArchive => Check::Fail(door_act::ARCHIVE_INTERRUPTED),
        EffectKind::AttachmentRetract => Check::Fail(door_act::RETRACT_INTERRUPTED),
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Claim {
    pub task: String,
    pub key: EffectKey,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Reconciled {
    pub settles: Vec<(Claim, Settle)>,
    pub resend: Vec<Claim>,
    pub logs: Vec<String>,
}

pub fn claim(
    effects: &mut Effects,
    task: &str,
    key: &EffectKey,
    ts: &str,
) -> Result<String, Error> {
    effects.step(key, EffectInput::Claim)?;
    Ok(line(task, "effect-claimed", key, ts, Map::new()))
}

pub fn settle(
    effects: &mut Effects,
    task: &str,
    key: &EffectKey,
    settle: &Settle,
    ts: &str,
) -> Result<String, Error> {
    settled(effects, task, key, settle, ts, None)
}

pub fn settle_posted(
    effects: &mut Effects,
    task: &str,
    key: &EffectKey,
    settle: &Settle,
    messages: &[DoorRef],
    ts: &str,
) -> Result<String, Error> {
    let messages = (*settle == Settle::Done).then(|| {
        Value::Array(
            messages
                .iter()
                .map(|message| serde_json::to_value(message).unwrap_or(Value::Null))
                .collect(),
        )
    });
    settled(effects, task, key, settle, ts, messages)
}

fn settled(
    effects: &mut Effects,
    task: &str,
    key: &EffectKey,
    settle: &Settle,
    ts: &str,
    messages: Option<Value>,
) -> Result<String, Error> {
    let (input, outcome, detail) = match settle {
        Settle::Done => (EffectInput::SettleDone, "done", None),
        Settle::Failed(detail) => (EffectInput::SettleFailed, "failed", Some(detail)),
    };
    effects.step(key, input)?;
    let mut extra = Map::new();
    extra.insert("outcome".to_owned(), Value::from(outcome));
    if let Some(messages) = messages {
        extra.insert("messages".to_owned(), messages);
    }
    if let Some(detail) = detail {
        extra.insert("detail".to_owned(), Value::from(detail.as_str()));
    }
    Ok(line(task, "effect-settled", key, ts, extra))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Sent {
    Done(Vec<DoorRef>),
    Failed(String),
    Standing(EffectKey),
}

#[must_use]
pub fn sent(events: &[Value], key: &str) -> Option<Sent> {
    let posted = |event: &Value, kind: &str| {
        event.get("event").and_then(Value::as_str) == Some(kind)
            && event.get("effect").and_then(Value::as_str) == Some(EffectKind::DoorPost.word())
            && event.get("key").and_then(Value::as_str) == Some(key)
    };
    let claimed = events
        .iter()
        .position(|event| posted(event, "effect-claimed"))?;
    let claim = &events[claimed];
    let Some(settle) = events[claimed..]
        .iter()
        .find(|event| posted(event, "effect-settled"))
    else {
        return Some(Sent::Standing(EffectKey {
            effect: EffectKind::DoorPost.into(),
            target: text(claim, "target").to_owned(),
            key: key.to_owned(),
        }));
    };
    if text(settle, "outcome") == "done" {
        let messages = settle
            .get("messages")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|message| serde_json::from_value::<DoorRef>(message.clone()).ok())
            .collect();
        return Some(Sent::Done(messages));
    }
    Some(Sent::Failed(text(settle, "detail").to_owned()))
}

fn text<'value>(value: &'value Value, field: &str) -> &'value str {
    value.get(field).and_then(Value::as_str).unwrap_or_default()
}

fn line(task: &str, event: &str, key: &EffectKey, ts: &str, extra: Map<String, Value>) -> String {
    let mut line = Map::new();
    line.insert("ts".to_owned(), Value::from(ts));
    line.insert("task".to_owned(), Value::from(task));
    line.insert("event".to_owned(), Value::from(event));
    line.insert("effect".to_owned(), Value::from(key.effect.word()));
    line.insert("target".to_owned(), Value::from(key.target.as_str()));
    line.insert("key".to_owned(), Value::from(key.key.as_str()));
    line.extend(extra);
    Value::Object(line).to_string()
}

#[must_use]
pub fn standing(replay: &Replay) -> Vec<Claim> {
    replay
        .effects
        .interrupted()
        .into_iter()
        .map(|key| Claim {
            task: replay.effect_tasks.get(key).cloned().unwrap_or_default(),
            key: key.clone(),
        })
        .collect()
}

#[must_use]
pub fn reconcile(
    claims: &[Claim],
    check: fn(EffectKind) -> Check,
    vcs: &dyn Fn() -> Result<Box<dyn Vcs>, Error>,
) -> Reconciled {
    let built: OnceCell<Result<Box<dyn Vcs>, Error>> = OnceCell::new();
    let mut reconciled = Reconciled::default();
    for claim in claims {
        let Some(kind) = claim.key.effect.kind() else {
            let detail = format!(
                "interrupted at teamd's start, and teamd has no check for {}",
                claim.key.effect
            );
            reconciled
                .logs
                .push(format!("{} {}: {detail}", claim.task, claim.key));
            reconciled
                .settles
                .push((claim.clone(), Settle::Failed(detail)));
            continue;
        };
        match check(kind) {
            Check::Resend => reconciled.resend.push(claim.clone()),
            Check::Fail(detail) => {
                reconciled
                    .logs
                    .push(format!("{} {}: {detail}", claim.task, claim.key));
                reconciled
                    .settles
                    .push((claim.clone(), Settle::Failed(detail.to_owned())));
            }
            Check::Vcs(check) => match built.get_or_init(vcs) {
                Err(error) => reconciled.logs.push(format!(
                    "{} {} stays claimed: teamd has no Vcs to check it: {error}",
                    claim.task, claim.key
                )),
                Ok(vcs) => match check(vcs.as_ref(), &claim.key) {
                    Ok(settle) => reconciled.settles.push((claim.clone(), settle)),
                    Err(error) => reconciled.logs.push(format!(
                        "{} {} stays claimed: its check did not answer: {error}",
                        claim.task, claim.key
                    )),
                },
            },
        }
    }
    reconciled
}
