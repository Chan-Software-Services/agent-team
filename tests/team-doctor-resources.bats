#!/usr/bin/env bats
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the resources line, whether this machine can hold the team's work in its slice, as
# team-capacity check says it.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  tools_at arch
  fake_placement
}

UNITS_STATE=
# The level's words on doctor_machine's machine: manual full with no record, 30.6 GiB less the
# others' 8 and 4 kept free for them, and 12 cores less their 1 and 1 kept free; then the load,
# the sandbox's 6 on 12 cores.
ROOM="manual, full (90%): 18.6 GiB and 10.0 cores for the team; 0.0 GiB reserved"
LEVEL="$ROOM; load 0.5 per core"
# The macOS backend's words, what holds and what does not.
MACOS="macOS backend, admission and stow only: no cgroups, so no hard CPU or memory limit holds the team's sessions, heavy runs or gate; the team's containers' CPU is held with docker update, and their memory within Docker Desktop's VM"

# The gate's daemon unit, as no-mistakes writes it, active in <cgroup>: gate_daemon <hash> <cgroup>
gate_daemon() {
  local unit=no-mistakes-daemon-$1.service
  UNITS_STATE=$HOME/.fake-systemd
  printf '%s\n' '[Unit]' 'Description=no-mistakes background daemon' '[Service]' 'ExecStart=no-mistakes daemon run' \
    >"$HOME/.config/systemd/user/$unit"
  touch "$UNITS_STATE/$unit.active"
  echo active >"$UNITS_STATE/$unit.ActiveState"
  echo "$2" >"$UNITS_STATE/$unit.ControlGroup"
}

# The live sessions the doctor's claude stub lists: each argument "<id> <name> <pid>".
sessions() {
  local spec id name pid
  for spec; do
    read -r id name pid <<<"$spec"
    jq -cn --arg id "$id" --arg name "$name" --argjson pid "$pid" '{pid: $pid, id: $id, name: $name, status: "idle"}'
  done | jq -s . >"$STUB_FIXTURES/agents.json"
}

@test "the resources line passes with the slice installed and every live team session in its task's slice" {
  only_checks 247-resources.sh
  fake_process 100 99 "$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)" claude
  fake_process 200 199 "$(user_cgroup agent-team-T9-b1b2c3d4.scope agent-team-T9.slice)" claude
  fake_process 300 1 "$(user_cgroup agent-lead-c0ffee00.scope agent-lead.slice)" claude
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-planner 200" "c0ffee00 coordinator 300" "d1b2c3d4 T11-builder 500"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "PASS resources: $LEVEL; systemd backend: agent-team.slice holds the team, 2 live team sessions in it"
  run_bin -0 --separate-stderr team-doctor --json
  assert_equal "$(jq -c '.[] | select(.check == "resources") | [.verdict, .fix]' <<<"$output")" '["PASS",""]'
}

@test "the resources line warns on a slice not installed, a gate daemon without its drop-in or outside the slice, and a team session outside its slice" {
  only_checks 247-resources.sh
  rm "$HOME/.config/systemd/user/agent-team.slice"
  gate_daemon 60757c3c "$(user_cgroup no-mistakes-daemon-60757c3c.service)"
  fake_process 100 1 - claude
  sessions "a1b2c3d4 T7-builder 100"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; agent-team.slice is not installed; the gate's daemon no-mistakes-daemon-60757c3c.service has no drop-in putting it in agent-team.slice; T7-builder a1b2c3d4 runs outside agent-team-T7.slice; fix: team-capacity install (Daniel's yes); team-capacity place"

  # Installed, with the daemon running a pipeline so its restart waits, and the session placed.
  stub_command no-mistakes
  stub_reply no-mistakes "Error: 1 pipeline run is active" 1
  run_bin -0 team-capacity install
  run_bin -0 team-capacity place
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; the gate's daemon no-mistakes-daemon-60757c3c.service still runs outside agent-team.slice, its restart waiting; fix: team-capacity install once no gate runs"

  # Restarted into the slice.
  user_cgroup no-mistakes-daemon-60757c3c.service agent-team.slice >"$UNITS_STATE/no-mistakes-daemon-60757c3c.service.ControlGroup"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "PASS resources: $LEVEL; systemd backend: agent-team.slice holds the team, 1 live team session in it"
}

@test "the resources line warns when the session list cannot be read" {
  only_checks 247-resources.sh
  echo "not json" >"$STUB_FIXTURES/agents.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; cannot read the live session list (claude agents --json), so no session's placement was checked; fix: run team-doctor again"
}

