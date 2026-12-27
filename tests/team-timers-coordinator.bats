#!/usr/bin/env bats
# team-timers' coordinator step on a headless host that holds the team: it starts the coordinator
# that is missing (team-timers' header). A stub systemctl says the host boots no desktop, a fake
# claude keeps the job list in a file, TEAM_BOOT_TIME sets the boot, and team-resume and
# claude-coordinator are the logging stub in the code copy, so each test reads what the heartbeat
# said, what it asked of claude, what it kept and what it started. Each start is counted in the
# record before it is made and the start itself is detached, so "nothing starts" is read from the
# record and the lines, not from the stubs' logs.
# home-pc holds the lease on a bare origin.

load helpers/common
load helpers/docker
load helpers/inbox
load helpers/github-api

# A pid no process has.
DEAD=2147483647

setup() {
  sandbox
  login_off_checkout
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  scan_values_empty
  jobs=$BATS_TEST_TMPDIR/jobs.json
  echo '[]' >"$jobs"
  fake_claude
  origin=$(hold_lease home-pc)
  usage_read_now
  fake_service_managers
  headless_host
  stub_command uname
  stub_reply uname Linux
  state=$HOME/.local/state/agent-team
  mkdir -p "$state"
  # The heartbeat is enabled, as on a host whose runs teamd makes.
  touch "$state/heartbeat-enabled"
  record=$state/coordinator-restart.json
  inbox_discord
  inbox_guild_kept
  github_heartbeat_stub
  # The stub Discord takes the alerts a raised problem posts.
  discord_stub
  observed_starts
  now=$(date +%s)
  export TEAM_BOOT_TIME=$((now - 86400))
  export TEAM_TIMERS_RUN_SECONDS=120
}

# The systemctl stub also answers that the host boots no desktop (host_headless).
headless_host() {
  local fixture=$STUB_FIXTURES/systemctl.sh
  { echo '[[ ${1:-} != get-default ]] || { echo multi-user.target; exit 0; }'; cat "$fixture"; } >"$fixture.new"
  mv "$fixture.new" "$fixture"
}

# The host boots a desktop again, as the sandbox's own systemctl stub says.
desktop_host() {
  sed -i 1d "$STUB_FIXTURES/systemctl.sh"
}

# claude over the job list in $jobs, as `claude agents --json --all` prints it: the plain list
# leaves out the stopped and the processless, stop marks a job stopped and rm removes it. A file of
# one of these names in $BATS_TEST_TMPDIR makes it misbehave: stop-fails, stop-does-nothing,
# rm-fails, list-broken, list-breaks-at-stop, list-disables (the list's read runs team-timers
# disable, as Daniel may while a run is under way), stop-ends-run (it kills the heartbeat's run).
fake_claude() {
  stub_script claude <<EOF
jobs=$jobs
flags=$BATS_TEST_TMPDIR
EOF
  cat >>"$STUB_FIXTURES/claude.sh" <<'EOF'
case ${1:-} in
  agents)
    [[ ! -e $flags/list-disables ]] || "$CODE_CHECKOUT/bin/team-timers" disable >/dev/null
    [[ ! -e $flags/list-broken ]] || { echo "the daemon does not answer" >&2; exit 1; }
    if [[ " $* " == *" --all "* ]]; then cat "$jobs"
    else jq -c '[.[] | select(.pid != null and .state != "stopped")]' "$jobs"; fi ;;
  stop)
    [[ ! -e $flags/list-breaks-at-stop ]] || touch "$flags/list-broken"
    [[ ! -e $flags/stop-fails ]] || { echo "no process for $2" >&2; exit 1; }
    [[ -e $flags/stop-does-nothing ]] || {
      jq -c --arg id "$2" 'map(if .id == $id then .state = "stopped" else . end)' "$jobs" >"$jobs.new"
      mv "$jobs.new" "$jobs"
    }
    if [[ -e $flags/stop-ends-run ]]; then
      # This stub's parent is the call's timeout, and that one's is the run.
      run=$(ps -o ppid= -p "$PPID" | tr -d ' ')
      [[ $(ps -o args= -p "$run") == *team-timers* ]] || exit 1
      kill -KILL "$run"
    fi ;;
  rm)
    [[ ! -e $flags/rm-fails ]] || { echo "cannot remove $2" >&2; exit 1; }
    jq -c --arg id "$2" 'map(select(.id != $id))' "$jobs" >"$jobs.new"
    mv "$jobs.new" "$jobs" ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 1 ;;
