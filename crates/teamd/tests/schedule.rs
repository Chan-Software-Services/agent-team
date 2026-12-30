#![cfg(test)]

use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::wire::ScheduleStatus;
use team_clock::{Clock, FakeClock, Timestamp};
use team_core::effects::{self, Claim, check};
use team_core::notice::{self, Notice};
use team_core::replay;
use team_harness::fake::FakeHarness;
use team_harness::harness::{Harness, LaunchSpec};
use team_model::effect::Effects;
use team_model::error::{Error, PlatformReason};
use team_model::event::NewEvent;
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{Environment, Platform, ProcessSpec, Stdio};
use teamd::schedule::{Notices, Scheduler, Ticked};

static ROOTS: AtomicUsize = AtomicUsize::new(0);

struct Machine {
    root: PathBuf,
    platform: FakePlatform,
    clock: FakeClock,
}

impl Drop for Machine {
    fn drop(&mut self) {
        let _ignored = fs::remove_dir_all(&self.root);
    }
}

fn at(text: &str) -> Timestamp {
    text.parse().expect("a timestamp")
}

impl Machine {
    fn new(now: &str) -> Machine {
        let number = ROOTS.fetch_add(1, Ordering::SeqCst);
        let root = Path::new(env!("CARGO_TARGET_TMPDIR"))
            .join(format!("teamd-schedule-{}-{number}", std::process::id()));
        let _ignored = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("records")).expect("the team home");
        fs::create_dir_all(root.join("code/bin")).expect("the code");
        let platform = FakePlatform::with_environment(
            &root,
            Environment {
                team_home: Some(root.join("records").into_os_string()),
                ..Environment::inside(&root)
            },
        )
        .expect("the fake platform");
        fs::create_dir_all(platform.environment().state_dir()).expect("the state dir");
        Machine {
            root,
            platform,
            clock: FakeClock::new(at(now)),
        }
    }

    fn code(&self) -> PathBuf {
        self.root.join("code")
    }

    fn program(&self) -> PathBuf {
        self.code().join("bin/team-timers")
    }

    fn state(&self) -> PathBuf {
        self.platform.environment().state_dir()
    }

    fn enable(&self) {
        fs::write(self.state().join("heartbeat-enabled"), "").expect("the flag");
    }

    fn last_run(&self, start: &str) {
        let record = json!({
            "schema": "team-health/1",
            "last_run": {"start": start, "end": start, "ended": "ok", "holding": true},
        });
        fs::write(self.state().join("health.json"), record.to_string()).expect("the record");
    }

    fn scheduler(&self) -> Scheduler {
        Scheduler::new(&self.code(), self.clock.now())
    }

    fn start(&self, scheduler: &mut Scheduler) -> Vec<String> {
        scheduler.start(&self.platform, self.clock.now())
    }

    fn tick(&self, scheduler: &mut Scheduler) -> Ticked {
        scheduler.tick(&self.platform, self.clock.now())
    }

    fn set(&self, now: &str) {
        self.clock.set(at(now));
    }

    fn spawned(&self) -> Vec<ProcessSpec> {
        self.platform
            .operations()
            .into_iter()
            .filter_map(|operation| {
                if let Operation::Spawn { spec } = operation {
                    Some(spec)
                } else {
                    None
                }
            })
            .collect()
    }

    fn blocking_program(&self) -> PathBuf {
        let release = self.root.join("release");
        let script = format!(
            "#!/bin/sh\nwhile [ -d '{}' ] && [ ! -e '{}' ]; do sleep 0.02; done\nexit 3\n",
            self.root.display(),
            release.display()
        );
        fs::write(self.program(), script).expect("the script");
        fs::set_permissions(self.program(), fs::Permissions::from_mode(0o755)).expect("its mode");
        release
    }
}

#[test]
fn a_disabled_heartbeat_runs_nothing_at_start_or_at_its_marks() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    assert_eq!(machine.start(&mut scheduler), Vec::<String>::new());
    machine.set("2026-12-03T12:05:00Z");
    assert_eq!(machine.tick(&mut scheduler).lines, Vec::<String>::new());
    machine.set("2026-12-03T12:10:00Z");
    assert_eq!(machine.tick(&mut scheduler).lines, Vec::<String>::new());
    assert!(machine.spawned().is_empty());
}

