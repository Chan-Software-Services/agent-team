#![cfg(test)]

use std::cell::Cell;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use team_clock::{Clock, FakeClock, Timestamp};
use team_core::fence;
use team_core::lease::{Done, LOCK, LOCK_WAIT, Leases, Place, Ports};
use team_harness::fake::FakeHarness;
use team_harness::harness::{Harness, HarnessCapabilities, LaunchSpec, Launched, SessionCalls};
use team_harness::listing::{Activity, SessionListing};
use team_model::error::{Class, Error, LeaseReason, Reason, VcsReason};
use team_model::lease::{Accepted, Anchor, Ask, Lease, LocalLease, Probe, State, Time, Typed};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{Environment, Platform};
use team_vcs::fake::{FakeVcs, STALE, ScriptedGithub, UNREACHABLE};
use team_vcs::types::{
    Capabilities, ChangedFile, Login, LoginKind, Pr, RateLimit, Record, RecordRead, RecordWrite,
};
use team_vcs::vcs::Vcs;
use tempfile::TempDir;

const MACHINE: &str = "home-pc";
const NOW: &str = "2026-12-01T00:00:00Z";
const FRESH: &str = "2026-11-30T23:50:00Z";
const LAPTOP: &str = "laptop";
const MINUTE: Duration = Duration::from_secs(60);
const LIMIT: Duration = Duration::from_secs(30);
const UNANSWERED: &str =
    "the lease may or may not have changed; run team lease status once GitHub answers";
const LEDGER_ONE: &str = "{\"n\":1}\n";
const LEDGER_TWO: &str = "{\"n\":1}\n{\"n\":2}\n";
const LEDGER_THREE: &str = "{\"n\":1}\n{\"n\":2}\n{\"n\":3}\n";
const OK_SCRIPT: &str = "exit 0";

struct World {
    machine: String,
    root: TempDir,
    platform: FakePlatform,
    vcs: FakeVcs,
    clock: FakeClock,
    harness: FakeHarness,
    home: PathBuf,
    code: PathBuf,
}

impl World {
    fn new() -> World {
        World::with_sessions(Vec::new())
    }

    fn with_sessions(sessions: Vec<SessionListing>) -> World {
        let root = TempDir::new().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("the fake platform");
        let home = root.path().join("records");
        let code = root.path().join("code");
        fs::create_dir_all(&home).expect("the team home");
        fs::create_dir_all(code.join("bin")).expect("the code checkout");
        let world = World {
            machine: MACHINE.to_owned(),
            vcs: FakeVcs::new(github()),
            clock: FakeClock::new(at(NOW)),
            harness: FakeHarness::with_sessions(sessions),
            root,
            platform,
            home,
            code,
        };
        world.script("team-ops-end", OK_SCRIPT, "");
        world.script("team-timers", OK_SCRIPT, "echo 'heartbeat disabled'");
        world
    }

    fn of(machine: &str, now: &str) -> World {
        let world = World {
            machine: machine.to_owned(),
            ..World::new()
        };
        world.clock.set(at(now));
        world
    }

    fn log(&self) -> PathBuf {
        self.root.path().join("calls.log")
    }

    fn logged(&self) -> Vec<String> {
        fs::read_to_string(self.log())
            .unwrap_or_default()
            .lines()
            .map(str::to_owned)
            .collect()
    }

    fn script(&self, name: &str, ending: &str, before: &str) {
        let path = self.code.join("bin").join(name);
        let text = format!(
            "#!/bin/sh\nif [ -e '{fence}' ]; then fenced=yes; else fenced=no; fi\nprintf '%s\\n' \"{name} $* home=$TEAM_HOME fenced=$fenced\" >> '{log}'\n{before}\n{ending}\n",
            fence = self.state("fenced").display(),
            log = self.log().display(),
        );
        fs::write(&path, text).expect("the script is written");
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("the script runs");
    }

    fn state(&self, name: &str) -> PathBuf {
        self.platform.state_dir().join(name)
    }

    fn place(&self) -> Place {
        Place {
            home: self.home.clone(),
            machine: self.machine.clone(),
            code: self.code.clone(),
        }
    }

    fn leases(&self) -> Leases<'_> {
        self.leases_on(&self.vcs, &self.harness)
    }

    fn leases_on<'a>(&'a self, vcs: &'a dyn Vcs, harness: &'a dyn Harness) -> Leases<'a> {
        Leases::new(
            Ports {
                platform: &self.platform,
                vcs,
                clock: &self.clock,
                harness,
            },
            self.place(),
        )
    }

    fn tip(&self, ref_name: &str) -> Option<String> {
        match self
            .vcs
            .read_record(&self.home, "origin", ref_name, "lease.json")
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
        let parent = self.tip("lease");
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
                    message: "lease: seeded by the test",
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

    fn on_origin(&self) -> Lease {
        match self
            .vcs
            .read_record(&self.home, "origin", "lease", "lease.json")
            .expect("the fake reads")
        {
            RecordRead::Found { tip, bytes } => Lease::parse(&tip, &bytes).expect("a lease"),
            other @ (RecordRead::Absent
            | RecordRead::NoRemote
            | RecordRead::Unreachable(_)
            | RecordRead::LoginRefused(_)) => {
                panic!("origin holds no lease: {other:?}")
            }
        }
    }

    fn mine(&self, lease: &Lease) -> String {
        let tip = self.origin(lease);
        self.local(lease, &tip);
        tip
    }

    fn local(&self, lease: &Lease, commit: &str) {
        let record = LocalLease::of(lease, commit, Time::parse(NOW).expect("a time"));
        fs::create_dir_all(self.platform.state_dir()).expect("the state directory");
        fs::write(
            self.state("lease.json"),
            serde_json::to_vec(&record).expect("the record encodes"),
        )
        .expect("the local record is written");
    }

    fn written(&self) -> Option<LocalLease> {
        fs::read(self.state("lease.json"))
            .ok()
            .map(|bytes| serde_json::from_slice(&bytes).expect("the local record parses"))
    }

    fn probe(&self) -> Probe {
        serde_json::from_slice(&fs::read(self.state("probe.json")).expect("probe.json"))
            .expect("the probe parses")
    }

    fn write_probe(&self, text: &str) {
        fs::write(self.state("probe.json"), text).expect("the probe is written");
    }

    fn count(&self) -> i64 {
        self.leases().status().expect("shown");
        self.probe().unchanged_seconds
    }

    fn unrenewed(&self, minutes: i64) {
        self.leases().status().expect("shown");
        let probe = Probe {
            unchanged_seconds: minutes * 60,
            ..self.probe()
        };
        self.write_probe(&serde_json::to_string(&probe).expect("the probe encodes"));
    }

    fn ledger_commit(&self, text: &str) -> String {
        let parent = match self
            .vcs
            .read_record(&self.home, "origin", "records", "ledger.jsonl")
            .expect("the fake reads")
        {
            RecordRead::Found { tip, .. } => Some(tip),
            RecordRead::Absent
            | RecordRead::NoRemote
            | RecordRead::Unreachable(_)
            | RecordRead::LoginRefused(_) => None,
        };
        match self
            .vcs
            .write_record(
                &self.home,
                "origin",
                "records",
                Record {
                    file: "ledger.jsonl",
                    bytes: text.as_bytes(),
                    parent: parent.as_deref(),
                    message: "records: a ledger",
                },
            )
            .expect("the fake writes")
        {
            RecordWrite::Written(tip) => tip,
            other @ (RecordWrite::Rejected(_)
            | RecordWrite::Unreachable(_)
            | RecordWrite::LoginRefused(_)) => {
                panic!("the ledger was not written: {other:?}")
            }
        }
    }

    fn ledger_on_disk(&self, text: &str) {
        fs::write(self.home.join("ledger.jsonl"), text).expect("the ledger is written");
    }

    fn fenced(&self) -> bool {
        self.state("fenced").exists()
    }

    fn live(&self) -> Vec<String> {
        self.harness
            .list(false, LIMIT)
            .expect("the fake lists")
            .into_iter()
            .filter_map(|session| session.name)
            .collect()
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

fn session(id: Option<&str>, name: &str, session_id: Option<&str>) -> SessionListing {
    SessionListing {
        id: id.map(str::to_owned),
        name: Some(name.to_owned()),
        state: Some("running".to_owned()),
        session_id: session_id.map(str::to_owned),
        ..SessionListing::default()
    }
}

fn written(done: &str) -> Done {
    Done::Written {
        done: done.to_owned(),
        accepted: None,
    }
}

fn refused_with(result: Result<Done, Error>) -> (Class, Reason) {
    let error = result.expect_err("the command is refused");
    (error.class, error.reason)
}

#[test]
fn a_take_of_a_released_lease_holds_it_at_the_next_epoch_and_records_it_here() {
    let world = World::new();
    world.origin(&released("laptop", 3));
    assert_eq!(
        world.leases().take().expect("taken"),
        written("home-pc holds the lease, epoch 4")
    );
    let lease = world.on_origin();
    assert_eq!(
        (lease.holder.as_deref(), lease.epoch, lease.state),
        (Some(MACHINE), 4, State::Held)
    );
    let tip = world.tip("lease").expect("a tip");
    let record = world.written().expect("the local record");
    assert_eq!(
        (
            record.commit.as_str(),
            record.epoch,
            record.holder.as_deref()
        ),
        (tip.as_str(), 4, Some(MACHINE))
    );
    let probe = world.probe();
    assert_eq!(
        (probe.reachable, probe.tip, probe.lease),
        (true, Some(tip), Some(lease))
    );
}

#[test]
fn a_take_of_a_lease_never_taken_holds_epoch_one() {
    let world = World::new();
    assert_eq!(
        world.leases().take().expect("taken"),
        written("home-pc holds the lease, epoch 1")
    );
    assert_eq!(world.on_origin().epoch, 1);
}

#[test]
fn a_take_of_the_lease_already_held_here_renews_it_at_its_epoch() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, FRESH));
    assert_eq!(
        world.leases().take().expect("taken"),
        written("home-pc holds the lease, epoch 2")
    );
    let lease = world.on_origin();
    assert_eq!(
        (
            lease.epoch,
            lease.taken_at.as_deref(),
            lease.renewed_at.as_deref()
        ),
        (2, Some(FRESH), Some(NOW))
    );
}

