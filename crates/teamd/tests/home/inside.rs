use std::cell::RefCell;
use std::collections::BTreeSet;
use std::io::Write;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::mpsc as std_mpsc;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use team_api::client::Client;
use team_api::wire::{ScheduleStatus, canonical_home};
use team_clock::SystemClock;
use team_model::error::{Error, TeamdReason};
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use teamd::api::{Identity, Job, Shared};
use teamd::background::{Asked, Background};
use teamd::lease::{LeasePorts, PortsFactory};
use teamd::service::{self, Flow, Outside, Parts, Running};
use teamd::words::Recheck;
use tokio::sync::{mpsc, oneshot};

use super::{END_WAIT, Home, NOW, UID, seen};

pub const LISTEN_WAIT: Duration = Duration::from_secs(20);

thread_local! {
    static LOGGING: RefCell<Option<tracing::dispatcher::DefaultGuard>> = const { RefCell::new(None) };
}

pub fn unserved(what: &str) -> Error {
    Error::from(TeamdReason::RequestUnreadable(format!(
        "the test's teamd serves no {what}"
    )))
}

pub fn no_lease() -> PortsFactory {
    Arc::new(|| Err::<Box<dyn LeasePorts>, Error>(unserved("lease")))
}

pub struct Served {
    pub client: Client,
    pub engine: Engine,
}

impl Served {
    pub fn stop(self) {
        drop(self.client);
        self.engine.stop();
    }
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
        let deadline = Instant::now() + limit;
        while self.entered.load(Ordering::SeqCst) == 0 {
            if Instant::now() >= deadline {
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
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Log {
    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.0.lock().unwrap_or_else(PoisonError::into_inner)).into_owned()
    }
}

pub struct Serving {
    pub log: Log,
    server: JoinHandle<Result<(), Error>>,
}

impl Serving {
    pub fn join(self) -> thread::Result<Result<(), Error>> {
        self.server.join()
    }
}

pub fn serve_outside<O: Outside + Send + 'static>(parts: Parts, outside: O) -> Serving {
    let log = Log::default();
    let written = log.clone();
    let server = thread::spawn(move || {
        let subscriber = tracing_subscriber::fmt()
            .with_ansi(false)
            .with_writer(move || written.clone())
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
        runtime.block_on(service::serve_on(parts, outside))
    });
    Serving { log, server }
}

type Heard = (Arc<Shared>, Option<mpsc::UnboundedReceiver<Recheck>>);
type Beaten = std_mpsc::Sender<()>;

enum Order {
    Beat(Beaten),
    Drain,
}

struct Stage {
    orders: mpsc::UnboundedReceiver<Order>,
    ready: std_mpsc::Sender<Heard>,
}

impl Outside for Stage {
    fn standing(&self) -> (ScheduleStatus, Option<u32>) {
        (
            ScheduleStatus {
                last_run: None,
                last_exit: None,
            },
            None,
        )
    }

    fn ready(&mut self, shared: &Arc<Shared>) {
        let _ignored = self
            .ready
            .send((Arc::clone(shared), shared.rechecks.take_wanted()));
    }

    async fn next(&mut self, running: &Running<'_>) -> Flow {
        match self.orders.recv().await {
            Some(Order::Beat(beaten)) => {
                running.beat();
                let _ignored = beaten.send(());
                Flow::Go
            }
            Some(Order::Drain) => Flow::Drain("the test's stop".to_owned()),
            None => Flow::Stop,
        }
    }
}

pub struct Engine {
    pub shared: Arc<Shared>,
    pub log: Log,
    platform: Arc<FakePlatform>,
    home: PathBuf,
    rechecks: Mutex<Option<mpsc::UnboundedReceiver<Recheck>>>,
    orders: Option<mpsc::UnboundedSender<Order>>,
    server: Option<Serving>,
}

impl Engine {
    pub fn start(platform: Arc<FakePlatform>, parts: Parts) -> Self {
        let home = parts.home.clone();
        let rechecked = parts.asked.holds(Background::WordRechecks);
        let (orders, ordered) = mpsc::unbounded_channel();
        let (ready, listening) = std_mpsc::channel();
        let server = serve_outside(
            parts,
            Stage {
                orders: ordered,
                ready,
            },
        );
        let Ok((shared, wanted)) = listening.recv_timeout(LISTEN_WAIT) else {
            match server.join() {
                Ok(Err(error)) => panic!("teamd did not serve: {error}"),
                other => panic!("teamd did not listen: {other:?}"),
            }
        };
        let engine = Self {
            shared,
            log: server.log.clone(),
            platform,
            home,
            rechecks: Mutex::new(wanted),
            orders: Some(orders),
            server: Some(server),
        };
        if !rechecked {
            assert_eq!(
                engine.rechecks(),
                [Recheck::All],
                "teamd's start reads the words once"
            );
        }
        engine
    }

    pub fn platform(&self) -> &Arc<FakePlatform> {
        &self.platform
    }

    pub fn home(&self) -> &PathBuf {
        &self.home
    }

    pub fn client(&self) -> Client {
        Client::connect(&self.platform.runtime_dir(), &self.home).expect("teamd answers")
    }

    pub fn door(&self) -> (Client, team_api::client::Events) {
        super::door(
            self.platform.as_ref(),
            &self.platform.runtime_dir(),
            &self.home,
        )
    }

    pub fn log(&self) -> String {
        self.log.text()
    }

    pub fn beat(&self) {
        let (beaten, done) = std_mpsc::channel();
        self.orders
            .as_ref()
            .expect("a running engine")
            .send(Order::Beat(beaten))
            .expect("the engine takes the beat");
        done.recv_timeout(LISTEN_WAIT).expect("the engine beats");
    }

    pub fn rechecks(&self) -> Vec<Recheck> {
        let mut heard = self.rechecks.lock().unwrap_or_else(PoisonError::into_inner);
        let wanted = heard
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

    pub fn stop(self) {
        self.stop_within(END_WAIT);
    }

    pub fn stop_within(mut self, wait: Duration) {
        let server = self.server.take().expect("a running engine");
        let _ended = self
            .orders
            .as_ref()
            .expect("a running engine")
            .send(Order::Drain);
        assert!(
            seen(wait, || server.server.is_finished()),
            "teamd did not stop within {wait:?}:\n{}",
            self.log()
        );
        server
            .join()
            .expect("teamd's thread")
            .expect("teamd stops cleanly");
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        self.orders = None;
        if let Some(server) = self.server.take() {
            let _ended = server.join();
        }
    }
}

impl Home {
    pub fn parts(&self, jobs: &[Background]) -> Parts {
        Parts {
            asked: Asked::Only(jobs.iter().copied().collect()),
            clock: self.engine_clock(),
            ..parts(self.platform(), self.records(), self.code())
        }
    }

    pub fn serve(&self, jobs: &[Background]) -> Engine {
        self.serve_with(jobs, |_| {})
    }

    pub fn serve_with(&self, jobs: &[Background], change: impl FnOnce(&mut Parts)) -> Engine {
        let mut parts = self.parts(jobs);
        change(&mut parts);
        Engine::start(Arc::clone(self.platform()), parts)
    }

    pub fn serve_with_client(&self, jobs: &[Background]) -> Served {
        let engine = self.serve(jobs);
        Served {
            client: engine.client(),
            engine,
        }
    }
}
