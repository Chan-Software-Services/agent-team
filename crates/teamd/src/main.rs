#![forbid(unsafe_code)]

mod client;
mod serve;
mod session;
mod vcs;

use std::collections::BTreeSet;
use std::ffi::OsString;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Duration;

use clap::{CommandFactory, FromArgMatches, Parser, Subcommand, ValueEnum};
use serde::Serialize;
use team_api::client::ClientError;
use team_api::help;
use team_api::paths::code_dir;
use team_api::schema::api_schema_json;
use team_core::ledger;
use team_model::contract::contract_json;
use team_model::error::{Error, PlatformReason, TeamdReason};
use team_model::event::compact;
use team_model::ids::DoorKind;
use team_model::lifecycle::lifecycle_json;
use team_model::rename::upcast_jq;
use team_model::role::Role;
use team_platform::{Platform, STOP_LIMIT};
use teamd::background::{Asked, Background};
use teamd::{doors, service};

#[derive(Debug, Parser)]
#[command(
    name = "teamd",
    about = "The agent team's engine: the API service that is the ledger's one writer, its install, and the commands bash calls",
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
        after_long_help = "Reads the team home's ledger and records, and API requests on teamd-<12 hex>.sock under the runtime directory.\nWrites the team home's ledger, its socket, and under the state directory its lock, its log and its note of the heartbeat run under way.\nRefuses to start while another teamd serves the same team home, exiting 75.\nTrusts the ledger: a line carrying report_id, report_kind and report_session is a report's record, whoever wrote it.\nDrops a report whose sender closes its connection before the answer, its judging and an append waiting on the lock included, so nothing is recorded until the sender sends it again under its id.\nNotifies the service manager when it is ready, at each heartbeat mark it handles, and when it stops; with no service manager it notifies nothing."
    )]
    Serve {
        #[arg(
            long,
            value_name = "SECONDS",
            help = "Exit once no request has come for this long"
        )]
        idle_exit: Option<u64>,
        #[arg(
            long,
            help = "Run no heartbeat, whatever heartbeat-enabled says; for runs outside the service"
        )]
        no_heartbeat: bool,
        #[arg(
            long,
            value_name = "DIR",
            help = "Run the team's scripts from this code checkout, not the one teamd was built in (a test's own)"
        )]
        code: Option<PathBuf>,
        #[arg(
            long,
            help = "Run no lease watch, so origin is read only by a lease verb"
        )]
        no_lease_watch: bool,
        #[arg(
            long,
            help = "Run the inbox's rules only when a client asks for the inbox, never on an append or a heartbeat"
        )]
        no_inbox: bool,
    },
    #[command(subcommand, about = "Install, run and read the teamd service")]
    Service(ServiceCommand),
    #[command(subcommand, about = "Make the doors' tokens")]
    Door(DoorCommand),
    #[command(subcommand, about = "Start and read the harness's sessions")]
    Session(SessionCommand),
    #[command(subcommand, about = "Read the version control host")]
    Vcs(VcsCommand),
}

#[derive(Debug, Subcommand)]
enum LedgerCommand {
    #[command(
        about = "Append the event on stdin, printing <push> <inbox> <task> <kind>, its lifecycle warnings on stderr",
        after_long_help = "Reads one JSON event on stdin.\nAsks the running teamd serve of the team home to write it as one line of its ledger.\nRefuses an event the ledger's contract refuses, a writer it does not name, the writer teamd, whose lines teamd alone writes, a ledger whose lock is held past --wait, a service that is not running within --wait, or 30 seconds with none, and one that does not answer within 30 seconds plus any --wait."
    )]
    Append {
        #[arg(long, value_name = "SCRIPT", help = "The script appending it")]
        writer: String,
        #[arg(
            long,
            value_name = "SECONDS",
            help = "Wait at most this long for the service and for the ledger's lock"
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
        after_long_help = "Reads the ledger, by default the team home's.\nWrites nothing but stdout: one JSON line with the events the machines refuse, the chain's breaks and the unreadable lines.\nRefuses a ledger it cannot read."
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
    #[command(
        about = "Print the jq module of the wire's renames, committed as bin/lib/upcast.jq",
        after_long_help = "Reads nothing: it prints from the tables compiled into teamd.\nWrites nothing but stdout.\nRefuses nothing."
    )]
    UpcastJq,
}