#[test]
fn a_take_of_a_fresh_lease_held_elsewhere_is_a_conflict_and_writes_nothing() {
    let world = World::new();
    let tip = world.origin(&held("laptop", 3, FRESH));
    let error = world.leases().take().expect_err("held elsewhere");
    assert_eq!(
        (error.class, &error.reason),
        (
            Class::Conflict,
            &Reason::from(LeaseReason::LeaseHeld {
                holder: "laptop".to_owned(),
                epoch: 3,
                age_minutes: Some(10),
                unchanged_minutes: 0,
                accepting: false,
            })
        )
    );
    assert_eq!(world.tip("lease"), Some(tip));
    assert_eq!(world.written(), None);
}

#[test]
fn a_take_of_a_stale_lease_held_elsewhere_is_refused_naming_the_steal() {
    let world = World::new();
    world.origin(&held("laptop", 3, FRESH));
    world.unrenewed(75);
    let error = world.leases().take().expect_err("held elsewhere");
    assert_eq!(error.class, Class::Refused);
    assert!(matches!(
        error.reason,
        Reason::Lease(LeaseReason::LeaseHeldStale { .. })
    ));
    assert!(
        error
            .to_string()
            .contains("steal it with team lease take --steal"),
        "{error}"
    );
}

#[test]
fn a_steal_asks_for_the_holders_name_and_writes_the_next_epoch_once_it_is_typed() {
    let world = World::new();
    world.origin(&held("laptop", 3, FRESH));
    let Done::Ask { prompt, .. } = world.leases().steal(None).expect("asked") else {
        panic!("the steal did not ask");
    };
    assert!(
        prompt.starts_with("The lease: holder: laptop, epoch 3,"),
        "{prompt}"
    );
    let typed = Typed {
        shown: "laptop".to_owned(),
        typed: "laptop".to_owned(),
    };
    assert_eq!(
        world.leases().steal(Some(&typed)).expect("stolen"),
        written("home-pc holds the lease, epoch 4, stolen from laptop")
    );
    let lease = world.on_origin();
    assert_eq!(
        (
            lease.holder.as_deref(),
            lease.epoch,
            lease.stolen_from.as_deref()
        ),
        (Some(MACHINE), 4, Some("laptop"))
    );
    assert_eq!(world.written().map(|record| record.epoch), Some(4));
}

#[test]
fn a_mistyped_steal_is_refused_and_writes_nothing() {
    let world = World::new();
    let tip = world.origin(&held("laptop", 3, FRESH));
    let typed = Typed {
        shown: "laptop".to_owned(),
        typed: "lapto".to_owned(),
    };
    assert_eq!(
        refused_with(world.leases().steal(Some(&typed))),
        (
            Class::Refused,
            Reason::from(LeaseReason::StealMistyped {
                typed: "lapto".to_owned(),
                holder: "laptop".to_owned(),
            })
        )
    );
    assert_eq!(world.tip("lease"), Some(tip));
}

#[test]
fn a_steal_whose_holder_changed_since_it_was_shown_asks_again() {
    let world = World::new();
    let tip = world.origin(&held("laptop", 3, FRESH));
    let typed = Typed {
        shown: "desk".to_owned(),
        typed: "desk".to_owned(),
    };
    let Done::Ask { prompt, .. } = world.leases().steal(Some(&typed)).expect("asked") else {
        panic!("the steal did not ask again");
    };
    assert!(prompt.contains("holder: laptop"), "{prompt}");
    assert_eq!(world.tip("lease"), Some(tip));
}

#[test]
fn a_renew_moves_the_renewal_time_and_keeps_the_epoch() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, FRESH));
    world.clock.advance(Duration::from_secs(300));
    assert_eq!(
        world.leases().renew().expect("renewed"),
        written("home-pc renewed the lease, epoch 2")
    );
    let lease = world.on_origin();
    assert_eq!(
        (lease.epoch, lease.renewed_at.as_deref()),
        (2, Some("2026-12-01T00:05:00Z"))
    );
}

#[test]
fn a_renew_of_a_lost_lease_fences_this_machine_and_says_what_it_did() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, FRESH));
    world.origin(&held("laptop", 3, FRESH));
    assert_eq!(
        refused_with(world.leases().renew()),
        (
            Class::Refused,
            Reason::from(LeaseReason::LeaseLostFenced {
                machine: MACHINE.to_owned(),
                seen: "laptop holds it (epoch 3)".to_owned(),
                outcome: "no team session was live; heartbeat disabled".to_owned(),
            })
        )
    );
    assert!(world.fenced());
    assert_eq!(world.on_origin().holder.as_deref(), Some("laptop"));
}

#[test]
fn a_release_releases_the_lease_at_its_epoch() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, FRESH));
    assert_eq!(
        world.leases().release(None).expect("released"),
        written("home-pc released the lease, epoch 2")
    );
    let lease = world.on_origin();
    assert_eq!((lease.state, lease.epoch), (State::Released, 2));
    assert_eq!(
        world.written().map(|record| record.state),
        Some(State::Released)
    );
}

