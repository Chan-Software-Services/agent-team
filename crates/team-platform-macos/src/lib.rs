#![forbid(unsafe_code)]
#![cfg(target_os = "macos")]

pub mod launchd;

use std::env;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::ExitStatus;
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use rustix::fs::fcntl_fullfsync;
use rustix::io::Errno;
use rustix::process::{Pid, kill_process_group};
use team_model::error::{Error, FileAction, PlatformReason, Reason};
use team_platform::files::{self, FileIdentity, unavailable};
use team_platform::service::{check_name, definition_is_current};
use team_platform::{
    Capabilities, Child, Environment, FileState, Listener, LockGuard, Notice, Peer, Platform,
    ProcessSpec, STOP_LIMIT, ServiceSpec, ServiceStatus, Signal, UnixStream, lock, process, socket,
};

use crate::launchd::{Job, LIMIT};

pub const SOCKET_PATH_MAX: usize = 103;

const LAUNCHCTL: &str = "launchctl";
const PS: &str = "ps";
const LSOF: &str = "/usr/sbin/lsof";
const ANCESTRY_PS: &str = "/bin/ps";
const BOOTOUT_POLL: Duration = Duration::from_millis(100);
const BOOTOUT_BOUND: Duration = STOP_LIMIT.saturating_add(LIMIT);
const BOOTSTRAP_TRIES: u32 = 3;
const BOOTSTRAP_PAUSE: Duration = Duration::from_secs(1);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MacPlatform {
    environment: Environment,
    launchctl: PathBuf,
    ps: PathBuf,
    lsof: PathBuf,
    bootout_bound: Duration,
}

impl MacPlatform {
    #[must_use]
    pub fn new(environment: Environment) -> Self {
        Self {
            environment,
            launchctl: PathBuf::from(LAUNCHCTL),
            ps: PathBuf::from(PS),
            lsof: PathBuf::from(LSOF),
            bootout_bound: BOOTOUT_BOUND,
        }
    }

    pub fn from_process() -> Result<Self, Error> {
        let home = env::var_os("HOME")
            .filter(|home| !home.is_empty())
            .map(PathBuf::from)
            .ok_or_else(|| Error::from(PlatformReason::HomeUnset))?;
        Ok(Self::new(Environment {
            home,
            team_home: env::var_os("TEAM_HOME"),
            runtime: None,
            temp: env::var_os("TMPDIR")
                .filter(|temp| !temp.is_empty())
                .map(PathBuf::from),
            search_path: env::var_os("PATH"),
        }))
    }

    #[must_use]
    pub fn environment(&self) -> &Environment {
        &self.environment
    }

    #[must_use]
    pub fn gui_domain_answers(&self) -> bool {
        self.launchctl(&["print", &domain()]).is_ok()
    }

    fn plist_path(&self, name: &str) -> Result<PathBuf, Error> {
        check_name(name)?;
        Ok(launchd::agents_directory(&self.environment.home).join(format!("{name}.plist")))
    }

    fn installed_plist(&self, name: &str) -> Result<PathBuf, Error> {
        let path = self.plist_path(name)?;
        if path.exists() {
            Ok(path)
        } else {
            Err(Error::from(PlatformReason::ServiceNotInstalled(
                name.to_owned(),
            )))
        }
    }

    fn run(
        &self,
        program: &Path,
        args: &[&str],
        environment: &[(&str, &str)],
    ) -> Result<launchd::Ran, Error> {
        launchd::run(self, program, args, environment, LIMIT)
    }

    fn launchctl(&self, args: &[&str]) -> Result<String, Error> {
        launchd::checked(self.run(&self.launchctl, args, &[])?)
    }

    fn job(&self, name: &str) -> Result<Job, Error> {
        let ran = self.run(&self.launchctl, &["print", &target(name)], &[])?;
        if ran.status.success() {
            return Ok(launchd::parse_print(&ran.stdout));
        }
        if launchd::not_found(ran.status.code(), &format!("{}{}", ran.stderr, ran.stdout)) {
            return Ok(Job::NotLoaded);
        }
        Err(ran.failed())
    }

    fn bootstrap(&self, plist: &Path) -> Result<(), Error> {
        let plist = plist.to_str().ok_or_else(|| {
            Error::from(PlatformReason::PlistUnwritable(
                plist.to_string_lossy().into_owned(),
            ))
        })?;
        self.launchctl(&["bootstrap", &domain(), plist]).map(drop)
    }

