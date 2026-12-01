use std::borrow::Cow;

use serde_json::{Map, Number, Value};

use crate::contract::{CONTRACT, FieldType, whole_number, whole_number_string};
use crate::error::{Error, Reason};
use crate::event::{Event, EventKind};
use crate::ids::{TaskId, Ts};

pub const CURRENT_VERSION: u64 = 1;

pub fn version(number: usize, line: &Value) -> Result<u64, Error> {
    match line.get("v") {
        None => Ok(0),
        Some(held) => held.as_u64().ok_or_else(|| {
            unreadable(
                number,
                format!("v is {held}, not a schema version, a whole number"),
            )
        }),
    }
}

pub fn upcast(number: usize, line: &Value) -> Result<Event, Error> {
    if !line.is_object() {
        return Err(unreadable(number, "not a JSON object".to_owned()));
    }
    let version = version(number, line)?;
    if version > CURRENT_VERSION {
        return Err(Error::unavailable(Reason::NewerSchema {
            line: number,
            version,
        }));
    }
    let ts = Ts::new(text(number, line, "ts")?)
        .map_err(|error| unreadable(number, error.to_string()))?;
    let task = TaskId::new(text(number, line, "task")?)
        .map_err(|error| unreadable(number, error.to_string()))?;
    let kind = text(number, line, "event")?;
    let read = if version == 0 {
        Cow::Owned(from_version_0(kind, line))
    } else {
        Cow::Borrowed(line)
    };
    let kind = EventKind::read(kind, &read)
        .map_err(|error| unreadable(number, format!("a {kind}: {error}")))?;
    Ok(Event { ts, task, kind })
}

fn from_version_0(kind: &str, line: &Value) -> Value {
    let (Some(spec), Value::Object(object)) = (CONTRACT.kind(kind), line) else {
        return line.clone();
    };
    let types = spec.field_types();
    let mut upgraded = Map::new();
    for (name, value) in object {
        let want = types
            .iter()
            .find(|(field, _)| field == name)
            .map(|(_, want)| *want);
        let value = match want {
            Some(FieldType::Id) => id_from_number(value),
            Some(FieldType::Numbers) => numbers_from_strings(value),
            Some(
                FieldType::String
                | FieldType::Number
                | FieldType::Array
                | FieldType::Object
                | FieldType::Boolean
                | FieldType::Digits
                | FieldType::OneOf(_),
            )
            | None => value.clone(),
        };
        upgraded.insert(name.clone(), value);
    }
    Value::Object(upgraded)
}

fn id_from_number(value: &Value) -> Value {
    match value {
        Value::Number(id) if whole_number(value) && digits(&id.to_string()) => {
            Value::String(id.to_string())
        }
        Value::Null
        | Value::Bool(_)
        | Value::Number(_)
        | Value::String(_)
        | Value::Array(_)
        | Value::Object(_) => value.clone(),
    }
}

fn numbers_from_strings(value: &Value) -> Value {
    match value {
        Value::Array(items) => Value::Array(items.iter().map(number_from_string).collect()),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) | Value::Object(_) => {
            value.clone()
        }
    }
}

fn number_from_string(item: &Value) -> Value {
    match item.as_str() {
        Some(text) if whole_number_string(item) => text
            .trim_end_matches('\n')
            .parse::<u64>()
            .map_or_else(|_| item.clone(), |whole| Value::Number(Number::from(whole))),
        Some(_) | None => item.clone(),
    }
}

fn digits(text: &str) -> bool {
    !text.is_empty() && text.bytes().all(|byte| byte.is_ascii_digit())
}

fn text<'line>(number: usize, line: &'line Value, key: &str) -> Result<&'line str, Error> {
    match line.get(key) {
        Some(Value::String(text)) => Ok(text),
        Some(held) => Err(unreadable(number, format!("{key} is {held}, not a string"))),
        None => Err(unreadable(number, format!("missing {key}"))),
    }
}

fn unreadable(number: usize, problem: String) -> Error {
    Error::bug(Reason::UnreadableLine {
        line: number,
        problem,
    })
}
