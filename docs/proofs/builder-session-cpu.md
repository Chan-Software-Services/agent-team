---
kind: proof
covers: [tests/run, tests/shellcheck-passes, bin/lib/teamd.sh, tests/helpers/common.bash, Cargo.toml]
task: T1074
verified: 2026-12-27
---

# Replaying nine commits of one branch costs at least five builds of the test programs and twenty-one shellcheck runs

## Metric

CPU seconds, user and system with children, to replay the nine own commits of one real branch in their order, on one machine.
At each commit the replay does the two things a builder's session does again and again:

- the **build**: make the three test programs (`teamd`, `team` and `door-discord`) current, as the first bats run of a checkout does;
- the **check**: run `tests/run shellcheck --changed <dev>`, where `<dev>` is the `dev` the branch was merged into.

**Before** is commit `317a42b69`, the `dev` this branch had last taken in when the replays ran.
**After** is commit `75f079c19`, this branch with its three changes: a quick build profile for the test programs in a linked worktree, passes of shellcheck kept and reused, and CI's first two jobs joined.

The nine commits are the own commits of the branch that `69cdd291e` merged on 2026-12-22, fixed in the plan before anything was measured:

| | Commit | What it is | Rust files that differ from the commit before |
| - | - | - | - |
| 1 | `ce1b70ec2` | fix: post the handoff's release text in #assistant too | the first, so all |
| 2 | `bc29adb4f` | fix: the handoff finds the asking thread in the records | 0 |
| 3 | `cab3ac74a` | fix: team-handoff posts the release line through teamd | 12 |
| 4 | `2bde1c1bd` | a merge of `dev` | 45 |
| 5 | `c89a74728` | fix: the handoff takes a hand-off's thread only when it is about the handoff | 3 |
| 6 | `03f9a8d62` | fix: the handoff says when a run again cannot post | 0 |
| 7 | `4d2295cf6` | docs: name the handoff's release line as an exception | 0 |
| 8 | `da0bf3715` | a merge of `dev` | 4 |
| 9 | `91aacf3ee` | docs: name the functions that claim and settle | 0 |

`<dev>` is `69cdd291e^1` at every commit, and what a commit is compared with is its merge base with that, the `dev` it held.
Both sides pick the same 60 scripts: 1, 3, 8, 8, 8, 8, 8, 8 and 8.

CI is measured too, further down, and has no bound: most of its clock is waiting for GitHub's runners, which depends on every other run at the time.

## Model

The replay goes through its commits in order, and has the programs of each commit, and a verdict for each picked script of it, before it goes to the next.

- **A build** is needed at the first commit, and at each later commit whose Rust input differs from the commit before: the sources, the lock file, the toolchain and the profile.
  Its price is that of the step it is: from nothing at the first commit, and from the commit before at each other.
- **A check** is needed once for each different set of bytes shellcheck opens for a picked script: the script, the files its `source` lines and directives really lead to, and the settings file.
  One run of shellcheck judges one script.
- **A price** is measured: the lowest CPU time of that very step over five runs of the replay after the change, three of them made for this alone.
  The runs before the change give no price: they build with another profile, and 22 of the 60 checks open `bin/lib/teamd.sh`, whose bytes this branch changes.
- **Everything else is free**: git, finding out which scripts are picked, and finding out that an input did not change.

What is assumed:

- An input that differs in one byte counts as needed, even when only a comment changed.
- Every cache starts empty, and no sccache runs.
  Builders have one, so their first build may cost less than here; both sides leave it out.
- The programs are made by this cargo and compiler from these sources with the `bats` profile, and the verdicts by this shellcheck with `-x`.

**The prices are not proved least.**
The bound counts the runs that no replay can leave out, and holds at these prices only.
What was tried to make one run cheaper is in the gap.

## Bound

**The argument, the same for both.**
A replay that keeps something from an earlier commit can use it only where what it would answer from is the same.
Take a commit whose input differs from every input the replay has worked on, and a replay that does no run on it.
All it can have looked at is that the bytes differ, and the model has no other tool that says what the difference does.
Put in place of the differing bytes others that change the answer, a source that no longer compiles or a script with a fault that shellcheck names.
The change is one that alters this input's answer and no other's, as one in a library's variable that only this script uses, so a run on another input that read the same bytes answers as before.
The replay has then learned the same in both cases, so it gives one answer for both and is wrong on one.
So each new input costs a run of its own.

**The builds: five.**
The Rust input takes five values over the nine commits, all different from each other: the first 12 digits of the sha256 of its `git ls-tree -r refs/replay/after/<n> -- crates Cargo.toml Cargo.lock rust-toolchain.toml .cargo bin/lib/repo-moves.json`, the last being the one file outside `crates` that a source under a crate's `src/` includes.

| Commits | Rust input |
| - | - |
| 1, 2 | `b774c46a4813` |
| 3 | `e38dde67f93b` |
| 4 | `34ac90abfb72` |
| 5, 6, 7 | `156d90e3ec7b` |
| 8, 9 | `740f656f6748` |

So commits 1, 3, 4, 5 and 8 each bring an input that no earlier commit had.
The programs of a commit must be there before the next, so two of these builds cannot be made as one.
At 2, 6, 7 and 9 the input is byte for byte that of the commit before, so its programs serve and no build is needed.

**The checks: twenty-one of the sixty picks.**
Which files shellcheck opens was found by looking, and not from the scripts' `source` lines nor from the key the change uses (`opens.py`, below).
Every tracked file's access time was set to 1970, one `shellcheck -x <script>` ran, and the files whose access time had moved were the ones it opened.
Two picks need one run when the script and all the bytes opened for it are the same.

| Commit | Picked | Needed | Same bytes as an earlier pick |
| - | - | - | - |
| 1 | 1 | 1 | 0 |
| 2 | 3 | 3 | 0 |
| 3 | 8 | 6 | 2 |
| 4 | 8 | 4 | 4 |
| 5 | 8 | 4 | 4 |
| 6 | 8 | 3 | 5 |
| 7 | 8 | 0 | 8 |
| 8 | 8 | 0 | 8 |
| 9 | 8 | 0 | 8 |
| All | 60 | 21 | 39 |

**In CPU seconds: 277.7.**
Each needed run at the lowest price of that very step, beside the cheapest whole commit of the five runs after:

| Commit | Build | Checks | Bound | Measured after, lowest |
| - | - | - | - | - |
| 1 | 138.6 | 1.4 | 140.0 | 140.8 |
| 2 | 0.0 | 7.4 | 7.4 | 8.2 |
| 3 | 17.0 | 13.5 | 30.5 | 31.3 |
| 4 | 47.7 | 15.1 | 62.8 | 65.8 |
| 5 | 5.6 | 11.9 | 17.5 | 19.9 |
| 6 | 0.0 | 6.9 | 6.9 | 9.2 |
| 7 | 0.0 | 0.0 | 0.0 | 2.2 |
| 8 | 12.6 | 0.0 | 12.6 | 14.9 |
| 9 | 0.0 | 0.0 | 0.0 | 2.2 |
| All | 221.5 | 56.2 | 277.7 | 294.6 |

The bound is not above the measured cost at any commit of any run.

## Measurement

Every run was on 2026-12-27, on the team's server: 2 cores, shellcheck 0.11.0, cargo and compiler 1.100.0, no sccache.
The scripts that make the two histories and the seven replays are whole under "Scripts" below; they and the others are kept in the team home under `tasks/T1074/`, in its scratch directory's `work/replay/`.

```sh
P=<a scratch directory> W=<this branch's checkout> S=$W/.scratch/task/work/replay
NEW=75f079c1960c9e6dde3a97192f39d43753866775 $S/setup.sh $W $P     # the two histories, in a scratch clone at $P/repo
$S/tools.sh $P                      # the two timing wrappers
$S/picks.sh $P before; $S/picks.sh $P after; diff $P/picks-before.txt $P/picks-after.txt
for r in before-1 after-2 before-2 after-3 after-4 after-5 after-6; do
  $W/bin/team-heavy run --label "T1074 replay $r" --kind t1074-replay -- $S/all.sh $P $r
done
$W/bin/team-heavy run --label "T1074 opens" --kind t1074-replay -- $S/opens.py $P
$S/analyse.py $P; $S/gap.py $P       # the tables below, and the parts of the gap
```

**What a replay is.**
It starts with a new linked worktree, an empty cache directory and no built program.
At each commit it checks the commit out, makes the three programs current through the checkout's own `prebuilt_for_tests`, and runs `tests/run shellcheck --changed <dev>`.
The nine commits are older than both sides, so the files under test are laid over each commit, and over the `dev` it is compared with, as commits of a scratch repository: `tests/run`, `bin/lib/shell-files.sh`, `bin/lib/teamd.sh` and `tests/helpers/common.bash` from `317a42b69` before and from `75f079c19` after, and after also `tests/shellcheck-passes` and the `bats` profile of `Cargo.toml`.
Laid over both alike, they are no difference to `--changed`, and `diff` printed nothing: the 60 picks are the same.

**What is counted.**
A step's CPU is what the kernel counted for it and all its children, and its wall time is by a clock that never goes back.
Each `cargo` and `shellcheck` run is timed too, by a small C program put in its place, which costs about 1 ms a run on both sides.
Every replay ran inside one `team-heavy run`, so nothing else that takes that lock ran beside it, and what the lock itself costs is in neither side.
A replay before these gave no price for a single check, since the wrapper was not yet in shellcheck's place; it was set aside.

**CPU seconds of the builds**

| Commit | Before, two runs | After, five runs: lowest | median | highest |
| - | - | - | - | - |
| 1 | 371.1 and 374.6 | 138.7 | 149.6 | 164.5 |
| 2 | 0.04 and 0.04 | 0.04 | 0.04 | 0.05 |
| 3 | 150.5 and 154.0 | 17.1 | 17.7 | 18.9 |
| 4 | 212.3 and 219.3 | 47.8 | 52.9 | 57.2 |
| 5 | 90.9 and 97.8 | 5.7 | 5.7 | 6.0 |
| 6 | 0.05 and 0.04 | 0.04 | 0.04 | 0.05 |
| 7 | 0.05 and 0.04 | 0.04 | 0.04 | 0.05 |
| 8 | 212.8 and 223.4 | 12.7 | 14.3 | 15.7 |
| 9 | 0.04 and 0.04 | 0.04 | 0.04 | 0.05 |
| All | 1037.8 and 1069.2 | 222.2 | 240.2 | 261.2 |

**CPU seconds of the checks**

| Commit | Before, two runs | After, five runs: lowest | median | highest |
| - | - | - | - | - |
| 1 | 8.0 and 8.4 | 2.1 | 2.3 | 2.4 |
| 2 | 14.4 and 14.5 | 8.2 | 8.6 | 9.0 |
| 3 | 26.5 and 27.1 | 14.2 | 14.6 | 15.4 |
| 4 | 26.3 and 27.4 | 18.0 | 19.3 | 19.9 |
| 5 | 26.3 and 27.2 | 14.2 | 15.2 | 16.0 |
| 6 | 26.7 and 26.8 | 9.2 | 10.1 | 10.4 |
| 7 | 26.6 and 27.0 | 2.2 | 2.4 | 2.4 |
| 8 | 26.7 and 27.2 | 2.2 | 2.3 | 2.6 |
| 9 | 26.8 and 27.4 | 2.2 | 2.3 | 2.6 |
| All | 208.2 and 213.1 | 72.4 | 77.6 | 79.2 |

**Wall seconds of the builds**

| Commit | Before, two runs | After, five runs: lowest | median | highest |
| - | - | - | - | - |
| 1 | 275.1 and 347.7 | 92.3 | 213.2 | 429.7 |
| 2 | 0.05 and 0.04 | 0.04 | 0.10 | 0.28 |
| 3 | 108.3 and 136.6 | 13.4 | 23.6 | 52.6 |
| 4 | 160.7 and 201.8 | 33.0 | 96.8 | 127.8 |
| 5 | 57.9 and 121.2 | 3.9 | 9.6 | 16.2 |
| 6 | 0.10 and 0.05 | 0.04 | 0.10 | 0.30 |
| 7 | 0.04 and 0.04 | 0.04 | 0.10 | 0.39 |
| 8 | 141.0 and 241.0 | 9.8 | 19.1 | 64.1 |
| 9 | 0.10 and 0.05 | 0.04 | 0.09 | 0.61 |
| All | 743.3 and 1048.5 | 152.6 | 413.7 | 635.4 |

**Wall seconds of the checks**

