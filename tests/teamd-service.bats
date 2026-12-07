#!/usr/bin/env bats
# tests/helpers/teamd-for-tests and team-for-tests, the sandbox's TEAM_TEAMD and TEAM_CLI: a test's
# first append or team status starts its own teamd serve for its team home, later ones reuse it,
# teamd_test_stop ends it at once, and it ends by itself once idle, so no test needs a teardown.

load helpers/common

setup() {
  sandbox
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat >"$BATS_TEST_TMPDIR/bin/team-thread" <<SCRIPT
#!/usr/bin/env bash
set -euo pipefail
source "$REPO_ROOT/bin/lib/team.sh" "\$@"
ledger_append "\$1"
SCRIPT
  chmod +x "$BATS_TEST_TMPDIR/bin/team-thread"
}

# Append a thread event for task <task> to TEAM_HOME's ledger: thread <task>
thread() {
  run --separate-stderr "$BATS_TEST_TMPDIR/bin/team-thread" \
    "{\"ts\":\"2026-10-22T02:00:00Z\",\"task\":\"$1\",\"event\":\"conversation\",\"conversation\":\"1563\"}"
  assert_equal "$stderr" ""
  assert_equal "$status" 0
}

# The pid of the teamd serve of TEAM_HOME (under HOME) on stdout, or a failure when none serves it.
service_pid() {
  local key instance
  read -r key _ < <(printf %s "$(realpath "$TEAM_HOME")" | sha256sum)
  instance=$HOME/.local/state/agent-team/teamd-${key:0:12}.lock
  [[ -e $instance ]] && ! flock -n "$instance" true || return 1
  cat "$instance"
}

@test "a first append starts the test's one teamd serve, logging to the test's directory, and a second reuses it" {
  run service_pid
  assert_equal "$status" 1
  thread T1
  local first
  first=$(service_pid)
  kill -0 "$first"
  [[ -S $(echo "$XDG_RUNTIME_DIR"/agent-team/teamd-*.sock) ]]
  # Its stderr, where it says only warnings, goes to the test's directory.
  [[ -f $(echo "$BATS_TEST_TMPDIR"/teamd-*.log) ]]
  thread T2
  assert_equal "$(service_pid)" "$first"
  assert_equal "$(jq -r .task "$TEAM_HOME/ledger.jsonl" | paste -sd' ')" "T1 T2"
  # One log, of the one service started.
  assert_equal "$(find "$BATS_TEST_TMPDIR" -maxdepth 1 -name 'teamd-*.log' | wc -l)" 1
}

@test "a first team status starts the test's one teamd serve and is answered by it, and an append reuses it" {
  run service_pid
  assert_equal "$status" 1
  run_bin -0 --separate-stderr team status
  assert_equal "$stderr" ""
  local first
  first=$(service_pid)
  kill -0 "$first"
  thread T1
  assert_equal "$(service_pid)" "$first"
  run_bin -0 team status --help
  assert_equal "$(service_pid)" "$first"
}

@test "team status --help starts no service" {
  run_bin -0 team status --help
  run service_pid
  assert_equal "$status" 1
}

@test "two team homes in one test get two services, each appending to its own ledger" {
  thread T1
  local first second
  first=$(service_pid)
  mkdir -p "$BATS_TEST_TMPDIR/other"
  : >"$BATS_TEST_TMPDIR/other/ledger.jsonl"
  TEAM_HOME=$BATS_TEST_TMPDIR/other thread T2
  second=$(TEAM_HOME=$BATS_TEST_TMPDIR/other service_pid)
  [[ $first != "$second" ]]
  kill -0 "$first"
  kill -0 "$second"
  assert_equal "$(jq -r .task "$TEAM_HOME/ledger.jsonl")" T1
  assert_equal "$(jq -r .task "$BATS_TEST_TMPDIR/other/ledger.jsonl")" T2
  TEAM_HOME=$BATS_TEST_TMPDIR/other teamd_test_stop
}

@test "teamd_test_stop ends the home's service at once, and the next append starts another" {
  teamd_test_stop
  thread T1
  local first
  first=$(service_pid)
  teamd_test_stop
  run kill -0 "$first"
  assert_equal "$status" 1
  run service_pid
  assert_equal "$status" 1
  [[ ! -e $(echo "$XDG_RUNTIME_DIR"/agent-team/teamd-*.sock) ]]
  thread T2
  [[ $(service_pid) != "$first" ]]
  assert_equal "$(jq -r .task "$TEAM_HOME/ledger.jsonl" | paste -sd' ')" "T1 T2"
}

@test "files_state and home_files hold while the service logs, stops and another starts, and see every other file of the team home and HOME change" {
  thread T1
  local state=$HOME/.local/state/agent-team first before home file
  first=$(service_pid)
  before=$(files_state) home=$(home_files)
  # The first service logs its stop, and the second takes the instance lock and logs its start.
  teamd_test_stop
  "$TEAM_CLI" status >/dev/null
  [[ $(service_pid) != "$first" ]]
  assert_equal "$(files_state)" "$before"
  assert_equal "$(home_files)" "$home"
  # Its neighbours still count, in the state directory and in its logs' directory too.
  for file in "$TEAM_HOME/ledger.jsonl" "$HOME/a-file" "$state/a-file" "$state/teamd/a-file"; do
    before=$(files_state) home=$(home_files)
    echo changed >>"$file"
    assert_contains "$(diff <(echo "$before") <(files_state))" "  $file"
    assert_contains "$(diff <(echo "$home") <(home_files))" "  $file"
  done
}

