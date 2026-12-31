use std::path::{Path, PathBuf};

use hyper::Method;
use hyper::body::Bytes;
use jiff::Timestamp;
use serde_json::{Map, Value, json};
use team_api::door::{
    self, ConversationArchiveAnswer, ConversationArchiveJob, ConversationOpenAnswer,
    ConversationOpenJob, DoneAnswer, DoorChannel, DoorFailure, DoorFailureClass, DoorMentions,
    DoorPlace, DoorRef, DoorWork, EditJob, FRAMING, FoundPlace, MAX_FILE, MAX_FILES, MAX_REQUEST,
    PlaceRole, PostAnswer, PostJob, PostedAttachment, ReadSourceJob, RetractJob, SourceAnswer,
};
use team_api::staging::{Opened, Unread, read_once};
use team_api::wire::{DoorJob, DoorJobResult, UnreadJob};

use crate::config::{Channels, Discord, Secret};
use crate::cut::{self, LIMIT};
use crate::discord::{Api, Body};

pub const NAME_LIMIT: usize = 100;
pub const ARCHIVE_MINUTES: u64 = 1440;
pub const PUBLIC_THREAD: u64 = 11;
const THREAD_EXISTS: u64 = 160_004;
pub const DISCORD_EPOCH_MS: i64 = 1_420_070_400_000;
const NONCE_ID_CHARACTERS: usize = 20;
const ARCHIVED_PAGE: usize = 100;
const THREAD_TYPES: [u64; 3] = [10, 11, 12];
const NO_OWNER: &str = "no Discord user id in allowFrom of ~/.claude/channels/discord/access.json, so the ping cannot name Daniel";

struct Reading<'a> {
    token: &'a Secret,
    owners: &'a [String],
    since: Option<&'a str>,
    deadline: Timestamp,
}

#[derive(Clone, Copy)]
enum Listed {
    Open,
    Archived,
}

pub struct Door {
    api: Api,
    channels: Channels,
    discord: Discord,
    staging: PathBuf,
}

impl Door {
    #[must_use]
    pub fn new(api: Api, channels: Channels, discord: Discord, staging: PathBuf) -> Door {
        Door {
            api,
            channels,
            discord,
            staging,
        }
    }

    #[must_use]
    pub fn answer(&self, job: &DoorJob) -> DoorJobResult {
        let kind = job.kind().name();
        let Ok(deadline) = job.deadline.parse::<Timestamp>() else {
            return door::failed(&DoorFailure::new(
                DoorFailureClass::Bug,
                format!(
                    "the {kind} job's deadline, {}, is no time, so nothing was done",
                    job.deadline
                ),
            ));
        };
        if deadline <= self.api.now() {
            let reason = format!(
                "the {kind} job's deadline, {}, passed before door-discord reached it, so nothing was done",
                job.deadline
            );
            return match job.work {
                DoorWork::ReadSource(_) => door::result(&SourceAnswer::Unreachable { reason }),
                DoorWork::Post(_)
                | DoorWork::Edit(_)
                | DoorWork::Retract(_)
                | DoorWork::ConversationOpen(_)
                | DoorWork::ConversationArchive(_) => {
                    door::failed(&DoorFailure::new(DoorFailureClass::Unavailable, reason))
                }
            };
        }
        match &job.work {
            DoorWork::ReadSource(fields) => {
                answered(fields, |fields| match self.read_source(fields, deadline) {
                    Ok(answer) => door::result(&answer),
                    Err(failure) => door::failed(&failure),
                })
            }
            DoorWork::Post(fields) => answered(fields, |fields| {
                door::result(&self.post(&job.id, fields, deadline))
            }),
            DoorWork::Edit(fields) => {
                answered(fields, |fields| door::result(&self.edit(fields, deadline)))
            }
            DoorWork::Retract(fields) => answered(fields, |fields| {
                door::result(&self.retract(fields, deadline))
            }),
            DoorWork::ConversationOpen(fields) => {
                answered(fields, |fields| door::result(&self.open(fields, deadline)))
            }
            DoorWork::ConversationArchive(fields) => answered(fields, |fields| {
                door::result(&self.archive(fields, deadline))
            }),
        }
    }

