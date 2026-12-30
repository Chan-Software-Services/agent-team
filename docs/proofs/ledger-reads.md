---
kind: proof
covers: [bin/lib/ledger-read.sh, bin/lib/ledger-lines.awk, bin/lib/ledger-slice.awk]
task: T1017
verified: 2026-12-28
---

# One read of the ledger costs at least one look at every line, one start of jq, and one parse and one print of each event it answers with

## Metric

The team's scripts read one file, the ledger, a line of JSON for each event.
This says how close five of those reads come to the least they could cost, as `ledger_jq` and `ledger_read` (`bin/lib/ledger-read.sh`) make them.

CPU seconds, user and system with children, of one run of each of five reads on the first 58,997 lines of the team home's ledger:

| Read | What it answers | How a script asks for it |
| - | - | - |
| one task | every event of T995, which is open | `task_events T995` |
| default word | the events that stop merges or give them back | `default_events_json` |
| open | every event of the tasks that are open, or that logged an event that stops merges or gives them back | `ledger_read open open_ledger_events` |
| every event | the events of every task | `ledger_jq ledger_events` |
| nothing | nothing: a program that reads no ledger | `ledger_jq empty` |

Those lines are 17,917,903 bytes, with the SHA-256 `dfe4d38ed37c89f01213cd047004d9357bfeacfc71871dd447db3b75abfbb259`.
The ledger is a private file, so a reader without it can run the same commands on another ledger and get other figures.

"Before" is commit `a45d5ff58`, and "after" is commit `2ec5d6bf9`.
At both, "default word" and "open" took in two more kinds of event, `merge-delegated` and `merge-delegation-withdrawn`, which these reads no longer look for.
The one event the default word's read answered with on those lines is a `merge-delegated`, so its figures below are for that answer, and the read as it is now answers with no event there.

## Model

A read keeps nothing from an earlier one.
It pays for:

- one pass over the ledger's bytes as text, which is the model's price for looking at every line once;
- one start of jq;
- one compile of the definitions its program reaches;
- one parse of each line its answer depends on, which here means each line whose event the answer carries;
- printing the answer.

The shell's own work is free: its functions, its forks and its temporary files.
The costs add up, since the metric is CPU time and not time by the clock.

A read is a jq program by the model, so the start and the compile are given and not argued.
That a read keeps nothing is given too, and the second bound below shows what that costs.

## Bound

**One read that keeps nothing.**

*It must look at every line.*
Take any line of the ledger, and a read that skips it.
Make two ledgers of the same length that differ in that line alone.
In the first it is blank, all spaces.
In the second it is an event padded with spaces to the same length: `{"task":"T995","event":"note"}`, or for the default word `{"task":"T995","event":"merge-default-withdrawn"}`.
The longer of the two is 49 bytes and the ledger's shortest line is 58, so it fits in place of any line.
T995 is open in this ledger and no line closes it, so the second ledger's answer has one event more than the first's, in each of the four reads that take the ledger.
The read has seen the same bytes in both, so it gives one answer for both, and is wrong on one.
So no line may be skipped.
The model prices one look at all the lines as one pass over their bytes; that each single byte must be read is not claimed.

*It must parse and print each event it answers with.*
The answer holds the event's own fields, so a change of a value in the line changes the answer.
In the model only a parse turns a line into values, and only printing puts them in the answer.
Lines that a read parses to learn which tasks are closed or worded, and whose events it does not print, are left out of the bound, which can only make it lower.

So one read costs at least: one pass, one start, one compile, one parse of the answer's lines, one print of the answer.
The program that reads nothing needs no pass, so its bound is the start and the compile.

