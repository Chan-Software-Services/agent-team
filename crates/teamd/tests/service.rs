#![cfg(test)]

mod answers;
mod common;

use std::fs::{self, File};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::paths::code_dir;
use team_api::wire::socket_path;
use team_model::error::{Class, Error};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{Capabilities, Environment, Platform, STOP_LIMIT, ServiceSpec};
use teamd::service::{self, DOOR_NAME, Ensured, NAME, Unit, UnitPath};
use tempfile::TempDir;

const AT_ONCE: Duration = Duration::ZERO;
const LATE: Duration = Duration::from_millis(400);
const SOON: Duration = Duration::from_secs(20);
const ANOTHER_PID: u32 = 17;
const DRAIN: Duration = Duration::from_secs(20);

struct Machine {
    root: PathBuf,
    platform: FakePlatform,
    _dir: TempDir,
}

impl Machine {
    fn new() -> Machine {
        let dir = common::home();
        let root = dir.path().to_path_buf();
        fs::create_dir_all(root.join("records")).expect("the team home");
        fs::create_dir_all(root.join("code/target/release")).expect("the code");
        File::create(root.join("code/target/release/teamd")).expect("the binary");
        File::create(root.join("code/target/release/door-discord")).expect("the door's binary");
        let platform = FakePlatform::with_environment(
            &root,
            Environment {
                team_home: Some(root.join("records").into_os_string()),
                ..Environment::inside(&root)
            },
        )
        .expect("the fake platform");
        Machine {
            root,
            platform,
            _dir: dir,
        }
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn while_answering<T>(
        &self,
        after: Duration,
        pid: impl Fn() -> Option<u32> + Sync,
        body: impl FnOnce() -> T,
    ) -> T {
        answers::while_answering(
            &self.platform.runtime_dir(),
            &self.records(),
            after,
            || answers::hello(&self.records(), pid().unwrap_or(ANOTHER_PID)),
            body,
        )
    }

    fn while_serving<T>(&self, after: Duration, body: impl FnOnce() -> T) -> T {
        self.while_answering(after, || self.pid(), body)
    }

    fn installed_and_started(&self) {
        self.platform
            .service_install(&self.spec())
            .expect("installed");
        self.platform.service_start(NAME).expect("started");
    }

    fn log(&self) -> PathBuf {
        self.platform.state_dir().join("teamd")
    }

    fn code(&self) -> PathBuf {
        self.root.join("code")
    }

    fn binary(&self) -> PathBuf {
        self.code().join("target/release/teamd")
    }

    fn spec(&self) -> ServiceSpec {
        service::spec(
            &self.platform.team_home().expect("the team home"),
            &self.code(),
            "/usr/local/bin:/usr/bin",
        )
        .expect("the spec")
    }

    fn door_binary(&self) -> PathBuf {
        self.code().join("target/release/door-discord")
    }

    fn door_spec(&self) -> ServiceSpec {
        service::door_spec(
            &self.platform.team_home().expect("the team home"),
            &self.platform.runtime_dir(),
            &self.code(),
        )
        .expect("the door's spec")
    }

    fn built_at(&self, at: SystemTime) {
        File::options()
            .write(true)
            .open(self.binary())
            .and_then(|binary| binary.set_modified(at))
            .expect("the binary's time");
    }

    fn replace_binary_modified(&self, at: SystemTime) {
        let fresh = self.code().join("target/release/teamd.new");
        File::create(&fresh).expect("the new binary");
        File::options()
            .write(true)
            .open(&fresh)
            .and_then(|binary| binary.set_modified(at))
            .expect("the new binary's time");
        fs::rename(&fresh, self.binary()).expect("the binary replaced");
    }

    fn installed(&self) -> bool {
        self.platform.services().contains_key(NAME)
    }

    fn active(&self) -> bool {
        self.platform
            .services()
            .get(NAME)
            .is_some_and(|service| service.status.active)
    }

    fn pid(&self) -> Option<u32> {
        self.platform
            .services()
            .get(NAME)
            .and_then(|service| service.status.main_pid)
    }

    fn lifecycle(&self) -> Vec<String> {
        self.platform
            .operations()
            .into_iter()
            .filter_map(|operation| {
                [
                    (
                        matches!(operation, Operation::ServiceInstall { .. }),
                        "install",
                    ),
                    (
                        matches!(operation, Operation::ServiceUninstall { .. }),
                        "uninstall",
                    ),
                    (matches!(operation, Operation::ServiceStart { .. }), "start"),
                    (matches!(operation, Operation::ServiceStop { .. }), "stop"),
                    (
                        matches!(operation, Operation::ServiceRestart { .. }),
                        "restart",
                    ),
                ]
                .into_iter()
                .find_map(|(hit, verb)| hit.then(|| verb.to_owned()))
            })
            .collect()
    }

    fn ensure(&self) -> Ensured {
        service::ensure(&self.platform, &self.spec(), UnitPath::Kept).expect("ensured")
    }

    fn door_pid(&self) -> Option<u32> {
        self.platform
            .services()
            .get(DOOR_NAME)
            .and_then(|service| service.status.main_pid)
    }

    fn report(&self) -> service::Report {
        service::status(&self.platform, &self.spec(), &self.door_spec()).expect("status")
    }
}

fn hours(count: u64) -> Duration {
    Duration::from_secs(count * 3600)
}

#[test]
fn the_unit_runs_the_checkouts_release_binary_with_the_team_home_and_the_path() {
    let machine = Machine::new();
    let spec = machine.spec();
    assert_eq!(spec.name, "agent-team-teamd");
    assert_eq!(spec.program, machine.binary());
    assert_eq!(spec.args, vec!["serve".to_owned()]);
    assert_eq!(
        spec.environment,
        vec![
            (
                "TEAM_HOME".to_owned(),
                machine.root.join("records").display().to_string()
            ),
            ("PATH".to_owned(), "/usr/local/bin:/usr/bin".to_owned()),
        ]
    );
    assert_eq!(spec.working_directory, None);
    assert_eq!(spec.watchdog, Some(Duration::from_secs(900)));
    assert_eq!(spec.stop_limit, Some(Duration::from_secs(330)));
}

#[test]
fn a_team_home_that_is_not_text_is_refused() {
    use std::os::unix::ffi::OsStrExt;
    let machine = Machine::new();
    let odd = Path::new(std::ffi::OsStr::from_bytes(b"/home/\xff"));
    let error = service::spec(odd, &machine.code(), "/usr/bin").expect_err("refused");
    assert_eq!(error.class, Class::Refused);
}

#[test]
fn the_code_checkout_is_the_one_teamd_was_built_from() {
    let code = code_dir();
    assert!(code.join("bin/team-timers").is_file(), "{code:?}");
    assert!(code.join("crates/teamd/Cargo.toml").is_file(), "{code:?}");
}

#[test]
fn install_start_stop_restart_and_uninstall_run_the_platforms_lifecycle_and_say_so() {
    let machine = Machine::new();
    let spec = machine.spec();
    let platform = &machine.platform;
    assert_eq!(
        service::install(platform, &spec).expect("installed"),
        format!(
            "agent-team-teamd is installed: it runs {} serve",
            machine.binary().display()
        )
    );
    assert!(machine.installed() && !machine.active());
    assert_eq!(
        machine
            .while_serving(AT_ONCE, || service::start(platform))
            .expect("started"),
        "agent-team-teamd started"
    );
    assert!(machine.active());
    let first = machine.pid();
    assert_eq!(
        machine
            .while_serving(AT_ONCE, || service::restart(platform))
            .expect("restarted"),
        "agent-team-teamd restarted"
    );
    assert_ne!(machine.pid(), first);
    assert_eq!(
        service::stop(platform, STOP_LIMIT).expect("stopped"),
        "agent-team-teamd stopped: its status reads it inactive"
    );
    assert!(!machine.active());
    assert_eq!(
        service::uninstall(platform).expect("uninstalled"),
        "agent-team-teamd uninstalled"
    );
    assert!(!machine.installed());
    assert_eq!(
        service::uninstall(platform).expect("nothing to do"),
        "agent-team-teamd is not installed; nothing to uninstall"
    );
    assert_eq!(
        machine.lifecycle(),
        ["install", "start", "restart", "stop", "uninstall"]
    );
}

#[test]
fn start_and_restart_refuse_a_unit_not_installed() {
    let machine = Machine::new();
    for (verb, result) in [
        ("start", service::start(&machine.platform)),
        ("restart", service::restart(&machine.platform)),
    ] {
        let error = result.expect_err(verb);
        assert_eq!(
            (error.class, error.to_string()),
            (
                Class::Refused,
                "no service named agent-team-teamd is installed".to_owned()
            ),
            "{verb}"
        );
    }
}

#[test]
fn ensure_installs_and_starts_a_missing_unit() {
    let machine = Machine::new();
    let ensured = machine.ensure();
    assert_eq!(ensured, Ensured::Installed);
    assert_eq!(
        ensured.line(Unit::Teamd),
        "teamd installed and started as agent-team-teamd"
    );
    assert!(machine.active());
    assert_eq!(machine.lifecycle(), ["install", "start"]);
    assert_eq!(
        machine.platform.services()[NAME].spec,
        machine.spec(),
        "the unit is the spec's"
    );
}

#[test]
fn ensure_rewrites_a_unit_that_differs_and_restarts_a_running_service() {
    let machine = Machine::new();
    let mut old = machine.spec();
    old.environment[0].1 = "/srv/another-home".to_owned();
    machine.platform.service_install(&old).expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let first = machine.pid();
    let ensured = machine.ensure();
    assert_eq!(ensured, Ensured::Rewritten { restarted: true });
    assert_eq!(
        ensured.line(Unit::Teamd),
        "teamd's unit rewritten and teamd restarted"
    );
    assert_eq!(machine.platform.services()[NAME].spec, machine.spec());
    assert_ne!(machine.pid(), first);
}

#[test]
fn ensure_restarts_a_service_whose_new_unit_was_installed_and_never_restarted() {
    let machine = Machine::new();
    machine.built_at(SystemTime::now() - hours(1));
    let mut old = machine.spec();
    old.environment[0].1 = "/srv/another-home".to_owned();
    machine.platform.service_install(&old).expect("installed");
    machine.platform.service_start(NAME).expect("started");
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed again");
    let first = machine.pid();
    let report = machine.report();
    assert!(!report.teamd.unit_current, "{report:?}");
    assert_eq!(machine.ensure(), Ensured::Rewritten { restarted: true });
    assert_ne!(machine.pid(), first);
    assert_eq!(machine.ensure(), Ensured::Current);
}

#[test]
fn ensure_gives_an_installed_unit_with_no_watchdog_one_and_restarts_the_service() {
    let machine = Machine::new();
    machine.built_at(SystemTime::now() - hours(1));
    let mut old = machine.spec();
    old.watchdog = None;
    machine.platform.service_install(&old).expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let first = machine.pid();
    assert_eq!(machine.ensure(), Ensured::Rewritten { restarted: true });
    assert_eq!(machine.platform.services()[NAME].spec, machine.spec());
    assert_ne!(machine.pid(), first);
}

#[test]
fn ensure_gives_an_installed_unit_with_no_stop_limit_one_and_restarts_the_service() {
    let machine = Machine::new();
    machine.built_at(SystemTime::now() - hours(1));
    let mut old = machine.spec();
    old.stop_limit = None;
    machine.platform.service_install(&old).expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let first = machine.pid();
    assert!(!machine.report().teamd.unit_current);
    assert_eq!(machine.ensure(), Ensured::Rewritten { restarted: true });
    assert_eq!(machine.platform.services()[NAME].spec, machine.spec());
    assert_ne!(machine.pid(), first);
    assert_eq!(machine.ensure(), Ensured::Current);
}

#[test]
fn ensure_and_status_judge_the_unit_by_the_path_it_was_installed_with() {
    let machine = Machine::new();
    machine.built_at(SystemTime::now() - hours(1));
    let mut installed = machine.spec();
    installed.environment[1].1 = "/opt/installing-shell/bin:/usr/bin".to_owned();
    machine
        .platform
        .service_install(&installed)
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let report =
        service::status(&machine.platform, &machine.spec(), &machine.door_spec()).expect("status");
    assert!(
        report.teamd.unit_current && report.teamd.current,
        "{report:?}"
    );
    assert_eq!(machine.ensure(), Ensured::Current);
    assert_eq!(
        machine.platform.services()[NAME].spec,
        installed,
        "ensure keeps the installing shell's PATH"
    );
    let mut moved = machine.spec();
    moved.program = machine.root.join("elsewhere/target/release/teamd");
    fs::create_dir_all(machine.root.join("elsewhere/target/release")).expect("the other code");
    File::create(&moved.program).expect("the other binary");
    let report = service::status(&machine.platform, &moved, &machine.door_spec()).expect("status");
    assert!(!report.teamd.unit_current, "{report:?}");
    assert_eq!(
        service::ensure(&machine.platform, &moved, UnitPath::Kept).expect("ensured"),
        Ensured::Rewritten { restarted: true }
    );
    let mut wanted = moved.clone();
    wanted.environment[1].1 = "/opt/installing-shell/bin:/usr/bin".to_owned();
    assert_eq!(
        machine.platform.services()[NAME].spec,
        wanted,
        "a rewrite keeps the installed PATH too"
    );
    assert_eq!(
        service::ensure(&machine.platform, &machine.spec(), UnitPath::Given).expect("ensured"),
        Ensured::Rewritten { restarted: true },
        "ensure --path writes this shell's PATH and restarts teamd under it"
    );
    assert_eq!(machine.platform.services()[NAME].spec, machine.spec());
    assert_eq!(
        service::ensure(&machine.platform, &machine.spec(), UnitPath::Given).expect("ensured"),
        Ensured::Current
    );
    machine
        .platform
        .service_install(&installed)
        .expect("installed");
    service::install(&machine.platform, &machine.spec()).expect("installed");
    assert_eq!(
        machine.platform.services()[NAME].spec,
        machine.spec(),
        "install writes this shell's PATH"
    );
}

#[test]
fn ensure_rewrites_a_unit_that_differs_and_starts_a_stopped_service() {
    let machine = Machine::new();
    let mut old = machine.spec();
    old.args = vec!["serve".to_owned(), "--idle-exit".to_owned(), "9".to_owned()];
    machine.platform.service_install(&old).expect("installed");
    let ensured = machine.ensure();
    assert_eq!(ensured, Ensured::Rewritten { restarted: false });
    assert_eq!(
        ensured.line(Unit::Teamd),
        "teamd's unit rewritten and teamd started"
    );
    assert!(machine.active());
}

#[test]
fn ensure_starts_a_current_unit_that_is_stopped() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    let ensured = machine.ensure();
    assert_eq!(ensured, Ensured::Started);
    assert_eq!(ensured.line(Unit::Teamd), "teamd started");
    assert!(machine.active());
}

