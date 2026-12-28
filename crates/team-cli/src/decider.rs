use std::path::{Path, PathBuf};

use clap::Subcommand;
use team_api::client::{Client, ClientError};
use team_api::wire::DeciderPacketRequest;
use team_model::error::ItemReason;
use team_model::ids::TaskId;
use team_platform::Platform;

use crate::queue::task;

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Print the classifier's packet of one question of a question file",
        after_long_help = "Sends the file's text to teamd (the decider_packet verb), which splits it into questions at its **Q<n>** lines (a file with none is one question) and prints the packet of one: Mode: classify, Task:, Project: (the task's in the ledger), Question id: (<id>, with .Q<n> for a numbered question), the question whole between two marks that carry the first 12 characters of its sha256, and between two more marks the packet of the consult that its Consult: line cites, as recorded, or none.\nThe packet names nobody who asks, so there is no --report and no --from.\nThe classifier subagent takes the printed packet as its whole prompt, and a record counts only when its packet is this one, trailing blanks aside.\nWrites nothing.\nExits 0; 1 refused (a task never opened, an id that is not letters, digits, dots, underscores and dashes, a file that cannot be read, a --question the file lacks, a file of several questions with none named, a work session); 2 a malformed command line; 75 when teamd does not answer."
    )]
    Packet {
        #[arg(value_name = "TASK", value_parser = task, help = "The task the question is about, as T<n>")]
        task: TaskId,
        #[arg(value_name = "ID", help = "The ask's id the question is put under")]
        id: String,
        #[arg(
            long,
            value_name = "FILE",
            help = "The file that holds the question, or a round of them"
        )]
        file: PathBuf,
        #[arg(
            long,
            value_name = "Q<n>",
            value_parser = number,
            help = "The question of the file, needed when it holds more than one"
        )]
        question: Option<u32>,
    },
}

fn number(word: &str) -> Result<u32, String> {
    word.strip_prefix('Q')
        .filter(|digits| digits.bytes().all(|byte| byte.is_ascii_digit()))
        .and_then(|digits| digits.parse().ok())
        .ok_or_else(|| format!("{word} is not a question of a file, which is Q<n>"))
}

fn read_file(path: &Path) -> Result<String, ClientError> {
    std::fs::read(path)
        .map(|bytes| String::from_utf8_lossy(&bytes).into_owned())
        .map_err(|error| {
            ClientError::local(ItemReason::ConsultsRefused(format!(
                "cannot read {}: {error}",
                path.display()
            )))
        })
}

pub fn run(platform: &dyn Platform, command: Command) -> Result<String, ClientError> {
    match command {
        Command::Packet {
            task,
            id,
            file,
            question,
        } => {
            let request = DeciderPacketRequest {
                task: task.to_string(),
                id,
                text: read_file(&file)?,
                question,
            };
            let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
            Ok(client.decider_packet(&request)?.text)
        }
    }
}
