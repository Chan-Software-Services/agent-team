use std::future::{self, Future};
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::Arc;
use std::time::Duration;

use team_api::staging;
use team_api::wire::{ScheduleStatus, socket_path};
use team_core::held::Held;
use team_core::ledger;
use team_core::replay::Machine;
use team_core::sessions::Poll;
use team_core::writer::{self, Writer};
use team_model::error::{Error, TeamdReason};
use tokio::sync::{Notify, mpsc, watch};
use tokio::task::{AbortHandle, JoinHandle, JoinSet};
use tokio::time::Instant;
use tokio::time::error::Elapsed;

use super::writing::{self, Standing};
use crate::acting::{Acting, STOP};
use crate::api::{
    self, Activity, HarnessFactory, Identity, Job, Observe, Publisher, Shared, SharedClock,
    SharedPlatform, Snapshot, VcsFactory,
};
use crate::doors::Doors;
use crate::inbox::Keeper;
use crate::lease::{LeaseService, PortsFactory};
use crate::notices::{self, Interrupted};
use crate::staged;
use crate::words::{Recheck, Rechecks};
use crate::{
    findings, memory, preferences, queue, queue_verbs, reports, uptime, watch as lease_watch,
};

const QUEUED_APPENDS: usize = 64;
const ACCEPT_RETRY: Duration = Duration::from_millis(100);

pub struct Parts {
    pub platform: SharedPlatform,
    pub home: PathBuf,
    pub code: PathBuf,
    pub identity: Identity,
    pub lease: PortsFactory,
    pub vcs: VcsFactory,
    pub harness: HarnessFactory,
    pub observe: Observe,
    pub keep_alive: Duration,
    pub door_grace: Duration,
    pub settle_wait: Duration,
    pub wait_cap: Option<Duration>,
    pub notice_poll: Duration,
    pub lease_watch: bool,
    pub inbox: bool,
    pub merge_list: crate::merge_list::Spacing,
    pub clock: SharedClock,
}

#[cfg(feature = "fake")]
impl Parts {
    #[must_use]
    pub fn detached(
        self,
        jobs: mpsc::Sender<Job>,
        snapshot: watch::Receiver<Arc<Snapshot>>,
        rechecks: Rechecks,
    ) -> Shared {
        let staging = self.home.join("staged");
        let doors = Doors::with_limits(self.door_grace, self.wait_cap);
        let held = Arc::new(Held::new(ledger::ledger_path(&self.home)));
        assemble(
            self,
            Channels {
                held,
                staging,
                jobs,
                snapshot,
                schedule: watch::channel(ScheduleStatus {
                    last_run: None,
                    last_exit: None,
                })
                .1,
                beating: watch::channel(None).1,
                doors,
                rechecks,
            },
        )
    }
}

struct Channels {
    held: Arc<Held>,
    staging: PathBuf,
    jobs: mpsc::Sender<Job>,
    snapshot: watch::Receiver<Arc<Snapshot>>,
    schedule: watch::Receiver<ScheduleStatus>,
    beating: watch::Receiver<Option<u32>>,
    doors: Doors,
    rechecks: Rechecks,
}

fn assemble(parts: Parts, channels: Channels) -> Shared {
    let acting = Acting::new(parts.identity.team_home.clone());
    Shared {
        staging: channels.staging,
        inbox: Keeper::new(&parts.code),
        platform: parts.platform,
        held: channels.held,
        identity: parts.identity,
        lease: LeaseService::new(parts.lease, parts.home, parts.code.clone()),
        jobs: channels.jobs,
        snapshot: channels.snapshot,
        schedule: channels.schedule,
        beating: channels.beating,
        activity: Activity::new(Instant::now()),
        observe: parts.observe,
        poll: Arc::new(tokio::sync::Mutex::new(Poll::new())),
        code: parts.code,
        intake: reports::Intake::default(),
        vcs: parts.vcs,
        harness: parts.harness,
        doors: channels.doors,
        keep_alive: parts.keep_alive,
        settle_wait: parts.settle_wait,
        rechecks: channels.rechecks,
        interrupted: Interrupted::default(),
        acting,
        openings: tokio::sync::Mutex::default(),
        clock: parts.clock,
    }
}

pub enum Flow {
    Go,
    Stop,
    Drain(String),
}

