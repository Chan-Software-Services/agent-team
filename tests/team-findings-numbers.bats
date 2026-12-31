#!/usr/bin/env bats
# team findings numbers: how many of a project's tasks in a window fix review notes, how long their
# chains are, what became of the notes and what each look's causes left, counted by a served teamd
# from the ledger.
# crates/team-core/tests/numbers.rs holds the counting cases.

load helpers/common

since=2026-01-01T00:00:00Z
until=2026-01-31T00:00:00Z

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

[proj.pool]
provider = "git"
slots = ["slots/proj/1"]
TOML
  mkdir -p "$TEAM_HOME/tasks"
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  make_team_home >/dev/null
}

# Append one event to the ledger: event <task> <ts> <name> <fields as JSON>
event() {
  jq -cn --arg task "$1" --arg ts "$2" --arg name "$3" --argjson more "$4" \
    '{ts: $ts, task: $task, event: $name} + $more' >>"$TEAM_HOME/ledger.jsonl"
}

# A review's note, left in a proposal: note <source task> <number> <proposal>
note() {
  event "$1" 2026-01-02T00:00:00Z finding-recorded "$(jq -cn \
    --arg finding "$1/2026-01-02T00:00:00Z/$2" --arg proposal "$3" \
    '{finding: $finding, proposal: $proposal, note: "change", design: false}')"
}

# A proposal of proj, which a note's recording always proposes: proposed <proposal>
proposed() {
  event team 2026-01-02T00:00:00Z proposal-proposed "$(jq -cn --arg proposal "$1" \
    '{proposal: $proposal, kind: "work", project: "proj", summary: "s", priority: 3, size: "S",
      body: ("0" * 64)}')"
}

# An approved proposal that holds notes of one source task, kept as patches, and the task that
# opened it: fixes <task> <proposal> <source task> <note numbers...>
fixes() {
  local task=$1 proposal=$2 source=$3 number
  shift 3
  proposed "$proposal"
  event team 2026-01-02T00:00:00Z proposal-approved "{\"proposal\":\"$proposal\",\"by\":\"daniel\"}"
  for number in "$@"; do
    note "$source" "$number" "$proposal"
    event team 2026-01-02T00:00:00Z finding-triaged "$(jq -cn \
      --arg finding "$source/2026-01-02T00:00:00Z/$number" --arg proposal "$proposal" \
      '{finding: $finding, fate: "patch", proposal: $proposal}')"
  done
  event "$task" 2026-01-03T00:00:00Z proposal-opened "{\"proposal\":\"$proposal\"}"
}

# T2 fixes two notes of T1 and T3 the one T2's review left; T2 is reviewed and merged, and T3's
# review left a note nobody has taken.
a_chain_of_three() {
  opened_task T1
  opened_task T2
  opened_task T3
  fixes T2 first T1 1 2
  fixes T3 second T2 1
  event T2 2026-01-04T00:00:00Z review \
    '{"verdict":"pass","head":"abcdef1234567890abcdef1234567890abcdef12"}'
  event T2 2026-01-05T00:00:00Z merged \
    '{"project":"proj","url":"https://github.com/owner/proj/pull/1"}'
  proposed left
  note T3 1 left
  teamd_test_stop
}

@test "the five lines count the fixing tasks, their chains and the notes" {
  a_chain_of_three
  run_bin -0 team findings numbers proj --since "$since" --until "$until"
  assert_equal "$output" "proj, $since to $until
tasks opened: 3; fix review notes: 2 (67%, 50 for each 100 notes recorded); of those, fix notes another such task left: 1
deepest chain: 3 tasks, ending in T3
notes: 4 recorded, 0 marked user, 0 dropped, 0 expired; taken by those tasks: 3, 1 of them left by such tasks (33%); left by their reviews: 2
those tasks: 1 merged, 1 reviews"
}

@test "--json prints the same facts as one team-findings-numbers/1 object" {
  a_chain_of_three
  run_bin -0 --separate-stderr team findings numbers proj --since "$since" --until "$until" --json
  assert_equal "$(jq -cS . <<<"$output")" "$(jq -ncS --arg since "$since" --arg until "$until" '
    {schema: "team-findings-numbers/1", project: "proj", since: $since, until: $until,
     tasks_opened: 3, fix_notes: 2, fix_notes_percent: 67, fix_notes_per_hundred_notes: 50,
     fix_notes_after_another: 1, deepest_chain: 3, deepest_chain_task: "T3", notes_recorded: 4,
     notes_user: 0, notes_dropped: 0, notes_expired: 0, notes_taken: 3, notes_taken_left: 1,
     notes_taken_left_percent: 33, notes_left_by_their_reviews: 2, tasks_merged: 1, reviews: 1,
     looks: []}')"
}

# A cause a look proposes, approved: cause <proposal> <look task>
cause() {
  event team 2026-01-02T00:00:00Z proposal-proposed "$(jq -cn --arg proposal "$1" --arg look "$2" \
    '{proposal: $proposal, kind: "work", project: "proj", summary: "s", priority: 3, size: "S",
      body: ("0" * 64), from: [$look]}')"
  event team 2026-01-02T00:00:00Z proposal-approved "{\"proposal\":\"$1\",\"by\":\"daniel\"}"
}

@test "a line for each look opened in the window says its causes and what their tasks left" {
  opened_task T4 notes-look
  opened_task T5
  cause taken T4
  cause waiting T4
  event T5 2026-01-03T00:00:00Z proposal-opened '{"proposal":"taken"}'
  proposed left
  note T5 1 left
  teamd_test_stop
  run_bin -0 team findings numbers proj --since "$since" --until "$until"
  assert_equal "${#lines[@]}" 6
  assert_equal "${lines[5]}" \
    "look T4, opened 2026-01-01T00:00:00Z: 2 causes, 1 opened as tasks, whose reviews left 1 notes"
  run_bin -0 --separate-stderr team findings numbers proj --since "$since" --until "$until" --json
  assert_equal "$(jq -cS .looks <<<"$output")" \
    '[{"causes":2,"notes_left":1,"opened":"2026-01-01T00:00:00Z","task":"T4","tasks_opened":1}]'
}

@test "with no --until the ledger is read as it stands now" {
  a_chain_of_three
  run_bin -0 --separate-stderr team findings numbers proj --since "$since" --json
  run jq -r --arg until "$until" '[.tasks_opened, .fix_notes, .until > $until] | @csv' <<<"$output"
  assert_equal "$output" "3,2,true"
}

@test "a window with nothing in it prints a dash for what it cannot divide and names no task" {
  a_chain_of_three
  run_bin -0 team findings numbers proj --since 2026-02-01T00:00:00Z --until 2026-02-28T00:00:00Z
  assert_equal "$output" "proj, 2026-02-01T00:00:00Z to 2026-02-28T00:00:00Z
tasks opened: 0; fix review notes: 0 (-, - for each 100 notes recorded); of those, fix notes another such task left: 0
deepest chain: 0 tasks
notes: 0 recorded, 0 marked user, 0 dropped, 0 expired; taken by those tasks: 0, 0 of them left by such tasks (-); left by their reviews: 0
those tasks: 0 merged, 0 reviews"
}

@test "an unknown project is refused by name and a backwards window is a malformed command line" {
  run_bin -1 team findings numbers nosuch --since "$since" --until "$until"
  assert_contains "$output" "unknown project 'nosuch'; known: proj"
  run_bin -2 team findings numbers proj --since "$until" --until "$since"
  assert_contains "$output" "--until is before --since"
}
