use std::collections::HashMap;
use std::sync::LazyLock;

use regex::Regex;
use serde::Serialize;
use serde::ser::SerializeMap;
use serde_json::{Map, Number, Value};

use crate::canonical::{RepoMoves, as_read};
use crate::event::{
    Answered, ArchitectureSchedule, Asked, Blocked, Closed, Conversation, Dequeued, Done, Held,
    HistoryRewritten, Launch, MergeApproved, MergeBreakerTripped, MergeDefaultRestored,
    MergeDefaultWithdrawn, MergeDelegated, MergeDelegationWithdrawn, MergePreapproved,
    MergeStanding, MergeStandingWithdrawn, MergeWordRefused, Merged, Opened, Paused,
    PlanApprovalWithdrawn, PlanApproved, Queued, Resumed, RetroChange, RetroSchedule, StowFailed,
    Stowed, Stowing, TicketDone, Trial, TrialMarked, TrialUnmarked, Waiting, WorktreeAdded,
    WorktreeReturned,
};
use crate::ids::TEAM_TASK;
use crate::rename::door_id;

macro_rules! named {
    ($($(#[$meta:meta])* $name:ident { $($variant:ident = $wire:literal),+ $(,)? }),+ $(,)?) => {
        $(
            #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
            $(#[$meta])*
            pub enum $name {
                $($variant,)+
            }

            impl $name {
                pub const ALL: &[$name] = &[$($name::$variant,)+];

                #[must_use]
                pub fn name(self) -> &'static str {
                    match self {
                        $($name::$variant => $wire,)+
                    }
                }

                #[must_use]
                pub fn from_name(name: &str) -> Option<$name> {
                    Self::ALL.iter().copied().find(|variant| variant.name() == name)
                }
            }

            impl serde::Serialize for $name {
                fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
                    serializer.serialize_str(self.name())
                }
            }
        )+
    };
}

pub(crate) use named;

named! {
    Status {
        Unknown = "unknown",
        Legacy = "legacy",
        Open = "open",
        Closed = "closed",
        ClosedOwnRetro = "closed-own-retro",
    },
    Phase {
        Planning = "planning",
        Building = "building",
        InReview = "in-review",
        AwaitingMerge = "awaiting-merge",
        MergedPart = "merged-part",
        Merged = "merged",
    },
    Effect {
        Open = "open",
        Close = "close",
        Approve = "approve",
        Withdraw = "withdraw",
        Launch = "launch",
        Build = "build",
        Done = "done",
        Pr = "pr",
        Review = "review",
        Rewrite = "rewrite",
        Merge = "merge",
        Ask = "ask",
        Settle = "settle",
        Park = "park",
        Resume = "resume",
        Stowing = "stowing",
        Stowed = "stowed",
        StowFailed = "stow-failed",
        Worktree = "worktree",
    },
    Cause {
        DanielHold = "daniel-hold",
        Ask = "ask",
        Daniel = "daniel",
        Outside = "outside",
        Task = "task",
        Worker = "worker",
        Denial = "denial",
        Room = "room",
        Stow = "stow",
        CoordinatorHold = "coordinator-hold",
        Offline = "offline",
        Limit = "limit",
        Machine = "machine",
        Shutdown = "shutdown",
    },
    LaunchRule {
        Any = "any",
        Role = "role",
        Never = "never",
    },
    ResumeRule {
        Id = "id",
        Daniel = "daniel",
        Never = "never",
    },
    Approval {
        Approved = "approved",
        Withdrawn = "withdrawn",
    },
    StowState {
        Stowing = "stowing",
        Stowed = "stowed",
        Failed = "failed",
    },
    PlanRule {
        None = "none",
        Any = "any",
        Daniel = "daniel",
    },
    Deliverable {
        Pr = "pr",
        PrWithProof = "pr-with-proof",
        Report = "report",
        Answer = "answer",
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KindRow {
    pub kind: &'static str,
    pub status: Option<&'static [Status]>,
    pub phases: Option<&'static [Phase]>,
    pub effect: Option<Effect>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CauseRow {
    pub cause: Cause,
    pub kinds: &'static [&'static str],
    pub launch: LaunchRule,
    pub resume: ResumeRule,
    pub all: bool,
    pub class: &'static str,
    pub class_by_on: bool,
    pub class_by_words: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DefaultRow {
    pub status: &'static [Status],
    pub phases: Option<&'static [Phase]>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PathRow {
    pub path: &'static str,
    pub start: Phase,
    pub plan: PlanRule,
    pub deliverable: Deliverable,
    pub proposal: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Table {
    pub about: &'static [&'static str],
    pub asked_parks_from: &'static str,
    pub lifecycle_from: Option<&'static str>,
    pub refusing_writers: &'static [&'static str],
    pub paths: &'static [PathRow],
    pub phases: &'static [Phase],
    pub default: DefaultRow,
    pub kinds: &'static [KindRow],
    pub causes: &'static [CauseRow],
}

pub const TEAM_ABOUT: &str = "A line whose task is team (item-numbered, inbox-posted, each kind of a proposal's but proposal-opened, ledger-accepted, preference, setting, or an effect's, an item's or a word's line of the team's own) is no task's: the table neither checks nor folds it.";

pub const GENERATED: &str = "by team-model's lifecycle table (crates/team-model); edit the table, then run teamd generate lifecycle > bin/lib/lifecycle.json";

const fn row(
    kind: &'static str,
    status: Option<&'static [Status]>,
    effect: Option<Effect>,
) -> KindRow {
    KindRow {
        kind,
        status,
        phases: None,
        effect,
    }
}

const fn path_row(
    path: &'static str,
    start: Phase,
    plan: PlanRule,
    deliverable: Deliverable,
    proposal: bool,
) -> PathRow {
    PathRow {
        path,
        start,
        plan,
        deliverable,
        proposal,
    }
}

const fn cause(
    cause: Cause,
    kinds: &'static [&'static str],
    launch: LaunchRule,
    resume: ResumeRule,
    all: bool,
    class: &'static str,
) -> CauseRow {
    CauseRow {
        cause,
        kinds,
        launch,
        resume,
        all,
        class,
        class_by_on: false,
        class_by_words: false,
    }
}

const BEFORE_OPEN_AND_OPEN: &[Status] = &[Status::Unknown, Status::Legacy, Status::Open];
const OPEN_AND_CLOSED: &[Status] = &[Status::Open, Status::Closed];

pub static TABLE: Table = Table {
    about: &[
        "The task lifecycle's table: which ledger event kinds a task takes in each status and phase, and what each does to the task's state, read by the lifecycle fold in bin/lib/ledger.jq (import \"lifecycle\" as $lifecycle).",
        "status is the task's status before the event: unknown (no event yet), legacy (events but no opened), open (opened, not closed), closed; closed-own-retro is a closed retro taking its own retro-change (the event's retro is this task).",
        "phases is every work phase in order; paths gives each task path, in the order a listing or an error names them, the phase an opened sets by it (start, planning for a path it does not list), who approves its plan before a builder or reviewer launches while it is planning (plan: none, no plan is waited for; any, a plan approval by Daniel or the coordinator; daniel, one by Daniel alone), its deliverable (deliverable: pr, a PR merged; pr-with-proof, a PR merged that carries an audited proof; report, a report filed; answer, an answer relayed) and whether a proposal of the queue may carry it (proposal).",
        "kinds gives each kind the statuses it is taken in (status) and the phases (phases, null for any), each defaulting to default's, and its effect, the fold's step for it; a kind it does not list takes default, and no effect. A refusal of a task not opened lists the kinds it takes in this order.",
        "causes gives each park cause (a held, blocked, waiting or paused's cause field) the kinds it is logged on (kinds); what a launch does to it (launch: any, any launch ends it; role, a launch of the park's role ends it, or any launch when the park names no role; never), a park of a ticket's builder (one whose session is a ticket launch's, or a launch refused for room or for the week, of brief-build-NN or a relaunch's brief-resume-build-NN, while ticket NN's worktree is open) ending at a launch only when the launch is of that ticket, whatever its cause; whether a resumed id=<park> ends it (resume: id; daniel, only with message, Daniel's word; never, as an ask's wait, which only its ask's answer ends); whether resumed all=true ends it (all); and the team-time class of its time (class, a phase of bin/lib/time.jq's time_phases), class_by_on true when an on the line names is read as park_class reads it, the class standing for a line with none; class_by_words true when the line is read whole as park_class reads it, its kind, on and reason, since a worker's own words say what it waits on (a denial, the gate, the machine, another task), the class being park_class's for words it reads as nothing else.",
        "Who logs each: daniel-hold team-log, a held with message; ask an asked (team ask, or team-log by hand), which parks by itself, the fold adding its wait, and on an old line a waiting with ask=<id>, which takes that wait's place; daniel and outside team-log, a waiting on Daniel or on any other; task and denial team-log, a blocked on a task or for a denial; worker a worker's blocked, need-toolkit or other paused report (teamd), or team-log by hand; room team-worker, its exit 75; stow, coordinator-hold and offline a worker's paused report, its why stowed, held or offline; limit team-log, the usage limit, team-worker, a launch refused for the week (with its role, and its brief when it named one), and team-timers, the account's week of usage run out, which ends those it logged that still stand on an open task once the week is back; machine and shutdown team-log, the machine's load or Docker, the machine off or handed over.",
        "A stow under way is a stowing, ended by the task's stowed or stow-failed (or a launch); the fold's lifecycle_problems names a stowing while one stands, and a stowed or stow-failed with none standing, which team-stow, a writer that acts first, logs anyway and team-log --check-lifecycle names.",
        "asked_parks_from is when an asked began to park its task by itself: one logged from then on adds its ask's wait (cause ask) in the fold, and one before it parks nothing, as the ledger read it then, when team-ask logged the wait as its own waiting line, so no time or park the ledger's history showed moves.",
        "refusing_writers are the scripts whose events are their own records, logged before anything else happens, whose events the table may refuse from lifecycle_from on (null: never, warn only); every other writer acts first and logs after.",
        TEAM_ABOUT,
    ],
    asked_parks_from: "2026-11-12T12:00:00Z",
    lifecycle_from: Some("2026-11-15T11:58:29Z"),
    refusing_writers: &["team-log", "team-ui"],
    paths: &[
        path_row(
            "feature",
            Phase::Planning,
            PlanRule::Any,
            Deliverable::Pr,
            true,
        ),
        path_row(
            "bug",
            Phase::Building,
            PlanRule::None,
            Deliverable::Pr,
            true,
        ),
        path_row(
            "small",
            Phase::Building,
            PlanRule::None,
            Deliverable::Pr,
            true,
        ),
        path_row(
            "research",
            Phase::Planning,
            PlanRule::None,
            Deliverable::Report,
            true,
        ),
        path_row(
            "retro",
            Phase::Planning,
            PlanRule::None,
            Deliverable::Report,
            false,
        ),
        path_row(
            "architecture",
            Phase::Planning,
            PlanRule::None,
            Deliverable::Report,
            false,
        ),
        path_row(
            "memory-review",
            Phase::Planning,
            PlanRule::None,
            Deliverable::Report,
            false,
        ),
        path_row(
            "queue-audit",
            Phase::Planning,
            PlanRule::None,
            Deliverable::Report,
            false,
        ),
        path_row(
            "notes-look",
            Phase::Planning,
            PlanRule::None,
            Deliverable::Report,
            false,
        ),
        path_row(
            "topic",
            Phase::Planning,
            PlanRule::None,
            Deliverable::Answer,
            false,
        ),
        path_row(
            "optimize",
            Phase::Planning,
            PlanRule::Daniel,
            Deliverable::PrWithProof,
            false,
        ),
    ],
    phases: Phase::ALL,
    default: DefaultRow {
        status: &[Status::Open],
        phases: None,
    },
    kinds: &[
        row(Conversation::KIND, Some(BEFORE_OPEN_AND_OPEN), None),
        row(
            Opened::KIND,
            Some(&[Status::Unknown, Status::Legacy]),
            Some(Effect::Open),
        ),
        row(
            Closed::KIND,
            Some(&[Status::Legacy, Status::Open]),
            Some(Effect::Close),
        ),
        row(
            RetroChange::KIND,
            Some(&[Status::Open, Status::ClosedOwnRetro]),
            None,
        ),
        row(MergeStanding::KIND, Some(OPEN_AND_CLOSED), None),
        row(MergeStandingWithdrawn::KIND, Some(OPEN_AND_CLOSED), None),
        row(MergeDefaultWithdrawn::KIND, Some(OPEN_AND_CLOSED), None),
        row(MergeDefaultRestored::KIND, Some(OPEN_AND_CLOSED), None),
        row(MergeDelegated::KIND, Some(OPEN_AND_CLOSED), None),
        row(MergeDelegationWithdrawn::KIND, Some(OPEN_AND_CLOSED), None),
        row(MergeBreakerTripped::KIND, Some(OPEN_AND_CLOSED), None),
        row(MergeWordRefused::KIND, Some(OPEN_AND_CLOSED), None),
        row(RetroSchedule::KIND, Some(OPEN_AND_CLOSED), None),
        row(ArchitectureSchedule::KIND, Some(OPEN_AND_CLOSED), None),
        row(PlanApproved::KIND, None, Some(Effect::Approve)),
        row(PlanApprovalWithdrawn::KIND, None, Some(Effect::Withdraw)),
        row(Launch::KIND, None, Some(Effect::Launch)),
        row(TicketDone::KIND, None, Some(Effect::Build)),
        row(Done::KIND, None, Some(Effect::Done)),
        row(crate::event::Pr::KIND, None, Some(Effect::Pr)),
        row(crate::event::Review::KIND, None, Some(Effect::Review)),
        row(HistoryRewritten::KIND, None, Some(Effect::Rewrite)),
        row(Merged::KIND, None, Some(Effect::Merge)),
        row(Queued::KIND, None, None),
        row(Dequeued::KIND, None, None),
        row(TrialUnmarked::KIND, None, None),
        row(TrialMarked::KIND, None, None),
        row(Trial::KIND, None, None),
        row(Asked::KIND, None, Some(Effect::Ask)),
        row(Answered::KIND, None, Some(Effect::Settle)),
        row(MergeApproved::KIND, None, Some(Effect::Settle)),
        row(MergePreapproved::KIND, None, Some(Effect::Settle)),
        row(Held::KIND, None, Some(Effect::Park)),
        row(Blocked::KIND, None, Some(Effect::Park)),
        row(Waiting::KIND, None, Some(Effect::Park)),
        row(Paused::KIND, None, Some(Effect::Park)),
        row(Resumed::KIND, None, Some(Effect::Resume)),
        row(Stowing::KIND, None, Some(Effect::Stowing)),
        row(Stowed::KIND, None, Some(Effect::Stowed)),
        row(StowFailed::KIND, None, Some(Effect::StowFailed)),
        row(WorktreeAdded::KIND, None, Some(Effect::Worktree)),
        row(WorktreeReturned::KIND, None, Some(Effect::Worktree)),
    ],
    causes: &[
        cause(
            Cause::DanielHold,
            &[Held::KIND],
            LaunchRule::Never,
            ResumeRule::Daniel,
            false,
            "wait:daniel",
        ),
        cause(
            Cause::Ask,
            &[Waiting::KIND],
            LaunchRule::Never,
            ResumeRule::Never,
            false,
            "wait:daniel",
        ),
        cause(
            Cause::Daniel,
            &[Waiting::KIND],
            LaunchRule::Any,
            ResumeRule::Id,
            true,
            "wait:daniel",
        ),
        CauseRow {
            class_by_on: true,
            ..cause(
                Cause::Outside,
                &[Waiting::KIND],
                LaunchRule::Any,
                ResumeRule::Id,
                true,
                "wait:external",
            )
        },
        cause(
            Cause::Task,
            &[Blocked::KIND],
            LaunchRule::Any,
            ResumeRule::Id,
            true,
            "wait:task",
        ),
        CauseRow {
            class_by_words: true,
            ..cause(
                Cause::Worker,
                &[Blocked::KIND, Paused::KIND],
                LaunchRule::Role,
                ResumeRule::Id,
                true,
                "wait:other",
            )
        },
        cause(
            Cause::Denial,
            &[Blocked::KIND],
            LaunchRule::Any,
            ResumeRule::Id,
            true,
            "wait:denial",
        ),
        cause(
            Cause::Room,
            &[Paused::KIND],
            LaunchRule::Role,
            ResumeRule::Id,
            true,
            "wait:machine",
        ),
        cause(
            Cause::Stow,
            &[Paused::KIND],
            LaunchRule::Role,
            ResumeRule::Id,
            true,
            "wait:off",
        ),
        cause(
            Cause::CoordinatorHold,
            &[Paused::KIND],
            LaunchRule::Role,
            ResumeRule::Id,
            true,
            "wait:off",
        ),
        cause(
            Cause::Offline,
            &[Paused::KIND],
            LaunchRule::Role,
            ResumeRule::Id,
            true,
            "wait:external",
        ),
        cause(
            Cause::Limit,
            &[Paused::KIND],
            LaunchRule::Role,
            ResumeRule::Id,
            true,
            "wait:limit",
        ),
        cause(
            Cause::Machine,
            &[Paused::KIND],
            LaunchRule::Any,
            ResumeRule::Id,
            true,
            "wait:machine",
        ),
        cause(
            Cause::Shutdown,
            &[Paused::KIND],
            LaunchRule::Any,
            ResumeRule::Id,
            true,
            "wait:off",
        ),
    ],
};

#[must_use]
pub fn lifecycle_json() -> String {
    format!("{:#}\n", TABLE.to_json())
}

fn names<T: Copy>(values: &[T], name: fn(T) -> &'static str) -> Value {
    Value::Array(
        values
            .iter()
            .map(|value| Value::from(name(*value)))
            .collect(),
    )
}

fn strings(values: &[&str]) -> Value {
    Value::Array(values.iter().map(|value| Value::from(*value)).collect())
}

impl KindRow {
    #[must_use]
    pub fn to_json(&self) -> Value {
        let mut row = Map::new();
        if let Some(status) = self.status {
            row.insert("status".to_owned(), names(status, Status::name));
        }
        if let Some(phases) = self.phases {
            row.insert("phases".to_owned(), names(phases, Phase::name));
        }
        if let Some(effect) = self.effect {
            row.insert("effect".to_owned(), Value::from(effect.name()));
        }
        Value::Object(row)
    }
}

impl PathRow {
    #[must_use]
    pub fn to_json(&self) -> Value {
        let mut row = Map::new();
        row.insert("start".to_owned(), Value::from(self.start.name()));
        row.insert("plan".to_owned(), Value::from(self.plan.name()));
        row.insert(
            "deliverable".to_owned(),
            Value::from(self.deliverable.name()),
        );
        row.insert("proposal".to_owned(), Value::from(self.proposal));
        Value::Object(row)
    }

    #[must_use]
    pub fn waits_for_a_plan(&self) -> bool {
        matches!(self.plan, PlanRule::Any | PlanRule::Daniel)
    }

    #[must_use]
    pub fn merges_a_pr(&self) -> bool {
        matches!(self.deliverable, Deliverable::Pr | Deliverable::PrWithProof)
    }
}

impl CauseRow {
    #[must_use]
    pub fn to_json(&self) -> Value {
        let mut row = Map::new();
        row.insert("kinds".to_owned(), strings(self.kinds));
        row.insert("launch".to_owned(), Value::from(self.launch.name()));
        row.insert("resume".to_owned(), Value::from(self.resume.name()));
        row.insert("all".to_owned(), Value::from(self.all));
        row.insert("class".to_owned(), Value::from(self.class));
        if self.class_by_on {
            row.insert("class_by_on".to_owned(), Value::from(true));
        }
        if self.class_by_words {
            row.insert("class_by_words".to_owned(), Value::from(true));
        }
        Value::Object(row)
    }
}

impl Table {
    #[must_use]
    pub fn to_json(&self) -> Value {
        let mut table = Map::new();
        table.insert("generated".to_owned(), Value::from(GENERATED));
        table.insert("about".to_owned(), strings(self.about));
        table.insert(
            "asked_parks_from".to_owned(),
            Value::from(self.asked_parks_from),
        );
        table.insert(
            "lifecycle_from".to_owned(),
            self.lifecycle_from.map_or(Value::Null, Value::from),
        );
        table.insert(
            "refusing_writers".to_owned(),
            strings(self.refusing_writers),
        );
        table.insert(
            "paths".to_owned(),
            Value::Object(
                self.paths
                    .iter()
                    .map(|row| (row.path.to_owned(), row.to_json()))
                    .collect(),
            ),
        );
        table.insert("phases".to_owned(), names(self.phases, Phase::name));
        let mut default = Map::new();
        default.insert(
            "status".to_owned(),
            names(self.default.status, Status::name),
        );
        default.insert(
            "phases".to_owned(),
            self.default
                .phases
                .map_or(Value::Null, |phases| names(phases, Phase::name)),
        );
        table.insert("default".to_owned(), Value::Object(default));
        table.insert(
            "kinds".to_owned(),
            Value::Object(
                self.kinds
                    .iter()
                    .map(|row| (row.kind.to_owned(), row.to_json()))
                    .collect(),
            ),
        );
        table.insert(
            "causes".to_owned(),
            Value::Object(
                self.causes
                    .iter()
                    .map(|row| (row.cause.name().to_owned(), row.to_json()))
                    .collect(),
            ),
        );
        Value::Object(table)
    }

    #[must_use]
    pub fn kind(&self, kind: &str) -> Option<&KindRow> {
        self.kinds.iter().find(|row| row.kind == kind)
    }

    #[must_use]
    pub fn cause(&self, cause: Cause) -> Option<&CauseRow> {
        self.causes.iter().find(|row| row.cause == cause)
    }

    #[must_use]
    pub fn statuses(&self, kind: &str) -> &'static [Status] {
        self.kind(kind)
            .and_then(|row| row.status)
            .unwrap_or(self.default.status)
    }

    #[must_use]
    pub fn phases_taken(&self, kind: &str) -> Option<&'static [Phase]> {
        self.kind(kind)
            .and_then(|row| row.phases)
            .or(self.default.phases)
    }

    #[must_use]
    pub fn effect(&self, kind: &str) -> Option<Effect> {
        self.kind(kind).and_then(|row| row.effect)
    }

    #[must_use]
    pub fn causes_of(&self, kind: &str) -> Vec<Cause> {
        self.causes
            .iter()
            .filter(|row| row.kinds.contains(&kind))
            .map(|row| row.cause)
            .collect()
    }

    #[must_use]
    pub fn path(&self, path: &str) -> Option<&PathRow> {
        self.paths.iter().find(|row| row.path == path)
    }

    #[must_use]
    pub fn path_names(&self) -> Vec<&'static str> {
        self.paths.iter().map(|row| row.path).collect()
    }

    #[must_use]
    pub fn proposal_paths(&self) -> Vec<&'static str> {
        self.paths
            .iter()
            .filter(|row| row.proposal)
            .map(|row| row.path)
            .collect()
    }

    #[must_use]
    pub fn merge_paths(&self) -> Vec<&'static str> {
        self.paths
            .iter()
            .filter(|row| row.merges_a_pr())
            .map(|row| row.path)
            .collect()
    }

    #[must_use]
    pub fn start_phase(&self, path: &str) -> Phase {
        self.path(path).map_or(Phase::Planning, |row| row.start)
    }

    #[must_use]
    pub fn fold<'event>(&self, events: impl IntoIterator<Item = &'event Value>) -> LifecycleState {
        let mut state = LifecycleState::new();
        let moves = RepoMoves::embedded();
        for event in events {
            self.step(&mut state, &moves.canonical_event(event));
        }
        state
    }

    pub fn step(&self, state: &mut LifecycleState, event: &Value) {
        if team_line(event) {
            return;
        }
        let effect = match get(event, "event") {
            Value::String(kind) => self.effect(kind),
            Value::Null | Value::Bool(_) => self.effect(""),
            Value::Number(_) | Value::Array(_) | Value::Object(_) => None,
        };
        let index = state.seen;
        state.seen += 1;
        if state.status == Status::Unknown {
            state.status = Status::Legacy;
        }
        let ts = get(event, "ts");
        if let Some(effect) = effect {
            match effect {
                Effect::Open => self.open(state, event, ts),
                Effect::Close => state.status = Status::Closed,
                Effect::Approve => {
                    state.approval = Some(Approval::Approved);
                    state.withdrawal = None;
                    if state.phase == Phase::Planning {
                        state.move_to(Phase::Building, ts);
                    }
                }
                Effect::Withdraw => {
                    state.approval = Some(Approval::Withdrawn);
                    state.withdrawal = Some(Withdrawal {
                        ts: ts.clone(),
                        message: get(event, "message").clone(),
                    });
                    if state.phase == Phase::Building {
                        state.move_to(Phase::Planning, ts);
                    }
                }
                Effect::Launch => self.launch(state, event, ts),
                Effect::Build => {
                    if state.builds_again() {
                        state.move_to(Phase::Building, ts);
                    }
                }
                Effect::Done => {
                    if is(get(event, "role"), "builder")
                        && state.phase == Phase::Building
                        && REPORT_READY
                            .is_match(&to_string(&alt(get(event, "report"), Value::from(""))))
                    {
                        state.move_to(Phase::InReview, ts);
                    }
                }
                Effect::Pr => self.pr(state, event, ts),
                Effect::Review => {
                    state.reviews.push(Review {
                        head: get(event, "head").clone(),
                        verdict: get(event, "verdict").clone(),
                    });
                    for pr in &mut state.prs {
                        if same_head(&pr.head, get(event, "head")) {
                            pr.verdict = get(event, "verdict").clone();
                        }
                    }
                    state.review_phase(ts, REVIEW_FROM);
                    let none = Value::Array(Vec::new());
                    if alt(get(event, "sent_back"), none.clone()) != none {
                        state.round();
                    }
                }
                Effect::Rewrite => {
                    let old_head = get(event, "old_head");
                    let named = state.prs.iter().any(|pr| same_head(old_head, &pr.head));
                    let head = get(event, "head");
                    let verdicts: Vec<Value> = state
                        .prs
                        .iter()
                        .map(|pr| state.verdict(head, &pr.url))
                        .collect();
                    for (pr, verdict) in state.prs.iter_mut().zip(verdicts) {
                        if !named || same_head(old_head, &pr.head) {
                            pr.head = head.clone();
                            pr.verdict = verdict;
                        }
                    }
                    if !state.prs.is_empty() {
                        state.review_phase(ts, REVIEW_FROM);
                    }
                }
                Effect::Merge => {
                    let prs = state.prs.clone();
                    for pr in &mut state.prs {
                        if merged_names(event, pr, &prs) {
                            pr.merged = true;
                        }
                    }
                    if !state.waits_in_planning() {
                        if state.prs.iter().all(|pr| pr.merged) {
                            state.round_over();
                            let left = matches!(get(event, "phases_left"), Value::Array(left) if !left.is_empty());
                            state.move_to(
                                if left {
                                    Phase::MergedPart
                                } else {
                                    Phase::Merged
                                },
                                ts,
                            );
                        } else {
                            state.review_phase(ts, REVIEW_FROM);
                        }
                    }
                }
                Effect::Ask => self.ask(state, event, ts, index),
                Effect::Settle => self.settle(state, event),
                Effect::Park => self.park(state, event, ts, index),
                Effect::Resume => {
                    state.parks.retain(|park| !self.resume_ends(park, event));
                    if !get(event, "brief").is_null() {
                        state.round();
                    }
                }
                Effect::Stowing => {
                    state.stow = Some(Stow::from_event(StowState::Stowing, event, index));
                }
                Effect::Stowed => {
                    state.stow = Some(Stow::from_event(StowState::Stowed, event, index));
                    for launch in &mut state.running {
                        launch.stowed = true;
                    }
                }
                Effect::StowFailed => {
                    let (cause, roles) = match &state.stow {
                        Some(stow) if stow.state == StowState::Stowing => {
                            (stow.cause.clone(), stow.roles.clone())
                        }
                        Some(_) | None => (Value::Null, Value::Array(Vec::new())),
                    };
                    state.stow = Some(Stow {
                        state: StowState::Failed,
                        cause,
                        roles,
                        since: ts.clone(),
                        i: index,
                        reason: Some(or_null(get(event, "reason"))),
                    });
                }
                Effect::Worktree => {
                    if let Value::String(ticket) = get(event, "ticket") {
                        if is(get(event, "event"), WorktreeAdded::KIND) {
                            if !state.ticket_worktrees.contains(ticket) {
                                state.ticket_worktrees.push(ticket.clone());
                            }
                        } else {
                            state.ticket_worktrees.retain(|open| open != ticket);
                        }
                    }
                }
            }
        }
        let nothing_left = nothing_left(event).map(|role| {
            (
                role,
                state
                    .session_ticket(get(event, "session"))
                    .map_or(Value::Null, Value::from),
                or_null(get(event, "session")),
            )
        });
        let (ended, running) = std::mem::take(&mut state.running)
            .into_iter()
            .partition(|launch| {
                ends_launch(event, launch)
                    || nothing_left
                        .as_ref()
                        .is_some_and(|(role, ticket, session)| {
                            !launch.handed
                                && launch.is_worker(role, ticket)
                                && same(&launch.session, session)
                        })
            });
        state.running = running;
        if let Some(builder) = Vec::into_iter(ended).find(Running::own_builder) {
            state.ended_builder = Some(builder.ended());
        }
        if let Some(role) = stow_answer(event) {
            state.stow_role(role, nothing_left.is_none());
        }
    }

    fn open(&self, state: &mut LifecycleState, event: &Value, ts: &Value) {
        if matches!(state.status, Status::Unknown | Status::Legacy) {
            state.status = Status::Open;
            state.path = get(event, "path").clone();
            state.opened_at = ts.clone();
            let phase = match alt(get(event, "path"), Value::from("")) {
                Value::String(path) => self.start_phase(&path),
                Value::Null
                | Value::Bool(_)
                | Value::Number(_)
                | Value::Array(_)
                | Value::Object(_) => Phase::Planning,
            };
            state.move_to(phase, ts);
            state.since = ts.clone();
        }
    }

    fn launch(&self, state: &mut LifecycleState, event: &Value, ts: &Value) {
        let past = items(&alt(get(event, "past_ask"), Value::Array(Vec::new())));
        let role = get(event, "role");
        if is(role, "builder") && state.builds_again() {
            state.move_to(Phase::Building, ts);
        }
        for ask in &mut state.asks {
            if past.iter().any(|id| same(&ask.id, id)) {
                ask.passed = true;
            }
        }
        state.parks.retain(|park| !self.launch_ends(park, event));
        for park in &mut state.parks {
            if !park.ask.is_null() && past.iter().any(|id| same(&park.ask, id)) {
                park.passed = true;
            }
        }
        state.stow = None;
        if let (Value::String(ticket), Value::String(session)) =
            (get(event, "ticket"), get(event, "session"))
        {
            state.tickets.insert(session.clone(), ticket.clone());
        }
        if is(role, "planner") && get(event, "ticket").is_null() {
            state.round_over();
        }
        if !is(role, "ops") {
            let ticket = or_null(get(event, "ticket"));
            state.running.retain(|launch| {
                !launch.stowed && !(same(&launch.role, role) && same(&launch.ticket, &ticket))
            });
            let launch = Running {
                role: role.clone(),
                ticket,
                session: or_null(get(event, "session")),
                builds: launch_ticket(get(event, "ticket"), get(event, "brief")),
                stowed: false,
                round: false,
                handed: false,
            };
            if launch.own_builder() {
                state.ended_builder = None;
            }
            state.running.push(launch);
        }
    }

    fn pr(&self, state: &mut LifecycleState, event: &Value, ts: &Value) {
        let url = get(event, "url");
        let repo = match url {
            Value::String(text) => PR_REPO
                .captures(text)
                .and_then(|found| found.get(1))
                .map_or_else(
                    || url.clone(),
                    |repo| Value::from(repo.as_str().to_ascii_lowercase()),
                ),
            Value::Null
            | Value::Bool(_)
            | Value::Number(_)
            | Value::Array(_)
            | Value::Object(_) => url.clone(),
        };
        let old = state.prs.iter().find(|pr| same(&pr.repo, &repo)).cloned();
        let number = match url {
            Value::String(text) => PR_NUMBER
                .captures(text)
                .and_then(|found| found.get(1))
                .map_or(Value::Null, |digits| number_of(digits.as_str())),
            Value::Null
            | Value::Bool(_)
            | Value::Number(_)
            | Value::Array(_)
            | Value::Object(_) => Value::Null,
        };
        let key = pr_key(url);
        if state.reviews_before.get(&key).is_none() {
            state.reviews_before.insert(key, state.reviews.len());
        }
        let verdict = state.verdict(get(event, "head"), url);
        state.prs.retain(|pr| !same(&pr.repo, &repo));
        state.prs.push(Pr {
            url: url.clone(),
            repo,
            head: get(event, "head").clone(),
            number,
            merged: old.is_some_and(|old| same(&old.url, url) && old.merged),
            verdict,
        });
        if !state.waits_in_planning() {
            state.review_phase(ts, self.phases);
        }
    }

    fn ask(&self, state: &mut LifecycleState, event: &Value, ts: &Value, index: u64) {
        let id = get(event, "id");
        let tickets = or_null(get(event, "tickets"));
        state.asks.push(Ask {
            id: id.clone(),
            text: get(event, "text").clone(),
            ts: ts.clone(),
            i: index,
            passed: false,
            tickets: tickets.clone(),
            script: get(event, "script").clone(),
        });
        if to_string(ts).as_str() < self.asked_parks_from {
            return;
        }
        let count = state.counts.bump(Asked::KIND);
        state.parks.push(Park {
            id: format!("asked-{count}"),
            kind: Waiting::KIND.to_owned(),
            cause: ParkCause::Known(Cause::Ask),
            typed: true,
            on: Value::from("Daniel"),
            reason: Value::from(format!("ask {}", text(id))),
            role: Value::Null,
            session: Value::Null,
            ticket: None,
            ask: id.clone(),
            since: ts.clone(),
            ts: ts.clone(),
            i: index,
            passed: false,
            origin: ParkOrigin::Asked { tickets },
        });
    }

    fn settle(&self, state: &mut LifecycleState, event: &Value) {
        let moves = RepoMoves::embedded();
        state.asks.retain(|ask| !settles(moves, event, ask));
        if is(get(event, "event"), MergeApproved::KIND) {
            state.parks.retain(|park| !park.old_wait_on_daniel());
        }
        let asks = &state.asks;
        state
            .parks
            .retain(|park| !(park.ask_wait() && asks.iter().all(|ask| !same(&ask.id, &park.ask))));
    }

    fn park(&self, state: &mut LifecycleState, event: &Value, ts: &Value, index: u64) {
        let kind = text(get(event, "event"));
        let count = state.counts.bump(&kind);
        let ask = get(event, "ask");
        if kind == Waiting::KIND && is(get(event, "cause"), "ask") && !ask.is_null() {
            state
                .parks
                .retain(|park| !(park.origin.asked() && same(&park.ask, ask)));
        }
        let cause = park_cause(event);
        let ticket = park_ticket(event, &cause, state);
        let builds = launch_ticket(
            &ticket.clone().map_or(Value::Null, Value::from),
            get(event, "brief"),
        );
        state.parks.push(Park {
            id: format!("{kind}-{count}"),
            kind,
            role: park_role(event, &cause),
            cause,
            typed: !get(event, "cause").is_null(),
            on: or_null(get(event, "on")),
            reason: or_null(get(event, "reason")),
            session: or_null(get(event, "session")),
            ticket,
            ask: or_null(ask),
            since: alt(get(event, "since"), ts.clone()),
            ts: ts.clone(),
            i: index,
            passed: false,
            origin: ParkOrigin::Event { builds },
        });
        if let Some(role) = stow_answer(event).filter(|_| nothing_left(event).is_none()) {
            state.answered_stow(role, &or_null(get(event, "session")));
        }
    }

    fn rules(&self, park: &Park) -> Option<&CauseRow> {
        match &park.cause {
            ParkCause::Known(cause) => self.cause(*cause),
            ParkCause::Other(_) => None,
        }
    }

    #[must_use]
    pub fn launch_ends(&self, park: &Park, event: &Value) -> bool {
        let rules = self.rules(park);
        let of_ticket = match &park.ticket {
            None => true,
            Some(ticket) => is(&or_null(get(event, "ticket")), ticket),
        };
        of_ticket
            && match rules {
                Some(rules) if park.typed => match rules.launch {
                    LaunchRule::Any => true,
                    LaunchRule::Role => park.role.is_null() || same(&park.role, get(event, "role")),
                    LaunchRule::Never => false,
                },
                Some(_) | None => park.kind != Held::KIND,
            }
    }

    #[must_use]
    pub fn resume_ends(&self, park: &Park, event: &Value) -> bool {
        let rules = self.rules(park);
        let id = get(event, "id");
        let by_id = !id.is_null()
            && is(id, &park.id)
            && (!park.typed
                || rules.is_some_and(|rules| match rules.resume {
                    ResumeRule::Id => true,
                    ResumeRule::Daniel => !get(event, "message").is_null(),
                    ResumeRule::Never => false,
                }));
        let by_all =
            *get(event, "all") == Value::Bool(true) && rules.is_some_and(|rules| rules.all);
        let by_old = id.is_null()
            && get(event, "all").is_null()
            && get(event, "brief").is_null()
            && !park.typed;
        by_id || by_all || by_old
    }

    #[must_use]
    pub fn problems(&self, state: &LifecycleState, event: &Value) -> Vec<String> {
        if team_line(event) {
            return Vec::new();
        }
        let task = text(get(event, "task"));
        let kind = text(get(event, "event"));
        let row = self.kind(&kind);
        let statuses = self.statuses(&kind);
        let taken = statuses.contains(&state.status)
            || (state.status == Status::Closed
                && same(get(event, "retro"), get(event, "task"))
                && statuses.contains(&Status::ClosedOwnRetro));
        if !taken {
            return vec![match state.status {
                Status::Closed => {
                    format!("{task} is closed, and a closed task takes no {kind}")
                }
                Status::Unknown | Status::Legacy => format!(
                    "{task} is not opened (no opened event), and it takes only {} before its opened, not {kind}",
                    listed(&self.kinds_taken(state.status), "and")
                ),
                Status::Open | Status::ClosedOwnRetro if kind == Opened::KIND => {
                    format!("{task} is opened already, at {}", text(&state.opened_at))
                }
                Status::Open | Status::ClosedOwnRetro => {
                    let status = state.status.name();
                    format!("{task} is {status}, and an {status} task takes no {kind}")
                }
            }];
        }
        let mut problems = Vec::new();
        if let Some(phases) = self.phases_taken(&kind)
            && !phases.contains(&state.phase)
        {
            let names: Vec<&str> = phases.iter().map(|phase| phase.name()).collect();
            problems.push(format!(
                "{task} is {} since {}, and {kind} is taken only while it is {}",
                state.phase.name(),
                text(&state.since),
                listed(&names, "or")
            ));
        }
        if row.and_then(|row| row.effect) == Some(Effect::Park) && get(event, "cause").is_null() {
            let mut causes: Vec<&str> =
                self.causes_of(&kind).into_iter().map(Cause::name).collect();
            causes.sort_unstable();
            problems.push(format!(
                "a {kind} needs a cause, one of {}",
                causes.join(", ")
            ));
        }
        if kind == Held::KIND
            && let Some(hold) = state
                .parks
                .iter()
                .find(|park| park.cause.is(Cause::DanielHold))
        {
            problems.push(format!(
                "{task} is on Daniel's hold already: {} since {}",
                hold.id,
                text(&hold.since)
            ));
        }
        let id = get(event, "id");
        if kind == Resumed::KIND && !id.is_null() {
            match state.parks.iter().find(|park| is(id, &park.id)) {
                None => {
                    let standing: Vec<&str> =
                        state.parks.iter().map(|park| park.id.as_str()).collect();
                    problems.push(format!(
                        "{task} has no standing park {}; its standing parks: {}",
                        text(id),
                        if standing.is_empty() {
                            "none".to_owned()
                        } else {
                            standing.join(", ")
                        }
                    ));
                }
                Some(park) if park.ask_wait() => problems.push(format!(
                    "{} is the wait on ask {}, which ends when the ask is answered (team answer), not with a resumed",
                    text(id),
                    text(&park.ask)
                )),
                Some(park)
                    if self
                        .rules(park)
                        .is_some_and(|rules| rules.resume == ResumeRule::Daniel)
                        && !self.resume_ends(park, event) =>
                {
                    problems.push(format!(
                        "{} is Daniel's hold, which only a resumed with message, Daniel's word, lifts",
                        text(id)
                    ));
                }
                Some(_) => {}
            }
        }
        if kind == PlanApproved::KIND
            && text(get(event, "by")) != "Daniel"
            && let Value::String(path) = &state.path
            && TABLE
                .path(path)
                .is_some_and(|row| row.plan == PlanRule::Daniel)
        {
            problems.push(daniel_only_refusal(&task, path));
        }
        if kind == Launch::KIND {
            let ticket = launch_ticket(get(event, "ticket"), get(event, "brief"))
                .map_or(Value::Null, Value::from);
            problems.extend(state.refusal(
                get(event, "task"),
                &alt(get(event, "role"), Value::from("")),
                &items(&alt(get(event, "past_ask"), Value::Array(Vec::new()))),
                false,
                &ticket,
            ));
        }
        let stowing = state
            .stow
            .as_ref()
            .filter(|stow| stow.state == StowState::Stowing);
        if kind == Stowing::KIND {
            if let Some(stow) = stowing {
                problems.push(format!(
                    "{task} is stowing already, since {}",
                    text(&stow.since)
                ));
            }
        } else if (kind == Stowed::KIND || kind == StowFailed::KIND) && stowing.is_none() {
            problems.push(format!("{kind} with no stowing of {task} standing"));
        }
        problems
    }

    fn kinds_taken(&self, status: Status) -> Vec<&'static str> {
        self.kinds
            .iter()
            .filter(|row| row.status.unwrap_or(self.default.status).contains(&status))
            .map(|row| row.kind)
            .collect()
    }

    #[must_use]
    pub fn check_lifecycle(&self, ledger: &str, from: Option<&str>) -> LifecycleReport {
        let mut tasks: HashMap<String, LifecycleState> = HashMap::new();
        let mut total = 0;
        let mut bad = Vec::new();
        for raw in raw_lines(ledger) {
            total += 1;
            if BLANK.is_match(raw) {
                continue;
            }
            let Ok(event) = serde_json::from_str::<Value>(raw) else {
                continue;
            };
            let event = as_read(&event);
            let (Value::String(task), Value::String(kind)) =
                (get(&event, "task"), get(&event, "event"))
            else {
                continue;
            };
            if team_line(&event) {
                continue;
            }
            let state = tasks.entry(task.clone()).or_default();
            let problems = self.problems(state, &event);
            if !problems.is_empty() {
                bad.push(BadLine {
                    line: total,
                    task: task.clone(),
                    event: kind.clone(),
                    ts: get(&event, "ts").clone(),
                    problems,
                });
            }
            self.step(state, &event);
        }
        LifecycleReport {
            total,
            from: from.map(str::to_owned),
            bad,
        }
    }
}

