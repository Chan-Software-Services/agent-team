---
kind: proof
covers: [bin/team-tokens, bin/team-checkpoint, bin/lib/code-follow.sh, bin/lib/disk.sh, bin/lib/team.sh, bin/team-snapshot, bin/team-current, bin/lib/ledger.jq, bin/lib/tmp.sh, bin/lib/ledger-read.sh, bin/lib/ledger-lines.awk, bin/lib/teamd.sh, bin/lib/tool-dirs, bin/team-sweep, bin/lib/inbox-rules, bin/team-thread, bin/lib/reading.sh, bin/team-quota]
task: T1016
verified: 2026-12-26
---

# A run of any of the team's 17 costliest scripts reads each input its answer depends on at least once, and starts each program it asks at least once

## Metric

This is the proof for the team's 17 costliest scripts, which T1016 changed in two PRs.
There are four comparisons, each on one machine and of the commits it names, and a script stands in at most three.

- **The first comparison** holds the six that the first PR changed: `team-tokens export`, the guards `session-records-guard`, `command-guard` and `team guard fence`, `team-janitor disk`, and `team-checkpoint`'s part of a worktree. It was made on the team's VPS, under Linux.
- **The second comparison** holds all of them but the export, those too that neither PR changed. It was made on the team's laptop, an Apple M1 under macOS, where the team then ran. Its base is 2a77c6a0f, `dev` with the first PR, T995 and T1017 in it. Its head is 536511203, the second PR's code with that base merged in. Rows 2, 6 and 11 were measured on it; the others on cd2c20e98, from which it differs in the current check alone, which no other row runs.
- **The third comparison** holds the five that run `team-quota status`, rows 1, 2, 5, 11 and 16, and that status itself. The status was changed after the second comparison, to read its day files once, and the team had moved back to the VPS by then, so both sides were taken again there. `dev` then changed the status too, and with it the timers' health, the list of the stacks and `team-next`, which these rows run, so the comparison was made once more with that in both sides, and only this last one is here. Its base is ebb682831, `dev` as it was merged into the second PR. Its head is db36abf1c, that merge. What the second comparison says of the five stands for its own head, and the table "All 17" has the third's figures for them.
- **The fourth comparison** holds the janitor's two steps and the thread archive, rows 15 and 17, each run whole as a dry run on the VPS on 2026-12-26. The one who measured the others may not run them, so the second comparison has their ledger questions alone, and the coordinator made this one, on Daniel's yes. Its base is the second's, 2a77c6a0f, and its head is 9dc43798a, the second's head with the change of the status. The table "All 17" has its figures for the two rows.

One change is in no figure of the four: 3fb61b85f, in the archive's list, which of the 17 only `team-checkpoint` runs.
It was measured alone, on one directory, and is in no figure of row 12's sum: "One archive of 104000 entries", below, has it.

The rows of the second and the fourth comparison were not taken again after that merge, since `dev` changed none of the code they measure between 2a77c6a0f and ebb682831:

- Of the library every script loads, `dev` changed only text that these rows load and never run: `boot_time`, `running_pids`, one function for a `cargo` build, and comments.
- In `team-quota` it changed the status and not `line`, and in `team-timers` the quota step and the health check, not the three parts row 7 measures.
- In `bin/team-log` it changed what a new line is refused for, not `check`.
- In `team guard fence` it changed what is said when a file cannot be read, and how long the reader may take, not the path of a call that passes.
- `team-tokens` is another matter: `dev` has changed its export since the first PR, by a new version of its scan that also reads the records of a compaction. Row 10 is the first PR's change at the first comparison's commits, and what the export costs on `dev` today was not measured.

The two machines' prices differ, so no script's figure on one is compared with a script's figure on the other.
Where this text says base and head with no more, in "Metric", "Model", "Bound" and "Measurement" up to the heading "The second comparison", it means the first comparison's.
There **base** is 39654ac93, where the branch and `dev` meet.
**Head** is b46a1f53b, the branch with its four changes, that commit merged in and the check of the export's kept entries.
The disk step was measured at these two.
The rest was measured before, most of it at cbdb6df2f, where the two then met, and 2c2201c96, the branch with that one merged in.
The code it runs is the same at the base and the head but for what "Measurement" names, which says too what was measured at which commits.
T995's faster ledger read is on both sides, and T1017's changes are on neither, so nothing that either saves is in a difference.

The metric is CPU seconds, user and system, children included, of one run.

- The second comparison: one run of the whole script over a copy of the ledger, 66729 lines and 20.73 MB, and of the team home's other records. A script that writes, posts or removes was not run whole by the one who measured, and stands there as the sum of its parts, marked as a sum.
- The fourth comparison: one whole dry run on the VPS, on its real directories, ledger and threads. A dry run removes and archives nothing.
- The export and the disk step: one run on the team's VPS, on its real transcripts, ledger and job directories.
- A guard: one call, given a Bash call whose command is `git push origin HEAD; rm -f /tmp/x`.
- The checkpoint: the parts that change, over the archives of the worktrees open on 2026-12-24, one worktree's tree, and one origin.

Wall time is no part of the metric: it is a limit that may not rise, and stands beside each figure.

## Model

A run's CPU is the sum of four things.

1. **Reading.** An input is a file's line, an entry of a directory with its type, size and time, or an outside program's answer. It is read whole or not at all, at a fixed price for its bytes or for the entry.
2. **Starting.** Each process costs its program's fixed start. A program that takes a process over by `exec` is charged a full start too, though it starts no process; only the bound of `team guard fence` takes a start off for that, which makes that bound lower and no other.
3. **Loading.** A program's text costs its compile by its size, or the smaller price of a compiled copy when one is kept.
4. **Its own answer.** Parsing, matching and working out what was read. The bound takes this as nothing.

What is assumed:

- A run asks the outside programs it asks today, each at least once when its answer needs one. The bound counts each such program once a run, however many files it is given, but for `gh` and `git`, of which one start gives only one of the answers needed, as the second comparison's points below say.
- What an earlier run kept counts only where today's script keeps it, and reading it costs its price. The export keeps each transcript's size and time, and a transcript whose size and time are those kept is the same transcript. None of these scripts keeps an answer worked out from the ledger, so a run whose answer depends on the ledger reads all of it. A kept thing counts as no more than today's script takes it for: a file in a task's archive tells the mirror what to copy, and is no mark that today's rules judged that file.
- A MB read has the price of the program that reads it today, and a look at an entry the price `find` pays, the one measured.
- A term is counted only where the text argues it. Where a count is not known, its term is nothing and the text says so.

It says nothing of a rewrite that asks other programs or keeps other state.

For the second, the third and the fourth comparison the model has four points more:

- **GitHub's answers are inputs of their own.** `gh` gives one answer a start, so each different answer costs one start of `gh`. What GitHub's own machines spend is no part of it.
- **One start of `git` answers for one worktree.** A `git` process works on one working tree with one index, and the tree of a worktree is made from its own files through an index of its own. So a run that needs the trees of several worktrees starts `git` once for each at least.
- **The ledger is read at the cheapest price there is**, that of `grep`, and what a script then parses of it is part of its answer. So the bound does not take the filter that the scripts use today for granted.
- **A script that runs another has at least the other's reads**, but where both read one input the bound counts it once. Bash is counted once a run as any program is, also for a script that starts others, so such a script's bound is low by their Bashes.

The unit costs, measured once on that VPS with Python 3.14.10 by the parts `units` and `prices` of the script under "Measurement":

| Unit | Price | How it was measured |
| - | - | - |
| Reading a MB by lines | 1.041 ms in Python, 3.326 ms in `jq -nR`, 0.419 ms in `grep -c` | The ledger's 18.3 MB read with nothing kept, less the same program on `/dev/null` |
| Reading a directory entry | 0.0023 ms | `find -printf '%s %T@ %p'` over 20100 entries, less a `find` of one |
| Starting a process | `bash` 1.47 ms, `jq` 2.26 ms, `python3 -I` 10.71 ms, `find` 0.97 ms, `grep` 1.09 ms, `git` 1.09 ms, the compiled `team` 1.85 ms | The median of 41 runs that do nothing, or as good as nothing: `--version` for `git`, `--help` for `team` |
| Loading a kB of Python | 0.125 ms compiled at the call, 0.0020 ms from a compiled copy with its source's hash checked | 20 compiles, and 200 loads, of `command_text.py`, 100 kB |

All four are CPU time.
The price of a start is that of a run that does nothing: what a script adds to it, its library and its own work, is in no price.
A parse is part of the answer and in no price: reading a MB of transcript and parsing it costs 3.43 ms.

The same prices on the laptop, for the second comparison alone:

| Unit | Price |
| - | - |
| Reading a MB by lines | 1.001 ms in `grep -aF` with two texts, 3.644 ms in `jq -nR` |
| Reading a directory entry | 0.0007 ms, `find` over 20000 entries |
| Starting a process | `bash` 6.94 ms, `jq` 4.61 ms, `python3 -I` 19.07 ms, `find` 2.23 ms, `grep` 2.55 ms, `git` 5.92 ms, `gh` 33.36 ms, the compiled `team` 3.30 ms, `/usr/bin/true` 3.35 ms |
| Loading a kB of Python | 0.0873 ms compiled at the call, 0.0123 ms from a compiled copy |

Their output is under "The laptop's unit prices", below, but for `grep`'s, whose output was not kept.
A start costs 1.8 to 6 times what it does on the VPS, but for `gh`'s, which costs less, and reading a MB by lines 1.1 to 2.4 times, so a script of many small programs is dearer here.

## Bound

**The argument, the same for each.**
Take an input the answer depends on, one that some other content would change the answer of, and a run that does not read it, nor anything kept that says it is unchanged.
Change that input to the other content.
The run sees nothing different, so it gives the same answer as before, and that answer is now wrong.
So a right run reads each such input at least once after it last changed, and the least count of reads is the number of distinct inputs.
A second read of an unchanged input is never needed.
In the same way a run whose answer needs a program's answer starts that program at least once, and where one start can give only one of the answers it needs, once for each.

### The export

- **One look at each transcript's size and time a run.** A transcript not looked at could have grown by a reply of a finished day, or be new. For one the kept state calls settled the first is taken not to happen, as the third point says, and the second alone asks for the look, since an entry is read whole or not at all.
- **The kept state once a run**, since the looks are compared with it.
- **Each new line of a transcript once.** An unread line could be a reply or a timestamp of a day the export writes. A line read in one run need not be read in another, so over a day this is counted for the day and not for a run: a run may leave the new lines of a transcript to a later one when no line there can change a day it writes. Today's script takes that to be so of a transcript it calls settled, one whose finished days have had each reply and each call's result, and reads its new lines at the next day's first export.
- **The ledger in a run that reads a session's main transcript.** Any line of it could be that session's launch, which gives the transcript its time rows. How far a run must read once it has found the launch is not argued here, so this term is nothing in every ratio. In a run that reads none no line of it changes a day file, so none is counted.

The kept state is counted at 191 bytes a transcript: the base's file held 867 of them in 165242 bytes at 00:36Z on 2026-12-24, its path, size and time each, and the head's holds more for some.
For 846 transcripts, 0.161 MB of it, a run with nothing new to write costs at least
10.71 + 846 x 0.0023 + 0.161 x 1.041 = **12.8 ms**, and for 879, 0.168 MB of it, **12.9 ms**.
Over a day each MB appended to the transcripts costs 1.041 ms once.
The script's own text is left out: how much of it such a run needs is not argued here.

### A guard's call

- **Its input once**, some hundred bytes, taken as nothing.
- **Bash, and each program it asks, once:** `jq` and Python for the two hooks, `team` and Python for the fence.
- **Each module whose code its rules call loaded once.** A rule not loaded, or changed unseen, could be the one that refuses. A compiled copy is enough, since Python checks the source's hash against it, so the least is the price of loading compiled: 331 kB for `command-guard`, its table with all six it calls, and 110 kB for the fence. For `session-records-guard` it is 307 kB, its table and the three it calls, and not the 55 kB of the four that only `command_rules.py` calls.

- `session-records-guard`: 1.47 + 2.26 + 10.71 + 307 x 0.0020 = **15.1 ms**.
- `command-guard`: 1.47 + 2.26 + 10.71 + 331 x 0.0020 = **15.1 ms**.
- `team guard fence`: 1.47 + 1.85 - 0.56 + 10.71 + 110 x 0.0020 = **13.7 ms**. Its Bash script becomes the compiled `team` by `exec`, so `team` costs no process of its own, and the whole start of `/usr/bin/true` is taken off for it, 0.56 ms by the same part `prices` that gives the other starts.

The text of the Bash library is left out of the bound: which of its functions a guard needs is not argued here.

### The janitor's disk step

