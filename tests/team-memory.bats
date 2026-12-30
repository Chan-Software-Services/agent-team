#!/usr/bin/env bats
# team memory: a closing task's memories proposed with collect, one fact or rule proposal each,
# the coordinator's approve filing a fact into the team home's memory/<project>/ after the content
# scan, a rule only with --rule, stamped with who checked it and over the old one with --replace,
# drop unfiling, ticket turning a rule into work, revise doing the three for a review's rule rows,
# and the start that files an approval a crash left staged. tests/team-close.bats holds the
# close's collect.

load helpers/common

FACT='---
name: drain-at-the-claim
description: count effects from claim to settle
metadata:
  type: project
---

A handler cut before its claim has done nothing.'

RULE='---
name: schema-binds
description: the schema test binds every version
metadata:
  type: feedback
---

Compare every published version.'

FACT_ID=agent-team-t1-memory-drain-at-the-claim
RULE_ID=agent-team-t1-memory-schema-binds

setup() {
  sandbox
  printf 'ledger.jsonl.lock\n.scratch/\n' >"$TEAM_HOME/.gitignore"
  # The fixture registry and the content scanner's values files, so a memory gets past the scan.
  scan_registry
  hold_lease >/dev/null
  jq -cn '{ts: "2026-12-12T09:00:00Z", task: "T1", event: "opened", project: "agent-team",
    path: "feature", type: "feat", title: "Work", branch: "feat/T1-work", base: "dev",
    base_sha: ("0" * 40), worktree: "/w/T1"}' >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
  memories=$BATS_TEST_TMPDIR/memory.md
  printf '%s\n%s\n' "$FACT" "$RULE" >"$memories"
}

# assert_stamped <file> <text> <by>: the file holds the text and one checked line more: the day
# (UTC, the one before when midnight just passed), the mark team memory mark gives it, and by whom.
assert_stamped() {
  local file=$1 text=$2 by=$3 mark day
  mark=$("$REPO_ROOT/bin/team" memory mark "$file" | cut -f 1)
  day=$(date -u +%F)
  grep -q "^  checked: $day " "$file" || day=$(date -u -d '10 minutes ago' +%F)
  assert_equal "$(grep -v '^  checked: ' "$file")" "$text"
  assert_equal "$(grep '^  checked: ' "$file")" "  checked: $day $mark $by"
}

# The ledger's lines of the kind given, with no ts or chain, one per line.
logged() {
  jq -c --arg kind "$1" 'select(.event == $kind) | del(.ts, .v, .writer, .prev, .writer, .machine)' "$TEAM_HOME/ledger.jsonl"
}

