use std::sync::Arc;

use team_api::door::{DoorChannel, DoorMentions, DoorPlace, PostJob};
use team_core::effects::{self, Settle};
use team_model::effect::{EffectKey, EffectKind, Effects};
use team_model::error::Error;
use team_model::ids::{DoorRef, TaskId};

use crate::acting::Token;
use crate::api::Shared;
use crate::day;
use crate::posts::{self, Failure};

pub(crate) async fn posted(
    shared: &Shared,
    channel: DoorChannel,
    what: &str,
    text: String,
) -> Result<DoorRef, Failure> {
    let job = PostJob {
        place: DoorPlace::Channel(channel),
        text,
        attachments: Vec::new(),
        mentions: DoorMentions::None,
        mention_owner: false,
        flags: 0,
    };
    let answer = posts::run(shared, what, job)
        .await
        .map_err(Failure::Teamd)?;
    if let Some(failure) = &answer.failure {
        return Err(Failure::Door(failure.clone()));
    }
    answer
        .messages
        .first()
        .cloned()
        .ok_or_else(|| Failure::Teamd(posts::refused("the door named no message for the post")))
}

pub(crate) struct Claimed {
    key: EffectKey,
    effects: Effects,
    _acting: Token,
}

impl Claimed {
    pub(crate) async fn claim(
        shared: &Arc<Shared>,
        effect: EffectKind,
        target: &str,
        key: String,
    ) -> Result<Claimed, Error> {
        let key = EffectKey {
            effect: effect.into(),
            target: target.to_owned(),
            key,
        };
        let mut effects = shared.snapshot.borrow().effects.as_ref().clone();
        let claimed = effects::claim(
            &mut effects,
            TaskId::team().as_str(),
            &key,
            &day::stamp(shared),
        )?;
        let acting = posts::claim(shared, claimed).await?;
        Ok(Claimed {
            key,
            effects,
            _acting: acting,
        })
    }

    pub(crate) async fn settle(
        mut self,
        shared: &Arc<Shared>,
        settle: &Settle,
        messages: &[DoorRef],
        logged: Vec<String>,
    ) -> Result<(), Error> {
        let task = TaskId::team();
        let ts = day::stamp(shared);
        let settled = if messages.is_empty() {
            effects::settle(&mut self.effects, task.as_str(), &self.key, settle, &ts)?
        } else {
            effects::settle_posted(
                &mut self.effects,
                task.as_str(),
                &self.key,
                settle,
                messages,
                &ts,
            )?
        };
        let mut lines = vec![settled];
        lines.extend(logged);
        posts::append_all(shared, lines, None).await?;
        Ok(())
    }
}
