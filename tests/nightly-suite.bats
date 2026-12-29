#!/usr/bin/env bats
# bin/lib/nightly-suite: the nightly run of the bats suite on the Mac that holds the team. The
# suite it runs here is a small stand-in checkout's tests/run, never the real one, and the sandbox
# says it is macOS and 2026-11-15.
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own

load helpers/common

setup() {
  sandbox
  as_macos
  hold_lease >/dev/null
  capacity_room $((16 * 1073741824))
  STATE=$HOME/.local/state/agent-team
  NIGHTS=$STATE/nightly-suite
  RECORD=$NIGHTS/2026-11-15.json
  touch "$STATE/heartbeat-enabled"
  export TEAM_HEAVY_KILL_SECONDS=1 TEAM_NIGHTLY_SUITE_WATCH_SECONDS=1
  # Where a stand-in suite writes what it saw: its processes' ids and its TMPDIR.
  export SEEN=$BATS_TEST_TMPDIR/seen
  export PAUSE_SLEEP
  mkdir -p "$SEEN"
}

# The code checkout a night runs from: its bin/ is the real one, and the commit it is at holds a
# stand-in tests/run, which notes its process and its TMPDIR and then runs <body>, and a stand-in
# bin/lib/teamd.sh whose teamd_path, the night's build, runs <build>: stand_in <body> [<build>]
stand_in() {
  local body=$1 build=${2:-true}
  code_checkout
  mkdir -p "$CODE_CHECKOUT/tests"
  # shellcheck disable=SC2016 # expanded by the stand-in
  printf '#!/usr/bin/env bash\necho $$ >>"$SEEN/pids"\necho "$TMPDIR" >"$SEEN/tmpdir"\n%s\n' "$body" \
    >"$CODE_CHECKOUT/tests/run"
  chmod +x "$CODE_CHECKOUT/tests/run"
  # bin/'s files are links the tests share, so each is removed, never written over.
  rm "$CODE_CHECKOUT/bin/lib/teamd.sh"
  printf 'teamd_path() { %s; }\n' "$build" >"$CODE_CHECKOUT/bin/lib/teamd.sh"
  git -C "${CODE_CHECKOUT:?}" add -f tests/run bin/lib/teamd.sh
  git -C "${CODE_CHECKOUT:?}" commit -q -m "test: a stand-in suite"
  rm "$CODE_CHECKOUT/bin/lib/teamd.sh"
  cp "$REPO_ROOT/bin/lib/teamd.sh" "$CODE_CHECKOUT/bin/lib/teamd.sh"
}

# A stand-in's body that starts a child, notes it, and waits for it far longer than a test.
# shellcheck disable=SC2016 # expanded by the stand-in
HANGS='"${PAUSE_SLEEP:?}" 300 & echo $! >>"$SEEN/pids"; touch "$SEEN/started"; wait'

# Start a run in the background, and return once its suite has started.
start_run() {
  "$CODE_CHECKOUT/bin/lib/nightly-suite" run >"$BATS_TEST_TMPDIR/run.out" 2>&1 3>&- &
  RUN=$!
  appears "$SEEN/started"
}

