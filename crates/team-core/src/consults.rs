use team_model::event::{Event, EventKind};
use team_model::ids::{BodyHash, TaskId, Ts};

/// One `consulted` line, as the ledger holds it: no packet or verdict text, only the facts of decision 15.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Line {
    pub ts: Ts,
    pub task: TaskId,
    pub recorded: bool,
    pub mode: String,
    pub session: String,
    pub role: Option<String>,
    pub model: Option<String>,
    pub agent: Option<String>,
    pub record: Option<BodyHash>,
    pub first: Option<String>,
    pub margin: Option<String>,
    pub stronger: Option<String>,
    pub why: Option<String>,
}

/// Every `consulted` line, oldest first.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Consults {
    lines: Vec<Line>,
}

impl Consults {
    #[must_use]
    pub fn new() -> Consults {
        Consults::default()
    }

    pub fn apply(&mut self, event: &Event) {
        let EventKind::Consulted(consulted) = &event.kind else {
            return;
        };
        self.lines.push(Line {
            ts: event.ts.clone(),
            task: event.task.clone(),
            recorded: consulted.outcome.as_str() == "recorded",
            mode: consulted.mode.as_str().to_owned(),
            session: consulted.session.clone(),
            role: consulted.role.clone(),
            model: consulted.model.clone(),
            agent: consulted.agent.clone(),
            record: consulted.record.clone(),
            first: consulted.first.clone(),
            margin: consulted.margin.map(|margin| margin.as_str().to_owned()),
            stronger: consulted
                .stronger
                .map(|stronger| stronger.as_str().to_owned()),
            why: consulted.why.clone(),
        });
    }

    /// The lines, oldest first.
    #[must_use]
    pub fn lines(&self) -> &[Line] {
        &self.lines
    }
}
