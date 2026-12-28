#![cfg(test)]

mod common;
mod support;

use std::fs;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::json;
use support::{Layout, NOW};
use team_api::wire::AppendRequest;
use team_clock::{FakeClock, Timestamp};
use team_core::lease::Ports;
use team_harness::fake::FakeHarness;
use team_model::lease::{Anchor, Lease, LocalLease, PROBE, Probe, RECORD, State, Time};
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit};
use teamd::background::Background;
use teamd::lease::{LeasePorts, PortsFactory};

const MACHINE: &str = "home-pc";
const CALLER: u32 = 4_100_001;
const WAIT: Duration = Duration::from_secs(20);
const BLOCKED_AFTER: Duration = Duration::from_millis(300);
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;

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

fn unreachable_origin(platform: &Arc<FakePlatform>) -> PortsFactory {
    let platform = Arc::clone(platform);
    let vcs = Arc::new(FakeVcs::new(ScriptedGithub {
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
    }));
    vcs.set_reachable(false);
    let now: Timestamp = NOW.parse().expect("a timestamp");
    let clock = Arc::new(FakeClock::new(now));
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

fn held(anchor: Anchor) -> Lease {
    Lease {
        holder: Some(MACHINE.to_owned()),
        epoch: 3,
        state: State::Held,
        anchor: Some(anchor),
        ..Lease::released()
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

#[test]
fn the_lease_watch_keeps_a_probe_written_while_it_cannot_read_origin() {
    let layout = Layout::new(Some(CALLER));
    let platform = Arc::clone(&layout.platform);
    platform.set_parent(CALLER, 1);
    let config = platform.config_dir();
    fs::create_dir_all(&config).expect("the config directory");
    fs::write(config.join("machine"), format!("{MACHINE}\n")).expect("the machine is named");
    let state = platform.state_dir();
    fs::create_dir_all(&state).expect("the state directory");
    let unextended = Anchor {
        lines: 2,
        head: "a".repeat(64),
    };
    let record = LocalLease::of(
        &held(unextended.clone()),
        "c1",
        Time::parse(NOW).expect("now"),
    );
    fs::write(state.join(RECORD), json!(record).to_string()).expect("the lease record");
    common::write_probe(&state, &probe(unextended));
    let watch_write = platform.hold_next_replace(&state.join(PROBE));

    let mut parts = layout.parts();
    parts.lease = unreachable_origin(&platform);
    parts.asked = support::only([Background::LeaseWatch]);
    let served = layout.serve(parts);
    assert!(
        watch_write.reached(WAIT),
        "the lease watch wrote no probe: {}",
        served.log.text()
    );
    let re_anchored = probe(Anchor::of(b""));
    let writers_state = state.clone();
    let writer = thread::spawn(move || common::write_probe(&writers_state, &re_anchored));
    let until = Instant::now() + BLOCKED_AFTER;
    while !writer.is_finished() && Instant::now() < until {
        thread::sleep(Duration::from_millis(10));
    }
    watch_write.release();
    writer.join().expect("the probe's writer ends");
    drop(common::lock_lease(&state));

    served
        .client()
        .append(&AppendRequest {
            writer: "team-run-approved".to_owned(),
            event: serde_json::from_str(RAN).expect("a JSON event"),
            wait_seconds: Some(5),
            key: None,
        })
        .expect("the append");
}
