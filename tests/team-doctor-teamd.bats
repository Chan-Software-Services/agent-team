#!/usr/bin/env bats
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the teamd line, whether the code checkout's target/release/teamd is built and not
# older than its sources, and whether the user service agent-team-teamd is installed, active, not
# older than it, given a watchdog and running its current unit, and agent-team-door-discord built,
# installed, active, not older than its binary and running its current unit;
# tests/teamd-build.bats covers bin/lib/teamd.sh itself, and crates/teamd/tests/service.rs
# teamd service status.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  only_checks 036-teamd.sh
  tools_at arch
  # The code checkout's sources, each a file of the test's own, so a test sets its time.
  mkdir -p "$CODE_CHECKOUT/crates/teamd/src"
  echo 'fn main() {}' >"$CODE_CHECKOUT/crates/teamd/src/main.rs"
  echo '[workspace]' >"$CODE_CHECKOUT/Cargo.toml"
  echo '# lock' >"$CODE_CHECKOUT/Cargo.lock"
  cp "$REPO_ROOT/rust-toolchain.toml" "$CODE_CHECKOUT/"
  rm "$CODE_CHECKOUT/bin/lib/repo-moves.json"
  cp "$REPO_ROOT/bin/lib/repo-moves.json" "$CODE_CHECKOUT/bin/lib/repo-moves.json"
  find "$CODE_CHECKOUT/crates" "$CODE_CHECKOUT/Cargo.toml" "$CODE_CHECKOUT/Cargo.lock" \
    "$CODE_CHECKOUT/rust-toolchain.toml" "$CODE_CHECKOUT/bin/lib/repo-moves.json" -exec touch -d '2 hours ago' {} +
  fix="cd $CODE_CHECKOUT && cargo build --release --locked --bin teamd"
  ensure="$CODE_CHECKOUT/target/release/teamd service ensure"
}

# The checkout's teamd, built an hour ago, a stub whose teamd service status --json prints the
# status it is given (service_is), else one of both services installed, active and current, and
# logs each call with its TEAM_HOME.
built() {
  mkdir -p "$CODE_CHECKOUT/target/release"
  cat >"$CODE_CHECKOUT/target/release/teamd" <<'SH'
#!/bin/sh
echo "TEAM_HOME=$TEAM_HOME $*" >>"$(dirname "$0")/calls"
if [ -e "$(dirname "$0")/status-fails" ]; then
  echo "teamd: systemctl --user show agent-team-teamd failed: Failed to connect to user scope bus via local transport: No such file or directory" >&2
  exit 1
fi
if [ -e "$(dirname "$0")/status.json" ]; then cat "$(dirname "$0")/status.json"; else
  echo '{"installed":true,"active":true,"main_pid":4242,"since":"2026-12-03T09:00:00Z","unit_current":true,"binary_current":true,"current":true,"door_discord":{"installed":true,"active":true,"main_pid":4343,"since":"2026-12-03T09:00:01Z","unit_current":true,"binary_current":true,"current":true}}'
fi
SH
  chmod +x "$CODE_CHECKOUT/target/release/teamd"
  touch -d '1 hour ago' "$CODE_CHECKOUT/target/release/teamd"
}

# service_is <json>: what the built teamd's service status --json prints, its door_discord one
# installed, active and current unless <json> names it.
service_is() {
  jq -c '{door_discord: {installed: true, active: true, main_pid: 4343, since: "2026-12-03T09:00:01Z",
    unit_current: true, binary_current: true, current: true}} + .' <<<"$1" >"$CODE_CHECKOUT/target/release/status.json"
}

# door_is <json>: as service_is, teamd's service installed, active and current, door-discord's
# <json>.
door_is() {
  service_is "{\"installed\":true,\"active\":true,\"main_pid\":4242,\"since\":\"2026-12-03T09:00:00Z\",\"unit_current\":true,\"binary_current\":true,\"current\":true,\"door_discord\":$1}"
}

pass="PASS teamd: target/release/teamd is not older than its sources, and agent-team-teamd and agent-team-door-discord are active and run their binaries"

