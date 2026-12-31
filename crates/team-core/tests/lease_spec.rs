#![cfg(test)]

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::Command;
use std::time::Duration;

use quint_connect::runner::{self, RunConfig};
use quint_connect::{Driver, State, Step};
use serde::Deserialize;
use team_clock::FakeClock;
use team_core::lease::{Leases, Place, Ports};
use team_core::ledger;
use team_core::writer::{Answer, Request, Writer};
use team_harness::fake::FakeHarness;
use team_model::error::{Error, LeaseReason, Reason};
use team_model::lease::{Anchor, Lease, LocalLease, Probe, State as Held, Typed};
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit, Record, RecordRead, RecordWrite};
use team_vcs::vcs::Vcs;
use tempfile::TempDir;

const MACHINES: [&str; 2] = ["a", "b"];
const START: &str = "2026-12-01T00:00:00Z";
const LEDGER: &str = "ledger.jsonl";
const DRIVER: &str = "the_lease_module_follows_the_spec";
const SKIPPED: &str = "skipped: the lease spec's driver runs only with AGENT_TEAM_QUINT=1, as tests/lease-spec sets it, since it needs quint 0.35.0 on PATH";

type Failed = Box<dyn std::error::Error + Send + Sync>;

#[derive(Debug, PartialEq, Eq, Deserialize)]
struct SpecAnchor {
    lines: u64,
    head: u64,
}

#[derive(Debug, PartialEq, Eq, Deserialize)]
struct SpecLease {
    holder: String,
    epoch: u64,
    held: bool,
    anchor: SpecAnchor,
}

#[derive(Debug, PartialEq, Eq, Deserialize)]
struct SpecRecord {
    holder: String,
    epoch: u64,
    held: bool,
}

#[derive(Debug, PartialEq, Eq, Deserialize)]
struct SpecProbe {
    reachable: bool,
    holder: String,
    epoch: u64,
    held: bool,
}

#[derive(Debug, PartialEq, Eq, Deserialize)]
struct Team {
    lease: SpecLease,
    #[serde(rename = "originLedger")]
    origin_ledger: Vec<u64>,
    record: BTreeMap<String, SpecRecord>,
    fenced: BTreeMap<String, bool>,
    offline: BTreeMap<String, bool>,
    probe: BTreeMap<String, SpecProbe>,
    #[serde(rename = "readEpoch")]
    read_epoch: BTreeMap<String, u64>,
    ledger: BTreeMap<String, Vec<u64>>,
    #[serde(rename = "nextLine")]
    next_line: u64,
}

struct Machine {
    _root: TempDir,
    platform: FakePlatform,
    harness: FakeHarness,
    writer: Writer,
    home: PathBuf,
    code: PathBuf,
    offline: bool,
    read_epoch: u64,
}

struct Lease2Spec {
    vcs: FakeVcs,
    clock: FakeClock,
    machines: BTreeMap<String, Machine>,
    heads: BTreeMap<String, u64>,
    next_line: u64,
}

impl Machine {
    fn new(name: &str) -> Result<Machine, Failed> {
        let root = TempDir::new()?;
        let platform = FakePlatform::new(root.path())?;
        let home = root.path().join("records");
        let code = root.path().join("code");
        fs::create_dir_all(&home)?;
        fs::create_dir_all(code.join("bin"))?;
        fs::create_dir_all(platform.state_dir())?;
        fs::create_dir_all(platform.config_dir())?;
        fs::write(platform.config_dir().join("machine"), format!("{name}\n"))?;
        for (script, said) in [
            ("team-timers", "echo 'heartbeat disabled'"),
            ("team-ops-end", ""),
        ] {
            let path = code.join("bin").join(script);
            fs::write(&path, format!("#!/bin/sh\n{said}\nexit 0\n"))?;
            fs::set_permissions(&path, fs::Permissions::from_mode(0o755))?;
        }
        let writer = Writer::open(&platform, &home, None)?;
        Ok(Machine {
            _root: root,
            writer,
            platform,
            harness: FakeHarness::with_sessions(Vec::new()),
            home,
            code,
            offline: false,
            read_epoch: 0,
        })
    }

    fn state(&self, name: &str) -> PathBuf {
        self.platform.state_dir().join(name)
    }

