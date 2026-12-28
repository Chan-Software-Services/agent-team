use std::collections::HashMap;

use jiff::civil::Date;
use jiff::{SignedDuration, Timestamp};
use team_model::finding::FindingState;
use team_model::ids::{ProposalId, TaskId, Ts};
use team_model::proposal::ProposalState;

use super::health::{Hold, Target};
use super::steps::step_state;
use super::{Condition, Fields, Fold};
use crate::findings::KEPT_PENDING_DAYS;
use crate::proposing::EXPIRE_DAYS;
use crate::replay::Replay;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Named {
    pub text: String,
    pub kind: &'static str,
    pub state: Option<&'static str>,
    pub merges: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Clock {
    pub pending: usize,
    pub first: String,
}

fn after_days(ts: &Ts, days: i64) -> Option<Timestamp> {
    ts.as_str()
        .parse::<Timestamp>()
        .ok()?
        .checked_add(SignedDuration::from_secs(days * 86_400))
        .ok()
}

pub(super) fn expires(proposed: &Ts) -> Option<String> {
    after_days(proposed, EXPIRE_DAYS).map(|at| format!("{at:.0}"))
}

pub(super) fn clocks(replay: &Replay) -> HashMap<ProposalId, Clock> {
    let mut held: HashMap<ProposalId, (usize, Timestamp)> = HashMap::new();
    for found in replay.findings.listed() {
        if found.state != FindingState::Pending {
            continue;
        }
        let Some(due) = after_days(&found.review, KEPT_PENDING_DAYS) else {
            continue;
        };
        let by = found.proposal.unwrap_or(found.recorded_in);
        let entry = held.entry(by).or_insert((0, due));
        entry.0 += 1;
        entry.1 = entry.1.min(due);
    }
    held.into_iter()
        .map(|(proposal, (pending, first))| {
            (
                proposal,
                Clock {
                    pending,
                    first: format!("{first:.0}"),
                },
            )
        })
        .collect()
}

fn words(text: &str) -> Vec<&str> {
    text.split(|letter: char| !(letter.is_alphanumeric() || matches!(letter, '-' | '\'' | '.')))
        .map(|word| word.trim_matches(['.', '\'', '-']))
        .filter(|word| !word.is_empty())
        .collect()
}

fn step_number(word: &str) -> bool {
    let digits =
        word.trim_end_matches(|letter: char| matches!(letter.to_ascii_lowercase(), 'a'..='e'));
    let letters = word.len() - digits.len();
    !digits.is_empty() && letters <= 1 && digits.bytes().all(|byte| byte.is_ascii_digit())
}

fn mentions(text: &str) -> Vec<(Target, String)> {
    let words = words(text);
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(word) = words.get(at).copied() {
        at += 1;
        if word.eq_ignore_ascii_case("step")
            && let Some(number) = words.get(at).copied().filter(|number| step_number(number))
        {
            at += 1;
            found.push((
                Target::Step(number.to_ascii_lowercase()),
                format!("{word} {number}"),
            ));
            continue;
        }
        if matches!(word, "Daniel" | "Daniel's") {
            found.push((Target::Daniel, "Daniel".to_owned()));
            continue;
        }
        let task = word.strip_suffix("'s").unwrap_or(word);
        if let Some(task) = TaskId::new(task).ok().filter(|task| !task.is_team()) {
            found.push((Target::Task(task.to_string()), task.to_string()));
            continue;
        }
        if word.len() == 10 && word.parse::<Date>().is_ok() {
            found.push((Target::Date(word.to_owned()), word.to_owned()));
            continue;
        }
        let id = word.strip_suffix(".md").unwrap_or(word);
        if id.contains('-')
            && id
                .bytes()
                .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
            && let Ok(id) = ProposalId::new(id)
        {
            let text = id.to_string();
            found.push((Target::Proposal(id), text));
        }
    }
    found
}

pub(super) fn targets(text: &str) -> Vec<Target> {
    mentions(text)
        .into_iter()
        .map(|(target, _)| target)
        .chain([Target::Words(text.to_owned())])
        .collect()
}

impl Fold<'_> {
    pub(super) fn never(&self, condition: &Condition) -> bool {
        match condition {
            Condition::Merged(task) | Condition::Phase(task, _) => self.unbuilt(task).is_some(),
            Condition::Left(id) => matches!(
                self.replay.queue.proposals.state(id),
                Some(ProposalState::Dropped | ProposalState::Expired)
            ),
            Condition::MergedAfter(..)
            | Condition::Closed(_)
            | Condition::Date(_)
            | Condition::Malformed => false,
        }
    }

    pub(super) fn named(&self, own: &ProposalId, text: &str) -> Vec<Named> {
        let mut found: Vec<Named> = Vec::new();
        for (target, text) in mentions(text) {
            let (kind, state, merges) = match &target {
                Target::Step(_) => ("step", None, true),
                Target::Daniel => ("daniel", None, true),
                Target::Task(task) => ("task", Some(self.task_state(task)), self.merges(task)),
                Target::Date(date) => {
                    let past = self.today >= *date;
                    ("date", Some(if past { "past" } else { "ahead" }), true)
                }
                Target::Proposal(id) => match self.proposal_state(id) {
                    Some(state) if id != own => ("proposal", Some(state), true),
                    Some(_) | None => continue,
                },
                Target::Words(_) => continue,
            };
            if !found
                .iter()
                .any(|known| known.kind == kind && known.text == text)
            {
                found.push(Named {
                    text,
                    kind,
                    state,
                    merges,
                });
            }
        }
        found
    }

    pub(super) fn holds(
        &self,
        own: &ProposalId,
        fields: &Fields,
        unmet: &[(&String, &Condition)],
    ) -> Vec<Hold> {
        let mut held: Vec<(Target, bool)> = unmet
            .iter()
            .map(|(text, condition)| (condition.target(text), self.never(condition)))
            .collect();
        if let Some(wait) = &fields.waits {
            let before = held.len();
            held.extend(mentions(&wait.text).into_iter().filter_map(|(target, _)| {
                self.standing(own, &target).map(|broken| (target, broken))
            }));
            if held.len() == before {
                held.push((Target::Words(wait.text.clone()), false));
            }
        }
        let mut holds: Vec<Hold> = Vec::new();
        for (target, broken) in held {
            if let Some(known) = holds.iter_mut().find(|known| known.target == target) {
                known.broken |= broken;
                continue;
            }
            let since = fields
                .targets
                .iter()
                .find(|(dated, _)| *dated == target)
                .map_or(&fields.waits_set, |(_, since)| since)
                .clone();
            holds.push(Hold {
                target,
                since,
                broken,
            });
        }
        holds
    }

    fn standing(&self, own: &ProposalId, target: &Target) -> Option<bool> {
        match target {
            Target::Step(step) => {
                (step_state(&self.outside.steps, step) != "landed").then_some(false)
            }
            Target::Daniel => Some(false),
            Target::Task(task) => match self.task_state(task) {
                "merged" | "closed" => None,
                state => Some(state == "unbuilt"),
            },
            Target::Date(date) => (self.today < *date).then_some(false),
            Target::Proposal(id) if id == own => None,
            Target::Proposal(id) if self.queued.contains_key(id) => Some(false),
            Target::Proposal(id) => self.never(&Condition::Left(id.clone())).then_some(true),
            Target::Words(_) => None,
        }
    }

    fn task_state(&self, task: &str) -> &'static str {
        if !self.replay.lifecycles.contains_key(task) {
            "unknown"
        } else if self.whole(task) {
            "merged"
        } else if self.unbuilt(task).is_some() {
            "unbuilt"
        } else if self
            .facts(task)
            .is_some_and(|(facts, _)| !facts.closed.is_empty())
        {
            "closed"
        } else {
            "open"
        }
    }

    fn proposal_state(&self, id: &ProposalId) -> Option<&'static str> {
        let state = self.replay.queue.proposals.state(id)?;
        Some(match state {
            ProposalState::Dropped => "dropped",
            ProposalState::Expired => "expired",
            _ if self.left.contains_key(id) => "left",
            ProposalState::Opened => "opened",
            ProposalState::Proposed => "proposed",
            ProposalState::Approved => "approved",
        })
    }
}
