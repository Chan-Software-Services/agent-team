use serde::Serialize;
use serde_json::Value;

use crate::canonical::RepoMoves;
use crate::lifecycle::{get, named, or_null, same};

named! {
    PlanState {
        Drafted = "drafted",
        Approved = "approved",
        Withdrawn = "withdrawn",
    },
    PlanEvent {
        Approved = "plan-approved",
        Withdrawn = "plan-approval-withdrawn",
    },
    VersionState {
        Approved = "approved",
        Replaced = "replaced",
        Withdrawn = "withdrawn",
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transition {
    pub from: PlanState,
    pub event: PlanEvent,
    pub to: PlanState,
    pub replaces_another_plan: bool,
}

const fn row(from: PlanState, event: PlanEvent, to: PlanState, replaces: bool) -> Transition {
    Transition {
        from,
        event,
        to,
        replaces_another_plan: replaces,
    }
}

pub static TABLE: &[Transition] = &[
    row(
        PlanState::Drafted,
        PlanEvent::Approved,
        PlanState::Approved,
        false,
    ),
    row(
        PlanState::Approved,
        PlanEvent::Approved,
        PlanState::Approved,
        true,
    ),
    row(
        PlanState::Withdrawn,
        PlanEvent::Approved,
        PlanState::Approved,
        false,
    ),
    row(
        PlanState::Drafted,
        PlanEvent::Withdrawn,
        PlanState::Withdrawn,
        false,
    ),
    row(
        PlanState::Approved,
        PlanEvent::Withdrawn,
        PlanState::Withdrawn,
        false,
    ),
    row(
        PlanState::Withdrawn,
        PlanEvent::Withdrawn,
        PlanState::Withdrawn,
        false,
    ),
];

#[must_use]
pub fn transition(from: PlanState, event: PlanEvent) -> Option<&'static Transition> {
    TABLE
        .iter()
        .find(|row| row.from == from && row.event == event)
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PlanFile {
    pub path: String,
    pub sha256: Value,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct PlanVersion {
    pub number: usize,
    pub state: VersionState,
    pub legacy: bool,
    pub files: Vec<PlanFile>,
    pub plan: Value,
    pub scope: Value,
    pub by: Value,
    pub ts: Value,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct PlanApproval {
    pub state: PlanState,
    pub by: Value,
    pub ask: Value,
    pub discord_message: Value,
    pub plan: Value,
    pub scope: Value,
    pub parallel: Value,
    pub ts: Value,
    pub legacy: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Plan {
    pub state: PlanState,
    pub approval: Option<PlanApproval>,
    pub versions: Vec<PlanVersion>,
}

impl Default for Plan {
    fn default() -> Self {
        Self::new()
    }
}

fn files(plan: &Value) -> Vec<PlanFile> {
    match plan {
        Value::Object(files) => files
            .iter()
            .map(|(path, sha256)| PlanFile {
                path: path.clone(),
                sha256: sha256.clone(),
            })
            .collect(),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) | Value::Array(_) => {
            Vec::new()
        }
    }
}

impl Plan {
    #[must_use]
    pub fn new() -> Plan {
        Plan {
            state: PlanState::Drafted,
            approval: None,
            versions: Vec::new(),
        }
    }

    #[must_use]
    pub fn fold<'event>(events: impl IntoIterator<Item = &'event Value>) -> Plan {
        let moves = RepoMoves::embedded();
        let mut plan = Plan::new();
        for event in events {
            plan.step(&moves.canonical_event(event));
        }
        plan
    }

    pub fn step(&mut self, event: &Value) -> Option<&'static Transition> {
        let Value::String(kind) = get(event, "event") else {
            return None;
        };
        let event_kind = PlanEvent::from_name(kind)?;
        let row = transition(self.state, event_kind)?;
        let ts = get(event, "ts").clone();
        match event_kind {
            PlanEvent::Approved => {
                let plan = get(event, "plan");
                let legacy = plan.is_null();
                let approval = PlanApproval {
                    state: PlanState::Approved,
                    by: if legacy {
                        Value::from("coordinator")
                    } else {
                        get(event, "by").clone()
                    },
                    ask: or_null(get(event, "ask")),
                    discord_message: or_null(get(event, "discord_message")),
                    plan: or_null(plan),
                    scope: or_null(get(event, "scope")),
                    parallel: or_null(get(event, "parallel")),
                    ts: ts.clone(),
                    legacy,
                };
                let same_plan = self
                    .versions
                    .last()
                    .is_some_and(|latest| same(&latest.plan, &approval.plan));
                if same_plan {
                    if let Some(latest) = self.versions.last_mut() {
                        latest.state = VersionState::Approved;
                        latest.scope = approval.scope.clone();
                        latest.by = approval.by.clone();
                        latest.ts = ts;
                    }
                } else {
                    if row.replaces_another_plan
                        && let Some(latest) = self.versions.last_mut()
                    {
                        latest.state = VersionState::Replaced;
                    }
                    self.versions.push(PlanVersion {
                        number: self.versions.len() + 1,
                        state: VersionState::Approved,
                        legacy,
                        files: files(&approval.plan),
                        plan: approval.plan.clone(),
                        scope: approval.scope.clone(),
                        by: approval.by.clone(),
                        ts,
                    });
                }
                self.approval = Some(approval);
            }
            PlanEvent::Withdrawn => {
                if let Some(latest) = self.versions.last_mut()
                    && latest.state == VersionState::Approved
                {
                    latest.state = VersionState::Withdrawn;
                }
                self.approval = Some(PlanApproval {
                    state: PlanState::Withdrawn,
                    by: Value::Null,
                    ask: Value::Null,
                    discord_message: get(event, "discord_message").clone(),
                    plan: Value::Null,
                    scope: Value::Null,
                    parallel: Value::Null,
                    ts,
                    legacy: false,
                });
            }
        }
        self.state = row.to;
        Some(row)
    }

    #[must_use]
    pub fn approval_json(&self) -> Value {
        serde_json::to_value(&self.approval).unwrap_or(Value::Null)
    }

    #[must_use]
    pub fn current(&self) -> Option<&PlanVersion> {
        self.versions
            .last()
            .filter(|latest| latest.state == VersionState::Approved)
    }
}
