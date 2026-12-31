use std::collections::{HashMap, HashSet};
use std::convert::Infallible;
use std::path::PathBuf;
use std::pin::pin;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use http_body_util::{BodyExt, Either, Full, Limited};
use hyper::body::{Bytes, Incoming};
use hyper::header::{AUTHORIZATION, CACHE_CONTROL, CONTENT_TYPE, HeaderValue};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper::{Request as HttpRequest, Response, StatusCode};
use hyper_util::rt::TokioIo;
use serde::Serialize;
use serde::de::DeserializeOwned;
use team_api::verbs::{Method, Target};
use team_api::wire::DoorJobResult;
use team_api::wire::{
    API_VERSION, AppendAnswer, AppendRequest, CallLimit, EffectsStatus, ErrorEnvelope, Fenced,
    Hello, LeaseAnchor, LeaseAnswer, LeaseOutcome, LeaseTakeRequest, LedgerStatus, NamedSession,
    OweListAnswer, ReplayStatus, ReportShowAnswer, Running, ScheduleStatus, SessionRow,
    SessionsAnswer, Status, Unextended, http_status,
};
use team_clock::Clock;
use team_core::conversations::TaskConversations;
use team_core::effects::Claim;
use team_core::held::Held;
use team_core::items::notices::Notices;
use team_core::items::todos::Todos;
use team_core::ledger;
use team_core::notice::Owed;
use team_core::reports::recorded::Recorded;
use team_core::sessions::{self, Listed, NamedView, Need, Poll, View};
use team_core::settings::Settings;
use team_core::words::Words;
use team_core::writer::{self, Answer, Batch, Batched, Mark, Request, THIS_MACHINE, Writer};
use team_harness::harness::Harness;
use team_harness::listing::{RunningCall, StallLimit};
use team_model::authority::{Principal, Verb, authorize};
use team_model::effect::Effects;
use team_model::error::{DoorReason, Error, GuardReason, ReportReason, TeamdReason};
use team_model::event::compact;
use team_model::ids::TaskId;
use team_model::session::Sessions;
use team_platform::socket::Hangup;
use team_platform::{Platform, UnixStream};
use team_vcs::vcs::Vcs;
use tokio::sync::{mpsc, oneshot, watch};
use tokio::time::Instant;

use crate::acting::Acting;
use crate::asks;
use crate::day;
use crate::doors::Doors;
use crate::lease::{self, LeaseService};
use crate::post_sender;
use crate::posts;
use crate::reports;
use crate::stream::{self, EventBody};
use crate::uptake;
use crate::uptime;
use crate::words::{self, Recheck, Rechecks};
use crate::zone;
use crate::{
    consults, findings, inbox, inbox_post, memory, notices, owes, preferences, queue, queue_verbs,
};

const BODY_LIMIT: usize = 1024 * 1024;
const JSON: &str = "application/json";
const EVENT_STREAM: &str = "text/event-stream";

pub type SharedPlatform = Arc<dyn Platform + Send + Sync>;

pub type OwedRead = (Owed, Effects, Vec<Claim>);

#[derive(Debug)]
pub enum Job {
    Append(
        Request,
        Option<Arc<Hangup>>,
        oneshot::Sender<Result<Answer, Error>>,
    ),
    AppendAll(Batch, oneshot::Sender<Result<Batched, Error>>),
    Recorded {
        id: String,
        reply: oneshot::Sender<Result<Option<Found>, Error>>,
    },
    Owed(oneshot::Sender<Result<OwedRead, Error>>),
    Conversations {
        task: String,
        reply: oneshot::Sender<Result<Option<TaskConversations>, Error>>,
    },
    Todos(oneshot::Sender<Result<Todos, Error>>),
    Settings(oneshot::Sender<Result<Settings, Error>>),
    Inbox(
        inbox::Planning,
        oneshot::Sender<Result<inbox::Planned, Error>>,
    ),
    Owes(owes::Change, oneshot::Sender<Result<owes::Changed, Error>>),
    OweList(oneshot::Sender<Result<OweListAnswer, Error>>),
    Queue(queue::Reading, oneshot::Sender<Result<queue::Seen, Error>>),
    Memory(
        memory::Change,
        oneshot::Sender<Result<memory::Changed, Error>>,
    ),
    Preference(
        preferences::Change,
        oneshot::Sender<Result<preferences::Changed, Error>>,
    ),
    Findings(
        findings::Change,
        oneshot::Sender<Result<findings::Changed, Error>>,
    ),
    Consults(
        consults::Change,
        oneshot::Sender<Result<consults::Changed, Error>>,
    ),
    QueueChange(
        queue_verbs::Change,
        oneshot::Sender<Result<queue_verbs::Changed, Error>>,
    ),
    Stop,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    pub recorded: Recorded,
    pub name: Option<String>,
}

#[derive(Debug, Clone)]
pub struct Snapshot {
    pub lines: u64,
    pub chain_head: Option<String>,
    pub replay: ReplayStatus,
    pub standing: u64,
    pub unextended: bool,
    pub sessions: Arc<Sessions>,
    pub effects: Arc<Effects>,
    pub kinds: HashMap<String, u64>,
    pub notices: Arc<Notices>,
    pub words: Arc<Words>,
    pub over: HashSet<String>,
}

