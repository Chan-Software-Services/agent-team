use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::io::ErrorKind;
use std::path::Path;
use std::sync::{Arc, MutexGuard, PoisonError};
use std::time::{Duration, SystemTime};

use serde::Deserialize;
use serde_json::{Value, json};
use team_api::door::DoorChannel;
use team_api::wire::{
    AdoptInboxAnswer, AdoptedNumber, InboxAnswer, InboxItem, InboxLine, InboxPost, InboxShownItem,
    Unblocks,
};
use team_core::fence::{self, Holds};
use team_core::items::inbox::{self, Adoption, Candidate, Plan, Posted};
use team_core::items::owes::Owe;
use team_core::writer::{Batch, Writer};
use team_model::canonical::RepoMoves;
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::ids::Ts;
use team_platform::Platform;
use tokio::sync::{Mutex, Notify, oneshot, watch};
use tokio::time::Instant;

use crate::api::{Job, Shared, Snapshot};
use crate::owes;
use crate::posts::{self, APPEND_WAIT, WRITER};

pub const RULES: &str = "bin/lib/inbox-rules";
pub const RULES_LIMIT: Duration = Duration::from_secs(60);
pub const SPACING: Duration = Duration::from_secs(30);
pub const WAITING: &str = "waiting.md";
pub const LEFT: &str = "waiting.json";
const CHANNELS: &str = "bin/lib/discord-channels";
const SCHEMA: &str = "team-waiting/1";

pub struct Keeper {
    triggers: Option<Vec<String>>,
    kept: Mutex<Kept>,
    beat: Notify,
    answered: Notify,
    showing: std::sync::Mutex<BTreeMap<u64, Vec<u32>>>,
}

#[derive(Default)]
struct Kept {
    answer: Option<Answered>,
    failure: Option<String>,
    handled: u64,
    written: Option<String>,
}

struct Answered {
    at: String,
    candidates: Vec<Candidate>,
}

impl Keeper {
    #[must_use]
    pub fn new(code: &Path) -> Keeper {
        let rules = code.join(RULES);
        let triggers = match fs::read_to_string(&rules) {
            Ok(header) => {
                let triggers = triggers(&header);
                if triggers.is_none() {
                    tracing::warn!(
                        "{} names no kinds that trigger it, so every append does",
                        rules.display()
                    );
                }
                triggers
            }
            Err(error) => {
                tracing::warn!(
                    "{} cannot be read ({error}), so every append triggers the inbox's rules",
                    rules.display()
                );
                None
            }
        };
        Keeper {
            triggers,
            kept: Mutex::new(Kept::default()),
            beat: Notify::new(),
            answered: Notify::new(),
            showing: std::sync::Mutex::default(),
        }
    }

    pub fn beat(&self) {
        self.beat.notify_one();
    }

    pub async fn answered(&self) {
        self.answered.notified().await;
    }

    fn showing(&self) -> MutexGuard<'_, BTreeMap<u64, Vec<u32>>> {
        self.showing.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn mark(&self, snapshot: &Snapshot) -> u64 {
        match &self.triggers {
            Some(kinds) => kinds
                .iter()
                .filter_map(|kind| snapshot.kinds.get(kind))
                .max()
                .copied()
                .unwrap_or(0),
            None => snapshot.lines,
        }
    }
}

#[must_use]
pub fn triggers(header: &str) -> Option<Vec<String>> {
    let mut lines = header
        .lines()
        .skip_while(|line| line.trim_end() != "# Triggers:");
    lines.next()?;
    let kinds: Vec<String> = lines
        .map_while(|line| line.strip_prefix("#   "))
        .flat_map(str::split_whitespace)
        .map(str::to_owned)
        .collect();
    (!kinds.is_empty()).then_some(kinds)
}

pub struct Showing {
    shared: Arc<Shared>,
    post: u64,
}

impl Showing {
    fn new(shared: &Arc<Shared>, listed: &InboxAnswer) -> Showing {
        let mut showing = shared.inbox.showing();
        let post = showing.last_key_value().map_or(0, |(post, _)| post + 1);
        showing.insert(post, listed.items.iter().map(|item| item.number).collect());
        Showing {
            shared: Arc::clone(shared),
            post,
        }
    }
}

impl Drop for Showing {
    fn drop(&mut self) {
        self.shared.inbox.showing().remove(&self.post);
    }
}

#[derive(Debug)]
pub struct Planning {
    candidates: Option<Vec<Candidate>>,
    adoption: Option<Adoption>,
    first: Vec<Value>,
    asked: bool,
    showing: Vec<u32>,
}

