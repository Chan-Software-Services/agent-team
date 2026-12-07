use std::fmt::Write;
use std::path::{Path, PathBuf};

use team_api::client::Client;
use team_api::wire::{PostRequest, PostTo};
use team_model::error::{Error, FileAction, Reason};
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

pub fn run(platform: &dyn Platform, role: Option<&str>, asked: Asked) -> Result<String, Error> {
    if role.is_some_and(|role| !matches!(role, "coordinator" | "assistant")) {
        return Err(Error::bug(Reason::NotBuiltYet(
            "a worker session's team post".to_owned(),
        )));
    }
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

fn request(asked: Asked) -> Result<PostRequest, Error> {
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

fn absolute(path: &Path) -> Result<PathBuf, Error> {
    std::path::absolute(path).map_err(|error| {
        Error::unavailable(Reason::PathUnavailable {
            action: FileAction::Read,
            path: path.to_path_buf(),
            cause: error.to_string(),
        })
    })
}
