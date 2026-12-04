pub mod builder;
pub mod intake;
pub mod reviewer;
pub mod simple;
pub mod store;

use std::path::Path;

use serde_json::{Map, Value};
use team_model::ids::TaskId;
use team_model::report::Body;
use team_platform::Platform;
use team_vcs::vcs::Vcs;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sender {
    pub role: String,
    pub session: String,
}

pub struct Context<'a> {
    pub platform: &'a dyn Platform,
    pub home: &'a Path,
    pub code: &'a Path,
    pub vcs: &'a dyn Vcs,
}

/// What a report logs: its events, and each problem that did not stop it, which its verdict
/// gives the coordinator.
#[derive(Debug, Clone, PartialEq)]
pub struct Logged {
    pub events: Vec<Value>,
    pub problems: Vec<String>,
}

pub fn events(
    context: &Context<'_>,
    task: &TaskId,
    sender: &Sender,
    body: &Body,
) -> Result<Logged, Vec<String>> {
    let mut problems = Vec::new();
    let events = match body {
        Body::Question(question) => simple::question(sender, question),
        Body::Blocked(blocked) => simple::blocked(sender, blocked),
        Body::AllowedWay(allowed) => simple::allowed_way(sender, allowed),
        Body::NeedToolkit(need) => simple::need_toolkit(sender, need),
        Body::Paused(paused) => simple::paused(sender, paused),
        Body::Failed(failed) => simple::failed(failed),
        Body::Injection(injection) => simple::injection(sender, injection),
        Body::TicketDone(done) => builder::ticket_done(sender, done),
        Body::ReviewReady(ready) => builder::review_ready(sender, ready),
        Body::MergedBase(merged) => builder::merged_base(sender, merged),
        Body::Pr(pr) => builder::pr(context, task, pr, &mut problems),
        Body::Verdict(_) => Err(vec![
            "the verdict report is checked with the reviewer's facts, which teamd reads".to_owned(),
        ]),
        Body::Gate(gate) => reviewer::gate(gate),
        Body::Done(done) => reviewer::done(sender, done),
    }?;
    Ok(Logged {
        events: events
            .into_iter()
            .map(|(event, fields)| event_value(task, event, fields))
            .collect(),
        problems,
    })
}

pub(crate) fn event_value(task: &TaskId, event: &str, fields: Fields) -> Value {
    let mut object = Map::new();
    object.insert("task".to_owned(), Value::from(task.as_str()));
    object.insert("event".to_owned(), Value::from(event));
    object.extend(fields);
    Value::Object(object)
}

pub type Fields = Vec<(String, Value)>;
