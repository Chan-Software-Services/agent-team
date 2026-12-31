# The follow of the code checkout (TEAM_CODE, bin/lib/teamd.sh): a move of it to origin's
# commit, then its guards' Python modules compiled, its binaries built and teamd service ensure
# run, so the running team keeps working.
# Sourced after bin/lib/team.sh by every script that moves the code checkout, team-merge,
# team-open and team-resume:
#
#   source "$TEAM_LIB/code-follow.sh"
#
# Each holds CODE_FOLLOW_LOCK (~/.local/state/agent-team/merge/code-follow.lock) exclusive while it
# follows, and team-merge holds it shared while it copies the checkout's bin/ to run from
# (code_snapshot) and while it reads, merges and logs, but not while its checks or its landing run,
# so no follow moves the code it copies or, unless its wait to take the hold back after those ran
# out, restarts teamd as it reads or logs. CODE_FOLLOW_WAIT is the seconds a wait for it lasts
# (test seam: TEAM_MERGE_CODE_WAIT).
# It provides:
#   code_snapshot       copies the code checkout's bin/ into the bin/ of a new team_mktemp -d
#                       directory, with a snapshot-of file there naming the checkout, and prints
#                       the directory: a script run from that bin/ runs its sibling scripts and
#                       libraries from the copy, and TEAM_CODE names the checkout still, so a
#                       path through TEAM_CODE (the binaries in target/, roles/, a script under
#                       TEAM_CODE/bin) reads the checkout as it now is. When it fails it
#                       says why on stderr and returns 1, the directory gone.
#   follow_code <when> <move> [<args>...]
#                       runs <move>, a function that moves the code checkout by fast_forward
#                       (follow_base, team-resume's level), and returns 1 when it fails. While it
#                       runs, a move to a commit that changes a build source builds that commit's
#                       binaries first (teamd_prebuild, bin/lib/teamd.sh), then moves the checkout
#                       and, when they built and the checkout has no local change to a source,
#                       puts them in place with it (teamd_move), so no command hooked meanwhile
#                       meets a binary older than its sources. When the checkout moved, whatever
#                       changed, it then compiles each bin/lib/*.py there into bin/lib/__pycache__,
#                       which git ignores, so a guard's call compiles none of the modules it
#                       imports. Each compiled file holds its source's hash, which Python compares
#                       at each import, so a source that differs is compiled at the call and
#                       decides; and each is written again whatever is there. A compile that fails
#                       says "the guards' modules did not compile: <last line>; they compile at
#                       each call". Then, with <when> always,
#                       or with moved when the checkout moved and a build source changed, it
#                       builds what is not current with the followed checkout's own
#                       bin/lib/teamd.sh, teamd_build run in a new Bash that sources the file as
#                       it now is, so a binary the move adds to the build is built, saying "teamd
#                       built at <short sha>", or teamd_build's own line ("cannot build teamd:
#                       <reason>; ...") followed by "; the next append builds it". Once built, on
#                       Linux and macOS, it runs teamd service ensure, so the services
#                       agent-team-teamd and agent-team-door-discord (systemd user units, or
#                       LaunchAgents on macOS) run the new teamd and door-discord, each installed
#                       when missing and teamd serving its socket by then, saying ensure's two
#                       lines, teamd's then door-discord's ("teamd restarted: its process did not
#                       run the unit's binary as it is now" and the like), and when it fails the
#                       lines it said, then "teamd service ensure failed: <reason>; once that is
#                       fixed, run teamd service ensure"; a fenced machine runs none, saying "teamd
#                       service ensure skipped: this machine is <fence>". After an ensure that
#                       worked, while tasks/current.md or assistant/current.md holds an ask or owe
#                       line, it runs team-current reconcile --migrate-requests, which moves them
#                       into requests teamd keeps, so it runs once, saying "the current lists' asks
#                       and owes moved into requests", or "the current lists' asks and owes did not
#                       all move into requests: <reason>; run team-current reconcile
#                       --migrate-requests". Then, while the team home holds a waiting.json, it runs
#                       team inbox --adopt, which numbers teamd's inbox from it, those requests
#                       included, and deletes it, so it runs once, saying "the inbox adopted
#                       waiting.json's numbers", or "the inbox did not adopt waiting.json's numbers:
#                       <reason>; run team inbox --adopt". A list that did not all move keeps the
#                       waiting.json beside it, its numbers with it, its line ending ", then team
#                       inbox --adopt". Then, while the team home's tasks/queued/ holds a .md file,
#                       it runs team queue import, which logs each queue file as a proposal and
#                       removes it, so it runs once, saying "the queue files moved into
#                       proposals", or "the queue files did not all move into proposals: <the
#                       last line it said>; run team queue import". teamd refuses all three on a
#                       machine that does not hold the lease or cannot read who does. Then, while
#                       the old heartbeat is still
#                       installed (the agent-team-heartbeat timer unit on Linux, the
#                       agent-team.heartbeat LaunchAgent's plist on macOS), it moves the heartbeat
#                       into teamd once with team-timers enable, which writes heartbeat-enabled and
#                       removes the old timer or job, saying "the heartbeat moved into teamd", or
#                       "the heartbeat did not move into teamd: <reason>; run team-timers enable".
#                       Every line goes to stderr behind the calling script's name, and nothing
#                       after the move fails the caller.
#   code_follow_lock <seconds>
#                       takes CODE_FOLLOW_LOCK exclusive, waiting at most <seconds> (0: not at
#                       all). Returns 1 when another process holds it past that, and 2 when it
#                       cannot be opened, bash or mkdir saying why; either way it holds nothing.
#   code_follow_unlock  lets it go, by its descriptor, so a process the follow left behind with it
#                       (git's maintenance after the fetch) holds nothing.
#   code_follow_due <base>
#                       leaves a follow of <base> to the next team-merge to end, in
#                       CODE_FOLLOW_DUE; false when that cannot be written.
# shellcheck shell=bash

