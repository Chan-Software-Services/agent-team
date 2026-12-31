use std::borrow::Cow;
use std::fmt;
use std::str::FromStr;
use std::time::{SystemTime, UNIX_EPOCH};

use schemars::{JsonSchema, Schema, SchemaGenerator};
use serde::de;
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::Value;

use crate::chain::sha256_hex;
use crate::error::{Error, IdReason};
use crate::event::{
    Answered, ArchitectureSchedule, Asked, Blocked, Held, MergeApproved, MergeDefaultRestored,
    MergeDelegated, Paused, PlanApproved, ProposalApproved, Resumed, RetroSchedule, Waiting,
};

pub(crate) fn digits(text: &str) -> bool {
    !text.is_empty() && text.bytes().all(|byte| byte.is_ascii_digit())
}

fn ordinal(text: &str) -> bool {
    digits(text) && !text.starts_with('0')
}

fn prefixed_ordinal(text: &str, prefix: char) -> bool {
    text.strip_prefix(prefix).is_some_and(ordinal)
}

macro_rules! string_id {
    ($name:ident, $valid:expr, $reason:expr) => {
        #[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
        #[serde(try_from = "String", into = "String")]
        pub struct $name(String);

        impl $name {
            pub fn new(text: impl Into<String>) -> Result<Self, Error> {
                let text = text.into();
                let valid: fn(&str) -> bool = $valid;
                if valid(&text) {
                    Ok(Self(text))
                } else {
                    let reason: fn(String) -> IdReason = $reason;
                    Err(Error::from(reason(text)))
                }
            }

            #[must_use]
            pub fn as_str(&self) -> &str {
                &self.0
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str(&self.0)
            }
        }

        impl FromStr for $name {
            type Err = Error;

            fn from_str(text: &str) -> Result<Self, Error> {
                Self::new(text)
            }
        }

        impl TryFrom<String> for $name {
            type Error = Error;

            fn try_from(text: String) -> Result<Self, Error> {
                Self::new(text)
            }
        }

        impl From<$name> for String {
            fn from(id: $name) -> String {
                id.0
            }
        }
    };
}

pub const TEAM_TASK: &str = "team";

string_id!(
    TaskId,
    |text| text == TEAM_TASK || prefixed_ordinal(text, 'T'),
    IdReason::InvalidTaskId
);

impl TaskId {
    #[must_use]
    pub fn team() -> TaskId {
        TaskId(TEAM_TASK.to_owned())
    }

    #[must_use]
    pub fn is_team(&self) -> bool {
        self.0 == TEAM_TASK
    }
}

string_id!(
    TicketNumber,
    |text| text.len() == 2 && digits(text),
    IdReason::InvalidTicketNumber
);

string_id!(AskId, ask_id, IdReason::InvalidAskId);

const LEGACY_ASK_ID: &str = "-";

fn ask_id(text: &str) -> bool {
    let mut bytes = text.bytes();
    text == LEGACY_ASK_ID
        || bytes
            .next()
            .is_some_and(|first| first.is_ascii_alphanumeric())
            && bytes.all(|byte| byte.is_ascii_alphanumeric() || b"._-".contains(&byte))
}

impl AskId {
    #[must_use]
    pub fn is_legacy(&self) -> bool {
        self.0 == LEGACY_ASK_ID
    }
}

string_id!(
    ParkId,
    |text| {
        PARK_KINDS.iter().any(|kind| {
            text.strip_prefix(kind)
                .and_then(|rest| rest.strip_prefix('-'))
                .is_some_and(ordinal)
        })
    },
    IdReason::InvalidParkId
);

string_id!(
    HandoffId,
    |text| prefixed_ordinal(text, 'H'),
    IdReason::InvalidHandoffId
);

string_id!(
    Ts,
    |text| crate::time::utc(text).is_some(),
    IdReason::InvalidTs
);

impl Ts {
    #[must_use]
    pub fn at(time: SystemTime) -> Ts {
        Ts::at_second(time.duration_since(UNIX_EPOCH).map_or(0, |since| {
            i64::try_from(since.as_secs()).unwrap_or(i64::MAX)
        }))
    }

