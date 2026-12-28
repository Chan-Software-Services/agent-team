use std::collections::BTreeMap;

use serde_json::{Map, Value};
use team_model::contract::{
    APPENDED_FIELDS, REPORT_ID_FIELD, REPORT_KIND_FIELD, REPORT_SESSION_FIELD,
};
use team_model::event::Done;
use team_model::report::{Outcome, Verdict};

use super::intake;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Recorded {
    pub id: String,
    pub task: String,
    pub kind: String,
    pub session: String,
    pub at: String,
    pub events: Vec<Value>,
    pub review: Option<Value>,
    pub target: Option<String>,
}

impl Recorded {
    #[must_use]
    pub fn verdict(&self) -> Verdict {
        let pending: Vec<Value> = match &self.review {
            Some(Value::Object(review)) if self.kind == "verdict" => {
                let mut pending = Map::new();
                pending.insert("task".to_owned(), Value::from(self.task.as_str()));
                pending.insert("event".to_owned(), Value::from("review"));
                pending.extend(review.clone());
                vec![Value::Object(pending)]
            }
            _ => Vec::new(),
        };
        Verdict {
            id: self.id.clone(),
            outcome: Outcome::Recorded,
            events: self.events.clone(),
            next: intake::next(&self.task, &self.id, &pending),
            pending,
            problems: Vec::new(),
        }
    }
}

pub fn fold(reports: &mut BTreeMap<String, Recorded>, line: &Value) {
    let Some(fields) = line.as_object() else {
        return;
    };
    let Some(id) = text(fields, REPORT_ID_FIELD.0) else {
        return;
    };
    let recorded = reports.entry(id.to_owned()).or_insert_with(|| Recorded {
        id: id.to_owned(),
        task: text(fields, "task").unwrap_or_default().to_owned(),
        kind: text(fields, REPORT_KIND_FIELD.0)
            .unwrap_or_default()
            .to_owned(),
        session: text(fields, REPORT_SESSION_FIELD.0)
            .unwrap_or_default()
            .to_owned(),
        at: text(fields, "ts").unwrap_or_default().to_owned(),
        events: Vec::new(),
        review: None,
        target: None,
    });
    if text(fields, "event") == Some(Done::KIND) {
        if let Some(review) = fields.get("review") {
            recorded.review = Some(review.clone());
        }
        if let Some(target) = text(fields, "target") {
            recorded.target = Some(target.to_owned());
        }
    }
    recorded.events.push(Value::Object(
        fields
            .iter()
            .filter(|(key, _)| key.as_str() != "ts" && !APPENDED_FIELDS.contains(&key.as_str()))
            .map(|(key, value)| (key.clone(), value.clone()))
            .collect(),
    ));
}

fn text<'line>(fields: &'line Map<String, Value>, key: &str) -> Option<&'line str> {
    fields.get(key).and_then(Value::as_str)
}
