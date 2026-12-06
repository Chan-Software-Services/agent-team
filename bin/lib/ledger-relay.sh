# The ledger relay of a write-confined session, both its ends; sourced by bin/lib/team.sh's
# ledger_append in such a session and by bin/hooks/ledger-relay, never run.
#
# A topic, planner or reviewer session's shell runs in confine.py's write domain, which refuses
# every write to the team home but the task's ui/ directory, the ledger included, so the three
# kinds its scripts log (team-post's image-posted and image-retracted, team-thread wait's and
# team-ui --capture's walk-note) go through a spool in the session tmp, which the domain lets it
# write, to the hook, which Claude Code runs outside the domain after each Bash call and at the
# session's stop, and which appends each to the ledger as the script that spooled it once every
# check holds. No other kind is relayed, so a write-confined
# session logs nothing else, and a session that forges a spool line gets nothing appended.
#
# The spool is one line per event, {"writer": <script>, "event": <event>}, appended under an
# exclusive flock on the spool itself; the hook takes the same lock, renames the spool to
# ledger-relay.<its pid>.jsonl and releases it, so a spooler that waited on the lock of a spool
# the hook has since taken finds it moved and opens the new one.
#
# Provides ledger_relay_kind, ledger_relay_spool and ledger_relay_run.
# shellcheck shell=bash

# Whether <kind> is one a write-confined session's scripts log, each relayed, in either names: its
# scripts log version 1's, and ledger_relay_checked gives back version 2's, which the spool holds;
# every other kind is refused: ledger_relay_kind <kind>
ledger_relay_kind() {
  case $1 in
    image-posted | image-retracted | walk-note | attachment-posted | attachment-retracted | walk-message) return 0 ;;
    *) return 1 ;;
  esac
}

# Check <event> as <writer>'s, as ledger_append does before its lock: one JSON object, meeting the
# ledger contract with <writer> one of its kind's writers (teamd ledger check, never building a
# missing or stale teamd), holding no address the records refuse; print its compact line, or die
# with the refusal in ledger_append's words: ledger_relay_checked <event> <writer>
ledger_relay_checked() {
  local relay_object relay_refused
  relay_object=$(jq -c 'objects' <<<"$1" 2>/dev/null) || relay_object=''
  [[ -n $relay_object ]] || die "not a JSON object for the ledger: $1"
  [[ $relay_object != *$'\n'* ]] || die "not one JSON object for the ledger: $1"
  teamd_run -w 20 ledger check --writer "$2" <<<"$relay_object"
  if [[ $TEAMD_OUT =~ $DATA_EMAIL ]]; then
    relay_refused=$(ledger_refused_data "$TEAMD_OUT")
    [[ -z $relay_refused ]] ||
      die "refusing a ledger event: $relay_refused, which the records never take and the append-only ledger could never drop; give it without the address"
  fi
  printf '%s\n' "$TEAMD_OUT"
}

# Spool <event> for the relay hook, the calling script its writer, after the checks ledger_append
# runs before its lock (ledger_relay_checked); a kind not relayed is refused, "<script>: a
# write-confined session cannot log <kind>; only image-posted, image-retracted and walk-note are
# relayed", and so is a session that names no spool (AGENT_TEAM_LEDGER_RELAY, which confine.py
# sets beside AGENT_TEAM_CONFINE_WRITES), each exit 1 with nothing spooled:
# ledger_relay_spool <event>
ledger_relay_spool() {
  local writer=${0##*/} spool=${AGENT_TEAM_LEDGER_RELAY:-} line kind entry fd tries status
  line=$(ledger_relay_checked "$1" "$writer") || exit 1
  kind=$(jq -r '.event | strings' <<<"$line")
  ledger_relay_kind "$kind" ||
    die "a write-confined session cannot log $kind; only image-posted, image-retracted and walk-note are relayed"
  [[ $spool == /* ]] ||
    die "a write-confined session names no relay spool (AGENT_TEAM_LEDGER_RELAY), so it cannot log $kind"
  entry=$(jq -cn --arg writer "$writer" --argjson event "$line" '{writer: $writer, event: $event}')
  # The lock is the spool's own, so the file locked must still be the one at the path: the hook
  # renames the spool it takes, under this lock.
  for tries in 1 2 3 4 5 6 7 8 9 10; do
    exec {fd}>>"$spool" || die "cannot open the relay spool $spool to log $kind"
    if ! flock -x "$fd"; then
      exec {fd}>&-
      die "cannot lock the relay spool $spool to log $kind"
    fi
    if [[ /dev/fd/$fd -ef $spool ]]; then
      status=0
      printf '%s\n' "$entry" >&"$fd" || status=$?
      exec {fd}>&-
      ((status == 0)) || die "cannot append to the relay spool $spool to log $kind"
      return 0
    fi
    exec {fd}>&-
  done
  die "the relay spool $spool moved under each of $tries tries to log $kind"
}

# Refused lines, each said on stderr and kept in the refused file.
LEDGER_RELAY_REFUSED=0

# Append the relayed events of <task>'s spool in <dir> to the ledger, as bin/hooks/ledger-relay's
# header says: ledger_relay_run <dir> <task>
ledger_relay_run() {
  local dir=$1 task=$2 spool=$1/ledger-relay.jsonl taken file fd
  LEDGER_RELAY_REFUSED=0
  # Only a directory of this user's, never through a link, holds a spool the hook reads.
  [[ -d $dir && ! -L $dir && -O $dir ]] || return 0
  # One run at a time per task: a run takes the spool's whole file and appends after a check of
  # the ledger, which another run must not race. The lock is the directory's, which no spooler takes.
  exec {fd}<"$dir" || return 0
  flock -x -w 20 "$fd" || {
    exec {fd}>&-
    return 0
  }
  # A taken file a killed run left, the oldest first, then the spool.
  while IFS= read -r -d '' file; do
    file=${file#* }
    ledger_relay_owned "$file" && [[ ${file##*/} =~ ^ledger-relay\.[0-9]+\.jsonl$ ]] || continue
    ledger_relay_file "$file" "$task"
  done < <(find "$dir" -maxdepth 1 -name 'ledger-relay.*.jsonl' -type f -printf '%T@ %p\0' | sort -zn)
  if ledger_relay_owned "$spool"; then
    taken=$dir/ledger-relay.$$.jsonl
    if ledger_relay_take "$spool" "$taken"; then
      ledger_relay_file "$taken" "$task"
    fi
  fi
  exec {fd}>&-
}

