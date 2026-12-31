use std::collections::{BTreeMap, BTreeSet};

use jiff::Timestamp;
use team_model::finding::FindingState;
use team_model::ids::{BodyHash, FindingId, ProposalId, TaskId, Ts};
use team_model::memory::due::Stage;
use team_model::proposal::ProposalState;

use super::super::audits::{Audit, audit};

use super::super::rows::{cell, shards};
use super::patterns::{Search, counts, ended, searched};
use super::{LOOK_PATH, merged_since, pending};
use crate::bodies;
use crate::findings::{Listed, noted};
use crate::replay::Replay;

pub const EXPIRED_UNLOOKED_DAYS: i64 = 14;

const LIST_LINE: &str = "# notes look list ";
const PROJECT_LINE: &str = "# project ";
const FIRST_LINE: &str = "# first look ";
const EARLIER_LINE: &str = "# earlier look ";
const NOTES_LINE: &str = "# notes ";
const EXPIRED_LINE: &str = "# expired unread since then: ";
const WAITING_LINE: &str = "# not merged yet: ";
const OPEN_LINE: &str = "# still open: ";
const PATTERN_LINE: &str = "# pattern";
const KEPT_LINE: &str = "# kept";
const COLUMNS_LINE: &str = "# columns";
const COLUMNS: [&str; 6] = ["finding", "shard", "scope", "design", "body", "text"];
const NONE: &str = "none";
const ABSENT: &str = "-";

type Bodies<'read> = &'read dyn Fn(&BodyHash) -> Option<String>;

#[must_use]
pub fn list(replay: &Replay, project: &str, at: &Ts, bodies: Bodies<'_>) -> String {
    let (mut listed, waiting): (Vec<Listed>, Vec<Listed>) = pending(replay, project)
        .into_iter()
        .partition(|found| merged_since(replay, found));
    listed.sort_by_key(order);
    let looks = looks(replay, project);
    let earlier = looks.last();
    let cut = shards(listed.iter().map(|_| 0));
    let mut lines = vec![
        format!("{LIST_LINE}{at}"),
        format!("{PROJECT_LINE}{project}"),
        format!("{FIRST_LINE}{}", looked(looks.first())),
        format!("{EARLIER_LINE}{}", looked(earlier)),
        format!(
            "{NOTES_LINE}{}, shards {}",
            listed.len(),
            cut.last().unwrap_or(&0)
        ),
        format!(
            "{EXPIRED_LINE}{}",
            joined(&expired(replay, project, at, earlier), ", ")
        ),
        format!("{WAITING_LINE}{}", joined(&ids(waiting), ", ")),
        format!("{OPEN_LINE}{}", joined(&open(replay, &listed), ", ")),
    ];
    lines.extend(patterns(replay, project, at, bodies));
    lines.extend(kept(replay, project, bodies));
    lines.push(format!("{COLUMNS_LINE}\t{}", COLUMNS.join("\t")));
    for (found, shard) in listed.iter().zip(cut) {
        let body = replay
            .queue
            .proposals()
            .get(&found.recorded_in)
            .map_or_else(|| ABSENT.to_owned(), |held| bodies::name(&held.body));
        let design = if found.design { "yes" } else { ABSENT };
        lines.push(format!(
            "{}\t{shard}\t{}\t{design}\t{body}\t{}",
            found.finding,
            found.note.as_str(),
            text(replay, found, bodies)
        ));
    }
    lines.push(String::new());
    lines.join("\n")
}

fn ordinal(task: &TaskId) -> u64 {
    task.as_str()
        .strip_prefix('T')
        .and_then(|number| number.parse().ok())
        .unwrap_or(u64::MAX)
}

fn order(found: &Listed) -> (u64, Ts, u64) {
    (ordinal(&found.task), found.review.clone(), found.number)
}

fn ids(mut found: Vec<Listed>) -> Vec<String> {
    found.sort_by_key(order);
    found
        .into_iter()
        .map(|found| found.finding.to_string())
        .collect()
}

fn joined(values: &[String], by: &str) -> String {
    if values.is_empty() {
        NONE.to_owned()
    } else {
        values.join(by)
    }
}

