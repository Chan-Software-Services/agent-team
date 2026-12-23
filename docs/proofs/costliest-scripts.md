---
kind: proof
covers: [bin/team-tokens, bin/team-checkpoint, bin/lib/code-follow.sh, bin/lib/disk.sh, bin/lib/team.sh]
task: T1016
verified: 2026-12-23
---

# A run of the usage export, a guard, the janitor's disk step or the checkpoint reads each input its answer depends on at least once, and starts each program it asks at least once

## Metric

This is the first part of the proof for the team's 17 costliest scripts.
It holds the six that T1016's first PR changes: `team-tokens export`, the guards `session-records-guard`, `command-guard` and `team guard fence`, `team-janitor disk`, and `team-checkpoint`'s part of a worktree.
The second PR adds the others.

Two commits are compared throughout.
**Base** is a93daf1b8, where the branch and `dev` meet.
**Head** is 24f479c63, the branch with its four changes, after which only documents change.
So nothing that T995 or T1017 saves is in a difference.

The metric is CPU seconds, user and system, children included, of one run.

- The export and the disk step: one run on the team's VPS, on its real transcripts, ledger and job directories.
- A guard: one call, given a Bash call whose command is `git push origin HEAD; rm -f /tmp/x`.
- The checkpoint: the parts that change, over the archives of the 35 worktrees open on 2026-12-23, one worktree's tree, and one origin.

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
| Starting a process | `bash` 1.47 ms, `jq` 2.26 ms, `python3 -I` 10.71 ms, `find` 0.97 ms, `grep` 1.09 ms, `git` 1.09 ms, the compiled `team` 1.85 ms | The median of 41 runs that do nothing |
| Loading a kB of Python | 0.125 ms compiled at the call, 0.0020 ms from a compiled copy with its source's hash checked | 20 compiles, and 200 loads, of `command_text.py`, 100 kB |

All four are CPU time.
The price of a start is that program's least: what a script adds to it, its library and its own work, is in no price.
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

- **One look at each transcript's size and time a run.** A transcript not looked at could have grown by a reply of a finished day, or be new.
- **The kept state once a run**, since the looks are compared with it.
- **Each new line of a transcript once.** An unread line could be a reply or a timestamp of a day the export writes. A line read in one run need not be read in another, so over a day this is counted for the day and not for a run: a run may leave the new lines of a transcript to a later one when no line there can change a day it writes. Today's script takes that to be so of a transcript it calls settled, one whose finished days have had each reply and each call's result, and reads its new lines at the next day's first export.
- **The ledger once in a run that reads a session's main transcript.** Any line of it could be that session's launch, which gives the transcript its time rows. In a run that reads none no line of it changes a day file, so none is counted.

For 846 transcripts and a state of 0.083 MB, a run with nothing new to write costs at least
10.71 + 846 x 0.0023 + 0.083 x 1.041 = **12.7 ms**.
Each run that reads a main transcript costs at least the ledger's 18.26 x 1.041 = 19.0 ms more, and over a day each MB appended to the transcripts costs 1.041 ms once.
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

For 106 job directories and a ledger of 18.26 MB read by `jq`:
1.47 + 2.26 + 0.97 + 106 x 0.0023 + 18.26 x 3.326 = **65.7 ms**.
Of that the part this change is about, the looks and the asking, is one `find`, 106 entries and one `jq`: 0.97 + 106 x 0.0023 + 2.26 = **3.5 ms**.

### The checkpoint's part of a worktree

- **Its task directory listed once.** Each path's name, type and size can decide what is left out.
- **Each kept file's bytes once.** Any line could be an address or an image's first bytes, for which the file is left out. A file left out by its name needs no read.
- **Its changed files once, and each tracked file's size and time once**, for its tree.
- **The names of its untracked files once**, for those that may hold a secret. They were not counted, so this term is nothing.
- **The origin's `wip/*` refs once a run**, not once a worktree: one answer holds them all, and a run pushes each worktree's own ref alone, after its tip was read, so none of its pushes makes another worktree's tip stale.

For the archives' lists of a run over 35 worktrees, read by one `find` and one `grep`, with no entry counted inside a directory left out and no byte of a file left out, 2196 entries and 36.987 MB stay:
0.97 + 1.09 + 2196 x 0.0023 + 36.987 x 0.419 = **22.6 ms**.
Bash's start is not in it, since the measured figures have the library's start taken off.
For the tree and the left-out names of one worktree of 2226 tracked files, which `git ls-tree -r --name-only 24f479c63 | wc -l` counts, none of them changed:
1.47 + 1.09 + 2.26 + 2226 x 0.0023 = **9.9 ms**.
For the origin, the least is one `git ls-remote`, a count and not a time.
Its price is **25 ms**, the median of five such reads: git's own work for the network has no unit price here, so this is what one read costs today and not the least one could.

