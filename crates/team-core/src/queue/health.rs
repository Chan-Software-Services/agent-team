use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fmt;
use std::time::{Duration, SystemTime};

use team_model::event::ProposalKind;
use team_model::ids::{ProposalId, Ts};
use team_model::proposal::{ProposalState, Readiness};

use super::{Item, View, elapsed};

const DAY: Duration = Duration::from_secs(86_400);
pub const UNOWNED_AFTER: Duration = Duration::from_secs(48 * 3_600);
pub const IDLE_AFTER: Duration = Duration::from_secs(72 * 3_600);
pub const STOWED_LOOK_AFTER: Duration = Duration::from_secs(7 * 86_400);
const NAMED_IN_A_TEXT: usize = 5;

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Target {
    Task(String),
    Step(String),
    Proposal(ProposalId),
    Date(String),
    Daniel,
    Words(String),
}

impl fmt::Display for Target {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Target::Task(task) => out.write_str(task),
            Target::Step(step) => write!(out, "step {step}"),
            Target::Proposal(id) => write!(out, "{id}"),
            Target::Date(date) => out.write_str(date),
            Target::Daniel => out.write_str("Daniel"),
            Target::Words(words) => write!(out, "\"{words}\""),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hold {
    pub target: Target,
    pub since: Ts,
    pub broken: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Blocker {
    pub open: bool,
    pub last: String,
    pub stowed: bool,
    pub parked: bool,
    pub pr: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Root {
    pub target: Target,
    pub proposals: Vec<ProposalId>,
    pub since: Option<Ts>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Health {
    pub findings: Vec<Finding>,
    pub roots: Vec<Root>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FindingKind {
    WaitBroken,
    BlockerUnowned,
    BlockerIdle,
    TriageUnowned,
    ApprovalsWaiting,
    ReadyUnopened,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Owner {
    Daniel,
    Coordinator,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Finding {
    pub kind: FindingKind,
    pub about: Option<String>,
    pub owner: Owner,
    pub proposals: Vec<ProposalId>,
    pub next: String,
    pub text: String,
}

impl FindingKind {
    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            FindingKind::WaitBroken => "wait-broken",
            FindingKind::BlockerUnowned => "blocker-unowned",
            FindingKind::BlockerIdle => "blocker-idle",
            FindingKind::TriageUnowned => "triage-unowned",
            FindingKind::ApprovalsWaiting => "approvals-waiting",
            FindingKind::ReadyUnopened => "queue-ready",
        }
    }
}

impl Finding {
    fn new(
        kind: FindingKind,
        about: Option<String>,
        proposals: Vec<ProposalId>,
        says: &str,
        next: String,
    ) -> Finding {
        Finding {
            kind,
            about,
            owner: Owner::Coordinator,
            proposals,
            text: format!("queue: {says}; next: {next}"),
            next,
        }
    }

    #[must_use]
    pub fn name(&self) -> String {
        let kind = self.kind.as_str();
        self.about
            .as_ref()
            .map_or_else(|| kind.to_owned(), |about| format!("{kind}:{about}"))
    }
}

fn named(ids: &[ProposalId]) -> String {
    let mut shown: Vec<String> = ids
        .iter()
        .take(NAMED_IN_A_TEXT)
        .map(ToString::to_string)
        .collect();
    if ids.len() > NAMED_IN_A_TEXT {
        shown.push(format!("and {} more", ids.len() - NAMED_IN_A_TEXT));
    }
    shown.join(", ")
}

fn wait_on(what: &str, ids: &[ProposalId]) -> String {
    let count = match ids {
        [_] => "1 proposal waits".to_owned(),
        _ => format!("{} proposals wait", ids.len()),
    };
    format!("{count} on {what}: {}", named(ids))
}

fn days(age: Duration) -> String {
    match age.as_secs() / DAY.as_secs() {
        1 => "1 day".to_owned(),
        days => format!("{days} days"),
    }
}

fn free(item: &Item) -> bool {
    match item.readiness {
        Readiness::Opened | Readiness::Taken | Readiness::Finished => false,
        Readiness::Ready | Readiness::Waiting | Readiness::Unranked => true,
    }
}

#[derive(Default)]
struct Behind {
    all: BTreeSet<ProposalId>,
    approved: BTreeMap<ProposalId, Ts>,
}

struct Graph<'view> {
    items: BTreeMap<&'view ProposalId, &'view Item>,
    takers: HashMap<&'view ProposalId, &'view ProposalId>,
    roots: HashMap<&'view ProposalId, BTreeSet<Target>>,
}

type Edges<'view> = HashMap<&'view ProposalId, Vec<&'view ProposalId>>;

fn walk<'view>(
    from: &'view ProposalId,
    edges: &Edges<'view>,
    seen: &mut HashSet<&'view ProposalId>,
) -> Vec<&'view ProposalId> {
    let steps = |id| edges.get(id).into_iter().flatten().copied();
    let mut left = Vec::new();
    if !seen.insert(from) {
        return left;
    }
    let mut path = vec![(from, steps(from))];
    while let Some((id, rest)) = path.last_mut() {
        if let Some(next) = rest.next() {
            if seen.insert(next) {
                path.push((next, steps(next)));
            }
        } else {
            left.push(*id);
            path.pop();
        }
    }
    left
}

fn circles_ends_first<'view>(after: &Edges<'view>) -> Vec<BTreeSet<&'view ProposalId>> {
    let mut before: Edges<'view> = HashMap::new();
    for (id, targets) in after {
        for target in targets {
            before.entry(target).or_default().push(id);
        }
    }
    let mut seen = HashSet::new();
    let order: Vec<&ProposalId> = after
        .keys()
        .flat_map(|id| walk(id, after, &mut seen))
        .collect();
    let mut seen = HashSet::new();
    let mut circles: Vec<BTreeSet<&ProposalId>> = order
        .into_iter()
        .rev()
        .map(|id| walk(id, &before, &mut seen).into_iter().collect())
        .filter(|circle: &BTreeSet<_>| !circle.is_empty())
        .collect();
    circles.reverse();
    circles
}