impl Snapshot {
    #[must_use]
    pub fn of(writer: &Writer) -> Snapshot {
        let replay = writer.replay();
        Snapshot {
            lines: replay.report.total,
            chain_head: replay.chain_head().map(str::to_owned),
            replay: ReplayStatus {
                total: replay.report.total,
                bad: replay.report.bad_lines(),
                breaks: replay.report.breaks.len() as u64,
                unreadable: replay.report.unreadable.len() as u64,
                versions: replay.report.versions.clone(),
            },
            standing: replay.effects.interrupted().len() as u64,
            unextended: writer.unextended().is_some(),
            sessions: Arc::clone(&replay.sessions),
            effects: Arc::clone(&replay.effects),
            kinds: replay.inbox.seen().clone(),
            notices: Arc::clone(&replay.notices),
            words: Arc::clone(&replay.words),
            over: replay.over(),
        }
    }
}

pub struct Publisher {
    published: watch::Sender<Arc<Snapshot>>,
    mark: Mark,
}

impl Publisher {
    #[must_use]
    pub fn new(writer: &Writer) -> (Publisher, watch::Receiver<Arc<Snapshot>>) {
        let (published, snapshot) = watch::channel(Arc::new(Snapshot::of(writer)));
        let publisher = Publisher {
            published,
            mark: writer.mark(),
        };
        (publisher, snapshot)
    }

    pub fn publish(&mut self, writer: &Writer) {
        self.mark = writer.mark();
        self.published.send_replace(Arc::new(Snapshot::of(writer)));
    }

    pub fn moved(&mut self, writer: &Writer) -> bool {
        if writer.mark() == self.mark {
            return false;
        }
        self.publish(writer);
        true
    }
}

pub struct Identity {
    pub team_home: PathBuf,
    pub started_at: String,
    pub uid: u32,
    pub user: String,
}

pub struct Shared {
    pub platform: SharedPlatform,
    pub held: Arc<Held>,
    pub identity: Identity,
    pub jobs: mpsc::Sender<Job>,
    pub snapshot: watch::Receiver<Arc<Snapshot>>,
    pub schedule: watch::Receiver<ScheduleStatus>,
    pub beating: watch::Receiver<Option<u32>>,
    pub activity: Activity,
    pub lease: LeaseService,
    pub observe: Observe,
    pub poll: Arc<tokio::sync::Mutex<Poll>>,
    pub code: PathBuf,
    pub intake: reports::Intake,
    pub vcs: VcsFactory,
    pub harness: HarnessFactory,
    pub doors: Doors,
    pub staging: PathBuf,
    pub keep_alive: Duration,
    pub settle_wait: Duration,
    pub rechecks: Rechecks,
    pub inbox: inbox::Keeper,
    pub interrupted: notices::Interrupted,
    pub acting: Acting,
    pub openings: tokio::sync::Mutex<()>,
    pub clock: SharedClock,
}

impl Shared {
    pub(crate) async fn read_held<T: Send + 'static>(
        &self,
        read: impl FnOnce(&Held, &dyn Platform) -> Result<T, Error> + Send + 'static,
    ) -> Result<T, Error> {
        let held = Arc::clone(&self.held);
        let platform = Arc::clone(&self.platform);
        tokio::task::spawn_blocking(move || read(&held, platform.as_ref()))
            .await
            .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))
    }
}

pub type SharedClock = Arc<dyn Clock + Send + Sync>;

pub type Observe = Arc<dyn Fn() -> Result<Vec<Listed>, Error> + Send + Sync>;

pub type VcsFactory = Arc<dyn Fn() -> Result<Box<dyn Vcs>, Error> + Send + Sync>;

pub type HarnessFactory = Arc<dyn Fn() -> Result<Box<dyn Harness>, Error> + Send + Sync>;

pub struct Activity {
    state: Mutex<(usize, Instant)>,
}

impl Activity {
    pub fn new(now: Instant) -> Activity {
        Activity {
            state: Mutex::new((0, now)),
        }
    }

    pub fn idle_at(&self, idle: Duration) -> Instant {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if state.0 == 0 {
            state.1 + idle
        } else {
            Instant::now() + idle
        }
    }

    pub fn idle_for(&self, idle: Duration) -> bool {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.0 == 0 && state.1 + idle <= Instant::now()
    }

    fn enter(&self) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.0 += 1;
        state.1 = Instant::now();
    }

    fn leave(&self) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.0 = state.0.saturating_sub(1);
        state.1 = Instant::now();
    }

    fn busy(&self) -> Busy<'_> {
        self.enter();
        Busy { activity: self }
    }
}

pub struct Hold {
    shared: Arc<Shared>,
}

impl Hold {
    #[must_use]
    pub fn of(shared: &Arc<Shared>) -> Hold {
        shared.activity.enter();
        Hold {
            shared: Arc::clone(shared),
        }
    }
}

impl Drop for Hold {
    fn drop(&mut self) {
        self.shared.activity.leave();
    }
}

struct Busy<'activity> {
    activity: &'activity Activity,
}

impl Drop for Busy<'_> {
    fn drop(&mut self) {
        self.activity.leave();
    }
}

pub fn resolve(peer_uid: u32, own_uid: u32, user: &str) -> Result<Principal, Error> {
    if peer_uid == own_uid {
        Ok(Principal::DanielAtCommandLine)
    } else {
        Err(Error::from(TeamdReason::PeerNotTeamdUser(user.to_owned())))
    }
}

