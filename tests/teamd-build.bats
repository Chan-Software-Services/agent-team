#!/usr/bin/env bats
# bin/lib/teamd.sh: the teamd bash runs (teamd_path) and the team bin/team runs (team_cli_path),
# built together under one lock when the one asked for is missing or older than its sources, and the
# build team-merge and team-bootstrap run (teamd_build), on a copied code tree whose cargo is the
# logging stub: it writes teamd and team where the profile it is given puts them (target/release,
# target/bats) in the directory it runs in, or fails as a build that does not compile. Then the
# store of the primary checkout's builds, which a linked worktree of the same sources takes from in
# place of a build, on a stub cargo whose binaries print the checkout they serve (slotted_builds).

# The helpers would build this checkout's teamd and team first; no test here runs either. The door
# is named too, as CI names all three, so a test that does not unset it fails here as there.
TEAM_TEAMD=${TEAM_TEAMD:-$(type -P false)} TEAM_CLI=${TEAM_CLI:-$(type -P false)}
TEAM_DOOR_DISCORD=${TEAM_DOOR_DISCORD:-$(type -P false)}
export TEAM_TEAMD TEAM_CLI TEAM_DOOR_DISCORD

load helpers/common

setup() {
  sandbox
  sandbox_teamd=${TEAM_TEAMD:-}
  sandbox_team_cli=${TEAM_CLI:-}
  unset TEAM_TEAMD TEAM_CLI TEAM_DOOR_DISCORD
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

# A stub rustc that names a toolchain, and a stub cargo whose binaries hold the code directory they
# were built for in the slot of crates/team-api/src/paths.rs, print it when run, and are all three
# there. It runs $STUB_FIXTURES/during-build.sh first, when there is one.
slotted_builds() {
  stub_command rustc
  stub_script rustc <<<'printf "%s\n" "rustc ${STUB_TOOLCHAIN:-1.100.0} (stub)" "host: stub"'
  stub_script cargo <<'SH'
[[ ! -e $STUB_FIXTURES/during-build.sh ]] || bash "$STUB_FIXTURES/during-build.sh"
built=target/release
[[ $2 != --profile ]] || built=target/$3
mkdir -p "$built"
serves=${TEAM_BUILD_CODE_DIR:-$PWD} mark='agent-team code directory slot: '
for name in teamd team door-discord; do
  {
    printf '%s\n' '#!/bin/sh' "printf '%s serves ' $name" \
      "tail -n 1 \"\$0\" | tr -d '\\000' | sed 's/agent-team code directory slo[t]: //g'" exit
    printf '%s%s' "$mark" "$serves"
    head -c "$((4096 - ${#serves}))" /dev/zero
    printf '%s\n' "$mark"
  } >"$built/$name"
  chmod +x "$built/$name"
done
SH
  store=$HOME/.local/state/agent-team/rust-builds
}

# The keys of the store's builds, one per line.
stored_builds() {
  [[ ! -d $store ]] || (cd "$store" && find . -mindepth 1 -maxdepth 1 ! -name lock -printf '%f\n' | LC_ALL=C sort)
}

# The key a build of the copied tree has now: store_key [<setting>=<value>...]
store_key() {
  env "$@" bash -c 'source "$1" && _teamd_store_key' _ "$code/bin/lib/teamd.sh"
}

# A linked worktree of the copied tree at $worktree, with the same sources, beside the copied tree
# as a primary checkout whose build is stored and whose cargo calls are forgotten.
stored_and_worktree() {
  slotted_builds
  worktree=$BATS_TEST_TMPDIR/worktree
  cp -R "$code" "$worktree"
  echo 'gitdir: /nowhere' >"$worktree/.git"
  mkdir "$code/.git"
  teamd teamd_build
  assert_equal "$status $(stored_builds | wc -l)" "0 1"
  rm "$STUB_CALLS/cargo.log"
}

# Run a function of the worktree's teamd.sh: in_worktree <function> [<argument>...]
in_worktree() {
  run --separate-stderr bash -c 'source "$1"; "${@:2}"' _ "$worktree/bin/lib/teamd.sh" "$@"
}

# The worktree's binaries were built there by one cargo, and serve it: built_there
built_there() {
  assert_equal "$status $stderr" "0 "
  assert_equal "$(cargo_calls | wc -l)" 1
  assert_equal "$("$worktree/target/release/teamd")" "teamd serves $worktree"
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

# A compiler cache server that cargo's compile starts keeps that compile's environment (see
# bin/lib/teamd.sh).
@test "the build's cargo gets no TMPDIR, unless RUSTC_WRAPPER is set empty, as the sandbox sets it" {
  assert_equal "${RUSTC_WRAPPER-unset}" ''
  stub_script cargo <<'SH'
echo "${TMPDIR-unset}" >>"$STUB_CALLS/cargo.tmpdir"
mkdir -p target/release
: >target/release/teamd
chmod +x target/release/teamd
SH
  RUSTC_WRAPPER='' teamd teamd_build
  assert_equal "$status" 0
  RUSTC_WRAPPER=sccache teamd teamd_build
  assert_equal "$status" 0
  unset RUSTC_WRAPPER
  teamd teamd_build
  assert_equal "$status" 0
  assert_equal "$(cat "$STUB_CALLS/cargo.tmpdir")" "$TMPDIR
unset
unset"
}

@test "a build through sccache has the team's compile server started" {
  compile_server_stubs
  RUSTC_WRAPPER=sccache teamd teamd_build
  assert_equal "$status" 0
  assert_contains "$(stub_calls systemd-run)" "--unit=agent-team-sccache-$SCCACHE_SERVER_PORT.service"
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
@test "a release build that links cargo's own file over a program of the same bytes leaves the program the file it was, and cargo's file its time" {
  built stale
  local cargos=$code/target/release/build/teamd/0123456789abcdef/out/teamd before
  mkdir -p "${cargos%/*}"
  cp -p "$binary" "$cargos"
  before=$(stat -c '%i %Y' "$binary")
  local cargos_before
  cargos_before=$(stat -c '%i %Y' "$cargos")
  # A build that fails leaves the program its time too.
  stub_script cargo <<<'ln -f target/release/build/teamd/0123456789abcdef/out/teamd target/release/teamd; exit 101'
  teamd teamd_path
  assert_equal "$status" 1
  assert_equal "$(stat -c '%i %Y' "$binary")" "$before"
  stub_script cargo <<<'ln -f target/release/build/teamd/0123456789abcdef/out/teamd target/release/teamd'
  teamd teamd_path
  assert_equal "$status $stderr" "0 "
  assert_equal "$(stat -c '%i %Y' "$binary")" "${before% *} $(stat -c %Y "$code/target/teamd-build.started")"
  assert_equal "$(stat -c '%i %Y' "$cargos")" "$cargos_before"
  # A second name that cannot be made, as where there are no hard links, says nothing.
  stub_command ln
  stub_script ln <<<'echo "ln: failed to create hard link" >&2; exit 1'
  stub_script cargo <<<':'
  built stale
  teamd teamd_path
  assert_equal "$status $stderr" "0 "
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

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "a release build whose program cannot be put in place leaves none dated after the build's start" {
  built stale
  # Cargo links a file of its own over each program, dated after the build's start as the end of a
  # compile is.
  stub_script cargo <<'SH'
for name in teamd team door-discord; do
  cp target/release/teamd "target/cargos-$name"
  echo "# $name" >>"target/cargos-$name"
  touch -d '+1 minute' "target/cargos-$name"
  ln -f "target/cargos-$name" "target/release/$name"
done
SH
  mkdir "$code/target/release/.teamd.next"
  teamd teamd_path
  assert_equal "$status" 1
  assert_equal "$stderr" "cannot build teamd: cannot put target/release/teamd in target/release; the log: $code/target/teamd-build.log; run cargo build --release --locked --bin teamd in $code"
  assert_equal "$(find "$code/target/release" -type f -newer "$code/target/teamd-build.started" -printf '%f\n')" ""
  # Where a copy can be made, cargo's file keeps its time.
  [[ $code/target/cargos-team -nt $code/target/teamd-build.started ]]
  [[ $code/target/cargos-door-discord -nt $code/target/teamd-build.started ]]
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while the kernel writes a new file's, and the build's stamp, from the real one.
# bats test_tags=wall-clock
@test "a release build that fails after cargo linked a program leaves it dated no later than the build's start" {
  built stale
  stub_script cargo <<'SH'
cp target/release/teamd target/cargos-team
touch -d '+1 minute' target/cargos-team
ln -f target/cargos-team target/release/team
exit 101
SH
  teamd teamd_path
  assert_equal "$status" 1
  [[ ! $code/target/release/team -nt $code/target/teamd-build.started ]]
  [[ $code/target/cargos-team -nt $code/target/teamd-build.started ]]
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

@test "teamd_build in a primary checkout stores its three binaries under the key of what they were built from" {
  slotted_builds
  mkdir "$code/.git"
  teamd teamd_build
  assert_equal "$status $stderr" "0 "
  local key
  key=$(store_key)
  [[ $key =~ ^[0-9a-f]{64}$ ]]
  assert_equal "$(stored_builds)" "$key"
  local name
  for name in teamd team door-discord; do cmp "$code/target/release/$name" "$store/$key/$name"; done
  (cd "$store/$key" && sha256sum --quiet -c sums)
}

@test "only a primary checkout's teamd_build fills the store: a worktree's, a plain copy's, the tests' profile's and teamd_path's own build do not" {
  slotted_builds
  teamd teamd_build
  assert_equal "$status $(stored_builds)" "0 "
  echo 'gitdir: /nowhere' >"$code/.git"
  teamd teamd_build
  assert_equal "$status $(stored_builds)" "0 "
  rm "$code/.git" "$binary"
  mkdir "$code/.git"
  teamd teamd_path
  assert_equal "$status $(stored_builds)" "0 "
  teamd_quick teamd_build
  assert_equal "$status $(stored_builds)" "0 "
  assert_equal "$(cargo_calls | wc -l)" 4
}

@test "the store's key follows every source's content, the toolchain and the build's settings, and no place, time or setting that changes no output" {
  slotted_builds
  local key other=$BATS_TEST_TMPDIR/elsewhere source
  key=$(store_key)
  [[ -n $key ]]
  cp -R "$code" "$other"
  find "$other" -exec touch -d '3 days ago' {} +
  assert_equal "$(bash -c 'source "$1" && _teamd_store_key' _ "$other/bin/lib/teamd.sh")" "$key"
  assert_equal "$(store_key CARGO_BUILD_JOBS=3 RUSTC_WRAPPER=/opt/bin/sccache CARGO_TERM_COLOR=never)" "$key"
  local changed=("$key")
  for source in crates/teamd/src/main.rs Cargo.toml Cargo.lock rust-toolchain.toml bin/lib/repo-moves.json; do
    cp "$code/$source" "$BATS_TEST_TMPDIR/kept"
    printf ' ' >>"$code/$source"
    changed+=("$(store_key)")
    cat "$BATS_TEST_TMPDIR/kept" >"$code/$source"
  done
  assert_equal "$(store_key)" "$key"
  echo 'fn untracked() {}' >"$code/crates/teamd/src/untracked.rs"
  changed+=("$(store_key)")
  mv "$code/crates/teamd/src/untracked.rs" "$code/crates/teamd/src/renamed.rs"
  changed+=("$(store_key)")
  rm "$code/crates/teamd/src/renamed.rs"
  mkdir "$code/.cargo"
  echo '[build]' >"$code/.cargo/config.toml"
  changed+=("$(store_key)")
  rm -r "${code:?}/.cargo"
  changed+=("$(store_key STUB_TOOLCHAIN=1.101.0)" "$(store_key CARGO_PROFILE_RELEASE_LTO=fat)"
    "$(store_key RUSTFLAGS=-Copt-level=1)" "$(store_key RUSTC_WRAPPER=/opt/bin/other)"
    "$(store_key CPLUS_INCLUDE_PATH=/opt/include)")
  assert_equal "${#changed[@]}" 14
  assert_equal "$(printf '%s\n' "${changed[@]}" | grep -cE '^[0-9a-f]{64}$')" 14
  assert_equal "$(printf '%s\n' "${changed[@]}" | sort -u | wc -l)" 14
}

@test "a build whose parts cannot all be read has no key, and is made and not stored" {
  slotted_builds
  mkdir "$code/.git" "$code/.cargo"
  echo 'include = "more.toml"' >"$code/.cargo/config.toml"
  run store_key
  assert_equal "$status $output" "1 "
  teamd teamd_build
  assert_equal "$status $(stored_builds)" "0 "
  rm -r "${code:?}/.cargo"
  # A source that cannot be read is no error of the build's own, so nothing is said of it.
  ln -s /nowhere "$code/crates/gone"
  teamd teamd_build
  assert_equal "$status $stderr $(stored_builds)" "0  "
  rm "$code/crates/gone"
  stub_script rustc <<<'exit 1'
  run store_key
  assert_equal "$status $output" "1 "
  teamd teamd_build
  assert_equal "$status $(stored_builds)" "0 "
}

@test "a source changed while the build ran stores nothing, and a store that cannot be written fails no build" {
  slotted_builds
  mkdir "$code/.git"
  echo "echo '// edited' >>\"$code/crates/teamd/src/main.rs\"" >"$STUB_FIXTURES/during-build.sh"
  teamd teamd_build
  assert_equal "$status $(stored_builds)" "0 "
  rm "$STUB_FIXTURES/during-build.sh"
  rm -rf "${store:?}"
  mkdir -p "${store%/*}"
  : >"$store"
  teamd teamd_build
  assert_equal "$status $stderr" "0 "
  [[ -x $binary && ! -s $store ]]
}

@test "a copy into the store that fails on its last binary stores nothing, and fails no build" {
  slotted_builds
  mkdir "$code/.git"
  REAL_CP=$(type -P cp)
  export REAL_CP
  stub_command cp
  # The disk fills on the last binary, which is left a byte short.
  stub_script cp <<'SH'
"$REAL_CP" "$@" || exit
into=${!#}
[[ $into == */.new.* ]] || exit 0
[[ -d $into ]] || into=${into%/*}
[[ -e $into/door-discord ]] || exit 0
truncate -s -1 "$into/door-discord"
echo cut >>"$STUB_CALLS/cp.cut"
exit 1
SH
  teamd teamd_build
  assert_equal "$status $stderr $(stored_builds)" "0  "
  assert_equal "$(cat "$STUB_CALLS/cp.cut")" cut
}

# wall-clock: the store orders its builds by their directories' times, which the test sets through
# touch -d from the moved clock while the kernel writes a new one's from the real one.
# bats test_tags=wall-clock
@test "the store keeps the newest builds alone, and a fill removes what a killed one left" {
  slotted_builds
  mkdir -p "$code/.git" "$store/.new.1"
  local n
  for ((n = 1; n <= 10; n++)); do
    mkdir "$store/old-$n"
    touch -d "$((n + 1)) hours ago" "$store/old-$n"
  done
  teamd teamd_build
  assert_equal "$status" 0
  assert_equal "$(stored_builds)" "$({ store_key; printf 'old-%s\n' 1 2 3 4 5 6 7 8 9; } | LC_ALL=C sort)"
}

@test "a linked worktree with the sources of a stored build starts no cargo, and its three binaries serve it" {
  stored_and_worktree
  in_worktree teamd_path
  assert_equal "$status $stderr" "0 "
  assert_equal "$output" "$worktree/target/release/teamd"
  local name
  for name in teamd team door-discord; do
    assert_equal "$("$worktree/target/release/$name")" "$name serves $worktree"
    # The primary checkout's own, and the stored one, still serve the primary checkout.
    assert_equal "$("$code/target/release/$name")" "$name serves $code"
    assert_equal "$("$store/$(stored_builds)/$name")" "$name serves $code"
  done
  in_worktree teamd_current
  assert_equal "$status" 0
  in_worktree team_cli_path
  in_worktree door_discord_path
  assert_equal "$status $output" "0 $worktree/target/release/door-discord"
  assert_equal "$(cargo_calls)" ""
  # Nothing but the three is left in target/release.
  assert_equal "$(find "$worktree/target/release" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" "$(printf '%s\n' door-discord team teamd)"
}

# wall-clock: freshness compares file times, which the kernel writes from the real clock.
# bats test_tags=wall-clock
@test "with the tests' profile named, a worktree takes the stored build first, and builds that profile's only once a source differs" {
  stored_and_worktree
  local quick='source "$1"; _teamd_profile=bats; teamd_path'
  run --separate-stderr bash -c "$quick" _ "$worktree/bin/lib/teamd.sh"
  assert_equal "$status $stderr $(cargo_calls)" "0  "
  assert_equal "$("$worktree/target/release/teamd")" "teamd serves $worktree"
  echo '// edited' >>"$worktree/crates/teamd/src/main.rs"
  run --separate-stderr bash -c "$quick" _ "$worktree/bin/lib/teamd.sh"
  built_there
  assert_contains "$(cargo_calls)" '"--profile","bats"'
}

# wall-clock: freshness compares file times, which the kernel writes from the real clock.
# bats test_tags=wall-clock
@test "a taken binary is as old as the take, so a source changed after it is newer and builds" {
  stored_and_worktree
  in_worktree teamd_path
  echo '// edited' >>"$worktree/crates/teamd/src/main.rs"
  in_worktree teamd_path
  built_there
}

@test "a worktree whose sources, toolchain or settings are not the stored build's builds as before" {
  stored_and_worktree
  local change
  for change in "printf ' ' >>Cargo.toml" 'echo "fn new() {}" >crates/teamd/src/untracked.rs' \
    'export STUB_TOOLCHAIN=1.101.0' 'export CARGO_PROFILE_RELEASE_LTO=fat'; do
    rm -rf "${worktree:?}/target" "${STUB_CALLS:?}/cargo.log"
    run --separate-stderr bash -c 'cd "$1" && eval "$2" && source bin/lib/teamd.sh && teamd_path' _ "$worktree" "$change"
    built_there
    cp "$code/Cargo.toml" "$worktree/Cargo.toml"
    rm -f "$worktree/crates/teamd/src/untracked.rs"
  done
}

@test "a damaged, cut or half-written stored build is never put in place: the worktree builds as before" {
  stored_and_worktree
  local entry damage
  entry=$store/$(stored_builds)
  cp -R "$entry" "$BATS_TEST_TMPDIR/whole"
  for damage in 'printf X | dd of=team bs=1 seek=20 conv=notrunc status=none' 'truncate -s 100 door-discord' \
    'rm door-discord' 'rm sums' ': >sums' 'sed -i "s/code directory slot/code directory gone/" teamd; sha256sum teamd team door-discord >sums' \
    'tail -n 1 teamd >>teamd; sha256sum teamd team door-discord >sums'; do
    rm -rf "${entry:?}" "${worktree:?}/target" "${STUB_CALLS:?}/cargo.log"
    cp -R "$BATS_TEST_TMPDIR/whole" "$entry"
    (cd "$entry" && eval "$damage")
    in_worktree teamd_path
    built_there
    assert_equal "$(find "$worktree/target/release" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" "$(printf '%s\n' door-discord team teamd)"
  done
}

@test "a store whose lock a fill holds past the wait is left, and the worktree builds" {
  stored_and_worktree
  local held
  exec {held}>>"$store/lock"
  flock -x "$held"
  run --separate-stderr bash -c 'source "$1"; _teamd_store_wait=0.2; teamd_path' _ "$worktree/bin/lib/teamd.sh"
  exec {held}>&-
  built_there
}

@test "only a build that would start is looked up in the store: not a wait's refusal, a worktree's teamd_build or the primary checkout" {
  stored_and_worktree
  in_worktree teamd_path 1
  assert_equal "$status" 1
  assert_contains "$stderr" "teamd is stale: target/release/teamd is not built"
  [[ ! -e $worktree/target ]]
  in_worktree teamd_build
  built_there
  rm "$binary" "$STUB_CALLS/cargo.log"
  teamd teamd_path
  assert_equal "$status $(cargo_calls | wc -l)" "0 1"
}
