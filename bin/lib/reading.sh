# One reading of the machine's load, as team-capacity sample takes it: the memory, the processes
# with their working directories, the team's processes by directory, descent and, on Linux, the
# team's slice, and the team's stacks (team-capacity --help says what it reads and writes).
# Sourced after the library: source "$TEAM_LIB/reading.sh". It provides:
#   read_registry     sets projects (the registered projects, one per line, team project --list's)
#                     and registry (each one's facts, team project <name>'s, as a JSON array of
#                     {name, facts} in the same order), one team project call per project; a
#                     project it cannot read is left out, team project's reason on stderr, and it
#                     returns 1
#   memory_now        prints the machine's memory now, "<total> <available>" in bytes, exit 1
#                     with the reason on stderr where it cannot be read
#   slice_tmpfs       prints the bytes of agent-team.slice's files in /tmp (tmpfs) that no process
#                     maps: its memory.stat's shmem less its file_mapped, never below 0, under
#                     TEAM_CGROUP_ROOT. The kernel counts them as the slice's use, and no
#                     process's memory holds them. file_mapped counts mapped files on disk too,
#                     so the figure may be low, never high. 0 where either line cannot be read,
#                     as on macOS
#   memory_pressure   prints the machine's memory pressure, "<normal|warn|critical> <figure>",
#                     the figure the relief compares. On macOS it is the kernel's level, sysctl
#                     kern.memorystatus_vm_pressure_level (1 normal, 2 warn, 4 critical), and
#                     the figure is that level. On Linux it is pressure stall information,
#                     /proc/pressure/memory and agent-team.slice's memory.pressure, both under
#                     TEAM_CGROUP_ROOT (which stands for / and is empty outside the tests):
#                     critical at a full line's avg10 of PRESSURE_FULL_CRITICAL, else warn at a
#                     some line's of PRESSURE_SOME_WARN, the figure the higher full avg10. A
#                     signal that cannot be read, or says anything else, is "normal 0".
#   PS_SECONDS_AWK    an awk function, seconds(time): the seconds a ps time names,
#                     [[dd-]hh:]mm:ss[.ff] (macOS: mm:ss.ff, its minutes past 59), fraction kept
#   reading_context   sets CODE (the code checkout, or the primary checkout of the one it is a
#                     linked worktree of), projects and registry (read_registry's, exit 1 when it
#                     fails) and worktrees (every registered project's linked worktrees, a JSON
#                     array of {project, branch, worktree})
#   READING_HELD      the program of the worktrees held, which ledger_read open runs with capacity
#                     and stack included, from the ledger's lines of that mode and $worktrees
#                     (held_worktrees in capacity.jq)
#   machine_cpus      prints the machine's cores: TEAM_READING_CPUS, else nproc --all, never plain
#                     nproc, which follows the cgroup's CPU quota; with no count, the reason,
#                     returning 1
#   cpu_load_now      prints the 5-minute load average: the second number of /proc/loadavg on
#                     Linux, and of what LC_ALL=C sysctl -n vm.loadavg prints on macOS, its braces
#                     dropped; when it cannot be read, a one-line reason, returning 1
#   load_now          prints the load as JSON: {five, cpus} (cpu_load_now's and machine_cpus'),
#                     or {error} with the reason either could not be read
#   take_reading <dir> <build>
#                     sets the reading's context (reading_context) and takes the reading into
#                     <dir>/readings.jsonl (kept to the last 24 hours, a
#                     broken line dropped), its CPU snapshot <dir>/procs.tsv and its lock
#                     <dir>/sample.lock, as the headers say; within 60 seconds of the newest
#                     reading, behind or ahead of the clock, it appends nothing (one stamped
#                     over 60 seconds ahead, a clock put back since, is stale). <build> is a
#                     function that prints the line to append, called with $work holding
#                     in.json (machine_reading's input), held.json (the worktrees held, each
#                     resolved) and prior.json (the newest stored reading, or null), and $now
#                     the time.
# A process's memory is its proportional set size on Linux where it can be read
# (/proc/<pid>/smaps_rollup's Pss), so pages the team's processes share count once, else its
# resident set size, as ps says it; macOS has no PSS. Its swap is its proportional swap
# (smaps_rollup's SwapPss, read by the same grep), 0 where the line is absent and on macOS.
# Test seams: TEAM_CGROUP_ROOT (/, under which the machine's CPU times are read from /proc/stat
# too), TEAM_PRESSURE (a file whose one word stands for the pressure signal on either system,
# the figure after it, with none the word's level on macOS), TEAM_LOADAVG (a file read in place of
# either system's load average, in /proc/loadavg's form), TEAM_MEMINFO, TEAM_READING_PROCS (its
# lines may carry a sixth column, the process's cgroup v2 path, and a seventh, its swap in KiB, a
# missing one 0), TEAM_READING_PSS (on Linux with no TEAM_READING_PROCS, a file read in place of
# /proc's PSS and SwapPss, one "<pid><TAB><KiB>[<TAB><swap KiB>]" per line), TEAM_READING_CPUS and
# TEAM_READING_DOCKER_SECONDS, as team-capacity --help says.
# shellcheck shell=bash

