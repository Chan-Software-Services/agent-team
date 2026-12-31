use std::collections::{BTreeMap, HashSet};
use std::ffi::OsString;
use std::path::Path;
use std::sync::{Arc, PoisonError};
use std::time::Duration;

use serde_json::{Value, json};
use team_api::door::{DoorChannel, DoorMentions, DoorPlace, EditJob, PostJob};
use team_api::wire::{
    NoticeActed, NoticeClosed, NoticeJudgeAnswer, NoticeJudgeRequest, NoticeListAnswer,
    NoticeProblem, NoticeShown,
};
use team_clock::{Clock, SystemClock};
use team_core::effects::{self, Claim, Settle};
use team_core::fence::{self, Holds};
use team_core::items::notices::{
    self, Action, Do, Judging, Notice, State, Wanted, closed_line, digest_line, effect_key,
    ended_line, opened_line, reminded_line, surfaced_line,
};
use team_model::effect::{EffectKey, EffectKind, EffectName, EffectState};
use team_model::error::{Error, ItemReason};
use team_model::event::NewEvent;
use team_model::ids::{DoorRef, TaskId, Ts};
use team_model::item::{NoticeEnd, NoticePost, NoticeSource, notice_source};
use team_model::lease::{LocalLease, RECORD, Time};
use team_model::word::WordState;
use team_model::zone::Shown;
use tokio::sync::{Mutex, MutexGuard};

use crate::api::Shared;
use crate::asks::push_due;
use crate::posts::{self, append_all};
use crate::staged::Staged;

pub const DOES: &str = "judges no notices; the holder's teamd keeps them.";
pub const SURFACE: &str = "team-timers";
pub const WITHHELD_LOG: &str = "withheld-alerts.log";
pub const WITHHELD_SHOWN: &str = "~/.local/state/agent-team/withheld-alerts.log";
pub const LEFT: &str = "notices.json";
pub const MOVED: &str = "notices.json.moved";
pub const LEFT_LOCK: &str = "notices.lock";
pub const RESOLVED: &str = "-# Resolved at";
pub const DOOR_SOURCE: &str = "door";
pub const WORD_SOURCE: &str = "word";
const DEFERRED_STANDS: Duration = Duration::from_secs(10 * 60);
const LEFT_LOCK_WAIT: Duration = Duration::from_secs(10);
const SCAN_LIMIT: Duration = Duration::from_secs(30);
const SCANNER: &str = "bin/lib/content-scan";
const SCAN_CHECKS: &[&str] = &["arguments", "input", "secrets", "owner", "real-data"];

pub(crate) static JUDGING: Mutex<()> = Mutex::const_new(());

pub async fn judge(
    shared: Arc<Shared>,
    request: NoticeJudgeRequest,
) -> Result<NoticeJudgeAnswer, Error> {
    let row = notices::row(&request.source)?;
    if row.judged_by_teamd {
        return Err(refused(format!(
            "teamd judges the {} notices itself; team notice judge takes health, offline, login-refused, quota, github or tmp",
            row.name
        )));
    }
    let wanted = wanted_of(row, &request.problems)?;
    posts::lease_refusal(&shared, DOES).await?;
    let held = judging(&shared).await;
    run(
        &shared,
        &held,
        row,
        &wanted,
        (&request.ends, &request.close),
        request.remind,
    )
    .await
}

pub async fn list(shared: Arc<Shared>) -> Result<NoticeListAnswer, Error> {
    drop(JUDGING.lock().await);
    let notices = shared.snapshot.borrow().notices.standing().to_vec();
    Ok(NoticeListAnswer {
        notices: notices.iter().map(shown).collect(),
    })
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::NoticeRefused(why))
}

