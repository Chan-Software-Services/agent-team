#![allow(
    dead_code,
    unused_imports,
    reason = "each test file uses its own part of this module"
)]

mod door;
mod git;
mod inside;
mod program;

use std::ffi::OsString;
use std::fs;
use std::io::Write as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::wire::socket_path;
use team_clock::{Clock, FakeClock, SystemClock, Timestamp};
use team_core::ledger::ledger_path;
use team_model::chain;
use team_model::ids::DoorKind;
use team_model::lease::{Anchor, LOCK, Lease, PROBE, Probe, RECORD, State};
use team_model::upcast::CURRENT_VERSION;
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_platform::paths::Environment;
use team_platform::socket::Peer;
use teamd::api::SharedClock;
use teamd::doors::write_token;
use tempfile::TempDir;

pub use door::{answer, door, door_job, posted};
pub use git::{git, isolated_git, lease_on_origin, push_lease};
pub use inside::{
    Engine, Gate, LISTEN_WAIT, Log, Serving, no_lease, only, parts, serve_outside, unserved,
};
pub use program::{END_WAIT, Program, START_WAIT, Service};

pub const UID: u32 = 4242;
pub const NOW: &str = "2026-12-07T10:00:00Z";
pub const MACHINE: &str = "box-1";
const LEASE_COMMIT: &str = "c1";
const NO_PARENT: u32 = 0;

const SOCKET_PATH_LIMIT: usize = 103;
const SHORT_TEMPORARY_DIRECTORY: &str = "/tmp";
const ROOT_PREFIX: &str = "teamd-";
const ROOT_RANDOM_BYTES: usize = 6;
const PROGRAMS_WITH_NO_STUB_OF_THEIR_OWN: [&str; 2] = ["gh", "curl"];

pub struct Home {
    root: TempDir,
    platform: Arc<FakePlatform>,
    clock: Mutex<Option<Arc<FakeClock>>>,
}

impl Home {
    pub fn new() -> Self {
        let root = made_root();
        let path = root.path().to_path_buf();
        let platform = FakePlatform::with_environment(&path, engine_environment(&path))
            .expect("the fake platform");
        platform.set_peer(Some(Peer {
            uid: UID,
            gid: UID,
            pid: Some(std::process::id()),
        }));
        platform.set_parent(std::process::id(), NO_PARENT);
        platform.give_children(children_environment(&path));
        let home = Self {
            root,
            platform: Arc::new(platform),
            clock: Mutex::new(None),
        };
        for directory in [
            home.config(),
            home.state(),
            home.platform.runtime_dir(),
            home.records(),
            path.join("run"),
            path.join("tmp"),
            home.bin(),
            home.code().join("bin"),
        ] {
            fs::create_dir_all(directory).expect("a directory of the test home");
        }
        home.name_the_machine();
        home.stub_the_programs();
        home.hold_the_lease();
        write_token(home.platform().as_ref(), DoorKind::Discord, false)
            .expect("the door's token is made");
        home
    }

    pub fn root(&self) -> &Path {
        self.root.path()
    }

    pub fn platform(&self) -> &Arc<FakePlatform> {
        &self.platform
    }

    pub fn records(&self) -> PathBuf {
        self.root().join("records")
    }

    pub fn code(&self) -> PathBuf {
        self.root().join("code")
    }

    pub fn bin(&self) -> PathBuf {
        self.root().join("bin")
    }

    pub fn config(&self) -> PathBuf {
        engine_environment(self.root()).config_dir()
    }

    pub fn state(&self) -> PathBuf {
        engine_environment(self.root()).state_dir()
    }

    pub fn registry(&self, projects: &[(&str, &str)]) {
        let registry: String = projects
            .iter()
            .map(|(name, more)| {
                format!(
                    "[{name}]\nrepo = \"owner/{name}\"\npath = \"projects/{name}\"\nbase = \"dev\"\n\
                     delivery = \"direct-pr\"\nmerge_method = \"merge\"\nrequired_checks = []\n\
                     task_dir = \".scratch/task\"\ndocs = []\ntoolkits = []\n{more}\n\
                     [{name}.pool]\nprovider = \"git\"\n\n"
                )
            })
            .collect();
        fs::write(self.records().join("projects.toml"), registry).expect("the registry");
    }

    pub fn stub(&self, name: &str, script: &str) {
        executable(&self.bin().join(name), script);
    }