# Wait up to 30 seconds for <file>.
appears() {
  local i
  for ((i = 0; i < 300; i++)); do
    [[ ! -e $1 ]] || return 0
    pause 0.1
  done
  echo "no $1 within 30 s"
  cat "$BATS_TEST_TMPDIR/run.out" "$NIGHTS"/*.log 2>/dev/null
  return 1
}

# The run start_run started ends with <status>.
run_ends() {
  local i rc=0
  for ((i = 0; i < 600; i++)); do
    kill -0 "$RUN" 2>/dev/null || break
    pause 0.1
  done
  ! kill -0 "$RUN" 2>/dev/null || { echo "the run did not end within 60 s"; return 1; }
  wait "$RUN" || rc=$?
  [[ $rc == "$1" ]] || { echo "the run ended $rc, not $1"; cat "$BATS_TEST_TMPDIR/run.out"; return 1; }
}

# The record's <jq filter>.
record() {
  jq -r "$1" "$RECORD"
}

# Every process the stand-in noted is gone, and so is the run's scratch directory.
nothing_left() {
  local pid
  [[ -s $SEEN/pids ]] || { echo "the stand-in never ran"; return 1; }
  while read -r pid; do
    gone_or_zombie "$pid" || { echo "process $pid is left: $(ps -o args= -p "$pid")"; return 1; }
  done <"$SEEN/pids"
  [[ ! -e $(cat "$SEEN/tmpdir") ]] || { echo "left: $(cat "$SEEN/tmpdir")"; return 1; }
}

@test "run on Linux is refused and writes nothing" {
  stand_in true
  stub_reply uname Linux
  run_bin -1 lib/nightly-suite run
  [[ $output == "nightly-suite: the nightly suite runs on macOS only" ]]
  run_bin -1 lib/nightly-suite run --detach
  [[ $output == "nightly-suite: the nightly suite runs on macOS only" ]]
  [[ ! -e $NIGHTS && ! -e $SEEN/pids ]]
}

@test "run on a machine that does not hold the lease is refused and writes nothing" {
  stand_in true
  make_machine laptop
  steal_lease laptop home-pc
  run_bin -1 lib/nightly-suite run
  [[ $output == *"laptop holds the lease"* ]]
  run_bin -1 lib/nightly-suite run --detach
  [[ $output == *"laptop holds the lease"* ]]
  [[ ! -e $NIGHTS && ! -e $SEEN/pids ]]
}

@test "a suite that passes is recorded as passed, from a clone of the checkout's commit, and old nights go" {
  stand_in 'pwd >"$SEEN/pwd"; git rev-parse HEAD >"$SEEN/head"; git remote >"$SEEN/remotes"; echo "the suite ran"'
  mkdir -p "$NIGHTS"
  touch "$NIGHTS/2026-10-31.json" "$NIGHTS/2026-10-31.log" "$NIGHTS/2026-11-01.json" "$NIGHTS/2026-11-01.log"
  head=$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)
  run_bin -0 lib/nightly-suite run
  [[ $output == *"2026-11-15: passed"* ]]
  [[ $(record '[.schema, .night, .head, .started_at, .ended_at, .outcome, .reason, .filed] | @json') == \
    "[\"nightly-suite/1\",\"2026-11-15\",\"$head\",\"2026-11-15T12:00:00Z\",\"2026-11-15T12:00:00Z\",\"passed\",null,false]" ]]
  [[ $(record '.failed_files | @json') == '[]' ]]
  [[ $(record .log) == "$NIGHTS/2026-11-15.log" ]]
  grep -qx 'the suite ran' "$NIGHTS/2026-11-15.log"
  [[ $(stat -c %a "$RECORD") == 600 ]]
  [[ $(cat "$SEEN/pwd") == */c && $(cat "$SEEN/head") == "$head" && -z $(cat "$SEEN/remotes") ]]
  [[ ! -e $NIGHTS/2026-10-31.json && ! -e $NIGHTS/2026-10-31.log ]]
  [[ -e $NIGHTS/2026-11-01.json && -e $NIGHTS/2026-11-01.log ]]
  nothing_left
}

@test "a suite that fails is recorded as failed, naming its files" {
  stand_in 'printf "%s\n" "ok tests/a.bats (3s)" "not ok tests/b.bats (4s)" \
    "not ok tests/c-d.bats (60s): stopped at its 1-minute limit" "--- tests/b.bats" "not ok 2 a test"; exit 1'
  run_bin -1 lib/nightly-suite run
  [[ $output == *"2026-11-15: failed"* ]]
  [[ $(record .outcome) == failed ]]
  [[ $(record '.failed_files | @json') == '["tests/b.bats","tests/c-d.bats"]' ]]
  [[ $(record .reason) == "tests/run bats exited 1" ]]
  nothing_left
}

@test "a night whose scratch directory cannot be removed keeps its result, and its log names the directory" {
  # rm fails on the run's own scratch directory alone, which the suite names as it runs: a match on
  # /tmp/n. would hit the test's own directory too when the nightly run runs this file.
  stand_in 'printf "%s\n" "$TMPDIR" >"$STUB_FIXTURES/rm.fail-on"
printf "%s\n" "not ok tests/b.bats (4s)" "not ok tests/c-d.bats (60s)"; exit 1'
  fails_on_call rm 'nothing yet'
  # The stubs' directory is first on PATH as it is, and TEAM_PATH_FIRST would take the sandbox's
  # uname off it while the library asks it.
  unset TEAM_PATH_FIRST
  run_bin lib/nightly-suite run
  echo 'nothing now' >"$STUB_FIXTURES/rm.fail-on"
  scratch=$(cat "$SEEN/tmpdir")
  [[ $scratch == /tmp/n.???? ]]
  rm -rf "${scratch:?}"
  [[ $status == 1 ]]
  [[ $(record .outcome) == failed ]]
  [[ $(record '.failed_files | @json') == '["tests/b.bats","tests/c-d.bats"]' ]]
  grep -qF "could not remove $scratch" "$NIGHTS/2026-11-15.log"
}

@test "a suite that exits 75 is recorded as not-run" {
  stand_in 'echo "no room for the suite tonight"; exit 75'
  run_bin -75 lib/nightly-suite run
  [[ $(record .outcome) == not-run ]]
  [[ $(record .reason) == "no room for the suite tonight" ]]
  nothing_left
}