**A day, whoever asks.**
Let something keep what earlier reads learned, and let only reads look at the ledger.
By the argument above, each new line must still be looked at once before the next answer is given, and parsed once, then or later, before the first answer that carries its event.
Each answer must still be printed each time it is asked for.
So a day costs at least one pass over the lines that came between the last answer before that day and its own last answer, one parse of those among them whose event an answer of that day carries, and one print for each answer given.
No read before that day's could have looked at those lines, so none could have paid for them.
An older line whose event a day's answer is the first to carry may have been parsed on an earlier day, by a read that looked at it and kept its values, so its parse is charged to no one day.
A line logged after a day's last answer is paid for on a later day.
So over many days each line that comes before an answer is looked at once, and each line whose event an answer carries is parsed once.
Something that looked at the ledger between reads could pay for a line on an earlier day than this says, but not for fewer lines over many days.

The distance between the two bounds is the price of keeping nothing: for one read it is the pass over the old lines, the start, the compile and the parse, everything but the print.

The arguments above rest on the model alone.
What each part costs in seconds does not: the prices are measured, in the next section, with the tools this machine has.

## Measurement

The machine runs Linux with jq 1.8.2, GNU Awk 5.4.2, GNU grep 3.12 and Bash 5.3.20.
Each run was made alone, one after another, by `reads.sh` and `floor.sh` under "Scripts", but for the cheaper prices, which say so.

**The five reads**, two rounds, before and after in turn:

```sh
git worktree add --detach before a45d5ff58
git worktree add --detach after 2ec5d6bf9
mkdir home && head -n 58997 "$TEAM_HOME/ledger.jsonl" >home/ledger.jsonl
for round in 1 2; do
  bash reads.sh "$PWD/before" before "$PWD/home"
  bash reads.sh "$PWD/after" after "$PWD/home"
done
```

```
before
 one task
   0.430 user + 0.018 sys, 0.453 wall
 default word
   1.563 user + 0.112 sys, 1.713 wall
 open
   0.663 user + 0.066 sys, 0.753 wall
 every event
   1.623 user + 0.096 sys, 1.734 wall
 nothing
   0.082 user + 0.013 sys, 0.096 wall
after
 one task
   0.048 user + 0.020 sys, 0.055 wall
 default word
   0.183 user + 0.069 sys, 0.218 wall
 open
   0.312 user + 0.087 sys, 0.357 wall
 every event
   1.504 user + 0.098 sys, 1.620 wall
 nothing
   0.007 user + 0.004 sys, 0.012 wall
before
 one task
   0.395 user + 0.015 sys, 0.413 wall
 default word
   1.602 user + 0.106 sys, 1.721 wall
 open
   0.690 user + 0.079 sys, 0.776 wall
 every event
   1.560 user + 0.119 sys, 1.695 wall
 nothing
   0.087 user + 0.009 sys, 0.096 wall
after
 one task
   0.050 user + 0.031 sys, 0.065 wall
 default word
   0.206 user + 0.075 sys, 0.245 wall
 open
   0.290 user + 0.086 sys, 0.337 wall
 every event
   1.564 user + 0.107 sys, 1.684 wall
 nothing
   0.004 user + 0.008 sys, 0.013 wall
```

**The price of each part of the model**, and the bounds they add up to, from the root of the `after` checkout, where `floor.sh <team home> <output directory>` takes the mean of 4 to 100 runs of each part:

```sh
bash floor.sh "$PWD/../home" "$PWD/../out"
```

```
one pass 0.0119, jq started 0.0028, jq started and the contract parsed 0.0037
read     lines     bytes compile  parse  print  BOUND | program  filter  lines kept, program on them
one         72     24385  0.0025 0.0003 0.0003 0.0178 | 0.0073  0.0507  73 0.0073
word         1       328  0.0032 0.0002 0.0000 0.0181 | 0.0074  0.1701  5452 0.0813
open      3661   1225540  0.0046 0.0161 0.0176 0.0530 | 0.1079  0.2096  9852 0.1794
every    54646  16399162  0.0030 0.2202 0.2358 0.4737 | 1.6855  
nothing      0         0  0.0009 0.0006 0.0001 0.0044 | 0.0046  
the filter  both passes  first pass: the search alone  second pass: awk alone
word        0.1692       0.0323                         0.0906
open        0.2137       0.0346                         0.1143
the program's text picked 0.0054
```

