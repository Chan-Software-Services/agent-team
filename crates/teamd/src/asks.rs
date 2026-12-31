use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use serde_json::{Number, Value, json};
use team_api::door::{
    self as wire_door, DoorChannel, DoorFailure, DoorFailureClass, DoorMentions, DoorPlace,
    PlaceRole, PostJob, PostSection, ReadSourceJob, SourceAnswer,
};
use team_api::wire::{AnswerAskAnswer, AnswerAskRequest, AskAnswer, AskRequest, PushDue};
use team_core::door::DEADLINE;
use team_core::items;
use team_core::items::owes::{TEAM_ASK_KEY, team_ask_key};
use team_core::items::pictures::{self, Pictured};
use team_core::writer::Batched;
use team_core::{effects, ledger};
use team_model::authority::{Principal, SessionKind};
use team_model::chain::sha256_hex;
use team_model::effect::{EffectKey, EffectKind, Effects};
use team_model::error::{DoorReason, Error, ItemReason, WordReason};
use team_model::event::{
    Answered as AnsweredEvent, Asked, AttachmentPosted, AttachmentPostedConversationKind,
    ItemClosed, ItemNumbered, ItemOpened, ItemSurfaced, ItemSurfacedPlace, NewEvent, Question,
    Resumed,
};
use team_model::ids::{ActKey, AskId, CallId, DoorRef, ItemId, TEAM_TASK, TaskId, Ts, WordId};
use team_model::lease::{ANSWERS, POSTS};
use team_model::lifecycle::{Status, TABLE};
use team_model::preference::ASK_PREFIX;
use team_model::verify::{self, Bound, ReadKind, Role, Since, SourceRead, Stage, WordContext};
use team_platform::files::FileKind;

use crate::api::Shared;
use crate::ask_consults;
use crate::inbox;
use crate::owes;
use crate::posts::{
    self, Failure, WRITER, append_all, door_failed, lease_refusal, now, run, run_within,
    scan_files, went,
};
use crate::staged::{self, HardLinks, Staged, StagedAttachment};

const RECORDS_TEXT: &str = "The consult records this ask cites:";

pub fn worker_refusal(sender: &Principal, does: &str) -> Result<(), Error> {
    let Principal::Session {
        kind: SessionKind::Work,
        role,
        ..
    } = sender
    else {
        return Ok(());
    };
    let article = if role.word().starts_with(['a', 'e', 'i', 'o', 'u']) {
        "an"
    } else {
        "a"
    };
    Err(Error::from(ItemReason::AskRefused(format!(
        "{article} {role} session {does}: that is the coordinator's; send it your message"
    ))))
}

