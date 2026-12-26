use std::fs::{self, File};
use std::io::ErrorKind;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant, UNIX_EPOCH};

use team_model::error::{Class, PlatformReason, Reason};
use team_platform::{
    Capabilities, Environment, FileIdentity, Notice, Platform, ServiceSpec, ServiceStatus,
};
use tempfile::TempDir;

use super::{LIMIT, MacPlatform, SOCKET_PATH_MAX, STOP_LIMIT, uid};

const NAME: &str = "agent-team-test";

fn stub(path: &Path, body: &str) {
    fs::write(
        path,
        format!("#!/bin/sh\n[ \"$1\" = probe ] && exit 0\n{body}"),
    )
    .expect("the stub is written");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("the stub runs");
    for _ in 0..500 {
        match Command::new(path).arg("probe").status() {
            Err(error) if error.kind() == ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            status => {
                assert!(
                    status.expect("the stub starts").success(),
                    "the stub probes"
                );
                return;
            }
        }
    }
    panic!("{} stayed open for writing", path.display());
}

struct Launchd {
    root: TempDir,
    platform: MacPlatform,
}

impl Launchd {
    fn new() -> Self {
        let root = tempfile::tempdir().expect("a temporary directory");
        let dir = root.path().display().to_string();
        let launchctl = root.path().join("launchctl");
        stub(
            &launchctl,
            &format!(
                r#"dir='{dir}'
echo "$*" >> "$dir/calls"
case "$1" in
print)
  [ "$2" = "gui/$(id -u)" ] && exit 0
  if [ -f "$dir/goes-at" ] && [ "$(date +%s)" -ge "$(cat "$dir/goes-at")" ]; then
    rm -f "$dir/loaded" "$dir/goes-at"
  fi
  if [ -f "$dir/loaded" ]; then
    printf '%s = {{\n\tstate = running\n' "$2"
    pid=$(cat "$dir/loaded")
    [ -n "$pid" ] && printf '\tpid = %s\n' "$pid"
    if [ -f "$dir/loaded-plist" ]; then
      mark=$(sed -n '/<key>AGENT_TEAM_DEFINITION</{{n;s/.*<string>\(.*\)<\/string>/\1/p;}}' "$dir/loaded-plist")
      printf '\tenvironment = {{\n\t\tAGENT_TEAM_DEFINITION => %s\n\t}}\n' "$mark"
    fi
    printf '}}\n'
  else
    printf 'Bad request.\nCould not find service "%s" in domain for user gui: %s\n' "$2" "$(id -u)" >&2
    exit 113
  fi
  ;;
bootout)
  if [ -f "$dir/linger" ]; then
    echo $(($(date +%s) + $(cat "$dir/linger"))) > "$dir/goes-at"
  else
    rm -f "$dir/loaded"
  fi
  [ ! -f "$dir/bootout-takes" ] || exec sleep "$(cat "$dir/bootout-takes")"
  ;;
bootstrap)
  if [ -f "$dir/refuse" ]; then
    left=$(cat "$dir/refuse")
    if [ "$left" = 1 ]; then
      rm "$dir/refuse"
    elif [ -n "$left" ]; then
      echo $((left - 1)) > "$dir/refuse"
    fi
    printf '\nBootstrap failed: 5: Input/output error\nTry re-running the command as root\n' >&2
    exit 5
  fi
  cp "$3" "$dir/loaded-plist"
  echo 4242 > "$dir/loaded"
  ;;
esac
"#
            ),
        );
        let ps = root.path().join("ps");
        stub(
            &ps,
            &format!(
                r#"echo "$LC_ALL $TZ $*" > '{dir}/ps-call'
printf 'Thu Dec  4 10:22:33 2026\n'
"#
            ),
        );
        let lsof = root.path().join("lsof");
        stub(
            &lsof,
            &format!(
                r#"echo "$LC_ALL $*" > '{dir}/lsof-call'
printf 'p4242\nfcwd\nD0x1000004\ni2\nftxt\nD0x100000a\ni67890\n'
"#
            ),
        );
        let mut platform = MacPlatform::new(Environment::inside(root.path()));
        platform.launchctl = launchctl;
        platform.ps = ps;
        platform.lsof = lsof;
        Self { root, platform }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.root.path().join(name)
    }

    fn plist(&self) -> PathBuf {
        self.root
            .path()
            .join("home/Library/LaunchAgents")
            .join(format!("{NAME}.plist"))
    }

    fn calls(&self) -> Vec<String> {
        fs::read_to_string(self.path("calls"))
            .unwrap_or_default()
            .lines()
            .filter(|line| !line.starts_with("print "))
            .map(str::to_owned)
            .collect()
    }

    fn forget_calls(&self) {
        let _ = fs::remove_file(self.path("calls"));
    }

    fn loaded(&self, pid: Option<u32>) {
        let text = pid.map(|pid| pid.to_string()).unwrap_or_default();
        fs::write(self.path("loaded"), text).expect("the job is loaded");
        if self.plist().exists() {
            fs::copy(self.plist(), self.path("loaded-plist")).expect("its definition is loaded");
        }
    }

    fn unloaded(&self) {
        let _ = fs::remove_file(self.path("loaded"));
    }

    fn installed(&self) {
        self.platform.service_install(&spec()).expect("installed");
        self.forget_calls();
    }

    fn running(&self) {
        self.installed();
        self.loaded(Some(4242));
    }

    fn bootstrap_call(&self) -> String {
        format!("bootstrap gui/{} {}", uid(), self.plist().display())
    }

    fn refuse_bootstraps(&self, times: Option<u32>) {
        let left = times.map(|times| times.to_string()).unwrap_or_default();
        fs::write(self.path("refuse"), left).expect("bootstrap refuses");
    }

    fn bootout_and_three_bootstraps(&self) -> [String; 4] {
        let bootstrap = self.bootstrap_call();
        [
            bootout_call(),
            bootstrap.clone(),
            bootstrap.clone(),
            bootstrap,
        ]
    }

    fn refused_bootstrap(&self) -> Reason {
        Reason::from(PlatformReason::ServiceCommandFailed {
            command: format!("launchctl {}", self.bootstrap_call()),
            cause: "Bootstrap failed: 5: Input/output error".to_owned(),
        })
    }
}

