---
kind: proof
covers: [.github/workflows/ci.yml, tests/ci-base, tests/run, tests/shards, tests/toolkit-inward]
task: T1128
verified: 2026-12-30
---

# By the model's prices, landing the 39 merges of a fixed list takes at least 5,588 runner minutes of CI, 143 a merge

## Metric

GitHub runner minutes for one merge into `dev`: the minutes the jobs of `ci.yml` hold a runner, over every run of a fixed list, divided by the merges in the list.

The list is the 348 runs of `ci.yml` created from 2026-12-24 00:00 UTC that had ended when they were read on 2026-12-26 at 20:13 UTC.
147 are on pull requests, 155 on builders' branches and 46 on the merge queue's trial commits, of which 39 landed.
Runs that failed or were cancelled are in it.
It was fixed before anything was built.

**Before** is every one of those runs with the whole suite, which is what CI ran then; only `rust`, on pull requests and trial commits, and `future-clock` already went by what a change touches.
**After** is the same runs with what this branch's `tests/run` picks for each.

The planner's lists and scripts are in the team home at `tasks/T1128/scratch/work/`, and this proof's, with copies of those lists, at `tasks/T1128/scratch/work/proof/`.
In that second directory the metric is one line, `python3 measure.py`, once `R` in `port.py` names a checkout of this branch.

This is a proof about minutes.
It does not show that the rule picks every test that could fail; the merge queue's trial commit runs every bats file and toolkit test because no such proof exists.

## Model

- A run costs the sum of the prices of the checks it does.
- A bats file's price is its seconds in one passed run of the merge queue (51960800406), divided by 4, since a runner runs four files at once.
  The seconds are those `tests/shards update` wrote, which scales them to that run's middle job speed.
  A file with no timing there counts 20 seconds before and after, and nothing in the bound; 13 files of the priced trees have none, five of them in branch and pull request runs.
  A shard's own set-up is in no price, before or after.
- Each other job's price is its middle time over the list's passed jobs of the same event, so a job whose work differs by event is priced by its event.
  `rust` on a pull request has two prices, 4.82 minutes with a Rust path changed and 0.37 without.
  A branch's `rust` job costs 16.30 before, when it checked the whole workspace, and one of those two after, when it does a pull request's work.
- A `toolkits` job without the inward tests costs 12.3 minutes, measured on GitHub in run 52679502622 on this change's own workflow.
  That is 0.5 of a whole one, where the plan had assumed 0.3.
  That run skipped the step `Follow the code checkout with the real cargo`, which `ci.yml` also runs where a run's picked bats files hold `tests/code-follow-cargo.bats`.
  So after adds the step's middle time to the 12.3 for each such run, 2.25 minutes on a pull request and 2.45 on a branch; a whole job's price holds the step already.
- Before and after use this one price list, and every run is priced as though it ran to its end.
  The list's jobs really held their runners for 51,042 minutes, less than the 52,613 priced for before; cancelled runs, which stopped early, are one reason.
- A trial commit's `rust` job has one price, 15.53, whether or not the commit reaches a Rust path.
- `future-clock` is priced as one job a run, before and after alike; of the 314 runs that reached it, one had three shards and one had four.
- Each merge has a trial commit of its own that must pass the required checks.
  The ruleset of `dev` groups the queue's entries by `ALLGREEN`, which asks it of every commit of a group and not only of the last.
- A trial commit is a tree that no run has tested, and no check is taken over from another tree.
- The bound never counts waiting for a runner, a job's set-up or what GitHub adds as needed.

The step that runs the Rust crates' tests on a trial commit that reaches no Rust path came to `dev` after the list was read, so it has no price here.
The record promises those tests on such a commit, so leaving the step out only makes the bound lower.
It is left out of after too, which is lower by the step's minutes, and before has none of it, since CI did not run it then.

## Bound

