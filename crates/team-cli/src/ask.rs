use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde_json::{Map, Value, json};
use team_api::client::{Client, ClientError};
use team_api::paths::code_dir;
use team_api::wire::{AnswerAskRequest, AskRequest, PushDue};
use team_model::error::{FileAction, PlatformReason};
use team_model::ids::{AskId, TaskId};
use team_platform::Platform;

use crate::post;
use crate::resend::{self, Resend};

pub struct Asked {
    pub task: String,
    pub id: String,
    pub file: PathBuf,
    pub from: Option<String>,
    pub script: Option<PathBuf>,
    pub tickets: Option<String>,
    pub attach: Vec<PathBuf>,
}

pub fn task(word: &str) -> Result<String, String> {
    TaskId::new(word)
        .map(|_| word.to_owned())
        .map_err(|_| format!("{word} is not a task, which is T<n>"))
}

pub fn id(word: &str) -> Result<String, String> {
    match AskId::new(word) {
        Ok(ask) if !ask.is_legacy() => Ok(ask.into()),
        Ok(_) | Err(_) => Err(format!(
            "{word} is not an ask's id, which is letters, digits, dot, dash and underscore"
        )),
    }
}

pub fn discord_id(word: &str) -> Result<String, String> {
    if (1..=19).contains(&word.len())
        && !word.starts_with('0')
        && word.bytes().all(|byte| byte.is_ascii_digit())
    {
        Ok(word.to_owned())
    } else {
        Err(format!(
            "{word} is not a Discord id, which is up to 19 digits, the first not 0"
        ))
    }
}

pub fn message(word: &str) -> Result<String, String> {
    discord_id(word).map_err(|problem| {
        format!(
            "{problem}; a script's yes typed in the coordinator's session is a request, so post what you will do in the task's thread and give the id of Daniel's reply there"
        )
    })
}

pub fn item(word: &str) -> Result<u32, String> {
    word.parse::<u32>()
        .ok()
        .filter(|number| (1..=999).contains(number) && !word.starts_with('0'))
        .ok_or_else(|| format!("--item takes a number from 1 to 999, not {word}"))
}

pub fn role(word: &str) -> Result<String, String> {
    if !word.is_empty() && word.bytes().all(|byte| byte.is_ascii_lowercase()) {
        Ok(word.to_owned())
    } else {
        Err(format!(
            "--from names a role in lower-case letters, not {word}"
        ))
    }
}

pub fn tickets(word: &str) -> Result<String, String> {
    if word
        .split(',')
        .all(|ticket| ticket.len() == 2 && ticket.bytes().all(|byte| byte.is_ascii_digit()))
    {
        Ok(word.to_owned())
    } else {
        Err("--tickets takes two-digit ticket numbers joined by commas, as 03,04".to_owned())
    }
}

pub fn path(word: &str) -> Result<PathBuf, String> {
    if word.is_empty() {
        Err("a path is not empty".to_owned())
    } else {
        Ok(PathBuf::from(word))
    }
}

pub fn ask(
    platform: &dyn Platform,
    resend: Resend<'_>,
    asked: Asked,
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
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
        call: Some(post::call_id()?.to_string()),
    };
    let answer = resend::once(platform, resend, "ask", |client| client.ask(&request))?;
    after("team ask", answer.push.as_ref(), stderr);
    let mut printed = Map::new();
    printed.insert("task".to_owned(), json!(answer.task));
    printed.insert("id".to_owned(), json!(answer.id));
    printed.insert("question".to_owned(), json!(answer.question));
    printed.insert("ping".to_owned(), json!(answer.ping));
    if let Some(item) = answer.item {
        printed.insert("item".to_owned(), json!(item));
    }
    Ok(format!("{}\n", Value::Object(printed)))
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
) -> Result<String, ClientError> {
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
        AnswerAskRequest {
            task: words.next(),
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

pub(crate) fn after(command: &str, push: Option<&PushDue>, stderr: &mut dyn Write) {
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
}

pub(crate) fn lib() -> PathBuf {
    std::env::var_os("TEAM_LIB")
        .filter(|lib| !lib.is_empty())
        .map_or_else(|| code_dir().join("bin/lib"), PathBuf::from)
}

pub(crate) fn absolute(path: &Path) -> Result<PathBuf, ClientError> {
    std::path::absolute(path).map_err(|error| {
        ClientError::local(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: path.to_path_buf(),
            cause: error.to_string(),
        })
    })
}

#[cfg(test)]
mod tests {
    use super::id;

    #[test]
    fn an_ask_id_is_letters_digits_dot_dash_and_underscore_from_a_letter_or_digit() {
        assert_eq!(id("q1.a_b-c"), Ok("q1.a_b-c".to_owned()));
        for word in ["-", ".x", ""] {
            assert_eq!(
                id(word),
                Err(format!(
                    "{word} is not an ask's id, which is letters, digits, dot, dash and underscore"
                ))
            );
        }
    }
}
