# SOP: the team's resources

Built by T175 (2026-11-01), toward Daniel's resource levels: full, minor and none.
Since T1088 a machine's figures say what the team may use of it: a CPU base, a ceiling, an allowance and an amount of memory, all of them the whole team's ("Each machine's figures" below).
`team-capacity --help` and `team-level --help` are the exact reference for their commands and the settings, `~/.config/agent-team/capacity.json`; this SOP says why the team's work is held and measured as it is and what to do when it is not.

## Levels and modes

The team runs at one of three levels: full, minor and none.
On a machine with its figures set, full is the figures, minor takes for each figure the lower of it and `minor_share` (30%) of the machine, and none is nothing.
The coordinator's side, which is the coordinator, the assistant and what they start, counts in the figures, though it runs outside the team's slice.
On a machine with none set, a level is a share of the machine, full `full_share` (90%), minor `minor_share` and none 0%, and the coordinator runs outside the share.
The mode is manual, which holds the level until Daniel changes it, or automatic, where the heartbeat picks the level from what Daniel's programs use ("Automatic mode" below).

The record is the team home's `level.jsonl`, one line per change: `{ts, mode, level, by, machine}`, with `discord_message` when the change came from Daniel's message in `#coordinator`, and an automatic pick's `reason` and `reading`.
The current mode and level are the last line's; with no line the team is manual full, as it was before levels.
It is a record, committed by `team-checkpoint` and by the handoff's records commit, so Daniel's level holds across restarts and handoffs; the ledger is not used, since every ledger line needs a task.

`team-level full|minor|none [--message <id>]` records manual mode at that level, `team-level manual` manual mode at the current one, and `team-level auto [--message <id>]` automatic mode at the level it picks now; a change to the mode and level the team is already at records nothing and says so, and so does `auto` while the team is already automatic.
Each applies the limits at once and prints the acknowledgement the coordinator posts: "Resources: manual, minor (30%): 9.2 GiB and 3.6 cores for the team; 6.1 GiB reserved; load 0.4 per core; T171 and T174 stow.", ending with the tasks the stow plan says must stow ("Shrinking and growing back" below), or "nothing needs to stow".
`team-level` alone says the mode, the level, the budget and what bounds it, the team's use and the last change; `team-level apply` applies the recorded level's limits again, after a reboot or a reset slice.
A change, `apply` and `tick` refuse on a machine that does not hold the lease; `status` only reads.
The coordinator runs each change on Daniel's word and posts the acknowledgement, and stows and relaunches tasks to fit, as its `level` skill says.
Daniel sees the level where they look: the list `team inbox --post` posts in `#coordinator`, after its items, and `team-snapshot` after its open tasks, say one line, "Resources: manual, minor (30%): 9.2 GiB and 3.6 cores for the team; 6.1 GiB reserved; load 0.4 per core; T171 stowed, waiting to resume", from `team-level status --stored --json`, naming the open tasks stowed and not yet relaunched.

## Automatic mode

With `team-level auto`, the heartbeat's `level` step, `team-level tick`, runs after its `capacity` step and picks the level from the stored readings; it takes no reading itself.

The pick of a reading, with `T` the memory total, `C` the cores, and `O_m` and `O_c` what the other programs use: `f` is the lower of `(T - O_m - reserve_gib) / T` and `(C - O_c - reserve_cores) / C`, memory's alone when the reading has no CPU.
The pick is full when `f` is at least `auto_full_free`, none when it is below `auto_none_below`, and minor between.

With the current level `L`:

- A drop needs one reading: when the newest reading picks below `L`, the level drops to that pick at once.
- A rise needs `rise_minutes` of headroom: the last change is at least `rise_minutes` old, a reading at least `rise_minutes` old exists, and it and every reading after it pick above `L`; the level then rises to the lowest of their picks.
  So one spike never raises it, nor one reading after the heartbeat was off.
- With no reading of the last 15 minutes nothing changes, and the step says so in the heartbeat log.

Each change is a `level.jsonl` line `{ts, mode: "auto", level, by: "auto", machine, reason, reading}`, the reading being the one it rests on (the newest for a drop, the newest of the lowest pick for a rise, kept as `{at, total, others_memory, cpus, others_cores, free, pick}`), and one line in the heartbeat log, such as "Resources: auto lowered the team to minor (30%) at 14:05: other programs use 18.2 GiB of 30.6 GiB and 7.9 of 12 cores; T171 and T174 stow".
It is posted nowhere: the assistant's posted digest lists the period's changes from `level.jsonl` (`sops/digest.md`).
In both modes the step then applies the level's limits again, so the `MemoryHigh` held at the slice's use comes down as the use falls, and a reboot or a reset slice is held again within five minutes, and takes the stow plan's first two steps, which lose nothing ("Shrinking and growing back" below).

An example day on home-pc (30.6 GiB, 12 cores, the default settings, a reading every five minutes):

| Time | Other programs use | `f` | Pick | Level |
| - | - | - | - | - |
| 09:00 | 9.8 GiB, 2 cores | 0.55 | full | full |
| 14:05 | 18.2 GiB, 7.9 cores | 0.26 | minor | minor, at once |
| 14:30 | 24 GiB, 6 cores | 0.08 | none | none, at once |
| 14:35 on | 18 GiB, 6 cores | 0.28 | minor | none until 14:50, then minor: the 14:35 reading is then 15 minutes old, and it and every one since pick minor |
| 17:00 on | 9.8 GiB, 2 cores | 0.55 | full | minor until 17:15, then full |

## The settings

`~/.config/agent-team/capacity.json` is the machine's own, beside `stack.json`, never moved between machines; every key is optional, and a file that is not one JSON object, a key of the wrong kind or an unknown key is refused, naming each problem.
A broken or changed settings file is `teamd`'s to put back or ask about: `sops/repairs.md`.

| Key | Default | What it sets |
| - | - | - |
| `base_cores` | none | the CPU, in cores, the team may use all day, and what the allowance fills at; with none the machine keeps the shares rules ("The budget" below) |
| `ceiling_cores` | 0.75 of the cores | the most cores the team may use at once, while there is allowance |
| `allowance_core_hours` | 2 | the CPU time over the base the team may spend ("The allowance" below); a new figure undoes what the host's limit shrank |
| `memory_gib` | none | the team's memory budget; with none it is the share's ("The budget" below) |
| `session_share` | 0.7 | the share of the base the team's steady use may fill with sessions before a new one waits ("Full cores" below), above 0 and at most 1 |
| `steal_share` | 0.25 | the share of the CPU asked that the host must take for the machine to count as limited ("The host's limit" below), above 0 and at most 1 |
| `full_share` | 0.9 | full's share of memory and CPU |
| `minor_share` | 0.3 | minor's share |
| `reserve_gib` | 4 | memory kept free beyond the other programs' current use, for their growth |
| `reserve_cores` | 1 | cores kept free beyond their current use |
| `auto_full_free` | 0.5 | automatic mode picks full while the other programs leave at least this fraction of memory and of CPU free |
| `auto_none_below` | 0.15 | automatic mode picks none while they leave less than this fraction of either |
| `rise_minutes` | 15 | how long every reading must allow a higher level before automatic mode rises |
| `session_gib` | 0.5 | a session's seed cost, until learned |
| `heavy_gib` | 5 | a heavy run's seed cost, until learned |
| `test_gib` | 1.5 | a test run's seed cost, until learned |
| `gate_gib` | 2.2 | a gate run's seed cost, until learned |
| `test_cores` | 1 | a test run's seed cores, until learned, above 0 |
| `heavy_cores` | 3 | a heavy run's seed cores, until learned, above 0 |
| `cores_overbook` | 2 | the runs' cores limit as a factor of the base ("The cores runs may use" below), above 0; at 1 a run starts only when its cores are free, or when it is alone |
| `min_cores` | 1 | the slice's CPU quota floor, and the containers', so workers can still stow at none, and the floor of the cores the runs' limit counts from |
| `min_gib` | 2 | the slice's `MemoryHigh` floor, for the same reason |
| `load_per_core` | 1.5 | the load per core at or above which the cores are full, so new work waits ("Full cores" below) |
| `quota_reserve` | 95 | the week's usage, in percent, at or above which `admit` refuses a session's launch ("The week's reserve" below), above 0 and at most 100; 100 turns the check off |
| `lead_memory_gib` | 2 | the memory `install` protects for the lead slice, taken last, 0 or more; 0 protects none ("The lead slice" below) |

The evidence for the defaults is the plan's deep dive of 2026-11-01: 13 sessions at 0.3 to 0.55 GiB each; a Conventioner stack 0.6 GiB in use against 2.8 GiB of limits; one heavy run 4 to 6 GiB; a gate about 2.2 GiB (T19's measure); and Daniel's programs about 9.8 GiB of 30.6 GiB, which leaves `(30.6 - 9.8 - 4) / 30.6`, 0.55, so full is what a normal day allows.
`min_gib` is the coordinator's call of 2026-11-01, the memory twin of `min_cores`.
`test_gib` rests on six builder sessions of the laptop on 2026-12-13, whose peaks of 0.5 to 1.7 GiB held the session's own 0.3 GiB, and on the 1.7 GB that no `shellcheck` of one script peaked above (`tests/README.md`).
`cores_overbook` rests on a simulation over a day's recorded runs ([ADR 2026-12-28-runs-wait-for-cores-only-past-twice-what-they-can-get](../docs/adr/2026-12-28-runs-wait-for-cores-only-past-twice-what-they-can-get.md)).

`containers_share` and `session_cores` are checked, and not yet read.
A `base_cores` over `ceiling_cores` (or its default), and a `ceiling_cores` over the machine's cores, are refused as a wrong value is.

### Each machine's figures

The figures of each machine, which the coordinator sets in its `capacity.json` on Daniel's word (`sops/machine-setup.md`); no code names a machine:

| Key | VPS | Home PC | Laptop |
| - | - | - | - |
| `base_cores` | 2.4 | 7.2 | 4.8 |
| `ceiling_cores` | 8 | 10 | 6 |
| `allowance_core_hours` | 6 | 6 | 2 |
| `memory_gib` | 24 | 16 | 7 |
| `min_cores` | 0.5 | the default | the default |

Every other key keeps its default, unless the machine's own file says otherwise.
The ceilings and the allowances are starting guesses, to be corrected from real use.
The figures are fixed: the budget they give does not follow what Daniel's programs use.
Automatic mode still reads that use to pick the level ("Automatic mode" above).

A machine whose file sets no `base_cores` keeps today's rules for the CPU, and one that sets no `memory_gib` for memory, as "The budget" says, and `team-capacity check` warns while `base_cores` is unset.
With `base_cores` set, `reserve_cores` is not read for the budget, nor `full_share` once `memory_gib` is set too, and with `memory_gib` set `reserve_gib` is not; `check` names those still in the file.

Where a host limits a machine to fewer cores than it has, the limit is the figure the host's plan or its notice gives, written beside the settings when they are set (`sops/machine-setup.md`, "The team's resources").

### Correcting a figure

Nothing raises a figure by itself.
After two weeks on a machine's figures the coordinator reads what the team's work did against them and proposes a change to Daniel:

| What the two weeks showed | What to propose |
| - | - |
| not limited by the host, heavy work waited over an hour a day for allowance, and the allowance was full at some time that day | a quarter more `allowance_core_hours`: the store is too small |
| the same, and the allowance was never full | a higher `base_cores`, or fewer sessions by a lower `session_share` |
| limited by the host | keep the shrunk allowance as the new `allowance_core_hours` |
| limited with allowance not empty | a lower `ceiling_cores` |
| limited in a week whose mean use was at or under the base | a lower `base_cores` |

More than one row can fit, and the coordinator puts each that does to Daniel.

## The budget

With `T` the memory total, `C` the cores, `s` the level's share (0 for none), and `O_m` and `O_c` what the other programs use (Daniel's own and the claude daemon's spare sessions among them):

- with `memory_gib` set, the memory budget is `memory_gib` at full, the lower of it and `minor_share * T` at minor, and 0 at none, whatever other programs use;
- with none set, it is `max(0, min(s * T, T - O_m - reserve_gib))`, from the newest reading;
- with `base_cores` set, the CPU budget is `base_cores` at full, the lower of it and `minor_share * C` at minor, and 0 at none, whatever other programs use;
- with none set, it is `max(0, min(s * C, C - O_c - reserve_cores))`, from the newest reading with CPU, or `s * C` when none has.

So without the figures no level's budget is more than what Daniel's programs leave.
With `base_cores` set, the CPU budget is what the status and the level's words say for the team's cores, while what holds the CPU may be higher, up to the ceiling ("The ceiling" below).
`C` is the machine's cores, `nproc --all` (but in `team-capacity jobs` when no reading has CPU, which then counts with plain `nproc`), since plain `nproc` follows the cgroup's CPU quota: a reading a worker takes inside the slice would else shrink the CPU budget, and with it the quota.
A command that needs the budget takes a reading first when the newest is more than 10 minutes old.
`team-capacity jobs` is how many processes a test suite runs at once: the floor of the CPU budget, or with `base_cores` set of the workers' cores ("The ceiling" below), at least 1, read from the stored readings and the allowance's stored record without taking a reading.
`tests/run` runs that many `shellcheck` processes or bats files at once, and `team-checks` gives it to its commands as `TEAM_JOBS` (`nproc` with no team home, no reading, or a malformed record or settings).
What the team's live work reserves of the memory is "What is reserved" below.

### The ceiling

