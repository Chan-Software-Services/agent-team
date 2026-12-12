use std::fs::File;
use std::future;
use std::io::{self, Seek, SeekFrom, Write};
use std::mem;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::process;
use std::sync::Arc;
use std::time::Duration;

use harness_claude_code::verbs::ClaudeCode;
use team_api::staging;
use team_api::wire::{ScheduleStatus, canonical_home, socket_path};
use team_clock::{Clock, SystemClock};
use team_core::effects::{self, CHECKS, Claim};
use team_core::lease::Ports;
use team_core::notice;
use team_core::replay::{Machine, Replay};
use team_core::sessions::Poll;
use team_core::writer::{self, Request, Writer};
use team_core::{ledger, replay};
use team_model::error::{Class, Error, FileAction, Reason};
use team_model::session::TaskSession;
use team_platform::{LockGuard, Platform};
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::{Notify, mpsc, oneshot, watch};
use tokio::task::{AbortHandle, JoinHandle, JoinSet};
use tokio::time::Instant;
use tokio::time::error::Elapsed;
use tracing::Level;
use tracing_appender::rolling::{RollingFileAppender, Rotation};
use tracing_subscriber::filter::{LevelFilter, filter_fn};
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{Layer, fmt};

use teamd::acting::{Acting, STOP};
use teamd::api::{self, Activity, Found, Identity, Job, Publisher, Shared, SharedPlatform};
use teamd::doors::Doors;
use teamd::inbox::{self, Keeper};
use teamd::lease::{LeasePorts, LeaseService, PortsFactory};
use teamd::owes;
use teamd::reports;
use teamd::schedule::{Notices, Scheduler};
use teamd::service;
use teamd::staged;
use teamd::stream;
use teamd::watchdog::{self, Watchdog};
use teamd::words::{Recheck, Rechecks};
use vcs_github::gh::GitHub;

use crate::{Streams, json_line, own_uid, say, session, vcs};

const LOG_PREFIX: &str = "teamd.log";
const LOGS_KEPT: usize = 7;
const FILE_ONLY: &str = "teamd::file_only";
const QUEUED_APPENDS: usize = 64;
const ACCEPT_RETRY: Duration = Duration::from_millis(100);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Serving {
    pub idle_exit: Option<Duration>,
    pub heartbeat: bool,
    pub code: PathBuf,
    pub lease_watch: bool,
    pub inbox: bool,
}

pub fn run(platform: Box<dyn Platform + Send + Sync>, serving: Serving) -> Result<(), Error> {
    let platform: SharedPlatform = Arc::from(platform);
    log_to_files(platform.as_ref())?;
    let outcome = serve(platform, serving);
    match &outcome {
        Ok(()) => tracing::info!("teamd stopped"),
        Err(error) => tracing::error!(target: FILE_ONLY, "teamd stopped: {error}"),
    }
    outcome
}

pub fn replay_check(
    platform: &dyn Platform,
    ledger: &Path,
    streams: &mut Streams<'_>,
) -> Result<(), Error> {
    let report = replay::check(platform, ledger)?;
    say(streams.stdout, &json_line(&report))
}

fn serve(platform: SharedPlatform, serving: Serving) -> Result<(), Error> {
    let home = platform.team_home()?;
    let lock = instance_lock(platform.as_ref(), &home)?;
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
    let reconciled = match writer::holding(platform.as_ref()) {
        Ok(()) => Some(reconcile(&platform, &serving.code, &mut writer)),
        Err(refusal) => {
            tracing::info!("the reconciler waits for the lease: {refusal}");
            None
        }
    };
    let identity = Identity {
        team_home: canonical_home(&home)?,
        started_at: format!("{:.0}", SystemClock.now()),
        uid: own_uid(),
        user: own_user(),
    };
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|error| Error::bug(Reason::RuntimeFailed(error.to_string())))?;
    let outcome = runtime.block_on(listen(
        platform, identity, writer, &home, serving, reconciled,
    ));
    runtime.shutdown_timeout(STOP.runtime);
    drop(lock);
    outcome
}