READING_HELD='ledger_events as $events | ($events | by_task) as $tasks
  | held_worktrees($tasks; [open_worktrees($events | open_task_events | .[]; $home)]; $worktrees)'

# The pressure stall figures, avg10 percentages, at which the machine's memory is under
# pressure: warn on a some line's, critical on a full line's.
PRESSURE_SOME_WARN=10
PRESSURE_FULL_CRITICAL=10

# The registry, read once, as the header's read_registry says.
read_registry() {
  local project out failed=0 text=''
  local -a names=()
  registry='[]'
  projects=$(team_project --list) || {
    projects=''
    return 1
  }
  while IFS= read -r project; do
    [[ -n $project ]] || continue
    if out=$(team_project "$project"); then
      names+=("$project")
      text+=$out$'\n'
    else
      failed=1
    fi
  done <<<"$projects"
  registry=$(jq -cn '[$ARGS.positional, [inputs]] | transpose | map({name: .[0], facts: .[1]})' \
    --args ${names[@]+"${names[@]}"} <<<"$text")
  return "$failed"
}

# The reading's context, as the header's reading_context says.
reading_context() {
  local common project primary
  CODE=$TEAM_CODE
  if common=$(git -C "$CODE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) &&
    [[ $(basename "$common") == .git ]]; then
    CODE=$(dirname "$common")
  fi
  read_registry || exit 1
  # Every registered project's linked worktrees, but its primary checkout, each {project, branch,
  # worktree} (branch "" when detached), from its git worktree list; a primary checkout that is
  # not a git checkout has none.
  worktrees=$(
    jq -r '.[] | .name, .facts.path' <<<"$registry" | while IFS= read -r project && IFS= read -r primary; do
      git -C "$primary" worktree list --porcelain 2>/dev/null | awk -v project="$project" '
        function out() { if (n++ > 0) printf "%s\t%s\t%s\n", project, branch, path }
        /^worktree / { if (path != "") out(); path = substr($0, 10); branch = "" }
        /^branch refs\/heads\// { branch = substr($0, 19) }
        END { if (path != "") out() }' || true
    done | jq -Rn '[inputs | split("\t") | {project: .[0], branch: .[1], worktree: .[2]}]'
  )
}

# The last line <command> said on stderr ($work/err), or "no reason given".
said() {
  grep . "$work/err" 2>/dev/null | tail -n 1 | grep . || echo "no reason given"
}

# shellcheck disable=SC2016 # awk's variables
PS_SECONDS_AWK='function seconds(time,   days, n, part, i, total) {
  days = 0
  if (index(time, "-")) { days = substr(time, 1, index(time, "-") - 1); time = substr(time, index(time, "-") + 1) }
  n = split(time, part, ":")
  total = 0
  for (i = 1; i <= n; i++) total = total * 60 + part[i]
  return days * 86400 + total
}'