With `base_cores` set, one rule gives the CPU the team may use now, `L`:

- while the allowance is not spent and the host does not limit the machine, `L` is `ceiling_cores` at full, and the lower of it and `minor_share * C` at minor;
- else `L` is the base at that level.

The containers run outside the slice and the coordinator's side does too, so the slice's quota and a run's cores are the workers' cores: `L` less the containers' mean use between the last two looks, less the coordinator's side's mean use, and `min_cores` at least.
Each container may use `max(min_cores, L)`.
A quota slows work and never stops it.

### The allowance

The allowance is a store of core-hours, `allowance_core_hours` when full: use over the base spends it and use under the base refills it, at the base, or at minor the lower of the base and `minor_share * C`.
Only `team-level tick` writes its record, `~/.local/state/agent-team/level/allowance.json`, at each of its looks, one a heartbeat, so it survives a reboot, and it does not move at a handoff.
With no record it starts half full.
It may run up to five minutes' burst past empty between two looks, which is paid back: the floor is below 0, by the larger of a tenth of `allowance_core_hours` and five minutes at the ceiling over the base.
Once a look finds it empty, `L` stays at the base until a look finds a twentieth of it back.
`team-capacity status` says what is left of how much and the base it refills at, and its `--json` adds `held`, what live runs hold of it.

### The host's limit

A rented machine's host can give it less CPU than it asks for, which shows as steal.
The machine counts as limited when, over at least four minutes, the steal averages half a core or more and `steal_share` or more of the CPU asked.
While it is limited, `L` is the base, no heavy run, test run or stack is admitted and new work waits ("Full cores" below).
A gate run still starts, and on Linux it works within the base like all the team's work.
The allowance in force shrinks by a quarter at each new episode, never under a quarter of `allowance_core_hours`, until that figure is changed.
It lifts after a quiet half hour, or a longer one, up to four hours, when it came back within six hours of a lift.
The doctor warns while it stands, and one alert names each new episode; correct the figures as "Correcting a figure" says.
`team-capacity status` says it in its `cores:` line, and `team-level status` in its line about the load, unless that line names a full machine or a full base.

The team's memory use is its working set plus its swap, everywhere the team measures itself: each session's, task's, run's and gate's use, the learned costs, admission, the stow plan, `team-capacity status` and `team-level status`, while the reading's `team` total stays RAM with its swap beside it as `team_swap`.
The budget is a figure of RAM, `memory_gib` or the level's share, so the team's whole footprint, in RAM or swapped out, must fit the RAM it is given, and work past it is refused at admission or named to stow, never quietly pushed to swap.
The kernel may still swap the team's idle pages when Daniel's programs need RAM, and those pages still count against the team, so it never grows into the RAM they freed.
Counting swap came from T883: on home-pc on 2026-12-15 the slice held 9.5 GiB of RAM and 6.9 GiB of swap while `team-level status` read 12.8 of 17.8 GiB, and two global OOM kills took Daniel's own apps.
Only the slice's `MemoryHigh` and `MemoryMax` read the working set alone, since they are RAM limits ("The limits" below).
The team's Docker containers are measured by `docker stats`, which has no swap figure.

A cgroup's working set (`bin/lib/working-set.awk`) is its `memory.current` less the reclaimable page cache, `memory.stat`'s `file` less `shmem`, never below 0, and its use is that plus its swap, `memory.swap.current` (0 where the file is absent).
`memory.current` and `MemoryPeak` count that cache too, which the kernel drops first and which outlives the work that read it: on home-pc on 2026-11-09 T239's planner, finished and idle, held 4.7 GiB this way, and its slice, once it stopped, still 4.1 GiB, all `file` and no `anon`, so launches were refused at 16.3 GiB of 17.5 GiB reserved while the team's processes used about 1.3 GiB.
Every cgroup the team reads is read so: each session's scope, each task's slice, each run's scope and the gate's daemon (`team-capacity`), a run's samples (`team-heavy`), and the team's slice (`team-level`); a cgroup `team-capacity` cannot read counts as off Linux, by its processes' memory as the two next lines say it, a run's look that cannot read its scope reads nothing, and a slice `team-level` cannot read has no known use.
The reading's `team` total is its processes' memory (those in a team path or descended from one, and on Linux every one in `agent-team.slice`) and its stacks' (`docker stats`' use, which leaves the inactive page cache out), and `others` the total less `MemAvailable` less that, so neither counts the cache either.
A process's memory in a reading is its proportional set size on Linux where it can be read (the `Pss:` line of `/proc/<pid>/smaps_rollup`), else its resident memory: on macOS, and on Linux for a kernel thread, another user's process and one that ended between the reads; its swap is its `SwapPss:` line (0 when missing), which a task's, session's, run's and gate's use add to its memory.
Resident memory counts a page that several processes map once for each of them, so the sum over the team's processes ran high and `others` low: on home-pc on 2026-11-15, with 101 team processes, the team's memory was 5.5 GiB by resident memory and 3.7 GiB by proportional set size.
The test seam `TEAM_READING_PSS` names a file read in place of `/proc`'s, one `<pid><TAB><KiB>` per line with an optional third column, the process's swap in KiB, on Linux with no `TEAM_READING_PROCS`.
The reading's `memory.team_swap` is the team processes' swap, while `memory.team` stays their RAM, so `others` is unchanged by it; the statuses add the two (`the team 5.0 GiB (1.0 GiB in swap)`, and `team-level status`'s "1.0 GiB of it in swap").
The slice's swap is not limited (no `MemorySwapMax`): a cap would stop the kernel from swapping the team's idle pages under Daniel's pressure, so it would take Daniel's own pages instead.
The reading's `memory.team_tmpfs` is what `others` holds of the team's own files in `/tmp`, which is in RAM (tmpfs) on the VPS: the slice's `memory.stat`'s `shmem` less its `file_mapped`, so only files that no process maps, since a mapped one is in its process's memory already.
Those files are not in `MemAvailable` and in no process's memory, so they stay in `others`, and so in a budget that follows it, and only the slice's `MemoryHigh` leaves them out ("The limits" below).
Daniel's programs' swap is not counted in what they use, since their swapped pages need no RAM now, and a budget without `memory_gib` is the RAM they leave.

### The cores runs may use

A heavy or test run also has expected cores ("Learned costs" below), and the pass admits runs only while their cores stay within a limit, but for a run that goes alone ("The pass" below).
The limit is `cores_overbook` times a base of runs' cores:

- with `base_cores` set, the base of runs' cores, which is not the machine's CPU base, is the workers' cores ("The ceiling" above), on Linux and macOS alike;
- with none set, let `B_c` be the CPU budget above and `D` the mean of the team's stacks' cores over the readings of the last 15 minutes, a reading without the figure counting as 0: the workers' cores are `max(min_cores, B_c - D)`, since the stacks use the same machine's cores from outside the slice, and they are the base on Linux, while on macOS the base is the same with `B_c` counted without `reserve_cores`.

macOS counts without the reserve because nothing there holds the runs to the budget: a reserve keeps cores free only through a quota, so there it would only narrow the line.
The limit is loose on purpose, since a strict one makes runs finish later by the clock ("The settings" above).
It binds the runs alone, and reserves no CPU for a session or a launch.
`team-capacity status` shows the limit, the base, the budget, the stacks' cores, the workers' cores, and what the runs hold and have left.

### What is reserved

`team-capacity status --json` splits what is reserved into five parts, and a sixth, `coordinator`, with `memory_gib` set:

- `sessions_use`: each live team session of the newest reading at its use, its scope's working set plus swap, with its kind's estimate beside it, which adds nothing to the session's own item;
- `runs`: each admitted entry of the run table, heavy or test, read at the call, at the larger of its hold ("The pass" below) and its use, which its own sampler wrote, `entry` its id.
  A run that holds the heavy-run lock with no entry, Conventioner's, is reserved nowhere and shows only in the machine's available memory and the next reading's team.
  While a session is live and the larger of `S` and `A` is above `R`, the sum of the admitted runs' items, one more item, of kind `room`, named `kept for runs`, holds the difference: `S` is each live session's estimate less its use, at 0 at least, summed, and `A` one largest test run, the largest estimate among the kinds of the last 20 `test:` cost lines, `test_gib` with none, and with `memory_gib` set the larger of that and the largest heavy run's estimate;
- `admissions`: each admission of the last 10 minutes whose session or stack the reading does not hold yet, at its estimate then, since a new session or stack has not grown yet and the next reading may not hold it, but for a heavy run's entry left from before the run table; they are kept in `capacity/admitted.json`.
  One whose session's launch was logged a minute or more before `claude agents --json` was read, and whose session that list does not hold, is released, and that session is left out of the stored reading too, so stopping a worker frees its room.
  A session admission pairs with its launch by id: an admission with an id with the `launch` whose `admission` field is that id, whatever their order, so a relaunch after a failed launch is paired with its own admission, never the dead one's.
  An entry with no id, made before admissions had ids, pairs as before, oldest first with the first launch of its role and task at or after its time, but only among launches that carry no `admission`, so it never takes a new launch; such entries end within 10 minutes and need no migration.
  An admission whose session the reading holds, the session its paired launch names, makes no item of its own: the session's item and its share of `S` stand for it.
  One paired with a session the reading does not hold yet stands for no other session.
  An admission with no launch paired yet makes no item once the reading holds a session that can be its own: one of its kind and task that no admission's launch names and that no stored reading held when the admission was made.
  Each such session stands for one admission only, and the newest admissions take theirs first.
- `stacks` and `gates`: each running team or gate stack, and the gate while it runs a pipeline, at the larger of its kind's estimate and its use, but a gate stack no process works in (`in_use` false, its gate run over) at its use, since only a run grows it; a stack the reading holds that an admission names (`team-stack up` gives its Compose project name, `--name`) is reserved once, among the stacks, at the larger of that and the admission's estimate, so an instance admitted while its task's own stack runs is reserved beside that stack until the reading holds it;
- `coordinator`, with `memory_gib` set: one item, the coordinator's side at its use, 2 GiB at least, since it counts in the figure.

So the sessions and the runs together reserve the sessions' use plus `max(S, A, R)`: the room for runs is the largest of what the sessions' averages pay for, one largest test run, and what the live runs hold.
With no live session nothing is kept for runs, and the live runs are still reserved.
With `memory_gib` set, the largest heavy run's part of the room is kept by admission alone: `team-capacity plan` judges over budget, and what a stop or stow frees, with `A` at one largest test run, so no task is stowed to make room for a heavy run.
Its `reserved` still counts the room as admission does, so a plan within budget can show more reserved than the budget, and then says so.
Without `memory_gib`, `A` counts test kinds alone: a heavy kind in it would keep 5 GiB free on a machine whose whole budget is 6, and a heavy run with no room waits for the team's work to shrink either way.

A session idles at a fraction of what it takes while it builds or tests, so reserving each new session at its learned peak refused builders while memory sat unused: on the laptop on 2026-12-21 a builder needed 1.9 GiB.
Daniel chose the average use, with each test run admitted by the memory free then (2026-12-21, T968): the spikes are admitted one by one now, so no allowance stands for them.
The slice's `MemoryHigh` holds a rare pile-up of spikes.

A worked example, a fixture from the laptop's reading of 2026-12-21 04:16, where that machine's `reserve_gib` was 2, its own `capacity.json`'s (the rule reads whatever reserve a machine's settings hold): seven sessions using 2.0 GiB, a budget of 6.2 GiB and one admission of 0.5 GiB.
Before T968 the same reading summed to 4.1 GiB reserved, so 2.1 GiB was left and one more builder at 1.9 GiB fitted.
After, every role on its seed of 0.5 GiB: `sessions_use` 2.0, `S` 1.5 and `A` 1.5 so `runs` 1.5, and `admissions` 0.5, so 4.0 GiB is reserved, 2.2 GiB is left, and four more builders at 0.5 GiB fit.

## The limits

On Linux `team-level` sets the slice's limits with `systemctl --user set-property --runtime agent-team.slice`, so they need no root and are gone after a reboot, until the heartbeat's `level` step (every 5 minutes) or `team-level apply` sets them again:

- `CPUQuota` is the workers' cores ("The ceiling" above) times 100% with `base_cores` set, and `max(B_c, min_cores) * 100%` without, so the kernel holds the team's CPU at once, whatever a worker runs.
- `MemoryHigh` is the largest of `min_gib`, the memory budget less the reservations of the team's stacks (which run outside the slice), and, while the slice uses more than that, the lower of its use and its `MemoryHigh` before.
  So while the slice is over its part, the limit is never below the lower of that use and its `MemoryHigh` before: a drop reclaims through stops and stows, and the limit is lowered as the use falls.
  The budget it takes is worked out with the slice's own files in `/tmp` (`memory.team_tmpfs`) out of the other programs' memory, since the kernel counts them as the slice's use: with them in both, 6 GiB of files took 12 GiB of the slice's room.
  Past `MemoryHigh` the kernel slows each program the slice starts, so a guard hook can run past its 60 seconds and block the call, as on the VPS on 2026-12-26.
- `MemoryMax` is the larger of `MemoryHigh` and the slice's use, plus 1 GiB, so a drop never kills a worker.

The slice's use here is its working set alone, with no swap, since `MemoryHigh` and `MemoryMax` are RAM limits: the kernel holds `memory.current` to these limits by dropping the page cache above it first, so a limit held at the working set reclaims cached reads before a worker's own memory.