    fn ledger(&self) -> Result<Vec<u8>, Failed> {
        match fs::read(self.home.join(LEDGER)) {
            Ok(bytes) => Ok(bytes),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(Vec::new()),
            Err(error) => Err(error.into()),
        }
    }
}

impl Lease2Spec {
    fn new() -> Result<Lease2Spec, Failed> {
        let vcs = FakeVcs::new(ScriptedGithub {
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
        });
        let mut machines = BTreeMap::new();
        for name in MACHINES {
            machines.insert(name.to_owned(), Machine::new(name)?);
        }
        let driver = Lease2Spec {
            vcs,
            clock: FakeClock::new(START.parse()?),
            machines,
            heads: BTreeMap::new(),
            next_line: 1,
        };
        driver.push(&[])?;
        Ok(driver)
    }

    fn machine(&self, name: &str) -> Result<&Machine, Failed> {
        self.machines
            .get(name)
            .ok_or_else(|| format!("the spec picked an unknown machine '{name}'").into())
    }

    fn machine_mut(&mut self, name: &str) -> Result<&mut Machine, Failed> {
        self.machines
            .get_mut(name)
            .ok_or_else(|| format!("the spec picked an unknown machine '{name}'").into())
    }

    fn leases<'a>(&'a self, machine: &'a Machine, name: &str) -> Leases<'a> {
        self.vcs.set_reachable(!machine.offline);
        Leases::new(
            Ports {
                platform: &machine.platform,
                vcs: &self.vcs,
                clock: &self.clock,
                harness: &machine.harness,
            },
            Place {
                home: machine.home.clone(),
                machine: name.to_owned(),
                code: machine.code.clone(),
            },
        )
    }

    fn reachable(&self) -> Result<(), Failed> {
        self.vcs.set_reachable(true);
        Ok(())
    }

    fn origin(&self) -> Result<Option<Lease>, Failed> {
        let home = &self.machine(MACHINES[0])?.home;
        self.reachable()?;
        match self
            .vcs
            .read_record(home, "origin", "lease", "lease.json")?
        {
            RecordRead::Found { tip, bytes } => Ok(Some(Lease::parse(&tip, &bytes)?)),
            RecordRead::Absent => Ok(None),
            RecordRead::Unreachable(reason) | RecordRead::LoginRefused(reason) => {
                Err(reason.into())
            }
            RecordRead::NoRemote => Err("the driver's team home has no origin".into()),
        }
    }

    fn records(&self) -> Result<(String, Vec<u8>), Failed> {
        let machine = self.machine(MACHINES[0])?;
        self.reachable()?;
        match self
            .vcs
            .read_record(&machine.home, "origin", "records", LEDGER)?
        {
            RecordRead::Found { tip, bytes } => Ok((tip, bytes)),
            other @ (RecordRead::Absent
            | RecordRead::NoRemote
            | RecordRead::Unreachable(_)
            | RecordRead::LoginRefused(_)) => {
                Err(format!("origin holds no records branch: {other:?}").into())
            }
        }
    }

    fn push(&self, bytes: &[u8]) -> Result<String, Failed> {
        let machine = self.machine(MACHINES[0])?;
        let parent = match self.records() {
            Ok((tip, _)) => Some(tip),
            Err(_) => None,
        };
        self.reachable()?;
        match self.vcs.write_record(
            &machine.home,
            "origin",
            "records",
            Record {
                file: LEDGER,
                bytes,
                parent: parent.as_deref(),
                message: "records: pushed by the spec's driver",
            },
        )? {
            RecordWrite::Written(tip) => Ok(tip),
            other @ (RecordWrite::Rejected(_)
            | RecordWrite::Unreachable(_)
            | RecordWrite::LoginRefused(_)) => {
                Err(format!("the push was not written: {other:?}").into())
            }
        }
    }

    fn ids(&self, ledger: &[u8]) -> Result<Vec<u64>, Failed> {
        ledger
            .split_inclusive(|byte| *byte == b'\n')
            .map(|line| {
                self.heads
                    .get(&Anchor::of(line).head)
                    .copied()
                    .ok_or_else(|| format!("a ledger line the driver never wrote: {line:?}").into())
            })
            .collect()
    }

