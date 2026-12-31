# Temporary files and directories that go when the script that made them exits, however it ends:
# normally, on an error under set -e, by exit or die, or on a signal (TERM and HUP end a script
# through its EXIT trap, and so does INT once the command it waits on has ended by it). Sourced
# by bin/lib/team.sh, so every script that sources the library has it; a script with no library
# (bin/lib/confine-session) sources it alone:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/temp-files.sh"
#
# It provides:
#   team_mktemp [<mktemp argument>...]
#                       mktemp itself, used as it is (path=$(team_mktemp -d), a template beside an
#                       atomic write's target), whose path is removed when the script exits; it
#                       fails as mktemp does, or when the path cannot be listed, leaving nothing.
#   team_tmp_add <path>...
#                       has each path removed when the script exits too: a name built on one
#                       team_mktemp made (<path>.error), or a file a command is about to write.
#   team_tmp_keep <path>...
#                       drops each path from the list, so neither the exit nor team_tmp_clean
#                       removes it: a path a script hands to the process it execs, which takes it
#                       on (team-merge's copy of the code checkout's bin/).
#   team_tmp_rm <path>...
#                       removes each path now, recursively: the end of a file a function made for
#                       one call, in a script that runs on.
#   team_tmp_clean
#                       removes every listed path and the list now, in the script's main shell:
#                       a script about to end by exec, which runs no EXIT trap, calls it first.
#   team_exit_trap <action> | team_exit_trap -
#                       sets the shell's own exit action, as trap <action> EXIT would, or clears
#                       it; the library's one EXIT trap runs it, then removes the paths. Every
#                       script that sources the library sets its exit action so, never with a
#                       trap of its own on EXIT, which would take the place of the removal.
#   team_exit_action
#                       prints the shell's exit action, nothing when it has none: a library
#                       function that sets one of its own while it runs (take_reading) runs its
#                       caller's in it, and gives it back.
#   session_tmp_dir <task>
#                       prints the path of the task's session tmp, the confined sessions' TMPDIR:
#                       /tmp/agent-team-<uid>-<task>, with this user's id, since two set-ups on one
#                       machine run the same tasks (TEAM_SYSTEM_ROOT stands for / in it, the
#                       tests' seam). bin/hooks/ledger-relay, which runs before any library
#                       loads, builds the same path itself.
#   session_cache_dir <home> <task>
#                       prints the path of the folder on disk that holds the tool caches of the
#                       task's sessions: <home>/.cache/agent-team/sessions/<task>. A confined
#                       planner's or reviewer's shell writes a folder in it for each launch stem
#                       (<role>.<project>); tools, below, is what the settings' env of every
#                       session but a confined builder's and a lead's names.
#   session_tool_env <home> <name> [fresh]
#                       makes the folder tools, mode 700, in session_cache_dir's folder <name>, a
#                       task or, for a session of no task, its role, and prints the settings' env
#                       that keeps Node's compile cache, Playwright's transform cache and the
#                       puppeteer package's browser profiles there, on disk, not in /tmp. fresh
#                       empties tools first: a role's folder has no task whose close removes it,
#                       so its launcher passes it once it holds that no session of the role runs,
#                       and the folder holds one session's caches. It fails when the folder cannot
#                       be emptied or made.
# The paths are the script's, its main shell's: each is a line of the run's list, a file in TMPDIR
# made at the first path (team-temp.<pid>.<random>), which a subshell appends to as the main shell
# does, so a $(...) or a background job may make one, and the main shell's EXIT trap removes them
# all, then the list. A path that is gone already (an atomic write's file, moved into place) is
# left alone.
# The EXIT trap runs the action as a trap of its own would run it: $? its exit status, under the
# script's errexit, and an exit in it (die's included) ends the shell with that status; the
# paths are removed after the action, or, when the action exits or a command in it fails under
# errexit, before the shell ends, so an action may read a file team_mktemp made. An EXIT trap the
# script set before it sourced this file (hooks/denial-log's, bin/lib/guard.sh's guard_exit) is
# taken as its exit action. A subshell that calls team_exit_trap has an EXIT trap of its own, which
# runs that action alone and removes nothing.
# A script that ends by exec runs no EXIT trap, so it calls team_tmp_clean before the exec.
# shellcheck shell=bash

# The run's list of paths and the exit action, with the shell (its BASHPID) the action is for.
_team_tmp_list=${TMPDIR:-/tmp}/team-temp.$$.$RANDOM$RANDOM$RANDOM
_team_exit_action='' _team_exit_shell=$BASHPID