fn spec() -> ServiceSpec {
    ServiceSpec {
        name: NAME.to_owned(),
        description: "a test job".to_owned(),
        program: PathBuf::from("/bin/sleep"),
        args: vec!["600".to_owned()],
        environment: vec![("TEAM_HOME".to_owned(), "/Users/me/team".to_owned())],
        working_directory: None,
        watchdog: None,
        stop_limit: None,
    }
}

fn target() -> String {
    format!("gui/{}/{NAME}", uid())
}

fn bootout_call() -> String {
    format!("bootout {}", target())
}

#[test]
fn install_writes_the_plist_and_starts_nothing() {
    let launchd = Launchd::new();
    launchd
        .platform
        .service_install(&spec())
        .expect("installed");
    let written = fs::read_to_string(launchd.plist()).expect("the plist is written");
    let wanted = super::launchd::plist(&spec(), &launchd.platform.state_dir()).expect("a plist");
    assert_eq!(written, wanted);
    assert!(
        launchd.platform.state_dir().is_dir(),
        "the state dir exists"
    );
    assert!(
        !launchd.path("calls").exists(),
        "{:?}",
        fs::read_to_string(launchd.path("calls"))
    );
    assert!(launchd.platform.service_matches(&spec()).expect("read"));
    assert_eq!(
        launchd.platform.service_environment(NAME).expect("read"),
        Some(spec().environment)
    );
}

#[test]
fn install_over_a_loaded_job_makes_no_launchctl_call() {
    let launchd = Launchd::new();
    launchd.running();
    launchd
        .platform
        .service_install(&spec())
        .expect("installed again");
    assert!(
        !launchd.path("calls").exists(),
        "{:?}",
        fs::read_to_string(launchd.path("calls"))
    );
}