## Measurement

`measure.py` runs base and head one after the other, their order turned round each time.
It is kept in the team home at `tasks/T1016/scratch--05/measure/measure.py`, with its outputs beside it: `out-1.txt`, `out-2.txt` and `out-3.txt`, a file for each line below that runs it.
The first two also hold an earlier run of `origin` and `archives`, from before `origin` asked for the `wip` refs alone and `archives` counted what must be read; they are not used here.
Its work directory holds each commit's `bin/` and a copy of the ledger:

```
git archive a93daf1b8 bin | tar -x -C <work>/base
git archive 24f479c63 bin | tar -x -C <work>/head
cp ~/agent-team-records/ledger.jsonl <work>/home/
python3 -I measure.py <work> units prices counts export secrets
python3 -I measure.py <work> guards
python3 -I measure.py <work> origin archives
```

A figure in brackets is the least and the most of its runs.
The machine was at work on other things throughout.

### The unit costs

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

The coordinator ran `time team-tokens export` from each checkout, one after the other, from 22:05:01Z on 2026-12-23.
Their base checkout stood at 06bde29e7, `dev`'s tip, whose `team-tokens`, `team-janitor`, `disk.sh`, `tmp.sh`, `team.sh` and `ledger.jq` are byte for byte those of a93daf1b8:

```
base  real 9.660 user 9.058 sys 0.463  read 414 of 846 transcripts; no day file changed; 12288 replies of today left for a later export
base  real 9.473 user 8.961 sys 0.444  read 414 of 846 transcripts; no day file changed; 12290 replies of today left for a later export
head  real 17.282 user 15.743 sys 1.000  read 846 of 846 transcripts; no day file changed; 414 transcripts hold today's replies or time, left for a later export
head  real 0.142 user 0.099 sys 0.042  read 0 of 846 transcripts; no day file changed; 414 transcripts hold today's replies or time, left for a later export
head  real 0.148 user 0.107 sys 0.040  read 0 of 846 transcripts; no day file changed; 414 transcripts hold today's replies or time, left for a later export
```

The head's first run reads everything once, since the kept state's version went up, and is left out of the comparison.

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
the compile, once a follow: 0.105 CPU s, exit 0, 12 modules
hooks/session-records-guard, base            CPU  0.1296 s (0.1241 to 0.1476), wall  0.1487 s (0.1290 to 0.2551), 40 runs
hooks/session-records-guard, head            CPU  0.0930 s (0.0873 to 0.0987), wall  0.1126 s (0.0895 to 0.1708), 40 runs
  exit 0, answers the same
hooks/command-guard, base                    CPU  0.1317 s (0.1271 to 0.1466), wall  0.1638 s (0.1287 to 0.2453), 40 runs
hooks/command-guard, head                    CPU  0.1024 s (0.0982 to 0.1148), wall  0.1238 s (0.0989 to 0.2246), 40 runs
  exit 0, answers the same
team guard fence, base                       CPU  0.0880 s (0.0829 to 0.0950), wall  0.0973 s (0.0867 to 0.1673), 40 runs
team guard fence, head                       CPU  0.0722 s (0.0695 to 0.0797), wall  0.0797 s (0.0765 to 0.1417), 40 runs
  exit 0, answers the same
  command_rules.py, 116 kB: 0.0595 CPU s run as a script, 0.0466 imported compiled (0.0129 is its own compile), python alone 0.0107
  session_records.py, 30 kB: 0.0533 CPU s run as a script, 0.0497 imported compiled (0.0036 is its own compile), python alone 0.0106
  fence_rules.py, 10 kB: 0.0334 CPU s run as a script, 0.0323 imported compiled (0.0011 is its own compile), python alone 0.0110