| Commit | Before, two runs | After, five runs: lowest | median | highest |
| - | - | - | - | - |
| 1 | 7.1 and 9.2 | 2.2 | 4.8 | 9.7 |
| 2 | 11.9 and 14.8 | 6.9 | 12.7 | 31.8 |
| 3 | 17.9 and 23.4 | 9.0 | 17.2 | 30.4 |
| 4 | 19.9 and 26.2 | 11.5 | 32.1 | 40.0 |
| 5 | 16.1 and 28.1 | 9.1 | 23.5 | 39.4 |
| 6 | 16.5 and 23.7 | 6.0 | 15.1 | 34.4 |
| 7 | 16.2 and 26.0 | 2.2 | 4.9 | 10.2 |
| 8 | 18.1 and 26.0 | 2.3 | 3.6 | 18.0 |
| 9 | 18.0 and 26.0 | 2.4 | 4.2 | 16.2 |
| All | 141.8 and 203.4 | 51.5 | 140.6 | 185.8 |

**The CPU time falls at every commit with work to do.**
The highest of the five runs after is below the lower of the two before at every check, and at every build but the four that find nothing to do, 0.04 to 0.05 CPU seconds on both sides.

**The wall time of these runs does not settle by itself which side is faster.**
They were made one after another over two hours, and the machine's other work differed: the same check at commit 2 took 6.9 to 31.8 s in five runs of the same code, with 8.2 to 9.0 CPU seconds in each, and `before-2` took up to about twice as long as `before-1`.
So the slowest after run passes the fastest before one at the first build, at the checks of commits 1 to 6, and at the four builds that find nothing to do, 0.28 to 0.61 s against 0.04 to 0.05.
Once this was seen, the two sides were timed again back to back, so that both meet the same load:

```sh
$W/bin/team-heavy run --label "T1074 paired wall times" --kind t1074-replay -- $S/paired.py $P 4 2
$S/paired-table.py $P/paired.jsonl
```

Wall seconds, before / after.
Which side goes first changes from commit to commit and from round to round, and the build from nothing is in the first two rounds only.

| Step | Round 1 | Round 2 | Round 3 | Round 4 |
| - | - | - | - | - |
| Build at 1 | 1163.1 / 320.9 | 373.6 / 195.5 | - | - |
| Check at 1 | 30.0 / 6.6 | 8.2 / 2.6 | 9.4 / 2.4 | 7.5 / 2.2 |
| Check at 2 | 38.0 / 24.0 | 14.3 / 8.8 | 13.1 / 9.0 | 10.6 / 7.6 |
| Check at 3 | 57.3 / 20.3 | 24.9 / 12.9 | 24.3 / 13.1 | 16.5 / 7.8 |
| Check at 4 | 48.6 / 31.4 | 23.8 / 17.2 | 23.7 / 16.8 | 15.8 / 12.0 |
| Check at 5 | 54.0 / 29.4 | 27.8 / 12.7 | 25.7 / 12.7 | 16.3 / 8.9 |
| Check at 6 | 72.9 / 23.7 | 23.5 / 9.1 | 19.5 / 8.0 | 16.2 / 5.6 |
| Check at 7 | 71.3 / 11.5 | 26.7 / 2.3 | 16.0 / 2.2 | 16.5 / 2.3 |
| Check at 8 | 66.5 / 7.4 | 25.3 / 2.7 | 18.6 / 3.0 | 15.6 / 2.3 |
| Check at 9 | 66.5 / 6.6 | 24.8 / 3.0 | 17.7 / 2.2 | 18.4 / 2.2 |

In all 38 pairs the side after was the shorter, whichever went first.
The builds at the later commits were not paired: there the slowest of the five runs after is below the faster of the two before.
At commits 2, 6, 7 and 9 there is nothing to build, and the step takes less than a second on both sides, 0.04 to 0.05 s when the machine was quiet.
The time a check's keys take is inside these figures.
The plan allowed a check up to 1 s of wall time more than before for them, and no check needed it.

**Passes reused: 32 of 60**, the same in all five runs: 0, 0, 2, 2, 3, 4, 7, 7 and 7.
The plan counted 37.
The five fewer are one script, `tests/command-guard.bats`, at commits 5 to 9: it names `/dev/stdin` and a path under the home directory, which the key cannot hold, so its pass is never kept.
The plan has that rule, but the script that made its count left it out.

**Verdicts.**
All 60 are the same in all seven runs, a pass each: every check that ran exited 0, and so did every step.
That a fault is still found when a pass could be reused is not shown by this branch, which has none; `tests/shellcheck-passes.bats` holds it.

What makes a figure doubtful:

- The machine did other work throughout, and has two cores, so wall times move more than CPU times.
- A build's CPU time is that of the compiler under this machine's load, and a machine with more cores gives other prices.
- One branch was replayed. It changes both Rust and shell, and merges `dev` twice; a branch with no Rust change gains nothing from the quick build but its first.

### A first build with sccache

Builders have sccache, so a task's first build finds the registry's crates in it.
One first build of each profile, in a second new worktree, with a cache filled from another worktree (`sccache.py`, not in this repository):

```
prime release: 381.8 CPU s, 257.2 s wall, 0 hits, 229 misses
prime bats: 153.3 CPU s, 103.8 s wall, 2 hits, 210 misses
new release: 269.9 CPU s, 308.7 s wall, 199 hits, 30 misses
new bats: 92.2 CPU s, 89.9 s wall, 199 hits, 13 misses
```

The two `prime` lines fill the cache, and the two `new` lines are what a task's first build costs with it.
So a builder with a full cache pays about 92 CPU seconds for the first build and not the 139 of the bound's first commit, and paid about 270 before.
Where the machine's store holds that build, neither is paid: see "What changed after the replays".
The bound is of a replay with no sccache and says nothing of these four, each of which is one run.

## Gap

A ratio is a measured run over its bound of 277.7 CPU seconds: 221.5 for five builds and 56.2 for twenty-one checks.

| Run | CPU s | Ratio | Above the bound |
| - | - | - | - |
| Before, two runs | 1,246.0 and 1,282.3 | 4.49 and 4.62 | 968.3 and 1,004.6 |
| After, the lowest of five | 294.6 | 1.06 | 16.9 |
| After, the median of five | 317.2 | 1.14 | 39.5 |
| After, the highest of five | 340.4 | 1.23 | 62.7 |

The bound takes its prices from the lowest run of each step, so the lowest replay sits near it by its making, and the median says more.

What the CPU seconds above the bound are made of (`gap.py`):

| Part | Before | After, lowest | After, median | After, highest |
| - | - | - | - | - |
| Checks made again though the bytes were the same | 88.4 and 90.2 (39 checks) | 10.1 (7) | 10.8 (7) | 11.0 (7) |
| Finding out that nothing changed, and what goes round a run | 64.0 and 64.8 | 6.6 | 6.8 | 6.8 |
| The price of the needed builds | 815.8 and 847.3 | 0.1 | 18.0 | 39.0 |
| The price of the needed checks | 0.1 and 2.3 | 0.1 | 4.0 | 5.8 |

