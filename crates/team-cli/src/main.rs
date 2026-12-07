#![forbid(unsafe_code)]

mod guard;
mod hook;
mod lease;
mod render;
mod report;
mod sessions;
mod status;
mod uptake;

use std::ffi::OsString;
use std::io::{self, Read, Write};
use std::path::PathBuf;
use std::process::ExitCode;

use clap::{CommandFactory, FromArgMatches, Parser, Subcommand};
use team_api::help;
use team_api::wire::{UptakeQuery, UptakeTool, exit_code};
use team_cli::mcp;
use team_model::error::{Error, FileAction, Reason};
use team_model::ids::TaskId;
use team_model::lease::Role;
use team_platform::Platform;

#[derive(Debug, Parser)]
#[command(
    name = "team",
    about = "The agent team's client of teamd's API: its status, the lease, sessions, reports and MCP server, its guard hooks, the hook that only informs, a launch's rendered config and CodeGraph's uptake",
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
        subcommand,
        about = "Hold the team on one machine at a time: the lease teamd serves"
    )]
    Lease(LeaseCommand),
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
        subcommand,
        about = "Count how planner, builder and reviewer sessions took up a toolkit"
    )]
    Uptake(UptakeCommand),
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
    #[command(
        subcommand,
        about = "Run a PreToolUse guard hook over the hook's JSON on stdin"
    )]
    Guard(GuardCommand),
    #[command(
        subcommand,
        about = "Run a PreToolUse hook that only informs: it adds context and never blocks"
    )]
    Hook(HookCommand),
    #[command(
        name = "render-config",
        subcommand,
        about = "Print a launch's config in its harness's format"
    )]
    RenderConfig(RenderCommand),
}

#[derive(Debug, Subcommand)]
enum RenderCommand {
    #[command(
        about = "Print the launch's built-in MCP servers in Claude Code's format",
        after_long_help = "Reads whether --worktree holds .codegraph/codegraph.db as a regular file and where PATH finds codegraph; it needs no team home and no teamd, and runs nothing.\nPrints one JSON object and a newline: mcpServers holds team, the team's messaging server run as --launcher mcp, for every role but topic, and codegraph, CodeGraph's read-only MCP server at codegraph's absolute path, always loaded and with telemetry off, for a planner, builder or reviewer whose worktree is indexed when codegraph is found.\nRefuses, exiting 1 with one line on stderr, an unknown role, a relative --worktree or --launcher, and a worktree that is not a directory."
    )]
    Mcp {
        #[arg(
            long,
            value_name = "ROLE",
            help = "The launch's role: planner, builder, reviewer, ops or topic"
        )]
        role: String,
        #[arg(long, value_name = "TASK", help = "The task, as T<n>")]
        task: String,
        #[arg(long, value_name = "NAME", help = "The session's name")]
        session: String,
        #[arg(
            long,
            value_name = "PATH",
            help = "The launch's worktree, an absolute path"
        )]
        worktree: PathBuf,
        #[arg(
            long,
            value_name = "PATH",
            help = "The team program the team server runs, an absolute path"
        )]
        launcher: PathBuf,
    },
}

#[derive(Debug, Subcommand)]
enum HookCommand {
    #[command(
        name = "codegraph-reminder",
        about = "Remind a worker's recursive search of an indexed worktree of CodeGraph",
        after_long_help = "Reads the hook's JSON on stdin, at most 1 MiB, AGENT_TEAM_ROLE, HOME, and whether the Bash call's worktree root, its cwd or the nearest ancestor holding .git, holds .codegraph/codegraph.db as a regular file; it runs no codegraph command and reads no other file.\nFor a planner's, builder's or reviewer's recursive search (grep -r, rg, find, git grep and the rest) of that worktree, not filtered to files CodeGraph does not index, prints one PreToolUse JSON object whose additionalContext names the codegraph_explore tool and codegraph explore with the search's pattern, and a newline.\nRefuses nothing: it is not a guard, so for anything else, a malformed line or input included, it prints nothing and exits 0."
    )]
    CodegraphReminder,
}

