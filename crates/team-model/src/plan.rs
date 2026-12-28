use serde::Serialize;
use serde_json::Value;

use crate::canonical::RepoMoves;
use crate::event::{Launch, Opened, PlanApproved, WordConfirmed, WordDeferred, WordVoided};
use crate::ids::{DoorRef, TaskId, WordId};
use crate::lifecycle::{get, named, or_null, same};
use crate::word::{WordInput, WordState, Words};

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
    pub message: Value,
    pub plan: Value,
    pub scope: Value,
    pub parallel: Value,
    pub ts: Value,
    pub legacy: bool,
    pub word: Option<WordState>,
    #[serde(skip)]
    pub word_id: Option<WordId>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Plan {
    pub state: PlanState,
    pub approval: Option<PlanApproval>,
    pub versions: Vec<PlanVersion>,
    words: Words,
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
            words: Words::new(),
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
        if let Some(input) = word_input(kind) {
            self.word_step(event, input);
            return None;
        }
        let event_kind = PlanEvent::from_name(kind)?;
        let row = transition(self.state, event_kind)?;
        let ts = get(event, "ts").clone();
        match event_kind {
            PlanEvent::Approved => {
                let plan = get(event, "plan");
                let legacy = plan.is_null();
                let message = or_null(get(event, "message"));
                let worded =
                    !legacy && get(event, "by") == &Value::from("Daniel") && !message.is_null();
                let word_id = worded.then(|| word_id(event, &message)).flatten();
                let word = worded.then(|| {
                    word_id
                        .as_ref()
                        .map_or(WordState::Logged, |id| self.logged(id))
                });
                let approval = PlanApproval {
                    state: PlanState::Approved,
                    by: if legacy {
                        Value::from("coordinator")
                    } else {
                        get(event, "by").clone()
                    },
                    ask: or_null(get(event, "ask")),
                    message,
                    plan: or_null(plan),
                    scope: or_null(get(event, "scope")),
                    parallel: or_null(get(event, "parallel")),
                    ts: ts.clone(),
                    legacy,
                    word,
                    word_id,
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
                    message: get(event, "message").clone(),
                    plan: Value::Null,
                    scope: Value::Null,
                    parallel: Value::Null,
                    ts,
                    legacy: false,
                    word: None,
                    word_id: None,
                });
            }
        }
        self.state = row.to;
        Some(row)
    }

    fn logged(&mut self, word: &WordId) -> WordState {
        let _refused = self.words.step(word, WordInput::Log);
        self.words.state(word).unwrap_or(WordState::Logged)
    }

    fn word_step(&mut self, event: &Value, input: WordInput) {
        let Some(Ok(word)) = get(event, "word").as_str().map(WordId::new) else {
            return;
        };
        let _refused = self.words.step(&word, input);
        if let Some(approval) = self.approval.as_mut()
            && approval.word.is_some()
            && approval.word_id.as_ref() == Some(&word)
        {
            approval.word = self.words.state(&word);
        }
    }

    #[must_use]
    pub fn approval_json(&self) -> Value {
        serde_json::to_value(&self.approval).unwrap_or(Value::Null)
    }

    #[must_use]
    pub fn stands(&self) -> bool {
        self.approval.as_ref().is_some_and(|approval| {
            approval.state == PlanState::Approved
                && matches!(approval.word, None | Some(WordState::Logged))
        })
    }

    #[must_use]
    pub fn current(&self) -> Option<&PlanVersion> {
        self.versions
            .last()
            .filter(|latest| self.stands() && latest.state == VersionState::Approved)
    }
}

fn word_input(kind: &str) -> Option<WordInput> {
    match kind {
        WordVoided::KIND => Some(WordInput::Void),
        WordDeferred::KIND => Some(WordInput::Defer),
        WordConfirmed::KIND => Some(WordInput::Confirm),
        _ => None,
    }
}

fn word_id(event: &Value, message: &Value) -> Option<WordId> {
    let task = TaskId::new(get(event, "task").as_str()?).ok()?;
    let door = DoorRef::read(message).ok()?;
    WordId::of(PlanEvent::Approved.name(), &task, &door).ok()
}

fn names_spec(approval: &Value) -> bool {
    approval
        .get("plan")
        .and_then(Value::as_object)
        .is_some_and(|files| {
            files
                .keys()
                .any(|name| name == "spec.md" || name.ends_with("/spec.md"))
        })
}

#[must_use]
pub fn whole_by_its_pr<'event>(events: impl IntoIterator<Item = &'event Value>) -> bool {
    let mut small = None;
    let mut spec_approved = false;
    let mut builders_spec = None;
    let mut planned = false;
    for event in events {
        let role = event.get("role").and_then(Value::as_str);
        match event.get("event").and_then(Value::as_str) {
            Some(Opened::KIND) if small.is_none() => {
                small = Some(event.get("path").and_then(Value::as_str) == Some("small"));
            }
            Some(Launch::KIND) if role == Some("planner") => planned = true,
            Some(Launch::KIND) if role == Some("builder") => {
                builders_spec.get_or_insert(true);
            }
            Some(PlanApproved::KIND) => {
                spec_approved = names_spec(event);
                if spec_approved {
                    builders_spec.get_or_insert(false);
                }
            }
            _ => {}
        }
    }
    let builders_own_spec = builders_spec == Some(true) && !planned;
    small == Some(true) && (!spec_approved || builders_own_spec)
}
