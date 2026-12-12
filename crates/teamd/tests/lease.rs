#![cfg(test)]

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::io::{self, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError, mpsc as std_mpsc};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{
    LeaseAccept, LeaseAnchorRequest, LeaseAnswer, LeaseOutcome, LeaseReleaseRequest, LeaseState,
    LeaseSteal, LeaseTakeRequest, ReplayStatus, ScheduleStatus, canonical_home, socket_path,
};
use team_clock::{FakeClock, Timestamp};
use team_core::lease::Ports;
use team_core::ledger::Appended;
use team_core::sessions::Poll;
use team_core::writer::{Answer, Request};
use team_model::error::{Class, Error, Reason};
use team_model::lease::{Anchor, Lease, LocalLease, State, Time};
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_platform::socket::Peer;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit, Record, RecordRead, RecordWrite};
use team_vcs::vcs::Vcs;
use teamd::api::{Activity, Identity, Job, Shared, Snapshot, connection};
use teamd::doors::Doors;
use teamd::lease::{LeasePorts, LeaseService, PortsFactory};
use teamd::stream::KEEP_ALIVE;
use teamd::words::{Recheck, Rechecks};
use tempfile::TempDir;
use tokio::sync::{mpsc, oneshot, watch};

use team_harness::fake::FakeHarness;

fn unserved(what: &str) -> Error {
    Error::conflict(Reason::RequestUnreadable(format!(
        "the lease test's teamd serves no {what}"
    )))
}

const MACHINE: &str = "home-pc";
const NOW: &str = "2026-12-01T00:00:00Z";
const FRESH: &str = "2026-11-30T23:50:00Z";
const CALLER: u32 = 4_100_001;
const UID: u32 = 4242;
const LEDGER_ONE: &str = "{\"n\":1}\n";
const LEDGER_TWO: &str = "{\"n\":1}\n{\"n\":2}\n";
const LEDGER_THREE: &str = "{\"n\":1}\n{\"n\":2}\n{\"n\":3}\n";
const SCRIPT: &str = "#!/bin/sh\nexit 0\n";

struct Fakes {
    platform: Arc<FakePlatform>,
    vcs: Arc<FakeVcs>,
    clock: Arc<FakeClock>,
    harness: Arc<FakeHarness>,
}

impl LeasePorts for Fakes {
    fn ports(&self) -> Ports<'_> {
        Ports {
            platform: self.platform.as_ref(),
            vcs: self.vcs.as_ref(),
            clock: self.clock.as_ref(),
            harness: self.harness.as_ref(),
        }
    }
}

struct Teamd {
    root: TempDir,
    platform: Arc<FakePlatform>,
    vcs: Arc<FakeVcs>,
    clock: Arc<FakeClock>,
    home: PathBuf,
    appended: Arc<Mutex<Vec<Request>>>,
    refuse_appends: Arc<AtomicBool>,
    rechecks: Mutex<mpsc::UnboundedReceiver<Recheck>>,
    log: Log,
    stop: Option<oneshot::Sender<()>>,
    server: Option<JoinHandle<()>>,
}

#[derive(Clone, Default)]
struct Log(Arc<Mutex<Vec<u8>>>);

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
    fn text(&self) -> String {
        String::from_utf8_lossy(&self.0.lock().unwrap_or_else(PoisonError::into_inner)).into_owned()
    }
}

impl Drop for Teamd {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ignored = stop.send(());
        }
        if let Some(server) = self.server.take() {
            let _ignored = server.join();
        }
    }
}