pub async fn ask(shared: Arc<Shared>, request: AskRequest) -> Result<AskAnswer, Error> {
    if request.task == TEAM_TASK {
        return team_ask(shared, request).await;
    }
    let task = task_of(&request.task, ask_refused)?;
    let id = ask_id(&request.id, ask_refused)?;
    if let Some(role) = &request.from
        && (role.is_empty() || !role.bytes().all(|byte| byte.is_ascii_lowercase()))
    {
        return Err(ask_refused(&format!(
            "--from names a role in lower-case letters, not {role}"
        )));
    }
    if request
        .tickets
        .iter()
        .any(|ticket| ticket.len() != 2 || !ticket.bytes().all(|byte| byte.is_ascii_digit()))
    {
        return Err(ask_refused(
            "--tickets takes two-digit ticket numbers joined by commas, as 03,04",
        ));
    }
    let call = call_of(&request)?;
    let once = format!("ask-{call}");
    let what = format!("{task}'s ask {id}");
    if let Some(messages) = posts::sent_before(&shared, &task, &once, &what).await? {
        return asked_before(&task, id, &messages);
    }
    let events = events_of(&shared, &task).await?;
    open(&task, &events, ask_refused)?;
    if items::is_topic(&events) {
        return Err(ask_refused(&format!(
            "{task} is a topic: its questions are its own, in its thread"
        )));
    }
    let conversation = posts::conversations(&shared, &task)
        .await?
        .and_then(|known| known.conversation)
        .ok_or_else(|| {
            ask_refused(&format!(
                "{task} has no Discord thread in the ledger; team conversation open {task} opens one"
            ))
        })?;
    let file = &request.file;
    let raw = std::fs::read(file)
        .ok()
        .filter(|_| file.is_file())
        .ok_or_else(|| ask_refused(&format!("no file to ask: {}", file.display())))?;
    let mut question = items::question_text(&String::from_utf8_lossy(&raw));
    if question.is_empty() {
        return Err(ask_refused(&format!(
            "nothing to ask: {} is blank",
            file.display()
        )));
    }
    let consulted = ask_consults::check(&shared, Some(&task), &id, &question, &events).await?;
    question = consulted.text.clone();
    let script = match &request.script {
        None => None,
        Some(script) => {
            let (real, sha256) = hashed(&shared, &task, &events, script)?;
            question = items::with_script(&question, &real, &sha256);
            Some((real, sha256))
        }
    };
    let pictured = pictures::read(&question, wire_door::MAX_FILES, |named| {
        picture_file(&shared, named)
    })
    .map_err(|faults| {
        let faults: Vec<String> = faults.iter().map(ToString::to_string).collect();
        ask_refused(&faults.join("; "))
    })?
    .map(|mut pictured| {
        pictured.first.pictures.extend_from_slice(&request.attach);
        pictured
    });
    if let Some(pictured) = &pictured {
        question = pictured.text.clone();
    }
    let ops = request.from.as_deref() == Some("ops");
    let line = if ops {
        items::ops_line(&question, &task)
    } else {
        items::first_line(&question)
    };
    let (script, sha256) = script
        .map(|(real, sha256)| (real.to_string_lossy().into_owned(), sha256))
        .unzip();
    let mut asked = Asked {
        id: id.clone(),
        text: line.clone(),
        message: None,
        script,
        sha256,
        tickets: (!request.tickets.is_empty())
            .then(|| request.tickets.iter().map(|ticket| json!(ticket)).collect()),
        note: None,
    };
    let mut asked_by = request.from.as_ref().map(|role| Question {
        role: role.clone(),
        text: (!ops).then(|| question.clone()),
        chars: ops.then(|| Number::from(question.chars().count())),
        message: None,
        report_id: None,
        report_kind: None,
        report_session: None,
        note: None,
    });
    let checked_at = now();
    asked_by
        .iter()
        .map(|question| NewEvent::new(&checked_at, &task, question.clone()))
        .chain([NewEvent::new(&checked_at, &task, asked.clone())])
        .chain(ask_consults::lines(&consulted.cited, &checked_at))
        .try_for_each(|event| ledger::contracted(&event, WRITER).map(|_| ()))?;
    let images = images_of(pictured.as_ref(), &request.attach);
    let mut attachments = staged::attachments(&shared, &images, HardLinks::Any).await?;
    let recorded = attachments.len();
    attachments.extend(consulted.records);
    lease_refusal(&shared, POSTS).await?;
    let ping = items::ping(&task, conversation.id(), &line);
    let staged_question = Staged::write(&shared, format!("{question}\n").as_bytes())?;
    let staged_ping = Staged::write(&shared, format!("{ping}\n").as_bytes())?;
    let names: Vec<String> = attachments
        .iter()
        .map(|attached| attached.name.clone())
        .collect();
    let staged_names = if names.is_empty() {
        None
    } else {
        Some(Staged::write(
            &shared,
            format!("{}\n", names.join("\n")).as_bytes(),
        )?)
    };
    let mut scanned = vec![staged_question.path.as_path(), staged_ping.path.as_path()];
    if let Some(staged) = &staged_names {
        scanned.push(&staged.path);
    }
    scan_files(&shared, "team-ask", Some(&task), &scanned).await?;
    drop((staged_question, staged_ping, staged_names));

    let key = EffectKey {
        effect: EffectKind::DoorPost.into(),
        target: conversation.id().to_owned(),
        key: once,
    };
    let mut effects = shared.snapshot.borrow().effects.as_ref().clone();
    let Some(_acting) = posts::claim_once(&shared, &mut effects, &task, &key).await? else {
        return match posts::sent_before(&shared, &task, &key.key, &what).await? {
            Some(messages) => asked_before(&task, id, &messages),
            None => Err(Error::from(DoorReason::CallIdOthers(call.to_string()))),
        };
    };

    let thread = format!("the post to {task}'s thread");
    let (opening, followed_by) = sections(&question, pictured.as_ref(), &attachments);
    let has_later_sections = !followed_by.is_empty();
    let mut posted = post(
        &shared,
        (&thread, StagedAttachment::deadline(&attachments)),
        PostJob {
            place: DoorPlace::Conversation(conversation.clone()),
            text: opening.text,
            attachments: opening.attachments,
            mentions: DoorMentions::Users,
            mention_owner: false,
            flags: 0,
            followed_by,
        },
    )
    .await;
    if has_later_sections {
        posted.require_sectioned();
    }
    let mut attached = Vec::new();
    if let Some(answer) = &posted.answer {
        for image in answer.attachments.iter().take(recorded) {
            attached.push(AttachmentPosted {
                conversation_kind: AttachmentPostedConversationKind::Task,
                conversation: conversation.clone(),
                message: image.message.clone(),
                file: image.name.clone(),
                note: None,
            });
        }
    }
    let question_ids = posted.messages();
    if let Some(failure) = &posted.failure {
        let error = failure.error(&thread, &question_ids);
        settle(
            &shared,
            &task,
            &key,
            &mut effects,
            Some(failure),
            &question_ids,
            attached,
        )
        .await?;
        return Err(error);
    }
    let first = posted
        .answer
        .as_ref()
        .and_then(|answer| answer.messages.first())
        .cloned()
        .ok_or_else(|| Error::from(DoorReason::AnswerNamesNoMessage(thread.to_string())))?;

    let coordinator = "the post to #coordinator";
    let pinged = post(
        &shared,
        (coordinator, DEADLINE),
        PostJob {
            place: DoorPlace::Channel(DoorChannel::Coordinator),
            text: ping,
            attachments: Vec::new(),
            mentions: DoorMentions::Users,
            mention_owner: true,
            flags: 0,
            followed_by: Vec::new(),
        },
    )
    .await;
    let ping_ref = pinged
        .answer
        .as_ref()
        .and_then(|answer| answer.messages.first())
        .cloned();
    let ping_ids = pinged.messages();
    if let Some(failure) = pinged.failure {
        let error = failure.error(coordinator, &ping_ids);
        settle(
            &shared,
            &task,
            &key,
            &mut effects,
            Some(&failure),
            &question_ids,
            attached,
        )
        .await?;
        return Err(Error::from(ItemReason::AskNotLogged(format!(
            "{error}; the question is posted in {task}'s thread as {}, but the ping in #coordinator was not, so nothing is logged",
            question_ids.join(" ")
        ))));
    }
    let ping_ref = ping_ref
        .ok_or_else(|| Error::from(DoorReason::AnswerNamesNoMessage(coordinator.to_string())))?;

    let ts = now();
    let item = ItemId::ask(&task, &id, &ts)?;
    if let Some(question) = asked_by.as_mut().filter(|_| ops) {
        question.message = Some(first.clone());
    }
    asked.message = Some(first);
    let mut lines: Vec<NewEvent> = asked_by
        .map(|question| NewEvent::new(&ts, &task, question))
        .into_iter()
        .chain([NewEvent::new(&ts, &task, asked)])
        .collect();
    lines.extend(ask_consults::lines(&consulted.cited, &ts));
    let question_refs: Vec<DoorRef> = posted
        .answer
        .as_ref()
        .map(|answer| answer.messages.clone())
        .unwrap_or_default();
    for (place, messages) in [
        (ItemSurfacedPlace::Conversation, question_refs.clone()),
        (ItemSurfacedPlace::Coordinator, vec![ping_ref.clone()]),
    ] {
        lines.push(NewEvent::new(
            &ts,
            &task,
            ItemSurfaced::new(item.clone(), place, messages),
        ));
    }
    let mut sent = question_refs;
    sent.push(ping_ref.clone());
    lines.push(effects::settle_posted(
        &mut effects,
        task.as_str(),
        &key,
        &effects::Settle::Done,
        &sent,
        ts.as_str(),
    )?);
    lines.extend(
        attached
            .into_iter()
            .map(|line| NewEvent::new(&ts, &task, line)),
    );
    let batched = append_all(&shared, lines, None).await?;
    Ok(AskAnswer {
        task: task.to_string(),
        id,
        question: question_ids,
        ping: ping_ref.id().to_owned(),
        item: None,
        push: push_due(&batched),
    })
}

