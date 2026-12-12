#![cfg(test)]
#![cfg(target_os = "macos")]

mod answers;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::{Duration, Instant};

use serde_json::Value;

const LAUNCHCTL: &str = r#"#!/bin/sh
dir=$(dirname "$0")
echo "$*" >> "$dir/launchctl-calls"
case "$1" in
print)
  [ "$2" = "gui/$(id -u)" ] && exit 0
  if [ -f "$dir/loaded-${2##*/}" ]; then
    printf '%s = {\n\tstate = running\n\tpid = 4242\n}\n' "$2"
  else
    printf 'Bad request.\nCould not find service "%s" in domain for user gui: %s\n' "$2" "$(id -u)" >&2
    exit 113
  fi
  ;;
bootout)
  rm -f "$dir/loaded-${2##*/}"
  [ ! -f "$dir/bootout-hangs" ] || exec sleep 12 ;;
bootstrap) : >"$dir/loaded-$(basename "$3" .plist)" ;;
*) exit 127 ;;
esac
"#;

const LATE: Duration = Duration::from_millis(1500);

const PS: &str = r#"#!/bin/sh
echo "$*" >> "$(dirname "$0")/ps-calls"
printf 'Thu Dec  4 10:22:33 2026\n'
"#;

struct Root(PathBuf);

impl Drop for Root {
    fn drop(&mut self) {
        let _ignored = fs::remove_dir_all(&self.0);
    }
}

impl Root {
    fn new() -> Root {
        Root::loaded("loaded")
    }

    fn loaded(name: &str) -> Root {
        let root = Root::empty(name);
        fs::write(
            root.0.join("Library/LaunchAgents/agent-team-teamd.plist"),
            "<plist/>\n",
        )
        .expect("the plist");
        fs::write(root.0.join("stubs/loaded-agent-team-teamd"), "").expect("the job is loaded");
        root
    }

    fn empty(name: &str) -> Root {
        let path = Path::new("/tmp").join(format!("teamd-launchd-{name}-{}", std::process::id()));
        let _ignored = fs::remove_dir_all(&path);
        fs::create_dir_all(path.join("records")).expect("the team home");
        fs::create_dir_all(path.join("stubs")).expect("the stubs");
        fs::create_dir_all(path.join("Library/LaunchAgents")).expect("the agents directory");
        for (name, body) in [("launchctl", LAUNCHCTL), ("ps", PS)] {
            let stub = path.join("stubs").join(name);
            fs::write(&stub, body).expect("the stub is written");
            fs::set_permissions(&stub, fs::Permissions::from_mode(0o755)).expect("the stub runs");
        }
        Root(path)
    }

    fn teamd(&self, arguments: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_teamd"))
            .args(arguments)
            .env_clear()
            .env("HOME", &self.0)
            .env("TEAM_HOME", self.0.join("records"))
            .env(
                "PATH",
                format!("{}:/usr/bin:/bin", self.0.join("stubs").display()),
            )
            .output()
            .expect("teamd runs")
    }

    fn calls(&self, program: &str) -> String {
        fs::read_to_string(self.0.join("stubs").join(format!("{program}-calls")))
            .unwrap_or_default()
    }
}

#[test]
fn teamd_reaches_launchctl_and_ps_on_its_path() {
    let root = Root::new();
    let status = root.teamd(&["service", "status", "--json"]);
    assert!(status.status.success(), "{status:?}");
    let report: Value = serde_json::from_slice(&status.stdout).expect("a JSON report");
    assert_eq!(report["active"], Value::Bool(true), "{report}");
    assert_eq!(report["main_pid"], Value::from(4242), "{report}");
    assert_eq!(
        report["since"],
        Value::from("2026-12-04T10:22:33Z"),
        "{report}"
    );
    assert_eq!(root.calls("ps"), "-o lstart= -p 4242\n");
    let stop = root.teamd(&["service", "stop"]);
    assert!(stop.status.success(), "{stop:?}");
    let uid = String::from_utf8(
        Command::new("id")
            .arg("-u")
            .output()
            .expect("id runs")
            .stdout,
    )
    .expect("a uid");
    assert!(
        root.calls("launchctl")
            .lines()
            .any(|line| line == format!("bootout gui/{}/agent-team-teamd", uid.trim())),
        "{}",
        root.calls("launchctl")
    );
}