impl Teamd {
    fn start() -> Teamd {
        let root = TempDir::new().expect("a temporary directory");
        let platform = Arc::new(FakePlatform::new(root.path()).expect("the fake platform"));
        platform.set_peer(Some(Peer {
            uid: UID,
            gid: UID,
            pid: Some(CALLER),
        }));
        platform.set_parent(CALLER, 1);
        let config = platform.config_dir();
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), format!("{MACHINE}\n")).expect("the machine is named");
        fs::create_dir_all(platform.runtime_dir()).expect("the runtime directory");
        let home = root.path().join("records");
        let code = root.path().join("code");
        fs::create_dir_all(&home).expect("the team home");
        fs::create_dir_all(code.join("bin")).expect("the code checkout");
        for name in ["team-ops-end", "team-timers"] {
            let path = code.join("bin").join(name);
            fs::write(&path, SCRIPT).expect("the script is written");
            fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("the script runs");
        }
        let vcs = Arc::new(FakeVcs::new(github()));
        let clock = Arc::new(FakeClock::new(at(NOW)));
        let harness = Arc::new(FakeHarness::with_sessions(Vec::new()));
        let factory: PortsFactory = {
            let (platform, vcs, clock) =
                (Arc::clone(&platform), Arc::clone(&vcs), Arc::clone(&clock));
            Arc::new(move || {
                Ok(Box::new(Fakes {
                    platform: Arc::clone(&platform),
                    vcs: Arc::clone(&vcs),
                    clock: Arc::clone(&clock),
                    harness: Arc::clone(&harness),
                }) as Box<dyn LeasePorts>)
            })
        };
        let appended = Arc::new(Mutex::new(Vec::new()));
        let refuse_appends = Arc::new(AtomicBool::new(false));
        let (stop, stopped) = oneshot::channel();
        let (ready, listening) = std_mpsc::channel();
        let (rechecks, wanted) = Rechecks::channel();
        let log = Log::default();
        let server = {
            let shared_platform = Arc::clone(&platform);
            let lease = LeaseService::new(factory, home.clone(), code);
            let home = home.clone();
            let appended = Arc::clone(&appended);
            let refuse_appends = Arc::clone(&refuse_appends);
            let log = log.clone();
            thread::spawn(move || {
                let subscriber = tracing_subscriber::fmt()
                    .with_ansi(false)
                    .with_writer(move || log.clone())
                    .finish();
                let _logging = tracing::subscriber::set_default(subscriber);
                serve(
                    shared_platform,
                    lease,
                    &home,
                    (appended, refuse_appends),
                    rechecks,
                    stopped,
                    &ready,
                );
            })
        };
        listening
            .recv_timeout(Duration::from_secs(20))
            .expect("teamd listens");
        Teamd {
            root,
            platform,
            vcs,
            clock,
            home,
            appended,
            refuse_appends,
            rechecks: Mutex::new(wanted),
            log,
            stop: Some(stop),
            server: Some(server),
        }
    }

    fn rechecks(&self) -> Vec<Recheck> {
        let mut wanted = self.rechecks.lock().unwrap_or_else(PoisonError::into_inner);
        std::iter::from_fn(|| wanted.try_recv().ok()).collect()
    }

    fn client(&self) -> Client {
        Client::connect(&self.platform.runtime_dir(), &self.home).expect("teamd answers")
    }

    fn tip(&self, ref_name: &str, file: &str) -> Option<String> {
        match self
            .vcs
            .read_record(&self.home, "origin", ref_name, file)
            .expect("the fake reads")
        {
            RecordRead::Found { tip, .. } => Some(tip),
            RecordRead::Absent | RecordRead::NoRemote | RecordRead::Unreachable(_) => None,
        }
    }

    fn write(&self, ref_name: &str, file: &str, bytes: &[u8]) -> String {
        let parent = self.tip(ref_name, file);
        match self
            .vcs
            .write_record(
                &self.home,
                "origin",
                ref_name,
                Record {
                    file,
                    bytes,
                    parent: parent.as_deref(),
                    message: "seeded by the test",
                },
            )
            .expect("the fake writes")
        {
            RecordWrite::Written(tip) => tip,
            other @ (RecordWrite::Rejected(_) | RecordWrite::Unreachable(_)) => {
                panic!("the seed was not written: {other:?}")
            }
        }
    }

    fn origin(&self, lease: &Lease) -> String {
        let bytes = serde_json::to_vec_pretty(lease).expect("the lease encodes");
        self.write("lease", "lease.json", &bytes)
    }

    fn mine(&self, lease: &Lease) -> String {
        let tip = self.origin(lease);
        let record = LocalLease::of(lease, &tip, Time::parse(NOW).expect("a time"));
        let state = self.platform.state_dir();
        fs::create_dir_all(&state).expect("the state directory");
        fs::write(
            state.join("lease.json"),
            serde_json::to_vec(&record).expect("the record encodes"),
        )
        .expect("the local record is written");
        tip
    }

    fn on_origin(&self) -> Lease {
        match self
            .vcs
            .read_record(&self.home, "origin", "lease", "lease.json")
            .expect("the fake reads")
        {
            RecordRead::Found { tip, bytes } => Lease::parse(&tip, &bytes).expect("a lease"),
            other @ (RecordRead::Absent | RecordRead::NoRemote | RecordRead::Unreachable(_)) => {
                panic!("origin holds no lease: {other:?}")
            }
        }
    }

    fn ledger_commit(&self, text: &str) -> String {
        self.write("records", "ledger.jsonl", text.as_bytes())
    }

    fn ledger_on_disk(&self, text: &str) {
        fs::write(self.home.join("ledger.jsonl"), text).expect("the ledger is written");
    }

    fn appended(&self) -> Vec<(String, Value)> {
        self.appended
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .iter()
            .map(|request| {
                (
                    request.writer.clone(),
                    serde_json::from_str(&request.event).expect("the event is JSON"),
                )
            })
            .collect()
    }

    fn root(&self) -> &Path {
        self.root.path()
    }
}