- **Seven checks are made again on the same bytes, because no kept pass had their key.**
  Six are of `tests/command-guard.bats`, at commits 4 to 9: it names paths outside the checkout, so the key cannot hold all it might read, and it is checked every time and never kept.
  One is of `tests/team-assistant.bats` at commit 4: a file its text names had changed, one that shellcheck does not open.
  The key follows names, so it can take in more than shellcheck opens, and these seven are what that costs: about 4% of the bound.
  It can also miss a file, one that only a source command or trap in a spelling its patterns do not recognise names, which the header of `tests/shellcheck-passes` states as its limit; so this replay shows only that all twenty-one new inputs were checked and none was answered from a kept pass.
- **Finding out that nothing changed costs about 7 CPU seconds over the nine commits.**
  About 0.04 of it is each build that has nothing to do, and most of the rest is the scripts' list, the picks and their keys, about 0.7 a commit.
  Before, listing the scripts alone started a process for each file, and the same part cost 64.
- **The price of one run is the rest of the after side's gap, and here it is what runs of the same build and check differ by.**
  The same build of the same bytes cost 138.7 to 164.5 CPU seconds in five runs.
- **Before, the price is that of another profile.**
  The same five builds cost 1,037 to 1,069 CPU seconds with the release profile, 4.7 to 4.8 times the bound's.
  The bound's prices are the quick profile's, so the ratios before are the distance to this bound and not to one for release builds.
  At `317a42b69`, a release build that changes a library could also make the next build compile the three programs again; how much of these figures that is was not measured.

**What was tried to make one run cheaper.**
The last part of the gap is the price itself, which is not proved least.
Each idea was measured in the plan:

| Kind | Idea | Result |
| - | - | - |
| Compile for tests | No optimisation | Taken: 404 to 152 CPU s from nothing, 242 to between 11 and 13 after an edit of the most shared crate |
| Compile for tests | No debug information as well | No clear gain: 11.8 against 12.6 after that edit, 139 against 155 from nothing, and a backtrace would lose its lines |
| Compile for tests | The registry's crates optimised, the workspace's own not | Not taken: a start of `team` costs 1 to 3 ms less, an edit stays at 11, and from nothing it goes from 155 to 397, about 80,000 starts to pay for one such build |
| All Rust builds | A faster linker | Nothing to gain: LLD links already, 93 CPU s against the compiler's 4,183 in the live sample |
| Rust checks | Test programs with no debug information | Not taken: 126 to 100 CPU s after an edit, nothing from a first build (336 against 305), one run each, and the decision on target directories keeps line tables |
| Shellcheck | Several scripts in one process | No clear gain: 9.96 for two together, 10.40 apart |
| Shellcheck | 0.12.0 with the same checks | No clear gain: 14.4 against 14.7 over five scripts |
| Shellcheck | 0.12.0, analysing only the script and not its libraries | Not taken: 8.7 against 14.7, but it misses 1 of 16 planted mistakes |
| Shellcheck | A smaller shared library | `team.sh` is about three quarters of a script's price; T1030 replaces it |
| Tests | A cheaper sandbox | Nothing to gain: 0.05 s over ten tests |
| Tests | A cheaper start of a script | 22 ms a start, taken up by T1016 |
| Tests | Fewer ledger rules | 108 ms for all and 2.4 for none, T1016's and T1030's |
| Tests in CI | More files at once | No gain: the CPUs are full |
| Waiting for CI | One read of a cached GitHub answer | Not taken: 7.0 to 6.2 CPU s a test, about 600 a day, in a script T1030 replaces |
| Hooks | None new | 0.195 CPU s a call, T1016's |

None of these is said to be the least a build or a check could cost: they are what was tried.

## CI, before and after

Runner minutes are the time all jobs of a run hold a runner.
Clock minutes run from a run's creation to the end of `test`.
**Before** is the 76 successful runs among the last 100 of `ci.yml`, created between 2026-12-24 14:03 and 2026-12-25 08:51 UTC.
**After** is each run of this branch that had succeeded by 2026-12-27 13:15 UTC: 51939102210 (`858140136`, the quick build), 52025626159 (`63c446c54`, the reused passes), 52038020388 (`3a179727d`, the same with cheaper tests) and 52052879763 (`75f079c19`, the joined job).
Beside them is `dev`'s own run on `317a42b69`, 52038323914, which has none of this branch's changes.

Runner minutes by job:

| Job | 76 before, median [least to most] | 51939102210 | 52025626159 | 52038020388 | 52052879763 | `dev` |
| - | - | - | - | - | - | - |
| all | 177.2 [114.7 to 231.6] | 149.8 | 169.6 | 159.6 | 162.6 | 158.2 |
| `test-shards` | 135.8 [79.7 to 169.2] | 101.6 | 99.5 | 104.6 | 106.8 | 100.8 |
| `toolkits` | 22.0 [18.3 to 30.3] | 21.4 | 33.4 | 24.1 | 24.7 | 24.8 |
| `future-clock` | 6.7 [0.4 to 27.8] | 0.8 | 4.8 | 5.4 | 4.7 | 11.1 |
| `shellcheck` | 6.4 [5.2 to 8.6] | 7.4 | 8.8 | 6.4 | 5.8 | 5.9 |
| `rust` | 5.3 [0.3 to 23.8] | 15.4 | 19.0 | 15.1 | 17.5 | 12.4 |
| `teamd` | 2.6 [2.0 to 3.5] | 2.6 | 3.3 | 3.3 | none | 2.5 |
| `shard-plan` | 0.3 [0.2 to 0.4] | 0.2 | 0.3 | 0.3 | 2.8 | 0.4 |
| `data`, `zizmor` and `test` | 0.2, 0.1, 0.1 | within 0.1 | within 0.1 | within 0.1 | within 0.1 | within 0.1 |

**The fall from 177 to about 160 is not this branch's.**
It is in `test-shards`, and `dev`'s own run, which has none of this branch's changes, shows it too.

The clock, in minutes:

| Part | 76 before, median | 51939102210 | 52025626159 | 52038020388 | 52052879763 | `dev` |
| - | - | - | - | - | - | - |
| to the end of `test` | 101.4 [27.0 to 179.3] | 91.2 | 69.1 | 129.5 | 144.5 | 126.2 |
| of it, to the end of the first jobs | 26.6 | 34.4 | 17.9 | 35.3 | 29.2 | 36.0 |
| the last shard's wait for a runner | 34.4 | 18.0 | 23.5 | 45.6 | 78.3 | 58.8 |
| that shard's work | 29.0 | 26.9 | 19.1 | 32.7 | 33.0 | 20.9 |
| from there to the end of `test` | 4.9 | 12.0 | 8.6 | 15.8 | 4.0 | 10.5 |

