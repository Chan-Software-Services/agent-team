#![forbid(unsafe_code)]

use std::io::{self, Read, Write};
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use clap::{Parser, Subcommand};
use serde::Serialize;
use team_core::ledger;
use team_model::contract::contract_json;
use team_model::error::{Error, Reason};
use team_model::lifecycle::lifecycle_json;
use team_platform::Platform;

#[derive(Debug, Parser)]
#[command(
    name = "teamd",
    about = "The agent team's ledger and generated files, as one-shot commands bash calls",
    disable_version_flag = true
)]
struct Command {
    #[command(subcommand)]
    group: Group,
}

#[derive(Debug, Subcommand)]
enum Group {
    #[command(subcommand, about = "Append to, check and fold the team home's ledger")]
    Ledger(LedgerCommand),
    #[command(subcommand, about = "Print a file generated from team-model's tables")]
    Generate(Generated),
}

#[derive(Debug, Subcommand)]
enum LedgerCommand {
    #[command(
        about = "Append the event on stdin, printing <push> <inbox> <task> <kind>, its lifecycle warnings on stderr"
    )]
    Append {
        #[arg(long, value_name = "SCRIPT", help = "The script appending it")]
        writer: String,
        #[arg(
            long,
            value_name = "SECONDS",
            help = "Wait at most this long for the ledger's lock"
        )]
        wait: Option<u64>,
    },
    #[command(about = "Check each JSON line on stdin against the contract, printing it compact")]
    Check {
        #[arg(
            long,
            value_name = "SCRIPT",
            help = "The script that would append them"
        )]
        writer: String,
    },
    #[command(about = "Report the ledger's lines that break the contract or the hash chain")]
    CheckContract {
        #[arg(help = "The ledger, by default the team home's")]
        file: Option<PathBuf>,
    },
    #[command(about = "Report the ledger's events that break the lifecycle table")]
    CheckLifecycle {
        #[arg(help = "The ledger, by default the team home's")]
        file: Option<PathBuf>,
    },
    #[command(
        about = "Print each task's lifecycle state and plan approval, one JSON line per task"
    )]
    Fold {
        #[arg(help = "The ledger, by default the team home's")]
        file: Option<PathBuf>,
    },
}

#[derive(Debug, Clone, Copy, Subcommand)]
enum Generated {
    #[command(about = "bin/lib/ledger-contract.json")]
    Contract,
    #[command(about = "bin/lib/lifecycle.json")]
    Lifecycle,
}

struct Streams<'io> {
    stdin: &'io mut dyn Read,
    stdout: &'io mut dyn Write,
    stderr: &'io mut dyn Write,
}

fn platform(os: &str) -> Result<Box<dyn Platform>, Error> {
    if os == "linux" {
        linux()
    } else {
        Err(Error::unavailable(Reason::NoPlatformAdapter(os.to_owned())))
    }
}

#[cfg(target_os = "linux")]
fn linux() -> Result<Box<dyn Platform>, Error> {
    Ok(Box::new(team_platform_linux::LinuxPlatform::from_process()?))
}

#[cfg(not(target_os = "linux"))]
fn linux() -> Result<Box<dyn Platform>, Error> {
    Err(Error::unavailable(Reason::NoPlatformAdapter(
        std::env::consts::OS.to_owned(),
    )))
}

fn output_failed(error: &io::Error) -> Error {
    Error::unavailable(Reason::PathUnavailable {
        action: team_model::error::FileAction::Append,
        path: PathBuf::from("/dev/stdout"),
        cause: error.to_string(),
    })
}

fn say(stream: &mut dyn Write, line: &str) -> Result<(), Error> {
    writeln!(stream, "{line}").map_err(|error| output_failed(&error))
}

fn json_line(value: &impl Serialize) -> String {
    serde_json::to_value(value)
        .map_or_else(|error| error.to_string(), |value| ledger::compact(&value))
}

