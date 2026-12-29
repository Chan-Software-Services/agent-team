#!/usr/bin/env bats
# team queue: proposals logged, amended, made ready, approved, dropped and taken through teamd; the
# view of them, tasks/queue.md, which teamd writes on the lease holder, and the same sections in
# team queue list; each after condition met and unmet; check naming each proposal's problems; and
# set, amending many proposals from one table, or refusing the whole table, naming each row, and
# logging nothing.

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
TOML
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  make_team_home >/dev/null
  # list runs team-capacity beside the launcher, so the test's own code checkout has a stub in its
  # place; its plan cannot be read, which is no room and no failure.
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  cp -R "$REPO_ROOT/settings" "$CODE_CHECKOUT/"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-capacity"
  stub_script team-capacity <<'SH'
echo "no plan here" >&2
exit 1
SH
  printf '# a body\n' >"$BATS_TEST_TMPDIR/body.md"
}

# Propose <id> of project proj and approve it by the coordinator:
# ready <id> <priority> <size> <summary> [<team queue propose option>]...
ready() {
  run_bin -0 team queue propose "$1" --project proj --summary "$4" --body "$BATS_TEST_TMPDIR/body.md" \
    --priority "$2" --size "$3" "${@:5}"
  run_bin -0 team queue approve "$1" --by coordinator --reason "a test's"
}