#[test]
fn an_install_whose_write_fails_leaves_the_job_loaded() {
    let launchd = Launchd::new();
    launchd.running();
    let agents = launchd.plist().parent().expect("a directory").to_path_buf();
    fs::set_permissions(&agents, fs::Permissions::from_mode(0o555)).expect("no writes");
    let outcome = launchd.platform.service_install(&spec());
    fs::set_permissions(&agents, fs::Permissions::from_mode(0o755)).expect("writes again");
    let error = outcome.expect_err("the plist cannot be written");
    assert_eq!(error.class, Class::Unavailable);
    assert!(
        error.to_string().contains(&agents.display().to_string()),
        "{error}"
    );
    assert_eq!(
        launchd
            .platform
            .service_status(NAME)
            .expect("status")
            .main_pid,
        Some(4242),
        "the job is still loaded"
    );
}

#[test]
fn stop_boots_the_job_out_and_keeps_its_plist() {
    let launchd = Launchd::new();
    launchd.running();
    launchd.platform.service_stop(NAME).expect("stopped");
    assert_eq!(launchd.calls(), [bootout_call()]);
    assert!(launchd.plist().exists(), "the plist stays");
    assert_eq!(
        launchd.platform.service_status(NAME).expect("status"),
        ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        }
    );
    launchd.forget_calls();
    launchd.platform.service_stop(NAME).expect("stopped again");
    assert_eq!(launchd.calls(), Vec::<String>::new());
}

#[test]
fn start_leaves_a_running_job_alone_and_bootstraps_one_with_no_process() {
    let launchd = Launchd::new();
    launchd.running();
    launchd.platform.service_start(NAME).expect("left alone");
    assert_eq!(launchd.calls(), Vec::<String>::new());
    launchd.unloaded();
    launchd.platform.service_start(NAME).expect("started");
    assert_eq!(launchd.calls(), [launchd.bootstrap_call()]);
    launchd.loaded(None);
    launchd.forget_calls();
    launchd.platform.service_start(NAME).expect("loaded again");
    assert_eq!(launchd.calls(), [bootout_call(), launchd.bootstrap_call()]);
}

#[test]
fn restart_boots_a_loaded_job_out_and_bootstraps_it() {
    let launchd = Launchd::new();
    launchd.running();
    for pid in [Some(4242), None] {
        launchd.loaded(pid);
        launchd.forget_calls();
        launchd.platform.service_restart(NAME).expect("restarted");
        assert_eq!(
            launchd.calls(),
            [bootout_call(), launchd.bootstrap_call()],
            "{pid:?}"
        );
    }
    launchd.unloaded();
    launchd.forget_calls();
    launchd.platform.service_restart(NAME).expect("started");
    assert_eq!(launchd.calls(), [launchd.bootstrap_call()]);
}

#[test]
fn a_job_slower_to_go_than_one_launchctl_call_may_take_is_waited_for() {
    let launchd = Launchd::new();
    launchd.running();
    fs::write(launchd.path("linger"), "12").expect("the job lingers");
    launchd.platform.service_restart(NAME).expect("restarted");
    assert_eq!(launchd.calls(), [bootout_call(), launchd.bootstrap_call()]);
}

#[test]
fn a_bootout_and_its_wait_for_the_job_to_go_share_the_stop_limit_and_one_commands_time() {
    let launchd = Launchd::new();
    assert_eq!(launchd.platform.bootout_bound, Duration::from_secs(340));
    assert_eq!(
        MacPlatform::new(Environment::inside(launchd.root.path())).bootout_bound,
        STOP_LIMIT + LIMIT
    );
}

#[test]
fn a_bootout_whose_job_never_goes_fails_at_the_bound_and_bootstraps_nothing() {
    let mut launchd = Launchd::new();
    launchd.running();
    fs::write(launchd.path("linger"), "1000").expect("the job never goes");
    fs::write(launchd.path("bootout-takes"), "30").expect("a bootout that hangs");
    launchd.platform.bootout_bound = Duration::from_secs(2);
    let began = Instant::now();
    let error = launchd
        .platform
        .service_restart(NAME)
        .expect_err("the job stays");
    assert!(
        (Duration::from_secs(2)..LIMIT).contains(&began.elapsed()),
        "{:?}",
        began.elapsed()
    );
    assert_eq!(
        error.reason,
        Reason::from(PlatformReason::ServiceCommandFailed {
            command: format!("launchctl {}", bootout_call()),
            cause: "the job was still loaded after 2s".to_owned(),
        })
    );
    assert_eq!(launchd.calls(), [bootout_call()]);
}