#[derive(Debug, Subcommand)]
enum GuardCommand {
    #[command(
        about = "Keep a machine that lost the lease from acting: exit 2 blocks the tool call",
        after_long_help = "Reads the hook's JSON on stdin and, for a Bash call that may run gh, a push or a team- script, the classes python3 -I $TEAM_LIB/fence_rules.py gives within 10 seconds.\nChecks: arguments, input, command, triggers, classes, lease, fence, offline, in the order they can run; a refusal stops at lease:post, lease:answer, lease:wait, lease:archive, lease:push, fence:push, offline:push, offline:gh, offline:ci-wait or offline:wait.\nDecides from this machine's records alone: fenced, lease.json, offline and probe.json under ~/.local/state/agent-team; a probe older than 180 seconds, missing or unreadable cannot decide.\nThe fenced file is written by any lease reading that finds this machine's lease lost, a steal's or an --accept-ledger's prompt included, which still prints, and only a take clears it, the steal typed at a steal's prompt among them.\nWrites nothing on a pass; a refusal or a guard that cannot decide says \"Blocked: <why>\" and the line \"team guard fence checks: ...\" on stderr and exits 2.\nAppends one JSON line to the file TEAM_GUARD_REPORT names, on every run with checks."
    )]
    Fence {
        #[arg(
            long,
            conflicts_with = "assistant",
            help = "Judge the coordinator's calls"
        )]
        coordinator: bool,
        #[arg(long, help = "Judge the assistant's calls")]
        assistant: bool,
    },
}

impl GuardCommand {
    fn role(&self) -> Role {
        match self {
            GuardCommand::Fence {
                coordinator: true, ..
            } => Role::Coordinator,
            GuardCommand::Fence {
                assistant: true, ..
            } => Role::Assistant,
            GuardCommand::Fence { .. } => Role::Worker,
        }
    }
}

#[derive(Debug, Subcommand)]
enum LeaseCommand {
    #[command(
        about = "Print the lease, one \"field: value\" line each",
        after_long_help = "Reads teamd's lease answer: the lease on origin's lease branch, with its anchor, stale, age_minutes, mine, lost, fenced, offline_since, confirmed and fenced_now.\nOn a machine not yet fenced whose lease it confirms lost teamd fences it, as any lost reading does: fenced says so, and fenced_now holds that fence's line, at this reading only; otherwise it writes nothing but stdout.\nWith GitHub unreachable it prints the last known lease marked unconfirmed and exits 75.\nWith no teamd answering it prints this machine's local records of the lease marked unconfirmed and exits 75."
    )]
    Status {
        #[arg(long, help = "Print one JSON object, the API's lease")]
        json: bool,
    },
    #[command(
        about = "Say whether this machine holds the lease right now, confirmed against origin",
        after_long_help = "Reads teamd's check answer.\nWrites nothing but stdout.\nExits 1 saying why not, naming the holder, and 75 when no teamd serves the team home or GitHub is unreachable."
    )]
    Check,
    #[command(
        about = "Take a released lease, or take again one this machine holds",
        after_long_help = "Writes the lease through teamd: epoch + 1 when the holder changes.\nA lease another machine holds is refused, saying stale or fresh and its age.\nWith --steal it prints the lease on the controlling terminal, or the file TEAM_LEASE_TTY names, reads the holder's name typed there, and takes the lease with stolen_from; no terminal, no steal.\nWith --accept-ledger it prints the ledger's line count and head on that terminal, takes the lease only on that count typed, and teamd appends ledger-accepted.\nOn a machine that lost the lease either prompt fences it first and still prints, so the holder's name typed at the steal's prompt takes the lease and clears the fence.\nAn assistant session is refused.\nExits 1 refused, 75 when no teamd serves the team home, GitHub is unreachable or the lease kept moving."
    )]
    Take {
        #[arg(
            long,
            conflicts_with = "accept_ledger",
            help = "Steal the lease another machine holds, confirmed on your terminal"
        )]
        steal: bool,
        #[arg(
            long,
            help = "Take the lease on a ledger that does not extend its anchor, confirmed on your terminal"
        )]
        accept_ledger: bool,
    },
    #[command(
        about = "Renew the lease this machine holds",
        after_long_help = "Writes a new renewed_at through teamd.\nOn a machine that lost the lease teamd fences it instead and this exits 1.\nAn assistant session is refused.\nExits 75 when no teamd serves the team home or GitHub is unreachable."
    )]
    Renew,
    #[command(
        about = "Release the lease this machine holds",
        after_long_help = "Writes state released through teamd, with the anchor at --commit when given.\nA released lease is left as it is, exiting 0, unless this machine's record shows it held the lease and lost it, when teamd fences it and this exits 1.\nAn assistant session is refused.\nExits 75 when no teamd serves the team home or GitHub is unreachable."
    )]
    Release {
        #[arg(
            long,
            value_name = "SHA",
            help = "The team home commit whose ledger the anchor records"
        )]
        commit: Option<String>,
    },
    #[command(
        about = "Record the ledger's line count and head at a team home commit as the lease's anchor",
        after_long_help = "Writes the anchor through teamd; the holder only.\nExits 1 refused, 75 when no teamd serves the team home or GitHub is unreachable."
    )]
    Anchor {
        #[arg(
            long,
            value_name = "SHA",
            help = "The team home commit whose ledger the anchor records"
        )]
        commit: String,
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

