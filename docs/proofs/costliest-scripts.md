---
kind: proof
covers: [bin/team-tokens, bin/team-checkpoint, bin/lib/code-follow.sh, bin/lib/disk.sh, bin/lib/team.sh]
task: T1016
verified: 2026-12-24
---

# A run of the usage export, a guard, the janitor's disk step or the checkpoint reads each input its answer depends on at least once, and starts each program it asks at least once

## Metric

This is the first part of the proof for the team's 17 costliest scripts.
It holds the six that T1016's first PR changes: `team-tokens export`, the guards `session-records-guard`, `command-guard` and `team guard fence`, `team-janitor disk`, and `team-checkpoint`'s part of a worktree.
The second PR adds the others.

Two commits are compared throughout.
**Base** is 39654ac93, where the branch and `dev` meet.
**Head** is b46a1f53b, the branch with its four changes, that commit merged in and the check of the export's kept entries.
The disk step was measured at these two.
The rest was measured before, most of it at cbdb6df2f, where the two then met, and 2c2201c96, the branch with that one merged in.
The code it runs is the same at the base and the head but for what "Measurement" names, which says too what was measured at which commits.
T995's faster ledger read is on both sides, and T1017's changes are on neither, so nothing that either saves is in a difference.

The metric is CPU seconds, user and system, children included, of one run.

- The export and the disk step: one run on the team's VPS, on its real transcripts, ledger and job directories.
- A guard: one call, given a Bash call whose command is `git push origin HEAD; rm -f /tmp/x`.
- The checkpoint: the parts that change, over the archives of the worktrees open on 2026-12-24, one worktree's tree, and one origin.

Wall time is no part of the metric: it is a limit that may not rise, and stands beside each figure.

## Model

A run's CPU is the sum of four things.

1. **Reading.** An input is a file's line, an entry of a directory with its type, size and time, or an outside program's answer. It is read whole or not at all, at a fixed price for its bytes or for the entry.
2. **Starting.** Each process costs its program's fixed start.
3. **Loading.** A program's text costs its compile by its size, or the smaller price of a compiled copy when one is kept.
4. **Its own answer.** Parsing, matching and working out what was read. The bound takes this as nothing.

What is assumed:

- A run asks the outside programs it asks today, each at least once when its answer needs one. The bound counts each such program once a run, however many files it is given.
- What an earlier run kept counts only where today's script keeps it, and reading it costs its price. The export keeps each transcript's size and time, and a transcript whose size and time are those kept is the same transcript. None of these scripts keeps an answer worked out from the ledger, so a run whose answer depends on the ledger reads all of it. A kept thing counts as no more than today's script takes it for: a file in a task's archive tells the mirror what to copy, and is no mark that today's rules judged that file.
- A MB read has the price of the program that reads it today, and a look at an entry the price `find` pays, the one measured.
- A term is counted only where the text argues it. Where a count is not known, its term is nothing and the text says so.

It says nothing of a rewrite that asks other programs or keeps other state.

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

## Bound

**The argument, the same for each.**
Take an input the answer depends on, one that some other content would change the answer of, and a run that does not read it, nor anything kept that says it is unchanged.
Change that input to the other content.
The run sees nothing different, so it gives the same answer as before, and that answer is now wrong.
So a right run reads each such input at least once after it last changed, and the least count of reads is the number of distinct inputs.
A second read of an unchanged input is never needed.
In the same way a run whose answer needs a program's answer starts that program at least once.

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
- **The ledger and the session list once a run**, since either can change whose a job is.
- **Each entry of the capped stores once.** Their count is not known here, so this term is nothing, and so is the session list's.

For 100 job directories and a ledger of 18.41 MB read by `jq`:
1.47 + 2.26 + 0.97 + 100 x 0.0023 + 18.41 x 3.326 = **66.2 ms**.
Of that the part this change is about, the looks and the asking, is one `find`, 100 entries and one `jq`: 0.97 + 100 x 0.0023 + 2.26 = **3.5 ms**.

### The checkpoint's part of a worktree

- **Its task directory listed once.** Each path's name, type and size can decide what is left out.
- **Each kept file's bytes once.** Any line could be an address or an image's first bytes, for which the file is left out. A file left out by its name needs no read.
- **Its changed files once, and each tracked file's size and time once**, for its tree.
- **The names of its untracked files once**, for those that may hold a secret. The worktree measured had none, so its answer needed no more than git's word for it, and this term is nothing: the `jq` that both sides ask all the same is in no bound. The archives' lists ask `jq` and `git` too, and those starts are left out of their bound.
- **The origin's `wip/*` refs once a run**, not once a worktree: one answer holds them all, and a run pushes each worktree's own ref alone, after its tip was read, so none of its pushes makes another worktree's tip stale.