**These clocks show nothing about the joined job.**
One of these five runs has it, and among the five the last shard's wait goes from 18 to 78 minutes, by what else GitHub's runners were given.
The clock with its waits is judged by the 76 past runs, each against itself: what each would have taken had its plan and its build been one job, by the waits it really had.
Which of the two runners the one job would have got is not known, so both are worked out.
On the build's, a run is 4.1 minutes sooner on average, over a minute sooner in 29 runs and later in 42 by at most 13 s.
On the plan's, it is 3.3 minutes sooner on average, over a minute sooner in 28 and later in 44 by at most 205 s.
No measurement after the change shows that the clock did not grow, since the branch's own runs are too few, and this proof does not claim one.

**The three conditions set for CI.**
The second failed.

1. *What the tests add is no more than what the join saves.*
   One job's set-up, checkout and clean-up was 6.7 s of a runner on average over the 76 runs (median 6, 4 to 12).
   `tests/shellcheck-passes.bats` took 17 s of file time on a runner at `3a179727d` and 16 s at `75f079c19`.
   Its tests have more cases since the rule was widened, and no runner's time of it with them is given here: the condition would fail if they added more than about 5 s.
   The three cases new in `tests/teamd-build.bats` and the one new in `tests/harness.bats` take 1.6 CPU s on the machine of the replays, less bats' own start, where that whole file takes 12.1, so about 2.2 s on a runner (medians of five runs of each case and three of the file).
   A shard runs four files at once, so a quarter of those 19.2 s, 4.8 s, is what they hold a runner for.
   The one case new in `tests/code-follow-cargo.bats` runs in `toolkits`, where it took 0.2 s in run 52114632991.
   The `shellcheck` job reads one more shell file, 0.4 CPU s.
   Together 5.4 s against 6.7 s.
   The other files this branch changes stay inside what one file differs by from run to run.
2. *The joined job's own work is at most 15 s longer than the `teamd` job's was.*
   **This failed, both ways it was judged.**
   The joined job's work was 161, 178 and 204 s in its first three runs (52052879763, 52098201635, 52101414978), a median of 178 s.
   The last two of those runs were on later commits and had not succeeded as a whole by then, so they are not in the tables above; the job itself passed in each.
   The `teamd` job's median in the 76 runs is 151 s (116 to 209), so the limit is 166 s, and the joined job is 12 s over it.

   The join was then judged a second way, against runs of the same hours, by a rule written here before its number was computed.
   The runs are all of `ci.yml`, on any branch but this one, whose `teamd` job started from 09:00 to 13:00 UTC on 2026-12-27 and passed, whatever became of the rest of the run.
   A job's work is all its steps but the runner's own set-up and clean-up, as above.
   The limit is the median of those jobs' work plus the same 15 s, and the joined job's 178 s is held against it.
   There are 27 such jobs, with a median of 158 s (119 to 205), so the limit is 173 s, and the joined job is 5 s over it.
   The first of its three readings, the lowest, is from before those hours.

   What follows explains the readings and is no third way to judge them: it was worked out after the second reading was seen.
   The steps other than the compile took 29, 29 and 25 s in the joined job, against a median of 15 s in the `teamd` jobs, so the join adds 10 to 14 s of steps.
   The compile, whose command the join leaves as it was, took 132, 149 and 179 s, against a median of 140 s (107 to 189) in those 27 jobs.
   One runner's compile differs from another's by more than the 15 s allowed, so three readings do not tell the join's cost from the runner's.

   The join is kept with the condition failed, by a decision of the task's coordinator and not by this measurement: the plan had accepted that a run's shards may start up to 205 s later, for 3 to 4 minutes sooner on average.
3. *Once this branch is merged, no other job's work is longer for a change of it.*
   The joined job aside, and the `teamd` job it takes the place of, three medians are more than a second above the 76 runs': `toolkits`, `rust`, and `shellcheck` in the first two runs, 442 and 522 s against 379.5, which then fell to 381 and 341.
   `toolkits` runs one new case of this branch for every later run too, in `tests/code-follow-cargo.bats`, the 0.2 s of the first condition; `dev`'s own run, without it, took 24.8 minutes against 21.4 to 33.4 here.
   `rust` runs its whole check when a Rust file or `Cargo.toml` changed, which this branch does, and the 15 runs started by hand have a median of 997 s for the same reason against 901 to 1,136 here.
   `future-clock` runs the test files a pull request changes a second time, so here it runs the new file too, 14 to 24 s.
   What `rust` and `future-clock` add is what CI does for the files a pull request changes, so they are costs of this branch's own runs and not of later ones.

## The day's total and a session's, estimates

Every figure here is an estimate: a count from a day's real runs times a measured price.
One branch may not be typical, so they stand beside the replay and not in it.

| What | Before | After | From |
| - | - | - | - |
| All builder sessions, a day | about 152,000 CPU s | about 135,000 to 137,500 CPU s | 132,463 s of commands from 2026-12-24 09:16 to 2026-12-25 10:27 UTC and 19,103 s of shellcheck runs in scopes of their own on 2026-12-24 |
| Of it, shellcheck's repeats | about 10,000 CPU s | 0 to about 1,200 CPU s | 54% of the CPU time of 75 real runs repeated an earlier check |
| Of it, the build before the tests | about 7,400 CPU s | about 340 to 1,850 CPU s | 5.6% of the commands' CPU time in the live sample below |
| A builder's session | about 2,050 CPU s | about 1,820 to 1,860 CPU s | 74 sessions ended on 2026-12-24 |

The lower figure after is the plan's: no repeat is left, and each build is the quick one after an edit of the most shared crate, 11 CPU seconds in place of 242.
The higher one takes what the replay left instead: about 12% of the repeats' cost, and 21 to 25% of the builds', which there start from nothing.
So the day falls by 9 to 11%, itself uncertain by about 5% of the day.
Other days were 144,970 CPU s (2026-12-22) and 206,089 (2026-12-23), without the scopes.

**How much of a builder the replay covers.**
Over 100 minutes of live sessions on 2026-12-25, 09:12 to 10:53 UTC and 16,293 CPU s, shellcheck was 13.5% and this build 5.6%, the build's share coming from four sessions only.
The rest, four fifths, is tests, other Rust work and hooks, which this branch does not touch.