fn text(replay: &Replay, found: &Listed, bodies: Bodies<'_>) -> String {
    replay
        .queue
        .proposals()
        .get(&found.recorded_in)
        .and_then(|held| bodies(&held.body))
        .and_then(|body| noted(&body, &found.review, found.number))
        .map_or_else(|| ABSENT.to_owned(), |noted| cell(&noted.text))
}

fn looks(replay: &Replay, project: &str) -> Vec<Audit> {
    let every: Vec<Audit> = replay
        .queue
        .openings
        .iter()
        .filter_map(|task| audit(replay, task, LOOK_PATH, Some(project)))
        .collect();
    let newest = every.len().checked_sub(1);
    every
        .into_iter()
        .enumerate()
        .filter(|(at, look)| {
            let running = !matches!(look.stage, Stage::Closed | Stage::WaitsOnDaniel);
            look.done && !(running && Some(*at) == newest)
        })
        .map(|(_, look)| look)
        .collect()
}

fn looked(look: Option<&Audit>) -> String {
    look.map_or_else(
        || NONE.to_owned(),
        |look| format!("{}, opened {}", look.task, look.opened),
    )
}

fn ours(replay: &Replay, found: &Listed, project: &str) -> bool {
    replay.queue.project(&found.recorded_in) == Some(project)
}

fn expired(replay: &Replay, project: &str, at: &Ts, earlier: Option<&Audit>) -> Vec<String> {
    let since = match earlier {
        Some(look) => Some(look.opened.clone()),
        None => at.as_str().parse::<Timestamp>().ok().and_then(|now| {
            let start = now
                .as_second()
                .saturating_sub(EXPIRED_UNLOOKED_DAYS * 86_400);
            Timestamp::from_second(start)
                .ok()
                .map(|start| start.to_string())
        }),
    };
    let found: Vec<Listed> = replay
        .findings
        .listed()
        .into_iter()
        .filter(|found| found.state == FindingState::Expired)
        .filter(|found| ours(replay, found, project))
        .filter(|found| {
            found
                .ended
                .as_ref()
                .zip(since.as_deref())
                .is_some_and(|(ended, since)| ended.as_str() > since)
        })
        .collect();
    ids(found)
}

fn open(replay: &Replay, listed: &[Listed]) -> Vec<String> {
    let tasks: BTreeSet<(u64, &TaskId)> = listed
        .iter()
        .map(|found| (ordinal(&found.task), &found.task))
        .collect();
    tasks
        .into_iter()
        .filter(|(_, task)| ended(replay, task).is_none())
        .map(|(_, task)| task.to_string())
        .collect()
}

fn patterns(replay: &Replay, project: &str, at: &Ts, bodies: Bodies<'_>) -> Vec<String> {
    let mut known: BTreeMap<String, Vec<Listed>> = BTreeMap::new();
    for found in replay.findings.listed() {
        if let Some(pattern) = found.pattern.clone()
            && ours(replay, &found, project)
        {
            known.entry(pattern).or_default().push(found);
        }
    }
    known
        .into_iter()
        .filter_map(|(pattern, found)| {
            let search = searched(replay, project, &pattern);
            let tasks: BTreeSet<(u64, &TaskId)> = found
                .iter()
                .filter(|found| counts(&found.review, at, &search))
                .map(|found| (ordinal(&found.task), &found.task))
                .collect();
            let tasks: Vec<String> = tasks
                .into_iter()
                .map(|(_, task)| task.to_string())
                .collect();
            let tasks = if tasks.is_empty() {
                ABSENT.to_owned()
            } else {
                tasks.join(",")
            };
            let newest = found
                .iter()
                .max_by_key(|found| (found.review.clone(), found.number))?;
            Some(format!(
                "{PATTERN_LINE}\t{pattern}\t{tasks}\t{}\t{}\t{}",
                search.text(),
                newest.finding,
                text(replay, newest, bodies)
            ))
        })
        .collect()
}

