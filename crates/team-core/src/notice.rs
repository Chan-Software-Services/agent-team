use crate::replay::Replay;
use crate::reports::recorded::Recorded;
use crate::sessions::COORDINATOR;
use team_model::effect::{EffectKey, EffectKind, EffectState, Effects};
use team_model::report::{KINDS, is_report_id};
use team_model::session::TaskSession;

pub const TARGET: &str = COORDINATOR;
pub const FAILED_SETTLES: u32 = 3;
const KIND_THE_DIGEST_ALONE_TELLS: &str = "allowed-way";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Notice {
    pub task: String,
    pub id: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LeftOut {
    pub task: String,
    pub id: String,
    pub why: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Owed {
    pub notices: Vec<Notice>,
    pub left_out: Vec<LeftOut>,
}

#[must_use]
pub fn key(id: &str) -> EffectKey {
    EffectKey {
        effect: EffectKind::SessionSend.into(),
        target: TARGET.to_owned(),
        key: id.to_owned(),
    }
}

#[must_use]
pub fn sender<'known>(
    recorded: &Recorded,
    known: &'known [TaskSession],
) -> Option<&'known TaskSession> {
    known
        .iter()
        .find(|launch| launch.task.as_str() == recorded.task && launch.session == recorded.session)
}

impl Notice {
    pub fn of(recorded: &Recorded, known: &[TaskSession]) -> Result<Notice, LeftOut> {
        let left_out = |why: String| LeftOut {
            task: recorded.task.clone(),
            id: recorded.id.clone(),
            why,
        };
        if !is_report_id(&recorded.id) {
            return Err(left_out(
                "its id is not of the shape team mcp makes".to_owned(),
            ));
        }
        if !KINDS.contains(&recorded.kind.as_str()) {
            return Err(left_out(format!(
                "its kind {:?} is none of the report tool's kinds",
                recorded.kind
            )));
        }
        let from = sender(recorded, known)
            .map(|launch| format!(" from {}", launch.name()))
            .unwrap_or_default();
        Ok(Notice {
            task: recorded.task.clone(),
            id: recorded.id.clone(),
            text: format!(
                "{} report {}{from}: {}; next: {}",
                recorded.task,
                recorded.id,
                recorded.kind,
                recorded.verdict().next
            ),
        })
    }

    #[must_use]
    pub fn key(&self) -> EffectKey {
        key(&self.id)
    }
}

#[must_use]
pub fn owed_in(replay: &Replay) -> Owed {
    let known = replay.sessions.all();
    let mut owed = Owed::default();
    for recorded in replay.reports.values() {
        if recorded.kind == KIND_THE_DIGEST_ALONE_TELLS
            || replay.effects.state(&key(&recorded.id)) == Some(EffectState::Done)
        {
            continue;
        }
        match Notice::of(recorded, known) {
            Ok(notice) => owed.notices.push(notice),
            Err(left_out) => owed.left_out.push(left_out),
        }
    }
    owed.notices = self::owed(owed.notices, &replay.effects);
    owed
}

#[must_use]
pub fn owed(notices: Vec<Notice>, effects: &Effects) -> Vec<Notice> {
    let mut owed: Vec<Notice> = notices
        .into_iter()
        .filter(|notice| effects.state(&notice.key()) != Some(EffectState::Done))
        .collect();
    owed.sort_by(|left, right| left.id.cmp(&right.id));
    owed.dedup_by(|left, right| left.id == right.id);
    owed
}
