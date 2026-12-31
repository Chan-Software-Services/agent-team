use std::cell::RefCell;
use std::collections::HashMap;
use std::sync::Arc;

use team_api::wire::{
    FindingListed, FindingsApplyAnswer, FindingsApplyRequest, FindingsApplyStep, FindingsFate,
    FindingsListAnswer, FindingsLookAnswer, FindingsLookNumbers, FindingsLookQuery,
    FindingsNumbersAnswer, FindingsNumbersQuery, FindingsRecordAnswer, FindingsRecordRequest,
    FindingsTriageAnswer, FindingsTriageRequest, QueueAmendRequest, QueueApproveRequest,
    QueueDropRequest, QueueProposeRequest,
};
use team_clock::{Clock, SystemClock, Timestamp};
use team_core::bodies;
use team_core::fence::{self, Holds};
use team_core::findings::{self, Recorded, Recording, Shown};
use team_core::numbers::{self, Numbers};
use team_core::queue::{self, ApplyStep, Applying, Look, LookFiles};
use team_core::writer::{Batch, Writer};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::event::{EventKind, FindingFate, NewEvent};
use team_model::ids::{BodyHash, FindingId, ProposalId, TaskId, Ts};
use team_model::lease::FINDINGS;
use team_model::registry::{Project, Triage};
use team_platform::Platform;
use tokio::sync::oneshot;

use crate::api::{Job, Shared};
use crate::posts::{self, APPEND_WAIT, WRITER, lease_refusal};

const NUMBERS_SCHEMA: &str = "team-findings-numbers/1";

#[derive(Debug)]
pub enum Change {
    Record(Box<Recording>),
    Triage {
        finding: FindingId,
        fate: FindingFate,
        proposal: Option<ProposalId>,
        pattern: Option<String>,
    },
    List,
    Look {
        project: String,
        list: bool,
    },
    Apply(Box<FindingsApplyRequest>),
    Numbers {
        project: String,
        since: Ts,
        until: Option<Ts>,
    },
    Expire(Timestamp),
}

#[derive(Debug)]
pub enum Changed {
    Recorded {
        proposals: Vec<ProposalId>,
        lines: Vec<String>,
    },
    Triaged(String),
    Listed(Vec<FindingListed>),
    Looked {
        look: Box<Look>,
        list: Option<String>,
    },
    Planned(Box<FindingsApplyAnswer>),
    Numbered {
        until: Ts,
        numbers: Box<Numbers>,
    },
    Expired(Vec<String>),
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::FindingsRefused(why))
}

pub async fn record(
    shared: Arc<Shared>,
    request: FindingsRecordRequest,
) -> Result<FindingsRecordAnswer, Error> {
    let task = TaskId::new(&request.task)?;
    let review = Ts::new(&request.review)?;
    lease_refusal(&shared, FINDINGS).await?;
    let registry = posts::registry(&shared).await?.map_err(refused)?;
    let project = registry
        .project(&request.project)
        .map_err(|reason| refused(reason.to_string()))?;
    let recording = Recording {
        task,
        project: request.project,
        review,
        file: Shown {
            path: request.file,
            text: request.text,
            home: request.home,
        },
        task_dir: project.task_dir.trim_end_matches('/').to_owned(),
        triage: project.triage(),
    };
    match run(&shared, Change::Record(Box::new(recording))).await? {
        Changed::Recorded { proposals, lines } => Ok(FindingsRecordAnswer {
            proposals: proposals
                .into_iter()
                .map(|proposal| proposal.to_string())
                .collect(),
            lines,
        }),
        Changed::Triaged(_)
        | Changed::Listed(_)
        | Changed::Looked { .. }
        | Changed::Planned(_)
        | Changed::Numbered { .. }
        | Changed::Expired(_) => Err(unexpected()),
    }
}

pub async fn triage(
    shared: Arc<Shared>,
    request: FindingsTriageRequest,
) -> Result<FindingsTriageAnswer, Error> {
    let finding = FindingId::new(&request.finding)?;
    let proposal = request.proposal.map(ProposalId::new).transpose()?;
    let fate = match request.fate {
        FindingsFate::Patch => FindingFate::Patch,
        FindingsFate::Design => FindingFate::Design,
        FindingsFate::Drop => FindingFate::Drop,
    };
    lease_refusal(&shared, FINDINGS).await?;
    let change = Change::Triage {
        finding,
        fate,
        proposal,
        pattern: request.pattern,
    };
    match run(&shared, change).await? {
        Changed::Triaged(line) => Ok(FindingsTriageAnswer { line }),
        Changed::Recorded { .. }
        | Changed::Listed(_)
        | Changed::Looked { .. }
        | Changed::Planned(_)
        | Changed::Numbered { .. }
        | Changed::Expired(_) => Err(unexpected()),
    }
}

