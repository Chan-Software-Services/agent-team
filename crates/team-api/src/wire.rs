use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use team_model::chain::sha256_hex;
use team_model::error::{Class, Error, FileAction, Reason};
use team_model::lease::{LeaseView, State};
use team_model::session::{SessionActivity, SessionLife};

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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct ErrorBody {
    pub class: ErrorClass,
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

impl From<ErrorEnvelope> for Error {
    fn from(envelope: ErrorEnvelope) -> Self {
        Error::new(
            envelope.error.class.into(),
            Reason::Remote {
                id: envelope.error.reason,
                message: envelope.error.message,
            },
        )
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

#[must_use]
pub fn exit_code(error: &Error) -> u8 {
    error.exit_code()
}

pub fn canonical_home(home: &Path) -> Result<PathBuf, Error> {
    home.canonicalize().map_err(|cause| {
        Error::unavailable(Reason::PathUnavailable {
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct DoorJob {
    pub id: String,
    pub kind: DoorJobKind,
    pub deadline: String,
    #[serde(flatten)]
    pub fields: serde_json::Map<String, serde_json::Value>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(transparent)]
pub struct DoorJobResult(pub serde_json::Map<String, serde_json::Value>);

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
    pub fn to_sse(&self) -> String {
        match self {
            StreamFrame::Ledger { id, data } => {
                format!("event: ledger\nid: {id}\ndata: {data}\n\n")
            }
            StreamFrame::Job { data } => format!(
                "event: job\ndata: {}\n\n",
                serde_json::Value::from(data.clone())
            ),
        }
    }

    pub fn from_sse(block: &str) -> Option<Result<StreamFrame, String>> {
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

fn frame(event: &str, id: Option<&str>, data: &str) -> Result<StreamFrame, String> {
    match event {
        "ledger" => {
            let id = id
                .and_then(|id| id.parse::<u64>().ok())
                .ok_or_else(|| format!("a ledger frame's id {id:?} is not a line number"))?;
            let data = serde_json::from_str(data)
                .map_err(|cause| format!("ledger frame {id}'s data is not JSON: {cause}"))?;
            Ok(StreamFrame::Ledger { id, data })
        }
        "job" => serde_json::from_str(data)
            .map(|data| StreamFrame::Job { data })
            .map_err(|cause| format!("a job frame's data is not a door job: {cause}")),
        other => Err(format!("the stream sent an unknown event {other:?}")),
    }
}

impl From<DoorJob> for serde_json::Value {
    fn from(job: DoorJob) -> serde_json::Value {
        let mut object = serde_json::Map::new();
        object.insert("id".to_owned(), serde_json::Value::from(job.id));
        object.insert("kind".to_owned(), serde_json::Value::from(job.kind.name()));
        for (key, value) in job.fields {
            object.entry(key).or_insert(value);
        }
        object.insert("deadline".to_owned(), serde_json::Value::from(job.deadline));
        serde_json::Value::Object(object)
    }
}
