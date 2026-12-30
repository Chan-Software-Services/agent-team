#!/usr/bin/env bats
# team findings: a review's queued notes, its plain notes, recorded by teamd as findings in the
# task's review-notes proposal, its body in the proposals store with each note's text copied from
# the findings file, once per review; in a design_watch project the proposal waits, Proposed, on
# the architecture review's triage, in another it is approved by rule and its findings kept (T713),
# and tests/team-open.bats drives a notes_look project's two proposals;
# triage and list; what it records of a pass and of a findings review, the notes it cannot find,
# and its refusals. crates/team-core/tests/findings.rs holds the note matching, cut and name cases.

load helpers/common

head=abcdef1234567890abcdef1234567890abcdef12
second=1234abcd5678ef901234abcd5678ef901234abcd
at=2026-11-15T10:00:00Z

setup() {
  sandbox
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
  mkdir -p "$TEAM_HOME/tasks"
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

# Append a review of <task> to the ledger and stop the test's teamd, so the next call starts one
# that reads it: reviewed <task> <ts> <verdict> <head> <fields as JSON>
reviewed() {
  jq -cn --arg task "$1" --arg ts "$2" --arg verdict "$3" --arg head "$4" --argjson more "$5" \
    '{ts: $ts, task: $task, event: "review", verdict: $verdict, head: $head} + $more' >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# The ledger's proposal and finding events, one per line, with no ts or chain fields.
recorded() {
  jq -c 'select(.event | test("^(proposal|finding)-")) | del(.ts, .v, .writer, .prev, .writer, .machine)' \
    "$TEAM_HOME/ledger.jsonl"
}

# The body of <proposal> as the store keeps it, from the last event that set it.
body() {
  local hash
  hash=$(jq -r --arg p "$1" 'select(.proposal == $p and .body) | .body' "$TEAM_HOME/ledger.jsonl" | tail -n 1)
  cat "$TEAM_HOME/proposals/$hash.md"
}

# The body's section of the review of <head>, from its heading to the next one or its end.
section() {
  body "${2:-proj-t7-review-notes}" | awk -v h="## The review of ${1:0:8}," 'index($0, "## ") == 1 { in_it = index($0, h) == 1 } in_it'
}

# The ledger's lines and the team home's files, so a run that changes nothing shows it.
records_state() {
  cat "$TEAM_HOME/ledger.jsonl"
  find "$TEAM_HOME/proposals" "$TEAM_HOME/tasks" -type f -print0 2>/dev/null | sort -z | xargs -0r sha256sum
}

@test "record makes a design_watch project's proposal of a pass's change and before notes, waiting Proposed for the architecture review's triage, each note copied from the findings file and pending" {
  reviewed T7 "$at" pass "$head" '{"change": [3, 5], "before": [7]}'
  run_bin -0 --separate-stderr team findings record T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3, 5 and 7 of T7's review of abcdef12 in proposal proj-t7-review-notes"
  assert_equal "$stderr" ""
  local hash
  hash=$(jq -r 'select(.event == "proposal-proposed") | .body' "$TEAM_HOME/ledger.jsonl")
  assert_equal "$(recorded)" "$(jq -cn --arg hash "$hash" --arg at "$at" '
    {task: "team", event: "proposal-proposed", proposal: "proj-t7-review-notes", kind: "review-notes",
     project: "proj", summary: "proj: T7'\''s review notes, the plain notes its PR merged with, for a follow-up",
     priority: 3, size: "S", body: $hash, after: ["T7 merged"], from: ["T7"]},
    ({task: "T7", event: "finding-recorded", finding: "T7/\($at)/\(3, 5, 7)",
      proposal: "proj-t7-review-notes", design: false} | .note = (if (.finding | endswith("/7")) then "before" else "change" end))' |
    jq -c 'if .event == "finding-recorded" then {task, event, finding, proposal, note, design} else . end')"
  assert_equal "$(body proj-t7-review-notes)" "# T7's review notes

## The review of abcdef12, pass

Review: $at, head $head, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch/review.md)

- Note 3 (change): **note**, scope \`change\`: \`bin/a:1\`, the first line of three.
    It goes on here.

       An indented line after a blank one.
- Note 5 (change): \`note\`, scope \`change\`: the heading's note.
    - a bullet of it
- Note 7 (before): \`path:1\` - **note**, scope \`before\`: the note on old code."
  [[ ! -e $TEAM_HOME/tasks/queued ]]
  run_bin -0 team findings list --pending
  assert_equal "$output" "T7/$at/3 pending (change) in proj-t7-review-notes: **note**, scope \`change\`: \`bin/a:1\`, the first line of three.
T7/$at/5 pending (change) in proj-t7-review-notes: \`note\`, scope \`change\`: the heading's note.
T7/$at/7 pending (before) in proj-t7-review-notes: \`path:1\` - **note**, scope \`before\`: the note on old code."
  run_bin -0 team findings list --pending --json
  assert_equal "$(jq -c '[.findings[] | [.finding, .state, .proposal_state, .project, .head]]' <<<"$output")" \
    "[[\"T7/$at/3\",\"pending\",\"proposed\",\"proj\",\"abcdef12\"],[\"T7/$at/5\",\"pending\",\"proposed\",\"proj\",\"abcdef12\"],[\"T7/$at/7\",\"pending\",\"proposed\",\"proj\",\"abcdef12\"]]"
}

@test "a design_watch project's user note stays in the one proposal with its mark, and a user number that is no plain note is ignored" {
  reviewed T7 "$at" pass "$head" '{"change": [3, 5], "before": [7], "user": [3, 9]}'
  run_bin -0 team findings record T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3, 5 and 7 of T7's review of abcdef12 in proposal proj-t7-review-notes"
  assert_equal "$(recorded | jq -c 'select(.event == "finding-recorded") | [.proposal, .user]')" \
    '["proj-t7-review-notes",true]
["proj-t7-review-notes",null]
["proj-t7-review-notes",null]'
  run_bin -0 team findings list --pending
  assert_equal "${lines[0]}" "T7/$at/3 pending (change, user) in proj-t7-review-notes: **note**, scope \`change\`: \`bin/a:1\`, the first line of three."
  assert_equal "${lines[1]}" "T7/$at/5 pending (change) in proj-t7-review-notes: \`note\`, scope \`change\`: the heading's note."
}

@test "T713: another project's proposal is approved by rule and its findings kept, so nothing waits on a triage it never gets" {
  # Both logged at one time: each project's is the review its reviewer's launch names.
  jq -cn --arg ts "$at" --arg head "$head" --arg second "$second" '
    {ts: $ts, task: "T7", event: "launch", role: "reviewer", session: "a0000001", project: "proj", worktree: "/w/7", toolkits: []},
    {ts: $ts, task: "T7", event: "launch", role: "reviewer", session: "a0000002", project: "other", worktree: "/w/7", toolkits: []},
    {ts: $ts, task: "T7", event: "review", verdict: "pass", head: $head, change: [3]},
    {ts: $ts, task: "T7", event: "done", role: "reviewer", session: "a0000001"},
    {ts: $ts, task: "T7", event: "review", verdict: "pass", head: $second, change: [5]},
    {ts: $ts, task: "T7", event: "done", role: "reviewer", session: "a0000002"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team findings record T7 other "$at" "$review"
  assert_equal "$output" "recorded notes 5 of T7's review of 1234abcd in proposal other-t7-review-notes"
  assert_equal "$(recorded | jq -c '[.event, .proposal, .by // .fate // .finding]')" "[\"proposal-proposed\",\"other-t7-review-notes\",null]
[\"proposal-approved\",\"other-t7-review-notes\",\"rule\"]
[\"finding-recorded\",\"other-t7-review-notes\",\"T7/$at/5\"]
[\"finding-triaged\",\"other-t7-review-notes\",\"patch\"]"
  assert_contains "$(body other-t7-review-notes)" \
    "Review: $at, head $second, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch-other/review.md)"
  run_bin -0 team findings list --pending
  assert_equal "$output" "No finding is pending."
  run_bin -0 team findings list
  assert_equal "$output" "T7/$at/5 kept as patch (change) in other-t7-review-notes: \`note\`, scope \`change\`: the heading's note."
  # The design_watch project's review of the same time waits on the triage.
  run_bin -0 team findings record T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3 of T7's review of abcdef12 in proposal proj-t7-review-notes"
  run_bin -0 team findings list --pending --json
  assert_equal "$(jq -c '[.findings[] | [.finding, .proposal_state]]' <<<"$output")" "[[\"T7/$at/3\",\"proposed\"]]"
}

@test "a second review's section is appended by an amend, and a review already recorded is not written again" {
  reviewed T7 "$at" pass "$head" '{"change": [3]}'
  run_bin -0 team findings record T7 proj "$at" "$review"
  local before
  before=$(body proj-t7-review-notes)
  printf '9. note: a later one.\n' >"$task_dir/rereview.md"
  reviewed T7 2026-11-15T11:00:00Z pass "$second" '{"change": [9]}'
  run_bin -0 team findings record T7 proj 2026-11-15T11:00:00Z "$task_dir/rereview.md"
  assert_equal "$output" "recorded notes 9 of T7's review of 1234abcd in proposal proj-t7-review-notes"
  assert_equal "$(body proj-t7-review-notes)" "$before

## The review of 1234abcd, pass

Review: 2026-11-15T11:00:00Z, head $second, .scratch/task/rereview.md (archived at T7's close as tasks/T7/scratch/rereview.md)

- Note 9 (change): note: a later one."
  assert_equal "$(recorded | jq -r .event | sort | uniq -c | awk '{print $2, $1}')" "finding-recorded 2
proposal-amended 1
proposal-proposed 1"
  local state
  state=$(records_state)
  run_bin -0 team findings record T7 proj "$at" "$review"
  assert_equal "$output" "already recorded T7's review of abcdef12 in proposal proj-t7-review-notes"
  run_bin -0 team findings record T7 proj 2026-11-15T11:00:00Z -
  assert_equal "$output" "already recorded T7's review of 1234abcd in proposal proj-t7-review-notes"
  assert_equal "$(records_state)" "$state"
}

@test "a note with no line of it, a file of - and a file that cannot be read give entries saying so, and the notes are still recorded" {
  printf '3. note: found.\n4. a finding with no such word.\n' >"$review"
  reviewed T7 "$at" pass "$head" '{"change": [3, 4], "before": [5], "design": [5]}'
  run_bin -0 team findings record T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 3, 4 and 5 of T7's review of abcdef12 in proposal proj-t7-review-notes
note 4 of T7's review of abcdef12 was not found in .scratch/task/review.md: its entry says so
note 5 of T7's review of abcdef12 was not found in .scratch/task/review.md: its entry says so"
  assert_equal "$(section "$head" | sed -n '5,$p')" "- Note 3 (change): note: found.
- Note 4 (change): not found in .scratch/task/review.md; read it in the review there
- Note 5 (before, design): not found in .scratch/task/review.md; read it in the review there"
  run_bin -0 team findings list --json
  assert_equal "$(jq -c '[.findings[] | [.number, .design, .text]]' <<<"$output")" \
    '[[3,false,"note: found."],[4,false,"not found in .scratch/task/review.md; read it in the review there"],[5,true,"not found in .scratch/task/review.md; read it in the review there"]]'

  # No file at all, a missing one and, unless root reads it anyway, one with no read.
  local unread=$task_dir/unread.md ts n=0 file shown
  printf '3. note: unread.\n' >"$unread"
  chmod 000 "$unread"
  local -a files=(- "$task_dir/gone.md")
  ((EUID == 0)) || files+=("$unread")
  for file in "${files[@]}"; do
    n=$((n + 1))
    ts=2026-11-15T11:0$n:00Z
    reviewed T7 "$ts" pass "$n$second" '{"change": [3]}'
    case $file in
      -) shown=- ;;
      *) shown=.scratch/task/${file##*/} ;;
    esac
    run_bin -0 --separate-stderr team findings record T7 proj "$ts" "$file"
    assert_equal "$stderr" ""
    assert_contains "$output" "note 3 of T7's review of ${n}1234abc was not found in $shown: its entry says so"
    assert_contains "$(section "$n$second")" "- Note 3 (change): not found in $shown; read it in the review there"
  done
}

@test "a findings review records the plain notes it did not send back, and a review with nothing to record writes nothing" {
  reviewed T7 "$at" findings "$head" '{"change": [3, 5], "before": ["7", "9"], "sent_back": [3, 9]}'
  run_bin -0 team findings record T7 proj "$at" "$review"
  assert_equal "$output" "recorded notes 5 and 7 of T7's review of abcdef12 in proposal proj-t7-review-notes"
  assert_contains "$(body proj-t7-review-notes)" "## The review of abcdef12, findings"

  reviewed T7 2026-11-15T11:00:00Z findings "$second" '{"change": [3], "sent_back": [3], "before": []}'
  reviewed T7 2026-11-15T12:00:00Z pass "$second" '{"change": [], "before": []}'
  reviewed T7 2026-11-15T13:00:00Z pass "$second" '{}'
  local state ts
  state=$(records_state)
  for ts in 2026-11-15T11:00:00Z 2026-11-15T12:00:00Z 2026-11-15T13:00:00Z; do
    run_bin -0 team findings record T7 proj "$ts" "$review"
    assert_equal "$output" "T7's review of 1234abcd queues no note"
  done
  assert_equal "$(records_state)" "$state"
}

@test "triage keeps a pending finding in a proposal or lets it go, once, and refuses a fate that does not fit" {
  reviewed T7 "$at" pass "$head" '{"change": [3, 5], "before": [7]}'
  run_bin -0 team findings record T7 proj "$at" "$review"
  run_bin -0 team findings triage "T7/$at/3" patch proj-t7-review-notes
  assert_equal "$output" "kept finding T7/$at/3 as patch in proposal proj-t7-review-notes"
  run_bin -0 team findings triage "T7/$at/5" drop
  assert_equal "$output" "let go finding T7/$at/5"
  local state
  state=$(records_state)
  run_bin -1 --separate-stderr team findings triage "T7/$at/5" drop
  assert_equal "$stderr" "finding T7/$at/5 has its fate already"
  run_bin -1 --separate-stderr team findings triage "T7/$at/7" design nope-proposal
  assert_equal "$stderr" "proposal nope-proposal was never proposed"
  run_bin -1 --separate-stderr team findings triage "T7/$at/9" drop
  assert_equal "$stderr" "finding T7/$at/9 was never recorded"
  assert_equal "$(records_state)" "$state"
  run_bin -0 team findings list
  assert_equal "$output" "T7/$at/3 kept as patch (change) in proj-t7-review-notes: **note**, scope \`change\`: \`bin/a:1\`, the first line of three.
T7/$at/5 let-go as drop (change) in proj-t7-review-notes: \`note\`, scope \`change\`: the heading's note.
T7/$at/7 pending (before) in proj-t7-review-notes: \`path:1\` - **note**, scope \`before\`: the note on old code."
  run_bin -2 team findings triage "T7/$at/7" patch
  run_bin -2 team findings triage "T7/$at/7" drop proj-t7-review-notes
}

@test "triage names a patch's pattern, which list shows, and refuses one of another fate or of no slug" {
  reviewed T7 "$at" pass "$head" '{"change": [3, 5]}'
  run_bin -0 team findings record T7 proj "$at" "$review"
  run_bin -0 team findings triage "T7/$at/3" patch proj-t7-review-notes --pattern lost-wake
  assert_equal "$(jq -r 'select(.event == "finding-triaged") | .pattern' "$TEAM_HOME/ledger.jsonl")" lost-wake
  local state
  state=$(records_state)
  run_bin -1 --separate-stderr team findings triage "T7/$at/5" patch proj-t7-review-notes --pattern 'Lost wake'
  assert_equal "$stderr" "a pattern is a slug of lower-case letters, digits and hyphens, not 'Lost wake'"
  run_bin -2 team findings triage "T7/$at/5" drop --pattern lost-wake
  run_bin -2 team findings triage "T7/$at/5" design proj-t7-review-notes --pattern lost-wake
  assert_equal "$(records_state)" "$state"
  run_bin -0 team findings list
  assert_equal "${lines[0]}" "T7/$at/3 kept as patch (change) in proj-t7-review-notes, pattern lost-wake: **note**, scope \`change\`: \`bin/a:1\`, the first line of three."
  run_bin -0 team findings list --json
  assert_equal "$(jq -r '.findings | map(.pattern // "-") | join(" ")' <<<"$output")" "lost-wake -"
}

@test "record refuses a review the ledger does not hold, an unknown project and a task never opened, writing nothing" {
  reviewed T7 "$at" pass "$head" '{"change": [3]}'
  reviewed T8 "$at" pass "$head" '{"change": [3]}'
  local state
  state=$(records_state)
  run_bin -1 --separate-stderr team findings record T7 proj 2026-11-15T09:00:00Z "$review"
  assert_equal "$stderr" "T7 has no review logged at 2026-11-15T09:00:00Z"
  run_bin -1 --separate-stderr team findings record T7 nope "$at" "$review"
  assert_equal "$stderr" "unknown project 'nope'; known: proj, other"
  run_bin -1 --separate-stderr team findings record T8 proj "$at" "$review"
  assert_equal "$stderr" "T8 has no opened in the ledger"
  assert_equal "$output" ""
  run_bin -2 team findings record T7 proj "$at"
  run_bin -2 team findings record T7 proj "$at" "$review" extra
  run_bin -2 team findings record 7 proj "$at" "$review"
  run_bin -2 team findings record T7 proj yesterday "$review"
  assert_equal "$(records_state)" "$state"
}

@test "record and triage are refused to a worker session, and --help documents them" {
  reviewed T7 "$at" pass "$head" '{"change": [3]}'
  refuses_workers "keeps no findings" "$REPO_ROOT/bin/team" findings record T7 proj "$at" "$review"
  refuses_workers "keeps no findings" "$REPO_ROOT/bin/team" findings triage "T7/$at/3" drop
  run_bin -0 team findings record --help=full
  assert_contains "$output" "In a project that sets design_watch the proposal stays proposed and its findings pending"
  assert_contains "$output" "A finding left pending 14 days after its review expires at a heartbeat mark."
  run_bin -0 team findings list --help=full
  assert_contains "$output" "--pending"
  # A finding comes before triage's commands, in each usage line, as the command takes it.
  run_bin -0 team findings --help
  assert_contains "$output" "  team findings triage <FINDING> <command>"
  run_bin -0 team findings triage --help
  assert_contains "$output" "  team findings triage <FINDING> patch [--pattern <SLUG>] <PROPOSAL>"
  assert_contains "$output" "  team findings triage <FINDING> drop"
}
