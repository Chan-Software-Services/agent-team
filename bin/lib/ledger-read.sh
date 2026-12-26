# How a script reads the ledger with its jq library, bin/lib/ledger.jq: sourced by bin/lib/team.sh,
# never run. Provides ledger_jq, which runs a program with the library, and ledger_read, which runs
# one over the ledger's lines that hold its answer.
#
# jq compiles every definition it is given, used or not, and the whole library costs each call more
# than most programs do, so ledger_jq hands jq the definitions its program reaches and no other, as
# bin/lib/ledger-slice.awk picks them.
#
# jq also parses every line it is given, and most of the ledger is closed tasks' events, so
# ledger_read drops lines as text first. Only these reads may use it, each by the mode that keeps
# its lines:
#   - of one task's events;
#   - of every open task's events, as bin/lib/inbox-rules reads them, and with them which tasks
#     closed, as the capacity reading does (bin/lib/reading.sh);
#   - of the default merge word's, its standing withdrawals among them (default_withdrawals), which
#     look up the projects of the tasks that logged its events alone;
#   - of which tasks are closed and each launch (team-janitor's tmp and disk steps);
#   - the sweep's, of every open task's events and of a closed task's openings, launches, closings
#     and review schedules;
#   - of which tasks closed and which merged (team-current check);
#   - of each task's conversations and closing (team-thread archive).
# A read that needs a closed task's other lines may not, and passes the ledger to ledger_jq itself:
# team-merge's snapshot, the digest and the retro.
# team-time gives the ledger to jq programs of its own.
# shellcheck shell=bash

# The longest text ledger_jq hands jq cut down, in bytes: Linux refuses an argument of 128 KiB. A
# longer one loads the library by its includes.
LEDGER_SLICE_MAX=100000