    pub fn released(&self) {
        self.forget_the_lease_record();
        self.probe(None);
    }

    pub fn held_by(&self, holder: &str) {
        self.forget_the_lease_record();
        let now = now();
        self.probe(Some(Lease {
            holder: Some(holder.to_owned()),
            epoch: 4,
            state: State::Held,
            taken_at: Some(now.clone()),
            renewed_at: Some(now),
            ..Lease::released()
        }));
    }

    pub fn fence(&self, since: &str) {
        let fenced = json!({"since": since, "holder": "box-2", "epoch": 4});
        fs::write(self.state().join("fenced"), fenced.to_string()).expect("the fence");
    }

    pub fn probe(&self, lease: Option<Lease>) {
        let probe = Probe {
            checked_at: now(),
            reachable: true,
            tip: lease.as_ref().map(|_| LEASE_COMMIT.to_owned()),
            lease,
            unchanged_seconds: 0,
        };
        let lock = fs::File::options()
            .write(true)
            .create(true)
            .truncate(false)
            .open(self.state().join(LOCK))
            .expect("the lease's lock opens");
        lock.lock().expect("the lease's lock");
        fs::write(
            self.state().join(PROBE),
            serde_json::to_vec(&probe).expect("the probe's bytes"),
        )
        .expect("the probe");
    }

    pub fn ledger(&self) -> PathBuf {
        ledger_path(&self.records())
    }

    pub fn write_ledger(&self, text: &str) {
        fs::write(self.ledger(), text).expect("the ledger");
    }

    pub fn text(&self) -> String {
        fs::read_to_string(self.ledger()).unwrap_or_default()
    }

    pub fn lines(&self) -> Vec<Value> {
        self.text()
            .lines()
            .map(|line| serde_json::from_str(line).expect("a ledger line"))
            .collect()
    }

    pub fn events(&self, named: &str) -> Vec<Value> {
        self.lines()
            .into_iter()
            .filter(|line| line["event"] == named)
            .collect()
    }

    pub fn effects(&self) -> Vec<Value> {
        self.lines()
            .into_iter()
            .filter(|line| {
                line["event"]
                    .as_str()
                    .is_some_and(|event| event.starts_with("effect-"))
            })
            .collect()
    }

    pub fn append_outside(&self, event: &str) {
        let mut event: serde_json::Map<String, Value> =
            serde_json::from_str(event).expect("an event");
        event.insert("writer".to_owned(), json!("team-log"));
        event.insert("v".to_owned(), json!(CURRENT_VERSION));
        event.insert(
            "prev".to_owned(),
            json!(chain::prev(self.text().as_bytes())),
        );
        let mut ledger = fs::File::options()
            .append(true)
            .create(true)
            .open(self.ledger())
            .expect("the ledger opens");
        writeln!(ledger, "{}", Value::Object(event)).expect("the line is written");
    }

    pub fn clock_at(&self, time: &str) {
        *self.clock_slot() = Some(Arc::new(FakeClock::new(timestamp(time))));
    }

    pub fn move_clock(&self, time: &str) {
        self.clock().set(timestamp(time));
    }

    pub fn clock(&self) -> Arc<FakeClock> {
        let set = self.clock_slot().clone();
        set.expect("the home's clock is the machine's until clock_at sets one")
    }

    fn engine_clock(&self) -> SharedClock {
        match self.clock_slot().clone() {
            Some(fake) => fake,
            None => Arc::new(SystemClock),
        }
    }

    fn clock_slot(&self) -> std::sync::MutexGuard<'_, Option<Arc<FakeClock>>> {
        self.clock.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn name_the_machine(&self) {
        let details = self.config().join("owner-details.json");
        fs::write(
            &details,
            json!({"schema": "team-owner-details/1", "details": []}).to_string(),
        )
        .expect("the owner's details");
        fs::set_permissions(&details, fs::Permissions::from_mode(0o600))
            .expect("the details are private");
        fs::write(self.config().join("machine"), format!("{MACHINE}\n"))
            .expect("the machine's name");
    }

    fn stub_the_programs(&self) {
        self.stub("claude", "#!/bin/sh\nprintf '[]\\n'\n");
        for name in PROGRAMS_WITH_NO_STUB_OF_THEIR_OWN {
            self.stub(
                name,
                &format!("#!/bin/sh\necho 'no stub for {name}' >&2\nexit 97\n"),
            );
        }
    }