pub struct Running<'engine> {
    pub shared: &'engine Arc<Shared>,
    pub draining: bool,
    queue_beat: &'engine Notify,
    beats: &'engine watch::Sender<Option<u32>>,
    scheduled: &'engine watch::Sender<ScheduleStatus>,
}

impl Running<'_> {
    pub fn beat(&self) {
        let shared = self.shared;
        shared.rechecks.want(Recheck::Deferred);
        shared.inbox.beat();
        self.queue_beat.notify_one();
        tokio::spawn(notices::beat(Arc::clone(shared)));
        tokio::spawn(uptime::beat(Arc::clone(shared)));
        tokio::spawn(crate::day_roll::beat(Arc::clone(shared)));
        tokio::spawn(findings::beat(Arc::clone(shared)));
        tokio::spawn(queue_verbs::beat(Arc::clone(shared)));
        tokio::spawn(prove_held(Arc::clone(shared)));
    }

    pub fn publish(&self, beating: Option<u32>, status: ScheduleStatus) {
        self.beats.send_replace(beating);
        self.scheduled.send_replace(status);
    }
}

async fn prove_held(shared: Arc<Shared>) {
    match shared.read_held(Held::forget_if_rewritten).await {
        Ok(false) => {}
        Ok(true) => tracing::warn!(
            "the ledger was rewritten outside teamd: its next reading takes the whole file"
        ),
        Err(error) => {
            tracing::warn!("the held ledger could not be compared with its file: {error}")
        }
    }
}

pub trait Outside {
    fn listening(&mut self) {}

    fn standing(&self) -> (ScheduleStatus, Option<u32>);

    fn ready(&mut self, _shared: &Arc<Shared>) {}

    fn stopping(&mut self) {}

    #[cfg(feature = "fake")]
    fn rechecks(
        &mut self,
        wanted: mpsc::UnboundedReceiver<Recheck>,
    ) -> Option<mpsc::UnboundedReceiver<Recheck>> {
        Some(wanted)
    }