# The bytes of <text>, whatever the locale, in REPLY: _byte_count <text>
_byte_count() {
  local LC_ALL=C
  REPLY=${#1}
}

# Run jq with the ledger contract as $contract, this machine's home directory as $home, and the
# definitions of ledger.jq and of upcast.jq, the wire's renames it includes (wire_upcast, which
# takes a raw line to version 2's names), and of each module of bin/lib an --include names:
# ledger_jq [--as <path>] [--include <module>]... <filter> [jq options and files...]
#
# With --as, an error of jq's in the cut-down text that names the last argument's file names <path>
# in its place: a caller that passes a part of a file has the error name the file.
#
# A module that includes ledger.jq itself, as architecture.jq does, is cut down with it;
# architecture.jq, the one a script includes so, shares no name and arity with it. Any other is
# included whole, before ledger.jq, so a name both define is ledger.jq's. When the awk fails, or the
# text is longer than LEDGER_SLICE_MAX, jq loads the whole library. So it does, with a line on
# stderr, when jq cannot compile the cut-down text (exit 3, before it reads any input), since a
# definition may have been left out; but when an argument is a pipe, which the first run may have
# read, that exit 3 is ledger_jq's, with jq's error and the line.
ledger_jq() {
  local as='' plain='' whole='' module text program jq_err out status=0 arg REPLY
  local -a cut=("$TEAM_LIB/ledger.jq")
  local library='"ledger"'
  [[ ${1:-} != --as ]] || { as=$2; shift 2; }
  while [[ ${1:-} == --include ]]; do
    module=$TEAM_LIB/$2.jq text=''
    # One that cannot be read is left to jq, whose error names it.
    [[ ! -r $module ]] || text=$(<"$module")
    if [[ $'\n'$text == *$'\n'"include $library;"* ]]; then
      cut+=("$module")
      whole+="include \"$2\"; "
    else
      plain+="include \"$2\"; "
    fi
    shift 2
  done
  program="\$contract[0] as \$contract | $1"
  shift
  whole="$plain${whole}include \"ledger\"; include \"upcast\"; $program"
  local -a jq=(jq -L "$TEAM_LIB" --slurpfile contract "$TEAM_LIB/ledger-contract.json"
    --arg home "$HOME")

  text=$(PROGRAM=$program LC_ALL=C awk -f "$TEAM_LIB/ledger-slice.awk" "${cut[@]}") || text=''
  _byte_count "$plain$text"
  if [[ -z $text ]] || ((REPLY > LEDGER_SLICE_MAX)); then
    "${jq[@]}" "$whole" "$@"
    return
  fi

  # jq's stderr is held until its status is known, so a run made again says one line alone; the x
  # keeps its trailing newlines.
  exec {out}>&1
  jq_err=$(
    "${jq[@]}" "$plain$text" "$@" 2>&1 >&"$out" {out}>&- || status=$?
    printf x
    exit "$status"
  ) || status=$?
  exec {out}>&-
  jq_err=${jq_err%x}
  [[ -z $as ]] || jq_err=${jq_err//"${!#}"/"$as"}
  if ((status != 3)); then
    printf '%s' "$jq_err" >&2
    return "$status"
  fi
  local line="${0##*/}: ledger_jq: ledger-slice.awk left out a definition this program needs, or the"
  line+=' program is wrong'
  for arg in "$@"; do
    if [[ $arg == /dev/fd/* || $arg == /dev/stdin || -p $arg ]]; then
      printf '%s%s: not run again, since an argument is a pipe the first run may have read\n' \
        "$jq_err" "$line" >&2
      return 3
    fi
  done
  echo "$line: running it on the whole ledger.jq" >&2
  "${jq[@]}" "$whole" "$@"
}

# The words ledger_read's filter looks for: the kind that closes a task and the kind of a launch
# (the lifecycle table's "close" and "launch" effects), and the default merge word's kinds
# (default_kinds in ledger.jq). A kind the wire renames to one of them goes here too;
# tests/ledger-read.bats holds the list to the tables.
LEDGER_CLOSE_KIND=closed
LEDGER_LAUNCH_KIND=launch
LEDGER_DEFAULT_KINDS=(merge-default-withdrawn merge-default-restored merge-delegated
  merge-delegation-withdrawn merge-breaker-tripped)

# The kinds of a closed task's events that the sweep's findings read: a task's status and opening,
# its launches, and the schedules of the retro and the architecture review. A finding that reads
# another kind of a closed task adds it here.
LEDGER_SWEEP_KINDS=("$LEDGER_CLOSE_KIND" "$LEDGER_LAUNCH_KIND" opened retro-schedule
  architecture-schedule)
# The kinds that end a task: its closing, and the merge that tells how it closed.
LEDGER_END_KINDS=("$LEDGER_CLOSE_KIND" merged)
# The texts a closing or a conversation's opening holds, quotes and all: the kinds closed,
# conversation and interview-conversation, and the last two's older names, thread and
# interview-thread.
LEDGER_THREAD_TEXTS=("\"$LEDGER_CLOSE_KIND\"" 'conversation"' '"thread"' '"interview-thread"')

# The ledger's lines that <mode>, as ledger_read takes it, needs, or 1 when a step failed:
# _ledger_lines <mode> <ledger>
#
# Both passes read the bytes the ledger had at the start, so a line appended between them, which
# may close a task or word it, is in neither. It runs in a subshell, whose pipefail tells of a step
# that failed in the middle of a pipe whatever its caller sets.
_ledger_lines() (
  set -o pipefail
  local mode=$1 ledger=$2 size tells words kinds=("$LEDGER_CLOSE_KIND")
  size=$(stat -Lc %s "$ledger") || exit 1
  case $mode in
    open | worded) ;;
    sweep) kinds=("${LEDGER_SWEEP_KINDS[@]}") ;;
    *)
      words=("$mode")
      [[ $mode != launches ]] || words=("$LEDGER_CLOSE_KIND" "$LEDGER_LAUNCH_KIND")
      [[ $mode != ends ]] || words=("${LEDGER_END_KINDS[@]}")
      words=("${words[@]/#/\"}")
      words=("${words[@]/%/\"}")
      [[ $mode != threads ]] || words=("${LEDGER_THREAD_TEXTS[@]}")
      head -c "$size" "$ledger" | _ledger_grep "${words[@]}" || exit 1
      exit 0
      ;;
  esac

  # jq tells which tasks closed and which are worded, so a torn line closes nothing.
  words=("${LEDGER_DEFAULT_KINDS[@]/#/\"}")
  words=("${words[@]/%/\"}")
  [[ $mode == worded ]] || words+=("\"$LEDGER_CLOSE_KIND\"")
  # shellcheck disable=SC2016 # jq's variables.
  tells=$(head -c "$size" "$ledger" | _ledger_grep "${words[@]}" |
    jq -nrR --arg close "$LEDGER_CLOSE_KIND" --arg kinds "${LEDGER_DEFAULT_KINDS[*]}" '
      (reduce ($kinds | splits(" ")) as $kind ({}; .[$kind] = "worded") | .[$close] = "closed") as $marks
      | inputs | fromjson? | objects | select((.event | type) == "string" and $marks[.event] != null)
      | select((.task | type) == "string" and (.task | test("\\AT[0-9]+\\z")))
      | "\($marks[.event]) \(.task)"') || exit 1
  { printf '%s\n' ${tells:+"$tells"} '' && head -c "$size" "$ledger"; } |
    LC_ALL=C awk -v mode="$mode" -v kinds="${kinds[*]}" -f "$TEAM_LIB/ledger-lines.awk" || exit 1
)

# The lines of stdin that hold one of the texts, or a \u escape, which may spell it; none is no
# failure: _ledger_grep <text>...
_ledger_grep() {
  local text args=(-e '\u')
  for text; do args+=(-e "$text"); done
  LC_ALL=C grep -aF "${args[@]}" || (($? == 1))
}

# Run <program> as ledger_jq does, over the ledger's lines that hold its answer, which it is given
# last, as a file; /dev/null when there is no ledger:
# ledger_read <mode> [--include <module>]... <program> [jq options...], <mode> one of
#   open      the lines of each task that is not closed, or that logged an event of the default
#             merge word, and each line that holds a closing: the open tasks' events
#             (open_ledger_events), and which tasks closed
#   sweep     open's lines, and of each other task the lines that hold one of the kinds the sweep's
#             findings read of a closed task: closed, launch, opened, retro-schedule and
#             architecture-schedule
#   worded    the lines of each task that logged such an event: default_events
#   launches  the lines that hold a launch or a closing: each launch, and whether a task the program
#             has a line of is closed; a task with no such line is not closed as far as this read
#             tells, whether or not the ledger knows it
#   ends      the lines that hold a closing or a merge: when a task closed, and whether it merged
#   threads   the lines that hold a closing or the opening of a task's conversation or interview:
#             the threads of the closed tasks, and those each closing names
#   T<n>      the lines that name the task
# Other lines come too, so the program selects its own. An error of jq's names the ledger, by the
# number the line has among the lines kept, but when the program ran on the whole ledger.jq, where
# it names the file of the kept lines. When a step of the filter fails, it says so in one line on
# stderr and the program reads the ledger itself.
ledger_read() {
  local mode=$1 ledger=$TEAM_HOME/ledger.jsonl kept='' status=0
  shift
  [[ -e $ledger ]] || ledger=/dev/null
  # A task named by anything but letters and digits may be spelled in more than one way.
  if [[ $ledger == /dev/null || $mode == *[!A-Za-z0-9]* ]]; then
    ledger_jq "$@" "$ledger"
    return
  fi
  if kept=$(team_mktemp 2>/dev/null) && _ledger_lines "$mode" "$ledger" 2>/dev/null >"$kept"; then
    ledger_jq --as "$ledger" "$@" "$kept" || status=$?
  else
    echo "${0##*/}: ledger_read: the filter of the ledger's lines failed: reading all of it" >&2
    ledger_jq "$@" "$ledger" || status=$?
  fi
  team_tmp_rm "$kept"
  return "$status"
}