pub fn principal(
    shared: &Shared,
    authorization: Option<&HeaderValue>,
    peer: Result<Principal, Error>,
) -> Result<Principal, Error> {
    let Some(authorization) = authorization else {
        return peer;
    };
    authorization
        .to_str()
        .ok()
        .and_then(|value| value.strip_prefix("Bearer "))
        .ok_or_else(|| Error::from(DoorReason::TokenNamesNoDoor))
        .and_then(|token| shared.doors.principal(token.trim()))
}

pub fn target(principal: &Principal, method: &str, path: &str) -> Result<Target, Error> {
    let target = Method::from_wire(method)
        .and_then(|parsed| Target::parse(parsed, path))
        .ok_or_else(|| no_such_route(method, path))?;
    authorize(principal, target.verb())?;
    Ok(target)
}

fn no_such_route(method: &str, path: &str) -> Error {
    Error::from(TeamdReason::NoSuchRoute {
        method: method.to_owned(),
        path: path.to_owned(),
    })
}

pub async fn connection(
    shared: Arc<Shared>,
    stream: UnixStream,
    mut stopping: watch::Receiver<bool>,
) {
    let peer = shared.platform.peer(&stream);
    let pid = peer.as_ref().ok().and_then(|peer| peer.pid);
    let principal =
        peer.and_then(|peer| resolve(peer.uid, shared.identity.uid, &shared.identity.user));
    if let Err(error) = &principal {
        tracing::info!("a peer was refused: {error}");
    }
    let hangup = Hangup::of(&stream)
        .inspect_err(|error| tracing::warn!("a caller's hang-up cannot be watched: {error}"))
        .ok()
        .map(Arc::new);
    let streams = stopping.clone();
    let service = service_fn(move |request| {
        let shared = Arc::clone(&shared);
        let principal = principal.clone();
        let hangup = hangup.clone();
        let stopping = streams.clone();
        async move {
            let _busy = shared.activity.busy();
            let caller = Caller {
                principal,
                pid,
                hangup,
                stopping,
            };
            Ok::<_, Infallible>(respond(answer(&shared, caller, request).await))
        }
    });
    let connection = http1::Builder::new().serve_connection(TokioIo::new(stream), service);
    let mut connection = pin!(connection);
    let stopped = async move {
        let _stopped = stopping.wait_for(|stop| *stop).await;
    };
    let ended = tokio::select! {
        ended = connection.as_mut() => ended,
        () = stopped => {
            connection.as_mut().graceful_shutdown();
            connection.await
        }
    };
    if let Err(error) = ended {
        tracing::info!("a connection ended with an error: {error}");
    }
}

struct Caller {
    principal: Result<Principal, Error>,
    pid: Option<u32>,
    hangup: Option<Arc<Hangup>>,
    stopping: watch::Receiver<bool>,
}

pub enum Reply {
    Json(Bytes),
    Stream(EventBody),
}

