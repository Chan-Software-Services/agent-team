use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde_json::{Map, Value, json};
use team_api::wire::{
    ConsultCheckAnswer, ConsultCheckRequest, ConsultListAnswer, ConsultListQuery, ConsultListed,
    ConsultRecordAnswer, ConsultRecordRequest,
};
use team_clock::Clock;
use team_core::bodies;
use team_core::consults::Line;
use team_core::replay::Replay;
use team_core::writer::{Batch, Writer};
use team_model::consult::{
    self, Checked, Citation, Consulted, Judgement, Mode, Packet, PlanFile, Purpose, Record,
    RecordFields, Request, Subject, is_plan_ask, ref_of, resolve_ref,
};
use team_model::decider::Side;
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::event::{ConsultMargin, ConsultRoute, ConsultStronger};
use team_model::ids::{BodyHash, TaskId, Ts};
use team_model::lease::POSTS;
use team_model::lifecycle::Status;
use team_platform::Platform;
use tokio::sync::oneshot;

use crate::api::{Job, Shared};
use crate::ask_consults;
use crate::asks;
use crate::posts::{self, APPEND_WAIT, WRITER};

const SESSION_LEN: usize = 8;
const SUMMARY_LEN: usize = 80;
const UNKNOWN_MODE: &str = "unknown";
const GONE: &str = "the record file is missing or changed";

#[derive(Debug)]
pub enum Change {
    Record(Box<ConsultRecordRequest>),
    List(ConsultListQuery),
    Evidence,
    Check(Box<ConsultCheckRequest>, Vec<PlanFile>),
}

#[derive(Debug, Clone, Default)]
pub struct Evidence {
    pub consulted: Vec<Consulted>,
    pub cited: Vec<Citation>,
}

#[derive(Debug)]
pub struct Listing {
    home: PathBuf,
    lines: Vec<Line>,
    shown: bool,
    task: Option<TaskId>,
}

impl Listing {
    pub fn read(&self, platform: &dyn Platform) -> ConsultListAnswer {
        ConsultListAnswer {
            consults: self
                .lines
                .iter()
                .filter(|line| about(platform, &self.home, line, self.task.as_ref()))
                .map(|line| entry(platform, &self.home, line, self.shown))
                .collect(),
        }
    }
}

#[derive(Debug)]
pub enum Changed {
    Recorded(ConsultRecordAnswer),
    Listed(Listing),
    Evidence(Evidence),
    Checked(ConsultCheckAnswer),
}

fn refused(why: String) -> Error {
    Error::from(ItemReason::ConsultsRefused(why))
}

pub async fn record(
    shared: Arc<Shared>,
    request: ConsultRecordRequest,
) -> Result<ConsultRecordAnswer, Error> {
    match run(&shared, Change::Record(Box::new(request))).await? {
        Changed::Recorded(answer) => Ok(answer),
        Changed::Listed(_) | Changed::Evidence(_) | Changed::Checked(_) => Err(unexpected()),
    }
}

pub async fn evidence(shared: &Shared) -> Result<Evidence, Error> {
    match run(shared, Change::Evidence).await? {
        Changed::Evidence(evidence) => Ok(evidence),
        Changed::Recorded(_) | Changed::Listed(_) | Changed::Checked(_) => Err(unexpected()),
    }
}

pub async fn list(
    shared: Arc<Shared>,
    query: ConsultListQuery,
) -> Result<ConsultListAnswer, Error> {
    match run(&shared, Change::List(query)).await? {
        Changed::Listed(listing) => {
            let platform = Arc::clone(&shared.platform);
            tokio::task::spawn_blocking(move || listing.read(platform.as_ref()))
                .await
                .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))
        }
        Changed::Recorded(_) | Changed::Evidence(_) | Changed::Checked(_) => Err(unexpected()),
    }
}

pub async fn check(
    shared: Arc<Shared>,
    request: ConsultCheckRequest,
) -> Result<ConsultCheckAnswer, Error> {
    posts::lease_refusal(&shared, POSTS).await?;
    let plan = plan_of(&shared, &request).await?;
    match run(&shared, Change::Check(Box::new(request), plan)).await? {
        Changed::Checked(answer) => Ok(answer),
        Changed::Recorded(_) | Changed::Listed(_) | Changed::Evidence(_) => Err(unexpected()),
    }
}

