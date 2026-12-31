---
kind: proof
covers: [tests/helpers/warm-rules/, tests/helpers/warm-rules.bash, tests/command-guard.bats, tests/command-guard-broker.bats, tests/command-guard-delete.bats, tests/command-guard-kill.bats]
task: T1109
verified: 2026-12-30
---

# A command-guard test file costs at least one run of the guard and one run of its rule table's main() for each input, one load of the table, and each test's sandbox

## Metric

Four test files hand the `command-guard` hook one shell command after another and check what it says.
This says how close a whole run of each comes to the least it could cost.

CPU seconds, user and system with children, of one whole run of each file on the team's machine, whole and divided by the file's tests.
The files have 174 tests: `tests/command-guard.bats` 103, `tests/command-guard-broker.bats` 11, `tests/command-guard-delete.bats` 37 and `tests/command-guard-kill.bats` 23.

"Before" is commit `d973846454f82b5c03f4361bc919a83806713a89`, where the guard starts a Python on its rule table for each input.
"After" is commit `856a4fc26a53ebd3ce3c8b977c773a4894a446b5`, where a stand-in `python3` hands most inputs to one Python a test, the judge, which has the table loaded and judges each input in a fork of itself (`tests/helpers/warm-rules.bash`).
The guard and its rules are the same bytes in both.
"After" is measured in the mode `warm`, the one a run uses unless, in CI, a file that the answers rest on has changed: a test's first input goes to a fresh Python alone, its second to both, and the rest to the judge alone.

A judge is detached from the test that starts it, so no child's time holds what it uses.
Each judge therefore counts itself and its forks, and that count is added to the CPU of "after".

## Model

The work is counted in inputs: the commands a run hands the guard that reach its rules.
A command that the guard passes before it starts Python is not counted as an input.

A file pays for:

- one run of the unchanged guard for each input: its Bash, its own steps, and the `jq` calls it makes, which are more when it refuses;
- one run of the rule table's `main()` on each input, at what it takes in a process that has the table's modules loaded;
- one load of those modules;
- each test's sandbox and bats' own work, at what the file costs with every test's body empty.

Handing an input from the guard to the rule table and the answer back is free, and so are a fork, a check of an answer, and the building of an input.
The costs add up, since the metric is CPU time and not time by the clock.

The guard is given: a run of it is a whole run of `bin/hooks/command-guard`, a new process for each input, since that is how a session's hook runs it and what the tests are there to check.
An input is one call of the guard by a test, with its text, its environment and the files it finds.
That each call is judged anew is given too: no answer is kept from another call, another test or an earlier run, even where the text is the same.

## Bound

*Each input needs one run of the guard.*
A test asserts the guard's exit code and its words for that input.
Take a run of a file that never runs the guard on some input.
Change the guard so that it answers that input alone otherwise, by a line that compares the command with that one text.
The run has seen nothing that differs, so it still passes, and the test that asserts the old answer is wrong.
So no text may go unrun, and by the model each call with it is a run of its own, one process for one input.

*Each input that reaches the rules needs one run of `main()`.*
The guard takes its decision from what the rule table prints, and has none of its own once its first checks have not passed the command.
The same argument holds with the rule table changed in place of the guard: a run that does not judge the input by the table cannot tell the changed table from the real one.

*Each file needs the modules loaded once.*
`main()` is a function of those modules, so a process that runs it has loaded them, and bats runs each file in processes of its own.
One load is enough for a file, since a fork of a process that has them has them too.

*Each test needs its sandbox and bats' own work.*
The empty file has the same `setup`, the same `teardown` and the same number of tests, and does nothing else.

So a file with n inputs costs at least n runs of the guard, n runs of `main()`, one load, and its empty tests.
None of the four parts is inside another: the guard is priced with a `python3` that does nothing but start and print a given answer, less that start, `main()` by its own process's CPU clock, and the empty tests hand the guard nothing.

The argument rests on the model alone.
What each part costs in seconds does not: the prices are measured, in the next section.
Each is the lowest of its runs but for `main()`, which is one run for each input, and none is proved to be the least.

## Measurement

The machine runs Linux with Python 3.14.10, jq 1.8.2 and Bash 5.3.20, and the date is 2026-12-27.
The scripts are under "Scripts", all in one scratch directory inside the repository.

**The four files whole**, one run at a time, base and head of a file one after the other:

```sh
bash setup.sh <directory that holds teamd, team and door-discord>
for file in command-guard-kill command-guard-delete command-guard-broker command-guard; do
  python3 -I whole.py base "$file"
  python3 -I whole.py head "$file"
done
```

```
command-guard-kill base: exit 0, 22 passed, 0 failed, 1 skipped; CPU 72.1 s (72.1 waited for + 0.0 the judges'), 3136 ms a test; wall 173.1 s, 7.53 s a test
command-guard-kill head: exit 0, 22 passed, 0 failed, 1 skipped; CPU 48.7 s (44.8 waited for + 4.0 the judges'), 2118 ms a test; wall 139.5 s, 6.06 s a test
command-guard-delete base: exit 0, 37 passed, 0 failed, 0 skipped; CPU 175.0 s (175.0 waited for + 0.0 the judges'), 4729 ms a test; wall 344.1 s, 9.30 s a test
command-guard-delete head: exit 0, 37 passed, 0 failed, 0 skipped; CPU 117.1 s (105.3 waited for + 11.9 the judges'), 3166 ms a test; wall 205.8 s, 5.56 s a test
command-guard-broker base: exit 0, 11 passed, 0 failed, 0 skipped; CPU 385.5 s (385.5 waited for + 0.0 the judges'), 35047 ms a test; wall 755.4 s, 68.67 s a test
command-guard-broker head: exit 0, 11 passed, 0 failed, 0 skipped; CPU 203.6 s (187.8 waited for + 15.8 the judges'), 18513 ms a test; wall 422.5 s, 38.41 s a test
command-guard base: exit 0, 103 passed, 0 failed, 0 skipped; CPU 789.2 s (789.2 waited for + 0.0 the judges'), 7662 ms a test; wall 2002.6 s, 19.44 s a test
command-guard head: exit 0, 103 passed, 0 failed, 0 skipped; CPU 474.1 s (433.5 waited for + 40.6 the judges'), 4603 ms a test; wall 1693.7 s, 16.44 s a test
```

