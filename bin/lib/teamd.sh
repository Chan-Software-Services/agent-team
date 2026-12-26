# The binaries bash runs, built from the code checkout when missing or stale: teamd (crates/teamd),
# team (crates/team-cli) and door-discord (crates/door-discord). Sourced by bin/lib/team.sh, so
# every script that sources the library has it, by bin/team, and alone by
# tests/helpers/common.bash, which resolves the one teamd, team and door-discord every test runs:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/teamd.sh"
#
# The binaries are the code checkout's target/release/teamd, target/release/team and
# target/release/door-discord (the checkout is TEAM_CODE, below), built together, so one build
# serves all three, by
#   cargo build --release --locked --bin teamd --bin team --bin door-discord -q
#
# under an exclusive flock on target/teamd-build.lock, cargo's output in target/teamd-build.log.
# A bats run in a linked worktree builds them with Cargo.toml's profile bats instead, unoptimised
# (_teamd_profile, which tests/helpers/common.bash alone sets): into target/bats, then each put in
# target/release by a rename, where every other caller there finds it current and runs it. So
# measure a program's speed only after teamd_build, which puts the optimised ones back.
# A binary is current when no source is newer than it: no file or directory under crates/, nor
# Cargo.toml, Cargo.lock, rust-toolchain.toml or bin/lib/repo-moves.json. A build that succeeds
# gives each binary the time the build started, so a build cargo found nothing to do for still
# makes them current, and a source changed while it ran still reads as newer.
# A follow of the checkout (follow_code, bin/lib/code-follow.sh) builds the binaries of the commit
# to come beside the checkout's own, in target/next, a copy of that commit's tree with its own
# target/, and puts them in place as it moves the checkout, under the same lock.
# A binary's code directory, whose bin/ it runs and reads, is compiled into it: the checkout it
# was built in, but the checkout itself for one built in target/next (TEAM_BUILD_CODE_DIR, which
# the build here sets or unsets, whatever the caller's environment holds).
# A build runs cargo with no TMPDIR, unless RUSTC_WRAPPER is set empty (teamd_unset_cargo_tmpdir).
# It sets TEAM_CODE, the code checkout: the directory above this file's bin/, or, when that
# directory is a copy of a checkout's bin/ that a team-merge runs from (code_snapshot in
# bin/lib/code-follow.sh), the checkout its snapshot-of file names; and TEAM_SNAPSHOT, that copy's
# directory, else empty. team-merge, and each script it runs from that copy, reads the code checkout
# as TEAM_CODE.
# It provides:
#   teamd_path [<seconds>]
#                       prints the path of the teamd to run. With TEAM_TEAMD set (the tests' and
#                       CI's prebuilt binary), that path, which must be an executable file, and
#                       nothing else is checked. Otherwise the checkout's binary, built first when
#                       it is missing or stale; the freshness test runs again once the build lock
#                       is held, so two scripts at once build it once, waiting for the lock for
#                       as long as the build holds it. With <seconds> (as ledger_append's wait),
#                       a missing or stale binary is never built, so a caller that bounds its
#                       wait (a hook) never runs a build: while another process holds the lock (a
#                       build, or a follow moving the checkout) it waits at most <seconds> for it,
#                       and the binary is refused if it is still missing or stale.
#   team_cli_path [<seconds>]
#                       the same for team, bin/team's binary, with TEAM_CLI in place of TEAM_TEAMD.
#   door_discord_path [<seconds>]
#                       the same for door-discord, with TEAM_DOOR_DISCORD in place of TEAM_TEAMD.
#   teamd_build [<seconds>]
#                       builds the checkout's binaries under the same lock, current or not, the
#                       optimised ones unless _teamd_profile is set:
#                       follow_code after its move, team-bootstrap's teamd stage, and
#                       teamd_prebuild in the copy it builds. follow_code runs it, teamd_current
#                       and teamd_path in a new Bash that sources this file as the move left it,
#                       so they stay callable with this file sourced alone.
#   teamd_unset_cargo_tmpdir
#                       unsets TMPDIR, for the shell that is about to run cargo, unless
#                       RUSTC_WRAPPER is set empty: a build here, and tests/run's Rust check. An
#                       sccache server keeps the environment of the compile that started it and
#                       makes every later compile's temporary files, from any session, under that
#                       TMPDIR, so one that is empty, unwritable or deleted later fails them all
#                       until the server stops. RUSTC_WRAPPER set empty reaches no server; a
#                       planner's or reviewer's session, whose writes are confined, sets it so.
#   teamd_current       true when the checkout's teamd, team and door-discord are each current.
#   teamd_sources_changed <from> <to>
#                       true when a source differs between the checkout's commits <from> and <to>.
#   teamd_prebuild <commit>
#                       builds <commit>'s binaries in target/next with that commit's own
#                       teamd.sh, for the checkout as their code directory, leaving the checkout
#                       and its binaries as they are; false when they do not build, saying
#                       nothing.
#   teamd_move <commit> [<prebuilt>]
#                       fast-forwards the checkout to <commit> (git merge --ff-only) under the
#                       build lock and, with <prebuilt> not empty, then puts the binaries
#                       teamd_prebuild built in place of the checkout's, unless the checkout has
#                       local changes to a source, which they were not built from. They are dated
#                       before that look, so a source edited after it is newer than they are.
#                       Returns git's status.
#   teamd_stale
#                       true when the checkout's teamd is missing or older than a source,
#                       printing why ("target/release/teamd is not built", or "... is older than
#                       <source>", relative to the checkout); false, printing nothing, when it is
#                       current: team-doctor's teamd line.
# On failure teamd_path, team_cli_path and teamd_build return 1 with one line on stderr, no script
# name before it, for the caller to die with or say, <binary> being teamd, team or door-discord
# (teamd_build's is teamd):
#   <binary> is being built (target/teamd-build.lock); try again once it ends
#   <binary> is stale: <the reason, as teamd_stale's>; a script with no wait builds it, or run cargo
#     build --release --locked --bin <binary> in <checkout>
#   cannot build <binary>: <the log's last line>; the log: <path>; run cargo build --release
#     --locked --bin <binary> in <checkout> (--profile <name> for --release with _teamd_profile set)
#   TEAM_TEAMD names <path>, which is not an executable file
#   TEAM_CLI names <path>, which is not an executable file
#   TEAM_DOOR_DISCORD names <path>, which is not an executable file
# shellcheck shell=bash