#[test]
fn ensure_restarts_a_service_whose_binary_was_replaced_after_its_start_though_the_file_is_older() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let first = machine.pid();
    let started = machine.platform.services()[NAME]
        .status
        .since
        .expect("its start");
    machine.replace_binary_modified(started - hours(1));
    let ensured = machine.ensure();
    assert_eq!(ensured, Ensured::Restarted);
    assert_eq!(
        ensured.line(Unit::Teamd),
        "teamd restarted: its process did not run the unit's binary as it is now"
    );
    assert_ne!(machine.pid(), first);
    assert_eq!(machine.ensure(), Ensured::Current);
}

#[test]
fn ensure_restarts_a_service_with_no_program_identity() {
    let machine = Machine::new();
    fs::remove_file(machine.binary()).expect("removed");
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    assert_eq!(
        machine
            .platform
            .service_status(NAME)
            .expect("status")
            .program,
        None
    );
    File::create(machine.binary()).expect("the binary is back");
    assert_eq!(machine.ensure(), Ensured::Restarted);
    assert_eq!(machine.lifecycle(), ["install", "start", "restart"]);
}

#[test]
fn ensure_leaves_a_running_current_service_alone() {
    let machine = Machine::new();
    machine.built_at(SystemTime::now() - hours(1));
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let first = machine.pid();
    let ensured = machine.ensure();
    assert_eq!(ensured, Ensured::Current);
    assert_eq!(ensured.line(Unit::Teamd), "teamd is running and current");
    assert_eq!(machine.pid(), first);
    assert_eq!(machine.lifecycle(), ["install", "start"]);
}

