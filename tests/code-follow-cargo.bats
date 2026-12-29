#!/usr/bin/env bats
# What the stub cargo of the other bats tests cannot show, with the real cargo: the code directory
# the binaries a follow of the code checkout installs take, on a copy of this repository, whose
# workspace it builds from nothing, a minute or more, and the one they have in a linked worktree
# that takes them from the store the follow fills; and a build under an empty TMPDIR followed by a
# normal one, on a crate of one function and an sccache server of the test's own; that after a
# release build of such a crate a build with nothing changed compiles nothing; and what the profile
# the test helpers build with compiles in.
# They run only with AGENT_TEAM_REAL_CARGO=1 set, as CI's toolkits job sets it.
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own

# The helpers would build this checkout's teamd and team for the other tests; this one runs only
# the binaries it builds itself.
TEAM_TEAMD=${TEAM_TEAMD:-$(type -P false)} TEAM_CLI=${TEAM_CLI:-$(type -P false)}
export TEAM_TEAMD TEAM_CLI

load helpers/common

setup() {
  [[ ${AGENT_TEAM_REAL_CARGO:-} == 1 ]] || skip "it builds with the real cargo; set AGENT_TEAM_REAL_CARGO=1"
  local rustup=${RUSTUP_HOME:-$HOME/.rustup} cargo_home=${CARGO_HOME:-$HOME/.cargo}
  sandbox
  export RUSTUP_HOME=$rustup CARGO_HOME=$cargo_home
}

teardown() {
  # Only the test's own server: at any other socket, or none, it is not the test's to stop.
  [[ ${SCCACHE_SERVER_UDS:-} != "$BATS_TEST_TMPDIR/s" ]] || sccache --stop-server >/dev/null 2>&1 || true
}

# A repository of this checkout's files at $code, its branch dev one commit behind $to_come, which
# changes teamd.
repository_copy() {
  code=$HOME/agent-team
  mkdir -p "$code"
  git -C "${REPO_ROOT:?}" ls-files -z | tar -C "$REPO_ROOT" --null -T - -cf - | tar -C "$code" -xf -
  git -C "${code:?}" init -q -b dev
  git -C "${code:?}" add -A
  git -C "${code:?}" commit -q -m "chore: the repository"
  echo >>"$code/crates/teamd/src/main.rs"
  git -C "${code:?}" commit -q -am "feat: change teamd"
  to_come=$(git -C "${code:?}" rev-parse HEAD)
  git -C "${code:?}" reset -q --hard HEAD~1
}

# A workspace at $code that teamd.sh builds: its three binaries of one library of one function.
probe_workspace() {
  local name
  code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/bin/lib" "$code/crates"
  cp "$REPO_ROOT/bin/lib/teamd.sh" "$code/bin/lib/"
  cp "$REPO_ROOT/rust-toolchain.toml" "$code/"
  printf '%s\n' '[package]' 'name = "probe"' 'version = "0.1.0"' 'edition = "2021"' \
    '[lib]' 'path = "crates/lib.rs"' '[workspace]' >"$code/Cargo.toml"
  for name in teamd team door-discord; do
    printf '%s\n' '[[bin]]' "name = \"$name\"" 'path = "crates/main.rs"'
  done >>"$code/Cargo.toml"
  printf '%s\n' 'version = 4' '[[package]]' 'name = "probe"' 'version = "0.1.0"' >"$code/Cargo.lock"
  echo 'fn main() { probe::probe() }' >"$code/crates/main.rs"
  echo 'pub fn probe() {}' >"$code/crates/lib.rs"
}

# The programs of the two services teamd's units, systemd's or on a Mac launchd's, start.
unit_programs() {
  local units=$HOME/.config/systemd/user agents=$HOME/Library/LaunchAgents
  if [[ $(uname) == Darwin ]]; then
    sed -n '/<key>ProgramArguments<\/key>/{n;n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' \
      "$agents/agent-team-teamd.plist" "$agents/agent-team-door-discord.plist"
  else
    sed -n 's/^ExecStart=\(.*\) serve$/\1/p' \
      "$units/agent-team-teamd.service" "$units/agent-team-door-discord.service"
  fi
}