#[test]
fn an_enabled_heartbeat_runs_team_timers_run_at_each_five_minute_mark() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    assert_eq!(machine.start(&mut scheduler), Vec::<String>::new());
    assert_eq!(
        scheduler.next_wake(machine.clock.now()),
        Duration::from_secs(100)
    );
    machine.set("2026-12-03T12:04:59Z");
    assert_eq!(machine.tick(&mut scheduler).lines, Vec::<String>::new());
    assert!(machine.spawned().is_empty());

    machine.set("2026-12-03T12:05:00Z");
    let lines = machine.tick(&mut scheduler).lines;
    let spawned = machine.spawned();
    assert_eq!(spawned.len(), 1);
    let spec = &spawned[0];
    assert_eq!(spec.program, machine.program());
    assert_eq!(spec.args, vec![OsString::from("run")]);
    assert_eq!(
        spec.environment,
        vec![(
            OsString::from("TEAM_HEARTBEAT_JOB"),
            OsString::from("agent-team-teamd")
        )]
    );
    assert_eq!(spec.stdin, Stdio::Null);
    assert_eq!(lines.len(), 2, "{lines:?}");
    assert!(
        lines[0].starts_with("heartbeat: team-timers run started at 2026-12-03T12:05:00Z, pid "),
        "{lines:?}"
    );
    assert_eq!(
        lines[1],
        "heartbeat: the run started at 2026-12-03T12:05:00Z ended at 2026-12-03T12:05:00Z with exit 0"
    );
    assert_eq!(
        scheduler.status(),
        ScheduleStatus {
            last_run: Some("2026-12-03T12:05:00Z".to_owned()),
            last_exit: Some(0),
        }
    );
    assert_eq!(
        scheduler.next_wake(machine.clock.now()),
        Duration::from_secs(300)
    );

    machine.set("2026-12-03T12:10:00Z");
    machine.tick(&mut scheduler);
    assert_eq!(machine.spawned().len(), 2);
}

#[test]
fn a_run_records_its_exit_in_the_status_and_the_log() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    machine.platform.script_exit(&machine.program(), 75);
    let mut scheduler = machine.scheduler();
    assert_eq!(
        scheduler.status(),
        ScheduleStatus {
            last_run: None,
            last_exit: None
        }
    );
    machine.start(&mut scheduler);
    machine.set("2026-12-03T12:05:00Z");
    let lines = machine.tick(&mut scheduler).lines;
    assert!(
        lines
            .last()
            .is_some_and(|line| line.ends_with("with exit 75")),
        "{lines:?}"
    );
    assert_eq!(scheduler.status().last_exit, Some(75));
}

#[test]
fn missed_marks_run_once_when_the_clock_jumps_past_them() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);
    machine.set("2026-12-03T12:31:10Z");
    machine.tick(&mut scheduler);
    assert_eq!(machine.spawned().len(), 1);
    assert_eq!(
        scheduler.next_wake(machine.clock.now()),
        Duration::from_secs(230)
    );
    machine.set("2026-12-03T12:34:59Z");
    machine.tick(&mut scheduler);
    assert_eq!(machine.spawned().len(), 1);
}

#[test]
fn the_8_hour_step_back_of_2026_12_06_leaves_a_mark_due_at_once() {
    let machine = Machine::new("2026-12-06T01:18:54Z");
    machine.enable();
    machine.last_run("2026-12-06T01:16:00Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    assert_eq!(machine.start(&mut scheduler), Vec::<String>::new());

    machine.set("2026-12-05T17:19:23Z");
    assert_eq!(scheduler.next_wake(machine.clock.now()), Duration::ZERO);
    let Ticked { lines, beat } = machine.tick(&mut scheduler);
    assert_eq!(
        lines.first().map(String::as_str),
        Some(
            "heartbeat: the clock went back: the next mark, 2026-12-06T01:20:00Z, is over five minutes after 2026-12-05T17:19:23Z, so a mark is due now"
        ),
        "{lines:?}"
    );
    assert!(beat);
    assert_eq!(machine.spawned().len(), 1);
    assert_eq!(
        scheduler.next_wake(machine.clock.now()),
        Duration::from_secs(37)
    );

    machine.set("2026-12-05T17:20:00Z");
    machine.tick(&mut scheduler);
    assert_eq!(machine.spawned().len(), 2);
}

#[test]
fn a_step_forward_of_8_hours_runs_once_and_realigns() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);

    machine.set("2026-12-03T20:04:10Z");
    assert!(machine.tick(&mut scheduler).beat);
    assert_eq!(machine.spawned().len(), 1);
    assert_eq!(
        scheduler.next_wake(machine.clock.now()),
        Duration::from_secs(50)
    );
}

#[test]
fn a_step_back_of_30_seconds_mid_period_only_delays_the_mark() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);

    machine.set("2026-12-03T12:02:50Z");
    let Ticked { lines, beat } = machine.tick(&mut scheduler);
    assert_eq!(lines, Vec::<String>::new());
    assert!(!beat);
    assert!(machine.spawned().is_empty());
    assert_eq!(
        scheduler.next_wake(machine.clock.now()),
        Duration::from_secs(130)
    );
}

#[test]
fn a_step_back_of_1_second_right_after_a_mark_runs_once_more() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);
    machine.set("2026-12-03T12:05:00Z");
    machine.tick(&mut scheduler);

    machine.set("2026-12-03T12:04:59Z");
    assert_eq!(scheduler.next_wake(machine.clock.now()), Duration::ZERO);
    assert!(machine.tick(&mut scheduler).beat);
    assert_eq!(machine.spawned().len(), 2);
}