impl<'view> Graph<'view> {
    fn new(view: &'view View) -> Graph<'view> {
        let items: BTreeMap<&ProposalId, &Item> =
            view.items().map(|item| (&item.id, item)).collect();
        let takers = items
            .values()
            .flat_map(|item| item.takes.iter().map(|taken| (taken, &item.id)))
            .filter(|(taken, taker)| taken != taker)
            .collect();
        let mut graph = Graph {
            items,
            takers,
            roots: HashMap::new(),
        };
        let after: Edges<'view> = graph
            .items
            .keys()
            .map(|id| (*id, graph.after(id)))
            .collect();
        for circle in circles_ends_first(&after) {
            let next: Vec<&ProposalId> = circle
                .iter()
                .filter_map(|id| after.get(id))
                .flatten()
                .copied()
                .collect();
            let mut roots: BTreeSet<Target> = next
                .iter()
                .filter_map(|id| graph.roots.get(id))
                .flatten()
                .cloned()
                .collect();
            if let Some(first) = circle
                .first()
                .filter(|_| next.iter().any(|id| circle.contains(id)))
            {
                roots.insert(Target::Proposal((*first).clone()));
            } else {
                roots.extend(circle.iter().flat_map(|id| graph.ends_at(id)));
            }
            graph
                .roots
                .extend(circle.into_iter().map(|id| (id, roots.clone())));
        }
        graph
    }

    fn after(&self, id: &ProposalId) -> Vec<&'view ProposalId> {
        let Some(item) = self.items.get(id) else {
            return Vec::new();
        };
        match item.readiness {
            Readiness::Opened | Readiness::Finished => Vec::new(),
            Readiness::Taken => self.takers.get(id).copied().into_iter().collect(),
            Readiness::Ready | Readiness::Waiting | Readiness::Unranked => item
                .holds
                .iter()
                .filter_map(|hold| self.queued(&hold.target))
                .collect(),
        }
    }