- **One listing of the job directories a run**, since one not seen could be a job to clear. The looks at their `tmp` are left out: a job that is kept for its pid or its age is kept whatever its `tmp` holds, and how many are not is not known here.
- **The last change of each job whose answer hangs on it**, and of no other: that is a session done or failed, which is cleared only once it has been idle long enough. For one with a pid, of a closed task, not listed or stopped, the answer is the same whatever that time is. The bytes of those jobs' `state.json` were not counted, so their reading is nothing here.
- **The ledger and the session list once a run**, since either can change whose a job is. At the base and the head alike the step gives `jq` the ledger's file itself, with nothing before it that leaves lines out, so `jq`'s price is the one that counts.
- **Each entry of the capped stores once.** Their count is not known here, so this term is nothing, and so is the session list's.

For 100 job directories and a ledger of 18.41 MB read by `jq`:
1.47 + 2.26 + 0.97 + 100 x 0.0023 + 18.41 x 3.326 = **66.2 ms**.
Of that the part this change is about, the looks and the asking, is one `find`, 100 entries and one `jq`: 0.97 + 100 x 0.0023 + 2.26 = **3.5 ms**.

### The checkpoint's part of a worktree

- **Its task directory listed once.** Each path's name, type and size can decide what is left out.
- **Each kept file's bytes once.** Any line could be an address or an image's first bytes, for which the file is left out. A file left out by its name needs no read.
- **Its changed files once, and each tracked file's size and time once**, for its tree.
- **The names of its untracked files once**, for those that may hold a secret. The worktree measured had none, so its answer needed no more than git's word for it, and this term is nothing: the `jq` of `secret_paths`, which both sides ask all the same, is in no bound. The archives' lists ask `jq` and `git` too, and those starts are left out of their bound.
- **The origin's `wip/*` refs once a run**, not once a worktree: one answer holds them all, and a run pushes each worktree's own ref alone, after its tip was read, so none of its pushes makes another worktree's tip stale.

For the archives' lists of a run over 35 worktrees, read by one `find` and one `grep`, with no entry counted inside a directory left out and no byte of a file left out, 2131 entries and 36.068 MB stay:
0.97 + 1.09 + 2131 x 0.0023 + 36.068 x 0.419 = **22.1 ms**.
Bash's start is not in it, since the measured figures have the library's start taken off.
For the tree and the left-out names of one worktree of 2227 tracked files, which `git ls-tree -r --name-only 2c2201c96 | wc -l` counts, none of them changed:
1.47 + 1.09 + 2227 x 0.0023 = **7.7 ms**.
For the origin, the least is one `git ls-remote`, a count and not a time.
Its price is **25 ms**, the median of five such reads: git's own work for the network has no unit price here, so this is what one read costs today and not the least one could.

### Every script that asks the ledger, on the laptop

A line of the ledger not read could be a closing, a merge or a launch, which changes which tasks are open and whose a session is.
None of these scripts keeps an answer worked out from the ledger, so by the argument above each run reads all of it.
The least such a run costs is one Bash, one read of 20.73 MB at the cheapest price, and one `jq` for the answer:
6.94 + 2.55 + 20.73 x 1.001 + 4.61 = **34.9 ms**.
It is called the one ledger question below, and it is the bound of nine rows:

- **`team-sweep`**, `lib/inbox-rules`, `team-tickets`, `team-capacity plan`: the question alone. The session list, the readings, the registry and a task's ticket files are inputs too, whose sizes are small or not counted, so their terms are nothing.
- **`team-digest draft`**: it runs the sweep and asks the ledger for its own report, so the ledger is counted once and no more is argued.
- **`team-thread archive`**, `team-janitor tmp` and `disk`, each by its question of the ledger: a closing decides each.
- **`team-timers run`**: a heartbeat asks the ledger at least once. Its steps start other scripts of this list, each with a bound of its own here.
- **`team-level tick`**: it runs the plan, which asks the ledger, and a level status, for which no more is argued.

### The current check

It says of each of its items whether its line is well formed, its place exists, its review date is at most 7 days after it was added, its task has closed, and an earlier line is the same up to its place.

- **Its list once**, 0.024 MB, and **the ledger once**, since a closing or a merge anywhere in it ends an item.
- **Each item's place once**: a file not looked at could be gone. The list's items name 50 files of the team home, so 50 entries; the others name a page, a message or a ledger line.
- **No process for a date.** Whether a date is real, and how many days lie between two, hangs on its digits alone, which the list's one read has given. So the least count of `date` is none, however many items there are.
- **One process for all ids, or fewer.** An id is a function of its line's text. One program can take every text, so one is enough for any number; its price is not in the units, so it counts as nothing.
- **No second pass over the list.** Whether two items share a line is known when each line has been seen once.

6.94 + 2.55 + 20.73 x 1.001 + 4.61 + 0.024 x 1.001 + 50 x 0.0007 = **34.9 ms**, the ledger's part being nearly all of it.

### The look for held merge locks

A lock is held while a process has its file open.
What a run must see is the open files of the processes, one listing.
That listing names every open file at once, so it answers for any number of locks, and a second one in the same look can only say the same.
So the least count is **one look**, not one a lock file, with one listing of the lock directory.
A price in CPU is not given, since the listing's own work has no unit here.

### The snapshot

Its answer holds, for each open PR, its state and base, its checks, its required checks, the review's check and the commit's status, for some the commits it is behind, and for each project the list of open PRs.
Each of these is a field of the output, so another answer from GitHub gives another output, and by the argument above each is read at least once.
In the run measured they were **84 different answers**: 15 PRs with 77 between them, and the lists of 7 projects.

34.9 + 84 x 33.36 = **2837 ms**.

This counts an answer as today's calls cut it.
GitHub can give several in one query, which would be fewer starts, and the gap says how many.

### The third comparison's rows, on the VPS

The terms are those above, at the VPS's prices, for a ledger of 22.13 MB.
The one ledger question is 1.47 + 1.09 + 22.13 x 0.419 + 2.26 = **14.09 ms**, the bound of the sweep, the plan, the digest and the level tick.
The snapshot there needed **170 different answers**: 29 PRs with 163 between them, and the lists of 7 projects, so 14.09 + 170 x 51.06 = **8694 ms**.

### The fourth comparison's rows, on the VPS

The ledger held 21.77 MB in its lines dated up to the run's start, so the one ledger question is 1.47 + 1.09 + 21.77 x 0.419 + 2.26 = **13.94 ms**, the bound of `team-janitor tmp` and of `team-thread archive`.
`team-janitor disk` lists its 121 job directories too: 13.94 + 0.97 + 121 x 0.0023 = **15.19 ms**.
The other things the three read are not counted here: the names in the temp directories, the processes, the session list, the sizes of the capped stores, the topics' file, the inbox's answer and Discord's.
Their terms are nothing, so the three bounds are low by them.

### The guards and the status line, on the laptop

The terms are the first comparison's, at the laptop's prices:

- `session-records-guard`: 6.94 + 4.61 + 19.07 + 307 x 0.0123 = **34.4 ms**.
- `command-guard`, for a command that its text check passes: 6.94 + 4.61 = **11.6 ms**. For one that it hands to Python: 11.55 + 19.07 + 331 x 0.0123 = **34.7 ms**.
- `team guard fence`: 6.94 + 3.30 - 3.35 + 19.07 + 110 x 0.0123 = **27.3 ms**.
- `team-quota line`: Bash, the `jq` that reads its input, and the `team` that reads Daniel's zone, on which the reset times it prints hang: 6.94 + 4.61 + 3.30 = **14.9 ms**.

### A whole checkpoint, on the laptop

For the 36 open worktrees, by the terms of "The checkpoint's part of a worktree":

- the one ledger question, 34.9 ms, for which worktrees are open;
- the archives' lists: one `find`, 2596 kept files and 321 folders, and 46.578 MB of bytes, 2.23 + 2917 x 0.0007 + 46.578 x 1.001 = 50.9 ms, the start of `grep` being in the ledger question already, since a program counts once a run;
- the trees: one `git` a worktree, by the model's point on `git`, and one look at each of 66447 tracked files, 36 x 5.92 + 66447 x 0.0007 = 259.6 ms.

Together **345 ms**.
213 ms of it are the 36 starts of `git`: were one start enough for all 36 worktrees, it would be 138 ms, and the row's ratios 221 and 119.
The four counts were written down from a run of `checkpoint-inputs.sh`, whose output was not kept.
The mirrors, the pushes, the origin's read and the two commits are in no term, so the bound is low by what they need.

## Measurement

`measure.py` runs base and head one after the other, their order turned round each time.
It is kept in the team home at `tasks/T1016/scratch/measure/measure.py`.
Its work directory holds each commit's `bin/` and a copy of the ledger.

The figures were taken in two rounds.
The first, on 2026-12-23, compared the branch before `dev` was merged into it, 24f479c63, with where it then met `dev`, a93daf1b8.
Of it only what the merge cannot have changed is used here: the unit costs, the export's evening runs and its synthetic ones, the program counts, which were taken again and are the same, and the origin's reads.
The evening runs' base was the team's own checkout, at 06bde29e7.
`team-tokens`, with the one module it imports, is byte for byte the same file in a93daf1b8, 06bde29e7, cbdb6df2f and the base, and in 24f479c63 and 2c2201c96.
Its outputs are `out-1.txt`, `out-2.txt` and `out-3.txt` in the team home's `tasks/T1016/scratch--05/measure/`.
The second, on 2026-12-24, took again at cbdb6df2f and 2c2201c96 all that loads `team.sh` or folds the ledger: the guards, the disk step, the archives and the tree.
Its outputs are `out-deliver-1.txt` and `out-deliver-2.txt` beside the script:

```
git archive cbdb6df2f bin | tar -x -C <work>/base
git archive 2c2201c96 bin | tar -x -C <work>/head
cp ~/agent-team-records/ledger.jsonl <work>/home/
python3 -I measure.py <work> units prices secrets
python3 -I measure.py <work> guards archives
```

The first round ran the script on its own two commits, with the parts `units prices counts export origin secrets`, then `guards archives`, then `origin archives`, the part `origin` having been changed before the last to ask as the head's checkpoint does and five times.
Its guards, archives and tree, and its first `origin`, are used nowhere here.

After that round `dev` was merged into the branch again, which gives the base and the head named above.
Of the files under `bin/` that the measured parts run, `dev` had changed `bin/lib/ledger.jq` alone, by 15 lines added and 4 taken out.
The disk step loads it, so its three pairs were taken once more, at the base and the head, and the second round's are used nowhere here.
`team-janitor tmp` and a whole checkpoint load it too, and their figures are of one side alone and compared with nothing here, so they stand as they were taken, at 2c2201c96 and at cbdb6df2f.
On the head's side the export alone gained code: `scan_entry` looks at the shape of each entry of the kept state, so that one of another shape leads to a read.
It is in none of the export's runs below.
It reads nothing and starts nothing, and `scan-entry.py`, beside the script, times it at 0.18 to 1.03 us a call, so it adds at most 0.9 ms to a run over 879 transcripts, under 1% of one that reads none.

A figure in brackets is the least and the most of its runs.
The machine was at work on other things throughout, and more so in the second round, whose load average rose past 20: its wall times are long on both sides, and each pair of them was taken one after the other.

### The unit costs

From the first round, so base and head are that round's commits here.
Taken again in the second, under more load, each unit price came out 3 to 33% dearer; the lower prices are used, so no bound is the higher for the load.

```
parse 167 MB of JSON lines                   CPU  0.5914 s (0.5823 to 0.5973), wall  0.6766 s (0.5953 to 0.7557), 5 runs
  reading: 0.00343 CPU s a MB
find over 20100 entries                      CPU  0.0467 s (0.0449 to 0.0490), wall  0.0489 s (0.0466 to 0.0550), 9 runs
  looking: 2.3 CPU us an entry
1000 starts of /usr/bin/true                 CPU  0.8490 s (0.8366 to 0.8602), wall  1.1178 s (1.0051 to 1.5884), 5 runs
  starting: 0.846 CPU ms a process
20 compiles of 100 kB of Python              CPU  0.2616 s (0.2530 to 0.2819), wall  0.3386 s (0.2713 to 0.5137), 5 runs
  loading: 0.125 CPU ms a kB compiled
  the same loaded compiled, its source hashed: 0.0020 CPU ms a kB
  start of /usr/bin/true  0.56 CPU ms
  start of bash           1.47 CPU ms
  start of jq             2.26 CPU ms
  start of python3 -I     10.71 CPU ms
  start of find           0.97 CPU ms
  start of grep           1.09 CPU ms
  start of git            1.09 CPU ms
  start of date           0.85 CPU ms
  start of team           1.85 CPU ms
  a MB read by lines in python3  1.041 CPU ms (18.3 MB of the ledger)
  a MB read by lines in jq -nR   3.326 CPU ms (18.3 MB of the ledger)
  a MB read by lines in grep     0.419 CPU ms (18.3 MB of the ledger)
the library's start, base                    CPU  0.0258 s (0.0183 to 0.0309), wall  0.0259 s (0.0247 to 0.0532), 21 runs
the library's start, head                    CPU  0.0262 s (0.0187 to 0.0284), wall  0.0270 s (0.0251 to 0.0734), 21 runs
  team-tokens' own compile, 133 kB: 0.0204 CPU s
```