#[test]
fn a_step_back_while_a_run_is_going_skips_the_mark_and_realigns() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    machine.blocking_program();
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);
    machine.set("2026-12-03T12:05:00Z");
    machine.tick(&mut scheduler);

    machine.set("2026-12-03T04:05:02Z");
    assert_eq!(scheduler.next_wake(machine.clock.now()), Duration::ZERO);
    let Ticked { lines, beat } = machine.tick(&mut scheduler);
    assert_eq!(
        lines,
        vec![
            "heartbeat: the clock went back: the next mark, 2026-12-03T12:10:00Z, is over five minutes after 2026-12-03T04:05:02Z, so a mark is due now"
                .to_owned(),
            "heartbeat: the mark at 2026-12-03T04:05:02Z was skipped: the run started at 2026-12-03T12:05:00Z is still going"
                .to_owned(),
        ]
    );
    assert!(beat);
    assert_eq!(machine.spawned().len(), 1);
    assert_eq!(
        scheduler.next_wake(machine.clock.now()),
        Duration::from_secs(1)
    );
    machine.set("2026-12-03T04:05:03Z");
    assert!(!machine.tick(&mut scheduler).beat, "realigned to 04:10:00");
}

#[test]
fn a_tick_beats_at_each_mark_it_handles_and_not_between_marks() {
    let enabled = Machine::new("2026-12-03T12:03:20Z");
    enabled.enable();
    enabled.platform.script_exit(&enabled.program(), 0);
    let mut scheduler = enabled.scheduler();
    enabled.start(&mut scheduler);
    assert_eq!(enabled.spawned().len(), 1, "start catches up");
    assert!(!enabled.tick(&mut scheduler).beat, "start's run is no beat");
    enabled.set("2026-12-03T12:05:00Z");
    assert!(enabled.tick(&mut scheduler).beat, "a mark");
    enabled.set("2026-12-03T12:09:59Z");
    assert!(!enabled.tick(&mut scheduler).beat, "between marks");
    enabled.set("2026-12-03T12:10:00Z");
    assert!(enabled.tick(&mut scheduler).beat, "the next mark");

    let disabled = Machine::new("2026-12-03T12:03:20Z");
    let mut scheduler = disabled.scheduler();
    disabled.start(&mut scheduler);
    assert!(!disabled.tick(&mut scheduler).beat, "between marks");
    disabled.set("2026-12-03T12:05:00Z");
    assert!(disabled.tick(&mut scheduler).beat, "a disabled mark");
    disabled.set("2026-12-03T09:00:00Z");
    let Ticked { lines, beat } = disabled.tick(&mut scheduler);
    assert!(beat, "a disabled mark after a step back");
    assert_eq!(
        lines,
        vec![
            "heartbeat: the clock went back: the next mark, 2026-12-03T12:10:00Z, is over five minutes after 2026-12-03T09:00:00Z, so a mark is due now"
                .to_owned()
        ]
    );
    assert!(disabled.spawned().is_empty());

    let skipping = Machine::new("2026-12-03T12:04:00Z");
    skipping.enable();
    skipping.last_run("2026-12-03T12:00:00Z");
    skipping.blocking_program();
    let mut scheduler = skipping.scheduler();
    skipping.start(&mut scheduler);
    skipping.set("2026-12-03T12:05:00Z");
    assert!(skipping.tick(&mut scheduler).beat, "a run starts");
    skipping.set("2026-12-03T12:10:00Z");
    assert!(skipping.tick(&mut scheduler).beat, "a skipped mark");
    assert_eq!(skipping.spawned().len(), 1);

    let unable = Machine::new("2026-12-03T12:04:00Z");
    unable.enable();
    unable.last_run("2026-12-03T12:00:00Z");
    let mut scheduler = unable.scheduler();
    unable.start(&mut scheduler);
    unable.set("2026-12-03T12:05:00Z");
    assert!(unable.tick(&mut scheduler).beat, "a run that cannot start");
    assert_eq!(scheduler.status().last_run, None);
}

#[test]
fn a_last_run_over_five_minutes_old_runs_at_once_at_start() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.enable();
    machine.last_run("2026-12-03T11:58:19Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    let lines = machine.start(&mut scheduler);
    assert_eq!(
        lines[0],
        "heartbeat: the last run started at 2026-12-03T11:58:19Z, over five minutes ago, so one runs now"
    );
    assert_eq!(machine.spawned().len(), 1);
    assert_eq!(
        scheduler.status().last_run.as_deref(),
        Some("2026-12-03T12:03:20Z")
    );
}

#[test]
fn a_last_run_five_minutes_old_waits_for_the_next_mark() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.enable();
    machine.last_run("2026-12-03T11:58:20Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    assert_eq!(machine.start(&mut scheduler), Vec::<String>::new());
    assert!(machine.spawned().is_empty());
}

#[test]
fn no_health_record_runs_at_once_at_start() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.enable();
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    let lines = machine.start(&mut scheduler);
    assert_eq!(
        lines[0],
        "heartbeat: the health record holds no last run, so one runs now"
    );
    assert_eq!(machine.spawned().len(), 1);
}

#[test]
fn a_disabled_heartbeat_does_not_catch_up_at_start() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.last_run("2026-12-03T10:00:00Z");
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    assert_eq!(machine.start(&mut scheduler), Vec::<String>::new());
    assert!(machine.spawned().is_empty());
}

