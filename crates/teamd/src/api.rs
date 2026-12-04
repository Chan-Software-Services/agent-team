use std::convert::Infallible;
use std::path::PathBuf;
use std::pin::pin;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use http_body_util::{BodyExt, Full, Limited};
use hyper::body::{Bytes, Incoming};
use hyper::header::{CONTENT_TYPE, HeaderValue};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper::{Request as HttpRequest, Response, StatusCode};
use hyper_util::rt::TokioIo;
use serde::Serialize;
use serde::de::DeserializeOwned;
use team_api::verbs::{Method, Target};
use team_api::wire::{
    API_VERSION, AppendAnswer, AppendRequest, EffectsStatus, ErrorEnvelope, Fenced, Hello,
    LeaseAnchor, LeaseAnswer, LedgerStatus, ReplayStatus, ScheduleStatus, Status, Unextended,
    http_status,
};
use team_core::ledger;
use team_core::writer::{self, Answer, Request, THIS_MACHINE, Writer};
use team_model::authority::{Principal, authorize};
use team_model::error::{Error, Reason};
use team_platform::socket::Hangup;
use team_platform::{Platform, UnixStream};
use tokio::sync::{mpsc, oneshot, watch};
use tokio::time::Instant;

use crate::lease::{self, LeaseService};

const BODY_LIMIT: usize = 1024 * 1024;
const JSON: &str = "application/json";

pub type SharedPlatform = Arc<dyn Platform + Send + Sync>;

#[derive(Debug)]
pub enum Job {
    Append(
        Request,
        Option<Arc<Hangup>>,
        oneshot::Sender<Result<Answer, Error>>,
    ),
    Stop,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Snapshot {
    pub lines: u64,
    pub chain_head: Option<String>,
    pub replay: ReplayStatus,
    pub standing: u64,
    pub unextended: bool,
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
                versions: replay.report.versions.clone(),
            },
            standing: replay.effects.interrupted().len() as u64,
            unextended: writer.unextended().is_some(),
        }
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
    pub identity: Identity,
    pub jobs: mpsc::Sender<Job>,
    pub snapshot: watch::Receiver<Arc<Snapshot>>,
    pub schedule: watch::Receiver<ScheduleStatus>,
    pub activity: Activity,
    pub lease: LeaseService,
}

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

    fn busy(&self) -> Busy<'_> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.0 += 1;
        state.1 = Instant::now();
        Busy { activity: self }
    }
}

struct Busy<'activity> {
    activity: &'activity Activity,
}

impl Drop for Busy<'_> {
    fn drop(&mut self) {
        let mut state = self
            .activity
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        state.0 = state.0.saturating_sub(1);
        state.1 = Instant::now();
    }
}

pub fn resolve(peer_uid: u32, own_uid: u32, user: &str) -> Result<Principal, Error> {
    if peer_uid == own_uid {
        Ok(Principal::DanielAtCommandLine)
    } else {
        Err(Error::refused(Reason::PeerNotTeamdUser(user.to_owned())))
    }
}

pub fn target(principal: &Principal, method: &str, path: &str) -> Result<Target, Error> {
    let target = Method::from_wire(method)
        .and_then(|parsed| Target::parse(parsed, path))
        .ok_or_else(|| {
            Error::refused(Reason::NoSuchRoute {
                method: method.to_owned(),
                path: path.to_owned(),
            })
        })?;
    authorize(principal, target.verb())?;
    Ok(target)
}

