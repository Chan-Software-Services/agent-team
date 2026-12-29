use std::path::PathBuf;
use std::sync::Arc;

use serde_json::{Value, json};
use team_api::wire::{
    DeciderPacketAnswer, DeciderPacketRequest, DeciderScoreAnswer, DeciderScoreRequest,
};
use team_core::{bodies, installed};
use team_model::consult::{self, Consulted, Record};
use team_model::decider::{self, Question};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::ids::{AskId, BodyHash, TaskId};
use team_model::preference;
use team_model::score::{self, Run, Scored};

use crate::api::Shared;
use crate::asks;
use crate::consults;
use crate::posts;

const SCORES: &str = "logs no score; the holder's teamd logs it.";
const SCORED: &str = "decider-scored";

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

pub async fn score(
    shared: Arc<Shared>,
    request: DeciderScoreRequest,
) -> Result<DeciderScoreAnswer, Error> {
    posts::lease_refusal(&shared, SCORES).await?;
    let test = asks::task_of(&request.task, |why| refused(why.to_owned()))?;
    project_of(&shared, &test).await?;
    let records = records_of(&shared, &test).await?;
    let earlier: Vec<Scored> = asks::events_of(&shared, &TaskId::team())
        .await?
        .iter()
        .filter(|event| event.get("event").and_then(Value::as_str) == Some(SCORED))
        .filter_map(|event| event.as_object().and_then(Scored::from_line))
        .collect();
    let home = shared.platform.team_home()?;
    let user = std::env::var_os("HOME").map_or_else(PathBuf::new, PathBuf::from);
    let code = shared.code.clone();
    let platform = Arc::clone(&shared.platform);
    let (preferences, marks) = blocking(move || {
        let preferences = platform.read(&home.join(preference::FILE))?;
        let marks = installed::marks(platform.as_ref(), &user, &code)
            .map_err(|unread| refused(unread.to_string()))?;
        Ok((preferences, marks))
    })
    .await?;
    let preferences = String::from_utf8_lossy(&preferences.unwrap_or_default()).into_owned();
    let fingerprint = marks.fingerprint();
    let scored = score::score(&Run {
        test: &test,
        case_file: &request.cases,
        preferences: &preferences,
        records: &records,
        classifier_mark: &marks.classifier,
        consultant_mark: &marks.consultant,
        fingerprint: &fingerprint,
        tokens: request.tokens.as_deref(),
        against: request.against.as_deref(),
        earlier: &earlier,
    })
    .map_err(|refusals| refused(refusals.to_string()))?;
    let mut line = scored.line;
    line.insert("ts".to_owned(), json!(posts::now()));
    line.insert("task".to_owned(), json!(TaskId::team().as_str()));
    line.insert("event".to_owned(), json!(SCORED));
    posts::append_all(&shared, vec![Value::Object(line).to_string()], None).await?;
    Ok(DeciderScoreAnswer {
        text: scored.report,
    })
}

async fn records_of(shared: &Shared, test: &TaskId) -> Result<Vec<Record>, Error> {
    let evidence = consults::evidence(shared).await?;
    let mut records = Vec::new();
    for consulted in &evidence.consulted {
        if consulted.task.as_ref().is_some_and(|task| task != test) {
            continue;
        }
        records.extend(record_of(shared, consulted).await?);
    }
    Ok(records)
}

async fn record_of(shared: &Shared, consulted: &Consulted) -> Result<Option<Record>, Error> {
    let store = consult::store_dir(consulted.task.as_ref());
    let home = shared.platform.team_home()?;
    let platform = Arc::clone(&shared.platform);
    let hash = consulted.record.clone();
    let bytes = blocking(move || bodies::read_in(platform.as_ref(), &home, &store, &hash)).await?;
    Ok(bytes
        .and_then(|bytes| String::from_utf8(bytes).ok())
        .and_then(|text| Record::parse(&text).ok()))
}

async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, Error> + Send + 'static,
) -> Result<T, Error> {
    tokio::task::spawn_blocking(work)
        .await
        .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?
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
    let Some(consulted) = evidence
        .consulted
        .iter()
        .find(|consulted| &consulted.record == hash)
    else {
        return Ok(None);
    };
    let record = record_of(shared, consulted).await?;
    Ok(record.as_ref().and_then(|record| {
        decider::cite_of(question, std::slice::from_ref(record))
            .map(|cite| cite.record.packet.text().to_owned())
    }))
}
