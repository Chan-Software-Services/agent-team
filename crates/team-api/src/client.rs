use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use http_body_util::{BodyExt, Full};
use hyper::body::{Bytes, Incoming};
use hyper::{Request, Response, StatusCode, header};
use hyper_util::rt::TokioIo;
use serde::Serialize;
use serde::de::DeserializeOwned;
use team_model::error::{Class, Error, Reason, TeamdReason};
use team_model::ids::TaskId;
use team_model::report::{Report, Verdict};
use tokio::runtime::Runtime;
use tokio::task::JoinHandle;

use crate::verbs::{Method, Target};
use crate::wire::{
    AdoptInboxAnswer, AnswerAskAnswer, AnswerAskRequest, AppendAnswer, AppendRequest, AskAnswer,
    AskRequest, ConsultCheckAnswer, ConsultCheckRequest, ConsultListAnswer, ConsultListQuery,
    ConsultRecordAnswer, ConsultRecordRequest, ConversationArchiveAnswer,
    ConversationArchiveRequest, ConversationOpenAnswer, ConversationOpenRequest, DayAddRequest,
    DayAnswer, DayDateRequest, DayNumberRequest, DeciderPacketAnswer, DeciderPacketRequest,
    DeciderScoreAnswer, DeciderScoreRequest, DoorJobResult, DoorResultAnswer, ErrorBody,
    ErrorEnvelope, FindingsListAnswer, FindingsNumbersAnswer, FindingsNumbersQuery,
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
const DOOR_JOB: u64 = 30 + 5;
const POST_JOB: u64 = 30 + 120 + 5;
const POST_WAIT: Duration = Duration::from_secs(30 + 30 + POST_JOB + 30);
const LEASE_READ: u64 = 120 + 60 + 60;
const RELEASE_LINE_WAIT: Duration = Duration::from_secs(30 + 30 + LEASE_READ + DOOR_JOB + 30);
const fn post_wait(release: bool) -> Duration {
    if release {
        RELEASE_LINE_WAIT
    } else {
        POST_WAIT
    }
}
pub const OPENINGS_WAIT: Duration = Duration::from_secs(20);
const CONVERSATION_WAIT: Duration = Duration::from_secs(30 + 30 + DOOR_JOB + 30);
const OPENING_WAIT: Duration =
    Duration::from_secs(OPENINGS_WAIT.as_secs() + 30 + 30 + DOOR_JOB + 30);
const ASK_WAIT: Duration = Duration::from_secs(30 + 30 + POST_JOB + DOOR_JOB + 30 + 30);
const ANSWER_ASK_WAIT: Duration = Duration::from_secs(60 + 30 + DOOR_JOB + 30);
const WORD_WAIT: Duration = Duration::from_secs(60 + DOOR_JOB + 30);
const QUEUE_WAIT: Duration = Duration::from_secs(30 + 30);
const CONSULT_WAIT: Duration = Duration::from_secs(30 + 30);
const FINDINGS_WAIT: Duration = Duration::from_secs(30 + 30 + 30);
const QUEUE_CHANGE_WAIT: Duration = Duration::from_secs(30 + 30 + 30);
const QUEUE_APPROVE_WAIT: Duration = Duration::from_secs(120 + 30 + 30);
const QUEUE_IMPORT_WAIT: Duration = Duration::from_secs(300);
const INBOX_WAIT: Duration = Duration::from_secs(60 + 30 + 30);
const NOTICE_JUDGE_WAIT: Duration = Duration::from_secs(30 + DOOR_JOB * 8);
const POST_INBOX_WAIT: Duration = Duration::from_secs(60 + 30 + 30 + 10 + 30 + DOOR_JOB * 8 + 30);
const UPTIME_RUN_WAIT: Duration = Duration::from_secs(60 + 2 * 20 + 3 * (30 + DOOR_JOB + 30));
const OWE_WAIT: Duration = Duration::from_secs(30 + 30);
const ZONE_WAIT: Duration = Duration::from_secs(30 + 30);
const DAY_ROLL: u64 = DOOR_JOB + POST_JOB + DOOR_JOB;
const DAY_WAIT: Duration = Duration::from_secs(30 + 2 * DAY_ROLL + 30 + 30);
const MEMORY_WAIT: Duration = Duration::from_secs(30 + 30 + 30);
const PREFERENCE_PROPOSE_WAIT: Duration = Duration::from_secs(30 + 30 + 30 + 30);
const LEASE_WAIT: Duration = Duration::from_secs(30 + 120 + 10 * 60 * 2);
pub const UPTAKE_WAIT: Duration = Duration::from_secs(10 * 60);

pub struct Client {
    runtime: Runtime,
    socket: PathBuf,
    hello: Hello,
    token: Option<String>,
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
                &Target::Hello,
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

    pub fn status(&self) -> Result<Status, ClientError> {
        self.call(&Target::Status, None, ANSWER_WAIT)
    }

    pub fn sessions(&self) -> Result<SessionsAnswer, ClientError> {
        self.call(&Target::Sessions, None, ANSWER_WAIT)
    }

    pub fn report_show(&self, task: &TaskId, id: &str) -> Result<ReportShowAnswer, ClientError> {
        let target = Target::ReportShow {
            task: task.clone(),
            id: id.to_owned(),
        };
        self.call(&target, None, ANSWER_WAIT)
    }

    pub fn append(&self, request: &AppendRequest) -> Result<AppendAnswer, ClientError> {
        let wait = ANSWER_WAIT + Duration::from_secs(request.wait_seconds.unwrap_or(0));
        self.call(&Target::Append, Some(body(request, &self.socket)?), wait)
    }

    pub fn uptake(&self, query: &UptakeQuery) -> Result<UptakeAnswer, ClientError> {
        self.call(
            &Target::Uptake,
            Some(body(query, &self.socket)?),
            UPTAKE_WAIT,
        )
    }

    pub fn report(&self, report: &Report, wait: Duration) -> Result<Verdict, ClientError> {
        self.call(&Target::Report, Some(body(report, &self.socket)?), wait)
    }

    pub fn lease_status(&self) -> Result<LeaseStatusAnswer, ClientError> {
        self.call(&Target::LeaseStatus, None, LEASE_WAIT)
    }

    pub fn lease_check(&self) -> Result<LeaseCheckAnswer, ClientError> {
        self.call(&Target::LeaseCheck, None, LEASE_WAIT)
    }

    pub fn lease_take(&self, request: &LeaseTakeRequest) -> Result<LeaseAnswer, ClientError> {
        self.call(
            &Target::LeaseTake,
            Some(body(request, &self.socket)?),
            LEASE_WAIT,
        )
    }

    pub fn lease_renew(&self) -> Result<LeaseAnswer, ClientError> {
        self.call(&Target::LeaseRenew, None, LEASE_WAIT)
    }

    pub fn lease_release(&self, request: &LeaseReleaseRequest) -> Result<LeaseAnswer, ClientError> {
        self.call(
            &Target::LeaseRelease,
            Some(body(request, &self.socket)?),
            LEASE_WAIT,
        )
    }

    pub fn lease_anchor(&self, request: &LeaseAnchorRequest) -> Result<LeaseAnswer, ClientError> {
        self.call(
            &Target::LeaseAnchor,
            Some(body(request, &self.socket)?),
            LEASE_WAIT,
        )
    }

    pub fn post(&self, request: &PostRequest) -> Result<PostAnswer, ClientError> {
        let wait = post_wait(request.release);
        self.call(&Target::Post, Some(body(request, &self.socket)?), wait)
    }

    pub fn list_inbox(&self) -> Result<InboxAnswer, ClientError> {
        self.call(&Target::ListInbox, None, INBOX_WAIT)
    }

    pub fn queue(&self) -> Result<QueueAnswer, ClientError> {
        self.call(&Target::Queue, None, QUEUE_WAIT)
    }

    pub fn queue_propose(
        &self,
        request: &QueueProposeRequest,
    ) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::QueuePropose,
            Some(body(request, &self.socket)?),
            QUEUE_CHANGE_WAIT,
        )
    }

    pub fn queue_amend(
        &self,
        request: &QueueAmendRequest,
    ) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::QueueAmend,
            Some(body(request, &self.socket)?),
            QUEUE_CHANGE_WAIT,
        )
    }

    pub fn queue_ready(
        &self,
        request: &QueueReadyRequest,
    ) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::QueueReady,
            Some(body(request, &self.socket)?),
            QUEUE_CHANGE_WAIT,
        )
    }

    pub fn queue_approve(
        &self,
        request: &QueueApproveRequest,
    ) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::QueueApprove,
            Some(body(request, &self.socket)?),
            QUEUE_APPROVE_WAIT,
        )
    }

    pub fn queue_drop(&self, request: &QueueDropRequest) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::QueueDrop,
            Some(body(request, &self.socket)?),
            QUEUE_CHANGE_WAIT,
        )
    }

    pub fn queue_take(&self, request: &QueueTakeRequest) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::QueueTake,
            Some(body(request, &self.socket)?),
            QUEUE_CHANGE_WAIT,
        )
    }

    pub fn queue_set(&self, request: &QueueSetRequest) -> Result<QueueChangeAnswer, ClientError> {
        self.call(
            &Target::QueueSet,
            Some(body(request, &self.socket)?),
            QUEUE_CHANGE_WAIT,
        )
    }

    pub fn queue_tidy(&self) -> Result<QueueChangeAnswer, ClientError> {
        self.call(&Target::QueueTidy, None, QUEUE_CHANGE_WAIT)
    }

    pub fn queue_import(&self) -> Result<QueueChangeAnswer, ClientError> {
        self.call(&Target::QueueImport, None, QUEUE_IMPORT_WAIT)
    }

    pub fn findings_record(
        &self,
        request: &FindingsRecordRequest,
    ) -> Result<FindingsRecordAnswer, ClientError> {
        self.call(
            &Target::FindingsRecord,
            Some(body(request, &self.socket)?),
            FINDINGS_WAIT,
        )
    }

    pub fn findings_triage(
        &self,
        request: &FindingsTriageRequest,
    ) -> Result<FindingsTriageAnswer, ClientError> {
        self.call(
            &Target::FindingsTriage,
            Some(body(request, &self.socket)?),
            FINDINGS_WAIT,
        )
    }

    pub fn findings_list(&self) -> Result<FindingsListAnswer, ClientError> {
        self.call(&Target::FindingsList, None, QUEUE_WAIT)
    }

    pub fn findings_numbers(
        &self,
        query: &FindingsNumbersQuery,
    ) -> Result<FindingsNumbersAnswer, ClientError> {
        self.call_at(
            &Target::FindingsNumbers,
            &query.to_query(),
            None,
            QUEUE_WAIT,
        )
    }

    pub fn consult_record(
        &self,
        request: &ConsultRecordRequest,
    ) -> Result<ConsultRecordAnswer, ClientError> {
        self.call(
            &Target::ConsultRecord,
            Some(body(request, &self.socket)?),
            CONSULT_WAIT,
        )
    }

    pub fn decider_score(
        &self,
        request: &DeciderScoreRequest,
    ) -> Result<DeciderScoreAnswer, ClientError> {
        self.call(
            &Target::DeciderScore,
            Some(body(request, &self.socket)?),
            CONSULT_WAIT,
        )
    }

    pub fn decider_packet(
        &self,
        request: &DeciderPacketRequest,
    ) -> Result<DeciderPacketAnswer, ClientError> {
        self.call(
            &Target::DeciderPacket,
            Some(body(request, &self.socket)?),
            CONSULT_WAIT,
        )
    }

    pub fn consult_check(
        &self,
        request: &ConsultCheckRequest,
    ) -> Result<ConsultCheckAnswer, ClientError> {
        self.call(
            &Target::ConsultCheck,
            Some(body(request, &self.socket)?),
            CONSULT_WAIT,
        )
    }

    pub fn consult_list(&self, query: &ConsultListQuery) -> Result<ConsultListAnswer, ClientError> {
        self.call_at(&Target::ConsultList, &query.to_query(), None, QUEUE_WAIT)
    }

    pub fn post_inbox(&self, request: &PostInboxRequest) -> Result<PostInboxAnswer, ClientError> {
        self.call(
            &Target::PostInbox,
            Some(body(request, &self.socket)?),
            POST_INBOX_WAIT,
        )
    }

    pub fn notice_judge(
        &self,
        request: &NoticeJudgeRequest,
    ) -> Result<NoticeJudgeAnswer, ClientError> {
        self.call(
            &Target::NoticeJudge,
            Some(body(request, &self.socket)?),
            NOTICE_JUDGE_WAIT,
        )
    }

    pub fn notice_list(&self) -> Result<NoticeListAnswer, ClientError> {
        self.call(&Target::NoticeList, None, INBOX_WAIT)
    }

    pub fn uptime_status(&self) -> Result<UptimeStatusAnswer, ClientError> {
        self.call(&Target::UptimeStatus, None, INBOX_WAIT)
    }

    pub fn uptime_run(&self) -> Result<UptimeRunAnswer, ClientError> {
        self.call(&Target::UptimeRun, Some(Vec::new()), UPTIME_RUN_WAIT)
    }

    pub fn adopt_inbox(&self) -> Result<AdoptInboxAnswer, ClientError> {
        self.call(&Target::AdoptInbox, Some(Vec::new()), INBOX_WAIT)
    }

    pub fn ask(&self, request: &AskRequest) -> Result<AskAnswer, ClientError> {
        self.call(&Target::Ask, Some(body(request, &self.socket)?), ASK_WAIT)
    }

    pub fn memory_collect(
        &self,
        request: &MemoryCollectRequest,
    ) -> Result<MemoryCollectAnswer, ClientError> {
        self.call(
            &Target::MemoryCollect,
            Some(body(request, &self.socket)?),
            MEMORY_WAIT,
        )
    }

    pub fn memory_list(&self) -> Result<MemoryListAnswer, ClientError> {
        self.call(&Target::MemoryList, None, MEMORY_WAIT)
    }

    pub fn memory_due(&self, query: &MemoryDueQuery) -> Result<MemoryDueAnswer, ClientError> {
        self.call_at(&Target::MemoryDue, &query.to_query(), None, MEMORY_WAIT)
    }

    pub fn memory_approve(
        &self,
        request: &MemoryApproveRequest,
    ) -> Result<MemoryApproveAnswer, ClientError> {
        self.call(
            &Target::MemoryApprove,
            Some(body(request, &self.socket)?),
            MEMORY_WAIT,
        )
    }

    pub fn memory_drop(
        &self,
        request: &MemoryDropRequest,
    ) -> Result<MemoryDropAnswer, ClientError> {
        self.call(
            &Target::MemoryDrop,
            Some(body(request, &self.socket)?),
            MEMORY_WAIT,
        )
    }

    pub fn memory_regroup(
        &self,
        request: &MemoryRegroupRequest,
    ) -> Result<MemoryRegroupAnswer, ClientError> {
        self.call(
            &Target::MemoryRegroup,
            Some(body(request, &self.socket)?),
            MEMORY_WAIT,
        )
    }

    pub fn memory_revise(
        &self,
        request: &MemoryReviseRequest,
    ) -> Result<MemoryReviseAnswer, ClientError> {
        self.call(
            &Target::MemoryRevise,
            Some(body(request, &self.socket)?),
            MEMORY_WAIT,
        )
    }

    pub fn memory_ticket(
        &self,
        request: &MemoryTicketRequest,
    ) -> Result<MemoryTicketAnswer, ClientError> {
        self.call(
            &Target::MemoryTicket,
            Some(body(request, &self.socket)?),
            MEMORY_WAIT,
        )
    }

    pub fn zone_set(&self, request: &ZoneSetRequest) -> Result<ZoneSetAnswer, ClientError> {
        self.call(
            &Target::ZoneSet,
            Some(body(request, &self.socket)?),
            ZONE_WAIT,
        )
    }

    pub fn day_list(&self) -> Result<DayAnswer, ClientError> {
        self.call(&Target::DayList, None, DAY_WAIT)
    }

    pub fn day_add(&self, request: &DayAddRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::DayAdd,
            Some(body(request, &self.socket)?),
            DAY_WAIT,
        )
    }

    pub fn day_done(&self, request: &DayNumberRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::DayDone,
            Some(body(request, &self.socket)?),
            DAY_WAIT,
        )
    }

    pub fn day_keep(&self, request: &DayNumberRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::DayKeep,
            Some(body(request, &self.socket)?),
            DAY_WAIT,
        )
    }

    pub fn day_drop(&self, request: &DayNumberRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::DayDrop,
            Some(body(request, &self.socket)?),
            DAY_WAIT,
        )
    }

    pub fn day_date(&self, request: &DayDateRequest) -> Result<DayAnswer, ClientError> {
        self.call(
            &Target::DayDate,
            Some(body(request, &self.socket)?),
            DAY_WAIT,
        )
    }

    pub fn owe_list(&self) -> Result<OweListAnswer, ClientError> {
        self.call(&Target::OweList, None, OWE_WAIT)
    }

    pub fn owe_add(&self, request: &OweAddRequest) -> Result<OweAddAnswer, ClientError> {
        self.call(
            &Target::OweAdd,
            Some(body(request, &self.socket)?),
            OWE_WAIT,
        )
    }

    pub fn owe_done(&self, request: &OweDoneRequest) -> Result<OweDoneAnswer, ClientError> {
        self.call(
            &Target::OweDone,
            Some(body(request, &self.socket)?),
            OWE_WAIT,
        )
    }

    pub fn owe_renew(&self, request: &OweRenewRequest) -> Result<OweRenewAnswer, ClientError> {
        self.call(
            &Target::OweRenew,
            Some(body(request, &self.socket)?),
            OWE_WAIT,
        )
    }

    pub fn preference_propose(
        &self,
        request: &PreferenceProposeRequest,
    ) -> Result<PreferenceProposeAnswer, ClientError> {
        self.call(
            &Target::PreferencePropose,
            Some(body(request, &self.socket)?),
            PREFERENCE_PROPOSE_WAIT,
        )
    }

    pub fn preference_settle(
        &self,
        request: &PreferenceSettleRequest,
    ) -> Result<PreferenceSettleAnswer, ClientError> {
        self.call(
            &Target::PreferenceSettle,
            Some(body(request, &self.socket)?),
            ANSWER_ASK_WAIT,
        )
    }

    pub fn preference_list(&self) -> Result<PreferenceListAnswer, ClientError> {
        self.call(&Target::PreferenceList, None, MEMORY_WAIT)
    }

    pub fn answer_ask(&self, request: &AnswerAskRequest) -> Result<AnswerAskAnswer, ClientError> {
        self.call(
            &Target::AnswerAsk,
            Some(body(request, &self.socket)?),
            ANSWER_ASK_WAIT,
        )
    }

    pub fn read_word(&self, request: &ReadWordRequest) -> Result<ReadWordAnswer, ClientError> {
        self.call(
            &Target::ReadWord,
            Some(body(request, &self.socket)?),
            WORD_WAIT,
        )
    }

    pub fn log_word(&self, request: &LogWordRequest) -> Result<LogWordAnswer, ClientError> {
        self.call(
            &Target::LogWord,
            Some(body(request, &self.socket)?),
            WORD_WAIT,
        )
    }

    pub fn conversation_open(
        &self,
        request: &ConversationOpenRequest,
    ) -> Result<ConversationOpenAnswer, ClientError> {
        self.call(
            &Target::ConversationOpen,
            Some(body(request, &self.socket)?),
            OPENING_WAIT,
        )
    }

    pub fn conversation_archive(
        &self,
        request: &ConversationArchiveRequest,
    ) -> Result<ConversationArchiveAnswer, ClientError> {
        self.call(
            &Target::ConversationArchive,
            Some(body(request, &self.socket)?),
            CONVERSATION_WAIT,
        )
    }

    pub fn door_result(
        &self,
        id: &str,
        result: &DoorJobResult,
    ) -> Result<DoorResultAnswer, ClientError> {
        let target = Target::DoorResult { id: id.to_owned() };
        self.call(&target, Some(body(result, &self.socket)?), ANSWER_WAIT)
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
        wait: Duration,
    ) -> Result<T, ClientError> {
        self.call_at(target, "", body, wait)
    }

    fn call_at<T: DeserializeOwned>(
        &self,
        target: &Target,
        query: &str,
        body: Option<Vec<u8>>,
        wait: Duration,
    ) -> Result<T, ClientError> {
        self.runtime
            .block_on(exchange(
                &self.socket,
                self.token.as_deref(),
                target,
                query,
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
            Some(after) => format!("{}?after={after}", Target::Events.path()),
            None => Target::Events.path(),
        };
        let (response, driver) = send(socket, token, hyper::Method::GET, &path, None).await?;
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

fn no_answer(wait: Duration) -> Failure {
    Failure::Unreachable(format!("no answer within {} seconds", seconds(wait)))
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
    let (response, driver) = send(
        socket,
        token,
        method,
        &format!("{}{query}", target.path()),
        body,
    )
    .await?;
    let status = response.status();
    let bytes = collect(response).await;
    driver.abort();
    Ok((status, bytes?))
}

async fn send(
    socket: &Path,
    token: Option<&str>,
    method: hyper::Method,
    path: &str,
    body: Option<Vec<u8>>,
) -> Result<(Response<Incoming>, JoinHandle<()>), Failure> {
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
    let driver = tokio::spawn(async move {
        let _ended = connection.await;
    });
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
    let response = sender.send_request(request).await.map_err(|cause| {
        driver.abort();
        Failure::Unreachable(cause.to_string())
    })?;
    Ok((response, driver))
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

    use super::{
        ASK_WAIT, CONVERSATION_WAIT, OPENING_WAIT, POST_WAIT, WORD_WAIT, post_wait, seconds,
    };

    #[test]
    fn a_wait_is_named_in_whole_seconds_or_to_the_millisecond() {
        assert_eq!(seconds(Duration::from_secs(30)), "30");
        assert_eq!(seconds(Duration::from_micros(30_000_400)), "30");
        assert_eq!(seconds(Duration::from_millis(2_996)), "2.996");
    }

    #[test]
    fn a_wait_that_holds_door_jobs_gives_each_its_deadline_and_5_seconds_more() {
        assert_eq!(POST_WAIT.as_secs(), 245);
        assert_eq!(ASK_WAIT.as_secs(), 310);
        assert_eq!(CONVERSATION_WAIT.as_secs(), 125);
        assert_eq!(OPENING_WAIT.as_secs(), 145);
        assert_eq!(WORD_WAIT.as_secs(), 125);
    }

    #[test]
    fn a_release_line_waits_for_teamds_lease_reading_too() {
        assert_eq!(post_wait(false), POST_WAIT);
        assert_eq!(post_wait(true).as_secs(), 365);
    }
}