fn wanted_of(row: &NoticeSource, problems: &[NoticeProblem]) -> Result<Vec<Wanted>, Error> {
    let mut wanted: Vec<Wanted> = Vec::new();
    for problem in problems {
        team_model::item::notice_id(row.name, &problem.key)?;
        if wanted.iter().any(|kept| kept.key == problem.key) {
            return Err(refused(format!(
                "the problems name {} twice; each problem's key is its own",
                problem.key
            )));
        }
        let text = match (&problem.text, row.post) {
            (Some(text), _) if !text.trim().is_empty() => text.clone(),
            (_, NoticePost::Digest) => problem.text.clone().unwrap_or_default(),
            (_, NoticePost::Coordinator) => {
                return Err(refused(format!(
                    "problem {} of {} has no text, which its post to #coordinator needs",
                    problem.key, row.name
                )));
            }
        };
        wanted.push(Wanted {
            key: problem.key.clone(),
            since: problem.since.clone(),
            text,
            detail: problem.detail.clone().filter(|detail| !detail.is_null()),
        });
    }
    Ok(wanted)
}

async fn run(
    shared: &Arc<Shared>,
    _judging: &MutexGuard<'static, ()>,
    row: &'static NoticeSource,
    wanted: &[Wanted],
    (ends, dropped): (&BTreeMap<String, String>, &[String]),
    remind: Option<u64>,
) -> Result<NoticeJudgeAnswer, Error> {
    let standing = shared.snapshot.borrow().notices.clone();
    let taken_at = if row.holding {
        taken_at(shared.platform.as_ref())
    } else {
        None
    };
    let now = posts::now();
    let plan = notices::plan(
        standing.standing(),
        &Judging {
            row,
            wanted,
            taken_at: taken_at.as_deref(),
            now: now.as_str(),
            remind_minutes: remind,
            dropped,
        },
        &|item| standing.used(item),
    )?;
    let mut lines: Vec<NewEvent> = plan
        .opened
        .iter()
        .filter_map(|id| plan.notices.iter().find(|notice| notice.id == *id))
        .map(opened_line)
        .collect::<Result<_, _>>()?;
    lines.extend(
        plan.closed
            .iter()
            .map(|closed| closed_line(&closed.notice.id, closed.why, &now)),
    );
    lines.extend(plan.retexted.iter().map(|notice| digest_line(notice, &now)));
    let mut push = None;
    if !lines.is_empty() {
        let batched = append_all(shared, lines, None).await?;
        push = push_due(&batched);
    }
    let mut left = plan.notices.clone();
    let mut actions = Vec::new();
    for action in &plan.actions {
        let (acted, more) = act(shared, row, action, ends).await;
        if more.is_some() {
            push = more;
        }
        notices::done(
            &mut left,
            &action.notice.id,
            action.act,
            acted.ok,
            (
                acted
                    .messages
                    .first()
                    .and_then(|id| DoorRef::discord(id.clone()).ok()),
                now.as_str(),
            ),
        );
        actions.push(acted);
    }
    Ok(NoticeJudgeAnswer {
        source: row.name.to_owned(),
        opened: plan.opened.iter().map(ToString::to_string).collect(),
        closed: plan
            .closed
            .iter()
            .map(|closed| NoticeClosed {
                id: closed.notice.id.to_string(),
                key: closed.notice.key.clone(),
                why: closed.why.name().to_owned(),
                posted: closed.notice.posted.clone(),
                message: closed
                    .notice
                    .message
                    .as_ref()
                    .map(|message| message.id().to_owned()),
            })
            .collect(),
        actions,
        notices: left
            .iter()
            .filter(|notice| notice.source == row.name)
            .map(shown)
            .collect(),
        push,
    })
}

fn shown(notice: &Notice) -> NoticeShown {
    NoticeShown {
        id: notice.id.to_string(),
        source: notice.source.clone(),
        key: notice.key.clone(),
        state: match notice.state {
            State::Open => "open",
            State::Posted => "posted",
            State::Ended => "ended",
        }
        .to_owned(),
        since: notice.since.clone(),
        text: notice.text.clone(),
        detail: notice.detail.clone(),
        opened: notice.opened.clone(),
        tried: notice.tried.clone(),
        posted: notice.posted.clone(),
        message: notice
            .message
            .as_ref()
            .map(|message| message.id().to_owned()),
        reminded: notice.reminded.clone(),
        ended: notice.ended.clone(),
        digest: notice_source(&notice.source).is_some_and(|row| row.post == NoticePost::Digest),
    }
}