#[derive(Debug, Clone, Subcommand)]
enum ServiceCommand {
    #[command(
        about = "Install the service's unit",
        after_long_help = "Reads AGENT_TEAM_ROLE, TEAM_HOME and PATH.\nWrites the user unit agent-team-teamd with this shell's PATH, which ensure and status keep.\nRefuses when AGENT_TEAM_ROLE is set and is not coordinator, as in a worker's session or the assistant's, and on a machine with no service manager."
    )]
    Install,
    #[command(
        about = "Remove the service's unit",
        after_long_help = "Reads AGENT_TEAM_ROLE and the user unit agent-team-teamd.\nWrites it away, stopping the service.\nRefuses when AGENT_TEAM_ROLE is set and is not coordinator, as in a worker's session or the assistant's, and on a machine with no service manager."
    )]
    Uninstall,
    #[command(
        about = "Start the service",
        after_long_help = "Reads AGENT_TEAM_ROLE and the user unit agent-team-teamd.\nWrites nothing but the service's state.\nReturns once teamd serves its socket, and exits 75 when it does not within 90 seconds of the service manager's command, or sooner when it ended or that command failed.\nRefuses when AGENT_TEAM_ROLE is set and is not coordinator, as in a worker's session or the assistant's, and when the unit is not installed."
    )]
    Start,
    #[command(
        about = "Stop the service",
        after_long_help = "Reads AGENT_TEAM_ROLE and the user unit agent-team-teamd.\nWrites nothing but the service's state, then reads its status again and refuses, exiting 75, when it is still active.\nSays so and exits 0 when the unit is not installed.\nRefuses when AGENT_TEAM_ROLE is set and is not coordinator, as in a worker's session or the assistant's."
    )]
    Stop,
    #[command(
        about = "Restart the service",
        after_long_help = "Reads AGENT_TEAM_ROLE and the user unit agent-team-teamd.\nWrites nothing but the service's state.\nReturns once teamd serves its socket, and exits 75 when it does not within 90 seconds of the service manager's command, or sooner when it ended or that command failed.\nRefuses when AGENT_TEAM_ROLE is set and is not coordinator, as in a worker's session or the assistant's, and when the unit is not installed."
    )]
    Restart,
    #[command(
        about = "Print whether the services are installed and running",
        after_long_help = "Reads the user units agent-team-teamd and agent-team-door-discord and their state.\nWrites nothing but stdout: teamd's lines then door-discord's, or with --json teamd's fields with door-discord's under door_discord.\nRefuses on a machine with no service manager."
    )]
    Status {
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Install, start or restart the services as they need, saying which",
        after_long_help = "Reads AGENT_TEAM_ROLE, the user units agent-team-teamd and agent-team-door-discord, their state, and the file each process runs and the teamd and door-discord binaries, by device and inode.\nWrites each door's token file when it is missing or blank, as teamd door token does, then teamd's unit when it is missing or differs but for its PATH, which an installed unit keeps unless --path is given, then door-discord's unit when it is missing or differs, and each service's state, saying a line for teamd and then one for door-discord.\nA unit written in a later second than the one its running process started in counts as differing, as on macOS does one that launchd has not loaded into the running job, so a service left on an older unit is rewritten and restarted.\nNeither installs, starts nor restarts a service whose binary is not built, stops an installed one that is not active, and refuses naming the build.\nRestarts a running, current teamd when it wrote a token, since teamd reads the tokens only at its start and on SIGHUP.\nTurns to door-discord once teamd serves its socket, and exits 75 when it does not within 90 seconds of the service manager's command, or sooner when it ended or that command failed.\nRefuses when AGENT_TEAM_ROLE is set and is not coordinator, as in a worker's session or the assistant's, on a machine with no service manager, and with --no-install when either service is not installed, changing nothing."
    )]
    Ensure {
        #[arg(
            long,
            help = "Write this shell's PATH into the unit too, as team-timers enable does"
        )]
        path: bool,
        #[arg(
            long,
            value_name = "DIR",
            help = "Point the units at this code checkout's binaries, not those of the one teamd was built in (a test's own)"
        )]
        code: Option<PathBuf>,
        #[arg(
            long,
            help = "Change nothing when either service is not installed, since an install is Daniel's"
        )]
        no_install: bool,
    },
}

