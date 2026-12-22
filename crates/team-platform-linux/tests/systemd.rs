#![cfg(target_os = "linux")]
#![allow(
    clippy::expect_used,
    clippy::indexing_slicing,
    reason = "a failed expectation is the test's report"
)]

use std::env;
use std::ffi::OsString;
use std::fs;
use std::io::ErrorKind;
use std::os::linux::net::SocketAddrExt;
use std::os::unix::net::{SocketAddr, UnixDatagram};
use std::path::{Path, PathBuf};
use std::process::{self, Command};
use std::thread;
use std::time::{Duration, UNIX_EPOCH};

use team_model::error::{Class, PlatformReason, Reason};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{
    Environment, FileIdentity, Notice, Platform, STOP_LIMIT, ServiceSpec, ServiceStatus,
};
use team_platform_linux::systemd::{
    environment, parse_reloaded_and_enabled, parse_status, reloaded_and_enabled, status, unit_file,
};
use team_platform_linux::{LinuxPlatform, running_program};

fn spec() -> ServiceSpec {
    ServiceSpec {
        name: "teamd".to_owned(),
        description: "agent-team's daemon, 100% up\nalways".to_owned(),
        program: PathBuf::from("/home/someone/.local/bin/teamd"),
        args: vec![
            "run".to_owned(),
            "--home=/srv/team".to_owned(),
            "/srv/team home".to_owned(),
            "$HOME".to_owned(),
            String::new(),
            "say \"hi\"\\now".to_owned(),
            ";".to_owned(),
        ],
        environment: vec![
            ("TEAM_HOME".to_owned(), "/srv/team".to_owned()),
            ("NOTE".to_owned(), "say \"hi\" 50%\tthen\nstop".to_owned()),
        ],
        working_directory: Some(PathBuf::from("/srv/team home")),
        watchdog: None,
        stop_limit: None,
    }
}

#[test]
fn the_unit_file_says_exactly_what_the_spec_gives() {
    let expected = concat!(
        "[Unit]\n",
        "Description=agent-team's daemon, 100%% up always\n",
        "\n",
        "[Service]\n",
        "Type=exec\n",
        "ExecStart=/home/someone/.local/bin/teamd run --home=/srv/team \"/srv/team home\" ",
        "\"$$HOME\" \"\" \"say \\\"hi\\\"\\\\now\" \\;\n",
        "WorkingDirectory=/srv/team home\n",
        "Environment=\"TEAM_HOME=/srv/team\"\n",
        "Environment=\"NOTE=say \\\"hi\\\" 50%%\\tthen\\nstop\"\n",
        "Restart=always\n",
        "RestartSec=2\n",
        "KillMode=process\n",
        "\n",
        "[Install]\n",
        "WantedBy=default.target\n",
    );
    assert_eq!(unit_file(&spec()).expect("the unit file"), expected);
}

#[test]
fn a_unit_with_a_watchdog_notifies_and_is_restarted_without_notices() {
    let watched = ServiceSpec {
        watchdog: Some(Duration::from_secs(900)),
        ..spec()
    };
    let expected = concat!(
        "[Unit]\n",
        "Description=agent-team's daemon, 100%% up always\n",
        "\n",
        "[Service]\n",
        "Type=notify\n",
        "NotifyAccess=main\n",
        "ExecStart=/home/someone/.local/bin/teamd run --home=/srv/team \"/srv/team home\" ",
        "\"$$HOME\" \"\" \"say \\\"hi\\\"\\\\now\" \\;\n",
        "WorkingDirectory=/srv/team home\n",
        "Environment=\"TEAM_HOME=/srv/team\"\n",
        "Environment=\"NOTE=say \\\"hi\\\" 50%%\\tthen\\nstop\"\n",
        "WatchdogSec=900\n",
        "WatchdogSignal=SIGTERM\n",
        "TimeoutAbortSec=30\n",
        "Restart=always\n",
        "RestartSec=2\n",
        "KillMode=process\n",
        "\n",
        "[Install]\n",
        "WantedBy=default.target\n",
    );
    assert_eq!(unit_file(&watched).expect("the unit file"), expected);
}