# The processes as TEAM_READING_PROCS gives them, one per line, tab-separated: pid, parent pid,
# memory in KiB, cumulative CPU seconds, working directory (empty when it cannot be read), cgroup
# (empty when not read) and swap in KiB (0 when not read), from ps, the working directories in
# $work/cwds, the cgroups in $work/cgroups and the proportional set sizes in $work/pss, one
# "<pid><TAB><value>" per line each, the last with an optional third column, the swap. A
# process's memory is its line of $work/pss, else its resident set size from ps.
ps_procs() {
  ps -A -o pid=,ppid=,rss=,time= 2>"$work/err" >"$work/ps" || die "ps -A -o pid=,ppid=,rss=,time= failed: $(said)"
  awk -F '\t' -v cwds="$work/cwds" -v cgroups="$work/cgroups" -v pss="$work/pss" "$PS_SECONDS_AWK"'
    FILENAME == cwds { cwd[$1] = $2; next }
    FILENAME == cgroups { cgroup[$1] = $2; next }
    FILENAME == pss { if ($1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/) { kib[$1] = $2; swap[$1] = ($3 ~ /^[0-9]+$/ ? $3 : 0) } next }
    {
      n = split($0, f, " ")
      if (n != 4 || f[1] !~ /^[0-9]+$/ || f[2] !~ /^[0-9]+$/ || f[3] !~ /^[0-9]+$/ || f[4] !~ /^([0-9]+-)?[0-9:.]+$/) {
        line = $0; sub(/^ +/, "", line); print line > "/dev/stderr"; exit 1
      }
      printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", f[1], f[2], (f[1] in kib ? kib[f[1]] : f[3]), int(seconds(f[4])), cwd[f[1]], cgroup[f[1]], (f[1] in swap ? swap[f[1]] : 0)
    }' "$work/cwds" "$work/cgroups" "$work/pss" "$work/ps" 2>"$work/err" ||
    die "ps -A -o pid=,ppid=,rss=,time= printed a line that is no process: $(said)"
}

# The working directories, cgroups and proportional set sizes on Linux, from /proc/<pid>/cwd,
# /proc/<pid>/cgroup's cgroup v2 line and /proc/<pid>/smaps_rollup's Pss line in KiB and, as a
# third column, its SwapPss line in KiB (each left out when it cannot be read: a kernel thread,
# another user's process and one that has ended have no Pss line; a kernel without swap
# accounting has no SwapPss, which counts as 0), the last from TEAM_READING_PSS when set.
linux_cwds() {
  find /proc -mindepth 2 -maxdepth 2 -name cwd -printf '%h\t%l\n' 2>/dev/null | sed 's#^/proc/##' >"$work/cwds" || true
  grep -s -H '^0::' /proc/[0-9]*/cgroup 2>/dev/null | sed -E 's#^/proc/([0-9]+)/cgroup:0::#\1\t#' >"$work/cgroups" || true
  if [[ -n ${TEAM_READING_PSS:-} ]]; then
    cp "$TEAM_READING_PSS" "$work/pss"
  else
    grep -s -H -E '^(Pss|SwapPss):' /proc/[0-9]*/smaps_rollup 2>/dev/null |
      awk -F '[/:[:space:]]+' '$5 == "Pss" { pss[$3] = $6; seen[$3] } $5 == "SwapPss" { swap[$3] = $6 }
        END { for (pid in seen) printf "%s\t%s\t%s\n", pid, pss[pid], (pid in swap ? swap[pid] : 0) }' >"$work/pss" || true
  fi
}