CODE_FOLLOW_CHECKOUT=$(cd "$TEAM_CODE" && pwd -P)
CODE_FOLLOW_LOCK=$HOME/.local/state/agent-team/merge/code-follow.lock
CODE_FOLLOW_DUE=${CODE_FOLLOW_LOCK%/*}/code-follow-due
# shellcheck disable=SC2034 # the caller's to read
CODE_FOLLOW_WAIT=${TEAM_MERGE_CODE_WAIT:-300}

code_snapshot() {
  local dir error
  dir=$(team_mktemp -d) || return 1
  if ! error=$(cp -R -p -- "$TEAM_CODE/bin" "$dir/bin" 2>&1 && printf '%s\n' "$TEAM_CODE" >"$dir/snapshot-of" 2>&1); then
    team_tmp_rm "$dir"
    echo "${error:-cannot write $dir}" | tail -n 1 >&2
    return 1
  fi
  printf '%s\n' "$dir"
}

code_follow_lock() {
  local how=(-n)
  (($1 == 0)) || how=(-w "$1")
  mkdir -p "${CODE_FOLLOW_LOCK%/*}" || return 2
  exec {code_follow_fd}>>"$CODE_FOLLOW_LOCK" || return 2
  flock -x "${how[@]}" "$code_follow_fd" && return 0
  exec {code_follow_fd}>&-
  return 1
}

code_follow_unlock() {
  flock -u "$code_follow_fd" || true
  exec {code_follow_fd}>&-
}

code_follow_due() {
  mkdir -p "${CODE_FOLLOW_DUE%/*}" && printf '%s\n' "$1" >"$CODE_FOLLOW_DUE.$$" &&
    mv -f "$CODE_FOLLOW_DUE.$$" "$CODE_FOLLOW_DUE"
}

# A function of the code checkout's bin/lib/teamd.sh, run in a new Bash that sources it: this run
# read the file before the move, so its own functions build and name what the old code did:
# _followed_teamd <function> [<args>]
_followed_teamd() {
  "$BASH" -c 'source "$1" && shift && "$@"' _ "$CODE_FOLLOW_CHECKOUT/bin/lib/teamd.sh" "$@"
}

# fast_forward's move of the code checkout to <commit>: _code_move <checkout> <commit>
_code_move() {
  local prebuilt=''
  if teamd_sources_changed HEAD "$2" && teamd_prebuild "$2"; then prebuilt=1; fi
  teamd_move "$2" "$prebuilt"
}

# teamd service ensure, then the current lists' once-only move of their asks and owes into
# requests, the inbox's once-only adopt of a left waiting.json, which can number an ask only once it
# is a request, the queue files' once-only import into proposals, and the heartbeat's once-only
# move from the systemd timer or the launchd job into teamd, its files in <dir>: _ensure_teamd <dir>
_ensure_teamd() {
  local dir=$1 say=${0##*/} fenced said old teamd failed='' lists_left='' then=''
  case $(uname -s) in
    Linux) old=$HOME/.config/systemd/user/agent-team-heartbeat.timer ;;
    Darwin) old=$HOME/Library/LaunchAgents/agent-team.heartbeat.plist ;;
    *) return 0 ;;
  esac
  if fenced=$(fence_reason); then
    echo "$say: teamd service ensure skipped: this machine is $fenced" >&2
    return 0
  fi
  : >"$dir/ensure"
  { teamd=$(_followed_teamd teamd_path) && TEAM_HOME=$TEAM_HOME "$teamd" service ensure >"$dir/ensure"; } \
    2>"$dir/ensure-error" || failed=1
  sed "s/^/$say: /" "$dir/ensure" >&2
  if [[ -n $failed ]]; then
    said=$(grep . "$dir/ensure-error" | tail -n 1) || said='teamd said nothing'
    echo "$say: teamd service ensure failed: $said; once that is fixed, run teamd service ensure" >&2
    return 0
  fi
  if grep -qsE '^- (ask|owe) ' "$TEAM_HOME/tasks/current.md" "$TEAM_HOME/assistant/current.md"; then
    if TEAM_HOME=$TEAM_HOME "$CODE_FOLLOW_CHECKOUT/bin/team-current" reconcile --migrate-requests >/dev/null 2>"$dir/migrate-error" </dev/null &&
      ! grep -qsE '^- (ask|owe) ' "$TEAM_HOME/tasks/current.md" "$TEAM_HOME/assistant/current.md"; then
      echo "$say: the current lists' asks and owes moved into requests" >&2
    else
      lists_left=1
      [[ ! -e $TEAM_HOME/waiting.json ]] || then=', then team inbox --adopt'
      said=$(grep . "$dir/migrate-error" | tail -n 1) || said='team-current reconcile --migrate-requests failed'
      said=${said%.}
      echo "$say: the current lists' asks and owes did not all move into requests: ${said#team-current: }; run team-current reconcile --migrate-requests$then" >&2
    fi
  fi
  if [[ -z $lists_left && -e $TEAM_HOME/waiting.json ]]; then
    if TEAM_HOME=$TEAM_HOME "$CODE_FOLLOW_CHECKOUT/bin/team" inbox --adopt >/dev/null 2>"$dir/adopt-error" </dev/null; then
      echo "$say: the inbox adopted waiting.json's numbers" >&2
    else
      said=$(grep . "$dir/adopt-error" | tail -n 1) || said='team inbox --adopt failed'
      echo "$say: the inbox did not adopt waiting.json's numbers: ${said#team: }; run team inbox --adopt" >&2
    fi
  fi
  if compgen -G "$TEAM_HOME/tasks/queued/*.md" >/dev/null; then
    # Its problems follow its lines on stdout, so the last line said is the reason.
    if TEAM_HOME=$TEAM_HOME "$CODE_FOLLOW_CHECKOUT/bin/team" queue import >"$dir/import" 2>&1 </dev/null; then
      grep . "$dir/import" | sed "s/^/$say: /" >&2 || true
      echo "$say: the queue files moved into proposals" >&2
    else
      said=$(grep . "$dir/import" | tail -n 1) || said='team queue import failed'
      echo "$say: the queue files did not all move into proposals: ${said#team queue: }; run team queue import" >&2
    fi
  fi
  [[ -e $old ]] || return 0
  if TEAM_HOME=$TEAM_HOME "$CODE_FOLLOW_CHECKOUT/bin/team-timers" enable >/dev/null 2>"$dir/cutover-error"; then
    echo "$say: the heartbeat moved into teamd" >&2
  else
    said=$(grep . "$dir/cutover-error" | tail -n 1) || said='team-timers enable failed'
    echo "$say: the heartbeat did not move into teamd: ${said#team-timers: }; run team-timers enable" >&2
  fi
}