Take any plan that keeps two promises: each merge has its own trial commit, and that commit is checked by every bats file, every toolkit test, shellcheck on every script and the lease's whole specification, by the Rust workspace's checks when it reaches a Rust path, and by the tests of the bats files it changes once more under the clock a year ahead, but for those tagged `wall-clock`.
[The decision record](../adr/2026-12-30-ci-runs-what-a-change-reaches-and-the-merge-queue-runs-the-whole-suite.md) makes the promises, but for the last of these checks, which `ci.yml` states in its header and at its `future-clock` job.

The model lets no check be taken over from another tree, so the work of one trial commit serves one merge.
39 merges therefore need 39 trial commits, each with all of its checks, whatever runs on branches and pull requests.
A plan that ran nothing at all on branches and pull requests, and lost no trial commit, would still pay this:

| What the promises ask of a trial commit | Minutes each | Trial commits | Minutes |
| - | - | - | - |
| Its bats files | 100.3 on average | 39 | 3,911 |
| Every toolkit test | 18.24 | 39 | 711 |
| The lease's whole specification | 11.30 | 39 | 441 |
| shellcheck on every script | 6.37 | 39 | 249 |
| Its changed bats files again, a year ahead | 4.1 on average | 39 | 160 |
| The Rust workspace's checks | 4.02 | 29 that reach a Rust path | 116 |
| **All** | **143.3 on average** | | **5,588** |

The sum is 5,588.1 minutes, or 143.3 a merge, and the title rounds both down.
The bats files are those in each trial commit's own tree, at the price list's prices.
The toolkit tests are the job's step `Run tests/run toolkits`, and the other prices too are the middle times of the working steps alone, with no set-up.
Where the price list cannot say how much of a check is needed, the bound counts nothing: a file with no timing, and in the clock's row the whole of a changed file that holds a `wall-clock` test, which is 13 of the 177.
Other work of a trial commit, which the promises do not name, is not counted either, such as the code follow's test with the real cargo, `data`, `zizmor`, the build of the test programs, the comment width check and the steps with a real browser and the compile server.
So, at the model's prices, the bound may be lower than it could be, and is not higher.

No timing of the change enters the argument.
At these prices the bound would fall only with a promise: a queue that tests only the last commit of a group, a trial commit that skips tests, or a check taken over from an equal tree.

## Measurement

What each run would pick was asked of this branch's own `tests/run` and `tests/toolkit-inward`, laid over that run's tree, for 83 of the 302 runs on branches and pull requests.
Those are the first 25 pull request heads and the first 25 branch heads of the list, and every run of the list with a failed bats file.
The laid files are in the compared base too, so they are no part of a run's change; where a run had itself changed one, it stays changed.
For the other 219, `port.py`, a port of the rule, gives the bats files, and `shellcheck` takes the average share of the scripts that the asked runs of the same event had.
Whether a run's `toolkits` job runs the inward tests, and whether it reaches a Rust path, `measure.py` reads from the changed paths for all 302; for Rust it holds the 83 to the shell's answer.

The commands, from `tasks/T1128/scratch/work/proof/`, with a checkout of this branch and a scratch clone of it (`git clone --shared --no-checkout`):

```bash
python3 trees.py <clone>                                      # each run's base and tree, to trees.tsv
./ask-shell <checkout> <clone> "$PWD/ask/out" "$PWD/ask/part-1.tsv"   # and part-2 to part-7; every path absolute
python3 readtrees.py <clone>                                  # what each tree's library reads, for the port
python3 measure.py
python3 cmp50.py
python3 whys.py
python3 clock.py
python3 review.py
python3 counts.py
```

`python3 measure.py` printed:

