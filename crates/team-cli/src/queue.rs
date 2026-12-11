use std::path::PathBuf;

use clap::{ArgGroup, Args, Subcommand};
use team_model::error::Error;
use team_model::event::ProposalSize;
use team_model::ids::{ProposalId, TaskId};

use crate::not_built;

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Propose work for the queue, under an id no other proposal has",
        after_long_help = "Sends the queue_propose verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Propose {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id, a slug")]
        id: ProposalId,
        #[arg(long, value_name = "NAME", help = "The project it is for")]
        project: String,
        #[arg(long, value_name = "TEXT", help = "One line saying what the work is")]
        summary: String,
        #[arg(long, value_name = "FILE", help = "The file of its body, in Markdown")]
        body: PathBuf,
        #[command(flatten)]
        fields: Fields,
    },
    #[command(
        about = "Change a proposed or approved proposal's fields or its body",
        after_long_help = "Sends the queue_amend verb to teamd.\nNot built yet: it exits 70 until a later release builds it.",
        group(
            ArgGroup::new("change")
                .required(true)
                .multiple(true)
                .args(["project", "summary", "body", "priority", "size", "after", "waits", "from", "guarded"])
        )
    )]
    Amend {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id")]
        id: ProposalId,
        #[arg(long, value_name = "NAME", help = "The project it is for")]
        project: Option<String>,
        #[arg(long, value_name = "TEXT", help = "One line saying what the work is")]
        summary: Option<String>,
        #[arg(
            long,
            value_name = "FILE",
            help = "The file of its new body, in Markdown"
        )]
        body: Option<PathBuf>,
        #[command(flatten)]
        fields: Fields,
    },
    #[command(
        about = "Approve a proposal, on a message of Daniel's or by the coordinator",
        after_long_help = "Sends the queue_approve verb to teamd.\nNot built yet: it exits 70 until a later release builds it.",
        group(ArgGroup::new("word").required(true).args(["message", "by"]))
    )]
    Approve {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id")]
        id: ProposalId,
        #[arg(
            long,
            value_name = "MESSAGE",
            value_parser = crate::ask::message,
            help = "The id of Daniel's message approving it"
        )]
        message: Option<String>,
        #[arg(
            long,
            value_name = "WHO",
            value_parser = ["coordinator"],
            requires = "reason",
            help = "Who approves it with no message: coordinator"
        )]
        by: Option<String>,
        #[arg(
            long,
            value_name = "TEXT",
            requires = "by",
            conflicts_with = "message",
            help = "Why the coordinator approves it"
        )]
        reason: Option<String>,
    },
    #[command(
        about = "Drop a proposal from the queue, unbuilt",
        after_long_help = "Sends the queue_drop verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Drop {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id")]
        id: ProposalId,
        #[arg(long, value_name = "TEXT", help = "Why it is dropped")]
        reason: String,
    },
    #[command(
        about = "Take approved proposals for the task that builds them",
        after_long_help = "Sends the queue_take verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Take {
        #[arg(value_name = "TASK", value_parser = task, help = "The task, as T<n>")]
        task: TaskId,
        #[arg(value_name = "ID", value_parser = proposal, required = true, help = "Each proposal's id")]
        ids: Vec<ProposalId>,
        #[arg(
            long,
            help = "The task builds a part of each, which stays in the queue"
        )]
        part: bool,
    },
    #[command(
        about = "Set the fields of many proposals from a table",
        after_long_help = "Sends the queue_set verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Set {
        #[arg(value_name = "TABLE", help = "The file of the table")]
        table: PathBuf,
    },
    #[command(
        about = "List the queue, ranked",
        after_long_help = "Reads teamd's queue answer.\nNot built yet: it exits 70 until a later release builds it."
    )]
    List {
        #[arg(long, help = "Print one JSON object")]
        json: bool,
        #[arg(
            long,
            value_name = "FILE",
            help = "The capacity plan to use, team-capacity plan --json's answer in a file"
        )]
        plan: Option<PathBuf>,
    },
    #[command(
        about = "List what waits outside the ledger and the calendar, the longest first",
        after_long_help = "Reads teamd's queue answer.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Waits {
        #[arg(
            long,
            value_name = "DAYS",
            value_parser = clap::value_parser!(u32),
            help = "Only the waits at least this many days old"
        )]
        older: Option<u32>,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Name each proposal's problems",
        after_long_help = "Reads teamd's queue answer.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Check,
    #[command(
        about = "Open the proposals the open tasks' plans cite, and name what stays wrong",
        after_long_help = "Sends the queue_tidy verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Tidy,
    #[command(
        about = "Import the queue files of tasks/queued/ as proposals, once",
        after_long_help = "Sends the queue_import verb to teamd.\nNot built yet: it exits 70 until a later release builds it."
    )]
    Import,
}

#[derive(Debug, Args)]
pub struct Fields {
    #[arg(
        long,
        value_name = "N",
        value_parser = clap::value_parser!(u8).range(1..=4),
        help = "Its priority, from 1, the first, to 4"
    )]
    pub priority: Option<u8>,
    #[arg(
        long,
        value_name = "SIZE",
        value_parser = size,
        help = "Its size: S, one small PR, M, a ticketed task, or L, several phases"
    )]
    pub size: Option<ProposalSize>,
    #[arg(
        long,
        value_name = "CONDITIONS",
        help = "What must hold first, joined by commas"
    )]
    pub after: Option<String>,
    #[arg(
        long,
        value_name = "TEXT",
        help = "What it waits for outside the ledger and the calendar"
    )]
    pub waits: Option<String>,
    #[arg(
        long,
        value_name = "TASKS",
        help = "The tasks it came from, joined by commas"
    )]
    pub from: Option<String>,
    #[arg(long, value_name = "TEXT", help = "The guarded areas it touches")]
    pub guarded: Option<String>,
}

pub fn proposal(word: &str) -> Result<ProposalId, String> {
    ProposalId::new(word).map_err(|error| error.to_string())
}

pub fn task(word: &str) -> Result<TaskId, String> {
    TaskId::new(word)
        .ok()
        .filter(|task| !task.is_team())
        .ok_or_else(|| format!("{word} is not a task, which is T<n>"))
}

fn size(word: &str) -> Result<ProposalSize, String> {
    ProposalSize::from_name(word).ok_or_else(|| {
        format!(
            "{word} is not a size, which is {}",
            ProposalSize::CHOICES.join(", ")
        )
    })
}

pub fn run(command: &Command) -> Result<u8, Error> {
    Err(not_built(match command {
        Command::Propose { .. } => "team queue propose",
        Command::Amend { .. } => "team queue amend",
        Command::Approve { .. } => "team queue approve",
        Command::Drop { .. } => "team queue drop",
        Command::Take { .. } => "team queue take",
        Command::Set { .. } => "team queue set",
        Command::List { .. } => "team queue list",
        Command::Waits { .. } => "team queue waits",
        Command::Check => "team queue check",
        Command::Tidy => "team queue tidy",
        Command::Import => "team queue import",
    }))
}