#[derive(Debug)]
pub struct Planned {
    plan: Plan,
    posted: Option<Posted>,
    refused: Option<String>,
    owed: Vec<Owe>,
    kept_from: Option<String>,
}

pub fn planned(
    platform: &dyn Platform,
    writer: &mut Writer,
    planning: Planning,
    ready: Result<(), Error>,
) -> Result<Planned, Error> {
    let holds = if planning.asked {
        fence::held_or_unleased(platform)
    } else {
        fence::holds_here(platform)
    };
    let kept_from = holds
        .why_not()
        .map(str::to_owned)
        .or_else(|| ready.as_ref().err().map(ToString::to_string));
    let mut refused = (holds == Holds::Here)
        .then(|| ready.and_then(|()| owes::close_met(platform, writer)).err())
        .flatten()
        .map(|error| error.to_string());
    let replay = writer.replay();
    let owed: Vec<Owe> = replay.owes.owed().into_iter().cloned().collect();
    let Some(mut candidates) = planning.candidates else {
        return Ok(Planned {
            plan: Plan::default(),
            posted: replay.inbox.posted().cloned(),
            refused,
            owed,
            kept_from,
        });
    };
    candidates.extend(replay.owes.asks());
    let at = Ts::at(SystemTime::now());
    let plan = inbox::plan(
        &candidates,
        &replay.items,
        &replay.inbox,
        &at,
        planning.adoption.as_ref(),
        &planning.showing,
    );
    let events: Vec<String> = planning
        .first
        .iter()
        .chain(&plan.events)
        .map(Value::to_string)
        .collect();
    if kept_from.is_none() && !events.is_empty() {
        let batch = Batch {
            writer: WRITER.to_owned(),
            events,
            wait: Some(APPEND_WAIT),
            key: None,
        };
        if let Err(error) = writer.append_all_unless_gone(platform, &batch, &|| false) {
            refused = Some(error.to_string());
        }
    }
    Ok(Planned {
        plan,
        posted: writer.replay().inbox.posted().cloned(),
        refused,
        owed,
        kept_from,
    })
}

pub async fn keep(shared: Arc<Shared>, mut stopping: watch::Receiver<bool>) {
    let mut appended = shared.snapshot.clone();
    let mut forced = true;
    let mut last: Option<Instant> = None;
    loop {
        if *stopping.borrow() {
            break;
        }
        let due = forced || {
            let kept = shared.inbox.kept.lock().await;
            kept.answer.is_none() || mark(&shared) > kept.handled
        };
        if due {
            let wait = last.map_or(Duration::ZERO, |at| SPACING.saturating_sub(at.elapsed()));
            if !forced && !wait.is_zero() {
                match spaced(wait, &shared.inbox.beat, &mut stopping).await {
                    Some(beat) => forced |= beat,
                    None => break,
                }
            }
            if forced {
                owes::merged(Arc::clone(&shared)).await;
            }
            if let Err(error) = refreshed(&shared, forced, false).await {
                tracing::warn!("the inbox could not be kept: {error}");
            }
            last = Some(Instant::now());
            forced = false;
        }
        tokio::select! {
            changed = appended.changed() => if changed.is_err() { break },
            () = shared.inbox.beat.notified() => forced = true,
            _ = stopping.changed() => break,
        }
    }
}

async fn spaced(
    wait: Duration,
    beat: &Notify,
    stopping: &mut watch::Receiver<bool>,
) -> Option<bool> {
    tokio::select! {
        () = tokio::time::sleep(wait) => Some(false),
        () = beat.notified() => Some(true),
        _ = stopping.changed() => None,
    }
}

pub async fn list(shared: Arc<Shared>) -> Result<InboxAnswer, Error> {
    refreshed(&shared, false, true).await
}

pub async fn list_to_post(shared: &Arc<Shared>) -> Result<(InboxAnswer, Showing), Error> {
    let mut kept = shared.inbox.kept.lock().await;
    let listed = list_with(shared, &mut kept, false, true).await?;
    let showing = Showing::new(shared, &listed);
    Ok((listed, showing))
}

pub async fn kept_list(shared: &Arc<Shared>) -> Result<Option<InboxAnswer>, Error> {
    let mut kept = shared.inbox.kept.lock().await;
    if kept.answer.is_none() {
        return Ok(None);
    }
    let planned = plan(shared, &kept, None, Vec::new(), false).await?;
    Ok(Some(answer(shared, &mut kept, planned)))
}