esac
EOF
}

# team-resume and claude-coordinator of the code copy, each the logging stub: a start is a call in
# $STUB_CALLS/<name>.log.
observed_starts() {
  local name
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  for name in team-resume claude-coordinator; do
    ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/$name"
    stub_reply "$name" ''
  done
}

# job <id> [<name> [<state> [<pid> [<seconds since its start>]]]]: one job as claude lists it,
# with no pid for "null".
job() {
  jq -cn --arg id "$1" --arg name "${2:-coordinator}" --arg state "${3:-working}" --argjson pid "${4:-null}" \
    --argjson started "$(((now - ${5:-60}) * 1000))" \
    '{id: $id, name: $name, state: $state, startedAt: $started} + if $pid then {pid: $pid} else {} end'
}

# listed [<job>...]: the jobs claude lists from now on.
listed() {
  printf '%s\n' "$@" | jq -cs . >"$jobs"
}

# fail <why>
fail() {
  echo "$1" >&2
  return 1
}

# The time <seconds> ago, as the record keeps it.
ago() {
  date -u -d "@$((now - $1))" +%FT%TZ
}

# The record the heartbeat reads: record_holds <jq filter over {}> [<jq args>...]
record_holds() {
  jq -cn "${@:2}" "$1" >"$record"
}

# The record of a boot that has seen coordinator c1 live, and of a run that has since found none:
# gone_since_last_run [<starts, a JSON list>]
gone_since_last_run() {
  record_holds '{last_live_at: $live, last_live: {id: "c1", started_at: $started}, missing_since: $missing,
    starts: $starts, stopped: []}' --arg live "$(ago 600)" --argjson started "$(((now - 3600) * 1000))" \
    --arg missing "$(ago 300)" --argjson starts "${1:-[]}"
}

# One start <seconds> ago, as the record's starts list it.
start_ago() {
  jq -cn --arg at "$(ago "$1")" '[{at: $at, kind: "claude-coordinator"}]'
}

# One heartbeat run, its coordinator lines, each without its time, left in $said.
heartbeat() {
  run_bin -0 team-timers run
  said=$(sed -n 's/^[^ ]* coordinator: //p' <<<"$output")
}

# Wait for the start the run made, which runs detached from it: started <name> prints its calls.
started() {
  local end=$((SECONDS + 30))
  until [[ -s $STUB_CALLS/$1.log ]]; do
    if ((SECONDS >= end)); then
      echo "timed out waiting for the start of $1" >&2
      return 1
    fi
    command -p sleep 0.1
  done
  stub_calls "$1"
}

# The starts the record counts, their kinds in order; nothing without a record.
counted() {
  [[ ! -e $record ]] || jq -r '[.starts[].kind] | join(" ")' "$record"
}

# The claude calls that change a job, one "<verb> <id>" a line.
changed_jobs() {
  stub_calls claude | jq -r 'select(.[0] == "stop" or .[0] == "rm") | join(" ")'
}

@test "with no coordinator live since the boot, the first run starts team-resume and counts the start" {
  heartbeat
  assert_contains "$said" "none since the boot, started team-resume"
  assert_equal "$(started team-resume)" '["--unless-stopped"]'
  assert_equal "$(counted)" "team-resume"
  assert_equal "$(stub_calls claude-coordinator)" ""
}

