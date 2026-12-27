use std::path::{Path, PathBuf};

use clap::Subcommand;
use team_api::client::{Client, ClientError};
use team_api::wire::{ConsultCheckRequest, ConsultListAnswer, ConsultListQuery, ConsultListed};
use team_model::error::{ItemReason, TeamdReason};
use team_model::ids::TaskId;
use team_platform::Platform;

use crate::queue::task;

const SESSION_CHARS: usize = 8;

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "List the consults, newest first",
        after_long_help = "Reads teamd's consult_list answer: one line a consult, <ref> <recorded UTC> <mode> <outcome> <the question's or claim's first 80 characters, or the refusal's why>, with - for the ref of a refused consult, which has no file; or with --json a list of the same fields. A consult filed under team is found by the task its packet names, too. --mine keeps the consults of the session CLAUDE_CODE_SESSION_ID names, matched by its first 8 characters."
    )]
    List {
        #[arg(long, value_name = "TASK", value_parser = task, help = "Only the consults about this task, as T<n>")]
        task: Option<TaskId>,
        #[arg(long, help = "Only the consults this session recorded")]
        mine: bool,
        #[arg(long, help = "Print a JSON list")]
        json: bool,
    },
    #[command(
        about = "Print a consult's record file",
        after_long_help = "Reads teamd's consult_list answer for the ref and prints the record file as it was written. A ref is 12 to 64 lowercase hex characters, the start of the sha256 its file is named by; one that names two consults is refused."
    )]
    Show {
        #[arg(
            value_name = "REF",
            help = "The consult's ref, as team consult list prints it"
        )]
        reference: String,
    },
    #[command(
        about = "Check a text's consult lines and print it rendered",
        after_long_help = "Sends teamd's consult_check verb the text of --file (and of --report, when given) for an ask or a hand-off: --for ask <id> or --for handoff <kind>. Every Recommended: line needs a Consult: <ref> recommends <label> line after it, and a research hand-off (--for handoff research) needs at least one Consult: line in its text or its report; a plan ask's id is plan, plan<digits> or plan-<word>.\nOn a pass prints the text with each Consult: line replaced by a Consulted (<mode>): line, exit 0, and teamd logs a consult-cited line for each citation; the report is checked but never rewritten. On a problem prints every problem to stderr and exits 1, logging nothing.\n--task T<n> names the task whose consults a bare ref may cite, besides the team's own.\nExits 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Check {
        #[arg(
            long = "for",
            num_args = 2,
            value_names = ["PURPOSE", "OF"],
            required = true,
            help = "ask <id> or handoff <kind>"
        )]
        purpose: Vec<String>,
        #[arg(long, value_name = "PATH", help = "The text to check")]
        file: PathBuf,
        #[arg(long, value_name = "PATH", help = "A report to check, never rewritten")]
        report: Option<PathBuf>,
        #[arg(long, value_name = "TASK", value_parser = task, help = "The task the text is about, as T<n>")]
        task: Option<TaskId>,
    },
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

fn client(platform: &dyn Platform) -> Result<Client, ClientError> {
    Client::connect(&platform.runtime_dir(), &platform.team_home()?)
}

fn mine() -> Result<String, ClientError> {
    std::env::var("CLAUDE_CODE_SESSION_ID")
        .ok()
        .map(|session| session.chars().take(SESSION_CHARS).collect::<String>())
        .filter(|session| !session.is_empty())
        .ok_or_else(|| {
            ClientError::local(ItemReason::ConsultsRefused(
                "--mine needs CLAUDE_CODE_SESSION_ID, which this shell does not set".to_owned(),
            ))
        })
}

pub fn run(platform: &dyn Platform, command: Command) -> Result<String, ClientError> {
    match command {
        Command::List {
            task,
            mine: own,
            json,
        } => {
            let query = ConsultListQuery {
                task: task.map(|task| task.to_string()),
                session: if own { Some(mine()?) } else { None },
                reference: None,
            };
            let answer = client(platform)?.consult_list(&query)?;
            if json {
                return serde_json::to_string(&answer.consults)
                    .map(|text| format!("{text}\n"))
                    .map_err(|error| {
                        ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
                    });
            }
            Ok(shown(&answer))
        }
        Command::Check {
            purpose,
            file,
            report,
            task,
        } => {
            let [purpose, of] = purpose.as_slice() else {
                return Err(ClientError::local(ItemReason::ConsultsRefused(
                    "--for takes ask <id> or handoff <kind>".to_owned(),
                )));
            };
            let request = ConsultCheckRequest {
                purpose: purpose.clone(),
                of: of.clone(),
                text: read_file(&file)?,
                report: report.as_deref().map(read_file).transpose()?,
                task: task.map(|task| task.to_string()),
            };
            Ok(client(platform)?.consult_check(&request)?.text)
        }
        Command::Show { reference } => {
            let query = ConsultListQuery {
                reference: Some(reference.clone()),
                ..ConsultListQuery::default()
            };
            let answer = client(platform)?.consult_list(&query)?;
            answer
                .consults
                .into_iter()
                .find_map(|consult| consult.text)
                .ok_or_else(|| {
                    ClientError::local(ItemReason::ConsultsRefused(format!(
                        "ref {reference} names no consult record"
                    )))
                })
        }
    }
}

fn shown(answer: &ConsultListAnswer) -> String {
    if answer.consults.is_empty() {
        return "No consult is recorded.\n".to_owned();
    }
    answer.consults.iter().map(line).collect()
}

fn line(consult: &ConsultListed) -> String {
    format!(
        "{} {} {} {} {}\n",
        consult.reference.as_deref().unwrap_or("-"),
        consult.recorded,
        consult.mode,
        consult.outcome,
        consult.summary
    )
}
