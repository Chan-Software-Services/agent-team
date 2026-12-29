#![forbid(unsafe_code)]
#![cfg(target_os = "linux")]

pub mod systemd;

use std::env;
use std::ffi::OsString;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::ExitStatus;
use std::time::Duration;

use rustix::io::Errno;
use rustix::process::{Pid, kill_process_group};
use team_model::error::{Error, FileAction, PlatformReason};
use team_platform::files::{self, FileIdentity, unavailable};
use team_platform::service::{check_name, definition_is_current};
use team_platform::{
    Capabilities, Child, Environment, FileState, Listener, LockGuard, Notice, Peer, Platform,
    ProcessSpec, ServiceSpec, ServiceStatus, Signal, UnixStream, lock, process, socket,
};

const LINGER: &str = "/var/lib/systemd/linger";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LinuxPlatform {
    environment: Environment,
    notify_socket: Option<OsString>,
    systemctl: PathBuf,
}

#[must_use]
pub fn running_program(pid: u32) -> Option<FileIdentity> {
    FileIdentity::of(&Path::new("/proc").join(pid.to_string()).join("exe"))
}

impl LinuxPlatform {
    #[must_use]
    pub fn new(environment: Environment) -> Self {
        Self {
            environment,
            notify_socket: None,
            systemctl: PathBuf::from("systemctl"),
        }
    }

    #[must_use]
    pub fn with_notify_socket(mut self, socket: impl Into<OsString>) -> Self {
        self.notify_socket = Some(socket.into());
        self
    }

    #[must_use]
    pub fn with_systemctl(mut self, program: impl Into<PathBuf>) -> Self {
        self.systemctl = program.into();
        self
    }

    #[must_use]
    pub fn user_manager_answers(&self) -> bool {
        self.run_systemctl(&["show", "-p", "Version"]).is_ok()
    }

    fn run_systemctl(&self, args: &[&str]) -> Result<String, Error> {
        systemd::systemctl(self, &self.systemctl, args)
    }

    pub fn from_process() -> Result<Self, Error> {
        let home = env::var_os("HOME")
            .filter(|home| !home.is_empty())
            .map(PathBuf::from)
            .ok_or_else(|| Error::from(PlatformReason::HomeUnset))?;
        let platform = Self::new(Environment {
            home,
            team_home: env::var_os("TEAM_HOME"),
            runtime: env::var_os("XDG_RUNTIME_DIR")
                .filter(|runtime| !runtime.is_empty())
                .map(PathBuf::from),
            temp: env::var_os("TMPDIR")
                .filter(|temp| !temp.is_empty())
                .map(PathBuf::from),
            search_path: env::var_os("PATH"),
        });
        Ok(match env::var_os("NOTIFY_SOCKET") {
            Some(socket) if !socket.is_empty() => platform.with_notify_socket(socket),
            _ => platform,
        })
    }

    #[must_use]
    pub fn environment(&self) -> &Environment {
        &self.environment
    }

    fn unit(&self, name: &str) -> Result<PathBuf, Error> {
        check_name(name)?;
        Ok(systemd::unit_directory(&self.environment.home).join(format!("{name}.service")))
    }

    fn installed_unit(&self, name: &str) -> Result<String, Error> {
        if self.unit(name)?.exists() {
            Ok(format!("{name}.service"))
        } else {
            Err(Error::from(PlatformReason::ServiceNotInstalled(
                name.to_owned(),
            )))
        }
    }
}

fn user_name() -> Option<String> {
    let uid = rustix::process::getuid().as_raw();
    fs::read_to_string("/etc/passwd")
        .ok()
        .and_then(|passwd| {
            passwd.lines().find_map(|line| {
                let mut fields = line.split(':');
                let name = fields.next()?;
                let id: u32 = fields.nth(1)?.parse().ok()?;
                (id == uid).then(|| name.to_owned())
            })
        })
        .or_else(|| env::var("USER").ok().filter(|user| !user.is_empty()))
}

fn lingers() -> bool {
    user_name().is_some_and(|user| Path::new(LINGER).join(user).exists())
}

