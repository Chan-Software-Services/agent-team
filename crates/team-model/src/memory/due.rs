use std::fmt;

use jiff::civil::Date;

use super::{Checked, Checker, Keys, mark, read};
use crate::ids::{BodyHash, ProposalId, TaskId};

pub const DAYS_BETWEEN_CHECKS: i64 = 14;
pub const DAYS_A_RULE_WAITS: i64 = 7;
pub const ROWS_A_REVIEW: usize = 120;
pub const DAYS_BETWEEN_REVIEWS: i64 = 3;

const STANDING_TEXT: &str = "CLAUDE.md, AGENTS.md";
const OWN_STANDING_TEXT: &str = ", roles/, team home CLAUDE.md";

fn days_from(start: Date, end: Date) -> i64 {
    start.duration_until(end).as_hours() / 24
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum End {
    None,
    NotYet,
    Met,
    Unreadable,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Found<'a> {
    pub directory: &'a str,
    pub name: &'a str,
    pub text: Option<&'a str>,
    pub end: End,
    pub asked_open: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reason {
    Ended,
    UntilUnreadable,
    Unreadable,
    NeverChecked,
    Edited,
    Checked { day: Date, by: Checker },
}

impl fmt::Display for Reason {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Reason::Ended => out.write_str("ended"),
            Reason::UntilUnreadable => out.write_str("until-unreadable"),
            Reason::Unreadable => out.write_str("unreadable"),
            Reason::NeverChecked => out.write_str("never-checked"),
            Reason::Edited => out.write_str("edited"),
            Reason::Checked { day, by } => write!(out, "checked {day} by {by}"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum State {
    Asked,
    NotDue,
    Due(Reason),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Judged {
    pub directory: String,
    pub name: String,
    pub mark: String,
    pub asked: Option<TaskId>,
    pub state: State,
}

#[must_use]
pub fn judge(found: &Found<'_>, today: Date) -> Judged {
    let mark = mark(found.text);
    let keys = found.text.map(Keys::of).unwrap_or_default();
    let state = if keys.asked.is_some() && found.asked_open {
        State::Asked
    } else {
        due(found, keys.checked, &mark, today).map_or(State::NotDue, State::Due)
    };
    Judged {
        directory: found.directory.to_owned(),
        name: found.name.to_owned(),
        mark,
        asked: keys.asked,
        state,
    }
}

fn due(found: &Found<'_>, checked: Option<Checked>, mark: &str, today: Date) -> Option<Reason> {
    match found.end {
        End::Met => return Some(Reason::Ended),
        End::Unreadable => return Some(Reason::UntilUnreadable),
        End::None | End::NotYet => {}
    }
    let named = |text| read(text).is_ok_and(|memory| memory.name == found.name);
    if !found.text.is_some_and(named) {
        return Some(Reason::Unreadable);
    }
    let Some(checked) = checked.filter(|checked| checked.day <= today) else {
        return Some(Reason::NeverChecked);
    };
    if checked.mark != mark {
        return Some(Reason::Edited);
    }
    (days_from(checked.day, today) >= DAYS_BETWEEN_CHECKS).then_some(Reason::Checked {
        day: checked.day,
        by: checked.by,
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rule {
    pub id: ProposalId,
    pub summary: String,
    pub days: i64,
    pub body: BodyHash,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stage {
    Open,
    WaitsOnDaniel,
    Closed,
}

impl Stage {
    pub fn name(self) -> &'static str {
        match self {
            Stage::Open => "open",
            Stage::WaitsOnDaniel => "waits-on-daniel",
            Stage::Closed => "closed",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Review {
    pub task: TaskId,
    pub opened: Date,
    pub stage: Stage,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Project {
    pub name: String,
    pub own: bool,
    pub memories: Vec<Judged>,
    pub rules: Vec<Rule>,
    pub reviews: Vec<Review>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Counts {
    pub ended: usize,
    pub unreadable: usize,
    pub unchecked: usize,
    pub aged: usize,
    pub rules: usize,
}

impl Counts {
    #[must_use]
    pub fn total(&self) -> usize {
        self.ended + self.unreadable + self.unchecked + self.aged + self.rules
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Why {
    MemoryEnded,
    MoreThanOneReviewReads,
    NoRecentReview { due: usize },
}

impl fmt::Display for Why {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Why::MemoryEnded => out.write_str("a memory has ended"),
            Why::MoreThanOneReviewReads => write!(out, "more than {ROWS_A_REVIEW} are due"),
            Why::NoRecentReview { due } => {
                write!(
                    out,
                    "{due} due and no review for {DAYS_BETWEEN_REVIEWS} days"
                )
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Call {
    Due(Why),
    Open(TaskId),
    NotDue,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Answer {
    pub due: Counts,
    pub asked: usize,
    pub late_days: i64,
    pub call: Call,
}

impl Project {
    fn reviews_as_opened(&self) -> Vec<&Review> {
        let mut reviews: Vec<&Review> = self.reviews.iter().collect();
        reviews.sort_by_key(|review| review.opened);
        reviews
    }

    fn newest(&self, stages: &[Stage]) -> Option<&Review> {
        self.reviews_as_opened()
            .into_iter()
            .rfind(|review| stages.contains(&review.stage))
    }

    #[must_use]
    pub fn last_review(&self) -> Option<&Review> {
        self.newest(&[Stage::Open, Stage::WaitsOnDaniel, Stage::Closed])
    }

    #[must_use]
    pub fn open_review(&self) -> Option<&Review> {
        self.newest(&[Stage::Open, Stage::WaitsOnDaniel])
    }

    #[must_use]
    pub fn previous_review(&self) -> Option<&Review> {
        self.newest(&[Stage::Closed])
    }

    #[must_use]
    pub fn last_standing_read(&self) -> Option<&Review> {
        self.standing_reads().last().copied()
    }

    fn standing_reads(&self) -> Vec<&Review> {
        let mut reads: Vec<&Review> = Vec::new();
        for review in self.reviews_as_opened() {
            if reads
                .last()
                .is_none_or(|last| days_from(last.opened, review.opened) >= DAYS_BETWEEN_CHECKS)
            {
                reads.push(review);
            }
        }
        reads
    }

    fn standing_line(&self, today: Date) -> String {
        let reads = self.standing_reads();
        let read = reads.last().filter(|last| match self.open_review() {
            Some(open) => !reads.contains(&open),
            None => days_from(last.opened, today) < DAYS_BETWEEN_CHECKS,
        });
        match read {
            Some(last) => format!(
                "# standing text read by {}, opened {}",
                last.task, last.opened
            ),
            None if self.own => format!("# standing text due: {STANDING_TEXT}{OWN_STANDING_TEXT}"),
            None => format!("# standing text due: {STANDING_TEXT}"),
        }
    }

    fn memory_rows(&self) -> [Vec<String>; 3] {
        let mut due: Vec<(&Judged, &Reason)> = self.reasons().collect();
        due.sort_by_key(|(memory, _)| (&memory.directory, &memory.name));
        let (mut broken, mut unchecked, mut aged) = (Vec::new(), Vec::new(), Vec::new());
        for (memory, reason) in due {
            let asked = memory
                .asked
                .as_ref()
                .map(|task| format!("; asked in {task}"))
                .unwrap_or_default();
            let row = format!(
                "memory\t{}\t{}\t{}\t{reason}{asked}",
                memory.directory, memory.name, memory.mark
            );
            match reason {
                Reason::Ended | Reason::UntilUnreadable | Reason::Unreadable => broken.push(row),
                Reason::NeverChecked | Reason::Edited => unchecked.push(row),
                Reason::Checked { day, .. } => aged.push((*day, row)),
            }
        }
        aged.sort_by_key(|(day, _)| *day);
        [
            broken,
            unchecked,
            aged.into_iter().map(|(_, row)| row).collect(),
        ]
    }

    fn rule_rows(&self) -> Vec<String> {
        let mut rules: Vec<&Rule> = self.rules.iter().collect();
        rules.sort_by_key(|rule| std::cmp::Reverse(rule.days));
        rules
            .into_iter()
            .map(|rule| {
                format!(
                    "rule\t{}\t{}d\tproposals/{}.md\t{}",
                    rule.id,
                    rule.days,
                    rule.body,
                    rule.summary
                        .split_whitespace()
                        .collect::<Vec<&str>>()
                        .join(" ")
                )
            })
            .collect()
    }

    #[must_use]
    pub fn list(&self, today: Date, limit: usize) -> String {
        let previous = self
            .previous_review()
            .map_or_else(|| "none".to_owned(), |review| review.task.to_string());
        let mut lines = vec![
            format!("# project {}", self.name),
            format!("# previous review {previous}"),
            self.standing_line(today),
        ];
        let [broken, unchecked, aged] = self.memory_rows();
        lines.extend(
            [broken, self.rule_rows(), unchecked, aged]
                .into_iter()
                .flatten()
                .take(limit),
        );
        lines.iter().map(|line| format!("{line}\n")).collect()
    }

    fn reasons(&self) -> impl Iterator<Item = (&Judged, &Reason)> {
        self.memories
            .iter()
            .filter_map(|memory| match &memory.state {
                State::Due(reason) => Some((memory, reason)),
                State::Asked | State::NotDue => None,
            })
    }

    fn counts(&self) -> Counts {
        let mut counts = Counts {
            rules: self
                .rules
                .iter()
                .filter(|rule| rule.days >= DAYS_A_RULE_WAITS)
                .count(),
            ..Counts::default()
        };
        for (_, reason) in self.reasons() {
            let count = match reason {
                Reason::Ended => &mut counts.ended,
                Reason::UntilUnreadable | Reason::Unreadable => &mut counts.unreadable,
                Reason::NeverChecked | Reason::Edited => &mut counts.unchecked,
                Reason::Checked { .. } => &mut counts.aged,
            };
            *count += 1;
        }
        counts
    }

    fn late_days(&self, today: Date) -> i64 {
        let oldest = self
            .reasons()
            .filter(|(memory, _)| memory.asked.is_none())
            .filter_map(|(_, reason)| match reason {
                Reason::Checked { day, .. } => Some(*day),
                Reason::Ended
                | Reason::UntilUnreadable
                | Reason::Unreadable
                | Reason::NeverChecked
                | Reason::Edited => None,
            })
            .min();
        let first = self.reviews.iter().map(|review| review.opened).min();
        oldest.zip(first).map_or(0, |(checked, first)| {
            (days_from(checked.max(first), today) - DAYS_BETWEEN_CHECKS).max(0)
        })
    }

    fn why(&self, due: Counts, today: Date) -> Option<Why> {
        let ended = |(_, reason): (&Judged, &Reason)| {
            matches!(reason, Reason::Ended | Reason::UntilUnreadable)
        };
        let total = due.total();
        if self.reasons().any(ended) {
            Some(Why::MemoryEnded)
        } else if total > ROWS_A_REVIEW {
            Some(Why::MoreThanOneReviewReads)
        } else if total > 0
            && self
                .last_review()
                .is_none_or(|review| days_from(review.opened, today) >= DAYS_BETWEEN_REVIEWS)
        {
            Some(Why::NoRecentReview { due: total })
        } else {
            None
        }
    }

    #[must_use]
    pub fn answer(&self, today: Date) -> Answer {
        let due = self.counts();
        let call = if let Some(review) = self.newest(&[Stage::Open]) {
            Call::Open(review.task.clone())
        } else if let Some(why) = self.why(due, today) {
            Call::Due(why)
        } else if let Some(review) = self.open_review() {
            Call::Open(review.task.clone())
        } else {
            Call::NotDue
        };
        Answer {
            due,
            asked: self
                .memories
                .iter()
                .filter(|memory| memory.state == State::Asked)
                .count(),
            late_days: self.late_days(today),
            call,
        }
    }
}
