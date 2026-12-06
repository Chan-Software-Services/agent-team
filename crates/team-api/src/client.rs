use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use http_body_util::{BodyExt, Full};
use hyper::body::Bytes;
use hyper::{Request, StatusCode, header};
use hyper_util::rt::TokioIo;
use serde::Serialize;
use serde::de::DeserializeOwned;
use team_model::error::{Error, Reason};
use team_model::ids::TaskId;
use team_model::report::{Report, Verdict};
use tokio::runtime::Runtime;

use crate::verbs::{Method, Target};
use crate::wire::{
    AppendAnswer, AppendRequest, ErrorEnvelope, Hello, LeaseAnchorRequest, LeaseAnswer,
    LeaseCheckAnswer, LeaseReleaseRequest, LeaseStatusAnswer, LeaseTakeRequest, ReportShowAnswer,
    SessionsAnswer, Status, UptakeAnswer, UptakeQuery, canonical_home, socket_path,
};

const ANSWER_WAIT: Duration = Duration::from_secs(30);
const REPORT_WAIT: Duration = Duration::from_secs(150);
const LEASE_WAIT: Duration = Duration::from_secs(30 + 120 + 10 * 60 * 2);
pub const UPTAKE_WAIT: Duration = Duration::from_secs(10 * 60);

#[derive(Debug)]
pub struct Client {
    runtime: Runtime,
    socket: PathBuf,
    hello: Hello,
}

impl Client {
    pub fn connect(runtime_dir: &Path, home: &Path) -> Result<Client, Error> {
        let canonical = canonical_home(home)?;
        let socket = socket_path(runtime_dir, home)?;
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|cause| unreachable(&socket, &cause.to_string()))?;
        let hello: Hello = runtime
            .block_on(exchange(&socket, &Target::Hello, None, ANSWER_WAIT))
            .map_err(|failure| failure.into_error(&socket, home))?;
        if hello.team_home != canonical {
            return Err(Error::unavailable(Reason::TeamdServesOtherHome {
                socket,
                serves: hello.team_home,
                home: canonical,
            }));
        }
        Ok(Client {
            runtime,
            socket,
            hello,
        })
    }

    #[must_use]
    pub fn hello(&self) -> &Hello {
        &self.hello
    }

    #[must_use]
    pub fn socket(&self) -> &Path {
        &self.socket
    }

    pub fn status(&self) -> Result<Status, Error> {
        self.call(&Target::Status, None, ANSWER_WAIT)
    }

    pub fn sessions(&self) -> Result<SessionsAnswer, Error> {
        self.call(&Target::Sessions, None, ANSWER_WAIT)
    }

    pub fn report_show(&self, task: &TaskId, id: &str) -> Result<ReportShowAnswer, Error> {
        let target = Target::ReportShow {
            task: task.clone(),
            id: id.to_owned(),
        };
        self.call(&target, None, ANSWER_WAIT)
    }

    pub fn append(&self, request: &AppendRequest) -> Result<AppendAnswer, Error> {
        let wait = ANSWER_WAIT + Duration::from_secs(request.wait_seconds.unwrap_or(0));
        self.call(&Target::Append, Some(body(request, &self.socket)?), wait)
    }

    pub fn uptake(&self, query: &UptakeQuery) -> Result<UptakeAnswer, Error> {
        self.call(
            &Target::Uptake,
            Some(body(query, &self.socket)?),
            UPTAKE_WAIT,
        )
    }

    pub fn report(&self, report: &Report) -> Result<Verdict, Error> {
        self.call(
            &Target::Report,
            Some(body(report, &self.socket)?),
            REPORT_WAIT,
        )
    }

    pub fn lease_status(&self) -> Result<LeaseStatusAnswer, Error> {
        self.call(&Target::LeaseStatus, None, LEASE_WAIT)
    }

    pub fn lease_check(&self) -> Result<LeaseCheckAnswer, Error> {
        self.call(&Target::LeaseCheck, None, LEASE_WAIT)
    }

    pub fn lease_take(&self, request: &LeaseTakeRequest) -> Result<LeaseAnswer, Error> {
        self.call(
            &Target::LeaseTake,
            Some(body(request, &self.socket)?),
            LEASE_WAIT,
        )
    }

    pub fn lease_renew(&self) -> Result<LeaseAnswer, Error> {
        self.call(&Target::LeaseRenew, None, LEASE_WAIT)
    }

    pub fn lease_release(&self, request: &LeaseReleaseRequest) -> Result<LeaseAnswer, Error> {
        self.call(
            &Target::LeaseRelease,
            Some(body(request, &self.socket)?),
            LEASE_WAIT,
        )
    }

    pub fn lease_anchor(&self, request: &LeaseAnchorRequest) -> Result<LeaseAnswer, Error> {
        self.call(
            &Target::LeaseAnchor,
            Some(body(request, &self.socket)?),
            LEASE_WAIT,
        )
    }

    fn call<T: DeserializeOwned>(
        &self,
        target: &Target,
        body: Option<Vec<u8>>,
        wait: Duration,
    ) -> Result<T, Error> {
        self.runtime
            .block_on(exchange(&self.socket, target, body, wait))
            .map_err(|failure| failure.into_error(&self.socket, &self.hello.team_home))
    }
}

