#![cfg(test)]

use std::sync::Arc;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, TryRecvError};
use std::thread;
use std::time::{Duration, Instant};

use team_platform::fake::{FakePlatform, Operation};
use team_platform::{Capabilities, Notice};
use teamd::watchdog::{self, OnStall, StallGuard, Watchdog};
use tempfile::TempDir;

const LIMIT: Duration = Duration::from_millis(200);
const FEED_EVERY: Duration = Duration::from_millis(50);
const FED_FOR: Duration = Duration::from_millis(600);
const STALL_WITHIN: Duration = Duration::from_millis(600);

fn on_stall() -> (OnStall, Receiver<Instant>) {
    let (stalled, stalls) = mpsc::channel();
    let call = Box::new(move || {
        let _ignored = stalled.send(Instant::now());
    });
    (call, stalls)
}

fn keep_feeding(stalls: &Receiver<Instant>, feed: impl Fn()) -> Instant {
    let start = Instant::now();
    loop {
        let fed = Instant::now();
        feed();
        if start.elapsed() >= FED_FOR {
            assert_eq!(stalls.try_recv(), Err(TryRecvError::Empty), "no stall");
            return fed;
        }
        thread::sleep(FEED_EVERY);
    }
}

fn stalls_once(stalls: &Receiver<Instant>, last_feed: Instant) {
    let stalled = stalls
        .recv_timeout(STALL_WITHIN.saturating_sub(last_feed.elapsed()))
        .expect("a stall within 600 ms of the last feed");
    let quiet = stalled.duration_since(last_feed);
    assert!(quiet >= LIMIT, "a stall {quiet:?} after the last feed");
    assert_eq!(
        stalls.recv_timeout(STALL_WITHIN),
        Err(RecvTimeoutError::Disconnected),
        "one stall alone"
    );
}

fn fake(service_watchdog: bool) -> (TempDir, Arc<FakePlatform>) {
    let root = tempfile::tempdir().expect("a root");
    let platform = FakePlatform::new(root.path()).expect("the fake platform");
    platform.set_capabilities(Capabilities {
        service_watchdog,
        ..Capabilities::ALL
    });
    (root, Arc::new(platform))
}

fn notices(platform: &FakePlatform) -> Vec<Notice> {
    platform
        .operations()
        .into_iter()
        .filter_map(|operation| {
            if let Operation::ServiceNotify { notice } = operation {
                Some(notice)
            } else {
                None
            }
        })
        .collect()
}

#[test]
fn the_limit_is_fifteen_minutes() {
    assert_eq!(watchdog::LIMIT, Duration::from_secs(900));
}

#[test]
fn a_fed_stall_guard_stays_quiet_and_calls_once_when_the_feeds_stop() {
    let (call, stalls) = on_stall();
    let guard = StallGuard::start(LIMIT, call);
    let last = keep_feeding(&stalls, || guard.feed());
    stalls_once(&stalls, last);
}

#[test]
fn a_stall_guard_never_fed_calls_once_a_limit_after_its_start() {
    let started = Instant::now();
    let (call, stalls) = on_stall();
    let _guard = StallGuard::start(LIMIT, call);
    stalls_once(&stalls, started);
}

#[test]
fn a_dropped_stall_guard_never_calls() {
    let (call, stalls) = on_stall();
    drop(StallGuard::start(LIMIT, call));
    assert_eq!(
        stalls.recv_timeout(STALL_WITHIN),
        Err(RecvTimeoutError::Disconnected)
    );
}

#[test]
fn under_a_service_watchdog_each_notice_is_sent_and_no_stall_guard_runs() {
    let (_root, platform) = fake(true);
    let (call, stalls) = on_stall();
    let watchdog = Watchdog::start(platform.clone(), LIMIT, call);
    watchdog.ready();
    watchdog.alive();
    watchdog.stopping();
    assert!(stalls.recv_timeout(STALL_WITHIN).is_err(), "no stall");
    assert_eq!(
        notices(&platform),
        [Notice::Ready, Notice::Alive, Notice::Stopping]
    );
}

#[test]
fn with_no_service_watchdog_alive_feeds_a_stall_guard_that_calls_once() {
    let (_root, platform) = fake(false);
    let (call, stalls) = on_stall();
    let watchdog = Watchdog::start(platform.clone(), LIMIT, call);
    watchdog.ready();
    let last = keep_feeding(&stalls, || watchdog.alive());
    stalls_once(&stalls, last);
}

#[test]
fn a_failed_notice_returns_and_alive_still_feeds_the_stall_guard() {
    let (_root, platform) = fake(false);
    platform.fail_service_notify();
    let (call, stalls) = on_stall();
    let watchdog = Watchdog::start(platform.clone(), LIMIT, call);
    watchdog.ready();
    let last = keep_feeding(&stalls, || watchdog.alive());
    watchdog.stopping();
    let sent = notices(&platform);
    assert_eq!(sent.first(), Some(&Notice::Ready));
    assert_eq!(sent.last(), Some(&Notice::Stopping));
    stalls_once(&stalls, last);
}

#[test]
fn an_unguarded_watchdog_sends_each_notice() {
    let (_root, platform) = fake(false);
    let watchdog = Watchdog::unguarded(platform.clone());
    watchdog.ready();
    watchdog.stopping();
    assert_eq!(notices(&platform), [Notice::Ready, Notice::Stopping]);
}
