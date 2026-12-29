use std::collections::HashSet;

use schemars::consts::meta_schemas::DRAFT2020_12;
use schemars::generate::{SchemaGenerator, SchemaSettings};
use serde_json::{Map, Value};
use team_model::authority::Verb;
use team_model::report::{Report, Verdict};

use crate::verbs::route;
use crate::wire::{
    API_VERSION, AdoptInboxAnswer, AnswerAskAnswer, AnswerAskRequest, AppendAnswer, AppendRequest,
    AskAnswer, AskRequest, ConsultCheckAnswer, ConsultCheckRequest, ConsultListAnswer,
    ConsultListQuery, ConsultRecordAnswer, ConsultRecordRequest, ConversationArchiveAnswer,
    ConversationArchiveRequest, ConversationOpenAnswer, ConversationOpenRequest, DayAddRequest,
    DayAnswer, DayDateRequest, DayNumberRequest, DeciderPacketAnswer, DeciderPacketRequest,
    DeciderScoreAnswer, DeciderScoreRequest, DoorJobResult, DoorResultAnswer, ErrorEnvelope,
    EventsQuery, FindingsListAnswer, FindingsNumbersAnswer, FindingsNumbersQuery,
    FindingsRecordAnswer, FindingsRecordRequest, FindingsTriageAnswer, FindingsTriageRequest,
    Hello, InboxAnswer, LeaseAnchorRequest, LeaseAnswer, LeaseCheckAnswer, LeaseReleaseRequest,
    LeaseStatusAnswer, LeaseTakeRequest, LogWordAnswer, LogWordRequest, MemoryApproveAnswer,
    MemoryApproveRequest, MemoryCollectAnswer, MemoryCollectRequest, MemoryDropAnswer,
    MemoryDropRequest, MemoryDueAnswer, MemoryDueQuery, MemoryListAnswer, MemoryRegroupAnswer,
    MemoryRegroupRequest, MemoryReviseAnswer, MemoryReviseRequest, MemoryTicketAnswer,
    MemoryTicketRequest, NoticeJudgeAnswer, NoticeJudgeRequest, NoticeListAnswer, OweAddAnswer,
    OweAddRequest, OweDoneAnswer, OweDoneRequest, OweListAnswer, OweRenewAnswer, OweRenewRequest,
    PostAnswer, PostInboxAnswer, PostInboxRequest, PostRequest, PreferenceListAnswer,
    PreferenceProposeAnswer, PreferenceProposeRequest, PreferenceSettleAnswer,
    PreferenceSettleRequest, QueueAmendRequest, QueueAnswer, QueueApproveRequest,
    QueueChangeAnswer, QueueDropRequest, QueueProposeRequest, QueueReadyRequest, QueueSetRequest,
    QueueTakeRequest, ReadWordAnswer, ReadWordRequest, ReportShowAnswer, SessionsAnswer, Status,
    StreamFrame, UptakeAnswer, UptakeQuery, UptimeRunAnswer, UptimeStatusAnswer, ZoneSetAnswer,
    ZoneSetRequest,
};

pub const SCHEMA_FILE: &str = "crates/team-api/api-v1.schema.json";

pub const GENERATED: &str = "by team-api's wire types (crates/team-api); edit them, then run teamd generate api-schema > crates/team-api/api-v1.schema.json";

const VERB_KEYS: [&str; 4] = ["method", "path", "request", "answer"];

#[must_use]
pub fn api_schema() -> Value {
    let mut generator = SchemaSettings::draft2020_12().into_generator();
    let mut verbs = Map::new();
    for verb in Verb::ALL {
        let (method, path) = route(*verb);
        let mut entry = Map::new();
        entry.insert("method".to_owned(), Value::from(method.as_str()));
        entry.insert("path".to_owned(), Value::from(path));
        let (request, answer) = types(*verb, &mut generator);
        if let Some(request) = request {
            entry.insert("request".to_owned(), request);
        }
        if let Some(answer) = answer {
            entry.insert("answer".to_owned(), answer);
        }
        verbs.insert(verb.name().to_owned(), Value::Object(entry));
    }
    let error = generator.subschema_for::<ErrorEnvelope>().to_value();
    let mut schema = Map::new();
    schema.insert("generated".to_owned(), Value::from(GENERATED));
    schema.insert("$schema".to_owned(), Value::from(DRAFT2020_12));
    schema.insert("api".to_owned(), Value::from(API_VERSION));
    schema.insert("verbs".to_owned(), Value::Object(verbs));
    schema.insert("error".to_owned(), error);
    schema.insert(
        "$defs".to_owned(),
        Value::Object(generator.take_definitions(true)),
    );
    Value::Object(schema)
}

