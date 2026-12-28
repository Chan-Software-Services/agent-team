use std::ffi::OsString;
use std::fs;
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};
use team_api::door::{
    DoorChannel, DoorFailure, DoorFailureClass, DoorMentions, DoorPlace, PostJob,
};
use team_api::wire::{InboxAnswer, PostInboxAnswer, PostInboxRequest};
use team_core::{effects, ledger};
use team_model::effect::{EffectKey, EffectKind};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::event::{InboxPosted, InboxPostedPlace, InboxShown, NewEvent};
use team_model::ids::{DoorRef, ItemId};
use team_model::lease::{ASSISTANT_POSTS, POSTS};
use team_model::lifecycle::{Status, StowState, TABLE};
use team_platform::{Finished, ProcessSpec, Stdio};

use crate::api::Shared;
use crate::asks::push_due;
use crate::inbox;
use crate::posts::{self, Failure, append_all, door_failed};
use crate::staged::Staged;

pub const MESSAGE_LIMIT: usize = 2000;
pub const SUPPRESS_EMBEDS: u64 = 4;
pub const LEVEL: &str = "bin/team-level";
pub const LEVEL_LIMIT: Duration = Duration::from_secs(30);
pub const TIMERS: &str = "bin/team-timers";
pub const HEALTH_LIMIT: Duration = Duration::from_secs(10);
pub const HEALTH_CUT: usize = 150;
pub const SURFACE: &str = "team-inbox";
pub const DIGEST_FOOT: &str = "-# Answer by number in #coordinator, or in the linked thread; the four words count there, not here.";
const GUILD_FILE: &str = "inbox.json";

pub async fn post(
    shared: Arc<Shared>,
    request: PostInboxRequest,
) -> Result<PostInboxAnswer, Error> {
    post_list(shared, request, false).await
}

pub async fn post_list(
    shared: Arc<Shared>,
    request: PostInboxRequest,
    mention_owner: bool,
) -> Result<PostInboxAnswer, Error> {
    let digest = match &request.assistant {
        Some(digest) => Some((
            read_part("--head", &digest.head)?,
            read_part("--tail", &digest.tail)?,
            digest.unblocks,
        )),
        None => None,
    };
    let does = if digest.is_some() {
        ASSISTANT_POSTS
    } else {
        POSTS
    };
    posts::lease_refusal(&shared, does).await?;
    let (listed, showing) = inbox::list_to_post(&shared).await?;
    let mut warnings = Vec::new();
    match (&listed.as_of, &listed.failure) {
        (None, Some(why)) => {
            return Err(refused(format!("the inbox is not posted: {why}")));
        }
        (Some(at), Some(why)) => {
            warnings.push(format!("the derived items are as of {at}: {why}"));
        }
        (_, None) => {}
    }
    let list: Vec<String> = listed
        .text
        .trim_end_matches('\n')
        .split('\n')
        .map(str::to_owned)
        .collect();
    let lines = match &digest {
        Some((head, tail, unblocks)) => digest_lines(head, &digest_waiting(&list, *unblocks), tail),
        None => {
            let mut lines = list;
            if let Some(line) = resources(&shared, &mut warnings).await? {
                lines.push(line);
            }
            if let Some(line) = health(&shared, &mut warnings).await? {
                lines.push(line);
            }
            lines.push(foot(!listed.items.is_empty(), unix_now()));
            lines
        }
    };
    let messages = pack(&lines, MESSAGE_LIMIT);
    scan(&shared, &messages).await?;
    let (channel, place) = if digest.is_some() {
        (DoorChannel::Assistant, InboxPostedPlace::Assistant)
    } else {
        (DoorChannel::Coordinator, InboxPostedPlace::Coordinator)
    };
    let id = format!("inbox-{}", posts::random_hex()?);
    let key = EffectKey {
        effect: EffectKind::DoorPost.into(),
        target: place.as_str().to_owned(),
        key: id.clone(),
    };
    let mut claimed = shared.snapshot.borrow().effects.as_ref().clone();
    let claim = effects::claim(&mut claimed, "team", &key, posts::now().as_str())?;
    let _acting = posts::claim(&shared, claim).await?;
    let what = if digest.is_some() {
        "the post of the digest"
    } else {
        "the post of the list"
    };
    let mut ids: Vec<String> = Vec::new();
    let mut sent: Vec<&str> = Vec::new();
    let mut failure = None;
    let mut failed_at = 0;
    for (index, text) in messages.iter().enumerate() {
        let named = if messages.len() == 1 {
            what.to_owned()
        } else {
            format!("{what}'s message {} of {}", index + 1, messages.len())
        };
        let job = PostJob {
            place: DoorPlace::Channel(channel),
            text: text.clone(),
            attachments: Vec::new(),
            mentions: if mention_owner && index == 0 {
                DoorMentions::Users
            } else {
                DoorMentions::None
            },
            mention_owner: mention_owner && index == 0,
            flags: SUPPRESS_EMBEDS,
        };
        let answered = posts::run(&shared, &named, job).await;
        let went_now = match answered {
            Ok(answer) => {
                let went_now: Vec<String> = answer
                    .messages
                    .iter()
                    .map(|message| message.id().to_owned())
                    .collect();
                if let Some(door) = answer.failure {
                    failure = Some((named, Failure::Door(door)));
                } else if went_now.is_empty() {
                    failure = Some((
                        named,
                        Failure::Door(DoorFailure::new(
                            DoorFailureClass::Bug,
                            "door-discord answered with no message id",
                        )),
                    ));
                }
                went_now
            }
            Err(error) => {
                failure = Some((named, Failure::Teamd(error)));
                Vec::new()
            }
        };
        if !went_now.is_empty() {
            sent.push(text);
        }
        ids.extend(went_now);
        if failure.is_some() {
            failed_at = index + 1;
            break;
        }
    }
    let settle = match &failure {
        None => effects::Settle::Done,
        Some((_, failure)) => effects::Settle::Failed(sent_before(
            &failure.reason(),
            &ids,
            failed_at,
            messages.len(),
        )),
    };
    let mut lines = vec![effects::settle(
        &mut claimed,
        "team",
        &key,
        &settle,
        posts::now().as_str(),
    )?];
    if !ids.is_empty() {
        lines.push(posted_line(place, &ids, shown(&listed, &sent)?)?);
    }
    let batched = append_all(&shared, lines, None).await?;
    drop(showing);
    if let Some((named, failure)) = failure {
        return Err(match failure {
            Failure::Teamd(error) => error,
            Failure::Door(door) => door_failed(
                &named,
                &DoorFailure {
                    reason: sent_before(&door.reason, &ids, failed_at, messages.len()),
                    ..door
                },
                &[],
            ),
        });
    }
    let channel_id = inbox::channel_id(&shared.code, channel);
    let guild = guild(
        &shared,
        inbox::channel_id(&shared.code, DoorChannel::Coordinator).as_deref(),
    );
    Ok(PostInboxAnswer {
        items: listed.items.len(),
        unwritten: listed.unwritten,
        links: ids
            .iter()
            .map(|message| {
                link(
                    guild.as_deref(),
                    channel_id.as_deref(),
                    place.as_str(),
                    message,
                )
            })
            .collect(),
        messages: ids,
        warnings,
        push: push_due(&batched),
    })
}