#[test]
fn a_unit_with_a_stop_limit_gives_systemd_its_whole_seconds_rounded_up_and_keeps_the_abort() {
    let watched = ServiceSpec {
        watchdog: Some(Duration::from_secs(900)),
        stop_limit: Some(STOP_LIMIT),
        ..spec()
    };
    let text = unit_file(&watched).expect("the unit file");
    assert!(
        text.contains("\nWatchdogSec=900\nWatchdogSignal=SIGTERM\nTimeoutAbortSec=30\nTimeoutStopSec=330\nRestart=always\n"),
        "{text}"
    );
    let rounded = ServiceSpec {
        stop_limit: Some(Duration::from_millis(1200)),
        ..spec()
    };
    let text = unit_file(&rounded).expect("the unit file");
    assert!(text.contains("\nTimeoutStopSec=2\n"), "{text}");
    assert!(!text.contains("TimeoutAbortSec"), "{text}");
    assert!(
        !unit_file(&spec())
            .expect("the unit file")
            .contains("TimeoutStopSec"),
    );
}

#[test]
fn a_unit_gives_its_watchdog_in_whole_seconds_rounded_up_and_at_least_one() {
    for (watchdog, line) in [
        (Duration::from_millis(1200), "\nWatchdogSec=2\n"),
        (Duration::from_secs(2), "\nWatchdogSec=2\n"),
        (Duration::from_millis(1), "\nWatchdogSec=1\n"),
        (Duration::ZERO, "\nWatchdogSec=1\n"),
    ] {
        let watched = ServiceSpec {
            watchdog: Some(watchdog),
            ..spec()
        };
        let text = unit_file(&watched).expect("the unit file");
        assert!(text.contains(line), "{watchdog:?}: {text}");
    }
}

#[test]
fn a_unit_files_environment_reads_back_as_the_spec_gave_it() {
    let tricky = ServiceSpec {
        environment: vec![
            ("TEAM_HOME".to_owned(), "/srv/team".to_owned()),
            (
                "NOTE".to_owned(),
                "say \"hi\" 50%\tthen\nstop \\ $x".to_owned(),
            ),
            ("CONTROL".to_owned(), "a\u{1}b\u{85}c".to_owned()),
            ("EMPTY".to_owned(), String::new()),
            ("EQUALS".to_owned(), "a=b".to_owned()),
        ],
        ..spec()
    };
    let text = unit_file(&tricky).expect("the unit file");
    assert_eq!(environment(&text), tricky.environment);
    assert_eq!(
        environment("[Service]\nEnvironment=unquoted\nEnvironment=\"bad%x\"\n"),
        Vec::new()
    );
}

#[test]
fn a_unit_without_a_directory_or_variables_has_no_such_line() {
    let bare = ServiceSpec {
        args: Vec::new(),
        environment: Vec::new(),
        working_directory: None,
        ..spec()
    };
    let text = unit_file(&bare).expect("the unit file");
    assert!(text.contains("ExecStart=/home/someone/.local/bin/teamd\n"));
    assert!(!text.contains("WorkingDirectory="));
    assert!(!text.contains("Environment="));
}

#[test]
fn a_unit_refuses_what_it_cannot_say() {
    let relative = ServiceSpec {
        program: PathBuf::from("teamd"),
        ..spec()
    };
    let control = ServiceSpec {
        working_directory: Some(PathBuf::from("/srv/team\nExecStartPre=/bin/false")),
        ..spec()
    };
    for (unwritable, path) in [
        (relative, PathBuf::from("teamd")),
        (control, PathBuf::from("/srv/team\nExecStartPre=/bin/false")),
    ] {
        let refused = unit_file(&unwritable).expect_err("an unwritable path");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(
            refused.reason,
            Reason::from(PlatformReason::UnitPathUnwritable(path))
        );
    }
    for name in ["1TEAM", "TEAM HOME", "TEAM=HOME", ""] {
        let variable = ServiceSpec {
            environment: vec![(name.to_owned(), "x".to_owned())],
            ..spec()
        };
        let refused = unit_file(&variable).expect_err("a bad variable name");
        assert_eq!(refused.class, Class::Refused);
        assert_eq!(
            refused.reason,
            Reason::from(PlatformReason::InvalidVariableName(name.to_owned()))
        );
    }
    let named = ServiceSpec {
        name: "../teamd".to_owned(),
        ..spec()
    };
    assert_eq!(
        unit_file(&named).expect_err("a bad name").reason,
        Reason::from(PlatformReason::InvalidServiceName("../teamd".to_owned()))
    );
}

