use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use serde_json::{Map, Value, json};
use team_api::door::{DoorChannel, DoorPlace, ReadSourceJob, SourceAnswer};
use team_api::wire::{
    LogWordAnswer, LogWordRequest, PushDue, ReadWordAnswer, ReadWordRequest, WordMessage,
};
use team_core::fence::{self, Holds};
use team_core::{items, ledger, words};
use team_model::authority::WordKind;
use team_model::canonical::RepoMoves;
use team_model::contract::{ACT_KEY_FIELD, CONTRACT};
use team_model::error::{Error, WordReason};
use team_model::event::{
    ArchitectureSchedule, EventKind, InterviewConversation, MergeApproved, MergeDefaultRestored,
    MergeDelegated, NewEvent, PlanApproved, Pr, Resumed, RetroSchedule, Review, WordConfirmed,
    WordDeferred, WordVoided,
};
use team_model::ids::{ActKey, DoorKind, DoorRef, ProposalId, TaskId, Ts, WordId};
use team_model::lease::WORDS;
use team_model::lifecycle::same_head;
use team_model::verify::{
    self, Bound, Place, PlaceRule, ReadKind, Role, Since, SourceRead, Stage, Verified, WordContext,
};
use team_model::word::{WordInput, WordState};
use tokio::sync::{mpsc, watch};

use crate::api::Shared;
use crate::asks::{SinceAsked, discord_id, events_of, push_due, read_back, source_read, task_of};
use crate::posts::{append_all, lease_refusal, now, run_within};

pub const RECHECK_WAIT: Duration = Duration::from_secs(10);
pub const DOOR_WAIT: Duration = Duration::from_secs(120);
const DOOR_POLL: Duration = Duration::from_millis(250);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Recheck {
    All,
    Deferred,
}

#[derive(Debug, Clone)]
pub struct Rechecks {
    wants: mpsc::UnboundedSender<Recheck>,
    kept: Arc<Mutex<Option<mpsc::UnboundedReceiver<Recheck>>>>,
}

impl Rechecks {
    #[must_use]
    pub fn channel() -> (Rechecks, mpsc::UnboundedReceiver<Recheck>) {
        let (wants, wanted) = mpsc::unbounded_channel();
        let kept = Arc::default();
        (Rechecks { wants, kept }, wanted)
    }

    #[must_use]
    pub fn keeping_what_is_wanted() -> Rechecks {
        let (rechecks, wanted) = Rechecks::channel();
        *rechecks.kept.lock().unwrap_or_else(PoisonError::into_inner) = Some(wanted);
        rechecks
    }

    #[must_use]
    pub fn take_wanted(&self) -> Option<mpsc::UnboundedReceiver<Recheck>> {
        self.kept
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take()
    }

    pub fn want(&self, recheck: Recheck) {
        let _stopped = self.wants.send(recheck);
    }
}

struct Door {
    place: DoorPlace,
    label: String,
}

pub async fn read(shared: Arc<Shared>, request: ReadWordRequest) -> Result<ReadWordAnswer, Error> {
    let message = request.message.as_str();
    if !discord_id(message) {
        return Err(refused(&format!(
            "{message} is not a Discord message id, so it is not Daniel's word"
        )));
    }
    let Some(kind) = ReadKind::from_name(&request.kind) else {
        let kinds: Vec<&str> = ReadKind::ALL.iter().map(|kind| kind.name()).collect();
        return Err(refused(&format!(
            "--kind {} names no word kind; the kinds are {}",
            request.kind,
            kinds.join(", ")
        )));
    };
    let (task, events) = match request.task.as_deref() {
        Some(task) => {
            let task = task_of(task, refused)?;
            let events = events_of(&shared, &task).await?;
            (Some(task), events)
        }
        None => (None, Vec::new()),
    };
    let conversations = conversations(&events);
    let interview = latest_interview(&events);
    let named = request
        .places
        .iter()
        .map(|place| named_place(place))
        .collect::<Result<Vec<_>, Error>>()?;
    let references: Vec<DoorRef> = named
        .iter()
        .filter_map(|door| match &door.place {
            DoorPlace::Conversation(reference) => Some(reference.clone()),
            DoorPlace::Channel(_) => None,
        })
        .collect();
    let rules = kind.rules(&references, interview.as_ref())?;
    let doors = if named.is_empty() {
        doors_of(&rules, &conversations, interview.as_ref())
    } else {
        named
    };
    let since = request.since.as_deref().map(since_of).transpose()?;
    let reference = DoorRef::discord(message)?;
    let (read, since) = read_back(&shared, &reference, places_of(&doors), since).await?;
    let context = WordContext {
        message: reference,
        stage: Stage::First,
        target: match &task {
            Some(task) => format!("{task}'s {}", kind.words()),
            None => kind.words().to_owned(),
        },
        conversations,
        since,
        places: rules,
    };
    let read = topic_thread(read, &events);
    let verified = verify::verify_read(kind, &read, &context).map_err(|refusal| refusal.error)?;
    Ok(answer_of(message, &verified, &doors))
}

