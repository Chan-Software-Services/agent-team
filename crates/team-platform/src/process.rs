use std::ffi::OsString;
use std::fs::{File, OpenOptions};
use std::io::{self, Read};
use std::mem;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{self, Command, ExitStatus, Output};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use rustix::process::{Pid, kill_process_group};
use team_model::error::{Error, FileAction, PlatformReason};

use crate::Platform;
use crate::files::unavailable;

const POLL: Duration = Duration::from_millis(10);
const CHUNK: usize = 8192;
const STOP_SLICE: Duration = Duration::from_millis(100);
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

fn start_alone(command: &mut Command) -> io::Result<process::Child> {
    static STARTING: Mutex<()> = Mutex::new(());
    let _starting = STARTING.lock().unwrap_or_else(PoisonError::into_inner);
    command.spawn()
}

pub(crate) fn output_alone(command: &mut Command) -> io::Result<Output> {
    command
        .stdin(process::Stdio::null())
        .stdout(process::Stdio::piped())
        .stderr(process::Stdio::piped());
    start_alone(command)?.wait_with_output()
}

pub fn spawn(spec: &ProcessSpec) -> Result<Child, Error> {
    spawn_by(spec, None, Command::spawn)
}

pub fn spawn_alone(spec: &ProcessSpec) -> Result<Child, Error> {
    spawn_by(spec, None, start_alone)
}

pub(crate) fn spawn_alone_seeing(
    spec: &ProcessSpec,
    environment: &[(OsString, OsString)],
) -> Result<Child, Error> {
    spawn_by(spec, Some(environment), start_alone)
}

fn spawn_by(
    spec: &ProcessSpec,
    instead_of_this_processs: Option<&[(OsString, OsString)]>,
    start: impl FnOnce(&mut Command) -> io::Result<process::Child>,
) -> Result<Child, Error> {
    if spec.stdin == Stdio::Capture {
        return Err(Error::from(PlatformReason::SpawnFailed {
            program: spec.program.clone(),
            cause: "its stdin cannot be captured".to_owned(),
        }));
    }
    let mut command = Command::new(&spec.program);
    if let Some(environment) = instead_of_this_processs {
        command
            .env_clear()
            .envs(environment.iter().map(|(name, value)| (name, value)));
    }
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
    let mut child = start(&mut command).map_err(|error| {
        Error::from(PlatformReason::SpawnFailed {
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
    Error::from(PlatformReason::WaitFailed {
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

fn kill_itself(child: &mut Child) {
    if let Some(pid) = child
        .group
        .and_then(|group| i32::try_from(group).ok())
        .and_then(Pid::from_raw)
    {
        let _gone = kill_process_group(pid, rustix::process::Signal::KILL);
    }
    if let State::Running(running) = &mut child.state {
        let _gone = running.kill();
    }
}

fn left(first: Option<&Error>, pid: u32) -> Error {
    let unended = format!(
        "it did not end within {} s of KILL, so it is left",
        AFTER_TERMINATE.as_secs()
    );
    Error::from(PlatformReason::WaitFailed {
        pid,
        cause: first.map_or(unended.clone(), |first| format!("{first}; {unended}")),
    })
}

fn stopped<P: Platform + ?Sized>(platform: &P, mut child: Child, first: Error) -> Error {
    if platform.signal(&child, Signal::Kill).is_err() {
        kill_itself(&mut child);
    }
    match wait(&mut child, AFTER_TERMINATE) {
        Ok(Some(_)) => first,
        Ok(None) | Err(_) => left(Some(&first), child.id),
    }
}

fn ended<P: Platform + ?Sized>(
    platform: &P,
    mut child: Child,
    limit: Option<Duration>,
    stop: &AtomicBool,
) -> Result<Option<ExitStatus>, Error> {
    let deadline = limit.map(|limit| Instant::now() + limit);
    loop {
        let slice = deadline.map_or(STOP_SLICE, |deadline| {
            deadline
                .saturating_duration_since(Instant::now())
                .min(STOP_SLICE)
        });
        match platform.wait(&mut child, slice) {
            Ok(Some(_)) => return platform.reap(child).map(Some),
            Ok(None) => {}
            Err(error) => return Err(stopped(platform, child, error)),
        }
        if stop.load(Ordering::Acquire)
            || deadline.is_some_and(|deadline| Instant::now() >= deadline)
        {
            break;
        }
    }
    let terminated = platform
        .signal(&child, Signal::Terminate)
        .and_then(|()| platform.wait(&mut child, AFTER_TERMINATE));
    if let Err(error) = terminated {
        return Err(stopped(platform, child, error));
    }
    if let Err(error) = platform.signal(&child, Signal::Kill) {
        return Err(stopped(platform, child, error));
    }
    match platform.wait(&mut child, AFTER_TERMINATE) {
        Ok(Some(_)) => platform.reap(child).map(|_| None),
        Ok(None) => Err(left(None, child.id)),
        Err(error) => Err(stopped(platform, child, error)),
    }
}

pub(crate) fn finish_or_stop<P: Platform + ?Sized>(
    platform: &P,
    mut child: Child,
    limit: Option<Duration>,
    stop: &AtomicBool,
) -> Result<Finished, Error> {
    let captured = mem::take(&mut child.captured);
    let status = ended(platform, child, limit, stop)?;
    let (stdout, stderr) = captured.collect();
    Ok(Finished {
        status,
        stdout,
        stderr,
    })
}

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

pub fn ancestry_unreadable(pid: u32, cause: &str) -> Error {
    Error::from(PlatformReason::PeerUnreadable(format!(
        "the parent of process {pid} could not be read: {cause}"
    )))
}

pub fn start_unreadable(pid: u32, cause: &str) -> Error {
    Error::from(PlatformReason::PeerUnreadable(format!(
        "when process {pid} started could not be read: {cause}"
    )))
}

pub fn sockets_unreadable(pid: u32, cause: &str) -> Error {
    Error::from(PlatformReason::PeerUnreadable(format!(
        "the sockets process {pid} has bound could not be read: {cause}"
    )))
}

pub fn parent_listed_by(ps: &Path, pid: u32) -> Result<Option<u32>, Error> {
    let output = output_alone(
        Command::new(ps)
            .args(["-o", "ppid=", "-p", &pid.to_string()])
            .env("LC_ALL", "C"),
    )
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

pub fn start_listed_by(ps: &Path, pid: u32, limit: Duration) -> Result<Option<String>, Error> {
    let unread = |cause: String| start_unreadable(pid, &cause);
    let mut spec = ProcessSpec::new(ps).args(["-o", "stat=,lstart=", "-p", &pid.to_string()]);
    spec.environment = vec![("LC_ALL".into(), "C".into()), ("TZ".into(), "UTC0".into())];
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let mut child = spawn_alone(&spec).map_err(|error| unread(error.to_string()))?;
    let waited = wait(&mut child, limit);
    if !matches!(waited, Ok(Some(_))) {
        kill_itself(&mut child);
        let _ended = wait(&mut child, AFTER_TERMINATE);
    }
    let status = waited
        .map_err(|error| unread(error.to_string()))?
        .ok_or_else(|| unread(format!("ps did not end within {} s", limit.as_secs())))?;
    let (listed, _) = mem::take(&mut child.captured).collect();
    match listed.trim().split_once(char::is_whitespace) {
        Some((state, start)) if status.success() => {
            Ok((!state.starts_with('Z')).then(|| start.trim().to_owned()))
        }
        None if status.code() == Some(1) && listed.trim().is_empty() => Ok(None),
        _ => Err(start_unreadable(pid, "ps did not list its state and start")),
    }
}