fn team_line(event: &Value) -> bool {
    get(event, "task").as_str() == Some(TEAM_TASK)
}

fn raw_lines(ledger: &str) -> impl Iterator<Item = &str> {
    let body = ledger.strip_suffix('\n').unwrap_or(ledger);
    body.split('\n').filter(move |_| !ledger.is_empty())
}

const REVIEW_FROM: &[Phase] = &[Phase::Building, Phase::InReview, Phase::AwaitingMerge];

struct Pattern(LazyLock<Option<Regex>>);

impl Pattern {
    fn is_match(&self, text: &str) -> bool {
        self.0
            .as_ref()
            .is_some_and(|pattern| pattern.is_match(text))
    }

    fn captures<'text>(&self, text: &'text str) -> Option<regex::Captures<'text>> {
        self.0.as_ref().and_then(|pattern| pattern.captures(text))
    }
}

macro_rules! patterns {
    ($($name:ident = $source:literal;)+) => {
        $(static $name: Pattern = Pattern(LazyLock::new(|| Regex::new($source).ok()));)+

        #[cfg(test)]
        static PATTERNS: &[(&str, &Pattern)] = &[$((stringify!($name), &$name),)+];
    };
}

patterns! {
    REPORT_READY = r"\A(review-ready|merged) ";
    PR_REPO = r"\Ahttps://github\.com/([^/]+/[^/]+)/";
    PR_NUMBER = r"/pull/([0-9]+)/?\n?\z";
    BLANK = r"\A\s*\n?\z";
    STOWED_WORD = r"(?i)\Astowed\b";
    NO_ROOM = "(?i)no room";
    LIMIT = "(?i)(usage|token|weekly|session) limit";
    SHUTDOWN = "(?i)stowed|shutdown|OS update|handoff";
    ASK_REASON = r"\Aask \S+\n?\z";
    TASK_ON = r"\At[0-9]+\n?\z";
    DENIAL = "(?i)denied|refused|deny rule|denial|permission prompt|auto mode";
    MACHINE = "(?i)load|memory|docker|daemon|restart|outage";
    ROOM_ROLE = "session:([a-z]+)";
    BUILD_BRIEF = r"\Abrief-(resume-)?build-(?<n>[0-9]{2})(-[0-9]+)?\n?\z";
    HTTP = r"\Ahttps?://";
}

