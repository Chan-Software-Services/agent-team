use std::collections::BTreeMap;
use std::ffi::OsString;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde::Deserialize;
use team_api::wire::{
    PushDue, UptimeAlert, UptimeCheckShown, UptimePosted, UptimeRunAnswer, UptimeStatusAnswer,
};
use team_core::effects::{self, Settle};
use team_core::fence::{self, Holds};
use team_core::items::notices::{
    self, Closed, Do, Judging, Notice, Plan, State, Wanted, Why, closed_line, effect_key,
    ended_line, opened_line, reminded_line, surfaced_line,
};
use team_model::effect::{EffectKey, EffectKind};
use team_model::error::{Error, LeaseReason, TeamdReason};
use team_model::ids::{DoorRef, TaskId};
use team_model::item::NoticeSource;
use team_model::lease::Time;
use team_platform::{ProcessSpec, Stdio};

use crate::api::Shared;
use crate::asks::push_due;
use crate::notices::{self as teamd_notices, JUDGING};
use crate::posts::{self, append_all};

pub const SOURCE: &str = "uptime";
pub const SCHEMA: &str = "team-uptime/1";
pub const DOES: &str = "checks no production; the holder's teamd checks it.";
pub const DOWN_RUNS: u32 = 2;
pub const GAP_MINUTES: i64 = 15;
pub const REMIND_MINUTES: u64 = 240;
pub const REASON_CUT: usize = 200;
pub const POST_CUT: usize = 2000;
pub const LINE_CUT: usize = 200;
pub const FETCH_SECONDS: u64 = 10;
pub const FETCH_LIMIT: Duration = Duration::from_secs(20);
pub const KNOWN_GOOD: &str = "https://github.com/";
pub const USER_AGENT: &str = "agent-team-uptime/1";
const CONNECT_SECONDS: u64 = 5;
const MAX_FILESIZE: u64 = 1_048_576;
const NO_PREVIEW: u64 = 4;
const PROJECT: &str = "bin/team-project";
const REGISTRY_LIMIT: Duration = Duration::from_secs(30);
const KIND: &str = "Production";

static COUNTS: Mutex<Counts> = Mutex::new(Counts {
    written: None,
    checks: BTreeMap::new(),
});
static ROUND: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Check {
    #[serde(default)]
    pub project: String,
    pub name: String,
    pub url: String,
    pub expect: String,
}

