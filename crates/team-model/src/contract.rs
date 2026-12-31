use serde_json::{Map, Value};

use crate::event::{PreferenceState, PreferenceTopic, SettingSettled, SettingState, SettingWhy};
use crate::ids::{DoorRef, TEAM_TASK};
use crate::role::Role;
use crate::setting::MachineSetting;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FieldType {
    String,
    Number,
    Array,
    Numbers,
    Object,
    Boolean,
    Id,
    Digits,
    OneOf(&'static [&'static str]),
}

impl FieldType {
    #[must_use]
    pub fn to_json(self) -> Value {
        match self {
            FieldType::OneOf(choices) => {
                Value::Array(choices.iter().map(|choice| Value::from(*choice)).collect())
            }
            FieldType::String => Value::from("string"),
            FieldType::Number => Value::from("number"),
            FieldType::Array => Value::from("array"),
            FieldType::Numbers => Value::from("numbers"),
            FieldType::Object => Value::from("object"),
            FieldType::Boolean => Value::from("boolean"),
            FieldType::Id => Value::from("id"),
            FieldType::Digits => Value::from("digits"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Writers {
    One(&'static str),
    List(&'static [&'static str]),
}

impl Writers {
    #[must_use]
    pub fn names(&self) -> &[&'static str] {
        match self {
            Writers::One(name) => std::slice::from_ref(name),
            Writers::List(names) => names,
        }
    }

    fn to_json(self) -> Value {
        match self {
            Writers::One(name) => Value::from(name),
            Writers::List(names) => {
                Value::Array(names.iter().map(|name| Value::from(*name)).collect())
            }
        }
    }
}

pub type Fields = &'static [(&'static str, FieldType)];

pub type FieldWhen = (
    &'static str,
    &'static [(&'static str, &'static [&'static str])],
);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KindSpec {
    pub name: &'static str,
    pub writer: Writers,
    pub inbox: bool,
    pub push: bool,
    pub retired: Option<&'static str>,
    pub about: Option<&'static str>,
    pub required: Fields,
    pub optional: Fields,
    pub field_writers: &'static [(&'static str, &'static str)],
    pub field_when: &'static [FieldWhen],
    pub one_of: &'static [&'static [&'static str]],
}

pub const NOTE_FIELD: (&str, FieldType) = ("note", FieldType::String);

impl KindSpec {
    #[must_use]
    pub fn writers(&self) -> &[&'static str] {
        self.writer.names()
    }

    #[must_use]
    pub fn field_types(&self) -> Vec<(&'static str, FieldType)> {
        let mut types: Vec<(&'static str, FieldType)> = Vec::new();
        for (name, want) in self
            .required
            .iter()
            .chain(self.optional.iter())
            .chain(std::iter::once(&NOTE_FIELD))
        {
            if !types.iter().any(|(known, _)| known == name) {
                types.push((name, *want));
            }
        }
        types
    }

    #[must_use]
    pub fn to_json(&self) -> Value {
        let mut spec = Map::new();
        spec.insert("writer".to_owned(), self.writer.to_json());
        if self.inbox {
            spec.insert("inbox".to_owned(), Value::Bool(true));
        }
        if self.push {
            spec.insert("push".to_owned(), Value::Bool(true));
        }
        if let Some(retired) = self.retired {
            spec.insert("retired".to_owned(), Value::from(retired));
        }
        if let Some(about) = self.about {
            spec.insert("about".to_owned(), Value::from(about));
        }
        spec.insert("required".to_owned(), fields_json(self.required));
        if !self.optional.is_empty() {
            spec.insert("optional".to_owned(), fields_json(self.optional));
        }
        if !self.field_writers.is_empty() {
            spec.insert(
                "field_writers".to_owned(),
                Value::Object(
                    self.field_writers
                        .iter()
                        .map(|(field, writer)| ((*field).to_owned(), Value::from(*writer)))
                        .collect(),
                ),
            );
        }
        if !self.field_when.is_empty() {
            spec.insert(
                "field_when".to_owned(),
                Value::Object(
                    self.field_when
                        .iter()
                        .map(|(field, rules)| {
                            let rules = rules
                                .iter()
                                .map(|(on, values)| ((*on).to_owned(), strings_json(values)))
                                .collect();
                            ((*field).to_owned(), Value::Object(rules))
                        })
                        .collect(),
                ),
            );
        }
        if !self.one_of.is_empty() {
            spec.insert(
                "one_of".to_owned(),
                Value::Array(self.one_of.iter().map(|set| strings_json(set)).collect()),
            );
        }
        Value::Object(spec)
    }
}

fn fields_json(fields: Fields) -> Value {
    Value::Object(
        fields
            .iter()
            .map(|(name, want)| ((*name).to_owned(), want.to_json()))
            .collect(),
    )
}

fn strings_json(values: &[&str]) -> Value {
    Value::Array(values.iter().map(|value| Value::from(*value)).collect())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Contract {
    pub about: &'static [&'static str],
    pub strict_from: &'static str,
    pub kinds: &'static [KindSpec],
}

pub const GENERATED: &str = "by team-model's contract table (crates/team-model); edit the table, then run teamd generate contract > bin/lib/ledger-contract.json";

pub const CHAIN_ABOUT: &str = "Every line appended by teamd ledger append carries writer, the name of the script or of the engine's program that logged it, v, its schema version (team-model's CURRENT_VERSION), and prev, the hash chain: the sha256, in lowercase hex, of the line before it when that line carries v, else of every byte of the ledger before it; a line with no v is version 0, a line below version 3 records no writer, and a JSON object with no v written after the first chained line is named by team-log --check as written outside the Rust append.";

pub const WIRE_ABOUT: &str = "Version 2 names kinds and fields door-neutrally (conversation, message, channel, conversation_kind, conversations) and writes a door's reference as an object; teamd reads a version 0 or 1 line through team-model's upcaster (team_model::rename, which bin/lib/upcast.jq's wire_upcast is generated from), and teamd ledger append refuses a kind or field in version 1's name, naming the new one, and writes version 2's names, a reference's digits made the object.";

pub const READ_BY: &str = "Applied by teamd ledger append and ledger check, which ledger_append in bin/lib/team.sh and team-log call, read by bin/lib/ledger.jq's readers and printed by team-log --help.";

pub const STRICT_FROM: &str = "2026-10-23T00:00:00Z";

pub const TEAMD_KINDS: &[&str] = &[
    "conversation",
    "interview-conversation",
    "attachment-posted",
    "attachment-retracted",
    "effect-claimed",
    "effect-settled",
    "item-opened",
    "item-surfaced",
    "item-reminded",
    "item-expired",
    "item-closed",
    "item-numbered",
    "inbox-posted",
    "word-voided",
    "word-deferred",
    "word-confirmed",
    "proposal-proposed",
    "proposal-amended",
    "proposal-approved",
    "proposal-opened",
    "proposal-dropped",
    "proposal-expired",
    "finding-recorded",
    "finding-triaged",
    "finding-expired",
    "consulted",
    "consult-cited",
    "ledger-accepted",
    "preference",
    "setting",
];

pub const TEAM_KINDS: &[&str] = &[
    "item-numbered",
    "inbox-posted",
    "proposal-proposed",
    "proposal-amended",
    "proposal-approved",
    "proposal-dropped",
    "proposal-expired",
    "queue-reviewed",
    "ledger-accepted",
    "preference",
    "setting",
];

pub const REQUEST_KINDS: &[&str] = &["asked", "answered", "resumed"];

pub const WORD_LOG_KINDS: &[&str] = &[
    "merge-default-restored",
    "plan-approved",
    "retro-schedule",
    "architecture-schedule",
    "resumed",
];

pub const DOOR_KINDS: &[&str] = &[
    "conversation",
    "interview-conversation",
    "attachment-posted",
    "attachment-retracted",
];

pub const TEAM_OR_TASK_KINDS: &[&str] = &[
    "effect-claimed",
    "effect-settled",
    "item-opened",
    "item-surfaced",
    "item-reminded",
    "item-expired",
    "item-closed",
    "word-voided",
    "word-deferred",
    "word-confirmed",
    "consulted",
    "consult-cited",
];

pub const TEAM_ABOUT: &str = "item-numbered, inbox-posted, proposal-proposed, proposal-amended, proposal-approved, proposal-dropped, proposal-expired, queue-reviewed, ledger-accepted, preference and setting are the team's, not a task's: their lines carry the task team, the one task that is not T<n>, which the lifecycle table does not check and every reader that lists tasks skips; an effect's, an item's, a word's and a consult's kinds (effect-claimed, effect-settled, item-opened, item-surfaced, item-reminded, item-expired, item-closed, word-voided, word-deferred, word-confirmed, consulted, consult-cited) take either a task or team, for an effect, an item or a word of the team's own (as a post to #coordinator) and a consult recorded or cited on no open task, and no other kind takes team.";

pub const REPORT_KINDS: &[&str] = &[
    "question",
    "blocked",
    "denied",
    "paused",
    "failed",
    "injection",
    "ticket-done",
    "done",
    "pr",
    "branch-renamed",
    "gate-run",
];

pub const REPORT_ID_FIELD: (&str, FieldType) = ("report_id", FieldType::String);

pub const REPORT_KIND_FIELD: (&str, FieldType) =
    ("report_kind", FieldType::OneOf(&crate::report::KINDS));

pub const REPORT_SESSION_FIELD: (&str, FieldType) = ("report_session", FieldType::String);

pub const REPORT_FIELDS: [(&str, FieldType); 3] =
    [REPORT_ID_FIELD, REPORT_KIND_FIELD, REPORT_SESSION_FIELD];

const REPORT_WRITERS: &[(&str, &str)] = &[
    (REPORT_ID_FIELD.0, "teamd"),
    (REPORT_KIND_FIELD.0, "teamd"),
    (REPORT_SESSION_FIELD.0, "teamd"),
];

pub const ON_PASS_FIELD: (&str, FieldType) = ("on_pass", FieldType::Boolean);

const PR_OPTIONAL: [(&str, FieldType); 4] = [
    ON_PASS_FIELD,
    REPORT_ID_FIELD,
    REPORT_KIND_FIELD,
    REPORT_SESSION_FIELD,
];

const PR_FIELD_WRITERS: &[(&str, &str)] = &[
    (REPORT_ID_FIELD.0, "teamd"),
    (REPORT_KIND_FIELD.0, "teamd"),
    (REPORT_SESSION_FIELD.0, "teamd"),
    (ON_PASS_FIELD.0, "team-log"),
];

pub const REPORT_ID_ABOUT: &str = "report_id, report_kind and report_session, on each kind a worker's report appends, are the ledger's record of the report teamd appended it from (team mcp's report tool, over teamd's socket): report_id its id and the key it appended it under, so a report is logged once whatever restart comes between; report_kind its kind, one of the report tool's fourteen; report_session the session of the launch that sent it, as its launch gives it; teamd alone writes them, from step 3, and team_core::reports::recorded reads a report's lines back by them.";

pub const ACT_KEY_FIELD: (&str, FieldType) = ("act_key", FieldType::String);

const ACT_KEY_WRITER: (&str, &str) = (ACT_KEY_FIELD.0, "teamd");

pub const ACT_KEY_KINDS: &[&str] = &[
    "answered",
    "merge-approved",
    "plan-approved",
    "merge-default-restored",
    "merge-delegated",
    "resumed",
    "retro-schedule",
    "architecture-schedule",
    "item-opened",
    "item-closed",
];

pub const ACT_KEY_ABOUT: &str = "act_key, on the kinds that record a word of Daniel's (answered, merge-approved, plan-approved, merge-default-restored, merge-delegated, resumed, retro-schedule and architecture-schedule) and, for a day verb run on a message of Daniel's (--from), on the item-opened line an add writes and the item-closed line a done, keep, drop or date writes, is the key teamd appended the line under, so a word is logged once whatever restart comes between: for a word team word log logs, <word id>/<digest>, the word id <kind>/<task>/<message id> and the digest the first 12 hex digits of the sha256 of the line less ts, its fields sorted by name at every depth, as compact JSON, for an answer team answer logs, answered/<task>/<message id>/<ask id>, with no digest, the resumed logged beside it carrying none, and for a day verb, day/<message id>/<verb>/<digest>, the digest the first 12 hex digits of the sha256 of the verb's arguments (of an add's, its item and not its text), sorted, as compact JSON; teamd alone writes it and on no other kind, a line given to team word log holding it is refused, and a retry of the word finds its line by it and logs nothing.";

pub const APPENDED_FIELDS_REFUSAL: &str =
    "v, writer and prev are written by the Rust append, not given";

pub const APPENDED_FIELDS: &[&str] = &["v", "writer", "prev"];

pub static CONTRACT: Contract = Contract {
    about: ABOUT,
    strict_from: STRICT_FROM,
    kinds: KINDS,
};

#[must_use]
pub fn contract_json() -> String {
    format!("{:#}\n", CONTRACT.to_json())
}

impl Contract {
    #[must_use]
    pub fn kind(&self, name: &str) -> Option<&KindSpec> {
        self.kinds.iter().find(|kind| kind.name == name)
    }

    #[must_use]
    pub fn to_json(&self) -> Value {
        let mut contract = Map::new();
        contract.insert("generated".to_owned(), Value::from(GENERATED));
        contract.insert("about".to_owned(), strings_json(self.about));
        contract.insert("strict_from".to_owned(), Value::from(self.strict_from));
        contract.insert(
            "kinds".to_owned(),
            Value::Object(
                self.kinds
                    .iter()
                    .map(|kind| (kind.name.to_owned(), kind.to_json()))
                    .collect(),
            ),
        );
        Value::Object(contract)
    }

    #[must_use]
    pub fn kind_problems(&self, line: &Value, legacy: bool) -> Vec<String> {
        let event = field(line, "event").map_or_else(|| "null".to_owned(), jq_text);
        let Some(kind) = field(line, "event")
            .and_then(Value::as_str)
            .and_then(|name| self.kind(name))
        else {
            return vec![format!("unknown event kind '{event}'")];
        };
        let article = article(&event);
        let mut problems = Vec::new();
        for (name, _) in kind.required {
            if !present(field(line, name)) {
                problems.push(format!("{event} needs {name}"));
            }
        }
        for set in kind.one_of {
            let count = set.iter().filter(|name| present(field(line, name))).count();
            let joined = set.join(" or ");
            if count == 0 {
                problems.push(format!("{article} {event} needs {joined}"));
            } else if count > 1 {
                let only = if set.len() == 2 {
                    "not both"
                } else {
                    "only one"
                };
                problems.push(format!("{article} {event} takes {joined}, {only}"));
            }
        }
        for (name, want) in kind.field_types() {
            let required = kind.required.iter().any(|(held, _)| *held == name);
            if let Some(value) = field(line, name).filter(|value| !required || present(Some(value)))
                && let Some(problem) = type_problems(name, want, value, legacy)
            {
                problems.push(problem);
            }
        }
        for (name, rules) in kind.field_when {
            if field(line, name).is_none() {
                continue;
            }
            for (on, values) in *rules {
                let held = field(line, on);
                if !values
                    .iter()
                    .any(|value| held.and_then(Value::as_str) == Some(*value))
                {
                    let shown = held.map_or_else(|| "null".to_owned(), Value::to_string);
                    problems.push(format!(
                        "{article} {event}'s {name} is only for {on} {}, not {shown}",
                        values.join(" or ")
                    ));
                }
            }
        }
        problems
    }

    #[must_use]
    pub fn append_problems(&self, line: &Value, writer: &str) -> Vec<String> {
        let basic = line_problems(line);
        if !basic.is_empty() {
            return basic;
        }
        if APPENDED_FIELDS.iter().any(|name| line.get(name).is_some()) {
            return vec![APPENDED_FIELDS_REFUSAL.to_owned()];
        }
        let event = field(line, "event").map_or_else(|| "null".to_owned(), jq_text);
        if line.get(ACT_KEY_FIELD.0).is_some() && !ACT_KEY_KINDS.contains(&event.as_str()) {
            return vec![format!(
                "{event} takes no act_key: teamd writes it on a word's kind and on an item's open and close alone"
            )];
        }
        let kind = self.kind(&event);
        let writers = kind.map_or(&[][..], KindSpec::writers);
        if !writers.is_empty() && !writers.contains(&writer) {
            return vec![format!(
                "{event} events are written by {}, not {writer}",
                writers.join(" or ")
            )];
        }
        let article = article(&event);
        let field_writers: Vec<String> = kind
            .map_or(&[][..], |kind| kind.field_writers)
            .iter()
            .filter(|(name, only)| line.get(name).is_some() && *only != writer)
            .map(|(name, only)| {
                format!("{article} {event}'s {name} is written by {only}, not {writer}")
            })
            .collect();
        if !field_writers.is_empty() {
            return field_writers;
        }
        self.kind_problems(line, false)
    }

    #[must_use]
    pub fn check_problems(&self, line: &Value) -> Vec<String> {
        let basic = line_problems(line);
        if !basic.is_empty() {
            return basic;
        }
        match field(line, "ts").and_then(Value::as_str) {
            Some(ts) if ts >= self.strict_from => self.kind_problems(line, line.get("v").is_none()),
            Some(_) | None => Vec::new(),
        }
    }
}

#[must_use]
pub fn line_problems(line: &Value) -> Vec<String> {
    let Value::Object(object) = line else {
        return vec!["not a JSON object".to_owned()];
    };
    let mut problems: Vec<String> = ["ts", "task", "event"]
        .iter()
        .filter(|key| !object.contains_key(**key))
        .map(|key| format!("missing {key}"))
        .collect();
    if let Some(ts) = object.get("ts")
        && !ts
            .as_str()
            .is_some_and(|text| crate::time::utc(text).is_some())
    {
        problems.push("ts must be a UTC time like 2026-10-22T01:00:00Z".to_owned());
    }
    let event = object.get("event").and_then(Value::as_str);
    let team_kind = event.is_some_and(|event| TEAM_KINDS.contains(&event));
    let either_kind = event.is_some_and(|event| TEAM_OR_TASK_KINDS.contains(&event));
    if let Some(task) = object.get("task") {
        let text = task.as_str();
        if text == Some(TEAM_TASK) {
            if !team_kind && !either_kind {
                problems.push(format!(
                    "task must look like T<n>: {TEAM_TASK} is only for {}",
                    TEAM_KINDS
                        .iter()
                        .chain(TEAM_OR_TASK_KINDS)
                        .copied()
                        .collect::<Vec<_>>()
                        .join(", ")
                ));
            }
        } else if !text.is_some_and(task_id) {
            problems.push("task must look like T<n>".to_owned());
        } else if let Some(event) = object.get("event").and_then(Value::as_str)
            && team_kind
        {
            problems.push(format!(
                "{event} is the team's, not a task's: its task must be {TEAM_TASK}"
            ));
        }
    }
    if let Some(event) = object.get("event")
        && !event.as_str().is_some_and(|name| !name.is_empty())
    {
        problems.push("event must be a kind's name".to_owned());
    }
    problems
}

#[must_use]
pub fn type_problems(name: &str, want: FieldType, value: &Value, legacy: bool) -> Option<String> {
    match want {
        FieldType::OneOf(choices) => {
            (!choices.iter().any(|choice| value.as_str() == Some(*choice)))
                .then(|| format!("{name} must be one of {}", choices.join(", ")))
        }
        FieldType::Numbers => match value {
            Value::Array(items) => {
                let bad: Vec<&Value> = items.iter().filter(|item| !whole_number(item)).collect();
                let tolerated = legacy && bad.iter().all(|item| whole_number_string(item));
                (!bad.is_empty() && !tolerated).then(|| {
                    let shown: Vec<String> = bad.iter().map(|item| item.to_string()).collect();
                    format!(
                        "{name} must be a list of whole numbers, got {}",
                        shown.join(", ")
                    )
                })
            }
            Value::Null
            | Value::Bool(_)
            | Value::Number(_)
            | Value::String(_)
            | Value::Object(_) => Some(format!(
                "{name} must be a list of whole numbers, got {}",
                JqType::of(value).noun()
            )),
        },
        FieldType::Id => {
            let words = "must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got";
            match value {
                Value::Object(_) => DoorRef::read(value)
                    .is_err()
                    .then(|| format!("{name} {words} an object that is not one")),
                Value::Null
                | Value::Bool(_)
                | Value::Number(_)
                | Value::String(_)
                | Value::Array(_) => Some(format!("{name} {words} {}", JqType::of(value).noun())),
            }
        }
        FieldType::Digits => {
            let words = "must be a whole number written in digits, got";
            match value {
                Value::String(text) => (!crate::ids::digits(text))
                    .then(|| format!("{name} {words} a string that is not one")),
                Value::Null
                | Value::Bool(_)
                | Value::Number(_)
                | Value::Array(_)
                | Value::Object(_) => Some(format!("{name} {words} {}", JqType::of(value).noun())),
            }
        }
        FieldType::String => plain(name, JqType::String, value),
        FieldType::Number => plain(name, JqType::Number, value),
        FieldType::Array => plain(name, JqType::Array, value),
        FieldType::Object => plain(name, JqType::Object, value),
        FieldType::Boolean => plain(name, JqType::Boolean, value),
    }
}

fn plain(name: &str, wanted: JqType, value: &Value) -> Option<String> {
    let held = JqType::of(value);
    (held != wanted).then(|| format!("{name} must be {}, got {}", wanted.noun(), held.noun()))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum JqType {
    Null,
    Boolean,
    Number,
    String,
    Array,
    Object,
}

impl JqType {
    fn of(value: &Value) -> Self {
        match value {
            Value::Null => JqType::Null,
            Value::Bool(_) => JqType::Boolean,
            Value::Number(_) => JqType::Number,
            Value::String(_) => JqType::String,
            Value::Array(_) => JqType::Array,
            Value::Object(_) => JqType::Object,
        }
    }

    fn noun(self) -> &'static str {
        match self {
            JqType::Null => "null",
            JqType::Boolean => "a boolean",
            JqType::Number => "a number",
            JqType::String => "a string",
            JqType::Array => "a list",
            JqType::Object => "an object",
        }
    }
}

#[must_use]
pub fn whole_number(value: &Value) -> bool {
    value.as_u64().is_some()
}

#[must_use]
pub fn whole_number_string(value: &Value) -> bool {
    value
        .as_str()
        .is_some_and(|text| text.len() <= 15 && crate::ids::digits(text))
}

fn field<'line>(line: &'line Value, name: &str) -> Option<&'line Value> {
    line.get(name).filter(|value| !value.is_null())
}

