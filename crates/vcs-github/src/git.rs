use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use team_model::error::{Error, Reason};
use team_vcs::lineage::{self, Git, GitOutput};

use crate::login::Identity;

const POLL: Duration = Duration::from_millis(10);

fn drain(mut stream: impl Read + Send + 'static) -> JoinHandle<String> {
    thread::spawn(move || {
        let mut bytes = Vec::new();
        let _ = stream.read_to_end(&mut bytes);
        String::from_utf8_lossy(&bytes).into_owned()
    })
}

fn waited(
    child: &mut Child,
    program: &Path,
    limit: Duration,
) -> Result<Option<Option<i32>>, Error> {
    let deadline = Instant::now() + limit;
    loop {
        let status = child.try_wait().map_err(|cause| {
            Error::unavailable(Reason::WaitFailed {
                pid: child.id(),
                cause: format!("{}: {cause}", program.display()),
            })
        })?;
        if let Some(status) = status {
            return Ok(Some(status.code()));
        }
        if Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            return Ok(None);
        }
        thread::sleep(POLL);
    }
}

pub fn bounded(
    mut command: Command,
    command_text: &str,
    limit: Duration,
) -> Result<GitOutput, Error> {
    let program = PathBuf::from(command.get_program());
    let mut child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|cause| {
            Error::unavailable(Reason::SpawnFailed {
                program: program.clone(),
                cause: cause.to_string(),
            })
        })?;
    let stdout = child.stdout.take().map(drain);
    let stderr = child.stderr.take().map(drain);
    let Some(code) = waited(&mut child, &program, limit)? else {
        return Err(Error::unavailable(Reason::CommandTimedOut {
            command: command_text.to_owned(),
            limit,
        }));
    };
    let read = |handle: Option<JoinHandle<String>>| {
        handle
            .and_then(|handle| handle.join().ok())
            .unwrap_or_default()
    };
    Ok(GitOutput {
        code,
        stdout: read(stdout),
        stderr: read(stderr),
    })
}

#[derive(Debug, Clone)]
pub struct BoundedGit {
    pub git: PathBuf,
    pub identity: Identity,
    pub limit: Duration,
}

impl Git for BoundedGit {
    fn git(&self, repo_dir: &Path, arguments: &[&str]) -> Result<GitOutput, Error> {
        let mut command = Command::new(&self.git);
        command.arg("-C").arg(repo_dir).args(arguments);
        self.identity.apply(&mut command);
        bounded(
            command,
            &lineage::command_text(repo_dir, arguments),
            self.limit,
        )
    }
}