# The working directories on macOS, from lsof's p (pid) and n (name) fields; a process lsof
# cannot read is not listed, and a name that is no absolute path is no directory. macOS has no
# cgroups and no proportional set size.
macos_cwds() {
  : >"$work/cgroups"
  : >"$work/pss"
  lsof -a -d cwd -Fpn 2>"$work/err" >"$work/lsof" || die "lsof -a -d cwd -Fpn failed: $(said)"
  awk '
    /^p[0-9]+$/ { pid = substr($0, 2); next }
    /^f/ && pid != "" { next }
    /^n/ && pid != "" { if (substr($0, 2, 1) == "/") printf "%s\t%s\n", pid, substr($0, 2); next }
    { print > "/dev/stderr"; exit 1 }' "$work/lsof" >"$work/cwds" 2>"$work/err" ||
    die "lsof -a -d cwd -Fpn printed a line that is no process or directory: $(said)"
}

# The machine's memory, "<total> <available>" in bytes: MemTotal and MemAvailable of /proc/meminfo
# on Linux, or of TEAM_MEMINFO on both systems; else on macOS sysctl's hw.memsize, and vm_stat's
# free, inactive, speculative and purgeable pages times its page size.
memory_now() {
  local meminfo=${TEAM_MEMINFO:-/proc/meminfo} total available work
  if [[ -n ${TEAM_MEMINFO:-} || $(uname -s) != Darwin ]]; then
    awk '$1 == "MemTotal:" { total = $2 * 1024 } $1 == "MemAvailable:" { available = $2 * 1024 }
      END { if (total == "" || available == "") exit 1; printf "%.0f %.0f\n", total, available }' "$meminfo" 2>/dev/null ||
      die "no MemTotal and MemAvailable in $meminfo"
    return
  fi
  work=$(team_mktemp -d)
  total=$(sysctl -n hw.memsize 2>"$work/err") || die "sysctl -n hw.memsize failed: $(said)"
  [[ $total =~ ^[0-9]+$ ]] || die "sysctl -n hw.memsize printed no memory size: $total"
  vm_stat 2>"$work/err" >"$work/vm_stat" || die "vm_stat failed: $(said)"
  available=$(awk '
    /^Mach Virtual Memory Statistics: \(page size of [0-9]+ bytes\)/ { match($0, /[0-9]+/); size = substr($0, RSTART, RLENGTH) }
    /^Pages (free|inactive|speculative|purgeable):/ {
      count = $NF; sub(/\.$/, "", count)
      if (count !~ /^[0-9]+$/) { bad = 1; exit }
      pages += count; if (!($2 in seen)) { seen[$2]; kinds++ }
    }
    END { if (bad || size == "" || kinds != 4) exit 1; printf "%.0f\n", pages * size }' "$work/vm_stat") ||
    die "vm_stat printed no page size and free, inactive, speculative and purgeable pages"
  echo "$total $available"
}

# The cgroup directory of the team's slice, under TEAM_CGROUP_ROOT.
slice_dir() {
  echo "${TEAM_CGROUP_ROOT:-}/sys/fs/cgroup/user.slice/user-$UID.slice/user@$UID.service/agent.slice/agent-team.slice"
}

# The slice's files in /tmp that no process maps, as the header's slice_tmpfs says.
slice_tmpfs() {
  awk '$1 == "shmem" { held = $2; seen++ }
    $1 == "file_mapped" { mapped = $2; seen++ }
    END { printf "%.0f\n", (seen == 2 && held > mapped) ? held - mapped : 0 }' < <(cat "$(slice_dir)/memory.stat" 2>/dev/null)
}

# The machine's memory pressure, as the header's memory_pressure says.
memory_pressure() {
  local word='' figure='' level
  if [[ -n ${TEAM_PRESSURE:-} ]]; then
    read -r word figure _ 2>/dev/null <"$TEAM_PRESSURE" || true
    case $word in
      normal) echo "normal ${figure:-1}" ;;
      warn) echo "warn ${figure:-2}" ;;
      critical) echo "critical ${figure:-4}" ;;
      *) echo "normal 0" ;;
    esac
  elif [[ $(uname -s) == Darwin ]]; then
    level=$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null) || level=''
    case $level in
      1) echo "normal 1" ;;
      2) echo "warn 2" ;;
      4) echo "critical 4" ;;
      *) echo "normal 0" ;;
    esac
  else
    # cat goes on past a file it cannot read.
    awk -v warn="$PRESSURE_SOME_WARN" -v critical="$PRESSURE_FULL_CRITICAL" '
      $2 !~ /^avg10=[0-9]+(\.[0-9]+)?$/ { next }
      { value = substr($2, 7) }
      $1 == "some" && value + 0 >= warn { slow = 1 }
      $1 == "full" && (figure == "" || value + 0 > figure + 0) { figure = value }
      END {
        word = figure + 0 >= critical ? "critical" : slow ? "warn" : "normal"
        print word, (figure == "" ? 0 : figure)
      }' < <(cat "${TEAM_CGROUP_ROOT:-}/proc/pressure/memory" "$(slice_dir)/memory.pressure" 2>/dev/null)
  fi
}