    #[must_use]
    pub fn answer_unread(&self, unread: &UnreadJob) -> DoorJobResult {
        door::failed(&DoorFailure::new(
            DoorFailureClass::Bug,
            unread.reason.clone(),
        ))
    }

    fn token(&self) -> Result<Secret, DoorFailure> {
        self.discord
            .bot_token()
            .map_err(|reason| DoorFailure::new(DoorFailureClass::Refused, reason))
    }

    fn owner_mentions(&self) -> Result<String, DoorFailure> {
        let owners = self.discord.owners().unwrap_or_default();
        if owners.is_empty() {
            return Err(DoorFailure::new(DoorFailureClass::Refused, NO_OWNER));
        }
        Ok(owners
            .iter()
            .map(|id| format!("<@{id}>"))
            .collect::<Vec<_>>()
            .join(" "))
    }

    fn place_id(&self, place: &DoorPlace) -> Result<String, DoorFailure> {
        match place {
            DoorPlace::Channel(channel) => self.channel_id(*channel),
            DoorPlace::Conversation(conversation) => discord_id(conversation, "conversation"),
        }
    }

    fn channel_id(&self, channel: DoorChannel) -> Result<String, DoorFailure> {
        self.channels
            .id(channel)
            .map(str::to_owned)
            .ok_or_else(|| {
                DoorFailure::new(
                    DoorFailureClass::Refused,
                    format!(
                        "no {name} channel is set: the {name} line of bin/lib/discord-channels, or TEAM_{upper}_CHANNEL",
                        name = channel.name(),
                        upper = channel.name().to_ascii_uppercase()
                    ),
                )
            })
    }

    fn read_source(
        &self,
        job: &ReadSourceJob,
        deadline: Timestamp,
    ) -> Result<SourceAnswer, DoorFailure> {
        let unreachable = |reason: String| {
            Ok(SourceAnswer::Unreachable {
                reason: format!("{reason}, so the source cannot be read"),
            })
        };
        let message = discord_id(&job.message, "message")?;
        let since = job
            .since
            .as_ref()
            .map(|since| {
                let since = discord_id(since, "message")?;
                created(&since).ok_or_else(|| {
                    DoorFailure::new(
                        DoorFailureClass::Bug,
                        format!("message {since} has no time"),
                    )
                })
            })
            .transpose()?;
        let token = match self.discord.bot_token() {
            Ok(token) => token,
            Err(reason) => return unreachable(reason),
        };
        let owners = match self.discord.owners() {
            Ok(owners) => owners,
            Err(reason) => return unreachable(reason),
        };
        let reading = Reading {
            token: &token,
            owners: &owners,
            since: since.as_deref(),
            deadline,
        };
        let mut misses = Vec::new();
        let mut assistant = None;
        for place in &job.places {
            let channel = match self.place_id(place) {
                Ok(channel) => channel,
                Err(failure) => {
                    misses.push(failure.reason);
                    continue;
                }
            };
            match self.look(&message, place, &channel, &reading) {
                Ok(Some(answer)) => return Ok(answer),
                Ok(None) if *place == DoorPlace::Channel(DoorChannel::Assistant) => {
                    assistant = Some(channel);
                }
                Ok(None) => {}
                Err(failure) => misses.push(failure.reason),
            }
        }
        if let Some(channel) = assistant {
            for listed in [Listed::Open, Listed::Archived] {
                match self.threads_that_may_hold(listed, &message, &channel, &reading) {
                    Ok(threads) => {
                        for thread in threads {
                            let place = DoorPlace::Conversation(discord_ref(&thread)?);
                            match self.look(&message, &place, &thread, &reading) {
                                Ok(Some(answer)) => return Ok(answer),
                                Ok(None) => {}
                                Err(failure) => misses.push(failure.reason),
                            }
                        }
                    }
                    Err(failure) => misses.push(failure.reason),
                }
            }
        }
        Ok(if misses.is_empty() {
            SourceAnswer::NotFound
        } else {
            SourceAnswer::Unreachable {
                reason: misses.join("; "),
            }
        })
    }

