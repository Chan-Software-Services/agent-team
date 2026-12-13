use std::io::Write;
use std::path::Path;

use serde::Deserialize;
use team_api::client::{Client, ClientError};
use team_api::wire::{NoticeJudgeRequest, NoticeProblem, NoticeShown};
use team_model::error::{ItemReason, TeamdReason};
use team_platform::Platform;

use crate::ask::after;

#[derive(Deserialize)]
#[serde(untagged)]
enum Problems {
    Listed(Vec<NoticeProblem>),
    Given {
        problems: Vec<NoticeProblem>,
        #[serde(default)]
        ends: std::collections::BTreeMap<String, String>,
        #[serde(default)]
        close: Vec<String>,
    },
}

fn refused(why: String) -> ClientError {
    ClientError::local(ItemReason::NoticeRefused(why))
}

pub fn request(
    source: &str,
    problems: &Path,
    remind: Option<u64>,
    bytes: &[u8],
) -> Result<NoticeJudgeRequest, ClientError> {
    let read: Problems = serde_json::from_slice(bytes).map_err(|error| {
        refused(format!(
            "{} is not a JSON array of problems or an object of problems, ends and close: {error}",
            problems.display()
        ))
    })?;
    let (problems, ends, close) = match read {
        Problems::Listed(problems) => (problems, Default::default(), Vec::new()),
        Problems::Given {
            problems,
            ends,
            close,
        } => (problems, ends, close),
    };
    Ok(NoticeJudgeRequest {
        source: source.to_owned(),
        problems,
        ends,
        close,
        remind,
    })
}

pub fn judge(
    platform: &dyn Platform,
    (source, problems, remind): (&str, &Path, Option<u64>),
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    let bytes = std::fs::read(problems)
        .map_err(|error| refused(format!("cannot read {}: {error}", problems.display())))?;
    let request = request(source, problems, remind, &bytes)?;
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.notice_judge(&request)?;
    after("team notice judge", answer.push.as_ref(), stderr);
    serde_json::to_string(&answer)
        .map(|json| json + "\n")
        .map_err(|error| ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string())))
}

pub fn list(platform: &dyn Platform, digest: bool, json: bool) -> Result<String, ClientError> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let mut answer = client.notice_list()?;
    if digest {
        answer.notices.retain(|notice| notice.digest);
    }
    answer
        .notices
        .sort_by(|one, other| one.opened.cmp(&other.opened));
    if json {
        return serde_json::to_string(&answer)
            .map(|json| json + "\n")
            .map_err(|error| {
                ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
            });
    }
    Ok(answer
        .notices
        .iter()
        .map(|notice| line(notice, digest))
        .collect())
}

fn line(notice: &NoticeShown, digest: bool) -> String {
    if digest {
        format!("- {}\n", notice.text)
    } else {
        format!("{} ({}): {}\n", notice.id, notice.state, notice.text)
    }
}