impl Check {
    #[must_use]
    pub fn key(&self) -> String {
        format!("{}/{}", self.project, self.name)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fetched {
    pub ok: bool,
    pub reason: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Count {
    pub url: String,
    pub expect: String,
    pub checked: String,
    pub ok: bool,
    pub reason: Option<String>,
    pub failures: u32,
    pub since: Option<String>,
    pub answered: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Counts {
    pub written: Option<String>,
    pub checks: BTreeMap<String, Count>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Counted {
    pub counts: Counts,
    pub dropped: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PostKind {
    Down,
    StillDown,
    Back,
}

impl PostKind {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            PostKind::Down => "down",
            PostKind::StillDown => "still down",
            PostKind::Back => "back",
        }
    }

    fn of(act: Do) -> PostKind {
        match act {
            Do::Post => PostKind::Down,
            Do::Remind => PostKind::StillDown,
            Do::End => PostKind::Back,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Due {
    pub kind: PostKind,
    pub act: Do,
    pub notices: Vec<Notice>,
    pub texts: Vec<String>,
}

impl Due {
    #[must_use]
    pub fn text(&self) -> String {
        cut(&self.texts.join("\n"), POST_CUT)
    }

    #[must_use]
    pub fn keys(&self) -> Vec<String> {
        self.notices
            .iter()
            .map(|notice| notice.key.clone())
            .collect()
    }
}

#[must_use]
pub fn cut(text: &str, limit: usize) -> String {
    if text.chars().count() <= limit {
        return text.to_owned();
    }
    let mut kept: String = text.chars().take(limit.saturating_sub(3)).collect();
    kept.push_str("...");
    kept
}

fn seconds(at: &str) -> Option<i64> {
    Time::parse(at).map(Time::seconds)
}

fn minutes_between(from: &str, to: &str) -> Option<i64> {
    Some((seconds(to)? - seconds(from)?).div_euclid(60))
}

#[must_use]
pub fn duration(minutes: i64) -> String {
    let unit =
        |count: i64, word: &str| format!("{count} {word}{}", if count == 1 { "" } else { "s" });
    let (hours, rest) = (minutes.div_euclid(60), minutes.rem_euclid(60));
    if hours == 0 {
        unit(rest, "minute")
    } else if rest == 0 {
        unit(hours, "hour")
    } else {
        format!("{} {}", unit(hours, "hour"), unit(rest, "minute"))
    }
}

#[must_use]
pub fn clock(at: &str, utc_offset: i64) -> String {
    Time::parse(at).map_or_else(|| at.to_owned(), |time| time.clock(utc_offset))
}

fn sentence(reason: Option<&str>) -> &str {
    let reason = reason.unwrap_or_default();
    reason.strip_suffix('.').unwrap_or(reason)
}

#[must_use]
pub fn count(
    previous: &Counts,
    checks: &[Check],
    results: &BTreeMap<String, Fetched>,
    now: &str,
) -> Counted {
    let same = |key: &String, count: &Count| {
        checks.iter().any(|check| {
            check.key() == *key && check.url == count.url && check.expect == count.expect
        })
    };
    let dropped: Vec<String> = previous
        .checks
        .iter()
        .filter(|(key, count)| !same(key, count))
        .map(|(key, _)| key.clone())
        .collect();
    let mut counts = Counts {
        written: Some(now.to_owned()),
        checks: previous
            .checks
            .iter()
            .filter(|(key, count)| same(key, count))
            .map(|(key, count)| (key.clone(), count.clone()))
            .collect(),
    };
    for check in checks {
        let key = check.key();
        let Some(result) = results.get(&key) else {
            continue;
        };
        let before = counts.checks.get(&key);
        let next = if result.ok {
            Count {
                url: check.url.clone(),
                expect: check.expect.clone(),
                checked: now.to_owned(),
                ok: true,
                reason: None,
                failures: 0,
                since: None,
                answered: before.and_then(|count| {
                    if count.ok {
                        count.answered.clone()
                    } else {
                        Some(now.to_owned())
                    }
                }),
            }
        } else {
            let streak = before.filter(|count| {
                count.failures > 0
                    && minutes_gap(&count.checked, now).is_some_and(|gap| gap <= GAP_MINUTES * 60)
            });
            Count {
                url: check.url.clone(),
                expect: check.expect.clone(),
                checked: now.to_owned(),
                ok: false,
                reason: result
                    .reason
                    .as_deref()
                    .map(|reason| cut(reason, REASON_CUT)),
                failures: streak.map_or(1, |count| count.failures + 1),
                since: streak.map_or_else(|| Some(now.to_owned()), |count| count.since.clone()),
                answered: None,
            }
        };
        counts.checks.insert(key, next);
    }
    Counted { counts, dropped }
}

fn minutes_gap(from: &str, to: &str) -> Option<i64> {
    Some(seconds(to)? - seconds(from)?)
}

#[must_use]
pub fn resumed(mut standing: Vec<Notice>, counts: &Counts) -> Vec<Notice> {
    for notice in &mut standing {
        if notice.source != SOURCE || notice.state != State::Ended {
            continue;
        }
        let Some(count) = counts.checks.get(&notice.key) else {
            continue;
        };
        if !count.ok {
            notice.state = State::Posted;
            notice.ended = None;
        } else if count.answered.is_some() {
            notice.ended.clone_from(&count.answered);
        }
    }
    standing
}

#[must_use]
pub fn gone(standing: &[Notice], checks: &[Check], dropped: &[String]) -> Vec<String> {
    standing
        .iter()
        .filter(|notice| notice.source == SOURCE)
        .filter(|notice| {
            dropped.contains(&notice.key) || !checks.iter().any(|check| check.key() == notice.key)
        })
        .map(|notice| notice.key.clone())
        .collect()
}

#[must_use]
pub fn wanted(
    counts: &Counts,
    checks: &[Check],
    standing: &[Notice],
    (gone, taken_at): (&[String], Option<&str>),
    (machine, utc_offset): (&str, i64),
) -> Vec<Wanted> {
    checks
        .iter()
        .filter_map(|check| {
            let key = check.key();
            let count = counts.checks.get(&key).filter(|count| !count.ok)?;
            let notice = standing
                .iter()
                .filter(|notice| notice.source == SOURCE && notice.key == key)
                .find(|notice| !gone.contains(&key) && !notices::past(notice, taken_at));
            if count.failures < DOWN_RUNS && notice.is_none() {
                return None;
            }
            let since = notice
                .and_then(|notice| notice.since.clone())
                .or_else(|| count.since.clone());
            Some(Wanted {
                text: down_text(check, count, since.as_deref(), (machine, utc_offset)),
                key,
                since: count.since.clone(),
                detail: None,
            })
        })
        .collect()
}

#[must_use]
pub fn down_text(
    check: &Check,
    count: &Count,
    since: Option<&str>,
    (machine, utc_offset): (&str, i64),
) -> String {
    format!(
        "Production down: {} {} (<{}>) since {}, {} checks in a row from {machine}: {}.",
        check.project,
        check.name,
        check.url,
        clock(since.unwrap_or(&count.checked), utc_offset),
        count.failures,
        sentence(count.reason.as_deref())
    )
}

#[must_use]
pub fn still_text(
    check: &Check,
    count: &Count,
    notice: &Notice,
    now: &str,
    utc_offset: i64,
) -> String {
    let since = notice.since.as_deref().unwrap_or(&notice.opened);
    format!(
        "Production still down: {} {} (<{}>) since {}, {}: {}.",
        check.project,
        check.name,
        check.url,
        clock(since, utc_offset),
        duration(minutes_between(since, now).unwrap_or_default()),
        sentence(count.reason.as_deref())
    )
}

#[must_use]
pub fn back_text(check: &Check, notice: &Notice, now: &str, utc_offset: i64) -> String {
    let since = notice.since.as_deref().unwrap_or(&notice.opened);
    let ended = notice.ended.as_deref().unwrap_or(now);
    format!(
        "Production back: {} {} (<{}>) answers again at {}, down since {} ({}).",
        check.project,
        check.name,
        check.url,
        clock(ended, utc_offset),
        clock(since, utc_offset),
        duration(minutes_between(since, ended).unwrap_or_default())
    )
}

#[must_use]
pub fn dues(
    plan: &Plan,
    counts: &Counts,
    checks: &[Check],
    now: &str,
    utc_offset: i64,
) -> Vec<Due> {
    let rank = |key: &str| checks.iter().position(|check| check.key() == key);
    [Do::Post, Do::Remind, Do::End]
        .into_iter()
        .filter_map(|act| {
            let mut acted: Vec<&Notice> = plan
                .actions
                .iter()
                .filter(|action| action.act == act && action.notice.source == SOURCE)
                .map(|action| &action.notice)
                .collect();
            acted.sort_by_key(|notice| rank(&notice.key));
            let mut due = Due {
                kind: PostKind::of(act),
                act,
                notices: Vec::new(),
                texts: Vec::new(),
            };
            for notice in acted {
                let Some(check) = checks.iter().find(|check| check.key() == notice.key) else {
                    continue;
                };
                let text = match act {
                    Do::Post => notice.text.clone(),
                    Do::Remind => {
                        let Some(count) = counts.checks.get(&notice.key) else {
                            continue;
                        };
                        still_text(check, count, notice, now, utc_offset)
                    }
                    Do::End => back_text(check, notice, now, utc_offset),
                };
                due.notices.push(notice.clone());
                due.texts.push(text);
            }
            (!due.notices.is_empty()).then_some(due)
        })
        .collect()
}

#[must_use]
pub fn lines(counts: &Counts, checks: &[Check], closed: &[Closed]) -> Vec<String> {
    let rank = |key: &str| checks.iter().position(|check| check.key() == key);
    let mut lines: Vec<String> = checks
        .iter()
        .filter_map(|check| {
            let count = counts.checks.get(&check.key()).filter(|count| !count.ok)?;
            Some(format!(
                "{}: failed: {} ({} in a row, since {})",
                check.key(),
                count.reason.as_deref().unwrap_or_default(),
                count.failures,
                count.since.as_deref().unwrap_or_default()
            ))
        })
        .collect();
    let mut sorted: Vec<&Closed> = closed
        .iter()
        .filter(|closed| closed.notice.source == SOURCE)
        .collect();
    sorted.sort_by_key(|closed| {
        (
            rank(&closed.notice.key).unwrap_or(usize::MAX),
            closed.notice.key.clone(),
        )
    });
    for closed in sorted {
        let key = &closed.notice.key;
        let posted = closed.notice.posted.is_some();
        let line = match closed.why {
            Why::EarlierHolding if posted => format!(
                "{key}: its outage was posted in an earlier holding of the lease; closed without a post"
            ),
            Why::EarlierHolding => format!(
                "{key}: its outage was opened in an earlier holding of the lease and never posted; closed"
            ),
            Why::Dropped if posted => format!(
                "{key}: no longer checked as it was; its open outage is closed without a post"
            ),
            Why::Dropped => continue,
            Why::Unposted | Why::Ended | Why::NoMessage => {
                format!("{key}: answered again before its outage post went through; closed")
            }
        };
        lines.push(line);
    }
    lines
}

#[must_use]
pub fn status(
    checks: &[Check],
    counts: &Counts,
    standing: &[Notice],
    utc_offset: i64,
) -> UptimeStatusAnswer {
    let rows: Vec<UptimeCheckShown> = checks
        .iter()
        .map(|check| {
            let key = check.key();
            let count = counts
                .checks
                .get(&key)
                .filter(|count| count.url == check.url && count.expect == check.expect);
            let Some(count) = count else {
                return UptimeCheckShown {
                    project: check.project.clone(),
                    name: check.name.clone(),
                    url: check.url.clone(),
                    expect: check.expect.clone(),
                    state: "unchecked".to_owned(),
                    checked: None,
                    since: None,
                    failures: 0,
                    reason: None,
                    alert: None,
                };
            };
            let alert = standing
                .iter()
                .find(|notice| notice.source == SOURCE && notice.key == key)
                .map(|notice| UptimeAlert {
                    since: notice.since.clone(),
                    posted: notice.posted.clone(),
                    reminded: notice.reminded.clone(),
                    message: notice
                        .message
                        .as_ref()
                        .map(|message| message.id().to_owned()),
                    back: notice.ended.clone(),
                });
            let state = if count.ok {
                "up"
            } else if alert.is_some() || count.failures >= DOWN_RUNS {
                "down"
            } else {
                "failing"
            };
            UptimeCheckShown {
                project: check.project.clone(),
                name: check.name.clone(),
                url: check.url.clone(),
                expect: check.expect.clone(),
                state: state.to_owned(),
                checked: Some(count.checked.clone()),
                since: count.since.clone(),
                failures: count.failures,
                reason: count.reason.clone(),
                alert,
            }
        })
        .collect();
    UptimeStatusAnswer {
        schema: SCHEMA.to_owned(),
        written: counts.written.clone(),
        line: status_line(&rows, counts.written.as_deref(), utc_offset),
        checks: rows,
    }
}

#[must_use]
pub fn failing_since(row: &UptimeCheckShown) -> Option<&str> {
    row.alert
        .as_ref()
        .and_then(|alert| alert.since.as_deref())
        .or(row.since.as_deref())
}

#[must_use]
pub fn status_line(
    rows: &[UptimeCheckShown],
    written: Option<&str>,
    utc_offset: i64,
) -> Option<String> {
    if rows.is_empty() {
        return None;
    }
    let not_up: Vec<String> = rows
        .iter()
        .filter(|row| row.state != "up")
        .map(|row| match row.state.as_str() {
            "down" => format!(
                "{} {} down since {}: {}",
                row.project,
                row.name,
                failing_since(row).map_or_else(String::new, |at| clock(at, utc_offset)),
                row.reason.as_deref().unwrap_or_default()
            ),
            "failing" => format!(
                "{} {} failed once: {}",
                row.project,
                row.name,
                row.reason.as_deref().unwrap_or_default()
            ),
            _ => format!("{} {} not checked yet", row.project, row.name),
        })
        .collect();
    let up = rows.len() - not_up.len();
    let mut line = "Production: ".to_owned();
    if not_up.is_empty() {
        line.push_str(&format!(
            "all {up} check{} up",
            if up == 1 { "" } else { "s" }
        ));
    } else {
        line.push_str(&not_up.join("; "));
        if up > 0 {
            line.push_str(&format!("; {up} more up"));
        }
    }
    if let Some(written) = written {
        line.push_str(&format!(", last checked {}", clock(written, utc_offset)));
    }
    Some(cut(&line, LINE_CUT))
}

#[must_use]
pub fn fetched(
    exit: Option<i32>,
    code: &str,
    said: &str,
    body: &[u8],
    expect: &str,
) -> (Fetched, bool) {
    let answered = !code.is_empty() && code != "000";
    let reason = match exit {
        Some(0) => None,
        Some(28) => Some(format!("no answer in {FETCH_SECONDS} s")),
        Some(63) => Some("answer over 1 MiB".to_owned()),
        Some(other) => Some(
            said.lines()
                .rev()
                .find(|line| !line.trim().is_empty())
                .map(curl_reason)
                .unwrap_or_else(|| format!("curl exited {other}")),
        ),
        None => Some(format!("no answer in {} s", FETCH_LIMIT.as_secs())),
    };
    let reason = reason.or_else(|| {
        let good = code.len() == 3 && code.starts_with('2');
        if !good {
            Some(format!("HTTP {code}"))
        } else if !contains(body, expect.as_bytes()) {
            Some(format!("HTTP {code}, but its answer lacks `{expect}`"))
        } else {
            None
        }
    });
    (
        Fetched {
            ok: reason.is_none(),
            reason,
        },
        answered,
    )
}

fn curl_reason(line: &str) -> String {
    line.strip_prefix("curl: (")
        .and_then(|rest| rest.split_once(") "))
        .filter(|(number, _)| !number.is_empty() && number.chars().all(|one| one.is_ascii_digit()))
        .map_or_else(|| line.to_owned(), |(_, rest)| rest.to_owned())
}

fn contains(body: &[u8], expect: &[u8]) -> bool {
    expect.is_empty() || body.windows(expect.len()).any(|window| window == expect)
}

async fn fetch(shared: &Arc<Shared>, url: &str, expect: &str) -> (Fetched, bool) {
    let body = shared.platform.temp_dir().join(format!(
        "teamd-uptime.{}.{}",
        std::process::id(),
        posts::random_hex().unwrap_or_default()
    ));
    let spec = ProcessSpec::new("curl").args([
        OsString::from("-q"),
        "--silent".into(),
        "--show-error".into(),
        "--proto".into(),
        "=http,https".into(),
        "--connect-timeout".into(),
        CONNECT_SECONDS.to_string().into(),
        "--max-time".into(),
        FETCH_SECONDS.to_string().into(),
        "--max-filesize".into(),
        MAX_FILESIZE.to_string().into(),
        "--user-agent".into(),
        USER_AGENT.into(),
        "--output".into(),
        body.as_os_str().to_owned(),
        "--write-out".into(),
        "%{http_code}".into(),
        url.into(),
    ]);
    let spec = ProcessSpec {
        stdin: Stdio::Null,
        stdout: Stdio::Capture,
        stderr: Stdio::Capture,
        unset_environment: vec!["AGENT_TEAM_ROLE".into(), "AGENT_TEAM_TASK".into()],
        ..spec
    };
    let running = Arc::clone(&shared.platform);
    let finished = tokio::task::spawn_blocking(move || {
        let child = running.spawn(&spec)?;
        running.finish(child, Some(FETCH_LIMIT))
    })
    .await
    .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))));
    let read = std::fs::read(&body).unwrap_or_default();
    let _gone = std::fs::remove_file(&body);
    match finished {
        Ok(finished) => {
            let exit = finished.status.map(|status| status.code().unwrap_or(-1));
            fetched(
                exit,
                finished.stdout.trim(),
                &finished.stderr,
                &read,
                expect,
            )
        }
        Err(error) => (
            Fetched {
                ok: false,
                reason: Some(format!("curl could not run: {error}")),
            },
            false,
        ),
    }
}

async fn registry(shared: &Arc<Shared>) -> Result<Vec<Check>, Error> {
    let unread = |why: String| Error::from(TeamdReason::UptimeUnread(why));
    let said = |said: Result<String, String>| said.map_err(unread);
    let listed = said(
        posts::bounded(
            shared,
            PROJECT,
            vec!["--list".into()],
            (format!("{PROJECT} --list"), REGISTRY_LIMIT),
        )
        .await?,
    )?;
    let mut checks = Vec::new();
    for project in listed.split_whitespace() {
        let shown = format!("{PROJECT} {project} uptime");
        let text = said(
            posts::bounded(
                shared,
                PROJECT,
                vec![project.into(), "uptime".into()],
                (shown.clone(), REGISTRY_LIMIT),
            )
            .await?,
        )?;
        let read: Vec<Check> = serde_json::from_str(&text)
            .map_err(|error| unread(format!("{shown} printed no list of checks: {error}")))?;
        checks.extend(read.into_iter().map(|check| Check {
            project: project.to_owned(),
            ..check
        }));
    }
    Ok(checks)
}

fn counts() -> Counts {
    COUNTS
        .lock()
        .map(|counts| counts.clone())
        .unwrap_or_default()
}

fn keep(counts: Counts) {
    if let Ok(mut kept) = COUNTS.lock() {
        *kept = counts;
    }
}

fn standing(shared: &Shared) -> Vec<Notice> {
    shared.snapshot.borrow().notices.standing().to_vec()
}

pub async fn status_of(shared: Arc<Shared>) -> Result<UptimeStatusAnswer, Error> {
    let checks = registry(&shared).await?;
    drop(JUDGING.lock().await);
    let counts = counts();
    let standing = resumed(standing(&shared), &counts);
    Ok(status(&checks, &counts, &standing, fence::utc_offset()))
}

pub async fn run(shared: Arc<Shared>) -> Result<UptimeRunAnswer, Error> {
    posts::lease_refusal(&shared, DOES).await?;
    let holds = posts::on_lease(&shared, fence::holds_here).await;
    if holds == Holds::Here {
        return round(&shared).await;
    }
    let machine = shared
        .platform
        .machine()
        .unwrap_or_else(|_| "this machine".to_owned());
    let does = DOES.to_owned();
    Err(Error::from(if holds == Holds::Unread {
        LeaseReason::LeaseRefusalUnread {
            machine,
            cause: "its lease changed while it was read".to_owned(),
            does,
            remedy: "Try again.".to_owned(),
        }
    } else {
        LeaseReason::NotLeaseHolder { machine, does }
    }))
}

pub async fn beat(shared: Arc<Shared>) {
    match posts::on_lease(&shared, fence::holds_here).await {
        Holds::Here => {}
        Holds::Elsewhere | Holds::Unread => return,
    }
    match round(&shared).await {
        Ok(answer) => {
            for line in &answer.lines {
                tracing::info!("uptime: {line}");
            }
            for problem in &answer.problems {
                tracing::warn!("uptime: {problem}");
            }
        }
        Err(error) => tracing::warn!("uptime: the round failed: {error}"),
    }
}

fn row() -> Result<&'static NoticeSource, Error> {
    notices::row(SOURCE)
}

async fn round(shared: &Arc<Shared>) -> Result<UptimeRunAnswer, Error> {
    let mut answer = UptimeRunAnswer {
        skipped: false,
        lines: Vec::new(),
        posts: Vec::new(),
        problems: Vec::new(),
        push: None,
    };
    let Ok(_round) = ROUND.try_lock() else {
        answer.skipped = true;
        answer
            .lines
            .push("another uptime round is checking; skipped".to_owned());
        return Ok(answer);
    };
    let checks = registry(shared).await?;
    if checks.is_empty() {
        return Ok(answer);
    }
    let now = posts::now();
    let mut fetches = tokio::task::JoinSet::new();
    for check in &checks {
        let (shared, key, url, expect) = (
            Arc::clone(shared),
            check.key(),
            check.url.clone(),
            check.expect.clone(),
        );
        fetches.spawn(async move { (key, fetch(&shared, &url, &expect).await.0) });
    }
    let mut results = BTreeMap::new();
    while let Some(joined) = fetches.join_next().await {
        let (key, result) =
            joined.map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?;
        results.insert(key, result);
    }
    let failing = results.values().filter(|result| !result.ok).count();
    if failing > 0 {
        let (probe, answered) = fetch(shared, KNOWN_GOOD, "").await;
        if !answered {
            let why = probe.reason.unwrap_or_else(|| "no HTTP status".to_owned());
            let mut kept = counts();
            kept.written = Some(now.clone());
            keep(kept);
            answer.lines.push(format!(
                "cannot reach the internet: {KNOWN_GOOD}: {why}; {failing} failing check(s) not counted"
            ));
            answer.problems.push(format!(
                "this machine cannot reach the internet ({KNOWN_GOOD}: {why}), so {failing} failing check(s) were not counted"
            ));
            return Ok(answer);
        }
    }
    let _judging = teamd_notices::judging(shared).await;
    let counted = count(&counts(), &checks, &results, &now);
    keep(counted.counts.clone());
    let row = row()?;
    let held = resumed(standing(shared), &counted.counts);
    let taken_at = teamd_notices::taken_at(shared.platform.as_ref());
    let machine = shared
        .platform
        .machine()
        .unwrap_or_else(|_| "this machine".to_owned());
    let offset = fence::utc_offset();
    let gone = gone(&held, &checks, &counted.dropped);
    let wanted = wanted(
        &counted.counts,
        &checks,
        &held,
        (&gone, taken_at.as_deref()),
        (&machine, offset),
    );
    let used = shared.snapshot.borrow().notices.clone();
    let plan = notices::plan(
        &held,
        &Judging {
            row,
            wanted: &wanted,
            taken_at: taken_at.as_deref(),
            now: &now,
            remind_minutes: Some(REMIND_MINUTES),
            dropped: &gone,
        },
        &|item| used.used(item),
    )?;
    answer
        .lines
        .extend(lines(&counted.counts, &checks, &plan.closed));
    let mut logged: Vec<String> = plan
        .opened
        .iter()
        .filter_map(|id| plan.notices.iter().find(|notice| notice.id == *id))
        .map(|notice| opened_line(notice).to_string())
        .collect();
    logged.extend(
        plan.closed
            .iter()
            .map(|closed| closed_line(&closed.notice.id, closed.why, &now).to_string()),
    );
    if !logged.is_empty() {
        match append_all(
            shared,
            logged,
            &format!("notice-{SOURCE}-{}", posts::random_hex()?),
        )
        .await
        {
            Ok(batched) => answer.push = push_due(&batched),
            Err(error) => {
                answer
                    .problems
                    .push(format!("the round's notices were not logged: {error}"));
                return Ok(answer);
            }
        }
    }
    for due in dues(&plan, &counted.counts, &checks, &now, offset) {
        let (posted, more) = act(shared, row, &due).await;
        if more.is_some() {
            answer.push = more;
        }
        let keys = due.keys().join(", ");
        if let Some(why) = &posted.withheld {
            answer.lines.push(format!(
                "withheld a post's text from #coordinator ({why}); the full text is in {}",
                teamd_notices::WITHHELD_SHOWN
            ));
        }
        if posted.ok {
            answer.lines.push(format!(
                "posted to #coordinator (message {}): {}: {keys}",
                posted.message.as_deref().unwrap_or("none"),
                posted.kind
            ));
        } else {
            answer.problems.push(format!(
                "the post to #coordinator failed ({}); it is tried again next run",
                posted.reason.as_deref().unwrap_or("no reason given")
            ));
        }
        answer.posts.push(posted);
    }
    Ok(answer)
}

async fn act(
    shared: &Arc<Shared>,
    row: &NoticeSource,
    due: &Due,
) -> (UptimePosted, Option<PushDue>) {
    let now = posts::now();
    let (text, withheld) = teamd_notices::scanned(shared, KIND, &due.text()).await;
    let mut posted = UptimePosted {
        kind: due.kind.name().to_owned(),
        keys: due.keys(),
        ok: false,
        message: None,
        reason: None,
        withheld,
    };
    let task = TaskId::team();
    let keys: Vec<EffectKey> = due
        .notices
        .iter()
        .map(|notice| EffectKey {
            effect: EffectKind::DoorPost.into(),
            target: "coordinator".to_owned(),
            key: effect_key(&notice.id, due.act, &now),
        })
        .collect();
    let mut machine = shared.snapshot.borrow().effects.as_ref().clone();
    let claims: Result<Vec<String>, Error> = keys
        .iter()
        .map(|key| effects::claim(&mut machine, task.as_str(), key, &now))
        .collect();
    let claimed = match claims {
        Ok(lines) => {
            posts::claim_all(
                shared,
                lines,
                &format!(
                    "notice-{SOURCE}-claim-{}",
                    posts::random_hex().unwrap_or_default()
                ),
            )
            .await
        }
        Err(error) => Err(error),
    };
    let _acting = match claimed {
        Ok(acting) => acting,
        Err(error) => {
            posted.reason = Some(error.to_string());
            return (posted, None);
        }
    };
    let outcome = teamd_notices::post_flagged(shared, &text, NO_PREVIEW).await;
    let at = posts::now();
    let ok = outcome.failure.is_none();
    let settle = outcome.failure.clone().map_or(Settle::Done, Settle::Failed);
    let message: Option<DoorRef> = outcome.messages.first().cloned();
    let mut lines = Vec::new();
    for (key, (notice, own)) in keys.iter().zip(due.notices.iter().zip(&due.texts)) {
        match effects::settle(&mut machine, task.as_str(), key, &settle, &at) {
            Ok(line) => lines.push(line),
            Err(error) => {
                posted.reason = Some(error.to_string());
                return (posted, None);
            }
        }
        let shown = if posted.withheld.is_some() {
            &text
        } else {
            own
        };
        match (due.act, ok, &message) {
            (Do::Post, true, _) => {
                lines.push(surfaced_line(notice, &outcome.messages, shown, &at).to_string());
            }
            (Do::Remind, true, Some(message)) => {
                lines.push(reminded_line(&notice.id, message, &at).to_string());
            }
            (Do::End, _, _) if ok || !row.retry_end => {
                lines.push(ended_line(&notice.id, &at, !ok).to_string());
            }
            _ => {}
        }
    }
    posted.ok = ok;
    posted.message = message.map(|message| message.id().to_owned());
    posted.reason = outcome.failure;
    match append_all(
        shared,
        lines,
        &format!(
            "notice-{SOURCE}-{}",
            posts::random_hex().unwrap_or_default()
        ),
    )
    .await
    {
        Ok(batched) => (posted, push_due(&batched)),
        Err(error) => {
            posted.reason = Some(format!(
                "{}; and its outcome was not logged: {error}",
                posted.reason.as_deref().unwrap_or("it went")
            ));
            (posted, None)
        }
    }
}
