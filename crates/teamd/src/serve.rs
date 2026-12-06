use std::fs::{self, File};
use std::future;
use std::io::{self, Seek, SeekFrom, Write};
use std::path::Path;
use std::process;
use std::sync::Arc;
use std::time::Duration;

use harness_claude_code::verbs::ClaudeCode;
use team_api::wire::{ScheduleStatus, canonical_home, socket_path};
use team_clock::{Clock, SystemClock};
use team_core::lease::Ports;
use team_core::replay::Machine;
use team_core::writer::Writer;
use team_core::{effects, ledger, replay};
use team_model::error::{Class, Error, FileAction, Reason};
use team_platform::{LockGuard, Platform};
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::{mpsc, watch};
use tokio::task::JoinSet;
use tokio::time::Instant;
use tracing::Level;
use tracing_appender::rolling::{RollingFileAppender, Rotation};
use tracing_subscriber::filter::{LevelFilter, filter_fn};
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{Layer, fmt};

use teamd::api::{self, Activity, Identity, Job, Shared, SharedPlatform, Snapshot};
use teamd::lease::{LeasePorts, LeaseService, PortsFactory};
use teamd::schedule::Scheduler;
use teamd::service;
use teamd::watchdog::{self, Watchdog};
use vcs_github::gh::GitHub;

use crate::{Streams, json_line, own_uid, say, session, vcs};

const LOG_DIRECTORY: &str = "teamd";
const LOG_PREFIX: &str = "teamd.log";
const LOGS_KEPT: usize = 7;
const FILE_ONLY: &str = "teamd::file_only";
const QUEUED_APPENDS: usize = 64;
const ACCEPT_RETRY: Duration = Duration::from_millis(100);
const DRAIN: Duration = Duration::from_secs(5);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Serving {
    pub idle_exit: Option<Duration>,
    pub heartbeat: bool,
    pub lease_watch: bool,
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
    let writer = Writer::open(
        platform.as_ref(),
        &home,
        ledger::lifecycle_from_environment(),
    )?;
    log_replay(&writer);
    effects::reconcile(&writer.replay().effects)?;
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
    let outcome = runtime.block_on(listen(platform, identity, writer, &home, serving));
    drop(lock);
    outcome
}

async fn listen(
    platform: SharedPlatform,
    identity: Identity,
    writer: Writer,
    home: &Path,
    serving: Serving,
) -> Result<(), Error> {
    let idle_exit = serving.idle_exit;
    let mut terminate = signal(SignalKind::terminate()).map_err(|error| signal_failed(&error))?;
    let mut interrupt = signal(SignalKind::interrupt()).map_err(|error| signal_failed(&error))?;
    let socket = socket_path(&platform.runtime_dir(), home)?;
    let listener = platform.listen(&socket)?.into_tokio()?;
    let (jobs, queue) = mpsc::channel(QUEUED_APPENDS);
    let (published, snapshot) = watch::channel(Arc::new(Snapshot::of(&writer)));
    let writes = Arc::clone(&platform);
    let writing = tokio::task::spawn_blocking(move || write(&writes, writer, queue, &published));
    let mut scheduler = serving
        .heartbeat
        .then(|| Scheduler::new(&service::code_dir(), SystemClock.now()));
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
    let lease = LeaseService::new(
        real_ports(Arc::clone(&platform)),
        home.to_path_buf(),
        service::code_dir(),
    );
    let shared = Arc::new(Shared {
        platform,
        identity,
        lease,
        jobs: jobs.clone(),
        snapshot,
        schedule,
        activity: Activity::new(Instant::now()),
    });
    let (stop, stopping) = watch::channel(false);
    let watching = serving.lease_watch.then(|| {
        tokio::spawn(teamd::watch::run(
            shared.lease.clone(),
            teamd::watch::INTERVAL,
            stopping.clone(),
        ))
    });
    let mut connections = JoinSet::new();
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
            _ = terminate.recv() => {
                tracing::info!("SIGTERM: teamd stops serving");
                break;
            }
            _ = interrupt.recv() => {
                tracing::info!("SIGINT: teamd stops serving");
                break;
            }
            () = next_wake(scheduler.as_ref()) => {
                if let Some(scheduler) = &mut scheduler {
                    let ticked = scheduler.tick(shared.platform.as_ref(), SystemClock.now());
                    log_schedule(ticked.lines);
                    if ticked.beat {
                        watchdog.alive();
                    }
                }
                scheduled.send_replace(schedule_status(scheduler.as_ref()));
            }
            () = idle_until(idle_at) => {
                if let Some(idle) = idle_exit
                    && shared.activity.idle_for(idle)
                {
                    tracing::info!("no request for {} seconds: teamd stops serving", idle.as_secs());
                    break;
                }
            }
        }
    }
    watchdog.stopping();
    drop(listener);
    remove_socket(&socket);
    stop.send_replace(true);
    if jobs.send(Job::Stop).await.is_err() {
        tracing::warn!("the writer had already stopped");
    }
    let written = writing
        .await
        .map_err(|error| Error::bug(Reason::RuntimeFailed(error.to_string())));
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
    mut writer: Writer,
    mut queue: mpsc::Receiver<Job>,
    published: &watch::Sender<Arc<Snapshot>>,
) {
    while let Some(job) = queue.blocking_recv() {
        let (request, hangup, reply) = match job {
            Job::Append(request, hangup, reply) => (request, hangup, reply),
            Job::Stop => break,
        };
        let answer = writer.append_unless_gone(platform.as_ref(), &request, &|| {
            reply.is_closed() || hangup.as_ref().is_some_and(|hangup| hangup.hung_up())
        });
        if let Err(error) = &answer {
            tracing::info!("an append from {} was refused: {error}", request.writer);
        }
        published.send_replace(Arc::new(Snapshot::of(&writer)));
        if reply.send(answer).is_err() {
            tracing::info!("an append from {} answered no one", request.writer);
        }
    }
}

fn log_to_files(platform: &dyn Platform) -> Result<(), Error> {
    let directory = platform.state_dir().join(LOG_DIRECTORY);
    fs::create_dir_all(&directory)
        .map_err(|error| unavailable(FileAction::CreateDirectory, &directory, &error))?;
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
        "replayed {} lines: {} break a table",
        report.total,
        report.bad_lines()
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
    }
}

fn instance_lock(platform: &dyn Platform, home: &Path) -> Result<LockGuard, Error> {
    let state = platform.state_dir();
    fs::create_dir_all(&state)
        .map_err(|error| unavailable(FileAction::CreateDirectory, &state, &error))?;
    let path = socket_path(&state, home)?.with_extension("lock");
    let lock = match platform.lock_exclusive(&path, Some(Duration::ZERO)) {
        Ok(lock) => lock,
        Err(error) if error.class == Class::Conflict => {
            let pid = fs::read_to_string(&path)
                .ok()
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

fn remove_socket(socket: &Path) {
    match fs::remove_file(socket) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => tracing::warn!("teamd could not remove {}: {error}", socket.display()),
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

fn real_ports(platform: SharedPlatform) -> PortsFactory {
    Arc::new(move || {
        Ok(Box::new(RealPorts {
            github: vcs::github(Arc::clone(&platform))?,
            harness: session::adapter(std::env::consts::OS)?,
            platform: Arc::clone(&platform),
        }) as Box<dyn LeasePorts>)
    })
}
