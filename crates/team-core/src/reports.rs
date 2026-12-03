pub mod builder;
pub mod outbox;
pub mod reviewer;
pub mod simple;

use serde_json::{Map, Value};
use team_model::ids::TaskId;
use team_model::report::Body;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sender {
    pub role: String,
    pub session: String,
}

pub fn events(task: &TaskId, sender: &Sender, body: &Body) -> Result<Vec<Value>, Vec<String>> {
    let kind = body.kind();
    let events = match body {
        Body::Question(question) => simple::question(sender, question),
        Body::Blocked(blocked) => simple::blocked(sender, blocked),
        Body::AllowedWay(allowed) => simple::allowed_way(sender, allowed),
        Body::NeedToolkit(need) => simple::need_toolkit(sender, need),
        Body::Paused(paused) => simple::paused(sender, paused),
        Body::Failed(failed) => simple::failed(failed),
        Body::Injection(injection) => simple::injection(sender, injection),
        Body::TicketDone(_) | Body::ReviewReady(_) | Body::MergedBase(_) | Body::Pr(_) => {
            builder::events(kind)
        }
        Body::Verdict(_) => Err(vec![
            "the verdict report is checked with the reviewer's facts, which teamd reads".to_owned(),
        ]),
        Body::Gate(gate) => reviewer::gate(gate),
        Body::Done(done) => reviewer::done(sender, done),
    }?;
    Ok(events
        .into_iter()
        .map(|(event, fields)| event_value(task, event, fields))
        .collect())
}

pub(crate) fn event_value(task: &TaskId, event: &str, fields: Fields) -> Value {
    let mut object = Map::new();
    object.insert("task".to_owned(), Value::from(task.as_str()));
    object.insert("event".to_owned(), Value::from(event));
    object.extend(fields);
    Value::Object(object)
}

pub type Fields = Vec<(String, Value)>;