For the archives' lists of a run over 35 worktrees, read by one `find` and one `grep`, with no entry counted inside a directory left out and no byte of a file left out, 2131 entries and 36.068 MB stay:
0.97 + 1.09 + 2131 x 0.0023 + 36.068 x 0.419 = **22.1 ms**.
Bash's start is not in it, since the measured figures have the library's start taken off.
For the tree and the left-out names of one worktree of 2227 tracked files, which `git ls-tree -r --name-only 2c2201c96 | wc -l` counts, none of them changed:
1.47 + 1.09 + 2227 x 0.0023 = **7.7 ms**.
For the origin, the least is one `git ls-remote`, a count and not a time.
Its price is **25 ms**, the median of five such reads: git's own work for the network has no unit price here, so this is what one read costs today and not the least one could.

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
That figure cannot be had before the merge, since the base's heartbeats write the same state file, so the spec's target of 1.5 s a run is **neither met nor missed here**: a later ticket takes it from real heartbeats.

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
What the earlier run says of the part alone, 0.864 s against 0.209 to 0.216 now, is a day apart and on other directories, and is no such pair.

`team-janitor tmp --dry-run` gained a last line of the same kind and is otherwise as it was, so it has no bound here:

```
head  real 2.482 user 1.947 sys 0.302  looked at 4 stale names, 0 held by a process; cpu: ledger 1.805 s, processes 0.089 s, names 0.031 s, rest 0.314 s
```

### The checkpoint's parts

A checkpoint cannot run whole on the head before the merge, so the head's CPU, its wall time and how its seconds split are **not measured here** and wait for the same later ticket.
The coordinator ran the base's whole, `time team-checkpoint --force`, twice from 00:01:42Z on 2026-12-24:

```
base  real 51.847 user 12.622 sys 18.027
base  real 49.301 user 11.942 sys 17.075
```

That is 30.6 and 29.0 CPU s, already under the spec's target of 33 s, which was set from a run of 48.0 s.
So that target shows nothing about this change: what the later ticket has to compare is the head's runs with these two.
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

## Gap

A ratio is a measured run over its bound.
The model takes parsing and matching as nothing, so a ratio is no promise that the rest can go.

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
| The origin's refs, by count, one read a worktree for 36 against one for all | 1 read | 36 reads | 36 | 1 read | 1 |

What each gap of the head is made of, a part with no figure beside it being named and not measured alone:

- **The export.** 0.13 to 0.14 s in a run that reads no transcript: the ledger, which every run reads before it knows whether it reads a transcript, 0.019 s at the least; the script's own text, compiled at each run since Python keeps no compiled copy of a script, 0.020 s; its imports, the ledger's launches and the state parsed, and Python's walk of the directories. Opening the ledger only when a main transcript is read would save some 5 CPU s a day at 288 runs, under the plan's 100. The run that read 4 took 0.15 s more. Two re-reads stay, which the runs that read none had none of. A transcript that is not settled is read whole each time it grew, where only its new lines are needed. And one that held something of a later day is read whole once when the day moves on.
- **The guards.** The Bash library's start is 0.02 to 0.03 s of each. The table file a guard runs is a script, so it is **still compiled at each call**: 0.015 s for `command_rules.py`, 0.006 s for `session_records.py` and 0.001 s for `fence_rules.py`, each measured against a starter that imports the compiled table and gives the same answer. Taking that away means editing how the guards start, which [ADR 0014](../adr/0014-guard-fixes-close-only-real-security-holes-until-step-8.md) keeps for security holes. The rest is the modules of Python's library that the rules import, the rules' patterns, and the hooks' own small programs: five `dirname` and a `cat` in each, and a second `jq` in one and two more in the other.
- **The disk step.** 1.9 s is one read of the ledger and the working out of which tasks are open, which this change does not touch. The stores are 0.8 to 0.9 s, whose entries the bound left out, the session list 0.1 s, and the looks 0.2 s: two listings where one could do, one `jq` and one `date` for each of the 23 asked, and Bash. At 0.0054 s each the 23 are 0.12 s a run, some 36 CPU s a day at 288 runs, under the 100 that the plan's rule asks for.
- **The archives' lists.** 0.08 to 0.09 s a worktree. The processes left are the gap's first part: the 16 a plain directory still starts, where the bound has one `find` and one `grep` for all 35. Three of its `find` runs are the one look at the whole directory and the two that feed the reads of its files; the kept files' bytes are read by three `grep`, two to find what could be an image and one for addresses, where one reading would do. The rest is the matching itself, and Bash. A kept mark that today's rules judged a file, which the model leaves out, would let an unchanged file's bytes go too; the plan names that look at unchanged worktrees and leaves it.
- **The origin's refs.** The head makes the one read the bound counts. Its ratios are of counts: by CPU the 36 reads cost 0.825 s and the one 0.025 s, and what stays inside that read is not split.
- **A worktree's tree.** 0.02 to 0.03 s is the library's start, which a checkpoint pays once and not for each worktree. The rest is mostly the programs, 18 with one new file, five of them `git`.
- **A whole checkpoint.** How its seconds split is not known before the merge. `team-checkpoint --cpu`, which this change adds, prints it.

None of these is said to be the least a script could do: each is what stays between today's head and the bound, named so that a later change can take it.
