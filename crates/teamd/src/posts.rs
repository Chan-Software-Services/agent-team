use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use tokio::time::Instant;

use serde_json::Value;
use team_api::door::{
    self as wire_door, ConversationArchiveJob, ConversationOpenJob, DoneAnswer, DoorChannel,
    DoorFailure, DoorFailureClass, DoorJobType, DoorMentions, DoorPlace, PostJob, RetractJob,
};
use team_api::wire::{
    ConversationArchiveAnswer, ConversationArchiveRequest, ConversationKind,
    ConversationOpenAnswer, ConversationOpenRequest, PostAnswer, PostRequest, PostTo,
};
use team_clock::{Clock, SystemClock};
use team_core::conversations::TaskConversations;
use team_core::door::{self, DEADLINE};
use team_core::effects::Sent;
use team_core::fence::{self, Holds};
use team_core::writer::{Batch, Batched, Request};
use team_core::{door_act, effects};
use team_model::authority::Principal;
use team_model::effect::{EffectKey, EffectKind, EffectState, Effects};
use team_model::error::{DoorReason, Error, PlatformReason, TeamdReason};
use team_model::event::{
    AttachmentPosted, AttachmentPostedConversationKind, AttachmentRetracted,
    AttachmentRetractedConversationKind, Conversation, EventKind, InterviewConversation, NewEvent,
};
use team_model::ids::{CallId, DoorKind, DoorRef, TaskId, Ts};
use team_model::lease::{ARCHIVES, ASSISTANT_POSTS, POSTS};
use team_platform::socket::Hangup;
use team_platform::{Platform, ProcessSpec, Stdio};
use tokio::sync::oneshot;

use crate::acting::Token;
use crate::api::{Job, Shared};
use crate::asks::{self, discord_id};
use crate::doors;
use crate::staged::{self, HardLinks, Staged, StagedAttachment, StagedText};

pub const WRITER: &str = "teamd";
pub const OPENINGS_WAIT: Duration = Duration::from_secs(20);
pub const SCAN_LIMIT: Duration = Duration::from_secs(30);
pub const CHECKS_LIMIT: Duration = Duration::from_secs(30);
pub(crate) const APPEND_WAIT: Duration = Duration::from_secs(30);
pub(crate) const SCANNER: &str = "bin/lib/content-scan";
const POST_CHECKS: &str = "bin/lib/post-checks";
const INTERVIEW_FENCE: &str = "opens no interview thread; the coordinator on the holder does.";

struct Place {
    task: TaskId,
    door: DoorPlace,
    target: String,
    kind: Option<AttachmentPostedConversationKind>,
    conversation: Option<DoorRef>,
}

pub async fn post(
    shared: Arc<Shared>,
    sender: Principal,
    request: PostRequest,
) -> Result<PostAnswer, Error> {
    let interview_of = (request.to == PostTo::Interview)
        .then_some(request.task.as_deref())
        .flatten();
    let worker = door::worker_post(&sender, interview_of)?;
    if request.release || request.thread.is_some() {
        if worker.is_some() {
            return Err(refused("a worker posts no release line"));
        }
        return release_line(&shared, &request).await;
    }
    match request.retract.clone() {
        Some(message) => retract(&shared, &request, &message).await,
        None => send(&shared, worker.as_ref(), &request).await,
    }
}

async fn release_line(shared: &Arc<Shared>, request: &PostRequest) -> Result<PostAnswer, Error> {
    if !request.release {
        return Err(refused(
            "a thread is named only for a release line (--release)",
        ));
    }
    if request.to != PostTo::Assistant
        || request.task.is_some()
        || request.retract.is_some()
        || !request.attach.is_empty()
    {
        return Err(refused(
            "a release line goes only to #assistant, with no task, image or retraction",
        ));
    }
    let Some(file) = &request.file else {
        return Err(refused("a post names its text's file (--file)"));
    };
    let place = match &request.thread {
        Some(thread) => DoorPlace::Conversation(door_reference(thread, "thread", refused)?),
        None => DoorPlace::Channel(DoorChannel::Assistant),
    };
    let platform = Arc::clone(&shared.platform);
    let released = tokio::task::spawn_blocking(move || fence::released_here(platform.as_ref()))
        .await
        .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?;
    if !released {
        return Err(refused(
            "a release line is posted only by the machine whose lease record says it released the lease",
        ));
    }
    lease_refusal(shared, ASSISTANT_POSTS).await?;
    let text = staged::text(shared, file, HardLinks::Any).await?;
    scan(shared, "team-post", None, &text.copy.path, &[]).await?;
    shared.lease.held_by_no_other(ASSISTANT_POSTS).await?;
    let what = "the release line to #assistant";
    let job = PostJob {
        place,
        text: text.text.clone(),
        attachments: Vec::new(),
        mentions: DoorMentions::Users,
        mention_owner: false,
        flags: 0,
        followed_by: Vec::new(),
    };
    let answer = run_within(shared, what, job, DEADLINE).await?;
    let references = answer.messages.clone();
    if let Some(failure) = &answer.failure {
        return Err(door_failed(what, failure, &ids_of(&references)));
    }
    Ok(posted(format!("post-{}", fresh_call()?), &references))
}

