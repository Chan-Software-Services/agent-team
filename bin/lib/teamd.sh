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
# A bats run in a linked worktree that can take no stored build (below) builds them with
# Cargo.toml's profile bats instead, unoptimised (_teamd_profile, which no script sets, only
# tests/helpers/common.bash and tests/teamd-build.bats): into target/bats, then each put in
# target/release by a rename, where every other caller there finds it current and runs it. So
# measure a program's speed only after teamd_build, which puts the optimised ones back.
# A binary is current when no source is newer than it: no file or directory under crates/, nor
# Cargo.toml, Cargo.lock, rust-toolchain.toml or bin/lib/repo-moves.json. A build that succeeds
# gives each binary the time the build started, so a build cargo found nothing to do for still
# makes them current, and a source changed while it ran still reads as newer.
# A release build's programs take that time as files of their own, not cargo's: cargo reads its own
# file's time, and compiles again a program it finds older than a library it uses. A program that
# was a file of its own, and whose bytes such a build left the same, stays the file it was, by which
# a running teamd or door-discord is known. A release build that fails gives the start's time, in
# the same way, to each program newer than it; a program that cannot be copied is dated in place,
# and cargo's file with it where the two are hard-linked.
# A follow of the checkout (follow_code, bin/lib/code-follow.sh) builds the binaries of the commit
# to come beside the checkout's own, in target/next, a copy of that commit's tree with its own
# target/, and puts them in place as it moves the checkout, under the same lock.
# A binary's code directory, whose bin/ it runs and reads, is compiled into it: the checkout it
# was built in, but the checkout itself for one built in target/next (TEAM_BUILD_CODE_DIR, which
# the build here sets or unsets, whatever the caller's environment holds), and the worktree for one
# taken from the store below, which writes the worktree's path over the compiled one.
# The store, ~/.local/state/agent-team/rust-builds/, keeps this machine's newest 10 builds, each in
# a directory named by its key: teamd, team, door-discord and sums, their sha256. The key is the
# hash of what they were built from: the path and content of each file under the sources above,
# committed or not, rustc -vV, the cargo, rustc and C compiler settings in the environment that
# _teamd_build_settings lists, the content of each cargo config file cargo reads, and the profile;
# never a branch, a commit or a time. Where one of those cannot be read, or a cargo config includes
# another file, there is no key, and nothing is stored or taken.
# Only teamd_build in a primary checkout, whose .git is a directory, or in the target/next of one,
# fills the store, with optimised binaries alone, and not when a source changed while it built, so
# no worktree's build reaches another session. Only a linked worktree, whose .git is a file, takes
# from it, and only where a build would start: a copy that does not match its sums or does not hold
# the one slot for its code directory is not used, and the worktree builds. The primary checkout
# always builds its own.
# Nothing runs from the store, so a build dropped from it is one no process runs.
# A build runs cargo with no TMPDIR, unless RUSTC_WRAPPER is set empty (teamd_unset_cargo_tmpdir).
# Where RUSTC_WRAPPER names sccache, it has the team's compile server started first. It sources
# bin/lib/sccache-server.sh for that, whose header lists what it provides.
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
#                       sccache server a compile starts itself (the team's unit takes no TMPDIR)
#                       keeps that compile's environment and makes every later compile's temporary
#                       files, from any session, under its TMPDIR, so one that is empty, unwritable
#                       or deleted later fails them all until the server stops. RUSTC_WRAPPER set
#                       empty reaches no server; a planner's or reviewer's session, whose writes are
#                       confined, sets it so.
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
# Sourced by the library, whose directory TEAM_LIB names, it starts no process for it, since every
# script's start runs this.
if [[ ${TEAM_LIB:-} == /*/bin/lib && ${BASH_SOURCE[0]} == "$TEAM_LIB/teamd.sh" ]]; then
  TEAM_CODE=${TEAM_LIB%/bin/lib}
else
  TEAM_CODE=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
fi
TEAM_SNAPSHOT=''
if [[ -f $TEAM_CODE/snapshot-of ]]; then
  # shellcheck disable=SC2034 # read by team-merge
  TEAM_SNAPSHOT=$TEAM_CODE
  IFS= read -r TEAM_CODE <"$TEAM_SNAPSHOT/snapshot-of" || true
fi
# The file beside this one; where this one was copied alone, a build starts no compile server.
if [[ -f ${BASH_SOURCE[0]%/*}/sccache-server.sh ]]; then
  # shellcheck source=sccache-server.sh
  source "${BASH_SOURCE[0]%/*}/sccache-server.sh"
fi
# The checkout the binaries built here take for their code directory, when it is not the one they
# are built in: teamd_prebuild names it in the copy it builds.
_teamd_serves=''
# The cargo profile to build with in place of release, its directory under target/ of the same name:
# the test helpers name bats in a linked worktree.
_teamd_profile=''
# What the binaries are built from, relative to it.
_teamd_sources=(crates Cargo.toml Cargo.lock rust-toolchain.toml bin/lib/repo-moves.json)
# The binaries a stored build holds, how many builds the store keeps, and the seconds a fill or a
# taker waits for its lock.
_teamd_stored=(teamd team door-discord)
_teamd_store_keeps=10
_teamd_store_wait=60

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

# A release build replaces each program with cargo's own file, hard-linked, or on a Mac copied.
# Give each program that is a file of its own a second name before cargo runs, and after it put
# that file back where the program's bytes are the same: _teamd_keep, then _teamd_restore
_teamd_keep() {
  local release=$TEAM_CODE/target/release name
  for name in teamd team door-discord; do
    rm -f "$release/.$name.kept"
    [[ ! -x $release/$name || $(stat -c %h "$release/$name") != 1 ]] || ln "$release/$name" "$release/.$name.kept"
  done
}

_teamd_restore() {
  local release=$TEAM_CODE/target/release name
  for name in teamd team door-discord; do
    # mv refuses two names of one file, which a build that replaced nothing leaves.
    if [[ ! $release/.$name.kept -ef $release/$name ]] && cmp -s "$release/.$name.kept" "$release/$name"; then
      mv -fT "$release/.$name.kept" "$release/$name"
    fi
    rm -f "$release/.$name.kept"
  done
}

# After a release build that fails, give each program newer than <stamp> the stamp's time: as a
# copy, so cargo's file keeps its own, or in place where no copy can be made.
# _teamd_backdate <stamp>
_teamd_backdate() {
  local release=$TEAM_CODE/target/release name
  for name in teamd team door-discord; do
    [[ ! $release/$name -nt $1 ]] || _teamd_put "$release/$name" "$1" || touch -r "$1" "$release/$name"
  done
}

teamd_unset_cargo_tmpdir() {
  [[ -z ${RUSTC_WRAPPER-unset} ]] || unset TMPDIR
}

# The cargo, rustc and C compiler settings in the environment that the key holds, NUL-ended and
# sorted. The first branches leave out an sccache wrapper, settings of where and how cargo runs, and
# rustup's, since rustc -vV names the toolchain they pick.
_teamd_build_settings() {
  local setting
  while IFS= read -r -d '' setting; do
    case ${setting%%=*} in
      CARGO_HOME | CARGO_BUILD_JOBS | CARGO_TERM_* | CARGO_NET_* | CARGO_HTTP_*) ;;
      RUSTUP_* | RUST_BACKTRACE | RUST_LOG | RUST_TEST_*) ;;
      RUSTC_WRAPPER | CARGO_BUILD_RUSTC_WRAPPER)
        [[ ${setting#*=} == '' || ${setting##*[=/]} == sccache ]] || printf '%s\0' "$setting"
        ;;
      CARGO* | RUST* | CC | CC_* | CXX | CXX_* | AR | AR_* | HOST_* | TARGET_* | CRATE_CC_* | \
        CFLAGS* | CXXFLAGS* | CPPFLAGS | LDFLAGS | CPATH | C_INCLUDE_PATH | CPLUS_INCLUDE_PATH | LIBRARY_PATH | \
        SDKROOT | MACOSX_DEPLOYMENT_TARGET)
        printf '%s\0' "$setting"
        ;;
    esac
  done < <(env -0 | sort -z)
}

# The key of what the checkout's binaries are built from, as the header says; false, printing
# no key, when a part of it cannot be read.
_teamd_store_key() (
  local rustc key_sources=() source cargo_configs=() cargo_config config_sums='' source_sums settings key dir=$TEAM_CODE
  set -o pipefail
  export LC_ALL=C
  cd "$TEAM_CODE" || exit 1
  rustc=$(RUSTUP_AUTO_INSTALL=0 "${RUSTC:-rustc}" -vV 2>/dev/null </dev/null) && [[ -n $rustc ]] || exit 1
  for source in "${_teamd_sources[@]}"; do
    [[ ! -e $source ]] || key_sources+=("$source")
  done
  ((${#key_sources[@]})) || exit 1
  # The config files cargo reads: each directory's from the checkout up, then the user's own.
  while :; do
    cargo_configs+=("$dir/.cargo/config" "$dir/.cargo/config.toml")
    [[ -n $dir ]] || break
    dir=${dir%/*}
  done
  cargo_configs+=("${CARGO_HOME:-${HOME:-}/.cargo}"/config{,.toml})
  for cargo_config in "${cargo_configs[@]}"; do
    [[ -e $cargo_config ]] || continue
    # One that includes another file is not followed.
    grep -q '^[[:space:]"]*include' "$cargo_config" && exit 1
    config_sums+=$(sha256sum <"$cargo_config") || exit 1
  done
  source_sums=$(find "${key_sources[@]}" ! -type d -print0 | sort -z | xargs -0 sha256sum) || exit 1
  settings=$(_teamd_build_settings | sha256sum) || exit 1
  key=$(printf '%s\n' 'profile release' "${_teamd_stored[*]}" "$rustc" "$settings" "$config_sums" \
    "$source_sums" | sha256sum) || exit 1
  printf '%s\n' "${key%% *}"
)

# Keep the build in target/release in the store, under <key>, read before the build, unless a
# source changed since: _teamd_store_put <key>
_teamd_store_put() {
  local store=${HOME:?}/.local/state/agent-team/rust-builds new fd rc=0
  [[ $(_teamd_store_key) == "$1" ]] || return 1
  mkdir -p "$store" && { exec {fd}>>"$store/lock"; } 2>/dev/null || return 1
  new=$store/.new.$BASHPID
  flock -x -w "$_teamd_store_wait" "$fd" && _teamd_store_fill "$store" "$1" "$new" || rc=1
  exec {fd}>&-
  return "$rc"
}

# _teamd_store_put's work under the store's exclusive lock: _teamd_store_fill <store> <key> <new>
_teamd_store_fill() {
  local entry kept=0
  # What a fill that was killed left.
  rm -rf "$1"/.new.* && mkdir "$3" || return 1
  if ! {
    (cd "$TEAM_CODE/target/release" && cp "${_teamd_stored[@]}" "$3/") &&
      (cd "$3" && sha256sum "${_teamd_stored[@]}" >sums) && rm -rf "${1:?}/${2:?}" && mv -T "$3" "$1/$2"
  }; then
    rm -rf "$3"
    return 1
  fi
  while IFS= read -r entry; do
    ((++kept <= _teamd_store_keeps)) || rm -rf "${1:?}/${entry:?}"
  done < <(cd "$1" && ls -td -- */)
}

