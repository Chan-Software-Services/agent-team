#![cfg(test)]

mod common;
mod home;

use std::collections::BTreeSet;
use std::fs;
use std::os::unix::fs::PermissionsExt as _;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::channel;
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use home::{END_WAIT, Engine, Home, MACHINE, NOW, answer, lease_on_origin, posted, until};
use serde_json::json;
use team_api::client::{Client, Events};
use team_api::wire::{AppendRequest, StreamFrame};
use team_clock::{Clock as _, SystemClock};
use team_core::lease::Ports;
use team_harness::fake::FakeHarness;
use team_model::chain;
use team_model::lease::{Anchor, Lease, LocalLease, PROBE, Probe, RECORD, State, Time};
use team_platform::fake::FakePlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit, Record, RecordWrite};
use team_vcs::vcs::Vcs as _;
use teamd::api::SharedClock;
use teamd::background::{Asked, Background};
use teamd::lease::{LeasePorts, PortsFactory};

const WAIT: Duration = Duration::from_secs(20);
const BLOCKED_AFTER: Duration = Duration::from_millis(300);
const APPENDS: usize = 50;
const BEATS: usize = 5;

struct Fakes {
    platform: Arc<FakePlatform>,
    vcs: Arc<FakeVcs>,
    clock: SharedClock,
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

fn lease_ports(
    platform: &Arc<FakePlatform>,
    vcs: &Arc<FakeVcs>,
    clock: SharedClock,
) -> PortsFactory {
    let platform = Arc::clone(platform);
    let vcs = Arc::clone(vcs);
    let harness = Arc::new(FakeHarness::with_sessions(Vec::new()));
    Arc::new(move || {
        Ok(Box::new(Fakes {
            platform: Arc::clone(&platform),
            vcs: Arc::clone(&vcs),
            clock: Arc::clone(&clock),
            harness: Arc::clone(&harness),
        }) as Box<dyn LeasePorts>)
    })
}

fn github() -> FakeVcs {
    FakeVcs::new(ScriptedGithub {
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
    })
}

fn held(anchor: Anchor) -> Lease {
    Lease {
        holder: Some(MACHINE.to_owned()),
        epoch: 3,
        state: State::Held,
        anchor: Some(anchor),
        ..Lease::released()
    }
}

fn held_from_now() -> Lease {
    let now = format!("{:.0}", SystemClock.now());
    Lease {
        taken_at: Some(now.clone()),
        renewed_at: Some(now),
        ..held(Anchor::of(b""))
    }
}

fn probe(anchor: Anchor) -> Probe {
    Probe {
        checked_at: NOW.to_owned(),
        reachable: true,
        tip: Some("c1".to_owned()),
        lease: Some(held(anchor)),
        unchanged_seconds: 0,
    }
}

fn record_the_lease(home: &Home, lease: &Lease, commit: &str, at: &str) {
    let record = LocalLease::of(lease, commit, Time::parse(at).expect("a time"));
    fs::write(home.state().join(RECORD), json!(record).to_string()).expect("the lease record");
}

fn the_watch_read(home: &Home, lease: &Lease) -> bool {
    fs::read(home.state().join(PROBE))
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Probe>(&bytes).ok())
        .and_then(|probe| probe.lease)
        .is_some_and(|read| read.taken_at == lease.taken_at)
}

fn every_job(home: &Home) -> Engine {
    let origin = Arc::new(github());
    let lease = held_from_now();
    let Ok(RecordWrite::Written(tip)) = origin.write_record(
        &home.records(),
        "origin",
        "lease",
        Record {
            file: "lease.json",
            bytes: &serde_json::to_vec(&lease).expect("the lease encodes"),
            parent: None,
            message: "seeded by the test",
        },
    ) else {
        panic!("the origin took no lease");
    };
    record_the_lease(
        home,
        &lease,
        &tip,
        lease.taken_at.as_deref().expect("taken"),
    );
    let ports = lease_ports(home.platform(), &origin, Arc::new(SystemClock));
    let engine = home.serve_with(&[], |parts| {
        parts.asked = Asked::AllBut(BTreeSet::new());
        parts.lease = ports;
        parts.vcs = Arc::new(|| Ok(Box::new(github())));
        parts.harness = Arc::new(|| Ok(Box::new(FakeHarness::new())));
    });
    until(WAIT, || the_watch_read(home, &lease));
    engine
}