### The export, on real transcripts

What the base reads grows through the day, since it reads again every transcript that holds a reply of today: a few just after midnight UTC, and about half of them all by the evening.
So it was run at both ends of a day.
The coordinator ran `time team-tokens export` from each checkout, one after the other, from 22:05:01Z on 2026-12-23:

```
base  real 9.660 user 9.058 sys 0.463  read 414 of 846 transcripts; no day file changed; 12288 replies of today left for a later export
base  real 9.473 user 8.961 sys 0.444  read 414 of 846 transcripts; no day file changed; 12290 replies of today left for a later export
head  real 17.282 user 15.743 sys 1.000  read 846 of 846 transcripts; no day file changed; 414 transcripts hold today's replies or time, left for a later export
head  real 0.142 user 0.099 sys 0.042  read 0 of 846 transcripts; no day file changed; 414 transcripts hold today's replies or time, left for a later export
head  real 0.148 user 0.107 sys 0.040  read 0 of 846 transcripts; no day file changed; 414 transcripts hold today's replies or time, left for a later export
```

And again from 00:11:56Z on 2026-12-24, 12 minutes into the day, at cbdb6df2f and 2c2201c96:

```
base  real 0.822 user 0.706 sys 0.106  read 6 of 879 transcripts; no day file changed; 60 replies of today left for a later export
base  real 0.785 user 0.681 sys 0.098  read 6 of 879 transcripts; no day file changed; 61 replies of today left for a later export
head  real 19.089 user 17.038 sys 1.198  read 879 of 879 transcripts; no day file changed; 6 transcripts hold today's replies or time, left for a later export
head  real 0.303 user 0.234 sys 0.066  read 4 of 879 transcripts; no day file changed; 6 transcripts hold today's replies or time, left for a later export
head  real 0.151 user 0.107 sys 0.044  read 0 of 879 transcripts; no day file changed; 6 transcripts hold today's replies or time, left for a later export
```

The head's first run of each time reads everything once, since the kept state's version went up, and is left out of the comparison.
Its second run at midnight read the 4 transcripts that had grown, or were new, in the 19 s of the first.

No one figure is the export's gain: it is near 9.3 CPU s a run in the evening and just after midnight near 0.65, or 0.5 in the run that read 4 transcripts.
Between them, the heartbeats of 2026-12-23 logged 185 exports on the base's code.
Leaving out the one right after a run of the head's, which read all 846, they read 11 to 444 transcripts each, 276 at the mean.

These runs are seconds apart.
Between two heartbeats sessions work for 5 minutes, and the transcripts that grew and are not settled are read again, whole.
That figure cannot be had before the merge, since the base's heartbeats write the same state file: "The export in real heartbeats", below, has it.

On 80 synthetic transcripts of 165 MB, 40 of them holding today's replies, where from the fourth run on 10 grew by one reply each and one of those was not settled:

```
80 transcripts, 165 MB
run 1, the first run
  base: CPU 1.337 s, wall 1.384 s; exit 0; read 80 of 80 transcripts; wrote 1 day file and 1 time file; 12000 replies of today left for a later export
  head: CPU 1.521 s, wall 1.681 s; exit 0; read 80 of 80 transcripts; wrote 1 day file and 1 time file; 40 transcripts hold today's replies or time, left for a later export
run 2, nothing changed
  base: CPU 1.075 s, wall 1.090 s; exit 0; read 40 of 80 transcripts; no day file changed; 12000 replies of today left for a later export
  head: CPU 0.081 s, wall 0.083 s; exit 0; read 0 of 80 transcripts; no day file changed; 40 transcripts hold today's replies or time, left for a later export
run 3, nothing changed
  base: CPU 0.979 s, wall 1.015 s; exit 0; read 40 of 80 transcripts; no day file changed; 12000 replies of today left for a later export
  head: CPU 0.071 s, wall 0.075 s; exit 0; read 0 of 80 transcripts; no day file changed; 40 transcripts hold today's replies or time, left for a later export
run 4, some grew (10 transcripts)
  base: CPU 0.919 s, wall 0.953 s; exit 0; read 40 of 80 transcripts; no day file changed; 12010 replies of today left for a later export
  head: CPU 0.176 s, wall 0.180 s; exit 0; read 1 of 80 transcripts; no day file changed; 40 transcripts hold today's replies or time, left for a later export
run 5, some grew (10 transcripts)
  base: CPU 0.918 s, wall 0.945 s; exit 0; read 40 of 80 transcripts; no day file changed; 12020 replies of today left for a later export
  head: CPU 0.202 s, wall 0.207 s; exit 0; read 1 of 80 transcripts; no day file changed; 40 transcripts hold today's replies or time, left for a later export
the two sides' day files: the same
```

### The guards

40 calls of each on each side, then each guard's Python by its parts:

```
the compile, once a follow: 0.118 CPU s, exit 0, 12 modules
hooks/session-records-guard, base            CPU  0.1431 s (0.1370 to 0.1677), wall  0.5546 s (0.3479 to 1.0030), 40 runs
hooks/session-records-guard, head            CPU  0.1003 s (0.0949 to 0.1076), wall  0.4250 s (0.2837 to 0.6296), 40 runs
  exit 0, answers the same
hooks/command-guard, base                    CPU  0.1432 s (0.1348 to 0.1576), wall  0.5075 s (0.3300 to 0.8225), 40 runs
hooks/command-guard, head                    CPU  0.1137 s (0.1061 to 0.1242), wall  0.4194 s (0.2810 to 0.6080), 40 runs
  exit 0, answers the same
team guard fence, base                       CPU  0.0957 s (0.0909 to 0.1084), wall  0.4684 s (0.3039 to 0.8944), 40 runs
team guard fence, head                       CPU  0.0791 s (0.0740 to 0.0876), wall  0.4060 s (0.2996 to 0.5856), 40 runs
  exit 0, answers the same
  command_rules.py, 116 kB: 0.0709 CPU s run as a script, 0.0559 imported compiled (0.0150 is its own compile), python alone 0.0118
  session_records.py, 30 kB: 0.0615 CPU s run as a script, 0.0556 imported compiled (0.0059 is its own compile), python alone 0.0117
  fence_rules.py, 10 kB: 0.0372 CPU s run as a script, 0.0364 imported compiled (0.0009 is its own compile), python alone 0.0115
```

The spec's targets, 0.11, 0.12 and 0.09 s, are met.

### The janitor's disk step

The coordinator's dry runs, one after the other, from 02:07:12Z on 2026-12-24:

```
base  real 3.766 user 2.250 sys 1.669
head  real 3.013 user 2.107 sys 1.032  looked at 100 job directories, asked 23 when they last changed, 23 of them for a done or failed session; cpu: ledger 1.923 s, sessions 0.099 s, jobs 0.214 s, stores 0.827 s, rest 0.065 s
base  real 3.689 user 2.297 sys 1.566
head  real 3.008 user 2.075 sys 1.060  looked at 100 job directories, asked 23 when they last changed, 23 of them for a done or failed session; cpu: ledger 1.886 s, sessions 0.095 s, jobs 0.216 s, stores 0.857 s, rest 0.071 s
base  real 3.704 user 2.323 sys 1.535
head  real 3.202 user 2.105 sys 1.076  looked at 100 job directories, asked 23 when they last changed, 23 of them for a done or failed session; cpu: ledger 1.933 s, sessions 0.102 s, jobs 0.209 s, stores 0.865 s, rest 0.064 s
```

The base prints no split, so its share for the jobs is known only from a dry run the day before, of 0ec887c6f, the code before the change with only the last line added.
That run also gave the count that decided whether to build the change:

```
looked at 90 job directories, asked 32 when they last changed, 19 of them for a done or failed session; cpu: ledger 5.511 s, sessions 0.099 s, jobs 0.864 s, stores 1.854 s, rest 0.065 s
```

Of its 90 looks and 32 askings all but 19 go, 103 a run, over the 65 the plan asked for.
The spec's target is 0.0054 s less for each look that goes.
It is held to the whole step in the three pairs above, whose two sides differ in the looks and in the line the head prints: all 100 looks go, 0.54 s, and the head took 0.68 to 0.78 CPU s less.
The target counts the askings that go as looks too, and the base prints no count of its askings, so how many went in these pairs is not known.
The pair with the least gain covers 25 of them beside the 100 looks, and in the earlier run 13 were to go.
So the target is **met for the looks, and likely but not shown for the whole**.
What the earlier run says of the part alone, 0.864 s against 0.209 to 0.216 now, is a day apart and on other directories, 90 jobs and not 100, and is no such pair.

`team-janitor tmp --dry-run` gained a last line of the same kind and is otherwise as it was, so it has no bound here:

```
head  real 2.482 user 1.947 sys 0.302  looked at 4 stale names, 0 held by a process; cpu: ledger 1.805 s, processes 0.089 s, names 0.031 s, rest 0.314 s
```

### The checkpoint's parts

A checkpoint could not run whole on the head before the merge: "The checkpoint, whole and by its parts", below, has the runs after it.
The coordinator ran the base's whole, `time team-checkpoint --force`, twice from 00:01:42Z on 2026-12-24:

```
base  real 51.847 user 12.622 sys 18.027
base  real 49.301 user 11.942 sys 17.075
```

That is 30.6 and 29.0 CPU s, already under the spec's target of 33 s, which was set from a run of 48.0 s.
So that target shows nothing about this change: what counts is the head's runs beside these two.
Its changed parts are compared on the same directories.

The archives' lists, over the real archives of the open worktrees, twice:

```
round 1: 35 archives, 239 folders, 1896 files, 36.1 MB; CPU s less the library's start: base 8.54, head 2.94; wall with it: base 58.99, head 18.25; 34 answers the same, differing (name, only base, only head): [('T1016/scratch', 0, 2)]
  what must be read: 2131 entries, 1893 kept files, 36.068 MB
round 2: 35 archives, 239 folders, 1896 files, 36.1 MB; CPU s less the library's start: base 8.85, head 3.15; wall with it: base 60.18, head 20.31; 34 answers the same, differing (name, only base, only head): [('T1016/scratch', 0, 2)]
  what must be read: 2131 entries, 1893 kept files, 36.068 MB
```

The plan's own script for it, `archive-real.py`, gave 7.73 and 2.42 CPU s the day before over the 36 then open, 35 the same.
The one that differs is T1016's own, which holds two test repositories that are themselves folders named `dist` and `test-results`: the head leaves both out, the one change of an answer the plan names.

One worktree's tree with its left-out names, 20 runs each, the library's start in both, and the same tree:

```
a worktree's tree and its left-out names, base CPU  0.1570 s (0.1497 to 0.1633), wall  0.7678 s (0.6154 to 1.1650), 20 runs
a worktree's tree and its left-out names, head CPU  0.1224 s (0.1188 to 0.1263), wall  0.6149 s (0.5177 to 0.7812), 20 runs
  the same tree
  one list of the names: 0.0229 CPU s
```

The origin's refs, on agent-team's own origin, 36 `git ls-remote` that each ask for one `wip` name, none of which the origin holds, against one for `refs/heads/wip/*`, as the head's checkpoint asks:

```
36 reads of one ref each                     CPU  0.8254 s (0.8203 to 0.8335), wall  9.9068 s (9.3087 to 9.9408), 5 runs
one read of every wip ref                    CPU  0.0252 s (0.0235 to 0.0260), wall  0.2722 s (0.2391 to 0.2982), 5 runs
```

The programs one worktree starts, on a task directory of five plain files and on this branch's worktree, with one new file in it:

```
the archive's list, base: 75 programs: find 11, git 1, grep 3, jq 2, sh 1, sort 11, test 44, xargs 2
the archive's list, head: 16 programs: find 3, git 1, grep 3, jq 2, sh 1, sort 4, xargs 2
the mirror with its list, base: 82 programs: find 12, git 1, grep 3, jq 2, mkdir 1, mktemp 2, rm 2, rsync 1, sh 1, sort 11, test 44, xargs 2
the mirror with its list, head: 23 programs: find 4, git 1, grep 3, jq 2, mkdir 1, mktemp 2, rm 2, rsync 1, sh 1, sort 4, xargs 2
the tree, base: 24 programs: cp 1, git 7, jq 4, mktemp 1, realpath 8, rm 2, sort 1
the tree, head: 18 programs: cp 1, git 5, jq 2, mktemp 1, realpath 6, rm 2, sort 1
```

### Wall time

| Script or part | Base | Head |
| - | - | - |
| The export, in the evening | 9.660, 9.473 s | 0.142, 0.148 s |
| The export, just after midnight | 0.822, 0.785 s | 0.303, 0.151 s |
| `session-records-guard`, median | 0.555 s | 0.425 s |
| `command-guard`, median | 0.508 s | 0.419 s |
| `team guard fence`, median | 0.468 s | 0.406 s |
| `team-janitor disk --dry-run` | 3.766, 3.689, 3.704 s | 3.013, 3.008, 3.202 s |
| The archives' lists | 58.99, 60.18 s | 18.25, 20.31 s |
| One worktree's tree, median | 0.768 s | 0.615 s |