#[test]
fn a_bootout_cut_at_the_bound_after_its_job_went_still_ends_in_a_bootstrap() {
    let mut launchd = Launchd::new();
    launchd.running();
    fs::write(launchd.path("linger"), "1").expect("the job goes in a second");
    fs::write(launchd.path("bootout-takes"), "30").expect("a bootout that hangs");
    launchd.platform.bootout_bound = Duration::from_secs(4);
    launchd
        .platform
        .service_restart(NAME)
        .expect("bootstrapped once the job went");
    assert_eq!(launchd.calls(), [bootout_call(), launchd.bootstrap_call()]);
    assert_eq!(
        launchd
            .platform
            .service_status(NAME)
            .expect("status")
            .main_pid,
        Some(4242)
    );
}

#[test]
fn a_bootstrap_after_a_bootout_is_tried_again_a_second_later() {
    let launchd = Launchd::new();
    launchd.running();
    launchd.refuse_bootstraps(Some(2));
    let began = Instant::now();
    launchd
        .platform
        .service_restart(NAME)
        .expect("the third try is taken");
    assert!(
        began.elapsed() >= Duration::from_secs(2),
        "{:?}",
        began.elapsed()
    );
    assert_eq!(launchd.calls(), launchd.bootout_and_three_bootstraps());
}

#[test]
fn the_third_refused_bootstrap_after_a_bootout_is_the_error() {
    let launchd = Launchd::new();
    launchd.running();
    launchd.refuse_bootstraps(None);
    let error = launchd
        .platform
        .service_restart(NAME)
        .expect_err("every bootstrap is refused");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(error.reason, launchd.refused_bootstrap());
    assert_eq!(launchd.calls(), launchd.bootout_and_three_bootstraps());
    assert!(launchd.plist().exists(), "the plist stays installed");
}

#[test]
fn a_running_job_matches_a_plist_written_no_later_than_the_second_it_started() {
    let launchd = Launchd::new();
    launchd.running();
    let started = UNIX_EPOCH + Duration::from_secs(1_796_379_753);
    let written_at = |time| {
        File::options()
            .write(true)
            .open(launchd.plist())
            .and_then(|file| file.set_modified(time))
            .expect("the plist is dated");
    };
    for (written, matches) in [
        (started - Duration::from_secs(60), true),
        (started + Duration::from_millis(900), true),
        (started + Duration::from_secs(1), false),
    ] {
        written_at(written);
        assert_eq!(
            launchd.platform.service_matches(&spec()).expect("read"),
            matches,
            "{written:?}"
        );
    }
    launchd.unloaded();
    assert!(
        launchd.platform.service_matches(&spec()).expect("read"),
        "a stopped job matches by its text"
    );
}

#[test]
fn a_running_job_loaded_from_another_definition_does_not_match() {
    let launchd = Launchd::new();
    launchd.running();
    let newer = ServiceSpec {
        args: vec!["601".to_owned()],
        ..spec()
    };
    launchd
        .platform
        .service_install(&newer)
        .expect("installed again");
    File::options()
        .write(true)
        .open(launchd.plist())
        .and_then(|file| file.set_modified(UNIX_EPOCH))
        .expect("the plist is dated before the start");
    assert!(
        !launchd.platform.service_matches(&newer).expect("read"),
        "the job still holds the older definition"
    );
    fs::write(launchd.path("loaded"), "").expect("the process ends");
    assert!(
        launchd.platform.service_matches(&newer).expect("read"),
        "a job with no process matches by its text, and start loads it anew"
    );
    launchd.platform.service_restart(NAME).expect("restarted");
    assert!(launchd.platform.service_matches(&newer).expect("read"));
}

