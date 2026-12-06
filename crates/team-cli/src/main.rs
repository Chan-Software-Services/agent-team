#![forbid(unsafe_code)]

mod report;
mod sessions;
mod status;

use std::ffi::OsString;
use std::io::{self, Write};
use std::path::PathBuf;
use std::process::ExitCode;

use clap::{CommandFactory, FromArgMatches, Parser, Subcommand};
use team_api::help;
use team_api::wire::exit_code;
use team_cli::mcp;
use team_model::error::{Error, FileAction, Reason};
use team_model::ids::TaskId;
use team_platform::Platform;

#[derive(Debug, Parser)]
#[command(
    name = "team",
    about = "The agent team's client of teamd's API: its status, sessions, reports and MCP server",
    disable_version_flag = true
)]
struct Command {
    #[command(subcommand)]
    group: Group,
}

#[derive(Debug, Subcommand)]
enum Group {
    #[command(
        about = "Print whether teamd serves, its ledger, the replay check, the effects standing and the schedule",
        after_long_help = "Reads teamd's hello and status on teamd-<12 hex>.sock under the runtime directory, for the team home TEAM_HOME names.\nWrites nothing but stdout.\nRefuses when no teamd serves the team home, exiting 75 with the words to start it."
    )]
    Status {
        #[arg(long, help = "Print one JSON object, the API's status answer")]
        json: bool,
    },
    #[command(
        about = "Print the harness's sessions as teamd sees them",
        after_long_help = "Reads teamd's sessions answer.\nWrites nothing but stdout.\nRefuses when no teamd serves the team home, exiting 75."
    )]
    Sessions {
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(subcommand, about = "Read the reports sessions sent")]
    Report(ReportCommand),
    #[command(
        about = "Serve the team's messaging MCP server over stdio for one session",
        after_long_help = "Reads MCP requests on stdin, one JSON-RPC message a line.\nWrites MCP answers on stdout, and sends each report to teamd over its socket, with the session id CLAUDE_CODE_SESSION_ID names when it is set and not empty; teamd takes the report as the launch whose Claude process the sender runs under, and answers its verdict.\nRefuses a report's arguments that no report kind takes, sending nothing.\nA report teamd does not answer with a verdict or a refusal is kept on the server's unanswered list, in memory for the life of the process, and sent again under its id after 1, 2, 4, 8 and 15 seconds, then every 15, while fewer than --resend-for seconds have passed since the call began; then the answer says it is not recorded yet, and a later call with the same kind and fields sends it again under the same id.\nReads no cancel: a call Claude Code cancels runs its resends on, and when teamd answers within them the report leaves the list, so a later call with the same kind and fields sends it under a new id and it is logged twice."
    )]
    Mcp {
        #[arg(long, value_name = "TASK", help = "The task, as T<n>")]
        task: String,
        #[arg(long, value_name = "NAME", help = "The session's name")]
        session: String,
        #[arg(
            long = "resend-for",
            value_name = "SECONDS",
            default_value_t = 300,
            value_parser = clap::value_parser!(u64).range(1..),
            help = "How long a report teamd does not answer is sent again under its id, in whole seconds from 1; 300 when not given"
        )]
        resend_for: u64,
    },
}