async fn plan_of(
    shared: &Arc<Shared>,
    request: &ConsultCheckRequest,
) -> Result<Vec<PlanFile>, Error> {
    if request.purpose != "ask" || !is_plan_ask(&request.of) {
        return Ok(Vec::new());
    }
    let Some(task) = request.task.as_deref() else {
        return Ok(Vec::new());
    };
    let task = TaskId::new(task).map_err(|error| refused(error.to_string()))?;
    let events = asks::events_of(shared, &task).await?;
    ask_consults::plan_files(shared, &task, &events).await
}

fn unexpected() -> Error {
    Error::from(TeamdReason::WriterAnswerUnexpected(
        "the writer answered a consults change with another's answer".to_owned(),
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
        .send(Job::Consults(change, reply))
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
    match change {
        Change::Record(request) => {
            let at = Ts::new(format!("{:.0}", clock.now()))?;
            taken(platform, writer, *request, &at).map(Changed::Recorded)
        }
        Change::List(query) => listed(writer, &query).map(Changed::Listed),
        Change::Evidence => Ok(Changed::Evidence(evidence_of(writer))),
        Change::Check(request, plan) => {
            let at = format!("{:.0}", clock.now());
            checked(platform, writer, &request, &plan, &at).map(Changed::Checked)
        }
    }
}

fn checked(
    platform: &dyn Platform,
    writer: &mut Writer,
    request: &ConsultCheckRequest,
    plan: &[PlanFile],
    at: &str,
) -> Result<ConsultCheckAnswer, Error> {
    let purpose = match request.purpose.as_str() {
        "ask" => Purpose::Ask {
            id: request.of.clone(),
        },
        "handoff" => Purpose::Handoff {
            kind: request.of.clone(),
        },
        other => {
            return Err(refused(format!(
                "a consult check is for an ask or a handoff, not {other}"
            )));
        }
    };
    let task = request
        .task
        .as_deref()
        .map(TaskId::new)
        .transpose()
        .map_err(|error| refused(error.to_string()))?;
    let evidence = evidence_of(writer);
    let home = writer.home().to_path_buf();
    let judged = consult::check(
        &Request {
            purpose: &purpose,
            task: task.as_ref(),
            text: &request.text,
            report: request.report.as_deref(),
            consulted: &evidence.consulted,
            cited: &evidence.cited,
            plan,
        },
        &|line| {
            let path = consult::record_path(line.task.as_ref(), &line.record);
            platform.read(&home.join(path)).ok().flatten()
        },
    );
    let Checked { text, cited, .. } = judged.map_err(|problems| {
        refused(format!(
            "the consult lines are refused:\n- {}",
            problems.join("\n- ")
        ))
    })?;
    let events = ask_consults::lines(&cited, at);
    if !events.is_empty() {
        let batch = Batch {
            writer: WRITER.to_owned(),
            events: events.iter().map(Value::to_string).collect(),
            wait: Some(APPEND_WAIT),
            key: None,
        };
        writer.append_all_unless_gone(platform, &batch, &|| false)?;
    }
    Ok(ConsultCheckAnswer { text })
}

fn evidence_of(writer: &Writer) -> Evidence {
    let consults = &writer.replay().consults;
    Evidence {
        consulted: consults
            .lines()
            .iter()
            .filter(|line| line.recorded)
            .filter_map(|line| {
                Some(Consulted {
                    record: line.record.clone()?,
                    task: Some(line.task.clone()).filter(|task| !task.is_team()),
                    at: line.ts.clone(),
                })
            })
            .collect(),
        cited: consults
            .cited()
            .iter()
            .map(|cited| Citation {
                record: cited.record.clone(),
                recommends: cited.recommends.clone(),
                at: cited.ts.clone(),
            })
            .collect(),
    }
}

fn is_open(replay: &Replay, task: &TaskId) -> bool {
    replay
        .lifecycles
        .get(task.as_str())
        .is_some_and(|state| state.status == Status::Open)
}

fn store_of(task: &TaskId) -> String {
    consult::store_dir(Some(task).filter(|task| !task.is_team()))
}

fn mode_of(request: &ConsultRecordRequest) -> &'static str {
    request
        .packet
        .as_deref()
        .and_then(|text| Packet::parse(text).ok())
        .map_or(UNKNOWN_MODE, |packet| packet.mode().as_str())
}

fn agent_of(request: &ConsultRecordRequest) -> &'static str {
    let mode = request
        .packet
        .as_deref()
        .and_then(|text| Packet::parse(text).ok())
        .map(|packet| packet.mode());
    match mode {
        Some(Mode::Classify) => "classifier",
        Some(Mode::Choose | Mode::Audit) | None => "consultant",
    }
}

