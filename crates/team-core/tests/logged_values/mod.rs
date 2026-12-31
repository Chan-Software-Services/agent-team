use serde_json::{Map, Value};
use team_model::event::Reported;

pub fn values(task: &str, reported: &[Reported]) -> Vec<Value> {
    reported
        .iter()
        .map(|event| {
            let mut line = Map::new();
            line.insert("task".to_owned(), Value::from(task));
            line.insert("event".to_owned(), Value::from(event.kind()));
            line.extend(event.fields().expect("a reported event's fields"));
            Value::Object(line)
        })
        .collect()
}