#[derive(Debug, Subcommand)]
enum ReportCommand {
    #[command(
        about = "Print one report",
        after_long_help = "Reads teamd's report_show answer: the ledger's record of the report, its kind, sender, events as teamd logged them, the review it waits on and its target, and teamd's next step for it.\nWrites nothing but stdout.\nRefuses an id the ledger does not hold for the task, and exits 75 when no teamd serves the team home."
    )]
    Show {
        #[arg(value_name = "TASK", help = "The task, as T<n>")]
        task: String,
        #[arg(value_name = "ID", help = "The report's id")]
        id: String,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Adapter {
    Linux,
    Macos,
}

impl Adapter {
    fn for_os(os: &str) -> Result<Self, Error> {
        match os {
            "linux" => Ok(Self::Linux),
            "macos" => Ok(Self::Macos),
            _ => Err(no_adapter(os)),
        }
    }
}

fn platform(os: &str) -> Result<Box<dyn Platform>, Error> {
    match Adapter::for_os(os)? {
        #[cfg(target_os = "linux")]
        Adapter::Linux => Ok(Box::new(team_platform_linux::LinuxPlatform::from_process()?)),
        #[cfg(target_os = "macos")]
        Adapter::Macos => Ok(Box::new(team_platform_macos::MacPlatform::from_process()?)),
        #[cfg(not(target_os = "linux"))]
        Adapter::Linux => Err(no_adapter(os)),
        #[cfg(not(target_os = "macos"))]
        Adapter::Macos => Err(no_adapter(os)),
    }
}

fn no_adapter(os: &str) -> Error {
    Error::unavailable(Reason::NoPlatformAdapter(os.to_owned()))
}

fn output_failed(error: &io::Error) -> Error {
    Error::unavailable(Reason::PathUnavailable {
        action: FileAction::Append,
        path: PathBuf::from("/dev/stdout"),
        cause: error.to_string(),
    })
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

fn run(command: Command, os: &str, stdout: &mut dyn Write) -> Result<(), Error> {
    match command.group {
        Group::Status { json } => {
            let text = status::run(platform(os)?.as_ref(), json)?;
            stdout
                .write_all(text.as_bytes())
                .map_err(|error| output_failed(&error))
        }
        Group::Sessions { json } => {
            let text = sessions::run(platform(os)?.as_ref(), json)?;
            stdout
                .write_all(text.as_bytes())
                .map_err(|error| output_failed(&error))
        }
        Group::Report(ReportCommand::Show { task, id, json }) => {
            let platform = platform(os)?;
            let text = report::show(platform.as_ref(), &TaskId::new(task)?, &id, json)?;
            stdout
                .write_all(text.as_bytes())
                .map_err(|error| output_failed(&error))
        }
        Group::Mcp {
            task,
            session,
            resend_for,
        } => {
            let platform = platform(os)?;
            let mut server = mcp::Server {
                platform: platform.as_ref(),
                task: TaskId::new(task)?,
                session,
                session_id: std::env::var("CLAUDE_CODE_SESSION_ID")
                    .ok()
                    .filter(|session_id| !session_id.is_empty()),
                resend_for: std::time::Duration::from_secs(resend_for),
                clock: &mcp::SystemClock,
                sleeper: &mcp::ThreadSleeper,
                unanswered: Vec::new(),
            };
            server.serve(&mut io::stdin().lock(), stdout)
        }
    }
}

fn exit(code: u8) -> ExitCode {
    ExitCode::from(code)
}

fn main() -> ExitCode {
    let arguments: Vec<OsString> = std::env::args_os().collect();
    let mut stdout = io::stdout().lock();
    let mut stderr = io::stderr().lock();
    if let Some(code) = help::answer(&cli(), &arguments, &mut stdout, &mut stderr) {
        return exit(code);
    }
    let command = match parse(&arguments, &mut stderr) {
        Ok(command) => command,
        Err(code) => return exit(code),
    };
    match run(command, std::env::consts::OS, &mut stdout) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            let _ignored = writeln!(stderr, "{error}");
            exit(exit_code(&error))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use team_model::error::Class;

    fn words(line: &[&str]) -> Vec<OsString> {
        line.iter().map(OsString::from).collect()
    }

    fn outcome(line: &[&str], os: &str) -> (Result<(), Error>, String) {
        let command = parse(&words(line), &mut Vec::new()).expect("the command line parses");
        let mut stdout = Vec::new();
        let result = run(command, os, &mut stdout);
        (result, String::from_utf8(stdout).expect("text"))
    }

    fn helped(line: &[String]) -> (Option<u8>, String, String) {
        let arguments: Vec<OsString> = line.iter().map(OsString::from).collect();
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
        assert_eq!(
            paths,
            [
                &["team"][..],
                &["team", "status"],
                &["team", "sessions"],
                &["team", "report"],
                &["team", "report", "show"],
                &["team", "mcp"],
            ]
            .map(|path| path
                .iter()
                .map(|word| (*word).to_owned())
                .collect::<Vec<_>>())
        );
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
                } else if flags[0] == "--help=full" {
                    assert!(stdout.contains("\nExit codes:\n"), "{line:?}: {stdout}");
                } else {
                    assert!(
                        stdout.contains(&format!("\nUsage:\n  {words}"))
                            && stdout.ends_with(&format!("Full help: {words} --help=full\n")),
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
    fn a_malformed_line_exits_2_naming_the_problem() {
        for line in [
            &["team"][..],
            &["team", "status", "--yaml"],
            &["team", "report", "show", "T1"],
            &["team", "mcp", "--task", "T1"],
            &[
                "team",
                "mcp",
                "--task",
                "T1",
                "--session",
                "s",
                "--resend-for",
                "0",
            ],
            &[
                "team",
                "mcp",
                "--task",
                "T1",
                "--session",
                "s",
                "--resend-for",
                "-1",
            ],
            &[
                "team",
                "mcp",
                "--task",
                "T1",
                "--session",
                "s",
                "--resend-for",
                "x",
            ],
            &[
                "team",
                "mcp",
                "--task",
                "T1",
                "--session",
                "s",
                "--resend-for",
                "1.5",
            ],
            &["team", "help"],
        ] {
            let mut stderr = Vec::new();
            let code = parse(&words(line), &mut stderr).expect_err("malformed");
            assert_eq!(code, 2, "{line:?}");
            assert!(!stderr.is_empty(), "{line:?}");
        }
    }

    #[test]
    fn mcp_takes_resend_for_in_whole_seconds_from_1_300_when_not_given() {
        for (line, seconds) in [
            (&["team", "mcp", "--task", "T1", "--session", "s"][..], 300),
            (
                &[
                    "team",
                    "mcp",
                    "--task",
                    "T1",
                    "--session",
                    "s",
                    "--resend-for",
                    "1",
                ],
                1,
            ),
            (
                &[
                    "team",
                    "mcp",
                    "--task",
                    "T1",
                    "--session",
                    "s",
                    "--resend-for",
                    "20",
                ],
                20,
            ),
        ] {
            let command = parse(&words(line), &mut Vec::new()).expect("parses");
            assert!(
                matches!(command.group, Group::Mcp { resend_for, .. } if resend_for == seconds),
                "{line:?}: {command:?}"
            );
        }
        for level in ["--help", "--help=full"] {
            let line = ["team", "mcp", level].map(str::to_owned);
            let (code, stdout, _) = helped(&line);
            assert_eq!(code, Some(0));
            assert!(
                stdout.contains("--resend-for <SECONDS>"),
                "{level}: {stdout}"
            );
        }
    }

    #[test]
    fn the_adapter_is_picked_by_the_os() {
        assert_eq!(Adapter::for_os("linux"), Ok(Adapter::Linux));
        assert_eq!(Adapter::for_os("macos"), Ok(Adapter::Macos));
        for os in ["windows", "freebsd"] {
            let error = Adapter::for_os(os).expect_err("refused");
            assert_eq!(
                (error.class, error.to_string(), exit_code(&error)),
                (
                    Class::Unavailable,
                    format!("no platform adapter for {os}"),
                    75
                )
            );
        }
    }

    #[test]
    fn every_command_refuses_on_any_os_but_linux_and_macos() {
        for (os, line) in [
            ("windows", &["team", "status"][..]),
            ("freebsd", &["team", "status"]),
            ("windows", &["team", "sessions"]),
            ("freebsd", &["team", "sessions", "--json"]),
            ("windows", &["team", "report", "show", "T1", "r1"]),
            (
                "freebsd",
                &["team", "mcp", "--task", "T1", "--session", "s"],
            ),
        ] {
            let (result, stdout) = outcome(line, os);
            let error = result.expect_err("refused");
            assert_eq!(
                (error.class, error.to_string(), stdout),
                (
                    Class::Unavailable,
                    format!("no platform adapter for {os}"),
                    String::new()
                )
            );
            assert_eq!(exit_code(&error), 75);
        }
    }
}
