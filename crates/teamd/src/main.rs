#![forbid(unsafe_code)]

mod api;
mod client;
mod schedule;
mod serve;
mod service;
mod session;
mod vcs;

use std::ffi::OsString;
use std::io::{self, Read, Write};
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use clap::{CommandFactory, FromArgMatches, Parser, Subcommand};
use serde::Serialize;
use team_api::help;
use team_api::schema::api_schema_json;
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
    #[command(
        about = "Serve the team home's API on its socket, the one writer of its ledger",
        after_long_help = "Reads the team home's ledger and records, and API requests on teamd-<12 hex>.sock under the runtime directory.\nWrites the team home's ledger, its socket, and its lock and log under the state directory.\nRefuses to start while another teamd serves the same team home, exiting 75.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Serve {
        #[arg(
            long,
            value_name = "SECONDS",
            help = "Exit once no request has come for this long"
        )]
        idle_exit: Option<u64>,
    },
    #[command(subcommand, about = "Install, run and read the teamd service")]
    Service(ServiceCommand),
    #[command(subcommand, about = "Read the harness's sessions")]
    Session(SessionCommand),
    #[command(subcommand, about = "Read the version control host")]
    Vcs(VcsCommand),
}

#[derive(Debug, Subcommand)]
enum LedgerCommand {
    #[command(
        about = "Append the event on stdin, printing <push> <inbox> <task> <kind>, its lifecycle warnings on stderr",
        after_long_help = "Reads one JSON event on stdin, and the team home's ledger.\nWrites the event as one line of the team home's ledger.\nRefuses an event the ledger's contract refuses, a writer it does not name, and a ledger whose lock is held past --wait."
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
    #[command(
        about = "Check each JSON line on stdin against the contract, printing it compact",
        after_long_help = "Reads JSON lines on stdin.\nWrites nothing but stdout.\nRefuses a line the ledger's contract refuses for --writer, naming it."
    )]
    Check {
        #[arg(
            long,
            value_name = "SCRIPT",
            help = "The script that would append them"
        )]
        writer: String,
    },
    #[command(
        about = "Report the ledger's lines that break the contract or the hash chain",
        after_long_help = "Reads the ledger, by default the team home's.\nWrites nothing but stdout.\nRefuses a ledger it cannot read."
    )]
    CheckContract {
        #[arg(help = "The ledger, by default the team home's")]
        file: Option<PathBuf>,
    },
    #[command(
        about = "Report the ledger's events that break the lifecycle table",
        after_long_help = "Reads the ledger, by default the team home's.\nWrites nothing but stdout.\nRefuses a ledger it cannot read."
    )]
    CheckLifecycle {
        #[arg(help = "The ledger, by default the team home's")]
        file: Option<PathBuf>,
    },
    #[command(
        about = "Print each task's lifecycle state and plan approval, one JSON line per task",
        after_long_help = "Reads the ledger, by default the team home's.\nWrites nothing but stdout.\nRefuses a ledger it cannot read."
    )]
    Fold {
        #[arg(help = "The ledger, by default the team home's")]
        file: Option<PathBuf>,
    },
    #[command(
        about = "Replay the ledger through every typed machine, printing the events they refuse",
        after_long_help = "Reads the ledger, by default the team home's.\nWrites nothing but stdout.\nRefuses a ledger it cannot read.\nNot built yet: it exits 70 until its ticket lands."
    )]
    ReplayCheck {
        #[arg(help = "The ledger, by default the team home's")]
        file: Option<PathBuf>,
    },
}