#[test]
fn ensure_counts_a_binary_touched_after_the_start_as_current_while_it_is_the_same_file() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    machine.built_at(SystemTime::now() + hours(1));
    assert_eq!(machine.ensure(), Ensured::Current);
}

#[test]
fn ensure_leaves_a_service_running_whose_unit_binary_is_missing_and_names_the_build() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let first = machine.pid();
    fs::remove_file(machine.binary()).expect("removed");
    let refusal = service::ensure(&machine.platform, &machine.spec(), UnitPath::Kept)
        .expect_err("a unit with no binary");
    assert_eq!(refusal.to_string(), unbuilt(&machine, "teamd"));
    assert_eq!(refusal.class, Class::Refused);
    assert_eq!(machine.pid(), first);
    assert_eq!(machine.lifecycle(), ["install", "start"]);
}

fn unbuilt(machine: &Machine, binary: &str) -> String {
    format!(
        "target/release/{binary} is not built; run cargo build --release --locked --bin {binary} in {}",
        machine.code().display()
    )
}

#[test]
fn ensure_installs_nothing_for_a_binary_that_is_not_built() {
    let machine = Machine::new();
    fs::remove_file(machine.door_binary()).expect("removed");
    let refusal = service::ensure(&machine.platform, &machine.door_spec(), UnitPath::Kept)
        .expect_err("a unit with no binary");
    assert_eq!(refusal.to_string(), unbuilt(&machine, "door-discord"));
    assert!(machine.lifecycle().is_empty(), "{:?}", machine.lifecycle());
}

#[test]
fn ensure_stops_an_installed_service_that_is_not_active_and_has_no_binary() {
    let machine = Machine::new();
    let mut moved = machine.door_spec();
    moved.environment.clear();
    machine.platform.service_install(&moved).expect("installed");
    fs::remove_file(machine.door_binary()).expect("removed");
    let refusal = service::ensure(&machine.platform, &machine.door_spec(), UnitPath::Kept)
        .expect_err("a unit with no binary");
    assert_eq!(refusal.to_string(), unbuilt(&machine, "door-discord"));
    assert_eq!(
        machine.lifecycle(),
        ["install", "stop"],
        "a stop ends the service manager's restarts, and the unit is not rewritten or started"
    );
}

#[test]
fn ensure_all_ensures_teamd_though_the_doors_binary_is_not_built() {
    let machine = Machine::new();
    fs::remove_file(machine.door_binary()).expect("removed");
    let (teamd, door) = machine.while_serving(AT_ONCE, || {
        service::ensure_all(
            &machine.platform,
            &machine.spec(),
            &machine.door_spec(),
            UnitPath::Kept,
        )
    });
    assert_eq!(teamd.expect("teamd ensured"), Ensured::Installed);
    assert_eq!(
        door.expect_err("no binary").to_string(),
        unbuilt(&machine, "door-discord")
    );
    assert_eq!(machine.lifecycle(), ["install", "start"]);
}

#[test]
fn ensure_all_ensures_the_door_though_teamds_binary_is_not_built() {
    let machine = Machine::new();
    fs::remove_file(machine.binary()).expect("removed");
    let (teamd, door) = service::ensure_all(
        &machine.platform,
        &machine.spec(),
        &machine.door_spec(),
        UnitPath::Kept,
    );
    assert_eq!(
        teamd.expect_err("no binary").to_string(),
        unbuilt(&machine, "teamd")
    );
    assert_eq!(door.expect("the door ensured"), Ensured::Installed);
    assert!(machine.door_pid().is_some());
    assert!(!machine.installed());
}

#[test]
fn ensure_all_gives_both_errors_when_neither_binary_is_built() {
    let machine = Machine::new();
    fs::remove_file(machine.binary()).expect("removed");
    fs::remove_file(machine.door_binary()).expect("removed");
    let (teamd, door) = service::ensure_all(
        &machine.platform,
        &machine.spec(),
        &machine.door_spec(),
        UnitPath::Kept,
    );
    assert_eq!(
        teamd.expect_err("no teamd").to_string(),
        unbuilt(&machine, "teamd")
    );
    assert_eq!(
        door.expect_err("no door").to_string(),
        unbuilt(&machine, "door-discord")
    );
}

#[test]
fn status_says_installed_active_and_current_in_json() {
    let machine = Machine::new();
    let spec = machine.spec();
    let json_of = || {
        serde_json::to_value(
            service::status(&machine.platform, &spec, &machine.door_spec()).expect("status"),
        )
        .expect("json")
    };
    assert_eq!(
        json_of(),
        json!({"installed": false, "active": false, "main_pid": null, "since": null,
               "unit_current": false, "binary_current": null, "binary_missing": null,
               "current": false,
               "watchdog_seconds": null,
               "door_discord": {"installed": false, "active": false, "main_pid": null,
                                "since": null, "unit_current": false,
                                "binary_current": null, "binary_missing": null,
                                "current": false}})
    );
    machine.built_at(SystemTime::now() - hours(1));
    machine.ensure();
    let running: Value = json_of();
    assert_eq!(running["installed"], true);
    assert_eq!(running["active"], true);
    assert_eq!(running["main_pid"], json!(machine.pid()));
    let since = running["since"].as_str().expect("a time");
    assert!(
        since.len() == 20 && since.ends_with('Z') && since.contains('T'),
        "{since}"
    );
    assert_eq!(
        (
            &running["unit_current"],
            &running["binary_current"],
            &running["current"]
        ),
        (&json!(true), &json!(true), &json!(true))
    );
    machine.replace_binary_modified(SystemTime::now() - hours(1));
    let stale = json_of();
    assert_eq!(
        (&stale["binary_current"], &stale["current"]),
        (&json!(false), &json!(false))
    );
    fs::remove_file(machine.binary()).expect("removed");
    let missing = json_of();
    assert_eq!(
        (
            &missing["binary_current"],
            &missing["binary_missing"],
            &missing["current"]
        ),
        (
            &json!(null),
            &json!(unbuilt(&machine, "teamd")),
            &json!(false)
        )
    );
    File::create(machine.binary()).expect("the binary is back");
    service::stop(&machine.platform, STOP_LIMIT).expect("stopped");
    let stopped = json_of();
    assert_eq!(
        (
            &stopped["active"],
            &stopped["binary_current"],
            &stopped["current"]
        ),
        (&json!(false), &json!(null), &json!(true))
    );
}

