use std::collections::BTreeSet;
use std::fs;
use std::io::Read;
use std::path::PathBuf;

use hyper::Method;
use hyper::body::Bytes;
use jiff::Timestamp;
use serde_json::{Map, Value, json};
use team_api::door::{
    self, ConversationArchiveAnswer, ConversationArchiveJob, ConversationOpenAnswer,
    ConversationOpenJob, DoneAnswer, DoorChannel, DoorFailure, DoorFailureClass, DoorMentions,
    DoorPlace, DoorRef, EditJob, FoundPlace, PlaceRole, PostAnswer, PostJob, PostedAttachment,
    ReadSourceJob, RetractJob, SourceAnswer,
};
use team_api::wire::{DoorJob, DoorJobKind, DoorJobResult};

use crate::config::{Channels, Discord, Secret};
use crate::cut::{self, LIMIT};
use crate::discord::{Api, Body};

pub const MAX_FILES: usize = 10;
pub const MAX_FILE: u64 = 20 * 1024 * 1024;
pub const MAX_REQUEST: u64 = 25 * 1024 * 1024;
pub const FRAMING: u64 = 64 * 1024;
pub const NAME_LIMIT: usize = 100;
pub const ARCHIVE_MINUTES: u64 = 1440;
pub const PRIVATE_THREAD: u64 = 11;
pub const DISCORD_EPOCH_MS: i64 = 1_420_070_400_000;
const THREAD_TYPES: [u64; 3] = [10, 11, 12];

struct Reading<'a> {
    token: &'a Secret,
    owners: &'a BTreeSet<String>,
    deadline: Timestamp,
}

pub struct Door {
    api: Api,
    channels: Channels,
    discord: Discord,
}

impl Door {
    #[must_use]
    pub fn new(api: Api, channels: Channels, discord: Discord) -> Door {
        Door {
            api,
            channels,
            discord,
        }
    }

    #[must_use]
    pub fn answer(&self, job: &DoorJob) -> DoorJobResult {
        let given = job.deadline.parse::<Timestamp>().ok();
        let deadline = given.unwrap_or_else(Timestamp::now);
        if given.is_some_and(|given| given <= Timestamp::now()) {
            let reason = format!(
                "the {} job's deadline, {}, passed before door-discord reached it, so nothing was done",
                job.kind.name(),
                job.deadline
            );
            return match job.kind {
                DoorJobKind::ReadSource => door::result(&SourceAnswer::Unreachable { reason }),
                DoorJobKind::Post
                | DoorJobKind::Edit
                | DoorJobKind::Retract
                | DoorJobKind::ConversationOpen
                | DoorJobKind::ConversationArchive => {
                    door::failed(&DoorFailure::new(DoorFailureClass::Unavailable, reason))
                }
            };
        }
        match job.kind {
            DoorJobKind::ReadSource => door::result(&match door::fields::<ReadSourceJob>(job) {
                Ok(fields) => self.read_source(&fields, deadline),
                Err(reason) => SourceAnswer::Unreachable { reason },
            }),
            DoorJobKind::Post => answered(door::fields::<PostJob>(job), |fields| {
                door::result(&self.post(&fields, deadline))
            }),
            DoorJobKind::Edit => answered(door::fields::<EditJob>(job), |fields| {
                door::result(&self.edit(&fields, deadline))
            }),
            DoorJobKind::Retract => answered(door::fields::<RetractJob>(job), |fields| {
                door::result(&self.retract(&fields, deadline))
            }),
            DoorJobKind::ConversationOpen => {
                answered(door::fields::<ConversationOpenJob>(job), |fields| {
                    door::result(&self.open(&fields, deadline))
                })
            }
            DoorJobKind::ConversationArchive => {
                answered(door::fields::<ConversationArchiveJob>(job), |fields| {
                    door::result(&self.archive(&fields, deadline))
                })
            }
        }
    }