async fn answer(
    shared: &Arc<Shared>,
    caller: Caller,
    request: HttpRequest<Incoming>,
) -> Result<Reply, Error> {
    let principal = principal(
        shared,
        request.headers().get(AUTHORIZATION),
        caller.principal,
    )?;
    let target = target(&principal, request.method().as_str(), request.uri().path())?;
    let sender = sender(shared, caller.pid, &principal, target.verb()).await?;
    match target {
        Target::Of(Verb::Events) => {
            let after = stream::after(request.uri().query())?;
            stream::open(shared, &principal, after, caller.stopping).map(Reply::Stream)
        }
        Target::DoorResult { id } => match principal {
            Principal::Door { kind } => {
                let result: DoorJobResult = read(request.into_body()).await?;
                json(&shared.doors.answer(kind, &id, result)?)
            }
            Principal::DanielAtCommandLine
            | Principal::DanielThroughDoor
            | Principal::Engine
            | Principal::Session { .. } => Err(Error::from(GuardReason::VerbNotGranted {
                principal,
                verb: Verb::DoorResult,
            })),
        },
        Target::Of(Verb::ReportShow | Verb::DoorResult) => Err(no_such_route(
            request.method().as_str(),
            request.uri().path(),
        )),
        Target::Of(Verb::Hello) => json(&hello(shared)),
        Target::Of(Verb::Status) => json(&status(shared)?),
        Target::Of(Verb::Append) => {
            json(&append(shared, caller.hangup, request.into_body()).await?)
        }
        Target::Of(Verb::Sessions) => json(&sessions_of(shared).await?),
        Target::ReportShow { task, id } => json(&report_show(shared, &task, &id).await?),
        Target::Of(Verb::Uptake) => {
            json(&uptake::answer(shared, read(request.into_body()).await?).await?)
        }
        Target::Of(Verb::Report) => {
            let report = read(request.into_body()).await?;
            json(&reports::take(shared, caller.pid, report).await?)
        }
        Target::Of(Verb::LeaseStatus) => {
            json(&detached(shared, |shared| async move { shared.lease.status().await }).await?)
        }
        Target::Of(Verb::LeaseCheck) => {
            json(&detached(shared, |shared| async move { shared.lease.check().await }).await?)
        }
        Target::Of(Verb::LeaseTake) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| take(shared, request)).await?)
        }
        Target::Of(Verb::LeaseRenew) => {
            json(&detached(shared, |shared| async move { shared.lease.renew().await }).await?)
        }
        Target::Of(Verb::LeaseRelease) => {
            let request = read(request.into_body()).await?;
            json(
                &detached(shared, |shared| async move {
                    shared.lease.release(request).await
                })
                .await?,
            )
        }
        Target::Of(Verb::LeaseAnchor) => {
            let request = read(request.into_body()).await?;
            json(
                &detached(shared, |shared| async move {
                    shared.lease.anchor(request).await
                })
                .await?,
            )
        }
        Target::Of(Verb::Post) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| posts::post(shared, sender, request)).await?)
        }
        Target::Of(Verb::ConversationOpen) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| posts::open(shared, request, caller.hangup)).await?)
        }
        Target::Of(Verb::ConversationArchive) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| posts::archive(shared, request)).await?)
        }
        Target::Of(Verb::Ask) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| asks::ask(shared, request)).await?)
        }
        Target::Of(Verb::AnswerAsk) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| asks::answer(shared, request)).await?)
        }
        Target::Of(Verb::ReadWord) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| words::read(shared, request)).await?)
        }
        Target::Of(Verb::LogWord) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| words::log(shared, request)).await?)
        }
        Target::Of(Verb::ListInbox) => json(&detached(shared, inbox::list).await?),
        Target::Of(Verb::PreferenceList) => json(&detached(shared, preferences::list).await?),
        Target::Of(Verb::PreferencePropose) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| preferences::propose(shared, request)).await?)
        }
        Target::Of(Verb::PreferenceSettle) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| preferences::settle(shared, request)).await?)
        }
        Target::Of(Verb::AdoptInbox) => json(&detached(shared, inbox::adopt).await?),
        Target::Of(Verb::PostInbox) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| inbox_post::post(shared, request)).await?)
        }
        Target::Of(Verb::OweAdd) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| owes::add(shared, request)).await?)
        }
        Target::Of(Verb::OweDone) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| owes::done(shared, request)).await?)
        }
        Target::Of(Verb::OweRenew) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| owes::renew(shared, request)).await?)
        }
        Target::Of(Verb::OweList) => json(&detached(shared, owes::list).await?),
        Target::Of(Verb::NoticeJudge) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| notices::judge(shared, request)).await?)
        }
        Target::Of(Verb::NoticeList) => json(&detached(shared, notices::list).await?),
        Target::Of(Verb::UptimeStatus) => json(&detached(shared, uptime::status_of).await?),
        Target::Of(Verb::UptimeRun) => json(&detached(shared, uptime::run).await?),
        Target::Of(Verb::Queue) => json(&detached(shared, queue::list).await?),
        Target::Of(Verb::QueuePropose) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| queue_verbs::propose(shared, request)).await?)
        }
        Target::Of(Verb::QueueAmend) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| queue_verbs::amend(shared, request)).await?)
        }
        Target::Of(Verb::QueueReady) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| queue_verbs::ready(shared, request)).await?)
        }
        Target::Of(Verb::QueueApprove) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| queue_verbs::approve(shared, request)).await?)
        }
        Target::Of(Verb::QueueDrop) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| queue_verbs::drop(shared, request)).await?)
        }
        Target::Of(Verb::QueueTake) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| queue_verbs::take(shared, request)).await?)
        }
        Target::Of(Verb::QueueSet) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| queue_verbs::set(shared, request)).await?)
        }
        Target::Of(Verb::QueueTidy) => json(&detached(shared, queue_verbs::tidy).await?),
        Target::Of(Verb::QueueImport) => json(&detached(shared, queue_verbs::import).await?),
        Target::Of(Verb::FindingsRecord) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| findings::record(shared, request)).await?)
        }
        Target::Of(Verb::FindingsTriage) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| findings::triage(shared, request)).await?)
        }
        Target::Of(Verb::FindingsList) => json(&detached(shared, findings::list).await?),
        Target::Of(Verb::FindingsLook) => {
            let query =
                team_api::wire::FindingsLookQuery::parse(request.uri().query()).map_err(|why| {
                    Error::from(team_model::error::ItemReason::FindingsRefused(
                        why.to_string(),
                    ))
                })?;
            json(&detached(shared, |shared| findings::look(shared, query)).await?)
        }
        Target::Of(Verb::FindingsApply) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| findings::apply(shared, request)).await?)
        }
        Target::Of(Verb::FindingsNumbers) => {
            let query = team_api::wire::FindingsNumbersQuery::parse(request.uri().query())
                .map_err(|why| Error::from(team_model::error::ItemReason::FindingsRefused(why)))?;
            json(&detached(shared, |shared| findings::numbers(shared, query)).await?)
        }
        Target::Of(Verb::ConsultRecord) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| consults::record(shared, request)).await?)
        }
        Target::Of(Verb::ConsultCheck) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| consults::check(shared, request)).await?)
        }
        Target::Of(Verb::ConsultList) => {
            let query = team_api::wire::ConsultListQuery::parse(request.uri().query())
                .map_err(|why| Error::from(team_model::error::ItemReason::ConsultsRefused(why)))?;
            json(&detached(shared, |shared| consults::list(shared, query)).await?)
        }
        Target::Of(Verb::MemoryCollect) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| memory::collect(shared, request)).await?)
        }
        Target::Of(Verb::ZoneSet) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| zone::set(shared, caller.pid, request)).await?)
        }
        Target::Of(Verb::DayList) => {
            json(&detached(shared, |shared| day::list(shared, caller.pid)).await?)
        }
        Target::Of(Verb::DayAdd) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| day::add(shared, caller.pid, request)).await?)
        }
        Target::Of(Verb::DayDone) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| day::done(shared, caller.pid, request)).await?)
        }
        Target::Of(Verb::DayKeep) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| day::keep(shared, caller.pid, request)).await?)
        }
        Target::Of(Verb::DayDrop) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| day::drop(shared, caller.pid, request)).await?)
        }
        Target::Of(Verb::DayDate) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| day::date(shared, caller.pid, request)).await?)
        }
        Target::Of(Verb::MemoryList) => json(&detached(shared, memory::list).await?),
        Target::Of(Verb::MemoryDue) => {
            let query = team_api::wire::MemoryDueQuery::parse(request.uri().query())
                .map_err(|why| Error::from(team_model::error::ItemReason::MemoryRefused(why)))?;
            json(&detached(shared, |shared| memory::due(shared, query)).await?)
        }
        Target::Of(Verb::MemoryApprove) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| memory::approve(shared, request)).await?)
        }
        Target::Of(Verb::MemoryDrop) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| memory::drop(shared, request)).await?)
        }
        Target::Of(Verb::MemoryRegroup) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| memory::regroup(shared, request)).await?)
        }
        Target::Of(Verb::MemoryRevise) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| memory::revise(shared, request)).await?)
        }
        Target::Of(Verb::MemoryTicket) => {
            let request = read(request.into_body()).await?;
            json(&detached(shared, |shared| memory::ticket(shared, request)).await?)
        }
    }
}

