use std::collections::HashMap;

use jiff::civil::Date;
use jiff::{SignedDuration, Timestamp};
use team_model::finding::FindingState;
use team_model::ids::{ProposalId, TaskId, Ts};
use team_model::proposal::ProposalState;

use super::{Condition, Fold};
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

impl Fold<'_> {
    pub(super) fn never(&self, condition: &Condition) -> bool {
        match condition {
            Condition::Merged(task) | Condition::Phase(task, _) => self.unbuilt(task).is_some(),
            Condition::Left(id) => matches!(
                self.replay.queue.proposals.state(id),
                Some(ProposalState::Dropped | ProposalState::Expired)
            ),
            Condition::Closed(_) | Condition::Date(_) | Condition::Malformed => false,
        }
    }

    pub(super) fn named(&self, own: &ProposalId, text: &str) -> Vec<Named> {
        let mut found: Vec<Named> = Vec::new();
        let mut put = |named: Named| {
            if !found
                .iter()
                .any(|known| known.kind == named.kind && known.text == named.text)
            {
                found.push(named);
            }
        };
        let words = words(text);
        let mut at = 0;
        while let Some(word) = words.get(at).copied() {
            at += 1;
            if word.eq_ignore_ascii_case("step")
                && let Some(number) = words.get(at).copied().filter(|number| step_number(number))
            {
                at += 1;
                put(Named {
                    text: format!("{word} {number}"),
                    kind: "step",
                    state: None,
                    merges: true,
                });
                continue;
            }
            if matches!(word, "Daniel" | "Daniel's") {
                put(Named {
                    text: "Daniel".to_owned(),
                    kind: "daniel",
                    state: None,
                    merges: true,
                });
                continue;
            }
            let task = word.strip_suffix("'s").unwrap_or(word);
            if let Some(task) = TaskId::new(task).ok().filter(|task| !task.is_team()) {
                put(Named {
                    text: task.to_string(),
                    kind: "task",
                    state: Some(self.task_state(task.as_str())),
                    merges: self.merges(task.as_str()),
                });
                continue;
            }
            if word.len() == 10 && word.parse::<Date>().is_ok() {
                put(Named {
                    text: word.to_owned(),
                    kind: "date",
                    state: Some(if self.today.as_str() >= word {
                        "past"
                    } else {
                        "ahead"
                    }),
                    merges: true,
                });
                continue;
            }
            let id = word.strip_suffix(".md").unwrap_or(word);
            if id.contains('-')
                && id
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
                && let Ok(id) = ProposalId::new(id)
                && id != *own
                && let Some(state) = self.proposal_state(&id)
            {
                put(Named {
                    text: id.to_string(),
                    kind: "proposal",
                    state: Some(state),
                    merges: true,
                });
            }
        }
        found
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
