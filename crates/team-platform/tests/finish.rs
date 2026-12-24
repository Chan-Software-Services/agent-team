#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus};
use std::time::{Duration, Instant};

use team_model::error::{Class, Error, PlatformReason};
use team_platform::fake::FakePlatform;
use team_platform::process;
use team_platform::{
    Capabilities, Child, Listener, LockGuard, Notice, Peer, Platform, ProcessSpec, ServiceSpec,
    ServiceStatus, Signal, UnixStream,
};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Fails {
    Signal,
    Wait,
}

struct Failing {
    inner: FakePlatform,
    fails: Fails,
}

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

impl Platform for Failing {
    fn team_home(&self) -> Result<PathBuf, Error> {
        self.inner.team_home()
    }
    fn machine(&self) -> Result<String, Error> {
        self.inner.machine()
    }
    fn config_dir(&self) -> PathBuf {
        self.inner.config_dir()
    }
    fn state_dir(&self) -> PathBuf {
        self.inner.state_dir()
    }
    fn data_dir(&self) -> PathBuf {
        self.inner.data_dir()
    }
    fn runtime_dir(&self) -> PathBuf {
        self.inner.runtime_dir()
    }
    fn temp_dir(&self) -> PathBuf {
        self.inner.temp_dir()
    }
    fn find_program(&self, name: &str) -> Option<PathBuf> {
        self.inner.find_program(name)
    }
    fn lock_exclusive(&self, path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error> {
        self.inner.lock_exclusive(path, wait)
    }
    fn append_line(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.inner.append_line(path, bytes)
    }
    fn append_lines(&self, path: &Path, lines: &[&[u8]]) -> Result<(), Error> {
        self.inner.append_lines(path, lines)
    }
    fn read(&self, path: &Path) -> Result<Option<Vec<u8>>, Error> {
        self.inner.read(path)
    }
    fn read_tail(&self, path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error> {
        self.inner.read_tail(path, max)
    }
    fn replace_atomically(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.inner.replace_atomically(path, bytes)
    }
    fn file_state(&self, path: &Path) -> Result<Option<team_platform::FileState>, Error> {
        self.inner.file_state(path)
    }
    fn real_path(&self, path: &Path) -> Result<Option<PathBuf>, Error> {
        self.inner.real_path(path)
    }
    fn files_in(&self, directory: &Path) -> Result<Vec<PathBuf>, Error> {
        self.inner.files_in(directory)
    }
    fn directories_in(&self, directory: &Path) -> Result<Vec<PathBuf>, Error> {
        self.inner.directories_in(directory)
    }
    fn remove(&self, path: &Path) -> Result<(), Error> {
        self.inner.remove(path)
    }
    fn create_dir_all(&self, path: &Path) -> Result<(), Error> {
        self.inner.create_dir_all(path)
    }
    fn make_private(&self, path: &Path) -> Result<(), Error> {
        self.inner.make_private(path)
    }
    fn replace_private(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.inner.replace_private(path, bytes)
    }
    fn capabilities(&self) -> Capabilities {
        self.inner.capabilities()
    }
    fn service_install(&self, spec: &ServiceSpec) -> Result<(), Error> {
        self.inner.service_install(spec)
    }
    fn service_uninstall(&self, name: &str) -> Result<(), Error> {
        self.inner.service_uninstall(name)
    }
    fn service_start(&self, name: &str) -> Result<(), Error> {
        self.inner.service_start(name)
    }
    fn service_stop(&self, name: &str) -> Result<(), Error> {
        self.inner.service_stop(name)
    }
    fn service_restart(&self, name: &str) -> Result<(), Error> {
        self.inner.service_restart(name)
    }
    fn service_status(&self, name: &str) -> Result<ServiceStatus, Error> {
        self.inner.service_status(name)
    }
    fn service_matches(&self, spec: &ServiceSpec) -> Result<bool, Error> {
        self.inner.service_matches(spec)
    }
    fn service_environment(&self, name: &str) -> Result<Option<Vec<(String, String)>>, Error> {
        self.inner.service_environment(name)
    }
    fn service_notify(&self, notice: Notice) -> Result<(), Error> {
        self.inner.service_notify(notice)
    }
    fn socket_path_max(&self) -> usize {
        self.inner.socket_path_max()
    }
    fn listen(&self, path: &Path) -> Result<Listener, Error> {
        self.inner.listen(path)
    }
    fn peer(&self, stream: &UnixStream) -> Result<Peer, Error> {
        self.inner.peer(stream)
    }
    fn ancestry(&self, pid: u32) -> Result<Vec<u32>, Error> {
        self.inner.ancestry(pid)
    }
    fn process_started(&self, pid: u32) -> Result<Option<String>, Error> {
        self.inner.process_started(pid)
    }
    fn bound_sockets(&self, pid: u32, limit: Duration) -> Result<Vec<PathBuf>, Error> {
        self.inner.bound_sockets(pid, limit)
    }
    fn spawn(&self, spec: &ProcessSpec) -> Result<Child, Error> {
        self.inner.spawn(spec)
    }
    fn signal(&self, child: &Child, signal: Signal) -> Result<(), Error> {
        if self.fails == Fails::Signal {
            return Err(signal_failed(child.id(), signal));
        }
        self.inner.signal(child, signal)
    }
    fn wait(&self, child: &mut Child, timeout: Duration) -> Result<Option<ExitStatus>, Error> {
        if self.fails == Fails::Wait {
            return Err(wait_failed(child.id()));
        }
        self.inner.wait(child, timeout)
    }
    fn reap(&self, child: Child) -> Result<ExitStatus, Error> {
        self.inner.reap(child)
    }
}

fn exists(pid: u32) -> bool {
    Command::new("kill")
        .args(["-0", &pid.to_string()])
        .output()
        .expect("kill runs")
        .status
        .success()
}

fn finish_failing(fails: Fails) -> (u32, Result<team_platform::Finished, Error>, Duration) {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = Failing {
        inner: FakePlatform::new(root.path()).expect("the fake"),
        fails,
    };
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
    let (pid, finished, took) = finish_failing(Fails::Signal);
    assert_eq!(
        finished.expect_err("the signal's failure"),
        signal_failed(pid, Signal::Terminate)
    );
    assert!(!exists(pid), "the child {pid} is killed and reaped");
    assert!(took < Duration::from_secs(5), "{took:?}");
}

#[test]
fn a_finish_whose_wait_fails_gives_that_error_and_kills_the_child() {
    let (pid, finished, took) = finish_failing(Fails::Wait);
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
