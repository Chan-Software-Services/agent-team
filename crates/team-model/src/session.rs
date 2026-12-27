use std::collections::HashMap;
use std::convert::Infallible;

use serde::Serialize;

use crate::error::Error;
use crate::event::{Event, EventKind, Launch};
use crate::ids::TaskId;
use crate::lifecycle::named;
use crate::role::Role;
use crate::store::stepped;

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
pub fn transition(from: Option<SessionLife>, input: SessionInput) -> Option<Option<SessionLife>> {
    TABLE
        .iter()
        .find(|row| row.from == from && row.input == input)
        .map(|row| row.to)
}

pub fn step(from: Option<SessionLife>, input: SessionInput) -> Result<Option<SessionLife>, Error> {
    stepped(
        "session",
        from.map(SessionLife::name),
        input.name(),
        transition(from, input).map(Ok),
        |never: Infallible| match never {},
    )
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

    fn step(&mut self, input: SessionInput) -> Result<(), Error> {
        if let Some(life) = step(Some(self.life), input)? {
            self.life = life;
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Sessions {
    known: Vec<TaskSession>,
    by_task: HashMap<TaskId, Vec<usize>>,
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
            let _refused = sessions.apply(event);
        }
        sessions
    }

    pub fn apply(&mut self, event: &Event) -> Result<(), Error> {
        if let EventKind::Launch(launch) = &event.kind {
            self.launch(&event.task, launch)
        } else if let EventKind::Stowed(_) = &event.kind {
            self.step_task(&event.task, SessionInput::Stow)
        } else if let EventKind::Closed(_) = &event.kind {
            self.step_task(&event.task, SessionInput::Close)
        } else {
            Ok(())
        }
    }

    fn place(&self, task: &TaskId, session: &str) -> Option<usize> {
        places_in(&self.by_task, task).iter().copied().find(|&at| {
            self.known
                .get(at)
                .is_some_and(|known| known.session == session)
        })
    }

    fn launch(&mut self, task: &TaskId, launch: &Launch) -> Result<(), Error> {
        let Sessions { known, by_task } = self;
        for &at in places_in(by_task, task) {
            let Some(other) = known.get_mut(at) else {
                continue;
            };
            if other.session != launch.session
                && other.role == launch.role
                && other.ticket == launch.ticket
                && (other.project.is_none()
                    || launch.project.is_none()
                    || other.project == launch.project)
            {
                other.step(SessionInput::Supersede)?;
            }
        }
        let input = SessionInput::of_brief(launch.brief.as_deref());
        let Some(life) = step(self.life(task, &launch.session), input)? else {
            return Ok(());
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
            .place(task, &launch.session)
            .and_then(|at| self.known.get_mut(at))
        {
            Some(known) => *known = session,
            None => {
                self.by_task
                    .entry(task.clone())
                    .or_default()
                    .push(self.known.len());
                self.known.push(session);
            }
        }
        Ok(())
    }

    fn step_task(&mut self, task: &TaskId, input: SessionInput) -> Result<(), Error> {
        let Sessions { known, by_task } = self;
        for &at in places_in(by_task, task) {
            if let Some(known) = known.get_mut(at) {
                known.step(input)?;
            }
        }
        Ok(())
    }

    #[must_use]
    pub fn life(&self, task: &TaskId, session: &str) -> Option<SessionLife> {
        self.place(task, session)
            .and_then(|at| self.known.get(at))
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

fn places_in<'held>(by_task: &'held HashMap<TaskId, Vec<usize>>, task: &TaskId) -> &'held [usize] {
    by_task.get(task).map_or(&[], Vec::as_slice)
}
