#!/usr/bin/env bats
# tests/helpers/leftovers.bash: once a bats file's tests have ended, every process they left
# running is ended before bats removes the run directory, and a test that left one no helper
# starts, still running after the grace time, is named.
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own

load helpers/common

setup() {
  sandbox
}

# inner_bats <line>...: bats run on a file of those lines under one that loads these helpers, its
# run directory made in $BATS_TEST_TMPDIR/inner-tmp, empty. The lines are arguments, since bats
# rewrites a line of this file that begins with @test.
inner_bats() {
  local file=$BATS_TEST_TMPDIR/inner.bats
  printf '%s\n' "load '$TESTS_DIR/helpers/common'" "$@" >"$file"
  mkdir "$BATS_TEST_TMPDIR/inner-tmp"
  TMPDIR=$BATS_TEST_TMPDIR/inner-tmp run "$TESTS_DIR/vendor/bats-core/bin/bats" "$file"
}

# ended <pid file>: the process whose pid the file holds is not running.
ended() {
  local pid
  pid=$(<"$1")
  [[ $pid =~ ^[0-9]+$ ]] || { echo "$1 holds no pid: $pid" >&2 && return 1; }
  gone_or_zombie "$pid"
}

# teamd's log rotates daily, and the first line it writes on a new UTC day opens that day's file,
# making the directories above it again: after bats removed them, or while it does, which fails the
# file with "rm: cannot remove '.../test': Directory not empty" though every test passed.
@test "a teamd a test left running is ended with its file, so its first line of a new UTC day makes nothing under the removed run directory" {
  local shim=$BATS_TEST_TMPDIR/clockshift.so now ahead pid tick
  [[ $(uname -s) == Linux ]] || skip "the clock shim is Linux's"
  cc -shared -fPIC -O2 -o "$shim" "$TESTS_DIR/helpers/clockshift.c" -ldl
  # The teamd the inner test starts reads 3 seconds before midnight UTC, and logs that it stops
  # once idle for 5.
  now=$(CLOCKSHIFT_SECONDS=0 date +%s)
  ahead=$(((now / 86400 + 1) * 86400 - now - 3))
  export PID_FILE=$BATS_TEST_TMPDIR/teamd.pid
  inner_bats 'setup() { sandbox; }' \
    '@test "starts a teamd" {' \
    "  LD_PRELOAD='$shim' CLOCKSHIFT_SECONDS=$ahead TEAMD_TEST_IDLE_EXIT=5 \"\$TEAM_CLI\" status >/dev/null" \
    '  cp "$(teamd_test_instance)" "$PID_FILE"' \
    '}'
  assert_equal "$status" 0
  pid=$(<"$PID_FILE")
  for ((tick = 0; tick < 200; tick++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  ended "$PID_FILE"
  assert_equal "$(find "$BATS_TEST_TMPDIR/inner-tmp" -mindepth 1)" ""
}

@test "the services the helpers start, teamd, the door and the stub Discord, are ended with their file, and no test is named for them" {
  export PIDS=$BATS_TEST_TMPDIR/pids
  mkdir "$PIDS"
  inner_bats 'setup() { sandbox; discord_stub; }' \
    '@test "starts all three" {' \
    '  "$TESTS_DIR/helpers/door-for-tests"' \
    '  cp "$(teamd_test_instance)" "$PIDS/teamd"' \
    '  cp "$BATS_TEST_TMPDIR/door-discord.pid" "$PIDS/door"' \
    '  own_pids | while read -r pid; do [[ $(ps -o args= -p "$pid") != *helpers/discord-stub* ]] || echo "$pid"; done >"$PIDS/stub"' \
    '}'
  assert_equal "$status" 0
  assert_equal "$output" $'1..1\nok 1 starts all three'
  # The stub Discord ends by itself soon after its test's shell, the other two only once idle for
  # 10 seconds.
  local service
  for service in teamd door; do
    run -1 kill -0 "$(<"$PIDS/$service")"
  done
  ended "$PIDS/stub"
}

@test "a test that leaves a process running fails its file, named with the process, which is ended" {
  export PID_FILE=$BATS_TEST_TMPDIR/left.pid
  export TESTS_LEFTOVER_SECONDS=1
  # Under a time limit of 300 seconds, the sleep the test leaves has the command line of the one
  # bats' own countdown runs.
  BATS_TEST_TIMEOUT=300 inner_bats '@test "passes and cleans up" { true; }' \
    "@test \"leaves a sleep behind: it's here\" {" \
    '  sleep 300 >/dev/null 2>&1 3>&- &' \
    '  echo $! >"$PID_FILE"' \
    '}' \
    '@test "leaves a re-run of end_test_processes behind" {' \
    '  sleep 300 >/dev/null 2>&1 3>&- &' \
    '  echo $! >"$PID_FILE.plain"' \
    '}'
  assert_equal "$status" 1
  assert_contains "$output" "ok 2 leaves a sleep behind: it's here"
  assert_contains "$output" "not ok 4 teardown_file failed"
  assert_contains "$output" "test 2, \"leaves a sleep behind: it's here\", left a process running: $(<"$PID_FILE") sleep 300"
  # bats keeps the _ of a name with no punctuation but _ and - encoded twice over.
  assert_contains "$output" "test 3, \"leaves a re-run of end_test_processes behind\", left a process running: $(<"$PID_FILE.plain") sleep 300"
  refute_named "passes and cleans up"
  ended "$PID_FILE"
  ended "$PID_FILE.plain"
}

# refute_named <test name>: the last run names no process that test left.
refute_named() {
  [[ $output != *"\"$1\", left a process"* ]] || { echo "$output" >&2 && return 1; }
}

# bats' time limit countdown starts its sleep before it sets the trap that ends the sleep with it,
# so a test that ends in between leaves that sleep behind, with the test's environment. A KILL of
# the countdown leaves the same.
@test "the sleep bats' own time limit countdown leaves is ended with its file, and no test is named for it" {
  export PID_FILE=$BATS_TEST_TMPDIR/left.pid
  export TESTS_LEFTOVER_SECONDS=1
  BATS_TEST_TIMEOUT=300 inner_bats '@test "ends before its countdown has set its trap" {' \
    '  local tick' \
    '  for ((tick = 0; tick < 500; tick++)); do' \
    '    ! pgrep -P "$BATS_killer_pid" -x sleep >"$PID_FILE" || break' \
    '    pause 0.01' \
    '  done' \
    '  disown "$BATS_killer_pid"' \
    '  kill -KILL "$BATS_killer_pid"' \
    '}'
  assert_equal "$status" 0
  assert_equal "$output" $'1..1\nok 1 ends before its countdown has set its trap'
  ended "$PID_FILE"
}

@test "a process that ends by itself soon after its file's tests is waited for and no test is named" {
  export PID_FILE=$BATS_TEST_TMPDIR/left.pid
  inner_bats '@test "leaves a short sleep" {' \
    '  sleep 1 >/dev/null 2>&1 3>&- &' \
    '  echo $! >"$PID_FILE"' \
    '}'
  assert_equal "$status" 0
  assert_equal "$output" $'1..1\nok 1 leaves a short sleep'
  run -1 kill -0 "$(<"$PID_FILE")"
}