pub async fn proposal_word(
    shared: &Arc<Shared>,
    message: &str,
    proposal: &ProposalId,
    body_set: &Ts,
) -> Result<DoorRef, Error> {
    if !discord_id(message) {
        return Err(refused(&format!(
            "{message} is not a Discord message id, so it is not Daniel's word"
        )));
    }
    let since = Since {
        bound: Bound::At(body_set.clone()),
        what: format!("proposal {proposal}'s body as set at {body_set}"),
    };
    let rules = vec![PlaceRule::Role(Role::Coordinator)];
    let doors = doors_of(&rules, &[], None);
    let reference = DoorRef::discord(message)?;
    let (read, since) = read_back(
        shared,
        &reference,
        places_of(&doors),
        Some(SinceAsked::At(since)),
    )
    .await?;
    let context = WordContext {
        message: reference.clone(),
        stage: Stage::First,
        target: format!("proposal {proposal}'s approval"),
        conversations: Vec::new(),
        since,
        places: rules,
    };
    verify::verify(WordKind::ProposalApproval, &read, &context).map_err(|refusal| refusal.error)?;
    Ok(reference)
}

fn topic_thread(read: SourceRead, events: &[Value]) -> SourceRead {
    match read {
        SourceRead::Found {
            from_owner,
            author,
            place,
            created,
            edited,
            content,
        } if place.role == Role::Interview
            && items::is_topic(events)
            && latest_interview(events).as_ref() == Some(&place.conversation) =>
        {
            SourceRead::Found {
                from_owner,
                author,
                place: Place {
                    conversation: place.conversation,
                    role: Role::Topic,
                },
                created,
                edited,
                content,
            }
        }
        other @ (SourceRead::Found { .. }
        | SourceRead::NotFound
        | SourceRead::Unreachable { .. }) => other,
    }
}

pub async fn log(shared: Arc<Shared>, request: LogWordRequest) -> Result<LogWordAnswer, Error> {
    if !request.line.is_object() {
        return Err(refused(
            "team word log takes one ledger line, a JSON object",
        ));
    }
    if request.line.get(ACT_KEY_FIELD.0).is_some() {
        return Err(refused("act_key is teamd's to write"));
    }
    let mut line = ledger::read_value(request.line, "teamd")?.object()?;
    let event = text(&line, "event").unwrap_or_default().to_owned();
    let task = task_of(text(&line, "task").unwrap_or_default(), refused)?;
    let message = line.get("message").map(items::door_id).unwrap_or_default();
    if !discord_id(&message) {
        return Err(refused(&format!(
            "{event} names message '{message}', which is not a Discord message id"
        )));
    }
    let reference = DoorRef::discord(message.as_str())?;
    let word = WordId::of(&event, &task, &reference)?;
    let act = ActKey::word(&word, &Value::Object(line.clone()));
    let events = events_of(&shared, &task).await?;
    if let Some(logged) = logged_as(&events, &word, &act)? {
        return Ok(logged);
    }
    let (kind, named, since) = granting(&event, &line, &task, &events)?;
    lease_refusal(&shared, WORDS).await?;
    let conversations = conversations(&events);
    let rules = kind.rules(&named, None)?;
    let doors = doors_of(&rules, &conversations, None);
    let (read, since) = read_back(
        &shared,
        &reference,
        places_of(&doors),
        since.map(SinceAsked::At),
    )
    .await?;
    let context = WordContext {
        message: reference.clone(),
        stage: Stage::First,
        target: format!("{task}'s {event}"),
        conversations,
        since,
        places: rules,
    };
    verify::verify_read(kind, &read, &context).map_err(|refusal| refusal.error)?;
    line.insert(ACT_KEY_FIELD.0.to_owned(), json!(act.as_str()));
    let batched = append_all(
        &shared,
        vec![ledger::read_value(Value::Object(line), "teamd")?],
        Some(act.as_str()),
    )
    .await?;
    Ok(LogWordAnswer {
        word: word.to_string(),
        push: push_due(&batched),
    })
}