    fn queued(&self, target: &Target) -> Option<&'view ProposalId> {
        match target {
            Target::Proposal(id) => self.items.get_key_value(id).map(|(id, _)| *id),
            Target::Task(_)
            | Target::Step(_)
            | Target::Date(_)
            | Target::Daniel
            | Target::Words(_) => None,
        }
    }

    fn ends_at(&self, id: &'view ProposalId) -> Vec<Target> {
        let Some(item) = self.items.get(id) else {
            return Vec::new();
        };
        if let Some(task) = &item.opened {
            return vec![Target::Task(task.to_string())];
        }
        if item.readiness == Readiness::Taken {
            return Vec::new();
        }
        if item.holds.is_empty() {
            return vec![Target::Proposal(id.clone())];
        }
        item.holds
            .iter()
            .filter(|hold| self.queued(&hold.target).is_none())
            .map(|hold| hold.target.clone())
            .collect()
    }

    fn roots_of(&self, target: &Target) -> BTreeSet<Target> {
        self.queued(target)
            .and_then(|id| self.roots.get(id))
            .cloned()
            .unwrap_or_else(|| BTreeSet::from([target.clone()]))
    }

    fn behind(&self) -> BTreeMap<Target, Behind> {
        let mut behind: BTreeMap<Target, Behind> = BTreeMap::new();
        for item in self.items.values().filter(|item| free(item)) {
            for hold in &item.holds {
                for root in self.roots_of(&hold.target) {
                    let behind = behind.entry(root).or_default();
                    behind.all.insert(item.id.clone());
                    if let Some(approved) = &item.approved {
                        let since = approved.max(&hold.since);
                        behind
                            .approved
                            .entry(item.id.clone())
                            .and_modify(|known| {
                                if since < known {
                                    known.clone_from(since);
                                }
                            })
                            .or_insert_with(|| since.clone());
                    }
                }
            }
        }
        behind
    }
}

fn roots(behind: &BTreeMap<Target, Behind>) -> Vec<Root> {
    let mut roots: Vec<Root> = behind
        .iter()
        .filter(|(_, behind)| !behind.approved.is_empty())
        .map(|(target, behind)| Root {
            target: target.clone(),
            proposals: behind.approved.keys().cloned().collect(),
            since: behind.approved.values().min().cloned(),
        })
        .collect();
    roots.sort_by(|one, other| {
        other
            .proposals
            .len()
            .cmp(&one.proposals.len())
            .then_with(|| one.since.cmp(&other.since))
    });
    roots
}

fn broken_waits(view: &View, graph: &Graph<'_>) -> Vec<Finding> {
    let mut broken: BTreeMap<&Target, BTreeSet<ProposalId>> = BTreeMap::new();
    for item in graph.items.values().filter(|item| free(item)) {
        for hold in item.holds.iter().filter(|hold| hold.broken) {
            broken
                .entry(&hold.target)
                .or_default()
                .insert(item.id.clone());
        }
    }
    broken
        .into_iter()
        .map(|(target, waiting)| {
            let why = match target {
                Target::Task(task) => {
                    let pr = view
                        .blockers
                        .get(task)
                        .and_then(|blocker| blocker.pr.as_ref())
                        .map(|pr| format!(" (its pull request: {pr})"))
                        .unwrap_or_default();
                    format!("{task} closed and its whole plan never merged{pr}")
                }
                Target::Proposal(_)
                | Target::Step(_)
                | Target::Date(_)
                | Target::Daniel
                | Target::Words(_) => format!("{target} was dropped or expired"),
            };
            let waiting = Vec::from_iter(waiting);
            Finding::new(
                FindingKind::WaitBroken,
                Some(target.to_string()),
                waiting.clone(),
                &format!(
                    "the queue cannot see the wait on {target} met: {why}; {}",
                    wait_on("it", &waiting)
                ),
                "change the wait with team queue amend or team queue ready".to_owned(),
            )
        })
        .collect()
}

fn unowned(graph: &Graph<'_>, behind: &BTreeMap<Target, Behind>, now: SystemTime) -> Vec<Finding> {
    behind
        .iter()
        .filter_map(|(target, behind)| {
            let item = graph.items.get(graph.queued(target)?)?;
            let age = elapsed(&item.free_since, now)?;
            if item.readiness != Readiness::Ready || age < UNOWNED_AFTER {
                return None;
            }
            let waiting = Vec::from_iter(behind.all.iter().cloned());
            Some(Finding::new(
                FindingKind::BlockerUnowned,
                Some(target.to_string()),
                waiting.clone(),
                &format!(
                    "{target} could have started {} ago and has no task; {}",
                    days(age),
                    wait_on("it", &waiting)
                ),
                format!("team-open --queued {target}"),
            ))
        })
        .collect()
}

