use std::collections::BTreeMap;
use std::time::Duration;

use serde_json::{Map, Value};
use team_model::authority::Principal;
use team_model::error::{DoorReason, Error};
use team_model::ids::{DoorKind, TaskId};
use team_model::role::Role;

pub const DEADLINE: Duration = Duration::from_secs(30);

pub const ANSWER_GRACE: Duration = Duration::from_secs(5);

pub const SETTLE_WAIT: Duration = Duration::from_secs(90);

const UPLOAD_STEP: u64 = 512 * 1024;
const UPLOAD_MOST: u64 = 120;

#[must_use]
pub fn post_deadline(attached: u64) -> Duration {
    let steps = attached.div_ceil(UPLOAD_STEP).min(UPLOAD_MOST);
    DEADLINE + Duration::from_secs(steps)
}

pub const INTERVIEW_POSTERS: &[Role] = &[Role::Planner, Role::Topic];

pub fn worker_post(
    sender: &Principal,
    interview_of: Option<&str>,
) -> Result<Option<TaskId>, Error> {
    let Principal::Session { role, task, .. } = sender else {
        return Ok(None);
    };
    task.as_ref()
        .filter(|own| INTERVIEW_POSTERS.contains(role) && interview_of == Some(own.as_str()))
        .map(|own| Some(own.clone()))
        .ok_or_else(|| {
            let article = if role.word().starts_with(['a', 'e', 'i', 'o', 'u']) {
                "an"
            } else {
                "a"
            };
            Error::from(DoorReason::PostRefused(format!(
                "{article} {role} posts only to its own task's interview conversation"
            )))
        })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum JobKind {
    ReadSource,
    Post,
    Edit,
    Retract,
    ConversationOpen,
    ConversationArchive,
}

impl JobKind {
    pub const ALL: &[JobKind] = &[
        JobKind::ReadSource,
        JobKind::Post,
        JobKind::Edit,
        JobKind::Retract,
        JobKind::ConversationOpen,
        JobKind::ConversationArchive,
    ];

    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            JobKind::ReadSource => "read-source",
            JobKind::Post => "post",
            JobKind::Edit => "edit",
            JobKind::Retract => "retract",
            JobKind::ConversationOpen => "conversation-open",
            JobKind::ConversationArchive => "conversation-archive",
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Job {
    pub id: String,
    pub door: DoorKind,
    pub kind: JobKind,
    pub what: String,
    pub fields: Map<String, Value>,
    pub deadline: String,
    pub wait: Duration,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Delivery {
    Waiting,
    Sent { connection: u64 },
}

#[derive(Debug, Clone, Default)]
pub struct Jobs {
    entries: Vec<(Job, Delivery)>,
    connected: BTreeMap<DoorKind, u64>,
    connections: u64,
}

impl Jobs {
    #[must_use]
    pub fn new() -> Jobs {
        Jobs::default()
    }

    pub fn queue(&mut self, job: Job) -> Option<u64> {
        let connection = self.connected.get(&job.door).copied();
        let delivery = connection.map_or(Delivery::Waiting, |connection| Delivery::Sent {
            connection,
        });
        self.entries.push((job, delivery));
        connection
    }

    pub fn connect(&mut self, door: DoorKind) -> (u64, Vec<Job>) {
        self.connections += 1;
        let connection = self.connections;
        self.connected.insert(door, connection);
        let mut sent = Vec::new();
        for (job, delivery) in &mut self.entries {
            if job.door == door {
                *delivery = Delivery::Sent { connection };
                sent.push(job.clone());
            }
        }
        (connection, sent)
    }

    pub fn disconnect(&mut self, door: DoorKind, connection: u64) -> bool {
        if self.connected.get(&door) == Some(&connection) {
            self.connected.remove(&door);
            true
        } else {
            false
        }
    }

    #[must_use]
    pub fn connected(&self, door: DoorKind) -> Option<u64> {
        self.connected.get(&door).copied()
    }

    pub fn answer(&mut self, door: DoorKind, id: &str) -> Result<Job, Error> {
        let at = self
            .entries
            .iter()
            .position(|(job, _)| job.id == id && job.door == door)
            .ok_or_else(|| Error::from(DoorReason::NoSuchDoorJob(id.to_owned())))?;
        Ok(self.entries.remove(at).0)
    }

    pub fn expire(&mut self, id: &str) -> Option<Error> {
        let at = self.entries.iter().position(|(job, _)| job.id == id)?;
        let (job, delivery) = self.entries.remove(at);
        Some(Error::from(match delivery {
            Delivery::Waiting => DoorReason::DoorNotConnected {
                door: job.door,
                what: job.what,
            },
            Delivery::Sent { .. } => DoorReason::DoorDidNotAnswer {
                door: job.door,
                what: job.what,
                seconds: job.wait.as_secs(),
            },
        }))
    }

    #[must_use]
    pub fn delivery(&self, id: &str) -> Option<Delivery> {
        self.entries
            .iter()
            .find(|(job, _)| job.id == id)
            .map(|(_, delivery)| *delivery)
    }

    #[must_use]
    pub fn pending(&self) -> Vec<&Job> {
        self.entries.iter().map(|(job, _)| job).collect()
    }
}
