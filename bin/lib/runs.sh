# shellcheck shell=bash
# The run table: an entry per heavy or test run, live exactly while the process that made it
# holds its lock. Sourced by team-heavy and team-capacity, after lib/team.sh.
#
# An entry is a directory <id>/ of $RUNS_DIR, the id 12 lowercase hex digits:
#   lock        held by flock(1) from the entry's making to its maker's end
#   entry.json  {id, kind, seed_kind, exclusive, task, role, label, pid, since, asked,
#               state, estimate_bytes, cores, unsized, admitted, short_since, short_seconds}:
#               state is queued (waiting for the heavy-run lock), waiting (for memory and cores)
#               or admitted; since (made), asked (first waited for them) and admitted are UTC
#               "YYYY-MM-DDTHH:MM:SSZ"; estimate_bytes and cores are the memory and the cores
#               the pass admitted it with, or, for a run that went on without admission, its
#               kind's estimate and null; unsized, which the pass writes as it admits, is true
#               for a heavy run of a size not known that it held at the idle room; seed_kind,
#               task, role, asked, estimate_bytes, cores and admitted may be null. short_since,
#               set by team-capacity, is there while the last pass to walk the waiting entry
#               found that the CPU allowance does not cover it, since that time, and
#               short_seconds, set by runs_make from a wait carried over and by team-capacity,
#               is what it waited like that before
#   use         "<use bytes> <peak bytes>", written by the maker's sampler through a
#               temporary file renamed over it; missing or malformed, both read 0
# Beside the entries, the file pass is what team-capacity's last pass over the table said, and the
# file waits.json is what runs that ended unadmitted had waited for allowance. A run of the same
# task and label asked within 10 minutes of that end carries it over, so a run that gives up and is
# asked again adds its waits up, the time between the two left out. A run that is admitted ends
# that.
#
# The table is read and changed only under capacity.lock, which each of these is called with:
#   runs_make <kind> <exclusive> <task> <role> <label> <pid> [waiting]
#       Make a queued entry, or with waiting one already waiting for room, asked when
#       made, setting RUNS_ID to its id and RUNS_FD to the descriptor that holds its
#       lock, so never call it in a subshell. <exclusive> is true or false, and an
#       empty <task> or <role> is null.
#   runs_list [kept]
#       Clean the table, then print its entries as one JSON array, oldest first, each
#       with use and peak in bytes and cpu_seconds. Cleaning removes an entry whose lock nobody
#       holds and an id's directory with no lock file, and nothing when $RUNS_DIR is a link
#       or with kept, for a caller that may not write the table; a directory whose
#       name is no id is never removed, and an entry whose lock is held and whose
#       entry.json is no entry is left out.
#   runs_state <id> <queued|waiting|admitted>
#       Set the entry's state, and with admitted the time.
#   runs_asked <id>
#       Set asked to now, when it is null.
#   runs_remove <id>
#
# The maker's sampler calls this one without the lock, its entry's lock keeping the entry:
#   runs_use <id> <use bytes> <peak bytes> <cpu centiseconds>
#       Write the entry's use; a write that fails leaves the last one.

# holding_privately <descriptor> <command>...: run <command> so that no program it starts is given
# <descriptor>, one that holds capacity.lock: the descriptor points at /dev/null meanwhile, while
# Bash keeps a close-on-exec copy of it, so the lock stays held, and puts it back after. Every
# holder of the lock runs its work under it through this, flock itself and the exit's removal of
# temporary files aside, since a program that outlives the holder, a build server above all, would
# keep the lock. Closing the descriptor for the call instead would free its number for one
# <command> opens, which would then be lost on return.
holding_privately() {
  local lock_descriptor=$1
  shift
  eval '"$@"' "$lock_descriptor>/dev/null"
}

RUNS_DIR=$HOME/.local/state/agent-team/capacity/runs
# For how long a relief (team-capacity relieve's, in $RUNS_DIR/relief) names its run and nobody new
# is named.
# shellcheck disable=SC2034 # read here and by team-heavy and team-capacity
RELIEF_SECONDS=10
RUNS_ID='' RUNS_FD=''
# For how long after an entry's end a new one of the same task and label carries its wait over.
WAIT_KEPT_SECONDS=600
# What runs_list's program is run by: nothing, or team-capacity's while it holds capacity.lock
# under a bound (in_bound).
runs_bound=()

runs_now() {
  date -u +%FT%TZ
}

# runs_waits <jq filter> [<jq argument>...]: print the filter's result over the waits kept,
# [{task, label, seconds, ended}], ended in epoch seconds, those kept too long left out. $at is now.
runs_waits() {
  local filter=$1 file=$RUNS_DIR/waits.json
  shift
  [[ -e $file ]] || file=/dev/null
  jq -cn --argjson kept "$WAIT_KEPT_SECONDS" --arg now "$(runs_now)" "$@" \
    "(\$now | fromdateiso8601) as \$at
     | [inputs][0] // [] | map(select(\$at - .ended <= \$kept)) | $filter" "$file"
}

# runs_waits_keep <JSON>: store <JSON> as the waits kept.
runs_waits_keep() {
  printf '%s\n' "$1" >"$RUNS_DIR/waits.json.tmp" && mv -f "$RUNS_DIR/waits.json.tmp" "$RUNS_DIR/waits.json"
}