Rootful Docker keeps its containers outside every user slice, so their CPU is held by `docker update --cpus` of `max(min_cores, L)` with `base_cores` set, `max(B_c, min_cores)` without, on every running container labelled `io.github.chanjdaniel.team.owner=agent-team`, with each apply; `team-stack up` gives a stack it starts the `--cpus` of the last apply (`~/.local/state/agent-team/level/applied.json`), so one started between two applies is held too.
A slice that is not installed is said with its fix, `team-capacity install` (Daniel's yes), and the containers are still held.
On macOS only the containers' CPU is held.

With `base_cores` set, the quota already takes the containers' and the coordinator's side's use off `L`, down to `min_cores`, so the team's total stays within it, but for a container that starts to work hard between two looks and for containers that together use more than `L` leaves.
Without it, the quota and the containers' `--cpus` are each the whole CPU budget: the stacks' cores are not taken off, so a stack's cores come on top of the quota for as long as it works, and only the runs' limit counts from the budget less the stacks ("The cores runs may use").
There, on Linux, raising `reserve_cores` is what lowers the total, never lowering `cores_overbook`, which only says how many runs share it: a lower one makes them finish later.

## On macOS

macOS has no cgroups, so its backend is admission and stow only.
Nothing slows running work there outside Docker's containers: no quota, no cap per session and no slice.
The base, the allowance and the ceiling only hold back new heavy work, new stacks and new sessions.
Each container has its own cap, as below, and what they use together is held only by Docker Desktop's CPU setting, which no script sets.
It counts RAM alone: its readings have no per-process swap figure, so a process's memory is its resident memory and `team_swap` is 0.
It sets no OOM priority either ("OOM priority" below).
Nothing there puts the coordinator, the assistant and `teamd` before the workers, and memory cannot be protected on macOS.
Both ways macOS has for CPU were tried on the laptop, an M1, on 2026-12-26, with a fixed job at normal priority beside eight busy loops, the machine busy with the team's own work:
`nice` did nothing, the job taking 9.2 to 9.5 s beside loops at `nice -n 10` and 8.9 to 9.9 s beside loops at normal priority;
`taskpolicy -c utility` protected the job, but a command started so took about 2 to 3 times as long itself while other work ran at normal priority.
So there admission and the runs' cores limit are what hold a pile-up back.
As on Linux, it holds admission by reservation, stowing and the automatic level, all from the readings, which find each task's processes by their working directory and descent (see "Readings").
New work waits while the cores are full there too, by the same figure and the same table ("Full cores" below), the load read with `sysctl`.
It holds the team's containers' CPU with `docker update --cpus`, as "The limits" says, and their memory inside Docker Desktop's VM, whose size Daniel sets in Docker Desktop's Settings, Resources.
It holds no hard limit on the team's sessions, heavy runs or the gate: no slice, no `CPUQuota`, no `MemoryHigh` or `MemoryMax`, so a busy team can still slow Daniel's own programs.
The doctor's `resources` line says so, and its `power` line warns while the Mac runs on battery, since a closed lid or a flat battery sleeps it and stops the team.

## The team's slice

On Linux every worker session, heavy run and gate run sits in one systemd user slice, `agent-team.slice`, so the kernel can measure and limit the team's work as one, apart from Daniel's own programs.
Each task's work is in a slice of its own inside it, `agent-team-T<n>.slice`, so each task's memory and CPU are measured apart.
systemd nests a slice under every dash prefix of its name, so `agent-team-T175.slice` sits in `agent.slice/agent-team.slice/`, and a new slice name must keep that rule in mind.

`team-capacity install` writes `~/.config/systemd/user/agent-team.slice` and, for each gate daemon unit no-mistakes wrote there (`no-mistakes-daemon-<hash>.service`), a drop-in `agent-team.conf` holding `Slice=agent-team.slice`, with the lead slice's units and `teamd`'s drop-in ("The lead slice" below), then reloads the user manager.
It is Daniel's yes, as `team-timers enable` is.
The drop-in is a file of its own in the unit's `.d` directory, never an edit of the unit no-mistakes writes.
The same drop-in names the daemon's GitHub login: when `bin/lib/worker-login` names the worker login and it is usable on the machine, it adds one `Environment=` line naming that login's gh directory as `GH_CONFIG_DIR` and setting `GH_TOKEN` and `GITHUB_TOKEN` empty, each assignment quoted, so the gate pushes and opens its pull requests on that login whatever token the user manager's environment holds.
With the login off the drop-in is the one above, and with it on but not usable `install` and `check` say why the daemon stays on the machine's own login.
The gate's daemon takes the slice and the login only when it restarts: `install` restarts a running one outside the slice, or on another login than its drop-in names, with `no-mistakes daemon restart`, never `--force`, which refuses while a pipeline runs, and then says to run `install` again once no gate runs.

Docker's containers are not in the slice: rootful Docker keeps them in its own cgroups (its driver is `systemd`, cgroup v2), so a stack's memory is held by its own `mem_limit`s.
The coordinator is never in it: it sits in the lead slice with the assistant and `teamd` ("The lead slice" below), and Daniel's own sessions are in neither slice, unless a claude daemon that `teamd` started runs them ("The lead slice" below).
A browser a worker starts stays in the scope it was started in, its session's or its `team-heavy` run's, because the session's environment names no D-Bus session bus (`DBUS_SESSION_BUS_ADDRESS` is `disabled:` in every worker's settings but an ops launch's, which starts no browser): Chromium otherwise asks the user manager to move it into an `app-*.scope` in `app.slice`, which has no limit.
The walk view's unit, `agent-team-walk-view`, is started with the user manager's own environment, bus included, so `walk-view` gives its Chromium none, and it stays in the unit, under its `MemoryMax`.

## The lead slice

On Linux the coordinator, the assistant and `teamd` come before the workers: they sit in a slice of their own, `agent-lead.slice`, in `agent.slice` beside `agent-team.slice`, since the kernel shares CPU by weight only among the children of one parent.
On macOS nothing does this ("On macOS" above).

- **CPU.** The slice has `CPUWeight=1000` where every other has the default 100.
  A weight counts only while programs want more CPU than there is: then the lead slice gets ten parts for the workers' one, and while the leads are idle it takes nothing from the workers.
- **Memory.** The slice has `MemoryLow` of `lead_memory_gib`, 2 GiB by default: on 2026-12-26 the coordinator used 0.4 GiB, the assistant 0.3 and `teamd` 0.2, and the rest is for the commands they start.
  A command one of them starts stays in the slice, at its weight and under no CPU quota, a build of `teamd` or `team` (`teamd_build`) too, unless it goes to a unit or scope of another slice: a run that `team-heavy` puts in `agent-team.slice`, as it does the check commands of `team-merge` and `team-checks`, the walk view (`walk-view try`), whose unit is in `agent-team.slice`, and a compile that goes through the team's compile server ("The compile server" below).
  The kernel takes memory under `MemoryLow` last, after all it can take elsewhere.
  It is not `MemoryMin`, under which the kernel would kill another program before it took that memory.
  What the three do not use of it goes to the workers: with `memory_recursiveprot` the kernel shares the protection of `agent.slice` that no child claims among its children by their use, so at 0.9 GiB for the three, up to about 1.1 GiB of the workers' memory is protected against Daniel's own programs too.
- **Every slice above.** Protection counts only as far as every slice above has it: `agent.slice`, which `install` gives the same `MemoryLow`, then `user@<uid>.service`, `user-<uid>.slice` and `user.slice`, which belong to root ("The root step" below).
  Without the root step the CPU part works and the memory part does nothing.

`team-capacity install`, on Daniel's yes, writes `agent-lead.slice` and `agent.slice` in `~/.config/systemd/user/`, and, where `teamd`'s service exists, a drop-in that puts it in the lead slice (`Slice=agent-lead.slice`).
It does not restart `teamd`, which moves at its next restart (`~/agent-team/target/release/teamd service restart`).
`team-capacity place` moves each live session named exactly `coordinator` or `assistant` into a scope of its own in the slice, `agent-lead-<id>.scope` or, as under "Placement" below, `agent-lead-<id>-<pid>.scope`; a load check's `T0-assistant` is not one of them.
It does nothing for them until `install` has written the slice.
`bin/claude-coordinator` and `bin/claude-assistant` run it right after the launch, where a failure is a warning and the launch stands, and the heartbeat runs it too, so a session the claude daemon restarted is back within five minutes.
Linux moves no memory already allocated, so what a session held before it was placed is not protected; its CPU weight counts at once.
A session that grew before it was placed gets its protection by being started again with its launcher.

Where the heartbeat starts the coordinator while no claude daemon runs, as after a reboot of a headless host, the daemon is born in `teamd`'s service, in the lead slice, and stays there.
It, its spare sessions and any session of Daniel's that it starts then run at the leads' weight, and what a worker's session held before `place` moved it out stays counted in the slice, against `lead_memory_gib`.
`team-capacity check` does not show this; `systemctl --user status agent-team-teamd.service` lists what the service holds.

The lead slice changes nothing in a reading: the coordinator and the assistant, started in the team home, count among the team's processes, as before, so no budget changes for them, and their kill priority is not raised.

### The root step

Once on each Linux machine, after `team-capacity install`, Daniel gives the three slices above the same `MemoryLow`.
Only Daniel runs these commands, from an account with `sudo`; `team` is the team's account (`sops/own-user.md`), and `2G` is the machine's `lead_memory_gib`.

```sh
uid=$(id -u team)   # `id -u` when the team runs in your own account
sudo mkdir -p /etc/systemd/system/user.slice.d "/etc/systemd/system/user-${uid:?}.slice.d" "/etc/systemd/system/user@${uid:?}.service.d"
printf '[Slice]\nMemoryLow=2G\n' | sudo tee /etc/systemd/system/user.slice.d/agent-team-lead.conf "/etc/systemd/system/user-${uid:?}.slice.d/agent-team-lead.conf"
printf '[Service]\nMemoryLow=2G\n' | sudo tee "/etc/systemd/system/user@${uid:?}.service.d/agent-team-lead.conf"
sudo systemctl daemon-reload
```

To check it, run `~/agent-team/bin/team-capacity check` in the team's account: it names each slice whose `memory.low` is under the setting, so after the root step it has no such line.

To undo it, remove the three files and reload:

```sh
uid=$(id -u team)   # `id -u` when the team runs in your own account
sudo rm /etc/systemd/system/user.slice.d/agent-team-lead.conf "/etc/systemd/system/user-${uid:?}.slice.d/agent-team-lead.conf" "/etc/systemd/system/user@${uid:?}.service.d/agent-team-lead.conf"
sudo systemctl daemon-reload
```

### The drill

The tests show that the settings are made and checked; only this drill shows their effect, in at most two minutes.
Daniel or the coordinator runs it in bash in the team's account, after `install`, the root step and a new start of the coordinator and the assistant, with no program of Daniel's own busy.
The two times below tell something only where the workers' quota is at least half the cores: under that, the quota alone leaves the lead slice most of the cores, so the drill shows nothing about CPU there and only its memory lines count.
`systemctl --user show -p CPUQuotaPerSecUSec agent-team.slice` prints the quota in seconds of CPU a second, so `8s` is eight cores.

The job is one process a core, each with a fixed count to reach, so the two slices must compete.
It is timed in the lead slice alone, then beside a load that fills the workers' slice:

```sh
job='for i in $(seq "$(nproc --all)"); do bash -c "n=0; while ((n < 3000000)); do ((n += 1)); done" & done; wait'
lead() { time systemd-run --user --scope --quiet --expand-environment=no --slice=agent-lead.slice bash -c "$job"; }
lead                                   # alone
systemd-run --user --scope --quiet --expand-environment=no --slice=agent-team.slice --unit=agent-drill-load \
  bash -c 'for i in $(seq "$(nproc --all)"); do timeout 60 bash -c "while :; do :; done" & done; wait' &
sleep 5
lead                                   # beside the full workers' slice
systemctl --user stop agent-drill-load.scope
```

Then read what each lead's scope holds beside what its processes have:

```sh
for scope in $(systemctl --user list-units --no-legend --plain 'agent-lead-*.scope' | awk '{ print $1 }'); do
  dir=/sys/fs/cgroup$(systemctl --user show -p ControlGroup --value "$scope")
  held=$(($(awk '$1 == "anon" { print $2 }' "$dir/memory.stat") + $(<"$dir/memory.swap.current")))
  own=$(for pid in $(<"$dir/cgroup.procs"); do cat "/proc/$pid/smaps_rollup"; done 2>/dev/null |
    awk '$1 == "Anonymous:" || $1 == "SwapPss:" { sum += $2 } END { printf "%.0f", sum * 1024 }')
  echo "$scope holds $((held / 1048576)) MiB of $((own / 1048576)) MiB"
done
~/agent-team/bin/team-capacity check
```

What to expect:

- Where the quota is at least half the cores, the second time is at most about 1.3 times the first, since at ten to one the job keeps ten elevenths of the cores.
  A second time near twice the first is what equal weights give, and opens a fix.
- There is a line for the coordinator's scope and one for the assistant's, each holding at least half of what its processes have, and `check` has no line about either session.
  A scope that holds less was placed late: start that session again with its launcher.

To stop it early, run `systemctl --user stop agent-drill-load.scope`, which ends the load; each loop ends by itself after 60 seconds, and the job ends when it has counted.

Write both times and the scope lines into the queue item the coordinator keeps for the drill, since it is what shows the effect on Linux.

## The compile server

A compile that goes through sccache runs under sccache's one server on the machine, which every task's builds share.
On Linux that server runs in the user unit `agent-team-sccache.service`, in `agent-team.slice` and in no session's scope, so a session's end does not end it and the level's limits hold its compiles.
`bin/lib/sccache-server.sh` starts it before `tests/run rust`, at the start of a session with the rust toolkit and before a `teamd` build whose `RUSTC_WRAPPER` names sccache, and does nothing where the unit already runs, without a user manager, or in a planner's or a reviewer's environment, whose server is its own.
A client that finds no server starts one in its own session, so the unit never idles out; while a unit that died waits to be started again, such a client's server holds the port until it idles out or is stopped, and `team-capacity check` names it.
The start never stops or replaces a server it did not start.
The unit on the machine's port gets none of its starter's `SCCACHE_*` variables: a setting it is to have goes in sccache's config file or in the user manager's environment.

sccache counts its compile jobs once, at its start, from the processors it may use, and reads no setting or `MAKEFLAGS` for them.
It caps that count at the whole cores of a CPU quota above it, which for a slice of under two cores is one compile at a time for the whole machine.
So the unit is bound to as many processors as twice the cores the slice's quota allows, rounded up, at least 4 and at most all of them, and the slice's cgroup is hidden from it; the kernel holds the slice's quota all the same.
The count and the `sccache` binary are read when the unit starts, so a level change or a new `sccache` reaches it at its next start (`systemctl --user stop agent-team-sccache.service` while no build runs, then any of the three starts).

A compile the server runs, and its memory, count to `agent-team.slice` and to no task's own slice, and a reading counts them as the team's.
The unit's `MemoryMax` is 2 GiB a job and it gets no swap; a compile that meets the limit is killed, its build fails saying "Compiler killed by signal 9", nothing goes in the cache, and the server goes on.

## Placement

A worker session is the claude daemon's child (the daemon, then the session's `bg-pty-host`, then the session), never `team-worker`'s, so it cannot be started inside the slice.
Instead `team-capacity place` adopts each live session named `T<n>-<role>` after it starts, but a load check's `T0-<role>`, which is no task's work: the session's process, its `bg-pty-host` parent and every descendant move into the transient scope `agent-team-T<n>-<id>.scope` in its task's slice, through the user manager's `StartTransientUnit` (`busctl --user call org.freedesktop.systemd1 ...`).
A descendant the team's slice already holds stays where it is, a session already in its scope is left, and a call that fails while the session runs is tried once more at once, with the session's pid from a fresh session list and a fresh tree, since a process may end between the read and the call.
A session the claude daemon restarted runs under a new pid outside its slice, and its scope may still be loaded, holding what its first process left running (a browser toolkit's bridge and Chrome), so `StartTransientUnit` refuses the name ("Unit agent-team-T<n>-<id>.scope was already loaded or has a fragment file").
Then `place` leaves those processes in the old scope, which stays in the task's slice and is counted there, and at once puts the session in `agent-team-T<n>-<id>-<pid>.scope`, named by its new process's pid, in the same slice; a session in that scope is left too, and a refusal of that name fails as any other call does.
The user manager cannot add the session to the old scope instead: its `AttachProcessesToUnit` refuses a scope that is not delegated ("Process migration not available on non-delegated units").
A session's use in a reading is the scope of the two its process runs in, and its process tree's while it runs in neither (restarted, before `place` moves it), so the old scope's processes count for the task alone, through its slice.
`team-worker` runs `place <id>` for its new session right after the launch, which the claude daemon may not list yet, or list with no running process: with ids, `place` reads the list again once a second until the session is placeable or `TEAM_CAPACITY_PLACE_SECONDS` (30) have passed since that id's wait began.
With ids, a call that fails saying a process is gone (`No such process`, a short-lived process of the tree that ended before the call) is tried again 1 second apart, within the same seconds; any other failure gets the one retry.
An id listed under a name that is neither a team session's nor a lead's ("The lead slice") fails at once, since a name does not change.
A session it still cannot place is a warning, and the launch stands.
`place` with no ids, the heartbeat's and the doctor's fix, waits for nothing and retries a failed call once, so the heartbeat's `capacity` step stays within its time limit.
Once all of a scope's processes end, systemd removes the scope, failed or not: `place` starts it with `CollectMode` `inactive-or-failed`, since a scope the kernel kills for memory ends `failed` (`Result=oom-kill`) and would otherwise stay loaded until a `reset-failed`.
Checked on home-pc on 2026-11-17 with throwaway scopes in a slice of their own, each around a process that outgrew a 64 MiB `MemoryMax`: the one without the property stayed listed `loaded failed`, and the one with it was unloaded (`LoadState=not-found`).

The assumptions, checked on home-pc on 2026-11-01 (T175 build note `01-cgroups.md`): the user manager's cgroup delegates `cpu`, `memory` and `pids`; systemd is 262; Docker's cgroup driver is `systemd` on cgroup v2; the claude daemon was started from a Konsole tab, and every session it starts sits in that tab's scope under `user@1000.service`; and Daniel's own run of the probe moved such a process into `agent-team-probe.scope`.
The tests use a stub for the `busctl` call; a worker probes the user manager only with throwaway scopes of its own outside `agent-team.slice`, and a live check of a team session's placement is Daniel's or the coordinator's.

## Readings

The heartbeat's `capacity` step runs `team-capacity sample` on the lease holder every run, every 5 minutes, then, when that went well, `team-capacity load --json` for the health record ("Full cores" below), then `team-capacity place --quiet`, which places again any live team session, the coordinator and the assistant included, outside its slice (one the claude daemon restarted, say, as "Placement" says).
Each reading goes to `~/.local/state/agent-team/capacity/readings.jsonl`, kept for 24 hours.
Its machine's part (`bin/lib/reading.sh`) is the memory, what the other programs use, the 5-minute load average (`load: {five, cpus}`, null when it cannot be read) and the team's processes, found by their working directory, their descent and, on Linux, their place in `agent-team.slice`, their CPU read against a snapshot of the last reading's, `procs.tsv` beside the readings.
A snapshot misses a process that started and ended between two readings (a test, a compiler, a `shellcheck`), so on Linux the team's CPU is its slice's instead: each reading keeps `agent-team.slice`'s `CPUUsageNSec` as `team_cpu_nsec` (null off Linux, when the user manager does not answer, or with no counter).
With a snapshot and that counter in this reading and the newest stored one, `cpu.team` is the counter's rise (all of it when it fell), plus the team's processes outside the slice since the snapshot, over the seconds, plus the stacks' share of a core, and `cpu.others` leaves out every process in the slice; else both are the processes' sums.
The CPU rules read more from it: on Linux the machine's busy, idle and steal cores since that snapshot (`cpu.busy`, `cpu.idle`, `cpu.steal`), what the team's and the gate's containers use, and the coordinator's side's use, the process trees of the sessions named `coordinator` and `assistant`, with `teamd`'s unit for the memory.
On top of it, each reading says each task's use:

- On Linux, a task's memory is its slice's working set plus swap, plus its team processes outside the team's slice (their proportional set size plus swap), plus its running team stacks (their `task` label), since Docker's containers are outside every user slice.
- Its CPU is its slice's `CPUUsageNSec` since the newest stored reading, plus its processes outside the slice since the snapshot, plus its stacks' share of a core.
- Elsewhere, or for a task with no slice, it is every process that is the task's: one whose working directory is the task's held worktree or below it, or that descends from one.
- Each live team session's use is its scope's on Linux (its working set plus swap and `CPUUsageNSec`), else its process tree's, but every admitted run in it ("The run table" below: its `team-heavy` and what it runs), whose cost is its own kind's.
- A reading's `runs` holds one item per entry of the run table, `{id, kind, task, exclusive, state, pid, memory, session}`: `memory` is what the entry's sampler last wrote, 0 unless the run is admitted, and `session` the live team session whose process tree holds its `pid`, else null.
  A run is a heavy run, which holds the heavy-run lock and is `exclusive`, or a test run, which takes no lock and shares the machine.
- Each session in a reading has `runs`, the bytes of the test runs that are its own, so its samples can count them; a heavy run is never in it.
- `capacity/live.json` keeps a `sum` and an `n` for each live session: each reading adds the session's use plus its `runs` to `sum`, and 1 to `n`.
- The gate runs a pipeline while a process works in one of its worktrees, `~/.no-mistakes/worktrees/...`; its use is its daemon unit's working set plus swap on Linux, else the processes in `~/.no-mistakes` and their descendants.
- A gate stack is in use (`in_use`) while a process works in its worktree, the gate run's repository root its `worktree` label names (with no label, while the gate runs a pipeline).

`team-capacity status` says the newest reading, taking one first when the newest is over 10 minutes old.
Its second line is the load now, `cpu: <the load's words>`, and its JSON carries that object as `cpu_load`.
Its last line is the newest quota reading of Claude's plan limits, `team-quota status`'s (`quota: week 72% (resets Mon 09:00), 5h 23%, read 12 min ago`), and its JSON carries that object as `quota`; a `team-quota` that fails is said on that line and changes nothing else.
A user manager or a session list that does not answer is said in the reading (`"systemd": false`, `"sessions": false`), and the reading still goes in.
`team-doctor`'s `resources` line warns on the lease holder when the newest reading is over 15 minutes old.

CodeGraph's memory is read with one line, run on the machine in a shell:

```
pgrep -f '[c]odegraph' | while read -r p; do awk '/^(VmRSS|RssAnon|VmSwap):/ {v[$1]=$2} END {print v["VmRSS:"]+0, v["RssAnon:"]+v["VmSwap:"]}' /proc/"$p"/status 2>/dev/null; done | awk '{n++; r+=$1; o+=$2} END {printf "%d processes, %.0f MB RSS, %.0f MB own (anon + swap)\n", n, r/1024, o/1024}'
```

It prints `<n> processes, <n> MB RSS, <n> MB own (anon + swap)`, the sum over every process whose command line says `codegraph`.
What it counts is the stand-ins (`team codegraph-mcp`, whose command line has the word, one for each planner, builder or reviewer launched with CodeGraph's server; no launch gives that server any more), a call's CodeGraph steps while one runs, and any CodeGraph server a session launched before T919 still holds.
"Own" is `RssAnon` plus `VmSwap`, a per-process stand-in for the team's measure of working set plus swap (the ADR "the team's memory use counts swap"); the RSS sum counts a page shared between processes once for each, so it overstates physical RAM by those pages.
Before T919 (2026-12-16 16:05 UTC on home-pc, 22 sessions each holding CodeGraph's own MCP server): 49 processes, 3,663 MB RSS, 4,474 MB own; the 22 sessions' share was 4,315 MB own, 1,133 MB of it anon and 3,181 MB of it swap.
Physical RAM was then about 1.2 GB (the anon pages plus at most 71 MB of shared file pages), the rest of the use sat in swap.
After T919 each such session held one idle stand-in, 8 MB RSS and 1.3 MB own in a release build (16 MB and 2.6 MB in a debug build), with no CodeGraph process between calls.
Projected from that one stand-in, not measured, 22 sessions would read about 180 MB RSS and 30 MB own: about 4.4 GB less by the team's measure, about 1.2 GB less physical RAM and 3.2 GB less swap.
No machine-wide reading after the change is recorded here: one counts only once no session launched before it is alive.
Measured by hand on 2026-12-17 with CodeGraph 1.6.5: a stand-in's two calls took 0.71 seconds each (a sync, then an explore, on the team's own worktree), and CodeGraph's own server for a scratch index of `crates/` held a proxy, its child and a daemon, 3 processes, 496 MB RSS and 247 MB own, the daemon ending 5 minutes after its last proxy.

## Learned costs

So that admission can rest on what work costs on this machine, each reading also keeps what it saw running in `capacity/live.json`, and each item that ended adds one line to `capacity/costs.jsonl`: `{at, kind, peak_bytes, cpu_seconds, seconds, measure}`, its `measure` `docker` for a stack (`docker stats`' use) and `footprint` for the rest, the working set plus the swap.
A session's line also has `mean_bytes`, its `sum / n` ("Readings") rounded: its average use, its test runs included.
A line from before T883 has the measure `working_set`, the working set without the swap: it stays a sample of its kind beside the `footprint` lines, but for a session's, which has no `mean_bytes` (below), and a peak kept in `live.json` under `working_set` ends as a `footprint` line.
A session's line also has `session`, the id `capacity/live.json` kept it under, and `task`, the task the readings placed it in, so a session's peak can be joined to its launch and its task; no other kind's line has them, and no estimate reads them.

| Kind | Ends when | Its peak |
| - | - | - |
| `session:<role>` | the session list no longer has the session | the highest, over the readings, of its use (its scope's footprint on Linux, its tree's memory elsewhere) plus its `runs`, so it holds the test runs it starts and never a heavy run; its line also names its `session` and `task` |
| `stack:<project>` | Docker no longer runs the stack | the highest memory the readings saw it use |
| `gate` | no gate pipeline runs | the highest memory its daemon used while one ran |
| `heavy:<kind>`, `test:<kind>` | `team-heavy run` or `test` ends | the highest of its scope's footprint, sampled every 2 seconds from the first look that reads any and once more inside the scope as the command ends (elsewhere its process tree's resident memory, its process group and every descendant of the command, one GNU `timeout` moved to a group of its own included, sampled the same way) |

A session list or a Docker that did not answer ends nothing, so a hiccup never writes a false sample.
The readings are 5 minutes apart, so a session's peak and average are what they saw, one session's average is rough, and a session shorter than that may never be seen; a run's samples are 2 seconds apart, so a spike shorter than that may be missed.
The kernel's own `MemoryPeak` is not used, since it counts the page cache: a builder's learned 3.2 to 3.7 GiB on 2026-11-09 came from it, while the readings saw builders at 0.1 to 0.9 GiB.
A stack's kind needs its registered project, read from the held worktree its `worktree` label names, so a gate's stack has none and writes no sample.

A run measures itself: `team-heavy run` or `test` runs its command in a process group of its own and, on Linux, in a transient scope `agent-team-heavy-<pid>.scope` in its task's slice (`AGENT_TEAM_TASK`'s, else `agent-team.slice`), and writes its line when the command ends.
A heavy run's kind is `heavy:tests-run` for the whole of `tests/run`, `heavy:tests-run-shellcheck`, `heavy:tests-run-bats` or `heavy:tests-run-toolkits` for one of its parts, `heavy:checks:<project>` for `team-checks` and `heavy:nightly-suite` for the MacBook's nightly run.
A test run's kind is `test:agent-team:shellcheck` for `tests/run shellcheck` with one or two scripts to check, `test:agent-team:tests-run-rust` for `tests/run rust`, and `test:<project>:<command>` for a routed call ("Who asks" below).
A run given no kind takes its label's first word, its file name when it is a path, so a script's kind is one from every checkout and no path goes in `costs.jsonl`.
When systemd's user manager does not answer, the run says so once and goes in its process group alone, measured as on macOS.
A run that was stopped, or whose memory no look read, writes nothing, since its peak would understate the kind's; a run stopped to free memory ("Memory pressure" below) writes its line when its peak is above its estimate, which can only raise it, but for a heavy run the pass held at the idle room because its size is not known ("The pass" below), which writes none, since its peak could lower its kind's estimate.
`team-heavy stop` ends the whole tree of the run that holds the heavy-run lock, and `team-heavy stop --task T<n>` that of every live run of the task (its scope on Linux, its process group's TERM then KILL after 10 seconds), so a worker blocked in a test returns to read its STOW.
It never reaches a Docker container the run started, which rootful Docker keeps outside the scope and the process group, and the stopped test's own cleanup never runs: a team stack goes with its task's stack, by `team-stack`, and any other container stays: a stopped `tests/run toolkits` leaves its throwaway MongoDB (`toolkit-test-<hex>`, labelled `agent-team-test=toolkits`) running, which `team-janitor`'s report lists as not the team's and only a hand removal (`docker rm --force --volumes <name>`) takes.

`team-capacity costs` gives each kind's estimate: from 5 samples, the 90th percentile of the last 20 samples plus 10%; before that, the seed.
A `session:<role>` kind's samples are the `mean_bytes` of its lines that have one, so its estimate is the role's average use, such as `session:builder: 0.6 GiB, learned from 7 sessions' average use, 0.3 GiB to 0.6 GiB`; a session line without `mean_bytes` is never a sample.
It is the 90th percentile and not the plain mean because the difference between a role's estimate and a session's own use is the room its runs are paid from ("What is reserved"), and a margin above the average keeps the test runs' queue short; over 20 sessions it also smooths the rough average of one.
A kind of one part of `tests/run` also names `heavy:tests-run` as the kind to seed from, so until it has 5 samples of its own it is estimated at the lower of `heavy_gib` and that kind's estimate, since the parts run one after another and so the whole suite's peak bounds each.
A heavy run of a kind not measured yet whose estimate is over what an idle machine has free is admitted at that room when it is `test_gib` or more ("The pass" below), so that there a seed does not keep its kind from ever running and learning its own figure.
Every other kind's samples are the peaks of its lines in their kind's measure: a stack's `docker`, and a stack's line from before 2026-11-09, which has no measure, since `docker stats` never counted the page cache; the rest's `footprint` or `working_set`.
The rest's lines from before 2026-11-09 have no measure, their peaks the kernel's `MemoryPeak`, page cache counted, so they stay in `costs.jsonl` and are never samples, and each such kind is on its seed again until it has 5 new ones.
But such a peak bounds the same work's working set from above, so while such a kind, never a session's, has fewer than 5 samples and 5 or more of those old lines, its estimate is the lower of its seed and what those lines give the same way (`source` `before`): on home-pc on 2026-11-09 a tests run's old lines gave 2.7 GiB against `heavy_gib`'s 5, so leaving the old lines out never raises its estimate above what they give.
The seeds are `capacity.json`'s `session_gib` (0.5), `heavy_gib` (5), `test_gib` (1.5, a test run's) and `gate_gib` (2.2), and for a stack the sum of its services' `mem_limit`s as the readings last saw it running (`team-stack ls --json`'s `memory_limit_bytes`).
The seeds' evidence: 13 sessions at 0.3 to 0.55 GiB each, one heavy run 4 to 6 GiB and a gate about 2.2 GiB (T19's measure), from the plan's deep dive of 2026-11-01.