fn read_part(option: &str, path: &Path) -> Result<String, Error> {
    fs::read(path)
        .ok()
        .filter(|_| path.is_file())
        .map(|bytes| {
            String::from_utf8_lossy(&bytes)
                .trim_end_matches('\n')
                .to_owned()
        })
        .ok_or_else(|| refused(format!("cannot read {option} {}", path.display())))
}

#[must_use]
pub fn digest_lines(head: &str, waiting: &[String], tail: &str) -> Vec<String> {
    let waiting = waiting.join("\n");
    [head, waiting.as_str(), tail]
        .into_iter()
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join("\n\n")
        .split('\n')
        .map(str::to_owned)
        .collect()
}

fn is_item(line: &str) -> bool {
    line.strip_prefix("- **")
        .and_then(|rest| rest.split_once("** "))
        .is_some_and(|(number, _)| {
            !number.is_empty() && number.bytes().all(|byte| byte.is_ascii_digit())
        })
}

fn without_unblocks(line: &str, zero_only: bool) -> &str {
    const MARK: &str = " - unblocks ";
    line.match_indices(MARK)
        .find_map(|(at, _)| {
            let (before, rest) = line.split_at_checked(at)?;
            let rest = rest.strip_prefix(MARK)?;
            let digits = rest.bytes().take_while(u8::is_ascii_digit).count();
            let (count, after) = rest.split_at(digits);
            let cuts = if zero_only {
                count == "0" && after.is_empty()
            } else {
                digits > 0
                    && (after.is_empty()
                        || after
                            .strip_prefix(" (")
                            .and_then(|inner| inner.strip_suffix(')'))
                            .is_some_and(|inner| !inner.contains(['(', ')'])))
            };
            cuts.then_some(before)
        })
        .unwrap_or(line)
}

#[must_use]
pub fn digest_waiting(lines: &[String], unblocks: bool) -> Vec<String> {
    let mut out: Vec<String> = lines
        .iter()
        .map(|line| {
            if is_item(line) {
                without_unblocks(line, unblocks).to_owned()
            } else {
                line.clone()
            }
        })
        .collect();
    if out.iter().any(|line| is_item(line)) {
        out.push(DIGEST_FOOT.to_owned());
    }
    out
}