#[test]
fn a_restart_whose_bootout_outlasts_one_commands_limit_still_ends_in_a_bootstrap() {
    let root = Root::loaded("hangs");
    fs::write(root.0.join("stubs/bootout-hangs"), "").expect("a bootout that hangs");
    let began = Instant::now();
    let restart = answers::while_answering(
        &root.0.join(".local/state/agent-team/run"),
        &root.0.join("records"),
        Duration::ZERO,
        || answers::hello(&root.0.join("records"), 4242),
        || root.teamd(&["service", "restart"]),
    );
    assert!(restart.status.success(), "{restart:?}");
    assert!(began.elapsed() >= Duration::from_secs(12), "{restart:?}");
    let calls = root.calls("launchctl");
    let verbs: Vec<&str> = calls
        .lines()
        .filter_map(|line| line.split_whitespace().next())
        .filter(|verb| *verb != "print")
        .collect();
    assert_eq!(verbs, ["bootout", "bootstrap"], "{calls}");
}

#[test]
fn teamd_service_ensure_writes_the_doors_token_then_installs_both_launch_agents_and_status_names_both()
 {
    let root = Root::empty("ensure");
    let release = root.0.join("target/release");
    fs::create_dir_all(&release).expect("the checkout's release directory");
    for binary in ["teamd", "door-discord"] {
        fs::write(release.join(binary), "").expect("a built binary");
    }
    let code = root.0.to_str().expect("a UTF-8 path");
    let began = Instant::now();
    let ensure = answers::while_answering(
        &root.0.join(".local/state/agent-team/run"),
        &root.0.join("records"),
        LATE,
        || answers::hello(&root.0.join("records"), 4242),
        || root.teamd(&["service", "ensure", "--code", code]),
    );
    assert!(began.elapsed() >= LATE, "{ensure:?}");
    assert!(ensure.status.success(), "{ensure:?}");
    assert_eq!(
        String::from_utf8_lossy(&ensure.stdout),
        "teamd installed and started as agent-team-teamd\n\
         door-discord installed and started as agent-team-door-discord\n"
    );
    let token = fs::read_to_string(root.0.join(".local/state/agent-team/doors/discord.token"))
        .expect("the door's token");
    assert_eq!(token.trim_end().len(), 64, "{token:?}");
    let calls = root.calls("launchctl");
    for label in ["agent-team-teamd", "agent-team-door-discord"] {
        let plist = root
            .0
            .join("Library/LaunchAgents")
            .join(format!("{label}.plist"));
        assert!(plist.is_file(), "{plist:?}");
        assert!(
            calls.lines().any(|line| line.starts_with("bootstrap gui/")
                && line.ends_with(&format!("/{label}.plist"))),
            "{calls}"
        );
    }
    let door = fs::read_to_string(
        root.0
            .join("Library/LaunchAgents/agent-team-door-discord.plist"),
    )
    .expect("the door's plist");
    assert!(
        door.contains("/target/release/door-discord</string>"),
        "{door}"
    );
    assert!(door.contains("<string>serve</string>"), "{door}");
    assert!(!door.contains("ExitTimeOut"), "{door}");
    let teamd = fs::read_to_string(root.0.join("Library/LaunchAgents/agent-team-teamd.plist"))
        .expect("teamd's plist");
    assert!(
        teamd.contains("\t<key>ExitTimeOut</key>\n\t<integer>330</integer>\n"),
        "{teamd}"
    );
    let status = root.teamd(&["service", "status", "--json"]);
    assert!(status.status.success(), "{status:?}");
    let report: Value = serde_json::from_slice(&status.stdout).expect("a JSON report");
    assert_eq!(
        (
            &report["installed"],
            &report["active"],
            &report["door_discord"]["installed"],
            &report["door_discord"]["active"],
            &report["door_discord"]["main_pid"]
        ),
        (
            &Value::Bool(true),
            &Value::Bool(true),
            &Value::Bool(true),
            &Value::Bool(true),
            &Value::from(4242)
        ),
        "{report}"
    );
}