async fn sender(
    shared: &Shared,
    pid: Option<u32>,
    principal: &Principal,
    verb: Verb,
) -> Result<Principal, Error> {
    let (Principal::DanielAtCommandLine, Some(does)) = (principal, verb.sender()) else {
        return Ok(principal.clone());
    };
    let sender = if verb == Verb::NoticeJudge {
        post_sender::judge(shared, pid).await?
    } else {
        post_sender::sender(shared, pid).await?
    };
    if let Err(refused) = authorize(&sender, verb) {
        asks::worker_refusal(&sender, does)?;
        return Err(refused);
    }
    Ok(sender)
}

async fn detached<T, F, Fut>(shared: &Arc<Shared>, work: F) -> Result<T, Error>
where
    T: Send + 'static,
    F: FnOnce(Arc<Shared>) -> Fut,
    Fut: Future<Output = Result<T, Error>> + Send + 'static,
{
    let mut handler = tokio::spawn(work(Arc::clone(shared)));
    tokio::select! {
        joined = &mut handler => {
            joined.unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))
        }
        () = shared.acting.cut_off() => {
            handler.abort();
            Err(Error::from(TeamdReason::TeamdNotRunning(
                shared.identity.team_home.clone(),
            )))
        }
    }
}

fn hello(shared: &Shared) -> Hello {
    Hello {
        api: API_VERSION,
        team_home: shared.identity.team_home.clone(),
        machine: shared
            .platform
            .machine()
            .unwrap_or_else(|_| THIS_MACHINE.to_owned()),
        pid: std::process::id(),
        started_at: shared.identity.started_at.clone(),
        version: env!("CARGO_PKG_VERSION").to_owned(),
    }
}

fn status(shared: &Shared) -> Result<Status, Error> {
    let snapshot = Arc::clone(&shared.snapshot.borrow());
    let fenced = writer::fenced(shared.platform.as_ref())?;
    let unextended = if snapshot.unextended {
        writer::unextended(shared.platform.as_ref(), &shared.held)?
    } else {
        None
    };
    Ok(Status {
        serving: true,
        fenced: fenced.map(|fence| Fenced { since: fence.since }),
        ledger: LedgerStatus {
            lines: snapshot.lines,
            chain_head: snapshot.chain_head.clone(),
        },
        replay: snapshot.replay.clone(),
        effects: EffectsStatus {
            standing: snapshot.standing,
        },
        schedule: shared.schedule.borrow().clone(),
        started_at: shared.identity.started_at.clone(),
        unextended: unextended.map(|held| Unextended {
            anchor: wire_anchor(&held.anchor),
            ledger: wire_anchor(&held.ledger),
        }),
    })
}

async fn sessions_of(shared: &Shared) -> Result<SessionsAnswer, Error> {
    let listed = polled(&shared.poll, &shared.observe, std::time::Instant::now()).await?;
    let snapshot = Arc::clone(&shared.snapshot.borrow());
    Ok(sessions_answer(sessions::view(
        snapshot.sessions.standing(),
        &listed,
    )))
}

pub async fn recorded(shared: &Shared, id: &str) -> Result<Option<Found>, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::Recorded {
            id: id.to_owned(),
            reply,
        })
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

async fn report_show(shared: &Shared, task: &TaskId, id: &str) -> Result<ReportShowAnswer, Error> {
    let found = recorded(shared, id)
        .await?
        .filter(|found| found.recorded.task == task.as_str());
    let Some(Found { recorded, name }) = found else {
        return Err(Error::from(ReportReason::NoSuchReport {
            task: task.to_string(),
            id: id.to_owned(),
        }));
    };
    let verdict = recorded.verdict();
    Ok(ReportShowAnswer {
        id: recorded.id,
        task: recorded.task,
        kind: recorded.kind,
        session: recorded.session,
        name,
        at: recorded.at,
        events: recorded.events,
        pending: verdict.pending,
        target: recorded.target,
        next: verdict.next,
    })
}

pub async fn polled(
    poll: &Arc<tokio::sync::Mutex<Poll>>,
    observe: &Observe,
    asked: std::time::Instant,
) -> Result<Vec<Listed>, Error> {
    read_list(poll, observe, asked, Need::Recent).await
}

