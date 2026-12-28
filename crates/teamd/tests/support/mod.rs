#![allow(dead_code, reason = "each test file uses its own part of this module")]

use std::cell::RefCell;
use std::collections::BTreeSet;
use std::fs;
use std::io::{self, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::mpsc as std_mpsc;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use team_api::client::Client;
use team_api::wire::canonical_home;
use team_clock::SystemClock;
use team_core::ledger::ledger_path;
use team_model::error::{Error, TeamdReason};
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_platform::socket::Peer;
use teamd::api::{Identity, Job, Shared};
use teamd::background::{Asked, Background};
use teamd::lease::{LeasePorts, PortsFactory};
use teamd::service::{self, Flow, Outside, Parts, Running};
use teamd::words::Recheck;
use tempfile::TempDir;
use tokio::sync::{mpsc, oneshot};

thread_local! {
    static LOGGING: RefCell<Option<tracing::dispatcher::DefaultGuard>> = const { RefCell::new(None) };
}

pub const UID: u32 = 4242;
pub const NOW: &str = "2026-12-07T10:00:00Z";
pub const LISTEN_WAIT: Duration = Duration::from_secs(20);

pub fn unserved(what: &str) -> Error {
    Error::from(TeamdReason::RequestUnreadable(format!(
        "the test's teamd serves no {what}"
    )))
}

pub fn no_lease() -> PortsFactory {
    Arc::new(|| Err::<Box<dyn LeasePorts>, Error>(unserved("lease")))
}

#[derive(Clone, Default)]
pub struct Gate {
    open: Arc<Mutex<()>>,
    entered: Arc<AtomicUsize>,
}

impl Gate {
    pub fn close(&self) -> MutexGuard<'_, ()> {
        self.open.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn wrap(&self, factory: PortsFactory) -> PortsFactory {
        let gate = self.clone();
        Arc::new(move || {
            gate.entered.fetch_add(1, Ordering::SeqCst);
            drop(gate.close());
            factory()
        })
    }

    pub fn work_waits(&self, limit: Duration) -> bool {
        let until = Instant::now() + limit;
        while self.entered.load(Ordering::SeqCst) == 0 {
            if Instant::now() >= until {
                return false;
            }
            thread::sleep(Duration::from_millis(10));
        }
        true
    }
}

pub fn only<const JOBS: usize>(jobs: [Background; JOBS]) -> Asked {
    Asked::Only(BTreeSet::from(jobs))
}

pub fn parts(platform: &Arc<FakePlatform>, home: PathBuf, code: PathBuf) -> Parts {
    Parts {
        platform: platform.clone(),
        identity: Identity {
            team_home: canonical_home(&home).expect("the home"),
            started_at: NOW.to_owned(),
            uid: UID,
            user: "daniel".to_owned(),
        },
        home,
        code,
        lease: no_lease(),
        vcs: Arc::new(|| Err(unserved("GitHub"))),
        harness: Arc::new(|| Err(unserved("a harness"))),
        observe: Arc::new(|| Ok(Vec::new())),
        keep_alive: teamd::stream::KEEP_ALIVE,
        door_grace: team_core::door::ANSWER_GRACE,
        settle_wait: team_core::door::SETTLE_WAIT,
        wait_cap: None,
        notice_poll: team_core::sessions::POLL_EVERY,
        asked: only([]),
        merge_list: teamd::merge_list::Spacing::default(),
        clock: Arc::new(SystemClock),
    }
}

#[derive(Clone, Default)]
pub struct Log(Arc<Mutex<Vec<u8>>>);

impl Write for Log {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl Log {
    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.0.lock().unwrap_or_else(PoisonError::into_inner)).into_owned()
    }
}

pub struct Layout {
    pub root: TempDir,
    pub platform: Arc<FakePlatform>,
    pub home: PathBuf,
    pub code: PathBuf,
}

impl Layout {
    pub fn new(peer_pid: Option<u32>) -> Layout {
        let root = TempDir::new().expect("a temporary directory");
        let platform = Arc::new(FakePlatform::new(root.path()).expect("the fake platform"));
        platform.set_peer(Some(Peer {
            uid: UID,
            gid: UID,
            pid: peer_pid,
        }));
        fs::create_dir_all(platform.runtime_dir()).expect("the runtime directory");
        let home = root.path().join("records");
        let code = root.path().join("code");
        fs::create_dir_all(&home).expect("the team home");
        fs::create_dir_all(code.join("bin")).expect("the code checkout");
        Layout {
            root,
            platform,
            home,
            code,
        }
    }

