use std::sync::Arc;
use std::time::Duration;

use serde_json::Value;
use team_api::wire::{InboxItem, InboxPost, InboxShownItem, PostInboxRequest};
use team_core::fence;
use team_core::ledger;
use team_model::error::{Error, ItemReason};
use team_model::event::InboxPosted;
use tokio::sync::watch;
use tokio::time::Instant;

use crate::api::Shared;
use crate::{inbox, inbox_post, posts};

pub const HOUR: Duration = Duration::from_secs(3600);
pub const RETRY: Duration = Duration::from_secs(300);
pub const RULE: &str = "merge-ready";
const DISCORD_EPOCH_MS: u64 = 1_420_070_400_000;
const POSTED: &str = InboxPosted::KIND;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Spacing {
    pub hour: Duration,
    pub retry: Duration,
}

impl Default for Spacing {
    fn default() -> Spacing {
        Spacing {
            hour: HOUR,
            retry: RETRY,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MergeItem {
    pub item: String,
    pub text: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Due {
    No,
    Now,
    After(Duration),
}

#[derive(Debug, Clone, Copy)]
pub struct Latest<'a> {
    pub shown: &'a [InboxShownItem],
    pub age: Duration,
}

#[must_use]
pub fn merge_items(items: &[InboxItem]) -> Vec<MergeItem> {
    items
        .iter()
        .filter(|item| item.rule == RULE)
        .map(|item| MergeItem {
            item: item.item.clone(),
            text: item.text.clone(),
        })
        .collect()
}

#[must_use]
pub fn is_new(item: &MergeItem, latest: Option<&Latest<'_>>) -> bool {
    let Some(latest) = latest else {
        return true;
    };
    !latest.shown.iter().any(|shown| {
        shown.item.as_deref() == Some(item.item.as_str()) && shown.line.contains(&item.text)
    })
}

#[must_use]
pub fn due(items: &[MergeItem], latest: Option<Latest<'_>>, hour: Duration) -> Due {
    if !items.iter().any(|item| is_new(item, latest.as_ref())) {
        return Due::No;
    }
    match latest {
        Some(latest) if latest.age < hour => Due::After(hour - latest.age),
        _ => Due::Now,
    }
}

#[must_use]
pub fn snowflake_ms(id: &str) -> Option<u64> {
    if id.is_empty() || id.len() > 20 || !id.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    let id: u64 = id.parse().ok()?;
    Some((id >> 22) + DISCORD_EPOCH_MS)
}

fn newest_id(value: &Value, newest: &mut Option<u64>) {
    match value {
        Value::Object(fields) => {
            if fields.get("door").and_then(Value::as_str) == Some("discord")
                && let Some(ms) = fields
                    .get("id")
                    .and_then(Value::as_str)
                    .and_then(snowflake_ms)
            {
                *newest = Some(newest.map_or(ms, |held| held.max(ms)));
            }
            for field in fields.values() {
                newest_id(field, newest);
            }
        }
        Value::Array(elements) => {
            for element in elements {
                newest_id(element, newest);
            }
        }
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => {}
    }
}

#[must_use]
pub fn start_age(ledger: &[u8], hour: Duration) -> Duration {
    let mut first: Option<u64> = None;
    let mut newest: Option<u64> = None;
    for line in ledger.split(|byte| *byte == b'\n') {
        if !line.windows(9).any(|window| window == b"\"discord\"") {
            continue;
        }
        let Ok(value) = serde_json::from_slice::<Value>(line) else {
            continue;
        };
        newest_id(&value, &mut newest);
        if value.get("event").and_then(Value::as_str) == Some(POSTED) {
            first = value
                .get("messages")
                .and_then(Value::as_array)
                .and_then(|messages| messages.first())
                .and_then(|message| message.get("id"))
                .and_then(Value::as_str)
                .and_then(snowflake_ms);
        }
    }
    match (first, newest) {
        (Some(first), Some(newest)) => {
            Duration::from_millis(newest.saturating_sub(first)).min(hour)
        }
        _ => Duration::ZERO,
    }
}

#[derive(Default)]
struct Clock {
    known: Option<InboxPost>,
    since: Option<Instant>,
    started: bool,
}

impl Clock {
    async fn observe(&mut self, shared: &Arc<Shared>, posted: Option<&InboxPost>, hour: Duration) {
        let first = !self.started;
        self.started = true;
        let Some(posted) = posted else {
            self.known = None;
            self.since = None;
            return;
        };
        if self.known.as_ref() == Some(posted) {
            return;
        }
        let age = if first {
            estimate(shared, hour).await
        } else {
            Duration::ZERO
        };
        let now = Instant::now();
        self.since = Some(now.checked_sub(age).unwrap_or(now));
        self.known = Some(posted.clone());
    }

    fn age(&self) -> Option<Duration> {
        self.since.map(|since| since.elapsed())
    }
}

async fn estimate(shared: &Arc<Shared>, hour: Duration) -> Duration {
    let platform = Arc::clone(&shared.platform);
    let read = tokio::task::spawn_blocking(move || {
        let path = ledger::ledger_path(&platform.team_home()?);
        ledger::read_ledger(platform.as_ref(), &path)
    })
    .await;
    match read {
        Ok(Ok(bytes)) => start_age(&bytes, hour),
        Ok(Err(error)) => {
            tracing::warn!(
                "the merge list's keeper cannot read the ledger for the age of the last post, so it waits the whole hour: {error}"
            );
            Duration::ZERO
        }
        Err(error) => {
            tracing::warn!("the merge list's keeper could not read the ledger: {error}");
            Duration::ZERO
        }
    }
}

pub async fn keep(shared: Arc<Shared>, spacing: Spacing, mut stopping: watch::Receiver<bool>) {
    let mut appended = shared.snapshot.clone();
    let mut clock = Clock::default();
    let mut retry_at: Option<Instant> = None;
    loop {
        if *stopping.borrow() {
            break;
        }
        appended.borrow_and_update();
        let wake = pass(&shared, spacing, &mut clock, &mut retry_at).await;
        tokio::select! {
            changed = appended.changed() => if changed.is_err() { break },
            () = shared.inbox.answered() => {}
            () = until(wake) => {}
            _ = stopping.changed() => break,
        }
    }
}

async fn until(at: Option<Instant>) {
    match at {
        Some(at) => tokio::time::sleep_until(at).await,
        None => std::future::pending().await,
    }
}

async fn pass(
    shared: &Arc<Shared>,
    spacing: Spacing,
    clock: &mut Clock,
    retry_at: &mut Option<Instant>,
) -> Option<Instant> {
    let listed = match inbox::kept_list(shared).await {
        Ok(Some(listed)) => listed,
        Ok(None) => return None,
        Err(error) => {
            tracing::warn!("the merge list's keeper could not read the inbox: {error}");
            return Some(Instant::now() + spacing.retry);
        }
    };
    clock
        .observe(shared, listed.posted.as_ref(), spacing.hour)
        .await;
    let items = merge_items(&listed.items);
    let latest = listed
        .posted
        .as_ref()
        .zip(clock.age())
        .map(|(posted, age)| Latest {
            shown: &posted.items,
            age,
        });
    let now = Instant::now();
    let wanted = match due(&items, latest, spacing.hour) {
        Due::No => {
            *retry_at = None;
            return None;
        }
        Due::Now => now,
        Due::After(wait) => now + wait,
    };
    let at = retry_at.map_or(wanted, |retry| retry.max(wanted));
    if at > now {
        return Some(at);
    }
    match post(shared).await {
        Ok(()) => {
            *retry_at = None;
            None
        }
        Err(why) => {
            tracing::warn!(
                "the merge list is not posted, and is tried again in {} seconds: {why}",
                spacing.retry.as_secs()
            );
            let again = Instant::now() + spacing.retry;
            *retry_at = Some(again);
            Some(again)
        }
    }
}

async fn post(shared: &Arc<Shared>) -> Result<(), Error> {
    if let Some(why) = posts::on_lease(shared, fence::holds_here).await.why_not() {
        return Err(Error::from(ItemReason::InboxRefused(why.to_owned())));
    }
    inbox_post::post_list(Arc::clone(shared), PostInboxRequest::default(), true).await?;
    Ok(())
}
