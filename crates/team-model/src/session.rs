use serde::Serialize;

use crate::event::{Event, EventKind, Launch};
use crate::ids::TaskId;
use crate::lifecycle::named;
use crate::role::Role;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SessionRef<'a>(&'a str);

impl<'a> SessionRef<'a> {
    pub const PREFIX_FROM: usize = 8;

    #[must_use]
    pub fn new(launch: &'a str) -> SessionRef<'a> {
        SessionRef(launch)
    }

    #[must_use]
    pub fn as_str(&self) -> &'a str {
        self.0
    }

    #[must_use]
    pub fn names(&self, id: &str) -> bool {
        !self.0.is_empty()
            && (self.0 == id
                || (self.0.chars().count() >= SessionRef::PREFIX_FROM && id.starts_with(self.0)))
    }
}

named! {
    SessionLife {
        Launched = "launched",
        Resumed = "resumed",
        Stowed = "stowed",
        Ended = "ended",
    },
    SessionInput {
        Launch = "launch",
        Resume = "resume",
        Stow = "stow",
        Close = "close",
        Supersede = "supersede",
    },
    SessionActivity {
        Busy = "busy",
        Idle = "idle",
        Stalled = "stalled",
        WaitingOnPermission = "waiting-on-permission",
        Gone = "gone",
    },
}

const BRIEF_PREFIX: &str = "brief-";
const RESUME: &str = "resume";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transition {
    pub from: Option<SessionLife>,
    pub input: SessionInput,
    pub to: Option<SessionLife>,
}

const fn row(
    from: Option<SessionLife>,
    input: SessionInput,
    to: Option<SessionLife>,
) -> Transition {
    Transition { from, input, to }
}

const LAUNCHED: Option<SessionLife> = Some(SessionLife::Launched);
const RESUMED: Option<SessionLife> = Some(SessionLife::Resumed);
const STOWED: Option<SessionLife> = Some(SessionLife::Stowed);
const ENDED: Option<SessionLife> = Some(SessionLife::Ended);

pub static TABLE: &[Transition] = &[
    row(None, SessionInput::Launch, LAUNCHED),
    row(None, SessionInput::Resume, RESUMED),
    row(None, SessionInput::Stow, None),
    row(None, SessionInput::Close, None),
    row(None, SessionInput::Supersede, None),
    row(LAUNCHED, SessionInput::Launch, LAUNCHED),
    row(LAUNCHED, SessionInput::Resume, RESUMED),
    row(LAUNCHED, SessionInput::Stow, STOWED),
    row(LAUNCHED, SessionInput::Close, ENDED),
    row(LAUNCHED, SessionInput::Supersede, ENDED),
    row(RESUMED, SessionInput::Launch, LAUNCHED),
    row(RESUMED, SessionInput::Resume, RESUMED),
    row(RESUMED, SessionInput::Stow, STOWED),
    row(RESUMED, SessionInput::Close, ENDED),
    row(RESUMED, SessionInput::Supersede, ENDED),
    row(STOWED, SessionInput::Launch, LAUNCHED),
    row(STOWED, SessionInput::Resume, RESUMED),
    row(STOWED, SessionInput::Stow, STOWED),
    row(STOWED, SessionInput::Close, ENDED),
    row(STOWED, SessionInput::Supersede, ENDED),
    row(ENDED, SessionInput::Launch, LAUNCHED),
    row(ENDED, SessionInput::Resume, RESUMED),
    row(ENDED, SessionInput::Stow, ENDED),
    row(ENDED, SessionInput::Close, ENDED),
    row(ENDED, SessionInput::Supersede, ENDED),
];

#[must_use]
pub fn transition(from: Option<SessionLife>, input: SessionInput) -> Option<SessionLife> {
    TABLE
        .iter()
        .find(|row| row.from == from && row.input == input)
        .map_or(from, |row| row.to)
}

impl SessionInput {
    #[must_use]
    pub fn of_brief(brief: Option<&str>) -> SessionInput {
        let resumed = brief.is_some_and(|brief| {
            brief
                .strip_prefix(BRIEF_PREFIX)
                .unwrap_or(brief)
                .starts_with(RESUME)
        });
        if resumed {
            SessionInput::Resume
        } else {
            SessionInput::Launch
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct TaskSession {
    pub task: TaskId,
    pub session: String,
    pub role: Role,
    pub ticket: Option<String>,
    pub worktree: String,
    pub project: Option<String>,
    pub brief: Option<String>,
    pub life: SessionLife,
}

impl TaskSession {
    #[must_use]
    pub fn name(&self) -> String {
        match &self.ticket {
            Some(ticket) => format!("{}-{}-{ticket}", self.task, self.role),
            None => format!("{}-{}", self.task, self.role),
        }
    }

    fn step(&mut self, input: SessionInput) {
        if let Some(life) = transition(Some(self.life), input) {
            self.life = life;
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Sessions {
    known: Vec<TaskSession>,
}

impl Sessions {
    #[must_use]
    pub fn new() -> Sessions {
        Sessions::default()
    }

    #[must_use]
    pub fn fold<'event>(events: impl IntoIterator<Item = &'event Event>) -> Sessions {
        let mut sessions = Sessions::new();
        for event in events {
            sessions.apply(event);
        }
        sessions
    }

    pub fn apply(&mut self, event: &Event) {
        if let EventKind::Launch(launch) = &event.kind {
            self.launch(&event.task, launch);
        } else if let EventKind::Stowed(_) = &event.kind {
            self.step_task(&event.task, SessionInput::Stow);
        } else if let EventKind::Closed(_) = &event.kind {
            self.step_task(&event.task, SessionInput::Close);
        }
    }

    fn launch(&mut self, task: &TaskId, launch: &Launch) {
        for other in self.known.iter_mut().filter(|other| {
            other.task == *task
                && other.session != launch.session
                && other.role == launch.role
                && other.ticket == launch.ticket
                && (other.project.is_none()
                    || launch.project.is_none()
                    || other.project == launch.project)
        }) {
            other.step(SessionInput::Supersede);
        }
        let input = SessionInput::of_brief(launch.brief.as_deref());
        let Some(life) = transition(self.life(task, &launch.session), input) else {
            return;
        };
        let session = TaskSession {
            task: task.clone(),
            session: launch.session.clone(),
            role: launch.role,
            ticket: launch.ticket.clone(),
            worktree: launch.worktree.clone(),
            project: launch.project.clone(),
            brief: launch.brief.clone(),
            life,
        };
        match self
            .known
            .iter_mut()
            .find(|known| known.task == *task && known.session == launch.session)
        {
            Some(known) => *known = session,
            None => self.known.push(session),
        }
    }

    fn step_task(&mut self, task: &TaskId, input: SessionInput) {
        for known in self.known.iter_mut().filter(|known| known.task == *task) {
            known.step(input);
        }
    }

    #[must_use]
    pub fn life(&self, task: &TaskId, session: &str) -> Option<SessionLife> {
        self.known
            .iter()
            .find(|known| known.task == *task && known.session == session)
            .map(|known| known.life)
    }

    #[must_use]
    pub fn all(&self) -> &[TaskSession] {
        &self.known
    }

    pub fn standing(&self) -> impl Iterator<Item = &TaskSession> {
        self.known
            .iter()
            .filter(|known| known.life != SessionLife::Ended)
    }
}
