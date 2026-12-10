use std::error::Error;
use std::io::{ErrorKind, Write};
use std::path::Path;
use std::process::ExitCode;

use clap::{Parser, Subcommand};
use comment_check::{Listing, Violation};

#[derive(Parser)]
#[command(
    name = "comment-check",
    version,
    about = "Holds a repository's files to its baseline of comment lines, which only goes down"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    #[command(about = "Fail when a file's comment lines differ from its baseline")]
    Check {
        #[arg(
            long,
            value_name = "REV",
            help = "Also fail on an entry above the one in the baseline at this commit"
        )]
        base: Option<String>,
    },
    #[command(
        about = "Rewrite the baseline to the current counts, refusing one above what is allowed"
    )]
    Baseline {
        #[arg(
            long,
            value_name = "REV",
            help = "Allow each file its entry at this commit, a renamed file its old path's"
        )]
        base: Option<String>,
        #[arg(
            long,
            conflicts_with = "base",
            help = "Write the first baseline, when there is none"
        )]
        init: bool,
    },
    #[command(about = "Print every counted comment with its place")]
    List {
        #[arg(
            help = "Files or directories, from the repository root; with none, every checked file"
        )]
        paths: Vec<String>,
        #[arg(long, help = "Print one JSON object with each comment's whole text")]
        json: bool,
    },
}

fn main() -> ExitCode {
    run(Cli::parse().command).unwrap_or_else(|error| {
        let _ = writeln!(std::io::stderr(), "comment-check: {error}");
        ExitCode::from(2)
    })
}

fn run(command: Command) -> Result<ExitCode, Box<dyn Error>> {
    let here = Path::new(".");
    let violations = match command {
        Command::Check { base } => comment_check::check(here, base.as_deref())?,
        Command::Baseline { init: true, .. } => comment_check::first_baseline(here)?,
        Command::Baseline { base, init: false } => {
            comment_check::lower_baseline(here, base.as_deref())?
        }
        Command::List { paths, json } => return print(&comment_check::list(here, &paths)?, json),
    };
    Ok(report(std::io::stdout().lock(), &violations))
}

fn print(listing: &Listing, json: bool) -> Result<ExitCode, Box<dyn Error>> {
    let text = if json {
        listing.to_json()?
    } else {
        listing.to_string()
    };
    if let Err(why) = std::io::stdout().lock().write_all(text.as_bytes())
        && why.kind() != ErrorKind::BrokenPipe
    {
        return Err(format!("cannot print: {why}").into());
    }
    Ok(report(std::io::stderr().lock(), listing.unreadable()))
}

fn report(mut to: impl Write, violations: &[Violation]) -> ExitCode {
    for violation in violations {
        if writeln!(to, "{violation}").is_err() {
            break;
        }
    }
    if violations.is_empty() {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    }
}