#[derive(Debug, Subcommand)]
enum UptakeCommand {
    #[command(
        about = "Print the share of sessions that called CodeGraph, by role, period and arm, and whether the stop rule holds",
        after_long_help = "Reads teamd's uptake answer: the ledger's planner, builder and reviewer launches from --since, or the first, to before --until, or now, with --project's alone when given, and each launch's transcript.\nGroups them by role, by period (before or after --split, or all with no split) and by arm (codegraph when the launch listed the codegraph toolkit, else -).\nPrints a header line, one row per group, the stop rule's line over the after period's read sessions, or all of them with no split, and a line saying the query calls exclude codegraph sync, status, init and index; first is the first call's position among the session's calls as median/min/max, and - is a rate or value with nothing to count.\nTakes RFC 3339 times with an offset, in whole seconds, and sends them in UTC; refuses another time, exiting 2.\nWrites nothing but stdout.\nRefuses a split not strictly between --since and --until, exiting 1, and exits 75 when no teamd serves the team home."
    )]
    Codegraph {
        #[arg(
            long,
            value_name = "PROJECT",
            help = "Count only launches for this project"
        )]
        project: Option<String>,
        #[arg(long, value_name = "TIME", value_parser = uptake::time, help = "Count launches from this time on")]
        since: Option<String>,
        #[arg(long, value_name = "TIME", value_parser = uptake::time, help = "Count launches before this time; now when not given")]
        until: Option<String>,
        #[arg(long, value_name = "TIME", value_parser = uptake::time, help = "Split the launches into before and after this time")]
        split: Option<String>,
        #[arg(long, help = "Print one JSON object, the API's uptake answer")]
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

impl LeaseCommand {
    fn verb(self) -> lease::Verb {
        match self {
            LeaseCommand::Status { json } => lease::Verb::Status { json },
            LeaseCommand::Check => lease::Verb::Check,
            LeaseCommand::Take {
                steal,
                accept_ledger,
            } => lease::Verb::Take {
                steal,
                accept_ledger,
            },
            LeaseCommand::Renew => lease::Verb::Renew,
            LeaseCommand::Release { commit } => lease::Verb::Release { commit },
            LeaseCommand::Anchor { commit } => lease::Verb::Anchor { commit },
        }
    }
}

struct Env {
    lease: lease::Env,
    guard: guard::Settings,
    hook: hook::Settings,
}

struct Out<'a> {
    stdout: &'a mut dyn Write,
    stderr: &'a mut dyn Write,
}

