use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use team_model::error::{Error, Reason};
use team_platform::{Platform, ProcessSpec, Stdio};
use team_vcs::lineage::{self, Git, GitOutput};

use crate::login::Identity;

pub type SharedPlatform = Arc<dyn Platform + Send + Sync>;

pub fn bounded(
    platform: &dyn Platform,
    spec: ProcessSpec,
    command_text: &str,
    limit: Duration,
) -> Result<GitOutput, Error> {
    let child = platform.spawn(&ProcessSpec {
        stdin: Stdio::Null,
        stdout: Stdio::Capture,
        stderr: Stdio::Capture,
        ..spec
    })?;
    let finished = platform.finish(child, Some(limit))?;
    let Some(status) = finished.status else {
        return Err(Error::unavailable(Reason::CommandTimedOut {
            command: command_text.to_owned(),
            limit,
        }));
    };
    Ok(GitOutput {
        code: status.code(),
        stdout: finished.stdout,
        stderr: finished.stderr,
    })
}

#[derive(Clone)]
pub struct BoundedGit {
    pub git: PathBuf,
    pub identity: Identity,
    pub limit: Duration,
    pub platform: SharedPlatform,
}

impl fmt::Debug for BoundedGit {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("BoundedGit")
            .field("git", &self.git)
            .field("identity", &self.identity)
            .field("limit", &self.limit)
            .finish_non_exhaustive()
    }
}

impl Git for BoundedGit {
    fn git(&self, repo_dir: &Path, arguments: &[&str]) -> Result<GitOutput, Error> {
        let mut spec = ProcessSpec::new(&self.git)
            .args(["-C"])
            .args([repo_dir])
            .args(arguments);
        self.identity.apply(&mut spec);
        bounded(
            self.platform.as_ref(),
            spec,
            &lineage::command_text(repo_dir, arguments),
            self.limit,
        )
    }
}