type Appends = (Arc<Mutex<Vec<Request>>>, Arc<AtomicBool>);

fn serve(
    platform: Arc<FakePlatform>,
    lease: LeaseService,
    home: &Path,
    (appended, refuse): Appends,
    rechecks: Rechecks,
    stopped: oneshot::Receiver<()>,
    ready: &std_mpsc::Sender<()>,
) {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime");
    runtime.block_on(async move {
        let socket = socket_path(&platform.runtime_dir(), home).expect("a socket path");
        let listener = platform
            .listen(&socket)
            .expect("teamd listens")
            .into_tokio()
            .expect("a tokio listener");
        let (jobs, mut queue) = mpsc::channel(16);
        let (_snapshot_sender, snapshot) = watch::channel(Arc::new(Snapshot {
            lines: 0,
            chain_head: None,
            replay: ReplayStatus {
                total: 0,
                bad: 0,
                versions: BTreeMap::new(),
                breaks: 0,
                unreadable: 0,
            },
            standing: 0,
            unextended: false,
            sessions: Arc::default(),
            effects: Arc::default(),
            kinds: HashMap::new(),
            notices: Arc::default(),
            words: Arc::default(),
            over: HashSet::new(),
        }));
        let (_schedule_sender, schedule) = watch::channel(ScheduleStatus {
            last_run: None,
            last_exit: None,
        });
        let (_stopping_sender, stopping) = watch::channel(false);
        let shared = Arc::new(Shared {
            platform: platform.clone(),
            identity: Identity {
                team_home: canonical_home(home).expect("the home"),
                started_at: NOW.to_owned(),
                uid: UID,
                user: "daniel".to_owned(),
            },
            jobs,
            snapshot,
            schedule,
            beating: watch::channel(None).1,
            activity: Activity::new(tokio::time::Instant::now()),
            lease,
            observe: Arc::new(|| Ok(Vec::new())),
            poll: Arc::new(tokio::sync::Mutex::new(Poll::new())),
            code: home.to_path_buf(),
            intake: teamd::reports::Intake::default(),
            vcs: Arc::new(|| Err(unserved("GitHub"))),
            harness: Arc::new(|| Err(unserved("a harness"))),
            doors: Doors::new(),
            staging: home.join("staged"),
            keep_alive: KEEP_ALIVE,
            rechecks,
            inbox: teamd::inbox::Keeper::new(home),
            interrupted: teamd::notices::Interrupted::default(),
            acting: teamd::acting::Acting::new(canonical_home(home).expect("the home")),
            openings: tokio::sync::Mutex::default(),
        });
        tokio::spawn(async move {
            while let Some(job) = queue.recv().await {
                match job {
                    Job::Append(request, _, reply) => {
                        let answer = if refuse.load(Ordering::SeqCst) {
                            Err(Error::conflict(Reason::RequestUnreadable(
                                "the test refuses appends".to_owned(),
                            )))
                        } else {
                            Ok(Answer {
                                appended: Appended {
                                    push: false,
                                    inbox: false,
                                    task: "team".to_owned(),
                                    kind: "ledger-accepted".to_owned(),
                                    warnings: Vec::new(),
                                },
                                already: false,
                            })
                        };
                        appended
                            .lock()
                            .unwrap_or_else(PoisonError::into_inner)
                            .push(request);
                        let _ignored = reply.send(answer);
                    }
                    Job::Stop => break,
                    Job::Conversations { reply, .. } => {
                        let _ignored = reply.send(Err(unserved("a conversations read")));
                    }
                    Job::AppendAll(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a batch")));
                    }
                    Job::Recorded { reply, .. } => {
                        let _ignored = reply.send(Err(unserved("a report")));
                    }
                    Job::Owed(reply) => {
                        let _ignored = reply.send(Err(unserved("a notice")));
                    }
                    Job::Inbox(_, reply) => {
                        let _ignored = reply.send(Err(unserved("the inbox")));
                    }
                    Job::Owes(_, reply) => {
                        let _ignored = reply.send(Err(unserved("an owe")));
                    }
                    Job::Queue(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a read of the queue")));
                    }
                    Job::Memory(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a memory")));
                    }
                    Job::Findings(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a findings change")));
                    }
                    Job::QueueChange(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a change of the queue")));
                    }
                }
            }
        });
        ready.send(()).expect("the test waits");
        let mut stopped = stopped;
        loop {
            tokio::select! {
                accepted = listener.accept() => {
                    let (stream, _) = accepted.expect("a connection");
                    tokio::spawn(connection(Arc::clone(&shared), stream, stopping.clone()));
                }
                _ = &mut stopped => break,
            }
        }
    });
}

