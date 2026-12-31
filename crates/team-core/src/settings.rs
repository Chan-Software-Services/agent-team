use std::collections::BTreeMap;

use jiff::{SignedDuration, Timestamp};
use serde_json::{Value, json};
use team_model::chain::sha256_hex;
use team_model::event::{
    Event, EventKind, ItemClosed, ItemClosedReason, ItemNumbered, ItemOpened,
    Setting as SettingLine, SettingSettled, SettingState, SettingWhy,
};
use team_model::ids::{ItemId, TaskId, Ts};
use team_model::setting::MachineSetting;
use team_model::time;

use crate::approval;
use crate::items;
use crate::items::owes::team_ask_key;

const HEX_IN_A_QUESTION_ID: usize = 8;
const AN_EDIT_MAY_STILL_BE_GOING: SignedDuration = SignedDuration::from_secs(60);
const TO_DO_WHAT_WAS_ANSWERED: SignedDuration = SignedDuration::from_hours(1);
const REPAIRS_ARE_COUNTED_OVER: SignedDuration = SignedDuration::from_hours(24);
const REPAIRS_BEFORE_ASKING: usize = 2;
const ABSENT: &str = "absent";
const UNREAD: &str = "unread";

const BESIDE_A_PLAIN_YES: [&str; 20] = [
    "yes", "it", "is", "was", "this", "that", "i", "me", "mine", "my", "did", "changed", "meant",
    "on", "purpose", "the", "keep", "leave", "ok", "fine",
];
const COURTESIES: [&str; 2] = ["please", "thanks"];

#[must_use]
pub fn meant(answer: &str) -> bool {
    let read = approval::read_lines(answer, &TaskId::team()).join("\n");
    let mut words = approval::words(&read);
    approval::holds_plain_marks_alone(&read)
        && words.next() == Some("yes")
        && words.all(|word| BESIDE_A_PLAIN_YES.contains(&word) || COURTESIES.contains(&word))
}

