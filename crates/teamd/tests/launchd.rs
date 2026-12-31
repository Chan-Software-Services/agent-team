#![cfg(test)]
#![cfg(target_os = "macos")]

mod answers;
mod home;

use std::fs;
use std::path::PathBuf;
use std::process::{Command, Output};
use std::time::{Duration, Instant};

use home::Home;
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

fn launchd_home() -> Home {
    let home = Home::new();
    home.stub("launchctl", LAUNCHCTL);
    home.stub("ps", PS);
    fs::create_dir_all(home.agents()).expect("the agents directory");
    home
}

fn loaded_home() -> Home {
    let home = launchd_home();
    fs::write(home.agents().join("agent-team-teamd.plist"), "<plist/>\n").expect("the plist");
    fs::write(home.bin().join("loaded-agent-team-teamd"), "").expect("the job is loaded");
    home
}

impl Home {
    fn agents(&self) -> PathBuf {
        self.root().join("home/Library/LaunchAgents")
    }

    fn teamd(&self, arguments: &[&str]) -> Output {
        self.program()
            .command(arguments)
            .output()
            .expect("teamd runs")
    }

    fn calls(&self, program: &str) -> String {
        fs::read_to_string(self.bin().join(format!("{program}-calls"))).unwrap_or_default()
    }
}

#[test]
fn teamd_reaches_launchctl_and_ps_on_its_path() {
    let home = loaded_home();
    let status = home.teamd(&["service", "status", "--json"]);
    assert!(status.status.success(), "{status:?}");
    let report: Value = serde_json::from_slice(&status.stdout).expect("a JSON report");
    assert_eq!(report["active"], Value::Bool(true), "{report}");
    assert_eq!(report["main_pid"], Value::from(4242), "{report}");
    assert_eq!(
        report["since"],
        Value::from("2026-12-04T10:22:33Z"),
        "{report}"
    );
    assert_eq!(home.calls("ps"), "-o lstart= -p 4242\n");
    let stop = home.teamd(&["service", "stop"]);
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
        home.calls("launchctl")
            .lines()
            .any(|line| line == format!("bootout gui/{}/agent-team-teamd", uid.trim())),
        "{}",
        home.calls("launchctl")
    );
}

#[test]
fn a_restart_whose_bootout_outlasts_one_commands_limit_still_ends_in_a_bootstrap() {
    let home = loaded_home();
    fs::write(home.bin().join("bootout-hangs"), "").expect("a bootout that hangs");
    let began = Instant::now();
    let restart = answers::while_answering(
        &home.program().runtime(),
        &home.records(),
        Duration::ZERO,
        || answers::hello(&home.records(), 4242),
        || home.teamd(&["service", "restart"]),
    );
    assert!(restart.status.success(), "{restart:?}");
    assert!(began.elapsed() >= Duration::from_secs(12), "{restart:?}");
    let calls = home.calls("launchctl");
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
    let home = launchd_home();
    let token_file = home
        .root()
        .join("home/.local/state/agent-team/doors/discord.token");
    fs::remove_dir_all(home.state()).expect("the state the home made");
    let release = home.code().join("target/release");
    fs::create_dir_all(&release).expect("the checkout's release directory");
    for binary in ["teamd", "door-discord"] {
        fs::write(release.join(binary), "").expect("a built binary");
    }
    let code = home.code();
    let code = code.to_str().expect("a UTF-8 path");
    let began = Instant::now();
    let ensure = answers::while_answering(
        &home.program().runtime(),
        &home.records(),
        LATE,
        || answers::hello(&home.records(), 4242),
        || home.teamd(&["service", "ensure", "--code", code]),
    );
    assert!(began.elapsed() >= LATE, "{ensure:?}");
    assert!(ensure.status.success(), "{ensure:?}");
    assert_eq!(
        String::from_utf8_lossy(&ensure.stdout),
        "teamd installed and started as agent-team-teamd\n\
         door-discord installed and started as agent-team-door-discord\n"
    );
    let token = fs::read_to_string(&token_file).expect("the door's token");
    assert_eq!(token.trim_end().len(), 64, "{token:?}");
    let calls = home.calls("launchctl");
    for label in ["agent-team-teamd", "agent-team-door-discord"] {
        let plist = home.agents().join(format!("{label}.plist"));
        assert!(plist.is_file(), "{plist:?}");
        assert!(
            calls.lines().any(|line| line.starts_with("bootstrap gui/")
                && line.ends_with(&format!("/{label}.plist"))),
            "{calls}"
        );
    }
    let door = fs::read_to_string(home.agents().join("agent-team-door-discord.plist"))
        .expect("the door's plist");
    assert!(
        door.contains("/target/release/door-discord</string>"),
        "{door}"
    );
    assert!(door.contains("<string>serve</string>"), "{door}");
    assert!(!door.contains("ExitTimeOut"), "{door}");
    let teamd =
        fs::read_to_string(home.agents().join("agent-team-teamd.plist")).expect("teamd's plist");
    assert!(
        teamd.contains("\t<key>ExitTimeOut</key>\n\t<integer>330</integer>\n"),
        "{teamd}"
    );
    let status = home.teamd(&["service", "status", "--json"]);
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