#[test]
fn a_release_with_an_anchor_anchors_the_lease_at_that_commits_ledger() {
    let world = World::new();
    world.mine(&anchored(held(MACHINE, 2, FRESH), LEDGER_TWO));
    let commit = world.ledger_commit(LEDGER_THREE);
    assert_eq!(
        world.leases().release(Some(&commit)).expect("released"),
        written("home-pc released the lease, epoch 2, anchored at line 3")
    );
    let lease = world.on_origin();
    assert_eq!(
        (lease.state, lease.anchor),
        (State::Released, Some(Anchor::of(LEDGER_THREE.as_bytes())))
    );
}

#[test]
fn an_anchor_at_the_lines_already_anchored_changes_nothing() {
    let world = World::new();
    let tip = world.mine(&anchored(held(MACHINE, 2, FRESH), LEDGER_THREE));
    let commit = world.ledger_commit(LEDGER_THREE);
    assert_eq!(
        world.leases().anchor(&commit).expect("anchored"),
        Done::Nothing("the lease is already anchored at line 3".to_owned())
    );
    assert_eq!(world.tip("lease"), Some(tip));
}

#[test]
fn an_anchor_on_a_ledger_that_extends_it_moves_the_anchor() {
    let world = World::new();
    world.mine(&anchored(held(MACHINE, 2, FRESH), LEDGER_TWO));
    let commit = world.ledger_commit(LEDGER_THREE);
    assert_eq!(
        world.leases().anchor(&commit).expect("anchored"),
        written("home-pc anchored the lease at line 3, epoch 2")
    );
    assert_eq!(
        world.on_origin().anchor,
        Some(Anchor::of(LEDGER_THREE.as_bytes()))
    );
}

#[test]
fn an_anchor_backwards_is_refused_naming_the_commit_and_the_line() {
    let world = World::new();
    let tip = world.mine(&anchored(held(MACHINE, 2, FRESH), LEDGER_THREE));
    let commit = world.ledger_commit(LEDGER_TWO);
    assert_eq!(
        refused_with(world.leases().anchor(&commit)),
        (
            Class::Refused,
            Reason::from(LeaseReason::AnchorNotExtended {
                commit: commit.clone(),
                line: 3,
            })
        )
    );
    assert_eq!(world.tip("lease"), Some(tip));
}

#[test]
fn a_take_on_a_ledger_that_does_not_extend_the_anchor_is_refused_with_both_ends() {
    let world = World::new();
    let tip = world.origin(&anchored(released("laptop", 3), LEDGER_THREE));
    let other = "{\"n\":9}\n{\"n\":8}\n";
    world.ledger_on_disk(other);
    let error = world.leases().take().expect_err("refused");
    assert_eq!(
        (error.class, &error.reason),
        (
            Class::Refused,
            &Reason::from(LeaseReason::LedgerNotExtending {
                anchor: Anchor::of(LEDGER_THREE.as_bytes()),
                ledger: Anchor::of(other.as_bytes()),
                stealing: false,
            })
        )
    );
    let said = error.to_string();
    assert!(said.contains("(line 3, head "), "{said}");
    assert!(said.contains("it has 2 lines"), "{said}");
    assert_eq!(world.tip("lease"), Some(tip));
}

#[test]
fn a_take_on_a_ledger_that_extends_the_anchor_is_taken() {
    let world = World::new();
    world.origin(&anchored(released("laptop", 3), LEDGER_TWO));
    world.ledger_on_disk(LEDGER_THREE);
    assert_eq!(
        world.leases().take().expect("taken"),
        written("home-pc holds the lease, epoch 4")
    );
}

#[test]
fn accept_ledger_asks_for_the_count_then_takes_the_lease_at_the_ledger_on_disk() {
    let world = World::new();
    world.origin(&anchored(released("laptop", 3), LEDGER_THREE));
    world.ledger_on_disk(LEDGER_ONE);
    let Done::Ask { prompt, .. } = world.leases().accept_ledger(None).expect("asked") else {
        panic!("accept-ledger did not ask");
    };
    assert!(
        prompt.starts_with("The team home's ledger has 1 lines"),
        "{prompt}"
    );
    assert_eq!(
        world.leases().accept_ledger(Some("1")).expect("accepted"),
        Done::Written {
            done: "home-pc holds the lease, epoch 4, accepting the ledger at line 1".to_owned(),
            accepted: Some(Box::new(Accepted {
                machine: MACHINE.to_owned(),
                epoch: 4,
                anchor: Anchor::of(LEDGER_THREE.as_bytes()),
                ledger: Anchor::of(LEDGER_ONE.as_bytes()),
            })),
        }
    );
    assert_eq!(
        world.on_origin().anchor,
        Some(Anchor::of(LEDGER_ONE.as_bytes()))
    );
}

#[test]
fn accept_ledger_with_a_wrong_count_is_refused_and_writes_nothing() {
    let world = World::new();
    let tip = world.origin(&anchored(released("laptop", 3), LEDGER_THREE));
    world.ledger_on_disk(LEDGER_ONE);
    assert_eq!(
        refused_with(world.leases().accept_ledger(Some("3"))),
        (
            Class::Refused,
            Reason::from(LeaseReason::AcceptLedgerMiscount {
                typed: "3".to_owned(),
                lines: 1,
            })
        )
    );
    assert_eq!(world.tip("lease"), Some(tip));
}

#[test]
fn an_accepting_steal_asks_for_the_holder_then_the_count_and_takes_the_lease_on_both() {
    let world = World::new();
    let tip = world.origin(&anchored(held("laptop", 3, FRESH), LEDGER_THREE));
    world.ledger_on_disk(LEDGER_ONE);
    let typed = Typed {
        shown: "laptop".to_owned(),
        typed: "laptop".to_owned(),
    };
    let Done::Ask { ask, .. } = world.leases().steal_accepting(None, None).expect("asked") else {
        panic!("the accepting steal did not ask for the holder");
    };
    assert!(
        matches!(&ask, Ask::Steal { holder, .. } if holder == "laptop"),
        "{ask:?}"
    );
    let Done::Ask { ask, .. } = world
        .leases()
        .steal_accepting(Some(&typed), None)
        .expect("asked")
    else {
        panic!("the accepting steal did not ask for the count");
    };
    assert_eq!(
        ask,
        Ask::AcceptLedger {
            lines: 1,
            anchor: Anchor::of(LEDGER_THREE.as_bytes()),
            extends: false,
        }
    );
    assert_eq!(
        refused_with(world.leases().steal_accepting(Some(&typed), Some("3"))),
        (
            Class::Refused,
            Reason::from(LeaseReason::AcceptLedgerMiscount {
                typed: "3".to_owned(),
                lines: 1,
            })
        )
    );
    assert_eq!(world.tip("lease"), Some(tip));
    assert_eq!(
        world
            .leases()
            .steal_accepting(Some(&typed), Some("1"))
            .expect("taken"),
        Done::Written {
            done: "home-pc holds the lease, epoch 4, stolen from laptop, accepting the ledger at line 1"
                .to_owned(),
            accepted: Some(Box::new(Accepted {
                machine: MACHINE.to_owned(),
                epoch: 4,
                anchor: Anchor::of(LEDGER_THREE.as_bytes()),
                ledger: Anchor::of(LEDGER_ONE.as_bytes()),
            })),
        }
    );
    let lease = world.on_origin();
    assert_eq!(
        (
            lease.holder.as_deref(),
            lease.epoch,
            lease.stolen_from.as_deref(),
            lease.anchor
        ),
        (
            Some(MACHINE),
            4,
            Some("laptop"),
            Some(Anchor::of(LEDGER_ONE.as_bytes()))
        )
    );
}