@test "with_lifecycle_from stops the service, so the next append's service reads the cutover" {
  thread T1
  local first
  first=$(service_pid)
  with_lifecycle_from null
  run kill -0 "$first"
  assert_equal "$status" 1
}

@test "a service that cannot start is said with its log's last line and its exit, nothing appended" {
  printf '{"ts":"2026-10-22T02:00:00Z","task":"T1","event":"conversation"' >"$TEAM_HOME/ledger.jsonl"
  run --separate-stderr "$TEAM_TEAMD" ledger append --writer team-thread \
    <<<'{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"conversation","conversation":"1563"}'
  assert_equal "$status" 70
  assert_equal "$output" ""
  assert_equal "$stderr" "the ledger's last line is torn at byte 0: append nothing until it is mended by hand"
  run service_pid
  assert_equal "$status" 1
}

@test "the service holds none of the test's descriptors and ends by itself once idle" {
  thread T1
  local pid tick
  pid=$(service_pid)
  if [[ -d /proc/$pid/fd ]]; then
    # Bats waits for every holder of its fd 3 before it ends a test, so the service must hold none of
    # the launcher's descriptors but its log.
    [[ ! -e /proc/$pid/fd/3 || $(readlink "/proc/$pid/fd/3") != "$(readlink /proc/$$/fd/3)" ]]
  fi
  # --idle-exit 10: gone within 15 seconds of its last request.
  for ((tick = 0; tick < 150; tick++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  run kill -0 "$pid"
  assert_equal "$status" 1
  [[ ! -e $(echo "$XDG_RUNTIME_DIR"/agent-team/teamd-*.sock) ]]
}

@test "the launcher and its service run none of the test's stubs, so a stub sleep counting a script's looks sees no call of theirs" {
  stub_command sleep flock sha256sum setsid tail
  : >"$STUB_CALLS/curl.log"
  thread T1
  thread T2
  assert_equal "$(jq -r .task "$TEAM_HOME/ledger.jsonl" | paste -sd' ')" "T1 T2"
  assert_equal "$(stub_calls sleep)$(stub_calls flock)$(stub_calls sha256sum)$(stub_calls setsid)$(stub_calls tail)$(stub_calls curl)" ""
}

@test "an append that arrives as the service stops for being idle waits for it to go and starts another" {
  # Each round waits for the service to log its idle stop, then appends at once, while it may still
  # hold its instance lock with its socket gone.
  # shellcheck disable=SC2030 # each test is a subshell of its own
  export TEAMD_TEST_IDLE_EXIT=1
  local round seen tick
  for ((round = 1; round <= 20; round++)); do
    seen=$(cat "$HOME"/.local/state/agent-team/teamd/teamd.log.* 2>/dev/null | grep -c 'no request for 1 seconds') || true
    thread "T$round"
    for ((tick = 0; tick < 500; tick++)); do
      (($(cat "$HOME"/.local/state/agent-team/teamd/teamd.log.* | grep -c 'no request for 1 seconds') > seen)) && break
      sleep 0.01
    done
  done
  assert_equal "$(jq -c .task "$TEAM_HOME/ledger.jsonl" | wc -l)" 20
}

@test "the service a launcher found stays up for its client, however little of its idle time was left" {
  # shellcheck disable=SC2031 # each test is a subshell of its own
  export TEAMD_TEST_IDLE_EXIT=5
  # A client that connects 3 seconds after the launcher looked for the service, 3 seconds after the
  # first status: past the end of the idle time that status started, within the one the look starts,
  # with 2 seconds to spare for a loaded machine.
  cat >"$BATS_TEST_TMPDIR/bin/late-team" <<SCRIPT
#!/usr/bin/env bash
sleep 3
exec "$TEAM_CLI_FOR_TESTS" "\$@"
SCRIPT
  chmod +x "$BATS_TEST_TMPDIR/bin/late-team"
  run_bin -0 team status
  sleep 3
  TEAM_CLI_FOR_TESTS=$BATS_TEST_TMPDIR/bin/late-team run_bin -0 --separate-stderr team status
  assert_equal "$stderr" ""
}

@test "an append while the instance lock is held with no socket, as a stopping service holds it, waits for the lock and starts a service" {
  local instance holder
  instance=$(teamd_test_instance)
  mkdir -p "${instance%/*}"
  flock "$instance" sleep 2 3>&- &
  holder=$!
  until [[ -e $instance ]] && ! flock -n "$instance" true; do sleep 0.01; done
  thread T1
  assert_equal "$(jq -r .task "$TEAM_HOME/ledger.jsonl")" T1
  wait "$holder"
}
