use serde_json::{Map, Value};

use super::line::written_fields;
use super::{
    Blocked, BranchRenamed, Denied, Done, EventKind, Failed, GateRun, Injection, NewEvent, Paused,
    Pr, Question, ReportKind, Review, TicketDone,
};
use crate::contract::{
    CONTRACT, REPORT_FIELDS, REPORT_ID_FIELD, REPORT_KIND_FIELD, REPORT_SESSION_FIELD,
};
use crate::error::Error;
use crate::ids::{TaskId, Ts};

const HEADER: [&str; 3] = ["ts", "task", "event"];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReportStamp {
    id: String,
    kind: String,
    session: String,
}

impl ReportStamp {
    #[must_use]
    pub fn new(id: &str, kind: &str, session: &str) -> ReportStamp {
        ReportStamp {
            id: id.to_owned(),
            kind: kind.to_owned(),
            session: session.to_owned(),
        }
    }

    #[must_use]
    pub fn id(&self) -> &str {
        &self.id
    }
}

macro_rules! report_events {
    ($($variant:ident),+ $(,)?) => {
        #[derive(Debug, Clone, PartialEq)]
        pub enum ReportEvent {
            $($variant(Box<$variant>),)+
        }

        impl ReportEvent {
            #[must_use]
            pub fn stamped(self, ts: &Ts, task: &TaskId, stamp: &ReportStamp) -> NewEvent {
                match self {
                    $(ReportEvent::$variant(mut fields) => {
                        fields.report_id = Some(stamp.id.clone());
                        fields.report_kind = Some(ReportKind(stamp.kind.clone()));
                        fields.report_session = Some(stamp.session.clone());
                        NewEvent::new(ts, task, *fields)
                    })+
                }
            }

            fn unstamped(&self) -> EventKind {
                match self {
                    $(ReportEvent::$variant(fields) => EventKind::$variant(fields.clone()),)+
                }
            }

            fn kind(&self) -> &'static str {
                match self {
                    $(ReportEvent::$variant(_) => $variant::KIND,)+
                }
            }
        }

        $(
            impl From<$variant> for Reported {
                fn from(fields: $variant) -> Reported {
                    Reported::Typed(ReportEvent::$variant(Box::new(fields)))
                }
            }
        )+
    };
}

report_events!(
    Blocked,
    BranchRenamed,
    Denied,
    Done,
    Failed,
    Injection,
    Paused,
    Pr,
    Question,
    TicketDone,
);

#[derive(Debug, Clone, PartialEq)]
pub enum Reported {
    Typed(ReportEvent),
    Gate(GatePairs),
}

impl Reported {
    #[must_use]
    pub fn kind(&self) -> &'static str {
        match self {
            Reported::Typed(event) => event.kind(),
            Reported::Gate(_) => GateRun::KIND,
        }
    }

    pub fn fields(&self) -> Result<Map<String, Value>, Error> {
        match self {
            Reported::Typed(event) => written_fields(&event.unstamped()),
            Reported::Gate(pairs) => Ok(pairs.0.clone()),
        }
    }
}

impl From<GatePairs> for Reported {
    fn from(pairs: GatePairs) -> Reported {
        Reported::Gate(pairs)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct GatePairs(Map<String, Value>);

impl GatePairs {
    pub fn read(pairs: Map<String, Value>) -> Result<GatePairs, Vec<String>> {
        let mut line = pairs.clone();
        line.insert("event".to_owned(), Value::from(GateRun::KIND));
        let problems = CONTRACT.kind_problems(&Value::Object(line), false);
        if problems.is_empty() {
            Ok(GatePairs(pairs))
        } else {
            Err(problems)
        }
    }

    #[must_use]
    pub fn given(self, ts: &Ts, task: &TaskId, stamp: &ReportStamp) -> Value {
        let mut line = Map::new();
        line.insert("ts".to_owned(), Value::from(ts.as_str()));
        line.insert("task".to_owned(), Value::from(task.as_str()));
        line.insert("event".to_owned(), Value::from(GateRun::KIND));
        line.extend(self.0.into_iter().filter(|(key, _)| {
            !HEADER.contains(&key.as_str()) && !REPORT_FIELDS.iter().any(|(name, _)| name == key)
        }));
        for (name, value) in [
            (REPORT_ID_FIELD.0, &stamp.id),
            (REPORT_KIND_FIELD.0, &stamp.kind),
            (REPORT_SESSION_FIELD.0, &stamp.session),
        ] {
            line.insert(name.to_owned(), Value::from(value.as_str()));
        }
        Value::Object(line)
    }
}

impl Review {
    pub fn recorded(self) -> Result<Map<String, Value>, Error> {
        written_fields(&EventKind::from(self))
    }

    #[must_use]
    pub fn pending(task: &str, recorded: &Map<String, Value>) -> Value {
        let mut line = Map::new();
        line.insert("task".to_owned(), Value::from(task));
        line.insert("event".to_owned(), Value::from(Review::KIND));
        line.extend(recorded.clone());
        Value::Object(line)
    }
}