#[test]
fn a_mark_reached_while_a_run_is_going_is_skipped_and_logged() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    let release = machine.blocking_program();
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);
    machine.set("2026-12-03T12:05:00Z");
    let lines = machine.tick(&mut scheduler).lines;
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_eq!(
        scheduler.next_wake(machine.clock.now()),
        Duration::from_secs(1),
        "a run going is polled each second"
    );

    machine.set("2026-12-03T12:10:00Z");
    let lines = machine.tick(&mut scheduler).lines;
    assert_eq!(
        lines,
        vec![
            "heartbeat: the mark at 2026-12-03T12:10:00Z was skipped: the run started at 2026-12-03T12:05:00Z is still going"
                .to_owned()
        ]
    );
    assert_eq!(machine.spawned().len(), 1);
    assert_eq!(
        scheduler.status(),
        ScheduleStatus {
            last_run: Some("2026-12-03T12:05:00Z".to_owned()),
            last_exit: None,
        }
    );

    fs::write(&release, "").expect("the release");
    machine.set("2026-12-03T12:11:30Z");
    let deadline = Instant::now() + Duration::from_secs(10);
    let ended = loop {
        let lines = machine.tick(&mut scheduler).lines;
        if !lines.is_empty() {
            break lines;
        }
        assert!(Instant::now() < deadline, "the run never ended");
        thread::sleep(Duration::from_millis(20));
    };
    assert_eq!(
        ended,
        vec![
            "heartbeat: the run started at 2026-12-03T12:05:00Z ended at 2026-12-03T12:11:30Z with exit 3"
                .to_owned()
        ]
    );
    assert_eq!(scheduler.status().last_exit, Some(3));
    assert_eq!(machine.spawned().len(), 1);
}

#[test]
fn a_run_that_cannot_start_is_logged_and_the_schedule_goes_on() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);
    machine.set("2026-12-03T12:05:00Z");
    let lines = machine.tick(&mut scheduler).lines;
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert!(
        lines[0].starts_with("heartbeat: team-timers run could not start: "),
        "{lines:?}"
    );
    assert_eq!(
        scheduler.status(),
        ScheduleStatus {
            last_run: None,
            last_exit: None
        }
    );
    machine.platform.script_exit(&machine.program(), 0);
    machine.set("2026-12-03T12:10:00Z");
    machine.tick(&mut scheduler);
    assert_eq!(scheduler.status().last_exit, Some(0));
}

#[test]
fn the_scheduler_writes_no_ledger_and_no_file_but_its_note_of_the_run() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    let (mut scheduler, release, _run) = a_run_under_way(&machine);
    finish_the_run(&machine, &mut scheduler, &release);
    let writes: Vec<Operation> = machine
        .platform
        .operations()
        .into_iter()
        .filter(|operation| {
            matches!(
                operation,
                Operation::AppendLine { .. }
                    | Operation::AppendLines { .. }
                    | Operation::ReplaceAtomically { .. }
                    | Operation::ReplacePrivate { .. }
                    | Operation::Remove { .. }
                    | Operation::CreateDirAll { .. }
                    | Operation::MakePrivate { .. }
            )
        })
        .collect();
    let note = machine.state().join("heartbeat-run.json");
    assert!(
        matches!(
            writes.as_slice(),
            [
                Operation::ReplaceAtomically { path: noted, .. },
                Operation::Remove { path: forgotten },
            ] if *noted == note && *forgotten == note
        ),
        "{writes:?}"
    );
    assert!(!machine.root.join("records/ledger.jsonl").exists());
    assert_eq!(machine.spawned().len(), 1);
    assert!(
        machine
            .platform
            .team_home()
            .is_ok_and(|home| home == machine.root.join("records"))
    );
}

struct Coordinated {
    clock: FakeClock,
    harness: FakeHarness,
    ledger: Vec<String>,
    notices: Notices,
}

const REPORT: &str = "20261203T120000Z-0a1b2c";
const LIMIT: Duration = Duration::from_secs(30);

fn notice(id: &str) -> Notice {
    Notice {
        task: "T7".to_owned(),
        id: id.to_owned(),
        text: format!(
            "T7 report {id} from T7-builder-03: question recorded; next: team-next T7 --report {id}"
        ),
    }
}

fn effect_line(line: &str) -> serde_json::Value {
    serde_json::from_str(line).expect("a JSON line")
}

impl Coordinated {
    fn new(now: &str) -> Coordinated {
        Coordinated::resuming(now, Vec::new())
    }

    fn resuming(now: &str, ledger: Vec<String>) -> Coordinated {
        let replayed = replay::replay(joined(&ledger).as_bytes()).expect("the ledger replays");
        let reconciled = effects::reconcile(&effects::standing(&replayed), check, &|| {
            panic!("no check of the notice's kind needs the Vcs")
        });
        assert!(reconciled.settles.is_empty());
        Coordinated {
            clock: FakeClock::new(at(now)),
            harness: FakeHarness::new(),
            ledger,
            notices: Notices::new(reconciled.resend),
        }
    }