    #[must_use]
    pub fn at_second(second: i64) -> Ts {
        Ts(crate::time::whole_second(second).to_string())
    }
}

string_id!(ItemId, item_id, IdReason::InvalidItemId);

const GITHUB_PR: &str = "https://github.com/";

fn task_or_team(text: &str) -> bool {
    text == TEAM_TASK || prefixed_ordinal(text, 'T')
}

fn hex6(text: &str) -> bool {
    text.len() == 6
        && text
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn utc_second(text: &str) -> bool {
    Ts::new(text).is_ok()
}

fn source_word(text: &str) -> bool {
    !text.is_empty()
        && text
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
}

fn key_text(text: &str) -> bool {
    !text.is_empty()
        && !text
            .chars()
            .any(|one| one.is_whitespace() || one.is_control())
}

fn pr_url(text: &str) -> bool {
    let Some(path) = text.strip_prefix(GITHUB_PR) else {
        return false;
    };
    let [owner, name, "pull", number] = path.split('/').collect::<Vec<_>>()[..] else {
        return false;
    };
    !owner.is_empty()
        && owner
            .chars()
            .all(|one| one.is_ascii_alphanumeric() || one == '-')
        && !name.is_empty()
        && !matches!(name, "." | "..")
        && name
            .chars()
            .all(|one| one.is_ascii_alphanumeric() || matches!(one, '.' | '_' | '-'))
        && ordinal(number)
}

fn derived_id(text: &str) -> bool {
    if let Some(url) = text.strip_prefix("request/pr/") {
        return pr_url(url);
    }
    match text.split('/').collect::<Vec<_>>()[..] {
        ["request", "interview" | "topic", task, conversation] => {
            prefixed_ordinal(task, 'T') && digits(conversation)
        }
        ["request", "walk", task, start] => prefixed_ordinal(task, 'T') && utc_second(start),
        _ => false,
    }
}

fn opened_again(text: &str) -> Option<&str> {
    let (base, at) = text.rsplit_once('/')?;
    (utc_second(at) && derived_id(base)).then_some(base)
}

fn item_id(text: &str) -> bool {
    if derived_id(text) || opened_again(text).is_some() {
        return true;
    }
    if text.starts_with("request/pr/") {
        return false;
    }
    if let Some(notice) = text.strip_prefix("notice/") {
        return match notice.split_once('/') {
            Some((source, key)) => source_word(source) && key_text(key),
            None => source_word(notice),
        };
    }
    if let Some(todo) = text.strip_prefix("todo/") {
        return todo_id(todo);
    }
    let Some(request) = text.strip_prefix("request/") else {
        return false;
    };
    match request.split('/').collect::<Vec<_>>()[..] {
        ["interview" | "topic" | "walk", ..] => false,
        [task, key] => task_or_team(task) && hex6(key),
        [task, ask, asked] => prefixed_ordinal(task, 'T') && !ask.is_empty() && utc_second(asked),
        _ => false,
    }
}

fn todo_id(text: &str) -> bool {
    let Some((time, key)) = text.split_once('-') else {
        return false;
    };
    let Some((date, clock)) = time.split_once('T') else {
        return false;
    };
    let Some(clock) = clock.strip_suffix('Z') else {
        return false;
    };
    let digits = |part: &str, len: usize| {
        part.len() == len && part.bytes().all(|byte| byte.is_ascii_digit())
    };
    let part = |text: &str, from: usize, to: usize| text.get(from..to).map(str::to_owned);
    if !digits(date, 8) || !digits(clock, 6) || !hex6(key) {
        return false;
    }
    match (
        part(date, 0, 4),
        part(date, 4, 6),
        part(date, 6, 8),
        part(clock, 0, 2),
        part(clock, 2, 4),
        part(clock, 4, 6),
    ) {
        (Some(year), Some(month), Some(day), Some(hour), Some(minute), Some(second)) => {
            utc_second(&format!("{year}-{month}-{day}T{hour}:{minute}:{second}Z"))
        }
        _ => false,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ItemKind {
    Request,
    Notice,
    Todo,
}

impl ItemKind {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            ItemKind::Request => "request",
            ItemKind::Notice => "notice",
            ItemKind::Todo => "todo",
        }
    }
}

impl ItemId {
    pub fn ask(task: &TaskId, ask: &str, asked: &Ts) -> Result<ItemId, Error> {
        ItemId::new(format!("request/{task}/{ask}/{asked}"))
    }

    pub fn again(&self, at: &Ts) -> Result<ItemId, Error> {
        let text = format!("{}/{at}", self.0);
        if derived_id(&self.0) {
            ItemId::new(text)
        } else {
            Err(Error::from(IdReason::InvalidItemId(text)))
        }
    }

    #[must_use]
    pub fn base(&self) -> ItemId {
        opened_again(&self.0).map_or_else(|| self.clone(), |base| ItemId(base.to_owned()))
    }

    #[must_use]
    pub fn kind(&self) -> ItemKind {
        if self.0.starts_with("notice/") {
            ItemKind::Notice
        } else if self.0.starts_with("todo/") {
            ItemKind::Todo
        } else {
            ItemKind::Request
        }
    }
}

string_id!(WordId, word_id, IdReason::InvalidWordId);

pub const WORD_KINDS: &[&str] = &[
    Answered::KIND,
    MergeApproved::KIND,
    PlanApproved::KIND,
    MergeDefaultRestored::KIND,
    MergeDelegated::KIND,
    Resumed::KIND,
    RetroSchedule::KIND,
    ArchitectureSchedule::KIND,
    ProposalApproved::KIND,
];

fn word_id(text: &str) -> bool {
    match text.split('/').collect::<Vec<_>>()[..] {
        [kind, task, message] => {
            WORD_KINDS.contains(&kind) && task_or_team(task) && digits(message)
        }
        _ => false,
    }
}

impl WordId {
    pub fn of(kind: &str, task: &TaskId, message: &DoorRef) -> Result<WordId, Error> {
        WordId::new(format!("{kind}/{task}/{}", message.id()))
    }

    #[must_use]
    pub fn kind(&self) -> &str {
        self.0.split('/').next().unwrap_or_default()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ActKey(String);

impl ActKey {
    #[must_use]
    pub fn word(word: &WordId, line: &Value) -> ActKey {
        let mut line = line.clone();
        if let Value::Object(fields) = &mut line {
            fields.remove("ts");
        }
        let digest = sha256_hex(sorted(&line).to_string().as_bytes());
        ActKey(format!("{word}/{digest:.12}"))
    }

    #[must_use]
    pub fn answer(task: &TaskId, ask: &AskId, message: &DoorRef) -> ActKey {
        ActKey(format!("answered/{task}/{}/{ask}", message.id()))
    }

    #[must_use]
    pub fn day(message: &DoorRef, verb: &str, args: &Value) -> ActKey {
        let digest = sha256_hex(sorted(args).to_string().as_bytes());
        ActKey(format!("day/{}/{verb}/{digest:.12}", message.id()))
    }

    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for ActKey {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

fn sorted(value: &Value) -> Value {
    match value {
        Value::Object(fields) => {
            let mut names: Vec<&String> = fields.keys().collect();
            names.sort();
            Value::Object(
                names
                    .into_iter()
                    .map(|name| (name.clone(), sorted(&fields[name])))
                    .collect(),
            )
        }
        Value::Array(items) => Value::Array(items.iter().map(sorted).collect()),
        other @ (Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_)) => {
            other.clone()
        }
    }
}

string_id!(ProposalId, proposal_id, IdReason::InvalidProposalId);

fn proposal_id(text: &str) -> bool {
    text.starts_with(|first: char| first.is_ascii_alphanumeric())
        && text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
        && !text.ends_with(".md")
}

#[must_use]
pub fn slug(text: &str) -> bool {
    text.starts_with(|first: char| first.is_ascii_lowercase() || first.is_ascii_digit())
        && text
            .bytes()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
}

string_id!(FindingId, finding_id, IdReason::InvalidFindingId);

fn finding_id(text: &str) -> bool {
    match text.split('/').collect::<Vec<_>>()[..] {
        [task, review, number] => {
            prefixed_ordinal(task, 'T') && utc_second(review) && ordinal(number)
        }
        _ => false,
    }
}

impl FindingId {
    pub fn of(task: &TaskId, review: &Ts, number: u64) -> Result<FindingId, Error> {
        FindingId::new(format!("{task}/{review}/{number}"))
    }
}

string_id!(BodyHash, body_hash, IdReason::InvalidBodyHash);

fn body_hash(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

impl BodyHash {
    #[must_use]
    pub fn of(body: &[u8]) -> BodyHash {
        BodyHash(sha256_hex(body))
    }
}

string_id!(CallId, call_id, IdReason::InvalidCallId);

fn call_id(text: &str) -> bool {
    text.len() == 32
        && text
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

impl CallId {
    #[must_use]
    pub fn of(bytes: [u8; 16]) -> CallId {
        CallId(bytes.iter().map(|byte| format!("{byte:02x}")).collect())
    }
}

pub const PARK_KINDS: &[&str] = &[
    Held::KIND,
    Blocked::KIND,
    Waiting::KIND,
    Paused::KIND,
    Asked::KIND,
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Adapter {
    DoorDiscord,
    HarnessClaudeCode,
    VcsGithub,
}

impl Adapter {
    pub const ALL: &[Adapter] = &[
        Adapter::DoorDiscord,
        Adapter::HarnessClaudeCode,
        Adapter::VcsGithub,
    ];

    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Adapter::DoorDiscord => "door-discord",
            Adapter::HarnessClaudeCode => "harness-claude-code",
            Adapter::VcsGithub => "vcs-github",
        }
    }

    #[must_use]
    pub fn is_door(self) -> bool {
        match self {
            Adapter::DoorDiscord => true,
            Adapter::HarnessClaudeCode | Adapter::VcsGithub => false,
        }
    }

    fn takes(self, id: &str) -> bool {
        match self {
            Adapter::DoorDiscord => digits(id),
            Adapter::HarnessClaudeCode | Adapter::VcsGithub => !id.is_empty(),
        }
    }
}

impl fmt::Display for Adapter {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.name())
    }
}

impl FromStr for Adapter {
    type Err = Error;

    fn from_str(text: &str) -> Result<Self, Error> {
        Adapter::ALL
            .iter()
            .copied()
            .find(|adapter| adapter.name() == text)
            .ok_or_else(|| Error::from(IdReason::UnknownAdapter(text.to_owned())))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DoorKind {
    Discord,
}

impl DoorKind {
    pub const ALL: &[DoorKind] = &[DoorKind::Discord];

    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            DoorKind::Discord => "discord",
        }
    }

    #[must_use]
    pub fn adapter(self) -> Adapter {
        match self {
            DoorKind::Discord => Adapter::DoorDiscord,
        }
    }
}

impl fmt::Display for DoorKind {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.adapter().fmt(formatter)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(try_from = "ExternalRefWire", into = "ExternalRefWire")]
pub struct ExternalRef {
    adapter: Adapter,
    id: String,
}

#[derive(Serialize, Deserialize)]
struct ExternalRefWire {
    adapter: Adapter,
    id: String,
}

impl ExternalRef {
    pub fn new(adapter: Adapter, id: impl Into<String>) -> Result<Self, Error> {
        let id = id.into();
        if adapter.takes(&id) {
            Ok(Self { adapter, id })
        } else {
            Err(Error::from(IdReason::InvalidExternalId { adapter, id }))
        }
    }

    #[must_use]
    pub fn adapter(&self) -> Adapter {
        self.adapter
    }

    #[must_use]
    pub fn id(&self) -> &str {
        &self.id
    }
}

impl fmt::Display for ExternalRef {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}:{}", self.adapter, self.id)
    }
}

impl TryFrom<ExternalRefWire> for ExternalRef {
    type Error = Error;

    fn try_from(wire: ExternalRefWire) -> Result<Self, Error> {
        Self::new(wire.adapter, wire.id)
    }
}

impl From<ExternalRef> for ExternalRefWire {
    fn from(reference: ExternalRef) -> Self {
        Self {
            adapter: reference.adapter,
            id: reference.id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize)]
#[serde(into = "DoorRefWire")]
pub struct DoorRef(ExternalRef);

#[derive(Serialize, JsonSchema)]
struct DoorRefWire {
    door: &'static str,
    id: String,
}

pub const DOOR_PREFIX: &str = "door-";

impl DoorRef {
    pub fn new(reference: ExternalRef) -> Result<Self, Error> {
        if reference.adapter.is_door() {
            Ok(Self(reference))
        } else {
            Err(Error::from(IdReason::NotADoor(reference.adapter)))
        }
    }

    pub fn discord(id: impl Into<String>) -> Result<Self, Error> {
        Self::new(ExternalRef::new(Adapter::DoorDiscord, id)?)
    }

    pub fn of(door: &str, id: impl Into<String>) -> Result<Self, Error> {
        let adapter: Adapter = format!("{DOOR_PREFIX}{door}").parse()?;
        Self::new(ExternalRef::new(adapter, id)?)
    }

    pub fn read(value: &Value) -> Result<Self, String> {
        let refused = |error: Error| error.to_string();
        match value {
            Value::Object(fields) => match (fields.get("door"), fields.get("id")) {
                (Some(Value::String(door)), Some(Value::String(id))) => {
                    Self::of(door, id.clone()).map_err(refused)
                }
                (Some(_) | None, Some(_) | None) => Err(format!(
                    "a door's reference is {{\"door\": <its door>, \"id\": <its id>}}, not {value}"
                )),
            },
            Value::String(id) => Self::discord(id.clone()).map_err(refused),
            Value::Number(id) => Self::discord(id.to_string()).map_err(refused),
            Value::Null | Value::Bool(_) | Value::Array(_) => Err(format!(
                "a door's reference is {{\"door\": <its door>, \"id\": <its id>}}, not {value}"
            )),
        }
    }

    #[must_use]
    pub fn reference(&self) -> &ExternalRef {
        &self.0
    }

    #[must_use]
    pub fn adapter(&self) -> Adapter {
        self.0.adapter
    }

    #[must_use]
    pub fn door(&self) -> &'static str {
        self.0
            .adapter
            .name()
            .strip_prefix(DOOR_PREFIX)
            .unwrap_or_else(|| self.0.adapter.name())
    }

    #[must_use]
    pub fn id(&self) -> &str {
        &self.0.id
    }
}

impl JsonSchema for DoorRef {
    fn schema_name() -> Cow<'static, str> {
        Cow::Borrowed("DoorRef")
    }

    fn json_schema(generator: &mut SchemaGenerator) -> Schema {
        DoorRefWire::json_schema(generator)
    }
}

