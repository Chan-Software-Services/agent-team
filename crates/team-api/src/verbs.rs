use std::fmt;

use team_model::authority::Verb;
use team_model::ids::TaskId;
use team_model::report::is_report_id;

pub const EVENTS_PATH: &str = "/v1/events";

const HELLO: &str = "/v1/hello";
const APPEND: &str = "/v1/ledger/append";
const STATUS: &str = "/v1/status";
const SESSIONS: &str = "/v1/sessions";
const REPORT: &str = "/v1/reports";
const REPORTS: &str = "/v1/reports/";
const REPORT_SHOW: &str = "/v1/reports/{task}/{id}";
const UPTAKE: &str = "/v1/uptake";
const LEASE_STATUS: &str = "/v1/lease/status";
const LEASE_CHECK: &str = "/v1/lease/check";
const LEASE_TAKE: &str = "/v1/lease/take";
const LEASE_RENEW: &str = "/v1/lease/renew";
const LEASE_RELEASE: &str = "/v1/lease/release";
const LEASE_ANCHOR: &str = "/v1/lease/anchor";
const DOOR_JOBS: &str = "/v1/door/jobs/";
const DOOR_RESULT: &str = "/v1/door/jobs/{id}";
const POST: &str = "/v1/posts";
const CONVERSATION_OPEN: &str = "/v1/conversations/open";
const CONVERSATION_ARCHIVE: &str = "/v1/conversations/archive";
const ASK: &str = "/v1/asks";
const ANSWER_ASK: &str = "/v1/answers";
const READ_WORD: &str = "/v1/words/read";
const LOG_WORD: &str = "/v1/words/log";
const LIST_INBOX: &str = "/v1/inbox";
const ADOPT_INBOX: &str = "/v1/inbox/adopt";
const POST_INBOX: &str = "/v1/inbox/post";
const OWE_ADD: &str = "/v1/owes";
const OWE_DONE: &str = "/v1/owes/done";
const OWE_RENEW: &str = "/v1/owes/renew";
const NOTICE_JUDGE: &str = "/v1/notices/judge";
const NOTICE_LIST: &str = "/v1/notices";
const UPTIME_STATUS: &str = "/v1/uptime";
const UPTIME_RUN: &str = "/v1/uptime/run";

#[must_use]
pub fn route(verb: Verb) -> (Method, &'static str) {
    match verb {
        Verb::Hello => (Method::Get, HELLO),
        Verb::Append => (Method::Post, APPEND),
        Verb::Status => (Method::Get, STATUS),
        Verb::Sessions => (Method::Get, SESSIONS),
        Verb::ReportShow => (Method::Get, REPORT_SHOW),
        Verb::Uptake => (Method::Post, UPTAKE),
        Verb::Report => (Method::Post, REPORT),
        Verb::LeaseStatus => (Method::Get, LEASE_STATUS),
        Verb::LeaseCheck => (Method::Get, LEASE_CHECK),
        Verb::LeaseTake => (Method::Post, LEASE_TAKE),
        Verb::LeaseRenew => (Method::Post, LEASE_RENEW),
        Verb::LeaseRelease => (Method::Post, LEASE_RELEASE),
        Verb::LeaseAnchor => (Method::Post, LEASE_ANCHOR),
        Verb::Events => (Method::Get, EVENTS_PATH),
        Verb::DoorResult => (Method::Post, DOOR_RESULT),
        Verb::Post => (Method::Post, POST),
        Verb::ConversationOpen => (Method::Post, CONVERSATION_OPEN),
        Verb::ConversationArchive => (Method::Post, CONVERSATION_ARCHIVE),
        Verb::Ask => (Method::Post, ASK),
        Verb::AnswerAsk => (Method::Post, ANSWER_ASK),
        Verb::ReadWord => (Method::Post, READ_WORD),
        Verb::LogWord => (Method::Post, LOG_WORD),
        Verb::ListInbox => (Method::Get, LIST_INBOX),
        Verb::AdoptInbox => (Method::Post, ADOPT_INBOX),
        Verb::PostInbox => (Method::Post, POST_INBOX),
        Verb::OweAdd => (Method::Post, OWE_ADD),
        Verb::OweDone => (Method::Post, OWE_DONE),
        Verb::OweRenew => (Method::Post, OWE_RENEW),
        Verb::NoticeJudge => (Method::Post, NOTICE_JUDGE),
        Verb::NoticeList => (Method::Get, NOTICE_LIST),
        Verb::UptimeStatus => (Method::Get, UPTIME_STATUS),
        Verb::UptimeRun => (Method::Post, UPTIME_RUN),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Method {
    Get,
    Post,
}

impl Method {
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Method::Get => "GET",
            Method::Post => "POST",
        }
    }

    #[must_use]
    pub fn from_wire(text: &str) -> Option<Method> {
        [Method::Get, Method::Post]
            .into_iter()
            .find(|method| method.as_str() == text)
    }
}

impl fmt::Display for Method {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    Hello,
    Append,
    Status,
    Sessions,
    ReportShow { task: TaskId, id: String },
    Uptake,
    Report,
    LeaseStatus,
    LeaseCheck,
    LeaseTake,
    LeaseRenew,
    LeaseRelease,
    LeaseAnchor,
    Events,
    DoorResult { id: String },
    Post,
    ConversationOpen,
    ConversationArchive,
    Ask,
    AnswerAsk,
    ReadWord,
    LogWord,
    ListInbox,
    AdoptInbox,
    PostInbox,
    OweAdd,
    OweDone,
    OweRenew,
    NoticeJudge,
    NoticeList,
    UptimeStatus,
    UptimeRun,
}

