# The definitions team-capacity reads the machine with and team-level sizes the team with: the
# settings of capacity.json, the worktrees held, a reading of the machine's load with the team's
# use per task, the cost samples it learns from, the estimates, the level record (level.jsonl),
# the budget, the reservations and the room, the admission rule, the slice's limits, the CPU
# allowance, the stow and resume plans, and the texts.
# Included as: jq -L bin/lib 'include "capacity"; include "stack"; ...', stack after it, as
# tests/README.md's "jq includes" says for jq 1.8.2. The program, not this module, reads the ledger
# (held_worktrees; plan_tasks in ledger.jq for the plans).
include "stack";

# The machine's capacity settings (~/.config/agent-team/capacity.json), every key optional, each
# with its default and its kind (settings_problems in stack.jq). The machine's own figures,
# base_cores, ceiling_cores and memory_gib, have no default here: base_cores and memory_gib are
# read only when given, and an unset ceiling_cores is ceiling_default's.
def capacity_defaults:
  {full_share: 0.9, minor_share: 0.3, reserve_gib: 4, reserve_cores: 1, auto_full_free: 0.5, auto_none_below: 0.15,
   rise_minutes: 15, session_gib: 0.5, heavy_gib: 5, test_gib: 1.5,
   gate_gib: 2.2, min_cores: 1, min_gib: 2, load_per_core: 1.5, quota_reserve: 95, test_cores: 1,
   heavy_cores: 3, cores_overbook: 2, allowance_core_hours: 2, session_share: 0.7, containers_share: 0.5,
   session_cores: 1, steal_share: 0.25, lead_memory_gib: 2};
def capacity_kinds:
  {full_share: "share", minor_share: "share", reserve_gib: "amount", reserve_cores: "amount", auto_full_free: "fraction",
   auto_none_below: "fraction", rise_minutes: "amount", session_gib: "positive", heavy_gib: "positive",
   test_gib: "positive", gate_gib: "positive", min_cores: "positive", min_gib: "positive",
   load_per_core: "positive", quota_reserve: "percent", test_cores: "positive",
   heavy_cores: "positive", cores_overbook: "positive", base_cores: "positive", ceiling_cores: "positive",
   allowance_core_hours: "positive", memory_gib: "positive", session_share: "share", containers_share: "share",
   session_cores: "positive", steal_share: "share", lead_memory_gib: "amount"};

# ceiling_cores with none given, on a machine of <cpus> cores.
def ceiling_default($cpus): 0.75 * $cpus;

# What is wrong with capacity.json's JSON values (read with jq -s), to follow its name, as
# settings_problems says it; once every value is of its kind, also a base over the ceiling (the
# given one, else 0.75 of the machine's <cpus> cores) and a given ceiling over <cpus>, which 0,
# cores that could not be counted, leaves unjudged.
def capacity_problems($cpus):
  settings_problems(capacity_kinds) as $kinds
  | if $kinds != "" then $kinds
    else .[0] as {base_cores: $base, ceiling_cores: $ceiling}
      | [if $ceiling != null and $cpus > 0 and $ceiling > $cpus then
           "ceiling_cores is \($ceiling), over this machine's \($cpus) cores" else empty end,
         if $base == null then empty
         elif $ceiling != null then
           (if $base > $ceiling then "base_cores is \($base), over ceiling_cores, \($ceiling)" else empty end)
         elif $cpus > 0 and $base > ceiling_default($cpus) then
           "base_cores is \($base), over ceiling_cores' default, \(ceiling_default($cpus)), 0.75 of this machine's \($cpus) cores"
         else empty end]
      | if . == [] then "" else ": " + join("; ") end
    end;

# The rule as a teamd from before it took the core count runs it, against the library as it is now:
# what needs no core count is reported; else a file giving base_cores or ceiling_cores fails, with
# an error such a teamd reads as unclear, not as a file that is not JSON, which it would put back.
def capacity_problems:
  capacity_problems(0) as $problems
  | if $problems != "" or (.[0] | .base_cores == null and .ceiling_cores == null) then $problems
    else error("base_cores and ceiling_cores are judged by the core count, not given here") end;