async fn send(
    shared: &Arc<Shared>,
    worker: Option<&TaskId>,
    request: &PostRequest,
) -> Result<PostAnswer, Error> {
    let call = match &request.call {
        Some(call) => CallId::new(call.as_str())?,
        None => fresh_call()?,
    };
    let key = format!("post-{call}");
    let task = match request.to {
        PostTo::Coordinator | PostTo::Assistant => {
            if request.task.is_some() {
                return Err(refused("a post to a channel names no task"));
            }
            TaskId::team()
        }
        PostTo::Task | PostTo::Interview => task_of(request.task.as_deref())?,
    };
    let what = format!("the post to {}", named(request.to, &task));
    if let Some(messages) = sent_before(shared, &task, &key, &what).await? {
        return Ok(posted(key, &messages));
    }
    let Some(file) = &request.file else {
        return Err(refused("a post names its text's file (--file)"));
    };
    if !request.attach.is_empty() && matches!(request.to, PostTo::Coordinator | PostTo::Assistant) {
        return Err(refused(
            "an image goes only to a task's conversation or its interview conversation",
        ));
    }
    let place = place(shared, request, task).await?;
    let does = if request.to == PostTo::Assistant {
        ASSISTANT_POSTS
    } else {
        POSTS
    };
    lease_refusal(shared, does).await?;
    let links = worker.map_or(HardLinks::Any, |_| HardLinks::One);
    let text = staged::text(shared, file, links).await?;
    let attachments = staged::attachments(shared, &request.attach, links).await?;
    if let Some(task) = worker {
        post_checks(shared, task, (file, &text), (&request.attach, &attachments)).await?;
    }
    scan(
        shared,
        "team-post",
        (!place.task.is_team()).then_some(&place.task),
        &text.copy.path,
        &attachments
            .iter()
            .map(|attached| attached.name.clone())
            .collect::<Vec<_>>(),
    )
    .await?;
    let effect = EffectKey {
        effect: EffectKind::DoorPost.into(),
        target: place.target.clone(),
        key: key.clone(),
    };
    let mut effects = shared.snapshot.borrow().effects.as_ref().clone();
    let Some(_acting) = claim_once(shared, &mut effects, &place.task, &effect).await? else {
        return match sent_before(shared, &place.task, &key, &what).await? {
            Some(messages) => Ok(posted(key, &messages)),
            None => Err(Error::from(DoorReason::CallIdOthers(call.to_string()))),
        };
    };
    let job = PostJob {
        place: place.door.clone(),
        text: text.text.clone(),
        attachments: attachments.iter().map(StagedAttachment::for_door).collect(),
        mentions: DoorMentions::Users,
        mention_owner: false,
        flags: 0,
        followed_by: Vec::new(),
    };
    let deadline = StagedAttachment::deadline(&attachments);
    let answered = run_within(shared, &what, job, deadline).await;
    let (answer, failure) = match answered {
        Ok(answer) => {
            let failure = answer.failure.clone();
            (Some(answer), failure.map(Failure::Door))
        }
        Err(error) => (None, Some(Failure::Teamd(error))),
    };
    let references: Vec<DoorRef> = answer
        .iter()
        .flat_map(|answer| answer.messages.iter().cloned())
        .collect();
    let messages = ids_of(&references);
    let settle = match &failure {
        None => effects::Settle::Done,
        Some(failure) => effects::Settle::Failed(went(&failure.reason(), &messages)),
    };
    let mut lines = vec![effects::settle_posted(
        &mut effects,
        place.task.as_str(),
        &effect,
        &settle,
        &references,
        now().as_str(),
    )?];
    if let (Some(answer), Some(kind), Some(conversation)) =
        (&answer, place.kind, &place.conversation)
    {
        for attached in &answer.attachments {
            let posted = AttachmentPosted {
                conversation_kind: kind,
                conversation: conversation.clone(),
                message: attached.message.clone(),
                file: attached.name.clone(),
                note: None,
            };
            lines.push(NewEvent::new(&now(), &place.task, posted));
        }
    }
    append_all(shared, lines, None).await?;
    match failure {
        None => Ok(posted(key, &references)),
        Some(Failure::Teamd(error)) => Err(error),
        Some(Failure::Door(failure)) => Err(door_failed(&what, &failure, &messages)),
    }
}

