use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use serde_json::Value;
use team_api::wire::{
    FindingListed, FindingsFate, FindingsListAnswer, FindingsRecordAnswer, FindingsRecordRequest,
    FindingsTriageAnswer, FindingsTriageRequest,
};
use team_clock::{Clock, SystemClock, Timestamp};
use team_core::bodies;
use team_core::fence::{self, Holds};
use team_core::findings::{self, Recorded, Recording, Shown};
use team_core::writer::{Batch, Writer};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::event::FindingFate;
use team_model::ids::{BodyHash, FindingId, ProposalId, TaskId, Ts};
use team_model::lease::FINDINGS;
use team_platform::Platform;
use tokio::sync::oneshot;

use crate::api::{Job, Shared};
use crate::posts::{self, APPEND_WAIT, WRITER, lease_refusal};

const PROJECT: &str = "bin/team-project";
const REGISTRY_LIMIT: Duration = Duration::from_secs(30);
const TASK_DIR: &str = ".scratch/task";

#[derive(Debug)]
pub enum Change {
    Record(Box<Recording>),
    Triage {
        finding: FindingId,
        fate: FindingFate,
        proposal: Option<ProposalId>,
    },
    List,
    Expire(Timestamp),
}

#[derive(Debug)]
pub enum Changed {
    Recorded {
        proposal: Option<ProposalId>,
        lines: Vec<String>,
    },
    Triaged(String),
    Listed(Vec<FindingListed>),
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
    let shown = format!("{PROJECT} {}", request.project);
    let said = posts::bounded(
        &shared,
        PROJECT,
        vec![request.project.clone().into()],
        (shown, REGISTRY_LIMIT),
    )
    .await?
    .map_err(refused)?;
    let project: Value = serde_json::from_str(&said).map_err(|error| {
        refused(format!(
            "{PROJECT} {} printed no project: {error}",
            request.project
        ))
    })?;
    let recording = Recording {
        task,
        project: request.project,
        review,
        file: Shown {
            path: request.file,
            text: request.text,
            home: request.home,
        },
        task_dir: project["task_dir"]
            .as_str()
            .unwrap_or(TASK_DIR)
            .trim_end_matches('/')
            .to_owned(),
        design_watch: project["design_watch"].as_bool() == Some(true),
    };
    match run(&shared, Change::Record(Box::new(recording))).await? {
        Changed::Recorded { proposal, lines } => Ok(FindingsRecordAnswer {
            proposal: proposal.map(|proposal| proposal.to_string()),
            lines,
        }),
        Changed::Triaged(_) | Changed::Listed(_) | Changed::Expired(_) => Err(unexpected()),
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
    };
    match run(&shared, change).await? {
        Changed::Triaged(line) => Ok(FindingsTriageAnswer { line }),
        Changed::Recorded { .. } | Changed::Listed(_) | Changed::Expired(_) => Err(unexpected()),
    }
}

pub async fn list(shared: Arc<Shared>) -> Result<FindingsListAnswer, Error> {
    match run(&shared, Change::List).await? {
        Changed::Listed(findings) => Ok(FindingsListAnswer { findings }),
        Changed::Recorded { .. } | Changed::Triaged(_) | Changed::Expired(_) => Err(unexpected()),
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
        Ok(Changed::Recorded { .. } | Changed::Triaged(_) | Changed::Listed(_)) => {}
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
                    proposal: None,
                    lines: vec![line],
                }),
                Recorded::Record {
                    proposal,
                    body,
                    events,
                    lines,
                } => {
                    bodies::append(platform, writer, &body, &batch(&events), &|| false)?;
                    Ok(Changed::Recorded {
                        proposal: Some(proposal),
                        lines,
                    })
                }
            }
        }
        Change::Triage {
            finding,
            fate,
            proposal,
        } => {
            let event = findings::triage(writer.replay(), &finding, fate, proposal.as_ref(), &at)?;
            writer.append_all_unless_gone(platform, &batch(&[event]), &|| false)?;
            Ok(Changed::Triaged(match (fate, proposal) {
                (FindingFate::Drop, _) | (_, None) => format!("let go finding {finding}"),
                (FindingFate::Patch | FindingFate::Design, Some(proposal)) => format!(
                    "kept finding {finding} as {} in proposal {proposal}",
                    fate.as_str()
                ),
            }))
        }
        Change::List => Ok(Changed::Listed(listed(platform, writer))),
        Change::Expire(now) => {
            let events = findings::expiries(writer.replay(), now)?;
            if events.is_empty() {
                return Ok(Changed::Expired(Vec::new()));
            }
            writer.append_all_unless_gone(platform, &batch(&events), &|| false)?;
            Ok(Changed::Expired(events.iter().map(expired).collect()))
        }
    }
}

fn batch(events: &[Value]) -> Batch {
    Batch {
        writer: WRITER.to_owned(),
        events: events.iter().map(Value::to_string).collect(),
        wait: Some(APPEND_WAIT),
        key: None,
    }
}

fn expired(event: &Value) -> String {
    let text = |key: &str| event[key].as_str().unwrap_or_default().to_owned();
    if text("event") == "proposal-dropped" {
        format!(
            "proposal {} was dropped: {}",
            text("proposal"),
            text("reason")
        )
    } else {
        format!(
            "finding {} expired: no triage reached it in {} days",
            text("finding"),
            findings::KEPT_PENDING_DAYS
        )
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
                        .or_insert_with(|| {
                            bodies::read(platform, writer.home(), &proposal.body)
                                .ok()
                                .flatten()
                                .map(|body| String::from_utf8_lossy(&body).into_owned())
                        })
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
                recorded_in: found.recorded_in.to_string(),
                proposal: found.proposal.as_ref().map(ToString::to_string),
                proposal_state: proposals
                    .state(kept_in)
                    .map(|state| state.name().to_owned()),
                project: replay.queue.project(kept_in).map(str::to_owned),
                fate: found.fate.map(|fate| fate.as_str().to_owned()),
                ended: found.ended.as_ref().map(ToString::to_string),
                head: noted.as_ref().and_then(|noted| noted.head.clone()),
                text: noted.map(|noted| noted.text),
            }
        })
        .collect()
}