# The code checkout this file belongs to, and the copy of its bin/ this file is in, if it is in one.
TEAM_CODE=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
TEAM_SNAPSHOT=''
if [[ -f $TEAM_CODE/snapshot-of ]]; then
  # shellcheck disable=SC2034 # read by team-merge
  TEAM_SNAPSHOT=$TEAM_CODE
  IFS= read -r TEAM_CODE <"$TEAM_SNAPSHOT/snapshot-of" || true
fi
# The checkout the binaries built here take for their code directory, when it is not the one they
# are built in: teamd_prebuild names it in the copy it builds.
_teamd_serves=''
# The cargo profile to build with in place of release, its directory under target/ of the same name:
# the test helpers name bats in a linked worktree.
_teamd_profile=''
# What the binaries are built from, relative to it.
_teamd_sources=(crates Cargo.toml Cargo.lock rust-toolchain.toml bin/lib/repo-moves.json)

# Why the checkout's <binary> is missing or stale, true when it is: _teamd_binary_stale <binary>
_teamd_binary_stale() {
  local binary=$TEAM_CODE/target/release/$1 source teamd_sources=() newer
  if [[ ! -e $binary ]]; then
    echo "target/release/$1 is not built"
    return 0
  fi
  for source in "${_teamd_sources[@]}"; do
    [[ ! -e $TEAM_CODE/$source ]] || teamd_sources+=("$TEAM_CODE/$source")
  done
  ((${#teamd_sources[@]})) || return 1
  newer=$(find "${teamd_sources[@]}" -newer "$binary" -print -quit 2>/dev/null) || true
  [[ -n $newer ]] || return 1
  echo "target/release/$1 is older than ${newer#"$TEAM_CODE"/}"
}

teamd_stale() {
  _teamd_binary_stale teamd
}

teamd_current() {
  local binary
  for binary in teamd team door-discord; do
    ! _teamd_binary_stale "$binary" >/dev/null || return 1
  done
}

teamd_sources_changed() {
  ! git -C "$TEAM_CODE" diff --quiet "$1" "$2" -- "${_teamd_sources[@]}"
}

# Wait at most <seconds> while another process holds the build lock; nothing when none ever did.
# With teamd_wait_ends set, no wait runs past that $SECONDS, so a run that asks more than once
# waits a bounded time in all: _teamd_await_lock <seconds>
_teamd_await_lock() {
  local lock=$TEAM_CODE/target/teamd-build.lock fd wait=$1
  if [[ -n ${teamd_wait_ends:-} ]] && ((teamd_wait_ends - SECONDS < wait)); then
    wait=$((teamd_wait_ends - SECONDS))
  fi
  ((wait > 0)) && [[ -e $lock ]] && { exec {fd}<"$lock"; } 2>/dev/null || return 0
  flock -s -w "$wait" "$fd" || true
  exec {fd}>&-
}

# Put <file>, a built binary, in target/release by one rename, so it is never missing and no file
# there is written into (cargo's own copy may be the same file under a second name), dated as
# <stamp> is: _teamd_put <file> <stamp>
_teamd_put() {
  local release=$TEAM_CODE/target/release name=${1##*/}
  mkdir -p "$release" && cp -T "$1" "$release/.$name.next" && touch -r "$2" "$release/.$name.next" &&
    mv -fT "$release/.$name.next" "$release/$name"
}

teamd_unset_cargo_tmpdir() {
  [[ -z ${RUSTC_WRAPPER-unset} ]] || unset TMPDIR
}

# Build all three under the lock, for <binary>: _teamd_locked_build <binary> <if-stale|always>
# [<seconds>]
_teamd_locked_build() {
  local target=$TEAM_CODE/target teamd_wait=() fd rc=0 last='' built teamd_dir=release teamd_args=(--release)
  local log=$target/teamd-build.log started=$target/teamd-build.started
  [[ -z $_teamd_profile ]] || teamd_dir=$_teamd_profile teamd_args=(--profile "$_teamd_profile")
  local fix="run cargo build ${teamd_args[*]} --locked --bin $1 in $TEAM_CODE"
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
  # The crates compile their code directory in (team_api::paths::code_dir).
  local teamd_build_env=(env -u TEAM_BUILD_CODE_DIR)
  [[ -z $_teamd_serves ]] || teamd_build_env=(env "TEAM_BUILD_CODE_DIR=$_teamd_serves")
  # cargo's children (an sccache server) may outlive it: none of them holds the lock.
  (cd "$TEAM_CODE" && teamd_unset_cargo_tmpdir && "${teamd_build_env[@]}" cargo build "${teamd_args[@]}" --locked --bin teamd --bin team --bin door-discord -q) >"$log" 2>&1 </dev/null {fd}>&- || rc=$?
  if ((rc == 0)) && [[ -x $target/$teamd_dir/$1 ]]; then
    for built in teamd team door-discord; do
      [[ -x $target/$teamd_dir/$built ]] || continue
      if [[ $teamd_dir == release ]]; then
        touch -r "$started" "$target/release/$built"
      elif ! _teamd_put "$target/$teamd_dir/$built" "$started" 2>>"$log"; then
        last="cannot put target/$teamd_dir/$built in target/release"
        break
      fi
    done
    if [[ -z $last ]]; then
      exec {fd}>&-
      return 0
    fi
  fi
  exec {fd}>&-
  last=${last:-$(grep . "$log" | tail -n 1)} || true
  ((rc)) || last=${last:-cargo built no target/$teamd_dir/$1}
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
      _teamd_await_lock "$3"
      if teamd_stale_reason=$(_teamd_binary_stale "$1"); then
        echo "$1 is stale: $teamd_stale_reason; a script with no wait builds it, or run cargo build --release --locked --bin $1 in $TEAM_CODE" >&2
        return 1
      fi
    else
      _teamd_locked_build "$1" if-stale || return 1
    fi
  fi
  printf '%s\n' "$TEAM_CODE/target/release/$1"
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

teamd_prebuild() {
  local next=$TEAM_CODE/target/next
  # An index of the copy's own, so only the files a commit changes are written again, and cargo
  # builds only what changed.
  local next_git=(env "GIT_INDEX_FILE=$next.index" git -C "$TEAM_CODE" "--work-tree=$next")
  # A run killed in read-tree leaves the index's lock; no other prebuild runs now, since a follow
  # holds the code checkout's lock.
  mkdir -p "$next" 2>/dev/null &&
    rm -f "$next.index.lock" &&
    "${next_git[@]}" read-tree --reset -u "$1" >/dev/null 2>&1 &&
    "${next_git[@]}" checkout-index -a -q >/dev/null 2>&1 &&
    [[ -f $next/bin/lib/teamd.sh ]] &&
    "$BASH" -c 'source "$1" && _teamd_serves=$2 && teamd_build' _ "$next/bin/lib/teamd.sh" "$TEAM_CODE" >/dev/null 2>&1
}

# Put each binary teamd_prebuild built in place of the checkout's: _teamd_install <stamp>
_teamd_install() {
  local built
  for built in "$TEAM_CODE"/target/next/target/release/*; do
    [[ -f $built && -x $built ]] || continue
    _teamd_put "$built" "$1" || true
  done
}

teamd_move() {
  local fd='' rc=0 changed stamp=$TEAM_CODE/target/teamd-install.started
  if mkdir -p "$TEAM_CODE/target" 2>/dev/null && { exec {fd}>>"$TEAM_CODE/target/teamd-build.lock"; } 2>/dev/null; then
    flock -x "$fd" || true
  fi
  # Without the lock, which git's maintenance after the merge would else go on holding.
  if [[ -n $fd ]]; then
    git -C "$TEAM_CODE" merge -q --ff-only "$1" {fd}>&- || rc=$?
  else
    git -C "$TEAM_CODE" merge -q --ff-only "$1" || rc=$?
  fi
  # The binaries are dated after the merge wrote its files and before the look for local changes,
  # so a source edited after that look is newer than they are.
  if ((rc == 0)) && [[ -n ${2:-} ]] && touch "$stamp" &&
    changed=$(git -C "$TEAM_CODE" status --porcelain --untracked-files=all -- "${_teamd_sources[@]}") &&
    [[ -z $changed ]]; then
    _teamd_install "$stamp"
  fi
  [[ -z $fd ]] || exec {fd}>&-
  return "$rc"
}
