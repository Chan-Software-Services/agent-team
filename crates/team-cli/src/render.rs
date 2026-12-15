use std::fs;
use std::path::{Path, PathBuf};

use harness_claude_code::config::mcp_servers;
use team_model::codegraph::{INDEX, LaunchFacts, builtin_servers, bundled_launcher};
use team_model::error::{Error, HarnessReason};
use team_model::role::Role;
use team_platform::{FileKind, Platform};

pub struct McpRequest {
    pub role: String,
    pub task: String,
    pub session: String,
    pub worktree: PathBuf,
    pub launcher: PathBuf,
}

pub fn mcp(platform: &dyn Platform, request: McpRequest) -> Result<String, Error> {
    let role = Role::from_word(&request.role)
        .filter(|role| role.is_launched_in_a_task())
        .ok_or_else(|| Error::from(HarnessReason::UnknownLaunchRole(request.role.clone())))?;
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
        codegraph: platform
            .find_program("codegraph")
            .map(|found| launcher_of(platform, found))
            .transpose()?,
        launcher: request.launcher,
        task: request.task,
        session: request.session,
        worktree: request.worktree,
    };
    Ok(format!("{}\n", mcp_servers(&builtin_servers(role, &facts))))
}

/// The program CodeGraph's server runs: the npm package's bundled launcher when `found` is the
/// package's `npm-shim.js` and the bundle for this machine is a file, else `found`.
fn launcher_of(platform: &dyn Platform, found: PathBuf) -> Result<PathBuf, Error> {
    let Some(real) = platform.real_path(&found)? else {
        return Ok(found);
    };
    let Some(bundled) = bundled_launcher(&real, std::env::consts::OS, std::env::consts::ARCH)
    else {
        return Ok(found);
    };
    let is_file = platform
        .file_state(&bundled)?
        .is_some_and(|state| state.kind == FileKind::File);
    Ok(if is_file { bundled } else { found })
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
