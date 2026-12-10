#![forbid(unsafe_code)]

use std::env;
use std::ffi::OsString;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Duration;

use clap::{CommandFactory, FromArgMatches, Parser, Subcommand};
use door_discord::config::{self, Channels, Discord};
use door_discord::discord::{self, Api};
use door_discord::jobs::Door;
use door_discord::serve::{self, Stream};
use team_api::help;
use team_api::paths::Paths;
use team_api::staging;

#[derive(Debug, Parser)]
#[command(
    name = "door-discord",
    about = "The agent team's Discord door: it takes teamd's door jobs from its event stream and does each on Discord",
    disable_version_flag = true
)]
struct Command {
    #[command(subcommand)]
    group: Group,
}

#[derive(Debug, Subcommand)]
enum Group {
    #[command(
        about = "Connect to teamd's event stream with the door's token and answer each door job",
        after_long_help = "Reads the team home and teamd's socket as team does, the door's token from doors/discord.token under the state directory, the bot token from the DISCORD_BOT_TOKEN line of ~/.claude/channels/discord/.env, Daniel's ids from the allowFrom of ~/.claude/channels/discord/access.json, and the channels from bin/lib/discord-channels of its code checkout with the TEAM_<NAME>_CHANNEL overrides.\nWrites its log under door-discord/ of the state directory, seven days kept, and nothing of either token anywhere.\nCalls Discord's REST API, or TEAM_DISCORD_API when that starts with http://127.0.0.1: or https://.\nReconnects to a lost stream after 1, 2, 4 and 8 seconds, then every 15.\nRefuses to start with no team home, no door token, an unreadable channels file, or another TEAM_DISCORD_API, exiting 1."
    )]
    Serve {
        #[arg(
            long,
            value_name = "SECONDS",
            help = "Exit once no job has come for this long"
        )]
        idle_exit: Option<u64>,
    },
}

const CHANNELS: &str = "bin/lib/discord-channels";

fn code_dir() -> PathBuf {
    let built = Path::new(concat!(env!("CARGO_MANIFEST_DIR"), "/../.."));
    built.canonicalize().unwrap_or_else(|_| built.to_path_buf())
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

fn serve(idle_exit: Option<u64>) -> Result<(), String> {
    let paths = Paths::from_process().map_err(|error| error.to_string())?;
    let team_home = paths.team_home().map_err(|error| error.to_string())?;
    let channels = Channels::load(&code_dir().join(CHANNELS), &|name| env::var(name).ok())?;
    let base = discord::base_from(env::var(discord::API_VARIABLE).ok())?;
    let token_file = paths.state_dir().join("doors").join("discord.token");
    config::door_token(&token_file)?;
    let api = Api::new(base)?;
    serve::log_to_files(&paths.state_dir())?;
    let staging =
        staging::directory(&paths.runtime_dir(), &team_home).map_err(|error| error.to_string())?;
    let door = Door::new(api, channels, Discord::under_home(&paths.home), staging);
    let stream = Stream {
        runtime_dir: paths.runtime_dir(),
        team_home,
        token_file,
    };
    serve::serve(&door, &stream, idle_exit.map(Duration::from_secs));
    Ok(())
}

fn main() -> ExitCode {
    let arguments: Vec<OsString> = env::args_os().collect();
    let mut stdout = io::stdout();
    let mut stderr = io::stderr();
    if let Some(code) = help::answer(&cli(), &arguments, &mut stdout, &mut stderr) {
        return ExitCode::from(code);
    }
    let command = match parse(&arguments, &mut stderr) {
        Ok(command) => command,
        Err(code) => return ExitCode::from(code),
    };
    match command.group {
        Group::Serve { idle_exit } => match serve(idle_exit) {
            Ok(()) => ExitCode::SUCCESS,
            Err(reason) => {
                let _ignored = writeln!(stderr, "door-discord: {reason}");
                ExitCode::from(1)
            }
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_command_answers_help_and_says_what_it_reads_writes_and_refuses() {
        let cli = cli();
        assert_eq!(help::gaps(&cli), Vec::<String>::new());
        for path in help::paths(&cli) {
            let mut line: Vec<OsString> = path.iter().map(OsString::from).collect();
            line.push(OsString::from("--help"));
            let mut stdout = Vec::new();
            let mut stderr = Vec::new();
            let code = help::answer(&cli, &line, &mut stdout, &mut stderr);
            assert_eq!(code, Some(0), "{path:?}");
            assert!(stderr.is_empty(), "{path:?}");
        }
    }

    #[test]
    fn the_channels_file_is_in_the_code_checkout() {
        assert!(code_dir().join(CHANNELS).is_file());
    }
}