    fn look(
        &self,
        message: &str,
        place: &DoorPlace,
        channel: &str,
        reading: &Reading<'_>,
    ) -> Result<Option<SourceAnswer>, DoorFailure> {
        let path = format!("channels/{channel}/messages/{message}");
        match self.get(&path, reading) {
            Ok(found) => Ok(Some(
                self.found(&found, message, place, channel, reading)
                    .unwrap_or_else(|failure| SourceAnswer::Unreachable {
                        reason: failure.reason,
                    }),
            )),
            Err(failure) if failure.class == DoorFailureClass::NotFound => Ok(None),
            Err(failure) => Err(failure),
        }
    }

    fn get(&self, path: &str, reading: &Reading<'_>) -> Result<Value, DoorFailure> {
        self.api.call(
            reading.token,
            &Method::GET,
            path,
            &Body::Empty,
            reading.deadline,
        )
    }

    fn threads_that_may_hold(
        &self,
        listed: Listed,
        message: &str,
        channel: &str,
        reading: &Reading<'_>,
    ) -> Result<Vec<String>, DoorFailure> {
        let (Ok(sent), Some(sent_at)) = (message.parse::<u64>(), sent_at(message)) else {
            return Ok(Vec::new());
        };
        let threads = match listed {
            Listed::Open => self.open_threads(channel, reading)?,
            Listed::Archived => self.threads_archived_since(sent_at, channel, reading)?,
        };
        let number = |thread: &Value, field: &str| {
            thread
                .get(field)
                .and_then(Value::as_str)
                .and_then(|id| id.parse::<u64>().ok())
        };
        Ok(threads
            .iter()
            .filter(|thread| thread.get("parent_id").and_then(Value::as_str) == Some(channel))
            .filter(|thread| number(thread, "id").is_some_and(|id| id < sent))
            .filter(|thread| number(thread, "last_message_id").is_none_or(|last| sent <= last))
            .filter_map(|thread| thread.get("id").and_then(Value::as_str))
            .filter(|thread| snowflake(thread))
            .map(str::to_owned)
            .collect())
    }

    fn open_threads(
        &self,
        channel: &str,
        reading: &Reading<'_>,
    ) -> Result<Vec<Value>, DoorFailure> {
        let read = self.get(&format!("channels/{channel}"), reading)?;
        let guild = read
            .get("guild_id")
            .and_then(Value::as_str)
            .filter(|guild| snowflake(guild))
            .ok_or_else(|| unlisted(channel, "guild"))?;
        threads_of(
            self.get(&format!("guilds/{guild}/threads/active"), reading)?,
            channel,
        )
    }

    fn threads_archived_since(
        &self,
        sent_at: Timestamp,
        channel: &str,
        reading: &Reading<'_>,
    ) -> Result<Vec<Value>, DoorFailure> {
        let newest = format!("channels/{channel}/threads/archived/public?limit={ARCHIVED_PAGE}");
        let mut path = newest.clone();
        let mut since = Vec::new();
        loop {
            let page = self.get(&path, reading)?;
            let more = page
                .get("has_more")
                .and_then(Value::as_bool)
                .ok_or_else(|| unlisted(channel, "end of the list"))?;
            let mut oldest = None;
            for thread in threads_of(page, channel)? {
                let archived_at =
                    archived_at(&thread).ok_or_else(|| unlisted(channel, "archive time"))?;
                if archived_at.as_second() < sent_at.as_second() {
                    return Ok(since);
                }
                oldest = Some(archived_at);
                since.push(thread);
            }
            if !more {
                return Ok(since);
            }
            let oldest = oldest.ok_or_else(|| unlisted(channel, "thread to read on from"))?;
            path = format!("{newest}&before={oldest}");
        }
    }