#[test]
fn status_text_has_a_line_for_each_and_names_the_fix() {
    let machine = Machine::new();
    let spec = machine.spec();
    let text = || {
        service::status(&machine.platform, &spec, &machine.door_spec())
            .expect("status")
            .lines()
            .join("\n")
    };
    assert_eq!(
        text(),
        "teamd installed: no (teamd service ensure installs it)\nteamd active: no\nteamd current: no\n\
         door-discord installed: no (teamd service ensure installs it)\ndoor-discord active: no\ndoor-discord current: no"
    );
    machine.built_at(SystemTime::now() - hours(1));
    machine.ensure();
    let pid = machine.pid().expect("a pid");
    let running = text();
    let lines: Vec<&str> = running.lines().collect();
    assert_eq!(lines[0], "teamd installed: yes");
    assert!(
        lines[1].starts_with(&format!("teamd active: yes, pid {pid} since 20")),
        "{running}"
    );
    assert_eq!(lines[2], "teamd current: yes");
    machine.replace_binary_modified(SystemTime::now() - hours(1));
    assert_eq!(
        text().lines().nth(2),
        Some(
            "teamd current: no, its process does not run the unit's binary as it is now (teamd service ensure restarts it)"
        )
    );
    let mut old = spec.clone();
    old.args = vec!["serve".to_owned(), "--idle-exit".to_owned(), "9".to_owned()];
    machine.platform.service_install(&old).expect("rewritten");
    assert_eq!(
        text().lines().nth(2),
        Some(
            "teamd current: no, its unit is not this checkout's, is newer than its process, is not the one systemd loaded or enabled, or, on macOS, is not the one launchd loaded (teamd service ensure rewrites it)"
        )
    );
}

#[test]
fn status_gives_the_installed_units_watchdog_in_json_and_text() {
    let machine = Machine::new();
    let spec = machine.spec();
    let watchdog = || {
        let report =
            service::status(&machine.platform, &spec, &machine.door_spec()).expect("status");
        let json = serde_json::to_value(&report).expect("json");
        (
            json["watchdog_seconds"].clone(),
            report
                .lines()
                .into_iter()
                .find(|line| line.starts_with("teamd watchdog: ")),
        )
    };
    let installed_with = |limit: Option<Duration>| {
        let mut unit = spec.clone();
        unit.watchdog = limit;
        machine.platform.service_install(&unit).expect("installed");
    };
    let says = |seconds: Value, line: &str| (seconds, Some(line.to_owned()));
    assert_eq!(watchdog(), (json!(null), None), "not installed");
    machine.ensure();
    assert_eq!(
        watchdog(),
        says(
            json!(900),
            "teamd watchdog: 900 s, systemd restarts a teamd that misses it"
        )
    );
    installed_with(Some(Duration::from_secs(60)));
    assert_eq!(
        watchdog(),
        says(
            json!(60),
            "teamd watchdog: 60 s, systemd restarts a teamd that misses it"
        )
    );
    installed_with(None);
    assert_eq!(
        watchdog(),
        says(
            json!(0),
            "teamd watchdog: none (teamd service ensure rewrites the unit)"
        )
    );
    machine.platform.set_capabilities(Capabilities {
        service_watchdog: false,
        ..Capabilities::ALL
    });
    assert_eq!(
        watchdog(),
        says(
            json!(null),
            "teamd watchdog: teamd's own stall guard, 900 s (the service manager keeps none)"
        )
    );
}

#[test]
fn stop_answers_that_its_status_reads_the_service_inactive() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    assert_eq!(
        service::stop(&machine.platform, STOP_LIMIT).expect("stopped"),
        "agent-team-teamd stopped: its status reads it inactive"
    );
    assert!(machine.installed() && !machine.active());
    assert_eq!(machine.lifecycle(), ["install", "start", "stop"]);
}

#[test]
fn stop_refuses_a_service_that_is_still_active_naming_its_pid() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let pid = machine.pid().expect("a pid");
    machine.platform.keep_running_on_stop();
    let error = service::stop(&machine.platform, STOP_LIMIT).expect_err("still active");
    assert_eq!(
        (error.class, error.reason.id(), error.exit_code()),
        (Class::Unavailable, "service_still_active", 75)
    );
    assert_eq!(
        error.to_string(),
        format!("agent-team-teamd is still active after its stop (pid {pid})")
    );
    assert!(machine.active());
}

#[test]
fn stop_with_no_installed_service_says_so_and_records_no_stop() {
    let machine = Machine::new();
    assert_eq!(
        service::stop(&machine.platform, STOP_LIMIT).expect("nothing to stop"),
        "agent-team-teamd is not installed; nothing to stop"
    );
    assert!(machine.lifecycle().is_empty());
}

fn ensure_door(machine: &Machine) -> Ensured {
    service::ensure(&machine.platform, &machine.door_spec(), UnitPath::Kept).expect("ensured")
}

#[test]
fn the_doors_unit_runs_door_discord_serve_with_the_team_home_and_teamds_runtime_directory() {
    let machine = Machine::new();
    let spec = machine.door_spec();
    assert_eq!(spec.name, "agent-team-door-discord");
    assert_eq!(spec.program, machine.door_binary());
    assert_eq!(spec.args, vec!["serve".to_owned()]);
    assert_eq!(
        spec.environment,
        vec![
            (
                "TEAM_HOME".to_owned(),
                machine.root.join("records").display().to_string()
            ),
            (
                "TEAM_RUNTIME_DIR".to_owned(),
                machine.root.join("run/agent-team").display().to_string()
            ),
        ],
        "the runtime directory is the platform's, whole, with its agent-team"
    );
    assert_eq!(spec.working_directory, None);
    assert_eq!(
        spec.watchdog, None,
        "door-discord tells the service manager nothing, so a watchdog would kill it"
    );
    assert_eq!(spec.stop_limit, None);
    assert_eq!(
        (Unit::Teamd.name(), Unit::DoorDiscord.name()),
        (NAME, DOOR_NAME)
    );
}

#[test]
fn ensure_installs_starts_and_keeps_the_doors_unit_current_saying_each_in_its_own_words() {
    let machine = Machine::new();
    let installed = ensure_door(&machine);
    assert_eq!(installed, Ensured::Installed);
    assert_eq!(
        installed.line(Unit::DoorDiscord),
        "door-discord installed and started as agent-team-door-discord"
    );
    assert_eq!(
        machine.platform.services()[DOOR_NAME].spec,
        machine.door_spec()
    );
    let first = machine.door_pid().expect("a pid");
    assert_eq!(
        ensure_door(&machine).line(Unit::DoorDiscord),
        "door-discord is running and current"
    );
    assert_eq!(machine.door_pid(), Some(first));
    let started = machine.platform.services()[DOOR_NAME]
        .status
        .since
        .expect("its start");
    let fresh = machine.code().join("target/release/door-discord.new");
    File::create(&fresh).expect("the new binary");
    File::options()
        .write(true)
        .open(&fresh)
        .and_then(|binary| binary.set_modified(started - hours(1)))
        .expect("the new binary's time");
    fs::rename(&fresh, machine.door_binary()).expect("the binary replaced");
    let restarted = ensure_door(&machine);
    assert_eq!(restarted, Ensured::Restarted);
    assert_eq!(
        restarted.line(Unit::DoorDiscord),
        "door-discord restarted: its process did not run the unit's binary as it is now"
    );
    assert_ne!(machine.door_pid(), Some(first));
    machine
        .platform
        .service_stop(DOOR_NAME)
        .expect("the door stopped");
    assert_eq!(
        ensure_door(&machine).line(Unit::DoorDiscord),
        "door-discord started"
    );
    let mut old = machine.door_spec();
    old.args = vec!["serve".to_owned(), "--idle-exit".to_owned(), "9".to_owned()];
    machine.platform.service_install(&old).expect("rewritten");
    assert_eq!(
        ensure_door(&machine).line(Unit::DoorDiscord),
        "door-discord's unit rewritten and door-discord restarted"
    );
    assert_eq!(
        machine.platform.services()[DOOR_NAME].spec,
        machine.door_spec()
    );
    assert!(
        !machine.installed(),
        "the door's ensure leaves teamd's unit alone"
    );
}