    fn anchor(&self, anchor: Option<&Anchor>) -> Result<SpecAnchor, Failed> {
        match anchor {
            Some(anchor) if anchor.lines > 0 => {
                Ok(SpecAnchor {
                    lines: anchor.lines,
                    head: self.heads.get(&anchor.head).copied().ok_or_else(|| {
                        format!("an anchor on no line the driver wrote: {anchor:?}")
                    })?,
                })
            }
            Some(_) | None => Ok(SpecAnchor { lines: 0, head: 0 }),
        }
    }

    fn probe(machine: &Machine) -> Result<Option<Probe>, Failed> {
        match fs::read(machine.state("probe.json")) {
            Ok(bytes) => Ok(Some(serde_json::from_slice(&bytes)?)),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error.into()),
        }
    }

    fn after_read(&mut self, name: &str) -> Result<(), Failed> {
        let machine = self.machine_mut(name)?;
        if let Some(Probe {
            reachable: true,
            lease: Some(lease),
            ..
        }) = Self::probe(machine)?
        {
            machine.read_epoch = machine.read_epoch.max(lease.epoch);
        }
        Ok(())
    }

    fn take(&self, name: &str) -> Result<(), Failed> {
        let machine = self.machine(name)?;
        let _refused = self.leases(machine, name).take();
        Ok(())
    }

    fn steal(&self, name: &str) -> Result<(), Failed> {
        let holder = self
            .origin()?
            .and_then(|lease| lease.holder)
            .unwrap_or_default();
        let machine = self.machine(name)?;
        let typed = Typed {
            shown: holder.clone(),
            typed: holder,
        };
        let _refused = self.leases(machine, name).steal(Some(&typed));
        Ok(())
    }

    fn steal_accepting(&self, name: &str) -> Result<(), Failed> {
        let machine = self.machine(name)?;
        let holder = self
            .origin()?
            .and_then(|lease| lease.holder)
            .unwrap_or_default();
        let typed = Typed {
            shown: holder.clone(),
            typed: holder,
        };
        let lines = Anchor::of(&machine.ledger()?).lines.to_string();
        self.leases(machine, name)
            .steal_accepting(Some(&typed), Some(&lines))?;
        Ok(())
    }

    fn renew(&self, name: &str) -> Result<(), Failed> {
        let machine = self.machine(name)?;
        let _refused = self.leases(machine, name).renew();
        Ok(())
    }

    fn release(&self, name: &str, with_anchor: bool) -> Result<(), Failed> {
        let commit = if with_anchor {
            Some(self.records()?.0)
        } else {
            None
        };
        let machine = self.machine(name)?;
        let _refused = self.leases(machine, name).release(commit.as_deref());
        Ok(())
    }

    fn check(&self, name: &str) -> Result<bool, Failed> {
        let machine = self.machine(name)?;
        Ok(self.leases(machine, name).check().is_ok())
    }

    fn checkpoint(&self, name: &str) -> Result<(), Failed> {
        if !self.check(name)? {
            return Ok(());
        }
        let local = self.machine(name)?.ledger()?;
        let (tip, on_origin) = self.records()?;
        if !local.starts_with(&on_origin) {
            return Ok(());
        }
        let commit = if local == on_origin {
            tip
        } else {
            self.push(&local)?
        };
        let machine = self.machine(name)?;
        let _refused = self.leases(machine, name).anchor(&commit);
        Ok(())
    }

    fn append_line(&mut self, name: &str) -> Result<(), Failed> {
        self.append(name)?;
        let head = Anchor::of(&self.machine(name)?.ledger()?).head;
        self.heads.insert(head, self.next_line);
        self.next_line += 1;
        Ok(())
    }

    fn append_refused(&mut self, name: &str) -> Result<(), Failed> {
        match self.append(name) {
            Err(error)
                if matches!(
                    error.downcast_ref::<Error>().map(|error| &error.reason),
                    Some(Reason::Lease(
                        LeaseReason::MachineFenced { .. } | LeaseReason::AppendWithoutLease { .. }
                    ))
                ) =>
            {
                Ok(())
            }
            Err(error) => Err(error),
            Ok(answer) => {
                Err(format!("{name} appended where the spec refuses an append: {answer:?}").into())
            }
        }
    }

    fn append(&mut self, name: &str) -> Result<Answer, Failed> {
        let event = format!(
            r#"{{"ts":"{START}","task":"T1","event":"conversation","conversation":{{"door":"discord","id":"{}"}}}}"#,
            self.next_line
        );
        let event = ledger::read(&event, "teamd")?;
        let Machine {
            platform, writer, ..
        } = self.machine_mut(name)?;
        Ok(writer.append(
            platform,
            &Request {
                writer: "teamd".to_owned(),
                event,
                wait: None,
                key: None,
            },
        )?)
    }

    fn pull(&self, name: &str) -> Result<(), Failed> {
        let (_, on_origin) = self.records()?;
        let machine = self.machine(name)?;
        fs::write(machine.home.join(LEDGER), on_origin)?;
        Ok(())
    }

    fn set_offline(&mut self, name: &str, offline: bool) -> Result<(), Failed> {
        let since = format!("{{\"since\":\"{}\"}}\n", self.clock_text());
        let machine = self.machine_mut(name)?;
        machine.offline = offline;
        let path = machine.state("offline");
        if offline {
            fs::write(path, since)?;
        } else {
            fs::remove_file(path)?;
        }
        Ok(())
    }

    fn clock_text(&self) -> String {
        use team_clock::Clock;
        self.clock.now().to_string()
    }
}