async fn listen(
    platform: SharedPlatform,
    identity: Identity,
    writer: Writer,
    home: &Path,
    serving: Serving,
    reconciled: Option<Standing>,
) -> Result<(), Error> {
    let idle_exit = serving.idle_exit;
    let mut terminate = signal(SignalKind::terminate()).map_err(|error| signal_failed(&error))?;
    let mut interrupt = signal(SignalKind::interrupt()).map_err(|error| signal_failed(&error))?;
    let mut hangup = signal(SignalKind::hangup()).map_err(|error| signal_failed(&error))?;
    let doors = Doors::new();
    log_tokens(&doors, platform.as_ref(), "at its start");
    let socket = socket_path(&platform.runtime_dir(), home)?;
    let listener = platform.listen(&socket)?.into_tokio()?;
    let staging = staging::directory(&platform.runtime_dir(), home)?;
    staged::prepare(&staging)?;
    let (jobs, queue) = mpsc::channel(QUEUED_APPENDS);
    let (mut published, snapshot) = Publisher::new(&writer);
    let writes = Arc::clone(&platform);
    let settled = reconciled.is_some();
    let Standing {
        resend,
        interrupted,
    } = reconciled.unwrap_or_default();
    let notices = Notices::new(resend);
    let (interrupts, mut late_interrupted) = mpsc::unbounded_channel();
    let code = serving.code.clone();
    let writing = tokio::task::spawn_blocking(move || {
        write(
            &writes,
            &code,
            writer,
            settled,
            queue,
            &mut published,
            &interrupts,
        );
    });
    let mut scheduler = serving
        .heartbeat
        .then(|| Scheduler::new(&serving.code, SystemClock.now()));
    if let Some(scheduler) = &mut scheduler {
        log_schedule(scheduler.start(platform.as_ref(), SystemClock.now()));
    }
    let watchdog = if serving.heartbeat {
        Watchdog::start(
            Arc::clone(&platform),
            watchdog::LIMIT,
            Box::new(watchdog::stop_stalled_teamd),
        )
    } else {
        Watchdog::unguarded(Arc::clone(&platform))
    };
    let (scheduled, schedule) = watch::channel(schedule_status(scheduler.as_ref()));
    let (beats, beating) = watch::channel(scheduler.as_ref().and_then(Scheduler::beating));
    let lease = LeaseService::new(
        real_ports(Arc::clone(&platform), serving.code.clone()),
        home.to_path_buf(),
        serving.code.clone(),
    );
    let (github, served) = (Arc::clone(&platform), serving.code.clone());
    let (rechecks, wanted) = Rechecks::channel();
    let acting = Acting::new(identity.team_home.clone());
    let shared = Arc::new(Shared {
        platform,
        staging,
        identity,
        lease,
        jobs: jobs.clone(),
        snapshot,
        schedule,
        beating,
        activity: Activity::new(Instant::now()),
        observe: session::observe_harness(),
        poll: Arc::new(tokio::sync::Mutex::new(Poll::new())),
        code: serving.code.clone(),
        intake: reports::Intake::default(),
        vcs: Arc::new(move || vcs::boxed(&served, Arc::clone(&github))),
        harness: Arc::new(session::boxed_adapter),
        doors,
        keep_alive: stream::KEEP_ALIVE,
        rechecks,
        inbox: Keeper::new(&serving.code),
        interrupted: teamd::notices::Interrupted::default(),
        acting,
        openings: tokio::sync::Mutex::default(),
    });
    let (stop, stopping) = watch::channel(false);
    let notifying = tokio::spawn(reports::send_notices(
        Arc::clone(&shared),
        notices,
        stopping.clone(),
    ));
    let watching = serving.lease_watch.then(|| {
        tokio::spawn(teamd::watch::run(
            shared.lease.clone(),
            teamd::watch::INTERVAL,
            stopping.clone(),
        ))
    });
    let keeping = serving
        .inbox
        .then(|| tokio::spawn(teamd::inbox::keep(Arc::clone(&shared), stopping.clone())));
    let queue_beat = Arc::new(Notify::new());
    let queueing = tokio::spawn(teamd::queue::keep(
        Arc::clone(&shared),
        Arc::clone(&queue_beat),
        stopping.clone(),
    ));
    let filing = tokio::spawn(teamd::memory::finish(Arc::clone(&shared)));
    let rechecking = tokio::spawn(teamd::words::rechecking(
        Arc::clone(&shared),
        wanted,
        stopping.clone(),
    ));
    shared.rechecks.want(Recheck::All);
    let owning = tokio::spawn(teamd::notices::move_and_own(
        Arc::clone(&shared),
        interrupted,
        teamd::notices::hold(),
    ));
    let mut connections = JoinSet::new();
    let mut draining: Option<Draining> = None;
    tracing::info!("serving {} on {}", home.display(), socket.display());
    watchdog.ready();
    loop {
        let idle_at = idle_exit.map(|idle| shared.activity.idle_at(idle));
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
                tokio::spawn(teamd::notices::own(Arc::clone(&shared), interrupted));
            }
            _ = terminate.recv() => {
                if stop_asked("SIGTERM", &shared.acting, &watchdog, &mut draining) {
                    break;
                }
            }
            _ = interrupt.recv() => {
                if stop_asked("SIGINT", &shared.acting, &watchdog, &mut draining) {
                    break;
                }
            }
            _ = hangup.recv() => {
                log_tokens(&shared.doors, shared.platform.as_ref(), "on SIGHUP");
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
            () = next_wake(scheduler.as_ref()), if draining.is_none() => {
                if let Some(scheduler) = &mut scheduler {
                    let ticked = scheduler.tick(shared.platform.as_ref(), SystemClock.now());
                    log_schedule(ticked.lines);
                    if ticked.beat {
                        watchdog.alive();
                        shared.rechecks.want(Recheck::Deferred);
                        shared.inbox.beat();
                        queue_beat.notify_one();
                        tokio::spawn(teamd::notices::beat(Arc::clone(&shared)));
                        tokio::spawn(teamd::uptime::beat(Arc::clone(&shared)));
                        tokio::spawn(teamd::findings::beat(Arc::clone(&shared)));
                        tokio::spawn(teamd::queue_verbs::beat(Arc::clone(&shared)));
                    }
                }
                beats.send_replace(scheduler.as_ref().and_then(Scheduler::beating));
                scheduled.send_replace(schedule_status(scheduler.as_ref()));
            }
            () = idle_until(idle_at), if draining.is_none() => {
                if let Some(idle) = idle_exit
                    && shared.activity.idle_for(idle)
                {
                    let why = format!("no request for {} seconds", idle.as_secs());
                    stop_asked(&why, &shared.acting, &watchdog, &mut draining);
                }
            }
        }
    }
    drop(listener);
    remove_socket(shared.platform.as_ref(), &socket);
    stop.send_replace(true);
    let mut loops = vec![("the re-check of Daniel's words", rechecking)];
    loops.extend(keeping.map(|keeping| ("the inbox's keeping", keeping)));
    loops.push(("the queue's keeping", queueing));
    loops.push(("the filing of staged memories", filing));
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
    watchdog: &Watchdog,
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
    watchdog.stopping();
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
            written.map_err(|error| Error::bug(Reason::RuntimeFailed(error.to_string())))
        }
        Err(_) => Err(Error::bug(Reason::RuntimeFailed(format!(
            "the ledger's writer had not stopped {} seconds after teamd stopped serving",
            STOP.writer.as_secs()
        )))),
    }
}