fn judged(request: &ConsultRecordRequest, fields: RecordFields) -> Result<Record, String> {
    let agent = agent_of(request);
    let (Some(tools), Some(prompts)) = (request.tools, request.prompts) else {
        return Err(format!("no transcript of the {agent}"));
    };
    if tools > 0 {
        return Err(format!("the {agent} used {tools} tools"));
    }
    if prompts > 1 {
        return Err(format!(
            "a consult is one packet and one verdict: a continued {agent} is not recorded"
        ));
    }
    let packet = request
        .packet
        .as_deref()
        .ok_or_else(|| "not a consult packet: there is none".to_owned())?;
    let verdict = request.verdict.as_deref().unwrap_or_default();
    Record::new(fields, packet, verdict).map_err(|refusal| refusal.to_string())
}

fn line(
    at: &Ts,
    task: &TaskId,
    request: &ConsultRecordRequest,
    session: &str,
    mode: &str,
    outcome: &str,
) -> Map<String, Value> {
    let mut line = Map::new();
    line.insert("ts".to_owned(), json!(at));
    line.insert("task".to_owned(), json!(task));
    line.insert("event".to_owned(), json!("consulted"));
    line.insert("outcome".to_owned(), json!(outcome));
    line.insert("mode".to_owned(), json!(mode));
    line.insert("session".to_owned(), json!(session));
    for (key, value) in [
        ("role", &request.role),
        ("model", &request.model),
        ("agent", &request.agent),
    ] {
        if let Some(value) = value {
            line.insert(key.to_owned(), json!(value));
        }
    }
    line
}

fn batch(event: Map<String, Value>) -> Batch {
    Batch {
        writer: WRITER.to_owned(),
        events: vec![Value::Object(event).to_string()],
        wait: Some(APPEND_WAIT),
        key: None,
    }
}

fn taken(
    platform: &dyn Platform,
    writer: &mut Writer,
    request: ConsultRecordRequest,
    at: &Ts,
) -> Result<ConsultRecordAnswer, Error> {
    let session: String = request.session.chars().take(SESSION_LEN).collect();
    let task = request
        .task
        .as_deref()
        .and_then(|text| TaskId::new(text).ok())
        .filter(|task| !task.is_team());
    let open = task.clone().filter(|task| is_open(writer.replay(), task));
    let ledger_task = open.clone().unwrap_or_else(TaskId::team);
    let fields = RecordFields {
        task,
        session: session.clone(),
        role: request.role.clone(),
        model: request.model.clone(),
        recorded: at.clone(),
    };
    let record = match judged(&request, fields) {
        Ok(record) => record,
        Err(why) => {
            let mut event = line(
                at,
                &ledger_task,
                &request,
                &session,
                mode_of(&request),
                "refused",
            );
            event.insert("why".to_owned(), json!(why));
            writer.append_all_unless_gone(platform, &batch(event), &|| false)?;
            return Ok(ConsultRecordAnswer {
                outcome: "refused".to_owned(),
                reference: None,
                why: Some(why),
                task: ledger_task.to_string(),
            });
        }
    };
    let hash = record.hash();
    let mut event = line(
        at,
        &ledger_task,
        &request,
        &session,
        record.packet.mode().as_str(),
        "recorded",
    );
    event.insert("record".to_owned(), json!(hash));
    match record.verdict.judgement() {
        Judgement::Choose { ranking, margin } => {
            event.insert(
                "first".to_owned(),
                json!(ranking.first().map(char::to_string)),
            );
            event.insert("margin".to_owned(), json!(ConsultMargin::from(*margin)));
        }
        Judgement::Audit { stronger } => {
            event.insert(
                "stronger".to_owned(),
                json!(ConsultStronger::from(*stronger)),
            );
        }
        Judgement::Classify(read) => {
            let route = match read.as_ref().map(|read| read.side) {
                Some(Side::Judge) => ConsultRoute::Judge,
                Some(Side::Daniel) | None => ConsultRoute::Daniel,
            };
            event.insert("route".to_owned(), json!(route));
        }
        Judgement::Unreadable => {}
    }
    if let Some(version) = record.verdict.version() {
        event.insert("version".to_owned(), json!(version));
    }
    bodies::append_in(
        platform,
        writer,
        &store_of(&ledger_task),
        &[record.render().as_bytes()],
        &batch(event),
        &|| false,
    )?;
    Ok(ConsultRecordAnswer {
        outcome: "recorded".to_owned(),
        reference: Some(ref_of(&hash)),
        why: None,
        task: ledger_task.to_string(),
    })
}