#[test]
fn a_status_is_read_from_systemctl_show() {
    let running = "MainPID=4321\nLoadState=loaded\nActiveState=active\nExecMainStartTimestamp=@1764681234\nActiveEnterTimestamp=@1764681299\n";
    assert_eq!(
        parse_status(running),
        ServiceStatus {
            installed: true,
            active: true,
            stopping: false,
            main_pid: Some(4321),
            since: Some(UNIX_EPOCH + Duration::from_secs(1_764_681_234)),
            watchdog: None,
            program: None,
        }
    );
    let stopped =
        "MainPID=0\nLoadState=loaded\nActiveState=inactive\nExecMainStartTimestamp=@1764681234\n";
    assert_eq!(
        parse_status(stopped),
        ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    let starting = "MainPID=4321\nLoadState=loaded\nActiveState=activating\nExecMainStartTimestamp=@1764681234\n";
    assert_eq!(
        parse_status(starting),
        ServiceStatus {
            installed: true,
            main_pid: Some(4321),
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    let stopping = "MainPID=4321\nLoadState=loaded\nActiveState=deactivating\nExecMainStartTimestamp=@1764681234\n";
    assert_eq!(
        parse_status(stopping),
        ServiceStatus {
            installed: true,
            stopping: true,
            main_pid: Some(4321),
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    let missing = "MainPID=0\nLoadState=not-found\nActiveState=inactive\nExecMainStartTimestamp=\n";
    assert_eq!(parse_status(missing), ServiceStatus::NOT_INSTALLED);
}

#[test]
fn a_units_watchdog_is_read_whether_or_not_it_is_active() {
    for (shown, watchdog) in [
        ("WatchdogUSec=15min\n", Some(Duration::from_secs(900))),
        ("WatchdogUSec=1min 30s\n", Some(Duration::from_secs(90))),
        (
            "WatchdogUSec=1w 1d 1h 1min 1s 1ms 1us\n",
            Some(Duration::new(694_861, 1_001_000)),
        ),
        ("WatchdogUSec=0\n", None),
        ("WatchdogUSec=\n", None),
        ("", None),
        ("WatchdogUSec=infinity\n", None),
        ("WatchdogUSec=15 min\n", None),
        ("WatchdogUSec=1.5min\n", None),
        ("WatchdogUSec=15min later\n", None),
        (&format!("WatchdogUSec={}w\n", u64::MAX), None),
    ] {
        for active in ["active", "inactive"] {
            let text = format!("LoadState=loaded\nActiveState={active}\n{shown}");
            assert_eq!(parse_status(&text).watchdog, watchdog, "{text}");
        }
    }
    assert_eq!(
        parse_status("LoadState=not-found\nWatchdogUSec=15min\n"),
        ServiceStatus::NOT_INSTALLED
    );
}

#[test]
fn a_services_status_asks_systemd_for_its_watchdog() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = FakePlatform::new(root.path()).expect("the fake platform");
    platform.script_exit(&PathBuf::from("systemctl"), 0);
    status(&platform, Path::new("systemctl"), "teamd.service").expect("systemctl answers");
    let asked: Vec<Vec<String>> = platform
        .operations()
        .into_iter()
        .filter_map(|operation| {
            if let Operation::Spawn { spec } = operation {
                Some(
                    spec.args
                        .iter()
                        .map(|arg| arg.to_string_lossy().into_owned())
                        .collect(),
                )
            } else {
                None
            }
        })
        .collect();
    assert_eq!(
        asked,
        [[
            "--user",
            "show",
            "teamd.service",
            "-p",
            "LoadState,ActiveState,MainPID,ExecMainStartTimestamp,WatchdogUSec",
            "--timestamp=unix",
        ]]
    );
}

#[test]
fn a_unit_is_taken_as_written_only_when_systemd_needs_no_reload_and_calls_it_enabled() {
    assert!(parse_reloaded_and_enabled(
        "NeedDaemonReload=no\nUnitFileState=enabled\n"
    ));
    assert!(parse_reloaded_and_enabled(
        "UnitFileState=enabled\nNeedDaemonReload=no\n"
    ));
    for shown in [
        "NeedDaemonReload=yes\nUnitFileState=enabled\n",
        "NeedDaemonReload=no\nUnitFileState=disabled\n",
        "NeedDaemonReload=no\nUnitFileState=enabled-runtime\n",
        "NeedDaemonReload=no\nUnitFileState=linked\n",
        "NeedDaemonReload=no\nUnitFileState=\n",
        "NeedDaemonReload=no\n",
        "UnitFileState=enabled\n",
        "",
    ] {
        assert!(!parse_reloaded_and_enabled(shown), "{shown:?}");
    }
}

#[test]
fn whether_a_unit_is_reloaded_and_enabled_is_asked_of_systemctl_show() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = FakePlatform::new(root.path()).expect("the fake platform");
    platform.script_exit(&PathBuf::from("systemctl"), 0);
    assert!(
        !reloaded_and_enabled(&platform, Path::new("systemctl"), "teamd.service")
            .expect("systemctl answers")
    );
    let asked: Vec<Vec<String>> = platform
        .operations()
        .into_iter()
        .filter_map(|operation| {
            if let Operation::Spawn { spec } = operation {
                Some(
                    spec.args
                        .iter()
                        .map(|arg| arg.to_string_lossy().into_owned())
                        .collect(),
                )
            } else {
                None
            }
        })
        .collect();
    assert_eq!(
        asked,
        [[
            "--user",
            "show",
            "teamd.service",
            "-p",
            "NeedDaemonReload,UnitFileState",
        ]]
    );
}

const NOTICES: [(Notice, &str); 3] = [
    (Notice::Ready, "READY=1"),
    (Notice::Alive, "WATCHDOG=1"),
    (Notice::Stopping, "STOPPING=1"),
];

fn notified(socket: impl Into<OsString>) -> LinuxPlatform {
    LinuxPlatform::new(Environment::inside(&env::temp_dir())).with_notify_socket(socket)
}

fn received(manager: &UnixDatagram) -> String {
    manager
        .set_read_timeout(Some(Duration::from_secs(10)))
        .expect("a read timeout");
    let mut datagram = [0; 64];
    let length = manager.recv(&mut datagram).expect("a datagram");
    String::from_utf8_lossy(&datagram[..length]).into_owned()
}

fn assert_each_notice_arrives(manager: &UnixDatagram, platform: &LinuxPlatform) {
    for (notice, datagram) in NOTICES {
        platform.service_notify(notice).expect("the notice is sent");
        assert_eq!(received(manager), datagram);
    }
    manager
        .set_nonblocking(true)
        .expect("a socket that answers");
    let more = manager.recv(&mut [0; 64]).map_err(|error| error.kind());
    assert_eq!(more, Err(ErrorKind::WouldBlock));
}

#[test]
fn each_notice_is_one_datagram_to_a_socket_at_a_path() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let socket = root.path().join("notify");
    let manager = UnixDatagram::bind(&socket).expect("the manager's socket");
    assert_each_notice_arrives(&manager, &notified(&socket));
}

#[test]
fn each_notice_is_one_datagram_to_an_abstract_socket() {
    let nanos = UNIX_EPOCH.elapsed().expect("a clock").as_nanos();
    let name = format!("team-platform-linux-notify-{}-{nanos}", process::id());
    let address = SocketAddr::from_abstract_name(&name).expect("an abstract name");
    let manager = UnixDatagram::bind_addr(&address).expect("the manager's socket");
    assert_each_notice_arrives(&manager, &notified(format!("@{name}")));
}

#[test]
fn a_notice_with_no_notify_socket_does_nothing() {
    let platform = LinuxPlatform::new(Environment::inside(&env::temp_dir()));
    for (notice, _) in NOTICES {
        platform.service_notify(notice).expect("nobody to tell");
    }
}

#[test]
fn a_notice_that_cannot_be_sent_is_unavailable() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let unheard = root.path().join("nobody").into_os_string();
    for socket in [unheard, OsString::from("vsock:2:1234")] {
        let error = notified(&socket)
            .service_notify(Notice::Alive)
            .expect_err("no service manager there");
        assert_eq!(error.class, Class::Unavailable, "{socket:?}");
        assert!(
            matches!(
                error.reason,
                Reason::Platform(PlatformReason::ServiceNotifyFailed { .. })
            ),
            "{error}"
        );
        assert!(
            error
                .to_string()
                .starts_with("could not notify the service manager: "),
            "{error}"
        );
    }
}

#[test]
fn the_process_names_its_notify_socket_and_an_empty_name_is_none() {
    const CHILD: &str = "TEAM_PLATFORM_LINUX_NOTIFY_CHILD";
    if env::var_os(CHILD).is_some() {
        LinuxPlatform::from_process()
            .expect("the process's platform")
            .service_notify(Notice::Ready)
            .expect("the notice is sent or there is nobody to tell");
        return;
    }
    let root = tempfile::tempdir().expect("a temporary directory");
    let socket = root.path().join("notify");
    let manager = UnixDatagram::bind(&socket).expect("the manager's socket");
    for named in [socket.into_os_string(), OsString::new()] {
        let status = Command::new(env::current_exe().expect("this test binary"))
            .args([
                "--exact",
                "the_process_names_its_notify_socket_and_an_empty_name_is_none",
            ])
            .env(CHILD, "1")
            .env("HOME", root.path())
            .env("NOTIFY_SOCKET", &named)
            .status()
            .expect("the child test runs");
        assert!(status.success(), "{named:?}");
    }
    assert_eq!(received(&manager), "READY=1");
}

#[test]
fn a_service_survives_a_logout_when_its_user_lingers() {
    let user = Command::new("id").arg("-un").output().expect("id runs");
    let user = String::from_utf8(user.stdout).expect("a UTF-8 user name");
    let lingers = PathBuf::from("/var/lib/systemd/linger")
        .join(user.trim())
        .exists();
    let platform = LinuxPlatform::new(Environment::inside(&std::env::temp_dir()));
    assert_eq!(platform.capabilities().service_survives_logout, lingers);
    assert!(platform.capabilities().service_watchdog);
}

#[test]
fn a_service_command_goes_on_after_the_wait_for_it_is_cut() {
    let platform = LinuxPlatform::new(Environment::inside(&std::env::temp_dir()));
    assert!(platform.capabilities().service_command_goes_on);
}

struct Sleeper(process::Child);

impl Drop for Sleeper {
    fn drop(&mut self) {
        let _ignored = self.0.kill();
        let _ignored = self.0.wait();
    }
}

fn sleeper_running(copy: &std::path::Path) -> Sleeper {
    fs::copy("/bin/sleep", copy).expect("a copy of sleep");
    for _ in 0..500 {
        match Command::new(copy).arg("300").spawn() {
            Err(error) if error.kind() == ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            spawned => return executed(Sleeper(spawned.expect("a running copy"))),
        }
    }
    executed(Sleeper(
        Command::new(copy)
            .arg("300")
            .spawn()
            .expect("a running copy"),
    ))
}

fn executed(sleeper: Sleeper) -> Sleeper {
    let comm = format!("/proc/{}/comm", sleeper.0.id());
    let started = std::time::Instant::now();
    while fs::read_to_string(&comm).unwrap_or_default() != "sleep\n" {
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "the copy of sleep never ran"
        );
        thread::sleep(Duration::from_millis(1));
    }
    sleeper
}

#[test]
fn a_running_programs_identity_is_the_file_it_executes() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let copy = root.path().join("sleep");
    let sleeper = sleeper_running(&copy);
    let identity = FileIdentity::of(&copy).expect("the copy's identity");
    assert_eq!(running_program(sleeper.0.id()), Some(identity));
}

#[test]
fn a_running_programs_identity_survives_its_files_replacement() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let copy = root.path().join("sleep");
    let sleeper = sleeper_running(&copy);
    let old = FileIdentity::of(&copy).expect("the copy's identity");
    fs::remove_file(&copy).expect("a removal");
    fs::write(&copy, "another file").expect("a new file at the path");
    let now = FileIdentity::of(&copy).expect("the path's identity");
    assert_ne!(old, now, "a new file is at the path");
    assert_eq!(running_program(sleeper.0.id()), Some(old));
}

#[test]
fn a_pid_that_cannot_exist_and_a_missing_path_have_no_identity() {
    assert_eq!(running_program(u32::MAX), None);
    let root = tempfile::tempdir().expect("a temporary directory");
    assert_eq!(FileIdentity::of(&root.path().join("missing")), None);
}
