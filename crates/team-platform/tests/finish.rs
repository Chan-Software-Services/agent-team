#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

use std::ffi::OsStr;
use std::process::Command;
use std::time::{Duration, Instant};

use team_model::error::{Class, Error, PlatformReason};
use team_platform::fake::FakePlatform;
use team_platform::process;
use team_platform::{Finished, Platform, ProcessSpec, Signal};

fn signal_failed(group: u32, signal: Signal) -> Error {
    Error::from(PlatformReason::SignalFailed {
        group,
        signal: signal.name().to_owned(),
        cause: "Operation not permitted (os error 1)".to_owned(),
    })
}

fn wait_failed(pid: u32) -> Error {
    Error::from(PlatformReason::WaitFailed {
        pid,
        cause: "No child processes (os error 10)".to_owned(),
    })
}

fn exists(pid: u32) -> bool {
    Command::new("kill")
        .args(["-0", &pid.to_string()])
        .output()
        .expect("kill runs")
        .status
        .success()
}

fn finish_failing(script: impl FnOnce(&FakePlatform)) -> (u32, Result<Finished, Error>, Duration) {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = FakePlatform::new(root.path()).expect("the fake");
    script(&platform);
    let child = platform
        .spawn(&ProcessSpec::new("sleep").args(["30"]))
        .expect("a sleeping child");
    let pid = child.id();
    assert!(exists(pid), "the child runs before finish");
    let started = Instant::now();
    let finished = platform.finish(child, Some(Duration::from_millis(100)));
    (pid, finished, started.elapsed())
}

#[test]
fn a_finish_whose_signal_fails_gives_that_error_and_kills_the_child_itself() {
    let (pid, finished, took) = finish_failing(FakePlatform::fail_signals);
    assert_eq!(
        finished.expect_err("the signal's failure"),
        signal_failed(pid, Signal::Terminate)
    );
    assert!(!exists(pid), "the child {pid} is killed and reaped");
    assert!(took < Duration::from_secs(5), "{took:?}");
}

#[test]
fn a_finish_whose_wait_fails_gives_that_error_and_kills_the_child() {
    let (pid, finished, took) = finish_failing(FakePlatform::fail_waits);
    let failure = finished.expect_err("the wait's failure");
    assert_eq!(failure.class, Class::Unavailable);
    assert_eq!(failure, wait_failed(pid));
    assert!(!exists(pid), "the child {pid} is killed and reaped");
    assert!(took < Duration::from_secs(5), "{took:?}");
}

#[test]
fn a_start_read_whose_ps_does_not_end_is_a_failed_read_within_its_limit() {
    let root = tempfile::tempdir().expect("a root");
    let ps = root.path().join("ps");
    let written = Command::new("/bin/sh")
        .args([
            "-c",
            "printf '#!/bin/sh\\nexec sleep 30\\n' >\"$1\" && chmod 755 \"$1\"",
        ])
        .args([OsStr::new("sh"), ps.as_os_str()])
        .status()
        .expect("the script is written");
    assert!(written.success());
    let started = Instant::now();
    let refused = process::start_listed_by(&ps, 1, Duration::from_millis(200))
        .expect_err("a ps that does not end");
    let took = started.elapsed();
    assert!(took < Duration::from_secs(10), "{took:?}");
    assert_eq!(refused.class, Class::Unavailable);
    assert!(
        refused
            .to_string()
            .contains("when process 1 started could not be read"),
        "{refused}"
    );
}
