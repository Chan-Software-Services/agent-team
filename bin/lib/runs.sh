# shellcheck shell=bash
# The run table: an entry per heavy or test run, live exactly while the process that made it
# holds its lock. Sourced by team-heavy and team-capacity, after lib/team.sh.
#
# An entry is a directory <id>/ of $RUNS_DIR, the id 12 lowercase hex digits:
#   lock        held by flock(1) from the entry's making to its maker's end
#   entry.json  {id, kind, seed_kind, exclusive, task, role, label, pid, since, asked,
#               state, estimate_bytes, cores, unsized, admitted}: state is queued (waiting for the
#               heavy-run lock), waiting (for memory and cores) or admitted; since (made),
#               asked (first waited for them) and admitted are UTC "YYYY-MM-DDTHH:MM:SSZ";
#               estimate_bytes and cores are the memory and the cores the pass admitted it
#               with, or, for a run that went on without admission, its kind's estimate and
#               null; unsized, which the pass writes as it admits, is true for a heavy run of a
#               size not known that it held at the idle room; seed_kind, task, role, asked,
#               estimate_bytes, cores and admitted may be null
#   use         "<use bytes> <peak bytes>", written by the maker's sampler through a
#               temporary file renamed over it; missing or malformed, both read 0
# Beside the entries, the file pass is what team-capacity's last pass over the table said.
#
# The table is read and changed only under capacity.lock, which each of these is called with:
#   runs_make <kind> <exclusive> <task> <role> <label> <pid> [waiting]
#       Make a queued entry, or with waiting one already waiting for room, asked when
#       made, setting RUNS_ID to its id and RUNS_FD to the descriptor that holds its
#       lock, so never call it in a subshell. <exclusive> is true or false, and an
#       empty <task> or <role> is null.
#   runs_list [kept]
#       Clean the table, then print its entries as one JSON array, oldest first, each
#       with use and peak in bytes. Cleaning removes an entry whose lock nobody holds
#       and an id's directory with no lock file, and nothing when $RUNS_DIR is a link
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
#   runs_use <id> <use bytes> <peak bytes>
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
# What runs_list's program is run by: nothing, or team-capacity's while it holds capacity.lock
# under a bound (in_bound).
runs_bound=()

runs_now() {
  date -u +%FT%TZ
}

runs_make() {
  local id dir
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n') || return 1
  dir=$RUNS_DIR/$id
  mkdir -p "$RUNS_DIR" && mkdir "$dir" || return 1
  if { exec {RUNS_FD}>"$dir/lock"; } && flock -n -x "$RUNS_FD" &&
    jq -cn --arg id "$id" --arg kind "$1" --argjson exclusive "$2" --arg task "$3" --arg role "$4" \
      --arg label "$5" --argjson pid "$6" --arg since "$(runs_now)" --arg state "${7:-queued}" \
      'def named: if . == "" then null else . end;
       {id: $id, kind: $kind, seed_kind: null, exclusive: $exclusive, task: ($task | named),
        role: ($role | named), label: $label, pid: $pid, since: $since,
        asked: (if $state == "waiting" then $since else null end),
        state: $state, estimate_bytes: null, cores: null, admitted: null}' >"$dir/entry.json"; then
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
  { echo "$2 $3" >"$file.tmp" && mv -f "$file.tmp" "$file"; } 2>/dev/null || true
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
  local dir id use peak entry found=()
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
    use=0 peak=0
    if [[ -f $dir/use ]]; then
      read -r use peak <"$dir/use" || true
      [[ $use =~ ^[0-9]+$ && $peak =~ ^[0-9]+$ ]] || use=0 peak=0
    fi
    { [[ -f $dir/entry.json ]] && entry=$(<"$dir/entry.json"); } 2>/dev/null || continue
    found+=("$id" "$use" "$peak" "$entry")
  done
  # One program for the whole table, four arguments to an entry: a program for each would cost a
  # start each under capacity.lock.
  # shellcheck disable=SC2016 # jq's variables
  ${runs_bound[@]+"${runs_bound[@]}"} jq -cn '$ARGS.positional as $f
    | [range(0; $f | length; 4) as $i
       | ($f[$i + 3] | fromjson? // empty)
       | select(type == "object" and .id == $f[$i] and (.state | IN("queued", "waiting", "admitted"))
                and ([.kind, .since] | all(type == "string")) and (.pid | type == "number"))
       | . + {use: ($f[$i + 1] | tonumber), peak: ($f[$i + 2] | tonumber)}]
    | sort_by(.since, .id)' --args ${found[@]+"${found[@]}"}
}
