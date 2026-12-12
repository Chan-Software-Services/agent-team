#!/usr/bin/env bats
# team queue take and tidy: linking proposals to the task that builds them, a proposal-opened
# under the task or with --part T<n> added to from, all or nothing; and tidy, the heartbeat's,
# linking an approved proposal one open task's plan cites with a "From the queue:" line.

load helpers/common

setup() {
  sandbox
  mkdir -p "$TEAM_HOME/tasks"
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
  opened_task T2
  opened_task T5
  ready node-pin 2 S "pin Node 24" --from T2
  ready bootstrap-drill 3 M "drill the bootstrap"
}

# Propose <id> and approve it by the coordinator:
# ready <id> <priority> <size> <summary> [<team queue propose option>]...
ready() {
  printf '# %s\n' "$1" >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose "$1" --project proj --summary "$4" --body "$BATS_TEST_TMPDIR/body.md" \
    --priority "$2" --size "$3" "${@:5}"
  run_bin -0 team queue approve "$1" --by coordinator --reason "a test's"
}

# Append one event of <task> to the ledger, then stop the test's teamd so the next call reads it:
# tidy_event <task> <event> [<jq object>]
tidy_event() {
  jq -cn --arg task "$1" --arg event "$2" '{ts: "2026-01-01T00:00:00Z", task: $task, event: $event} + '"${3:-{\}}" \
    >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# Open <task> as opened_task does, then stop the test's teamd: tidy_opened <task> [<path>]
tidy_opened() {
  opened_task "$@"
  teamd_test_stop
}

# Write tasks/<task>/plan.md with the text given: plan_md <task> <text>
plan_md() {
  mkdir -p "$TEAM_HOME/tasks/$1"
  printf '%s\n' "$2" >"$TEAM_HOME/tasks/$1/plan.md"
}

# The proposal events logged after the setup's, one compact line each, [task, event, proposal]
# and from when it has one.
logged() {
  jq -c 'select(.event == "proposal-opened" or (.event == "proposal-amended" and .from))
    | [.task, .event, .proposal] + (if .from then [.from] else [] end)' "$TEAM_HOME/ledger.jsonl"
}

@test "take logs proposal-opened under the task for each proposal, once" {
  run_bin -0 --separate-stderr team queue take T5 node-pin bootstrap-drill
  assert_equal "$stderr" ""
  assert_equal "$output" "took node-pin for T5
took bootstrap-drill for T5"
  assert_equal "$(logged)" '["T5","proposal-opened","node-pin"]
["T5","proposal-opened","bootstrap-drill"]'
  run_bin -0 team queue list --json
  assert_equal "$(jq -c '[.opened[] | [.proposal, .opened]]' <<<"$output")" '[["bootstrap-drill","T5"],["node-pin","T5"]]'
  # Taking it again, a proposal named twice, logs nothing and says the same.
  run_bin -0 --separate-stderr team queue take T5 node-pin node-pin
  assert_equal "$output" "took node-pin for T5"
  assert_equal "$(logged | wc -l)" 2
}

@test "take --part adds T<n> to from once, leaving the opener alone, and a proposal another opened or another takes may be part-built" {
  tidy_opened T6
  ready bundle 2 M "the bundle" --takes bootstrap-drill
  ready by-six 2 S "opened by T6"
  run_bin -0 team queue take T6 by-six
  run_bin -0 --separate-stderr team queue take T5 node-pin bootstrap-drill by-six --part
  assert_equal "$output" "T5 builds part of node-pin
T5 builds part of bootstrap-drill
T5 builds part of by-six"
  # An opened proposal's from is not changed: the task that opened it builds it.
  assert_equal "$(logged)" '["T6","proposal-opened","by-six"]
["team","proposal-amended","node-pin",["T2","T5"]]
["team","proposal-amended","bootstrap-drill",["T5"]]'
  run_bin -0 team queue take T5 --part node-pin
  assert_equal "$output" "T5 builds part of node-pin"
  assert_equal "$(logged | wc -l)" 3
}

# The ledger's line count, then a take or tidy refused, then the same count: unchanged <args>...
unchanged() {
  local before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team queue "$@"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "take refuses a proposal not queued, logging nothing" {
  run_bin -0 team queue drop bootstrap-drill --reason "not wanted"
  unchanged take T5 node-pin gone bootstrap-drill
  assert_equal "$stderr" "gone is not queued
bootstrap-drill is not queued"
}

@test "take refuses a task with no opened in the ledger, or a closed one, logging nothing" {
  tidy_event T9 conversation '{conversation: "1"}'
  unchanged take T9 node-pin
  assert_equal "$stderr" "T9 has no opened in the ledger"
  unchanged take T10 node-pin
  assert_equal "$stderr" "T10 has no opened in the ledger"
  tidy_event T5 closed
  unchanged take T5 node-pin --part
  assert_equal "$stderr" "T5 closed at 2026-01-01T00:00:00Z"
}

@test "take refuses a proposal another task opened, and one another proposal takes, but with --part" {
  tidy_opened T6
  ready by-six 2 S "opened by T6"
  run_bin -0 team queue take T6 by-six
  ready bundle 2 M "the bundle" --takes bootstrap-drill
  ready second 2 M "a second bundle" --takes bootstrap-drill
  unchanged take T5 node-pin by-six bootstrap-drill
  assert_equal "$stderr" "by-six: T6 opened it; give --part when T5 builds part of it
bootstrap-drill: bundle and second take it; give --part when T5 builds part of it"
}

@test "take refuses a proposal nobody approved, logging nothing" {
  printf '# held\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose held --project proj --summary "not approved" --body "$BATS_TEST_TMPDIR/body.md"
  unchanged take T5 held
  assert_equal "$stderr" "proposal held is not approved, so no task may open it"
}

@test "take refuses a proposal whose project is none of the task's, its opened's and worktree-added's, logging nothing" {
  printf '# elsewhere\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose elsewhere --project other --summary "in the other project" --body "$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue approve elsewhere --by coordinator --reason "a test's"
  unchanged take T5 elsewhere --part
  assert_equal "$stderr" "elsewhere: its project other is none of T5's (proj)"
  # A worktree added in the other project makes it one of the task's.
  tidy_event T5 worktree-added '{project: "other", branch: "feat/T5-x", base: "main", base_sha: "0000000000000000000000000000000000000000", worktree: "/w/o"}'
  run_bin -0 team queue take T5 elsewhere
  assert_equal "$(logged)" '["T5","proposal-opened","elsewhere"]'
}

@test "take names a task and at least one proposal" {
  run_bin -2 team queue take
  run_bin -2 team queue take T5
  run_bin -2 team queue take T5 --part
  run_bin -2 team queue take 5 node-pin
  run_bin -2 team queue take T5 node-pin --part --part
  run_bin -2 team queue take T5 --all node-pin
  assert_equal "$(logged)" ""
}

@test "tidy links an approved proposal an open task's plan cites to that task, in rank order, once" {
  plan_md T5 "$(queued_line node-pin bootstrap-drill)"
  run_bin -0 --separate-stderr team queue tidy
  assert_equal "$stderr" ""
  assert_equal "$output" "linked node-pin to T5: its plan cites it
linked bootstrap-drill to T5: its plan cites it"
  assert_equal "$(logged)" '["T5","proposal-opened","node-pin"]
["T5","proposal-opened","bootstrap-drill"]'
  # Once linked, a second run logs and says nothing.
  run_bin -0 --separate-stderr team queue tidy
  assert_equal "$output" ""
  assert_equal "$(logged | wc -l)" 2
}

@test "tidy links a proposal from a plan's \"From the queue:\" line alone, not from a mention in its scope or what it leaves out" {
  plan_md T2 "# T2 plan

## Not in scope

- \`bootstrap-drill\`, which a later task builds."
  plan_md T5 "# T5 plan

## Why

$(queued_line bootstrap-drill)

## Scope

- It lands before node-pin.
- The queue's line, From the queue: \`node-pin\`, quoted mid-line.

## Not in scope

- \`node-pin\`, which a later task builds."
  run_bin -0 team queue check
  run_bin -0 --separate-stderr team queue tidy
  assert_equal "$output" "linked bootstrap-drill to T5: its plan cites it"
  assert_equal "$(logged)" '["T5","proposal-opened","bootstrap-drill"]'
}

@test "tidy links no cited proposal that waits, another takes, nobody approved, or whose from names the citing task" {
  ready flakes 2 M "the flakes"
  run_bin -0 team queue take T5 flakes
  ready split 1 L "the hot-file split, after the flakes" --after flakes
  ready after-merge 3 S "what is left once T5 lands" --after "T5 merged"
  ready ideas 4 M "ideas, each on its own incident" --waits "each idea's own incident"
  ready bundle 2 M "the bundle" --takes bootstrap-drill
  ready notes 3 S "T5's notes" --from T2,T5
  printf '# held\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose held --project proj --summary "not approved" --body "$BATS_TEST_TMPDIR/body.md"
  plan_md T5 "$(queued_line split after-merge ideas bootstrap-drill notes held)"
  run_bin -0 --separate-stderr team queue tidy
  assert_equal "$output" ""
  assert_equal "$(logged)" '["T5","proposal-opened","flakes"]'
}

@test "tidy links no proposal whose project is none of the citing task's" {
  printf '# elsewhere\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose elsewhere --project other --summary "in the other project" --body "$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue approve elsewhere --by coordinator --reason "a test's"
  plan_md T5 "$(queued_line elsewhere)"
  run_bin -0 team queue tidy
  assert_equal "$output" ""
  assert_equal "$(logged)" ""
}

@test "tidy links no proposal two open tasks' plans cite, which check names, nor one only a closed task's plan cites" {
  plan_md T2 "$(queued_line node-pin bootstrap-drill)"
  plan_md T5 "$(queued_line bootstrap-drill)"
  tidy_opened T6
  tidy_event T6 closed
  plan_md T6 "$(queued_line node-pin)"
  run_bin -0 team queue tidy
  # node-pin's from names T2 and T6 is closed, so neither may take it.
  assert_equal "$output" ""
  assert_equal "$(logged)" ""
  run_bin -1 team queue check
  assert_equal "$output" "bootstrap-drill: cited by T2's and T5's plans: link it to one with team queue take and give the other --part"
}

@test "tidy takes no argument" {
  run_bin -2 team queue tidy --all
  run_bin -2 team queue tidy T5
}