fn signal_number(signal: Signal) -> rustix::process::Signal {
    match signal {
        Signal::Hangup => rustix::process::Signal::HUP,
        Signal::Interrupt => rustix::process::Signal::INT,
        Signal::Terminate => rustix::process::Signal::TERM,
        Signal::Kill => rustix::process::Signal::KILL,
    }
}

fn sync_directory_of(path: &Path) -> Result<(), Error> {
    let directory = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        Some(_) | None => Path::new("."),
    };
    File::open(directory)
        .and_then(|directory| directory.sync_all())
        .map_err(|error| unavailable(FileAction::Replace, path, &error))
}

fn replace(path: &Path, bytes: &[u8], mode: Option<u32>) -> Result<(), Error> {
    let temporary = files::write_temporary_beside(path, bytes, mode)?;
    files::rename_over(&temporary, path)?;
    sync_directory_of(path)
}

impl Platform for LinuxPlatform {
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
            .and_then(|()| file.sync_data())
            .map_err(|error| unavailable(FileAction::Append, path, &error))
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
            service_survives_logout: lingers(),
            ..Capabilities::ALL
        }
    }

    fn service_install(&self, spec: &ServiceSpec) -> Result<(), Error> {
        let text = systemd::unit_file(spec)?;
        let path = self.unit(&spec.name)?;
        let directory = systemd::unit_directory(&self.environment.home);
        fs::create_dir_all(&directory)
            .map_err(|error| unavailable(FileAction::CreateDirectory, &directory, &error))?;
        self.replace_atomically(&path, text.as_bytes())?;
        self.run_systemctl(&["daemon-reload"])?;
        self.run_systemctl(&["enable", &format!("{}.service", spec.name)])
            .map(drop)
    }

    fn service_uninstall(&self, name: &str) -> Result<(), Error> {
        let path = self.unit(name)?;
        if !path.exists() {
            return Ok(());
        }
        self.run_systemctl(&["disable", "--now", &format!("{name}.service")])?;
        fs::remove_file(&path).map_err(|error| unavailable(FileAction::Remove, &path, &error))?;
        self.run_systemctl(&["daemon-reload"]).map(drop)
    }

    fn service_start(&self, name: &str) -> Result<(), Error> {
        self.run_systemctl(&["start", &self.installed_unit(name)?])
            .map(drop)
    }

    fn service_stop(&self, name: &str) -> Result<(), Error> {
        self.run_systemctl(&["stop", &self.installed_unit(name)?])
            .map(drop)
    }

    fn service_restart(&self, name: &str) -> Result<(), Error> {
        self.run_systemctl(&["restart", &self.installed_unit(name)?])
            .map(drop)
    }

    fn service_status(&self, name: &str) -> Result<ServiceStatus, Error> {
        if !self.unit(name)?.exists() {
            return Ok(ServiceStatus::NOT_INSTALLED);
        }
        let status = systemd::status(self, &self.systemctl, &format!("{name}.service"))?;
        Ok(ServiceStatus {
            program: status
                .main_pid
                .filter(|_| status.active)
                .and_then(running_program),
            ..status
        })
    }

    fn service_matches(&self, spec: &ServiceSpec) -> Result<bool, Error> {
        let path = self.unit(&spec.name)?;
        let wanted = systemd::unit_file(spec)?;
        if !definition_is_current(&path, wanted.as_bytes(), || self.service_status(&spec.name))? {
            return Ok(false);
        }
        systemd::reloaded_and_enabled(self, &self.systemctl, &format!("{}.service", spec.name))
    }

    fn service_environment(&self, name: &str) -> Result<Option<Vec<(String, String)>>, Error> {
        let path = self.unit(name)?;
        Ok(self
            .read(&path)?
            .map(|text| systemd::environment(&String::from_utf8_lossy(&text))))
    }

    fn service_notify(&self, notice: Notice) -> Result<(), Error> {
        match &self.notify_socket {
            Some(socket) => systemd::notify(socket, notice),
            None => Ok(()),
        }
    }

    fn socket_path_max(&self) -> usize {
        socket::LINUX_SOCKET_PATH_MAX
    }

    fn listen(&self, path: &Path) -> Result<Listener, Error> {
        socket::listen(path, self.socket_path_max())
    }

    fn peer(&self, stream: &UnixStream) -> Result<Peer, Error> {
        socket::peer(stream)
    }

    fn ancestry(&self, pid: u32) -> Result<Vec<u32>, Error> {
        process::walk(pid, parent_of)
    }

    fn process_started(&self, pid: u32) -> Result<Option<String>, Error> {
        started(pid)
    }

    fn bound_sockets(&self, pid: u32, _limit: Duration) -> Result<Vec<PathBuf>, Error> {
        let unreadable = |cause: String| process::sockets_unreadable(pid, &cause);
        let table = fs::read_to_string(UNIX_TABLE)
            .map_err(|error| unreadable(format!("{UNIX_TABLE}: {error}")))?;
        let descriptors = format!("/proc/{pid}/fd");
        let held = fs::read_dir(&descriptors)
            .map_err(|error| unreadable(format!("{descriptors}: {error}")))?
            .filter_map(Result::ok)
            .filter_map(|entry| fs::read_link(entry.path()).ok())
            .filter_map(|target| socket_inode(&target.to_string_lossy()))
            .collect::<Vec<_>>();
        Ok(sockets_held(&table, &held))
    }

    fn spawn(&self, spec: &ProcessSpec) -> Result<Child, Error> {
        process::spawn(spec)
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
            Ok(()) | Err(Errno::SRCH) => Ok(()),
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

const UNIX_TABLE: &str = "/proc/net/unix";
const BOOT_ID: &str = "/proc/sys/kernel/random/boot_id";

#[must_use]
pub fn socket_inode(link: &str) -> Option<u64> {
    link.strip_prefix("socket:[")?
        .strip_suffix(']')?
        .parse()
        .ok()
}

#[must_use]
pub fn sockets_held(table: &str, inodes: &[u64]) -> Vec<PathBuf> {
    let mut found: Vec<PathBuf> = table
        .lines()
        .skip(1)
        .filter_map(|line| {
            let mut rest = line.trim_start();
            let mut field = "";
            for _ in 0..7 {
                let (this, after) = rest.split_once(char::is_whitespace)?;
                field = this;
                rest = after.trim_start();
            }
            let inode: u64 = field.parse().ok()?;
            (inodes.contains(&inode) && rest.starts_with('/')).then(|| PathBuf::from(rest))
        })
        .collect();
    found.sort();
    found.dedup();
    found
}

#[must_use]
pub fn parent_in_stat(stat: &str) -> Option<u32> {
    fields_after_name(stat)?.nth(1)?.parse().ok()
}

fn fields_after_name(stat: &str) -> Option<std::str::SplitWhitespace<'_>> {
    let (_, after) = stat.rsplit_once(')')?;
    Some(after.split_whitespace())
}