#[test]
fn ensure_rewrites_a_doors_unit_with_the_team_home_alone_and_restarts_the_door() {
    let machine = Machine::new();
    let mut old = machine.door_spec();
    old.environment.retain(|(name, _)| name == "TEAM_HOME");
    machine.platform.service_install(&old).expect("installed");
    machine
        .platform
        .service_start(DOOR_NAME)
        .expect("the door started");
    let first = machine.door_pid().expect("a pid");
    assert_eq!(
        ensure_door(&machine).line(Unit::DoorDiscord),
        "door-discord's unit rewritten and door-discord restarted"
    );
    assert_eq!(
        machine.platform.services()[DOOR_NAME].spec,
        machine.door_spec()
    );
    assert_ne!(machine.door_pid(), Some(first));
    assert_eq!(
        ensure_door(&machine).line(Unit::DoorDiscord),
        "door-discord is running and current"
    );
}

#[test]
fn status_names_both_units_in_json_and_text_and_judges_the_door_by_its_own_binary() {
    let machine = Machine::new();
    machine.built_at(SystemTime::now() - hours(1));
    machine.ensure();
    let report = machine.report();
    let json = serde_json::to_value(&report).expect("json");
    assert_eq!(
        (&json["installed"], &json["door_discord"]["installed"]),
        (&json!(true), &json!(false))
    );
    assert_eq!(
        report.lines()[4..],
        [
            "door-discord installed: no (teamd service ensure installs it)",
            "door-discord active: no",
            "door-discord current: no"
        ]
    );
    ensure_door(&machine);
    let pid = machine.door_pid().expect("a pid");
    let json = serde_json::to_value(machine.report()).expect("json");
    let door = &json["door_discord"];
    assert_eq!(
        (
            &door["installed"],
            &door["active"],
            &door["main_pid"],
            &door["unit_current"],
            &door["binary_current"],
            &door["current"]
        ),
        (
            &json!(true),
            &json!(true),
            &json!(pid),
            &json!(true),
            &json!(true),
            &json!(true)
        )
    );
    assert_eq!(door.get("watchdog_seconds"), None, "{door}");
    let lines = machine.report().lines();
    assert_eq!(lines[4], "door-discord installed: yes");
    assert!(
        lines[5].starts_with(&format!("door-discord active: yes, pid {pid} since 20")),
        "{lines:?}"
    );
    assert_eq!(lines[6], "door-discord current: yes");
    assert_eq!(lines.len(), 7, "{lines:?}");
    let fresh = machine.code().join("target/release/door-discord.new");
    File::create(&fresh).expect("the new binary");
    fs::rename(&fresh, machine.door_binary()).expect("the binary replaced");
    let json = serde_json::to_value(machine.report()).expect("json");
    assert_eq!(
        (
            &json["binary_current"],
            &json["door_discord"]["binary_current"],
            &json["door_discord"]["current"]
        ),
        (&json!(true), &json!(false), &json!(false)),
        "a door built after its start is stale, teamd still current"
    );
    assert_eq!(
        machine.report().lines()[6],
        "door-discord current: no, its process does not run the unit's binary as it is now (teamd service ensure restarts it)"
    );
    fs::remove_file(machine.door_binary()).expect("removed");
    assert_eq!(
        machine.report().lines()[6],
        format!(
            "door-discord current: no, {}",
            unbuilt(&machine, "door-discord")
        )
    );
    machine
        .platform
        .service_uninstall(DOOR_NAME)
        .expect("uninstalled");
    assert_eq!(
        machine.report().lines()[4..],
        [
            "door-discord installed: no".to_owned(),
            "door-discord active: no".to_owned(),
            format!(
                "door-discord current: no, {}",
                unbuilt(&machine, "door-discord")
            )
        ]
    );
}

fn running_current(machine: &Machine) {
    machine.built_at(SystemTime::now() - hours(1));
    machine.installed_and_started();
}

fn ensure_all(machine: &Machine) -> (Ensured, Ensured) {
    let (teamd, door) = machine.while_serving(AT_ONCE, || {
        service::ensure_all(
            &machine.platform,
            &machine.spec(),
            &machine.door_spec(),
            UnitPath::Kept,
        )
    });
    (
        teamd.expect("teamd ensured"),
        door.expect("the door ensured"),
    )
}

fn token(machine: &Machine) -> PathBuf {
    machine.platform.state_dir().join("doors/discord.token")
}

#[test]
fn ensure_all_restarts_a_running_current_teamd_that_has_not_read_the_doors_new_token() {
    let machine = Machine::new();
    running_current(&machine);
    assert!(!token(&machine).exists());
    let (teamd, door) = ensure_all(&machine);
    assert_eq!(teamd, Ensured::TokenRead);
    assert_eq!(
        teamd.line(Unit::Teamd),
        "teamd restarted: it had not read the door's new token"
    );
    assert_eq!(door, Ensured::Installed);
    assert_eq!(
        machine.lifecycle(),
        ["install", "start", "restart", "install", "start"]
    );
    let written = fs::read_to_string(token(&machine)).expect("the token");
    assert_eq!(written.trim().len(), 64);
    let (teamd, door) = ensure_all(&machine);
    assert_eq!((teamd, door), (Ensured::Current, Ensured::Current));
    assert_eq!(
        fs::read_to_string(token(&machine)).expect("the token"),
        written
    );
}

#[test]
fn ensure_all_restarts_a_running_current_teamd_whose_token_is_newer_than_its_process() {
    let machine = Machine::new();
    running_current(&machine);
    assert_eq!(ensure_all(&machine).0, Ensured::TokenRead);
    let since = machine
        .platform
        .service_status(NAME)
        .expect("status")
        .since
        .expect("its start");
    File::options()
        .write(true)
        .open(token(&machine))
        .and_then(|file| file.set_modified(since + Duration::from_secs(1)))
        .expect("the token's time");
    let (teamd, door) = ensure_all(&machine);
    assert_eq!((teamd, door), (Ensured::TokenRead, Ensured::Current));
    assert_eq!(
        machine.lifecycle(),
        ["install", "start", "restart", "install", "start", "restart"]
    );
}

#[test]
fn ensure_all_counts_a_token_written_in_the_second_teamd_started_as_read() {
    let machine = Machine::new();
    running_current(&machine);
    ensure_all(&machine);
    let since = machine
        .platform
        .service_status(NAME)
        .expect("status")
        .since
        .expect("its start");
    let second = since
        .duration_since(SystemTime::UNIX_EPOCH)
        .expect("after the epoch")
        .as_secs();
    File::options()
        .write(true)
        .open(token(&machine))
        .and_then(|file| {
            file.set_modified(SystemTime::UNIX_EPOCH + Duration::new(second, 999_999_999))
        })
        .expect("the token's time");
    assert_eq!(ensure_all(&machine), (Ensured::Current, Ensured::Current));
}

#[test]
fn ensure_all_writes_over_a_blank_token_and_restarts_teamd_to_read_it() {
    let machine = Machine::new();
    running_current(&machine);
    fs::create_dir_all(token(&machine).parent().expect("its directory")).expect("doors");
    fs::write(token(&machine), "\n").expect("a blank token");
    let (teamd, _door) = ensure_all(&machine);
    assert_eq!(teamd, Ensured::TokenRead);
    let written = fs::read_to_string(token(&machine)).expect("the token");
    assert!(
        written.trim().len() == 64 && written.trim().bytes().all(|byte| byte.is_ascii_hexdigit()),
        "{written:?}"
    );
}