    fn found(
        &self,
        found: &Value,
        message: &str,
        place: &DoorPlace,
        channel: &str,
        reading: &Reading<'_>,
    ) -> Result<SourceAnswer, DoorFailure> {
        let unlike = || {
            DoorFailure::new(
                DoorFailureClass::Unavailable,
                format!("Discord's answer for message {message} in {channel} is not that message"),
            )
        };
        if found.get("id").and_then(Value::as_str) != Some(message) {
            return Err(unlike());
        }
        let author = found.get("author").ok_or_else(unlike)?;
        let author_id = author
            .get("id")
            .and_then(Value::as_str)
            .ok_or_else(unlike)?;
        let username = author
            .get("username")
            .and_then(Value::as_str)
            .unwrap_or("someone");
        let bot = author.get("bot").and_then(Value::as_bool) == Some(true);
        let role = self.role(place, channel, reading.token, reading.deadline)?;
        Ok(SourceAnswer::Found {
            from_owner: reading.owners.iter().any(|owner| owner == author_id) && !bot,
            author: format!("{username} ({author_id})"),
            place: FoundPlace {
                conversation: discord_ref(channel)?,
                role,
            },
            created: created(message).ok_or_else(unlike)?,
            since: reading.since.map(str::to_owned),
            edited: !found.get("edited_timestamp").is_none_or(Value::is_null),
            content: found
                .get("content")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned(),
        })
    }

    fn role(
        &self,
        place: &DoorPlace,
        channel: &str,
        token: &Secret,
        deadline: Timestamp,
    ) -> Result<PlaceRole, DoorFailure> {
        if let DoorPlace::Channel(named) = place {
            return Ok(role_of(*named));
        }
        if let Some(named) = self.channels.named(channel) {
            return Ok(role_of(named));
        }
        let read = self.api.call(
            token,
            &Method::GET,
            &format!("channels/{channel}"),
            &Body::Empty,
            deadline,
        );
        let read = match read {
            Ok(read) => read,
            Err(failure) if failure.class == DoorFailureClass::NotFound => {
                return Ok(PlaceRole::Other);
            }
            Err(failure) => return Err(failure),
        };
        let thread = read
            .get("type")
            .and_then(Value::as_u64)
            .is_some_and(|kind| THREAD_TYPES.contains(&kind));
        let parent = read.get("parent_id").and_then(Value::as_str);
        Ok(
            match parent
                .filter(|_| thread)
                .and_then(|parent| self.channels.named(parent))
            {
                Some(named) => role_of(named),
                None => PlaceRole::Other,
            },
        )
    }

    fn post(&self, id: &str, job: &PostJob, deadline: Timestamp) -> PostAnswer {
        let mut answer = PostAnswer {
            messages: Vec::new(),
            attachments: Vec::new(),
            failure: None,
            sectioned: !job.followed_by.is_empty(),
        };
        let planned = (|| {
            let token = self.token()?;
            let channel = self.place_id(&job.place)?;
            let opening = if job.mention_owner {
                format!("{} {}", self.owner_mentions()?, job.text)
            } else {
                job.text.clone()
            };
            let sections = std::iter::once((opening.as_str(), job.attachments.as_slice())).chain(
                job.followed_by
                    .iter()
                    .map(|section| (section.text.as_str(), section.attachments.as_slice())),
            );
            let mut contents: Vec<Option<String>> = Vec::new();
            let mut files: Vec<Planned> = Vec::new();
            for (text, attachments) in sections {
                let parts = cut::parts(text, LIMIT);
                if parts.is_empty() {
                    return Err(DoorFailure::new(
                        DoorFailureClass::Refused,
                        "nothing to post: the text is blank",
                    ));
                }
                let (carried, file_messages) = plan(&self.staging, attachments)?;
                let before = contents.len();
                let messages = parts.len().max(file_messages);
                files.extend(carried.into_iter().map(|file| Planned {
                    message: before + file.message,
                    ..file
                }));
                contents.extend(parts.into_iter().map(Some));
                contents.resize(before + messages, None);
            }
            Ok((token, channel, contents, files))
        })();
        let (token, channel, contents, files) = match planned {
            Ok(planned) => planned,
            Err(failure) => {
                answer.failure = Some(failure);
                return answer;
            }
        };
        let total = contents.len();
        let path = format!("channels/{channel}/messages");
        for (part, content) in contents.iter().enumerate() {
            let mut payload = Map::new();
            if let Some(text) = content {
                payload.insert("content".to_owned(), Value::from(text.clone()));
            }
            payload.insert("allowed_mentions".to_owned(), mentions(job.mentions));
            if job.flags != 0 {
                payload.insert("flags".to_owned(), Value::from(job.flags));
            }
            payload.insert("nonce".to_owned(), Value::from(nonce(id, part)));
            payload.insert("enforce_nonce".to_owned(), Value::from(true));
            let carried: Vec<&Planned> = files.iter().filter(|file| file.message == part).collect();
            let body = form(Value::Object(payload), &carried);
            let sent = self
                .api
                .call_again_if_unanswered(&token, &Method::POST, &path, &body, deadline)
                .and_then(|reply| {
                    reply
                        .get("id")
                        .and_then(Value::as_str)
                        .filter(|id| snowflake(id))
                        .ok_or_else(|| {
                            DoorFailure::new(
                                DoorFailureClass::Unavailable,
                                "Discord's answer to a post held no message id",
                            )
                        })
                        .and_then(discord_ref)
                });
            match sent {
                Ok(message) => {
                    for file in &carried {
                        answer.attachments.push(PostedAttachment {
                            message: message.clone(),
                            name: file.name.clone(),
                        });
                    }
                    answer.messages.push(message);
                }
                Err(failure) => {
                    let posted = match answer.messages.len() {
                        0 => "nothing was posted".to_owned(),
                        1 => format!("1 of {total} parts was posted"),
                        sent => format!("{sent} of {total} parts were posted"),
                    };
                    answer.failure = Some(DoorFailure::new(
                        failure.class,
                        format!("{}; {posted}", failure.reason),
                    ));
                    return answer;
                }
            }
        }
        answer
    }

