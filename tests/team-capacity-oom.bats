#!/usr/bin/env bats
# team-capacity's OOM priority: every process in agent-team.slice runs at oom_score_adj 1000,
# raised by each place, written by install into the gate daemon's drop-in, and warned about by
# check while one runs lower. Fake processes and fake oom_score_adj files under TEAM_CGROUP_ROOT.

load helpers/common

UNITS=''

setup() {
  sandbox
  login_off_checkout
  fake_service_managers
  fake_placement
  stub_command uname no-mistakes
  stub_reply uname Linux
  stub_reply no-mistakes "daemon restarted"
  user_controllers cpu memory pids
  UNITS=$HOME/.config/systemd/user
  mkdir -p "$UNITS"
  stub_script claude <<'EOF'
case $* in
  'agents --json') cat "$STUB_FIXTURES/agents.json" 2>/dev/null || echo '[]' ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

# The live sessions claude agents --json lists: each argument one "<id> <name> <pid>".
sessions() {
  local spec id name pid
  for spec; do
    read -r id name pid <<<"$spec"
    jq -cn --arg id "$id" --arg name "$name" --argjson pid "$pid" \
      '{id: $id, name: $name, pid: $pid, cwd: "/w", kind: "background", sessionId: "\($id)-1111-4222-8333-444455556666", status: "idle"}'
  done | jq -s . >"$STUB_FIXTURES/agents.json"
}

# A session's process tree as the claude daemon makes it: the daemon (pid 10), the pty host
# <pid - 1>, the session <pid>, its shell <pid + 1> and that shell's child <pid + 2>, all in the
# Konsole tab's scope: session_tree <pid>
session_tree() {
  local pid=$1
  [[ -d $TEAM_CGROUP_ROOT/proc/10 ]] || fake_process 10 1 - claude daemon run
  fake_process $((pid - 1)) 10 - claude bg-pty-host --bg-pty-host /tmp/cc-daemon/pty.sock 200 50 -- claude
  fake_process "$pid" $((pid - 1)) - claude bg-spare --bg-spare /tmp/cc-daemon/claim.sock
  fake_process $((pid + 1)) "$pid" - bash -c 'tests/run'
  fake_process $((pid + 2)) $((pid + 1)) - sleep 30
}

# Give each fake process <pid>... an oom_score_adj of <value>: oom_set <value> <pid>...
oom_set() {
  local value=$1 pid
  shift
  for pid; do echo "$value" >"$TEAM_CGROUP_ROOT/proc/$pid/oom_score_adj"; done
}

# The oom_score_adj of the fake process <pid>.
oom_of() {
  cat "$TEAM_CGROUP_ROOT/proc/$1/oom_score_adj"
}

# A process already in the team's slice (a heavy run's scope) as <pid>, at 200 unless given.
in_slice() {
  fake_process "$1" 100 "$(user_cgroup agent-team-T7-heavy.scope agent-team-T7.slice)" tests/run
  oom_set "${2:-200}" "$1"
}

# The gate's daemon unit, inactive: gate_unit <hash>
gate_unit() {
  local unit=no-mistakes-daemon-$1.service state=$HOME/.fake-systemd
  mkdir -p "$state"
  printf '%s\n' '[Unit]' 'Description=no-mistakes background daemon' '[Service]' \
    "ExecStart=$HOME/.no-mistakes/bin/no-mistakes daemon run --root $HOME/.no-mistakes" >"$UNITS/$unit"
  echo inactive >"$state/$unit.ActiveState"
  user_cgroup "$unit" >"$state/$unit.ControlGroup"
}

# A machine: a session at pid 100 not yet in its scope (the daemon, its pty host, itself and two
# descendants, each at 200), the coordinator's and Daniel's processes outside the slice at 200,
# and in the slice one at 200 (300), one at 1000 (301) and one between (302 at 500).
machine() {
  session_tree 100
  sessions "4f2a9c1e T8-builder 100"
  fake_process 400 1 - coordinator
  fake_process 401 1 - firefox
  oom_set 200 10 99 100 101 102 400 401
  in_slice 300 200
  in_slice 301 1000
  in_slice 302 500
}

@test "place <id> raises the placed session's processes and every process already in the slice to 1000, and leaves the ones at 1000 and outside the slice" {
  machine
  run_bin -0 --separate-stderr team-capacity place 4f2a9c1e
  assert_equal "$output" "placed T8-builder 4f2a9c1e in agent-team-T8-4f2a9c1e.scope (4 processes)
raised 6 team process(es) to OOM priority 1000"
  assert_equal "$stderr" ""
  for pid in 99 100 101 102 300 302; do assert_equal "$(oom_of $pid)" 1000; done
  assert_equal "$(oom_of 301)" 1000
  for pid in 10 400 401; do assert_equal "$(oom_of $pid)" 200; done

  # A second run has nothing to raise and says nothing of it.
  run_bin -0 team-capacity place 4f2a9c1e
  assert_equal "$output" "left T8-builder 4f2a9c1e: already in agent-team-T8-4f2a9c1e.scope"
}

