#!/usr/bin/env bats
# team-queue notes: a review's queued notes, its plain notes, appended to the task's review-notes
# follow-up item in tasks/queued/ with each note's text copied from the findings file, recorded once
# per review and committed with the index alone; what it queues of a pass and of a findings review,
# the notes it cannot find, the name it takes once an item is opened or left the queue, and its
# refusals.

load helpers/common

head=abcdef1234567890abcdef1234567890abcdef12
second=1234abcd5678ef901234abcd5678ef901234abcd
at=2026-11-15T10:00:00Z

setup() {
  sandbox
  queued=$TEAM_HOME/tasks/queued
  item=$queued/proj-t7-review-notes.md
  mkdir -p "$queued"
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[proj]
repo = "owner/proj"
path = "projects/proj"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
design_watch = true

[proj.pool]
provider = "git"
slots = ["slots/proj/1"]

[other]
repo = "owner/other"
path = "projects/other"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[other.pool]
provider = "git"
slots = ["slots/other/1"]
TOML
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  make_team_home >/dev/null
  opened_task T7
  task_dir=$BATS_TEST_TMPDIR/wt/.scratch/task
  mkdir -p "$task_dir"
  review=$task_dir/review.md
  cat >"$review" <<'MD'
# Review of T7

3. **note**, scope `change`: `bin/a:1`, the first line of three.
It goes on here.

   An indented line after a blank one.

### 5. `note`, scope `change`: the heading's note.
- a bullet of it

7. `path:1` - **note**, scope `before`: the note on old code.
MD
}

# Append a review of <task> to the ledger: reviewed <task> <ts> <verdict> <head> <fields as JSON>
reviewed() {
  jq -cn --arg task "$1" --arg ts "$2" --arg verdict "$3" --arg head "$4" --argjson more "$5" \
    '{ts: $ts, task: $task, event: "review", verdict: $verdict, head: $head} + $more' >>"$TEAM_HOME/ledger.jsonl"
}

# The item's section of the review of <head> at <ts>, from its heading to the next one or its end.
section() {
  awk -v h="## The review of ${1:0:8}," 'index($0, "## ") == 1 { in_it = index($0, h) == 1 } in_it' "$item"
}

# The subject of the team home's last commit, and the paths it changed, on one line each.
last_commit() {
  git -C "${TEAM_HOME:?}" log -1 --format=%s
  git -C "${TEAM_HOME:?}" show --name-only --format= HEAD
}

# The team home's commit and every file under tasks/queued/, so a run that changes nothing shows it.
queue_state() {
  git -C "${TEAM_HOME:?}" rev-parse HEAD
  find "$TEAM_HOME/tasks" -type f -print0 | sort -z | xargs -0r sha256sum
}

@test "notes makes the item of a pass's change and before notes, waiting for the architecture review's triage, each copied from the findings file, and commits it with the index alone" {
  reviewed T7 "$at" pass "$head" '{"change": [3, 5], "before": [7]}'
  run_bin -0 --separate-stderr team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3, 5 and 7 of T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md"
  assert_equal "$stderr" ""
  assert_equal "$(cat "$item")" "---
summary: proj: T7's review notes, the plain notes its PR merged with, for a follow-up
project: proj
priority: 3
size: S
after: T7 merged
from: T7
waits: the next architecture review's triage (bin/lib/architecture)
---
# T7's review notes

## The review of abcdef12, pass

Review: $at, head $head, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch/review.md)