# Append one event of <task> to the ledger at <ts> (default 2026-01-01T00:00:00Z), then stop the
# test's teamd so the next call reads it: verbs_event <task> <event> [<jq object> [<ts>]]
verbs_event() {
  jq -cn --arg task "$1" --arg event "$2" --arg ts "${4:-2026-01-01T00:00:00Z}" \
    '{ts: $ts, task: $task, event: $event} + '"${3:-{\}}" >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# Open each task as opened_task does, then stop the test's teamd: verbs_opened <task>...
verbs_opened() {
  local task
  for task; do opened_task "$task"; done
  teamd_test_stop
}

# A merged of <task>, with phases_left <json> when given, at <ts>: merged <task> [<phases_left>
# [<ts>]]
merged() {
  verbs_event "$1" merged "{url: \"https://github.com/owner/proj/pull/1\"}$([[ -z ${2:-} ]] || echo " + {phases_left: $2}")" "${3:-}"
}

# list's sections, past its room and summary lines and the blank line after them.
sections() {
  guard_sandbox && "$CODE_CHECKOUT/bin/team" queue list | sed '1,/^$/d'
}

# The proposal events in the ledger, one compact line each, [task, event, proposal].
logged() {
  jq -c 'select(.event | startswith("proposal-")) | [.task, .event, .proposal]' "$TEAM_HOME/ledger.jsonl"
}

@test "propose, amend, approve, drop and take each say what they logged, and refuse a repeat, logging nothing" {
  verbs_opened T5
  run_bin -0 --separate-stderr team queue propose node-pin --project proj --summary "pin Node 24" \
    --body "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$output" "proposed node-pin"
  assert_equal "$stderr" ""
  # The body is kept under its hash, and the event has the defaults: work, priority 2, size M.
  local hash
  hash=$(sha256sum "$BATS_TEST_TMPDIR/body.md" | cut -d' ' -f1)
  assert_equal "$(cat "$TEAM_HOME/proposals/$hash.md")" "# a body"
  assert_equal "$(jq -c 'select(.event == "proposal-proposed") | del(.ts, .prev, .v, .writer)' "$TEAM_HOME/ledger.jsonl")" \
    "{\"task\":\"team\",\"event\":\"proposal-proposed\",\"proposal\":\"node-pin\",\"kind\":\"work\",\"project\":\"proj\",\"summary\":\"pin Node 24\",\"priority\":2,\"size\":\"M\",\"body\":\"$hash\"}"
  run_bin -1 --separate-stderr team queue propose node-pin --project proj --summary "again" \
    --body "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$stderr" "proposal node-pin was proposed already; its id is taken for good"
  run_bin -0 team queue amend node-pin --priority 1 --after "T5 merged"
  assert_equal "$output" "amended node-pin"
  # An amend that changes nothing is a usage error.
  run_bin -2 team queue amend node-pin
  run_bin -0 team queue amend node-pin --after ""
  # Nobody approved it, so no task may open it.
  run_bin -1 --separate-stderr team queue take T5 node-pin
  assert_equal "$stderr" "proposal node-pin is not approved, so no task may open it"
  run_bin -0 team queue approve node-pin --by coordinator --reason "pins what CI runs"
  assert_equal "$output" "approved node-pin by the coordinator"
  run_bin -1 --separate-stderr team queue approve node-pin --by coordinator --reason "again"
  assert_equal "$stderr" "proposal node-pin is approved already"
  run_bin -0 team queue take T5 node-pin
  assert_equal "$output" "took node-pin for T5"
  run_bin -1 --separate-stderr team queue drop node-pin --reason "not wanted"
  assert_equal "$stderr" "proposal node-pin is opened already: a task builds it; only once T5 closes with no whole merge may it be dropped"
  ready drill 3 S "drill the bootstrap"
  run_bin -0 team queue drop drill --reason "not wanted"
  assert_equal "$output" "dropped drill: not wanted"
  run_bin -1 --separate-stderr team queue drop never --reason "not wanted"
  assert_equal "$stderr" "proposal never was never proposed"
  assert_equal "$(logged)" '["team","proposal-proposed","node-pin"]
["team","proposal-amended","node-pin"]
["team","proposal-amended","node-pin"]
["team","proposal-approved","node-pin"]
["T5","proposal-opened","node-pin"]
["team","proposal-proposed","drill"]
["team","proposal-approved","drill"]
["team","proposal-dropped","drill"]'
}

@test "propose refuses an unknown project, an empty summary, a priority outside 1 to 4 and a proposal that takes itself" {
  run_bin -1 --separate-stderr team queue propose a-one --project nope --summary "x" --body "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$stderr" "a-one: project nope is not in projects.toml"
  run_bin -1 --separate-stderr team queue propose a-one --project proj --summary " " --body "$BATS_TEST_TMPDIR/body.md" \
    --takes a-one
  assert_equal "$stderr" "a-one: its summary is empty
a-one: it takes itself"
  run_bin -2 team queue propose a-one --project proj --summary "x" --body "$BATS_TEST_TMPDIR/body.md" --priority 5
  run_bin -2 team queue propose a-one --project proj --summary "x" --body "$BATS_TEST_TMPDIR/body.md" --size XL
  run_bin -2 team queue propose a-one --project proj --summary "x" --body "$BATS_TEST_TMPDIR/body.md" --alone maybe
  assert_equal "$(logged)" ""
}

@test "propose and amend refuse an after condition check would refuse, naming the forms it takes, and accept each form check takes, logging nothing for a refusal" {
  local forms='after "2026-12-14T14:00:00Z" is not T<n> merged, T<n> merged after <ts>, T<n> phase <k> merged, T<n> closed, a YYYY-MM-DD date or a proposal'"'"'s id'
  run_bin -1 --separate-stderr team queue propose a-one --project proj --summary "x" --body "$BATS_TEST_TMPDIR/body.md" \
    --after "2026-12-14T14:00:00Z"
  assert_equal "$stderr" "a-one: $forms"
  assert_equal "$(logged)" ""
  # Each form check takes: a task's merge, one of its phases, its close, a date and a proposal's id.
  run_bin -0 team queue propose a-one --project proj --summary "x" --body "$BATS_TEST_TMPDIR/body.md" \
    --after "T5 merged, T5 phase 2 merged, T5 closed, 2026-12-14, other-one"
  run_bin -1 --separate-stderr team queue amend a-one --after "T5 merged, 2026-12-14T14:00:00Z"
  assert_equal "$stderr" "a-one: $forms"
  run_bin -1 --separate-stderr team queue amend a-one --after "T5 done"
  assert_equal "$stderr" "a-one: after \"T5 done\" is not T<n> merged, T<n> merged after <ts>, T<n> phase <k> merged, T<n> closed, a YYYY-MM-DD date or a proposal's id"
  assert_equal "$(logged)" '["team","proposal-proposed","a-one"]'
  run_bin -0 team queue amend a-one --after "T6 phase 1 merged, T6 closed, 2026-12-15, a-one-too"
  assert_equal "$(logged)" '["team","proposal-proposed","a-one"]
["team","proposal-amended","a-one"]'
}

@test "propose and amend take a path of feature, bug, small or research, refuse another, list it, and an empty one clears it" {
  run_bin -2 --separate-stderr team queue propose a-one --project proj --summary "x" --body "$BATS_TEST_TMPDIR/body.md" --path topic
  assert_contains "$stderr" "topic is not a path, which is feature, bug, small, research"
  assert_equal "$(logged)" ""
  run_bin -2 --separate-stderr team queue propose a-one --project proj --summary "x" --body "$BATS_TEST_TMPDIR/body.md" --path optimize
  assert_contains "$stderr" "optimize is not a path, which is feature, bug, small, research"
  assert_equal "$(logged)" ""
  run_bin -0 team queue propose a-one --project proj --summary "x" --body "$BATS_TEST_TMPDIR/body.md" --path research
  run_bin -0 team queue amend a-one --path bug
  run_bin -2 --separate-stderr team queue amend a-one --path topic
  assert_contains "$stderr" "topic is not a path"
  run_bin -2 --separate-stderr team queue amend a-one --path optimize
  assert_contains "$stderr" "optimize is not a path"
  run_bin -0 team queue approve a-one --by coordinator --reason "test"
  run_bin -0 team queue list --json
  assert_equal "$(jq -r '.ready[0].path' <<<"$output")" bug
  run_bin -0 team queue amend a-one --path=
  run_bin -0 team queue list --json
  assert_equal "$(jq -r '.ready[0].path // "none"' <<<"$output")" none
}

@test "the view ranks the ready proposals, then lists the waiting, opened and unranked ones, taken ones under their taker, and teamd writes it on the lease holder" {
  verbs_opened T5 T7
  "$REPO_ROOT/bin/team" lease take >/dev/null
  ready a-three 3 S "the third"
  ready c-taken 2 S "carried with the first"
  ready b-one 1 M "the first" --takes c-taken
  ready d-two 2 L "the second" --guarded "ci, deploy"
  ready e-wait 1 S "a later one" --after "T7 merged" --waits "Daniel's word on baselines" --alone yes
  ready f-opened 2 S "in the building"
  run_bin -0 team queue take T5 f-opened
  run_bin -0 team queue propose h-new --project proj --summary "nobody approved it" --body "$BATS_TEST_TMPDIR/body.md"
  queue_proposal 2026-01-01T00:00:00Z g-bad '{priority: 5}'
  local view="## Ready, ranked

1. b-one (proj, priority 1, M): the first
   - takes c-taken: carried with the first
2. d-two (proj, priority 2, L, guarded: ci, deploy): the second
3. a-three (proj, priority 3, S): the third

## Waiting

- e-wait (proj, priority 1, S, alone): a later one; waits for Daniel's word on baselines (under a day), T7 merged
- h-new (proj, priority 2, M): nobody approved it; waits for its approval

## Opened

- f-opened (proj, T5): in the building

## Unranked

- g-bad: priority 5 is not 1, 2, 3 or 4"
  assert_equal "$(sections)" "$view"
  # The file has the same sections, with no wait's age, under its own header; teamd writes it after
  # the answer, so the test waits up to 10 seconds for it.
  local file="$TEAM_HOME/tasks/queue.md"
  run_bin -0 team queue amend a-three --summary "the third one"
  for _ in {1..100}; do
    [[ $(cat "$file" 2>/dev/null) != *"the third one"* ]] || break
    pause 0.1
  done
  assert_equal "$(cat "$file")" "# Queued work

Written by \`teamd\` from the ledger, after each proposal event and at each heartbeat mark; change a proposal with \`team queue\`, never this file.

$(sed 's/ (under a day)//; s/the third$/the third one/' <<<"$view")"
}

@test "proposals of one priority rank by how many wait on them, then by size, then by id, and the waiting ones in the same order" {
  verbs_opened T9
  ready x-small 2 S "x"
  ready y-medium 2 M "y"
  ready w-small 2 S "w"
  ready z-large 2 L "z"
  ready v-later 3 S "v" --after z-large
  ready u-later 3 S "u" --after "z-large, T9 merged"
  ready t-later 3 M "t" --after "T9 merged"
  ready s-first 1 L "s"
  assert_equal "$(sections)" "## Ready, ranked

1. s-first (proj, priority 1, L): s
2. z-large (proj, priority 2, L): z
3. w-small (proj, priority 2, S): w
4. x-small (proj, priority 2, S): x
5. y-medium (proj, priority 2, M): y

## Waiting

- u-later (proj, priority 3, S): u; waits for z-large, T9 merged
- v-later (proj, priority 3, S): v; waits for z-large
- t-later (proj, priority 3, M): t; waits for T9 merged"
}

@test "each after condition is met and unmet: a whole merge, a phase's merge, a close, a date and a proposal that left the queue built" {
  local today tomorrow yesterday
  today=$(date -u +%F)
  tomorrow=$(date -u -d tomorrow +%F)
  yesterday=$(date -u -d yesterday +%F)
  verbs_opened T1 T2 T3 T4
  # gone leaves the queue built, as T1, which opened it, merges whole.
  ready gone 4 S "built"
  run_bin -0 team queue take T1 gone
  merged T1 '[]'
  merged T2 '[2, 3]'
  verbs_event T4 closed
  # A dropped proposal is never built, so an after naming it is a problem.
  ready dropped 4 S "dropped"
  run_bin -0 team queue drop dropped --reason "not wanted"
  ready a-merged 2 S "a" --after "T1 merged"
  ready b-unmerged 2 S "b" --after "T3 merged"
  ready c-part-merged 2 S "c" --after "T2 merged"
  ready d-phase-met 2 S "d" --after "T2 phase 1 merged"
  ready e-phase-unmet 2 S "e" --after "T2 phase 2 merged"
  ready f-phase-whole 2 S "f" --after "T1 phase 4 merged"
  ready g-closed 2 S "g" --after "T4 closed"
  ready h-open 2 S "h" --after "T3 closed"
  ready i-today 2 S "i" --after "$today"
  ready j-tomorrow 2 S "j" --after "$tomorrow"
  ready k-left 2 S "k" --after gone
  ready l-still 2 S "l" --after a-merged
  ready m-all 2 S "m" --after "T1 merged, T4 closed, $yesterday, gone"
  ready n-dropped 2 S "n" --after dropped
  assert_equal "$(sections)" "## Ready, ranked

1. a-merged (proj, priority 2, S): a
2. d-phase-met (proj, priority 2, S): d
3. f-phase-whole (proj, priority 2, S): f
4. g-closed (proj, priority 2, S): g
5. i-today (proj, priority 2, S): i
6. k-left (proj, priority 2, S): k
7. m-all (proj, priority 2, S): m

## Waiting

- b-unmerged (proj, priority 2, S): b; waits for T3 merged
- c-part-merged (proj, priority 2, S): c; waits for T2 merged
- e-phase-unmet (proj, priority 2, S): e; waits for T2 phase 2 merged
- h-open (proj, priority 2, S): h; waits for T3 closed
- j-tomorrow (proj, priority 2, S): j; waits for $tomorrow
- l-still (proj, priority 2, S): l; waits for a-merged

## Unranked

- n-dropped: after names dropped, which was dropped"
}

@test "a phase of a two-repository task is merged only once no PR of the task is left open, as the ledger's lifecycle reads it" {
  verbs_opened T5
  local other=https://github.com/owner/other/pull/2 own=https://github.com/owner/proj/pull/3
  verbs_event T5 pr "{url: \"$other\", head: \"aaa1111\"}"
  verbs_event T5 pr "{url: \"$own\", head: \"bbb2222\"}"
  ready a-phase 2 S "a" --after "T5 phase 1 merged"
  # The sibling repository's phase 1 merged, with phase 2 left task-wide; this repository's PR is
  # still open, so phase 1 is not merged.
  verbs_event T5 merged "{project: \"other\", url: \"$other\", phases_left: [2]}"
  assert_contains "$(sections)" "- a-phase (proj, priority 2, S): a; waits for T5 phase 1 merged"
  # This repository's merge leaves no PR of the task open: phase 1 is merged.
  verbs_event T5 merged "{project: \"proj\", url: \"$own\", phases_left: [2]}"
  assert_equal "$(sections)" "## Ready, ranked

1. a-phase (proj, priority 2, S): a"
}

@test "a task merged whole is one the ledger's lifecycle leaves merged, so a merge logged with no phases_left that a builder launch or a merged part follows is none" {
  verbs_opened T1 T2 T3
  merged T1
  # T2's merge was logged before team-merge logged phases_left, and its builder went on building.
  merged T2
  verbs_event T2 launch '{role: "builder", session: "b2"}'
  # T3's first merge too, then a merge that names phase 3 still to build.
  merged T3
  merged T3 '[3]'
  ready d-whole 2 S "d" --after "T1 merged"
  ready e-going 2 S "e" --after "T2 merged"
  ready f-part 2 S "f" --after "T3 merged"
  ready g-phase-met 2 S "g" --after "T3 phase 2 merged"
  ready h-phase-left 2 S "h" --after "T3 phase 3 merged"
  ready i-phase-unknown 2 S "i" --after "T2 phase 2 merged"
  ready j-phase-whole 2 S "j" --after "T1 phase 2 merged"
  assert_equal "$(sections)" "## Ready, ranked

1. d-whole (proj, priority 2, S): d
2. g-phase-met (proj, priority 2, S): g
3. j-phase-whole (proj, priority 2, S): j

## Waiting

- e-going (proj, priority 2, S): e; waits for T2 merged
- f-part (proj, priority 2, S): f; waits for T3 merged
- h-phase-left (proj, priority 2, S): h; waits for T3 phase 3 merged
- i-phase-unknown (proj, priority 2, S): i; waits for T2 phase 2 merged"
}

@test "a closed task that merged whole is merged, though a later PR or launch moved its lifecycle on; one closed with only a part merged is not" {
  verbs_opened T1 T2 T3
  # T1 merged whole, then logged a follow-up PR and closed with no second merge.
  merged T1 '[]' 2026-01-01T00:00:00Z
  verbs_event T1 pr '{url: "https://github.com/owner/proj/pull/2"}' 2026-01-01T00:01:00Z
  verbs_event T1 closed '{}' 2026-01-01T00:02:00Z
  # T2 merged whole, then a builder launch, then closed.
  merged T2 '[]' 2026-01-01T00:00:00Z
  verbs_event T2 launch '{role: "builder", session: "b2"}' 2026-01-01T00:01:00Z
  verbs_event T2 closed '{}' 2026-01-01T00:02:00Z
  # T3 merged a part and closed.
  merged T3 '[2]' 2026-01-01T00:00:00Z
  verbs_event T3 closed '{}' 2026-01-01T00:02:00Z
  ready a-after-pr 2 S "a" --after "T1 merged"
  ready b-after-launch 2 S "b" --after "T2 merged"
  ready c-after-part 2 S "c" --after "T3 merged"
  assert_equal "$(sections)" "## Ready, ranked

1. a-after-pr (proj, priority 2, S): a
2. b-after-launch (proj, priority 2, S): b

## Waiting

- c-after-part (proj, priority 2, S): c; waits for T3 merged"
}

@test "check names each proposal's problems and exits 1, nothing when there are none, and a registry it cannot read once" {
  run_bin -0 --separate-stderr team queue check
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  ready a-good 2 S "a good one"
  run_bin -0 team queue check
  assert_equal "$output" ""
  # Fields only a hand-written ledger line can hold: teamd's own verbs refuse them.
  queue_proposal 2026-01-01T00:00:00Z b-bad '{priority: 5}'
  queue_proposal 2026-01-01T00:00:00Z c-elsewhere '{project: "nope"}'
  ready d-after 2 S "after a task never opened" --after T99
  run_bin -1 --separate-stderr team queue check
  assert_equal "$stderr" ""
  assert_equal "$output" "b-bad: priority 5 is not 1, 2, 3 or 4
c-elsewhere: project \"nope\" is not in projects.toml
d-after: after names T99, which was never proposed"
  # A registry that cannot be read is named once, and no proposal's project is checked.
  mv "$TEAM_HOME/projects.toml" "$TEAM_HOME/projects.toml.away"
  teamd_test_stop
  run_bin -1 team queue check
  assert_equal "${lines[0]:0:22}" "projects not checked: "
  [[ $output != *"c-elsewhere"* ]]
  assert_equal "${lines[1]}" "b-bad: priority 5 is not 1, 2, 3 or 4"
}

@test "set amends each row's proposal from its cells, an empty cell clearing a field, trimmed, CRLF read as LF" {
  verbs_opened T5
  ready legacy 3 S "old words" --guarded ci
  ready bare 2 S "a bare one" --waits "the release"
  ready untouched 2 S "not in the table"
  local table=$BATS_TEST_TMPDIR/table.tsv
  printf '%s\n' $'proposal\tsummary\tpriority\tsize\tfrom\twaits' \
    $'legacy\tthe legacy one\t2\tM\tT5\t' \
    $'bare\t a bare one, reworded \t4\tS\t\tDaniel\'s word' \
    '' >"$table"
  run_bin -0 --separate-stderr team queue set "$table"
  assert_equal "$output" "set 2 proposals"
  assert_equal "$stderr" ""
  run_bin -0 team queue list --json
  assert_equal "$(jq -c '[.ready[], .waiting[]] | sort_by(.proposal)[] | {proposal, summary, priority, size, from, waits: .waits.text, guarded}' <<<"$output")" \
    '{"proposal":"bare","summary":"a bare one, reworded","priority":4,"size":"S","from":[],"waits":"Daniel'"'"'s word","guarded":null}
{"proposal":"legacy","summary":"the legacy one","priority":2,"size":"M","from":["T5"],"waits":null,"guarded":"ci"}
{"proposal":"untouched","summary":"not in the table","priority":2,"size":"S","from":[],"waits":null,"guarded":null}'
  # A table of one row, with CRLF line ends, sets one proposal.
  printf 'proposal\tpriority\r\nuntouched\t3\r\n' >"$table"
  run_bin -0 team queue set "$table"
  assert_equal "$output" "set 1 proposal"
}

@test "set refuses a table whose header is not proposal and fields, logging nothing" {
  ready node-pin 2 S "pin Node 24"
  local table=$BATS_TEST_TMPDIR/table.tsv before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  printf '%s\n' $'name\tpriority' $'node-pin\t1' >"$table"
  run_bin -1 --separate-stderr team queue set "$table"
  assert_equal "$stderr" "1: the header is not proposal, then the fields to set, tab-separated: kind, project, summary, priority, size, after, waits, from, guarded, alone, takes"
  printf '%s\n' $'proposal\tpriority\towner' $'node-pin\t1\tkim' >"$table"
  run_bin -1 --separate-stderr team queue set "$table"
  assert_equal "$stderr" "1: owner is no field of a proposal, which are kind, project, summary, priority, size, after, waits, from, guarded, alone, takes"
  printf '%s\n' $'proposal\tsize\tsize' $'node-pin\tS\tS' >"$table"
  run_bin -1 --separate-stderr team queue set "$table"
  assert_equal "$stderr" "1: size is a column twice"
  printf '%s\n' 'proposal' 'node-pin' >"$table"
  run_bin -1 --separate-stderr team queue set "$table"
  assert_equal "$stderr" "1: the header is not proposal, then the fields to set, tab-separated: kind, project, summary, priority, size, after, waits, from, guarded, alone, takes"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "set refuses the whole table, naming each row, on a proposal not queued, a row's cells, a repeat and a value amend refuses, logging nothing" {
  ready node-pin 2 S "pin Node 24"
  ready drill 2 S "drill the bootstrap"
  local table=$BATS_TEST_TMPDIR/table.tsv before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  printf '%s\n' $'proposal\tpriority\tsize\tproject' \
    $'node-pin\t1\tS\tproj' \
    $'gone\t1\tS\tproj' \
    $'drill\t1\tS' \
    $'node-pin\t2\tS\tproj' \
    $'drill\t9\tS\tproj' \
    $'Bad Id\t1\tS\tproj' \
    $'drill\t1\tS\tnope' \
    $'other\t1\tXL\tproj' >"$table"
  run_bin -1 --separate-stderr team queue set "$table"
  assert_equal "$output" ""
  assert_equal "$stderr" "3: gone: proposal gone was never proposed
4: the row has 3 cells, the header 4
5: node-pin is on two rows
6: drill: priority 9 is not 1, 2, 3 or 4
7: Bad Id is no proposal id
8: drill is on two rows
9: other: size XL is not S, M, L"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "approve and import push the approval to origin at once, as each push kind is" {
  local team_origin
  team_origin=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  "$REPO_ROOT/bin/team" lease take >/dev/null
  run_bin -0 team queue propose node-pin --project proj --summary "pin Node 24" --body "$BATS_TEST_TMPDIR/body.md"
  run_bin -0 --separate-stderr team queue approve node-pin --by coordinator --reason "pins what CI runs"
  assert_equal "$stderr" ""
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: ledger team proposal-approved"
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | tail -n 1 | jq -r '[.event, .proposal] | join(" ")')" \
    "proposal-approved node-pin"
  mkdir -p "$TEAM_HOME/tasks/queued"
  printf -- '---\nsummary: drill the bootstrap\nproject: proj\npriority: 2\nsize: S\n---\n# drill the bootstrap\n' >"$TEAM_HOME/tasks/queued/drill.md"
  run_bin -0 --separate-stderr team queue import
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | tail -n 1 | jq -r '[.event, .proposal] | join(" ")')" \
    "proposal-approved drill"
}

@test "list, check and waits run in an assistant session as for the coordinator, writing nothing" {
  ready a-one 1 S "the first"
  queue_proposal 2026-01-01T00:00:00Z b-bad '{priority: 5}'
  assistant_reads 1 team queue check
  assert_equal "$output" "b-bad: priority 5 is not 1, 2, 3 or 4"
  assistant_reads 0 team queue list
  assert_contains "$output" "1. a-one (proj, priority 1, S): the first"
}

@test "each queue write is refused to a worker session, which still reads the queue, and the assistant may approve" {
  verbs_opened T5
  ready a-one 1 S "the first"
  run_bin -0 team queue propose b-two --project proj --summary "the second" --body "$BATS_TEST_TMPDIR/body.md"
  printf 'proposal\tpriority\nb-two\t3\n' >"$BATS_TEST_TMPDIR/table.tsv"
  local queue=(propose c-three --project proj --summary x --body "$BATS_TEST_TMPDIR/body.md")
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue "${queue[@]}"
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue amend b-two --priority 1
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue ready a-one
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue approve b-two --by coordinator --reason r
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue drop b-two --reason r
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue take T5 a-one
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue set "$BATS_TEST_TMPDIR/table.tsv"
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue tidy
  refuses_workers "keeps no queue" "$REPO_ROOT/bin/team" queue import
  # The architecture review's planner reads the queue, and teamd tells no planner from a builder,
  # so a worker's read is served.
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run -0 --separate-stderr as_launch c0000007 "$REPO_ROOT/bin/team" queue list
  assert_contains "$output" "a-one"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # The assistant runs every team queue form as the coordinator does.
  AGENT_TEAM_ROLE=assistant run_bin -0 team queue approve b-two --by coordinator --reason r
  assert_equal "$output" "approved b-two by the coordinator"
  assert_equal "$(logged | tail -n 1)" '["team","proposal-approved","b-two"]'
}

@test "an amend that leaves every field as it was is refused, logging nothing" {
  ready a-one 1 S "the first" --waits "until the review"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team queue amend a-one --priority 1 --waits "until the review" \
    --body "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$output" ""
  assert_equal "$stderr" "a-one: the amend leaves every field as it was, so nothing is logged"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  # Its body file is gone: giving the text again puts it back, and still logs nothing.
  local body
  body=$(sha256sum "$BATS_TEST_TMPDIR/body.md")
  body=$TEAM_HOME/proposals/${body%% *}.md
  rm "$body"
  run_bin -0 team queue amend a-one --body "$BATS_TEST_TMPDIR/body.md"
  assert_equal "$output" "a-one: its missing body file is back; every field is as it was, so nothing is logged"
  assert_equal "$(cat "$body")" "# a body"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "ready clears a proposal's waits and exits 0 once it is ready, else names what holds it, logging nothing" {
  verbs_opened T5
  ready a-one 1 S "the first" --after "T5 merged" --waits "until the review"
  run_bin -0 --separate-stderr team queue ready a-one
  assert_equal "$output" "a-one is ready: its waits are cleared"
  assert_equal "$stderr" ""
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .prev, .v, .writer)')" \
    '{"task":"team","event":"proposal-amended","proposal":"a-one","after":[],"waits":""}'
  run_bin -0 team queue propose b-two --project proj --summary "the second" \
    --body "$BATS_TEST_TMPDIR/body.md" --after "T5 merged"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -0 team queue ready a-one
  assert_equal "$output" "a-one is ready already: it waits on nothing"
  run_bin -1 --separate-stderr team queue ready b-two
  assert_equal "$output" ""
  assert_equal "$stderr" "b-two: it would still not be ready, so nothing is logged: it waits for its approval"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "ready refuses in its own words each proposal that something other than a wait holds, exiting 1 and logging nothing" {
  verbs_opened T7 T8
  ready a-taken 1 S "carried by another" --waits "until the review"
  ready b-taker 1 S "the one that carries it" --takes a-taken
  ready c-built 1 S "in the building"
  run_bin -0 team queue take T8 c-built
  run_bin -0 team queue propose d-dropped --project proj --summary "no longer wanted" \
    --body "$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue drop d-dropped --reason "no longer wanted"
  # Opened, then dropped once its task closed with nothing merged: the drop holds it, not the task.
  ready e-unbuilt 1 S "opened and never built"
  run_bin -0 team queue take T7 e-unbuilt
  verbs_event T7 closed
  run_bin -0 team queue drop e-unbuilt --reason "its task closed unbuilt"
  ready f-lost 1 S "its body is gone" --waits "until the review"
  printf '# another body\n' >"$BATS_TEST_TMPDIR/lost.md"
  run_bin -0 team queue amend f-lost --body "$BATS_TEST_TMPDIR/lost.md"
  local lost
  lost=$(sha256sum "$BATS_TEST_TMPDIR/lost.md")
  lost=proposals/${lost%% *}.md
  rm "$TEAM_HOME/$lost"
  queue_proposal 2026-01-01T00:00:00Z g-fact '{kind: "fact"}'
  verbs_event team proposal-approved '{proposal: "g-fact", by: "coordinator"}'
  local before held="it would still not be ready, so nothing is logged" proposal refusal
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  while IFS='|' read -r proposal refusal; do
    run_bin -1 --separate-stderr team queue ready "$proposal"
    assert_equal "$output" ""
    assert_equal "$stderr" "$refusal"
  done <<REFUSALS
a-taken|a-taken: $held: b-taker takes it
c-built|c-built: T8 opened it, so it is ready for no other task
d-dropped|proposal d-dropped was dropped
e-unbuilt|proposal e-unbuilt was dropped
f-lost|f-lost: $held: $lost is missing
g-fact|g-fact: no task opens it: it is filed, or it left the queue with the proposal that takes it
never|proposal never was never proposed
REFUSALS
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "set refuses a table file that is not there, naming it, logging nothing" {
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl" 2>/dev/null || true)
  run_bin -1 --separate-stderr team queue set "$BATS_TEST_TMPDIR/none.tsv"
  assert_contains "$stderr" "$BATS_TEST_TMPDIR/none.tsv"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl" 2>/dev/null || true)" "$before"
}

@test "a malformed command line is a usage error, logging nothing" {
  local body=$BATS_TEST_TMPDIR/body.md
  run_bin -2 team queue
  run_bin -2 team queue nothing
  run_bin -2 team queue propose
  run_bin -2 team queue propose a-one --project proj --summary x
  run_bin -2 team queue propose "Bad Id" --project proj --summary x --body "$body"
  run_bin -2 team queue propose a-one --project proj --summary x --body "$body" --kind nothing
  run_bin -2 team queue amend
  run_bin -2 team queue ready
  run_bin -2 team queue ready a-one b-two
  run_bin -2 team queue approve a-one
  run_bin -2 team queue approve a-one --by coordinator
  run_bin -2 team queue drop a-one
  run_bin -2 team queue set
  run_bin -2 team queue set a b
  run_bin -2 team queue check --all
  run_bin -2 team queue import now
  assert_equal "$(logged)" ""
}
