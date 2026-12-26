#![cfg(test)]

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use serde_json::Value;
use team_clock::{FakeClock, Timestamp};
use team_core::lease::Ports;
use team_harness::fake::FakeHarness;
use team_harness::harness::Harness;
use team_harness::listing::SessionListing;
use team_model::error::Class;
use team_model::lease::{Lease, LocalLease, State, Time};
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit, Record, RecordRead, RecordWrite};
use team_vcs::vcs::Vcs;
use teamd::lease::{LeasePorts, LeaseService, PortsFactory};
use teamd::watch;
use tempfile::TempDir;

const MACHINE: &str = "home-pc";
const LIMIT: Duration = Duration::from_secs(30);
const NOW: &str = "2026-12-01T00:00:00Z";
const MINUTE_ON: &str = "2026-12-01T00:01:00Z";
const TWO_ON: &str = "2026-12-01T00:02:00Z";
const HOURS_AHEAD: &str = "2026-12-01T08:00:00Z";
const FRESH: &str = "2026-11-30T23:50:00Z";
const OPS_END: &str = "#!/bin/sh\nexit 0\n";
const TIMERS: &str = "#!/bin/sh\necho \"$*\" >> \"$0.log\"\n";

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

struct World {
    _root: TempDir,
    platform: Arc<FakePlatform>,
    vcs: Arc<FakeVcs>,
    clock: Arc<FakeClock>,
    harness: Arc<FakeHarness>,
    home: PathBuf,
    code: PathBuf,
    lease: LeaseService,
}

impl World {
    fn new() -> World {
        World::with_sessions(Vec::new())
    }

    fn with_sessions(sessions: Vec<SessionListing>) -> World {
        let root = TempDir::new().expect("a temporary directory");
        let platform = Arc::new(FakePlatform::new(root.path()).expect("the fake platform"));
        let config = platform.config_dir();
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), format!("{MACHINE}\n")).expect("the machine is named");
        let home = root.path().join("records");
        let code = root.path().join("code");
        fs::create_dir_all(&home).expect("the team home");
        fs::create_dir_all(code.join("bin")).expect("the code checkout");
        for (name, script) in [("team-ops-end", OPS_END), ("team-timers", TIMERS)] {
            let path = code.join("bin").join(name);
            fs::write(&path, script).expect("the script is written");
            fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("the script runs");
        }
        let vcs = Arc::new(FakeVcs::new(github()));
        let clock = Arc::new(FakeClock::new(at(NOW)));
        let harness = Arc::new(FakeHarness::with_sessions(sessions));
        let factory: PortsFactory = {
            let (platform, vcs, clock, harness) = (
                Arc::clone(&platform),
                Arc::clone(&vcs),
                Arc::clone(&clock),
                Arc::clone(&harness),
            );
            Arc::new(move || {
                Ok(Box::new(Fakes {
                    platform: Arc::clone(&platform),
                    vcs: Arc::clone(&vcs),
                    clock: Arc::clone(&clock),
                    harness: Arc::clone(&harness),
                }) as Box<dyn LeasePorts>)
            })
        };
        let lease = LeaseService::new(factory, home.clone(), code.clone());
        World {
            _root: root,
            platform,
            vcs,
            clock,
            harness,
            home,
            code,
            lease,
        }
    }

    fn tip(&self) -> Option<String> {
        match self
            .vcs
            .read_record(&self.home, "origin", "lease", "lease.json")
            .expect("the fake reads")
        {
            RecordRead::Found { tip, .. } => Some(tip),
            RecordRead::Absent
            | RecordRead::NoRemote
            | RecordRead::Unreachable(_)
            | RecordRead::LoginRefused(_) => None,
        }
    }

    fn origin(&self, lease: &Lease) -> String {
        let bytes = serde_json::to_vec_pretty(lease).expect("the lease encodes");
        let parent = self.tip();
        match self
            .vcs
            .write_record(
                &self.home,
                "origin",
                "lease",
                Record {
                    file: "lease.json",
                    bytes: &bytes,
                    parent: parent.as_deref(),
                    message: "seeded by the test",
                },
            )
            .expect("the fake writes")
        {
            RecordWrite::Written(tip) => tip,
            other @ (RecordWrite::Rejected(_)
            | RecordWrite::Unreachable(_)
            | RecordWrite::LoginRefused(_)) => {
                panic!("the seed was not written: {other:?}")
            }
        }
    }

    fn recorded(&self, lease: &Lease) -> String {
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

    fn probe(&self) -> Value {
        serde_json::from_slice(
            &fs::read(self.platform.state_dir().join("probe.json")).expect("the probe"),
        )
        .expect("the probe parses")
    }

    fn fenced(&self) -> bool {
        self.platform.state_dir().join("fenced").exists()
    }

    fn timers(&self) -> Vec<String> {
        fs::read_to_string(self.code.join("bin").join("team-timers.log"))
            .unwrap_or_default()
            .lines()
            .map(str::to_owned)
            .collect()
    }

    fn live(&self) -> Vec<String> {
        self.harness
            .list(false, LIMIT)
            .expect("the fake lists")
            .into_iter()
            .filter_map(|session| session.name)
            .collect()
    }

    fn a_minute_on(&self) {
        self.clock.advance(Duration::from_secs(60));
    }
}

