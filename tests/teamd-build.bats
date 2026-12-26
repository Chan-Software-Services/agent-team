#!/usr/bin/env bats
# bin/lib/teamd.sh: the teamd bash runs (teamd_path) and the team bin/team runs (team_cli_path),
# built together under one lock when the one asked for is missing or older than its sources, and the
# build team-merge and team-bootstrap run (teamd_build), on a copied code tree whose cargo is the
# logging stub: it writes teamd and team where the profile it is given puts them (target/release,
# target/bats) in the directory it runs in, or fails as a build that does not compile. Then, with
# the real cargo, what the test helpers' profile compiles in.

load helpers/common

setup() {
  sandbox
  sandbox_teamd=${TEAM_TEAMD:-}
  sandbox_team_cli=${TEAM_CLI:-}
  unset TEAM_TEAMD TEAM_CLI
  code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/crates/teamd/src"
  copy_bin "$code/bin"
  # The sources, each a file of the test's own, so a test sets its time.
  rm "$code/bin/lib/repo-moves.json"
  cp "$REPO_ROOT/bin/lib/repo-moves.json" "$code/bin/lib/repo-moves.json"
  echo 'fn main() {}' >"$code/crates/teamd/src/main.rs"
  echo '[workspace]' >"$code/Cargo.toml"
  echo '# lock' >"$code/Cargo.lock"
  echo '[toolchain]' >"$code/rust-toolchain.toml"
  stub_command cargo
  stub_script cargo <<'SH'
sleep "${CARGO_SECONDS:-0}"
if [[ -e $STUB_FIXTURES/cargo-fails ]]; then
  echo "   Compiling teamd v0.1.0"
  echo "error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error" >&2
  exit 101
fi
built=target/release quick=''
[[ $2 != --profile ]] || built=target/$3 quick=" of $3"
mkdir -p "$built"
printf '#!/bin/sh\necho teamd%s\n' "$quick" >"$built/teamd"
printf '#!/bin/sh\necho team%s\n' "$quick" >"$built/team"
chmod +x "$built/teamd" "$built/team"
echo "$PWD" >>"$STUB_CALLS/cargo.pwd"
SH
  binary=$code/target/release/teamd
  cli=$code/target/release/team
}

# Run a function of the copied tree's teamd.sh, sourced alone as tests/helpers/common.bash
# sources it: teamd <function> [<argument>...]
teamd() {
  run --separate-stderr bash -c 'source "$1"; "${@:2}"' _ "$code/bin/lib/teamd.sh" "$@"
}

# The same as a bats run in a linked worktree does, with the test helpers' profile named:
# teamd_quick <function> [<argument>...]
teamd_quick() {
  run --separate-stderr bash -c 'source "$1"; _teamd_profile=bats; "${@:2}"' _ "$code/bin/lib/teamd.sh" "$@"
}

# A built binary, older than every source (stale) or newer than every one (fresh).
built() {
  mkdir -p "$code/target/release"
  printf '#!/bin/sh\necho old\n' >"$binary"
  chmod +x "$binary"
  case $1 in
    stale) touch -d '2001-01-01 00:00 UTC' "$binary" ;;
    fresh)
      find "$code/crates" "$code/Cargo.toml" "$code/Cargo.lock" "$code/rust-toolchain.toml" \
        "$code/bin/lib/repo-moves.json" -exec touch -d '2 hours ago' {} +
      touch -d '1 hour ago' "$binary"
      ;;
  esac
}

# The cargo calls, one per line.
cargo_calls() {
  cat "$STUB_CALLS/cargo.log" 2>/dev/null || true
}

@test "a fresh teamd is the path, and nothing is built" {
  built fresh
  teamd teamd_path
  assert_equal "$status" 0
  assert_equal "$output" "$binary"
  assert_equal "$(cargo_calls)" ""
  teamd teamd_stale
  assert_equal "$status" 1
  assert_equal "$output" ""
}

