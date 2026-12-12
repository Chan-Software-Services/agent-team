use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use team_api::staging;
use team_api::wire::{ScheduleStatus, socket_path};
use team_core::ledger;
use team_core::replay::Machine;
use team_core::sessions::Poll;
use team_core::writer::{self, Writer};
use team_model::error::{Error, TeamdReason};
use tokio::sync::{Notify, mpsc, watch};
use tokio::task::JoinSet;
use tokio::time::Instant;

use super::writing::{self, Standing};
use crate::api::{
    self, Activity, HarnessFactory, Identity, Job, Observe, Shared, SharedPlatform, Snapshot,
    VcsFactory,
};
use crate::doors::Doors;
use crate::inbox::Keeper;
use crate::lease::{LeaseService, PortsFactory};
use crate::notices::{self, Interrupted};
use crate::staged;
use crate::words::{Recheck, Rechecks};
use crate::{findings, memory, queue, queue_verbs, reports, uptime, watch as lease_watch};

const QUEUED_APPENDS: usize = 64;
const ACCEPT_RETRY: Duration = Duration::from_millis(100);
const DRAIN: Duration = Duration::from_secs(5);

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
    pub wait_cap: Option<Duration>,
    pub notice_poll: Duration,
    pub lease_watch: bool,
    pub inbox: bool,
}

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
        assemble(
            self,
            Channels {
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
    staging: PathBuf,
    jobs: mpsc::Sender<Job>,
    snapshot: watch::Receiver<Arc<Snapshot>>,
    schedule: watch::Receiver<ScheduleStatus>,
    beating: watch::Receiver<Option<u32>>,
    doors: Doors,
    rechecks: Rechecks,
}

fn assemble(parts: Parts, channels: Channels) -> Shared {
    Shared {
        staging: channels.staging,
        inbox: Keeper::new(&parts.code),
        platform: parts.platform,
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
        intake: tokio::sync::Mutex::new(()),
        vcs: parts.vcs,
        harness: parts.harness,
        doors: channels.doors,
        keep_alive: parts.keep_alive,
        rechecks: channels.rechecks,
        interrupted: Interrupted::default(),
    }
}

pub enum Flow {
    Go,
    Stop,
}

pub struct Running<'engine> {
    pub shared: &'engine Arc<Shared>,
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
        tokio::spawn(findings::beat(Arc::clone(shared)));
        tokio::spawn(queue_verbs::beat(Arc::clone(shared)));
    }

    pub fn publish(&self, beating: Option<u32>, status: ScheduleStatus) {
        self.beats.send_replace(beating);
        self.scheduled.send_replace(status);
    }
}

pub trait Outside {
    fn listening(&mut self) {}

    fn standing(&self) -> (ScheduleStatus, Option<u32>);

    fn ready(&mut self, _shared: &Arc<Shared>) {}

    fn stopping(&mut self) {}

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
    let (published, snapshot) = watch::channel(Arc::new(Snapshot::of(&writer)));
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
            &writing::Sinks {
                published: &published,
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
    let (rechecks, wanted) = Rechecks::channel();
    let shared = Arc::new(assemble(
        parts,
        Channels {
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
    let queue_beat = Arc::new(Notify::new());
    let queueing = tokio::spawn(queue::keep(
        Arc::clone(&shared),
        Arc::clone(&queue_beat),
        stopping.clone(),
    ));
    let filing = tokio::spawn(memory::finish(Arc::clone(&shared)));
    let rechecking = outside.rechecks(wanted).map(|wanted| {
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
    tracing::info!("serving {} on {}", home.display(), socket.display());
    outside.ready(&shared);
    loop {
        let running = Running {
            shared: &shared,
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
            flow = outside.next(&running) => {
                if matches!(flow, Flow::Stop) {
                    break;
                }
            }
        }
    }
    outside.stopping();
    drop(listener);
    remove_socket(shared.platform.as_ref(), &socket);
    stop.send_replace(true);
    if let Some(rechecking) = rechecking
        && let Err(error) = rechecking.await
    {
        tracing::warn!("the re-check of Daniel's words ended badly: {error}");
    }
    if let Some(keeping) = keeping
        && let Err(error) = keeping.await
    {
        tracing::warn!("the inbox's keeping ended badly: {error}");
    }
    if let Err(error) = queueing.await {
        tracing::warn!("the queue's keeping ended badly: {error}");
    }
    if let Err(error) = filing.await {
        tracing::warn!("the filing of staged memories ended badly: {error}");
    }
    if !owning.is_finished() {
        owning.abort();
    }
    if let Err(error) = notifying.await {
        tracing::warn!("the notices to the coordinator ended badly: {error}");
    }
    if jobs.send(Job::Stop).await.is_err() {
        tracing::warn!("the writer had already stopped");
    }
    let written = writing
        .await
        .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())));
    if let Some(watching) = watching {
        let watch_stop = watching.abort_handle();
        if tokio::time::timeout(DRAIN, watching).await.is_err() {
            watch_stop.abort();
            tracing::warn!(
                "the lease watch was still reading {} seconds after teamd stopped serving",
                DRAIN.as_secs()
            );
        }
    }
    let drained = tokio::time::timeout(DRAIN, async {
        while connections.join_next().await.is_some() {}
    })
    .await;
    if drained.is_err() {
        tracing::warn!(
            "{} connections were still open {} seconds after teamd stopped serving",
            connections.len(),
            DRAIN.as_secs()
        );
    }
    written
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
    }
}

fn remove_socket(platform: &dyn team_platform::Platform, socket: &Path) {
    if let Err(error) = platform.remove(socket) {
        tracing::warn!("teamd left its socket: {error}");
    }
}