    pub fn ledger(self, text: &str) -> Layout {
        fs::write(ledger_path(&self.home), text).expect("the ledger");
        self
    }

    pub fn parts(&self) -> Parts {
        parts(&self.platform, self.home.clone(), self.code.clone())
    }

    pub fn serve(self, parts: Parts) -> Served {
        let rechecked = parts.asked.holds(Background::WordRechecks);
        let log = Log::default();
        let (stop, stopped) = oneshot::channel();
        let (ready, listening) = std_mpsc::channel();
        let server = {
            let log = log.clone();
            thread::spawn(move || {
                let subscriber = tracing_subscriber::fmt()
                    .with_ansi(false)
                    .with_writer(move || log.clone())
                    .finish();
                let dispatch = tracing::Dispatch::new(subscriber);
                let _logging = tracing::dispatcher::set_default(&dispatch);
                let runtime = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .on_thread_start(move || {
                        let guard = tracing::dispatcher::set_default(&dispatch);
                        LOGGING.with(|held| *held.borrow_mut() = Some(guard));
                    })
                    .build()
                    .expect("a runtime");
                runtime.block_on(service::serve_on(parts, Stage { stopped, ready }))
            })
        };
        let Ok((shared, wanted)) = listening.recv_timeout(LISTEN_WAIT) else {
            match server.join() {
                Ok(Err(error)) => panic!("teamd did not serve: {error}"),
                other => panic!("teamd did not listen: {other:?}"),
            }
        };
        let served = Served {
            layout: self,
            shared,
            log,
            rechecks: Mutex::new(wanted),
            stop: Some(stop),
            server: Some(server),
        };
        if !rechecked {
            assert_eq!(
                served.rechecks(),
                [Recheck::All],
                "teamd's start reads the words once"
            );
        }
        served
    }
}

type Heard = (Arc<Shared>, Option<mpsc::UnboundedReceiver<Recheck>>);

struct Stage {
    stopped: oneshot::Receiver<()>,
    ready: std_mpsc::Sender<Heard>,
}

impl Outside for Stage {
    fn standing(&self) -> (team_api::wire::ScheduleStatus, Option<u32>) {
        (
            team_api::wire::ScheduleStatus {
                last_run: None,
                last_exit: None,
            },
            None,
        )
    }

    fn ready(&mut self, shared: &Arc<Shared>) {
        let heard = (Arc::clone(shared), shared.rechecks.take_wanted());
        let _ignored = self.ready.send(heard);
    }

    async fn next(&mut self, _running: &Running<'_>) -> Flow {
        let _stopped = (&mut self.stopped).await;
        Flow::Stop
    }
}

pub struct Served {
    pub layout: Layout,
    pub shared: Arc<Shared>,
    pub log: Log,
    rechecks: Mutex<Option<mpsc::UnboundedReceiver<Recheck>>>,
    stop: Option<oneshot::Sender<()>>,
    server: Option<JoinHandle<Result<(), Error>>>,
}

impl Drop for Served {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ignored = stop.send(());
        }
        if let Some(server) = self.server.take() {
            let _ignored = server.join();
        }
    }
}

impl Served {
    pub fn platform(&self) -> &Arc<FakePlatform> {
        &self.layout.platform
    }

    pub fn home(&self) -> &PathBuf {
        &self.layout.home
    }

    pub fn client(&self) -> Client {
        Client::connect(&self.layout.platform.runtime_dir(), &self.layout.home)
            .expect("teamd answers")
    }

    pub fn rechecks(&self) -> Vec<Recheck> {
        let mut wanted = self.rechecks.lock().unwrap_or_else(PoisonError::into_inner);
        let wanted = wanted
            .as_mut()
            .expect("a test that names WordRechecks reads no signal of its own");
        std::iter::from_fn(|| wanted.try_recv().ok()).collect()
    }

    pub fn refresh(&self) {
        let (reply, answered) = oneshot::channel();
        self.shared
            .jobs
            .blocking_send(Job::Conversations {
                task: "T0".to_owned(),
                reply,
            })
            .expect("the writer takes the job");
        answered
            .blocking_recv()
            .expect("the writer answers")
            .expect("the writer reads");
    }
}
