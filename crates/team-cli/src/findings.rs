use std::path::{Path, PathBuf};

use clap::Subcommand;
use team_api::client::{Client, ClientError};
use team_api::wire::{
    FindingListed, FindingsFate, FindingsListAnswer, FindingsRecordRequest, FindingsTriageRequest,
};
use team_model::error::{PlatformReason, TeamdReason};
use team_model::ids::{FindingId, ProposalId, TaskId, Ts};
use team_platform::Platform;

use crate::queue::{proposal, task};

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Record a review's plain notes as findings in the task's proposals for them",
        after_long_help = "Sends the findings_record verb to teamd, which reads the review from the ledger and its project from the registry: each of its plain notes that it did not send back becomes a finding of the project's open review-notes proposal for the task, <project>-t<n>-review-notes, or the next free -<k> once that one is opened or gone, whose body gets the review's section, each note's text copied from FILE, each review once. In a project that sets design_watch the proposal stays proposed and its findings pending, for the architecture review's triage; in a project that sets notes_look and not design_watch, the notes the review's user list marks go into <project>-t<n>-user-notes, approved at priority 2, their findings kept at once, held until T<n> merges after the review (the next free -<k> once that has happened or it is opened or gone), and every other note's proposal stays proposed and its findings pending, for the notes look; in any other project it is approved by rule and its findings kept at once. A finding left pending 14 days after its review expires at a heartbeat mark. A finding's id names no project, so a review of another project logged at the same second as one recorded already, its notes holding the same ids, is refused."
    )]
    Record {
        #[arg(value_name = "TASK", value_parser = task, help = "The task, as T<n>")]
        task: TaskId,
        #[arg(value_name = "PROJECT", help = "The project the review is of")]
        project: String,
        #[arg(value_name = "REVIEW", value_parser = review, help = "The review's time in the ledger")]
        review: Ts,
        #[arg(
            value_name = "FILE",
            help = "The review's findings file, or - for none"
        )]
        file: PathBuf,
    },
    #[command(
        about = "Give a recorded finding its fate",
        after_long_help = "Sends the findings_triage verb to teamd."
    )]
    Triage {
        #[arg(
            value_name = "FINDING",
            value_parser = finding,
            help = "The finding's id, <task>/<its review's time>/<its number>"
        )]
        finding: FindingId,
        #[command(subcommand)]
        fate: Fate,
    },
    #[command(
        about = "List the findings",
        after_long_help = "Reads teamd's findings_list answer: one line a finding, its id, state, note and proposal and the text its proposal's body holds, or with --json the answer as teamd gives it, {findings: [...]}."
    )]
    List {
        #[arg(long, help = "Only those with no fate yet")]
        pending: bool,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
}

#[derive(Debug, Subcommand)]
pub enum Fate {
    #[command(
        about = "Keep it as a patch, in a proposal",
        after_long_help = "Sends the findings_triage verb to teamd."
    )]
    Patch {
        #[arg(value_name = "PROPOSAL", value_parser = proposal, help = "The proposal that carries it")]
        proposal: ProposalId,
    },
    #[command(
        about = "Keep it as a design change, in a proposal",
        after_long_help = "Sends the findings_triage verb to teamd."
    )]
    Design {
        #[arg(value_name = "PROPOSAL", value_parser = proposal, help = "The proposal that carries it")]
        proposal: ProposalId,
    },
    #[command(
        about = "Let it go",
        after_long_help = "Sends the findings_triage verb to teamd."
    )]
    Drop,
}

fn review(word: &str) -> Result<Ts, String> {
    Ts::new(word).map_err(|error| error.to_string())
}

fn finding(word: &str) -> Result<FindingId, String> {
    FindingId::new(word).map_err(|error| error.to_string())
}

fn client(platform: &dyn Platform) -> Result<Client, ClientError> {
    Client::connect(&platform.runtime_dir(), &platform.team_home()?)
}

pub fn run(platform: &dyn Platform, command: Command) -> Result<String, ClientError> {
    match command {
        Command::Record {
            task,
            project,
            review,
            file,
        } => {
            let (file, text) = findings_file(&file)?;
            let request = FindingsRecordRequest {
                task: task.to_string(),
                project,
                review: review.to_string(),
                file,
                text,
                home: std::env::var("HOME").ok().filter(|home| !home.is_empty()),
            };
            let answer = client(platform)?.findings_record(&request)?;
            Ok(answer
                .lines
                .iter()
                .map(|line| format!("{line}\n"))
                .collect())
        }
        Command::Triage { finding, fate } => {
            let (fate, proposal) = match fate {
                Fate::Patch { proposal } => (FindingsFate::Patch, Some(proposal)),
                Fate::Design { proposal } => (FindingsFate::Design, Some(proposal)),
                Fate::Drop => (FindingsFate::Drop, None),
            };
            let request = FindingsTriageRequest {
                finding: finding.to_string(),
                fate,
                proposal: proposal.map(|proposal| proposal.to_string()),
            };
            Ok(format!(
                "{}\n",
                client(platform)?.findings_triage(&request)?.line
            ))
        }
        Command::List { pending, json } => {
            let mut answer = client(platform)?.findings_list()?;
            if pending {
                answer.findings.retain(|found| found.state == "pending");
            }
            if json {
                return serde_json::to_string(&answer)
                    .map(|text| format!("{text}\n"))
                    .map_err(|error| {
                        ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
                    });
            }
            Ok(shown(&answer, pending))
        }
    }
}

fn findings_file(file: &Path) -> Result<(Option<String>, Option<String>), ClientError> {
    if file == Path::new("-") {
        return Ok((None, None));
    }
    let path = if file.is_absolute() {
        file.to_path_buf()
    } else {
        std::env::current_dir()
            .map_err(|error| {
                ClientError::local(PlatformReason::CurrentDirectoryUnreadable(
                    error.to_string(),
                ))
            })?
            .join(file)
    };
    let text = std::fs::read(&path)
        .ok()
        .map(|bytes| String::from_utf8_lossy(&bytes).into_owned());
    Ok((Some(path.to_string_lossy().into_owned()), text))
}

fn shown(answer: &FindingsListAnswer, pending: bool) -> String {
    if answer.findings.is_empty() {
        return if pending {
            "No finding is pending.\n".to_owned()
        } else {
            "No finding is recorded.\n".to_owned()
        };
    }
    answer.findings.iter().map(line).collect()
}

fn line(found: &FindingListed) -> String {
    let scope = if found.design {
        format!("{}, design", found.note)
    } else if found.user {
        format!("{}, user", found.note)
    } else {
        found.note.clone()
    };
    let fate = found
        .fate
        .as_ref()
        .map(|fate| format!(" as {fate}"))
        .unwrap_or_default();
    let place = found.proposal.as_ref().unwrap_or(&found.recorded_in);
    let text = found.text.as_deref().unwrap_or("its text is in the review");
    format!(
        "{} {}{fate} ({scope}) in {place}: {text}\n",
        found.finding, found.state
    )
}