#[test]
fn uninstall_boots_out_and_removes_the_plist_and_an_absent_service_is_success() {
    let launchd = Launchd::new();
    launchd
        .platform
        .service_uninstall(NAME)
        .expect("nothing to remove");
    assert_eq!(launchd.calls(), Vec::<String>::new());
    launchd.running();
    let logs = ["out", "err"].map(|extension| {
        launchd
            .platform
            .state_dir()
            .join(format!("{NAME}.{extension}"))
    });
    for log in &logs {
        fs::write(log, "a line\n").expect("the job's log");
    }
    launchd.platform.service_uninstall(NAME).expect("removed");
    assert_eq!(launchd.calls(), [bootout_call()]);
    assert!(!launchd.plist().exists(), "the plist is gone");
    for log in &logs {
        assert!(!log.exists(), "{} is gone", log.display());
    }
    assert_eq!(
        launchd.platform.service_status(NAME).expect("status"),
        ServiceStatus::NOT_INSTALLED
    );
}

#[test]
fn a_service_with_no_plist_is_not_installed() {
    let launchd = Launchd::new();
    for (verb, outcome) in [
        ("start", launchd.platform.service_start(NAME)),
        ("stop", launchd.platform.service_stop(NAME)),
        ("restart", launchd.platform.service_restart(NAME)),
    ] {
        let error = outcome.expect_err(verb);
        assert_eq!(error.class, Class::Refused, "{verb}");
        assert_eq!(
            error.reason,
            Reason::from(PlatformReason::ServiceNotInstalled(NAME.to_owned())),
            "{verb}"
        );
    }
    assert_eq!(launchd.calls(), Vec::<String>::new());
}

#[test]
fn status_names_the_pid_and_its_start_time() {
    let launchd = Launchd::new();
    launchd.running();
    assert_eq!(
        launchd.platform.service_status(NAME).expect("status"),
        ServiceStatus {
            installed: true,
            active: true,
            stopping: false,
            main_pid: Some(4242),
            since: Some(UNIX_EPOCH + Duration::from_secs(1_796_379_753)),
            watchdog: None,
            program: Some(FileIdentity {
                device: 0x0100_000a,
                inode: 67890
            }),
        }
    );
    assert_eq!(
        fs::read_to_string(launchd.path("ps-call")).expect("ps ran"),
        "C UTC0 -o lstart= -p 4242\n"
    );
    assert_eq!(
        fs::read_to_string(launchd.path("lsof-call")).expect("lsof ran"),
        "C -n -P -w -a -p 4242 -d txt -F Di\n"
    );
    launchd.loaded(None);
    assert_eq!(
        launchd.platform.service_status(NAME).expect("status"),
        ServiceStatus {
            installed: true,
            ..ServiceStatus::NOT_INSTALLED
        }
    );
}

#[test]
fn a_launchctl_failure_is_unavailable_naming_its_first_stderr_line() {
    let launchd = Launchd::new();
    launchd.installed();
    launchd.refuse_bootstraps(None);
    let error = launchd
        .platform
        .service_start(NAME)
        .expect_err("bootstrap fails");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(error.reason, launchd.refused_bootstrap());
    assert_eq!(launchd.calls(), [launchd.bootstrap_call()]);
}

#[test]
fn a_print_failure_other_than_not_found_is_unavailable() {
    let launchd = Launchd::new();
    launchd.installed();
    stub(
        &launchd.platform.launchctl,
        "echo 'Unrecognized target specifier.' >&2\nexit 64\n",
    );
    let error = launchd
        .platform
        .service_status(NAME)
        .expect_err("print fails");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(
        error.reason,
        Reason::from(PlatformReason::ServiceCommandFailed {
            command: format!("launchctl print {}", target()),
            cause: "Unrecognized target specifier.".to_owned(),
        })
    );
}

#[test]
fn the_adapter_reports_its_capabilities_and_socket_limit() {
    let launchd = Launchd::new();
    assert_eq!(
        launchd.platform.capabilities(),
        Capabilities {
            service_survives_logout: false,
            service_watchdog: false,
            service_command_goes_on: false,
            ..Capabilities::ALL
        }
    );
    assert_eq!(launchd.platform.socket_path_max(), SOCKET_PATH_MAX);
    assert_eq!(SOCKET_PATH_MAX, 103);
}