fn github() -> ScriptedGithub {
    ScriptedGithub {
        prs: Vec::new(),
        reachable: true,
        rate_limit: RateLimit {
            limit: 5000,
            remaining: 5000,
            used: 0,
            reset: 0,
        },
        login: Login {
            name: "worker".to_owned(),
            kind: LoginKind::Worker,
        },
    }
}

fn at(text: &str) -> Timestamp {
    text.parse().expect("a timestamp")
}

fn held(holder: &str, epoch: u64, renewed: &str) -> Lease {
    Lease {
        holder: Some(holder.to_owned()),
        epoch,
        state: State::Held,
        taken_at: Some(renewed.to_owned()),
        renewed_at: Some(renewed.to_owned()),
        ttl_minutes: 60,
        stolen_from: None,
        anchor: None,
    }
}

fn released(holder: &str, epoch: u64) -> Lease {
    Lease {
        state: State::Released,
        ..held(holder, epoch, FRESH)
    }
}

fn anchored(lease: Lease, ledger: &str) -> Lease {
    Lease {
        anchor: Some(Anchor::of(ledger.as_bytes())),
        ..lease
    }
}

fn written(text: &str) -> LeaseAnswer {
    LeaseAnswer {
        outcome: LeaseOutcome::Written,
        text: text.to_owned(),
        holder: None,
        lines: None,
        warnings: Vec::new(),
    }
}

fn refused(error: &Error) -> (Class, &str) {
    (error.class, error.reason.id())
}

fn accept(lines: Option<&str>) -> LeaseTakeRequest {
    LeaseTakeRequest {
        steal: None,
        accept_ledger: Some(LeaseAccept {
            lines: lines.map(str::to_owned),
        }),
    }
}

fn both(holder: Option<&str>, lines: Option<&str>) -> LeaseTakeRequest {
    LeaseTakeRequest {
        steal: Some(LeaseSteal {
            shown: holder.map(str::to_owned),
            holder: holder.map(str::to_owned),
        }),
        ..accept(lines)
    }
}