A `test:` or `heavy:` kind also has cores, which `team-capacity costs --json` gives as `cores` with `cores_source`.
A line's cores are its `cpu_seconds` over its `seconds`, taken as 1 when under.
From 5 lines that hold both on, the kind's cores are the 90th percentile of the last 20, never under 0.5; before that, the seed, `test_cores` or `heavy_cores`.
While a kind that names another to seed from has not learned its own cores, it takes the lower of the two kinds'.
The floor of 0.5 is there because a run on a crowded machine gets fewer cores than it wants, so what is learned drifts down just when the limit should hold.

A `test:` or `heavy:` kind also has a hold, the core-hours of the allowance a run of it needs ("The pass" below).
From 5 lines with a `cpu_seconds` on, it is the 90th percentile of the last 20; before that, 0.02 for a test run and 0.15 for a heavy run.
On Linux with `base_cores` set, the line of a run that had the limit at the base for part of its time also has `slowed`, how long that was.

## Admission

A worker launch and a stack each start only when their learned cost fits the level's memory budget beside what is already reserved, and a heavy run or a test run only when the pass over the run table admits it ("The run table" below), so the team never takes room it has not been given.
No launch reserves CPU: the slice's quota holds what the team uses, and new work alone also waits while the machine's cores are full and, with `base_cores` set, while the team's base is full or the team is held to it ("Full cores" below).
A stack waits, too, while the allowance holds it back: with `base_cores` set it is admitted only while the limit is the ceiling and some allowance is left that no live run holds, and refused it says `no room for stack:<project>: waiting for allowance: ...` ("The pass" below), or that the host limits the machine.
Of the admissions, only the pass counts a run's expected cores and holds it to the allowance, so a session and a gate run ask it for none.