    fn bootout(&self, name: &str) -> Result<(), Error> {
        if self.job(name)? == Job::NotLoaded {
            return Ok(());
        }
        let target = target(name);
        let deadline = Instant::now() + self.bootout_bound;
        let ran = launchd::run(
            self,
            &self.launchctl,
            &["bootout", &target],
            &[],
            deadline.saturating_duration_since(Instant::now()),
        );
        match ran {
            Ok(ran) => launchd::checked(ran).map(drop)?,
            Err(error)
                if matches!(
                    error.reason,
                    Reason::Platform(PlatformReason::CommandTimedOut { .. })
                ) => {}
            Err(error) => return Err(error),
        }
        while self.job(name)? != Job::NotLoaded {
            if Instant::now() >= deadline {
                return Err(Error::from(PlatformReason::ServiceCommandFailed {
                    command: format!("launchctl bootout {target}"),
                    cause: format!(
                        "the job was still loaded after {}s",
                        self.bootout_bound.as_secs()
                    ),
                }));
            }
            thread::sleep(BOOTOUT_POLL);
        }
        Ok(())
    }

    fn reload(&self, name: &str, plist: &Path) -> Result<(), Error> {
        self.bootout(name)?;
        for _ in 1..BOOTSTRAP_TRIES {
            if self.bootstrap(plist).is_ok() {
                return Ok(());
            }
            thread::sleep(BOOTSTRAP_PAUSE);
        }
        self.bootstrap(plist)
    }

    fn running_program(&self, pid: u32) -> Option<FileIdentity> {
        let pid = pid.to_string();
        let ran = self
            .run(
                &self.lsof,
                &["-n", "-P", "-w", "-a", "-p", &pid, "-d", "txt", "-F", "Di"],
                &[("LC_ALL", "C")],
            )
            .ok()?;
        ran.status
            .success()
            .then(|| launchd::parse_lsof_program(&ran.stdout))
            .flatten()
    }

    fn started_at(&self, pid: u32) -> Result<Option<SystemTime>, Error> {
        let pid = pid.to_string();
        let ran = self.run(
            &self.ps,
            &["-o", "lstart=", "-p", &pid],
            &[("LC_ALL", "C"), ("TZ", "UTC0")],
        )?;
        Ok(ran
            .status
            .success()
            .then(|| launchd::parse_lstart(&ran.stdout))
            .flatten())
    }
}

fn uid() -> u32 {
    rustix::process::getuid().as_raw()
}

fn domain() -> String {
    format!("gui/{}", uid())
}

fn target(name: &str) -> String {
    format!("gui/{}/{name}", uid())
}

fn signal_number(signal: Signal) -> rustix::process::Signal {
    match signal {
        Signal::Hangup => rustix::process::Signal::HUP,
        Signal::Interrupt => rustix::process::Signal::INT,
        Signal::Terminate => rustix::process::Signal::TERM,
        Signal::Kill => rustix::process::Signal::KILL,
    }
}

fn full_sync(file: &File, action: FileAction, path: &Path) -> Result<(), Error> {
    fcntl_fullfsync(file).map_err(|errno| unavailable(action, path, &io::Error::from(errno)))
}

fn sync_directory_of(path: &Path) -> Result<(), Error> {
    let directory = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        Some(_) | None => Path::new("."),
    };
    let opened =
        File::open(directory).map_err(|error| unavailable(FileAction::Replace, path, &error))?;
    full_sync(&opened, FileAction::Replace, path)
}

fn replace(path: &Path, bytes: &[u8], mode: Option<u32>) -> Result<(), Error> {
    let temporary = files::write_temporary_beside(path, bytes, mode)?;
    let synced = File::open(&temporary)
        .map_err(|error| unavailable(FileAction::Replace, path, &error))
        .and_then(|file| full_sync(&file, FileAction::Replace, path));
    if let Err(error) = synced {
        let _ = fs::remove_file(&temporary);
        return Err(error);
    }
    files::rename_over(&temporary, path)?;
    sync_directory_of(path)
}

impl Platform for MacPlatform {
    fn team_home(&self) -> Result<PathBuf, Error> {
        self.environment.team_home()
    }

    fn machine(&self) -> Result<String, Error> {
        self.environment.machine()
    }

    fn config_dir(&self) -> PathBuf {
        self.environment.config_dir()
    }

