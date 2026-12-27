use std::path::PathBuf;

use crate::role::Role;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Place {
    pub project: String,
    pub worktree: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LaunchFacts {
    pub launcher: PathBuf,
    pub task: String,
    pub session: String,
    pub place: Option<Place>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BuiltinServer {
    Team {
        launcher: PathBuf,
        task: String,
        session: String,
        place: Option<Place>,
    },
}

impl BuiltinServer {
    pub const NAMES: [&'static str; 1] = ["team"];

    #[must_use]
    pub const fn name(&self) -> &'static str {
        match self {
            Self::Team { .. } => Self::NAMES[0],
        }
    }
}

#[must_use]
pub fn builtin_servers(role: Role, facts: &LaunchFacts) -> Vec<BuiltinServer> {
    let place = match role {
        Role::Topic => return Vec::new(),
        Role::Builder => facts.place.clone(),
        Role::Coordinator
        | Role::Assistant
        | Role::AssistantRead
        | Role::Planner
        | Role::Reviewer
        | Role::Ops => None,
    };
    vec![BuiltinServer::Team {
        launcher: facts.launcher.clone(),
        task: facts.task.clone(),
        session: facts.session.clone(),
        place,
    }]
}