pub fn taken_at(platform: &dyn team_platform::Platform) -> Option<String> {
    let bytes = platform.read(&platform.state_dir().join(RECORD)).ok()??;
    serde_json::from_slice::<LocalLease>(&bytes).ok()?.taken_at
}

#[must_use]
pub fn local_clock(at: &str, zone: &Shown) -> String {
    Time::parse(at).map_or_else(|| "an unknown time".to_owned(), |time| time.clock(zone))
}

pub(crate) struct Outcome {
    pub(crate) messages: Vec<DoorRef>,
    pub(crate) failure: Option<String>,
}

async fn act(
    shared: &Arc<Shared>,
    row: &NoticeSource,
    action: &Action,
    ends: &BTreeMap<String, String>,
) -> (NoticeActed, Option<team_api::wire::PushDue>) {
    let notice = &action.notice;
    let told = notice.posted.is_some();
    let now = posts::now();
    let zone = fence::zone(shared.platform.as_ref());
    let (text, edit) = match action.act {
        Do::Post => (notice.text.clone(), None),
        Do::Remind => (format!("Still standing: {}", notice.text), None),
        Do::End => match row.end {
            Some(NoticeEnd::Edit) => (
                notice.text.clone(),
                notice.message.clone().map(|message| {
                    (
                        message,
                        format!("{RESOLVED} {}.", local_clock(now.as_str(), &zone)),
                    )
                }),
            ),
            Some(NoticeEnd::Post) | None => {
                let end = ends.get(&notice.key).cloned().unwrap_or_else(|| {
                    format!(
                        "Resolved at {}: {}",
                        local_clock(now.as_str(), &zone),
                        notice.text
                    )
                });
                if told {
                    (end, None)
                } else {
                    (format!("{}\n{end}", notice.text), None)
                }
            }
        },
    };
    let kind = if row.judged_by_teamd {
        "teamd"
    } else {
        "Heartbeat"
    };
    let (posted, withheld) = scanned(shared, kind, &text).await;
    let key = EffectKey {
        effect: EffectKind::DoorPost.into(),
        target: "coordinator".to_owned(),
        key: effect_key(&notice.id, action.act, now.as_str()),
    };
    let mut acted = NoticeActed {
        act: action.act.name().to_owned(),
        id: notice.id.to_string(),
        key: notice.key.clone(),
        ok: false,
        messages: edit
            .as_ref()
            .map(|(message, _)| vec![message.id().to_owned()])
            .unwrap_or_default(),
        reason: None,
        withheld,
        told,
    };
    let mut machine = shared.snapshot.borrow().effects.as_ref().clone();
    let claimed = match effects::claim(&mut machine, TaskId::team().as_str(), &key, now.as_str()) {
        Ok(line) => posts::claim(shared, line).await,
        Err(error) => Err(error),
    };
    let _acting = match claimed {
        Ok(acting) => acting,
        Err(error) => {
            acted.reason = Some(error.to_string());
            return (acted, None);
        }
    };
    let outcome = match &edit {
        Some((message, line)) => edited(shared, message, &format!("{posted}\n{line}")).await,
        None => post(shared, &posted).await,
    };
    let at = posts::now();
    let settle = outcome.failure.clone().map_or(Settle::Done, Settle::Failed);
    let mut lines = Vec::new();
    match effects::settle(
        &mut machine,
        TaskId::team().as_str(),
        &key,
        &settle,
        at.as_str(),
    ) {
        Ok(line) => lines.push(line),
        Err(error) => {
            acted.reason = Some(error.to_string());
            return (acted, None);
        }
    }
    let ok = outcome.failure.is_none();
    match (action.act, ok) {
        (Do::Post, true) => {
            lines.push(surfaced_line(notice, &outcome.messages, &posted, &at));
        }
        (Do::Remind, true) => {
            if let Some(message) = outcome.messages.first() {
                lines.push(reminded_line(&notice.id, message, &at));
            }
        }
        (Do::End, _) if ok || !row.retry_end => {
            lines.push(ended_line(&notice.id, &at, !ok));
        }
        (Do::Post | Do::Remind | Do::End, _) => {}
    }
    acted.ok = ok;
    acted.messages = outcome
        .messages
        .iter()
        .map(|message| message.id().to_owned())
        .collect();
    acted.reason = outcome.failure;
    match append_all(shared, lines, None).await {
        Ok(batched) => (acted, push_due(&batched)),
        Err(error) => {
            acted.reason = Some(format!(
                "{}; and its outcome was not logged: {error}",
                acted.reason.as_deref().unwrap_or("it went")
            ));
            (acted, None)
        }
    }
}