fn picked<T: for<'de> Deserialize<'de>>(step: &Step, name: &str) -> Result<T, Failed> {
    let value = step
        .nondet_picks
        .get(name)
        .ok_or_else(|| format!("the step '{}' picked no '{name}'", step.action_taken))?;
    Ok(T::deserialize(value.clone())?)
}

impl Driver for Lease2Spec {
    type State = Team;

    fn step(&mut self, step: &Step) -> quint_connect::Result {
        let action = step.action_taken.as_str();
        if action == "init" {
            *self = Lease2Spec::new().map_err(std::io::Error::other)?;
            return Ok(());
        }
        self.clock.advance(Duration::from_secs(60));
        let name: String = picked(step, "m").map_err(std::io::Error::other)?;
        let reads = match action {
            "take" | "successorRetry" => self.take(&name).map(|()| true),
            "steal" => self.steal(&name).map(|()| true),
            "stealAccepting" => self.steal_accepting(&name).map(|()| true),
            "renew" => self.renew(&name).map(|()| true),
            "release" => picked(step, "withAnchor")
                .and_then(|with_anchor| self.release(&name, with_anchor))
                .map(|()| true),
            "checkpoint" => self.checkpoint(&name).map(|()| true),
            "probeLease" | "fence" => self.check(&name).map(|_| true),
            "appendLine" => self.append_line(&name).map(|()| false),
            "appendRefused" => self.append_refused(&name).map(|()| false),
            "pull" => self.pull(&name).map(|()| false),
            "goOffline" => self.set_offline(&name, true).map(|()| false),
            "comeBack" => self.set_offline(&name, false).map(|()| false),
            other => Err(format!("the spec took an action the driver lacks: '{other}'").into()),
        }
        .map_err(std::io::Error::other)?;
        if reads {
            self.after_read(&name).map_err(std::io::Error::other)?;
        }
        Ok(())
    }
}

impl Team {
    fn read(driver: &Lease2Spec) -> Result<Team, Failed> {
        let lease = driver.origin()?;
        let (_, on_origin) = driver.records()?;
        let mut team = Team {
            lease: SpecLease {
                holder: lease
                    .as_ref()
                    .and_then(|lease| lease.holder.clone())
                    .unwrap_or_default(),
                epoch: lease.as_ref().map_or(0, |lease| lease.epoch),
                held: lease
                    .as_ref()
                    .is_some_and(|lease| lease.state == Held::Held),
                anchor: driver.anchor(lease.as_ref().and_then(|lease| lease.anchor.as_ref()))?,
            },
            origin_ledger: driver.ids(&on_origin)?,
            record: BTreeMap::new(),
            fenced: BTreeMap::new(),
            offline: BTreeMap::new(),
            probe: BTreeMap::new(),
            read_epoch: BTreeMap::new(),
            ledger: BTreeMap::new(),
            next_line: driver.next_line,
        };
        for (name, machine) in &driver.machines {
            let record = match fs::read(machine.state("lease.json")) {
                Ok(bytes) => {
                    let record: LocalLease = serde_json::from_slice(&bytes)?;
                    SpecRecord {
                        holder: record.holder.unwrap_or_default(),
                        epoch: record.epoch,
                        held: record.state == Held::Held,
                    }
                }
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => SpecRecord {
                    holder: String::new(),
                    epoch: 0,
                    held: false,
                },
                Err(error) => return Err(error.into()),
            };
            let probe = match Lease2Spec::probe(machine)? {
                Some(probe) => SpecProbe {
                    reachable: probe.reachable,
                    holder: probe
                        .lease
                        .as_ref()
                        .and_then(|lease| lease.holder.clone())
                        .unwrap_or_default(),
                    epoch: probe.lease.as_ref().map_or(0, |lease| lease.epoch),
                    held: probe
                        .lease
                        .as_ref()
                        .is_some_and(|lease| lease.state == Held::Held),
                },
                None => SpecProbe {
                    reachable: true,
                    holder: String::new(),
                    epoch: 0,
                    held: false,
                },
            };
            team.record.insert(name.clone(), record);
            team.fenced
                .insert(name.clone(), machine.state("fenced").exists());
            team.offline
                .insert(name.clone(), machine.state("offline").exists());
            team.probe.insert(name.clone(), probe);
            team.read_epoch.insert(name.clone(), machine.read_epoch);
            team.ledger
                .insert(name.clone(), driver.ids(&machine.ledger()?)?);
        }
        Ok(team)
    }
}