async fn team_ask(shared: Arc<Shared>, request: AskRequest) -> Result<AskAnswer, Error> {
    let id = ask_id(&request.id, ask_refused)?;
    if request.from.is_some()
        || request.script.is_some()
        || !request.tickets.is_empty()
        || !request.attach.is_empty()
    {
        return Err(ask_refused(
            "an ask of the team's takes only --file: --from, --script, --tickets and --attach are a task's",
        ));
    }
    let call = call_of(&request)?;
    let once = format!("ask-{call}");
    let what = format!("the team's ask {id}");
    let team = TaskId::team();
    if let Some(messages) = posts::sent_before(&shared, &team, &once, &what).await? {
        return team_asked_before(&shared, id, &what, &messages).await;
    }
    let file = &request.file;
    let raw = std::fs::read(file)
        .ok()
        .filter(|_| file.is_file())
        .ok_or_else(|| ask_refused(&format!("no file to ask: {}", file.display())))?;
    let question = items::question_text(&String::from_utf8_lossy(&raw));
    if question.is_empty() {
        return Err(ask_refused(&format!(
            "nothing to ask: {} is blank",
            file.display()
        )));
    }
    let consulted = ask_consults::check(&shared, None, &id, &question, &[]).await?;
    let question = consulted.text.clone();
    let line = items::first_line(&question);
    if line.contains(" | ") {
        return Err(ask_refused(
            "the question's first line holds ' | ', which the request's text cannot: reword it",
        ));
    }
    let key = team_ask_key(&id);
    owes::unasked(&shared, &key).await?;
    lease_refusal(&shared, POSTS).await?;
    let staged = Staged::write(&shared, format!("{question}\n").as_bytes())?;
    scan_files(&shared, "team-ask", None, &[staged.path.as_path()]).await?;
    drop(staged);
    let attachments = consulted.records;

    let effect = EffectKey {
        effect: EffectKind::DoorPost.into(),
        target: DoorChannel::Coordinator.name().to_owned(),
        key: once,
    };
    let mut effects = shared.snapshot.borrow().effects.as_ref().clone();
    let Some(_acting) = posts::claim_once(&shared, &mut effects, &team, &effect).await? else {
        return match posts::sent_before(&shared, &team, &effect.key, &what).await? {
            Some(messages) => team_asked_before(&shared, id, &what, &messages).await,
            None => Err(Error::from(DoorReason::CallIdOthers(call.to_string()))),
        };
    };
    let coordinator = "the post to #coordinator";
    let posted = post(
        &shared,
        (coordinator, StagedAttachment::deadline(&attachments)),
        PostJob {
            place: DoorPlace::Channel(DoorChannel::Coordinator),
            text: question,
            attachments: attachments.iter().map(StagedAttachment::for_door).collect(),
            mentions: DoorMentions::Users,
            mention_owner: true,
            flags: 0,
            followed_by: Vec::new(),
        },
    )
    .await;
    let ids = posted.messages();
    if let Some(failure) = &posted.failure {
        let error = failure.error(coordinator, &ids);
        settle(
            &shared,
            &team,
            &effect,
            &mut effects,
            Some(failure),
            &ids,
            Vec::new(),
        )
        .await?;
        return Err(error);
    }
    let messages: Vec<DoorRef> = posted
        .answer
        .as_ref()
        .map(|answer| answer.messages.clone())
        .unwrap_or_default();
    let first = messages
        .first()
        .cloned()
        .ok_or_else(|| Error::from(DoorReason::AnswerNamesNoMessage(coordinator.to_string())))?;
    let settled = effects::settle_posted(
        &mut effects,
        TEAM_TASK,
        &effect,
        &effects::Settle::Done,
        &messages,
        now().as_str(),
    )?;
    let owe = owes::ask(
        &shared,
        owes::Asking {
            key,
            text: line,
            place: format!("Discord {}", first.id()),
            messages,
            after: std::iter::once(settled)
                .chain(ask_consults::lines(&consulted.cited, &now()))
                .collect(),
        },
    )
    .await?;
    Ok(AskAnswer {
        task: TEAM_TASK.to_owned(),
        id,
        question: ids,
        ping: first.id().to_owned(),
        item: Some(owe.hex().to_owned()),
        push: None,
    })
}

fn call_of(request: &AskRequest) -> Result<CallId, Error> {
    match &request.call {
        Some(call) => CallId::new(call.as_str()),
        None => posts::fresh_call(),
    }
}

