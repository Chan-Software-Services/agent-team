use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde_json::json;
use team_api::client::Client;
use team_api::wire::{AnswerAskRequest, AskRequest, PushDue};
use team_model::error::{Error, FileAction, Reason};
use team_model::ids::TaskId;
use team_platform::Platform;

pub struct Asked {
    pub task: String,
    pub id: String,
    pub file: PathBuf,
    pub from: Option<String>,
    pub script: Option<PathBuf>,
    pub tickets: Option<String>,
    pub attach: Vec<PathBuf>,
}

pub fn ask(platform: &dyn Platform, asked: Asked, stderr: &mut dyn Write) -> Result<String, Error> {
    TaskId::new(&asked.task)?;
    let request = AskRequest {
        task: asked.task,
        id: asked.id,
        file: absolute(&asked.file)?,
        from: asked.from,
        script: asked.script.as_deref().map(absolute).transpose()?,
        tickets: asked
            .tickets
            .map(|tickets| tickets.split(',').map(str::to_owned).collect())
            .unwrap_or_default(),
        attach: asked
            .attach
            .iter()
            .map(|path| absolute(path))
            .collect::<Result<_, _>>()?,
    };
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.ask(&request)?;
    after("team ask", answer.push.as_ref(), stderr);
    Ok(format!(
        "{}\n",
        json!({"task": answer.task, "id": answer.id, "question": answer.question, "ping": answer.ping})
    ))
}

pub struct Answered {
    pub words: Vec<String>,
    pub channel: Option<String>,
    pub item: Option<u32>,
}

pub fn answer(
    platform: &dyn Platform,
    answered: Answered,
    stderr: &mut dyn Write,
) -> Result<String, Error> {
    let mut words = answered.words.into_iter();
    let request = if let Some(item) = answered.item {
        AnswerAskRequest {
            task: None,
            id: None,
            item: Some(item),
            message: words.next().unwrap_or_default(),
            channel: answered.channel,
        }
    } else {
        let task = words.next().unwrap_or_default();
        TaskId::new(&task)?;
        AnswerAskRequest {
            task: Some(task),
            id: words.next(),
            item: None,
            message: words.next().unwrap_or_default(),
            channel: answered.channel,
        }
    };
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.answer_ask(&request)?;
    after("team answer", answer.push.as_ref(), stderr);
    Ok(answer.text.iter().map(|line| format!("{line}\n")).collect())
}

fn after(command: &str, push: Option<&PushDue>, stderr: &mut dyn Write) {
    let lib = lib();
    if let Some(push) = push {
        let mut arguments = push.tasks.clone();
        arguments.push("--".to_owned());
        arguments.extend(push.kinds.iter().cloned());
        match Command::new(lib.join("ledger-push"))
            .args(&arguments)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .output()
        {
            Ok(output) => {
                let _ignored = stderr.write_all(&output.stderr);
            }
            Err(error) => {
                let _ignored = writeln!(
                    stderr,
                    "{command}: the ledger is not on origin yet (bin/lib/ledger-push could not run: {error}); the next checkpoint pushes it"
                );
            }
        }
    }
    let said = Command::new(lib.join("../team-inbox"))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .output();
    let why = match said {
        Ok(output) if output.status.success() => return,
        Ok(output) => String::from_utf8_lossy(&output.stderr)
            .lines()
            .find(|line| !line.trim().is_empty())
            .map_or_else(
                || "team-inbox failed".to_owned(),
                |line| line.strip_prefix("team-inbox: ").unwrap_or(line).to_owned(),
            ),
        Err(error) => format!("team-inbox could not run: {error}"),
    };
    let _ignored = writeln!(stderr, "{command}: waiting.md is not updated: {why}");
}

fn lib() -> PathBuf {
    std::env::var_os("TEAM_LIB")
        .filter(|lib| !lib.is_empty())
        .map_or_else(
            || PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/../../bin/lib")),
            PathBuf::from,
        )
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