fn anchor_json(text: &str) -> Value {
    let anchor = Anchor::of(text.as_bytes());
    json!({"lines": anchor.lines, "head": anchor.head})
}

#[test]
fn status_answers_the_lease_on_origin_as_seen_from_this_machine() {
    let teamd = Teamd::start();
    teamd.origin(&held("laptop", 3, FRESH));
    let status = teamd.client().lease_status().expect("the status");
    let lease = status.lease;
    assert_eq!(
        (
            lease.holder.as_deref(),
            lease.epoch,
            lease.state,
            lease.mine,
            lease.confirmed
        ),
        (Some("laptop"), 3, LeaseState::Held, false, true)
    );
    assert_eq!((status.unconfirmed, lease.fenced_now), (None, None));
}

#[test]
fn a_status_that_fences_answers_the_fence_line_once() {
    let teamd = Teamd::start();
    teamd.mine(&held(MACHINE, 2, FRESH));
    teamd.origin(&held("laptop", 3, FRESH));
    let client = teamd.client();
    let lease = client.lease_status().expect("the status").lease;
    let fence = lease.fenced_now.expect("the fence line");
    assert!(
        fence.starts_with(
            "home-pc no longer holds the lease: laptop holds it (epoch 3); fenced home-pc: "
        ),
        "{fence}"
    );
    assert!(lease.fenced.is_some());
    assert!(teamd.platform.state_dir().join("fenced").exists());
    let again = client.lease_status().expect("the status").lease;
    assert_eq!((again.fenced.is_some(), again.fenced_now), (true, None));
    assert_eq!(
        teamd.log.text().matches(&fence).count(),
        1,
        "{}",
        teamd.log.text()
    );
}

#[test]
fn check_answers_the_holding_line_and_refuses_a_lease_held_elsewhere() {
    let teamd = Teamd::start();
    teamd.mine(&held(MACHINE, 2, FRESH));
    assert_eq!(
        teamd.client().lease_check().expect("held").line,
        "home-pc holds the lease, epoch 2"
    );
    let elsewhere = Teamd::start();
    elsewhere.origin(&held("laptop", 3, FRESH));
    let error = elsewhere
        .client()
        .lease_check()
        .expect_err("held elsewhere");
    assert_eq!(refused(&error), (Class::Refused, "lease_held_elsewhere"));
}

#[test]
fn a_take_of_a_released_lease_holds_it_and_appends_nothing() {
    let teamd = Teamd::start();
    teamd.origin(&released("laptop", 3));
    assert_eq!(
        teamd
            .client()
            .lease_take(&LeaseTakeRequest::default())
            .expect("taken"),
        written("home-pc holds the lease, epoch 4")
    );
    assert_eq!(teamd.on_origin().holder.as_deref(), Some(MACHINE));
    assert_eq!(teamd.appended(), Vec::new());
    assert_eq!(
        teamd.rechecks(),
        [Recheck::All],
        "a take reads every word in force again"
    );
}

#[test]
fn a_steal_asks_naming_the_holder_then_takes_once_the_name_is_typed() {
    let teamd = Teamd::start();
    teamd.origin(&held("laptop", 3, FRESH));
    let client = teamd.client();
    let asked = client
        .lease_take(&LeaseTakeRequest {
            steal: Some(LeaseSteal::default()),
            accept_ledger: None,
        })
        .expect("asked");
    assert_eq!(
        (asked.outcome, asked.holder.as_deref()),
        (LeaseOutcome::Ask, Some("laptop"))
    );
    assert!(
        asked
            .text
            .starts_with("The lease: holder: laptop, epoch 3,"),
        "{}",
        asked.text
    );
    assert_eq!(teamd.rechecks(), [], "an ask takes nothing");
    let stolen = client
        .lease_take(&LeaseTakeRequest {
            steal: Some(LeaseSteal {
                shown: Some("laptop".to_owned()),
                holder: Some("laptop".to_owned()),
            }),
            accept_ledger: None,
        })
        .expect("stolen");
    assert_eq!(
        stolen,
        written("home-pc holds the lease, epoch 4, stolen from laptop")
    );
    assert_eq!(teamd.on_origin().stolen_from.as_deref(), Some("laptop"));
    assert_eq!(teamd.rechecks(), [Recheck::All]);
}

