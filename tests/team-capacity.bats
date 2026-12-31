#!/usr/bin/env bats
# team-capacity: the team's systemd user slice and the gate's place in it (install), every live
# team session held in a scope under its task's slice (place), and what the doctor's resources
# line reads (check). Every test runs on the sandbox's stubs: systemctl as fake_service_managers
# makes it, busctl as fake_placement makes it, and the processes and cgroups under
# TEAM_CGROUP_ROOT, never the machine's own.

load helpers/common

# The unit directory, and the directory of the readings, the kept state and the cost samples.
UNITS='' STATE_DIR=''

# A sleeper a test started, killed on every path, so a failed test never leaves it holding
# bats' output open.
teardown() {
  [[ ! -f $BATS_TEST_TMPDIR/sleepers ]] || xargs kill <"$BATS_TEST_TMPDIR/sleepers" 2>/dev/null || true
}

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
  STATE_DIR=$HOME/.local/state/agent-team/capacity
  mkdir -p "$UNITS"
  week_reading 10
  stub_script claude <<'EOF'
case $* in
  'agents --json') cat "$STUB_FIXTURES/agents.json" 2>/dev/null || echo '[]' ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

# A capacity.json that sets the CPU base, so check has nothing to say of one.
base_set() {
  mkdir -p "$HOME/.config/agent-team"
  echo '{"base_cores": 9}' >"$HOME/.config/agent-team/capacity.json"
}

# The gate's daemon unit, as no-mistakes writes it, <state> active or inactive, in <cgroup>
# (default app.slice's service): gate_daemon <hash> <state> [<cgroup>]
gate_daemon() {
  local unit=no-mistakes-daemon-$1.service state=$HOME/.fake-systemd
  mkdir -p "$state"
  printf '%s\n' '[Unit]' 'Description=no-mistakes background daemon' '[Service]' \
    "ExecStart=$HOME/.no-mistakes/bin/no-mistakes daemon run --root $HOME/.no-mistakes" >"$UNITS/$unit"
  if [[ $2 == active ]]; then
    touch "$state/$unit.active"
    echo active >"$state/$unit.ActiveState"
  else
    rm -f "$state/$unit.active"
    echo inactive >"$state/$unit.ActiveState"
  fi
  echo "${3:-$(user_cgroup "$unit")}" >"$state/$unit.ControlGroup"
}

# The live sessions claude agents --json lists: each argument one "<id> <name> <pid>" (name - for
# an unnamed one, pid - for one listed with no pid yet).
sessions() {
  local spec id name pid
  for spec; do
    read -r id name pid <<<"$spec"
    jq -cn --arg id "$id" --arg name "$name" --arg pid "$pid" '(if $pid == "-" then {} else {pid: ($pid | tonumber)} end)
      + {id: $id, cwd: "/w", kind: "background", sessionId: "\($id)-1111-4222-8333-444455556666", status: "idle"}
      + (if $name == "-" then {} else {name: $name} end)'
  done | jq -s . >"$STUB_FIXTURES/agents.json"
}

# Keep the list sessions last wrote as the one the claude stub serves on its <n>th call: the
# stub serves agents-<n>.json on its nth call while there is one, else agents.json: list_in_turn <n>
list_in_turn() {
  mv "$STUB_FIXTURES/agents.json" "$STUB_FIXTURES/agents-$1.json"
  stub_script claude <<'EOF'
n=$(($(cat "$STUB_FIXTURES/agents.calls" 2>/dev/null || echo 0) + 1))
echo "$n" >"$STUB_FIXTURES/agents.calls"
if [[ -f $STUB_FIXTURES/agents-$n.json ]]; then cat "$STUB_FIXTURES/agents-$n.json"; else cat "$STUB_FIXTURES/agents.json"; fi
EOF
}

# A session's process tree as the claude daemon makes it: the daemon (pid 10), the session's pty
# host <pid - 1>, the session <pid> and its children <pid + 1> (a shell) and <pid + 2> (its child),
# all in the Konsole tab's scope the daemon was started from: session_tree <pid>
session_tree() {
  local pid=$1
  [[ -d $TEAM_CGROUP_ROOT/proc/10 ]] || fake_process 10 1 - claude daemon run
  fake_process $((pid - 1)) 10 - claude bg-pty-host --bg-pty-host /tmp/cc-daemon/pty.sock 200 50 -- claude
  fake_process "$pid" $((pid - 1)) - claude bg-spare --bg-spare /tmp/cc-daemon/claim.sock
  fake_process $((pid + 1)) "$pid" - bash -c 'tests/run'
  fake_process $((pid + 2)) $((pid + 1)) - sleep 30
}

# The PIDs each StartTransientUnit call adopted, with its scope and slice, one call per line:
# "<scope> <slice> <pid>..."
placements() {
  stub_calls busctl | jq -r 'select(.[5] == "StartTransientUnit") | . as $c
    | ($c | index("PIDs")) as $p | ($c | index("Slice")) as $s
    | [$c[7], $c[$s + 2]] + $c[$p + 3:$p + 3 + ($c[$p + 2] | tonumber)] | join(" ")'
}

# full_cores: the load file reading 2 per core on the sandbox's 12 cores, over load_per_core's 1.5.
full_cores() {
  load_file '0 24.00 0 1/200 4242'
}

CORES_FULL="the machine's cores are full: load 24 on 12 cores over 5 minutes, 2 per core, and new work waits at 1.5 or more"

# waits <role> [<task>]: admit refuses that session for the CPU, printing no id.
waits() {
  run_bin -75 --separate-stderr team-capacity admit --kind "session:$1" ${2:+--task "$2"}
  assert_equal "$output|$stderr" "|no room for session:$1: $CORES_FULL; room comes when the running work eases"
}

# goes <kind> [<task>]: admit --dry-run finds room for it.
goes() {
  run_bin -0 team-capacity admit --kind "$1" ${2:+--task "$2"} --dry-run
  assert_contains "$output" "room for $1 at full (90%): "
}

# week_holds <used> <said> [<reserve>]: with the week at <used>%, admit and its dry run refuse a
# builder, saying <said>% and the <reserve> (95 unless given), and print no id.
week_holds() {
  local dry
  week_reading "$1" 0 "$RESETS"
  for dry in '' --dry-run; do
    run_bin -75 --separate-stderr team-capacity admit --kind session:builder ${dry:+"$dry"}
    assert_equal "$output|$stderr" \
      "|no room for session:builder: the week is at $2%, at its ${3:-95}% reserve; it resets $RESET"
  done
}

# week_unknown <why>: admit and its dry run each admit a builder, saying <why> in one stderr line.
week_unknown() {
  local dry
  for dry in --dry-run ''; do
    run_bin -0 --separate-stderr team-capacity admit --kind session:builder ${dry:+"$dry"}
    assert_equal "$stderr" "team-capacity: $1, so its reserve is not held"
    assert_contains "$output" "session:builder at full (90%): "
  done
}

# Status's present allowance, within 0.06 of <core-hours>: the clock runs on between the record and
# the look, 0.06 being most of a minute at a base of 4.
assert_left() {
  run_bin -0 --separate-stderr team-capacity status --json
  jq -e --argjson want "$1" '(.allowance.left - $want) | fabs < 0.06' <<<"$output" >/dev/null ||
    {
      echo "left is $(jq -c .allowance <<<"$output"), not $1"
      return 1
    }
}

# Status's present allowance, the kept record's less <core-hours> within 0.06, then its record kept
# in that one's place, as the level step keeps it: assert_charged <core-hours>
assert_charged() {
  local record="$HOME/.local/state/agent-team/level/allowance.json" was
  was=$(jq .left "$record")
  run_bin -0 --separate-stderr team-capacity status --json
  jq -e --argjson was "$was" --argjson want "$1" '($was - .allowance.left - $want) | fabs < 0.06' \
    <<<"$output" >/dev/null ||
    {
      echo "left went from $was to $(jq -c .allowance <<<"$output"), not down $1"
      return 1
    }
  jq -c .allowance.record <<<"$output" >"$record"
}

# assert_limited <true|false> <host_readings' arguments>...
assert_limited() {
  local want=$1
  shift
  host_readings "$@"
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$*: $(jq '.allowance.limited != null' <<<"$output")" "$*: $want"
}

# Limited by the stored readings again, from a record lifted <hours> ago whose lift took <quiet>
# seconds: prints the new record's shrink, its quiet, and whether it shrank.
limited_again() {
  allowance_record 5 60 '{}' ".shrink = 0.75
    | .episode = {quiet: $2, lifted: (now - $1 * 3600 | floor | todate), shrunk: true, says: \"seen\"}"
  host_readings 0:2:1:300
  run_bin -0 --separate-stderr team-capacity status --json
  jq -r '.allowance | "\(.limited != null) \(.of) \(.record.episode.quiet) \(.record.episode.shrunk)"' <<<"$output"
}

# base_refuses <why>: admit refuses a builder, saying <why>. A use a little under 2.7 or 3 cores
# reads as that figure: a second more between two readings lowers the mean.
base_refuses() {
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder
  assert_equal "$output|$(sed -E 's/ 2\.6[89] cores/ 2.7 cores/; s/ 2\.9[6-9] cores/ 3 cores/' <<<"$stderr")" \
    "|no room for session:builder: $1"
}

# waited_says: what load --json says of the longest wait for allowance, or "none".
waited_says() {
  run_bin -0 --separate-stderr team-capacity load --json
  jq -r '.allowance_wait.says // "none"' <<<"$output"
}

NOTHING_TO_DO="agent-team.slice, agent-lead.slice, agent.slice and the drop-ins are installed, and the gate's daemon runs in agent-team.slice: nothing to do"
LEAD_RESTART="a coordinator or assistant already running is protected in full only once it is started again"
TEAMD_OUTSIDE="teamd runs outside agent-lead.slice, which counts for it from its next restart"

# teamd_unit [<slice>]: teamd's unit is installed and runs, in <slice> (app.slice).
teamd_unit() {
  mkdir -p "$UNITS"
  : >"$UNITS/agent-team-teamd.service"
  user_unit_shows agent-team-teamd.service ActiveState active
  user_unit_shows agent-team-teamd.service ControlGroup "$(user_cgroup agent-team-teamd.service ${1:+"$1"})"
}

# cgroup_file <unit or slice path> <file> <value>: <file> of the cgroup at <path> holds <value>.
cgroup_file() {
  mkdir -p "$TEAM_CGROUP_ROOT/sys/fs/cgroup$1"
  printf '%s\n' "$3" >"$TEAM_CGROUP_ROOT/sys/fs/cgroup$1/$2"
}

# check_says <verdict> <reason> <fix>: check --json's problems are that one, or none with PASS.
check_says() {
  local want='[]'
  [[ $1 == PASS ]] || want=$(jq -cn --arg v "$1" --arg r "$2" --arg f "$3" '[[$v, $r, $f]]')
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c '[.problems[] | [.verdict, .reason, .fix]]' <<<"$output")" "$want"
}

INSTALL_FIX="team-capacity install (Daniel's yes)"

@test "a malformed command line is a usage error" {
  run_bin -2 team-capacity
  assert_contains "$output" "usage: team-capacity install | place [--quiet] [<session id>...] | check [--json] [--holding] [--heartbeat enabled|disabled] | sample | load [--json] | status [--json] [--stored] | costs [--json]"
  run_bin -2 team-capacity nope
  assert_contains "$output" "unknown subcommand 'nope'"
  run_bin -2 team-capacity install now
  assert_contains "$output" "unexpected argument 'now'"
  run_bin -2 team-capacity check --yaml
  assert_contains "$output" "unexpected argument '--yaml'"
  run_bin -2 team-capacity admit
  assert_contains "$output" "admit needs --kind <kind>"
  run_bin -2 team-capacity admit --kind builder
  assert_contains "$output" "--kind takes session:<role>, stack:<project> or gate"
  local run_kind
  for run_kind in heavy:tests-run test:agent-team:bats; do
    run_bin -2 team-capacity admit --kind "$run_kind" --task T7
    assert_contains "$output" "a $run_kind run is admitted by its run table entry: admit --entry <id>"
  done
  run_bin -2 team-capacity admit --kind session:builder --task 7
  assert_contains "$output" "--task takes a task, T<n>"
  run_bin -2 team-capacity admit --kind stack:shop --seed-bytes 1.5
  assert_contains "$output" "--seed-bytes takes a whole number of bytes"
  run_bin -2 team-capacity admit --kind stack:shop --name 'shop 2'
  assert_contains "$output" "--name takes a stack's name"
  run_bin -2 team-capacity admit --kind session:builder --name shop-2
  assert_contains "$output" "--name names a stack, for --kind stack:<project>"
}

@test "help: each subcommand has a section of its own" {
  run_bin -0 team-capacity --help
  local name
  for name in install place check sample load status costs admit relieve release plan jobs; do
    assert_regex "$output" $'\n'"$name +[A-Z]"
  done
}

@test "install writes the team's slice and a drop-in for each gate daemon, reloads, and restarts an idle running daemon into the slice" {
  gate_daemon 60757c3c active
  gate_daemon 0000aaaa inactive
  # The daemon's restart moves it into the slice, as its drop-in makes systemd start it there.
  stub_script no-mistakes <<'EOF'
[[ $* == "daemon restart" ]] || { echo "no-mistakes stub: unplanned call: $*" >&2; exit 127; }
echo "/user.slice/user-$(id -u).slice/user@$(id -u).service/agent.slice/agent-team.slice/no-mistakes-daemon-60757c3c.service" \
  >"$HOME/.fake-systemd/no-mistakes-daemon-60757c3c.service.ControlGroup"
echo "daemon restarted"
EOF
  run_bin -0 team-capacity install
  assert_equal "$output" "wrote ~/.config/systemd/user/agent-team.slice
wrote ~/.config/systemd/user/agent-lead.slice
wrote ~/.config/systemd/user/agent.slice
wrote ~/.config/systemd/user/no-mistakes-daemon-0000aaaa.service.d/agent-team.conf
wrote ~/.config/systemd/user/no-mistakes-daemon-60757c3c.service.d/agent-team.conf
reloaded the user manager
$LEAD_RESTART
restarted the gate's daemon no-mistakes-daemon-60757c3c.service into agent-team.slice (no pipeline was running)"
  grep -qx '\[Slice\]' "$UNITS/agent-team.slice"
  grep -qx 'Description=.*' "$UNITS/agent-team.slice"
  run ! grep -qE '^(CPUQuota|MemoryHigh|MemoryMax)=' "$UNITS/agent-team.slice"
  assert_equal "$(cat "$UNITS/no-mistakes-daemon-60757c3c.service.d/agent-team.conf")" "# team-capacity install: every gate run in the team's slice.
[Service]
Slice=agent-team.slice
OOMScoreAdjust=1000"
  assert_equal "$(stub_calls systemctl | jq -c 'select(.[1] == "daemon-reload")')" '["--user","daemon-reload"]'
  # Only the running daemon restarts: the stopped one starts in the slice when it next starts.
  assert_equal "$(stub_calls no-mistakes)" '["daemon","restart"]'

  # Idempotent: nothing to write, reload or restart.
  : >"$STUB_CALLS/systemctl.log" && : >"$STUB_CALLS/no-mistakes.log"
  run_bin -0 team-capacity install
  assert_equal "$output" "$NOTHING_TO_DO"
  assert_equal "$(stub_calls systemctl | jq -c 'select(.[1] != "show")')" ""
  assert_equal "$(stub_calls no-mistakes)" ""
}

@test "install writes the lead slice, agent.slice and teamd's drop-in, restarting no teamd, which counts from its next restart" {
  teamd_unit
  run_bin -0 team-capacity install
  assert_equal "$output" "wrote ~/.config/systemd/user/agent-team.slice
wrote ~/.config/systemd/user/agent-lead.slice
wrote ~/.config/systemd/user/agent.slice
wrote ~/.config/systemd/user/agent-team-teamd.service.d/agent-team.conf
reloaded the user manager
$LEAD_RESTART
$TEAMD_OUTSIDE"
  assert_equal "$(grep -v '^Description=' "$UNITS/agent-lead.slice")" "[Unit]

[Slice]
CPUWeight=1000
MemoryLow=2G"
  assert_equal "$(grep -v '^Description=' "$UNITS/agent.slice")" "[Unit]

[Slice]
MemoryLow=2G"
  assert_equal "$(cat "$UNITS/agent-team-teamd.service.d/agent-team.conf")" "# team-capacity install: teamd in the lead slice.
[Service]
Slice=agent-lead.slice"
  assert_equal "$(stub_calls systemctl | jq -c 'select(.[1] != "show")')" '["--user","daemon-reload"]'

  # A second run writes and reloads nothing, and teamd still waits for its restart.
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 team-capacity install
  assert_equal "$output" "$TEAMD_OUTSIDE
$NOTHING_TO_DO"
  assert_equal "$(stub_calls systemctl | jq -c 'select(.[1] != "show")')" ""
  teamd_unit agent-lead.slice
  run_bin -0 team-capacity install
  assert_equal "$output" "$NOTHING_TO_DO"
}

@test "install writes a changed lead_memory_gib, 0 included, into the lead slice and agent.slice" {
  run_bin -0 team-capacity install
  mkdir -p "$HOME/.config/agent-team"
  local gib
  for gib in 1.5 0; do
    echo "{\"lead_memory_gib\": $gib}" >"$HOME/.config/agent-team/capacity.json"
    run_bin -0 team-capacity install
    assert_equal "$output" "wrote ~/.config/systemd/user/agent-lead.slice
wrote ~/.config/systemd/user/agent.slice
reloaded the user manager
$LEAD_RESTART"
    grep -qx "MemoryLow=${gib}G" "$UNITS/agent-lead.slice"
    grep -qx "MemoryLow=${gib}G" "$UNITS/agent.slice"
  done
}

@test "install leaves a daemon running a pipeline unrestarted, saying how to restart it later" {
  gate_daemon 60757c3c active
  stub_reply no-mistakes "Error: 1 pipeline run is active; pass --force to restart anyway" 1
  run_bin -0 team-capacity install
  assert_contains "$output" "reloaded the user manager"
  assert_contains "$output" "the gate's daemon no-mistakes-daemon-60757c3c.service runs a pipeline (no-mistakes daemon restart: Error: 1 pipeline run is active; pass --force to restart anyway), so it stays outside agent-team.slice until it restarts: once no gate runs, run team-capacity install again"
  # Never forced.
  assert_equal "$(stub_calls no-mistakes)" '["daemon","restart"]'

  # Next time the drop-in is there, so only the restart is tried again.
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 team-capacity install
  assert_equal "$(stub_calls systemctl | jq -c 'select(.[1] == "daemon-reload")')" ""
  assert_contains "$output" "so it stays outside agent-team.slice until it restarts"
}

@test "install says when the daemon's restart answered but left it outside the slice" {
  gate_daemon 60757c3c active
  run_bin -0 team-capacity install
  assert_contains "$output" "the gate's daemon no-mistakes-daemon-60757c3c.service still runs outside agent-team.slice after no-mistakes daemon restart ($(user_cgroup no-mistakes-daemon-60757c3c.service)); run team-capacity install again once no gate runs"
}

@test "install with no gate daemon writes the slice alone, and a user manager that does not answer fails it" {
  run_bin -0 team-capacity install
  assert_equal "$output" "wrote ~/.config/systemd/user/agent-team.slice
wrote ~/.config/systemd/user/agent-lead.slice
wrote ~/.config/systemd/user/agent.slice
reloaded the user manager
$LEAD_RESTART"
  touch "$HOME/.fake-systemd/down"
  rm "$UNITS/agent-team.slice"
  run_bin -1 team-capacity install
  assert_contains "$output" "the user's systemd does not answer (systemctl --user daemon-reload: Failed to connect to user scope bus"
}

# The gate's daemon <hash>'s process <pid>, running in the slice with GH_CONFIG_DIR=<dir> in its
# environment, or none with no <dir>: daemon_process <hash> <pid> [<dir>]
daemon_process() {
  local unit=no-mistakes-daemon-$1.service
  echo "$2" >"$HOME/.fake-systemd/$unit.MainPID"
  fake_process "$2" 1 "$(user_cgroup "$unit" agent-team.slice)" no-mistakes daemon run
  if [[ -n ${3:-} ]]; then
    printf '%s\0' PATH=/usr/bin "GH_CONFIG_DIR=$3" >"$TEAM_CGROUP_ROOT/proc/$2/environ"
  else
    printf '%s\0' PATH=/usr/bin >"$TEAM_CGROUP_ROOT/proc/$2/environ"
  fi
}

# Make no-mistakes daemon restart do what systemd does for the daemon <hash>: start a new process
# in the slice with the environment its drop-in names: restart_from_drop_in <hash>
restart_from_drop_in() {
  printf '%s\n' "hash=$1" >"$STUB_FIXTURES/restart-hash"
  stub_script no-mistakes <<'EOF'
[[ $* == "daemon restart" ]] || { echo "no-mistakes stub: unplanned call: $*" >&2; exit 127; }
source "$STUB_FIXTURES/restart-hash"
unit=no-mistakes-daemon-$hash.service state=$HOME/.fake-systemd
pid=$(($(cat "$state/$unit.MainPID") + 1))
echo "$pid" >"$state/$unit.MainPID"
echo "/user.slice/user-$(id -u).slice/user@$(id -u).service/agent.slice/agent-team.slice/$unit" >"$state/$unit.ControlGroup"
mkdir -p "$TEAM_CGROUP_ROOT/proc/$pid"
dir=$(sed -n 's/^Environment="GH_CONFIG_DIR=\([^"]*\)".*/\1/p' "$HOME/.config/systemd/user/$unit.d/agent-team.conf")
{ printf '%s\0' PATH=/usr/bin; [[ -z $dir ]] || printf '%s\0' "GH_CONFIG_DIR=$dir"; } >"$TEAM_CGROUP_ROOT/proc/$pid/environ"
echo "daemon restarted"
EOF
}

# The drop-in as install writes it without the worker login, byte for byte.
DROP_IN_NO_LOGIN="# team-capacity install: every gate run in the team's slice.
[Service]
Slice=agent-team.slice
OOMScoreAdjust=1000
"

@test "install with the worker login on names its gh directory in the drop-in, restarts an idle daemon already in the slice onto it, and a second install changes nothing" {
  worker_login_off
  gate_daemon 60757c3c inactive
  run_bin -0 team-capacity install
  worker_login_on
  gate_daemon 60757c3c active "$(user_cgroup no-mistakes-daemon-60757c3c.service agent-team.slice)"
  daemon_process 60757c3c 700
  : >"$STUB_CALLS/systemctl.log" && : >"$STUB_CALLS/no-mistakes.log"
  restart_from_drop_in 60757c3c
  run_bin -0 team-capacity install
  assert_equal "$output" "wrote ~/.config/systemd/user/no-mistakes-daemon-60757c3c.service.d/agent-team.conf
reloaded the user manager
restarted the gate's daemon no-mistakes-daemon-60757c3c.service onto the worker login team-worker-bot (no pipeline was running)"
  assert_equal "$(cat "$UNITS/no-mistakes-daemon-60757c3c.service.d/agent-team.conf")" "# team-capacity install: every gate run in the team's slice.
[Service]
Slice=agent-team.slice
OOMScoreAdjust=1000
Environment=\"GH_CONFIG_DIR=$HOME/.config/agent-team/gh-worker\" \"GH_TOKEN=\" \"GITHUB_TOKEN=\""
  assert_equal "$(tr '\0' '\n' <"$TEAM_CGROUP_ROOT/proc/701/environ" | grep '^GH_CONFIG_DIR=')" "GH_CONFIG_DIR=$HOME/.config/agent-team/gh-worker"
  assert_equal "$(stub_calls no-mistakes)" '["daemon","restart"]'

  : >"$STUB_CALLS/systemctl.log" && : >"$STUB_CALLS/no-mistakes.log"
  run_bin -0 team-capacity install
  assert_equal "$output" "$NOTHING_TO_DO"
  assert_equal "$(stub_calls systemctl | jq -c 'select(.[1] != "show")')" ""
  assert_equal "$(stub_calls no-mistakes)" ""

  # A daemon on the worker's directory that still holds a token, which would answer before it, is
  # on another login than its drop-in names, and restarts.
  printf '%s\0' PATH=/usr/bin "GH_CONFIG_DIR=$HOME/.config/agent-team/gh-worker" GH_TOKEN=fixture-token \
    >"$TEAM_CGROUP_ROOT/proc/701/environ"
  run_bin -0 team-capacity install
  assert_equal "$output" "restarted the gate's daemon no-mistakes-daemon-60757c3c.service onto the worker login team-worker-bot (no pipeline was running)"
}

@test "install quotes the worker login's directory in the drop-in, so systemd keeps a home path with a blank in it whole" {
  local home="$HOME/a home"
  local units=$home/.config/systemd/user
  mkdir -p "$units"
  HOME=$home worker_login_on
  HOME=$home UNITS=$units gate_daemon 60757c3c inactive
  HOME=$home run_bin -0 team-capacity install
  assert_equal "$(grep '^Environment=' "$units/no-mistakes-daemon-60757c3c.service.d/agent-team.conf")" \
    "Environment=\"GH_CONFIG_DIR=$home/.config/agent-team/gh-worker\" \"GH_TOKEN=\" \"GITHUB_TOKEN=\""
}

@test "install with the worker login on names a daemon running a pipeline, tries its restart again next time, and check names it meanwhile" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  base_set
  worker_login_on
  gate_daemon 60757c3c active "$(user_cgroup no-mistakes-daemon-60757c3c.service agent-team.slice)"
  daemon_process 60757c3c 700
  stub_reply no-mistakes "Error: 1 pipeline run is active; pass --force to restart anyway" 1
  run_bin -0 team-capacity install
  assert_contains "$output" "reloaded the user manager"
  assert_contains "$output" "the gate's daemon no-mistakes-daemon-60757c3c.service runs a pipeline (no-mistakes daemon restart: Error: 1 pipeline run is active; pass --force to restart anyway), so it runs on the GitHub login it started with until it restarts: once no gate runs, run team-capacity install again"
  assert_equal "$(stub_calls no-mistakes)" '["daemon","restart"]'

  # The drop-in is written, so the next install only tries the restart again.
  : >"$STUB_CALLS/systemctl.log" && : >"$STUB_CALLS/no-mistakes.log"
  run_bin -0 team-capacity install
  assert_equal "$(stub_calls systemctl | jq -c 'select(.[1] == "daemon-reload")')" ""
  assert_equal "$(stub_calls no-mistakes)" '["daemon","restart"]'
  assert_contains "$output" "so it runs on the GitHub login it started with until it restarts"

  level_applied manual full 1080
  run_bin -1 team-capacity check
  assert_contains "$output" "the gate's daemon no-mistakes-daemon-60757c3c.service still runs on the GitHub login it started with, its restart waiting; fix: team-capacity install once no gate runs"

  # Once no pipeline runs, the restart puts it on the worker login, and check passes.
  restart_from_drop_in 60757c3c
  run_bin -0 team-capacity install
  assert_equal "$output" "restarted the gate's daemon no-mistakes-daemon-60757c3c.service onto the worker login team-worker-bot (no pipeline was running)"
  run_bin -0 team-capacity check
}

@test "check names a gate daemon whose drop-in does not name the worker login while it is on" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  base_set
  gate_daemon 60757c3c inactive
  worker_login_off
  run_bin -0 team-capacity install
  level_applied manual full 1080
  run_bin -0 team-capacity check
  worker_login_on
  run_bin -1 team-capacity check
  assert_contains "$output" "WARN "
  assert_contains "$output" "the gate's daemon no-mistakes-daemon-60757c3c.service has a drop-in that does not name the worker login team-worker-bot; fix: team-capacity install (Daniel's yes)"
  run_bin -0 team-capacity install
  assert_equal "$output" "wrote ~/.config/systemd/user/no-mistakes-daemon-60757c3c.service.d/agent-team.conf
reloaded the user manager"
  run_bin -0 team-capacity check
}

@test "a compile server that is not the team's is named" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  base_set
  run_bin -0 team-capacity install
  level_applied manual full 1080
  stub_command sccache
  listen_on_a_port
  export SCCACHE_SERVER_PORT=$PORT
  local unit=agent-team-sccache-$SCCACHE_SERVER_PORT.service

  # The team's own unit holds the port: nothing to say.
  user_unit_shows "$unit" ActiveState active
  run_bin -0 team-capacity check
  [[ $output != *"compile server"* ]]

  # The port is another's.
  user_unit_shows "$unit" ActiveState inactive
  run_bin -1 team-capacity check
  assert_contains "$output" "WARN "
  assert_contains "$output" "a compile server that is not the team's listens on port $SCCACHE_SERVER_PORT, under the limits of whoever started it; fix: once no build runs, sccache --stop-server; the next tests/run rust or Rust session starts the team's"

  # A port nothing listens on: nothing to say.
  kill "$LISTENER"
  wait "$LISTENER" || true
  run_bin -0 team-capacity check
  [[ $output != *"compile server"* ]]
}

@test "with the worker login on but not usable, install writes today's drop-in and check passes, each naming why the daemon stays on the machine's own login" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  base_set
  worker_login_on
  chmod 644 "$HOME/.config/agent-team/gh-worker/hosts.yml"
  gate_daemon 60757c3c inactive
  run_bin -0 team-capacity install
  assert_equal "$output" "the gate's daemon stays on the machine's own GitHub login: ~/.config/agent-team/gh-worker/hosts.yml is mode 644, not 600
wrote ~/.config/systemd/user/agent-team.slice
wrote ~/.config/systemd/user/agent-lead.slice
wrote ~/.config/systemd/user/agent.slice
wrote ~/.config/systemd/user/no-mistakes-daemon-60757c3c.service.d/agent-team.conf
reloaded the user manager
$LEAD_RESTART"
  cmp <(printf '%s' "$DROP_IN_NO_LOGIN") "$UNITS/no-mistakes-daemon-60757c3c.service.d/agent-team.conf"
  level_applied manual full 1080
  run_bin -0 team-capacity check
  assert_equal "$output" "PASS manual, full (90%): no reading of the machine's load yet, so no budget; load 0.5 per core; systemd backend: agent-team.slice holds the team, 0 live team sessions in it; the gate's daemon stays on the machine's own GitHub login: ~/.config/agent-team/gh-worker/hosts.yml is mode 644, not 600"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -r .verdict <<<"$output")" PASS

  # A malformed constant is a reason too, never a failure of install or check.
  printf 'login=a\nlogin=b\n' >"$CODE_CHECKOUT/bin/lib/worker-login"
  chmod 600 "$HOME/.config/agent-team/gh-worker/hosts.yml"
  run_bin -0 team-capacity install
  assert_equal "$output" "the gate's daemon stays on the machine's own GitHub login: $CODE_CHECKOUT/bin/lib/worker-login is not one login=<a GitHub login> line
$NOTHING_TO_DO"
  run_bin -0 team-capacity check
  assert_contains "$output" "; the gate's daemon stays on the machine's own GitHub login: $CODE_CHECKOUT/bin/lib/worker-login is not one login=<a GitHub login> line"

  # With no gate daemon there is no daemon to name.
  rm -r "${UNITS:?}/no-mistakes-daemon-60757c3c.service" "${UNITS:?}/no-mistakes-daemon-60757c3c.service.d"
  run_bin -0 team-capacity install
  assert_equal "$output" "$NOTHING_TO_DO"
}

@test "with the worker login off the drop-in is today's byte for byte, and turning it off restarts the daemon onto the machine's own login" {
  worker_login_off
  gate_daemon 0000aaaa inactive
  run_bin -0 team-capacity install
  cmp <(printf '%s' "$DROP_IN_NO_LOGIN") "$UNITS/no-mistakes-daemon-0000aaaa.service.d/agent-team.conf"

  worker_login_on
  gate_daemon 60757c3c active "$(user_cgroup no-mistakes-daemon-60757c3c.service agent-team.slice)"
  daemon_process 60757c3c 700 "$HOME/.config/agent-team/gh-worker"
  restart_from_drop_in 60757c3c
  run_bin -0 team-capacity install
  worker_login_off
  run_bin -0 team-capacity install
  assert_equal "$output" "wrote ~/.config/systemd/user/no-mistakes-daemon-0000aaaa.service.d/agent-team.conf
wrote ~/.config/systemd/user/no-mistakes-daemon-60757c3c.service.d/agent-team.conf
reloaded the user manager
restarted the gate's daemon no-mistakes-daemon-60757c3c.service onto the machine's own GitHub login (no pipeline was running)"
  cmp <(printf '%s' "$DROP_IN_NO_LOGIN") "$UNITS/no-mistakes-daemon-60757c3c.service.d/agent-team.conf"
  assert_equal "$(tr '\0' '\n' <"$TEAM_CGROUP_ROOT/proc/702/environ" | grep -c '^GH_CONFIG_DIR=')" 0
}

@test "place adopts each live team session, its pty host and its descendants into its task's scope, and leaves the coordinator, an unnamed session, a load check's T0 session and a placed one" {
  session_tree 100
  session_tree 500
  session_tree 200
  session_tree 300
  session_tree 400
  fake_process 399 10 "$(user_cgroup agent-team-T8-4f2a9c1e.scope agent-team-T8.slice)" claude bg-pty-host --bg-pty-host x
  fake_process 400 399 "$(user_cgroup agent-team-T8-4f2a9c1e.scope agent-team-T8.slice)" claude bg-spare
  sessions "a1b2c3d4 T7-builder 100" "c0ffee00 coordinator 200" "deadbeef - 300" "4f2a9c1e T8-reviewer 400" "e0e0e0e0 T0-planner 500"
  run_bin -0 team-capacity place
  assert_equal "$output" "placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (4 processes)
left T8-reviewer 4f2a9c1e: already in agent-team-T8-4f2a9c1e.scope"
  assert_equal "$(placements)" "agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101 102"
  assert_equal "$(cgroup_of 100)" "$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)"
  assert_equal "$(cgroup_of 102)" "$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)"
  assert_equal "$(cgroup_of 99)" "$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)"
  # The daemon and the other sessions stay where they were.
  assert_equal "$(cgroup_of 10)" "$(cgroup_of 200)"
  assert_contains "$(cgroup_of 200)" "konsole"
  assert_contains "$(cgroup_of 300)" "konsole"
  assert_contains "$(cgroup_of 500)" "konsole"
  # The scope unloads once it ends, failed or not, so one the kernel kills for memory leaves no
  # failed unit behind.
  assert_equal "$(stub_calls busctl | jq -c .)" \
    '["--user","call","org.freedesktop.systemd1","/org/freedesktop/systemd1","org.freedesktop.systemd1.Manager","StartTransientUnit","ssa(sv)a(sa(sv))","agent-team-T7-a1b2c3d4.scope","fail","4","PIDs","au","4","100","99","101","102","Slice","s","agent-team-T7.slice","Description","s","agent-team session T7-a1b2c3d4.scope","CollectMode","s","inactive-or-failed","0"]'

  # Placed now, so a second run moves nothing.
  : >"$STUB_CALLS/busctl.log"
  run_bin -0 team-capacity place
  assert_equal "$output" "left T7-builder a1b2c3d4: already in agent-team-T7-a1b2c3d4.scope
left T8-reviewer 4f2a9c1e: already in agent-team-T8-4f2a9c1e.scope"
  assert_equal "$(stub_calls busctl)" ""
  # The heartbeat's --quiet says only what it placed.
  run_bin -0 --separate-stderr team-capacity place --quiet
  assert_equal "$output$stderr" ""
}

@test "place adopts a ticket builder T<n>-builder-NN into its task's scope, and a name with another suffix is no team session" {
  session_tree 100
  session_tree 200
  sessions "a1b2c3d4 T7-builder-03 100" "b1b2c3d4 T7-builder-003 200"
  run_bin -0 team-capacity place
  assert_equal "$output" "placed T7-builder-03 a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (4 processes)"
  assert_equal "$(placements)" "agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101 102"
  TEAM_CAPACITY_PLACE_SECONDS=0 run_bin -1 --separate-stderr team-capacity place b1b2c3d4
  assert_equal "$stderr" "team-capacity: could not place b1b2c3d4: it is no team session (named T7-builder-003, not T<n>-<role> or T<n>-<role>-<NN>)"
}

@test "place leaves out a parent that is no pty host and a descendant the team's slice already holds" {
  fake_process 50 1 - bash
  fake_process 100 50 - claude --bg
  fake_process 101 100 "$(user_cgroup agent-team-T7-heavy.scope agent-team-T7.slice)" tests/run
  fake_process 102 101 "$(user_cgroup agent-team-T7-heavy.scope agent-team-T7.slice)" bats
  fake_process 103 100 - git status
  sessions "a1b2c3d4 T7-builder 100"
  run_bin -0 team-capacity place
  assert_equal "$output" "placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (2 processes)"
  assert_equal "$(placements)" "agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 103"
  assert_contains "$(cgroup_of 101)" "agent-team-T7-heavy.scope"
}

@test "place puts a restarted session whose old scope is still loaded in a scope of its new process's own, leaving what the old scope holds there" {
  # T7's builder's first process left a browser running in its scope; the claude daemon restarted
  # the session as pid 100, in the Konsole tab's scope, and the old scope's name is still loaded.
  local old
  old=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  fake_process 150 1 "$old" chrome-devtools-axi bridge
  fake_process 151 150 "$old" chrome --headless
  echo agent-team-T7-a1b2c3d4.scope >"$STUB_FIXTURES/busctl-loaded"
  session_tree 100
  sessions "a1b2c3d4 T7-builder 100"
  run_bin -0 --separate-stderr team-capacity place
  assert_equal "$stderr" ""
  assert_equal "$output" "placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4-100.scope (4 processes)"
  assert_equal "$(placements)" "agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101 102
agent-team-T7-a1b2c3d4-100.scope agent-team-T7.slice 100 99 101 102"
  assert_equal "$(cgroup_of 100)" "$(user_cgroup agent-team-T7-a1b2c3d4-100.scope agent-team-T7.slice)"
  assert_equal "$(cgroup_of 102)" "$(user_cgroup agent-team-T7-a1b2c3d4-100.scope agent-team-T7.slice)"
  # What the old scope holds stays there, in the task's slice.
  assert_equal "$(cgroup_of 150)" "$old"
  assert_equal "$(cgroup_of 151)" "$old"

  # Placed now, so the next heartbeat's place and a launch's place by id move nothing.
  : >"$STUB_CALLS/busctl.log"
  run_bin -0 team-capacity place
  assert_equal "$output" "left T7-builder a1b2c3d4: already in agent-team-T7-a1b2c3d4-100.scope"
  run_bin -0 team-capacity place a1b2c3d4
  assert_equal "$output" "left T7-builder a1b2c3d4: already in agent-team-T7-a1b2c3d4-100.scope"
  assert_equal "$(stub_calls busctl)" ""
  # The doctor's line counts it as in its task's slice.
  base_set
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -r '.problems[].reason' <<<"$output")" "agent-team.slice is not installed
agent-lead.slice is not installed
agent.slice is not installed"

  # Restarted again while both scopes hold processes, as pid 200: its own pid's scope again.
  rm -r "${TEAM_CGROUP_ROOT:?}/proc/100"
  session_tree 200
  sessions "a1b2c3d4 T7-builder 200"
  run_bin -0 team-capacity place a1b2c3d4
  assert_equal "$output" "placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4-200.scope (4 processes)"
  assert_equal "$(cgroup_of 101)" "$(user_cgroup agent-team-T7-a1b2c3d4-100.scope agent-team-T7.slice)"
  assert_equal "$(cgroup_of 150)" "$old"
}

@test "place says a refusal of a restarted session's own pid's scope as any other, and once the old scope has ended uses the session's id alone" {
  session_tree 100
  sessions "a1b2c3d4 T7-builder 100"
  printf '%s\n' agent-team-T7-a1b2c3d4.scope agent-team-T7-a1b2c3d4-100.scope >"$STUB_FIXTURES/busctl-loaded"
  run_bin -1 --separate-stderr team-capacity place
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: could not place T7-builder a1b2c3d4 (pid 100) in agent-team-T7.slice: Call failed: Unit agent-team-T7-a1b2c3d4-100.scope was already loaded or has a fragment file."
  # The old scope ended, so its name is free again.
  rm "$STUB_FIXTURES/busctl-loaded"
  : >"$STUB_CALLS/busctl.log"
  run_bin -0 team-capacity place
  assert_equal "$output" "placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (4 processes)"
  assert_equal "$(placements)" "agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101 102"
}

@test "place tries once more with a fresh tree when a process ends before the call, says each session it cannot place while it places the others, and skips one whose process is gone" {
  session_tree 100
  session_tree 200
  session_tree 300
  echo 102 >"$STUB_FIXTURES/busctl-gone"
  echo 200 >"$STUB_FIXTURES/busctl-refuse"
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-planner 200" "c1b2c3d4 T10-reviewer 300" "d1b2c3d4 T11-builder 500"
  run_bin -1 --separate-stderr team-capacity place
  assert_equal "$output" "placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (3 processes)
placed T10-reviewer c1b2c3d4 in agent-team-T10-c1b2c3d4.scope (4 processes)"
  assert_equal "$stderr" "team-capacity: could not place T9-planner b1b2c3d4 (pid 200) in agent-team-T9.slice: Call failed: Access denied"
  assert_equal "$(placements)" "agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101 102
agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101
agent-team-T9-b1b2c3d4.scope agent-team-T9.slice 200 199 201 202
agent-team-T9-b1b2c3d4.scope agent-team-T9.slice 200 199 201 202
agent-team-T10-c1b2c3d4.scope agent-team-T10.slice 300 299 301 302"
}

@test "place with ids places only those, and refuses an id that is no live team session or whose process is gone" {
  session_tree 100
  session_tree 200
  session_tree 300
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-planner 200" "c0ffee00 coordinator-2 300" "d1b2c3d4 T11-builder 500"
  TEAM_CAPACITY_PLACE_SECONDS=1 run_bin -1 --separate-stderr team-capacity place b1b2c3d4 99999999 c0ffee00 d1b2c3d4
  assert_equal "$output" "placed T9-planner b1b2c3d4 in agent-team-T9-b1b2c3d4.scope (4 processes)"
  assert_equal "$stderr" "team-capacity: could not place 99999999: no live session has that id
team-capacity: could not place c0ffee00: it is no team session (named coordinator-2, not T<n>-<role> or T<n>-<role>-<NN>)
team-capacity: could not place T11-builder d1b2c3d4: its process 500 is gone"
  assert_contains "$(cgroup_of 100)" "konsole"
  run_bin -2 team-capacity place 'T7 builder'
  assert_contains "$output" "a session id is 8 hex digits, got 'T7 builder'"
  TEAM_CAPACITY_PLACE_SECONDS=soon run_bin -2 team-capacity place b1b2c3d4
  assert_contains "$output" "TEAM_CAPACITY_PLACE_SECONDS must be a whole number of seconds, not 'soon'"
}

@test "place with ids waits for a launched session the list does not hold yet, or holds with no process yet, and places it" {
  session_tree 100
  session_tree 200
  # T9's planner is in neither of the first two lists, and T7's builder has no pid until the
  # fourth: each id is read again once a second, from a fresh list, until it runs.
  sessions "a1b2c3d4 T7-builder -"
  list_in_turn 1
  sessions "a1b2c3d4 T7-builder -"
  list_in_turn 2
  sessions "a1b2c3d4 T7-builder -" "b1b2c3d4 T9-planner 200"
  list_in_turn 3
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-planner 200"
  TEAM_CAPACITY_PLACE_SECONDS=3 run_bin -0 --separate-stderr team-capacity place b1b2c3d4 a1b2c3d4
  assert_equal "$output" "placed T9-planner b1b2c3d4 in agent-team-T9-b1b2c3d4.scope (4 processes)
placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (4 processes)"
  assert_equal "$stderr" ""
  assert_equal "$(cat "$STUB_FIXTURES/agents.calls")" 4

  # Each id still not placeable once its own seconds have passed fails with today's message.
  rm "$STUB_FIXTURES/agents.calls"
  sessions "c1b2c3d4 T10-reviewer -"
  local started=$SECONDS
  TEAM_CAPACITY_PLACE_SECONDS=2 run_bin -1 --separate-stderr team-capacity place 99999999 c1b2c3d4
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: could not place 99999999: no live session has that id
team-capacity: could not place T10-reviewer c1b2c3d4: its process (none listed) is gone"
  ((SECONDS - started >= 4 && SECONDS - started < 8))
}

@test "place with ids tries again while a process of the tree ends before each call, and once only on any other failure or with no ids" {
  session_tree 100
  fake_process 103 100 - sleep 30
  fake_process 104 100 - sleep 30
  session_tree 300
  printf '%s\n' 102 103 104 >"$STUB_FIXTURES/busctl-gone"
  echo 300 >"$STUB_FIXTURES/busctl-refuse"
  sessions "a1b2c3d4 T7-builder 100" "c1b2c3d4 T10-reviewer 300"
  # Seconds enough for a loaded machine's tries: the test waits out none of them.
  TEAM_CAPACITY_PLACE_SECONDS=60 run_bin -1 --separate-stderr team-capacity place a1b2c3d4 c1b2c3d4
  assert_equal "$output" "placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (3 processes)"
  assert_equal "$stderr" "team-capacity: could not place T10-reviewer c1b2c3d4 (pid 300) in agent-team-T10.slice: Call failed: Access denied"
  assert_equal "$(placements)" "agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101 102 103 104
agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101 103 104
agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101 104
agent-team-T7-a1b2c3d4.scope agent-team-T7.slice 100 99 101
agent-team-T10-c1b2c3d4.scope agent-team-T10.slice 300 299 301 302
agent-team-T10-c1b2c3d4.scope agent-team-T10.slice 300 299 301 302"

  # The heartbeat's place, with no ids, waits for nothing: the one retry stands.
  : >"$STUB_CALLS/busctl.log"
  session_tree 200
  fake_process 203 200 - sleep 30
  printf '%s\n' 202 203 >>"$STUB_FIXTURES/busctl-gone"
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-planner 200"
  run_bin -1 --separate-stderr team-capacity place
  assert_equal "$output" "left T7-builder a1b2c3d4: already in agent-team-T7-a1b2c3d4.scope"
  assert_equal "$stderr" "team-capacity: could not place T9-planner b1b2c3d4 (pid 200) in agent-team-T9.slice: Call failed: Failed to add PID 203 to scope unit: No such process"
  assert_equal "$(placements)" "agent-team-T9-b1b2c3d4.scope agent-team-T9.slice 200 199 201 202 203
agent-team-T9-b1b2c3d4.scope agent-team-T9.slice 200 199 201 203"
}

@test "place fails, moving nothing, when the session list cannot be read" {
  echo 'echo "not json"' | stub_script claude
  run_bin -1 team-capacity place
  assert_contains "$output" "cannot read the live session list (claude agents --json)"
  assert_equal "$(stub_calls busctl)" ""
}

# lead_slice: install has written the leads' slice file.
lead_slice() {
  mkdir -p "$UNITS"
  : >"$UNITS/agent-lead.slice"
}

@test "place moves the sessions named coordinator and assistant into the lead slice, and takes no other name for a lead" {
  lead_slice
  local pid
  for pid in 100 200 300 500 600; do session_tree "$pid"; done
  sessions "c0ffee00 coordinator 100" "a5515700 assistant 200" "0000aaaa T0-assistant 300" \
    "b1b2c3d4 T5-builder 500" "d1d2d3d4 coordinator-2 600"
  run_bin -0 team-capacity place
  assert_equal "$output" "placed T5-builder b1b2c3d4 in agent-team-T5-b1b2c3d4.scope (4 processes)
placed coordinator c0ffee00 in agent-lead-c0ffee00.scope (4 processes)
placed assistant a5515700 in agent-lead-a5515700.scope (4 processes)"
  assert_equal "$(placements)" "agent-team-T5-b1b2c3d4.scope agent-team-T5.slice 500 499 501 502
agent-lead-c0ffee00.scope agent-lead.slice 100 99 101 102
agent-lead-a5515700.scope agent-lead.slice 200 199 201 202"
  assert_equal "$(cgroup_of 102)" "$(user_cgroup agent-lead-c0ffee00.scope agent-lead.slice)"
  assert_contains "$(cgroup_of 300)" "konsole"
  assert_contains "$(cgroup_of 600)" "konsole"
  assert_contains "$(stub_calls busctl | jq -c .)" '"Description","s","agent-team session lead-c0ffee00.scope"'
  # A lead keeps its kill priority.
  [[ ! -e $TEAM_CGROUP_ROOT/proc/100/oom_score_adj && ! -e $TEAM_CGROUP_ROOT/proc/201/oom_score_adj ]]
  : >"$STUB_CALLS/busctl.log"
  run_bin -0 team-capacity place
  assert_equal "$output" "left T5-builder b1b2c3d4: already in agent-team-T5-b1b2c3d4.scope
left coordinator c0ffee00: already in agent-lead-c0ffee00.scope
left assistant a5515700: already in agent-lead-a5515700.scope"
  assert_equal "$(stub_calls busctl)" ""
}

@test "place with a lead's id moves that lead, and on a machine without the lead slice moves no lead and does not fail" {
  session_tree 100
  session_tree 200
  sessions "c0ffee00 coordinator 100" "a5515700 assistant 200"
  run_bin -0 --separate-stderr team-capacity place c0ffee00
  assert_equal "$output$stderr" ""
  run_bin -0 --separate-stderr team-capacity place
  assert_equal "$output$stderr" ""
  assert_equal "$(stub_calls busctl)" ""
  lead_slice
  run_bin -0 team-capacity place a5515700
  assert_equal "$output" "placed assistant a5515700 in agent-lead-a5515700.scope (4 processes)"
  assert_equal "$(placements)" "agent-lead-a5515700.scope agent-lead.slice 200 199 201 202"
}

@test "place moves a worker's session found in the lead slice to its task's slice" {
  lead_slice
  session_tree 100
  local pid
  for pid in 99 100 101 102; do
    echo "0::$(user_cgroup agent-lead-a1b2c3d4.scope agent-lead.slice)" >"$TEAM_CGROUP_ROOT/proc/$pid/cgroup"
  done
  sessions "a1b2c3d4 T7-builder 100"
  run_bin -0 team-capacity place
  assert_equal "$output" "placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (4 processes)"
  assert_equal "$(cgroup_of 102)" "$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)"
}

@test "check warns on a missing or old lead slice, agent.slice or teamd drop-in, and on a changed lead_memory_gib until install writes it" {
  base_set
  run_bin -0 team-capacity install
  level_applied manual full 1080
  check_says PASS
  local unit
  for unit in agent-lead.slice agent.slice; do
    echo '# old' >>"$UNITS/$unit"
    check_says WARN "$unit is not installed" "$INSTALL_FIX"
    rm "$UNITS/$unit"
    check_says WARN "$unit is not installed" "$INSTALL_FIX"
    run_bin -0 team-capacity install
  done
  teamd_unit agent-lead.slice
  check_says WARN "teamd's drop-in for agent-lead.slice is not installed" "$INSTALL_FIX"
  run_bin -0 team-capacity install
  check_says PASS
  echo '{"base_cores": 9, "lead_memory_gib": 4}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c '[.problems[] | .reason]' <<<"$output")" '["agent-lead.slice is not installed","agent.slice is not installed"]'
  run_bin -0 team-capacity install
  check_says PASS
}

@test "check warns on a lead session or teamd that runs outside the lead slice" {
  base_set
  teamd_unit
  run_bin -0 team-capacity install
  level_applied manual full 1080
  check_says WARN "teamd runs outside agent-lead.slice" "$REPO_ROOT/target/release/teamd service restart"
  teamd_unit agent-lead.slice
  session_tree 100
  sessions "c0ffee00 coordinator 100" "0000aaaa T0-assistant -"
  check_says WARN "coordinator c0ffee00 runs outside agent-lead.slice" "team-capacity place"
  run_bin -0 team-capacity place
  check_says PASS
}

@test "check warns when the kernel's cpu.weight of the lead slice is not ten times the workers' slice's" {
  base_set
  run_bin -0 team-capacity install
  level_applied manual full 1080
  local lead team
  lead=$(user_cgroup agent-lead.slice)
  team=$(user_cgroup agent-team.slice)
  cgroup_file "$lead" cpu.weight 1000
  check_says PASS
  cgroup_file "$team" cpu.weight 100
  check_says PASS
  cgroup_file "$lead" cpu.weight 100
  check_says WARN "agent-lead.slice has cpu.weight 100 and agent-team.slice 100, not ten times it" \
    "systemctl --user cat agent-lead.slice agent-team.slice shows what sets CPUWeight, then systemctl --user daemon-reload"
}

@test "check warns on a memory.low under lead_memory_gib on any slice above the leads, and on a mount without memory_recursiveprot" {
  base_set
  run_bin -0 team-capacity install
  level_applied manual full 1080
  local uid root slice user manager agent
  uid=$(id -u)
  root=/user.slice
  user=$root/user-$uid.slice
  manager=$user/user@$uid.service
  agent=$manager/agent.slice
  for slice in "$root" "$user" "$manager"; do cgroup_file "$slice" memory.low 2147483648; done
  cgroup_file "$agent" memory.low max
  mkdir -p "$TEAM_CGROUP_ROOT/proc"
  local mounts=$TEAM_CGROUP_ROOT/proc/mounts
  echo 'cgroup2 /sys/fs/cgroup cgroup2 rw,nosuid,nsdelegate,memory_recursiveprot 0 0' >"$mounts"
  check_says PASS
  local unit step="Daniel runs the root step in sops/resources.md"
  for slice in "$root" "$user" "$manager" "$agent"; do
    unit=${slice##*/}
    cgroup_file "$slice" memory.low 0
    if [[ $unit == agent.slice ]]; then
      check_says WARN "memory.low of $unit is 0 bytes, under lead_memory_gib's 2 GiB" "systemctl --user daemon-reload"
    else
      check_says WARN "memory.low of $unit is 0 bytes, under lead_memory_gib's 2 GiB" "$step"
    fi
    cgroup_file "$slice" memory.low 2147483648
  done
  cgroup_file "$root" memory.low 0
  echo 'cgroup2 /sys/fs/cgroup cgroup2 rw,nosuid,nsdelegate 0 0' >"$mounts"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c '[.problems[] | .reason]' <<<"$output")" \
    '["memory.low of user.slice is 0 bytes, under lead_memory_gib'"'"'s 2 GiB","/sys/fs/cgroup is mounted without memory_recursiveprot"]'
  # With lead_memory_gib 0 there is no memory to protect.
  echo '{"base_cores": 9, "lead_memory_gib": 0}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-capacity install
  check_says PASS
}

@test "check warns when a lead's scope holds under half of the memory of its processes' own, leaving file pages and unread figures out" {
  base_set
  run_bin -0 team-capacity install
  level_applied manual full 1080
  local scope pid
  scope=$(user_cgroup agent-lead-c0ffee00.scope agent-lead.slice)
  session_tree 100
  sessions "c0ffee00 coordinator 100"
  for pid in 99 100 101 102; do
    echo "0::$scope" >"$TEAM_CGROUP_ROOT/proc/$pid/cgroup"
  done
  cgroup_file "$scope" cgroup.procs $'100\n101'
  # The processes have 400 MiB of their own: 300 MiB of it resident, 100 MiB swapped.
  printf '%s\n' 'Rss: 999999 kB' 'Anonymous: 204800 kB' 'SwapPss: 51200 kB' >"$TEAM_CGROUP_ROOT/proc/100/smaps_rollup"
  printf '%s\n' 'Anonymous: 102400 kB' 'SwapPss: 51200 kB' >"$TEAM_CGROUP_ROOT/proc/101/smaps_rollup"
  check_says PASS
  cgroup_file "$scope" memory.stat $'anon 104857600\nfile 900000000'
  check_says PASS
  cgroup_file "$scope" memory.swap.current 0
  check_says WARN "coordinator c0ffee00's scope holds 100 MiB of its processes' 400 MiB of memory of their own" \
    "start that session again with its launcher"
  cgroup_file "$scope" memory.stat $'anon 209715200\nfile 0'
  cgroup_file "$scope" memory.swap.current 104857600
  check_says PASS
  # A scope that ends between the reads of it: no line about it, and check still gives its verdict.
  cgroup_file "$scope" memory.stat $'anon 104857600\nfile 0'
  cgroup_file "$scope" memory.swap.current 0
  shadow awk "[[ \${!#} != */agent-lead-c0ffee00.scope/memory.stat ]] || rm -f $(printf %q "$TEAM_CGROUP_ROOT/sys/fs/cgroup$scope/cgroup.procs")"
  check_says PASS
  [[ ! -e $TEAM_CGROUP_ROOT/sys/fs/cgroup$scope/cgroup.procs ]]
}
@test "on Linux check passes with the systemd backend's words, and its JSON names the backend on every verdict" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  base_set
  run_bin -0 team-capacity install
  level_applied manual full 1080
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c '[.os, .backend, .verdict, .reason]' <<<"$output")" '["linux","systemd","PASS","manual, full (90%): no reading of the machine'"'"'s load yet, so no budget; load 0.5 per core; systemd backend: agent-team.slice holds the team, 0 live team sessions in it"]'
  run_bin -0 team-capacity check
  assert_equal "$output" "PASS manual, full (90%): no reading of the machine's load yet, so no budget; load 0.5 per core; systemd backend: agent-team.slice holds the team, 0 live team sessions in it"
  # A warning and a failure keep their reasons, and name the backend too.
  rm "$UNITS/agent-team.slice"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c '[.backend, .verdict, .reason]' <<<"$output")" '["systemd","WARN","manual, full (90%): no reading of the machine'"'"'s load yet, so no budget; load 0.5 per core; agent-team.slice is not installed"]'
  mkdir -p "$HOME/.config/agent-team"
  echo '{"full_share": 2}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c '[.backend, .verdict]' <<<"$output")" '["systemd","FAIL"]'
}

@test "on macOS install and place are no-ops said once, and check passes with the macOS text" {
  as_macos
  base_set
  session_tree 100
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-planner 200"
  run_bin -0 --separate-stderr team-capacity install
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: no cgroups on macOS: nothing to install"
  run_bin -0 --separate-stderr team-capacity place
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: no cgroups on macOS: no session is placed"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c . <<<"$output")" '{"os":"macos","backend":"macos","verdict":"PASS","reason":"manual, full (90%): no reading of the machine'"'"'s load yet, so no budget; load 0.5 per core; macOS backend, admission and stow only: no cgroups, so no hard CPU or memory limit holds the team'"'"'s sessions, heavy runs or gate; the team'"'"'s containers'"'"' CPU is held with docker update, and their memory within Docker Desktop'"'"'s VM","fix":"","problems":[]}'
  assert_equal "$(stub_calls systemctl)$(stub_calls busctl)$(stub_calls claude)" ""
  [[ ! -e $UNITS/agent-team.slice && ! -e $UNITS/agent-lead.slice && ! -e $UNITS/agent.slice ]]
  # A warning and a failure keep the any-OS reasons, and name the backend too.
  mkdir -p "$HOME/.local/state/agent-team/slots"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c '[.backend, .verdict, .reason]' <<<"$output")" '["macos","WARN","manual, full (90%): no reading of the machine'"'"'s load yet, so no budget; load 0.5 per core; ~/.local/state/agent-team/slots is no longer read: levels replaced the task slots"]'
  mkdir -p "$HOME/.config/agent-team"
  echo '{"full_share": 2}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-capacity check --json
  assert_equal "$(jq -c '[.backend, .verdict]' <<<"$output")" '["macos","FAIL"]'
}


# A machine with work for sample to read: the fixture registry, T7 holding Conventioner's slot 1
# and T9 agent-team's worktree 2, and the stub docker, whose team stack conventioner-2 runs for
# T7's worktree.
sample_machine() {
  load_docker
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  T7_WT=$HOME/.treehouse/Conventioner-d4c77a/1/Conventioner
  T9_WT=$HOME/agent-team/.claude/worktrees/2
  opened T7 conventioner "$T7_WT"
  opened T9 agent-team "$T9_WT"
  docker_stub "$T7_WT"
}

# The docker helpers, loaded only by the tests that read stacks.
load_docker() {
  # shellcheck source=tests/helpers/docker.bash
  source "$BATS_TEST_DIRNAME/helpers/docker.bash"
}

# Log the task <task> opened in <project> with its worktree <path>.
opened() {
  jq -cn --arg task "$1" --arg p "$2" --arg wt "$3" --arg b "feat/$1-work" \
    '{ts: "2026-11-01T10:00:00Z", task: $task, event: "opened", project: $p, path: "feature", type: "feat", title: "Work",
      branch: $b, base: "dev", base_sha: "abc1234", worktree: $wt}' >>"$TEAM_HOME/ledger.jsonl"
}

# proc <pid> <parent pid> <resident MiB> <CPU seconds> <directory or -> [<cgroup> [<swap MiB>]]: a
# process of the simulated machine (TEAM_READING_PROCS), its directory unreadable for -, with a
# 7th column of swap in KiB only when <swap MiB> is given.
proc() {
  local dir=$5
  [[ $dir != - ]] || dir=''
  printf '%s\t%s\t%s\t%s\t%s\t%s' "$1" "$2" $(($3 * 1024)) "$4" "$dir" "${6:-}" >>"$TEAM_READING_PROCS"
  [[ -z ${7:-} ]] || printf '\t%s' $(($7 * 1024)) >>"$TEAM_READING_PROCS"
  echo >>"$TEAM_READING_PROCS"
}

# unit <unit> <property>=<value>...: what the user manager reports of <unit>.
unit() {
  local pair state=$HOME/.fake-systemd
  mkdir -p "$state"
  for pair in "${@:2}"; do echo "${pair#*=}" >"$state/$1.${pair%%=*}"; done
}

# Move every stored reading, the kept state's times and the snapshot <seconds> into the past, so
# the next sample is not within a minute of the last and reads the CPU against the snapshot.
age_by() {
  local file
  for file in "$STATE_DIR/readings.jsonl" "$STATE_DIR/live.json"; do
    [[ -e $file ]] || continue
    jq -c --argjson s "$1" 'walk(if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")
      then fromdateiso8601 - $s | todate else . end)' "$file" >"$file.new"
    mv "$file.new" "$file"
  done
  [[ ! -e $STATE_DIR/procs.tsv ]] || touch -d "@$(($(date +%s) - $1))" "$STATE_DIR/procs.tsv"
}

MIB=1048576
GIB=1073741824

# cgroup_memory <unit> <current MiB> <file MiB> [<shmem MiB>] [<slice>]: <unit>'s cgroup, in
# <slice> when it is a scope or service, as the user manager reports its ControlGroup, holding
# <current MiB> (its memory.current) of which <file MiB> is page cache (memory.stat's file, of
# which <shmem MiB>, default 0, is shared memory) and the rest anonymous memory.
cgroup_memory() {
  local path dir shmem=${4:-0}
  path=$(user_cgroup "$1" ${5:+"$5"})
  dir=$TEAM_CGROUP_ROOT/sys/fs/cgroup$path
  unit "$1" "ControlGroup=$path"
  mkdir -p "$dir"
  echo $(($2 * MIB)) >"$dir/memory.current"
  printf 'anon %d\nfile %d\nkernel 0\nshmem %d\n' $((($2 - $3 + shmem) * MIB)) $(($3 * MIB)) $((shmem * MIB)) >"$dir/memory.stat"
}

# cgroup_swap <unit> <swap MiB> [<slice>]: <unit>'s cgroup, in <slice> when it is a scope or
# service, also holds <swap MiB> of swap (its memory.swap.current). Call it after cgroup_memory,
# which makes the directory; a unit with no call has no memory.swap.current at all.
cgroup_swap() {
  local path
  path=$(user_cgroup "$1" ${3:+"$3"})
  echo $(($2 * MIB)) >"$TEAM_CGROUP_ROOT/sys/fs/cgroup$path/memory.swap.current"
}

# hold_heavy <holder line>: the heavy-run lock held, as a team-heavy run holds it, with <holder
# line> in it, until the test ends or closes HEAVY_FD.
hold_heavy() {
  mkdir -p "$HOME/.local/state/agent-team"
  echo "$1" >"$HOME/.local/state/agent-team/heavy.lock"
  exec {HEAVY_FD}<"$HOME/.local/state/agent-team/heavy.lock"
  flock -x "$HEAVY_FD"
}

# run_uses <id> <use GiB> <peak GiB>: what the sampler of the run <id> last wrote.
run_uses() {
  echo "$(($2 * GIB)) $(($3 * GIB))" >"$STATE_DIR/runs/$1/use"
}

# run_change <id> <jq filter>: the filter applied to the run <id>'s entry.
run_change() {
  local entry=${STATE_DIR:?}/runs/$1/entry.json
  jq -c --argjson gib "$GIB" "$2" "$entry" >"$entry.new"
  mv "$entry.new" "$entry"
}

# run_entry <id> <kind> <pid> <use MiB> [<jq filter>]: an entry of the run table, as team-heavy
# makes one, admitted now and held until the test ends or closes RUN_FD: exclusive for a heavy:
# kind and not for a test: one, of T7, at <use MiB> of use and peak; the filter applied to it.
run_entry() {
  local dir=$STATE_DIR/runs/$1 exclusive=false
  [[ $2 != heavy:* ]] || exclusive=true
  mkdir -p "$dir"
  exec {RUN_FD}>"$dir/lock"
  flock -x "$RUN_FD"
  jq -cn --arg id "$1" --arg kind "$2" --argjson pid "$3" --argjson exclusive "$exclusive" '
    (now | floor | todate) as $now
    | {id: $id, kind: $kind, seed_kind: null, exclusive: $exclusive, task: "T7", role: "builder",
       label: "tests/run in ~/t7", pid: $pid, since: $now, asked: null, state: "admitted",
       estimate_bytes: null, admitted: $now} | '"${5:-.}" >"$dir/entry.json"
  echo "$(($4 * MIB)) $(($4 * MIB))" >"$dir/use"
}

# busy_reading [<jq filter>]: a stored reading, taken now, of a 32 GiB machine whose other programs
# use 8 GiB, with T7's builder using 1 GiB, T7's conventioner-2 stack 2 GiB of its 3 GiB of
# mem_limits and the gate running a pipeline at 1 GiB, the filter applied to it.
busy_reading() {
  mkdir -p "$STATE_DIR"
  jq -cn --argjson gib "$GIB" '
    {at: (now | floor | todate), os: "linux", docker: true,
     memory: {total: (32 * $gib), available: (20 * $gib), team: (4 * $gib), others: (8 * $gib)}, cpu: null,
     systemd: true, sessions: true,
     tasks: [{task: "T7", memory: (3 * $gib), cpu: null, cpu_nsec: null,
              sessions: [{id: "a1b2c3d4", role: "builder", memory: $gib, cpu_seconds: 10, runs: 0}],
              stacks: [{name: "conventioner-2", memory: (2 * $gib), cpu: 0}]}],
     stacks: [{name: "conventioner-2", class: "team", task: "T7", project: "conventioner", memory: (2 * $gib), cpu: 0,
               limits: (3 * $gib)}],
     runs: [], gate: {running: true, memory: $gib, cpu_seconds: 5}} | '"${1:-.}" >>"$STATE_DIR/readings.jsonl"
}

# level <level>: a level record of manual mode at <level>, made now.
level() {
  jq -cn --arg level "$1" '{ts: (now | floor | todate), mode: "manual", level: $level, by: "Daniel", machine: "home-pc"}' \
    >>"$TEAM_HOME/level.jsonl"
}

# Move every kept admission <seconds> into the past.
age_admissions() {
  jq -c --argjson s "$1" 'map(.at |= (fromdateiso8601 - $s | todate))' "$STATE_DIR/admitted.json" >"$STATE_DIR/admitted.json.new"
  mv "$STATE_DIR/admitted.json.new" "$STATE_DIR/admitted.json"
}

# The reservations of status --json, one compact [part, kind, task, GiB] per item.
reserved_items() {
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" status --json |
    jq -c --argjson gib "$GIB" '.reserved.items[] | [.part, .kind, .task, (.bytes / $gib | . * 100 | round / 100)]'
}

# The split of status --json's reservations, each part in GiB, the total first.
reserved_split() {
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" status --json |
    jq -c --argjson gib "$GIB" '.reserved | del(.items) | map_values(. / $gib | . * 100 | round / 100)'
}

# team_reading <others GiB> [<session>...]: a stored reading, taken now, of a 32 GiB machine whose
# other programs use <others GiB>, with no stack, gate or run, and each <session>, "<task>
# <role> <id> <GiB>", live. At full the team's budget is the 28 GiB the others and reserve_gib
# leave less <others GiB>, below 28.8 GiB.
team_reading() {
  mkdir -p "$STATE_DIR"
  printf '%s\n' "${@:2}" | jq -Rnc --argjson gib "$GIB" --argjson others "$1" '
    [inputs | select(. != "") | split(" ") | {task: .[0], role: .[1], id: .[2], memory: (.[3] | tonumber * $gib | round)}] as $s
    | {at: (now | floor | todate), os: "linux", docker: true,
       memory: {total: (32 * $gib), available: ((32 - $others) * $gib | round), team: ([$s[].memory] | add // 0),
                others: ($others * $gib | round)}, cpu: null,
       systemd: true, sessions: true,
       tasks: [$s | group_by(.task)[] | {task: .[0].task, memory: ([.[].memory] | add), cpu: null, cpu_nsec: null,
                sessions: map({id, role, memory, cpu_seconds: 1, runs: 0}), stacks: []}],
       stacks: [], runs: [], gate: {running: false, memory: 0, cpu_seconds: 0}}' >>"$STATE_DIR/readings.jsonl"
}

@test "sample on Linux: each task's use is its slice's, its processes outside the slice and its stacks, each session its scope's" {
  sample_machine
  local t7_scope t9_slice
  t7_scope=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  t9_slice=$(user_cgroup agent-team-T9-0dd0ba11.scope agent-team-T9.slice)
  # T7's builder in its scope, with a test run below it; a shell in T7's worktree the slice does
  # not hold, and its child in /tmp.
  proc 100 99 512 60 "$T7_WT" "$t7_scope"
  proc 101 100 256 30 /tmp "$t7_scope"
  proc 102 1 100 5 "$T7_WT/src" "/user.slice/user-1000.slice/session-2.scope"
  proc 103 102 50 1 /tmp "/user.slice/user-1000.slice/session-2.scope"
  # T9's reviewer, not placed, so its tree is what it uses; a heavy run in T9's slice, directory
  # unreadable.
  proc 200 1 300 40 "$T9_WT"
  proc 201 200 20 2 "$T9_WT"
  proc 210 1 64 3 - "$t9_slice"
  # The coordinator in the team home, the team's but no task's; another program.
  proc 300 1 400 9 "$TEAM_HOME"
  proc 400 1 2048 99 /
  # A load check's T0 session, no task's work.
  proc 500 1 300 4 /tmp
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-reviewer 200" "c0ffee00 coordinator 300" "deadbeef T11-builder 999" "e0e0e0e0 T0-planner 500"
  # Each cgroup's use is its working set: T7's slice holds 4 GiB of page cache beside its 1 GiB,
  # and its builder's scope 4 GiB, 100 MiB of it shared memory, which counts.
  unit agent-team-T7.slice CPUUsageNSec=90000000000
  cgroup_memory agent-team-T7.slice 5120 4096
  unit agent-team-T7-a1b2c3d4.scope CPUUsageNSec=85000000000
  cgroup_memory agent-team-T7-a1b2c3d4.scope 4996 4296 100 agent-team-T7.slice
  unit agent-team-T9.slice CPUUsageNSec=3000000000
  cgroup_memory agent-team-T9.slice 70 0
  # The heavy run's entry in the run table, with the use its own sampler wrote.
  run_entry r1 heavy:tests-run 210 60 '.task = "T9"'
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  local reading
  reading=$(cat "$STATE_DIR/readings.jsonl")
  assert_equal "$(jq -c --argjson mib "$MIB" '.runs | map([.id, .task, .pid, .memory / $mib])' <<<"$reading")" '[["r1","T9",210,60]]'
  assert_equal "$(jq -c '[.os, .systemd, .sessions, .docker, (.tasks | map(.task))]' <<<"$reading")" \
    '["linux",true,true,true,["T7","T9"]]'
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks[0] | [.memory - 1024 * $mib - 150 * $mib, .cpu, .cpu_nsec, .stacks]' <<<"$reading")" \
    '[628935884,null,90000000000,[{"name":"conventioner-2","memory":628935884,"cpu":0}]]'
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks[0].sessions | map(.memory /= $mib)' <<<"$reading")" \
    '[{"id":"a1b2c3d4","role":"builder","memory":800,"swap":0,"cpu_seconds":85,"runs":0}]'
  # T9's slice holds only the heavy run; its reviewer's tree is outside it.
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks[1] | [.memory / $mib, (.sessions | map(.memory /= $mib)), .stacks]' <<<"$reading")" \
    '[390,[{"id":"b1b2c3d4","role":"reviewer","memory":320,"swap":0,"cpu_seconds":42,"runs":0}],[]]'
  assert_equal "$(jq -c --arg home "$HOME" '.stacks | map(.worktree |= sub("^" + $home; "~"))' <<<"$reading")" \
    '[{"name":"conventioner-2","class":"team","task":"T7","project":"conventioner","worktree":"~/.treehouse/Conventioner-d4c77a/1/Conventioner","kind":"dev","memory":628935884,"cpu":0,"limits":1879048192,"in_use":null},{"name":"nmtest-1895520","class":"gate","task":null,"project":null,"worktree":"~/.no-mistakes/worktrees/01KQ3V2M8Z/Conventioner","kind":"gate","memory":315621376,"cpu":0,"limits":536870912,"in_use":false}]'
  # The machine's part: the team's processes by directory, descent and slice, the heavy run in T9's
  # slice among them though its directory cannot be read.
  assert_equal "$(jq -c --argjson mib "$MIB" '[.memory.total, .memory.team - 628935884 - 315621376, .cpu]' <<<"$reading" |
    jq -c --argjson mib "$MIB" '.[1] /= $mib')" '[34359738368,1702,null]'
  # One systemctl call for the team's slice, every task's slice and every live team session's scope.
  assert_equal "$(stub_calls systemctl)" \
    '["--user","show","-p","Id,ControlGroup,CPUUsageNSec","agent-team.slice","agent-team-teamd.service","agent-lead.slice","agent-team-T7.slice","agent-team-T9.slice","agent-team-T7-a1b2c3d4.scope","agent-team-T9-b1b2c3d4.scope"]'
}

@test "sample: a cgroup's use is its working set, so page cache never counts and a group it cannot read counts its processes" {
  sample_machine
  local scope
  scope=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  # A finished builder whose scope holds 4 GiB of cached reads and no anonymous memory; a reviewer
  # whose scope's memory.stat is gone, so its tree counts; shared memory above the cache counts
  # whole, the cache never below 0.
  proc 100 99 512 60 "$T7_WT" "$scope"
  proc 200 1 300 40 "$T9_WT" "$(user_cgroup agent-team-T9-b1b2c3d4.scope agent-team-T9.slice)"
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-reviewer 200"
  cgroup_memory agent-team-T7.slice 4096 4096
  cgroup_memory agent-team-T7-a1b2c3d4.scope 4096 4096 0 agent-team-T7.slice
  cgroup_memory agent-team-T9.slice 300 200 250
  cgroup_memory agent-team-T9-b1b2c3d4.scope 300 0 0 agent-team-T9.slice
  rm "$TEAM_CGROUP_ROOT/sys/fs/cgroup$(user_cgroup agent-team-T9-b1b2c3d4.scope agent-team-T9.slice)/memory.stat"
  run_bin -0 team-capacity status
  assert_contains "$output" "  T7: 0.6 GiB; builder a1b2c3d4 0.0 GiB, stack conventioner-2 0.6 GiB"
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib),
      (.sessions | map(.memory / $mib))])' "$STATE_DIR/readings.jsonl")" '[["T7",0,[0]],["T9",300,[300]]]'
}

@test "sample: a session placed again in its own pid's scope uses that scope's, one in neither of its scopes its tree, and what an old scope holds is its task's" {
  sample_machine
  local old new
  old=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  new=$(user_cgroup agent-team-T7-a1b2c3d4-100.scope agent-team-T7.slice)
  # The browser T7's builder's first process left, in its old scope, and the restarted builder in
  # its own pid's scope; T9's reviewer, restarted and not placed again yet, runs in neither of its
  # scopes, so it uses its tree, not what its old scope still holds.
  proc 150 1 1024 30 /tmp "$old"
  proc 100 99 512 60 "$T7_WT" "$new"
  proc 200 1 300 40 "$T9_WT" "/user.slice/user-1000.slice/session-2.scope"
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-reviewer 200"
  cgroup_memory agent-team-T7.slice 1536 0
  cgroup_memory agent-team-T7-a1b2c3d4.scope 1024 0 0 agent-team-T7.slice
  cgroup_memory agent-team-T9-b1b2c3d4.scope 2048 0 0 agent-team-T9.slice
  unit agent-team-T9-b1b2c3d4.scope CPUUsageNSec=900000000000
  cgroup_memory agent-team-T7-a1b2c3d4-100.scope 512 0 0 agent-team-T7.slice
  unit agent-team-T7-a1b2c3d4-100.scope CPUUsageNSec=60000000000
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib),
      (.sessions | map([.id, .memory / $mib, .cpu_seconds]))])' "$STATE_DIR/readings.jsonl")" \
    '[["T7",1536,[["a1b2c3d4",512,60]]],["T9",300,[["b1b2c3d4",300,40]]]]'
  assert_equal "$(stub_calls systemctl)" \
    '["--user","show","-p","Id,ControlGroup,CPUUsageNSec","agent-team.slice","agent-team-teamd.service","agent-lead.slice","agent-team-T7.slice","agent-team-T9.slice","agent-team-T7-a1b2c3d4-100.scope"]'
}

@test "sample: a newest reading stamped 5 minutes ahead of the clock is stale and a reading is taken, while one 30 seconds ahead still holds" {
  sample_machine
  proc 100 99 512 60 "$T7_WT"
  sessions "a1b2c3d4 T7-builder 100"
  run_bin -0 team-capacity sample
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 1
  # A reading stamped over 60 seconds in the future (the clock was put back since) must not hold the
  # sampling back.
  age_by -30
  run_bin -0 team-capacity sample
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 1
  age_by -270
  run_bin -0 team-capacity sample
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 2
}

@test "sample: a cgroup's use is its working set plus its swap, a task and a session carry swap, and a group with no swap file reads as before" {
  sample_machine
  local scope
  scope=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  # T7's slice holds 1.5 GiB in use and 0.5 GiB swapped out, its builder's scope 1 GiB and 0.25
  # GiB of it; T9's reviewer's scope has no memory.swap.current, so it counts its working set.
  proc 100 99 512 60 "$T7_WT" "$scope"
  proc 200 1 300 40 "$T9_WT" "$(user_cgroup agent-team-T9-b1b2c3d4.scope agent-team-T9.slice)"
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-reviewer 200"
  cgroup_memory agent-team-T7.slice 1536 0
  cgroup_swap agent-team-T7.slice 512
  cgroup_memory agent-team-T7-a1b2c3d4.scope 1024 0 0 agent-team-T7.slice
  cgroup_swap agent-team-T7-a1b2c3d4.scope 256 agent-team-T7.slice
  cgroup_memory agent-team-T9.slice 300 0
  cgroup_memory agent-team-T9-b1b2c3d4.scope 300 0 0 agent-team-T9.slice
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib), .swap / $mib,
      (.sessions | map([.id, .memory / $mib, .swap / $mib]))])' "$STATE_DIR/readings.jsonl")" \
    '[["T7",2048,512,[["a1b2c3d4",1280,256]]],["T9",300,0,[["b1b2c3d4",300,0]]]]'
}

@test "sample: a process tree's use adds its processes' swap, a task and a session carry it, and the team's swap is none of the others' nor part of memory.team" {
  sample_machine
  # T7's builder (512 MiB, 64 swapped out) and its child (256, 32), a shell outside any slice in
  # T7's worktree (100, 16), T9's reviewer with no swap column (300) and its child (20), the
  # coordinator in the team home (400, 8) and another program (2048, 500) that is not the team's.
  proc 100 99 512 60 "$T7_WT" "" 64
  proc 101 100 256 30 /tmp "" 32
  proc 102 1 100 5 "$T7_WT/src" "" 16
  proc 200 1 300 40 "$T9_WT"
  proc 201 200 20 2 "$T9_WT"
  proc 300 1 400 9 "$TEAM_HOME" "" 8
  proc 400 1 2048 99 / "" 500
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-reviewer 200"
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib), .swap / $mib,
      (.sessions | map([.id, .memory / $mib, .swap / $mib]))])' "$STATE_DIR/readings.jsonl")" \
    '[["T7",980,112,[["a1b2c3d4",864,96]]],["T9",320,0,[["b1b2c3d4",320,0]]]]'
  # The team's swap is its processes' alone: 64 + 32 + 16 + 8 MiB, not the other program's 500.
  assert_equal "$(jq -c '.memory.team_swap / 1048576' "$STATE_DIR/readings.jsonl")" 120
  # The same machine with no swap column: the RAM the team and the others use is the same, and
  # the team's swap is 0.
  local with_swap
  with_swap=$(jq -c '.memory | [.team, .others]' "$STATE_DIR/readings.jsonl")
  cut -f1-6 "$TEAM_READING_PROCS" >"$TEAM_READING_PROCS.new"
  mv "$TEAM_READING_PROCS.new" "$TEAM_READING_PROCS"
  age_by 120
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '.memory | [.team, .others]')" "$with_swap"
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '[.memory.team_swap, ([.tasks[].swap] | add)]')" '[0,0]'
}

@test "sample: the slice's /tmp files that no process maps are the reading's team_tmpfs, and memory.team and the others' stay as they were" {
  local stat before
  sample_machine
  proc 100 99 512 60 "$T7_WT"
  # No cgroup of the slice to read: 0, as on macOS.
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c '.memory.team_tmpfs' "$STATE_DIR/readings.jsonl")" 0
  before=$(jq -c '.memory | [.team, .others]' "$STATE_DIR/readings.jsonl")
  # Of 900 MiB of files in /tmp, up to 250 are mapped, so in a process's memory already.
  cgroup_memory agent-team.slice 3000 1500 900
  stat=$TEAM_CGROUP_ROOT/sys/fs/cgroup$(user_cgroup agent-team.slice)/memory.stat
  echo "file_mapped $((250 * MIB))" >>"$stat"
  age_by 120
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '.memory | [.team_tmpfs / 1048576, [.team, .others]]')" "[650,$before]"
  # More mapped than /tmp holds, as when the mapped files are programs on disk.
  cgroup_memory agent-team.slice 3000 1500 100
  echo "file_mapped $((250 * MIB))" >>"$stat"
  age_by 120
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '.memory.team_tmpfs')" 0
  # What is mapped is not said, so what is not cannot be told.
  cgroup_memory agent-team.slice 3000 1500 900
  age_by 120
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '.memory.team_tmpfs')" 0
}

@test "sample: a process in the team's slice is the team's whatever its directory, as the compile server's are" {
  sample_machine
  run_bin -0 team-capacity sample
  local without
  without=$(jq -c '.memory | [.team, .others]' "$STATE_DIR/readings.jsonl")
  # The server in the user's home, where the user manager starts it, and a compile of its in a
  # dependency's source: neither directory is a team path, and neither descends from one.
  local server=/agent.slice/agent-team.slice/agent-team-sccache.service
  proc 300 1 1024 0 "$HOME" "$server"
  proc 301 300 512 0 "$HOME/.cargo/registry/src/x" "$server"
  age_by 120
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c --argjson was "$without" --argjson mib "$MIB" \
    '.memory | [(.team - $was[0]) / $mib, ($was[1] - .others) / $mib]')" '[1536,1536]'
}

@test "sample: the gate's use adds its processes' swap, and a session read by its tree leaves out an admitted run's" {
  sample_machine
  proc 100 99 512 60 "$T7_WT"
  proc 110 100 50 1 "$T7_WT" "" 10
  proc 111 110 1000 100 "$T7_WT" "" 200
  proc 500 1 600 100 "$HOME/.no-mistakes/worktrees/af267dfa548d/01RUN" "" 50
  run_entry r1 heavy:tests-run 110 1260
  sessions "a1b2c3d4 T7-builder 100"
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '[.gate.memory / $mib, .tasks[0].sessions[0].memory / $mib, .tasks[0].swap / $mib]' \
    "$STATE_DIR/readings.jsonl")" '[650,512,210]'
}

@test "on Linux a real reading takes a process's swap from TEAM_READING_PSS's third column, a missing column is 0, and without the seam it is read from SwapPss" {
  [[ $(command -p uname -s) == Linux ]] || skip "PSS is read on Linux only"
  sample_machine
  unset TEAM_MEMINFO TEAM_READING_PROCS TEAM_READING_CPUS
  local sleeper sleeper_rss listed
  sleeper_in "$T7_WT"
  listed=$sleeper
  sleeper_in "$T9_WT"
  local pss=$BATS_TEST_TMPDIR/pss
  printf '%s\t7\t3\n' "$listed" >"$pss"
  TEAM_READING_PSS=$pss run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  assert_equal "$(jq -c '(.tasks | INDEX(.task)) as $tasks | [($tasks.T7.memory - ([$tasks.T7.stacks[].memory] | add // 0)), $tasks.T7.swap, $tasks.T9.swap, .memory.team_swap]' \
    "$STATE_DIR/readings.jsonl")" '[10240,3072,0,3072]'
  # Without the seam the reading is of /proc/<pid>/smaps_rollup, which a process without a SwapPss
  # line (or one that swaps nothing) gives 0.
  age_by 120
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '[.memory.team_swap | type, (. >= 0)]')" '["number",true]'
}

@test "sample: a task's CPU is its slice's since the newest reading and its processes' outside the slice since the snapshot" {
  sample_machine
  docker_state stats 'map(if .Name == "conventioner-2-mongodb-1" then .CPUPerc = "50.00%" else . end)'
  local scope
  scope=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  proc 100 99 512 60 "$T7_WT" "$scope"
  proc 102 1 100 5 "$T7_WT/src"
  proc 200 1 300 40 "$T9_WT"
  sessions "a1b2c3d4 T7-builder 100" "b1b2c3d4 T9-reviewer 200"
  unit agent-team-T7.slice MemoryCurrent=$((1024 * MIB)) CPUUsageNSec=90000000000
  run_bin -0 team-capacity sample
  # With no snapshot, no CPU.
  assert_equal "$(jq -c '[.tasks[].cpu]' "$STATE_DIR/readings.jsonl")" '[null,null]'
  # Five minutes later: T7's slice used 150 s, its shell outside it 25 s, its stack 50.12% of a
  # core;
  # T9, with no slice, its processes' 60 s.
  age_by 300
  : >"$TEAM_READING_PROCS"
  proc 100 99 512 200 "$T7_WT" "$scope"
  proc 102 1 100 30 "$T7_WT/src"
  proc 200 1 300 100 "$T9_WT"
  unit agent-team-T7.slice CPUUsageNSec=240000000000
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '.cpu.seconds as $s | [.cpu.seconds >= 300,
      (.tasks[0].cpu == ((175 / $s + 0.5012) * 100 | round / 100)), (.tasks[1].cpu == ((60 / $s) * 100 | round / 100)),
      .tasks[0].cpu_nsec]')" '[true,true,true,240000000000]'
}

# The machine's CPU time, as /proc/stat's cpu line says it, in ticks of a hundredth of a second:
# proc_stat <user> <nice> <system> <idle> <iowait> <irq> <softirq> [<steal>], each in seconds
proc_stat() {
  local seconds line=cpu
  for seconds; do line+=" $((seconds * 100))"; done
  mkdir -p "$TEAM_CGROUP_ROOT/proc"
  printf '%s\ncpu0 1 1 1 1 1 1 1 1\n' "$line" >"$TEAM_CGROUP_ROOT/proc/stat"
}

# The newest reading's steal, busy and idle cores, each times its seconds, so CPU seconds.
host_seconds() {
  tail -n 1 "$STATE_DIR/readings.jsonl" |
    jq -c '.cpu.seconds as $s | [.cpu | .steal, .busy, .idle | if . == null then null else . * $s | round end]'
}

@test "sample: the machine's steal, busy and idle cores since the reading before, null with none before or no steal figure" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  proc_stat 1000 1000 1000 1000 1000 1000 1000 1000
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c '.cpu' "$STATE_DIR/readings.jsonl")" null
  age_by 300
  # Busy is user, nice, system, irq and softirq: 60 + 30 + 45 + 6 + 9; idle is idle and iowait.
  proc_stat 1060 1030 1045 1540 1060 1006 1009 1600
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" |
    jq -c '.cpu.seconds as $s | .cpu == {cpus: .cpu.cpus, seconds: $s, stacks: 0, team: 0, others: 0,
      steal: (600 / $s * 100 | round / 100), busy: (150 / $s * 100 | round / 100),
      idle: (600 / $s * 100 | round / 100), steady: {sessions: 0, containers: 0, coordinator: 0}}')" true
  # A kernel that says no steal figure, one whose counters began again, and none to read.
  age_by 300
  proc_stat 2000 2000 2000 2000 2000 2000 2000
  run_bin -0 team-capacity sample
  assert_equal "$(host_seconds)" '[null,null,null]'
  age_by 300
  proc_stat 2100 2000 2000 2000 2000 2000 2000 2000
  run_bin -0 team-capacity sample
  assert_equal "$(host_seconds)" '[null,null,null]'
  age_by 300
  proc_stat 1 1 1 1 1 1 1 1
  run_bin -0 team-capacity sample
  assert_equal "$(host_seconds)" '[null,null,null]'
  age_by 300
  rm "$TEAM_CGROUP_ROOT/proc/stat"
  run_bin -0 team-capacity sample
  assert_equal "$(host_seconds)" '[null,null,null]'
}

# team_cpu_machine <slice CPU seconds> <builder's> <outside shell's> <in-slice stranger's> <other
# program's>:
# the processes of sample_machine's T7 at those cumulative CPU seconds, and the team slice's
# counter:
# its builder in its scope, a shell in its worktree outside the slice, a process in the builder's
# scope whose directory is no team path, and another program. The stacks use 50% of a core.
team_cpu_machine() {
  local scope
  scope=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  : >"$TEAM_READING_PROCS"
  proc 100 99 512 "$2" "$T7_WT" "$scope"
  proc 102 1 100 "$3" "$T7_WT/src"
  proc 104 1 10 "$4" /tmp "$scope"
  proc 400 1 2048 "$5" /
  sessions "a1b2c3d4 T7-builder 100"
  docker_state stats 'map(.CPUPerc = (if .Name == "conventioner-2-mongodb-1" then "50.00%" else "0.00%" end))'
  unit agent-team.slice CPUUsageNSec="$1"000000000
}

# The newest reading's [team_cpu_nsec, cpu.team == <team CPU seconds> / seconds + 0.5,
# cpu.others == max(<others' CPU seconds> / seconds - 0.5, 0)], each to hundredths.
team_cpu_of() {
  tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c --argjson team "$1" --argjson others "$2" '
    def h: . * 100 | round / 100;
    .cpu.seconds as $s
    | [.team_cpu_nsec, .cpu.team == ($team / $s + 0.5 | h),
       .cpu.others == ([$others / $s - 0.5, 0] | max | h)]'
}

@test "sample: the team's CPU is its slice's rise since the newest reading and its processes' outside the slice since the snapshot" {
  sample_machine
  team_cpu_machine 1000 60 5 10 100
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c '[.team_cpu_nsec, .cpu]' "$STATE_DIR/readings.jsonl")" '[1000000000000,null]'
  # Five minutes later the slice used 2,370 s, though its processes alive now used 140 s and 40 s
  # of their own: the rest ran in processes that ended between the readings. The shell outside
  # the slice used 25 s, the other program 300 s; the stranger in the slice is the team's.
  age_by 300
  team_cpu_machine 3370 200 30 50 400
  run_bin -0 team-capacity sample
  assert_equal "$(team_cpu_of 2395 300)" '[3370000000000,true,true]'
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c .cpu.stacks)" 0.5
  # team-level shows it as the team's cores.
  local cores
  cores=$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -r '.cpu.team * 10 | round / 10 | tostring')
  run_bin -0 team-level status --stored
  assert_contains "$output" "the team uses "
  assert_contains "$output" " and $cores cores"
}

@test "sample: with a prior reading that has no team_cpu_nsec, the team's CPU is its processes', and the next reading is the slice's" {
  sample_machine
  team_cpu_machine 1000 60 5 10 100
  run_bin -0 team-capacity sample
  # The reading before this change: no counter.
  jq -c 'del(.team_cpu_nsec)' "$STATE_DIR/readings.jsonl" >"$STATE_DIR/readings.jsonl.new"
  mv "$STATE_DIR/readings.jsonl.new" "$STATE_DIR/readings.jsonl"
  age_by 300
  team_cpu_machine 3370 200 30 50 400
  run_bin -0 team-capacity sample
  # The team's processes, the builder's 140 s, the shell's 25 s and the 40 s of the stranger in the
  # slice.
  assert_equal "$(team_cpu_of 205 300)" '[3370000000000,true,true]'
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c .cpu.stacks)" 0.5
  age_by 300
  team_cpu_machine 4000 260 40 60 700
  run_bin -0 team-capacity sample
  assert_equal "$(team_cpu_of 640 300)" '[4000000000000,true,true]'
}

@test "sample: with the user manager not answering, team_cpu_nsec is null and the team's CPU is its processes'" {
  sample_machine
  team_cpu_machine 1000 60 5 10 100
  run_bin -0 team-capacity sample
  age_by 300
  team_cpu_machine 3370 200 30 50 400
  mkdir -p "$HOME/.fake-systemd"
  touch "$HOME/.fake-systemd/down"
  run_bin -0 team-capacity sample
  assert_equal "$(team_cpu_of 205 300)" '[null,true,true]'
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c .systemd)" false
}

@test "sample on Linux with no task and no session still asks the user manager for the team's slice" {
  load_docker
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  docker_stub
  docker_empty
  proc 400 1 2048 99 /
  unit agent-team.slice CPUUsageNSec=5000000000
  run_bin -0 team-capacity sample
  assert_equal "$(stub_calls systemctl)" '["--user","show","-p","Id,ControlGroup,CPUUsageNSec","agent-team.slice","agent-team-teamd.service","agent-lead.slice"]'
  assert_equal "$(jq -c '[.tasks, .team_cpu_nsec, .systemd]' "$STATE_DIR/readings.jsonl")" '[[],5000000000,true]'
}

@test "memory_now prints the machine's total and available memory in bytes, TEAM_MEMINFO standing for it on both systems" {
  printf 'MemTotal: 2048 kB\nMemFree: 1 kB\nMemAvailable: 1024 kB\n' >"$TEAM_MEMINFO"
  local system
  # uname is replaced once the library is sourced: told Darwin, it would look for Homebrew.
  for system in Linux Darwin; do
    run -0 env TEAM_HOME="$TEAM_HOME" bash -c 'source "$1/bin/lib/team.sh" && source "$TEAM_LIB/reading.sh" || exit
      uname() { echo "$system"; }; system=$2; memory_now' _ "$REPO_ROOT" "$system"
    assert_equal "$output" "2097152 1048576"
  done
}

# take_reading is a library function: the exit action it sets while its stack listing runs is its
# own, beside the action of the script that calls it, which keeps it and sees the script's exit
# status as $?, on a normal end, when the reading dies while the listing runs (no MemTotal in
# the machine's meminfo), and when the script ends with status 0 there (its reading_context
# redefined as exit 0).
@test "take_reading keeps its caller's exit action, on a normal end and when the reading fails" {
  sample_machine
  local caller=$BATS_TEST_TMPDIR/caller acted=$BATS_TEST_TMPDIR/acted end
  : >"$BATS_TEST_TMPDIR/no-meminfo"
  for end in "$TEAM_MEMINFO:0:after caller 0" "$BATS_TEST_TMPDIR/no-meminfo:1:caller 1" "$TEAM_MEMINFO:0:caller 0:exits"; do
    rm -f "$acted"
    cat >"$caller" <<SCRIPT
#!/usr/bin/env bash
set -euo pipefail
source "$REPO_ROOT/bin/lib/team.sh"
source "\$TEAM_LIB/reading.sh"
$([[ $end != *:exits ]] || echo 'reading_context() { exit 0; }')
team_exit_trap 'echo "caller \$?" >>"$acted"'
build() { echo '{}'; }
take_reading "$BATS_TEST_TMPDIR/state" build
echo after >>"$acted"
SCRIPT
    chmod +x "$caller"
    TEAM_HOME=$TEAM_HOME TEAM_MEMINFO=${end%%:*} run "$caller"
    assert_equal "$end:$status:$(paste -sd ' ' "$acted")" "$end:$(cut -d: -f2 <<<"$end"):$(cut -d: -f3 <<<"$end")"
  done
}

@test "sample: a reading lists each run of the table with its use and the live session whose tree holds it" {
  sample_machine
  proc 100 99 512 60 "$T7_WT"
  # The builder's shell, and the team-heavy it started.
  proc 105 100 10 1 "$T7_WT"
  proc 101 105 50 1 "$T7_WT"
  # A run started from a shell no session holds.
  proc 300 1 50 1 /tmp
  sessions "a1b2c3d4 T7-builder 100"
  run_entry 00000000000a heavy:e2e 101 1000
  run_entry 00000000000b test:bats 300 500 '.task = null | .state = "waiting" | .admitted = null'
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  assert_equal "$(jq -c --argjson mib "$MIB" '.runs | map(.memory /= $mib)' "$STATE_DIR/readings.jsonl")" \
    "$(jq -cn '[{id: "00000000000a", kind: "heavy:e2e", task: "T7", exclusive: true, state: "admitted", pid: 101,
                 memory: 1000, session: "a1b2c3d4"},
                {id: "00000000000b", kind: "test:bats", task: null, exclusive: false, state: "waiting", pid: 300,
                 memory: 0, session: null}]')"
  assert_equal "$(jq -c 'has("heavy")' "$STATE_DIR/readings.jsonl")" false
}

@test "sample on macOS: each task's use is its processes' by directory and descent, each session its tree's but its admitted runs', and systemd is not asked" {
  sample_machine
  as_macos
  proc 100 99 512 60 "$T7_WT" "/agent.slice/agent-team.slice/agent-team-T7.slice/x.scope"
  proc 101 100 256 30 /tmp
  # The builder's heavy run, team-heavy (pid 102) and its command, and its test run (pid 104 and
  # 105): the task's, never the session's memory.
  proc 102 100 50 1 "$T7_WT"
  proc 103 102 1000 100 "$T7_WT"
  proc 104 100 40 1 "$T7_WT"
  proc 105 104 200 10 "$T7_WT"
  run_entry 00000000000a heavy:e2e 102 1050
  local heavy_fd=$RUN_FD
  run_entry 00000000000b test:bats 104 240
  proc 200 1 300 40 "$T9_WT"
  proc 201 200 20 2 /tmp
  sessions "a1b2c3d4 T7-builder 100"
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  assert_equal "$(jq -c --argjson mib "$MIB" '[.os, .systemd, (.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib), .cpu_nsec]))]' \
    "$STATE_DIR/readings.jsonl")" '["macos",null,[["T7",2058,null],["T9",320,null]]]'
  # The session holds the bytes of its test run beside its own use, and none of its heavy run.
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks[0].sessions | map(.memory /= $mib | .runs /= $mib)' "$STATE_DIR/readings.jsonl")" \
    '[{"id":"a1b2c3d4","role":"builder","memory":768,"swap":0,"cpu_seconds":90,"runs":240}]'
  assert_equal "$(stub_calls systemctl)" ""

  # With their locks free the entries are dead: what they ran is the builder's again.
  exec {heavy_fd}>&- {RUN_FD}>&-
  age_by 120
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c --argjson mib "$MIB" '.tasks[0].sessions | map(.memory /= $mib | del(.cpu_seconds))')" \
    '[{"id":"a1b2c3d4","role":"builder","memory":2058,"swap":0,"runs":0}]'
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c .runs)" '[]'
}

@test "sample: a long task history is read in seconds, each task judged open once, never once per event" {
  sample_machine
  # 1500 launches of T7 and an open worktree to find among them: judged per event, the task's
  # history is folded 1500 times, about 40 seconds; judged once, well under a second.
  jq -cn 'range(1500) | {ts: "2026-11-01T10:01:00Z", task: "T7", event: "launch", role: "builder", session: "a1b2c3d4"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  proc 100 1 512 60 "$T7_WT"
  run -0 timeout 20 "$REPO_ROOT/bin/team-capacity" sample
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib)])' \
    "$STATE_DIR/readings.jsonl")" '[["T7",512],["T9",0]]'
}

@test "sample: a ticket worktree is its task's, logged or half open on its ticket branch" {
  sample_machine
  # agent-team's primary checkout, with T9's ticket worktrees of tickets 02 (logged) and 03 (on
  # its ticket branch, not logged yet: half open).
  local primary=$HOME/agent-team wt2=$HOME/agent-team/.claude/worktrees/3 wt3=$HOME/agent-team/.claude/worktrees/4
  git init -q -b dev "$primary"
  git -C "${primary:?}" commit -q --allow-empty -m "chore: start"
  git -C "${primary:?}" worktree add -q -b feat/T9-work--02 "$wt2"
  git -C "${primary:?}" worktree add -q -b feat/T9-work--03 "$wt3"
  jq -cn --arg wt "$wt2" '{ts: "2026-11-01T10:05:00Z", task: "T9", event: "worktree-added", project: "agent-team",
    branch: "feat/T9-work--02", base: "feat/T9-work", base_sha: "abc1234", worktree: $wt, ticket: "02"}' >>"$TEAM_HOME/ledger.jsonl"
  proc 200 1 300 40 "$wt2"
  proc 201 1 100 10 "$wt3"
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib)])' \
    "$STATE_DIR/readings.jsonl")" '[["T7",0],["T9",400]]'
}

# sample_machine with nine more worktrees that git lists in agent-team's primary checkout, four of
# T9 and one of each of five more tasks, and a ledger of 99 lines. Open T9 has worktree 2, ticket 02
# in worktree 3, ticket 04 moved from 9 to 5 and ticket 05, returned, whose worktree 6 git still
# lists, as it does 4, on ticket 03's branch, which the ledger does not hold. T30, in worktree 10,
# is not in the ledger. Closed T40 and T42 returned their worktrees, 11 and 13, and closed T41 and
# T43 never did, 12 and 14; T40 and T41 have forty notes each, and T42 and T43 each stopped the
# project's merges.
held_machine() {
  sample_machine
  local primary=$HOME/agent-team pool=$HOME/agent-team/.claude/worktrees spec branch number task
  git init -q -b dev "$primary"
  git -C "${primary:?}" commit -q --allow-empty -m "chore: start"
  for spec in T9-work--02:3 T9-work--03:4 T9-work--04:5 T9-work--05:6 T30-lost:10 T40-work:11 T41-work:12 T42-work:13 T43-work:14; do
    branch=feat/${spec%:*} number=${spec#*:}
    git -C "${primary:?}" worktree add -q -b "$branch" "$pool/$number"
  done
  held_event T9 worktree-added 3 02
  held_event T9 worktree-added 9 04
  held_event T9 worktree-moved 5 04
  held_event T9 worktree-added 6 05
  held_event T9 worktree-returned 6 05
  for spec in T40:11 T41:12 T42:13 T43:14; do
    task=${spec%:*} number=${spec#*:}
    opened "$task" agent-team "$pool/$number"
    case $task in
      T40 | T41) jq -cn --arg task "$task" 'range(40) | {ts: "2026-11-01T10:01:00Z", task: $task, event: "note", text: "note \(.)"}' >>"$TEAM_HOME/ledger.jsonl" ;;
      *) jq -cn --arg task "$task" '{ts: "2026-11-01T10:02:00Z", task: $task, event: "merge-default-withdrawn", scope: "agent-team",
        message: "1564100000000000001", channel: "1562486564871995482"}' >>"$TEAM_HOME/ledger.jsonl" ;;
    esac
    [[ $task != T4[02] ]] || held_event "$task" worktree-returned "$number"
    jq -cn --arg task "$task" '{ts: "2026-11-01T11:00:00Z", task: $task, event: "closed", archive: [], returned: [], kept: []}' \
      >>"$TEAM_HOME/ledger.jsonl"
  done
}

# held_event <task> <kind> <worktree number> [<ticket>]: an event of an agent-team worktree.
held_event() {
  jq -cn --arg task "$1" --arg kind "$2" --arg wt "$HOME/agent-team/.claude/worktrees/$3" --arg ticket "${4:-}" \
    '{ts: "2026-11-01T10:05:00Z", task: $task, event: $kind, project: "agent-team", branch: "feat/\($task)-work", worktree: $wt}
      + (if $ticket == "" then {} else {ticket: $ticket} end)' >>"$TEAM_HOME/ledger.jsonl"
}

# held: the worktrees held that a reading gives its caller, one "<task> <folder> [half open]" per
# line; what the reading says on stderr is in $BATS_TEST_TMPDIR/held.err.
held() {
  local caller=$BATS_TEST_TMPDIR/held-caller
  cat >"$caller" <<SCRIPT
set -euo pipefail
source "$REPO_ROOT/bin/lib/team.sh"
source "\$TEAM_LIB/reading.sh"
build() { cp "\$work/held.json" "$BATS_TEST_TMPDIR/held.json"; echo '{}'; }
take_reading "\$(team_mktemp -d)" build
SCRIPT
  TEAM_HOME=$TEAM_HOME bash "$caller" 2>"$BATS_TEST_TMPDIR/held.err"
  jq -r '.[] | "\(.task) \(.worktree | split("/") | last)\(if .half_open then " half open" else "" end)"' "$BATS_TEST_TMPDIR/held.json"
}

# What held prints on held_machine.
HELD="T7 Conventioner
T9 2
T9 3
T9 4 half open
T9 5
T9 6 half open
T30 10 half open"

# log_held_lines: from here on, the jq that runs the program of the worktrees held logs how many
# lines it is given, the lines of its last argument, to $STUB_CALLS/held-lines.
log_held_lines() {
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  command -v jq >"$STUB_FIXTURES/jq.real"
  stub_command jq
  stub_script jq <<'STUB'
IFS= read -r real <"$STUB_FIXTURES/jq.real"
[[ "$*" != *'| held_worktrees('* ]] || wc -l <"${!#}" >>"$STUB_CALLS/held-lines"
exec "$real" "$@"
STUB
}

@test "a reading's worktrees held come from the open tasks' lines, the closings and the lines of a closed task that stopped merges alone" {
  held_machine
  log_held_lines
  assert_equal "$(held)" "$HELD"
  assert_equal "$(<"$BATS_TEST_TMPDIR/held.err")" ""
  # The seven lines of T7 and T9, the closings of T40 and T41, and the seven of T42 and T43.
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 99
  assert_equal "$(<"$STUB_CALLS/held-lines")" 16
}

@test "sample: a reading whose filter of the ledger's lines fails reads the whole ledger and says so, with the same worktrees held" {
  held_machine
  log_held_lines
  fails_on_call stat %s
  proc 200 1 300 40 "$HOME/agent-team/.claude/worktrees/3"
  proc 201 1 100 10 "$HOME/agent-team/.claude/worktrees/10"
  assert_equal "$(held)" "$HELD"
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: ledger_read: the filter of the ledger's lines failed: reading all of it"
  assert_equal "$(jq -c --argjson mib "$MIB" '.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib)])' \
    "$STATE_DIR/readings.jsonl")" '[["T7",0],["T9",300],["T30",100]]'
  [[ -s $STUB_CALLS/stat.failed ]]
  assert_equal "$(<"$STUB_CALLS/held-lines")" $'99\n99'
}

@test "sample: with no ledger each worktree on a task's branch is half open, and nothing is said" {
  held_machine
  rm "$TEAM_HOME/ledger.jsonl"
  assert_equal "$(held)" "T9 3 half open
T9 4 half open
T9 5 half open
T9 6 half open
T30 10 half open
T40 11 half open
T41 12 half open
T42 13 half open
T43 14 half open"
  assert_equal "$(<"$BATS_TEST_TMPDIR/held.err")" ""
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
}

@test "sample: a git pool's unregistered numbered worktree is the team's, and a folder of another name is not" {
  sample_machine
  # agent-team's pool registers worktrees 1 to 5; 7 is made on demand, 07 and load-check are not
  # numbered worktrees.
  mkdir -p "$HOME/agent-team/.claude/worktrees/"{7,07,load-check}
  proc 600 1 700 1 "$HOME/agent-team/.claude/worktrees/7/src"
  proc 601 1 50 1 "$HOME/agent-team/.claude/worktrees/07"
  proc 602 1 30 1 "$HOME/agent-team/.claude/worktrees/load-check"
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '(.memory.team - 628935884 - 315621376) / $mib' "$STATE_DIR/readings.jsonl")" 700
}

@test "sample: a ticket builder T<n>-builder-NN is a session of its task with the role builder" {
  sample_machine
  as_macos
  proc 100 99 512 60 "$T7_WT"
  proc 200 1 300 40 "$T9_WT"
  sessions "a1b2c3d4 T7-builder-03 100" "b1b2c3d4 T9-reviewer-01 200"
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  assert_equal "$(jq -c '.tasks | map([.task, (.sessions | map([.id, .role]))])' "$STATE_DIR/readings.jsonl")" \
    '[["T7",[["a1b2c3d4","builder"]]],["T9",[["b1b2c3d4","reviewer"]]]]'
}

@test "sample: a user manager or a session list that does not answer is said in the reading, and the processes count by directory" {
  sample_machine
  proc 100 99 512 60 "$T7_WT" "$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)"
  touch "$HOME/.fake-systemd/down" 2>/dev/null || { mkdir -p "$HOME/.fake-systemd" && touch "$HOME/.fake-systemd/down"; }
  echo 'echo "the daemon is not running" >&2; exit 1' | stub_script claude
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '[.systemd, .sessions, (.tasks | map([.task, ((.memory - ([.stacks[].memory] | add // 0)) / $mib), .sessions]))]' \
    "$STATE_DIR/readings.jsonl")" '[false,false,[["T7",512,[]],["T9",0,[]]]]'
}

@test "sample: a session gone, a stack stopped and a gate run ended each add one cost line, and what was not read ends nothing" {
  sample_machine
  docker_state stats 'map(if .Name == "conventioner-2-mongodb-1" then .CPUPerc = "49.88%" else . end)'
  gate_daemon 60757c3c active
  local scope
  scope=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  proc 100 99 512 60 "$T7_WT" "$scope"
  # The gate's run works in the worktree its stack runs for, so its stack is in use.
  proc 500 1 600 100 "$HOME/.no-mistakes/worktrees/01KQ3V2M8Z/Conventioner/web"
  sessions "a1b2c3d4 T7-builder 100"
  unit agent-team-T7-a1b2c3d4.scope CPUUsageNSec=85000000000
  cgroup_memory agent-team-T7-a1b2c3d4.scope 4896 4096 0 agent-team-T7.slice
  unit no-mistakes-daemon-60757c3c.service CPUUsageNSec=10000000000
  cgroup_memory no-mistakes-daemon-60757c3c.service 3072 1024
  # What the readings kept of this session before they read its working set, a cache-inflated
  # peak, counts for nothing.
  mkdir -p "$STATE_DIR"
  jq -cn --argjson gib "$GIB" '{sessions: {a1b2c3d4: {kind: "session:builder", task: "T7", first: (now | floor | todate),
    last: (now | floor | todate), peak: (9 * $gib), cpu_seconds: 1}}, stacks: {}, gate: null, limits: {}}' >"$STATE_DIR/live.json"
  run_bin -0 team-capacity sample
  [[ ! -s $STATE_DIR/costs.jsonl ]]
  assert_equal "$(jq -c '[.stacks[] | [.name, .in_use]]' "$STATE_DIR/readings.jsonl")" '[["conventioner-2",null],["nmtest-1895520",true]]'
  assert_equal "$(jq -c '[(.sessions | keys), (.stacks | keys), .gate.peak, .limits]' "$STATE_DIR/live.json")" \
    "[[\"a1b2c3d4\"],[\"conventioner-2\"],$((2048 * MIB)),{\"conventioner\":1879048192}]"

  # Five minutes on, the gate's memory higher and its run still going, the session's peak higher.
  age_by 300
  unit no-mistakes-daemon-60757c3c.service CPUUsageNSec=70000000000
  cgroup_memory no-mistakes-daemon-60757c3c.service 2600 100
  unit agent-team-T7-a1b2c3d4.scope CPUUsageNSec=95000000000
  cgroup_memory agent-team-T7-a1b2c3d4.scope 1000 0 0 agent-team-T7.slice
  run_bin -0 team-capacity sample
  [[ ! -s $STATE_DIR/costs.jsonl ]]

  # The session list unreadable and Docker down end nothing; the gate's run is over.
  age_by 300
  : >"$TEAM_READING_PROCS"
  proc 100 99 512 60 "$T7_WT" "$scope"
  echo 'exit 1' | stub_script claude
  docker_down
  unit no-mistakes-daemon-60757c3c.service CPUUsageNSec=80000000000
  cgroup_memory no-mistakes-daemon-60757c3c.service 300 0
  run_bin -0 team-capacity sample
  # seconds runs from the first reading that saw it to the last: 300, and the time sample took.
  assert_equal "$(jq -c '[.kind, .peak_bytes / 1048576, .cpu_seconds, (.seconds | . >= 300 and . <= 330), .measure]' "$STATE_DIR/costs.jsonl")" \
    '["gate",2500,60,true,"footprint"]'
  # The gate's line names no session and no task.
  assert_equal "$(jq -c '[has("session"), has("task")]' "$STATE_DIR/costs.jsonl")" '[false,false]'
  assert_equal "$(jq -c '[(.sessions | keys), (.stacks | keys), .gate]' "$STATE_DIR/live.json")" '[["a1b2c3d4"],["conventioner-2"],null]'

  # Then, both answering again, the session is gone and the stack stopped.
  age_by 300
  rm "$STUB_FIXTURES/claude.sh" "$DOCKER_STATE/down"
  stub_reply claude '[]'
  docker_state containers 'map(.State.Running = false)'
  run_bin -0 team-capacity sample
  # Each was last seen by the second reading, the stack's CPU its half a core over the 300 s (and
  # the time sample took) between the two.
  assert_equal "$(tail -n 2 "$STATE_DIR/costs.jsonl" | jq -c '[.kind, .peak_bytes, (.cpu_seconds | if . < 100 then . else . >= 150 and . <= 165 end),
      (.seconds | . >= 300 and . <= 330), .measure]')" \
    "$(printf '%s\n' "[\"session:builder\",$((1000 * MIB)),95,true,\"footprint\"]" '["stack:conventioner",628935884,true,true,"docker"]')"
  # The session's line names the session as live.json kept it and the task the reading placed it
  # in, so its peak joins its launch; the stack's names neither.
  assert_equal "$(tail -n 2 "$STATE_DIR/costs.jsonl" | jq -c '[.session, .task, has("session"), has("task")]')" \
    "$(printf '%s\n' '["a1b2c3d4","T7",true,true]' '[null,null,false,false]')"
  assert_equal "$(jq -c '[.sessions, .stacks, .gate, .limits]' "$STATE_DIR/live.json")" '[{},{},null,{"conventioner":1879048192}]'
  [[ $(tail -n 1 "$STATE_DIR/costs.jsonl" | jq -r .at) == $(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -r .at) ]]
}

@test "sample: a session's peak and average hold the test run a reading saw and no heavy run, so its cost line does" {
  sample_machine
  as_macos
  sessions "a1b2c3d4 T7-builder 100"
  proc 100 99 512 60 "$T7_WT"
  run_bin -0 team-capacity sample

  # The second reading sees a test run of the session's, 240 MiB beside its own 512.
  age_by 60
  proc 104 100 40 1 "$T7_WT"
  proc 105 104 200 10 "$T7_WT"
  run_entry 00000000000a test:bats 104 240
  run_bin -0 team-capacity sample

  # The third sees a heavy run of its own instead, 1000 MiB.
  age_by 60
  exec {RUN_FD}>&-
  : >"$TEAM_READING_PROCS"
  proc 100 99 512 60 "$T7_WT"
  proc 106 100 40 1 "$T7_WT"
  proc 107 106 960 10 "$T7_WT"
  run_entry 00000000000b heavy:tests-run 106 1000
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '.sessions.a1b2c3d4 | [.peak / $mib, .sum / $mib, .n]' "$STATE_DIR/live.json")" '[752,1776,3]'

  age_by 60
  exec {RUN_FD}>&-
  : >"$TEAM_READING_PROCS"
  sessions
  run_bin -0 team-capacity sample
  # The average of 512, 752 and 512 MiB.
  assert_equal "$(jq -c --argjson mib "$MIB" '[.kind, .peak_bytes / $mib, .mean_bytes / $mib]' "$STATE_DIR/costs.jsonl")" \
    '["session:builder",752,592]'
}

@test "sample: a session kept without its sum starts its average at the next reading, and one then gone has none" {
  sample_machine
  as_macos
  sessions "a1b2c3d4 T7-builder 100"
  proc 100 99 512 60 "$T7_WT"
  # What a reading kept of a session before its average was: a peak and no sum.
  mkdir -p "$STATE_DIR"
  jq -cn --argjson gib "$GIB" '{kind: "session:builder", task: "T7", first: (now | floor | todate),
    last: (now | floor | todate), peak: (3 * $gib), cpu_seconds: 1, measure: "footprint"} as $kept
    | {sessions: {a1b2c3d4: $kept, e5f6a7b8: $kept}, stacks: {}, gate: null, limits: {}}' >"$STATE_DIR/live.json"
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c '[.kind, has("mean_bytes")]' "$STATE_DIR/costs.jsonl")" '["session:builder",false]'
  assert_equal "$(jq -c --argjson mib "$MIB" '.sessions.a1b2c3d4 | [.sum / $mib, .n]' "$STATE_DIR/live.json")" '[512,1]'

  age_by 60
  : >"$TEAM_READING_PROCS"
  sessions
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/costs.jsonl" | jq -c --argjson mib "$MIB" '[.peak_bytes / $mib, .mean_bytes / $mib]')" \
    '[3072,512]'
  # The line with no average is no sample, and fails nothing.
  run_bin -0 team-capacity costs
  assert_equal "$(grep '^session:builder:' <<<"$output")" \
    "session:builder: 0.5 GiB, the seed: session_gib 0.5 GiB, its default (1 session of 5)"
}

# sleeper_in <directory>: start a real sleep working in <directory>, noted for teardown, and set
# sleeper to its pid and sleeper_rss to its resident KiB as ps says it.
sleeper_in() {
  local comm i
  mkdir -p "$1"
  (cd "$1" && exec sleep 60) &
  sleeper=$!
  echo "$sleeper" >>"$BATS_TEST_TMPDIR/sleepers"
  # Its RSS is read only once it is the sleep, never the subshell before its exec, whose RSS is
  # larger. macOS may print a path, and GNU's sleep from Homebrew's gnubin as gsleep.
  for ((i = 0; ; i++)); do
    comm=$(ps -o comm= -p "$sleeper" || true)
    comm=${comm##*/}
    [[ $comm != sleep && $comm != gsleep ]] || break
    if ((i == 100)); then
      echo "the sleeper is still $comm after 5 s" >&2
      return 1
    fi
    sleep 0.05
  done
  sleeper_rss=$(ps -o rss= -p "$sleeper" | tr -d ' ')
}

@test "sample with no seam takes a real reading of this machine, a process in a held worktree counted to its task" {
  sample_machine
  unset TEAM_MEMINFO TEAM_READING_PROCS TEAM_READING_CPUS
  # The stubbed uname says this machine's own OS, read past the stubs. On Linux the process counts
  # by its PSS, above 0 and never above its RSS; on macOS by its RSS, which may have grown since.
  local sleeper sleeper_rss fits='. > 0 and . <= $rss * 1024'
  if [[ $(command -p uname -s) == Darwin ]]; then
    as_macos
    fits='. >= $rss * 1024'
  fi
  sleeper_in "$T7_WT"
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  # The machine's own team slices (the suite's heavy run, in its task's) are tasks of the reading
  # too, so only the sandbox's are read.
  assert_equal "$(jq -c --argjson rss "$sleeper_rss" '(.tasks | map(select(.task | IN("T7", "T9"))) | INDEX(.task)) as $tasks
      | [.memory.total > 0, ($tasks | keys),
         ($tasks.T7.memory - ([$tasks.T7.stacks[].memory] | add // 0) | '"$fits"'), $tasks.T7.cpu]' "$STATE_DIR/readings.jsonl")" \
    '[true,["T7","T9"],true,null]'
}

@test "on Linux a real reading counts a process by the PSS TEAM_READING_PSS gives it, and one it does not list by its RSS" {
  [[ $(command -p uname -s) == Linux ]] || skip "PSS is read on Linux only"
  sample_machine
  unset TEAM_MEMINFO TEAM_READING_PROCS TEAM_READING_CPUS
  local sleeper sleeper_rss listed
  sleeper_in "$T7_WT"
  listed=$sleeper
  sleeper_in "$T9_WT"
  export TEAM_READING_PSS=$BATS_TEST_TMPDIR/pss
  printf '%s\t7\n' "$listed" >"$TEAM_READING_PSS"
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  assert_equal "$(jq -c --argjson rss "$sleeper_rss" '(.tasks | INDEX(.task)) as $tasks
      | [($tasks.T7.memory - ([$tasks.T7.stacks[].memory] | add // 0)),
         ($tasks.T9.memory - ([$tasks.T9.stacks[].memory] | add // 0) >= $rss * 1024)]' "$STATE_DIR/readings.jsonl")" \
    '[7168,true]'
}

# Start team-capacity sample in the background with its memory a FIFO no one writes, and return
# once its stack listing has ended and been reaped (no timeout child left) and its read of the
# memory waits on the FIFO (an awk under the subshell memory_now runs in), setting reading to the
# sample's pid, reader to that awk's and memory_shell to the subshell's, each noted for teardown.
# The FIFO is $BATS_TEST_TMPDIR/meminfo.fifo.
reading_waits_on_memory() {
  mkfifo "$BATS_TEST_TMPDIR/meminfo.fifo"
  export TEAM_MEMINFO=$BATS_TEST_TMPDIR/meminfo.fifo
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" sample >"$BATS_TEST_TMPDIR/sample.out" 2>&1 3>&- &
  reading=$!
  echo "$reading" >>"$BATS_TEST_TMPDIR/sleepers"
  wait_for_condition 30 "the reading to wait on its memory with its stack listing ended" reading_on_memory || return 1
  printf '%s\n' "$reader" "$memory_shell" >>"$BATS_TEST_TMPDIR/sleepers"
}

# The pid and the parent's pid of the awk this test started that reads the FIFO, nothing with none.
memory_reader() {
  local pids
  pids=$(own_pids | paste -sd, -)
  [[ -n $pids ]] || return 0
  ps -ww -o pid=,ppid=,args= -p "$pids" |
    awk -v fifo="$BATS_TEST_TMPDIR/meminfo.fifo" '$3 ~ /(^|\/)g?awk$/ && index($0, fifo) { print $1, $2 }'
}

# Whether the reading's read of the memory waits on the FIFO (memory_reader's awk, reader and
# memory_shell set to its pid and its parent's) with its stack listing ended and reaped (no
# timeout child).
reading_on_memory() {
  read -r reader memory_shell < <(memory_reader) && ! reading_child timeout
}

# The pid of the reading's child that runs <name>, an extended regular expression matched against
# its command's whole base name, read from the processes this test started (own_pids), and fail
# with none: reading_child <name>
reading_child() {
  local pids
  pids=$(own_pids | paste -sd, -)
  [[ -n $pids ]] || return 1
  ps -o pid=,ppid=,comm= -p "$pids" |
    awk -v parent="$reading" -v name="^($1)$" '$2 == parent { n = split($3, part, "/"); if (part[n] ~ name) { print $1; found = 1 } } END { exit !found }'
}

# The directories left directly under the sandbox's TMPDIR, one per line.
tmp_dirs_left() {
  find "$TMPDIR" -mindepth 1 -maxdepth 1 -type d
}

@test "a reading ended by TERM, or by die, after its stack listing has ended leaves no work directory under its TMPDIR" {
  sample_machine
  local reading reader memory_shell code=0 writer
  reading_waits_on_memory
  kill -TERM "$reading"
  # The TERM ends the reading while its memory is still being read.
  gone_or_zombie "$reading"
  wait "$reading" || code=$?
  assert_equal "$code" 143
  assert_equal "$(tmp_dirs_left)" ""
  # The memory's reader is left waiting, as its run ended; an open and close of the FIFO ends it.
  exec {writer}>"$BATS_TEST_TMPDIR/meminfo.fifo"
  exec {writer}>&-
  gone_or_zombie "$memory_shell"
  rm "$BATS_TEST_TMPDIR/meminfo.fifo"

  # A memory with no MemTotal fails the reading with die, its stack listing ended.
  code=0
  reading_waits_on_memory
  echo "MemFree: 1 kB" >"$BATS_TEST_TMPDIR/meminfo.fifo"
  wait "$reading" || code=$?
  assert_equal "$code" 1
  assert_equal "$(cat "$BATS_TEST_TMPDIR/sample.out")" "team-capacity: no MemTotal and MemAvailable in $BATS_TEST_TMPDIR/meminfo.fifo"
  assert_equal "$(tmp_dirs_left)" ""
}

# cost <kind> <peak MiB>...: one cost line of <kind> per peak, its peak a footprint, the working set
# plus swap.
cost() {
  measured_cost footprint "$@"
}

# working_set_cost <kind> <peak MiB>...: the same lines in the measure written before swap counted,
# the working set alone.
working_set_cost() {
  measured_cost working_set "$@"
}

# mean_cost <kind> <average MiB>...: one session's cost line of <kind> per average, its peak 3000
# MiB above it.
mean_cost() {
  local mean
  mkdir -p "$STATE_DIR"
  for mean in "${@:2}"; do
    jq -cn --arg kind "$1" --argjson mean "$((mean * MIB))" --argjson peak "$(((mean + 3000) * MIB))" \
      '{at: "2026-11-01T10:00:00Z", kind: $kind, peak_bytes: $peak, mean_bytes: $mean, cpu_seconds: 1, seconds: 60,
        measure: "footprint"}' >>"$STATE_DIR/costs.jsonl"
  done
}

# measured_cost <measure> <kind> <peak MiB>...: one cost line of <kind> per peak, of <measure>.
measured_cost() {
  local peak
  mkdir -p "$STATE_DIR"
  for peak in "${@:3}"; do
    jq -cn --arg kind "$2" --arg measure "$1" --argjson peak "$((peak * MIB))" \
      '{at: "2026-11-01T10:00:00Z", kind: $kind, peak_bytes: $peak, cpu_seconds: 1, seconds: 60, measure: $measure}' \
      >>"$STATE_DIR/costs.jsonl"
  done
}

@test "costs: the seed until 5 samples, then the 90th percentile of the last 20 plus 10%, a session's its average" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mean_cost session:builder 400 500 600 700
  # A session's line with no average is never a sample: not one with a peak alone, from before the
  # working set or since. A line of another measure never counts either.
  cost session:builder 4000
  local peak
  for peak in 4000 4000 4000 4000 4000; do
    jq -cn --argjson peak "$((peak * MIB))" '{at: "2026-11-01T09:00:00Z", kind: "session:builder", peak_bytes: $peak,
      cpu_seconds: 1, seconds: 60}' >>"$STATE_DIR/costs.jsonl"
  done
  jq -cn '{at: "2026-11-01T09:00:00Z", kind: "gate", peak_bytes: 1, cpu_seconds: 1, seconds: 60, measure: "rss"}' \
    >>"$STATE_DIR/costs.jsonl"
  mean_cost session:planner 300 350 400 450 450 450 600
  mean_cost session:reviewer 100 200 300 400 500
  # 25 samples: five large ones, then 1 to 20 hundred MiB, of which the last 20 count.
  cost heavy:tests-run 9000 9000 9000 9000 9000 100 200 300 400 500 600 700 800 900 1000 1100 1200 1300 1400 1500 1600 1700 1800 1900 2000
  echo '{"at": "broken' >>"$STATE_DIR/costs.jsonl"
  run_bin -0 team-capacity costs --json
  assert_equal "$(jq -c '.schema' <<<"$output")" '"team-capacity-costs/1"'
  assert_equal "$(jq -c '.costs | map([.kind, .source, .samples])' <<<"$output")" \
    '[["session:builder","seed",4],["session:ops","seed",0],["session:planner","learned",7],["session:reviewer","learned",5],["session:topic","seed",0],["stack:conventioner","none",0],["gate","seed",0],["heavy:tests-run","learned",25]]'
  assert_equal "$(jq -c --argjson mib "$MIB" '.costs | map(select(.kind | IN("session:builder", "session:reviewer", "heavy:tests-run", "gate"))
      | [.estimate_bytes, .range])' <<<"$output")" \
    "$(jq -cn --argjson mib "$MIB" '[[536870912, {min: (400 * $mib), max: (700 * $mib)}], [(500 * $mib * 1.1 | round), {min: (100 * $mib), max: (500 * $mib)}],
      [2362232013, null], [(1800 * $mib * 1.1 | round), {min: (100 * $mib), max: (2000 * $mib)}]]')"
  run_bin -0 team-capacity costs
  assert_equal "$(sed -n 1p <<<"$output")" "session:builder: 0.5 GiB, the seed: session_gib 0.5 GiB, its default (4 sessions of 5)"
  assert_equal "$(sed -n 3p <<<"$output")" \
    "session:planner: 0.6 GiB, learned from 7 sessions' average use, 0.3 GiB to 0.6 GiB"
  assert_equal "$(sed -n 4p <<<"$output")" "session:reviewer: 0.5 GiB, learned from 5 sessions' average use, 0.1 GiB to 0.5 GiB"
  assert_equal "$(sed -n 5p <<<"$output")" "session:topic: 0.5 GiB, the seed: session_gib 0.5 GiB, its default"
  assert_equal "$(sed -n 6p <<<"$output")" "stack:conventioner: no estimate, no seed: no stack of it seen running yet"
  assert_equal "$(sed -n 7p <<<"$output")" "gate: 2.2 GiB, the seed: gate_gib 2.2 GiB, its default"
  assert_equal "$(sed -n 8p <<<"$output")" "heavy:tests-run: 1.9 GiB, learned from the last 20 of 25 samples, 0.1 GiB to 2.0 GiB"
}

@test "costs: lines of the measure written before swap counted still count as samples beside footprint lines" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  working_set_cost heavy:tests-run 400 500 600
  cost heavy:tests-run 700 800
  # A line of neither measure never counts.
  jq -cn '{at: "2026-11-01T09:00:00Z", kind: "heavy:tests-run", peak_bytes: 1, cpu_seconds: 1, seconds: 60, measure: "rss"}' \
    >>"$STATE_DIR/costs.jsonl"
  run_bin -0 team-capacity costs --json
  assert_equal "$(jq -c '.costs[] | select(.kind == "heavy:tests-run") | [.estimate_bytes, .source, .samples, .range]' <<<"$output")" \
    "[$((800 * MIB * 11 / 10)),\"learned\",5,{\"min\":$((400 * MIB)),\"max\":$((800 * MIB))}]"
}

@test "sample: a peak kept as a working set carries over, the sessions' and the gate's peaks and costs are footprints that count their swap" {
  sample_machine
  gate_daemon 60757c3c active
  local scope
  scope=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  proc 100 99 512 60 "$T7_WT" "$scope"
  proc 500 1 600 100 "$HOME/.no-mistakes/worktrees/01KQ3V2M8Z/Conventioner/web"
  sessions "a1b2c3d4 T7-builder 100"
  unit agent-team-T7-a1b2c3d4.scope CPUUsageNSec=85000000000
  cgroup_memory agent-team-T7-a1b2c3d4.scope 1000 0 0 agent-team-T7.slice
  cgroup_swap agent-team-T7-a1b2c3d4.scope 500 agent-team-T7.slice
  unit no-mistakes-daemon-60757c3c.service CPUUsageNSec=10000000000
  cgroup_memory no-mistakes-daemon-60757c3c.service 2000 0
  cgroup_swap no-mistakes-daemon-60757c3c.service 100
  # The kept state of an older sample: the session's and the gate's peaks are working sets, the
  # session's above what it uses now.
  mkdir -p "$STATE_DIR"
  jq -cn --argjson gib "$GIB" '{sessions: {a1b2c3d4: {kind: "session:builder", task: "T7", first: (now | floor | todate),
    last: (now | floor | todate), peak: (3 * $gib), cpu_seconds: 1, measure: "working_set"}}, stacks: {},
    gate: {first: (now | floor | todate), last: (now | floor | todate), peak: (1 * $gib), cpu_first: 0, cpu_seconds: 1, measure: "working_set"},
    limits: {}}' >"$STATE_DIR/live.json"
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '[.sessions.a1b2c3d4 | .peak / $mib, .measure], [.gate | .peak / $mib, .measure]' "$STATE_DIR/live.json")" \
    '[3072,"footprint"]
[2100,"footprint"]'

  # The session and the gate end: their costs keep the peaks, as footprints.
  age_by 300
  : >"$TEAM_READING_PROCS"
  echo '[]' >"$STUB_FIXTURES/agents.json"
  unit no-mistakes-daemon-60757c3c.service CPUUsageNSec=10000000000
  cgroup_memory no-mistakes-daemon-60757c3c.service 300 0
  gate_daemon 60757c3c inactive
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c --argjson mib "$MIB" '[.kind, .peak_bytes / $mib, .measure]' "$STATE_DIR/costs.jsonl")" \
    '["session:builder",3072,"footprint"]
["gate",2100,"footprint"]'
}

# old_cost <kind> <peak MiB>...: one cost line of <kind> per peak with no measure, as written
# before the working set.
old_cost() {
  local peak
  mkdir -p "$STATE_DIR"
  for peak in "${@:2}"; do
    jq -cn --arg kind "$1" --argjson peak "$((peak * MIB))" \
      '{at: "2026-11-01T09:00:00Z", kind: $kind, peak_bytes: $peak, cpu_seconds: 1, seconds: 60}' >>"$STATE_DIR/costs.jsonl"
  done
}

@test "costs: a session's line with its session and task and one from before them are both samples" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # Three lines that name their session and task, and two that name neither.
  local mean
  mkdir -p "$STATE_DIR"
  for mean in 100 200 300; do
    jq -cn --argjson mean "$((mean * MIB))" '{at: "2026-11-30T10:00:00Z", kind: "session:planner",
      peak_bytes: ($mean * 2), mean_bytes: $mean, cpu_seconds: 1, seconds: 60, measure: "footprint",
      session: "a1b2c3d4", task: "T7"}' >>"$STATE_DIR/costs.jsonl"
  done
  mean_cost session:planner 400 500
  run_bin -0 team-capacity costs --json
  assert_equal "$(jq -c '.costs[] | select(.kind == "session:planner") | [.estimate_bytes, .source, .samples, .range]' <<<"$output")" \
    "[$((500 * MIB * 11 / 10)),\"learned\",5,{\"min\":$((100 * MIB)),\"max\":$((500 * MIB))}]"
}

@test "costs: a stack's lines from before the working set still count, since Docker's measure never counted page cache" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$STATE_DIR"
  echo '{"sessions": {}, "stacks": {}, "gate": null, "limits": {"conventioner": 1879048192}}' >"$STATE_DIR/live.json"
  old_cost stack:conventioner 600 700 800 900 1000
  run_bin -0 team-capacity costs --json
  assert_equal "$(jq -c '.costs[] | select(.kind == "stack:conventioner") | [.estimate_bytes, .source, .samples]' <<<"$output")" \
    "[$((1000 * MIB * 11 / 10)),\"learned\",5]"
}

@test "costs: a kind short of 5 working-set samples is held at the lower of its seed and what its lines from before give" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # 20 old heavy runs at 2000 MiB, their peaks counting page cache: an upper bound below the 5 GiB
  # seed.
  old_cost heavy:tests-run 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000 2000
  cost heavy:tests-run 800 900
  # A session is held at its seed whatever its lines from before give: they hold no average.
  old_cost session:builder 4000 4000 4000 4000 4000
  old_cost session:planner 100 100 100 100 100
  run_bin -0 team-capacity costs --json
  assert_equal "$(jq -c '.costs | map(select(.kind | IN("heavy:tests-run", "session:builder", "session:planner")) | [.kind, .estimate_bytes, .source, .samples])' <<<"$output")" \
    "[[\"session:builder\",536870912,\"seed\",0],[\"session:planner\",536870912,\"seed\",0],[\"heavy:tests-run\",$((2000 * MIB * 11 / 10)),\"before\",2]]"
  run_bin -0 team-capacity costs
  assert_equal "$(grep '^heavy:tests-run:' <<<"$output")" \
    "heavy:tests-run: 2.1 GiB, the lower of the seed (heavy_gib 5 GiB, its default) and 20 samples from before the working set, 2.0 GiB to 2.0 GiB, which count page cache (2 samples of 5)"
}

@test "costs: a stack's seed is its mem_limits as the readings last saw it running, and capacity.json's seeds are read" {
  sample_machine
  mkdir -p "$HOME/.config/agent-team"
  echo '{"gate_gib": 3, "session_gib": 0.75}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-capacity sample
  run_bin -0 team-capacity costs
  assert_equal "$(grep -E '^(session:builder|stack:conventioner|gate):' <<<"$output")" "$(printf '%s\n' \
    "session:builder: 0.8 GiB, the seed: session_gib 0.75 GiB in capacity.json" \
    "stack:conventioner: 1.8 GiB, the seed: its services' mem_limits, 1.8 GiB as last seen running" \
    "gate: 3.0 GiB, the seed: gate_gib 3 GiB in capacity.json")"
}

@test "costs: a test kind short of 5 samples is held at test_gib, 1.5 by default and capacity.json's where it names one" {
  cost test:tests-run 100 200 300 400
  run_bin -0 team-capacity costs
  assert_contains "$output" "test:tests-run: 1.5 GiB, the seed: test_gib 1.5 GiB, its default (4 samples of 5)"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"test_gib": 3}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-capacity costs
  assert_contains "$output" "test:tests-run: 3.0 GiB, the seed: test_gib 3 GiB in capacity.json (4 samples of 5)"
}

# cpu_cost <kind> <cpu seconds>:<seconds>...: one cost line of <kind> per pair; a side left empty
# leaves its key out.
cpu_cost() {
  local pair
  mkdir -p "$STATE_DIR"
  for pair in "${@:2}"; do
    jq -cn --arg kind "$1" --arg cpu "${pair%:*}" --arg seconds "${pair#*:}" \
      '{at: "2026-11-01T10:00:00Z", kind: $kind, peak_bytes: 1048576, measure: "footprint"}
       + (if $cpu == "" then {} else {cpu_seconds: ($cpu | tonumber)} end)
       + (if $seconds == "" then {} else {seconds: ($seconds | tonumber)} end)' >>"$STATE_DIR/costs.jsonl"
  done
}

# cost_cores <costs --json>: each test: and heavy: kind as [kind, cores, cores_source], and any
# other kind that has either key.
cost_cores() {
  jq -c '.costs[] | select((.kind | test("^(test|heavy):")) or has("cores") or has("cores_source"))
    | [.kind, .cores, .cores_source]' <<<"$1"
}

@test "costs: a run's cores are its seed until 5 lines, then the 90th percentile of its last 20" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  cpu_cost test:four 60:60 120:60 180:60 240:60
  cpu_cost heavy:four 60:60 120:60 180:60 240:60
  cpu_cost test:five 60:60 120:60 180:60 240:60 300:60
  # The 9th of 10.
  cpu_cost heavy:ten 60:60 120:60 180:60 240:60 300:60 360:60 420:60 480:60 540:60 600:60
  # The 3 lines of 9 cores are older than the last 20.
  # shellcheck disable=SC2046 # one word per line
  cpu_cost heavy:old 540:60 540:60 540:60 $(printf '120:60 %.0s' {1..20})
  # Never under half a core.
  # shellcheck disable=SC2046 # one word per line
  cpu_cost test:idle $(printf '6:60 %.0s' {1..20})
  # A line with no CPU or no number of seconds is no sample; one of 0 seconds counts as 1 second.
  cpu_cost test:gaps 120:60 120:60 120:60 120:60 :60 120:
  echo '{"at":"2026-11-01T10:00:00Z","kind":"test:gaps","peak_bytes":1,"measure":"footprint","cpu_seconds":9,"seconds":"60"}' \
    >>"$STATE_DIR/costs.jsonl"
  cpu_cost test:instant 2:0 2:0 2:0 2:0 2:0
  run_bin -0 team-capacity costs --json
  run -0 cost_cores "$output"
  assert_equal "$output" '["heavy:four",3,"seed"]
["heavy:old",2,"learned"]
["heavy:ten",9,"learned"]
["test:five",5,"learned"]
["test:four",1,"seed"]
["test:gaps",1,"seed"]
["test:idle",0.5,"learned"]
["test:instant",2,"learned"]'
  mkdir -p "$HOME/.config/agent-team"
  echo '{"test_cores": 1.5, "heavy_cores": 4}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-capacity costs --json
  run -0 cost_cores "$output"
  assert_contains "$output" '["test:four",1.5,"seed"]'
  assert_contains "$output" '["heavy:four",4,"seed"]'
}

# cores_reading <others> <stacks> [<jq filter>]: a stored reading of an 8-core Linux machine, taken
# now, with that many cores busy in other programs and in stacks.
cores_reading() {
  busy_reading ".cpu = {cpus: 8, seconds: 300, stacks: $2, team: 1.5, others: $1}${3:+ | $3}"
}

# status_cores: status --json's cores, on one line.
status_cores() {
  "$REPO_ROOT/bin/team-capacity" status --json | jq -c .cores
}

@test "status: the workers get the CPU budget less the stacks' cores, the line is twice that, and the live runs hold their own cores" {
  mkdir -p "$HOME/.config/agent-team"
  echo '{"reserve_cores": 2}' >"$HOME/.config/agent-team/capacity.json"
  cores_reading 1 1
  run_entry aaaaaaaaaaaa test:x $$ 100 '.cores = 1.5'
  run_entry bbbbbbbbbbbb test:y $$ 100 '.cores = 0.5'
  run -0 --separate-stderr status_cores
  assert_equal "$output" '{"limit":8,"base":4,"budget":5,"stacks":1,"workers":4,"overbook":2,"held":2,"free":6}'
  run_bin -0 team-capacity status
  assert_contains "$output" "cores: runs hold 2 of 8, 6 free; the limit is 2 times a base of 4; the workers have 4, from a budget of 5 and stacks at 1"
}

@test "status: macOS counts its line from the budget without reserve_cores, still within the level's share" {
  mkdir -p "$HOME/.config/agent-team"
  echo '{"reserve_cores": 2}' >"$HOME/.config/agent-team/capacity.json"
  cores_reading 1 1
  run -0 --separate-stderr status_cores
  assert_equal "$(jq -c '[.workers, .base, .limit]' <<<"$output")" '[4,4,8]'
  cores_reading 1 1 '.os = "macos"'
  run -0 --separate-stderr status_cores
  assert_equal "$(jq -c '[.workers, .base, .limit]' <<<"$output")" '[4,6,12]'
  # With nothing else running the full level's 90% of 8 cores, 7.2, is the smaller bound.
  cores_reading 0 1 '.os = "macos"'
  run -0 --separate-stderr status_cores
  assert_equal "$(jq -c '[.base, .limit]' <<<"$output")" '[6.2,12.4]'
}

@test "status: the stacks' cores are their mean over 15 minutes, with no CPU reading the budget is the level's share, and the workers get min_cores at least" {
  run -0 --separate-stderr status_cores
  assert_equal "$(jq -c '[.budget, .stacks, .workers, .limit]' <<<"$output")" '[10.8,0,10.8,21.6]'
  # Older than 15 minutes, then three inside: 4 cores, no figure and no CPU reading.
  cores_reading 1 9 '.at = (now - 1200 | floor | todate)'
  cores_reading 1 4 '.at = (now - 600 | floor | todate)'
  cores_reading 1 0 '.at = (now - 300 | floor | todate) | del(.cpu.stacks)'
  busy_reading
  run -0 --separate-stderr status_cores
  assert_equal "$(jq -c '[.budget, .stacks, .workers]' <<<"$output")" '[6,1.33,4.67]'
  # The other programs take every core, so the budget is under min_cores.
  cores_reading 8 0
  run -0 --separate-stderr status_cores
  assert_equal "$(jq -c '[.budget, .workers, .base, .limit, .free]' <<<"$output")" '[0,1,1,2,2]'
}

@test "status: an admitted run holds its own cores, else its kind's, a waiting one none, and free stops at 0" {
  cores_reading 1 1
  cpu_cost test:learned 120:60 120:60 120:60 120:60 120:60
  run_entry aaaaaaaaaaaa test:learned $$ 100 '.cores = 5'
  run_entry bbbbbbbbbbbb test:learned $$ 100
  run_entry cccccccccccc heavy:unseen $$ 100 '.cores = null'
  run_entry dddddddddddd heavy:unseen $$ 100 '.state = "waiting" | .admitted = null'
  run -0 --separate-stderr status_cores
  assert_equal "$(jq -c '[.limit, .held, .free]' <<<"$output")" '[10,10,0]'
  run_entry eeeeeeeeeeee test:unseen $$ 100
  run -0 --separate-stderr status_cores
  assert_equal "$(jq -c '[.limit, .held, .free]' <<<"$output")" '[10,11,0]'
}

@test "a malformed capacity.json is refused by sample, status and costs, naming each problem" {
  mkdir -p "$HOME/.config/agent-team"
  local file=$HOME/.config/agent-team/capacity.json sub
  echo '{"full_share": 1.5, "session_gib": 0, "test_gib": "1", "slots": 3}' >"$file"
  for sub in sample status costs; do
    run_bin -1 --separate-stderr team-capacity "$sub"
    assert_equal "$stderr" "team-capacity: $file: full_share must be a number above 0 and at most 1, not 1.5; session_gib must be a number above 0, not 0; test_gib must be a number above 0, not \"1\"; slots is not a setting (they are: full_share, minor_share, reserve_gib, reserve_cores, auto_full_free, auto_none_below, rise_minutes, session_gib, heavy_gib, test_gib, gate_gib, min_cores, min_gib, load_per_core, quota_reserve, test_cores, heavy_cores, cores_overbook, base_cores, ceiling_cores, allowance_core_hours, memory_gib, session_share, containers_share, session_cores, steal_share, lead_memory_gib)"
  done
  local bad key
  for key in test_cores heavy_cores cores_overbook; do
    echo "{\"$key\": 0}" >"$file"
    run_bin -1 --separate-stderr team-capacity status
    assert_equal "$stderr" "team-capacity: $file: $key must be a number above 0, not 0"
  done
  echo '{"lead_memory_gib": -1}' >"$file"
  run_bin -1 --separate-stderr team-capacity status
  assert_equal "$stderr" "team-capacity: $file: lead_memory_gib must be a number of 0 or more, not -1"
  for bad in 0 101 '"95"'; do
    echo "{\"quota_reserve\": $bad}" >"$file"
    run_bin -1 --separate-stderr team-capacity status
    assert_equal "$stderr" "team-capacity: $file: quota_reserve must be a number above 0 and at most 100, not $bad"
  done
  echo '[1]' >"$file"
  run_bin -1 --separate-stderr team-capacity status
  assert_equal "$stderr" "team-capacity: $file is not one JSON object"
  echo '{"full_share":' >"$file"
  run_bin -1 --separate-stderr team-capacity costs
  assert_contains "$stderr" "team-capacity: $file is not JSON: "
  [[ ! -e $HOME/.local/state/agent-team/capacity/readings.jsonl ]]
}

@test "capacity.json takes the machine's figures, and a base over the ceiling or a ceiling over the machine's cores is refused, naming both numbers" {
  mkdir -p "$HOME/.config/agent-team"
  local file=$HOME/.config/agent-team/capacity.json
  echo '{"base_cores": 7.2, "ceiling_cores": 10, "allowance_core_hours": 6, "memory_gib": 16, "session_share": 0.7,
    "containers_share": 0.5, "session_cores": 1, "steal_share": 0.25}' >"$file"
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq -c '.settings | [.base_cores, .ceiling_cores, .allowance_core_hours, .memory_gib, .session_share,
    .containers_share, .session_cores, .steal_share]' <<<"$output")" '[7.2,10,6,16,0.7,0.5,1,0.25]'
  local bad says
  while IFS='|' read -r bad says; do
    echo "$bad" >"$file"
    run_bin -1 --separate-stderr team-capacity status
    assert_equal "$stderr" "team-capacity: $file: $says"
  done <<'CASES'
{"base_cores": 8, "ceiling_cores": 6}|base_cores is 8, over ceiling_cores, 6
{"base_cores": 9.6}|base_cores is 9.6, over ceiling_cores' default, 9, 0.75 of this machine's 12 cores
{"ceiling_cores": 14}|ceiling_cores is 14, over this machine's 12 cores
{"base_cores": 0, "memory_gib": 0, "allowance_core_hours": 0}|base_cores must be a number above 0, not 0; memory_gib must be a number above 0, not 0; allowance_core_hours must be a number above 0, not 0
{"ceiling_cores": "8", "session_cores": 0}|ceiling_cores must be a number above 0, not "8"; session_cores must be a number above 0, not 0
{"session_share": 1.5, "containers_share": 0, "steal_share": 2}|session_share must be a number above 0 and at most 1, not 1.5; containers_share must be a number above 0 and at most 1, not 0; steal_share must be a number above 0 and at most 1, not 2
CASES
  echo '{"base_cores": 9, "ceiling_cores": 12}' >"$file"
  run_bin -0 team-capacity status
}

@test "status: the team's swap is said beside its use, and a task's or session's only from 0.05 GiB, and a reading stored before swap counted has none" {
  # 4 GiB of RAM and 0.5 GiB of swap: 4.5 GiB, 0.5 GiB in swap; T7 holds 0.06 GiB of it and its
  # builder 0.04 GiB (below the line, so unsaid).
  busy_reading '.memory.team_swap = (0.5 * '"$GIB"' | floor) | .tasks[0].swap = (0.06 * '"$GIB"' | floor)
    | .tasks[0].sessions[0].swap = (0.04 * '"$GIB"' | floor)'
  run_bin -0 team-capacity status --stored
  assert_contains "$output" "; the team 4.5 GiB (0.5 GiB in swap)"
  assert_contains "$output" "  T7: 3.0 GiB (0.1 GiB in swap); builder a1b2c3d4 1.0 GiB,"
  # The builder's 0.5 GiB of swap is said too; the task's 0.04 GiB is not.
  rm "$STATE_DIR/readings.jsonl"
  busy_reading '.memory.team_swap = (0.5 * '"$GIB"' | floor) | .tasks[0].swap = (0.04 * '"$GIB"' | floor)
    | .tasks[0].sessions[0].swap = (0.5 * '"$GIB"' | floor)'
  run_bin -0 team-capacity status --stored
  assert_contains "$output" "  T7: 3.0 GiB; builder a1b2c3d4 1.0 GiB (0.5 GiB in swap),"
  # A reading with no team_swap and no swap in its items: the team's swap is 0 and the team's use
  # unchanged, and the items say none.
  rm "$STATE_DIR/readings.jsonl"
  busy_reading
  run_bin -0 team-capacity status --stored
  assert_contains "$output" "; the team 4.0 GiB (0.0 GiB in swap)"
  assert_contains "$output" "  T7: 3.0 GiB; builder a1b2c3d4 1.0 GiB,"
}

@test "status: the newest reading's use by the others, the team and each task, taking a reading first only when the newest is over 10 minutes old" {
  sample_machine
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  proc 100 99 512 60 "$T7_WT"
  proc 500 1 600 100 "$HOME/.no-mistakes/worktrees/af267dfa548d/01RUN"
  sessions "a1b2c3d4 T7-builder 100"
  rm "$HOME/.local/state/agent-team/quota-usage.json"
  run_bin -0 --separate-stderr team-capacity status
  assert_equal "$stderr" ""
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 1
  local at
  at=$(jq -r '.at | fromdateiso8601 | strflocaltime("%H:%M")' "$STATE_DIR/readings.jsonl")
  assert_equal "$output" "$(printf '%s\n' "home-pc at $at: other programs use 6.0 GiB of 32.0 GiB; the team 2.0 GiB (0.0 GiB in swap)" \
    "cpu: load 6 on 12 cores over 5 minutes, 0.5 per core; new work waits at 1.5 or more" \
    "cores: runs hold 0 of 21.6, 21.6 free; the limit is 2 times a base of 10.8; the workers have 10.8, from a budget of 10.8 and stacks at 0" \
    "  T7: 1.1 GiB; builder a1b2c3d4 0.5 GiB, stack conventioner-2 0.6 GiB" "  T9: 0.0 GiB" \
    "  gate: running a pipeline, 0.6 GiB" "quota: no reading")"
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c '[.schema, .machine, .stale, .settings.full_share, .settings.from.full_share, (.reading.tasks | length)]' <<<"$output")" \
    '["team-capacity/1","home-pc",false,0.9,"default",2]'
  # Nine minutes old, it reads the stored one; eleven, it takes a new one.
  age_by 540
  run_bin -0 team-capacity status
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 1
  age_by 120
  run_bin -0 team-capacity status --stored --json
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 1
  run_bin -0 team-capacity status --json
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 2
}

@test "status shows the reading's time in Daniel's zone, and in UTC with UTC after it when zone.json is bad" {
  sample_machine
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  run_bin -0 team-capacity status
  local at
  at=$(jq -r '.at' "$STATE_DIR/readings.jsonl")
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-capacity status --stored
  assert_equal "${lines[0]%%: other*}" "home-pc at $(TZ=Pacific/Kiritimati date -d "$at" +%H:%M)"
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-capacity status --stored
  assert_equal "${lines[0]%%: other*}" "home-pc at $(TZ=UTC date -d "$at" +%H:%M) UTC"
}

@test "status with no reading it can take says so on stderr and goes on with the stored ones" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  printf 'MemTotal:       33554432 kB\n' >"$TEAM_MEMINFO"
  rm "$HOME/.local/state/agent-team/quota-usage.json"
  run_bin -0 --separate-stderr team-capacity status
  assert_equal "$stderr" "team-capacity: took no reading of the machine's load: no MemTotal and MemAvailable in $TEAM_MEMINFO"
  assert_equal "$output" "$(printf '%s\n' "this machine: no reading of the machine's load yet" \
    "cpu: load 6 on 12 cores over 5 minutes, 0.5 per core; new work waits at 1.5 or more" \
    "cores: runs hold 0 of 21.6, 21.6 free; the limit is 2 times a base of 10.8; the workers have 10.8, from a budget of 10.8 and stacks at 0" \
    "quota: no reading")"
  run_bin -0 team-capacity status --stored --json
  assert_equal "$(jq -c '[.stale, .reading]' <<<"$output")" '[true,null]'
}

# load_file <line>: the load file read in place of the machine's own (TEAM_LOADAVG), holding <line>.
load_file() {
  echo "$1" >"$TEAM_LOADAVG"
}

# loaded_reading <minutes ago> <5-minute load, or null> [<cores>]: a stored reading of that age
# whose load is that on <cores> (12), or null; with no load key at all for "none".
loaded_reading() {
  mkdir -p "$STATE_DIR"
  jq -cn --argjson ago "$1" --arg five "$2" --argjson cpus "${3:-12}" '
    {at: (now - $ago * 60 | floor | todate), memory: {total: 1, others: 0}, cpu: null}
    + if $five == "none" then {} else {load: (if $five == "null" then null else {five: ($five | tonumber), cpus: $cpus} end)} end' \
    >>"$STATE_DIR/readings.jsonl"
}

@test "load: the load file's second number over the machine's cores, said and as JSON, taking no reading and no lock" {
  load_file '1.00 4.80 9.00 1/200 4242'
  mkdir -p "$HOME/.local/state/agent-team"
  local fd
  exec {fd}>>"$HOME/.local/state/agent-team/capacity.lock"
  flock -x "$fd"
  run_bin -0 --separate-stderr team-capacity load
  assert_equal "$output$stderr" "load 4.8 on 12 cores over 5 minutes, 0.4 per core; new work waits at 1.5 or more"
  run_bin -0 team-capacity load --json
  assert_equal "$(jq -c . <<<"$output")" '{"load":4.8,"cpus":12,"per_core":0.4,"figure":1.5,"full":false,"why":null,"comes":null,"queued":null,"since":null,"error":null,"says":"load 4.8 on 12 cores over 5 minutes, 0.4 per core; new work waits at 1.5 or more","allowance_wait":null}'
  [[ ! -e $STATE_DIR/readings.jsonl ]]
  run_bin -2 team-capacity load now
  assert_contains "$output" "unexpected argument 'now'"
}

@test "load: the cores are full at load_per_core per core exactly, not just under it, and capacity.json sets the figure" {
  load_file '0 18.00 0 1/200 4242'
  run_bin -0 team-capacity load --json
  assert_equal "$(jq -c '[.full, .per_core]' <<<"$output")" '[true,1.5]'
  run_bin -0 team-capacity load
  assert_equal "$output" "the machine's cores are full: load 18 on 12 cores over 5 minutes, 1.5 per core, and new work waits at 1.5 or more"
  # Judged unrounded: 1.499 per core is shown as 1.5 and is not full.
  load_file '0 17.99 0 1/200 4242'
  run_bin -0 team-capacity load --json
  assert_equal "$(jq -c '[.full, .per_core]' <<<"$output")" '[false,1.5]'
  mkdir -p "$HOME/.config/agent-team"
  echo '{"load_per_core": 0.4}' >"$HOME/.config/agent-team/capacity.json"
  load_file '0 4.80 0 1/200 4242'
  run_bin -0 team-capacity load
  assert_equal "$output" "the machine's cores are full: load 4.8 on 12 cores over 5 minutes, 0.4 per core, and new work waits at 0.4 or more"
  local bad
  for bad in 0 -1 '"1.5"'; do
    echo "{\"load_per_core\": $bad}" >"$HOME/.config/agent-team/capacity.json"
    run_bin -1 --separate-stderr team-capacity load
    assert_equal "$stderr" "team-capacity: $HOME/.config/agent-team/capacity.json: load_per_core must be a number above 0, not $bad"
  done
}

@test "load: macOS's braces are dropped, from the load file and from sysctl -n vm.loadavg in the C locale" {
  load_file '{ 1.20 2.40 3.00 }'
  run_bin -0 team-capacity load
  assert_equal "$output" "load 2.4 on 12 cores over 5 minutes, 0.2 per core; new work waits at 1.5 or more"
  as_macos
  stub_command sysctl
  stub_script sysctl <<'EOF'
[[ $* == "-n vm.loadavg" && ${LC_ALL:-} == C ]] || { echo "sysctl stub: unplanned call: $* (LC_ALL=${LC_ALL:-})" >&2; exit 127; }
echo "{ 1.00 36.00 3.00 }"
EOF
  unset TEAM_LOADAVG
  run_bin -0 --separate-stderr team-capacity load
  assert_equal "$output$stderr" "the machine's cores are full: load 36 on 12 cores over 5 minutes, 3 per core, and new work waits at 1.5 or more"
  stub_script sysctl <<'EOF'
echo "sysctl: unknown oid 'vm.loadavg'" >&2
exit 1
EOF
  run_bin -0 team-capacity load
  assert_equal "$output" "the load average could not be read (sysctl -n vm.loadavg failed: sysctl: unknown oid 'vm.loadavg'), so memory alone decides"
}

@test "load: a load file that is missing, empty or words, or cores that cannot be read, are said with the reason" {
  local line
  rm "$TEAM_LOADAVG"
  run_bin -0 team-capacity load
  assert_equal "$output" "the load average could not be read ($TEAM_LOADAVG cannot be read), so memory alone decides"
  run_bin -0 team-capacity load --json
  assert_equal "$(jq -c '[.load, .per_core, .full, .since, .error]' <<<"$output")" \
    "[null,null,false,null,\"$TEAM_LOADAVG cannot be read\"]"
  for line in '' 'one two three' '1.00 2.00'; do
    load_file "$line"
    run_bin -0 team-capacity load
    assert_equal "$output" "the load average could not be read ($TEAM_LOADAVG does not hold three load averages), so memory alone decides"
  done
  load_file '6.00 6.00 6.00 1/200 4242'
  unset TEAM_READING_CPUS
  stub_command nproc
  stub_script nproc <<'EOF'
exit 1
EOF
  run_bin -0 team-capacity load
  assert_equal "$output" "the load average could not be read (nproc --all could not count the machine's cores), so memory alone decides"
}

@test "load: the machine's cores are nproc --all's, never the cgroup's share, in the load, the reading, check and team-level, and jobs keeps nproc" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  unset TEAM_READING_CPUS
  stub_command nproc
  stub_script nproc <<'EOF'
if [[ $* == --all ]]; then echo 8; else echo 7; fi
EOF
  run_bin -0 team-capacity load --json
  assert_equal "$(jq -c .cpus <<<"$output")" 8
  run_bin -0 team-capacity sample
  age_by 120
  run_bin -0 team-capacity sample
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '[.load.cpus, .cpu.cpus]')" '[8,8]'
  # With no reading of the CPU, the budget is the share of the machine's cores.
  jq -c '.cpu = null' "$STATE_DIR/readings.jsonl" >"$STATE_DIR/readings.new"
  mv "$STATE_DIR/readings.new" "$STATE_DIR/readings.jsonl"
  run_bin -1 team-capacity check
  assert_contains "$output" " and 7.2 cores for the team; "
  run_bin -0 team-level status --stored --json
  assert_equal "$(jq -c '[.cpus, .budget.cores]' <<<"$output")" '[8,7.2]'
  rm "$STATE_DIR/readings.jsonl"
  run_bin -0 team-capacity jobs
  assert_equal "$output" 7
}

@test "load: full since the earliest of the latest readings that are each full, at most 15 minutes apart and from now" {
  load_file '0 24.00 0 1/200 4242'
  # since <the line of the reading expected, or null> [<its line when the file holds one stamped
  # ahead first>]
  since() {
    local at=null line=${2:-$1}
    [[ $line == null ]] || at=$(jq -s ".[$line].at" "$STATE_DIR/readings.jsonl")
    run_bin -0 team-capacity load --json
    assert_equal "$(jq -c .since <<<"$output")" "$at"
  }
  since null
  # All full: the oldest. A reading is judged at today's figure and its own cores.
  loaded_reading 30 24
  loaded_reading 20 12 8
  loaded_reading 6 24
  since 0
  # Today's figure, not the default: at 2 per core the reading of 1.5 per core breaks the run.
  mkdir -p "$HOME/.config/agent-team"
  echo '{"load_per_core": 2}' >"$HOME/.config/agent-team/capacity.json"
  since 2
  rm "$HOME/.config/agent-team/capacity.json"
  # One under the figure starts the run again.
  rm "$STATE_DIR/readings.jsonl"
  loaded_reading 30 24
  loaded_reading 20 17
  loaded_reading 10 24
  since 2
  # A gap of 16 minutes breaks it.
  rm "$STATE_DIR/readings.jsonl"
  loaded_reading 36 24
  loaded_reading 20 24
  loaded_reading 4 24
  since 2
  # 15 minutes apart holds the run and a second more breaks it. Both stamps come off one clock,
  # since a gap between two loaded_reading calls may be a second off what their ages say.
  local gap first
  for gap in 900:0 901:2; do
    first=${gap#*:} gap=${gap%:*}
    jq -cn --argjson gap "$gap" '(now - 300 | floor) as $last | ($last - $gap - 600, $last - $gap, $last)
      | {at: todate, memory: {total: 1, others: 0}, cpu: null, load: {five: 24, cpus: 12}}' >"$STATE_DIR/readings.jsonl"
    since "$first"
  done
  # A newest reading 16 minutes old leaves none.
  rm "$STATE_DIR/readings.jsonl"
  loaded_reading 26 24
  loaded_reading 16 24
  since null
  # A reading with no load, or a null one, is not full.
  rm "$STATE_DIR/readings.jsonl"
  loaded_reading 20 24
  loaded_reading 15 none
  loaded_reading 10 null
  loaded_reading 5 24
  since 3
  # One the machine stood idle for a tenth or more of is not full, whatever its load.
  rm "$STATE_DIR/readings.jsonl"
  loaded_reading 20 24
  loaded_reading 12 24
  jq -cs '.[-1].cpu = {cpus: 12, idle: 6} | .[]' "$STATE_DIR/readings.jsonl" >"$STATE_DIR/readings.new"
  mv "$STATE_DIR/readings.new" "$STATE_DIR/readings.jsonl"
  loaded_reading 4 24
  since 2
  # A reading stamped over 60 seconds ahead of the clock (put back since) is stale: it neither
  # starts the run nor breaks it. One within those 60 seconds counts.
  rm "$STATE_DIR/readings.jsonl"
  loaded_reading -180 24
  loaded_reading 10 24
  loaded_reading -0.5 24
  since 0 1
  # Not full now: no time, whatever the readings say.
  load_file '0 6.00 0 1/200 4242'
  run_bin -0 team-capacity load --json
  assert_equal "$(jq -c .since <<<"$output")" null
}

@test "load: the time the cores have been full since is Daniel's zone's, and UTC with UTC after it when zone.json is bad" {
  load_file '0 29.02 0 1/200 4242'
  loaded_reading 10 24
  local at
  at=$(jq -r .at "$STATE_DIR/readings.jsonl")
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  TEAM_READING_CPUS=8 run_bin -0 team-capacity load
  assert_equal "$output" "the machine's cores are full since $(TZ=Pacific/Kiritimati date -d "$at" +%H:%M): load 29.02 on 8 cores over 5 minutes, 3.63 per core, and new work waits at 1.5 or more"
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  TEAM_READING_CPUS=8 run_bin -0 --separate-stderr team-capacity load
  assert_contains "$output" "cores are full since $(TZ=UTC date -d "$at" +%H:%M) UTC: load 29.02"
}

@test "sample: each reading keeps the 5-minute load and the machine's cores, or null when it cannot be read, the reading still going in" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  load_file '1.00 4.80 9.00 1/200 4242'
  run_bin -0 team-capacity sample
  assert_equal "$(jq -c .load "$STATE_DIR/readings.jsonl")" '{"five":4.8,"cpus":12}'
  age_by 120
  rm "$TEAM_LOADAVG"
  run_bin -0 --separate-stderr team-capacity sample
  assert_equal "$output$stderr" ""
  assert_equal "$(tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c '[has("load"), .load, .memory.total > 0]')" '[true,null,true]'
}

@test "status carries the load: cpu_load in its JSON, and its cpu line after the first" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading '.load = {five: 24, cpus: 12}'
  load_file '0 24.00 0 1/200 4242'
  local at
  at=$(jq -r .at "$STATE_DIR/readings.jsonl")
  run_bin -0 team-capacity status --stored
  assert_equal "${lines[1]}" "cpu: the machine's cores are full since $(date -d "$at" +%H:%M): load 24 on 12 cores over 5 minutes, 2 per core, and new work waits at 1.5 or more"
  assert_contains "${lines[2]}" "cores: runs hold "
  assert_contains "${lines[3]}" "  T7: "
  run_bin -0 team-capacity status --stored --json
  assert_equal "$(jq -c '.cpu_load | [.load, .cpus, .per_core, .figure, .full, .since, .error]' <<<"$output")" \
    "[24,12,2,1.5,true,\"$at\",null]"
}

@test "check --holding warns when the newest reading is over 15 minutes old, naming the heartbeat's log or its enable" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  base_set
  run_bin -0 team-capacity install
  level_applied manual full 1080
  run_bin -0 team-capacity check
  run_bin -1 team-capacity check --holding
  assert_equal "$output" "WARN manual, full (90%): no reading of the machine's load yet, so no budget; load 0.5 per core; no reading of the machine's load in the last 15 minutes, though this machine holds the lease, whose heartbeat takes one every 5; fix: the capacity step's lines in ~/.local/state/agent-team/heartbeat.log say why it takes none"
  run_bin -1 team-capacity check --holding --heartbeat disabled
  assert_contains "$output" "; fix: team-timers enable"
  run_bin -0 team-capacity sample
  run_bin -0 team-capacity check --holding
  age_by 960
  run_bin -0 team-capacity check --json --holding
  assert_equal "$(jq -r .verdict <<<"$output")" WARN
  run_bin -2 team-capacity check --heartbeat sometimes
}

@test "admit admits what fits the level's budget beside what is reserved, refuses a byte more with the numbers, and reserves each admission for 10 minutes" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # Minor: 30% of 32 GiB, 9.6 GiB. The builder reserves its 1 GiB of use; the stack its 3 GiB of
  # mem_limits, above its 2 GiB of use; the gate its 2.2 GiB seed; and, with a session live and no
  # test run costed, runs the 1.5 GiB of test_gib.
  busy_reading
  level minor
  assert_equal "$(reserved_items)" '["sessions_use","session:builder","T7",1]
["stacks","stack:conventioner","T7",3]
["gates","gate",null,2.2]
["runs","room",null,1.5]'
  local test_bytes=$((3 * GIB / 2))
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c '.room | del(.bytes)' <<<"$output")" '{"mode":"manual","level":"minor","share":0.3,"budget_bytes":10307921510}'
  local room
  room=$(jq .room.bytes <<<"$output")
  assert_equal "$room" $((10307921510 - GIB - 3 * GIB - 2362232013 - test_bytes))
  assert_equal "$(jq .reserved.bytes <<<"$output")" $((GIB + 3 * GIB + 2362232013 + test_bytes))

  run_bin -75 --separate-stderr team-capacity admit --kind stack:other --task T9 --seed-bytes $((room + 1))
  assert_equal "$output" ""
  assert_equal "$stderr" "no room for stack:other at minor (30%): 7.7 GiB of 9.6 GiB reserved, a stack of other needs 1.9 GiB; room comes when the team's work shrinks or the level rises"
  [[ ! -e $STATE_DIR/admitted.json ]]
  run_bin -0 --separate-stderr team-capacity admit --kind stack:other --task T9 --name other-9 --seed-bytes "$room"
  assert_equal "${lines[1]}" "admitted stack:other at minor (30%): a stack of other needs 1.9 GiB, 7.7 GiB of 9.6 GiB reserved before it"
  assert_equal "$(jq -c 'map(del(.at, .id))' "$STATE_DIR/admitted.json")" "[{\"kind\":\"stack:other\",\"task\":\"T9\",\"name\":\"other-9\",\"bytes\":$room}]"
  # The admission is reserved at its estimate, with no use yet, so nothing more fits.
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c '.reserved.items[] | select(.part == "admissions") | [.kind, .task, .name, (.admitted | test("Z$")), .estimate_bytes, .use_bytes, .bytes]' <<<"$output")" \
    "[\"stack:other\",\"T9\",null,true,$room,null,$room]"
  assert_equal "$(jq .room.bytes <<<"$output")" 0
  run_bin -75 --separate-stderr team-capacity admit --kind session:reviewer --task T9
  assert_equal "$stderr" "no room for session:reviewer at minor (30%): 9.6 GiB of 9.6 GiB reserved, a reviewer needs 0.5 GiB; room comes when the team's work shrinks or the level rises"
  # Ten minutes on, the readings hold what it started, and it reserves nothing; the next
  # admission's write keeps its entry an hour more, for one still waiting, and then drops it.
  age_admissions 601
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  assert_equal "$(jq -c 'map(.kind)' "$STATE_DIR/admitted.json")" '["stack:other","session:reviewer"]'
  age_admissions 3600
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  assert_equal "$(jq -c 'map(.kind)' "$STATE_DIR/admitted.json")" '["session:reviewer","session:reviewer"]'
  # An entry that reserves nothing asks for no session list.
  assert_equal "$(stub_calls claude)" ""
  # A heavy run's kind costs has no sample of yet is at heavy_gib, more than is free with no run
  # live, so it starts alone, held at that room.
  run_waiter aaaaaaaaaaaa heavy:tests-run 5
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" "admitted heavy:tests-run: its size is not known yet, so it starts alone, held at the 2.9 GiB free for runs"
}

# agents <text>: what claude agents --json prints, the setup's stub reading it.
agents() {
  printf '%s\n' "$1" >"$STUB_FIXTURES/agents.json"
}

# launched <task> <role> <session> [<admission id>]: the launch team-worker logs once its session
# has started, now, on the admission <admission id>; with none, a launch from before launches
# named their admissions.
launched() {
  jq -cn --arg t "$1" --arg r "$2" --arg s "$3" --arg a "${4:-}" \
    '{ts: (now | floor | todate), task: $t, event: "launch", role: $r, session: $s, worktree: "/w/1", toolkits: []}
     + if $a == "" then {} else {admission: $a} end' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# The id of the admission admit made last.
newest_admission() {
  jq -r '.[-1].id' "$STATE_DIR/admitted.json"
}

# The admissions of status --json, one compact [kind, task] per item.
admissions() {
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" status --json | jq -c '.reserved.items[] | select(.part == "admissions") | [.kind, .task]'
}

# Move every admission and launch <seconds> back.
seconds_pass() {
  local back="(fromdateiso8601 - $1 | todate)"
  jq -c "map(.at |= $back)" "$STATE_DIR/admitted.json" >"$STATE_DIR/admitted.back"
  mv "$STATE_DIR/admitted.back" "$STATE_DIR/admitted.json"
  jq -c "if .event == \"launch\" then .ts |= $back else . end" "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/ledger.back"
  mv "$TEAM_HOME/ledger.back" "$TEAM_HOME/ledger.jsonl"
}

# Past a launch's grace, inside the 10 minutes.
two_minutes_pass() {
  seconds_pass 120
}

@test "a session just launched keeps its admission though the list does not hold it yet, then a stopped one is released" {
  busy_reading
  level minor
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  launched T9 reviewer c0000009 "$(newest_admission)"
  # The list has not caught up with the launch, or the daemon is restarting: kept, and the next
  # admission keeps it too.
  agents '[]'
  assert_equal "$(admissions)" '["session:reviewer","T9"]'
  run_bin -0 team-capacity admit --kind session:planner --task T5
  assert_equal "$(jq -c 'map([.kind, .task])' "$STATE_DIR/admitted.json")" '[["session:reviewer","T9"],["session:planner","T5"]]'
  # Past the grace, the list's word stands.
  two_minutes_pass
  assert_equal "$(admissions)" '["session:planner","T5"]'
}

@test "admit judges a launch by when its list was read, so a wait for the lock releases no session the list could not judge" {
  busy_reading
  level full
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  stub_script claude <<'EOF'
touch "$STUB_FIXTURES/listed"
echo '[]'
EOF
  # Admit reads its list, then waits on the lock the test holds.
  local lock slow
  exec {lock}>>"$HOME/.local/state/agent-team/capacity.lock"
  flock -x "$lock"
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" admit --kind session:planner --task T5 >"$BATS_TEST_TMPDIR/admit.out" 2>&1 3>&- {lock}>&- &
  slow=$!
  wait_for_condition 10 "admit to read its session list ($STUB_FIXTURES/listed)" test -e "$STUB_FIXTURES/listed"
  # A real minute's wait is too slow for the suite, so this launch is 61 seconds old by the time
  # admit judges it and under a minute old at the list's read, three seconds back: as with a later
  # launch, that list cannot say this session has stopped.
  sleep 3
  local back='now | floor | . - 61 | todate'
  jq -c --arg at "$(jq -nr "$back")" '. + [{at: $at, kind: "session:builder", task: "T7", name: null, bytes: 1, pid: null}]' \
    "$STATE_DIR/admitted.json" >"$STATE_DIR/admitted.more"
  mv "$STATE_DIR/admitted.more" "$STATE_DIR/admitted.json"
  jq -cn --arg at "$(jq -nr "$back")" '{ts: $at, task: "T7", event: "launch", role: "builder", session: "c0000007", worktree: "/w/1", toolkits: []}' \
    >>"$TEAM_HOME/ledger.jsonl"
  flock -u "$lock"
  exec {lock}>&-
  local code=0
  wait "$slow" || code=$?
  assert_equal "$code" 0
  assert_equal "$(jq -c 'map([.kind, .task])' "$STATE_DIR/admitted.json")" \
    '[["session:reviewer","T9"],["session:builder","T7"],["session:planner","T5"]]'

  # The next admission's list, read past that launch's minute, has the last word.
  run_bin -0 team-capacity admit --kind session:planner --task T6
  assert_equal "$(jq -c 'map([.kind, .task])' "$STATE_DIR/admitted.json")" \
    '[["session:reviewer","T9"],["session:planner","T5"],["session:planner","T6"]]'
}

@test "what claude agents leaves running holds no admission's lock, and a slow list holds no other admission" {
  busy_reading
  level full
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  launched T9 reviewer c0000009 "$(newest_admission)"
  two_minutes_pass
  # The list leaves a process behind, as a daemon it starts would, inheriting all but its output.
  stub_script claude <<'EOF'
sleep 120 >/dev/null 2>&1 &
echo "$!" >>"$STUB_FIXTURES/left-behind"
echo '[]'
EOF
  run_bin -0 team-capacity admit --kind session:planner --task T5
  run_bin -0 team-capacity admit --kind session:builder --task T5
  # It waited on nothing left behind: each is still running to be killed.
  local pid
  while read -r pid; do kill "$pid"; done <"$STUB_FIXTURES/left-behind"

  # Nor does what it leaves behind from the list of a reading the admission takes itself.
  sample_machine
  age_by 660
  run_bin -0 team-capacity admit --kind session:planner --task T7
  local after_reading
  after_reading=$(flock -n "$HOME/.local/state/agent-team/capacity.lock" echo free || echo held)
  while read -r pid; do kill "$pid" 2>/dev/null || true; done <"$STUB_FIXTURES/left-behind"
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 2
  assert_equal "$after_reading" free

  # A list that hangs has the next admission wait for nothing but its own.
  stub_script claude <<'EOF'
sleep 5
echo '[]'
EOF
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" admit --kind session:planner --task T6 >/dev/null 2>&1 3>&- &
  local slow=$!
  sleep 1
  local fast
  fast=$(flock -n "$HOME/.local/state/agent-team/capacity.lock" echo free || echo held)
  kill "$slow" 2>/dev/null || true
  wait "$slow" 2>/dev/null || true
  assert_equal "$fast" free
}

@test "an admission whose session has stopped no longer counts as reserved, at its estimate or in the stored reading" {
  busy_reading
  level minor
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  # No launch is logged yet, so its session may still be starting: kept, with no session list read.
  assert_equal "$(admissions)" '["session:reviewer","T9"]'
  assert_equal "$(stub_calls claude)" ""
  # Its session runs: kept.
  launched T9 reviewer c0000009 "$(newest_admission)"
  agents '[{"id": "c0000009", "sessionId": "c0000009-1111", "name": "T9-reviewer", "status": "busy"}]'
  assert_equal "$(admissions)" '["session:reviewer","T9"]'
  # A list that cannot be read says nothing of it: kept.
  agents 'not a list'
  assert_equal "$(admissions)" '["session:reviewer","T9"]'
  # Its session is gone: released, within its 10 minutes, and the next admission drops it.
  two_minutes_pass
  agents '[]'
  assert_equal "$(admissions)" ""
  run_bin -0 team-capacity admit --kind session:planner --task T5
  assert_equal "$(jq -c 'map([.kind, .task])' "$STATE_DIR/admitted.json")" '[["session:planner","T5"]]'
}

@test "a stopped session's admission leaves its use and share of the room for runs out of a stored reading that still holds it" {
  busy_reading '.tasks += [{task: "T9", memory: 1073741824, cpu: null, cpu_nsec: null, stacks: [],
    sessions: [{id: "c0000009", role: "reviewer", memory: 1073741824, cpu_seconds: 1}]}]'
  level minor
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  launched T9 reviewer c0000009 "$(newest_admission)"
  agents '[{"id": "c0000009", "status": "busy"}]'
  assert_contains "$(reserved_items)" '"session:reviewer","T9"'
  two_minutes_pass
  agents '[]'
  [[ $(reserved_items) != *'"T9"'* ]]
}

@test "each admission pairs with its own launch: a later one's session running keeps it, and another task's or role's says nothing" {
  busy_reading
  level full
  # Both sessions run while the next admissions read the list, which keeps theirs.
  agents '[{"id": "c0000001", "status": "busy"}, {"id": "c0000002", "status": "busy"}]'
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  launched T9 reviewer c0000001 "$(newest_admission)"
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  launched T9 reviewer c0000002 "$(newest_admission)"
  run_bin -0 team-capacity admit --kind session:builder --task T9
  run_bin -0 team-capacity admit --kind session:reviewer --task T8
  assert_equal "$(jq length "$STATE_DIR/admitted.json")" 4
  two_minutes_pass
  # A launch before the admission, and one of another role or task, are not its session.
  agents '[{"id": "c0000002", "status": "busy"}]'
  assert_equal "$(admissions | sort)" '["session:builder","T9"]
["session:reviewer","T8"]
["session:reviewer","T9"]'
  agents '[]'
  assert_equal "$(admissions | sort)" '["session:builder","T9"]
["session:reviewer","T8"]'
  # A session listed by its full id only counts.
  agents '[{"sessionId": "c0000002-1111-4222-8333-444455556666", "status": "busy"}]'
  assert_equal "$(admissions | sort)" '["session:builder","T9"]
["session:reviewer","T8"]
["session:reviewer","T9"]'
  # A stack's admission and a heavy run's name no session, so no launch releases them.
  run_bin -0 team-capacity admit --kind stack:other --task T9 --name other-9 --seed-bytes 1024
  agents '[]'
  assert_contains "$(admissions)" '"stack:other","T9"'
}

@test "the plan reads an admission's session from the list it is given" {
  busy_reading
  level minor
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  launched T9 reviewer c0000009 "$(newest_admission)"
  echo '[]' >"$BATS_TEST_TMPDIR/sessions.json"
  run_bin -0 team-capacity plan --json --sessions "$BATS_TEST_TMPDIR/sessions.json"
  assert_equal "$(stub_calls claude)" ""
}

# wall-clock: the list's read is its file's time, which the kernel writes from the real clock, so
# with the clock moved ahead a list written now reads as older than a launch logged now.
# bats test_tags=wall-clock
@test "the plan takes the time of the list it is given as the list's read, so a list older than a launch releases nothing" {
  busy_reading
  level full
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  launched T9 reviewer c0000009 "$(newest_admission)"
  seconds_pass 90
  echo '[]' >"$BATS_TEST_TMPDIR/sessions.json"
  touch -d '2 minutes ago' "$BATS_TEST_TMPDIR/sessions.json"
  run_bin -0 --separate-stderr team-capacity plan --json --sessions "$BATS_TEST_TMPDIR/sessions.json"
  local kept
  kept=$(jq .reserved <<<"$output")
  # The same list, read now, is a minute past that launch.
  touch "$BATS_TEST_TMPDIR/sessions.json"
  run_bin -0 --separate-stderr team-capacity plan --json --sessions "$BATS_TEST_TMPDIR/sessions.json"
  assert_equal "$((kept - $(jq .reserved <<<"$output")))" "$(jq '.[0].bytes' "$STATE_DIR/admitted.json")"
}

@test "status: every live session reserves its use, in its admission window or not, and runs the room its sessions' estimates leave over their uses" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 2}' >"$HOME/.config/agent-team/capacity.json"
  # With no session there is no room kept for runs.
  team_reading 8
  assert_equal "$(reserved_split)" '{"bytes":0,"sessions_use":0,"runs":0,"admissions":0,"stacks":0,"gates":0}'
  # Three sessions: each reserves its use, and runs what their estimates leave over their uses,
  # 1 + 1.5 + 0.5 GiB, above the 1.5 GiB of one test run.
  team_reading 8 "T7 builder a1 1" "T7 reviewer b2 0.5" "T9 builder c3 1.5"
  assert_equal "$(reserved_items)" '["sessions_use","session:builder","T7",1]
["sessions_use","session:reviewer","T7",0.5]
["sessions_use","session:builder","T9",1.5]
["runs","room",null,3]'
  assert_equal "$(reserved_split)" '{"bytes":6,"sessions_use":3,"runs":3,"admissions":0,"stacks":0,"gates":0}'
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c '.reserved.items[-1] | [.name, .estimate_bytes, .use_bytes]' <<<"$output")" '["kept for runs",null,null]'

  # T9's builder admitted again, with no launch logged: c3, which a reading held before, cannot be
  # that admission's, so it is at its estimate, as T11's planner, not up yet, is.
  run_bin -0 team-capacity admit --kind session:builder --task T9
  run_bin -0 team-capacity admit --kind session:planner --task T11
  assert_equal "${lines[1]}" "admitted session:planner at full (90%): a planner needs 2.0 GiB, 8.0 GiB of 20.0 GiB reserved before it"
  assert_equal "$(reserved_items)" '["sessions_use","session:builder","T7",1]
["sessions_use","session:reviewer","T7",0.5]
["sessions_use","session:builder","T9",1.5]
["admissions","session:builder","T9",2]
["admissions","session:planner","T11",2]
["runs","room",null,3]'
  assert_equal "$(reserved_split)" '{"bytes":10,"sessions_use":3,"runs":3,"admissions":4,"stacks":0,"gates":0}'
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c --argjson gib "$GIB" '.reserved.items[2] | [.part, .name, .estimate_bytes / $gib, .use_bytes / $gib]' <<<"$output")" '["sessions_use","c3",2,1.5]'
  assert_equal "$(jq -c '.reserved.items[] | select(.part == "admissions") | [.name, .use_bytes]' <<<"$output")" $'[null,null]\n[null,null]'

  # One using more than its estimate reserves its use and adds nothing to what runs keep: of 1,
  # 1.5, 0, 1.75, 0.75 and 1.5 GiB, 6.5 GiB. Each admission with no launch logged is held by a
  # session of its kind and task that no reading held before it. Ten minutes on, nothing changes.
  sleep 1
  team_reading 8 "T7 builder a1 1" "T7 reviewer b2 0.5" "T9 builder c3 3" "T9 builder f6 0.5" "T11 planner d4 0.25" "T11 planner e5 1.25"
  assert_equal "$(reserved_items)" '["sessions_use","session:planner","T11",0.25]
["sessions_use","session:planner","T11",1.25]
["sessions_use","session:builder","T7",1]
["sessions_use","session:reviewer","T7",0.5]
["sessions_use","session:builder","T9",3]
["sessions_use","session:builder","T9",0.5]
["runs","room",null,6.5]'
  local split='{"bytes":13,"sessions_use":6.5,"runs":6.5,"admissions":0,"stacks":0,"gates":0}'
  assert_equal "$(reserved_split)" "$split"
  age_admissions 601
  assert_equal "$(reserved_split)" "$split"
}

@test "status: an admission whose session a reading holds makes no item of its own, and one no reading holds yet is reserved at its estimate" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 2}' >"$HOME/.config/agent-team/capacity.json"
  team_reading 8
  agents '[{"id": "c3c3c3c3", "status": "busy"}, {"id": "c4c4c4c4", "status": "busy"}]'
  run_bin -0 team-capacity admit --kind session:builder --task T9
  launched T9 builder c3c3c3c3 "$(newest_admission)"
  # No reading holds its session yet: at its estimate.
  assert_equal "$(reserved_items)" '["admissions","session:builder","T9",2]'
  # A reading holds it at 0.25 GiB: the session's item stands for it, and runs keep its gap to its
  # estimate.
  team_reading 8 "T9 builder c3c3c3c3 0.25"
  assert_equal "$(reserved_items)" '["sessions_use","session:builder","T9",0.25]
["runs","room",null,1.75]'
  # A second builder of T9, launched since, is not the session the reading holds: at its estimate,
  # until a reading holds its own.
  run_bin -0 team-capacity admit --kind session:builder --task T9
  launched T9 builder c4c4c4c4 "$(newest_admission)"
  assert_equal "$(reserved_items)" '["sessions_use","session:builder","T9",0.25]
["admissions","session:builder","T9",2]
["runs","room",null,1.75]'
  team_reading 8 "T9 builder c3c3c3c3 0.25" "T9 builder c4c4c4c4 2.5"
  local held='["sessions_use","session:builder","T9",0.25]
["sessions_use","session:builder","T9",2.5]
["runs","room",null,1.75]'
  assert_equal "$(reserved_items)" "$held"
  age_admissions 601
  assert_equal "$(reserved_items)" "$held"
  # admitted.json keeps what admit wrote, never the session a status paired it with.
  assert_equal "$(jq -c 'map(keys)' "$STATE_DIR/admitted.json")" '[["at","bytes","id","kind","name","task"],["at","bytes","id","kind","name","task"]]'
  run_bin -0 team-capacity admit --kind session:planner --task T11
  assert_equal "$(jq -c 'map(has("session")) | unique' "$STATE_DIR/admitted.json")" '[false]'
}

@test "status: five builders a reading holds early are each reserved at their use, and runs keep what their estimates leave" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 1}' >"$HOME/.config/agent-team/capacity.json"
  team_reading 8
  agents '[{"id": "b1b1b1b1", "status": "busy"}, {"id": "b2b2b2b2", "status": "busy"}, {"id": "b3b3b3b3", "status": "busy"},
    {"id": "b4b4b4b4", "status": "busy"}, {"id": "b5b5b5b5", "status": "busy"}]'
  local n
  for n in 1 2 3 4 5; do
    run_bin -0 team-capacity admit --kind session:builder --task "T$n"
    launched "T$n" builder "b${n}b${n}b${n}b${n}" "$(newest_admission)"
  done
  # A reading seconds after their launches holds each at 0.1 GiB, a fraction of what it grows to.
  team_reading 8 "T1 builder b1b1b1b1 0.1" "T2 builder b2b2b2b2 0.1" "T3 builder b3b3b3b3 0.1" \
    "T4 builder b4b4b4b4 0.1" "T5 builder b5b5b5b5 0.1"
  local split='{"bytes":5,"sessions_use":0.5,"runs":4.5,"admissions":0,"stacks":0,"gates":0}'
  assert_equal "$(reserved_split)" "$split"
  age_admissions 601
  assert_equal "$(reserved_split)" "$split"
}

@test "status: a live run that holds part of the room kept for runs leaves only the rest of it kept" {
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 1.8}' >"$HOME/.config/agent-team/capacity.json"
  level full
  # The session's estimate leaves 1.7 GiB over its use, more than one test run's 1.5.
  team_reading 8 "T7 builder c0000001 0.1"
  run_entry t1 test:bats "$$" 1536
  assert_equal "$(reserved_items)" '["sessions_use","session:builder","T7",0.1]
["runs","test:bats","T7",1.5]
["runs","room",null,0.2]'
  assert_equal "$(reserved_split)" '{"bytes":1.8,"sessions_use":0.1,"runs":1.7,"admissions":0,"stacks":0,"gates":0}'
}

@test "admit on home-pc's numbers:seven idle builders at their use and the room for runs leave room for an eighth builder and a heavy run" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # full's 16.4 GiB budget on 2026-11-01, when builders were estimated at their learned peak,
  # 2.4 GiB, and seven of them left nothing to admit. At a builder's average, its 0.5 GiB seed
  # here, their estimates leave 3.5 - 1.5 = 2 GiB over their uses, above one test run's 1.5.
  team_reading 11.6 "T1 builder s1 0.1" "T2 builder s2 0.15" "T3 builder s3 0.2" "T4 builder s4 0.2" \
    "T5 builder s5 0.25" "T6 builder s6 0.3" "T7 builder s7 0.3"
  assert_equal "$(reserved_split)" '{"bytes":3.5,"sessions_use":1.5,"runs":2,"admissions":0,"stacks":0,"gates":0}'
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -r '.room.budget_bytes' <<<"$output")" 17609365914
  run_bin -0 team-capacity admit --kind session:builder --task T8
  assert_equal "${lines[1]}" "admitted session:builder at full (90%): a builder needs 0.5 GiB, 3.5 GiB of 16.4 GiB reserved before it"
  run_waiter aaaaaaaaaaaa heavy:tests-run 5
  ask 0 aaaaaaaaaaaa
  assert_regex "$output" '^admitted heavy:tests-run: it needs 5\.0 GiB, [0-9.]+ GiB free for runs before it$'
}

@test "admit refuses everything at level none, and with no reading to size the budget by fails" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  level none
  local kind
  for kind in session:planner stack:conventioner gate; do
    run_bin -75 --separate-stderr team-capacity admit --kind "$kind" --task T7
    assert_equal "$stderr" "no room for $kind: the team is at level none: nothing starts; room comes when Daniel raises the level"
  done
  # In automatic mode the level rises on its own once Daniel's programs leave room.
  jq -cn '{ts: (now | floor | todate), mode: "auto", level: "none", by: "auto", machine: "home-pc"}' >>"$TEAM_HOME/level.jsonl"
  run_bin -75 --separate-stderr team-capacity admit --kind session:planner --task T7
  assert_equal "$stderr" "no room for session:planner: the team is at level none: nothing starts; room comes when the level rises"
  [[ ! -e $STATE_DIR/admitted.json ]]
  # A newest reading over 10 minutes old is taken anew first; one it cannot take leaves no budget.
  level full
  age_by 660
  run_bin -0 team-capacity admit --kind session:planner --task T7
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 2
  rm "$STATE_DIR/readings.jsonl"
  printf 'MemTotal:       33554432 kB\n' >"$TEAM_MEMINFO"
  run_bin -1 --separate-stderr team-capacity admit --kind session:planner --task T7
  assert_equal "$stderr" "team-capacity: took no reading of the machine's load: no MemTotal and MemAvailable in $TEAM_MEMINFO
team-capacity: no reading of the machine's load, so no budget to admit session:planner by: team-capacity sample says why it takes none"
}

@test "admit in a builder's session reads the level as anywhere: none refuses, full admits" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  level none
  AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run_bin -75 --separate-stderr team-capacity admit --kind stack:conventioner --task T7
  assert_equal "$stderr" "no room for stack:conventioner: the team is at level none: nothing starts; room comes when Daniel raises the level"
  level full
  AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run_bin -0 team-capacity admit --kind stack:conventioner --task T7
  [[ -s $STATE_DIR/admitted.json ]]
}

@test "status: a stack admitted in the last 10 minutes that the reading shows running is reserved once, at the larger of the two" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # T7's conventioner-2 runs at 2 GiB of its 3 GiB of limits.
  busy_reading
  jq -cn --argjson gib "$GIB" '[{at: (now - 120 | floor | todate), kind: "stack:conventioner", task: "T7", name: "conventioner-2", bytes: (3.5 * $gib), pid: null},
    {at: (now - 60 | floor | todate), kind: "stack:conventioner", task: "T9", name: "conventioner-9", bytes: (3 * $gib), pid: null}]' >"$STATE_DIR/admitted.json"
  # T7's admission names the stack the reading holds; T9's, not running yet, is reserved as an
  # admission.
  assert_equal "$(reserved_items | grep stack:)" '["stacks","stack:conventioner","T7",3.5]
["admissions","stack:conventioner","T9",3]'
}

@test "status: a stack admitted while another stack of its kind and task runs is reserved beside it, not as it" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # T7's conventioner-2 runs at 2 GiB of its 3 GiB of limits, started long ago; an instance of the
  # same project and task, admitted a minute ago, is not running yet.
  busy_reading
  jq -cn --argjson gib "$GIB" '[{at: (now - 60 | floor | todate), kind: "stack:conventioner", task: "T7", bytes: (3 * $gib), pid: null}]' \
    >"$STATE_DIR/admitted.json"
  assert_equal "$(reserved_items | grep stack:)" '["stacks","stack:conventioner","T7",3]
["admissions","stack:conventioner","T7",3]'
  run_bin -0 team-capacity status --json
  assert_equal "$(jq '[.reserved.items[] | select(.kind | startswith("stack:")) | .bytes] | add' <<<"$output")" $((6 * GIB))
  # The same, named for the instance team-stack admitted.
  jq -cn --argjson gib "$GIB" '[{at: (now - 60 | floor | todate), kind: "stack:conventioner", task: "T7", name: "conventioner-2-e2e", bytes: (3 * $gib), pid: null}]' \
    >"$STATE_DIR/admitted.json"
  assert_equal "$(reserved_items | grep stack:)" '["stacks","stack:conventioner","T7",3]
["admissions","stack:conventioner","T7",3]'
}

@test "status: a gate stack is reserved at its mem_limits while its gate run works in it, and at its use once that run is over" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # The gate's stack nmval-t202 at 0.25 GiB of its 2.75 GiB of limits, its run still working in it.
  local stack='{name: "nmval-t202", class: "gate", task: null, project: null, kind: "gate", memory: ($gib / 4), cpu: 0,
    limits: ($gib * 2.75)}'
  busy_reading ".stacks += [$stack + {in_use: true}]"
  assert_equal "$(reserved_items | grep stack:gate)" '["stacks","stack:gate",null,2.75]'
  # Its run is over: its use.
  : >"$STATE_DIR/readings.jsonl"
  busy_reading ".stacks += [$stack + {in_use: false}]"
  assert_equal "$(reserved_items | grep stack:gate)" '["stacks","stack:gate",null,0.25]'
  # A reading from before it was read whether a run works in it: its mem_limits, as before.
  : >"$STATE_DIR/readings.jsonl"
  busy_reading ".stacks += [$stack]"
  assert_equal "$(reserved_items | grep stack:gate)" '["stacks","stack:gate",null,2.75]'
}

@test "status reserves each admitted run of the table as a runs item, at its kind's estimate or its use once higher" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # The reading saw the run use 9 GiB: the reservation reads the table, not the reading.
  busy_reading ".runs = [{id: \"r1\", kind: \"heavy:tests-run\", task: \"T7\", exclusive: true, state: \"admitted\",
                          pid: 4242, memory: (9 * $GIB), session: null}]"
  run_entry r1 heavy:tests-run 4242 0
  local run=$RUN_FD
  # A run not yet admitted reserves nothing. The live heavy run's 5 GiB is above what the session's
  # estimate leaves over its use, none, and one test run's 1.5 GiB, so runs reserve it alone.
  run_entry r2 heavy:checks 4300 0 '.state = "waiting" | .admitted = null'
  assert_equal "$(reserved_items)" '["sessions_use","session:builder","T7",1]
["stacks","stack:conventioner","T7",3]
["gates","gate",null,2.2]
["runs","heavy:tests-run","T7",5]'
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c '.reserved.items[-1]' <<<"$output")" \
    '{"part":"runs","entry":"r1","kind":"heavy:tests-run","task":"T7","name":"tests/run in ~/t7","estimate_bytes":5368709120,"use_bytes":0,"bytes":5368709120}'
  assert_equal "$(jq .reserved.runs <<<"$output")" 5368709120
  echo "$((6 * GIB)) $((6 * GIB))" >"$STATE_DIR/runs/r1/use"
  assert_equal "$(reserved_items | grep heavy)" '["runs","heavy:tests-run","T7",6]'
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  [[ ${lines[1]} == *", 12.2 GiB of 20.0 GiB reserved before it" ]]
  assert_equal "$(jq -c 'map([.kind, has("pid")])' "$STATE_DIR/admitted.json")" '[["session:reviewer",false]]'
  # A dead entry reserves nothing.
  exec {run}>&-
  assert_equal "$(reserved_items | grep -c heavy || true)" 0
}

@test "status holds a run that names its estimate at it or its peak, a test run past its first 10 minutes at its peak" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  run_entry r1 heavy:tests-run 4242 0
  local heavy=$RUN_FD test
  run_entry t1 test:tests-run 4300 0
  test=$RUN_FD
  reserved_runs() { reserved_items | jq -r 'select(.[0] == "runs" and .[1] != "room") | "\(.[1]) \(.[3])"'; }
  # Naming none, each is held at the larger of its kind's estimate and its use.
  run_uses r1 1 7
  run_uses t1 2 3
  assert_equal "$(reserved_runs)" $'heavy:tests-run 5\ntest:tests-run 2'
  run_change r1 '.estimate_bytes = 4 * $gib'
  run_change t1 '.estimate_bytes = 4 * $gib'
  assert_equal "$(reserved_runs)" $'heavy:tests-run 7\ntest:tests-run 4'
  run_uses r1 1 3
  run_uses t1 1 5
  assert_equal "$(reserved_runs)" $'heavy:tests-run 4\ntest:tests-run 5'
  # Eleven minutes on, the test run holds what it has taken, and the heavy run what it did.
  run_uses t1 1 2
  run_change r1 '.admitted |= (fromdateiso8601 - 660 | todate)'
  run_change t1 '.admitted |= (fromdateiso8601 - 660 | todate)'
  assert_equal "$(reserved_runs)" $'heavy:tests-run 4\ntest:tests-run 2'
  exec {heavy}>&- {test}>&-
  assert_equal "$(reserved_runs)" ""
}

@test "an admission with a pid, a heavy run's from before the run table, reserves nothing and is kept an hour past its 10 minutes" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  # Its team-heavy still holds the heavy-run lock.
  hold_heavy "tests/run in ~/t7 (pid 4242, T7) since $(date -u +%FT%TZ)"
  jq -cn '[{id: "0123456789ab", at: (now | floor | todate), kind: "heavy:tests-run", task: "T7", name: null,
            bytes: 5368709120, pid: 4242}]' >"$STATE_DIR/admitted.json"
  assert_equal "$(reserved_items | grep -cE 'heavy|admissions' || true)" 0
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  assert_equal "$(jq -c 'map(.kind)' "$STATE_DIR/admitted.json")" '["heavy:tests-run","session:reviewer"]'
  age_admissions 660
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  assert_equal "$(jq -c 'map(.kind)' "$STATE_DIR/admitted.json")" '["heavy:tests-run","session:reviewer","session:reviewer"]'
  age_admissions 3600
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  assert_equal "$(jq -c 'map(.kind)' "$STATE_DIR/admitted.json")" '["session:reviewer","session:reviewer"]'
}

@test "a reading stored with a heavy object and no runs is read as holding none" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading ".heavy = {pid: 4242, memory: (5 * $GIB)} | del(.runs, .tasks[].sessions[].runs)"
  assert_equal "$(reserved_items)" '["sessions_use","session:builder","T7",1]
["stacks","stack:conventioner","T7",3]
["gates","gate",null,2.2]
["runs","room",null,1.5]'
  run_bin -0 team-capacity status
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
}

# run_waiter <id> <kind> <seconds> [<jq filter>]: a waiting entry of the run table, asked and made
# <seconds> ago, held as run_entry's, labelled "run <id>"; the filter applied to it.
run_waiter() {
  run_entry "$1" "$2" "$$" 0 ".state = \"waiting\" | .admitted = null | .label = \"run $1\"
    | .asked = (now - $3 | floor | todate) | .since = .asked | ${4:-.}"
}

# entry_states: [id, state, estimate GiB to one decimal] of each entry of the run table, by id.
entry_states() {
  cat "$STATE_DIR"/runs/*/entry.json | jq -sc --argjson gib "$GIB" \
    '[.[] | [.id, .state, (.estimate_bytes | if . == null then null else . / $gib * 10 | round / 10 end)]] | sort'
}

# ask <status> <id>: admit --entry <id>, its exit status <status>, stderr apart from stdout.
ask() {
  run_bin "-$1" --separate-stderr team-capacity admit --entry "$2"
}

# pass_change <jq filter>: the filter applied to the pass file.
pass_change() {
  local pass=${STATE_DIR:?}/runs/pass
  jq -c "$1" "$pass" >"$pass.new"
  mv "$pass.new" "$pass"
}

# A 32 GiB machine at full with 24 GiB available, its other programs at 8 GiB and nothing of the
# team's: 20 GiB free for runs. A test:big run is estimated at 11 GiB.
pass_machine() {
  team_reading 8
  level full
  cost test:big 10240 10240 10240 10240 10240
}

# pass_cpu <others>: pass_machine on 8 cores, <others> of them busy in other programs.
pass_cpu() {
  pass_machine
  jq -c --argjson others "$1" '.cpu = {cpus: 8, seconds: 300, stacks: 0, team: 0, others: $others}' \
    "$STATE_DIR/readings.jsonl" >"$STATE_DIR/readings.new"
  mv "$STATE_DIR/readings.new" "$STATE_DIR/readings.jsonl"
}

# pass_cores <others>: pass_cpu with no core kept back, so runs may hold twice what <others> leave,
# 14.4 cores at most.
pass_cores() {
  mkdir -p "$HOME/.config/agent-team"
  echo '{"reserve_cores": 0}' >"$HOME/.config/agent-team/capacity.json"
  pass_cpu "$1"
}

# cores_cost <kind> <cores>: 5 cost lines of <kind>, enough to learn that it uses <cores> cores.
cores_cost() {
  local seconds
  seconds=$(jq -n "$2 * 60")
  cpu_cost "$1" "$seconds:60" "$seconds:60" "$seconds:60" "$seconds:60" "$seconds:60"
}

@test "admit --entry: a waiter short of cores waits, and hears what it needs, what is free and what holds the rest" {
  pass_cores 2.9
  cores_cost test:shop:pytest 1.5
  local n
  for n in 1 2 3 4 5 6 7; do
    run_entry "11111111111$n" test:other "$$" 0 '.cores = 1.4'
  done
  run_waiter aaaaaaaaaaaa test:shop:pytest 10
  ask 75 aaaaaaaaaaaa
  assert_equal "$stderr" "no room for test:shop:pytest: it needs 1.5 cores, and 0.4 of 10.2 are free for runs now: 2 x 5.1 cores, 9.8 held by 7 live runs; room comes when a run ends"
  assert_equal "$(jq -r .state "$STATE_DIR/runs/aaaaaaaaaaaa/entry.json")" waiting
}

@test "admit --entry: a waiter larger than the whole limit runs alone, and waits behind a run that is live, admitted or held" {
  pass_cores 6
  cores_cost test:wide 12
  run_waiter aaaaaaaaaaaa test:wide 20
  ask 0 aaaaaaaaaaaa
  run_waiter bbbbbbbbbbbb test:wide 10
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" "no room for test:wide: it needs 12.0 cores, and 0.0 of 4.0 are free for runs now: 2 x 2.0 cores, 12.0 held by 1 live run; room comes when a run ends"
  # One admitted before it in the same walk.
  rm -r "${STATE_DIR:?}/runs"
  run_waiter cccccccccccc test:tests-run 20
  run_waiter dddddddddddd test:wide 10
  ask 75 dddddddddddd
  assert_equal "$(entry_states | jq -c 'map([.[0], .[1]])')" '[["cccccccccccc","admitted"],["dddddddddddd","waiting"]]'
  # One held before it, for its own asking.
  rm -r "${STATE_DIR:?}/runs"
  run_waiter eeeeeeeeeeee heavy:other 20
  run_waiter ffffffffffff test:wide 10
  ask 75 ffffffffffff
  assert_equal "$stderr" "no room for test:wide: it needs 12.0 cores, and 1.0 of 4.0 are free for runs now: 2 x 2.0 cores, 0.0 held by 0 live runs, 3.0 set aside for run eeeeeeeeeeee (heavy:other), which is next; room comes when a run ends"
}

@test "admit --entry: a pass counts each run it admits before it judges the next, and an admitted run holds those cores whatever its kind learns later" {
  pass_cores 3
  cores_cost test:pair 2
  run_entry 111111111111 test:other "$$" 0 '.cores = 5'
  run_waiter aaaaaaaaaaaa test:pair 30
  run_waiter bbbbbbbbbbbb test:pair 20
  run_waiter cccccccccccc test:pair 10
  ask 75 cccccccccccc
  assert_equal "$stderr" "no room for test:pair: it needs 2.0 cores, and 1.0 of 10.0 are free for runs now: 2 x 5.0 cores, 9.0 held by 3 live runs; room comes when a run ends"
  assert_equal "$(entry_states | jq -c 'map([.[0], .[1]])')" \
    '[["111111111111","admitted"],["aaaaaaaaaaaa","admitted"],["bbbbbbbbbbbb","admitted"],["cccccccccccc","waiting"]]'
  rm "$STATE_DIR/costs.jsonl" "$STATE_DIR/runs/pass"
  cores_cost test:pair 0.5
  run_waiter dddddddddddd test:tests-run 5 '.kind = "test:later"'
  cores_cost test:later 2
  ask 75 dddddddddddd
  assert_regex "$(jq -r '.reasons.dddddddddddd' "$STATE_DIR/runs/pass")" ' and 0\.5 of 10\.0 are free '
}

@test "admit --entry: smaller waiters pass one short of cores for 2 minutes, and none after until it has started" {
  pass_cores 3
  cores_cost test:four 4
  # Admitted without a pass, so it holds its kind's cores.
  cores_cost test:other 7
  run_entry 111111111111 test:other "$$" 0
  run_waiter aaaaaaaaaaaa test:four 60
  run_waiter bbbbbbbbbbbb test:tests-run 5
  ask 0 bbbbbbbbbbbb

  run_waiter cccccccccccc test:tests-run 4
  run_change aaaaaaaaaaaa '.asked = (now - 121 | floor | todate)'
  ask 75 cccccccccccc
  assert_equal "$stderr" "no room for test:tests-run yet: it waits behind run aaaaaaaaaaaa (test:four), which has waited 2 min for 4.0 cores"
  assert_regex "$(jq -r '.reasons.aaaaaaaaaaaa' "$STATE_DIR/runs/pass")" '^no room for test:four: it needs 4\.0 cores, and 2\.0 of 10\.0 are free '

  rm -r "${STATE_DIR:?}/runs/111111111111" "${STATE_DIR:?}/runs/pass"
  ask 0 cccccccccccc
  assert_equal "$(entry_states | jq -c 'map([.[0], .[1]])')" \
    '[["aaaaaaaaaaaa","admitted"],["bbbbbbbbbbbb","admitted"],["cccccccccccc","admitted"]]'
}

@test "admit --entry: a waiter short of both memory and cores hears of memory" {
  pass_cores 3
  run_entry 111111111111 test:other "$$" 0 '.cores = 10 | .estimate_bytes = 10 * 1073741824'
  run_waiter aaaaaaaaaaaa test:big 121
  run_waiter bbbbbbbbbbbb test:tests-run 5
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" '^no room for test:big: it needs 11\.0 GiB, and 10\.0 GiB is free .*; room comes when a run ends or memory frees$'
  assert_regex "$(jq -r '.reasons.bbbbbbbbbbbb' "$STATE_DIR/runs/pass")" ' which has waited 2 min for 11\.0 GiB$'
}

@test "admit --entry: a kind that has not learned its cores takes the lower of its own and its seed_kind's" {
  pass_cores 3
  cores_cost test:lean 0.5
  cores_cost test:fat 4
  cores_cost test:known 2
  run_waiter aaaaaaaaaaaa test:new 30 '.seed_kind = "test:lean"'
  run_waiter bbbbbbbbbbbb test:newer 20 '.seed_kind = "test:fat"'
  run_waiter cccccccccccc test:known 10 '.seed_kind = "test:lean"'
  ask 0 cccccccccccc
  assert_equal "$(cat "$STATE_DIR"/runs/*/entry.json | jq -sc 'map([.id, .cores]) | sort')" \
    '[["aaaaaaaaaaaa",0.5],["bbbbbbbbbbbb",1],["cccccccccccc",2]]'
}

@test "admit --entry: with the default settings a second run of 1 core runs beside a live one on a budget of 5" {
  # 8 cores, 2 busy in other programs and 1 kept back.
  pass_cpu 2
  run_entry 111111111111 test:tests-run "$$" 0
  run_waiter aaaaaaaaaaaa test:tests-run 0
  ask 0 aaaaaaaaaaaa
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c '.cores | [.budget, .held]' <<<"$output")" '[5,2]'
}

@test "admit --entry: one asking admits every waiter that fits, and nothing goes to admitted.json" {
  pass_machine
  run_waiter aaaaaaaaaaaa test:tests-run 20
  run_waiter bbbbbbbbbbbb test:tests-run 10
  ask 0 bbbbbbbbbbbb
  assert_equal "$output" "admitted test:tests-run: it needs 1.5 GiB, 18.5 GiB free for runs before it"
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","admitted",1.5],["bbbbbbbbbbbb","admitted",1.5]]'
  assert_equal "$(jq -c '[.level_none, .reasons]' "$STATE_DIR/runs/pass")" '[false,{}]'
  assert_equal "$(jq '[.admitted | fromdateiso8601] | length' "$STATE_DIR/runs/aaaaaaaaaaaa/entry.json")" 1
  [[ ! -e $STATE_DIR/admitted.json ]]
  # An entry admitted already is told so, by no new pass.
  rm "$STATE_DIR/runs/pass"
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" "admitted test:tests-run: it was admitted already"
  [[ ! -e $STATE_DIR/runs/pass ]]
}

@test "admit --entry: a waiter that does not fit is refused with the room's figures, and of two for the last room the older is admitted" {
  pass_machine
  # The older one's id sorts after the younger's.
  run_waiter bbbbbbbbbbbb test:big 20
  run_waiter aaaaaaaaaaaa test:big 10
  local says="no room for test:big: it needs 11.0 GiB, and 9.0 GiB is free for runs now: 24.0 GiB available, 4 GiB kept free, 0.0 GiB promised to stacks, the gate and new sessions, 11.0 GiB held for 1 live run(s); room comes when a run ends or memory frees"
  ask 75 aaaaaaaaaaaa
  assert_equal "$output" ''
  assert_equal "$stderr" "$says"
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","waiting",null],["bbbbbbbbbbbb","admitted",11]]'
  assert_equal "$(jq -r '.reasons.aaaaaaaaaaaa' "$STATE_DIR/runs/pass")" "$says"
}

@test "admit --entry: an id that is no 12 hex digits is a usage error, and one the table holds no live entry of cannot be judged" {
  pass_machine
  run_bin -2 team-capacity admit --entry nope
  run_bin -2 team-capacity admit --entry
  run_bin -2 team-capacity admit --entry aaaaaaaaaaaa --kind gate
  ask 1 aaaaaaaaaaaa
  assert_equal "$stderr" "team-capacity: the run table holds no live entry aaaaaaaaaaaa"
  run_waiter aaaaaaaaaaaa test:tests-run 5
  exec {RUN_FD}>&-
  ask 1 aaaaaaaaaaaa
  assert_equal "$stderr" "team-capacity: the run table holds no live entry aaaaaaaaaaaa"
}

@test "admit --entry: a small asker passes a waiter short of 2 minutes and is refused behind one past them that fits the idle room" {
  pass_machine
  # A live run holding 10 GiB leaves 10 GiB free now and 20 GiB idle.
  run_entry 111111111111 test:other "$$" 0
  run_change 111111111111 '.estimate_bytes = 10 * $gib'
  run_waiter aaaaaaaaaaaa test:big 60
  # A heavy entry made an hour back and asked 10 seconds back stops nobody.
  cost heavy:tests-run 10240 10240 10240 10240 10240
  run_waiter cccccccccccc heavy:tests-run 10 '.since = (now - 3600 | floor | todate)'
  run_waiter bbbbbbbbbbbb test:tests-run 5
  ask 0 bbbbbbbbbbbb

  run_waiter dddddddddddd test:tests-run 4
  run_change aaaaaaaaaaaa '.asked = (now - 121 | floor | todate)'
  ask 75 dddddddddddd
  assert_equal "$stderr" "no room for test:tests-run yet: it waits behind run aaaaaaaaaaaa (test:big), which has waited 2 min for 11.0 GiB"
  # The waiter itself hears what it is short of.
  assert_regex "$(jq -r '.reasons.aaaaaaaaaaaa' "$STATE_DIR/runs/pass")" '^no room for test:big: it needs 11.0 GiB, and '
  assert_regex "$(jq -r '.reasons.cccccccccccc' "$STATE_DIR/runs/pass")" '^no room for heavy:tests-run yet: it waits behind '
}

@test "admit --entry: a waiter that fits not even the idle room is passed, however long it has waited" {
  pass_machine
  cost test:huge 30000 30000 30000 30000 30000
  run_waiter aaaaaaaaaaaa test:huge 600
  run_waiter bbbbbbbbbbbb test:tests-run 5
  ask 0 bbbbbbbbbbbb
}

@test "admit --entry: the idle room counts what the live runs use, which their end gives back" {
  team_reading 18
  level full
  cost test:big 10240 10240 10240 10240 10240
  printf 'MemTotal: 33554432 kB\nMemFree: 1 kB\nMemAvailable: 14680064 kB\n' >"$TEAM_MEMINFO"
  run_entry 111111111111 test:other "$$" 10240
  run_change 111111111111 '.estimate_bytes = 10 * $gib'
  # 10 GiB free now, and 20 once the live run has ended.
  run_waiter aaaaaaaaaaaa test:big 121
  run_waiter bbbbbbbbbbbb test:tests-run 5
  ask 75 bbbbbbbbbbbb
  assert_regex "$stderr" '^no room for test:tests-run yet: it waits behind run aaaaaaaaaaaa '
}

@test "the pass: a waiter is passed by nobody from 120 seconds of waiting for memory on" {
  local waited
  for waited in 119 120; do
    run -0 jq -rn -L "$REPO_ROOT/bin/lib" --argjson waited "$waited" --argjson gib "$GIB" '
      include "capacity"; include "stack";
      1000000 as $now
      | def entry($id; $kind; $state; $asked):
          {id: $id, kind: $kind, seed_kind: null, exclusive: false, label: $id, state: $state, asked: ($asked | todate), use: 0};
        capacity_pass({now: $now, id: "b", avail: (24 * $gib), costs: [{kind: "test:big", estimate_bytes: (11 * $gib), samples: 5}],
          runs: [entry("live"; "test:other"; "admitted"; $now), entry("a"; "test:big"; "waiting"; $now - $waited),
                 entry("b"; "test:tests-run"; "waiting"; $now)],
          status: {room: {level: "full", mode: "manual", share: 0.9, budget_bytes: (0.9 * 32 * $gib)}, settings: {reserve_gib: 4, test_gib: 1.5, test_cores: 1},
                   reading: {memory: {total: (32 * $gib), team: 0}}, cores: {limit: 10, base: 5, overbook: 2},
                   reserved: {items: [{part: "runs", kind: "test:other", bytes: (10 * $gib), use_bytes: 0}]}}}).result'
    assert_equal "$waited $output" "$waited $([[ $waited == 119 ]] && echo admitted || echo wait)"
  done
}

@test "admit --entry: a dead admitted entry is removed by the pass, and the waiter that needed its room is admitted by it" {
  pass_machine
  run_entry 111111111111 test:other "$$" 0
  run_change 111111111111 '.estimate_bytes = 15 * $gib'
  exec {RUN_FD}>&-
  run_waiter aaaaaaaaaaaa test:big 5
  ask 0 aaaaaaaaaaaa
  [[ ! -e $STATE_DIR/runs/111111111111 ]]
}

@test "admit --entry: an exclusive waiter that is not the asker is held, not admitted, and admitted when it asks" {
  pass_machine
  cost heavy:tests-run 10240 10240 10240 10240 10240
  run_waiter aaaaaaaaaaaa heavy:tests-run 20
  run_waiter bbbbbbbbbbbb test:big 10
  run_waiter cccccccccccc heavy:other 5
  ask 75 bbbbbbbbbbbb
  assert_regex "$stderr" '^no room for test:big: it needs 11.0 GiB, and 9.0 GiB is free for runs now: .* 0.0 GiB held for 0 live run\(s\), 11.0 GiB set aside for run aaaaaaaaaaaa \(heavy:tests-run\), which is next;'
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","waiting",null],["bbbbbbbbbbbb","waiting",null],["cccccccccccc","waiting",null]]'
  assert_equal "$(jq -r '.reasons.cccccccccccc' "$STATE_DIR/runs/pass")" "no room for heavy:other yet: heavy runs go one at a time, and run aaaaaaaaaaaa is running or next"
  # An exclusive asker runs a pass of its own, whatever the last one said of it.
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" "admitted heavy:tests-run: it needs 11.0 GiB, 20.0 GiB free for runs before it"
}

@test "admit --entry: beside an admitted exclusive entry an exclusive waiter takes no room, and hears that heavy runs go one at a time" {
  pass_machine
  cost heavy:tests-run 10240 10240 10240 10240 10240
  run_entry 111111111111 heavy:other "$$" 0 '.label = "the live run"'
  run_waiter aaaaaaaaaaaa heavy:tests-run 20
  run_waiter bbbbbbbbbbbb test:big 10
  ask 75 aaaaaaaaaaaa
  assert_equal "$stderr" "no room for heavy:tests-run yet: heavy runs go one at a time, and the live run is running or next"
  assert_equal "$(entry_states)" '[["111111111111","admitted",null],["aaaaaaaaaaaa","waiting",null],["bbbbbbbbbbbb","admitted",11]]'
}

@test "admit --entry: a queued entry takes no room" {
  pass_machine
  run_waiter aaaaaaaaaaaa test:big 20 '.state = "queued"'
  run_waiter bbbbbbbbbbbb test:big 10
  ask 0 bbbbbbbbbbbb
  assert_equal "$output" "admitted test:big: it needs 11.0 GiB, 20.0 GiB free for runs before it"
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","queued",null],["bbbbbbbbbbbb","admitted",11]]'
}

@test "admit --entry: an exclusive asker with no asking yet is last in the walk, and admitted when it fits" {
  pass_machine
  run_waiter aaaaaaaaaaaa heavy:tests-run 0 '.asked = null'
  run_waiter bbbbbbbbbbbb test:big 10
  run_waiter cccccccccccc test:big 5 '.label = "younger"'
  # Behind both test waiters, of which the first takes 11 of the 20 GiB.
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" "admitted heavy:tests-run: it needs 5.0 GiB, 9.0 GiB free for runs before it"
}

@test "admit --entry: an exclusive asker with no asking yet is not admitted behind a waiter of 2 minutes that fits the idle room" {
  pass_machine
  run_entry 111111111111 test:other "$$" 0
  run_change 111111111111 '.estimate_bytes = 10 * $gib'
  run_waiter aaaaaaaaaaaa heavy:tests-run 0 '.asked = null'
  run_waiter bbbbbbbbbbbb test:big 121
  ask 75 aaaaaaaaaaaa
  assert_equal "$stderr" "no room for heavy:tests-run yet: it waits behind run bbbbbbbbbbbb (test:big), which has waited 2 min for 11.0 GiB"
}

@test "admit --entry: a live test run holds the larger of its estimate and its peak for 10 minutes and its peak after, a heavy run the larger all along" {
  pass_machine
  run_entry 111111111111 test:other "$$" 0
  run_change 111111111111 '.estimate_bytes = 11 * $gib'
  run_uses 111111111111 1 3
  run_waiter aaaaaaaaaaaa test:big 5
  # 11 GiB held less the 1 GiB used leaves 10.
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" 'and 10.0 GiB is free for runs now: .* 10.0 GiB held for 1 live run'
  run_change 111111111111 '.admitted = (now - 700 | floor | todate) | .exclusive = true'
  run_waiter bbbbbbbbbbbb test:big 5
  ask 75 bbbbbbbbbbbb
  assert_regex "$stderr" ' 10.0 GiB held for 1 live run'
  # Not exclusive, it holds its 3 GiB of peak: 2 to grow by.
  run_change 111111111111 '.exclusive = false'
  rm "$STATE_DIR/runs/pass"
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" "admitted test:big: it needs 11.0 GiB, 18.0 GiB free for runs before it"
}

@test "admit --entry: a use file missing or malformed reads as no use" {
  pass_machine
  run_entry 111111111111 test:other "$$" 0
  run_change 111111111111 '.estimate_bytes = 11 * $gib'
  rm "$STATE_DIR/runs/111111111111/use"
  run_entry 222222222222 test:other "$$" 0
  run_change 222222222222 '.estimate_bytes = 2 * $gib'
  echo junk >"$STATE_DIR/runs/222222222222/use"
  run_waiter aaaaaaaaaaaa test:big 5
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" 'and 7.0 GiB is free for runs now: .* 13.0 GiB held for 2 live run'
}

@test "admit --entry: a stack's reservation above its use and an admission not yet seen take room from runs" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  level full
  cost test:huge 30000 30000 30000 30000 30000
  busy_reading '.tasks[0].sessions = [] | .gate.running = false | (.tasks[0].stacks[0], .stacks[0]).memory = (0.6 * $gib | round)
    | .stacks[0].limits = (2.8 * $gib | round)'
  run_waiter aaaaaaaaaaaa test:huge 5
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" 'and 17.8 GiB is free for runs now: 24.0 GiB available, 4 GiB kept free, 2.2 GiB promised'
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 3}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-capacity admit --kind session:builder --task T9
  rm "$STATE_DIR/runs/pass"
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" 'and 14.8 GiB is free for runs now: .* 5.2 GiB promised'
}

@test "admit --entry: with memory_gib that budget bounds a run, whatever other programs use, and it waits when the memory is not there now" {
  mkdir -p "$HOME/.config/agent-team"
  local file=$HOME/.config/agent-team/capacity.json
  echo '{"base_cores": 7.2, "memory_gib": 16, "reserve_gib": 20}' >"$file"
  # reserve_gib is not read: nothing is kept free beyond memory_gib. The coordinator's side holds 2
  # of its 16 GiB.
  # By the reading other programs use 28 of the 32 GiB; 24 GiB are available as the run asks.
  team_reading 28
  level full
  cost test:big 10240 10240 10240 10240 10240
  run_waiter aaaaaaaaaaaa test:big 5
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" "admitted test:big: it needs 11.0 GiB, 14.0 GiB free for runs before it"

  # With that run gone, another asks with 8 GiB available, then with a budget under its estimate.
  rm -r "${STATE_DIR:?}"/runs/aaaaaaaaaaaa "${STATE_DIR:?}/runs/pass"
  run_waiter bbbbbbbbbbbb test:big 5
  printf 'MemTotal: 33554432 kB\nMemFree: 1 kB\nMemAvailable: 8388608 kB\n' >"$TEAM_MEMINFO"
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" "no room for test:big: it needs 11.0 GiB, and 6.0 GiB is free for runs now: 8.0 GiB available, 2.0 GiB promised to stacks, the gate, new sessions and the coordinator's side, 0.0 GiB held for 0 live run(s); room comes when a run ends or memory frees"

  printf 'MemTotal: 33554432 kB\nMemFree: 1 kB\nMemAvailable: 25165824 kB\n' >"$TEAM_MEMINFO"
  echo '{"base_cores": 7.2, "memory_gib": 10}' >"$file"
  rm "$STATE_DIR/runs/pass"
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" "no room for test:big: it needs 11.0 GiB, and 8.0 GiB is free for runs now, bound by the team's memory budget: 8.0 GiB of full left; room comes when a run ends or memory frees"
}

@test "admit --entry: the level's share bounds a run while memory is free" {
  team_reading 8
  level minor
  cost test:big 10240 10240 10240 10240 10240
  run_waiter aaaaaaaaaaaa test:big 5
  ask 75 aaaaaaaaaaaa
  assert_equal "$stderr" "no room for test:big: it needs 11.0 GiB, and 9.6 GiB is free for runs now, bound by the level's share: 9.6 GiB of minor (30%) left; room comes when a run ends or memory frees"

  # What the team uses comes off the share, less what of it is a run's.
  team_reading 8 'T7 builder abc 2'
  rm "$STATE_DIR/runs/pass"
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" " 7.6 GiB of minor \(30%\) left;"
  tail -n 1 "$STATE_DIR/readings.jsonl" | jq -c --argjson gib "$GIB" '.runs = [{memory: $gib}]' >"$STATE_DIR/readings.new"
  cat "$STATE_DIR/readings.new" >>"$STATE_DIR/readings.jsonl"
  rm "$STATE_DIR/runs/pass"
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" " 8.6 GiB of minor \(30%\) left;"
}

@test "admit --entry: level none admits nobody and exits 69, from a fresh pass too" {
  team_reading 8
  level none
  run_waiter aaaaaaaaaaaa test:tests-run 10
  run_waiter bbbbbbbbbbbb test:other 5
  ask 69 aaaaaaaaaaaa
  assert_equal "$stderr" "no room for test:tests-run: the team is at level none: nothing starts; room comes when Daniel raises the level"
  assert_equal "$(jq -c '[.level_none, (.reasons | keys)]' "$STATE_DIR/runs/pass")" '[true,["aaaaaaaaaaaa","bbbbbbbbbbbb"]]'
  pass_change '.at = (now | floor | todate)'
  local at
  at=$(jq -r .at "$STATE_DIR/runs/pass")
  ask 69 bbbbbbbbbbbb
  assert_equal "$stderr" "no room for test:other: the team is at level none: nothing starts; room comes when Daniel raises the level"
  assert_equal "$(jq -r .at "$STATE_DIR/runs/pass")" "$at"
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","waiting",null],["bbbbbbbbbbbb","waiting",null]]'
}

@test "admit --entry: with no reading of the machine's load, no share to admit by, exit 1" {
  level full
  mkdir -p "$STATE_DIR/readings.jsonl"
  run_waiter aaaaaaaaaaaa test:tests-run 5
  ask 1 aaaaaaaaaaaa
  assert_equal "${stderr_lines[-1]}" "team-capacity: no reading of the machine's load, so no share to admit test:tests-run by: team-capacity sample says why it takes none"
}

@test "admit --entry: a pass under 5 seconds old answers a run it names, and any other run gets a pass of its own" {
  pass_machine
  cost test:huge 30000 30000 30000 30000 30000
  run_waiter aaaaaaaaaaaa test:huge 5
  ask 75 aaaaaaaaaaaa
  local says=$stderr at
  pass_change '.at = (now | floor | todate)'
  at=$(jq -r .at "$STATE_DIR/runs/pass")
  ask 75 aaaaaaaaaaaa
  assert_equal "$stderr" "$says"
  assert_equal "$(jq -r .at "$STATE_DIR/runs/pass")" "$at"
  # An entry made after that pass, in the same second too.
  run_waiter bbbbbbbbbbbb test:tests-run 0
  ask 0 bbbbbbbbbbbb
  # An older pass answers nothing.
  pass_change '.at = (now - 10 | floor | todate) | .reasons.aaaaaaaaaaaa = "said before"'
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" '^no room for test:huge: '
}

@test "admit --entry: takes a reading first when the newest is over 10 minutes old" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  level full
  busy_reading '.at = (now - 700 | floor | todate)'
  run_waiter aaaaaaaaaaaa test:tests-run 5
  ask 0 aaaaaaaaaaaa
  assert_equal "$stderr" ''
  assert_equal "$(wc -l <"$STATE_DIR/readings.jsonl")" 2
}

@test "admit --entry: a kind short of 5 samples is estimated at its seed_kind's learned figure where lower, and at its own from 5 on" {
  team_reading 8
  level full
  # 4 GiB free for runs, too little for the 5 GiB seed of a heavy run.
  printf 'MemTotal: 33554432 kB\nMemFree: 1 kB\nMemAvailable: 8388608 kB\n' >"$TEAM_MEMINFO"
  cost heavy:tests-run 1862 1862 1862 1862 1862
  run_waiter aaaaaaaaaaaa heavy:tests-run-shellcheck 5 '.seed_kind = "heavy:tests-run"'
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" "admitted heavy:tests-run-shellcheck: it needs 2.0 GiB, 4.0 GiB free for runs before it"
  exec {RUN_FD}>&-
  cost heavy:tests-run-shellcheck 2793 2793 2793 2793 2793
  run_waiter bbbbbbbbbbbb heavy:tests-run-shellcheck 5 '.seed_kind = "heavy:tests-run"'
  ask 0 bbbbbbbbbbbb
  assert_equal "$output" "admitted heavy:tests-run-shellcheck: it needs 3.0 GiB, 4.0 GiB free for runs before it"
}

# pass_small <GiB>: a 32 GiB machine at full with <GiB> GiB free for runs while none is live.
pass_small() {
  team_reading 8
  level full
  awk -v gib="$1" 'BEGIN { printf "MemTotal: 33554432 kB\nMemFree: 1 kB\nMemAvailable: %d kB\n", (4 + gib) * 1048576 }' \
    >"$TEAM_MEMINFO"
}

@test "admit --entry: a heavy run short of 5 samples whose estimate is over the idle room is estimated at the idle room, and starts alone" {
  pass_small 1.9
  run_waiter aaaaaaaaaaaa heavy:tests-run-shellcheck 5
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" \
    "admitted heavy:tests-run-shellcheck: its size is not known yet, so it starts alone, held at the 1.9 GiB free for runs"
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","admitted",1.9]]'
  # While it runs and no memory frees, nothing is admitted beside it.
  cost test:small 100 100 100 100 100
  run_waiter bbbbbbbbbbbb test:small 5
  ask 75 bbbbbbbbbbbb
  assert_regex "$stderr" '^no room for test:small: it needs 0\.1 GiB, and 0\.0 GiB is free for runs now: '
}

@test "admit --entry: a heavy run of a size not known waits for the run that is live, is passed by nobody from 120 seconds, and starts when it ends" {
  pass_small 1.9
  cost test:small 100 100 100 100 100
  run_entry cccccccccccc test:first "$$" 0 '.estimate_bytes = 536870912'
  local live=$RUN_FD
  run_waiter aaaaaaaaaaaa heavy:tests-run-shellcheck 130
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" '^no room for heavy:tests-run-shellcheck: its size is not known yet, so it starts alone, held at the 1\.9 GiB free for runs with none live, and 1\.4 GiB is free for runs now: '
  # test:small fits the 1.4 GiB, and is held behind it all the same.
  run_waiter bbbbbbbbbbbb test:small 5
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" \
    "no room for test:small yet: it waits behind run aaaaaaaaaaaa (heavy:tests-run-shellcheck), which has waited 2 min for 1.9 GiB"
  exec {live}>&-
  ask 0 aaaaaaaaaaaa
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","admitted",1.9],["bbbbbbbbbbbb","waiting",null]]'
}

@test "admit --entry: a heavy run of a size not known waits for test_gib of idle room, and one of 5 samples over the idle room waits as before" {
  pass_small 1.4
  run_waiter aaaaaaaaaaaa heavy:tests-run-shellcheck 5
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" '^no room for heavy:tests-run-shellcheck: its size is not known yet, so it starts alone once at least 1\.5 GiB \(test_gib\) is free for runs with none live, and 1\.4 GiB is free for runs now: '
  # An estimate under test_gib fits once its own figure is free, so its line names that figure.
  pass_small 0.8
  cost heavy:tests-run 931 931 931 931 931
  run_waiter bbbbbbbbbbbb heavy:tests-run-shellcheck 5 '.seed_kind = "heavy:tests-run"'
  ask 75 bbbbbbbbbbbb
  assert_regex "$stderr" '^no room for heavy:tests-run-shellcheck: it needs 1\.0 GiB, and 0\.8 GiB is free for runs now: '
  pass_small 1.9
  cost heavy:tests-run-shellcheck 3000 3000 3000 3000 3000
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" '^no room for heavy:tests-run-shellcheck: it needs 3\.2 GiB, and 1\.9 GiB is free for runs now: '
}

@test "admit --entry: a heavy run of a size not known, estimated from its seed_kind or from older lines, is held at the idle room too" {
  pass_small 1.9
  cost heavy:tests-run 2793 2793 2793 2793 2793
  run_waiter aaaaaaaaaaaa heavy:tests-run-shellcheck 5 '.seed_kind = "heavy:tests-run"'
  ask 0 aaaaaaaaaaaa
  assert_equal "$output" \
    "admitted heavy:tests-run-shellcheck: its size is not known yet, so it starts alone, held at the 1.9 GiB free for runs"
  exec {RUN_FD}>&-
  old_cost heavy:other 2793 2793 2793 2793 2793
  run_waiter bbbbbbbbbbbb heavy:other 5
  ask 0 bbbbbbbbbbbb
  assert_equal "$output" \
    "admitted heavy:other: its size is not known yet, so it starts alone, held at the 1.9 GiB free for runs"
}

@test "admit --entry: another run's pass sets the idle room aside for a heavy run of a size not known" {
  pass_small 1.9
  cost test:small 100 100 100 100 100
  run_waiter aaaaaaaaaaaa heavy:tests-run-shellcheck 5
  run_waiter bbbbbbbbbbbb test:small 5
  ask 75 bbbbbbbbbbbb
  assert_regex "$stderr" '^no room for test:small: it needs 0\.1 GiB, and 0\.0 GiB is free for runs now: .* 1\.9 GiB set aside for run aaaaaaaaaaaa \(heavy:tests-run-shellcheck\), which is next'
  assert_equal "$(jq -r .reasons.aaaaaaaaaaaa "$STATE_DIR/runs/pass")" \
    "heavy:tests-run-shellcheck fits, and is admitted at its own asking"
}

@test "the room kept for runs is at least the largest estimate of the last 20 test cost lines' kinds, never a heavy kind's" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  level full
  # A session at its estimate leaves nothing over, so the room is the largest test run's alone.
  team_reading 8 "T7 builder a1b2c3d4 0.5"
  kept_mib() {
    guard_sandbox
    "$REPO_ROOT/bin/team-capacity" status --json | jq '.reserved.items[] | select(.kind == "room") | .bytes / 1048576'
  }
  assert_equal "$(kept_mib)" 1536
  # Five samples of 3000 MiB hold a test kind at 3300; a heavy kind's larger estimate never counts,
  # nor do its lines push the test lines out of the last 20.
  cost test:tests-run 3000 3000 3000 3000 3000
  local i
  for i in {1..20}; do cost heavy:tests-run 8000; done
  assert_equal "$(kept_mib)" 3300
  # A kind with no line among the last 20 test lines no longer sets the room.
  for i in {1..20}; do cost test:node 2000; done
  assert_equal "$(kept_mib)" 2200
}

@test "with memory_gib the room kept for runs is never under the largest heavy run's estimate, and a live heavy run's hold counts into it once" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  level full
  team_reading 8 "T7 builder a1b2c3d4 0.5"
  kept_mib() {
    guard_sandbox
    "$REPO_ROOT/bin/team-capacity" status --json | jq '[.reserved.items[] | select(.kind == "room") | .bytes / 1048576] | add // 0'
  }
  figure() { printf '{"memory_gib": %s}\n' "$1" >"$HOME/.config/agent-team/capacity.json"; }
  # With no heavy cost line the largest heavy run is heavy_gib's 5 GiB, over a test run's 1.5. The
  # coordinator's side holds 2 GiB of each budget beside it.
  figure 7.9
  assert_equal "$(kept_mib)" 5120
  run_bin -75 team-capacity admit --dry-run --kind session:builder --task T8
  assert_regex "$output" 'no room for session:builder at full \(90%\): 7\.5 GiB of 7\.9 GiB reserved, a builder needs 0\.5 GiB'
  figure 8
  run_bin -0 team-capacity admit --dry-run --kind session:builder --task T8
  # A live heavy run that holds that much is the room: nothing more is kept beside it, so the same
  # session fits the same budget, where the room on top of the run would refuse it.
  run_waiter bbbbbbbbbbbb heavy:tests-run 5
  ask 0 bbbbbbbbbbbb
  assert_equal "$(kept_mib)" 0
  run_bin -0 team-capacity admit --dry-run --kind session:builder --task T8
  rm -r "${STATE_DIR:?}/runs/bbbbbbbbbbbb"
  # A learned heavy kind's estimate counts, from the kinds of the last 20 heavy cost lines.
  cost heavy:tests-run 8000 8000 8000 8000 8000
  assert_equal "$(kept_mib)" 8800
  local i
  for i in {1..20}; do cost heavy:docker-build 2000; done
  assert_equal "$(kept_mib)" 2200
  # Without the figure a heavy kind never counts.
  echo '{}' >"$HOME/.config/agent-team/capacity.json"
  assert_equal "$(kept_mib)" 1536
}

@test "plan: with the laptop's memory_gib and nothing learned, one live session is within budget, though admission keeps a second one out for the heavy run's room" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"memory_gib": 7}' >"$HOME/.config/agent-team/capacity.json"
  level full
  plan_task T7 10:00 builder:a1b2c3d4
  live a1b2c3d4 T7-builder busy
  team_reading 8 "T7 builder a1b2c3d4 0.3"
  age_by 300
  team_reading 8 "T7 builder a1b2c3d4 0.3"
  # 0.3 GiB of use, the coordinator's 2 and the 5 kept for a heavy run are over the 7, and no stow
  # is taken for that room.
  assert_equal "$(plan_verdict)" '[false,false,7,7.3]'
  assert_equal "$(plan_steps)" ''
  run_bin -0 team-capacity plan
  assert_equal "$output" "Within budget at full (90%): 7.3 GiB reserved of 7.0 GiB, counting room kept for a heavy run, which nothing stows for: nothing to stop or stow."
  run_bin -75 team-capacity admit --dry-run --kind session:builder --task T8
  assert_contains "$output" '7.3 GiB of 7.0 GiB reserved, a builder needs 0.5 GiB'
  # A use that leaves no room for one test run is over, and its stow frees what that judgement
  # counts.
  team_reading 8 "T7 builder a1b2c3d4 6"
  age_by 300
  team_reading 8 "T7 builder a1b2c3d4 6"
  assert_equal "$(plan_verdict)" '[true,true,7,13]'
  assert_equal "$(plan_steps)" '["stow","T7",7.5]'
}

@test "the pass keeps the team within its budget: three test runs admitted take the room kept for runs, and plan stows nobody" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 1.8}' >"$HOME/.config/agent-team/capacity.json"
  # A budget of 6 GiB: 0.1 GiB of a builder's use and 1.7 GiB of room for runs leave 4.2.
  level full
  team_reading 22 "T7 builder a1b2c3d4 0.1"
  printf 'MemTotal: 33554432 kB\nMemFree: 1 kB\nMemAvailable: 10485760 kB\n' >"$TEAM_MEMINFO"
  local full='{"bytes":1.8,"sessions_use":0.1,"runs":1.7,"admissions":0,"stacks":0,"gates":0}'
  assert_equal "$(reserved_split)" "$full"
  local id held=()
  for id in aaaaaaaaaaaa bbbbbbbbbbbb cccccccccccc; do
    run_waiter "$id" test:tests-run 5
    held+=("$RUN_FD")
  done
  ask 0 aaaaaaaaaaaa
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","admitted",1.5],["bbbbbbbbbbbb","admitted",1.5],["cccccccccccc","admitted",1.5]]'
  assert_equal "$(reserved_split)" '{"bytes":4.6,"sessions_use":0.1,"runs":4.5,"admissions":0,"stacks":0,"gates":0}'
  run_bin -0 team-capacity plan
  assert_equal "$output" "Within budget at full (90%): 4.6 GiB reserved of 6.0 GiB: nothing to stop or stow."
  # A session's admission counts the same figure, not the 6.3 GiB the room kept beside them would.
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --task T8
  assert_contains "$stderr" '4.6 GiB of 6.0 GiB reserved'
  for id in "${held[@]}"; do
    exec {id}>&-
  done
  assert_equal "$(reserved_split)" "$full"
}

@test "two admits racing for the last room admit one, and the others exit 75" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  capacity_room "$GIB"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 0.6}' >"$HOME/.config/agent-team/capacity.json"
  local dir=$BATS_TEST_TMPDIR i
  local -a pids=()
  for i in 1 2 3; do
    "$REPO_ROOT/bin/team-capacity" admit --kind session:builder --task "T$i" >"$dir/$i.out" 2>"$dir/$i.err" &
    pids+=($!)
  done
  local statuses=() status
  for i in "${pids[@]}"; do
    status=0
    wait "$i" || status=$?
    statuses+=("$status")
  done
  assert_equal "$(printf '%s\n' "${statuses[@]}" | sort -n | paste -sd ' ')" "0 75 75"
  assert_equal "$(jq length "$STATE_DIR/admitted.json")" 1
  assert_contains "$(cat "$dir"/*.err)" "no room for session:builder at full (90%): 0.6 GiB of 1.0 GiB reserved, a builder needs 0.6 GiB"
}

# The admission ids admitted.json keeps, one per line, in its order.
admission_ids() {
  jq -r '.[].id' "$STATE_DIR/admitted.json"
}

# The items of status --json, one compact [part, kind, task, name, admission] per item, admission
# "-" on an item with no such key.
admission_items() {
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" status --json |
    jq -c '.reserved.items[] | [.part, .kind, .task, .name, (if has("admission") then .admission else "-" end)]'
}

@test "admit prints its admission's id alone on its first line and keeps it in the entry; a refusal and a failure print none" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  level full
  run_bin -0 --separate-stderr team-capacity admit --kind session:reviewer --task T9
  local id=${lines[0]}
  [[ $id =~ ^[0-9a-f]{12}$ ]]
  assert_equal "${#lines[@]}" 2
  assert_equal "${lines[1]}" "admitted session:reviewer at full (90%): a reviewer needs 0.5 GiB, 7.7 GiB of 20.0 GiB reserved before it"
  assert_equal "$stderr" ""
  assert_equal "$(admission_ids)" "$id"
  assert_equal "$(jq -c 'map(keys)' "$STATE_DIR/admitted.json")" '[["at","bytes","id","kind","name","task"]]'
  # The next admission's rewrite of admitted.json keeps the earlier id, and mints another.
  run_bin -0 team-capacity admit --kind stack:other --task T9 --name other-9 --seed-bytes 1024
  local second=${lines[0]}
  [[ $second =~ ^[0-9a-f]{12}$ && $second != "$id" ]]
  assert_equal "$(admission_ids)" "$id
$second"
  # A refusal prints no id, and writes none.
  run_bin -75 --separate-stderr team-capacity admit --kind stack:other --task T9 --seed-bytes $((64 * GIB))
  assert_equal "$output" ""
  assert_equal "$(admission_ids)" "$id
$second"
  # A failure prints none either.
  rm "$STATE_DIR/readings.jsonl"
  printf 'MemTotal:       33554432 kB\n' >"$TEAM_MEMINFO"
  run_bin -1 --separate-stderr team-capacity admit --kind session:planner --task T7
  assert_equal "$output" ""
  assert_equal "$(jq length "$STATE_DIR/admitted.json")" 2
}

@test "admit --dry-run judges as admit does but keeps nothing: room prints one line, no room is 75 with admit's text, no budget is 1" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  level full
  run_bin -0 --separate-stderr team-capacity admit --kind session:builder --dry-run
  assert_equal "$output" "room for session:builder at full (90%): a builder needs 0.5 GiB, 7.7 GiB of 20.0 GiB reserved"
  assert_equal "$stderr" ""
  [[ ! -e $STATE_DIR/admitted.json ]]
  # Beside a kept admission it leaves admitted.json as it was, and counts that admission.
  run_bin -0 team-capacity admit --kind stack:other --task T9 --name other-9 --seed-bytes $((4 * GIB))
  local before
  before=$(cat "$STATE_DIR/admitted.json")
  run_bin -0 --separate-stderr team-capacity admit --kind session:reviewer --task T9 --dry-run
  assert_equal "$output" "room for session:reviewer at full (90%): a reviewer needs 0.5 GiB, 11.7 GiB of 20.0 GiB reserved"
  assert_equal "$(cat "$STATE_DIR/admitted.json")" "$before"
  # No room: the refusal a real admit gives, on stderr, nothing on stdout, nothing kept.
  run_bin -75 --separate-stderr team-capacity admit --kind stack:other --task T9 --seed-bytes $((64 * GIB))
  local refusal=$stderr
  run_bin -75 --separate-stderr team-capacity admit --kind stack:other --task T9 --seed-bytes $((64 * GIB)) --dry-run
  assert_equal "$output" ""
  assert_equal "$stderr" "$refusal"
  assert_contains "$stderr" "no room for stack:other at full (90%): 11.7 GiB of 20.0 GiB reserved"
  level none
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --dry-run
  assert_equal "$stderr" "no room for session:builder: the team is at level none: nothing starts; room comes when Daniel raises the level"
  assert_equal "$(cat "$STATE_DIR/admitted.json")" "$before"
  # Above none with no reading to size the budget by, it fails as admit does.
  level full
  rm "$STATE_DIR/readings.jsonl"
  printf 'MemTotal:       33554432 kB\n' >"$TEAM_MEMINFO"
  run_bin -1 --separate-stderr team-capacity admit --kind session:builder --dry-run
  assert_equal "$output" ""
  assert_contains "$stderr" "team-capacity: no reading of the machine's load, so no budget to admit session:builder by"
  assert_equal "$(cat "$STATE_DIR/admitted.json")" "$before"
}

@test "admit refuses a session when the scopes' RAM plus swap plus its estimate passes the budget, where their RAM alone would have admitted it" {
  sample_machine
  level minor
  local scope
  scope=$(user_cgroup agent-team-T7-a1b2c3d4.scope agent-team-T7.slice)
  proc 100 99 512 60 "$T7_WT" "$scope"
  sessions "a1b2c3d4 T7-builder 100"
  cgroup_memory agent-team-T7.slice 2048 0
  cgroup_memory agent-team-T7-a1b2c3d4.scope 2048 0 0 agent-team-T7.slice
  run_bin -0 team-capacity sample
  run_bin -0 team-capacity status --json
  local room swap_mib
  room=$(jq .room.bytes <<<"$output")
  # By RAM alone a builder, which needs its 0.5 GiB seed, fits the room that is left.
  run_bin -0 --separate-stderr team-capacity admit --kind session:builder --task T9 --dry-run
  assert_contains "$output" "room for session:builder at minor (30%): a builder needs 0.5 GiB, "

  # The same scopes with all but a quarter GiB of that room swapped out: the use grows by the swap,
  # the room shrinks by it, and the builder no longer fits.
  swap_mib=$(((room - MIB * 256) / MIB))
  age_by 300
  cgroup_swap agent-team-T7.slice "$swap_mib"
  cgroup_swap agent-team-T7-a1b2c3d4.scope "$swap_mib" agent-team-T7.slice
  run_bin -0 team-capacity sample
  run_bin -0 team-capacity status --json
  assert_equal "$(jq .room.bytes <<<"$output")" $((room - swap_mib * MIB))
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --task T9 --dry-run
  assert_equal "$output" ""
  assert_contains "$stderr" "no room for session:builder at minor (30%): "
  assert_contains "$stderr" " reserved, a builder needs 0.5 GiB; room comes when the team's work shrinks or the level rises"
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --task T9
  assert_equal "$output" ""
  [[ ! -e $STATE_DIR/admitted.json ]]
}

@test "release ends an admission at once, and says nothing to release for an id it no longer holds" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  level full
  run_bin -0 team-capacity admit --kind session:reviewer --task T9
  local reviewer=${lines[0]}
  run_bin -0 team-capacity admit --kind gate
  local gate=${lines[0]}
  assert_equal "$(admissions)" '["session:reviewer","T9"]
["gate",null]'
  run_bin -0 --separate-stderr team-capacity release "$reviewer"
  assert_equal "$output" "released admission $reviewer: session:reviewer of T9"
  assert_equal "$stderr" ""
  assert_equal "$(admission_ids)" "$gate"
  assert_equal "$(admissions)" '["gate",null]'
  # One of no task names its kind alone.
  run_bin -0 team-capacity release "$gate"
  assert_equal "$output" "released admission $gate: gate"
  assert_equal "$(jq -c . "$STATE_DIR/admitted.json")" '[]'
  assert_equal "$(admissions)" ""
  # One over its 10 minutes, still in the file, is removed, though there is nothing to release.
  run_bin -0 team-capacity admit --kind gate
  local old=${lines[0]}
  age_admissions 601
  run_bin -0 team-capacity release "$old"
  assert_equal "$output" "no admission $old: nothing to release"
  assert_equal "$(jq -c . "$STATE_DIR/admitted.json")" '[]'
  # Released already, never made, or no admitted.json that is an array: nothing to release.
  run_bin -0 --separate-stderr team-capacity release "$gate"
  assert_equal "$output" "no admission $gate: nothing to release"
  assert_equal "$stderr" ""
  echo '{"not": "a list"}' >"$STATE_DIR/admitted.json"
  run_bin -0 team-capacity release 0123456789ab
  assert_equal "$output" "no admission 0123456789ab: nothing to release"
  assert_equal "$(cat "$STATE_DIR/admitted.json")" '{"not": "a list"}'
  rm "$STATE_DIR/admitted.json"
  run_bin -0 team-capacity release 0123456789ab
  assert_equal "$output" "no admission 0123456789ab: nothing to release"
  [[ ! -e $STATE_DIR/admitted.json ]]
}

@test "release takes one admission id: a malformed one or another argument is a usage error, and a lock held 2 minutes is exit 75" {
  run_bin -2 team-capacity release
  run_bin -2 --separate-stderr team-capacity release 0123456789AB
  assert_contains "$stderr" "an admission id is 12 hex digits, got '0123456789AB'"
  run_bin -2 team-capacity release 0123456789a
  run_bin -2 team-capacity release c0000009
  run_bin -2 --separate-stderr team-capacity release 0123456789ab --json
  assert_contains "$stderr" "unexpected argument '--json'"
  # The wait for capacity.lock running out, as flock -w 120 ends after 2 minutes.
  fails_on_call flock 120
  run_bin -75 --separate-stderr team-capacity release 0123456789ab
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes"
}

@test "status and plan on a machine with no run table have nothing to read under capacity.lock, so make no lock file" {
  run_bin -0 team-capacity status --stored --json
  run_bin -0 team-capacity plan
  [[ ! -e $HOME/.local/state/agent-team/capacity.lock ]]
}

@test "admit, with or without --dry-run, exits 75 naming capacity.lock when it stays held 2 minutes, printing no id and keeping no admission" {
  # The wait for capacity.lock running out, as flock -w 120 ends after 2 minutes.
  fails_on_call flock 120
  # With no stored reading one is tried before the lock, and its failure is said above the refusal,
  # whose line callers read as the last.
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder
  assert_equal "$output" ""
  assert_equal "${stderr_lines[-1]}" "team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes"
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --dry-run
  assert_equal "$output" ""
  assert_equal "${stderr_lines[-1]}" "team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes"
  [[ ! -e $HOME/.local/state/agent-team/capacity/admitted.json ]]
  # status and plan wait for it too, to read the run table, once there is one.
  mkdir -p "$HOME/.local/state/agent-team/capacity/runs"
  run_bin -75 --separate-stderr team-capacity status --stored --json
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes"
  run_bin -75 --separate-stderr team-capacity plan
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes"
}

# The team binary the stand-in build and checkout_team link: it runs the tests' team.
team_binary() {
  shared checkout-team <<'EOF'
#!/bin/sh
exec "$TEAM_CLI_FOR_TESTS" "$@"
EOF
}

# stand_in_build: cargo, a stand-in for the binaries' build. It marks $STUB_FIXTURES/building,
# and built-under-lock when capacity.lock is held as it starts, waits for build-go (a minute at
# most), then links each binary.
stand_in_build() {
  local binary
  binary=$(team_binary)
  stub_command cargo
  stub_script cargo <<EOF
flock -n "\$HOME/.local/state/agent-team/capacity.lock" true || : >"\$STUB_FIXTURES/built-under-lock"
: >"\$STUB_FIXTURES/building"
for ((i = 0; i < 600; i++)); do [[ ! -e \$STUB_FIXTURES/build-go ]] || break; sleep 0.1; done
mkdir -p target/release
for name in teamd team door-discord; do
  ln -f '$binary' "target/release/\$name"
  touch "target/release/\$name"
done
EOF
}

# A current team binary in the test's copy of the checkout.
checkout_team() {
  mkdir -p "$REPO_ROOT/target/release"
  ln -f "$(team_binary)" "$REPO_ROOT/target/release/team"
  touch "$REPO_ROOT/target/release/team"
}

# shadow <command> <line>: <command> on PATH runs the Bash <line>, then the machine's own.
shadow() {
  local real
  real=$(command -v "$1")
  stub_command "$1"
  stub_script "$1" <<EOF
$2
exec $(printf %q "$real") "\$@"
EOF
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
}

# admit_behind_the_lock <argument>...: with capacity.lock held by the test (on HELD), start an
# admit of the copied checkout, on its own binary, and return once it waits for the lock: its
# process is BEHIND, its output $BATS_TEST_TMPDIR/behind.
admit_behind_the_lock() {
  local lock=$HOME/.local/state/agent-team/capacity.lock
  mkdir -p "${lock%/*}"
  exec {HELD}>>"$lock"
  flock -x "$HELD"
  shadow flock "[[ \$* != '-w 120 '* ]] || : >$(printf %q "$STUB_FIXTURES/at-the-lock")"
  guard_sandbox
  env -u TEAM_CLI "$REPO_ROOT/bin/team-capacity" admit "$@" >"$BATS_TEST_TMPDIR/behind" 2>&1 {HELD}>&- 3>&- &
  BEHIND=$!
  echo "$BEHIND" >>"$BATS_TEST_TMPDIR/sleepers"
  wait_for_condition --alive "$BEHIND" 30 "the admission to wait for capacity.lock" test -e "$STUB_FIXTURES/at-the-lock"
}

@test "admit: a checkout whose team binary is not built builds it outside capacity.lock, so another admission goes on meanwhile" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # A reading with a running stack, so an admission reads the registry, through team.
  busy_reading
  level full
  run_waiter aaaaaaaaaaaa test:tests-run 10
  stand_in_build
  guard_sandbox
  env -u TEAM_CLI "$REPO_ROOT/bin/team-capacity" admit --entry aaaaaaaaaaaa >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  local first=$!
  echo "$first" >>"$BATS_TEST_TMPDIR/sleepers"
  wait_for_condition --alive "$first" 30 "the first admission to reach the build" test -e "$STUB_FIXTURES/building"
  # An admission with a current binary (the tests' TEAM_CLI), as one of another checkout would have.
  run -0 timeout 30 "$REPO_ROOT/bin/team-capacity" admit --kind session:builder
  assert_contains "$output" "admitted session:builder at full (90%): "
  : >"$STUB_FIXTURES/build-go"
  wait "$first"
  assert_contains "$(<"$BATS_TEST_TMPDIR/first")" "admitted test:tests-run: "
  [[ ! -e $STUB_FIXTURES/built-under-lock ]]
}

@test "admit: a binary gone while it waits for capacity.lock is not built under it, and the registry read before judges the admission" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  level full
  # Conventioner's stack estimate comes from the registry and these limits: without the registry,
  # a stack of it has no estimate.
  echo "{\"limits\": {\"conventioner\": $((3 * GIB))}}" >"$STATE_DIR/live.json"
  checkout_team
  stand_in_build
  : >"$STUB_FIXTURES/build-go"
  admit_behind_the_lock --kind stack:conventioner
  rm "$REPO_ROOT/target/release/team"
  flock -u "$HELD"
  wait "$BEHIND"
  assert_equal "$(jq '.[-1].bytes' "$STATE_DIR/admitted.json")" $((3 * GIB))
  [[ ! -e $STUB_FIXTURES/building ]]
}

@test "admit: of two at once with room for one, one alone is admitted, also when it wrote between the other's reading and its lock" {
  local at go rc=0
  at=$(printf %q "$STUB_FIXTURES/at-the-lock")
  go=$(printf %q "$STUB_FIXTURES/go")
  # The first to reach for the lock, all it reads before it read, waits there for the test.
  shadow flock "if [[ \$* == '-w 120 '* && ! -e $at ]]; then
    : >$at; while [[ -e $at && ! -e $go ]]; do sleep 0.1; done; fi"
  # 20 GiB of budget: room for one stack of 15 GiB.
  team_reading 8
  level full
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" admit --kind stack:other --task T9 --seed-bytes $((15 * GIB)) \
    >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  local first=$!
  echo "$first" >>"$BATS_TEST_TMPDIR/sleepers"
  wait_for_condition --alive "$first" 30 "the first admission to reach for the lock" test -e "$STUB_FIXTURES/at-the-lock"
  run_bin -0 team-capacity admit --kind stack:other --task T8 --seed-bytes $((15 * GIB))
  : >"$STUB_FIXTURES/go"
  wait "$first" || rc=$?
  assert_equal 75 "$rc"
  assert_contains "$(<"$BATS_TEST_TMPDIR/first")" "no room for stack:other at full (90%): 15.0 GiB of 20.0 GiB reserved"
  assert_equal '["T8"]' "$(jq -c 'map(.task)' "$STATE_DIR/admitted.json")"
}

@test "admit: an admission made after the reading it judges by still reserves, though over 10 minutes old once the lock is had and another has written" {
  local at go made rc=0
  at=$(printf %q "$STUB_FIXTURES/at-the-lock")
  go=$(printf %q "$STUB_FIXTURES/go")
  shadow flock "if [[ \$* == '-w 120 '* && ! -e $at ]]; then
    : >$at; while [[ -e $at && ! -e $go ]]; do sleep 0.1; done; fi"
  # A reading that is 580 s old, and after it a stack of 15 of the 20 GiB, which it does not hold:
  # the admission has 20 s to read them while the reading is one it need not take again.
  team_reading 8
  jq -c '.at |= (fromdateiso8601 - 580 | todate)' "$STATE_DIR/readings.jsonl" >"$STATE_DIR/readings.back"
  mv "$STATE_DIR/readings.back" "$STATE_DIR/readings.jsonl"
  made=$((EPOCHSECONDS - 579))
  jq -cn --argjson made "$made" --argjson gib "$GIB" \
    '[{id: "0123456789ab", at: ($made | todate), kind: "stack:other", task: "T8", name: null, bytes: (15 * $gib)}]' \
    >"$STATE_DIR/admitted.json"
  level full
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" admit --kind stack:other --task T9 --seed-bytes $((15 * GIB)) \
    >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  local first=$!
  echo "$first" >>"$BATS_TEST_TMPDIR/sleepers"
  wait_for_condition --alive "$first" 30 "the admission to reach for the lock" test -e "$STUB_FIXTURES/at-the-lock"
  while ((EPOCHSECONDS <= made + 600)); do sleep 0.5; done
  # Another admission writes meanwhile, on a newer reading, for which the stack is over 10 minutes
  # old: it leaves the stack's entry for the one that waits.
  team_reading 8
  run_bin -0 team-capacity admit --kind stack:other --task T10 --seed-bytes "$GIB"
  : >"$STUB_FIXTURES/go"
  wait "$first" || rc=$?
  assert_equal 75 "$rc"
  assert_contains "$(<"$BATS_TEST_TMPDIR/first")" "no room for stack:other at full (90%): 16.0 GiB of 20.0 GiB reserved"
  assert_equal '["T8","T10"]' "$(jq -c 'map(.task)' "$STATE_DIR/admitted.json")"
}

@test "admit: one that holds capacity.lock past its bound lets it go, keeps no admission and says to try again, and a second goes on" {
  local stalled rc=0
  stalled=$(printf %q "$STUB_FIXTURES/stalled")
  # The first decision made under the lock stalls, as one does whose jq gets no CPU.
  shadow jq "if [[ \$* == *'capacity_admit(\$status'* && ! -e $stalled ]]; then
    : >$stalled; while [[ -e $stalled ]]; do sleep 0.2; done; fi"
  busy_reading
  level full
  guard_sandbox
  env TEAM_CAPACITY_LOCK_SECONDS=10 "$REPO_ROOT/bin/team-capacity" admit --kind session:builder \
    >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  local first=$!
  echo "$first" >>"$BATS_TEST_TMPDIR/sleepers"
  wait_for_condition --alive "$first" 30 "the first admission to stall" test -e "$STUB_FIXTURES/stalled"
  run -0 timeout 60 "$REPO_ROOT/bin/team-capacity" admit --kind session:builder
  assert_contains "$output" "admitted session:builder at full (90%): "
  wait "$first" || rc=$?
  assert_equal 75 "$rc"
  assert_contains "$(<"$BATS_TEST_TMPDIR/first")" \
    "team-capacity: held ~/.local/state/agent-team/capacity.lock past its bound of 10 s; nothing was admitted, try again"
  assert_equal 1 "$(jq length "$STATE_DIR/admitted.json")"
}

@test "a new run's entry has cores, null" {
  # shellcheck disable=SC2016 # the inner shell's variables
  run -0 bash -c 'source "$1/bin/lib/team.sh"; source "$1/bin/lib/runs.sh"
    runs_make test:tests-run false "" "" probe $$
    jq -c "[has(\"cores\"), .cores]" "$RUNS_DIR/$RUNS_ID/entry.json"' _ "$REPO_ROOT"
  assert_equal "$output" '[true,null]'
}

@test "no program an admission starts keeps capacity.lock, nor one team-heavy starts to write its run's entry" {
  local lock=$HOME/.local/state/agent-team/capacity.lock id
  # Every jq leaves a program running behind it, which keeps whatever it was handed.
  shadow jq "sleep 120 </dev/null >/dev/null 2>&1 3>&- & echo \$! >>$(printf %q "$BATS_TEST_TMPDIR/sleepers")"
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  level full
  run_bin -0 team-capacity admit --kind session:builder
  id=$(head -n 1 <<<"$output")
  run ! lock_held "$lock"
  run_bin -0 team-capacity release "$id"
  run ! lock_held "$lock"
  run_waiter aaaaaaaaaaaa test:tests-run 10
  run_bin -0 team-capacity admit --entry aaaaaaaaaaaa
  run ! lock_held "$lock"
  run_bin -0 team-capacity status --stored
  run ! lock_held "$lock"
  echo 'critical 50' >"$TEAM_PRESSURE"
  run_bin -0 team-capacity relieve
  assert_contains "$output" "aaaaaaaaaaaa the machine is under critical memory pressure"
  run ! lock_held "$lock"
  rm "$TEAM_PRESSURE"
  exec {RUN_FD}>&-
  run_bin -0 team-heavy run --label probe -- true
  run ! lock_held "$lock"
}

@test "status and plan in a session that may not write capacity.lock, a topic one, take it on a descriptor that only reads, and clean nothing" {
  [[ $EUID -ne 0 ]] || skip "root opens a read-only file for writing"
  local runs=$HOME/.local/state/agent-team/capacity/runs lock=$HOME/.local/state/agent-team/capacity.lock
  mkdir -p "$runs/000000000000"
  touch "$runs/000000000000/lock" "$lock"
  chmod 444 "$lock"
  run_bin -0 --separate-stderr team-capacity status --stored --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '.reserved.runs' <<<"$output")" 0
  run_bin -0 --separate-stderr team-capacity plan
  assert_equal "$stderr" ""
  # The ended run's entry is left for a reader that may remove it.
  [[ -f $runs/000000000000/lock ]]
  # It waits for the lock as any reader does.
  fails_on_call flock 120
  run_bin -75 --separate-stderr team-capacity status --stored --json
  assert_equal "$stderr" "team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes"
  # With a lock it cannot read either, it fails as before.
  chmod 000 "$lock"
  run_bin -1 --separate-stderr team-capacity plan
  assert_contains "$stderr" "capacity.lock: Permission denied"
}

@test "a session admission pairs with the launch that names its id, so a relaunch's newer admission is its session's and only the older one keeps an item (E-admission-double)" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 2}' >"$HOME/.config/agent-team/capacity.json"
  team_reading 8
  agents '[{"id": "c0000002", "status": "busy"}]'
  # A launch admitted, then dying before its launch was logged; the relaunch admitted beside it.
  run_bin -0 team-capacity admit --kind session:builder --task T9
  local older=${lines[0]}
  run_bin -0 team-capacity admit --kind session:builder --task T9
  local newer=${lines[0]}
  launched T9 builder c0000002 "$newer"
  team_reading 8 "T9 builder c0000002 0.25"
  local items="[\"sessions_use\",\"session:builder\",\"T9\",\"c0000002\",\"-\"]
[\"admissions\",\"session:builder\",\"T9\",null,\"$older\"]
[\"runs\",\"room\",null,\"kept for runs\",\"-\"]"
  assert_equal "$(admission_items)" "$items"
  # Past the launch's grace, still each its own: the newer's session runs.
  two_minutes_pass
  assert_equal "$(admission_items)" "$items"
}

@test "an admission with no id pairs by order with a launch that names none, and never with one that names an admission" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 2}' >"$HOME/.config/agent-team/capacity.json"
  team_reading 8
  # An admission made before admissions had ids, and the two launches after it: the first on an
  # admission of its own, the second from before launches named theirs.
  jq -cn '[{at: (now - 30 | floor | todate), kind: "session:builder", task: "T9", name: null, bytes: 1, pid: null}]' \
    >"$STATE_DIR/admitted.json"
  launched T9 builder c0000001 0123456789ab
  launched T9 builder c0000002
  agents '[{"id": "c0000001", "status": "busy"}, {"id": "c0000002", "status": "busy"}]'
  # It is the second's: a reading without that session leaves its item, one with it does not.
  team_reading 8 "T9 builder c0000001 0.25"
  assert_equal "$(admission_items)" '["sessions_use","session:builder","T9","c0000001","-"]
["admissions","session:builder","T9",null,null]
["runs","room",null,"kept for runs","-"]'
  team_reading 8 "T9 builder c0000001 0.25" "T9 builder c0000002 0.5"
  assert_equal "$(admission_items)" '["sessions_use","session:builder","T9","c0000001","-"]
["sessions_use","session:builder","T9","c0000002","-"]
["runs","room",null,"kept for runs","-"]'

  # With only the launch that names an admission, it is not this one's: once that session stops,
  # this admission stays.
  jq -cn '[{at: (now - 30 | floor | todate), kind: "session:builder", task: "T9", name: null, bytes: 1, pid: null}]' \
    >"$STATE_DIR/admitted.json"
  jq -c 'select(.event != "launch")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/ledger.next"
  mv "$TEAM_HOME/ledger.next" "$TEAM_HOME/ledger.jsonl"
  launched T9 builder c0000001 0123456789ab
  team_reading 8
  two_minutes_pass
  agents '[]'
  assert_equal "$(admission_items)" '["admissions","session:builder","T9",null,null]'
}

@test "an admission whose launch names a session the reading does not hold yet keeps its item at its estimate, never held by another live session" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 2}' >"$HOME/.config/agent-team/capacity.json"
  team_reading 8
  agents '[{"id": "c0000001", "status": "busy"}, {"id": "c0000002", "status": "busy"}]'
  run_bin -0 team-capacity admit --kind session:builder --task T9
  local id=${lines[0]}
  launched T9 builder c0000002 "$id"
  # The reading holds T9's other builder, launched long before, and not yet the one just launched.
  team_reading 8 "T9 builder c0000001 0.25"
  local items="[\"sessions_use\",\"session:builder\",\"T9\",\"c0000001\",\"-\"]
[\"admissions\",\"session:builder\",\"T9\",null,\"$id\"]
[\"runs\",\"room\",null,\"kept for runs\",\"-\"]"
  assert_equal "$(admission_items)" "$items"
  assert_equal "$(reserved_split)" '{"bytes":4,"sessions_use":0.25,"runs":1.75,"admissions":2,"stacks":0,"gates":0}'
  # Nor does it stand for an admission with no launch logged yet: a reading held it before that
  # admission was made, so the new one is at its estimate too.
  run_bin -0 team-capacity admit --kind session:builder --task T9
  local next=${lines[0]}
  assert_equal "$(admission_items)" "[\"sessions_use\",\"session:builder\",\"T9\",\"c0000001\",\"-\"]
[\"admissions\",\"session:builder\",\"T9\",null,\"$id\"]
[\"admissions\",\"session:builder\",\"T9\",null,\"$next\"]
[\"runs\",\"room\",null,\"kept for runs\",\"-\"]"
}

@test "an admission with no launch logged is held only by a session no reading held before it was made, so each is counted once" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 2}' >"$HOME/.config/agent-team/capacity.json"
  level full
  # A budget of 5 GiB: T9's builder at work, and room for one builder more.
  team_reading 23 "T9 builder c0000001 0.25"
  assert_equal "$(reserved_split)" '{"bytes":2,"sessions_use":0.25,"runs":1.75,"admissions":0,"stacks":0,"gates":0}'
  run_bin -0 team-capacity admit --kind session:builder --task T9
  local first=${lines[0]}
  assert_equal "$(admission_items | grep '"admissions"')" "[\"admissions\",\"session:builder\",\"T9\",null,\"$first\"]"
  assert_equal "$(reserved_split)" '{"bytes":4,"sessions_use":0.25,"runs":1.75,"admissions":2,"stacks":0,"gates":0}'
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --task T10

  # A reading a second later holds the new session too, its launch still not logged: it is counted
  # as that session alone.
  sleep 1
  team_reading 23 "T9 builder c0000001 0.25" "T9 builder c0000002 0.5"
  assert_equal "$(reserved_split)" '{"bytes":4,"sessions_use":0.75,"runs":3.25,"admissions":0,"stacks":0,"gates":0}'

  # Another admission of T9's builder: the session that came to the one before cannot be its own,
  # so it keeps its item, and the one before stays held.
  team_reading 8 "T9 builder c0000001 0.25" "T9 builder c0000002 0.5"
  run_bin -0 team-capacity admit --kind session:builder --task T9
  local second=${lines[0]}
  assert_equal "$(admission_items | grep '"admissions"')" "[\"admissions\",\"session:builder\",\"T9\",null,\"$second\"]"
}

@test "an admission with an id and no launch stops reserving 10 minutes after its time" {
  busy_reading
  level full
  run_bin -0 --separate-stderr team-capacity admit --kind session:reviewer --task T9
  local id=${lines[0]}
  age_admissions 540
  assert_equal "$(admission_items | grep '"admissions"')" "[\"admissions\",\"session:reviewer\",\"T9\",null,\"$id\"]"
  age_admissions 61
  assert_equal "$(admission_items | grep -c '"admissions"' || true)" 0
}

@test "status --json names the admission a stack item stands for, null for one with no id, and no other item has one" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  run_entry r1 heavy:tests-run 4242 6144
  jq -cn --argjson gib "$GIB" '[{id: "0123456789ab", at: (now - 60 | floor | todate), kind: "stack:conventioner", task: "T7",
    name: "conventioner-2", bytes: (3.5 * $gib)}]' >"$STATE_DIR/admitted.json"
  assert_equal "$(admission_items)" "[\"sessions_use\",\"session:builder\",\"T7\",\"a1b2c3d4\",\"-\"]
[\"stacks\",\"stack:conventioner\",\"T7\",\"conventioner-2\",\"0123456789ab\"]
[\"gates\",\"gate\",null,\"gate\",\"-\"]
[\"runs\",\"heavy:tests-run\",\"T7\",\"tests/run in ~/t7\",\"-\"]"
  # The same stack admission made before admissions had ids.
  jq -c 'map(if .kind == "stack:conventioner" then del(.id) else . end)' "$STATE_DIR/admitted.json" >"$STATE_DIR/admitted.next"
  mv "$STATE_DIR/admitted.next" "$STATE_DIR/admitted.json"
  assert_equal "$(admission_items | grep '"stacks"')" '["stacks","stack:conventioner","T7","conventioner-2",null]'
  # The text form is unchanged.
  run_bin -0 team-capacity status
  [[ $output != *0123456789ab* ]]
}

@test "cpu: with the cores full new work waits, a new task, a role new to its task and a stowed task's, while work in flight, stacks, heavy runs, test runs and the gate go" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  full_cores
  plan_task T1 10:00
  plan_task T2 10:00 planner:aaaa0021
  plan_task T3 10:00 planner:aaaa0031 builder:aaaa0032
  # A builder whose machine stopped without handing it off: its relaunch after a crash.
  plan_task T4 10:00
  plan_event T4 10:30 launch '{role: "builder", session: "aaaa0041", machine: "minor", worktree: "/w/4", toolkits: []}'
  plan_task T5 10:00 builder:aaaa0051
  plan_event T5 11:00 stowed '{machine: "home-pc", worktrees: [], cause: "level", roles: ["builder"]}'

  waits builder
  waits planner T1
  waits builder T2
  waits builder T5
  waits reviewer T5
  waits planner T5
  # A task the ledger has no line of is new.
  waits reviewer T99
  [[ ! -e $STATE_DIR/admitted.json ]]

  goes session:reviewer T2
  goes session:planner T2
  goes session:builder T3
  goes session:builder T4
  goes stack:conventioner T1
  goes gate
  # A run is asked by its entry, and the one pass admits both kinds.
  run_waiter aaaaaaaaaaaa heavy:tests-run 10
  run_waiter bbbbbbbbbbbb test:tests-run 5
  ask 0 aaaaaaaaaaaa
  assert_equal "$(entry_states | jq -c 'map(.[:2])')" '[["aaaaaaaaaaaa","admitted"],["bbbbbbbbbbbb","admitted"]]'
  run_bin -0 team-capacity admit --kind session:builder --task T3
  assert_equal "$(jq -c 'map([.kind, .task])' "$STATE_DIR/admitted.json")" '[["session:builder","T3"]]'
  # The same new work goes once the load is low.
  load_file '0 6.00 0 1/200 4242'
  goes session:builder
  goes session:planner T1
  goes session:builder T5
}

@test "cpu: admit judges level none, then memory, both in today's words, then the CPU, naming the time the cores have been full since" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading '.load = {five: 24, cpus: 12}'
  full_cores
  # The week is held throughout: each refusal judged before it keeps its words.
  week_resets_in_3_days
  week_reading 99 0 "$RESETS"
  level none
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder
  assert_equal "$stderr" "no room for session:builder: the team is at level none: nothing starts; room comes when Daniel raises the level"
  level full
  # A heavier seed than memory has room for.
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 30}' >"$HOME/.config/agent-team/capacity.json"
  load_file '0 6.00 0 1/200 4242'
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder
  local today=$stderr
  assert_contains "$today" "; room comes when the team's work shrinks or the level rises"
  full_cores
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder
  assert_equal "$stderr" "$today"
  rm "$HOME/.config/agent-team/capacity.json"

  local since full
  since=$(date -d "$(jq -r .at "$STATE_DIR/readings.jsonl")" +%H:%M)
  full="no room for session:builder: the machine's cores are full since $since: load 24 on 12 cores over 5 minutes, 2 per core, and new work waits at 1.5 or more; room comes when the running work eases"
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder
  assert_equal "$output|$stderr" "|$full"
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --dry-run
  assert_equal "$output|$stderr" "|$full"
  # With the cores eased, the week is what refuses.
  load_file '0 6.00 0 1/200 4242'
  week_holds 99 99
  [[ ! -e $STATE_DIR/admitted.json ]]
}

@test "cpu: with the load unreadable an admission and a dry run go by memory, their line ending with the reason" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  rm "$TEAM_LOADAVG"
  local unread="; the load average could not be read ($TEAM_LOADAVG cannot be read), so memory alone decides"
  run_bin -0 team-capacity admit --kind session:builder --dry-run
  assert_equal "$output" "room for session:builder at full (90%): a builder needs 0.5 GiB, 7.7 GiB of 20.0 GiB reserved$unread"
  run_bin -0 team-capacity admit --kind session:builder
  assert_equal "${lines[1]}" "admitted session:builder at full (90%): a builder needs 0.5 GiB, 7.7 GiB of 20.0 GiB reserved before it$unread"
}

@test "cpu: the ledger is read only for a task's session while the cores are full, and one that cannot be read fails the admission" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  # A directory: no reader can read it, root's neither.
  rm -f "$TEAM_HOME/ledger.jsonl"
  mkdir "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-capacity admit --kind session:builder --task T1 --dry-run
  full_cores
  goes stack:conventioner T1
  waits builder
  run_bin -1 --separate-stderr team-capacity admit --kind session:builder --task T1
  assert_contains "$stderr" "team-capacity: could not read $TEAM_HOME/ledger.jsonl"
  assert_equal "$output" ""
  [[ ! -e $STATE_DIR/admitted.json ]]
}

# ten_cores <idle %> [<steal %>]: the machine's 10 cores, sampled twice five minutes apart, so the
# newest reading says they were that idle, the host withheld that much of their time, and programs
# ran on them the rest; the load is then 30, 3 per core.
ten_cores() {
  export TEAM_READING_CPUS=10
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  proc_stat 0 0 0 0 0 0 0 0
  run_bin -0 team-capacity sample
  age_by 300
  proc_stat $((30 * (100 - $1 - ${2:-0}))) 0 0 $((30 * $1)) 0 0 0 $((30 * ${2:-0}))
  run_bin -0 team-capacity sample
  load_file '0 30.00 0 1/200 4242'
}

# waits_busy: admit refuses a builder for the cores of ten_cores' machine 5% idle.
waits_busy() {
  local CORES_FULL="the machine's cores are full: load 30 on 10 cores over 5 minutes, 3 per core, 5% idle, and new work waits at 1.5 or more"
  waits builder
}

@test "cpu: a load that is the team's own queue does not fill the machine: 55% idle admits a new task" {
  ten_cores 55
  goes session:builder
}

@test "cpu: the same load on a machine 5% idle refuses a new task, naming the machine's cores and the idle share" {
  ten_cores 5
  waits_busy
}

@test "cpu: with a load that is the team's own queue, load and status say the team is at its own limit and how idle the machine is" {
  mkdir -p "$HOME/.config/agent-team"
  echo '{"base_cores": 4, "ceiling_cores": 4}' >"$HOME/.config/agent-team/capacity.json"
  ten_cores 55
  goes session:builder
  local queued="the team is at its own limit of 4 cores, its work queues there; the machine is 55% idle"
  run_bin -0 team-capacity load
  assert_equal "$output" "load 30 on 10 cores over 5 minutes, 3 per core; $queued"
  run_bin -0 team-level status --stored
  assert_contains "${lines[0]}" "; load 3 per core; $queued"
  assert_contains "$output" "  load 30 on 10 cores over 5 minutes, 3 per core; $queued"
}

@test "cpu: time the host withheld is not idle: 5% idle and 50% withheld fills the machine" {
  ten_cores 5 50
  waits_busy
}

# team_steady <tenths>: allowance_machine's team, read twice five minutes apart, whose coordinator's
# side (teamd's unit) used <tenths> tenths of a core in between, with nothing else running.
team_steady() {
  unit_cpu agent-team-teamd.service 0
  unit agent-team-teamd.service CPUUsageNSec=0
  allowance_machine
  age_by 300
  unit agent-team-teamd.service CPUUsageNSec=$(($1 * 30 * 1000000000))
  run_bin -0 --separate-stderr team-capacity sample
}

# Every admission of a session made <seconds> ago: age_admitted <seconds>
age_admitted() {
  local file=${STATE_DIR:?}/admitted.json
  jq -c --argjson s "$1" 'walk(if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")
    then fromdateiso8601 - $s | todate else . end)' "$file" >"$file.new"
  mv "$file.new" "$file"
}

@test "cpu: a session is refused where the team's steady use leaves no room under its share, and session_share 1 admits it" {
  team_steady 27
  base_refuses "the team's base is full: its sessions, containers and coordinator use 2.7 cores, and new sessions stop at 2.8 of the base of 4; room comes when a session ends"
  # The plan, which the queue list reads, takes the same verdict.
  run_bin -0 --separate-stderr team-capacity plan --json
  assert_regex "$(jq -r '.cpu_load | "\(.full): \(.says)"' <<<"$output")" \
    "^true: the team's base is full: .* new sessions stop at 2\.8 of the base of 4$"
  run_bin -0 --separate-stderr team-level status --stored
  assert_regex "${lines[0]}" "; load [0-9.]+ per core; the team's base is full since [0-9:]{5}, so new work waits$"
  # Work in flight and stacks are asked nothing of the team's base.
  plan_task T3 10:00 planner:aaaa0031 builder:aaaa0032
  goes session:reviewer T3
  goes session:builder T3
  run_bin -0 --separate-stderr team-capacity admit --kind stack:shop --task T3 --seed-bytes 1048576
  jq '.session_share = 1' "$HOME/.config/agent-team/capacity.json" >"$BATS_TEST_TMPDIR/capacity.json"
  mv "$BATS_TEST_TMPDIR/capacity.json" "$HOME/.config/agent-team/capacity.json"
  goes session:builder
}

# age_short <run id> <seconds>: what the run has waited for allowance, <seconds> more.
age_short() {
  local file=${STATE_DIR:?}/runs/$1/entry.json
  jq -c --argjson s "$2" '.short_since |= (fromdateiso8601 - $s | todate)' "$file" >"$file.new"
  mv "$file.new" "$file"
}

@test "load: a run that has waited 60 minutes for allowance is named, with the refill, the steady use and the tasks to stow, planning first" {
  plan_task T2 10:00 builder:a1b2c3d4
  plan_task T5 10:10 planner:b1b2c3d4
  proc 100 99 512 60 "$HOME/wt/T2"
  proc 200 99 512 60 "$HOME/wt/T5"
  sessions "a1b2c3d4 T2-builder 100" "b1b2c3d4 T5-planner 200"
  team_steady 32
  level full
  allowance_record 0.01 -600 '{}' '.burst = {on: true}'
  live_run bbbbbbbbbbbb 1 1 1
  run_waiter aaaaaaaaaaaa test:shop:pytest 10
  ask 75 aaaaaaaaaaaa
  assert_equal "$(waited_says)" none
  run_bin -0 --separate-stderr team-capacity load --json
  assert_equal "$(jq -c '{full, why, open}' <<<"$output")" '{"full":true,"why":"team","open":2}'
  age_short aaaaaaaaaaaa 3600
  assert_regex "$(waited_says)" '^a run has waited 60 min for the CPU allowance: run aaaaaaaaaaaa \(test:shop:pytest\) of T7; the last hour refilled 0\.[789][0-9]* core-hours; the steady use is 3\.[12][0-9]* cores \(sessions 0, containers 0, coordinator 3\.[12][0-9]*\) against its share of 2\.8 of the base of 4; the tasks to stow, planning first: T5 \(planning\), T2 \(building\); nothing was stowed$'
}

@test "load: a run that waits for memory, or for the host's limit, is not waiting for allowance" {
  allowance_machine
  level full
  allowance_record 5 -600 '{}' '.burst = {on: true}'
  run_entry 111111111111 test:other "$$" 0 '.estimate_bytes = 1000 * 1073741824'
  run_waiter aaaaaaaaaaaa test:shop:pytest 3600
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" '^no room for test:shop:pytest: it needs .* is free for runs now'
  assert_equal "$(jq -r '.short_since // "none"' "$STATE_DIR/runs/aaaaaaaaaaaa/entry.json")" none
  allowance_record 0 -600 '{}' '.burst = {on: true} | .limited = "2026-01-01T14:05:00Z"'
  run_waiter bbbbbbbbbbbb test:shop:pytest 3600
  ask 75 bbbbbbbbbbbb
  assert_regex "$stderr" '^no room for test:shop:pytest: the host limits this machine since 14:05'
  assert_equal "$(jq -r '.short_since // "none"' "$STATE_DIR/runs/bbbbbbbbbbbb/entry.json")" none
  assert_equal "$(waited_says)" none
  # The wait a new session has for the limit is dated from the limit.
  run_bin -0 --separate-stderr team-capacity load --json
  assert_equal "$(jq -c '[.why, .since]' <<<"$output")" '["allowance","2026-01-01T14:05:00Z"]'
}

@test "cpu: three runs and a gate run that use 5 cores together leave the team's base room for a session" {
  gate_daemon 0000aaaa active "/agent.slice/agent-team.slice/no-mistakes-daemon-0000aaaa.service"
  unit agent-team.slice "ControlGroup=$(user_cgroup agent-team.slice)" CPUUsageNSec=0
  unit no-mistakes-daemon-0000aaaa.service CPUUsageNSec=0
  local id
  for id in r1 r2 r3; do live_run "$id" 1 1 1; done
  unit_cpu agent-team-teamd.service 0
  unit agent-team-teamd.service CPUUsageNSec=0
  allowance_machine
  age_by 300
  unit agent-team.slice CPUUsageNSec=$((5 * 300 * 1000000000))
  unit no-mistakes-daemon-0000aaaa.service CPUUsageNSec=$((300 * 1000000000))
  unit agent-team-teamd.service CPUUsageNSec=$((300 * 1000000000))
  run_bin -0 --separate-stderr team-capacity sample
  goes session:builder
}

@test "cpu: five sessions asked within a minute, with room for two under the team's share, admit two, until the admissions are 15 minutes old" {
  team_steady 24
  local n got=''
  for n in 1 2 3 4 5; do
    run_bin --separate-stderr team-capacity admit --kind session:builder
    got+="$status "
  done
  assert_equal "$got" "0 0 75 75 75 "
  age_admitted 900
  goes session:builder
}

@test "cpu: of two sessions asked at once with room for one under the team's share, one alone is admitted" {
  local at go rc=0
  at=$(printf %q "$STUB_FIXTURES/at-the-lock")
  go=$(printf %q "$STUB_FIXTURES/go")
  team_steady 26
  # The first to reach for the lock waits there, all it reads before it read, while the second is
  # admitted.
  shadow flock "if [[ \$* == '-w 120 '* && ! -e $at ]]; then
    : >$at; while [[ -e $at && ! -e $go ]]; do sleep 0.1; done; fi"
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" admit --kind session:builder >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  local first=$!
  echo "$first" >>"$BATS_TEST_TMPDIR/sleepers"
  wait_for_condition --alive "$first" 30 "the first admission to reach for the lock" test -e "$STUB_FIXTURES/at-the-lock"
  run_bin -0 team-capacity admit --kind session:builder
  : >"$STUB_FIXTURES/go"
  wait "$first" || rc=$?
  assert_equal 75 "$rc"
  assert_contains "$(<"$BATS_TEST_TMPDIR/first")" "no room for session:builder: the team's base is full: "
}

@test "cpu: a session admitted in the last 15 minutes counts as what it has used since, where that is over its estimate" {
  team_steady 20
  run_bin -0 --separate-stderr team-capacity admit --kind session:builder --task T7
  age_by 300
  age_admitted 300
  sessions "a1b2c3d4 T7-builder 100"
  proc 100 1 10 300 -
  unit agent-team-teamd.service CPUUsageNSec=$((1200 * 1000000000))
  run_bin -0 --separate-stderr team-capacity sample
  base_refuses "the team's base is full: its sessions, containers and coordinator use 3 cores, and new sessions stop at 2.8 of the base of 4; room comes when a session ends"
}

@test "cpu: while the limit is the base a new session waits with the spent allowance's sentence, and a reviewer does not" {
  unit agent-team.slice "ControlGroup=$(user_cgroup agent-team.slice)" CPUUsageNSec=0
  allowance_machine
  age_by 300
  unit agent-team.slice CPUUsageNSec=$((300 * 1000000000))
  run_bin -0 --separate-stderr team-capacity sample
  allowance_record 0 0 '{}' '.burst = {on: false, base_since: null, base_seconds: 0, containers: 0, side: 0}'
  base_refuses "the allowance is spent, so sessions and runs share the base; room comes in about 5 minutes at the present use"
  run_bin -0 --separate-stderr team-level status --stored
  assert_regex "${lines[0]}" "; load [0-9.]+ per core; the team is held to its base, so new work waits$"
  # And it is dated from the look that found the allowance spent.
  allowance_record 0 0 '{}' '.burst = {on: false, off_since: "2026-01-01T13:00:00Z"}'
  run_bin -0 --separate-stderr team-capacity load --json
  assert_equal "$(jq -c '[.why, .since]' <<<"$output")" '["allowance","2026-01-01T13:00:00Z"]'
  plan_task T3 10:00 planner:aaaa0031 builder:aaaa0032
  goes session:reviewer T3
}

# plan_event <task> <time> <kind> [<jq object of more fields>]: a ledger line of <task> at <time>
# (HH:MM on 2026-11-01), standing in for its writer.
plan_event() {
  jq -cn --arg t "$1" --arg ts "2026-11-01T$2:00Z" --arg e "$3" "{ts: \$ts, task: \$t, event: \$e} + (${4:-{\}})" \
    >>"$TEAM_HOME/ledger.jsonl"
}

# plan_task <task> <opened at HH:MM> [<role>:<session>...]: <task> opened in Conventioner at that
# time in the worktree ~/wt/<task>, and each worker launched in it a minute later.
plan_task() {
  local task=$1 at=$2 spec
  plan_event "$task" "$at" opened "{project: \"conventioner\", path: \"feature\", type: \"feat\", title: \"Work\",
    branch: \"feat/$task-work\", base: \"dev\", base_sha: \"abc1234\", worktree: \"$HOME/wt/$task\"}"
  for spec in "${@:3}"; do
    plan_event "$task" "${at%:*}:$(printf '%02d' $((10#${at#*:} + 1)))" launch "{role: \"${spec%%:*}\", session: \"${spec#*:}\",
      worktree: \"$HOME/wt/$task\", toolkits: [], project: \"conventioner\", branch: \"feat/$task-work\"}"
  done
}

# live <id> <name> <status> [<directory>]: one more session claude agents --json lists, working in
# <directory> (default ~/wt/<its task>).
live() {
  local list=$STUB_FIXTURES/agents.json
  [[ -e $list ]] || echo '[]' >"$list"
  jq -c --arg id "$1" --arg name "$2" --arg status "$3" --arg cwd "${4:-$HOME/wt/${2%%-*}}" \
    '. + [{pid: 4242, id: $id, name: $name, status: $status, cwd: $cwd, kind: "background",
           sessionId: "\($id)-1111-4222-8333-444455556666"}]' "$list" >"$list.new"
  mv "$list.new" "$list"
}

# with_stacks <task>:<name>:<GiB>...: the newest stored reading also holds each running team dev
# stack of Conventioner, <name> for <task>'s worktree, using <GiB> of its 3 GiB of mem_limits.
with_stacks() {
  local file=$STATE_DIR/readings.jsonl
  printf '%s\n' "$@" | jq -Rn --argjson gib "$GIB" --arg home "$HOME" --slurpfile last <(tail -n 1 "$file") '
    [inputs | split(":") | {name: .[1], class: "team", task: .[0], project: "conventioner", worktree: "\($home)/wt/\(.[0])",
      kind: "dev", memory: (.[2] | tonumber * $gib | round), cpu: 0, limits: (3 * $gib)}] as $stacks
    | $last[0] | .stacks = $stacks' -c >"$file.last"
  sed -i '$d' "$file"
  cat "$file.last" >>"$file"
  rm -f "$file.last"
}

# The plan's steps, each [what, GiB freed or needed], one compact line per step.
plan_steps() {
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" plan --json | jq -c --argjson gib "$GIB" 'def g: . / $gib | . * 100 | round / 100;
    (.stop_sessions[] | ["stop", .task, .role, .session, (.frees | g)]),
    (.stop_stacks[] | ["stop", .task, .name, .worktree, (.frees | g)]),
    (.stow[] | ["stow", .task, (.frees | g)]),
    (.resume[] | ["resume", .task, .roles, (.needs | g), .fits])'
}

# The plan's verdict: [over, confirmed, budget GiB, reserved GiB].
plan_verdict() {
  guard_sandbox
  "$REPO_ROOT/bin/team-capacity" plan --json |
    jq -c --argjson gib "$GIB" 'def g: if . == null then null else . / $gib | . * 100 | round / 100 end;
      [.over, .confirmed, (.budget | g), (.reserved | g)]'
}

# Four open tasks of Conventioner with live workers: T1 (opened 10:00) a builder and a reviewer
# whose review is done; T2 (11:00) a builder busy in its worktree beside its stack; T3 (12:00) a
# builder and a planner, both idle, and its idle stack; T4 (09:00) only a planner whose plan is
# done. Two readings five minutes apart of a 32 GiB machine whose other programs use 8 GiB see
# them reserve 16 GiB: 8.5 of sessions' use, 1.5 kept for runs and two stacks at their 3 GiB of
# mem_limits.
plan_machine() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  plan_task T1 10:00 builder:aaaa0011 reviewer:aaaa0012
  plan_event T1 10:30 "done" '{role: "reviewer", session: "aaaa0012"}'
  plan_task T2 11:00 builder:aaaa0021
  plan_task T3 12:00 builder:aaaa0031 planner:aaaa0032
  plan_task T4 09:00 planner:aaaa0041
  plan_event T4 09:30 "done" '{role: "planner", session: "aaaa0041"}'
  live aaaa0011 T1-builder idle
  live aaaa0012 T1-reviewer idle
  live aaaa0021 T2-builder busy
  live aaaa0031 T3-builder idle
  live aaaa0032 T3-planner idle
  live aaaa0041 T4-planner idle
  over_reading
  age_by 300
  over_reading
}

# over_reading: a stored reading, taken now, of plan_machine's work, reserving 16 GiB.
over_reading() {
  team_reading 8 "T1 builder aaaa0011 1" "T1 reviewer aaaa0012 1" "T2 builder aaaa0021 2" "T3 builder aaaa0031 3" \
    "T3 planner aaaa0032 1" "T4 planner aaaa0041 0.5"
  with_stacks T2:conventioner-2:2 T3:conventioner-3:2
}

# A level record made <minutes> ago: plan_level <minutes> <level>
plan_level() {
  jq -cn --arg ts "$(date -u -d "@$(($(date +%s) - $1 * 60))" +%FT%TZ)" --arg level "$2" \
    '{ts: $ts, mode: "manual", level: $level, by: "Daniel", machine: "home-pc"}' >>"$TEAM_HOME/level.jsonl"
}

@test "week: a session's launch is refused at the reserve, naming the use, the reserve and the reset, while stacks, heavy runs and the gate go" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading
  week_resets_in_3_days
  week_holds 96.4 96
  week_holds 95 95
  [[ ! -e $STATE_DIR/admitted.json ]]

  week_reading 99 0 "$RESETS"
  goes stack:conventioner T1
  run_waiter aaaaaaaaaaaa heavy:tests-run 10
  ask 0 aaaaaaaaaaaa
  assert_contains "$output" "admitted heavy:tests-run: "
  exec {RUN_FD}>&-
  goes gate

  week_reading 94.9 0 "$RESETS"
  run_bin -0 --separate-stderr team-capacity admit --kind session:builder
  assert_equal "$stderr" ""
  assert_contains "${lines[1]}" "admitted session:builder at full (90%): "

  mkdir -p "$HOME/.config/agent-team"
  echo '{"quota_reserve": 92.5}' >"$HOME/.config/agent-team/capacity.json"
  week_holds 93 93 92.5
  # A reserve of 100 turns the check off.
  echo '{"quota_reserve": 100}' >"$HOME/.config/agent-team/capacity.json"
  week_reading 100 0 "$RESETS"
  run_bin -0 --separate-stderr team-capacity admit --kind session:builder --dry-run
  assert_equal "$stderr" ""
}

@test "week: a launch is admitted, saying why, when the week's usage is not known" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  busy_reading

  week_reading 99 61
  week_unknown "the week's usage was last read 61 min ago"
  # Past those 60 minutes a newer reading of any kind says the week, a session's status line too.
  week_resets_in_3_days
  week_reading 10 61 "$RESETS"
  week_resets=$RESETS hour_resets=$RESETS quota_reading 99
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --dry-run
  assert_equal "$stderr" "no room for session:builder: the week is at 99%, at its 95% reserve; it resets $RESET"
  rm "$HOME/.local/state/agent-team/quota.json"
  week_reading 99 30 "$(date -u -d '-1 minute' +%FT%TZ)"
  week_unknown "the week has reset since its last reading"
  rm "$HOME/.local/state/agent-team/quota-usage.json"
  week_unknown "no reading of the week's usage"

  local code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code"
  copy_bin "$code/bin"
  ln -s "$REPO_ROOT/roles" "$code/roles"
  ln -f "$(shared capacity-week-fails <<<$'#!/usr/bin/env bash\necho "team-quota: cannot read the readings" >&2\nexit 1')" \
    "$code/bin/team-quota"
  week_reading 99
  CODE_CHECKOUT=$code week_unknown "the week's usage could not be read (cannot read the readings)"
}

@test "plan: nothing under budget; over it, the finished sessions and idle stacks first, then tasks newest-opened first until the rest fits" {
  plan_machine
  # Full leaves the team 20 GiB, above the 16 GiB reserved: nothing to stop or stow.
  assert_equal "$(plan_verdict)" '[false,false,20,16]'
  assert_equal "$(plan_steps)" ''
  run_bin -0 team-capacity plan
  assert_equal "$output" "Within budget at full (90%): 16.0 GiB reserved of 20.0 GiB: nothing to stop or stow."

  # Minor's 9.6 GiB: T1's reviewer and T4's planner are handed on, T3's stack has no busy session
  # (T2's builder is busy beside its own), and stowing T3, the newest, brings the rest to 7.5 GiB.
  plan_level 60 minor
  assert_equal "$(plan_verdict)" '[true,true,9.6,16]'
  assert_equal "$(plan_steps)" "[\"stop\",\"T1\",\"reviewer\",\"aaaa0012\",1]
[\"stop\",\"T4\",\"planner\",\"aaaa0041\",0.5]
[\"stop\",\"T3\",\"conventioner-3\",\"$HOME/wt/T3\",3]
[\"stow\",\"T3\",4]"
  run_bin -0 team-capacity plan
  assert_equal "$output" "Over budget at minor (30%): 16.0 GiB reserved of 9.6 GiB.
  stop T1-reviewer aaaa0012, its work handed on: frees 1.0 GiB
  stop T4-planner aaaa0041, its work handed on: frees 0.5 GiB
  stop conventioner-3 of T3, no busy session in its worktree: frees 3.0 GiB
  stow T3: frees 4.0 GiB"

  # None: every task with a live worker or a running stack stows, newest first, but T4, whose one
  # session is finished.
  plan_level 30 none
  assert_equal "$(plan_verdict)" '[true,true,0,16]'
  assert_equal "$(plan_steps)" "[\"stop\",\"T1\",\"reviewer\",\"aaaa0012\",1]
[\"stop\",\"T4\",\"planner\",\"aaaa0041\",0.5]
[\"stop\",\"T3\",\"conventioner-3\",\"$HOME/wt/T3\",3]
[\"stow\",\"T3\",4]
[\"stow\",\"T2\",5]
[\"stow\",\"T1\",2.5]"
}

@test "plan: two readings whose RAM plus swap passes the budget confirm it over, and name the newest task to stow, where their RAM alone would not" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  plan_task T1 10:00 builder:aaaa0011
  plan_task T2 11:00 builder:aaaa0021
  plan_level 600 minor
  local t1 t2
  t1=$(user_cgroup agent-team-T1-aaaa0011.scope agent-team-T1.slice)
  t2=$(user_cgroup agent-team-T2-aaaa0021.scope agent-team-T2.slice)
  proc 100 1 512 60 "$HOME/wt/T1" "$t1"
  proc 200 1 512 60 "$HOME/wt/T2" "$t2"
  sessions "aaaa0011 T1-builder 100" "aaaa0021 T2-builder 200"
  local task
  for task in T1 T2; do
    cgroup_memory "agent-team-$task.slice" 3072 0
    cgroup_memory "agent-team-$task-aaaa00${task#T}1.scope" 3072 0 0 "agent-team-$task.slice"
  done
  # Two builders at 3 GiB each and the 1.5 kept for runs are 7.5 GiB of minor's 9.6: within the
  # budget, and so over two readings of RAM alone.
  run_bin -0 team-capacity sample
  age_by 300
  run_bin -0 team-capacity sample
  assert_equal "$(plan_verdict)" '[false,false,9.6,7.5]'
  assert_equal "$(plan_steps)" ''

  # Each scope also holds 2 GiB of swap: 5 GiB each, 11.5 GiB, over the budget in two readings.
  for task in T1 T2; do
    cgroup_swap "agent-team-$task.slice" 2048
    cgroup_swap "agent-team-$task-aaaa00${task#T}1.scope" 2048 "agent-team-$task.slice"
  done
  age_by 300
  run_bin -0 team-capacity sample
  age_by 300
  run_bin -0 team-capacity sample
  assert_equal "$(plan_verdict)" '[true,true,9.6,11.5]'
  assert_equal "$(plan_steps)" '["stow","T2",5]'
}

@test "plan: a task stowed since the newest reading, with no live session, is neither named to stow again nor counted" {
  plan_machine
  plan_level 60 minor
  assert_equal "$(plan_steps | grep '"stow"')" '["stow","T3",4]'
  # T3 stows: its sessions are gone from the list and its stack stopped, but the stored readings
  # still hold them until the next capacity step.
  jq -cn '{ts: (now | floor | todate), task: "T3", event: "stowed", machine: "home-pc", worktrees: [],
    roles: ["builder", "planner"], cause: "level"}' >>"$TEAM_HOME/ledger.jsonl"
  jq -c 'map(select(.name | startswith("T3-") | not))' "$STUB_FIXTURES/agents.json" >"$STUB_FIXTURES/agents.json.new"
  mv "$STUB_FIXTURES/agents.json.new" "$STUB_FIXTURES/agents.json"
  # Without T3's 7 GiB, 9 GiB is reserved of 9.6 GiB: within budget, nothing to stop or stow.
  assert_equal "$(plan_verdict)" '[false,false,9.6,9]'
  assert_equal "$(plan_steps | grep -c '"stow"')" 0
  # A session of T3 still live counts it again: a stow that did not stop it.
  live aaaa0031 T3-builder idle
  assert_equal "$(plan_verdict)" '[true,true,9.6,16]'
}

@test "plan: a task with a stow under way is in neither the stow list nor the resume or launch list, and frees what it holds" {
  plan_machine
  plan_level 60 minor
  assert_equal "$(plan_steps | grep '"stow"')" '["stow","T3",4]'
  # T3's stow is under way (team-stow --begin), its sessions still live: it is not named again,
  # and its 4 GiB count as freed, so no other task is stowed in its place.
  plan_event T3 13:00 stowing '{machine: "home-pc", cause: "level", roles: ["builder", "planner"]}'
  assert_equal "$(plan_verdict)" '[true,true,9.6,16]'
  assert_equal "$(plan_steps | grep -c '"stow"')" 0
  # At none every other task with a live worker stows, never T3.
  plan_level 30 none
  assert_equal "$(plan_steps | grep '"stow"')" '["stow","T2",5]
["stow","T1",2.5]'

  # A stowed task whose next stow is under way (relaunched, then stowing again) is not in the
  # resume list, nor one refused for room in the launch list, until the stow ends.
  : >"$TEAM_HOME/ledger.jsonl"
  : >"$TEAM_HOME/level.jsonl"
  plan_task T5 08:00 builder:aaaa0051
  plan_event T5 09:00 stowed '{machine: "home-pc", worktrees: [], roles: ["builder"], cause: "level"}'
  plan_task T6 08:00 builder:aaaa0061
  plan_event T6 10:00 paused '{reason: "no room for session:reviewer", cause: "room", role: "reviewer"}'
  team_reading 8
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '[.resume[].task, .launch[].task]' <<<"$output")" '["T5","T6"]'
  plan_event T5 09:30 launch "{role: \"builder\", session: \"aaaa0052\", worktree: \"$HOME/wt/T5\", toolkits: []}"
  plan_event T5 10:00 stowing '{machine: "home-pc", cause: "level", roles: ["builder"]}'
  plan_event T6 10:30 stowing '{machine: "home-pc", cause: "level", roles: ["builder"]}'
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '[.resume[].task, .launch[].task]' <<<"$output")" '[]'
  # Its stow-failed brings it back to the resume list, with the stowing's roles.
  plan_event T5 10:10 stow-failed '{machine: "home-pc", reason: "the run stopped: checkpoint: failed"}'
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '[.resume[] | [.task, .roles]]' <<<"$output")" '[["T5",["builder"]]]'
}

@test "plan: one over-budget reading is not confirmed, two in a row are, and a level change confirms at once" {
  plan_machine
  plan_level 60 minor
  # The older reading is within minor's budget (T1's builder, the stacks and the room kept for
  # runs, 8.5 GiB): the newer one alone does not count.
  rm "$STATE_DIR/readings.jsonl"
  team_reading 8 "T1 builder aaaa0011 1"
  with_stacks T2:conventioner-2:2 T3:conventioner-3:2
  age_by 300
  over_reading
  assert_equal "$(plan_verdict)" '[true,false,9.6,16]'
  assert_equal "$(plan_steps)" ''
  run_bin -0 team-capacity plan
  assert_equal "$output" "Over budget at minor (30%) in the newest reading only: 16.0 GiB reserved of 9.6 GiB; nothing stops or stows unless the next reading shows it too."

  # A level change after the older reading confirms it at once.
  plan_level 1 minor
  assert_equal "$(plan_verdict)" '[true,true,9.6,16]'
  sed -i '$d' "$TEAM_HOME/level.jsonl"
  assert_equal "$(plan_verdict)" '[true,false,9.6,16]'

  # A second over-budget reading in a row confirms it.
  age_by 300
  over_reading
  assert_equal "$(plan_verdict)" '[true,true,9.6,16]'
  assert_equal "$(plan_steps | head -n 1)" '["stop","T1","reviewer","aaaa0012",1]'
}

@test "plan: the resume list is the tasks stowed, waiting to resume, for the level or a handoff, oldest stow first, each fitting only when its roles' estimates fit" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  local stowed='{machine: "home-pc", worktrees: [], cause: "level"}'
  plan_task T5 08:00 builder:aaaa0051 reviewer:aaaa0052
  plan_event T5 13:00 stowed "$stowed + {roles: [\"builder\", \"reviewer\"]}"
  plan_task T6 08:00 planner:aaaa0061
  plan_event T6 12:00 stowed "$stowed + {roles: [\"planner\"]}"
  # A handoff's stow the resume could not relaunch waits too; one relaunched since, a closed task
  # and a stow with no role to relaunch wait for nothing.
  plan_task T7 08:00 builder:aaaa0071
  plan_event T7 11:00 stowed '{machine: "home-pc", worktrees: [], roles: ["builder"], cause: "handoff"}'
  plan_task T10 08:00 builder:aaaa0101
  plan_event T10 10:00 stowed "$stowed + {roles: []}"
  plan_task T8 08:00 builder:aaaa0081
  plan_event T8 11:00 stowed "$stowed + {roles: [\"builder\"]}"
  plan_event T8 11:30 launch "{role: \"builder\", session: \"aaaa0082\", worktree: \"$HOME/wt/T8\", toolkits: []}"
  plan_task T9 08:00 builder:aaaa0091
  plan_event T9 11:00 stowed "$stowed + {roles: [\"builder\"]}"
  plan_event T9 11:30 closed '{archive: [], returned: [], kept: []}'
  live aaaa0082 T8-builder busy

  # Full leaves 20 GiB, T8's builder uses 17.8 and 1.5 is kept for runs: T7's builder and T6's
  # planner (0.5 GiB each) fit, T5's builder and reviewer (1 GiB) do not.
  team_reading 8 "T8 builder aaaa0082 17.8"
  assert_equal "$(plan_verdict)" '[false,false,20,19.3]'
  assert_equal "$(plan_steps)" '["resume","T7",["builder"],0.5,true]
["resume","T6",["planner"],0.5,true]
["resume","T5",["builder","reviewer"],1,false]'
  run_bin -0 team-capacity plan
  assert_equal "$output" "Within budget at full (90%): 19.3 GiB reserved of 20.0 GiB: nothing to stop or stow.
Stowed, waiting to resume, oldest stow first:
  T7 (builder): needs 0.5 GiB, fits
  T6 (planner): needs 0.5 GiB, fits
  T5 (builder, reviewer): needs 1.0 GiB, does not fit yet"
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.resume | map([.task, .stowed])' <<<"$output")" \
    '[["T7","2026-11-01T11:00:00Z"],["T6","2026-11-01T12:00:00Z"],["T5","2026-11-01T13:00:00Z"]]'

  # With room for all, all fit; at none, none does.
  team_reading 8 "T8 builder aaaa0082 2"
  assert_equal "$(plan_steps)" '["resume","T7",["builder"],0.5,true]
["resume","T6",["planner"],0.5,true]
["resume","T5",["builder","reviewer"],1,true]'
  plan_level 1 none
  assert_equal "$(plan_steps | jq -c '.[0:2] + [.[4]]' | grep resume)" '["resume","T7",false]
["resume","T6",false]
["resume","T5",false]'
}

@test "plan: a stowed task held, or waiting or blocked since its stow, is on hold, with what holds it, until resumed" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  local stowed='{machine: "home-pc", worktrees: [], cause: "level"}'
  # T5 waits on Daniel since its stow; T6 was held before its stow; T7 is blocked since its stow;
  # T8's wait came before its stow (its planner's interview), so nothing holds it.
  plan_task T5 08:00 planner:aaaa0051
  plan_event T5 10:00 stowed "$stowed + {roles: [\"planner\"]}"
  plan_event T5 10:00 paused '{reason: "stowed"}'
  plan_event T5 10:30 waiting '{on: "Daniel", reason: "on hold by Daniel (1500000000000000001)"}'
  plan_task T6 08:00 builder:aaaa0061
  plan_event T6 10:30 held '{reason: "Daniel holds it for the release"}'
  plan_event T6 11:00 stowed "$stowed + {roles: [\"builder\"]}"
  plan_event T6 11:00 paused '{reason: "stowed"}'
  plan_task T7 08:00 builder:aaaa0071
  plan_event T7 12:00 stowed "$stowed + {roles: [\"builder\"]}"
  plan_event T7 12:00 paused '{reason: "stowed"}'
  plan_event T7 12:30 blocked '{reason: "the fixture server is down"}'
  plan_task T8 08:00 planner:aaaa0081
  plan_event T8 12:40 waiting '{on: "Daniel", reason: "interview in <#1563>"}'
  plan_event T8 13:00 stowed "$stowed + {roles: [\"planner\"]}"
  plan_event T8 13:00 paused '{reason: "stowed"}'
  team_reading 8
  run_bin -0 team-capacity plan
  assert_equal "$output" "Within budget at full (90%): 0.0 GiB reserved of 20.0 GiB: nothing to stop or stow.
Stowed, waiting to resume, oldest stow first:
  T5 (planner): needs 0.5 GiB, fits, on hold, not relaunched: waiting on Daniel: on hold by Daniel (1500000000000000001)
  T6 (builder): needs 0.5 GiB, fits, on hold, not relaunched: held: Daniel holds it for the release
  T7 (builder): needs 0.5 GiB, fits, on hold, not relaunched: blocked: the fixture server is down
  T8 (planner): needs 0.5 GiB, fits"
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.resume | map([.task, .hold])' <<<"$output")" \
    '[["T5","waiting on Daniel: on hold by Daniel (1500000000000000001)"],["T6","held: Daniel holds it for the release"],["T7","blocked: the fixture server is down"],["T8",null]]'

  # A resumed lifts each hold; a hold that does not fit says so after its fits words.
  plan_event T5 14:00 resumed
  plan_event T6 14:00 resumed
  plan_level 1 none
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.resume | map([.task, .fits, .hold])' <<<"$output")" \
    '[["T5",false,null],["T6",false,null],["T7",false,"blocked: the fixture server is down"],["T8",false,null]]'
  run_bin -0 team-capacity plan
  assert_contains "$output" "
  T7 (builder): needs 0.5 GiB, does not fit yet, on hold, not relaunched: blocked: the fixture server is down"
}

@test "plan: a launch refused for room and held, or waiting or blocked since its refusal, is on hold, with what holds it" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  local refused='{reason: "team-worker: no room for session:reviewer at minor (30%): 9.3 GiB of 9.6 GiB reserved"}'
  # T5 waits on Daniel since its refusal; T6's wait came before it, so nothing holds T6.
  plan_task T5 08:00 builder:aaaa0051
  plan_event T5 10:00 paused "$refused"
  plan_event T5 10:30 waiting '{on: "Daniel", reason: "on hold by Daniel (1500000000000000001)"}'
  plan_task T6 08:00 builder:aaaa0061
  plan_event T6 10:30 waiting '{on: "Daniel", reason: "the merge"}'
  plan_event T6 11:00 paused "$refused"
  plan_task T7 08:00 planner:aaaa0071
  plan_event T7 11:30 paused '{cause: "limit", role: "builder", reason: "no room for session:builder: the week is at 96%, at its 95% reserve; it resets Thu 09:00"}'
  team_reading 8
  run_bin -0 team-capacity plan
  assert_equal "$output" "Within budget at full (90%): 0.0 GiB reserved of 20.0 GiB: nothing to stop or stow.
Refused for room or for the week, waiting to launch, oldest refusal first:
  T5 (reviewer): needs 0.5 GiB, fits, on hold, not launched: waiting on Daniel: on hold by Daniel (1500000000000000001)
  T6 (reviewer): needs 0.5 GiB, fits
  T7 (builder): needs 0.5 GiB, fits"
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.launch | map([.task, .cause, .hold])' <<<"$output")" \
    '[["T5","room","waiting on Daniel: on hold by Daniel (1500000000000000001)"],["T6","room",null],["T7","limit",null]]'
}

@test "plan: while the cores are full a stowed task and a refused launch of new work do not fit, work in flight's does, and the first line says why" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  plan_task T5 08:00 builder:aaaa0051
  plan_event T5 09:00 stowed '{machine: "home-pc", worktrees: [], cause: "level", roles: ["builder"]}'
  # refused <task> <time> <role>: a launch of the task refused for room.
  refused() {
    plan_event "$1" "$2" paused "{cause: \"room\", role: \"$3\", reason: \"team-worker: no room for session:$3\"}"
  }
  plan_task T6 08:00 builder:aaaa0061
  refused T6 10:00 reviewer
  plan_task T7 08:00 planner:aaaa0071
  refused T7 11:00 builder
  plan_task T8 08:00 builder:aaaa0081
  refused T8 12:00 builder
  # Its first refused role, the one level-launch names, is work in flight.
  plan_task T9 08:00 planner:aaaa0091
  refused T9 13:00 reviewer
  refused T9 13:30 builder
  team_reading 8
  full_cores
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.cpu_load | [.full, .per_core]' <<<"$output")" '[true,2]'
  assert_equal "$(jq -c '[.resume, .launch] | add | map([.task, .fits])' <<<"$output")" \
    '[["T5",false],["T6",true],["T7",false],["T8",true],["T9",true]]'
  assert_equal "$(jq -c '.launch[0] | keys' <<<"$output")" '["cause","fits","hold","needs","refused","roles","task"]'
  run_bin -0 team-capacity plan
  assert_equal "${lines[0]}" "The ${CORES_FULL#the }."
  assert_equal "${lines[1]}" "Within budget at full (90%): 0.0 GiB reserved of 20.0 GiB: nothing to stop or stow."
  assert_contains "$output" "
  T5 (builder): needs 0.5 GiB, does not fit yet"

  load_file '0 6.00 0 1/200 4242'
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '[.resume, .launch] | add | map(.fits) | unique' <<<"$output")" '[true]'
  run_bin -0 team-capacity plan
  assert_equal "${lines[0]}" "Within budget at full (90%): 0.0 GiB reserved of 20.0 GiB: nothing to stop or stow."
}

@test "plan: while the week is held no stowed task and no refused launch fits, and a line says why" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  plan_task T5 08:00 builder:aaaa0051
  plan_event T5 09:00 stowed '{machine: "home-pc", worktrees: [], cause: "level", roles: ["builder"]}'
  plan_task T6 08:00 builder:aaaa0061
  plan_event T6 10:00 paused '{cause: "limit", role: "reviewer", reason: "no room"}'
  team_reading 8
  week_resets_in_3_days
  week_reading 96.4 0 "$RESETS"
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '.week | [.used, .reserve, .held, .error]' <<<"$output")" '[96.4,95,true,null]'
  assert_equal "$(jq -c '[.resume, .launch] | add | map([.task, .fits])' <<<"$output")" \
    '[["T5",false],["T6",false]]'
  run_bin -0 team-capacity plan
  assert_equal "$output" "The week is at 96%, at its 95% reserve; it resets $RESET.
Within budget at full (90%): 0.0 GiB reserved of 20.0 GiB: nothing to stop or stow.
Stowed, waiting to resume, oldest stow first:
  T5 (builder): needs 0.5 GiB, does not fit yet
Refused for room or for the week, waiting to launch, oldest refusal first:
  T6 (reviewer): needs 0.5 GiB, does not fit yet"

  week_reading 94 0 "$RESETS"
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '[.week.held, ([.resume, .launch] | add | map(.fits) | unique)]' <<<"$output")" \
    '[false,[true]]'
  run_bin -0 team-capacity plan
  assert_equal "${lines[0]}" "Within budget at full (90%): 0.0 GiB reserved of 20.0 GiB: nothing to stop or stow."
}

@test "plan: a builder is finished only once a later builder launched in its worktree and a ticket-done, pr or done followed it" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # T1's first builder delivered its ticket and the next ticket's builder launched in its worktree;
  # T2's builder opened its PR and waits for review findings, with no builder after it.
  plan_task T1 10:00 builder:aaaa0010
  plan_event T1 10:30 ticket-done '{ticket: "01", commits: ["abc1234"]}'
  plan_event T1 10:31 launch "{role: \"builder\", session: \"aaaa0011\", worktree: \"$HOME/wt/T1\", toolkits: []}"
  plan_task T2 11:00 builder:aaaa0021
  plan_event T2 11:30 pr '{url: "https://github.com/o/p/pull/1", head: "abc1234"}'
  live aaaa0010 T1-builder idle
  live aaaa0011 T1-builder busy
  live aaaa0021 T2-builder idle
  team_reading 8 "T1 builder aaaa0010 1" "T1 builder aaaa0011 1" "T2 builder aaaa0021 1"
  plan_level 1 none
  assert_equal "$(plan_steps)" '["stop","T1","builder","aaaa0010",1]
["stow","T2",1]
["stow","T1",2.5]'
}

# The walk of <task> turned on <hours> ago, as team-ui logs it, with a message of Daniel's on it
# <note hours> ago when given: plan_walk <task> <hours> [<note hours>]
plan_walk() {
  jq -cn --arg t "$1" --arg ts "$(date -u -d "$2 hours ago" +%FT%TZ)" '{ts: $ts, task: $t, event: "walk", state: "on"}' >>"$TEAM_HOME/ledger.jsonl"
  [[ -z ${3:-} ]] || jq -cn --arg t "$1" --arg ts "$(date -u -d "$3 hours ago" +%FT%TZ)" '{ts: $ts, task: $t, event: "walk-message"}' >>"$TEAM_HOME/ledger.jsonl"
}

@test "plan: a task's walk keeps its stack out of step 2 and stows it after every other task" {
  plan_machine
  plan_walk T3 1
  plan_level 60 minor
  # T3's stack stays up, and T2, the newest of the others, brings the rest under the budget, where
  # with no walk T3, the newest of all, stows first.
  assert_equal "$(plan_steps)" "[\"stop\",\"T1\",\"reviewer\",\"aaaa0012\",1]
[\"stop\",\"T4\",\"planner\",\"aaaa0041\",0.5]
[\"stow\",\"T2\",5]"
}

@test "plan: stopping a session frees its use and what its estimate left over it for runs" {
  plan_machine
  # Sessions estimated at 2 GiB leave 4.5 GiB over their uses, above one test run: T1's reviewer
  # frees its 1 GiB of use and 1 GiB of room, T4's planner its 0.5 and 1.5, a stack its 3 alone,
  # and T3 its 4 of use and the 0.5 of room that was above one test run.
  mkdir -p "$HOME/.config/agent-team"
  echo '{"session_gib": 2}' >"$HOME/.config/agent-team/capacity.json"
  plan_level 60 minor
  assert_equal "$(plan_verdict)" '[true,true,9.6,19]'
  assert_equal "$(plan_steps)" "[\"stop\",\"T1\",\"reviewer\",\"aaaa0012\",2]
[\"stop\",\"T4\",\"planner\",\"aaaa0041\",2]
[\"stop\",\"T3\",\"conventioner-3\",\"$HOME/wt/T3\",3]
[\"stow\",\"T3\",4.5]"
}

@test "plan: at none every task stows, a walk's included and last" {
  plan_machine
  plan_walk T2 1
  plan_level 30 none
  assert_equal "$(plan_steps)" "[\"stop\",\"T1\",\"reviewer\",\"aaaa0012\",1]
[\"stop\",\"T4\",\"planner\",\"aaaa0041\",0.5]
[\"stop\",\"T3\",\"conventioner-3\",\"$HOME/wt/T3\",3]
[\"stow\",\"T3\",4]
[\"stow\",\"T1\",1]
[\"stow\",\"T2\",6.5]"
}

@test "plan: at none a task whose walk is on with only its stack left still stows, which stops that stack" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  plan_task T5 09:00
  plan_walk T5 1
  echo '[]' >"$STUB_FIXTURES/agents.json"
  team_reading 8
  with_stacks T5:conventioner-5:2
  age_by 300
  team_reading 8
  with_stacks T5:conventioner-5:2
  plan_level 30 none
  assert_equal "$(plan_steps)" '["stow","T5",3]'
}

@test "plan: a walk with no message from Daniel for over 4 hours counts for nothing, and one message brings it back" {
  plan_machine
  plan_walk T3 6 5
  plan_level 60 minor
  assert_equal "$(plan_steps | tail -n 2)" "[\"stop\",\"T3\",\"conventioner-3\",\"$HOME/wt/T3\",3]
[\"stow\",\"T3\",4]"
  jq -cn --arg ts "$(date -u -d '1 hour ago' +%FT%TZ)" '{ts: $ts, task: "T3", event: "walk-message"}' >>"$TEAM_HOME/ledger.jsonl"
  assert_equal "$(plan_steps | tail -n 1)" '["stow","T2",5]'
}

@test "plan: two walks stow newest first among themselves, after every other task" {
  plan_machine
  plan_walk T3 1
  plan_walk T2 1
  plan_level 30 none
  assert_equal "$(plan_steps | sed -n 's/^\["stow","\(T[0-9]*\)".*/\1/p' | paste -sd ' ')" "T1 T3 T2"
}

@test "plan: a ticket builder T<n>-builder-NN is a live worker of its task, which stows at none" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # T1's only live session is ticket 02's builder, which no reading holds yet.
  plan_task T1 10:00 builder:aaaa0010
  live aaaa0012 T1-builder-02 busy
  team_reading 8
  plan_level 1 none
  assert_equal "$(plan_steps)" '["stow","T1",0]'
}

@test "plan: with no reading there is no budget and nothing to plan, and an unreadable session list fails it" {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  run_bin -0 team-capacity plan --json
  assert_equal "$(jq -c '[.over, .confirmed, .budget, .stop_sessions, .stop_stacks, .stow, .resume]' <<<"$output")" '[false,false,null,[],[],[],[]]'
  run_bin -0 team-capacity plan
  assert_equal "$output" "No reading of the machine's load, so no budget: nothing to plan."
  # plan never takes a reading.
  [[ ! -e $STATE_DIR/readings.jsonl ]]
  echo 'not json' >"$STUB_FIXTURES/agents.json"
  run_bin -1 --separate-stderr team-capacity plan
  assert_equal "$stderr" "team-capacity: cannot read the live session list (claude agents --json)"
  # With --sessions it reads the list its caller read, never claude's.
  : >"$STUB_CALLS/claude.log"
  echo '[]' >"$BATS_TEST_TMPDIR/sessions.json"
  run_bin -0 team-capacity plan --sessions "$BATS_TEST_TMPDIR/sessions.json"
  assert_equal "$(stub_calls claude)" ""
  run_bin -1 --separate-stderr team-capacity plan --sessions "$STUB_FIXTURES/agents.json"
  assert_equal "$stderr" "team-capacity: $STUB_FIXTURES/agents.json holds no session list (a JSON array, as claude agents --json prints)"
  run_bin -2 team-capacity plan --sessions
  assert_contains "$output" "--sessions takes the file of a session list"
}

@test "plan: made from the lines of the open tasks alone, a closed one that withdrew the default word adding nothing" {
  plan_machine
  # Closed T5 was stowed, and closed T6, opened last, withdrew the word: each has a session live.
  plan_task T5 12:30 builder:aaaa0051
  plan_event T5 12:40 stowed '{machine: "home-pc", worktrees: [], roles: ["builder"], cause: "level"}'
  plan_task T6 13:00 builder:aaaa0061
  plan_event T6 13:10 merge-default-withdrawn '{scope: "conventioner", message: "1564100000000000001", channel: "1562486564871995482"}'
  plan_event T5 13:20 closed '{archive: [], returned: [], kept: []}'
  plan_event T6 13:20 closed '{archive: [], returned: [], kept: []}'
  live aaaa0051 T5-builder idle
  live aaaa0061 T6-builder idle
  plan_level 60 minor
  # No jq is given the whole ledger.
  fails_on_call jq "$TEAM_HOME/ledger.jsonl"
  assert_equal "$(plan_verdict)" '[true,true,9.6,16]'
  assert_equal "$(plan_steps)" "[\"stop\",\"T1\",\"reviewer\",\"aaaa0012\",1]
[\"stop\",\"T4\",\"planner\",\"aaaa0041\",0.5]
[\"stop\",\"T3\",\"conventioner-3\",\"$HOME/wt/T3\",3]
[\"stow\",\"T3\",4]"
}

@test "plan: reads the ledger once, and not at all with --tasks" {
  local sessions=$BATS_TEST_TMPDIR/sessions.json tasks=$BATS_TEST_TMPDIR/tasks.json
  plan_machine
  echo '[]' >"$sessions"
  echo '[]' >"$tasks"
  count_ledger_reads
  run_bin -0 team-capacity plan --sessions "$sessions" --tasks "$tasks"
  assert_equal "$(ledger_reads team-capacity)" 0
  run_bin -0 team-capacity plan
  assert_equal "$(ledger_reads team-capacity)" 1
}

@test "plan: a ledger that cannot be read is named" {
  plan_machine
  chmod a-r "$TEAM_HOME/ledger.jsonl"
  [[ ! -r $TEAM_HOME/ledger.jsonl ]] || skip "this user reads any file"
  run_bin -1 --separate-stderr team-capacity plan
  assert_equal "$output" ""
  assert_equal "$stderr" "team-capacity: could not read $TEAM_HOME/ledger.jsonl"
}

@test "plan: --tasks gives the plan that reading the ledger gives, also with the ledger gone" {
  local sessions=$BATS_TEST_TMPDIR/sessions.json tasks=$BATS_TEST_TMPDIR/tasks.json whole
  plan_machine
  plan_level 60 minor
  cp "$STUB_FIXTURES/agents.json" "$sessions"
  run_bin -0 team-capacity plan --json --sessions "$sessions"
  whole=$output
  assert_equal "$(jq -r '.stow[].task' <<<"$whole")" T3
  jq -L "$REPO_ROOT/bin/lib" --slurpfile contract "$REPO_ROOT/bin/lib/ledger-contract.json" --arg home "$HOME" \
    --slurpfile sessions "$sessions" -nRc \
    'include "ledger"; include "upcast"; $contract[0] as $contract | ledger_events | plan_tasks($sessions[0])' \
    "$TEAM_HOME/ledger.jsonl" >"$tasks"
  run_bin -0 team-capacity plan --json --sessions "$sessions" --tasks "$tasks"
  assert_equal "$output" "$whole"
  rm "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-capacity plan --json --sessions "$sessions" --tasks "$tasks"
  assert_equal "$output" "$whole"
}

@test "plan: --tasks takes a file holding a task list, and only with --sessions" {
  local sessions=$BATS_TEST_TMPDIR/sessions.json tasks=$BATS_TEST_TMPDIR/tasks.json bad
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  echo '[]' >"$sessions"
  echo '[]' >"$tasks"
  run_bin -2 team-capacity plan --tasks "$tasks"
  assert_contains "$output" "--tasks goes with --sessions, whose list the tasks were read against"
  run_bin -2 team-capacity plan --sessions "$sessions" --tasks
  assert_contains "$output" "--tasks takes the file of a task list"
  run_bin -0 team-capacity plan --sessions "$sessions" --tasks "$tasks"
  for bad in '' '{}' 'not json' '[] []'; do
    printf '%s' "$bad" >"$tasks"
    run_bin -1 --separate-stderr team-capacity plan --sessions "$sessions" --tasks "$tasks"
    assert_equal "$stderr" "team-capacity: $tasks holds no task list (a JSON array)"
  done
  run_bin -1 --separate-stderr team-capacity plan --sessions "$sessions" --tasks "$tasks.gone"
  assert_equal "$stderr" "team-capacity: $tasks.gone holds no task list (a JSON array)"
}

# A stored reading, taken now, of a 32 GiB, 12-core machine whose other programs use 8 GiB and
# <others cores> (no CPU read with none given).
cpu_reading() {
  busy_reading ".cpu = $([[ -n ${1:-} ]] && echo "{cpus: 12, seconds: 300, team: 1.5, others: $1}" || echo null)"
}

@test "jobs: the floor of the CPU budget at the recorded level, at least 1, and nproc with no team home, reading or record to size it by" {
  # The sandbox's TEAM_READING_CPUS (12) stands for nproc, which counts without it.
  # shellcheck disable=SC2153 # TEAM_READING_CPUS is the sandbox's, not a misspelt TEAM_READING_PSS
  local nproc=$TEAM_READING_CPUS
  run -0 env -u TEAM_READING_CPUS "$REPO_ROOT/bin/team-capacity" jobs
  assert_equal "$output" "$(nproc)"
  # No reading: nproc's, said only with --verbose.
  run_bin -0 --separate-stderr team-capacity jobs
  assert_equal "$output" "$nproc"
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team-capacity jobs --verbose
  assert_equal "$output" "$nproc"
  assert_equal "$stderr" "team-capacity: $nproc at once, nproc's: no reading of the machine's load"
  # Manual full with no record: 10.8 cores of 12, but the others' 2 and reserve_cores leave 9.
  cpu_reading 2
  run_bin -0 --separate-stderr team-capacity jobs --verbose
  assert_equal "$output" 9
  assert_equal "$stderr" "team-capacity: 9 at once, the floor of manual, full (90%)'s 9 cores"
  # Minor: 3.6 cores, so 3; none: 0 cores, so 1.
  level minor
  run_bin -0 --separate-stderr team-capacity jobs --verbose
  assert_equal "$output" 3
  assert_equal "$stderr" "team-capacity: 3 at once, the floor of manual, minor (30%)'s 3.6 cores"
  level none
  run_bin -0 team-capacity jobs
  assert_equal "$output" 1
  # A newer reading with no CPU leaves the newest with CPU to size it by; with none at all, the
  # share of the machine's cores.
  level minor
  cpu_reading 10
  cpu_reading
  run_bin -0 team-capacity jobs
  assert_equal "$output" 1
  rm "$STATE_DIR/readings.jsonl"
  cpu_reading
  TEAM_READING_CPUS=12 run_bin -0 team-capacity jobs
  assert_equal "$output" 3
  # A malformed record or settings: nproc's, saying why.
  echo 'not a record' >>"$TEAM_HOME/level.jsonl"
  run_bin -0 --separate-stderr team-capacity jobs --verbose
  assert_equal "$output" "$nproc"
  assert_contains "$stderr" "team-capacity: $nproc at once, nproc's: $TEAM_HOME/level.jsonl"
  rm "$TEAM_HOME/level.jsonl"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"minor_share": 2}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 --separate-stderr team-capacity jobs --verbose
  assert_equal "$output" "$nproc"
  assert_contains "$stderr" "team-capacity: $nproc at once, nproc's: $HOME/.config/agent-team/capacity.json"
  rm "$HOME/.config/agent-team/capacity.json"
  # No team home: nproc's, never the team home's refusal.
  run -0 --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/team-capacity" jobs --verbose
  assert_equal "$output" "$nproc"
  assert_equal "$stderr" "team-capacity: $nproc at once, nproc's: no team home"
  run_bin -2 team-capacity jobs --json
  assert_contains "$output" "unexpected argument '--json'"
}

@test "jobs: with base_cores set, the floor of what the workers are held to by the stored allowance record" {
  # Spec decision 4's example on 12 cores: base 4, ceiling 9, containers 1, the coordinator's side
  # 0.5, so the workers have 7.5 cores with allowance and 2.5 without.
  echo '{"base_cores": 4, "ceiling_cores": 9}' >"$(mkdir -p "$HOME/.config/agent-team" && echo "$_")/capacity.json"
  cpu_reading 2
  allowance_record 3 0 '{}' '.burst = {on: true, containers: 1, side: 0.5}'
  run_bin -0 --separate-stderr team-capacity jobs --verbose
  assert_equal "$output" 7
  assert_equal "$stderr" "team-capacity: 7 at once, the floor of the workers' 7.5 cores, manual, full, with the CPU allowance"
  allowance_record 0 0 '{}' '.burst = {on: false, containers: 1, side: 0.5}'
  run_bin -0 --separate-stderr team-capacity jobs --verbose
  assert_equal "$output" 2
  assert_equal "$stderr" "team-capacity: 2 at once, the floor of the workers' 2.5 cores, manual, full, the CPU allowance spent"
  # The host's limit holds the workers to the base with allowance left.
  allowance_record 3 0 '{}' '.limited = 100 | .burst = {on: true, containers: 1, side: 0.5}'
  run_bin -0 --separate-stderr team-capacity jobs --verbose
  assert_equal "$stderr" "team-capacity: 2 at once, the floor of the workers' 2.5 cores, manual, full, while the host limits this machine"
}

# pressure <system>: what memory_pressure prints on a machine whose uname says <system>, which is
# replaced once the library is sourced.
pressure() {
  env TEAM_HOME="$TEAM_HOME" bash -c 'source "$1/bin/lib/team.sh" && source "$TEAM_LIB/reading.sh" || exit
    uname() { echo "$system"; }; system=$2; memory_pressure' _ "$REPO_ROOT" "$1"
}

# psi <file> <some avg10> <full avg10>: the pressure stall file, as the kernel writes one.
psi() {
  mkdir -p "${1%/*}"
  printf 'some avg10=%s avg60=0.00 avg300=0.00 total=1\nfull avg10=%s avg60=0.00 avg300=0.00 total=1\n' "$2" "$3" >"$1"
}

@test "memory_pressure on Linux is the machine's and the team slice's pressure, the higher of the two" {
  unset TEAM_PRESSURE
  local machine=$TEAM_CGROUP_ROOT/proc/pressure/memory
  local slice
  slice=$TEAM_CGROUP_ROOT/sys/fs/cgroup$(user_cgroup agent-team.slice agent)/memory.pressure
  local row some full slice_some slice_full want
  for row in '0.00 0.00 0.00 0.00 normal 0.00' '9.99 0.00 0.00 0.00 normal 0.00' \
    '10.00 0.00 0.00 0.00 warn 0.00' '50.00 9.99 0.00 0.00 warn 9.99' \
    '50.00 10.00 0.00 0.00 critical 10.00' '0.00 0.00 20.00 12.50 critical 12.50' \
    '30.00 20.00 0.00 5.00 critical 20.00' '0.00 0.00 11.00 2.00 warn 2.00'; do
    read -r some full slice_some slice_full want <<<"$row"
    psi "$machine" "$some" "$full"
    psi "$slice" "$slice_some" "$slice_full"
    run -0 pressure Linux
    assert_equal "$row: $output" "$row: $want"
  done
  rm "$machine"
  psi "$slice" 11.00 2.00
  run -0 pressure Linux
  assert_equal "$output" "warn 2.00"
  # A signal that cannot be read, or prints something else, is normal.
  rm "$slice"
  run -0 pressure Linux
  assert_equal "$output" "normal 0"
  mkdir -p "$machine"
  echo 'full of avg10=99' >"$slice"
  run -0 pressure Linux
  assert_equal "$output" "normal 0"
}


@test "memory_pressure on macOS is the kernel's level, and normal when it cannot be read" {
  unset TEAM_PRESSURE
  stub_command sysctl
  stub_script sysctl <<'EOF'
[[ $* == '-n kern.memorystatus_vm_pressure_level' ]] || { echo "sysctl stub: unplanned call: $*" >&2; exit 127; }
cat "$STUB_FIXTURES/level"
EOF
  local row level want
  for row in '1 normal 1' '2 warn 2' '4 critical 4' '3 normal 0' 'nonsense normal 0'; do
    read -r level want <<<"$row"
    echo "$level" >"$STUB_FIXTURES/level"
    run -0 pressure Darwin
    assert_equal "$row: $output" "$row: $want"
  done
  rm "$STUB_FIXTURES/level"
  run -0 --separate-stderr pressure Darwin
  assert_equal "$output" "normal 0"
  assert_equal "$stderr" ""
}

@test "TEAM_PRESSURE stands for the signal on either system, with the figure after its word" {
  psi "$TEAM_CGROUP_ROOT/proc/pressure/memory" 90.00 90.00
  local row system word want
  for system in Linux Darwin; do
    for row in 'critical 34.5:critical 34.5' 'critical:critical 4' 'warn:warn 2' 'normal:normal 1' \
      'warn 7:warn 7' 'bogus 3:normal 0'; do
      word=${row%%:*} want=${row#*:}
      echo "$word" >"$TEAM_PRESSURE"
      run -0 pressure "$system"
      assert_equal "$system $row: $output" "$system $row: $want"
    done
    rm "$TEAM_PRESSURE"
    run -0 pressure "$system"
    assert_equal "$output" "normal 0"
  done
}

@test "admit --entry: under critical memory pressure no waiter is admitted, and under warn one run at a time" {
  pass_machine
  local first
  run_waiter aaaaaaaaaaaa test:tests-run 20
  first=$RUN_FD
  run_waiter bbbbbbbbbbbb test:tests-run 10
  echo 'critical 34.5' >"$TEAM_PRESSURE"
  ask 75 aaaaaaaaaaaa
  assert_equal "$stderr" "no room for test:tests-run: the machine is under critical memory pressure, so no run starts; room comes when it eases"
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","waiting",null],["bbbbbbbbbbbb","waiting",null]]'

  echo 'warn 12' >"$TEAM_PRESSURE"
  rm "$STATE_DIR/runs/pass"
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" "no room for test:tests-run yet: it waits behind run aaaaaaaaaaaa (test:tests-run)"
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","admitted",1.5],["bbbbbbbbbbbb","waiting",null]]'
  rm "$STATE_DIR/runs/pass"
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" "no room for test:tests-run: the machine is under memory pressure (warn), so runs go one at a time, and run aaaaaaaaaaaa is running"

  # The first is gone: the second is the one run.
  exec {first}>&-
  rm "$STATE_DIR/runs/pass"
  ask 0 bbbbbbbbbbbb
  assert_equal "$(entry_states)" '[["bbbbbbbbbbbb","admitted",1.5]]'
}

@test "admit --entry: under warn an exclusive waiter that fits is held for its own asking, and nobody behind it is admitted" {
  pass_machine
  cost heavy:tests-run 10240 10240 10240 10240 10240
  echo warn >"$TEAM_PRESSURE"
  run_waiter aaaaaaaaaaaa heavy:tests-run 20
  run_waiter bbbbbbbbbbbb test:tests-run 10
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" "no room for test:tests-run yet: it waits behind run aaaaaaaaaaaa (heavy:tests-run)"
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","waiting",null],["bbbbbbbbbbbb","waiting",null]]'
  assert_equal "$(jq -r '.reasons.aaaaaaaaaaaa' "$STATE_DIR/runs/pass")" "heavy:tests-run fits, and is admitted at its own asking"
  ask 0 aaaaaaaaaaaa
  assert_equal "$(entry_states)" '[["aaaaaaaaaaaa","admitted",11],["bbbbbbbbbbbb","waiting",null]]'
}

# live_run <id> <estimate GiB> <use GiB> <peak GiB> [<seconds since admitted>]: an admitted test
# run.
live_run() {
  run_entry "$1" test:tests-run "$$" 0
  run_change "$1" ".estimate_bytes = $2 * \$gib | .admitted = (now - ${5:-0} | floor | todate)"
  run_uses "$1" "$3" "$4"
}

# last_relief: [id, pressure] of the relief file.
last_relief() {
  jq -c '[.id, .pressure]' "$STATE_DIR/runs/relief"
}

# relief_age <seconds>: the relief file's decision made that long ago.
relief_age() {
  jq -c ".at = (now - $1 | floor | todate)" "$STATE_DIR/runs/relief" >"$STATE_DIR/runs/relief.new"
  mv "$STATE_DIR/runs/relief.new" "$STATE_DIR/runs/relief"
}

OVER="the machine is under critical memory pressure and this run is"
LAST="the machine is under critical memory pressure and it was the last admitted"

@test "relieve names the run furthest over its estimate, logs it, and names nobody new for 10 seconds" {
  echo 'critical 40' >"$TEAM_PRESSURE"
  live_run aaaaaaaaaaaa 1 1 2
  live_run bbbbbbbbbbbb 1 1 3 60
  live_run cccccccccccc 4 1 1
  run_bin -0 team-capacity relieve
  assert_equal "$output" "bbbbbbbbbbbb $OVER 2.0 GiB over its estimate of 1.0 GiB"
  assert_equal "$(jq -c '[.id, .why, .pressure]' "$STATE_DIR/runs/relief")" \
    "[\"bbbbbbbbbbbb\",\"$OVER 2.0 GiB over its estimate of 1.0 GiB\",40]"
  assert_regex "$(cat "$STATE_DIR/runs/relief.log")" \
    "^[0-9-]+T[0-9:]+Z bbbbbbbbbbbb test:tests-run T7 $OVER 2.0 GiB over its estimate of 1.0 GiB\$"

  run_bin -0 team-capacity relieve
  assert_equal "$output" "bbbbbbbbbbbb $OVER 2.0 GiB over its estimate of 1.0 GiB"
  assert_equal "$(wc -l <"$STATE_DIR/runs/relief.log")" 1
}

@test "relieve with no run over its estimate names the one admitted last, and keeps relief.log to 200 lines" {
  echo 'critical 40' >"$TEAM_PRESSURE"
  live_run aaaaaaaaaaaa 4 1 1
  live_run bbbbbbbbbbbb 4 1 1 30
  seq 200 >"$STATE_DIR/runs/relief.log"
  run_bin -0 team-capacity relieve
  assert_equal "$output" "aaaaaaaaaaaa $LAST"
  assert_equal "$(wc -l <"$STATE_DIR/runs/relief.log")" 200
  assert_equal "$(head -n 1 "$STATE_DIR/runs/relief.log")" 2
  assert_regex "$(tail -n 1 "$STATE_DIR/runs/relief.log")" " aaaaaaaaaaaa test:tests-run T7 $LAST\$"
}

@test "relieve names nobody while the pressure falls, and the next run when it does not" {
  local first
  live_run aaaaaaaaaaaa 1 1 3
  first=$RUN_FD
  live_run bbbbbbbbbbbb 1 1 2
  echo 'critical 40' >"$TEAM_PRESSURE"
  run_bin -0 team-capacity relieve
  assert_equal "$(last_relief)" '["aaaaaaaaaaaa",40]'
  # The named run stops.
  exec {first}>&-

  echo 'critical 30' >"$TEAM_PRESSURE"
  relief_age 10
  run_bin -0 team-capacity relieve
  assert_equal "$output" ''
  assert_equal "$(last_relief)" '[null,30]'
  assert_equal "$(wc -l <"$STATE_DIR/runs/relief.log")" 1

  relief_age 10
  run_bin -0 team-capacity relieve
  assert_contains "$output" "bbbbbbbbbbbb $OVER"
  assert_equal "$(last_relief)" '["bbbbbbbbbbbb",30]'

  echo 'critical 35' >"$TEAM_PRESSURE"
  relief_age 10
  run_bin -0 team-capacity relieve
  assert_contains "$output" "bbbbbbbbbbbb $OVER"
  assert_equal "$(last_relief)" '["bbbbbbbbbbbb",35]'
}

@test "relieve compares nothing with the figure of an old episode's relief" {
  live_run aaaaaaaaaaaa 1 1 3
  echo 'critical 40' >"$TEAM_PRESSURE"
  run_bin -0 team-capacity relieve
  relief_age 3600
  echo 'critical 12' >"$TEAM_PRESSURE"
  run_bin -0 team-capacity relieve
  assert_contains "$output" "aaaaaaaaaaaa $OVER"
  assert_equal "$(last_relief)" '["aaaaaaaaaaaa",12]'
}

@test "relieve reads no settings file, reading or level, and does nothing with no run to name or no critical pressure" {
  mkdir -p "$HOME/.config/agent-team"
  echo 'not json' >"$HOME/.config/agent-team/capacity.json"
  echo 'critical 40' >"$TEAM_PRESSURE"
  run_waiter cccccccccccc test:tests-run 5
  run_bin -0 team-capacity relieve
  assert_equal "$output" ''
  [[ ! -e $STATE_DIR/runs/relief && ! -e $STATE_DIR/runs/relief.log ]]

  live_run aaaaaaaaaaaa 1 1 2
  echo 'warn 40' >"$TEAM_PRESSURE"
  run_bin -0 team-capacity relieve
  assert_equal "$output" ''
  [[ ! -e $STATE_DIR/runs/relief ]]

  echo 'critical 40' >"$TEAM_PRESSURE"
  run_bin -0 team-capacity relieve
  assert_contains "$output" "aaaaaaaaaaaa $OVER 1.0 GiB"
}

@test "the laptop's worked example: seven sessions using 2.0 GiB and one admission leave room for four more builders, not a fifth" {
  # The laptop's reading of 2026-12-21 04:16, at a budget of 6.2 GiB. Under the old rule it reserved
  # 4.1 GiB (sessions' use 2.0, 1.7 more for their spikes, one admission of 0.5, each rounded), so
  # of the 2.1 left one more builder, at 1.9 GiB, fitted. Every role now on its seed, 4.0 GiB is
  # reserved.
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  team_reading 8
  run_bin -0 team-capacity admit --kind session:builder --task T8
  team_reading 21.8 "T1 builder a1 0.25" "T2 builder b2 0.25" "T3 builder c3 0.25" "T4 builder d4 0.25" \
    "T5 builder e5 0.25" "T6 builder f6 0.25" "T7 builder g7 0.5"
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c --argjson gib "$GIB" '.room.budget_bytes / $gib | . * 10 | round / 10' <<<"$output")" '6.2'
  assert_equal "$(reserved_split)" '{"bytes":4,"sessions_use":2,"runs":1.5,"admissions":0.5,"stacks":0,"gates":0}'
  run_bin -0 team-capacity status --json
  assert_equal "$(jq -c --argjson gib "$GIB" '.reserved.items[] | select(.part == "runs") | [.kind, .task, .name, .bytes / $gib]' <<<"$output")" \
    '["room",null,"kept for runs",1.5]'
  run_bin -0 team-level status
  assert_contains "$output" \
    "reserved 4.0 GiB: sessions' use 2.0 GiB, runs 1.5 GiB, admissions 0.5 GiB, stacks 0.0 GiB, gates 0.0 GiB"
  local task
  for task in T11 T12 T13 T14; do
    run_bin -0 team-capacity admit --kind session:builder --task "$task"
  done
  run_bin -75 --separate-stderr team-capacity admit --kind session:builder --task T15
  assert_equal "$stderr" "no room for session:builder at full (90%): 6.0 GiB of 6.2 GiB reserved, a builder needs 0.5 GiB; room comes when the team's work shrinks or the level rises"
}

@test "with memory_gib the coordinator's side, its two sessions' trees and teamd, counts in the reserved memory, at least 2 GiB of it" {
  sample_machine
  proc 300 99 1024 10 "$TEAM_HOME"
  proc 310 300 512 1 "$TEAM_HOME"
  proc 400 99 512 10 "$TEAM_HOME"
  sessions "c0000001 coordinator 300" "a0000001 assistant 400"
  cgroup_memory agent-team-teamd.service 100 0
  run_bin -0 team-capacity sample
  coordinator_side() { reserved_items | grep '"coordinator"' || true; }
  # With no memory_gib nothing is reserved for it, and status has no memory line.
  assert_equal "$(coordinator_side)" ""
  assert_equal "$(reserved_split | jq 'has("coordinator")')" false
  assert_equal "$(reserved_split | jq .bytes)" 2.04
  run_bin -0 team-capacity status
  assert_equal "$(grep -c '^memory: ' <<<"$output")" 0
  echo '{"memory_gib": 16}' >"$HOME/.config/agent-team/capacity.json"
  # 1536 MiB of the coordinator's tree, 512 of the assistant's and 100 of teamd's unit.
  assert_equal "$(coordinator_side)" '["coordinator","coordinator",null,2.1]'
  assert_equal "$(reserved_split | jq .coordinator)" 2.1
  run_bin -0 team-level status
  assert_contains "$output" "coordinator's side 2.1 GiB"
  run_bin -0 team-capacity status
  # The line counts every reservation: the 2.04 GiB from before and the coordinator's side's 2.1.
  assert_contains "$output" "memory: 4.1 GiB reserved of a budget of 16.0 GiB"
  # Under 2 GiB, and unread (a stored reading with no figure), it still holds 2 GiB.
  team_reading 0
  assert_equal "$(coordinator_side)" '["coordinator","coordinator",null,2]'
}

@test "admit --entry: what the coordinator's side holds comes off the memory left for runs, teamd and a tree outside the team's paths too" {
  sample_machine
  proc 300 99 3072 10 "$TEAM_HOME"
  sessions "c0000001 coordinator 300"
  cgroup_memory agent-team-teamd.service 100 0
  printf 'MemTotal: 33554432 kB\nMemFree: 1 kB\nMemAvailable: 31457280 kB\n' >"$TEAM_MEMINFO"
  echo '{"memory_gib": 16}' >"$HOME/.config/agent-team/capacity.json"
  level full
  cost test:big 20480 20480 20480 20480 20480
  run_waiter aaaaaaaaaaaa test:big 5
  # The budget left for runs, in tenths of a GiB, by a new reading and a new pass.
  left() {
    # A sample within a minute of the last takes no new reading.
    age_by 61
    run_bin -0 team-capacity sample
    rm -f "${STATE_DIR:?}/runs/pass"
    ask 75 aaaaaaaaaaaa
    [[ $stderr =~ budget:\ ([0-9]+)\.([0-9])\ GiB ]] || return 1
    echo "${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
  }
  local before more_teamd outside
  before=$(left)
  cgroup_memory agent-team-teamd.service 1124 0
  more_teamd=$(left)
  assert_equal $((before - more_teamd)) 10
  proc 400 99 1024 10 /srv/elsewhere
  sessions "c0000001 coordinator 300" "a0000001 assistant 400"
  outside=$(left)
  assert_equal $((more_teamd - outside)) 10
}

@test "plan: with memory_gib a team at level none with nothing to stop or stow is within budget, its coordinator's side not held against a budget of nothing" {
  mkdir -p "$HOME/.config/agent-team"
  echo '{"memory_gib": 16}' >"$HOME/.config/agent-team/capacity.json"
  team_reading 8
  level none
  run_bin -0 team-capacity plan
  assert_equal "$output" "Within budget at none (0%): 0.0 GiB reserved of 0.0 GiB: nothing to stop or stow."
}

# The workers' slice's cgroup under the sandbox's cgroup root.
workers_slice() {
  echo "$TEAM_CGROUP_ROOT/sys/fs/cgroup/user.slice/user-$UID.slice/user@$UID.service/agent.slice/agent-team.slice"
}

# A cgroup's CPU counter, in CPU seconds: cgroup_cpu <directory> <seconds>
cgroup_cpu() {
  mkdir -p "$1"
  printf 'usage_usec %s\nuser_usec 0\n' "$(($2 * 1000000))" >"$1/cpu.stat"
}

# A machine with a base of 4 cores, a ceiling of 8 and an allowance of 5 core-hours, <more> settings
# merged over them: allowance_machine [<json>]
allowance_machine() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  mkdir -p "$HOME/.config/agent-team"
  jq -cn --argjson more "${1:-{\}}" '{base_cores: 4, ceiling_cores: 8, allowance_core_hours: 5} + $more' \
    >"$HOME/.config/agent-team/capacity.json"
  # The reading that says what to count, so status takes none between a record and its look.
  run_bin -0 --separate-stderr team-capacity sample
}

# A reading taken again, which one of the last minute would answer for.
resample() {
  rm "$STATE_DIR/readings.jsonl"
  run_bin -0 --separate-stderr team-capacity sample
}

# The allowance's record, taken <seconds> ago: allowance_record <left> <seconds> <counters json>
# [<filter>]
allowance_record() {
  mkdir -p "$HOME/.local/state/agent-team/level"
  jq -cn --argjson left "$1" --argjson ago "$2" --argjson counters "$3" \
    "{schema: \"allowance/1\", at: (now - \$ago | floor | todate), left: \$left, shrink: 1, limited: null, burst: null,
      counters: \$counters} | ${4:-.}" >"$HOME/.local/state/agent-team/level/allowance.json"
}

@test "status: an hour at 6 cores against a base of 4 takes 2 core-hours of the allowance" {
  allowance_machine
  cgroup_cpu "$(workers_slice)" 22600
  allowance_record 5 3600 '{"workers": 1000}'
  assert_left 3
}

@test "status: the allowance fills at the base, never over what it may hold" {
  allowance_machine
  cgroup_cpu "$(workers_slice)" 11800
  allowance_record 1 3600 '{"workers": 1000}'
  assert_left 2
  allowance_record 4.5 3600 '{"workers": 1000}'
  assert_left 5
}

@test "status: use never takes the allowance under a tenth of it, or one interval's overrun" {
  allowance_machine
  cgroup_cpu "$(workers_slice)" 100000
  allowance_record 0 300 '{"workers": 0}'
  assert_left -0.5
  allowance_machine '{"ceiling_cores": 8, "base_cores": 2, "allowance_core_hours": 2}'
  allowance_record 0 300 '{"workers": 0}' '.shrink = 0.25'
  assert_left -0.5
  jq -e '.allowance.of == 0.5' <<<"$output" >/dev/null
}

@test "status: a counter that fell counts whole, a new one counts and one gone is skipped" {
  allowance_machine
  cgroup_cpu "$(workers_slice)" 3600
  allowance_record 3 0 '{"workers": 7200, "teamd": 500}'
  assert_left 2
}

@test "status: a record from ahead of the clock counts as no time" {
  allowance_machine
  cgroup_cpu "$(workers_slice)" 3600
  allowance_record 3 -7200 '{"workers": 0}'
  assert_left 2
}

@test "status: ten hours with the machine off refill the allowance" {
  allowance_machine
  cgroup_cpu "$(workers_slice)" 100
  allowance_record 0 36000 '{"workers": 50000}'
  assert_left 5
}

@test "status: with no record, or one cut off, the allowance starts at half" {
  allowance_machine
  cgroup_cpu "$(workers_slice)" 3600
  assert_left 2.5
  echo '{"schema":"allowance/1","left":4' >"$(mkdir -p "$HOME/.local/state/agent-team/level" && echo "$_")/allowance.json"
  assert_left 2.5
  assert_contains "$stderr" "unreadable"
  run_bin -0 --separate-stderr team-capacity status
  assert_contains "$output" "allowance: 2.5 of 5 core-hours left above a base of 4 cores"
}

# A running stub container's process <pid> in the control group <path>: container <name> <pid>
# <path>
container() {
  docker_state containers 'map(if .Name == "/" + $name then .State.Pid = $pid else . end)' \
    --arg name "$1" --argjson pid "$2"
  proc "$2" 1 1 0 - "$3"
}

@test "status: the team's and its gate's containers count by their own control groups, a new one and one gone too" {
  load_docker
  docker_stub
  container conventioner-2-backend-1 501 /system.slice/docker-aaa.scope
  container nmtest-1895520-frontend-1 502 /user.slice/docker-bbb.scope
  cgroup_cpu "$TEAM_CGROUP_ROOT/sys/fs/cgroup/system.slice/docker-aaa.scope" 3600
  cgroup_cpu "$TEAM_CGROUP_ROOT/sys/fs/cgroup/user.slice/docker-bbb.scope" 4600
  cgroup_cpu "$(workers_slice)" 0
  allowance_machine
  allowance_record 3 0 '{"workers": 0, "container:/user.slice/docker-bbb.scope": 1000,
                         "container:/system.slice/docker-gone.scope": 9999}'
  assert_left 1
  jq -e '.allowance | .record.counters | keys == ["container:/system.slice/docker-aaa.scope",
    "container:/user.slice/docker-bbb.scope", "workers"]' <<<"$output" >/dev/null
}

# The counter of <unit>, in <slice> when it is a service, at <seconds>: unit_cpu <unit> <seconds>
# [<slice>]
unit_cpu() {
  local path
  path=$(user_cgroup "$1" ${3:+"$3"})
  unit "$1" "ControlGroup=$path"
  cgroup_cpu "$TEAM_CGROUP_ROOT/sys/fs/cgroup$path" "$2"
}

# The coordinator, with a child, and the assistant, at 3600, 1800 and 900 CPU seconds, the
# coordinator's in the control group <path> when given.
coordinator_side_processes() {
  proc 300 99 10 3600 "$TEAM_HOME" "${1:-}"
  proc 310 300 10 1800 "$TEAM_HOME" "${1:-}"
  proc 400 99 10 900 "$TEAM_HOME"
  sessions "c0000001 coordinator 300" "a0000001 assistant 400"
}

@test "status: teamd's unit and the coordinator's and assistant's process trees count" {
  coordinator_side_processes
  unit_cpu agent-team-teamd.service 900
  allowance_machine
  allowance_record 3 0 '{"workers": 0, "teamd": 0, "proc:300": 0, "proc:310": 0, "proc:400": 0}'
  assert_left 1
}

@test "status: the lead slice's counter takes the place of its processes' and teamd's" {
  coordinator_side_processes "$(user_cgroup agent-team-c0000001.scope agent-lead.slice)"
  unit_cpu agent-lead.slice 6300
  unit_cpu agent-team-teamd.service 900 agent-lead.slice
  allowance_machine
  allowance_record 3 0 '{"workers": 0, "lead": 0, "proc:400": 0}'
  assert_left 1
  # No teamd's, and none of the two processes the slice holds; workers, unread here, stays.
  jq -e '.allowance.record.counters | keys == ["lead", "proc:400", "workers"]' <<<"$output" >/dev/null
}

# The CPU so far that the sampler of the run <id> last wrote: run_cpu <id> <seconds>
run_cpu() {
  echo "1 1 $(($2 * 100))" >"$STATE_DIR/runs/$1/use"
}

# The cost line of the run <id>: run_cost <id> <cpu seconds> [<seconds ago>]
run_cost() {
  jq -cn --arg run "$1" --argjson cpu "$2" --argjson ago "${3:-0}" '{at: (now - $ago | floor | todate), kind: "test:x",
    peak_bytes: 1, cpu_seconds: $cpu, seconds: 60, measure: "footprint", run: $run}' >>"$STATE_DIR/costs.jsonl"
}

@test "status on macOS: a run over three looks is charged as it goes, and its whole use once" {
  as_macos
  allowance_machine
  allowance_record 5 0 '{}'
  run_entry r1 test:x 4242 100
  run_cpu r1 3600
  assert_charged 1
  run_cpu r1 7200
  assert_charged 1
  # It ends, and its cost line holds the whole; r2 came and went between two looks, and r0 ended
  # before the record.
  exec {RUN_FD}>&-
  run_cost r1 9000
  run_cost r2 3600
  run_cost r0 3600 3600
  assert_charged 1.5
  assert_charged 0
}

@test "status on macOS: teamd's tree and the team's processes outside runs count, a run's and another program's not" {
  as_macos
  stub_script launchctl <<<'printf "\tpid = 900\n"'
  proc 900 1 10 1800 /
  proc 910 900 10 1800 /
  proc 500 1 10 3600 "$TEAM_HOME"
  proc 600 1 10 7200 /
  run_entry r1 test:x 4242 100
  proc 4242 1 10 7200 "$TEAM_HOME"
  allowance_machine
  allowance_record 5 0 '{}'
  assert_left 3
}

@test "status on macOS: the containers' CPU counts for the time since the last look that the machine was on" {
  load_docker
  docker_stub
  as_macos # after docker_stub, whose uname says Linux
  docker_state stats 'map(.CPUPerc = (if .Name == "conventioner-2-mongodb-1" then "600.00%" else "0.00%" end))'
  allowance_machine
  allowance_record 3 600 '{}'
  assert_left 2.667
  # The machine up for only the last minute of the 400 seconds since the record.
  export TEAM_BOOT_TIME=$((EPOCHSECONDS - 60))
  allowance_record 1 400 '{}'
  assert_left 1.344
}

@test "status on macOS: a session list or teamd's pid that did not answer charges nothing twice" {
  as_macos
  stub_script launchctl <<<'printf "\tpid = 900\n"'
  proc 900 1 10 1800 /
  coordinator_side_processes
  allowance_machine
  allowance_record 5 0 '{}'
  assert_left 2.75
  jq -c .allowance.record <<<"$output" >"$HOME/.local/state/agent-team/level/allowance.json"
  cp "$STUB_FIXTURES/agents.json" "$BATS_TEST_TMPDIR/agents.json"
  echo 'not json' >"$STUB_FIXTURES/agents.json"
  stub_script launchctl <<<'exit 1'
  resample
  assert_charged 0
  cp "$BATS_TEST_TMPDIR/agents.json" "$STUB_FIXTURES/agents.json"
  stub_script launchctl <<<'printf "\tpid = 900\n"'
  resample
  assert_charged 0
}

@test "status on macOS: a session list without the coordinator charges nothing twice" {
  local record="$HOME/.local/state/agent-team/level/allowance.json"
  as_macos
  stub_script launchctl <<<'printf "\tpid = 900\n"'
  proc 900 1 10 1800 /
  coordinator_side_processes
  proc 500 99 10 900 "$TEAM_HOME"
  allowance_machine
  allowance_record 5 0 '{}'
  assert_left 2.5
  jq -c .allowance.record <<<"$output" >"$record"
  cp "$STUB_FIXTURES/agents.json" "$BATS_TEST_TMPDIR/agents.json"
  # A daemon just restarting answers with a list that holds none.
  echo '[]' >"$STUB_FIXTURES/agents.json"
  resample
  # A team process stays one: it is not carried over to the coordinator's side.
  jq -e '.worker_procs == ["proc:500"]' "$STATE_DIR/counted.json" >/dev/null
  assert_charged 0
  jq -c .allowance.record <<<"$output" >"$record"
  cp "$BATS_TEST_TMPDIR/agents.json" "$STUB_FIXTURES/agents.json"
  resample
  assert_charged 0
}

@test "status: a session list without the coordinator charges nothing twice where no slice counts them" {
  local record="$HOME/.local/state/agent-team/level/allowance.json"
  coordinator_side_processes
  unit_cpu agent-team.slice 0
  allowance_machine
  allowance_record 5 0 '{}'
  assert_left 3.25
  jq -c .allowance.record <<<"$output" >"$record"
  cp "$STUB_FIXTURES/agents.json" "$BATS_TEST_TMPDIR/agents.json"
  # A daemon just restarting answers with a list that holds none.
  echo '[]' >"$STUB_FIXTURES/agents.json"
  resample
  assert_charged 0
  jq -c .allowance.record <<<"$output" >"$record"
  cp "$BATS_TEST_TMPDIR/agents.json" "$STUB_FIXTURES/agents.json"
  resample
  assert_charged 0
}

@test "status on macOS: a process that outlives its run is charged only from where the run left it" {
  as_macos
  allowance_machine
  allowance_record 5 0 '{}'
  run_entry r1 test:x 4242 100
  proc 4242 1 10 100 "$TEAM_HOME"
  proc 4243 4242 10 3600 "$TEAM_HOME"
  run_cpu r1 3700
  resample
  assert_charged 1.028
  exec {RUN_FD}>&-
  run_cost r1 3700
  : >"$TEAM_READING_PROCS"
  proc 4243 1 10 5400 "$TEAM_HOME"
  resample
  assert_charged 0.5
}

@test "status: at level minor the allowance fills at the minor share of a machine whose base is over it" {
  allowance_machine
  jq -cn '{ts: (now | floor | todate), mode: "manual", level: "minor", by: "Daniel", machine: "home-pc"}' \
    >>"$TEAM_HOME/level.jsonl"
  # 0.3 of the 12 cores is 3.6, under the base of 4.
  allowance_record 0 3600 '{}'
  assert_left 3.6
}

@test "status on macOS: the containers' CPU stands for 10 minutes at most, and Docker hung keeps it" {
  load_docker
  docker_stub
  as_macos # after docker_stub, whose uname says Linux
  docker_state stats 'map(.CPUPerc = (if .Name == "conventioner-2-mongodb-1" then "600.00%" else "0.00%" end))'
  allowance_machine
  # Asleep for 8 hours: 10 minutes of the containers' 6 cores, against 8 hours of the base.
  allowance_record 0 28800 '{}'
  assert_left 5
  docker_down
  resample
  allowance_record 3 600 '{}'
  assert_left 2.667
}

@test "status: a counter that cannot be read is named" {
  load_docker
  docker_stub
  container conventioner-2-backend-1 501 \
    /system.slice/docker-0123456789abcdef0123456789abcdef.scope
  cgroup_cpu "$TEAM_CGROUP_ROOT/sys/fs/cgroup/system.slice/docker-0123456789abcdef0123456789abcdef.scope" 60
  cgroup_cpu "$(workers_slice)" 0
  allowance_machine
  rm -r "${TEAM_CGROUP_ROOT:?}/sys/fs/cgroup/system.slice/docker-0123456789abcdef0123456789abcdef.scope"
  run_bin -0 --separate-stderr team-capacity status
  assert_contains "$output" "; could not read the counters of container docker-0123456789ab.scope"
}

@test "status: the limit goes to the base at no allowance left, and to the ceiling again only from a twentieth of it" {
  allowance_machine
  cgroup_cpu "$(workers_slice)" 0
  # A record from ahead of the clock counts as no time, so left stays as written. A twentieth of the
  # 5 core-hours is 0.25.
  local left was want
  while read -r left was want; do
    allowance_record "$left" -600 '{"workers": 0}' ".burst = $was"
    run_bin -0 --separate-stderr team-capacity status --json
    assert_equal "left $left, was $was: $(jq '.allowance.record.burst.on' <<<"$output")" "left $left, was $was: $want"
  done <<'DEFCASES'
0     {"on":true}  false
-0.1  null         false
0.24  {"on":false} false
0.24  {"on":true}  true
0.25  {"on":false} true
0.24  null         true
DEFCASES
  # off_since is the look from which it has been off, kept while it stays off.
  allowance_record 0 -600 '{"workers": 0}' '.burst = {on: true}'
  run_bin -0 --separate-stderr team-capacity status --json
  jq -e '.allowance.record | .burst.off_since == .at' <<<"$output" >/dev/null
  allowance_record 0.24 -600 '{"workers": 0}' '.burst = {on: false, off_since: "2026-01-01T13:00:00Z"}'
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq -r .allowance.record.burst.off_since <<<"$output")" 2026-01-01T13:00:00Z
  allowance_record 0.25 -600 '{"workers": 0}' '.burst = {on: false, off_since: "2026-01-01T13:00:00Z"}'
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq -r .allowance.record.burst.off_since <<<"$output")" null
  # The seconds at the base add up over the spells: when it turns off the spell's start is kept, and
  # when it turns on again its length is added.
  allowance_record 0 -600 '{"workers": 0}' '.burst = {on: true, base_seconds: 40}'
  run_bin -0 --separate-stderr team-capacity status --json
  jq -e '.allowance.record | .burst.base_since == .at and .burst.base_seconds == 40' <<<"$output" >/dev/null
  allowance_record 1 -600 '{"workers": 0}' '.burst = {on: false, base_since: (now - 100 | floor | todate), base_seconds: 40}'
  run_bin -0 --separate-stderr team-capacity status --json
  jq -e '.allowance.record.burst | .base_since == null and .base_seconds >= 140 and .base_seconds < 200' <<<"$output" >/dev/null
}

@test "status: with base_cores set, runs are admitted to the cores of the ceiling with allowance and of the base once it is spent" {
  allowance_machine
  # As the level step left it: containers at 1 core and the coordinator's side at half of one.
  allowance_record 5 -600 '{}' '.burst = {on: true, containers: 1, side: 0.5}'
  run -0 --separate-stderr status_cores
  assert_equal "$output" '{"limit":13,"base":6.5,"budget":8,"stacks":1,"workers":6.5,"overbook":2,"held":0,"free":13,"side":0.5,"ceiling":true}'
  run_bin -0 team-capacity status
  assert_contains "$output" "cores: runs hold 0 of 13, 13 free; the limit is 2 times a base of 6.5; the workers have 6.5, from a limit of 8 (the ceiling) less containers at 1 and the coordinator's side at 0.5"
  allowance_record 0 -600 '{}' '.burst = {on: false, containers: 1, side: 0.5}'
  run -0 --separate-stderr status_cores
  assert_equal "$output" '{"limit":5,"base":2.5,"budget":4,"stacks":1,"workers":2.5,"overbook":2,"held":0,"free":5,"side":0.5,"ceiling":false}'
  run_bin -0 team-capacity status
  assert_contains "$output" "from a limit of 4 (the base, since the allowance is spent) less containers at 1 and the coordinator's side at 0.5"
}

@test "status: the seconds at the base count only while the base is under what the ceiling would give at the level" {
  # A minor share of a hundredth of the machine holds the base and the ceiling alike to min_cores.
  allowance_machine '{"minor_share": 0.01}'
  level minor
  allowance_record 0 -600 '{}' '.burst = {on: true, base_seconds: 40}'
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq -c '.allowance.record.burst | [.on, .base_since, .base_seconds]' <<<"$output")" '[false,null,40]'
  # A spell begun at a higher level ends here.
  allowance_record 0 -600 '{}' '.burst = {on: false, base_since: (now - 100 | floor | todate), base_seconds: 40}'
  run_bin -0 --separate-stderr team-capacity status --json
  jq -e '.allowance.record.burst | .base_since == null and .base_seconds >= 140 and .base_seconds < 200' <<<"$output" >/dev/null
  # And one begins when the level rises again with the allowance still spent.
  level full
  allowance_record 0 -600 '{}' '.burst = {on: false, base_since: null, base_seconds: 40}'
  run_bin -0 --separate-stderr team-capacity status --json
  jq -e '.allowance.record | .burst.base_since == .at and .burst.base_seconds == 40' <<<"$output" >/dev/null
}

@test "admit --entry: a run is admitted to the cores of the limit the allowance's record holds" {
  allowance_machine
  pass_machine
  cores_cost test:wide 10
  # A live run of 1 core, so the waiter is not the run that goes alone.
  run_entry 111111111111 test:other "$$" 0 '.cores = 1'
  run_waiter aaaaaaaaaaaa test:wide 10
  allowance_record 0 -600 '{}' '.burst = {on: false}'
  # Spent, the limit is the base, and the run hears that before the cores it lacks there.
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" 'waiting for allowance: 0 of 5 core-hours left, '
  # The ceiling's 16 cores again, of which the 10 fit beside the live run.
  allowance_record 1 -600 '{}' '.burst = {on: true}'
  rm "$STATE_DIR/runs/pass"
  ask 0 aaaaaaaaaaaa
}

# allowance_wait <status> <id> <kind> [<filter>]: a new waiter of <kind> asks, and no run waits or
# runs beside it.
allowance_wait() {
  rm -rf "${STATE_DIR:?}/runs"
  run_waiter "$2" "$3" 10 "${4:-.}"
  ask "$1" "$2"
}

@test "admit --entry: a kind's hold is its seed below 5 cost lines, then its lines' 90th percentile" {
  allowance_machine
  level full
  # 0.4 core-hours a run.
  local line=1440:3600
  cpu_cost test:shop:pytest $line $line $line $line
  allowance_record 0.01 -600 '{}' '.burst = {on: true}'
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" 'this run needs 0\.02$'
  allowance_wait 75 aaaaaaaaaaaa heavy:shop
  assert_regex "$stderr" 'this run needs 0\.15$'
  cpu_cost test:shop:pytest $line
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" 'this run needs 0\.4$'
}

@test "admit --entry: a kind's hold is read from its last 20 cost lines" {
  allowance_machine
  level full
  local old=14400:3600 small=360:3600 large=1440:3600 n lines=()
  for n in {1..18}; do lines+=("$small"); done
  cpu_cost test:shop:pytest $old $old $old "${lines[@]}" $large $large
  allowance_record 0.05 -600 '{}' '.burst = {on: true}'
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" 'this run needs 0\.1$'
}

@test "admit --entry: a hold is at most half the allowance in force, the shrunk one" {
  allowance_machine
  level full
  # 10 core-hours a run, twice the allowance.
  local line=36000:36000
  cpu_cost test:shop:pytest $line $line $line $line $line
  allowance_record 3.75 -600 '{}' '.burst = {on: true}'
  allowance_wait 0 aaaaaaaaaaaa test:shop:pytest
  allowance_record 2.4 -600 '{}' '.burst = {on: true}'
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" 'this run needs 2\.5$'
  allowance_record 1.3 -600 '{}' '.burst = {on: true} | .shrink = 0.5'
  allowance_wait 0 aaaaaaaaaaaa test:shop:pytest
  allowance_record 1.2 -600 '{}' '.burst = {on: true} | .shrink = 0.5'
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" 'this run needs 1\.25$'
}

run_states() { jq -r .state "$STATE_DIR"/runs/*/entry.json | tr '\n' ' '; }

# team_cores <cores>: the newest reading says the team uses <cores> of the machine's 8.
team_cores() {
  jq -c --argjson team "$1" '.cpu = {cpus: 8, seconds: 300, stacks: 0, team: $team, others: 0}' \
    "$STATE_DIR/readings.jsonl" >"$STATE_DIR/readings.new"
  mv "$STATE_DIR/readings.new" "$STATE_DIR/readings.jsonl"
}

# 0.2 core-hours, as test:shop:pytest's hold.
hold_a_fifth() { cpu_cost test:shop:pytest 720:3600 720:3600 720:3600 720:3600 720:3600; }

@test "admit --entry: a run is admitted while what is left, less the live holds' unused part, covers its hold" {
  allowance_machine
  level full
  hold_a_fifth
  allowance_record 0.5 -600 '{}' '.burst = {on: true}'
  run_waiter aaaaaaaaaaaa test:shop:pytest 30
  run_waiter bbbbbbbbbbbb test:shop:pytest 20
  run_waiter cccccccccccc test:shop:pytest 10
  ask 0 aaaaaaaaaaaa
  assert_equal "$(run_states)" "admitted admitted waiting "
  rm "$STATE_DIR/runs/pass"
  ask 75 cccccccccccc
  assert_regex "$stderr" '0\.5 of 5 core-hours left, 0\.4 of it held by live runs, this run needs 0\.2$'
  # Each live run has used half its hold, 0.1 core-hours, so 0.2 of the two holds is left.
  echo "0 0 36000" >"$STATE_DIR/runs/aaaaaaaaaaaa/use"
  echo "0 0 36000" >"$STATE_DIR/runs/bbbbbbbbbbbb/use"
  rm "$STATE_DIR/runs/pass"
  ask 0 cccccccccccc
}

@test "admit: after the allowance has run out, no run and no stack starts until a twentieth is back" {
  allowance_machine
  level full
  # A hundredth back: more than the run's 0.02, and the limit is still the base.
  allowance_record 0.05 -600 '{}' '.burst = {on: false}'
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" '0\.05 of 5 core-hours left, 0 of it held by live runs, this run needs 0\.02$'
  run_bin -75 --separate-stderr team-capacity admit --kind stack:shop
  assert_regex "$stderr" 'waiting for allowance: 0\.05 of 5 core-hours left, .*this stack needs some'
  # A twentieth back, before the level step has raised the quota and after it.
  allowance_record 0.25 -600 '{}' '.burst = {on: false}'
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" 'this run needs 0\.02; it starts once the level step raises the quota$'
  run_bin -75 --separate-stderr team-capacity admit --kind stack:shop
  allowance_record 0.25 -600 '{}' '.burst = {on: true}'
  allowance_wait 0 aaaaaaaaaaaa test:shop:pytest
  run_bin -0 --separate-stderr team-capacity admit --kind stack:shop
}

@test "admit --entry: a wait for allowance says when it refills, or that none does at the base" {
  allowance_machine
  level full
  hold_a_fifth
  cpu_cost test:shop:other 1080:3600 1080:3600 1080:3600 1080:3600 1080:3600
  allowance_record 0.4 -600 '{}' '.burst = {on: true}'
  rm -rf "${STATE_DIR:?}/runs"
  run_entry aaaaaaaaaaaa test:shop:other "$$" 0
  run_waiter bbbbbbbbbbbb test:shop:pytest 10
  # 0.1 core-hours short at 0.24 cores under the base.
  team_cores 3.76
  ask 75 bbbbbbbbbbbb
  local words='no room for test:shop:pytest: waiting for allowance: 0.4 of 5 core-hours left, 0.3 of it held by live runs, this run needs 0.2'
  assert_equal "$stderr" "$words; about 25 minutes at the present use"
  team_cores 4
  rm "$STATE_DIR/runs/pass"
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" "$words; none refills while the team uses its whole base"
}

@test "admit: a wait that needs more than the whole allowance names no time" {
  allowance_machine
  level full
  hold_a_fifth
  # 10 core-hours a run, held as half the allowance.
  local line=36000:36000
  cpu_cost test:shop:big $line $line $line $line $line
  allowance_record 5 -600 '{}' '.burst = {on: true}'
  team_cores 0.1
  rm -rf "${STATE_DIR:?}/runs"
  run_entry aaaaaaaaaaaa test:shop:big "$$" 0
  run_entry bbbbbbbbbbbb test:shop:big "$$" 0
  run_waiter cccccccccccc test:shop:pytest 10
  ask 75 cccccccccccc
  local left='waiting for allowance: 5 of 5 core-hours left, 5 of it held by live runs'
  local when='it starts once live runs have used or released their holds'
  assert_equal "$stderr" "no room for test:shop:pytest: $left, this run needs 0.2; $when"
  run_bin -75 --separate-stderr team-capacity admit --kind stack:shop
  assert_equal "$stderr" "no room for stack:shop: $left, this stack needs some that no run holds; $when"
}

@test "admit --entry: a run waits for allowance with the base nearly unused" {
  allowance_machine
  level full
  allowance_record 0.01 -600 '{}' '.burst = {on: true}'
  run_waiter aaaaaaaaaaaa test:shop:pytest 10
  team_cores 0.1
  ask 75 aaaaaaaaaaaa
  assert_regex "$stderr" 'waiting for allowance: 0\.01 of 5 .*; about 1 minute at the present use$'
}

@test "admit: the pass judges by the present allowance, not the record's figure" {
  allowance_machine
  level full
  cgroup_cpu "$(workers_slice)" 1000
  allowance_record 3 0 '{"workers": 1000}' '.burst = {on: true}'
  allowance_wait 0 aaaaaaaaaaaa test:shop:pytest
  # 4 core-hours more on the counter than the record counted.
  cgroup_cpu "$(workers_slice)" 15400
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" 'waiting for allowance:'
  run_bin -75 --separate-stderr team-capacity admit --kind stack:shop
  assert_regex "$stderr" 'waiting for allowance:'
}

@test "admit on macOS: the pass charges a run that ended since the record by its cost line" {
  as_macos
  allowance_machine
  level full
  allowance_record 3 0 '{}' '.burst = {on: true}'
  allowance_wait 0 aaaaaaaaaaaa test:shop:pytest
  # A run that came and went since the record, 4 core-hours.
  run_cost r1 14400
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_regex "$stderr" 'waiting for allowance:'
}

@test "admit --entry: after 120 seconds nobody passes a waiter short of allowance" {
  allowance_machine
  level full
  cpu_cost test:shop:big 3600:3600 3600:3600 3600:3600 3600:3600 3600:3600
  allowance_record 0.5 -600 '{}' '.burst = {on: true}'
  run_waiter aaaaaaaaaaaa test:shop:big 60
  run_waiter bbbbbbbbbbbb test:shop:pytest 10
  ask 0 bbbbbbbbbbbb
  rm -rf "${STATE_DIR:?}/runs"
  run_waiter aaaaaaaaaaaa test:shop:big 130
  run_waiter bbbbbbbbbbbb test:shop:pytest 10
  ask 75 bbbbbbbbbbbb
  assert_equal "$stderr" 'no room for test:shop:pytest yet: it waits behind run aaaaaaaaaaaa (test:shop:big), which has waited 2 min for 1 core-hour of allowance'
  assert_equal "$(run_states)" "waiting waiting "
}

@test "admit --kind stack: a stack waits while nothing is left over the live runs' holds" {
  allowance_machine
  level full
  cpu_cost test:shop:other 1080:3600 1080:3600 1080:3600 1080:3600 1080:3600
  allowance_record 0.3 -600 '{}' '.burst = {on: true}'
  rm -rf "${STATE_DIR:?}/runs"
  run_entry aaaaaaaaaaaa test:shop:other "$$" 0
  run_bin -75 --separate-stderr team-capacity admit --kind stack:shop
  assert_equal "$stderr" 'no room for stack:shop: waiting for allowance: 0.3 of 5 core-hours left, 0.3 of it held by live runs, this stack needs some that no run holds'
  allowance_record 0.31 -600 '{}' '.burst = {on: true}'
  run_bin -0 --separate-stderr team-capacity admit --kind stack:shop
}

# host_readings <ago>:<steal>:<busy>:<seconds>...: the stored readings, each taken <ago> seconds
# ago and holding the machine's steal and busy cores over the <seconds> before it.
host_readings() {
  local reading
  for reading in "$@"; do
    jq -cn --arg reading "$reading" '($reading | split(":") | map(if . == "null" then null else tonumber end)) as [$ago, $steal, $busy, $seconds]
      | {at: (now - $ago | floor | todate), memory: {total: 1, others: 0},
         cpu: {cpus: 12, seconds: $seconds, team: 0, stacks: 0, others: 0, steal: $steal, busy: $busy, idle: 0}}'
  done >"$STATE_DIR/readings.jsonl"
}

@test "status: limited when steal is a quarter of what was asked and half a core over 4 minutes or more" {
  allowance_machine
  allowance_record 5 60 '{}'
  assert_limited true 0:1:3:300
  assert_limited false 0:0.99:3.01:300
  assert_limited true 0:0.5:0.5:300
  assert_limited false 0:0.49:0.5:300
  assert_limited true 0:2:1:240
  assert_limited false 0:2:1:239
  # The window is the readings back to 4 minutes, and is judged as one.
  assert_limited true 0:2:1:120 120:0:1:120
  assert_limited false 0:2:1:120 1200:2:1:120
  # The time between two readings that neither covers is not part of the window.
  assert_limited false 0:2:1:61 180:2:1:61
}

# A limit's record: limited_record <limited since, seconds ago> [<filter>]
limited_record() {
  allowance_record 5 60 '{}' ".shrink = 0.75 | .limited = (now - $1 | floor | todate)
    | .episode = {quiet: 1800, lifted: null, shrunk: true, says: \"seen\"} | ${2:-.}"
}

# quiet_readings <minutes> [<steal> <busy>]: a reading every 5 minutes over the last <minutes>, the
# oldest holding <steal> and <busy>, the others no steal.
quiet_readings() {
  local ago last=$(($1 * 60 - 300))
  for ((ago = 0; ago < last; ago += 300)); do
    printf '%s:0:1:300\n' "$ago"
  done
  printf '%s:%s:%s:300\n' "$last" "${2:-0}" "${3:-1}"
}

@test "status: lifted once every reading of the last 30 minutes is under a tenth steal, or of the longer quiet of the episode" {
  local readings
  allowance_machine
  limited_record 3600
  mapfile -t readings < <(quiet_readings 25)
  assert_limited true "${readings[@]}"
  mapfile -t readings < <(quiet_readings 30)
  assert_limited false "${readings[@]}"
  mapfile -t readings < <(quiet_readings 30 0.1 0.9)
  assert_limited true "${readings[@]}"
  mapfile -t readings < <(quiet_readings 30 0.099 0.901)
  assert_limited false "${readings[@]}"
  limited_record 7200 '.episode.quiet = 3600'
  mapfile -t readings < <(quiet_readings 55)
  assert_limited true "${readings[@]}"
  mapfile -t readings < <(quiet_readings 60)
  assert_limited false "${readings[@]}"
  # Three quiet minutes spread over half an hour are not 30 quiet minutes.
  limited_record 3600
  assert_limited true 0:0:1:60 960:0:1:60 1800:0:1:60
  # Lifted by the readings but not yet by a level step: the quota is still the base, for the host.
  mapfile -t readings < <(quiet_readings 30)
  host_readings "${readings[@]}"
  run_bin -0 --separate-stderr team-capacity status
  [[ $output != *'the allowance is spent'* ]]
  [[ $output == *'the base, while the host limits this machine'* ]]
}

@test "status: limited, lifted, and limited again after 1 hour, after 7, and after a quiet of 4 hours" {
  allowance_machine
  # The same episode: no second shrink, and twice the quiet, 4 hours at most.
  assert_equal "$(limited_again 1 1800)" "true 3.75 3600 false"
  assert_equal "$(limited_again 1 3600)" "true 3.75 7200 false"
  assert_equal "$(limited_again 5 7200)" "true 3.75 14400 false"
  # Past 6 hours it is a new one.
  assert_equal "$(limited_again 7 1800)" "true 2.8125 1800 true"
  assert_equal "$(limited_again 7 14400)" "true 2.8125 1800 true"
  # Back after a quiet of 4 hours it shrinks again.
  assert_equal "$(limited_again 1 14400)" "true 2.8125 14400 true"
}

@test "status: one episode shrinks the allowance once, eight stop at a quarter, and a new figure in the file resets it" {
  local record shrinks=()
  allowance_machine
  allowance_record 5 60 '{}'
  host_readings 0:2:1:300
  for _ in 1 2 3 4 5 6 7 8; do
    run_bin -0 --separate-stderr team-capacity status --json
    record=$(jq -c .allowance.record <<<"$output")
    shrinks+=("$(jq .allowance.of <<<"$output")")
    # The same limit, looked at again, shrinks nothing more.
    printf '%s\n' "$record" >"$HOME/.local/state/agent-team/level/allowance.json"
    run_bin -0 --separate-stderr team-capacity status --json
    assert_equal "$(jq .allowance.of <<<"$output")" "${shrinks[-1]}"
    jq -c '.limited = null | .episode.lifted = (now - 7 * 3600 | floor | todate)' <<<"$record" \
      >"$HOME/.local/state/agent-team/level/allowance.json"
  done
  assert_equal "${shrinks[*]}" "3.75 2.8125 2.1094 1.582 1.25 1.25 1.25 1.25"
  jq '.allowance_core_hours = 6' "$HOME/.config/agent-team/capacity.json" >"$BATS_TEST_TMPDIR/capacity.json"
  cp "$BATS_TEST_TMPDIR/capacity.json" "$HOME/.config/agent-team/capacity.json"
  host_readings 0:0:1:300
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq '.allowance.of' <<<"$output")" 6
}

@test "status: a machine with no steal figure is never limited" {
  allowance_machine
  allowance_record 5 60 '{}'
  host_readings 0:null:3:300 300:null:3:300
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq .allowance.limited <<<"$output")" null
}

@test "admit: no run and no stack starts while the host limits the machine, whatever is left" {
  allowance_machine
  level full
  allowance_record 5 -600 '{}' '.burst = {on: true} | .limited = "2026-01-01T14:05:00Z"'
  local says='the host limits this machine since 14:05, so nothing heavy starts until it lifts'
  allowance_wait 75 aaaaaaaaaaaa test:shop:pytest
  assert_equal "$stderr" "no room for test:shop:pytest: $says"
  run_bin -75 --separate-stderr team-capacity admit --kind stack:shop
  assert_equal "$stderr" "no room for stack:shop: $says"
  # A run that has waited long names no other to wait behind.
  run_waiter bbbbbbbbbbbb test:shop:pytest 3600
  ask 75 aaaaaaaaaaaa
  assert_equal "$stderr" "no room for test:shop:pytest: $says"
}