fn run(
    command: Command,
    os: &str,
    env: &Env,
    stdin: &mut dyn Read,
    out: &mut Out<'_>,
) -> Result<u8, Error> {
    match command.group {
        Group::Lease(lease) => {
            let verb = lease.verb();
            if let Some(refused) = lease::refusal(&verb, &env.lease) {
                return Err(refused);
            }
            lease::run(
                platform(os)?.as_ref(),
                &env.lease,
                verb,
                &mut lease::Out {
                    stdout: out.stdout,
                    stderr: out.stderr,
                },
            )
            .map(|()| 0)
        }
        Group::Status { json } => {
            let text = status::run(platform(os)?.as_ref(), json)?;
            out.stdout
                .write_all(text.as_bytes())
                .map_err(|error| output_failed(&error))
                .map(|()| 0)
        }
        Group::Sessions { json } => {
            let text = sessions::run(platform(os)?.as_ref(), json)?;
            out.stdout
                .write_all(text.as_bytes())
                .map_err(|error| output_failed(&error))
                .map(|()| 0)
        }
        Group::Report(ReportCommand::Show { task, id, json }) => {
            let platform = platform(os)?;
            let text = report::show(platform.as_ref(), &TaskId::new(task)?, &id, json)?;
            out.stdout
                .write_all(text.as_bytes())
                .map_err(|error| output_failed(&error))
                .map(|()| 0)
        }
        Group::Uptake(UptakeCommand::Codegraph {
            project,
            since,
            until,
            split,
            json,
        }) => {
            let query = UptakeQuery {
                tool: UptakeTool::Codegraph,
                project,
                since,
                until,
                split,
            };
            let text = uptake::run(platform(os)?.as_ref(), &query, json)?;
            out.stdout
                .write_all(text.as_bytes())
                .map_err(|error| output_failed(&error))
                .map(|()| 0)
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
            server
                .serve(&mut io::BufReader::new(stdin), out.stdout)
                .map(|()| 0)
        }
        Group::Guard(guard) => Ok(guard::fence(
            guard.role(),
            platform(os),
            &env.guard,
            stdin,
            out.stderr,
        )),
        Group::Hook(HookCommand::CodegraphReminder) => {
            Ok(hook::codegraph_reminder(&env.hook, stdin, out.stdout))
        }
        Group::RenderConfig(RenderCommand::Mcp {
            role,
            task,
            session,
            worktree,
            launcher,
        }) => {
            let text = render::mcp(
                platform(os)?.as_ref(),
                render::McpRequest {
                    role,
                    task,
                    session,
                    worktree,
                    launcher,
                },
            )?;
            out.stdout
                .write_all(text.as_bytes())
                .map_err(|error| output_failed(&error))
                .map(|()| 0)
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
    let settings = guard::Settings::from_process();
    let guarded = guard::named(&arguments);
    let informing = hook::named(&arguments);
    let parsed = if guarded || informing {
        parse(&arguments, &mut Vec::new())
    } else {
        parse(&arguments, &mut stderr)
    };
    let command = match parsed {
        Ok(command) => command,
        Err(_) if informing => return exit(0),
        Err(_) if guarded => return exit(guard::refuse_arguments(&settings, &mut stderr)),
        Err(code) => return exit(code),
    };
    match run(
        command,
        std::env::consts::OS,
        &Env {
            lease: lease::Env::from_process(),
            guard: settings,
            hook: hook::Settings::from_process(),
        },
        &mut io::stdin().lock(),
        &mut Out {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    ) {
        Ok(code) => exit(code),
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

    fn outcome(line: &[&str], os: &str) -> (Result<u8, Error>, String) {
        let command = parse(&words(line), &mut Vec::new()).expect("the command line parses");
        let mut stdout = Vec::new();
        let env = Env {
            lease: lease::Env {
                assistant: false,
                tty: PathBuf::from("/nonexistent/tty"),
            },
            guard: guard::Settings::default(),
            hook: hook::Settings::default(),
        };
        let result = run(
            command,
            os,
            &env,
            &mut io::empty(),
            &mut Out {
                stdout: &mut stdout,
                stderr: &mut Vec::new(),
            },
        );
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
                &["team", "lease"],
                &["team", "lease", "status"],
                &["team", "lease", "check"],
                &["team", "lease", "take"],
                &["team", "lease", "renew"],
                &["team", "lease", "release"],
                &["team", "lease", "anchor"],
                &["team", "sessions"],
                &["team", "report"],
                &["team", "report", "show"],
                &["team", "uptake"],
                &["team", "uptake", "codegraph"],
                &["team", "mcp"],
                &["team", "guard"],
                &["team", "guard", "fence"],
                &["team", "hook"],
                &["team", "hook", "codegraph-reminder"],
                &["team", "render-config"],
                &["team", "render-config", "mcp"],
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
            &["team", "uptake"],
            &["team", "uptake", "serena"],
            &["team", "uptake", "codegraph", "--since", "yesterday"],
            &[
                "team",
                "uptake",
                "codegraph",
                "--split",
                "2026-12-01T00:00:00.5Z",
            ],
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
            &["team", "lease"],
            &["team", "lease", "take", "--steal", "--accept-ledger"],
            &["team", "lease", "anchor"],
            &["team", "lease", "status", "--steal"],
            &["team", "lease", "renew", "--json"],
            &["team", "guard"],
            &["team", "guard", "fence", "--coordinator", "--assistant"],
            &["team", "guard", "fence", "--worker"],
            &["team", "hook"],
            &["team", "hook", "codegraph-reminder", "--json"],
            &["team", "render-config"],
            &["team", "render-config", "settings"],
            &["team", "render-config", "mcp", "--role", "builder"],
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
            ("freebsd", &["team", "uptake", "codegraph", "--json"]),
            (
                "freebsd",
                &["team", "mcp", "--task", "T1", "--session", "s"],
            ),
            (
                "windows",
                &[
                    "team",
                    "render-config",
                    "mcp",
                    "--role",
                    "builder",
                    "--task",
                    "T1",
                    "--session",
                    "s",
                    "--worktree",
                    "/",
                    "--launcher",
                    "/bin/team",
                ],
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
