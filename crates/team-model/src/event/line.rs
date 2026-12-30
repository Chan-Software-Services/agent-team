use std::io;

use serde::Serialize;
use serde_json::ser::Formatter;
use serde_json::{Map, Value};

use super::EventKind;
use crate::error::{Error, LedgerReason};
use crate::ids::{TaskId, Ts};
use crate::upcast::{CURRENT_VERSION, upcast};

#[derive(Debug, Clone, PartialEq)]
pub struct NewEvent {
    ts: Ts,
    task: TaskId,
    kind: EventKind,
    given: Option<Map<String, Value>>,
}

impl NewEvent {
    #[must_use]
    pub fn new(ts: &Ts, task: &TaskId, kind: impl Into<EventKind>) -> NewEvent {
        NewEvent {
            ts: ts.clone(),
            task: task.clone(),
            kind: kind.into(),
            given: None,
        }
    }

    #[must_use]
    pub fn team(ts: &Ts, kind: impl Into<EventKind>) -> NewEvent {
        NewEvent::new(ts, &TaskId::team(), kind)
    }

    pub fn read(given: &Map<String, Value>, writer: &str) -> Result<NewEvent, Error> {
        let mut stamped = given.clone();
        stamp(&mut stamped, writer);
        let event = upcast(1, &Value::Object(stamped))?;
        Ok(NewEvent {
            ts: event.ts,
            task: event.task,
            kind: event.kind,
            given: Some(given.clone()),
        })
    }

    #[must_use]
    pub fn ts(&self) -> &Ts {
        &self.ts
    }

    #[must_use]
    pub fn task(&self) -> &TaskId {
        &self.task
    }

    #[must_use]
    pub fn kind(&self) -> &EventKind {
        &self.kind
    }

    pub fn object(&self) -> Result<Map<String, Value>, Error> {
        if let Some(given) = &self.given {
            return Ok(given.clone());
        }
        let mut object = Map::new();
        object.insert("ts".to_owned(), Value::from(self.ts.as_str()));
        object.insert("task".to_owned(), Value::from(self.task.as_str()));
        object.insert("event".to_owned(), Value::from(self.kind.kind()));
        match self.kind.fields() {
            Ok(Value::Object(fields)) => {
                object.extend(fields);
                Ok(object)
            }
            Ok(
                Value::Null
                | Value::Bool(_)
                | Value::Number(_)
                | Value::String(_)
                | Value::Array(_),
            ) => Err(self.unwritable("its fields are no object")),
            Err(error) => Err(self.unwritable(&error.to_string())),
        }
    }

    pub fn line(&self, writer: &str, prev: &str) -> Result<String, Error> {
        let mut object = self.object()?;
        stamp(&mut object, writer);
        object.insert("prev".to_owned(), Value::from(prev));
        Ok(compact(&Value::Object(object)))
    }

    fn unwritable(&self, problem: &str) -> Error {
        Error::from(LedgerReason::EventRefused(vec![format!(
            "a {} event does not serialize: {problem}",
            self.kind.kind()
        )]))
    }
}

fn stamp(object: &mut Map<String, Value>, writer: &str) {
    object.insert("writer".to_owned(), Value::from(writer));
    object.insert("v".to_owned(), Value::from(CURRENT_VERSION));
}

struct JqFormatter;

impl Formatter for JqFormatter {
    fn write_string_fragment<W>(&mut self, writer: &mut W, fragment: &str) -> io::Result<()>
    where
        W: ?Sized + io::Write,
    {
        let mut parts = fragment.split('\u{7f}');
        if let Some(first) = parts.next() {
            writer.write_all(first.as_bytes())?;
        }
        for part in parts {
            writer.write_all(b"\\u007f")?;
            writer.write_all(part.as_bytes())?;
        }
        Ok(())
    }
}

#[must_use]
pub fn compact(value: &Value) -> String {
    let mut bytes = Vec::new();
    let mut serializer = serde_json::Serializer::with_formatter(&mut bytes, JqFormatter);
    match value.serialize(&mut serializer) {
        Ok(()) => String::from_utf8(bytes).unwrap_or_else(|_| value.to_string()),
        Err(_) => value.to_string(),
    }
}
