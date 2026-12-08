# The binaries bash runs, built from the code checkout when missing or stale: teamd (crates/teamd),
# team (crates/team-cli) and door-discord (crates/door-discord). Sourced by bin/lib/team.sh, so
# every script that sources the library has it, by bin/team, and alone by
# tests/helpers/common.bash, which resolves the one teamd, team and door-discord every test runs:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/teamd.sh"
#
# The binaries are the code checkout's target/release/teamd, target/release/team and
# target/release/door-discord (the checkout is the directory above bin/), built together, so one
# build serves all three, by
#   cargo build --release --locked --bin teamd --bin team --bin door-discord -q
# under an exclusive flock on target/teamd-build.lock, cargo's output in target/teamd-build.log.
# A binary is current when no source is newer than it: no file or directory under crates/, nor
# Cargo.toml, Cargo.lock, rust-toolchain.toml or bin/lib/repo-moves.json. A build that succeeds
# gives each binary the time the build started, so a build cargo found nothing to do for still
# makes them current, and a source changed while it ran still reads as newer.
# It provides:
#   teamd_path [<seconds>]
#                       prints the path of the teamd to run. With TEAM_TEAMD set (the tests' and
#                       CI's prebuilt binary), that path, which must be an executable file, and
#                       nothing else is checked. Otherwise the checkout's binary, built first when
#                       it is missing or stale; the freshness test runs again once the build lock
#                       is held, so two scripts at once build it once, waiting for the lock for
#                       as long as the build holds it. With <seconds> (as ledger_append's wait),
#                       a missing or stale binary is refused, never built, so a caller that
#                       bounds its wait (a hook) never runs a build or waits on one.
#   team_cli_path [<seconds>]
#                       the same for team, bin/team's binary, with TEAM_CLI in place of TEAM_TEAMD.
#   door_discord_path [<seconds>]
#                       the same for door-discord, with TEAM_DOOR_DISCORD in place of TEAM_TEAMD.
#   teamd_build [<seconds>]
#                       builds the checkout's binaries under the same lock, current or not:
#                       team-merge after its fast-forward, team-bootstrap's teamd stage.
#                       team-merge runs it, and teamd_path, in a new Bash that sources this file as
#                       the fast-forward left it, so both stay callable with this file sourced alone.
#   teamd_stale
#                       true when the checkout's teamd is missing or older than a source,
#                       printing why ("target/release/teamd is not built", or "... is older than
#                       <source>", relative to the checkout); false, printing nothing, when it is
#                       current: team-doctor's teamd line.
# On failure teamd_path, team_cli_path and teamd_build return 1 with one line on stderr, no script
# name before it, for the caller to die with or say, <binary> being teamd, team or door-discord
# (teamd_build's is teamd):
#   <binary> is being built (target/teamd-build.lock); try again once it ends
#   <binary> is stale: <the reason, as teamd_stale's>; a script with no wait builds it, or run cargo build --release --locked --bin <binary> in <checkout>
#   cannot build <binary>: <the log's last line>; the log: <path>; run cargo build --release --locked --bin <binary> in <checkout>
#   TEAM_TEAMD names <path>, which is not an executable file
#   TEAM_CLI names <path>, which is not an executable file
#   TEAM_DOOR_DISCORD names <path>, which is not an executable file
# shellcheck shell=bash

# The code checkout this file belongs to.
_teamd_code=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

# Why the checkout's <binary> is missing or stale, true when it is: _teamd_binary_stale <binary>
_teamd_binary_stale() {
  local binary=$_teamd_code/target/release/$1 source teamd_sources=() newer
  if [[ ! -e $binary ]]; then
    echo "target/release/$1 is not built"
    return 0
  fi
  for source in crates Cargo.toml Cargo.lock rust-toolchain.toml bin/lib/repo-moves.json; do
    [[ ! -e $_teamd_code/$source ]] || teamd_sources+=("$_teamd_code/$source")
  done
  ((${#teamd_sources[@]})) || return 1
  newer=$(find "${teamd_sources[@]}" -newer "$binary" -print -quit 2>/dev/null) || true
  [[ -n $newer ]] || return 1
  echo "target/release/$1 is older than ${newer#"$_teamd_code"/}"
}

teamd_stale() {
  _teamd_binary_stale teamd
}

# Build all three under the lock, for <binary>: _teamd_locked_build <binary> <if-stale|always> [<seconds>]
_teamd_locked_build() {
  local target=$_teamd_code/target teamd_wait=() fd rc=0 last built
  local log=$target/teamd-build.log started=$target/teamd-build.started
  local fix="run cargo build --release --locked --bin $1 in $_teamd_code"
  [[ -z ${3:-} ]] || teamd_wait=(-w "$3")
  if ! { mkdir -p "$target" && exec {fd}>>"$target/teamd-build.lock"; } 2>/dev/null; then
    echo "cannot build $1: cannot open its lock, $target/teamd-build.lock; $fix" >&2
    return 1
  fi
  if ! flock -x "${teamd_wait[@]}" "$fd"; then
    exec {fd}>&-
    echo "$1 is being built (target/teamd-build.lock); try again once it ends" >&2
    return 1
  fi
  if [[ $2 == if-stale ]] && ! _teamd_binary_stale "$1" >/dev/null; then
    exec {fd}>&-
    return 0
  fi
  touch "$started"
  # cargo's children (an sccache server) may outlive it: none of them holds the lock.
  (cd "$_teamd_code" && cargo build --release --locked --bin teamd --bin team --bin door-discord -q) >"$log" 2>&1 </dev/null {fd}>&- || rc=$?
  if ((rc == 0)) && [[ -x $target/release/$1 ]]; then
    for built in teamd team door-discord; do
      [[ ! -x $target/release/$built ]] || touch -r "$started" "$target/release/$built"
    done
    exec {fd}>&-
    return 0
  fi
  exec {fd}>&-
  last=$(grep . "$log" | tail -n 1) || true
  ((rc)) || last=${last:-cargo built no target/release/$1}
  echo "cannot build $1: ${last:-cargo exited $rc}; the log: $log; $fix" >&2
  return 1
}

# The path of <binary>, as teamd_path says: _teamd_binary_path <binary> <variable> [<seconds>]
_teamd_binary_path() {
  local prebuilt=${!2:-} teamd_stale_reason
  if [[ -n $prebuilt ]]; then
    if [[ ! -f $prebuilt || ! -x $prebuilt ]]; then
      echo "$2 names $prebuilt, which is not an executable file" >&2
      return 1
    fi
    printf '%s\n' "$prebuilt"
    return 0
  fi
  if teamd_stale_reason=$(_teamd_binary_stale "$1"); then
    if [[ -n ${3:-} ]]; then
      echo "$1 is stale: $teamd_stale_reason; a script with no wait builds it, or run cargo build --release --locked --bin $1 in $_teamd_code" >&2
      return 1
    fi
    _teamd_locked_build "$1" if-stale || return 1
  fi
  printf '%s\n' "$_teamd_code/target/release/$1"
}

teamd_path() {
  _teamd_binary_path teamd TEAM_TEAMD "${1:-}"
}

team_cli_path() {
  _teamd_binary_path team TEAM_CLI "${1:-}"
}

door_discord_path() {
  _teamd_binary_path door-discord TEAM_DOOR_DISCORD "${1:-}"
}

teamd_build() {
  _teamd_locked_build teamd always "${1:-}"
}
