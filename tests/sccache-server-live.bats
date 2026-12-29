#!/usr/bin/env bats
# What a stub cannot show of the team's compile server (bin/lib/sccache-server.sh), with a real
# user manager, a real sccache and the real rustc: how many compiles it runs at once under a slice
# held to under two cores, which cgroup it is in, and what a compile that meets the unit's memory
# limit does. Each case has a port, a cache and a slice of its own, and stops only those.
# They run only with AGENT_TEAM_LIVE_SYSTEMD=1 set, as CI's toolkits job sets it.

# This file runs no teamd or team, so the helpers build neither.
TEAM_TEAMD=${TEAM_TEAMD:-$(type -P false)} TEAM_CLI=${TEAM_CLI:-$(type -P false)}
export TEAM_TEAMD TEAM_CLI

load helpers/common

setup() {
  [[ ${AGENT_TEAM_LIVE_SYSTEMD:-} == 1 ]] || skip "it starts user units; set AGENT_TEAM_LIVE_SYSTEMD=1"
  local rustup=${RUSTUP_HOME:-$HOME/.rustup} cargo_home=${CARGO_HOME:-$HOME/.cargo}
  local runtime=${XDG_RUNTIME_DIR:-/run/user/$UID}
  sandbox
  # The user manager's own systemctl and systemd-run, not the sandbox's stubs.
  rm "$BATS_TEST_TMPDIR/stubs/systemctl" "$BATS_TEST_TMPDIR/stubs/systemd-run"
  export XDG_RUNTIME_DIR=$runtime RUSTUP_HOME=$rustup CARGO_HOME=$cargo_home
  SCCACHE_SERVER_PORT=$(python3 -I -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])')
  export SCCACHE_SERVER_PORT SCCACHE_DIR=$BATS_TEST_TMPDIR/cache
  UNIT=agent-team-sccache-$SCCACHE_SERVER_PORT.service
  # A dash in a slice's name would nest it in another slice.
  SLICE=sccachetest$$.slice
  export TEAM_SCCACHE_SLICE=$SLICE
  systemctl --user set-property --runtime "$SLICE" CPUQuota=188%
  stand_in_rustc
}

teardown() {
  [[ -n ${SLICE:-} ]] || return 0
  [[ ! -f $BATS_TEST_TMPDIR/sleepers ]] || xargs kill <"$BATS_TEST_TMPDIR/sleepers" 2>/dev/null || true
  # The slice holds only what this test started: the team's unit, and a server a client started
  # in one of the test's scopes.
  systemctl --user stop "$SLICE" >/dev/null 2>&1 || true
  systemctl --user revert "$SLICE" "$UNIT" >/dev/null 2>&1 || true
}