# Put the stored build of what this linked worktree's sources now are in its target/release, serving
# this worktree and dated as <started> is; false, changing no binary, when there is none that is
# whole. It runs under the build lock: _teamd_store_take <started>
_teamd_store_take() {
  local store=${HOME:?}/.local/state/agent-team/rust-builds release=$TEAM_CODE/target/release key fd name rc=0
  [[ -f $TEAM_CODE/.git && -e $store/lock ]] || return 1
  key=$(_teamd_store_key) && [[ -d $store/$key ]] && mkdir -p "$release" || return 1
  { exec {fd}<"$store/lock"; } 2>/dev/null || return 1
  if flock -s -w "$_teamd_store_wait" "$fd"; then
    for name in "${_teamd_stored[@]}" sums; do
      cp "$store/$key/$name" "$release/.$name.next" || { rc=1 && break; }
    done
  else
    rc=1
  fi
  exec {fd}>&-
  # Every one is checked and ready before the first is put in place.
  if ((rc == 0)) && _teamd_ready "$release" "$1"; then
    for name in "${_teamd_stored[@]}"; do
      mv -f "$release/.$name.next" "$release/$name" || { rc=1 && break; }
    done
  else
    rc=1
  fi
  for name in "${_teamd_stored[@]}" sums; do rm -f "$release/.$name.next"; done
  ((rc)) || echo "taken from $store/$key"
  return "$rc"
}

