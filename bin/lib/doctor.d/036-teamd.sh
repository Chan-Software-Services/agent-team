# teamd        The code checkout's target/release/teamd, the binary the scripts run
#               (bin/lib/teamd.sh): it fails when it is missing or older than any of its sources
#               (crates/, Cargo.toml, Cargo.lock, rust-toolchain.toml and
#               bin/lib/repo-moves.json), naming which, the fix
#               `cd <code checkout> && cargo build --release --locked --bin teamd`. Built and
#               current, it reads the user services agent-team-teamd and agent-team-door-discord
#               (systemd user units on Linux, LaunchAgents on macOS) with that binary's
#               teamd service status --json, and fails when that cannot be read. It fails first
#               when the door has no binary to run (door_discord's binary_missing), the fix
#               `cd <code checkout> && cargo build --release --locked --bin door-discord`, since
#               an ensure would refuse on it. Then it fails when agent-team-teamd is not
#               installed, not active, runs a binary other than target/release/teamd (by the
#               file's device and inode, never start times), its installed unit has no
#               watchdog (watchdog_seconds 0; null, where the service manager keeps none,
#               passes), or its unit is not current (unit_current false: not this checkout's,
#               written in a later second than the one its process started in, on Linux not
#               the one systemd loaded (NeedDaemonReload) or not enabled, or, on macOS, not
#               the one launchd loaded); then when agent-team-door-discord is not
#               installed, not active, runs a binary other than target/release/door-discord as
#               it is now or its unit is not current, or when the status names no door_discord.
#               Each of these two has the fix
#               `<code checkout>/target/release/teamd service ensure`; it passes otherwise.
#               It never builds, and TEAM_TEAMD does not change it. No line without a
#               rust-toolchain.toml, as the toolchain's own line.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin, the doctor's

teamd_code=$(dirname "$bin")
if [[ -f $teamd_code/rust-toolchain.toml ]]; then
  teamd_fresh="target/release/teamd is not older than its sources"
  teamd_unit_why="has a unit that is not this checkout's, is newer than its process, is not the one systemd loaded or enabled, or, on macOS, is not the one launchd loaded"
  teamd_ensure="$(tilde "$teamd_code")/target/release/teamd service ensure"
  teamd_err=$(team_mktemp)
  if teamd_why=$(teamd_stale); then
    report teamd FAIL "$teamd_why" "cd $(tilde "$teamd_code") && cargo build --release --locked --bin teamd"
  elif ! teamd_status=$(TEAM_HOME=${TEAM_HOME:-} "$teamd_code/target/release/teamd" service status --json 2>"$teamd_err" 3>&-); then
    report teamd FAIL "cannot read the user service agent-team-teamd: $(grep . "$teamd_err" | tail -n 1 || echo "teamd service status failed and said nothing")" "$teamd_ensure"
  else
    teamd_why=$(jq -er --arg unit "$teamd_unit_why" 'if .installed != true then "is not installed"
      elif .active != true then "is not active"
      elif .binary_current == false then "runs a binary other than target/release/teamd as it is now (pid \(.main_pid // "?") since \(.since // "?"))"
      elif .watchdog_seconds == 0 then "has no watchdog, so a teamd whose heartbeat stalls is never restarted"
      elif .unit_current == false then $unit
      else "" end' <<<"$teamd_status" 2>/dev/null) || teamd_why="is unknown: teamd service status --json printed no status"
    teamd_door_why=$(jq -er --arg unit "$teamd_unit_why" '.door_discord | if . == null then "is unknown: teamd service status --json printed no door_discord"
      elif .installed != true then "is not installed"
      elif .active != true then "is not active"
      elif .binary_current == false then "runs a binary other than target/release/door-discord as it is now (pid \(.main_pid // "?") since \(.since // "?"))"
      elif .unit_current == false then $unit
      else "" end' <<<"$teamd_status" 2>/dev/null) || teamd_door_why="is unknown: teamd service status --json printed no door_discord"
    teamd_door_unbuilt=$(jq -r '.door_discord.binary_missing // empty' <<<"$teamd_status" 2>/dev/null) || teamd_door_unbuilt=""
    if [[ -n $teamd_door_unbuilt ]]; then
      report teamd FAIL "target/release/door-discord is not built" "cd $(tilde "$teamd_code") && cargo build --release --locked --bin door-discord"
    elif [[ -n $teamd_why ]]; then
      report teamd FAIL "the user service agent-team-teamd $teamd_why" "$teamd_ensure"
    elif [[ -n $teamd_door_why ]]; then
      report teamd FAIL "the user service agent-team-door-discord $teamd_door_why" "$teamd_ensure"
    else
      report teamd PASS "$teamd_fresh, and agent-team-teamd and agent-team-door-discord are active and run their binaries"
    fi
  fi
fi