pub(crate) const UNRECORDED: &str = "its end is not recorded, so it may have gone";

pub(crate) async fn sent_before(
    shared: &Arc<Shared>,
    task: &TaskId,
    key: &str,
    what: &str,
) -> Result<Option<Vec<DoorRef>>, Error> {
    let found = match effects::sent(&asks::events_of(shared, task).await?, key) {
        Some(Sent::Standing(effect)) => {
            if !settles_within(shared, &effect).await {
                return Err(sent_already(what, UNRECORDED));
            }
            effects::sent(&asks::events_of(shared, task).await?, key)
        }
        found => found,
    };
    match found {
        None => Ok(None),
        Some(Sent::Done(messages)) => Ok(Some(messages)),
        Some(Sent::Failed(detail)) => Err(sent_already(what, &detail)),
        Some(Sent::Standing(_)) => Err(sent_already(what, UNRECORDED)),
    }
}

async fn settles_within(shared: &Shared, effect: &EffectKey) -> bool {
    let mut published = shared.snapshot.clone();
    let until = Instant::now() + shared.settle_wait;
    loop {
        let state = published.borrow_and_update().effects.state(effect);
        if matches!(state, Some(EffectState::Done | EffectState::Failed)) {
            return true;
        }
        let left = until.saturating_duration_since(Instant::now());
        if !matches!(
            tokio::time::timeout(left, published.changed()).await,
            Ok(Ok(()))
        ) {
            return false;
        }
    }
}

pub(crate) async fn claim_once(
    shared: &Shared,
    effects: &mut Effects,
    task: &TaskId,
    effect: &EffectKey,
) -> Result<Option<Token>, Error> {
    let Ok(claimed) = effects::claim(effects, task.as_str(), effect, now().as_str()) else {
        return Ok(None);
    };
    let acting = shared.acting.begin()?;
    let batched = append_all(shared, vec![claimed], Some(&effect.key)).await?;
    Ok((!batched.already).then_some(acting))
}

fn sent_already(what: &str, detail: &str) -> Error {
    Error::from(DoorReason::SentAlready {
        what: what.to_owned(),
        detail: detail.to_owned(),
    })
}

fn posted(key: String, messages: &[DoorRef]) -> PostAnswer {
    PostAnswer {
        post: key,
        messages: ids_of(messages),
        retracted: None,
    }
}

fn ids_of(messages: &[DoorRef]) -> Vec<String> {
    messages
        .iter()
        .map(|message| message.id().to_owned())
        .collect()
}

pub(crate) fn fresh_call() -> Result<CallId, Error> {
    let mut bytes = [0_u8; 16];
    getrandom::fill(&mut bytes).map_err(|error| {
        Error::from(PlatformReason::RandomBytesUnavailable {
            what: "a call's id".to_owned(),
            cause: error.to_string(),
        })
    })?;
    Ok(CallId::of(bytes))
}

pub(crate) enum Failure {
    Door(DoorFailure),
    Teamd(Error),
}

impl Failure {
    pub(crate) fn reason(&self) -> String {
        match self {
            Failure::Door(failure) => failure.reason.clone(),
            Failure::Teamd(error) => error.to_string(),
        }
    }
}

pub(crate) fn went(reason: &str, messages: &[String]) -> String {
    if messages.is_empty() {
        reason.to_owned()
    } else {
        format!("{reason}: {}", messages.join(", "))
    }
}

