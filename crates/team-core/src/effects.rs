use std::cell::OnceCell;

use serde_json::{Map, Value};
use team_model::effect::{EffectInput, EffectKey, Effects};
use team_model::error::Error;
use team_vcs::vcs::Vcs;

use crate::replay::Replay;
use crate::{door_act, door_post, notice};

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

#[derive(Clone, Copy)]
pub struct Row {
    pub effect: &'static str,
    pub check: Check,
}

pub static CHECKS: &[Row] = &[
    Row {
        effect: notice::EFFECT,
        check: Check::Resend,
    },
    Row {
        effect: door_post::EFFECT,
        check: Check::Fail(door_post::INTERRUPTED),
    },
    Row {
        effect: door_act::OPEN,
        check: Check::Fail(door_act::OPEN_INTERRUPTED),
    },
    Row {
        effect: door_act::ARCHIVE,
        check: Check::Fail(door_act::ARCHIVE_INTERRUPTED),
    },
    Row {
        effect: door_act::RETRACT,
        check: Check::Fail(door_act::RETRACT_INTERRUPTED),
    },
];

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
    let (input, outcome, detail) = match settle {
        Settle::Done => (EffectInput::SettleDone, "done", None),
        Settle::Failed(detail) => (EffectInput::SettleFailed, "failed", Some(detail)),
    };
    effects.step(key, input)?;
    let mut extra = Map::new();
    extra.insert("outcome".to_owned(), Value::from(outcome));
    if let Some(detail) = detail {
        extra.insert("detail".to_owned(), Value::from(detail.as_str()));
    }
    Ok(line(task, "effect-settled", key, ts, extra))
}

fn line(task: &str, event: &str, key: &EffectKey, ts: &str, extra: Map<String, Value>) -> String {
    let mut line = Map::new();
    line.insert("ts".to_owned(), Value::from(ts));
    line.insert("task".to_owned(), Value::from(task));
    line.insert("event".to_owned(), Value::from(event));
    line.insert("effect".to_owned(), Value::from(key.effect.as_str()));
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
    rows: &[Row],
    vcs: &dyn Fn() -> Result<Box<dyn Vcs>, Error>,
) -> Reconciled {
    let built: OnceCell<Result<Box<dyn Vcs>, Error>> = OnceCell::new();
    let mut reconciled = Reconciled::default();
    for claim in claims {
        let Some(row) = rows.iter().find(|row| row.effect == claim.key.effect) else {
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
        match row.check {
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