#[test]
fn an_accepting_steal_whose_holder_released_the_lease_asks_for_the_count_and_steals_from_nobody() {
    let world = World::new();
    world.origin(&anchored(released("laptop", 3), LEDGER_THREE));
    world.ledger_on_disk(LEDGER_ONE);
    let typed = Typed {
        shown: "laptop".to_owned(),
        typed: "laptop".to_owned(),
    };
    let Done::Ask { ask, .. } = world
        .leases()
        .steal_accepting(Some(&typed), None)
        .expect("asked")
    else {
        panic!("the accepting steal did not ask for the count");
    };
    assert!(
        matches!(&ask, Ask::AcceptLedger { lines: 1, .. }),
        "{ask:?}"
    );
    world
        .leases()
        .steal_accepting(Some(&typed), Some("1"))
        .expect("taken");
    let lease = world.on_origin();
    assert_eq!(
        (
            lease.holder.as_deref(),
            lease.epoch,
            lease.stolen_from,
            lease.anchor
        ),
        (
            Some(MACHINE),
            4,
            None,
            Some(Anchor::of(LEDGER_ONE.as_bytes()))
        )
    );
}

#[test]
fn check_says_this_machine_holds_the_lease_and_refuses_a_lease_held_elsewhere() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, FRESH));
    assert_eq!(
        world.leases().check().expect("held"),
        "home-pc holds the lease, epoch 2"
    );
    let elsewhere = World::new();
    elsewhere.origin(&held("laptop", 3, FRESH));
    let error = elsewhere.leases().check().expect_err("held elsewhere");
    assert_eq!(error.reason.id(), "lease_held_elsewhere");
    assert!(!elsewhere.fenced());
}

fn fences(world: &World, result: Result<Done, Error>, seen: &str) {
    let tip = world.tip("lease");
    assert_eq!(
        refused_with(result),
        (
            Class::Refused,
            Reason::from(LeaseReason::LeaseLostFenced {
                machine: MACHINE.to_owned(),
                seen: seen.to_owned(),
                outcome: "no team session was live; heartbeat disabled".to_owned(),
            })
        )
    );
    assert!(world.fenced());
    assert_eq!(world.tip("lease"), tip);
    assert_eq!(
        world.logged(),
        [format!(
            "team-timers disable home={} fenced=yes",
            world.home.display()
        )]
    );
}

fn fences_and_asks(world: &World, result: Result<Done, Error>) -> String {
    let tip = world.tip("lease");
    let Done::Ask { prompt: text, .. } = result.expect("asked") else {
        panic!("the read did not ask");
    };
    let fence = Error::from(LeaseReason::LeaseLostFenced {
        machine: MACHINE.to_owned(),
        seen: "laptop holds it (epoch 3)".to_owned(),
        outcome: "no team session was live; heartbeat disabled".to_owned(),
    })
    .to_string();
    let prompt = text
        .strip_prefix(&format!("{fence}\n"))
        .unwrap_or_else(|| panic!("the prompt does not lead with the fence: {text}"));
    assert!(world.fenced());
    assert_eq!(world.tip("lease"), tip);
    assert_eq!(
        world.logged(),
        [format!(
            "team-timers disable home={} fenced=yes",
            world.home.display()
        )]
    );
    prompt.to_owned()
}

#[test]
fn a_check_that_reads_the_lease_lost_fences_this_machine() {
    let world = World::new();
    lost(&world);
    let result = world.leases().check().map(Done::Nothing);
    fences(&world, result, "laptop holds it (epoch 3)");
}

#[test]
fn a_successors_retried_take_that_reads_the_lease_lost_fences_this_machine() {
    let world = World::new();
    lost(&world);
    fences(&world, world.leases().take(), "laptop holds it (epoch 3)");
}

#[test]
fn a_take_refused_as_stale_that_reads_the_lease_lost_fences_this_machine() {
    let world = World::new();
    world.origin(&held("laptop", 3, FRESH));
    world.unrenewed(75);
    world.local(&held(MACHINE, 2, FRESH), "c2");
    fences(&world, world.leases().take(), "laptop holds it (epoch 3)");
}

#[test]
fn a_steal_that_asks_on_a_reading_of_the_lease_lost_fences_this_machine_and_still_asks() {
    let world = World::new();
    lost(&world);
    let prompt = fences_and_asks(&world, world.leases().steal(None));
    assert!(prompt.contains("holder: laptop"), "{prompt}");
}

#[test]
fn a_prompt_on_a_reading_of_the_lease_lost_leaves_the_fence_on_until_the_typed_steal_clears_it() {
    let world = World::new();
    lost(&world);
    fences_and_asks(&world, world.leases().steal(None));
    assert!(world.fenced());
    let typed = Typed {
        shown: "laptop".to_owned(),
        typed: "laptop".to_owned(),
    };
    assert_eq!(
        world.leases().steal(Some(&typed)).expect("stolen"),
        written("home-pc holds the lease, epoch 4, stolen from laptop")
    );
    assert!(!world.fenced());
    let lease = world.on_origin();
    assert_eq!(
        (
            lease.holder.as_deref(),
            lease.epoch,
            lease.stolen_from.as_deref()
        ),
        (Some(MACHINE), 4, Some("laptop"))
    );
}

#[test]
fn an_accept_ledger_that_asks_on_a_reading_of_the_lease_lost_fences_this_machine_and_still_asks() {
    let world = World::new();
    lost(&world);
    world.ledger_on_disk(LEDGER_TWO);
    let prompt = fences_and_asks(&world, world.leases().accept_ledger(None));
    assert!(prompt.contains('2'), "{prompt}");
}

#[test]
fn a_release_that_reads_the_lease_lost_fences_this_machine() {
    let world = World::new();
    lost(&world);
    fences(
        &world,
        world.leases().release(None),
        "laptop holds it (epoch 3)",
    );
}

#[test]
fn a_release_that_reads_the_lease_released_by_its_successor_fences_this_machine() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, FRESH));
    world.origin(&released("laptop", 3));
    fences(
        &world,
        world.leases().release(None),
        "laptop released it (epoch 3)",
    );
}

#[test]
fn a_rejected_write_reads_and_decides_again_after_the_pause() {
    let world = World::new();
    world.vcs.reject_next_write("[rejected] (set by the test)");
    assert_eq!(
        world.leases().take().expect("taken"),
        written("home-pc holds the lease, epoch 1")
    );
    assert_eq!(
        world.clock.now(),
        at(NOW)
            .checked_add(Duration::from_millis(200))
            .expect("a time")
    );
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    Race,
    Reject,
    Unanswered,
    LoginRefused,
    Crash,
}

struct Wrapped<'a> {
    inner: &'a FakeVcs,
    home: &'a Path,
    mode: Mode,
    writes: Cell<u32>,
}

impl<'a> Wrapped<'a> {
    fn new(world: &'a World, mode: Mode) -> Self {
        Self {
            inner: &world.vcs,
            home: &world.home,
            mode,
            writes: Cell::new(0),
        }
    }
}