fn kept(replay: &Replay, project: &str, bodies: Bodies<'_>) -> Vec<String> {
    let mut found: Vec<Listed> = replay
        .findings
        .listed()
        .into_iter()
        .filter(|found| found.state == FindingState::Kept && ours(replay, found, project))
        .collect();
    found.sort_by_key(order);
    found
        .iter()
        .filter_map(|found| {
            let proposal = found.proposal.as_ref()?;
            if !unfinished(replay, proposal) {
                return None;
            }
            let priority = replay.queue.priority(proposal)?;
            Some(format!(
                "{KEPT_LINE}\t{}\t{proposal}\t{priority}\t{}",
                found.finding,
                text(replay, found, bodies)
            ))
        })
        .collect()
}

pub(super) fn unfinished(replay: &Replay, proposal: &ProposalId) -> bool {
    match replay.queue.proposals().state(proposal) {
        Some(ProposalState::Proposed | ProposalState::Approved) => true,
        Some(ProposalState::Opened) => replay
            .queue
            .opened_by(proposal)
            .is_none_or(|task| ended(replay, task).is_none()),
        Some(ProposalState::Dropped | ProposalState::Expired) | None => false,
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Known {
    pub(super) tasks: Vec<TaskId>,
    pub(super) search: Search,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Read {
    pub(super) at: Ts,
    pub(super) project: String,
    pub(super) stated: usize,
    pub(super) findings: Vec<FindingId>,
    pub(super) open: Vec<TaskId>,
    pub(super) patterns: BTreeMap<String, Known>,
    pub(super) kept: BTreeSet<FindingId>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Unread {
    Head,
    Line(usize),
}

fn tasks(text: &str, none: &str, by: &str) -> Option<Vec<TaskId>> {
    if text == none {
        return Some(Vec::new());
    }
    text.split(by).map(|task| TaskId::new(task).ok()).collect()
}

fn pattern(cells: &[&str]) -> Option<(String, Known)> {
    match cells {
        [_, pattern, counted, search, _, _] => Some((
            (*pattern).to_owned(),
            Known {
                tasks: tasks(counted, ABSENT, ",")?,
                search: Search::read(search)?,
            },
        )),
        _ => None,
    }
}

pub(super) fn read(text: &str) -> Result<Read, Unread> {
    let (mut at, mut project, mut stated, mut open) = (None, None, None, None);
    let mut findings = Vec::new();
    let mut patterns = BTreeMap::new();
    let mut kept = BTreeSet::new();
    for (number, line) in text.lines().enumerate() {
        let unread = Unread::Line(number + 1);
        if let Some(time) = line.strip_prefix(LIST_LINE) {
            at = Some(Ts::new(time).map_err(|_| unread)?);
        } else if let Some(name) = line.strip_prefix(PROJECT_LINE) {
            project = Some(name.to_owned());
        } else if let Some(counted) = line.strip_prefix(NOTES_LINE) {
            let count = counted.split_once(',').and_then(|(n, _)| n.parse().ok());
            stated = Some(count.ok_or(unread)?);
        } else if let Some(listed) = line.strip_prefix(OPEN_LINE) {
            open = Some(tasks(listed, NONE, ", ").ok_or(unread)?);
        } else if line.starts_with(PATTERN_LINE) {
            let cells: Vec<&str> = line.split('\t').collect();
            let (name, known) = pattern(&cells).ok_or(unread)?;
            patterns.insert(name, known);
        } else if line.starts_with(KEPT_LINE) {
            match line.split('\t').collect::<Vec<_>>().as_slice() {
                [_, finding, _, _, _] => {
                    kept.insert(FindingId::new(*finding).map_err(|_| unread)?);
                }
                _ => return Err(unread),
            }
        } else if !line.starts_with('#') && !line.trim().is_empty() {
            let finding = line.split('\t').next().unwrap_or_default();
            findings.push(FindingId::new(finding).map_err(|_| unread)?);
        }
    }
    Ok(Read {
        at: at.ok_or(Unread::Head)?,
        project: project.ok_or(Unread::Head)?,
        stated: stated.ok_or(Unread::Head)?,
        open: open.ok_or(Unread::Head)?,
        findings,
        patterns,
        kept,
    })
}