    fn coordinator(&self) -> String {
        self.harness
            .launch(
                &LaunchSpec {
                    name: Some("coordinator".to_owned()),
                    ..LaunchSpec::default()
                },
                LIMIT,
            )
            .expect("the launch")
            .id
            .expect("its id")
    }

    fn tick(&mut self, found: &[Notice]) -> Vec<String> {
        let listings = self.harness.list(true, LIMIT).expect("the list");
        let effects = replay::replay(joined(&self.ledger).as_bytes())
            .expect("the ledger replays")
            .effects
            .as_ref()
            .clone();
        let ledger = &mut self.ledger;
        self.notices.tick(
            self.clock.now(),
            &listings,
            &self.harness,
            found.to_vec(),
            effects,
            &mut |line| {
                ledger.push(text(&line));
                Ok(())
            },
        )
    }

    fn set(&self, now: &str) {
        self.clock.set(at(now));
    }

    fn texts(&self) -> Vec<String> {
        self.harness
            .sent()
            .into_iter()
            .map(|sent| sent.text)
            .collect()
    }

    fn effects(&self) -> Vec<(String, String, String)> {
        self.ledger
            .iter()
            .map(|line| {
                let line = effect_line(line);
                let field = |name: &str| line[name].as_str().unwrap_or_default().to_owned();
                (field("event"), field("key"), field("outcome"))
            })
            .collect()
    }
}

fn joined(lines: &[String]) -> String {
    lines.iter().map(|line| format!("{line}\n")).collect()
}

fn sent_and_done(id: &str) -> Vec<(String, String, String)> {
    vec![
        ("effect-claimed".to_owned(), id.to_owned(), String::new()),
        (
            "effect-settled".to_owned(),
            id.to_owned(),
            "done".to_owned(),
        ),
    ]
}

#[test]
fn a_notice_is_claimed_sent_to_the_coordinator_and_settled_once() {
    let mut machine = Coordinated::new("2026-12-03T12:00:05Z");
    let coordinator = machine.coordinator();
    let found = [notice(REPORT)];
    assert_eq!(machine.tick(&found), Vec::<String>::new());
    let sent = machine.harness.sent();
    assert_eq!(sent.len(), 1);
    assert_eq!(sent[0].id, coordinator);
    assert_eq!(sent[0].text, found[0].text);
    assert!(
        sent[0]
            .text
            .ends_with(&format!("next: team-next T7 --report {REPORT}"))
    );
    assert_eq!(machine.effects(), sent_and_done(REPORT));
    let claimed = effect_line(&machine.ledger[0]);
    assert_eq!(claimed["ts"], "2026-12-03T12:00:05Z");
    assert_eq!(claimed["task"], "T7");
    assert_eq!(claimed["effect"], "session-send");
    assert_eq!(claimed["target"], "coordinator");

    machine.set("2026-12-03T12:00:15Z");
    assert_eq!(machine.tick(&found), Vec::<String>::new());
    machine.set("2026-12-03T12:05:00Z");
    assert_eq!(machine.tick(&found), Vec::<String>::new());
    assert_eq!(machine.texts().len(), 1, "a settled notice is sent once");
    assert_eq!(machine.ledger.len(), 2);
}

#[test]
fn no_notice_is_written_while_the_coordinator_is_away_and_it_goes_on_its_return() {
    let mut machine = Coordinated::new("2026-12-03T12:00:05Z");
    let found = [notice(REPORT)];
    assert_eq!(machine.tick(&found), Vec::<String>::new());
    let stopped = machine.coordinator();
    machine.harness.stop(&stopped, LIMIT).expect("the stop");
    machine.set("2026-12-03T12:00:15Z");
    assert_eq!(machine.tick(&found), Vec::<String>::new());
    assert!(machine.ledger.is_empty(), "{:?}", machine.ledger);
    assert!(machine.texts().is_empty());

    machine
        .harness
        .remove(&stopped, LIMIT)
        .expect("the removal");
    machine.coordinator();
    machine.set("2026-12-03T12:00:25Z");
    machine.tick(&found);
    assert_eq!(machine.texts(), [found[0].text.clone()]);
    assert_eq!(machine.effects(), sent_and_done(REPORT));
}

fn text(event: &NewEvent) -> String {
    Value::Object(event.object().expect("an event")).to_string()
}

#[test]
fn a_claim_handed_over_after_the_start_is_settled_once_beside_the_starts_own() {
    let [at_start, later] = ["20261203T115900Z-9f8e7d", "20261203T115930Z-1c2d3e"];
    let claimed = |id: &str| {
        text(
            &effects::claim(
                &mut Effects::default(),
                "T7",
                &notice(id).key(),
                "2026-12-03T11:59:59Z",
            )
            .expect("the claim"),
        )
    };
    let mut machine = Coordinated::resuming("2026-12-03T12:01:00Z", vec![claimed(at_start)]);
    machine.coordinator();
    machine.ledger.push(claimed(later));
    machine.notices.resend_late(vec![Claim {
        task: "T7".to_owned(),
        key: notice(later).key(),
    }]);
    assert!(machine.notices.pending(&[], &Effects::default()));
    machine.tick(&[]);
    let settled: Vec<_> = machine.effects().split_off(2);
    assert_eq!(
        settled,
        [at_start, later].map(|id| (
            "effect-settled".to_owned(),
            id.to_owned(),
            "failed".to_owned()
        ))
    );
    assert!(!machine.notices.pending(&[], &Effects::default()));
    machine.tick(&[]);
    assert_eq!(machine.ledger.len(), 4);
    assert!(machine.texts().is_empty());
}