@test "the teamd line passes when target/release/teamd is not older than its sources and the service is active and runs it" {
  built
  run_bin -0 team-doctor
  assert_equal "$output" "$pass"
  assert_equal "$(cat "$CODE_CHECKOUT/target/release/calls")" "TEAM_HOME=$TEAM_HOME service status --json"
  # Whatever TEAM_TEAMD names: the line is the code checkout's binary.
  TEAM_TEAMD=/nowhere/teamd run_bin -0 team-doctor
  assert_equal "$output" "$pass"
}

@test "on Linux the teamd line fails when agent-team-teamd is not installed, not active, or runs a binary other than the installed one, naming teamd service ensure" {
  built
  service_is '{"installed":false,"active":false,"main_pid":null,"since":null,"unit_current":false,"binary_current":null,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-teamd is not installed; fix: $ensure"
  service_is '{"installed":true,"active":false,"main_pid":null,"since":null,"unit_current":true,"binary_current":null,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-teamd is not active; fix: $ensure"
  service_is '{"installed":true,"active":true,"main_pid":4242,"since":"2026-12-03T09:00:00Z","unit_current":true,"binary_current":false,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-teamd runs a binary other than target/release/teamd as it is now (pid 4242 since 2026-12-03T09:00:00Z); fix: $ensure"
  touch "$CODE_CHECKOUT/target/release/status-fails"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: cannot read the user service agent-team-teamd: teamd: systemctl --user show agent-team-teamd failed: Failed to connect to user scope bus via local transport: No such file or directory; fix: $ensure"
  # The code checkout under HOME is named by ~, as on a machine.
  mv "$CODE_CHECKOUT" "$HOME/agent-team"
  CODE_CHECKOUT=$HOME/agent-team run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: cannot read the user service agent-team-teamd: teamd: systemctl --user show agent-team-teamd failed: Failed to connect to user scope bus via local transport: No such file or directory; fix: ~/agent-team/target/release/teamd service ensure"
}

@test "the teamd line fails when agent-team-door-discord is not installed, not active, or runs an older binary, naming teamd service ensure" {
  built
  door_is '{"installed":false,"active":false,"main_pid":null,"since":null,"unit_current":false,"binary_current":null,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-door-discord is not installed; fix: $ensure"
  door_is '{"installed":true,"active":false,"main_pid":null,"since":null,"unit_current":true,"binary_current":null,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-door-discord is not active; fix: $ensure"
  door_is '{"installed":true,"active":true,"main_pid":4343,"since":"2026-12-03T09:00:01Z","unit_current":true,"binary_current":false,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-door-discord runs a binary other than target/release/door-discord as it is now (pid 4343 since 2026-12-03T09:00:01Z); fix: $ensure"
  # With the door built, teamd's own failure is said before the door's.
  service_is '{"installed":true,"active":false,"main_pid":null,"since":null,"unit_current":true,"binary_current":null,"current":false,"door_discord":{"installed":false,"active":false}}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-teamd is not active; fix: $ensure"
  # A status that names no door is a teamd older than its sources would print: unknown.
  echo '{"installed":true,"active":true,"main_pid":4242,"since":"2026-12-03T09:00:00Z","unit_current":true,"binary_current":true,"current":true}' \
    >"$CODE_CHECKOUT/target/release/status.json"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-door-discord is unknown: teamd service status --json printed no door_discord; fix: $ensure"
}

@test "the teamd line tells a missing door-discord binary from a door that is down, naming its build, not teamd service ensure" {
  built
  local missing="target/release/door-discord is not built; run cargo build --release --locked --bin door-discord in $CODE_CHECKOUT"
  local door_fix="cd $CODE_CHECKOUT && cargo build --release --locked --bin door-discord"
  local installed
  for installed in true false; do
    door_is "{\"installed\":$installed,\"active\":false,\"main_pid\":null,\"since\":null,\"unit_current\":$installed,\"binary_current\":null,\"binary_missing\":\"$missing\",\"current\":false}"
    run_bin -1 team-doctor
    assert_equal "$output" "FAIL teamd: target/release/door-discord is not built; fix: $door_fix"
  done
  # A door still running a binary that is gone is the same: the build is what mends it.
  door_is "{\"installed\":true,\"active\":true,\"main_pid\":4343,\"since\":\"2026-12-03T09:00:01Z\",\"unit_current\":true,\"binary_current\":null,\"binary_missing\":\"$missing\",\"current\":false}"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/door-discord is not built; fix: $door_fix"
  # With teamd down too, the door's build still comes first: an ensure alone would refuse on the
  # door, and team-bootstrap builds only for a fix that is not the ensure.
  service_is "{\"installed\":true,\"active\":false,\"main_pid\":null,\"since\":null,\"unit_current\":true,\"binary_current\":null,\"current\":false,\"door_discord\":{\"installed\":false,\"active\":false,\"binary_missing\":\"$missing\"}}"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/door-discord is not built; fix: $door_fix"
}