No figure is above its before.
In the first round one was: of two pairs of the disk step, the head's second run took 11.358 s where the base's took 8.873 s, while the head's own two runs were 4.6 s apart.
The three pairs here show no such rise.

Two costs are new.
A follow that moves the code checkout compiles the modules, 0.118 CPU s once a follow.
The first export after the merge reads every transcript once, 17 to 19 s by the clock, and a transcript that must be read costs 14% more to read than before by one run a side, 1.52 against 1.34 CPU s for the 80 synthetic ones.

### The second comparison

The scripts are in the team home at `tasks/T1016/scratch--09/measure/`.
`whole.py` makes two work directories, each with its commit's files from `git archive`, the same ledger copy, whose sha256 is `d65603100eccc91894458387e90fb71692db69af235f75ba126a458ab05e57e8`, and the same records and state files.
It then runs base and head in turn:

```
python3 whole.py <work> setup 2a77c6a0f 536511203
python3 places.py <work>
python3 whole.py <work> run <out> 11 records command command-py fence line-quota
python3 whole.py <work> run <out> 5 current inbox sweep tickets status level plan
python3 whole.py <work> run <out> 2 snapshot digest
```

For the rows measured on cd2c20e98, that commit stood in the first command in the place of 536511203.
`places.py` gives both sides the files that the current check's items name as files of the team home, where `setup` links their directories.
`gh` was real. The session list was a fixed one, and `teamd` was a stand-in that cannot be reached, on both sides.

**What macOS forgets.**
Bash turns the last program of a subshell into an `exec`, and on macOS an `exec` drops the CPU of the children already waited for: a child's 0.318 s was 0.002 s after one.
A plain reading was thus too low, by up to 8.8 s in a digest.
So each program runs under a small library, `exec-loss.c`, that writes down what each `exec` is about to drop, in runs of their own, and the figure is the plain run and that loss together.
"lost to execs" is that part.
On five cases with a known cost the sum came out right.
Linux keeps those seconds, so the VPS's figures need none of this.

**How busy the machine was.**
Its load was not read. "spin" is the time of one fixed loop beside each run, 65 ms when the machine is quiet.
A row whose runs overlapped, or whose spin rose, was taken again, and the quietest round stands here.

```
snapshot  base CPU  62.8103 s (62.7478 to 62.8728), 1.6703 of it lost to execs (1.6703 to 1.6703), wall  18.4753 s (17.4510 to 19.4996), 2 runs, exit [0], spin 69 to 81 ms
snapshot  head CPU  30.0392 s (29.6150 to 30.4634), 1.5242 of it lost to execs (1.5242 to 1.5242), wall  12.3663 s (11.3895 to 13.3430), 2 runs, exit [0], spin 69 to 81 ms
snapshot  the last two answers are not the same, 438360 and 438360 bytes
sweep     base CPU  13.1048 s (12.9630 to 13.1829), 8.0396 of it lost to execs (6.9677 to 8.5263), wall   6.5893 s (6.3479 to 6.6694), 5 runs, exit [1], spin 68 to 73 ms
sweep     head CPU   5.2799 s (5.2551 to 5.3169), 2.7167 of it lost to execs (2.7108 to 2.7388), wall   3.8854 s (3.7448 to 3.9185), 5 runs, exit [1], spin 68 to 73 ms
sweep     the last two answers are not the same, 4433 and 4433 bytes
inbox     base CPU   2.8981 s (2.8526 to 2.9777), 0.0961 of it lost to execs (0.0953 to 0.0962), wall   2.9013 s (2.8633 to 2.9936), 5 runs, exit [0], spin 65 to 73 ms
inbox     head CPU   1.9479 s (1.8847 to 2.0973), 0.0961 of it lost to execs (0.0901 to 0.1123), wall   1.9411 s (1.8811 to 2.3603), 5 runs, exit [0], spin 65 to 73 ms
inbox     the last two answers are the same, 1450 and 1450 bytes
tickets   base CPU   0.3031 s (0.2963 to 0.3738), 0.0091 of it lost to execs (0.0090 to 0.0100), wall   0.2981 s (0.2910 to 0.3744), 5 runs, exit [0], spin 65 to 72 ms
tickets   head CPU   0.2796 s (0.2746 to 0.3078), 0.0081 of it lost to execs (0.0079 to 0.0098), wall   0.2729 s (0.2678 to 0.3025), 5 runs, exit [0], spin 65 to 72 ms
tickets   the last two answers are the same, 8116 and 8116 bytes
plan      base CPU   2.4289 s (2.3692 to 2.5074), 0.0953 of it lost to execs (0.0843 to 0.0958), wall   2.4280 s (2.2829 to 2.6223), 5 runs, exit [0], spin 65 to 98 ms
plan      head CPU   2.2823 s (2.2174 to 2.3391), 0.0690 of it lost to execs (0.0671 to 0.0755), wall   2.2458 s (2.1477 to 2.4090), 5 runs, exit [0], spin 65 to 98 ms
plan      the last two answers are the same, 1725 and 1725 bytes
status    base CPU   0.9257 s (0.8436 to 0.9852), 0.0739 of it lost to execs (0.0688 to 0.0773), wall   0.8856 s (0.8107 to 0.9806), 5 runs, exit [0], spin 66 to 81 ms
status    head CPU   0.9165 s (0.8321 to 0.9870), 0.0698 of it lost to execs (0.0694 to 0.0726), wall   0.8789 s (0.7999 to 0.9692), 5 runs, exit [0], spin 66 to 81 ms
status    the last two answers are the same, 14304 and 14304 bytes
level     base CPU   1.0334 s (1.0141 to 1.1092), 0.0735 of it lost to execs (0.0656 to 0.0753), wall   1.0122 s (0.9902 to 1.0818), 5 runs, exit [0], spin 66 to 75 ms
level     head CPU   1.0037 s (0.9507 to 1.1723), 0.0633 of it lost to execs (0.0632 to 0.0716), wall   0.9805 s (0.9265 to 1.1703), 5 runs, exit [0], spin 66 to 75 ms
level     the last two answers are the same, 4203 and 4203 bytes
current   base CPU   4.3688 s (4.2876 to 4.4488), 0.0510 of it lost to execs (0.0508 to 0.0543), wall   4.4768 s (4.3516 to 4.5105), 5 runs, exit [0], spin 69 to 71 ms
current   head CPU   0.5677 s (0.5445 to 0.6162), 0.0312 of it lost to execs (0.0300 to 0.0374), wall   0.6067 s (0.5707 to 0.6597), 5 runs, exit [0], spin 69 to 71 ms
current   the last two answers are the same, 73 and 73 bytes
records   base CPU   0.1162 s (0.1139 to 0.1196), 0.0004 of it lost to execs (0.0003 to 0.0004), wall   0.1264 s (0.1235 to 0.1307), 11 runs, exit [0], spin 69 to 71 ms
records   head CPU   0.0904 s (0.0845 to 0.0949), 0.0000 of it lost to execs (0.0000 to 0.0000), wall   0.0980 s (0.0906 to 0.1030), 11 runs, exit [0], spin 69 to 71 ms
records   the last two answers are the same, 0 and 0 bytes
command   base CPU   0.0778 s (0.0758 to 0.0956), 0.0004 of it lost to execs (0.0004 to 0.0006), wall   0.0872 s (0.0859 to 0.1086), 11 runs, exit [0], spin 69 to 88 ms
command   head CPU   0.0502 s (0.0463 to 0.0693), 0.0000 of it lost to execs (0.0000 to 0.0000), wall   0.0568 s (0.0521 to 0.0783), 11 runs, exit [0], spin 69 to 88 ms
command   the last two answers are the same, 0 and 0 bytes
command-py base CPU   0.1316 s (0.1234 to 0.1550), 0.0004 of it lost to execs (0.0004 to 0.0005), wall   0.1448 s (0.1342 to 0.1714), 11 runs, exit [0], spin 69 to 78 ms
command-py head CPU   0.1031 s (0.0992 to 0.1225), 0.0000 of it lost to execs (0.0000 to 0.0000), wall   0.1115 s (0.1065 to 0.1357), 11 runs, exit [0], spin 69 to 78 ms
command-py the last two answers are the same, 0 and 0 bytes
fence     base CPU   0.1188 s (0.1148 to 0.1235), 0.0561 of it lost to execs (0.0548 to 0.0564), wall   0.1286 s (0.1201 to 0.1497), 11 runs, exit [0], spin 67 to 78 ms
fence     head CPU   0.0912 s (0.0874 to 0.0943), 0.0300 of it lost to execs (0.0296 to 0.0320), wall   0.1009 s (0.0976 to 0.1097), 11 runs, exit [0], spin 67 to 78 ms
fence     the last two answers are the same, 0 and 0 bytes
line-quota base CPU   0.0878 s (0.0795 to 0.1446), 0.0003 of it lost to execs (0.0003 to 0.0004), wall   0.0988 s (0.0896 to 0.2128), 11 runs, exit [0], spin 65 to 93 ms
line-quota head CPU   0.0668 s (0.0611 to 0.1017), 0.0000 of it lost to execs (0.0000 to 0.0000), wall   0.0765 s (0.0690 to 0.1686), 11 runs, exit [0], spin 65 to 93 ms
line-quota the last two answers are the same, 58 and 58 bytes
digest    base CPU  18.6163 s (18.2029 to 19.0297), 7.9647 of it lost to execs (7.9647 to 7.9647), wall   9.1190 s (8.3054 to 9.9325), 2 runs, exit [0], spin 70 to 85 ms
digest    head CPU  10.2280 s (10.2212 to 10.2347), 3.0561 of it lost to execs (3.0561 to 3.0561), wall   5.1027 s (5.0498 to 5.1555), 2 runs, exit [0], spin 70 to 85 ms
digest    the last two answers are not the same, 3690 and 3690 bytes
```

Where two answers differ, the difference is the scratch directory's name in a line about the unreachable `teamd`, and the machine's load of that minute.
A second round of the digest, on a busier machine, gave 20.61 and 12.02 CPU s, one of the snapshot 67.14 and 27.98, and one of the current check 7.38 and 0.93.
The ranges of the plan, the two statuses, the tickets and the status line meet or nearly meet, and their medians fell, so of those five it is shown only that they did not get slower.
The ranges of `command-py` nearly meet too, 0.1234 at the base's least and 0.1225 at the head's most, but do not overlap.

#### The laptop's unit prices

By `units-mac.py`, and the last three lines by `units-left.py`:

```
start of true                                   3.3485 ms (3.1453 to 3.5331)
start of bash                                   6.9436 ms (6.7414 to 7.0316)
start of jq                                     4.6054 ms (4.3359 to 4.6302)
start of python3 -I                            19.0651 ms (18.1480 to 19.5869)
start of awk                                    2.5721 ms (2.5435 to 2.8213)
start of grep                                   2.5451 ms (2.3624 to 2.6146)
start of find                                   2.2270 ms (2.0454 to 2.4769)
start of git                                    5.9202 ms (5.5649 to 6.1400)
start of gh                                    33.3628 ms (32.6129 to 35.2147)
start of team                                   3.3014 ms (3.2540 to 3.3484)
start of uname                                  3.7802 ms (3.4974 to 3.8747)
start of cat                                    3.7962 ms (3.4773 to 3.8527)
start of ps                                     3.2151 ms (3.0657 to 3.4026)
jq parses a MB of the ledger                   10.8420 ms (10.8292 to 11.0802)
grep -aF over a MB, two texts                  -0.0171 ms (-0.0183 to -0.0008)
awk reads a MB of lines                        19.1414 ms (19.0397 to 19.5041)
Python parses a MB of JSON                      6.5240 ms (6.4958 to 6.6297)
Python compiles a kB                            0.0873 ms (0.0865 to 0.0920)
a subshell of a small Bash 0.6048 ms
ledger 20.73 MB; command_text.py 100.1 kB; ledger.jq 251 kB
jq reads (-nR): 3.6442 ms a MB (whole 80.9, 76.9 to 92.1; start 5.3, 4.4 to 6.2)
find walks: 0.0007 ms an entry (whole 15.7, 15.0 to 18.7; start 2.3, 2.3 to 2.8)
Python loads compiled code (582 kB of source): 0.0123 ms a kB of source (whole 28.1, 27.2 to 43.0; start 20.9, 19.9 to 22.6)
```

The line for `grep` is a reading that failed: a MB cannot cost less than nothing.
The 1.001 ms that the bounds use was written down from another run, whose output was not kept, and the laptop is no longer at hand.
So the bounds on the laptop lean on it, and this is how far.
At no cost at all for reading the ledger the one ledger question would be 14.1 ms and not 34.9, and the ratios that rest on it alone 2.5 times as high.
Of the whole checkpoint's 345.4 ms, 67.4 rest on that price, 20.8 for the ledger and 46.6 for the archives' bytes: without them it would be 278 ms, and its ratios 110 and 59.
On the VPS the same read costs 0.419 ms a MB, by the output above.
Whichever price is right, no script's before or after changes, and no script comes near its bound.