fn asked_before(task: &TaskId, id: String, messages: &[DoorRef]) -> Result<AskAnswer, Error> {
    let Some((ping, question)) = messages.split_last() else {
        return Err(Error::from(DoorReason::AnswerNamesNoMessage(format!(
            "{task}'s ask {id}"
        ))));
    };
    Ok(AskAnswer {
        task: task.to_string(),
        id,
        question: question
            .iter()
            .map(|message| message.id().to_owned())
            .collect(),
        ping: ping.id().to_owned(),
        item: None,
        push: None,
    })
}

async fn team_asked_before(
    shared: &Arc<Shared>,
    id: String,
    what: &str,
    messages: &[DoorRef],
) -> Result<AskAnswer, Error> {
    let Some(first) = messages.first() else {
        return Err(Error::from(DoorReason::AnswerNamesNoMessage(
            what.to_owned(),
        )));
    };
    let posted = serde_json::to_value(messages).unwrap_or(Value::Null);
    let events = events_of(shared, &TaskId::team()).await?;
    let item = events
        .iter()
        .find(|event| {
            event.get("event").and_then(Value::as_str) == Some(ItemSurfaced::KIND)
                && event.get("place").and_then(Value::as_str) == Some("coordinator")
                && event.get("messages") == Some(&posted)
        })
        .and_then(|event| event.get("item").and_then(Value::as_str))
        .ok_or_else(|| {
            Error::from(ItemReason::AskLineUnreadable(format!(
                "{what} was posted as {}, and no item-surfaced line names it",
                first.id()
            )))
        })?;
    Ok(AskAnswer {
        task: TEAM_TASK.to_owned(),
        id,
        question: messages
            .iter()
            .map(|message| message.id().to_owned())
            .collect(),
        ping: first.id().to_owned(),
        item: Some(item.rsplit('/').next().unwrap_or_default().to_owned()),
        push: None,
    })
}

struct Posted {
    answer: Option<wire_door::PostAnswer>,
    failure: Option<Failure>,
}

impl Posted {
    fn messages(&self) -> Vec<String> {
        self.answer
            .iter()
            .flat_map(|answer| &answer.messages)
            .map(|message| message.id().to_owned())
            .collect()
    }

    fn require_sectioned(&mut self) {
        let sectioned = self.answer.as_ref().is_some_and(|answer| answer.sectioned);
        if self.failure.is_none() && !sectioned {
            self.failure = Some(Failure::Door(DoorFailure::new(
                DoorFailureClass::Bug,
                "the door did not say it posted the sections after the first, so the door service is older than teamd",
            )));
        }
    }
}

fn picture_file(shared: &Shared, named: &str) -> Option<PathBuf> {
    let path = match named.strip_prefix("~/") {
        Some(rest) => PathBuf::from(std::env::var_os("HOME")?).join(rest),
        None => PathBuf::from(named),
    };
    let is_file = path.is_absolute()
        && shared
            .platform
            .file_state(&path)
            .ok()
            .flatten()
            .is_some_and(|state| state.kind == FileKind::File);
    is_file.then_some(path)
}

fn images_of(pictured: Option<&Pictured>, attach: &[PathBuf]) -> Vec<PathBuf> {
    let Some(pictured) = pictured else {
        return attach.to_vec();
    };
    std::iter::once(&pictured.first)
        .chain(&pictured.followed_by)
        .flat_map(|section| &section.pictures)
        .cloned()
        .collect()
}

fn sections(
    question: &str,
    pictured: Option<&Pictured>,
    staged: &[StagedAttachment],
) -> (PostSection, Vec<PostSection>) {
    let mut files = staged.iter().map(StagedAttachment::for_door);
    let Some(pictured) = pictured else {
        let whole = PostSection {
            text: question.to_owned(),
            attachments: files.collect(),
        };
        return (whole, Vec::new());
    };
    let mut section = |text: &str, count: usize| PostSection {
        text: text.to_owned(),
        attachments: files.by_ref().take(count).collect(),
    };
    let opening = section(&pictured.first.text, pictured.first.pictures.len());
    let mut followed_by: Vec<PostSection> = pictured
        .followed_by
        .iter()
        .map(|next| section(&next.text, next.pictures.len()))
        .collect();
    let records: Vec<_> = files.collect();
    if !records.is_empty() {
        followed_by.push(PostSection {
            text: RECORDS_TEXT.to_owned(),
            attachments: records,
        });
    }
    (opening, followed_by)
}

impl Failure {
    fn error(&self, what: &str, messages: &[String]) -> Error {
        match self {
            Failure::Door(failure) => door_failed(what, failure, messages),
            Failure::Teamd(error) => error.clone(),
        }
    }
}

async fn post(shared: &Shared, (what, deadline): (&str, Duration), job: PostJob) -> Posted {
    match run_within(shared, what, job, deadline).await {
        Ok(answer) => Posted {
            failure: answer.failure.clone().map(Failure::Door),
            answer: Some(answer),
        },
        Err(error) => Posted {
            answer: None,
            failure: Some(Failure::Teamd(error)),
        },
    }
}

async fn settle(
    shared: &Shared,
    task: &TaskId,
    key: &EffectKey,
    effects: &mut Effects,
    failure: Option<&Failure>,
    messages: &[String],
    attached: Vec<AttachmentPosted>,
) -> Result<Batched, Error> {
    let ts = now();
    let settle = match failure {
        None => effects::Settle::Done,
        Some(failure) => effects::Settle::Failed(went(&failure.reason(), messages)),
    };
    let mut lines = vec![effects::settle(
        effects,
        task.as_str(),
        key,
        &settle,
        ts.as_str(),
    )?];
    lines.extend(
        attached
            .into_iter()
            .map(|line| NewEvent::new(&ts, task, line)),
    );
    append_all(shared, lines, None).await
}