fn state_and_start_in_stat(stat: &str) -> Option<(&str, &str)> {
    let mut fields = fields_after_name(stat)?;
    let state = fields.next()?;
    Some((state, fields.nth(18)?))
}

fn started(pid: u32) -> Result<Option<String>, Error> {
    let unreadable = |cause: String| process::start_unreadable(pid, &cause);
    let path = format!("/proc/{pid}/stat");
    let stat = match fs::read_to_string(&path) {
        Ok(stat) => stat,
        Err(error)
            if error.kind() == io::ErrorKind::NotFound
                || error.raw_os_error() == Some(Errno::SRCH.raw_os_error()) =>
        {
            return Ok(None);
        }
        Err(error) => return Err(unreadable(error.to_string())),
    };
    let (state, start) = state_and_start_in_stat(&stat)
        .ok_or_else(|| unreadable(format!("{path} holds no start time")))?;
    if matches!(state, "Z" | "X") {
        return Ok(None);
    }
    let boot = fs::read_to_string(BOOT_ID).map_err(|error| unreadable(error.to_string()))?;
    Ok(Some(format!("{} {start}", boot.trim())))
}

fn parent_of(pid: u32) -> Result<Option<u32>, Error> {
    let path = format!("/proc/{pid}/stat");
    let stat = fs::read_to_string(&path)
        .map_err(|error| process::ancestry_unreadable(pid, &error.to_string()))?;
    parent_in_stat(&stat)
        .map(Some)
        .ok_or_else(|| process::ancestry_unreadable(pid, &format!("{path} holds no parent pid")))
}