impl fmt::Display for DoorRef {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.fmt(formatter)
    }
}

impl<'de> Deserialize<'de> for DoorRef {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = Value::deserialize(deserializer)?;
        Self::read(&value).map_err(de::Error::custom)
    }
}

impl From<DoorRef> for DoorRefWire {
    fn from(reference: DoorRef) -> Self {
        Self {
            door: reference.door(),
            id: reference.0.id,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::{Class, Reason};
    use std::time::Duration;

    fn refused<T: fmt::Debug>(result: Result<T, Error>) -> Reason {
        let error = result.expect_err("a refusal");
        assert_eq!(error.class, Class::Refused);
        error.reason
    }

    #[test]
    fn task_id_takes_t_and_an_ordinal() {
        assert_eq!(TaskId::new("T674").unwrap().as_str(), "T674");
        assert_eq!(TaskId::new("T1").unwrap().to_string(), "T1");
        for bad in ["T0", "T07", "674", "t674", "T", "T6a", ""] {
            assert_eq!(
                refused(TaskId::new(bad)),
                Reason::from(IdReason::InvalidTaskId(bad.to_owned()))
            );
        }
        assert!(!TaskId::new("T674").unwrap().is_team());
    }

    #[test]
    fn task_id_reserves_team_for_the_team_level_lines() {
        assert_eq!(TEAM_TASK, "team");
        let team = TaskId::team();
        assert_eq!(team.as_str(), "team");
        assert!(team.is_team());
        assert_eq!(TaskId::new("team").unwrap(), team);
        assert_eq!(serde_json::to_string(&team).unwrap(), "\"team\"");
        assert_eq!(serde_json::from_str::<TaskId>("\"team\"").unwrap(), team);
        for bad in ["Team", "teams", "team ", "Tteam"] {
            assert_eq!(
                refused(TaskId::new(bad)),
                Reason::from(IdReason::InvalidTaskId(bad.to_owned()))
            );
        }
    }

    #[test]
    fn ticket_number_takes_two_digits() {
        assert_eq!(TicketNumber::new("01").unwrap().as_str(), "01");
        for bad in ["1", "001", "0a", ""] {
            assert_eq!(
                refused(TicketNumber::new(bad)),
                Reason::from(IdReason::InvalidTicketNumber(bad.to_owned()))
            );
        }
    }

    #[test]
    fn ask_id_takes_a_letter_or_digit_then_letters_digits_dots_dashes_and_underscores_or_a_lone_dash()
     {
        for good in ["q1", "T7.plan-2", "a_b", "7", "-"] {
            assert_eq!(AskId::new(good).unwrap().as_str(), good);
        }
        assert!(AskId::new("-").unwrap().is_legacy());
        assert!(!AskId::new("q1").unwrap().is_legacy());
        for bad in ["", "-x", "q 1", "q/1", ".q", "_q", "--", "q\n"] {
            assert_eq!(
                refused(AskId::new(bad)),
                Reason::from(IdReason::InvalidAskId(bad.to_owned()))
            );
        }
    }

    #[test]
    fn park_id_takes_a_park_kind_and_an_ordinal() {
        for good in ["held-1", "blocked-2", "waiting-10", "paused-3", "asked-1"] {
            assert_eq!(ParkId::new(good).unwrap().as_str(), good);
        }
        for bad in ["held-0", "stowed-1", "asked-", "asked1", "held-01", ""] {
            assert_eq!(
                refused(ParkId::new(bad)),
                Reason::from(IdReason::InvalidParkId(bad.to_owned()))
            );
        }
    }

    #[test]
    fn handoff_id_takes_h_and_an_ordinal() {
        assert_eq!(HandoffId::new("H289").unwrap().as_str(), "H289");
        for bad in ["H0", "h289", "T289", "H"] {
            assert_eq!(
                refused(HandoffId::new(bad)),
                Reason::from(IdReason::InvalidHandoffId(bad.to_owned()))
            );
        }
    }

    #[test]
    fn ts_takes_a_utc_second_and_orders_as_time() {
        let early = Ts::new("2026-10-22T01:00:00Z").unwrap();
        let late = Ts::new("2026-12-01T00:00:00Z").unwrap();
        assert!(early < late);
        assert_eq!(
            Ts::new("2028-02-29T00:00:00Z").unwrap().as_str(),
            "2028-02-29T00:00:00Z"
        );
        for bad in [
            "2026-10-22T01:00:00",
            "2026-10-22 01:00:00Z",
            "2026-10-22T01:00:00.5Z",
            "2026-10-22T01:00:00+00:00",
            "26-10-22T01:00:00Z",
            "2026-13-01T00:00:00Z",
            "2026-10-00T00:00:00Z",
            "2026-02-31T00:00:00Z",
            "2026-02-29T00:00:00Z",
            "2026-10-22T24:00:00Z",
            "2026-10-22T01:60:00Z",
            "2026-10-22T01:00:60Z",
            "-000001-01-01T00:00:00Z",
        ] {
            assert_eq!(
                refused(Ts::new(bad)),
                Reason::from(IdReason::InvalidTs(bad.to_owned()))
            );
        }
    }

    #[test]
    fn ts_at_writes_the_utc_second_of_a_time() {
        let at = |seconds| Ts::at(UNIX_EPOCH + Duration::from_secs(seconds)).to_string();
        assert_eq!(at(0), "1970-01-01T00:00:00Z");
        assert_eq!(at(951_782_400), "2000-02-29T00:00:00Z");
        assert_eq!(at(1_796_247_180), "2026-12-02T21:33:00Z");
        assert_eq!(at(4_107_542_399), "2100-02-28T23:59:59Z");
        assert_eq!(
            Ts::at(UNIX_EPOCH - Duration::from_secs(1)).to_string(),
            "1970-01-01T00:00:00Z"
        );
    }

    #[test]
    fn adapter_reads_and_writes_its_name() {
        for adapter in Adapter::ALL {
            assert_eq!(adapter.name().parse::<Adapter>().unwrap(), *adapter);
            assert_eq!(
                serde_json::to_string(adapter).unwrap(),
                format!("\"{}\"", adapter.name())
            );
        }
        assert_eq!(
            refused("door-slack".parse::<Adapter>()),
            Reason::from(IdReason::UnknownAdapter("door-slack".to_owned()))
        );
    }

    #[test]
    fn external_ref_holds_its_adapter_and_id() {
        let pr =
            ExternalRef::new(Adapter::VcsGithub, "Chan-Software-Services/agent-team#283").unwrap();
        assert_eq!(pr.adapter(), Adapter::VcsGithub);
        assert_eq!(pr.id(), "Chan-Software-Services/agent-team#283");
        let wire = serde_json::to_string(&pr).unwrap();
        assert_eq!(
            wire,
            r#"{"adapter":"vcs-github","id":"Chan-Software-Services/agent-team#283"}"#
        );
        assert_eq!(serde_json::from_str::<ExternalRef>(&wire).unwrap(), pr);
        assert_eq!(
            refused(ExternalRef::new(Adapter::DoorDiscord, "12a")),
            Reason::from(IdReason::InvalidExternalId {
                adapter: Adapter::DoorDiscord,
                id: "12a".to_owned()
            })
        );
        assert_eq!(
            refused(ExternalRef::new(Adapter::HarnessClaudeCode, "")),
            Reason::from(IdReason::InvalidExternalId {
                adapter: Adapter::HarnessClaudeCode,
                id: String::new()
            })
        );
        assert!(
            serde_json::from_str::<ExternalRef>(r#"{"adapter":"door-discord","id":"x"}"#).is_err()
        );
    }

    #[test]
    fn door_ref_is_a_door_and_its_wire_names_its_door() {
        let id = u64::MAX.to_string();
        let wire = format!(r#"{{"door":"discord","id":"{id}"}}"#);
        let message = DoorRef::discord(id.as_str()).unwrap();
        assert_eq!(message.adapter(), Adapter::DoorDiscord);
        assert_eq!(message.door(), "discord");
        assert_eq!(message.id(), id);
        assert_eq!(serde_json::to_string(&message).unwrap(), wire);
        assert_eq!(DoorRef::of("discord", id.as_str()).unwrap(), message);
        for older in [&wire, &format!("\"{id}\""), &id] {
            assert_eq!(
                serde_json::from_str::<DoorRef>(older).unwrap(),
                message,
                "{older}"
            );
        }
        for bad in [
            "\"not digits\"",
            "12.5",
            "-1",
            "null",
            "true",
            "[\"1\"]",
            r#"{"door":"discord","id":"12a"}"#,
            r#"{"door":"slack","id":"12"}"#,
            r#"{"door":"discord","id":12}"#,
            r#"{"id":"12"}"#,
        ] {
            assert!(serde_json::from_str::<DoorRef>(bad).is_err(), "{bad}");
        }
        assert_eq!(
            refused(DoorRef::of("slack", "12")),
            Reason::from(IdReason::UnknownAdapter("door-slack".to_owned()))
        );
        let session = ExternalRef::new(Adapter::HarnessClaudeCode, "4a0f503f").unwrap();
        assert_eq!(
            refused(DoorRef::new(session)),
            Reason::from(IdReason::NotADoor(Adapter::HarnessClaudeCode))
        );
    }

    #[test]
    fn ids_read_and_write_their_wire_string() {
        assert_eq!(
            serde_json::to_string(&TaskId::new("T9").unwrap()).unwrap(),
            "\"T9\""
        );
        assert_eq!(
            serde_json::from_str::<TaskId>("\"T9\"").unwrap().as_str(),
            "T9"
        );
        assert!(serde_json::from_str::<TaskId>("\"T0\"").is_err());
        assert!(serde_json::from_str::<Ts>("\"yesterday\"").is_err());
        assert_eq!(
            serde_json::from_str::<ParkId>("\"asked-2\"")
                .unwrap()
                .as_str(),
            "asked-2"
        );
    }
}