async fn refreshed(shared: &Arc<Shared>, force: bool, asked: bool) -> Result<InboxAnswer, Error> {
    let mut kept = shared.inbox.kept.lock().await;
    list_with(shared, &mut kept, force, asked).await
}

async fn list_with(
    shared: &Arc<Shared>,
    kept: &mut Kept,
    force: bool,
    asked: bool,
) -> Result<InboxAnswer, Error> {
    run_rules(shared, kept, force).await;
    let planned = plan(shared, kept, None, Vec::new(), asked).await?;
    Ok(answer(shared, kept, planned))
}

fn left_kept(why: &str) -> Error {
    refused(format!("{LEFT} is kept, since {why}"))
}

pub async fn adopt(shared: Arc<Shared>) -> Result<AdoptInboxAnswer, Error> {
    let path = shared.platform.team_home()?.join(LEFT);
    let bytes = match fs::read(&path) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == ErrorKind::NotFound => {
            return Ok(AdoptInboxAnswer {
                found: false,
                adopted: Vec::new(),
                inbox: None,
            });
        }
        Err(error) => return Err(refused(format!("{LEFT} cannot be read: {error}"))),
    };
    let left = left(&bytes)?;
    if let Some(why) = posts::on_lease(&shared, fence::held_or_unleased)
        .await
        .why_not()
    {
        return Err(left_kept(why));
    }
    let mut kept = shared.inbox.kept.lock().await;
    run_rules(&shared, &mut kept, true).await;
    if let Some(why) = &kept.failure {
        return Err(left_kept(&format!("{RULES} failed: {why}")));
    }
    let candidates = kept
        .answer
        .as_ref()
        .map_or(&[][..], |answered| answered.candidates.as_slice());
    let first = left
        .posted
        .as_ref()
        .map(|posted| posted_line(posted, candidates, &assistant_channel(&shared.code)))
        .into_iter()
        .collect();
    let planned = plan(&shared, &kept, Some(left.adoption), first, true).await?;
    if let Some(why) = &planned.refused {
        return Err(left_kept(&format!(
            "its numbers could not be logged: {why}"
        )));
    }
    if let Some(why) = &planned.kept_from {
        return Err(left_kept(why));
    }
    fs::remove_file(&path).map_err(|error| {
        refused(format!(
            "the numbers of {LEFT} are logged, but it could not be deleted: {error}"
        ))
    })?;
    let adopted = planned
        .plan
        .adopted
        .iter()
        .map(|listed| AdoptedNumber {
            number: listed.number,
            item: listed.item.as_str().to_owned(),
        })
        .collect();
    let inbox = answer(&shared, &mut kept, planned);
    Ok(AdoptInboxAnswer {
        found: true,
        adopted,
        inbox: Some(inbox),
    })
}

fn mark(shared: &Shared) -> u64 {
    let snapshot = Arc::clone(&shared.snapshot.borrow());
    shared.inbox.mark(&snapshot)
}

async fn run_rules(shared: &Arc<Shared>, kept: &mut Kept, force: bool) {
    let mark = mark(shared);
    if !force && kept.answer.is_some() && mark <= kept.handled {
        return;
    }
    kept.handled = mark;
    match rules(shared).await {
        Ok(candidates) => {
            kept.answer = Some(Answered {
                at: posts::now(),
                candidates,
            });
            kept.failure = None;
            shared.inbox.answered.notify_one();
        }
        Err(why) => {
            tracing::warn!("the inbox keeps the derived items it had, since {RULES} failed: {why}");
            kept.failure = Some(why);
        }
    }
}

async fn rules(shared: &Arc<Shared>) -> Result<Vec<Candidate>, String> {
    let ran = posts::bounded(shared, RULES, Vec::new(), (RULES.to_owned(), RULES_LIMIT)).await;
    match ran {
        Ok(Ok(stdout)) => inbox::candidates(&stdout),
        Ok(Err(said)) => Err(said
            .lines()
            .rev()
            .find(|line| !line.trim().is_empty())
            .unwrap_or(&said)
            .to_owned()),
        Err(error) => Err(error.to_string()),
    }
}

