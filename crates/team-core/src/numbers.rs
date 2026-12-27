use std::collections::{BTreeMap, HashMap, HashSet};

use team_model::event::FindingFate;
use team_model::ids::{FindingId, ProposalId, TaskId, Ts};

use crate::findings::Listed;
use crate::replay::Replay;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Numbers {
    pub opened: usize,
    pub fixing: usize,
    pub fixing_percent: Option<usize>,
    pub fixing_per_hundred_notes: Option<usize>,
    pub after_another: usize,
    pub deepest: usize,
    pub deepest_task: Option<TaskId>,
    pub recorded: usize,
    pub user: usize,
    pub dropped: usize,
    pub expired: usize,
    pub taken: usize,
    pub taken_left: usize,
    pub taken_left_percent: Option<usize>,
    pub own_left: usize,
    pub merged: usize,
    pub reviews: usize,
}

type Held<'a> = BTreeMap<&'a TaskId, BTreeMap<&'a FindingId, &'a Listed>>;

#[must_use]
pub fn numbers(replay: &Replay, project: &str, since: &Ts, until: &Ts) -> Numbers {
    let notes: Vec<Listed> = replay
        .findings
        .listed()
        .into_iter()
        .filter(|note| note.recorded <= *until)
        .collect();
    let held = held(replay, &notes, until);
    let openings: HashMap<&TaskId, (&str, &Ts)> = replay
        .findings
        .openings()
        .filter(|(_, _, opened)| *opened <= until)
        .map(|(task, project, opened)| (task, (project, opened)))
        .collect();
    let within = |at: &Ts| since <= at && at <= until;
    let opened: HashSet<&TaskId> = openings
        .iter()
        .filter(|(_, (of, opened))| *of == project && within(opened))
        .map(|(task, _)| *task)
        .collect();

    let mut fixing: Vec<&TaskId> = held.keys().copied().collect();
    fixing.sort_by_key(|task| (openings.get(task).map(|(_, opened)| *opened), *task));
    let mut depths: HashMap<&TaskId, usize> = HashMap::new();
    let mut deepest = 0;
    let mut deepest_task = None;
    let mut taken: BTreeMap<&FindingId, bool> = BTreeMap::new();
    let mut after_another = 0;
    let (mut fixes, mut merged, mut reviews) = (0, 0, 0);
    for task in fixing {
        let notes = held.get(task).into_iter().flatten();
        let sources = notes
            .clone()
            .map(|(_, note)| &note.task)
            .filter(|source| *source != task);
        let depth = 1 + sources
            .map(|source| depths.get(source).copied().unwrap_or(1))
            .max()
            .unwrap_or(0);
        depths.insert(task, depth);
        if !opened.contains(task) {
            continue;
        }
        fixes += 1;
        if depth > deepest {
            deepest = depth;
            deepest_task = Some(task.clone());
        }
        let mut follows = false;
        for (finding, note) in notes {
            let left = note.task != *task && held.contains_key(&note.task);
            follows |= left;
            *taken.entry(*finding).or_default() |= left;
        }
        after_another += usize::from(follows);
        merged += usize::from(replay.queue.merged_by(task, until));
        reviews += replay.findings.reviews_by(task, until);
    }

    let ours = |note: &Listed| replay.queue.project(&note.recorded_in) == Some(project);
    let recorded: Vec<&Listed> = notes
        .iter()
        .filter(|note| within(&note.recorded) && ours(note))
        .collect();
    let ended = |fate: Option<FindingFate>| {
        notes
            .iter()
            .filter(|note| {
                note.ended.as_ref().is_some_and(within) && note.fate == fate && ours(note)
            })
            .count()
    };
    let taken_left = taken.values().filter(|left| **left).count();
    let own_left = notes
        .iter()
        .filter(|note| held.contains_key(&note.task) && opened.contains(&note.task))
        .count();

    Numbers {
        opened: opened.len(),
        fixing: fixes,
        fixing_percent: share(fixes, opened.len()),
        fixing_per_hundred_notes: share(fixes, recorded.len()),
        after_another,
        deepest,
        deepest_task,
        recorded: recorded.len(),
        user: recorded.iter().filter(|note| note.user).count(),
        dropped: ended(Some(FindingFate::Drop)),
        expired: ended(None),
        taken: taken.len(),
        taken_left,
        taken_left_percent: share(taken_left, taken.len()),
        own_left,
        merged,
        reviews,
    }
}

fn held<'a>(replay: &'a Replay, notes: &'a [Listed], until: &Ts) -> Held<'a> {
    let mut patches: HashMap<&ProposalId, Vec<&Listed>> = HashMap::new();
    for note in notes {
        if note.fate == Some(FindingFate::Patch)
            && note.ended.as_ref().is_some_and(|ended| ended <= until)
        {
            let holder = note.proposal.as_ref().unwrap_or(&note.recorded_in);
            patches.entry(holder).or_default().push(note);
        }
    }
    let mut held = Held::new();
    for proposal in replay.queue.proposals().proposals() {
        let Some(task) = replay.queue.opened_by(&proposal.id) else {
            continue;
        };
        if replay
            .queue
            .opened_at(&proposal.id)
            .is_none_or(|opened| opened > until)
        {
            continue;
        }
        let all = std::iter::once(&proposal.id).chain(replay.queue.takes(&proposal.id));
        for note in all.filter_map(|id| patches.get(id)).flatten() {
            held.entry(task).or_default().insert(&note.finding, *note);
        }
    }
    held
}

fn share(part: usize, whole: usize) -> Option<usize> {
    (part * 100 + whole / 2).checked_div(whole)
}
