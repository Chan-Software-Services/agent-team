use std::path::PathBuf;

use clap::Subcommand;
use team_model::error::Error;
use team_model::ids::{FindingId, ProposalId, TaskId, Ts};

use crate::not_built;
use crate::queue::{proposal, task};

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Record a review's plain notes as findings in the task's review-notes proposal",
        after_long_help = "Sends the findings_record verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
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
        after_long_help = "Sends the findings_triage verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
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
        after_long_help = "Reads teamd's findings_list answer.\nNot built yet: it exits 70 until a later release builds it."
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
        after_long_help = "Sends the findings_triage verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Patch {
        #[arg(value_name = "PROPOSAL", value_parser = proposal, help = "The proposal that carries it")]
        proposal: ProposalId,
    },
    #[command(
        about = "Keep it as a design change, in a proposal",
        after_long_help = "Sends the findings_triage verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Design {
        #[arg(value_name = "PROPOSAL", value_parser = proposal, help = "The proposal that carries it")]
        proposal: ProposalId,
    },
    #[command(
        about = "Let it go",
        after_long_help = "Sends the findings_triage verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Drop,
}

fn review(word: &str) -> Result<Ts, String> {
    Ts::new(word).map_err(|error| error.to_string())
}

fn finding(word: &str) -> Result<FindingId, String> {
    FindingId::new(word).map_err(|error| error.to_string())
}

pub fn run(command: &Command) -> Result<u8, Error> {
    Err(not_built(match command {
        Command::Record { .. } => "team findings record",
        Command::Triage { .. } => "team findings triage",
        Command::List { .. } => "team findings list",
    }))
}