fn hashed(
    shared: &Shared,
    task: &TaskId,
    events: &[Value],
    script: &Path,
) -> Result<(PathBuf, String), Error> {
    let missing = || ask_refused(&format!("no script to ask about: {}", script.display()));
    if !script.is_file() {
        return Err(missing());
    }
    let real = std::fs::canonicalize(script).map_err(|_| missing())?;
    let bytes = std::fs::read(&real).map_err(|_| missing())?;
    let home = std::env::var("HOME").unwrap_or_default();
    let mut places: Vec<PathBuf> = items::open_worktrees(events, &home)
        .into_iter()
        .map(PathBuf::from)
        .filter(|worktree| worktree.is_dir())
        .filter_map(|worktree| std::fs::canonicalize(worktree).ok())
        .collect();
    let task_dir = shared
        .platform
        .team_home()?
        .join("tasks")
        .join(task.as_str());
    places.push(std::fs::canonicalize(&task_dir).unwrap_or(task_dir));
    if !places
        .iter()
        .any(|place| real.starts_with(place) && real != *place)
    {
        let shown: Vec<String> = places
            .iter()
            .map(|place| place.display().to_string())
            .collect();
        return Err(ask_refused(&format!(
            "{} is not under {task}'s worktrees or its task directory, so team-run-approved would never run it: {}",
            script.display(),
            shown.join(", ")
        )));
    }
    Ok((real, sha256_hex(&bytes)))
}

pub async fn answer(
    shared: Arc<Shared>,
    request: AnswerAskRequest,
) -> Result<AnswerAskAnswer, Error> {
    let message = request.message.as_str();
    if !discord_id(message) {
        return Err(answer_refused(&format!(
            "{message} is not a Discord message id, so it is not Daniel's answer"
        )));
    }
    if request.channel.is_some() && request.item.is_some() {
        return Err(answer_refused(
            "an answer by number is read from #coordinator alone; for an ask answered in #assistant, give its task and id (team for an ask of the team's own): team answer T<n>|team <id> <message id> --channel <channel id>",
        ));
    }
    if request.item.is_none() && request.task.as_deref() == Some(TEAM_TASK) {
        let id = ask_id(request.id.as_deref().unwrap_or_default(), answer_refused)?;
        return team_answer(&shared, &id, request).await;
    }
    let (task, id) = match request.item {
        Some(number) => match answered_by_number(&shared, number, message).await? {
            Some(found) => found,
            None => {
                let events = events_of(&shared, &TaskId::team()).await?;
                let reference = DoorRef::discord(message)?;
                if let Some(id) = team_answered_by_number(&events, number, &reference) {
                    return team_answer(&shared, &id, request).await;
                }
                match numbered(&shared, number, message).await? {
                    Numbered::Ask(task, id) => (task, id),
                    Numbered::Team(id) => {
                        return team_answer(&shared, &id, request).await;
                    }
                }
            }
        },
        None => (
            task_of(request.task.as_deref().unwrap_or_default(), answer_refused)?,
            ask_id(request.id.as_deref().unwrap_or_default(), answer_refused)?,
        ),
    };
    unlisted(&task, &id, message)?;
    let reference = DoorRef::discord(message)?;
    let act = ActKey::answer(&task, &AskId::new(&id)?, &reference);
    let events = events_of(&shared, &task).await?;
    if let Some(answer) = logged_answer(&events, &act, &task, &id, &reference, request.item)? {
        return Ok(answer);
    }
    open(&task, &events, answer_refused)?;
    let asked = asked_of(&task, &id, &events)?.clone();
    if items::answered_from(&events, &id, message) {
        return Err(answer_refused(&format!(
            "{task} already logged answered id={id} from Discord message {message}"
        )));
    }
    let script = asked.get("script").is_some();
    if request.channel.is_some() {
        let never = "a plan approval and a script's yes count only in the task's thread or #coordinator, never #assistant";
        if id == "plan" {
            return Err(answer_refused(&format!(
                "{task}'s plan is a plan approval: {never}"
            )));
        }
        if script {
            return Err(answer_refused(&format!(
                "{task}'s {id} asks for a script's yes: {never}"
            )));
        }
    }
    lease_refusal(&shared, ANSWERS).await?;
    let conversations = items::conversations(&events)
        .into_iter()
        .filter_map(|conversation| DoorRef::discord(conversation).ok())
        .collect::<Vec<_>>();
    let kind = if script {
        ReadKind::ScriptYes
    } else {
        ReadKind::Answer
    };
    let verified = heard(
        &shared,
        Heard {
            reference: &reference,
            channel: request.channel.as_deref(),
            conversations,
            kind,
            since: since(&task, &id, &asked)?,
            target: format!("{task} ask {id}"),
        },
    )
    .await?
    .content;
    let text = answer_text(&verified, request.item, (&task, &id, &reference))?;
    let lines = Answered {
        ts: &now(),
        task: &task,
        id: &id,
        answer: &verified,
        message: &reference,
        act: &act,
        item: request.item,
        waits: &items::old_waits(&events, &id),
    }
    .lines();
    let batched = append_all(&shared, lines, Some(act.as_str())).await?;
    if batched.already {
        let events = events_of(&shared, &task).await?;
        if let Some(answer) = logged_answer(&events, &act, &task, &id, &reference, request.item)? {
            return Ok(answer);
        }
    }
    Ok(AnswerAskAnswer {
        task: task.to_string(),
        id,
        text,
        push: push_due(&batched),
    })
}

fn logged_answer(
    events: &[Value],
    act: &ActKey,
    task: &TaskId,
    id: &str,
    message: &DoorRef,
    item: Option<u32>,
) -> Result<Option<AnswerAskAnswer>, Error> {
    let word = WordId::of("answered", task, message)?.to_string();
    let (logged, after) = match items::act(events, act.as_str(), &word) {
        None => return Ok(None),
        Some(items::Act::Voided) => return Err(Error::from(WordReason::WordVoidedAlready(word))),
        Some(items::Act::Logged { event, after }) => (event, after),
    };
    let answer = logged
        .get("answer")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let ts = logged.get("ts");
    let mut kinds = vec!["answered".to_owned()];
    if after
        .iter()
        .take_while(|event| event.get("ts") == ts)
        .any(|event| event.get("event").and_then(Value::as_str) == Some(Resumed::KIND))
    {
        kinds.push("resumed".to_owned());
    }
    Ok(Some(AnswerAskAnswer {
        task: task.to_string(),
        id: id.to_owned(),
        text: answer_text(answer, item, (task, id, message))?,
        push: Some(PushDue {
            tasks: vec![task.to_string()],
            kinds,
        }),
    }))
}