`BOUND` is the pass, the start, the compile, the parse and the print.
`program` is the whole program on the answer's lines alone, `filter` is `_ledger_lines`, which `ledger_read` runs before that program to drop lines, without the temporary file it writes them to, and the last two figures are the lines the filter keeps and the program's cost on them.

**Cheaper prices for the pass and the parse**, two rounds, taken later and beside a test suite, on the lines `floor.sh` left in its output directory:

```sh
bash cheaper.sh "$PWD/../home" "$PWD/../out"
```

```
a pass over the ledger: grep for a fixed text 0.0116, wc -l 0.0053, cat 0.0022
jq on every event's lines: fromjson on raw lines 0.2070, its own parse 0.1679
jq on the open tasks' lines: fromjson on raw lines 0.0183, its own parse 0.0157
a pass over the ledger: grep for a fixed text 0.0111, wc -l 0.0050, cat 0.0022
jq on every event's lines: fromjson on raw lines 0.2108, its own parse 0.1681
jq on the open tasks' lines: fromjson on raw lines 0.0188, its own parse 0.0153
```

What makes a figure doubtful:

- The figures by the clock, `wall` in the output above, were taken while other workers' sessions loaded the machine.
  So they say little about the reads, and nothing here rests on them: the metric, the prices, the bounds and the gap are all CPU time.
- The prices are those of one command each, and not shown to be the least.
  The pass is a `grep` for one fixed text, its own start included, since a look that tells nothing about a line finds no event.
  The parse reads each line as raw text first, and jq's own parse is cheaper.
  Take the cheapest pass printed above, a `cat` that tells nothing at all, and for the open tasks and every event lower the parse by the mean difference between the two parses printed: the bounds are then 0.0081, 0.0084, 0.0402 and 0.4231 seconds for the first four reads, and the after figures are 9.2, 32, 9.6 and 3.9 times those and not 4.2, 15, 7.3 and 3.5.
  So the ratios under "Gap" are at the prices in the table, and a cheaper tool would widen them.
- A price under about 0.001 seconds is near what the shell's `time` can tell apart.
  The parse and the print of nothing, 0.0006 and 0.0001, should be 0, so the bound of the read of nothing is taken as its start and compile, 0.0037, and not the 0.0044 printed.
- The compile is priced by running the program on no input, with the definitions `ledger-slice.awk` picks, which may be one too many, so a bound may be too high by part of its compile column, 0.0046 seconds at most.
  With no compile at all, one task's ratio would be 4.9 and not 4.2.
- The two rounds of one read differ by up to 0.040 seconds before and 0.069 after, and one task's after by 0.013 of about 0.075, so no more than two figures of a ratio mean anything.
- Picking the definitions was timed for `ledger_events` alone, and its 0.0054 stands for all five reads.
- The parts are timed apart from the whole reads, so their sum may miss the whole: it is 0.066 seconds too much for every event, and 0.007 for the open tasks.

## Gap

Means of the two rounds, in CPU seconds, and each as a multiple of the bound:

| Read | Bound | Before | After | Before / bound | After / bound |
| - | - | - | - | - | - |
| one task | 0.0178 | 0.429 | 0.0745 | 24 | 4.2 |
| default word | 0.0181 | 1.692 | 0.2665 | 93 | 15 |
| open | 0.0530 | 0.749 | 0.3875 | 14 | 7.3 |
| every event | 0.4737 | 1.699 | 1.6365 | 3.6 | 3.5 |
| nothing | 0.0037 | 0.0955 | 0.0115 | 26 | 3.1 |

No read is at its bound, and the default word's is the furthest from it as a multiple, and every event's in seconds.

**What the gap is made of**, in CPU seconds after.
The figures are measured; what a row's cost is spent on, where the list below says it, is read from the code and not timed, but for the filter's two passes.