#[test]
fn a_steal_that_asks_on_a_lost_reading_names_the_holder_after_the_fence_and_the_typed_steal_clears_it()
 {
    let teamd = Teamd::start();
    teamd.mine(&held(MACHINE, 2, FRESH));
    teamd.origin(&held("laptop", 3, FRESH));
    let client = teamd.client();
    let asked = client
        .lease_take(&LeaseTakeRequest {
            steal: Some(LeaseSteal::default()),
            accept_ledger: None,
        })
        .expect("asked");
    assert_eq!(
        (asked.outcome, asked.holder.as_deref()),
        (LeaseOutcome::Ask, Some("laptop"))
    );
    let (fence, prompt) = asked.text.split_once('\n').expect("two parts");
    assert!(fence.contains("fenced home-pc"), "{fence}");
    assert_eq!(
        teamd.log.text().matches(fence).count(),
        1,
        "{}",
        teamd.log.text()
    );
    assert!(
        prompt.starts_with("The lease: holder: laptop, epoch 3,"),
        "{prompt}"
    );
    assert!(teamd.platform.state_dir().join("fenced").exists());
    let stolen = client
        .lease_take(&LeaseTakeRequest {
            steal: Some(LeaseSteal {
                shown: Some("laptop".to_owned()),
                holder: Some("laptop".to_owned()),
            }),
            accept_ledger: None,
        })
        .expect("stolen");
    assert_eq!(
        stolen,
        written("home-pc holds the lease, epoch 4, stolen from laptop")
    );
    assert!(!teamd.platform.state_dir().join("fenced").exists());
}

#[test]
fn a_mistyped_steal_is_refused_and_leaves_the_lease_as_it_was() {
    let teamd = Teamd::start();
    let tip = teamd.origin(&held("laptop", 3, FRESH));
    let error = teamd
        .client()
        .lease_take(&LeaseTakeRequest {
            steal: Some(LeaseSteal {
                shown: Some("laptop".to_owned()),
                holder: Some("lapto".to_owned()),
            }),
            accept_ledger: None,
        })
        .expect_err("mistyped");
    assert_eq!(refused(&error), (Class::Refused, "steal_mistyped"));
    assert_eq!(teamd.tip("lease", "lease.json"), Some(tip));
    assert_eq!(teamd.rechecks(), []);
}

#[test]
fn a_take_with_accept_ledger_asks_for_the_count_then_takes_and_appends_ledger_accepted() {
    let teamd = Teamd::start();
    teamd.origin(&anchored(released("laptop", 3), LEDGER_THREE));
    teamd.ledger_on_disk(LEDGER_ONE);
    let client = teamd.client();
    let asked = client.lease_take(&accept(None)).expect("asked");
    assert_eq!(
        (asked.outcome, asked.holder.as_deref(), asked.lines),
        (LeaseOutcome::Ask, None, Some(1))
    );
    assert!(
        asked.text.starts_with("The team home's ledger has 1 lines"),
        "{}",
        asked.text
    );
    assert_eq!(teamd.appended(), Vec::new());
    assert_eq!(
        client.lease_take(&accept(Some("1"))).expect("accepted"),
        written("home-pc holds the lease, epoch 4, accepting the ledger at line 1")
    );
    assert_eq!(
        teamd.appended(),
        vec![(
            "teamd".to_owned(),
            json!({
                "ts": NOW,
                "task": "team",
                "event": "ledger-accepted",
                "machine": MACHINE,
                "epoch": 4,
                "anchor": anchor_json(LEDGER_THREE),
                "ledger": anchor_json(LEDGER_ONE),
            })
        )]
    );
}