`team-capacity admit --kind <kind> [--task T<n>]` decides under an exclusive lock, `~/.local/state/agent-team/capacity.lock`, so two launches never both take the last room.
What it judges from, but for the run table, the level and the admissions kept, is read before it takes the lock, so that on a slow machine none of that holds another admission up: the load, the week, the stored readings, with a reading taken first when the newest is over 10 minutes old, as `status` does, the estimates, and, with a session admission within its 10 minutes, the launches and the session list.
Under the lock it reads the run table, the level and the admissions kept, judges by them and by what it read before, and writes the admission, so what another admission wrote meanwhile is reserved.
It reads the ledger to judge new work only when new work waits for CPU and the kind is a session with a `--task`, also before the lock.
Nothing is built under the lock, and nothing a holder starts keeps it.
The project registry is read through the `team` binary, which `team_cli_path` builds when it is missing or stale, so an admission that needs the registry (a stack's, or one with a running stack in a stored reading) reads it before it takes the lock, and one whose checkout has no current binary builds it while the others go on.
`admit --entry` for an entry already admitted, or one not exclusive that a fresh pass left waiting, takes no reading and reads no registry.
Every script that holds the lock hides its descriptor from the programs its work under the lock starts (`holding_privately` in `bin/lib/runs.sh`; only `flock` and the exit's removal of temporary files get it), so one of them that outlives the holder, a build server above all, never keeps the lock.

What is reserved is "What is reserved" above.

The kind's estimate is `team-capacity costs`'s; a stack it has none of yet is weighed at the `mem_limit`s `team-stack up` gives (`--seed-bytes`), a session kind it does not list at `session_gib`, and anything else with no estimate at 0, so the next reading weighs it by its use.
When the reserved memory plus the estimate is at most the budget, a stack is not held back by the allowance, new work need not wait for CPU, and for a session the week is not held ("The week's reserve" below), it exits 0 and keeps the admission, its id first on stdout; else it exits 75 with the reason on stderr and what makes room, such as `no room for session:reviewer at minor (30%): 8.9 GiB of 9.2 GiB reserved, a reviewer needs 0.5 GiB; room comes when the team's work shrinks or the level rises`; at none, `no room for session:reviewer: the team is at level none: nothing starts; room comes when Daniel raises the level` (in automatic mode, "when the level rises").
`team-capacity status --json` says what is reserved (`reserved`: the total, each part and each item) and what room is left (`room`), and `team-level status` reports the same split.
Each item that is an admission or stands for one (an `admissions` item, and a stack an admission names) carries `admission`, the admission's id, or null for an entry with none, so a reservation that looks wrong can be traced to the admission that made it.

Every admission has an id, 12 lowercase hex digits `admit` makes from `/dev/urandom`, printed alone as the first line of its stdout and kept in its `admitted.json` entry, `{id, at, kind, task, name, bytes}`; a refusal or a failure prints none.
`team-capacity release <id>` ends an admission at once: under the same lock it removes that entry, printing `released admission <id>: <kind> of <task>`, and with no such entry (released, expired, never made) it prints `no admission <id>: nothing to release` and still exits 0, so an exit handler never fails a script that is already ending; it reads no reading, level or session list, so it is fast.
A malformed id is a usage error (exit 2).
A lock still held after 2 minutes is exit 75 for `release` and for `admit` alike, `--dry-run` included, with `team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes` on stderr, no id on stdout and nothing written to `admitted.json`.
An admission, `--dry-run` and `--entry` included, gives the `jq` programs that read the run table and judge 30 seconds from taking the lock: with one still running then, or to be started after, it lets the lock go, keeps no admission and exits 75, with `team-capacity: held ~/.local/state/agent-team/capacity.lock past its bound of 30 s; nothing was admitted, try again` on stderr.
The bound does not cut short the `flock` that asks each run table entry whether it is held, `--entry`'s read of the memory and pressure, or the writes after a judgment, so a hold can pass 30 seconds by what those take.
An admission nobody releases still ends 10 minutes after it was made, as before, though `admit` counts those 10 minutes to when it read the stored readings, not to when it got the lock, so that a long wait for the lock drops none made after a fresh reading.
For that, an admission's write keeps each entry in `capacity/admitted.json` that it does not release for a stopped session until an hour past its 10 minutes, though it reserves nothing to one that reads it then, and `release` removes such an entry and answers `no admission`.

Who asks:

| Caller | Kind | With no room |
| - | - | - |
| `team-worker` | `session:<role>`, once it has stopped the task's finished sessions, which `--freed` leaves out, since the reading still holds them; it logs the id on its `launch` as `admission`, and releases the admission on any end before that launch is logged | exits 75 with the reason, launching nothing; T0 and ops are never asked |
| `team-stack up` | `stack:<project>`, once the disk floor holds; it releases the admission on any end before its `up -d --wait` has returned 0, then keeps its id in the stack's record, which `stop` and `down` release (`sops/docker.md`, "Admission") | waits within `wait_minutes`, re-checking every 30 seconds, then exits 75 (`sops/docker.md`, "Admission"); a stack whose network is to be made first waits, before its admission, up to `wait_minutes` for the heavy-run lock, then exits 75 (`sops/docker.md`, "Network changes and the heavy-run lock") |
| `team-heavy run` | `heavy:<kind>`, by `admit --entry` with its run table entry, once it holds the heavy-run lock; the entry goes at every end of the run | lets the lock go, says once why it waits, asks again every 5 seconds within its `--wait`, level none included, then exits 75 with the reason; under a run already (`TEAM_HEAVY_HELD`, or a test run's `TEAM_RUN_ENTRY`), and with no team home (CI, a fresh clone), it asks nothing |
| `team-heavy test` | `test:<kind>`, by `admit --entry` with its run table entry and no lock | waits ("A test run's wait" below); under a test run already (`TEAM_RUN_ENTRY`), and with no team home, it asks nothing |
| a worker's call through the router (`bin/lib/test-router`) | `test:<project>:<command>`, as a `team-heavy test` run of the whole call | as `team-heavy test` |

The router routes only a call that starts with one of its project's test commands, `NAME=value` settings, quoted or not, one leading `cd <dir>` and one leading load of the stack's environment (`eval "$(<path>/team-stack env)"`, ended by `&&`, `;` or a line end) aside, and names no self-admitting command (`team-heavy`, `team-checks` or `tests/run`, anywhere in the line).
It reads the call by the rule `bin/lib/test-router`'s header states, runs none of a setting's value, and refuses nothing of its own, so every other call runs as it did; the `team-heavy test` run it makes of a call refuses one that runs a whole test file, as any test run does ("A whole test file" below).
A project's test commands are the team's default list (`team project --help=full` names it), or the key `test_commands` of its entry in the project registry, each command 1 to 4 words, a longer one listed before a shorter one it starts with, since the first that matches names the kind.
So a project without the key is routed by the default list.
A key replaces that list, so it names every command the project wants routed.
An empty list leaves the project unrouted: only a command that asks for itself (`team-heavy`, `team-checks` or `tests/run`) has its spikes admitted, while its builders still reserve their average.
`team-worker` gives the route to a builder's, planner's and reviewer's session at its launch, so a session keeps what it was launched with.

An admission that fails for another reason (a malformed `capacity.json`, no reading to size the budget by) fails the caller with its reason, but for a test run ("A test run's wait" below).
A held lock's 75 is "not now" to each caller as no room is; `team-open`'s room check says which it met: `no room to open a task: <reason>` for no room, `cannot tell yet whether a task fits: <reason>` for the lock.
`team-worker` logs its own 75 as the task's park, `paused cause=room role=<role>` (`cause=limit` for the week's reserve, below), and the coordinator launches it again on `team-sweep`'s `level-launch` finding ("Shrinking and growing back").
The park `cause=room` covers a launch refused for room and one whose admission judged nothing (a held lock, or the bound above): its `reason` holds the admission's own line, which says which it was.
A worker that gets a stack's 75 reports `paused` with it.

### The week's reserve

The week is Claude Code's `seven_day` usage window, and its use is `week` in `team-quota status --json`.
That is the newest usage reading's that holds the week while that reading is at most 60 minutes old, else the newest reading's of any kind that holds it, a session's status line included.
`capacity_week` in `bin/lib/capacity.jq` is the one judge of it.
`admit` judges level none, then memory, then a stack's allowance, then whether new work waits for CPU, then the week, and refuses a `session:<role>` kind with exit 75 while the week's use is at or over `quota_reserve` before its reset: `no room for session:builder: the week is at 96%, at its 95% reserve; it resets Thu 09:00`.
The line rounds the use down, while the check compares the use unrounded.
The reserve stops launches alone: running sessions go on, and no `stack:` or `gate` admission and no heavy or test run is refused for it.
T0 and ops are never asked, and the coordinator and the assistant start from scripts that ask `team-capacity` for no admission.
A week that is not known admits the launch, a dry run too, with one line on stderr saying why, such as `team-capacity: the week's usage was last read 61 min ago, so its reserve is not held`: a reading over 60 minutes old, a window that has reset since its reading, no reading, or a `team-quota` that fails.
While the week is held, `team-capacity plan` says so in a line of its own before its lists, and fits no stowed task and no refused launch, so no `level-resume` or `level-launch` finding names one.
`team queue list` then says `no room: the week is at ...`, unless it has an earlier reason (level none, no budget, over budget, new work waiting for CPU), so no `queue-ready` finding names a proposal.
`team-worker` logs a launch refused for the week as `paused cause=limit role=<role>`, and once the week is no longer held and the launch would be admitted, with nothing holding it, `level-launch` names it, the oldest refusal first: "level: T5 is under the week's reserve again: launch its reviewer, refused for the week at <time>".
To change the reserve, on Daniel's word, set `quota_reserve` in the machine's `~/.config/agent-team/capacity.json` (100 turns the check off); the next admission reads it.

### The run table

Every heavy run and test run has an entry in the run table, `~/.local/state/agent-team/capacity/runs/<id>/`: a `lock`, which its `team-heavy` holds by `flock` while it lives, `entry.json`, and `use`, what the run's sampler last wrote.
An entry is live while its lock is held, and whoever reads the table removes a dead one, so a run that ended or was killed holds nothing.
A reading removes only a directory named as an id is, 12 lowercase hex digits, and nothing from a table that is a link; `team-capacity status` and `plan` in a session that may not write `capacity.lock`, a topic one, take the lock on a descriptor that only reads and remove nothing.
The table's entries are made, changed and removed only under `capacity.lock`; only a run's `use` file is written without it, by the run's sampler.
An entry is `queued` while a heavy run waits for the heavy-run lock, `waiting` while it asks for room and `admitted` once the pass has admitted it, when it records the memory estimate and the cores the pass counted, or once a test run goes on without admission, when it records its kind's estimate and no cores, and is counted at its kind's cores.
A heavy run takes the heavy-run lock before it asks, since Conventioner's `scripts/e2e-lock.sh` and `team-stack` hold that lock with no entry.
A test run takes no lock.
`team-heavy runs` lists the live entries.

### The pass

`team-capacity admit --entry <id>` answers a run by the pass, the one place that decides when a run starts.
It admits nobody at level none, while the host limits the machine, or under the pressure "Memory pressure" below says.
Else it walks the waiting entries oldest first, by when each first asked, and admits every one that fits, the asker included.
A heavy run is admitted only at its own asking.
One that fits in another run's pass is held, its estimate and its cores taken off what is left.
While a heavy run is admitted, and once an earlier one was admitted or held in the walk, the next heavy run is passed, taking nothing.
A waiter that does not fit, or that the allowance does not cover, is passed by those behind it, until it has waited 120 seconds since it asked and its memory fits the idle room, the room with no run live: then nobody behind it is admitted.
Its cores always fit then, since one run may go alone.
So a large run is passed for two minutes at most, and one that does not fit an idle machine never blocks the line.
The size of a heavy run is not known while its kind has fewer than 5 samples of its own.
When such a run's estimate is over the idle room and the idle room is at least `test_gib`, the pass estimates it at the idle room instead.
So it is admitted once no run is live, nobody behind it is admitted once it has waited 120 seconds, its entry records that figure, which later passes and the relief count, and its `team-heavy` says as it starts `team-heavy: the size of a heavy:<kind> run is not known yet, so it starts alone, held at the <figure> free for runs`.
With less than `test_gib` of idle room it waits, and when its estimate is over `test_gib` its line says that its size is not known and how much must be free.
A heavy run of a kind with 5 samples or more is never held under its estimate.
A test run that finds a pass under 5 seconds old with its own reason in it takes that answer, since a pass costs about 0.7 seconds on the laptop.

A run fits when its memory and its cores both fit and, with `base_cores` set, the allowance covers it.
The allowance covers it, however free the base is, when the limit is the ceiling and what is left, less what the live runs' holds have not used and the holds of those the walk admitted or held before it, is at least its hold.
A run's hold is the core-hours it needs: 0.02 for a test run and 0.15 for a heavy one until its kind's is learned ("Learned costs"), and at most half the allowance in force.
A live run's unused hold is its hold less the CPU time it has used.
Only heavy and test runs hold allowance: a session and a gate run ask it for none, and a stack, which holds none, only waits while the allowance holds it back ("Admission" above).

Its memory fits when its estimate is at most its room, the lower of two:

- the free room: the memory the machine has available now, less `reserve_gib` (nothing with `memory_gib` set), less the claims, less what each admitted entry holds over its use;
- the share room: the level's share of the newest reading's total, or with `memory_gib` set the memory budget, less the team's memory and swap outside its runs, what the coordinator's side holds outside them, the claims, and what the admitted entries hold.

The claims are what the reserved stacks, gates and admissions, and with `memory_gib` set the coordinator's side, are over their use: the room promised to work that has not grown yet.
An admitted entry holds the larger of its estimate and its peak, never less than its use; a test run admitted 10 minutes holds its peak alone, while a heavy run, whose spike may come late, holds the larger of the two for its whole time.
A run's estimate is its kind's ("Learned costs"), else `test_gib` or `heavy_gib`, or the idle room for a heavy run of a size not known, as above.
So when a pass admits a run, the team's memory outside its runs, the claims and what the runs hold fit the level's budget as that pass read it: for as long as the other programs and the sessions use what the pass saw, no run takes the team over it, and no task is stowed to make room for one.
On Linux the claims keep this true of the kernel's limit too, since the slice's `MemoryHigh` is at least the budget less the stacks' reservations ("The limits").

Its cores fit when, with those the admitted entries hold and those of the runs the walk has held, they are at most the limit ("The cores runs may use"), or when no run is admitted or held, so one run may always go alone.
A run's cores are its kind's ("Learned costs"), else `test_cores` or `heavy_cores`; an entry the pass admitted holds those it was admitted with.

A run left waiting hears why, the first of the host's limit, the allowance, memory and cores that holds it:

- `no room for <kind>: the host limits this machine since 22:19, so nothing heavy starts until it lifts`;
- `no room for <kind>: waiting for allowance: 0.1 of 6 core-hours left, 0.05 of it held by live runs, this run needs 0.15; about 12 minutes at the present use`;
- `no room for <kind>: it needs <estimate>, and <room> is free for runs now: ...; room comes when a run ends or memory frees`, with what the room is made of;
- `no room for <kind>: it needs <cores> cores, and <free> of <limit> are free for runs now: <overbook> x <base> cores, <held> held by <n> live run(s); room comes when a run ends`.

The allowance's line ends by what would end the wait: `; it starts once live runs have used or released their holds`, `; it starts once the level step raises the quota`, `; about <n> minutes at the present use`, or `; none refills while the team uses its whole base`, and with the team's use unread it names none.
A heavy run that was set aside for adds `, <hold> set aside for <label> (<its kind>), which is next`.
`team-capacity admit`'s header gives every line.

On Linux, a run that failed after the limit was the base for some of it says so as its last line, `team-heavy: this run was slowed for <n> of its <m> minutes, since the allowance was empty: a time limit in it may be what failed, so run it again before you read it as a broken test`, or `since the host limited this machine`.
A run that was stopped, or exited 75, says nothing of it.

### A test run's wait

A test run waits once, for up to `--wait` minutes (30, or `TEAM_TEST_WAIT_MINUTES`), for the room its command needs, and the command starts only then.
The first time it is not admitted it says `team-heavy: waiting up to <n> minutes for room: <reason>; if this call moves to the background it goes on waiting there: do not start it again`, and once admitted `team-heavy: started after waiting <n> s for room`.
The `<reason>` is a line carried unchanged: the last one the asking gave, or the one a fresh pass holds for the run.
It is usually the pass's reason, such as the memory, the cores, an older run or memory pressure ("The pass" above), and otherwise any "try again" (exit 75) line of `team-capacity admit`, such as one for `capacity.lock` held too long ("Admission" above), or `team-heavy`'s own for an asking that gave no answer in its time.
A wait that outlives its Bash call therefore goes on in the background, and the worker waits for it there.
At the wait's end it exits 75 with `team-heavy: no room after <n> minutes: <reason>; report paused with this line`, and at level none at once.
When the asking itself fails, or no entry can be made, it says `team-heavy: warning: could not ask for room (<reason>); running without admission` and runs the command: its entry, when it has one, is admitted with the kind's estimate, and later passes count it at that estimate and its kind's cores.

A run that has waited 60 minutes or more for allowance raises an alert, one an hour at most, its wait carried over its retries, those of the same task and label within 10 minutes: `a run has waited <n> min for the CPU allowance: <label> (<kind>) of T<n>; the last hour refilled ...; the tasks to stow, planning first: ...; nothing was stowed`.

### A whole test file

`team-heavy test`, which a worker's routed call runs through, refuses a command that runs a whole test file or more, before it asks, makes or starts anything, and exits 77:

`team-heavy: this runs every test of <files>: name the ones your change reaches, for example <the runner's way>; for the whole file run: team-heavy test --whole-file "<why>" -- <command>`

A command that names no file says `this runs every test <runner words> finds`, and more than 3 files print as `<first> and <n> more`.
The run needs either a name, the way its runner takes one (`-f '<part of one name>|<part of another>'` for bats), or `--whole-file` with the reason, one line of text, which goes on the run's cost line as `whole_file`.
What names a test, runner by runner, is the data of `bin/lib/test-names.json`, judged by `bin/lib/test-names.jq`: a runner with no row is not judged, nor is a command under a test run already or with `--whole-file`, and data of the wrong shape fails a run that is judged, with its reason (exit 1).

### Memory pressure

The admission reads memory as it is, and the pressure says when that was not enough.
It is `normal`, `warn` or `critical`: on Linux from `/proc/pressure/memory` and the team slice's `memory.pressure`, the higher of the two, critical when a `full` line's `avg10` is 10 or more and else warn when a `some` line's is; on macOS from `kern.memorystatus_vm_pressure_level`.
A signal that cannot be read counts as normal, and on Linux the doctor warns when `/proc/pressure/memory` cannot be read.
Under warn runs go one at a time: the pass admits nobody while an admitted entry is live.
Under critical it admits nobody, and one live run is stopped: each admitted run's sampler reads the pressure with every sample and, when it is critical, calls `team-capacity relieve`, which names the run furthest above its estimate, else the one admitted last.
Only that run's own `team-heavy` stops it, with exit 75 and `team-heavy: stopped this run to free memory: <why>; run it again, and it waits for room`; no process signals another's run, and nothing but a run is stopped.
One run is named per 10 seconds at most, and on Linux `avg10` is a decaying average over about 10 seconds that stands high after the stall has ended, so while the last relief is under 30 seconds old, another run is named only when the figure has not fallen below that relief's.
Each relief is a line of `capacity/runs/relief.log`, its last 200 kept.

### What the admission does not cover

On Linux the slice's `MemoryHigh` and `MemoryMax` stay the hard limit under all of it; macOS has none, and there the admission, the pressure gate and the relief are what hold.
These runs and spikes are the stated limits:

- a command no route names;
- a test command behind an unlisted wrapper, after another command (a leading `cd <dir>` aside) or on a later line, or beside a self-admitting command in one call;
- a heavy run of a measured kind that does not fit beside the team, or one of a size not known whose estimate is over the idle room while that room is under `test_gib`: it waits for the team to shrink, and exits 75 at its wait's end;
- a heavy run of a size not known, held at the idle room: it may need more, which the pressure gate and the relief catch, and on Linux the slice's limits, and if memory frees while it runs, another run may be admitted beside it;
- a run whose `team-heavy` and sampler are both killed: its entry is dead and holds nothing, while its command may run on, seen only as memory the machine no longer has;
- pressure no run caused (an unrouted command, Daniel's own programs): the relief stops a run that is not the cause, and the budget and the stow plan hold the sessions;
- a test run whose entry could not be made;
- a session launched before its project had a route, until it ends;
- a session's CPU outside its runs, which the runs' limit does not count, but for the coordinator's and the assistant's;
- the CPU total on macOS, which nothing holds, whatever the limit admits;
- a compile the compile server's unit runs ("The compile server" above): it is outside the run's scope, so the run's cost line counts neither its CPU nor its memory, and the learned estimate and cores of its kind can be low.

## Full cores

Memory alone does not say whether the machine can take more: on 2026-12-21 the VPS had a load of 29 on 8 cores while the check said there was room for one more task.
So `team-capacity` also reads the machine's 5-minute load average, and new work waits while the cores are full.
"Full" means a load per core, the load over the machine's cores, at or above `load_per_core` (1.5), a load of 12 on 8 cores, on a machine that stood under a tenth idle over the newest reading.
macOS counts no idle time, and a reading over 15 minutes old says none, so there the load alone decides.
A high load on a machine with idle time is not full: it is the team's work queued behind the team's own quota, and the words are `load 30 on 10 cores over 5 minutes, 3 per core; the team is at its own limit of 4 cores, its work queues there; the machine is 55% idle`.

With `base_cores` set, new work also waits for the team's own sake, whatever the load:

- the team's base is full: its steady use and the new session's estimate pass `session_share` of the base.
  The steady use is what the team's sessions, containers and coordinator use, its heavy runs and gate apart, on average over the last 15 minutes.
  A session's estimate is 0.15 core until five sessions of its role that ran 15 minutes or more have a line in the costs, then the 90th percentile of the average cores of the last 20 of those, and a session admitted in the last 15 minutes counts at the larger of its estimate and its use.
  The refusal is `the team's base is full: its sessions, containers and coordinator use 1.6 cores, and new sessions stop at 1.68 of the base of 2.4; room comes when a session ends`;
- the team is held to its base: the allowance is spent, `the allowance is spent, so sessions and runs share the base; room comes in about 12 minutes at the present use`, or the host limits the machine, `the host limits this machine since 22:19, so sessions and runs share the base; room comes when it lifts`.

The same launches wait for each, those of the table below.

| Launch | While new work waits for CPU | Why |
| - | - | - |
| A new task (`team-open`, the queue), asked with no `--task` | waits | It is what Daniel's word is about |
| The first launch of a role in a task, but a reviewer's (a task's first planner, topic or builder) | waits | A planned task's first builder is where its CPU use starts |
| Any role of a task stowed, waiting to resume, a reviewer or a role it launched before included: this row wins over the two below | waits | A stowed task holds nothing meanwhile, and 12 of the 21 launches behind that load of 29 were these |
| A reviewer | passes | It ends work in flight |
| A role the task has launched before: a fix round, the next ticket's builder, a relaunch of a stopped or crashed worker | passes | It carries on work in flight |
| A stack, a heavy run, a test run, the gate (`stack:`, `heavy:`, `test:`, `gate`) | passes | They belong to a running session; the allowance holds the first three by its own rules ("Admission" above) |
| T0 and ops | never asked | As for memory |

A ticket's builder beside another in a parallel phase passes too, since the phase's cap of 3 bounds it.
`launch_is_new` in `bin/lib/ledger.jq` is the one statement of which role of a task is new work, and `cpu_load` in `bin/lib/capacity.jq` the one judge of the load.

`admit` judges level none, then memory, then a stack's allowance, then the CPU, and refuses new work on full cores with exit 75: `no room for session:builder: the machine's cores are full since 22:19: load 29.02 on 8 cores over 5 minutes, 3.63 per core, 4% idle, and new work waits at 1.5 or more; room comes when the running work eases`.
While new work waits, `team queue list` says there is no room, naming the reason unless the level is none, no reading gives a budget or the team is over budget, so no `queue-ready` finding names a proposal, and `plan` fits no stowed task and no refused launch of new work, so no `level-resume` or `level-launch` finding names one.
Once the reason ends, `level-resume`, `level-launch` and `queue-ready` name what waited, as after any refusal for room.
No bypass by time lets one in, since it would add load to what is still full; the work in flight may finish, so the team's own load drains.

### Reading the load

- The load is the second field of `/proc/loadavg` on Linux, and the second number of `LC_ALL=C sysctl -n vm.loadavg` on macOS; the cores are `nproc --all`, so a worker's own launch and the coordinator's judge one figure.
- The idle share is the newest reading's, from the kernel's own idle time, of which time the host withheld is no part.
- `team-capacity load [--json]` says the load now and takes no reading, and no lock but, with `--json` while a run has waited for allowance, the one it reads the run table under.
- A load that cannot be read (no file, a failing `sysctl`, text without three numbers, no count of the cores) admits by memory, the admission's line ending `; the load average could not be read (<reason>), so memory alone decides`.
- Each reading keeps the load, so the figure can be judged against real days.
  "Full since" is the earliest of the unbroken run of latest readings that are each full at today's figure, each at most 15 minutes after the one before and the newest at most 15 minutes old, so time nobody read is never counted.

### Why this signal and this figure

The 5-minute load average is the figure Daniel and the coordinator quote, exists on Linux and macOS, is one instant read, and its window is the kernel's, so the check keeps no state of its own for it.
It counts the jobs that wait, so it tells "full" from "far too full".
The cores in use, which each reading holds, cannot: on 2026-12-21 the slice's quota capped the team at about 6.9 of the VPS's 8 cores, so they read 5.5 to 6.5 while the load was 29, a host that withholds CPU lowers them further, and they can be 10 minutes old.
Pressure stall information is missing on macOS, so the rule could not be the same there.
The idle time is asked beside the load since the team's quota holds its runs below the machine's cores: their jobs queue and raise the load while cores stand free.

At 1.5, one suite run never holds a launch back by itself: a suite runs at most `team-capacity jobs` processes, 7 on 8 cores, under 0.9 per core alone.
The rest of the team's work beside it is what the readings show: of the 191 kept from 2026-12-21 22:06 to 2026-12-22 13:56 UTC, the median is 3.0 of 8 cores in use and the 90th percentile 5.8, suites included, and the load is at least that, since cores in use leave out the jobs that wait.
Computed with the average's 5-minute decay, such a suite beside 4 busy cores reads 1.37 per core even if it never ends; beside 5.8 it reaches the figure after 11 minutes, and two suites at once beside 4 busy cores pass it within 5.
The load of 29 was 3.6 per core; from a load of 2, 29 runnable jobs cross the figure after 2.3 minutes, and from 29 back to 4 it eases after 5.7.
A figure of 1.0 was rejected, since one 5-minute suite beside 4 busy cores would hold every launch back.
The figure is computed, not measured over days, since no reading kept the load before, so the retro can propose another.

### Its limits

- The average follows a burst only 2 to 3 minutes after its sessions work, so a burst's first launches still pass, and several stowed tasks may come back at once when the load eases; memory, and the sweep's naming one stowed task at a time, bound them.
- Crashed workers' relaunches pass, as work in flight, however many at once; memory bounds them.
- Linux counts jobs hung on a disk in the load, and work the team does not run (Daniel's programs, a runaway process, a host that withholds CPU) fills the cores too: new work waits all the same, until it ends or the figure is raised.
- A load that hovers around the figure starts "full since" again at each reading under it, so waiting tasks may go in one or two at each dip with no alert; the resources line and `team queue list` show that wait.

To raise the figure, on Daniel's word, set `load_per_core` in the machine's `~/.config/agent-team/capacity.json`; the next admission reads it.

### Where it shows

- The resources line ends `; load 0.4 per core`, or `; load 3.63 per core, full since 22:19, so new work waits` (without `since 22:19` when no recent reading is full), or `; load unreadable`, everywhere it is shown.
  For the team's own reasons it ends `; the team's base is full since 22:19, so new work waits` or `; the team is held to its base, so new work waits`, and for a queued load `; the team is at its own limit of 4 cores, its work queues there; the machine is 55% idle`.
- `team-level status` says the load's words after its cores line, and `team-capacity status` in its `cpu:` line.
- Once the cores have been full for 60 minutes, the heartbeat posts one alert in `#coordinator`, "The cores on <machine> have been full since <HH:MM>, so new tasks and stowed ones wait while the work in flight goes on: ...", which names `load_per_core`, and marks it resolved once they ease or the load cannot be read.
  It is no sweep finding, since there is nothing for the coordinator to fix.
- A base full for 60 minutes raises the same alert in its own words, "The team on <machine> has been at its base since <HH:MM>, so new tasks and stowed ones wait ...", which names `session_share` and `base_cores`.
- So does a team held to its base for 60 minutes, by a spent allowance or a host's limit: "The team on <machine> has been held to its base since <HH:MM>, so new tasks and stowed ones wait ...", which says which of the two holds it and names no figure to raise.
  A change of what holds new work dates the wait anew, so this alert can be marked resolved while new work still waits, and posted again.
- Each new episode of the host's limit raises its own alert ("The host's limit" above), and so does a run that waits an hour for allowance ("A test run's wait" above).
- Of the load, `team-doctor` warns only when the average cannot be read, and fails when the cores cannot be counted ("What the doctor says" below).

## Stowing

`team-stow` sets chosen tasks aside on this machine without releasing anything, so their memory comes back to the level's budget and Daniel's programs.
Level none, a handoff and a shutdown take the same path: none stows every task through it, and `team-handoff` runs `team-stow --all --cause handoff` as its stow step, with `--down` for a handoff to another machine and without it for a shutdown (`team-handoff --here`, `sops/portability.md`), so the stacks a restart comes back to keep their data.
It runs on the lease holder, once each task's live workers have answered the coordinator's `T<n> STOW`, or have not in time; it refuses elsewhere, and exits 75 while the lease is unconfirmed (GitHub unreachable, no `teamd` serving).

`team-stow T<n>... [--down] [--cause level|handoff] [--json]`, or `--all` for every open task, takes these steps, one line per step and task, each safe to run again:

1. branches: each task's branches checked against origin's before any of its sessions stops; a diverged branch refuses its task, naming it, and its workers keep running; a ticket worktree's branch is never read on origin nor pushed, and step 5 checks it;
   then stowing: a `stowing` logged for each task left, `{machine, cause, roles}`, unless one stands already (`team-stow --begin`'s) or the task is stowed from this machine already (a second stow): it has no unfinished work, and its latest machine event (`stowed`, `launch`, `worktree-moved`) is a `stowed` from this machine;
   its `roles`, and the `stowed`'s, are the task's unfinished work, then, while no launch but an ops one has followed its latest `stowed`, each role of that `stowed` that nothing has ended since, so a second stow with no such launch before it keeps the names of the workers that wait;
2. sessions: `claude stop` then `claude rm` for each `T<n>-<role>` session in any state but stopped (`claude agents --json --all`, which also lists one whose turn is done), a ticket builder's `T<n>-builder-NN` among them; an ops session is ended with `team-ops-end`, never carried; one that will not stop refuses its task;
3. stacks: `team-stack stop --worktree <path>` for each worktree whose project has a stack block, its data kept (`team-stack down`, saving the logs, with `--down`); one that fails is said, and the task still stows;
   one that fails with Docker off, its daemon not to be connected to, is no failure: the step says there is nothing to stop;
4. checkpoint: `team-checkpoint --force`, once per run, none when every task left was stowed already and no session was stopped;
5. branches: each task branch pushed to its origin when strictly ahead, checked again first; a ticket worktree is kept only when the checkpoint's `wip/<project>/T<n>--NN` holds its head and uncommitted changes, else it refuses its task;
6. stowed: one `stowed` per task, with `cause` `level` (the default) or `handoff`; none when the task is stowed from this machine already, as step 1 has it, with the same worktrees.
   Its `sessions` names the sessions this run stopped and those an earlier run of the same lease stopped without stowing the task (one interrupted, or whose push failed), which `~/.local/state/agent-team/stow.json` keeps until the task is stowed.
   A `stowing` standing always gets its `stowed`, even for a task stowed already.
   When they differ (a branch's head changed since) and no `stowing` stands, this step logs one first.

A refused task is said on stderr with its reason, the others still stow, and the exit is 1; `--json` prints `{tasks: [{task, worktrees, roles, sessions, cause}], refused: [{task, reason}]}`.

A stow under way is recorded, so a compaction or a restart between the STOW and the run never plans the same stow again: the level and handoff skills run `team-stow <tasks> --begin` (or `--all --begin --cause handoff`) before they send STOW, which only logs each open task's `stowing` with none standing, saying "stowing: T<n> since <ts>" (or "already since <ts>"), and for a task stowed from this machine already logs none, saying "stowing: T<n> is stowed from <machine> already".
A step that fails and still leaves its task stowed, a stack's stop or down or a `claude rm` after its `claude stop`, is logged at once as `stow-step-failed` (`{machine, step, reason}`, with `project` for a stack), which `team-resume`'s report names until the task's next launch, an ops launch apart.
A task refused after its `stowing` gets a `stow-failed` with the refusal as its `reason`, and a run that stops on a step (a checkpoint that fails, exit 1 or 75) logs, from its exit trap, a `stow-failed` with "the run stopped: <its last error line>" for each task whose `stowing` stands and that it did not stow.
While a `stowing` stands, `team-capacity plan` never names the task to stow, resume or launch, and counts what it holds as freed already, so no other task stows in its place; `team-state` shows "stowing since <ts>", and `team-sweep` names one standing 30 minutes with no `stowed` or `stow-failed` ("T<n> stowing: stowing since <ts> (<cause>), with no stowed; next: run team-stow T<n>, which finishes the stow or logs stow-failed").

A task is stowed, waiting to resume, while its latest `stowed`, for the level or a handoff, or its `stow-failed`, which keeps its `stowing`'s roles, names roles to relaunch and no launch follows it (`stowed_awaiting_resume` in `bin/lib/ledger.jq`); a stowed with no `cause`, as every line before `team-stow` has, is a handoff's.

`team-stow T<n>... --wait`, or `--all`, only reads: it waits until each live worker, ops apart, of the tasks whose stowing stands has logged its `paused` `stowed` after it, a topic's included, ends at the last one or after 10 minutes, and names each that has not answered (its header has the lines it prints as it waits and ends).
An answer counts only if its pause still stands when the wait reads it: a worker whose pause a `resumed` had already ended has gone on and is still waited for, however old the `stowing`; an answer the wait has counted is not taken back by a later `resumed`.
The level and handoff skills run it in the background after they send STOW, in place of waiting themselves.

`team-stow T<n>... --stop-runs` does only this, on any machine: `team-heavy stop --task T<n>` ends every live run of the task in the run table, heavy or test, waiting or running, and in each of the task's worktrees whose project delivers through no-mistakes, `no-mistakes axi abort` cancels the run `no-mistakes axi` shows active on its branch.
A worker blocked in a foreground test or gate then returns and reads the STOW already sent; a manual drop runs it right after the STOWs, and an automatic one does not, so a running test or gate finishes.

The steps live in `bin/lib/stow.sh`, which `team-stow` alone sources.

## Shrinking and growing back

When the budget shrinks below what the team's work reserves, the team first stops what nobody needs, then stows tasks, newest first, until the rest fits; when room comes back, the stowed tasks come back, oldest first.
`team-capacity plan [--json]` says both, from the stored readings only, the load now, the ledger and the session list (an unreadable one fails it).

Over budget is what the newest reading reserves (as `team-capacity status --json` counts it, but for the heavy run's part of the room kept for runs, "What is reserved") above the level's memory budget, or at none any open task with a live worker or a running stack.
It counts only once it is confirmed: the reading before the newest was over too, or the last level change is newer than that reading.
So one reading over never stows a task, and a change Daniel makes takes effect at once.

While it is confirmed, the plan's steps, in order, each with what it frees (the reservations it ends, the room for runs taken again over what is left):

1. stop each finished session: idle, its work handed on, by the rule `team-worker` stops a task's own sessions by (`handed_on_launches` in `bin/lib/ledger.jq`), over every open task; with no new launch, a builder counts only once a later builder has launched in its worktree, or for a ticket builder once its ticket's `ticket-done` follows (but for the latest launch of a `built` ticket, which `team-next --fill` still asks to merge the task branch), since a builder whose PR is open still takes the review's findings; for a builder with no ticket that later launch hands its work on, even when Claude Code calls it blocked for a last summary with no dialog open, while a ticket builder's is handed on, as for `team-worker`, by its ticket's `ticket-done`, a `done` of its session, or a stow and a later launch of its worktree (a `built` ticket's latest launch by neither of the first two);
2. stop each running team stack of an open task (its worktree's own, kind `dev`) that no busy session, Daniel's own included, works in, and whose task's walk does not count now;
3. stow the open tasks with a live worker or a reservation left, the most recently opened first (its work the least invested) and any whose walk counts now after every other, until what is left fits; at none, every one, a walk's included; a task whose `stowing` stands is never named, and what it holds counts as freed.

A walk counts while `team-ui T<n> --walk` has it on and the latest of its start and its `walk-message` events is at most 4 hours old (`walk_holds` in `bin/lib/ledger.jq`), since stowing one frees little and Daniel is waiting on it.
`team-thread wait` logs a `walk-message` for an interview walk, and `team-ui --capture --note-file` for a walk in the task's own thread; a message of Daniel's reaching neither does not reset the clock.
Past the 4 hours the walk no longer counts in either step, and `team-sweep`'s `walk-stale` finding names it for the coordinator to ask Daniel about.

The heartbeat's `level` step (`team-level tick`) takes steps 1 and 2 itself, since they lose nothing: `claude stop`, bounded 30 seconds, for each session, and `team-stack stop --worktree <path>`, its data kept, for each stack, one heartbeat log line each, such as "stopped T7-reviewer r7r7r7r7, its work handed on, to bring the team under its budget at minor (30%): frees 1.0 GiB".
Step 1 seldom finds a session: the heartbeat's `finished` step, before the `capacity` step's reading, stops the same finished sessions on every run, whatever the level and budget (`team-timers --help`), but for a planner whose task has no `plan-approved`, which it keeps since a refusal of its tickets goes back to it.
So step 1 is left only that planner and the sessions that step could not stop.
Step 3 is the coordinator's: `team-sweep`'s `level-stow` finding names the tasks in that order, newest first ("level: over budget at minor (30%): stow T174, then T171"), and the coordinator runs `team-stow <tasks> --begin`, sends each live worker its STOW, then runs `team-stow` with `cause` `level`.
`team-level`'s acknowledgement of a change and its automatic post name the same tasks, in task number order.

A task is stowed, waiting to resume, while its latest `stowed` (or `stow-failed`, with its `stowing`'s roles) names roles to relaunch and no launch follows it, whatever its `cause`: a task a handoff or a shutdown stowed that the resume could not relaunch (at none, or a launch refused with 75) waits for room as one stowed for the level does.
The plan's resume list is those tasks, oldest stow first, each with the estimate of its roles to relaunch (its `stowed`'s `roles`, each at its `session:<role>` estimate), whether that fits beside what is reserved now, and what holds it, if anything; at none nothing fits, and while new work waits for CPU ("Full cores" above) no stowed task does, nor a refused launch of new work.
A stowed task is on hold while Daniel's hold (a park of cause `daniel-hold`) or an ask no launch went past (`team-worker --past-ask`) stands, wherever it was logged, or while a `held`, `waiting` or `blocked` logged after its latest `stowed` stands (`stow_hold` in `bin/lib/ledger.jq`), and the plan's line for it ends ", on hold, not relaunched: <what holds it>".
Any other wait or block logged before the stow does not hold it, since it was the stowed worker's own state (a planner interviewing Daniel), which its relaunch resumes, and neither does a `paused`, which every stow logs; a `resumed id=<that park>` lifts the hold (Daniel's hold only with `message=` of their word).
`team-sweep`'s `level-resume` finding names the first that fits, is not on hold and whose first role `team-capacity admit --dry-run` admits ("level: T171 fits again: relaunch its builder"), one task at a time, and each launch is still admitted on its own, so one refused with 75 waits for the next `level-resume`.
A launch refused with 75 for a task that is not stowed waits the same way: while a `paused` refusing it stands (its cause `room`, or `limit` for the week, and its role, as `team-worker` logs them, or on an old line as `park_cause` in `bin/lib/ledger.jq` reads its "no room for session:<role>" words), the plan's launch list holds it, oldest refusal first, and `level-launch` names the first whose roles fit, that is not on hold and whose first role `team-capacity admit --dry-run` admits, naming that role alone ("level: T5 has room again: launch its reviewer, refused for room at <time>", or for the week "level: T5 is under the week's reserve again: launch its reviewer, refused for the week at <time>"), until a launch of its role, a `resumed id=<its park>` or a `resumed all=true` ends the refusal.
Such a task is on hold by the same rule, its latest refusal in the stow's place (`hold_since` in `bin/lib/ledger.jq`), and the plan's line for it ends ", on hold, not launched: <what holds it>".
The plan reads the stored reading, and a dry-run admission takes a newer one once it is 10 minutes old, so the sweep names no task whose first role the admission would refuse on it; a relaunch's other roles are judged by the plan alone, on the stored reading, and room that goes between the finding and the launch is still refused with 75.
A look's dry runs together take at most 20 s.
A `team-capacity plan` that fails, a dry-run admission that fails other than by refusing, or dry runs that reach that bound are one `level` finding naming the reason, in their place.

## OOM priority

Every process in `agent-team.slice` runs at `oom_score_adj` 1000, the kernel's highest, so in a global OOM the kernel kills the largest team process first, while any is left, and never a desktop app at the desktop's 200.
`team-capacity place`, which every launch but T0's and every heartbeat run, raises each process of the slice (found by its cgroup under `/proc`) that runs below 1000 to it, and says "raised <n> team process(es) to OOM priority 1000" unless `--quiet` or none was raised; children inherit it.
A process that ended meanwhile is skipped, any other refusal is a line on stderr, and neither changes `place`'s exit status.
The gate daemon's drop-in, `agent-team.conf`, sets `OOMScoreAdjust=1000` after `Slice=`, so the gate's runs start at it; `install` rewrites a drop-in without it.
Session scopes have no such setting (`OOMScoreAdjust=` is an exec setting of services), so the sweep covers them.
The team's Docker containers run as root outside the slice and keep Docker's OOM priority.
macOS has no cgroups, so nothing is raised there.

## What the doctor says

`team-doctor`'s `resources` line reads `team-capacity check --json`.
Its reason starts with the level's words, as `team-level` acknowledges a change, the load's short form last.
It warns when the load average cannot be read, since new work is then admitted by memory alone (`team-capacity load` says why), and fails when the cores cannot be counted, but never warns on full cores, which are the team at work; the doctor's `health` line passes too when the alert that new work has waited for cores is its only problem.
That `health` line warns while the host limits the machine ("The host's limit" above).
It warns while `capacity.json` sets no `base_cores`.
It warns, too, over a figure the file still sets that the budget no longer reads, naming it: `reserve_cores` with `base_cores` set, `reserve_gib` with `memory_gib` set, and `full_share` with both.
It fails when the user's systemd does not answer or its cgroup does not delegate `cpu` and `memory`, which only Daniel can change (a `user@.service` drop-in, with sudo), since the level's limits need the slice; `team-resume`, which stops on any FAIL, and `team-load-check`, which stops on every FAIL but the gate's and other projects', stop there too.
It fails on a `capacity.json` or a `level.jsonl` line that is malformed, naming it.
It warns when the slice or a gate daemon's drop-in is not installed as `install` writes it (`team-capacity install`, Daniel's yes), when the gate's daemon still runs outside the slice or on another GitHub login than its drop-in names (its restart waits on a pipeline), when a live team session runs outside its task's slice (`team-capacity place`, or the heartbeat's next run), and on the lease holder when no reading is under 15 minutes old (the `capacity` step's lines in the heartbeat log say why).
For the lead slice it warns when `agent-lead.slice`, `agent.slice` or, where `teamd`'s service exists, `teamd`'s drop-in is not as `install` writes it, when `teamd` runs outside the slice, when the slice's `cpu.weight` is not ten times `agent-team.slice`'s, and, once the slice is installed, when a live coordinator or assistant runs outside it.
Unless `lead_memory_gib` is 0 it also warns when a slice above the leads has a `memory.low` under the setting (for `user.slice`, `user-<uid>.slice` and `user@<uid>.service` its fix is the root step), when `/sys/fs/cgroup` is mounted without `memory_recursiveprot`, and when a lead's scope holds under half of the memory its processes have of their own (its fix: start that session again with its launcher).
It warns, naming `team-capacity place`, when a process in `agent-team.slice` runs below the team's OOM priority 1000 ("<n> team process(es) in agent-team.slice run below the team's OOM priority 1000 (the lowest at <value>)"), on Linux only.
On Linux it warns when a server listens on the compile server's port while the team's unit is not active ("a compile server that is not the team's listens on port <n>, under the limits of whoever started it"; "The compile server").
It warns on what the task slots left, which nothing reads since levels replaced them: `~/.config/agent-team/slots.json`, `~/.local/state/agent-team/slots/` (their readings) and `~/.local/state/agent-team/slots.lock`, naming whichever are present, its fix `rm -r` of them.
On Linux with the slice installed it warns, naming `team-level apply`, when the limits last applied are missing or another mode and level's than the record's, or the slice's CPU quota is not theirs, as after a reboot.
On Linux the passing reason, after the level's words, is "systemd backend: agent-team.slice holds the team, <n> live team session(s) in it".
macOS has no cgroups: `install` and `place` change nothing there, and the line passes with "macOS backend, admission and stow only: no cgroups, so no hard CPU or memory limit holds the team's sessions, heavy runs or gate; the team's containers' CPU is held with docker update, and their memory within Docker Desktop's VM"; its warnings and failures are only the ones on any OS above.
`team-capacity check --json` carries the backend as `backend`, `systemd` on Linux and `macos` on macOS, on every verdict.
On macOS only, the doctor's `power` line reads `pmset -g batt`'s first line: it passes on AC power ("on AC power; keep the lid open while this Mac holds the team, since caffeinate keeps it from idle sleep only"), and warns on battery power ("on battery power: a closed lid or a flat battery sleeps this Mac and stops the team, and the lease goes stale after 60 minutes", its fix "plug this Mac in, and keep its lid open while it holds the team") and when `pmset` is missing, fails or names neither source; it never fails, since a standby on battery is fine and `team-resume` stops only on a FAIL.