fn logged_as(
    events: &[Value],
    word: &WordId,
    act: &ActKey,
) -> Result<Option<LogWordAnswer>, Error> {
    let id = word.to_string();
    let logged = match items::act(events, act.as_str(), &id) {
        None => return Ok(None),
        Some(items::Act::Voided) => return Err(Error::from(WordReason::WordVoidedAlready(id))),
        Some(items::Act::Logged { event, .. }) => event,
    };
    let kind = text_of(logged, "event").unwrap_or_default();
    let push = CONTRACT
        .kind(kind)
        .is_some_and(|spec| spec.push)
        .then(|| PushDue {
            tasks: vec![text_of(logged, "task").unwrap_or_default().to_owned()],
            kinds: vec![kind.to_owned()],
        });
    Ok(Some(LogWordAnswer { word: id, push }))
}

fn granting(
    event: &str,
    line: &Map<String, Value>,
    task: &TaskId,
    events: &[Value],
) -> Result<(ReadKind, Vec<DoorRef>, Option<Since>), Error> {
    match event {
        MergeApproved::KIND => Ok((ReadKind::Merge, Vec::new(), head_logged(line, events)?)),
        PlanApproved::KIND => {
            if text(line, "by") != Some("Daniel") {
                return Err(refused(
                    "only Daniel's plan-approved is read back; the coordinator's is team-log's own",
                ));
            }
            let id = text(line, "ask").unwrap_or_default();
            let Some(asked) = items::latest_asked(events, id) else {
                return Err(refused(&format!(
                    "{task} logged no asked with id {id}, so the plan approval answers no ask of it"
                )));
            };
            let at = asked.get("ts").and_then(Value::as_str).unwrap_or_default();
            Ok((
                ReadKind::Plan,
                Vec::new(),
                Some(Since {
                    bound: Bound::At(Ts::new(at)?),
                    what: format!("the asked {id} at {at}"),
                }),
            ))
        }
        MergeDefaultRestored::KIND => {
            let channel = line.get("channel").map(items::door_id).unwrap_or_default();
            if !discord_id(&channel) {
                return Err(refused(&format!(
                    "merge-default-restored names channel '{channel}', which is not a Discord channel id"
                )));
            }
            Ok((ReadKind::Restore, vec![DoorRef::discord(channel)?], None))
        }
        MergeDelegated::KIND => {
            let channel = line.get("channel").map(items::door_id).unwrap_or_default();
            if !discord_id(&channel) {
                return Err(refused(&format!(
                    "merge-delegated names channel '{channel}', which is not a Discord channel id"
                )));
            }
            Ok((ReadKind::Delegate, Vec::new(), None))
        }
        Resumed::KIND => Ok((ReadKind::Lift, Vec::new(), None)),
        RetroSchedule::KIND | ArchitectureSchedule::KIND => {
            Ok((ReadKind::Schedule, Vec::new(), None))
        }
        _ => Err(refused(&format!(
            "{event} is not a word of Daniel's team word log reads back; the granting words are merge-approved, Daniel's plan-approved, merge-default-restored, merge-delegated, resumed with a message, retro-schedule and architecture-schedule"
        ))),
    }
}