@test "a build that fails is recorded as not-run, its log kept in the night's, and no suite runs" {
  # The line is teamd_path's, with cargo's last line and the clone's paths, which go with the night.
  stand_in true 'mkdir -p target
printf "%s\n" "error[E0425]: cannot find value" "could not compile teamd" >target/teamd-build.log
echo "cannot build teamd: could not read $PWD/Cargo.toml; the log: $PWD/target/teamd-build.log;" \
  "run cargo build --release --locked --bin teamd in $PWD" >&2
return 1'
  run_bin -75 lib/nightly-suite run
  [[ $(record .outcome) == not-run ]]
  assert_equal "$(record .reason)" "cannot build teamd: could not read Cargo.toml"
  grep -qxF 'error[E0425]: cannot find value' "$NIGHTS/2026-11-15.log"
  [[ ! -e $SEEN/pids ]]
}

@test "a suite that ignores TERM past the limit is recorded as timed-out" {
  # Its child takes a process group of its own, as a test file's does under timeout.
  stand_in "trap '' TERM; set -m; $HANGS"
  export TEAM_NIGHTLY_SUITE_LIMIT_SECONDS=8
  run_bin -1 lib/nightly-suite run
  [[ $(record .outcome) == timed-out ]]
  [[ $(record .ended_at) != null ]]
  nothing_left
}

@test "a lease lost mid-run stops the suite, recorded as stopped" {
  stand_in "$HANGS"
  make_machine laptop
  start_run
  steal_lease laptop home-pc
  # The last look at origin, which this machine would trust for a minute.
  rm -f "$STATE/probe.json"
  run_ends 1
  [[ $(record .outcome) == stopped ]]
  [[ $(record .reason) == *"lost the lease"* || $(record .reason) == *"laptop"* ]]
  nothing_left
}

@test "heartbeat-enabled gone mid-run stops the suite, recorded as stopped" {
  stand_in "$HANGS"
  start_run
  rm "$STATE/heartbeat-enabled"
  run_ends 1
  [[ $(record .outcome) == stopped ]]
  [[ $(record .reason) == *"heartbeat-enabled is gone"* ]]
  nothing_left
}

@test "team-heavy stop ends the suite, recorded as stopped" {
  stand_in "$HANGS"
  start_run
  run_bin -0 team-heavy stop
  run_ends 1
  [[ $(record .outcome) == stopped ]]
  [[ $(record .reason) == *"team-heavy"* ]]
  nothing_left
}

@test "TERM to the run itself ends the suite, recorded as stopped" {
  stand_in "$HANGS"
  start_run
  kill -TERM "$RUN"
  run_ends 1
  [[ $(record .outcome) == stopped ]]
  nothing_left
}

@test "a second run while one holds the lock exits 75 and changes no record" {
  stand_in "$HANGS"
  start_run
  cp "$RECORD" "$BATS_TEST_TMPDIR/record"
  [[ $(record .outcome) == null && $(record .ended_at) == null ]]
  run_bin -0 lib/nightly-suite status
  [[ $output == *"2026-11-15: running"* ]]
  run_bin -75 lib/nightly-suite run
  [[ $output == *"$NIGHTS/lock"* ]]
  run_bin -75 lib/nightly-suite run --detach
  cmp "$RECORD" "$BATS_TEST_TMPDIR/record"
  run_bin -0 team-heavy stop
  run_ends 1
  nothing_left
}

@test "what a suite that ends leaves behind goes with it: a process, read-only files" {
  # shellcheck disable=SC2016 # expanded by the stand-in
  stand_in '"${PAUSE_SLEEP:?}" 300 </dev/null >/dev/null 2>&1 & echo $! >>"$SEEN/pids"
mkdir -p "$TMPDIR/kept/inner" && touch "$TMPDIR/kept/inner/file" && chmod -R a-w "$TMPDIR/kept"'
  run_bin -0 lib/nightly-suite run
  nothing_left
}

# A process of the test's own, leading a group of its own, which no run may kill; its id in OTHER.
own_process() {
  python3 -c 'import os, sys
os.setsid()
os.execvp(sys.argv[1], sys.argv[1:])' "$PAUSE_SLEEP" 300 </dev/null >/dev/null 2>&1 3>&- &
  OTHER=$!
  local i
  for ((i = 0; i < 100; i++)); do
    [[ $(ps -o pgid= -p "$OTHER" | tr -d ' ') != "$OTHER" ]] || return 0
    pause 0.1
  done
  echo "process $OTHER leads no group of its own"
  return 1
}

# OTHER still runs; it ends here either way.
other_lived() {
  local stat
  stat=$(ps -o stat= -p "$OTHER" || true)
  kill -KILL "$OTHER" 2>/dev/null || true
  [[ -n $stat && $stat != Z* ]] || { echo "the test's own process $OTHER was killed"; return 1; }
}

