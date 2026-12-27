#!/usr/bin/env bats
# bin/lib/sccache-server.sh: the jobs the team's compile server gets, the user unit that runs it,
# and each way nothing is started. The user manager is stubbed here; tests/sccache-server-live.bats
# runs the unit on a real one.

# This file runs no teamd or team, so the helpers build neither.
TEAM_TEAMD=${TEAM_TEAMD:-$(type -P false)} TEAM_CLI=${TEAM_CLI:-$(type -P false)}
export TEAM_TEAMD TEAM_CLI

load helpers/common

setup() {
  sandbox
  export RUSTC_WRAPPER=sccache
  compile_server_stubs
  stub_command nproc
  stub_script nproc <<<'echo 8'
  unit=agent-team-sccache-$SCCACHE_SERVER_PORT.service
}

teardown() {
  [[ ! -f $BATS_TEST_TMPDIR/sleepers ]] || xargs kill <"$BATS_TEST_TMPDIR/sleepers" 2>/dev/null || true
}

# lib <function> [args]: the library's function in a strict shell of its own, as tests/run has it.
lib() {
  run -0 bash -c 'set -euo pipefail; source "$1/bin/lib/sccache-server.sh"; "${@:2}"' _ "$REPO_ROOT" "$@"
}

# The starts the user manager was asked for, one JSON array of arguments per line.
starts() {
  stub_calls systemd-run
}

# The units it was asked to stop.
stops() {
  stub_calls systemctl | grep '"stop"' || true
}

@test "the server gets twice the quota's cores in jobs, rounded up, at least 4 and at most the processors" {
  local quota processors jobs
  while read -r quota processors jobs; do
    lib team_sccache_jobs "$quota" "$processors"
    assert_equal "$quota of $processors: $output" "$quota of $processors: $jobs"
  done <<'CASES'
188 8 4
210 8 5
360 8 8
400 16 8
50 8 4
188 2 2
1000 8 8
none 8 8
CASES
}

@test "a unit's CPU quota is read as a whole percentage, or as none" {
  local value percent
  while IFS='|' read -r value percent; do
    user_unit_shows a.slice CPUQuotaPerSecUSec "$value"
    lib team_unit_cpu_quota a.slice
    assert_equal "$value: $output" "$value: $percent"
  done <<'CASES'
1.880000s|188
500ms|50
1min 2s|6200
infinity|none
|none
CASES
}

@test "a compile starts the team's server in a user unit of its own, with jobs for the slice's quota" {
  user_unit_shows agent-team.slice CPUQuotaPerSecUSec 2.100000s
  user_unit_shows "$unit" SubState running
  SCCACHE_DIR=$HOME/cache lib team_sccache_ensure
  local call want
  call=$(starts)
  assert_equal "$(wc -l <<<"$call")" 1
  for want in --user --slice=agent-team.slice "--unit=$unit" CPUAffinity=0-4 PrivateUsers=yes \
    TemporaryFileSystem=/sys/fs/cgroup CPUWeight=500 MemorySwapMax=0 OOMPolicy=continue OOMScoreAdjust=1000 \
    Restart=on-failure --setenv=SCCACHE_DIR "--setenv=SCCACHE_SERVER_PORT=$SCCACHE_SERVER_PORT" \
    --setenv=SCCACHE_NO_DAEMON=1 --setenv=SCCACHE_START_SERVER=1 --setenv=SCCACHE_IDLE_TIMEOUT=0; do
    assert_contains "$call" "\"$want\""
  done
  assert_contains "$call" "\"--\",\"$BATS_TEST_TMPDIR/stubs/sccache\"]"
}

@test "the unit on the machine's own port gets none of its starter's sccache settings" {
  user_unit_shows agent-team-sccache.service ActiveState inactive
  # Nothing here may connect to the machine's own port, where a real server may listen.
  # shellcheck disable=SC2016 # expands in the inner shell
  SCCACHE_SERVER_PORT=4226 SCCACHE_DIR=$HOME/cache SCCACHE_CACHE_SIZE=1G run -0 bash -c 'set -euo pipefail
    source "$1/bin/lib/sccache-server.sh"
    team_sccache_listening() { false; }
    team_sccache_ensure' _ "$REPO_ROOT"
  local call
  call=$(starts)
  assert_contains "$call" '"--unit=agent-team-sccache.service"'
  assert_contains "$call" '"--setenv=SCCACHE_SERVER_PORT=4226"'
  # The unit's own settings are the only ones: each names a value, where a caller's is a name alone.
  [[ $call != *'"--setenv=SCCACHE_DIR"'* && $call != *'"--setenv=SCCACHE_CACHE_SIZE"'* &&
    $call != *'"--setenv=SCCACHE_SERVER_PORT"'* ]]
}