    fn hold_the_lease(&self) {
        let now = now();
        let record = json!({"commit": LEASE_COMMIT, "holder": MACHINE, "epoch": 3, "state": State::Held,
            "taken_at": now, "written_at": now});
        fs::write(self.state().join(RECORD), record.to_string()).expect("the lease's record");
        self.probe(Some(Lease {
            holder: Some(MACHINE.to_owned()),
            epoch: 3,
            state: State::Held,
            anchor: Some(Anchor::unanchored()),
            ..Lease::released()
        }));
    }

    fn forget_the_lease_record(&self) {
        let record = self.state().join(RECORD);
        if record.exists() {
            fs::remove_file(record).expect("the lease's record goes");
        }
    }
}

pub fn place_of_root(temporary: &Path) -> PathBuf {
    let root = temporary.join(format!("{ROOT_PREFIX}{}", "a".repeat(ROOT_RANDOM_BYTES)));
    let longest = [engine_environment(&root), program_environment(&root)]
        .iter()
        .map(|environment| {
            socket_path(&environment.runtime_dir(), Path::new("/"))
                .expect("a socket path")
                .as_os_str()
                .len()
        })
        .max();
    if longest.is_some_and(|longest| longest <= SOCKET_PATH_LIMIT) {
        temporary.to_path_buf()
    } else {
        PathBuf::from(SHORT_TEMPORARY_DIRECTORY)
    }
}

pub fn until(limit: Duration, mut done: impl FnMut() -> bool) {
    let deadline = Instant::now() + limit;
    while !done() {
        assert!(Instant::now() < deadline, "not seen within {limit:?}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn made_root() -> TempDir {
    let temporary = std::env::temp_dir();
    let temporary = temporary.canonicalize().unwrap_or(temporary);
    let made = |place: &Path| {
        tempfile::Builder::new()
            .prefix(ROOT_PREFIX)
            .rand_bytes(ROOT_RANDOM_BYTES)
            .tempdir_in(place)
    };
    let there = if place_of_root(&temporary) == temporary {
        made(&temporary).map_err(|error| error.to_string())
    } else {
        Err(format!(
            "a socket path below it would pass {SOCKET_PATH_LIMIT} bytes"
        ))
    };
    there.unwrap_or_else(|first| {
        made(Path::new(SHORT_TEMPORARY_DIRECTORY)).unwrap_or_else(|second| {
            panic!(
                "no test home can be made in {} ({first}) nor in {SHORT_TEMPORARY_DIRECTORY} ({second})",
                temporary.display()
            )
        })
    })
}

fn engine_environment(root: &Path) -> Environment {
    Environment {
        home: root.join("home"),
        team_home: Some(root.join("records").into()),
        runtime: Some(root.join("run")),
        temp: Some(root.join("tmp")),
        search_path: Some(root.join("bin").into()),
    }
}

fn program_environment(root: &Path) -> Environment {
    Environment {
        home: root.join("home"),
        team_home: Some(root.join("records").into()),
        runtime: cfg!(target_os = "linux").then(|| root.join("run")),
        temp: Some(root.join("tmp")),
        search_path: None,
    }
}

fn children_environment(root: &Path) -> Vec<(OsString, OsString)> {
    let bin = root.join("bin");
    let mut path = bin.clone().into_os_string();
    if let Some(inherited) = std::env::var_os("PATH") {
        path.push(":");
        path.push(inherited);
    }
    let mut environment: Vec<(OsString, OsString)> = vec![
        ("HOME".into(), root.join("home").into()),
        ("TEAM_HOME".into(), root.join("records").into()),
        ("XDG_RUNTIME_DIR".into(), root.join("run").into()),
        ("TMPDIR".into(), root.join("tmp").into()),
        ("TEAM_PATH_FIRST".into(), bin.into()),
        ("PATH".into(), path),
    ];
    if let Some(cli) = std::env::var_os("TEAM_CLI") {
        environment.push(("TEAM_CLI".into(), cli));
    }
    environment
}

pub fn executable(path: &Path, script: &str) {
    fs::write(path, script).expect("the script");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("the script runs");
}

pub fn now() -> String {
    format!("{:.0}", SystemClock.now())
}

fn timestamp(time: &str) -> Timestamp {
    time.parse().expect("a time")
}