impl Vcs for Wrapped<'_> {
    fn pr(&self, url: &str) -> Result<Pr, Error> {
        self.inner.pr(url)
    }

    fn is_ancestor(
        &self,
        repo_dir: &Path,
        ancestor: &str,
        descendant: &str,
    ) -> Result<bool, Error> {
        self.inner.is_ancestor(repo_dir, ancestor, descendant)
    }

    fn adds_only_clean_merges(
        &self,
        repo_dir: &Path,
        from: &str,
        to: &str,
        base: &str,
    ) -> Result<bool, Error> {
        self.inner.adds_only_clean_merges(repo_dir, from, to, base)
    }

    fn rate_limit(&self) -> Result<RateLimit, Error> {
        self.inner.rate_limit()
    }

    fn login(&self) -> Result<Login, Error> {
        self.inner.login()
    }

    fn read_record(
        &self,
        repo: &Path,
        remote: &str,
        ref_name: &str,
        file: &str,
    ) -> Result<RecordRead, Error> {
        self.inner.read_record(repo, remote, ref_name, file)
    }

    fn write_record(
        &self,
        repo: &Path,
        remote: &str,
        ref_name: &str,
        record: Record<'_>,
    ) -> Result<RecordWrite, Error> {
        self.writes.set(self.writes.get() + 1);
        match self.mode {
            Mode::Race if self.writes.get() == 1 => {
                let bytes =
                    serde_json::to_vec_pretty(&held("laptop", 1, NOW)).expect("the lease encodes");
                let racing = Record {
                    file: record.file,
                    bytes: &bytes,
                    parent: record.parent,
                    message: "lease: laptop take, epoch 1",
                };
                let raced = self
                    .inner
                    .write_record(self.home, remote, ref_name, racing)?;
                assert!(matches!(raced, RecordWrite::Written(_)));
                Ok(RecordWrite::Rejected(STALE.to_owned()))
            }
            Mode::Race => self.inner.write_record(repo, remote, ref_name, record),
            Mode::Reject => Ok(RecordWrite::Rejected(format!(
                "[rejected] (attempt {})",
                self.writes.get()
            ))),
            Mode::Unanswered => Ok(RecordWrite::Unreachable("the push timed out".to_owned())),
            Mode::LoginRefused => Ok(RecordWrite::LoginRefused(REFUSED.to_owned())),
            Mode::Crash => {
                self.inner.write_record(repo, remote, ref_name, record)?;
                Err(Error::from(VcsReason::CommandFailed {
                    command: "git push origin lease".to_owned(),
                    cause: "killed after the push".to_owned(),
                }))
            }
        }
    }

    fn file_at(&self, repo: &Path, commit: &str, path: &str) -> Result<Vec<u8>, Error> {
        self.inner.file_at(repo, commit, path)
    }

    fn capabilities(&self) -> Result<Capabilities, Error> {
        self.inner.capabilities()
    }

    fn origin(&self, dir: &Path) -> Result<Option<String>, Error> {
        self.inner.origin(dir)
    }

    fn main_worktree(&self, dir: &Path) -> Result<Option<PathBuf>, Error> {
        self.inner.main_worktree(dir)
    }

    fn files(&self, dir: &Path) -> Result<Vec<String>, Error> {
        self.inner.files(dir)
    }

    fn changed_files(
        &self,
        repo: &Path,
        before: &str,
        after: &str,
        under: &str,
    ) -> Result<Vec<ChangedFile>, Error> {
        self.inner.changed_files(repo, before, after, under)
    }
}

#[test]
fn a_write_that_loses_a_race_reads_again_and_decides_on_what_won() {
    let world = World::new();
    let racing = Wrapped::new(&world, Mode::Race);
    let error = world
        .leases_on(&racing, &world.harness)
        .take()
        .expect_err("the racer won");
    assert_eq!(
        (error.class, error.reason.id()),
        (Class::Conflict, "lease_held")
    );
    assert_eq!(racing.writes.get(), 1);
    assert_eq!(world.on_origin().holder.as_deref(), Some("laptop"));
    assert_eq!(world.written(), None);
}

#[test]
fn ten_rejected_writes_end_unavailable_naming_the_last_rejection() {
    let world = World::new();
    let rejecting = Wrapped::new(&world, Mode::Reject);
    let error = world
        .leases_on(&rejecting, &world.harness)
        .take()
        .expect_err("always rejected");
    assert_eq!(
        (error.class, &error.reason),
        (
            Class::Unavailable,
            &Reason::from(LeaseReason::LeaseMoved {
                attempts: 10,
                last: "[rejected] (attempt 10)".to_owned(),
            })
        )
    );
    assert_eq!(rejecting.writes.get(), 10);
    assert_eq!(
        world.clock.now(),
        at(NOW)
            .checked_add(Duration::from_millis(1800))
            .expect("a time")
    );
    assert_eq!(world.written(), None);
}

#[test]
fn an_unreachable_origin_is_unavailable_and_never_a_fence() {
    let world = World::with_sessions(vec![session(Some("c1"), "coordinator", None)]);
    world.mine(&held(MACHINE, 2, FRESH));
    world.leases().probe().expect("probed");
    world.origin(&held("laptop", 3, FRESH));
    world.vcs.set_reachable(false);
    let error = world.leases().renew().expect_err("unreachable");
    assert_eq!(
        (error.class, &error.reason),
        (
            Class::Unavailable,
            &Reason::from(LeaseReason::GithubUnreachable {
                reason: UNREACHABLE.to_owned(),
                what: "nothing changed".to_owned(),
            })
        )
    );
    assert!(!world.fenced());
    assert_eq!(world.live(), ["coordinator"]);
    assert!(world.logged().is_empty());
    let probe = world.probe();
    assert_eq!(
        (probe.reachable, probe.lease.map(|lease| lease.epoch)),
        (false, Some(2))
    );
}

const REFUSED: &str = "git ls-remote: records login: the token file holds no fine-grained token";

#[test]
fn a_refused_records_login_is_its_own_refusal_and_never_a_fence() {
    let world = World::with_sessions(vec![session(Some("c1"), "coordinator", None)]);
    world.mine(&held(MACHINE, 2, FRESH));
    world.leases().probe().expect("probed");
    world.origin(&held("laptop", 3, FRESH));
    world.vcs.set_login_refused(Some(REFUSED));
    for (what, error) in [
        (
            "nothing changed",
            world.leases().renew().expect_err("refused"),
        ),
        (
            "nothing changed",
            world.leases().take().expect_err("refused"),
        ),
    ] {
        assert_eq!(
            (error.class, &error.reason),
            (
                Class::Refused,
                &Reason::from(LeaseReason::RecordsLoginRefused {
                    reason: REFUSED.to_owned(),
                    what: what.to_owned(),
                })
            )
        );
    }
    let shown = world.leases().status().expect("shown");
    let unconfirmed = shown.unconfirmed.expect("unconfirmed");
    assert_eq!(
        (unconfirmed.class, unconfirmed.reason),
        (
            Class::Refused,
            Reason::from(LeaseReason::RecordsLoginRefused {
                reason: REFUSED.to_owned(),
                what: "showing the last known lease, unconfirmed".to_owned(),
            })
        )
    );
    assert!(!world.fenced());
    assert_eq!(world.live(), ["coordinator"]);
    let probe = world.probe();
    assert_eq!(
        (probe.reachable, probe.lease.map(|lease| lease.epoch)),
        (false, Some(2)),
        "the probe is written as for an unreachable origin"
    );
}

#[test]
fn a_write_whose_login_is_refused_says_so_and_may_not_have_changed_the_lease() {
    let world = World::new();
    let refused = Wrapped::new(&world, Mode::LoginRefused);
    let error = world
        .leases_on(&refused, &world.harness)
        .take()
        .expect_err("refused");
    assert_eq!(
        (error.class, &error.reason),
        (
            Class::Refused,
            &Reason::from(LeaseReason::RecordsLoginRefused {
                reason: REFUSED.to_owned(),
                what: UNANSWERED.to_owned(),
            })
        )
    );
    assert_eq!(refused.writes.get(), 1);
}