@test "collect opens one proposal per memory, a rule for feedback, and a rerun opens none twice" {
  run_bin -0 --separate-stderr team memory collect T1 --file "agent-team:$memories"
  assert_equal "$output" "proposed $FACT_ID
proposed $RULE_ID"
  assert_equal "$stderr" ""
  assert_equal "$(logged proposal-proposed | jq -c '{proposal, kind, project, summary, from}')" \
    "{\"proposal\":\"$FACT_ID\",\"kind\":\"fact\",\"project\":\"agent-team\",\"summary\":\"count effects from claim to settle\",\"from\":[\"T1\"]}
{\"proposal\":\"$RULE_ID\",\"kind\":\"rule\",\"project\":\"agent-team\",\"summary\":\"the schema test binds every version\",\"from\":[\"T1\"]}"

  # The archive of a ticket closed before holds one more, and the worktree's file is read again.
  mkdir -p "$TEAM_HOME/tasks/T1/scratch"
  printf -- '---\nname: archived-one\ndescription: read from the archive\n---\n\nIt was archived.\n' \
    >"$TEAM_HOME/tasks/T1/scratch/memory.md"
  run_bin -0 team memory collect T1 --file "agent-team:$memories" --file "agent-team:$BATS_TEST_TMPDIR/none.md"
  assert_equal "$output" "proposed agent-team-t1-memory-archived-one
kept $FACT_ID
kept $RULE_ID"
  assert_equal "$(logged proposal-proposed | wc -l)" "3"

  run_bin -0 team memory list
  assert_equal "$output" "$FACT_ID proposed fact agent-team: count effects from claim to settle
$RULE_ID proposed rule agent-team: the schema test binds every version
agent-team-t1-memory-archived-one proposed fact agent-team: read from the archive"
  run_bin -0 team memory list --json
  assert_equal "$(jq -c '[.items[] | {proposal, kind, state}] | length' <<<"$output")" "3"

  run_bin -1 --separate-stderr team memory collect T9 --file "agent-team:$memories"
  assert_contains "$stderr" "T9 is no task of the ledger"
}

@test "approve scans and files a fact with its index line, a rule only with --rule, and a filed name is refused" {
  run_bin -0 team memory collect T1 --file "agent-team:$memories"

  run_bin -0 team memory approve "$FACT_ID"
  assert_equal "$output" "filed memory/agent-team/drain-at-the-claim.md"
  assert_stamped "$TEAM_HOME/memory/agent-team/drain-at-the-claim.md" "$FACT" approve
  assert_equal "$(cat "$TEAM_HOME/memory/agent-team/MEMORY.md")" \
    "- [count effects from claim to settle](drain-at-the-claim.md) - A handler cut before its claim has done nothing."
  assert_equal "$(logged proposal-approved)" "{\"task\":\"team\",\"event\":\"proposal-approved\",\"proposal\":\"$FACT_ID\",\"by\":\"coordinator\"}"
  [[ ! -e $TEAM_HOME/.scratch/memory-filing/$FACT_ID.md ]]

  run_bin -1 --separate-stderr team memory approve "$RULE_ID"
  assert_contains "$stderr" "is a rule, which the memory review decides: team memory revise files it from a review's changes, team memory approve $RULE_ID --rule files it alone, team memory ticket $RULE_ID makes it work"
  [[ ! -e $TEAM_HOME/memory/agent-team/schema-binds.md ]]
  run_bin -0 team memory approve "$RULE_ID" --rule
  assert_equal "$output" "filed memory/agent-team/schema-binds.md"
  assert_stamped "$TEAM_HOME/memory/agent-team/schema-binds.md" "$RULE" approve
  assert_equal "$(logged proposal-approved | tail -n 1 | jq -r .note)" "memory review"
  assert_equal "$(wc -l <"$TEAM_HOME/memory/agent-team/MEMORY.md")" "2"

  # Another task's memory of a filed name is refused, and nothing is approved.
  jq -cn '{ts: "2026-12-12T09:00:00Z", task: "T2", event: "opened", project: "agent-team",
    path: "feature", type: "feat", title: "More", branch: "feat/T2-more", base: "dev",
    base_sha: ("0" * 40), worktree: "/w/T2"}' >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
  printf '%s\n' "${FACT/nothing/little}" >"$BATS_TEST_TMPDIR/again.md"
  run_bin -0 team memory collect T2 --file "agent-team:$BATS_TEST_TMPDIR/again.md"
  run_bin -1 --separate-stderr team memory approve agent-team-t2-memory-drain-at-the-claim
  assert_contains "$stderr" "memory/agent-team/drain-at-the-claim.md is there already"
  assert_contains "$stderr" "team memory approve agent-team-t2-memory-drain-at-the-claim --replace"
  assert_equal "$(logged proposal-approved | wc -l)" "2"
  assert_stamped "$TEAM_HOME/memory/agent-team/drain-at-the-claim.md" "$FACT" approve

  run_bin -0 team memory list
  assert_contains "$output" "$FACT_ID approved fact agent-team: count effects from claim to settle, filed memory/agent-team/drain-at-the-claim.md"

  # With --replace it takes the old one's place.
  run_bin -0 team memory approve agent-team-t2-memory-drain-at-the-claim --replace
  assert_equal "$output" "filed memory/agent-team/drain-at-the-claim.md"
  assert_stamped "$TEAM_HOME/memory/agent-team/drain-at-the-claim.md" "${FACT/nothing/little}" approve
  assert_equal "$(grep -c drain-at-the-claim "$TEAM_HOME/memory/agent-team/MEMORY.md")" "1"
}

# A project's directory with the topic notes ci and tests, and the index that links them.
keep_topics() {
  local dir=$TEAM_HOME/memory/agent-team topic
  mkdir -p "$dir"
  for topic in ci tests; do
    printf -- '---\nname: topic-%s\ndescription: "%s: an area"\nmetadata:\n  type: reference\n---\n' \
      "$topic" "$topic" >"$dir/topic-$topic.md"
  done
  printf -- '- [ci: an area](topic-ci.md)\n- [tests: an area](topic-tests.md)\n' >"$dir/MEMORY.md"
}