@test "a run's health record is on disk before the start it makes, so the start reads none from before the boot" {
  local before=$((TEAM_BOOT_TIME - 3600)) at_start=$BATS_TEST_TMPDIR/health-at-start.json old
  old=$(date -u -d "@$before" +%FT%TZ)
  touch -d "@$before" "$state/last-checkpoint"
  jq -n --arg at "$old" '{schema: "team-health/1", written: $at, last_checkpoint: $at}' >"$state/health.json"
  stub_script team-resume <<EOF
cp "$state/health.json" "$at_start.new" && mv "$at_start.new" "$at_start"
EOF
  # A sweep that holds the run until the start has read the record.
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-sweep"
  stub_script team-sweep <<EOF
for ((i = 0; i < 50; i++)); do
  [[ ! -e $at_start ]] || break
  command -p sleep 0.1
done
echo '[]'
EOF
  heartbeat
  started team-resume >/dev/null
  local end=$((SECONDS + 30))
  until [[ -e $at_start ]]; do
    if ((SECONDS >= end)); then
      echo "team-resume did not copy the health record" >&2
      return 1
    fi
    command -p sleep 0.1
  done
  assert_equal "$(jq -r .last_checkpoint "$at_start")" "$(date -u -r "$state/last-checkpoint" +%FT%TZ)"
  [[ $(jq -r .last_checkpoint "$at_start") != "$old" ]]
}

@test "a run whose heartbeat is disabled under way starts and counts nothing" {
  touch "$BATS_TEST_TMPDIR/list-disables"
  heartbeat
  [[ ! -e $state/heartbeat-enabled ]]
  assert_contains "$said" "the heartbeat is disabled; it starts nothing (team-timers enable)"
  assert_equal "$(counted)" ""
  assert_equal "$(stub_calls team-resume)" ""
}

@test "a live coordinator is recorded and nothing starts, on the first run with no record too" {
  listed "$(job c1 coordinator working $$)" "$(job a1 assistant blocked $$)"
  heartbeat
  assert_equal "$said" "session c1 is live"
  assert_equal "$(counted)" ""
  assert_equal "$(jq -c '[.last_live.id, .last_live.started_at, .last_live_at != null, .missing_since]' "$record")" \
    "[\"c1\",$(((now - 60) * 1000)),true,null]"
  assert_equal "$(changed_jobs)" ""
}

@test "a coordinator seen live this boot starts again after two runs without one: dead pid, settled with no pid, or gone from the list" {
  local listing prompt
  for listing in "$(job c1 coordinator working "$DEAD")" "$(job c1 coordinator "done" null)" ""; do
    rm -f "$record" "$STUB_CALLS/claude.log" "$STUB_CALLS/claude-coordinator.log"
    listed "$(job c1 coordinator working $$)"
    heartbeat
    assert_contains "$said" "session c1 is live"

    listed "$listing"
    heartbeat
    assert_contains "$said" "no session named coordinator is live"
    assert_contains "$said" "none live; claude-coordinator starts if none is at the next run either"
    assert_equal "$(counted)" ""

    heartbeat
    assert_contains "$said" "started claude-coordinator, its last session gone since "
    assert_equal "$(counted)" "claude-coordinator"
    prompt=$(started claude-coordinator | jq -r 'select(.[0:2] == ["--unless-stopped", "--prompt"]) | .[2]')
    [[ $prompt =~ ^"You are the coordinator, started again by the heartbeat on home-pc at "[0-9]{2}:[0-9]{2}.*" after the last coordinator session ended. Read team-state and the sweep, catch up on #coordinator since "[0-9]{2}:[0-9]{2}.*", and recover each worker as the recover-worker skill says."$ ]] ||
      fail "the prompt: $prompt"
    assert_equal "$(changed_jobs)" "${listing:+stop c1}"
  done
  assert_equal "$(stub_calls team-resume)" ""
}