#[test]
fn a_claim_a_crash_left_standing_is_sent_again_at_start() {
    let mut first = Coordinated::new("2026-12-03T12:00:05Z");
    first.coordinator();
    first.tick(&[notice(REPORT)]);
    let gone = "20261203T115900Z-9f8e7d";
    first.tick(&[notice(gone)]);
    let crashed: Vec<String> = first
        .ledger
        .iter()
        .filter(|line| effect_line(line)["event"] == "effect-claimed")
        .cloned()
        .collect();
    assert_eq!(crashed.len(), 2);

    let mut machine = Coordinated::resuming("2026-12-03T12:01:00Z", crashed.clone());
    machine.coordinator();
    let lines = machine.tick(&[notice(REPORT)]);
    assert_eq!(machine.texts(), [notice(REPORT).text]);
    let written = &machine.ledger[crashed.len()..];
    let settled: Vec<serde_json::Value> = written.iter().map(|line| effect_line(line)).collect();
    let gone_settle = settled
        .iter()
        .find(|line| line["key"] == gone)
        .expect("the gone notice's settle");
    assert_eq!(gone_settle["event"], "effect-settled");
    assert_eq!(gone_settle["outcome"], "failed");
    assert_eq!(
        gone_settle["detail"],
        format!("the report {gone} owes no notice the ledger records")
    );
    assert!(lines.iter().any(|line| line.contains(gone)), "{lines:?}");
    assert!(
        settled
            .iter()
            .any(|line| line["key"] == REPORT && line["outcome"] == "done")
    );
    let replayed = replay::replay(joined(&machine.ledger).as_bytes()).expect("the ledger");
    assert!(effects::standing(&replayed).is_empty());
    assert!(
        replayed
            .report
            .bad
            .iter()
            .all(|bad| bad.machine != replay::Machine::Effect),
        "the effect machine refuses no line: {:?}",
        replayed.report.bad
    );

    machine.set("2026-12-03T12:01:10Z");
    machine.tick(&[notice(REPORT)]);
    assert_eq!(machine.texts().len(), 1);
}

#[test]
fn a_failed_send_is_settled_failed_and_claimed_again_no_sooner_than_the_next_mark() {
    let mut machine = Coordinated::new("2026-12-03T12:03:20Z");
    machine.coordinator();
    machine.harness.fail_sends(1);
    let found = [notice(REPORT)];
    let lines = machine.tick(&found);
    assert!(machine.texts().is_empty());
    let settled = effect_line(&machine.ledger[1]);
    assert_eq!(settled["event"], "effect-settled");
    assert_eq!(settled["outcome"], "failed");
    let detail = settled["detail"].as_str().expect("a detail");
    assert!(detail.contains("scripted failure"), "{detail}");
    assert!(lines.iter().any(|line| line.contains(REPORT)), "{lines:?}");

    machine.set("2026-12-03T12:04:59Z");
    machine.tick(&found);
    assert_eq!(machine.ledger.len(), 2, "no claim before the next mark");
    machine.set("2026-12-03T12:05:00Z");
    machine.tick(&found);
    assert_eq!(machine.texts(), [found[0].text.clone()]);
    assert_eq!(machine.effects()[2..], sent_and_done(REPORT)[..]);
}

#[test]
fn after_three_failed_settles_a_notice_waits_for_a_new_coordinator_session() {
    let mut machine = Coordinated::new("2026-12-03T12:03:20Z");
    let first = machine.coordinator();
    machine.harness.fail_sends(10);
    let found = [notice(REPORT)];
    let mut lines = Vec::new();
    for now in [
        "2026-12-03T12:03:20Z",
        "2026-12-03T12:05:00Z",
        "2026-12-03T12:10:00Z",
    ] {
        machine.set(now);
        lines.extend(machine.tick(&found));
    }
    assert_eq!(machine.ledger.len(), 6);
    assert!(
        lines
            .iter()
            .any(|line| line.contains("waits for a new coordinator session")),
        "{lines:?}"
    );
    machine.harness.fail_sends(0);
    for now in ["2026-12-03T12:15:00Z", "2026-12-03T12:20:00Z"] {
        machine.set(now);
        machine.tick(&found);
    }
    assert_eq!(
        machine.ledger.len(),
        6,
        "the same session is not tried again"
    );

    machine.harness.stop(&first, LIMIT).expect("the stop");
    machine.harness.remove(&first, LIMIT).expect("the removal");
    machine.coordinator();
    machine.set("2026-12-03T12:20:10Z");
    machine.tick(&found);
    assert_eq!(machine.texts(), [found[0].text.clone()]);
    assert_eq!(machine.effects()[6..], sent_and_done(REPORT)[..]);
}