pub async fn refreshed(
    poll: &Arc<tokio::sync::Mutex<Poll>>,
    observe: &Observe,
    asked: std::time::Instant,
) -> Result<Vec<Listed>, Error> {
    read_list(poll, observe, asked, Need::Fresh).await
}

async fn read_list(
    poll: &Arc<tokio::sync::Mutex<Poll>>,
    observe: &Observe,
    asked: std::time::Instant,
    need: Need,
) -> Result<Vec<Listed>, Error> {
    let mut poll = Arc::clone(poll).lock_owned().await;
    if let Some(listed) = poll.serving(asked, need) {
        return listed.clone();
    }
    let observe = Arc::clone(observe);
    tokio::task::spawn_blocking(move || {
        let started = std::time::Instant::now();
        let listed = observe();
        poll.store(started, std::time::Instant::now(), listed.clone());
        listed
    })
    .await
    .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))
}

fn sessions_answer(view: View) -> SessionsAnswer {
    SessionsAnswer {
        sessions: view
            .sessions
            .into_iter()
            .map(|session| SessionRow {
                task: session.task,
                name: session.name,
                session: session.session,
                role: session.role,
                ticket: session.ticket,
                worktree: session.worktree,
                life: session.life.into(),
                activity: session.activity.into(),
                quiet: session.quiet,
                running: session.running.map(running),
            })
            .collect(),
        coordinator: named_session(view.coordinator),
        assistant: named_session(view.assistant),
    }
}

fn named_session(named: NamedView) -> NamedSession {
    NamedSession {
        name: named.name,
        session: named.session,
        activity: named.activity.into(),
        quiet: named.quiet,
        running: named.running.map(running),
    }
}

fn running(calls: Vec<RunningCall>) -> Vec<Running> {
    calls
        .into_iter()
        .map(|call| Running {
            tool: call.tool,
            command: call.command,
            limit: call.limit.map(call_limit),
            background: call.background,
            since: call.since,
            seconds: call.seconds,
            subagent: call.subagent,
        })
        .collect()
}

fn call_limit(limit: StallLimit) -> CallLimit {
    match limit {
        StallLimit::Interview => CallLimit::Interview,
        StallLimit::CiRun => CallLimit::CiRun,
        StallLimit::Gate => CallLimit::Gate,
        StallLimit::CiWait => CallLimit::CiWait,
    }
}

fn wire_anchor(anchor: &team_model::lease::Anchor) -> LeaseAnchor {
    LeaseAnchor {
        lines: anchor.lines,
        head: anchor.head.clone(),
    }
}

async fn read<T: DeserializeOwned>(body: Incoming) -> Result<T, Error> {
    let bytes = Limited::new(body, BODY_LIMIT)
        .collect()
        .await
        .map_err(|error| Error::from(TeamdReason::RequestUnreadable(error.to_string())))?
        .to_bytes();
    serde_json::from_slice(&bytes)
        .map_err(|error| Error::from(TeamdReason::RequestUnreadable(error.to_string())))
}

async fn take(shared: Arc<Shared>, request: LeaseTakeRequest) -> Result<LeaseAnswer, Error> {
    let taken = shared.lease.take(request).await?;
    let mut answer = taken.answer;
    if answer.outcome == LeaseOutcome::Written {
        shared.rechecks.want(Recheck::All);
    }
    if let Some(record) = taken.record {
        let line = record.object().map_or_else(
            |error| error.to_string(),
            |object| compact(&serde_json::Value::Object(object)),
        );
        let request = Request {
            writer: lease::WRITER.to_owned(),
            event: record,
            wait: None,
            key: None,
        };
        if let Err(error) = submit(&shared, request, None).await {
            let unappended = format!(
                "the lease is taken, but teamd did not append its {} line: {error}",
                lease::ACCEPTED_KIND
            );
            tracing::warn!("{unappended}: {line}");
            answer
                .warnings
                .push(format!("{unappended}; its log holds the line"));
        }
    }
    Ok(answer)
}