@test "the resources line fails when the user manager does not answer or does not delegate cpu and memory, since the level's limits need them" {
  only_checks 247-resources.sh
  user_controllers memory pids
  run_bin -1 team-doctor
  assert_equal "$(line_of resources)" "FAIL resources: $LEVEL; the user manager's cgroup does not delegate the cpu and memory controllers (cgroup.controllers: memory pids), so the team's slice cannot measure or limit its work; fix: Daniel delegates them (Delegate=cpu memory pids in a drop-in for user@.service, which needs sudo), then logs in again"
  rm "$TEAM_CGROUP_ROOT/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.controllers"
  run_bin -1 team-doctor
  assert_contains "$(line_of resources)" "FAIL resources: $LEVEL; the user manager's cgroup does not delegate the cpu and memory controllers (cgroup.controllers: none)"

  user_controllers cpu memory pids
  touch "$HOME/.fake-systemd/down"
  run_bin -1 team-doctor
  assert_equal "$(line_of resources)" "FAIL resources: $LEVEL; the user's systemd does not answer (systemctl --user: Failed to connect to user scope bus via local transport: No such file or directory), so no work goes in the team's slice and the level's limits hold nothing; fix: log in so the user's systemd runs, then run team-doctor again"
}

@test "the resources line warns while capacity.json sets no base_cores, and names the keys the machine's figures replace" {
  only_checks 247-resources.sh
  # shellcheck disable=SC2088 # the doctor writes the path with a literal ~
  local file="$HOME/.config/agent-team/capacity.json" shown='~/.config/agent-team/capacity.json'
  local unset="capacity.json sets no base_cores, so this machine has no CPU base: its CPU budget follows full_share and reserve_cores as before"
  local default="without a reserve_ key automatic mode's pick takes its default"
  rm "$file"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; $unset; fix: Daniel sets base_cores in $shown, as sops/resources.md says"

  # With base_cores alone, full_share still sizes memory and reserve_gib is read.
  echo '{"base_cores": 10, "ceiling_cores": 12, "full_share": 0.9, "reserve_cores": 1, "reserve_gib": 4}' >"$file"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; capacity.json's reserve_cores is no longer read for the budget, which the machine's own figures fix (automatic mode's pick still reads it); fix: Daniel removes reserve_cores from $shown; $default"

  echo '{"base_cores": 10, "ceiling_cores": 12, "memory_gib": 16, "full_share": 0.9, "reserve_cores": 1, "reserve_gib": 4}' >"$file"
  run_bin -0 team-doctor
  assert_contains "$(line_of resources)" "; capacity.json's full_share, reserve_cores and reserve_gib are no longer read for the budget, which the machine's own figures fix (automatic mode's pick still reads reserve_cores and reserve_gib); fix: Daniel removes full_share, reserve_cores and reserve_gib from $shown; $default"

  echo '{"base_cores": 10, "ceiling_cores": 12, "memory_gib": 16, "full_share": 0.9}' >"$file"
  run_bin -0 team-doctor
  assert_contains "$(line_of resources)" "; capacity.json's full_share is no longer read for the budget, which the machine's own figures fix; fix: Daniel removes full_share from $shown"
}

@test "the resources line shows the recorded level, and warns when the slice's CPU quota or the limits applied are not the level's" {
  only_checks 247-resources.sh
  echo '{"ts":"2026-11-01T14:05:00Z","mode":"manual","level":"minor","by":"Daniel","machine":"home-pc"}' >"$TEAM_HOME/level.jsonl"
  level_applied manual minor 360
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "PASS resources: manual, minor (30%): 9.2 GiB and 3.6 cores for the team; 0.0 GiB reserved; load 0.5 per core; systemd backend: agent-team.slice holds the team, 0 live team sessions in it"

  # A reboot or a reset slice drops the runtime quota.
  echo infinity >"$HOME/.fake-systemd/agent-team.slice.CPUQuotaPerSecUSec"
  run_bin -0 team-doctor
  assert_contains "$(line_of resources)" "; agent-team.slice's CPU quota is none, not the level's 360%; fix: team-level apply"
  echo 500ms >"$HOME/.fake-systemd/agent-team.slice.CPUQuotaPerSecUSec"
  run_bin -0 team-doctor
  assert_contains "$(line_of resources)" "; agent-team.slice's CPU quota is 50%, not the level's 360%; fix: team-level apply"

  # A level recorded elsewhere (a handoff's) and never applied here, or never applied at all.
  level_applied manual full 1000
  run_bin -0 team-doctor
  assert_contains "$(line_of resources)" "; the limits applied are manual full's, not the recorded manual minor's; fix: team-level apply"
  rm "$HOME/.local/state/agent-team/level/applied.json"
  run_bin -0 team-doctor
  assert_contains "$(line_of resources)" "; the level's limits were never applied on this machine; fix: team-level apply"
}

@test "the resources line passes with full cores, saying since when in Daniel's zone, and warns when the load cannot be read" {
  only_checks 247-resources.sh
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl at
  local backend="systemd backend: agent-team.slice holds the team, 0 live team sessions in it"
  # The load file and the stored readings: 24 on 12 cores, 2 per core, over the figure of 1.5.
  echo '0 24.00 0 1/200 4242' >"$TEAM_LOADAVG"
  jq -c '.load = {five: 24, cpus: 12}' "$file" >"$file.new"
  mv "$file.new" "$file"
  at=$(head -n 1 "$file" | jq -r .at)
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "PASS resources: $ROOM; load 2 per core, full since $(TZ=Pacific/Kiritimati date -d "$at" +%H:%M), so new work waits; $backend"

  rm "$TEAM_LOADAVG"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $ROOM; load unreadable; the load average could not be read ($TEAM_LOADAVG cannot be read), so new work is admitted by memory alone; fix: team-capacity load says why"
}

@test "the resources line fails on a level record or capacity.json that is malformed, naming it" {
  only_checks 247-resources.sh
  echo '{"mode": "manual", "level": "half"}' >"$TEAM_HOME/level.jsonl"
  run_bin -1 team-doctor
  assert_equal "$(line_of resources)" "FAIL resources: $TEAM_HOME/level.jsonl has lines that are not level records ({ts, mode, level, by, machine}): line 1; fix: fix or remove them, then run it again"
  rm "$TEAM_HOME/level.jsonl"
  echo '{"full_share": 2}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of resources)" "FAIL resources: $HOME/.config/agent-team/capacity.json: full_share must be a number above 0 and at most 1, not 2; fix: fix or remove ~/.config/agent-team/capacity.json, then run team-doctor again"
}

@test "on macOS the resources line passes naming the macOS backend, what it holds and what it does not" {
  only_checks 247-resources.sh
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "PASS resources: $LEVEL; $MACOS"
}

@test "the resources line warns on the lease holder with no reading of the last 15 minutes, naming the heartbeat's log, or its enable when it is off" {
  only_checks 247-resources.sh
  rm "$HOME/.local/state/agent-team/capacity/readings.jsonl"
  capacity_reading 20
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; no reading of the machine's load in the last 15 minutes, though this machine holds the lease, whose heartbeat takes one every 5; fix: the capacity step's lines in ~/.local/state/agent-team/heartbeat.log say why it takes none"
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  run_bin -1 team-doctor
  assert_contains "$(line_of resources)" "; fix: team-timers enable"
  # A reading of the last 15 minutes passes.
  capacity_reading 5
  "$CODE_CHECKOUT/bin/team-timers" enable >/dev/null
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "PASS resources: $LEVEL; systemd backend: agent-team.slice holds the team, 0 live team sessions in it"
}

@test "the resources line warns on each leftover of the task slots, which levels replaced, on Linux and macOS, and there is no slots line" {
  only_checks 247-resources.sh
  local config=$HOME/.config/agent-team state=$HOME/.local/state/agent-team
  local why="no longer read: levels replaced the task slots"
  mkdir -p "$state"
  echo '{"cap": 10}' >"$config/slots.json"
  # The whole doctor, since "no slots line" reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; ~/.config/agent-team/slots.json is $why; fix: rm -r ~/.config/agent-team/slots.json"
  assert_equal "$(line_of slots)" ""
  rm "$config/slots.json"
  mkdir "$state/slots"
  echo '{}' >"$state/slots/readings.jsonl"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; ~/.local/state/agent-team/slots is $why; fix: rm -r ~/.local/state/agent-team/slots"
  rm -r "${state:?}/slots"
  : >"$state/slots.lock"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; ~/.local/state/agent-team/slots.lock is $why; fix: rm -r ~/.local/state/agent-team/slots.lock"
  echo '{"cap": 10}' >"$config/slots.json"
  mkdir "$state/slots"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; ~/.config/agent-team/slots.json, ~/.local/state/agent-team/slots and ~/.local/state/agent-team/slots.lock are $why; fix: rm -r ~/.config/agent-team/slots.json ~/.local/state/agent-team/slots ~/.local/state/agent-team/slots.lock"
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "WARN resources: $LEVEL; ~/.config/agent-team/slots.json, ~/.local/state/agent-team/slots and ~/.local/state/agent-team/slots.lock are $why; fix: rm -r ~/.config/agent-team/slots.json ~/.local/state/agent-team/slots ~/.local/state/agent-team/slots.lock"
  rm -r "${config:?}/slots.json" "${state:?}/slots" "${state:?}/slots.lock"
  run_bin -0 team-doctor
  assert_equal "$(line_of resources)" "PASS resources: $LEVEL; $MACOS"
}

@test "the resources line fails on a team-capacity check that prints no JSON, and the checks after it still run" {
  rm "$CODE_CHECKOUT/bin/team-capacity"
  ln "$(shared not-json-capacity <<EOS
#!/usr/bin/env bash
if [[ \$1 == check ]]; then echo 'not json'; exit 0; fi
exec "$REPO_ROOT/bin/team-capacity" "\$@"
EOS
)" "$CODE_CHECKOUT/bin/team-capacity"
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-11-03T00:00:00Z"}' >"$HOME/.local/state/agent-team/offline"
  run_bin -1 team-doctor
  assert_equal "$(line_of resources)" "FAIL resources: team-capacity check printed no JSON verdict; fix: run team-capacity check --json and fix what it names, then run team-doctor again"
  [[ $(line_of offline) == "WARN offline: offline since 2026-11-03T00:00:00Z"* ]]
}