#[test]
fn ensure_all_leaves_a_teamd_it_starts_to_read_the_new_token_itself() {
    let machine = Machine::new();
    let (teamd, door) = ensure_all(&machine);
    assert_eq!((teamd, door), (Ensured::Installed, Ensured::Installed));
    assert!(token(&machine).is_file());
    assert_eq!(
        machine.lifecycle(),
        ["install", "start", "install", "start"]
    );
}

fn failure(machine: &Machine, limit: Duration) -> Error {
    service::wait_until_it_serves(&machine.platform, limit).expect_err("it does not serve")
}

fn ensure_teamd(machine: &Machine) -> Result<(), Error> {
    service::ensure_all(
        &machine.platform,
        &machine.spec(),
        &machine.door_spec(),
        UnitPath::Kept,
    )
    .0
    .map(drop)
}

fn ended(machine: &Machine) -> String {
    format!(
        "teamd ended before it served its socket; its log is in {}",
        machine.log().display()
    )
}

#[test]
fn start_restart_and_ensure_return_only_once_the_started_teamd_answers() {
    type Verb = fn(&Machine);
    let verbs: [(&str, Verb); 3] = [
        ("start", |machine| {
            machine
                .platform
                .service_install(&machine.spec())
                .expect("installed");
            service::start(&machine.platform).expect("started");
        }),
        ("restart", |machine| {
            machine.installed_and_started();
            service::restart(&machine.platform).expect("restarted");
        }),
        ("ensure", |machine| {
            let (teamd, door) = service::ensure_all(
                &machine.platform,
                &machine.spec(),
                &machine.door_spec(),
                UnitPath::Kept,
            );
            teamd.expect("teamd ensured");
            door.expect("the door ensured");
        }),
    ];
    for (verb, run) in verbs {
        let machine = Machine::new();
        machine.while_serving(LATE, || {
            let began = Instant::now();
            run(&machine);
            assert!(began.elapsed() >= LATE / 2, "{verb}");
            let client = Client::connect(&machine.platform.runtime_dir(), &machine.records())
                .expect("it answers");
            assert_eq!(Some(client.hello().pid), machine.pid(), "{verb}");
        });
    }
}

#[test]
fn a_start_the_service_manager_does_not_finish_in_time_is_waited_for_like_any_other() {
    type Verb = fn(&Machine) -> Result<(), Error>;
    let verbs: [(&str, Verb); 5] = [
        ("start", |machine| {
            machine.platform.service_install(&machine.spec())?;
            service::start(&machine.platform).map(drop)
        }),
        ("restart", |machine| {
            machine.platform.service_install(&machine.spec())?;
            service::restart(&machine.platform).map(drop)
        }),
        ("ensure, not installed", |machine| ensure_teamd(machine)),
        ("ensure, stopped", |machine| {
            machine.platform.service_install(&machine.spec())?;
            ensure_teamd(machine)
        }),
        ("ensure, another unit", |machine| {
            machine.platform.service_install(&ServiceSpec {
                args: vec!["other".to_owned()],
                ..machine.spec()
            })?;
            ensure_teamd(machine)
        }),
    ];
    for (verb, run) in verbs {
        let machine = Machine::new();
        machine.platform.time_out_starts();
        machine
            .while_serving(LATE, || run(&machine))
            .unwrap_or_else(|error| panic!("{verb}: {error}"));
    }
}

#[test]
fn a_restart_cut_before_the_service_manager_took_it_is_the_commands_own_error() {
    type Verb = fn(&Machine) -> Result<(), Error>;
    let verbs: [(&str, Verb); 2] = [
        ("restart", |machine| {
            service::restart(&machine.platform).map(drop)
        }),
        ("ensure, a new token", |machine| ensure_teamd(machine)),
    ];
    for (verb, run) in verbs {
        let machine = Machine::new();
        running_current(&machine);
        machine.platform.time_out_starts();
        machine.platform.leave_starts_undone(true);
        let before = machine.pid();
        let began = Instant::now();
        let error = machine
            .while_serving(AT_ONCE, || run(&machine))
            .expect_err(verb);
        assert_eq!(error.reason.id(), "command_timed_out", "{verb}: {error}");
        assert!(
            (Duration::from_secs(5)..SOON).contains(&began.elapsed()),
            "{verb}"
        );
        assert_eq!(machine.pid(), before, "{verb}");
    }
}

#[test]
fn a_cut_restart_is_under_way_only_where_the_service_manager_goes_on_alone() {
    let machine = Machine::new();
    machine.installed_and_started();
    machine.platform.time_out_starts();
    machine.platform.set_capabilities(Capabilities {
        service_command_goes_on: false,
        ..Capabilities::ALL
    });
    let error = machine
        .while_serving(AT_ONCE, || service::restart(&machine.platform))
        .expect_err("nothing goes on with it");
    assert_eq!(error.reason.id(), "command_timed_out", "{error}");
}

#[test]
fn a_cut_restart_is_waited_for_while_the_old_teamd_still_stops() {
    let machine = Machine::new();
    machine.installed_and_started();
    let before = machine.pid();
    machine.platform.time_out_starts();
    machine.platform.leave_starts_undone(true);
    let said = thread::scope(|scope| {
        scope.spawn(|| {
            thread::sleep(LATE);
            machine.platform.service_stop(NAME).expect("it stops");
            thread::sleep(Duration::from_secs(8));
            machine.platform.leave_starts_undone(false);
            let _cut = machine.platform.service_start(NAME);
        });
        machine.while_serving(AT_ONCE, || {
            service::restart(&machine.platform).map(|said| (said, machine.pid()))
        })
    });
    let (said, serves) = said.expect("restarted");
    assert_eq!(said, "agent-team-teamd restarted");
    assert!(serves.is_some() && serves != before, "{serves:?}");
}

fn drained_restart(run: fn(&Machine) -> Result<(), Error>) -> (Option<u32>, Option<u32>) {
    let machine = Machine::new();
    running_current(&machine);
    let before = machine.pid();
    machine.platform.drain_stops();
    let began = Instant::now();
    thread::scope(|scope| {
        scope.spawn(|| {
            thread::sleep(DRAIN);
            machine
                .platform
                .drained(NAME)
                .expect("the old teamd is gone");
        });
        machine
            .while_serving(AT_ONCE, || run(&machine))
            .expect("it waits for the drain");
    });
    assert!(began.elapsed() >= DRAIN);
    (before, machine.pid())
}

#[test]
fn a_cut_restart_waits_while_the_old_teamd_drains_and_succeeds_once_the_new_one_serves() {
    let (before, serves) = drained_restart(|machine| service::restart(&machine.platform).map(drop));
    assert!(serves.is_some() && serves != before, "{serves:?}");
}

#[test]
fn a_cut_ensure_waits_while_the_old_teamd_drains_and_succeeds_once_the_new_one_serves() {
    let (before, serves) = drained_restart(ensure_teamd);
    assert!(serves.is_some() && serves != before, "{serves:?}");
}

#[test]
fn a_cut_start_that_finds_teamd_draining_waits_for_it_and_counts_only_a_new_process() {
    let machine = Machine::new();
    machine.installed_and_started();
    let before = machine.pid();
    machine.platform.drain_stops();
    machine
        .platform
        .service_stop(NAME)
        .expect_err("the stop is cut while teamd drains");
    machine.platform.time_out_starts();
    machine.platform.leave_starts_undone(true);
    let gone = Mutex::new(None);
    let said = thread::scope(|scope| {
        scope.spawn(|| {
            thread::sleep(Duration::from_secs(3));
            machine
                .platform
                .drained(NAME)
                .expect("the old teamd is gone");
            *gone.lock().expect("the time it went") = Some(Instant::now());
            machine.platform.leave_starts_undone(false);
            let _cut = machine.platform.service_start(NAME);
        });
        machine.while_serving(AT_ONCE, || {
            service::start(&machine.platform).map(|said| (said, machine.pid(), Instant::now()))
        })
    });
    let (said, serves, ended) = said.expect("started");
    assert_eq!(said, "agent-team-teamd started");
    let gone = gone
        .into_inner()
        .expect("the time it went")
        .expect("the old teamd went");
    assert!(ended >= gone, "the start ended before the old teamd went");
    assert!(serves.is_some() && serves != before, "{serves:?}");
}