| Part | one task | default word | open | every event | nothing |
| - | - | - | - | - | - |
| the filter, beyond one pass | 0.0388 | 0.1582 | 0.1977 | none | none |
| the program on lines the filter kept and the answer does not carry | 0.0000 | 0.0739 | 0.0715 | not timed apart | none |
| the program on the answer's own lines, beyond start, compile, parse and print | 0.0014 | 0.0012 | 0.0668 | 1.2237 | 0.0009 |
| picking the definitions, `ledger-slice.awk` | 0.0054 | 0.0054 | 0.0054 | 0.0054 | 0.0054 |
| the rest: the shell, its forks and temporary file, and the timing's own error | 0.0111 | 0.0097 | -0.0069 | -0.0663 | 0.0015 |
| **the gap** | 0.0567 | 0.2484 | 0.3345 | 1.1628 | 0.0078 |

- **The filter's second pass over the ledger is a part of its row.**
  For the default word and the open tasks the filter reads the ledger twice: once to find which tasks are closed or worded, and once to drop lines.
  The model needs one pass.
  The first pass's search costs 0.032 and 0.035 seconds, and the second pass's `awk`, which looks at the shape of each line, 0.091 and 0.114.
  What is left of the filter, 0.046 and 0.065, is `head` and the pipes that hand each pass the same bytes, and the jq that reads the marks from the first pass.
- **One task's filter is a single pass**, and costs more than the model's because it copies the ledger through a pipe and searches for two texts, one of them the `\u` escape.
- **The program's own work** is what a model of parsing and printing does not price: giving old lines their newer names, making each url canonical, and choosing the open tasks.
  For every event it is nearly all of the gap.
- The two negative figures say that the parts, timed apart, came to more than the whole read did, by 2% for the open tasks and 4% for every event.
  For every event, 0.0119 of the figure is the bound's own pass, which this read makes inside jq and not as a step of its own; without it the parts come to 3% more.
- Parsing the contract file, about 0.0009 seconds a read, is outside the model and so inside the gap.

**The reads that work the repository moves out once.**
One change is not the filter's or the lighter load's: `task_events` worked out the ledger's table of repository moves again for each line, and since `2ec5d6bf9` it does so once.
`reads.sh` on the commit before it, `710c42333`, gave 0.121 and 0.120 CPU seconds for one task, against 0.068 and 0.081 after, so this alone saves about 0.05.

**The price of keeping nothing.**
For one read of the open tasks' events, the bound is 0.0530 and its print is 0.0176, so keeping nothing costs 0.035 seconds a read at the bound.
In the last 30 days that logged an event, this ledger grew by 1,314 lines and 444,158 bytes a day, and on the biggest of them by 4,631 lines and 1,675,008 bytes.
At the prices above, a pass over as many new lines and a parse of them all cost about 0.006 CPU seconds, and 0.024 on the biggest day, so nearly all that a day must cost is printing answers.

## The day's total, an estimate

The metric is one read, because the day's total cannot be reproduced.
Two of the rates it needs are not measured: how long the sweep's watch runs in a day, and how often the Stop hook sweeps.
Every figure here is an estimate, a measured cost times a counted or assumed number of runs:

- The ledger's reads cost about 10,000 CPU seconds a day before, the watch aside, and would cost about 4,000 less after: 2,000 from the filter and 2,000 from the lighter load.
- With 4,000 reads of the open tasks' events a day, they cost about 1,550 CPU seconds after, against about 210 at the bound for reads that keep nothing and about 70 at the bound for a day.
- The watch now sleeps 60 seconds between looks and not 30.
  If it ran all day, that is about 1,140 looks and not 1,870, which saves up to about 7,400 CPU seconds a day.
  This is no part of the metric or of the gap, since it makes reads rarer and not cheaper.

## Scripts

`reads.sh`:

```bash
#!/usr/bin/env bash
# The five reads, one at a time: reads.sh <checkout> <label> <team home>
export TEAM_HOME=$3
cd "$1" || exit 1
source bin/lib/team.sh
TIMEFORMAT='   %U user + %S sys, %R wall'
ledger=$TEAM_HOME/ledger.jsonl
echo "$2"
echo ' one task';  time task_events T995 >/dev/null
echo ' default word'; time default_events_json >/dev/null
if declare -F ledger_read >/dev/null; then echo ' open'; time ledger_read open open_ledger_events -nRc >/dev/null
else echo ' open'; time ledger_jq open_ledger_events -nRc "$ledger" >/dev/null; fi
echo ' every event'; time ledger_jq ledger_events -nRc "$ledger" >/dev/null
echo ' nothing'; time ledger_jq empty -n >/dev/null
```

`floor.sh`:

```bash
#!/usr/bin/env bash
# The price of each part of the model and each read's lower bound, in CPU seconds, user and system:
# floor.sh <team home> <output directory>, run from the root of a checkout.
export TEAM_HOME=$1 LC_ALL=C
work=$2
source bin/lib/team.sh
ledger=$TEAM_HOME/ledger.jsonl
mkdir -p "$work"
base=(jq -L "$TEAM_LIB" --slurpfile contract "$TEAM_LIB/ledger-contract.json" --arg home "$HOME")
TIMEFORMAT='%U %S'

# The mean of <runs> runs, one after another. The output goes to a file, since grep stops at its
# first match when it writes to /dev/null: cpu <runs> <command...>
cpu() {
  local runs=$1 i
  shift
  { time for ((i = 0; i < runs; i++)); do "$@" >"$work/sink" 2>/dev/null; done; } 2>&1 |
    awk -v runs="$runs" '{ printf "%.4f", ($1 + $2) / runs }'
}
sum() { awk "BEGIN { printf \"%.4f\", $1 }"; }

# The lines each answer carries, as the ledger has them.
jq -Rr '. as $l | fromjson? | objects | select(.task == "T995") | $l' "$ledger" >"$work/one"
"${base[@]}" -nRr 'include "ledger"; include "upcast";
  [inputs | . as $l | fromjson? | objects | select((.task | type) == "string") | wire_upcast | {l: $l, task, event}]
  | set_of(.[] | select(.event == "merge-default-restored") | .task) as $restored
  | .[] | select((.event | IN(default_kinds[])) or (.event == "conversation" and $restored[.task])) | .l' "$ledger" >"$work/word"
"${base[@]}" -nRr 'include "ledger"; include "upcast";
  [inputs | . as $l | fromjson? | objects | select((.task | type) == "string") | {l: $l, task, event}]
  | set_of(.[] | select(.event == "closed") | .task) as $closed
  | set_of(.[] | select(.event | IN(default_kinds[])) | .task) as $worded
  | .[] | select(.task | test("^T[1-9][0-9]*$")) | select(($closed[.task] | not) or $worded[.task]) | .l' "$ledger" >"$work/open"
jq -Rr '. as $l | fromjson? | objects | select((.task | type) == "string" and (.task | test("^T[1-9][0-9]*$"))) | $l' "$ledger" >"$work/every"
: >"$work/nothing"

declare -A program=([one]='repo_ends as $ends | inputs | fromjson? | select(type == "object" and .task == $task) | read_event($ends)'
  [word]='ledger_events | default_events' [open]=open_ledger_events [every]=ledger_events [nothing]=empty)
declare -A options=([one]='-cnR --arg task T995' [word]=-nRc [open]=-nRc [every]=-nRc [nothing]=-n)
declare -A mode=([one]=T995 [word]=worded [open]=open)

pass=$(cpu 40 grep -acF 'no such text' "$ledger")
start=$(cpu 100 jq -n empty)
contract=$(cpu 100 jq -n --slurpfile contract "$TEAM_LIB/ledger-contract.json" empty)
echo "one pass $pass, jq started $start, jq started and the contract parsed $contract"
echo 'read     lines     bytes compile  parse  print  BOUND | program  filter  lines kept, program on them'
for read in one word open every nothing; do
  read -ra opts <<<"${options[$read]}"
  text=$(PROGRAM="\$contract[0] as \$contract | ${program[$read]}" awk -f "$TEAM_LIB/ledger-slice.awk" "$TEAM_LIB/ledger.jq")
  run=("${base[@]}" "$text" "${opts[@]}")
  "${run[@]}" "$work/$read" >"$work/$read.answer"
  "${run[@]}" "$ledger" | cmp - "$work/$read.answer" || echo "$read: a different answer"
  runs=40 looked=$pass kept=''
  [[ $read != every ]] || runs=4
  [[ $read != nothing ]] || looked=0
  compile=$(sum "$(cpu 100 "${run[@]}" /dev/null) - $contract")
  parse=$(sum "$(cpu $runs jq -nR 'inputs | fromjson? | empty' "$work/$read") - $start")
  print=$(sum "$(cpu $runs jq -c . "$work/$read.answer") - $(cpu $runs jq empty "$work/$read.answer")")
  if [[ -n ${mode[$read]:-} ]]; then
    _ledger_lines "${mode[$read]}" "$ledger" >"$work/kept"
    kept="$(cpu 20 _ledger_lines "${mode[$read]}" "$ledger")  $(wc -l <"$work/kept") $(cpu 20 "${run[@]}" "$work/kept")"
  fi
  printf '%-7s %6d %9d  %s %s %s %s | %s  %s\n' "$read" "$(wc -l <"$work/$read")" "$(wc -c <"$work/$read")" \
    "$compile" "$parse" "$print" "$(sum "$looked + $start + $compile + $parse + $print")" \
    "$(cpu $runs "${run[@]}" "$work/$read")" "$kept"
done
echo 'the filter  both passes  first pass: the search alone  second pass: awk alone'
for read in word open; do
  # What the filter hands its awk: the marks of the first pass, then the ledger.
  awk() { cat >"$work/second"; }
  _ledger_lines "${mode[$read]}" "$ledger"
  unset -f awk
  words=("${LEDGER_DEFAULT_KINDS[@]/%/\"}")
  [[ $read == word ]] || words+=("$LEDGER_CLOSE_KIND\"")
  search() { _ledger_grep "${words[@]/#/\"}" <"$ledger"; }
  printf '%-7s     %s       %s                         %s\n' "$read" "$(cpu 20 _ledger_lines "${mode[$read]}" "$ledger")" \
    "$(cpu 20 search)" \
    "$(cpu 20 awk -v mode="${mode[$read]}" -v close_kind="$LEDGER_CLOSE_KIND" -f "$TEAM_LIB/ledger-lines.awk" "$work/second")"
done
echo "the program's text picked $(PROGRAM=ledger_events cpu 100 awk -f "$TEAM_LIB/ledger-slice.awk" "$TEAM_LIB/ledger.jq")"
```