#[test]
fn a_take_with_accept_ledger_whose_line_is_not_appended_is_taken_with_a_warning_and_the_whole_line_in_the_log()
 {
    for (lease, request) in [
        (released("laptop", 3), accept(Some("1"))),
        (held("laptop", 3, FRESH), both(Some("laptop"), Some("1"))),
    ] {
        let teamd = Teamd::start();
        teamd.origin(&anchored(lease, LEDGER_THREE));
        teamd.ledger_on_disk(LEDGER_ONE);
        teamd.refuse_appends.store(true, Ordering::SeqCst);
        let answer = teamd.client().lease_take(&request).expect("taken");
        assert_eq!(answer.outcome, LeaseOutcome::Written);
        assert_eq!(answer.warnings.len(), 1, "{:?}", answer.warnings);
        let warning = &answer.warnings[0];
        assert!(
            warning.starts_with(
                "the lease is taken, but teamd did not append its ledger-accepted line: "
            ),
            "{warning}"
        );
        assert!(
            warning.ends_with("the test refuses appends; its log holds the line"),
            "{warning}"
        );
        let log = teamd.log.text();
        let warned: Vec<&str> = log
            .lines()
            .filter(|line| line.contains(" WARN ") && line.contains("ledger-accepted"))
            .collect();
        assert_eq!(warned.len(), 1, "{log}");
        let at = warned[0].find('{').expect("the line in the log");
        assert_eq!(
            serde_json::from_str::<Value>(&warned[0][at..]).expect("the whole line"),
            json!({
                "ts": NOW,
                "task": "team",
                "event": "ledger-accepted",
                "machine": MACHINE,
                "epoch": 4,
                "anchor": anchor_json(LEDGER_THREE),
                "ledger": anchor_json(LEDGER_ONE),
            })
        );
        assert_eq!(teamd.on_origin().holder.as_deref(), Some(MACHINE));
    }
}

#[test]
fn a_take_with_both_asks_for_the_holder_then_the_count_and_appends_ledger_accepted_on_both() {
    let teamd = Teamd::start();
    let tip = teamd.origin(&anchored(held("laptop", 3, FRESH), LEDGER_THREE));
    teamd.ledger_on_disk(LEDGER_ONE);
    let client = teamd.client();
    let asked = client.lease_take(&both(None, None)).expect("asked");
    assert_eq!(
        (asked.outcome, asked.holder.as_deref(), asked.lines),
        (LeaseOutcome::Ask, Some("laptop"), None)
    );
    let asked = client
        .lease_take(&both(Some("laptop"), None))
        .expect("asked again");
    assert_eq!(
        (asked.outcome, asked.holder.as_deref(), asked.lines),
        (LeaseOutcome::Ask, None, Some(1))
    );
    let error = client
        .lease_take(&both(Some("laptop"), Some("2")))
        .expect_err("a wrong count");
    assert_eq!(error.class, Class::Refused);
    assert_eq!(teamd.tip("lease", "lease.json"), Some(tip));
    assert_eq!(teamd.appended(), Vec::new());
    assert_eq!(
        client
            .lease_take(&both(Some("laptop"), Some("1")))
            .expect("taken"),
        written(
            "home-pc holds the lease, epoch 4, stolen from laptop, accepting the ledger at line 1"
        )
    );
    let lease = teamd.on_origin();
    assert_eq!(lease.stolen_from.as_deref(), Some("laptop"));
    assert_eq!(lease.anchor, Some(Anchor::of(LEDGER_ONE.as_bytes())));
    assert_eq!(
        teamd.appended(),
        vec![(
            "teamd".to_owned(),
            json!({
                "ts": NOW,
                "task": "team",
                "event": "ledger-accepted",
                "machine": MACHINE,
                "epoch": 4,
                "anchor": anchor_json(LEDGER_THREE),
                "ledger": anchor_json(LEDGER_ONE),
            })
        )]
    );
}