# Every setting, the given ones (capacity.json's one object, or none) over the defaults, with
# from: each key's source, "capacity.json" or "default".
def capacity_settings:
  (.[0] // {}) as $given
  | capacity_defaults + $given
    + {from: (capacity_defaults | with_entries(.key as $key | .value = (if $given | has($key) then "capacity.json" else "default" end)))};

# The task T<n> a task's branch, <type>/T<n>-<slug> with one of team-open's types, or a ticket
# branch of it, <type>/T<n>-<slug>--NN (team-open --ticket), names; nothing for any other branch.
def task_branch_task:
  capture("^(feat|fix|docs|chore|build|ci|test|refactor|perf|research)/(?<task>T[1-9][0-9]*)-[a-z0-9]+(-[a-z0-9]+)*(--[0-9]{2})?$")
  | .task;

# The worktrees held, from each task's ledger events <tasks> (by_task), the open worktrees <open>
# of the open tasks (open_worktrees over the events of the tasks is_open keeps, each path on this
# machine, ticket worktrees among them), and the registered worktrees <worktrees> of every
# registered project's primary checkout but the checkout itself, each {project, branch,
# worktree}: one {task, project, worktree, half_open} per open worktree, and per registered
# worktree on a task's branch, or a ticket branch of it, whose task has no closed event and no
# open worktree of that project and ticket (null for a task's branch), as half open, by task
# number, then project. The program reads the ledger as bin/lib/reading.sh does (READING_HELD),
# through ledger_read open with this module and stack included, whose lines hold each closed
# task's closed event, but few of its others:
#   ledger_events as $events | ($events | by_task) as $tasks
#   | held_worktrees($tasks; [open_worktrees($events | open_task_events | .[]; $home)]; $worktrees)
def held_worktrees($tasks; $open; $worktrees):
  [$open[] | {task, project, worktree, ticket}] as $open
  | [$open[] | {task, project, worktree, half_open: false}]
    + [$worktrees[] | (.branch | task_branch_task) as $task | .project as $project
      | ((.branch | capture("--(?<n>[0-9]{2})$") | .n) // null) as $ticket
      | select(($tasks[$task] // [] | any(.[]; .event == "closed")) | not)
      | select(any($open[]; .task == $task and .project == $project and .ticket == $ticket) | not)
      | {task: $task, project, worktree, half_open: true}]
  | sort_by((.task[1:] | tonumber), .project, .worktree);

# Whether a reading has the parts every reader reads: its time, its memory's total and others,
# and its CPU's count and others or null.
def well_formed_reading:
  try (type == "object" and (.at | type == "string" and (fromdateiso8601 | type == "number"))
       and (.memory.total | type == "number") and (.memory.others | type == "number")
       and (.cpu == null or ((.cpu.cpus | type == "number") and (.cpu.others | type == "number"))))
  catch false;

# A readings file's lines (an array of strings), as {readings: the well-formed ones, oldest first,
# broken: how many lines are not}; a blank line is neither.
def stored_readings:
  map(select(test("\\S")) | try fromjson catch null | if well_formed_reading then . else null end)
  | {readings: (map(select(. != null)) | sort_by(.at | fromdateiso8601)), broken: (map(select(. == null)) | length)};

# When the earliest of the readings <readings> (stored_readings' readings, oldest first) that holds
# each session was taken, as {<session id>: time (seconds)}.
def first_seen($readings):
  reduce $readings[] as $r ({}; ($r.at | fromdateiso8601) as $at
    | reduce ($r.tasks // [] | .[] | .sessions[]? | .id) as $id (.; .[$id] //= $at));

# What status and admit take from the readings file's lines <lines> (stored_readings'), parsed once:
# {reading (the newest, or null), seen (first_seen's), stacks (whether any holds a running stack),
# cpu (the newest with CPU, or null), stack_cores (of each, {at (seconds), cores (its stacks', 0
# without the figure)}), host (of each with the machine's steal, {at (seconds), seconds, steal,
# busy})}.
def capacity_samples($lines):
  ($lines | stored_readings | .readings) as $stored
  | {reading: ($stored[-1] // null), seen: first_seen($stored), stacks: any($stored[]; .stacks // [] | length > 0),
     cpu: ([$stored[] | select(.cpu != null)][-1] // null),
     stack_cores: [$stored[] | {at: (.at | fromdateiso8601), cores: (.cpu.stacks // 0)}],
     host: [$stored[] | select(.cpu.steal != null)
            | {at: (.at | fromdateiso8601), seconds: .cpu.seconds, steal: .cpu.steal, busy: .cpu.busy}]};

# The gate stacks the stored readings <readings> (stored_readings' readings, oldest first) show
# idle at the time <now> (seconds), for team-stack sweep: when the newest reading is at most 10
# minutes old, each gate stack of it with in_use false, as {name, since}, since the time (its at)
# of the earliest reading of the unbroken run of latest readings that each hold the stack by name,
# as a gate stack with in_use false, each at most 10 minutes after the one before; else []. A
# reading that lacks the stack (Docker did not answer, the stack was stopped) or shows it in use
# breaks the run, and so does a gap of more than 10 minutes with no reading (the heartbeat off,
# the machine asleep), so idleness is never counted across time nothing was read in.
def gate_stacks_idle($readings; $now):
  def idle_in($name): any(.stacks // [] | .[]; .name == $name and .class == "gate" and .in_use == false);
  ($readings | reverse) as $newest_first
  | if $newest_first == [] or ($newest_first[0].at | fromdateiso8601) < $now - 600 then []
    else [$newest_first[0].stacks // [] | .[] | select(.class == "gate" and .in_use == false) | .name] | unique
      | map(. as $name
        | (first(range(0; $newest_first | length) as $i
             | select(($newest_first[$i] | idle_in($name) | not)
                 or ($i > 0 and ($newest_first[$i - 1].at | fromdateiso8601) - ($newest_first[$i].at | fromdateiso8601) > 600))
             | $i)
           // ($newest_first | length)) as $run
        | {name: $name, since: $newest_first[$run - 1].at})
    end;

# <n> rounded to two decimal places.
def hundredths: . * 100 | round / 100;

# The 90th percentile (nearest rank) of the numbers <.>.
def p90: sort | .[(length * 0.9 | ceil) - 1];

# Whether a cgroup path is below the team's slice (agent.slice/agent-team.slice).
def in_team_slice: test("/agent\\.slice/agent-team\\.slice/");

# The processes of a reading's input <in> (machine_reading's), each with team (whether its
# directory is one of the team paths <paths> or below one, or it descends from one that is, or its
# cgroup is below the team's slice, in_team_slice) and busy (its CPU seconds since the snapshot,
# all of them for a process new since or whose count is lower, its pid used again; null with no
# snapshot).
def reading_procs($in; $paths):
  def under: . as $cwd | $cwd != "" and any($paths[]; . as $path | $cwd == $path or ($cwd | startswith($path + "/")));
  ($in.procs | map({key: (.pid | tostring), value: (.ppid | tostring)}) | from_entries) as $parent
  | ($in.procs | map(select(.cwd | under) | {key: (.pid | tostring), value: true}) | from_entries) as $direct
  | [$in.procs[] | ($in.previous.procs[.pid | tostring]) as $then
     | . + {team: (any(limit(64; .pid | tostring | recurse($parent[.] // empty)); $direct[.] // false)
                   or (.cgroup // "" | in_team_slice)),
            busy: (if $in.previous == null then null
                   elif $then != null and .seconds >= $then then .seconds - $then else .seconds end)}];

# The team and gate stacks' CPU in a reading's input <in> (machine_reading's), in cores.
def reading_stacks_cpu($in):
  [$in.stacks.projects // [] | .[] | select(.class == "team" or .class == "gate") | .cpu_percent // 0] | add // 0 | . / 100;

# The machine's steal, busy and idle cores since the snapshot, in a reading's input <in>
# (machine_reading's): all null where the reading or the snapshot has no figure, or the counters
# began again.
def reading_host_cpu($in):
  [("steal", "busy", "idle") as $name | {key: $name, was: $in.previous.procs["cpu." + $name], is: $in.host["cpu." + $name]}]
  | if all(.[]; .was != null and .is != null and .is >= .was)
    then map({key, value: ((.is - .was) / $in.previous.seconds | hundredths)}) else map({key, value: null}) end
  | from_entries;

# A reading of the machine's load, from $in: {at (UTC, YYYY-MM-DDTHH:MM:SSZ), os, total and
# available (memory, in bytes), team_tmpfs (bytes of the team's slice's files in /tmp that no
# process maps, absent as 0), cpus, load ({five, cpus}, the 5-minute load average and the machine's
# cores, or null when unread, kept as given), procs ([{pid, ppid, kib (its memory in KiB:
# its proportional set size on Linux where readable, else its resident set size), seconds
# (cumulative CPU), cwd ("" when unreadable), cgroup ("" when unread), swap (its proportional swap
# in KiB, absent as 0)}]), paths (the team paths), stacks (team-stack ls --json's object, or null
# when Docker did not answer), previous (null, or {seconds: the time since the previous snapshot,
# procs: {"<pid>": its CPU seconds then}})}. The team's processes are those whose directory is a
# team path or below one, every descendant of one, and those in the team's slice; the team's part
# adds the team and gate stacks' memory and CPU, which the others' part, holding the containers'
# processes, is less of.
# memory.team is the team's RAM (the processes' kib and the stacks'), so others is unchanged by
# swap, and memory.team_swap is the team's processes' swap in bytes (a stored reading without it
# reads as 0). memory.team_tmpfs is $in's: no process's kib holds those files, so all of it is in
# others (a stored reading without it reads as 0).
def machine_reading($in):
  reading_procs($in; $in.paths) as $procs
  | [$in.stacks.projects // [] | .[] | select(.class == "team" or .class == "gate")] as $stacks
  | ([$stacks[].memory_bytes // 0] | add // 0) as $stacks_memory
  | reading_stacks_cpu($in) as $stacks_cpu
  | (([$procs[] | select(.team) | .kib * 1024] | add // 0) + $stacks_memory) as $team
  | ([$procs[] | select(.team) | (.swap // 0) * 1024] | add // 0) as $team_swap
  | {at: $in.at, os: $in.os, docker: ($in.stacks != null), load: $in.load,
     memory: {total: $in.total, available: $in.available, team: $team, team_swap: $team_swap,
              team_tmpfs: ($in.team_tmpfs // 0), others: ([$in.total - $in.available - $team, 0] | max)},
     cpu: (if $in.previous == null then null
           else {cpus: $in.cpus, seconds: $in.previous.seconds} + reading_host_cpu($in) + {stacks: ($stacks_cpu | hundredths),
                 team: (([$procs[] | select(.team) | .busy] | add // 0) / $in.previous.seconds + $stacks_cpu | hundredths),
                 others: ([([$procs[] | select(.team | not) | .busy] | add // 0) / $in.previous.seconds - $stacks_cpu, 0] | max
                          | hundredths)}
           end)};

# The task whose slice a cgroup path is in (agent-team-T<n>.slice, which systemd nests under
# agent.slice/agent-team.slice), or null.
def slice_task:
  (capture("/agent\\.slice/agent-team\\.slice/agent-team-(?<task>T[0-9]+)\\.slice(/|$)") | .task) // null;

# A team session's name, T<n>-<role>, or T<n>-<role>-<NN> for ticket NN's builder in its ticket
# worktree, read as {task, role}, or null for any other name.
def team_session_name:
  (strings | capture("^(?<task>T[1-9][0-9]*)-(?<role>[a-z]+)(-[0-9]{2})?$")) // null;

# The live team sessions of $in.sessions (claude agents --json's, as [{id, name, pid}], or null
# when it could not be read), each named as team_session_name reads with its process among
# $in.procs, as {id, task, role, pid}.
def team_sessions($in):
  ($in.procs | map({key: (.pid | tostring), value: true}) | from_entries) as $running
  | [$in.sessions // [] | .[] | (.name | team_session_name) as $named | select($named != null)
     | select($running[.pid | tostring] // false)
     | {id, task: $named.task, role: $named.role, pid}];

# The tasks a reading's input <in> (capacity_reading's) shows work of: those holding a worktree,
# with a live team session, a running team stack, or a process in their slice, by task number.
def reading_tasks($in):
  [$in.held[].task, team_sessions($in)[].task,
   ($in.stacks.projects // [] | .[] | select(.class == "team" and .memory_bytes != null) | .task // empty),
   ($in.procs[] | .cgroup // "" | slice_task // empty)]
  | unique | sort_by(.[1:] | tonumber);

# The scope a live team session (team_sessions') is read by, from <cgroups> ({"<pid>": its cgroup
# path, "" when unread}): the one of its two its process runs in, agent-team-T<n>-<id>.scope or
# agent-team-T<n>-<id>-<pid>.scope (where place puts a session whose first scope still holds
# what an earlier process of it left), agent-team-T<n>-<id>.scope when its cgroup is unread, and
# none (empty) when it runs in neither, so what an old scope holds is never its use.
def session_scope($cgroups):
  "agent-team-\(.task)-\(.id)" as $base
  | ($cgroups[.pid | tostring] // "") as $cgroup
  | ($cgroup | split("/") | last // "") as $unit
  | if $cgroup == "" then "\($base).scope"
    elif $unit == "\($base).scope" or $unit == "\($base)-\(.pid).scope" then $unit
    else empty end;

# Each process's cgroup path of $in.procs, {"<pid>": its cgroup}.
def proc_cgroups($in): $in.procs | map({key: (.pid | tostring), value: (.cgroup // "")}) | from_entries;

# The user manager's units a reading reads on Linux: the team's slice, teamd's service, the lead
# slice, each task's slice, each live team session's scope (session_scope's), and the gate's daemon
# units <gate_units>.
def capacity_units($in):
  proc_cgroups($in) as $cgroups
  | ["agent-team.slice",
   "agent-team-teamd.service",
   "agent-lead.slice",
   (reading_tasks($in)[] | "agent-team-\(.).slice"),
   (team_sessions($in)[] | session_scope($cgroups)),
   $in.gate_units[]];

# A reading of the machine's load with the team's use per task, from $in: machine_reading's input
# and held (the worktrees held, [{task, project, worktree}], each path resolved), sessions (as
# team_sessions reads them), units ({"<unit>": {WorkingSet, Swap, CPUUsageNSec}, each a number or
# null: its cgroup's working set and swap, bin/lib/working-set.awk's, and its CPU}, or null when the
# user manager did not answer or off Linux), gate_units (the gate's daemon units), gate_root
# (~/.no-mistakes), runs (the run table's entries, as runs_list prints them) and prior (the newest
# stored reading, or null).
# The team's CPU (cpu.team) is its slice's: the rise of agent-team.slice's CPUUsageNSec since
# prior's team_cpu_nsec (the whole counter when it fell), plus the team processes outside the slice
# since the snapshot, over the seconds, plus the stacks'; the others' (cpu.others) then leaves out
# every process in the slice. With no snapshot, no counter now or in prior, it is machine_reading's.
# Each process is a task's when its directory is that task's held worktree or below it, or it
# descends from one that is, the nearest one deciding; on Linux one in a task's slice is counted by
# the slice's working set plus swap and CPUUsageNSec instead. A session's use is its scope's on
# Linux (session_scope's, when it has one), else its process tree's (the session and its
# descendants, but each admitted run's team-heavy, by its entry's pid, and what it runs, whose cost
# is the run's). The reading's runs are the table's entries, one each as {id, kind, task, exclusive,
# state, pid, memory, session}: memory the entry's use, 0 unless it is admitted, and session the id
# of the live team session whose process tree holds its pid, or null. A session's runs are the bytes
# of those runs that are its own and not exclusive, its test runs, 0 with none. memory.lead is the
# coordinator's side's use: the process trees of the sessions named coordinator and assistant (what
# a team session or an admitted run holds left to their own items), plus teamd's unit, and
# memory.lead_outside is the part of it that memory.team does not hold: teamd's unit, and any of
# those processes that are not the team's. The gate runs a pipeline while a process works in one of
# its worktrees (gate_root/worktrees/...); its use is its daemon unit's on Linux, else the tree of
# the processes in gate_root. A unit's use is its working set plus its swap (its footprint,
# unit_footprint); one whose working set is null counts as off Linux, by its processes' memory plus
# their swap (proc_kib). Each task's and session's item carries swap (bytes: its unit's swap, a
# task's plus its processes' outside the slice, else its processes' swap), memory including it. A
# gate stack is in use (in_use) while a process works in its worktree, the gate run's (with no
# worktree label, while the gate runs a pipeline); a team stack's in_use is null.
def capacity_reading($in):
  def gib_bytes: . * 1024;
  def under($path): . as $cwd | $cwd != "" and ($cwd == $path or ($cwd | startswith($path + "/")));
  def unit($name): ($in.units // {})[$name] // {};
  def proc_kib: .kib + (.swap // 0);
  def procs_swap: [.[] | (.swap // 0)] | add // 0 | gib_bytes;
  def unit_footprint: if .WorkingSet != null then .WorkingSet + (.Swap // 0) else null end;
  machine_reading($in) as $base
  | proc_cgroups($in) as $cgroups
  | ($in.held | sort_by(-(.worktree | length))) as $held
  | ($in.procs | map({key: (.pid | tostring), value: (.ppid | tostring)}) | from_entries) as $parent
  | ($in.procs | map({key: (.ppid | tostring), value: (.pid | tostring)}) | group_by(.key)
     | map({key: .[0].key, value: map(.value)}) | from_entries) as $kids
  | ($in.procs | map(.cwd as $cwd | {key: (.pid | tostring),
       value: (first($held[] | .worktree as $wt | select($cwd | under($wt)) | .task) // null)}) | from_entries) as $dir_task
  | ($in.procs | map(select(.cwd | under($in.gate_root)) | {key: (.pid | tostring), value: true}) | from_entries) as $gate_direct
  | (reading_procs($in; $in.paths)
     | map(. + {task: (first(limit(64; .pid | tostring | recurse($parent[.] // empty)) | $dir_task[.] // empty) // null),
                slice: (.cgroup // "" | slice_task),
                in_team: (.cgroup // "" | in_team_slice),
                gate: any(limit(64; .pid | tostring | recurse($parent[.] // empty)); $gate_direct[.] // false)})) as $procs
  | ($procs | map({key: (.pid | tostring), value: .}) | from_entries) as $by_pid
  | ($in.previous != null) as $timed
  | (if $timed then $in.previous.seconds else null end) as $seconds
  | ($in.prior.tasks // [] | map({key: .task, value: .cpu_nsec}) | from_entries) as $prior_nsec
  | ($in.prior.systemd == true) as $prior_read
  | unit("agent-team.slice").CPUUsageNSec as $team_nsec
  | (if $timed and ($team_nsec | type) == "number" and ($in.prior.team_cpu_nsec | type) == "number" then
       ($team_nsec - $in.prior.team_cpu_nsec) as $delta
       | reading_stacks_cpu($in) as $stacks_cpu
       | $base.cpu
         + {team: (((if $delta < 0 then $team_nsec else $delta end) / 1e9
                    + ([$procs[] | select(.team and (.in_team | not)) | .busy] | add // 0)) / $seconds + $stacks_cpu | hundredths),
            others: ([([$procs[] | select(.team | not) | .busy] | add // 0) / $seconds - $stacks_cpu, 0] | max
                     | hundredths)}
     else $base.cpu end) as $cpu
  | ($in.runs | map(select(.state == "admitted") | {key: (.pid | tostring), value: true}) | from_entries) as $run_pids
  | (team_sessions($in) | map({key: (.pid | tostring), value: .id}) | from_entries) as $holder
  # The coordinator's side: the coordinator's and the assistant's process trees, what a team session
  # or an admitted run holds left to their own items, and teamd's unit.
  | ([$in.sessions // [] | .[] | select(.name | IN("coordinator", "assistant")) | .pid | tostring
      | limit(4096; recurse($kids[.] // [] | .[] | select($run_pids[.] or $holder[.] | not)))]
     | unique | [.[] | $by_pid[.] // empty]) as $lead_procs
  | (def bytes: [.[] | proc_kib] | add // 0 | gib_bytes;
     (unit("agent-team-teamd.service") | unit_footprint // 0) as $teamd
     | {lead: (($lead_procs | bytes) + $teamd),
        lead_outside: (($lead_procs | map(select(.team | not)) | bytes) + $teamd)}) as $lead
  | [$in.runs[]
     | {id, kind, task, exclusive, state, pid, memory: (if .state == "admitted" then .use else 0 end),
        session: (first(limit(4096; .pid | tostring | recurse($parent[.] // empty)) | $holder[.] // empty) // null)}]
    as $runs
  | [team_sessions($in)[]
     | .id as $id
     | [limit(4096; .pid | tostring | recurse($kids[.] // [] | .[] | select($run_pids[.] | not)))] as $tree
     | ([$tree[] | $by_pid[.] | if . == null then 0 else proc_kib end] | add | gib_bytes) as $tree_memory
     | ([$tree[] | $by_pid[.] | if . == null then 0 else .swap // 0 end] | add | gib_bytes) as $tree_swap
     | ([$tree[] | $by_pid[.].seconds // 0] | add) as $tree_seconds
     | (first(session_scope($cgroups) | unit(.)) // {}) as $scope
     | {id, task, role, memory: (($scope | unit_footprint) // $tree_memory), swap: (if $scope.WorkingSet != null then $scope.Swap // 0 else $tree_swap end),
        cpu_seconds: (if $scope.CPUUsageNSec != null then $scope.CPUUsageNSec / 1e9 else $tree_seconds end | hundredths),
        runs: ([$runs[] | select(.session == $id and (.exclusive | not)) | .memory] | add // 0),
        busy: ([$tree[] | $by_pid[.].busy // 0] | add // 0), scoped: ($scope.CPUUsageNSec != null)}]
    as $sessions
  | [$in.stacks.projects // [] | .[] | select((.class == "team" or .class == "gate") and .memory_bytes != null)
     | .worktree as $wt
     | {name, class, task, project: (if .class == "team" then first($in.held[] | select(.worktree == $wt) | .project) // null else null end),
        worktree: $wt, kind, memory: .memory_bytes, cpu: ((.cpu_percent // 0) / 100), limits: .memory_limit_bytes,
        in_use: (if .class != "gate" then null
                 elif ($wt // "") == "" then any($procs[]; .cwd | under($in.gate_root + "/worktrees"))
                 else any($procs[]; .cwd | under($wt)) end)}]
    as $stacks
  | [reading_tasks($in)[] as $task
     | unit("agent-team-\($task).slice") as $slice
     | [$procs[] | select(.task == $task and (.in_team | not))] as $outside
     | [$procs[] | select(.task == $task or .slice == $task)] as $all
     | [$procs[] | select(.slice == $task)] as $inside
     | [$stacks[] | select(.class == "team" and .task == $task)] as $mine
     | ([$mine[].memory] | add // 0) as $stacks_memory
     | ([$mine[].cpu] | add // 0) as $stacks_cpu
     | {task: $task,
        swap: (if $slice.WorkingSet != null then ($slice.Swap // 0) + ($outside | procs_swap) else $all | procs_swap end),
        memory: ((if $slice.WorkingSet != null then ($slice | unit_footprint) + ([$outside[] | proc_kib] | add // 0 | gib_bytes)
                  else [$all[] | proc_kib] | add // 0 | gib_bytes end) + $stacks_memory),
        cpu: (if $timed | not then null
              else ((if $slice.CPUUsageNSec != null and $prior_read then
                       ($slice.CPUUsageNSec - ($prior_nsec[$task] // 0)) as $delta
                       | (if $delta < 0 then $slice.CPUUsageNSec else $delta end) / 1e9
                       + ([$outside[].busy] | add // 0)
                     else [$all[].busy] | add // 0 end) / $seconds + $stacks_cpu | hundredths)
              end),
        cpu_nsec: $slice.CPUUsageNSec,
        sessions: [$sessions[] | select(.task == $task) | del(.task, .busy, .scoped)],
        stacks: [$mine[] | {name, memory, cpu: (.cpu | hundredths)}]}]
    as $tasks
  | (first($in.gate_units[] | unit(.) | select(.WorkingSet != null)) // {}) as $daemon
  | [$procs[] | select(.gate)] as $gate_procs
  # What the allowance counts between two looks besides the workers' slice (spec decision 2), and on
  # macOS besides the runs, which capacity_allowance takes from the run table and their cost lines,
  # by the key each keeps in its record: cgroups, the control group path of each other counter
  # (teamd's unit, the lead slice once there is one, and each team or gate container, from its
  # processes); procs, the CPU seconds of each process of the coordinator's and assistant's trees
  # that none of those counters or the team's slice holds (on macOS, which has no counters, of
  # teamd's tree and of every team or gate process outside runs too); in_runs, those of each process
  # inside a macOS run, which the run is charged for, so that one that outlives it counts from
  # there; worker_procs, procs' keys of the team or gate processes, which are no part of the
  # coordinator's side; and cores, the containers' CPU as Docker gives it, which macOS counts for
  # the time since the last look. What Docker or systemd did not answer for is kept from the reading
  # before, and with no session list, one without the coordinator (as a daemon just restarting
  # gives), or no pid of teamd's, each process of the coordinator's side counted before is counted
  # on while it lives, so that nothing counts whole twice.
  | ($in.os == "linux") as $linux
  | ($in.prior_counted // {}) as $before
  | def kept($prefix): ($before.cgroups // {}) | with_entries(select(.key | startswith($prefix)));
    def trees: [.[] | tostring | limit(4096; recurse($kids[.] // [] | .[] | select($holder[.] | not)))] | unique;
    (if $linux | not then null elif $in.units == null then $before.cgroups.lead
     else unit("agent-lead.slice").ControlGroup // "" | if . == "" then null else . end
     end) as $lead_path
  | (if $linux | not then {} elif $in.units == null then kept("teamd")
     else unit("agent-team-teamd.service").ControlGroup // "" | if . == "" then {} else {teamd: .} end
     end
     # teamd in the lead slice is counted by that slice's counter.
     | if $lead_path == null then . else with_entries(select(.value | under($lead_path) | not)) end)
    as $teamd_group
  | [$teamd_group.teamd, $lead_path | select(. != null)] as $counted_paths
  | (if $in.stacks == null then kept("container:")
     else [$in.stacks.projects // [] | .[] | select(.class == "team" or .class == "gate") | .pids // [] | .[]
           | $cgroups[tostring] // empty | select(. != "" and (in_team_slice | not))
           | {key: "container:\(.)", value: .}] | from_entries
     end) as $containers
  | (if $linux then {}
     else [$in.runs[] | select(.state == "admitted") | .pid] | trees | map({key: ., value: true}) | from_entries
     end) as $in_runs
  | ((any($in.sessions // [] | .[]; .name == "coordinator") | not)
     or (($linux | not) and $in.teamd_pid == null)) as $unanswered
  | ([$in.sessions // [] | .[] | select(.name | IN("coordinator", "assistant")) | .pid]
     + [if $linux then empty else $in.teamd_pid // empty end]
     + if $unanswered then
         [$before.procs // {} | keys[] | select(IN($before.worker_procs // [] | .[]) | not)
          | ltrimstr("proc:")]
       else [] end
     | trees | map(select($in_runs[.] | not))) as $side
  | ([$side[] | $by_pid[.] // empty
      | (.cgroup // "") as $group
      | select((.in_team or any($counted_paths[]; . as $path | $group | under($path))) | not)
      | {key: "proc:\(.pid)", value: .seconds}] | from_entries) as $side_seconds
  | (if $linux then {}
     else [$procs[] | select((.team or .gate) and ($in_runs[.pid | tostring] | not))
           | {key: "proc:\(.pid)", value: .seconds}] | from_entries
     end) as $worker_seconds
  | ([$in_runs | keys[] | $by_pid[.] // empty | {key: "proc:\(.pid)", value: .seconds}] | from_entries) as $run_seconds
  # The counters of the coordinator's side on Linux, in nanoseconds, for the next reading's steady
  # use: teamd's unit, the lead slice, and the gate's daemon where it is in that slice, which the
  # slice's counter then holds.
  | (if $linux | not then null else
       {teamd: (if $teamd_group.teamd == null then null else unit("agent-team-teamd.service").CPUUsageNSec end),
        lead: (if $lead_path == null then null else unit("agent-lead.slice").CPUUsageNSec end),
        gate: (if $lead_path == null then null else
                 [$in.gate_units[] | unit(.) | select(.ControlGroup // "" | under($lead_path)) | .CPUUsageNSec | numbers]
                 | if . == [] then null else add end
               end)}
     end) as $side_nsec
  # The team's steady use since the reading before, in cores, by part (spec decision 11): everything
  # but heavy work. A run's processes are no part of a session's tree and the gate's daemon is left
  # out of each part, so neither is taken off again.
  | (if $timed | not then null else
       ([$in.prior.tasks // [] | .[].sessions // [] | .[] | {key: .id, value: .cpu_seconds}] | from_entries) as $was
       | def rose($key):
           $side_nsec[$key] as $is | $in.prior.side_nsec[$key] as $then
           | if ($is | type) != "number" or ($then | type) != "number" then 0
             else (if $is < $then then $is else $is - $then end) / 1e9 end;
         def outside: [.[] | select(.gate | not)
                       | select((.cgroup // "") as $group | any($counted_paths[]; . as $path | $group | under($path)) | not)
                       | .busy] | add // 0;
         {sessions: (([$sessions[] | $was[.id] as $then
                       | if .scoped and $then != null then
                           (if .cpu_seconds < $then then .cpu_seconds else .cpu_seconds - $then end)
                         else .busy end] | add // 0) / $seconds | hundredths),
          containers: (reading_stacks_cpu($in) | hundredths),
          coordinator: ((if $linux then
                           rose("teamd") + ([rose("lead") - rose("gate"), 0] | max) + ($lead_procs | outside)
                         else
                           [$side[], ($lead_procs[].pid | tostring)] | unique
                           | [.[] | select($in_runs[.] | not) | $by_pid[.] // empty | select(.gate | not) | .busy] | add // 0
                         end) / $seconds | hundredths)}
     end) as $steady
  | ($base | .memory += $lead)
    + {cpu: (if $cpu == null or $steady == null then $cpu else $cpu + {steady: $steady} end),
       team_cpu_nsec: $team_nsec,
       side_nsec: $side_nsec,
       systemd: (if $in.os == "linux" then $in.units != null else null end),
       sessions: ($in.sessions != null),
       counted: {os: $in.os, cgroups: ($teamd_group + $containers + (if $lead_path == null then {} else {lead: $lead_path} end)),
                 procs: ($side_seconds + $worker_seconds),
                 in_runs: $run_seconds,
                 worker_procs: (($worker_seconds | keys) - ($side_seconds | keys)),
                 cores: (if $linux then 0 elif $in.stacks == null then $before.cores // 0
                         else reading_stacks_cpu($in) end)},
       tasks: $tasks,
       stacks: [$stacks[] | .cpu |= hundredths],
       runs: $runs,
       gate: {running: any($procs[]; .cwd | under($in.gate_root + "/worktrees")),
              memory: (($daemon | unit_footprint) // ([$gate_procs[] | proc_kib] | add // 0 | gib_bytes)),
              cpu_seconds: (if $daemon.CPUUsageNSec != null then $daemon.CPUUsageNSec / 1e9
                            else [$gate_procs[].seconds] | add // 0 end | hundredths)}};

# What the readings keep of what they saw running (capacity/live.json) and the cost lines of what
# ended, from the kept state <live> (null with none) and the new reading <r> (capacity_reading's),
# as {live, costs}. Kept: each live session by id ({kind: "session:<role>", task, first, last,
# peak, sum, n, cpu_seconds, measure}), each running stack of a registered project by name ({kind:
# "stack:<project>", first, last, peak, cpu_seconds, its CPU summed over the readings that saw it 15
# minutes apart at most}), the gate while it runs a pipeline ({first, last, peak, cpu_first,
# cpu_seconds, measure}) and each project's stack limits as last seen running (limits). A peak is
# the highest use the readings saw, a session's and the gate's in the footprint, the working set
# plus the swap (measure: "footprint"; one kept with measure "working_set", from before swap was
# counted, keeps its peak, which this reading's footprint raises, and one kept with no measure, from
# before the working set, starts again at this reading's use). A session's use, for its peak and
# its average, is its memory plus its runs, so its test runs are in its cost and a heavy run is not;
# sum adds up the use each reading saw and n counts those readings, both from this reading for one
# kept without them. A session the session list no longer has, a stack Docker no longer runs and a
# gate no longer running a pipeline end, each one cost line {at, kind, peak_bytes, cpu_seconds,
# seconds, measure}, and mean_bytes, sum / n rounded, for a session that has them; seconds from the
# first reading that saw it to the last, measure "docker" for a stack (docker stats' use) and
# "footprint" for the rest; a session's line also has session, the id it was kept under, and task,
# the task the readings placed it in, so its peak joins its launch; what a reading could not read
# (the session list, Docker) ends nothing.
def capacity_track($live; $r):
  ($live // {}) as $live
  | $r.at as $at | ($at | fromdateiso8601) as $now
  | def span: (.last | fromdateiso8601) - (.first | fromdateiso8601);
    def cost($kind): {at: $at, kind: $kind, peak_bytes: .peak, cpu_seconds: (.cpu_seconds | hundredths), seconds: span,
                      measure: (if $kind | startswith("stack:") then "docker" else "footprint" end)}
                     + (if .n == null then {} else {mean_bytes: (.sum / .n | round)} end);
    def peak_seen: if .measure == "working_set" or .measure == "footprint" then .peak else 0 end;
  ($live.sessions // {}) as $was_sessions
  | ([$r.tasks[] | .task as $task | .sessions[] | ($was_sessions[.id] // null) as $was
      | (.memory + (.runs // 0)) as $use
      | {key: .id, value: {kind: "session:\(.role)", task: $task, first: ($was.first // $at), last: $at,
                           peak: ([($was // {} | peak_seen), $use] | max), sum: (($was.sum // 0) + $use), n: (($was.n // 0) + 1),
                           cpu_seconds: ([$was.cpu_seconds // 0, .cpu_seconds] | max), measure: "footprint"}}]
     | from_entries) as $sessions
  | ($was_sessions | with_entries(.key as $k | select($sessions | has($k) | not))) as $gone_sessions
  | ($live.stacks // {}) as $was_stacks
  | ([$r.stacks[] | select(.project != null) | ($was_stacks[.name] // null) as $was
      | {key: .name, value: {kind: "stack:\(.project)", first: ($was.first // $at), last: $at,
                             peak: ([$was.peak // 0, .memory] | max),
                             cpu_seconds: (($was.cpu_seconds // 0)
                               + (if $was == null then 0
                                  else ($now - ($was.last | fromdateiso8601)) as $gap
                                  | if $gap > 0 and $gap <= 900 then .cpu * $gap else 0 end end))}}]
     | from_entries) as $stacks
  | ($was_stacks | with_entries(.key as $k | select($stacks | has($k) | not))) as $gone_stacks
  | ($live.gate // null) as $was_gate
  | (if $r.gate.running then
       {first: ($was_gate.first // $at), last: $at, peak: ([($was_gate // {} | peak_seen), $r.gate.memory] | max),
        cpu_first: ($was_gate.cpu_first // $r.gate.cpu_seconds), cpu_seconds: $r.gate.cpu_seconds, measure: "footprint"}
     else null end) as $gate
  | {live: {sessions: (if $r.sessions then $sessions else $was_sessions + $sessions end),
            stacks: (if $r.docker then $stacks else $was_stacks + $stacks end),
            gate: $gate,
            limits: (($live.limits // {}) + ([$r.stacks[] | select(.project != null and .limits != null)
                                              | {key: .project, value: .limits}] | from_entries))},
     costs: ((if $r.sessions then [$gone_sessions | to_entries[] | .key as $id | .value | cost(.kind) + {session: $id, task}]
              else [] end)
             + (if $r.docker then [$gone_stacks[] | cost(.kind)] else [] end)
             + (if $was_gate != null and ($r.gate.running | not) then
                  [$was_gate | .cpu_seconds = ([.cpu_seconds - .cpu_first, 0] | max) | cost("gate")]
                else [] end))};

# What a cost line is to the estimates: for a session's, "sample" when it has its average use
# (mean_bytes), else null (the line is never read, so no old peak bounds a role). For any other kind
# it is what its peak is: "sample" when it is in its kind's measure (a stack's "docker", docker
# stats' use, which never counted page cache, so a stack's line from before, with no measure, is one
# too; every other kind's "footprint", its working set plus its swap, or "working_set", from before
# swap was counted, which understates a footprint only by the swap it missed, which the next 20
# peaks correct), "before" for another kind's line with no measure, from before the working set,
# whose peak counts page cache and so only bounds the same work's working set from above, else null
# (the line is never read).
def cost_class:
  if .kind | startswith("session:") then (if .mean_bytes | type == "number" then "sample" else null end)
  elif .kind | startswith("stack:") then (if .measure == null or .measure == "docker" then "sample" else null end)
  elif .measure == "footprint" or .measure == "working_set" then "sample"
  elif .measure == null then "before"
  else null end;

# Whether a cost line has the parts the estimates read and a class (cost_class).
def well_formed_cost:
  try (type == "object" and (.kind | type == "string") and (.peak_bytes | type == "number") and cost_class != null)
  catch false;

# <bytes> as GiB with one decimal place.
def gib: "\(. / 1073741824 | one_decimal) GiB";

# A run kind's cores until its cost lines teach them: test_cores or heavy_cores, and 0 for a kind
# that is no run's.
def seed_cores($s; $kind):
  if $kind | startswith("test:") then $s.test_cores
  elif $kind | startswith("heavy:") then $s.heavy_cores
  else 0 end;

# A run kind's hold of the allowance until its cost lines teach it, in core-hours; 0 for a kind
# that is no run's.
def seed_hold($kind):
  if $kind | startswith("test:") then 0.02
  elif $kind | startswith("heavy:") then 0.15
  else 0 end;

# The hold of a waiter or a live run <.>, with <of> core-hours of allowance in force: its kind's,
# from <costs> (capacity_costs' array), at most half of <of>, so every kind can start.
def run_hold($costs; $of):
  .kind as $kind
  | [(first($costs[] | select(.kind == $kind) | .hold // empty) // seed_hold($kind)), $of / 2] | min;

# The core-hours of allowance that the holds of the live runs of the entries <.> have not used yet.
def runs_held($costs; $of):
  [.[] | select(.state == "admitted")
   | [0, run_hold($costs; $of) - (.cpu_seconds // 0) / 3600] | max] | add // 0;

# The estimate of each kind of work, from $in: {settings (capacity_settings), costs (the cost lines,
# oldest first), roles (the worker roles), stack_projects (the registered projects with a stack
# block), limits (live.json's limits)}: [{kind, estimate_bytes (null with no seed), source
# ("learned", "seed", "before" or "none"), samples (how many it has), range ({min, max} of the last
# 20 samples, or null), says, recent_test (true, on a test kind of the last 20 test cost lines
# only), recent_heavy (true, likewise, on a heavy kind of the last 20 heavy cost lines)}], the
# sessions by role, the stacks by project, the gate, then every other kind the costs have. A test or
# heavy kind also has cores and cores_source: a line's cores are its cpu_seconds over its seconds,
# taken as 1 when under, and from 5 lines with a number of both on they are the 90th percentile
# (nearest rank) of the last 20, never under 0.5 ("learned"); else seed_cores ("seed"). Its hold, in
# core-hours of allowance, is from 5 lines with a number of cpu_seconds on the 90th percentile of
# the last 20, else seed_hold. A sample (cost_class "sample") is a session line's average use
# (mean_bytes) and any other line's peak. From 5 samples it is the 90th percentile (nearest rank) of
# the last 20 plus 10%; else the seed:
# session_gib, heavy_gib, test_gib or gate_gib, and for a stack the sum of its services' mem_limits
# as last seen running; but when the kind's lines from before the working set (cost_class "before")
# are 5 or more and give, the same way, less than the seed (or there is none), that ("before"),
# since their peaks count page cache and so bound the work's working set from above.
def capacity_costs($in):
  $in.settings as $s
  | ([$in.costs[].kind | select(startswith("test:"))][-20:]) as $recent
  | ([$in.costs[].kind | select(startswith("heavy:"))][-20:]) as $recent_heavy
  | (["session:" + $in.roles[]] + ["stack:" + $in.stack_projects[]] + ["gate"]) as $known
  | ($known + ([$in.costs[].kind] | unique | map(select(. as $k | $known | index($k) | not)))) as $kinds
  | def seed($kind):
      def setting($key): {bytes: ($s[$key] * 1073741824 | round),
                          says: "the seed: \($key) \($s[$key]) GiB\(if $s.from[$key] == "default" then ", its default" else " in capacity.json" end)"};
      if $kind | startswith("session:") then setting("session_gib")
      elif $kind | startswith("heavy:") then setting("heavy_gib")
      elif $kind | startswith("test:") then setting("test_gib")
      elif $kind == "gate" then setting("gate_gib")
      elif $kind | startswith("stack:") then
        ($in.limits[$kind[6:]] // null) as $limits
        | if $limits == null then {bytes: null, says: "no seed: no stack of it seen running yet"}
          else {bytes: $limits, says: "the seed: its services' mem_limits, \($limits | gib) as last seen running"} end
      else {bytes: null, says: "no seed"} end;
    def learned: .[-20:] | {bytes: (p90 * 1.1 | round), min: min, max: max};
    def samples_text($n): if $n > 20 then "the last 20 of \($n)" else "\($n)" end;
    def run_cores($kind):
      ([$in.costs[] | select(.kind == $kind and (.cpu_seconds | type) == "number" and (.seconds | type) == "number")
        | .cpu_seconds / ([.seconds, 1] | max)][-20:]) as $lines
      | if ($lines | length) < 5 then {cores: seed_cores($s; $kind), cores_source: "seed"}
        else {cores: ([0.5, ($lines | p90)] | max | hundredths), cores_source: "learned"} end;
    def learned_hold($kind):
      ([$in.costs[] | select(.kind == $kind) | .cpu_seconds | numbers][-20:]) as $used
      | {hold: (if ($used | length) < 5 then seed_hold($kind)
                else ($used | p90) / 3600 * 10000 | round / 10000 end)};
  [$kinds[] as $kind
   | ($kind | startswith("session:")) as $session
   | [$in.costs[] | select(.kind == $kind)
      | {class: cost_class, bytes: (if $session then .mean_bytes else .peak_bytes end)}] as $lines
   | [$lines[] | select(.class == "sample") | .bytes] as $all
   | [$lines[] | select(.class == "before") | .bytes] as $before
   | $all[-20:] as $last
   | ($all | length) as $n
   | (if $last == [] then null else {min: ($last | min), max: ($last | max)} end) as $range
   | if $n >= 5 then
       ($all | learned) as $l
       | {kind: $kind, estimate_bytes: $l.bytes, source: "learned", samples: $n, range: $range,
          says: ("learned from \(samples_text($n)) \(if $session then "sessions' average use" else "samples" end),"
                 + " \($l.min | gib) to \($l.max | gib)")}
     else seed($kind) as $seed
       | (if $session then "session" else "sample" end) as $one
       | (if $n == 0 then "" else " (\($n) \($one)\(if $n == 1 then "" else "s" end) of 5)" end) as $count
       | (if ($before | length) >= 5 then $before | learned else null end) as $b
       | if $b != null and ($seed.bytes == null or $b.bytes < $seed.bytes) then
           {kind: $kind, estimate_bytes: $b.bytes, source: "before", samples: $n, range: $range,
            says: ((if $seed.bytes == null then "" else "the lower of the seed (\($seed.says | ltrimstr("the seed: "))) and " end)
                   + "\(samples_text($before | length)) samples from before the working set, \($b.min | gib) to \($b.max | gib),"
                   + " which count page cache" + $count)}
         else
           {kind: $kind, estimate_bytes: $seed.bytes, source: (if $seed.bytes == null then "none" else "seed" end),
            samples: $n, range: $range, says: ($seed.says + $count)}
         end
     end
   | if $kind | test("^(test|heavy):") then . + run_cores($kind) + learned_hold($kind) else . end
   | if $recent | index($kind) != null then . + {recent_test: true} else . end
   | if $recent_heavy | index($kind) != null then . + {recent_heavy: true} else . end];

# team-capacity costs's lines from capacity_costs's array.
def costs_text:
  .[] | "\(.kind): \(if .estimate_bytes == null then "no estimate" else .estimate_bytes | gib end), \(.says)";

# A reading's time, as HH:MM in the zone of the jq process's TZ: the machine's, for team-level
# tick's logged line.
def capacity_time: .at | fromdateiso8601 | strflocaltime("%H:%M");

# " UTC" when the caller, which sets TZ to Daniel's zone (bin/lib/team.sh's daniel_zone) for the
# status texts below, could not read it and sets DANIEL_ZONE_FALLBACK; else nothing.
def capacity_zone_mark: if ($ENV.DANIEL_ZONE_FALLBACK // "") != "" then " UTC" else "" end;

# A reading's time as the status texts show it: HH:MM in the zone of the jq process's TZ, Daniel's.
def capacity_clock: capacity_time + capacity_zone_mark;

# <cores> with two decimal places at most, and its noun.
def cores_text: "\(.) core\(if . == 1 then "" else "s" end)";

# Whether the load <load> on <cpus> cores is at or above <figure> per core, unrounded; the margin
# keeps a load exactly at a figure that binary floats cannot hold (4.8 on 12 at 0.4) full.
def cores_full($load; $cpus; $figure): $load / $cpus >= $figure - 1e-9;

# The share of its cores the machine stood idle over the time a stored reading covers, by the
# kernel's own idle time, which time the host withheld is no part of; null when the reading has no
# figure (macOS, the first reading after a boot).
def idle_share: try (.cpu.idle / .cpu.cpus) catch null;

# Whether that idle share <.> leaves a load at the figure to fill the machine: under a tenth, or no
# figure, when the load decides alone.
def machine_busy: . == null or . < 0.1;

# Since when the machine's cores have been full at <figure> per core: the time (its at) of the
# earliest reading of the unbroken run of latest readings (<readings>, oldest first) whose load is
# at or above it on that reading's cores and whose idle share is machine_busy, each at most 15
# minutes before the one after it and the newest at most 15 minutes before <now> (seconds), so time
# nobody read is never counted; null when there is none. A reading with no load is not full. One
# stamped over 60 seconds ahead of <now> (the clock put back since) is stale, as take_reading says,
# and left out.
def load_full_since($figure; $readings; $now):
  def full: try (cores_full(.load.five; .load.cpus; $figure) and (idle_share | machine_busy)) catch false;
  ([$readings[] | select((.at | fromdateiso8601) <= $now + 60)] | reverse) as $newest_first
  | (first(range(0; $newest_first | length) as $i
       | (if $i == 0 then $now else $newest_first[$i - 1].at | fromdateiso8601 end) as $after
       | select(($newest_first[$i] | full | not) or $after - ($newest_first[$i].at | fromdateiso8601) > 900)
       | $i)
     // ($newest_first | length)) as $run
  | if $run == 0 then null else $newest_first[$run - 1].at end;

# The idle share of the newest of <readings> at most 15 minutes before <now>, or null.
def idle_now($readings; $now):
  [$readings[] | select((.at | fromdateiso8601) | . <= $now + 60 and $now - . <= 900)][-1] | idle_share;

# " since 22:19" after "full", from cpu_load's object, in the zone capacity_clock reads; "" with no
# since.
def since_words: if .since == null then "" else " since \({at: .since} | capacity_clock)" end;

# How long <$short> core-hours take to refill at <$cores> cores a time, as "about 4 minutes".
def refill_time($short; $cores):
  ([1, ($short / $cores * 60 - 0.001 | ceil)] | max) as $min
  | "about \($min) minute\(if $min == 1 then "" else "s" end)";

# The load, and whether new work waits for CPU, the one judge of both: from the settings <settings>
# (capacity_settings), the 5-minute load average <load> (a number, or the reason it could not be
# read, a string), the machine's cores <cpus> (null when unread), the team's own limit in cores
# <limit> (team_limit's; null when not asked), why a new session waits for the team's own sake
# <wait> (team_waits'; null when it does not or for what asks nothing of the team), the stored
# readings <readings> (stored_readings' .readings) and the time <now> (seconds): {load, cpus,
# per_core, figure (load_per_core), full (new work waits: the machine's cores are full, the
# unrounded load per core at or above the figure and the idle share machine_busy, or <wait> says
# so), why ("machine", else <wait>'s, null while not full), comes (what makes room, or null), queued
# (a high load on a machine whose cores are not full, the words for it; else null), since
# (load_full_since's while the machine is full, else <wait>'s), error (the load's reason, else
# null), open (while why is "team", the task sessions in the newest reading), says}. says names the
# time in the zone of the jq process's TZ, Daniel's (capacity_clock).
def cpu_load($settings; $load; $cpus; $limit; $wait; $readings; $now):
  $settings.load_per_core as $figure
  | (if ($load | type) == "number" then $load / $cpus else null end) as $per_core
  | ($per_core != null and cores_full($load; $cpus; $figure)) as $high
  | idle_now($readings; $now) as $idle
  | ($high and ($idle | machine_busy)) as $full
  # A full machine never reads as a tenth idle, however near it was.
  | (if $idle == null then null else $idle * 100 | round | [., if $full then 9 else 100 end] | min end) as $percent
  | {load: (if $per_core == null then null else $load | hundredths end), cpus: $cpus,
     per_core: (if $per_core == null then null else $per_core | hundredths end), figure: $figure,
     full: ($full or $wait != null),
     why: (if $full then "machine" else $wait.why end),
     comes: (if $full then "room comes when the running work eases" else $wait.comes end),
     queued: (if $high and ($full | not) then
                "the team is at its own limit of \($limit | hundredths | cores_text), its work queues there; "
                + "the machine is \($percent)% idle"
              else null end),
     since: (if $full then load_full_since($figure; $readings; $now) else $wait.since end),
     error: (if $per_core == null then $load else null end)}
  | . + (if .why == "team" then {open: $wait.open} else {} end)
  | . + {says: (if .why == "team" or .why == "allowance" then $wait.says
                elif .error != null then "the load average could not be read (\(.error)), so memory alone decides"
                else "load \(.load) on \(.cpus | cores_text) over 5 minutes, \(.per_core) per core" as $read
                  | (if $percent == null then "" else ", \($percent)% idle" end) as $spare
                  | if .why == "machine" then "the machine's cores are full\(since_words): \($read)\($spare), and new work waits at \(.figure) or more"
                    elif .queued != null then "\($read); \(.queued)"
                    else "\($read); new work waits at \(.figure) or more" end
                end)};

# team-capacity status's lines from its team-capacity/1 object with its cpu_load: what the other
# programs and the team use at the newest reading, the load now, then each task's use, its
# sessions and its stacks, and the gate while it runs a pipeline.
def capacity_status_text:
  # A part's swap, said after its memory only when it is at least 0.05 GiB (what gib prints as 0.1).
  def in_swap: if . != null and . >= 0.05 * 1073741824 then " (\(. | gib) in swap)" else "" end;
  .reading as $r
  | (.machine // "this machine") as $machine
  | (if $r == null then "\($machine): no reading of the machine's load yet"
    else
      "\($machine) at \($r | capacity_clock): other programs use \($r.memory.others | gib) of \($r.memory.total | gib)"
        + (if $r.cpu == null then "" else " and \($r.cpu.others) of \($r.cpu.cpus | cores_text)" end)
        + "; the team \($r.memory.team + ($r.memory.team_swap // 0) | gib) (\($r.memory.team_swap // 0 | gib) in swap)" + (if $r.cpu == null then "" else " and \($r.cpu.team | cores_text)" end)
        + (if .stale then " (the newest reading, over 15 minutes old)" else "" end)
    end),
    "cpu: \(.cpu_load.says)",
    (select(.settings.memory_gib != null and .room.budget_bytes != null)
     | "memory: \(.reserved.bytes | gib) reserved of a budget of \(.room.budget_bytes | gib)"),
    (.cores
     | "cores: runs hold \(.held) of \(.limit), \(.free) free; the limit is \(.overbook) times a base of \(.base); "
       + "the workers have \(.workers), from "
       + if has("ceiling") then
           "a limit of \(.budget) (\(if .ceiling then "the ceiling" elif .limited != null then "the base, while the host limits this machine" else "the base, since the allowance is spent" end))"
           + " less containers at \(.stacks) and the coordinator's side at \(.side)"
         else "a budget of \(.budget) and stacks at \(.stacks)" end),
    (.settings.base_cores as $base | .allowance // empty
     | "allowance: \(.left * 10 | round / 10) of \(.of * 10 | round / 10) core-hours left above a base of \($base | cores_text)"
       + (if .unread == [] then ""
          else "; could not read the counters of "
            + (.unread | map(sub("^container:.*/"; "container ") | sub("(?<h>[0-9a-f]{12})[0-9a-f]+"; .h)) | join(", "))
          end)),
    ($r.tasks // [] | .[]
       | "  \(.task): \(.memory | gib)\(.swap | in_swap)" + (if .cpu == null then "" else ", \(.cpu | cores_text)" end)
         + ([(.sessions[] | "\(.role) \(.id) \(.memory | gib)\(.swap | in_swap)"), (.stacks[] | "stack \(.name) \(.memory | gib)")]
            | if . == [] then "" else "; " + join(", ") end)),
    (select($r.gate.running // false) | "  gate: running a pipeline, \($r.gate.memory | gib)");

# team-capacity status's quota line from team-quota status --json's object (team-quota/1), or null
# when team-quota could not be read, <why> saying why: the week's use and reset (its reset_text,
# as team-quota words it) and the 5-hour window's use, each left out when the reading lacks it,
# and the reading's age.
def capacity_quota_line($why):
  if . == null then "quota: could not be read (\($why))"
  elif .reading == null then "quota: no reading"
  else (.windows | map({key: .name, value: .}) | from_entries) as $w
    | "quota: " + ([($w.seven_day // empty | "week \(.used | floor)% (\(.reset_text))"),
                    ($w.five_hour // empty | "5h \(.used | floor)%"),
                    "read \(.age_minutes) min ago"] | join(", "))
  end;

# The levels, lowest first, and each one's share of the machine under the settings <s>
# (capacity_settings): full_share, minor_share, or 0 for none.
def capacity_levels: ["none", "minor", "full"];
def level_share($s): if . == "full" then $s.full_share elif . == "minor" then $s.minor_share else 0 end;

# The share shown beside a level: null, so none, at level full with base_cores and memory_gib both
# set, where the budgets are those figures and no share of the machine.
def shown_share($s):
  if . == "full" and $s.base_cores != null and $s.memory_gib != null then null else level_share($s) end;

# The level's budget of one of the machine's own figures, <figure>, of a machine with <all> of it:
# the figure at level full, the lower of it and minor_share of <all> at minor, and 0 at none; as
# {amount, bound}, bound "figure" when the figure is the budget and "share" when the level's share
# is.
def figure_budget($s; $figure; $all):
  (if . == "full" then $figure elif . == "minor" then $s.minor_share * $all else 0 end) as $by_level
  | if . == "full" or (. == "minor" and $figure <= $by_level) then {amount: $figure, bound: "figure"}
    else {amount: $by_level, bound: "share"} end;

# Whether a line of level.jsonl is a level record: {ts (UTC, YYYY-MM-DDTHH:MM:SSZ), mode (manual
# or auto), level, by and machine (each a non-empty string)}, with discord_message and reason
# strings and a reading object (level_reading's) when present.
def well_formed_level:
  try (type == "object" and (.ts | type == "string" and (fromdateiso8601 | type == "number"))
       and (.mode == "manual" or .mode == "auto") and (.level as $l | capacity_levels | index($l) != null)
       and (.by | type == "string" and . != "") and (.machine | type == "string" and . != "")
       and ((.discord_message // "") | type == "string") and ((.reason // "") | type == "string")
       and ((.reading // {}) | type == "object"))
  catch false;

# level.jsonl's lines (an array of strings) as {records: the level records in their order,
# broken: the numbers of the lines that are not one}; a blank line is neither.
def level_records:
  [to_entries[] | select(.value | test("\\S")) | {line: (.key + 1), record: (.value | try fromjson catch null)}]
  | {records: map(select(.record | well_formed_level) | .record),
     broken: map(select(.record | well_formed_level | not) | .line)};

# The current mode and level from level_records' object: the last record's, else manual full
# (the team before any record), as {mode, level, last_change (the last record, or null)}.
def level_current: {mode: (.records[-1].mode // "manual"), level: (.records[-1].level // "full"), last_change: .records[-1]};

# A level's place among capacity_levels: none 0, minor 1, full 2.
def level_rank: . as $level | capacity_levels | index($level);

# The fraction of the machine a stored reading leaves the team under the settings <s>: the lower
# of (T - O_m - reserve_gib) / T and (C - O_c - reserve_cores) / C, memory's alone when the
# reading has no CPU.
def level_free($s):
  ((.memory.total - .memory.others - $s.reserve_gib * 1073741824) / .memory.total) as $memory
  | if .cpu == null then $memory else [$memory, ((.cpu.cpus - .cpu.others - $s.reserve_cores) / .cpu.cpus)] | min end;

# Automatic mode's pick of a stored reading under the settings <s>: full when level_free is at
# least auto_full_free, none when it is below auto_none_below, minor between.
def level_pick($s):
  level_free($s) as $free
  | if $free >= $s.auto_full_free then "full" elif $free < $s.auto_none_below then "none" else "minor" end;

# What an automatic change keeps of the stored reading it rests on: {at, total, others_memory,
# cpus, others_cores (null without CPU), free (level_free), pick}.
def level_reading($s):
  {at, total: .memory.total, others_memory: .memory.others, cpus: (.cpu.cpus // null),
   others_cores: (.cpu.others // null), free: (level_free($s) | hundredths), pick: level_pick($s)};

# The reason of an automatic change, from its reading (level_reading's): "other programs use 18.2
# GiB of 30.6 GiB and 7.9 of 12 cores", the cores left out without CPU.
def level_reason:
  "other programs use \(.others_memory | gib) of \(.total | gib)"
  + if .cpus == null then "" else " and \(.others_cores | one_decimal) of \(.cpus) cores" end;

# Automatic mode's step at the time <now> (seconds), from the settings <s>, the stored readings
# <readings> (stored_readings' readings, oldest first), the current level <level> and the last
# change <last> (the last level record, or null), as {stale, change, level, reading}:
#   stale    true when no reading is from the last 15 minutes, and then no change
#   change   "lowered" when the newest reading's pick is below <level>, to that pick, at once;
#            "raised" when the last change is at least rise_minutes old, a reading at least
#            rise_minutes old exists, and it and every reading after it pick above <level>, to
#            the lowest of their picks; else null
#   level    the level after the step
#   reading  the reading the change rests on (level_reading's): the newest for a drop, the newest
#            of the lowest pick for a rise; null with no change
# So one reading drops the level, and only readings spanning rise_minutes raise it.
def level_auto($s; $readings; $level; $last; $now):
  ($level | level_rank) as $rank
  | ($now - $s.rise_minutes * 60) as $from
  | [$readings[] | {r: ., t: (.at | fromdateiso8601), pick: level_pick($s)} | . + {rank: (.pick | level_rank)}] as $rs
  | $rs[-1] as $newest
  | if $newest == null or $newest.t < $now - 900 then {stale: true, change: null, level: $level, reading: null}
    elif $newest.rank < $rank then {stale: false, change: "lowered", level: $newest.pick, reading: ($newest.r | level_reading($s))}
    else
      ([$rs[] | select(.t <= $from)] | .[-1]) as $anchor
      | [$rs[] | select($anchor != null and .t >= $anchor.t)] as $span
      | if $anchor == null or ($last != null and ($last.ts | fromdateiso8601) > $from) or any($span[]; .rank <= $rank)
        then {stale: false, change: null, level: $level, reading: null}
        else ($span | min_by(.rank) | .rank) as $lowest
          | ([$span[] | select(.rank == $lowest)] | .[-1]) as $by
          | {stale: false, change: "raised", level: $by.pick, reading: ($by.r | level_reading($s))}
        end
    end;

# The team's budget at <level>, from the settings <s>, the newest reading <r> (null with none), the
# newest reading with CPU <c> (null with none) and the machine's cores <cpus>, with T the memory
# total, C the cores, s the level's share, O_m and O_c the other programs' memory and cores:
#   memory_bytes  max(0, min(s * T, T - O_m - reserve_gib)), null with no reading
#   cores         max(0, min(s * C, C - O_c - reserve_cores)), s * <cpus> with no reading with CPU
# and bound_by {memory, cores}: "share" when the share is the smaller bound, else "others" (the
# other programs leave less), null with no reading. With memory_gib set, memory_bytes is instead
# figure_budget's of it, and with base_cores set, cores figure_budget's of that, whatever the other
# programs use; bound_by is then figure_budget's. share is shown_share's.
def capacity_budget($s; $level; $r; $c; $cpus):
  ($level | level_share($s)) as $share
  | (if $r == null then {bytes: null, bound: null}
     elif $s.memory_gib != null then
       ($level | figure_budget($s; $s.memory_gib * 1073741824; $r.memory.total)) as $own
       | {bytes: ($own.amount | floor), bound: $own.bound}
     else ($share * $r.memory.total) as $by_share
       | ($r.memory.total - $r.memory.others - $s.reserve_gib * 1073741824) as $left
       | {bytes: ([0, ([$by_share, $left] | min)] | max | floor), bound: (if $by_share <= $left then "share" else "others" end)}
     end) as $memory
  | (if $s.base_cores != null then
       ($level | figure_budget($s; $s.base_cores; $c.cpu.cpus // $cpus)) as $own
       | {cores: ($own.amount | hundredths), bound: $own.bound}
     elif $c == null then {cores: ($share * $cpus | hundredths), bound: "share"}
     else ($share * $c.cpu.cpus) as $by_share
       | ($c.cpu.cpus - $c.cpu.others - $s.reserve_cores) as $left
       | {cores: ([0, ([$by_share, $left] | min)] | max | hundredths), bound: (if $by_share <= $left then "share" else "others" end)}
     end) as $cpu
  | {share: ($level | shown_share($s)), memory_bytes: $memory.bytes, cores: $cpu.cores, bound_by: {memory: $memory.bound, cores: $cpu.bound}};

# A kind's estimate for an admission, from the estimates <costs> (capacity_costs' array), the
# settings <s> and the caller's seed <seed> (bytes, or null): the costs' estimate of the kind when
# it has one (learned, or a seed it saw); else <seed>; else for a heavy run heavy_gib, for a test
# run test_gib and for a session session_gib (a kind costs does not list); else 0. As {bytes,
# source}.
def kind_estimate($costs; $s; $kind; $seed):
  (first($costs[] | select(.kind == $kind and .estimate_bytes != null)) // null) as $c
  | if $c != null then {bytes: $c.estimate_bytes, source: $c.source}
    elif $seed != null then {bytes: $seed, source: "seed-bytes"}
    elif $kind | startswith("heavy:") then {bytes: ($s.heavy_gib * 1073741824 | round), source: "seed"}
    elif $kind | startswith("test:") then {bytes: ($s.test_gib * 1073741824 | round), source: "seed"}
    elif $kind | startswith("session:") then {bytes: ($s.session_gib * 1073741824 | round), source: "seed"}
    else {bytes: 0, source: "none"} end;

# A kind's cores, from <costs> (capacity_costs' array) when it lists the kind, else its seed
# (seed_cores, by the settings <s>).
def kind_cores($costs; $s; $kind):
  first($costs[] | select(.kind == $kind) | .cores // empty) // seed_cores($s; $kind);

# A waiter that has waited this many seconds since it asked, and would fit the room with no run
# live, is passed by nobody.
def waiter_starved_after: 120;

# A pass younger than this many seconds answers a run that is not exclusive.
def pass_fresh_for: 5;

# How many runs may be live at once while the machine's memory is under pressure (warn).
def runs_under_warn: 1;

# Whether an admission (an entry of capacity/admitted.json, {id, at, kind, task, name, bytes}, id
# absent on one made before admissions had ids) still reserves at the time <now> (seconds): one of
# the last 10 minutes.
def admission_kept($now):
  (.at | fromdateiso8601) >= $now - 600;

# What the team reserves for an admitted entry of the run table (the input, with its use and peak,
# as runs_list prints it) at the time <now>, its estimate <est> bytes: the larger of its hold, what
# it may still come to use, and its use. Its hold is <est> while the entry names no estimate_bytes;
# with one, the larger of <est> and its peak, for a heavy run (exclusive) its whole time and for a
# test run its first 10 minutes admitted, then its peak, so a long-lived command stops holding room
# it never took.
def run_reserve($est; $now):
  (if .estimate_bytes == null then $est
   elif .exclusive or ((try (.admitted | fromdateiso8601) catch null) // $now) >= $now - 600 then [$est, .peak] | max
   else .peak end) as $hold
  | [$hold, .use] | max;

# The session each session admission (the input: admitted.json's entries, as admission_kept keeps
# them) came to, from the ledger's launch events $launches: [{i, session, launched}], i its index
# in the input, launched its launch's time. An admission with an id takes the launch whose
# admission is that id, whatever their order. One with none, made before admissions had ids, takes
# by time order among the launches with no admission field, so never a launch that names one:
# oldest first, each the first such launch of its role and task at or after its time that no
# earlier one took. One with no such launch has no pair, its session still starting or its launch
# failed.
def admission_launches($launches):
  to_entries | map(select(.value.kind | startswith("session:")))
  | ([.[] | select(.value.id | type == "string") | . as $a
      | first($launches[] | select(.admission == $a.value.id)) // empty
      | {i: $a.key, session: .session, launched: .ts}]) as $bound
  | [.[] | select(.value.id | type != "string")] | sort_by(.value.at)
  | reduce .[] as $a ({taken: [], pairs: []};
      . as $state
      | (first($launches[]
          | select((has("admission") | not) and .task == $a.value.task and "session:\(.role)" == $a.value.kind
              and .ts >= $a.value.at and (.session as $s | any($state.taken[]; . == $s) | not))) // null) as $l
      | if $l == null then . else .taken += [$l.session] | .pairs += [{i: $a.key, session: $l.session, launched: $l.ts}] end)
  | $bound + .pairs | sort_by(.i);

# Of admission_launches' pairs (the input), those whose session the session list $sessions (claude
# agents --json's, read at $read_at, in seconds) no longer holds, by its short id or the start of
# its full one, when its launch was a minute or more before that read: team-worker logs a launch
# before any list has shown the session, a list from a daemon just restarting holds none, and a list
# read before a launch cannot hold it, however old the launch is by now.
def stopped_admissions($sessions; $read_at):
  map(select((.launched | fromdateiso8601) <= $read_at - 60)
      | select(.session as $s | any($sessions[]; .id == $s or ((.sessionId // "") | startswith($s))) | not));

# admitted.json's entries that still reserve at the time $now (admission_kept's), from that file's
# text (the input): one that is not a JSON array is read as none.
def admissions_kept($now):
  (try fromjson catch null) | if type == "array" then . else [] end
  | map(select(type == "object" and (try (.at | fromdateiso8601) catch null) != null
               and (.kind | type == "string") and (.bytes | type == "number") and admission_kept($now)));

# The kept admissions (the input) as capacity_reservations takes them, {admitted, freed}: each
# session admission whose launch is among $launches gets that launch's session (session), so a
# reading that holds the session reserves it as that admission; then each one stopped_admissions
# names of the session list $sessions, read at $read_at, is dropped and its session named in freed,
# since the stored reading may still hold it. With no session list ($sessions null) none is dropped.
def released_admissions($launches; $sessions; $read_at):
  admission_launches($launches) as $pairs
  | (reduce $pairs[] as $p (.; .[$p.i].session = $p.session)) as $paired
  | (if $sessions == null then [] else $pairs | stopped_admissions($sessions; $read_at) end) as $stopped
  | {admitted: [$paired | to_entries[] | select(.key | IN($stopped[].i) | not) | .value],
     freed: [$stopped[].session]};

# The bytes of one largest test run, from the estimates <costs> (capacity_costs' array) and the
# settings <s>: the largest estimate among the test kinds of the last 20 test cost lines
# (recent_test), test_gib with none.
def largest_test($costs; $s):
  [$costs[] | select(.recent_test) | .estimate_bytes] | max // ($s.test_gib * 1073741824 | round);

# The bytes of the one largest run the room kept for runs holds at least: one largest test run
# (largest_test's), and with memory_gib set the larger of that and the machine's largest heavy run,
# the largest estimate among the heavy kinds of the last 20 heavy cost lines (recent_heavy),
# heavy_gib with none. A heavy run's room is kept when a session is let in, but the first session is
# let in with no room kept, and no task is stowed to make that room later: a heavy run that does not
# fit waits, and is refused (exit 75) when its wait runs out. At a memory_gib of 7, a heavy run of a
# learned size over about 4.7 GiB cannot run beside even one session.
def largest_run($costs; $s):
  largest_test($costs; $s) as $test
  | if $s.memory_gib == null then $test
    else [$test, ([$costs[] | select(.recent_heavy) | .estimate_bytes] | max // ($s.heavy_gib * 1073741824 | round))] | max end;

# The live runs among the reservations: the runs items but the room kept for them.
def live_runs: [.[] | select(.part == "runs" and .kind != "room")];

# The room kept for runs beside what the live runs among the reservations <items> hold (R): while a
# session is among them, what is left above R of the larger of S, each session's estimate less its
# use and at 0 at least, summed, and <largest>, one largest run (largest_run's); else 0. So
# sessions and runs together reserve the sessions' use plus max(S, largest, R).
def run_room($largest):
  (live_runs | map(.bytes) | add // 0) as $held
  | [.[] | select(.part == "sessions_use")] as $sessions
  | if $sessions == [] then 0
    else ([([$sessions[] | [.estimate_bytes - (.use_bytes // 0), 0] | max] | add), $largest] | max)
         - $held
         | [., 0] | max
    end;

# What the coordinator's side holds at least, in GiB.
def lead_gib: 2;

# What the team's live work reserves, from $in: {reading (the newest, or null), readings (the stored
# ones, the newest included, oldest first) or seen (first_seen's of those), costs (capacity_costs'
# array), settings, runs (the run table's entries now, as runs_list prints them), admitted
# (capacity/admitted.json's entries, a session admission with session, its launch's session, once
# released_admissions has paired it), now (seconds), kept_at (the time an admission's 10 minutes are
# counted to, now without one), freed (the ids of sessions the asker stopped since the reading, left
# out; [] or null for none)}, as [{part, kind, task, name, estimate_bytes, use_bytes, bytes}], part
# one of reserved_parts:
#   sessions_use: each live team session of the reading, at its use, its kind's estimate beside it;
#   admissions: each admission of the last 10 minutes but a heavy run's (one left from before the
#   run table), a stopped session's already left out of admitted by released_admissions,
#   whose session or stack the reading does not hold yet, at its estimate (admitted: its time).
#   The reading holds an admission's session when it holds the one its launch names (session) or,
#   with no launch logged, a session of its kind and task that no admission's launch names and
#   that no stored reading held when the admission was made (one first read in the admission's own
#   second counts as held then), each session holding one admission, the newest admissions first:
#   then the session's item and the room stand for it. An admission whose launch names a session
#   the reading does not hold stands for no other session;
#   stacks: each running team or gate stack, at the larger of its kind's estimate (one with none:
#   its mem_limits) and its use, but a gate stack in which no process works (in_use false, its
#   gate run over) at its use; one an admission names (its kind, task and name, the newest such
#   admission) is that admission too, reserved once, at the admission's estimate at least
#   (admitted: its time), so a stack admitted while another of its kind and task runs (an
#   instance) stays an admission until the reading holds it; an admission with no name pairs with
#   no stack;
#   gates: the gate while it runs a pipeline, at the larger of its estimate and its use;
#   coordinator: with memory_gib set, the coordinator's side (the reading's memory.lead), at the
#   larger of its use and lead_gib;
#   runs: each admitted entry of the run table (entry its id), at run_reserve's bytes: its kind its
#   own, its estimate its estimate_bytes, else its kind's (kind_estimate's), its use what its
#   sampler last wrote, its name its label; and, when run_room gives more than 0, one more of kind
#   room, the room kept for runs beside them.
# Each admissions item, and each stack an admission names, has admission, that admission's id,
# null for one with none; no other item does.
# A session's kind estimate is kind_estimate's, so a role costs does not list is at session_gib.
def capacity_reservations($in):
  ($in.costs | map({key: .kind, value: .estimate_bytes}) | from_entries) as $estimate
  | $in.reading as $r
  | def item($part; $kind; $task; $name; $use; $fallback):
      ($estimate[$kind] // $fallback // 0) as $e
      | {part: $part, kind: $kind, task: $task, name: $name, estimate_bytes: $e, use_bytes: $use, bytes: ([$e, $use // 0] | max)};
  [$r.tasks // [] | .[] | .task as $task | .sessions[]
   | select(.id as $id | ($in.freed // []) | index($id) | not)
   | {kind: "session:\(.role)", task: $task, name: .id, use: .memory,
      estimate: kind_estimate($in.costs; $in.settings; "session:\(.role)"; null).bytes}] as $live
  | ($live | map({key: .name, value: true}) | from_entries) as $held
  | [$in.admitted[] | select(admission_kept($in.kept_at // $in.now) and (.kind | startswith("heavy:") | not))] as $admitted
  | ([$admitted[] | .session // empty | {key: ., value: true}] | from_entries) as $named
  | [$admitted[] | select((.session // null) as $s | $s == null or ($held[$s] // false | not))] as $kept
  # The admissions with no launch logged that the reading holds already, as their indexes in
  # $kept. An older admission can take every session a newer one can, so giving the newest theirs
  # first holds as many as can be held.
  | ($in.seen // first_seen($in.readings)) as $seen
  | [$live[] | select($named[.name] | not) | {key: "\(.kind) \(.task)", seen: $seen[.name]}] as $unnamed
  | (reduce ($kept | to_entries | map(select(.value.session == null))
             | sort_by(.value.at | fromdateiso8601 | -.))[] as $a
       ({taken: {}, held: []};
        "\($a.value.kind) \($a.value.task)" as $key
        | ($a.value.at | fromdateiso8601) as $at
        | if ([$unnamed[] | select(.key == $key and .seen > $at)] | length) > (.taken[$key] // 0)
          then .taken[$key] += 1 | .held += [$a.key] else . end)
     | .held) as $covered
  | def same_stack($a): .kind == $a.kind and .task == $a.task and .name == $a.name;
    [$kept[] | select((.kind | startswith("stack:")) and .name != null)] as $stack_admissions
  | [$r.stacks // [] | .[] | {kind: "stack:\(.project // .class)", task, name, memory, limits, idle: (.in_use == false)}
     | . + {admission: (. as $s | [$stack_admissions[] | select(. as $a | $s | same_stack($a))] | max_by(.at))}] as $stacks
  | [$in.runs[] | select(.state == "admitted")
     | (.estimate_bytes // kind_estimate($in.costs; $in.settings; .kind; null).bytes) as $e
     | {part: "runs", entry: .id, kind, task, name: .label, estimate_bytes: $e, use_bytes: .use,
        bytes: run_reserve($e; $in.now)}] as $runs
  | [($live[] | {part: "sessions_use", kind, task, name, estimate_bytes: .estimate, use_bytes: .use, bytes: (.use // 0)}),
     ($stacks[] | .admission as $a | .idle as $idle | item("stacks"; .kind; .task; .name; .memory; .limits)
      | if $idle then .bytes = (.use_bytes // 0) else . end
      | if $a == null then . else . + {admitted: $a.at, bytes: ([.bytes, $a.bytes] | max), admission: ($a.id // null)} end),
     (if $r.gate.running // false then item("gates"; "gate"; null; "gate"; $r.gate.memory; null) else empty end),
     (if $in.settings.memory_gib == null then empty
      else (lead_gib * 1073741824) as $floor
        | {part: "coordinator", kind: "coordinator", task: null, name: "coordinator's side",
           estimate_bytes: $floor, use_bytes: ($r.memory.lead // 0), bytes: ([$floor, $r.memory.lead // 0] | max)}
      end),
     $runs[],
     ($kept | to_entries[] | .key as $k | .value
      | if .kind | startswith("stack:") then select(. as $a | any($stacks[]; same_stack($a)) | not)
        else select($k | IN($covered[]) | not) end
      | {part: "admissions", kind, task, name: null, admitted: .at, estimate_bytes: .bytes, use_bytes: null, bytes,
         admission: (.id // null)})]
  | run_room(largest_run($in.costs; $in.settings)) as $room
  | if $room > 0 then
      . + [{part: "runs", kind: "room", task: null, name: "kept for runs", estimate_bytes: null, use_bytes: null,
            bytes: $room}]
    else . end;

# The parts of what is reserved, in the order status --json and team-level say them.
def reserved_parts: ["sessions_use", "runs", "admissions", "stacks", "gates", "coordinator"];

# The reservations <items> (capacity_reservations') as {bytes (the total), and each of
# reserved_parts: the bytes of its items, 0 with none}, but coordinator only when an item has it.
def reserved_split($items):
  {bytes: ([$items[].bytes] | add // 0)}
  + (reserved_parts
     | map(. as $part | [$items[] | select(.part == $part) | .bytes]
           | select($part != "coordinator" or . != []) | {key: $part, value: (add // 0)})
     | from_entries);

# The room left at the level <current> (level_current's {mode, level}), from the settings <s>,
# the newest reading <r> (or null) and the reservations' total <reserved>: {mode, level, share,
# budget_bytes (the memory budget, capacity_budget's), bytes (the budget less what is reserved,
# below 0 when over it)}, both null with no reading.
def capacity_room($s; $current; $r; $reserved):
  capacity_budget($s; $current.level; $r; null; 0) as $b
  | {mode: $current.mode, level: $current.level, share: $b.share, budget_bytes: $b.memory_bytes,
     bytes: (if $b.memory_bytes == null then null else $b.memory_bytes - $reserved end)};

# The cores the admitted entries of a run table hold: each its own, else its kind's (kind_cores).
def runs_cores($costs; $s):
  [.[] | select(.state == "admitted") | .cores // kind_cores($costs; $s; .kind)] | add // 0;

# The team's CPU on a machine whose settings <s> set base_cores (spec decision 4 of the base and
# burst), at the level <level>, of a machine of <cpus> cores, by <burst>, what the level step last
# wrote to the allowance's record (capacity_allowance's; null with none): {on, limit, containers,
# side, workers, each}.
#   on          whether the limit is the ceiling: there is allowance and the host limits nothing;
#               true with no record
#   limit       while on, ceiling_cores (0.75 of <cpus> with none given), else base_cores, as the
#               level's budget of that figure (figure_budget's)
#   containers  the containers' mean use between the last two looks, 0 with no record
#   side        the coordinator's side's, likewise
#   workers     max(min_cores, limit - containers - side): the team slice's CPU quota, and the base
#               that the cores of runs and team-capacity jobs are counted from
#   each        max(min_cores, limit): each container's own limit
def burst_cores($s; $level; $burst; $cpus):
  ($burst.on != false and $burst.limited == null) as $on
  | ($level | figure_budget($s; if $on then $s.ceiling_cores // ceiling_default($cpus) else $s.base_cores end; $cpus).amount) as $limit
  | ($burst.containers // 0) as $containers
  | ($burst.side // 0) as $side
  | {on: $on, limit: $limit, containers: $containers, side: $side,
     workers: ([$s.min_cores, $limit - $containers - $side] | max), each: ([$s.min_cores, $limit] | max)};

# The team's own CPU limit in cores at the level <level>: with a base, its quota's limit under the
# allowance record <burst> (stored_burst's), else the level's budget; <cpu> is the newest reading
# with CPU (or null), <cpus> the machine's cores where no reading says them.
def team_limit($s; $level; $burst; $cpu; $cpus):
  if $s.base_cores != null then burst_cores($s; $level; $burst; $cpu.cpu.cpus // $cpus).limit
  else capacity_budget($s; $level; null; $cpu; $cpus).cores end;

# The cores runs may use and hold at the level <level>, from the settings <s>, the burst <burst> (as
# burst_cores takes it), the stored readings' samples <samples> (capacity_samples'),
# capacity_costs' array <costs>, the run table's entries <runs> and the machine's cores <cpus>:
# {limit, base, budget, stacks, workers, overbook, held, free}, and with base_cores set also side
# and ceiling.
#   budget   the CPU budget (capacity_budget's) by the newest reading with CPU
#   stacks   the mean of the stacks' cores over the readings of the 15 minutes before <now>, one
#            without the figure counting as 0
#   workers  max(min_cores, budget - stacks)
#   base     workers, but by a macOS reading, whose machine holds no quota, the same from the budget
#            without reserve_cores
#   limit    cores_overbook (overbook) * base
#   held     the admitted entries' cores (runs_cores')
#   free     max(0, limit - held)
# With base_cores set, on either OS, budget is burst_cores' limit, stacks its containers, side its
# side, workers and base its workers, ceiling its on, and limited the burst's where it has one.
def capacity_cores($s; $level; $burst; $samples; $costs; $runs; $cpus; $now):
  $samples.cpu as $c
  | (if $s.base_cores != null then
       burst_cores($s; $level; $burst; $c.cpu.cpus // $cpus)
       | {base: .workers, budget: .limit, stacks: .containers, workers,
          more: ({side: (.side | hundredths), ceiling: .on}
                 + ($burst | if .limited != null then {limited} else {} end))}
     else
       ([$samples.stack_cores[] | select(.at >= $now - 900) | .cores]
        | if . == [] then 0 else add / length end) as $stacks
       | def budget($by): capacity_budget($by; $level; null; $c; $cpus).cores;
         def less_stacks: [$s.min_cores, . - $stacks] | max;
       budget($s) as $budget
       | ($budget | less_stacks) as $workers
       | {base: (if $samples.reading.os == "macos" then budget($s + {reserve_cores: 0}) | less_stacks else $workers end),
          budget: $budget, stacks: $stacks, workers: $workers, more: {}}
     end) as $team
  | ($s.cores_overbook * $team.base) as $limit
  | ($runs | runs_cores($costs; $s)) as $held
  | {limit: ($limit | hundredths), base: ($team.base | hundredths), budget: ($team.budget | hundredths),
     stacks: ($team.stacks | hundredths), workers: ($team.workers | hundredths), overbook: $s.cores_overbook,
     held: ($held | hundredths), free: ([0, $limit - $held] | max | hundredths)}
    + $team.more;

# The team slice's limits and the containers' CPU for the level's state <state> (level_state's, its
# budget's memory not null), from the slice's current use <current> and MemoryHigh <previous>
# (bytes, null when unknown or infinity) and the burst <burst> (as burst_cores takes it), with s its
# settings:
#   cpu_quota_percent  max(cores, min_cores) * 100, rounded; with base_cores set, burst_cores'
#                      workers instead
#   cpus               max(cores, min_cores), for docker update --cpus; with base_cores set,
#                      burst_cores' each instead
#   memory_high        max(min_gib, the memory budget with the slice's own files in /tmp
#                      (reading.team_tmpfs) out of the other programs' memory, less the stacks'
#                      reservations (they run outside the slice), min(current, previous)). The
#                      kernel counts those files as the slice's use, so a limit that also lost
#                      them to the others would count them twice and put the slice over it, where
#                      each program it starts is slowed. While the slice uses more than its part,
#                      never below the lower of that use and its MemoryHigh before, so a drop
#                      reclaims through stops and stows, and lowered as the use falls
#   memory_max         max(memory_high, current) + 1 GiB, so a drop never kills a worker
def level_limits($state; $current; $previous; $burst):
  $state.settings as $s | $state.budget as $budget | $state.reading as $r
  | ([$state.reserved[] | select(.kind | startswith("stack:")) | .bytes] | add // 0) as $stacks
  | {memory: {total: $r.total, others: ([$r.others_memory - $r.team_tmpfs, 0] | max)}} as $without_tmpfs
  | ([capacity_budget($s; $state.level; $without_tmpfs; null; 0).memory_bytes - $stacks, 0] | max) as $part
  | ([$current // 0, $previous // ($current // 0)] | min) as $held
  | ([$s.min_gib * 1073741824, $part, $held] | max | floor) as $high
  | (if $s.base_cores != null then burst_cores($s; $state.level; $burst; $r.cpus // $state.cpus)
     else ([$budget.cores, $s.min_cores] | max) as $cores | {workers: $cores, each: $cores}
     end) as $cpu
  | {cpu_quota_percent: ($cpu.workers * 100 | round), cpus: ($cpu.each | hundredths), memory_high: $high,
     memory_max: (([$high, $current // 0] | max) + 1073741824 | floor)};

# <share> as a percentage: 0.3 is "30%".
def percent: "\(. * 100 | round)%";

# A shown share (shown_share) as it follows a level's name: " (30%)", and nothing for none.
def percent_note: if . == null then "" else " (\(percent))" end;

# <cores> with one decimal place, and its noun.
def cores_short: "\(one_decimal) core\(if . == 1 then "" else "s" end)";

# How the level's line ends, from cpu_load's object: "load 0.4 per core", or while new work waits
# "load 3.63 per core, full since 22:19, so new work waits" with the machine's cores full, "load 0.4
# per core; the team's base is full since 22:19, so new work waits" or "...; the team is held to its
# base, so new work waits" with the CPU allowance spent or the host limiting the machine. A high
# load that holds nothing adds cpu_load's queued. An unread load is "load unreadable".
def load_short:
  (if .error != null then "load unreadable" else "load \(.per_core) per core" end)
  + (if .why == "machine" then ", full\(since_words), so new work waits"
     elif .why == "team" then "; the team's base is full\(since_words), so new work waits"
     elif .why == "allowance" then "; the team is held to its base, so new work waits"
     elif .queued != null then "; \(.queued)"
     else "" end);

# The level's one line from team-level's team-level/1 object, which the coordinator posts: "manual,
# minor (30%): 9.2 GiB and 3.6 cores for the team; 6.1 GiB reserved; load 0.4 per core", and in
# automatic mode "auto, now minor (30%): ...", since the level may change. Its time is
# capacity_clock's, so the jq process's TZ is Daniel's.
def level_says:
  "\(.mode), \(if .mode == "auto" then "now " else "" end)\(.level)\(.share | percent_note): "
  + if .budget.memory_bytes == null then "no reading of the machine's load yet, so no budget"
    else "\(.budget.memory_bytes | gib) and \(.budget.cores | cores_short) for the team; \(.reserved_bytes | gib) reserved" end
  + "; \(.cpu_load | load_short)";

# team-level status's lines from its team-level/1 object.
def level_status_text:
  def bound: if . == "share" then "bound by the share" else "bound by what other programs leave" end;
  # A budget line's words for one of the machine's own figures, named <name>, of <all>: the figure
  # itself, or the level's share <under> it.
  def figure_says($name; $bound; $all; $under):
    if $bound == "figure" then "this machine's \($name), of \($all)"
    else "bound by the share: \(.share | percent) of \($all), under \($under)" end;
  "Resources: \(level_says)",
  ("  \(.cpu_load.says)" as $load
   | if .reading == null then $load
     else .reading as $r
       | (if .settings.memory_gib == null then
            "  memory: \(.budget.memory_bytes | gib), \(.budget.bound_by.memory | bound): \(.share | percent) of \($r.total | gib), other programs use \($r.others_memory | gib) and \(.settings.reserve_gib) GiB stays free for them"
          else
            "  memory: \(.budget.memory_bytes | gib), "
              + figure_says("memory_gib"; .budget.bound_by.memory; $r.total | gib; "memory_gib's \(.settings.memory_gib) GiB")
              + "; other programs use \($r.others_memory | gib)"
          end),
         "  cores: \(.budget.cores | one_decimal), "
           + (if .settings.base_cores == null then
                (.budget.bound_by.cores | bound)
                  + (if $r.cpus == null then " (no reading of the CPU yet: \(.share | percent) of \(.cpus))"
                     else ": \(.share | percent) of \($r.cpus), other programs use \($r.others_cores) and \(.settings.reserve_cores) stays free for them" end)
              else
                figure_says("base_cores"; .budget.bound_by.cores; $r.cpus // .cpus; "base_cores' \(.settings.base_cores)")
                  + (if $r.cpus == null then " (no reading of the CPU yet)" else "; other programs use \($r.others_cores)" end)
              end),
         $load,
         "  the team uses \(.use.memory_bytes | gib), \(.use.swap_bytes | gib) of it in swap" + (if .use.cores == null then "" else ", and \(.use.cores | cores_short)" end)
           + " (the reading at \($r | capacity_clock))"
     end),
  "  reserved \(.reserved_bytes | gib): " + (.reserved_split as $split | reserved_parts
    | map(select(. as $part | $split | has($part))
          | {sessions_use: "sessions' use", runs: "runs", admissions: "admissions", stacks: "stacks", gates: "gates",
             coordinator: "coordinator's side"}[.]
          + " \($split[.] | gib)") | join(", ")),
  (if .last_change == null then "  last change: none recorded, so manual full"
   else .last_change | "  last change: \(.mode) \(.level) by \(.by) at \(.ts | fromdateiso8601 | strflocaltime("%Y-%m-%d %H:%M"))\(capacity_zone_mark) on \(.machine)" end);

# What a kind of work is called in a refusal: "a reviewer", "a stack of conventioner", "a gate run".
def kind_noun:
  if startswith("session:") then "a \(.[8:])" elif startswith("stack:") then "a stack of \(.[6:])"
  elif . == "gate" then "a gate run" else . end;

# Whether the load <cpu> (cpu_load's) holds an item back, being new work <new>, for an admission and
# the plan alike.
def cpu_holds($cpu; $new): $new and $cpu.full;

# The week's usage against capacity.json's quota_reserve, the one judge of it, for an admission and
# the plan alike: $week is team-quota status's week (or null), $error why that status could not be
# read ("" when it was). {used, reserve, resets_at, reset_text, held, error, says}: held when the
# unrounded use is at or over the reserve, by a reading that is fresh and before its reset. error is
# null, or why the week is not known, which holds nothing. A reserve of 100 turns the check off.
def capacity_week($settings; $week; $error):
  $settings.quota_reserve as $reserve
  | (if $reserve == 100 then null
     elif $error != "" then "the week's usage could not be read (\($error))"
     elif $week == null then "no reading of the week's usage"
     elif $week.reset then "the week has reset since its last reading"
     elif $week.fresh | not then "the week's usage was last read \($week.age_minutes) min ago"
     else null end) as $unknown
  | ($reserve != 100 and $unknown == null and $week.used >= $reserve) as $held
  | {used: $week.used, reserve: $reserve, resets_at: $week.resets_at, reset_text: $week.reset_text,
     held: $held, error: $unknown,
     says: (if $unknown != null then "\($unknown), so its reserve is not held"
            elif $reserve == 100 then "the week has no reserve (quota_reserve is 100)"
            elif $held then "the week is at \($week.used | floor)%, at its \($reserve)% reserve; it \($week.reset_text)"
            else "the week is at \($week.used | floor)%, under its \($reserve)% reserve" end)};

# The allowance as a start is judged by, from status --json's object <.>: its core-hours left, in
# force and held by live runs, the CPU base, the team's present cores (null when unread), limited
# (when the host's limit began, or null) and at_ceiling, whether the limit is the ceiling; null
# where no allowance holds a start. The limit is the ceiling only when both the record the level
# step wrote and the present figure say so, and never while the host limits the machine.
def allowance_gate:
  . as $c | .allowance // null
  | if . == null then null
    else {left, of, base, held, use: $c.reading.cpu.team, limited,
          at_ceiling: ($c.cores.ceiling != false and .record.burst.on != false and .limited == null)} end;

# What a start hears while the host limits the machine, from allowance_gate's <.>.
def limited_says:
  "the host limits this machine since \({at: .limited} | capacity_clock), so nothing heavy starts until it lifts";

# What a start waiting for the allowance <.> (allowance_gate's) hears: <$held> core-hours held by
# live runs, <$aside> what else is held, <$needs> what the start needs, and about when <$target>
# core-hours are left, or a twentieth of the allowance if that is more and the limit is the base.
# No refill passes the whole allowance, so a start that needs more names no time.
def allowance_says($held; $aside; $needs; $target):
  if .limited != null then limited_says else
  ([$target, if .at_ceiling then 0 else .of / 20 end] | max) as $at
  | "waiting for allowance: \(.left | hundredths) of \(.of | hundredths) core-hours left, \($held | hundredths) of it held by live runs\($aside), \($needs)"
    + (if (($at - .of) * 10000 | round) > 0 then "; it starts once live runs have used or released their holds"
       elif ($at - .left) * 10000 < 0.5 then "; it starts once the level step raises the quota"
       elif .use == null then ""
       elif .use >= .base then "; none refills while the team uses its whole base"
       else "; \(refill_time($at - .left; .base - .use)) at the present use"
       end)
  end;

# The admission of <kind> at its estimate <bytes> against team-capacity status's object <status>
# (its reserved and room), the load <cpu> (cpu_load's), whether it is new work <new> (ledger.jq's
# launch_is_new) and the week <week> (capacity_week's, or null for a kind the week holds back none
# of): {admitted, says}. Nothing is admitted at none; else what is reserved plus the estimate must
# be at most the budget, then a stack waits while the allowance holds it back (none left over the
# live runs' holds, or the limit the base), new work waits while the cores are full, and then
# nothing is admitted while the week is held. A refusal starts "no room for <kind>", which
# team-open, team-stack and the ledger's park_cause read, and says why and what makes room: the
# team's work shrinking (a finished session or idle stack stopped, a task stowed) or the level
# rising, which at none is Daniel's to raise, or automatic mode's; for the CPU, the running work
# easing; for the week, its reset, which the words name; for the allowance, its refill. With the
# load unread the admission goes by memory, its words ending with why.
def capacity_admit($status; $kind; $bytes; $cpu; $new; $week):
  $status.room as $room | $status.reserved.bytes as $reserved
  | ($status | allowance_gate) as $gate
  | "\($room.level)\($room.share | percent_note)" as $at
  | if $room.level == "none" then
      {admitted: false, says: "no room for \($kind): the team is at level none: nothing starts; room comes when \(if $room.mode == "auto" then "the level rises" else "Daniel raises the level" end)"}
    elif $reserved + $bytes > $room.budget_bytes then
      {admitted: false, says: "no room for \($kind) at \($at): \($reserved | gib) of \($room.budget_bytes | gib) reserved, \($kind | kind_noun) needs \($bytes | gib); room comes when the team's work shrinks or the level rises"}
    # A stack holds no allowance, how long it runs not being known; it needs a hundredth over the
    # live runs' holds, the least the sentence shows.
    elif ($kind | startswith("stack:")) and $gate != null
         and ($gate.at_ceiling and (($gate.left - $gate.held) * 10000 | round) > 0 | not) then
      {admitted: false, says: ("no room for \($kind): "
                               + ($gate | allowance_says(.held; ""; "this stack needs some that no run holds"; .held + 0.01)))}
    elif cpu_holds($cpu; $new) then
      {admitted: false, says: "no room for \($kind): \($cpu.says); \($cpu.comes)"}
    elif $week.held then {admitted: false, says: "no room for \($kind): \($week.says)"}
    else
      {admitted: true, says: ("admitted \($kind) at \($at): \($kind | kind_noun) needs \($bytes | gib), \($reserved | gib) of \($room.budget_bytes | gib) reserved before it"
                              + (if $cpu.error == null then "" else "; \($cpu.says)" end))} end;

# The refusal of a level.jsonl whose lines <broken> (level_records' numbers) are no level records,
# at <path>.
def level_broken_text($path; $broken):
  "\($path) has lines that are not level records ({ts, mode, level, by, machine}): line \($broken | map(tostring) | join(", ")); fix or remove them, then run it again";

# The total of the reservations <items> (capacity_reservations') as reserved_split counts it, the
# room for runs taken again over the items left (run_room, <largest> largest_run's), so what is left
# once some items go is counted as the readings would count it.
def reserved_total($largest):
  ([.[] | select(.kind != "room") | .bytes] | add // 0) + run_room($largest);

# team-capacity costs --json's object (team-capacity-costs/1) from $in: {given (capacity.json's
# values, as jq -s reads them), roles, registry ([{name, facts}], read_registry's), limits (each
# stack project's mem_limits, live.json's), lines (costs.jsonl's lines, an array of strings)}.
def capacity_costs_object($in):
  {schema: "team-capacity-costs/1",
   costs: capacity_costs({settings: ($in.given | capacity_settings), roles: $in.roles,
     stack_projects: [$in.registry[] | select(.facts.stack != null) | .name], limits: $in.limits,
     costs: [$in.lines[] | select(test("\\S")) | try fromjson catch null | select(well_formed_cost)]})};

# The CPU that runs took on macOS since the record <$record> (null with none), which has no counter
# of theirs, from $in (capacity_allowance's): {used (seconds), counters ({"run:<id>": the CPU
# seconds of each still to be compared with)}. A run is charged by the highest CPU seen for it: what
# its sampler last wrote while it lives, and its cost line's whole once it ends. A line written
# before the record, none of whose run it counted, adds nothing.
def runs_charge($record; $in):
  ($in.now | floor | todate) as $now
  | ($record.counters // {}) as $counted
  | ([$in.runs[] | select(.state == "admitted") | {key: "run:\(.id)", value: .cpu_seconds}] | from_entries) as $live
  | [$in.costs_lines | split("\n")[] | select(contains("\"run\":")) | try fromjson catch null
     | select((.run | type) == "string" and (.cpu_seconds | type) == "number" and (.at | type) == "string")
     | {key: "run:\(.run)", at, value: .cpu_seconds}
     | select($counted[.key] != null or $record == null or .at >= $record.at)] as $ended
  | (reduce (($live | to_entries[]), $ended[]) as $seen ({};
       .[$seen.key] = ([.[$seen.key], $counted[$seen.key], $seen.value] | max))) as $highest
  | {used: (if $record == null then 0
            else [$highest | to_entries[] | .value - ($counted[.key] // 0)] | add // 0 end),
     counters: ($highest | with_entries(select($live[.key] != null
                  or (.key as $key | any($ended[]; .key == $key and .at >= $now)))))};

# The readings of $host (capacity_samples' host) that cover <seconds> back from the newest, newest
# first, or [] when they do not: the newest at most 15 minutes before <now>, and each before it at
# most 15 minutes before the time the one after it covers from. A time between two that neither
# covers counts for nothing.
def host_window($host; $now; $seconds):
  def covered: [.[].seconds] | add;
  ($host | map(select(.at <= $now + 60)) | reverse) as $newest
  | if $newest == [] or $now - $newest[0].at > 900 then []
    else {run: [$newest[0]], rest: $newest[1:]}
      | until((.run | covered) >= $seconds or .rest == []
              or (.run[-1] | .at - .seconds) - .rest[0].at > 900;
          {run: (.run + [.rest[0]]), rest: .rest[1:]})
      | if (.run | covered) >= $seconds then .run else [] end
    end;

# The host's limit (spec decision 6 of the base and burst), from the allowance's record <record>
# (or null), the settings <s>, capacity_samples' host <host> and <now>:
# {limited (when the limit in force began, or null), shrink, episode: null before the first limit,
# else of the last {quiet (the seconds under a tenth that lift it), lifted (when it was lifted, or
# null), shrunk (whether it began with a shrink), says (what was seen when it began)}}.
def host_limit($s; $record; $host; $now):
  def share: if .steal + .busy > 0 then .steal / (.steal + .busy) else 0 end;
  # A new figure in the file starts again from the whole of it.
  (if $record.figure != null and $record.figure != $s.allowance_core_hours then 1 else $record.shrink // 1 end) as $shrink
  | ($record.episode | objects // null) as $episode
  | {limited: ($record.limited | strings // null), shrink: $shrink, episode: $episode}
  | if .limited != null then
      host_window($host; $now; $episode.quiet // 1800) as $quiet
      | if $quiet != [] and ($quiet | all(share < 0.1))
        then .limited = null | .episode.lifted = ($quiet[0].at | todate)
        end
    else
      host_window($host; $now; 240) as $window
      | (($window | map(.steal * .seconds) | add) // 0) as $steal
      | (($window | map((.steal + .busy) * .seconds) | add) // 0) as $asked
      | (($window | map(.seconds) | add) // 0) as $seconds
      | if $window == [] or $steal < 0.5 * $seconds or $steal < $s.steal_share * $asked then .
        else ($window[-1] | .at - .seconds | floor) as $since
          | (try ($episode.lifted | fromdateiso8601) catch null) as $lifted
          | ($lifted != null and $since - $lifted <= 21600) as $back
          # Within 6 hours of a lift it is the same episode, but after a quiet of 4 hours.
          | ($back and $episode.quiet < 14400) as $same
          | {limited: ($since | todate),
             shrink: (if $same then $shrink else [$shrink * 0.75, 0.25] | max end),
             episode: {quiet: (if $back then [$episode.quiet * 2, 14400] | min else 1800 end), lifted: null,
                       shrunk: ($same | not),
                       says: "its host took \($steal / $seconds | hundredths) of the \($asked / $seconds | hundredths) cores asked of it (\($steal / $asked * 100 | round)%) over \($seconds / 60 | round) minutes"}}
        end
    end;

# The CPU allowance now (spec decisions 2, 3 and 6 of the base and burst), or null while
# capacity.json sets no base_cores or no reading has said what to count: {left, of (the allowance in
# force), base (the cores it fills at), unread (the counters that could not be read), limited (when
# the host's limit in force began, or null), record}, the record being what team-level tick writes
# to level/allowance.json: {schema: "allowance/1", at, left, shrink, limited, episode, figure
# (allowance_core_hours as read), burst, counters}, left in core-hours and counters in CPU seconds,
# shrink, limited and episode as host_limit gives them. $in: {host (capacity_samples'), record (that
# file's text, "" with none), counted (the reading's, as capacity_reading gives it), counters
# (allowance.awk's output), runs (the run table's entries), costs_lines (costs.jsonl's text), boot
# (boot_time's, 0 when unread), level (level.jsonl's level now), now, cpus}. It fills at the
# machine's base, and at level minor at the lower of it and minor_share of the cores.
# A counter lower than the record's counts whole, as a new one does, and a clock put back is no
# time.
# The record's burst is what the quota is worked out from (burst_cores), {on, base_since,
# base_seconds, containers, side}:
#   on            false from the look that finds left at 0 or less to the one that finds it at a
#                 twentieth of the allowance in force or more
#   base_since    the look from which being off has held a limit (burst_cores' each) under what it
#                 would be at the level while on; null while it holds none under it, as while on, or
#                 at a level that gives the base and the ceiling alike
#   base_seconds  the seconds it did so before base_since, so that the time it has up to <t> is
#                 base_seconds, plus <t> less base_since where there is one
#   containers    the containers' mean use in cores between the record before and this one
#   side          the coordinator's side's, likewise: teamd's service, the lead slice and the
#                 processes counted by pid that are neither team's nor the gate's
#   off_since     the look from which on has been false; null while on
#   held          only after a look that could not set the quota (unset_quota)
# With no record before, containers and side are 0; at one within a second of the record before,
# they are that record's.
def capacity_allowance($s; $in):
  def shown: . * 10000 | round / 10000;
  if $s.base_cores == null or $in.counted == null then null
  else
    (if $in.record == "" then null
     else ($in.record | try fromjson catch null) as $r
       | if ($r | type) == "object" and ($r.left | type) == "number" and ($r.counters | type) == "object"
            and (try ($r.at | fromdateiso8601) catch null) != null then $r
         else "team-capacity: the allowance's record is unreadable, so it starts at half\n" | stderr | null
         end
     end) as $record
    | [$in.counters | split("\n")[] | select(. != "") | split("\t")
       | {key: .[0], value: (.[1] // "" | if . == "" then null else tonumber / 1e6 end)}] as $read
    | (([$read[] | select(.value != null)] | from_entries) + ($in.counted.procs // {})) as $now
    | [$read[] | select(.value == null) | .key] as $unread
    | (if $in.counted.os == "macos" then runs_charge($record; $in) else {used: 0, counters: {}} end) as $runs
    | host_limit($s; $record; $in.host; $in.now) as $host
    | ($s.allowance_core_hours * $host.shrink) as $of
    # The floor is from the machine's figures, not the shrunk allowance: an interval's overrun is
    # never forgiven.
    | (- ([$s.allowance_core_hours / 10, (($s.ceiling_cores // ceiling_default($in.cpus)) - $s.base_cores) / 12] | max)) as $floor
    | (($record.burst | objects) // {}) as $was
    | (if $record == null then null else [0, $in.now - ($record.at | fromdateiso8601)] | max end) as $since
    | [$now | to_entries[] | .key as $key | ($record.counters[$key] // 0) as $then
       | {key: $key, value: (.value | if . >= $then then . - $then else . end)}] as $deltas
    | def mean_cores(of_side): ([$deltas[] | select(.key | of_side) | .value] | add // 0) / $since;
    (if $in.level == "minor" and $in.cpus > 0
     then $in.level | figure_budget($s; $s.base_cores; $in.cpus).amount
     else $s.base_cores end) as $base
    | (if $record == null then $of / 2
       else ([0, $in.now - ($record.at | fromdateiso8601)] | max / 3600) as $hours
         | ([$deltas[].value] | add // 0) as $counted
         # Docker gives macOS the containers' CPU now and no counter, so it stands for the time
         # since the record that the machine was on, 10 minutes at most: two of tick's looks.
         | ($counted + $runs.used
            + $in.counted.cores * ([0, ([600, $in.now - ([($record.at | fromdateiso8601), $in.boot] | max)] | min)] | max)) as $used
         | [$floor, ([$of, $record.left + $base * $hours - $used / 3600] | min)] | max
       end | shown) as $left
    | (if $left <= 0 then false elif $left >= $of / 20 then true else $was.on != false end) as $on
    | (burst_cores($s; $in.level; {on: $on, limited: $host.limited}; $in.cpus).each
       < burst_cores($s; $in.level; null; $in.cpus).each) as $lowered
    | (try ($was.base_since | fromdateiso8601) catch null) as $since_lowered
    | (if $record == null then {containers: 0, side: 0}
       elif $since < 1 then {containers: ($was.containers // 0), side: ($was.side // 0)}
       else {containers: (if $in.counted.os == "macos" then $in.counted.cores
                          else mean_cores(startswith("container:")) end | shown),
             side: (mean_cores(. == "teamd" or . == "lead"
                      or (startswith("proc:") and (IN($in.counted.worker_procs // [] | .[]) | not))) | shown)}
       end) as $means
    | {on: $on,
       off_since: (if $on then null else $was.off_since // ($in.now | floor | todate) end),
       base_since: (if $lowered | not then null elif $since_lowered != null then $was.base_since
                    else $in.now | floor | todate end),
       base_seconds: ((($was.base_seconds | numbers) // 0)
                      + if ($lowered | not) and $since_lowered != null
                        then [0, ($in.now | floor) - $since_lowered] | max else 0 end)} as $state
    | {left: $left, of: ($of | shown), base: $base, unread: $unread, limited: $host.limited,
       record: {schema: "allowance/1", at: ($in.now | floor | todate), left: $left, shrink: $host.shrink,
                limited: $host.limited, episode: $host.episode, figure: $s.allowance_core_hours,
                burst: ($state + $means),
                counters: ((($record.counters // {}) | with_entries(select(.key | IN($unread[]))))
                           + ($in.counted.in_runs // {}) + $now + $runs.counters)}}
  end;

# The burst of the allowance's record from that file's text <.> (capacity_allowance's), with the
# record's limited while the host limits the machine, and held's on and limited over both
# (unset_quota); null with no record that can be read.
def stored_burst:
  (try (fromjson | (.burst | objects // {}) + if .limited != null then {limited} else {} end
    | . + (.held // {})) catch null) // null;

# The record <.> (capacity_allowance's) of a look that could not set the quota, after the record
# before, that file's text <$was>. When that one held the base (burst off, or the host's limit), the
# burst keeps its times and means, and held, its {on, limited}, until a look sets the quota. Else
# <.> stands, so new work waits on what this look worked out, and a run that fails then may be told
# it was slowed when the slice never took the limit.
def unset_quota($was):
  ($was | stored_burst) as $then
  | if $then == null or ($then.on != false and $then.limited == null) then .
    else .burst += ($then | {off_since, base_since, base_seconds, containers, side}
                   + {held: {on: (.on != false), limited: .limited}})
    end;

# The parts of the team's steady use, its use but for heavy work, of each of the readings <readings>
# that has them, as [{at (seconds), seconds (the time the parts are means over), sessions,
# containers, coordinator}], the parts in cores.
def steady_samples($readings):
  [$readings[] | select(.cpu.steady != null) | {at: (.at | fromdateiso8601), seconds: .cpu.seconds} + .cpu.steady];

# The team's steady use over the <$over> seconds up to <$t> (seconds) by <samples>
# (steady_samples'), each weighted by the time it covers: {sessions, containers, coordinator, cores
# (their sum), covered (those seconds)}, all 0 with none.
def steady_use($samples; $t; $over):
  [$samples[] | select(.at > $t - $over and .at <= $t + 60)] as $window
  | ($window | map(.seconds) | add // 0) as $covered
  | def mean(f): if $covered == 0 then 0 else ($window | map(f * .seconds) | add) / $covered end;
    {sessions: mean(.sessions), containers: mean(.containers), coordinator: mean(.coordinator), covered: $covered}
  | . + {cores: (.sessions + .containers + .coordinator)};

# A role's estimate in cores, from the session cost lines <lines> (parsed): 0.15 until 5 of the
# role's sessions seen for 15 minutes or more have a line, then the 90th percentile of the CPU
# seconds over the seconds of the last 20 of those.
def session_cores($lines; $kind):
  [$lines[]
   | select(.kind == $kind and (.cpu_seconds | type) == "number" and (.seconds | type) == "number" and .seconds >= 900)
   | .cpu_seconds / .seconds][-20:]
  | if length < 5 then 0.15 else p90 end;

# Since when the steady use has left no room for a session of 0.15 cores under <$share>: the time of
# the earliest of the unbroken run of latest samples whose 15 minutes did, each at most 15 minutes
# before the one after it and the newest before <now>; null when there is none.
def team_full_since($samples; $share; $now):
  ([$samples[] | select(.at <= $now + 60)] | reverse) as $newest_first
  | (first(range(0; $newest_first | length) as $i
       | (if $i == 0 then $now else $newest_first[$i - 1].at end) as $after
       | select($after - $newest_first[$i].at > 900
           or steady_use($samples; $newest_first[$i].at; 900).cores + 0.15 <= $share + 1e-9)
       | $i)
     // ($newest_first | length)) as $run
  | if $run == 0 then null else $newest_first[$run - 1].at | todate end;

# Why a new session has to wait for the team's own sake, the one judge of it: null with no
# base_cores or with room, else {why, says, comes (what makes room), since (or null), and for
# "team" open (the task sessions in the newest reading)}. From $in:
# {kind (session:<role>, or "" for one of no named role), readings (stored_readings' .readings),
# admitted (admitted.json's entries), costs (the cost lines' text), record (the allowance record's
# text), cpus (the machine's, or null), now (seconds)}, the settings <s> and the recorded level
# <level>.
#   why "team"       the steady use, with each session admitted in the last 15 minutes counted as
#                    the larger of its estimate and its use, leaves no room under session_share of
#                    the base for the session's estimate
#   why "allowance"  the limit is the base, the allowance spent or the host limiting the machine,
#                    so sessions and runs share it
# A session admitted is the one of its task and role first seen since, in the newest reading.
def team_waits($s; $level; $in):
  if $s.base_cores == null then null else
  ($in.readings[-1] // null) as $newest
  | ([$in.readings[] | select(.cpu != null)][-1] // null) as $cpu
  | ($level | figure_budget($s; $s.base_cores; $cpu.cpu.cpus // $in.cpus).amount) as $base
  | ($s.session_share * $base) as $share
  | (if $newest == null then $in.now else $newest.at | fromdateiso8601 end) as $read
  | first_seen($in.readings) as $seen
  | [$in.costs | split("\n")[] | select(contains("\"session:")) | fromjson? | objects] as $lines
  | steady_samples($in.readings) as $samples
  | steady_use($samples; $in.now; 900) as $use
  | (reduce ([$in.admitted[] | select((.kind | startswith("session:")) and $in.now - (.at | fromdateiso8601) < 900)]
       | sort_by(.at)[]) as $a
      ({left: [$newest.tasks // [] | .[] | .task as $task | .sessions[] | {task: $task, role, cpu_seconds, id}],
        used: 0, counted: 0};
       ($a.at | fromdateiso8601) as $at
       | (first(.left[] | select("session:\(.role)" == $a.kind and .task == $a.task and $seen[.id] >= $at)) // null) as $its
       | session_cores($lines; $a.kind) as $estimate
       | if $its == null then .counted += $estimate
         else .left -= [$its] | .used += $its.cpu_seconds
           | .counted += ([$estimate, $its.cpu_seconds / ([60, $read - $at] | max)] | max)
         end)) as $recent
  # What the admitted sessions used is in the mean already, so it comes out before they are counted.
  | (([0, $use.cores - (if $use.covered == 0 then 0 else $recent.used / $use.covered end)] | max)
     + $recent.counted) as $steady
  | ($in.record | stored_burst) as $burst
  | if $steady + session_cores($lines; $in.kind) > $share + 1e-9 then
      {why: "team",
       says: ("the team's base is full: its sessions, containers and coordinator use \($steady | hundredths | cores_text), "
              + "and new sessions stop at \($share | hundredths) of the base of \($base | hundredths)"),
       comes: "room comes when a session ends",
       since: team_full_since($samples; $share; $in.now),
       open: ([$newest.tasks // [] | .[].sessions[]] | length)}
    elif $burst.limited != null then
      {why: "allowance",
       says: "the host limits this machine since \({at: $burst.limited} | capacity_clock), so sessions and runs share the base",
       comes: "room comes when it lifts", since: $burst.limited}
    elif $burst.on == false then
      ((((try ($in.record | fromjson) catch null) | objects) // {})
       | {left, of: ($s.allowance_core_hours * (.shrink // 1))}) as $allowance
      # The limit is the ceiling again once a twentieth of the allowance is left.
      | (if $allowance.left == null then null else $allowance.of / 20 - $allowance.left end) as $short
      | $cpu.cpu.team as $team
      | {why: "allowance", says: "the allowance is spent, so sessions and runs share the base",
         comes: (if $short == null or $team == null then "room comes when it refills"
                 elif $short <= 0 then "room comes once the level step raises the quota"
                 elif $team >= $base then "none refills while the team uses its whole base"
                 else "room comes in \(refill_time($short; $base - $team)) at the present use" end),
         since: $burst.off_since}
    else null end
  end;

# The waiting run of <$in>.runs (the run table's entries) that has waited longest for allowance, at
# 60 minutes or more, as {run, says}; null with no base_cores or no such run. $in also has readings
# (stored_readings' .readings), cpus (the machine's, or null), now (seconds) and open (the open
# tasks, [{task, phase}]); <s> the settings and <level> the recorded level. says names the run, what
# the last hour refilled of the base, the steady use by part against its share, and the tasks with a
# session to stow, those planning first and then those building.
def allowance_wait($s; $level; $in):
  [$in.runs[] | select(.state == "waiting")
   | .waited = (.short_seconds // 0)
       + (if .short_since == null then 0 else [0, $in.now - (.short_since | fromdateiso8601)] | max end)
   | select(.waited >= 3600)] as $long
  | if $s.base_cores == null or $long == [] then null else
    ($long | max_by(.waited)) as $run
  | ([$in.readings[] | select(.cpu != null)][-1] // null) as $cpu
  | ($level | figure_budget($s; $s.base_cores; $cpu.cpu.cpus // $in.cpus).amount) as $base
  | steady_samples($in.readings) as $samples
  | steady_use($samples; $in.now; 3600) as $hour
  | steady_use($samples; $in.now; 900) as $use
  | ([$in.readings[-1].tasks // [] | .[] | select(.sessions != []) | .task]) as $with
  | ([("planning", "building") as $phase
      | [$in.open[] | select(.phase == $phase and (.task | IN($with[])))] | sort_by(.task[1:] | tonumber)[]
      | "\(.task) (\(.phase))"]) as $stow
  | {run: $run.id,
     says: ("a run has waited \($run.waited / 60 | floor) min for the CPU allowance: \($run.label) (\($run.kind))"
            + (if ($run.task // "") == "" then "" else " of \($run.task)" end)
            + (if $hour.covered == 0 then "; no reading gives the steady use"
               else "; the last hour refilled \([0, $base - $hour.cores] | max | hundredths) core-hours; the steady use is \($use.cores | hundredths) cores (sessions \($use.sessions | hundredths), containers \($use.containers | hundredths), coordinator \($use.coordinator | hundredths)) against its share of \($s.session_share * $base | hundredths) of the base of \($base | hundredths)" end)
            + (if $stow == [] then "; no task planning or building has a session to stow"
               else "; the tasks to stow, planning first: \($stow | join(", ")); nothing was stowed" end))}
  end;

# Whether that file's text <.> says the host's limit was in force at some time from <$start> on: it
# is, the slice still holds it (unset_quota), or it was lifted since.
def host_limited_since($start):
  try (fromjson | .limited != null or .burst.held.limited != null
    or (.episode.lifted | fromdateiso8601) >= $start) catch false;

# The seconds the burst <.> (stored_burst's) says a limit has been held at the base, by the spent
# allowance or the host's limit, up to <$now> (capacity_allowance's base_since and base_seconds), 0
# for none.
def base_time($now):
  if . == null then 0
  else ((.base_seconds | numbers | floor) // 0)
    + ([0, ($now | floor) - (try (.base_since | fromdateiso8601) catch ($now | floor))] | max)
  end;

# The last line of a run that failed after the limit was the base for <$slowed> of its <$seconds>,
# each as its nearest whole minute, at least 1, naming the host's limit with <$host>, else the spent
# allowance.
def slowed_line($slowed; $seconds; $host):
  def minutes: [1, (. / 60 | round)] | max;
  "this run was slowed for \($slowed | minutes) of its \($seconds | minutes) minute\(if ($seconds | minutes) == 1 then "" else "s" end), since \(if $host then "the host limited this machine" else "the allowance was empty" end): a time limit in it may be what failed, so run it again before you read it as a broken test";

# team-capacity status --json's object (team-capacity/1) from $in: {given, machine ("" for none),
# level (level_current's), costs (capacity_costs' array), runs (the run table's entries),
# admitted (the admissions kept), readings (readings.jsonl's lines, an array of strings) or samples
# (capacity_samples' of those), now, kept_at (as capacity_reservations takes it), freed (session
# ids), cpus (the machine's cores, 0 when they cannot be counted), record (the allowance's record's
# text, "" with none), allowance (null, or capacity_allowance's $in but for what is named above)}.
def capacity_status_object($in):
  ($in.samples // capacity_samples($in.readings)) as $samples
  | $samples.reading as $r
  | ($in.given | capacity_settings) as $s
  | capacity_reservations({reading: $r, seen: $samples.seen, costs: $in.costs, settings: $s, runs: $in.runs,
                           admitted: $in.admitted, now: $in.now, kept_at: $in.kept_at,
                           freed: $in.freed}) as $items
  | reserved_split($items) as $split
  | {schema: "team-capacity/1", machine: ($in.machine | select(. != "") // null), settings: $s,
     stale: ($r == null or ($r.at | fromdateiso8601) < $in.now - 900), reading: $r,
     reserved: ($split + {items: $items}), room: capacity_room($s; $in.level; $r; $split.bytes),
     cores: capacity_cores($s; $in.level.level; $in.record // "" | stored_burst; $samples; $in.costs; $in.runs;
                           $in.cpus; $in.now),
     allowance: (if $in.allowance == null then null
                 else capacity_allowance($s; $in.allowance
                                             + {record: ($in.record // ""), host: $samples.host, level: $in.level.level, now: $in.now,
                                                cpus: ($r.cpu.cpus // $in.cpus), runs: $in.runs})
                   | if . == null then null else . + {held: (.of as $of | $in.runs | runs_held($in.costs; $of))} end
                 end)};

# The estimate a waiter's run is admitted at ($costs as capacity_costs gives it), {bytes, unknown}:
# unknown, its kind's size is not learned yet, as it has fewer than 5 samples of its own; bytes, its
# kind's estimate, and while unknown no more than its seed_kind's.
def waiter_estimate($costs; $s):
  (.kind as $kind | .seed_kind as $from
   | kind_estimate($costs; $s; $kind; null) as $own
   | ($own.source != "learned") as $unknown
   | {unknown: $unknown,
      bytes: (if $from != null and $unknown
              then [$own.bytes, kind_estimate($costs; $s; $from; null).bytes] | min
              else $own.bytes end)});

# The cores a waiter's run is admitted with ($costs as capacity_costs gives it): its kind's, and
# while that kind has not learned its own no more than its seed_kind's.
def waiter_cores($costs; $s):
  (.kind as $kind | .seed_kind as $from
   | kind_cores($costs; $s; $kind) as $own
   | if $from != null and (any($costs[]; .kind == $kind and .cores_source == "learned") | not)
     then [$own, kind_cores($costs; $s; $from)] | min
     else $own end);

# The answer the newest pass <pass> (capacity/runs/pass's object, or null) still gives the entry
# <id> at <now>, or null when it gives none: {result, says}.
def pass_answer($pass; $id; $now):
  if $pass == null or (($pass.at | fromdateiso8601) as $at | $now - $at < 0 or $now - $at >= pass_fresh_for)
     or ($pass.reasons | has($id) | not) then null
  else {result: (if $pass.level_none then "none" else "wait" end), says: $pass.reasons[$id]} end;

# The relief of a moment of critical memory pressure, from the run table's entries: {id, kind,
# task, why, pressure}, the run to stop, or null with no admitted entry. <prior> is the last relief
# still recent enough to compare with, or null: with <figure> below its pressure nobody is named
# (id and why null). That a falling figure names nobody is a heuristic: it takes the stall to have
# ended.
def relief($prior; $figure):
  [.[] | select(.state == "admitted")] as $live
  | if $live == [] then null
    elif $prior != null and $figure < $prior.pressure then {id: null, why: null, pressure: $figure}
    else
      ([$live[] | select(.estimate_bytes != null and .peak > .estimate_bytes)]
       | max_by(.peak - .estimate_bytes)) as $over
      | ($over // ($live | sort_by(.admitted, .since, .id) | last))
      | {id, kind, task, pressure: $figure,
         why: ("the machine is under critical memory pressure and "
               + if $over == null then "it was the last admitted"
                 else "this run is \(.peak - .estimate_bytes | gib) over its estimate of \(.estimate_bytes | gib)" end)}
    end;

# One pass over the run table, from $in: {status (team-capacity status --json's object, made with
# the runs below), costs (capacity_costs' array), runs (the run table's entries, live ones only), id
# (the asker, a waiting entry), avail (the machine's available memory now, bytes), pressure (the
# machine's memory pressure now: "normal", "warn" or "critical"), now}. It gives {result, says,
# admitted, short, pass}: result "admitted", "wait" or "none" (the level) for the asker, or
# "unjudged" with no reading to take a share of; says the asker's line; admitted [{id,
# estimate_bytes, cores, unsized}], every entry this pass admits; short the ids of the waiting
# entries the allowance does not cover, none while the host limits the machine or every entry is
# refused alike, or null with no reading to judge by; and pass the pass file's object, or null.
# A heavy run of a size not known, its estimate over the room with no run live, is estimated at that
# room while it is test_gib or more (unsized): else it would never be admitted, so never be sampled.
def capacity_pass($in):
  $in.status as $status | $status.room as $room | $status.settings as $s | $status.reading as $r
  | $in.id as $id
  | [$in.runs[] | select(.state == "waiting")] as $waiting
  | ($in.now | floor | todate) as $at
  | [$in.runs[] | select(.state == "admitted") | .label] as $admitted_runs
  | ($in.pressure == "warn") as $warn
  # short: the waiting entries judged and not covered by the allowance while the host does not limit
  # the machine, whose wait adds up toward the alert.
  | def done($result; $says; $admitted; $reasons; $short):
      {result: $result, says: $says, admitted: $admitted, short: $short,
       pass: {at: $at, level_none: ($result == "none"), reasons: $reasons}};
    ([$waiting[] | select(.id == $id) | .kind][0]) as $asked
  # Every waiting entry refused alike, each in says of its kind.
  | def refused($result; says): done($result; ($asked | says); []; ($waiting | map({(.id): (.kind | says)}) | add // {}); []);
    if $room.level == "none" then
      refused("none"; "no room for \(.): the team is at level none: nothing starts; room comes when \(if $room.mode == "auto" then "the level rises" else "Daniel raises the level" end)")
    elif $r == null or $room.budget_bytes == null then
      {result: "unjudged", says: "no reading of the machine's load, so no share to admit \($asked) by: team-capacity sample says why it takes none", admitted: [], short: null, pass: null}
    elif $in.pressure == "critical" then
      refused("wait"; "no room for \(.): the machine is under critical memory pressure, so no run starts; room comes when it eases")
    elif $warn and ($admitted_runs | length) >= runs_under_warn then
      refused("wait"; "no room for \(.): the machine is under memory pressure (warn), so runs go one at a time, and \($admitted_runs[0]) is running")
    else
      # What the team reserves, the items status --json lists: what is promised to what is not a
      # run, and what each live run holds, never below its use.
      ([$status.reserved.items[] | select(.part | IN("stacks", "gates", "admissions", "coordinator")) | [.bytes - (.use_bytes // 0), 0] | max] | add // 0) as $claims
      | ($status.reserved.items | live_runs) as $live
      | ([$live[] | .bytes] | add // 0) as $holds
      | ([$live[] | .bytes - .use_bytes] | add // 0) as $growth
      # The coordinator's claim is what of its item its use does not fill, so the part of that use
      # outside memory.team is added here.
      | (([$r.memory.team + ($r.memory.team_swap // 0) - ([$r.runs[]? | .memory // 0] | add // 0), 0] | max)
         + (if $s.memory_gib != null then $r.memory.lead_outside // 0 else 0 end)) as $team
      # memory_gib is the whole budget: nothing is kept free beyond it, and no share is taken.
      | (if $s.memory_gib != null then 0 else $s.reserve_gib * 1073741824 end) as $reserve
      | (if $s.memory_gib != null then $room.budget_bytes else $room.share * $r.memory.total end) as $level_bytes
      | ($level_bytes - $team - $claims) as $share_idle
      | ([($in.avail + ([$in.runs[] | select(.state == "admitted") | .use] | add // 0) - $reserve - $claims), $share_idle] | min) as $idle
      # growth is what the live runs, and the ones this walk has let in, may still grow by; holds
      # and cores what they hold in all. aside is the held exclusive waiter, part of all three and
      # not yet live.
      | $status.cores.limit as $limit
      | ($status | allowance_gate) as $gate
      | reduce ($waiting | sort_by([.asked == null, .asked, .id])[]) as $w
          ({holds: $holds, growth: $growth, cores: ($in.runs | runs_cores($in.costs; $s)), runs: ($live | length),
            held: ($gate.held // 0),
            aside: null, admitted: [], reasons: {}, short: [],
            exclusive: ([$in.runs[] | select(.state == "admitted" and .exclusive) | .label][0]), behind: null, fitting: 0};
           ($w.id == $id or ($w.exclusive | not)) as $takes
           | (if $w.asked == null then 0 else $in.now - ($w.asked | fromdateiso8601) end) as $waited
           | ($w | waiter_estimate($in.costs; $s)) as $full
           | ($w.exclusive and $full.unknown and $full.bytes > $idle
              and $full.bytes > $s.test_gib * 1073741824) as $unknown
           | ($unknown and $idle >= $s.test_gib * 1073741824) as $unsized
           | (if $unsized then $idle | floor else $full.bytes end) as $e
           | ($w | waiter_cores($in.costs; $s)) as $c
           # What the walk has let in holds allowance too, so the next is judged over it.
           | (if $gate == null then 0 else $w | run_hold($in.costs; $gate.of) end) as $h
           | (.held) as $held
           | ($gate == null or ($gate.at_ceiling and (($gate.left - $held - $h) * 10000 | round) >= 0)) as $covered
           | ($limit - .cores) as $spare
           # A run that is alone always fits by cores, so one larger than the limit runs too.
           | ((.runs == 0 and .fitting == 0) or (($spare - $c) | hundredths) >= 0) as $cores_fit
           | ($in.avail - $reserve - $claims - .growth) as $free
           | ($share_idle - .holds) as $shared
           | ([$free, $shared] | min) as $fits
           | (if $gate != null and $gate.limited == null and ($covered | not) then .short += [$w.id] else . end)
           | if $gate.limited != null then
               # Nothing starts, so no run waits behind another.
               .reasons[$w.id] = "no room for \($w.kind): " + ($gate | limited_says)
             elif .behind != null then
               .reasons[$w.id] = "no room for \($w.kind) yet: it waits behind \(.behind)"
             elif $w.exclusive and .exclusive != null then
               .reasons[$w.id] = "no room for \($w.kind) yet: heavy runs go one at a time, and \(.exclusive) is running or next"
             elif $covered and $e <= $fits and $cores_fit then
               (if $w.exclusive then .exclusive = $w.label else . end)
               # Under warn the walk ends here once no further run may start, whether this one is
               # admitted now or held for its own asking.
               | .fitting += 1
               | (if $warn and ($admitted_runs | length) + .fitting >= runs_under_warn
                  then .behind = "\($w.label) (\($w.kind))" else . end)
               | .holds += $e | .growth += $e | .cores += $c | .held += $h
               | if $takes then
                   .runs += 1 | .admitted += [{id: $w.id, estimate_bytes: $e, cores: $c, unsized: $unsized,
                                  says: "admitted \($w.kind): \(if $unsized
                                    then "its size is not known yet, so it starts alone, held at the \($e | gib) free for runs"
                                    else "it needs \($e | gib), \([$fits, 0] | max | gib) free for runs before it" end)"}]
                 else
                   .aside = {bytes: $e, cores: $c, hold: $h, name: "\($w.label) (\($w.kind))"}
                   | .reasons[$w.id] = "\($w.kind) fits, and is admitted at its own asking" end
             else
               # A waiter hears of the allowance before memory and cores, and of memory before
               # cores.
               .reasons[$w.id] = if $covered | not then
                   "no room for \($w.kind): " + (.aside as $aside
                     | $gate | allowance_says($held - ($aside.hold // 0);
                         if $aside == null then "" else ", \($aside.hold | hundredths) set aside for \($aside.name), which is next" end;
                         "this run needs \($h | hundredths)"; $held + $h))
                 elif $e > $fits then
                   "no room for \($w.kind): \(
                       if $unsized then "its size is not known yet, so it starts alone, held at the \($e | gib) free for runs with none live"
                       elif $unknown then "its size is not known yet, so it starts alone once at least \($s.test_gib * 1073741824 | gib) (test_gib) is free for runs with none live"
                       else "it needs \($e | gib)" end), and \([$fits, 0] | max | gib) is free for runs now"
                     + (if $shared < $free
                        then ", bound by \(if $s.memory_gib != null then "the team's memory budget" else "the level's share" end): \([$shared, 0] | max | gib) of \($room.level)\($room.share | percent_note) left"
                        else ": \($in.avail | gib) available, \(if $s.memory_gib != null then "" else "\($s.reserve_gib) GiB kept free, " end)\($claims | gib) promised to stacks, the gate\(if $s.memory_gib != null then ", new sessions and the coordinator's side" else " and new sessions" end), \(.growth - (.aside.bytes // 0) | gib) held for \(.runs) live run(s)\(if .aside == null then "" else ", \(.aside.bytes | gib) set aside for \(.aside.name), which is next" end)" end)
                     + "; room comes when a run ends or memory frees"
                 else
                   "no room for \($w.kind): it needs \($c | cores_short), and \([$spare, 0] | max | one_decimal) of \($limit | one_decimal) are free for runs now: \($status.cores.overbook) x \($status.cores.base | one_decimal) cores, \(.cores - (.aside.cores // 0) | one_decimal) held by \(.runs) live run\(if .runs == 1 then "" else "s" end)\(if .aside == null then "" else ", \(.aside.cores | one_decimal) set aside for \(.aside.name), which is next" end); room comes when a run ends"
                 end
               # Cores always fit an idle machine, so only memory says whether this one would.
               | if $waited >= waiter_starved_after and $e <= $idle then
                   .behind = "\($w.label) (\($w.kind)), which has waited \($waited / 60 | floor) min for \(if $covered | not then "\($h | hundredths) core-hour\(if ($h | hundredths) == 1 then "" else "s" end) of allowance" elif $e > $fits then $e | gib else $c | cores_short end)"
                 else . end
             end)
      | . as $walk
      | ([$walk.admitted[] | select(.id == $id)][0]) as $got
      | done(if $got != null then "admitted" else "wait" end; ($got.says // $walk.reasons[$id]);
             [$walk.admitted[] | del(.says)]; $walk.reasons; $walk.short)
    end;

# team-level status --json's object (team-level/1) from the current mode and level <now>
# (level_current's), team-capacity status --json's object <c>, its cpu_load among it, the stored
# readings <readings> (stored_readings' .readings) and the machine's cores <cpus>. Its says names a
# time, so the jq process's TZ is Daniel's (level_says).
def level_state($now; $c; $readings; $cpus):
  $c.settings as $s | $c.reading as $r
  | [$readings[] | select(.cpu != null)][-1] as $cpu
  | capacity_budget($s; $now.level; $r; $cpu; $cpus) as $budget
  | {schema: "team-level/1", machine: $c.machine, mode: $now.mode, level: $now.level, share: $budget.share,
     budget: ($budget | del(.share)), reserved_bytes: $c.reserved.bytes,
     reserved_split: ($c.reserved | with_entries(select(.key as $k | reserved_parts | index($k)))), reserved: $c.reserved.items,
     use: {memory_bytes: (if $r == null then null else $r.memory.team + ($r.memory.team_swap // 0) end),
           swap_bytes: (if $r == null then null else $r.memory.team_swap // 0 end), cores: ($r.cpu.team // null)},
     reading: (if $r == null then null
               else {at: $r.at, total: $r.memory.total, others_memory: $r.memory.others,
                     team_tmpfs: ($r.memory.team_tmpfs // 0),
                     cpus: ($cpu.cpu.cpus // null), others_cores: ($cpu.cpu.others // null)} end),
     settings: ($s | del(.from)), cpus: $cpus, cpu_load: $c.cpu_load, last_change: $now.last_change}
  | . + {says: level_says};

# Whether the directory <cwd> is the worktree <wt> or below it.
def within($wt): . as $cwd | $wt != null and ($cwd == $wt or ($cwd | startswith($wt + "/")));

# Tasks as words: "T171", "T171 and T174", "T1, T2 and T3".
def task_words: if length < 2 then join("") else "\(.[:-1] | join(", ")) and \(.[-1])" end;

# The stow plan and the resume plan, team-capacity plan's object, from $in: {settings, current
# (level_current's {mode, level, last_change}), readings (the stored readings, oldest first), costs
# (capacity_costs' array), runs, admitted, now (as capacity_reservations takes them), tasks
# (ledger.jq's plan_tasks: each open task's opened, finished sessions, stowing, stowed, refused and
# walk), sessions (the session list, claude agents --json's), cpu_load (cpu_load's object, the load
# now)}:
#   budget     the memory budget at the level, from the newest reading (0 at none, null with no
#              reading above none)
#   reserved   what the newest reading reserves (capacity_reservations' total)
#   over       reserved above the budget, or at none any task with a live worker or a running
#              stack; false with no budget
#   confirmed  over, and so was the reading before it, or the last level change is newer than that
#              reading (or there is none before it): one spike never stows a task
# While confirmed, the steps that bring it under, each with what it frees (bytes, the reservations
# it ends, the room for runs taken again over the items left):
#   stop_sessions  [{task, role, session, frees}]: each finished session, by task number
#   stop_stacks    [{task, name, worktree, frees}]: each running team dev stack of an open task
#                  that no busy session (interactive ones too) works in, its worktree or below,
#                  and whose task's walk does not count now
#   stow           [{task, opened, frees}]: the open tasks with a live worker or reservations left,
#                  the most recently opened first and any whose walk counts now after every other,
#                  until what is left fits the budget; at none every one. A task with a stow
#                  under way (its stowing standing) is never named, and what it holds counts as
#                  freed already, so no other task stows in its place
#
# and the resume plan, whatever the budget: resume [{task, stowed, roles, needs, fits, hold}], each
# task stowed, waiting to resume (for the level or a handoff, or its stow failed), oldest stow
# first, needs its roles' session estimates, fits whether needs fits beside what is reserved now
# (never at none), and hold what keeps it from being relaunched (ledger.jq's stow_hold), or null;
# and launch [{task, refused, roles, cause, needs, fits, hold}] alike, each task whose launches were
# refused for room or for the week (ledger.jq's refused_launches, cause room or limit, the latest
# refusal's), oldest refusal first; neither lists a task with a stow under way. While the cores are
# full (cpu_load, which the plan carries), fits is false too on each resume entry and on each launch
# entry whose first role, the one level-launch names, is new work (refused.new); each entry is
# weighed alone, so one held this way holds no other back. While the week is held (week,
# capacity_week's object, which the plan carries), every resume and launch entry's fits is false.
# Each step list is [] when not confirmed.
def capacity_plan($in):
  $in.settings as $s | $in.current as $current
  | ($in.readings | .[-1]) as $r
  | ($in.readings | if length > 1 then .[-2] else null end) as $prev
  | def budget($reading):
      if $current.level == "none" then 0
      else capacity_budget($s; $current.level; $reading; null; 0).memory_bytes end;
    def drop(f): map(select(f | not));
  ([$in.tasks[] | {key: .task, value: .}] | from_entries) as $open
  | [$in.sessions // [] | .[] | (.name | team_session_name) as $named | select($named != null)
     | {id: (.id // (.sessionId // "" | .[:8])), task: $named.task}
     | select($open[.task] != null)] as $live
  | [$in.sessions // [] | .[] | select(.status == "busy") | .cwd // empty | strings] as $busy
  # The tasks stowed at or after <reading> with no live session, whose sessions, stacks and
  # admissions the reading and admitted.json still hold until the next reading: left out, so a
  # stowed task is never named again, nor its stale use stowed for in another's place. At level
  # none the coordinator's side is left out too: no stop or stow frees it.
  | def gone($reading):
      [$in.tasks[] | select(.stowed_since != null and $reading != null
          and (.stowed_since | fromdateiso8601) >= ($reading.at | fromdateiso8601)) | .task]
      - [$live[].task];
    def items($reading):
      gone($reading) as $g
      | capacity_reservations({
          reading: (if $reading == null then null
                    else $reading | .tasks = [.tasks // [] | .[] | select(.task | IN($g[]) | not)]
                      | .stacks = [.stacks // [] | .[] | select((.task // "") | IN($g[]) | not)] end),
          readings: $in.readings, costs: $in.costs, settings: $s, runs: $in.runs,
          admitted: [$in.admitted[] | select((.task // "") | IN($g[]) | not)], now: $in.now})
      | if $current.level == "none" then drop(.part == "coordinator") else . end;
  largest_run($in.costs; $s) as $largest
  # Over budget, and what a stop or stow frees, count the room kept for runs at one test run:
  # admission alone keeps a heavy run's.
  | largest_test($in.costs; $s) as $stowed_for
  | items($r) as $items
  | budget($r) as $budget
  | ($items | reserved_total($largest)) as $reserved
  | [$in.tasks[] | .task as $task | .finished[] | {task: $task, role, session}] as $finished
  | gone($r) as $gone
  | [$r.stacks // [] | .[]
     | select(.class == "team" and .kind == "dev" and $open[.task // ""] != null and .worktree != null
              and (.task | IN($gone[]) | not) and ($open[.task].walk | not))
     | . as $stack | select(all($busy[]; within($stack.worktree) | not))] as $idle
  | [$in.tasks[] | select(.stowing != null) | .task] as $stowing
  | def stowable($rest):
      [$open[] | .task as $task
       | select(.stowing == null)
       | select(any($live[]; .task == $task and (.id as $id | any($finished[]; .session == $id) | not))
                or any($rest[]; .task == $task))]
      | sort_by(.opened, (.task[1:] | tonumber)) | reverse
      | map(select(.walk | not)) + map(select(.walk));
    def over($items; $budget):
      $budget != null and (($items | reserved_total($stowed_for)) > $budget
        or ($current.level == "none" and stowable($items | drop(.part == "stacks" and (.name as $n | any($idle[]; .name == $n)))) != []));
  over($items; $budget) as $over
  | ($prev != null and over(items($prev); budget($prev))) as $prev_over
  | ($over and ($prev_over or ($current.last_change != null
       and ($prev == null or ($current.last_change.ts | fromdateiso8601) > ($prev.at | fromdateiso8601))))) as $confirmed
  # Whether roles fit is weighed by what admission counts, every task's items included, so the plan
  # never names a launch team-capacity admit would refuse (a task just stowed comes back once the
  # next reading no longer holds its sessions and its admissions' 10 minutes are past).
  | (capacity_reservations({reading: $r, readings: $in.readings, costs: $in.costs, settings: $s, runs: $in.runs,
                            admitted: $in.admitted, now: $in.now}) | reserved_total($largest)) as $admitting
  | def needs_fits($new):
      . + {needs: ([.roles[] | kind_estimate($in.costs; $s; "session:\(.)"; null).bytes] | add // 0)}
      | . + {fits: ($current.level != "none" and $budget != null and $admitting + .needs <= $budget
                    and (cpu_holds($in.cpu_load; $new) | not) and ($in.week.held | not))};
  (if $confirmed | not then {sessions: [], stacks: [], stow: []}
     else
       reduce $finished[] as $f ({rest: $items, sessions: []};
         (.rest | drop(.name == $f.session and (.kind | startswith("session:")))) as $after
         | .sessions += [$f + {frees: ((.rest | reserved_total($stowed_for)) - ($after | reserved_total($stowed_for)))}] | .rest = $after)
       | reduce $idle[] as $st (. + {stacks: []};
           (.rest | drop(.part == "stacks" and .name == $st.name)) as $after
           | .stacks += [{task: $st.task, name: $st.name, worktree: $st.worktree,
                          frees: ((.rest | reserved_total($stowed_for)) - ($after | reserved_total($stowed_for)))}] | .rest = $after)
       | .rest |= drop((.task // "") | IN($stowing[]))
       | reduce stowable(.rest)[] as $t (. + {stow: []};
           if $current.level != "none" and (.rest | reserved_total($stowed_for)) <= $budget then .
           else (.rest | drop(.task == $t.task)) as $after
             | .stow += [{task: $t.task, opened: $t.opened, frees: ((.rest | reserved_total($stowed_for)) - ($after | reserved_total($stowed_for)))}]
             | .rest = $after end)
     end) as $steps
  | {schema: "team-capacity-plan/1", mode: $current.mode, level: $current.level,
     share: ($current.level | shown_share($s)), budget: $budget,
     reserved: $reserved, over: $over, confirmed: $confirmed, cpu_load: $in.cpu_load,
     week: $in.week, stop_sessions: $steps.sessions, stop_stacks: $steps.stacks, stow: $steps.stow,
     resume: [$in.tasks[] | select(.stowed != null and .stowing == null) | .stowed.hold as $hold
              | {task, stowed: .stowed.at, roles: .stowed.roles} | needs_fits(true) | .hold = $hold]
             | sort_by(.stowed, (.task[1:] | tonumber)),
     launch: [$in.tasks[] | select(.refused != null and .stowing == null) | .refused.hold as $hold
              | .refused.new as $new | {task, refused: .refused.at, roles: .refused.roles, cause: .refused.cause}
              | needs_fits($new) | .hold = $hold]
             | sort_by(.refused, (.task[1:] | tonumber))};

# The level as the plan's texts say it: "minor (30%)".
def plan_at: "\(.level)\(.share | percent_note)";

# team-capacity plan's lines from its team-capacity-plan/1 object: while the cores are full, the
# load's words as a sentence first, and while the week is held, its words next; then the verdict,
# each step, the tasks stowed, waiting to resume, and those refused for room or for the week, a held
# one's line ending with what holds it.
def plan_text:
  def sentence: "\(.[:1] | ascii_upcase)\(.[1:]).";
  (select(.cpu_load.full) | .cpu_load.says | sentence),
  (select(.week.held) | .week.says | sentence),
  if .budget == null then "No reading of the machine's load, so no budget: nothing to plan."
  elif .over | not then "Within budget at \(plan_at): \(.reserved | gib) reserved of \(.budget | gib)\(
    if .reserved > .budget then ", counting room kept for a heavy run, which nothing stows for" else "" end): nothing to stop or stow."
  elif .confirmed | not then
    "Over budget at \(plan_at) in the newest reading only: \(.reserved | gib) reserved of \(.budget | gib); nothing stops or stows unless the next reading shows it too."
  else
    "Over budget at \(plan_at): \(.reserved | gib) reserved of \(.budget | gib).",
    (.stop_sessions[] | "  stop \(.task)-\(.role) \(.session), its work handed on: frees \(.frees | gib)"),
    (.stop_stacks[] | "  stop \(.name) of \(.task), no busy session in its worktree: frees \(.frees | gib)"),
    (.stow[] | "  stow \(.task): frees \(.frees | gib)")
  end,
  (select(.resume != []) | "Stowed, waiting to resume, oldest stow first:",
    (.resume[] | "  \(.task) (\(.roles | join(", "))): needs \(.needs | gib), \(if .fits then "fits" else "does not fit yet" end)\(
      if .hold != null then ", on hold, not relaunched: \(.hold)" else "" end)")),
  (select((.launch // []) != []) | "Refused for room or for the week, waiting to launch, oldest refusal first:",
    (.launch[] | "  \(.task) (\(.roles | join(", "))): needs \(.needs | gib), \(if .fits then "fits" else "does not fit yet" end)\(
      if .hold != null then ", on hold, not launched: \(.hold)" else "" end)"));

# What the stow plan <plan> (capacity_plan's) says must stow, for team-level's acknowledgement and
# its automatic post: "T171 and T174 stow", in task number order, or "nothing needs to stow".
def stow_words:
  if .stow == [] then "nothing needs to stow" else "\([.stow[].task] | sort_by(.[1:] | tonumber) | task_words) stow" end;
