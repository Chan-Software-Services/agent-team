use std::fmt::Write;
use std::path::{Path, PathBuf};

use team_api::client::{Client, ClientError};
use team_api::wire::{PostRequest, PostTo};
use team_model::error::{FileAction, PlatformReason};
use team_model::ids::TaskId;
use team_platform::Platform;

pub struct Asked {
    pub task: Option<String>,
    pub coordinator: bool,
    pub assistant: bool,
    pub interview: Option<String>,
    pub file: Option<PathBuf>,
    pub attach: Vec<PathBuf>,
    pub retract: Option<String>,
}

pub fn run(platform: &dyn Platform, asked: Asked) -> Result<String, ClientError> {
    let request = request(asked)?;
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.post(&request)?;
    let mut text = String::new();
    if let Some(retracted) = answer.retracted {
        let _infallible = writeln!(text, "retracted {retracted}");
    }
    for message in answer.messages {
        let _infallible = writeln!(text, "{message}");
    }
    Ok(text)
}

fn request(asked: Asked) -> Result<PostRequest, ClientError> {
    let (to, task) = match (asked.coordinator, asked.assistant, asked.interview) {
        (true, _, _) => (PostTo::Coordinator, None),
        (false, true, _) => (PostTo::Assistant, None),
        (false, false, Some(task)) => (PostTo::Interview, Some(task)),
        (false, false, None) => (PostTo::Task, asked.task),
    };
    if let Some(task) = &task {
        TaskId::new(task)?;
    }
    Ok(PostRequest {
        to,
        task,
        file: asked.file.as_deref().map(absolute).transpose()?,
        attach: asked
            .attach
            .iter()
            .map(|path| absolute(path))
            .collect::<Result<_, _>>()?,
        retract: asked.retract,
    })
}

fn absolute(path: &Path) -> Result<PathBuf, ClientError> {
    std::path::absolute(path).map_err(|error| {
        ClientError::local(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: path.to_path_buf(),
            cause: error.to_string(),
        })
    })
}
