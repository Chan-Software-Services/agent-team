use std::ffi::OsString;
use std::fs::{File, OpenOptions};
use std::io::{self, Read};
use std::mem;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{self, Command, ExitStatus};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use team_model::error::{Error, FileAction, Reason};

use crate::Platform;
use crate::files::unavailable;

const POLL: Duration = Duration::from_millis(10);
const CHUNK: usize = 8192;
pub const AFTER_TERMINATE: Duration = Duration::from_secs(2);
const ANCESTRY_MAX: usize = 4096;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Stdio {
    Null,
    Inherit,
    File(PathBuf),
    Capture,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProcessSpec {
    pub program: PathBuf,
    pub args: Vec<OsString>,
    pub directory: Option<PathBuf>,
    pub environment: Vec<(OsString, OsString)>,
    pub unset_environment: Vec<OsString>,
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
            unset_environment: Vec::new(),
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
                Stdio::Null | Stdio::Inherit | Stdio::Capture => None,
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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Finished {
    pub status: Option<ExitStatus>,
    pub stdout: String,
    pub stderr: String,
}

type Buffer = Arc<Mutex<Vec<u8>>>;

#[derive(Debug)]
struct Drain {
    buffer: Buffer,
    reader: JoinHandle<()>,
}

impl Drain {
    fn start(mut source: impl Read + Send + 'static) -> Self {
        let buffer = Buffer::default();
        let filling = Arc::clone(&buffer);
        let reader = thread::spawn(move || {
            let mut chunk = [0_u8; CHUNK];
            loop {
                match source.read(&mut chunk) {
                    Ok(0) => break,
                    Ok(read) => filling
                        .lock()
                        .unwrap_or_else(PoisonError::into_inner)
                        .extend_from_slice(chunk.get(..read).unwrap_or_default()),
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                    Err(_) => break,
                }
            }
        });
        Self { buffer, reader }
    }

    fn collect(self, deadline: Instant) -> String {
        while !self.reader.is_finished() && Instant::now() < deadline {
            thread::sleep(POLL);
        }
        if self.reader.is_finished() {
            let _ended = self.reader.join();
        }
        let bytes = mem::take(&mut *self.buffer.lock().unwrap_or_else(PoisonError::into_inner));
        String::from_utf8_lossy(&bytes).into_owned()
    }
}

#[derive(Debug, Default)]
struct Captured {
    stdout: Option<Drain>,
    stderr: Option<Drain>,
}

impl Captured {
    fn collect(self) -> (String, String) {
        let deadline = Instant::now() + AFTER_TERMINATE;
        let text = |drain: Option<Drain>| {
            drain
                .map(|drain| drain.collect(deadline))
                .unwrap_or_default()
        };
        (text(self.stdout), text(self.stderr))
    }
}

#[derive(Debug)]
pub struct Child {
    id: u32,
    group: Option<u32>,
    state: State,
    captured: Captured,
}

impl Child {
    #[must_use]
    pub fn exited(id: u32, status: ExitStatus) -> Self {
        Self {
            id,
            group: None,
            state: State::Exited(status),
            captured: Captured::default(),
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
        Stdio::Capture => Ok(process::Stdio::piped()),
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
    if spec.stdin == Stdio::Capture {
        return Err(Error::unavailable(Reason::SpawnFailed {
            program: spec.program.clone(),
            cause: "its stdin cannot be captured".to_owned(),
        }));
    }
    let mut command = Command::new(&spec.program);
    for name in &spec.unset_environment {
        command.env_remove(name);
    }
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
    let mut child = command.spawn().map_err(|error| {
        Error::unavailable(Reason::SpawnFailed {
            program: spec.program.clone(),
            cause: error.to_string(),
        })
    })?;
    let captured = Captured {
        stdout: child.stdout.take().map(Drain::start),
        stderr: child.stderr.take().map(Drain::start),
    };
    Ok(Child {
        id: child.id(),
        group: Some(child.id()),
        state: State::Running(child),
        captured,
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

pub(crate) fn finish<P: Platform + ?Sized>(
    platform: &P,
    mut child: Child,
    limit: Option<Duration>,
) -> Result<Finished, Error> {
    let captured = mem::take(&mut child.captured);
    let status = match limit {
        None => Some(platform.reap(child)?),
        Some(limit) => {
            if platform.wait(&mut child, limit)?.is_some() {
                Some(platform.reap(child)?)
            } else {
                platform.signal(&child, Signal::Terminate)?;
                platform.wait(&mut child, AFTER_TERMINATE)?;
                platform.signal(&child, Signal::Kill)?;
                platform.reap(child)?;
                None
            }
        }
    };
    let (stdout, stderr) = captured.collect();
    Ok(Finished {
        status,
        stdout,
        stderr,
    })
}

/// The process `pid`, then its parent, its parent's parent and so on, to the
/// first process with no parent; a pid met twice ends the walk.
pub fn walk(
    pid: u32,
    mut parent_of: impl FnMut(u32) -> Result<Option<u32>, Error>,
) -> Result<Vec<u32>, Error> {
    let mut line = vec![pid];
    let mut at = pid;
    while line.len() < ANCESTRY_MAX {
        match parent_of(at)? {
            Some(parent) if parent != 0 && !line.contains(&parent) => {
                line.push(parent);
                at = parent;
            }
            Some(_) | None => break,
        }
    }
    Ok(line)
}

/// The parent pid in a `/proc/<pid>/stat` line: the second field after the
/// command's closing parenthesis, which the command itself may hold.
#[must_use]
pub fn parent_in_stat(stat: &str) -> Option<u32> {
    let (_, after) = stat.rsplit_once(')')?;
    after.split_whitespace().nth(1)?.parse().ok()
}

fn ancestry_unreadable(pid: u32, cause: &str) -> Error {
    Error::unavailable(Reason::PeerUnreadable(format!(
        "the parent of process {pid} does not read: {cause}"
    )))
}

/// The parent of process `pid` in the OS's process table.
#[cfg(target_os = "linux")]
pub fn parent_of(pid: u32) -> Result<Option<u32>, Error> {
    let path = format!("/proc/{pid}/stat");
    let stat = std::fs::read_to_string(&path)
        .map_err(|error| ancestry_unreadable(pid, &error.to_string()))?;
    parent_in_stat(&stat)
        .map(Some)
        .ok_or_else(|| ancestry_unreadable(pid, &format!("{path} holds no parent pid")))
}

/// The parent of process `pid` in the OS's process table.
#[cfg(target_os = "macos")]
pub fn parent_of(pid: u32) -> Result<Option<u32>, Error> {
    let output = Command::new("/bin/ps")
        .args(["-o", "ppid=", "-p", &pid.to_string()])
        .env("LC_ALL", "C")
        .output()
        .map_err(|error| ancestry_unreadable(pid, &error.to_string()))?;
    if !output.status.success() {
        return Err(ancestry_unreadable(pid, "ps lists no such process"));
    }
    String::from_utf8_lossy(&output.stdout)
        .trim()
        .parse()
        .map(Some)
        .map_err(|error| ancestry_unreadable(pid, &format!("ps printed no pid: {error}")))
}

/// No process table reader serves this OS.
#[cfg(not(any(target_os = "linux", target_os = "macos")))]
pub fn parent_of(pid: u32) -> Result<Option<u32>, Error> {
    Err(ancestry_unreadable(
        pid,
        "this OS has no process table reader",
    ))
}

/// The process `pid` and each of its parents, read from the OS's process table.
pub fn ancestry(pid: u32) -> Result<Vec<u32>, Error> {
    walk(pid, parent_of)
}