@test "a coordinator that keeps dying starts once an hour at most, the problem raised between the starts" {
  gone_since_last_run "$(start_ago 1800)"
  heartbeat
  assert_contains "$said" "no session named coordinator is live"
  assert_contains "$said" "none live since $(ago 300); the last start was at $(ago 1800), so the next is at $(ago -1800) at the earliest"
  assert_equal "$(counted)" "claude-coordinator"

  gone_since_last_run "$(start_ago 3660)"
  heartbeat
  assert_contains "$said" "started claude-coordinator"
  assert_equal "$(counted)" "claude-coordinator claude-coordinator"
}

@test "after a reboot the dead coordinator and assistant jobs are cleared and team-resume starts, a reused pid and last boot's record counting for nothing" {
  # c1's pid is this test's own, but it started before the boot.
  listed "$(job c1 coordinator working $$ 90000)" "$(job a1 assistant working "$DEAD" 90000)" \
    "$(job w1 T5-build working "$DEAD" 90000)"
  record_holds '{last_live_at: $at, last_live: {id: "c1", started_at: 1}, missing_since: $at,
    starts: [{at: $at, kind: "team-resume"}], stopped: []}' --arg at "$(ago 90000)"
  heartbeat
  assert_contains "$said" "none since the boot, started team-resume"
  assert_equal "$(changed_jobs)" $'stop c1\nstop a1'
  assert_equal "$(jq -c .stopped "$record")" '["c1","a1"]'
  assert_equal "$(counted)" "team-resume"
}

@test "after a reboot, a start under an hour old holds and one an hour old does not" {
  record_holds '{starts: $starts}' --argjson starts "$(start_ago 1800)"
  heartbeat
  assert_contains "$said" "none since the boot; the last start was at $(ago 1800), so the next is at $(ago -1800) at the earliest"
  assert_equal "$(counted)" "claude-coordinator"

  record_holds '{starts: $starts}' --argjson starts "$(start_ago 3660)"
  heartbeat
  assert_contains "$said" "none since the boot, started team-resume"
  assert_equal "$(counted)" "claude-coordinator team-resume"
}

@test "without a reboot, a dead assistant is left to its post: beside a live coordinator, and beside a dead one that starts" {
  listed "$(job c1 coordinator working $$)" "$(job a1 assistant working "$DEAD")"
  heartbeat
  assert_contains "$said" "no session named assistant is live"
  assert_equal "$(counted)" ""

  gone_since_last_run
  listed "$(job c1 coordinator working "$DEAD")" "$(job a1 assistant working "$DEAD")"
  heartbeat
  assert_contains "$said" "started claude-coordinator"
  assert_equal "$(changed_jobs)" "stop c1"
}

@test "a dead job that stop fails on, or leaves as it was, is removed by claude rm and the start goes on" {
  local flag
  for flag in stop-fails stop-does-nothing; do
    rm -f "$STUB_CALLS/claude.log" "$BATS_TEST_TMPDIR"/stop-*
    touch "$BATS_TEST_TMPDIR/$flag"
    gone_since_last_run
    listed "$(job c1 coordinator working "$DEAD")"
    heartbeat
    assert_contains "$said" "started claude-coordinator"
    assert_equal "$(changed_jobs)" $'stop c1\nrm c1'
  done
}

@test "a dead job that cannot be cleared means no start and none counted, and the next run tries again" {
  gone_since_last_run
  listed "$(job c1 coordinator working "$DEAD")"
  touch "$BATS_TEST_TMPDIR/stop-fails" "$BATS_TEST_TMPDIR/rm-fails"
  heartbeat
  assert_contains "$said" "cannot clear the dead session c1 (cannot remove c1); claude rm c1 by hand"
  [[ $said != *"started claude-coordinator"* ]] || fail "it started: $said"
  assert_equal "$(counted)" ""

  rm "$BATS_TEST_TMPDIR/rm-fails"
  heartbeat
  assert_contains "$said" "started claude-coordinator"
  assert_equal "$(counted)" "claude-coordinator"

  # Last, since teamd keeps a list it could not read for a while.
  gone_since_last_run
  listed "$(job c1 coordinator working "$DEAD")"
  touch "$BATS_TEST_TMPDIR/list-breaks-at-stop"
  run_bin -1 team-timers run
  assert_contains "$output" "cannot clear the dead session c1 (cannot read the session list: the daemon does not answer); claude rm c1 by hand"
  assert_equal "$(counted)" ""
}