fn stdin_text(stdin: &mut dyn Read) -> Result<String, Error> {
    let mut bytes = Vec::new();
    stdin.read_to_end(&mut bytes).map_err(|error| {
        Error::unavailable(Reason::PathUnavailable {
            action: team_model::error::FileAction::Read,
            path: PathBuf::from("/dev/stdin"),
            cause: error.to_string(),
        })
    })?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

fn ledger_file(platform: &dyn Platform, file: Option<PathBuf>) -> Result<PathBuf, Error> {
    match file {
        Some(file) => Ok(file),
        None => Ok(ledger::ledger_path(&platform.team_home()?)),
    }
}

fn run(command: Command, os: &str, streams: &mut Streams<'_>) -> Result<(), Error> {
    match command.group {
        Group::Generate(Generated::Contract) => {
            write!(streams.stdout, "{}", contract_json()).map_err(|error| output_failed(&error))
        }
        Group::Generate(Generated::Lifecycle) => {
            write!(streams.stdout, "{}", lifecycle_json()).map_err(|error| output_failed(&error))
        }
        Group::Ledger(command) => {
            let platform = platform(os)?;
            run_ledger(command, platform.as_ref(), streams)
        }
    }
}

fn run_ledger(
    command: LedgerCommand,
    platform: &dyn Platform,
    streams: &mut Streams<'_>,
) -> Result<(), Error> {
    match command {
        LedgerCommand::Append { writer, wait } => {
            let input = stdin_text(streams.stdin)?;
            let home = platform.team_home()?;
            let from = ledger::lifecycle_from_environment();
            let appended = ledger::append(
                platform,
                &home,
                &writer,
                &input,
                wait.map(Duration::from_secs),
                from.as_deref(),
            )?;
            for warning in &appended.warnings {
                say(streams.stderr, warning)?;
            }
            say(
                streams.stdout,
                &format!(
                    "{} {} {} {}",
                    appended.push, appended.inbox, appended.task, appended.kind
                ),
            )
        }
        LedgerCommand::Check { writer } => {
            let input = stdin_text(streams.stdin)?;
            for line in ledger::check(&writer, &input)? {
                say(streams.stdout, &line)?;
            }
            Ok(())
        }
        LedgerCommand::CheckContract { file } => {
            let path = ledger_file(platform, file)?;
            let report = ledger::check_contract(platform, &path)?;
            say(streams.stdout, &json_line(&report))
        }
        LedgerCommand::CheckLifecycle { file } => {
            let path = ledger_file(platform, file)?;
            let from = ledger::lifecycle_from_environment();
            let report = ledger::check_lifecycle(platform, &path, from.as_deref())?;
            say(streams.stdout, &json_line(&report))
        }
        LedgerCommand::Fold { file } => {
            let path = ledger_file(platform, file)?;
            for task in ledger::fold(platform, &path)? {
                say(streams.stdout, &json_line(&task))?;
            }
            Ok(())
        }
    }
}

fn exit(code: u8) -> ExitCode {
    ExitCode::from(code)
}

fn main() -> ExitCode {
    let command = match Command::try_parse() {
        Ok(command) => command,
        Err(error) => {
            let _ignored = error.print();
            return exit(u8::try_from(error.exit_code()).unwrap_or(2));
        }
    };
    let mut stdin = io::stdin().lock();
    let mut stdout = io::stdout().lock();
    let mut stderr = io::stderr().lock();
    let mut streams = Streams {
        stdin: &mut stdin,
        stdout: &mut stdout,
        stderr: &mut stderr,
    };
    match run(command, std::env::consts::OS, &mut streams) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            let _ignored = writeln!(streams.stderr, "{error}");
            exit(error.exit_code())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use team_model::error::Class;

    fn outcome(arguments: &[&str], os: &str) -> (Result<(), Error>, String) {
        let command = Command::try_parse_from(arguments).expect("the command line parses");
        let mut stdin: &[u8] = b"";
        let mut stdout = Vec::new();
        let mut stderr = Vec::new();
        let mut streams = Streams {
            stdin: &mut stdin,
            stdout: &mut stdout,
            stderr: &mut stderr,
        };
        let result = run(command, os, &mut streams);
        (result, String::from_utf8(stdout).expect("text"))
    }

    #[test]
    fn every_ledger_command_refuses_on_any_os_but_linux() {
        for os in ["macos", "windows", "freebsd"] {
            for arguments in [
                &["teamd", "ledger", "append", "--writer", "team-log"][..],
                &["teamd", "ledger", "check", "--writer", "team-log"],
                &["teamd", "ledger", "check-contract", "/nowhere"],
                &["teamd", "ledger", "check-lifecycle"],
                &["teamd", "ledger", "fold", "/nowhere"],
            ] {
                let (result, stdout) = outcome(arguments, os);
                let error = result.expect_err("refused");
                assert_eq!(
                    (error.class, error.to_string(), stdout),
                    (
                        Class::Unavailable,
                        format!("no platform adapter for {os} until step 7"),
                        String::new()
                    )
                );
                assert_eq!(error.exit_code(), 75);
            }
        }
    }

    #[test]
    fn generate_works_on_every_os() {
        for os in ["linux", "macos", "windows"] {
            assert_eq!(
                outcome(&["teamd", "generate", "contract"], os).1,
                contract_json()
            );
            assert_eq!(
                outcome(&["teamd", "generate", "lifecycle"], os).1,
                lifecycle_json()
            );
        }
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn on_linux_a_ledger_command_reaches_the_ledger() {
        let (result, _) = outcome(
            &["teamd", "ledger", "fold", "/nowhere/ledger.jsonl"],
            "linux",
        );
        let error = result.expect_err("no such ledger");
        assert_eq!(
            error.to_string(),
            "could not read /nowhere/ledger.jsonl: it does not exist"
        );
    }
}