#[must_use]
pub fn foot(waits: bool, now: u64) -> String {
    if waits {
        format!("-# Answer by number, as \"1 yes, 2 no\"; posted <t:{now}:R>")
    } else {
        format!("-# Posted <t:{now}:R>")
    }
}

#[must_use]
pub fn pack(lines: &[String], max: usize) -> Vec<String> {
    let mut messages: Vec<String> = Vec::new();
    for line in lines {
        match messages.last_mut() {
            Some(last) if last.chars().count() + 1 + line.chars().count() <= max => {
                last.push('\n');
                last.push_str(line);
            }
            _ => messages.push(line.clone()),
        }
    }
    messages
}

#[must_use]
pub fn cut(text: &str, max: usize) -> String {
    if text.chars().count() > max {
        text.chars().take(max.saturating_sub(3)).collect::<String>() + "..."
    } else {
        text.to_owned()
    }
}

#[must_use]
pub fn resources_line(says: &str, stowed: &[String]) -> String {
    let named = match stowed {
        [] => return format!("Resources: {says}"),
        [one] => one.clone(),
        [rest @ .., last] => format!("{} and {last}", rest.join(", ")),
    };
    format!("Resources: {says}; {named} stowed, waiting to resume")
}

fn unix_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs())
}

fn homely(text: &str) -> String {
    match std::env::var("HOME") {
        Ok(home) if !home.is_empty() => text.replace(&format!("{home}/"), "~/"),
        _ => text.to_owned(),
    }
}

fn last_line(said: &str) -> Option<&str> {
    said.lines().rev().find(|line| !line.trim().is_empty())
}

async fn resources(
    shared: &Arc<Shared>,
    warnings: &mut Vec<String>,
) -> Result<Option<String>, Error> {
    let arguments: Vec<OsString> = vec!["status".into(), "--stored".into(), "--json".into()];
    let shown = format!("{LEVEL} status --stored --json");
    let said = match posts::bounded(shared, LEVEL, arguments, (shown, LEVEL_LIMIT)).await {
        Ok(said) => said,
        Err(error) => Err(error.to_string()),
    };
    let level = said.and_then(|stdout| {
        serde_json::from_str::<Value>(stdout.trim())
            .ok()
            .filter(|level| level["schema"] == "team-level/1")
            .ok_or_else(String::new)
    });
    let level = match level {
        Ok(level) => level,
        Err(said) => {
            let why = last_line(&said).map_or_else(
                || "team-level failed with no reason given".to_owned(),
                homely,
            );
            warnings.push(format!(
                "leaves out the resources line, since team-level status failed: {why}"
            ));
            return Ok(None);
        }
    };
    let Some(says) = level.get("says").and_then(Value::as_str) else {
        return Ok(None);
    };
    let stowed = stowed(shared).await?;
    Ok(Some(resources_line(says, &stowed)))
}

async fn stowed(shared: &Arc<Shared>) -> Result<Vec<String>, Error> {
    let path = ledger::ledger_path(&shared.platform.team_home()?);
    let platform = Arc::clone(&shared.platform);
    let tasks = tokio::task::spawn_blocking(move || ledger::by_task(platform.as_ref(), &path))
        .await
        .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))?;
    Ok(stowed_awaiting_resume(&tasks))
}

#[must_use]
pub fn stowed_awaiting_resume(tasks: &[(String, Vec<Value>)]) -> Vec<String> {
    let mut stowed: Vec<(u64, String)> = tasks
        .iter()
        .filter_map(|(task, events)| {
            let number = task.strip_prefix('T')?.parse::<u64>().ok()?;
            let state = TABLE.fold(events);
            let stow = state.stow.as_ref()?;
            let waits = state.status == Status::Open
                && matches!(stow.state, StowState::Stowed | StowState::Failed)
                && stow.roles != json!([]);
            waits.then(|| (number, task.clone()))
        })
        .collect();
    stowed.sort();
    stowed.into_iter().map(|(_, task)| task).collect()
}