@test "approve --topic files the line in the topic note and leaves MEMORY.md as it was" {
  run_bin -0 team memory collect T1 --file "agent-team:$memories"
  keep_topics
  index=$(cat "$TEAM_HOME/memory/agent-team/MEMORY.md")

  run_bin -0 team memory approve "$FACT_ID" --topic ci
  assert_equal "$output" "filed memory/agent-team/drain-at-the-claim.md"
  assert_stamped "$TEAM_HOME/memory/agent-team/drain-at-the-claim.md" "$FACT" approve
  assert_equal "$(tail -n 1 "$TEAM_HOME/memory/agent-team/topic-ci.md")" \
    "- [count effects from claim to settle](drain-at-the-claim.md)"
  assert_equal "$(grep -c drain-at-the-claim "$TEAM_HOME/memory/agent-team/topic-tests.md" || true)" "0"
  assert_equal "$(cat "$TEAM_HOME/memory/agent-team/MEMORY.md")" "$index"
  [[ -z $(ls -A "$TEAM_HOME/.scratch/memory-filing") ]]

  run_bin -0 team memory drop "$FACT_ID" --reason "it was wrong"
  assert_equal "$(grep -c drain-at-the-claim "$TEAM_HOME/memory/agent-team/topic-ci.md" || true)" "0"
}

@test "approve on a project that keeps topic notes is refused with no topic, an unknown one or both flags, logging nothing" {
  run_bin -0 team memory collect T1 --file "agent-team:$memories"
  keep_topics

  run_bin -1 --separate-stderr team memory approve "$FACT_ID"
  assert_contains "$stderr" "agent-team keeps topic notes: file $FACT_ID with --topic <name> (ci, tests), or with --standalone for a line in MEMORY.md"
  run_bin -1 --separate-stderr team memory approve "$FACT_ID" --topic nope
  assert_contains "$stderr" "memory/agent-team/topic-nope.md is no topic note; its topics are ci, tests"
  run_bin -1 --separate-stderr team memory approve "$FACT_ID" --topic ci --standalone
  assert_contains "$stderr" "--topic and --standalone are exclusive"
  assert_equal "$(logged proposal-approved)" ""
  [[ ! -e $TEAM_HOME/memory/agent-team/drain-at-the-claim.md ]]
  [[ ! -e $TEAM_HOME/.scratch/memory-filing ]] || [[ -z $(ls -A "$TEAM_HOME/.scratch/memory-filing") ]]

  run_bin -0 team memory approve "$FACT_ID" --standalone
  assert_contains "$(cat "$TEAM_HOME/memory/agent-team/MEMORY.md")" "(drain-at-the-claim.md) - A handler cut"
}

@test "approve --help gives --topic, --standalone and --replace" {
  run_bin -0 team memory approve --help
  assert_contains "$output" "--topic <NAME>"
  assert_contains "$output" "--standalone"
  assert_contains "$output" "--replace"
}

@test "a memory the content scan refuses is neither approved nor filed" {
  printf -- '---\nname: leaky\ndescription: a token\n---\n\nThe token is %s.\n' "$(secret_for github-token)" \
    >"$BATS_TEST_TMPDIR/leaky.md"
  run_bin -0 team memory collect T1 --file "agent-team:$BATS_TEST_TMPDIR/leaky.md"
  run_bin -1 --separate-stderr team memory approve agent-team-t1-memory-leaky
  [[ -n $stderr ]]
  assert_equal "$(logged proposal-approved)" ""
  [[ ! -e $TEAM_HOME/memory/agent-team/leaky.md ]]
}

@test "drop unfiles a filed memory and ticket turns a proposed rule into work" {
  run_bin -0 team memory collect T1 --file "agent-team:$memories"
  run_bin -0 team memory approve "$FACT_ID"

  run_bin -0 team memory drop "$FACT_ID" --reason "it was wrong"
  assert_equal "$output" "dropped $FACT_ID
removed memory/agent-team/drain-at-the-claim.md"
  [[ ! -e $TEAM_HOME/memory/agent-team/drain-at-the-claim.md ]]
  assert_equal "$(cat "$TEAM_HOME/memory/agent-team/MEMORY.md")" ""
  assert_equal "$(logged proposal-dropped | jq -c '{proposal, reason}')" "{\"proposal\":\"$FACT_ID\",\"reason\":\"it was wrong\"}"

  run_bin -0 team memory ticket "$RULE_ID" --summary "check every schema version in CI"
  assert_equal "$output" "$RULE_ID is work now"
  assert_equal "$(logged proposal-amended | jq -c '{proposal, kind, summary}')" \
    "{\"proposal\":\"$RULE_ID\",\"kind\":\"work\",\"summary\":\"check every schema version in CI\"}"
  run_bin -1 --separate-stderr team memory approve "$RULE_ID" --rule
  [[ -n $stderr ]]
}