@test "binaries a follow installs take the checkout for their code directory, not the copy they were built in, and a linked worktree of the same sources takes them for its own with no cargo" {
  fake_service_managers
  repository_copy
  run -0 bash -c 'source "$1/bin/lib/teamd.sh" && teamd_prebuild "$2" && teamd_move "$2" 1' _ "$code" "$to_come"
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$to_come"

  # The units the ensure writes name the checkout's own binaries: systemd's units, or on a Mac,
  # which the real binary is built for, launchd's plists.
  env -u TEAM_TEAMD "$code/target/release/teamd" service ensure
  assert_equal "$(unit_programs)" "$code/target/release/teamd
$code/target/release/door-discord"

  # No binary holds the copy's path: teamd's scripts and worker login, door-discord's channels and
  # team's library are all the checkout's.
  local binary
  for binary in teamd team door-discord; do
    run grep -acF "$code/target/next" "$code/target/release/$binary"
    assert_equal "$binary $output" "$binary 0"
  done

  # The follow stored what it built, and a worktree of its commit takes that, cargo failing.
  local worktree=$HOME/worktree
  git -C "${code:?}" worktree add -q --detach "$worktree" "$to_come"
  stub_command cargo
  stub_script cargo <<<'exit 1'
  run -0 --separate-stderr env -u TEAM_TEAMD bash -c 'source "$1/bin/lib/teamd.sh" && teamd_path && teamd_current' _ "$worktree"
  assert_equal "$output" "$worktree/target/release/teamd"
  assert_equal "$(stub_calls cargo)" ""
  # Each one runs on the worktree's files, and holds no path of the checkout it was built for.
  for binary in teamd team door-discord; do
    run grep -acF "$code" "$worktree/target/release/$binary"
    assert_equal "$binary $output" "$binary 0"
  done
  "$worktree/target/release/teamd" service ensure
  assert_equal "$(unit_programs)" "$worktree/target/release/teamd
$worktree/target/release/door-discord"
  echo '{' >"$worktree/bin/lib/repo-moves.json"
  scan_registry
  run ! env -u TEAM_LIB "$worktree/target/release/team" project --check
  assert_contains "$output" "$worktree/bin/lib/repo-moves.json"
  rm "$worktree/bin/lib/discord-channels"
  run ! env TEAM_RUNTIME_DIR="$BATS_TEST_TMPDIR" "$worktree/target/release/door-discord" serve
  assert_contains "$output" "cannot read the channels from $worktree/bin/lib/discord-channels"
}

# sccache makes each compile's temporary files under the TMPDIR its server was started with,
# whoever asks, so a server started with a bad one fails every later build that reaches it.
@test "a build under an empty TMPDIR leaves the compiler cache server able to compile the next" {
  export RUSTC_WRAPPER=sccache SCCACHE_DIR=$BATS_TEST_TMPDIR/cache SCCACHE_SERVER_UDS=$BATS_TEST_TMPDIR/s
  probe_workspace
  # The server it starts keeps no end of bats' own descriptor, which would hold the run open.
  TMPDIR='' run bash -c 'source "$1" && teamd_build' _ "$code/bin/lib/teamd.sh" 3>&-
  local first=$status
  # A changed source, so the next build compiles again.
  echo 'pub fn probe() { println!() }' >"$code/crates/lib.rs"
  run -0 bash -c 'source "$1" && teamd_build' _ "$code/bin/lib/teamd.sh" 3>&-
  assert_equal "$first" 0
}

# wall-clock: cargo compares the times of its files, which the kernel writes from the real clock,
# with the time teamd.sh gives a program.
# bats test_tags=wall-clock
@test "after a release build, a build with nothing changed compiles nothing and leaves each program the file it was" {
  probe_workspace
  # cargo runs each compile through this, which notes it.
  export COMPILES=$BATS_TEST_TMPDIR/compiles
  RUSTC_WRAPPER=$(
    shared note-compiles <<'SH'
#!/bin/sh
case " $* " in *' --emit='*) echo "$*" >>"$COMPILES" ;; esac
exec "$@"
SH
  )
  export RUSTC_WRAPPER
  local build=(bash -c 'source "$1" && teamd_build' _ "$code/bin/lib/teamd.sh")
  echo 'pub fn probe() { println!("first") }' >"$code/crates/lib.rs"
  run -0 "${build[@]}"
  echo 'pub fn probe() { println!("second") }' >"$code/crates/lib.rs"
  run -0 "${build[@]}"
  assert_equal "$("$code/target/release/teamd")" second

  local programs=("$code/target/release/"{teamd,team,door-discord}) before
  before=$(stat -c '%i %n' "${programs[@]}")
  : >"$COMPILES"
  run -0 "${build[@]}"
  assert_equal "$(wc -l <"$COMPILES")" 0
  assert_equal "$(stat -c '%i %n' "${programs[@]}")" "$before"
}

@test "the tests' profile compiles in no debug assertion and panics on an overflow, as release does" {
  # A package of nothing but this checkout's profiles.
  local probe=$BATS_TEST_TMPDIR/probe
  mkdir -p "$probe/src"
  cp "$REPO_ROOT/rust-toolchain.toml" "$probe/"
  printf '[package]\nname = "probe"\nversion = "0.0.0"\nedition = "2024"\n[workspace]\n' >"$probe/Cargo.toml"
  awk '/^\[/ { on = /^\[profile\./ } on' "$REPO_ROOT/Cargo.toml" >>"$probe/Cargo.toml"
  cat >"$probe/src/main.rs" <<'RS'
fn main() {
    println!("debug assertions: {}", cfg!(debug_assertions));
    println!("{}", std::hint::black_box(u8::MAX) + std::hint::black_box(1));
}
RS
  (cd "$probe" && RUSTC_WRAPPER='' cargo build --profile bats --offline -q)
  run --separate-stderr "$probe/target/bats/probe"
  assert_equal "$status $output" "101 debug assertions: false"
  assert_contains "$stderr" "attempt to add with overflow"
}