fn log_tokens(doors: &Doors, platform: &dyn Platform, when: &str) {
    let problems = doors.reload(platform);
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

#[derive(Default)]
struct Standing {
    resend: Vec<Claim>,
    interrupted: Vec<Claim>,
}

fn reconcile(platform: &SharedPlatform, code: &Path, writer: &mut Writer) -> Standing {
    let standing = effects::standing(writer.replay());
    let vcs = || vcs::boxed(code, Arc::clone(platform));
    let reconciled = effects::reconcile(&standing, CHECKS, &vcs);
    for line in &reconciled.logs {
        tracing::warn!("reconciler: {line}");
    }
    let mut machine = writer.replay().effects.as_ref().clone();
    let ts = format!("{:.0}", SystemClock.now());
    for (claim, settle) in &reconciled.settles {
        let written =
            effects::settle(&mut machine, &claim.task, &claim.key, settle, &ts).and_then(|event| {
                writer.append(
                    platform.as_ref(),
                    &Request {
                        writer: reports::WRITER.to_owned(),
                        event,
                        wait: Some(reports::APPEND_WAIT),
                        key: None,
                    },
                )
            });
        if let Err(error) = written {
            tracing::warn!(
                "reconciler: {} {} stays claimed: its settle was not written: {error}",
                claim.task,
                claim.key
            );
        }
    }
    let interrupted = reconciled
        .settles
        .into_iter()
        .map(|(claim, _)| claim)
        .collect();
    Standing {
        resend: reconciled.resend,
        interrupted,
    }
}

fn schedule_status(scheduler: Option<&Scheduler>) -> ScheduleStatus {
    scheduler.map_or(
        ScheduleStatus {
            last_run: None,
            last_exit: None,
        },
        Scheduler::status,
    )
}

async fn next_wake(scheduler: Option<&Scheduler>) {
    match scheduler {
        Some(scheduler) => tokio::time::sleep(scheduler.next_wake(SystemClock.now())).await,
        None => future::pending().await,
    }
}

fn log_schedule(lines: Vec<String>) {
    for line in lines {
        tracing::info!("{line}");
    }
}

async fn idle_until(at: Option<Instant>) {
    match at {
        Some(at) => tokio::time::sleep_until(at).await,
        None => future::pending().await,
    }
}

fn write(
    platform: &SharedPlatform,
    code: &Path,
    mut writer: Writer,
    mut reconciled: bool,
    mut queue: mpsc::Receiver<Job>,
    published: &mut Publisher,
    interrupts: &mpsc::UnboundedSender<Vec<Claim>>,
) {
    let mut late = Vec::new();
    while let Some(job) = queue.blocking_recv() {
        let ready = if reconciled {
            Ok(())
        } else {
            reconcile_once_held(platform, code, &mut writer, published).map(|standing| {
                late = standing.resend;
                if !standing.interrupted.is_empty()
                    && interrupts.send(standing.interrupted).is_err()
                {
                    tracing::info!("teamd stops: the posts cut off open no notice");
                }
            })
        };
        reconciled = ready.is_ok();
        match job {
            Job::Append(request, hangup, reply) => {
                let answer = ready.and_then(|()| {
                    writer.append_unless_gone(platform.as_ref(), &request, &|| {
                        reply.is_closed() || hangup.as_ref().is_some_and(|hangup| hangup.hung_up())
                    })
                });
                answered(&writer, published, &request.writer, answer, reply);
            }
            Job::AppendAll(batch, reply) => {
                let answer = ready.and_then(|()| {
                    writer.append_all_unless_gone(platform.as_ref(), &batch, &|| reply.is_closed())
                });
                answered(&writer, published, &batch.writer, answer, reply);
            }
            Job::Recorded { id, reply } => {
                let answer = refreshed(platform, &mut writer, published).map(|replay| {
                    replay.reports.get(&id).map(|recorded| Found {
                        name: notice::sender(recorded, replay.sessions.all())
                            .map(TaskSession::name),
                        recorded: recorded.clone(),
                    })
                });
                if reply.send(answer).is_err() {
                    tracing::info!("a read of report {id:?} answered no one");
                }
            }
            Job::Owed(reply) => {
                let answer = refreshed(platform, &mut writer, published).map(|replay| {
                    (
                        notice::owed_in(replay),
                        replay.effects.as_ref().clone(),
                        mem::take(&mut late),
                    )
                });
                if reply.send(answer).is_err() {
                    tracing::info!("a read of the owed notices answered no one");
                }
            }
            Job::Conversations { task, reply } => {
                let answer = refreshed(platform, &mut writer, published)
                    .map(|replay| replay.conversations.of(&task).cloned());
                if reply.send(answer).is_err() {
                    tracing::info!("a read of {task}'s conversations answered no one");
                }
            }
            Job::Inbox(planning, reply) => {
                let answer = refreshed(platform, &mut writer, published)
                    .map(|_| ())
                    .and_then(|()| inbox::planned(platform.as_ref(), &mut writer, planning, ready));
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a run of the inbox answered no one");
                }
            }
            Job::Owes(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| owes::changed(platform.as_ref(), &mut writer, change));
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the owes answered no one");
                }
            }
            Job::Findings(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| {
                        teamd::findings::changed(
                            platform.as_ref(),
                            &mut writer,
                            change,
                            &SystemClock,
                        )
                    });
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the findings answered no one");
                }
            }
            Job::QueueChange(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| {
                        teamd::queue_verbs::changed(
                            platform.as_ref(),
                            &mut writer,
                            change,
                            &SystemClock,
                        )
                    });
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the queue answered no one");
                }
            }
            Job::Queue(reading, reply) => {
                let answer = refreshed(platform, &mut writer, published)
                    .and_then(|replay| teamd::queue::read(platform.as_ref(), replay, reading));
                if reply.send(answer).is_err() {
                    tracing::info!("a read of the queue answered no one");
                }
            }
            Job::Memory(change, reply) => {
                let answer = ready
                    .and_then(|()| refreshed(platform, &mut writer, published).map(|_| ()))
                    .and_then(|()| teamd::memory::changed(platform.as_ref(), &mut writer, change));
                published.moved(&writer);
                if reply.send(answer).is_err() {
                    tracing::info!("a change of the memories answered no one");
                }
            }
            Job::Stop => break,
        }
    }
}