```text
prices, minutes (pull request, branch, queue):
  toolkits      24.61  23.95  22.39
  shellcheck     6.41   6.45   6.49
  rust           4.67  16.30  15.53
  teamd          2.62   2.60   2.64
  shard-plan     0.28   0.28   0.30
  future-clock   6.68   6.18   8.72
  data           0.18   0.18   0.18
  zizmor         0.12   0.12   0.12
  test           0.05   0.05   0.05
  the whole of the 247 timed bats files 100.6; toolkits without the inward tests 12.3
  the code follow's step in a passed toolkits job: pull_request 2.25 (n 130), workflow_dispatch 2.45 (n 110), merge_group 2.23 (n 44)
  rust on a pull request: 4.82 with a Rust path (n 106), 0.37 without (n 35)

the port against the shell, on the 83 runs asked:
  the same files on 69; 67 pick every file; minutes by the shell 7916.1, by the port 7916.0 (-0.00%)
  picked by the port alone 31 [('tests/team-queue-notes.bats', 9), ('tests/gate-rules.bats', 6), ('tests/assistant-stop.bats', 5), ('tests/ledger-read.bats', 5), ('tests/test-router.bats', 3)] 
  picked by the shell alone 9 [('tests/codegraph-sync.bats', 5), ('tests/team-janitor-tmp.bats', 3), ('tests/team-merge.bats', 1)]
  scripts shellcheck checks: {'pull_request': '21% of 230', 'workflow_dispatch': '26% of 230'}

302 branch and pull request runs, 46 trial commits, 39 landed; files with no timing counted at 20 s: 5
runs that pick every bats file: {'pull_request': '93 of 147', 'workflow_dispatch': '131 of 155'}
toolkits jobs after, pull_request: {'neither': 23, "no inward tests, with the code follow's step": 71, 'whole, by a toolkit path': 53}
toolkits jobs after, workflow_dispatch: {'neither': 5, "no inward tests, with the code follow's step": 114, 'whole, by a toolkit path': 36}
minutes              bats   toolkits shellcheck       rust      other        all
before pull_req      14755       3617        942        553       1459      21327
before workflow      15378       3712       1000       2527       1460      24076
before merge_gr       4615       1030        299        715        552       7210
after  pull_req      12360       2620        201        553       1459      17193
after  workflow      14819       2605        259        703       1460      19847
after  merge_gr       4615       1030        299        715        552       7210
before 52613, 1349 a merge; after 44250, 1135 a merge; saved 15.9%

the bound's prices: {'toolkits': 18.24, 'shellcheck': 6.37, 'lease': 11.3} the workspace's checks 4.02
the bound's parts: {'toolkits': 711, 'shellcheck': 249, 'lease': 441, 'bats': 3911, 'workspace': 116, 'clock': 160} of 29 with a Rust path
the clock part: 177 changed bats files, 13 of them left out for a wall-clock tag
bound 5588.1, 143.3 a merge; before is 9.42 times it, after 7.92 times
the gap after, 38662 minutes:
      524   0.09 of the bound  landed trial commits: what their prices hold beyond the bound
     1098   0.20 of the bound  the 7 trial commits that did not land
     8197   1.47 of the bound  branches and pull requests: the changed files' own bats files
    18982   3.40 of the bound  branches and pull requests: the bats files the rule picks beyond them
     9861   1.76 of the bound  branches and pull requests: every other job

the failed bats files of the list:
  outside 51952515682 workflow_dispatch tests/team-op-approve.bats in the run's tree asked of the shell
  47 files: {'pull_request inside': 12, 'workflow_dispatch outside': 1, 'workflow_dispatch inside': 34} in 36 runs, 36 of them asked of the shell
```

On the 50 heads alone, `python3 cmp50.py` printed:

```text
50 heads {'pull_request': 25, 'workflow_dispatch': 25} the same files on 43 every file on 43
minutes by the shell 4850.1, by the port 4847.8 (-0.05%); by the port alone 14, by the shell alone 9 files
```

So the port and the shell differ by 0.05% of the minutes on those 50 and by less than 0.01% on all 83, where picks too many and too few cancel out.
The port differs in single files, both ways, on 14 of the 83 runs, and never on whether a run picks every file.
The 67 that pick every file are easy for it: of the other 16 it gives the shell's exact files on two.
Of the 219 runs it answers alone, 62 do not pick every file.

67 of the 83 pick every bats file.
`python3 whys.py` holds each of them to a path of the run's own change that reaches every file, such as a Rust source the test programs are built from, or `bin/lib/team.sh`.
A laid file is the only such path in one run (51729349897), which had itself changed it, so the laying is the reason for none.

`python3 counts.py` gives the counts in this document that the other scripts do not print:

```text
348 runs {'workflow_dispatch': 155, 'pull_request': 147, 'merge_group': 46} ended as {'success': 245, 'cancelled': 85, 'failure': 18}
4285 jobs that ran, every attempt, held runners 51042 minutes, 1309 a merge
future-clock: 314 runs, by the most shards in one attempt {1: 312, 3: 1, 4: 1}
run 51952515682 workflow_dispatch changed crates/door-discord/tests/jobs.rs crates/teamd/tests/zone.rs tests/repo.bats tests/team-doctor-services.bats tests/team-doctor-tools.bats
its parent is the head of run 51929685428: True merge_group success
files with no timing: 13 in all the priced trees, 5 in branch and pull request runs
```

### The clock

The clock stands beside the bound as measured, and nothing about it is proved.
`python3 clock.py` printed:

```text
measured, middle minutes from creation:
  pull_request       n 108  test 82.3  last required check 82.3  last job 82.3
  workflow_dispatch  n  93  test 57.4  last required check 57.4  last job 57.4
  merge_group        n  39  test 67.6  last required check 67.6  last job 67.6
  the last required check was {'test': 238, 'toolkits': 2}
replayed on 19 runners, middle minutes to the last job:
  before  pull_request 91  workflow_dispatch 59  merge_group 69  mean wait of a job 16.6
  after   pull_request 48  workflow_dispatch 42  merge_group 42  mean wait of a job 5.0
```

The first part is what the list's runs that passed at their first attempt took, from creation to the end of `test`, of the last required check in `ci.yml` and of the last job.
The second part is a model and not a measurement: it replays the organization's jobs on 19 runners, with each job of a branch or a pull request scaled to what the rule picks.
Its before and after compare with each other, and not with the first part.

`agent-review`, the reviewer's required check, is outside `ci.yml` and in none of these numbers.
`python3 review.py` printed:

```text
28 merged pull requests, 28 heads with both checks; agent-review ended after test on 28; middle 9.6 minutes later, from 3.6 to 136.6
```

### The failed files

47 bats files failed in the list's runs on branches and pull requests, in 36 runs, and the shell was asked for every one of those runs.
The rule picks 46 of the 47.

The one outside is `tests/team-op-approve.bats` in run 51952515682.
That run's change was two Rust tests and three other bats files.
It touched neither that test nor `bin/team-op-approve`, and the commit it was built on had passed every shard as a trial commit (run 51929685428).
So nothing in the change explains the failure, which is taken for chance, and a rule on what a change reaches could not name the file.

An earlier count, of 25 November to 8 December and with the rule as it was then, found 6 of 101 failed files outside.
One of those failed by chance, and nobody has explained the other five.

Both counts are evidence for the rule and no proof of it.

## Gap

By the same prices CI took 52,613 minutes for the 39 merges before this change, 9.42 times the bound, and takes 44,250 after it, 7.92 times.
That is 1,349 minutes a merge before and 1,135 after, 15.9% less.
The 38,662 minutes above the bound are:

| What it is made of | Minutes | Times the bound |
| - | - | - |
| Trial commits that landed: set-up, what the bound leaves out, and `rust` at its one price | 524 | 0.09 |
| The 7 trial commits that did not land | 1,098 | 0.20 |
| Branches and pull requests: the changed files' own bats files | 8,197 | 1.47 |
| Branches and pull requests: the bats files the rule picks beyond them | 18,982 | 3.40 |
| Branches and pull requests: every other job | 9,861 | 1.76 |
| **All** | **38,662** | **6.92** |

A changed file's own bats files are a changed bats file itself and those that `port.py` pairs by name with a changed script.
So about half of the gap is what the rule picks beyond a change's own tests.
It is that large because 224 of the 302 runs still pick every bats file: their changes hold a path that every test depends on.

The saving is 8,363 minutes: about 2,954 of bats files, 2,104 of toolkit tests, 1,824 of `rust` and 1,482 of `shellcheck`.
With the plan's 0.3 for a `toolkits` job without the inward tests, and no price for the code follow's step, it would have been 18.8%; with the measured 0.5 and the step it is 15.9%.