#[derive(Debug, Clone, Copy, Subcommand)]
enum DoorCommand {
    #[command(
        about = "Write a door's token file when it is missing or blank, printing nothing of the token",
        after_long_help = "Reads the door's token file, doors/<door>.token under the state directory.\nWrites 32 random bytes as hex to it, mode 0600 in a 0700 directory, when it is missing or blank, or always with --rotate; a running teamd reads it at its start and on SIGHUP.\nRefuses on a machine with no platform adapter."
    )]
    Token {
        #[arg(long, value_enum, help = "The door whose token it is")]
        door: DoorArg,
        #[arg(long, help = "Write a new token even when one is in place")]
        rotate: bool,
    },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum DoorArg {
    Discord,
}

impl DoorArg {
    fn kind(self) -> DoorKind {
        match self {
            DoorArg::Discord => DoorKind::Discord,
        }
    }
}

#[derive(Debug, Subcommand)]
enum SessionCommand {
    #[command(
        about = "Print each session's activity from the session list on stdin",
        after_long_help = "Reads the session list on stdin and the harness's transcripts written within --parse-after.\nWrites nothing but stdout.\nRefuses a session list that is not JSON."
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
        about = "Start the session the JSON object on stdin describes and print what started as one JSON line",
        after_long_help = "Reads one JSON object on stdin, each key optional: name, model, effort, compact_at (tokens), settings, user_settings_only, mcp_config, mcp_only, toolkit_dirs, system_prompt_file, permissions (auto or bypass), channel, restricted, tools, directory, prompt.\nPrints id (null when the harness named none), promptless and untrusted.\nStarts the harness's command with an empty stdin and logs nothing in the ledger.\nRefuses an unknown key, a directory that is missing, a harness that exits with an error and one that gives no answer within --limit, which it ends."
    )]
    Launch {
        #[arg(
            long,
            value_name = "SECONDS",
            default_value_t = 600,
            help = "End a harness command that gives no answer within this long"
        )]
        limit: u64,
    },
    #[command(
        about = "Print the harness's sessions",
        after_long_help = "Reads the harness's session list.\nWrites nothing but stdout.\nRefuses when the harness cannot be asked."
    )]
    List {
        #[arg(long, help = "Include the sessions that have ended")]
        all: bool,
    },
    #[command(
        about = "Print a session's log",
        after_long_help = "Reads the harness's log of the session.\nWrites nothing but stdout.\nRefuses a session the harness does not know."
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
        after_long_help = "Reads the pull request from the version control host.\nWrites nothing but stdout.\nRefuses a URL that names no pull request."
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

fn platform(os: &str) -> Result<Box<dyn Platform + Send + Sync>, Error> {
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
    Error::from(PlatformReason::NoPlatformAdapter(os.to_owned()))
}

fn own_uid() -> u32 {
    rustix::process::getuid().as_raw()
}

fn output_failed(error: &io::Error) -> Error {
    Error::from(PlatformReason::PathUnavailable {
        action: team_model::error::FileAction::Append,
        path: PathBuf::from("/dev/stdout"),
        cause: error.to_string(),
    })
}

fn say(stream: &mut dyn Write, line: &str) -> Result<(), Error> {
    writeln!(stream, "{line}").map_err(|error| output_failed(&error))
}

