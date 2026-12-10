#!/usr/bin/env bats
# bin/lib/nightly-suite: the nightly run of the bats suite on the Mac that holds the team. The
# suite it runs here is a small stand-in checkout's tests/run, never the real one, and the sandbox
# says it is macOS and 2026-11-15.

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

@test "a suite that exits 75 is recorded as not-run" {
  stand_in 'echo "no room for the suite tonight"; exit 75'
  run_bin -75 lib/nightly-suite run
  [[ $(record .outcome) == not-run ]]
  [[ $(record .reason) == "no room for the suite tonight" ]]
  nothing_left
}

@test "a build that fails is recorded as not-run, with the build's last line, and no suite runs" {
  stand_in true 'echo "cannot build teamd: error[E0425]; the log: x" >&2; return 1'
  run_bin -75 lib/nightly-suite run
  [[ $(record .outcome) == not-run ]]
  [[ $(record .reason) == "cannot build teamd: error[E0425]; the log: x" ]]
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
