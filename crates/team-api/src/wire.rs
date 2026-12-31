use std::borrow::Cow;
use std::collections::BTreeMap;
use std::fmt;
use std::path::{Path, PathBuf};

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::de;
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{Number, Value};
use team_model::chain::sha256_hex;
use team_model::error::{Class, Error, FileAction, PlatformReason, TABLES};
use team_model::ids::Ts;
use team_model::lease::{LeaseView, State};
use team_model::memory::valid_name;
use team_model::session::{SessionActivity, SessionLife};

use crate::door::{
    ConversationArchiveJob, ConversationOpenJob, DoorJobType, DoorWork, EditJob, PostJob,
    ReadSourceJob,
};

pub const API_VERSION: u32 = 1;

const SOCKET_HASH_DIGITS: usize = 12;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct Hello {
    pub api: u32,
    pub team_home: PathBuf,
    pub machine: String,
    pub pid: u32,
    pub started_at: String,
    pub version: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct AppendRequest {
    pub writer: String,
    pub event: serde_json::Value,
    #[serde(default)]
    pub wait_seconds: Option<u64>,
    #[serde(default)]
    pub key: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct AppendAnswer {
    pub push: bool,
    pub inbox: bool,
    pub task: String,
    pub kind: String,
    pub warnings: Vec<String>,
    pub already: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct Status {
    pub serving: bool,
    pub fenced: Option<Fenced>,
    pub ledger: LedgerStatus,
    pub replay: ReplayStatus,
    pub effects: EffectsStatus,
    pub schedule: ScheduleStatus,
    pub started_at: String,
    #[serde(default)]
    pub unextended: Option<Unextended>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct Unextended {
    pub anchor: LeaseAnchor,
    pub ledger: LeaseAnchor,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct Fenced {
    pub since: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LedgerStatus {
    pub lines: u64,
    pub chain_head: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ReplayStatus {
    pub total: u64,
    pub bad: u64,
    pub versions: BTreeMap<String, u64>,
    #[serde(default)]
    pub breaks: u64,
    #[serde(default)]
    pub unreadable: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct EffectsStatus {
    pub standing: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ScheduleStatus {
    pub last_run: Option<String>,
    pub last_exit: Option<i32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum LeaseState {
    Held,
    Released,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LeaseAnchor {
    pub lines: u64,
    pub head: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LeaseStatus {
    pub holder: Option<String>,
    pub epoch: u64,
    pub state: LeaseState,
    pub taken_at: Option<String>,
    pub renewed_at: Option<String>,
    pub ttl_minutes: u64,
    pub stolen_from: Option<String>,
    pub anchor: Option<LeaseAnchor>,
    pub stale: bool,
    pub age_minutes: Option<i64>,
    #[serde(default)]
    pub unchanged_minutes: Option<i64>,
    pub mine: bool,
    pub lost: bool,
    pub fenced: Option<String>,
    pub offline_since: Option<String>,
    pub confirmed: bool,
    #[serde(default)]
    pub fenced_now: Option<String>,
}

impl LeaseStatus {
    #[must_use]
    pub fn of(view: &LeaseView) -> Self {
        let lease = &view.lease;
        LeaseStatus {
            holder: lease.holder.clone(),
            epoch: lease.epoch,
            state: match lease.state {
                State::Held => LeaseState::Held,
                State::Released => LeaseState::Released,
            },
            taken_at: lease.taken_at.clone(),
            renewed_at: lease.renewed_at.clone(),
            ttl_minutes: lease.ttl_minutes,
            stolen_from: lease.stolen_from.clone(),
            anchor: lease.anchor.as_ref().map(|anchor| LeaseAnchor {
                lines: anchor.lines,
                head: anchor.head.clone(),
            }),
            stale: view.stale,
            age_minutes: view.age_minutes,
            unchanged_minutes: view.unchanged_minutes,
            mine: view.mine,
            lost: view.lost,
            fenced: view.fenced.clone(),
            offline_since: view.offline_since.clone(),
            confirmed: view.confirmed,
            fenced_now: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LeaseStatusAnswer {
    pub lease: LeaseStatus,
    pub unconfirmed: Option<ErrorBody>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LeaseCheckAnswer {
    pub line: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct LeaseSteal {
    #[serde(default)]
    pub shown: Option<String>,
    #[serde(default)]
    pub holder: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct LeaseAccept {
    #[serde(default)]
    pub lines: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct LeaseTakeRequest {
    #[serde(default)]
    pub steal: Option<LeaseSteal>,
    #[serde(default)]
    pub accept_ledger: Option<LeaseAccept>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct LeaseReleaseRequest {
    #[serde(default)]
    pub commit: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LeaseAnchorRequest {
    pub commit: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum LeaseOutcome {
    Written,
    Nothing,
    Ask,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LeaseAnswer {
    pub outcome: LeaseOutcome,
    pub text: String,
    #[serde(default)]
    pub holder: Option<String>,
    #[serde(default)]
    pub lines: Option<u64>,
    #[serde(default)]
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum ErrorClass {
    Refused,
    Conflict,
    Unavailable,
    Bug,
}

impl From<Class> for ErrorClass {
    fn from(class: Class) -> Self {
        match class {
            Class::Refused => ErrorClass::Refused,
            Class::Conflict => ErrorClass::Conflict,
            Class::Unavailable => ErrorClass::Unavailable,
            Class::Bug => ErrorClass::Bug,
        }
    }
}

impl From<ErrorClass> for Class {
    fn from(class: ErrorClass) -> Self {
        match class {
            ErrorClass::Refused => Class::Refused,
            ErrorClass::Conflict => Class::Conflict,
            ErrorClass::Unavailable => Class::Unavailable,
            ErrorClass::Bug => Class::Bug,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ErrorEnvelope {
    pub error: ErrorBody,
}

fn reason_schema(_generator: &mut schemars::SchemaGenerator) -> schemars::Schema {
    let mut ids: Vec<&str> = TABLES
        .iter()
        .flat_map(|(_owner, rows)| rows.iter().map(|(id, _class)| *id))
        .collect();
    ids.sort_unstable();
    schemars::json_schema!({"type": "string", "enum": ids})
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ErrorBody {
    pub class: ErrorClass,
    #[schemars(schema_with = "reason_schema")]
    pub reason: String,
    pub message: String,
}

impl From<&Error> for ErrorEnvelope {
    fn from(error: &Error) -> Self {
        ErrorEnvelope {
            error: ErrorBody {
                class: error.class.into(),
                reason: error.reason.id().to_owned(),
                message: error.to_string(),
            },
        }
    }
}

#[must_use]
pub fn http_status(class: Class) -> u16 {
    match class {
        Class::Refused => 403,
        Class::Conflict => 409,
        Class::Unavailable => 503,
        Class::Bug => 500,
    }
}

pub fn canonical_home(home: &Path) -> Result<PathBuf, Error> {
    home.canonicalize().map_err(|cause| {
        Error::from(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: home.to_path_buf(),
            cause: cause.to_string(),
        })
    })
}

pub(crate) fn home_digest(home: &Path) -> Result<String, Error> {
    let canonical = canonical_home(home)?;
    let digest = sha256_hex(canonical.as_os_str().as_encoded_bytes());
    Ok(digest.chars().take(SOCKET_HASH_DIGITS).collect())
}

pub fn socket_path(runtime_dir: &Path, home: &Path) -> Result<PathBuf, Error> {
    Ok(runtime_dir.join(format!("teamd-{}.sock", home_digest(home)?)))
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct SessionsAnswer {
    pub sessions: Vec<SessionRow>,
    pub coordinator: NamedSession,
    pub assistant: NamedSession,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ReportShowAnswer {
    pub id: String,
    pub task: String,
    pub kind: String,
    pub session: String,
    pub name: Option<String>,
    pub at: String,
    pub events: Vec<serde_json::Value>,
    pub pending: Vec<serde_json::Value>,
    pub target: Option<String>,
    pub next: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum UptakeTool {
    Codegraph,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptakeQuery {
    pub tool: UptakeTool,
    #[serde(default)]
    pub project: Option<String>,
    #[serde(default)]
    pub since: Option<String>,
    #[serde(default)]
    pub until: Option<String>,
    #[serde(default)]
    pub split: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum UptakePeriod {
    Before,
    After,
    All,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub enum UptakeArm {
    #[serde(rename = "-")]
    Without,
    #[serde(rename = "codegraph")]
    Codegraph,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptakeSpread {
    pub median: u64,
    pub min: u64,
    pub max: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptakeGroup {
    pub role: String,
    pub period: UptakePeriod,
    pub arm: UptakeArm,
    pub sessions: u64,
    pub read: u64,
    pub missing: u64,
    pub using: u64,
    pub share: Option<String>,
    pub calls: u64,
    pub mcp: u64,
    pub cli: u64,
    pub calls_per_session: Option<String>,
    pub calls_per_using: Option<String>,
    pub first: Option<UptakeSpread>,
    pub after_search: u64,
    pub searches_per_session: Option<String>,
    pub reads_per_session: Option<String>,
    pub end_context: Option<u64>,
    pub subagent_calls: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptakeStopRule {
    pub read: u64,
    pub using: u64,
    pub share: Option<String>,
    pub under_a_third: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptakeAnswer {
    pub groups: Vec<UptakeGroup>,
    pub stop_rule: UptakeStopRule,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct SessionRow {
    pub task: String,
    pub name: String,
    pub session: String,
    pub role: String,
    pub ticket: Option<String>,
    pub worktree: String,
    pub life: Life,
    pub activity: Activity,
    pub quiet: Option<u64>,
    pub running: Option<Vec<Running>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct NamedSession {
    pub name: String,
    pub session: Option<String>,
    pub activity: Activity,
    pub quiet: Option<u64>,
    pub running: Option<Vec<Running>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct Running {
    pub tool: String,
    pub command: Option<String>,
    pub limit: Option<CallLimit>,
    pub background: bool,
    pub since: String,
    pub seconds: u64,
    pub subagent: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum Life {
    Launched,
    Resumed,
    Stowed,
    Ended,
}

impl From<SessionLife> for Life {
    fn from(life: SessionLife) -> Self {
        match life {
            SessionLife::Launched => Life::Launched,
            SessionLife::Resumed => Life::Resumed,
            SessionLife::Stowed => Life::Stowed,
            SessionLife::Ended => Life::Ended,
        }
    }
}

impl From<Life> for SessionLife {
    fn from(life: Life) -> Self {
        match life {
            Life::Launched => SessionLife::Launched,
            Life::Resumed => SessionLife::Resumed,
            Life::Stowed => SessionLife::Stowed,
            Life::Ended => SessionLife::Ended,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
pub enum Activity {
    Busy,
    Idle,
    Stalled,
    WaitingOnPermission,
    Gone,
}

impl From<SessionActivity> for Activity {
    fn from(activity: SessionActivity) -> Self {
        match activity {
            SessionActivity::Busy => Activity::Busy,
            SessionActivity::Idle => Activity::Idle,
            SessionActivity::Stalled => Activity::Stalled,
            SessionActivity::WaitingOnPermission => Activity::WaitingOnPermission,
            SessionActivity::Gone => Activity::Gone,
        }
    }
}

impl From<Activity> for SessionActivity {
    fn from(activity: Activity) -> Self {
        match activity {
            Activity::Busy => SessionActivity::Busy,
            Activity::Idle => SessionActivity::Idle,
            Activity::Stalled => SessionActivity::Stalled,
            Activity::WaitingOnPermission => SessionActivity::WaitingOnPermission,
            Activity::Gone => SessionActivity::Gone,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum CallLimit {
    Interview,
    CiRun,
    Gate,
    CiWait,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
pub enum DoorJobKind {
    ReadSource,
    Post,
    Edit,
    Retract,
    ConversationOpen,
    ConversationArchive,
}

impl DoorJobKind {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            DoorJobKind::ReadSource => "read-source",
            DoorJobKind::Post => "post",
            DoorJobKind::Edit => "edit",
            DoorJobKind::Retract => "retract",
            DoorJobKind::ConversationOpen => "conversation-open",
            DoorJobKind::ConversationArchive => "conversation-archive",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, JsonSchema)]
pub struct DoorJob {
    pub id: String,
    #[serde(flatten)]
    pub work: DoorWork,
    pub deadline: String,
}

impl DoorJob {
    #[must_use]
    pub fn kind(&self) -> DoorJobKind {
        self.work.kind()
    }

    pub fn read(data: Value) -> Result<DoorJob, FrameFault> {
        let Value::Object(mut fields) = data else {
            return Err(FrameFault::Unreadable(format!(
                "a job frame's data is not a door job: {data} is not an object"
            )));
        };
        let id = match fields.remove("id") {
            Some(Value::String(id)) => id,
            Some(other) => {
                return Err(FrameFault::Unreadable(format!(
                    "a job frame's data is not a door job: its id {other} is not a string"
                )));
            }
            None => {
                return Err(FrameFault::Unreadable(
                    "a job frame's data is not a door job: it has no id".to_owned(),
                ));
            }
        };
        let unread = |reason: String| {
            FrameFault::UnreadJob(UnreadJob {
                id: id.clone(),
                reason,
            })
        };
        let Some(Value::String(deadline)) = fields.remove("deadline") else {
            return Err(unread(format!("door job {id} gives no deadline")));
        };
        let kind = match fields.remove("kind") {
            None => return Err(unread(format!("door job {id} names no kind"))),
            Some(kind) => serde_json::from_value::<DoorJobKind>(kind.clone()).map_err(|_| {
                unread(format!(
                    "door job {id}'s kind {kind} is not one this door knows"
                ))
            })?,
        };
        let work = DoorWork::read(kind, fields).map_err(|cause| {
            unread(format!(
                "door job {id}'s fields are not a {} job's: {cause}",
                kind.name()
            ))
        })?;
        Ok(DoorJob { id, work, deadline })
    }
}

impl<'de> Deserialize<'de> for DoorJob {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let data = Value::deserialize(deserializer)?;
        DoorJob::read(data).map_err(de::Error::custom)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnreadJob {
    pub id: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FrameFault {
    Unreadable(String),
    UnreadJob(UnreadJob),
}

impl fmt::Display for FrameFault {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            FrameFault::Unreadable(problem) => formatter.write_str(problem),
            FrameFault::UnreadJob(unread) => formatter.write_str(&unread.reason),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct DoorJobResult(pub serde_json::Map<String, serde_json::Value>);

impl JsonSchema for DoorJobResult {
    fn schema_name() -> Cow<'static, str> {
        Cow::Borrowed("DoorJobResult")
    }

    fn json_schema(generator: &mut SchemaGenerator) -> Schema {
        let answers = [
            generator.subschema_for::<<ReadSourceJob as DoorJobType>::Answer>(),
            generator.subschema_for::<<PostJob as DoorJobType>::Answer>(),
            generator.subschema_for::<<EditJob as DoorJobType>::Answer>(),
            generator.subschema_for::<<ConversationOpenJob as DoorJobType>::Answer>(),
            generator.subschema_for::<<ConversationArchiveJob as DoorJobType>::Answer>(),
        ];
        json_schema!({ "anyOf": answers })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DoorResultAnswer {
    pub id: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
pub enum PostTo {
    Task,
    Interview,
    Coordinator,
    Assistant,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PostRequest {
    pub to: PostTo,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file: Option<PathBuf>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub attach: Vec<PathBuf>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub retract: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub call: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thread: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub release: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PostAnswer {
    pub post: String,
    pub messages: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub retracted: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct AskRequest {
    pub task: String,
    pub id: String,
    pub file: PathBuf,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub script: Option<PathBuf>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tickets: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub attach: Vec<PathBuf>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub call: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PushDue {
    pub tasks: Vec<String>,
    pub kinds: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct AskAnswer {
    pub task: String,
    pub id: String,
    pub question: Vec<String>,
    pub ping: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushDue>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct AnswerAskRequest {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item: Option<u32>,
    pub message: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub channel: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct AnswerAskAnswer {
    pub task: String,
    pub id: String,
    pub text: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushDue>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ReadWordRequest {
    pub message: String,
    pub kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub places: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct WordMessage {
    pub id: String,
    pub content: String,
    pub created: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ReadWordAnswer {
    pub place: String,
    pub channel: String,
    pub who: String,
    pub message: WordMessage,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LogWordRequest {
    pub line: serde_json::Value,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct LogWordAnswer {
    pub word: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushDue>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct Unblocks {
    pub tasks: u64,
    pub tickets: u64,
    pub prs: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct InboxItem {
    pub number: u32,
    pub item: String,
    pub key: String,
    pub rule: String,
    pub task: String,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub link: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since: Option<String>,
    pub unblocks: Unblocks,
    pub name: String,
    pub line: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct InboxLine {
    pub task: String,
    pub line: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub by: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub review: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub listed: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct OweListAnswer {
    pub owes: Vec<InboxLine>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum OweEnd {
    Until(String),
    Review,
    ReviewBy(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum OweAdding {
    New {
        task: String,
        text: String,
        #[serde(rename = "where")]
        place: String,
        end: OweEnd,
    },
    Import {
        line: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct OweAddRequest {
    pub by: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub list: Option<String>,
    pub adding: OweAdding,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct OweAddAnswer {
    pub id: String,
    pub item: String,
    pub line: String,
    pub moved: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct OweDoneRequest {
    pub by: String,
    pub id: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct OweDoneAnswer {
    pub id: String,
    pub item: String,
    pub line: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct OweRenewRequest {
    pub by: String,
    pub id: String,
    pub end: OweEnd,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct OweRenewAnswer {
    pub old: String,
    pub id: String,
    pub item: String,
    pub line: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct InboxShownItem {
    pub number: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item: Option<String>,
    pub line: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct InboxPost {
    pub at: String,
    pub place: String,
    pub items: Vec<InboxShownItem>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct InboxAnswer {
    pub items: Vec<InboxItem>,
    pub owes: Vec<InboxLine>,
    pub withdrawals: Vec<InboxLine>,
    pub ranking: String,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub as_of: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub failure: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub posted: Option<InboxPost>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub unwritten: Option<String>,
}

impl InboxAnswer {
    pub fn named(&self, number: u32) -> Result<&str, String> {
        let shown = self.posted.as_ref().and_then(|posted| {
            posted
                .items
                .iter()
                .find(|shown| shown.number == number)
                .map(|shown| (posted.at.as_str(), shown))
        });
        if let Some(item) = self.items.iter().find(|item| item.number == number) {
            return match shown {
                Some((at, shown)) if shown.item.as_ref().is_some_and(|was| *was != item.item) => {
                    Err(format!(
                        "item {number} is {} now, but the list posted {at} showed it as {}: post the list again before it is answered by number",
                        item.name, shown.line
                    ))
                }
                _ => Ok(&item.name),
            };
        }
        if let Some((at, InboxShownItem { line, .. })) = shown {
            return Err(format!(
                "item {number} no longer waits: the list posted {at} showed it as {line}"
            ));
        }
        let mut numbers: Vec<u32> = self.items.iter().map(|item| item.number).collect();
        numbers.sort_unstable();
        let words: Vec<String> = numbers.iter().map(u32::to_string).collect();
        let holds = match words.split_last() {
            None => "nothing waits".to_owned(),
            Some((last, [])) => format!("the list holds {last}"),
            Some((last, rest)) => format!("the list holds {} and {last}", rest.join(", ")),
        };
        Err(format!("no item {number} waits; {holds}"))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DigestPost {
    pub head: PathBuf,
    pub tail: PathBuf,
    #[serde(default)]
    pub unblocks: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct PostInboxRequest {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub assistant: Option<DigestPost>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PostInboxAnswer {
    pub items: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub unwritten: Option<String>,
    pub messages: Vec<String>,
    pub links: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub warnings: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushDue>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct AdoptedNumber {
    pub number: u32,
    pub item: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct AdoptInboxAnswer {
    pub found: bool,
    pub adopted: Vec<AdoptedNumber>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub inbox: Option<InboxAnswer>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueAfter {
    pub condition: String,
    pub met: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub never: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueNamed {
    pub text: String,
    pub kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub state: Option<String>,
    #[serde(default = "merges_by_default", skip_serializing_if = "is_merging")]
    pub merges: bool,
}

fn merges_by_default() -> bool {
    true
}

fn is_merging(merges: &bool) -> bool {
    *merges
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueFindingsClock {
    pub pending: usize,
    pub first: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueWait {
    pub text: String,
    pub since: String,
    pub days: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueItem {
    pub proposal: String,
    pub kind: String,
    pub state: String,
    pub readiness: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rank: Option<usize>,
    pub body: String,
    pub project: String,
    pub summary: String,
    #[serde(default)]
    pub proposed: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub moved: Option<String>,
    pub priority: Number,
    pub size: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    pub after: Vec<QueueAfter>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub waits: Option<QueueWait>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub named: Vec<QueueNamed>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expires: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub findings: Option<QueueFindingsClock>,
    pub from: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub opened: Option<String>,
    pub takes: Vec<String>,
    pub alone: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub guarded: Option<String>,
    pub citing: Vec<String>,
    pub unblocks: usize,
    pub reasons: Vec<String>,
    pub problems: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueLeft {
    pub proposal: String,
    pub task: String,
    pub event: String,
    pub ts: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueProblem {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub proposal: Option<String>,
    pub problem: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueTask {
    pub task: String,
    pub projects: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub opened: Option<String>,
    pub unstaffed: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueReviewed {
    pub ts: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub handoff: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueFinding {
    pub kind: String,
    pub owner: String,
    pub proposals: Vec<String>,
    pub next: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueRoot {
    pub target: String,
    pub proposals: Vec<String>,
    pub since: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueAudit {
    pub task: String,
    pub opened: String,
    pub stage: String,
    pub done: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub worktree: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueLook {
    pub project: String,
    pub looks: Vec<QueueAudit>,
    pub waiting: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub oldest: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueAnswer {
    pub items: Vec<QueueItem>,
    pub left: Vec<QueueLeft>,
    pub problems: Vec<QueueProblem>,
    pub text: String,
    #[serde(default)]
    pub tasks: Vec<QueueTask>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reviewed: Option<QueueReviewed>,
    #[serde(default)]
    pub findings: Vec<QueueFinding>,
    #[serde(default)]
    pub roots: Vec<QueueRoot>,
    #[serde(default)]
    pub audits: Vec<QueueAudit>,
    #[serde(default)]
    pub looks: Vec<QueueLook>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct QueueFields {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub priority: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub after: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub waits: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub guarded: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub alone: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub takes: Option<Vec<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueProposeRequest {
    pub proposal: String,
    pub fields: QueueFields,
    pub body: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueAmendRequest {
    pub proposal: String,
    pub fields: QueueFields,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueReadyRequest {
    pub proposal: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueApproveRequest {
    pub proposal: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueDropRequest {
    pub proposal: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueTakeRequest {
    pub task: String,
    pub proposals: Vec<String>,
    #[serde(default)]
    pub part: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct QueueSetRequest {
    pub table: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct QueueChangeAnswer {
    pub lines: Vec<String>,
    #[serde(default)]
    pub problems: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushDue>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsRecordRequest {
    pub task: String,
    pub project: String,
    pub review: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub home: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsRecordAnswer {
    pub proposals: Vec<String>,
    pub lines: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
pub enum FindingsFate {
    Patch,
    Design,
    Drop,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsTriageRequest {
    pub finding: String,
    pub fate: FindingsFate,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub proposal: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pattern: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsTriageAnswer {
    pub line: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingListed {
    pub finding: String,
    pub task: String,
    pub review: String,
    pub number: u64,
    pub state: String,
    pub note: String,
    pub design: bool,
    pub user: bool,
    pub recorded_in: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub proposal: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub proposal_state: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fate: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ended: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pattern: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub head: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsListAnswer {
    pub findings: Vec<FindingListed>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsLookQuery {
    pub project: String,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub list: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FindingsLookQueryError {
    NotAProjectAndList,
}

impl fmt::Display for FindingsLookQueryError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            FindingsLookQueryError::NotAProjectAndList => {
                formatter.write_str("findings look takes a project= and list=true and no more")
            }
        }
    }
}

impl std::error::Error for FindingsLookQueryError {}

impl FindingsLookQuery {
    #[must_use]
    pub fn to_query(&self) -> String {
        let list = if self.list { "&list=true" } else { "" };
        format!("?project={}{list}", self.project)
    }

    pub fn parse(query: Option<&str>) -> Result<FindingsLookQuery, FindingsLookQueryError> {
        let asked = query.unwrap_or("");
        let (asked, list) = match asked.strip_suffix("&list=true") {
            Some(rest) => (rest, true),
            None => (asked, false),
        };
        match asked.split_once('=') {
            Some(("project", name)) if valid_name(name) => Ok(FindingsLookQuery {
                project: name.to_owned(),
                list,
            }),
            Some(_) | None => Err(FindingsLookQueryError::NotAProjectAndList),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsLookAnswer {
    pub look: QueueLook,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub list: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsApplyRequest {
    pub project: String,
    pub task: String,
    pub list: String,
    pub rows: String,
    pub causes: String,
    pub bodies: BTreeMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "step", rename_all = "kebab-case")]
pub enum FindingsApplyStep {
    Propose(QueueProposeRequest),
    Triage(FindingsTriageRequest),
    Amend(QueueAmendRequest),
    Approve(QueueApproveRequest),
    Drop(QueueDropRequest),
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct FindingsApplyAnswer {
    pub steps: Vec<FindingsApplyStep>,
    pub left: Vec<String>,
    pub report: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsNumbersQuery {
    pub project: String,
    pub since: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub until: Option<String>,
}

impl FindingsNumbersQuery {
    #[must_use]
    pub fn to_query(&self) -> String {
        let until = self
            .until
            .as_ref()
            .map(|until| format!("&until={until}"))
            .unwrap_or_default();
        format!("?project={}&since={}{until}", self.project, self.since)
    }

    pub fn parse(query: Option<&str>) -> Result<FindingsNumbersQuery, String> {
        let (mut project, mut since, mut until) = (None, None, None);
        for pair in query
            .unwrap_or("")
            .split('&')
            .filter(|pair| !pair.is_empty())
        {
            match pair.split_once('=') {
                Some(("project", name)) if valid_name(name) => project = Some(name.to_owned()),
                Some(("since", ts)) if Ts::new(ts).is_ok() => since = Some(ts.to_owned()),
                Some(("until", ts)) if Ts::new(ts).is_ok() => until = Some(ts.to_owned()),
                Some(_) | None => {
                    return Err(format!(
                        "findings numbers takes only project=, since= and until= with a plain value, not {pair}"
                    ));
                }
            }
        }
        match (project, since) {
            (Some(project), Some(since)) => Ok(FindingsNumbersQuery {
                project,
                since,
                until,
            }),
            (_, _) => Err("findings numbers takes a project= and a since=".to_owned()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsNumbersAnswer {
    pub schema: String,
    pub project: String,
    pub since: String,
    pub until: String,
    pub tasks_opened: usize,
    pub fix_notes: usize,
    pub fix_notes_percent: Option<usize>,
    pub fix_notes_per_hundred_notes: Option<usize>,
    pub fix_notes_after_another: usize,
    pub deepest_chain: usize,
    pub deepest_chain_task: Option<String>,
    pub notes_recorded: usize,
    pub notes_user: usize,
    pub notes_dropped: usize,
    pub notes_expired: usize,
    pub notes_taken: usize,
    pub notes_taken_left: usize,
    pub notes_taken_left_percent: Option<usize>,
    pub notes_left_by_their_reviews: usize,
    pub tasks_merged: usize,
    pub reviews: usize,
    #[serde(default)]
    pub looks: Vec<FindingsLookNumbers>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct FindingsLookNumbers {
    pub task: String,
    pub opened: String,
    pub causes: usize,
    pub tasks_opened: usize,
    pub notes_left: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct ConsultRecordRequest {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub packet: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub verdict: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tools: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompts: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    pub session: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub role: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConsultRecordAnswer {
    pub outcome: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reference: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
    pub task: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct ConsultListQuery {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session: Option<String>,
    #[serde(default, rename = "ref", skip_serializing_if = "Option::is_none")]
    pub reference: Option<String>,
}

impl ConsultListQuery {
    #[must_use]
    pub fn to_query(&self) -> String {
        let pairs: Vec<String> = [
            ("task", &self.task),
            ("session", &self.session),
            ("ref", &self.reference),
        ]
        .iter()
        .filter_map(|(key, value)| value.as_ref().map(|value| format!("{key}={value}")))
        .collect();
        if pairs.is_empty() {
            String::new()
        } else {
            format!("?{}", pairs.join("&"))
        }
    }

    pub fn parse(query: Option<&str>) -> Result<ConsultListQuery, String> {
        let mut out = ConsultListQuery::default();
        for pair in query
            .unwrap_or("")
            .split('&')
            .filter(|pair| !pair.is_empty())
        {
            let plain = |value: &str| {
                !value.is_empty()
                    && value
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
            };
            match pair.split_once('=') {
                Some((key @ ("task" | "session" | "ref"), value)) if plain(value) => {
                    let slot = match key {
                        "task" => &mut out.task,
                        "session" => &mut out.session,
                        _ => &mut out.reference,
                    };
                    *slot = Some(value.to_owned());
                }
                Some(_) | None => {
                    return Err(format!(
                        "consults take only task=, session= and ref= with a plain value, not {pair}"
                    ));
                }
            }
        }
        Ok(out)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConsultListed {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reference: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub record: Option<String>,
    pub task: String,
    pub recorded: String,
    pub mode: String,
    pub outcome: String,
    pub session: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub role: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub first: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub margin: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stronger: Option<String>,
    pub summary: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConsultListAnswer {
    pub consults: Vec<ConsultListed>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct ConsultCheckRequest {
    pub purpose: String,
    pub of: String,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub report: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConsultCheckAnswer {
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryFile {
    pub project: String,
    pub path: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryCollectRequest {
    pub task: String,
    pub files: Vec<MemoryFile>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryCollectAnswer {
    pub opened: Vec<String>,
    pub kept: Vec<String>,
    pub unread: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryItem {
    pub proposal: String,
    pub kind: String,
    pub state: String,
    pub project: String,
    pub summary: String,
    pub body: String,
    pub from: Vec<String>,
    pub file: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryListAnswer {
    pub items: Vec<MemoryItem>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDueQuery {
    #[serde(default, rename = "project", skip_serializing_if = "Vec::is_empty")]
    pub projects: Vec<String>,
    #[serde(default)]
    pub list: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limit: Option<usize>,
}

impl MemoryDueQuery {
    #[must_use]
    pub fn to_query(&self) -> String {
        let mut pairs: Vec<String> = self
            .projects
            .iter()
            .map(|project| format!("project={project}"))
            .collect();
        if self.list {
            pairs.push("list=true".to_owned());
        }
        if let Some(limit) = self.limit {
            pairs.push(format!("limit={limit}"));
        }
        if pairs.is_empty() {
            String::new()
        } else {
            format!("?{}", pairs.join("&"))
        }
    }

    pub fn parse(query: Option<&str>) -> Result<MemoryDueQuery, String> {
        let mut out = MemoryDueQuery::default();
        for pair in query
            .unwrap_or("")
            .split('&')
            .filter(|pair| !pair.is_empty())
        {
            let refused = || {
                format!(
                    "memory due takes only project=, list=true and limit= with a plain value, not {pair}"
                )
            };
            match pair.split_once('=') {
                Some(("project", name)) if valid_name(name) => {
                    out.projects.push(name.to_owned());
                }
                Some(("list", "true")) => out.list = true,
                Some(("limit", number)) => {
                    out.limit = Some(number.parse().map_err(|_| refused())?);
                }
                Some(_) | None => return Err(refused()),
            }
        }
        Ok(out)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDueLimits {
    pub days_between_checks: i64,
    pub days_a_rule_waits: i64,
    pub rows_a_review: usize,
    pub days_between_reviews: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDueCounts {
    pub ended: usize,
    pub unreadable: usize,
    pub unchecked: usize,
    pub aged: usize,
    pub rules: usize,
}

impl MemoryDueCounts {
    #[must_use]
    pub fn total(&self) -> usize {
        self.ended + self.unreadable + self.unchecked + self.aged + self.rules
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDueReview {
    pub task: String,
    pub opened: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDueProject {
    pub project: String,
    pub directories: Vec<String>,
    pub memories: usize,
    pub waiting_rules: usize,
    pub due: MemoryDueCounts,
    pub late_days: i64,
    pub asked: usize,
    pub standing: Option<MemoryDueReview>,
    pub last: Option<MemoryDueReview>,
    pub open: Option<String>,
    pub review_due: bool,
    pub reason: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDueFinding {
    pub task: Option<String>,
    pub kind: String,
    pub session: String,
    pub name: Option<String>,
    pub next: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDueAnswer {
    pub schema: String,
    pub limits: MemoryDueLimits,
    pub projects: Vec<MemoryDueProject>,
    pub findings: Vec<MemoryDueFinding>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub list: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryApproveRequest {
    pub id: String,
    #[serde(default)]
    pub rule: bool,
    #[serde(default)]
    pub topic: Option<String>,
    #[serde(default)]
    pub standalone: bool,
    #[serde(default)]
    pub replace: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryApproveAnswer {
    pub proposal: String,
    pub file: String,
    pub line: String,
    #[serde(default)]
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDropRequest {
    pub id: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryDropAnswer {
    pub proposal: String,
    pub unfiled: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryRegroupRequest {
    pub project: String,
    pub map: String,
    #[serde(default)]
    pub dry_run: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryRegroupAnswer {
    pub lines: Vec<String>,
    #[serde(default)]
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryReviseRequest {
    pub task: String,
    pub changes: String,
    #[serde(default)]
    pub replacements: BTreeMap<String, String>,
    #[serde(default)]
    pub dry_run: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryReviseAnswer {
    pub lines: Vec<String>,
    #[serde(default)]
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryTicketRequest {
    pub id: String,
    pub summary: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct MemoryTicketAnswer {
    pub proposal: String,
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ZoneSetRequest {
    pub zone: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub machine: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ZonePush {
    pub message: String,
    pub paths: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ZoneSetAnswer {
    pub lines: Vec<String>,
    pub push: ZonePush,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DayAddRequest {
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DayNumberRequest {
    pub n: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DayDateRequest {
    pub n: u64,
    pub date: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DayTodo {
    pub number: u64,
    pub text: String,
    pub count: i64,
    pub asked: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DayUnsettled {
    pub step: String,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DayAnswer {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub did: Option<String>,
    pub day: String,
    pub zone: String,
    pub fallback: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thread: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub thread_gone: bool,
    pub todos: Vec<DayTodo>,
    pub done: Vec<String>,
    pub not_done: Vec<DayUnsettled>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "kebab-case")]
pub enum ConversationKind {
    Task,
    Interview,
    Topic,
    Assistant,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConversationOpenRequest {
    pub kind: ConversationKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task: Option<String>,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConversationOpenAnswer {
    pub conversation: String,
    pub opened: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConversationArchiveRequest {
    pub conversation: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ConversationArchiveAnswer {
    pub already: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct EventsQuery {
    #[serde(default)]
    pub after: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "event", rename_all = "lowercase")]
pub enum StreamFrame {
    Ledger { id: u64, data: serde_json::Value },
    Job { data: DoorJob },
}

impl StreamFrame {
    #[must_use]
    pub fn ledger_sse(id: u64, data: &serde_json::Value) -> String {
        format!("event: ledger\nid: {id}\ndata: {data}\n\n")
    }

    pub fn to_sse(&self) -> Result<String, serde_json::Error> {
        match self {
            StreamFrame::Ledger { id, data } => Ok(StreamFrame::ledger_sse(*id, data)),
            StreamFrame::Job { data } => {
                let written = serde_json::to_string(data)?;
                Ok(format!("event: job\ndata: {written}\n\n"))
            }
        }
    }

    pub fn from_sse(block: &str) -> Option<Result<StreamFrame, FrameFault>> {
        let mut event = None;
        let mut id = None;
        let mut data: Option<String> = None;
        for line in block.lines() {
            if line.starts_with(':') {
                continue;
            }
            let (field, value) = line.split_once(':').unwrap_or((line, ""));
            let value = value.strip_prefix(' ').unwrap_or(value);
            match field {
                "event" => event = Some(value.to_owned()),
                "id" => id = Some(value.to_owned()),
                "data" => {
                    data = Some(match data {
                        Some(before) => format!("{before}\n{value}"),
                        None => value.to_owned(),
                    });
                }
                _ => {}
            }
        }
        let event = event?;
        Some(frame(&event, id.as_deref(), data.as_deref().unwrap_or("")))
    }
}

fn frame(event: &str, id: Option<&str>, data: &str) -> Result<StreamFrame, FrameFault> {
    match event {
        "ledger" => {
            let id = id.and_then(|id| id.parse::<u64>().ok()).ok_or_else(|| {
                FrameFault::Unreadable(format!("a ledger frame's id {id:?} is not a line number"))
            })?;
            let data = serde_json::from_str(data).map_err(|cause| {
                FrameFault::Unreadable(format!("ledger frame {id}'s data is not JSON: {cause}"))
            })?;
            Ok(StreamFrame::Ledger { id, data })
        }
        "job" => {
            let data = serde_json::from_str(data).map_err(|cause| {
                FrameFault::Unreadable(format!("a job frame's data is not a door job: {cause}"))
            })?;
            DoorJob::read(data).map(|data| StreamFrame::Job { data })
        }
        other => Err(FrameFault::Unreadable(format!(
            "the stream sent an unknown event {other:?}"
        ))),
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct NoticeProblem {
    pub key: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<serde_json::Value>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct NoticeJudgeRequest {
    pub source: String,
    pub problems: Vec<NoticeProblem>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub ends: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub close: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub remind: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct NoticeShown {
    pub id: String,
    pub source: String,
    pub key: String,
    pub state: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since: Option<String>,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<serde_json::Value>,
    pub opened: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tried: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub posted: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reminded: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ended: Option<String>,
    pub digest: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct NoticeClosed {
    pub id: String,
    pub key: String,
    pub why: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub posted: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct NoticeActed {
    #[serde(rename = "do")]
    pub act: String,
    pub id: String,
    pub key: String,
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub messages: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub withheld: Option<String>,
    pub told: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct NoticeJudgeAnswer {
    pub source: String,
    pub opened: Vec<String>,
    pub closed: Vec<NoticeClosed>,
    pub actions: Vec<NoticeActed>,
    pub notices: Vec<NoticeShown>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushDue>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct NoticeListAnswer {
    pub notices: Vec<NoticeShown>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptimeAlert {
    pub since: Option<String>,
    pub posted: Option<String>,
    pub reminded: Option<String>,
    pub message: Option<String>,
    pub back: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptimeCheckShown {
    pub project: String,
    pub name: String,
    pub url: String,
    pub expect: String,
    pub state: String,
    pub checked: Option<String>,
    pub since: Option<String>,
    pub failures: u32,
    pub reason: Option<String>,
    pub alert: Option<UptimeAlert>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptimeStatusAnswer {
    pub schema: String,
    pub written: Option<String>,
    pub line: Option<String>,
    pub checks: Vec<UptimeCheckShown>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptimePosted {
    pub kind: String,
    pub keys: Vec<String>,
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub withheld: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct UptimeRunAnswer {
    pub skipped: bool,
    pub lines: Vec<String>,
    pub posts: Vec<UptimePosted>,
    pub problems: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushDue>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PreferenceProposeRequest {
    pub ask: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tables: Option<String>,
    #[serde(default)]
    pub again: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PreferenceProposeAnswer {
    pub ask: String,
    pub question: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PreferenceSettleRequest {
    pub ask: String,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PreferenceSettleAnswer {
    pub task: String,
    pub id: String,
    pub text: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushDue>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PreferenceItem {
    pub id: String,
    pub state: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub topic: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub projects: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub words: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub said: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
    pub ask: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub replaces: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub retires: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct PreferenceListAnswer {
    pub preferences: Vec<PreferenceItem>,
}