#[must_use]
pub fn api_schema_json() -> String {
    format!("{:#}\n", api_schema())
}

fn types(verb: Verb, generator: &mut SchemaGenerator) -> (Option<Value>, Option<Value>) {
    match verb {
        Verb::Hello => (None, Some(generator.subschema_for::<Hello>().to_value())),
        Verb::Append => (
            Some(generator.subschema_for::<AppendRequest>().to_value()),
            Some(generator.subschema_for::<AppendAnswer>().to_value()),
        ),
        Verb::Status => (None, Some(generator.subschema_for::<Status>().to_value())),
        Verb::Sessions => (
            None,
            Some(generator.subschema_for::<SessionsAnswer>().to_value()),
        ),
        Verb::ReportShow => (
            None,
            Some(generator.subschema_for::<ReportShowAnswer>().to_value()),
        ),
        Verb::Uptake => (
            Some(generator.subschema_for::<UptakeQuery>().to_value()),
            Some(generator.subschema_for::<UptakeAnswer>().to_value()),
        ),
        Verb::Report => (
            Some(generator.subschema_for::<Report>().to_value()),
            Some(generator.subschema_for::<Verdict>().to_value()),
        ),
        Verb::LeaseStatus => (
            None,
            Some(generator.subschema_for::<LeaseStatusAnswer>().to_value()),
        ),
        Verb::LeaseCheck => (
            None,
            Some(generator.subschema_for::<LeaseCheckAnswer>().to_value()),
        ),
        Verb::LeaseTake => (
            Some(generator.subschema_for::<LeaseTakeRequest>().to_value()),
            Some(generator.subschema_for::<LeaseAnswer>().to_value()),
        ),
        Verb::LeaseRenew => (
            None,
            Some(generator.subschema_for::<LeaseAnswer>().to_value()),
        ),
        Verb::LeaseRelease => (
            Some(generator.subschema_for::<LeaseReleaseRequest>().to_value()),
            Some(generator.subschema_for::<LeaseAnswer>().to_value()),
        ),
        Verb::LeaseAnchor => (
            Some(generator.subschema_for::<LeaseAnchorRequest>().to_value()),
            Some(generator.subschema_for::<LeaseAnswer>().to_value()),
        ),
        Verb::Events => (
            Some(generator.subschema_for::<EventsQuery>().to_value()),
            Some(generator.subschema_for::<StreamFrame>().to_value()),
        ),
        Verb::DoorResult => (
            Some(generator.subschema_for::<DoorJobResult>().to_value()),
            Some(generator.subschema_for::<DoorResultAnswer>().to_value()),
        ),
        Verb::Post => (
            Some(generator.subschema_for::<PostRequest>().to_value()),
            Some(generator.subschema_for::<PostAnswer>().to_value()),
        ),
        Verb::ConversationOpen => (
            Some(
                generator
                    .subschema_for::<ConversationOpenRequest>()
                    .to_value(),
            ),
            Some(
                generator
                    .subschema_for::<ConversationOpenAnswer>()
                    .to_value(),
            ),
        ),
        Verb::ConversationArchive => (
            Some(
                generator
                    .subschema_for::<ConversationArchiveRequest>()
                    .to_value(),
            ),
            Some(
                generator
                    .subschema_for::<ConversationArchiveAnswer>()
                    .to_value(),
            ),
        ),
        Verb::Ask => (
            Some(generator.subschema_for::<AskRequest>().to_value()),
            Some(generator.subschema_for::<AskAnswer>().to_value()),
        ),
        Verb::AnswerAsk => (
            Some(generator.subschema_for::<AnswerAskRequest>().to_value()),
            Some(generator.subschema_for::<AnswerAskAnswer>().to_value()),
        ),
        Verb::ReadWord => (
            Some(generator.subschema_for::<ReadWordRequest>().to_value()),
            Some(generator.subschema_for::<ReadWordAnswer>().to_value()),
        ),
        Verb::LogWord => (
            Some(generator.subschema_for::<LogWordRequest>().to_value()),
            Some(generator.subschema_for::<LogWordAnswer>().to_value()),
        ),
        Verb::ListInbox => (
            None,
            Some(generator.subschema_for::<InboxAnswer>().to_value()),
        ),
        Verb::AdoptInbox => (
            None,
            Some(generator.subschema_for::<AdoptInboxAnswer>().to_value()),
        ),
        Verb::PostInbox => (
            Some(generator.subschema_for::<PostInboxRequest>().to_value()),
            Some(generator.subschema_for::<PostInboxAnswer>().to_value()),
        ),
        Verb::NoticeJudge => (
            Some(generator.subschema_for::<NoticeJudgeRequest>().to_value()),
            Some(generator.subschema_for::<NoticeJudgeAnswer>().to_value()),
        ),
        Verb::NoticeList => (
            None,
            Some(generator.subschema_for::<NoticeListAnswer>().to_value()),
        ),
        Verb::UptimeStatus => (
            None,
            Some(generator.subschema_for::<UptimeStatusAnswer>().to_value()),
        ),
        Verb::UptimeRun => (
            None,
            Some(generator.subschema_for::<UptimeRunAnswer>().to_value()),
        ),
        Verb::OweAdd => (
            Some(generator.subschema_for::<OweAddRequest>().to_value()),
            Some(generator.subschema_for::<OweAddAnswer>().to_value()),
        ),
        Verb::OweDone => (
            Some(generator.subschema_for::<OweDoneRequest>().to_value()),
            Some(generator.subschema_for::<OweDoneAnswer>().to_value()),
        ),
        Verb::OweRenew => (
            Some(generator.subschema_for::<OweRenewRequest>().to_value()),
            Some(generator.subschema_for::<OweRenewAnswer>().to_value()),
        ),
        Verb::OweList => (
            None,
            Some(generator.subschema_for::<OweListAnswer>().to_value()),
        ),
        Verb::Queue => (
            None,
            Some(generator.subschema_for::<QueueAnswer>().to_value()),
        ),
        Verb::FindingsRecord => (
            Some(
                generator
                    .subschema_for::<FindingsRecordRequest>()
                    .to_value(),
            ),
            Some(generator.subschema_for::<FindingsRecordAnswer>().to_value()),
        ),
        Verb::FindingsTriage => (
            Some(
                generator
                    .subschema_for::<FindingsTriageRequest>()
                    .to_value(),
            ),
            Some(generator.subschema_for::<FindingsTriageAnswer>().to_value()),
        ),
        Verb::FindingsList => (
            None,
            Some(generator.subschema_for::<FindingsListAnswer>().to_value()),
        ),
        Verb::FindingsNumbers => (
            Some(generator.subschema_for::<FindingsNumbersQuery>().to_value()),
            Some(
                generator
                    .subschema_for::<FindingsNumbersAnswer>()
                    .to_value(),
            ),
        ),
        Verb::ConsultRecord => (
            Some(generator.subschema_for::<ConsultRecordRequest>().to_value()),
            Some(generator.subschema_for::<ConsultRecordAnswer>().to_value()),
        ),
        Verb::ConsultList => (
            Some(generator.subschema_for::<ConsultListQuery>().to_value()),
            Some(generator.subschema_for::<ConsultListAnswer>().to_value()),
        ),
        Verb::DeciderPacket => (
            Some(generator.subschema_for::<DeciderPacketRequest>().to_value()),
            Some(generator.subschema_for::<DeciderPacketAnswer>().to_value()),
        ),
        Verb::DeciderScore => (
            Some(generator.subschema_for::<DeciderScoreRequest>().to_value()),
            Some(generator.subschema_for::<DeciderScoreAnswer>().to_value()),
        ),
        Verb::ConsultCheck => (
            Some(generator.subschema_for::<ConsultCheckRequest>().to_value()),
            Some(generator.subschema_for::<ConsultCheckAnswer>().to_value()),
        ),
        Verb::QueuePropose => (
            Some(generator.subschema_for::<QueueProposeRequest>().to_value()),
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::QueueAmend => (
            Some(generator.subschema_for::<QueueAmendRequest>().to_value()),
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::QueueReady => (
            Some(generator.subschema_for::<QueueReadyRequest>().to_value()),
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::QueueApprove => (
            Some(generator.subschema_for::<QueueApproveRequest>().to_value()),
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::QueueDrop => (
            Some(generator.subschema_for::<QueueDropRequest>().to_value()),
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::QueueTake => (
            Some(generator.subschema_for::<QueueTakeRequest>().to_value()),
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::QueueSet => (
            Some(generator.subschema_for::<QueueSetRequest>().to_value()),
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::QueueTidy | Verb::QueueImport => (
            None,
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::MemoryCollect => (
            Some(generator.subschema_for::<MemoryCollectRequest>().to_value()),
            Some(generator.subschema_for::<MemoryCollectAnswer>().to_value()),
        ),
        Verb::MemoryList => (
            None,
            Some(generator.subschema_for::<MemoryListAnswer>().to_value()),
        ),
        Verb::MemoryDue => (
            Some(generator.subschema_for::<MemoryDueQuery>().to_value()),
            Some(generator.subschema_for::<MemoryDueAnswer>().to_value()),
        ),
        Verb::MemoryApprove => (
            Some(generator.subschema_for::<MemoryApproveRequest>().to_value()),
            Some(generator.subschema_for::<MemoryApproveAnswer>().to_value()),
        ),
        Verb::MemoryDrop => (
            Some(generator.subschema_for::<MemoryDropRequest>().to_value()),
            Some(generator.subschema_for::<MemoryDropAnswer>().to_value()),
        ),
        Verb::MemoryRegroup => (
            Some(generator.subschema_for::<MemoryRegroupRequest>().to_value()),
            Some(generator.subschema_for::<MemoryRegroupAnswer>().to_value()),
        ),
        Verb::MemoryRevise => (
            Some(generator.subschema_for::<MemoryReviseRequest>().to_value()),
            Some(generator.subschema_for::<MemoryReviseAnswer>().to_value()),
        ),
        Verb::MemoryTicket => (
            Some(generator.subschema_for::<MemoryTicketRequest>().to_value()),
            Some(generator.subschema_for::<MemoryTicketAnswer>().to_value()),
        ),
        Verb::ZoneSet => (
            Some(generator.subschema_for::<ZoneSetRequest>().to_value()),
            Some(generator.subschema_for::<ZoneSetAnswer>().to_value()),
        ),
        Verb::DayList => (
            None,
            Some(generator.subschema_for::<DayAnswer>().to_value()),
        ),
        Verb::DayAdd => (
            Some(generator.subschema_for::<DayAddRequest>().to_value()),
            Some(generator.subschema_for::<DayAnswer>().to_value()),
        ),
        Verb::DayDone | Verb::DayKeep | Verb::DayDrop => (
            Some(generator.subschema_for::<DayNumberRequest>().to_value()),
            Some(generator.subschema_for::<DayAnswer>().to_value()),
        ),
        Verb::DayDate => (
            Some(generator.subschema_for::<DayDateRequest>().to_value()),
            Some(generator.subschema_for::<DayAnswer>().to_value()),
        ),
        Verb::PreferencePropose => (
            Some(
                generator
                    .subschema_for::<PreferenceProposeRequest>()
                    .to_value(),
            ),
            Some(
                generator
                    .subschema_for::<PreferenceProposeAnswer>()
                    .to_value(),
            ),
        ),
        Verb::PreferenceSettle => (
            Some(
                generator
                    .subschema_for::<PreferenceSettleRequest>()
                    .to_value(),
            ),
            Some(
                generator
                    .subschema_for::<PreferenceSettleAnswer>()
                    .to_value(),
            ),
        ),
        Verb::PreferenceList => (
            None,
            Some(generator.subschema_for::<PreferenceListAnswer>().to_value()),
        ),
    }
}

#[must_use]
pub fn breaking_changes(old: &Value, new: &Value) -> Vec<String> {
    let requests = reached(old, new, |schema| verb_parts(schema, "request").collect());
    let answers = reached(old, new, |schema| {
        verb_parts(schema, "answer")
            .chain(schema.get("error"))
            .collect()
    });
    let mut problems = Vec::new();
    for (name, was) in entries(&old["$defs"]) {
        match new["$defs"].get(name) {
            None => problems.push(format!("the type {name} was removed")),
            Some(now) => {
                let held = Held::by(requests.contains(name), answers.contains(name));
                type_changes(name, was, now, held, &mut problems);
            }
        }
    }
    if old.get("error").is_some() && old["error"] != new["error"] {
        problems.push(format!(
            "the error was retyped from {} to {}",
            old["error"], new["error"]
        ));
    }
    for (verb, was) in entries(&old["verbs"]) {
        let Some(now) = new["verbs"].get(verb) else {
            problems.push(format!("the verb {verb} was removed"));
            continue;
        };
        for key in VERB_KEYS {
            if was.get(key).is_some() && was[key] != now[key] {
                problems.push(format!(
                    "the verb {verb}'s {key} was changed from {} to {}",
                    was[key], now[key]
                ));
            }
        }
        if let (None, Some(request)) = (was.get("request"), now.get("request")) {
            problems.push(format!("the verb {verb} gained a request {request}"));
        }
    }
    problems
}

fn entries(value: &Value) -> impl Iterator<Item = (&String, &Value)> {
    value.as_object().into_iter().flatten()
}

#[derive(Clone, Copy)]
struct Held {
    request: bool,
    answer: bool,
}

impl Held {
    fn by(request: bool, answer: bool) -> Self {
        if request == answer {
            Self {
                request: true,
                answer: true,
            }
        } else {
            Self { request, answer }
        }
    }
}

fn verb_parts<'a>(schema: &'a Value, key: &str) -> impl Iterator<Item = &'a Value> {
    entries(&schema["verbs"]).filter_map(move |(_, verb)| verb.get(key))
}

fn reached(old: &Value, new: &Value, roots: impl Fn(&Value) -> Vec<&Value>) -> HashSet<String> {
    let mut names = HashSet::new();
    for schema in [old, new] {
        let mut seen = HashSet::new();
        let mut todo = Vec::new();
        for root in roots(schema) {
            references(root, &mut todo);
        }
        while let Some(name) = todo.pop() {
            if let Some(def) = schema["$defs"].get(&name)
                && seen.insert(name)
            {
                references(def, &mut todo);
            }
        }
        names.extend(seen);
    }
    names
}

fn references(value: &Value, names: &mut Vec<String>) {
    match value {
        Value::Object(object) => {
            for (key, inner) in object {
                match (key.as_str(), inner) {
                    ("$ref", Value::String(target)) => {
                        if let Some(name) = target.strip_prefix("#/$defs/") {
                            names.push(name.to_owned());
                        }
                    }
                    _ => references(inner, names),
                }
            }
        }
        Value::Array(items) => {
            for item in items {
                references(item, names);
            }
        }
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => {}
    }
}

const BRANCHES: [&str; 2] = ["oneOf", "anyOf"];

fn type_changes(name: &str, was: &Value, now: &Value, held: Held, problems: &mut Vec<String>) {
    if let (Some(properties), Some(current)) =
        (was["properties"].as_object(), now["properties"].as_object())
    {
        for (property, schema) in properties {
            match current.get(property) {
                None => problems.push(format!("{name}.{property} was removed")),
                Some(retyped) if retyped != schema => property_changes(
                    &format!("{name}.{property}"),
                    schema,
                    retyped,
                    held,
                    problems,
                ),
                Some(_) => {}
            }
        }
        required_changes(name, was, now, current, held, problems);
    } else {
        if without(was, &["enum", "oneOf", "anyOf"]) != without(now, &["enum", "oneOf", "anyOf"])
            || was["enum"].is_array() != now["enum"].is_array()
        {
            problems.push(format!("the type {name} was retyped from {was} to {now}"));
            return;
        }
        if let (Some(values), Some(current)) = (was["enum"].as_array(), now["enum"].as_array()) {
            for value in values.iter().filter(|value| !current.contains(value)) {
                problems.push(format!("{name} lost the value {value}"));
            }
            if held.answer {
                for value in current.iter().filter(|value| !values.contains(value)) {
                    problems.push(format!("{name} gained the value {value} in an answer"));
                }
            }
        }
    }
    for keyword in BRANCHES {
        branch_changes(name, keyword, was, now, held, problems);
    }
}

fn property_changes(label: &str, was: &Value, now: &Value, held: Held, problems: &mut Vec<String>) {
    if without(was, &["enum"]) != without(now, &["enum"]) {
        problems.push(format!("{label} was retyped from {was} to {now}"));
        return;
    }
    match (was["enum"].as_array(), now["enum"].as_array()) {
        (Some(values), Some(current)) => {
            for value in values.iter().filter(|value| !current.contains(value)) {
                problems.push(format!("{label} lost the value {value}"));
            }
        }
        (None, Some(_)) if held.request => {
            problems.push(format!("{label} was narrowed from {was} to {now}"));
        }
        (Some(_), None) | (None, Some(_) | None) => {}
    }
}

fn required_changes(
    name: &str,
    was: &Value,
    now: &Value,
    current: &Map<String, Value>,
    held: Held,
    problems: &mut Vec<String>,
) {
    let required = |schema: &Value| {
        schema["required"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .map(str::to_owned)
            .collect::<Vec<_>>()
    };
    let (before, after) = (required(was), required(now));
    if held.answer {
        for property in before
            .iter()
            .filter(|property| !after.contains(property) && current.contains_key(*property))
        {
            problems.push(format!(
                "{name}.{property} is no longer required in an answer"
            ));
        }
    }
    if held.request {
        for property in after.iter().filter(|property| !before.contains(property)) {
            problems.push(format!("{name}.{property} became required in a request"));
        }
    }
}

fn branch_changes(
    name: &str,
    keyword: &str,
    was: &Value,
    now: &Value,
    held: Held,
    problems: &mut Vec<String>,
) {
    let branches = |schema: &Value| {
        schema[keyword]
            .as_array()
            .into_iter()
            .flatten()
            .map(|branch| (branch_key(branch), branch.clone()))
            .collect::<Vec<_>>()
    };
    let (before, mut after) = (branches(was), branches(now));
    for (key, branch) in before {
        match after.iter().position(|(other, _)| *other == key) {
            Some(index) => {
                let (_, kept) = after.remove(index);
                type_changes(&format!("{name}[{key}]"), &branch, &kept, held, problems);
            }
            None => problems.push(format!("{name} lost the {keyword} branch {branch}")),
        }
    }
    if held.answer {
        for (_, branch) in after {
            problems.push(format!(
                "{name} gained the {keyword} branch {branch} in an answer"
            ));
        }
    }
}

fn branch_key(branch: &Value) -> String {
    let tags = entries(&branch["properties"])
        .filter_map(|(property, schema)| Some(format!("{property}={}", schema.get("const")?)))
        .collect::<Vec<_>>();
    if !tags.is_empty() {
        return tags.join(",");
    }
    match branch.get("$ref") {
        Some(Value::String(target)) => target.clone(),
        _ => branch.to_string(),
    }
}

fn without(schema: &Value, keys: &[&str]) -> Value {
    let mut rest = schema.clone();
    if let Some(object) = rest.as_object_mut() {
        for key in keys {
            object.remove(*key);
        }
    }
    rest
}
