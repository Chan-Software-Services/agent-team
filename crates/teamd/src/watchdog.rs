use std::process;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::thread;
use std::time::{Duration, Instant};

use rustix::process::{Signal, getpid, kill_process};
use team_model::error::Class;
use team_platform::Notice;

use crate::api::SharedPlatform;

pub const LIMIT: Duration = Duration::from_secs(900);

const STOP_GRACE: Duration = Duration::from_secs(30);

pub type OnStall = Box<dyn FnOnce() + Send>;

#[derive(Debug)]
pub struct StallGuard {
    feeds: Sender<Instant>,
}

impl StallGuard {
    #[must_use]
    pub fn start(limit: Duration, on_stall: OnStall) -> StallGuard {
        let (feeds, fed) = mpsc::channel();
        let started = Instant::now();
        thread::spawn(move || watch(limit, started, &fed, on_stall));
        StallGuard { feeds }
    }

    pub fn feed(&self) {
        let _already_stalled = self.feeds.send(Instant::now());
    }
}

fn watch(limit: Duration, mut last: Instant, fed: &Receiver<Instant>, on_stall: OnStall) {
    loop {
        match fed.recv_timeout(limit.saturating_sub(last.elapsed())) {
            Ok(at) => last = at,
            Err(RecvTimeoutError::Disconnected) => return,
            Err(RecvTimeoutError::Timeout) => {
                if last.elapsed() >= limit {
                    break;
                }
            }
        }
    }
    on_stall();
}

pub struct Watchdog {
    platform: SharedPlatform,
    guard: Option<StallGuard>,
}

impl Watchdog {
    #[must_use]
    pub fn start(platform: SharedPlatform, limit: Duration, on_stall: OnStall) -> Watchdog {
        let guard =
            (!platform.capabilities().service_watchdog).then(|| StallGuard::start(limit, on_stall));
        Watchdog { platform, guard }
    }

    #[must_use]
    pub fn unguarded(platform: SharedPlatform) -> Watchdog {
        Watchdog {
            platform,
            guard: None,
        }
    }

    pub fn ready(&self) {
        self.notify(Notice::Ready);
    }

    pub fn alive(&self) {
        if let Some(guard) = &self.guard {
            guard.feed();
        }
        self.notify(Notice::Alive);
    }

    pub fn stopping(&self) {
        self.notify(Notice::Stopping);
    }

    fn notify(&self, notice: Notice) {
        if let Err(error) = self.platform.service_notify(notice) {
            tracing::warn!("teamd could not notify the service manager: {error}");
        }
    }
}

pub fn stop_stalled_teamd() {
    tracing::error!(
        "teamd's stall guard: no heartbeat mark for {} seconds, so teamd stops for its service manager to start it again",
        LIMIT.as_secs()
    );
    if let Err(error) = kill_process(getpid(), Signal::TERM) {
        tracing::error!("teamd's stall guard could not send SIGTERM: {error}");
    }
    thread::sleep(STOP_GRACE);
    let status = Class::Bug.exit_code();
    tracing::error!(
        "teamd did not stop within {} seconds of its stall guard's SIGTERM, so it exits {status}",
        STOP_GRACE.as_secs()
    );
    process::exit(status.into());
}