#[test]
fn a_push_whose_answer_never_came_says_the_lease_may_or_may_not_have_changed() {
    let world = World::new();
    let unanswered = Wrapped::new(&world, Mode::Unanswered);
    let error = world
        .leases_on(&unanswered, &world.harness)
        .take()
        .expect_err("no answer");
    assert_eq!(
        (error.class, &error.reason),
        (
            Class::Unavailable,
            &Reason::from(LeaseReason::GithubUnreachable {
                reason: "the push timed out".to_owned(),
                what: UNANSWERED.to_owned(),
            })
        )
    );
    assert_eq!(unanswered.writes.get(), 1);
}

#[test]
fn a_lease_command_waits_on_the_lease_lock_and_is_unavailable_past_the_wait() {
    let world = World::new();
    fs::create_dir_all(world.platform.state_dir()).expect("the state directory");
    let path = world.state(LOCK);
    let held = world
        .platform
        .lock_exclusive(&path, None)
        .expect("the test holds the lock");
    let wait = Duration::from_millis(50);
    let error = world
        .leases()
        .with_lock_wait(wait)
        .take()
        .expect_err("the lock is held");
    assert_eq!(
        (error.class, &error.reason),
        (
            Class::Unavailable,
            &Reason::from(LeaseReason::LeaseLockHeld {
                path: path.clone(),
                wait,
            })
        )
    );
    assert_eq!(world.tip("lease"), None);
    drop(held);
    world.leases().take().expect("taken once the lock is free");
    assert!(
        world
            .platform
            .operations()
            .contains(&Operation::LockExclusive {
                path,
                wait: Some(LOCK_WAIT),
            })
    );
    assert_eq!(LOCK_WAIT, Duration::from_secs(120));
}

struct Logging<'a> {
    inner: &'a FakeHarness,
    log: PathBuf,
    fence: PathBuf,
    list_all_fails: bool,
    list_fails: bool,
}

impl<'a> Logging<'a> {
    fn new(world: &'a World) -> Self {
        Self {
            inner: &world.harness,
            log: world.log(),
            fence: world.state("fenced"),
            list_all_fails: false,
            list_fails: false,
        }
    }

    fn note(&self, line: &str) {
        let fenced = if self.fence.exists() { "yes" } else { "no" };
        let mut text = fs::read_to_string(&self.log).unwrap_or_default();
        text.push_str(&format!("{line} fenced={fenced}\n"));
        fs::write(&self.log, text).expect("the log is written");
    }
}

fn failed(command: &str) -> Error {
    Error::from(VcsReason::CommandFailed {
        command: command.to_owned(),
        cause: "exit 1".to_owned(),
    })
}

impl Harness for Logging<'_> {
    fn launch(&self, spec: &LaunchSpec, limit: Duration) -> Result<Launched, Error> {
        self.inner.launch(spec, limit)
    }

    fn list(&self, all: bool, limit: Duration) -> Result<Vec<SessionListing>, Error> {
        self.note(if all { "list --all" } else { "list" });
        if (all && self.list_all_fails) || (!all && self.list_fails) {
            return Err(failed("claude agents --json"));
        }
        self.inner.list(all, limit)
    }

    fn stop(&self, id: &str, limit: Duration) -> Result<(), Error> {
        self.note(&format!("stop {id}"));
        self.inner.stop(id, limit)
    }

    fn remove(&self, id: &str, limit: Duration) -> Result<(), Error> {
        self.inner.remove(id, limit)
    }

    fn logs(&self, id: &str, limit: Duration) -> Result<String, Error> {
        self.inner.logs(id, limit)
    }

    fn send(&self, id: &str, text: &str, limit: Duration) -> Result<(), Error> {
        self.inner.send(id, text, limit)
    }

    fn read_transcript(
        &self,
        session: &SessionListing,
        parse_after: Duration,
        limit: Duration,
    ) -> Result<Option<Activity>, Error> {
        self.inner.read_transcript(session, parse_after, limit)
    }

    fn tool_calls(&self, harness_id: &str, limit: Duration) -> Result<Option<SessionCalls>, Error> {
        self.inner.tool_calls(harness_id, limit)
    }

    fn capabilities(&self) -> HarnessCapabilities {
        self.inner.capabilities()
    }
}

fn lost(world: &World) {
    world.mine(&held(MACHINE, 2, FRESH));
    world.origin(&held("laptop", 3, FRESH));
}

fn outcome(result: Result<Done, Error>) -> String {
    let reason = result.expect_err("fenced").reason;
    let Reason::Lease(LeaseReason::LeaseLostFenced { outcome, .. }) = reason else {
        panic!("not a fence: {reason:?}");
    };
    outcome
}

#[test]
fn the_fence_writes_the_fence_first_then_stops_the_team_sessions_then_the_heartbeat() {
    let stopped = SessionListing {
        state: Some("stopped".to_owned()),
        ..session(Some("x1"), "T3-builder", None)
    };
    let world = World::with_sessions(vec![
        session(Some("c1"), "coordinator", None),
        session(Some("s1"), "scratch", None),
        session(Some("a1"), "assistant", None),
        session(Some("b1"), "T5-builder", None),
        session(Some("u1"), "T5-Builder", None),
        session(Some("o1"), "T7-ops", None),
        session(Some("r1"), "T12-rust-step-2", None),
        stopped,
    ]);
    lost(&world);
    let logging = Logging::new(&world);
    assert_eq!(
        outcome(world.leases_on(&world.vcs, &logging).probe()),
        "stopped coordinator (c1), assistant (a1), T5-builder (b1), T7-ops (o1, ended by team-ops-end), T12-rust-step-2 (r1); heartbeat disabled"
    );
    let home = world.home.display();
    assert_eq!(
        world.logged(),
        [
            "list --all fenced=yes".to_owned(),
            "stop c1 fenced=yes".to_owned(),
            "stop a1 fenced=yes".to_owned(),
            "stop b1 fenced=yes".to_owned(),
            format!("team-ops-end T7 home={home} fenced=yes"),
            "stop r1 fenced=yes".to_owned(),
            format!("team-timers disable home={home} fenced=yes"),
        ]
    );
    assert_eq!(world.live(), ["scratch", "T5-Builder", "T7-ops"]);
    let fence: serde_json::Value =
        serde_json::from_slice(&fs::read(world.state("fenced")).expect("the fence"))
            .expect("the fence parses");
    assert_eq!(
        fence,
        serde_json::json!({"since": NOW, "holder": "laptop", "epoch": 3})
    );
}

#[test]
fn an_ops_session_that_team_ops_end_cannot_end_is_stopped_and_the_failure_said() {
    let world = World::with_sessions(vec![session(Some("o1"), "T7-ops", None)]);
    world.script("team-ops-end", "exit 1", "echo 'no answer file' >&2");
    lost(&world);
    assert_eq!(
        outcome(world.leases().probe()),
        "stopped T7-ops (o1); heartbeat disabled; could not end T7-ops (o1) with team-ops-end (no answer file), so its transcript is kept: run team-ops-end T7"
    );
    assert!(world.live().is_empty());
}

#[test]
fn a_failing_stop_still_stops_the_rest_and_disables_the_heartbeat_and_each_failure_is_said() {
    let world = World::with_sessions(vec![
        session(None, "T9-reviewer", Some("abcdef0123456789")),
        session(Some("b1"), "T5-builder", None),
    ]);
    world.script("team-timers", "exit 3", "echo 'systemctl is not here' >&2");
    lost(&world);
    let said = outcome(world.leases().probe());
    assert_eq!(
        said,
        format!(
            "stopped T5-builder (b1); could not stop T9-reviewer (abcdef01): {}; could not disable the heartbeat (systemctl is not here); run team-timers disable",
            failed_stop("abcdef01")
        )
    );
    assert!(said.contains("no session abcdef01"), "{said}");
    assert_eq!(world.live(), ["T9-reviewer"]);
    assert!(
        world
            .logged()
            .iter()
            .any(|line| line.starts_with("team-timers disable"))
    );
}

