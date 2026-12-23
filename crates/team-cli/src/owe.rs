use team_api::client::{Client, ClientError};
use team_api::wire::{OweAddRequest, OweAdding, OweDoneRequest, OweEnd, OweRenewRequest};
use team_model::error::TeamdReason;
use team_platform::Platform;

pub struct Adding {
    pub task: String,
    pub text: String,
    pub place: String,
    pub until: Option<String>,
    pub review: bool,
    pub review_by: Option<String>,
    pub list: Option<String>,
}

pub fn by(assistant: bool) -> String {
    if assistant {
        "assistant"
    } else {
        "coordinator"
    }
    .to_owned()
}

fn end(until: Option<String>, review_by: Option<String>) -> OweEnd {
    match (until, review_by) {
        (Some(condition), _) => OweEnd::Until(condition),
        (None, Some(date)) => OweEnd::ReviewBy(date),
        (None, None) => OweEnd::Review,
    }
}

fn client(platform: &dyn Platform) -> Result<Client, ClientError> {
    Client::connect(&platform.runtime_dir(), &platform.team_home()?)
}

pub fn list(
    platform: &dyn Platform,
    list: Option<&str>,
    json: bool,
) -> Result<String, ClientError> {
    let mut answer = client(platform)?.owe_list()?;
    if let Some(list) = list {
        answer.owes.retain(|owe| owe.by.as_deref() == Some(list));
    }
    if json {
        return serde_json::to_string(&answer)
            .map(|json| json + "\n")
            .map_err(|error| {
                ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
            });
    }
    Ok(answer
        .owes
        .iter()
        .map(|owe| format!("{}\n", owe.line))
        .collect())
}

pub fn add(platform: &dyn Platform, by: String, adding: Adding) -> Result<String, ClientError> {
    let review_by = adding.review_by.filter(|_| !adding.review);
    let request = OweAddRequest {
        by,
        list: adding.list,
        adding: OweAdding::New {
            task: adding.task,
            text: adding.text,
            place: adding.place,
            end: end(adding.until, review_by),
        },
    };
    let answer = client(platform)?.owe_add(&request)?;
    Ok(format!("{}\n", answer.id))
}

pub fn import(
    platform: &dyn Platform,
    by: String,
    list: String,
    line: String,
) -> Result<String, ClientError> {
    let request = OweAddRequest {
        by,
        list: Some(list),
        adding: OweAdding::Import { line },
    };
    let answer = client(platform)?.owe_add(&request)?;
    Ok(if answer.moved {
        format!("moved {} {}\n", answer.id, answer.line)
    } else {
        "kept: it is a request already\n".to_owned()
    })
}

pub fn done(platform: &dyn Platform, by: String, id: String) -> Result<String, ClientError> {
    let answer = client(platform)?.owe_done(&OweDoneRequest { by, id })?;
    Ok(format!("removed {} {}\n", answer.id, answer.line))
}

pub fn renew(
    platform: &dyn Platform,
    by: String,
    id: String,
    review_by: Option<String>,
    reason: String,
) -> Result<String, ClientError> {
    let answer = client(platform)?.owe_renew(&OweRenewRequest {
        by,
        id,
        end: end(None, review_by),
        reason,
    })?;
    Ok(format!(
        "renewed {} as {}: {}\n",
        answer.old, answer.id, answer.line
    ))
}