Every test passed on both sides, and none was left out.
The one skipped in the kill file is macOS's alone, and skips on both sides.

**The judges are in the figure of "after".**
`whole.py` adds what each file's `timing: warm-rules:` line says the judges took:

```
command-guard: timing: warm-rules: 81 inputs judged both ways, 81 of them distinct, 0 answered differently; 3912 warm alone, 86 fresh alone, 0 in tests that keep the real start; the judges took 40.59 CPU s
command-guard-broker: timing: warm-rules: 10 inputs judged both ways, 10 of them distinct, 0 answered differently; 2130 warm alone, 10 fresh alone, 0 in tests that keep the real start; the judges took 15.85 CPU s
command-guard-delete: timing: warm-rules: 36 inputs judged both ways, 36 of them distinct, 0 answered differently; 729 warm alone, 37 fresh alone, 0 in tests that keep the real start; the judges took 11.87 CPU s
command-guard-kill: timing: warm-rules: 16 inputs judged both ways, 16 of them distinct, 0 answered differently; 311 warm alone, 16 fresh alone, 28 in tests that keep the real start; the judges took 3.95 CPU s
```

To show that this count sees both a judge and its forks, `burn.sh` runs one test by the judge as it is and by one made to burn 0.5 CPU seconds in each fork and 2 as it ends.
The test makes four forks, so 4.0 seconds are burnt, and the figure must rise by as much:

```sh
bash probe.sh
bash burn.sh
```

```
one-kill head: exit 0, 1 passed, 0 failed, 0 skipped; CPU 1.3 s (1.2 waited for + 0.1 the judges'), 1340 ms a test; wall 6.4 s, 6.39 s a test
timing: warm-rules: 1 inputs judged both ways, 1 of them distinct, 0 answered differently; 3 warm alone, 1 fresh alone, 0 in tests that keep the real start; the judges took 0.13 CPU s
one-kill burn: exit 0, 1 passed, 0 failed, 0 skipped; CPU 5.8 s (1.7 waited for + 4.1 the judges'), 5781 ms a test; wall 22.3 s, 22.28 s a test
timing: warm-rules: 1 inputs judged both ways, 1 of them distinct, 0 answered differently; 3 warm alone, 1 fresh alone, 0 in tests that keep the real start; the judges took 4.13 CPU s
```

The judges' own count went from 0.13 to 4.13, which is the 4.0.
The CPU waited for rose by 0.5 too: the test's teardown asks again and again whether the judge has ended, and this judge ends late.

**The counts**, from a run of each file in a checkout whose judge and helpers also log what they do, which changes no answer:

```sh
for file in command-guard-kill command-guard-delete command-guard-broker command-guard; do
  rm -f probe/probe.log
  python3 -I whole.py probe "$file"
  mv probe/probe.log "out/$file.probe-log"
done
```

**The prices**, each the lowest of its runs, with nothing else measured beside them:

```sh
python3 -I prices.py "$scratch" | tee prices.txt
python3 -I shell.py "$scratch" | tee -a prices.txt
```

```
CPU ms                                               lowest median
a python3 that only starts                              0.5    0.6
the guard, its python3 only starting: passes           39.5   44.3
the guard, its python3 only starting: refuses          56.8   60.8
a fresh python3 on the rule table                      91.0  100.6
one load of the modules, compiled before               47.8   51.4
one load of the modules, none compiled                 88.4   96.2
the judge's first input, by the stand-in                2.7    3.4
the stand-in, warm, the judge's own part aside          2.9    3.5
the stand-in, both, the judge's own part aside        108.3  121.5
the stand-in, real, the judge's own part aside         92.4   99.9
the tests' own jq for an input                          2.1    2.3
CPU s, the lowest of 2 runs
command-guard: 103 empty tests 8.19
command-guard-broker: 11 empty tests 1.11
command-guard-delete: 37 empty tests 3.10
command-guard-kill: 23 empty tests 1.99
one check against the deny rules 0.0638
the tests' own shell for an input, its jq in it: 17.5 ms of CPU
```

The price of `main()` is no line of these: the counting run takes each input's own `main()` by its process's CPU clock.

**The bounds, and the parts of the gap**, in CPU seconds, from the counts, the prices and the runs above, whose lines are kept in `whole.txt`:

```sh
python3 -I bound.py command-guard command-guard-broker command-guard-delete command-guard-kill
```

```
                                            command-guard         broker         delete           kill       all
tests                                                 103             11             37             23       174
inputs                                               4079           2150            802            371      7402
refusals the judge saw                               3250           2047            493            279      6069
other calls of the guard                              395             53              7              4       459
deny-rule checks                                      421              0            270             62       753
judges                                                 81             10             36             16       143
B the guard's own run                               215.3          119.3           39.8           19.3     393.7
B main() of the table                                12.5            4.8            5.0            0.8      23.2
B one load                                            0.0            0.0            0.0            0.0       0.2
B sandboxes and bats                                  8.2            1.1            3.1            2.0      14.4
BOUND                                               236.1          125.3           48.0           22.1     431.4
before                                              789.2          385.5          175.0           72.1    1421.8
after                                               474.1          203.6          117.1           48.7     843.5
G the forks                                          20.1           10.0            3.4            1.7      35.2
G the stand-in and its pipe                          11.3            6.2            2.1            0.9      20.5
G a load a test, not one a file                       8.0            1.0            3.5            1.5      13.9
G first and second inputs' fresh starts              16.6            2.0            7.3            3.2      29.0
G the tests that keep the real start                  0.0            0.0            0.0            2.5       2.5
G the tests' own jq                                   8.6            4.5            1.7            0.8      15.5
G the tests' own shell                               60.8           32.0           11.9            5.5     110.3
G the check against the deny rules                   26.9            0.0           17.2            4.0      48.0
G rest                                               85.7           22.6           22.0            6.5     136.9
before / BOUND                                       3.34           3.08           3.65           3.26      3.30
after / BOUND                                        2.01           1.63           2.44           2.20      1.96
```

