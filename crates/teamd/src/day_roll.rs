use std::sync::Arc;

use team_api::door::{
    ConversationArchiveJob, ConversationOpenJob, DoorChannel, DoorFailure, DoorFailureClass,
    DoorMentions, DoorPlace, PostJob,
};
use team_core::effects::{self, Settle};
use team_core::fence::{self, Holds};
use team_core::items::todos::{self, Archive, Head, Open, Plan};
use team_model::effect::{EffectKey, EffectKind, Effects};
use team_model::error::Error;
use team_model::event::{ItemReminded, NewEvent};
use team_model::ids::{DoorRef, TaskId};
use team_model::lease::Time;
use team_model::zone::Shown;

use crate::acting::Token;
use crate::api::Shared;
use crate::day;
use crate::notices;
use crate::posts::{self, Failure};
use crate::staged::Staged;

const WITHHELD: &str = "(withheld: it looks like a secret)";
const SCANNED_AS: &str = "team-assistant";

pub async fn beat(shared: Arc<Shared>) {
    if posts::on_lease(&shared, fence::holds_here).await != Holds::Here {
        return;
    }
    let _day = day::DAY.lock().await;
    let ran = match day::zone_of(&shared).await {
        Ok(zone) => roll(&shared, day::now(&shared), &zone).await,
        Err(error) => Err(error),
    };
    if let Err(error) = ran {
        tracing::warn!("the day's rule did not finish, so the next beat runs it again: {error}");
    }
}

pub(crate) async fn roll(
    shared: &Arc<Shared>,
    now: Time,
    zone: &Shown,
) -> Result<Option<String>, Error> {
    let Plan {
        archives,
        head,
        mut open,
        ..
    } = day::read_todos(shared).await?.plan(now, zone);
    for step in archives {
        archive(shared, step).await?;
    }
    if let Some(head) = head {
        if let Some(why) = post(shared, head).await? {
            return Ok(Some(why));
        }
        open = day::read_todos(shared).await?.plan(now, zone).open;
    }
    if let Some(Open {
        day,
        from: Some(from),
    }) = open
    {
        thread(shared, &day, from).await?;
    }
    Ok(None)
}

struct Claimed {
    key: EffectKey,
    effects: Effects,
    _acting: Token,
}