#[derive(Debug, Clone, Copy, Subcommand)]
enum Generated {
    #[command(
        about = "Print the ledger's contract, committed as bin/lib/ledger-contract.json",
        after_long_help = "Reads nothing: it prints from the tables compiled into teamd.\nWrites nothing but stdout.\nRefuses nothing."
    )]
    Contract,
    #[command(
        about = "Print the lifecycle table, committed as bin/lib/lifecycle.json",
        after_long_help = "Reads nothing: it prints from the tables compiled into teamd.\nWrites nothing but stdout.\nRefuses nothing."
    )]
    Lifecycle,
    #[command(
        about = "Print the API's /v1 schema, committed as crates/team-api/api-v1.schema.json",
        after_long_help = "Reads nothing: it prints from the tables compiled into teamd.\nWrites nothing but stdout.\nRefuses nothing."
    )]
    ApiSchema,
}

#[derive(Debug, Clone, Copy, Subcommand)]
enum ServiceCommand {
    #[command(
        about = "Install the service's unit",
        after_long_help = "Reads TEAM_HOME and PATH.\nWrites the user unit agent-team-teamd.\nRefuses on a machine with no service manager.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Install,
    #[command(
        about = "Remove the service's unit",
        after_long_help = "Reads the user unit agent-team-teamd.\nWrites it away, stopping the service.\nRefuses on a machine with no service manager.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Uninstall,
    #[command(
        about = "Start the service",
        after_long_help = "Reads the user unit agent-team-teamd.\nWrites nothing but the service's state.\nRefuses when the unit is not installed.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Start,
    #[command(
        about = "Stop the service",
        after_long_help = "Reads the user unit agent-team-teamd.\nWrites nothing but the service's state.\nRefuses when the unit is not installed.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Stop,
    #[command(
        about = "Restart the service",
        after_long_help = "Reads the user unit agent-team-teamd.\nWrites nothing but the service's state.\nRefuses when the unit is not installed.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Restart,
    #[command(
        about = "Print whether the service is installed and running",
        after_long_help = "Reads the user unit agent-team-teamd and its state.\nWrites nothing but stdout.\nRefuses on a machine with no service manager.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Status {
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Install, start or restart the service as it needs, saying which",
        after_long_help = "Reads the user unit agent-team-teamd, its state and the teamd binary's modification time.\nWrites the unit when it is missing or differs, and the service's state.\nRefuses on a machine with no service manager.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Ensure,
}

#[derive(Debug, Subcommand)]
enum SessionCommand {
    #[command(
        about = "Print each session's activity from the session list on stdin",
        after_long_help = "Reads the session list on stdin and the harness's transcripts written within --parse-after.\nWrites nothing but stdout.\nRefuses a session list that is not JSON.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Activity {
        #[arg(
            long,
            value_name = "SECONDS",
            help = "Read only transcripts written within this long"
        )]
        parse_after: u64,
    },
    #[command(
        about = "Print the harness's sessions",
        after_long_help = "Reads the harness's session list.\nWrites nothing but stdout.\nRefuses when the harness cannot be asked.\nNot built yet: it exits 70 until its ticket lands."
    )]
    List {
        #[arg(long, help = "Include the sessions that have ended")]
        all: bool,
    },
    #[command(
        about = "Print a session's log",
        after_long_help = "Reads the harness's log of the session.\nWrites nothing but stdout.\nRefuses a session the harness does not know.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Logs {
        #[arg(help = "The session's id")]
        id: String,
    },
}

#[derive(Debug, Subcommand)]
enum VcsCommand {
    #[command(
        about = "Print a pull request as one JSON line",
        after_long_help = "Reads the pull request from the version control host.\nWrites nothing but stdout.\nRefuses a URL that names no pull request.\nNot built yet: it exits 70 until its ticket lands."
    )]
    Pr {
        #[arg(help = "The pull request's URL")]
        url: String,
    },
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
        Group::Generate(Generated::ApiSchema) => {
            write!(streams.stdout, "{}", api_schema_json()).map_err(|error| output_failed(&error))
        }
        Group::Ledger(command) => {
            let platform = platform(os)?;
            run_ledger(command, platform.as_ref(), streams)
        }
        Group::Serve { idle_exit } => serve::run(platform(os)?, idle_exit.map(Duration::from_secs)),
        Group::Service(command) => service::run(platform(os)?.as_ref(), command, streams),
        Group::Session(SessionCommand::Activity { parse_after }) => {
            session::activity(os, Duration::from_secs(parse_after), streams)
        }
        Group::Session(SessionCommand::List { all }) => session::list(os, all, streams),
        Group::Session(SessionCommand::Logs { id }) => session::logs(os, &id, streams),
        Group::Vcs(VcsCommand::Pr { url }) => vcs::pr(&url, streams),
    }
}

