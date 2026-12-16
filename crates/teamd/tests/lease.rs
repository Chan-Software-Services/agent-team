#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

mod support;

use std::fs;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

use serde_json::{Value, json};
use std::time::{Duration, Instant};

use support::{Gate, Layout, Log, Served, UID};
use team_api::client::{Client, ClientError};
use team_api::wire::{
    LeaseAccept, LeaseAnchorRequest, LeaseAnswer, LeaseOutcome, LeaseReleaseRequest, LeaseState,
    LeaseSteal, LeaseTakeRequest,
};
use team_clock::{FakeClock, Timestamp};
use team_core::lease::Ports;
use team_model::error::Class;
use team_model::lease::{Anchor, Lease, LocalLease, State, Time};
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_platform::socket::Peer;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit, Record, RecordRead, RecordWrite};
use team_vcs::vcs::Vcs;
use teamd::lease::{LeasePorts, PortsFactory};
use teamd::words::Recheck;

use team_harness::fake::FakeHarness;

const MACHINE: &str = "home-pc";
const NOW: &str = "2026-12-01T00:00:00Z";
const FRESH: &str = "2026-11-30T23:50:00Z";
const CALLER: u32 = 4_100_001;
const LEDGER_ONE: &str = "{\"n\":1}\n";
const LEDGER_TWO: &str = "{\"n\":1}\n{\"n\":2}\n";
const LEDGER_THREE: &str = "{\"n\":1}\n{\"n\":2}\n{\"n\":3}\n";
const WAIT: Duration = Duration::from_secs(10);
const HANGUP_SEEN: Duration = Duration::from_millis(300);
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
    served: Served,
    vcs: Arc<FakeVcs>,
    clock: Arc<FakeClock>,
    home: PathBuf,
    platform: Arc<FakePlatform>,
    log: Log,
    gate: Gate,
    baseline: Mutex<usize>,
}