@test "a run that ends at its own claude stop has the id on disk, so the next one takes no stop of Daniel's and starts" {
  gone_since_last_run
  listed "$(job c1 coordinator working "$DEAD")"
  touch "$BATS_TEST_TMPDIR/stop-ends-run"
  run_bin team-timers run
  assert_equal "$(jq -c .stopped "$record")" '["c1"]'
  assert_equal "$(counted)" ""

  rm "$BATS_TEST_TMPDIR/stop-ends-run"
  heartbeat
  assert_contains "$said" "started claude-coordinator"
}

@test "a list that cannot be read starts nothing and fails the step" {
  gone_since_last_run
  touch "$BATS_TEST_TMPDIR/list-broken"
  run_bin -1 team-timers run
  assert_contains "$output" "coordinator: failed: cannot read the live session list (claude agents --json --all): the daemon does not answer"
  [[ $output != *"coordinator: started"* && $output != *"coordinator: none since"* ]] || fail "it started: $output"
  assert_equal "$(counted)" ""
}

@test "a team-resume under way, which holds resume.lock, starts nothing" {
  local held
  exec {held}>>"$state/resume.lock"
  flock -n "$held"
  heartbeat
  exec {held}>&-
  assert_contains "$said" "a team-resume is running; the heartbeat starts nothing beside it"
  assert_equal "$(counted)" ""
}

@test "after claude-coordinator --stop's marker nothing starts, after a reboot too, and the problem is still raised" {
  : >"$state/coordinator-stopped"
  heartbeat
  assert_contains "$said" "no session named coordinator is live"
  assert_contains "$said" "stopped by hand; the heartbeat starts none (claude-coordinator --stop)"
  assert_equal "$(counted)" ""

  gone_since_last_run
  heartbeat
  assert_contains "$said" "stopped by hand; the heartbeat starts none (claude-coordinator --stop)"
  assert_equal "$(counted)" ""
  [[ -e $state/coordinator-stopped ]] || fail "the heartbeat removed the marker"
}

@test "a bare claude stop of this boot's newest coordinator holds, whether a run saw it live or not" {
  listed "$(job c0 coordinator "done" null 7200)" "$(job c1 coordinator stopped null 600)"
  heartbeat
  assert_contains "$said" "stopped by hand; the heartbeat starts none (claude stop c1, until the next boot)"

  gone_since_last_run
  heartbeat
  assert_contains "$said" "(claude stop c1, until the next boot)"
  assert_equal "$(counted)" ""
  assert_equal "$(changed_jobs)" ""
}

@test "a stop from the last boot, or an older one than the coordinator last seen live, holds nothing" {
  listed "$(job c1 coordinator stopped null 90000)"
  heartbeat
  assert_contains "$said" "none since the boot, started team-resume"

  # Daniel stopped c0 and started c1, which crashed and is gone from the list.
  gone_since_last_run
  listed "$(job c0 coordinator stopped null 7200)"
  heartbeat
  assert_contains "$said" "started claude-coordinator"
}

@test "a record that does not read counts as none" {
  printf '{' >"$record"
  heartbeat
  assert_contains "$said" "none since the boot, started team-resume"
  assert_equal "$(counted)" "team-resume"
}

@test "the record keeps the last 20 starts and the last 50 stopped ids" {
  gone_since_last_run "$(jq -cn --arg at "$(ago 7200)" '[range(20) | {at: $at, kind: "old-\(.)"}]')"
  jq -c '.stopped = [range(50) | "s\(.)"]' "$record" >"$record.new"
  mv "$record.new" "$record"
  listed "$(job c1 coordinator working "$DEAD")"
  heartbeat
  assert_equal "$(jq -c '[(.starts | length), .starts[0].kind, .starts[-1].kind]' "$record")" '[20,"old-1","claude-coordinator"]'
  assert_equal "$(jq -c '[(.stopped | length), .stopped[0], .stopped[-1]]' "$record")" '[50,"s1","c1"]'
}