pub(crate) fn door_failed(what: &str, failure: &DoorFailure, messages: &[String]) -> Error {
    let door = DoorKind::Discord;
    let what = what.to_owned();
    let reason = went(&failure.reason, messages);
    if !messages.is_empty() {
        return Error::from(DoorReason::DoorFailed { door, what, reason });
    }
    match failure.class {
        DoorFailureClass::Unavailable => {
            Error::from(DoorReason::DoorFailedUnavailable { door, what, reason })
        }
        DoorFailureClass::Refused | DoorFailureClass::NotFound => {
            Error::from(DoorReason::DoorFailed { door, what, reason })
        }
        DoorFailureClass::Bug => Error::from(DoorReason::DoorFailedBug { door, what, reason }),
    }
}

async fn retract(
    shared: &Arc<Shared>,
    request: &PostRequest,
    message: &str,
) -> Result<PostAnswer, Error> {
    let task = task_of(request.task.as_deref())?;
    if request.to != PostTo::Interview || request.file.is_some() || !request.attach.is_empty() {
        return Err(refused(
            "a retract names only a task's interview conversation and the message (--interview T<n> --retract <message>)",
        ));
    }
    let known = conversations(shared, &task).await?;
    if known.as_ref().is_some_and(|known| known.retracted(message)) {
        return Err(refused(&format!(
            "message {message} of {task} is already retracted"
        )));
    }
    let Some(conversation) = known
        .as_ref()
        .and_then(|known| known.interview_image(message))
        .cloned()
    else {
        return Err(refused(&format!(
            "the ledger records no image post {message} in {task}'s interview thread, so nothing was retracted"
        )));
    };
    lease_refusal(shared, POSTS).await?;
    let reference = DoorRef::discord(message)?;
    let job = RetractJob {
        message: reference.clone(),
        place: DoorPlace::Conversation(conversation.clone()),
    };
    let what = format!("the retract of message {message} in {task}'s interview thread");
    let acted = Acted::claim(
        shared,
        task.clone(),
        door_act::retracting(conversation.id(), message),
        None,
    )
    .await?;
    let answered = match run(shared, &what, job).await {
        Ok(DoneAnswer { failure: None }) => Ok(()),
        Ok(DoneAnswer {
            failure: Some(failure),
        }) if failure.class == DoorFailureClass::NotFound => Ok(()),
        Ok(DoneAnswer {
            failure: Some(failure),
        }) => Err(door_refused(&what, &failure)),
        Err(error) => Err(teamd_failed(error)),
    };
    let retracted = AttachmentRetracted {
        conversation_kind: AttachmentRetractedConversationKind::Interview,
        conversation,
        message: reference,
        note: None,
    };
    let retracted = NewEvent::new(&now(), &task, retracted);
    acted
        .settled(shared, answered.map(|()| ((), Some(retracted))))
        .await?;
    Ok(PostAnswer {
        post: String::new(),
        messages: Vec::new(),
        retracted: Some(message.to_owned()),
    })
}

struct Acted {
    task: TaskId,
    key: EffectKey,
    effects: Effects,
    _acting: Token,
}

impl Acted {
    async fn claim(
        shared: &Shared,
        task: TaskId,
        key: EffectKey,
        hangup: Option<Arc<Hangup>>,
    ) -> Result<Acted, Error> {
        let mut effects = shared.snapshot.borrow().effects.as_ref().clone();
        let claimed = effects::claim(&mut effects, task.as_str(), &key, now().as_str())?;
        let acting = claim_for(shared, claimed, hangup).await?;
        Ok(Acted {
            task,
            key,
            effects,
            _acting: acting,
        })
    }

    async fn settled<T>(
        mut self,
        shared: &Shared,
        outcome: Result<(T, Option<NewEvent>), (String, Error)>,
    ) -> Result<T, Error> {
        let (settle, logged, result) = match outcome {
            Ok((value, logged)) => (effects::Settle::Done, logged, Ok(value)),
            Err((reason, error)) => (effects::Settle::Failed(reason), None, Err(error)),
        };
        let mut lines = vec![effects::settle(
            &mut self.effects,
            self.task.as_str(),
            &self.key,
            &settle,
            now().as_str(),
        )?];
        lines.extend(logged);
        append_all(shared, lines, None).await?;
        result
    }
}

fn door_refused(what: &str, failure: &DoorFailure) -> (String, Error) {
    (failure.reason.clone(), door_failed(what, failure, &[]))
}

fn teamd_failed(error: Error) -> (String, Error) {
    (error.to_string(), error)
}

type OpenedAs = fn(DoorRef) -> EventKind;