fn failed_stop(id: &str) -> String {
    let harness = FakeHarness::new();
    harness
        .stop(id, LIMIT)
        .expect_err("no such session")
        .to_string()
        .lines()
        .next()
        .unwrap_or_default()
        .to_owned()
}

#[test]
fn a_list_that_cannot_read_every_session_falls_back_to_the_live_list_and_says_so() {
    let world = World::with_sessions(vec![session(Some("c1"), "coordinator", None)]);
    lost(&world);
    let mut logging = Logging::new(&world);
    logging.list_all_fails = true;
    assert_eq!(
        outcome(world.leases_on(&world.vcs, &logging).probe()),
        "stopped coordinator (c1); heartbeat disabled; could not read the session list with --all (claude agents --json --all), so a session whose turn is done may still run: stop it with claude stop <id>"
    );
    assert!(world.live().is_empty());
}

#[test]
fn a_session_list_that_cannot_be_read_stops_nothing_and_still_disables_the_heartbeat() {
    let world = World::with_sessions(vec![session(Some("c1"), "coordinator", None)]);
    lost(&world);
    let mut logging = Logging::new(&world);
    logging.list_all_fails = true;
    logging.list_fails = true;
    assert_eq!(
        outcome(world.leases_on(&world.vcs, &logging).probe()),
        "no team session was live; heartbeat disabled; could not read the live session list (claude agents --json), so no session was stopped"
    );
    assert_eq!(world.live(), ["coordinator"]);
}

#[test]
fn a_take_clears_the_fence() {
    let world = World::new();
    lost(&world);
    world.leases().probe().expect_err("fenced");
    assert!(world.fenced());
    let error = world.leases().renew().expect_err("still fenced");
    assert_eq!(error.reason.id(), "lease_lost_fenced");
    world.origin(&released("laptop", 3));
    assert_eq!(
        world.leases().take().expect("taken"),
        written("home-pc holds the lease, epoch 4")
    );
    assert!(!world.fenced());
}

#[test]
fn the_state_directory_is_made_and_a_cleared_fence_removed_through_the_port() {
    let world = World::new();
    lost(&world);
    world.leases().probe().expect_err("fenced");
    world.origin(&released("laptop", 3));
    world.leases().take().expect("taken");
    let operations = world.platform.operations();
    let made = Operation::CreateDirAll {
        path: world.platform.state_dir(),
    };
    let first = |wanted: &dyn Fn(&Operation) -> bool| operations.iter().position(wanted);
    let made_at = first(&|operation| *operation == made).expect("the state directory is made");
    let locked_at = first(&|operation| matches!(operation, Operation::LockExclusive { .. }))
        .expect("the lock is taken");
    assert!(made_at < locked_at, "{operations:?}");
    let mark = world.state("fenced");
    for wanted in [
        Operation::FileState { path: mark.clone() },
        Operation::Remove { path: mark },
    ] {
        assert!(operations.contains(&wanted), "{wanted:?}");
    }
    assert!(!world.fenced());
}

#[test]
fn the_fence_reads_the_team_home_and_a_marks_time_through_the_port() {
    let world = World::new();
    lost(&world);
    world.leases().probe().expect_err("fenced");
    let root = world.root.path();
    let environment = Environment {
        team_home: Some(world.home.clone().into_os_string()),
        ..Environment::inside(root)
    };
    let platform = FakePlatform::with_environment(root, environment).expect("the fake platform");
    assert!(fence::lease_refusal(&platform, "posts nothing").is_some());
    let operations = platform.operations();
    let marked = Operation::FileState {
        path: world.state("fenced"),
    };
    for wanted in [Operation::TeamHome, marked] {
        assert!(operations.contains(&wanted), "{wanted:?}");
    }
}

#[test]
fn the_fence_refuses_as_unread_when_the_team_home_is_not_there() {
    let world = World::new();
    let root = world.root.path();
    let absent = root.join("no-such-home");
    let environment = Environment {
        team_home: Some(absent.clone().into_os_string()),
        ..Environment::inside(root)
    };
    let platform = FakePlatform::with_environment(root, environment).expect("the fake platform");

    let refusal = fence::lease_refusal(&platform, "posts nothing").expect("refused");

    let Reason::Lease(LeaseReason::LeaseRefusalUnread { cause, .. }) = &refusal else {
        panic!("{refusal:?}");
    };
    let named = format!("the team home {} is not a directory", absent.display());
    assert!(cause.contains(&named), "{cause}");
}

#[test]
fn the_zone_is_read_from_the_team_home_afresh_at_each_call() {
    let world = World::new();
    let root = world.root.path();
    let environment = Environment {
        team_home: Some(world.home.clone().into_os_string()),
        ..Environment::inside(root)
    };
    let platform = FakePlatform::with_environment(root, environment).expect("the fake platform");
    let zone = || fence::zone(&platform);
    let at = at("2026-12-04T09:41:00Z");
    assert_eq!(zone().clock(at), "09:41");
    assert!(!zone().is_fallback());
    fs::write(
        world.home.join("zone.json"),
        r#"{"zone": "Pacific/Kiritimati"}"#,
    )
    .expect("zone.json");
    assert_eq!(zone().clock(at), "23:41");
    fs::write(world.home.join("zone.json"), r#"{"zone": "Asia/Kolkata"}"#).expect("zone.json");
    assert_eq!(zone().clock(at), "15:11");
    fs::write(world.home.join("zone.json"), r#"{"zone": "+08:00"}"#).expect("zone.json");
    assert_eq!(zone().clock(at), "09:41 UTC");
    fs::write(world.home.join("zone.json"), [0xff, 0xfe]).expect("zone.json");
    assert_eq!(zone().clock(at), "09:41 UTC");
}

#[test]
fn a_crash_after_the_push_leaves_a_state_the_next_read_corrects() {
    let world = World::new();
    let crashing = Wrapped::new(&world, Mode::Crash);
    let error = world
        .leases_on(&crashing, &world.harness)
        .take()
        .expect_err("crashed");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(world.on_origin().holder.as_deref(), Some(MACHINE));
    assert_eq!(world.written(), None);
    let unrecorded = world.leases().check().expect_err("unrecorded");
    assert_eq!(
        (unrecorded.class, unrecorded.reason),
        (
            Class::Refused,
            Reason::from(LeaseReason::LeaseUnrecorded {
                machine: MACHINE.to_owned(),
                epoch: 1,
            })
        )
    );
    assert!(!world.fenced());
    assert_eq!(
        world.leases().take().expect("taken"),
        written("home-pc holds the lease, epoch 1")
    );
    assert_eq!(
        world.leases().check().expect("held"),
        "home-pc holds the lease, epoch 1"
    );
}

#[test]
fn a_probe_of_the_lease_held_here_changes_nothing_and_records_what_it_read() {
    let world = World::new();
    let tip = world.mine(&held(MACHINE, 2, FRESH));
    assert_eq!(
        world.leases().probe().expect("probed"),
        Done::Nothing("home-pc holds the lease, epoch 2".to_owned())
    );
    let probe = world.probe();
    assert_eq!(
        (probe.checked_at.as_str(), probe.reachable, probe.tip),
        (NOW, true, Some(tip))
    );
}

#[test]
fn status_reads_origin_and_shows_the_lease_as_confirmed() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, FRESH));
    let shown = world.leases().status().expect("shown");
    assert_eq!((shown.unconfirmed, shown.fenced_now), (None, None));
    assert_eq!(
        (shown.view.confirmed, shown.view.mine, shown.view.lost),
        (true, true, false)
    );
    assert_eq!(shown.view.lease, world.on_origin());
}