fn present(value: Option<&Value>) -> bool {
    value.is_some_and(|value| !value.is_null() && value.as_str() != Some(""))
}

fn article(event: &str) -> &'static str {
    if event.starts_with(['a', 'e', 'i', 'o', 'u']) {
        "an"
    } else {
        "a"
    }
}

fn jq_text(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::Array(_) | Value::Object(_) => {
            value.to_string()
        }
    }
}

fn task_id(text: &str) -> bool {
    text.strip_prefix('T').is_some_and(|number| {
        number.starts_with(['1', '2', '3', '4', '5', '6', '7', '8', '9'])
            && number.bytes().all(|byte| byte.is_ascii_digit())
    })
}

const ABOUT: &[&str] = &[
    "The ledger contract: every event kind in ledger.jsonl, the script that writes it (or the list of scripts that do), and its fields.",
    "Each field's type is string, number, array (a list), numbers (a list of whole numbers, 0 or more), object, boolean, id (a door's reference: the object {\"door\": <its door's name, discord>, \"id\": <its id, for discord a string of digits>}, which teamd reads from a version 0 or 1 line's string of digits or whole number) or digits (any other whole number kept as a string of digits, as a GitHub run or job id is), or a list of the strings it may be.",
    "Every line has ts (UTC, like 2026-10-22T01:00:00Z), task (T<n>) and event; note (a string) is allowed on every kind, and other fields are allowed.",
    "A kind marked inbox changes what waits on Daniel or how it ranks (an ask, an answer, a stop of merges or its giving back, a plan's approval, a PR, its review or merge, a close, a worker's done, a ticket done, an interview conversation, a walk's start or stop, a park or its end), so teamd runs bin/lib/inbox-rules again after one is appended, before it next answers list_inbox, and writes waiting.md; bin/lib/inbox-rules' header names the kinds it runs again on, a launch among them, since a launch also moves the counts (past an ask, onto a ready ticket, ending a park on another task) though it is not marked.",
    "A kind's field_writers names the one script that may append a line holding each field it lists, among the kind's writers; the others append the kind without it.",
    "A kind with push true records Daniel's word or an outside fact, so the script that appends it commits the ledger and pushes it to the team home's origin at once (ledger_push), not at the next checkpoint.",
    "A kind's field_when names, for each field it lists, the values another field must hold for a line to carry it, as {\"message\": {\"role\": [\"ops\"]}}: a line holding the field with any other value there is refused.",
    "A kind's one_of lists sets of fields of which a line carries exactly one, as [[\"text\", \"chars\"]]: a line holding none of a set (an empty string counting as none), or more than one, is refused.",
    "Lines from strict_from on must meet their kind's fields; earlier lines are legacy and only need ts, task and event.",
    "Legacy lines keep shapes no kind has now: closes by hand with no lists, and plan-ready, which is not a kind, since a planner's report is done and a plan put to Daniel is asked.",
    TEAM_ABOUT,
    CHAIN_ABOUT,
    WIRE_ABOUT,
    REPORT_ID_ABOUT,
    ACT_KEY_ABOUT,
    READ_BY,
];