    fn next(&mut self, running: &Running<'_>) -> impl Future<Output = Flow>;
}

pub async fn serve_on<O: Outside>(parts: Parts, mut outside: O) -> Result<(), Error> {
    let platform = Arc::clone(&parts.platform);
    let home = parts.home.clone();
    if let Some(cut) = ledger::cut_torn(platform.as_ref(), &home)? {
        tracing::warn!(
            "the ledger's last line was torn at byte {}: cut its {} bytes, kept in {}; {} whole lines stand",
            cut.at,
            cut.bytes,
            cut.kept.display(),
            cut.lines
        );
    }
    let mut writer = Writer::open(
        platform.as_ref(),
        &home,
        ledger::lifecycle_from_environment(),
    )?;
    log_replay(&writer);
    let vcs = Arc::clone(&parts.vcs);
    let reconciled = match writer::holding(platform.as_ref()) {
        Ok(()) => Some(writing::reconcile(&platform, &vcs, &mut writer)),
        Err(refusal) => {
            tracing::info!("the reconciler waits for the lease: {refusal}");
            None
        }
    };
    let doors = Doors::with_limits(parts.door_grace, parts.wait_cap);
    log_tokens(&doors, &platform, "at its start");
    let socket = socket_path(&platform.runtime_dir(), &home)?;
    let listener = platform.listen(&socket)?.into_tokio()?;
    outside.listening();
    let staging = staging::directory(&platform.runtime_dir(), &home)?;
    staged::prepare(&staging)?;
    let (jobs, queued) = mpsc::channel(QUEUED_APPENDS);
    let (mut published, snapshot) = Publisher::new(&writer);
    let held = writer.held();
    let writes = Arc::clone(&platform);
    let settled = reconciled.is_some();
    let Standing {
        resend,
        interrupted,
    } = reconciled.unwrap_or_default();
    let notices = crate::schedule::Notices::new(resend);
    let (interrupts, mut late_interrupted) = mpsc::unbounded_channel();
    let cap = parts.wait_cap;
    let notice_poll = parts.notice_poll;
    let writing = tokio::task::spawn_blocking(move || {
        writing::write(
            &writes,
            &vcs,
            writer,
            settled,
            queued,
            &mut published,
            &writing::Sinks {
                interrupts: &interrupts,
                cap,
            },
        );
    });
    let (status, beat) = outside.standing();
    let (scheduled, schedule) = watch::channel(status);
    let (beats, beating) = watch::channel(beat);
    let lease_on = parts.lease_watch;
    let inbox_on = parts.inbox;
    let merge_spacing = parts.merge_list;
    let (rechecks, wanted) = Rechecks::channel();
    let shared = Arc::new(assemble(
        parts,
        Channels {
            held,
            staging,
            jobs: jobs.clone(),
            snapshot,
            schedule,
            beating,
            doors,
            rechecks,
        },
    ));
    let (stop, stopping) = watch::channel(false);
    let notifying = tokio::spawn(reports::send_notices(
        Arc::clone(&shared),
        notices,
        stopping.clone(),
        notice_poll,
    ));
    let watching = lease_on.then(|| {
        tokio::spawn(lease_watch::run(
            shared.lease.clone(),
            lease_watch::INTERVAL,
            stopping.clone(),
        ))
    });
    let keeping =
        inbox_on.then(|| tokio::spawn(crate::inbox::keep(Arc::clone(&shared), stopping.clone())));
    let merging = inbox_on.then(|| {
        tokio::spawn(crate::merge_list::keep(
            Arc::clone(&shared),
            merge_spacing,
            stopping.clone(),
        ))
    });
    let queue_beat = Arc::new(Notify::new());
    let queueing = tokio::spawn(queue::keep(
        Arc::clone(&shared),
        Arc::clone(&queue_beat),
        stopping.clone(),
    ));
    let filing = tokio::spawn(memory::finish(Arc::clone(&shared)));
    let recording = tokio::spawn(preferences::finish(Arc::clone(&shared)));
    #[cfg(feature = "fake")]
    let wanted = outside.rechecks(wanted);
    #[cfg(not(feature = "fake"))]
    let wanted = Some(wanted);
    let rechecking = wanted.map(|wanted| {
        tokio::spawn(crate::words::rechecking(
            Arc::clone(&shared),
            wanted,
            stopping.clone(),
        ))
    });
    shared.rechecks.want(Recheck::All);
    let owning = tokio::spawn(notices::move_and_own(
        Arc::clone(&shared),
        interrupted,
        notices::hold(),
    ));
    let mut connections = JoinSet::new();
    let mut draining: Option<Draining> = None;
    tracing::info!("serving {} on {}", home.display(), socket.display());
    outside.ready(&shared);
    loop {
        let running = Running {
            shared: &shared,
            draining: draining.is_some(),
            queue_beat: &queue_beat,
            beats: &beats,
            scheduled: &scheduled,
        };
        tokio::select! {
            accepted = listener.accept() => match accepted {
                Ok((stream, _)) => {
                    connections.spawn(api::connection(Arc::clone(&shared), stream, stopping.clone()));
                }
                Err(error) => {
                    tracing::warn!("teamd could not accept a connection: {error}");
                    tokio::time::sleep(ACCEPT_RETRY).await;
                }
            },
            Some(_) = connections.join_next(), if !connections.is_empty() => {}
            Some(interrupted) = late_interrupted.recv() => {
                tokio::spawn(notices::own(Arc::clone(&shared), interrupted));
            }
            drained = until_drained(&mut draining), if draining.is_some() => {
                if drained.is_err() {
                    tracing::warn!(
                        "{} effects begun were not settled within {} seconds of the stop: teamd stops, and its next start settles them",
                        shared.acting.held(),
                        STOP.drain.as_secs()
                    );
                    shared.acting.cut();
                }
                break;
            }
            flow = outside.next(&running) => match flow {
                Flow::Go => {}
                Flow::Stop => {
                    outside.stopping();
                    break;
                }
                Flow::Drain(why) => {
                    if stop_asked(&why, &shared.acting, &mut outside, &mut draining) {
                        break;
                    }
                }
            }
        }
    }
    drop(listener);
    remove_socket(shared.platform.as_ref(), &socket);
    stop.send_replace(true);
    let mut loops = Vec::new();
    loops.extend(rechecking.map(|rechecking| ("the re-check of Daniel's words", rechecking)));
    loops.extend(keeping.map(|keeping| ("the inbox's keeping", keeping)));
    loops.extend(merging.map(|merging| ("the merge list's keeping", merging)));
    loops.push(("the queue's keeping", queueing));
    loops.push(("the filing of staged memories", filing));
    loops.push(("the writing of the preferences record", recording));
    loops.push(("the notices to the coordinator", notifying));
    if !owning.is_finished() {
        owning.abort();
    }
    end_loops(loops).await;
    let written = end_writer(&jobs, writing).await;
    if let Some(watching) = watching {
        let watch_stop = watching.abort_handle();
        if tokio::time::timeout(STOP.lease_watch, watching)
            .await
            .is_err()
        {
            watch_stop.abort();
            tracing::warn!(
                "the lease watch was still reading {} seconds after teamd stopped serving",
                STOP.lease_watch.as_secs()
            );
        }
    }
    let drained = tokio::time::timeout(STOP.connections, async {
        while connections.join_next().await.is_some() {}
    })
    .await;
    if drained.is_err() {
        tracing::warn!(
            "{} connections were still open {} seconds after teamd stopped serving",
            connections.len(),
            STOP.connections.as_secs()
        );
    }
    written
}

type Draining = Pin<Box<dyn Future<Output = Result<(), Elapsed>> + Send>>;

fn stop_asked(
    why: &str,
    acting: &Acting,
    outside: &mut impl Outside,
    draining: &mut Option<Draining>,
) -> bool {
    if draining.is_some() {
        tracing::warn!(
            "{why} during the drain: teamd ends it with {} effects begun, and its next start settles them",
            acting.held()
        );
        acting.cut();
        return true;
    }
    tracing::info!(
        "{why}: teamd begins no effect and stops once the {} begun are settled, within {} seconds",
        acting.held(),
        STOP.drain.as_secs()
    );
    outside.stopping();
    let acting = acting.clone();
    *draining = Some(Box::pin(async move {
        tokio::time::timeout(STOP.drain, acting.drain()).await
    }));
    false
}

async fn until_drained(draining: &mut Option<Draining>) -> Result<(), Elapsed> {
    match draining {
        Some(draining) => draining.await,
        None => future::pending().await,
    }
}

async fn end_loops(loops: Vec<(&'static str, JoinHandle<()>)>) {
    let stops: Vec<AbortHandle> = loops.iter().map(|(_, task)| task.abort_handle()).collect();
    let ended = tokio::time::timeout(STOP.loops, async {
        for (named, task) in loops {
            if let Err(error) = task.await {
                tracing::warn!("{named} ended badly: {error}");
            }
        }
    })
    .await;
    if ended.is_err() {
        tracing::warn!(
            "teamd's loops had not ended {} seconds after it stopped serving, so they are cut",
            STOP.loops.as_secs()
        );
        for stop in stops {
            stop.abort();
        }
    }
}

async fn end_writer(jobs: &mpsc::Sender<Job>, writing: JoinHandle<()>) -> Result<(), Error> {
    let ended = tokio::time::timeout(STOP.writer, async {
        if jobs.send(Job::Stop).await.is_err() {
            tracing::warn!("the writer had already stopped");
        }
        writing.await
    })
    .await;
    match ended {
        Ok(written) => {
            written.map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))
        }
        Err(_) => Err(Error::from(TeamdReason::RuntimeFailed(format!(
            "the ledger's writer had not stopped {} seconds after teamd stopped serving",
            STOP.writer.as_secs()
        )))),
    }
}