pub async fn connection(
    shared: Arc<Shared>,
    stream: UnixStream,
    mut stopping: watch::Receiver<bool>,
) {
    let principal = shared
        .platform
        .peer(&stream)
        .and_then(|peer| resolve(peer.uid, shared.identity.uid, &shared.identity.user));
    if let Err(error) = &principal {
        tracing::info!("a peer was refused: {error}");
    }
    let hangup = Hangup::of(&stream)
        .inspect_err(|error| tracing::warn!("a caller's hang-up cannot be watched: {error}"))
        .ok()
        .map(Arc::new);
    let service = service_fn(move |request| {
        let shared = Arc::clone(&shared);
        let principal = principal.clone();
        let hangup = hangup.clone();
        async move {
            let _busy = shared.activity.busy();
            Ok::<_, Infallible>(respond(answer(&shared, principal, hangup, request).await))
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

async fn answer(
    shared: &Shared,
    principal: Result<Principal, Error>,
    hangup: Option<Arc<Hangup>>,
    request: HttpRequest<Incoming>,
) -> Result<Bytes, Error> {
    let target = target(&principal?, request.method().as_str(), request.uri().path())?;
    match target {
        Target::Hello => json(&hello(shared)),
        Target::Status => json(&status(shared)?),
        Target::Append => json(&append(shared, hangup, request.into_body()).await?),
        Target::Sessions => Err(Error::bug(Reason::NotBuiltYet(
            "GET /v1/sessions".to_owned(),
        ))),
        Target::ReportShow { .. } => Err(Error::bug(Reason::NotBuiltYet(
            "GET /v1/reports/<task>/<id>".to_owned(),
        ))),
        Target::LeaseStatus => json(&shared.lease.status().await?),
        Target::LeaseCheck => json(&shared.lease.check().await?),
        Target::LeaseTake => json(&take(shared, request.into_body()).await?),
        Target::LeaseRenew => json(&shared.lease.renew().await?),
        Target::LeaseRelease => json(
            &shared
                .lease
                .release(read(request.into_body()).await?)
                .await?,
        ),
        Target::LeaseAnchor => json(
            &shared
                .lease
                .anchor(read(request.into_body()).await?)
                .await?,
        ),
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
        writer::unextended(shared.platform.as_ref(), &shared.identity.team_home)?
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
        .map_err(|error| Error::refused(Reason::RequestUnreadable(error.to_string())))?
        .to_bytes();
    serde_json::from_slice(&bytes)
        .map_err(|error| Error::refused(Reason::RequestUnreadable(error.to_string())))
}

async fn take(shared: &Shared, body: Incoming) -> Result<LeaseAnswer, Error> {
    let taken = shared.lease.take(read(body).await?).await?;
    let mut answer = taken.answer;
    if let Some(record) = taken.record {
        let request = Request {
            writer: lease::WRITER.to_owned(),
            event: ledger::compact(&record),
            wait: None,
            key: None,
        };
        if let Err(error) = submit(shared, request, None).await {
            tracing::warn!(
                "the lease was taken but its {} line was not appended: {error}",
                lease::ACCEPTED_KIND
            );
            answer.warnings.push(format!(
                "the lease is taken, but teamd did not append its {} line: {error}; append it by hand: {}",
                lease::ACCEPTED_KIND,
                ledger::compact(&record)
            ));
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
    let stopped = || Error::unavailable(Reason::TeamdNotRunning(shared.identity.team_home.clone()));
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
    let job = Request {
        writer: request.writer,
        event: ledger::compact(&request.event),
        wait: request.wait_seconds.map(Duration::from_secs),
        key: request.key,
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

fn json(value: &impl Serialize) -> Result<Bytes, Error> {
    serde_json::to_vec(value)
        .map(Bytes::from)
        .map_err(|error| Error::bug(Reason::RuntimeFailed(error.to_string())))
}

fn respond(answer: Result<Bytes, Error>) -> Response<Full<Bytes>> {
    let (status, body) = match answer {
        Ok(body) => (StatusCode::OK, body),
        Err(error) => {
            let status = StatusCode::from_u16(http_status(error.class))
                .unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
            let body = serde_json::to_vec(&ErrorEnvelope::from(&error))
                .map(Bytes::from)
                .unwrap_or_default();
            (status, body)
        }
    };
    let mut response = Response::new(Full::new(body));
    *response.status_mut() = status;
    response
        .headers_mut()
        .insert(CONTENT_TYPE, HeaderValue::from_static(JSON));
    response
}

#[cfg(test)]
mod tests {
    use team_api::verbs::Target;
    use team_model::authority::{Principal, SessionKind, Verb};
    use team_model::error::{Class, Reason};

    use super::{resolve, target};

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
            role: "builder".to_owned(),
            task: None,
        };
        let error = target(&work, "POST", "/v1/ledger/append").expect_err("a work session");
        assert_eq!(error.class, Class::Refused);
        assert_eq!(
            error.reason,
            Reason::VerbNotGranted {
                principal: work,
                verb: Verb::Append
            }
        );
    }

    #[test]
    fn daniel_at_the_command_line_reaches_each_route_and_no_other() {
        let daniel = Principal::DanielAtCommandLine;
        assert_eq!(
            target(&daniel, "POST", "/v1/ledger/append").expect("append"),
            Target::Append
        );
        assert_eq!(
            target(&daniel, "GET", "/v1/status").expect("status"),
            Target::Status
        );
        let error = target(&daniel, "DELETE", "/v1/ledger").expect_err("no route");
        assert_eq!(error.class, Class::Refused);
        assert_eq!(error.to_string(), "the teamd API has no DELETE /v1/ledger");
        let wrong = target(&daniel, "GET", "/v1/ledger/append").expect_err("a wrong method");
        assert_eq!(wrong.reason.id(), "no_such_route");
    }
}