fn summary_of(text: &str) -> String {
    text.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(SUMMARY_LEN)
        .collect()
}

fn read_record(platform: &dyn Platform, home: &Path, line: &Line) -> Option<(Record, String)> {
    let hash = line.record.as_ref()?;
    let bytes = bodies::read_in(platform, home, &store_of(&line.task), hash).ok()??;
    let text = String::from_utf8(bytes).ok()?;
    let record = Record::parse(&text).ok()?;
    Some((record, text))
}

fn question_of(record: &Record) -> &str {
    match record.packet.subject() {
        Subject::Choose { question, .. } => question,
        Subject::Audit { claim, .. } => claim,
        Subject::Classify { question, .. } => question,
    }
}

fn about(platform: &dyn Platform, home: &Path, line: &Line, task: Option<&TaskId>) -> bool {
    let Some(task) = task else {
        return true;
    };
    if &line.task == task {
        return true;
    }
    line.task.is_team()
        && read_record(platform, home, line)
            .is_some_and(|(record, _)| record.fields.task.as_ref() == Some(task))
}

fn entry(platform: &dyn Platform, home: &Path, line: &Line, shown: bool) -> ConsultListed {
    let read = read_record(platform, home, line);
    let summary = match (&line.why, &read) {
        (Some(why), _) => why.clone(),
        (None, Some((record, _))) => summary_of(question_of(record)),
        (None, None) => GONE.to_owned(),
    };
    ConsultListed {
        reference: line.record.as_ref().map(ref_of),
        record: line.record.as_ref().map(ToString::to_string),
        task: line.task.to_string(),
        recorded: line.ts.to_string(),
        mode: line.mode.clone(),
        outcome: if line.recorded { "recorded" } else { "refused" }.to_owned(),
        session: line.session.clone(),
        role: line.role.clone(),
        model: line.model.clone(),
        first: line.first.clone(),
        margin: line.margin.clone(),
        stronger: line.stronger.clone(),
        route: line.route.clone(),
        summary,
        text: if shown {
            read.map(|(_, text)| text)
        } else {
            None
        },
    }
}

fn listed(writer: &Writer, query: &ConsultListQuery) -> Result<Listing, Error> {
    let home = writer.home().to_path_buf();
    let lines = writer.replay().consults.lines();
    if let Some(reference) = &query.reference {
        let hashes: Vec<BodyHash> = lines
            .iter()
            .filter_map(|line| line.record.clone())
            .collect();
        let found = resolve_ref(reference, &hashes)
            .map_err(|refusal| refused(refusal.to_string()))?
            .ok_or_else(|| refused(format!("no consult has ref {reference}")))?;
        let newest = lines
            .iter()
            .rev()
            .find(|line| line.record.as_ref() == Some(found))
            .ok_or_else(|| refused(format!("no consult has ref {reference}")))?;
        return Ok(Listing {
            home,
            lines: vec![newest.clone()],
            shown: true,
            task: None,
        });
    }
    let task = query
        .task
        .as_deref()
        .map(TaskId::new)
        .transpose()
        .map_err(|error| refused(error.to_string()))?;
    let session: Option<String> = query
        .session
        .as_deref()
        .map(|session| session.chars().take(SESSION_LEN).collect());
    Ok(Listing {
        home,
        lines: lines
            .iter()
            .rev()
            .filter(|line| {
                session
                    .as_deref()
                    .is_none_or(|session| line.session == session)
            })
            .cloned()
            .collect(),
        shown: false,
        task,
    })
}