# runs_carry <id>: keep what the entry waited for allowance, unless it was admitted.
runs_carry() {
  local entry waits
  { IFS= read -r entry <"$RUNS_DIR/$1/entry.json"; } 2>/dev/null && [[ $entry == *'"short_'* ]] || return 0
  # shellcheck disable=SC2016 # jq's variables
  waits=$(runs_waits '. + [$entry | select(.state != "admitted")
    | {task, label, ended: $at, seconds: ((.short_seconds // 0)
         + if .short_since == null then 0 else [0, $at - (.short_since | fromdateiso8601)] | max end)}]' \
    --argjson entry "$entry") && runs_waits_keep "$waits"
}

# runs_carried <task> <label>: print the seconds kept for that run, 0 for none, and drop them: the
# new entry holds them from here.
runs_carried() {
  local out seconds waits
  # shellcheck disable=SC2016 # jq's variables
  out=$(runs_waits '([.[] | select((.task // "") == $task and .label == $label)] | max_by(.seconds)) as $mine
    | ($mine.seconds // 0), . - [$mine]' --arg task "$1" --arg label "$2") || return 1
  { IFS= read -r seconds && IFS= read -r waits; } <<<"$out" && runs_waits_keep "$waits" && echo "$seconds"
}

runs_make() {
  local id dir carried=0
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n') || return 1
  dir=$RUNS_DIR/$id
  mkdir -p "$RUNS_DIR" && mkdir "$dir" || return 1
  [[ ! -e $RUNS_DIR/waits.json ]] || carried=$(runs_carried "$3" "$5") || carried=0
  if { exec {RUNS_FD}>"$dir/lock"; } && flock -n -x "$RUNS_FD" &&
    jq -cn --arg id "$id" --arg kind "$1" --argjson exclusive "$2" --arg task "$3" --arg role "$4" \
      --arg label "$5" --argjson pid "$6" --arg since "$(runs_now)" --arg state "${7:-queued}" \
      --argjson carried "$carried" \
      'def named: if . == "" then null else . end;
       {id: $id, kind: $kind, seed_kind: null, exclusive: $exclusive, task: ($task | named),
        role: ($role | named), label: $label, pid: $pid, since: $since,
        asked: (if $state == "waiting" then $since else null end),
        state: $state, estimate_bytes: null, cores: null, admitted: null}
       + if $carried > 0 then {short_seconds: $carried} else {} end' >"$dir/entry.json"; then
    # shellcheck disable=SC2034 # the sourcing script reads it
    RUNS_ID=$id
    return 0
  fi
  rm -rf "${dir:?}"
  return 1
}

# runs_edit <id> <jq filter> [<jq argument>...]: rewrite the entry through the filter.
runs_edit() {
  local file=$RUNS_DIR/$1/entry.json filter=$2
  shift 2
  jq -c "$@" "$filter" "$file" >"$file.tmp" && mv -f "$file.tmp" "$file"
}

runs_use() {
  local file=$RUNS_DIR/$1/use
  { echo "$2 $3 $4" >"$file.tmp" && mv -f "$file.tmp" "$file"; } 2>/dev/null || true
}

runs_state() {
  # shellcheck disable=SC2016 # jq's variables
  runs_edit "$1" '.state = $state | if $state == "admitted" then .admitted = $now else . end' \
    --arg state "$2" --arg now "$(runs_now)"
}

runs_asked() {
  # shellcheck disable=SC2016 # jq's variable
  runs_edit "$1" '.asked //= $now' --arg now "$(runs_now)"
}

runs_remove() {
  runs_carry "${1:?}" 2>/dev/null || true
  rm -rf "${RUNS_DIR:?}/${1:?}"
}

# Whether the lock file <path> is held: one that cannot be opened counts as held.
runs_held() {
  local fd rc=1
  exec {fd}<"$1" || return 0
  flock -n -x "$fd" || rc=0
  exec {fd}<&-
  return "$rc"
}

# The relief file's object when it is under <seconds> old, else nothing. It takes no lock.
relief_within() {
  jq -c --argjson seconds "$1" 'select(type == "object") | (now - (.at | fromdateiso8601)) as $age
    | select($age >= 0 and $age < $seconds)' "$RUNS_DIR/relief" 2>/dev/null || true
}

runs_list() {
  local dir id use peak cpu entry found=()
  for dir in "$RUNS_DIR"/*/; do
    dir=${dir%/}
    [[ -d $dir ]] || continue
    id=${dir##*/}
    if [[ ! -f $dir/lock ]] || ! runs_held "$dir/lock"; then
      # Cleaning removes what it finds, so only a directory named as an id is, and nothing
      # through a link, which would remove from the directory it names.
      [[ ! $id =~ ^[0-9a-f]{12}$ || -L $RUNS_DIR || ${1:-} == kept ]] || runs_remove "$id" || true
      continue
    fi
    use=0 peak=0 cpu=0
    if [[ -f $dir/use ]]; then
      read -r use peak cpu <"$dir/use" || true
      [[ $use =~ ^[0-9]+$ && $peak =~ ^[0-9]+$ ]] || use=0 peak=0
      [[ $cpu =~ ^[0-9]+$ ]] || cpu=0
    fi
    { [[ -f $dir/entry.json ]] && entry=$(<"$dir/entry.json"); } 2>/dev/null || continue
    found+=("$id" "$use" "$peak" "$cpu" "$entry")
  done
  # One program for the whole table, five arguments to an entry: a program for each would cost a
  # start each under capacity.lock.
  # shellcheck disable=SC2016 # jq's variables
  ${runs_bound[@]+"${runs_bound[@]}"} jq -cn '$ARGS.positional as $f
    | [range(0; $f | length; 5) as $i
       | ($f[$i + 4] | fromjson? // empty)
       | select(type == "object" and .id == $f[$i] and (.state | IN("queued", "waiting", "admitted"))
                and ([.kind, .since] | all(type == "string")) and (.pid | type == "number"))
       | . + {use: ($f[$i + 1] | tonumber), peak: ($f[$i + 2] | tonumber), cpu_seconds: (($f[$i + 3] | tonumber) / 100)}]
    | sort_by(.since, .id)' --args ${found[@]+"${found[@]}"}
}