#[test]
fn status_that_reads_the_lease_lost_fences_this_machine_and_shows_it_fenced() {
    let world = World::with_sessions(vec![session(Some("c1"), "coordinator", None)]);
    lost(&world);
    let tip = world.tip("lease");
    let shown = world.leases().status().expect("shown");
    assert_eq!(
        (shown.view.lost, shown.view.fenced.as_deref()),
        (true, Some(NOW))
    );
    let fence = shown.fenced_now.expect("the fence it made");
    assert!(
        fence.starts_with("home-pc no longer holds the lease: laptop holds it (epoch 3); fenced home-pc: stopped coordinator (c1)"),
        "{fence}"
    );
    assert!(
        fence.ends_with("; team lease take clears the fence"),
        "{fence}"
    );
    assert!(world.fenced());
    assert!(world.live().is_empty());
    assert_eq!(world.tip("lease"), tip);
    let disabled = [format!(
        "team-timers disable home={} fenced=yes",
        world.home.display()
    )];
    assert_eq!(world.logged(), disabled);
    world.clock.advance(Duration::from_secs(60));
    let again = world.leases().status().expect("shown");
    assert_eq!(
        (again.view.fenced.as_deref(), again.fenced_now),
        (Some(NOW), None)
    );
    assert_eq!(world.logged(), disabled);
}

#[test]
fn status_with_origin_unreachable_shows_the_last_known_lease_unconfirmed() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, FRESH));
    world.leases().status().expect("shown");
    world.vcs.set_reachable(false);
    let shown = world.leases().status().expect("shown");
    assert_eq!(
        shown.unconfirmed.map(|error| error.reason),
        Some(Reason::from(LeaseReason::GithubUnreachable {
            reason: UNREACHABLE.to_owned(),
            what: "showing the last known lease, unconfirmed".to_owned(),
        }))
    );
    assert_eq!((shown.view.confirmed, shown.view.lease.epoch), (false, 2));
}

fn reads_stale(here: &World, holder: &World) -> bool {
    here.leases_on(&holder.vcs, &here.harness)
        .status()
        .expect("shown")
        .view
        .stale
}

fn a_holder_elsewhere_is_judged_by_this_machine_s_readings(holders_clock: &str) {
    let here = World::new();
    let holder = World::of(LAPTOP, holders_clock);
    let there = holder.leases();
    let leases = here.leases_on(&holder.vcs, &here.harness);
    there.take().expect("taken");
    for minute in 1..=180 {
        here.clock.advance(MINUTE);
        holder.clock.advance(MINUTE);
        if minute % 15 == 0 {
            there.renew().expect("renewed");
        }
        assert!(!reads_stale(&here, &holder), "stale at minute {minute}");
        assert_eq!(
            leases.take().expect_err("held elsewhere").class,
            Class::Conflict,
            "minute {minute}"
        );
    }
    for minute in 1..=60 {
        here.clock.advance(MINUTE);
        assert!(!reads_stale(&here, &holder), "stale after {minute} minutes");
    }
    here.clock.advance(MINUTE);
    assert!(reads_stale(&here, &holder), "fresh after 61 minutes");
    let error = leases.take().expect_err("held elsewhere");
    assert_eq!(error.class, Class::Refused);
    let said = error.to_string();
    assert!(
        said.contains("seen unchanged here for 61 minutes")
            && said.contains("steal it with team lease take --steal"),
        "{said}"
    );
    let typed = Typed {
        shown: LAPTOP.to_owned(),
        typed: LAPTOP.to_owned(),
    };
    assert_eq!(
        leases.steal(Some(&typed)).expect("stolen"),
        written("home-pc holds the lease, epoch 2, stolen from laptop")
    );
    assert_eq!(holder.on_origin().holder.as_deref(), Some(MACHINE));
}

#[test]
fn a_holder_two_hours_ahead_is_fresh_while_it_renews_and_stale_an_hour_after_it_stops() {
    a_holder_elsewhere_is_judged_by_this_machine_s_readings("2026-12-01T02:00:00Z");
}

#[test]
fn a_holder_two_hours_behind_is_fresh_while_it_renews_and_stale_an_hour_after_it_stops() {
    a_holder_elsewhere_is_judged_by_this_machine_s_readings("2026-11-30T22:00:00Z");
}

#[test]
fn a_jump_of_this_machine_s_clock_adds_at_most_180_seconds_to_the_count() {
    let world = World::new();
    world.origin(&held(LAPTOP, 3, FRESH));
    assert_eq!(world.count(), 0);
    world.clock.advance(MINUTE);
    assert_eq!(world.count(), 60);
    world.clock.set(at("2026-12-01T08:01:00Z"));
    assert_eq!(world.count(), 240);
    world.clock.set(at("2026-12-01T00:01:00Z"));
    assert_eq!(world.count(), 240);
    world.clock.advance(MINUTE);
    assert_eq!(world.count(), 300);
}

#[test]
fn an_unreachable_origin_leaves_the_count_still_and_it_goes_on_after() {
    let world = World::new();
    world.origin(&held(LAPTOP, 3, FRESH));
    world.count();
    world.clock.advance(MINUTE);
    assert_eq!(world.count(), 60);
    world.vcs.set_reachable(false);
    for _ in 0..90 {
        world.clock.advance(MINUTE);
        assert_eq!(world.count(), 60);
    }
    world.vcs.set_reachable(true);
    world.clock.advance(MINUTE);
    assert_eq!(world.count(), 120);
}

#[test]
fn the_count_starts_from_nothing_at_a_new_commit_and_at_this_machine_s_own_write() {
    let world = World::new();
    world.origin(&held(LAPTOP, 3, FRESH));
    world.unrenewed(40);
    world.origin(&held(LAPTOP, 3, NOW));
    world.clock.advance(MINUTE);
    assert_eq!(world.count(), 0);
    world.mine(&held(MACHINE, 4, NOW));
    world.unrenewed(40);
    world.leases().renew().expect("renewed");
    assert_eq!(world.probe().unchanged_seconds, 0);
}

#[test]
fn the_count_goes_on_from_the_probe_on_disk_and_from_nothing_without_one_that_reads() {
    let world = World::new();
    let tip = world.origin(&held(LAPTOP, 3, FRESH));
    world.unrenewed(40);
    world.clock.advance(MINUTE);
    assert_eq!(world.count(), 41 * 60);

    let mut older = serde_json::to_value(world.probe()).expect("the probe encodes");
    older
        .as_object_mut()
        .expect("an object")
        .remove("unchanged_seconds")
        .expect("the field");
    world.write_probe(&older.to_string());
    assert_eq!(world.count(), 0);

    world.unrenewed(40);
    world.write_probe("{");
    assert_eq!(world.count(), 0);

    world.unrenewed(40);
    fs::remove_file(world.state("probe.json")).expect("the probe is removed");
    assert_eq!(world.count(), 0);
    assert_eq!(world.probe().tip, Some(tip));
}

#[test]
fn the_watch_renews_this_machine_s_own_lease_when_its_stamp_is_ahead() {
    let world = World::new();
    world.mine(&held(MACHINE, 2, "2026-12-01T08:00:00Z"));
    assert_eq!(
        world.leases().watch().expect("watched"),
        written("home-pc renewed the lease, epoch 2")
    );
    assert_eq!(world.on_origin().renewed_at.as_deref(), Some(NOW));
}
