use std::ffi::OsString;
use std::fs;
use std::io::{Read, Write};
use std::path::PathBuf;

use std::time::Duration;

use harness_claude_code::hook::{additional_context, pre_tool_bash, subagent_stop};
use harness_claude_code::transcript::agent_run;
use team_api::client::{Client, ClientError};
use team_api::wire::ConsultRecordRequest;
use team_model::codegraph::{INDEX, reminder, reminder_due};
use team_model::consult::Packet;
use team_model::error::{Class, Error};
use team_model::role::Role;
use team_platform::Platform;

const LIMIT: u64 = 1 << 20;

const RECORDED: [&str; 2] = ["consultant", "classifier"];

const TRANSCRIPT_TIME: Duration = Duration::from_secs(10);

#[derive(Debug, Default)]
pub(crate) struct Settings {
    pub(crate) role: Option<OsString>,
    pub(crate) home: Option<PathBuf>,
    pub(crate) task: Option<String>,
    pub(crate) session: Option<String>,
}

impl Settings {
    pub(crate) fn from_process() -> Self {
        let named = |name: &str| std::env::var_os(name).filter(|value| !value.is_empty());
        Self {
            role: named("AGENT_TEAM_ROLE"),
            home: named("HOME").map(PathBuf::from),
            task: named("AGENT_TEAM_TASK").and_then(|task| task.into_string().ok()),
            session: named("CLAUDE_CODE_SESSION_ID").and_then(|id| id.into_string().ok()),
        }
    }
}

pub(crate) fn named(arguments: &[OsString]) -> bool {
    arguments.get(1).is_some_and(|word| word == "hook")
}

pub(crate) fn codegraph_reminder(
    settings: &Settings,
    stdin: &mut dyn Read,
    stdout: &mut dyn Write,
) -> u8 {
    if let Some(line) = line(settings, stdin) {
        let _ignored = stdout.write_all(line.as_bytes());
    }
    0
}

fn line(settings: &Settings, stdin: &mut dyn Read) -> Option<String> {
    let mut input = Vec::new();
    stdin.take(LIMIT + 1).read_to_end(&mut input).ok()?;
    if u64::try_from(input.len()).ok()? > LIMIT {
        return None;
    }
    let role = settings.role.as_deref()?.to_str()?;
    if !Role::from_word(role).is_some_and(Role::reads_code) {
        return None;
    }
    let call = pre_tool_bash(&input)?;
    let root = call
        .cwd
        .ancestors()
        .find(|dir| fs::symlink_metadata(dir.join(".git")).is_ok())?;
    if !fs::metadata(root.join(INDEX)).ok()?.is_file() {
        return None;
    }
    let home = settings.home.as_deref()?;
    let search = reminder_due(&call.command, &call.cwd, root, home)?;
    Some(format!("{}\n", additional_context(&reminder(&search))))
}

fn input(stdin: &mut dyn Read) -> Result<Vec<u8>, String> {
    let mut input = Vec::new();
    stdin
        .take(LIMIT + 1)
        .read_to_end(&mut input)
        .map_err(|error| format!("the hook input is unreadable: {error}"))?;
    if u64::try_from(input.len()).is_ok_and(|length| length <= LIMIT) {
        Ok(input)
    } else {
        Err("the hook input is over 1 MiB".to_owned())
    }
}

fn heard(error: &ClientError) -> String {
    if error.class() == Class::Unavailable {
        "teamd did not answer".to_owned()
    } else {
        error.to_string()
    }
}

fn request(
    settings: &Settings,
    stdin: &mut dyn Read,
) -> Result<Option<(ConsultRecordRequest, Option<String>)>, String> {
    let bytes = input(stdin)?;
    let stop =
        subagent_stop(&bytes).map_err(|error| format!("the hook input is not JSON: {error}"))?;
    let Some(stop) = stop.filter(|stop| RECORDED.contains(&stop.agent_type.as_str())) else {
        return Ok(None);
    };
    let session = stop
        .session
        .or_else(|| settings.session.clone())
        .filter(|session| !session.is_empty())
        .ok_or("the hook input names no session and CLAUDE_CODE_SESSION_ID is not set")?;
    let mut request = ConsultRecordRequest {
        verdict: stop.last_message,
        agent: stop.agent_id,
        session,
        role: settings
            .role
            .as_deref()
            .and_then(|role| role.to_str())
            .map(str::to_owned),
        ..ConsultRecordRequest::default()
    };
    let mut unreadable = None;
    if let Some(path) = &stop.transcript {
        match agent_run(path, TRANSCRIPT_TIME) {
            Ok(run) => {
                request.tools = Some(run.tool_uses);
                request.prompts = u64::try_from(run.prompts.len()).ok();
                request.model = run.model;
                request.packet = run.prompts.into_iter().next();
                request.verdict = run.handback.or(request.verdict).or(run.last_reply);
            }
            Err(error) => {
                unreadable = Some(format!("the agent transcript is unreadable: {error}"));
            }
        }
    }
    request.task = request
        .packet
        .as_deref()
        .and_then(|packet| Packet::parse(packet).ok())
        .and_then(|packet| packet.task().map(ToString::to_string))
        .or_else(|| settings.task.clone());
    Ok(Some((request, unreadable)))
}

fn record<E: Into<Error>>(
    settings: &Settings,
    platform: impl FnOnce() -> Result<Box<dyn Platform>, E>,
    stdin: &mut dyn Read,
) -> Result<(), String> {
    let Some((request, unreadable)) = request(settings, stdin)? else {
        return Ok(());
    };
    let sent = || -> Result<(), String> {
        let platform = platform().map_err(|error| error.into().to_string())?;
        let home = platform.team_home().map_err(|error| error.to_string())?;
        let answer = Client::connect(&platform.runtime_dir(), &home)
            .and_then(|client| client.consult_record(&request))
            .map_err(|error| heard(&error))?;
        if answer.outcome == "recorded" {
            Ok(())
        } else {
            Err(answer.why.unwrap_or(answer.outcome))
        }
    };
    let sent = sent();
    unreadable.map_or(sent, Err)
}

pub(crate) fn consult_record<E: Into<Error>>(
    settings: &Settings,
    platform: impl FnOnce() -> Result<Box<dyn Platform>, E>,
    stdin: &mut dyn Read,
    stderr: &mut dyn Write,
) -> u8 {
    if let Err(why) = record(settings, platform, stdin) {
        let why = why.lines().next().unwrap_or_default();
        let _ignored = writeln!(stderr, "consult not recorded: {why}");
    }
    0
}