`B` marks a part of the bound and `G` a part of the gap.
"The tests' own shell" is the price of 17.5 ms less the `jq` in it, which has its own line, and less the start that both hold.
"The forks" is the judges' own count in the run after, less the loads and the `main()` seconds of the counting run, so it also holds the judge's own loop and whatever one run differs from the other.
"The rest" is what no price accounts for.
It also holds the 459 other calls of the guard, those that handed the rule table no input: they are in no part of the bound, which can only lower it.

**What the guard's calls took**, to see where the rest sits, in one more run of two of the files, whose helper also logs its shell's `times` around each call:

```sh
bash calls.sh
for file in command-guard-kill command-guard-delete; do
  rm -f calls/calls.log
  python3 -I whole.py calls "$file"
  mv calls/calls.log "out/$file.calls-log"
  python3 -I calls.py "out/$file.calls-log"
done
```

The lines of `calls.py`:

```
out/command-guard-kill.calls-log: exit 0: 62 calls, CPU ms lowest 45.0, median 51.0, mean 68.8, sum 4.3 s
out/command-guard-kill.calls-log: exit 2: 313 calls, CPU ms lowest 58.0, median 69.0, mean 83.1, sum 26.0 s
out/command-guard-delete.calls-log: exit 0: 284 calls, CPU ms lowest 43.0, median 51.0, mean 54.7, sum 15.5 s
out/command-guard-delete.calls-log: exit 2: 525 calls, CPU ms lowest 58.0, median 69.0, mean 80.2, sum 42.1 s
```

**CI's clock**, in file-seconds: the seconds a file takes on its shard, by the clock, as `tests/shards update` reads a run, each shard job's scaled to its run's median job since the runners differ in speed.
"Before" is the last three runs of the merge queue before this work.
"After" is runs of this branch by `workflow_dispatch`, at commits that touch no file the answers rest on, so in the mode `warm` as a run of any other change is.

```sh
for run in 51929685428 51926741495 51922449640; do bash scaled.sh "$run"; done   # before
for run in 52056868311 52085805675 52098933631; do bash scaled.sh "$run"; done   # after
bash scaled.sh 52042845179   # after, every input both ways
```

```
51929685428 tests/command-guard-broker.bats 422
51929685428 tests/command-guard-delete.bats 237
51929685428 tests/command-guard-kill.bats 94
51929685428 tests/command-guard.bats 978
51929685428 the four files 1731
51929685428 every other file 24038
51926741495 tests/command-guard-broker.bats 473
51926741495 tests/command-guard-delete.bats 199
51926741495 tests/command-guard-kill.bats 87
51926741495 tests/command-guard.bats 954
51926741495 the four files 1713
51926741495 every other file 21525
51922449640 tests/command-guard-broker.bats 405
51922449640 tests/command-guard-delete.bats 178
51922449640 tests/command-guard-kill.bats 71
51922449640 tests/command-guard.bats 801
51922449640 the four files 1455
51922449640 every other file 20915

52056868311 tests/command-guard-broker.bats 221
52056868311 tests/command-guard-delete.bats 137
52056868311 tests/command-guard-kill.bats 56
52056868311 tests/command-guard.bats 474
52056868311 tests/warm-rules.bats 18
52056868311 the four files 888
52056868311 every other file 23119
52085805675 tests/command-guard-broker.bats 215
52085805675 tests/command-guard-delete.bats 151
52085805675 tests/command-guard-kill.bats 55
52085805675 tests/command-guard.bats 580
52085805675 tests/warm-rules.bats 20
52085805675 the four files 1001
52085805675 every other file 24402
52098933631 tests/command-guard-broker.bats 220
52098933631 tests/command-guard-delete.bats 136
52098933631 tests/command-guard-kill.bats 61
52098933631 tests/command-guard.bats 559
52098933631 tests/warm-rules.bats 24
52098933631 the four files 976
52098933631 every other file 23903

52042845179 tests/command-guard-broker.bats 531
52042845179 tests/command-guard-delete.bats 218
52042845179 tests/command-guard-kill.bats 94
52042845179 tests/command-guard.bats 1093
52042845179 tests/warm-rules.bats 22
52042845179 the four files 1936
52042845179 every other file 23298
```

```sh
python3 -I means.py 51929685428,51926741495,51922449640 52056868311,52085805675,52098933631
```

```
mean file-seconds        before    after  less
command-guard               911      538  373, 41%
command-guard-broker        433      219  215, 50%
command-guard-delete        205      141  63, 31%
command-guard-kill           84       57  27, 32%
the four files             1633      955  678, 42%
warm-rules                    0       21  -
with warm-rules            1633      976  657, 40%
before, the four files in each run: 1731 1713 1455
after, the four files in each run: 888 1001 976
```

No file takes longer by the clock.
Each file's slowest run after is quicker than its fastest before: 580 against 801, 221 against 405, 151 against 178 and 61 against 71.
The runs' speed does not explain it, since every other bats file together reads higher after, 23,808 against 22,159.

The new `tests/warm-rules.bats`, which checks the judge and its helpers, is part of the price and is added to the after side: 976 in place of 955.

The target was an estimate: about 40% less, and about 1,000 file-seconds a run, or 980 by that share of the mean before.
The figure reached is 976, 40% less, which is lower than both: by 24 seconds than the 1,000, and by 4 than the 980.
Both differences are smaller than how far one run sits from the next.

A run whose change touches the guard, its rules, the judge or these files compares every input both ways, and costs more than before: 1,936 for the four in run 52042845179, 1.19 times the mean before, and 1,958 with `tests/warm-rules.bats`.

What makes a figure doubtful:

- Each whole run is one run a side, while a price is the lowest of 2 to 40 runs, so a file's figure holds whatever made that run dearer than its cheapest.
  The median price of the guard's run is about a tenth above its lowest.
- The prices are of one short command that passes and one that is refused.
  A longer input, or one refused after more of the guard's steps, costs more, and that sits in the gap.
- `main()` is counted by each input's own single run in a fork, so it is not a lowest.
  It is a small part of every bound.