fn answer_text(
    answer: &str,
    item: Option<u32>,
    (task, id, message): (&TaskId, &str, &DoorRef),
) -> Result<Vec<String>, Error> {
    items::answer_text(answer, item).map_err(|named| {
        let names = if named.is_empty() {
            "no item by number".to_owned()
        } else {
            items::and_text(&named.iter().map(ToString::to_string).collect::<Vec<_>>())
        };
        let message = message.id();
        answer_refused(&format!(
            "Discord message {message} names no item {} (it names {names}); log it with team answer {task} {id} {message} if it answers that ask",
            item.unwrap_or_default()
        ))
    })
}

async fn answered_by_number(
    shared: &Arc<Shared>,
    number: u32,
    message: &str,
) -> Result<Option<(TaskId, String)>, Error> {
    let message = message.to_owned();
    let found = shared
        .read_held(move |held, platform| {
            ledger::last_event(&held.look(platform)?, |event| {
                items::answered_by_number(event, &message, number)
            })
        })
        .await?;
    let Some(found) = found else {
        return Ok(None);
    };
    let text = |field: &str| {
        found
            .get(field)
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned()
    };
    Ok(Some((
        task_of(&text("task"), answer_refused)?,
        ask_id(&text("id"), answer_refused)?,
    )))
}

pub(crate) struct Answered<'a> {
    pub(crate) ts: &'a Ts,
    pub(crate) task: &'a TaskId,
    pub(crate) id: &'a str,
    pub(crate) answer: &'a str,
    pub(crate) message: &'a DoorRef,
    pub(crate) act: &'a ActKey,
    pub(crate) item: Option<u32>,
    pub(crate) waits: &'a [String],
}

impl Answered<'_> {
    pub(crate) fn lines(&self) -> Vec<NewEvent> {
        let answered = AnsweredEvent {
            id: self.id.to_owned(),
            answer: self.answer.to_owned(),
            message: Some(self.message.clone()),
            item: self.item.map(Number::from),
            act_key: Some(self.act.as_str().to_owned()),
            note: None,
        };
        let resumed = self.waits.iter().map(|park| {
            NewEvent::new(
                self.ts,
                self.task,
                Resumed {
                    id: Some(park.clone()),
                    all: None,
                    message: None,
                    brief: None,
                    week_back: None,
                    act_key: None,
                    note: None,
                },
            )
        });
        std::iter::once(NewEvent::new(self.ts, self.task, answered))
            .chain(resumed)
            .collect()
    }
}

async fn team_answer(
    shared: &Arc<Shared>,
    id: &str,
    request: AnswerAskRequest,
) -> Result<AnswerAskAnswer, Error> {
    let message = request.message.as_str();
    unlisted(&TaskId::team(), id, message)?;
    let reference = DoorRef::discord(message)?;
    let TeamAsked { since, open: logs } = team_asked(shared, id, &reference).await?;
    lease_refusal(shared, ANSWERS).await?;
    let verified = heard(
        shared,
        Heard {
            reference: &reference,
            channel: request.channel.as_deref(),
            conversations: Vec::new(),
            kind: ReadKind::Answer,
            since,
            target: format!("team ask {id}"),
        },
    )
    .await?
    .content;
    if let Some(number) = request.item {
        answer_text(&verified, Some(number), (&TaskId::team(), id, &reference))?;
    }
    if logs {
        owes::answered(shared, id, reference, &verified).await?;
    }
    Ok(AnswerAskAnswer {
        task: TEAM_TASK.to_owned(),
        id: id.to_owned(),
        text: vec![verified],
        push: None,
    })
}

pub(crate) struct TeamAsked {
    pub(crate) since: SinceAsked,
    pub(crate) open: bool,
}

pub(crate) async fn team_asked(
    shared: &Arc<Shared>,
    id: &str,
    message: &DoorRef,
) -> Result<TeamAsked, Error> {
    let events = events_of(shared, &TaskId::team()).await?;
    let (place, added, open) = match team_answered_from(&events, id, message) {
        Some((place, added)) => (place, added, false),
        None => {
            let (found, ids) = owes::team_ask(shared, id).await?;
            let Some(asked) = found else {
                let asks = if ids.is_empty() {
                    "none".to_owned()
                } else {
                    ids.join(", ")
                };
                return Err(answer_refused(&format!(
                    "team has no open ask {id}; its asks: {asks}"
                )));
            };
            (asked.place, asked.added, true)
        }
    };
    let question = place
        .strip_prefix("Discord ")
        .filter(|question| discord_id(question));
    let since = match question {
        Some(question) => SinceAsked::Message {
            what: format!("the team's question {id} (message {question})"),
            message: DoorRef::discord(question)?,
        },
        None => SinceAsked::At(Since {
            bound: Bound::At(Ts::new(&added)?),
            what: format!("the team asked {id} at {added}"),
        }),
    };
    Ok(TeamAsked { since, open })
}

pub(crate) fn asked_of<'a>(
    task: &TaskId,
    id: &str,
    events: &'a [Value],
) -> Result<&'a Value, Error> {
    if let Some(asked) = items::latest_asked(events, id) {
        return Ok(asked);
    }
    let ids = items::asked_ids(events);
    let asks = if ids.is_empty() {
        "it has asked nothing".to_owned()
    } else {
        format!("its asks: {}", ids.join(", "))
    };
    Err(answer_refused(&format!("{task} never asked {id}; {asks}")))
}