#### The library's start and the ledger's questions

The library's start alone, 25 of each, three times (`start-wall.py`), beside a Bash that does nothing:

```
the library                    base CPU   44.7 ms (41.5 to 60.5), wall   49.7 ms (47.0 to 65.5)
the library                    head CPU   22.5 ms (21.0 to 27.8), wall   24.9 ms (23.4 to 31.5)
nothing                        base CPU    7.9 ms (6.8 to 10.3), wall    9.5 ms (8.2 to 13.2)
nothing                        head CPU    7.8 ms (6.9 to 11.1), wall    9.3 ms (8.2 to 17.7)

the library                    base CPU   45.8 ms (41.5 to 70.2), wall   51.8 ms (46.2 to 129.1)
the library                    head CPU   23.4 ms (20.9 to 43.3), wall   26.1 ms (23.3 to 47.0)
nothing                        base CPU    7.1 ms (6.5 to 12.9), wall    8.6 ms (7.8 to 15.8)
nothing                        head CPU    7.2 ms (6.6 to 10.5), wall    8.8 ms (8.0 to 16.2)

the library                    base CPU   45.8 ms (40.7 to 59.1), wall   51.8 ms (45.6 to 95.4)
the library                    head CPU   23.2 ms (21.4 to 40.4), wall   25.7 ms (23.9 to 66.6)
nothing                        base CPU    9.5 ms (6.9 to 13.9), wall   14.0 ms (8.3 to 30.6)
nothing                        head CPU    9.1 ms (7.6 to 15.1), wall   15.7 ms (10.1 to 71.8)
```

The questions that scripts a worker may not run ask of the ledger, each as that side's script asks it, CPU and wall in seconds (`questions.sh`, `finished.sh`):

```
== round 1 base
  tmp      CPU/wall 1.926/2.089  1.675/1.695  1.893/2.045   answer 628782293 12531
  disk     CPU/wall 1.863/1.906  1.916/1.991  1.722/1.738   answer 2531219337 216528
  threads  CPU/wall 2.037/2.615  1.914/2.215  1.894/2.531   answer 3223526025 22984
  held     CPU/wall 1.800/1.823  1.993/2.217  1.845/1.862   answer 456370302 6930
  scan     CPU/wall 0.792/0.899  0.692/0.695  0.700/0.704   answer 1289060000 63
== round 1 head
  tmp      CPU/wall 0.365/0.356  0.321/0.307  0.318/0.304   answer 628782293 12531
  disk     CPU/wall 0.363/0.349  0.380/0.371  0.406/0.382   answer 2531219337 216528
  threads  CPU/wall 0.189/0.176  0.184/0.172  0.184/0.172   answer 3223526025 22984
  held     CPU/wall 0.939/0.893  1.102/1.032  1.137/1.096   answer 2221705978 6930
  scan     CPU/wall 0.835/0.950  0.766/0.820  0.701/0.713   answer 1289060000 63
== round 2 base
  tmp      CPU/wall 1.667/1.724  1.648/1.668  1.604/1.622   answer 628782293 12531
  disk     CPU/wall 1.844/1.895  1.624/1.650  1.579/1.584   answer 2531219337 216528
  threads  CPU/wall 1.665/1.688  1.582/1.592  1.645/1.665   answer 3223526025 22984
  held     CPU/wall 1.742/1.758  1.892/1.939  1.780/1.798   answer 456370302 6930
  scan     CPU/wall 0.676/0.680  0.654/0.655  0.679/0.684   answer 1289060000 63
== round 2 head
  tmp      CPU/wall 0.328/0.318  0.319/0.310  0.346/0.333   answer 628782293 12531
  disk     CPU/wall 0.390/0.377  0.412/0.391  0.367/0.355   answer 2531219337 216528
  threads  CPU/wall 0.219/0.196  0.192/0.179  0.194/0.181   answer 3223526025 22984
  held     CPU/wall 0.982/0.942  1.068/1.030  1.022/1.057   answer 2221705978 6930
  scan     CPU/wall 0.697/0.704  0.661/0.663  0.696/0.702   answer 1289060000 63
```

`tmp` and `disk` are the janitor's, `threads` the thread archive's, `held` the capacity reading's, and `scan` the heartbeat's check of every line.
The two answers of `held` differ in the scratch directory's name alone.
The heartbeat's own question which sessions' work is handed on, whose text neither PR changed, took 1.40 to 1.69 s at the base and 1.39 to 1.70 s at the head, nine runs each, CPU and wall:

```
== base
  1.400/1.327  1.473/1.471  1.456/1.431  answer 4294967295 0
  1.665/2.121  1.610/1.725  1.612/1.644  answer 4294967295 0
  1.517/1.452  1.604/1.640  1.693/2.252  answer 4294967295 0
== head
  1.445/1.379  1.394/1.417  1.411/1.381  answer 4294967295 0
  1.390/1.343  1.662/1.731  1.700/2.495  answer 4294967295 0
  1.396/1.315  1.545/1.707  1.643/1.643  answer 4294967295 0
```

Its medians are 1.60 and 1.45 s, 0.16 s apart, but the two ranges are nearly the same, so no gain is shown.

79 lock files, one of them held, as many as the VPS had (`lock-look.sh`), five runs a side in each of two rounds:

```
base  CPU 5.659 to 7.494 s, wall 6.449 to 8.238 s, answer ["T7"]
head  CPU 0.108 to 0.123 s, wall 0.107 to 0.124 s, answer ["T7"]
```

Those two lines were written down from the runs, whose own output was not kept.
So the same script was run again, on the VPS, on the fourth comparison's two sides, 2a77c6a0f and 9dc43798a, stopped after 200 s a side, which gave the base one run each time and the head all five:

```
round 1 base:  CPU 5.292 wall 126.606
round 1 head:  CPU 0.086 wall 2.082  CPU 0.083 wall 1.584  CPU 0.074 wall 1.798  CPU 0.079 wall 1.912  CPU 0.076 wall 1.793  answer ["T7"]
round 2 base:  CPU 4.694 wall 120.393
round 2 head:  CPU 0.066 wall 1.713  CPU 0.018 wall 1.804  CPU 0.067 wall 1.414  CPU 0.067 wall 1.879  CPU 0.018 wall 1.309  answer ["T7"]
```

The base was stopped before it printed its answer there, so that the two sides answer the same is known from the laptop's runs alone.
The sweep and the snapshot above ran with no lock file, so this gain is in neither row.

### The checkpoint, whole and by its parts

The coordinator's whole runs, on the VPS, two before the first PR merged and two after it, all on 2026-12-24.
The first pair is the one above; the second is at 77de43a06:

```
00:01Z base  real 51.847 user 12.622 sys 18.027
00:02Z base  real 49.301 user 11.942 sys 17.075
14:33Z head  real 78.213 user 30.353 sys 13.059
  cpu: ledger 1.303 s, archives 7.292 s (T1028 1.745 s), mirrors 1.395 s (T1016 0.048 s), snapshots 6.541 s (T215 2.081 s), pushes 0.330 s (T1037 0.049 s), usage 23.666 s, records 2.576 s, rest 0.294 s
14:34Z head  real 31.679 user 7.502 sys 10.130
  cpu: ledger 0.164 s, archives 7.220 s (T1028 1.787 s), mirrors 1.418 s (T1016 0.047 s), snapshots 6.430 s (T215 2.028 s), pushes 0.188 s, usage 0.423 s, records 1.487 s, rest 0.288 s
```

That is 30.6 and 29.0 CPU s before, and 43.4 and 17.6 after.
The first run after it read every transcript once, 23.7 s, which no later run does.
At 03ec30fd0, with T995 and T1017 in, a run took 20.85 CPU s, with more worktrees open.

The second PR's code has not run a whole checkpoint, which commits and pushes.
So its row is **a sum of parts**: the list of the open worktrees, and of each worktree its record, its branch and lock, its registry read, its archive's list, its mirror, its tree, its head, and the look whether it is up to date.
`splits.sh` runs them through each side's own library over the same 36 worktrees, with nothing pushed:

```
== base
lost to execs, and counted here: 1997 ms of 45559
36 worktrees on disk, 36 with a task directory, 3 with uncommitted changes
list                       1346 ms   costliest none 1346 ms
find-record                1192 ms   costliest T215 agent-company 330 ms
skip                       1122 ms   costliest T647 conventioner 53 ms
registry                    788 ms   costliest T301 agent-team 39 ms
list-archive              14970 ms   costliest T1063 agent-team 2192 ms
mirror-and-second-list    16836 ms   costliest T1063 agent-team 2237 ms
tree                       6758 ms   costliest T242 intone 311 ms
head-and-borrow            2273 ms   costliest T215 agent-company 168 ms
up-to-date                  274 ms   costliest T1043 agent-team 88 ms
== head
lost to execs, and counted here: 45 ms of 24732
36 worktrees on disk, 36 with a task directory, 2 with uncommitted changes
list                       1155 ms   costliest none 1155 ms
find-record                 290 ms   costliest T215 agent-company 263 ms
skip                        639 ms   costliest T301 agent-team 28 ms
registry                    101 ms   costliest T592 conventioner 29 ms
list-archive               8269 ms   costliest T1081 conventioner 1586 ms
mirror-and-second-list     9180 ms   costliest T1081 conventioner 1311 ms
tree                       4294 ms   costliest T242 intone 193 ms
head-and-borrow             691 ms   costliest T242 intone 31 ms
up-to-date                  113 ms   costliest T1080 agent-team--01 50 ms
```

`mirror-and-second-list` holds the archive's list a second time, on both sides, since the part cannot be run without it.
A checkpoint makes that list once a worktree, so one `list-archive` is taken off each side: the mirror alone is 16.84 - 14.97 = 1.87 s at the base and 9.18 - 8.27 = 0.91 s at the head.
The sum of a run's parts is then 45.56 - 14.97 = **30.6 s** at the base and 24.73 - 8.27 = **16.5 s** at the head.
The ledger's commit, the pushes, the export and the records' commit are not in the sum.
The worktrees were live between the two runs: 3 of the 36 had uncommitted changes at the base's and 2 at the head's.
Two rounds before it, whole by the clock, took 38.6 and 32.2 s at the base and 23.2 and 20.7 s at the head, the second list in each.

The two runs of `team-checkpoint --force --cpu` on the VPS on 2026-12-26, whose code was not the second PR's:

```
11:29Z  real 74.334 user 26.672 sys 24.510
  cpu: ledger 1.385 s, archives 36.067 s (T1074 28.048 s), mirrors 1.922 s (T1063 0.057 s), snapshots 7.829 s (T215 0.243 s), pushes 0.357 s (T1091 0.068 s), usage 0.540 s, records 2.185 s, rest 0.882 s
11:34Z  real 67.120 user 24.918 sys 24.538
  cpu: ledger 0.264 s, archives 36.114 s (T1074 28.040 s), mirrors 1.966 s (T1063 0.059 s), snapshots 7.830 s (T215 0.235 s), pushes 0.315 s (T1088 0.059 s), usage 0.286 s, records 1.784 s, rest 0.882 s
```

28 of the 36 s of `archives` are one task's directory, T1074's, so they are no usual cost of the script; the others took 8.0 and 8.1 s together.

### One archive of 104000 entries

T1074's task directory held two unpacked checkouts with their build output, 104152 entries and 23 GB.
Its list alone, by `one-list.sh`, one run a side:

```
base, 2a77c6a0f                      20.341 user 10.130 sys
head of the fourth, 9dc43798a        15.793 user 10.108 sys
with 3fb61b85f                        4.936 user  7.834 sys
9dc43798a, begun with the next        15.930 user 10.219 sys
with 3fb61b85f and one line more      5.007 user  7.976 sys
```

The last two were begun in the same second and gave the same list.
Their second side also emptied the array of files after the count, which gained nothing and was taken out again.

By `list-parts.sh`, at 9dc43798a, the walks of the directory were 1.5 s of it and all other programs together under 1 s; the rest was Bash's own.
For each folder of over 200 files it went through every folder counted, to find those right under it.
3fb61b85f notes them while the files are counted.
A test holds it by Bash's own steps: 20 more crowded folders beside 300 others cost 11256 before and 608 after.
The directory was in use: the first two runs gave one list, of 14 paths, and the three after them another of 14, which `list-parts.sh` had also had from 9dc43798a before them.
Over the task directories of the 51 other worktrees open there, the two versions gave the same list each time (`lists-same.sh`).

### The export in real heartbeats

The export prints how many transcripts it read, and the VPS's journal keeps that line of every heartbeat.
The first PR was merged there at 14:32Z on 2026-12-24.
Its lines, by `journalctl --user -g 'read [0-9]+ of [0-9]+ transcripts' -o cat`, each count being of a whole transcript read:

```
2026-12-23, the day before, 00:00Z to 24:00Z      185 exports, read 11 to 846, median 337, 95th in 100 435, mean 279.4 of 707.4
2026-12-24 14:35Z to 2026-12-25 14:35Z, the day after  270 exports, read 0 to 596, median 5, 95th in 100 13, mean 7.9 of 1477.1
2026-12-26 05:55Z to 11:26Z, back on the VPS       64 exports, read 1 to 14, median 5.5, 95th in 100 11, mean 5.8 of 1932.5
```

The day before holds the head's own run that read all 846.
The 596 of the day after are its one export just past midnight, which read each transcript that had held something of the day that ended, wrote that day's files, and left 1 for later; the next one read 3.
On the laptop the log had 11 exports from 02:10Z to 03:08Z on 2026-12-26: they read 1 to 9 each, 4.1 of 204 at the mean.

The `usage` group of a checkpoint's `--cpu` line is one export each.
The coordinator ran two for this, `team-checkpoint --force --cpu` on the VPS on 2026-12-26, begun at 11:29:15Z and 11:34:15Z.
The first began 4 minutes after a heartbeat had, the second 5 minutes after the first, and the two heartbeats between made no checkpoint, so each had some minutes of new lines to read:

```
11:29Z  usage 0.540 s
11:34Z  usage 0.286 s
```

Earlier ones took 0.42 s at 77de43a06, once the first whole read was done, and 0.15 and 0.16 s at 03ec30fd0, begun 2 to 5 minutes after a heartbeat.

### The third comparison

Made on the VPS by `whole-linux.py`, beside `whole.py`, which it follows but for two things: Linux keeps the CPU of what an `exec` replaces, so nothing is added to a plain run, and its stand-in for `teamd` is a Linux one.
Both sides had one copy of the ledger, 70403 lines and 22.13 MB, whose sha256 is `1a44aecf0b42def05d263c78e21d56e937c0f36e4aec8d91e3a9476929d9c28e`.
`quota` is `team-quota status` alone:

```
python3 whole-linux.py <work> setup ebb682831 db36abf1c
python3 whole-linux.py <work> run <out> 5 quota level plan
python3 whole-linux.py <work> run <out> 3 sweep
python3 whole-linux.py <work> run <out> 2 digest snapshot
```

```
quota     base CPU   0.4677 s (0.4583 to 0.4777), wall   5.9912 s (5.3813 to 6.9807), 5 runs, exit [0], spin 88 to 91 ms
quota     head CPU   0.1381 s (0.1377 to 0.1488), wall   2.3390 s (1.6217 to 3.4272), 5 runs, exit [0], spin 88 to 91 ms
quota     the last two answers are the same, 1158 and 1158 bytes
level     base CPU   1.4691 s (1.4557 to 1.5969), wall  23.9102 s (15.4135 to 27.3056), 5 runs, exit [0], spin 90 to 93 ms
level     head CPU   1.1110 s (1.0945 to 1.2240), wall  14.8901 s (13.4874 to 15.4822), 5 runs, exit [0], spin 90 to 93 ms
level     the last two answers are not the same, 9873 and 10160 bytes
plan      base CPU   2.5991 s (2.5296 to 2.6455), wall  25.0808 s (21.8064 to 39.6016), 5 runs, exit [0], spin 89 to 114 ms
plan      head CPU   2.2851 s (2.2627 to 2.3326), wall  25.2833 s (20.6832 to 30.9198), 5 runs, exit [0], spin 89 to 114 ms
plan      the last two answers are not the same, 783 and 783 bytes
sweep     base CPU  15.4777 s (15.3766 to 16.1852), wall 107.3160 s (83.4164 to 245.8955), 3 runs, exit [1], spin 90 to 103 ms
sweep     head CPU   5.7426 s (5.7295 to 5.7507), wall  50.7914 s (31.8815 to 75.4036), 3 runs, exit [1], spin 90 to 103 ms
sweep     the last two answers are not the same, 16753 and 16753 bytes
digest    base CPU  20.0959 s (20.0843 to 20.1074), wall  87.1891 s (76.8019 to 97.5763), 2 runs, exit [0], spin 99 to 100 ms
digest    head CPU  10.0239 s (9.9121 to 10.1356), wall  41.8521 s (41.5921 to 42.1121), 2 runs, exit [0], spin 99 to 100 ms
digest    the last two answers are not the same, 6718 and 6718 bytes
snapshot  base CPU  92.2678 s (91.8846 to 92.6510), wall 195.9026 s (186.0112 to 205.7940), 2 runs, exit [0], spin 109 to 111 ms
snapshot  head CPU  44.2779 s (43.2579 to 45.2979), wall  87.9966 s (75.2974 to 100.6959), 2 runs, exit [0], spin 109 to 111 ms
snapshot  the last two answers are not the same, 607690 and 607889 bytes
```

The machine was at work on other things throughout, so its wall times are long and wide, and only their two sides stand beside each other.
Quiet, its loop takes about 90 ms by the lowest spin of these runs.
In none of the six do the CPU ranges of the two sides meet.
Where two answers differ, the difference is the machine's load of that minute, the time of the run, one PR's title, which was changed on GitHub between the snapshot's two last runs, and what the team did between the two copies of its state, made one after the other: the head's has one session more admitted, which the level status and the plan reserve memory for, and one item more in the queue, which the snapshot lists.

Between these two sides the status went from 0.468 to 0.138 CPU s, by all that the second PR changed, the library's start among it.
The one change alone is shown by ticket 16's own ten pairs, on the VPS too, against 9d298f5bc, the commit before it: 0.265 and 0.097 s.

Every call of `gh` in one snapshot of each side, written down by a stand-in that then calls the real one (`gh-answers.sh`), and what a start of it costs there, by `gh --version`, timed earlier the same day:

```
base: 208 calls, 169 different
head: 170 calls, 170 different
gh --version   median 60.72 ms (51.06 to 77.68), 41 runs
```

The base's run came after the head's, and asked of one PR fewer how far it is behind; its other different calls are of the same kinds and numbers as the head's.
The bound takes the head's 170.

In the same minute a start of `jq` took 2.56 ms and one of `bash` 1.72, against the 2.26 and 1.47 of the unit prices, so the least of the 41 is the price used, 51.06 ms.

### The fourth comparison

The coordinator's one run of `live-dry-runs.sh`, on the VPS, two rounds, the order of the two sides turned round in the second:

```
2026-12-26T17:24:39Z, before 2a77c6a0f, after 9dc43798a
== round 1, 2a77c6a0f: team-janitor tmp --dry-run
  user 3.593 sys 0.508 wall 4.281
  looked at 9 stale names, 0 held by a process; cpu: ledger 1.818 s, processes 0.161 s, names 0.074 s, rest 2.038 s
== round 1, 9dc43798a: team-janitor tmp --dry-run
  user 2.126 sys 0.479 wall 2.750
  looked at 9 stale names, 0 held by a process; cpu: ledger 0.357 s, processes 0.151 s, names 0.074 s, rest 2.014 s
== round 1, 2a77c6a0f: team-janitor disk --dry-run
  user 2.338 sys 1.719 wall 4.291
  looked at 121 job directories, asked 12 when they last changed, 12 of them for a done or failed session; cpu: ledger 2.063 s, sessions 0.109 s, jobs 0.128 s, stores 1.681 s, rest 0.066 s
== round 1, 9dc43798a: team-janitor disk --dry-run
  user 0.887 sys 1.531 wall 2.397
  looked at 121 job directories, asked 12 when they last changed, 12 of them for a done or failed session; cpu: ledger 0.484 s, sessions 0.113 s, jobs 0.117 s, stores 1.644 s, rest 0.051 s
== round 1, 2a77c6a0f: team-thread archive --dry-run
  user 1.910 sys 0.340 wall 5.986
  would archive 0 threads, keeps 20
== round 1, 9dc43798a: team-thread archive --dry-run
  user 0.287 sys 0.237 wall 1.272
  would archive 0 threads, keeps 20
== round 1, 2a77c6a0f: team inbox --json
  user 0.023 sys 0.028 wall 2.504
  11033 bytes
== round 1, 9dc43798a: team inbox --json
  user 0.017 sys 0.021 wall 0.043
  11033 bytes
== round 2, 9dc43798a: team-janitor tmp --dry-run
  user 2.124 sys 0.447 wall 2.908
  looked at 9 stale names, 0 held by a process; cpu: ledger 0.354 s, processes 0.140 s, names 0.076 s, rest 1.992 s
== round 2, 2a77c6a0f: team-janitor tmp --dry-run
  user 3.630 sys 0.485 wall 4.543
  looked at 9 stale names, 0 held by a process; cpu: ledger 1.842 s, processes 0.146 s, names 0.071 s, rest 2.047 s
== round 2, 9dc43798a: team-janitor disk --dry-run
  user 0.886 sys 1.622 wall 2.651
  looked at 121 job directories, asked 12 when they last changed, 12 of them for a done or failed session; cpu: ledger 0.483 s, sessions 0.125 s, jobs 0.127 s, stores 1.707 s, rest 0.057 s
== round 2, 2a77c6a0f: team-janitor disk --dry-run
  user 2.465 sys 1.740 wall 4.555
  looked at 121 job directories, asked 12 when they last changed, 12 of them for a done or failed session; cpu: ledger 2.135 s, sessions 0.115 s, jobs 0.125 s, stores 1.752 s, rest 0.067 s
== round 2, 9dc43798a: team-thread archive --dry-run
  user 0.289 sys 0.226 wall 1.096
  would archive 0 threads, keeps 20
== round 2, 2a77c6a0f: team-thread archive --dry-run
  user 1.997 sys 0.328 wall 3.409
  would archive 0 threads, keeps 20
== round 2, 9dc43798a: team inbox --json
  user 0.014 sys 0.020 wall 0.036
  11033 bytes
== round 2, 2a77c6a0f: team inbox --json
  user 0.020 sys 0.030 wall 0.076
  11033 bytes
```

By round, `tmp` took 1.496 and 1.544 CPU s less at the head, `disk` 1.639 and 1.697, and the archive 1.726 and 1.810.
`team inbox --json` is what the archive asks for the items that wait on Daniel, and is not row 3's script.

The archive prints no split of its seconds.
So its ledger question was asked alone, by `questions.sh`, on the VPS over the same two sides, two rounds of three:

```
== round 1 base
  threads  CPU/wall 2.112/17.295  2.165/12.694  2.017/8.988   answer 3993427399 23407
== round 1 head
  threads  CPU/wall 0.208/0.385  0.195/0.318  0.210/0.573   answer 3993427399 23407
== round 2 base
  threads  CPU/wall 2.054/8.099  1.952/6.705  2.011/7.623   answer 3993427399 23407
== round 2 head
  threads  CPU/wall 0.219/0.724  0.199/0.806  0.187/0.799   answer 3993427399 23407
```

Four of its other parts were run at the head by `archive-parts.sh`, CPU s, seven runs each, sorted.
Each line but the last holds the library's load, and the third asks of 20 made threads whether each must be kept, against a made inbox:

```
the library and threads.sh loaded           0.013 0.014 0.014 0.014 0.015 0.015 0.017
and the topics' jq                          0.020 0.020 0.020 0.020 0.022 0.023 0.023
the library, and the 20 threads' holds      0.194 0.196 0.199 0.201 0.201 0.202 0.203
one start of curl                           0.006 0.006 0.006 0.006 0.006 0.007 0.008
```

### Where the seconds go

By `splits-left.sh`, each step with those before it, CPU s at the head:

```
the capacity plan's ledger program
  the line filter alone                                0.637  4526369 bytes
  and the definitions, no line read                    0.715  2 bytes
  and the lines parsed and brought to today's names    0.846  5 bytes
  and the tasks the plan reads                         1.313  6809 bytes
  the stored readings, no line read                    0.730  4 bytes
the inbox rules' ledger program
  the registry read, alone                             0.147  68 bytes
  the read, the events and the folds                   1.066  5 bytes
  and whether the default word is needed               1.067  5 bytes
  and the items                                        1.128  1159 bytes
  and each listed task and its events                  1.164  182062 bytes
  those events cut and written again by jq, alone      0.004  0 bytes
```

The reads by their modes, by `reads.sh`, at the head:

```
mode open: 13104 lines of 66729, 4526369 bytes of 20734765
  the line filter                    0.631  4526369 bytes
  and jq over no line                0.680  3 bytes
  and the lines parsed               0.736  6 bytes
  and today's names                  0.846  5 bytes
  and grouped by task                0.873  5 bytes
  and folded                         1.032  5 bytes
mode sweep: 20496 lines of 66729, 7501977 bytes of 20734765
  the line filter                    0.687  7501977 bytes
  and jq over no line                0.716  4 bytes
  and the lines parsed               0.814  6 bytes
  and today's names                  1.014  6 bytes
  and grouped by task                1.041  5 bytes
  and folded                         1.234  6 bytes
mode launches: 8470 lines of 66729, 3338672 bytes of 20734765
  the line filter                    0.051  3338672 bytes
  and jq over no line                0.080  4 bytes
  and the lines parsed               0.128  5 bytes
  and today's names                  0.255  5 bytes
  and grouped by task                0.270  5 bytes
mode ends: 2113 lines of 66729, 842118 bytes of 20734765
  the line filter                    0.052  842118 bytes
  and jq over no line                0.081  3 bytes
  and the lines parsed               0.092  5 bytes
  and today's names                  0.212  5 bytes
  and grouped by task                0.216  5 bytes
mode threads: 2685 lines of 66729, 545911 bytes of 20734765
  the line filter                    0.059  545911 bytes
  and jq over no line                0.085  3 bytes
  and the lines parsed               0.093  5 bytes
  and today's names                  0.161  5 bytes
  and grouped by task                0.167  5 bytes
  the reading's held worktrees       0.905  5562 bytes
```

Python in the guards, by `guard-python.sh`, and the status line by `line-left.py`, ms:

```
  19.8 ms  python3 -I, nothing asked
  43.5 ms  with session_records imported, compiled
  47.1 ms  and session_records.py compiled anew
  40.9 ms  with command_rules imported, compiled
  49.1 ms  and command_rules.py compiled anew
  33.1 ms  with fence_rules imported, compiled
  34.5 ms  and fence_rules.py compiled anew
  Bash alone                                      7.9 (env's start in it)
  the library loaded                             36.4
  and its input read                             28.5
  and Daniel's zone                              44.7
  and its one jq                                 49.9
  the whole                                      65.0
```

Each line of the status line is the median of runs of its own, so a later step can come out below an earlier one, as the input read does below the library.

`guard-count.py` gave `command-guard` the 101 Bash commands of one builder's session: it handed 51 to Python.

## Gap

A ratio is a measured run over its bound.
The model takes parsing and matching as nothing, so a ratio is no promise that the rest can go.

### All 17

CPU and wall are seconds a run, medians, on the laptop, from "The second comparison", but where a row says VPS.
Rows 1, 2, 5, 11 and 16 are from "The third comparison"; what the laptop gave for them, before the quota status was changed, is in "The second comparison" alone.
Rows 15 and 17 are whole dry runs from "The fourth comparison", the median of its two rounds; the laptop's figures of their ledger questions alone are in "The second comparison".
A row marked **sum** was not run whole: it is the sum of the parts it names, on both sides, and no whole run.
"Between the two" is what T995 and T1017 changed, by runs on the VPS: first `dev` on 2026-12-23, or for a script of the first comparison that one's head, then 831e1132c or 03ec30fd0, `dev` with both merged.
They ran on other days, other ledgers and other open tasks, which is why some rows rose, so that column says how large a run was and compares nothing.

| # | Script | Runs a day | Between the two, CPU, VPS | CPU before | CPU after | Wall before | Wall after | Bound | Ratio before, after |
| - | - | - | - | - | - | - | - | - | - |
| 1 | `team-snapshot --json`, VPS | 26 | 124.5, 56.4 | 92.27 | 44.28 | 195.9 | 88.0 | 8.694 | 10.6, 5.1 |
| 2 | `team-sweep --json`, VPS | 288 to 570 | 10.6, 13.9 | 15.48 | 5.74 | 107.3 | 50.8 | 0.01409 | 1098, 408 |
| 3 | `lib/inbox-rules` | 430 to 920 | 3.3, 2.57 | 2.90 | 1.95 | 2.90 | 1.94 | 0.0349 | 83, 56 |
| 4 | `team-tickets T<n> --json` | 40 a snapshot | 0.67, 0.22 | 0.303 | 0.280 | 0.298 | 0.273 | 0.0349 | 8.7, 8.0 |
| 5 | `team-capacity plan --json`, VPS | 576 to 860 | 1.6, 1.45 | 2.60 | 2.29 | 25.1 | 25.3 | 0.01409 | 184, 162 |
| 6 | `team-current check` | 288 to 570 | 2.1, 4.08 | 4.37 | 0.568 | 4.48 | 0.607 | 0.0349 | 125, 16 |
| 7 | `team-timers run`, own steps, **sum**: the capacity reading's ledger question, the ledger check and the finished sessions' question | 288 | not taken | 4.11 | 3.19 | 4.17 | 3.16 | 0.0349 | 118, 91 |
| 8 | `session-records-guard` | 12600 | 0.100, 0.109 | 0.116 | 0.090 | 0.126 | 0.098 | 0.0344 | 3.4, 2.6 |
| 9 | `team-quota line` | 8400 | 0.055, 0.048 | 0.088 | 0.067 | 0.099 | 0.077 | 0.0149 | 5.9, 4.5 |
| 10 | `team-tokens export`, VPS, the first comparison | 288 | nothing | 9.52, 9.41 | 0.141, 0.147 | in "Wall time" | in "Wall time" | 0.0128 | 744, 11 |
| 11 | `team-digest draft`, VPS | its slots | 14.6, 17.7 | 20.10 | 10.02 | 87.2 | 41.9 | 0.01409 | 1426, 711 |
| 12 | `team-checkpoint --force`, **sum** of the parts in "The checkpoint, whole and by its parts" | 288 | 17.6, 20.9 | 30.6 | 16.5 | 38.6, 32.2, with a second list | 23.2, 20.7, with a second list | 0.345 | 89, 48 |
| 12 | The same, whole, VPS, before and after the first PR | 288 | | 30.6, 29.0 | 43.4, 17.6 | 51.8, 49.3 | 78.2, 31.7 | | |
| 13 | `command-guard`, a command its text check passes | 6200 | 0.114, 0.045, of two commands | 0.078 | 0.050 | 0.087 | 0.057 | 0.0116 | 6.7, 4.3 |
| 13 | `command-guard`, one it hands to Python | 6400 | | 0.132 | 0.103 | 0.145 | 0.112 | 0.0347 | 3.8, 3.0 |
| 14 | `team guard fence` | 12600 | 0.079, 0.084 | 0.119 | 0.091 | 0.129 | 0.101 | 0.0273 | 4.4, 3.3 |
| 15 | `team-janitor tmp --dry-run`, VPS | 288 | 2.25, 3.18 | 4.11 | 2.59 | 4.41 | 2.83 | 0.01394 | 295, 186 |
| 15 | `team-janitor disk --dry-run`, VPS | 288 | 3.14, 3.95 | 4.13 | 2.46 | 4.42 | 2.52 | 0.01519 | 272, 162 |
| 16 | `team-level tick`, VPS, **sum** of a level status and a capacity plan | 288 | 2.7, 2.27 | 4.07 | 3.40 | 49.0 | 40.2 | 0.01409 | 289, 241 |
| 17 | `team-thread archive --dry-run`, VPS | 288 | 3.5, 2.3 | 2.29 | 0.52 | 4.70 | 1.18 | 0.01394 | 164, 37 |

Rows 4 and 9 have a lower median after, but the ranges of their two sides meet, so their falls are not shown to be gains.

Two rows' walls are above their before.
The whole checkpoint's first run after the first PR took 78.2 s for 51.8, and 43.4 CPU s for 30.6: it read every transcript once, 23.7 CPU s, which no later run does, and the next took 31.7 s.
The other is the capacity plan's, 25.3 for 25.1 s, on the busy VPS: the runs of its one code spread by more, 21.8 to 39.6 s at the base and 20.7 to 30.9 at the head, and its CPU fell.
One part's is too, the heartbeat's ledger check inside row 7, 0.690 and 0.709 s: neither PR changed it, and its runs of one code spread by more, 0.654 to 0.835 s of CPU.

Of row 7's fall of 0.92 s, 0.78 is the capacity reading's question; 0.16 is the finished sessions', whose text neither PR changed and whose two ranges are nearly the same, so that part is not shown to be a gain.

**What changed nothing of its own.**
Rows 4, 5, 7, 9, 11, 16 and 17 were changed by the library's start and the ledger's readers alone, or by a script they run.
Row 3 was too, but for one change of its own: its ledger program folds each open task once.
The second PR did not touch row 10's script at all, so its two figures are the first comparison's.
Row 7 runs the export: of a heartbeat's gain, 9.4 CPU s on the VPS in the evening are the first PR's export and in none of the row's figures.

**The spec's targets** were set for the VPS.

- **Met there**: the export, 0.14 for 1.5, and 0.29 and 0.54 in the two checkpoints between heartbeats; the three guards, 0.100 for 0.11, 0.114 for 0.12 and 0.079 for 0.09; and the janitor's two steps, for which it was 1.4 s less each: `tmp` has 1.50 and 1.54 less in the two rounds, `disk` 1.64 and 1.70.
- **Missed there**: the sweep, 5.74 for 5.0; the snapshot, 44.3 for 25; and the digest, 10.02 for an estimated 6. The sweep had 4.86 for a base of 11.98 when it was measured earlier the same day, at 9dc43798a and 2a77c6a0f, as this file has it at 729264f8b. Both sides had risen by the run given here, and how much of that is the larger ledger, the busier machine or `dev`'s changes was not split. The snapshot's starts of `gh` alone are 8.7 s of it, for the 170 answers that 29 open PRs needed that day. The digest's estimate came before the ledger and the open tasks grew, and its own report was never in it.
- **Met on the laptop**, where every start that it makes costs more, and not measured on the VPS: the current check, 0.568 for 1.35.
- **None of its own**: the thread archive, 0.52 s beside an estimate of 0.6.
- **The checkpoint**, 14 s after the second PR: **not shown**. The sum of parts on the laptop fell by 46 %, from 30.6 to 16.5 s, and no whole run of the second PR's code was made.

### What each gap is made of

The seconds a day are the laptop's at the runs above, unless they say VPS; those are the spec's, of 2026-12-25, or for the first figure of rows 1, 2, 5, 11 and 16 the third comparison's, and in rows 15 and 17 the fourth's.
The parts under those five rows are the second comparison's, on the laptop, where the quota status still read its files four times.
"Daniel's word" is their yes of 2026-12-25 to `plan-3`, whose list `what-stays.md` in the team home's `tasks/T1016/` names each such part, but where another day or the lack of a word is given.

- **1, the snapshot.** 1150 a day, VPS. 767 `jq`, 264 `awk`, 151 `find` and 81 `gh` in the run traced, 2422 shells of Bash and 37 starts of the library. That run is another than the one whose 84 answers the bound counts.
  - The GitHub reads: 84, all different, where the base asked one base branch's rules again; on the VPS 170, all different, for the base's 208. Six a PR for most; one query a PR would make 77 into 15, which is 2.1 s of `gh`'s starts, 54 a day, and more by its own work: 220 on the VPS. Daniel's word.
  - The small ledger programs, some for each open task: under 130, VPS. Daniel's word: GitHub's answers come between them.
  - The definitions picked again at each of those programs: 100, VPS. Daniel's word.
  - The short `jq` runs that load no library: 549 of 112 shapes, 4.2 s, 108. The dearest shape has 0.41 s, 11 a day, and 2.5 s of all are starts, so no one repeat is at the line.
  - Bash's own work: its shells are 1.5 s, 38 a day, spread over every function of the library.
- **2, the sweep.** 1650 to 3270 a day, VPS. The scripts it runs are 2.2 s of the 5.3: the capacity plan 0.86, less than row 5's since the sweep hands it the session list and the open tasks already folded, the current check 0.57, the quota status 0.45, what is due 0.14, the timers' health 0.10, the two lists 0.05.
  - Its own ledger program: every line filtered, 0.69 s, the definitions 0.03, the kept lines parsed 0.10, today's names 0.20, the grouping 0.03 and one fold of each open task 0.19. All but the last two are old lines read again in each run, 1.01 s, 290 to 580. Daniel's word: T1030's store takes it. They were told 190 to 370, or up to 570 with the grouping and the folds, so this figure is above that.
  - The second fold, for a task with a `denied` or a `walk-message`: 60 to 115, VPS. Daniel's word.
  - Its questions, VPS: which sessions' work is handed on, 66 to 131, and a task's findings, 60 to 170 with the second fold in it, both Daniel's word; the others 145 to 285 together, each once a run and each alone under 60.
  - Bash: 525 shells for 1253, 0.32 s, 90 to 180, 208 of them the current check's, and 253 programs for 773.
- **3, the inbox rules.** 840 to 1790 a day. One ledger program of 1.16 s: the registry 0.15, which is the spec's unexplained 0.17 s between two timings; the lines read, named and folded 0.92; whether the default word is needed 0.001; the items 0.06; each task's events written 0.04.
  - The old lines read again are 0.85 s by the reader's own timing, 360 to 780. Daniel's word, which was given on 190 to 400, or up to 610 with the grouping and the folds, so this figure is above what they were told.
  - The definitions picked again, 60 to 130, VPS; the items, 25 to 60. Daniel's word.
  - The short programs, 28 `jq` and 14 `awk`, and three of the four starts of `team-tickets`: 70 to 150, VPS. Daniel's word.
  - Bash: 143 shells, 0.09 s, 37 to 80.