@test "a start that cannot be counted on disk is not made" {
  stub_command mv
  stub_script mv <<'EOF'
[[ ${!#} != */coordinator-restart.json ]] || { echo "mv: disk full" >&2; exit 1; }
command -p mv "$@"
exit
EOF
  heartbeat
  assert_contains "$said" "failed: cannot write $record (mv: disk full); nothing starts"
  [[ $said != *"started team-resume"* ]] || fail "it started: $said"
}

@test "what the heartbeat starts holds no heartbeat.lock and has no job's name, and its words are kept" {
  local end flags=$BATS_TEST_TMPDIR
  stub_script team-resume <<EOF
flags=$flags
state=$state
EOF
  cat >>"$STUB_FIXTURES/team-resume.sh" <<'EOF'
end=$((SECONDS + 30))
until [[ -e $flags/look ]]; do
  ((SECONDS < end)) || exit 1
  command -p sleep 0.1
done
lock=held
! flock -n "$state/heartbeat.lock" true || lock=free
echo "lock $lock, job ${TEAM_HEARTBEAT_JOB-none}, home $TEAM_HOME" >&2
exit 1
EOF
  TEAM_HEARTBEAT_JOB=agent-team-teamd heartbeat
  # The run has ended while its start still waits.
  touch "$flags/look"
  end=$((SECONDS + 30))
  until grep -q '^lock ' "$state/coordinator-starts.log" 2>/dev/null; do
    ((SECONDS < end)) || fail "the start wrote nothing to coordinator-starts.log"
    command -p sleep 0.1
  done
  assert_equal "$(<"$state/coordinator-starts.log")" "lock free, job none, home $TEAM_HOME"
}

@test "a desktop host starts nothing and reads the plain list, where a listed job with a dead pid counts as live" {
  listed "$(job c1 coordinator working "$DEAD")"
  heartbeat
  assert_contains "$said" "no session named coordinator is live"

  rm "$record" "$STUB_CALLS/claude.log"
  listed "$(job c1 coordinator working "$DEAD")"
  desktop_host
  heartbeat
  [[ $said != *"no session named coordinator is live"* ]] || fail "the dead job is not listed as live: $said"
  assert_contains "$said" "no session named assistant is live"
  [[ ! -e $record ]] || fail "a desktop host wrote $record"
  assert_equal "$(changed_jobs)" ""
  assert_equal "$(stub_calls claude | jq -c 'select(.[0:2] == ["agents", "--json"])' | head -1)" '["agents","--json"]'
}

@test "nothing starts offline, on a machine that does not hold the lease, or on a fenced one" {
  make_machine laptop
  on_machine laptop run_bin -0 team-timers run
  [[ ! -e $BATS_TEST_TMPDIR/machines/laptop/home/.local/state/agent-team/coordinator-restart.json ]] ||
    fail "a machine that does not hold the lease wrote the record"

  stub_command sleep
  stub_script sleep </dev/null
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 team-timers run
  [[ ! -e $record ]] || fail "an offline run wrote $record"
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"

  # The laptop's clone takes what home-pc pushed.
  git -C "${BATS_TEST_TMPDIR:?}/machines/laptop/team" reset -q --hard
  git -C "${BATS_TEST_TMPDIR:?}/machines/laptop/team" clean -qfd
  git -C "${BATS_TEST_TMPDIR:?}/machines/laptop/team" pull -q
  steal_lease laptop home-pc
  heartbeat
  assert_contains "$output" "fenced home-pc"
  heartbeat
  assert_contains "$output" "home-pc is fenced since "
  [[ ! -e $record ]] || fail "a fenced machine wrote $record"
}