@test "place with no ids raises the slice too, and says so without --quiet" {
  machine
  run_bin -0 team-capacity place
  assert_equal "$output" "placed T8-builder 4f2a9c1e in agent-team-T8-4f2a9c1e.scope (4 processes)
raised 6 team process(es) to OOM priority 1000"
  for pid in 99 100 101 102 300 302; do assert_equal "$(oom_of $pid)" 1000; done
  assert_equal "$(oom_of 400)" 200
}

@test "place --quiet raises the slice and says nothing of it" {
  machine
  run_bin -0 team-capacity place 4f2a9c1e
  # A process joins the slice, below 1000, as one a restarted session starts does.
  in_slice 303 200
  run_bin -0 --separate-stderr team-capacity place --quiet
  assert_equal "$output$stderr" ""
  assert_equal "$(oom_of 303)" 1000
  assert_equal "$(oom_of 400)" 200
}

@test "a process whose oom_score_adj is gone is skipped silently, and a refused write is one stderr line while place exits as its placement says" {
  [[ $(id -u) != 0 ]] || skip "root writes a mode 444 file"
  machine
  in_slice 303 200
  in_slice 304 200
  rm "$TEAM_CGROUP_ROOT/proc/303/oom_score_adj"
  chmod 444 "$TEAM_CGROUP_ROOT/proc/304/oom_score_adj"
  run_bin -0 --separate-stderr team-capacity place 4f2a9c1e
  assert_equal "$output" "placed T8-builder 4f2a9c1e in agent-team-T8-4f2a9c1e.scope (4 processes)
raised 6 team process(es) to OOM priority 1000"
  assert_equal "$stderr" "team-capacity: could not raise the OOM priority of 304: Permission denied"
  assert_equal "$(oom_of 304)" 200
  [[ ! -e $TEAM_CGROUP_ROOT/proc/303/oom_score_adj ]]

  # A failed placement still sweeps, and still exits 1 for the placement alone.
  sessions "b1b2c3d4 T8-builder 900"
  TEAM_CAPACITY_PLACE_SECONDS=0 run_bin -1 --separate-stderr team-capacity place b1b2c3d4
  assert_contains "$stderr" "team-capacity: could not place"
}

@test "place changes no priority on macOS" {
  as_macos
  machine
  run_bin -0 --separate-stderr team-capacity place
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: no cgroups on macOS: no session is placed"
  assert_equal "$(oom_of 300)" 200
}

@test "install writes OOMScoreAdjust=1000 after the drop-in's Slice= line, with and without the worker login's environment" {
  worker_login_off
  gate_unit 0000aaaa
  run_bin -0 team-capacity install
  assert_equal "$(cat "$UNITS/no-mistakes-daemon-0000aaaa.service.d/agent-team.conf")" "# team-capacity install: every gate run in the team's slice.
[Service]
Slice=agent-team.slice
OOMScoreAdjust=1000"

  worker_login_on
  run_bin -0 team-capacity install
  assert_equal "$(cat "$UNITS/no-mistakes-daemon-0000aaaa.service.d/agent-team.conf")" "# team-capacity install: every gate run in the team's slice.
[Service]
Slice=agent-team.slice
OOMScoreAdjust=1000
Environment=\"GH_CONFIG_DIR=$HOME/.config/agent-team/gh-worker\" \"GH_TOKEN=\" \"GITHUB_TOKEN=\""
}

@test "check warns while a team process runs below 1000, naming how many and the lowest, and not once place has raised them" {
  machine
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -r '.problems[] | select(.reason | test("OOM")) | "\(.verdict) \(.reason) | \(.fix)"' <<<"$output")" \
    "WARN 2 team process(es) in agent-team.slice run below the team's OOM priority 1000 (the lowest at 200) | team-capacity place"

  # A placed session's processes count once they are in the slice.
  run_bin -0 team-capacity place 4f2a9c1e
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -r '[.problems[] | select(.reason | test("OOM"))] | length' <<<"$output")" 0
  [[ $(jq -r .reason <<<"$output") != *OOM* ]]
}

@test "check counts only the slice's processes, the lowest wins, and a process with no oom_score_adj is not counted" {
  machine
  oom_set 1000 300
  rm "$TEAM_CGROUP_ROOT/proc/302/oom_score_adj"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -r '[.problems[] | select(.reason | test("OOM")) | .reason] | length' <<<"$output")" 0
  in_slice 303 700
  in_slice 304 400
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -r '.problems[] | select(.reason | test("OOM")) | .reason' <<<"$output")" \
    "2 team process(es) in agent-team.slice run below the team's OOM priority 1000 (the lowest at 400)"
}

@test "check adds no OOM line on macOS" {
  as_macos
  machine
  run_bin -0 team-capacity check --json
  [[ $output != *OOM* ]]
}