fn unlisted(task: &TaskId, id: &str, message: &str) -> Result<(), Error> {
    if id.starts_with(ASK_PREFIX) {
        return Err(answer_refused(&format!(
            "{task} ask {id} lists preferences, whose numbers are read from the message itself: team preference settle --ask {task}/{id} --message {message}"
        )));
    }
    Ok(())
}

pub(crate) struct Heard<'a> {
    pub(crate) reference: &'a DoorRef,
    pub(crate) channel: Option<&'a str>,
    pub(crate) conversations: Vec<DoorRef>,
    pub(crate) kind: ReadKind,
    pub(crate) since: SinceAsked,
    pub(crate) target: String,
}

pub(crate) async fn heard(
    shared: &Arc<Shared>,
    heard: Heard<'_>,
) -> Result<verify::Verified, Error> {
    let (places, named) = match heard.channel {
        Some(channel) => {
            if !discord_id(channel) {
                return Err(answer_refused(&format!(
                    "{channel} is not a Discord channel id"
                )));
            }
            let channel = DoorRef::discord(channel)?;
            (
                vec![DoorPlace::Conversation(channel.clone())],
                vec![channel],
            )
        }
        None => (
            heard
                .conversations
                .last()
                .cloned()
                .map(DoorPlace::Conversation)
                .into_iter()
                .chain([DoorPlace::Channel(DoorChannel::Coordinator)])
                .collect(),
            Vec::new(),
        ),
    };
    let rules = heard.kind.rules(&named, None)?;
    let (read, since) = read_back(shared, heard.reference, places, Some(heard.since)).await?;
    let context = WordContext {
        message: heard.reference.clone(),
        stage: Stage::First,
        target: heard.target,
        conversations: heard.conversations,
        since,
        places: rules,
    };
    let verified =
        verify::verify_read(heard.kind, &read, &context).map_err(|refusal| refusal.error)?;
    if verified.content.trim().is_empty() {
        return Err(Error::from(WordReason::WordHasNoText(
            heard.reference.id().to_owned(),
        )));
    }
    Ok(verified)
}

fn team_answered_from(events: &[Value], id: &str, message: &DoorRef) -> Option<(String, String)> {
    let key = team_ask_key(id);
    let message = json!(message);
    events
        .iter()
        .filter(|opened| opened["event"] == ItemOpened::KIND && opened["key"] == key.as_str())
        .find(|opened| {
            events.iter().any(|closed| {
                closed["event"] == ItemClosed::KIND
                    && closed["item"] == opened["item"]
                    && closed["reason"] == "answered"
                    && closed["message"] == message
            })
        })
        .and_then(|opened| {
            Some((
                opened["where"].as_str()?.to_owned(),
                opened["since"].as_str()?.to_owned(),
            ))
        })
}

fn team_answered_by_number(events: &[Value], number: u32, message: &DoorRef) -> Option<String> {
    let message = json!(message);
    events.iter().enumerate().rev().find_map(|(at, closed)| {
        if closed["event"] != ItemClosed::KIND
            || closed["reason"] != "answered"
            || closed["message"] != message
        {
            return None;
        }
        let earlier = events.get(..at)?;
        let last = |kind: &str| {
            earlier
                .iter()
                .rfind(|event| event["event"] == kind && event["item"] == closed["item"])
        };
        if last(ItemNumbered::KIND)?["number"] != number {
            return None;
        }
        let key = last(ItemOpened::KIND)?["key"].as_str()?;
        key.strip_prefix(TEAM_ASK_KEY).map(str::to_owned)
    })
}

enum Numbered {
    Ask(TaskId, String),
    Team(String),
}

async fn numbered(shared: &Arc<Shared>, number: u32, message: &str) -> Result<Numbered, Error> {
    if !(1..=999).contains(&number) {
        return Err(answer_refused(&format!(
            "--item takes a number from 1 to 999, not {number}"
        )));
    }
    let listed = inbox::list(Arc::clone(shared)).await?;
    let named = listed.named(number).map_err(|why| answer_refused(&why))?;
    let mut words = named.splitn(3, ' ');
    let (kind, task, id) = (
        words.next().unwrap_or_default(),
        words.next().unwrap_or_default(),
        words.next().unwrap_or_default(),
    );
    let refusal = match kind {
        "ask" => {
            return Ok(Numbered::Ask(
                task_of(task, answer_refused)?,
                ask_id(id, answer_refused)?,
            ));
        }
        "pr" => {
            let (url, head) = match id.rsplit_once(" at ") {
                Some((url, head)) => (url, format!("head={head} item={number}")),
                None => (id, "head=<the full sha you asked on>".to_owned()),
            };
            format!(
                "item {number} is {task}'s PR {url}, which Daniel's word merges: on a merge word, log team-log {task} merge-approved url={url} message={message} {head}, then run team-merge {task}"
            )
        }
        "interview" => format!(
            "item {number} is {task}'s interview, which Daniel answers in <#{id}>; nothing is logged"
        ),
        "walk" => {
            let place = if id.is_empty() {
                "its task's thread".to_owned()
            } else {
                format!("<#{id}>")
            };
            format!(
                "item {number} is {task}'s walk, whose notes Daniel posts in {place}; nothing is logged"
            )
        }
        "note" => match id.split_once(' ') {
            Some((hex, "assistant")) => format!(
                "item {number} is the assistant's ask {hex}, a request with no asked, which no answer is logged for and only the assistant dones: hand it the answer with team-assistant send note"
            ),
            _ => {
                if task == TEAM_TASK
                    && let Some(own) = owes::team_ask_of_note(shared, id).await?
                {
                    return Ok(Numbered::Team(own));
                }
                format!(
                    "item {number} is the coordinator's ask {id}, a request with no asked, which no answer is logged for by number: act on the answer, then team owe done {id}"
                )
            }
        },
        _ => format!("item {number} is {named}, which no answer is logged for"),
    };
    Err(answer_refused(&refusal))
}