fn reconcile_once_held(
    platform: &SharedPlatform,
    code: &Path,
    writer: &mut Writer,
    published: &mut Publisher,
) -> Result<Standing, Error> {
    writer::holding(platform.as_ref())?;
    refreshed(platform, writer, published)?;
    tracing::info!("this machine holds the lease now: the reconciler runs");
    let standing = reconcile(platform, code, writer);
    published.moved(writer);
    Ok(standing)
}

fn refreshed<'writer>(
    platform: &SharedPlatform,
    writer: &'writer mut Writer,
    published: &mut Publisher,
) -> Result<&'writer Replay, Error> {
    if writer.refresh(platform.as_ref())?.is_some() {
        published.publish(writer);
    }
    Ok(writer.replay())
}

fn answered<T>(
    writer: &Writer,
    published: &mut Publisher,
    from: &str,
    answer: Result<T, Error>,
    reply: oneshot::Sender<Result<T, Error>>,
) {
    if let Err(error) = &answer {
        tracing::info!("an append from {from} was refused: {error}");
    }
    published.moved(writer);
    if reply.send(answer).is_err() {
        tracing::info!("an append from {from} answered no one");
    }
}

fn log_to_files(platform: &dyn Platform) -> Result<(), Error> {
    let directory = service::log_directory(platform);
    platform.create_dir_all(&directory)?;
    let file = RollingFileAppender::builder()
        .rotation(Rotation::DAILY)
        .filename_prefix(LOG_PREFIX)
        .max_log_files(LOGS_KEPT)
        .build(&directory)
        .map_err(|error| {
            Error::unavailable(Reason::PathUnavailable {
                action: FileAction::Append,
                path: directory.clone(),
                cause: error.to_string(),
            })
        })?;
    let to_file = fmt::layer()
        .with_ansi(false)
        .with_writer(file)
        .with_filter(LevelFilter::INFO);
    let to_stderr = fmt::layer()
        .with_ansi(false)
        .with_writer(io::stderr)
        .with_filter(filter_fn(|metadata| {
            *metadata.level() <= Level::WARN && metadata.target() != FILE_ONLY
        }));
    if tracing_subscriber::registry()
        .with(to_file)
        .with(to_stderr)
        .try_init()
        .is_err()
    {
        tracing::warn!("teamd's log was already set up");
    }
    Ok(())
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

fn instance_lock(platform: &dyn Platform, home: &Path) -> Result<LockGuard, Error> {
    let state = platform.state_dir();
    platform.create_dir_all(&state)?;
    let path = socket_path(&state, home)?.with_extension("lock");
    let lock = match platform.lock_exclusive(&path, Some(Duration::ZERO)) {
        Ok(lock) => lock,
        Err(error) if error.class == Class::Conflict => {
            let pid = platform
                .read(&path)
                .ok()
                .flatten()
                .and_then(|bytes| String::from_utf8(bytes).ok())
                .map(|text| text.trim().to_owned())
                .filter(|pid| !pid.is_empty())
                .unwrap_or_else(|| "unknown".to_owned());
            return Err(Error::unavailable(Reason::TeamdAlreadyServes {
                home: home.to_path_buf(),
                pid,
            }));
        }
        Err(error) => return Err(error),
    };
    write_pid(lock.file()).map_err(|error| unavailable(FileAction::Lock, &path, &error))?;
    Ok(lock)
}

fn write_pid(mut file: &File) -> io::Result<()> {
    file.set_len(0)?;
    file.seek(SeekFrom::Start(0))?;
    writeln!(file, "{}", process::id())?;
    file.sync_data()
}

fn own_user() -> String {
    std::env::var("USER")
        .ok()
        .filter(|user| !user.is_empty())
        .unwrap_or_else(|| "teamd's user".to_owned())
}

fn remove_socket(platform: &dyn Platform, socket: &Path) {
    if let Err(error) = platform.remove(socket) {
        tracing::warn!("teamd left its socket: {error}");
    }
}

fn signal_failed(error: &io::Error) -> Error {
    Error::bug(Reason::RuntimeFailed(error.to_string()))
}

fn unavailable(action: FileAction, path: &Path, error: &io::Error) -> Error {
    Error::unavailable(Reason::PathUnavailable {
        action,
        path: path.to_path_buf(),
        cause: error.to_string(),
    })
}

struct RealPorts {
    platform: SharedPlatform,
    github: GitHub,
    harness: ClaudeCode,
}

impl LeasePorts for RealPorts {
    fn ports(&self) -> Ports<'_> {
        Ports {
            platform: self.platform.as_ref(),
            vcs: &self.github,
            clock: &SystemClock,
            harness: &self.harness,
        }
    }
}

fn real_ports(platform: SharedPlatform, code: PathBuf) -> PortsFactory {
    Arc::new(move || {
        Ok(Box::new(RealPorts {
            github: vcs::github(&code, Arc::clone(&platform))?,
            harness: session::adapter(std::env::consts::OS)?,
            platform: Arc::clone(&platform),
        }) as Box<dyn LeasePorts>)
    })
}