fn ran(number: usize) -> AppendRequest {
    AppendRequest {
        writer: "team-run-approved".to_owned(),
        event: json!({"ts": NOW, "task": "T1", "event": "ran", "id": format!("a{number}"),
            "exit": 0}),
        wait_seconds: Some(5),
        key: None,
    }
}

fn whole_with_each_append_once(home: &Home, appends: usize) {
    let breaks = chain::verify(home.text().as_bytes());
    assert!(breaks.is_empty(), "{breaks:?}");
    let ran = home.events("ran");
    for number in 0..appends {
        let id = format!("a{number}");
        let found = ran.iter().filter(|line| line["id"] == id.as_str()).count();
        assert_eq!(found, 1, "{id} in {}", home.text());
    }
}

#[test]
fn each_accepted_append_is_once_in_a_whole_ledger_while_beats_run_every_job() {
    let home = Home::new();
    let engine = every_job(&home);
    let client = engine.client();
    let beaten = Arc::new(AtomicBool::new(false));
    let beats_done = Arc::clone(&beaten);
    let (appended, landed) = channel();
    let writer = thread::spawn(move || {
        let mut appends = 0;
        while appends < APPENDS || !beats_done.load(Ordering::SeqCst) {
            client.append(&ran(appends)).expect("the append");
            appends += 1;
            appended
                .send(appends)
                .expect("the test hears of the append");
        }
        appends
    });
    for beat in 0..BEATS {
        while landed.recv_timeout(WAIT).expect("an append lands") <= beat * APPENDS / BEATS {}
        engine.beat();
    }
    beaten.store(true, Ordering::SeqCst);
    let appends = writer.join().expect("the writer ends");
    engine.stop();
    whole_with_each_append_once(&home, appends);
}

type Posts = Arc<Mutex<Vec<String>>>;

fn answering(door: Client, mut events: Events) -> (Posts, JoinHandle<()>) {
    let posts = Posts::default();
    let heard = Arc::clone(&posts);
    let answers = AtomicUsize::new(600);
    let answerer = thread::spawn(move || {
        while let Ok(Some(frame)) = door.next_frame(&mut events, WAIT) {
            let job = match frame {
                StreamFrame::Ledger { .. } => continue,
                StreamFrame::Job { data } => data,
            };
            let text = job.work.fields().expect("its fields")["text"].to_string();
            heard
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .push(text);
            let id = answers.fetch_add(1, Ordering::SeqCst).to_string();
            door.door_result(&job.id, &answer(&posted(&id)))
                .expect("the result is taken");
        }
    });
    (posts, answerer)
}

fn posts_of(posts: &Posts, task: &str) -> usize {
    let key = format!("reply-{task}/");
    posts
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .iter()
        .filter(|text| text.contains(&key))
        .count()
}

fn closed_the_notice_of(home: &Home, task: &str) -> bool {
    let key = format!("reply-{task}/");
    home.events("item-closed").iter().any(|line| {
        line["item"]
            .as_str()
            .is_some_and(|item| item.contains(&key))
    })
}

