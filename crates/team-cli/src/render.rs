use std::fs;
use std::path::{Path, PathBuf};

use harness_claude_code::config::mcp_servers;
use team_model::codegraph::{INDEX, LaunchFacts, LaunchRole, builtin_servers};
use team_model::error::{Error, HarnessReason};
use team_platform::Platform;

pub struct McpRequest {
    pub role: String,
    pub task: String,
    pub session: String,
    pub worktree: PathBuf,
    pub launcher: PathBuf,
}

pub fn mcp(platform: &dyn Platform, request: McpRequest) -> Result<String, Error> {
    let role: LaunchRole = request.role.parse()?;
    absolute("--worktree", &request.worktree)?;
    absolute("--launcher", &request.launcher)?;
    if !fs::metadata(&request.worktree).is_ok_and(|metadata| metadata.is_dir()) {
        return Err(Error::from(HarnessReason::WorktreeNotADirectory(
            request.worktree,
        )));
    }
    let facts = LaunchFacts {
        indexed: fs::metadata(request.worktree.join(INDEX))
            .is_ok_and(|metadata| metadata.is_file()),
        codegraph: platform.find_program("codegraph"),
        launcher: request.launcher,
        task: request.task,
        session: request.session,
        worktree: request.worktree,
    };
    Ok(format!("{}\n", mcp_servers(&builtin_servers(role, &facts))))
}

fn absolute(option: &str, path: &Path) -> Result<(), Error> {
    if path.is_absolute() {
        Ok(())
    } else {
        Err(Error::from(HarnessReason::PathNotAbsolute {
            option: option.to_owned(),
            path: path.to_path_buf(),
        }))
    }
}