#[test]
fn a_stop_whose_teamd_drains_says_stopped_only_once_it_is_gone() {
    let machine = Machine::new();
    machine.installed_and_started();
    machine.platform.drain_stops();
    let began = Instant::now();
    let said = thread::scope(|scope| {
        scope.spawn(|| {
            thread::sleep(DRAIN);
            machine.platform.drained(NAME).expect("teamd is gone");
        });
        service::stop(&machine.platform, STOP_LIMIT)
    });
    assert_eq!(
        said.expect("stopped"),
        "agent-team-teamd stopped: its status reads it inactive"
    );
    assert!(began.elapsed() >= DRAIN);
    assert!(machine.installed() && !machine.active() && machine.pid().is_none());
}

#[test]
fn a_stop_whose_teamd_never_goes_is_still_active_at_the_limit() {
    let machine = Machine::new();
    machine.installed_and_started();
    let pid = machine.pid().expect("a pid");
    machine.platform.drain_stops();
    let limit = Duration::from_secs(1);
    let began = Instant::now();
    let error = service::stop(&machine.platform, limit).expect_err("still there");
    assert!(began.elapsed() >= limit && began.elapsed() < SOON);
    assert_eq!(
        (error.class, error.reason.id(), error.to_string()),
        (
            Class::Unavailable,
            "service_still_active",
            format!("agent-team-teamd is still active after its stop (pid {pid})")
        )
    );
}

fn never_drains(run: fn(&Machine, Duration) -> Result<(), Error>) {
    let machine = Machine::new();
    running_current(&machine);
    let pid = machine.pid().expect("a pid");
    machine.platform.drain_stops();
    let limit = Duration::from_secs(1);
    let began = Instant::now();
    let error = run(&machine, limit).expect_err("the old teamd never goes");
    assert!(began.elapsed() >= limit && began.elapsed() < SOON);
    assert_eq!(
        (error.class, error.reason.id(), error.to_string()),
        (
            Class::Unavailable,
            "service_still_active",
            format!("agent-team-teamd is still active after its stop (pid {pid})")
        )
    );
}

#[test]
fn a_restart_within_a_limit_fails_at_that_limit_when_the_old_teamd_never_drains() {
    never_drains(|machine, limit| service::restart_within(&machine.platform, limit).map(drop));
}

#[test]
fn an_ensure_within_a_limit_fails_at_that_limit_when_the_old_teamd_never_drains() {
    never_drains(|machine, limit| {
        let started = machine.platform.services()[NAME]
            .status
            .since
            .expect("its start");
        machine.replace_binary_modified(started - hours(1));
        service::ensure_within(&machine.platform, &machine.spec(), UnitPath::Kept, limit).map(drop)
    });
}

#[test]
fn a_door_start_the_service_manager_does_not_finish_in_time_is_the_doors_error() {
    let machine = Machine::new();
    machine.platform.time_out_starts();
    let (teamd, door) = machine.while_serving(AT_ONCE, || {
        service::ensure_all(
            &machine.platform,
            &machine.spec(),
            &machine.door_spec(),
            UnitPath::Kept,
        )
    });
    assert_eq!(teamd.expect("teamd ensured"), Ensured::Installed);
    assert_eq!(
        door.expect_err("the door's start").reason.id(),
        "command_timed_out"
    );
}

#[test]
fn a_teamd_already_serving_adds_one_look_and_no_wait() {
    let machine = Machine::new();
    machine.installed_and_started();
    let looks = || {
        machine
            .platform
            .operations()
            .iter()
            .filter(|operation| matches!(operation, Operation::ServiceStatus { .. }))
            .count()
    };
    let before = looks();
    machine.while_serving(AT_ONCE, || {
        while UnixStream::connect(
            socket_path(&machine.platform.runtime_dir(), &machine.records()).expect("the path"),
        )
        .is_err()
        {
            thread::yield_now();
        }
        service::wait_until_it_serves(&machine.platform, SOON).expect("it serves");
    });
    assert_eq!(looks() - before, 1);
}

#[test]
fn a_started_teamd_that_never_answers_fails_at_the_limit_with_where_its_log_is() {
    let machine = Machine::new();
    machine.installed_and_started();
    let error = failure(&machine, Duration::from_secs(1));
    assert_eq!(
        (error.class, error.reason.id(), error.to_string()),
        (
            Class::Unavailable,
            "teamd_serves_late",
            format!(
                "teamd did not serve its socket within 1 s; its log is in {}",
                machine.log().display()
            )
        )
    );
}

#[test]
fn a_wait_that_fails_says_why_the_last_look_at_the_socket_gave_no_answer() {
    let machine = Machine::new();
    machine.installed_and_started();
    let hello = || {
        let mut hello = answers::hello(&machine.records(), machine.pid().expect("a process"));
        hello.as_object_mut().expect("an object").remove("version");
        hello
    };
    let error = answers::while_answering(
        &machine.platform.runtime_dir(),
        &machine.records(),
        AT_ONCE,
        hello,
        || failure(&machine, Duration::from_secs(1)),
    )
    .to_string();
    let late = format!(
        "teamd did not serve its socket within 1 s; its log is in {}; \
         the last look at its socket: the teamd at ",
        machine.log().display()
    );
    assert!(error.starts_with(&late), "{error}");
    assert!(
        error.contains("answered what this client cannot read: ") && error.contains("version"),
        "{error}"
    );
}

#[test]
fn a_socket_that_takes_a_call_and_never_answers_is_told_at_the_limit() {
    let machine = Machine::new();
    machine.installed_and_started();
    let runtime_dir = machine.platform.runtime_dir();
    fs::create_dir_all(&runtime_dir).expect("the runtime directory");
    let _silent =
        UnixListener::bind(socket_path(&runtime_dir, &machine.records()).expect("the path"))
            .expect("the socket");
    let began = Instant::now();
    let error = failure(&machine, Duration::from_secs(2));
    assert!(began.elapsed() < Duration::from_secs(5), "{error}");
    assert_eq!(error.reason.id(), "teamd_serves_late");
    assert!(error.to_string().contains("no answer within"), "{error}");
}

#[test]
fn a_teamd_that_was_current_and_ends_is_not_called_started() {
    let machine = Machine::new();
    running_current(&machine);
    ensure_all(&machine);
    let started = machine.lifecycle();
    let error = thread::scope(|scope| {
        scope.spawn(|| {
            thread::sleep(LATE);
            machine.platform.service_stop(NAME).expect("it ends");
        });
        ensure_teamd(&machine).expect_err("it ended")
    });
    assert_eq!(error.to_string(), ended(&machine));
    assert_eq!(
        machine.lifecycle(),
        [started, vec!["stop".to_owned()]].concat()
    );
}

#[test]
fn a_teamd_the_service_does_not_run_is_not_taken_for_the_one_started() {
    let machine = Machine::new();
    machine.installed_and_started();
    let error = machine.while_answering(
        AT_ONCE,
        || Some(ANOTHER_PID),
        || failure(&machine, Duration::from_secs(1)),
    );
    assert_eq!(
        error.to_string(),
        format!(
            "teamd did not serve its socket within 1 s; its log is in {}; \
             a teamd the service does not run answers there (pid {ANOTHER_PID})",
            machine.log().display()
        )
    );
}