team_mktemp() {
  local _tm_path
  _tm_path=$(mktemp "$@") || return
  if ! printf '%s\n' "$_tm_path" >>"$_team_tmp_list"; then
    rm -rf -- "$_tm_path"
    return 1
  fi
  printf '%s\n' "$_tm_path"
}

team_tmp_add() {
  (($# == 0)) || printf '%s\n' "$@" >>"$_team_tmp_list"
}

team_tmp_keep() {
  local _tk_left
  (($# > 0)) && [[ -f $_team_tmp_list ]] || return 0
  _tk_left=$(grep -vxF -f <(printf '%s\n' "$@") "$_team_tmp_list") || true
  printf '%s' "${_tk_left:+$_tk_left$'\n'}" >"$_team_tmp_list"
}

team_tmp_rm() {
  local _tr_path _tr_there=()
  for _tr_path; do [[ -z $_tr_path || ! (-e $_tr_path || -L $_tr_path) ]] || _tr_there+=("$_tr_path"); done
  ((${#_tr_there[@]} == 0)) || rm -rf -- "${_tr_there[@]}"
}

team_exit_trap() {
  if [[ $1 == - ]]; then _team_exit_action=''; else _team_exit_action=$1; fi
  if [[ $_team_exit_shell != "$BASHPID" ]]; then
    _team_exit_shell=$BASHPID
    trap _team_exit EXIT
  fi
}

team_exit_action() {
  printf '%s' "$_team_exit_action"
}

# Take the EXIT trap a script set before it sourced this file as its action (trap -p prints it as
# trap would read it back: trap -- '<action>' EXIT), then set the one EXIT trap.
_team_tmp_adopt() {
  _team_exit_action=$2
}
_team_tmp_set=$(trap -p EXIT)
[[ -z $_team_tmp_set ]] || eval "_team_tmp_adopt ${_team_tmp_set#trap }"
unset _team_tmp_set
trap _team_exit EXIT

# The run's paths and its list removed, in the main shell; never fails, and names on stderr each
# path still there after the removal (one it cannot remove: a read-only tree, say).
team_tmp_clean() {
  local _tl_paths=() _tl_path _tl_there=()
  [[ $BASHPID == "$$" && -f $_team_tmp_list ]] || return 0
  mapfile -t _tl_paths <"$_team_tmp_list" 2>/dev/null || true
  for _tl_path in "${_tl_paths[@]}"; do
    [[ -z $_tl_path || ! (-e $_tl_path || -L $_tl_path) ]] || _tl_there+=("$_tl_path")
  done
  _tl_there+=("$_team_tmp_list")
  rm -rf -- "${_tl_there[@]}" 2>/dev/null || true
  for _tl_path in "${_tl_there[@]}"; do
    [[ ! (-e $_tl_path || -L $_tl_path) ]] || echo "${0##*/}: could not remove $_tl_path" >&2 || true
  done
}

_team_tmp_status() {
  return "$1"
}

# The one EXIT trap: the action, then the paths. While the action runs, exit is a function that
# removes them first, and a command failing under errexit removes them through the ERR trap
# (with errtrace, inside the functions the action calls too), since the shell ends there.
_team_exit() {
  local _te_status=$?
  if [[ $_team_exit_shell == "$BASHPID" && -n $_team_exit_action ]]; then
    # shellcheck disable=SC2317,SC2329 # called by the action
    exit() {
      local _te_code=${1-$?}
      team_tmp_clean
      builtin exit "$_te_code"
    }
    set -E
    trap '[[ $- != *e* ]] || team_tmp_clean' ERR
    if ((_te_status)); then
      _team_tmp_status "$_te_status" || eval "$_team_exit_action"
    else
      :
      eval "$_team_exit_action"
    fi
  fi
  team_tmp_clean
}

session_tmp_dir() {
  echo "${TEAM_SYSTEM_ROOT:-}/tmp/agent-team-$EUID-$1"
}

session_cache_dir() {
  echo "$1/.cache/agent-team/sessions/$2"
}

session_tool_env() {
  local tools
  tools=$(session_cache_dir "$1" "$2")/tools
  [[ ${3:-} != fresh ]] || rm -rf -- "$tools" || return
  (umask 077 && mkdir -p "$tools") || return
  jq -cn --arg tools "$tools" '{NODE_COMPILE_CACHE: "\($tools)/node-compile-cache",
    PWTEST_CACHE_DIR: "\($tools)/playwright-transform", PUPPETEER_TMP_DIR: $tools}'
}
