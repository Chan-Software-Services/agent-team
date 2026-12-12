use std::collections::BTreeSet;

use schemars::consts::meta_schemas::DRAFT2020_12;
use schemars::generate::{SchemaGenerator, SchemaSettings};
use serde_json::{Map, Value};
use team_model::authority::Verb;
use team_model::report::{Report, Verdict};

use crate::verbs::route;
use crate::wire::{
    API_VERSION, AdoptInboxAnswer, AnswerAskAnswer, AnswerAskRequest, AppendAnswer, AppendRequest,
    AskAnswer, AskRequest, ConversationArchiveAnswer, ConversationArchiveRequest,
    ConversationOpenAnswer, ConversationOpenRequest, DoorJobResult, DoorResultAnswer,
    ErrorEnvelope, EventsQuery, FindingsListAnswer, FindingsRecordAnswer, FindingsRecordRequest,
    FindingsTriageAnswer, FindingsTriageRequest, Hello, InboxAnswer, LeaseAnchorRequest,
    LeaseAnswer, LeaseCheckAnswer, LeaseReleaseRequest, LeaseStatusAnswer, LeaseTakeRequest,
    LogWordAnswer, LogWordRequest, MemoryApproveAnswer, MemoryApproveRequest, MemoryCollectAnswer,
    MemoryCollectRequest, MemoryDropAnswer, MemoryDropRequest, MemoryListAnswer,
    MemoryTicketAnswer, MemoryTicketRequest, NoticeJudgeAnswer, NoticeJudgeRequest,
    NoticeListAnswer, OweAddAnswer, OweAddRequest, OweDoneAnswer, OweDoneRequest, OweRenewAnswer,
    OweRenewRequest, PostAnswer, PostInboxAnswer, PostInboxRequest, PostRequest, QueueAmendRequest,
    QueueAnswer, QueueApproveRequest, QueueChangeAnswer, QueueDropRequest, QueueProposeRequest,
    QueueSetRequest, QueueTakeRequest, ReadWordAnswer, ReadWordRequest, ReportShowAnswer,
    SessionsAnswer, Status, StreamFrame, UptakeAnswer, UptakeQuery, UptimeRunAnswer,
    UptimeStatusAnswer,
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
        Verb::QueuePropose => (
            Some(generator.subschema_for::<QueueProposeRequest>().to_value()),
            Some(generator.subschema_for::<QueueChangeAnswer>().to_value()),
        ),
        Verb::QueueAmend => (
            Some(generator.subschema_for::<QueueAmendRequest>().to_value()),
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
        Verb::MemoryApprove => (
            Some(generator.subschema_for::<MemoryApproveRequest>().to_value()),
            Some(generator.subschema_for::<MemoryApproveAnswer>().to_value()),
        ),
        Verb::MemoryDrop => (
            Some(generator.subschema_for::<MemoryDropRequest>().to_value()),
            Some(generator.subschema_for::<MemoryDropAnswer>().to_value()),
        ),
        Verb::MemoryTicket => (
            Some(generator.subschema_for::<MemoryTicketRequest>().to_value()),
            Some(generator.subschema_for::<MemoryTicketAnswer>().to_value()),
        ),
    }
}

#[must_use]
pub fn breaking_changes(old: &Value, new: &Value) -> Vec<String> {
    let mut problems = Vec::new();
    let sent = sent_types(old);
    let mut answered = answered_types(old);
    answered.extend(answered_types(new));
    for (name, was) in entries(&old["$defs"]) {
        match new["$defs"].get(name) {
            None => problems.push(format!("the type {name} was removed")),
            Some(now) => type_changes(
                name,
                was,
                now,
                Reach {
                    sent: sent.contains(name),
                    answered: answered.contains(name),
                },
                &mut problems,
            ),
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
    }
    problems
}

fn entries(value: &Value) -> impl Iterator<Item = (&String, &Value)> {
    value.as_object().into_iter().flatten()
}

#[derive(Clone, Copy)]
struct Reach {
    sent: bool,
    answered: bool,
}

fn sent_types(schema: &Value) -> BTreeSet<String> {
    let mut queue: Vec<String> = Vec::new();
    for (_verb, entry) in entries(&schema["verbs"]) {
        refs_in(&entry["request"], &mut queue);
    }
    reached(schema, queue)
}

fn answered_types(schema: &Value) -> BTreeSet<String> {
    let mut queue: Vec<String> = Vec::new();
    for (_verb, entry) in entries(&schema["verbs"]) {
        refs_in(&entry["answer"], &mut queue);
    }
    refs_in(&schema["error"], &mut queue);
    reached(schema, queue)
}

fn reached(schema: &Value, mut queue: Vec<String>) -> BTreeSet<String> {
    let mut found = BTreeSet::new();
    while let Some(name) = queue.pop() {
        if found.insert(name.clone()) {
            refs_in(&schema["$defs"][name.as_str()], &mut queue);
        }
    }
    found
}

fn refs_in(value: &Value, found: &mut Vec<String>) {
    match value {
        Value::Object(object) => {
            for (key, inner) in object {
                match (key.as_str(), inner.as_str()) {
                    ("$ref", Some(target)) => {
                        found.extend(target.strip_prefix("#/$defs/").map(str::to_owned));
                    }
                    _ => refs_in(inner, found),
                }
            }
        }
        Value::Array(items) => items.iter().for_each(|item| refs_in(item, found)),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => {}
    }
}

fn type_changes(name: &str, was: &Value, now: &Value, reach: Reach, problems: &mut Vec<String>) {
    if let (Some(properties), Some(current)) =
        (was["properties"].as_object(), now["properties"].as_object())
    {
        for (property, schema) in properties {
            match current.get(property) {
                None => problems.push(format!("{name}.{property} was removed")),
                Some(retyped) if retyped != schema => {
                    property_changes(
                        &format!("{name}.{property}"),
                        schema,
                        retyped,
                        reach.sent,
                        problems,
                    );
                }
                Some(_) => {}
            }
        }
        return;
    }
    if let (Some(values), Some(current)) = (was["enum"].as_array(), now["enum"].as_array())
        && without_enum(was) == without_enum(now)
    {
        for value in values.iter().filter(|value| !current.contains(value)) {
            problems.push(format!("{name} lost the value {value}"));
        }
        if reach.answered {
            for value in current.iter().filter(|value| !values.contains(value)) {
                problems.push(format!("{name} gained the value {value}"));
            }
        }
        return;
    }
    if was != now {
        problems.push(format!("the type {name} was retyped from {was} to {now}"));
    }
}

fn property_changes(label: &str, was: &Value, now: &Value, sent: bool, problems: &mut Vec<String>) {
    if without_enum(was) != without_enum(now) {
        problems.push(format!("{label} was retyped from {was} to {now}"));
        return;
    }
    match (was["enum"].as_array(), now["enum"].as_array()) {
        (Some(values), Some(current)) => {
            for value in values.iter().filter(|value| !current.contains(value)) {
                problems.push(format!("{label} lost the value {value}"));
            }
        }
        (None, Some(_)) if sent => {
            problems.push(format!("{label} was narrowed from {was} to {now}"));
        }
        _ => {}
    }
}

fn without_enum(schema: &Value) -> Value {
    let mut rest = schema.clone();
    if let Some(object) = rest.as_object_mut() {
        object.remove("enum");
    }
    rest
}