    fn edit(&self, job: &EditJob, deadline: Timestamp) -> DoneAnswer {
        done((|| {
            let token = self.token()?;
            let channel = self.place_id(&job.place)?;
            let message = discord_id(&job.message, "message")?;
            let text = job.text.trim_end();
            let length = text.chars().count();
            if text.is_empty() || length > LIMIT {
                return Err(DoorFailure::new(
                    DoorFailureClass::Refused,
                    format!("an edit is one message of 1 to {LIMIT} characters, not {length}"),
                ));
            }
            let body =
                Body::Json(json!({"content": text, "allowed_mentions": mentions(job.mentions)}));
            self.api.call(
                &token,
                &Method::PATCH,
                &format!("channels/{channel}/messages/{message}"),
                &body,
                deadline,
            )?;
            Ok(())
        })())
    }

    fn retract(&self, job: &RetractJob, deadline: Timestamp) -> DoneAnswer {
        done((|| {
            let token = self.token()?;
            let channel = self.place_id(&job.place)?;
            let message = discord_id(&job.message, "message")?;
            let path = format!("channels/{channel}/messages/{message}");
            let nothing = |failure: DoorFailure| {
                DoorFailure::new(
                    failure.class,
                    format!("{}; nothing was retracted", failure.reason),
                )
            };
            let bot = self
                .api
                .call(&token, &Method::GET, "users/@me", &Body::Empty, deadline)
                .map_err(nothing)?;
            let shown = self
                .api
                .call(&token, &Method::GET, &path, &Body::Empty, deadline)
                .map_err(nothing)?;
            let bot = bot
                .get("id")
                .and_then(Value::as_str)
                .filter(|id| snowflake(id));
            let own = bot.is_some()
                && shown.pointer("/author/id").and_then(Value::as_str) == bot
                && shown
                    .get("attachments")
                    .and_then(Value::as_array)
                    .is_some_and(|attachments| !attachments.is_empty());
            if !own {
                return Err(DoorFailure::new(
                    DoorFailureClass::Refused,
                    format!(
                        "Discord does not show message {message} in {channel} as the bot's own with images, so nothing was retracted"
                    ),
                ));
            }
            self.api
                .call(&token, &Method::DELETE, &path, &Body::Empty, deadline)
                .map_err(nothing)?;
            Ok(())
        })())
    }