impl Teamd {
    fn start() -> Teamd {
        let layout = Layout::new(Some(CALLER));
        let platform = Arc::clone(&layout.platform);
        platform.set_parent(CALLER, 1);
        let config = platform.config_dir();
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), format!("{MACHINE}\n")).expect("the machine is named");
        for name in ["team-ops-end", "team-timers"] {
            let path = layout.code.join("bin").join(name);
            fs::write(&path, SCRIPT).expect("the script is written");
            fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("the script runs");
        }
        let vcs = Arc::new(FakeVcs::new(github()));
        let clock = Arc::new(FakeClock::new(at(NOW)));
        let harness = Arc::new(FakeHarness::with_sessions(Vec::new()));
        let gate = Gate::default();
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
        let factory = gate.wrap(factory);
        let home = layout.home.clone();
        let mut parts = layout.parts();
        parts.lease = factory;
        let served = layout.serve(parts);
        let log = served.log.clone();
        Teamd {
            served,
            vcs,
            clock,
            home,
            platform,
            log,
            gate,
            baseline: Mutex::new(0),
        }
    }

    fn hang_up_on(&self, request: &str) {
        let held = self.gate.close();
        let mut stream = UnixStream::connect(self.client().socket()).expect("the socket");
        stream.write_all(request.as_bytes()).expect("the request");
        assert!(
            self.gate.work_waits(WAIT),
            "the verb's work did not start: {}",
            self.log.text()
        );
        drop(stream);
        std::thread::sleep(HANGUP_SEEN);
        drop(held);
    }

    fn wait_for(&self, what: &str, mut done: impl FnMut(&Teamd) -> bool) {
        let until = Instant::now() + WAIT;
        while !done(self) {
            assert!(
                Instant::now() < until,
                "{what} did not happen: {}",
                self.log.text()
            );
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    fn rechecks(&self) -> Vec<Recheck> {
        self.served.rechecks()
    }

    fn client(&self) -> Client {
        self.served.client()
    }

    fn tip(&self, ref_name: &str, file: &str) -> Option<String> {
        match self
            .vcs
            .read_record(&self.home, "origin", ref_name, file)
            .expect("the fake reads")
        {
            RecordRead::Found { tip, .. } => Some(tip),
            RecordRead::Absent
            | RecordRead::NoRemote
            | RecordRead::Unreachable(_)
            | RecordRead::LoginRefused(_) => None,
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
            other @ (RecordWrite::Rejected(_)
            | RecordWrite::Unreachable(_)
            | RecordWrite::LoginRefused(_)) => {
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
            other @ (RecordRead::Absent
            | RecordRead::NoRemote
            | RecordRead::Unreachable(_)
            | RecordRead::LoginRefused(_)) => {
                panic!("origin holds no lease: {other:?}")
            }
        }
    }

    fn ledger_commit(&self, text: &str) -> String {
        self.write("records", "ledger.jsonl", text.as_bytes())
    }

    fn ledger_on_disk(&self, text: &str) {
        fs::write(self.home.join("ledger.jsonl"), text).expect("the ledger is written");
        *self.baseline.lock().unwrap_or_else(PoisonError::into_inner) = text.len();
    }

    fn refuse_appends(&self) {
        let ledger = self.home.join("ledger.jsonl");
        fs::set_permissions(&ledger, fs::Permissions::from_mode(0o444))
            .expect("the ledger is read-only");
    }

    fn appended(&self) -> Vec<Value> {
        let baseline = *self.baseline.lock().unwrap_or_else(PoisonError::into_inner);
        let text = fs::read_to_string(self.home.join("ledger.jsonl")).unwrap_or_default();
        text.get(baseline..)
            .unwrap_or_default()
            .lines()
            .map(|line| {
                let mut event: Value = serde_json::from_str(line).expect("the event is JSON");
                if let Value::Object(fields) = &mut event {
                    fields.remove("v");
                    fields.remove("prev");
                }
                event
            })
            .collect()
    }

    fn root(&self) -> &Path {
        self.served.layout.root.path()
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

fn written(text: &str) -> LeaseAnswer {
    LeaseAnswer {
        outcome: LeaseOutcome::Written,
        text: text.to_owned(),
        holder: None,
        lines: None,
        warnings: Vec::new(),
    }
}

fn refused(error: &ClientError) -> (Class, &str) {
    (error.class(), error.reason_id())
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
fn a_status_whose_caller_hangs_up_still_fences_and_logs_the_fence_once() {
    let teamd = Teamd::start();
    teamd.mine(&held(MACHINE, 2, FRESH));
    teamd.origin(&held("laptop", 3, FRESH));
    teamd.hang_up_on("GET /v1/lease/status HTTP/1.1\r\nHost: teamd\r\n\r\n");
    let fenced = teamd.platform.state_dir().join("fenced");
    teamd.wait_for("the fence", |_| fenced.exists());
    let line = "a lease read fenced this machine: home-pc no longer holds the lease: laptop holds it (epoch 3); fenced home-pc: ";
    teamd.wait_for("the fence's log line", |teamd| {
        teamd.log.text().contains(line)
    });
    std::thread::sleep(HANGUP_SEEN);
    assert_eq!(
        teamd.log.text().matches(line).count(),
        1,
        "{}",
        teamd.log.text()
    );
}

#[test]
fn a_take_whose_caller_hangs_up_still_appends_its_ledger_accepted_line() {
    let teamd = Teamd::start();
    teamd.origin(&anchored(released("laptop", 3), LEDGER_THREE));
    teamd.ledger_on_disk(LEDGER_ONE);
    let body = serde_json::to_string(&accept(Some("1"))).expect("the request encodes");
    teamd.hang_up_on(&format!(
        "POST /v1/lease/take HTTP/1.1\r\nHost: teamd\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    ));
    teamd.wait_for("the take", |teamd| {
        teamd.on_origin().holder.as_deref() == Some(MACHINE)
    });
    teamd.wait_for("the ledger-accepted line", |teamd| {
        !teamd.appended().is_empty()
    });
    let appended = teamd.appended();
    assert_eq!(appended.len(), 1, "{appended:?}");
    assert_eq!(appended[0]["event"], "ledger-accepted");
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
    assert_eq!(teamd.appended(), Vec::<Value>::new());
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
    assert_eq!(teamd.appended(), Vec::<Value>::new());
    assert_eq!(
        client.lease_take(&accept(Some("1"))).expect("accepted"),
        written("home-pc holds the lease, epoch 4, accepting the ledger at line 1")
    );
    assert_eq!(
        teamd.appended(),
        vec![json!({
            "ts": NOW,
            "task": "team",
            "event": "ledger-accepted",
            "machine": MACHINE,
            "epoch": 4,
            "anchor": anchor_json(LEDGER_THREE),
            "ledger": anchor_json(LEDGER_ONE),
        })]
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
        teamd.refuse_appends();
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
            warning.ends_with("Permission denied (os error 13); its log holds the line"),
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
    assert_eq!(error.class(), Class::Refused);
    assert_eq!(teamd.tip("lease", "lease.json"), Some(tip));
    assert_eq!(teamd.appended(), Vec::<Value>::new());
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
        vec![json!({
            "ts": NOW,
            "task": "team",
            "event": "ledger-accepted",
            "machine": MACHINE,
            "epoch": 4,
            "anchor": anchor_json(LEDGER_THREE),
            "ledger": anchor_json(LEDGER_ONE),
        })]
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
    assert_eq!(teamd.appended(), Vec::<Value>::new());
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