#[test]
fn launchd_keeps_no_watchdog_and_takes_every_notice() {
    let launchd = Launchd::new();
    let watched = ServiceSpec {
        watchdog: Some(Duration::from_secs(900)),
        ..spec()
    };
    launchd
        .platform
        .service_install(&watched)
        .expect("installed");
    assert!(launchd.platform.service_matches(&spec()).expect("read"));
    assert!(launchd.platform.service_matches(&watched).expect("read"));
    assert_eq!(
        launchd
            .platform
            .service_status(NAME)
            .expect("status")
            .watchdog,
        None
    );
    launchd.forget_calls();
    for notice in [Notice::Ready, Notice::Alive, Notice::Stopping] {
        launchd.platform.service_notify(notice).expect("a notice");
    }
    assert_eq!(launchd.calls(), Vec::<String>::new());
}

#[test]
fn a_socket_path_at_the_limit_is_bound() {
    let launchd = Launchd::new();
    let base = launchd.path("s");
    let padding = SOCKET_PATH_MAX - base.as_os_str().len();
    let path = PathBuf::from(format!("{}{}", base.display(), "y".repeat(padding)));
    assert_eq!(path.as_os_str().len(), SOCKET_PATH_MAX);
    let listener = launchd
        .platform
        .listen(&path)
        .expect("a path at the limit is bound");
    assert_eq!(listener.path(), path);
}

#[test]
fn a_failing_lsof_leaves_the_program_unknown() {
    let mut launchd = Launchd::new();
    launchd.running();
    stub(&launchd.path("lsof"), "exit 1\n");
    let status = launchd.platform.service_status(NAME).expect("status");
    assert_eq!(status.main_pid, Some(4242));
    assert_eq!(status.program, None);
    launchd.platform.lsof = launchd.path("missing-lsof");
    let status = launchd.platform.service_status(NAME).expect("status");
    assert_eq!(status.main_pid, Some(4242));
    assert_eq!(status.program, None);
}

fn sign_ad_hoc_or_macos_27_3_kills_the_copy(copy: &Path) {
    let signing = Command::new("/usr/bin/codesign")
        .args(["--force", "--sign", "-"])
        .arg(copy)
        .output()
        .expect("codesign runs");
    assert!(
        signing.status.success(),
        "codesign {}: {}",
        signing.status,
        String::from_utf8_lossy(&signing.stderr)
    );
}

#[test]
fn the_real_lsof_names_the_file_a_process_runs() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let copy = root.path().join("sleeper");
    fs::copy("/bin/sleep", &copy).expect("a copy of sleep");
    fs::set_permissions(&copy, fs::Permissions::from_mode(0o755)).expect("the copy runs");
    sign_ad_hoc_or_macos_27_3_kills_the_copy(&copy);
    let mut child = loop {
        match Command::new(&copy).arg("30").spawn() {
            Err(error) if error.kind() == ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            spawned => break spawned.expect("the copy starts"),
        }
    };
    let platform = MacPlatform::new(Environment::inside(root.path()));
    let mut found = None;
    for _ in 0..500 {
        found = platform.running_program(child.id());
        if found.is_some() {
            break;
        }
        thread::sleep(Duration::from_millis(10));
    }
    child.kill().expect("the child stops");
    child.wait().expect("the child is reaped");
    assert_eq!(found, FileIdentity::of(&copy));
    assert!(found.is_some());
}

#[test]
fn lsof_gives_the_paths_a_process_has_bound_and_no_connection() {
    let text = "p4242\nf5\nn/tmp/agent-team-T1/cc-socks/4242.sock\nf6\nn/tmp/agent-team-T1/cc-socks/4242.sock\nf7\nn->0xabc123\nf8\nn/var/run/other.sock->0xdef456\nf9\nn*:8080\n";
    assert_eq!(
        crate::launchd::parse_lsof_sockets(text),
        [PathBuf::from("/tmp/agent-team-T1/cc-socks/4242.sock")]
    );
    assert!(crate::launchd::parse_lsof_sockets("").is_empty());
}

