# shellcheck shell=bash
# The start of a test's own teamd serve, sourced by the run's two launchers: teamd-for-tests (as
# TEAM_TEAMD, before teamd ledger append) and team-for-tests (as TEAM_CLI, before team status, team
# sessions or team report), each a client of the running teamd serve of TEAM_HOME.
#
# Sourcing it takes $BATS_TEST_TMPDIR/stubs off PATH for the launcher's own commands and the client
# it runs (a stub sleep counts a landing's looks in team-land.bats, so each sleep here would be one
# more, and a stub curl would answer the readiness request), putting tests/helpers/teamd-bin in
# their place, and keeps the PATH it had, with teamd-bin first, in teamd_test_path. The service runs
# with that PATH, since the programs the lease runs (git, gh, claude for the fence's session list
# and stop, systemctl for the heartbeat it disables) are the test's, as they were when the scripts
# ran them, whichever launcher started it. teamd-bin's claude lists the sessions a test sends
# reports as while one is sent, and hands every other call to the test's claude stub; its gh runs
# the test's $BATS_TEST_TMPDIR/teamd-stubs/gh when there is one, else the gh next on PATH.
#
# teamd_test_start <teamd>: starts the test's own service when none answers for that home, under
# flock on $BATS_TEST_TMPDIR/teamd-start.lock, so two clients at once start one. A service answers
# when curl's GET of /v1/hello on the home's socket is answered, within the 30 seconds a client
# waits, and the socket is still there afterwards. That request starts the service's idle time
# afresh, so the client the launcher runs next has that long to connect, however little was left
# before. The second look at the socket is for a service that decided to stop as the request
# arrived: it may still answer, but only once it has removed its socket. A service that does not
# answer and holds the home's instance lock is taken to be stopping, so the start waits at most 10
# seconds for the lock (exit 75 when it is still held). It starts
# setsid <teamd> serve --idle-exit 10 (TEAMD_TEST_IDLE_EXIT's seconds when set)
# --no-heartbeat unless TEAMD_TEST_HEARTBEAT is set (so a test's heartbeat-enabled runs no real
# heartbeat the test did not ask for) --no-lease-watch (so the
# service reads no origin and writes no probe.json the test did not ask for), --no-inbox unless
# TEAMD_TEST_INBOX is set (so the inbox's rules run only when the test asks for the inbox, and
# append nothing to a ledger the test did not ask for), and --code
# CODE_CHECKOUT when the test made its own code checkout (so a report's scripts
# and the reviewer App files it reads are the test's, as they were when the
# service started) with stdin from /dev/null, stdout and stderr to $BATS_TEST_TMPDIR/teamd-<key>.log
# and every other descriptor
# closed (fd 3 included, so bats never waits on it), then at most 30 seconds for its socket, where it
# answers hello. The service ends on its own 10 seconds after its last request; teamd_test_stop ends
# it at once, and leftovers.bash once the file's tests have ended. The next start cuts a torn last
# line, as teamd's every start does. A service that exits before it serves (a newer ledger) is said
# with its log's last line, and the launcher exits as it did; one that never answers is exit 75. A
# home that cannot be resolved starts nothing, left to the client to refuse in its words.
#
# teamd_test_runtime_dir prints the directory the service serves its socket in, which door-for-tests
# names to the door as TEAM_RUNTIME_DIR.

teamd_test_path=$PATH
if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
  teamd_test_bin=$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/teamd-bin
  teamd_test_path=$teamd_test_bin:$PATH
  teamd_test_kept=()
  IFS=: read -ra teamd_test_dirs <<<"$PATH"
  for teamd_test_dir in "${teamd_test_dirs[@]}"; do
    if [[ $teamd_test_dir != "$BATS_TEST_TMPDIR/stubs" ]]; then
      teamd_test_kept+=("$teamd_test_dir")
    else
      teamd_test_kept+=("$teamd_test_bin")
    fi
  done
  PATH=$(IFS=:; printf %s "${teamd_test_kept[*]}")
fi