#[test]
fn a_take_on_a_ledger_that_does_not_extend_the_anchor_is_refused_and_appends_nothing() {
    let teamd = Teamd::start();
    let tip = teamd.origin(&anchored(released("laptop", 3), LEDGER_THREE));
    teamd.ledger_on_disk("{\"n\":9}\n{\"n\":8}\n");
    let error = teamd
        .client()
        .lease_take(&LeaseTakeRequest::default())
        .expect_err("refused");
    assert_eq!(refused(&error), (Class::Refused, "ledger_not_extending"));
    assert!(error.to_string().contains("it has 2 lines"), "{error}");
    assert_eq!(teamd.tip("lease", "lease.json"), Some(tip));
    assert_eq!(teamd.appended(), Vec::new());
}

#[test]
fn a_renew_moves_the_renewal_time_and_keeps_the_epoch() {
    let teamd = Teamd::start();
    teamd.mine(&held(MACHINE, 2, FRESH));
    teamd.clock.advance(Duration::from_secs(300));
    assert_eq!(
        teamd.client().lease_renew().expect("renewed"),
        written("home-pc renewed the lease, epoch 2")
    );
    assert_eq!(
        teamd.on_origin().renewed_at.as_deref(),
        Some("2026-12-01T00:05:00Z")
    );
}

#[test]
fn a_release_releases_the_lease_and_one_with_a_commit_anchors_it_there() {
    let teamd = Teamd::start();
    teamd.mine(&held(MACHINE, 2, FRESH));
    assert_eq!(
        teamd
            .client()
            .lease_release(&LeaseReleaseRequest::default())
            .expect("released"),
        written("home-pc released the lease, epoch 2")
    );
    assert_eq!(teamd.on_origin().state, State::Released);
    let anchoring = Teamd::start();
    anchoring.mine(&anchored(held(MACHINE, 2, FRESH), LEDGER_TWO));
    let commit = anchoring.ledger_commit(LEDGER_THREE);
    assert_eq!(
        anchoring
            .client()
            .lease_release(&LeaseReleaseRequest {
                commit: Some(commit)
            })
            .expect("released"),
        written("home-pc released the lease, epoch 2, anchored at line 3")
    );
    assert_eq!(
        anchoring.on_origin().anchor,
        Some(Anchor::of(LEDGER_THREE.as_bytes()))
    );
}

#[test]
fn a_lease_write_by_a_caller_the_socket_names_no_process_of_is_refused_and_moves_nothing() {
    let teamd = Teamd::start();
    let tip = teamd.mine(&held(MACHINE, 4, FRESH));
    teamd.platform.set_peer(Some(Peer {
        uid: UID,
        gid: UID,
        pid: None,
    }));
    let client = teamd.client();
    let error = client.lease_renew().expect_err("a renew by who knows whom");
    assert_eq!(refused(&error), (Class::Refused, "post_refused"), "{error}");
    assert!(
        error
            .to_string()
            .contains("teamd cannot tell who calls: the socket names no process"),
        "{error}"
    );
    client.lease_status().expect("a status resolves nobody");
    assert_eq!(teamd.tip("lease", "lease.json"), Some(tip));
}

#[test]
fn an_anchor_moves_the_anchor_and_one_already_there_changes_nothing() {
    let teamd = Teamd::start();
    teamd.mine(&anchored(held(MACHINE, 2, FRESH), LEDGER_TWO));
    let commit = teamd.ledger_commit(LEDGER_THREE);
    let client = teamd.client();
    let request = LeaseAnchorRequest { commit };
    assert_eq!(
        client.lease_anchor(&request).expect("anchored"),
        written("home-pc anchored the lease at line 3, epoch 2")
    );
    assert_eq!(
        client.lease_anchor(&request).expect("anchored"),
        LeaseAnswer {
            outcome: LeaseOutcome::Nothing,
            ..written("the lease is already anchored at line 3")
        }
    );
}

#[test]
fn a_lease_verb_on_a_machine_with_no_name_is_refused_naming_the_setting() {
    let teamd = Teamd::start();
    fs::remove_file(teamd.platform.config_dir().join("machine")).expect("the name is removed");
    let error = teamd.client().lease_check().expect_err("refused");
    assert_eq!(refused(&error), (Class::Refused, "machine_unnamed"));
    assert!(teamd.root().exists());
}