pub(crate) fn since(task: &TaskId, id: &str, asked: &Value) -> Result<SinceAsked, Error> {
    let question = asked
        .get("message")
        .map(items::door_id)
        .filter(|question| discord_id(question));
    Ok(match question {
        Some(question) => SinceAsked::Message {
            what: format!("{task}'s question {id} (message {question})"),
            message: DoorRef::discord(question)?,
        },
        None => {
            let at = asked.get("ts").and_then(Value::as_str).unwrap_or_default();
            SinceAsked::At(Since {
                bound: Bound::At(Ts::new(at)?),
                what: format!("{task} asked {id} at {at}"),
            })
        }
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SinceAsked {
    At(Since),
    Message { message: DoorRef, what: String },
}

pub(crate) async fn read_back(
    shared: &Shared,
    message: &DoorRef,
    places: Vec<DoorPlace>,
    since: Option<SinceAsked>,
) -> Result<(SourceRead, Option<Since>), Error> {
    let what = format!("the read of message {}", message.id());
    let read: SourceAnswer = run(
        shared,
        &what,
        ReadSourceJob {
            message: message.clone(),
            places,
            since: match &since {
                Some(SinceAsked::Message { message, .. }) => Some(message.clone()),
                Some(SinceAsked::At(_)) | None => None,
            },
        },
    )
    .await?;
    let since = match (since, &read) {
        (None, _) => None,
        (Some(SinceAsked::At(since)), _) => Some(since),
        (
            Some(SinceAsked::Message { message, what }),
            SourceAnswer::Found {
                since: Some(created),
                ..
            },
        ) => Some(Since {
            bound: Bound::Message {
                created: Ts::new(created)?,
                message,
            },
            what,
        }),
        (Some(SinceAsked::Message { message, .. }), SourceAnswer::Found { since: None, .. }) => {
            return Err(door_failed(
                &what,
                &DoorFailure::new(
                    DoorFailureClass::Bug,
                    format!("the door gave no time for message {}", message.id()),
                ),
                &[],
            ));
        }
        (
            Some(SinceAsked::Message { .. }),
            SourceAnswer::NotFound | SourceAnswer::Unreachable { .. },
        ) => None,
    };
    Ok((source_read(read)?, since))
}

pub(crate) fn source_read(answer: SourceAnswer) -> Result<SourceRead, Error> {
    Ok(match answer {
        SourceAnswer::NotFound => SourceRead::NotFound,
        SourceAnswer::Unreachable { reason } => SourceRead::Unreachable { reason },
        SourceAnswer::Found {
            from_owner,
            author,
            place,
            created,
            since: _,
            edited,
            content,
        } => SourceRead::Found {
            from_owner,
            author,
            place: verify::Place {
                conversation: place.conversation,
                role: match place.role {
                    PlaceRole::Coordinator => Role::Coordinator,
                    PlaceRole::Assistant => Role::Assistant,
                    PlaceRole::Interview => Role::Interview,
                    PlaceRole::Topic => Role::Topic,
                    PlaceRole::Other => Role::Other,
                },
            },
            created: Ts::new(created)?,
            edited,
            content,
        },
    })
}

pub(crate) fn push_due(batched: &Batched) -> Option<PushDue> {
    if !batched.appended.iter().any(|appended| appended.push) {
        return None;
    }
    let mut due = PushDue {
        tasks: Vec::new(),
        kinds: Vec::new(),
    };
    for appended in &batched.appended {
        if !due.tasks.contains(&appended.task) {
            due.tasks.push(appended.task.clone());
        }
        if !due.kinds.contains(&appended.kind) {
            due.kinds.push(appended.kind.clone());
        }
    }
    Some(due)
}

pub(crate) async fn events_of(shared: &Arc<Shared>, task: &TaskId) -> Result<Vec<Value>, Error> {
    let task = task.as_str().to_owned();
    shared
        .read_held(move |held, platform| ledger::task_events(&held.look(platform)?, &task))
        .await
}

pub(crate) fn open(
    task: &TaskId,
    events: &[Value],
    refused: fn(&str) -> Error,
) -> Result<(), Error> {
    match TABLE.fold(events).status {
        Status::Open => Ok(()),
        Status::Closed | Status::ClosedOwnRetro => Err(refused(&format!("{task} is closed"))),
        Status::Unknown | Status::Legacy => Err(refused(&format!(
            "{task} is not open: the ledger has no opened event for it"
        ))),
    }
}

pub(crate) fn task_of(task: &str, refused: fn(&str) -> Error) -> Result<TaskId, Error> {
    let parsed = TaskId::new(task)?;
    if parsed.is_team() {
        return Err(refused(&format!("{task} names no task")));
    }
    Ok(parsed)
}

fn ask_id(id: &str, refused: fn(&str) -> Error) -> Result<String, Error> {
    match AskId::new(id) {
        Ok(ask) if !ask.is_legacy() => Ok(ask.into()),
        Ok(_) | Err(_) => Err(refused(&format!(
            "{id} is not an ask's id, which is letters, digits, dot, dash and underscore"
        ))),
    }
}

pub(crate) fn discord_id(id: &str) -> bool {
    (1..=19).contains(&id.len())
        && !id.starts_with('0')
        && id.bytes().all(|byte| byte.is_ascii_digit())
}

fn ask_refused(why: &str) -> Error {
    Error::from(ItemReason::AskRefused(why.to_owned()))
}

fn answer_refused(why: &str) -> Error {
    Error::from(ItemReason::AnswerRefused(why.to_owned()))
}
