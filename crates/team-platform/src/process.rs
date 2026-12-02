use std::ffi::OsString;
use std::fs::{File, OpenOptions};
use std::io;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{self, Command, ExitStatus};
use std::thread;
use std::time::{Duration, Instant};

use team_model::error::{Error, FileAction, Reason};

use crate::files::unavailable;

const POLL: Duration = Duration::from_millis(10);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Stdio {
    Null,
    Inherit,
    File(PathBuf),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProcessSpec {
    pub program: PathBuf,
    pub args: Vec<OsString>,
    pub directory: Option<PathBuf>,
    pub environment: Vec<(OsString, OsString)>,
    pub stdin: Stdio,
    pub stdout: Stdio,
    pub stderr: Stdio,
}

impl ProcessSpec {
    #[must_use]
    pub fn new(program: impl Into<PathBuf>) -> Self {
        Self {
            program: program.into(),
            args: Vec::new(),
            directory: None,
            environment: Vec::new(),
            stdin: Stdio::Null,
            stdout: Stdio::Null,
            stderr: Stdio::Null,
        }
    }

    #[must_use]
    pub fn args<I, A>(mut self, args: I) -> Self
    where
        I: IntoIterator<Item = A>,
        A: Into<OsString>,
    {
        self.args.extend(args.into_iter().map(Into::into));
        self
    }

    pub fn paths(&self) -> impl Iterator<Item = &Path> {
        fn file(stdio: &Stdio) -> Option<&Path> {
            match stdio {
                Stdio::File(path) => Some(path.as_path()),
                Stdio::Null | Stdio::Inherit => None,
            }
        }
        self.directory
            .as_deref()
            .into_iter()
            .chain(file(&self.stdin))
            .chain(file(&self.stdout))
            .chain(file(&self.stderr))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Signal {
    Hangup,
    Interrupt,
    Terminate,
    Kill,
}

impl Signal {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Signal::Hangup => "HUP",
            Signal::Interrupt => "INT",
            Signal::Terminate => "TERM",
            Signal::Kill => "KILL",
        }
    }
}

#[derive(Debug)]
enum State {
    Running(process::Child),
    Exited(ExitStatus),
}

#[derive(Debug)]
pub struct Child {
    id: u32,
    group: Option<u32>,
    state: State,
}

impl Child {
    #[must_use]
    pub fn exited(id: u32, status: ExitStatus) -> Self {
        Self {
            id,
            group: None,
            state: State::Exited(status),
        }
    }

    #[must_use]
    pub fn id(&self) -> u32 {
        self.id
    }

    #[must_use]
    pub fn group(&self) -> Option<u32> {
        self.group
    }
}

fn stdio(stdio: &Stdio, action: FileAction) -> Result<process::Stdio, Error> {
    let opened = |path: &Path, file: io::Result<File>| {
        file.map(process::Stdio::from)
            .map_err(|error| unavailable(action, path, &error))
    };
    match stdio {
        Stdio::Null => Ok(process::Stdio::null()),
        Stdio::Inherit => Ok(process::Stdio::inherit()),
        Stdio::File(path) => match action {
            FileAction::Read => opened(path, File::open(path)),
            FileAction::Lock
            | FileAction::Append
            | FileAction::Replace
            | FileAction::CreateDirectory
            | FileAction::Listen
            | FileAction::Remove => opened(
                path,
                OpenOptions::new().append(true).create(true).open(path),
            ),
        },
    }
}

pub fn spawn(spec: &ProcessSpec) -> Result<Child, Error> {
    let mut command = Command::new(&spec.program);
    command
        .args(&spec.args)
        .envs(spec.environment.iter().map(|(name, value)| (name, value)))
        .stdin(stdio(&spec.stdin, FileAction::Read)?)
        .stdout(stdio(&spec.stdout, FileAction::Append)?)
        .stderr(stdio(&spec.stderr, FileAction::Append)?)
        .process_group(0);
    if let Some(directory) = &spec.directory {
        command.current_dir(directory);
    }
    let child = command.spawn().map_err(|error| {
        Error::unavailable(Reason::SpawnFailed {
            program: spec.program.clone(),
            cause: error.to_string(),
        })
    })?;
    Ok(Child {
        id: child.id(),
        group: Some(child.id()),
        state: State::Running(child),
    })
}

fn wait_failed(id: u32, error: &io::Error) -> Error {
    Error::unavailable(Reason::WaitFailed {
        pid: id,
        cause: error.to_string(),
    })
}

pub fn wait(child: &mut Child, timeout: Duration) -> Result<Option<ExitStatus>, Error> {
    let id = child.id;
    let running = match &mut child.state {
        State::Exited(status) => return Ok(Some(*status)),
        State::Running(running) => running,
    };
    let deadline = Instant::now() + timeout;
    loop {
        if let Some(status) = running
            .try_wait()
            .map_err(|error| wait_failed(id, &error))?
        {
            child.state = State::Exited(status);
            return Ok(Some(status));
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Ok(None);
        }
        thread::sleep(left.min(POLL));
    }
}

pub fn reap(child: Child) -> Result<ExitStatus, Error> {
    match child.state {
        State::Exited(status) => Ok(status),
        State::Running(mut running) => running
            .wait()
            .map_err(|error| wait_failed(child.id, &error)),
    }
}
