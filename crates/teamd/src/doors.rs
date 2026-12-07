use std::collections::{BTreeMap, HashMap};
use std::fmt::Write as _;
use std::fs::{self, DirBuilder, OpenOptions, Permissions};
use std::io::{self, Write as _};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError, RwLock};
use std::time::Duration;

use serde_json::{Map, Value};
use team_api::wire::{DoorJob, DoorJobKind, DoorJobResult, DoorResultAnswer};
use team_clock::{Clock, SystemClock};
use team_core::door::{Job, JobKind, Jobs};
use team_model::authority::Principal;
use team_model::error::{Error, FileAction, Reason};
use team_model::ids::DoorKind;
use team_platform::Platform;
use team_platform::files::unavailable;
use tokio::sync::{mpsc, oneshot};

const TOKEN_BYTES: usize = 32;
const DIRECTORY_MODE: u32 = 0o700;
const TOKEN_MODE: u32 = 0o600;

pub type JobSender = mpsc::UnboundedSender<DoorJob>;

pub struct Doors {
    state: Mutex<State>,
    tokens: RwLock<Vec<(DoorKind, Vec<u8>)>>,
    prefix: String,
    count: AtomicU64,
}

#[derive(Default)]
struct State {
    jobs: Jobs,
    streams: BTreeMap<DoorKind, (u64, JobSender)>,
    waiters: HashMap<String, oneshot::Sender<DoorJobResult>>,
}

pub struct Connected {
    pub door: DoorKind,
    pub connection: u64,
    pub jobs: mpsc::UnboundedReceiver<DoorJob>,
}

pub struct Request {
    pub door: DoorKind,
    pub kind: JobKind,
    pub what: String,
    pub fields: Map<String, Value>,
    pub wait: Duration,
}

impl Doors {
    pub fn new() -> Result<Doors, Error> {
        let mut bytes = [0_u8; 4];
        getrandom::fill(&mut bytes).map_err(|error| {
            Error::unavailable(Reason::RuntimeFailed(format!(
                "no random bytes for the door jobs' ids: {error}"
            )))
        })?;
        Ok(Doors {
            state: Mutex::new(State::default()),
            tokens: RwLock::new(Vec::new()),
            prefix: hex(&bytes),
            count: AtomicU64::new(0),
        })
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn reload(&self, platform: &dyn Platform) -> Vec<String> {
        let mut tokens = Vec::new();
        let mut problems = Vec::new();
        for door in DoorKind::ALL {
            let path = token_path(platform, *door);
            match fs::read_to_string(&path) {
                Ok(text) => tokens.push((*door, text.trim().as_bytes().to_vec())),
                Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                Err(error) => problems.push(format!(
                    "{door}'s token at {} could not be read: {error}",
                    path.display()
                )),
            }
        }
        *self.tokens.write().unwrap_or_else(PoisonError::into_inner) = tokens;
        problems
    }

    pub fn principal(&self, token: &str) -> Result<Principal, Error> {
        let tokens = self.tokens.read().unwrap_or_else(PoisonError::into_inner);
        let mut named = None;
        for (door, known) in tokens.iter() {
            if same(known, token.as_bytes()) {
                named = Some(*door);
            }
        }
        named
            .map(|kind| Principal::Door { kind })
            .ok_or_else(|| Error::refused(Reason::TokenNamesNoDoor))
    }

    pub fn connect(&self, door: DoorKind) -> Connected {
        let (sender, receiver) = mpsc::unbounded_channel();
        let mut state = self.state();
        let (connection, pending) = state.jobs.connect(door);
        for job in pending {
            let _closed = sender.send(wire(job));
        }
        state.streams.insert(door, (connection, sender));
        Connected {
            door,
            connection,
            jobs: receiver,
        }
    }

    #[must_use]
    pub fn connected(&self, door: DoorKind) -> bool {
        self.state().streams.contains_key(&door)
    }

    pub fn disconnect(&self, door: DoorKind, connection: u64) {
        let mut state = self.state();
        if state.jobs.disconnect(door, connection) {
            state.streams.remove(&door);
        }
    }

    pub async fn run(&self, request: Request) -> Result<DoorJobResult, Error> {
        let number = self.count.fetch_add(1, Ordering::Relaxed) + 1;
        let id = format!("job-{}-{number}", self.prefix);
        let now = SystemClock.now();
        let deadline = now.saturating_add(request.wait).unwrap_or(now);
        let job = Job {
            id: id.clone(),
            door: request.door,
            kind: request.kind,
            what: request.what,
            fields: request.fields,
            deadline: format!("{deadline:.0}"),
            wait: request.wait,
        };
        let (answered, answer) = oneshot::channel();
        {
            let mut state = self.state();
            state.waiters.insert(id.clone(), answered);
            let sent = wire(job.clone());
            if let Some(connection) = state.jobs.queue(job)
                && let Some((current, sender)) = state.streams.get(&request.door)
                && *current == connection
            {
                let _closed = sender.send(sent);
            }
        }
        let waiting = Waiting { doors: self, id };
        match tokio::time::timeout(request.wait, answer).await {
            Ok(Ok(result)) => Ok(result),
            Ok(Err(_)) | Err(_) => Err(waiting.expire()),
        }
    }

    pub fn answer(
        &self,
        door: Option<DoorKind>,
        id: &str,
        result: DoorJobResult,
    ) -> Result<DoorResultAnswer, Error> {
        let mut state = self.state();
        state.jobs.answer(door, id)?;
        if let Some(waiter) = state.waiters.remove(id) {
            let _gone = waiter.send(result);
        }
        Ok(DoorResultAnswer { id: id.to_owned() })
    }

    #[must_use]
    pub fn pending(&self) -> usize {
        self.state().jobs.pending().len()
    }
}

struct Waiting<'doors> {
    doors: &'doors Doors,
    id: String,
}

