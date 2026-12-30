use std::collections::{BTreeMap, HashMap};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError, RwLock};
use std::time::Duration;

use team_api::door::DoorWork;
use team_api::wire::{DoorJob, DoorJobKind, DoorJobResult, DoorResultAnswer};
use team_clock::{Clock, SystemClock};
use team_core::door::{ANSWER_GRACE, Delivery, Job, JobKind, Jobs};
use team_model::authority::Principal;
use team_model::error::{DoorReason, Error, PlatformReason, TeamdReason};
use team_model::ids::DoorKind;
use team_platform::Platform;
use team_platform::socket::Hangup;
use tokio::sync::{mpsc, oneshot};

const TOKEN_BYTES: usize = 32;
const JOB_ID_BYTES: usize = 16;

pub type JobSender = mpsc::UnboundedSender<DoorJob>;

pub struct Doors {
    state: Mutex<State>,
    tokens: RwLock<Vec<(DoorKind, Vec<u8>)>>,
    grace: Duration,
    cap: Option<Duration>,
}

#[derive(Default)]
struct State {
    jobs: Jobs,
    streams: BTreeMap<DoorKind, (u64, JobSender)>,
    waiters: HashMap<String, Waiter>,
}

struct Waiter {
    job: DoorJob,
    answered: oneshot::Sender<DoorJobResult>,
}

pub struct Connected {
    pub door: DoorKind,
    pub connection: u64,
    pub jobs: mpsc::UnboundedReceiver<DoorJob>,
}

pub struct Request {
    pub door: DoorKind,
    pub what: String,
    pub work: DoorWork,
    pub wait: Duration,
}

impl Default for Doors {
    fn default() -> Doors {
        Doors::new()
    }
}

impl Doors {
    #[must_use]
    pub fn new() -> Doors {
        Doors::with_limits(ANSWER_GRACE, None)
    }

    #[must_use]
    pub fn with_limits(grace: Duration, cap: Option<Duration>) -> Doors {
        Doors {
            state: Mutex::default(),
            tokens: RwLock::default(),
            grace,
            cap,
        }
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn reload(&self, platform: &dyn Platform) -> Vec<String> {
        let mut tokens = Vec::new();
        let mut problems = Vec::new();
        for door in DoorKind::ALL {
            let path = token_path(platform, *door);
            match platform.read(&path) {
                Ok(None) => {}
                Ok(Some(bytes)) => match String::from_utf8(bytes) {
                    Ok(text) => tokens.push((*door, text.trim().as_bytes().to_vec())),
                    Err(_) => {
                        problems.push(format!("{door}'s token at {} is not text", path.display()))
                    }
                },
                Err(error) => problems.push(format!("{door}'s token is unreadable: {error}")),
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
            .ok_or_else(|| Error::from(DoorReason::TokenNamesNoDoor))
    }

    pub fn connect(&self, door: DoorKind) -> Connected {
        let (sender, receiver) = mpsc::unbounded_channel();
        let mut state = self.state();
        let (connection, pending) = state.jobs.connect(door);
        for job in pending {
            if let Some(waiter) = state.waiters.get(&job.id) {
                let _closed = sender.send(waiter.job.clone());
            }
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
        self.run_for(request, None).await
    }

    pub async fn run_for(
        &self,
        mut request: Request,
        caller: Option<&Hangup>,
    ) -> Result<DoorJobResult, Error> {
        if let Some(cap) = self.cap {
            request.wait = request.wait.min(cap);
        }
        let fields = request.work.fields().map_err(|problem| {
            Error::from(TeamdReason::RuntimeFailed(format!(
                "{}'s door job does not serialize: {problem}",
                request.what
            )))
        })?;
        let id = job_id()?;
        let now = SystemClock.now();
        let deadline = format!("{:.3}", now.saturating_add(request.wait).unwrap_or(now));
        if caller.is_some_and(Hangup::hung_up) {
            return Err(Error::from(DoorReason::ConversationRefused(format!(
                "the caller hung up before {} was sent to the door, so it was not made",
                request.what
            ))));
        }
        let sent = DoorJob {
            id: id.clone(),
            work: request.work,
            deadline: deadline.clone(),
        };
        let job = Job {
            id: id.clone(),
            door: request.door,
            kind: job_kind(sent.kind()),
            what: request.what,
            fields,
            deadline,
            wait: request.wait,
        };
        let (answered, answer) = oneshot::channel();
        {
            let mut state = self.state();
            state.waiters.insert(
                id.clone(),
                Waiter {
                    job: sent.clone(),
                    answered,
                },
            );
            if let Some(connection) = state.jobs.queue(job)
                && let Some((current, sender)) = state.streams.get(&request.door)
                && *current == connection
            {
                let _closed = sender.send(sent);
            }
        }
        let waiting = Waiting { doors: self, id };
        let mut answer = answer;
        match tokio::time::timeout(request.wait, &mut answer).await {
            Ok(Ok(result)) => return Ok(result),
            Ok(Err(_)) => return Err(waiting.expire()),
            Err(_) => {}
        }
        let taken = matches!(
            self.state().jobs.delivery(&waiting.id),
            Some(Delivery::Sent { .. })
        );
        if taken && let Ok(Ok(result)) = tokio::time::timeout(self.grace, answer).await {
            return Ok(result);
        }
        Err(waiting.expire())
    }

    pub fn answer(
        &self,
        door: DoorKind,
        id: &str,
        result: DoorJobResult,
    ) -> Result<DoorResultAnswer, Error> {
        let mut state = self.state();
        state.jobs.answer(door, id)?;
        if let Some(waiter) = state.waiters.remove(id) {
            let _gone = waiter.answered.send(result);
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
        state
            .jobs
            .expire(&self.id)
            .unwrap_or_else(|| Error::from(DoorReason::JobLost(self.id.to_string())))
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

fn job_kind(kind: DoorJobKind) -> JobKind {
    match kind {
        DoorJobKind::ReadSource => JobKind::ReadSource,
        DoorJobKind::Post => JobKind::Post,
        DoorJobKind::Edit => JobKind::Edit,
        DoorJobKind::Retract => JobKind::Retract,
        DoorJobKind::ConversationOpen => JobKind::ConversationOpen,
        DoorJobKind::ConversationArchive => JobKind::ConversationArchive,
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

fn job_id() -> Result<String, Error> {
    let mut bytes = [0_u8; JOB_ID_BYTES];
    getrandom::fill(&mut bytes).map_err(|error| {
        Error::from(PlatformReason::RandomBytesUnavailable {
            what: "a door job's id".to_owned(),
            cause: error.to_string(),
        })
    })?;
    Ok(format!("job-{}", hex(&bytes)))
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
    platform.create_dir_all(&directory)?;
    platform.make_private(&directory)?;
    if !rotate && holds_a_token(platform, &path) {
        platform.make_private(&path)?;
        return Ok(false);
    }
    let mut bytes = [0_u8; TOKEN_BYTES];
    getrandom::fill(&mut bytes).map_err(|error| {
        Error::from(PlatformReason::RandomBytesUnavailable {
            what: format!("{door}'s token"),
            cause: error.to_string(),
        })
    })?;
    platform.replace_private(&path, format!("{}\n", hex(&bytes)).as_bytes())?;
    Ok(true)
}

fn holds_a_token(platform: &dyn Platform, path: &Path) -> bool {
    platform
        .read(path)
        .ok()
        .flatten()
        .and_then(|bytes| String::from_utf8(bytes).ok())
        .is_some_and(|kept| !kept.trim().is_empty())
}