- The inputs the judge did not see, a test's first and those of the tests that keep the real start, are priced as the cheapest that passed, which can only lower the bound.
- The bound counts calls and not texts: of the 7,402 inputs, many share their words with another.
  A run that kept answers by text would go under this bound, and the model rules that out.
- The wall seconds of the whole runs are of a machine that other work shares, and are no evidence of which side is quicker; CI's are.

## Gap

In CPU seconds of one whole run, and each as a multiple of the bound:

| File | Bound | Before | After | Before / bound | After / bound |
| - | - | - | - | - | - |
| `command-guard` | 236.1 | 789.2 | 474.1 | 3.3 | 2.0 |
| `command-guard-broker` | 125.3 | 385.5 | 203.6 | 3.1 | 1.6 |
| `command-guard-delete` | 48.0 | 175.0 | 117.1 | 3.6 | 2.4 |
| `command-guard-kill` | 22.1 | 72.1 | 48.7 | 3.3 | 2.2 |
| all four | 431.4 | 1421.8 | 843.5 | 3.3 | 2.0 |

No file is at its bound, and none is under it.
The four together went from 3.3 times the bound to 2.0, which is 41% less CPU.

**What the gap is made of**, in CPU seconds after:

| Part | `command-guard` | broker | delete | kill | all four |
| - | - | - | - | - | - |
| the forks: one for each input judged warm, beyond `main()` itself, and the judge's own loop | 20.1 | 10.0 | 3.4 | 1.7 | 35.2 |
| the stand-in `python3` and its pipe to the judge | 11.3 | 6.2 | 2.1 | 0.9 | 20.5 |
| a load of the modules a test, not one a file | 8.0 | 1.0 | 3.5 | 1.5 | 13.9 |
| the fresh starts of each test's first and second input | 16.6 | 2.0 | 7.3 | 3.2 | 29.0 |
| the tests that keep the real start | 0.0 | 0.0 | 0.0 | 2.5 | 2.5 |
| the tests' own `jq` for each input | 8.6 | 4.5 | 1.7 | 0.8 | 15.5 |
| the check against the deny rules | 26.9 | 0.0 | 17.2 | 4.0 | 48.0 |
| the tests' own shell for each input | 60.8 | 32.0 | 11.9 | 5.5 | 110.3 |
| the rest | 85.7 | 22.6 | 22.0 | 6.5 | 136.9 |
| **the gap** | 238.0 | 78.3 | 69.1 | 26.6 | 412.1 |

- **What the judge itself costs is the first four rows**, 98.6 seconds, a quarter of the gap.
  The fresh starts are the price of the check that the judge answers as a new Python does, and a load a test is the price of no test resting on another's judge.
- **The check against the deny rules** read its settings file anew for each input it was asked about at `856a4fc26`, at 64 ms each.
  A later change takes the rules out of it once in a test, and reads only its text for each check, as the next section says.
- **The tests' own shell** is bats' `run` with the two streams apart, and the forks that build an input and hand it over.
- **The rest is a third of the gap, and only its place is measured, for two files.**
  The calls of the guard took 30.3 seconds in the kill file and 57.6 in the delete file.
  The parts priced inside a call come to 25.9 and 49.2: the guard's own run, the stand-in, the fresh starts and the real ones.
  So 4.4 and 8.4 seconds more are spent inside the calls than those prices say, about 11 ms a call.
  The cheapest calls cost about what the prices say, 43 ms for a pass and 58 for a refusal, and the middle ones 8 and 11 ms more, so that is mostly a price at its lowest beside a run at its usual.
  The other 7.6 and 25.5 seconds of the last two rows lie outside the calls, in the tests' own work: making the files and repositories an input is about, writing its forms, and comparing the answer.
  That these are what fills it is read from the tests and not timed.
- For `command-guard` and the broker file the rest was not split so.
- **Nearly half of what is left is the guard itself**, 393.7 of 843.5 seconds, its Bash and its `jq` calls.
  While each input starts the guard, a change to the tests alone leaves that part as it is, at these prices and this number of inputs.

## Since: a settings file's rules are read once in a test

The sections above are of `856a4fc26`, and their figures stand for it.
Since then `denied_in` (`tests/helpers/common.bash`) keeps a settings file's Bash deny rules in the test's shell, reads them again when the file's text differs, and walks the rules and the command's forms as arrays.

What follows was taken on 2026-12-30 on the same machine.
"Base" is commit `c88aacfab` with the lease probe fix of `ea5f4a103` applied, and "head" is commit `2f7627dd6`.
The guard, its rules and the settings files are the same bytes in both.

**One check against the deny rules**, priced as `prices.py` prices it, the lowest of 2 runs of a test that makes 40 checks:

```
base: one check against the deny rules 0.0676
head: one check against the deny rules 0.0369
```

**The kill file whole**, measured, by `whole.py`:

```
command-guard-kill base: exit 0, 22 passed, 0 failed, 1 skipped; CPU 48.7 s (44.3 waited for + 4.4 the judges'), 2117 ms a test; wall 897.5 s, 39.02 s a test
command-guard-kill head: exit 0, 22 passed, 0 failed, 1 skipped; CPU 46.3 s (41.8 waited for + 4.4 the judges'), 2012 ms a test; wall 699.1 s, 30.40 s a test
```

**The other three files are worked out, not measured**: whole runs of them were left out to spare the machine's processor.
Each figure is the price of one check times the file's number of checks at head, counted in CI run 52667106841, at a commit that logs each check.
The kill file is in the table too, beside its measured 2.4 seconds.

| File | Checks | Base, CPU s in checks | Head, CPU s in checks | Less |
| - | - | - | - | - |
| `command-guard` | 462 | 31.2 | 17.0 | 14.2 |
| `command-guard-broker` | 0 | 0.0 | 0.0 | 0.0 |
| `command-guard-delete` | 270 | 18.3 | 10.0 | 8.3 |
| `command-guard-kill` | 62 | 4.2 | 2.3 | 1.9 |

The broker file makes no check against the deny rules, so this change leaves it as it was.
The price at head spreads one `jq` reading of the settings file's rules over the 40 checks of its one test, while each test of a file reads the rules for itself.
So a file whose tests make few checks each saves less than the table says.