@test "a run kills no process group that its suite's TMPDIR names" {
  own_process
  # As if the suite's group had ended and another had taken its id.
  stand_in "echo $OTHER >\"\$TMPDIR/group\""
  run_bin -0 lib/nightly-suite run
  other_lived
}

@test "a stop kills no process that took the id of one it saw under team-heavy" {
  own_process
  echo "$OTHER" >"$SEEN/other"
  # shellcheck disable=SC2016 # expanded by the stand-in
  stand_in 'echo $$ >"$SEEN/under"'"; $HANGS"
  # A ps that lists the test's process under the suite, and gives it one start time at the first
  # look and another at every later one, as when its id has passed on.
  type -P ps >"$STUB_FIXTURES/ps.real"
  stub_command ps
  stub_script ps <<'EOF'
real=$(<"$STUB_FIXTURES/ps.real")
other=$(<"$SEEN/other")
if [[ $* == "-A -o pid= -o ppid=" && -s $SEEN/under ]]; then
  "$real" "$@"
  echo "$other $(<"$SEEN/under")"
elif [[ $* == *lstart=* && ",${!#}," == *",$other,"* ]]; then
  start='Fri Jan  2 00:00:00 2026'
  if [[ ! -e $SEEN/looked ]]; then
    start='Thu Jan  1 00:00:00 2026'
    : >"$SEEN/looked"
  fi
  if [[ $* == *pid=,* ]]; then
    "$real" "$@" | awk -v other="$other" '$1 != other'
    echo "$other $start"
  else
    echo "$start"
  fi
else
  exec "$real" "$@"
fi
EOF
  export TEAM_NIGHTLY_SUITE_LIMIT_SECONDS=8 TEAM_NIGHTLY_SUITE_WATCH_SECONDS=300
  run_bin -1 lib/nightly-suite run
  [[ $(record .outcome) == timed-out ]]
  other_lived
  nothing_left
}

@test "run --detach returns at once, and its run ends with a record although its starter was killed" {
  # The suite also notes how a signal and a closed pipe end a process under it: 130 and 141 when
  # neither is ignored.
  # shellcheck disable=SC2016 # expanded by the stand-in
  stand_in 'bash -c "kill -INT \$\$"; echo $? >"$SEEN/int"
yes 2>/dev/null | head -n 1 >/dev/null; echo "${PIPESTATUS[0]}" >"$SEEN/pipe"
touch "$SEEN/started"; while [[ ! -e $SEEN/go ]]; do "${PAUSE_SLEEP:?}" 0.1; done'
  # The starter leads a process group of its own, as the heartbeat's step does, and stays.
  # shellcheck disable=SC2016 # expanded by the starter
  python3 -c 'import os, sys
os.setsid()
os.execvp(sys.argv[1], sys.argv[1:])' bash -c '"$1" run --detach >"$2" 2>&1; touch "$3"; "$PAUSE_SLEEP" 300' \
    starter "$CODE_CHECKOUT/bin/lib/nightly-suite" "$BATS_TEST_TMPDIR/run.out" "$SEEN/returned" 3>&- &
  starter=$!
  appears "$SEEN/returned"
  appears "$SEEN/started"
  grep -qF "$NIGHTS/2026-11-15.log" "$BATS_TEST_TMPDIR/run.out"
  [[ $(record .outcome) == null ]]
  kill -KILL -- "-$starter"
  gone_or_zombie "$starter"
  touch "$SEEN/go"
  local i
  for ((i = 0; i < 300; i++)); do
    [[ $(record .outcome) == null ]] || break
    pause 0.1
  done
  [[ $(record .outcome) == passed ]]
  [[ $(cat "$SEEN/int") == 130 && $(cat "$SEEN/pipe") == 141 ]]
  nothing_left
  # The next step files it.
  night_ends 2026-11-15
  run_bin -0 lib/nightly-suite step
  [[ $output == "nightly-suite: filed the night of 2026-11-15: passed" && $(record .filed) == true ]]
}