    fn open(&self, job: &ConversationOpenJob, deadline: Timestamp) -> ConversationOpenAnswer {
        let opened = (|| {
            let token = self.token()?;
            let parent = self.channel_id(job.parent)?;
            let name: String = job.name.chars().take(NAME_LIMIT).collect();
            if name.trim().is_empty() {
                return Err(DoorFailure::new(
                    DoorFailureClass::Refused,
                    "a conversation's name is blank",
                ));
            }
            let reply = match &job.from_message {
                Some(message) => {
                    let message = discord_id(message, "message")?;
                    let body = json!({"name": name, "auto_archive_duration": ARCHIVE_MINUTES});
                    self.api
                        .call_unless_coded(
                            &token,
                            &Method::POST,
                            &format!("channels/{parent}/messages/{message}/threads"),
                            &Body::Json(body),
                            deadline,
                            THREAD_EXISTS,
                        )?
                        .unwrap_or_else(|| json!({"id": message}))
                }
                None => {
                    let body = json!({"name": name, "type": PUBLIC_THREAD, "auto_archive_duration": ARCHIVE_MINUTES});
                    self.api.call(
                        &token,
                        &Method::POST,
                        &format!("channels/{parent}/threads"),
                        &Body::Json(body),
                        deadline,
                    )?
                }
            };
            reply
                .get("id")
                .and_then(Value::as_str)
                .filter(|id| snowflake(id))
                .ok_or_else(|| {
                    DoorFailure::new(
                        DoorFailureClass::Unavailable,
                        "Discord's answer to opening a thread held no thread id",
                    )
                })
                .and_then(discord_ref)
        })();
        match opened {
            Ok(conversation) => ConversationOpenAnswer {
                conversation: Some(conversation),
                failure: None,
            },
            Err(failure) => ConversationOpenAnswer {
                conversation: None,
                failure: Some(failure),
            },
        }
    }

    fn archive(
        &self,
        job: &ConversationArchiveJob,
        deadline: Timestamp,
    ) -> ConversationArchiveAnswer {
        let archived = (|| {
            let token = self.token()?;
            let conversation = discord_id(&job.conversation, "conversation")?;
            let path = format!("channels/{conversation}");
            let read = self
                .api
                .call(&token, &Method::GET, &path, &Body::Empty, deadline)?;
            let Some(metadata) = read
                .get("thread_metadata")
                .filter(|metadata| metadata.is_object())
            else {
                return Err(DoorFailure::new(
                    DoorFailureClass::Refused,
                    format!("Discord shows {conversation} as no thread, so it was not archived"),
                ));
            };
            if metadata.get("archived").and_then(Value::as_bool) == Some(true) {
                return Ok(true);
            }
            self.api.call(
                &token,
                &Method::PATCH,
                &path,
                &Body::Json(json!({"archived": true})),
                deadline,
            )?;
            Ok(false)
        })();
        match archived {
            Ok(already) => ConversationArchiveAnswer {
                already,
                failure: None,
            },
            Err(failure) => ConversationArchiveAnswer {
                already: false,
                failure: Some(failure),
            },
        }
    }
}

fn answered<T: Refers>(fields: &T, run: impl FnOnce(&T) -> DoorJobResult) -> DoorJobResult {
    for (reference, what) in fields.references() {
        if let Err(failure) = discord_id(reference, what) {
            return door::failed(&failure);
        }
    }
    run(fields)
}