@test "on macOS the teamd line reads agent-team-teamd's LaunchAgent as on Linux" {
  built
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  assert_equal "$output" "$pass"
  assert_equal "$(cat "$CODE_CHECKOUT/target/release/calls")" "TEAM_HOME=$TEAM_HOME service status --json"
  service_is '{"installed":false,"active":false,"main_pid":null,"since":null,"unit_current":false,"binary_current":null,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-teamd is not installed; fix: $ensure"
  service_is '{"installed":true,"active":false,"main_pid":null,"since":null,"unit_current":true,"binary_current":null,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-teamd is not active; fix: $ensure"
}

@test "the teamd line fails when the installed unit has no watchdog, naming teamd service ensure, and passes with one or where the manager keeps none" {
  built
  service_is '{"installed":true,"active":true,"main_pid":4242,"since":"2026-12-03T09:00:00Z","unit_current":false,"binary_current":true,"current":false,"watchdog_seconds":0}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-teamd has no watchdog, so a teamd whose heartbeat stalls is never restarted; fix: $ensure"
  local watchdog
  for watchdog in 900 null; do
    service_is "{\"installed\":true,\"active\":true,\"main_pid\":4242,\"since\":\"2026-12-03T09:00:00Z\",\"unit_current\":true,\"binary_current\":true,\"current\":true,\"watchdog_seconds\":$watchdog}"
    run_bin -0 team-doctor
    assert_equal "$output" "$pass"
  done
}

@test "the teamd line fails when either service's unit is not the checkout's or is newer than its process, naming teamd service ensure" {
  built
  local stale="has a unit that is not this checkout's, is newer than its process, is not the one systemd loaded or enabled, or, on macOS, is not the one launchd loaded"
  service_is '{"installed":true,"active":true,"main_pid":4242,"since":"2026-12-03T09:00:00Z","unit_current":false,"binary_current":true,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-teamd $stale; fix: $ensure"
  door_is '{"installed":true,"active":true,"main_pid":4343,"since":"2026-12-03T09:00:01Z","unit_current":false,"binary_current":true,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: the user service agent-team-door-discord $stale; fix: $ensure"
}

@test "a stale teamd fails on its build alone, reading no service" {
  built
  touch -d '30 minutes ago' "$CODE_CHECKOUT/Cargo.lock"
  service_is '{"installed":false,"active":false,"main_pid":null,"since":null,"unit_current":false,"binary_current":null,"current":false}'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is older than Cargo.lock; fix: $fix"
  [[ ! -e $CODE_CHECKOUT/target/release/calls ]]
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while a bare touch writes the real one.
# bats test_tags=wall-clock
@test "the teamd line fails on a missing or stale binary, naming the build command, and builds nothing" {
  stub_command cargo
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is not built; fix: $fix"
  built
  touch "$CODE_CHECKOUT/Cargo.lock"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is older than Cargo.lock; fix: $fix"
  touch -d '3 hours ago' "$CODE_CHECKOUT/Cargo.lock"
  touch "$CODE_CHECKOUT/crates/teamd/src/main.rs"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is older than crates/teamd/src/main.rs; fix: $fix"
  assert_equal "$(stub_calls cargo)" ""
  # The code checkout under HOME is named by ~, as on a machine.
  mv "$CODE_CHECKOUT" "$HOME/agent-team"
  CODE_CHECKOUT=$HOME/agent-team run_bin -1 team-doctor
  assert_equal "$output" "FAIL teamd: target/release/teamd is older than crates/teamd/src/main.rs; fix: cd ~/agent-team && cargo build --release --locked --bin teamd"
}

@test "the teamd line is skipped without a rust-toolchain.toml" {
  rm "$CODE_CHECKOUT/rust-toolchain.toml"
  run_bin -0 team-doctor
  assert_equal "$output" ""
}