## Scripts

All run from one scratch directory inside the repository, where `setup.sh` makes the checkouts.

`setup.sh`, the two checkouts:

```bash
#!/bin/bash
# Scratch checkouts of the base and the head, with no compiled Python, and the release build's binaries:
# bash setup.sh <directory that holds teamd, team and door-discord>
set -euo pipefail
set -- "$(realpath "$1")"
cd "$(dirname "$0")"
root=$(git rev-parse --show-toplevel)
for s in base:d973846454f82b5c03f4361bc919a83806713a89 head:856a4fc26; do
  d=${s%%:*}
  mkdir "$d"
  git -C "$root" archive "${s#*:}" | tar -x -C "$d"
  mkdir -p "$d/target/release"
  cp "$1"/{teamd,team,door-discord} "$d/target/release/"
done
mkdir -p out
ls -d ./*/bin/lib/__pycache__ 2>/dev/null || echo "no __pycache__"
```

`whole.py`, one file, whole:

```python
"""Run one test file whole: python3 -I whole.py <checkout> <file> [<bats argument>...]

Prints passed, failed and skipped tests, wall and CPU seconds. CPU is user plus system of bats and
every child waited for, by getrusage(RUSAGE_CHILDREN), plus the judges' own count of themselves and
their forks, which the file's "timing: warm-rules:" line gives, since bats waits for no judge."""
import os
import re
import resource
import subprocess
import sys
import time

here = os.path.dirname(os.path.abspath(__file__))
side, name, more = sys.argv[1], sys.argv[2], sys.argv[3:]
root = os.path.join(here, side)
start = time.monotonic()
with open(f"{here}/out/{name}.{side}{'.part' if more else ''}", "w+") as out:
    code = subprocess.run([f"{root}/tests/vendor/bats-core/bin/bats", *more, f"tests/{name}.bats"], cwd=root,
                          stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT).returncode
    wall = time.monotonic() - start
    out.seek(0)
    text = out.read()
used = resource.getrusage(resource.RUSAGE_CHILDREN)
waited = used.ru_utime + used.ru_stime
judges = sum(float(x) for x in re.findall(r"the judges took ([0-9.]+) CPU s", text))
skipped = len(re.findall(r"^ok .* # skip", text, re.M))
passed = len(re.findall(r"^ok ", text, re.M)) - skipped
failed = len(re.findall(r"^not ok ", text, re.M))
tests = passed + failed + skipped
cpu = waited + judges
print(f"{name} {side}: exit {code}, {passed} passed, {failed} failed, {skipped} skipped; "
      f"CPU {cpu:.1f} s ({waited:.1f} waited for + {judges:.1f} the judges'), {1000 * cpu / tests:.0f} ms a test; "
      f"wall {wall:.1f} s, {wall / tests:.2f} s a test")
```

`probe.sh`, the checkout that counts and the one whose judge burns:

```bash
#!/bin/bash
# Two more checkouts of the head: `probe`, which logs what a run does, and `burn`, whose judge wastes
# a known amount of CPU. Neither changes what a test asks or what an input is answered.
set -euo pipefail
cd "$(dirname "$0")"
for side in probe burn; do
  mkdir "$side"
  cp -r head/. "$side"
done
python3 -I - <<'PYTHON'
def edit(path, *pairs):
    with open(path, encoding="utf-8") as file:
        text = file.read()
    for old, new in pairs:
        assert text.count(old) == 1, (path, old)
        text = text.replace(old, new)
    with open(path, "w", encoding="utf-8") as file:
        file.write(text)

# probe.log, a line each: a judge's CPU s once its table is loaded, each main()'s own CPU s and
# whether it refused, each start of the guard by a test, and each check against the deny rules.
edit("probe/tests/helpers/warm-rules/judge.py",
     ("import traceback\n", "import time\nimport traceback\n"),
     ("LOOK_SECONDS = 1\n", '''LOOK_SECONDS = 1


def note(text):
    with open(f"{lib}/../../probe.log", "a", encoding="ascii") as log:
        log.write(f"{text}\\n")


'''),
     ('pending = b""\n', 'pending = b""\nnote(f"load {time.process_time():.6f}")\n'),
     ("                status = command_rules.main()\n                sys.stdout.flush()\n",
      '''                out, sys.stdout = sys.stdout, io.StringIO()
                start = time.process_time()
                status = command_rules.main()
                spent = time.process_time() - start
                note(f"main {spent:.6f} {'refused' if sys.stdout.getvalue() else 'passed'}")
                out.write(sys.stdout.getvalue())
                out.flush()
'''))
edit("probe/tests/helpers/common.bash",
     ("  guard_sandbox || return 1\n  if [[ $1 == team-resume ",
      "  guard_sandbox || return 1\n  [[ $1 != hooks/command-guard ]] || echo guard >>\"$REPO_ROOT/probe.log\"\n  if [[ $1 == team-resume "),
     ("  local pattern form forms\n  forms=$(deny_forms \"$2\")\n",
      "  local pattern form forms\n  echo denied >>\"$REPO_ROOT/probe.log\"\n  forms=$(deny_forms \"$2\")\n"))

# 2 CPU s in the judge itself as it ends, and 0.5 in each fork.
edit("burn/tests/helpers/warm-rules/judge.py",
     ("import traceback\n", "import time\nimport traceback\n"),
     ("LOOK_SECONDS = 1\n", '''LOOK_SECONDS = 1


def burn(seconds):
    start = time.process_time()
    while time.process_time() - start < seconds:
        pass


'''),
     ("def end():\n", "def end():\n    burn(2)\n"),
     ("                given = become(caller)\n", "                given = become(caller)\n                burn(0.5)\n"))
PYTHON
```

`burn.sh`, the check of the judges' count:

```bash
#!/bin/bash
# One test of the kill file alone in a file, by the judge as it is and by the burning one, whose
# forks burn 0.5 CPU s each and whose end burns 2.
set -euo pipefail
cd "$(dirname "$0")"
for side in head burn; do
  awk '/^@test / { keep = /decoded script piped into a shell/; seen = 1 } !seen || keep' \
    "$side/tests/command-guard-kill.bats" >"$side/tests/one-kill.bats"
done
for side in head burn; do
  python3 -I whole.py "$side" one-kill
  grep timing: "out/one-kill.$side"
done
```