pub async fn open(
    shared: Arc<Shared>,
    request: ConversationOpenRequest,
    caller: Option<Arc<Hangup>>,
) -> Result<ConversationOpenAnswer, Error> {
    let name: String = request.name.chars().take(100).collect();
    if name.trim().is_empty() || name.contains('\n') {
        return Err(Error::from(DoorReason::ConversationRefused(
            "a conversation's name is one line that is not blank".to_owned(),
        )));
    }
    let (task, parent, event): (_, _, Option<OpenedAs>) = match request.kind {
        ConversationKind::Assistant => {
            if request.task.is_some() {
                return Err(conversation_refused(
                    "the assistant's conversation names no task",
                ));
            }
            (None, DoorChannel::Assistant, None)
        }
        ConversationKind::Task => (
            Some(task_of(request.task.as_deref())?),
            DoorChannel::Coordinator,
            Some(task_conversation),
        ),
        ConversationKind::Interview => (
            Some(task_of(request.task.as_deref())?),
            DoorChannel::Interview,
            Some(interview_conversation),
        ),
        ConversationKind::Topic => (
            Some(task_of(request.task.as_deref())?),
            DoorChannel::Topic,
            Some(interview_conversation),
        ),
    };
    if request.from.is_some() && request.kind != ConversationKind::Assistant {
        return Err(conversation_refused(
            "only the assistant's conversation opens from a message (--from)",
        ));
    }
    let from_message = request
        .from
        .as_deref()
        .map(|message| door_reference(message, "message", conversation_refused))
        .transpose()?;
    let Ok(_one_at_a_time) = tokio::time::timeout(OPENINGS_WAIT, shared.openings.lock()).await
    else {
        return Err(Error::from(DoorReason::ConversationRefused(format!(
            "another opening held the openings' turn for {} seconds, so this one is not made: open it again",
            OPENINGS_WAIT.as_secs()
        ))));
    };
    if let Some(task) = &task {
        let known = conversations(shared.as_ref(), task).await?;
        let logged = known.and_then(|known| match request.kind {
            ConversationKind::Task => known.conversation,
            ConversationKind::Interview | ConversationKind::Topic | ConversationKind::Assistant => {
                known.interview
            }
        });
        if let Some(logged) = logged {
            return Ok(ConversationOpenAnswer {
                conversation: logged.id().to_owned(),
                opened: false,
            });
        }
        let fence = if request.kind == ConversationKind::Task {
            POSTS
        } else {
            INTERVIEW_FENCE
        };
        lease_refusal(&shared, fence).await?;
    } else {
        lease_refusal(&shared, ASSISTANT_POSTS).await?;
    }
    let staged = Staged::write(&shared, name.as_bytes())?;
    let what = if task.is_some() {
        "team-thread"
    } else {
        "team-assistant"
    };
    scan(&shared, what, task.as_ref(), &staged.path, &[]).await?;
    drop(staged);
    let job = ConversationOpenJob {
        parent,
        name,
        from_message,
    };
    let (named, key) = match &task {
        Some(task) => (
            format!(
                "the opening of {task}'s {}",
                conversation_word(request.kind)
            ),
            door_act::task_opening(parent.name(), task.as_str(), kind_word(request.kind)),
        ),
        None => (
            "the opening of a thread under #assistant".to_owned(),
            door_act::assistant_opening(parent.name(), &random_hex()?),
        ),
    };
    let acted = Acted::claim(
        &shared,
        task.clone().unwrap_or_else(TaskId::team),
        key,
        caller.clone(),
    )
    .await?;
    let answered = run_within_for(&shared, &named, job, DEADLINE, caller.as_deref()).await;
    let opened = match answered {
        Ok(wire_door::ConversationOpenAnswer {
            failure: Some(failure),
            ..
        }) => Err(door_refused(&named, &failure)),
        Ok(wire_door::ConversationOpenAnswer {
            conversation: Some(conversation),
            failure: None,
        }) => Ok(conversation),
        Ok(wire_door::ConversationOpenAnswer {
            conversation: None,
            failure: None,
        }) => Err(door_refused(
            &named,
            &DoorFailure::new(
                DoorFailureClass::Bug,
                "the door's answer names no conversation",
            ),
        )),
        Err(error) => Err(teamd_failed(error)),
    };
    let logged = |conversation: DoorRef| {
        let line = task
            .as_ref()
            .zip(event)
            .map(|(task, event)| NewEvent::new(&now(), task, event(conversation.clone())));
        (conversation, line)
    };
    let conversation = acted.settled(&shared, opened.map(logged)).await?;
    Ok(ConversationOpenAnswer {
        conversation: conversation.id().to_owned(),
        opened: true,
    })
}