async fn health(shared: &Arc<Shared>, warnings: &mut Vec<String>) -> Result<Option<String>, Error> {
    if shared.platform.machine().is_err() {
        return Ok(None);
    }
    let home = shared.platform.team_home()?;
    let mut spec = ProcessSpec::new(shared.code.join(TIMERS)).args(["health", "--json"]);
    spec.environment = vec![("TEAM_HOME".into(), home.into_os_string())];
    spec.unset_environment = vec!["AGENT_TEAM_ROLE".into(), "AGENT_TEAM_TASK".into()];
    spec.stdin = Stdio::Null;
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let running = Arc::clone(&shared.platform);
    let finished = tokio::task::spawn_blocking(move || {
        let child = running.spawn(&spec)?;
        running.finish(child, Some(HEALTH_LIMIT))
    })
    .await
    .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))));
    let why = match finished {
        Ok(Finished {
            status: Some(status),
            stdout,
            stderr,
        }) => match health_read(status.code(), &stdout, &stderr) {
            Ok(line) => return Ok(line),
            Err(why) => why,
        },
        Ok(Finished { status: None, .. }) => format!(
            "team-timers health timed out after {} s",
            HEALTH_LIMIT.as_secs()
        ),
        Err(error) => error.to_string(),
    };
    let why = homely(&why);
    warnings.push(format!(
        "shows the health as unknown, since team-timers health printed no view: {why}"
    ));
    Ok(Some(format!(
        "**Health**: unknown - {}",
        cut(&why, HEALTH_CUT)
    )))
}

pub fn health_read(
    code: Option<i32>,
    stdout: &str,
    stderr: &str,
) -> Result<Option<String>, String> {
    if let Some(line) = health_view(stdout) {
        return Ok(line);
    }
    Err(match (last_line(stderr), code) {
        (Some(said), _) => said.trim().to_owned(),
        (None, Some(code)) => format!("team-timers health exited {code} with no view"),
        (None, None) => "team-timers health was ended by a signal with no view".to_owned(),
    })
}

#[must_use]
pub fn sent_before(reason: &str, ids: &[String], failed: usize, of: usize) -> String {
    if ids.is_empty() {
        return reason.to_owned();
    }
    let reason = reason
        .strip_suffix("; nothing was posted")
        .unwrap_or(reason);
    format!(
        "{reason}; message {failed} of {of} was not posted, and the {} before it went: {}",
        ids.len(),
        ids.join(", ")
    )
}

#[must_use]
pub fn health_view(stdout: &str) -> Option<Option<String>> {
    let view: Value = serde_json::Deserializer::from_str(stdout)
        .into_iter::<Value>()
        .next()?
        .ok()?;
    if view.get("schema").and_then(Value::as_str) != Some("team-health/1") {
        return None;
    }
    match view.get("line") {
        Some(Value::String(line)) => Some(Some(line.clone())),
        Some(Value::Null) => Some(None),
        _ => None,
    }
}

async fn scan(shared: &Arc<Shared>, messages: &[String]) -> Result<(), Error> {
    let mut text = messages.join("\n");
    text.push('\n');
    let staged = Staged::write(shared, text.as_bytes())?;
    posts::scan_files(shared, SURFACE, None, &[&staged.path]).await
}

pub fn shown(listed: &InboxAnswer, sent: &[&str]) -> Result<Vec<InboxShown>, Error> {
    listed
        .items
        .iter()
        .filter_map(|item| {
            let start = format!("- **{}** ", item.number);
            let line = sent
                .iter()
                .flat_map(|message| message.split('\n'))
                .find(|line| line.starts_with(&start))?;
            Some(ItemId::new(item.item.as_str()).map(|id| InboxShown {
                number: item.number,
                item: Some(id),
                line: line.to_owned(),
            }))
        })
        .collect()
}

fn posted_line(
    place: InboxPostedPlace,
    ids: &[String],
    items: Vec<InboxShown>,
) -> Result<NewEvent, Error> {
    let posted = InboxPosted {
        place,
        messages: ids.iter().map(DoorRef::discord).collect::<Result<_, _>>()?,
        items,
        note: None,
    };
    Ok(NewEvent::team(&posts::now(), posted))
}

pub(crate) fn guild(shared: &Shared, channel: Option<&str>) -> Option<String> {
    let kept: Value =
        serde_json::from_slice(&fs::read(shared.platform.state_dir().join(GUILD_FILE)).ok()?)
            .ok()?;
    if digits(kept.get("channel")).as_deref() != channel {
        return None;
    }
    digits(kept.get("guild"))
}

fn digits(value: Option<&Value>) -> Option<String> {
    let value = value?;
    let text = value
        .as_str()
        .map(str::to_owned)
        .or_else(|| value.as_u64().map(|number| number.to_string()))?;
    (!text.is_empty() && text.bytes().all(|byte| byte.is_ascii_digit())).then_some(text)
}

#[must_use]
pub fn link(guild: Option<&str>, channel: Option<&str>, place: &str, message: &str) -> String {
    match (guild, channel) {
        (Some(guild), Some(channel)) => {
            format!("https://discord.com/channels/{guild}/{channel}/{message}")
        }
        _ => format!("message {message} in #{place}"),
    }
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::InboxRefused(why))
}