# The Python modules of the checkout's bin/lib compiled for the guards, which write no bytecode of
# their own. By the source's hash (checked-hash), so no compiled file stands in for a source of
# another text, and -f, since one already there with the source's time is else kept, whatever it
# holds.
_compile_modules() {
  local said line last=''
  said=$(python3 -I -m compileall -q -f --invalidation-mode checked-hash \
    "$CODE_FOLLOW_CHECKOUT"/bin/lib/*.py 2>&1 </dev/null) && return 0
  while IFS= read -r line; do
    [[ $line != *[![:space:]]* ]] || last=$line
  done <<<"$said"
  echo "${0##*/}: the guards' modules did not compile: ${last:-python3 said nothing}; they compile at each call" >&2
}

follow_code() {
  local when=$1 before after dir moved=''
  # shellcheck disable=SC2034 # read by fast_forward, in <move>
  local FF_MOVE=_code_move
  shift
  before=$(git -C "$CODE_FOLLOW_CHECKOUT" rev-parse -q --verify HEAD) || before=''
  "$@" || return 1
  after=$(git -C "$CODE_FOLLOW_CHECKOUT" rev-parse -q --verify HEAD) || after=''
  if [[ -n $before && $before != "$after" ]]; then
    moved=1
    _compile_modules
  fi
  if [[ $when == moved ]]; then
    [[ -n $moved ]] && teamd_sources_changed "$before" "$after" || return 0
  fi
  dir=$(team_mktemp -d) || return 0
  # The merged sources' binaries, current now so no script or hook waits on a build later.
  if _followed_teamd teamd_current 2>/dev/null || _followed_teamd teamd_build 2>"$dir/teamd-error"; then
    echo "${0##*/}: teamd built at ${after:0:7}" >&2
    _ensure_teamd "$dir"
  else
    echo "${0##*/}: $(grep -m 1 . "$dir/teamd-error" || echo "teamd did not build"); the next append builds it" >&2
  fi
}