#[test]
fn a_teamd_that_ends_at_its_start_is_told_before_the_limit_whether_or_not_it_is_started_again() {
    type Event = fn(&FakePlatform) -> Result<(), Error>;
    let events: [(&str, Event); 2] = [
        ("gone", |platform| platform.service_stop(NAME)),
        ("started again", |platform| platform.service_restart(NAME)),
    ];
    for (what, event) in events {
        let machine = Machine::new();
        machine.installed_and_started();
        let began = Instant::now();
        let error = thread::scope(|scope| {
            scope.spawn(|| {
                thread::sleep(LATE);
                event(&machine.platform).expect(what);
            });
            failure(&machine, SOON)
        });
        assert!(began.elapsed() < SOON, "{what}");
        assert_eq!(
            (error.class, error.reason.id(), error.to_string()),
            (Class::Unavailable, "teamd_ended_at_start", ended(&machine)),
            "{what}"
        );
    }
}

#[test]
fn a_service_that_shows_no_process_is_told_before_the_limit() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    let began = Instant::now();
    assert_eq!(failure(&machine, SOON).to_string(), ended(&machine));
    assert!(began.elapsed() < SOON);
}

#[cfg(target_os = "linux")]
mod command {
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;

    use super::*;

    const SYSTEMCTL: &str = r#"#!/bin/sh
[ "$1" = probe ] && exit 0
echo "$*" >>"${0%/*}/calls"
[ "$2" != show ] || echo LoadState=loaded
"#;

    const ACTING: [&str; 6] = ["install", "uninstall", "start", "stop", "restart", "ensure"];

    struct Host {
        machine: Machine,
        installed: usize,
    }

    struct Said {
        code: Option<i32>,
        stdout: String,
        stderr: String,
    }

    impl Host {
        fn with_installed(units: &[&str]) -> Host {
            let machine = Machine::new();
            let bin = machine.root.join("bin");
            fs::create_dir_all(&bin).expect("the stub's directory");
            fs::create_dir_all(machine.root.join("unbuilt")).expect("a checkout with no build");
            let directory = machine.root.join(".config/systemd/user");
            fs::create_dir_all(&directory).expect("the units' directory");
            for unit in units {
                File::create(directory.join(format!("{unit}.service"))).expect("the unit");
            }
            let systemctl = bin.join("systemctl");
            fs::write(&systemctl, SYSTEMCTL).expect("the stub");
            fs::set_permissions(&systemctl, fs::Permissions::from_mode(0o755)).expect("it runs");
            while Command::new(&systemctl)
                .arg("probe")
                .status()
                .is_err_and(|error| error.kind() == std::io::ErrorKind::ExecutableFileBusy)
            {
                thread::sleep(Duration::from_millis(10));
            }
            Host {
                machine,
                installed: units.len(),
            }
        }

        fn service(&self, role: Option<&str>, args: &[&str]) -> Said {
            let root = &self.machine.root;
            let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
            command
                .env_clear()
                .env("HOME", root)
                .env("TEAM_HOME", self.machine.records())
                .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(root))
                .env("PATH", root.join("bin"))
                .arg("service")
                .args(args);
            if let Some(role) = role {
                command.env("AGENT_TEAM_ROLE", role);
            }
            let output = command.output().expect("teamd runs");
            Said {
                code: output.status.code(),
                stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
                stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
            }
        }

        fn acting(&self, role: Option<&str>, word: &str) -> Said {
            let unbuilt = self.machine.root.join("unbuilt").display().to_string();
            match word {
                "ensure" => self.service(role, &[word, "--code", &unbuilt]),
                _ => self.service(role, &[word]),
            }
        }

        fn calls(&self) -> String {
            fs::read_to_string(self.machine.root.join("bin/calls")).unwrap_or_default()
        }

        fn wrote_nothing(&self) -> bool {
            let units: Vec<u64> = fs::read_dir(self.machine.root.join(".config/systemd/user"))
                .expect("the units' directory")
                .map(|unit| {
                    unit.expect("a unit")
                        .metadata()
                        .expect("its metadata")
                        .len()
                })
                .collect();
            units == vec![0; self.installed] && !self.machine.root.join(".local").exists()
        }
    }

    #[test]
    fn each_acting_word_is_refused_under_a_workers_role_and_the_assistants() {
        let host = Host::with_installed(&[]);
        for (article, role) in [
            ("a", "planner"),
            ("a", "builder"),
            ("a", "reviewer"),
            ("an", "assistant"),
        ] {
            for word in ACTING {
                let said = host.acting(Some(role), word);
                assert_eq!(
                    (said.code, said.stdout.as_str(), said.stderr),
                    (
                        Some(1),
                        "",
                        format!(
                            "{article} {role} session starts no service of the team's: that is the coordinator's; send it your message\n"
                        )
                    ),
                    "{word}"
                );
            }
        }
        assert_eq!(host.calls(), "");
        assert!(host.wrote_nothing());
        for word in ACTING {
            let help = host.service(Some("builder"), &[word, "--help=full"]).stdout;
            assert!(
                help.contains("AGENT_TEAM_ROLE is set and is not coordinator"),
                "{word}: {help}"
            );
        }
    }

    #[test]
    fn each_acting_word_runs_under_the_coordinators_role_and_with_none() {
        thread::scope(|scope| {
            for role in [None, Some(""), Some("coordinator")] {
                scope.spawn(move || {
                    for word in ACTING {
                        let host = Host::with_installed(&[NAME, DOOR_NAME]);
                        let said = host.acting(role, word);
                        assert!(
                            !said.stderr.contains("starts no service"),
                            "{role:?} {word}: {}",
                            said.stderr
                        );
                        assert_ne!(host.calls(), "", "{role:?} {word}");
                    }
                });
            }
        });
    }

    #[test]
    fn status_runs_under_every_role() {
        let host = Host::with_installed(&[]);
        for role in ["builder", "assistant"] {
            let said = host.service(Some(role), &["status"]);
            assert_eq!((said.code, said.stderr.as_str()), (Some(0), ""), "{role}");
        }
    }

    #[test]
    fn ensure_no_install_refuses_and_changes_nothing_when_either_service_is_not_installed() {
        for (installed, missing) in [
            (&[NAME][..], "door-discord"),
            (&[DOOR_NAME][..], "teamd"),
            (&[][..], "teamd"),
        ] {
            let host = Host::with_installed(installed);
            let code = host.machine.code().display().to_string();
            let said = host.service(None, &["ensure", "--no-install", "--code", &code]);
            assert_eq!(
                (said.code, said.stdout.as_str(), said.stderr),
                (
                    Some(1),
                    "",
                    format!("{missing} is not installed, and an install is Daniel's to allow\n")
                )
            );
            assert!(
                host.calls()
                    .lines()
                    .all(|call| call.starts_with("--user show ")),
                "{}",
                host.calls()
            );
            assert!(host.wrote_nothing());
        }
    }

    #[test]
    fn ensure_no_install_with_both_installed_does_what_ensure_does() {
        let host = Host::with_installed(&[NAME, DOOR_NAME]);
        let unbuilt = host.machine.root.join("unbuilt").display().to_string();
        let plain = host.service(None, &["ensure", "--code", &unbuilt]);
        let kept = host.service(None, &["ensure", "--no-install", "--code", &unbuilt]);
        assert!(plain.stderr.contains("is not built"), "{}", plain.stderr);
        assert_eq!(
            (kept.code, kept.stdout, kept.stderr),
            (plain.code, plain.stdout, plain.stderr)
        );
        let help = host.service(None, &["ensure", "--help=full"]).stdout;
        assert!(help.contains("--no-install"), "{help}");
    }
}