@test "a missing teamd is built in the code checkout, quietly and locked, its output in the build log" {
  teamd teamd_stale
  assert_equal "$status" 0
  assert_equal "$output" "target/release/teamd is not built"
  teamd teamd_path
  assert_equal "$status" 0
  assert_equal "$output" "$binary"
  assert_equal "$(cargo_calls)" '["build","--release","--locked","--bin","teamd","--bin","team","--bin","door-discord","-q"]'
  assert_equal "$(cat "$STUB_CALLS/cargo.pwd")" "$code"
  assert_equal "$("$binary")" teamd
  [[ -f $code/target/teamd-build.log && -f $code/target/teamd-build.lock ]]
  # The binary it built is current, so the next call builds nothing.
  teamd teamd_path
  assert_equal "$(cargo_calls | wc -l)" 1
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "a teamd older than any of its sources is stale and built again" {
  local source
  for source in crates/teamd/src/main.rs Cargo.toml Cargo.lock rust-toolchain.toml bin/lib/repo-moves.json; do
    built fresh
    touch "$code/$source"
    teamd teamd_stale
    assert_equal "$status" 0
    assert_equal "$output" "target/release/teamd is older than $source"
  done
  teamd teamd_path
  assert_equal "$status" 0
  assert_equal "$output" "$binary"
  assert_equal "$(cargo_calls | wc -l)" 1
  assert_equal "$("$binary")" teamd
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "a build that leaves the binary as it was still makes it current, as of the build's start" {
  built stale
  # cargo finds nothing to do: the binary is left with its old time.
  stub_script cargo <<<':'
  teamd teamd_path
  assert_equal "$status" 0
  teamd teamd_stale
  assert_equal "$status" 1
  # A source changed during the build reads as newer than what it built.
  stub_script cargo <<<'touch -d "+1 minute" crates/teamd/src/main.rs'
  built stale
  teamd teamd_path
  teamd teamd_stale
  assert_equal "$status" 0
  assert_equal "$output" "target/release/teamd is older than crates/teamd/src/main.rs"
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "two callers at once on a stale teamd build it once, the second taking the first's build" {
  local profile one two
  export CARGO_SECONDS=1
  for profile in '' bats; do
    built stale
    : >"$STUB_CALLS/cargo.log"
    bash -c 'source "$1"; _teamd_profile=$3; teamd_path >"$2"' _ "$code/bin/lib/teamd.sh" "$BATS_TEST_TMPDIR/one" "$profile" &
    one=$!
    bash -c 'source "$1"; _teamd_profile=$3; teamd_path >"$2"' _ "$code/bin/lib/teamd.sh" "$BATS_TEST_TMPDIR/two" "$profile" &
    two=$!
    wait "$one"
    wait "$two"
    assert_equal "$(cat "$BATS_TEST_TMPDIR/one")" "$binary"
    assert_equal "$(cat "$BATS_TEST_TMPDIR/two")" "$binary"
    assert_equal "$(cargo_calls | wc -l)" 1
  done
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "with the tests' profile named, the build is that profile's, put in target/release by a rename and dated at its start, and teamd_build puts the release build back" {
  local release='["build","--release","--locked","--bin","teamd","--bin","team","--bin","door-discord","-q"]'
  local quick='["build","--profile","bats","--locked","--bin","teamd","--bin","team","--bin","door-discord","-q"]'
  built stale
  # Cargo's own copy of the release build is the same file under a second name.
  ln "$binary" "$BATS_TEST_TMPDIR/cargos-own"
  teamd_quick teamd_path
  assert_equal "$status $stderr" "0 "
  assert_equal "$output" "$binary"
  assert_equal "$(cargo_calls)" "$quick"
  assert_equal "$("$binary"), $("$cli")" "teamd of bats, team of bats"
  assert_equal "$("$BATS_TEST_TMPDIR/cargos-own")" old
  [[ ! $binary -nt $code/target/teamd-build.started && ! $binary -ot $code/target/teamd-build.started ]]
  assert_equal "$(find "$code/target/release" -mindepth 1 -printf '%f\n' | sort)" $'team\nteamd'
  # Current for a caller that names no profile too, until a source is newer.
  teamd _teamd_binary_stale teamd
  assert_equal "$status" 1
  teamd team_cli_path
  assert_equal "$output" "$cli"
  assert_equal "$(cargo_calls | wc -l)" 1
  touch -d '+1 minute' "$code/crates/teamd/src/main.rs"
  teamd teamd_stale
  assert_equal "$output" "target/release/teamd is older than crates/teamd/src/main.rs"
  teamd teamd_build
  assert_equal "$status" 0
  assert_equal "$(cargo_calls | tail -n 1)" "$release"
  assert_equal "$("$binary"), $("$cli")" "teamd, team"
}

@test "the tests' profile compiles in no debug assertion and panics on an overflow, as release does" {
  rm "$BATS_TEST_TMPDIR/stubs/cargo"
  needs_command cargo "the case builds a package with this checkout's profiles"
  # The real cargo, on a package of nothing but this checkout's profiles, with whichever toolchain
  # the machine has by default.
  local probe=$BATS_TEST_TMPDIR/probe
  mkdir -p "$probe/src"
  printf '[package]\nname = "probe"\nversion = "0.0.0"\nedition = "2024"\n' >"$probe/Cargo.toml"
  awk '/^\[/ { on = /^\[profile\./ } on' "$REPO_ROOT/Cargo.toml" >>"$probe/Cargo.toml"
  cat >"$probe/src/main.rs" <<'RS'
fn main() {
    println!("debug assertions: {}", cfg!(debug_assertions));
    println!("{}", std::hint::black_box(u8::MAX) + std::hint::black_box(1));
}
RS
  (
    cd "$probe"
    export RUSTUP_HOME=${RUSTUP_HOME:-$RUN_HOME/.rustup} CARGO_HOME=${CARGO_HOME:-$RUN_HOME/.cargo}
    RUSTC_WRAPPER='' cargo build --profile bats --offline -q
  )
  run --separate-stderr "$probe/target/bats/probe"
  assert_equal "$status $output" "101 debug assertions: false"
  assert_contains "$stderr" "attempt to add with overflow"
}

@test "a failed build of the tests' profile, or one that cannot be put in place, refuses naming why, and leaves the program there" {
  built stale
  touch "$STUB_FIXTURES/cargo-fails"
  teamd_quick teamd_path
  assert_equal "$status" 1
  assert_equal "$stderr" "cannot build teamd: error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error; the log: $code/target/teamd-build.log; run cargo build --profile bats --locked --bin teamd in $code"
  assert_equal "$("$binary")" old
  rm "$STUB_FIXTURES/cargo-fails"
  mkdir "$code/target/release/.teamd.next"
  teamd_quick teamd_path
  assert_equal "$status" 1
  assert_equal "$stderr" "cannot build teamd: cannot put target/bats/teamd in target/release; the log: $code/target/teamd-build.log; run cargo build --profile bats --locked --bin teamd in $code"
  assert_equal "$("$binary")" old
}

@test "a failed build refuses with the log's last line, its path and the command to run" {
  touch "$STUB_FIXTURES/cargo-fails"
  teamd teamd_path
  assert_equal "$status" 1
  assert_equal "$output" ""
  assert_equal "$stderr" "cannot build teamd: error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error; the log: $code/target/teamd-build.log; run cargo build --release --locked --bin teamd in $code"
  assert_equal "$(cat "$code/target/teamd-build.log")" "   Compiling teamd v0.1.0
error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error"
  # A build that fails with nothing on stdout or stderr: its exit code.
  stub_script cargo <<<'exit 3'
  teamd teamd_path
  assert_equal "$stderr" "cannot build teamd: cargo exited 3; the log: $code/target/teamd-build.log; run cargo build --release --locked --bin teamd in $code"
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "a build lock held past the wait refuses as teamd being built, building nothing" {
  built stale
  mkdir -p "$code/target"
  local held start
  exec {held}>>"$code/target/teamd-build.lock"
  flock -x "$held"
  start=$EPOCHREALTIME
  teamd teamd_build 1
  under_seconds 5 "$start"
  assert_equal "$status" 1
  assert_equal "$stderr" "teamd is being built (target/teamd-build.lock); try again once it ends"
  # A fresh one needs no lock.
  built fresh
  teamd teamd_path 1
  assert_equal "$status" 0
  assert_equal "$output" "$binary"
  exec {held}>&-
  assert_equal "$(cargo_calls)" ""
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "with a wait, a missing or stale teamd is refused naming why, building nothing and taking no lock" {
  local start
  start=$EPOCHREALTIME
  teamd teamd_path 1
  under_seconds 5 "$start"
  assert_equal "$status" 1
  assert_equal "$stderr" "teamd is stale: target/release/teamd is not built; a script with no wait builds it, or run cargo build --release --locked --bin teamd in $code"
  built stale
  teamd teamd_path 1
  assert_equal "$status" 1
  assert_equal "$stderr" "teamd is stale: target/release/teamd is older than crates; a script with no wait builds it, or run cargo build --release --locked --bin teamd in $code"
  assert_equal "$(cargo_calls)" ""
  [[ ! -e $code/target/teamd-build.lock ]]
  # With no wait it is built.
  teamd teamd_path
  assert_equal "$status" 0
  assert_equal "$output" "$binary"
  assert_equal "$(cargo_calls | wc -l)" 1
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "with a wait, a stale teamd waits for the build lock's holder, and runs what it left current" {
  built stale
  mkdir -p "$code/target"
  local holder tick held=$BATS_TEST_TMPDIR/held
  bash -c 'exec 9>>"$1" && flock -x 9 && : >"$2" && sleep 1 && touch "$3"' _ \
    "$code/target/teamd-build.lock" "$held" "$binary" 3>&- &
  holder=$!
  for ((tick = 0; tick < 100; tick++)); do
    [[ ! -e $held ]] || break
    pause 0.05
  done
  teamd teamd_path 30
  wait "$holder"
  assert_equal "$status $stderr" "0 "
  assert_equal "$output" "$binary"
  assert_equal "$(cargo_calls)" ""
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "with a wait, a teamd still stale when the build lock stays held past it is refused" {
  built stale
  mkdir -p "$code/target"
  local held start
  exec {held}>>"$code/target/teamd-build.lock"
  flock -x "$held"
  start=$EPOCHREALTIME
  teamd teamd_path 1
  under_seconds 5 "$start"
  exec {held}>&-
  assert_equal "$status" 1
  assert_equal "$stderr" "teamd is stale: target/release/teamd is older than crates; a script with no wait builds it, or run cargo build --release --locked --bin teamd in $code"
  assert_equal "$(cargo_calls)" ""
}

@test "teamd_build builds a fresh teamd too, and team with it" {
  built fresh
  teamd teamd_build
  assert_equal "$status" 0
  assert_equal "$output" ""
  assert_equal "$(cargo_calls)" '["build","--release","--locked","--bin","teamd","--bin","team","--bin","door-discord","-q"]'
  assert_equal "$("$binary")" teamd
  assert_equal "$("$cli")" team
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "a missing team is built by the same build, which makes teamd current too" {
  built stale
  teamd team_cli_path
  assert_equal "$status" 0
  assert_equal "$output" "$cli"
  assert_equal "$(cargo_calls)" '["build","--release","--locked","--bin","teamd","--bin","team","--bin","door-discord","-q"]'
  assert_equal "$("$cli")" team
  assert_equal "$("$binary")" teamd
  [[ ! $cli -nt $binary && ! $binary -nt $cli ]]
  # One build served both.
  teamd teamd_path
  assert_equal "$output" "$binary"
  teamd team_cli_path
  assert_equal "$output" "$cli"
  assert_equal "$(cargo_calls | wc -l)" 1
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "team's own freshness decides team_cli_path, and its refusals name team" {
  built fresh
  teamd team_cli_path 1
  assert_equal "$status" 1
  assert_equal "$stderr" "team is stale: target/release/team is not built; a script with no wait builds it, or run cargo build --release --locked --bin team in $code"
  # A fresh teamd beside a stale team: team is built, teamd's path builds nothing.
  cp "$binary" "$cli"
  touch -d '3 hours ago' "$cli"
  teamd teamd_path
  assert_equal "$output" "$binary"
  assert_equal "$(cargo_calls)" ""
  teamd team_cli_path 1
  assert_equal "$stderr" "team is stale: target/release/team is older than crates; a script with no wait builds it, or run cargo build --release --locked --bin team in $code"
  touch "$STUB_FIXTURES/cargo-fails"
  teamd team_cli_path
  assert_equal "$status" 1
  assert_equal "$stderr" "cannot build team: error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error; the log: $code/target/teamd-build.log; run cargo build --release --locked --bin team in $code"
  rm "$STUB_FIXTURES/cargo-fails"
  teamd team_cli_path
  assert_equal "$status" 0
  assert_equal "$output" "$cli"
  assert_equal "$("$cli")" team
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "team_project runs the binary team_cli_path names as team project, with the team home and the library, and fails with its one line when none can be built" {
  built fresh
  printf '#!/bin/sh\necho "$# $*|$TEAM_HOME|$TEAM_LIB"\n' >"$cli"
  chmod +x "$cli"
  touch -d '1 hour ago' "$cli"
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; shift; team_project "$@"' _ "$code" alpha repo
  assert_equal "$status $output" "0 3 project alpha repo|$TEAM_HOME|$code/bin/lib"
  assert_equal "$(cargo_calls)" ""
  # No team binary and cargo cannot build one: team_cli_path's line, and nothing else.
  rm "$cli"
  touch "$STUB_FIXTURES/cargo-fails"
  teamd team_cli_path
  local line=$stderr
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; shift; team_project "$@"' _ "$code" --list
  assert_equal "$status $output" "1 "
  assert_equal "$stderr" "$line"
  assert_contains "$line" "cannot build team: "
}

# bats test_tags=wall-clock
@test "team_models runs the binary team_cli_path names as team models, with the team home and the library, and fails with its one line when none can be built" {
  built fresh
  printf '#!/bin/sh\necho "$# $*|$TEAM_HOME|$TEAM_LIB"\n' >"$cli"
  chmod +x "$cli"
  touch -d '1 hour ago' "$cli"
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; shift; team_models "$@"' _ "$code" resolve --category default
  assert_equal "$status $output" "0 4 models resolve --category default|$TEAM_HOME|$code/bin/lib"
  assert_equal "$(cargo_calls)" ""
  rm "$cli"
  touch "$STUB_FIXTURES/cargo-fails"
  teamd team_cli_path
  local line=$stderr
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; shift; team_models "$@"' _ "$code" --check
  assert_equal "$status $output" "1 "
  assert_equal "$stderr" "$line"
  assert_contains "$line" "cannot build team: "
}

@test "TEAM_TEAMD is taken as it is, checked only for being an executable file" {
  local other=$BATS_TEST_TMPDIR/prebuilt/teamd
  mkdir -p "${other%/*}"
  printf '#!/bin/sh\n' >"$other"
  chmod +x "$other"
  # The checkout's own is missing, and nothing builds it.
  TEAM_TEAMD=$other teamd teamd_path
  assert_equal "$status" 0
  assert_equal "$output" "$other"
  assert_equal "$(cargo_calls)" ""
  chmod -x "$other"
  TEAM_TEAMD=$other teamd teamd_path
  assert_equal "$status" 1
  assert_equal "$stderr" "TEAM_TEAMD names $other, which is not an executable file"
  TEAM_TEAMD=$BATS_TEST_TMPDIR/prebuilt teamd teamd_path
  assert_equal "$status" 1
  assert_equal "$stderr" "TEAM_TEAMD names $BATS_TEST_TMPDIR/prebuilt, which is not an executable file"
}

@test "TEAM_CLI is taken as it is, checked only for being an executable file" {
  local other=$BATS_TEST_TMPDIR/prebuilt/team
  mkdir -p "${other%/*}"
  printf '#!/bin/sh\n' >"$other"
  chmod +x "$other"
  TEAM_CLI=$other teamd team_cli_path
  assert_equal "$status" 0
  assert_equal "$output" "$other"
  assert_equal "$(cargo_calls)" ""
  chmod -x "$other"
  TEAM_CLI=$other teamd team_cli_path
  assert_equal "$status" 1
  assert_equal "$stderr" "TEAM_CLI names $other, which is not an executable file"
}

@test "the sandbox hands every test the run's one teamd, behind the launcher of its service, as TEAM_TEAMD" {
  [[ -n $TEAMD_FOR_TESTS && -x $TEAMD_FOR_TESTS ]]
  assert_equal "$sandbox_teamd" "$REPO_ROOT/tests/helpers/teamd-for-tests"
}

@test "the sandbox hands every test the run's one team, behind the launcher that starts its service, as TEAM_CLI" {
  [[ -n $TEAM_CLI_FOR_TESTS && -x $TEAM_CLI_FOR_TESTS ]]
  assert_equal "$sandbox_team_cli" "$REPO_ROOT/tests/helpers/team-for-tests"
}
