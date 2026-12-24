use std::path::PathBuf;

use harness_claude_code::config::mcp_servers;
use team_model::builtin_servers::{LaunchFacts, builtin_servers};
use team_model::error::{Error, HarnessReason};
use team_model::role::Role;

pub struct McpRequest {
    pub role: String,
    pub task: String,
    pub session: String,
    pub launcher: PathBuf,
}

pub fn mcp(request: McpRequest) -> Result<String, Error> {
    let role = Role::from_word(&request.role)
        .filter(|role| role.is_launched_in_a_task())
        .ok_or_else(|| Error::from(HarnessReason::UnknownLaunchRole(request.role.clone())))?;
    if !request.launcher.is_absolute() {
        return Err(Error::from(HarnessReason::PathNotAbsolute {
            option: "--launcher".to_owned(),
            path: request.launcher,
        }));
    }
    let facts = LaunchFacts {
        launcher: request.launcher,
        task: request.task,
        session: request.session,
    };
    Ok(format!("{}\n", mcp_servers(&builtin_servers(role, &facts))))
}
