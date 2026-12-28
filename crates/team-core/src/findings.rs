use std::collections::{HashMap, HashSet};

use jiff::Timestamp;
use team_model::error::{Error, ItemReason};
use team_model::event::{
    Event, EventKind, FindingExpired, FindingFate, FindingNote, FindingRecorded, FindingTriaged,
    NewEvent, ProposalAmended, ProposalApproved, ProposalApprovedBy, ProposalDropped, ProposalKind,
    ProposalProposed, ProposalSize,
};
use team_model::finding::{self, FindingInput, FindingState};
use team_model::ids::{BodyHash, FindingId, ProposalId, TaskId, Ts};
use team_model::proposal::ProposalState;

use crate::replay::Replay;

pub const KEPT_PENDING_DAYS: i64 = 14;
pub const DROPPED: &str = "its findings were all let go or expired";
const NOTE_LINES: usize = 40;

#[derive(Debug, Clone, PartialEq, Eq)]
struct Facts {
    task: TaskId,
    review: Ts,
    number: u64,
    recorded_in: ProposalId,
    note: FindingNote,
    design: bool,
    fate: Option<FindingFate>,
    ended: Option<Ts>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Review {
    ts: Ts,
    head: String,
    verdict: String,
    change: Vec<u64>,
    before: Vec<u64>,
    design: Vec<u64>,
    sent_back: Vec<u64>,
    report: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Mark {
    Review(Box<Review>),
    Done {
        session: String,
        report: Option<String>,
    },
    Launch {
        session: String,
        project: Option<String>,
    },
}

impl Mark {
    fn of(event: &Event) -> Option<Mark> {
        if let EventKind::Launch(launch) = &event.kind {
            return Some(Mark::Launch {
                session: launch.session.clone(),
                project: launch.project.clone(),
            });
        }
        if let EventKind::Done(done) = &event.kind {
            return (done.role == "reviewer").then(|| Mark::Done {
                session: done.session.clone(),
                report: done.report_id.clone(),
            });
        }
        let EventKind::Review(review) = &event.kind else {
            return None;
        };
        Some(Mark::Review(Box::new(Review {
            ts: event.ts.clone(),
            head: review.head.clone(),
            verdict: review.verdict.as_str().to_owned(),
            change: review.change.clone().unwrap_or_default(),
            before: review.before.clone().unwrap_or_default(),
            design: review.design.clone().unwrap_or_default(),
            sent_back: review.sent_back.clone().unwrap_or_default(),
            report: review.report.clone(),
        })))
    }

    fn review(&self) -> Option<&Review> {
        if let Mark::Review(review) = self {
            Some(review)
        } else {
            None
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
struct Task {
    project: Option<String>,
    marks: Vec<Mark>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Findings {
    machine: finding::Findings,
    facts: HashMap<FindingId, Facts>,
    order: Vec<FindingId>,
    tasks: HashMap<TaskId, Task>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Listed {
    pub finding: FindingId,
    pub task: TaskId,
    pub review: Ts,
    pub number: u64,
    pub state: FindingState,
    pub note: FindingNote,
    pub design: bool,
    pub recorded_in: ProposalId,
    pub proposal: Option<ProposalId>,
    pub fate: Option<FindingFate>,
    pub ended: Option<Ts>,
}

impl Findings {
    #[must_use]
    pub fn new() -> Findings {
        Findings::default()
    }

    pub(crate) fn apply(&mut self, event: &Event) -> Vec<Error> {
        self.mark(event);
        let mut refused = Vec::new();
        for (finding, stepped) in self.machine.apply(event) {
            match stepped {
                Ok(_) => self.take(event, &finding),
                Err(error) => refused.push(error),
            }
        }
        refused
    }

    fn take(&mut self, event: &Event, finding: &FindingId) {
        if let EventKind::FindingRecorded(recorded) = &event.kind
            && let Some((review, number)) = parts(finding)
        {
            self.order.push(finding.clone());
            self.facts.insert(
                finding.clone(),
                Facts {
                    task: event.task.clone(),
                    review,
                    number,
                    recorded_in: recorded.proposal.clone(),
                    note: recorded.note,
                    design: recorded.design,
                    fate: None,
                    ended: None,
                },
            );
            return;
        }
        let fate = if let EventKind::FindingTriaged(triaged) = &event.kind {
            Some(triaged.fate)
        } else if let EventKind::FindingExpired(_) = &event.kind {
            None
        } else {
            return;
        };
        if let Some(facts) = self.facts.get_mut(finding) {
            facts.fate = fate;
            facts.ended = Some(event.ts.clone());
        }
    }

    fn mark(&mut self, event: &Event) {
        if let EventKind::Opened(opened) = &event.kind {
            let task = self.tasks.entry(event.task.clone()).or_default();
            task.project.get_or_insert_with(|| opened.project.clone());
            return;
        }
        let Some(mark) = Mark::of(event) else {
            return;
        };
        self.tasks
            .entry(event.task.clone())
            .or_default()
            .marks
            .push(mark);
    }

    #[must_use]
    pub fn listed(&self) -> Vec<Listed> {
        self.order
            .iter()
            .filter_map(|id| {
                let facts = self.facts.get(id)?;
                let known = self.machine.get(id)?;
                Some(Listed {
                    finding: id.clone(),
                    task: facts.task.clone(),
                    review: facts.review.clone(),
                    number: facts.number,
                    state: known.state,
                    note: facts.note,
                    design: facts.design,
                    recorded_in: facts.recorded_in.clone(),
                    proposal: known.proposal.clone(),
                    fate: facts.fate,
                    ended: facts.ended.clone(),
                })
            })
            .collect()
    }

    #[must_use]
    pub fn state(&self, finding: &FindingId) -> Option<FindingState> {
        self.machine.state(finding)
    }

    fn recorded(&self, findings: &[FindingId]) -> Option<&ProposalId> {
        findings
            .iter()
            .find_map(|id| self.facts.get(id).map(|facts| &facts.recorded_in))
    }
}

fn parts(finding: &FindingId) -> Option<(Ts, u64)> {
    let mut parts = finding.as_str().split('/').skip(1);
    let review = Ts::new(parts.next()?).ok()?;
    let number = parts.next()?.parse().ok()?;
    Some((review, number))
}

impl Task {
    fn reviews_at<'task>(
        &'task self,
        ts: &'task Ts,
    ) -> impl Iterator<Item = (usize, &'task Review)> + 'task {
        self.marks
            .iter()
            .enumerate()
            .filter_map(move |(index, mark)| {
                mark.review()
                    .filter(|review| review.ts == *ts)
                    .map(|review| (index, review))
            })
    }

    fn project_of(&self, index: usize) -> Option<&str> {
        let review = self.marks.get(index)?.review()?;
        let done = match &review.report {
            Some(wanted) => self.marks.iter().position(
                |mark| matches!(mark, Mark::Done { report: Some(report), .. } if report == wanted),
            )?,
            None => {
                let (next, mark) = self
                    .marks
                    .iter()
                    .enumerate()
                    .skip(index + 1)
                    .find(|(_, mark)| matches!(mark, Mark::Review(_) | Mark::Done { .. }))?;
                matches!(mark, Mark::Done { .. }).then_some(next)?
            }
        };
        let Some((before, [Mark::Done { session, .. }, ..])) = self.marks.split_at_checked(done)
        else {
            return None;
        };
        before.iter().rev().find_map(|mark| {
            if let Mark::Launch {
                session: launched,
                project,
            } = mark
                && launched == session
            {
                Some(project.as_deref())
            } else {
                None
            }
        })?
    }

    fn review<'task>(&'task self, ts: &'task Ts, project: &str) -> Option<&'task Review> {
        let at: Vec<(usize, &Review)> = self.reviews_at(ts).collect();
        let made: Vec<&Review> = at
            .iter()
            .filter(|(index, _)| self.project_of(*index).is_none_or(|made| made == project))
            .map(|(_, review)| *review)
            .collect();
        made.last()
            .copied()
            .or_else(|| at.last().map(|(_, review)| *review))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Queued {
    pub number: u64,
    pub note: FindingNote,
    pub design: bool,
}

fn queued(review: &Review) -> Vec<Queued> {
    let notes = review
        .change
        .iter()
        .map(|number| (*number, FindingNote::Change))
        .chain(
            review
                .before
                .iter()
                .map(|number| (*number, FindingNote::Before)),
        );
    notes
        .filter(|(number, _)| !review.sent_back.contains(number))
        .map(|(number, note)| Queued {
            number,
            note,
            design: review.design.contains(&number),
        })
        .collect()
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Shown {
    pub path: Option<String>,
    pub text: Option<String>,
    pub home: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Recording {
    pub task: TaskId,
    pub project: String,
    pub review: Ts,
    pub file: Shown,
    pub task_dir: String,
    pub design_watch: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Recorded {
    Nothing(String),
    Already(String),
    Record {
        proposal: ProposalId,
        body: Vec<u8>,
        events: Vec<NewEvent>,
        lines: Vec<String>,
    },
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::FindingsRefused(why))
}

#[must_use]
pub fn proposal_name(project: &str, task: &TaskId, k: usize) -> String {
    let task = task.as_str().to_ascii_lowercase();
    if k > 1 {
        format!("{project}-{task}-review-notes-{k}")
    } else {
        format!("{project}-{task}-review-notes")
    }
}

fn list(numbers: &[String]) -> String {
    match numbers {
        [] => String::new(),
        [one] => one.clone(),
        [rest @ .., last] => format!("{} and {last}", rest.join(", ")),
    }
}

pub fn record(
    replay: &Replay,
    recording: &Recording,
    body_of: &dyn Fn(&BodyHash) -> Option<Vec<u8>>,
    at: &Ts,
) -> Result<Recorded, Error> {
    let Recording {
        task: task_id,
        project,
        review: ts,
        ..
    } = recording;
    let task = replay
        .findings
        .tasks
        .get(task_id)
        .filter(|task| task.project.is_some())
        .ok_or_else(|| refused(format!("{task_id} has no opened in the ledger")))?;
    let review = task
        .review(ts, project)
        .ok_or_else(|| refused(format!("{task_id} has no review logged at {ts}")))?;
    let head8: String = review.head.chars().take(8).collect();
    let named = format!("{task_id}'s review of {head8}");
    let notes = queued(review);
    if notes.is_empty() {
        return Ok(Recorded::Nothing(format!("{named} queues no note")));
    }
    let ids = notes
        .iter()
        .map(|queued| FindingId::of(task_id, ts, queued.number))
        .collect::<Result<Vec<_>, _>>()?;
    if let Some(proposal) = replay.findings.recorded(&ids) {
        let theirs = replay.queue.project(proposal).unwrap_or(project);
        if theirs != project {
            return Err(refused(format!(
                "{named} in project {project} was logged at {ts}, as was a review of project {theirs} whose notes hold the same finding ids in proposal {proposal}; a finding's id names no project, so its notes are not recorded: keep them by hand with team queue propose"
            )));
        }
        return Ok(Recorded::Already(format!(
            "already recorded {named} in proposal {proposal}"
        )));
    }
    let proposals = replay.queue.proposals();
    let (proposal, state) = (1..)
        .map(|k| ProposalId::new(proposal_name(project, task_id, k)))
        .find_map(|id| match id {
            Err(error) => Some(Err(error)),
            Ok(id) => match proposals.state(&id) {
                None | Some(ProposalState::Proposed | ProposalState::Approved) => {
                    let state = proposals.state(&id);
                    Some(Ok((id, state)))
                }
                Some(_) => None,
            },
        })
        .unwrap_or_else(|| Err(refused(format!("{task_id} has no free proposal name"))))?;
    let folder = if task.project.as_deref() == Some(project) {
        "scratch".to_owned()
    } else {
        format!("scratch-{project}")
    };
    let (shown, archived) = shown(recording, &folder);
    let (entries, missing) = entries(&notes, recording.file.text.as_deref(), &shown);
    let section = format!(
        "## The review of {head8}, {}\n\nReview: {ts}, head {}, {shown}{archived}\n\n{entries}",
        review.verdict, review.head
    );
    let mut events = Vec::new();
    let body = match state {
        None => {
            let body = format!("# {task_id}'s review notes\n\n{section}");
            let proposed = ProposalProposed {
                after: Some(vec![format!("{task_id} merged")]),
                from: Some(vec![task_id.clone()]),
                ..ProposalProposed::new(
                    proposal.clone(),
                    ProposalKind::ReviewNotes,
                    project.to_owned(),
                    format!(
                        "{project}: {task_id}'s review notes, the plain notes its PR merged with, for a follow-up"
                    ),
                    3,
                    ProposalSize::Small,
                    BodyHash::of(body.as_bytes()),
                )
            };
            events.push(NewEvent::team(at, proposed));
            body
        }
        Some(_) => {
            let current = proposals
                .get(&proposal)
                .map(|known| known.body.clone())
                .and_then(|hash| body_of(&hash))
                .ok_or_else(|| {
                    refused(format!(
                        "the body of proposal {proposal} cannot be read, so the review's section cannot be added to it"
                    ))
                })?;
            let mut body = String::from_utf8_lossy(&current).into_owned();
            if !body.is_empty() && !body.ends_with('\n') {
                body.push('\n');
            }
            body.push('\n');
            body.push_str(&section);
            let amended = ProposalAmended {
                body: Some(BodyHash::of(body.as_bytes())),
                ..ProposalAmended::new(proposal.clone())
            };
            events.push(NewEvent::team(at, amended));
            body
        }
    };
    let approve = !recording.design_watch && state != Some(ProposalState::Approved);
    if approve {
        let approved = ProposalApproved {
            proposal: proposal.clone(),
            by: ProposalApprovedBy::Rule,
            message: None,
            note: None,
        };
        events.push(NewEvent::team(at, approved));
    }
    for (queued, finding) in notes.iter().zip(&ids) {
        let found = FindingRecorded {
            finding: finding.clone(),
            proposal: proposal.clone(),
            note: queued.note,
            design: queued.design,
        };
        events.push(NewEvent::new(at, task_id, found));
        if !recording.design_watch {
            let triaged = FindingTriaged {
                finding: finding.clone(),
                fate: FindingFate::Patch,
                proposal: Some(proposal.clone()),
                note: None,
            };
            events.push(NewEvent::new(at, task_id, triaged));
        }
    }
    let numbers: Vec<String> = notes
        .iter()
        .map(|queued| queued.number.to_string())
        .collect();
    let mut lines = vec![format!(
        "recorded notes {} of {named} in proposal {proposal}",
        list(&numbers)
    )];
    lines.extend(missing.iter().map(|number| {
        format!("note {number} of {named} was not found in {shown}: its entry says so")
    }));
    Ok(Recorded::Record {
        proposal,
        body: body.into_bytes(),
        events,
        lines,
    })
}

fn shown(recording: &Recording, folder: &str) -> (String, String) {
    let Some(path) = &recording.file.path else {
        return ("-".to_owned(), String::new());
    };
    let marker = format!("/{}/", recording.task_dir);
    if let Some((_, below)) = path.rsplit_once(&marker)
        && !below.is_empty()
    {
        return (
            format!("{}/{below}", recording.task_dir),
            format!(
                " (archived at {}'s close as tasks/{}/{folder}/{below})",
                recording.task, recording.task
            ),
        );
    }
    let home = recording
        .file
        .home
        .as_deref()
        .map(|home| format!("{}/", home.trim_end_matches('/')));
    match home.as_deref().and_then(|home| path.strip_prefix(home)) {
        Some(below) if home.as_deref() != Some("/") => (format!("~/{below}"), String::new()),
        _ => (path.clone(), String::new()),
    }
}

struct Marker<'line> {
    hashes: usize,
    number: String,
    runs_on: bool,
    rest: &'line str,
}

fn digits(text: &str) -> Option<(&str, &str)> {
    let count = text.bytes().take_while(u8::is_ascii_digit).count();
    text.split_at_checked(count)
        .filter(|(number, _)| !number.is_empty())
}

fn numbered(line: &str) -> Option<(String, bool, &str)> {
    if let Some(rest) = line.strip_prefix("**") {
        let (number, after) = digits(rest)?;
        return [("**. ", false), (".** ", false), (". ", true)]
            .into_iter()
            .find_map(|(tail, runs_on)| {
                after
                    .strip_prefix(tail)
                    .map(|rest| (number.to_owned(), runs_on, rest))
            });
    }
    let (number, after) = digits(line)?;
    after
        .strip_prefix(". ")
        .map(|rest| (number.to_owned(), false, rest))
}

fn marker(line: &str) -> Option<Marker<'_>> {
    let after_hashes = line.trim_start_matches('#');
    let hashes = line.len() - after_hashes.len();
    if hashes > 0 {
        let after_spaces = after_hashes.trim_start_matches(' ');
        if after_spaces.len() < after_hashes.len()
            && let Some((number, runs_on, rest)) = numbered(after_spaces)
        {
            return Some(Marker {
                hashes,
                number,
                runs_on,
                rest,
            });
        }
    }
    numbered(line).map(|(number, runs_on, rest)| Marker {
        hashes: 0,
        number,
        runs_on,
        rest,
    })
}

fn says_note(line: &str) -> bool {
    let lower = line.to_ascii_lowercase();
    let word =
        |byte: Option<u8>| byte.is_some_and(|byte| byte.is_ascii_alphanumeric() || byte == b'_');
    let bytes = lower.as_bytes();
    lower.match_indices("note").any(|(at, _)| {
        let before = at
            .checked_sub(1)
            .and_then(|index| bytes.get(index).copied());
        let after = bytes.get(at + 4).copied();
        !word(before) && !word(after)
    })
}

fn blank(line: &str) -> bool {
    line.bytes().all(|byte| byte == b' ' || byte == b'\t')
}

fn entries(notes: &[Queued], text: Option<&str>, shown: &str) -> (String, Vec<u64>) {
    let asked: HashSet<String> = notes
        .iter()
        .map(|queued| queued.number.to_string())
        .collect();
    let mut blocks: HashMap<String, (String, Vec<String>)> = HashMap::new();
    let mut open: Option<String> = None;
    for line in text.unwrap_or_default().lines() {
        let line = line.strip_suffix('\r').unwrap_or(line);
        if line.starts_with('#') || numbered(line).is_some() {
            open = None;
        }
        if let Some(found) = marker(line)
            && found.hashes <= 6
            && asked.contains(&found.number)
            && !blocks.contains_key(&found.number)
            && says_note(line)
        {
            let mut first = found.rest.trim_start_matches(' ').to_owned();
            if found.runs_on {
                first.insert_str(0, "**");
            }
            blocks.insert(found.number.clone(), (first, Vec::new()));
            open = Some(found.number);
            continue;
        }
        if let Some(open) = &open
            && let Some((_, block)) = blocks.get_mut(open)
        {
            block.push(line.to_owned());
        }
    }
    let mut written = String::new();
    let mut missing = Vec::new();
    for queued in notes {
        let scope = if queued.design {
            format!("{}, design", queued.note.as_str())
        } else {
            queued.note.as_str().to_owned()
        };
        let entry = format!("- Note {} ({scope}): ", queued.number);
        let Some((first, block)) = blocks.get(&queued.number.to_string()) else {
            written.push_str(&format!(
                "{entry}not found in {shown}; read it in the review there\n"
            ));
            missing.push(queued.number);
            continue;
        };
        let kept = block
            .iter()
            .rposition(|line| !blank(line))
            .map_or(0, |last| last + 1);
        written.push_str(&format!("{entry}{first}\n"));
        for line in block.iter().take(kept.min(NOTE_LINES - 1)) {
            if blank(line) {
                written.push('\n');
            } else {
                written.push_str(&format!("    {line}\n"));
            }
        }
        if kept >= NOTE_LINES {
            written.push_str("    (cut at 40 lines; read the rest in the review)\n");
        }
    }
    (written, missing)
}

pub fn triage(
    replay: &Replay,
    finding: &FindingId,
    fate: FindingFate,
    proposal: Option<&ProposalId>,
    at: &Ts,
) -> Result<NewEvent, Error> {
    let input = match fate {
        FindingFate::Patch | FindingFate::Design => FindingInput::Keep,
        FindingFate::Drop => FindingInput::LetGo,
    };
    replay.findings.machine.next(finding, input)?;
    let task = replay
        .findings
        .facts
        .get(finding)
        .map(|facts| facts.task.clone())
        .ok_or_else(|| refused(format!("finding {finding} was never recorded")))?;
    match (fate, proposal) {
        (FindingFate::Drop, None) => {}
        (FindingFate::Drop, Some(_)) => {
            return Err(refused(format!(
                "a finding let go goes into no proposal, so {finding} cannot be dropped into one"
            )));
        }
        (FindingFate::Patch | FindingFate::Design, None) => {
            return Err(refused(format!(
                "a finding kept as {} goes into a proposal: name it",
                fate.as_str()
            )));
        }
        (FindingFate::Patch | FindingFate::Design, Some(proposal)) => {
            match replay.queue.proposals().state(proposal) {
                Some(ProposalState::Proposed | ProposalState::Approved) => {}
                None => {
                    return Err(Error::from(ItemReason::ProposalNeverProposed(
                        proposal.to_string(),
                    )));
                }
                Some(state) => {
                    return Err(refused(format!(
                        "proposal {proposal} is {}: a finding is kept only in a proposed or approved one",
                        state.name()
                    )));
                }
            }
        }
    }
    let triaged = FindingTriaged {
        finding: finding.clone(),
        fate,
        proposal: proposal.cloned(),
        note: None,
    };
    Ok(NewEvent::new(at, &task, triaged))
}

fn due(review: &Ts, now: Timestamp) -> bool {
    review.as_str().parse::<Timestamp>().is_ok_and(|then| {
        now.as_second().saturating_sub(then.as_second()) >= KEPT_PENDING_DAYS * 86_400
    })
}

pub fn expiries(replay: &Replay, now: Timestamp) -> Result<Vec<NewEvent>, Error> {
    let at = Ts::new(format!("{now:.0}"))?;
    let listed = replay.findings.listed();
    let due: HashSet<&FindingId> = listed
        .iter()
        .filter(|found| found.state == FindingState::Pending)
        .filter(|found| due(&found.review, now))
        .map(|found| &found.finding)
        .collect();
    let mut events: Vec<NewEvent> = listed
        .iter()
        .filter(|found| due.contains(&found.finding))
        .map(|found| {
            let expired = FindingExpired {
                finding: found.finding.clone(),
                note: None,
            };
            NewEvent::new(&at, &found.task, expired)
        })
        .collect();
    for proposal in replay.queue.proposals().proposals() {
        if proposal.kind != ProposalKind::ReviewNotes || proposal.state != ProposalState::Proposed {
            continue;
        }
        let recorded = listed.iter().any(|found| found.recorded_in == proposal.id);
        let holds = listed.iter().any(|found| {
            found.proposal.as_ref() == Some(&proposal.id)
                && !due.contains(&found.finding)
                && matches!(found.state, FindingState::Pending | FindingState::Kept)
        });
        if recorded && !holds {
            let dropped = ProposalDropped {
                proposal: proposal.id.clone(),
                reason: DROPPED.to_owned(),
                note: None,
            };
            events.push(NewEvent::team(&at, dropped));
        }
    }
    Ok(events)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Noted {
    pub head: Option<String>,
    pub text: String,
}

#[must_use]
pub fn noted(body: &str, review: &Ts, number: u64) -> Option<Noted> {
    let line = format!("Review: {review}, ");
    let entry = format!("- Note {number} (");
    let mut head = None;
    let mut inside = false;
    for text in body.lines() {
        if let Some(heading) = text.strip_prefix("## ") {
            inside = false;
            head = heading
                .strip_prefix("The review of ")
                .and_then(|rest| rest.split(',').next())
                .map(str::to_owned);
            continue;
        }
        if text.starts_with(&line) {
            inside = true;
            continue;
        }
        if inside
            && let Some(rest) = text.strip_prefix(&entry)
            && let Some((_, said)) = rest.split_once("): ")
        {
            return Some(Noted {
                head,
                text: said.to_owned(),
            });
        }
    }
    None
}