const KINDS: &[KindSpec] = &[
    KindSpec {
        name: "opened",
        writer: Writers::One("team-open"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "story is the backlog story the task builds (team-open --story), which team-merge marks done; builder_model is the task's builder model, on which team-worker launches every builder of the task, in each of its projects' worktrees, until a builder launched on --model switches it: team-open --builder-model's, absent on a task opened since 2026-11-24 without it, whose builders take models.toml's line, the config's word, at each launch; default (none named: the same) on one opened from 2026-11-17 with neither it nor a registry builder line, a named model on one opened then with a registry builder line; absent on a task opened before 2026-11-17, whose builders take the model of its latest builder launch when that one was on a named --model or logged a model with no model_from, else the config's line at each launch; builder_setup is the setup the task draws in the trial of builder setups (sonnet, opus or lead), its builder_model then sonnet for sonnet and opus for the two others, so that every relaunch follows it, absent on a task opened outside a trial; caused_by is what caused the bug the task fixes: the drawn task whose merged work did, T<n>, with :base when it broke the base branch or :production when it broke production, or none, for every cause that is no drawn task, or unknown, for one nobody has found yet, which a trial event of act cause on the trial's task corrects; message and channel, on a task of the path topic or optimize alone, are door's references to Daniel's message asking for the task and the channel it is in (#assistant or a thread under it, or #coordinator for an optimize task), which team-open read from Discord, a topic's held to TOPIC_REQUEST_MAX_AGE, so no other task's open may name the same message",
        ),
        required: &[
            ("project", FieldType::String),
            ("path", FieldType::String),
            ("type", FieldType::String),
            ("title", FieldType::String),
            ("branch", FieldType::String),
            ("base", FieldType::String),
            ("base_sha", FieldType::String),
            ("worktree", FieldType::String),
        ],
        optional: &[
            ("story", FieldType::String),
            ("builder_model", FieldType::String),
            (
                "builder_setup",
                FieldType::OneOf(&["sonnet", "opus", "lead"]),
            ),
            ("caused_by", FieldType::String),
            ("message", FieldType::Id),
            ("channel", FieldType::Id),
        ],
        field_writers: &[],
        field_when: &[
            ("message", &[("path", &["topic", "optimize"])]),
            ("channel", &[("path", &["topic", "optimize"])]),
        ],
        one_of: &[],
    },
    KindSpec {
        name: "worktree-added",
        writer: Writers::One("team-open"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "team-open --add, or team-open --ticket with ticket, the two-digit number of the ticket the worktree is given to, branch its ticket branch <task branch>--NN, base the task branch and base_sha the task branch's tip it was cut from",
        ),
        required: &[
            ("project", FieldType::String),
            ("branch", FieldType::String),
            ("base", FieldType::String),
            ("base_sha", FieldType::String),
            ("worktree", FieldType::String),
        ],
        optional: &[("ticket", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "conversation",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: None,
        required: &[("conversation", FieldType::Id)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "interview-conversation",
        writer: Writers::One("teamd"),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "team conversation open --interview or --topic: conversation, a door's reference to the task's thread under the interview channel, where a planner interviews Daniel, or a topic task's under the topic channel (TOPIC_CHANNEL), where its topic session talks with them",
        ),
        required: &[("conversation", FieldType::Id)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "launch",
        writer: Writers::One("team-worker"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "request is the link to Daniel's message, on an ops launch, and message a door's reference to it, a message no other ops launch ran on (team-worker refuses one that did), which only an ops launch carries; category is the session's category in the team home's models.toml (sops/models.md): its role's, a template's (reviewer.rereview) or a resumed brief's, absent on a launch from before 2026-11-24; model is the model the session was launched on, and model_from where it came from: task (a builder's, its task's builder model, which the latest of the opened event and the task's builder launches decides: its builder_model unless default, a launch's model from launch or task, none after any other launch or one from before 2026-11-17 with no model), launch (team-worker --model; a builder's becomes its task's builder model), config (the line of models.toml for its category, the most specific that names a model), registry (the project's models in the registry, on a launch from before 2026-11-24), each passed as claude --model, settings (no --model passed, when nothing above names one: an ANTHROPIC_MODEL in its settings' env, else their model key, logged as written, an alias such as opus as much as a model id; the launching process's environment and managed settings are not read) or default (none of them: Claude Code's own default, model default); the models a session's replies ran on are in its transcript, which team-tokens reads as reply_models; effort is the effort the session was launched on, and effort_from where it came from: config (its models.toml line's, passed as claude --effort), settings (none passed: a CLAUDE_CODE_EFFORT_LEVEL in its settings' env, else their modelSettings' effortLevel for the model, else their effortLevel) or default (none of them), both absent on a launch from before 2026-11-24; subagent_model and subagent_effort are its line's choice for its subagents, given in its settings' env as CLAUDE_CODE_SUBAGENT_MODEL and CLAUDE_CODE_SUBAGENT_EFFORT, absent when no line names them; model_from absent on a launch from before 2026-11-17, and model too on one of those that named none, whose model was the settings' or the default; brief is the file name without .md of the first brief*.md the prompt names directly under the task's tasks/T<n>/, absent when it names none there; template is the template team-brief rendered that brief from, as its record brief-<name>.json beside it names it (verify for a verify, whose brief is named rereview-<k>), absent with no brief, with no record or one naming none, and on a launch from before 2026-11-12; autocompact is the auto-compaction window the builder launched with (team-worker passes it as claude --autocompact), the builders' window of bin/lib/context-mark.sh, where an earlier launch logged the context mark or, in the builders' autocompaction trial, its arm's window, absent on a launch from before T615's merge and on every other role; autocompact_arm is the arm of that trial the builder ran in, which only a launch made during the trial carries; admission is the id of the capacity admission the launch was made on (team-capacity admit's first line), absent on T0, ops and a launch from before 2026-11-11; past_ask is the ids of the open asks the launch went past (team-worker --past-ask), which then park nothing, absent when it names none; ticket is the two-digit number of the ticket whose ticket worktree a builder launched in (team-open --ticket's), its session named T<n>-builder-NN and its branch the ticket branch, absent in a task worktree; rescue is true on the fresh builder that takes over a task after two failed fix rounds, absent on any other launch; tickets is the number of ticket files the task's plan had when the builder launched, 0 for none, absent on a launch from before the trial of builder setups",
        ),
        required: &[
            ("role", FieldType::OneOf(Role::CHOICES)),
            ("session", FieldType::String),
            ("worktree", FieldType::String),
            ("toolkits", FieldType::Array),
        ],
        optional: &[
            ("project", FieldType::String),
            ("branch", FieldType::String),
            ("machine", FieldType::String),
            ("category", FieldType::String),
            ("model", FieldType::String),
            (
                "model_from",
                FieldType::OneOf(&[
                    "task", "launch", "config", "registry", "settings", "default",
                ]),
            ),
            ("effort", FieldType::String),
            (
                "effort_from",
                FieldType::OneOf(&["config", "settings", "default"]),
            ),
            ("subagent_model", FieldType::String),
            ("subagent_effort", FieldType::String),
            ("request", FieldType::String),
            ("message", FieldType::Id),
            ("brief", FieldType::String),
            ("template", FieldType::String),
            ("admission", FieldType::String),
            ("past_ask", FieldType::Array),
            ("ticket", FieldType::String),
            ("autocompact", FieldType::String),
            ("autocompact_arm", FieldType::String),
            ("rescue", FieldType::Boolean),
            ("tickets", FieldType::Number),
        ],
        field_writers: &[],
        field_when: &[
            ("message", &[("role", &["ops"])]),
            ("ticket", &[("role", &["builder"])]),
            ("autocompact", &[("role", &["builder"])]),
            ("autocompact_arm", &[("role", &["builder"])]),
            ("rescue", &[("role", &["builder"])]),
            ("tickets", &[("role", &["builder"])]),
        ],
        one_of: &[],
    },
    KindSpec {
        name: "worktree-returned",
        writer: Writers::One("team-close"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "ticket, the two-digit number of a ticket worktree's ticket, absent for the task's own worktree in project",
        ),
        required: &[
            ("project", FieldType::String),
            ("worktree", FieldType::String),
        ],
        optional: &[("branch", FieldType::String), ("ticket", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "closed",
        writer: Writers::One("team-close"),
        inbox: true,
        push: true,
        retired: None,
        about: Some(
            "a legacy task's lists are empty; the hand-written legacy closes before strict_from have none; conversations: door's references to the task's conversations (its conversation and interview conversation), which the close leaves to the archive's rule (bin/lib/threads.sh), absent for a task with none and on the closes from before the rule",
        ),
        required: &[
            ("archive", FieldType::Array),
            ("returned", FieldType::Array),
            ("kept", FieldType::Array),
        ],
        optional: &[("conversations", FieldType::Array)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merged",
        writer: Writers::One("team-merge"),
        inbox: true,
        push: true,
        retired: None,
        about: Some(
            "approval: default, a merge on its gates, and on older lines the word it merged on too: head (a merge-approved of the PR at its head), plan (a merge-preapproved of its project) or standing (Daniel's merge-standing), each retired; carried and delegation, on older lines alone: the full sha of the head of a per-head word carried through the branch's own commits, and the door's reference to the message of Daniel's standing merge word; by, message and channel name Daniel's message that approved the plan, door's references to it and its channel, or on a plan the coordinator approved, by says so with the approval's time and the two are left out; a merge the queue landed while no team-merge waited is logged by the next run, and when a gate no longer holds then, by names the queued event it stood on and message and channel are left out, on an older line approval too; phases_left: the phases of the task with a ticket not done when the PR merged, from team-tickets, [] when every ticket was done, absent for a task with no tickets, whose tickets could not be read, or that is a small one with no approved ticket plan (its latest plan-approved names no spec.md, or the spec.md is its builder's own: a builder launched before any approval named one, and no planner ever), whose PR is its whole scope; a non-empty list makes the task a merged part (bin/lib/lifecycle.json), whose next phase is still to build; check_run: the id of the reviewer App's agent-review check run on the head, on a project whose agent-review the reviewer App posts",
        ),
        required: &[
            ("pr", FieldType::Number),
            ("merge", FieldType::String),
            ("head", FieldType::String),
            ("by", FieldType::String),
        ],
        optional: &[
            ("project", FieldType::String),
            ("branch", FieldType::String),
            ("message", FieldType::Id),
            ("channel", FieldType::Id),
            ("url", FieldType::String),
            ("local_checks", FieldType::Array),
            (
                "approval",
                FieldType::OneOf(&["head", "default", "plan", "standing"]),
            ),
            ("carried", FieldType::String),
            ("delegation", FieldType::Id),
            ("phases_left", FieldType::Numbers),
            ("check_run", FieldType::Number),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "queued",
        writer: Writers::One("team-merge"),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "team-merge put the PR in its base's merge queue, or found it there with no queued of it standing, and waits on it with team-land: url is the PR's; head the full sha it enqueued, the head the word and the checks held for; it stands until a later dequeued or merged of the url",
        ),
        required: &[("url", FieldType::String), ("head", FieldType::String)],
        optional: &[("project", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "dequeued",
        writer: Writers::One("team-merge"),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "the merge queue dropped the PR unmerged, team-merge or team-land took it out, it never joined, or its queued stood for a PR found in no queue or merged at another head: url is the PR's; head the full sha that was enqueued, the standing queued's when team-merge ends one for a PR that left the queue unwatched; reason GitHub's reason for the removal or why it was not enqueued, as team-land gives it, or team-merge's own: the reasons it refused the merge on, or how it found the PR out of the queue; failed the failures team-ci-wait classed on the dropped trial commit, each {name, class, kind, link, step, and source on a rules failure}, the first five as a ci event carries them, absent when it classed none",
        ),
        required: &[
            ("url", FieldType::String),
            ("head", FieldType::String),
            ("reason", FieldType::String),
        ],
        optional: &[("failed", FieldType::Array)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "trial-unmarked",
        writer: Writers::One("team-land"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "team-land, run by team-merge T<n>, has not posted agent-review on the merge queue's trial commit of the PR for 10 minutes of looks with one reason: url is the PR's; head the full sha it lands; trial the trial commit's full sha; reason the reason line team-merge --holds or the poster gave at the latest look; since the UTC time of the first look of that trial commit with that step, exit and reason; checks what one look at the trial commit's other checks showed (team-ci-wait --merge-group --look --no-agent-review): passed, pending, failed or unknown; logged once a trial commit, after 10 minutes of looks with one reason, and once more with checks passed when a later look first shows them so; team-sweep's trial-unmarked finding reads the latest one of a PR standing in the queue",
        ),
        required: &[
            ("url", FieldType::String),
            ("head", FieldType::String),
            ("trial", FieldType::String),
            ("reason", FieldType::String),
            ("since", FieldType::String),
            (
                "checks",
                FieldType::OneOf(&["passed", "pending", "failed", "unknown"]),
            ),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "trial-marked",
        writer: Writers::One("team-land"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "team-land posted agent-review on a trial commit of the PR after it logged trial-unmarked, on that trial commit or on the next one the queue rebuilt the entry onto: url is the PR's; head the full sha it lands; trial the full sha of the trial commit posted on; it ends the standing of every trial-unmarked of the url before it",
        ),
        required: &[
            ("url", FieldType::String),
            ("head", FieldType::String),
            ("trial", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "trial",
        writer: Writers::One("team-log"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "one event of the trial of builder setups, all of them on one research task: act started opens it, for 7 days of draws; dropped takes setup out of the draw; extended gives 7 days more from its own ts; ended closes it on setup, the one kept; each of these four is Daniel's word, message their message's id; cause sets or corrects the cause of one bug, bug its task, T<n>, and cause what an opened's caused_by takes, the latest one of a bug counting",
        ),
        required: &[(
            "act",
            FieldType::OneOf(&["started", "dropped", "extended", "ended", "cause"]),
        )],
        optional: &[
            ("message", FieldType::Id),
            ("setup", FieldType::OneOf(&["sonnet", "opus", "lead"])),
            ("bug", FieldType::String),
            ("cause", FieldType::String),
        ],
        field_writers: &[],
        field_when: &[
            ("setup", &[("act", &["dropped", "ended"])]),
            ("bug", &[("act", &["cause"])]),
            ("cause", &[("act", &["cause"])]),
        ],
        one_of: &[],
    },
    KindSpec {
        name: "history-rewritten",
        writer: Writers::One("team-clean-messages"),
        inbox: false,
        push: false,
        retired: None,
        about: None,
        required: &[
            ("branch", FieldType::String),
            ("old_head", FieldType::String),
            ("head", FieldType::String),
        ],
        optional: &[("project", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "gate-lane-cleared",
        writer: Writers::One("team-clean-messages"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "the branch's ref was deleted from the gate's mirror after a rewrite; head, the mirror's head it held; tag, the mirror's ref that keeps it",
        ),
        required: &[
            ("branch", FieldType::String),
            ("head", FieldType::String),
            ("tag", FieldType::String),
        ],
        optional: &[("project", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "caught-up",
        writer: Writers::One("team-catch-up"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "url is the PR's; from, the reviewed head whose review the merge stands on, the merge made onto it or onto an earlier catch-up of it; head, that merge, pushed as the PR's head; base, the base's commit it merged; all full shas",
        ),
        required: &[
            ("url", FieldType::String),
            ("from", FieldType::String),
            ("head", FieldType::String),
            ("base", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "done",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "a worker's report; an ops session's carries report_chars, its report's length in characters, never its text, and relay, a door's reference to the coordinator's message that relayed it; a reviewer's that teamd appends from a verdict report carries review, the review it reports as teamd checked it (verdict, head, findings, and change, before, design, guarded, widening, checks and memory when given), and target, the verdict report's target as sent",
        ),
        required: &[("role", FieldType::String), ("session", FieldType::String)],
        optional: &[
            ("report", FieldType::String),
            ("report_chars", FieldType::Number),
            ("relay", FieldType::Id),
            ("review", FieldType::Object),
            ("target", FieldType::String),
            REPORT_ID_FIELD,
            REPORT_KIND_FIELD,
            REPORT_SESSION_FIELD,
        ],
        field_writers: &[
            ("review", "teamd"),
            ("target", "teamd"),
            (REPORT_ID_FIELD.0, "teamd"),
            (REPORT_KIND_FIELD.0, "teamd"),
            (REPORT_SESSION_FIELD.0, "teamd"),
        ],
        field_when: &[
            ("report_chars", &[("role", &["ops"])]),
            ("relay", &[("role", &["ops"])]),
            ("review", &[("role", &["reviewer"])]),
            ("target", &[("role", &["reviewer"])]),
        ],
        one_of: &[],
    },
    KindSpec {
        name: "ticket-done",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "head is the task branch's tip a ticket landed as, which team-next logs through team-log only when it integrated the ticket from its ticket worktree, absent for a ticket built in the task worktree and for one in a ticket worktree not integrated, as while the task branch takes none of its phase (team-tickets reads that one built while the worktree is open); pr is the url of the builder's PR that carried the ticket, logged by teamd from the builder's pr report before that pr for each ticket of the PR's phase that is neither done, built nor running and has no box left open, its commits the PR's head",
        ),
        required: &[("ticket", FieldType::String), ("commits", FieldType::Array)],
        optional: &[
            ("repo", FieldType::String),
            ("head", FieldType::String),
            ("pr", FieldType::String),
            REPORT_ID_FIELD,
            REPORT_KIND_FIELD,
            REPORT_SESSION_FIELD,
        ],
        field_writers: REPORT_WRITERS,
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "question",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a worker's question; an ops session's carries chars, its length in characters, never its text, and message, a door's reference to the question's first message in the task's conversation when team ask put it to Daniel",
        ),
        required: &[("role", FieldType::String)],
        optional: &[
            ("text", FieldType::String),
            ("chars", FieldType::Number),
            ("message", FieldType::Id),
            REPORT_ID_FIELD,
            REPORT_KIND_FIELD,
            REPORT_SESSION_FIELD,
        ],
        field_writers: REPORT_WRITERS,
        field_when: &[("chars", &[("role", &["ops"])])],
        one_of: &[&["text", "chars"]],
    },
    KindSpec {
        name: "asked",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "a decision put to Daniel, which parks the task by itself until it is answered (the fold adds its wait, cause ask); message: a door's reference to the question's first message in the task's conversation, which team inbox links; script and sha256: a script Daniel is asked to OK and its sha256sum, which the question names, logged together by teamd for team ask --script, their one writer, which team-run-approved runs only once Daniel's latest answer to the ask, read back from Discord, plainly approves it, as team word approves judges it, or, when that answered names an item, has a part with that number, every such part plainly approving it, and only while the file hashes the same; tickets: the two-digit tickets the ask holds (team ask --tickets), so that until it is answered it refuses only the launches of those tickets' builders, and parks the task only while none of its work is unfinished, where an ask with none holds the whole task",
        ),
        required: &[("id", FieldType::String), ("text", FieldType::String)],
        optional: &[
            ("message", FieldType::Id),
            ("script", FieldType::String),
            ("sha256", FieldType::String),
            ("tickets", FieldType::Array),
        ],
        field_writers: &[("script", "teamd"), ("sha256", "teamd")],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "answered",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: true,
        push: true,
        retired: None,
        about: Some(
            "Daniel's answer to the asked of its id; message: a door's reference to the message teamd read it from and verified for team answer, its one writer, never logged twice for one ask; item: the waiting list's number Daniel's message answered it by, logged by teamd for team answer --item alone",
        ),
        required: &[("id", FieldType::String), ("answer", FieldType::String)],
        optional: &[
            ("message", FieldType::Id),
            ("item", FieldType::Number),
            ACT_KEY_FIELD,
        ],
        field_writers: &[("item", "teamd"), ("message", "teamd"), ACT_KEY_WRITER],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "handoff",
        writer: Writers::One("team-assistant"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a hand-off between the assistant and the coordinator that names the task (team-assistant send --task, and answer of such a hand-off while the task is open or with --task): id its H<n>, kind its kind, from its sender, state sent when it is sent and answered when its recipient answers it; the hand-off itself is the team home's assistant/handoffs/H<n>.md and its line in assistant/handoffs.jsonl",
        ),
        required: &[
            ("id", FieldType::String),
            (
                "kind",
                FieldType::OneOf(&[
                    "task",
                    "decision",
                    "research",
                    "note",
                    "walkthrough",
                    "spike",
                ]),
            ),
            ("from", FieldType::OneOf(&["assistant", "coordinator"])),
            ("state", FieldType::OneOf(&["sent", "answered"])),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "ran",
        writer: Writers::One("team-run-approved"),
        inbox: false,
        push: true,
        retired: None,
        about: Some(
            "an approved script run once its ask was answered: id the asked naming it, exit its exit code; its output is in the machine's ${XDG_STATE_HOME:-~/.local/state}/agent-team/runs/T<n>/<id>.log, never in the records",
        ),
        required: &[("id", FieldType::String), ("exit", FieldType::Number)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "pre-merge-check",
        writer: Writers::One("team-merge"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a PR's own check, listed in its body, run by team-merge in a fresh detached worktree of head before it merges that head: exit its exit code, 124 a timeout that TERM ended; its log is in the machine's ${XDG_CACHE_HOME:-~/.cache}/agent-team/pre-merge/, never in the records",
        ),
        required: &[
            ("url", FieldType::String),
            ("head", FieldType::String),
            ("command", FieldType::String),
            ("exit", FieldType::Number),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "plan-approved",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: true,
        push: true,
        retired: None,
        about: Some(
            "the task's plan approved by Daniel, with ask the asked it answers and message a door's reference to their message, which team-log requires of every new line of theirs and teamd appends for team word log once its verifier read it back, or by the coordinator, with neither; plan each file approved, the team home's tasks/T<n>/plan.md and the task directory's spec.md and scope.txt (plan_files in bin/lib/team.sh), to its sha256, and scope scope.txt's lines, both written by team-log itself; a line with no plan is from before T276, read as the coordinator's whatever its by (plan_approval in bin/lib/ledger.jq); it stands until a later plan-approval-withdrawn; parallel the approved cap on the tickets of each phase that build at once, one from 1 to 3 per phase in phase order joined by commas (2, 2,1), the last holding for any later phase, and with none every phase builds one ticket at a time",
        ),
        required: &[("by", FieldType::OneOf(&["Daniel", "coordinator"]))],
        optional: &[
            ("ask", FieldType::String),
            ("message", FieldType::Id),
            ("plan", FieldType::Object),
            ("scope", FieldType::Array),
            ("parallel", FieldType::String),
            ACT_KEY_FIELD,
        ],
        field_writers: &[("message", "teamd"), ACT_KEY_WRITER],
        field_when: &[
            ("ask", &[("by", &["Daniel"])]),
            ("message", &[("by", &["Daniel"])]),
        ],
        one_of: &[],
    },
    KindSpec {
        name: "plan-approval-withdrawn",
        writer: Writers::One("team-log"),
        inbox: true,
        push: true,
        retired: None,
        about: Some(
            "Daniel withdrew the task's standing plan approval in message, a door's reference, which stops its build until the plan is approved again; team-log takes whatever message it names, since it only stops work",
        ),
        required: &[("message", FieldType::Id)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "paused",
        writer: Writers::List(&["team-log", "team-worker", "team-timers", "teamd"]),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a worker's or the task's work paused; team-timers logs one with cause limit and no role, its since the reading's time, on each open task with unfinished work when the account's week of usage runs out; cause: why, a cause bin/lib/lifecycle.json gives paused, which team-log requires of every new line it logs; role and session: the paused worker's, when the line names one; brief: on team-worker's own refusal of a launch (cause room, or limit for one refused for the week, its role the launch's), the brief the refused launch named; since: when the park began, when it is logged after the fact; work_left: on a worker's answer to its STOW (cause stow), false when nothing of its work was left; absent, or on a line below version 7, the worker had work left",
        ),
        required: &[("reason", FieldType::String)],
        optional: &[
            (
                "cause",
                FieldType::OneOf(&[
                    "worker",
                    "room",
                    "stow",
                    "coordinator-hold",
                    "offline",
                    "limit",
                    "machine",
                    "shutdown",
                ]),
            ),
            ("role", FieldType::String),
            ("session", FieldType::String),
            ("brief", FieldType::String),
            ("since", FieldType::String),
            ("work_left", FieldType::Boolean),
            REPORT_ID_FIELD,
            REPORT_KIND_FIELD,
            REPORT_SESSION_FIELD,
        ],
        field_writers: &[
            ("work_left", "teamd"),
            (REPORT_ID_FIELD.0, "teamd"),
            (REPORT_KIND_FIELD.0, "teamd"),
            (REPORT_SESSION_FIELD.0, "teamd"),
        ],
        field_when: &[("work_left", &[("cause", &["stow"])])],
        one_of: &[],
    },
    KindSpec {
        name: "blocked",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "a worker stopped by an obstacle; it stands until a launch or a resumed id= or all=true ends it, by its cause's rules in bin/lib/lifecycle.json (a worker's block that names its role only at a launch of that role), an old line with no cause as before; cause: why, a cause bin/lib/lifecycle.json gives blocked, task when on names a task, else worker unless given; role and session: the blocked worker's, when the line names one; since: when the park began, when it is logged after the fact",
        ),
        required: &[("reason", FieldType::String)],
        optional: &[
            ("cause", FieldType::OneOf(&["task", "worker", "denial"])),
            ("role", FieldType::String),
            ("session", FieldType::String),
            ("since", FieldType::String),
            REPORT_ID_FIELD,
            REPORT_KIND_FIELD,
            REPORT_SESSION_FIELD,
        ],
        field_writers: REPORT_WRITERS,
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "denied",
        writer: Writers::List(&[
            "team-log",
            "denial-log",
            "content-scan",
            "reply-scan",
            "teamd",
        ]),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a denial the worker went past (a permission rule, a hook, auto mode): what was denied and why, and the way it took when its message names one; it parks nothing and clears nothing, and team-time and team-retro count it as a denial; a denial that stops the work is a blocked; denial-log, every worker's PermissionDenied hook, logs each denial auto mode makes, what the tool's name and why the rule's bracketed label or no verdict, never the tool's input; content-scan and reply-scan, the outbound content scanner's fronts, log each post they refuse on an open task, what the surface (a posting script's name, discord-reply or discord-edit) and why the outcome as the scanner's checks line words it, never the post's text",
        ),
        required: &[
            ("role", FieldType::String),
            ("what", FieldType::String),
            ("why", FieldType::String),
        ],
        optional: &[
            ("session", FieldType::String),
            ("way", FieldType::String),
            REPORT_ID_FIELD,
            REPORT_KIND_FIELD,
            REPORT_SESSION_FIELD,
        ],
        field_writers: REPORT_WRITERS,
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "held",
        writer: Writers::One("team-log"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "Daniel's hold on the task; cause: daniel-hold; message: a door's reference to Daniel's message saying so, or, for what they typed in the coordinator's session, to the coordinator's post of it, or to the thread when that post failed, which team-log requires of every new line; since: when the park began, when it is logged after the fact",
        ),
        required: &[("reason", FieldType::String)],
        optional: &[
            ("cause", FieldType::OneOf(&["daniel-hold"])),
            ("message", FieldType::Id),
            ("head", FieldType::String),
            ("since", FieldType::String),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "waiting",
        writer: Writers::List(&["team-log"]),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "a task parked on Daniel or something outside the team; it stands until a launch or a resumed id= or all=true ends it, but a wait on an ask, which only that ask's answered ends, an old line with no cause as before; cause: why, a cause bin/lib/lifecycle.json gives waiting, daniel when on is Daniel (any case), else outside unless given, and ask for a wait on an ask, whose id ask names, which an asked now parks by itself, so only old lines (team-ask's until T303) carry it; since: when the park began, when it is logged after the fact",
        ),
        required: &[("on", FieldType::String), ("reason", FieldType::String)],
        optional: &[
            ("cause", FieldType::OneOf(&["ask", "daniel", "outside"])),
            ("ask", FieldType::String),
            ("since", FieldType::String),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "resumed",
        writer: Writers::List(&["team-log", "team-timers", "teamd"]),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "ends standing parks, by bin/lib/lifecycle.json's causes: id, the park it ends (team-state's parks name each), Daniel's hold only with message, a door's reference to Daniel's message lifting it, which teamd appends for team word log once its verifier read it back, and an ask's wait never; all true, every park whose cause takes all; brief alone, the file name without .md of the brief the holder was sent, on a merge-base round, which holds team-sweep's merge-due, ends none; an old line with none of the three ended every park; team-timers appends one with id for each park it logged for the week's usage running out that still stands on an open task, once the week is back, with week_back true, which marks the line as the heartbeat's own, no one attending",
        ),
        required: &[],
        optional: &[
            ("id", FieldType::String),
            ("all", FieldType::Boolean),
            ("message", FieldType::Id),
            ("brief", FieldType::String),
            ("week_back", FieldType::Boolean),
            ACT_KEY_FIELD,
        ],
        field_writers: &[
            ("message", "teamd"),
            ("week_back", "team-timers"),
            ACT_KEY_WRITER,
        ],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "pr",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "head: the commit the PR's branch is at; on_pass: true where team-next logged the line on a review's pass rather than on a builder's report, since the PR's live head, the reviewed one, was not the head the ledger held for the PR, as after a round that reported review-ready; it moves the PR's head as any pr line does and ends no builder's launch, so it adds no round to a builder's lifetime and moves no end of it; absent on every other pr line",
        ),
        required: &[("url", FieldType::String), ("head", FieldType::String)],
        optional: &PR_OPTIONAL,
        field_writers: PR_FIELD_WRITERS,
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "review",
        writer: Writers::One("team-log"),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "verdict: findings whenever sent_back names a finding, whatever the reviewer's word, since a pass whose findings go back is not ready to merge (team-log logs it so); a review that counts no blocking, correctness, security or real-data finding is a pass, which team-log refuses as findings or with a sent_back; sent_back: the numbers of the findings sent back to the builder before the merge, each a blocking finding, a correctness, security or real-data note, or a plain note on a line the PR adds or changes, never one before lists; findings: the count of each kind, exactly blocking, correctness, security, real-data, note-change (plain notes on lines the PR adds or changes) and note-before (plain notes on code it did not change), each a whole number; change: the numbers of the plain notes on lines the PR adds or changes, each one not sent back queued as the task's review-notes follow-up; before: the numbers of the plain notes on code the PR did not change, each queued as a follow-up; design: the numbers of the plain notes that name a design smell, each in change or before, queued with the review's notes, held where the project's design_watch or notes_look is true, for the architecture review's triage or the notes look, and never sent back; empty or absent for none; user: the numbers of the plain notes about a fault a user of the product would hit, each in change or before and none in design, sent back as any plain note may be, and one not sent back queued as the task's user-notes follow-up in a project that sets notes_look; empty or absent for none; guarded: the guarded areas the reviewer found the change touching, each one of ci, migrations, deploy, permissions, secrets and guardrails (the team's own guards), the areas of bin/lib/guarded in its order, whose header says what each covers, empty for none; a review logged before T276 may name dependencies or settings, retired areas nothing holds a PR back for; widening: the numbers of the new findings that sit in what the last fix added for an earlier finding, so reverting that fix would end them, as a rereview marks them; empty for none; checks: the exact commands of the PR body's check boxes the reviewer read and passed, which team-merge runs on the word that merges the head; empty or absent for none; confirmed: the changed paths outside the approved plan's scope that the reviewer confirms the approved change needs, with the plan's goal and decisions as they are, each once as {path, reason} with a reason of one line: team-merge lets them through while this review stands for the head, unless it is a guard review; empty or absent for none; memory: the file in the task directory of the memories the reviewer added there for the coordinator to file in the project's memory at close, since the hook refuses a reviewer the memory directory; report: the id of the reviewer's verdict report the review was handed on from (team-next --report), whose done, appended by teamd under that report_id, names the reviewer's session and so the review's project; absent on a review from before reports",
        ),
        required: &[
            ("verdict", FieldType::OneOf(&["pass", "findings"])),
            ("head", FieldType::String),
        ],
        optional: &[
            ("agent_review", FieldType::String),
            ("sent_back", FieldType::Numbers),
            ("findings", FieldType::Object),
            ("change", FieldType::Numbers),
            ("before", FieldType::Numbers),
            ("design", FieldType::Numbers),
            ("user", FieldType::Numbers),
            ("guarded", FieldType::Array),
            ("widening", FieldType::Numbers),
            ("checks", FieldType::Array),
            ("confirmed", FieldType::Array),
            ("memory", FieldType::String),
            ("report", FieldType::String),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "gate-run",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "one per gate run, at its end: run is the gate's run id, head the commit it ran on, cause why it repeats an earlier run on the same PR, minutes each step's minutes as no-mistakes axi status --run prints them, approved the ids of the parks the builder approved itself in the run, each a kind its brief or the project's review rules name (team-time counts them), absent when it approved none",
        ),
        required: &[
            ("run", FieldType::String),
            ("head", FieldType::String),
            (
                "outcome",
                FieldType::OneOf(&["pushed", "red", "aborted", "stopped-green"]),
            ),
        ],
        optional: &[
            (
                "cause",
                FieldType::OneOf(&[
                    "review",
                    "notes",
                    "gate-finding",
                    "load",
                    "tooling",
                    "base-merge",
                    "other",
                ]),
            ),
            ("minutes", FieldType::Object),
            ("approved", FieldType::Array),
            REPORT_ID_FIELD,
            REPORT_KIND_FIELD,
            REPORT_SESSION_FIELD,
        ],
        field_writers: REPORT_WRITERS,
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "ci",
        writer: Writers::One("team-log"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "one per end of a wait on a PR's checks after a pass, and per findings round's look at them: url is the PR's; head the full sha waited on; outcome passed (the checks passed), failed (a failure of the PR's own), infrastructure (infrastructure failures with no rerun left), pending (team-ci-wait's 90-minute deadline) or conflict (the PR conflicts with its base, so no workflow ran its required checks: no failure of its checks, and the wait ends there until a new pass); failed each failure's {name, class, kind, link, step}, as team-ci-wait --json gives them, the roll-ups among them; look true for the findings round's look (team-ci-wait --look) on the head the round replaces, absent for a wait; checks_wait in bin/lib/ledger.jq reads the latest one of the head a pass waits on",
        ),
        required: &[
            ("url", FieldType::String),
            ("head", FieldType::String),
            (
                "outcome",
                FieldType::OneOf(&["passed", "failed", "infrastructure", "pending", "conflict"]),
            ),
        ],
        optional: &[("failed", FieldType::Array), ("look", FieldType::Boolean)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "ci-rerun",
        writer: Writers::One("team-log"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "one per rerun of a check that failed as infrastructure, made by the wait on a PR's checks after a pass: url is the PR's; head the full sha whose check it reran; check the check's name, by which checks_wait in bin/lib/ledger.jq lists the checks rerun on a head, since a rerun gives the job a new id; run the workflow run's id and job the job's, as GitHub gives them",
        ),
        required: &[
            ("url", FieldType::String),
            ("head", FieldType::String),
            ("check", FieldType::String),
            ("run", FieldType::Digits),
            ("job", FieldType::Digits),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-approved",
        writer: Writers::One("teamd"),
        inbox: true,
        push: true,
        retired: Some("T1093, since a PR merges once its gates pass (sops/merging.md)"),
        about: Some(
            "Retired (T1093): Daniel's word on the PR at url, at head, the full sha the ask named (a line without it held for any head; legacy lines name only the number), said in message; item, the waiting list's number the message answered by, in #coordinator; team-log refuses a new one, a merge asks for no word, and --check still passes the lines logged before",
        ),
        required: &[("url", FieldType::String), ("message", FieldType::Id)],
        optional: &[
            ("head", FieldType::String),
            ("item", FieldType::Number),
            ACT_KEY_FIELD,
        ],
        field_writers: &[ACT_KEY_WRITER],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-preapproved",
        writer: Writers::One("team-log"),
        inbox: false,
        push: true,
        retired: Some(
            "T276: a PR merges once its gates pass; Daniel stops merges with merge-default-withdrawn",
        ),
        about: Some(
            "Retired (T276): Daniel's plan-time word on the task's PR in project, an answer to the task's asked of id ask, over scope, the paths the plan might change; team-log refuses a new one, and the lines logged before are read only for history: each still settles the ask of its id (settles in bin/lib/ledger.jq) and puts a passing review in merging in team-time",
        ),
        required: &[
            ("project", FieldType::String),
            ("ask", FieldType::String),
            ("message", FieldType::Id),
            ("scope", FieldType::Array),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-preapproval-withdrawn",
        writer: Writers::One("team-log"),
        inbox: false,
        push: true,
        retired: Some(
            "T276: a PR merges once its gates pass; Daniel stops merges with merge-default-withdrawn",
        ),
        about: Some(
            "Retired (T276): Daniel withdrew the task's latest merge-preapproved of project, in message; team-log refuses a new one, and only team-time reads the lines logged before, for history",
        ),
        required: &[("project", FieldType::String), ("message", FieldType::Id)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-standing",
        writer: Writers::One("team-log"),
        inbox: false,
        push: true,
        retired: Some(
            "T276: a PR merges once its gates pass; Daniel stops merges with merge-default-withdrawn",
        ),
        about: Some(
            "Retired (T276): Daniel's standing word that the team might merge a ready PR of project, or of every project but the team's own when project is all, said in message in channel; team-log refuses a new one, and no script reads the lines logged before, which --check still passes",
        ),
        required: &[
            ("project", FieldType::String),
            ("message", FieldType::Id),
            ("channel", FieldType::Id),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-standing-withdrawn",
        writer: Writers::One("team-log"),
        inbox: false,
        push: true,
        retired: Some(
            "T276: a PR merges once its gates pass; Daniel stops merges with merge-default-withdrawn",
        ),
        about: Some(
            "Retired (T276): Daniel withdrew the standing word on project, or on every project when project is all, in message in channel; team-log refuses a new one, and no script reads the lines logged before, which --check still passes",
        ),
        required: &[
            ("project", FieldType::String),
            ("message", FieldType::Id),
            ("channel", FieldType::Id),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-default-withdrawn",
        writer: Writers::One("team-log"),
        inbox: true,
        push: true,
        retired: None,
        about: Some(
            "Daniel stopped merges for scope: task, the task the line is logged under, a registered project's name, every task's PRs in it, or all, every project; said in message in channel, door's references to the message and to #coordinator's channel or the task's conversation, a message team-merge never reads back, since a stop only holds merges back; read across the whole ledger with merge-default-restored: for a PR, the latest of the two whose scope covers it (its task's, its project's or all) decides, and its merge is stopped while that is a merge-default-withdrawn (merge_gates in bin/lib/ledger.jq)",
        ),
        required: &[
            ("scope", FieldType::String),
            ("message", FieldType::Id),
            ("channel", FieldType::Id),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-default-restored",
        writer: Writers::One("teamd"),
        inbox: true,
        push: true,
        retired: None,
        about: Some(
            "Daniel gave merges back for scope (task, a registered project or all, as a merge-default-withdrawn's) in message in channel, door's references to the message and to #coordinator's channel or the conversation of the task the line is logged under; team-log refuses one when no stop stands that it covers, and teamd appends it for team word log once its verifier reads the message there as Daniel's, unedited, and so does team-merge before it acts, so a giving back of all gives back a project or task stopped by name before it",
        ),
        required: &[
            ("scope", FieldType::String),
            ("message", FieldType::Id),
            ("channel", FieldType::Id),
        ],
        optional: &[ACT_KEY_FIELD],
        field_writers: &[ACT_KEY_WRITER],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-delegated",
        writer: Writers::One("teamd"),
        inbox: true,
        push: true,
        retired: Some("T1093, since a PR merges once its gates pass (sops/merging.md)"),
        about: Some(
            "Retired (T1093): Daniel's standing merge word, under which a plan the coordinator approved merged on the team's own project, said in message in channel, door's references to the message and to #coordinator's channel; team-log refuses a new one, a merge asks for no word, and --check still passes the lines logged before",
        ),
        required: &[("message", FieldType::Id), ("channel", FieldType::Id)],
        optional: &[ACT_KEY_FIELD],
        field_writers: &[ACT_KEY_WRITER],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-delegation-withdrawn",
        writer: Writers::List(&["team-log", "team-merge"]),
        inbox: true,
        push: true,
        retired: Some("T1093, since a PR merges once its gates pass (sops/merging.md)"),
        about: Some(
            "Retired (T1093): Daniel's standing merge word withdrawn, said in message in channel, door's references to the message and to #coordinator's channel or the task's conversation, or, with reason, by team-merge when the standing word did not read back; team-log refuses a new one, a merge asks for no word, and --check still passes the lines logged before",
        ),
        required: &[("message", FieldType::Id), ("channel", FieldType::Id)],
        optional: &[("reason", FieldType::String)],
        field_writers: &[("reason", "team-merge")],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-breaker-tripped",
        writer: Writers::One("team-merge"),
        inbox: true,
        push: true,
        retired: None,
        about: Some(
            "the circuit breaker tripped: a revert of an unattended merge (a merged with approval default, or an older one with delegation or carried) of the team's own project, made within 7 days of the merge, stopping the merges of scope as a merge-default-withdrawn does until a merge-default-restored gives it back; scope the project's registry name, url the reverted PR, merge its merge commit, merged_at its merged event's ts, revert the reverting commit's full sha and reverted_at that commit's committer date; logged under the task of the reverted merge",
        ),
        required: &[
            ("scope", FieldType::String),
            ("url", FieldType::String),
            ("merge", FieldType::String),
            ("merged_at", FieldType::String),
            ("revert", FieldType::String),
            ("reverted_at", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "merge-word-refused",
        writer: Writers::One("team-merge"),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "team-merge refused the PR at head (a full sha), on any project, for a gate that does not hold though the ledger showed every one holding (the scope, a changed plan, the branch, a catch-up head, the reviewer App's pin, a proof audit, a giving back that did not read back): word default, or, on older lines, carried, a per-head word, with carried the word's head when the word names one; reasons the texts of the refusal's reasons, of those that could be told; logged once per PR and head while it stands with the same reasons, which it does while it names the PR's latest head and nothing that may fix its cause was logged after it (a plan-approved, a branch-renamed, a passing review of that head or a merge-default-restored that covers it)",
        ),
        required: &[
            ("url", FieldType::String),
            ("head", FieldType::String),
            ("word", FieldType::OneOf(&["default", "carried"])),
            ("reasons", FieldType::Array),
        ],
        optional: &[("carried", FieldType::String)],
        field_writers: &[],
        field_when: &[("carried", &[("word", &["carried"])])],
        one_of: &[],
    },
    KindSpec {
        name: "branch-renamed",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "the task's branch in project is branch from now on, as when the gate rewrote the remote branch and the builder carried its commits to a new one; the latest opened, worktree-added or branch-renamed of the project names the task's branch there; replaces, the url of the task's PR the branch's PR will replace while it stays open, makes a pass on the branch's head a pass with no PR until the task's next pr in that repository",
        ),
        required: &[
            ("project", FieldType::String),
            ("branch", FieldType::String),
        ],
        optional: &[
            ("replaces", FieldType::String),
            REPORT_ID_FIELD,
            REPORT_KIND_FIELD,
            REPORT_SESSION_FIELD,
        ],
        field_writers: REPORT_WRITERS,
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "failed",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: false,
        push: false,
        retired: None,
        about: None,
        required: &[("reason", FieldType::String)],
        optional: &REPORT_FIELDS,
        field_writers: REPORT_WRITERS,
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "retro-schedule",
        writer: Writers::One("teamd"),
        inbox: false,
        push: true,
        retired: None,
        about: Some(
            "Daniel's word on how often a retro runs, appended by teamd for team word log once its verifier read message back, read by team-retro from the latest across the ledger; every_hours 0 stops the retros",
        ),
        required: &[
            ("every_hours", FieldType::Number),
            ("message", FieldType::Id),
        ],
        optional: &[ACT_KEY_FIELD],
        field_writers: &[ACT_KEY_WRITER],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "architecture-schedule",
        writer: Writers::One("teamd"),
        inbox: false,
        push: true,
        retired: None,
        about: Some(
            "Daniel's word on how often an architecture review runs, appended by teamd for team word log once its verifier read message back, read by bin/lib/architecture from the latest across the ledger; every_hours 0 stops the architecture reviews, the Rust steps' included",
        ),
        required: &[
            ("every_hours", FieldType::Number),
            ("message", FieldType::Id),
        ],
        optional: &[ACT_KEY_FIELD],
        field_writers: &[ACT_KEY_WRITER],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "retro-change",
        writer: Writers::One("team-log"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "the task it is logged on builds those proposals of retro T<m>, or, logged on T<m> itself, records were changed in place for them; proposals as Daniel's answer names them; team-retro digest reads when each landed, for the next retro to judge",
        ),
        required: &[
            ("retro", FieldType::String),
            ("proposals", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "ruling",
        writer: Writers::One("team-log"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a decision the team takes on Daniel's behalf, logged by the coordinator with team-log T<n> ruling: on what it rules on (question: an answer to a worker's question, ref its report id; plan: the coordinator's own plan approval; past-ask: a launch past an open ask, ref the ask's id; other: a default it takes), what it decided, why, and cost, what it costs if wrong, each one line of at most 150 characters, and level, the ruler's own judgment by these tests: trivial: if wrong, it is undone inside the task before its merge, by a fix round or the review, and nothing outside the PR changes; minor: if wrong, it costs a follow-up task, a fix after the merge or some of Daniel's time, and can be undone; major: if wrong, it costs more than a day's work, or reaches production, users' data, money, security or another project; a ruling is listed for Daniel in the post on the task's merge, the close post and the digest unless trivial, which are only counted; the coordinator logs one for each decision it takes on Daniel's behalf (an answer to a worker's question, its own plan approval, a launch past an open ask, a default it takes)",
        ),
        required: &[
            (
                "on",
                FieldType::OneOf(&["question", "plan", "past-ask", "other"]),
            ),
            ("what", FieldType::String),
            ("why", FieldType::String),
            ("cost", FieldType::String),
            ("level", FieldType::OneOf(&["trivial", "minor", "major"])),
        ],
        optional: &[("ref", FieldType::String)],
        field_writers: &[],
        field_when: &[("ref", &[("on", &["question", "past-ask"])])],
        one_of: &[],
    },
    KindSpec {
        name: "stowing",
        writer: Writers::One("team-stow"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a stow of the task under way on machine, logged by team-stow --begin before the coordinator sends its workers STOW (the level and handoff skills), or by a team-stow run that finds none standing, after its branches check and before it stops any session, neither logging one for a task stowed from that machine already with no unfinished work since (a builder a review brought back is some, and so is a worker that answered its STOW with work left after its launch ended), for which a run logs one only before a stowed with changed worktrees: cause level or handoff, as the run's; roles the task's unfinished work then, a worker that answered its STOW with work left after its launch ended included (ledger.jq's unfinished_roles), then, while no launch but an ops one has followed its latest stowed, each role of that stowed that nothing has ended since (bin/lib/stow.sh's STOW_ROLES), which a stow-failed keeps for the resume; it stands until the task's stowed or stow-failed, or a launch, and team-sweep names one standing 30 minutes",
        ),
        required: &[
            ("machine", FieldType::String),
            ("cause", FieldType::OneOf(&["level", "handoff"])),
            ("roles", FieldType::Array),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "stowed",
        writer: Writers::One("team-stow"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "one per task team-stow stows, every open task at a handoff (team-handoff runs team-stow --all --cause handoff), which wrote it itself before 2026-11-02: worktrees as {project, branch, head}, with uncommitted: true for one whose changes the checkpoint kept as wip/<project>/T<n> on the team home's origin, and ticket, the two-digit number of a ticket worktree's ticket; roles the task's unfinished work, each role launched since its last stowed that nothing ended, the builder a standing round brought back after its launch ended and a worker that answered its STOW with work left after its launch ended, with no stowed since (ledger.jq's unfinished_roles), then, while no launch but an ops one has followed its latest stowed, each role of that stowed that nothing has ended since (bin/lib/stow.sh's STOW_ROLES), which the other machine or the resume relaunches; sessions the roles whose sessions the stow stopped, for the record (before 2026-10-25, roles held those); cause level for a stow to free the machine for the team's resource level, handoff (or absent, as in every line before team-stow) for a handoff",
        ),
        required: &[
            ("machine", FieldType::String),
            ("worktrees", FieldType::Array),
            ("roles", FieldType::Array),
        ],
        optional: &[
            ("sessions", FieldType::Array),
            ("cause", FieldType::OneOf(&["level", "handoff"])),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "stow-failed",
        writer: Writers::One("team-stow"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a stow of the task under way (its stowing) that team-stow did not finish on machine: reason the refusal of the task by a step after the stowing (a diverged branch, a session that would not stop, a push), or \"the run stopped: <its last error line>\" when a step stopped the run (a checkpoint that failed, exit 1 or 75); the task is then read as stowed with the stowing's roles, so the resume relaunches them, until a launch",
        ),
        required: &[
            ("machine", FieldType::String),
            ("reason", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "stow-step-failed",
        writer: Writers::One("team-stow"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a step of a stow of the task that failed on machine and did not keep the task from being stowed: step stacks (the stop or down of project's stack) or sessions (a claude rm that failed after its claude stop), reason what the step said; team-resume's report names it until the task's next launch, an ops launch apart",
        ),
        required: &[
            ("machine", FieldType::String),
            ("step", FieldType::OneOf(&["stacks", "sessions"])),
            ("reason", FieldType::String),
        ],
        optional: &[("project", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "worktree-moved",
        writer: Writers::One("team-open"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "team-open --resume, when this machine's worktree for the task in project is not the recorded one; ticket, the two-digit number of a ticket worktree's ticket, absent for the task's own worktree in project",
        ),
        required: &[
            ("project", FieldType::String),
            ("branch", FieldType::String),
            ("from", FieldType::String),
            ("worktree", FieldType::String),
            ("machine", FieldType::String),
        ],
        optional: &[("ticket", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "injection",
        writer: Writers::List(&["team-log", "teamd"]),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "outside text that asked role to act: source is where it was (a URL, a path, a command, or <collection>/<_id>), text what it asked, never the personal details it held",
        ),
        required: &[
            ("role", FieldType::String),
            ("source", FieldType::String),
            ("text", FieldType::String),
        ],
        optional: &REPORT_FIELDS,
        field_writers: REPORT_WRITERS,
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "rehome-failed",
        writer: Writers::One("team-resume"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a worktree of the task in project that team-open --resume could not make on machine, reason the first line team-open printed; it stands until a later opened, worktree-added, worktree-moved, rehomed or worktree-returned of the task in project with the same ticket (none for the task's own worktree); ticket, the two-digit number of a ticket worktree's ticket, absent for the task's own worktree in project",
        ),
        required: &[
            ("project", FieldType::String),
            ("branch", FieldType::String),
            ("machine", FieldType::String),
            ("reason", FieldType::String),
        ],
        optional: &[("ticket", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "rehomed",
        writer: Writers::One("team-open"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "team-open --resume, when it makes the worktree at its recorded path while a rehome-failed of the task in project with the same ticket stands; made anywhere else, the worktree-moved clears it; ticket, the two-digit number of a ticket worktree's ticket, absent for the task's own worktree in project",
        ),
        required: &[
            ("project", FieldType::String),
            ("branch", FieldType::String),
            ("worktree", FieldType::String),
            ("machine", FieldType::String),
        ],
        optional: &[("ticket", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "walk",
        writer: Writers::One("team-ui"),
        inbox: true,
        push: false,
        retired: None,
        about: Some(
            "a manual QC walk of the task turned on or off (team-ui --walk start or stop), only when that changes it: the walk is on while the task's latest walk is on and the task is not closed, since its ts, and while it is on each message of Daniel's in the task's conversation is a walk message the coordinator captures the page with; conversation_kind interview on an on event puts the walk in the task's interview conversation, where its planner captures instead; reseeded on an on event is a door's reference to Daniel's message saying the primary stack was just reseeded, which team-ui read back before logging it, and reseeded_port the one port that message names, whose captures that walk clears for team post",
        ),
        required: &[("state", FieldType::OneOf(&["on", "off"]))],
        optional: &[
            ("conversation_kind", FieldType::OneOf(&["interview"])),
            ("reseeded", FieldType::Id),
            ("reseeded_port", FieldType::Number),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "walk-message",
        writer: Writers::List(&["team-thread", "team-ui"]),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a message of Daniel's on the walk that is on, its id when known and never its words: team-thread wait logs the latest it read in an interview walk's thread, team-ui --capture --note-file a note in a walk of the task's own thread; a walk counts for its stack and its place in the stow order for 4 hours after the latest of these and its start (walk_holds in bin/lib/ledger.jq), so a message reaching neither path does not reset that clock",
        ),
        required: &[],
        optional: &[("message", FieldType::Id)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "attachment-posted",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "one image team post --attach sent, appended by teamd with the post's settle: its conversation_kind (task or interview), door's references to its conversation and the message holding it, and its base name; a message of several images has one line each, and what left the machine is never removed from the ledger",
        ),
        required: &[
            (
                "conversation_kind",
                FieldType::OneOf(&["interview", "task"]),
            ),
            ("conversation", FieldType::Id),
            ("message", FieldType::Id),
            ("file", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "attachment-retracted",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "team post --retract deleted the message that message names, a door's reference, which attachment-posted lines of the task record; a copy Discord's CDN holds may outlive it",
        ),
        required: &[
            ("conversation_kind", FieldType::OneOf(&["interview"])),
            ("conversation", FieldType::Id),
            ("message", FieldType::Id),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "effect-claimed",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "an outside effect about to be tried, by its effect key (effect, target, key); written by teamd alone, from step 3",
        ),
        required: &[
            ("effect", FieldType::String),
            ("target", FieldType::String),
            ("key", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "effect-settled",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "how the claimed effect of that key ended; messages, on a done door post, the door's references ({door, id}) of every message it posted, in order, by which teamd answers a retry of the post; written by teamd alone, from step 3",
        ),
        required: &[
            ("effect", FieldType::String),
            ("target", FieldType::String),
            ("key", FieldType::String),
            ("outcome", FieldType::OneOf(&["done", "failed"])),
        ],
        optional: &[
            ("detail", FieldType::String),
            ("messages", FieldType::Array),
        ],
        field_writers: &[],
        field_when: &[(
            "messages",
            &[("outcome", &["done"]), ("effect", &["door-post"])],
        )],
        one_of: &[],
    },
    KindSpec {
        name: "item-opened",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a request (it waits on someone), a notice (it tells Daniel of a standing problem) or a to-do (a line on Daniel's day list) opened, by its item id (team_model::ids::ItemId); owes, who owes the answer; waits, who waits on it; text, what it asks or tells or what is to be done; where, close, review, priority, rule, source, key, since, detail and holding, the kind's own data (a request's place and close condition, a notice's rule, source, key, start, detail and holding, the lease's taken_at it opened in, a to-do's since, the day its count starts from: the day it was added or last kept, or the date it was put off to); a task's asked opens its request too, with no item-opened; written by teamd alone, from step 4",
        ),
        required: &[
            ("item", FieldType::String),
            ("kind", FieldType::OneOf(&["request", "notice", "todo"])),
            (
                "owes",
                FieldType::OneOf(&["daniel", "coordinator", "assistant"]),
            ),
            (
                "waits",
                FieldType::OneOf(&["daniel", "coordinator", "assistant", "team"]),
            ),
            ("text", FieldType::String),
        ],
        optional: &[
            ("where", FieldType::String),
            ("close", FieldType::String),
            ("review", FieldType::String),
            ("priority", FieldType::Number),
            ("rule", FieldType::String),
            ("source", FieldType::String),
            ("key", FieldType::String),
            ("since", FieldType::String),
            ("detail", FieldType::String),
            ("holding", FieldType::String),
            ACT_KEY_FIELD,
        ],
        field_writers: &[ACT_KEY_WRITER],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "item-surfaced",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "the item was put before whoever it waits on: place, where (the task's conversation, #coordinator, #assistant, the inbox, or the posted digest, for a notice of a digest source, whose line carries no messages and whose text is what the digest lists from then on); messages, door's references to the messages that carry it; conversation, a door's reference to the conversation they are in; number, its number in the inbox, or a to-do's number on its day's list; text, a notice's post as it went out, or the digest's text, when it is not item-opened's text; written by teamd alone, from step 4",
        ),
        required: &[
            ("item", FieldType::String),
            (
                "place",
                FieldType::OneOf(&[
                    "conversation",
                    "coordinator",
                    "assistant",
                    "inbox",
                    "digest",
                ]),
            ),
            ("messages", FieldType::Array),
        ],
        optional: &[
            ("conversation", FieldType::Id),
            ("number", FieldType::Number),
            ("text", FieldType::String),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "item-reminded",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a surfaced item was reminded of in message, a door's reference to the reminder; written by teamd alone, from step 4",
        ),
        required: &[("item", FieldType::String), ("message", FieldType::Id)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "item-expired",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some("an unanswered item passed its expiry; written by teamd alone, from step 4"),
        required: &[("item", FieldType::String)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "item-closed",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "the item ended: reason, answered, settled (its close condition held), done, ended (its problem ended), expired, superseded (a later item took its place) or dropped (Daniel took a to-do off the list without doing it); message, a door's reference to the message that closed it, when one did; answer, the verified text of that message, for an ask of the team's own it answered; written by teamd alone, from step 4",
        ),
        required: &[
            ("item", FieldType::String),
            (
                "reason",
                FieldType::OneOf(&[
                    "answered",
                    "settled",
                    "done",
                    "ended",
                    "expired",
                    "superseded",
                    "dropped",
                ]),
            ),
        ],
        optional: &[
            ("message", FieldType::Id),
            ("answer", FieldType::String),
            ACT_KEY_FIELD,
        ],
        field_writers: &[ACT_KEY_WRITER],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "item-numbered",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "an item of the inbox took the number Daniel answers it by, when it was first listed (or from the last waiting.json, at team inbox --adopt); it keeps the number while it is listed, and a later item-numbered of the item replaces it; written by teamd alone, from step 4",
        ),
        required: &[("item", FieldType::String), ("number", FieldType::Number)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "inbox-posted",
        writer: Writers::One("teamd"),
        inbox: false,
        push: true,
        retired: None,
        about: Some(
            "the inbox was posted, in #coordinator or as the digest's list in #assistant: messages, the door's references to its messages, and items, each {number, item, line} it showed, whose numbers no new item takes until the next post; written by teamd alone, from step 4",
        ),
        required: &[
            ("place", FieldType::OneOf(&["coordinator", "assistant"])),
            ("messages", FieldType::Array),
            ("items", FieldType::Array),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "word-voided",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a logged or deferred word of Daniel's no longer counts, by its word id (team_model::ids::WordId, <the word's kind>/<task>/<its message id>), since its message was edited, deleted, is not Daniel's or moved out of the places its kind counts in, as the door read it back; written by teamd alone, from step 4",
        ),
        required: &[
            ("word", FieldType::String),
            (
                "reason",
                FieldType::OneOf(&["edited", "deleted", "not-daniels", "moved"]),
            ),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "word-deferred",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a logged word whose message the door could not read at a re-check, with the reason; it counts for nothing until a word-confirmed, and is never voided for that alone; written by teamd alone, from step 4",
        ),
        required: &[("word", FieldType::String), ("reason", FieldType::String)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "word-confirmed",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a deferred word read back unchanged, so it counts again; written by teamd alone, from step 4",
        ),
        required: &[("word", FieldType::String)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "proposal-proposed",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a proposal, work put forward for the queue, by its id, a slug no other proposal of the ledger has (team_model::ids::ProposalId): kind, work, review-notes (a task's plain notes), redesign, or fact or rule (a memory); priority 1 to 4, 1 first; body the sha256 of its body file, proposals/<body>.md in the team home; after the conditions it waits for, waits what else it waits for in words, from the tasks it came from, guarded the guarded areas it touches, path the path its task opens on when it is not the size's, alone whether it runs with its project's other tasks held, and takes the proposals it carries; written by teamd alone, from step 4",
        ),
        required: &[
            ("proposal", FieldType::String),
            (
                "kind",
                FieldType::OneOf(&["work", "review-notes", "redesign", "fact", "rule"]),
            ),
            ("project", FieldType::String),
            ("summary", FieldType::String),
            ("priority", FieldType::Number),
            ("size", FieldType::OneOf(&["S", "M", "L"])),
            ("body", FieldType::String),
        ],
        optional: &[
            ("path", FieldType::String),
            ("after", FieldType::Array),
            ("waits", FieldType::String),
            ("from", FieldType::Array),
            ("guarded", FieldType::String),
            ("alone", FieldType::Boolean),
            ("takes", FieldType::Array),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "proposal-amended",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a proposed or approved proposal's fields changed, its state kept: each field changed, with its new value, and no other; an empty list, an empty waits, guarded or path, or alone false takes the field away; body the sha256 of its new body file, which an approval given before it does not cover; written by teamd alone, from step 4",
        ),
        required: &[("proposal", FieldType::String)],
        optional: &[
            (
                "kind",
                FieldType::OneOf(&["work", "review-notes", "redesign", "fact", "rule"]),
            ),
            ("project", FieldType::String),
            ("summary", FieldType::String),
            ("priority", FieldType::Number),
            ("size", FieldType::OneOf(&["S", "M", "L"])),
            ("path", FieldType::String),
            ("body", FieldType::String),
            ("after", FieldType::Array),
            ("waits", FieldType::String),
            ("from", FieldType::Array),
            ("guarded", FieldType::String),
            ("alone", FieldType::Boolean),
            ("takes", FieldType::Array),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "proposal-approved",
        writer: Writers::One("teamd"),
        inbox: false,
        push: true,
        retired: None,
        about: Some(
            "a proposal may be opened (a fact or a rule may be filed): by daniel, with message, a door's reference to their message, a word bound to the body the proposal held at this line, the coordinator, whose reason is the note, a rule of the team's, or the import of the queue files; written by teamd alone, from step 4",
        ),
        required: &[
            ("proposal", FieldType::String),
            (
                "by",
                FieldType::OneOf(&["daniel", "coordinator", "rule", "import"]),
            ),
        ],
        optional: &[("message", FieldType::Id)],
        field_writers: &[],
        field_when: &[("message", &[("by", &["daniel"])])],
        one_of: &[],
    },
    KindSpec {
        name: "proposal-opened",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "an approved proposal was taken by the task, which builds it; written by teamd alone, from step 4",
        ),
        required: &[("proposal", FieldType::String)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "proposal-dropped",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a proposal left the queue unbuilt, with the reason; written by teamd alone, from step 4",
        ),
        required: &[
            ("proposal", FieldType::String),
            ("reason", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "proposal-expired",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a proposal nobody approved in time left the queue; written by teamd alone, from step 4",
        ),
        required: &[("proposal", FieldType::String)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "queue-reviewed",
        writer: Writers::One("team"),
        inbox: false,
        push: true,
        retired: None,
        about: Some(
            "A queue review was done, logged by team queue review --done; the latest across the ledger is when the queue was last reviewed, which team queue list's queue-review-due line reads; handoff, when given, is the H<n> of the hand-off the review wrote",
        ),
        required: &[],
        optional: &[("handoff", FieldType::String)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "finding-recorded",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a plain note of a review that was not sent back, by its finding id, <task>/<the review's ts>/<its number in the review> (team_model::ids::FindingId), in proposal, the task's review-notes proposal, where it waits for its fate in a project that sets design_watch or notes_look and is kept at once in any other, or, for a user note of a notes_look project, the task's user-notes proposal, where it is kept at once; note, here no free text but the list of the review that names it, change or before; design, whether the review's design lists it; user, true where the review's user lists it and design does not, and left out otherwise; written by teamd alone, from step 4",
        ),
        required: &[
            ("finding", FieldType::String),
            ("proposal", FieldType::String),
            ("note", FieldType::OneOf(&["change", "before"])),
            ("design", FieldType::Boolean),
        ],
        optional: &[("user", FieldType::Boolean)],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "finding-triaged",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a recorded finding's fate: patch or design keeps it, in proposal when given, else in the one it was recorded in, and drop lets it go; written by teamd alone, from step 4",
        ),
        required: &[
            ("finding", FieldType::String),
            ("fate", FieldType::OneOf(&["patch", "design", "drop"])),
        ],
        optional: &[
            ("proposal", FieldType::String),
            ("pattern", FieldType::String),
        ],
        field_writers: &[],
        field_when: &[
            ("proposal", &[("fate", &["patch", "design"])]),
            ("pattern", &[("fate", &["patch"])]),
        ],
        one_of: &[],
    },
    KindSpec {
        name: "finding-expired",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a recorded finding no triage reached in time; written by teamd alone, from step 4",
        ),
        required: &[("finding", FieldType::String)],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "consulted",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a consult taken by consult_record: outcome recorded, its record file named by record, the sha256 of the file in the task's consults/ or, on no open task, the team home's (the task is then team), with first, the choose's first-ranked label, and margin (clear or close), or stronger (claim, negation or neither) for an audit; or outcome refused, with why, and no file; mode is unknown when the packet could not be read; the packet's and the verdict's text are never in a line; written by teamd alone, from step 8",
        ),
        required: &[
            ("outcome", FieldType::OneOf(&["recorded", "refused"])),
            ("mode", FieldType::OneOf(&["choose", "audit", "unknown"])),
            ("session", FieldType::String),
        ],
        optional: &[
            ("role", FieldType::String),
            ("model", FieldType::String),
            ("agent", FieldType::String),
            ("record", FieldType::String),
            ("first", FieldType::String),
            ("margin", FieldType::OneOf(&["clear", "close"])),
            (
                "stronger",
                FieldType::OneOf(&["claim", "negation", "neither"]),
            ),
            ("why", FieldType::String),
        ],
        field_writers: &[],
        field_when: &[
            ("record", &[("outcome", &["recorded"])]),
            (
                "first",
                &[("outcome", &["recorded"]), ("mode", &["choose"])],
            ),
            (
                "margin",
                &[("outcome", &["recorded"]), ("mode", &["choose"])],
            ),
            (
                "stronger",
                &[("outcome", &["recorded"]), ("mode", &["audit"])],
            ),
            ("why", &[("outcome", &["refused"])]),
        ],
        one_of: &[],
    },
    KindSpec {
        name: "consult-cited",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a consult's record cited in an ask or a hand-off: record is the sha256 of the record file, recommends the label the text recommended (an option letter, claim or negation), by the citing text (ask <id> or handoff <kind>); the task is the ask's or hand-off's, or team; one record cited for another label is refused by the check; written by teamd alone, from step 8",
        ),
        required: &[
            ("record", FieldType::String),
            ("recommends", FieldType::String),
            ("by", FieldType::String),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "ledger-accepted",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a take that passed with team lease take --accept-ledger on Daniel's terminal: the lease's anchor it passed over and the ledger it accepted, each {lines, head}; written by teamd alone, from step 7",
        ),
        required: &[
            ("machine", FieldType::String),
            ("epoch", FieldType::Number),
            ("anchor", FieldType::Object),
            ("ledger", FieldType::Object),
        ],
        optional: &[],
        field_writers: &[],
        field_when: &[],
        one_of: &[],
    },
    KindSpec {
        name: "preference",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a line of an entry of Daniel's preferences record, the team's: a proposed line carries the entry, or retires alone for a proposal to retire one, and the ask that lists it; a later line carries what became of it on Daniel's answer, with that answer's message; written by teamd alone",
        ),
        required: &[
            ("id", FieldType::String),
            ("state", FieldType::OneOf(PreferenceState::CHOICES)),
        ],
        optional: &[
            ("topic", FieldType::OneOf(PreferenceTopic::CHOICES)),
            ("projects", FieldType::Array),
            ("text", FieldType::String),
            ("words", FieldType::String),
            ("said", FieldType::String),
            ("source", FieldType::String),
            ("ask", FieldType::String),
            ("replaces", FieldType::String),
            ("retires", FieldType::String),
            ("message", FieldType::Id),
        ],
        field_writers: &[],
        field_when: &[
            ("topic", ON_PROPOSED),
            ("projects", ON_PROPOSED),
            ("text", ON_PROPOSED),
            ("words", ON_PROPOSED),
            ("said", ON_PROPOSED),
            ("source", ON_PROPOSED),
            ("ask", ON_PROPOSED),
            ("replaces", ON_PROPOSED),
            ("retires", ON_PROPOSED),
            ("message", &[("state", &["set", "dropped", "retired"])]),
        ],
        one_of: &[],
    },
    KindSpec {
        name: "setting",
        writer: Writers::One("teamd"),
        inbox: false,
        push: false,
        retired: None,
        about: Some(
            "a line of what teamd saw of one of a machine's settings, the team's: good is the text in force, now the good copy; broken is a text that is not valid, with why it is not repaired, or without why as its repair starts; repaired is the text the repair wrote; written by teamd alone",
        ),
        required: &[
            ("name", FieldType::OneOf(MachineSetting::CHOICES)),
            ("machine", FieldType::String),
            ("state", FieldType::OneOf(SettingState::CHOICES)),
            ("sha", FieldType::String),
        ],
        optional: &[
            ("was", FieldType::String),
            ("settled", FieldType::OneOf(SettingSettled::CHOICES)),
            ("problem", FieldType::String),
            ("why", FieldType::OneOf(SettingWhy::CHOICES)),
        ],
        field_writers: &[],
        field_when: &[
            ("settled", ON_GOOD),
            ("problem", ON_BROKEN),
            ("why", ON_BROKEN),
        ],
        one_of: &[],
    },
];

const ON_GOOD: &[(&str, &[&str])] = &[("state", &["good"])];
const ON_BROKEN: &[(&str, &[&str])] = &[("state", &["broken"])];
const ON_PROPOSED: &[(&str, &[&str])] = &[("state", &["proposed"])];