pub async fn archive(
    shared: Arc<Shared>,
    request: ConversationArchiveRequest,
) -> Result<ConversationArchiveAnswer, Error> {
    let conversation = door_reference(&request.conversation, "conversation", conversation_refused)?;
    lease_refusal(&shared, ARCHIVES).await?;
    let what = format!("the archive of conversation {}", conversation.id());
    let acted = Acted::claim(
        &shared,
        TaskId::team(),
        door_act::archiving(conversation.id(), &random_hex()?),
        None,
    )
    .await?;
    let answered = run(&shared, &what, ConversationArchiveJob { conversation }).await;
    let archived = match answered {
        Ok(wire_door::ConversationArchiveAnswer {
            failure: Some(failure),
            ..
        }) => Err(door_refused(&what, &failure)),
        Ok(answer) => Ok(answer.already),
        Err(error) => Err(teamd_failed(error)),
    };
    let already = acted
        .settled(&shared, archived.map(|already| (already, None)))
        .await?;
    Ok(ConversationArchiveAnswer { already })
}

fn door_reference(id: &str, what: &str, refused: fn(&str) -> Error) -> Result<DoorRef, Error> {
    if !discord_id(id) {
        return Err(refused(&format!("{id} is no Discord {what} id")));
    }
    DoorRef::discord(id)
}

fn task_conversation(conversation: DoorRef) -> EventKind {
    EventKind::from(Conversation {
        conversation,
        note: None,
    })
}

fn interview_conversation(conversation: DoorRef) -> EventKind {
    EventKind::from(InterviewConversation {
        conversation,
        note: None,
    })
}

fn kind_word(kind: ConversationKind) -> &'static str {
    match kind {
        ConversationKind::Task => "task",
        ConversationKind::Interview => "interview",
        ConversationKind::Topic => "topic",
        ConversationKind::Assistant => "assistant",
    }
}

fn conversation_word(kind: ConversationKind) -> &'static str {
    match kind {
        ConversationKind::Task => "thread",
        ConversationKind::Interview | ConversationKind::Topic => "interview thread",
        ConversationKind::Assistant => "thread under #assistant",
    }
}

fn named(to: PostTo, task: &TaskId) -> String {
    match to {
        PostTo::Coordinator => "#coordinator".to_owned(),
        PostTo::Assistant => "#assistant".to_owned(),
        PostTo::Task => format!("{task}'s thread"),
        PostTo::Interview => format!("{task}'s interview thread"),
    }
}

async fn place(shared: &Shared, request: &PostRequest, task: TaskId) -> Result<Place, Error> {
    match request.to {
        PostTo::Coordinator | PostTo::Assistant => {
            let channel = if request.to == PostTo::Coordinator {
                DoorChannel::Coordinator
            } else {
                DoorChannel::Assistant
            };
            Ok(Place {
                task,
                door: DoorPlace::Channel(channel),
                target: channel.name().to_owned(),
                kind: None,
                conversation: None,
            })
        }
        PostTo::Task | PostTo::Interview => {
            let known = conversations(shared, &task).await?;
            let (conversation, kind, missing) = if request.to == PostTo::Task {
                (
                    known.and_then(|known| known.conversation),
                    AttachmentPostedConversationKind::Task,
                    format!(
                        "{task} has no Discord thread in the ledger; team conversation open {task} opens one"
                    ),
                )
            } else {
                (
                    known.and_then(|known| known.interview),
                    AttachmentPostedConversationKind::Interview,
                    format!(
                        "{task} has no interview thread in the ledger; team conversation open {task} --interview opens one"
                    ),
                )
            };
            let conversation = conversation.ok_or_else(|| refused(&missing))?;
            Ok(Place {
                target: conversation.id().to_owned(),
                door: DoorPlace::Conversation(conversation.clone()),
                kind: Some(kind),
                conversation: Some(conversation),
                task,
            })
        }
    }
}

fn task_of(task: Option<&str>) -> Result<TaskId, Error> {
    let task = task.ok_or_else(|| refused("the post names its task"))?;
    let parsed = TaskId::new(task)?;
    if parsed.is_team() {
        return Err(refused(&format!("{task} names no task")));
    }
    Ok(parsed)
}