async fn plan(
    shared: &Shared,
    kept: &Kept,
    adoption: Option<Adoption>,
    first: Vec<Value>,
    asked: bool,
) -> Result<Planned, Error> {
    let planning = Planning {
        candidates: kept
            .answer
            .as_ref()
            .map(|answered| answered.candidates.clone()),
        adoption,
        first,
        asked,
        showing: shared.inbox.showing().values().flatten().copied().collect(),
    };
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::Inbox(planning, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

fn answer(shared: &Shared, kept: &mut Kept, planned: Planned) -> InboxAnswer {
    let Planned {
        plan,
        posted,
        refused,
        owed,
        kept_from,
    } = planned;
    for warning in &plan.warnings {
        tracing::warn!("the inbox leaves an item out: {warning}");
    }
    let shown: Vec<String> = owed.iter().map(Owe::owed).collect();
    let text = inbox::text(&plan.listed, &shown, &plan.withdrawals);
    if kept_from.is_some() {
        kept.written = None;
    }
    let mut unwritten = kept_from;
    if unwritten.is_none() && kept.answer.is_some() && kept.written.as_ref() != Some(&text) {
        let wrote = shared.platform.team_home().and_then(|home| {
            shared
                .platform
                .replace_atomically(&home.join(WAITING), text.as_bytes())
        });
        match wrote {
            Ok(()) => kept.written = Some(text.clone()),
            Err(error) => {
                tracing::warn!("{WAITING} could not be written: {error}");
                unwritten = Some(format!("it could not be written: {error}"));
            }
        }
    }
    let (as_of, failure) = match (&kept.failure, &kept.answer) {
        (Some(why), Some(answered)) => (Some(answered.at.clone()), Some(why.clone())),
        (Some(why), None) => (
            None,
            Some(format!(
                "{RULES} has not answered since teamd started: {why}"
            )),
        ),
        (None, _) => (
            None,
            refused.map(|why| format!("the inbox's changes could not be logged: {why}")),
        ),
    };
    InboxAnswer {
        items: plan
            .listed
            .iter()
            .map(|listed| {
                let candidate = &listed.candidate;
                InboxItem {
                    number: listed.number,
                    item: listed.item.as_str().to_owned(),
                    key: candidate.key.clone(),
                    rule: candidate.rule.clone(),
                    task: candidate.task.clone(),
                    text: candidate.text.clone(),
                    link: candidate.link.clone(),
                    since: candidate.since.clone(),
                    unblocks: Unblocks {
                        tasks: candidate.unblocks.tasks,
                        tickets: candidate.unblocks.tickets,
                        prs: candidate.unblocks.prs,
                    },
                    name: candidate
                        .name
                        .clone()
                        .unwrap_or_else(|| candidate.key.clone()),
                    line: inbox::line(listed),
                }
            })
            .collect(),
        owes: owed
            .iter()
            .zip(&shown)
            .map(|(owe, shown)| InboxLine {
                task: owe.task.as_str().to_owned(),
                line: inbox::owed_line(shown),
                item: Some(owe.id.as_str().to_owned()),
                by: Some(owe.list.name().to_owned()),
                review: owe.review().map(str::to_owned),
                listed: Some(owe.line()),
            })
            .collect(),
        withdrawals: plan
            .withdrawals
            .iter()
            .map(|candidate| InboxLine {
                task: candidate.task.clone(),
                line: inbox::withdrawal_line(candidate),
                item: None,
                by: None,
                review: None,
                listed: None,
            })
            .collect(),
        ranking: inbox::RANKING.to_owned(),
        text,
        as_of,
        failure,
        unwritten,
        posted: posted.map(|posted| InboxPost {
            at: posted.at.as_str().to_owned(),
            place: posted.place,
            items: posted
                .items
                .iter()
                .map(|shown| InboxShownItem {
                    number: shown.number,
                    item: shown.item.as_ref().map(|item| item.as_str().to_owned()),
                    line: shown.line.clone(),
                })
                .collect(),
        }),
    }
}

#[derive(Deserialize)]
struct LeftFile {
    schema: Option<String>,
    #[serde(default)]
    items: Vec<LeftItem>,
    posted: Option<LeftPosted>,
}

#[derive(Deserialize)]
struct LeftItem {
    n: u32,
    key: String,
    #[serde(default)]
    line: Option<String>,
}

#[derive(Deserialize)]
struct LeftPosted {
    at: Option<String>,
    channel: Option<Value>,
    #[serde(default)]
    messages: Vec<Value>,
    #[serde(default)]
    items: Vec<LeftItem>,
}

struct Left {
    adoption: Adoption,
    posted: Option<LeftPosted>,
}

fn left(bytes: &[u8]) -> Result<Left, Error> {
    let file: LeftFile = serde_json::from_slice(bytes)
        .map_err(|error| refused(format!("{LEFT} cannot be read: {error}")))?;
    if file.schema.as_deref() != Some(SCHEMA) {
        return Err(refused(format!(
            "{LEFT} cannot be read: its schema is not {SCHEMA}"
        )));
    }
    let moves = RepoMoves::embedded();
    let numbers: HashMap<String, u32> = file
        .items
        .iter()
        .map(|item| (moves.canonical_text(&item.key), item.n))
        .collect();
    let shown = file
        .posted
        .iter()
        .flat_map(|posted| posted.items.iter().map(|item| item.n))
        .collect();
    let posted = file.posted.map(|mut posted| {
        for item in &mut posted.items {
            item.key = moves.canonical_text(&item.key);
        }
        posted
    });
    Ok(Left {
        adoption: Adoption { numbers, shown },
        posted,
    })
}

fn posted_line(posted: &LeftPosted, candidates: &[Candidate], assistant: &Option<String>) -> Value {
    let channel = posted.channel.as_ref().map(id_text);
    let place = if channel.is_some() && channel == *assistant {
        "assistant"
    } else {
        "coordinator"
    };
    let messages: Vec<Value> = posted
        .messages
        .iter()
        .map(|message| json!({"door": "discord", "id": id_text(message)}))
        .collect();
    let items: Vec<Value> = posted
        .items
        .iter()
        .map(|shown| {
            let item = candidates
                .iter()
                .find(|candidate| candidate.key == shown.key)
                .and_then(|candidate| candidate.item.clone());
            let mut line =
                json!({"number": shown.n, "line": shown.line.clone().unwrap_or_default()});
            if let (Some(item), Some(fields)) = (item, line.as_object_mut()) {
                fields.insert("item".to_owned(), Value::String(item));
            }
            line
        })
        .collect();
    json!({
        "ts": Ts::at(SystemTime::now()).as_str(), "task": "team", "event": "inbox-posted",
        "place": place, "messages": messages, "items": items,
        "note": format!("from {LEFT}, posted {}", posted.at.as_deref().unwrap_or("at a time it did not keep"))
    })
}

fn id_text(id: &Value) -> String {
    id.as_str().map_or_else(|| id.to_string(), str::to_owned)
}

fn assistant_channel(code: &Path) -> Option<String> {
    channel_id(code, DoorChannel::Assistant)
}

#[must_use]
pub fn channel_id(code: &Path, channel: DoorChannel) -> Option<String> {
    let name = channel.name();
    let set = std::env::var_os(format!("TEAM_{}_CHANNEL", name.to_uppercase()));
    match (channel, set) {
        (DoorChannel::Assistant, Some(set)) => {
            return Some(set.to_string_lossy().into_owned()).filter(|set| !set.is_empty());
        }
        (_, Some(set)) if !set.is_empty() => return Some(set.to_string_lossy().into_owned()),
        _ => {}
    }
    let prefix = format!("{name}=");
    fs::read_to_string(code.join(CHANNELS))
        .ok()?
        .lines()
        .find_map(|line| line.trim().strip_prefix(prefix.as_str()).map(str::to_owned))
        .filter(|channel| !channel.is_empty())
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::InboxRefused(why))
}

#[cfg(test)]
mod tests {
    use super::*;

    const WITHIN: Duration = Duration::from_secs(1);

    #[tokio::test(flavor = "current_thread")]
    async fn a_stored_beat_ends_the_wait_as_a_beat() {
        let beat = Notify::new();
        let (_stop, mut stopping) = watch::channel(false);
        beat.notify_one();
        let ended = tokio::time::timeout(
            WITHIN,
            spaced(Duration::from_secs(30), &beat, &mut stopping),
        )
        .await;
        assert_eq!(ended, Ok(Some(true)));
    }

    #[tokio::test(flavor = "current_thread")]
    async fn a_wait_with_no_beat_runs_out_its_time() {
        let beat = Notify::new();
        let (_stop, mut stopping) = watch::channel(false);
        let started = Instant::now();
        let ended = spaced(Duration::from_millis(50), &beat, &mut stopping).await;
        assert_eq!(ended, Some(false));
        assert!(started.elapsed() >= Duration::from_millis(50));
    }

    #[tokio::test(flavor = "current_thread")]
    async fn a_stop_ends_the_wait_with_none_even_when_a_beat_waits() {
        let beat = Notify::new();
        let (stop, mut stopping) = watch::channel(false);
        stop.send(true).expect("the receiver is held");
        let ended = tokio::time::timeout(
            WITHIN,
            spaced(Duration::from_secs(30), &beat, &mut stopping),
        )
        .await;
        assert_eq!(ended, Ok(None));
    }
}