```

The spec's targets, 0.11, 0.12 and 0.09 s, are met.

### The janitor's disk step

The coordinator's dry runs, one after the other, right after the exports:

```
base  real 7.474 user 5.882 sys 1.735
head  real 6.746 user 5.633 sys 1.125  looked at 106 job directories, asked 26 when they last changed, 26 of them for a done or failed session; cpu: ledger 5.421 s, sessions 0.100 s, jobs 0.240 s, stores 0.922 s, rest 0.066 s
base  real 8.873 user 6.020 sys 1.635
head  real 11.358 user 6.035 sys 1.069  looked at 106 job directories, asked 26 when they last changed, 26 of them for a done or failed session; cpu: ledger 5.754 s, sessions 0.105 s, jobs 0.235 s, stores 0.935 s, rest 0.067 s
```

The base prints no split.
A dry run earlier that day, of 0ec887c6f, the base's code with only the last line added, gave the count that decided whether to build the change, and the part's cost before it:

```
looked at 90 job directories, asked 32 when they last changed, 19 of them for a done or failed session; cpu: ledger 5.511 s, sessions 0.099 s, jobs 0.864 s, stores 1.854 s, rest 0.065 s
```

Of its 90 looks and 32 askings all but 19 go, 103 a run, over the 65 the plan asked for.
The two runs are hours apart, and the stores' share fell between them too, which this change does not touch.
At the plan's 0.0054 s each the 103 are 0.56 s a run; the part went from 0.864 s to 0.240 and 0.235 s, with 16 directories more, 0.62 s less.
The spec's target, 0.0054 s less for each look that goes, is met on that part; the whole step's CPU fell by 0.5 to 0.9 s between these runs, in which the ledger's own share moves by 0.3.

`team-janitor tmp --dry-run` gained a last line of the same kind and is otherwise as it was, so it has no bound here:

```
head  real 8.271 user 5.681 sys 0.285  looked at 4 stale names, 0 held by a process; cpu: ledger 5.516 s, processes 0.072 s, names 0.029 s, rest 0.342 s
```

### The checkpoint's parts

A checkpoint cannot run whole on the head before the merge, so its CPU, its wall time and how its seconds split are **not measured here**, and the spec's target of 33 s a run waits for the same later ticket.
Its changed parts are compared on the same directories.

The archives' lists, over the real archives of the open worktrees, twice:

```
round 1: 35 archives, 235 folders, 1965 files, 37.0 MB; CPU s less the library's start: base 8.72, head 2.98; wall with it: base 43.23, head 14.22; 34 answers the same, differing (name, only base, only head): [('T1016/scratch', 0, 2)]
  what must be read: 2196 entries, 1962 kept files, 36.987 MB
round 2: 35 archives, 235 folders, 1965 files, 37.0 MB; CPU s less the library's start: base 8.45, head 2.91; wall with it: base 35.66, head 11.59; 34 answers the same, differing (name, only base, only head): [('T1016/scratch', 0, 2)]
  what must be read: 2196 entries, 1962 kept files, 36.987 MB
```

The plan's own script for it, `archive-real.py`, gave 7.73 and 2.42 CPU s earlier that day over the 36 then open, 35 the same.
The one that differs is T1016's own, whose test repositories stand in folders named `dist` and `test-results`: the head leaves both out, the one change of an answer the plan names.

One worktree's tree with its left-out names, 20 runs each, the library's start of 0.026 s in both, and the same tree:

```
a worktree's tree and its left-out names, base CPU  0.1434 s (0.1329 to 0.1515), wall  0.1288 s (0.1179 to 0.1729), 20 runs
a worktree's tree and its left-out names, head CPU  0.1123 s (0.1039 to 0.1187), wall  0.1066 s (0.0995 to 0.1340), 20 runs
  the same tree
  one list of the names: 0.0212 CPU s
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
| The export | 9.660, 9.473 s | 0.142, 0.148 s |
| `session-records-guard`, median | 0.149 s | 0.113 s |
| `command-guard`, median | 0.164 s | 0.124 s |
| `team guard fence`, median | 0.097 s | 0.080 s |
| `team-janitor disk --dry-run` | 7.474, 8.873 s | 6.746, 11.358 s |
| The archives' lists | 43.23, 35.66 s | 14.22, 11.59 s |
| One worktree's tree, median | 0.129 s | 0.107 s |

One figure is above its before: the head's second disk run took 11.358 s where the base's took 8.873 s, 2.5 s more.
The two runs of the head's own code differ by more, 4.6 s, at 6.76 and 7.10 CPU s, so the difference is within what two runs of the same code show on this busy machine.
In the first pair the head was 0.7 s quicker.
Two runs a side do not show that there is no rise, only that none is seen above their own spread.

