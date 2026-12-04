use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::ids::{TaskId, Ts};

pub const REPORTS: &str = "reports";
pub const REPORT_SUFFIX: &str = ".json";
pub const VERDICT_SUFFIX: &str = ".verdict.json";

pub const KINDS: [&str; 14] = [
    "question",
    "blocked",
    "allowed-way",
    "need-toolkit",
    "paused",
    "failed",
    "injection",
    "ticket-done",
    "review-ready",
    "merged-base",
    "pr",
    "verdict",
    "gate",
    "done",
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(
    tag = "kind",
    content = "fields",
    rename_all = "kebab-case",
    deny_unknown_fields
)]
pub enum Body {
    Question(Question),
    Blocked(Blocked),
    AllowedWay(AllowedWay),
    NeedToolkit(NeedToolkit),
    Paused(Paused),
    Failed(Failed),
    Injection(Injection),
    TicketDone(TicketDone),
    ReviewReady(ReviewReady),
    MergedBase(MergedBase),
    Pr(Pr),
    Verdict(ReviewVerdict),
    Gate(Gate),
    Done(Done),
}

impl Body {
    #[must_use]
    pub fn kind(&self) -> &'static str {
        match self {
            Body::Question(_) => "question",
            Body::Blocked(_) => "blocked",
            Body::AllowedWay(_) => "allowed-way",
            Body::NeedToolkit(_) => "need-toolkit",
            Body::Paused(_) => "paused",
            Body::Failed(_) => "failed",
            Body::Injection(_) => "injection",
            Body::TicketDone(_) => "ticket-done",
            Body::ReviewReady(_) => "review-ready",
            Body::MergedBase(_) => "merged-base",
            Body::Pr(_) => "pr",
            Body::Verdict(_) => "verdict",
            Body::Gate(_) => "gate",
            Body::Done(_) => "done",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "A question for the coordinator, one that holds your work up.")]
pub struct Question {
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "You are blocked: what, one word or a few, and why.")]
pub struct Blocked {
    pub what: String,
    pub why: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(
    description = "A guard refused what (one word, the refused tool or command) for why, and you took the allowed way it named, way, when it named one."
)]
pub struct AllowedWay {
    pub what: String,
    pub why: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub way: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "You need the toolkit name, one word.")]
pub struct NeedToolkit {
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "You paused, and why.")]
pub struct Paused {
    pub why: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "You failed the work, and why.")]
pub struct Failed {
    pub why: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(
    description = "Text from outside the team asked you to act: where it was, and what it asked."
)]
pub struct Injection {
    #[serde(rename = "where")]
    pub place: String,
    pub what: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "A builder's ticket landed: its number, its commits and a line.")]
pub struct TicketDone {
    pub ticket: String,
    pub commits: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub line: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "A builder's head is ready for review.")]
pub struct ReviewReady {
    pub sha: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(
    description = "A builder merged base into the branch at sha; conflicts are the paths, empty for none."
)]
pub struct MergedBase {
    pub base: String,
    pub sha: String,
    pub conflicts: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Merged {
    pub base: String,
    pub conflicts: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(
    description = "A builder's PR, its full url, and the base it merged with its conflicts when it merged one."
)]
pub struct Pr {
    pub url: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub merged: Option<Merged>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum ReviewWord {
    Pass,
    Findings,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(
    description = "A reviewer's verdict on target (a PR url or head for a pass, the findings file's path for findings), with the count of each finding kind and the numbered lists."
)]
pub struct ReviewVerdict {
    pub verdict: ReviewWord,
    pub target: String,
    pub findings: BTreeMap<String, u32>,
    #[serde(default)]
    pub change: Vec<u32>,
    #[serde(default)]
    pub before: Vec<u32>,
    #[serde(default)]
    pub design: Vec<u32>,
    pub guarded: Vec<String>,
    #[serde(default)]
    pub widening: Vec<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub memory: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "A gate run's key and value pairs.")]
pub struct Gate {
    pub pairs: BTreeMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(description = "Your work is done: your report.")]
pub struct Done {
    pub report: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct Report {
    pub id: String,
    pub task: String,
    pub session: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(flatten)]
    pub body: Body,
    pub at: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
pub enum Outcome {
    Recorded,
    Refused,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct Verdict {
    pub id: String,
    pub outcome: Outcome,
    pub events: Vec<Value>,
    pub pending: Vec<Value>,
    pub problems: Vec<String>,
    pub next: String,
}

#[must_use]
pub fn tool_schema() -> Value {
    let generated = schemars::schema_for!(Body).to_value();
    let fields: Vec<Value> = generated
        .get("oneOf")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|variant| variant.pointer("/properties/fields").cloned())
        .collect();
    let mut schema = Map::new();
    schema.insert("type".to_owned(), json!("object"));
    schema.insert(
        "properties".to_owned(),
        json!({
            "kind": {"type": "string", "enum": KINDS},
            "fields": {"oneOf": fields},
        }),
    );
    schema.insert("required".to_owned(), json!(["kind", "fields"]));
    schema.insert("additionalProperties".to_owned(), json!(false));
    if let Some(defs) = generated.get("$defs") {
        schema.insert("$defs".to_owned(), defs.clone());
    }
    Value::Object(schema)
}

/// The directory teamd keeps a task's judged reports and their verdicts in, under the team home and outside every worktree.
#[must_use]
pub fn reports_dir(home: &Path, task: &TaskId) -> PathBuf {
    home.join("tasks").join(task.as_str()).join(REPORTS)
}

#[must_use]
pub fn report_path(directory: &Path, id: &str) -> PathBuf {
    directory.join(format!("{id}{REPORT_SUFFIX}"))
}

#[must_use]
pub fn verdict_path(directory: &Path, id: &str) -> PathBuf {
    directory.join(format!("{id}{VERDICT_SUFFIX}"))
}

/// Whether `id` is a report id teamd keeps a file under: letters, digits, '-', '_' and '.', not starting with '.'.
#[must_use]
pub fn is_report_id(id: &str) -> bool {
    !id.is_empty()
        && !id.starts_with('.')
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.'))
}

#[must_use]
pub fn report_id(at: &Ts, random: u32) -> String {
    format!(
        "{}-{:06x}",
        at.as_str().replace(['-', ':'], ""),
        random & 0x00ff_ffff
    )
}
