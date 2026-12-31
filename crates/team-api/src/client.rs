use std::io;
use std::path::{Path, PathBuf};
use std::pin::pin;
use std::time::Duration;

use http_body_util::{BodyExt, Full};
use hyper::body::{Bytes, Incoming};
use hyper::client::conn::http1::{self, Connection, SendRequest};
use hyper::{Request, Response, StatusCode, header};
use hyper_util::rt::TokioIo;
use serde::Serialize;
use serde::de::DeserializeOwned;
use team_model::authority::Verb;
use team_model::error::{Class, Error, Reason, TeamdReason};
use team_model::ids::TaskId;
use team_model::report::{Report, Verdict};
use tokio::net::UnixStream;
use tokio::runtime::Runtime;
use tokio::task::JoinHandle;

use crate::verbs::{Method, Target};
use crate::wait::{GaveUp, watched};
pub use crate::wait::{PACE, Pace};
use crate::wire::{
    AdoptInboxAnswer, AnswerAskAnswer, AnswerAskRequest, AppendAnswer, AppendRequest, AskAnswer,
    AskRequest, ConsultCheckAnswer, ConsultCheckRequest, ConsultListAnswer, ConsultListQuery,
    ConsultRecordAnswer, ConsultRecordRequest, ConversationArchiveAnswer,
    ConversationArchiveRequest, ConversationOpenAnswer, ConversationOpenRequest, DayAddRequest,
    DayAnswer, DayDateRequest, DayNumberRequest, DoorJobResult, DoorResultAnswer, ErrorBody,
    ErrorEnvelope, FindingsApplyAnswer, FindingsApplyRequest, FindingsListAnswer,
    FindingsLookAnswer, FindingsLookQuery, FindingsNumbersAnswer, FindingsNumbersQuery,
    FindingsRecordAnswer, FindingsRecordRequest, FindingsTriageAnswer, FindingsTriageRequest,
    FrameFault, Hello, InboxAnswer, LeaseAnchorRequest, LeaseAnswer, LeaseCheckAnswer,
    LeaseReleaseRequest, LeaseStatusAnswer, LeaseTakeRequest, LogWordAnswer, LogWordRequest,
    MemoryApproveAnswer, MemoryApproveRequest, MemoryCollectAnswer, MemoryCollectRequest,
    MemoryDropAnswer, MemoryDropRequest, MemoryDueAnswer, MemoryDueQuery, MemoryListAnswer,
    MemoryRegroupAnswer, MemoryRegroupRequest, MemoryReviseAnswer, MemoryReviseRequest,
    MemoryTicketAnswer, MemoryTicketRequest, NoticeJudgeAnswer, NoticeJudgeRequest,
    NoticeListAnswer, OweAddAnswer, OweAddRequest, OweDoneAnswer, OweDoneRequest, OweListAnswer,
    OweRenewAnswer, OweRenewRequest, PostAnswer, PostInboxAnswer, PostInboxRequest, PostRequest,
    PreferenceListAnswer, PreferenceProposeAnswer, PreferenceProposeRequest,
    PreferenceSettleAnswer, PreferenceSettleRequest, QueueAmendRequest, QueueAnswer,
    QueueApproveRequest, QueueChangeAnswer, QueueDropRequest, QueueProposeRequest,
    QueueReadyRequest, QueueSetRequest, QueueTakeRequest, ReadWordAnswer, ReadWordRequest,
    ReportShowAnswer, SessionsAnswer, Status, StreamFrame, UnreadJob, UptakeAnswer, UptakeQuery,
    UptimeRunAnswer, UptimeStatusAnswer, ZoneSetAnswer, ZoneSetRequest, canonical_home,
    socket_path,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClientError {
    Local(Error),
    Answered {
        class: Class,
        reason: String,
        message: String,
    },
}

impl ClientError {
    #[must_use]
    pub fn local(reason: impl Into<Reason>) -> ClientError {
        ClientError::Local(Error::from(reason.into()))
    }

    #[must_use]
    pub fn class(&self) -> Class {
        match self {
            ClientError::Local(error) => error.class,
            ClientError::Answered { class, .. } => *class,
        }
    }

    #[must_use]
    pub fn exit_code(&self) -> u8 {
        self.class().exit_code()
    }

    #[must_use]
    pub fn reason_id(&self) -> &str {
        match self {
            ClientError::Local(error) => error.reason.id(),
            ClientError::Answered { reason, .. } => reason,
        }
    }

    #[must_use]
    pub fn as_local(&self) -> Option<&Error> {
        match self {
            ClientError::Local(error) => Some(error),
            ClientError::Answered { .. } => None,
        }
    }
}

impl From<Error> for ClientError {
    fn from(error: Error) -> Self {
        ClientError::Local(error)
    }
}

impl From<ErrorBody> for ClientError {
    fn from(body: ErrorBody) -> Self {
        ClientError::Answered {
            class: body.class.into(),
            reason: body.reason,
            message: body.message,
        }
    }
}

impl std::fmt::Display for ClientError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ClientError::Local(error) => error.fmt(formatter),
            ClientError::Answered { message, .. } => formatter.write_str(message),
        }
    }
}