**What could take some of it back.**
The test programs start slower without optimisation: `team --help` costs 4.4 ms against 2.2, and `team project --list` 8.7 against 3.4.
If tests were 3% slower for it, that would be about 600 CPU s a day.
The replay's first build costs at least 206 CPU seconds less than before (371.1 against 164.5), which is what about 39,000 starts of `team project --list` add, or 94,000 of `team --help`.

## What changed after the replays

The replays ran at `75f079c19`.

**The rule for shellcheck's passes.**
A review found forms of `source` and `.` that shellcheck follows and the rule of `75f079c19` missed.
The rule now reads those forms, and a script with a source command or trap that it cannot read to its end, or that follows a file with one, is always checked.
A source command or trap in a spelling its patterns do not recognise is still missed, as the header of `tests/shellcheck-passes` says.
The new rule also lets a check be picked and not reused where the old rule gave a pass, so it moves the figures of the checks, and these alone were measured again: the replayed side after against the same with only `tests/shellcheck-passes` replaced by that of `4e4ff066e`, one right after the other at each commit, in two rounds, the side that goes first changing at each commit and each round.
Four rounds were asked of the script, and it was stopped after two, which was settled before the second began, since the run holds the machine's lock for heavy work and was slow by the clock.

CPU seconds of the nine checks, the replayed rule and then the new one:

| Commit | Round 1: replayed, new | Round 2: replayed, new |
| - | - | - |
| 1 | 2.38 and 2.42 | 2.22 and 2.56 |
| 2 | 9.79 and 9.83 | 9.49 and 9.42 |
| 3 | 18.42 and 19.92 | 16.57 and 18.27 |
| 4 | 22.30 and 24.20 | 22.02 and 22.94 |
| 5 | 18.14 and 19.30 | 16.51 and 18.31 |
| 6 | 11.06 and 12.69 | 11.21 and 12.08 |
| 7 | 2.93 and 4.07 | 2.67 and 3.77 |
| 8 | 2.65 and 3.85 | 2.68 and 3.90 |
| 9 | 2.63 and 3.88 | 2.43 and 3.88 |
| All | 90.29 and 100.16 | 85.82 and 95.12 |

So the new rule costs 9.9 and 9.3 CPU seconds more over the nine checks, 11%.
In both rounds the replayed rule picked 60 scripts, reused 32 passes and ran 28 checks, and the new one picked 67, reused 32 and ran 35.
The seven more are `tests/team-thread-interview.bats` at commits 3 to 9, a file whose test data holds words the rule cannot tell from a source command, so it is picked and never kept.
None of the seven was needed: by the access times, `shellcheck` opens only the script itself and `.shellcheckrc` for it, and at each of these commits both are byte for byte those of `<dev>`, so the bound, which is over the 60 picks both sides share, leaves them out.
Added to the replays' totals, which is a sum of two measurements and not a run, the median would go from 317.2 to about 327 CPU seconds and its ratio from 1.14 to about 1.18, and the highest from 340.4 to about 350, 1.26.
The checks here cost more than in the replays under the replayed rule too, 86 to 90 against 72 to 79, on a machine with other work, so only the differences are used.
In the day's estimate the repeats left would be about 23% and not 12%, so its higher figure for them would be about 2,300 CPU seconds a day in place of 1,200, and the day would still fall by about 9 to 11%.
The builds were not measured again, since no build reads this rule, and every other figure in this proof stays that of the replayed rule.
The bound does not move: it counts the different inputs, by the files shellcheck opened, of the 60 picks both sides share.

**What `dev` brought.**
This branch has since merged `990c7e6fb`, which changes `bin/lib/teamd.sh`: a linked worktree whose build is missing or out of date takes a copy of the main checkout's release build instead, when this machine's store holds one made of the very same sources, compiler and settings.
Where the store has none, a bats run builds with the `bats` profile as measured here, and only a release build fills the store.
No replay was run on the merged code, and the figures above stay those of the two commits they name.
It has also merged `2133eaa72`, which changes no file this proof covers and nothing under `.github`, `552024180`, `2b46054bf`, `896632822` and `4698e6ec0`; a merge after these is not listed here.
`2b46054bf` and `896632822` change neither, and `552024180` changes under `.github` only the time limit of the toolkits job, from 35 to 70 minutes, and three of the covered files, none in a way that moves a figure of one side alone: `bin/lib/teamd.sh` finds its checkout without starting a process when the library sources it, `tests/run` leaves one more directory of installed packages out of a list and words its header anew, and `tests/helpers/common.bash` gains helpers for other tests.
`4698e6ec0` changes three of the covered files, again on both sides alike: `tests/run` gains a form that runs the crates' tests alone, `tests/helpers/common.bash` gains one more answer of a test server, and `Cargo.toml` takes one more dependency, `pulldown-cmark`, which all three programs then compile, under either profile; under `.github` it has CI run the crates' tests on a trial commit that reaches no Rust path.

- **In the replay nothing could be taken.**
  The store holds builds of the main checkout's own `dev`, and a replay's sources are older commits with other files laid over them.
  A build that would start first computes the store's key, about 0.06 CPU seconds (six runs on the merged code: 0.056 to 0.070), so five builds would cost about 0.3 CPU seconds more on either side.
- **A task's first build is often no build now, before and after alike.**
  A new worktree at `990c7e6fb` took the stored build for 0.22 CPU seconds and 0.45 s of wall time, in one run, against the 92 and 270 of "A first build with sccache".
  The store gives three finished programs and none of cargo's own output, so the first edit of a crate there should still pay that first build, 92 or 270; this follows from what is copied and was not timed.
  So a task that edits no Rust, on a `dev` the main checkout has built, now gains nothing from the quick build.
- **The day's estimate is therefore too high for the builds.**
  Their 7,400 CPU seconds a day before were counted when no worktree could take one, and how many of them were first builds of a task with no Rust edit was not counted.
  What this branch saves on builds, about 5,550 to 7,060 CPU seconds a day by the table, is the most it can save by that count; what it saves on shellcheck is not touched.

## Scripts

These make the two histories, the replays and the list of files each check opens.
`analyse.py`, `gap.py` and `paired-table.py`, which turn their output into the tables above, `opens-count.py`, which counts the inputs `opens.py` saw, `one-opens.py`, which does as `opens.py` for one script, `paired.py`, which times each side with the steps of `replay.py`, `paired-rule.py`, `rule.sh` and `paired-rule-table.py`, which do so for the replayed rule and the new one, `sccache.py` and the scripts that read CI's times are not in this repository, but kept with the task's records.