trait Refers {
    fn references(&self) -> Vec<(&DoorRef, &'static str)>;
}

fn place_reference(place: &DoorPlace) -> Option<(&DoorRef, &'static str)> {
    match place {
        DoorPlace::Channel(_) => None,
        DoorPlace::Conversation(conversation) => Some((conversation, "conversation")),
    }
}

impl Refers for ReadSourceJob {
    fn references(&self) -> Vec<(&DoorRef, &'static str)> {
        std::iter::once((&self.message, "message"))
            .chain(self.places.iter().filter_map(place_reference))
            .chain(self.since.iter().map(|since| (since, "message")))
            .collect()
    }
}

impl Refers for PostJob {
    fn references(&self) -> Vec<(&DoorRef, &'static str)> {
        place_reference(&self.place).into_iter().collect()
    }
}

impl Refers for EditJob {
    fn references(&self) -> Vec<(&DoorRef, &'static str)> {
        std::iter::once((&self.message, "message"))
            .chain(place_reference(&self.place))
            .collect()
    }
}

impl Refers for RetractJob {
    fn references(&self) -> Vec<(&DoorRef, &'static str)> {
        std::iter::once((&self.message, "message"))
            .chain(place_reference(&self.place))
            .collect()
    }
}

impl Refers for ConversationOpenJob {
    fn references(&self) -> Vec<(&DoorRef, &'static str)> {
        self.from_message
            .iter()
            .map(|message| (message, "message"))
            .collect()
    }
}

impl Refers for ConversationArchiveJob {
    fn references(&self) -> Vec<(&DoorRef, &'static str)> {
        vec![(&self.conversation, "conversation")]
    }
}

fn done(outcome: Result<(), DoorFailure>) -> DoneAnswer {
    DoneAnswer {
        failure: outcome.err(),
    }
}

fn role_of(channel: DoorChannel) -> PlaceRole {
    match channel {
        DoorChannel::Coordinator => PlaceRole::Coordinator,
        DoorChannel::Interview => PlaceRole::Interview,
        DoorChannel::Topic => PlaceRole::Topic,
        DoorChannel::Assistant => PlaceRole::Assistant,
    }
}

fn nonce(job: &str, part: usize) -> String {
    let id: String = job
        .strip_prefix("job-")
        .unwrap_or(job)
        .chars()
        .take(NONCE_ID_CHARACTERS)
        .collect();
    format!("{id}-{part}")
}

fn mentions(mentions: DoorMentions) -> Value {
    match mentions {
        DoorMentions::Users => json!({"parse": ["users"]}),
        DoorMentions::None => json!({"parse": []}),
    }
}

#[must_use]
pub fn snowflake(id: &str) -> bool {
    !id.is_empty() && id.len() <= 20 && id.bytes().all(|byte| byte.is_ascii_digit())
}

fn discord_id(reference: &DoorRef, what: &str) -> Result<String, DoorFailure> {
    if reference.door() == "discord" && snowflake(reference.id()) {
        Ok(reference.id().to_owned())
    } else {
        Err(DoorFailure::new(
            DoorFailureClass::Bug,
            format!("{reference} is no Discord {what} id"),
        ))
    }
}

fn discord_ref(id: &str) -> Result<DoorRef, DoorFailure> {
    DoorRef::discord(id).map_err(|error| DoorFailure::new(DoorFailureClass::Bug, error.to_string()))
}

#[must_use]
pub fn created(id: &str) -> Option<String> {
    sent_at(id).map(|at| format!("{at:.0}"))
}

fn sent_at(id: &str) -> Option<Timestamp> {
    let id: u64 = id.parse().ok()?;
    let milliseconds = i64::try_from(id >> 22)
        .ok()?
        .checked_add(DISCORD_EPOCH_MS)?;
    Timestamp::from_millisecond(milliseconds).ok()
}

fn archived_at(thread: &Value) -> Option<Timestamp> {
    thread
        .get("thread_metadata")?
        .get("archive_timestamp")?
        .as_str()?
        .parse()
        .ok()
}

fn threads_of(mut answer: Value, channel: &str) -> Result<Vec<Value>, DoorFailure> {
    match answer.get_mut("threads").map(Value::take) {
        Some(Value::Array(threads)) => Ok(threads),
        Some(
            Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) | Value::Object(_),
        )
        | None => Err(unlisted(channel, "threads")),
    }
}

fn unlisted(channel: &str, what: &str) -> DoorFailure {
    DoorFailure::new(
        DoorFailureClass::Unavailable,
        format!("Discord's answer names no {what}, so the threads under {channel} are not known"),
    )
}

struct Planned {
    name: String,
    content_type: &'static str,
    bytes: Vec<u8>,
    message: usize,
}