pub async fn list(shared: Arc<Shared>) -> Result<FindingsListAnswer, Error> {
    match run(&shared, Change::List).await? {
        Changed::Listed(findings) => Ok(FindingsListAnswer { findings }),
        Changed::Recorded { .. }
        | Changed::Triaged(_)
        | Changed::Numbered { .. }
        | Changed::Looked { .. }
        | Changed::Planned(_)
        | Changed::Expired(_) => Err(unexpected()),
    }
}

pub async fn look(
    shared: Arc<Shared>,
    query: FindingsLookQuery,
) -> Result<FindingsLookAnswer, Error> {
    let registry = posts::registry(&shared).await?.map_err(refused)?;
    let project = registry
        .project(&query.project)
        .map_err(|reason| refused(reason.to_string()))?;
    match project.triage() {
        Triage::Notes => {}
        Triage::Architecture | Triage::Nobody => {
            return Err(refused(no_look(&query.project, project)));
        }
    }
    let asked = Change::Look {
        project: query.project.clone(),
        list: query.list,
    };
    match run(&shared, asked).await? {
        Changed::Looked { look, list } => Ok(FindingsLookAnswer {
            look: crate::queue::look_of(&query.project, &look),
            list,
        }),
        Changed::Recorded { .. }
        | Changed::Triaged(_)
        | Changed::Listed(_)
        | Changed::Planned(_)
        | Changed::Numbered { .. }
        | Changed::Expired(_) => Err(unexpected()),
    }
}

pub async fn apply(
    shared: Arc<Shared>,
    request: FindingsApplyRequest,
) -> Result<FindingsApplyAnswer, Error> {
    match run(&shared, Change::Apply(Box::new(request))).await? {
        Changed::Planned(answer) => Ok(*answer),
        Changed::Recorded { .. }
        | Changed::Triaged(_)
        | Changed::Listed(_)
        | Changed::Looked { .. }
        | Changed::Numbered { .. }
        | Changed::Expired(_) => Err(unexpected()),
    }
}

fn planned(
    platform: &dyn Platform,
    writer: &Writer,
    request: &FindingsApplyRequest,
) -> Result<FindingsApplyAnswer, Error> {
    let task = TaskId::new(&request.task)?;
    let files = LookFiles {
        list: &request.list,
        rows: &request.rows,
        causes: &request.causes,
        bodies: &request.bodies,
    };
    let Applying {
        steps,
        left,
        report,
    } = queue::apply(
        writer.replay(),
        &request.project,
        &task,
        &files,
        &bodies_read_once(platform, writer),
    )
    .map_err(|why| refused(why.to_string()))?;
    Ok(FindingsApplyAnswer {
        steps: steps.into_iter().map(wire_step).collect(),
        left,
        report,
    })
}

fn wire_step(step: ApplyStep) -> FindingsApplyStep {
    match step {
        ApplyStep::Propose {
            proposal,
            fields,
            body,
        } => FindingsApplyStep::Propose(QueueProposeRequest {
            proposal: proposal.to_string(),
            fields: crate::queue_verbs::wire_fields(*fields),
            body,
        }),
        ApplyStep::Triage {
            finding,
            fate,
            proposal,
            pattern,
        } => FindingsApplyStep::Triage(FindingsTriageRequest {
            finding: finding.to_string(),
            fate: match fate {
                FindingFate::Patch => FindingsFate::Patch,
                FindingFate::Design => FindingsFate::Design,
                FindingFate::Drop => FindingsFate::Drop,
            },
            proposal: proposal.map(|proposal| proposal.to_string()),
            pattern,
        }),
        ApplyStep::Amend {
            proposal,
            fields,
            body,
        } => FindingsApplyStep::Amend(QueueAmendRequest {
            proposal: proposal.to_string(),
            fields: crate::queue_verbs::wire_fields(*fields),
            body: Some(body),
        }),
        ApplyStep::Approve { proposal, reason } => {
            FindingsApplyStep::Approve(QueueApproveRequest {
                proposal: proposal.to_string(),
                message: None,
                reason: Some(reason),
            })
        }
        ApplyStep::Drop { proposal, reason } => FindingsApplyStep::Drop(QueueDropRequest {
            proposal: proposal.to_string(),
            reason,
        }),
    }
}