@test "the machine's own port has the unit without a port in its name" {
  SCCACHE_SERVER_PORT='' lib team_sccache_unit
  assert_equal "$output" agent-team-sccache.service
  SCCACHE_SERVER_PORT=4226 lib team_sccache_unit
  assert_equal "$output" agent-team-sccache.service
}

@test "nothing is started for a compile without sccache, or one that reaches its server on a socket" {
  local wrapper
  for wrapper in '' /opt/other; do
    RUSTC_WRAPPER=$wrapper lib team_sccache_ensure
    assert_equal "$output" ''
  done
  SCCACHE_SERVER_UDS=$BATS_TEST_TMPDIR/sccache.sock lib team_sccache_ensure
  assert_equal "$output" ''
  assert_equal "$(starts)" ''
  assert_equal "$(stub_calls systemctl)" ''
}

@test "nothing is started while the unit runs, or with no sccache or no systemd-run" {
  user_unit_shows "$unit" ActiveState active
  lib team_sccache_ensure
  assert_equal "$output" ''
  user_unit_shows "$unit" ActiveState inactive
  local without
  for without in sccache systemd-run; do
    rm "$BATS_TEST_TMPDIR/stubs/$without"
    PATH=$(without_command "$without" && echo "$PATH") lib team_sccache_ensure
    assert_equal "$output" ''
    stub_command "$without"
  done
  assert_equal "$(starts)" ''
}

@test "with no user manager nothing is started" {
  stub_script systemctl <<<'echo "Failed to connect to bus" >&2; exit 1'
  lib team_sccache_ensure
  assert_equal "$output" ''
  assert_equal "$(starts)" ''
}

@test "a planner's environment starts nothing, and a worker's starts the server" {
  local dir=$BATS_TEST_TMPDIR/worktree hook=$REPO_ROOT/toolkits/rust/scripts/rust-session
  mkdir "$dir"
  : >"$dir/Cargo.toml"
  printf '%s\n' '[toolchain]' 'channel = "1.100.0"' >"$dir/rust-toolchain.toml"
  user_unit_shows "$unit" SubState running
  local -a confined=()
  local roles row name value
  while read -r roles row name value; do
    [[ $roles == planner,reviewer && $row == env && $name == @(RUSTC_WRAPPER|SCCACHE_*) ]] || continue
    confined+=("$name=${value//@SESSION_TMP@/$BATS_TEST_TMPDIR}")
  done <"$REPO_ROOT/bin/lib/confine-writes"
  TEAM_JOBS=4 run -0 env "${confined[@]}" "$hook" <<<"{\"cwd\":\"$dir\"}"
  assert_equal "$(starts)" ''
  RUSTC_WRAPPER='' TEAM_JOBS=4 run -0 "$hook" <<<"{\"cwd\":\"$dir\"}"
  assert_contains "$(starts)" "\"--unit=$unit\""
}

@test "a server the team did not start keeps the port" {
  listen_on_a_port
  other=agent-team-sccache-$PORT.service
  user_unit_shows "$other" ActiveState inactive
  SCCACHE_SERVER_PORT=$PORT lib team_sccache_ensure
  assert_equal "$output" \
    "sccache: a server $other did not start holds port $PORT and is left as is; the next start after that server has ended takes its place"
  assert_equal "$(starts)" ''
  assert_equal "$(stops)" ''
  kill -0 "$LISTENER"
}

@test "the second of two starts leaves the first one's unit" {
  stub_script systemd-run <<<'echo "Failed to start transient service unit: Unit was already loaded." >&2; exit 1'
  user_unit_shows "$unit" SubState running
  lib team_sccache_ensure
  assert_equal "$output" ''
  assert_equal "$(stops)" ''
}

@test "a unit whose state the user manager does not say is not stopped" {
  lib team_sccache_ensure
  assert_equal "$output" ''
  assert_equal "$(stops)" ''
  stub_script systemd-run <<<'echo "Failed to start transient service unit: Unit was already loaded." >&2; exit 1'
  lib team_sccache_ensure
  assert_equal "$output" \
    "sccache: $unit did not start (Failed to start transient service unit: Unit was already loaded.); it is not stopped, since the user manager does not say its state"
  assert_equal "$(stops)" ''
}

@test "a unit that does not start is stopped and the build goes on" {
  user_unit_shows "$unit" SubState failed
  lib team_sccache_ensure
  assert_equal "$output" \
    "sccache: $unit did not listen on port $SCCACHE_SERVER_PORT and is stopped; the first compile starts a server of its own"
  assert_equal "$(stops)" "[\"--user\",\"stop\",\"$unit\"]"
  stub_script systemd-run <<<'echo "Failed to set unit properties: refused" >&2; exit 1'
  lib team_sccache_ensure
  assert_equal "$output" \
    "sccache: $unit did not start (Failed to set unit properties: refused) and is stopped; the first compile starts a server of its own"
  assert_contains "$(stub_calls systemctl)" "[\"--user\",\"reset-failed\",\"$unit\"]"
}
