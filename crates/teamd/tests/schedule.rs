#![cfg(test)]
#![cfg(target_os = "linux")]

use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::json;
use team_api::wire::ScheduleStatus;
use team_clock::{Clock, FakeClock, Timestamp};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{Environment, Platform, ProcessSpec, Stdio};
use teamd::schedule::{Scheduler, Ticked};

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
fn the_scheduler_never_writes_the_ledger_or_any_file() {
    let machine = Machine::new("2026-12-03T12:03:20Z");
    machine.enable();
    machine.platform.script_exit(&machine.program(), 0);
    let mut scheduler = machine.scheduler();
    machine.start(&mut scheduler);
    machine.set("2026-12-03T12:05:00Z");
    machine.tick(&mut scheduler);
    let writes: Vec<Operation> = machine
        .platform
        .operations()
        .into_iter()
        .filter(|operation| {
            matches!(
                operation,
                Operation::AppendLine { .. } | Operation::ReplaceAtomically { .. }
            )
        })
        .collect();
    assert_eq!(writes, Vec::new());
    assert!(!machine.root.join("records/ledger.jsonl").exists());
    assert_eq!(machine.spawned().len(), 2);
    assert!(
        machine
            .platform
            .team_home()
            .is_ok_and(|home| home == machine.root.join("records"))
    );
}