@test "the suite's TMPDIR is /tmp/n. and four characters, short enough for a test's teamd socket on macOS" {
  stand_in true
  run_bin -0 lib/nightly-suite run
  tmpdir=$(cat "$SEEN/tmpdir")
  [[ $tmpdir =~ ^/tmp/n\.[A-Za-z0-9]{4}$ ]]
  # A test numbered 999 under it: bats' run directory, the test's, its sandbox's home, and teamd's
  # socket there, with /tmp resolved as macOS resolves it. macOS takes 103 bytes.
  socket=/private$tmpdir/${BATS_RUN_TMPDIR##*/}/test/999/${HOME#"$BATS_TEST_TMPDIR"/}/.local/state/agent-team/run/teamd-0123456789ab.sock
  ((${#socket} <= 103)) || { echo "${#socket} bytes: $socket"; false; }
}

@test "status shows the latest night, or says there is none" {
  run_bin -0 lib/nightly-suite status
  [[ $output == "no night is recorded" ]]
  run_bin -0 lib/nightly-suite status --json
  [[ $output == null ]]
  stand_in 'echo "not ok tests/b.bats (4s)"; exit 1'
  mkdir -p "$NIGHTS"
  echo '{"night": "2026-11-14", "outcome": "passed"}' >"$NIGHTS/2026-11-14.json"
  run_bin -1 lib/nightly-suite run
  head=$(git -C "${CODE_CHECKOUT:?}" rev-parse --short=7 HEAD)
  run_bin -0 lib/nightly-suite status
  [[ ${lines[0]} == "2026-11-15: failed: tests/run bats exited 1" ]]
  [[ ${lines[1]} == "commit $head, started 2026-11-15T12:00:00Z, ended 2026-11-15T12:00:00Z" ]]
  [[ ${lines[2]} == "failed: tests/b.bats" ]]
  [[ ${lines[3]} == "log: $NIGHTS/2026-11-15.log" ]]
  run_bin -0 lib/nightly-suite status --json
  [[ $(jq -r '[.night, .outcome] | join(" ")' <<<"$output") == "2026-11-15 failed" ]]
  # A record with no end whose lock is free: the run died, which only a later step writes down.
  jq '.outcome = null | .ended_at = null | .reason = null' "$RECORD" >"$RECORD.new"
  mv "$RECORD.new" "$RECORD"
  run_bin -0 lib/nightly-suite status
  [[ ${lines[0]} == "2026-11-15: no end recorded, and no run holds the lock" ]]
}

# One step at <UTC time>.
step_at() {
  TEAM_NIGHTLY_SUITE_NOW=$1 run_bin -0 lib/nightly-suite step
}

# Wait up to 30 seconds for the run of <night> to record its end and let go of the lock.
night_ends() {
  local i
  for ((i = 0; i < 300; i++)); do
    if [[ -e $NIGHTS/$1.json && $(jq -r .outcome "$NIGHTS/$1.json") != null ]] &&
      flock -n "$NIGHTS/lock" true; then
      return 0
    fi
    pause 0.1
  done
  echo "no end of $1 within 30 s"
  cat "$NIGHTS"/*.log 2>/dev/null
  return 1
}

# Daniel's zone, in the team home's zone.json: zone_is <IANA name>
zone_is() {
  printf '{"zone": "%s"}\n' "$1" >"$TEAM_HOME/zone.json"
}

@test "step starts the night's run from 01:00 to 03:59 of Daniel's zone, once for that date, whatever the machine's zone" {
  stand_in true
  # Daniel's zone is ten hours behind UTC all year, so its date changes at 10:00 UTC, and the
  # machine's own zone, a quarter of the way round, agrees with neither.
  zone_is Pacific/Honolulu
  local -x TZ=Asia/Tokyo
  local at
  # 23:59 on the 15th, then 00:00, 00:59, 04:00 and 10:00 on the 16th.
  for at in 09:59:00 10:00:00 10:59:59 14:00:00 20:00:00; do
    step_at "2026-11-16T${at}Z"
    [[ -z $output ]]
  done
  [[ ! -e $NIGHTS/2026-11-15.json && ! -e $NIGHTS/2026-11-16.json ]]
  step_at 2026-11-16T11:00:00Z
  [[ $output == "nightly-suite: the run started; its output goes to $NIGHTS/2026-11-16.log" ]]
  night_ends 2026-11-16
  step_at 2026-11-16T11:05:00Z
  [[ $output != *"the run started"* ]]
  # 03:59 on the 17th.
  step_at 2026-11-17T13:59:00Z
  [[ $output == *"the run started; its output goes to $NIGHTS/2026-11-17.log"* ]]
  night_ends 2026-11-17
  [[ $(wc -l <"$SEEN/pids") == 2 ]]
}

@test "with no zone.json the window is UTC's, so the machine's zone moves nothing" {
  stand_in true
  local -x TZ=Pacific/Honolulu
  step_at 2026-11-16T00:59:00Z
  [[ -z $output && ! -e $NIGHTS/2026-11-16.json ]]
  step_at 2026-11-16T01:00:00Z
  [[ $output == *"the run started; its output goes to $NIGHTS/2026-11-16.log"* ]]
  night_ends 2026-11-16
}

@test "a run's night is the date of Daniel's zone at its start, and old nights go by that date" {
  stand_in true
  zone_is Pacific/Honolulu
  local -x TZ=Asia/Tokyo
  # 2026-11-16T03:00Z is 17:00 on the 15th in Honolulu and 12:00 on the 16th in Tokyo.
  export TEAM_NIGHTLY_SUITE_NOW=2026-11-16T03:00:00Z
  mkdir -p "$NIGHTS"
  # Fourteen nights back from the 15th is the 1st: older ones go, and the 1st stays, where the
  # machine's date, the 16th, would have removed it.
  touch "$NIGHTS/2026-10-31.json" "$NIGHTS/2026-10-31.log" "$NIGHTS/2026-11-01.json" "$NIGHTS/2026-11-01.log"
  run_bin -0 lib/nightly-suite run
  [[ $output == *"2026-11-15: passed"* ]]
  [[ -e $NIGHTS/2026-11-15.json && -e $NIGHTS/2026-11-15.log && ! -e $NIGHTS/2026-11-16.json ]]
  [[ $(jq -r .night "$NIGHTS/2026-11-15.json") == 2026-11-15 ]]
  [[ ! -e $NIGHTS/2026-10-31.json && ! -e $NIGHTS/2026-10-31.log ]]
  [[ -e $NIGHTS/2026-11-01.json && -e $NIGHTS/2026-11-01.log ]]
}

@test "run --detach names the log of Daniel's date" {
  stand_in true
  zone_is Pacific/Honolulu
  local -x TZ=Asia/Tokyo
  TEAM_NIGHTLY_SUITE_NOW=2026-11-16T03:00:00Z run_bin -0 lib/nightly-suite run --detach
  [[ $output == "nightly-suite: the run started; its output goes to $NIGHTS/2026-11-15.log" ]]
  night_ends 2026-11-15
}

@test "when Daniel's zone cannot be read, run and step refuse naming team zone's failure, and never run on UTC" {
  stand_in true
  zone_is Mars/Olympus
  local expected='nightly-suite: team zone: zone.json: zone: "Mars/Olympus" is not an IANA zone name (letters, digits, _, -, + and / only, one the zone database knows, in the database'\''s own spelling, as Asia/Taipei)'
  # 02:00 UTC, inside the window of UTC.
  export TEAM_NIGHTLY_SUITE_NOW=2026-11-16T02:00:00Z
  run_bin -1 lib/nightly-suite run
  [[ $output == "$expected" ]]
  run_bin -1 lib/nightly-suite run --detach
  [[ $output == "$expected" ]]
  run_bin -1 lib/nightly-suite step
  [[ $output == "$expected" ]]
  [[ ! -e $NIGHTS/2026-11-16.json && ! -e $NIGHTS/2026-11-16.log && ! -e $SEEN/pids ]]
}

@test "a step that cannot read Daniel's zone still files the nights and checks the records" {
  stand_in true
  zone_is Mars/Olympus
  mkdir -p "$NIGHTS"
  echo 'not a record' >"$NIGHTS/2026-11-10.json"
  run_bin -1 lib/nightly-suite step
  [[ $output == *"team zone: zone.json: zone:"* && $output == *"2026-11-10"* ]]
}

# The code checkout's origin names a GitHub repository, whose commit a bad night's item links.
github_origin() {
  git -C "${CODE_CHECKOUT:?}" remote set-url origin https://github.com/example/agent-team.git
}

# Wait up to 30 seconds for the note of <night>'s run to hold the process <pid>.
noted() {
  local i
  for ((i = 0; i < 300; i++)); do
    ! grep -q "^ *$2 " "$NIGHTS/$1.run" 2>/dev/null || return 0
    pause 0.1
  done
  echo "the run noted no process $2"
  return 1
}

# Kill the run start_run started, so that it writes no end and leaves its scratch directory, and its
# suite goes on.
run_dies() {
  kill -KILL "$RUN"
  wait "$RUN" || true
}

@test "step starts none while a run goes, ends what a dead run left and writes it down as died, and gives that date no second run" {
  # Its child takes a process group of its own, as a test file's does under timeout.
  stand_in "set -m; $HANGS"
  github_origin
  export TEAM_NIGHTLY_SUITE_NOW=2026-11-15T01:00:00Z
  start_run
  # In the next date's hours, while the run goes.
  step_at 2026-11-16T01:00:00Z
  [[ -z $output && ! -e $NIGHTS/2026-11-16.json && $(record .outcome) == null ]]
  noted 2026-11-15 "$(tail -n 1 "$SEEN/pids")"
  run_dies
  step_at 2026-11-15T01:05:00Z
  [[ ${lines[0]} == "nightly-suite: 2026-11-15: died" ]]
  [[ $output != *"the run started"* ]]
  [[ $(record '[.outcome, .ended_at, .reason] | join("; ")') == \
    "died; 2026-11-15T01:05:00Z; the run ended without writing its end" ]]
  [[ $(stat -c %a "$RECORD") == 600 ]]
  nothing_left
  [[ ! -e $NIGHTS/2026-11-15.run ]]
}

# The checkout step runs from for the item tests, at noon, when no step starts a run.
filing() {
  code_checkout
  github_origin
  HEAD_SHA=0123456789abcdef0123456789abcdef01234567
  COMMIT=https://github.com/example/agent-team/commit/$HEAD_SHA
  mkdir -p "$NIGHTS"
}

# A night's record, ended with <outcome> and not yet filed; an empty <outcome> is a run with no
# end: night <date> <outcome> [<reason>] [<failed file>...]
night() {
  jq -n --arg night "$1" --arg head "$HEAD_SHA" --arg outcome "$2" --arg reason "${3:-}" \
    --arg log "$NIGHTS/$1.log" '
    def or_null: if . == "" then null else . end;
    {schema: "nightly-suite/1", night: $night, head: $head, started_at: "\($night)T01:00:00Z",
     ended_at: (if $outcome == "" then null else "\($night)T02:00:00Z" end),
     outcome: ($outcome | or_null), reason: ($reason | or_null), failed_files: $ARGS.positional,
     log: $log, filed: false}' --args "${@:4}" >"$NIGHTS/$1.json"
}

# The coordinator's items, each without its id and what follows its where.
items() {
  "$CODE_CHECKOUT/bin/team-current" list | sed -E 's/^[0-9a-f]+ //; s/ \| review .*//'
}

# The item of a night <date> that ended as <what>.
item() {
  # shellcheck disable=SC2088 # the item says ~/ as it stands
  echo "next - The MacBook's nightly suite $2 on 0123456: read ~/.local/state/agent-team/nightly-suite/$1.log and open a task | $COMMIT"
}

@test "step ends only the very processes a dead run noted: the same id with the same start" {
  filing
  own_process
  local passed_on=$OTHER
  own_process
  night 2026-11-13 ""
  # The run's note: its scratch directory, team-heavy, and what was under it. team-heavy's id has
  # since passed on to a process that started at another time.
  # The directory is gone, and mktemp makes no such name.
  printf '%s\n' /tmp/n.---- "$passed_on Thu Jan  1 00:00:00 2026" \
    "$OTHER $(ps -o lstart= -p "$OTHER")" >"$NIGHTS/2026-11-13.run"
  run_bin -0 lib/nightly-suite step
  gone_or_zombie "$OTHER"
  [[ ! -e $NIGHTS/2026-11-13.run ]]
  OTHER=$passed_on
  other_lived
}

@test "step files a bad night as one item, due that day; the next bad night replaces it, passed closes it, stopped leaves it" {
  filing
  "$CODE_CHECKOUT/bin/team-current" add next - another thing --where https://example.com/thing --review
  local other="next - another thing | https://example.com/thing"

  night 2026-11-10 failed "tests/run bats exited 1" tests/a.bats tests/b.bats
  run_bin -0 lib/nightly-suite step
  [[ $output == "nightly-suite: filed the night of 2026-11-10: failed" ]]
  assert_equal "$(items)" "$other
$(item 2026-11-10 'failed: 2 files (a.bats, b.bats)')"
  run_bin -0 team-current due
  [[ $output == *"nightly suite failed: 2 files"*"review 2026-11-15"* && $output != *"another thing"* ]]
  [[ $(jq -r .filed "$NIGHTS/2026-11-10.json") == true ]]
  # Filed once.
  run_bin -0 lib/nightly-suite step
  [[ -z $output ]]

  night 2026-11-11 not-run 'error: linker `cc` | not found'
  run_bin -0 lib/nightly-suite step
  assert_equal "$(items)" "$other
$(item 2026-11-11 'could not run: error: linker `cc` / not found')"

  night 2026-11-12 timed-out "it ran past its limit of 18000 seconds"
  run_bin -0 lib/nightly-suite step
  assert_equal "$(items)" "$other
$(item 2026-11-12 'timed out')"

  # A run with no end and a free lock: this step writes it down as died, and files it.
  night 2026-11-13 ""
  run_bin -0 lib/nightly-suite step
  assert_equal "$(items)" "$other
$(item 2026-11-13 died)"

  night 2026-11-14 stopped "team-heavy stop ended it"
  run_bin -0 lib/nightly-suite step
  assert_equal "$(items)" "$other
$(item 2026-11-13 died)"
  [[ $(jq -r .filed "$NIGHTS/2026-11-14.json") == true ]]

  night 2026-11-15 passed
  run_bin -0 lib/nightly-suite step
  assert_equal "$(items)" "$other"
  [[ $(jq -r .filed "$NIGHTS/2026-11-15.json") == true ]]
}

# The one item's list line up to and with its where, as team-current measures it.
item_line() {
  "$CODE_CHECKOUT/bin/team-current" list | sed -E 's/^[0-9a-f]+ /- /; s/ \| review .*//'
}

@test "the item names as many of 200 failed files as its 300 characters hold, and cuts a long reason" {
  filing
  local files=()
  for i in {001..200}; do files+=("tests/a-rather-long-test-file-name-$i.bats"); done
  night 2026-11-14 failed "tests/run bats exited 1" "${files[@]}"
  run_bin -0 lib/nightly-suite step
  [[ $(item_line) == *"nightly suite failed: 200 files (a-rather-long-test-file-name-001.bats and 199 more) on 0123456: read "* ]]
  (($(item_line | jq -Rr length) <= 300))

  night 2026-11-15 not-run "$(printf 'x%.0s' {1..400})"
  run_bin -0 lib/nightly-suite step
  [[ $(item_line) == *"nightly suite could not run: xxxxxxxxxx"*"... on 0123456: read "* ]]
  (($(item_line | jq -Rr length) == 300))
}

@test "a step that stopped between the item and filed leaves one item after the next step" {
  filing
  night 2026-11-14 failed "tests/run bats exited 1" tests/a.bats
  # A team-current that adds as the real one does and then fails, as a step killed right after it.
  mv "$CODE_CHECKOUT/bin/team-current" "$CODE_CHECKOUT/bin/team-current.real"
  # shellcheck disable=SC2016 # expanded by the stand-in
  printf '#!/usr/bin/env bash\n"$(dirname "$0")/team-current.real" "$@" || exit\n[[ $1 != add ]]\n' \
    >"$CODE_CHECKOUT/bin/team-current"
  chmod +x "$CODE_CHECKOUT/bin/team-current"
  run_bin -1 lib/nightly-suite step
  mv "$CODE_CHECKOUT/bin/team-current.real" "$CODE_CHECKOUT/bin/team-current"
  [[ $(items) == "$(item 2026-11-14 'failed: 1 file (a.bats)')" ]]
  [[ $(jq -r .filed "$NIGHTS/2026-11-14.json") == false ]]

  run_bin -0 lib/nightly-suite step
  assert_equal "$(items)" "$(item 2026-11-14 'failed: 1 file (a.bats)')"
  [[ $(jq -r .filed "$NIGHTS/2026-11-14.json") == true ]]
}

@test "only the newest night is filed, so an older one never replaces its item, and a stopped one hides none" {
  filing
  night 2026-11-13 failed "tests/run bats exited 1" tests/old.bats
  night 2026-11-14 failed "tests/run bats exited 1" tests/new.bats
  run_bin -0 lib/nightly-suite step
  run_bin -0 lib/nightly-suite step
  [[ -z $output ]]
  assert_equal "$(items)" "$(item 2026-11-14 'failed: 1 file (new.bats)')"

  # A stopped night after one that is not filed yet leaves that one to be filed.
  night 2026-11-15 failed "tests/run bats exited 1" tests/later.bats
  night 2026-11-16 stopped "team-heavy stop ended it"
  run_bin -0 lib/nightly-suite step
  assert_equal "$(items)" "$(item 2026-11-15 'failed: 1 file (later.bats)')"
  [[ $(jq -r .filed "$NIGHTS/2026-11-15.json") == true ]]
  [[ $(jq -r .filed "$NIGHTS/2026-11-16.json") == true ]]
}

@test "a night's file that is no record fails the step, after the other nights are filed" {
  filing
  : >"$NIGHTS/2026-11-13.json"
  night 2026-11-14 failed "tests/run bats exited 1" tests/a.bats
  run_bin -1 lib/nightly-suite step
  [[ $output == *"$NIGHTS/2026-11-13.json is not a night's record: remove it"* ]]
  assert_equal "$(items)" "$(item 2026-11-14 'failed: 1 file (a.bats)')"
}

@test "a team-heavy killed from outside the run leaves its sampler to stop the suite" {
  stand_in "$HANGS"
  start_run
  noted 2026-11-15 "$(tail -n 1 "$SEEN/pids")"
  # The note's second line is team-heavy, its id and its start.
  local heavy
  read -r heavy _ <<<"$(sed -n 2p "$NIGHTS/2026-11-15.run")"
  kill -KILL "$heavy"
  run_ends 1
  [[ $(record .outcome) == failed ]]
  # The run's clean-up has no team-heavy to stop: team-heavy's sampler, which outlives it, stops
  # the suite at its next sample, before the run ends or after it.
  wait_for_condition 60 "the suite's process to end" process_ended "$(tail -n 1 "$SEEN/pids")"
}