#[derive(Debug, Clone, PartialEq)]
pub enum ParkCause {
    Known(Cause),
    Other(Value),
}

impl ParkCause {
    #[must_use]
    pub fn is(&self, cause: Cause) -> bool {
        *self == ParkCause::Known(cause)
    }

    fn from_value(value: &Value) -> ParkCause {
        match value {
            Value::String(name) => Cause::from_name(name)
                .map_or_else(|| ParkCause::Other(value.clone()), ParkCause::Known),
            Value::Null
            | Value::Bool(_)
            | Value::Number(_)
            | Value::Array(_)
            | Value::Object(_) => ParkCause::Other(value.clone()),
        }
    }
}

impl Serialize for ParkCause {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        match self {
            ParkCause::Known(cause) => cause.serialize(serializer),
            ParkCause::Other(value) => value.serialize(serializer),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum ParkOrigin {
    Asked { tickets: Value },
    Event { builds: Option<String> },
}

impl ParkOrigin {
    #[must_use]
    pub fn asked(&self) -> bool {
        match self {
            ParkOrigin::Asked { .. } => true,
            ParkOrigin::Event { .. } => false,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Park {
    pub id: String,
    pub kind: String,
    pub cause: ParkCause,
    pub typed: bool,
    pub on: Value,
    pub reason: Value,
    pub role: Value,
    pub session: Value,
    pub ticket: Option<String>,
    pub ask: Value,
    pub since: Value,
    pub ts: Value,
    pub i: u64,
    pub passed: bool,
    pub origin: ParkOrigin,
}

impl Park {
    #[must_use]
    pub fn ask_wait(&self) -> bool {
        self.typed && self.cause.is(Cause::Ask)
    }

    #[must_use]
    pub fn old_wait_on_daniel(&self) -> bool {
        self.kind == Waiting::KIND
            && !self.typed
            && (self.cause.is(Cause::Daniel) || self.cause.is(Cause::Ask))
    }
}

impl Serialize for Park {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut map = serializer.serialize_map(Some(16))?;
        map.serialize_entry("id", &self.id)?;
        map.serialize_entry("kind", &self.kind)?;
        map.serialize_entry("cause", &self.cause)?;
        map.serialize_entry("typed", &self.typed)?;
        map.serialize_entry("on", &self.on)?;
        map.serialize_entry("reason", &self.reason)?;
        map.serialize_entry("role", &self.role)?;
        map.serialize_entry("session", &self.session)?;
        map.serialize_entry("ticket", &self.ticket)?;
        map.serialize_entry("ask", &self.ask)?;
        map.serialize_entry("since", &self.since)?;
        map.serialize_entry("ts", &self.ts)?;
        map.serialize_entry("i", &self.i)?;
        map.serialize_entry("passed", &self.passed)?;
        match &self.origin {
            ParkOrigin::Asked { tickets } => {
                map.serialize_entry("asked", &true)?;
                map.serialize_entry("tickets", tickets)?;
            }
            ParkOrigin::Event { builds } => map.serialize_entry("builds", builds)?,
        }
        map.end()
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Withdrawal {
    pub ts: Value,
    pub message: Value,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Pr {
    pub url: Value,
    pub repo: Value,
    pub head: Value,
    pub number: Value,
    pub merged: bool,
    pub verdict: Value,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Review {
    pub head: Value,
    pub verdict: Value,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Ask {
    pub id: Value,
    pub text: Value,
    pub ts: Value,
    pub i: u64,
    pub passed: bool,
    pub tickets: Value,
    #[serde(skip_serializing_if = "Value::is_null")]
    pub script: Value,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Stow {
    pub state: StowState,
    pub cause: Value,
    pub roles: Value,
    pub since: Value,
    pub i: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<Value>,
}

impl Stow {
    fn from_event(state: StowState, event: &Value, index: u64) -> Stow {
        Stow {
            state,
            cause: or_null(get(event, "cause")),
            roles: alt(get(event, "roles"), Value::Array(Vec::new())),
            since: get(event, "ts").clone(),
            i: index,
            reason: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Running {
    pub role: Value,
    pub ticket: Value,
    pub session: Value,
    pub builds: Option<String>,
    pub stowed: bool,
    pub round: bool,
    pub handed: bool,
}

impl Running {
    fn ended(self) -> Running {
        Running {
            stowed: false,
            round: false,
            handed: false,
            ..self
        }
    }

    fn own_builder(&self) -> bool {
        is(&self.role, "builder") && self.ticket.is_null()
    }

    fn is_worker(&self, role: &str, ticket: &Value) -> bool {
        is(&self.role, role) && same(&self.ticket, ticket)
    }
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct OrderedMap<V>(Vec<(String, V)>);

impl<V> OrderedMap<V> {
    #[must_use]
    pub fn get(&self, key: &str) -> Option<&V> {
        self.0
            .iter()
            .find(|(name, _)| name == key)
            .map(|(_, value)| value)
    }

    pub fn insert(&mut self, key: String, value: V) {
        match self.0.iter_mut().find(|(name, _)| *name == key) {
            Some(entry) => entry.1 = value,
            None => self.0.push((key, value)),
        }
    }

    #[must_use]
    pub fn entries(&self) -> &[(String, V)] {
        &self.0
    }
}

impl OrderedMap<u64> {
    fn bump(&mut self, key: &str) -> u64 {
        let next = self.get(key).copied().unwrap_or(0) + 1;
        self.insert(key.to_owned(), next);
        next
    }
}

impl<V: Serialize> Serialize for OrderedMap<V> {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut map = serializer.serialize_map(Some(self.0.len()))?;
        for (key, value) in &self.0 {
            map.serialize_entry(key, value)?;
        }
        map.end()
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct LifecycleState {
    pub status: Status,
    pub path: Value,
    pub opened_at: Value,
    pub phase: Phase,
    pub since: Value,
    pub approval: Option<Approval>,
    pub withdrawal: Option<Withdrawal>,
    pub prs: Vec<Pr>,
    pub reviews: Vec<Review>,
    pub reviews_before: OrderedMap<usize>,
    pub parks: Vec<Park>,
    pub asks: Vec<Ask>,
    pub stow: Option<Stow>,
    pub tickets: OrderedMap<String>,
    pub running: Vec<Running>,
    pub ended_builder: Option<Running>,
    pub ticket_worktrees: Vec<String>,
    pub counts: OrderedMap<u64>,
    pub seen: u64,
}

impl Default for LifecycleState {
    fn default() -> Self {
        Self::new()
    }
}

impl LifecycleState {
    #[must_use]
    pub fn new() -> LifecycleState {
        LifecycleState {
            status: Status::Unknown,
            path: Value::Null,
            opened_at: Value::Null,
            phase: Phase::Planning,
            since: Value::Null,
            approval: None,
            withdrawal: None,
            prs: Vec::new(),
            reviews: Vec::new(),
            reviews_before: OrderedMap::default(),
            parks: Vec::new(),
            asks: Vec::new(),
            stow: None,
            tickets: OrderedMap::default(),
            running: Vec::new(),
            ended_builder: None,
            ticket_worktrees: Vec::new(),
            counts: OrderedMap::default(),
            seen: 0,
        }
    }

    #[must_use]
    pub fn to_json(&self) -> Value {
        serde_json::to_value(self).unwrap_or(Value::Null)
    }

    fn move_to(&mut self, phase: Phase, ts: &Value) {
        if self.phase != phase {
            self.phase = phase;
            self.since = ts.clone();
        }
    }

    fn builder_returns(&mut self) {
        self.running
            .extend(self.ended_builder.take().map(|builder| Running {
                round: true,
                ..builder
            }));
    }

    fn round(&mut self) {
        self.builder_returns();
        for launch in &mut self.running {
            if launch.own_builder() {
                launch.handed = true;
            }
        }
    }

    fn round_over(&mut self) {
        let (returned, running): (Vec<Running>, Vec<Running>) = std::mem::take(&mut self.running)
            .into_iter()
            .partition(|launch| launch.round);
        self.running = running;
        for launch in &mut self.running {
            launch.handed = false;
        }
        if let Some(builder) = Vec::into_iter(returned).next() {
            self.ended_builder = Some(builder.ended());
        }
    }

    fn session_ticket(&self, session: &Value) -> Option<String> {
        match session {
            Value::String(session) => self.tickets.get(session).cloned(),
            Value::Null
            | Value::Bool(_)
            | Value::Number(_)
            | Value::Array(_)
            | Value::Object(_) => None,
        }
    }

    fn answered_stow(&mut self, role: &str, session: &Value) {
        let ticket = self.session_ticket(session);
        let worker = Running {
            role: Value::from(role),
            ticket: ticket.clone().map_or(Value::Null, Value::from),
            session: session.clone(),
            builds: ticket,
            stowed: false,
            round: false,
            handed: false,
        };
        let runs = self
            .running
            .iter()
            .any(|launch| launch.is_worker(role, &worker.ticket));
        if runs {
            return;
        }
        if worker.own_builder() {
            self.builder_returns();
        } else {
            self.running.push(worker);
        }
    }

    fn stow_role(&mut self, role: &str, left: bool) {
        let runs = self.running.iter().any(|launch| is(&launch.role, role));
        let Some(Stow {
            state,
            roles: Value::Array(roles),
            ..
        }) = &mut self.stow
        else {
            return;
        };
        let (adds, drops) = match state {
            StowState::Stowing => (runs, !runs),
            StowState::Stowed => (runs && left, false),
            StowState::Failed => (false, false),
        };
        if drops {
            roles.retain(|named| !is(named, role));
        } else if adds && !roles.iter().any(|named| is(named, role)) {
            roles.push(Value::from(role));
        }
    }

    fn waits_in_planning(&self) -> bool {
        self.phase == Phase::Planning
            && self.approval != Some(Approval::Approved)
            && matches!(&self.path, Value::String(path) if TABLE.path(path).is_some_and(|row| row.plan == PlanRule::Daniel))
    }

    fn builds_again(&self) -> bool {
        matches!(
            self.phase,
            Phase::Planning | Phase::MergedPart | Phase::Merged
        ) && self.approval != Some(Approval::Withdrawn)
            && !self.waits_in_planning()
    }

    fn verdict(&self, head: &Value, url: &Value) -> Value {
        let before = self.reviews_before.get(&pr_key(url));
        self.reviews
            .iter()
            .skip(before.copied().unwrap_or(0))
            .rev()
            .find(|review| same_head(&review.head, head))
            .map_or(Value::Null, |review| or_null(&review.verdict))
    }

    fn review_phase(&mut self, ts: &Value, from: &[Phase]) {
        if from.contains(&self.phase) {
            let open: Vec<&Pr> = self.prs.iter().filter(|pr| !pr.merged).collect();
            let passed = !open.is_empty() && open.iter().all(|pr| is(&pr.verdict, "pass"));
            self.move_to(
                if passed {
                    Phase::AwaitingMerge
                } else {
                    Phase::InReview
                },
                ts,
            );
        }
    }

    #[must_use]
    pub fn launch_refusal(
        &self,
        task: &str,
        role: &str,
        past: &[String],
        hint: bool,
        ticket: Option<&str>,
    ) -> Vec<String> {
        let past: Vec<Value> = past.iter().map(|id| Value::from(id.as_str())).collect();
        self.refusal(
            &Value::from(task),
            &Value::from(role),
            &past,
            hint,
            &ticket.map_or(Value::Null, Value::from),
        )
    }

    fn refusal(
        &self,
        task: &Value,
        role: &Value,
        past: &[Value],
        hint: bool,
        ticket: &Value,
    ) -> Vec<String> {
        let task = text(task);
        match self.status {
            Status::Closed => return vec![format!("{task} is closed")],
            Status::Unknown | Status::Legacy | Status::ClosedOwnRetro => {
                return vec![format!(
                    "{task} is not open: the ledger has no opened event for it"
                )];
            }
            Status::Open => {}
        }
        let mut refusals = Vec::new();
        if !is(role, "ops") {
            if let Some(hold) = self
                .parks
                .iter()
                .rev()
                .find(|park| park.cause.is(Cause::DanielHold))
            {
                refusals.push(format!(
                    "{task} is on Daniel's hold since {} ({}): {}; only Daniel's word lifts it: team-log {task} resumed id={} message=<their message id>",
                    text(&hold.since),
                    hold.id,
                    text(&hold.reason),
                    hold.id
                ));
            }
            for ask in &self.asks {
                let holds = ask.tickets.is_null()
                    || (!ticket.is_null()
                        && items(&ask.tickets).iter().any(|one| same(one, ticket)));
                if !ask.passed && !past.iter().any(|id| same(&ask.id, id)) && holds {
                    let mut refusal = format!(
                        "{task} has an unanswered ask, {}, since {}",
                        text(&ask.id),
                        text(&ask.ts)
                    );
                    if hint {
                        refusal.push_str(&format!(
                            "; launch past it with --past-ask {}",
                            text(&ask.id)
                        ));
                    }
                    refusals.push(refusal);
                }
            }
            for id in past {
                if !self.asks.iter().any(|ask| same(&ask.id, id)) {
                    refusals.push(format!(
                        "--past-ask {} names no unanswered ask of {task}",
                        text(id)
                    ));
                }
            }
        }
        if is(role, "builder") || is(role, "reviewer") {
            if self.approval == Some(Approval::Withdrawn) {
                let (ts, message) = self.withdrawal.as_ref().map_or_else(
                    || ("null".to_owned(), "null".to_owned()),
                    |withdrawal| (text(&withdrawal.ts), text(door_id(&withdrawal.message))),
                );
                refusals.push(format!(
                    "{task}'s plan approval was withdrawn at {ts} in Discord message {message}, so it takes no {} until Daniel approves the plan again (plan-approved by=Daniel)",
                    text(role)
                ));
            } else if self.phase == Phase::Planning
                && let Value::String(path) = &self.path
                && TABLE.path(path).is_some_and(PathRow::waits_for_a_plan)
            {
                refusals.push(format!(
                    "{task} is {} {path} task with no approved plan (no plan-approved), so it takes no {} yet",
                    article(path),
                    text(role)
                ));
            }
        }
        refusals
    }
}

fn article(path: &str) -> &'static str {
    if path.starts_with(['a', 'e', 'i', 'o', 'u']) {
        "an"
    } else {
        "a"
    }
}

#[must_use]
pub fn daniel_only_refusal(task: &str, path: &str) -> String {
    let article = article(path);
    format!(
        "{task} is {article} {path} task, whose plan only Daniel approves: ask them with team ask {task} plan --file <question>, then team-log {task} plan-approved by=Daniel ask=<id> message=<id>"
    )
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct BadLine {
    pub line: u64,
    pub task: String,
    pub event: String,
    pub ts: Value,
    pub problems: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct LifecycleReport {
    pub total: u64,
    pub from: Option<String>,
    pub bad: Vec<BadLine>,
}

#[must_use]
pub fn legacy_cause(event: &Value) -> Cause {
    let reason = to_string(&alt(get(event, "reason"), Value::from("")));
    let on = to_string(&alt(get(event, "on"), Value::from("")));
    let who = on.to_ascii_lowercase();
    let both = format!("{reason} {on}");
    let kind = get(event, "event");
    if is(kind, Paused::KIND) && STOWED_WORD.is_match(&reason) {
        Cause::Stow
    } else if NO_ROOM.is_match(&reason) {
        Cause::Room
    } else if LIMIT.is_match(&both) {
        Cause::Limit
    } else if SHUTDOWN.is_match(&reason) {
        Cause::Shutdown
    } else if is(kind, Held::KIND) {
        Cause::DanielHold
    } else if is(kind, Waiting::KIND) && ASK_REASON.is_match(&reason) {
        Cause::Ask
    } else if is(kind, Waiting::KIND) && (who == "daniel" || who.is_empty()) {
        Cause::Daniel
    } else if is(kind, Waiting::KIND) {
        Cause::Outside
    } else if is(kind, Blocked::KIND) && TASK_ON.is_match(&who) {
        Cause::Task
    } else if is(kind, Blocked::KIND) && DENIAL.is_match(&reason) {
        Cause::Denial
    } else if is(kind, Blocked::KIND) {
        Cause::Worker
    } else if is(kind, Paused::KIND) && MACHINE.is_match(&both) {
        Cause::Machine
    } else {
        Cause::Worker
    }
}

#[must_use]
pub fn park_cause(event: &Value) -> ParkCause {
    let cause = get(event, "cause");
    if truthy(cause) {
        ParkCause::from_value(cause)
    } else {
        ParkCause::Known(legacy_cause(event))
    }
}

fn stow_answer(event: &Value) -> Option<&str> {
    match get(event, "role") {
        Value::String(role)
            if role != "ops"
                && is(get(event, "event"), Paused::KIND)
                && park_cause(event).is(Cause::Stow) =>
        {
            Some(role)
        }
        Value::Null
        | Value::Bool(_)
        | Value::Number(_)
        | Value::String(_)
        | Value::Array(_)
        | Value::Object(_) => None,
    }
}

fn park_role(event: &Value, cause: &ParkCause) -> Value {
    let role = get(event, "role");
    if truthy(role) {
        return role.clone();
    }
    if !cause.is(Cause::Room) {
        return Value::Null;
    }
    match get(event, "reason") {
        Value::String(reason) => ROOM_ROLE
            .captures(reason)
            .and_then(|found| found.get(1))
            .map_or(Value::Null, |role| Value::from(role.as_str())),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::Array(_) | Value::Object(_) => {
            Value::Null
        }
    }
}

fn park_ticket(event: &Value, cause: &ParkCause, state: &LifecycleState) -> Option<String> {
    if let Value::String(session) = get(event, "session")
        && let Some(ticket) = state.tickets.get(session)
    {
        return Some(ticket.clone());
    }
    if !cause.is(Cause::Room) && !cause.is(Cause::Limit) {
        return None;
    }
    brief_ticket(get(event, "brief")).filter(|ticket| state.ticket_worktrees.contains(ticket))
}

fn brief_ticket(brief: &Value) -> Option<String> {
    match brief {
        Value::String(brief) => BUILD_BRIEF
            .captures(brief)
            .and_then(|found| found.name("n"))
            .map(|ticket| ticket.as_str().to_owned()),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::Array(_) | Value::Object(_) => {
            None
        }
    }
}

#[must_use]
pub fn launch_ticket(ticket: &Value, brief: &Value) -> Option<String> {
    match ticket {
        Value::String(ticket) => Some(ticket.clone()),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::Array(_) | Value::Object(_) => {
            brief_ticket(brief)
        }
    }
}

fn nothing_left(event: &Value) -> Option<&str> {
    stow_answer(event).filter(|_| get(event, "work_left") == &Value::Bool(false))
}

fn ends_launch(event: &Value, launch: &Running) -> bool {
    let kind = get(event, "event");
    if launch.ticket.is_null() {
        (is(kind, Done::KIND) && same(get(event, "role"), &launch.role))
            || (is(kind, crate::event::Review::KIND) && is(&launch.role, "reviewer"))
            || ((is(kind, TicketDone::KIND)
                || (is(kind, crate::event::Pr::KIND)
                    && get(event, "on_pass") != &Value::Bool(true)))
                && is(&launch.role, "builder"))
    } else {
        (is(kind, Done::KIND) && same(get(event, "session"), &launch.session))
            || (is(kind, TicketDone::KIND) && same(get(event, "ticket"), &launch.ticket))
    }
}

fn merged_names(event: &Value, pr: &Pr, prs: &[Pr]) -> bool {
    if !is(get(event, "event"), Merged::KIND) {
        return false;
    }
    let url = get(event, "url");
    if !url.is_null() {
        return same(url, &pr.url);
    }
    !pr.number.is_null()
        && to_string(get(event, "pr")) == to_string(&pr.number)
        && (prs
            .iter()
            .filter(|other| same(&other.number, &pr.number))
            .count()
            == 1
            || same_head(get(event, "head"), &pr.head))
}

fn settles(moves: &RepoMoves, event: &Value, ask: &Ask) -> bool {
    let kind = get(event, "event");
    if is(kind, Answered::KIND) && same(get(event, "id"), &ask.id) {
        return true;
    }
    if is(kind, MergePreapproved::KIND) && same(get(event, "ask"), &ask.id) {
        return true;
    }
    let Value::String(url) = get(event, "url") else {
        return false;
    };
    if !is(kind, MergeApproved::KIND) || !ask.script.is_null() || !HTTP.is_match(url) {
        return false;
    }
    let url = moves.canonical_url(url);
    let url = url.strip_suffix('/').unwrap_or(&url);
    let asked = moves.canonical_text(&to_string(&alt(&ask.text, Value::from(""))));
    let mut rest = asked.as_str();
    while let Some(at) = rest.find(url) {
        let found = rest.get(at..).unwrap_or_default();
        if !found
            .strip_prefix(url)
            .is_some_and(|after| after.starts_with(|next: char| next.is_ascii_digit()))
        {
            return true;
        }
        let mut characters = found.chars();
        characters.next();
        rest = characters.as_str();
    }
    false
}

fn pr_key(url: &Value) -> String {
    let url = to_string(url);
    url.strip_suffix('/').unwrap_or(&url).to_owned()
}

#[must_use]
pub fn same_head(a: &Value, b: &Value) -> bool {
    let (Value::String(a), Value::String(b)) = (a, b) else {
        return false;
    };
    let n = a.chars().count().min(b.chars().count());
    n >= 7
        && a.chars()
            .take(n)
            .map(|character| character.to_ascii_lowercase())
            .eq(b
                .chars()
                .take(n)
                .map(|character| character.to_ascii_lowercase()))
}

fn listed(items: &[&str], word: &str) -> String {
    match items.split_last() {
        Some((last, rest)) if !rest.is_empty() => format!("{} {word} {last}", rest.join(", ")),
        Some(_) | None => items.join(""),
    }
}

fn number_of(digits: &str) -> Value {
    digits.parse::<u64>().map_or_else(
        |_| {
            digits
                .parse::<f64>()
                .ok()
                .and_then(Number::from_f64)
                .map_or(Value::Null, Value::Number)
        },
        Value::from,
    )
}

static NULL: Value = Value::Null;

pub(crate) fn get<'event>(event: &'event Value, key: &str) -> &'event Value {
    event.get(key).unwrap_or(&NULL)
}

pub(crate) fn truthy(value: &Value) -> bool {
    !matches!(value, Value::Null | Value::Bool(false))
}

pub(crate) fn alt(value: &Value, otherwise: Value) -> Value {
    if truthy(value) {
        value.clone()
    } else {
        otherwise
    }
}

pub(crate) fn or_null(value: &Value) -> Value {
    alt(value, Value::Null)
}

fn is(value: &Value, text: &str) -> bool {
    matches!(value, Value::String(found) if found == text)
}

fn items(value: &Value) -> Vec<Value> {
    match value {
        Value::Array(items) => items.clone(),
        Value::Object(fields) => fields.values().cloned().collect(),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => Vec::new(),
    }
}

pub(crate) fn text(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::Array(_) | Value::Object(_) => {
            value.to_string()
        }
    }
}

fn to_string(value: &Value) -> String {
    text(value)
}

pub(crate) fn same(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(a), Value::Number(b)) => a.as_f64() == b.as_f64(),
        (Value::Array(a), Value::Array(b)) => {
            a.len() == b.len() && a.iter().zip(b).all(|(a, b)| same(a, b))
        }
        (Value::Object(a), Value::Object(b)) => {
            a.len() == b.len()
                && a.iter()
                    .all(|(key, value)| b.get(key).is_some_and(|other| same(value, other)))
        }
        (Value::Null, Value::Null) => true,
        (Value::Bool(a), Value::Bool(b)) => a == b,
        (Value::String(a), Value::String(b)) => a == b,
        (
            Value::Null
            | Value::Bool(_)
            | Value::Number(_)
            | Value::String(_)
            | Value::Array(_)
            | Value::Object(_),
            _,
        ) => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_pattern_compiles() {
        let broken: Vec<&str> = PATTERNS
            .iter()
            .filter(|(_, pattern)| pattern.0.is_none())
            .map(|(name, _)| *name)
            .collect();
        assert_eq!(broken, Vec::<&str>::new(), "patterns that do not compile");
    }
}