#[test]
fn a_process_with_no_unix_sockets_has_bound_none() {
    let mut launchd = Launchd::new();
    stub(&launchd.path("lsof"), "exit 1\n");
    launchd.platform.lsof = launchd.path("lsof");
    assert_eq!(
        launchd
            .platform
            .bound_sockets(4242, LIMIT)
            .expect("no sockets"),
        Vec::<PathBuf>::new()
    );
}

#[test]
fn an_lsof_that_fails_loudly_or_is_missing_leaves_the_sockets_unread() {
    let mut launchd = Launchd::new();
    stub(
        &launchd.path("lsof"),
        "echo 'lsof: permission denied' >&2\nexit 1\n",
    );
    launchd.platform.lsof = launchd.path("lsof");
    let failure = launchd
        .platform
        .bound_sockets(4242, LIMIT)
        .expect_err("unread");
    assert_eq!(failure.class, Class::Unavailable);
    launchd.platform.lsof = launchd.path("missing-lsof");
    assert!(launchd.platform.bound_sockets(4242, LIMIT).is_err());
}

#[test]
fn an_lsof_that_outlasts_the_sends_limit_fails_at_that_limit() {
    let mut launchd = Launchd::new();
    stub(&launchd.path("lsof"), "exec sleep 30\n");
    launchd.platform.lsof = launchd.path("lsof");
    let began = Instant::now();
    let failure = launchd
        .platform
        .bound_sockets(4242, Duration::from_millis(500))
        .expect_err("a list that took longer than the limit");
    assert!(
        (Duration::from_millis(500)..Duration::from_secs(5)).contains(&began.elapsed()),
        "{:?}",
        began.elapsed()
    );
    assert_eq!(failure.class, Class::Unavailable);
    let text = failure.to_string();
    assert!(
        text.starts_with("the sockets process 4242 has bound could not be read: "),
        "{text}"
    );
}

fn said(program: &str, args: &[&str]) -> String {
    let output = Command::new(program).args(args).output().expect("it runs");
    String::from_utf8_lossy(&output.stdout).trim().to_owned()
}

fn after_a_second(root: &Path, copy: &Path, args: &[&str]) -> String {
    let mut child = Command::new(copy)
        .args(args)
        .env("TEAM_PLATFORM_MACOS_PROBE_SLEEPS", "1")
        .spawn()
        .expect("the copy starts");
    thread::sleep(Duration::from_secs(1));
    let ended = child.try_wait().expect("the child is asked");
    let platform = MacPlatform::new(Environment::inside(root));
    let found = platform.running_program(child.id()) == FileIdentity::of(copy);
    let _ = child.kill();
    let _ = child.wait();
    format!("ended {ended:?}, lsof names the copy {found}")
}

#[test]
fn debug_t1100_which_copy_stays_running() {
    if std::env::var_os("TEAM_PLATFORM_MACOS_PROBE_SLEEPS").is_some() {
        thread::sleep(Duration::from_secs(30));
        return;
    }
    let root = tempfile::tempdir().expect("a temporary directory");
    let plain = root.path().join("plain");
    let signed = root.path().join("signed");
    let own = root.path().join("own");
    fs::copy("/bin/sleep", &plain).expect("a copy of sleep");
    fs::copy("/bin/sleep", &signed).expect("a copy of sleep");
    fs::copy(std::env::current_exe().expect("this test binary"), &own).expect("a copy of it");
    sign_ad_hoc_or_macos_27_3_kills_the_copy(&signed);
    let report = [
        said("/usr/bin/sw_vers", &["-productVersion"]),
        said("/usr/bin/uname", &["-m"]),
        said("/usr/bin/lipo", &["-archs", "/bin/sleep"]),
        format!("plain: {}", after_a_second(root.path(), &plain, &["30"])),
        format!("signed: {}", after_a_second(root.path(), &signed, &["30"])),
        format!(
            "own: {}",
            after_a_second(
                root.path(),
                &own,
                &["--exact", "tests::debug_t1100_which_copy_stays_running"]
            )
        ),
    ]
    .join("\n");
    assert_eq!(report, "", "{report}");
}