async fn post(shared: &Arc<Shared>, text: &str) -> Outcome {
    post_flagged(shared, text, 0).await
}

pub(crate) async fn post_flagged(shared: &Arc<Shared>, text: &str, flags: u64) -> Outcome {
    let job = PostJob {
        place: DoorPlace::Channel(DoorChannel::Coordinator),
        text: text.to_owned(),
        attachments: Vec::new(),
        mentions: DoorMentions::None,
        mention_owner: false,
        flags,
        followed_by: Vec::new(),
    };
    let answered = posts::run(shared, "a notice's post", job).await;
    match answered {
        Ok(answer) => Outcome {
            failure: answer.failure.map(|failure| failure.reason),
            messages: answer.messages,
        },
        Err(error) => Outcome {
            messages: Vec::new(),
            failure: Some(error.to_string()),
        },
    }
}

async fn edited(shared: &Arc<Shared>, message: &DoorRef, text: &str) -> Outcome {
    let job = EditJob {
        message: message.clone(),
        place: DoorPlace::Channel(DoorChannel::Coordinator),
        text: text.to_owned(),
        mentions: DoorMentions::None,
    };
    let answered = posts::run(shared, "a notice's resolved edit", job).await;
    match answered {
        Ok(answer) => Outcome {
            messages: vec![message.clone()],
            failure: answer.failure.map(|failure| failure.reason),
        },
        Err(error) => Outcome {
            messages: vec![message.clone()],
            failure: Some(error.to_string()),
        },
    }
}

pub(crate) async fn scanned(
    shared: &Arc<Shared>,
    kind: &str,
    text: &str,
) -> (String, Option<String>) {
    let staged = match Staged::write(shared, text.as_bytes()) {
        Ok(staged) => staged,
        Err(error) => {
            return withhold(
                shared,
                kind,
                text,
                &format!("the scan could not run ({error})"),
                "",
            );
        }
    };
    let arguments: Vec<OsString> = vec![
        "--what".into(),
        SURFACE.into(),
        "--file".into(),
        staged.path.as_os_str().to_owned(),
    ];
    let shown = format!("{SCANNER} --what {SURFACE}");
    match posts::bounded(shared, SCANNER, arguments, (shown, SCAN_LIMIT)).await {
        Ok(Ok(_)) => (text.to_owned(), None),
        Ok(Err(said)) => {
            let why = scan_why(&said).unwrap_or_else(|| "the scan could not run".to_owned());
            withhold(shared, kind, text, &why, &said)
        }
        Err(error) => withhold(
            shared,
            kind,
            text,
            &format!("the scan could not run ({error})"),
            "",
        ),
    }
}

#[must_use]
pub fn scan_why(said: &str) -> Option<String> {
    let last = said.lines().last()?;
    let rest = last.strip_prefix("content-scan checks: ")?;
    let (checks, outcome) = rest.split_once("; ")?;
    if !checks
        .chars()
        .all(|one| one.is_ascii_lowercase() || matches!(one, ',' | ' ' | '-'))
    {
        return None;
    }
    let outcome = outcome.strip_suffix('.')?;
    let at = outcome
        .strip_prefix("refused at ")
        .or_else(|| outcome.strip_prefix("could not decide at "))?;
    let (check, id) = at
        .split_once(':')
        .map_or((at, None), |(check, id)| (check, Some(id)));
    let id_ok = id.is_none_or(|id| {
        !id.is_empty()
            && id.len() <= 40
            && id.starts_with(|one: char| one.is_ascii_lowercase() || one.is_ascii_digit())
            && id
                .chars()
                .all(|one| one.is_ascii_lowercase() || one.is_ascii_digit() || one == '-')
    });
    (SCAN_CHECKS.contains(&check) && id_ok).then(|| outcome.to_owned())
}