`setup.sh`:

```sh
#!/usr/bin/env bash
# setup.sh <repository> <place>: a scratch clone at <place>/repo with the replay's two histories.
# refs/replay/<before|after>/<n> is commit n of the replay with the files under test laid over it,
# refs/replay/<before|after>/dev the dev it is compared with, laid over alike.
set -euo pipefail
src=$1 place=$2
export GIT_AUTHOR_NAME=replay GIT_AUTHOR_EMAIL=replay@example.invalid GIT_AUTHOR_DATE='2026-12-27T00:00:00Z'
export GIT_COMMITTER_NAME=replay GIT_COMMITTER_EMAIL=replay@example.invalid GIT_COMMITTER_DATE='2026-12-27T00:00:00Z'
OLD=317a42b6980c83ba96cf7676fec488ba13325070
NEW=${NEW:?the head under test, a full commit id}
MERGE=69cdd291e
common=(tests/run bin/lib/shell-files.sh bin/lib/teamd.sh tests/helpers/common.bash)
mkdir -p "$place/bin"
[[ -d $place/repo ]] || git clone --quiet --no-checkout "$src" "$place/repo"
cd "$place/repo"
git fetch --quiet "$src" "$NEW" "$OLD"
git show "$NEW:Cargo.toml" | sed -n '/^# The programs a bats run in a linked/,/^debug = /p' >"$place/profile"
grep -qx '\[profile.bats\]' "$place/profile"

# <variant> <commit>: the id of the commit's tree with the variant's files laid over it.
laid_tree() {
  local rev=$OLD files=("${common[@]}") f mode id
  if [[ $1 == after ]]; then rev=$NEW files+=(tests/shellcheck-passes); fi
  export GIT_INDEX_FILE=$place/index
  git read-tree "$2"
  for f in "${files[@]}"; do
    read -r mode _ id _ < <(git ls-tree "$rev" -- "$f")
    git update-index --add --cacheinfo "$mode,$id,$f"
  done
  if [[ $1 == after ]]; then
    id=$({ git show "$2:Cargo.toml"; echo; cat "$place/profile"; } | git hash-object -w --stdin)
    git update-index --cacheinfo "100644,$id,Cargo.toml"
  fi
  git write-tree
  unset GIT_INDEX_FILE
}
# <variant> <commit> <parent>...
laid_commit() {
  local tree parents=() p
  tree=$(laid_tree "$1" "$2")
  for p in "${@:3}"; do parents+=(-p "$p"); done
  git commit-tree "$tree" "${parents[@]}" -m "replay $1 $2"
}
mapfile -t own < <(git rev-list --first-parent --reverse "$MERGE^1..$MERGE^2")
[[ ${#own[@]} -eq 9 ]]
for v in before after; do
  last='' prev=''
  declare -A base=()
  n=0
  for c in "${own[@]}"; do
    n=$((n + 1))
    d=$(git merge-base "$c" "$MERGE^1")
    parents=()
    [[ -z $prev ]] || parents=("$prev")
    if [[ -z ${base[$d]:-} ]]; then
      last=$(laid_commit "$v" "$d" ${last:+"$last"})
      base[$d]=$last
      parents+=("$last")
    fi
    prev=$(laid_commit "$v" "$c" "${parents[@]}")
    git update-ref "refs/replay/$v/$n" "$prev"
    printf '%s %s %s %s\n' "$v" "$n" "$c" "$prev"
  done
  git update-ref "refs/replay/$v/dev" "$(laid_commit "$v" "$(git rev-parse "$MERGE^1")" "$last")"
  unset base
done
```

`tools.sh`:

```sh
#!/usr/bin/env bash
# tools.sh <place>: the timing wrapper as <place>/bin/cargo and <place>/bin/shellcheck.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mkdir -p "$1/bin"
for t in cargo shellcheck; do
  cc -O2 -Wall -DTOOL="\"$t\"" -DREAL="\"$(command -v "$t")\"" -o "$1/bin/$t" "$here/timed.c"
done
```

`timed.c`:

```c
/* Runs the real tool (REAL, its path) with this program's arguments and appends one line to
   $REPLAY_LOG: tool, CPU seconds (user and system, with the children it waited for), wall seconds,
   exit status, last argument. */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
int main(int argc, char **argv) {
  struct timespec a, b;
  struct rusage u;
  int st;
  char line[4096];
  clock_gettime(CLOCK_MONOTONIC, &a);
  pid_t p = fork();
  if (p == 0) { argv[0] = REAL; execv(REAL, argv); _exit(127); }
  while (wait4(p, &st, 0, &u) < 0) {}
  clock_gettime(CLOCK_MONOTONIC, &b);
  double cpu = u.ru_utime.tv_sec + u.ru_stime.tv_sec + (u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6;
  int rc = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
  const char *log = getenv("REPLAY_LOG");
  if (log) {
    int fd = open(log, O_WRONLY | O_CREAT | O_APPEND, 0644);
    int n = snprintf(line, sizeof line, "%s\t%.4f\t%.4f\t%d\t%s\n", TOOL, cpu,
                     (b.tv_sec - a.tv_sec) + (b.tv_nsec - a.tv_nsec) / 1e9, rc, argv[argc - 1]);
    if (fd >= 0) { if (write(fd, line, n) < 0) {} close(fd); }
  }
  return rc;
}
```

`picks.sh`:

```sh
#!/usr/bin/env bash
# picks.sh <place> <variant>: the scripts tests/run shellcheck --changed <dev> picks at each commit.
set -euo pipefail
wt=$1/picks-$2
[[ -d $wt ]] || git -C "$1/repo" worktree add --quiet --detach "$wt" "refs/replay/$2/1"
base=$(git -C "$wt" rev-parse "refs/replay/$2/dev")
for n in 1 2 3 4 5 6 7 8 9; do
  git -C "$wt" checkout --quiet --detach "refs/replay/$2/$n"
  (cd "$wt" && tests/run shellcheck --changed "$base" --list) | sed "s/^/$n /"
done >"$1/picks-$2.txt" 2>"$1/picks-$2.err"
```

`all.sh`:

```sh
#!/usr/bin/env bash
# all.sh <place> <run>...: the named replays (before-1, after-2, ...), one after the other.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
for r in "${@:2}"; do "$here/replay.py" "$1" "${r%-*}" "$r"; done
```

`replay.py`:

