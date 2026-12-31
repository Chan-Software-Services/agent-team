use std::borrow::Cow;

use serde_json::{Number, Value};

use crate::contract::{CONTRACT, FieldType, KindSpec, whole_number_string};
use crate::error::{Error, LedgerReason};
use crate::event::{Event, EventKind, LegacyKind, Recorded};
use crate::ids::{TaskId, Ts};
use crate::rename;

type Step = fn(Value) -> Value;

const STEPS: [Step; 7] = [
    numbers_step,
    names_step,
    no_writer_step,
    setting_kind_step,
    trial_kind_step,
    on_pass_step,
    no_work_left_step,
];

pub const CURRENT_VERSION: u64 = STEPS.len() as u64;

const WRITER_RECORDED_FROM: u64 = 3;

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
        return Err(Error::from(LedgerReason::NewerSchema {
            line: number,
            version,
        }));
    }
    let ts = Ts::new(text(number, line, "ts")?)
        .map_err(|error| unreadable(number, error.to_string()))?;
    let task = TaskId::new(text(number, line, "task")?)
        .map_err(|error| unreadable(number, error.to_string()))?;
    let line = in_the_current_version(version, line);
    let writer = if version < WRITER_RECORDED_FROM {
        Recorded::NotRecorded
    } else {
        Recorded::Known(text(number, &line, "writer")?.to_owned())
    };
    let kind = text(number, &line, "event")?;
    let kind = match LegacyKind::from_name(kind).filter(|_| version == 0) {
        Some(legacy) => EventKind::Legacy(legacy),
        None => {
            EventKind::read(kind, &line).map_err(|error| unreadable(number, error.to_string()))?
        }
    };
    Ok(Event {
        ts,
        task,
        writer,
        kind,
    })
}

fn in_the_current_version(version: u64, line: &Value) -> Cow<'_, Value> {
    (0..)
        .zip(STEPS)
        .filter(|(from, _)| *from >= version)
        .fold(Cow::Borrowed(line), |line, (_, step)| {
            Cow::Owned(step(line.into_owned()))
        })
}

fn numbers_step(mut line: Value) -> Value {
    let types = line
        .get("event")
        .and_then(Value::as_str)
        .and_then(|kind| CONTRACT.kind(rename::new_kind(kind).unwrap_or(kind)))
        .map(KindSpec::field_types)
        .unwrap_or_default();
    for (field, want) in types {
        if want == FieldType::Numbers
            && let Some(value) = line.get_mut(field)
        {
            *value = numbers_from_strings(value);
        }
    }
    line
}

fn names_step(line: Value) -> Value {
    rename::wire_upcast(&line)
}

fn no_writer_step(mut line: Value) -> Value {
    if let Value::Object(fields) = &mut line {
        fields.remove("writer");
    }
    line
}

fn setting_kind_step(line: Value) -> Value {
    line
}

fn trial_kind_step(line: Value) -> Value {
    line
}

fn on_pass_step(line: Value) -> Value {
    line
}

fn no_work_left_step(line: Value) -> Value {
    line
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
            .parse::<u64>()
            .map_or_else(|_| item.clone(), |whole| Value::Number(Number::from(whole))),
        Some(_) | None => item.clone(),
    }
}

fn text<'line>(number: usize, line: &'line Value, key: &str) -> Result<&'line str, Error> {
    match line.get(key) {
        Some(Value::String(text)) => Ok(text),
        Some(held) => Err(unreadable(number, format!("{key} is {held}, not a string"))),
        None => Err(unreadable(number, format!("missing {key}"))),
    }
}

fn unreadable(number: usize, problem: String) -> Error {
    Error::from(LedgerReason::UnreadableLine {
        line: number,
        problem,
    })
}