fn withhold(
    shared: &Shared,
    kind: &str,
    text: &str,
    why: &str,
    said: &str,
) -> (String, Option<String>) {
    let path = shared.platform.state_dir().join(WITHHELD_LOG);
    let entry = format!(
        "{} {SURFACE}: withheld ({why}); the scanner said:\n{said}\nThe text:\n{text}\n\n",
        posts::now()
    );
    let mut why = why.to_owned();
    if append_private(&path, entry.as_bytes()).is_err() {
        why.push_str("; the full text could not be logged");
    }
    tracing::info!(
        "withheld a notice's text from #coordinator ({why}); the full text is in {WITHHELD_SHOWN}"
    );
    (
        format!(
            "{kind} alert: its detail was withheld by the content scan ({why}); see {WITHHELD_SHOWN}"
        ),
        Some(why),
    )
}

fn append_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .mode(0o600)
        .open(path)?;
    file.write_all(bytes)
}

#[derive(Debug, Default)]
pub struct Interrupted(std::sync::Mutex<Vec<Claim>>);

impl Interrupted {
    fn owe(&self, claims: Vec<Claim>) {
        self.claims().extend(claims);
    }

    fn take(&self) -> Vec<Claim> {
        std::mem::take(&mut self.claims())
    }

    fn claims(&self) -> std::sync::MutexGuard<'_, Vec<Claim>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

pub async fn own(shared: Arc<Shared>, interrupted: Vec<Claim>) {
    shared.interrupted.owe(interrupted);
    if posts::on_lease(&shared, fence::holds_here).await != Holds::Here {
        return;
    }
    let interrupted = shared.interrupted.take();
    let (door, word) = owed(&shared, &interrupted);
    let standing = shared
        .snapshot
        .borrow()
        .notices
        .standing()
        .iter()
        .any(|notice| notice.source == DOOR_SOURCE || notice.source == WORD_SOURCE);
    if door.is_empty() && word.is_empty() && !standing {
        return;
    }
    crate::words::wait_for_door(&shared).await;
    let held = judging(&shared).await;
    let (door, word) = owed(&shared, &interrupted);
    for (source, wanted) in [(DOOR_SOURCE, door), (WORD_SOURCE, word)] {
        let Some(row) = notice_source(source) else {
            continue;
        };
        match run(&shared, &held, row, &wanted, (&BTreeMap::new(), &[]), None).await {
            Ok(answer) => log_answer(&answer),
            Err(error) => tracing::warn!("teamd's {source} notices were not judged: {error}"),
        }
    }
}

fn owed(shared: &Shared, interrupted: &[Claim]) -> (Vec<Wanted>, Vec<Wanted>) {
    let now = Time::from_seconds(SystemClock.now().as_second());
    let snapshot = shared.snapshot.borrow();
    (
        door_wanted(
            &snapshot.notices,
            &snapshot.effects,
            &snapshot.over,
            interrupted,
        ),
        word_wanted(
            &snapshot.notices,
            snapshot.words.all(),
            &shared.identity.started_at,
            now,
        ),
    )
}

fn log_answer(answer: &NoticeJudgeAnswer) {
    for id in &answer.opened {
        tracing::info!("notice {id}: opened");
    }
    for closed in &answer.closed {
        tracing::info!("notice {}: closed ({})", closed.id, closed.why);
    }
    for acted in &answer.actions {
        match &acted.reason {
            None => tracing::info!("notice {}: {} went", acted.id, acted.act),
            Some(reason) => tracing::warn!("notice {}: {} failed: {reason}", acted.id, acted.act),
        }
    }
}

#[must_use]
pub fn door_key(key: &EffectKey) -> String {
    format!("{}/{}", key.target, key.key)
        .chars()
        .map(|one| {
            if one.is_whitespace() || one.is_control() {
                '-'
            } else {
                one
            }
        })
        .collect()
}

fn door_text(Claim { task, key }: &Claim) -> String {
    let ends = if task == TaskId::team().as_str() {
        ""
    } else {
        ", or once its task closes"
    };
    if key.effect == EffectKind::ConversationOpen {
        let of = if task == TaskId::team().as_str() {
            String::new()
        } else {
            format!(" for {task}")
        };
        return format!(
            "teamd stopped during the opening of a thread{of} under #{} ({}), so it may have opened a thread no line names: look under #{} for it, and archive it if it is there. This notice closes once a later opening of its kind is made there, claimed after the interruption was recorded{ends}.",
            key.target, key.key, key.target
        );
    }
    format!(
        "teamd stopped during a post to {} ({}), so it may not have gone out: check there, and make it again if it did not. This notice closes once a later one of its kind goes out there, claimed after the interruption was recorded{ends}.",
        key.target, key.key
    )
}

fn wants_a_notice(effect: &EffectName) -> bool {
    match effect.kind() {
        Some(EffectKind::DoorPost | EffectKind::ConversationOpen) => true,
        Some(
            EffectKind::SessionSend
            | EffectKind::ConversationArchive
            | EffectKind::AttachmentRetract,
        )
        | None => false,
    }
}

#[must_use]
pub fn door_wanted(
    standing: &notices::Notices,
    effects: &team_model::effect::Effects,
    over: &HashSet<String>,
    interrupted: &[Claim],
) -> Vec<Wanted> {
    let mut wanted: Vec<Wanted> = Vec::new();
    let made_since =
        |Claim { key, .. }: &Claim| effects.done_since_settled(key, |later| made_again(key, later));
    let still = |claim: &Claim| {
        effects.state(&claim.key) == Some(EffectState::Failed)
            && !over.contains(&claim.task)
            && !made_since(claim)
    };
    for notice in standing.standing() {
        if notice.source != DOOR_SOURCE {
            continue;
        }
        let Some(claim) = notice.detail.as_ref().and_then(claim_of) else {
            continue;
        };
        if still(&claim) {
            wanted.push(Wanted {
                key: notice.key.clone(),
                since: notice.since.clone(),
                text: notice.text.clone(),
                detail: notice.detail.clone(),
            });
        }
    }
    for claim in interrupted {
        if !wants_a_notice(&claim.key.effect) || over.contains(&claim.task) || made_since(claim) {
            continue;
        }
        let key = door_key(&claim.key);
        if wanted.iter().any(|kept| kept.key == key) {
            continue;
        }
        wanted.push(Wanted {
            key,
            since: None,
            text: door_text(claim),
            detail: Some(
                json!({"task": claim.task, "effect": claim.key.effect.word(),
                "target": claim.key.target, "key": claim.key.key}),
            ),
        });
    }
    wanted
}

fn made_again(interrupted: &EffectKey, later: &EffectKey) -> bool {
    interrupted.effect == later.effect
        && interrupted.target == later.target
        && post_kind(&interrupted.key) == post_kind(&later.key)
}

fn post_kind(key: &str) -> &str {
    key.rsplit_once('/')
        .or_else(|| key.rsplit_once('-'))
        .map_or(key, |(kind, _)| kind)
}

fn claim_of(detail: &Value) -> Option<Claim> {
    Some(Claim {
        task: detail.get("task")?.as_str()?.to_owned(),
        key: EffectKey {
            effect: EffectName::from_word(detail.get("effect")?.as_str()?),
            target: detail.get("target")?.as_str()?.to_owned(),
            key: detail.get("key")?.as_str()?.to_owned(),
        },
    })
}

#[must_use]
pub fn word_wanted(
    standing: &notices::Notices,
    words: &[team_core::words::Word],
    started: &str,
    now: Time,
) -> Vec<Wanted> {
    let stands_already = |word: &team_core::words::Word| {
        standing
            .standing()
            .iter()
            .any(|notice| notice.source == WORD_SOURCE && notice.key == word.id.as_str())
    };
    words
        .iter()
        .filter(|word| word.state == WordState::Deferred)
        .filter(|word| stands_already(word) || has_stood(&word.since, started, now))
        .map(|word| {
            let message = word.id.as_str().rsplit('/').next().unwrap_or_default();
            Wanted {
                key: word.id.to_string(),
                since: None,
                text: format!(
                    "Daniel's {} word on {} (message {message}) is deferred: teamd reads it again at each heartbeat and acts on it once it holds.",
                    word.id.kind(),
                    word.task
                ),
                detail: None,
            }
        })
        .collect()
}

fn has_stood(since: &Ts, started: &str, now: Time) -> bool {
    let readable = |text: &str| Time::parse(text).filter(|time| !time.ahead_of(now));
    let Some(since) = readable(since.as_str()) else {
        return true;
    };
    let from = readable(started).map_or(since, |started| started.max(since));
    u64::try_from(now.seconds().saturating_sub(from.seconds()))
        .is_ok_and(|stood| stood >= DEFERRED_STANDS.as_secs())
}

struct Left {
    lines: Vec<NewEvent>,
    opened: usize,
}

fn plan_left(shared: &Shared) -> Option<Left> {
    let directory = shared.platform.state_dir();
    let left = directory.join(LEFT);
    if directory.join(MOVED).exists()
        || !left.exists()
        || fence::holds_here(shared.platform.as_ref()) != Holds::Here
    {
        return None;
    }
    let record: Value = match shared.platform.read(&left) {
        Ok(Some(bytes)) => serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        Ok(None) => return None,
        Err(error) => {
            tracing::warn!("{} was not moved into the ledger: {error}", left.display());
            return None;
        }
    };
    let (standing, mut effects) = {
        let snapshot = shared.snapshot.borrow();
        (snapshot.notices.clone(), snapshot.effects.as_ref().clone())
    };
    let now = posts::now();
    let taken = taken_at(shared.platform.as_ref());
    let planned = notices::moved(&record, &standing, &mut effects, taken.as_deref(), &now);
    let planned = match planned {
        Ok(planned) => planned,
        Err(error) => {
            tracing::warn!("{} was not moved into the ledger: {error}", left.display());
            return None;
        }
    };
    for (id, why) in &planned.skipped {
        tracing::info!("{}: notice {id} not moved ({why})", left.display());
    }
    Some(Left {
        lines: planned.lines,
        opened: planned.opened.len(),
    })
}

fn finish_left(shared: &Shared, left: &Left) {
    let directory = shared.platform.state_dir();
    let path = directory.join(LEFT);
    let _lock = match shared
        .platform
        .lock_exclusive(&directory.join(LEFT_LOCK), Some(LEFT_LOCK_WAIT))
    {
        Ok(lock) => lock,
        Err(error) => {
            tracing::warn!("{} was not renamed {MOVED}: {error}", path.display());
            return;
        }
    };
    if let Err(error) = std::fs::rename(&path, directory.join(MOVED)) {
        tracing::warn!("{} was not renamed {MOVED}: {error}", path.display());
        return;
    }
    tracing::info!(
        "{} moved into the ledger as {} notices and renamed {MOVED}",
        path.display(),
        left.opened
    );
}

#[must_use]
pub fn hold() -> Option<MutexGuard<'static, ()>> {
    JUDGING.try_lock().ok()
}