# The machine's cores, as the header's machine_cpus says.
machine_cpus() {
  local cpus=${TEAM_READING_CPUS:-}
  [[ -n $cpus ]] || cpus=$(nproc --all 2>/dev/null) || cpus=''
  if [[ ! $cpus =~ ^[1-9][0-9]*$ ]]; then
    echo "nproc --all could not count the machine's cores"
    return 1
  fi
  echo "$cpus"
}

# The 5-minute load average, as the header's cpu_load_now says.
cpu_load_now() {
  local from=${TEAM_LOADAVG:-} text one five fifteen number='^[0-9]+(\.[0-9]+)?$'
  if [[ -z $from && $(uname -s) == Darwin ]]; then
    from='sysctl -n vm.loadavg'
    text=$(LC_ALL=C sysctl -n vm.loadavg 2>&1) || {
      echo "$from failed: $(grep -m1 . <<<"$text" || echo "no reason given")"
      return 1
    }
  else
    from=${from:-/proc/loadavg}
    text=$(cat "$from" 2>/dev/null) || {
      echo "$from cannot be read"
      return 1
    }
  fi
  # macOS puts braces around the three.
  text=${text//[\{\}]/}
  read -r one five fifteen _ <<<"$text" || true
  if [[ ! $one =~ $number || ! $five =~ $number || ! $fifteen =~ $number ]]; then
    echo "$from does not hold three load averages"
    return 1
  fi
  echo "$five"
}

# The load and the cores it is over, as the header's load_now says.
load_now() {
  local five cpus
  if ! five=$(cpu_load_now); then
    jq -cn --arg error "$five" '{$error}'
  elif ! cpus=$(machine_cpus); then
    jq -cn --arg error "$cpus" '{$error}'
  else
    jq -cn --arg five "$five" --argjson cpus "$cpus" '{five: ($five | tonumber + 0), cpus: $cpus}'
  fi
}

# Take one reading of the machine's load into <dir>, its line printed by <build>, as the header
# says: take_reading <dir> <build>
take_reading() {
  local dir=$1 build=$2 readings=$1/readings.jsonl snapshot=$1/procs.tsv
  local os total available tmpfs cpus load age=null snapshot_read=/dev/null stacks=null line fresh slots provider primary held_count
  local caller_action
  caller_action=$(team_exit_action)
  local -a paths=() resolved=() registered=()
  mkdir -p "$dir"
  exec {sample_fd}>>"$dir/sample.lock"
  flock -w 60 "$sample_fd" || die "another reading is still being taken after 60 seconds"
  now=$(date +%s)
  stack_pid=''
  work=$(team_mktemp -d)
  # The stored readings, read once: whether the newest is within 60 seconds of now, either way, the
  # newest (the prior reading), then the lines kept, those of the last 24 hours that are readings.
  if [[ -e $readings ]]; then
    jq -Rnc -L "$TEAM_LIB" --argjson now "$now" 'include "capacity"; include "stack";
      [inputs] as $lines | ($lines | stored_readings | .readings[-1] // null) as $newest
      | ($newest != null and (($newest.at | fromdateiso8601) | . > $now - 60 and . <= $now + 60)), $newest,
        ($lines[] | try fromjson catch null | select(well_formed_reading and (.at | fromdateiso8601) >= $now - 86400))' \
      "$readings" >"$work/stored" || die "could not read $readings"
  else
    printf '%s\n' false null >"$work/stored"
  fi
  { IFS= read -r fresh && IFS= read -r line; } <"$work/stored"
  [[ $fresh == false ]] || return 0
  printf '%s\n' "$line" >"$work/prior.json"
  # The team and gate stacks, from team-stack, while the rest is read; Docker not answering in
  # time leaves them out. timeout runs it in a process group of its own, so a signal that stops
  # this run (the heartbeat's own time limit), or this run's end before it is waited for, is
  # passed on to it, and through it to what it started. Each trap goes on past a kill that fails,
  # since the listing may have ended already, and set -e would end the trap there. The exit
  # action runs the caller's after the kill, and is the caller's alone again once the listing is
  # waited for.
  TEAM_HOME=$TEAM_HOME timeout --kill-after=5 "${TEAM_READING_DOCKER_SECONDS:-30}" \
    "${TEAM_LIB%/*}/team-stack" ls --json >"$work/stacks.json" 2>/dev/null &
  stack_pid=$!
  trap 'kill -TERM "$stack_pid" 2>/dev/null || true; exit 143' TERM INT HUP
  if [[ -n $caller_action ]]; then
    # The caller's action sees the script's exit status as $?, as its own trap would.
    team_exit_trap 'reading_status=$?
[[ -z $stack_pid ]] || kill -TERM "$stack_pid" 2>/dev/null || true
if ((reading_status)); then (exit "$reading_status") || {
'"$caller_action"'
}; else
:
'"$caller_action"'
fi'
  else
    team_exit_trap '[[ -z $stack_pid ]] || kill -TERM "$stack_pid" 2>/dev/null || true'
  fi

  reading_context
  case $(uname -s) in
    Linux) os=linux ;;
    Darwin) os=macos ;;
    *) die "no reading of the machine's load on $(uname -s)" ;;
  esac
  read -r total available < <(memory_now) || exit 1
  tmpfs=$(slice_tmpfs)
  cpus=$(machine_cpus) || die "$cpus"
  load=$(load_now)

  if [[ -n ${TEAM_READING_PROCS:-} ]]; then
    cp "$TEAM_READING_PROCS" "$work/procs"
  else
    "${os}_cwds"
    ps_procs >"$work/procs"
  fi
  jq -Rn '[inputs | select(test("\\S")) | split("\t")
    | {pid: (.[0] | tonumber), ppid: (.[1] | tonumber), kib: (.[2] | tonumber), seconds: (.[3] | tonumber), cwd: (.[4] // ""),
       cgroup: (.[5] // ""), swap: (.[6] // "0" | tonumber)}]' \
    "$work/procs" >"$work/procs.json" 2>"$work/err" ||
    die "the processes are malformed: $(grep -m1 . "$work/err" || echo "jq could not read them")"

  # The worktrees held, and the team paths: the team home, the code checkout, every project's pool
  # slots (pool_slots), each held worktree, and the gate's ~/.no-mistakes; every path resolved by
  # one realpath.
  ledger_read open --include capacity --include stack "$READING_HELD" -nR --argjson worktrees "$worktrees" >"$work/held-given.json"
  mapfile -t paths < <(jq -r '.[].worktree' "$work/held-given.json")
  held_count=${#paths[@]}
  paths+=("$TEAM_HOME" "$TEAM_CODE" "$CODE" "$HOME/.no-mistakes")
  while IFS= read -r provider && IFS= read -r primary && IFS= read -r slots; do
    registered=()
    ((slots == 0)) || mapfile -t -n "$slots" registered
    mapfile -t -O "${#paths[@]}" paths < <(pool_slots "$provider" "$primary" ${registered[@]+"${registered[@]}"} </dev/null)
  done < <(jq -r '.[].facts | .pool.provider, .path, (.pool.slots // [] | length), (.pool.slots // [])[]' <<<"$registry")
  for line in "${!paths[@]}"; do
    ((line < held_count)) || [[ -n ${paths[line]} ]] || unset 'paths[line]'
  done
  line=$(realpath -m -- "${paths[@]}")
  mapfile -t resolved <<<"$line"
  jq -c '[to_entries[] | .value + {worktree: $ARGS.positional[.key]}]' "$work/held-given.json" \
    --args "${resolved[@]:0:held_count}" >"$work/held.json"

  # The machine's busy, idle and steal CPU seconds so far, of /proc/stat's cpu line, in the
  # snapshot's form: none with no such file, as on macOS, or with no steal figure.
  : >"$work/host"
  if [[ -r ${TEAM_CGROUP_ROOT:-}/proc/stat ]]; then
    awk -v hz="$(getconf CLK_TCK)" '$1 == "cpu" && NF >= 9 {
        printf "cpu.busy\t%.2f\ncpu.idle\t%.2f\ncpu.steal\t%.2f\n", ($2 + $3 + $4 + $7 + $8) / hz, ($5 + $6) / hz, $9 / hz
        exit
      }' "${TEAM_CGROUP_ROOT:-}/proc/stat" >"$work/host"
  fi

  # The previous snapshot of the processes' CPU, when it is 60 seconds to 15 minutes old.
  if [[ -e $snapshot ]]; then
    age=$((now - $(date -r "$snapshot" +%s)))
    if ((age >= 60 && age <= 900)); then snapshot_read=$snapshot; else age=null; fi
  fi

  if wait "$stack_pid"; then stacks=$(jq -c . "$work/stacks.json"); fi
  stack_pid=''
  trap - TERM INT HUP
  team_exit_trap "${caller_action:--}"

  jq -nc --arg at "$(date -u -d "@$now" +%FT%TZ)" --argjson total "$total" \
    --argjson available "$available" --argjson tmpfs "$tmpfs" --argjson cpus "$cpus" --argjson load "$load" --slurpfile procs "$work/procs.json" \
    --argjson stacks "$stacks" --argjson age "$age" --rawfile snapshot "$snapshot_read" \
    --rawfile host "$work/host" --arg os "$os" '
    def counters: [splits("\n") | split("\t") | select(length >= 2) | {key: .[0], value: (.[1] | tonumber)}] | from_entries;
    {at: $at, os: $os, total: $total, available: $available, team_tmpfs: $tmpfs, cpus: $cpus,
     load: (if $load.error then null else $load end), procs: $procs[0],
     paths: ([$ARGS.positional[] | select(. != "/")] | unique), stacks: $stacks, host: ($host | counters),
     previous: (if $age == null then null else {seconds: $age, procs: ($snapshot | counters)} end)}' \
    --args "${resolved[@]}" >"$work/in.json"
  line=$("$build") || exit 1
  {
    tail -n +3 "$work/stored"
    printf '%s\n' "$line"
  } >"$readings.$$"
  mv -f "$readings.$$" "$readings"
  {
    awk -F '\t' 'NF >= 4 { print $1 "\t" $4 }' "$work/procs"
    cat "$work/host"
  } >"$snapshot.$$"
  mv -f "$snapshot.$$" "$snapshot"
}