fn json_line(value: &impl Serialize) -> String {
    serde_json::to_value(value).map_or_else(|error| error.to_string(), |value| compact(&value))
}

fn stdin_text(stdin: &mut dyn Read) -> Result<String, Error> {
    let mut bytes = Vec::new();
    stdin.read_to_end(&mut bytes).map_err(|error| {
        Error::from(PlatformReason::PathUnavailable {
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

fn asked(no_lease_watch: bool, no_inbox: bool) -> Asked {
    let mut left_out = BTreeSet::new();
    if no_lease_watch {
        left_out.insert(Background::LeaseWatch);
    }
    if no_inbox {
        left_out.insert(Background::Inbox);
    }
    Asked::AllBut(left_out)
}

fn run(command: Command, os: &str, streams: &mut Streams<'_>) -> Result<(), ClientError> {
    match command.group {
        Group::Generate(Generated::Contract) => write!(streams.stdout, "{}", contract_json())
            .map_err(|error| ClientError::from(output_failed(&error))),
        Group::Generate(Generated::Lifecycle) => write!(streams.stdout, "{}", lifecycle_json())
            .map_err(|error| ClientError::from(output_failed(&error))),
        Group::Generate(Generated::ApiSchema) => write!(streams.stdout, "{}", api_schema_json())
            .map_err(|error| ClientError::from(output_failed(&error))),
        Group::Generate(Generated::UpcastJq) => write!(streams.stdout, "{}", upcast_jq())
            .map_err(|error| ClientError::from(output_failed(&error))),
        Group::Ledger(command) => {
            let platform = platform(os)?;
            run_ledger(command, platform.as_ref(), streams)
        }
        Group::Serve {
            idle_exit,
            no_heartbeat,
            code,
            no_lease_watch,
            no_inbox,
        } => Ok(serve::run(
            platform(os)?,
            serve::Serving {
                idle_exit: idle_exit.map(Duration::from_secs),
                heartbeat: !no_heartbeat,
                code: code.unwrap_or_else(code_dir),
                asked: asked(no_lease_watch, no_inbox),
            },
        )?),
        Group::Service(command) => Ok(run_service(command, platform(os)?.as_ref(), streams)?),
        Group::Door(DoorCommand::Token { door, rotate }) => {
            let platform = platform(os)?;
            let door = door.kind();
            let written = doors::write_token(platform.as_ref(), door, rotate)?;
            let path = doors::token_path(platform.as_ref(), door);
            Ok(say(
                streams.stdout,
                &if written {
                    format!("{door}'s token was written to {}", path.display())
                } else {
                    format!(
                        "{door}'s token is in place at {}; --rotate writes a new one",
                        path.display()
                    )
                },
            )?)
        }
        Group::Session(SessionCommand::Activity { parse_after }) => Ok(session::activity(
            os,
            Duration::from_secs(parse_after),
            streams,
        )?),
        Group::Session(SessionCommand::Launch { limit }) => {
            Ok(session::launch(os, Duration::from_secs(limit), streams)?)
        }
        Group::Session(SessionCommand::List { all }) => Ok(session::list(os, all, streams)?),
        Group::Session(SessionCommand::Logs { id }) => Ok(session::logs(os, &id, streams)?),
        Group::Vcs(VcsCommand::Pr { url }) => {
            Ok(vcs::pr(&url, &code_dir(), platform(os)?.into(), streams)?)
        }
    }
}

fn refuse_all_but_the_coordinator(command: &ServiceCommand) -> Result<(), Error> {
    match command {
        ServiceCommand::Status { .. } => Ok(()),
        ServiceCommand::Install
        | ServiceCommand::Uninstall
        | ServiceCommand::Start
        | ServiceCommand::Stop
        | ServiceCommand::Restart
        | ServiceCommand::Ensure { .. } => {
            let role = std::env::var_os("AGENT_TEAM_ROLE").unwrap_or_default();
            let role = role.to_string_lossy();
            if role.is_empty() || role == Role::Coordinator.word() {
                return Ok(());
            }
            Err(Error::from(TeamdReason::ServiceRoleRefused(
                role.into_owned(),
            )))
        }
    }
}

fn run_service(
    command: ServiceCommand,
    platform: &dyn Platform,
    streams: &mut Streams<'_>,
) -> Result<(), Error> {
    refuse_all_but_the_coordinator(&command)?;
    let spec = |code: &Path| {
        let path = std::env::var_os("PATH").unwrap_or_default();
        let path = path
            .to_str()
            .ok_or_else(|| Error::from(PlatformReason::UnitPathUnwritable(PathBuf::from(&path))))?;
        service::spec(&platform.team_home()?, code, path)
    };
    let door_spec =
        |code: &Path| service::door_spec(&platform.team_home()?, &platform.runtime_dir(), code);
    let built = code_dir();
    let line = match command {
        ServiceCommand::Install => service::install(platform, &spec(&built)?)?,
        ServiceCommand::Uninstall => service::uninstall(platform)?,
        ServiceCommand::Start => service::start(platform)?,
        ServiceCommand::Stop => service::stop(platform, STOP_LIMIT)?,
        ServiceCommand::Restart => service::restart(platform)?,
        ServiceCommand::Status { json: true } => json_line(&service::status(
            platform,
            &spec(&built)?,
            &door_spec(&built)?,
        )?),
        ServiceCommand::Status { json: false } => {
            service::status(platform, &spec(&built)?, &door_spec(&built)?)?
                .lines()
                .join("\n")
        }
        ServiceCommand::Ensure {
            path,
            code,
            no_install,
        } => {
            if no_install {
                service::require_installed(platform)?;
            }
            let code = code.unwrap_or(built);
            let path = if path {
                service::UnitPath::Given
            } else {
                service::UnitPath::Kept
            };
            let door_spec = door_spec(&code)?;
            let (teamd, door) = match spec(&code) {
                Ok(spec) => service::ensure_all(platform, &spec, &door_spec, path),
                Err(error) => (
                    Err(error),
                    service::ensure(platform, &door_spec, service::UnitPath::Kept),
                ),
            };
            return ensured(teamd, door, streams);
        }
    };
    say(streams.stdout, &line)
}

fn ensured(
    teamd: Result<service::Ensured, Error>,
    door: Result<service::Ensured, Error>,
    streams: &mut Streams<'_>,
) -> Result<(), Error> {
    if let Ok(ensured) = &teamd {
        say(streams.stdout, &ensured.line(service::Unit::Teamd))?;
    }
    if let Ok(ensured) = &door {
        say(streams.stdout, &ensured.line(service::Unit::DoorDiscord))?;
    }
    match (teamd, door) {
        (Err(teamd), Err(door)) => {
            say(streams.stderr, &door.to_string())?;
            Err(teamd)
        }
        (Err(failed), Ok(_)) | (Ok(_), Err(failed)) => Err(failed),
        (Ok(_), Ok(_)) => Ok(()),
    }
}

fn run_ledger(
    command: LedgerCommand,
    platform: &dyn Platform,
    streams: &mut Streams<'_>,
) -> Result<(), ClientError> {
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
            Ok(say(streams.stdout, &json_line(&report))?)
        }
        LedgerCommand::CheckLifecycle { file } => {
            let path = ledger_file(platform, file)?;
            let from = ledger::lifecycle_from_environment();
            let report = ledger::check_lifecycle(platform, &path, from.as_deref())?;
            Ok(say(streams.stdout, &json_line(&report))?)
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
            Ok(serve::replay_check(platform, &path, streams)?)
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
    let mut stdout = io::stdout();
    let mut stderr = io::stderr();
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

    fn asked_by(flags: &[&str]) -> Asked {
        let arguments: Vec<OsString> = ["teamd", "serve"]
            .iter()
            .chain(flags)
            .map(OsString::from)
            .collect();
        let command = parse(&arguments, &mut Vec::new()).expect("the command line parses");
        let Group::Serve {
            no_lease_watch,
            no_inbox,
            ..
        } = command.group
        else {
            panic!("serve parses as another group");
        };
        asked(no_lease_watch, no_inbox)
    }

    #[test]
    fn serve_asks_for_every_background_job_but_those_its_flags_leave_out() {
        let all_but = |left_out: &[Background]| Asked::AllBut(left_out.iter().copied().collect());
        let (watch, inbox) = (Background::LeaseWatch, Background::Inbox);
        assert_eq!(asked_by(&[]), all_but(&[]));
        assert_eq!(asked_by(&["--no-lease-watch"]), all_but(&[watch]));
        assert_eq!(asked_by(&["--no-inbox"]), all_but(&[inbox]));
        assert_eq!(
            asked_by(&["--no-lease-watch", "--no-inbox"]),
            all_but(&[watch, inbox])
        );
        assert_eq!(asked_by(&["--no-heartbeat"]), all_but(&[]));
    }

    fn outcome(arguments: &[&str], os: &str) -> (Result<(), ClientError>, String) {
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
    fn the_adapter_is_picked_by_the_os() {
        assert_eq!(Adapter::for_os("linux"), Ok(Adapter::Linux));
        assert_eq!(Adapter::for_os("macos"), Ok(Adapter::Macos));
        for os in ["windows", "freebsd"] {
            let error = Adapter::for_os(os).expect_err("refused");
            assert_eq!(
                (error.class, error.to_string(), error.exit_code()),
                (
                    Class::Unavailable,
                    format!("no platform adapter for {os}"),
                    75
                )
            );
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
            assert_eq!(
                outcome(&["teamd", "generate", "upcast-jq"], os).1,
                upcast_jq()
            );
        }
    }

    #[test]
    fn every_command_that_needs_the_platform_refuses_on_any_os_but_linux_and_macos() {
        for os in ["windows", "freebsd"] {
            for arguments in [
                &["teamd", "ledger", "append", "--writer", "team-log"][..],
                &["teamd", "ledger", "check", "--writer", "team-log"],
                &["teamd", "ledger", "check-contract", "/nowhere"],
                &["teamd", "ledger", "check-lifecycle"],
                &["teamd", "ledger", "fold", "/nowhere"],
                &["teamd", "ledger", "replay-check", "/nowhere"],
                &["teamd", "serve"],
                &["teamd", "serve", "--idle-exit", "10"],
                &["teamd", "serve", "--no-heartbeat"],
                &["teamd", "serve", "--no-lease-watch"],
                &["teamd", "serve", "--no-inbox"],
                &["teamd", "service", "ensure"],
                &["teamd", "service", "status", "--json"],
                &["teamd", "door", "token", "--door", "discord"],
                &["teamd", "door", "token", "--door", "discord", "--rotate"],
                &["teamd", "session", "activity", "--parse-after", "60"],
                &["teamd", "session", "launch"],
                &["teamd", "session", "list"],
                &["teamd", "session", "list", "--all"],
                &["teamd", "session", "logs", "abc"],
                &["teamd", "vcs", "pr", "https://github.com/o/r/pull/1"],
            ] {
                let (result, stdout) = outcome(arguments, os);
                let error = result.expect_err("refused");
                assert_eq!(
                    (error.class(), error.to_string(), error.exit_code(), stdout),
                    (
                        Class::Unavailable,
                        format!("no platform adapter for {os}"),
                        75,
                        String::new()
                    ),
                    "{arguments:?}"
                );
            }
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

    #[cfg(any(target_os = "linux", target_os = "macos"))]
    #[test]
    fn on_linux_and_macos_a_ledger_command_reaches_the_ledger() {
        let (result, _) = outcome(
            &["teamd", "ledger", "fold", "/nowhere/ledger.jsonl"],
            std::env::consts::OS,
        );
        let error = result.expect_err("no such ledger");
        assert_eq!(
            error.to_string(),
            "could not read /nowhere/ledger.jsonl: it does not exist"
        );
    }
}