fn plan(
    staging: &Path,
    attachments: &[door::DoorAttachment],
) -> Result<(Vec<Planned>, usize), DoorFailure> {
    let mut planned = Vec::with_capacity(attachments.len());
    let (mut messages, mut in_message, mut bytes) = (0_usize, 0_usize, 0_u64);
    for attachment in attachments {
        let (content_type, opened) = staged_image(staging, attachment)?;
        let size = u64::try_from(opened.bytes.len()).unwrap_or(u64::MAX);
        if planned.is_empty() || in_message == MAX_FILES || bytes + size + FRAMING > MAX_REQUEST {
            messages += 1;
            in_message = 0;
            bytes = 0;
        }
        planned.push(Planned {
            name: attachment.name.clone(),
            content_type,
            bytes: opened.bytes,
            message: messages - 1,
        });
        in_message += 1;
        bytes += size;
    }
    Ok((planned, messages))
}

fn staged_image(
    staging: &Path,
    attachment: &door::DoorAttachment,
) -> Result<(&'static str, Opened), DoorFailure> {
    let shown = attachment.path.display();
    let refused = |reason: String| DoorFailure::new(DoorFailureClass::Refused, reason);
    let cannot = |why: &str| refused(format!("cannot attach {shown}: {why}"));
    if let Some(fault) = door::name_fault(&attachment.name) {
        return Err(cannot(fault));
    }
    if attachment.path.parent() != Some(staging) {
        return Err(cannot("it is not a file teamd staged"));
    }
    let opened = read_once(&attachment.path, MAX_FILE).map_err(|unread| match unread {
        Unread::Missing => refused(format!("no image to attach: {shown}")),
        Unread::Link => cannot("it is a link"),
        Unread::TooLong(size) => cannot(&format!(
            "{size} bytes is over Discord's {MAX_FILE} on one file"
        )),
    })?;
    if opened.links != 1 {
        return Err(cannot("it is a link"));
    }
    if opened.bytes.is_empty() {
        return Err(cannot("it is empty"));
    }
    let content_type = door::image_type(&opened.bytes)
        .or_else(|| door::markdown_type(&attachment.name, &opened.bytes))
        .ok_or_else(|| cannot("not a PNG, JPEG, WebP or GIF by its first bytes"))?;
    Ok((content_type, opened))
}

fn form(payload: Value, files: &[&Planned]) -> Body {
    if files.is_empty() {
        return Body::Json(payload);
    }
    let payload = payload.to_string();
    let boundary = (0_u64..)
        .map(|number| format!("door-discord-{number:016x}"))
        .find(|boundary| {
            let needle = boundary.as_bytes();
            !payload.contains(boundary.as_str())
                && files.iter().all(|file| {
                    !file
                        .bytes
                        .windows(needle.len())
                        .any(|window| window == needle)
                })
        })
        .unwrap_or_default();
    let mut body = Vec::new();
    body.extend_from_slice(
        format!(
            "--{boundary}\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n{payload}\r\n"
        )
        .as_bytes(),
    );
    for (number, file) in files.iter().enumerate() {
        let name = file.name.replace('\\', "\\\\").replace('"', "\\\"");
        let kind = file.content_type;
        body.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Disposition: form-data; name=\"files[{number}]\"; filename=\"{name}\"\r\nContent-Type: {kind}\r\n\r\n"
            )
            .as_bytes(),
        );
        body.extend_from_slice(&file.bytes);
        body.extend_from_slice(b"\r\n");
    }
    body.extend_from_slice(format!("--{boundary}--\r\n").as_bytes());
    Body::Form {
        boundary,
        bytes: Bytes::from(body),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn message_id(milliseconds: u64, sequence: u64) -> String {
        (((milliseconds - DISCORD_EPOCH_MS.unsigned_abs()) << 22) + sequence).to_string()
    }

    #[test]
    fn a_message_id_gives_its_creation_second() {
        assert_eq!(
            created(&message_id(1_462_015_105_796, 131_079)).as_deref(),
            Some("2016-04-30T11:18:25Z")
        );
        assert_eq!(created("not a number"), None);
    }

    #[test]
    fn a_snowflake_is_digits_alone() {
        assert!(snowflake(&u64::MAX.to_string()));
        for refused in ["", "12a", "../users/@me", &"1".repeat(21)] {
            assert!(!snowflake(refused), "{refused}");
        }
    }
}