pub(crate) fn refused(why: &str) -> Error {
    Error::from(DoorReason::PostRefused(why.to_owned()))
}

fn conversation_refused(why: &str) -> Error {
    Error::from(DoorReason::ConversationRefused(why.to_owned()))
}

pub(crate) async fn on_lease(shared: &Arc<Shared>, judge: fn(&dyn Platform) -> Holds) -> Holds {
    let platform = Arc::clone(&shared.platform);
    tokio::task::spawn_blocking(move || judge(platform.as_ref()))
        .await
        .unwrap_or(Holds::Unread)
}

pub(crate) async fn lease_refusal(shared: &Arc<Shared>, does: &'static str) -> Result<(), Error> {
    let platform = Arc::clone(&shared.platform);
    let refusal =
        tokio::task::spawn_blocking(move || fence::lease_refusal(platform.as_ref(), does))
            .await
            .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?;
    refusal.map_or(Ok(()), |reason| Err(Error::from(reason)))
}

async fn post_checks(
    shared: &Arc<Shared>,
    task: &TaskId,
    (file, text): (&Path, &StagedText),
    (given, attached): (&[PathBuf], &[StagedAttachment]),
) -> Result<(), Error> {
    let mut arguments: Vec<OsString> = vec![
        task.as_str().into(),
        "--file".into(),
        file.into(),
        text.real.as_os_str().to_owned(),
        text.copy.path.as_os_str().to_owned(),
    ];
    for (path, image) in given.iter().zip(attached) {
        arguments.extend([
            "--attach".into(),
            path.into(),
            image.real.as_os_str().to_owned(),
        ]);
    }
    let shown = format!("{POST_CHECKS} {task}");
    let said = bounded(shared, POST_CHECKS, arguments, (shown, CHECKS_LIMIT)).await?;
    match said {
        Ok(_) => Ok(()),
        Err(said) => Err(refused(&said)),
    }
}

pub(crate) async fn registry(
    shared: &Arc<Shared>,
) -> Result<Result<team_model::registry::Registry, String>, Error> {
    let home = shared.platform.team_home()?;
    let running = Arc::clone(&shared.platform);
    let read = tokio::task::spawn_blocking(move || {
        team_platform::config::registry(running.as_ref(), &home)
    })
    .await
    .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?;
    Ok(read.map_err(|error| error.to_string()))
}

pub(crate) async fn bounded(
    shared: &Arc<Shared>,
    program: &str,
    arguments: Vec<OsString>,
    (shown, limit): (String, Duration),
) -> Result<Result<String, String>, Error> {
    let home = shared.platform.team_home()?;
    let mut spec = ProcessSpec::new(shared.code.join(program)).args(arguments);
    spec.environment = vec![("TEAM_HOME".into(), home.into_os_string())];
    spec.unset_environment = vec!["AGENT_TEAM_ROLE".into(), "AGENT_TEAM_TASK".into()];
    spec.stdin = Stdio::Null;
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let running = Arc::clone(&shared.platform);
    let finished = tokio::task::spawn_blocking(move || {
        let child = running.spawn(&spec)?;
        running.finish(child, Some(limit))
    })
    .await
    .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))?;
    match finished.status {
        None => Err(Error::from(PlatformReason::CommandTimedOut {
            command: shown,
            limit,
        })),
        Some(status) if status.success() => Ok(Ok(finished.stdout)),
        Some(status) => {
            let said = finished.stderr.trim();
            Ok(Err(if said.is_empty() {
                status.code().map_or_else(
                    || format!("{program} was ended by a signal and said nothing"),
                    |code| format!("{program} exited {code} and said nothing"),
                )
            } else {
                said.to_owned()
            }))
        }
    }
}

async fn scan(
    shared: &Arc<Shared>,
    what: &str,
    task: Option<&TaskId>,
    file: &Path,
    names: &[String],
) -> Result<(), Error> {
    let staged = if names.is_empty() {
        None
    } else {
        let mut listed = names.join("\n");
        listed.push('\n');
        Some(Staged::write(shared, listed.as_bytes())?)
    };
    let mut files = vec![file];
    if let Some(staged) = &staged {
        files.push(&staged.path);
    }
    scan_files(shared, what, task, &files).await
}