@test "drop refuses a filed proposal whose memory records Daniel's word, and keeps the memory and the proposal" {
  dir=$TEAM_HOME/memory/agent-team
  run_bin -0 team memory collect T1 --file "agent-team:$memories"
  run_bin -0 team memory approve "$FACT_ID"
  filed=$dir/drain-at-the-claim.md
  as_filed=$(<"$filed")
  ledger=$(<"$TEAM_HOME/ledger.jsonl")
  nl=$'\n'

  for key in 'word: H2' 'asked: T4'; do
    printf '%s\n' "${as_filed/metadata:/metadata:$nl  $key}" >"$filed"
    before=$(cd "$dir" && tail -n +1 -- *.md)
    run_bin -1 --separate-stderr team memory drop "$FACT_ID" --reason "it was wrong"
    assert_equal "$output" ""
    assert_contains "$stderr" "memory/agent-team/drain-at-the-claim.md is a memory of Daniel's word, which is retired only through a memory review's ask"
    assert_equal "$(cd "$dir" && tail -n +1 -- *.md)" "$before"
    assert_equal "$(<"$TEAM_HOME/ledger.jsonl")" "$ledger"
  done

  printf '%s\n' "$as_filed" >"$filed"
  run_bin -0 team memory drop "$FACT_ID" --reason "it was wrong"
  assert_contains "$output" "removed memory/agent-team/drain-at-the-claim.md"
  [ ! -e "$filed" ]
}

@test "revise files a waiting rule, makes one work and drops one, as a review's changes file says" {
  local rule rows=$BATS_TEST_TMPDIR/changes.tsv
  for rule in second third; do
    printf '%s\n' "${RULE/schema-binds/$rule}" >>"$memories"
  done
  run_bin -0 team memory collect T1 --file "agent-team:$memories"
  keep_topics
  jq -cn '{ts: "2026-12-12T09:00:00Z", task: "T2", event: "opened", project: "agent-team",
    path: "memory-review", type: "chore", title: "Review", branch: "chore/T2-review", base: "dev",
    base_sha: ("0" * 40), worktree: "/w/T2"}' >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
  printf 'file\t%s\tci\nticket\t%s\tsay it in the lint\ndrop\t%s\tthe code does it\n' \
    "$RULE_ID" agent-team-t1-memory-second agent-team-t1-memory-third >"$rows"

  run_bin -0 team memory revise T2 --file "$rows"
  assert_equal "$output" "filed $RULE_ID as memory/agent-team/schema-binds.md
ticketed agent-team-t1-memory-second
dropped agent-team-t1-memory-third
rules: 1 filed, 1 ticketed, 1 dropped"
  assert_stamped "$TEAM_HOME/memory/agent-team/schema-binds.md" "$RULE" T2
  assert_equal "$(tail -n 1 "$TEAM_HOME/memory/agent-team/topic-ci.md")" \
    "- [the schema test binds every version](schema-binds.md)"
  assert_equal "$(logged proposal-approved | jq -r .note)" "memory review"
  assert_equal "$(logged proposal-dropped | jq -r .reason)" "the code does it"
  run_bin -0 team queue list
  assert_contains "$output" "say it in the lint"
}