# Check each .<binary>.next in <release> against the .sums.next beside it, make it serve this
# worktree and date it as <started> is: _teamd_ready <release> <started>
_teamd_ready() {
  local name sum next
  for name in "${_teamd_stored[@]}"; do
    next=$1/.$name.next
    sum=$(sha256sum <"$next") && grep -qxF "${sum%% *}  $name" "$1/.sums.next" || return 1
    _teamd_repoint "$next" "$TEAM_CODE" && touch -r "$2" "$next" || return 1
  done
}

# Write <directory> in the slot that holds <file>'s code directory (CODE_DIR_SLOT,
# crates/team-api/src/paths.rs): the mark, the path in 4096 bytes padded with NUL, and the mark
# again. False when <file> does not hold the mark exactly twice, 4096 bytes apart:
# _teamd_repoint <file> <directory>
_teamd_repoint() {
  local LC_ALL=C mark='agent-team code directory slot: ' bytes=4096 slot_marks at
  ((${#2} < bytes)) || return 1
  mapfile -t slot_marks < <(grep -aboF "$mark" "$1")
  ((${#slot_marks[@]} == 2)) || return 1
  at=$((${slot_marks[0]%%:*} + ${#mark}))
  ((${slot_marks[1]%%:*} == at + bytes)) || return 1
  { printf '%s' "$2" && head -c "$((bytes - ${#2}))" /dev/zero; } |
    dd of="$1" bs="$bytes" iflag=fullblock oflag=seek_bytes seek="$at" conv=notrunc status=none || return 1
  # The write ends the signature a Mac's linker gave the file, without which it does not run.
  [[ $OSTYPE != darwin* ]] || codesign --force --sign - "$1"
}

# Build all three under the lock, for <binary>: _teamd_locked_build <binary> <if-stale|always>
# [<seconds>]
_teamd_locked_build() {
  local target=$TEAM_CODE/target teamd_wait=() fd rc=0 last='' built key='' teamd_dir=release teamd_args=(--release)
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
  if [[ $2 == if-stale ]] && _teamd_store_take "$started" >"$log" 2>&1; then
    exec {fd}>&-
    return 0
  fi
  if [[ $2 == always && -z $_teamd_profile && -d ${_teamd_serves:-$TEAM_CODE}/.git ]]; then
    key=$(_teamd_store_key 2>/dev/null) || key=''
  fi
  # The crates compile their code directory in (team_api::paths::code_dir).
  local teamd_build_env=(env -u TEAM_BUILD_CODE_DIR)
  [[ -z $_teamd_serves ]] || teamd_build_env=(env "TEAM_BUILD_CODE_DIR=$_teamd_serves")
  ! declare -F team_sccache_ensure >/dev/null || team_sccache_ensure
  [[ $teamd_dir != release ]] || _teamd_keep 2>/dev/null || true
  # cargo's children (an sccache server) may outlive it: none of them holds the lock.
  (cd "$TEAM_CODE" && teamd_unset_cargo_tmpdir && "${teamd_build_env[@]}" cargo build "${teamd_args[@]}" --locked --bin teamd --bin team --bin door-discord -q) >"$log" 2>&1 </dev/null {fd}>&- || rc=$?
  [[ $teamd_dir != release ]] || _teamd_restore >>"$log" 2>&1 || true
  if ((rc == 0)) && [[ -x $target/$teamd_dir/$1 ]]; then
    for built in teamd team door-discord; do
      [[ -x $target/$teamd_dir/$built ]] || continue
      # A program with a second name shares its file with cargo's, so it is put there as a copy.
      if [[ $teamd_dir == release && $(stat -c %h "$target/release/$built") == 1 ]]; then
        touch -r "$started" "$target/release/$built"
      elif ! _teamd_put "$target/$teamd_dir/$built" "$started" 2>>"$log"; then
        last="cannot put target/$teamd_dir/$built in target/release"
        break
      fi
    done
    if [[ -z $last ]]; then
      [[ -z $key ]] || _teamd_store_put "$key" >>"$log" 2>&1 || true
      exec {fd}>&-
      return 0
    fi
  fi
  last=${last:-$(grep . "$log" | tail -n 1)} || true
  [[ $teamd_dir != release ]] || _teamd_backdate "$started" >>"$log" 2>&1 || true
  exec {fd}>&-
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