`price_denied.py`, the price of one check against the deny rules in each checkout, run with the checkouts `base` and `head` of "Since" beside it:

```python
"""The CPU s of one check against the deny rules in each checkout, priced as prices.py prices it:
python3 -I price_denied.py <checkout>...

A file of one test that makes 40 checks against the deny rules, against the same with none, each the
lowest of 2 runs."""
import os
import resource
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))


def bats(root, path):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    subprocess.run([f"{root}/tests/vendor/bats-core/bin/bats", path], cwd=root, stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, check=True)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    return after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime


for side in sys.argv[1:]:
    root = f"{here}/{side}"
    copy = f"{root}/tests/empty-denied.bats"
    costs = {}
    for count in (0, 40):
        with open(copy, "w", encoding="utf-8") as file:
            file.write('load helpers/common\nsetup() { sandbox; }\n@test "checks" {\n'
                       f"  for ((i = 0; i < {count}; i++)); do\n"
                       '    if denied_in "$REPO_ROOT/settings/worker.json" "git push origin HEAD"; then return 1; fi\n  done\n}\n')
        costs[count] = min(bats(root, copy) for _ in range(2))
    os.remove(copy)
    print(f"{side}: one check against the deny rules {(costs[40] - costs[0]) / 40:.4f}")
```

`free_python.c`, a `python3` that only starts:

```c
/* A python3 that costs its start alone: it prints what FREE_ANSWER holds. */
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(void) {
  const char *answer = getenv("FREE_ANSWER");
  return answer && write(1, answer, strlen(answer)) < 0;
}
```

`prices.py`, the prices:

```python
"""The price of each part, CPU ms, user plus system with the children waited for:
python3 -I prices.py <a scratch directory>, beside the `head` checkout and free_python.c.

Each price in CPU ms is the lowest and the median of 40 runs, one after another; those in CPU s are
the lowest of 2."""
import json
import os
import re
import resource
import shutil
import statistics
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
work = os.path.abspath(sys.argv[1])
head = f"{here}/head"
lib = f"{head}/bin/lib"
own = f"{head}/tests/helpers/warm-rules"
python = shutil.which("python3")
os.makedirs(f"{work}/free")
os.makedirs(f"{work}/home")
os.makedirs(f"{work}/warm")
subprocess.run(["cc", "-O2", "-o", f"{work}/free/python3", f"{here}/free_python.c"], check=True)
shutil.copytree(lib, f"{work}/lib")
subprocess.run([python, "-I", "-m", "compileall", "-q", "-l", f"{work}/lib"], check=True)
plain = dict(os.environ, HOME=f"{work}/home", TEAM_HOME=f"{work}/home")
plain.pop("AGENT_TEAM_ROLE", None)
free = dict(plain, PATH=f"{work}/free:{plain['PATH']}")
stand_in = dict(plain, WARM_RULES_DIR=f"{work}/warm", WARM_RULES_LIB=lib, WARM_RULES_PYTHON=python,
                WARM_RULES_JUDGE=f"{own}/judge.py")


def call(command):
    return json.dumps({"hook_event_name": "PreToolUse", "cwd": work, "tool_name": "Bash",
                       "tool_input": {"command": command}})


def spent(command, env, text, status):
    with open(f"{work}/in", "w", encoding="utf-8") as given:
        given.write(text)
    with open(f"{work}/in", "rb") as given:
        child = subprocess.Popen(command, stdin=given, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                 env=env, cwd=work)
        _, code, used = os.wait4(child.pid, 0)
    child.returncode = os.waitstatus_to_exitcode(code)
    assert child.returncode == status, (command, child.returncode)
    return 1000 * (used.ru_utime + used.ru_stime)


def price(name, command, env=plain, text="", status=0):
    runs = [spent(command, env, text, status) for _ in range(40)]
    print(f"{name:52} {min(runs):6.1f} {statistics.median(runs):6.1f}", flush=True)


passed, refused = call("git push origin HEAD"), call("pkill -f vite")
answer = subprocess.run([python, "-I", f"{lib}/command_rules.py"], input=refused, env=plain, cwd=work,
                        capture_output=True, text=True, check=True).stdout
assert answer
print(f"{'CPU ms':52} lowest median")
price("a python3 that only starts", ["python3"], free)
price("the guard, its python3 only starting: passes", [f"{head}/bin/hooks/command-guard"], free, passed)
price("the guard, its python3 only starting: refuses", [f"{head}/bin/hooks/command-guard"],
      dict(free, FREE_ANSWER=answer), refused, 2)
rules = [python, "-I", f"{lib}/command_rules.py"]
price("a fresh python3 on the rule table", rules, plain, passed)
load = "import sys; sys.dont_write_bytecode = True; sys.path.insert(0, sys.argv[1]); import command_rules"
price("one load of the modules, compiled before", [python, "-I", "-c", load, f"{work}/lib"])
price("one load of the modules, none compiled", [python, "-I", "-c", load, lib])
price("the judge's first input, by the stand-in", [f"{own}/python3", *rules[1:]], dict(stand_in, WARM_RULES="ask"), passed)
for way in ("warm", "both", "real"):
    ways = dict(stand_in, WARM_RULES=way)
    if way == "warm":  # past its first two inputs
        for which in ("first", "second"):
            open(f"{work}/warm/{which}", "w").close()
    price(f"the stand-in, {way}, the judge's own part aside", [f"{own}/python3", *rules[1:]], ways, passed)
with open(f"{work}/warm/ask", "w") as asked:
    asked.write("end\n")
price("the tests' own jq for an input", ["jq", "-cn", "--arg", "c", "git push origin HEAD",
      '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: "Bash", tool_input: {command: $c}}'])


def bats(path):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    subprocess.run([f"{head}/tests/vendor/bats-core/bin/bats", path], cwd=head, stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, check=True)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    return after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime


# Each file with every test's body empty: its sandbox, its teardown and bats' own work. A file of one
# test that makes 40 checks against the deny rules, against the same with none.
print("CPU s, the lowest of 2 runs")
for name in ("command-guard", "command-guard-broker", "command-guard-delete", "command-guard-kill"):
    with open(f"{head}/tests/{name}.bats", encoding="utf-8") as file:
        text = file.read()
    names = re.findall(r"^@test .*\{$", text, re.M)
    copy = f"{head}/tests/empty-{name}.bats"
    with open(copy, "w", encoding="utf-8") as file:
        file.write(text[:text.index("@test ")] + "".join(f"{each}\n  :\n}}\n\n" for each in names))
    runs = [bats(copy) for _ in range(2)]
    print(f"{name}: {len(names)} empty tests {min(runs):.2f}", flush=True)
costs = {}
for count in (0, 40):
    copy = f"{head}/tests/empty-denied.bats"
    with open(copy, "w", encoding="utf-8") as file:
        file.write('load helpers/common\nsetup() { sandbox; }\n@test "checks" {\n'
                   f"  for ((i = 0; i < {count}; i++)); do\n"
                   '    if denied_in "$REPO_ROOT/settings/worker.json" "git push origin HEAD"; then return 1; fi\n  done\n}\n')
    costs[count] = min(bats(copy) for _ in range(2))
print(f"one check against the deny rules {(costs[40] - costs[0]) / 40:.4f}")
```