fn github() -> ScriptedGithub {
    ScriptedGithub {
        capabilities: Default::default(),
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

fn held(holder: &str, epoch: u64) -> Lease {
    Lease {
        holder: Some(holder.to_owned()),
        epoch,
        state: State::Held,
        taken_at: Some(FRESH.to_owned()),
        renewed_at: Some(FRESH.to_owned()),
        ttl_minutes: 60,
        stolen_from: None,
        anchor: None,
    }
}

fn released(holder: &str, epoch: u64) -> Lease {
    Lease {
        state: State::Released,
        ..held(holder, epoch)
    }
}

fn session(id: &str, name: &str) -> SessionListing {
    SessionListing {
        id: Some(id.to_owned()),
        name: Some(name.to_owned()),
        state: Some("running".to_owned()),
        ..SessionListing::default()
    }
}

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime")
}

#[test]
fn the_watch_writes_the_probe_each_interval_with_the_lease_it_read() {
    let world = World::new();
    let tip = world.recorded(&held(MACHINE, 2));
    let runtime = runtime();
    for (checked_at, epoch, unchanged) in [(NOW, 2, 0), (MINUTE_ON, 2, 60), (TWO_ON, 3, 0)] {
        if epoch == 3 {
            world.recorded(&held(MACHINE, 3));
        }
        let read = runtime
            .block_on(watch::tick(&world.lease))
            .expect("the lease is read");
        assert_eq!(read, format!("home-pc holds the lease, epoch {epoch}"));
        let probe = world.probe();
        assert_eq!(probe["checked_at"], checked_at);
        assert_eq!(probe["reachable"], true);
        assert_eq!(probe["lease"]["holder"], MACHINE);
        assert_eq!(probe["lease"]["epoch"], epoch);
        assert_eq!(probe["unchanged_seconds"], unchanged);
        if epoch == 2 {
            assert_eq!(probe["tip"], tip.as_str());
        }
        world.a_minute_on();
    }
    assert!(!world.fenced());
    assert!(world.timers().is_empty());
}

#[test]
fn a_watch_after_the_clock_went_back_rewrites_this_machines_probe_and_renews_its_lease() {
    let world = World::new();
    world.recorded(&Lease {
        renewed_at: Some(HOURS_AHEAD.to_owned()),
        ..held(MACHINE, 2)
    });
    let runtime = runtime();
    let read = runtime
        .block_on(watch::tick(&world.lease))
        .expect("the lease is renewed");
    assert_eq!(read, "home-pc renewed the lease, epoch 2");
    let probe = world.probe();
    assert_eq!(probe["checked_at"], NOW);
    assert_eq!(probe["lease"]["renewed_at"], NOW);
    assert_eq!(probe["lease"]["epoch"], 2);
    assert!(!world.fenced());
    assert!(world.timers().is_empty());
    let tip = probe["tip"].clone();
    world.a_minute_on();
    let read = runtime
        .block_on(watch::tick(&world.lease))
        .expect("the lease is read");
    assert_eq!(read, "home-pc holds the lease, epoch 2");
    assert_eq!(world.probe()["tip"], tip, "a second pass writes nothing");
}

#[test]
fn a_watch_leaves_another_machines_lease_stamped_ahead_as_it_is() {
    let world = World::new();
    world.recorded(&released(MACHINE, 2));
    let tip = world.origin(&Lease {
        renewed_at: Some(HOURS_AHEAD.to_owned()),
        ..held("laptop", 3)
    });
    let error = runtime()
        .block_on(watch::tick(&world.lease))
        .expect_err("the lease is held elsewhere");
    assert_eq!(error.reason.id(), "lease_held_elsewhere");
    assert_eq!(world.probe()["tip"], tip.as_str());
    assert!(!world.fenced());
}

#[test]
fn an_unreachable_origin_writes_an_unreachable_probe_and_fences_nothing() {
    let world = World::with_sessions(vec![session("b1", "T5-builder")]);
    let tip = world.recorded(&held(MACHINE, 2));
    let runtime = runtime();
    runtime
        .block_on(watch::tick(&world.lease))
        .expect("the lease is read");
    world.origin(&held("laptop", 3));
    world.vcs.set_reachable(false);
    world.a_minute_on();
    let error = runtime
        .block_on(watch::tick(&world.lease))
        .expect_err("origin is down");
    assert_eq!(
        (error.class, error.reason.id()),
        (Class::Unavailable, "github_unreachable")
    );
    let probe = world.probe();
    assert_eq!(probe["checked_at"], MINUTE_ON);
    assert_eq!(probe["reachable"], false);
    assert_eq!(probe["tip"], tip.as_str());
    assert_eq!(probe["lease"]["holder"], MACHINE);
    assert!(!world.fenced());
    assert!(world.timers().is_empty());
    assert_eq!(world.live(), ["T5-builder"]);
}

#[test]
fn a_lost_reading_fences_at_once_and_never_again_while_fenced() {
    let world = World::with_sessions(vec![session("b1", "T5-builder")]);
    world.recorded(&held(MACHINE, 2));
    world.origin(&held("laptop", 3));
    let runtime = runtime();
    let error = runtime
        .block_on(watch::tick(&world.lease))
        .expect_err("the lease is lost");
    assert_eq!(
        (error.class, error.reason.id()),
        (Class::Refused, "lease_lost_fenced")
    );
    assert!(world.fenced());
    assert!(world.live().is_empty());
    assert_eq!(world.timers(), ["disable"]);
    let fence = fs::read(world.platform.state_dir().join("fenced")).expect("the fence");
    for _ in 0..2 {
        world.a_minute_on();
        let read = runtime
            .block_on(watch::tick(&world.lease))
            .expect("a fenced machine's watch fences nothing more");
        assert!(read.starts_with("fenced since"), "{read}");
        assert_eq!(world.probe()["lease"]["holder"], "laptop");
    }
    assert_eq!(world.timers(), ["disable"]);
    assert_eq!(
        fs::read(world.platform.state_dir().join("fenced")).expect("the fence"),
        fence
    );
}

#[test]
fn a_handoffs_release_seen_by_the_old_holders_watch_fences_nothing() {
    let world = World::with_sessions(vec![session("b1", "T5-builder")]);
    world.recorded(&released(MACHINE, 2));
    world.origin(&held("laptop", 3));
    let error = runtime()
        .block_on(watch::tick(&world.lease))
        .expect_err("the lease is held elsewhere");
    assert_eq!(
        (error.class, error.reason.id()),
        (Class::Refused, "lease_held_elsewhere")
    );
    assert_eq!(world.probe()["lease"]["holder"], "laptop");
    assert!(!world.fenced());
    assert!(world.timers().is_empty());
    assert_eq!(world.live(), ["T5-builder"]);
}

#[test]
fn the_watch_reads_at_once_then_each_interval_and_stops_with_serve() {
    let world = World::new();
    world.recorded(&held(MACHINE, 2));
    let runtime = runtime();
    let (stop, stopping) = tokio::sync::watch::channel(false);
    let platform = Arc::clone(&world.platform);
    let probe = platform.state_dir().join("probe.json");
    runtime.block_on(async {
        let watching = tokio::spawn(watch::run(
            world.lease.clone(),
            Duration::from_millis(50),
            stopping,
        ));
        let first = tokio::time::timeout(Duration::from_secs(20), async {
            while !probe.exists() {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await;
        assert!(first.is_ok(), "the watch read at once");
        fs::remove_file(&probe).expect("the probe is removed");
        world.a_minute_on();
        let next = tokio::time::timeout(Duration::from_secs(20), async {
            while !probe.exists() {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await;
        assert!(next.is_ok(), "the watch read again an interval on");
        stop.send_replace(true);
        let stopped = tokio::time::timeout(Duration::from_secs(20), watching).await;
        assert!(
            matches!(stopped, Ok(Ok(()))),
            "the watch stops when serve does"
        );
    });
    assert_eq!(world.probe()["lease"]["epoch"], 2);
}