teamd_test_start() {
  local teamd=$1 home=${TEAM_HOME:-} resolved key instance runtime socket directory start log service code tick
  local session=() setsid
  if [[ -z $home ]] || ! resolved=$(cd -P -- "$home" 2>/dev/null && pwd -P); then
    return 0
  fi
  # The key teamd names the home's socket and lock by: the first 12 hex of the sha256 of the home's
  # resolved path.
  read -r key _ < <(printf %s "$resolved" | sha256sum)
  key=${key:0:12}
  instance=$HOME/.local/state/agent-team/teamd-$key.lock
  runtime=$(teamd_test_runtime_dir) || exit 1
  socket=$runtime/teamd-$key.sock
  if teamd_test_answers "$socket"; then return 0; fi
  directory=${BATS_TEST_TMPDIR:-${TMPDIR:-/tmp}}
  exec {start}>>"$directory/teamd-start.lock"
  flock "$start"
  if ! teamd_test_answers "$socket"; then
    if [[ -e $instance ]] && ! flock -w 10 "$instance" true; then
      echo "teamd-start: the teamd serve of $home does not answer and still holds $instance after 10 seconds" >&2
      exit 75
    fi
    log=$directory/teamd-$key.log
    # Its path, found with the stubs off PATH, so the PATH the service gets cannot start a stub setsid.
    if setsid=$(command -v setsid); then session=("$setsid"); fi
    (
      for open in /dev/fd/*; do
        fd=${open##*/}
        # The braces keep 2>/dev/null to the one exec, which would otherwise hold it for the service.
        if ((fd > 2)); then { exec {fd}>&-; } 2>/dev/null || true; fi
      done
      PATH=$teamd_test_path
      inbox=(--no-inbox)
      if [[ -n ${TEAMD_TEST_INBOX:-} ]]; then inbox=(); fi
      heartbeat=(--no-heartbeat)
      if [[ -n ${TEAMD_TEST_HEARTBEAT:-} ]]; then heartbeat=(); fi
      exec "${session[@]}" "$teamd" serve --idle-exit "${TEAMD_TEST_IDLE_EXIT:-10}" --no-lease-watch \
        "${heartbeat[@]}" "${inbox[@]}" ${CODE_CHECKOUT:+--code "$CODE_CHECKOUT"}
    ) </dev/null >>"$log" 2>&1 &
    service=$!
    for ((tick = 0; tick < 600; tick++)); do
      if [[ -S $socket ]] && teamd_test_serving "$instance"; then break; fi
      if ! kill -0 "$service" 2>/dev/null; then
        code=0
        wait "$service" || code=$?
        if ((code == 0)); then code=1; fi
        tail -n 1 "$log" >&2
        exit "$code"
      fi
      sleep 0.05
    done
    if ! [[ -S $socket ]]; then
      echo "teamd-start: the test's teamd serve did not answer within 30 seconds; its log: $log" >&2
      exit 75
    fi
  fi
  exec {start}>&-
}

# The runtime directory teamd serves its socket in, which door-for-tests names to the door as
# TEAM_RUNTIME_DIR, as teamd service ensure does in the door's unit: teamd_test_runtime_dir. teamd
# reads XDG_RUNTIME_DIR on Linux alone, by the machine's own kernel, whatever uname a test stubs.
teamd_test_runtime_dir() {
  local runtime=${XDG_RUNTIME_DIR:-}
  if [[ -z $runtime ]]; then
    echo "teamd-start: XDG_RUNTIME_DIR is not set" >&2
    return 1
  fi
  if [[ $(command -p uname -s) == Linux && $runtime == /* ]]; then
    printf '%s\n' "$runtime/agent-team"
  else
    printf '%s\n' "$HOME/.local/state/agent-team/run"
  fi
}

# True when the service on the socket answers a request, which starts its idle time afresh, and its
# socket is still there afterwards: teamd_test_answers <socket>
teamd_test_answers() {
  [[ -S $1 ]] &&
    command curl -q -s -o /dev/null --max-time 30 --noproxy '*' --unix-socket "$1" http://teamd/v1/hello &&
    [[ -S $1 ]]
}

# True when a service holds the home's instance lock: teamd_test_serving <instance lock>
teamd_test_serving() {
  [[ -e $1 ]] && ! flock -n "$1" true
}