@test "an approval whose file a crash left staged is filed once at the next start, and a filed memory deleted by hand stays deleted" {
  run_bin -0 team memory collect T1 --file "agent-team:$memories"
  run_bin -0 team memory approve "$RULE_ID" --rule
  rm "$TEAM_HOME/memory/agent-team/schema-binds.md"
  # The crash: the fact's approval logged and its text staged, but neither its file nor its line.
  jq -cn --arg id "$FACT_ID" '{ts: "2026-12-12T09:00:00Z", task: "team", event: "proposal-approved",
    proposal: $id, by: "coordinator"}' >>"$TEAM_HOME/ledger.jsonl"
  mkdir -p "$TEAM_HOME/.scratch/memory-filing"
  printf '%s\n' "$FACT" >"$TEAM_HOME/.scratch/memory-filing/$FACT_ID.md"
  teamd_test_stop

  run_bin -0 team memory list
  for _ in {1..50}; do
    [[ -e $TEAM_HOME/.scratch/memory-filing/$FACT_ID.md ]] || break
    pause 0.1
  done
  [[ ! -e $TEAM_HOME/.scratch/memory-filing/$FACT_ID.md ]]
  assert_equal "$(cat "$TEAM_HOME/memory/agent-team/drain-at-the-claim.md")" "$FACT"
  assert_equal "$(cat "$TEAM_HOME/memory/agent-team/MEMORY.md")" \
    "- [the schema test binds every version](schema-binds.md) - Compare every published version.
- [count effects from claim to settle](drain-at-the-claim.md) - A handler cut before its claim has done nothing."
  [[ ! -e $TEAM_HOME/memory/agent-team/schema-binds.md ]]

  # A second start finds nothing staged and files nothing again.
  teamd_test_stop
  run_bin -0 team memory list
  assert_equal "$(grep -c drain-at-the-claim "$TEAM_HOME/memory/agent-team/MEMORY.md")" "1"
}

@test "regroup --print-map, edited to move a memory to a new topic and applied with --map, gives the expected note and index; --dry-run writes nothing" {
  dir=$TEAM_HOME/memory/agent-team
  mkdir -p "$dir"
  for name in one two three; do
    printf -- '---\nname: %s\ndescription: the %s fact\n---\n\nBody of %s.\n' "$name" "$name" "$name" >"$dir/$name.md"
  done
  printf -- '- [the one fact](one.md)\n- [the two fact](two.md)\n- [the three fact](three.md)\n' >"$dir/MEMORY.md"

  run_bin -0 --separate-stderr team memory regroup agent-team --print-map
  assert_equal "$output" "one	index
two	index
three	index
# reached by no index line:"
  map=$BATS_TEST_TMPDIR/map.tsv
  printf 'topic\tarea\tOne area\ntopic\tother\tAnother area\n' >"$map"
  printf 'one\tarea\ntwo\tother\nthree\tretire\tits fact has ended\n' >>"$map"
  before=$(cd "$dir" && cat -- *.md)

  run_bin -0 team memory regroup agent-team --map "$map" --dry-run
  assert_equal "$output" "dry run: nothing written
topic-area.md: 1 memories, 103 bytes
topic-other.md: 1 memories, 108 bytes
MEMORY.md: 2 lines, 60 characters
retired three: its fact has ended"
  assert_equal "$(cd "$dir" && cat -- *.md)" "$before"
  [[ ! -e $dir/topic-area.md ]]

  run_bin -0 team memory regroup agent-team --map "$map"
  assert_equal "$(cat "$dir/MEMORY.md")" "- [One area](topic-area.md)
- [Another area](topic-other.md)"
  assert_equal "$(tail -n 1 "$dir/topic-area.md")" "- [the one fact](one.md)"
  assert_equal "$(tail -n 1 "$dir/topic-other.md")" "- [the two fact](two.md)"
  [[ ! -e $dir/three.md ]]
  run_bin -0 team memory regroup agent-team --print-map
  assert_equal "$output" "topic	area	One area
topic	other	Another area
one	area
two	other
# reached by no index line:"

  run_bin -1 --separate-stderr team memory regroup agent-team --map "$BATS_TEST_TMPDIR/none.tsv"
  assert_contains "$stderr" "none.tsv is not there"
  printf 'topic\tarea\tOne area\n' >"$map"
  run_bin -1 --separate-stderr team memory regroup agent-team --map "$map"
  assert_contains "$stderr" "memory/agent-team/one.md has no row in the map"
  assert_contains "$stderr" "memory/agent-team/two.md has no row in the map"
  run_bin -0 --separate-stderr team memory regroup --help
  assert_contains "$output" "--print-map"
}