`cheaper.sh`:

```bash
#!/usr/bin/env bash
# Cheaper ways to pay for the pass and the parse, in CPU seconds, user and system, two rounds:
# cheaper.sh <team home> <floor.sh's output directory>
export LC_ALL=C
ledger=$1/ledger.jsonl
TIMEFORMAT='%U %S'
cpu() {
  local runs=$1 i
  shift
  { time for ((i = 0; i < runs; i++)); do "$@" >"$work/sink" 2>/dev/null; done; } 2>&1 |
    awk -v runs="$runs" '{ printf "%.4f", ($1 + $2) / runs }'
}
work=$2
for round in 1 2; do
  echo "a pass over the ledger: grep for a fixed text $(cpu 40 grep -acF 'no such text' "$ledger"), wc -l $(cpu 40 wc -l "$ledger"), cat $(cpu 40 cat "$ledger")"
  echo "jq on every event's lines: fromjson on raw lines $(cpu 10 jq -nR 'inputs | fromjson? | empty' "$work/every"), its own parse $(cpu 10 jq -n 'inputs | empty' "$work/every")"
  echo "jq on the open tasks' lines: fromjson on raw lines $(cpu 40 jq -nR 'inputs | fromjson? | empty' "$work/open"), its own parse $(cpu 40 jq -n 'inputs | empty' "$work/open")"
done
```