# A compiler at $rustc: the real rustc, which for a compile that emits code first records its start
# and its end in $log, two seconds apart. Where $hog exists, that compile instead removes it and
# fills 1 GiB of memory. It finds its files beside itself, since the server that runs it is a unit.
stand_in_rustc() {
  rustc=$BATS_TEST_TMPDIR/rustc log=$BATS_TEST_TMPDIR/log hog=$BATS_TEST_TMPDIR/hog
  : >"$log"
  (cd "${REPO_ROOT:?}" && rustup which rustc) >"$BATS_TEST_TMPDIR/real"
  shared_make stand-in-rustc <<'EOF'
#!/usr/bin/env bash
dir=${0%/*}
case " $* " in
  # sccache asks for the outputs' names with the compile's own arguments.
  *" --print"*) ;;
  *" --emit=dep-info,link "* | *" --emit dep-info,link "*)
    printf '%s 1\n' "$(date +%s%N)" >>"$dir/log"
    if [[ -e $dir/hog ]]; then
      rm "$dir/hog"
      exec python3 -I -c 'bytearray(b"x") * (1 << 30)'
    fi
    sleep 2
    printf '%s -1\n' "$(date +%s%N)" >>"$dir/log"
    ;;
esac
IFS= read -r real <"$dir/real"
exec "$real" "$@"
EOF
  ln -f "$BATS_RUN_TMPDIR/shared/stand-in-rustc" "$rustc"
}

# Run a script as a session does: in a scope of its own under the slice, with what the rust
# toolkit's SessionStart hook put into the session's environment.
# in_session <scope name> <script>
in_session() {
  local project=$BATS_TEST_TMPDIR/project
  mkdir -p "$project"
  : >"$project/Cargo.toml"
  cp "$REPO_ROOT/rust-toolchain.toml" "$project/"
  # The server a client starts would hold bats' own descriptor open.
  systemd-run --user --scope --quiet --collect --slice="$SLICE" --unit="$1" -- \
    env TEAM_JOBS=4 CLAUDE_ENV_FILE="$BATS_TEST_TMPDIR/$1.env" bash -c '
      "$1"/toolkits/rust/scripts/rust-session <<<"{\"cwd\":\"$2\"}" && source "$CLAUDE_ENV_FILE" &&
        eval "$3"' _ "$REPO_ROOT" "$project" "$2" </dev/null 3>&-
}

# Compile a crate of one function through the compiler wrapper: compile_crate <number>
compile_crate() {
  mkdir -p "$BATS_TEST_TMPDIR/out"
  echo "pub fn f$1() {}" >"$BATS_TEST_TMPDIR/c$1.rs"
  "$RUSTC_WRAPPER" "$rustc" --crate-name "c$1" --crate-type lib --emit=dep-info,link \
    --out-dir "$BATS_TEST_TMPDIR/out" "$BATS_TEST_TMPDIR/c$1.rs"
}

four_compiles() {
  local i pids=()
  for i in 1 2 3 4; do
    compile_crate "$i" &
    pids+=($!)
  done
  for i in "${pids[@]}"; do wait "$i" || return; done
}

# The most compiles the log shows running at once.
most_at_once() {
  sort -n "$log" | awk '{ n += $2; if (n > most) most = n } END { print most + 0 }'
}

# How many compiles that emit code have started.
compiles_started() {
  grep -c ' 1$' "$log"
}

unit_shows() {
  systemctl --user show -P "$1" "$UNIT"
}

@test "four compiles sent at once to the team's compile server run at least two at a time under a limit under two cores" {
  export -f compile_crate four_compiles
  export rustc
  run -0 in_session "sccachetest$$-a" four_compiles
  # Four cache misses, so all four ran the compiler.
  assert_equal "$(compiles_started)" 4
  local most
  most=$(most_at_once)
  if ((most < 2)); then
    echo "at most $most compile ran at once"
    return 1
  fi
}

@test "the team's compile server is in no session's scope and outlives it" {
  export -f compile_crate
  export rustc UNIT
  run -0 in_session "sccachetest$$-a" 'compile_crate 1 &&
    systemctl --user show -P MainPID "$UNIT" >"$BATS_TEST_TMPDIR/pid"'
  local pid cgroup
  pid=$(<"$BATS_TEST_TMPDIR/pid")
  ((pid > 0))
  # The session that asked for the server has ended, its scope with it.
  assert_equal "$(systemctl --user show -P ActiveState "sccachetest$$-a.scope")" inactive
  cgroup=$(unit_shows ControlGroup)
  [[ $cgroup == *"/$SLICE/$UNIT" && $cgroup != *.scope* ]]
  assert_equal "$(unit_shows MainPID)" "$pid"
  # The next session's compile reaches the same server.
  run -0 in_session "sccachetest$$-b" 'compile_crate 2'
  assert_equal "$(unit_shows MainPID)" "$pid"
}

@test "a compile killed at the memory limit fails its build and leaves no cache entry" {
  export -f compile_crate
  export rustc
  run -0 in_session "sccachetest$$-a" true
  local pid
  pid=$(unit_shows MainPID)
  ((pid > 0))
  # The unit's own limit, made small enough for one compile to meet. It has no swap to spill into,
  # so the compile is killed there.
  assert_equal "$(unit_shows MemorySwapMax)" 0
  systemctl --user set-property --runtime "$UNIT" MemoryMax=512M
  assert_equal "$(unit_shows MemoryMax)" $((512 * 1024 * 1024))
  : >"$hog"
  run in_session "sccachetest$$-b" 'compile_crate 1'
  ((status != 0))
  [[ $output == *"Compiler killed by signal 9"* ]]
  assert_equal "$(unit_shows ActiveState)" active
  assert_equal "$(unit_shows MainPID)" "$pid"
  # Nothing was stored for it: the same compile runs the compiler again, and succeeds.
  run -0 in_session "sccachetest$$-c" 'compile_crate 1'
  assert_equal "$(compiles_started)" 2
}

@test "a unit that finds its port taken ends by itself, and the server there stays" {
  listen_on_a_port
  export SCCACHE_SERVER_PORT=$PORT
  UNIT=agent-team-sccache-$PORT.service
  # A server that takes the port between the look and the unit's start: the first look misses it.
  # A second look comes only after a start the user manager took.
  RUSTC_WRAPPER=sccache run -0 bash -c 'set -euo pipefail
    source "$1/bin/lib/sccache-server.sh"
    looks=0
    team_sccache_listening() { ((++looks > 1)); }
    team_sccache_ensure
    echo "$looks looks"' _ "$REPO_ROOT"
  assert_equal "$output" '2 looks'
  unit_has_ended() { [[ $(unit_shows ActiveState) == @(inactive|failed) ]]; }
  wait_for_condition 30 "the unit's end" unit_has_ended
  kill -0 "$LISTENER"
}
