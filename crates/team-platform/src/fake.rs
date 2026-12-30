use std::cell::Cell;
use std::collections::BTreeMap;
use std::env;
use std::ffi::OsString;
use std::io::{self, Write};
use std::mem;
use std::os::unix::process::ExitStatusExt;
use std::path::{Component, Path, PathBuf};
use std::process::{Command, ExitStatus};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::{Duration, SystemTime};

use team_model::error::{Error, FileAction, PlatformReason};

use crate::files::{self, FileIdentity, unavailable};
use crate::service::check_name;
use crate::{
    Capabilities, Child, Environment, FileState, Listener, LockGuard, Notice, Peer, Platform,
    ProcessSpec, ServiceSpec, ServiceStatus, Signal, UnixStream, lock, process, socket,
};

const FIRST_FAKE_PID: u32 = 4_000_000;
const PS: &str = "ps";
const PS_LIMIT: Duration = Duration::from_secs(10);

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Operation {
    TeamHome,
    Machine,
    ConfigDir,
    StateDir,
    DataDir,
    RuntimeDir,
    TempDir,
    FindProgram {
        name: String,
    },
    LockExclusive {
        path: PathBuf,
        wait: Option<Duration>,
    },
    AppendLine {
        path: PathBuf,
        bytes: Vec<u8>,
    },
    AppendLines {
        path: PathBuf,
        lines: Vec<Vec<u8>>,
    },
    Read {
        path: PathBuf,
    },
    ReadTail {
        path: PathBuf,
        max: u64,
    },
    ReadFrom {
        path: PathBuf,
        from: u64,
    },
    ReplaceAtomically {
        path: PathBuf,
        bytes: Vec<u8>,
    },
    FileState {
        path: PathBuf,
    },
    RealPath {
        path: PathBuf,
    },
    FilesIn {
        directory: PathBuf,
    },
    DirectoriesIn {
        directory: PathBuf,
    },
    Remove {
        path: PathBuf,
    },
    CreateDirAll {
        path: PathBuf,
    },
    MakePrivate {
        path: PathBuf,
    },
    ReplacePrivate {
        path: PathBuf,
        bytes: Vec<u8>,
    },
    Capabilities,
    ServiceInstall {
        spec: ServiceSpec,
    },
    ServiceUninstall {
        name: String,
    },
    ServiceStart {
        name: String,
    },
    ServiceStop {
        name: String,
    },
    ServiceRestart {
        name: String,
    },
    ServiceStatus {
        name: String,
    },
    ServiceMatches {
        spec: ServiceSpec,
    },
    ServiceEnvironment {
        name: String,
    },
    ServiceNotify {
        notice: Notice,
    },
    Listen {
        path: PathBuf,
    },
    Peer,
    Ancestry {
        pid: u32,
    },
    ProcessStarted {
        pid: u32,
    },
    BoundSockets {
        pid: u32,
        limit: Duration,
    },
    Spawn {
        spec: ProcessSpec,
    },
    Signal {
        pid: u32,
        signal: Signal,
    },
    Wait {
        pid: u32,
        timeout: Duration,
    },
    Reap {
        pid: u32,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FakeService {
    pub spec: ServiceSpec,
    pub status: ServiceStatus,
    pub started_with: Option<ServiceSpec>,
}

impl FakeService {
    fn start(&mut self, next_pid: &mut u32) {
        self.status = started(next_pid, &self.spec);
        self.started_with = Some(self.spec.clone());
    }

    fn stop(&mut self) {
        self.status = stopped(self.spec.watchdog);
        self.started_with = None;
    }

    fn drain(&mut self) {
        self.status = ServiceStatus {
            main_pid: self.status.main_pid,
            stopping: true,
            ..stopped(self.spec.watchdog)
        };
    }
}

#[derive(Debug)]
struct Hold {
    path: PathBuf,
    arrived: Sender<()>,
    released: Receiver<()>,
}

#[derive(Debug)]
pub struct HeldReplace {
    arrived: Receiver<()>,
    reached: Cell<bool>,
    release: Sender<()>,
}

impl HeldReplace {
    #[must_use]
    pub fn reached(&self, limit: Duration) -> bool {
        if !self.reached.get() {
            self.reached.set(self.arrived.recv_timeout(limit).is_ok());
        }
        self.reached.get()
    }

    pub fn release(self) {
        drop(self.release);
    }
}

#[derive(Debug, Default)]
struct Tables {
    services: BTreeMap<String, FakeService>,
    processes: Vec<(u32, ProcessSpec)>,
    scripted: BTreeMap<PathBuf, i32>,
    peer: Option<Peer>,
    parents: BTreeMap<u32, u32>,
    bound: BTreeMap<u32, Vec<PathBuf>>,
    bound_sockets_fail: bool,
    process_start_fail: bool,
    process_starts_fail: bool,
    bound_sockets_delay: Duration,
    next_pid: u32,
    file_state_fails: bool,
    service_notify_fails: bool,
    signals_fail: bool,
    waits_fail: bool,
    failing_read: Option<PathBuf>,
    failing_append: Option<PathBuf>,
    failing_remove: Option<PathBuf>,
    held_replace: Option<Hold>,
    children_environment: Option<Vec<(OsString, OsString)>>,
    keep_running_on_stop: bool,
    drain_stops: bool,
    draining: BTreeMap<String, bool>,
    time_out_starts: bool,
    leave_starts_undone: bool,
    capabilities: Option<Capabilities>,
}

#[derive(Debug, Clone)]
pub struct OperationsHandle {
    recorded: Arc<Mutex<Vec<Operation>>>,
}

impl OperationsHandle {
    #[must_use]
    pub fn operations(&self) -> Vec<Operation> {
        self.recorded
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }
}

#[derive(Debug)]
pub struct FakePlatform {
    root: PathBuf,
    real_root: PathBuf,
    environment: Environment,
    operations: Arc<Mutex<Vec<Operation>>>,
    tables: Mutex<Tables>,
}

impl FakePlatform {
    pub fn new(root: &Path) -> Result<Self, Error> {
        Self::with_environment(root, Environment::inside(root))
    }

    pub fn with_environment(root: &Path, environment: Environment) -> Result<Self, Error> {
        let fake = Self {
            root: root.to_path_buf(),
            real_root: files::real(root)?.unwrap_or_else(|| root.to_path_buf()),
            environment,
            operations: Arc::new(Mutex::new(Vec::new())),
            tables: Mutex::new(Tables {
                next_pid: FIRST_FAKE_PID,
                ..Tables::default()
            }),
        };
        fake.inside(&fake.environment.home)?;
        fake.inside(&fake.environment.runtime_dir())?;
        fake.inside(&fake.environment.temp_dir())?;
        if let Some(team_home) = fake
            .environment
            .team_home
            .as_ref()
            .filter(|team_home| !team_home.is_empty())
        {
            fake.inside(Path::new(team_home))?;
        }
        if let Some(search_path) = &fake.environment.search_path {
            for entry in env::split_paths(search_path).filter(|entry| entry.is_absolute()) {
                fake.inside(&entry)?;
            }
        }
        Ok(fake)
    }

    #[must_use]
    pub fn root(&self) -> &Path {
        &self.root
    }

    #[must_use]
    pub fn environment(&self) -> &Environment {
        &self.environment
    }

    #[must_use]
    pub fn operations(&self) -> Vec<Operation> {
        self.operations_handle().operations()
    }

    #[must_use]
    pub fn operations_handle(&self) -> OperationsHandle {
        OperationsHandle {
            recorded: Arc::clone(&self.operations),
        }
    }

    #[must_use]
    pub fn services(&self) -> BTreeMap<String, FakeService> {
        self.tables().services.clone()
    }

    #[must_use]
    pub fn processes(&self) -> Vec<(u32, ProcessSpec)> {
        self.tables().processes.clone()
    }

    pub fn script_exit(&self, program: &Path, code: i32) {
        self.tables().scripted.insert(program.to_path_buf(), code);
    }

    pub fn give_children(&self, environment: Vec<(OsString, OsString)>) {
        self.tables().children_environment = Some(environment);
    }

    pub fn set_peer(&self, peer: Option<Peer>) {
        self.tables().peer = peer;
    }

    pub fn set_parent(&self, pid: u32, parent: u32) {
        self.tables().parents.insert(pid, parent);
    }

    pub fn set_bound_sockets(&self, pid: u32, sockets: Vec<PathBuf>) {
        self.tables().bound.insert(pid, sockets);
    }

    pub fn fail_next_bound_sockets(&self) {
        self.tables().bound_sockets_fail = true;
    }

    pub fn delay_bound_sockets(&self, delay: Duration) {
        self.tables().bound_sockets_delay = delay;
    }

    pub fn fail_process_starts(&self) {
        self.tables().process_starts_fail = true;
    }

    pub fn fail_next_process_start(&self) {
        self.tables().process_start_fail = true;
    }

    pub fn fail_next_file_state(&self) {
        self.tables().file_state_fails = true;
    }

    pub fn fail_service_notify(&self) {
        self.tables().service_notify_fails = true;
    }

    pub fn fail_signals(&self) {
        self.tables().signals_fail = true;
    }

    pub fn fail_waits(&self) {
        self.tables().waits_fail = true;
    }

    pub fn fail_next_read(&self, path: &Path) {
        self.tables().failing_read = Some(path.to_path_buf());
    }

    #[must_use]
    pub fn hold_next_replace(&self, path: &Path) -> HeldReplace {
        let (arrived, arrival) = mpsc::channel();
        let (release, released) = mpsc::channel();
        self.tables().held_replace = Some(Hold {
            path: path.to_path_buf(),
            arrived,
            released,
        });
        HeldReplace {
            arrived: arrival,
            reached: Cell::new(false),
            release,
        }
    }

    pub fn fail_next_append(&self, path: &Path) {
        self.tables().failing_append = Some(path.to_path_buf());
    }

    pub fn keep_running_on_stop(&self) {
        self.tables().keep_running_on_stop = true;
    }

    pub fn drain_stops(&self) {
        self.tables().drain_stops = true;
    }

    pub fn drained(&self, name: &str) -> Result<(), Error> {
        let restarts = self.tables().draining.remove(name);
        self.with_service(name, |service, next_pid| match restarts {
            Some(true) => service.start(next_pid),
            Some(false) => service.stop(),
            None => {}
        })
    }

    fn drains(&self, name: &str, restarts: bool, command: &str) -> Result<(), Error> {
        let mut tables = self.tables();
        let Tables {
            services,
            drain_stops,
            draining,
            ..
        } = &mut *tables;
        let Some(service) = services.get_mut(name) else {
            return Ok(());
        };
        if !*drain_stops || !service.status.active {
            return Ok(());
        }
        service.drain();
        draining.insert(name.to_owned(), restarts);
        Err(Error::from(PlatformReason::CommandTimedOut {
            command: command.to_owned(),
            limit: Duration::from_secs(10),
        }))
    }

    pub fn time_out_starts(&self) {
        self.tables().time_out_starts = true;
    }

    pub fn leave_starts_undone(&self, undone: bool) {
        self.tables().leave_starts_undone = undone;
    }

    fn start_answer(&self, command: &str) -> Result<(), Error> {
        if self.tables().time_out_starts {
            return Err(Error::from(PlatformReason::CommandTimedOut {
                command: command.to_owned(),
                limit: Duration::from_secs(10),
            }));
        }
        Ok(())
    }

    pub fn set_capabilities(&self, capabilities: Capabilities) {
        self.tables().capabilities = Some(capabilities);
    }

    pub fn fail_next_remove(&self, path: &Path) {
        self.tables().failing_remove = Some(path.to_path_buf());
    }

    pub fn socket_pair(&self) -> io::Result<(UnixStream, UnixStream)> {
        tokio::runtime::Handle::try_current().map_err(io::Error::other)?;
        UnixStream::pair()
    }

    fn tables(&self) -> std::sync::MutexGuard<'_, Tables> {
        self.tables.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn refused_read(&self, path: &Path) -> Result<(), Error> {
        let failing = self
            .tables()
            .failing_read
            .take_if(|failing| failing.as_path() == path);
        if failing.is_some() {
            return Err(failed_read(path));
        }
        Ok(())
    }

    fn refused_append(&self, path: &Path) -> Result<(), Error> {
        let failing = self
            .tables()
            .failing_append
            .take_if(|failing| failing.as_path() == path);
        if failing.is_some() {
            let error = io::Error::other("the fake platform fails this append");
            return Err(unavailable(FileAction::Append, path, &error));
        }
        Ok(())
    }

    fn with_service<T>(
        &self,
        name: &str,
        change: impl FnOnce(&mut FakeService, &mut u32) -> T,
    ) -> Result<T, Error> {
        check_name(name)?;
        let mut tables = self.tables();
        let Tables {
            services, next_pid, ..
        } = &mut *tables;
        let service = services
            .get_mut(name)
            .ok_or_else(|| Error::from(PlatformReason::ServiceNotInstalled(name.to_owned())))?;
        Ok(change(service, next_pid))
    }

    fn record(&self, operation: Operation) {
        self.operations
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(operation);
    }

    fn inside(&self, path: &Path) -> Result<(), Error> {
        let plain = path.components().all(|component| match component {
            Component::Normal(_) | Component::RootDir | Component::CurDir => true,
            Component::ParentDir | Component::Prefix(_) => false,
        });
        let held = path.starts_with(&self.root) || path.starts_with(&self.real_root);
        if path.is_absolute() && plain && held {
            Ok(())
        } else {
            Err(Error::from(PlatformReason::OutsideFakeRoot {
                path: path.to_path_buf(),
                root: self.root.clone(),
            }))
        }
    }
}

impl Platform for FakePlatform {
    fn team_home(&self) -> Result<PathBuf, Error> {
        self.record(Operation::TeamHome);
        let team_home = self.environment.team_home()?;
        self.inside(&team_home)?;
        Ok(team_home)
    }

    fn machine(&self) -> Result<String, Error> {
        self.record(Operation::Machine);
        self.environment.machine()
    }

    fn config_dir(&self) -> PathBuf {
        self.record(Operation::ConfigDir);
        self.environment.config_dir()
    }

    fn state_dir(&self) -> PathBuf {
        self.record(Operation::StateDir);
        self.environment.state_dir()
    }

    fn data_dir(&self) -> PathBuf {
        self.record(Operation::DataDir);
        self.environment.data_dir()
    }

    fn runtime_dir(&self) -> PathBuf {
        self.record(Operation::RuntimeDir);
        self.environment.runtime_dir()
    }

    fn temp_dir(&self) -> PathBuf {
        self.record(Operation::TempDir);
        self.environment.temp_dir()
    }

    fn find_program(&self, name: &str) -> Option<PathBuf> {
        self.record(Operation::FindProgram {
            name: name.to_owned(),
        });
        self.environment.find_program(name)
    }

    fn lock_exclusive(&self, path: &Path, wait: Option<Duration>) -> Result<LockGuard, Error> {
        self.record(Operation::LockExclusive {
            path: path.to_path_buf(),
            wait,
        });
        self.inside(path)?;
        lock::exclusive(path, wait)
    }

    fn append_line(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.record(Operation::AppendLine {
            path: path.to_path_buf(),
            bytes: bytes.to_vec(),
        });
        self.inside(path)?;
        self.refused_append(path)?;
        let line = files::line(path, bytes)?;
        files::open_append(path)?
            .write_all(&line)
            .map_err(|error| unavailable(FileAction::Append, path, &error))
    }

    fn append_lines(&self, path: &Path, lines: &[&[u8]]) -> Result<(), Error> {
        self.record(Operation::AppendLines {
            path: path.to_path_buf(),
            lines: lines.iter().map(|line| line.to_vec()).collect(),
        });
        self.inside(path)?;
        self.refused_append(path)?;
        let joined = files::lines(path, lines)?;
        if joined.is_empty() {
            return Ok(());
        }
        files::open_append(path)?
            .write_all(&joined)
            .map_err(|error| unavailable(FileAction::Append, path, &error))
    }

    fn read(&self, path: &Path) -> Result<Option<Vec<u8>>, Error> {
        self.record(Operation::Read {
            path: path.to_path_buf(),
        });
        self.inside(path)?;
        self.refused_read(path)?;
        files::read(path)
    }

    fn read_tail(&self, path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error> {
        self.record(Operation::ReadTail {
            path: path.to_path_buf(),
            max,
        });
        self.inside(path)?;
        files::read_tail(path, max)
    }

    fn read_from(
        &self,
        path: &Path,
        from: u64,
        take: &mut dyn FnMut(&[u8]),
    ) -> Result<Option<FileState>, Error> {
        self.record(Operation::ReadFrom {
            path: path.to_path_buf(),
            from,
        });
        self.inside(path)?;
        self.refused_read(path)?;
        files::read_from(path, from, take)
    }

    fn replace_atomically(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.record(Operation::ReplaceAtomically {
            path: path.to_path_buf(),
            bytes: bytes.to_vec(),
        });
        self.inside(path)?;
        let held = self
            .tables()
            .held_replace
            .take_if(|held| held.path.as_path() == path);
        if let Some(held) = held {
            let _ = held.arrived.send(());
            let _ = held.released.recv();
        }
        replace(path, bytes, None)
    }

    fn file_state(&self, path: &Path) -> Result<Option<FileState>, Error> {
        self.record(Operation::FileState {
            path: path.to_path_buf(),
        });
        self.inside(path)?;
        if mem::take(&mut self.tables().file_state_fails) {
            return Err(failed_read(path));
        }
        files::state(path)
    }

    fn real_path(&self, path: &Path) -> Result<Option<PathBuf>, Error> {
        self.record(Operation::RealPath {
            path: path.to_path_buf(),
        });
        self.inside(path)?;
        files::real(path)
    }

    fn files_in(&self, directory: &Path) -> Result<Vec<PathBuf>, Error> {
        self.record(Operation::FilesIn {
            directory: directory.to_path_buf(),
        });
        self.inside(directory)?;
        files::files_in(directory)
    }

    fn directories_in(&self, directory: &Path) -> Result<Vec<PathBuf>, Error> {
        self.record(Operation::DirectoriesIn {
            directory: directory.to_path_buf(),
        });
        self.inside(directory)?;
        files::directories_in(directory)
    }

    fn remove(&self, path: &Path) -> Result<(), Error> {
        self.record(Operation::Remove {
            path: path.to_path_buf(),
        });
        self.inside(path)?;
        let failing = self
            .tables()
            .failing_remove
            .take_if(|failing| failing.as_path() == path);
        if failing.is_some() {
            let error = io::Error::other("the fake platform fails this removal");
            return Err(unavailable(FileAction::Remove, path, &error));
        }
        files::remove(path)
    }

    fn create_dir_all(&self, path: &Path) -> Result<(), Error> {
        self.record(Operation::CreateDirAll {
            path: path.to_path_buf(),
        });
        self.inside(path)?;
        files::create_dir_all(path)
    }

    fn make_private(&self, path: &Path) -> Result<(), Error> {
        self.record(Operation::MakePrivate {
            path: path.to_path_buf(),
        });
        self.inside(path)?;
        files::make_private(path)
    }

    fn replace_private(&self, path: &Path, bytes: &[u8]) -> Result<(), Error> {
        self.record(Operation::ReplacePrivate {
            path: path.to_path_buf(),
            bytes: bytes.to_vec(),
        });
        self.inside(path)?;
        replace(path, bytes, Some(files::PRIVATE_FILE_MODE))
    }

    fn capabilities(&self) -> Capabilities {
        self.record(Operation::Capabilities);
        self.tables().capabilities.unwrap_or(Capabilities::ALL)
    }

    fn service_install(&self, spec: &ServiceSpec) -> Result<(), Error> {
        self.record(Operation::ServiceInstall { spec: spec.clone() });
        check_name(&spec.name)?;
        let mut tables = self.tables();
        let installed = tables.services.remove(&spec.name);
        let (status, started_with) = installed.map_or_else(
            || (stopped(spec.watchdog), None),
            |service| {
                let status = ServiceStatus {
                    watchdog: spec.watchdog,
                    ..service.status
                };
                (status, service.started_with)
            },
        );
        tables.services.insert(
            spec.name.clone(),
            FakeService {
                spec: spec.clone(),
                status,
                started_with,
            },
        );
        Ok(())
    }

    fn service_uninstall(&self, name: &str) -> Result<(), Error> {
        self.record(Operation::ServiceUninstall {
            name: name.to_owned(),
        });
        check_name(name)?;
        self.tables().services.remove(name);
        Ok(())
    }

    fn service_start(&self, name: &str) -> Result<(), Error> {
        self.record(Operation::ServiceStart {
            name: name.to_owned(),
        });
        let undone = self.tables().leave_starts_undone;
        self.with_service(name, |service, next_pid| {
            if !undone && !service.status.active {
                service.start(next_pid);
            }
        })?;
        self.start_answer("start")
    }

    fn service_stop(&self, name: &str) -> Result<(), Error> {
        self.record(Operation::ServiceStop {
            name: name.to_owned(),
        });
        check_name(name)?;
        self.drains(name, false, "stop")?;
        let keeps_running = self.tables().keep_running_on_stop;
        self.with_service(name, |service, _| {
            if !keeps_running {
                service.stop();
            }
        })
    }

    fn service_restart(&self, name: &str) -> Result<(), Error> {
        self.record(Operation::ServiceRestart {
            name: name.to_owned(),
        });
        check_name(name)?;
        self.drains(name, true, "restart")?;
        let undone = self.tables().leave_starts_undone;
        self.with_service(name, |service, next_pid| {
            if !undone {
                service.start(next_pid);
            }
        })?;
        self.start_answer("restart")
    }

    fn service_status(&self, name: &str) -> Result<ServiceStatus, Error> {
        self.record(Operation::ServiceStatus {
            name: name.to_owned(),
        });
        check_name(name)?;
        Ok(self
            .tables()
            .services
            .get(name)
            .map_or(ServiceStatus::NOT_INSTALLED, |service| service.status))
    }

    fn service_matches(&self, spec: &ServiceSpec) -> Result<bool, Error> {
        self.record(Operation::ServiceMatches { spec: spec.clone() });
        check_name(&spec.name)?;
        Ok(self
            .tables()
            .services
            .get(&spec.name)
            .is_some_and(|service| {
                service.spec == *spec
                    && service
                        .started_with
                        .as_ref()
                        .is_none_or(|started_with| started_with == spec)
            }))
    }

    fn service_environment(&self, name: &str) -> Result<Option<Vec<(String, String)>>, Error> {
        self.record(Operation::ServiceEnvironment {
            name: name.to_owned(),
        });
        check_name(name)?;
        Ok(self
            .tables()
            .services
            .get(name)
            .map(|service| service.spec.environment.clone()))
    }

    fn service_notify(&self, notice: Notice) -> Result<(), Error> {
        self.record(Operation::ServiceNotify { notice });
        if self.tables().service_notify_fails {
            return Err(Error::from(PlatformReason::ServiceNotifyFailed {
                cause: "the fake platform fails this notice".to_owned(),
            }));
        }
        Ok(())
    }

    fn socket_path_max(&self) -> usize {
        socket::LINUX_SOCKET_PATH_MAX
    }

    fn listen(&self, path: &Path) -> Result<Listener, Error> {
        self.record(Operation::Listen {
            path: path.to_path_buf(),
        });
        self.inside(path)?;
        socket::listen(path, self.socket_path_max())
    }

    fn peer(&self, stream: &UnixStream) -> Result<Peer, Error> {
        self.record(Operation::Peer);
        match self.tables().peer {
            Some(peer) => Ok(peer),
            None => socket::peer(stream),
        }
    }

    fn ancestry(&self, pid: u32) -> Result<Vec<u32>, Error> {
        self.record(Operation::Ancestry { pid });
        let parents = self.tables().parents.clone();
        process::walk(pid, |at| match parents.get(&at) {
            Some(parent) => Ok(Some(*parent)),
            None => process::parent_listed_by(Path::new(PS), at),
        })
    }

    fn process_started(&self, pid: u32) -> Result<Option<String>, Error> {
        self.record(Operation::ProcessStarted { pid });
        let fails = {
            let mut tables = self.tables();
            mem::take(&mut tables.process_start_fail) || tables.process_starts_fail
        };
        if fails {
            return Err(process::start_unreadable(
                pid,
                "the fake platform fails this read",
            ));
        }
        let scripted = {
            let tables = self.tables();
            tables
                .processes
                .iter()
                .any(|(id, spec)| *id == pid && tables.scripted.contains_key(&spec.program))
        };
        if scripted {
            Ok(None)
        } else {
            process::start_listed_by(Path::new(PS), pid, PS_LIMIT)
        }
    }

    fn bound_sockets(&self, pid: u32, limit: Duration) -> Result<Vec<PathBuf>, Error> {
        self.record(Operation::BoundSockets { pid, limit });
        let delay = self.tables().bound_sockets_delay;
        if !delay.is_zero() {
            thread::sleep(delay);
        }
        if mem::take(&mut self.tables().bound_sockets_fail) {
            return Err(process::sockets_unreadable(
                pid,
                "the fake platform fails this read",
            ));
        }
        Ok(self.tables().bound.get(&pid).cloned().unwrap_or_default())
    }

    fn spawn(&self, spec: &ProcessSpec) -> Result<Child, Error> {
        self.record(Operation::Spawn { spec: spec.clone() });
        for path in spec.paths() {
            self.inside(path)?;
        }
        let scripted = self.tables().scripted.get(&spec.program).copied();
        let child = match scripted {
            Some(code) => {
                let mut tables = self.tables();
                let pid = tables.next_pid;
                tables.next_pid += 1;
                Child::exited(pid, ExitStatus::from_raw(code << 8))
            }
            None => {
                let given = self.tables().children_environment.clone();
                match given {
                    Some(environment) => process::spawn_alone_seeing(spec, &environment)?,
                    None => process::spawn_alone(spec)?,
                }
            }
        };
        self.tables().processes.push((child.id(), spec.clone()));
        Ok(child)
    }

    fn signal(&self, child: &Child, signal: Signal) -> Result<(), Error> {
        self.record(Operation::Signal {
            pid: child.id(),
            signal,
        });
        if self.tables().signals_fail {
            return Err(Error::from(PlatformReason::SignalFailed {
                group: child.id(),
                signal: signal.name().to_owned(),
                cause: "Operation not permitted (os error 1)".to_owned(),
            }));
        }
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
        let output = process::output_alone(
            Command::new("kill")
                .args(["-s", signal.name(), "--", &format!("-{group}")])
                .env("LC_ALL", "C"),
        )
        .map_err(|error| failed(error.to_string()))?;
        let stderr = String::from_utf8_lossy(&output.stderr);
        if output.status.success() || group_has_ended(&stderr) {
            Ok(())
        } else {
            Err(failed(stderr.trim().to_owned()))
        }
    }

    fn wait(&self, child: &mut Child, timeout: Duration) -> Result<Option<ExitStatus>, Error> {
        self.record(Operation::Wait {
            pid: child.id(),
            timeout,
        });
        if self.tables().waits_fail {
            return Err(Error::from(PlatformReason::WaitFailed {
                pid: child.id(),
                cause: "No child processes (os error 10)".to_owned(),
            }));
        }
        process::wait(child, timeout)
    }

    fn reap(&self, child: Child) -> Result<ExitStatus, Error> {
        self.record(Operation::Reap { pid: child.id() });
        process::reap(child)
    }
}

fn group_has_ended(kill_stderr: &str) -> bool {
    kill_stderr.contains("No such process") || kill_stderr.contains("Operation not permitted")
}

fn failed_read(path: &Path) -> Error {
    unavailable(
        FileAction::Read,
        path,
        &io::Error::other("the fake platform fails this read"),
    )
}

fn replace(path: &Path, bytes: &[u8], mode: Option<u32>) -> Result<(), Error> {
    let temporary = files::write_temporary_beside(path, bytes, mode)?;
    files::rename_over(&temporary, path)
}

fn started(next_pid: &mut u32, spec: &ServiceSpec) -> ServiceStatus {
    let pid = *next_pid;
    *next_pid += 1;
    ServiceStatus {
        installed: true,
        active: true,
        stopping: false,
        main_pid: Some(pid),
        since: Some(SystemTime::now()),
        watchdog: spec.watchdog,
        program: FileIdentity::of(&spec.program),
    }
}

fn stopped(watchdog: Option<Duration>) -> ServiceStatus {
    ServiceStatus {
        installed: true,
        watchdog,
        ..ServiceStatus::NOT_INSTALLED
    }
}