fn head_logged(line: &Map<String, Value>, events: &[Value]) -> Result<Option<Since>, Error> {
    let moves = RepoMoves::embedded();
    let Some(url) = text(line, "url") else {
        return Ok(None);
    };
    let url = moves.canonical_url(url.trim_end_matches('/'));
    let head = line.get("head").cloned().unwrap_or(Value::Null);
    let same_url = |event: &Value| {
        event
            .get("url")
            .and_then(Value::as_str)
            .is_some_and(|known| moves.canonical_url(known.trim_end_matches('/')) == url)
    };
    let Some(first) = events
        .iter()
        .position(|event| text_of(event, "event") == Some(Pr::KIND) && same_url(event))
    else {
        return Ok(None);
    };
    let logged = events.iter().skip(first).find(|event| {
        let kind = text_of(event, "event");
        ((kind == Some(Pr::KIND) && same_url(event)) || kind == Some(Review::KIND))
            && event
                .get("head")
                .is_some_and(|logged| same_head(logged, &head))
    });
    let Some(logged) = logged else {
        return Ok(None);
    };
    let at = text_of(logged, "ts").unwrap_or_default();
    let kind = text_of(logged, "event").unwrap_or_default();
    let head = head.as_str().unwrap_or_default();
    Ok(Some(Since {
        bound: Bound::At(Ts::new(at)?),
        what: format!("the {kind} event that first logged head {head} at {at}"),
    }))
}

pub async fn rechecking(
    shared: Arc<Shared>,
    mut wanted: mpsc::UnboundedReceiver<Recheck>,
    mut stopping: watch::Receiver<bool>,
) {
    let mut owed = false;
    loop {
        let first = tokio::select! {
            recheck = wanted.recv() => match recheck {
                Some(recheck) => recheck,
                None => return,
            },
            _ = stopping.changed() => return,
        };
        let mut all = owed || first == Recheck::All;
        while let Ok(more) = wanted.try_recv() {
            all |= more == Recheck::All;
        }
        let which = if all { Recheck::All } else { Recheck::Deferred };
        tokio::select! {
            told = recheck(&shared, which) => owed = all && !told,
            _ = stopping.changed() => return,
        }
    }
}

pub async fn recheck(shared: &Arc<Shared>, which: Recheck) -> bool {
    let (replayed, folded) = {
        let snapshot = shared.snapshot.borrow();
        (Arc::clone(&snapshot.words), snapshot.lines)
    };
    let found = shared
        .read_held(move |held, platform| {
            match fence::holds_here(platform) {
                Holds::Here => {}
                Holds::Elsewhere => return Ok(Some((words::Found::default(), replayed))),
                Holds::Unread => return Ok(None),
            }
            let text = held.present(platform)?;
            let current = words::Words::caught_up(&replayed, folded, &text);
            let mut found = words::Found::default();
            if which == Recheck::Deferred && !current.any_deferred() {
                return Ok(Some((found, current)));
            }
            for task in text.tasks() {
                found.add(&task, &ledger::task_events(&text, &task)?, &current);
            }
            Ok(Some((found, current)))
        })
        .await;
    let (found, current) = match found {
        Ok(Some(found)) => found,
        Ok(None) => return false,
        Err(error) => {
            tracing::warn!("the re-check of Daniel's words could not read the ledger: {error}");
            return true;
        }
    };
    if which == Recheck::All {
        for skipped in &found.skipped {
            tracing::warn!(
                "the re-check of Daniel's words passes over {}'s {}: {}",
                skipped.task,
                skipped.kind,
                skipped.reason
            );
        }
    }
    let held: Vec<_> = found
        .words
        .into_iter()
        .filter(|word| which == Recheck::All || word.state == WordState::Deferred)
        .collect();
    if held.is_empty() {
        return true;
    }
    if which == Recheck::All {
        wait_for_door(shared).await;
    }
    for word in held {
        let Some((input, line)) = reread(shared, &word).await else {
            continue;
        };
        if let Err(error) = current.next(&word.word, input) {
            tracing::warn!("the re-check of word {} logs nothing: {error}", word.word);
        } else if let Err(error) = append_all(shared, vec![line], None).await {
            tracing::warn!("the re-check of word {} wrote nothing: {error}", word.word);
        }
    }
    true
}