`shell.py`, the price of the tests' own shell:

```python
"""What the tests' own shell costs for an input: python3 -I shell.py <prices.py's scratch directory>.

A test that hands 100 inputs to a guard that only starts, by the same run_bin and jq call as the
files' own guard helper, against the same test with none. The input's own jq is in it."""
import os
import resource
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
head, free = f"{here}/head", f"{os.path.abspath(sys.argv[1])}/free/python3"
costs = {}
for count in (0, 100):
    path = f"{head}/tests/empty-guard.bats"
    with open(path, "w", encoding="utf-8") as file:
        file.write('load helpers/common\nsetup() { sandbox; }\n@test "calls" {\n'
                   '  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code\n  mkdir -p "$CODE_CHECKOUT/bin/hooks"\n'
                   f'  cp "{free}" "$CODE_CHECKOUT/bin/hooks/command-guard"\n'
                   f'  for ((i = 0; i < {count}; i++)); do\n'
                   '    run_bin -0 --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "git push origin HEAD" \\\n'
                   """      '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: "Bash", tool_input: {command: $c}}')"\n"""
                   '    [[ -z $stderr ]]\n  done\n}\n')
    runs = []
    for _ in range(3):
        before = resource.getrusage(resource.RUSAGE_CHILDREN)
        subprocess.run([f"{head}/tests/vendor/bats-core/bin/bats", path], cwd=head, stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, check=True)
        after = resource.getrusage(resource.RUSAGE_CHILDREN)
        runs.append(after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime)
    costs[count] = min(runs)
print(f"the tests' own shell for an input, its jq in it: {1000 * (costs[100] - costs[0]) / 100:.1f} ms of CPU")
```

`bound.py`, the bounds and the gap's parts:

```python
"""The bound and the gap's parts of each file: python3 -I bound.py <file>...

Reads what this directory's other scripts left: out/<file>.head and .probe-log, the CPU seconds in
whole.txt and the prices in prices.txt. The counts are the head's own timing: line and the probe's
log. An input the probe's judge did not see is priced as the cheapest one it passed."""
import os
import re
import sys

here = os.path.dirname(os.path.abspath(__file__))


def read(name):
    with open(os.path.join(here, name), encoding="utf-8") as file:
        return file.read()


prices = read("prices.txt")


def price(name):
    return float(re.search(rf"^{re.escape(name)} +([0-9.]+) ", prices, re.M)[1]) / 1000


START = price("a python3 that only starts")
PASS = price("the guard, its python3 only starting: passes") - START
REFUSE = price("the guard, its python3 only starting: refuses") - START
LOAD = price("one load of the modules, compiled before")
WARM = price("the stand-in, warm, the judge's own part aside")
BOTH = price("the stand-in, both, the judge's own part aside")
REAL = price("the stand-in, real, the judge's own part aside")
PAYLOAD = price("the tests' own jq for an input")
SHELL = float(re.search(r"^the tests' own shell for an input, its jq in it: ([0-9.]+) ms", prices, re.M)[1]) / 1000 - PAYLOAD - START
DENIED = float(re.search(r"^one check against the deny rules ([0-9.]+)$", prices, re.M)[1])
rows = []
for file in sys.argv[1:]:
    cpu = {side: float(re.search(rf"^{file} {side}: .* CPU ([0-9.]+) s", read("whole.txt"), re.M)[1])
           for side in ("base", "head")}
    empty = re.search(rf"^{file}: (\d+) empty tests ([0-9.]+)$", prices, re.M)
    timing = re.search(r"(\d+) inputs judged both ways.*?(\d+) warm alone, (\d+) fresh alone, (\d+) in tests.*took ([0-9.]+)",
                       read(f"out/{file}.head"))
    both, warm, fresh, kept = map(int, timing.groups()[:4])
    judges = float(timing[5])
    log = [line.split() for line in read(f"out/{file}.probe-log").splitlines()]
    loads = [float(line[1]) for line in log if line[0] == "load"]
    mains = [(float(line[1]), line[2]) for line in log if line[0] == "main"]
    calls, denied = (sum(line[0] == word for line in log) for word in ("guard", "denied"))
    assert len(mains) == both + warm, (file, len(mains), both + warm)
    inputs = both + warm + fresh + kept
    refused = sum(end == "refused" for _, end in mains)
    least = min(cost for cost, end in mains if end == "passed")
    main = sum(cost for cost, _ in mains) + (fresh + kept) * least
    row = {
        "tests": int(empty[1]), "inputs": inputs, "refusals the judge saw": refused, "other calls of the guard": calls - inputs,
        "deny-rule checks": denied, "judges": len(loads),
        "B the guard's own run": refused * REFUSE + (inputs - refused) * PASS,
        "B main() of the table": main, "B one load": LOAD, "B sandboxes and bats": float(empty[2]),
    }
    row["BOUND"] = sum(value for name, value in row.items() if name.startswith("B "))
    row["before"], row["after"] = cpu["base"], cpu["head"]
    assert row["BOUND"] <= min(cpu.values()), (file, row["BOUND"], cpu)
    row["G the forks"] = judges - sum(loads) - sum(cost for cost, _ in mains)
    row["G the stand-in and its pipe"] = warm * WARM
    row["G a load a test, not one a file"] = sum(loads) - LOAD
    row["G first and second inputs' fresh starts"] = fresh * (REAL - least) + both * BOTH
    row["G the tests that keep the real start"] = kept * (REAL - least)
    row["G the tests' own jq"] = inputs * PAYLOAD
    row["G the tests' own shell"] = inputs * SHELL
    row["G the check against the deny rules"] = denied * DENIED
    row["G rest"] = row["after"] - row["BOUND"] - sum(value for name, value in row.items() if name.startswith("G "))
    rows.append(row)
print(f"{'':42}" + "".join(f"{name.removeprefix('command-guard-'):>15}" for name in sys.argv[1:]) + f"{'all':>10}")
for name in rows[0]:
    values = [row[name] for row in rows]
    form = "d" if isinstance(values[0], int) else ".1f"
    print(f"{name:42}" + "".join(f"{value:15{form}}" for value in values) + f"{sum(values):10{form}}")
for name in ("before", "after"):
    values = [row[name] / row["BOUND"] for row in rows]
    print(f"{name + ' / BOUND':42}" + "".join(f"{value:15.2f}" for value in values)
          + f"{sum(row[name] for row in rows) / sum(row['BOUND'] for row in rows):10.2f}")
```

