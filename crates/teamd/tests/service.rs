#![cfg(test)]
#![cfg(target_os = "linux")]

use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, SystemTime};

use serde_json::{Value, json};
use team_model::error::Class;
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{Capabilities, Environment, Platform, ServiceSpec};
use teamd::service::{self, Ensured, NAME, UnitPath};

static ROOTS: AtomicUsize = AtomicUsize::new(0);

struct Machine {
    root: PathBuf,
    platform: FakePlatform,
}

impl Drop for Machine {
    fn drop(&mut self) {
        let _ignored = fs::remove_dir_all(&self.root);
    }
}

impl Machine {
    fn new() -> Machine {
        let number = ROOTS.fetch_add(1, Ordering::SeqCst);
        let root = Path::new(env!("CARGO_TARGET_TMPDIR"))
            .join(format!("teamd-service-{}-{number}", std::process::id()));
        let _ignored = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("records")).expect("the team home");
        fs::create_dir_all(root.join("code/target/release")).expect("the code");
        File::create(root.join("code/target/release/teamd")).expect("the binary");
        let platform = FakePlatform::with_environment(
            &root,
            Environment {
                team_home: Some(root.join("records").into_os_string()),
                ..Environment::inside(&root)
            },
        )
        .expect("the fake platform");
        Machine { root, platform }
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

    fn built_at(&self, at: SystemTime) {
        File::options()
            .write(true)
            .open(self.binary())
            .and_then(|binary| binary.set_modified(at))
            .expect("the binary's time");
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
    let code = service::code_dir();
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
        service::start(platform).expect("started"),
        "agent-team-teamd started"
    );
    assert!(machine.active());
    let first = machine.pid();
    assert_eq!(
        service::restart(platform).expect("restarted"),
        "agent-team-teamd restarted"
    );
    assert_ne!(machine.pid(), first);
    assert_eq!(
        service::stop(platform).expect("stopped"),
        "agent-team-teamd stopped"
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
fn start_stop_and_restart_refuse_a_unit_not_installed() {
    let machine = Machine::new();
    for (verb, result) in [
        ("start", service::start(&machine.platform)),
        ("stop", service::stop(&machine.platform)),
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
        ensured.line(),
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
    assert_eq!(ensured.line(), "teamd's unit rewritten and teamd restarted");
    assert_eq!(machine.platform.services()[NAME].spec, machine.spec());
    assert_ne!(machine.pid(), first);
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
    let report = service::status(&machine.platform, &machine.spec()).expect("status");
    assert!(report.unit_current && report.current, "{report:?}");
    assert_eq!(machine.ensure(), Ensured::Current);
    assert_eq!(
        machine.platform.services()[NAME].spec,
        installed,
        "ensure keeps the installing shell's PATH"
    );
    let mut moved = machine.spec();
    moved.program = machine.root.join("elsewhere/target/release/teamd");
    let report = service::status(&machine.platform, &moved).expect("status");
    assert!(!report.unit_current, "{report:?}");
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
    assert_eq!(ensured.line(), "teamd's unit rewritten and teamd started");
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
    assert_eq!(ensured.line(), "teamd started");
    assert!(machine.active());
}

#[test]
fn ensure_restarts_a_service_whose_process_started_before_the_binary_was_built() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let first = machine.pid();
    machine.built_at(SystemTime::now() + hours(1));
    let ensured = machine.ensure();
    assert_eq!(ensured, Ensured::Restarted);
    assert_eq!(
        ensured.line(),
        "teamd restarted: its binary is newer than its process"
    );
    assert_ne!(machine.pid(), first);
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
    assert_eq!(ensured.line(), "teamd is running and current");
    assert_eq!(machine.pid(), first);
    assert_eq!(machine.lifecycle(), ["install", "start"]);
}

#[test]
fn ensure_counts_a_binary_built_in_the_processs_own_second_as_current() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    let since = machine.platform.services()[NAME]
        .status
        .since
        .expect("its start");
    let second = since
        .duration_since(SystemTime::UNIX_EPOCH)
        .expect("after the epoch")
        .as_secs();
    machine.built_at(
        SystemTime::UNIX_EPOCH + Duration::from_secs(second) + Duration::from_millis(999),
    );
    assert_eq!(machine.ensure(), Ensured::Current);
}

#[test]
fn ensure_counts_a_missing_binary_as_not_newer() {
    let machine = Machine::new();
    machine
        .platform
        .service_install(&machine.spec())
        .expect("installed");
    machine.platform.service_start(NAME).expect("started");
    fs::remove_file(machine.binary()).expect("removed");
    assert_eq!(machine.ensure(), Ensured::Current);
}

#[test]
fn status_says_installed_active_and_current_in_json() {
    let machine = Machine::new();
    let spec = machine.spec();
    let json_of = || {
        serde_json::to_value(service::status(&machine.platform, &spec).expect("status"))
            .expect("json")
    };
    assert_eq!(
        json_of(),
        json!({"installed": false, "active": false, "main_pid": null, "since": null,
               "unit_current": false, "binary_current": null, "current": false,
               "watchdog_seconds": null})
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
    machine.built_at(SystemTime::now() + hours(1));
    let stale = json_of();
    assert_eq!(
        (&stale["binary_current"], &stale["current"]),
        (&json!(false), &json!(false))
    );
    service::stop(&machine.platform).expect("stopped");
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
        service::status(&machine.platform, &spec)
            .expect("status")
            .lines()
            .join("\n")
    };
    assert_eq!(
        text(),
        "installed: no (teamd service ensure installs it)\nactive: no\ncurrent: no"
    );
    machine.built_at(SystemTime::now() - hours(1));
    machine.ensure();
    let pid = machine.pid().expect("a pid");
    let running = text();
    let lines: Vec<&str> = running.lines().collect();
    assert_eq!(lines[0], "installed: yes");
    assert!(
        lines[1].starts_with(&format!("active: yes, pid {pid} since 20")),
        "{running}"
    );
    assert_eq!(lines[2], "current: yes");
    machine.built_at(SystemTime::now() + hours(1));
    assert_eq!(
        text().lines().nth(2),
        Some(
            "current: no, its binary is newer than its process (teamd service ensure restarts it)"
        )
    );
    let mut old = spec.clone();
    old.args = vec!["serve".to_owned(), "--idle-exit".to_owned(), "9".to_owned()];
    machine.platform.service_install(&old).expect("rewritten");
    assert_eq!(
        text().lines().nth(2),
        Some("current: no, its unit is not this checkout's (teamd service ensure rewrites it)")
    );
}

#[test]
fn status_gives_the_installed_units_watchdog_in_json_and_text() {
    let machine = Machine::new();
    let spec = machine.spec();
    let watchdog = || {
        let report = service::status(&machine.platform, &spec).expect("status");
        let json = serde_json::to_value(&report).expect("json");
        (
            json["watchdog_seconds"].clone(),
            report.lines().get(3).cloned(),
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
            "watchdog: 900 s, systemd restarts a teamd that misses it"
        )
    );
    installed_with(Some(Duration::from_secs(60)));
    assert_eq!(
        watchdog(),
        says(
            json!(60),
            "watchdog: 60 s, systemd restarts a teamd that misses it"
        )
    );
    installed_with(None);
    assert_eq!(
        watchdog(),
        says(
            json!(0),
            "watchdog: none (teamd service ensure rewrites the unit)"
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
            "watchdog: teamd's own stall guard, 900 s (the service manager keeps none)"
        )
    );
}