pub(crate) async fn wait_for_door(shared: &Shared) {
    let waited = tokio::time::timeout(DOOR_WAIT, async {
        while !shared.doors.connected(DoorKind::Discord) {
            tokio::time::sleep(DOOR_POLL).await;
        }
    })
    .await;
    if waited.is_err() {
        tracing::warn!(
            "door-discord did not connect within {} seconds; the re-check reads through it all the same",
            DOOR_WAIT.as_secs()
        );
    }
}

async fn reread(shared: &Shared, word: &words::InForce) -> Option<(WordInput, NewEvent)> {
    let rules = word.kind.own_rules(None);
    let doors = doors_of(&rules, &word.conversations, None);
    let what = format!("the re-check of message {}", word.message.id());
    let read: Result<SourceAnswer, Error> = run_within(
        shared,
        &what,
        ReadSourceJob {
            message: word.message.clone(),
            places: places_of(&doors),
            since: None,
        },
        RECHECK_WAIT,
    )
    .await;
    let read = match read.and_then(source_read) {
        Ok(read) => read,
        Err(error) => SourceRead::Unreachable {
            reason: error.to_string(),
        },
    };
    let context = WordContext {
        message: word.message.clone(),
        stage: Stage::Recheck,
        target: word.word.to_string(),
        conversations: word.conversations.clone(),
        since: None,
        places: rules,
    };
    let with =
        |input: WordInput, kind: EventKind| Some((input, NewEvent::new(&now(), &word.task, kind)));
    match verify::verify_read(word.kind, &read, &context) {
        Ok(_) => (word.state == WordState::Deferred).then(|| {
            let confirmed = WordConfirmed {
                word: word.word.clone(),
                note: None,
            };
            with(WordInput::Confirm, confirmed.into())
        })?,
        Err(refusal) => match refusal.void() {
            Some(reason) => {
                let voided = WordVoided {
                    word: word.word.clone(),
                    reason,
                    note: None,
                };
                with(WordInput::Void, voided.into())
            }
            None => match &read {
                SourceRead::Unreachable { reason } if word.state == WordState::Logged => {
                    let deferred = WordDeferred {
                        word: word.word.clone(),
                        reason: reason.clone(),
                        note: None,
                    };
                    with(WordInput::Defer, deferred.into())
                }
                SourceRead::Unreachable { .. }
                | SourceRead::Found { .. }
                | SourceRead::NotFound => None,
            },
        },
    }
}

fn answer_of(message: &str, verified: &Verified, doors: &[Door]) -> ReadWordAnswer {
    let channel = verified.place.conversation.id().to_owned();
    let place = doors
        .iter()
        .find(|door| match &door.place {
            DoorPlace::Conversation(reference) => reference.id() == channel,
            DoorPlace::Channel(_) => false,
        })
        .or_else(|| {
            doors.iter().find(|door| match &door.place {
                DoorPlace::Channel(named) => role_of(*named) == verified.place.role,
                DoorPlace::Conversation(_) => false,
            })
        })
        .map_or_else(
            || format!("conversation {channel}"),
            |door| match &door.place {
                DoorPlace::Channel(_) => format!("{} {channel}", door.label),
                DoorPlace::Conversation(_) => door.label.clone(),
            },
        );
    ReadWordAnswer {
        place,
        channel,
        who: verified.author.clone(),
        message: WordMessage {
            id: message.to_owned(),
            content: verified.content.clone(),
            created: verified.created.to_string(),
        },
    }
}

fn role_of(channel: DoorChannel) -> Role {
    match channel {
        DoorChannel::Coordinator => Role::Coordinator,
        DoorChannel::Interview => Role::Interview,
        DoorChannel::Topic => Role::Topic,
        DoorChannel::Assistant => Role::Assistant,
    }
}