    fn token(&self) -> Result<Secret, DoorFailure> {
        self.discord
            .bot_token()
            .map_err(|reason| DoorFailure::new(DoorFailureClass::Refused, reason))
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

    fn read_source(&self, job: &ReadSourceJob, deadline: Timestamp) -> SourceAnswer {
        let unreachable = |reason: String| SourceAnswer::Unreachable {
            reason: format!("{reason}, so the source cannot be read"),
        };
        let token = match self.discord.bot_token() {
            Ok(token) => token,
            Err(reason) => return unreachable(reason),
        };
        let owners = match self.discord.owners() {
            Ok(owners) => owners,
            Err(reason) => return unreachable(reason),
        };
        let Ok(message) = discord_id(&job.message, "message") else {
            return SourceAnswer::NotFound;
        };
        let mut misses = Vec::new();
        for place in &job.places {
            let channel = match self.place_id(place) {
                Ok(channel) => channel,
                Err(failure) => {
                    misses.push(failure.reason);
                    continue;
                }
            };
            let path = format!("channels/{channel}/messages/{message}");
            match self
                .api
                .call(&token, &Method::GET, &path, &Body::Empty, deadline)
            {
                Ok(found) => {
                    let reading = Reading {
                        token: &token,
                        owners: &owners,
                        deadline,
                    };
                    return self
                        .found(&found, &message, place, &channel, &reading)
                        .unwrap_or_else(|failure| SourceAnswer::Unreachable {
                            reason: failure.reason,
                        });
                }
                Err(failure) if failure.class == DoorFailureClass::NotFound => {}
                Err(failure) => misses.push(failure.reason),
            }
        }
        if misses.is_empty() {
            SourceAnswer::NotFound
        } else {
            SourceAnswer::Unreachable {
                reason: misses.join("; "),
            }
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
            from_owner: reading.owners.contains(author_id) && !bot,
            author: format!("{username} ({author_id})"),
            place: FoundPlace {
                conversation: discord_ref(channel)?,
                role,
            },
            created: created(message).ok_or_else(unlike)?,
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

    fn post(&self, job: &PostJob, deadline: Timestamp) -> PostAnswer {
        let mut answer = PostAnswer {
            messages: Vec::new(),
            attachments: Vec::new(),
            failure: None,
        };
        let planned = (|| {
            let token = self.token()?;
            let channel = self.place_id(&job.place)?;
            let parts = cut::parts(&job.text, LIMIT);
            if parts.is_empty() {
                return Err(DoorFailure::new(
                    DoorFailureClass::Refused,
                    "nothing to post: the text is blank",
                ));
            }
            let (files, file_messages) = plan(&job.attachments)?;
            Ok((token, channel, parts, files, file_messages))
        })();
        let (token, channel, parts, files, file_messages) = match planned {
            Ok(planned) => planned,
            Err(failure) => {
                answer.failure = Some(failure);
                return answer;
            }
        };
        let total = parts.len().max(file_messages);
        let path = format!("channels/{channel}/messages");
        for part in 0..total {
            let mut payload = Map::new();
            if let Some(text) = parts.get(part) {
                payload.insert("content".to_owned(), Value::from(text.clone()));
            }
            payload.insert("allowed_mentions".to_owned(), mentions(job.mentions));
            if job.flags != 0 {
                payload.insert("flags".to_owned(), Value::from(job.flags));
            }
            let carried: Vec<&Planned> = files.iter().filter(|file| file.message == part).collect();
            let sent = form(Value::Object(payload), &carried)
                .and_then(|body| self.api.call(&token, &Method::POST, &path, &body, deadline))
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
            let body = Body::Json(
                json!({"content": text, "allowed_mentions": mentions(DoorMentions::Users)}),
            );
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
            let (path, body) = match &job.from_message {
                Some(message) => (
                    format!(
                        "channels/{parent}/messages/{}/threads",
                        discord_id(message, "message")?
                    ),
                    json!({"name": name, "auto_archive_duration": ARCHIVE_MINUTES}),
                ),
                None => (
                    format!("channels/{parent}/threads"),
                    json!({"name": name, "type": PRIVATE_THREAD, "auto_archive_duration": ARCHIVE_MINUTES}),
                ),
            };
            let reply = self
                .api
                .call(&token, &Method::POST, &path, &Body::Json(body), deadline)?;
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

fn answered<T>(fields: Result<T, String>, run: impl FnOnce(T) -> DoorJobResult) -> DoorJobResult {
    match fields {
        Ok(fields) => run(fields),
        Err(reason) => door::failed(&DoorFailure::new(DoorFailureClass::Bug, reason)),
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
            DoorFailureClass::Refused,
            format!("{reference} is no Discord {what} id"),
        ))
    }
}

fn discord_ref(id: &str) -> Result<DoorRef, DoorFailure> {
    DoorRef::discord(id).map_err(|error| DoorFailure::new(DoorFailureClass::Bug, error.to_string()))
}

#[must_use]
pub fn created(id: &str) -> Option<String> {
    let id: u64 = id.parse().ok()?;
    let milliseconds = i64::try_from(id >> 22)
        .ok()?
        .checked_add(DISCORD_EPOCH_MS)?;
    let at = Timestamp::from_millisecond(milliseconds).ok()?;
    Some(format!("{at:.0}"))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Planned {
    pub path: PathBuf,
    pub name: String,
    pub content_type: Option<&'static str>,
    pub message: usize,
}

pub fn plan(attachments: &[door::DoorAttachment]) -> Result<(Vec<Planned>, usize), DoorFailure> {
    let refused = |reason: String| DoorFailure::new(DoorFailureClass::Refused, reason);
    let mut planned = Vec::with_capacity(attachments.len());
    let (mut messages, mut in_message, mut bytes) = (0_usize, 0_usize, 0_u64);
    for attachment in attachments {
        let shown = attachment.path.display();
        if attachment.name.is_empty()
            || attachment.name.contains('/')
            || attachment.name.chars().any(char::is_control)
        {
            return Err(refused(format!(
                "cannot attach {shown}: its name is empty or holds a slash or a control character"
            )));
        }
        let size = fs::metadata(&attachment.path)
            .ok()
            .filter(fs::Metadata::is_file)
            .map(|metadata| metadata.len())
            .ok_or_else(|| refused(format!("no image to attach: {shown}")))?;
        if size == 0 {
            return Err(refused(format!("cannot attach {shown}: it is empty")));
        }
        if size > MAX_FILE {
            return Err(refused(format!(
                "cannot attach {shown}: {size} bytes is over Discord's {MAX_FILE} on one file"
            )));
        }
        if planned.is_empty() || in_message == MAX_FILES || bytes + size + FRAMING > MAX_REQUEST {
            messages += 1;
            in_message = 0;
            bytes = 0;
        }
        planned.push(Planned {
            path: attachment.path.clone(),
            name: attachment.name.clone(),
            content_type: image_type(&attachment.path),
            message: messages - 1,
        });
        in_message += 1;
        bytes += size;
    }
    Ok((planned, messages))
}

#[must_use]
pub fn image_type(path: &std::path::Path) -> Option<&'static str> {
    let mut head = [0_u8; 12];
    let mut file = fs::File::open(path).ok()?;
    let mut read = 0;
    while read < head.len() {
        match file.read(&mut head[read..]) {
            Ok(0) | Err(_) => break,
            Ok(count) => read += count,
        }
    }
    let head = &head[..read];
    if head.starts_with(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]) {
        Some("image/png")
    } else if head.starts_with(&[0xff, 0xd8, 0xff]) {
        Some("image/jpeg")
    } else if head.starts_with(b"GIF87a") || head.starts_with(b"GIF89a") {
        Some("image/gif")
    } else if head.len() == 12 && head.starts_with(b"RIFF") && &head[8..12] == b"WEBP" {
        Some("image/webp")
    } else {
        None
    }
}

fn form(payload: Value, files: &[&Planned]) -> Result<Body, DoorFailure> {
    if files.is_empty() {
        return Ok(Body::Json(payload));
    }
    let mut contents = Vec::with_capacity(files.len());
    for file in files {
        let bytes = fs::read(&file.path).map_err(|cause| {
            DoorFailure::new(
                DoorFailureClass::Refused,
                format!("cannot attach {}: {cause}", file.path.display()),
            )
        })?;
        contents.push(bytes);
    }
    let payload = payload.to_string();
    let boundary = (0_u64..)
        .map(|number| format!("door-discord-{number:016x}"))
        .find(|boundary| {
            let needle = boundary.as_bytes();
            !payload.contains(boundary.as_str())
                && contents
                    .iter()
                    .all(|content| !content.windows(needle.len()).any(|window| window == needle))
        })
        .unwrap_or_default();
    let mut body = Vec::new();
    body.extend_from_slice(
        format!(
            "--{boundary}\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n{payload}\r\n"
        )
        .as_bytes(),
    );
    for (number, (file, content)) in files.iter().zip(contents).enumerate() {
        let name = file.name.replace('\\', "\\\\").replace('"', "\\\"");
        let kind = file.content_type.unwrap_or("application/octet-stream");
        body.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Disposition: form-data; name=\"files[{number}]\"; filename=\"{name}\"\r\nContent-Type: {kind}\r\n\r\n"
            )
            .as_bytes(),
        );
        body.extend_from_slice(&content);
        body.extend_from_slice(b"\r\n");
    }
    body.extend_from_slice(format!("--{boundary}--\r\n").as_bytes());
    Ok(Body::Form {
        boundary,
        bytes: Bytes::from(body),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_message_id_gives_its_creation_second() {
        assert_eq!(
            created("175928847299117063").as_deref(),
            Some("2016-04-30T11:18:25Z")
        );
        assert_eq!(created("not a number"), None);
    }

    #[test]
    fn a_snowflake_is_digits_alone() {
        assert!(snowflake("1562486564871995482"));
        for refused in ["", "12a", "../users/@me", "123456789012345678901"] {
            assert!(!snowflake(refused), "{refused}");
        }
    }
}
