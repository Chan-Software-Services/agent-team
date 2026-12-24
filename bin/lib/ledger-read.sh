# How a script reads the ledger with its jq library, bin/lib/ledger.jq: sourced by bin/lib/team.sh,
# never run. Provides ledger_jq.
#
# jq compiles every definition it is given, used or not, and the whole library costs each call more
# than most programs do, so ledger_jq hands jq the definitions its program reaches and no other, as
# bin/lib/ledger-slice.awk picks them.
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
# ledger_jq [--include <module>]... <filter> [jq options and files...]
#
# A module that includes ledger.jq itself, as architecture.jq does, is cut down with it and shares
# no name with it. Any other is included whole, before ledger.jq, so a name both define is
# ledger.jq's. When the awk fails, or the text is longer than LEDGER_SLICE_MAX, jq loads the whole
# library. So it does, with a line on stderr, when jq cannot compile the cut-down text (exit 3,
# before it reads any input), since a definition may have been left out; but when an argument is a
# pipe, which the first run may have read, that exit 3 is ledger_jq's, with jq's error and the line.
ledger_jq() {
  local plain='' whole='' module text program jq_err out status=0 arg REPLY
  local -a cut=("$TEAM_LIB/ledger.jq")
  local library='"ledger"'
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