pub async fn beat(shared: Arc<Shared>) {
    match hold() {
        Some(held) => move_and_own(shared, Vec::new(), Some(held)).await,
        None => own(shared, Vec::new()).await,
    }
}

pub async fn move_and_own(
    shared: Arc<Shared>,
    interrupted: Vec<Claim>,
    held: Option<MutexGuard<'static, ()>>,
) {
    move_left(&shared).await;
    drop(held);
    own(shared, interrupted).await;
}

pub(crate) async fn judging(shared: &Arc<Shared>) -> MutexGuard<'static, ()> {
    let held = JUDGING.lock().await;
    move_left(shared).await;
    held
}

async fn move_left(shared: &Arc<Shared>) {
    let mover = Arc::clone(shared);
    let left = tokio::task::spawn_blocking(move || plan_left(&mover))
        .await
        .ok()
        .flatten();
    if let Some(left) = left {
        let logged = if left.lines.is_empty() {
            Ok(())
        } else {
            append_all(shared, left.lines.clone(), None)
                .await
                .map(|_| ())
        };
        match logged {
            Ok(()) => {
                let finisher = Arc::clone(shared);
                let _finished =
                    tokio::task::spawn_blocking(move || finish_left(&finisher, &left)).await;
            }
            Err(error) => {
                tracing::warn!("the notices of {LEFT} were not logged, so it stays: {error}")
            }
        }
    }
}