fn no_look(name: &str, project: &Project) -> String {
    if project.notes_look {
        format!(
            "{name} sets design_watch beside notes_look, so its notes go to the architecture review and it has no notes look"
        )
    } else {
        format!("{name} does not set notes_look")
    }
}

pub async fn numbers(
    shared: Arc<Shared>,
    query: FindingsNumbersQuery,
) -> Result<FindingsNumbersAnswer, Error> {
    let since = Ts::new(&query.since)?;
    let until = query.until.as_deref().map(Ts::new).transpose()?;
    let registry = posts::registry(&shared).await?.map_err(refused)?;
    registry
        .project(&query.project)
        .map_err(|reason| refused(reason.to_string()))?;
    let change = Change::Numbers {
        project: query.project.clone(),
        since,
        until,
    };
    match run(&shared, change).await? {
        Changed::Numbered { until, numbers } => Ok(numbered(query, &until, &numbers)),
        Changed::Recorded { .. }
        | Changed::Triaged(_)
        | Changed::Listed(_)
        | Changed::Looked { .. }
        | Changed::Planned(_)
        | Changed::Expired(_) => Err(unexpected()),
    }
}

fn numbered(query: FindingsNumbersQuery, until: &Ts, found: &Numbers) -> FindingsNumbersAnswer {
    FindingsNumbersAnswer {
        schema: NUMBERS_SCHEMA.to_owned(),
        project: query.project,
        since: query.since,
        until: until.to_string(),
        tasks_opened: found.opened,
        fix_notes: found.fixing,
        fix_notes_percent: found.fixing_percent,
        fix_notes_per_hundred_notes: found.fixing_per_hundred_notes,
        fix_notes_after_another: found.after_another,
        deepest_chain: found.deepest,
        deepest_chain_task: found.deepest_task.as_ref().map(ToString::to_string),
        notes_recorded: found.recorded,
        notes_user: found.user,
        notes_dropped: found.dropped,
        notes_expired: found.expired,
        notes_taken: found.taken,
        notes_taken_left: found.taken_left,
        notes_taken_left_percent: found.taken_left_percent,
        notes_left_by_their_reviews: found.own_left,
        tasks_merged: found.merged,
        reviews: found.reviews,
        looks: found
            .looks
            .iter()
            .map(|look| FindingsLookNumbers {
                task: look.task.to_string(),
                opened: look.opened.to_string(),
                causes: look.causes,
                tasks_opened: look.tasks,
                notes_left: look.left,
            })
            .collect(),
    }
}

pub async fn beat(shared: Arc<Shared>) {
    if posts::on_lease(&shared, fence::holds_here).await != Holds::Here {
        return;
    }
    match run(&shared, Change::Expire(SystemClock.now())).await {
        Ok(Changed::Expired(lines)) => {
            for line in lines {
                tracing::info!("{line}");
            }
        }
        Ok(
            Changed::Recorded { .. }
            | Changed::Triaged(_)
            | Changed::Listed(_)
            | Changed::Looked { .. }
            | Changed::Planned(_)
            | Changed::Numbered { .. },
        ) => {}
        Err(error) => tracing::warn!("the findings past their 14 days were not expired: {error}"),
    }
}

fn unexpected() -> Error {
    Error::from(TeamdReason::WriterAnswerUnexpected(
        "the writer answered a findings change with another's answer".to_owned(),
    ))
}