Two costs are new.
A follow that moves the code checkout compiles the modules, 0.105 CPU s once a follow.
The first export after the merge reads every transcript once, 17.3 s, and a transcript that must be read costs 14% more to read than before, 1.52 against 1.34 CPU s for the 80 synthetic ones.

## Gap

A ratio is a measured run over its bound.
The model takes parsing and matching as nothing, so a ratio is no promise that the rest can go.

| Script or part | Bound | Base | Ratio | Head | Ratio |
| - | - | - | - | - | - |
| The export, nothing to write | 0.0127 s | 9.52, 9.41 s | 750, 741 | 0.141, 0.147 s | 11.1, 11.6 |
| `session-records-guard` | 0.0151 s | 0.1296 s | 8.6 | 0.0930 s | 6.2 |
| `command-guard` | 0.0151 s | 0.1317 s | 8.7 | 0.1024 s | 6.8 |
| `team guard fence` | 0.0137 s | 0.0880 s | 6.4 | 0.0722 s | 5.3 |
| `team-janitor disk` | 0.0657 s | 7.62, 7.66 s | 116, 117 | 6.76, 7.10 s | 103, 108 |
| Its looks at the jobs alone | 0.0035 s | 0.864 s, of 90 jobs | 247 | 0.240, 0.235 s | 69, 67 |
| The archives' lists, 35 worktrees | 0.0226 s | 8.72, 8.45 s | 386, 374 | 2.98, 2.91 s | 132, 129 |
| One worktree's tree and names | 0.0099 s | 0.1434 s | 14.5 | 0.1123 s | 11.3 |
| The origin's refs | 1 read, 0.025 s | 36 reads, 0.825 s | 33 | 1 read, 0.025 s | 1 |

What each gap of the head is made of, a part with no figure beside it being named and not measured alone:

- **The export.** 0.13 s: the ledger, which every run reads before it knows whether it reads a transcript, 0.019 s at the least; the script's own text, compiled at each run since Python keeps no compiled copy of a script, 0.020 s; its imports, the ledger's launches and the state parsed, and Python's walk of the directories. Opening the ledger only when a main transcript is read would save some 5 CPU s a day at 288 runs, under the plan's 100. Two re-reads stay and are in no figure above. A transcript that is not settled is read whole each time it grew, where only its new lines are needed. And one that held something of a later day is read whole once when the day moves on.
- **The guards.** The Bash library's start is 0.026 s of each. The table file a guard runs is a script, so it is **still compiled at each call**: 0.013 s for `command_rules.py`, 0.004 s for `session_records.py` and 0.001 s for `fence_rules.py`, each measured against a starter that imports the compiled table and gives the same answer. Taking that away means editing how the guards start, which [ADR 0014](../adr/0014-guard-fixes-close-only-real-security-holes-until-step-8.md) keeps for security holes. The rest is the modules of Python's library that the rules import, the rules' patterns, and the hooks' own small programs: five `dirname` and a `cat` in each, and a second `jq` in one and two more in the other.
- **The disk step.** 5.4 to 5.8 s is one read of the ledger and the working out of which tasks are open, which this change does not touch. The stores are 0.9 s, whose entries the bound left out, the session list 0.1 s, and the looks 0.24 s: two listings where one could do, one `jq` and one `date` for each of the 26 asked, and Bash. At 0.0054 s each the 26 are 0.14 s a run, some 40 CPU s a day at 288 runs, under the 100 that the plan's rule asks for.
- **The archives' lists.** 0.08 to 0.09 s a worktree. The processes left are the gap's first part: the 16 a plain directory still starts, where the bound has one `find` and one `grep` for all 35. Three of its `find` runs are the one look at the whole directory and the two that feed the reads of its files; the kept files' bytes are read by three `grep`, two to find what could be an image and one for addresses, where one reading would do. The rest is the matching itself, and Bash. A kept mark that today's rules judged a file, which the model leaves out, would let an unchanged file's bytes go too; the plan names that look at unchanged worktrees and leaves it.
- **The origin's refs.** The head makes the one read the bound counts. The ratio of 1 is of counts: what stays inside that read is not split.
- **A worktree's tree.** 0.026 s is the library's start, which a checkpoint pays once and not for each worktree. The rest is mostly the 18 programs, five of them `git`.
- **A whole checkpoint.** How its seconds split is not known before the merge. `team-checkpoint --cpu`, which this change adds, prints it.

None of these is said to be the least a script could do: each is what stays between today's head and the bound, named so that a later change can take it.
