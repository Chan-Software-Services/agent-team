use std::fmt;
use std::io::{self, Read as _, Write};

use serde_json::Value;
use team_api::client::{Client, ClientError};
use team_api::wire::{LogWordRequest, ReadWordRequest};
use team_core::approval;
use team_model::error::{TeamdReason, WordReason};
use team_model::ids::TaskId;
use team_platform::Platform;

use crate::ask::after;

const ANSWER_BYTES_AT_MOST: u64 = 64 * 1024;

#[derive(Debug)]
pub enum NotApproved {
    Unread(io::Error),
    TooLong,
    NotUtf8,
    Refused(approval::Refusal),
}

impl fmt::Display for NotApproved {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            NotApproved::Unread(error) => {
                write!(formatter, "the answer could not be read: {error}")
            }
            NotApproved::TooLong => formatter.write_str("the answer is over 64 KiB"),
            NotApproved::NotUtf8 => formatter.write_str("the answer is not UTF-8"),
            NotApproved::Refused(refusal) => refusal.fmt(formatter),
        }
    }
}

impl std::error::Error for NotApproved {}

pub fn approves(
    stdin: &mut dyn io::Read,
    task: &TaskId,
    item: Option<u32>,
) -> Result<(), NotApproved> {
    let mut answer = Vec::new();
    stdin
        .take(ANSWER_BYTES_AT_MOST + 1)
        .read_to_end(&mut answer)
        .map_err(NotApproved::Unread)?;
    if u64::try_from(answer.len()).map_or(true, |read| read > ANSWER_BYTES_AT_MOST) {
        return Err(NotApproved::TooLong);
    }
    let answer = String::from_utf8(answer).map_err(|_| NotApproved::NotUtf8)?;
    approval::approves(&answer, task, item).map_err(NotApproved::Refused)
}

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