- **4, the tickets of a task.** 0.28 s, 40 times a snapshot, and its part of row 1. Five `awk` and four `jq`, one question each, the ledger's among them, and the library's start.
- **5 and 16, the capacity plan and the level tick.** 1320 to 1970 and 980 a day, VPS, the tick's plan in both.
  - The plan's one ledger program is 1.31 s: the filter 0.64, 370 to 550, on macOS's `awk`, which takes 19 ms a MB to read the lines alone and 31 with the filter's matching; the definitions 0.08; the lines parsed and named 0.13; the tasks' questions 0.47, 270 to 400. The filter and the lines are old lines read again, Daniel's word. A trial that folded each task once before those questions gave the same answer and no gain.
  - The other 0.97 s are 37 `jq` runs, their Bash, and the quota status, 0.45.
  - The capacity library compiled again and the stored readings parsed again: 130 to 190, VPS. Daniel's word.
  - The level status is 1.00 s, half of it the quota status, in 34 `jq` runs that each ask another thing.
- **The quota status, in rows 1, 2, 5, 11 and 16.** It asked for the newest reading four times over the same day files, and since ticket 16 reads them once, on Daniel's word of 2026-12-26. That change alone took a run from 0.265 to 0.097 s on the VPS, and the whole second PR from 0.468 to 0.138. It runs 3 to 4 times a heartbeat: by the second pair 404 to 539 a day before, 119 to 159 after. What is left was not split. Row 9's own command, `team-quota line`, never read them.
- **6, the current check.** 160 to 320 a day. The ledger's closings, 0.08 to 0.21 s; Bash, 208 shells, about 0.13 s; the library's start, 0.02 s; and its few programs. An item's place is now looked at by Bash alone, and by a `realpath` only when its path holds a link or a dot part: 14 in the sweep traced, for 68. That was found while this proof was made, at 60 to 130 a day. T1030 replaces the script.
- **7, the heartbeat's own steps.** 920 a day.
  - The capacity reading's question, 1.05 s, 300: the filter over every byte, the definitions, the kept lines parsed and named, and the question, by the same steps as row 5's. Old lines read again, Daniel's word.
  - The ledger check, 0.70 s, 200: each line parsed for a broken one. Daniel's word: a mark of the lines found whole would hide one damaged later.
  - Which finished sessions' work is handed on, 1.45 s, 420. No repeat in its own run, but the level tick's plan reads and folds the same open tasks later in the same heartbeat, and the sweep before it. Each asks at its own moment, with the session list read anew, and this step stops sessions by its answer. Daniel's word of 2026-12-26: it stays, since one shared answer could stop a session by an older reading, and T1030 replaces the read.
- **8, 13 and 14, the guards.** 1140, 970 and 1150 a day.
  - The library loaded three times for one Bash call, once by each: two of the three are 2 x 14.5 ms, 365. Daniel's word, with each guard's own `dirname`, 70, VPS: ADR 0014 holds the guards to security fixes.
  - Python in `session-records-guard`, 47 ms, 590, in the fence, 35 ms, 430, and in `command-guard`, 49 ms, 310 when it starts for half the commands, as the 51 of 101 counted. A bare start is 20 ms of each, so one Python for all three would save 375 at most. Daniel's word for the first two; the third was not counted when they gave it, so its 310 is new here.
  - The table files compiled at each call: 3.6, 1.4 and 8.2 ms, 45, 18 and 52, together 115 for the three. Daniel's word.
- **9, the status line.** 560 a day. Bash 8 ms; the library and the input 20; Daniel's zone 16, 136; its one `jq` 5; the reading recorded 15, 126. The zone is two things, each under the line: the look whether the compiled `team` is current, 7 ms, 59, and the `team` that reads it, under `timeout`, 9 ms, 76. The recording makes its directory, takes its lock and compares by a `jq`: one of each, no repeat.
- **10, the export.** 41 a day on the VPS in the evening; its parts are below. In real heartbeats on the VPS it read 7.9 transcripts at the mean on the day after the first PR, the one export past midnight that read 596 among them, where it had read 279.
- **11, the digest.** It runs the sweep, 5.7 of its 10.0 s on the VPS, and reads the ledger again for its own report, whose programs were not split. Its slots are few a day, so none of it is near the line.
- **12, the checkpoint.** 4740 a day by the sum. By the groups of its `--cpu` line, the VPS's seconds being those of 03ec30fd0, before the second PR:
  - `ledger`, 0.16, or 1.15 with a new line: git reads, hashes and packs the whole ledger once, for a commit of its own. 90 to 130. Daniel's word: a worktree that hangs then never keeps the ledger from origin.
  - `archives`, 8.4: on the laptop 14.97 to 8.27 s. One listing and the looks at the kept files' bytes, by a few programs a worktree. On the VPS on 2026-12-26 it was 36, 28 of them T1074's alone, 8080 a day while that directory lies there; 3fb61b85f takes 13.1 s a run of that, 3780 a day. That repeat was found by this run. The 12.8 s left are for a directory of 104000 entries: three walks of it, 1.5 s, one step of Bash for each of its files, and a few forks for each crowded folder, which were not split.
  - `mirrors`, 2.1: one `rsync` a worktree, with its folder. The registry is now asked once a run and not once a worktree, 0.79 to 0.10 s.
  - `snapshots`, 6.6: on the laptop the trees went from 6.76 to 4.29 s, the heads and what is borrowed from 2.27 to 0.69, and the worktrees' records from 1.19 to 0.29. Left are git's calls, a few for each worktree's own tree.
  - `pushes`, 0.10, and `usage`, 0.15 to 0.16, row 10: under the line.
  - `records`, 0.9 to 1.5: one look at the team home's 63000 files, one commit, its hook and its push.
  - `rest`, 0.85: the ledger question, the library's load, the lease's check, and one `jq` a worktree.
  - **Its three joins**, at 45 worktrees on the VPS: the head and its tree asked by two calls of git, 43; the index and its lock by two, 43; the `jq` a worktree, 48. Each is under the line, and they are 134 together. Daniel's word.
  - **The look at each worktree that has not changed**: a mark that nothing changed would spare its list, its mirror, its tree and its head. On the laptop these are 14.2 s a run for 36 worktrees, 4080 a day if none of them changed; on the VPS it was 1850, the figure `plan-3` gave Daniel. Daniel's word: a wrong mark would leave work out of the backup.
- **15, the janitor's steps.** 745 and 709 a day, VPS, split by the `cpu:` groups that the two steps print. No repeat within a run is in them.
  - Their ledger questions: 0.36 s in `tmp`, 102, and 0.48 in `disk`, 139. Each asks once a run, and what it reads is mostly old lines read again in each run, which T1030's store takes.
  - The rest of `tmp`: 2.00 s, 577, for one listing of the temp directories, whose names are each held against the list of leftovers, 1.19 s at 03ec30fd0; the processes 0.15, 42; the stale names 0.08, 22.
  - The rest of `disk`: the sizes of the capped stores, 1.68 s, 483, which can change at any time; the looks at the jobs, 0.12, 35, with 12 finished sessions asked when they last changed, which the rule needs; the session list, 0.12, 34; what is left, 0.05, 16.
- **17, the thread archive.** 150 a day, VPS. No part of it reaches the line.
  - Its ledger question, 0.20 s, 59, and whether each of the 20 threads must be kept, 0.19 s, 54: a `jq` and a `date` for each.
  - `team inbox --json`, 0.04 s, 10; the library's load, 0.014, 4; two starts of `curl` for Discord's two answers, 0.012, 3; the topics' `jq`, 0.006, 2.
  - What is left, about 0.06 s, 18, was not split: what `curl` does past its start, and a few short programs.
- **Every row's start of the library.** It is 22.5 to 23.4 ms, from 44.7 to 45.8, and at some 62000 starts a day 1400, about the half gone.
  - Bash's own start is 7 to 9 ms of it, 440 to 560, and `uname` 3.8, 230. Daniel's word: 34 test files stand in for macOS by a false `uname`, where they were told 39.
  - Parsing the library's six files, 370, running its lines, 185, and one `trap -p` in a subshell, 59, VPS. Daniel's word: Bash keeps no compiled form, and a smaller library was not tried.
- **`teamd`** in a quiet window, on the VPS: 100 a day with what it starts, 60 of it its own. It asks each minute whether the lease moved. The session list that it reads was not timed, since a worker may not run that command. Daniel's word.

### The first comparison's parts, on the VPS

| Script or part | Bound | Base | Ratio | Head | Ratio |
| - | - | - | - | - | - |
| The export in the evening, nothing to write | 0.0128 s | 9.521, 9.405 s | 744, 735 | 0.141, 0.147 s | 11.0, 11.5 |
| The export just after midnight, nothing to write | 0.0129 s | 0.812, 0.779 s | 63, 60 | 0.300 s with 4 transcripts read, 0.151 s with none | 23, 11.7 |
| `session-records-guard` | 0.0151 s | 0.1431 s | 9.5 | 0.1003 s | 6.6 |
| `command-guard` | 0.0151 s | 0.1432 s | 9.5 | 0.1137 s | 7.5 |
| `team guard fence` | 0.0137 s | 0.0957 s | 7.0 | 0.0791 s | 5.8 |
| `team-janitor disk` | 0.0662 s | 3.92, 3.86, 3.86 s | 59, 58, 58 | 3.14, 3.14, 3.18 s | 47, 47, 48 |
| Its looks at the jobs alone | 0.0035 s | not split | | 0.214, 0.216, 0.209 s | 61, 62, 60 |
| The archives' lists, 35 worktrees | 0.0221 s | 8.54, 8.85 s | 386, 400 | 2.94, 3.15 s | 133, 143 |
| One worktree's tree and names | 0.0077 s | 0.1570 s | 20 | 0.1224 s | 15.9 |
| The origin's refs, by count, one read a worktree for 36 against one for all; by CPU the base's ratio is 33 | 1 read | 36 reads | 36 | 1 read | 1 |

What each gap of the head is made of, a part with no figure beside it being named and not measured alone:

- **The export.** 0.13 to 0.14 s in a run that reads no transcript: the ledger, which every run reads before it knows whether it reads a transcript, 0.019 s at the least, in no term of the bound since no line of it changes a day file in such a run; the script's own text, compiled at each run since Python keeps no compiled copy of a script, 0.020 s; its imports, the ledger's launches and the state parsed, and Python's walk of the directories. Opening the ledger only when a main transcript is read would save some 5 CPU s a day at 288 runs, under the plan's 100. The run that read 4 took 0.15 s more. Two re-reads stay, which the runs that read none had none of. A transcript that is not settled is read whole each time it grew, where only its new lines are needed. And one that held something of a later day is read whole once when the day moves on.
- **The guards.** The Bash library's start is 0.02 to 0.03 s of each. The table file a guard runs is a script, so it is **still compiled at each call**: 0.015 s for `command_rules.py`, 0.006 s for `session_records.py` and 0.001 s for `fence_rules.py`, each measured against a starter that imports the compiled table and gives the same answer. Taking that away means editing how the guards start, which [ADR 0014](../adr/0014-guard-fixes-close-only-real-security-holes-until-step-8.md) keeps for security holes. The rest is the modules of Python's library that the rules import, the rules' patterns, and the hooks' own small programs: five `dirname` and a `cat` in each, and a second `jq` in one and two more in the other.
- **The disk step.** 1.9 s is one read of the ledger and the working out of which tasks are open, which this change does not touch. The stores are 0.8 to 0.9 s, whose entries the bound left out, the session list 0.1 s, and the looks 0.2 s: two listings where one could do, one `jq` and one `date` for each of the 23 asked, and Bash. At 0.0054 s each the 23 are 0.12 s a run, some 36 CPU s a day at 288 runs, under the 100 that the plan's rule asks for.
- **The archives' lists.** 0.08 to 0.09 s a worktree. The processes left are the gap's first part: the 16 a plain directory still starts, where the bound has one `find` and one `grep` for all 35. Three of its `find` runs are the one look at the whole directory and the two that feed the reads of its files; the kept files' bytes are read by three `grep`, two to find what could be an image and one for addresses, where one reading would do. The rest is the matching itself, and Bash. A kept mark that today's rules judged a file, which the model leaves out, would let an unchanged file's bytes go too; the plan names that look at unchanged worktrees and leaves it.
- **The origin's refs.** The head makes the one read the bound counts. Its ratios are of counts: by CPU the 36 reads cost 0.825 s and the one 0.025 s, and what stays inside that read is not split.
- **A worktree's tree.** 0.02 to 0.03 s is the library's start, which a checkpoint pays once and not for each worktree. The rest is mostly the programs, 18 with one new file, five of them `git`.

None of the parts above, in either comparison, is said to be the least a script could do: each is what stays between today's head and the bound, named so that a later change can take it.