- Note 3 (change): **note**, scope \`change\`: \`bin/a:1\`, the first line of three.
    It goes on here.

       An indented line after a blank one.
- Note 5 (change): \`note\`, scope \`change\`: the heading's note.
    - a bullet of it
- Note 7 (before): \`path:1\` - **note**, scope \`before\`: the note on old code."
  assert_equal "$(last_commit)" "chore: queued notes T7
tasks/queued/index.md
tasks/queued/proj-t7-review-notes.md"
  [[ -z $(git -C "${TEAM_HOME:?}" status --porcelain -- tasks/queued) ]]
  [[ -z $(find "$queued" -name '*.md.*') ]]
  run_bin -0 team-queue index --check
  assert_equal "$output" ""
  assert_contains "$(cat "$queued/index.md")" "## Waiting

- proj-t7-review-notes.md (proj, priority 3, S): proj: T7's review notes, the plain notes its PR merged with, for a follow-up; waits for the next architecture review's triage (bin/lib/architecture), T7 merged"
}

@test "a section appended to an item queued before the waits line adds none and changes none of its keys" {
  printf '%s\n' --- "summary: proj: T7's review notes, the plain notes its PR merged with, for a follow-up" \
    "project: proj" "priority: 3" "size: S" "after: T7 merged" "from: T7" --- "# T7's review notes" >"$item"
  local before
  before=$(cat "$item")
  reviewed T7 "$at" pass "$head" '{"change": [3]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3 of T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md"
  assert_equal "$(cat "$item")" "$before

## The review of abcdef12, pass

Review: $at, head $head, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch/review.md)

- Note 3 (change): **note**, scope \`change\`: \`bin/a:1\`, the first line of three.
    It goes on here.

       An indented line after a blank one."
  [[ $(grep -c '^waits: ' "$item") == 0 ]]
}

@test "a design note's entry is marked as such, found or not, and a plain note's is not" {
  reviewed T7 "$at" findings "$head" '{"change": [3, 5, 4], "before": [7], "sent_back": [3], "design": [5, 7, 4]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 5, 4 and 7 of T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md
note 4 of T7's review of abcdef12 was not found in .scratch/task/review.md: its entry says so"
  assert_equal "$(section "$head" | sed -n '5,$p')" "- Note 5 (change, design): \`note\`, scope \`change\`: the heading's note.
    - a bullet of it
- Note 4 (change, design): not found in .scratch/task/review.md; read it in the review there
- Note 7 (before, design): \`path:1\` - **note**, scope \`before\`: the note on old code."
  # A later review's design list marks only its own notes.
  printf '9. note: plain.\n10. note: designed.\n' >"$task_dir/rereview.md"
  reviewed T7 2026-11-15T11:00:00Z pass "$second" '{"change": [9], "before": [10], "design": [10]}'
  run_bin -0 team-queue notes T7 proj 2026-11-15T11:00:00Z "$task_dir/rereview.md"
  assert_equal "$(section "$second" | sed -n '5,$p')" "- Note 9 (change): note: plain.
- Note 10 (before, design): note: designed."
}

@test "a second review's section is appended, the item's front matter and earlier section kept, and a review already recorded is not written again" {
  reviewed T7 "$at" pass "$head" '{"change": [3]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  # A hand edit of the front matter and the body stays.
  sed -i 's/^priority: 3$/priority: 2/' "$item"
  printf 'A line added by hand.\n' >>"$item"
  local before
  before=$(cat "$item")
  printf '9. note: a later one.\n' >"$task_dir/rereview.md"
  reviewed T7 2026-11-15T11:00:00Z pass "$second" '{"change": [9]}'
  run_bin -0 team-queue notes T7 proj 2026-11-15T11:00:00Z "$task_dir/rereview.md"
  assert_equal "$output" "recorded notes 9 of T7's review of 1234abcd in tasks/queued/proj-t7-review-notes.md"
  assert_equal "$(cat "$item")" "$before

## The review of 1234abcd, pass

Review: 2026-11-15T11:00:00Z, head $second, .scratch/task/rereview.md (archived at T7's close as tasks/T7/scratch/rereview.md)

- Note 9 (change): note: a later one."
  assert_equal "$(git -C "${TEAM_HOME:?}" log --format=%s -2)" "chore: queued notes T7
chore: queued notes T7"
  # Either review again changes and commits nothing, also once the item is opened.
  local state
  state=$(queue_state)
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "already recorded T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md"
  run_bin -0 team-queue notes T7 proj 2026-11-15T11:00:00Z -
  assert_equal "$output" "already recorded T7's review of 1234abcd in tasks/queued/proj-t7-review-notes.md"
  assert_equal "$(queue_state)" "$state"
  sed -i 's/^from: T7$/&\nopened: T7/' "$item"
  state=$(queue_state)
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "already recorded T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md"
  assert_equal "$(queue_state)" "$state"
}

@test "a note's number is matched whole at a line's start with the word note, and its block ends at the next heading or numbered item, cut at 40 lines" {
  {
    echo '13. **note**: not note 3.'
    echo '3. Fixed: footnotes are not it.'
    echo '####### 3. note: seven hashes are no heading.'
    echo '   3. note: indented, so no item.'
    echo '## 3. NOTE: the third.'
    echo 'its line'
    echo '   12. an indented number is part of it'
    echo '## A heading ends it'
    echo 'not of note 3'
    echo '4. note: ends at a numbered item.'
    echo 'its line'
    echo
    echo '13. **note**: the thirteenth.'
    printf 'with a carriage return\r\n'
    echo '#a line starting with a hash ends it'
    echo '6. note: forty lines.'
    local i
    for i in $(seq 2 40); do echo "line $i"; done
    echo
    echo '8. note: forty-one lines.'
    for i in $(seq 2 41); do echo "line $i"; done
  } >"$review"
  reviewed T7 "$at" pass "$head" '{"change": [3, 4, 13, 6, 8]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  local forty
  forty=$(seq 2 40 | sed 's/^/    line /')
  assert_equal "$(section "$head" | sed -n '5,$p')" "- Note 3 (change): NOTE: the third.
    its line
       12. an indented number is part of it
- Note 4 (change): note: ends at a numbered item.
    its line
- Note 13 (change): **note**: not note 3.
- Note 6 (change): note: forty lines.
$forty
- Note 8 (change): note: forty-one lines.
$forty
    (cut at 40 lines; read the rest in the review)"
}

@test "a note's number may be bold, as **<n>.**, **<n>**. or **<n>. with the bold running on, after a heading marker too, and each such item ends the block before it" {
  {
    echo '**3.** `bin/a:1`: **note**, the dot inside the bold.'
    echo 'its line'
    echo '**4**. **note**: the dot after the bold.'
    echo 'its line'
    echo '**5. `note`, the bold runs on.** The rest.'
    echo 'its line'
    echo '### **6.** note: under a heading.'
    echo '## **7. note: a bold heading**'
    echo '9. note: ends at each bold form.'
    echo '**10.** not of note 9.'
    echo '11. note: the next.'
    echo '**12**. not of note 11.'
    echo '13. note: and the third.'
    echo '**14. not of note 13.**'
    echo '- **15.** note: a list item starts nothing.'
    echo '**15** note: no dot, no item.'
    echo '**15.**note: no space, no item.'
    echo '**115.** note: another number.'
    echo '15. note: the fifteenth.'
    echo '**bold** and **2026.**, in a line of its own, are part of it'
  } >"$review"
  reviewed T7 "$at" pass "$head" '{"change": [3, 4, 5, 6, 7, 9, 11, 13, 15]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$(section "$head" | sed -n '5,$p')" '- Note 3 (change): `bin/a:1`: **note**, the dot inside the bold.
    its line
- Note 4 (change): **note**: the dot after the bold.
    its line
- Note 5 (change): **`note`, the bold runs on.** The rest.
    its line
- Note 6 (change): note: under a heading.
- Note 7 (change): **note: a bold heading**
- Note 9 (change): note: ends at each bold form.
- Note 11 (change): note: the next.
- Note 13 (change): note: and the third.
- Note 15 (change): note: the fifteenth.
    **bold** and **2026.**, in a line of its own, are part of it'
}

@test "a review that numbers every finding in bold has its notes queued with their text, a design note too" {
  cat >"$review" <<'MD'
# Review of T7

## Standards

**3.** `docs/a.md:22` and the header of `bin/a` (lines 1-5): **note**, scope **change**.
The header says less than the code does.

**4.** `bin/a:30`: **fix**, scope **change**.
Not a note.

**5.** `bin/b:45`, the second reader of the list: **note: design**, scope **change**.
Two readers each keep the list.

## Spec

**8.** `bin/c:85`: **note**, scope **before**.
Old code.
MD
  reviewed T7 "$at" pass "$head" '{"change": [3, 5], "before": [8], "design": [5]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3, 5 and 8 of T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md"
  assert_equal "$(section "$head" | sed -n '5,$p')" '- Note 3 (change): `docs/a.md:22` and the header of `bin/a` (lines 1-5): **note**, scope **change**.
    The header says less than the code does.
- Note 5 (change, design): `bin/b:45`, the second reader of the list: **note: design**, scope **change**.
    Two readers each keep the list.
- Note 8 (before): `bin/c:85`: **note**, scope **before**.
    Old code.'
}

@test "a note with no line of it, a file of - and a file that cannot be read give entries saying so, and the section is still written" {
  printf '3. note: found.\n4. a finding with no such word.\n' >"$review"
  reviewed T7 "$at" pass "$head" '{"change": [3, 4], "before": [5]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3, 4 and 5 of T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md
note 4 of T7's review of abcdef12 was not found in .scratch/task/review.md: its entry says so
note 5 of T7's review of abcdef12 was not found in .scratch/task/review.md: its entry says so"
  assert_equal "$(section "$head" | sed -n '5,$p')" "- Note 3 (change): note: found.
- Note 4 (change): not found in .scratch/task/review.md; read it in the review there
- Note 5 (before): not found in .scratch/task/review.md; read it in the review there"

  # No file at all, a missing one, a directory and, unless root reads it anyway, one with no read.
  local unread=$task_dir/unread.md ts n=0 file shown line
  printf '3. note: unread.\n' >"$unread"
  chmod 000 "$unread"
  local -a files=(- "$task_dir/gone.md" "$task_dir")
  ((EUID == 0)) || files+=("$unread")
  for file in "${files[@]}"; do
    n=$((n + 1))
    ts=2026-11-15T11:0$n:00Z
    reviewed T7 "$ts" pass "$n$second" '{"change": [3]}'
    case $file in
      -) shown=- ;;
      "$task_dir") shown=${task_dir/#"$HOME/"/"~/"} ;;
      *) shown=.scratch/task/${file##*/} ;;
    esac
    run_bin -0 --separate-stderr team-queue notes T7 proj "$ts" "$file"
    assert_equal "$stderr" ""
    assert_contains "$output" "note 3 of T7's review of ${n}1234abc was not found in $shown: its entry says so"
    line=$(section "$n$second")
    assert_contains "$line" "- Note 3 (change): not found in $shown; read it in the review there"
    case $file in
      - | "$task_dir") assert_contains "$line" "Review: $ts, head $n$second, $shown"$'\n' ;;
      *) assert_contains "$line" "Review: $ts, head $n$second, $shown (archived at T7's close as tasks/T7/scratch/${file##*/})" ;;
    esac
  done
}

@test "a findings review queues the plain notes it did not send back, change and before ones, and a review with nothing to queue writes nothing" {
  # A number an old line holds as a string is the same number.
  reviewed T7 "$at" findings "$head" '{"change": [3, 5], "before": ["7", "9"], "sent_back": [3, 9]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 5 and 7 of T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md"
  assert_contains "$(cat "$item")" "## The review of abcdef12, findings"
  assert_equal "$(section "$head" | sed -n '5,$p')" "- Note 5 (change): \`note\`, scope \`change\`: the heading's note.
    - a bullet of it
- Note 7 (before): \`path:1\` - **note**, scope \`before\`: the note on old code."

  # A findings review with only change notes, a pass with none and an old line with no lists.
  reviewed T7 2026-11-15T11:00:00Z findings "$second" '{"change": [3], "sent_back": [3], "before": []}'
  reviewed T7 2026-11-15T12:00:00Z pass "$second" '{"change": [], "before": []}'
  reviewed T7 2026-11-15T13:00:00Z pass "$second" '{}'
  local state ts
  state=$(queue_state)
  for ts in 2026-11-15T11:00:00Z 2026-11-15T12:00:00Z 2026-11-15T13:00:00Z; do
    run_bin -0 team-queue notes T7 proj "$ts" "$review"
    assert_equal "$output" "T7's review of 1234abcd queues no note"
  done
  assert_equal "$(queue_state)" "$state"
}

@test "an item of the name that a task opened or that left the queue takes the next free name, and one there not opened is appended to" {
  mkdir -p "$TEAM_HOME/tasks/T9/queued"
  printf -- '---\nopened: T9\n---\n# moved\n' >"$TEAM_HOME/tasks/T9/queued/proj-t7-review-notes.md"
  printf -- '---\nsummary: x\nopened: T8\n---\n# taken\n' >"$queued/proj-t7-review-notes-2.md"
  reviewed T7 "$at" pass "$head" '{"change": [3]}'
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3 of T7's review of abcdef12 in tasks/queued/proj-t7-review-notes-3.md"
  assert_equal "$(head -n 1 "$queued/proj-t7-review-notes-3.md")" "---"
  [[ ! -e $item ]]
  assert_equal "$(last_commit)" "chore: queued notes T7
tasks/queued/index.md
tasks/queued/proj-t7-review-notes-3.md"
  # The one not opened is appended to, though an "opened:" line stands in its body.
  printf 'opened: T5 is a line of the body.\n' >>"$queued/proj-t7-review-notes-3.md"
  reviewed T7 2026-11-15T11:00:00Z pass "$second" '{"change": [5]}'
  run_bin -0 team-queue notes T7 proj 2026-11-15T11:00:00Z "$review"
  assert_equal "$output" "recorded notes 5 of T7's review of 1234abcd in tasks/queued/proj-t7-review-notes-3.md"
}

@test "reviews of one task in two projects each get their own item, an added project's naming its own archive folder, and only a design_watch project's waits for the triage" {
  # Both logged at one time: each project's is the review its reviewer's launch names.
  jq -cn --arg ts "$at" --arg head "$head" --arg second "$second" '
    {ts: $ts, task: "T7", event: "launch", role: "reviewer", session: "a0000001", project: "proj"},
    {ts: $ts, task: "T7", event: "launch", role: "reviewer", session: "a0000002", project: "other"},
    {ts: $ts, task: "T7", event: "review", verdict: "pass", head: $head, change: [3]},
    {ts: $ts, task: "T7", event: "done", role: "reviewer", session: "a0000001"},
    {ts: $ts, task: "T7", event: "review", verdict: "pass", head: $second, change: [5]},
    {ts: $ts, task: "T7", event: "done", role: "reviewer", session: "a0000002"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-queue notes T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3 of T7's review of abcdef12 in tasks/queued/proj-t7-review-notes.md"
  run_bin -0 team-queue notes T7 other "$at" "$review"
  assert_equal "$output" "recorded notes 5 of T7's review of 1234abcd in tasks/queued/other-t7-review-notes.md"
  assert_contains "$(cat "$queued/other-t7-review-notes.md")" \
    "Review: $at, head $second, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch-other/review.md)"
  assert_contains "$(cat "$queued/other-t7-review-notes.md")" "project: other"
  # Only a project with design_watch holds its item for the architecture review's triage.
  assert_contains "$(cat "$queued/proj-t7-review-notes.md")" "from: T7
waits: the next architecture review's triage (bin/lib/architecture)
---"
  assert_contains "$(cat "$queued/other-t7-review-notes.md")" "from: T7
---"
  [[ $(cat "$queued/other-t7-review-notes.md") != *waits:* ]]
}

@test "notes refuses a review the ledger does not hold, an unknown project and a task never opened, writing nothing" {
  reviewed T7 "$at" pass "$head" '{"change": [3]}'
  reviewed T8 "$at" pass "$head" '{"change": [3]}'
  local state
  state=$(queue_state)
  run_bin -1 --separate-stderr team-queue notes T7 proj 2026-11-15T09:00:00Z "$review"
  assert_equal "$stderr" "team-queue: T7 has no review logged at 2026-11-15T09:00:00Z"
  run_bin -1 --separate-stderr team-queue notes T7 nope "$at" "$review"
  assert_equal "$stderr" "team-project: unknown project 'nope'; known: proj, other"
  run_bin -1 --separate-stderr team-queue notes T8 proj "$at" "$review"
  assert_equal "$stderr" "team-queue: T8 has no opened in the ledger"
  assert_equal "$output" ""
  assert_equal "$(queue_state)" "$state"
  run_bin -2 team-queue notes T7 proj "$at"
  run_bin -2 team-queue notes T7 proj "$at" "$review" extra
  run_bin -2 --separate-stderr team-queue notes 7 proj "$at" "$review"
  assert_equal "$stderr" "team-queue: task must look like T<n>, got '7'"
  assert_equal "$(queue_state)" "$state"
}

@test "notes is refused to a worker and an assistant session, and --help documents it" {
  reviewed T7 "$at" pass "$head" '{"change": [3]}'
  worker_refused team-queue "edits no records" notes T7 proj "$at" "$review"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-queue notes T7 proj "$at" "$review"
  assert_equal "$stderr" "team-queue: an assistant session edits no records: that is the coordinator's; send it your message"
  [[ ! -e $item ]]
  run_bin -0 team-queue --help
  assert_contains "$output" "team-queue notes T<n> <project> <review ts> <findings file or ->"
  assert_contains "$output" "(cut at 40 lines; read the rest in the review)"
  assert_contains "$output" "waits: the next architecture review's triage (bin/lib/architecture)"
  assert_contains "$output" '"- Note <n> (<change or before>, design): <the note'
}