fn run_ledger(
    command: LedgerCommand,
    platform: &dyn Platform,
    streams: &mut Streams<'_>,
) -> Result<(), Error> {
    match command {
        LedgerCommand::Append { writer, wait } => {
            client::append(platform, &writer, wait.map(Duration::from_secs), streams)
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
        LedgerCommand::ReplayCheck { file } => {
            let path = ledger_file(platform, file)?;
            serve::replay_check(platform, &path, streams)
        }
    }
}

fn exit(code: u8) -> ExitCode {
    ExitCode::from(code)
}

fn cli() -> clap::Command {
    help::without_clap_help(Command::command())
}

fn parse(arguments: &[OsString], stderr: &mut dyn Write) -> Result<Command, u8> {
    cli()
        .try_get_matches_from(arguments)
        .and_then(|matches| Command::from_arg_matches(&matches))
        .map_err(|error| {
            let _ignored = write!(stderr, "{}", error.render());
            u8::try_from(error.exit_code()).unwrap_or(2)
        })
}

fn main() -> ExitCode {
    let arguments: Vec<OsString> = std::env::args_os().collect();
    let mut stdin = io::stdin().lock();
    let mut stdout = io::stdout().lock();
    let mut stderr = io::stderr().lock();
    if let Some(code) = help::answer(&cli(), &arguments, &mut stdout, &mut stderr) {
        return exit(code);
    }
    let command = match parse(&arguments, &mut stderr) {
        Ok(command) => command,
        Err(code) => return exit(code),
    };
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
        let arguments: Vec<OsString> = arguments.iter().map(OsString::from).collect();
        let command = parse(&arguments, &mut Vec::new()).expect("the command line parses");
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
            assert_eq!(
                outcome(&["teamd", "generate", "api-schema"], os).1,
                api_schema_json()
            );
        }
    }

    fn assert_not_built_yet(arguments: &[&str], os: &str, subcommand: &str) {
        let (result, stdout) = outcome(arguments, os);
        let error = result.expect_err("not built yet");
        assert_eq!(
            (error.class, error.to_string(), error.exit_code(), stdout),
            (
                Class::Bug,
                format!("teamd {subcommand} is not built yet"),
                70,
                String::new()
            )
        );
    }

    #[test]
    fn the_subcommands_that_need_no_platform_are_not_built_yet_on_every_os() {
        for os in ["linux", "macos", "windows"] {
            for (arguments, subcommand) in [
                (
                    &["teamd", "session", "activity", "--parse-after", "60"][..],
                    "session activity",
                ),
                (&["teamd", "session", "list"], "session list"),
                (&["teamd", "session", "list", "--all"], "session list"),
                (&["teamd", "session", "logs", "abc"], "session logs"),
                (
                    &["teamd", "vcs", "pr", "https://github.com/o/r/pull/1"],
                    "vcs pr",
                ),
            ] {
                assert_not_built_yet(arguments, os, subcommand);
            }
        }
    }

    #[test]
    fn the_subcommands_that_need_the_platform_refuse_on_any_os_but_linux() {
        for os in ["macos", "windows"] {
            for arguments in [
                &["teamd", "serve"][..],
                &["teamd", "serve", "--idle-exit", "10"],
                &["teamd", "ledger", "replay-check", "/nowhere"],
                &["teamd", "service", "ensure"],
                &["teamd", "service", "status", "--json"],
            ] {
                let error = outcome(arguments, os).0.expect_err("refused");
                assert_eq!(
                    (error.class, error.to_string()),
                    (
                        Class::Unavailable,
                        format!("no platform adapter for {os} until step 7")
                    )
                );
            }
        }
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn on_linux_the_subcommands_that_need_the_platform_are_not_built_yet() {
        for (arguments, subcommand) in [
            (&["teamd", "serve"][..], "serve"),
            (&["teamd", "serve", "--idle-exit", "10"], "serve"),
            (
                &["teamd", "ledger", "replay-check", "/nowhere/ledger.jsonl"],
                "ledger replay-check",
            ),
            (&["teamd", "service", "install"], "service install"),
            (&["teamd", "service", "uninstall"], "service uninstall"),
            (&["teamd", "service", "start"], "service start"),
            (&["teamd", "service", "stop"], "service stop"),
            (&["teamd", "service", "restart"], "service restart"),
            (&["teamd", "service", "status"], "service status"),
            (&["teamd", "service", "status", "--json"], "service status"),
            (&["teamd", "service", "ensure"], "service ensure"),
        ] {
            assert_not_built_yet(arguments, "linux", subcommand);
        }
    }

    fn helped(words: &[String]) -> (Option<u8>, String, String) {
        let arguments: Vec<OsString> = words.iter().map(OsString::from).collect();
        let mut stdout = Vec::new();
        let mut stderr = Vec::new();
        let code = help::answer(&cli(), &arguments, &mut stdout, &mut stderr);
        (
            code,
            String::from_utf8(stdout).expect("text"),
            String::from_utf8(stderr).expect("text"),
        )
    }

    #[test]
    fn every_command_and_subcommand_answers_help_at_each_level_and_refuses_another() {
        let cli = cli();
        assert_eq!(help::gaps(&cli), Vec::<String>::new());
        let paths = help::paths(&cli);
        assert!(paths.len() > 20, "{paths:?}");
        for path in paths {
            let words = path.join(" ");
            for flags in [
                &["--help"][..],
                &["-h"],
                &["--help=brief"],
                &["--help=full"],
                &["--help", "--json"],
                &["--help=full", "--json"],
            ] {
                let line: Vec<String> = path
                    .iter()
                    .cloned()
                    .chain(flags.iter().map(|flag| (*flag).to_owned()))
                    .collect();
                let (code, stdout, stderr) = helped(&line);
                assert_eq!((code, stderr.as_str()), (Some(0), ""), "{line:?}");
                if flags.contains(&"--json") {
                    let object: serde_json::Value =
                        serde_json::from_str(&stdout).expect("one JSON object");
                    assert_eq!(object["command"], serde_json::json!(words), "{line:?}");
                } else {
                    assert!(
                        stdout.contains(&format!("\nUsage:\n  {words}")),
                        "{line:?}: {stdout}"
                    );
                }
                if flags[0] == "--help=full" && !flags.contains(&"--json") {
                    assert!(stdout.contains("\nExit codes:\n"), "{line:?}: {stdout}");
                } else if !flags.contains(&"--json") {
                    assert!(
                        stdout.ends_with(&format!("Full help: {words} --help=full\n")),
                        "{line:?}: {stdout}"
                    );
                }
            }
            for flag in ["--help=", "--help=long"] {
                let line: Vec<String> = path.iter().cloned().chain([flag.to_owned()]).collect();
                let (code, stdout, stderr) = helped(&line);
                assert_eq!((code, stdout.as_str()), (Some(2), ""), "{line:?}");
                assert!(stderr.contains("is not a help level"), "{line:?}: {stderr}");
            }
        }
    }

    #[test]
    fn a_line_without_a_help_flag_is_left_to_the_parser() {
        for words in [
            &["teamd", "ledger", "fold"][..],
            &["teamd", "generate", "contract"],
            &["teamd", "service", "status", "--json"],
        ] {
            let words: Vec<String> = words.iter().map(|word| (*word).to_owned()).collect();
            assert_eq!(helped(&words), (None, String::new(), String::new()));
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