impl Waiting<'_> {
    fn expire(self) -> Error {
        let mut state = self.doors.state();
        state.waiters.remove(&self.id);
        state.jobs.expire(&self.id).unwrap_or_else(|| {
            Error::bug(Reason::RuntimeFailed(format!(
                "door job {} was neither answered nor pending",
                self.id
            )))
        })
    }
}

impl Drop for Waiting<'_> {
    fn drop(&mut self) {
        let mut state = self.doors.state();
        if state.waiters.remove(&self.id).is_some() {
            let _abandoned = state.jobs.expire(&self.id);
        }
    }
}

fn wire(job: Job) -> DoorJob {
    DoorJob {
        id: job.id,
        kind: wire_kind(job.kind),
        deadline: job.deadline,
        fields: job.fields,
    }
}

fn wire_kind(kind: JobKind) -> DoorJobKind {
    match kind {
        JobKind::ReadSource => DoorJobKind::ReadSource,
        JobKind::Post => DoorJobKind::Post,
        JobKind::Edit => DoorJobKind::Edit,
        JobKind::Retract => DoorJobKind::Retract,
        JobKind::ConversationOpen => DoorJobKind::ConversationOpen,
        JobKind::ConversationArchive => DoorJobKind::ConversationArchive,
    }
}

fn same(known: &[u8], given: &[u8]) -> bool {
    if known.is_empty() || known.len() != given.len() {
        return false;
    }
    known
        .iter()
        .zip(given)
        .fold(0_u8, |differ, (left, right)| differ | (left ^ right))
        == 0
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().fold(String::new(), |mut text, byte| {
        let _infallible = write!(text, "{byte:02x}");
        text
    })
}

#[must_use]
pub fn token_path(platform: &dyn Platform, door: DoorKind) -> PathBuf {
    platform
        .state_dir()
        .join("doors")
        .join(format!("{}.token", door.name()))
}

pub fn write_token(platform: &dyn Platform, door: DoorKind, rotate: bool) -> Result<bool, Error> {
    let path = token_path(platform, door);
    let directory = path
        .parent()
        .map_or_else(|| platform.state_dir(), Path::to_path_buf);
    DirBuilder::new()
        .recursive(true)
        .mode(DIRECTORY_MODE)
        .create(&directory)
        .map_err(|error| unavailable(FileAction::CreateDirectory, &directory, &error))?;
    fs::set_permissions(&directory, Permissions::from_mode(DIRECTORY_MODE))
        .map_err(|error| unavailable(FileAction::CreateDirectory, &directory, &error))?;
    if !rotate && fs::read_to_string(&path).is_ok_and(|kept| !kept.trim().is_empty()) {
        fs::set_permissions(&path, Permissions::from_mode(TOKEN_MODE))
            .map_err(|error| unavailable(FileAction::Replace, &path, &error))?;
        return Ok(false);
    }
    let mut bytes = [0_u8; TOKEN_BYTES];
    getrandom::fill(&mut bytes).map_err(|error| {
        Error::unavailable(Reason::RuntimeFailed(format!(
            "no random bytes for {door}'s token: {error}"
        )))
    })?;
    let fresh = directory.join(format!(".{}.token.{}", door.name(), std::process::id()));
    let written = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(TOKEN_MODE)
        .open(&fresh)
        .and_then(|mut file| {
            file.write_all(format!("{}\n", hex(&bytes)).as_bytes())?;
            file.sync_all()
        })
        .and_then(|()| fs::rename(&fresh, &path));
    if let Err(error) = written {
        let _left = fs::remove_file(&fresh);
        return Err(unavailable(FileAction::Replace, &path, &error));
    }
    Ok(true)
}
