use std::fmt;

use team_model::authority::Verb;
use team_model::ids::TaskId;

pub const EVENTS_PATH: &str = "/v1/events";

const HELLO: &str = "/v1/hello";
const APPEND: &str = "/v1/ledger/append";
const STATUS: &str = "/v1/status";
const SESSIONS: &str = "/v1/sessions";
const REPORTS: &str = "/v1/reports/";
const REPORT_SHOW: &str = "/v1/reports/{task}/{id}";

#[must_use]
pub fn route(verb: Verb) -> (Method, &'static str) {
    match verb {
        Verb::Hello => (Method::Get, HELLO),
        Verb::Append => (Method::Post, APPEND),
        Verb::Status => (Method::Get, STATUS),
        Verb::Sessions => (Method::Get, SESSIONS),
        Verb::ReportShow => (Method::Get, REPORT_SHOW),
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
        }
    }

    #[must_use]
    pub fn method(&self) -> Method {
        route(self.verb()).0
    }

    #[must_use]
    pub fn path(&self) -> String {
        match self {
            Target::Hello => HELLO.to_owned(),
            Target::Append => APPEND.to_owned(),
            Target::Status => STATUS.to_owned(),
            Target::Sessions => SESSIONS.to_owned(),
            Target::ReportShow { task, id } => format!("{REPORTS}{task}/{id}"),
        }
    }

    #[must_use]
    pub fn parse(method: Method, path: &str) -> Option<Target> {
        let target = match path {
            HELLO => Target::Hello,
            APPEND => Target::Append,
            STATUS => Target::Status,
            SESSIONS => Target::Sessions,
            other => report(other)?,
        };
        (target.method() == method).then_some(target)
    }
}

fn report(path: &str) -> Option<Target> {
    let (task, id) = path.strip_prefix(REPORTS)?.split_once('/')?;
    let task = TaskId::new(task).ok()?;
    report_id(id).then(|| Target::ReportShow {
        task,
        id: id.to_owned(),
    })
}

fn report_id(id: &str) -> bool {
    !id.is_empty()
        && !id.starts_with('.')
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.'))
}
