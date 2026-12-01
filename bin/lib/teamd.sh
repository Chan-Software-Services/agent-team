# The teamd bash runs (crates/teamd), built from the code checkout when it is missing or stale.
# Sourced by bin/lib/team.sh, so every script that sources the library has it, and alone by
# tests/helpers/common.bash, which resolves the one teamd every test runs:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/teamd.sh"
#
# The binary is the code checkout's target/release/teamd (the checkout is the directory above
# bin/), built there by
#   cargo build --release --locked --bin teamd -q
# under an exclusive flock on target/teamd-build.lock, cargo's output in target/teamd-build.log.
# It is current when no source is newer than it: no file or directory under crates/, nor
# Cargo.toml, Cargo.lock, rust-toolchain.toml or bin/lib/repo-moves.json. A build that succeeds
# gives the binary the time the build started, so a build cargo found nothing to do for still
# makes it current, and a source changed while it ran still reads as newer.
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
#   teamd_build [<seconds>]
#                       builds the checkout's binary under the same lock, current or not:
#                       team-merge after its fast-forward, team-bootstrap's teamd stage.
#   teamd_stale
#                       true when the checkout's binary is missing or older than a source,
#                       printing why ("target/release/teamd is not built", or "... is older than
#                       <source>", relative to the checkout); false, printing nothing, when it is
#                       current: team-doctor's teamd line.
# On failure teamd_path and teamd_build return 1 with one line on stderr, no script name before
# it, for the caller to die with or say:
#   teamd is being built (target/teamd-build.lock); try again once it ends
#   teamd is stale: <teamd_stale's reason>; a script with no wait builds it, or run cargo build --release --locked --bin teamd in <checkout>
#   cannot build teamd: <the log's last line>; the log: <path>; run cargo build --release --locked --bin teamd in <checkout>
#   TEAM_TEAMD names <path>, which is not an executable file
# shellcheck shell=bash

# The code checkout this file belongs to.
_teamd_code=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

teamd_stale() {
  local binary=$_teamd_code/target/release/teamd source teamd_sources=() newer
  if [[ ! -e $binary ]]; then
    echo "target/release/teamd is not built"
    return 0
  fi
  for source in crates Cargo.toml Cargo.lock rust-toolchain.toml bin/lib/repo-moves.json; do
    [[ ! -e $_teamd_code/$source ]] || teamd_sources+=("$_teamd_code/$source")
  done
  ((${#teamd_sources[@]})) || return 1
  newer=$(find "${teamd_sources[@]}" -newer "$binary" -print -quit 2>/dev/null) || true
  [[ -n $newer ]] || return 1
  echo "target/release/teamd is older than ${newer#"$_teamd_code"/}"
}

# Build under the lock: _teamd_locked_build <if-stale|always> [<seconds>]
_teamd_locked_build() {
  local target=$_teamd_code/target teamd_wait=() fd rc=0 last
  local log=$target/teamd-build.log started=$target/teamd-build.started
  [[ -z ${2:-} ]] || teamd_wait=(-w "$2")
  if ! { mkdir -p "$target" && exec {fd}>>"$target/teamd-build.lock"; } 2>/dev/null; then
    echo "cannot build teamd: cannot open its lock, $target/teamd-build.lock; run cargo build --release --locked --bin teamd in $_teamd_code" >&2
    return 1
  fi
  if ! flock -x "${teamd_wait[@]}" "$fd"; then
    exec {fd}>&-
    echo "teamd is being built (target/teamd-build.lock); try again once it ends" >&2
    return 1
  fi
  if [[ $1 == if-stale ]] && ! teamd_stale >/dev/null; then
    exec {fd}>&-
    return 0
  fi
  touch "$started"
  # cargo's children (an sccache server) may outlive it: none of them holds the lock.
  (cd "$_teamd_code" && cargo build --release --locked --bin teamd -q) >"$log" 2>&1 </dev/null {fd}>&- || rc=$?
  if ((rc == 0)) && [[ -x $target/release/teamd ]]; then
    touch -r "$started" "$target/release/teamd"
    exec {fd}>&-
    return 0
  fi
  exec {fd}>&-
  last=$(grep . "$log" | tail -n 1) || true
  ((rc)) || last=${last:-cargo built no target/release/teamd}
  echo "cannot build teamd: ${last:-cargo exited $rc}; the log: $log; run cargo build --release --locked --bin teamd in $_teamd_code" >&2
  return 1
}

teamd_path() {
  if [[ -n ${TEAM_TEAMD:-} ]]; then
    if [[ ! -f $TEAM_TEAMD || ! -x $TEAM_TEAMD ]]; then
      echo "TEAM_TEAMD names $TEAM_TEAMD, which is not an executable file" >&2
      return 1
    fi
    printf '%s\n' "$TEAM_TEAMD"
    return 0
  fi
  local teamd_stale_reason
  if teamd_stale_reason=$(teamd_stale); then
    if [[ -n ${1:-} ]]; then
      echo "teamd is stale: $teamd_stale_reason; a script with no wait builds it, or run cargo build --release --locked --bin teamd in $_teamd_code" >&2
      return 1
    fi
    _teamd_locked_build if-stale || return 1
  fi
  printf '%s\n' "$_teamd_code/target/release/teamd"
}

teamd_build() {
  _teamd_locked_build always "${1:-}"
}