enum Failure {
    NotRunning,
    Unreachable(String),
    Unreadable(String),
    Answered(Error),
}

impl Failure {
    fn into_error(self, socket: &Path, home: &Path) -> Error {
        match self {
            Failure::NotRunning => Error::unavailable(Reason::TeamdNotRunning(home.to_path_buf())),
            Failure::Unreachable(cause) => unreachable(socket, &cause),
            Failure::Unreadable(problem) => Error::bug(Reason::TeamdAnswerUnreadable {
                socket: socket.to_path_buf(),
                problem,
            }),
            Failure::Answered(error) => error,
        }
    }
}

fn unreachable(socket: &Path, cause: &str) -> Error {
    Error::unavailable(Reason::TeamdUnreachable {
        socket: socket.to_path_buf(),
        cause: cause.to_owned(),
    })
}

fn body(request: &impl Serialize, socket: &Path) -> Result<Vec<u8>, Error> {
    serde_json::to_vec(request).map_err(|cause| {
        Error::bug(Reason::TeamdUnreachable {
            socket: socket.to_path_buf(),
            cause: format!("the request did not serialize: {cause}"),
        })
    })
}

async fn exchange<T: DeserializeOwned>(
    socket: &Path,
    target: &Target,
    body: Option<Vec<u8>>,
    wait: Duration,
) -> Result<T, Failure> {
    match tokio::time::timeout(wait, round_trip(socket, target, body)).await {
        Ok(answer) => read(answer?),
        Err(_elapsed) => Err(Failure::Unreachable(format!(
            "no answer within {} seconds",
            wait.as_secs()
        ))),
    }
}

async fn round_trip(
    socket: &Path,
    target: &Target,
    body: Option<Vec<u8>>,
) -> Result<(StatusCode, Bytes), Failure> {
    let stream = tokio::net::UnixStream::connect(socket)
        .await
        .map_err(|cause| {
            if matches!(
                cause.kind(),
                io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
            ) {
                Failure::NotRunning
            } else {
                Failure::Unreachable(cause.to_string())
            }
        })?;
    let (mut sender, connection) = hyper::client::conn::http1::handshake(TokioIo::new(stream))
        .await
        .map_err(|cause| Failure::Unreachable(cause.to_string()))?;
    let driver = tokio::spawn(connection);
    let method = match target.method() {
        Method::Get => hyper::Method::GET,
        Method::Post => hyper::Method::POST,
    };
    let request = Request::builder()
        .method(method)
        .uri(target.path())
        .header(header::HOST, "teamd")
        .header(header::CONTENT_TYPE, "application/json")
        .body(Full::new(Bytes::from(body.unwrap_or_default())))
        .map_err(|cause| Failure::Unreachable(cause.to_string()))?;
    let response = sender
        .send_request(request)
        .await
        .map_err(|cause| Failure::Unreachable(cause.to_string()))?;
    let status = response.status();
    let bytes = response
        .into_body()
        .collect()
        .await
        .map_err(|cause| Failure::Unreachable(cause.to_string()))?
        .to_bytes();
    driver.abort();
    Ok((status, bytes))
}

fn read<T: DeserializeOwned>((status, bytes): (StatusCode, Bytes)) -> Result<T, Failure> {
    if status.is_success() {
        return serde_json::from_slice(&bytes)
            .map_err(|cause| Failure::Unreadable(format!("{} {cause}", status.as_u16())));
    }
    match serde_json::from_slice::<ErrorEnvelope>(&bytes) {
        Ok(envelope) => Err(Failure::Answered(envelope.into())),
        Err(cause) => Err(Failure::Unreadable(format!(
            "HTTP {} without an error envelope ({cause})",
            status.as_u16()
        ))),
    }
}
