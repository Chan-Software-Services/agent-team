use std::fmt;
use std::path::{Path, PathBuf};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::chain::sha256_hex;
use crate::error::{Age, Class, Error, GuardReason, LeaseReason, Reason};

pub const TTL_MINUTES: u64 = 60;
pub const PROBE_FRESH_SECONDS: i64 = 180;
pub const CLOCK_SKEW_SECONDS: i64 = 60;
pub const NO_NAME: &str = "this machine";
pub const LOCK: &str = "lease.lock";
pub const RECORD: &str = "lease.json";
pub const PROBE: &str = "probe.json";
pub const OFFLINE: &str = "offline";
pub const FENCE: &str = "fenced";

const DAY: i64 = 86_400;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Time(i64);

impl Time {
    #[must_use]
    pub fn from_seconds(seconds: i64) -> Self {
        Self(seconds)
    }

    #[must_use]
    pub fn seconds(self) -> i64 {
        self.0
    }

    #[must_use]
    pub fn ahead_of(self, now: Time) -> bool {
        self.0 - now.0 > CLOCK_SKEW_SECONDS
    }

    #[must_use]
    pub fn parse(text: &str) -> Option<Self> {
        let bytes = text.as_bytes();
        if bytes.len() != 20 {
            return None;
        }
        let shape = bytes.iter().enumerate().all(|(at, byte)| match at {
            4 | 7 => *byte == b'-',
            10 => *byte == b'T',
            13 | 16 => *byte == b':',
            19 => *byte == b'Z',
            _ => byte.is_ascii_digit(),
        });
        if !shape {
            return None;
        }
        let number = |from: usize, to: usize| -> Option<i64> { text.get(from..to)?.parse().ok() };
        let year = number(0, 4)?;
        let month = number(5, 7)?;
        let day = number(8, 10)?;
        let hour = number(11, 13)?;
        let minute = number(14, 16)?;
        let second = number(17, 19)?;
        let fits = (1..=12).contains(&month)
            && (1..=31).contains(&day)
            && hour < 24
            && minute < 60
            && second <= 60;
        fits.then(|| {
            Self(days_from_civil(year, month, day) * DAY + hour * 3600 + minute * 60 + second)
        })
    }

    #[must_use]
    pub fn iso(self) -> String {
        let (year, month, day) = civil_from_days(self.0.div_euclid(DAY));
        let of_day = self.0.rem_euclid(DAY);
        format!(
            "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}Z",
            of_day / 3600,
            of_day % 3600 / 60,
            of_day % 60
        )
    }

    #[must_use]
    pub fn clock(self, utc_offset_seconds: i64) -> String {
        let of_day = (self.0 + utc_offset_seconds).rem_euclid(DAY);
        format!("{:02}:{:02}", of_day / 3600, of_day % 3600 / 60)
    }
}

fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let of_era = year - era * 400;
    let shifted = (month + 9) % 12;
    let of_year = (153 * shifted + 2) / 5 + day - 1;
    let of_cycle = of_era * 365 + of_era / 4 - of_era / 100 + of_year;
    era * 146_097 + of_cycle - 719_468
}