fn meant_by(answer: &str, number: Option<u32>) -> bool {
    let numbered = number
        .map(|number| (number, items::numbered_parts(answer)))
        .filter(|(_, parts)| !parts.is_empty());
    let Some((number, parts)) = numbered else {
        return meant(answer);
    };
    let mut own = parts.iter().filter(|part| part.n == number).peekable();
    own.peek().is_some() && own.all(|part| meant(&part.text))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Text {
    Absent,
    Unread,
    Held(Vec<u8>),
}

impl Text {
    #[must_use]
    pub fn sha(&self) -> String {
        match self {
            Text::Absent => ABSENT.to_owned(),
            Text::Unread => UNREAD.to_owned(),
            Text::Held(bytes) => sha256_hex(bytes),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Judged {
    Valid,
    Broken(String),
    Unclear,
}

#[derive(Debug, Clone)]
pub struct Seen {
    pub machine: String,
    pub name: MachineSetting,
    pub file: Text,
    pub judged: Judged,
    pub written: Option<Timestamp>,
    pub copies: BTreeMap<String, Vec<u8>>,
    pub target: Option<Judged>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Act {
    Nothing,
    Log(Box<SettingLine>),
    Repair {
        starts: Box<SettingLine>,
        target: String,
    },
}

fn logged(seen: &Seen, state: SettingState, sha: String) -> SettingLine {
    SettingLine {
        name: seen.name,
        machine: seen.machine.clone(),
        state,
        sha,
        was: None,
        settled: None,
        problem: None,
        why: None,
        note: None,
    }
}

impl Seen {
    fn settings_of(&self, sha: &str) -> Option<Value> {
        if sha == ABSENT {
            return Some(json!({}));
        }
        let held = match &self.file {
            Text::Held(bytes) if self.file.sha() == sha => Some(bytes),
            Text::Held(_) | Text::Absent | Text::Unread => None,
        };
        let bytes = held.or_else(|| self.copies.get(sha))?;
        serde_json::from_slice(bytes).ok()
    }

    fn same_settings(&self, one: &str, other: &str) -> bool {
        one == other
            || self
                .settings_of(one)
                .is_some_and(|one| self.settings_of(other) == Some(one))
    }
}

fn under_an_hour_ago(at: &Ts, now: Timestamp) -> bool {
    time::utc(at.as_str()).is_some_and(|at| now.duration_since(at) < TO_DO_WHAT_WAS_ANSWERED)
}

impl Standing {
    fn unconfirmed(&self, seen: &Seen, sha: &str) -> bool {
        self.doubts.iter().any(|doubt| {
            seen.same_settings(&doubt.sha, sha)
                && !doubt
                    .settled_since
                    .iter()
                    .any(|settled| seen.same_settings(settled, &doubt.sha))
        })
    }

    fn found_repaired(&self, sha: &str) -> Option<SettingLine> {
        let started = &self.last.said;
        let cut_short = started.state == SettingState::Broken && started.why.is_none();
        (cut_short && started.was.as_deref() == Some(sha)).then(|| repaired(started))?
    }

    fn meant_to_be(&self) -> Option<SettingLine> {
        let asking = self.asking.as_ref()?;
        let answer = asking.answer.as_ref()?;
        let asked = &asking.line.said;
        (answer.plain_yes && asked.state == SettingState::Good).then(|| {
            let mut line = asked.clone();
            line.was = self.good.as_ref().map(|good| good.sha.clone());
            line.settled = Some(SettingSettled::Answer);
            line
        })
    }

    fn valid(&self, seen: &Seen, sha: &str, now: Timestamp) -> Act {
        let log = |settled| {
            let mut line = logged(seen, SettingState::Good, sha.to_owned());
            line.settled = settled;
            line.was = self.good.as_ref().map(|good| good.sha.clone());
            Act::Log(Box::new(line))
        };
        let answered = self
            .asking
            .as_ref()
            .and_then(|asking| Some((asking, asking.answer.as_ref()?)));
        let another_than_good = self.good.as_ref().is_none_or(|good| good.sha != sha);
        let unconfirmed = self.unconfirmed(seen, sha);
        let mut answered_long_ago = false;
        if let Some((asking, answer)) = answered {
            if under_an_hour_ago(&answer.at, now) {
                let repaired_to_this =
                    self.last.said.state == SettingState::Repaired && self.last.said.sha == sha;
                if seen.same_settings(sha, &asking.line.said.sha) || repaired_to_this {
                    return Act::Nothing;
                }
                if !unconfirmed {
                    return log(Some(SettingSettled::Answer));
                }
            } else {
                answered_long_ago = true;
            }
        }
        let answered_about_it_lately = self.last_answer.as_ref().is_some_and(|answer| {
            !answer.plain_yes_to_a_change && under_an_hour_ago(&answer.at, now)
        });
        if another_than_good && answered_about_it_lately && !unconfirmed {
            return log(Some(SettingSettled::Answer));
        }
        let settled_again = self
            .settled
            .as_ref()
            .is_some_and(|settled| seen.same_settings(sha, &settled.sha));
        if settled_again && (another_than_good || self.asking.is_some()) {
            return log(Some(SettingSettled::Back));
        }
        if another_than_good || answered_long_ago || self.asked_about_a_broken_file() {
            log(None)
        } else {
            Act::Nothing
        }
    }

    fn asked_about_a_broken_file(&self) -> bool {
        self.last.said.state == SettingState::Broken && self.last.said.why.is_some()
    }

    #[must_use]
    pub fn target(&self, seen: &Seen) -> Option<&str> {
        let good = self.good.as_ref()?;
        let back_to = if self.unconfirmed(seen, &good.sha) {
            self.settled.as_ref()?
        } else {
            good
        };
        Some(&back_to.sha)
    }

    fn waits_for_daniel(&self, sha: &str, now: Timestamp) -> bool {
        let answer = self
            .asking
            .as_ref()
            .and_then(|asking| asking.answer.as_ref());
        answer.is_none_or(|answer| under_an_hour_ago(&answer.at, now) && self.last.said.sha == sha)
    }

    fn repairs_lately(&self, now: Timestamp) -> usize {
        self.repairs
            .iter()
            .filter_map(|started| time::utc(started.as_str()))
            .filter(|started| now.duration_since(*started) < REPAIRS_ARE_COUNTED_OVER)
            .count()
    }
}

fn repair_target<'a>(
    standing: Option<&'a Standing>,
    seen: &Seen,
    sha: &str,
    now: Timestamp,
) -> Result<&'a str, SettingWhy> {
    if seen.file == Text::Unread {
        return Err(SettingWhy::Unread);
    }
    let standing = standing.ok_or(SettingWhy::NoGood)?;
    let target = standing.target(seen).ok_or(SettingWhy::NoGood)?;
    if target != ABSENT && !seen.copies.contains_key(target) {
        Err(SettingWhy::CopyLost)
    } else if matches!(seen.target, Some(Judged::Broken(_))) || target == sha {
        Err(SettingWhy::Refused)
    } else if standing.repairs_lately(now) >= REPAIRS_BEFORE_ASKING {
        Err(SettingWhy::Twice)
    } else {
        Ok(target)
    }
}

fn broken(standing: Option<&Standing>, seen: &Seen, sha: String, now: Timestamp) -> Act {
    let mut line = logged(seen, SettingState::Broken, sha);
    line.was = standing
        .and_then(|standing| standing.target(seen))
        .map(str::to_owned);
    line.problem = match &seen.judged {
        Judged::Broken(problem) => Some(problem.clone()),
        Judged::Valid | Judged::Unclear => None,
    };
    if let Some(standing) = standing.filter(|standing| standing.asked_about_a_broken_file()) {
        if standing.waits_for_daniel(&line.sha, now) {
            return Act::Nothing;
        }
        line.why = Some(SettingWhy::Still);
        return Act::Log(Box::new(line));
    }
    match repair_target(standing, seen, &line.sha, now) {
        Ok(target) => Act::Repair {
            target: target.to_owned(),
            starts: Box::new(line),
        },
        Err(why) => {
            line.why = Some(why);
            Act::Log(Box::new(line))
        }
    }
}

#[must_use]
pub fn repaired(started: &SettingLine) -> Option<SettingLine> {
    Some(SettingLine {
        state: SettingState::Repaired,
        sha: started.was.clone()?,
        was: Some(started.sha.clone()),
        problem: None,
        why: None,
        ..started.clone()
    })
}

#[must_use]
pub fn decide(standing: Option<&Standing>, seen: &Seen, now: Timestamp) -> Act {
    let judged = match &seen.file {
        Text::Unread => None,
        Text::Absent | Text::Held(_) => Some(&seen.judged),
    };
    let editing = seen
        .written
        .is_some_and(|at| at <= now && now.duration_since(at) < AN_EDIT_MAY_STILL_BE_GOING);
    if editing || judged == Some(&Judged::Unclear) {
        return Act::Nothing;
    }
    let sha = seen.file.sha();
    let valid = judged == Some(&Judged::Valid);
    let target_cannot_be_judged = standing
        .and_then(|standing| standing.target(seen))
        .is_some_and(|target| {
            seen.copies.contains_key(target) && matches!(seen.target, None | Some(Judged::Unclear))
        });
    if !valid && target_cannot_be_judged {
        return Act::Nothing;
    }
    if let Some(standing) = standing {
        let found = standing.found_repaired(&sha).filter(|_| valid);
        if let Some(line) = found.or_else(|| standing.meant_to_be()) {
            return Act::Log(Box::new(line));
        }
    }
    if !valid {
        return broken(standing, seen, sha, now);
    }
    let Some(standing) = standing else {
        let mut line = logged(seen, SettingState::Good, sha);
        line.settled = Some(SettingSettled::First);
        return Act::Log(Box::new(line));
    };
    standing.valid(seen, &sha, now)
}

#[derive(Debug, Clone, PartialEq)]
pub struct Line {
    pub ts: Ts,
    pub said: SettingLine,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Kept {
    pub sha: String,
    pub since: Ts,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Answer {
    pub at: Ts,
    pub plain_yes: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LastAnswer {
    pub at: Ts,
    pub plain_yes_to_a_change: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Question {
    pub id: String,
    pub line: Line,
    pub item: Option<ItemId>,
    pub number: Option<u32>,
    pub answer: Option<Answer>,
    pub closed: bool,
    pub answered_before: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Doubt {
    pub sha: String,
    pub settled_since: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Told {
    pub line: Line,
    pub was_good_since: Option<Ts>,
    pub problem: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Standing {
    pub good: Option<Kept>,
    pub settled: Option<Kept>,
    pub last: Line,
    pub repairs: Vec<Ts>,
    pub asking: Option<Question>,
    pub earlier: Vec<Question>,
    pub last_answer: Option<LastAnswer>,
    pub doubts: Vec<Doubt>,
    pub to_tell: Vec<Told>,
}

#[must_use]
pub fn question_id(machine: &str, name: MachineSetting, ts: &Ts) -> String {
    let named = format!("{machine}/{}/{}", name.as_str(), ts.as_str());
    let hex: String = sha256_hex(named.as_bytes())
        .chars()
        .take(HEX_IN_A_QUESTION_ID)
        .collect();
    format!("setting-{}-{hex}", name.as_str())
}

fn answered_an_hour_before(asked: &Question, line: &Line) -> Option<String> {
    let answer = asked.answer.as_ref()?;
    let both_changes =
        asked.line.said.state == SettingState::Good && line.said.state == SettingState::Good;
    let now = time::utc(line.ts.as_str())?;
    (both_changes && !answer.plain_yes && !under_an_hour_ago(&answer.at, now))
        .then(|| asked.line.said.sha.clone())
}

fn keep(kept: &mut Option<Kept>, line: &Line) {
    if kept.as_ref().is_none_or(|kept| kept.sha != line.said.sha) {
        *kept = Some(Kept {
            sha: line.said.sha.clone(),
            since: line.ts.clone(),
        });
    }
}

impl Standing {
    fn opening(line: Line) -> Standing {
        Standing {
            good: None,
            settled: None,
            last: line,
            repairs: Vec::new(),
            asking: None,
            earlier: Vec::new(),
            last_answer: None,
            doubts: Vec::new(),
            to_tell: Vec::new(),
        }
    }

    fn take(&mut self, line: Line) {
        match line.said.state {
            SettingState::Good => {
                keep(&mut self.good, &line);
                if line.said.settled.is_some() {
                    keep(&mut self.settled, &line);
                    for doubt in &mut self.doubts {
                        doubt.settled_since.push(line.said.sha.clone());
                    }
                    self.earlier.extend(self.asking.take());
                } else {
                    self.ask(&line);
                }
                if line.said.settled == Some(SettingSettled::Answer) {
                    self.tell(&line, None, None);
                }
            }
            SettingState::Broken => match line.said.why {
                None => self.repairs.push(line.ts.clone()),
                Some(_) => self.ask(&line),
            },
            SettingState::Repaired => {
                let was_good_since = self
                    .good
                    .as_ref()
                    .filter(|good| good.sha == line.said.sha)
                    .map(|good| good.since.clone());
                let problem = self.last.said.problem.clone();
                self.tell(&line, was_good_since, problem);
                keep(&mut self.good, &line);
            }
        }
        self.last = line;
    }

    fn ask(&mut self, line: &Line) {
        let question = Question {
            id: question_id(&line.said.machine, line.said.name, &line.ts),
            line: line.clone(),
            item: None,
            number: None,
            answer: None,
            closed: false,
            answered_before: self
                .asking
                .as_ref()
                .and_then(|asked| answered_an_hour_before(asked, line)),
        };
        self.earlier.extend(self.asking.replace(question));
    }

    #[must_use]
    pub fn asked_and_not_answered(&self, sha: &str) -> bool {
        self.good.as_ref().is_some_and(|good| good.sha == sha)
            && self
                .settled
                .as_ref()
                .is_none_or(|settled| settled.sha != sha)
            && self.earlier.iter().any(|question| {
                question.line.said.state == SettingState::Good
                    && question.line.said.sha == sha
                    && question.item.is_some()
                    && question.answer.is_none()
            })
    }

    fn tell(&mut self, line: &Line, was_good_since: Option<Ts>, problem: Option<String>) {
        self.to_tell.push(Told {
            line: line.clone(),
            was_good_since,
            problem,
        });
    }

    fn questions(&mut self) -> impl Iterator<Item = &mut Question> {
        self.asking.iter_mut().chain(&mut self.earlier)
    }

    fn opened(&mut self, opened: &ItemOpened) {
        for question in self.questions() {
            if opened.key.as_deref() == Some(team_ask_key(&question.id).as_str()) {
                question.item = Some(opened.item.clone());
            }
        }
    }

    fn numbered(&mut self, numbered: &ItemNumbered) {
        let number = numbered
            .number
            .as_u64()
            .and_then(|number| u32::try_from(number).ok());
        for question in self.questions() {
            if question.item.as_ref() == Some(&numbered.item) {
                question.number = number;
            }
        }
    }

    fn closed(&mut self, closed: &ItemClosed, at: &Ts) {
        let Some(question) = self
            .questions()
            .find(|question| question.item.as_ref() == Some(&closed.item))
        else {
            return;
        };
        question.closed = true;
        if closed.reason != ItemClosedReason::Answered {
            return;
        }
        let answer = closed.answer.as_deref().unwrap_or_default();
        let plain_yes = meant_by(answer, question.number);
        question.answer = Some(Answer {
            at: at.clone(),
            plain_yes,
        });
        let change = question.line.said.state == SettingState::Good;
        let sha = question.line.said.sha.clone();
        self.last_answer = Some(LastAnswer {
            at: at.clone(),
            plain_yes_to_a_change: plain_yes && change,
        });
        if change && !plain_yes {
            self.doubts.retain(|doubt| doubt.sha != sha);
            self.doubts.push(Doubt {
                sha,
                settled_since: Vec::new(),
            });
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct Settings {
    standings: BTreeMap<(String, MachineSetting), Standing>,
}

impl Settings {
    #[must_use]
    pub fn new() -> Settings {
        Settings::default()
    }

    #[must_use]
    pub fn get(&self, machine: &str, name: MachineSetting) -> Option<&Standing> {
        self.standings.get(&(machine.to_owned(), name))
    }

    pub(crate) fn apply(&mut self, event: &Event) {
        if let EventKind::Setting(said) = &event.kind {
            if event.task == TaskId::team() {
                let line = Line {
                    ts: event.ts.clone(),
                    said: (**said).clone(),
                };
                self.standings
                    .entry((said.machine.clone(), said.name))
                    .or_insert_with(|| Standing::opening(line.clone()))
                    .take(line);
            }
        } else if let EventKind::ItemOpened(opened) = &event.kind {
            self.standings
                .values_mut()
                .for_each(|standing| standing.opened(opened));
        } else if let EventKind::ItemNumbered(numbered) = &event.kind {
            self.standings
                .values_mut()
                .for_each(|standing| standing.numbered(numbered));
        } else if let EventKind::ItemClosed(closed) = &event.kind {
            self.standings
                .values_mut()
                .for_each(|standing| standing.closed(closed, &event.ts));
        }
    }
}