    fn state_dir(&self) -> PathBuf {
        self.environment.state_dir()
    }

    fn data_dir(&self) -> PathBuf {
        self.environment.data_dir()
    }

    fn runtime_dir(&self) -> PathBuf {
        self.environment.runtime_dir()
    }

    fn temp_dir(&self) -> PathBuf {
        self.environment.temp_dir()
    }

    fn find_program(&self, name: &str) -> Option<PathBuf> {
        self.environment.find_program(name)
    }

    fn lock_exclusive(&self, path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error> {
        lock::exclusive(path, wait)
    }

    fn append_line(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.append_lines(path, &[bytes])
    }

    fn append_lines(&self, path: &Path, lines: &[&[u8]]) -> Result<(), Error> {
        let joined = files::lines(path, lines)?;
        if joined.is_empty() {
            return Ok(());
        }
        let mut file = files::open_append(path)?;
        file.write_all(&joined)
            .map_err(|error| unavailable(FileAction::Append, path, &error))?;
        full_sync(&file, FileAction::Append, path)
    }

    fn read(&self, path: &Path) -> Result<Option<Vec<u8>>, Error> {
        files::read(path)
    }

    fn read_tail(&self, path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error> {
        files::read_tail(path, max)
    }

    fn read_from(
        &self,
        path: &Path,
        from: u64,
        take: &mut dyn FnMut(&[u8]),
    ) -> Result<Option<FileState>, Error> {
        files::read_from(path, from, take)
    }

    fn replace_atomically(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        replace(path, bytes, None)
    }

    fn file_state(&self, path: &Path) -> Result<Option<FileState>, Error> {
        files::state(path)
    }

    fn real_path(&self, path: &Path) -> Result<Option<PathBuf>, Error> {
        files::real(path)
    }

    fn files_in(&self, directory: &Path) -> Result<Vec<PathBuf>, Error> {
        files::files_in(directory)
    }

    fn directories_in(&self, directory: &Path) -> Result<Vec<PathBuf>, Error> {
        files::directories_in(directory)
    }

    fn remove(&self, path: &Path) -> Result<(), Error> {
        files::remove(path)
    }

    fn create_dir_all(&self, path: &Path) -> Result<(), Error> {
        files::create_dir_all(path)
    }

    fn make_private(&self, path: &Path) -> Result<(), Error> {
        files::make_private(path)
    }

    fn replace_private(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        replace(path, bytes, Some(files::PRIVATE_FILE_MODE))
    }

    fn capabilities(&self) -> Capabilities {
        Capabilities {
            service_survives_logout: false,
            service_watchdog: false,
            service_command_goes_on: false,
            ..Capabilities::ALL
        }
    }

    fn service_install(&self, spec: &ServiceSpec) -> Result<(), Error> {
        let state = self.state_dir();
        let text = launchd::plist(spec, &state)?;
        let path = self.plist_path(&spec.name)?;
        let agents = launchd::agents_directory(&self.environment.home);
        for directory in [&agents, &state] {
            fs::create_dir_all(directory)
                .map_err(|error| unavailable(FileAction::CreateDirectory, directory, &error))?;
        }
        self.replace_atomically(&path, text.as_bytes())
    }

    fn service_uninstall(&self, name: &str) -> Result<(), Error> {
        let path = self.plist_path(name)?;
        if !path.exists() {
            return Ok(());
        }
        self.bootout(name)?;
        let [out, err] = launchd::logs(&self.state_dir(), name);
        for path in [path, out, err] {
            match fs::remove_file(&path) {
                Ok(()) => {}
                Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                Err(error) => return Err(unavailable(FileAction::Remove, &path, &error)),
            }
        }
        Ok(())
    }

    fn service_start(&self, name: &str) -> Result<(), Error> {
        let path = self.installed_plist(name)?;
        match self.job(name)? {
            Job::NotLoaded => self.bootstrap(&path),
            Job::Loaded { pid: Some(_), .. } => Ok(()),
            Job::Loaded { pid: None, .. } => self.reload(name, &path),
        }
    }

    fn service_stop(&self, name: &str) -> Result<(), Error> {
        self.installed_plist(name)?;
        self.bootout(name)
    }

    fn service_restart(&self, name: &str) -> Result<(), Error> {
        let path = self.installed_plist(name)?;
        match self.job(name)? {
            Job::NotLoaded => self.bootstrap(&path),
            Job::Loaded { .. } => self.reload(name, &path),
        }
    }

    fn service_status(&self, name: &str) -> Result<ServiceStatus, Error> {
        if !self.plist_path(name)?.exists() {
            return Ok(ServiceStatus::NOT_INSTALLED);
        }
        let installed = ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        };
        let Job::Loaded { pid: Some(pid), .. } = self.job(name)? else {
            return Ok(installed);
        };
        Ok(ServiceStatus {
            active: true,
            main_pid: Some(pid),
            since: self.started_at(pid)?,
            program: self.running_program(pid),
            ..installed
        })
    }

    fn service_matches(&self, spec: &ServiceSpec) -> Result<bool, Error> {
        let path = self.plist_path(&spec.name)?;
        let wanted = launchd::plist(spec, &self.state_dir())?;
        if !definition_is_current(&path, wanted.as_bytes(), || self.service_status(&spec.name))? {
            return Ok(false);
        }
        Ok(match self.job(&spec.name)? {
            Job::Loaded {
                pid: Some(_),
                definition,
            } => definition == launchd::definition(&wanted),
            Job::Loaded { pid: None, .. } | Job::NotLoaded => true,
        })
    }

    fn service_environment(&self, name: &str) -> Result<Option<Vec<(String, String)>>, Error> {
        let path = self.plist_path(name)?;
        Ok(self
            .read(&path)?
            .map(|text| launchd::environment(&String::from_utf8_lossy(&text))))
    }

    fn service_notify(&self, _notice: Notice) -> Result<(), Error> {
        Ok(())
    }

    fn socket_path_max(&self) -> usize {
        SOCKET_PATH_MAX
    }

    fn listen(&self, path: &Path) -> Result<Listener, Error> {
        socket::listen(path, self.socket_path_max())
    }

    fn peer(&self, stream: &UnixStream) -> Result<Peer, Error> {
        socket::peer(stream)
    }

    fn ancestry(&self, pid: u32) -> Result<Vec<u32>, Error> {
        process::walk(pid, |at| {
            process::parent_listed_by(Path::new(ANCESTRY_PS), at)
        })
    }

    fn process_started(&self, pid: u32) -> Result<Option<String>, Error> {
        process::start_listed_by(Path::new(ANCESTRY_PS), pid, LIMIT)
    }

    fn bound_sockets(&self, pid: u32, limit: Duration) -> Result<Vec<PathBuf>, Error> {
        let ran = launchd::run(
            self,
            &self.lsof,
            &[
                "-n",
                "-P",
                "-w",
                "-a",
                "-p",
                &pid.to_string(),
                "-U",
                "-F",
                "n",
            ],
            &[("LC_ALL", "C")],
            limit.min(LIMIT),
        )
        .map_err(|error| process::sockets_unreadable(pid, &error.to_string()))?;
        if ran.status.success() || (ran.stdout.is_empty() && ran.stderr.is_empty()) {
            return Ok(launchd::parse_lsof_sockets(&ran.stdout));
        }
        Err(process::sockets_unreadable(pid, &ran.failed().to_string()))
    }

    fn spawn(&self, spec: &ProcessSpec) -> Result<Child, Error> {
        process::spawn_alone(spec)
    }

    fn signal(&self, child: &Child, signal: Signal) -> Result<(), Error> {
        let Some(group) = child.group() else {
            return Ok(());
        };
        let failed = |cause: String| {
            Error::from(PlatformReason::SignalFailed {
                group,
                signal: signal.name().to_owned(),
                cause,
            })
        };
        let pid = i32::try_from(group)
            .ok()
            .and_then(Pid::from_raw)
            .ok_or_else(|| failed("it is not a process id".to_owned()))?;
        match kill_process_group(pid, signal_number(signal)) {
            Ok(()) => Ok(()),
            Err(errno) if group_has_ended(errno) => Ok(()),
            Err(errno) => Err(failed(errno.to_string())),
        }
    }

    fn wait(&self, child: &mut Child, timeout: Duration) -> Result<Option<ExitStatus>, Error> {
        process::wait(child, timeout)
    }

    fn reap(&self, child: Child) -> Result<ExitStatus, Error> {
        process::reap(child)
    }
}

fn group_has_ended(errno: Errno) -> bool {
    matches!(errno, Errno::SRCH | Errno::PERM)
}

#[cfg(test)]
mod tests;