fn civil_from_days(days: i64) -> (i64, i64, i64) {
    let days = days + 719_468;
    let era = days.div_euclid(146_097);
    let of_cycle = days - era * 146_097;
    let of_era = (of_cycle - of_cycle / 1460 + of_cycle / 36_524 - of_cycle / 146_096) / 365;
    let of_year = of_cycle - (365 * of_era + of_era / 4 - of_era / 100);
    let shifted = (5 * of_year + 2) / 153;
    let day = of_year - (153 * shifted + 2) / 5 + 1;
    let month = if shifted < 10 {
        shifted + 3
    } else {
        shifted - 9
    };
    let year = of_era + era * 400;
    (if month <= 2 { year + 1 } else { year }, month, day)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum State {
    Held,
    Released,
}

impl State {
    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            State::Held => "held",
            State::Released => "released",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Anchor {
    pub lines: u64,
    pub head: String,
}

impl Anchor {
    #[must_use]
    pub fn unanchored() -> Self {
        Self {
            lines: 0,
            head: String::new(),
        }
    }

    #[must_use]
    pub fn of(ledger: &[u8]) -> Self {
        let lines = ledger.iter().filter(|byte| **byte == b'\n').count();
        let head = whole_lines(ledger)
            .last()
            .map_or_else(String::new, sha256_hex);
        Self {
            lines: u64::try_from(lines).unwrap_or(u64::MAX),
            head,
        }
    }

    #[must_use]
    pub fn extends(&self, ledger: &[u8]) -> bool {
        let Some(at) = usize::try_from(self.lines)
            .ok()
            .and_then(|lines| lines.checked_sub(1))
        else {
            return true;
        };
        whole_lines(ledger)
            .nth(at)
            .is_some_and(|line| sha256_hex(line) == self.head)
    }
}

fn whole_lines(ledger: &[u8]) -> impl Iterator<Item = &[u8]> {
    ledger
        .split_inclusive(|byte| *byte == b'\n')
        .filter_map(|line| line.strip_suffix(b"\n"))
}

fn short(commit: &str) -> String {
    commit.chars().take(12).collect()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Lease {
    pub holder: Option<String>,
    pub epoch: u64,
    pub state: State,
    pub taken_at: Option<String>,
    pub renewed_at: Option<String>,
    pub ttl_minutes: u64,
    pub stolen_from: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub anchor: Option<Anchor>,
}

impl Lease {
    #[must_use]
    pub fn released() -> Self {
        Self {
            holder: None,
            epoch: 0,
            state: State::Released,
            taken_at: None,
            renewed_at: None,
            ttl_minutes: TTL_MINUTES,
            stolen_from: None,
            anchor: None,
        }
    }

    pub fn parse(tip: &str, bytes: &[u8]) -> Result<Self, Error> {
        let malformed = || {
            Error::from(LeaseReason::LeaseMalformed {
                tip: tip.to_owned(),
            })
        };
        let lease: Self = object(bytes).ok_or_else(malformed)?;
        let date = |text: Option<&String>| text.is_none_or(|text| Time::parse(text).is_some());
        if lease.holder.is_none()
            || !date(lease.taken_at.as_ref())
            || !date(lease.renewed_at.as_ref())
        {
            return Err(malformed());
        }
        Ok(lease)
    }

    #[must_use]
    pub fn anchor_or_unanchored(&self) -> Anchor {
        self.anchor.clone().unwrap_or_else(Anchor::unanchored)
    }

    fn holder_name(&self) -> String {
        self.holder.clone().unwrap_or_default()
    }
}

fn object<T: DeserializeOwned>(bytes: &[u8]) -> Option<T> {
    let value: serde_json::Value = serde_json::from_slice(bytes).ok()?;
    if !value.is_object() {
        return None;
    }
    serde_json::from_value(value).ok()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LocalLease {
    pub commit: String,
    pub holder: Option<String>,
    pub epoch: u64,
    pub state: State,
    pub taken_at: Option<String>,
    pub written_at: String,
}

impl LocalLease {
    #[must_use]
    pub fn of(lease: &Lease, commit: &str, now: Time) -> Self {
        Self {
            commit: commit.to_owned(),
            holder: lease.holder.clone(),
            epoch: lease.epoch,
            state: lease.state,
            taken_at: lease.taken_at.clone(),
            written_at: now.iso(),
        }
    }

    #[must_use]
    pub fn held_by(&self, machine: &str) -> bool {
        self.state == State::Held && self.holder.as_deref() == Some(machine)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Fenced {
    pub since: String,
    pub holder: Option<String>,
    pub epoch: Option<u64>,
}

impl Fenced {
    #[must_use]
    pub fn read(bytes: &[u8], mtime: Time) -> Self {
        let value = json_object(bytes);
        Self {
            since: since_or(&value, mtime),
            holder: value
                .get("holder")
                .and_then(serde_json::Value::as_str)
                .map(str::to_owned),
            epoch: value.get("epoch").and_then(serde_json::Value::as_u64),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Offline {
    pub since: String,
}

impl Offline {
    #[must_use]
    pub fn read(bytes: &[u8], mtime: Time) -> Self {
        Self {
            since: since_or(&json_object(bytes), mtime),
        }
    }
}

fn json_object(bytes: &[u8]) -> serde_json::Map<String, serde_json::Value> {
    match serde_json::from_slice(bytes) {
        Ok(serde_json::Value::Object(map)) => map,
        Ok(
            serde_json::Value::Null
            | serde_json::Value::Bool(..)
            | serde_json::Value::Number(..)
            | serde_json::Value::String(..)
            | serde_json::Value::Array(..),
        )
        | Err(..) => serde_json::Map::new(),
    }
}

fn since_or(value: &serde_json::Map<String, serde_json::Value>, mtime: Time) -> String {
    value
        .get("since")
        .and_then(serde_json::Value::as_str)
        .map_or_else(|| mtime.iso(), str::to_owned)
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Probe {
    pub checked_at: String,
    pub reachable: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tip: Option<String>,
    #[serde(default)]
    pub lease: Option<Lease>,
    #[serde(default)]
    pub unchanged_seconds: i64,
}

impl Probe {
    #[must_use]
    pub fn counted_from(self, previous: Option<&Probe>) -> Self {
        Self {
            unchanged_seconds: previous.map_or(0, |previous| self.unchanged_since(previous)),
            ..self
        }
    }

    fn unchanged_since(&self, previous: &Probe) -> i64 {
        if !self.reachable {
            return previous.unchanged_seconds;
        }
        if self.tip.is_none() || self.tip != previous.tip {
            return 0;
        }
        match (
            Time::parse(&self.checked_at),
            Time::parse(&previous.checked_at),
        ) {
            (Some(now), Some(before)) => previous
                .unchanged_seconds
                .saturating_add((now.0 - before.0).clamp(0, PROBE_FRESH_SECONDS)),
            _ => 0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reading<T> {
    Absent,
    Unreadable,
    Read(T),
}

impl<T: DeserializeOwned> Reading<T> {
    #[must_use]
    pub fn of(bytes: Option<&[u8]>) -> Self {
        match bytes {
            None => Reading::Absent,
            Some(bytes) => object(bytes).map_or(Reading::Unreadable, Reading::Read),
        }
    }
}

impl<T> Reading<T> {
    #[must_use]
    pub fn read(&self) -> Option<&T> {
        match self {
            Reading::Read(value) => Some(value),
            Reading::Absent | Reading::Unreadable => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum NotHolding {
    Elsewhere { holder: String },
    Released,
    Unreadable(PathBuf),
    Unnamed,
    NeverTaken,
}

#[must_use]
pub fn append_refusal(
    machine: Option<&str>,
    record: &Reading<LocalLease>,
    probe: &Reading<Probe>,
    state_dir: &Path,
) -> Option<NotHolding> {
    match record {
        Reading::Absent => match probe {
            Reading::Absent => None,
            Reading::Unreadable => Some(NotHolding::Unreadable(state_dir.join(PROBE))),
            Reading::Read(probe) => probe
                .tip
                .as_deref()
                .is_some_and(|tip| !tip.is_empty())
                .then_some(NotHolding::NeverTaken),
        },
        Reading::Unreadable => Some(NotHolding::Unreadable(state_dir.join(RECORD))),
        Reading::Read(record) => {
            let Some(machine) = machine else {
                return Some(NotHolding::Unnamed);
            };
            if record.held_by(machine) {
                return None;
            }
            Some(match (record.state, &record.holder) {
                (State::Released, _) => NotHolding::Released,
                (State::Held, Some(holder)) => NotHolding::Elsewhere {
                    holder: holder.clone(),
                },
                (State::Held, None) => NotHolding::Unreadable(state_dir.join(RECORD)),
            })
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Seen {
    pub machine: String,
    pub now: Time,
    pub lease: Lease,
    pub unchanged_seconds: i64,
    pub written: Option<LocalLease>,
    pub fenced: Option<Fenced>,
}

impl Seen {
    #[must_use]
    pub fn renewed(&self) -> Option<Time> {
        Time::parse(self.lease.renewed_at.as_deref()?)
    }

    #[must_use]
    pub fn renewed_ahead(&self) -> bool {
        self.renewed()
            .is_some_and(|renewed| renewed.ahead_of(self.now))
    }

    #[must_use]
    pub fn age_seconds(&self) -> Option<i64> {
        Some(self.now.seconds() - self.renewed()?.seconds())
    }

    #[must_use]
    pub fn age_minutes(&self) -> Option<i64> {
        self.age_seconds().map(|age| age.div_euclid(60))
    }

    #[must_use]
    pub fn held(&self) -> bool {
        self.lease.state == State::Held
    }

    #[must_use]
    pub fn stale(&self) -> bool {
        let ttl = i64::try_from(self.lease.ttl_minutes.saturating_mul(60)).unwrap_or(i64::MAX);
        self.held() && self.unchanged_seconds > ttl
    }

    #[must_use]
    pub fn unchanged_minutes(&self) -> i64 {
        self.unchanged_seconds.div_euclid(60)
    }

    fn holder_is_me(&self) -> bool {
        self.lease.holder.as_deref() == Some(self.machine.as_str())
    }

    #[must_use]
    pub fn mine(&self) -> bool {
        self.held() && self.holder_is_me()
    }

    #[must_use]
    pub fn held_by_other(&self) -> bool {
        self.held() && !self.holder_is_me()
    }

    #[must_use]
    pub fn written_mine(&self) -> bool {
        self.written
            .as_ref()
            .is_some_and(|written| written.holder.as_deref() == Some(self.machine.as_str()))
    }

    #[must_use]
    pub fn written_epoch(&self) -> Option<u64> {
        self.written
            .as_ref()
            .filter(|_| self.written_mine())
            .map(|written| written.epoch)
    }

    #[must_use]
    pub fn lost(&self) -> bool {
        self.written.as_ref().is_some_and(|written| {
            self.written_mine()
                && written.state == State::Held
                && (!self.holder_is_me() || self.lease.epoch > written.epoch)
        })
    }

    #[must_use]
    pub fn after(&self, result: &Result<Outcome, Error>, commit: &str) -> Seen {
        let mut next = self.clone();
        match result {
            Ok(Outcome::Write { lease, .. }) => {
                next.written = Some(LocalLease::of(lease, commit, self.now));
                next.lease = lease.clone();
                next.unchanged_seconds = 0;
                next.fenced = None;
            }
            Ok(Outcome::Fence { fenced, .. } | Outcome::FenceAndAsk { fenced, .. }) => {
                next.fenced = Some(fenced.clone());
            }
            Ok(Outcome::Nothing(..) | Outcome::Ask(..)) | Err(..) => {}
        }
        next
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct LeaseView {
    #[serde(flatten)]
    pub lease: Lease,
    pub stale: bool,
    pub age_minutes: Option<i64>,
    pub unchanged_minutes: Option<i64>,
    pub mine: bool,
    pub lost: bool,
    pub fenced: Option<String>,
    pub offline_since: Option<String>,
    pub confirmed: bool,
}

impl LeaseView {
    #[must_use]
    pub fn of(seen: &Seen, offline: Option<&Offline>, confirmed: bool) -> Self {
        Self {
            lease: seen.lease.clone(),
            stale: seen.stale(),
            age_minutes: seen.age_minutes(),
            unchanged_minutes: seen.held().then(|| seen.unchanged_minutes()),
            mine: seen.mine(),
            lost: seen.lost(),
            fenced: seen.fenced.as_ref().map(|fenced| fenced.since.clone()),
            offline_since: offline.map(|offline| offline.since.clone()),
            confirmed,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LocalRecords {
    pub record: Option<Vec<u8>>,
    pub probe: Option<Vec<u8>>,
    pub fenced: Option<(Vec<u8>, Time)>,
    pub offline: Option<(Vec<u8>, Time)>,
}

impl LocalRecords {
    #[must_use]
    pub fn seen(&self, machine: &str, now: Time, lease: Lease) -> Seen {
        Seen {
            machine: machine.to_owned(),
            now,
            lease,
            unchanged_seconds: self.probe().map_or(0, |probe| probe.unchanged_seconds),
            written: Reading::<LocalLease>::of(self.record.as_deref())
                .read()
                .cloned(),
            fenced: self
                .fenced
                .as_ref()
                .map(|(bytes, mtime)| Fenced::read(bytes, *mtime)),
        }
    }

    #[must_use]
    pub fn offline(&self) -> Option<Offline> {
        self.offline
            .as_ref()
            .map(|(bytes, mtime)| Offline::read(bytes, *mtime))
    }

    fn probe(&self) -> Option<Probe> {
        Reading::<Probe>::of(self.probe.as_deref()).read().cloned()
    }

    #[must_use]
    pub fn last_known_lease(&self) -> Option<Lease> {
        self.probe()?.lease
    }

    #[must_use]
    pub fn last_known(&self, machine: &str, now: Time) -> LeaseView {
        let lease = self.last_known_lease().unwrap_or_else(Lease::released);
        LeaseView::of(
            &self.seen(machine, now, lease),
            self.offline().as_ref(),
            false,
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Accepted {
    pub machine: String,
    pub epoch: u64,
    pub anchor: Anchor,
    pub ledger: Anchor,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Typed {
    pub shown: String,
    pub typed: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ask {
    Steal {
        holder: String,
        epoch: u64,
        renewed_at: Option<String>,
        age_minutes: Option<i64>,
        unchanged_minutes: i64,
        stale: bool,
    },
    AcceptLedger {
        lines: u64,
        anchor: Anchor,
        extends: bool,
    },
}

impl Ask {
    #[must_use]
    pub fn steal(seen: &Seen) -> Self {
        Ask::Steal {
            holder: seen.lease.holder_name(),
            epoch: seen.lease.epoch,
            renewed_at: seen.lease.renewed_at.clone(),
            age_minutes: seen.age_minutes(),
            unchanged_minutes: seen.unchanged_minutes(),
            stale: seen.stale(),
        }
    }

    #[must_use]
    pub fn accept_ledger(seen: &Seen, ledger: &[u8]) -> Self {
        let anchor = seen.lease.anchor_or_unanchored();
        Ask::AcceptLedger {
            lines: Anchor::of(ledger).lines,
            extends: anchor.extends(ledger),
            anchor,
        }
    }

    #[must_use]
    pub fn prompt(&self) -> String {
        match self {
            Ask::Steal {
                holder,
                epoch,
                renewed_at,
                age_minutes,
                unchanged_minutes,
                stale,
            } => format!(
                "The lease: holder: {holder}, epoch {epoch}, renewed {} ({}, seen unchanged here for {unchanged_minutes} minutes, {}).\nType the holder's name to steal the lease: ",
                renewed_at.as_deref().unwrap_or_default(),
                Age(*age_minutes),
                freshness(*stale)
            ),
            Ask::AcceptLedger {
                lines,
                anchor,
                extends,
            } => format!(
                "The team home's ledger has {lines} lines and {} the lease's anchor (line {}, head {}).\nType its line count to accept it as the team's record: ",
                if *extends {
                    "extends"
                } else {
                    "does not extend"
                },
                anchor.lines,
                short(&anchor.head)
            ),
        }
    }
}

fn freshness(stale: bool) -> &'static str {
    if stale { "stale" } else { "fresh" }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    Write {
        lease: Lease,
        message: String,
        done: String,
        accepted: Option<Box<Accepted>>,
    },
    Nothing(String),
    Fence {
        fenced: Fenced,
        seen: String,
    },
    Ask(Ask),
    FenceAndAsk {
        fenced: Fenced,
        seen: String,
        ask: Ask,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Kind {
    Write,
    Nothing,
    Refuse,
    Retry,
    Fence,
    Ask,
    FenceAndAsk,
}

impl Kind {
    #[must_use]
    pub fn of(result: &Result<Outcome, Error>) -> Self {
        match result {
            Ok(Outcome::Write { .. }) => Kind::Write,
            Ok(Outcome::Nothing(..)) => Kind::Nothing,
            Ok(Outcome::Fence { .. }) => Kind::Fence,
            Ok(Outcome::Ask(..)) => Kind::Ask,
            Ok(Outcome::FenceAndAsk { .. }) => Kind::FenceAndAsk,
            Err(error) => match error.class {
                Class::Refused | Class::Bug => Kind::Refuse,
                Class::Conflict | Class::Unavailable => Kind::Retry,
            },
        }
    }
}

#[must_use]
pub fn fence_reason(fenced: &Fenced) -> String {
    match &fenced.holder {
        Some(holder) => format!(
            "fenced since {} (holder seen {holder}, epoch {})",
            fenced.since,
            fenced
                .epoch
                .map_or_else(|| "?".to_owned(), |epoch| epoch.to_string())
        ),
        None => format!("fenced since {}", fenced.since),
    }
}

#[must_use]
pub fn fence_of(seen: &Seen) -> Outcome {
    let (fenced, seen) = fenced_by(seen);
    Outcome::Fence { fenced, seen }
}

fn fenced_by(seen: &Seen) -> (Fenced, String) {
    let holder = seen.lease.holder_name();
    let epoch = seen.lease.epoch;
    let verb = match seen.lease.state {
        State::Held => "holds",
        State::Released => "released",
    };
    (
        Fenced {
            since: seen.now.iso(),
            holder: Some(holder.clone()),
            epoch: Some(epoch),
        },
        format!("{holder} {verb} it (epoch {epoch})"),
    )
}

fn not_held(seen: &Seen) -> Result<(), Error> {
    let lease = &seen.lease;
    let machine = seen.machine.clone();
    let reason = if let Some(fenced) = &seen.fenced {
        LeaseReason::LeaseFenced {
            machine,
            why: fence_reason(fenced),
        }
    } else if lease.state == State::Released {
        LeaseReason::LeaseReleased {
            holder: lease.holder.clone(),
            epoch: lease.epoch,
        }
    } else if !seen.holder_is_me() {
        LeaseReason::LeaseHeldElsewhere {
            machine,
            holder: lease.holder_name(),
            epoch: lease.epoch,
            age_minutes: seen.age_minutes(),
            was_mine: seen.written_mine(),
        }
    } else {
        match seen.written_epoch() {
            None => LeaseReason::LeaseUnrecorded {
                machine,
                epoch: lease.epoch,
            },
            Some(written) if written != lease.epoch => LeaseReason::LeaseEpochUnwritten {
                machine,
                epoch: lease.epoch,
                written,
            },
            Some(..) => return Ok(()),
        }
    };
    Err(Error::from(reason))
}

fn fencing(seen: &Seen, result: Result<Outcome, Error>) -> Result<Outcome, Error> {
    match result {
        Ok(Outcome::Write { .. }) => result,
        Ok(Outcome::Ask(ask)) if seen.lost() => {
            let (fenced, seen) = fenced_by(seen);
            Ok(Outcome::FenceAndAsk { fenced, seen, ask })
        }
        _ if seen.lost() => Ok(fence_of(seen)),
        _ => result,
    }
}

fn check(seen: &Seen) -> Result<String, Error> {
    not_held(seen)?;
    Ok(format!(
        "{} holds the lease, epoch {}",
        seen.machine, seen.lease.epoch
    ))
}

fn holder_check(seen: &Seen, accepting: bool) -> Result<(), Error> {
    if !seen.held_by_other() {
        return Ok(());
    }
    let holder = seen.lease.holder_name();
    let epoch = seen.lease.epoch;
    let age_minutes = seen.age_minutes();
    let unchanged_minutes = seen.unchanged_minutes();
    Err(if seen.stale() {
        Error::from(LeaseReason::LeaseHeldStale {
            holder,
            epoch,
            age_minutes,
            unchanged_minutes,
            accepting,
        })
    } else {
        Error::from(LeaseReason::LeaseHeld {
            holder,
            epoch,
            age_minutes,
            unchanged_minutes,
            accepting,
        })
    })
}

fn extends_check(seen: &Seen, ledger: &[u8], stealing: bool) -> Result<(), Error> {
    let anchor = seen.lease.anchor_or_unanchored();
    if anchor.extends(ledger) {
        return Ok(());
    }
    Err(Error::from(LeaseReason::LedgerNotExtending {
        anchor,
        ledger: Anchor::of(ledger),
        stealing,
    }))
}

fn typed_holder(seen: &Seen, typed: Option<&Typed>) -> Result<Option<String>, Error> {
    let holder = seen.lease.holder_name();
    match typed.filter(|typed| typed.shown == holder) {
        None => Ok(None),
        Some(typed) if typed.typed == holder => Ok(Some(holder)),
        Some(typed) => Err(Error::from(LeaseReason::StealMistyped {
            typed: typed.typed.clone(),
            holder,
        })),
    }
}

fn typed_count(ledger: &[u8], typed: &str) -> Result<Anchor, Error> {
    let next = Anchor::of(ledger);
    if typed == next.lines.to_string() {
        return Ok(next);
    }
    Err(Error::from(LeaseReason::AcceptLedgerMiscount {
        typed: typed.to_owned(),
        lines: next.lines,
    }))
}

fn acceptance(seen: &Seen, epoch: u64, ledger: Anchor) -> Box<Accepted> {
    Box::new(Accepted {
        machine: seen.machine.clone(),
        epoch,
        anchor: seen.lease.anchor_or_unanchored(),
        ledger,
    })
}

fn renewed(seen: &Seen) -> Lease {
    let mut lease = seen.lease.clone();
    lease.renewed_at = Some(seen.now.iso());
    lease.ttl_minutes = TTL_MINUTES;
    lease
}

fn new_lease(
    seen: &Seen,
    epoch: u64,
    stolen_from: Option<String>,
    anchor: Option<Anchor>,
) -> Lease {
    Lease {
        holder: Some(seen.machine.clone()),
        epoch,
        state: State::Held,
        taken_at: Some(seen.now.iso()),
        renewed_at: Some(seen.now.iso()),
        ttl_minutes: TTL_MINUTES,
        stolen_from,
        anchor,
    }
}

fn taken(seen: &Seen, anchor: Option<Anchor>) -> Lease {
    if seen.held() {
        let mut lease = renewed(seen);
        if anchor.is_some() {
            lease.anchor = anchor;
        }
        return lease;
    }
    let epoch = if seen.holder_is_me() {
        seen.lease.epoch
    } else {
        seen.lease.epoch.saturating_add(1)
    };
    new_lease(
        seen,
        epoch,
        None,
        anchor.or_else(|| seen.lease.anchor.clone()),
    )
}

pub fn take(seen: &Seen, ledger: &[u8]) -> Result<Outcome, Error> {
    fencing(seen, take_read(seen, ledger))
}

fn take_read(seen: &Seen, ledger: &[u8]) -> Result<Outcome, Error> {
    holder_check(seen, false)?;
    extends_check(seen, ledger, false)?;
    let lease = taken(seen, None);
    Ok(Outcome::Write {
        message: format!("lease: {} take, epoch {}", seen.machine, lease.epoch),
        done: format!("{} holds the lease, epoch {}", seen.machine, lease.epoch),
        lease,
        accepted: None,
    })
}

pub fn steal(seen: &Seen, ledger: &[u8], typed: Option<&Typed>) -> Result<Outcome, Error> {
    fencing(seen, steal_read(seen, ledger, typed))
}

fn steal_read(seen: &Seen, ledger: &[u8], typed: Option<&Typed>) -> Result<Outcome, Error> {
    if !seen.held_by_other() {
        return take_read(seen, ledger);
    }
    extends_check(seen, ledger, true)?;
    let Some(holder) = typed_holder(seen, typed)? else {
        return Ok(Outcome::Ask(Ask::steal(seen)));
    };
    let epoch = seen.lease.epoch.saturating_add(1);
    let lease = new_lease(seen, epoch, Some(holder.clone()), seen.lease.anchor.clone());
    Ok(Outcome::Write {
        message: format!("lease: {} steal from {holder}, epoch {epoch}", seen.machine),
        done: format!(
            "{} holds the lease, epoch {epoch}, stolen from {holder}",
            seen.machine
        ),
        lease,
        accepted: None,
    })
}

pub fn renew(seen: &Seen) -> Result<Outcome, Error> {
    fencing(seen, renew_read(seen))
}

fn renew_read(seen: &Seen) -> Result<Outcome, Error> {
    not_held(seen)?;
    let epoch = seen.lease.epoch;
    Ok(Outcome::Write {
        lease: renewed(seen),
        message: format!("lease: {} renew, epoch {epoch}", seen.machine),
        done: format!("{} renewed the lease, epoch {epoch}", seen.machine),
        accepted: None,
    })
}

pub fn release(seen: &Seen, anchored: Option<(&str, &[u8])>) -> Result<Outcome, Error> {
    fencing(seen, release_read(seen, anchored))
}

fn release_read(seen: &Seen, anchored: Option<(&str, &[u8])>) -> Result<Outcome, Error> {
    let epoch = seen.lease.epoch;
    if seen.lease.state == State::Released {
        return Ok(Outcome::Nothing(if epoch == 0 {
            "the lease is already released (never taken)".to_owned()
        } else {
            format!(
                "the lease is already released (last held by {}, epoch {epoch})",
                seen.lease.holder_name()
            )
        }));
    }
    not_held(seen)?;
    let mut lease = seen.lease.clone();
    lease.state = State::Released;
    let machine = &seen.machine;
    let Some((commit, ledger)) = anchored else {
        return Ok(Outcome::Write {
            lease,
            message: format!("lease: {machine} release, epoch {epoch}"),
            done: format!("{machine} released the lease, epoch {epoch}"),
            accepted: None,
        });
    };
    let next = moved_anchor(seen, commit, ledger)?;
    let line = next.lines;
    lease.anchor = Some(next);
    Ok(Outcome::Write {
        lease,
        message: format!("lease: {machine} release, epoch {epoch}, line {line}"),
        done: format!("{machine} released the lease, epoch {epoch}, anchored at line {line}"),
        accepted: None,
    })
}

fn moved_anchor(seen: &Seen, commit: &str, ledger: &[u8]) -> Result<Anchor, Error> {
    let current = seen.lease.anchor_or_unanchored();
    if !current.extends(ledger) {
        return Err(Error::from(LeaseReason::AnchorNotExtended {
            commit: commit.to_owned(),
            line: current.lines,
        }));
    }
    Ok(Anchor::of(ledger))
}

pub fn anchor(seen: &Seen, commit: &str, ledger: &[u8]) -> Result<Outcome, Error> {
    fencing(seen, anchor_read(seen, commit, ledger))
}

fn anchor_read(seen: &Seen, commit: &str, ledger: &[u8]) -> Result<Outcome, Error> {
    not_held(seen)?;
    let current = seen.lease.anchor_or_unanchored();
    if Anchor::of(ledger) == current {
        return Ok(Outcome::Nothing(format!(
            "the lease is already anchored at line {}",
            current.lines
        )));
    }
    let next = moved_anchor(seen, commit, ledger)?;
    let machine = &seen.machine;
    let epoch = seen.lease.epoch;
    let line = next.lines;
    let mut lease = renewed(seen);
    lease.anchor = Some(next);
    Ok(Outcome::Write {
        lease,
        message: format!("lease: {machine} anchor, epoch {epoch}, line {line}"),
        done: format!("{machine} anchored the lease at line {line}, epoch {epoch}"),
        accepted: None,
    })
}

pub fn accept_ledger_ask(seen: &Seen, ledger: &[u8]) -> Result<Outcome, Error> {
    fencing(seen, Ok(Outcome::Ask(Ask::accept_ledger(seen, ledger))))
}

pub fn accept_ledger(seen: &Seen, ledger: &[u8], typed: &str) -> Result<Outcome, Error> {
    fencing(seen, accept_read(seen, ledger, typed))
}

fn accept_read(seen: &Seen, ledger: &[u8], typed: &str) -> Result<Outcome, Error> {
    holder_check(seen, true)?;
    let next = typed_count(ledger, typed)?;
    let lease = taken(seen, Some(next.clone()));
    let machine = &seen.machine;
    let epoch = lease.epoch;
    let line = next.lines;
    Ok(Outcome::Write {
        message: format!(
            "lease: {machine} take, epoch {epoch}, accepting the ledger at line {line}"
        ),
        done: format!(
            "{machine} holds the lease, epoch {epoch}, accepting the ledger at line {line}"
        ),
        accepted: Some(acceptance(seen, epoch, next)),
        lease,
    })
}

pub fn steal_accepting(
    seen: &Seen,
    ledger: &[u8],
    holder: Option<&Typed>,
    lines: Option<&str>,
) -> Result<Outcome, Error> {
    fencing(seen, steal_accepting_read(seen, ledger, holder, lines))
}

fn steal_accepting_read(
    seen: &Seen,
    ledger: &[u8],
    holder: Option<&Typed>,
    lines: Option<&str>,
) -> Result<Outcome, Error> {
    if !seen.held_by_other() {
        return match lines {
            Some(lines) => accept_read(seen, ledger, lines),
            None => Ok(Outcome::Ask(Ask::accept_ledger(seen, ledger))),
        };
    }
    let Some(holder) = typed_holder(seen, holder)? else {
        return Ok(Outcome::Ask(Ask::steal(seen)));
    };
    let Some(lines) = lines else {
        return Ok(Outcome::Ask(Ask::accept_ledger(seen, ledger)));
    };
    let next = typed_count(ledger, lines)?;
    let machine = &seen.machine;
    let epoch = seen.lease.epoch.saturating_add(1);
    let line = next.lines;
    Ok(Outcome::Write {
        lease: new_lease(seen, epoch, Some(holder.clone()), Some(next.clone())),
        message: format!(
            "lease: {machine} steal from {holder}, epoch {epoch}, accepting the ledger at line {line}"
        ),
        done: format!(
            "{machine} holds the lease, epoch {epoch}, stolen from {holder}, accepting the ledger at line {line}"
        ),
        accepted: Some(acceptance(seen, epoch, next)),
    })
}

pub fn observe(seen: &Seen) -> Result<Outcome, Error> {
    fencing(seen, check(seen).map(Outcome::Nothing))
}

pub fn watch(seen: &Seen) -> Result<Outcome, Error> {
    if seen.mine() && seen.renewed_ahead() {
        renew(seen)
    } else {
        observe(seen)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Event {
    Take,
    StealUnasked,
    StealTyped,
    StealMistyped,
    Renew,
    Release,
    ReleaseAnchored,
    Anchor,
    AcceptRight,
    AcceptWrong,
    StealAcceptUnasked,
    StealAcceptHolder,
    StealAcceptMistyped,
    StealAcceptMiscounted,
    StealAcceptTyped,
    Observe,
}

impl Event {
    pub const ALL: &[Event] = &[
        Event::Take,
        Event::StealUnasked,
        Event::StealTyped,
        Event::StealMistyped,
        Event::Renew,
        Event::Release,
        Event::ReleaseAnchored,
        Event::Anchor,
        Event::AcceptRight,
        Event::AcceptWrong,
        Event::StealAcceptUnasked,
        Event::StealAcceptHolder,
        Event::StealAcceptMistyped,
        Event::StealAcceptMiscounted,
        Event::StealAcceptTyped,
        Event::Observe,
    ];
}

pub fn decide(seen: &Seen, ledger: &[u8], commit: &str, event: Event) -> Result<Outcome, Error> {
    let holder = seen.lease.holder_name();
    let right = Typed {
        shown: holder.clone(),
        typed: holder.clone(),
    };
    let wrong = Typed {
        typed: format!("{holder}-not"),
        shown: holder,
    };
    let count = Anchor::of(ledger).lines.to_string();
    let miscount = "not a count";
    match event {
        Event::Take => take(seen, ledger),
        Event::StealUnasked => steal(seen, ledger, None),
        Event::StealTyped => steal(seen, ledger, Some(&right)),
        Event::StealMistyped => steal(seen, ledger, Some(&wrong)),
        Event::Renew => renew(seen),
        Event::Release => release(seen, None),
        Event::ReleaseAnchored => release(seen, Some((commit, ledger))),
        Event::Anchor => anchor(seen, commit, ledger),
        Event::AcceptRight => accept_ledger(seen, ledger, &count),
        Event::AcceptWrong => accept_ledger(seen, ledger, miscount),
        Event::StealAcceptUnasked => steal_accepting(seen, ledger, None, None),
        Event::StealAcceptHolder => steal_accepting(seen, ledger, Some(&right), None),
        Event::StealAcceptMistyped => steal_accepting(seen, ledger, Some(&wrong), None),
        Event::StealAcceptMiscounted => steal_accepting(seen, ledger, Some(&right), Some(miscount)),
        Event::StealAcceptTyped => steal_accepting(seen, ledger, Some(&right), Some(&count)),
        Event::Observe => observe(seen),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Holding {
    Released,
    Mine,
    MineUnrecorded,
    OtherFresh,
    OtherStale,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Status {
    pub holding: Holding,
    pub lost: bool,
    pub fenced: bool,
    pub extends: bool,
    pub at_anchor: bool,
}

impl Status {
    #[must_use]
    pub fn of(seen: &Seen, ledger: &[u8]) -> Self {
        let holding = if !seen.held() {
            Holding::Released
        } else if seen.held_by_other() {
            if seen.stale() {
                Holding::OtherStale
            } else {
                Holding::OtherFresh
            }
        } else if seen.written_epoch() == Some(seen.lease.epoch) {
            Holding::Mine
        } else {
            Holding::MineUnrecorded
        };
        let anchor = seen.lease.anchor_or_unanchored();
        Self {
            holding,
            lost: seen.lost(),
            fenced: seen.fenced.is_some(),
            extends: anchor.extends(ledger),
            at_anchor: Anchor::of(ledger) == anchor,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum When {
    Always,
    Lost,
    Fenced,
    NotExtending,
    LostNotExtending,
    AtAnchor,
}

impl When {
    #[must_use]
    pub fn holds(self, status: Status) -> bool {
        match self {
            When::Always => true,
            When::Lost => status.lost,
            When::Fenced => status.fenced,
            When::NotExtending => !status.extends,
            When::LostNotExtending => status.lost && !status.extends,
            When::AtAnchor => status.at_anchor,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum To {
    Same,
    Mine,
    Released,
    Fenced,
}

impl To {
    #[must_use]
    pub fn admits(self, before: Status, after: Status) -> bool {
        match self {
            To::Same => before == after,
            To::Mine => {
                after.holding == Holding::Mine
                    && !after.lost
                    && !after.fenced
                    && (after.extends || !before.extends)
            }
            To::Released => after.holding == Holding::Released && !after.lost && !after.fenced,
            To::Fenced => {
                after.fenced && after.holding == before.holding && after.lost == before.lost
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Row {
    pub from: &'static [Holding],
    pub event: Event,
    pub when: When,
    pub kind: Kind,
    pub to: To,
}

const ALL: &[Holding] = &[
    Holding::Released,
    Holding::Mine,
    Holding::MineUnrecorded,
    Holding::OtherFresh,
    Holding::OtherStale,
];
const OTHER: &[Holding] = &[Holding::OtherFresh, Holding::OtherStale];
const NOT_OTHER: &[Holding] = &[Holding::Released, Holding::Mine, Holding::MineUnrecorded];
const NOT_MINE: &[Holding] = &[
    Holding::Released,
    Holding::MineUnrecorded,
    Holding::OtherFresh,
    Holding::OtherStale,
];
const MINE: &[Holding] = &[Holding::Mine];
const RELEASED: &[Holding] = &[Holding::Released];
const FRESH: &[Holding] = &[Holding::OtherFresh];
const STALE: &[Holding] = &[Holding::OtherStale];

const fn row(from: &'static [Holding], event: Event, when: When, kind: Kind, to: To) -> Row {
    Row {
        from,
        event,
        when,
        kind,
        to,
    }
}

pub const TABLE: &[Row] = &[
    row(OTHER, Event::Take, When::Lost, Kind::Fence, To::Fenced),
    row(
        NOT_OTHER,
        Event::Take,
        When::LostNotExtending,
        Kind::Fence,
        To::Fenced,
    ),
    row(FRESH, Event::Take, When::Always, Kind::Retry, To::Same),
    row(STALE, Event::Take, When::Always, Kind::Refuse, To::Same),
    row(
        NOT_OTHER,
        Event::Take,
        When::NotExtending,
        Kind::Refuse,
        To::Same,
    ),
    row(NOT_OTHER, Event::Take, When::Always, Kind::Write, To::Mine),
    row(
        ALL,
        Event::StealUnasked,
        When::LostNotExtending,
        Kind::Fence,
        To::Fenced,
    ),
    row(
        ALL,
        Event::StealUnasked,
        When::NotExtending,
        Kind::Refuse,
        To::Same,
    ),
    row(
        OTHER,
        Event::StealUnasked,
        When::Lost,
        Kind::FenceAndAsk,
        To::Fenced,
    ),
    row(
        OTHER,
        Event::StealUnasked,
        When::Always,
        Kind::Ask,
        To::Same,
    ),
    row(
        NOT_OTHER,
        Event::StealUnasked,
        When::Always,
        Kind::Write,
        To::Mine,
    ),
    row(
        ALL,
        Event::StealTyped,
        When::LostNotExtending,
        Kind::Fence,
        To::Fenced,
    ),
    row(
        ALL,
        Event::StealTyped,
        When::NotExtending,
        Kind::Refuse,
        To::Same,
    ),
    row(ALL, Event::StealTyped, When::Always, Kind::Write, To::Mine),
    row(
        ALL,
        Event::StealMistyped,
        When::LostNotExtending,
        Kind::Fence,
        To::Fenced,
    ),
    row(
        ALL,
        Event::StealMistyped,
        When::NotExtending,
        Kind::Refuse,
        To::Same,
    ),
    row(
        OTHER,
        Event::StealMistyped,
        When::Lost,
        Kind::Fence,
        To::Fenced,
    ),
    row(
        OTHER,
        Event::StealMistyped,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(
        NOT_OTHER,
        Event::StealMistyped,
        When::Always,
        Kind::Write,
        To::Mine,
    ),
    row(ALL, Event::Renew, When::Lost, Kind::Fence, To::Fenced),
    row(ALL, Event::Renew, When::Fenced, Kind::Refuse, To::Same),
    row(NOT_MINE, Event::Renew, When::Always, Kind::Refuse, To::Same),
    row(MINE, Event::Renew, When::Always, Kind::Write, To::Mine),
    row(ALL, Event::Release, When::Lost, Kind::Fence, To::Fenced),
    row(
        RELEASED,
        Event::Release,
        When::Always,
        Kind::Nothing,
        To::Same,
    ),
    row(ALL, Event::Release, When::Fenced, Kind::Refuse, To::Same),
    row(
        NOT_MINE,
        Event::Release,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(
        MINE,
        Event::Release,
        When::Always,
        Kind::Write,
        To::Released,
    ),
    row(
        ALL,
        Event::ReleaseAnchored,
        When::Lost,
        Kind::Fence,
        To::Fenced,
    ),
    row(
        RELEASED,
        Event::ReleaseAnchored,
        When::Always,
        Kind::Nothing,
        To::Same,
    ),
    row(
        ALL,
        Event::ReleaseAnchored,
        When::Fenced,
        Kind::Refuse,
        To::Same,
    ),
    row(
        NOT_MINE,
        Event::ReleaseAnchored,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(
        MINE,
        Event::ReleaseAnchored,
        When::NotExtending,
        Kind::Refuse,
        To::Same,
    ),
    row(
        MINE,
        Event::ReleaseAnchored,
        When::Always,
        Kind::Write,
        To::Released,
    ),
    row(ALL, Event::Anchor, When::Lost, Kind::Fence, To::Fenced),
    row(ALL, Event::Anchor, When::Fenced, Kind::Refuse, To::Same),
    row(
        NOT_MINE,
        Event::Anchor,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(MINE, Event::Anchor, When::AtAnchor, Kind::Nothing, To::Same),
    row(
        MINE,
        Event::Anchor,
        When::NotExtending,
        Kind::Refuse,
        To::Same,
    ),
    row(MINE, Event::Anchor, When::Always, Kind::Write, To::Mine),
    row(
        OTHER,
        Event::AcceptRight,
        When::Lost,
        Kind::Fence,
        To::Fenced,
    ),
    row(
        FRESH,
        Event::AcceptRight,
        When::Always,
        Kind::Retry,
        To::Same,
    ),
    row(
        STALE,
        Event::AcceptRight,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(
        NOT_OTHER,
        Event::AcceptRight,
        When::Always,
        Kind::Write,
        To::Mine,
    ),
    row(ALL, Event::AcceptWrong, When::Lost, Kind::Fence, To::Fenced),
    row(
        FRESH,
        Event::AcceptWrong,
        When::Always,
        Kind::Retry,
        To::Same,
    ),
    row(
        STALE,
        Event::AcceptWrong,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(
        NOT_OTHER,
        Event::AcceptWrong,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(
        ALL,
        Event::StealAcceptUnasked,
        When::Lost,
        Kind::FenceAndAsk,
        To::Fenced,
    ),
    row(
        ALL,
        Event::StealAcceptUnasked,
        When::Always,
        Kind::Ask,
        To::Same,
    ),
    row(
        ALL,
        Event::StealAcceptHolder,
        When::Lost,
        Kind::FenceAndAsk,
        To::Fenced,
    ),
    row(
        ALL,
        Event::StealAcceptHolder,
        When::Always,
        Kind::Ask,
        To::Same,
    ),
    row(
        OTHER,
        Event::StealAcceptMistyped,
        When::Lost,
        Kind::Fence,
        To::Fenced,
    ),
    row(
        OTHER,
        Event::StealAcceptMistyped,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(
        NOT_OTHER,
        Event::StealAcceptMistyped,
        When::Lost,
        Kind::FenceAndAsk,
        To::Fenced,
    ),
    row(
        NOT_OTHER,
        Event::StealAcceptMistyped,
        When::Always,
        Kind::Ask,
        To::Same,
    ),
    row(
        ALL,
        Event::StealAcceptMiscounted,
        When::Lost,
        Kind::Fence,
        To::Fenced,
    ),
    row(
        ALL,
        Event::StealAcceptMiscounted,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(
        ALL,
        Event::StealAcceptTyped,
        When::Always,
        Kind::Write,
        To::Mine,
    ),
    row(ALL, Event::Observe, When::Lost, Kind::Fence, To::Fenced),
    row(ALL, Event::Observe, When::Fenced, Kind::Refuse, To::Same),
    row(
        NOT_MINE,
        Event::Observe,
        When::Always,
        Kind::Refuse,
        To::Same,
    ),
    row(MINE, Event::Observe, When::Always, Kind::Nothing, To::Same),
];

#[must_use]
pub fn table_row(status: Status, event: Event) -> Option<(usize, &'static Row)> {
    TABLE.iter().enumerate().find(|(_, row)| {
        row.event == event && row.from.contains(&status.holding) && row.when.holds(status)
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Role {
    Worker,
    Coordinator,
    Assistant,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Act {
    Push,
    Gh,
    TeamWrite,
    AssistantWrite,
    Post,
    Answer,
    Wait,
    Archive,
    CiWait,
}

impl Act {
    #[must_use]
    pub fn row(self) -> &'static str {
        match self {
            Act::Push => "push",
            Act::Gh => "gh",
            Act::TeamWrite => "team-write",
            Act::AssistantWrite => "assistant-write",
            Act::Post => "post",
            Act::Answer => "answer",
            Act::Wait => "wait",
            Act::Archive => "archive",
            Act::CiWait => "ci-wait",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Call<'a> {
    DoorPost,
    Bash(&'a [Act]),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Check {
    Lease,
    Fence,
    Offline,
}

impl Check {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Check::Lease => "lease",
            Check::Fence => "fence",
            Check::Offline => "offline",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Unread {
    Homeless(String),
    NoName,
    ProbeAbsent(PathBuf),
    ProbeUnreadable(PathBuf),
    ProbeStale { path: PathBuf, checked: String },
    ProbeAhead { path: PathBuf, checked: String },
    Unreachable { checked: String },
    LeaseUnreadable { tip: String },
    RecordUnreadable(PathBuf),
}

impl Unread {
    #[must_use]
    pub fn blocked(&self) -> bool {
        match self {
            Unread::Homeless(..)
            | Unread::NoName
            | Unread::ProbeAbsent(..)
            | Unread::ProbeUnreadable(..)
            | Unread::ProbeStale { .. }
            | Unread::ProbeAhead { .. }
            | Unread::RecordUnreadable(..) => true,
            Unread::Unreachable { .. } | Unread::LeaseUnreadable { .. } => false,
        }
    }

    fn remedy(&self) -> Option<&'static str> {
        match self {
            Unread::Homeless(..) => Some("Fix the team home, then try again."),
            Unread::NoName => {
                Some("Name this machine in ~/.config/agent-team/machine, then try again.")
            }
            Unread::ProbeAbsent(..)
            | Unread::ProbeUnreadable(..)
            | Unread::ProbeStale { .. }
            | Unread::ProbeAhead { .. }
            | Unread::LeaseUnreadable { .. } => Some(
                "Run `team lease status`, which reads origin's lease again and says what is wrong, then try again.",
            ),
            Unread::RecordUnreadable(..) => {
                Some("`team lease take` on the holder writes it again, with Daniel's yes.")
            }
            Unread::Unreachable { .. } => None,
        }
    }

    fn reason(&self, machine: &str) -> Reason {
        match self {
            Unread::Homeless(homeless) => Reason::from(GuardReason::GuardHomeless {
                machine: machine.to_owned(),
                homeless: homeless.clone(),
            }),
            Unread::NoName
            | Unread::ProbeAbsent(..)
            | Unread::ProbeUnreadable(..)
            | Unread::ProbeStale { .. }
            | Unread::ProbeAhead { .. }
            | Unread::Unreachable { .. }
            | Unread::LeaseUnreadable { .. }
            | Unread::RecordUnreadable(..) => Reason::from(GuardReason::GuardLeaseUnread {
                machine: machine.to_owned(),
                cause: self.to_string(),
                blocked: self.blocked(),
            }),
        }
    }
}

impl fmt::Display for Unread {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Unread::Homeless(homeless) => formatter.write_str(homeless),
            Unread::NoName => formatter.write_str("this machine has no team name"),
            Unread::ProbeAbsent(path) => write!(
                formatter,
                "this machine's lease probe {} is missing",
                path.display()
            ),
            Unread::ProbeUnreadable(path) => write!(
                formatter,
                "this machine's lease probe {} could not be read",
                path.display()
            ),
            Unread::ProbeStale { path, checked } => write!(
                formatter,
                "this machine's lease probe {} was last written at {checked}, over {PROBE_FRESH_SECONDS} seconds ago, so teamd's lease watch is not running",
                path.display()
            ),
            Unread::ProbeAhead { path, checked } => write!(
                formatter,
                "this machine's lease probe {} was last written at {checked}, ahead of this machine's clock, so teamd's lease watch has not written it since the clock went back",
                path.display()
            ),
            Unread::Unreachable { checked } => write!(
                formatter,
                "origin did not answer its probe at {checked}, which is asked again at most once a minute"
            ),
            Unread::LeaseUnreadable { tip } => write!(
                formatter,
                "origin's lease commit {} holds no lease.json it can read",
                short(tip)
            ),
            Unread::RecordUnreadable(path) => write!(
                formatter,
                "this machine's lease record {} could not be read",
                path.display()
            ),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FenceInput<'a> {
    pub machine: Option<&'a str>,
    pub homeless: Option<&'a str>,
    pub state_dir: &'a Path,
    pub fenced: Option<&'a Fenced>,
    pub offline: Option<&'a Offline>,
    pub record: &'a Reading<LocalLease>,
    pub probe: &'a Reading<Probe>,
    pub now: Time,
    pub utc_offset: i64,
}

impl FenceInput<'_> {
    fn name(&self) -> &str {
        self.machine.unwrap_or(NO_NAME)
    }

    #[must_use]
    pub fn lease_refusal(&self, does: &str) -> Option<Reason> {
        if let Some(fenced) = self.fenced {
            return Some(Reason::from(LeaseReason::LeaseRefusalFenced {
                machine: self.name().to_owned(),
                why: fence_reason(fenced),
                does: does.to_owned(),
            }));
        }
        match self.lease_block(does) {
            Err(Block::Refuse(reason)) => Some(reason),
            Err(Block::Unread(unread)) => unread.remedy().map(|remedy| {
                Reason::from(LeaseReason::LeaseRefusalUnread {
                    machine: self.name().to_owned(),
                    cause: unread.to_string(),
                    does: does.to_owned(),
                    remedy: remedy.to_owned(),
                })
            }),
            Ok(()) => None,
        }
    }

    fn lease_block(&self, does: &str) -> Result<(), Block> {
        let machine = self.name();
        if let Some(homeless) = self.homeless {
            return Err(Block::Unread(Unread::Homeless(homeless.to_owned())));
        }
        if let Some(fenced) = self.fenced {
            return Err(Block::Refuse(Reason::from(
                LeaseReason::LeaseRefusalFenced {
                    machine: machine.to_owned(),
                    why: fence_reason(fenced),
                    does: does.to_owned(),
                },
            )));
        }
        let Some(machine) = self.machine else {
            return Err(Block::Unread(Unread::NoName));
        };
        let lease = self.probed()?;
        let Some(lease) = lease else {
            return Ok(());
        };
        let record = self.record.read();
        let record_mine = record.is_some_and(|record| record.holder.as_deref() == Some(machine));
        let lost = lease.holder.as_deref() != Some(machine)
            || (record_mine && record.is_some_and(|record| lease.epoch > record.epoch));
        if lost {
            return Err(Block::Refuse(Reason::from(LeaseReason::LeaseRefusalLost {
                machine: machine.to_owned(),
                holder: lease.holder.clone().unwrap_or_else(|| "null".to_owned()),
                state: lease.state.word().to_owned(),
                epoch: lease.epoch,
                does: does.to_owned(),
            })));
        }
        if *self.record == Reading::Unreadable {
            return Err(Block::Unread(Unread::RecordUnreadable(
                self.state_dir.join(RECORD),
            )));
        }
        Ok(())
    }

    fn probed(&self) -> Result<Option<&Lease>, Block> {
        let path = self.state_dir.join(PROBE);
        let probe = match self.probe {
            Reading::Absent => return Err(Block::Unread(Unread::ProbeAbsent(path))),
            Reading::Unreadable => return Err(Block::Unread(Unread::ProbeUnreadable(path))),
            Reading::Read(probe) => probe,
        };
        let Some(checked) = Time::parse(&probe.checked_at) else {
            return Err(Block::Unread(Unread::ProbeUnreadable(path)));
        };
        if checked.ahead_of(self.now) {
            return Err(Block::Unread(Unread::ProbeAhead {
                path,
                checked: probe.checked_at.clone(),
            }));
        }
        if self.now.seconds() - checked.seconds() > PROBE_FRESH_SECONDS {
            return Err(Block::Unread(Unread::ProbeStale {
                path,
                checked: probe.checked_at.clone(),
            }));
        }
        if !probe.reachable {
            return Err(Block::Unread(Unread::Unreachable {
                checked: probe.checked_at.clone(),
            }));
        }
        let tip = probe.tip.as_deref().unwrap_or_default();
        if tip.is_empty() {
            return Ok(None);
        }
        if self
            .record
            .read()
            .is_some_and(|record| record.commit == tip)
        {
            return Ok(None);
        }
        match &probe.lease {
            Some(lease) => Ok(Some(lease)),
            None => Err(Block::Unread(Unread::LeaseUnreadable {
                tip: tip.to_owned(),
            })),
        }
    }

    fn offline_hold(&self, assistant: bool) -> Option<Reason> {
        let since = &self.offline?.since;
        let clock =
            Time::parse(since).map_or_else(|| since.clone(), |since| since.clock(self.utc_offset));
        Some(Reason::from(GuardReason::OfflineHold { clock, assistant }))
    }
}

enum Block {
    Refuse(Reason),
    Unread(Unread),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Verdict {
    Pass,
    Refuse {
        at: String,
        reason: Error,
    },
    CannotDecide {
        at: Check,
        cause: Unread,
        reason: Error,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Judged {
    pub checks: Vec<Check>,
    pub verdict: Verdict,
}

pub const POSTS: &str = "posts nothing to Discord; the coordinator on the holder answers there.";
pub const ASSISTANT_POSTS: &str =
    "posts nothing to Discord; the assistant on the holder answers #assistant.";
pub const ANSWERS: &str = "logs no answer; the coordinator on the holder takes Daniel's answers.";
pub const WORDS: &str = "logs no word of Daniel's; the coordinator on the holder logs them.";
pub const WAITS: &str =
    "waits on no interview; stop, since the coordinator on the holder takes the task on.";
pub const ARCHIVES: &str = "archives no thread; the coordinator on the holder does.";
pub const OWES: &str = "keeps no owe; the coordinator and the assistant on the holder keep them.";
pub const MEMORIES: &str = "files, drops or tickets no memory; the coordinator on the holder does.";
pub const FINDINGS: &str =
    "records and triages no finding; the coordinator on the holder keeps them.";
pub const QUEUE: &str = "keeps no queue; the coordinator on the holder keeps it.";
pub const COORDINATOR_PUSHES: &str =
    "pushes, merges, opens and closes nothing; the coordinator on the holder does.";
pub const ASSISTANT_PUSHES: &str = "pushes, hands off and keeps no list; another machine runs the team now, and the assistant there takes Daniel's messages.";
pub const FENCED_PUSHES: &str = "pushes nothing; commit locally and stop.";

struct Judging<'a, 'b> {
    input: &'b FenceInput<'a>,
    checks: Vec<Check>,
}

impl Judging<'_, '_> {
    fn check(&mut self, check: Check) {
        if !self.checks.contains(&check) {
            self.checks.push(check);
        }
    }

    fn lease(&mut self, row: &str, does: &str) -> Result<(), Box<Verdict>> {
        self.check(Check::Lease);
        let machine = self.input.name().to_owned();
        self.input.lease_block(does).map_err(|block| {
            Box::new(match block {
                Block::Refuse(reason) => Verdict::Refuse {
                    at: format!("lease:{row}"),
                    reason: Error::from(reason),
                },
                Block::Unread(cause) => Verdict::CannotDecide {
                    at: Check::Lease,
                    reason: Error::from(cause.reason(&machine)),
                    cause,
                },
            })
        })
    }

    fn offline(
        &mut self,
        acts: &[Act],
        order: &[Act],
        assistant: bool,
    ) -> Result<(), Box<Verdict>> {
        self.check(Check::Offline);
        let Some(reason) = self.input.offline_hold(assistant) else {
            return Ok(());
        };
        let row = order
            .iter()
            .find(|act| acts.contains(act))
            .map_or("", |act| act.row());
        Err(Box::new(Verdict::Refuse {
            at: format!("offline:{row}"),
            reason: Error::from(reason),
        }))
    }

    fn bash(&mut self, role: Role, acts: &[Act]) -> Result<(), Box<Verdict>> {
        let runs = |act: Act| acts.contains(&act);
        let posts = match role {
            Role::Assistant => ASSISTANT_POSTS,
            Role::Worker | Role::Coordinator => POSTS,
        };
        for (act, does) in [
            (Act::Post, posts),
            (Act::Answer, ANSWERS),
            (Act::Wait, WAITS),
            (Act::Archive, ARCHIVES),
        ] {
            if runs(act) {
                self.lease(act.row(), does)?;
            }
        }
        match role {
            Role::Coordinator => {
                if runs(Act::Push) || runs(Act::TeamWrite) {
                    self.lease("push", COORDINATOR_PUSHES)?;
                }
            }
            Role::Assistant => {
                if runs(Act::Push) || runs(Act::AssistantWrite) {
                    self.lease("push", ASSISTANT_PUSHES)?;
                }
                if runs(Act::Push) || runs(Act::Gh) {
                    self.offline(acts, &[Act::Push, Act::Gh], true)?;
                }
            }
            Role::Worker => {
                if runs(Act::Push) || runs(Act::Gh) || runs(Act::CiWait) || runs(Act::Wait) {
                    self.worker_push(acts)?;
                }
            }
        }
        Ok(())
    }

    fn worker_push(&mut self, acts: &[Act]) -> Result<(), Box<Verdict>> {
        self.check(Check::Fence);
        let Some(fenced) = self.input.fenced else {
            return self.offline(acts, &[Act::Push, Act::Gh, Act::CiWait, Act::Wait], false);
        };
        if acts.contains(&Act::Push) {
            return Err(Box::new(Verdict::Refuse {
                at: "fence:push".to_owned(),
                reason: Error::from(LeaseReason::LeaseRefusalFenced {
                    machine: self.input.name().to_owned(),
                    why: fence_reason(fenced),
                    does: FENCED_PUSHES.to_owned(),
                }),
            }));
        }
        Ok(())
    }
}

#[must_use]
pub fn fence_verdict(input: &FenceInput<'_>, role: Role, call: Call<'_>) -> Judged {
    let mut judging = Judging {
        input,
        checks: Vec::new(),
    };
    let decided = match call {
        Call::DoorPost => {
            let posts = match role {
                Role::Assistant => ASSISTANT_POSTS,
                Role::Worker | Role::Coordinator => POSTS,
            };
            judging.lease("post", posts)
        }
        Call::Bash(acts) => judging.bash(role, acts),
    };
    Judged {
        checks: judging.checks,
        verdict: decided.err().map_or(Verdict::Pass, |verdict| *verdict),
    }
}
