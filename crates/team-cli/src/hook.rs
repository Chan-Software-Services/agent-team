use std::ffi::OsString;
use std::fs;
use std::io::{Read, Write};
use std::path::PathBuf;

use harness_claude_code::hook::{additional_context, pre_tool_bash};
use team_model::codegraph::{INDEX, reminder, reminder_due};

const LIMIT: u64 = 1 << 20;

const ROLES: [&str; 3] = ["planner", "builder", "reviewer"];

#[derive(Debug, Default)]
pub(crate) struct Settings {
    pub(crate) role: Option<OsString>,
    pub(crate) home: Option<PathBuf>,
}

impl Settings {
    pub(crate) fn from_process() -> Self {
        let named = |name: &str| std::env::var_os(name).filter(|value| !value.is_empty());
        Self {
            role: named("AGENT_TEAM_ROLE"),
            home: named("HOME").map(PathBuf::from),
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
    if !ROLES.contains(&role) {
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