fn doors_of(
    rules: &[PlaceRule],
    conversations: &[DoorRef],
    interview: Option<&DoorRef>,
) -> Vec<Door> {
    let mut doors: Vec<Door> = Vec::new();
    let mut add = |door: Door| {
        let same = |known: &Door| known.place == door.place;
        if !doors.iter().any(same) {
            doors.push(door);
        }
    };
    let thread = |reference: &DoorRef| {
        let label = if Some(reference) == interview {
            format!("the task's interview thread {}", reference.id())
        } else {
            format!("the task's thread {}", reference.id())
        };
        Door {
            place: DoorPlace::Conversation(reference.clone()),
            label,
        }
    };
    for rule in rules {
        match rule {
            PlaceRule::TaskConversation => {
                for conversation in conversations.iter().rev() {
                    add(thread(conversation));
                }
            }
            PlaceRule::LatestConversation => {
                if let Some(conversation) = conversations.last() {
                    add(thread(conversation));
                }
            }
            PlaceRule::Conversation(reference) => add(thread(reference)),
            PlaceRule::Role(Role::Coordinator) => add(Door {
                place: DoorPlace::Channel(DoorChannel::Coordinator),
                label: "#coordinator".to_owned(),
            }),
            PlaceRule::Role(Role::Assistant) => add(Door {
                place: DoorPlace::Channel(DoorChannel::Assistant),
                label: "#assistant".to_owned(),
            }),
            PlaceRule::Role(Role::Interview | Role::Topic | Role::Other) => {}
        }
    }
    doors
}

fn named_place(place: &str) -> Result<Door, Error> {
    let id = place.rsplit(' ').next().unwrap_or_default();
    if !discord_id(id) {
        return Err(refused(&format!(
            "--place {place} does not end in a Discord channel id"
        )));
    }
    Ok(Door {
        place: DoorPlace::Conversation(DoorRef::discord(id)?),
        label: if place == id {
            format!("conversation {id}")
        } else {
            place.to_owned()
        },
    })
}

fn places_of(doors: &[Door]) -> Vec<DoorPlace> {
    doors.iter().map(|door| door.place.clone()).collect()
}

fn since_of(since: &str) -> Result<SinceAsked, Error> {
    if discord_id(since) {
        return Ok(SinceAsked::Message {
            message: DoorRef::discord(since)?,
            what: format!("message {since}"),
        });
    }
    let at = Ts::new(since).map_err(|_| {
        refused(&format!(
            "--since {since} is neither a UTC time nor a Discord message id"
        ))
    })?;
    Ok(SinceAsked::At(Since {
        bound: Bound::At(at),
        what: since.to_owned(),
    }))
}

fn conversations(events: &[Value]) -> Vec<DoorRef> {
    items::conversations(events)
        .into_iter()
        .filter_map(|conversation| read_reference("conversation", conversation))
        .collect()
}

fn latest_interview(events: &[Value]) -> Option<DoorRef> {
    events
        .iter()
        .rev()
        .find(|event| text_of(event, "event") == Some(InterviewConversation::KIND))
        .and_then(|event| event.get("conversation"))
        .map(items::door_id)
        .and_then(|id| read_reference("interview-conversation", id))
}

fn read_reference(kind: &str, id: String) -> Option<DoorRef> {
    DoorRef::discord(id.as_str())
        .inspect_err(|error| {
            tracing::warn!(
                "a word's read passes over the {kind} line naming conversation '{id}': {error}"
            );
        })
        .ok()
}

fn text<'line>(line: &'line Map<String, Value>, field: &str) -> Option<&'line str> {
    line.get(field).and_then(Value::as_str)
}

fn text_of<'event>(event: &'event Value, field: &str) -> Option<&'event str> {
    event.get(field).and_then(Value::as_str)
}

fn refused(why: &str) -> Error {
    Error::from(WordReason::WordRefused(why.to_owned()))
}