```python
#!/usr/bin/env python3
"""replay.py <place> <before|after> <run name> [<last commit>]: one replay in a new linked worktree
with empty stores. At each commit: check it out, make the test programs current (build.sh), run
tests/run shellcheck --changed <dev>. Writes <place>/runs/<run name>/: steps.jsonl, a line a step
with its CPU (user and system, its children included) and wall seconds; tools.tsv, a line for each
cargo and shellcheck run; check-<n>.txt and build-<n>.txt, what each step printed."""
import json, os, resource, subprocess, sys, time

place, variant, name = sys.argv[1:4]
last = int(sys.argv[4]) if len(sys.argv) > 4 else 9
here = os.path.dirname(os.path.abspath(__file__))
if not os.environ.get("TEAM_HEAVY_HELD"):
    sys.exit("run this under bin/team-heavy run, so nothing heavy runs beside it")
out, wt = f"{place}/runs/{name}", f"{place}/wt-{name}"
os.makedirs(out)
for d in ("cache", "tmp"):
    os.makedirs(f"{out}/{d}")
env = {k: v for k, v in os.environ.items() if k not in ("CI", "TEAM_TEAMD", "TEAM_CLI", "TEAM_DOOR_DISCORD", "CARGO_TARGET_DIR", "SHELLCHECK_OPTS")}
# team.sh puts the tool directories first on PATH, and TEAM_PATH_FIRST before them.
env |= {"TEAM_PATH_FIRST": f"{place}/bin", "PATH": f"{place}/bin:{env['PATH']}", "XDG_CACHE_HOME": f"{out}/cache", "RUSTC_WRAPPER": "", "TEAM_JOBS": "2",
        "CARGO_BUILD_JOBS": "2", "CARGO_NET_OFFLINE": "true", "REPLAY_TMP": f"{out}/tmp", "REPLAY_LOG": f"{out}/tools.tsv"}
git = lambda *a, d=wt: subprocess.run(["git", "-C", d, *a], check=True, capture_output=True, text=True).stdout.strip()
git("worktree", "add", "--quiet", "--detach", wt, f"refs/replay/{variant}/1", d=f"{place}/repo")
dev = git("rev-parse", f"refs/replay/{variant}/dev")


def step(n, kind, cmd):
    with open(f"{out}/tools.tsv", "a") as f:
        f.write(f"# {n} {kind}\n")
    with open(f"{out}/{kind}-{n}.txt", "w") as f:
        a, t = resource.getrusage(resource.RUSAGE_CHILDREN), time.monotonic()
        rc = subprocess.run(cmd, cwd=wt, env=env, stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL).returncode
        w, b = time.monotonic() - t, resource.getrusage(resource.RUSAGE_CHILDREN)
    cpu = b.ru_utime + b.ru_stime - a.ru_utime - a.ru_stime
    with open(f"{out}/steps.jsonl", "a") as f:
        f.write(json.dumps({"n": n, "kind": kind, "cpu": round(cpu, 3), "wall": round(w, 3), "rc": rc}) + "\n")


for n in range(1, last + 1):
    git("checkout", "--quiet", "--detach", f"refs/replay/{variant}/{n}")
    step(n, "build", [f"{here}/build.sh", wt])
    step(n, "check", ["tests/run", "shellcheck", "--changed", dev])
```

`build.sh`:

```sh
#!/usr/bin/env bash
# build.sh <checkout>: makes the three test programs current as a bats run there does, through the
# checkout's own prebuilt_for_tests (tests/helpers/common.bash), and prints their paths.
set -euo pipefail
RUN_CHECKOUT=$1 RUN_HOME=$HOME
BATS_RUN_TMPDIR=$(mktemp -d "$REPLAY_TMP/bats.XXXXXX")
unset TEAM_TEAMD TEAM_CLI TEAM_DOOR_DISCORD
eval "$(sed -n '/^prebuilt_for_tests() {/,/^}/p' "$RUN_CHECKOUT/tests/helpers/common.bash")"
prebuilt_for_tests teamd TEAM_TEAMD teamd_path
prebuilt_for_tests team TEAM_CLI team_cli_path
prebuilt_for_tests door-discord TEAM_DOOR_DISCORD door_discord_path
```

`opens.py`:

```python
#!/usr/bin/env python3
"""opens.py <place> [<first commit>] [<last commit>]: which files shellcheck -x really opens for each
picked script, at each commit, found by access times: every tracked file's is set to 1970, one
shellcheck runs, and the files whose access time moved were opened (the disk is mounted relatime, so
the first read of such a file always moves it). Writes <place>/opens.jsonl, a line a pick: the
commit, the script, its files and the sha256 of all their paths and bytes. The settings file is one
of them, and a pick whose script or settings file does not show as opened stops the run."""
import hashlib, json, os, subprocess, sys

place = sys.argv[1]
first, last = (int(sys.argv[2]) if len(sys.argv) > 2 else 1), (int(sys.argv[3]) if len(sys.argv) > 3 else 9)
if not os.environ.get("TEAM_HEAVY_HELD"):
    sys.exit("run this under bin/team-heavy run, so nothing heavy runs beside it")
wt = f"{place}/wt-opens-{first}"
git = lambda *a, d=wt: subprocess.run(["git", "-C", d, *a], check=True, capture_output=True, text=True).stdout
git("worktree", "add", "--quiet", "--detach", wt, f"refs/replay/after/{first}", d=f"{place}/repo")
picks = [l.split() for l in open(f"{place}/picks-after.txt")]
for n in range(first, last + 1):
    git("checkout", "--quiet", "--detach", f"refs/replay/after/{n}")
    files = [f for f in git("ls-files", "-z").split("\0") if f and os.path.isfile(f"{wt}/{f}") and not os.path.islink(f"{wt}/{f}")]
    for m, script in picks:
        if int(m) != n:
            continue
        for f in files:
            os.utime(f"{wt}/{f}", ns=(0, os.stat(f"{wt}/{f}").st_mtime_ns))
        rc = subprocess.run(["shellcheck", "-x", script], cwd=wt, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL).returncode
        seen = sorted(f for f in files if os.stat(f"{wt}/{f}").st_atime_ns != 0)
        if script not in seen or ".shellcheckrc" not in seen:
            sys.exit(f"{n} {script}: opened {seen}, without the script or the settings file")
        h = hashlib.sha256()
        for f in seen:
            h.update(f.encode() + b"\0" + hashlib.sha256(open(f"{wt}/{f}", "rb").read()).digest())
        with open(f"{place}/opens.jsonl", "a") as o:
            o.write(json.dumps({"n": n, "script": script, "rc": rc, "files": seen, "sha": h.hexdigest()}) + "\n")
```
