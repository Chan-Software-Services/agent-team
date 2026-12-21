use crate::effect::EffectState;
use crate::finding::FindingState;
use crate::item::ItemState;
use crate::lease::State as LeaseState;
use crate::lifecycle::{Cause, Phase, Status};
use crate::plan::{PlanState, VersionState};
use crate::proposal::ProposalState;
use crate::session::{SessionActivity, SessionLife};
use crate::word::WordState;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Group {
    pub label: &'static str,
    pub states: Vec<&'static str>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Machine {
    pub name: &'static str,
    pub groups: Vec<Group>,
}

impl Machine {
    #[must_use]
    pub fn states_cell(&self) -> String {
        self.groups
            .iter()
            .map(|group| {
                let states = group
                    .states
                    .iter()
                    .map(|state| format!("`{state}`"))
                    .collect::<Vec<_>>()
                    .join(", ");
                if group.label.is_empty() {
                    states
                } else {
                    format!("{} {states}", group.label)
                }
            })
            .collect::<Vec<_>>()
            .join("; ")
    }
}

fn group<T: Copy>(label: &'static str, all: &[T], name: impl Fn(T) -> &'static str) -> Group {
    Group {
        label,
        states: all.iter().copied().map(name).collect(),
    }
}

fn machine(name: &'static str, groups: Vec<Group>) -> Machine {
    Machine { name, groups }
}

#[must_use]
pub fn built() -> Vec<Machine> {
    vec![
        machine(
            "Task lifecycle",
            vec![
                group("status", Status::ALL, Status::name),
                group("phase", Phase::ALL, Phase::name),
                group("park cause", Cause::ALL, Cause::name),
            ],
        ),
        machine(
            "Plan",
            vec![
                group("plan", PlanState::ALL, PlanState::name),
                group("version", VersionState::ALL, VersionState::name),
            ],
        ),
        machine(
            "Proposal",
            vec![group("", ProposalState::ALL, ProposalState::name)],
        ),
        machine(
            "Item (request, attention item, notice, hand-off, to-do)",
            vec![group("", ItemState::ALL, ItemState::name)],
        ),
        machine(
            "Finding",
            vec![group("", FindingState::ALL, FindingState::name)],
        ),
        machine(
            "Effect",
            vec![group("", EffectState::ALL, EffectState::name)],
        ),
        machine("Word", vec![group("", WordState::ALL, WordState::name)]),
        machine(
            "Session",
            vec![
                group("life", SessionLife::ALL, SessionLife::name),
                group("activity", SessionActivity::ALL, SessionActivity::name),
            ],
        ),
        machine(
            "Lease and fence",
            vec![group(
                "",
                &[LeaseState::Held, LeaseState::Released],
                LeaseState::word,
            )],
        ),
    ]
}
