use std::sync::Arc;

use team_api::door::{DoorChannel, DoorMentions, DoorPlace, PostJob};
use team_core::effects::{self, Settle};
use team_model::effect::{EffectKey, EffectKind, Effects};
use team_model::error::Error;
use team_model::event::NewEvent;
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
    let job = job(channel, text, DoorMentions::None, false);
    send(shared, what, job).await
}

pub(crate) async fn asked(
    shared: &Shared,
    channel: DoorChannel,
    what: &str,
    text: String,
) -> Result<DoorRef, Failure> {
    let job = job(channel, text, DoorMentions::Users, true);
    send(shared, what, job).await
}

fn job(channel: DoorChannel, text: String, mentions: DoorMentions, mention_owner: bool) -> PostJob {
    PostJob {
        place: DoorPlace::Channel(channel),
        text,
        attachments: Vec::new(),
        mentions,
        mention_owner,
        flags: 0,
        followed_by: Vec::new(),
    }
}

async fn send(shared: &Shared, what: &str, job: PostJob) -> Result<DoorRef, Failure> {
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
            day::stamp(shared).as_str(),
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
        logged: Vec<NewEvent>,
    ) -> Result<(), Error> {
        let mut lines = vec![self.settle_line(shared, settle, messages)?];
        lines.extend(logged);
        posts::append_all(shared, lines, None).await?;
        Ok(())
    }

    pub(crate) fn settle_line(
        &mut self,
        shared: &Arc<Shared>,
        settle: &Settle,
        messages: &[DoorRef],
    ) -> Result<NewEvent, Error> {
        let task = TaskId::team();
        let ts = day::stamp(shared);
        if messages.is_empty() {
            effects::settle(
                &mut self.effects,
                task.as_str(),
                &self.key,
                settle,
                ts.as_str(),
            )
        } else {
            effects::settle_posted(
                &mut self.effects,
                task.as_str(),
                &self.key,
                settle,
                messages,
                ts.as_str(),
            )
        }
    }
}
