# A guard hook's checks report: sourced by bin/lib/team.sh, before anything else, when the hook
# set team_guard to its name, so a PreToolUse hook of bin/hooks/ decides or refuses, and says which
# of its checks ran.
#
# It provides, for the hook to call:
#   guard_check <id>    marks the start of a check: <id> joins the list of the checks that ran,
#                       once, and is the current check.
#   guard_undecided     marks the next exit 2 as "could not decide" rather than "refused": a hook
#                       calls it where it refuses because it cannot read or reach something.
#   guard_at <row>      names the refusing row inside the current check (rules:force-push);
#                       without it, a refusal is at the current check.
#   guard_failed <status>
#                       ends the hook as a command that failed with <status> under set -e ends
#                       it, a status of 0 or 2 included, which an exit of the hook's own would read
#                       as a pass or a refusal: a hook calls it with the status of a command it ran
#                       and cannot go on from (grep's 2 for an error, say).
#   guard_outcome <status>
#                       prints what an exit with <status> ends the hook as, the checks line's words
#                       after the guard's name, "<guard> refused at <at>" or "<guard> could not
#                       decide at <at>", and nothing for 0 or before any check: for a hook that
#                       records its refusal before it exits (bin/lib/content-scan.sh's denied
#                       event).
# and the one EXIT trap, which does the rest, so no hook prints the line itself:
#   - exit 0 is a pass, and prints nothing;
#   - exit 2 is a refusal: after the hook's own message, one last line on stderr,
#     "<guard> checks: <id>, <id>, ...; refused at <at>." or "...; could not decide at <at>.",
#     <at> being the current check, or <check>:<row> when guard_at named a row;
#   - any other exit, this library's own refusals, a failed command under set -e and guard_failed
#     included, prints "Blocked by <guard>: it failed with exit <n> before it could decide, ...",
#     then the
#     line, could not decide at the check current when it failed, and ends as an exit 2, so the
#     call is blocked even where its settings entry does not block on a failure.
# A hook that never calls guard_check prints no line and writes no report: only the failure's
# message, as before it had checks.
# bin/lib/team.sh's usage_error, in a hook that has started its checks, marks the refusal could not
# decide at arguments.
#
# The report: when TEAM_GUARD_REPORT names a file, every run of a hook with checks, a pass
# included, appends one JSON line to it, {"guard": <name>, "verdict": "pass" | "refused" |
# "undecided", "checks": [<id>...], "at": <at> | null}. There is no skipped check: a check a guard
# cannot run is a refusal, never a pass. Every id is held to ^[a-z0-9-]+(:[a-z0-9-]+)?$, and a row
# to ^[a-z0-9-]+$, and any other is written as invalid, so the line is built in Bash alone and
# holds when jq is the tool that failed. It is one printf of one line, appended, so hooks running
# at once append whole lines; a report that cannot be written changes nothing, the decision stands.
# No session's settings set TEAM_GUARD_REPORT: a pass stays silent, and only the tests read it.
#
# Read by Bash 3.2 too, since it runs before platform.sh's version check: no array, no mapfile.
# shellcheck shell=bash
# shellcheck disable=SC2154 # team_guard is the hook's, set before it sources bin/lib/team.sh

_guard_checks='' _guard_current='' _guard_row='' _guard_undecided='' _guard_failed=''
# The id pattern, its letters spelled out, since a range's meaning follows the locale.
_guard_word='[abcdefghijklmnopqrstuvwxyz0123456789-]+'
_guard_id_re="^$_guard_word(:$_guard_word)?\$" _guard_row_re="^$_guard_word\$"

guard_check() {
  local _gc_id=invalid
  if [[ ${1:-} =~ $_guard_id_re ]]; then _gc_id=$1; fi
  case ", $_guard_checks, " in
    *", $_gc_id, "*) ;;
    *) _guard_checks=${_guard_checks:+$_guard_checks, }$_gc_id ;;
  esac
  _guard_current=$_gc_id _guard_row=''
}

guard_undecided() {
  _guard_undecided=1
}

guard_at() {
  _guard_row=invalid
  if [[ ${1:-} =~ $_guard_row_re ]]; then _guard_row=$1; fi
}

guard_failed() {
  _guard_failed=${1:-1}
  exit 1
}

# The verdict an exit with <status> gives, in _guard_verdict (pass, refused or undecided) and
# _guard_words ("refused at <at>" or "could not decide at <at>", empty for a pass): _guard_judge
# <status>
_guard_judge() {
  _guard_verdict=pass _guard_words=''
  if [[ $1 == 0 && -z $_guard_failed ]]; then return 0; fi
  _guard_verdict=refused _guard_words="refused at"
  if [[ -n $_guard_undecided || -n $_guard_failed || $1 != 2 ]]; then
    _guard_verdict=undecided _guard_words="could not decide at"
  fi
  _guard_words="$_guard_words $_guard_current${_guard_row:+:$_guard_row}"
}

guard_outcome() {
  if [[ -z $_guard_checks ]]; then return 0; fi
  _guard_judge "${1:-0}"
  if [[ -n $_guard_words ]]; then echo "$team_guard $_guard_words"; fi
}

# The EXIT trap's work, given the exit status: guard_exit <status>
guard_exit() {
  local _ge_status=$1 _ge_failed=$_guard_failed _ge_at _ge_name=invalid
  if [[ -z $_ge_failed && $_ge_status != 0 && $_ge_status != 2 ]]; then _ge_failed=$_ge_status; fi
  if [[ -n $_ge_failed ]]; then
    echo "Blocked by $team_guard: it failed with exit $_ge_failed before it could decide, and a guard that cannot decide refuses; report it as BLOCKED and do not reach it another way." >&2 || true
    _guard_undecided=1
  fi
  if [[ -n $_guard_checks ]]; then
    _guard_judge "$_ge_status"
    _ge_at=null
    if [[ $_guard_verdict != pass ]]; then
      echo "$team_guard checks: $_guard_checks; $_guard_words." >&2 || true
      _ge_at="\"$_guard_current${_guard_row:+:$_guard_row}\""
    fi
    if [[ -n ${TEAM_GUARD_REPORT:-} ]]; then
      if [[ $team_guard =~ $_guard_id_re ]]; then _ge_name=$team_guard; fi
      { printf '{"guard": "%s", "verdict": "%s", "checks": ["%s"], "at": %s}\n' "$_ge_name" "$_guard_verdict" \
        "${_guard_checks//, /\", \"}" "$_ge_at" >>"$TEAM_GUARD_REPORT"; } 2>/dev/null || true
    fi
  fi
  if [[ -n $_ge_failed ]]; then exit 2; fi
}

trap 'guard_exit $?' EXIT