impl std::error::Error for ClientError {}

pub const ANSWER_WAIT: Duration = Duration::from_secs(30);
pub const REPORT_WAIT: Duration = Duration::from_secs(150);

pub struct Client {
    runtime: Runtime,
    socket: PathBuf,
    hello: Hello,
    token: Option<String>,
    pace: Pace,
}

impl std::fmt::Debug for Client {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let token = if self.token.is_some() {
            "Some(..)"
        } else {
            "None"
        };
        formatter
            .debug_struct("Client")
            .field("runtime", &self.runtime)
            .field("socket", &self.socket)
            .field("hello", &self.hello)
            .field("token", &format_args!("{token}"))
            .field("pace", &self.pace)
            .finish()
    }
}

impl Client {
    pub fn connect(runtime_dir: &Path, home: &Path) -> Result<Client, ClientError> {
        Client::connect_within(runtime_dir, home, ANSWER_WAIT)
    }

    pub fn connect_within(
        runtime_dir: &Path,
        home: &Path,
        wait: Duration,
    ) -> Result<Client, ClientError> {
        Client::connect_with(runtime_dir, home, None, wait)
    }

    pub fn connect_as_door(
        runtime_dir: &Path,
        home: &Path,
        token: &str,
    ) -> Result<Client, ClientError> {
        Client::connect_with(runtime_dir, home, Some(token.to_owned()), ANSWER_WAIT)
    }