#[test]
fn a_settled_notice_is_never_claimed_again_and_a_refused_line_writes_nothing() {
    let settled = vec![
        format!(
            r#"{{"ts":"2026-12-03T12:00:05Z","task":"T7","event":"effect-claimed","effect":"session-send","target":"coordinator","key":"{REPORT}"}}"#
        ),
        format!(
            r#"{{"ts":"2026-12-03T12:00:05Z","task":"T7","event":"effect-settled","effect":"session-send","target":"coordinator","key":"{REPORT}","outcome":"done"}}"#
        ),
    ];
    let mut machine = Coordinated::resuming("2026-12-03T12:01:00Z", settled);
    machine.coordinator();
    assert_eq!(machine.tick(&[notice(REPORT)]), Vec::<String>::new());
    assert!(machine.texts().is_empty());
    assert_eq!(machine.ledger.len(), 2);
}

#[test]
fn a_ledger_that_refuses_the_claim_sends_nothing() {
    let mut machine = Coordinated::new("2026-12-03T12:00:05Z");
    machine.coordinator();
    let listings = machine.harness.list(true, LIMIT).expect("the list");
    let lines = machine.notices.tick(
        machine.clock.now(),
        &listings,
        &machine.harness,
        vec![notice(REPORT)],
        Effects::new(),
        &mut |_line| Err(Error::from(PlatformReason::HomeUnset)),
    );
    assert!(machine.texts().is_empty(), "no send without its claim");
    assert_eq!(lines.len(), 1, "{lines:?}");
}

#[test]
fn the_session_list_is_read_only_while_a_notice_or_a_claim_is_pending() {
    let effects_of = |machine: &Coordinated| {
        replay::replay(joined(&machine.ledger).as_bytes())
            .expect("the ledger replays")
            .effects
    };
    let mut machine = Coordinated::new("2026-12-03T12:00:05Z");
    let found = [notice(REPORT)];
    assert!(!machine.notices.pending(&[], &effects_of(&machine)));
    assert!(machine.notices.pending(&found, &effects_of(&machine)));
    machine.coordinator();
    machine.tick(&found);
    assert!(
        !machine.notices.pending(&found, &effects_of(&machine)),
        "a notice settled done is not pending"
    );

    let claimed = effects::claim(
        &mut Effects::default(),
        "T7",
        &notice::key(REPORT),
        "2026-12-03T12:00:05Z",
    )
    .expect("the claim");
    let resuming = Coordinated::resuming("2026-12-03T12:00:10Z", vec![text(&claimed)]);
    assert!(
        resuming.notices.pending(&[], &effects_of(&resuming)),
        "a claim left standing is pending until it is settled"
    );
}

fn finish_the_run(machine: &Machine, scheduler: &mut Scheduler, release: &Path) -> Vec<String> {
    fs::write(release, "").expect("the release");
    let deadline = Instant::now() + Duration::from_secs(10);
    let mut lines = Vec::new();
    while scheduler.beating().is_some() {
        assert!(Instant::now() < deadline, "the run never ended: {lines:?}");
        thread::sleep(Duration::from_millis(20));
        lines.extend(machine.tick(scheduler).lines);
    }
    lines
}

fn a_run_under_way(machine: &Machine) -> (Scheduler, PathBuf, u32) {
    machine.enable();
    machine.last_run("2026-12-03T12:00:00Z");
    let release = machine.blocking_program();
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);
    machine.set("2026-12-03T12:05:00Z");
    machine.tick(&mut scheduler);
    let run = scheduler.beating().expect("a run under way");
    (scheduler, release, run)
}

#[test]
fn a_run_that_outlives_its_teamd_is_the_next_ones_run_and_no_second_one_starts() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    let (first, release, run) = a_run_under_way(&machine);
    drop(first);

    machine.set("2026-12-03T12:11:00Z");
    let mut next = machine.scheduler();
    assert_eq!(
        machine.start(&mut next),
        vec![format!(
            "heartbeat: the run started at 2026-12-03T12:05:00Z, pid {run}, is still going"
        )]
    );
    assert_eq!(next.beating(), Some(run));
    machine.set("2026-12-03T12:15:00Z");
    assert_eq!(
        machine.tick(&mut next).lines,
        vec![
            "heartbeat: the mark at 2026-12-03T12:15:00Z was skipped: the run started at 2026-12-03T12:05:00Z is still going"
        ]
    );
    assert_eq!(machine.spawned().len(), 1);

    assert_eq!(
        finish_the_run(&machine, &mut next, &release),
        vec![
            "heartbeat: the run started at 2026-12-03T12:05:00Z ended at 2026-12-03T12:15:00Z, and it is not this teamd's child, so its exit is not known"
        ]
    );
    assert_eq!(
        next.status(),
        ScheduleStatus {
            last_run: Some("2026-12-03T12:05:00Z".to_owned()),
            last_exit: None,
        }
    );
    machine.set("2026-12-03T12:20:00Z");
    machine.tick(&mut next);
    assert_eq!(machine.spawned().len(), 2);
}

