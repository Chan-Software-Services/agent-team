use std::io::{ErrorKind, Write};
use std::path::Path;
use std::process::ExitCode;

use clap::{Parser, Subcommand};
use comment_check::{Error, Listing, Violation};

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
    Check,
    #[command(about = "Lower the baseline to the current counts; it never raises one")]
    Baseline {
        #[arg(long, help = "Write the first baseline, when there is none")]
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
    let here = Path::new(".");
    let outcome = match Cli::parse().command {
        Command::Check => comment_check::check(here).map(|violations| report(&violations)),
        Command::Baseline { init: false } => {
            comment_check::lower_baseline(here).map(|violations| report(&violations))
        }
        Command::Baseline { init: true } => {
            comment_check::first_baseline(here).map(|violations| report(&violations))
        }
        Command::List { paths, json } => {
            comment_check::list(here, &paths).and_then(|listing| print(&listing, json))
        }
    };
    outcome.unwrap_or_else(|error| {
        let _ = writeln!(std::io::stderr(), "comment-check: {error}");
        ExitCode::from(2)
    })
}

fn report(violations: &[Violation]) -> ExitCode {
    let mut stdout = std::io::stdout().lock();
    for violation in violations {
        if writeln!(stdout, "{violation}").is_err() {
            break;
        }
    }
    exit_code(violations)
}

fn print(listing: &Listing, json: bool) -> Result<ExitCode, Error> {
    let text = if json {
        listing.to_json()?
    } else {
        listing.to_string()
    };
    if let Err(why) = std::io::stdout().lock().write_all(text.as_bytes())
        && why.kind() != ErrorKind::BrokenPipe
    {
        return Err(Error::from(why));
    }
    let mut stderr = std::io::stderr().lock();
    for violation in listing.unreadable() {
        if writeln!(stderr, "{violation}").is_err() {
            break;
        }
    }
    Ok(exit_code(listing.unreadable()))
}

fn exit_code(violations: &[Violation]) -> ExitCode {
    if violations.is_empty() {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    }
}