    fn connect_with(
        runtime_dir: &Path,
        home: &Path,
        token: Option<String>,
        wait: Duration,
    ) -> Result<Client, ClientError> {
        let canonical = canonical_home(home)?;
        let socket = socket_path(runtime_dir, home)?;
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|cause| unreachable(&socket, &cause.to_string()))?;
        let hello: Hello = runtime
            .block_on(exchange(
                &socket,
                token.as_deref(),
                &Target::Of(Verb::Hello),
                "",
                None,
                wait,
            ))
            .map_err(|failure| failure.into_error(&socket, home))?;
        if hello.team_home != canonical {
            return Err(ClientError::local(TeamdReason::TeamdServesOtherHome {
                socket,
                serves: hello.team_home,
                home: canonical,
            }));
        }
        Ok(Client {
            runtime,
            socket,
            hello,
            token,
            pace: PACE,
        })
    }

    #[cfg(feature = "fake")]
    #[must_use]
    pub fn with_pace(self, pace: Pace) -> Client {
        Client { pace, ..self }
    }

    #[must_use]
    pub fn hello(&self) -> &Hello {
        &self.hello
    }

    #[must_use]
    pub fn socket(&self) -> &Path {
        &self.socket
    }

    pub fn status(&self) -> Result<Status, ClientError> {
        self.call(&Target::Of(Verb::Status), None)
    }

    pub fn sessions(&self) -> Result<SessionsAnswer, ClientError> {
        self.call(&Target::Of(Verb::Sessions), None)
    }

    pub fn report_show(&self, task: &TaskId, id: &str) -> Result<ReportShowAnswer, ClientError> {
        let target = Target::ReportShow {
            task: task.clone(),
            id: id.to_owned(),
        };
        self.call(&target, None)
    }

    pub fn append(&self, request: &AppendRequest) -> Result<AppendAnswer, ClientError> {
        let wait = ANSWER_WAIT + Duration::from_secs(request.wait_seconds.unwrap_or(0));
        self.call_within(
            &Target::Of(Verb::Append),
            Some(body(request, &self.socket)?),
            wait,
        )
    }

    pub fn uptake(&self, query: &UptakeQuery) -> Result<UptakeAnswer, ClientError> {
        self.call(&Target::Of(Verb::Uptake), Some(body(query, &self.socket)?))
    }

    pub fn report(&self, report: &Report, wait: Duration) -> Result<Verdict, ClientError> {
        self.call_within(
            &Target::Of(Verb::Report),
            Some(body(report, &self.socket)?),
            wait,
        )
    }

    pub fn lease_status(&self) -> Result<LeaseStatusAnswer, ClientError> {
        self.call(&Target::Of(Verb::LeaseStatus), None)
    }

    pub fn lease_check(&self) -> Result<LeaseCheckAnswer, ClientError> {
        self.call(&Target::Of(Verb::LeaseCheck), None)
    }

    pub fn lease_take(&self, request: &LeaseTakeRequest) -> Result<LeaseAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::LeaseTake),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn lease_renew(&self) -> Result<LeaseAnswer, ClientError> {
        self.call(&Target::Of(Verb::LeaseRenew), None)
    }

    pub fn lease_release(&self, request: &LeaseReleaseRequest) -> Result<LeaseAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::LeaseRelease),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn lease_anchor(&self, request: &LeaseAnchorRequest) -> Result<LeaseAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::LeaseAnchor),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn post(&self, request: &PostRequest) -> Result<PostAnswer, ClientError> {
        self.call(&Target::Of(Verb::Post), Some(body(request, &self.socket)?))
    }

    pub fn list_inbox(&self) -> Result<InboxAnswer, ClientError> {
        self.call(&Target::Of(Verb::ListInbox), None)
    }

    pub fn queue(&self) -> Result<QueueAnswer, ClientError> {
        self.call(&Target::Of(Verb::Queue), None)
    }

    pub fn queue_propose(
        &self,
        request: &QueueProposeRequest,
    ) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::QueuePropose),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn queue_amend(
        &self,
        request: &QueueAmendRequest,
    ) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::QueueAmend),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn queue_ready(
        &self,
        request: &QueueReadyRequest,
    ) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::QueueReady),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn queue_approve(
        &self,
        request: &QueueApproveRequest,
    ) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::QueueApprove),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn queue_drop(&self, request: &QueueDropRequest) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::QueueDrop),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn queue_take(&self, request: &QueueTakeRequest) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::QueueTake),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn queue_set(&self, request: &QueueSetRequest) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::QueueSet),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn queue_tidy(&self) -> Result<QueueChangeAnswer, ClientError> {
        self.call(&Target::Of(Verb::QueueTidy), None)
    }

    pub fn queue_import(&self) -> Result<QueueChangeAnswer, ClientError> {
        self.call(&Target::Of(Verb::QueueImport), None)
    }

    pub fn findings_record(
        &self,
        request: &FindingsRecordRequest,
    ) -> Result<FindingsRecordAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::FindingsRecord),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn findings_triage(
        &self,
        request: &FindingsTriageRequest,
    ) -> Result<FindingsTriageAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::FindingsTriage),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn findings_list(&self) -> Result<FindingsListAnswer, ClientError> {
        self.call(&Target::Of(Verb::FindingsList), None)
    }

    pub fn findings_numbers(
        &self,
        query: &FindingsNumbersQuery,
    ) -> Result<FindingsNumbersAnswer, ClientError> {
        self.call_at(&Target::Of(Verb::FindingsNumbers), &query.to_query(), None)
    }

    pub fn findings_look(
        &self,
        query: &FindingsLookQuery,
    ) -> Result<FindingsLookAnswer, ClientError> {
        self.call_at(&Target::Of(Verb::FindingsLook), &query.to_query(), None)
    }

    pub fn findings_apply(
        &self,
        request: &FindingsApplyRequest,
    ) -> Result<FindingsApplyAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::FindingsApply),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn consult_record(
        &self,
        request: &ConsultRecordRequest,
    ) -> Result<ConsultRecordAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::ConsultRecord),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn consult_check(
        &self,
        request: &ConsultCheckRequest,
    ) -> Result<ConsultCheckAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::ConsultCheck),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn consult_list(&self, query: &ConsultListQuery) -> Result<ConsultListAnswer, ClientError> {
        self.call_at(&Target::Of(Verb::ConsultList), &query.to_query(), None)
    }

    pub fn post_inbox(&self, request: &PostInboxRequest) -> Result<PostInboxAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::PostInbox),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn notice_judge(
        &self,
        request: &NoticeJudgeRequest,
    ) -> Result<NoticeJudgeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::NoticeJudge),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn notice_list(&self) -> Result<NoticeListAnswer, ClientError> {
        self.call(&Target::Of(Verb::NoticeList), None)
    }

    pub fn uptime_status(&self) -> Result<UptimeStatusAnswer, ClientError> {
        self.call(&Target::Of(Verb::UptimeStatus), None)
    }

    pub fn uptime_run(&self) -> Result<UptimeRunAnswer, ClientError> {
        self.call(&Target::Of(Verb::UptimeRun), Some(Vec::new()))
    }

    pub fn adopt_inbox(&self) -> Result<AdoptInboxAnswer, ClientError> {
        self.call(&Target::Of(Verb::AdoptInbox), Some(Vec::new()))
    }

    pub fn ask(&self, request: &AskRequest) -> Result<AskAnswer, ClientError> {
        self.call(&Target::Of(Verb::Ask), Some(body(request, &self.socket)?))
    }

    pub fn memory_collect(
        &self,
        request: &MemoryCollectRequest,
    ) -> Result<MemoryCollectAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::MemoryCollect),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn memory_list(&self) -> Result<MemoryListAnswer, ClientError> {
        self.call(&Target::Of(Verb::MemoryList), None)
    }

    pub fn memory_due(&self, query: &MemoryDueQuery) -> Result<MemoryDueAnswer, ClientError> {
        self.call_at(&Target::Of(Verb::MemoryDue), &query.to_query(), None)
    }

    pub fn memory_approve(
        &self,
        request: &MemoryApproveRequest,
    ) -> Result<MemoryApproveAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::MemoryApprove),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn memory_drop(
        &self,
        request: &MemoryDropRequest,
    ) -> Result<MemoryDropAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::MemoryDrop),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn memory_regroup(
        &self,
        request: &MemoryRegroupRequest,
    ) -> Result<MemoryRegroupAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::MemoryRegroup),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn memory_revise(
        &self,
        request: &MemoryReviseRequest,
    ) -> Result<MemoryReviseAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::MemoryRevise),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn memory_ticket(
        &self,
        request: &MemoryTicketRequest,
    ) -> Result<MemoryTicketAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::MemoryTicket),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn zone_set(&self, request: &ZoneSetRequest) -> Result<ZoneSetAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::ZoneSet),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn day_list(&self) -> Result<DayAnswer, ClientError> {
        self.call(&Target::Of(Verb::DayList), None)
    }

    pub fn day_add(&self, request: &DayAddRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::DayAdd),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn day_done(&self, request: &DayNumberRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::DayDone),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn day_keep(&self, request: &DayNumberRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::DayKeep),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn day_drop(&self, request: &DayNumberRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::DayDrop),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn day_date(&self, request: &DayDateRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::DayDate),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn owe_list(&self) -> Result<OweListAnswer, ClientError> {
        self.call(&Target::Of(Verb::OweList), None)
    }

    pub fn owe_add(&self, request: &OweAddRequest) -> Result<OweAddAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::OweAdd),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn owe_done(&self, request: &OweDoneRequest) -> Result<OweDoneAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::OweDone),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn owe_renew(&self, request: &OweRenewRequest) -> Result<OweRenewAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::OweRenew),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn preference_propose(
        &self,
        request: &PreferenceProposeRequest,
    ) -> Result<PreferenceProposeAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::PreferencePropose),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn preference_settle(
        &self,
        request: &PreferenceSettleRequest,
    ) -> Result<PreferenceSettleAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::PreferenceSettle),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn preference_list(&self) -> Result<PreferenceListAnswer, ClientError> {
        self.call(&Target::Of(Verb::PreferenceList), None)
    }

    pub fn answer_ask(&self, request: &AnswerAskRequest) -> Result<AnswerAskAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::AnswerAsk),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn read_word(&self, request: &ReadWordRequest) -> Result<ReadWordAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::ReadWord),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn log_word(&self, request: &LogWordRequest) -> Result<LogWordAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::LogWord),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn conversation_open(
        &self,
        request: &ConversationOpenRequest,
    ) -> Result<ConversationOpenAnswer, ClientError> {
        let body = body(request, &self.socket)?;
        self.call_watched(
            &Target::Of(Verb::ConversationOpen),
            "",
            Some(body),
            Some(self.pace.job_ends),
        )
    }

    pub fn conversation_archive(
        &self,
        request: &ConversationArchiveRequest,
    ) -> Result<ConversationArchiveAnswer, ClientError> {
        self.call(
            &Target::Of(Verb::ConversationArchive),
            Some(body(request, &self.socket)?),
        )
    }

    pub fn door_result(
        &self,
        id: &str,
        result: &DoorJobResult,
    ) -> Result<DoorResultAnswer, ClientError> {
        let target = Target::DoorResult { id: id.to_owned() };
        self.call(&target, Some(body(result, &self.socket)?))
    }

    pub fn events(&self, after: Option<u64>) -> Result<Events, ClientError> {
        self.runtime
            .block_on(async {
                tokio::time::timeout(
                    ANSWER_WAIT,
                    Events::open(&self.socket, self.token.as_deref(), after),
                )
                .await
            })
            .unwrap_or_else(|_elapsed| Err(no_answer(ANSWER_WAIT)))
            .map_err(|failure| failure.into_error(&self.socket, &self.hello.team_home))
    }

    pub fn next_frame(
        &self,
        events: &mut Events,
        wait: Duration,
    ) -> Result<Option<StreamFrame>, ClientError> {
        match self.next_within(events, wait)? {
            Next::Frame(frame) => Ok(Some(frame)),
            Next::Ended => Ok(None),
            Next::UnreadJob(unread) => {
                Err(Failure::Unreadable(unread.reason)
                    .into_error(&self.socket, &self.hello.team_home))
            }
            Next::Quiet => Err(unreachable(
                &self.socket,
                &format!(
                    "the event stream sent no frame within {} seconds",
                    wait.as_secs()
                ),
            )),
        }
    }

    pub fn next_within(&self, events: &mut Events, wait: Duration) -> Result<Next, ClientError> {
        match self
            .runtime
            .block_on(async { tokio::time::timeout(wait, events.next()).await })
        {
            Err(_elapsed) => Ok(Next::Quiet),
            Ok(Ok(Some(Ok(frame)))) => Ok(Next::Frame(frame)),
            Ok(Ok(Some(Err(unread)))) => Ok(Next::UnreadJob(unread)),
            Ok(Ok(None)) => Ok(Next::Ended),
            Ok(Err(failure)) => Err(failure.into_error(&self.socket, &self.hello.team_home)),
        }
    }

    fn call<T: DeserializeOwned>(
        &self,
        target: &Target,
        body: Option<Vec<u8>>,
    ) -> Result<T, ClientError> {
        self.call_at(target, "", body)
    }

    fn call_at<T: DeserializeOwned>(
        &self,
        target: &Target,
        query: &str,
        body: Option<Vec<u8>>,
    ) -> Result<T, ClientError> {
        self.call_watched(target, query, body, None)
    }

    fn call_watched<T: DeserializeOwned>(
        &self,
        target: &Target,
        query: &str,
        body: Option<Vec<u8>>,
        opening_job_ends: Option<Duration>,
    ) -> Result<T, ClientError> {
        let socket = self.socket.as_path();
        let token = self.token.as_deref();
        let check = async || {
            round_trip(socket, token, &Target::Of(Verb::Hello), "", None)
                .await
                .is_ok()
        };
        let answer = round_trip(socket, token, target, query, body);
        self.runtime
            .block_on(async {
                match watched(self.pace, answer, check).await {
                    Ok(answered) => read(answered?),
                    Err(gave_up) => {
                        let cause = gave_up_cause(gave_up);
                        let Some(job_ends) = opening_job_ends else {
                            return Err(Failure::Unreachable(cause));
                        };
                        tokio::time::sleep(job_ends).await;
                        Err(Failure::Unreachable(format!(
                            "{cause}; the conversation may have been opened before that, so look in Discord before you open it again"
                        )))
                    }
                }
            })
            .map_err(|failure| failure.into_error(socket, &self.hello.team_home))
    }

    fn call_within<T: DeserializeOwned>(
        &self,
        target: &Target,
        body: Option<Vec<u8>>,
        wait: Duration,
    ) -> Result<T, ClientError> {
        self.runtime
            .block_on(exchange(
                &self.socket,
                self.token.as_deref(),
                target,
                "",
                body,
                wait,
            ))
            .map_err(|failure| failure.into_error(&self.socket, &self.hello.team_home))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Next {
    Frame(StreamFrame),
    UnreadJob(UnreadJob),
    Ended,
    Quiet,
}

#[derive(Debug)]
pub struct Events {
    body: Incoming,
    driver: JoinHandle<()>,
    buffer: Vec<u8>,
}

impl Events {
    async fn open(
        socket: &Path,
        token: Option<&str>,
        after: Option<u64>,
    ) -> Result<Events, Failure> {
        let path = match after {
            Some(after) => format!("{}?after={after}", Target::Of(Verb::Events).path()),
            None => Target::Of(Verb::Events).path(),
        };
        let (mut sender, connection) = connect(socket).await?;
        let driver = tokio::spawn(async move {
            let _ended = connection.await;
        });
        let response = send(&mut sender, token, hyper::Method::GET, &path, None)
            .await
            .inspect_err(|_| driver.abort())?;
        let status = response.status();
        if !status.is_success() {
            let bytes = collect(response).await;
            driver.abort();
            return Err(refusal(status, &bytes?));
        }
        Ok(Events {
            body: response.into_body(),
            driver,
            buffer: Vec::new(),
        })
    }

    async fn next(&mut self) -> Result<Option<Result<StreamFrame, UnreadJob>>, Failure> {
        loop {
            while let Some(end) = self.buffer.windows(2).position(|pair| pair == b"\n\n") {
                let block: Vec<u8> = self.buffer.drain(..end + 2).collect();
                let block = std::str::from_utf8(&block).map_err(|cause| {
                    Failure::Unreadable(format!("a frame of the stream is not UTF-8: {cause}"))
                })?;
                match StreamFrame::from_sse(block) {
                    None => {}
                    Some(Ok(frame)) => return Ok(Some(Ok(frame))),
                    Some(Err(FrameFault::UnreadJob(unread))) => return Ok(Some(Err(unread))),
                    Some(Err(FrameFault::Unreadable(problem))) => {
                        return Err(Failure::Unreadable(problem));
                    }
                }
            }
            match self.body.frame().await {
                None => return Ok(None),
                Some(Err(cause)) => return Err(Failure::Unreachable(cause.to_string())),
                Some(Ok(frame)) => {
                    if let Ok(data) = frame.into_data() {
                        self.buffer.extend_from_slice(&data);
                    }
                }
            }
        }
    }
}

impl Drop for Events {
    fn drop(&mut self) {
        self.driver.abort();
    }
}

enum Failure {
    NotRunning,
    Unreachable(String),
    Unreadable(String),
    Answered(ErrorBody),
}

impl Failure {
    fn into_error(self, socket: &Path, home: &Path) -> ClientError {
        match self {
            Failure::NotRunning => {
                ClientError::local(TeamdReason::TeamdNotRunning(home.to_path_buf()))
            }
            Failure::Unreachable(cause) => unreachable(socket, &cause),
            Failure::Unreadable(problem) => {
                ClientError::local(TeamdReason::TeamdAnswerUnreadable {
                    socket: socket.to_path_buf(),
                    problem,
                })
            }
            Failure::Answered(body) => ClientError::from(body),
        }
    }
}

fn unreachable(socket: &Path, cause: &str) -> ClientError {
    ClientError::local(TeamdReason::TeamdUnreachable {
        socket: socket.to_path_buf(),
        cause: cause.to_owned(),
    })
}

fn body(request: &impl Serialize, socket: &Path) -> Result<Vec<u8>, ClientError> {
    serde_json::to_vec(request).map_err(|cause| {
        ClientError::local(TeamdReason::RequestNotSerialized {
            socket: socket.to_path_buf(),
            cause: cause.to_string(),
        })
    })
}

async fn exchange<T: DeserializeOwned>(
    socket: &Path,
    token: Option<&str>,
    target: &Target,
    query: &str,
    body: Option<Vec<u8>>,
    wait: Duration,
) -> Result<T, Failure> {
    match tokio::time::timeout(wait, round_trip(socket, token, target, query, body)).await {
        Ok(answer) => read(answer?),
        Err(_elapsed) => Err(no_answer(wait)),
    }
}

fn gave_up_cause(gave_up: GaveUp) -> String {
    match gave_up {
        GaveUp::Silent { misses, silent } => format!(
            "no answer for {} seconds: teamd missed {misses} checks in a row",
            silent.as_secs()
        ),
        GaveUp::TooLong(longest) => no_answer_cause(longest),
    }
}

fn no_answer(wait: Duration) -> Failure {
    Failure::Unreachable(no_answer_cause(wait))
}

fn no_answer_cause(wait: Duration) -> String {
    format!("no answer within {} seconds", seconds(wait))
}

fn seconds(wait: Duration) -> String {
    if wait.subsec_millis() == 0 {
        wait.as_secs().to_string()
    } else {
        format!("{:.3}", wait.as_secs_f64())
    }
}

async fn round_trip(
    socket: &Path,
    token: Option<&str>,
    target: &Target,
    query: &str,
    body: Option<Vec<u8>>,
) -> Result<(StatusCode, Bytes), Failure> {
    let method = match target.method() {
        Method::Get => hyper::Method::GET,
        Method::Post => hyper::Method::POST,
    };
    let path = format!("{}{query}", target.path());
    let (mut sender, connection) = connect(socket).await?;
    let mut driving = pin!(async move {
        let _ended = connection.await;
    });
    let mut answer = pin!(async move {
        let response = send(&mut sender, token, method, &path, body).await?;
        let status = response.status();
        Ok((status, collect(response).await?))
    });
    tokio::select! {
        biased;
        answered = answer.as_mut() => answered,
        () = driving.as_mut() => answer.await,
    }
}

async fn connect(
    socket: &Path,
) -> Result<
    (
        SendRequest<Full<Bytes>>,
        Connection<TokioIo<UnixStream>, Full<Bytes>>,
    ),
    Failure,
> {
    let stream = UnixStream::connect(socket).await.map_err(|cause| {
        if matches!(
            cause.kind(),
            io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
        ) {
            Failure::NotRunning
        } else {
            Failure::Unreachable(cause.to_string())
        }
    })?;
    http1::handshake(TokioIo::new(stream))
        .await
        .map_err(|cause| Failure::Unreachable(cause.to_string()))
}

async fn send(
    sender: &mut SendRequest<Full<Bytes>>,
    token: Option<&str>,
    method: hyper::Method,
    path: &str,
    body: Option<Vec<u8>>,
) -> Result<Response<Incoming>, Failure> {
    let mut request = Request::builder()
        .method(method)
        .uri(path)
        .header(header::HOST, "teamd")
        .header(header::CONTENT_TYPE, "application/json");
    if let Some(token) = token {
        request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    let request = request
        .body(Full::new(Bytes::from(body.unwrap_or_default())))
        .map_err(|cause| Failure::Unreachable(cause.to_string()))?;
    sender
        .send_request(request)
        .await
        .map_err(|cause| Failure::Unreachable(cause.to_string()))
}

async fn collect(response: Response<Incoming>) -> Result<Bytes, Failure> {
    Ok(response
        .into_body()
        .collect()
        .await
        .map_err(|cause| Failure::Unreachable(cause.to_string()))?
        .to_bytes())
}

fn read<T: DeserializeOwned>((status, bytes): (StatusCode, Bytes)) -> Result<T, Failure> {
    if status.is_success() {
        return serde_json::from_slice(&bytes)
            .map_err(|cause| Failure::Unreadable(format!("{} {cause}", status.as_u16())));
    }
    Err(refusal(status, &bytes))
}

fn refusal(status: StatusCode, bytes: &Bytes) -> Failure {
    match serde_json::from_slice::<ErrorEnvelope>(bytes) {
        Ok(ErrorEnvelope { error }) => Failure::Answered(error),
        Err(cause) => Failure::Unreadable(format!(
            "HTTP {} without an error envelope ({cause})",
            status.as_u16()
        )),
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::seconds;

    #[test]
    fn a_wait_is_named_in_whole_seconds_or_to_the_millisecond() {
        assert_eq!(seconds(Duration::from_secs(30)), "30");
        assert_eq!(seconds(Duration::from_micros(30_000_400)), "30");
        assert_eq!(seconds(Duration::from_millis(2_996)), "2.996");
    }
}