async fn submit(
    shared: &Shared,
    request: Request,
    hangup: Option<Arc<Hangup>>,
) -> Result<Answer, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::Append(request, hangup, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

async fn append(
    shared: &Shared,
    hangup: Option<Arc<Hangup>>,
    body: Incoming,
) -> Result<AppendAnswer, Error> {
    let request: AppendRequest = read(body).await?;
    if request.writer == lease::WRITER {
        return Err(Error::from(TeamdReason::WriterIsTeamd));
    }
    if let Some(key) = request
        .key
        .as_deref()
        .filter(|key| team_model::report::is_report_id(key))
    {
        return Err(Error::from(TeamdReason::AppendKeyReserved(key.to_owned())));
    }
    let job = Request {
        event: ledger::read_value(request.event, &request.writer)?,
        writer: request.writer,
        wait: request.wait_seconds.map(Duration::from_secs),
        key: request.key.map(|key| format!("wire/{key}")),
    };
    let answer = submit(shared, job, hangup).await?;
    Ok(AppendAnswer {
        push: answer.appended.push,
        inbox: answer.appended.inbox,
        task: answer.appended.task,
        kind: answer.appended.kind,
        warnings: answer.appended.warnings,
        already: answer.already,
    })
}

fn json(value: &impl Serialize) -> Result<Reply, Error> {
    serde_json::to_vec(value)
        .map(|bytes| Reply::Json(Bytes::from(bytes)))
        .map_err(|error| Error::from(TeamdReason::AnswerNotSerialized(error.to_string())))
}

pub type ResponseBody = Either<Full<Bytes>, EventBody>;

fn respond(answer: Result<Reply, Error>) -> Response<ResponseBody> {
    let (status, body) = match answer {
        Ok(Reply::Json(body)) => (StatusCode::OK, body),
        Ok(Reply::Stream(events)) => {
            let mut response = Response::new(Either::Right(events));
            let headers = response.headers_mut();
            headers.insert(CONTENT_TYPE, HeaderValue::from_static(EVENT_STREAM));
            headers.insert(CACHE_CONTROL, HeaderValue::from_static("no-cache"));
            return response;
        }
        Err(error) => {
            let status = StatusCode::from_u16(http_status(error.class))
                .unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
            let body = serde_json::to_vec(&ErrorEnvelope::from(&error))
                .map(Bytes::from)
                .unwrap_or_default();
            (status, body)
        }
    };
    let mut response = Response::new(Either::Left(Full::new(body)));
    *response.status_mut() = status;
    response
        .headers_mut()
        .insert(CONTENT_TYPE, HeaderValue::from_static(JSON));
    response
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::{Duration, Instant};

    use team_api::verbs::Target;
    use team_api::wire::{
        self, CallLimit, Life, NamedSession, Running, SessionRow, SessionsAnswer,
    };
    use team_core::sessions::{Listed, NamedView, Poll, SessionView, View};
    use team_harness::listing::{RunningCall, StallLimit};
    use team_model::authority::{Principal, SessionKind, Verb};
    use team_model::error::{Class, Error, GuardReason, HarnessReason, Reason};
    use team_model::role::Role;
    use team_model::session::{SessionActivity, SessionLife};

    use super::{Observe, polled, refreshed, resolve, sessions_answer, target};

    #[test]
    fn a_peer_of_teamds_own_uid_is_daniel_at_the_command_line() {
        assert_eq!(
            resolve(1000, 1000, "daniel").expect("the same user"),
            Principal::DanielAtCommandLine
        );
    }

    #[test]
    fn a_peer_of_another_uid_is_refused_with_the_specs_words() {
        let error = resolve(1001, 1000, "daniel").expect_err("another user");
        assert_eq!(error.class, Class::Refused);
        assert_eq!(error.to_string(), "the teamd API answers only daniel");
    }

    #[test]
    fn a_verb_the_principal_lacks_is_refused_by_the_table() {
        let work = Principal::Session {
            kind: SessionKind::Work,
            role: Role::Builder,
            task: None,
        };
        let error = target(&work, "POST", "/v1/ledger/append").expect_err("a work session");
        assert_eq!(error.class, Class::Refused);
        assert_eq!(
            error.reason,
            Reason::from(GuardReason::VerbNotGranted {
                principal: work,
                verb: Verb::Append
            })
        );
    }

    #[test]
    fn daniel_at_the_command_line_reaches_each_route_and_no_other() {
        let daniel = Principal::DanielAtCommandLine;
        assert_eq!(
            target(&daniel, "POST", "/v1/ledger/append").expect("append"),
            Target::Of(Verb::Append)
        );
        assert_eq!(
            target(&daniel, "GET", "/v1/status").expect("status"),
            Target::Of(Verb::Status)
        );
        assert_eq!(
            target(&daniel, "GET", "/v1/sessions").expect("sessions"),
            Target::Of(Verb::Sessions)
        );
        assert_eq!(
            target(&daniel, "POST", "/v1/reports").expect("report"),
            Target::Of(Verb::Report)
        );
        let error = target(&daniel, "DELETE", "/v1/ledger").expect_err("no route");
        assert_eq!(error.class, Class::Refused);
        assert_eq!(error.to_string(), "the teamd API has no DELETE /v1/ledger");
        let wrong = target(&daniel, "GET", "/v1/ledger/append").expect_err("a wrong method");
        assert_eq!(wrong.reason.id(), "no_such_route");
    }

    fn call(limit: Option<StallLimit>) -> RunningCall {
        RunningCall {
            tool: "Bash".to_owned(),
            command: Some("team-ci-run".to_owned()),
            limit,
            background: false,
            since: "2026-12-04T10:00:00Z".to_owned(),
            seconds: 42,
            subagent: false,
        }
    }

    fn running(limit: Option<CallLimit>) -> Running {
        Running {
            tool: "Bash".to_owned(),
            command: Some("team-ci-run".to_owned()),
            limit,
            background: false,
            since: "2026-12-04T10:00:00Z".to_owned(),
            seconds: 42,
            subagent: false,
        }
    }

    #[test]
    fn the_sessions_view_becomes_the_specs_answer() {
        let view = View {
            sessions: vec![SessionView {
                task: "T7".to_owned(),
                name: "T7-builder-01".to_owned(),
                session: "aaaa1111".to_owned(),
                role: "builder".to_owned(),
                ticket: Some("01".to_owned()),
                worktree: "/w/aaaa1111".to_owned(),
                life: SessionLife::Stowed,
                activity: SessionActivity::Stalled,
                quiet: Some(9000),
                running: Some(vec![
                    call(None),
                    call(Some(StallLimit::Interview)),
                    call(Some(StallLimit::CiRun)),
                    call(Some(StallLimit::Gate)),
                    call(Some(StallLimit::CiWait)),
                ]),
            }],
            coordinator: NamedView {
                name: "coordinator".to_owned(),
                session: Some("cccc3333".to_owned()),
                activity: SessionActivity::WaitingOnPermission,
                quiet: Some(5),
                running: None,
            },
            assistant: NamedView {
                name: "assistant".to_owned(),
                session: None,
                activity: SessionActivity::Gone,
                quiet: None,
                running: None,
            },
        };
        assert_eq!(
            sessions_answer(view),
            SessionsAnswer {
                sessions: vec![SessionRow {
                    task: "T7".to_owned(),
                    name: "T7-builder-01".to_owned(),
                    session: "aaaa1111".to_owned(),
                    role: "builder".to_owned(),
                    ticket: Some("01".to_owned()),
                    worktree: "/w/aaaa1111".to_owned(),
                    life: Life::Stowed,
                    activity: wire::Activity::Stalled,
                    quiet: Some(9000),
                    running: Some(vec![
                        running(None),
                        running(Some(CallLimit::Interview)),
                        running(Some(CallLimit::CiRun)),
                        running(Some(CallLimit::Gate)),
                        running(Some(CallLimit::CiWait)),
                    ]),
                }],
                coordinator: NamedSession {
                    name: "coordinator".to_owned(),
                    session: Some("cccc3333".to_owned()),
                    activity: wire::Activity::WaitingOnPermission,
                    quiet: Some(5),
                    running: None,
                },
                assistant: NamedSession {
                    name: "assistant".to_owned(),
                    session: None,
                    activity: wire::Activity::Gone,
                    quiet: None,
                    running: None,
                },
            }
        );
    }

    struct Reads {
        begun: Arc<AtomicUsize>,
        finish: std::sync::mpsc::Sender<Result<Vec<Listed>, Error>>,
        observe: Observe,
    }

    impl Reads {
        fn new() -> Reads {
            let begun = Arc::new(AtomicUsize::new(0));
            let (finish, finished) = std::sync::mpsc::channel();
            let finished = std::sync::Mutex::new(finished);
            let counted = Arc::clone(&begun);
            Reads {
                begun,
                finish,
                observe: Arc::new(move || {
                    counted.fetch_add(1, Ordering::SeqCst);
                    finished
                        .lock()
                        .expect("one read at a time")
                        .recv()
                        .expect("the test ends the read")
                }),
            }
        }

        fn begun(&self) -> usize {
            self.begun.load(Ordering::SeqCst)
        }

        async fn begins(&self, read: usize) {
            while self.begun() < read {
                tokio::task::yield_now().await;
            }
        }

        fn ends(&self, listed: Result<Vec<Listed>, Error>) {
            self.finish.send(listed).expect("a read to end");
        }
    }

    fn no_list() -> Error {
        Error::from(HarnessReason::SessionListFromStdinNotArray)
    }

    fn block_on(work: impl Future<Output = ()>) {
        tokio::runtime::Builder::new_current_thread()
            .build()
            .expect("a runtime")
            .block_on(work);
    }

    #[test]
    fn a_read_serves_whoever_asked_during_it_and_for_ten_seconds_after_a_failure_included() {
        let reads = Reads::new();
        let poll = Arc::new(tokio::sync::Mutex::new(Poll::new()));
        block_on(async {
            let start = Instant::now();
            let first = polled(&poll, &reads.observe, start);
            let waiting = polled(&poll, &reads.observe, start);
            let failing = async {
                reads.begins(1).await;
                reads.ends(Err(no_list()));
            };
            let (first, waiting, ()) = tokio::join!(first, waiting, failing);
            assert_eq!(first, Err(no_list()));
            assert_eq!(waiting, Err(no_list()));
            let soon = Instant::now() + Duration::from_secs(9);
            assert_eq!(polled(&poll, &reads.observe, soon).await, Err(no_list()));
            assert_eq!(reads.begun(), 1);
            reads.ends(Ok(Vec::new()));
            let later = Instant::now() + Duration::from_secs(10);
            assert_eq!(polled(&poll, &reads.observe, later).await, Ok(Vec::new()));
            assert_eq!(reads.begun(), 2);
        });
    }

    #[test]
    fn callers_that_need_a_fresh_list_share_one_read_started_since_they_asked() {
        let reads = Reads::new();
        let poll = Arc::new(tokio::sync::Mutex::new(Poll::new()));
        block_on(async {
            reads.ends(Err(no_list()));
            let before = polled(&poll, &reads.observe, Instant::now()).await;
            assert_eq!(before, Err(no_list()));
            let asked = Instant::now();
            reads.ends(Ok(Vec::new()));
            for _ in 0..2 {
                let fresh = refreshed(&poll, &reads.observe, asked).await;
                assert_eq!(fresh, Ok(Vec::new()));
            }
            assert_eq!(reads.begun(), 2);
        });
    }

    #[test]
    fn a_caller_that_leaves_during_a_read_takes_it_from_nobody_who_waits() {
        let reads = Reads::new();
        let poll = Arc::new(tokio::sync::Mutex::new(Poll::new()));
        block_on(async {
            let asked = Instant::now();
            let leaving = tokio::spawn({
                let (poll, observe) = (Arc::clone(&poll), Arc::clone(&reads.observe));
                async move { polled(&poll, &observe, asked).await }
            });
            reads.begins(1).await;
            leaving.abort();
            assert!(leaving.await.is_err_and(|error| error.is_cancelled()));
            reads.ends(Err(no_list()));
            reads.ends(Ok(Vec::new()));
            assert_eq!(polled(&poll, &reads.observe, asked).await, Err(no_list()));
            assert_eq!(reads.begun(), 1);
        });
    }
}