#[test]
fn a_disabled_heartbeat_still_knows_the_run_that_outlived_its_teamd() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    let (first, release, run) = a_run_under_way(&machine);
    drop(first);
    fs::remove_file(machine.state().join("heartbeat-enabled")).expect("the flag");

    let mut next = machine.scheduler();
    machine.start(&mut next);
    assert_eq!(next.beating(), Some(run));
    finish_the_run(&machine, &mut next, &release);
    assert_eq!(machine.spawned().len(), 1);
}

#[test]
fn a_run_that_died_with_its_teamd_does_not_hold_the_next_heartbeat_back() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    let (mut first, release, run) = a_run_under_way(&machine);
    let noted = fs::read(machine.state().join("heartbeat-run.json")).expect("the run is noted");
    finish_the_run(&machine, &mut first, &release);
    assert!(
        !machine.state().join("heartbeat-run.json").exists(),
        "an ended run stays noted"
    );
    fs::write(machine.state().join("heartbeat-run.json"), noted).expect("the run noted again");
    drop(first);

    fs::remove_file(release).expect("the release");
    machine.set("2026-12-03T12:11:00Z");
    let mut next = machine.scheduler();
    let lines = machine.start(&mut next);
    assert_eq!(machine.spawned().len(), 2, "{lines:?}");
    assert_ne!(next.beating(), Some(run));
}

#[test]
fn another_process_given_the_noted_pid_is_not_taken_for_the_run() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    machine.enable();
    machine.platform.script_exit(&machine.program(), 0);
    let noted = json!({
        "pid": std::process::id(),
        "process_started": "a process that has gone",
        "start": "2026-12-03T12:00:00Z",
    });
    fs::write(
        machine.state().join("heartbeat-run.json"),
        noted.to_string(),
    )
    .expect("the noted run");

    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);
    assert_eq!(machine.spawned().len(), 1);
    assert!(!machine.state().join("heartbeat-run.json").exists());
}

#[test]
fn one_failed_look_at_a_run_taken_over_does_not_drop_it() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    let (first, release, run) = a_run_under_way(&machine);
    drop(first);
    let mut next = machine.scheduler();
    machine.start(&mut next);

    machine.platform.fail_next_process_start();
    let lines = machine.tick(&mut next).lines;
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert!(
        lines[0].starts_with(
            "heartbeat: the run started at 2026-12-03T12:05:00Z could not be looked for: "
        ),
        "{lines:?}"
    );
    assert_eq!(next.beating(), Some(run));
    assert!(machine.state().join("heartbeat-run.json").exists());

    machine.tick(&mut next);
    machine.set("2026-12-03T12:15:00Z");
    machine.platform.fail_next_process_start();
    machine.tick(&mut next);
    assert_eq!(next.beating(), Some(run), "a read between them ends a row");

    finish_the_run(&machine, &mut next, &release);
    assert_eq!(machine.spawned().len(), 1);
}

#[test]
fn reads_that_go_on_failing_stop_holding_the_marks_back() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    let (first, release, _) = a_run_under_way(&machine);
    drop(first);

    machine.set("2026-12-03T12:06:00Z");
    machine.platform.fail_process_starts();
    let mut next = machine.scheduler();
    machine.start(&mut next);
    for early in ["2026-12-03T12:10:00Z", "2026-12-03T12:10:59Z"] {
        machine.set(early);
        machine.tick(&mut next);
        assert_eq!(machine.spawned().len(), 1, "{early}");
    }
    assert!(machine.state().join("heartbeat-run.json").exists());

    machine.set("2026-12-03T12:11:00Z");
    assert_eq!(
        machine.tick(&mut next).lines,
        vec![
            "heartbeat: the run started at 2026-12-03T12:05:00Z could not be looked for since 2026-12-03T12:06:00Z, so it is taken as ended"
        ]
    );
    assert!(!machine.state().join("heartbeat-run.json").exists());
    assert_eq!(machine.spawned().len(), 1);

    machine.set("2026-12-03T12:15:00Z");
    machine.tick(&mut next);
    assert_eq!(machine.spawned().len(), 2);
    fs::write(release, "").expect("the release");
}

#[test]
fn a_noted_run_not_readable_at_the_start_holds_the_next_one_back_and_is_no_caller_until_seen() {
    let machine = Machine::new("2026-12-03T12:04:00Z");
    let (first, release, run) = a_run_under_way(&machine);
    drop(first);

    machine.set("2026-12-03T12:11:00Z");
    machine.platform.fail_next_process_start();
    let mut next = machine.scheduler();
    let lines = machine.start(&mut next);
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_eq!(machine.spawned().len(), 1, "{lines:?}");
    assert_eq!(next.beating(), None);

    machine.tick(&mut next);
    assert_eq!(next.beating(), Some(run));
    finish_the_run(&machine, &mut next, &release);
    assert_eq!(machine.spawned().len(), 1);
}
