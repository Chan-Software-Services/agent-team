#!/usr/bin/env bats
# tests/helpers/teamd-for-tests and team-for-tests, the sandbox's TEAM_TEAMD and TEAM_CLI: a test's
# first append or team status starts its own teamd serve for its team home, later ones reuse it,
# teamd_test_stop ends it at once, and it ends by itself once idle, so no test needs a teardown.
# Last, teamd service ensure and status over the sandbox's fake systemd: the door's token, then the
# units agent-team-teamd and agent-team-door-discord, and a door-discord that is not built.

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

# Append a walk-message, a kind team-thread writes, for task <task> to TEAM_HOME's ledger:
# thread <task>
thread() {
  run --separate-stderr "$BATS_TEST_TMPDIR/bin/team-thread" \
    "{\"ts\":\"2026-10-22T02:00:00Z\",\"task\":\"$1\",\"event\":\"walk-message\",\"message\":\"1563\"}"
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
  [[ -S $(teamd_test_socket) ]]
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

@test "a call of teamd's gate is left a name and a probe as a watch leaves them, never over the test's own, and no other call is" {
  local name=$HOME/.config/agent-team/machine probe=$HOME/.local/state/agent-team/probe.json age
  printf 'the text\n' >"$BATS_TEST_TMPDIR/q.md"
  rm -f "$name"
  run_bin -0 team status
  TEAMD_TEST_PROBE=none run_bin -1 team post T9 --file "$BATS_TEST_TMPDIR/q.md"
  [[ ! -e $name && ! -e $probe ]]

  # T9 has no thread, so the post is refused whatever the gate finds.
  run_bin -1 team post T9 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(<"$name")" home-pc
  assert_equal "$(jq -c 'del(.checked_at)' "$probe")" '{"reachable":true,"tip":null,"lease":null,"seeded":true}'
  age=$(jq -r 'now - (.checked_at | fromdate) | floor' "$probe")
  ((age >= 65 && age < 95))

  jq -c '.checked_at = "2026-10-22T14:00:00Z"' "$probe" >"$probe.old"
  mv "$probe.old" "$probe"
  run_bin -1 team post T9 --file "$BATS_TEST_TMPDIR/q.md"
  age=$(jq -r 'now - (.checked_at | fromdate) | floor' "$probe")
  ((age >= 65 && age < 95))

  assert_equal "$(state_but_teamd)" ""
  [[ $(home_files) != *probe.json* ]]

  echo laptop >"$name"
  echo '{"checked_at": "2026-10-22T14:00:00Z", "reachable": false}' >"$probe"
  run_bin -1 team post T9 --file "$BATS_TEST_TMPDIR/q.md"
  assert_equal "$(<"$name")" laptop
  assert_equal "$(<"$probe")" '{"checked_at": "2026-10-22T14:00:00Z", "reachable": false}'
  assert_equal "$(state_but_teamd)" probe.json
  [[ $(home_files) == *probe.json* ]]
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
  [[ ! -e $(teamd_test_socket) ]]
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

# The process state teamd_test_stop waits on is the machine's, never a test's ps: a stub ps that
# answers every pid as a live sleeper would keep the wait going for as long as the test lasts.
@test "teamd_test_stop ends the home's service when the test stubs ps, reading the machine's process state" {
  thread T1
  local first
  first=$(service_pid)
  stub_command ps
  stub_reply ps "  500     1 sleep 300"
  teamd_test_stop
  run -1 kill -0 "$first"
  run service_pid
  assert_equal "$status" 1
}

# The fake service manager's stop waits for the main process, however long it takes, as systemd's
# stop does: the per-test timeout bounds it.
@test "the fake systemctl stop waits for a main process that exits 12 seconds after TERM" {
  fake_service_managers
  local units=$HOME/.config/systemd/user program=$BATS_TEST_TMPDIR/slow-door pid
  mkdir -p "$units"
  printf '#!%s\ntrap %q TERM\n%q 300 &\nwait\n' "$(command -v bash)" "kill \$!; $PAUSE_SLEEP 12; exit 0" "$PAUSE_SLEEP" >"$program"
  chmod +x "$program"
  printf '[Service]\nExecStart=%s serve\n' "$program" >"$units/agent-team-door-discord.service"
  run -0 systemctl --user start agent-team-door-discord.service
  pid=$(<"$HOME/.fake-systemd/agent-team-door-discord.service.MainPID")
  kill -0 "$pid"
  run -0 systemctl --user stop agent-team-door-discord.service
  run -1 kill -0 "$pid"
}

# A stand-in for a service that lets its instance lock go on TERM and takes <seconds> more to exit:
# fake_slow_service <instance> <sleep> <seconds>, which holds the lock, writes its pid there and
# stays, with the pid of the <sleep> it stays on in <instance>.sleeper. It waits once, on that sleep
# by its id, so it ends by itself when the sleep ends, 30 seconds on, with no TERM, as a run killed
# before its stop leaves it.
fake_slow_service() {
  bash -c '
    exec 9>"$1"
    flock -n 9
    echo $$ >&9
    trap "exec 9>&- ; \"\$2\" \$3 ; kill \$! ; exit 0" TERM
    "$2" 30 9>&- 3>&- &
    echo $! >"$1.sleeper"
    wait $!
  ' fake-service "$1" "$2" "$3" 3>&- &
}

# slow_stop_test <seconds>: a stand-in service lets its lock go on TERM and exits <seconds> later,
# and teamd_test_stop must return only once it has.
slow_stop_test() {
  local instance pid tick sleeper
  instance=$(teamd_test_instance)
  mkdir -p "$(dirname "$instance")"
  fake_slow_service "$instance" "$PAUSE_SLEEP" "$1"
  for ((tick = 0; tick < 100; tick++)); do
    if [[ -s $instance.sleeper ]] && ! flock -n "$instance" true; then break; fi
    pause 0.05
  done
  read -r pid <"$instance"
  read -r sleeper <"$instance.sleeper"
  kill -0 "$pid"
  teamd_test_stop
  run -1 kill -0 "$pid"
  # The stand-in ends the sleep it started, so the test leaves nothing running.
  gone_or_zombie "$sleeper"
}

@test "teamd_test_stop returns once a service that lets its lock go before it exits has exited" {
  slow_stop_test 1
}

# A real teamd's stop is bounded by its drain, loops, writer, lease watch, connections and runtime,
# not by a few seconds, and a loaded machine stretches it, so the helper waits on the exit and no
# clock.
@test "teamd_test_stop waits for a service that exits more than 5 seconds after TERM" {
  slow_stop_test 7
}

@test "a stand-in service ends by itself once its sleeper ends, with no TERM" {
  local instance pid sleeper tick
  instance=$(teamd_test_instance)
  mkdir -p "$(dirname "$instance")"
  fake_slow_service "$instance" "$PAUSE_SLEEP" 1
  for ((tick = 0; tick < 100; tick++)); do
    if [[ -s $instance.sleeper ]] && ! flock -n "$instance" true; then break; fi
    pause 0.05
  done
  read -r pid <"$instance"
  read -r sleeper <"$instance.sleeper"
  kill -0 "$pid"
  kill "$sleeper"
  gone_or_zombie "$pid"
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
  echo '{"ts":"2026-10-22T02:00:00Z","task":"T1","event":"conversation","v":3}' >"$TEAM_HOME/ledger.jsonl"
  run --separate-stderr "$TEAM_TEAMD" ledger append --writer team-thread \
    <<<'{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" 75
  assert_equal "$output" ""
  assert_equal "$stderr" "line 1 is schema version 3, newer than this team-model's 2: build the current teamd"
  run service_pid
  assert_equal "$status" 1
}

@test "a service that takes over 5 seconds to start, as on a loaded CI runner, is waited for" {
  local slow=$BATS_TEST_TMPDIR/slow-teamd
  printf '#!%s\nif [[ $1 == serve ]]; then %q 6; fi\nexec %q "$@"\n' "$(command -v bash)" "$PAUSE_SLEEP" "$TEAMD_FOR_TESTS" >"$slow"
  chmod +x "$slow"
  TEAMD_FOR_TESTS=$slow run_bin -0 --separate-stderr team status
  assert_equal "$stderr" ""
  kill -0 "$(service_pid)"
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
  [[ ! -e $(teamd_test_socket) ]]
}

@test "the launcher and its service run none of the test's stubs, so a stub sleep counting a script's looks sees no call of theirs" {
  stub_command sleep flock sha256sum setsid tail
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
  local instance holder tries=0
  instance=$(teamd_test_instance)
  mkdir -p "${instance%/*}"
  flock "$instance" sleep 2 3>&- &
  holder=$!
  until [[ -e $instance ]] && ! flock -n "$instance" true || ((++tries > 3000)); do sleep 0.01; done
  [[ -e $instance ]] && ! flock -n "$instance" true || { echo "the lock holder never held $instance" >&2; return 1; }
  thread T1
  assert_equal "$(jq -r .task "$TEAM_HOME/ledger.jsonl")" T1
  wait "$holder"
}

# The user units teamd service ensure writes, under the fake systemd's HOME.
units() {
  echo "$HOME/.config/systemd/user"
}

@test "teamd service ensure writes the door's token, then installs, starts and keeps current both units, and status names both" {
  fake_service_managers
  local token=$HOME/.local/state/agent-team/doors/discord.token
  [[ ! -e $token ]]
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service ensure
  assert_equal "$stderr" ""
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' "teamd installed and started as agent-team-teamd" \
    "door-discord installed and started as agent-team-door-discord")"
  # The token first, 32 bytes as hex, 0600.
  [[ $(cat "$token") =~ ^[0-9a-f]{64}$ ]]
  assert_equal "$(stat -c %a "$token")" 600
  # teamd's unit gives systemd the stop limit, so its drain is not killed.
  grep -qx 'TimeoutStopSec=330' "$(units)/agent-team-teamd.service"
  # The door's unit runs the checkout's door-discord serve on the team home and teamd's runtime
  # directory, with no watchdog and no stop limit.
  local door
  door=$(units)/agent-team-door-discord.service
  grep -qx "ExecStart=$REPO_ROOT/target/release/door-discord serve" "$door"
  grep -qxF "Environment=\"TEAM_HOME=$TEAM_HOME\"" "$door"
  grep -qxF "Environment=\"TEAM_RUNTIME_DIR=$XDG_RUNTIME_DIR/agent-team\"" "$door"
  grep -qx 'Type=exec' "$door"
  run grep -c '^Watchdog\|^Environment="PATH=\|^TimeoutStopSec' "$door"
  assert_equal "$output" 0
  [[ -e $HOME/.fake-systemd/agent-team-teamd.service.active && -e $HOME/.fake-systemd/agent-team-door-discord.service.active ]]
  assert_equal "$(stub_calls systemctl | grep -E '"(enable|start|restart)"')" "$(printf '%s\n' \
    '["--user","enable","agent-team-teamd.service"]' '["--user","start","agent-team-teamd.service"]' \
    '["--user","enable","agent-team-door-discord.service"]' '["--user","start","agent-team-door-discord.service"]')"
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service status --json
  assert_equal "$status" 0
  assert_equal "$(jq -c '[.installed, .active, .door_discord.installed, .door_discord.active]' <<<"$output")" \
    '[true,true,true,true]'
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service status
  assert_equal "$status" 0
  assert_equal "$(grep -c '^teamd ' <<<"$output") $(grep -c '^door-discord ' <<<"$output")" "4 3"
  assert_equal "$(grep '^door-discord installed' <<<"$output")" "door-discord installed: yes"
  # Again: both current, nothing started.
  : >"$STUB_CALLS/systemctl.log"
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service ensure
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' "teamd is running and current" "door-discord is running and current")"
  assert_equal "$(stub_calls systemctl | grep -E '"(enable|start|restart)"')" ""
  # Stopped by hand, the door alone is started again; its token is kept.
  local kept
  kept=$(cat "$token")
  rm "$HOME/.fake-systemd/agent-team-door-discord.service.active"
  : >"$STUB_CALLS/systemctl.log"
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service ensure
  assert_equal "$status" 0
  assert_equal "${lines[1]}" "door-discord started"
  assert_equal "$(stub_calls systemctl | grep -E '"(enable|start|restart)"')" '["--user","start","agent-team-door-discord.service"]'
  assert_equal "$(cat "$token")" "$kept"
  # An older door unit is rewritten and its door restarted.
  sed -i 's/ serve$/ serve --old/' "$door"
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service ensure
  assert_equal "$status" 0
  assert_equal "${lines[1]}" "door-discord's unit rewritten and door-discord restarted"
  grep -qx "ExecStart=$REPO_ROOT/target/release/door-discord serve" "$door"
  # A door's unit from before it was told teamd's runtime directory, with TEAM_HOME alone, is
  # rewritten and its door restarted, and then it is current.
  sed -i '/^Environment="TEAM_RUNTIME_DIR=/d' "$door"
  : >"$STUB_CALLS/systemctl.log"
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service ensure
  assert_equal "$status" 0
  assert_equal "${lines[1]}" "door-discord's unit rewritten and door-discord restarted"
  assert_equal "$(stub_calls systemctl | grep -E '"(enable|start|restart)"')" "$(printf '%s\n' \
    '["--user","enable","agent-team-door-discord.service"]' '["--user","restart","agent-team-door-discord.service"]')"
  grep -qxF "Environment=\"TEAM_RUNTIME_DIR=$XDG_RUNTIME_DIR/agent-team\"" "$door"
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service ensure
  assert_equal "$status" 0
  assert_equal "${lines[1]}" "door-discord is running and current"
}

@test "teamd service ensure with no door-discord binary ensures teamd, names the door's build as the fix and installs no door" {
  fake_service_managers
  local code
  code=$(realpath "$BATS_TEST_TMPDIR")/code
  mkdir -p "$code/target/release"
  ln -s "$TEAMD_FOR_TESTS" "$code/target/release/teamd"
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service ensure --code "$code"
  assert_equal "$status" 1
  assert_equal "$output" "teamd installed and started as agent-team-teamd"
  assert_equal "$stderr" "target/release/door-discord is not built; run cargo build --release --locked --bin door-discord in $code"
  [[ ! -e $(units)/agent-team-door-discord.service ]]
  assert_equal "$(stub_calls systemctl | grep -E '"(enable|start|restart)".*door')" ""
}

# teamd service ensure on TEAM_HOME with the checkout's binaries, as run sets status, output and
# stderr.
ensure() {
  run --separate-stderr env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service ensure "$@"
}

# The current: line teamd service status gives the unit <program>, failing when the status fails.
current_line() {
  local said
  said=$(env TEAM_HOME="$TEAM_HOME" "$TEAMD_FOR_TESTS" service status)
  grep "^$1 current: " <<<"$said"
}

@test "teamd service ensure rewrites and restarts a unit systemd has not reloaded or does not call enabled, which status calls not current" {
  fake_service_managers
  ensure
  assert_equal "$status" 0
  local stale="current: no, its unit is not this checkout's, is newer than its process, is not the one systemd loaded or enabled, or, on macOS, is not the one launchd loaded (teamd service ensure rewrites it)"
  # teamd's unit was replaced after systemd last read it: the file is the wanted one, systemd runs
  # another.
  echo '[Service]' >"$HOME/.fake-systemd/agent-team-teamd.service.loaded"
  assert_equal "$(current_line teamd)" "teamd $stale"
  : >"$STUB_CALLS/systemctl.log"
  ensure
  assert_equal "$stderr" ""
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' "teamd's unit rewritten and teamd restarted" "door-discord is running and current")"
  assert_equal "$(stub_calls systemctl | grep -E '"(daemon-reload|enable|restart)"')" "$(printf '%s\n' \
    '["--user","daemon-reload"]' '["--user","enable","agent-team-teamd.service"]' '["--user","restart","agent-team-teamd.service"]')"
  assert_equal "$(current_line teamd)" "teamd current: yes"
  ensure
  assert_equal "$output" "$(printf '%s\n' "teamd is running and current" "door-discord is running and current")"
  # The door's unit is disabled, as a systemctl --user disable without --now leaves it running.
  rm "$HOME/.fake-systemd/agent-team-door-discord.service.enabled"
  assert_equal "$(current_line door-discord)" "door-discord $stale"
  ensure
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' "teamd is running and current" "door-discord's unit rewritten and door-discord restarted")"
  [[ -e $HOME/.fake-systemd/agent-team-door-discord.service.enabled ]]
  ensure
  assert_equal "$output" "$(printf '%s\n' "teamd is running and current" "door-discord is running and current")"
}

# wall-clock: the token's time is the file's, which the clock shim does not move, and the
# process's is the fake systemd's date.
# bats test_tags=wall-clock
@test "teamd service ensure restarts a current teamd whose door's token is newer than its process, as a run that failed after writing it leaves it" {
  fake_service_managers
  ensure
  assert_equal "$status" 0
  # teamd started an hour ago from a unit written two hours ago, and the token is written now.
  echo "@$(($(date +%s) - 3600))" >"$HOME/.fake-systemd/agent-team-teamd.service.ExecMainStartTimestamp"
  touch -d '2 hours ago' "$(units)/agent-team-teamd.service"
  touch "$HOME/.local/state/agent-team/doors/discord.token"
  ensure
  assert_equal "$stderr" ""
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' "teamd restarted: it had not read the door's new token" "door-discord is running and current")"
  ensure
  assert_equal "$output" "$(printf '%s\n' "teamd is running and current" "door-discord is running and current")"
}

@test "teamd service ensure with no teamd binary still ensures the door, prints its line and exits with teamd's error" {
  fake_service_managers
  local code
  code=$(realpath "$BATS_TEST_TMPDIR")/code
  mkdir -p "$code/target/release"
  printf '#!/bin/sh\nexit 0\n' >"$code/target/release/door-discord"
  chmod +x "$code/target/release/door-discord"
  ensure --code "$code"
  assert_equal "$status" 1
  assert_equal "$output" "door-discord installed and started as agent-team-door-discord"
  assert_equal "$stderr" "target/release/teamd is not built; run cargo build --release --locked --bin teamd in $code"
  [[ ! -e $(units)/agent-team-teamd.service && -e $(units)/agent-team-door-discord.service ]]
}

@test "teamd service ensure with neither binary says both errors and exits with teamd's" {
  fake_service_managers
  local code
  code=$(realpath "$BATS_TEST_TMPDIR")/code
  mkdir -p "$code/target/release"
  ensure --code "$code"
  assert_equal "$status" 1
  assert_equal "$output" ""
  assert_equal "$stderr" "$(printf '%s\n' \
    "target/release/door-discord is not built; run cargo build --release --locked --bin door-discord in $code" \
    "target/release/teamd is not built; run cargo build --release --locked --bin teamd in $code")"
}