pub fn log_tokens(doors: &Doors, platform: &SharedPlatform, when: &str) {
    let problems = doors.reload(platform.as_ref());
    for problem in &problems {
        tracing::warn!("{problem}");
    }
    tracing::info!(
        "the doors' tokens were read {when}{}",
        if problems.is_empty() {
            ""
        } else {
            ", some not"
        }
    );
}

fn log_replay(writer: &Writer) {
    let report = &writer.replay().report;
    tracing::info!(
        "replayed {} lines: {} break a table, {} break the chain, {} are unreadable",
        report.total,
        report.bad_lines(),
        report.breaks.len(),
        report.unreadable.len()
    );
    for bad in &report.bad {
        tracing::info!(
            "line {} ({} {}) breaks the {} table: {}",
            bad.line,
            bad.task,
            bad.event,
            machine_name(bad.machine),
            bad.problems.join("; ")
        );
    }
}

fn machine_name(machine: Machine) -> &'static str {
    match machine {
        Machine::Lifecycle => "lifecycle",
        Machine::Plan => "plan",
        Machine::Effect => "effect",
        Machine::Item => "item",
        Machine::Word => "word",
        Machine::Proposal => "proposal",
        Machine::Finding => "finding",
        Machine::Session => "session",
    }
}

fn remove_socket(platform: &dyn team_platform::Platform, socket: &Path) {
    if let Err(error) = platform.remove(socket) {
        tracing::warn!("teamd left its socket: {error}");
    }
}
