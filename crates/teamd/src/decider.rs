use std::sync::Arc;

use serde_json::Value;
use team_api::wire::{DeciderPacketAnswer, DeciderPacketRequest};
use team_core::bodies;
use team_model::consult::{self, Record};
use team_model::decider::{self, Question};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::ids::{AskId, BodyHash, TaskId};

use crate::api::Shared;
use crate::asks;
use crate::consults;

fn refused(why: String) -> Error {
    Error::from(ItemReason::ConsultsRefused(why))
}

pub async fn packet(
    shared: Arc<Shared>,
    request: DeciderPacketRequest,
) -> Result<DeciderPacketAnswer, Error> {
    let task = TaskId::new(request.task)?;
    let ask = AskId::new(request.id)?;
    let project = project_of(&shared, &task).await?;
    let question = chosen(decider::questions(&request.text), request.question)?;
    let judge = cited_packet(&shared, &question).await?;
    Ok(DeciderPacketAnswer {
        text: decider::classify_packet(
            &task,
            &project,
            &question.id(ask.as_str()),
            &question.text,
            judge.as_deref(),
        ),
    })
}

async fn project_of(shared: &Arc<Shared>, task: &TaskId) -> Result<String, Error> {
    asks::events_of(shared, task)
        .await?
        .iter()
        .find(|event| event.get("event").and_then(Value::as_str) == Some("opened"))
        .and_then(|opened| opened.get("project").and_then(Value::as_str))
        .map(str::to_owned)
        .ok_or_else(|| refused(format!("{task} was never opened")))
}

fn chosen(questions: Vec<Question>, number: Option<u32>) -> Result<Question, Error> {
    let held = questions.len();
    let mut matching = questions
        .into_iter()
        .filter(|question| number.is_none() || question.number == number);
    match (matching.next(), matching.next(), number) {
        (Some(question), None, _) => Ok(question),
        (Some(_), Some(_), None) => Err(refused(format!(
            "the file holds {held} questions: name one with --question"
        ))),
        (Some(_), Some(_), Some(number)) => Err(refused(format!(
            "the file holds more than one question Q{number}"
        ))),
        (None, _, Some(number)) => Err(refused(format!("the file holds no question Q{number}"))),
        (None, _, None) => Err(refused("the file holds no question".to_owned())),
    }
}

async fn cited_packet(shared: &Shared, question: &Question) -> Result<Option<String>, Error> {
    let Some((reference, _)) = decider::cited(question) else {
        return Ok(None);
    };
    let evidence = consults::evidence(shared).await?;
    let hashes: Vec<BodyHash> = evidence
        .consulted
        .iter()
        .map(|consulted| consulted.record.clone())
        .collect();
    let Some(hash) = consult::resolve_ref(reference, &hashes).ok().flatten() else {
        return Ok(None);
    };
    let store = consult::store_dir(
        evidence
            .consulted
            .iter()
            .find(|consulted| &consulted.record == hash)
            .and_then(|consulted| consulted.task.as_ref()),
    );
    let home = shared.platform.team_home()?;
    let platform = Arc::clone(&shared.platform);
    let hash = hash.clone();
    let bytes = tokio::task::spawn_blocking(move || {
        bodies::read_in(platform.as_ref(), &home, &store, &hash)
    })
    .await
    .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))??;
    let record = bytes
        .and_then(|bytes| String::from_utf8(bytes).ok())
        .and_then(|text| Record::parse(&text).ok());
    Ok(record.as_ref().and_then(|record| {
        decider::cite_of(question, std::slice::from_ref(record))
            .map(|cite| cite.record.packet.text().to_owned())
    }))
}
