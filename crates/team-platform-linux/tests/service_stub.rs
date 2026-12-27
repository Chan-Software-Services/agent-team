#![cfg(test)]
#![cfg(target_os = "linux")]

use std::fs;
use std::io::ErrorKind;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::Duration;

use team_model::error::{Class, Error, PlatformReason};
use team_platform::Environment;
use team_platform::contract::{self, Subject};
use team_platform_linux::LinuxPlatform;
use team_platform_linux::systemd::{self, unit_directory};

const SYSTEMCTL: &str = r#"#!/bin/sh
units='@UNITS@'
state='@STATE@'
call="$*"
no_such_call() {
    echo "systemctl stub: no such call: $call" >&2
    exit 1
}
[ "$1" = --user ] || no_such_call
shift
mkdir -p "$state/loaded"
loaded() {
    [ -f "$state/loaded/$1" ]
}
running() {
    [ -f "$state/$1.pid" ] && kill -0 "$(cat "$state/$1.pid")" 2>/dev/null
}
not_found() {
    echo "Failed to $1 $2: Unit $2 not found." >&2
    exit 5
}
reload() {
    for file in "$units"/*.service; do
        [ -f "$file" ] && cp "$file" "$state/loaded/"
    done
    for copy in "$state/loaded"/*.service; do
        [ -f "$copy" ] || continue
        [ -f "$units/${copy##*/}" ] || rm -f "$copy"
    done
}
start_unit() {
    running "$1" && return
    sleep 300 </dev/null >/dev/null 2>&1 &
    echo "$!" >"$state/$1.pid"
    date +%s >"$state/$1.since"
}
stop_unit() {
    if running "$1"; then
        pid=$(cat "$state/$1.pid")
        kill "$pid"
        tries=0
        while kill -0 "$pid" 2>/dev/null && [ "$tries" -lt 50 ]; do
            sleep 0.1
            tries=$((tries + 1))
        done
    fi
    rm -f "$state/$1.pid" "$state/$1.since"
}
show_status() {
    if loaded "$1"; then
        echo LoadState=loaded
    else
        echo LoadState=not-found
    fi
    if running "$1"; then
        echo ActiveState=active
        echo "MainPID=$(cat "$state/$1.pid")"
        echo "ExecMainStartTimestamp=@$(cat "$state/$1.since")"
    else
        echo ActiveState=inactive
        echo MainPID=0
        echo ExecMainStartTimestamp=
    fi
    echo WatchdogUSec=0
}
show_reload() {
    if loaded "$1" && cmp -s "$units/$1" "$state/loaded/$1"; then
        echo NeedDaemonReload=no
    else
        echo NeedDaemonReload=yes
    fi
    if [ -f "$state/$1.enabled" ]; then
        echo UnitFileState=enabled
    else
        echo UnitFileState=disabled
    fi
}
case "$#:$1:$2" in
3:show:-p)
    [ "$3" = Version ] || no_such_call
    echo Version=stub
    ;;
5:show:*)
    [ "$3 $4 $5" = "-p LoadState,ActiveState,MainPID,ExecMainStartTimestamp,WatchdogUSec --timestamp=unix" ] || no_such_call
    show_status "$2"
    ;;
4:show:*)
    [ "$3 $4" = "-p NeedDaemonReload,UnitFileState" ] || no_such_call
    show_reload "$2"
    ;;
1:daemon-reload:)
    reload
    ;;
2:enable:*)
    if ! loaded "$2"; then
        echo "Failed to enable unit: Unit file $2 does not exist." >&2
        exit 1
    fi
    : >"$state/$2.enabled"
    ;;
3:disable:--now)
    stop_unit "$3"
    rm -f "$state/$3.enabled"
    ;;
2:start:* | 2:stop:* | 2:restart:*)
    loaded "$2" || not_found "$1" "$2"
    case "$1" in
    start) start_unit "$2" ;;
    stop) stop_unit "$2" ;;
    restart)
        stop_unit "$2"
        start_unit "$2"
        ;;
    esac
    ;;
*)
    no_such_call
    ;;
esac
"#;

fn literal(path: &Path) -> String {
    let text = path.to_str().expect("a UTF-8 temporary path");
    assert!(!text.contains('\''), "{text} holds a quote");
    text.to_owned()
}

fn stub(root: &Path) -> PathBuf {
    let bin = root.join("bin");
    fs::create_dir_all(&bin).expect("the stub's directory");
    let program = bin.join("systemctl");
    let units = unit_directory(&Environment::inside(root).home);
    let script = SYSTEMCTL
        .replace("@UNITS@", &literal(&units))
        .replace("@STATE@", &literal(&root.join("manager")));
    fs::write(&program, script).expect("the stub is written");
    fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).expect("the stub runs");
    for _ in 0..500 {
        match Command::new(&program)
            .args(["--user", "show", "-p", "Version"])
            .status()
        {
            Err(error) if error.kind() == ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            status => {
                assert!(
                    status.expect("the stub starts").success(),
                    "the stub probes"
                );
                return program;
            }
        }
    }
    panic!("{} stayed open for writing", program.display());
}

fn stubbed(root: &Path) -> LinuxPlatform {
    LinuxPlatform::new(Environment::inside(root)).with_systemctl(stub(root))
}

struct Stubbed;

impl Subject for Stubbed {
    type Platform = LinuxPlatform;
    const RUNS_PROGRAMS: bool = false;

    fn platform(root: &Path, _environment: Environment) -> Result<LinuxPlatform, Error> {
        Ok(stubbed(root))
    }

    fn service_platform(root: &Path) -> Result<LinuxPlatform, String> {
        Ok(stubbed(root))
    }
}

#[test]
fn a_service_name_is_checked_and_an_unknown_one_not_installed() {
    contract::a_service_name_is_checked_and_an_unknown_one_not_installed::<Stubbed>();
}

#[test]
fn an_installed_service_reads_back() {
    contract::an_installed_service_reads_back::<Stubbed>();
}

#[test]
fn the_stub_answers_as_a_user_manager_and_refuses_a_call_it_does_not_know() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = stubbed(root.path());
    assert!(platform.user_manager_answers());
    let program = root.path().join("bin").join("systemctl");
    let error = systemd::systemctl(&platform, &program, &["frobnicate"])
        .expect_err("a call the stub does not know");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(
        error.to_string(),
        Error::from(PlatformReason::ServiceCommandFailed {
            command: "systemctl --user frobnicate".to_owned(),
            cause: "systemctl stub: no such call: --user frobnicate".to_owned(),
        })
        .to_string()
    );
}