fn idle(view: &View, behind: &BTreeMap<Target, Behind>, now: SystemTime) -> Vec<Finding> {
    behind
        .iter()
        .filter_map(|(target, behind)| {
            let task = target.to_string();
            let blocker = view.blockers.get(&task)?;
            let age = elapsed(&blocker.last, now)?;
            if !blocker.open || blocker.parked {
                return None;
            }
            let (limit, waiting, state, next): (_, Vec<ProposalId>, _, _) = if blocker.stowed {
                (
                    STOWED_LOOK_AFTER,
                    behind.approved.keys().cloned().collect(),
                    "is stowed and has",
                    format!("look at whether to resume {task}"),
                )
            } else {
                (
                    IDLE_AFTER,
                    behind.all.iter().cloned().collect(),
                    "has",
                    format!("look at {task} and move it on"),
                )
            };
            if age < limit || waiting.is_empty() {
                return None;
            }
            let says = format!(
                "{task} {state} had no event for {}; {}",
                days(age),
                wait_on("it", &waiting)
            );
            Some(Finding::new(
                FindingKind::BlockerIdle,
                Some(task),
                waiting,
                &says,
                next,
            ))
        })
        .collect()
}

fn proposed(view: &View, wanted: impl Fn(&Item) -> bool) -> Vec<ProposalId> {
    let mut ids: Vec<ProposalId> = view
        .items()
        .filter(|item| free(item) && item.state == ProposalState::Proposed && wanted(item))
        .map(|item| item.id.clone())
        .collect();
    ids.sort();
    ids
}

fn untriaged(view: &View) -> Vec<Finding> {
    if view.triage {
        return Vec::new();
    }
    [
        ProposalKind::ReviewNotes,
        ProposalKind::Rule,
        ProposalKind::Redesign,
    ]
    .into_iter()
    .filter_map(|kind| {
        let waiting = proposed(view, |item| item.kind == kind);
        if waiting.is_empty() {
            return None;
        }
        let says = format!(
            "no triage task is open for the {} proposals; {}",
            kind.as_str(),
            wait_on("one", &waiting)
        );
        Some(Finding::new(
            FindingKind::TriageUnowned,
            Some(kind.as_str().to_owned()),
            waiting,
            &says,
            "run the architecture-review skill".to_owned(),
        ))
    })
    .collect()
}

fn unapproved(view: &View) -> Vec<Finding> {
    let of = |kinds: &[ProposalKind]| {
        proposed(view, |item| {
            item.holds.is_empty() && kinds.contains(&item.kind)
        })
    };
    [
        (
            Owner::Daniel,
            of(&[ProposalKind::Work, ProposalKind::Redesign]),
            "Daniel's approval",
            "ask Daniel about each",
        ),
        (
            Owner::Coordinator,
            of(&[ProposalKind::Fact]),
            "the coordinator's approval",
            "team queue approve or team queue drop",
        ),
    ]
    .into_iter()
    .filter(|(_, waiting, _, _)| !waiting.is_empty())
    .map(|(owner, waiting, what, next)| {
        let says = wait_on(what, &waiting);
        Finding {
            owner,
            ..Finding::new(
                FindingKind::ApprovalsWaiting,
                None,
                waiting,
                &says,
                next.to_owned(),
            )
        }
    })
    .collect()
}

fn unopened(view: &View) -> Option<Finding> {
    let top = view.ready.first()?;
    let says = format!(
        "open {} ({}, priority {}, {}): {}",
        top.id,
        top.project,
        top.priority,
        top.size.as_str(),
        top.summary
    );
    Some(Finding::new(
        FindingKind::ReadyUnopened,
        None,
        view.ready.iter().map(|item| item.id.clone()).collect(),
        &says,
        format!("team-open --queued {}", top.id),
    ))
}

#[must_use]
pub fn health(view: &View, now: SystemTime) -> Health {
    let graph = Graph::new(view);
    let behind = graph.behind();
    let findings = broken_waits(view, &graph)
        .into_iter()
        .chain(unowned(&graph, &behind, now))
        .chain(idle(view, &behind, now))
        .chain(untriaged(view))
        .chain(unapproved(view))
        .chain(unopened(view))
        .collect();
    Health {
        findings,
        roots: roots(&behind),
    }
}
