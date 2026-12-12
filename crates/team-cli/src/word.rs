use std::io::Write;

use serde_json::Value;
use team_api::client::{Client, ClientError};
use team_api::wire::{LogWordRequest, ReadWordRequest};
use team_model::error::{TeamdReason, WordReason};
use team_platform::Platform;

use crate::ask::after;

pub struct Read {
    pub message: String,
    pub kind: String,
    pub task: Option<String>,
    pub places: Vec<String>,
    pub since: Option<String>,
}

pub fn read(platform: &dyn Platform, read: Read) -> Result<String, ClientError> {
    let request = ReadWordRequest {
        message: read.message,
        kind: read.kind,
        task: read.task,
        places: read.places,
        since: read.since,
    };
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.read_word(&request)?;
    let line = serde_json::to_string(&answer)
        .map_err(|error| ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string())))?;
    Ok(format!("{line}\n"))
}

pub fn log(
    platform: &dyn Platform,
    line: &str,
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    let line: Value = serde_json::from_str(line).map_err(|error| {
        ClientError::local(WordReason::WordRefused(format!(
            "team word log takes one ledger line, a JSON object: {error}"
        )))
    })?;
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.log_word(&LogWordRequest { line })?;
    after("team word log", answer.push.as_ref(), stderr);
    Ok(String::new())
}