`calls.sh`, the checkout that logs each call of the guard:

```bash
#!/bin/bash
# One more checkout of the head, `calls`, which logs each call of the guard by a test, by the test's
# own `times` around it: a line a call in calls.log, the eight times of the two `times`, then the
# exit code. The judge's is not in it.
set -euo pipefail
cd "$(dirname "$0")"
mkdir calls
cp -r head/. calls
python3 -I - <<'PYTHON'
path = "calls/tests/helpers/common.bash"
with open(path, encoding="utf-8") as file:
    text = file.read()
old = '  run "${opts[@]}" "${CODE_CHECKOUT:-$REPO_ROOT}/bin/$1" "${@:2}"\n}\n'
assert text.count(old) == 1
text = text.replace(old, '''  [[ $1 != hooks/command-guard ]] || times >"$BATS_TEST_TMPDIR.times"
  run "${opts[@]}" "${CODE_CHECKOUT:-$REPO_ROOT}/bin/$1" "${@:2}"
  if [[ $1 == hooks/command-guard ]]; then
    times >>"$BATS_TEST_TMPDIR.times"
    tr '\\n' ' ' <"$BATS_TEST_TMPDIR.times" >>"$REPO_ROOT/calls.log"
    echo "$status" >>"$REPO_ROOT/calls.log"
  fi
}
''')
with open(path, "w", encoding="utf-8") as file:
    file.write(text)
PYTHON
```

`calls.py`, what those calls took:

```python
"""What the guard's calls took in a run: python3 -I calls.py <calls.log>, by exit code."""
import statistics
import sys


def seconds(word):
    minutes, rest = word.rstrip("s").split("m")
    return 60 * int(minutes) + float(rest)


calls = {}
for line in open(sys.argv[1], encoding="ascii"):
    *words, status = line.split()
    assert len(words) == 8, line
    times = list(map(seconds, words))
    # The second line of each `times` is the shell's children, whom `run` starts the guard among.
    calls.setdefault(status, []).append(1000 * (sum(times[6:8]) - sum(times[2:4])))
for status, costs in sorted(calls.items()):
    print(f"{sys.argv[1]}: exit {status}: {len(costs)} calls, CPU ms lowest {min(costs):.1f}, median "
          f"{statistics.median(costs):.1f}, mean {statistics.mean(costs):.1f}, sum {sum(costs) / 1000:.1f} s")
```

`scaled.sh`, CI's seconds, a run a time:

```bash
#!/bin/bash
# The same files' seconds by the repository's own reading of a run, each shard job's scaled to the
# run's median job: bash scaled.sh <run>... Then all the other bats files' together.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p ci
for run; do
  ../../../../tests/shards update --to "$PWD/ci/$run.tsv" "$run" >&2
  awk -F'\t' -v run="$run" '
    $1 ~ /\/(command-guard(-broker|-delete|-kill)?|warm-rules)\.bats$/ { print run, $1, $2; four += $1 !~ /warm/ ? $2 : 0; next }
    $2 ~ /^[0-9]+$/ { rest += $2 }
    END { print run, "the four files", four; print run, "every other file", rest }' "ci/$run.tsv"
done
```

`means.py`, their means:

```python
# The means over CI's runs, from the readings scaled.sh keeps: python3 -I means.py <before,...> <after,...>
import sys
FILES = ['command-guard', 'command-guard-broker', 'command-guard-delete', 'command-guard-kill', 'warm-rules']


def read(run):
    rows = (line.rstrip('\n').split('\t') for line in open(f'ci/{run}.tsv', encoding='utf-8'))
    seconds = {row[0].split('/')[-1].removesuffix('.bats'): row[1] for row in rows if len(row) > 1}
    return [int(seconds.get(name, 0)) for name in FILES]


sides = [[read(run) for run in side.split(',')] for side in sys.argv[1:3]]
print(f'{"mean file-seconds":22} {"before":>8} {"after":>8}  less')
means = [[sum(column) / len(side) for column in zip(*side)] for side in sides]
rows = [(name, b, a) for name, b, a in zip(FILES, *means)]
rows.insert(4, ('the four files', *(sum(side[:4]) for side in means)))
rows.append(('with warm-rules', *(sum(side) for side in means)))
for name, b, a in rows:
    print(f'{name:22} {b:8.0f} {a:8.0f}  ' + (f'{b - a:.0f}, {1 - a / b:.0%}' if b else '-'))
for name, side in zip(('before', 'after'), sides):
    print(f'{name}, the four files in each run:', *(sum(run[:4]) for run in side))
```