# Whether <file> is a regular file of this user's, no link: ledger_relay_owned <file>
ledger_relay_owned() {
  [[ -f $1 && ! -L $1 && -O $1 ]]
}

# Rename <spool> to <taken> under the spool's lock: ledger_relay_take <spool> <taken>
ledger_relay_take() {
  local fd status=0
  exec {fd}<"$1" || return 1
  flock -x "$fd" && mv -f -- "$1" "$2" || status=1
  exec {fd}>&-
  return "$status"
}

# Append each line of the taken file <file> that passes, in order, keep each that does not in the
# refused file, and remove <file>: ledger_relay_file <file> <task>
ledger_relay_file() {
  local file=$1 task=$2 refused=${1%/*}/ledger-relay.refused.jsonl ledger=$TEAM_HOME/ledger.jsonl
  local entry parsed writer why err
  while IFS= read -r entry || [[ -n $entry ]]; do
    why=''
    parsed=$(jq -sc 'select(length == 1) | .[0]
      | select(type == "object" and (.writer | type) == "string" and (.event | type) == "object")' <<<"$entry" 2>/dev/null) ||
      parsed=''
    if [[ -z $parsed ]]; then
      why="it is not one JSON object with a writer and an event"
    else
      writer=$(jq -r .writer <<<"$parsed")
      ledger_relay_check "$(jq -c .event <<<"$parsed")" "$writer" "$task"
    fi
    if [[ -z $why ]]; then
      # A line already in the ledger, with or without the chain teamd puts after its keys, is one a
      # killed run appended.
      ! RELAY_LINE=$LEDGER_LINE RELAY_CHAINED="${LEDGER_LINE%\}},\"v\":" \
        awk 'index($0, ENVIRON["RELAY_CHAINED"]) == 1 || $0 == ENVIRON["RELAY_LINE"] { found = 1; exit }
          END { exit !found }' "$ledger" 2>/dev/null || continue
      # In a subshell, since ledger_append dies on a refusal; none of the relayed kinds is push or
      # inbox, so the subshell loses no due push. The ledger's lock is waited on 20 s at most,
      # inside the hook's 30.
      if ! err=$( (LEDGER_WRITER=$writer ledger_append "$LEDGER_LINE" 20) 2>&1); then
        why=${err#"${0##*/}: "}
      fi
    fi
    [[ -n $why ]] || continue
    echo "${0##*/}: refused a relayed event: $why" >&2
    printf '%s\n' "$entry" >>"$refused"
    LEDGER_RELAY_REFUSED=$((LEDGER_RELAY_REFUSED + 1))
  done <"$file"
  rm -f -- "$file"
}

# Set why to the reason the relayed <event> of <writer> is refused for the session's <task>, or
# leave it empty and LEDGER_LINE its line: ledger_relay_check <event> <writer> <task>
# An image's line, read in the new names (wire_upcast), must name one of the task's own Discord
# threads of its conversation_kind, any interview-conversation event's for interview and any
# conversation event's for task, since team-post
# --retract deletes what such a line names, in the thread that holds the post, which a reseeded
# interview may have left behind.
ledger_relay_check() {
  local kind line_task named own place owns=()
  kind=$(jq -r '.event | strings' <<<"$1")
  line_task=$(jq -r '.task | strings' <<<"$1")
  if [[ $line_task != "$3" ]]; then
    why="its task is ${line_task:-none}, not this session's $3"
  elif ! ledger_relay_kind "$kind"; then
    why="${kind:-an event of no kind} is not a relayed kind; only image-posted, image-retracted and walk-note are"
  elif ! LEDGER_LINE=$(ledger_relay_checked "$1" "$2" 2>&1); then
    why=${LEDGER_LINE##*$'\n'} LEDGER_LINE=''
    why=${why#"${0##*/}: "}
    why=${why#refusing a ledger event: }
  elif [[ $kind == image-* || $kind == attachment-* ]]; then
    named=$(ledger_jq 'wire_upcast | .conversation | door_id' -r <<<"$1")
    place='interview thread'
    [[ $(ledger_jq 'wire_upcast | .conversation_kind' -r <<<"$1") == interview ]] || place='thread'
    mapfile -t owns < <(task_events "$3" |
      ledger_jq 'select(.event == ($kind | gsub(" "; "-"))) | .conversation | door_id | strings' -r --arg kind "${place/thread/conversation}" | awk '!seen[$0]++')
    for own in "${owns[@]}"; do [[ $named != "$own" ]] || return 0; done
    if ((${#owns[@]} > 1)); then
      own=$(printf '%s, ' "${owns[@]}")
      why="its Discord thread is $named, not one of $3's ${place}s ${own%, }"
    else
      why="its Discord thread is $named, not $3's $place ${owns[0]:-none in the ledger}"
    fi
  fi
}
