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
const OWES: &str = "/v1/owes";
const OWE_DONE: &str = "/v1/owes/done";
const OWE_RENEW: &str = "/v1/owes/renew";
const NOTICE_JUDGE: &str = "/v1/notices/judge";
const NOTICE_LIST: &str = "/v1/notices";
const UPTIME_STATUS: &str = "/v1/uptime";
const UPTIME_RUN: &str = "/v1/uptime/run";
const QUEUE: &str = "/v1/queue";
const QUEUE_PROPOSE: &str = "/v1/queue/propose";
const QUEUE_AMEND: &str = "/v1/queue/amend";
const QUEUE_READY: &str = "/v1/queue/ready";
const QUEUE_APPROVE: &str = "/v1/queue/approve";
const QUEUE_DROP: &str = "/v1/queue/drop";
const QUEUE_TAKE: &str = "/v1/queue/take";
const QUEUE_SET: &str = "/v1/queue/set";
const QUEUE_TIDY: &str = "/v1/queue/tidy";
const QUEUE_IMPORT: &str = "/v1/queue/import";
const FINDINGS_RECORD: &str = "/v1/findings/record";
const FINDINGS_TRIAGE: &str = "/v1/findings/triage";
const FINDINGS_LIST: &str = "/v1/findings";
const FINDINGS_NUMBERS: &str = "/v1/findings/numbers";
const CONSULT_RECORD: &str = "/v1/consults/record";
const CONSULT_LIST: &str = "/v1/consults";
const CONSULT_CHECK: &str = "/v1/consults/check";
const DECIDER_PACKET: &str = "/v1/decider/packet";
const DECIDER_SCORE: &str = "/v1/decider/score";
const MEMORY_COLLECT: &str = "/v1/memory/collect";
const MEMORY_LIST: &str = "/v1/memory";
const MEMORY_DUE: &str = "/v1/memory/due";
const MEMORY_APPROVE: &str = "/v1/memory/approve";
const MEMORY_DROP: &str = "/v1/memory/drop";
const MEMORY_REGROUP: &str = "/v1/memory/regroup";
const MEMORY_REVISE: &str = "/v1/memory/revise";
const MEMORY_TICKET: &str = "/v1/memory/ticket";
const ZONE_SET: &str = "/v1/zone/set";
const DAY_LIST: &str = "/v1/day";
const DAY_ADD: &str = "/v1/day/add";
const DAY_DONE: &str = "/v1/day/done";
const DAY_KEEP: &str = "/v1/day/keep";
const DAY_DROP: &str = "/v1/day/drop";
const DAY_DATE: &str = "/v1/day/date";
const PREFERENCES: &str = "/v1/preferences";
const PREFERENCE_PROPOSE: &str = "/v1/preferences/propose";
const PREFERENCE_SETTLE: &str = "/v1/preferences/settle";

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
        Verb::OweAdd => (Method::Post, OWES),
        Verb::OweDone => (Method::Post, OWE_DONE),
        Verb::OweRenew => (Method::Post, OWE_RENEW),
        Verb::OweList => (Method::Get, OWES),
        Verb::NoticeJudge => (Method::Post, NOTICE_JUDGE),
        Verb::NoticeList => (Method::Get, NOTICE_LIST),
        Verb::UptimeStatus => (Method::Get, UPTIME_STATUS),
        Verb::UptimeRun => (Method::Post, UPTIME_RUN),
        Verb::Queue => (Method::Get, QUEUE),
        Verb::QueuePropose => (Method::Post, QUEUE_PROPOSE),
        Verb::QueueAmend => (Method::Post, QUEUE_AMEND),
        Verb::QueueReady => (Method::Post, QUEUE_READY),
        Verb::QueueApprove => (Method::Post, QUEUE_APPROVE),
        Verb::QueueDrop => (Method::Post, QUEUE_DROP),
        Verb::QueueTake => (Method::Post, QUEUE_TAKE),
        Verb::QueueSet => (Method::Post, QUEUE_SET),
        Verb::QueueTidy => (Method::Post, QUEUE_TIDY),
        Verb::QueueImport => (Method::Post, QUEUE_IMPORT),
        Verb::FindingsRecord => (Method::Post, FINDINGS_RECORD),
        Verb::FindingsTriage => (Method::Post, FINDINGS_TRIAGE),
        Verb::FindingsList => (Method::Get, FINDINGS_LIST),
        Verb::FindingsNumbers => (Method::Get, FINDINGS_NUMBERS),
        Verb::ConsultRecord => (Method::Post, CONSULT_RECORD),
        Verb::ConsultList => (Method::Get, CONSULT_LIST),
        Verb::ConsultCheck => (Method::Post, CONSULT_CHECK),
        Verb::DeciderPacket => (Method::Post, DECIDER_PACKET),
        Verb::DeciderScore => (Method::Post, DECIDER_SCORE),
        Verb::MemoryCollect => (Method::Post, MEMORY_COLLECT),
        Verb::MemoryList => (Method::Get, MEMORY_LIST),
        Verb::MemoryDue => (Method::Get, MEMORY_DUE),
        Verb::MemoryApprove => (Method::Post, MEMORY_APPROVE),
        Verb::MemoryDrop => (Method::Post, MEMORY_DROP),
        Verb::MemoryRegroup => (Method::Post, MEMORY_REGROUP),
        Verb::MemoryRevise => (Method::Post, MEMORY_REVISE),
        Verb::MemoryTicket => (Method::Post, MEMORY_TICKET),
        Verb::ZoneSet => (Method::Post, ZONE_SET),
        Verb::DayList => (Method::Get, DAY_LIST),
        Verb::DayAdd => (Method::Post, DAY_ADD),
        Verb::DayDone => (Method::Post, DAY_DONE),
        Verb::DayKeep => (Method::Post, DAY_KEEP),
        Verb::DayDrop => (Method::Post, DAY_DROP),
        Verb::DayDate => (Method::Post, DAY_DATE),
        Verb::PreferencePropose => (Method::Post, PREFERENCE_PROPOSE),
        Verb::PreferenceSettle => (Method::Post, PREFERENCE_SETTLE),
        Verb::PreferenceList => (Method::Get, PREFERENCES),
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
    OweList,
    NoticeJudge,
    NoticeList,
    UptimeStatus,
    UptimeRun,
    Queue,
    QueuePropose,
    QueueAmend,
    QueueReady,
    QueueApprove,
    QueueDrop,
    QueueTake,
    QueueSet,
    QueueTidy,
    QueueImport,
    FindingsRecord,
    FindingsTriage,
    FindingsList,
    FindingsNumbers,
    ConsultRecord,
    ConsultList,
    ConsultCheck,
    DeciderPacket,
    DeciderScore,
    MemoryCollect,
    MemoryList,
    MemoryDue,
    MemoryApprove,
    MemoryDrop,
    MemoryRegroup,
    MemoryRevise,
    MemoryTicket,
    ZoneSet,
    DayList,
    DayAdd,
    DayDone,
    DayKeep,
    DayDrop,
    DayDate,
    PreferencePropose,
    PreferenceSettle,
    PreferenceList,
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
            Target::OweList => Verb::OweList,
            Target::NoticeJudge => Verb::NoticeJudge,
            Target::NoticeList => Verb::NoticeList,
            Target::UptimeStatus => Verb::UptimeStatus,
            Target::UptimeRun => Verb::UptimeRun,
            Target::Queue => Verb::Queue,
            Target::QueuePropose => Verb::QueuePropose,
            Target::QueueAmend => Verb::QueueAmend,
            Target::QueueReady => Verb::QueueReady,
            Target::QueueApprove => Verb::QueueApprove,
            Target::QueueDrop => Verb::QueueDrop,
            Target::QueueTake => Verb::QueueTake,
            Target::QueueSet => Verb::QueueSet,
            Target::QueueTidy => Verb::QueueTidy,
            Target::QueueImport => Verb::QueueImport,
            Target::FindingsRecord => Verb::FindingsRecord,
            Target::FindingsTriage => Verb::FindingsTriage,
            Target::FindingsList => Verb::FindingsList,
            Target::FindingsNumbers => Verb::FindingsNumbers,
            Target::ConsultRecord => Verb::ConsultRecord,
            Target::ConsultList => Verb::ConsultList,
            Target::ConsultCheck => Verb::ConsultCheck,
            Target::DeciderPacket => Verb::DeciderPacket,
            Target::DeciderScore => Verb::DeciderScore,
            Target::MemoryCollect => Verb::MemoryCollect,
            Target::MemoryList => Verb::MemoryList,
            Target::MemoryDue => Verb::MemoryDue,
            Target::MemoryApprove => Verb::MemoryApprove,
            Target::MemoryDrop => Verb::MemoryDrop,
            Target::MemoryRegroup => Verb::MemoryRegroup,
            Target::MemoryRevise => Verb::MemoryRevise,
            Target::MemoryTicket => Verb::MemoryTicket,
            Target::ZoneSet => Verb::ZoneSet,
            Target::DayList => Verb::DayList,
            Target::DayAdd => Verb::DayAdd,
            Target::DayDone => Verb::DayDone,
            Target::DayKeep => Verb::DayKeep,
            Target::DayDrop => Verb::DayDrop,
            Target::DayDate => Verb::DayDate,
            Target::PreferencePropose => Verb::PreferencePropose,
            Target::PreferenceSettle => Verb::PreferenceSettle,
            Target::PreferenceList => Verb::PreferenceList,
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
            | Target::OweList
            | Target::NoticeJudge
            | Target::NoticeList
            | Target::UptimeStatus
            | Target::UptimeRun
            | Target::Queue
            | Target::QueuePropose
            | Target::QueueAmend
            | Target::QueueReady
            | Target::QueueApprove
            | Target::QueueDrop
            | Target::QueueTake
            | Target::QueueSet
            | Target::QueueTidy
            | Target::QueueImport
            | Target::FindingsRecord
            | Target::FindingsTriage
            | Target::FindingsList
            | Target::FindingsNumbers
            | Target::ConsultRecord
            | Target::ConsultList
            | Target::ConsultCheck
            | Target::DeciderPacket
            | Target::DeciderScore
            | Target::MemoryCollect
            | Target::MemoryList
            | Target::MemoryDue
            | Target::MemoryApprove
            | Target::MemoryDrop
            | Target::MemoryRegroup
            | Target::MemoryRevise
            | Target::MemoryTicket
            | Target::ZoneSet
            | Target::DayList
            | Target::DayAdd
            | Target::DayDone
            | Target::DayKeep
            | Target::DayDrop
            | Target::DayDate
            | Target::PreferencePropose
            | Target::PreferenceSettle
            | Target::PreferenceList => route(self.verb()).1.to_owned(),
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
            OWES if method == Method::Get => Target::OweList,
            OWES => Target::OweAdd,
            OWE_DONE => Target::OweDone,
            OWE_RENEW => Target::OweRenew,
            NOTICE_JUDGE => Target::NoticeJudge,
            NOTICE_LIST => Target::NoticeList,
            UPTIME_STATUS => Target::UptimeStatus,
            UPTIME_RUN => Target::UptimeRun,
            QUEUE => Target::Queue,
            QUEUE_PROPOSE => Target::QueuePropose,
            QUEUE_AMEND => Target::QueueAmend,
            QUEUE_READY => Target::QueueReady,
            QUEUE_APPROVE => Target::QueueApprove,
            QUEUE_DROP => Target::QueueDrop,
            QUEUE_TAKE => Target::QueueTake,
            QUEUE_SET => Target::QueueSet,
            QUEUE_TIDY => Target::QueueTidy,
            QUEUE_IMPORT => Target::QueueImport,
            FINDINGS_RECORD => Target::FindingsRecord,
            FINDINGS_TRIAGE => Target::FindingsTriage,
            FINDINGS_LIST => Target::FindingsList,
            FINDINGS_NUMBERS => Target::FindingsNumbers,
            CONSULT_RECORD => Target::ConsultRecord,
            CONSULT_LIST => Target::ConsultList,
            CONSULT_CHECK => Target::ConsultCheck,
            DECIDER_PACKET => Target::DeciderPacket,
            DECIDER_SCORE => Target::DeciderScore,
            MEMORY_COLLECT => Target::MemoryCollect,
            MEMORY_LIST => Target::MemoryList,
            MEMORY_DUE => Target::MemoryDue,
            MEMORY_APPROVE => Target::MemoryApprove,
            MEMORY_DROP => Target::MemoryDrop,
            MEMORY_REGROUP => Target::MemoryRegroup,
            MEMORY_REVISE => Target::MemoryRevise,
            MEMORY_TICKET => Target::MemoryTicket,
            ZONE_SET => Target::ZoneSet,
            DAY_LIST => Target::DayList,
            DAY_ADD => Target::DayAdd,
            DAY_DONE => Target::DayDone,
            DAY_KEEP => Target::DayKeep,
            DAY_DROP => Target::DayDrop,
            DAY_DATE => Target::DayDate,
            PREFERENCES => Target::PreferenceList,
            PREFERENCE_PROPOSE => Target::PreferencePropose,
            PREFERENCE_SETTLE => Target::PreferenceSettle,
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