pub(crate) async fn scan_files(
    shared: &Arc<Shared>,
    what: &str,
    task: Option<&TaskId>,
    files: &[&Path],
) -> Result<(), Error> {
    let mut arguments: Vec<OsString> = vec!["--what".into(), what.into()];
    if let Some(task) = task {
        arguments.extend(["--task".into(), task.as_str().into()]);
    }
    for file in files {
        arguments.extend(["--file".into(), file.as_os_str().to_owned()]);
    }
    let shown = format!("{SCANNER} --what {what}");
    match bounded(shared, SCANNER, arguments, (shown, SCAN_LIMIT)).await? {
        Ok(_) => Ok(()),
        Err(said) => Err(refused(&said)),
    }
}

pub(crate) async fn run<J: DoorJobType>(
    shared: &Shared,
    what: &str,
    job: J,
) -> Result<J::Answer, Error> {
    run_within(shared, what, job, DEADLINE).await
}

pub(crate) async fn run_within<J: DoorJobType>(
    shared: &Shared,
    what: &str,
    job: J,
    wait: Duration,
) -> Result<J::Answer, Error> {
    run_within_for(shared, what, job, wait, None).await
}

async fn run_within_for<J: DoorJobType>(
    shared: &Shared,
    what: &str,
    job: J,
    wait: Duration,
    caller: Option<&Hangup>,
) -> Result<J::Answer, Error> {
    let request = doors::Request {
        door: DoorKind::Discord,
        what: what.to_owned(),
        work: job.into(),
        wait,
    };
    let result = shared.doors.run_for(request, caller).await?;
    let failure = result
        .0
        .get("failure")
        .cloned()
        .and_then(|failure| serde_json::from_value::<DoorFailure>(failure).ok());
    serde_json::from_value(Value::Object(result.0)).map_err(|error| match failure {
        Some(failure) => door_failed(what, &failure, &[]),
        None => Error::from(DoorReason::AnswerUnreadable {
            what: what.to_owned(),
            cause: error.to_string(),
        }),
    })
}

pub async fn conversations(
    shared: &Shared,
    task: &TaskId,
) -> Result<Option<TaskConversations>, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::Conversations {
            task: task.as_str().to_owned(),
            reply,
        })
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

async fn append_one(
    shared: &Shared,
    event: NewEvent,
    hangup: Option<Arc<Hangup>>,
) -> Result<(), Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    let request = Request {
        writer: WRITER.to_owned(),
        event,
        wait: Some(APPEND_WAIT),
        key: None,
    };
    shared
        .jobs
        .send(Job::Append(request, hangup, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?.map(|_| ())
}

pub(crate) async fn claim(shared: &Shared, event: NewEvent) -> Result<Token, Error> {
    claim_for(shared, event, None).await
}

async fn claim_for(
    shared: &Shared,
    event: NewEvent,
    hangup: Option<Arc<Hangup>>,
) -> Result<Token, Error> {
    let acting = shared.acting.begin()?;
    append_one(shared, event, hangup).await?;
    Ok(acting)
}

pub(crate) async fn claim_all(shared: &Shared, events: Vec<NewEvent>) -> Result<Token, Error> {
    let acting = shared.acting.begin()?;
    append_all(shared, events, None).await?;
    Ok(acting)
}

pub(crate) async fn append_all(
    shared: &Shared,
    events: Vec<NewEvent>,
    key: Option<&str>,
) -> Result<Batched, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    let batch = Batch {
        writer: WRITER.to_owned(),
        events,
        wait: Some(APPEND_WAIT),
        key: key.map(str::to_owned),
    };
    shared
        .jobs
        .send(Job::AppendAll(batch, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

pub(crate) fn now() -> Ts {
    Ts::at_second(SystemClock.now().as_second())
}

pub(crate) fn random_hex() -> Result<String, Error> {
    let mut bytes = [0_u8; 4];
    getrandom::fill(&mut bytes).map_err(|error| {
        Error::from(PlatformReason::RandomBytesUnavailable {
            what: "a post's id".to_owned(),
            cause: error.to_string(),
        })
    })?;
    Ok(bytes.iter().map(|byte| format!("{byte:02x}")).collect())
}

#[cfg(test)]
mod tests {
    use team_api::client::PACE;
    use team_core::door::{ANSWER_GRACE, DEADLINE};

    #[test]
    fn a_client_waits_out_an_openings_door_job_before_it_says_it_got_no_answer() {
        assert!(PACE.job_ends >= DEADLINE + ANSWER_GRACE);
    }
}