async fn run(shared: &Shared, change: Change) -> Result<Changed, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::Findings(change, reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

pub fn changed(
    platform: &dyn Platform,
    writer: &mut Writer,
    change: Change,
    clock: &dyn Clock,
) -> Result<Changed, Error> {
    let at = Ts::new(format!("{:.0}", clock.now()))?;
    let home = writer.home().to_path_buf();
    match change {
        Change::Record(recording) => {
            let body_of = |hash: &_| bodies::read(platform, &home, hash).ok().flatten();
            match findings::record(writer.replay(), &recording, &body_of, &at)? {
                Recorded::Nothing(line) | Recorded::Already(line) => Ok(Changed::Recorded {
                    proposals: Vec::new(),
                    lines: vec![line],
                }),
                Recorded::Record {
                    proposals,
                    bodies,
                    events,
                    lines,
                } => {
                    bodies::append(platform, writer, &bodies, &batch(events), &|| false)?;
                    Ok(Changed::Recorded { proposals, lines })
                }
            }
        }
        Change::Triage {
            finding,
            fate,
            proposal,
            pattern,
        } => {
            let event = findings::triage(
                writer.replay(),
                &finding,
                fate,
                proposal.as_ref(),
                pattern.as_deref(),
                &at,
            )?;
            writer.append_all_unless_gone(platform, &batch(vec![event]), &|| false)?;
            Ok(Changed::Triaged(match (fate, proposal) {
                (FindingFate::Drop, _) | (_, None) => format!("let go finding {finding}"),
                (FindingFate::Patch | FindingFate::Design, Some(proposal)) => format!(
                    "kept finding {finding} as {} in proposal {proposal}",
                    fate.as_str()
                ),
            }))
        }
        Change::List => Ok(Changed::Listed(listed(platform, writer))),
        Change::Look { project, list } => {
            let list = list.then(|| {
                queue::list(
                    writer.replay(),
                    &project,
                    &at,
                    &bodies_read_once(platform, writer),
                )
            });
            let look = Box::new(queue::look(writer.replay(), &project));
            Ok(Changed::Looked { look, list })
        }
        Change::Apply(request) => {
            let answer = planned(platform, writer, &request)?;
            Ok(Changed::Planned(Box::new(answer)))
        }
        Change::Numbers {
            project,
            since,
            until,
        } => {
            let until = until.unwrap_or(at);
            let numbers = numbers::numbers(writer.replay(), &project, &since, &until);
            Ok(Changed::Numbered {
                until,
                numbers: Box::new(numbers),
            })
        }
        Change::Expire(now) => {
            let events = findings::expiries(writer.replay(), now)?;
            if events.is_empty() {
                return Ok(Changed::Expired(Vec::new()));
            }
            let lines = events.iter().filter_map(expired).collect();
            writer.append_all_unless_gone(platform, &batch(events), &|| false)?;
            Ok(Changed::Expired(lines))
        }
    }
}

fn batch(events: Vec<NewEvent>) -> Batch {
    Batch {
        writer: WRITER.to_owned(),
        events,
        wait: Some(APPEND_WAIT),
        key: None,
    }
}

fn expired(event: &NewEvent) -> Option<String> {
    if let EventKind::ProposalDropped(dropped) = event.kind() {
        return Some(format!(
            "proposal {} was dropped: {}",
            dropped.proposal, dropped.reason
        ));
    }
    if let EventKind::FindingExpired(expired) = event.kind() {
        return Some(format!(
            "finding {} expired: no triage reached it in {} days",
            expired.finding,
            findings::KEPT_PENDING_DAYS
        ));
    }
    None
}

fn body_text(platform: &dyn Platform, writer: &Writer, hash: &BodyHash) -> Option<String> {
    bodies::read(platform, writer.home(), hash)
        .ok()
        .flatten()
        .map(|body| String::from_utf8_lossy(&body).into_owned())
}

fn bodies_read_once(
    platform: &dyn Platform,
    writer: &Writer,
) -> impl Fn(&BodyHash) -> Option<String> {
    let texts: RefCell<HashMap<BodyHash, Option<String>>> = RefCell::default();
    move |hash| {
        texts
            .borrow_mut()
            .entry(hash.clone())
            .or_insert_with(|| body_text(platform, writer, hash))
            .clone()
    }
}

fn listed(platform: &dyn Platform, writer: &Writer) -> Vec<FindingListed> {
    let replay = writer.replay();
    let proposals = replay.queue.proposals();
    let mut texts: HashMap<BodyHash, Option<String>> = HashMap::new();
    replay
        .findings
        .listed()
        .into_iter()
        .map(|found| {
            let noted = proposals
                .get(&found.recorded_in)
                .and_then(|proposal| {
                    texts
                        .entry(proposal.body.clone())
                        .or_insert_with(|| body_text(platform, writer, &proposal.body))
                        .as_deref()
                })
                .and_then(|body| findings::noted(body, &found.review, found.number));
            let kept_in = found.proposal.as_ref().unwrap_or(&found.recorded_in);
            FindingListed {
                finding: found.finding.to_string(),
                task: found.task.to_string(),
                review: found.review.to_string(),
                number: found.number,
                state: found.state.name().to_owned(),
                note: found.note.as_str().to_owned(),
                design: found.design,
                user: found.user,
                recorded_in: found.recorded_in.to_string(),
                proposal: found.proposal.as_ref().map(ToString::to_string),
                proposal_state: proposals
                    .state(kept_in)
                    .map(|state| state.name().to_owned()),
                project: replay.queue.project(kept_in).map(str::to_owned),
                fate: found.fate.map(|fate| fate.as_str().to_owned()),
                ended: found.ended.as_ref().map(ToString::to_string),
                pattern: found.pattern.clone(),
                head: noted.as_ref().and_then(|noted| noted.head.clone()),
                text: noted.map(|noted| noted.text),
            }
        })
        .collect()
}