impl State<Lease2Spec> for Team {
    fn from_driver(driver: &Lease2Spec) -> quint_connect::Result<Self> {
        Ok(Team::read(driver).map_err(std::io::Error::other)?)
    }
}

#[test]
fn the_lease_module_follows_the_spec() -> quint_connect::Result {
    if std::env::var_os("AGENT_TEAM_QUINT").is_none_or(|value| value != "1") {
        eprintln!("{SKIPPED}");
        return Ok(());
    }
    runner::run_test(
        Lease2Spec::new().expect("the driver is built"),
        runner::Config {
            test_name: DRIVER.to_owned(),
            gen_config: RunConfig {
                spec: "spec/lease.qnt".to_owned(),
                main: None,
                init: None,
                step: None,
                max_samples: Some(200),
                max_steps: Some(20),
                seed: "0x2716".to_owned(),
            },
        },
    )
}

#[test]
fn each_append_of_the_spec_fails_its_step_on_the_other_ones_answer() {
    let [a, b] = MACHINES;
    let mut driver = Lease2Spec::new().expect("the driver is built");
    driver.take(a).expect("a takes the lease");
    driver.append_line(a).expect("the holder appends");
    driver.append_line(a).expect("and appends again");
    let wrong = driver.append_refused(a).expect_err("the holder is served");
    assert!(
        wrong
            .to_string()
            .starts_with("a appended where the spec refuses"),
        "{wrong}"
    );

    driver.check(b).expect("b reads a's lease");
    driver.append_refused(b).expect("b never took the lease");
    let wrong = driver.append_line(b).expect_err("b holds no lease");
    assert!(
        wrong.to_string().starts_with("b has never taken the lease"),
        "{wrong}"
    );
    assert_eq!(
        (
            driver.next_line,
            driver.machine(b).expect("b").ledger().expect("its ledger")
        ),
        (3, Vec::new())
    );

    driver.release(a, false).expect("a releases");
    driver.append_refused(a).expect("a released the lease");
    fs::write(
        driver.machine(a).expect("a").state("fenced"),
        r#"{"since":"2026-12-01T00:00:00Z"}"#,
    )
    .expect("the fence");
    driver.append_refused(a).expect("a is fenced");
}

#[test]
fn a_failed_quint_run_fails_the_driver_with_quints_own_error() {
    let said = "error: [QNT516] Release v0.8.0 not found: TypeError: fetch failed";
    let stubs = TempDir::new().expect("a directory for the stub");
    let quint = stubs.path().join("quint");
    fs::write(&quint, format!("#!/bin/sh\necho '{said}' >&2\nexit 1\n"))
        .expect("the stub is written");
    fs::set_permissions(&quint, fs::Permissions::from_mode(0o755)).expect("the stub runs");
    let driver = Command::new(std::env::current_exe().expect("this test binary"))
        .args(["--exact", DRIVER, "--nocapture"])
        .env("AGENT_TEAM_QUINT", "1")
        .env("PATH", stubs.path())
        .output()
        .expect("the driver starts");
    let shown = String::from_utf8_lossy(&driver.stderr);
    assert!(!driver.status.success(), "{shown}");
    assert!(shown.contains(said), "{shown}");
}