#[test]
fn a_notice_that_stays_open_over_three_beats_is_posted_once() {
    let home = Home::new();
    let kept = "T1";
    let closed_before_each_beat = ["T2", "T3", "T4"];
    for task in [kept].iter().chain(&closed_before_each_beat) {
        let claim = json!({"ts": NOW, "task": task, "event": "effect-claimed",
            "effect": "door-post", "target": "1001", "key": format!("reply-{task}/1")});
        home.append_outside(&claim.to_string());
    }
    let scanner = home.code().join("bin/lib/content-scan");
    fs::create_dir_all(home.code().join("bin/lib")).expect("the scanner's directory");
    fs::write(&scanner, "#!/bin/sh\nexit 0\n").expect("the scanner");
    fs::set_permissions(&scanner, fs::Permissions::from_mode(0o755)).expect("the scanner runs");
    let engine = every_job(&home);
    let (door, events) = engine.door();
    let (posts, answerer) = answering(door, events);
    until(WAIT, || {
        [kept]
            .iter()
            .chain(&closed_before_each_beat)
            .all(|task| posts_of(&posts, task) == 1)
    });

    for task in closed_before_each_beat {
        engine
            .client()
            .append(&AppendRequest {
                writer: "team-close".to_owned(),
                event: json!({"ts": NOW, "task": task, "event": "closed", "archive": [],
                    "returned": [], "kept": []}),
                wait_seconds: Some(5),
                key: None,
            })
            .expect("the task closes");
        engine.beat();
        until(WAIT, || closed_the_notice_of(&home, task));
    }
    engine.stop();
    answerer
        .join()
        .expect("the door answers until its stream ends");

    assert_eq!(posts_of(&posts, kept), 1, "{posts:?}");
    assert!(!closed_the_notice_of(&home, kept), "{}", home.text());
}

#[test]
fn a_stop_right_after_a_beat_cuts_no_job() {
    let home = Home::new();
    let engine = every_job(&home);
    let log = engine.log.clone();
    engine.beat();
    engine.stop();
    let logged = log.text();
    for cut in [
        "are cut",
        "was still reading",
        "were still open",
        "were not settled",
        "ended badly",
    ] {
        assert!(!logged.contains(cut), "{logged}");
    }
}

#[test]
fn the_program_with_every_job_on_appends_and_stops_on_term_with_a_whole_ledger() {
    let home = Home::new();
    fs::write(home.state().join("heartbeat-enabled"), "").expect("the heartbeat is enabled");
    let timers_ran = home.root().join("timers-ran");
    let timers = home.code().join("bin/team-timers");
    fs::write(
        &timers,
        format!("#!/bin/sh\n: >'{}'\n", timers_ran.display()),
    )
    .expect("the timers");
    fs::set_permissions(&timers, fs::Permissions::from_mode(0o755)).expect("the timers run");
    let lease = held_from_now();
    let tip = lease_on_origin(home.root(), &home.records(), &lease);
    record_the_lease(
        &home,
        &lease,
        &tip,
        lease.taken_at.as_deref().expect("taken"),
    );
    let code = home.code();
    let program = home.program();
    let mut service = program.serve_with(&["--code", code.to_str().expect("a path in UTF-8")]);
    until(WAIT, || {
        timers_ran.exists() && the_watch_read(&home, &lease)
    });

    program.client().append(&ran(0)).expect("the append");
    service.signal("TERM");
    let status = service.wait(END_WAIT);

    assert_eq!(status.code(), Some(0), "{}", service.stderr());
    whole_with_each_append_once(&home, 1);
}

#[test]
fn the_lease_watch_keeps_a_probe_written_while_it_cannot_read_origin() {
    let home = Home::new();
    home.clock_at(NOW);
    let state = home.state();
    let unextended = Anchor {
        lines: 2,
        head: "a".repeat(64),
    };
    record_the_lease(&home, &held(unextended.clone()), "c1", NOW);
    common::write_probe(&state, &probe(unextended));
    let watch_write = home.platform().hold_next_replace(&state.join(PROBE));

    let origin = Arc::new(github());
    origin.set_reachable(false);
    let ports = lease_ports(home.platform(), &origin, home.clock());
    let engine = home.serve_with(&[Background::LeaseWatch], |parts| parts.lease = ports);
    assert!(
        watch_write.reached(WAIT),
        "the lease watch wrote no probe: {}",
        engine.log()
    );
    let re_anchored = probe(Anchor::of(b""));
    let writers_state = state.clone();
    let writer = thread::spawn(move || common::write_probe(&writers_state, &re_anchored));
    let deadline = Instant::now() + BLOCKED_AFTER;
    while !writer.is_finished() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(10));
    }
    watch_write.release();
    writer.join().expect("the probe's writer ends");
    drop(common::lock_lease(&state));

    engine
        .client()
        .append(&AppendRequest {
            writer: "team-run-approved".to_owned(),
            event: json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "ran",
                "id": "a1", "exit": 0}),
            wait_seconds: Some(5),
            key: None,
        })
        .expect("the append");
}