impl Claimed {
    async fn claim(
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

    async fn settle(
        mut self,
        shared: &Arc<Shared>,
        settle: &Settle,
        messages: &[DoorRef],
        logged: Vec<NewEvent>,
    ) -> Result<(), Error> {
        let task = TaskId::team();
        let ts = day::stamp(shared);
        let settled = if messages.is_empty() {
            effects::settle(
                &mut self.effects,
                task.as_str(),
                &self.key,
                settle,
                ts.as_str(),
            )?
        } else {
            effects::settle_posted(
                &mut self.effects,
                task.as_str(),
                &self.key,
                settle,
                messages,
                ts.as_str(),
            )?
        };
        let mut lines = vec![settled];
        lines.extend(logged);
        posts::append_all(shared, lines, None).await?;
        Ok(())
    }
}

fn answered<T>(
    answer: Result<T, Error>,
    failure: fn(&T) -> Option<&DoorFailure>,
) -> Result<T, Failure> {
    let answer = answer.map_err(Failure::Teamd)?;
    match failure(&answer) {
        Some(failure) => Err(Failure::Door(failure.clone())),
        None => Ok(answer),
    }
}

fn not_found(failure: &Failure) -> bool {
    matches!(failure, Failure::Door(failure) if failure.class == DoorFailureClass::NotFound)
}

async fn archive(shared: &Arc<Shared>, step: Archive) -> Result<(), Error> {
    let Archive { day, thread } = step;
    let claimed = Claimed::claim(
        shared,
        EffectKind::ConversationArchive,
        thread.id(),
        format!("{}/{day}", todos::ARCHIVE_KEY),
    )
    .await?;
    let job = ConversationArchiveJob {
        conversation: thread.clone(),
    };
    let what = format!("the archive of {day}'s thread");
    let settle = match answered(posts::run(shared, &what, job).await, |answer| {
        answer.failure.as_ref()
    }) {
        Ok(_) => Settle::Done,
        Err(failure) if not_found(&failure) => {
            tracing::info!(
                "{day}'s thread {} is gone, so it needs no archive",
                thread.id()
            );
            Settle::Done
        }
        Err(failure) => Settle::Failed(failure.reason()),
    };
    claimed.settle(shared, &settle, &[], Vec::new()).await
}

async fn refusal(shared: &Arc<Shared>, text: &str) -> Result<Option<Error>, Error> {
    let staged = Staged::write(shared, text.as_bytes())?;
    match posts::scan_files(shared, SCANNED_AS, None, &[&staged.path]).await {
        Ok(()) => Ok(None),
        Err(error) if refused_the_text(&error) => Ok(Some(error)),
        Err(error) => Err(error),
    }
}

fn refused_the_text(error: &Error) -> bool {
    notices::scan_why(&error.to_string()).is_some_and(|why| why.starts_with("refused at "))
}

async fn cleared(shared: &Arc<Shared>, head: &Head) -> Result<String, Error> {
    if refusal(shared, &head.text).await?.is_none() {
        return Ok(head.text.clone());
    }
    let mut rows = head.rows.clone();
    for row in &mut rows {
        if refusal(shared, &row.text).await?.is_some() {
            WITHHELD.clone_into(&mut row.text);
        }
    }
    let text = todos::head_text(&head.day, &rows);
    match refusal(shared, &text).await? {
        None => Ok(text),
        Some(refused) => Err(refused),
    }
}

async fn post(shared: &Arc<Shared>, head: Head) -> Result<Option<String>, Error> {
    let claimed = Claimed::claim(
        shared,
        EffectKind::DoorPost,
        DoorChannel::Assistant.name(),
        format!("{}/{}", todos::POST_KEY, head.day),
    )
    .await?;
    let sent = match cleared(shared, &head).await {
        Ok(text) => {
            let job = PostJob {
                place: DoorPlace::Channel(DoorChannel::Assistant),
                text,
                attachments: Vec::new(),
                mentions: DoorMentions::None,
                mention_owner: false,
                flags: 0,
                followed_by: Vec::new(),
            };
            let what = format!("the head post of {}", head.day);
            answered(posts::run(shared, &what, job).await, |answer| {
                answer.failure.as_ref()
            })
        }
        Err(error) => Err(Failure::Teamd(error)),
    };
    let message =
        sent.and_then(|answer| {
            answer.messages.first().cloned().ok_or_else(|| {
                Failure::Teamd(posts::refused("the door named no message for the post"))
            })
        });
    match message {
        Ok(message) => {
            let ts = day::stamp(shared);
            let surfaced = head
                .rows
                .iter()
                .map(|row| day::surfaced(&ts, &row.item, row.number, &message));
            let reminded = head.rows.iter().filter(|row| row.asking).map(|row| {
                let reminded = ItemReminded {
                    item: row.item.clone(),
                    message: message.clone(),
                    note: None,
                };
                NewEvent::team(&ts, reminded)
            });
            let logged = surfaced.chain(reminded).collect();
            claimed
                .settle(
                    shared,
                    &Settle::Done,
                    std::slice::from_ref(&message),
                    logged,
                )
                .await?;
            Ok(None)
        }
        Err(failure) => {
            let why = failure.reason();
            claimed
                .settle(shared, &Settle::Failed(why.clone()), &[], Vec::new())
                .await?;
            Ok(Some(why))
        }
    }
}

async fn thread(shared: &Arc<Shared>, day: &str, from: DoorRef) -> Result<(), Error> {
    let claimed = Claimed::claim(
        shared,
        EffectKind::ConversationOpen,
        DoorChannel::Assistant.name(),
        format!("{}/{day}", todos::THREAD_KEY),
    )
    .await?;
    let job = ConversationOpenJob {
        parent: DoorChannel::Assistant,
        name: format!("Day: {}", todos::label(day)),
        from_message: Some(from),
    };
    let what = format!("the opening of {day}'s thread");
    let opened = answered(posts::run(shared, &what, job).await, |answer| {
        answer.failure.as_ref()
    })
    .and_then(|answer| {
        answer
            .conversation
            .ok_or_else(|| Failure::Teamd(posts::refused("the door named no thread it opened")))
    });
    let settle = match opened {
        Ok(_) => Settle::Done,
        Err(failure) if not_found(&failure) => Settle::Failed(todos::POST_GONE.to_owned()),
        Err(failure) => Settle::Failed(failure.reason()),
    };
    claimed.settle(shared, &settle, &[], Vec::new()).await
}