impl Target {
    #[must_use]
    pub fn verb(&self) -> Verb {
        match self {
            Target::Hello => Verb::Hello,
            Target::Append => Verb::Append,
            Target::Status => Verb::Status,
            Target::Sessions => Verb::Sessions,
            Target::ReportShow { .. } => Verb::ReportShow,
            Target::Uptake => Verb::Uptake,
            Target::Report => Verb::Report,
            Target::LeaseStatus => Verb::LeaseStatus,
            Target::LeaseCheck => Verb::LeaseCheck,
            Target::LeaseTake => Verb::LeaseTake,
            Target::LeaseRenew => Verb::LeaseRenew,
            Target::LeaseRelease => Verb::LeaseRelease,
            Target::LeaseAnchor => Verb::LeaseAnchor,
            Target::Events => Verb::Events,
            Target::DoorResult { .. } => Verb::DoorResult,
            Target::Post => Verb::Post,
            Target::ConversationOpen => Verb::ConversationOpen,
            Target::ConversationArchive => Verb::ConversationArchive,
            Target::Ask => Verb::Ask,
            Target::AnswerAsk => Verb::AnswerAsk,
            Target::ReadWord => Verb::ReadWord,
            Target::LogWord => Verb::LogWord,
            Target::ListInbox => Verb::ListInbox,
            Target::AdoptInbox => Verb::AdoptInbox,
            Target::PostInbox => Verb::PostInbox,
            Target::OweAdd => Verb::OweAdd,
            Target::OweDone => Verb::OweDone,
            Target::OweRenew => Verb::OweRenew,
            Target::NoticeJudge => Verb::NoticeJudge,
            Target::NoticeList => Verb::NoticeList,
            Target::UptimeStatus => Verb::UptimeStatus,
            Target::UptimeRun => Verb::UptimeRun,
        }
    }

    #[must_use]
    pub fn method(&self) -> Method {
        route(self.verb()).0
    }

    #[must_use]
    pub fn path(&self) -> String {
        match self {
            Target::ReportShow { task, id } => format!("{REPORTS}{task}/{id}"),
            Target::DoorResult { id } => format!("{DOOR_JOBS}{id}"),
            Target::Hello
            | Target::Append
            | Target::Status
            | Target::Sessions
            | Target::Uptake
            | Target::Report
            | Target::LeaseStatus
            | Target::LeaseCheck
            | Target::LeaseTake
            | Target::LeaseRenew
            | Target::LeaseRelease
            | Target::LeaseAnchor
            | Target::Events
            | Target::Post
            | Target::ConversationOpen
            | Target::ConversationArchive
            | Target::Ask
            | Target::AnswerAsk
            | Target::ReadWord
            | Target::LogWord
            | Target::ListInbox
            | Target::AdoptInbox
            | Target::PostInbox
            | Target::OweAdd
            | Target::OweDone
            | Target::OweRenew
            | Target::NoticeJudge
            | Target::NoticeList
            | Target::UptimeStatus
            | Target::UptimeRun => route(self.verb()).1.to_owned(),
        }
    }

    #[must_use]
    pub fn parse(method: Method, path: &str) -> Option<Target> {
        let target = match path {
            HELLO => Target::Hello,
            APPEND => Target::Append,
            STATUS => Target::Status,
            SESSIONS => Target::Sessions,
            UPTAKE => Target::Uptake,
            REPORT => Target::Report,
            LEASE_STATUS => Target::LeaseStatus,
            LEASE_CHECK => Target::LeaseCheck,
            LEASE_TAKE => Target::LeaseTake,
            LEASE_RENEW => Target::LeaseRenew,
            LEASE_RELEASE => Target::LeaseRelease,
            LEASE_ANCHOR => Target::LeaseAnchor,
            EVENTS_PATH => Target::Events,
            POST => Target::Post,
            CONVERSATION_OPEN => Target::ConversationOpen,
            CONVERSATION_ARCHIVE => Target::ConversationArchive,
            ASK => Target::Ask,
            ANSWER_ASK => Target::AnswerAsk,
            READ_WORD => Target::ReadWord,
            LOG_WORD => Target::LogWord,
            LIST_INBOX => Target::ListInbox,
            ADOPT_INBOX => Target::AdoptInbox,
            POST_INBOX => Target::PostInbox,
            OWE_ADD => Target::OweAdd,
            OWE_DONE => Target::OweDone,
            OWE_RENEW => Target::OweRenew,
            NOTICE_JUDGE => Target::NoticeJudge,
            NOTICE_LIST => Target::NoticeList,
            UPTIME_STATUS => Target::UptimeStatus,
            UPTIME_RUN => Target::UptimeRun,
            other => report(other).or_else(|| door_result(other))?,
        };
        (target.method() == method).then_some(target)
    }
}

fn report(path: &str) -> Option<Target> {
    let (task, id) = path.strip_prefix(REPORTS)?.split_once('/')?;
    let task = TaskId::new(task).ok().filter(|task| !task.is_team())?;
    is_report_id(id).then(|| Target::ReportShow {
        task,
        id: id.to_owned(),
    })
}

fn door_result(path: &str) -> Option<Target> {
    let id = path.strip_prefix(DOOR_JOBS)?;
    (!id.is_empty()
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-'))
    .then(|| Target::DoorResult { id: id.to_owned() })
}
