use clap::Subcommand;
use team_model::error::Error;
use team_model::ids::{ProposalId, TaskId};

use crate::not_built;
use crate::queue::{proposal, task};

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Propose each memory a task's sessions wrote",
        after_long_help = "Sends the memory_collect verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Collect {
        #[arg(value_name = "TASK", value_parser = task, help = "The task, as T<n>")]
        task: TaskId,
    },
    #[command(
        about = "List the memory proposals",
        after_long_help = "Reads teamd's memory_list answer.\nNot built yet: it exits 70 until a later release builds it."
    )]
    List {
        #[arg(value_name = "TASK", value_parser = task, help = "Only this task's, as T<n>")]
        task: Option<TaskId>,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Approve a memory, which files it",
        after_long_help = "Sends the memory_approve verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Approve {
        #[arg(value_name = "ID", value_parser = proposal, help = "The memory's proposal id")]
        id: ProposalId,
        #[arg(long, help = "File a rule, as the architecture review decided")]
        rule: bool,
    },
    #[command(
        about = "Drop a memory, unfiled",
        after_long_help = "Sends the memory_drop verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Drop {
        #[arg(value_name = "ID", value_parser = proposal, help = "The memory's proposal id")]
        id: ProposalId,
        #[arg(long, value_name = "TEXT", help = "Why it is dropped")]
        reason: String,
    },
    #[command(
        about = "Turn a rule into work: the script or hook that could hold it",
        after_long_help = "Sends the memory_ticket verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Ticket {
        #[arg(value_name = "ID", value_parser = proposal, help = "The rule's proposal id")]
        id: ProposalId,
    },
}

pub fn run(command: &Command) -> Result<u8, Error> {
    Err(not_built(match command {
        Command::Collect { .. } => "team memory collect",
        Command::List { .. } => "team memory list",
        Command::Approve { .. } => "team memory approve",
        Command::Drop { .. } => "team memory drop",
        Command::Ticket { .. } => "team memory ticket",
    }))
}
