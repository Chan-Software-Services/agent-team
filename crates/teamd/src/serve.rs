use std::fs::File;
use std::future;
use std::io::{self, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::process;
use std::sync::Arc;
use std::time::Duration;

use harness_claude_code::verbs::ClaudeCode;
use team_api::wire::{ScheduleStatus, canonical_home, socket_path};
use team_clock::{Clock, SystemClock};
use team_core::door::{ANSWER_GRACE, SETTLE_WAIT};
use team_core::lease::Ports;
use team_core::replay;
use team_core::sessions::POLL_EVERY;
use team_model::error::{Class, Error, FileAction, PlatformReason, TeamdReason};
use team_platform::{LockGuard, Platform};
use tokio::signal::unix::{Signal, SignalKind, signal};
use tokio::time::Instant;
use tracing::Level;
use tracing_appender::rolling::{RollingFileAppender, Rotation};
use tracing_subscriber::filter::{LevelFilter, filter_fn};
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{Layer, fmt};

use teamd::acting::STOP;
use teamd::api::{Identity, SharedPlatform};
use teamd::lease::{LeasePorts, PortsFactory};
use teamd::schedule::Scheduler;
use teamd::service::{self, Flow, Outside, Parts, Running};
use teamd::stream;
use teamd::watchdog::{self, Watchdog};
use vcs_github::gh::GitHub;

use crate::{Streams, json_line, own_uid, say, session, vcs};

const LOG_PREFIX: &str = "teamd.log";
const LOGS_KEPT: usize = 7;
const FILE_ONLY: &str = "teamd::file_only";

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
    let identity = Identity {
        team_home: canonical_home(&home)?,
        started_at: format!("{:.0}", SystemClock.now()),
        uid: own_uid(),
        user: own_user(),
    };
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|error| Error::from(TeamdReason::RuntimeNotBuilt(error.to_string())))?;
    let outcome = runtime.block_on(async {
        let outside = Process::new(Arc::clone(&platform), &serving)?;
        let code = serving.code.clone();
        let (served, github) = (code.clone(), Arc::clone(&platform));
        let parts = Parts {
            platform: Arc::clone(&platform),
            home: home.clone(),
            code: code.clone(),
            identity,
            lease: real_ports(Arc::clone(&platform), code),
            vcs: Arc::new(move || vcs::boxed(&served, Arc::clone(&github))),
            harness: Arc::new(session::boxed_adapter),
            observe: session::observe_harness(),
            keep_alive: stream::KEEP_ALIVE,
            door_grace: ANSWER_GRACE,
            settle_wait: SETTLE_WAIT,
            wait_cap: None,
            notice_poll: POLL_EVERY,
            lease_watch: serving.lease_watch,
            inbox: serving.inbox,
            merge_list: teamd::merge_list::Spacing::default(),
            clock: Arc::new(SystemClock),
        };
        service::serve_on(parts, outside).await
    });
    runtime.shutdown_timeout(STOP.runtime);
    drop(lock);
    outcome
}

struct Process {
    platform: SharedPlatform,
    heartbeat: bool,
    scheduler: Option<Scheduler>,
    watchdog: Option<Watchdog>,
    idle_exit: Option<Duration>,
    terminate: Signal,
    interrupt: Signal,
    hangup: Signal,
}

impl Process {
    fn new(platform: SharedPlatform, serving: &Serving) -> Result<Process, Error> {
        let terminate = signal(SignalKind::terminate()).map_err(|error| signal_failed(&error))?;
        let interrupt = signal(SignalKind::interrupt()).map_err(|error| signal_failed(&error))?;
        let hangup = signal(SignalKind::hangup()).map_err(|error| signal_failed(&error))?;
        let scheduler = serving
            .heartbeat
            .then(|| Scheduler::new(&serving.code, SystemClock.now()));
        Ok(Process {
            platform,
            heartbeat: serving.heartbeat,
            scheduler,
            watchdog: None,
            idle_exit: serving.idle_exit,
            terminate,
            interrupt,
            hangup,
        })
    }
}

impl Outside for Process {
    fn listening(&mut self) {
        if let Some(scheduler) = &mut self.scheduler {
            log_schedule(scheduler.start(self.platform.as_ref(), SystemClock.now()));
        }
        self.watchdog = Some(if self.heartbeat {
            Watchdog::start(
                Arc::clone(&self.platform),
                watchdog::LIMIT,
                Box::new(watchdog::stop_stalled_teamd),
            )
        } else {
            Watchdog::unguarded(Arc::clone(&self.platform))
        });
    }

    fn standing(&self) -> (ScheduleStatus, Option<u32>) {
        (
            schedule_status(self.scheduler.as_ref()),
            self.scheduler.as_ref().and_then(Scheduler::beating),
        )
    }

    fn ready(&mut self, _shared: &Arc<teamd::api::Shared>) {
        if let Some(watchdog) = &self.watchdog {
            watchdog.ready();
        }
    }

    fn stopping(&mut self) {
        if let Some(watchdog) = &self.watchdog {
            watchdog.stopping();
        }
    }

    async fn next(&mut self, running: &Running<'_>) -> Flow {
        let shared = running.shared;
        let idle_at = self.idle_exit.map(|idle| shared.activity.idle_at(idle));
        tokio::select! {
            _ = self.terminate.recv() => Flow::Drain("SIGTERM".to_owned()),
            _ = self.interrupt.recv() => Flow::Drain("SIGINT".to_owned()),
            _ = self.hangup.recv() => {
                service::log_tokens(&shared.doors, &shared.platform, "on SIGHUP");
                Flow::Go
            }
            () = next_wake(self.scheduler.as_ref()), if !running.draining => {
                if let Some(scheduler) = &mut self.scheduler {
                    let ticked = scheduler.tick(shared.platform.as_ref(), SystemClock.now());
                    log_schedule(ticked.lines);
                    if ticked.beat {
                        if let Some(watchdog) = &self.watchdog {
                            watchdog.alive();
                        }
                        running.beat();
                    }
                }
                running.publish(
                    self.scheduler.as_ref().and_then(Scheduler::beating),
                    schedule_status(self.scheduler.as_ref()),
                );
                Flow::Go
            }
            () = idle_until(idle_at), if !running.draining => {
                match self.idle_exit {
                    Some(idle) if shared.activity.idle_for(idle) => {
                        Flow::Drain(format!("no request for {} seconds", idle.as_secs()))
                    }
                    _ => Flow::Go,
                }
            }
        }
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

fn log_to_files(platform: &dyn Platform) -> Result<(), Error> {
    let directory = service::log_directory(platform);
    platform.create_dir_all(&directory)?;
    let file = RollingFileAppender::builder()
        .rotation(Rotation::DAILY)
        .filename_prefix(LOG_PREFIX)
        .max_log_files(LOGS_KEPT)
        .build(&directory)
        .map_err(|error| {
            Error::from(PlatformReason::PathUnavailable {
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
            return Err(Error::from(TeamdReason::TeamdAlreadyServes {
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

fn signal_failed(error: &io::Error) -> Error {
    Error::from(TeamdReason::SignalHandlerFailed(error.to_string()))
}

fn unavailable(action: FileAction, path: &Path, error: &io::Error) -> Error {
    Error::from(PlatformReason::PathUnavailable {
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