@test "regroup refuses a map that retires a memory recording Daniel's word, in a dry run too, and retires none of it" {
  dir=$TEAM_HOME/memory/agent-team
  mkdir -p "$dir"
  printf -- '---\nname: said\ndescription: what was said\nmetadata:\n  word: H2\n---\n\nBody.\n' >"$dir/said.md"
  printf -- '---\nname: put\ndescription: what was put\nmetadata:\n  asked: T4\n---\n\nBody.\n' >"$dir/put.md"
  printf -- '---\nname: plain\ndescription: a plain fact\n---\n\nBody.\n' >"$dir/plain.md"
  printf -- '- [what was said](said.md)\n- [what was put](put.md)\n- [a plain fact](plain.md)\n' >"$dir/MEMORY.md"
  map=$BATS_TEST_TMPDIR/map.tsv
  printf 'said\tretire\tended\nput\tretire\tended\nplain\tretire\tended\n' >"$map"
  before=$(cd "$dir" && tail -n +1 -- *.md)
  ledger=$(<"$TEAM_HOME/ledger.jsonl")

  for dry in '' --dry-run; do
    run_bin -1 --separate-stderr team memory regroup agent-team --map "$map" ${dry:+"$dry"}
    assert_equal "$output" ""
    assert_contains "$stderr" "memory/agent-team/said.md is a memory of Daniel's word, which is retired only through a memory review's ask: give its row a topic or index"
    assert_contains "$stderr" "memory/agent-team/put.md is a memory of Daniel's word"
    [[ $stderr != *plain* ]]
    assert_equal "$(cd "$dir" && tail -n +1 -- *.md)" "$before"
    assert_equal "$(<"$TEAM_HOME/ledger.jsonl")" "$ledger"
  done

  printf 'said\tindex\nput\tindex\nplain\tretire\tended\n' >"$map"
  run_bin -0 team memory regroup agent-team --map "$map"
  assert_contains "$output" "retired plain: ended"
  [ ! -e "$dir/plain.md" ]
  [ -f "$dir/said.md" ]
  [ -f "$dir/put.md" ]
}

@test "check reads the team home with no teamd: exit 0 on a clean index, exit 1 naming each finding, --json with the same status" {
  dir=$TEAM_HOME/memory/agent-team
  mkdir -p "$dir"
  for name in one two; do
    printf -- '---\nname: %s\ndescription: the %s fact\n---\n\nBody of %s.\n' "$name" "$name" "$name" >"$dir/$name.md"
  done
  printf -- '- [the one fact](one.md)\n- [the two fact](two.md)\n' >"$dir/MEMORY.md"
  mkdir -p "$TEAM_HOME/memory/coordinator"
  printf -- '- [gone](gone.md)\n' >"$TEAM_HOME/memory/coordinator/MEMORY.md"

  run_bin -1 team memory check
  assert_equal "$output" "agent-team: MEMORY.md 2 lines, 49 characters
coordinator: MEMORY.md 1 line, 17 characters
coordinator: MEMORY.md links gone.md, which is missing"
  run_bin -0 team memory check agent-team
  assert_equal "$output" "agent-team: MEMORY.md 2 lines, 49 characters"
  run_bin -1 team memory check --json
  assert_equal "$(jq -c '[.limits.lines, .limits.note_bytes, (.projects | map(.project))]' <<<"$output")" '[200,4096,["agent-team","coordinator"]]'
  assert_equal "$(jq -c '.projects[1].missing' <<<"$output")" '[{"file":"MEMORY.md","link":"gone.md"}]'
  run_bin -0 --separate-stderr team memory check --help=full
  assert_contains "$output" "Exits 0 with no finding, 1 with any"
}

@test "each memory verb is refused to a worker session, logging nothing" {
  run_bin -0 team memory collect T1 --file "agent-team:$memories"
  refuses_workers "keeps no memory" "$REPO_ROOT/bin/team" memory collect T1 --file "agent-team:$memories"
  refuses_workers "keeps no memory" "$REPO_ROOT/bin/team" memory approve "$FACT_ID"
  refuses_workers "keeps no memory" "$REPO_ROOT/bin/team" memory drop "$FACT_ID" --reason r
  refuses_workers "keeps no memory" "$REPO_ROOT/bin/team" memory regroup agent-team --map "$memories"
  refuses_workers "keeps no memory" "$REPO_ROOT/bin/team" memory revise T1 --file "$memories"
  refuses_workers "keeps no memory" "$REPO_ROOT/bin/team" memory ticket "$RULE_ID" --summary x
}
