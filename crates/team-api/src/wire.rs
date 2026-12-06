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

pub fn socket_path(runtime_dir: &Path, home: &Path) -> Result<PathBuf, Error> {
    let canonical = canonical_home(home)?;
    let digest = sha256_hex(canonical.as_os_str().as_encoded_bytes());
    let short: String = digest.chars().take(SOCKET_HASH_DIGITS).collect();
    Ok(runtime_dir.join(format!("teamd-{short}.sock")))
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
