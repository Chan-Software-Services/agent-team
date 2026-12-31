#!/usr/bin/env bats
# The library's ledger_append: every script's event is checked against the ledger contract,
# including that the script appending it is the kind's writer.

load helpers/common

setup() {
  sandbox
  mkdir -p "$BATS_TEST_TMPDIR/bin"
}

# Run a script named <name> that sources this checkout's library and appends <event>, waiting
# <seconds> for the ledger's lock when given: append_as <name> <event> [<seconds>]
append_as() {
  local script=$BATS_TEST_TMPDIR/bin/$1
  cat >"$script" <<SCRIPT
#!/usr/bin/env bash
set -euo pipefail
source "$REPO_ROOT/bin/lib/team.sh" "\$@"
ledger_append "\$1" \${2:+"\$2"}
SCRIPT
  chmod +x "$script"
  guard_sandbox
  run "$script" "${@:2}"
}

# What the contract says of <event> from teamd, whose lines no caller appends:
# check_as_teamd <event>
check_as_teamd() {
  run "$TEAM_TEAMD" ledger check --writer teamd <<<"$1"
}

# The ledger's lines after the thread and opened of opened_task.
after_opened() {
  tail -n +3 "$TEAM_HOME/ledger.jsonl"
}

@test "an event that meets the contract is appended by its writer" {
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "0"
  assert_equal "$(jq -c 'del(.v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":{"door":"discord","id":"1563"}}'
  assert_equal "$(jq -c .v "$TEAM_HOME/ledger.jsonl")" "$(schema_version)"
  append_as team-thread '{"ts":"2026-10-22T02:01:00Z","task":"T7","event":"walk-message","message":{"door":"discord","id":"1564"}}'
  assert_equal "$status" "0"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.prev)')" '{"ts":"2026-10-22T02:01:00Z","task":"T7","event":"walk-message","message":{"door":"discord","id":"1564"},"writer":"team-thread","v":'"$(schema_version)"'}'
}

@test "an event is refused, with nothing appended, when it breaks the contract" {
  append_as team-log '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"plan-approval-withdrawn"}'
  assert_equal "$status" "1"
  assert_contains "$output" "team-log: refusing a ledger event: plan-approval-withdrawn needs message"
  # A door's reference is an object naming a door teamd knows; an event is upcast first, so a
  # reference's digits, string or whole number, become one, and anything else stays as written.
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":{"door":"slack","id":"1563"}}'
  assert_contains "$output" "message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got an object that is not one"
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":true}'
  assert_contains "$output" "message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a boolean"
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"t1563"}'
  assert_contains "$output" "message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a string"
  append_as team-thread '{"task":"T7","event":"walk-message","message":"1563"}'
  assert_contains "$output" "missing ts"
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"thred","conversation":"1563"}'
  assert_contains "$output" "unknown event kind 'thred'"
  append_as team-thread '["not", "an object"]'
  assert_contains "$output" "not a JSON object for the ledger"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "an event in version 1's names is refused naming each kind and field with its new name, appending nothing" {
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"thread","discord_thread":"1563"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: refusing a ledger event: thread is version 1's name; write conversation; thread.discord_thread is version 1's name; write conversation"
  append_as team-log '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"merge-approved","url":"https://github.com/o/p/pull/5","discord_message":"1563"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-log: refusing a ledger event: merge-approved.discord_message is version 1's name; write message"
  append_as team-ui '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk","thread":"interview"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-ui: refusing a ledger event: walk.thread is version 1's name; write conversation_kind"
  append_as team-close '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"closed","threads":["1563"]}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-close: refusing a ledger event: closed.threads is version 1's name; write conversations"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "an event that is not JSON, or more than one object, is refused as such, and a teamd that fails or cannot run shows its last line, or its exit when it said nothing" {
  append_as team-thread 'not json'
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: not a JSON object for the ledger: not json"
  append_as team-thread '{"a": 1} {"b": 2}'
  assert_equal "$status" "1"
  assert_equal "$output" 'team-thread: not one JSON object for the ledger: {"a": 1} {"b": 2}'
  # Two lines with an address go through the data check's teamd ledger check, and are one refusal
  # too.
  append_as team-thread $'{"a": "x@example.com"}\n{"b": 2}'
  assert_equal "$status" "1"
  assert_equal "$output" $'team-thread: not one JSON object for the ledger: {"a": "x@example.com"}\n{"b": 2}'
  # Any failure of teamd's, whatever its exit, is exit 1 with its last line on stderr.
  printf '%s\n' '#!/usr/bin/env bash' 'echo "a first line" >&2' 'echo "teamd: its last line" >&2' 'exit 70' \
    >"$BATS_TEST_TMPDIR/teamd"
  chmod +x "$BATS_TEST_TMPDIR/teamd"
  TEAM_TEAMD=$BATS_TEST_TMPDIR/teamd append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: teamd: its last line"
  chmod -x "$BATS_TEST_TMPDIR/teamd"
  TEAM_TEAMD=$BATS_TEST_TMPDIR/teamd append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: TEAM_TEAMD names $BATS_TEST_TMPDIR/teamd, which is not an executable file"
  # A teamd that ends saying nothing, killed by a signal, is named by its exit.
  printf '%s\n' '#!/usr/bin/env bash' 'kill -9 $$' >"$BATS_TEST_TMPDIR/teamd"
  chmod +x "$BATS_TEST_TMPDIR/teamd"
  TEAM_TEAMD=$BATS_TEST_TMPDIR/teamd append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: teamd exited 137 and said nothing"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl" 2>/dev/null)" ""
}

@test "an append that dies leaves the caller's own variables to its exit action, whatever names they share" {
  local script=$BATS_TEST_TMPDIR/bin/team-thread names='task event push inbox writer checked problems teamd err out line'
  cat >"$script" <<SCRIPT
#!/usr/bin/env bash
set -euo pipefail
source "$REPO_ROOT/bin/lib/team.sh" "\$@"
for name in $names; do printf -v "\$name" '%s' "mine-\$name"; done
team_exit_trap 'for name in $names; do printf "%s " "\${!name}"; done >&2'
ledger_append "\$1"
SCRIPT
  chmod +x "$script"
  guard_sandbox
  printf '%s\n' '#!/usr/bin/env bash' 'echo "teamd: refused" >&2' 'exit 1' >"$BATS_TEST_TMPDIR/teamd"
  chmod +x "$BATS_TEST_TMPDIR/teamd"
  local mine='mine-task mine-event mine-push mine-inbox mine-writer mine-checked mine-problems mine-teamd mine-err mine-out mine-line '
  TEAM_TEAMD=$BATS_TEST_TMPDIR/teamd run "$script" '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: teamd: refused
$mine"
  # An event an address may be in dies at the data check's teamd ledger check, before the append.
  TEAM_TEAMD=$BATS_TEST_TMPDIR/teamd run "$script" '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"conversation","note":"x@example.com"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: teamd: refused
$mine"
}

@test "a review whose sent_back holds whole numbers as strings is refused, a form only --check takes" {
  opened_task T7
  local review='{"ts":"2026-10-27T02:00:00Z","task":"T7","event":"review","verdict":"findings","head":"a1b2c3d","findings":{"blocking":1,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0},"guarded":[]'
  append_as team-log "$review,\"sent_back\":[\"5\"]}"
  assert_equal "$status" "1"
  assert_contains "$output" 'team-log: refusing a ledger event: sent_back must be a list of whole numbers, got "5"'
  assert_equal "$(after_opened)" ""
  append_as team-log "$review,\"sent_back\":[5]}"
  assert_equal "$status" "0"
}

@test "a launch may name its model, as a string, written by team-worker" {
  local launch='{"ts":"2026-10-27T02:00:00Z","task":"T7","event":"launch","role":"reviewer","session":"4f2a9c1e","worktree":"/w","toolkits":[]'
  append_as team-worker "$launch,\"model\":\"sonnet\"}"
  assert_equal "$status" "0"
  append_as team-worker "$launch,\"model\":5}"
  assert_equal "$status" "1"
  assert_contains "$output" "model must be a string, got a number"
  append_as team-worker "$launch}"
  assert_equal "$status" "0"
  assert_equal "$(jq -c '.model' "$TEAM_HOME/ledger.jsonl")" $'"sonnet"\nnull'
}

@test "an ops launch may name its request's message, an id; no other role's launch may" {
  local launch='{"ts":"2026-10-27T02:00:00Z","task":"T7","event":"launch","session":"4f2a9c1e","worktree":"/w","toolkits":["prod-read"],"request":"https://discord.com/channels/1/2/1564000000000000001"'
  append_as team-worker "$launch,\"role\":\"ops\",\"message\":\"1564000000000000001\"}"
  assert_equal "$status" "0"
  append_as team-worker "$launch,\"role\":\"ops\",\"message\":\"the request\"}"
  assert_equal "$status" "1"
  assert_contains "$output" "message must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a string"
  append_as team-worker "$launch,\"role\":\"builder\",\"message\":\"1564000000000000002\"}"
  assert_equal "$status" "1"
  assert_contains "$output" 'team-worker: refusing a ledger event: a launch'"'"'s message is only for role ops, not "builder"'
  assert_equal "$(jq -c .message "$TEAM_HOME/ledger.jsonl")" '{"door":"discord","id":"1564000000000000001"}'
  # team-log --check holds the lines of the ledger to the same, from strict_from on.
  echo "$launch,\"role\":\"reviewer\",\"message\":\"1564000000000000003\"}" >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log --check
  assert_contains "$output" "a launch's message is only for role ops, not \"reviewer\""
}

@test "a builder's launch may name its ticket; no other role's launch may" {
  local launch='{"ts":"2026-11-11T02:00:00Z","task":"T7","event":"launch","session":"4f2a9c1e","worktree":"/w","toolkits":[],"branch":"feat/T7-x--03"'
  append_as team-worker "$launch,\"role\":\"builder\",\"ticket\":\"03\"}"
  assert_equal "$status" "0"
  append_as team-worker "$launch,\"role\":\"reviewer\",\"ticket\":\"03\"}"
  assert_equal "$status" "1"
  assert_contains "$output" 'team-worker: refusing a ledger event: a launch'"'"'s ticket is only for role builder, not "reviewer"'
  assert_equal "$(jq -c '[.role, .ticket]' "$TEAM_HOME/ledger.jsonl")" '["builder","03"]'
}

@test "an ops done may carry its report's length and its relay, and a question its text or its length, one of them" {
  opened_task T7
  local at='"ts":"2026-11-09T02:00:00Z","task":"T7"'
  append_as team-log "{$at,\"event\":\"done\",\"role\":\"ops\",\"session\":\"d0000001\",\"report_chars\":412,\"relay\":\"1564000000000000001\"}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"done\",\"role\":\"ops\",\"session\":\"d0000001\",\"report_chars\":\"412\"}"
  assert_equal "$status" "1"
  assert_contains "$output" "team-log: refusing a ledger event: report_chars must be a number, got a string"
  append_as team-log "{$at,\"event\":\"done\",\"role\":\"ops\",\"session\":\"d0000001\",\"report_chars\":412,\"relay\":\"the relay\"}"
  assert_equal "$status" "1"
  assert_contains "$output" "relay must be a door's reference, {\"door\": <its door>, \"id\": <its id>}, got a string"
  append_as team-log "{$at,\"event\":\"done\",\"role\":\"builder\",\"session\":\"b0000001\",\"report_chars\":12}"
  assert_equal "$status" "1"
  assert_contains "$output" 'team-log: refusing a ledger event: a done'"'"'s report_chars is only for role ops, not "builder"'
  append_as team-log "{$at,\"event\":\"done\",\"role\":\"builder\",\"session\":\"b0000001\",\"relay\":\"1564000000000000001\"}"
  assert_equal "$status" "1"
  assert_contains "$output" 'a done'"'"'s relay is only for role ops, not "builder"'
  check_as_teamd "{$at,\"event\":\"question\",\"role\":\"ops\",\"chars\":812,\"message\":\"1564000000000000002\"}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"question\",\"role\":\"builder\",\"text\":\"which store?\"}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"question\",\"role\":\"ops\",\"text\":\"which store?\",\"chars\":12}"
  assert_equal "$status" "1"
  assert_contains "$output" "team-log: refusing a ledger event: a question takes text or chars, not both"
  append_as team-log "{$at,\"event\":\"question\",\"role\":\"ops\"}"
  assert_equal "$status" "1"
  assert_contains "$output" "team-log: refusing a ledger event: a question needs text or chars"
  append_as team-log "{$at,\"event\":\"question\",\"role\":\"builder\",\"text\":\"\"}"
  assert_equal "$status" "1"
  assert_contains "$output" "a question needs text or chars"
  append_as team-log "{$at,\"event\":\"question\",\"role\":\"builder\",\"chars\":12}"
  assert_equal "$status" "1"
  assert_contains "$output" 'a question'"'"'s chars is only for role ops, not "builder"'
  assert_equal "$(after_opened | jq -c '{event, role}')" '{"event":"done","role":"ops"}
{"event":"question","role":"builder"}'
  # team-log --check holds the ledger's lines to the same, from strict_from on.
  echo "{$at,\"event\":\"question\",\"role\":\"ops\"}" >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-log --check
  assert_contains "$output" "ledger.jsonl:5: a question needs text or chars"
}

@test "an address at a public provider in a list's item is refused, naming the item and never the value" {
  local provider=gmail.com
  append_as team-worker '{"ts":"2026-10-27T02:00:00Z","task":"T7","event":"launch","role":"reviewer","session":"4f2a9c1e","worktree":"/w","toolkits":["browser","x@'"$provider"'"]}'
  assert_equal "$status" "1"
  assert_contains "$output" "team-worker: refusing a ledger event: toolkits.1 holds 1 email address at a public provider"
  [[ $output != *"x@$provider"* ]]
  [[ ! -s $TEAM_HOME/ledger.jsonl ]]
}

@test "legacy shapes are refused at append time, whatever their ts" {
  append_as team-close '{"ts":"2026-10-01T00:00:00Z","task":"T1","event":"closed"}'
  assert_equal "$status" "1"
  assert_contains "$output" "closed needs archive"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "an event is refused when the appending script is not the kind's writer" {
  append_as team-log '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"conversation","conversation":"1563"}'
  assert_equal "$status" "1"
  assert_contains "$output" "conversation events are written by teamd, not team-log"
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"resumed"}'
  assert_contains "$output" "resumed events are written by team-log or team-timers or teamd, not team-thread"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "a plan-time merge approval, its withdrawal, a review's finding fields and a merge's approval meet the contract" {
  opened_task T7
  local at='"ts":"2026-10-31T02:00:00Z","task":"T7"'
  append_as team-log "{$at,\"event\":\"merge-preapproved\",\"project\":\"proj\",\"ask\":\"plan\",\"message\":\"1563\",\"scope\":[\"src/\"]}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"merge-preapproval-withdrawn\",\"project\":\"proj\",\"message\":\"1564\"}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"a1b2c3d\",\"findings\":{\"note\":1},\"guarded\":[]}"
  assert_equal "$status" "0"
  append_as team-merge "{$at,\"event\":\"merged\",\"pr\":5,\"merge\":\"b2c3d4e\",\"head\":\"a1b2c3d\",\"by\":\"m\",\"approval\":\"plan\"}"
  assert_equal "$status" "0"
  assert_equal "$(after_opened | jq -r .event)" "merge-preapproved
merge-preapproval-withdrawn
review
merged"

  append_as team-log "{$at,\"event\":\"merge-preapproved\",\"project\":\"proj\",\"ask\":\"plan\",\"message\":\"1563\",\"scope\":\"src/\"}"
  assert_contains "$output" "scope must be a list, got a string"
  append_as team-log "{$at,\"event\":\"merge-preapproved\",\"project\":\"proj\",\"message\":\"1563\",\"scope\":[]}"
  assert_contains "$output" "merge-preapproved needs ask"
  append_as team-log "{$at,\"event\":\"merge-preapproval-withdrawn\",\"message\":\"1564\"}"
  assert_contains "$output" "merge-preapproval-withdrawn needs project"
  append_as team-merge "{$at,\"event\":\"merge-preapproved\",\"project\":\"proj\",\"ask\":\"plan\",\"message\":\"1563\",\"scope\":[\"src/\"]}"
  assert_contains "$output" "merge-preapproved events are written by team-log, not team-merge"
  append_as team-log "{$at,\"event\":\"review\",\"verdict\":\"pass\",\"head\":\"a1b2c3d\",\"findings\":[1],\"guarded\":{}}"
  assert_contains "$output" "findings must be an object, got a list; guarded must be a list, got an object"
  append_as team-merge "{$at,\"event\":\"merged\",\"pr\":5,\"merge\":\"b2c3d4e\",\"head\":\"a1b2c3d\",\"by\":\"m\",\"approval\":\"per-head\"}"
  assert_contains "$output" "approval must be one of head, default, plan, standing"
  assert_equal "$(after_opened | wc -l)" "4"
}

@test "a plan approval meets the contract: by Daniel, with their ask and message, or the coordinator, with neither; a withdrawal names a message" {
  opened_task T7
  local at='"ts":"2026-11-11T02:00:00Z","task":"T7"'
  local plan='"plan":{"tasks/T7/plan.md":"ab12"},"scope":["src/"]'
  # Daniel's carries their message, which teamd appends for team word log once it read it back.
  append_as team-log "{$at,\"event\":\"plan-approved\",\"by\":\"Daniel\",\"ask\":\"plan\",\"message\":\"1563\",$plan}"
  assert_equal "$output" "team-log: refusing a ledger event: a plan-approved's message is written by teamd, not team-log"
  check_as_teamd "{$at,\"event\":\"plan-approved\",\"by\":\"Daniel\",\"ask\":\"plan\",\"message\":\"1563\",$plan}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"plan-approved\",\"by\":\"coordinator\",$plan}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"plan-approval-withdrawn\",\"message\":\"1564\"}"
  assert_equal "$status" "0"
  assert_equal "$(after_opened | jq -r .event)" "plan-approved
plan-approval-withdrawn"

  append_as team-log "{$at,\"event\":\"plan-approved\",\"by\":\"daniel\"}"
  assert_contains "$output" "by must be one of Daniel, coordinator"
  check_as_teamd "{$at,\"event\":\"plan-approved\",\"by\":\"coordinator\",\"ask\":\"plan\",\"message\":\"1563\"}"
  assert_equal "$output" "refusing a ledger event: a plan-approved's ask is only for by Daniel, not \"coordinator\"; a plan-approved's message is only for by Daniel, not \"coordinator\""
  append_as team-log "{$at,\"event\":\"plan-approved\",\"by\":\"coordinator\",\"ask\":\"plan\"}"
  assert_contains "$output" "ask"
  append_as team-log "{$at,\"event\":\"plan-approved\",\"by\":\"coordinator\",\"plan\":[\"tasks/T7/plan.md\"],\"scope\":\"src/\"}"
  assert_contains "$output" "plan must be an object, got a list; scope must be a list, got a string"
  append_as team-log "{$at,\"event\":\"plan-approval-withdrawn\"}"
  assert_contains "$output" "plan-approval-withdrawn needs message"
  append_as team-merge "{$at,\"event\":\"plan-approval-withdrawn\",\"message\":\"1564\"}"
  assert_contains "$output" "plan-approval-withdrawn events are written by team-log, not team-merge"
  assert_equal "$(after_opened | wc -l)" "2"
}

# plan_approval and the phase over the events read from stdin, one JSON object per line, each of
# T1, from an opened feature task, a minute apart, each read in version 2's names (wire_upcast):
# approval_of
approval_of() {
  jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast";
    [{event: "opened", path: "feature", project: "proj", worktree: "/w/1"}] + . | to_entries
    | map(.key as $n | {ts: ("2026-11-01T00:00:00Z" | fromdate + $n * 60 | todate), task: "T1"} + .value | wire_upcast)
    | [plan_approval, phase]'
}

@test "plan_approval reads the latest approval or withdrawal, an approval with no plan as the coordinator's and legacy, and the phase builds only while it is approved" {
  local daniel='{"event": "plan-approved", "by": "Daniel", "ask": "plan", "message": "1563", "plan": {"tasks/T1/plan.md": "ab12"}, "scope": ["src/"]}'
  local coordinator='{"event": "plan-approved", "by": "coordinator", "plan": {"tasks/T1/plan.md": "cd34"}}'
  local legacy='{"event": "plan-approved", "by": "Daniel", "message": "1565"}'
  local withdrawn='{"event": "plan-approval-withdrawn", "message": "1564"}'
  local launch='{"event": "launch", "role": "builder", "session": "b1"}'
  assert_equal "$(approval_of </dev/null)" '[null,"planning"]'
  assert_equal "$(approval_of <<<"$daniel")" \
    '[{"state":"approved","by":"Daniel","ask":"plan","message":{"door":"discord","id":"1563"},"plan":{"tasks/T1/plan.md":"ab12"},"scope":["src/"],"parallel":null,"ts":"2026-11-01T00:01:00Z","legacy":false,"word":"logged"},"building"]'
  assert_equal "$(approval_of <<<"$coordinator")" \
    '[{"state":"approved","by":"coordinator","ask":null,"message":null,"plan":{"tasks/T1/plan.md":"cd34"},"scope":null,"parallel":null,"ts":"2026-11-01T00:01:00Z","legacy":false,"word":null},"building"]'
  # A line from before T276 has no plan: never Daniel's read-back word, whatever its by.
  assert_equal "$(approval_of <<<"$legacy")" \
    '[{"state":"approved","by":"coordinator","ask":null,"message":{"door":"discord","id":"1565"},"plan":null,"scope":null,"parallel":null,"ts":"2026-11-01T00:01:00Z","legacy":true,"word":null},"building"]'
  # A withdrawal takes the building task back to planning, where no builder launch or ticket-done
  # moves it, until the plan is approved again.
  assert_equal "$(printf '%s\n' "$daniel" "$withdrawn" | approval_of)" \
    '[{"state":"withdrawn","by":null,"ask":null,"message":{"door":"discord","id":"1564"},"plan":null,"scope":null,"parallel":null,"ts":"2026-11-01T00:02:00Z","legacy":false,"word":null},"planning"]'
  assert_equal "$(printf '%s\n' "$daniel" "$withdrawn" "$launch" '{"event": "ticket-done", "ticket": "01", "commits": ["a1b2c3d"]}' | approval_of | jq -c '[.[0].state, .[1]]')" \
    '["withdrawn","planning"]'
  assert_equal "$(printf '%s\n' "$daniel" "$withdrawn" "$coordinator" | approval_of | jq -c '[.[0].state, .[0].by, .[1]]')" \
    '["approved","coordinator","building"]'
  # The phases' caps are the approval's, and a withdrawal names none.
  assert_equal "$(jq -c '. + {parallel: "2,1"}' <<<"$coordinator" | approval_of | jq -c '.[0].parallel')" '"2,1"'
  # A withdrawal once the PR is up leaves the review phase as it is.
  assert_equal "$(printf '%s\n' "$daniel" "$launch" '{"event": "pr", "url": "https://github.com/o/p/pull/5", "head": "a1b2c3d"}' "$withdrawn" \
    | approval_of | jq -c '[.[0].state, .[1]]')" '["withdrawn","in-review"]'
  # Daniel's word carries its re-check's state: a voided or deferred one does not stand
  # (plan_stands), and a deferred one read back unchanged stands again.
  local word='"word": "plan-approved/T1/1563"'
  stands() {
    jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast";
      [{event: "opened", path: "feature", project: "proj", worktree: "/w/1"}] + . | map({task: "T1"} + . | wire_upcast)
      | [plan_approval.word, plan_stands]'
  }
  assert_equal "$(stands <<<"$daniel")" '["logged",true]'
  assert_equal "$(printf '%s\n' "$daniel" "{\"event\": \"word-voided\", $word, \"reason\": \"edited\"}" | stands)" '["voided",false]'
  assert_equal "$(printf '%s\n' "$daniel" "{\"event\": \"word-deferred\", $word, \"reason\": \"503\"}" | stands)" '["deferred",false]'
  assert_equal "$(printf '%s\n' "$daniel" "{\"event\": \"word-deferred\", $word, \"reason\": \"503\"}" "{\"event\": \"word-confirmed\", $word}" | stands)" '["logged",true]'
  # The coordinator's approval names no word of Daniel's, so no re-check reaches it.
  assert_equal "$(stands <<<"$coordinator")" '[null,true]'
}

# merge_gates over the events read from stdin, as approval_of reads them, for PR 5 of proj at the
# head a1b2c3d4e5, held to the bar <own> (merge_gates' $own, as own_bar gives it: false, the team's
# own project as {"own": true, "app": <the reviewer App's id or null>}, or a project the App posts
# for beside it as {"own": false, "app": <the App's id>}), with the ledger's merge-default-withdrawn
# and merge-default-restored events <withdrawals> (a JSON array, default none, read in version 2's
# names too), a string printed raw: gates_of [<own>] [<filter>] [<withdrawals>]
gates_of() {
  jq -L "$REPO_ROOT/bin/lib" -src --argjson own "${1:-false}" --argjson withdrawals "${3:-[]}" 'include "ledger"; include "upcast";
    [{event: "opened", path: "feature", project: "proj", branch: "feat/T1-x", worktree: "/w/1"},
     {event: "pr", url: "https://github.com/o/p/pull/5", head: "a1b2c3d4"}] + . | to_entries
    | map(.key as $n | {ts: ("2026-11-01T00:00:00Z" | fromdate + $n * 60 | todate), task: "T1"} + .value | wire_upcast)
    | merge_gates("https://github.com/o/p/pull/5"; "a1b2c3d4e5"; "proj"; $own; $withdrawals | map(wire_upcast))
    | '"${2:-.}"
}

# checks_wait over the events given, one JSON object each, of T1, after an opened feature task, a
# minute apart from 2026-11-01T00:01:00Z: waits_of <event>...
waits_of() {
  printf '%s\n' "$@" | jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast";
    [{event: "opened", path: "feature", project: "proj", branch: "feat/T1-x", worktree: "/w/1"}] + . | to_entries
    | map(.key as $n | {ts: ("2026-11-01T00:00:00Z" | fromdate + $n * 60 | todate), task: "T1"} + .value)
    | checks_wait'
}

# A ci event of PR 5 at <head> with <outcome>, or a ci-rerun of PR 5's check <name> at <head>:
# ci_of <outcome> <head>; rerun_of <name> <head>
ci_of() {
  jq -cn --arg outcome "$1" --arg head "$2" '{event: "ci", url: "https://github.com/o/p/pull/5", head: $head, outcome: $outcome}'
}
rerun_of() {
  jq -cn --arg check "$1" --arg head "$2" '{event: "ci-rerun", url: "https://github.com/o/p/pull/5", head: $head, check: $check, run: "42", job: "43"}'
}

@test "checks_wait names the head a pass waits on the checks of, its latest wait's end, since when (the latest end or rerun), and the checks rerun on it" {
  local url=https://github.com/o/p/pull/5
  local pr='{"event": "pr", "url": "https://github.com/o/p/pull/5", "head": "a1b2c3d4"}'
  local pass='{"event": "review", "verdict": "pass", "head": "a1b2c3d4"}'
  local findings='{"event": "review", "verdict": "findings", "head": "a1b2c3d4"}'
  local up='{"event": "caught-up", "url": "https://github.com/o/p/pull/5", "from": "a1b2c3d4", "head": "b2c3d4e5", "base": "0f0f0f0f"}'
  local up2='{"event": "caught-up", "url": "https://github.com/o/p/pull/5/", "from": "b2c3d4e5", "head": "c3d4e5f6", "base": "0e0e0e0e"}'
  local merged='{"event": "merged", "pr": 5, "url": "https://github.com/o/p/pull/5", "merge": "m1", "head": "a1b2c3d4", "by": "Daniel"}'
  # waiting_on <head> <since> <state> [<reruns>]: the value expected of a wait on PR 5, reviewed at
  # a1b2c3d4.
  waiting_on() {
    jq -cn --arg url "$url" --arg head "$1" --arg since "2026-11-01T00:0$2:00Z" --arg state "$3" --argjson reruns "${4:-[]}" \
      '{url: $url, reviewed: "a1b2c3d4", head: $head, since: $since, state: $state, reruns: $reruns}'
  }
  # No review, a findings review last, a pass with no PR, and a pass whose PR merged: no wait.
  assert_equal "$(waits_of)" "null"
  assert_equal "$(waits_of "$pr")" "null"
  assert_equal "$(waits_of "$pr" "$findings")" "null"
  assert_equal "$(waits_of "$pr" "$pass" "$findings")" "null"
  assert_equal "$(waits_of "$pass")" "null"
  assert_equal "$(waits_of "$pr" "$pass" "$merged")" "null"
  # A pass waits on its own head, since the pass, until a wait ends.
  assert_equal "$(waits_of "$pr" "$pass")" "$(waiting_on a1b2c3d4 2 waiting)"
  # A catch-up made from the passed head, and one made from that, moves the wait to the merge.
  assert_equal "$(waits_of "$pr" "$pass" "$up")" "$(waiting_on b2c3d4e5 3 waiting)"
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$up2")" "$(waiting_on c3d4e5f6 4 waiting)"
  # A catch-up from another head, or one logged before the pass, does not.
  assert_equal "$(waits_of "$pr" "$pass" "$up2")" "$(waiting_on a1b2c3d4 2 waiting)"
  assert_equal "$(waits_of "$pr" "$up" "$pass")" "$(waiting_on a1b2c3d4 3 waiting)"
  # Each outcome of a wait on the head, a full sha matching it by prefix, sets the state and since.
  local outcome
  for outcome in passed failed infrastructure pending; do
    assert_equal "$(waits_of "$pr" "$pass" "$(ci_of "$outcome" a1b2c3d4e5f60718)")" "$(waiting_on a1b2c3d4 3 "$outcome")"
  done
  # The latest wait's end counts; one of another head, of another PR, or logged before the pass
  # does not.
  assert_equal "$(waits_of "$pr" "$pass" "$(ci_of pending a1b2c3d4)" "$(ci_of passed a1b2c3d4)")" "$(waiting_on a1b2c3d4 4 passed)"
  assert_equal "$(waits_of "$pr" "$pass" "$(ci_of passed ffff0000)")" "$(waiting_on a1b2c3d4 2 waiting)"
  assert_equal "$(waits_of "$pr" "$pass" "$(ci_of passed a1b2c3d4 | jq -c '.url = "https://github.com/o/p/pull/6"')")" "$(waiting_on a1b2c3d4 2 waiting)"
  assert_equal "$(waits_of "$pr" "$(ci_of failed a1b2c3d4)" "$pass")" "$(waiting_on a1b2c3d4 3 waiting)"
  # After a catch-up, a wait on the passed head is an old one, and a wait on the merge counts.
  assert_equal "$(waits_of "$pr" "$pass" "$(ci_of passed a1b2c3d4)" "$up")" "$(waiting_on b2c3d4e5 4 waiting)"
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of passed a1b2c3d4)")" "$(waiting_on b2c3d4e5 3 waiting)"
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of failed b2c3d4e5)")" "$(waiting_on b2c3d4e5 4 failed)"
  # The checks rerun on the head, each named once in the order first rerun, since the latest of
  # them, whose wait starts again; a rerun of another head is not.
  assert_equal "$(waits_of "$pr" "$pass" "$(rerun_of 'smoke-shards (1)' a1b2c3d4)" "$(rerun_of 'test-shards (2)' a1b2c3d4)" \
    "$(rerun_of 'smoke-shards (1)' a1b2c3d4)" "$(rerun_of 'test-shards (3)' ffff0000)")" \
    "$(waiting_on a1b2c3d4 5 waiting '["smoke-shards (1)","test-shards (2)"]')"
  assert_equal "$(waits_of "$pr" "$pass" "$(rerun_of 'smoke-shards (1)' a1b2c3d4)" "$up")" "$(waiting_on b2c3d4e5 4 waiting)"
  # A rerun after a wait's end dates the wait from the rerun, its state still that end's; a wait's
  # end after a rerun dates it from the end.
  assert_equal "$(waits_of "$pr" "$pass" "$(ci_of pending a1b2c3d4)" "$(rerun_of 'smoke-shards (1)' a1b2c3d4)")" \
    "$(waiting_on a1b2c3d4 4 pending '["smoke-shards (1)"]')"
  assert_equal "$(waits_of "$pr" "$pass" "$(rerun_of 'smoke-shards (1)' a1b2c3d4)" "$(ci_of pending a1b2c3d4)")" \
    "$(waiting_on a1b2c3d4 4 pending '["smoke-shards (1)"]')"
  # A rerun logged before the catch-up the wait is on does not date it.
  assert_equal "$(waits_of "$pr" "$pass" "$(rerun_of 'smoke-shards (1)' b2c3d4e5)" "$up")" "$(waiting_on b2c3d4e5 4 waiting '["smoke-shards (1)"]')"
}

@test "checks_wait follows a second catch-up made from the reviewed head, and a builder's done after a failed wait waits again" {
  local url=https://github.com/o/p/pull/5
  local pr='{"event": "pr", "url": "https://github.com/o/p/pull/5", "head": "a1b2c3d4"}'
  local pass='{"event": "review", "verdict": "pass", "head": "a1b2c3d4"}'
  local up='{"event": "caught-up", "url": "https://github.com/o/p/pull/5", "from": "a1b2c3d4", "head": "b2c3d4e5", "base": "0f0f0f0f"}'
  # team-catch-up logs from as the reviewed head, however many catch-ups came before it (T276's PR
  # 115).
  local again='{"event": "caught-up", "url": "https://github.com/o/p/pull/5", "from": "a1b2c3d4e5f6", "head": "d4e5f6a7", "base": "0d0d0d0d"}'
  local round='{"event": "done", "role": "builder", "session": "b0000001", "report": "ci passed: test-shards (2) was a flake, rerun green"}'
  waiting_on() {
    jq -cn --arg url "$url" --arg head "$1" --arg since "2026-11-01T00:0$2:00Z" --arg state "$3" \
      '{url: $url, reviewed: "a1b2c3d4", head: $head, since: $since, state: $state, reruns: []}'
  }
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$again")" "$(waiting_on d4e5f6a7 4 waiting)"
  # A failed wait on the first merge is an old one once the second is made.
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of failed b2c3d4e5)" "$again")" "$(waiting_on d4e5f6a7 5 waiting)"
  # A failed wait stands until the round's builder reports, on the same head, then waits again,
  # since its report; a later end of the wait counts as before.
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of failed b2c3d4e5)" "$round")" "$(waiting_on b2c3d4e5 5 waiting)"
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of failed b2c3d4e5)" "$round" "$(ci_of passed b2c3d4e5)")" \
    "$(waiting_on b2c3d4e5 6 passed)"
  # A reviewer's done, or a builder's before the failure, leaves it failed.
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of failed b2c3d4e5)" '{"event": "done", "role": "reviewer", "session": "r0000001"}')" \
    "$(waiting_on b2c3d4e5 4 failed)"
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$round" "$(ci_of failed b2c3d4e5)")" "$(waiting_on b2c3d4e5 5 failed)"
  # A round that pushed a new head answers with that head, not on the same one: a done after a pr
  # of the PR at another head leaves it failed, and one after a pr at the same head waits again.
  local moved='{"event": "pr", "url": "https://github.com/o/p/pull/5", "head": "e5f6a7b8"}'
  local same='{"event": "pr", "url": "https://github.com/o/p/pull/5", "head": "b2c3d4e5f6"}'
  local other='{"event": "pr", "url": "https://github.com/o/q/pull/5", "head": "e5f6a7b8"}'
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of failed b2c3d4e5)" "$moved" "$round" | jq -c '.state')" '"failed"'
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of failed b2c3d4e5)" "$same" "$round")" "$(waiting_on b2c3d4e5 6 waiting)"
  assert_equal "$(waits_of "$pr" "$pass" "$up" "$(ci_of failed b2c3d4e5)" "$other" "$round")" "$(waiting_on b2c3d4e5 6 waiting)"
}

@test "checks_wait counts a guard review's pass from the pass it stands beside, so a wait that ended is not opened again" {
  local pr='{"event": "pr", "url": "https://github.com/o/p/pull/5", "head": "a1b2c3d4"}'
  local first='{"event": "launch", "role": "reviewer", "session": "r0000001", "project": "proj", "brief": "brief-review"}'
  local first_done='{"event": "done", "role": "reviewer", "session": "r0000001"}'
  local guard='{"event": "launch", "role": "reviewer", "session": "r0000002", "project": "proj", "brief": "brief-guard-review-1"}'
  local guard_done='{"event": "done", "role": "reviewer", "session": "r0000002"}'
  local pass='{"event": "review", "verdict": "pass", "head": "a1b2c3d4"}'
  local up='{"event": "caught-up", "url": "https://github.com/o/p/pull/5", "from": "a1b2c3d4", "head": "b2c3d4e5", "base": "0f0f0f0f"}'
  # state_after <event>...: the wait's head and state after a guard review's pass that follows them.
  state_after() {
    waits_of "$pr" "$first" "$pass" "$first_done" "$guard" "$@" "$pass" "$guard_done" | jq -r '"\(.head) \(.state)"'
  }
  assert_equal "$(state_after)" "a1b2c3d4 waiting"
  assert_equal "$(state_after "$(ci_of failed a1b2c3d4)")" "a1b2c3d4 failed"
  assert_equal "$(state_after "$(ci_of passed a1b2c3d4)")" "a1b2c3d4 passed"
  assert_equal "$(state_after "$up")" "b2c3d4e5 waiting"
  assert_equal "$(state_after "$up" "$(ci_of failed b2c3d4e5)")" "b2c3d4e5 failed"
  # A guard review relaunched on a resume brief is one still.
  local again='{"event": "launch", "role": "reviewer", "session": "r0000002", "project": "proj", "brief": "brief-resume-reviewer"}'
  assert_equal "$(waits_of "$pr" "$first" "$pass" "$first_done" "${guard/r0000002/r0000009}" "$(ci_of failed a1b2c3d4)" "$again" "$pass" "$guard_done" |
    jq -r '"\(.head) \(.state)"')" "a1b2c3d4 failed"
  # Another pass that is no guard review is a new wait.
  assert_equal "$(waits_of "$pr" "$first" "$pass" "$first_done" "$(ci_of failed a1b2c3d4)" "$first" "$pass" "$first_done" | jq -r .state)" waiting
}

@test "checks_wait of a task with two PRs is on the PR the pass names by its head, else its latest PR delivered before the pass" {
  local p='{"event": "pr", "url": "https://github.com/o/p/pull/5", "head": "a1b2c3d4"}'
  local q='{"event": "pr", "url": "https://github.com/o/q/pull/7", "head": "d4e5f6a7"}'
  local later='{"event": "pr", "url": "https://github.com/o/r/pull/9", "head": "e5f6a7b8"}'
  local on='{url, reviewed, head}'
  assert_equal "$(waits_of "$p" "$q" '{"event": "review", "verdict": "pass", "head": "a1b2c3d4"}' | jq -c "$on")" \
    '{"url":"https://github.com/o/p/pull/5","reviewed":"a1b2c3d4","head":"a1b2c3d4"}'
  # A fix's head, which no pr event logs, is on the latest PR delivered before the pass.
  assert_equal "$(waits_of "$p" "$q" '{"event": "review", "verdict": "pass", "head": "9f9f9f9f"}' "$later" | jq -c "$on")" \
    '{"url":"https://github.com/o/q/pull/7","reviewed":"9f9f9f9f","head":"9f9f9f9f"}'
  # A pass on a PR that merged waits on nothing, though another PR is open.
  assert_equal "$(waits_of "$p" "$q" '{"event": "review", "verdict": "pass", "head": "d4e5f6a7"}' \
    '{"event": "merged", "pr": 7, "url": "https://github.com/o/q/pull/7", "merge": "m1", "head": "d4e5f6a7", "by": "Daniel"}')" "null"
}

@test "failed_ci_after and round_wait read a failed ci of the repo's PRs, or of any PR with no repo given, \"\" or null alike" {
  local review='{"event": "review", "verdict": "pass", "head": "a1b2c3d4", "sent_back": []}'
  local failed='{"event": "ci", "url": "https://github.com/o/p/pull/5", "head": "a1b2c3d4", "outcome": "failed"}'
  local call
  for call in 'failed_ci_after(0; "o/p")' 'failed_ci_after(0; "")' 'failed_ci_after(0; null)' \
    'round_wait(null; null) | .ci' 'round_wait(""; "") | .ci'; do
    assert_equal "$(printf '%s\n' "$review" "$failed" | jq -L "$REPO_ROOT/bin/lib" -sc "include \"ledger\"; include \"upcast\"; $call")" 1
  done
  # Another repo's PR is none of this one's.
  assert_equal "$(printf '%s\n' "$review" "$failed" | jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; failed_ci_after(0; "o/q")')" null
}

@test "merge_gates holds with each gate the ledger shows, gives a reason for each that does not, and the facts team-merge checks the rest with" {
  local pass='{"event": "review", "verdict": "pass", "head": "a1b2c3d4", "findings": {"blocking": 0, "correctness": 0, "security": 0, "real-data": 0}, "guarded": []}'
  local coordinator='{"event": "plan-approved", "by": "coordinator", "plan": {"tasks/T1/plan.md": "cd34"}, "scope": ["src/"]}'
  local asked='{"event": "asked", "id": "plan"}'
  local daniel='{"event": "plan-approved", "by": "Daniel", "ask": "plan", "message": "1563", "plan": {"tasks/T1/plan.md": "ab12"}}'
  local legacy='{"event": "plan-approved", "by": "Daniel"}'
  local approved='{"event": "merge-approved", "url": "https://github.com/o/p/pull/5/", "message": "1566", "head": "a1b2c3d4"}'
  local unapproved="T1 has no approved plan: no plan-approved is logged"
  local unreviewed="no review of the head a1b2c3d is logged, so no reviewer has passed it"
  # Nothing recorded, and an old ledger's merge-approved, which is no gate's.
  assert_equal "$(gates_of </dev/null)" "{\"holds\":false,\"reasons\":[\"$unapproved\",\"$unreviewed\"],\"stopped\":null,\"refused\":null,\"facts\":null}"
  assert_equal "$(echo "$approved" | gates_of false .reasons)" "[\"$unapproved\",\"$unreviewed\"]"
  # The coordinator's approval and a passing review hold.
  assert_equal "$(printf '%s\n' "$coordinator" "$pass" | gates_of)" \
    '{"holds":true,"reasons":[],"stopped":null,"refused":null,"facts":{"by":"coordinator","ts":"2026-11-01T00:02:00Z","legacy":false,"plan":{"tasks/T1/plan.md":"cd34"},"scope":["src/"],"branch":"feat/T1-x","restored":null,"withdrawn":null}}'
  # Daniel's approval names the ask it answers, as logged before it.
  assert_equal "$(printf '%s\n' "$asked" "$daniel" "$pass" | gates_of false '.holds, (.facts | [.by, .ask, .message, .asked.ts])')" \
    'true
["Daniel","plan",{"door":"discord","id":"1563"},"2026-11-01T00:02:00Z"]'
  # A withdrawn approval has no facts, and a head with no review its reason.
  assert_equal "$(printf '%s\n' "$coordinator" "$pass" '{"event": "plan-approval-withdrawn", "message": "1564"}' | gates_of false '[.holds, .reasons, .facts]')" \
    '[false,["T1'"'"'s plan approval was withdrawn at 2026-11-01T00:04:00Z in Discord message 1564: approve the plan again"],null]'
  assert_equal "$(echo "$coordinator" | gates_of false '.reasons[]')" "$unreviewed"
  # The team's own project needs the reviewer App, whoever approved the plan, and nothing else more
  # than another project does; one the App posts for beside it needs no more than that.
  local plan bar
  for plan in "$coordinator" "$daniel" "$legacy"; do
    assert_equal "$(printf '%s\n' "$plan" "$pass" | gates_of '{"own": true, "app": null}' .reasons)" \
      '["the team'"'"'s own project merges unattended only behind the reviewer App'"'"'s check, which is not set up"]'
    for bar in '{"own": true, "app": 123456}' '{"own": false, "app": 123456}'; do
      assert_equal "$(printf '%s\n' "$plan" "$pass" | gates_of "$bar" '[.holds, .reasons]')" '[true,[]]'
      assert_equal "$(echo "$plan" | gates_of "$bar" '.reasons[]')" "$unreviewed"
    done
  done
  # own_in gives that bar from own_projects' answer: listed while the App is on, and none while it
  # is off or the object has no listed.
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -nc 'include "ledger"; include "upcast";
      {projects: ["mine"], listed: ["proj"], app: 123456} as $on | ($on | .app = null) as $off
      | [own_in($on; "proj"), own_in($on; "mine"), own_in($on; "agent-team"), own_in($on; "other"),
         own_in($off; "proj"), own_in($off; "mine"), own_in({projects: [], app: 123456}; "proj")]')" \
    '[{"own":false,"app":123456},{"own":true,"app":123456},{"own":true,"app":123456},false,false,{"own":true,"app":null},false]'
}

@test "merge_gates counts only the reviews logged since the PR's first pr event, under a moved owner too" {
  local pass='{"event": "review", "verdict": "pass", "head": "a1b2c3d4", "findings": {"blocking": 0, "correctness": 0, "security": 0, "real-data": 0}, "guarded": []}'
  local coordinator='{"event": "plan-approved", "by": "coordinator", "plan": {"tasks/T1/plan.md": "cd34"}, "scope": ["src/"]}'
  local again='{"event": "pr", "url": "https://github.com/o/p/pull/5/", "head": "a1b2c3d4"}'
  # The gates of the PR, PR 5 when none is named, over the events read from stdin with no pr event
  # put before them: unopened [<url>]
  unopened() {
    jq -L "$REPO_ROOT/bin/lib" -src --arg url "${1:-https://github.com/o/p/pull/5}" 'include "ledger"; include "upcast";
      [{event: "opened", path: "feature", project: "proj", branch: "feat/T1-x", worktree: "/w/1"}] + . | to_entries
      | map(.key as $n | {ts: ("2026-11-01T00:00:00Z" | fromdate + $n * 60 | todate), task: "T1"} + .value | wire_upcast)
      | merge_gates($url; "a1b2c3d4e5"; "proj"; false; []) | [.holds, .reasons]'
  }
  # A gated project's order: the head passed before its gate opened the PR owes the PR's review.
  assert_equal "$(printf '%s\n' "$coordinator" "$pass" "$again" | unopened)" \
    '[false,["no review of the head a1b2c3d is logged since its PR opened, so no reviewer has passed it"]]'
  assert_equal "$(printf '%s\n' "$coordinator" "$pass" "$again" "$pass" | unopened)" '[true,[]]'
  # Another PR's pr event starts nothing for this one, and with none of its own every review counts.
  assert_equal "$(printf '%s\n' "$coordinator" "$pass" "${again/pull\/5/pull/6}" | unopened)" '[true,[]]'
  # A pr event logged under the owner the repo moved from opened the PR of the owner it moved to.
  assert_equal "$(printf '%s\n' "$coordinator" "$pass" '{"event": "pr", "url": "https://github.com/chanjdaniel/Conventioner/pull/7", "head": "a1b2c3d4"}' |
    unopened https://github.com/Chan-Software-Services/Conventioner/pull/7)" \
    '[false,["no review of the head a1b2c3d is logged since its PR opened, so no reviewer has passed it"]]'
  # The same PR logged again over a passed head, its url spelled with a slash, keeps the pass.
  assert_equal "$(printf '%s\n' "$coordinator" "$pass" "$again" | gates_of false '[.holds, .reasons]')" '[true,[]]'
}

# The three events of a review of <head> by a reviewer of proj launched on the brief <brief>: its
# launch, its done and its review, the last two naming the report <report>:
# reviewed_on <brief> <report> <head> <verdict> <guarded> [<blocking>] [<checks>]
reviewed_on() {
  jq -cn --arg brief "$1" --arg report "$2" --arg head "$3" --arg verdict "$4" --argjson guarded "$5" \
    --argjson blocking "${6:-0}" --argjson checks "${7:-[]}" '
    {event: "launch", role: "reviewer", project: "proj", session: "s-\($report)", brief: $brief},
    {event: "done", role: "reviewer", session: "s-\($report)", report_id: $report},
    {event: "review", verdict: $verdict, head: $head, report: $report, guarded: $guarded, checks: $checks,
     findings: {blocking: $blocking, correctness: 0, security: 0, "real-data": 0}}'
}

# T1093: the count the coordinator puts to Daniel after 30 guard reviews, by the SOP's own command.
@test "sops/merging.md's query counts the guard reviews and those that counted a serious finding" {
  local query
  query=$(awk '/^```bash$/ { on = 1; next } /^```$/ { on = 0 } on' \
    <(sed -n '/^After 30 guard reviews/,/^## /p' "$REPO_ROOT/sops/merging.md"))
  # shellcheck disable=SC2088 # ~ is part of the command as the SOP shows it
  assert_contains "$query" "~/agent-team/bin/lib/team.sh"
  {
    reviewed_on brief-review-1 rep1 a1b2c3d4 findings '["ci"]' 2
    reviewed_on brief-guard-review-1 rep2 a1b2c3d4 pass '[]'
    reviewed_on brief-guard-review-2 rep3 b1b2c3d4 findings '[]' 1 | jq -c 'select(.event == "launch") | .session = "s-gone"'
    reviewed_on brief-resume-reviewer rep3 b1b2c3d4 findings '[]' 1
  } | jq -c '. + {v: 2, ts: "2026-12-29T01:00:00Z", task: "T1"}' >"$TEAM_HOME/ledger.jsonl"
  reviewed_on brief-guard-review-1 rep4 c1b2c3d4 findings '[]' 3 |
    jq -c '. + {v: 2, ts: "2026-12-29T02:00:00Z", task: "T2"}' >>"$TEAM_HOME/ledger.jsonl"
  run -0 bash -c "${query//'~/agent-team'/$REPO_ROOT}"
  assert_equal "$output" "3 guard reviews, 2 with a serious finding"
}

@test "merge_gates holds a change its review calls guarded until a guard review has passed that head too" {
  local approved='{"event": "plan-approved", "by": "coordinator", "plan": {"tasks/T1/plan.md": "cd34"}, "scope": ["src/"]}'
  local first guard older owed
  first=$(reviewed_on brief-review-1 rep1 a1b2c3d4 pass '["ci", "deploy"]')
  guard=$(reviewed_on brief-guard-review-1 rep2 a1b2c3d4 pass '[]')
  older=$(reviewed_on brief-guard-review-1 rep0 0fedcba9 pass '[]')
  owed='the change is guarded (ci, deploy) and no guard review has passed a1b2c3d: run team-next T1 --report rep1'
  assert_equal "$(printf '%s\n' "$approved" "$first" | gates_of false '[.holds, .reasons]')" "[false,[\"$owed\"]]"
  assert_equal "$(printf '%s\n' "$approved" "$first" "$guard" | gates_of false '[.holds, .reasons]')" '[true,[]]'
  # A guard review's pass of an older head is none of this one's.
  assert_equal "$(printf '%s\n' "$approved" "$older" "$first" | gates_of false '[.holds, .reasons]')" "[false,[\"$owed\"]]"
  # A pass logged by hand, with no report, is none of the guard reviewer's launched after it.
  local by_hand
  by_hand='{"event": "review", "verdict": "pass", "head": "a1b2c3d4", "findings": {"blocking": 0, "correctness": 0, "security": 0, "real-data": 0}, "guarded": ["ci"]}'
  assert_equal "$(printf '%s\n' "$approved" "$by_hand" "$by_hand" "$older" | gates_of false '.reasons[]')" \
    "the change is guarded (ci) and no guard review has passed a1b2c3d: have the head reviewed again"
  # The guard review alone passes nothing: the review that stands for the head is no guard review.
  assert_equal "$(printf '%s\n' "$approved" "$guard" | gates_of false '.reasons[]')" \
    "no review of the head a1b2c3d is logged, so no reviewer has passed it"
}

@test "a guard review whose reviewer was relaunched on a resume brief is still a guard review, and the first review still stands" {
  local approved='{"event": "plan-approved", "by": "coordinator", "plan": {"tasks/T1/plan.md": "cd34"}, "scope": ["src/"]}'
  local guard='{"event": "launch", "role": "reviewer", "project": "proj", "session": "s-gone", "brief": "brief-guard-review-1"}'
  local stowed='{"event": "stowed", "worktrees": ["/w/1"]}' first resumed
  first=$(reviewed_on brief-review-1 rep1 a1b2c3d4 pass '["ci"]')
  resumed=$(reviewed_on brief-resume-reviewer rep2 a1b2c3d4 pass '["ci"]')
  assert_equal "$(printf '%s\n' "$approved" "$first" "$guard" "$stowed" "$resumed" | gates_of false '[.holds, .reasons]')" '[true,[]]'
  # Relaunched again, it is one still, as is one another project's review was launched beside.
  assert_equal "$(printf '%s\n' "$approved" "$first" "$guard" "$stowed" "$(head -n 1 <<<"$resumed")" "$stowed" \
    "$(reviewed_on brief-review-1 rep9 b1b2c3d4 pass '[]' | jq -c 'if .project then .project = "other" else . end')" \
    "$(reviewed_on brief-resume-reviewer rep3 a1b2c3d4 pass '["ci"]')" | gates_of false '[.holds, .reasons]')" '[true,[]]'
  # A first review relaunched the same way is no guard review.
  assert_equal "$(printf '%s\n' "$approved" "$(head -n 1 <<<"$first")" "$stowed" \
    "$(reviewed_on brief-resume-reviewer rep2 a1b2c3d4 pass '["ci"]')" | gates_of false '.reasons[]')" \
    "the change is guarded (ci) and no guard review has passed a1b2c3d: run team-next T1 --report rep2"

  # read_by <jq> <event>...: what the filter gives over the events.
  read_by() {
    printf '%s\n' "${@:2}" | jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast";
      to_entries | map(.key as $n | {ts: ("2026-11-01T00:00:00Z" | fromdate + $n * 60 | todate), task: "T1"} + .value | wire_upcast) | '"$1"
  }
  assert_equal "$(read_by 'unfinished_guard_reviews | map(.session)' "$first" "$guard" "$stowed" "$(head -n 1 <<<"$resumed")")" '["s-rep2"]'
  assert_equal "$(read_by 'unfinished_guard_reviews' "$first" "$guard" "$stowed" "$resumed")" '[]'
  assert_equal "$(read_by 'phase_guard_reviews("proj")' "$first" "$guard" "$stowed" "$resumed")" '[7]'
  assert_equal "$(read_by 'guard_findings_before("brief-guard-review-1"; "s-rep4")' "$first" "$guard" "$stowed" \
    "$(reviewed_on brief-resume-reviewer rep2 a1b2c3d4 findings '[]' 1)" "$(reviewed_on brief-review-2 rep4 a1b2c3d4 pass '["ci"]')")" true
}

@test "merge_gates lets the latest verdict of either review of a guarded head decide, and a clean catch-up keep both" {
  local approved='{"event": "plan-approved", "by": "coordinator", "plan": {"tasks/T1/plan.md": "cd34"}, "scope": ["src/"]}'
  local first guard found findings again latest='of the head a1b2c3d, at 2026-11-01T00:11:00Z,'
  first=$(reviewed_on brief-review-1 rep1 a1b2c3d4 pass '["ci"]')
  guard=$(reviewed_on brief-guard-review-1 rep2 a1b2c3d4 pass '[]')
  found=$(reviewed_on brief-guard-review-1 rep3 a1b2c3d4 findings '[]' 1)
  findings=$(reviewed_on brief-review-2 rep4 a1b2c3d4 findings '["ci"]' 1)
  again=$(reviewed_on brief-review-2 rep5 a1b2c3d4 pass '["ci"]')
  reasons() { printf '%s\n' "$approved" "$@" | gates_of false '.reasons[]'; }
  assert_equal "$(reasons "$first" "$guard" "$findings")" \
    "the latest review $latest is findings, not pass
the latest review $latest counted 1 blocking finding: fix each and have the head reviewed again"
  assert_equal "$(reasons "$first" "$guard" "$found")" \
    "the latest guard review $latest is findings, not pass
the latest guard review $latest counted 1 blocking finding: fix each and have the head reviewed again"
  # A pass by a reviewer launched after the guard review's findings is owed a guard review of its
  # own, which that pass's hand-off launches; that one's pass lets the head merge.
  assert_equal "$(reasons "$first" "$found" "$again")" \
    "the change is guarded (ci) and no guard review has passed a1b2c3d: run team-next T1 --report rep5"
  assert_equal "$(reasons "$first" "$found" "$again" "$guard")" ""
  # The guard review's own areas and checks are not the change's: the review that stands names them.
  assert_equal "$(reasons "$(reviewed_on brief-review-1 rep1 a1b2c3d4 pass '[]')" \
    "$(reviewed_on brief-guard-review-1 rep2 a1b2c3d4 pass '["ci"]')")" ""
  # The head a clean catch-up made stands on both passes of the one it was made from, and is owed
  # the guard review that one is.
  local up='{"event": "caught-up", "url": "https://github.com/o/p/pull/5", "from": "0fedcba987", "head": "a1b2c3d4e5"}'
  first=$(reviewed_on brief-review-1 rep1 0fedcba9 pass '["ci"]')
  guard=$(reviewed_on brief-guard-review-1 rep2 0fedcba9 pass '[]')
  assert_equal "$(reasons "$first" "$guard" "$up")" ""
  assert_equal "$(reasons "$first" "$up")" \
    "the change is guarded (ci) and no guard review has passed 0fedcba (caught up to a1b2c3d): run team-next T1 --report rep1"
  # A refusal of the caught-up head ends when a guard review passes the head it was made from.
  local refusal='{"event": "merge-word-refused", "word": "default", "url": "https://github.com/o/p/pull/5", "head": "a1b2c3d4e5", "reason": "x"}'
  assert_equal "$(printf '%s\n' "$approved" "$first" "$up" "$refusal" | gates_of false .refused.reason)" x
  assert_equal "$(printf '%s\n' "$approved" "$first" "$up" "$refusal" "$guard" | gates_of false '[.holds, .refused]')" '[true,null]'
}

@test "merge_gates holds no PR whose latest stop or giving back covering it is a stop" {
  local pass='{"event": "review", "verdict": "pass", "head": "a1b2c3d4", "findings": {"blocking": 0, "correctness": 0, "security": 0, "real-data": 0}, "guarded": []}'
  local coordinator='{"event": "plan-approved", "by": "coordinator", "plan": {"tasks/T1/plan.md": "cd34"}, "scope": ["src/"]}'
  # <kind> <task> <scope> <minute>: one of the ledger's merge-default events, logged at that minute.
  said() {
    jq -cn --arg e "merge-default-$1" --arg t "$2" --arg s "$3" --argjson n "$4" \
      '{ts: ("2026-11-01T00:00:00Z" | fromdate + $n * 60 | todate), task: $t, event: $e, scope: $s,
        message: "15\($n)", channel: "1562"}'
  }
  local filter='.holds, .reasons, .facts.restored'
  covered() {
    local withdrawals
    withdrawals=$(jq -sc .)
    printf '%s\n' "$coordinator" "$pass" | gates_of false "$filter" "$withdrawals"
  }
  # Each scope that covers T1's PR of proj stops it, naming the scope, the time and the message.
  assert_equal "$(said withdrawn T1 task 9 | covered)" 'false
["merges were stopped for T1 at 2026-11-01T00:09:00Z in Discord message 159, and not given back since"]
null'
  assert_equal "$(said withdrawn T5 proj 9 | covered | sed -n 2p)" \
    '["merges were stopped for project proj at 2026-11-01T00:09:00Z in Discord message 159, and not given back since"]'
  assert_equal "$(said withdrawn T5 all 9 | covered | sed -n 2p)" \
    '["merges were stopped for every project at 2026-11-01T00:09:00Z in Discord message 159, and not given back since"]'
  # Another task's or another project's stop does not touch it.
  assert_equal "$({ said withdrawn T5 task 9; said withdrawn T1 conv 10; } | covered)" 'true
[]
null'
  # A giving back of all after the project's stop ends it (T278 C3), its event in the facts for
  # team-merge to read back; a later stop stops it again.
  assert_equal "$({ said withdrawn T5 proj 9; said restored T6 all 10; } | covered)" 'true
[]
{"ts":"2026-11-01T00:10:00Z","task":"T6","event":"merge-default-restored","scope":"all","message":{"door":"discord","id":"1510"},"channel":{"door":"discord","id":"1562"}}'
  assert_equal "$({ said withdrawn T5 all 9; said restored T1 task 10; said withdrawn T5 proj 11; } | covered | sed -n 1p)" false
  # A giving back of another project after a stop of all leaves the PR stopped.
  assert_equal "$({ said withdrawn T5 all 9; said restored T5 conv 10; } | covered | sed -n 2p)" \
    '["merges were stopped for every project at 2026-11-01T00:09:00Z in Discord message 159, and not given back since"]'
}

@test "default_restore_withdrawn says whether a giving back covers a PR whose latest covering event is a withdrawal" {
  # <events as JSON lines> | gives <task> <scope> [<projects of each task, a JSON object>]
  gives() {
    jq -L "$REPO_ROOT/bin/lib" -sc --arg t "$1" --arg s "$2" --argjson p "${3:-{\}}" 'include "ledger"; include "upcast";
      default_restore_withdrawn({task: $t, scope: $s}; $p)'
  }
  local w='{"event": "merge-default-withdrawn"' r='{"event": "merge-default-restored"'
  assert_equal "$(gives T1 all </dev/null)" false
  assert_equal "$(echo "$w, \"task\": \"T1\", \"scope\": \"task\"}" | gives T1 task)" true
  assert_equal "$(echo "$w, \"task\": \"T1\", \"scope\": \"task\"}" | gives T2 task)" false
  # A task's withdrawal is given back by its project's, known from its opened events, or all.
  assert_equal "$(echo "$w, \"task\": \"T1\", \"scope\": \"task\"}" | gives T2 p '{"T1": ["p"]}')" true
  assert_equal "$(echo "$w, \"task\": \"T1\", \"scope\": \"task\"}" | gives T2 q '{"T1": ["p"]}')" false
  assert_equal "$(printf '%s\n' "$w, \"task\": \"T1\", \"scope\": \"task\"}" "$r, \"task\": \"T2\", \"scope\": \"p\"}" | gives T9 all '{"T1": ["p"]}')" false
  # A withdrawal of all is given back by any one project's or task's, and ended by all's.
  assert_equal "$(echo "$w, \"task\": \"T1\", \"scope\": \"all\"}" | gives T2 q)" true
  assert_equal "$(echo "$w, \"task\": \"T1\", \"scope\": \"all\"}" | gives T2 task)" true
  assert_equal "$(printf '%s\n' "$w, \"task\": \"T1\", \"scope\": \"all\"}" "$r, \"task\": \"T1\", \"scope\": \"all\"}" | gives T2 q)" false
}

@test "default_withdrawals gives each withdrawal still the latest covering some PR, in ledger order" {
  # <events as JSON lines> | standing [<projects of each task, a JSON object>]: the messages of the
  # withdrawals that stand.
  standing() {
    jq -L "$REPO_ROOT/bin/lib" -sc --argjson p "${1:-{\}}" 'include "ledger"; include "upcast"; default_withdrawals($p) | map(.message)'
  }
  # <kind> <task> <scope> <message>: a merge-default event.
  said() {
    jq -cn --arg e "merge-default-$1" --arg t "$2" --arg s "$3" --arg m "$4" '{task: $t, event: $e, scope: $s, message: $m}'
  }
  assert_equal "$(standing </dev/null)" '[]'
  assert_equal "$({ said withdrawn T1 task 1; said withdrawn T2 proj 2; } | standing)" '["1","2"]'
  # A later withdrawal of all decides for every PR, so it stands alone.
  assert_equal "$({ said withdrawn T1 task 1; said withdrawn T2 proj 2; said withdrawn T3 all 3; } | standing)" '["3"]'
  # A giving back of all ends every withdrawal before it, and a later one stands again.
  assert_equal "$({ said withdrawn T1 task 1; said withdrawn T2 proj 2; said restored T3 all 3; said withdrawn T4 conv 4; } | standing)" '["4"]'
  # A project's giving back ends that project's withdrawal and its tasks', known from their opened
  # events, and leaves a withdrawal of all standing for the other projects.
  assert_equal "$({ said withdrawn T1 task 1; said withdrawn T2 all 2; said restored T3 proj 3; } | standing '{"T1": ["proj"]}')" '["2"]'
  assert_equal "$({ said withdrawn T1 task 1; said restored T3 proj 3; } | standing '{"T1": ["conv"]}')" '["1"]'
  # A task's giving back ends its own withdrawal only.
  assert_equal "$({ said withdrawn T1 task 1; said withdrawn T2 task 2; said restored T1 task 3; } | standing)" '["2"]'
}

@test "scope_reasons names the unconfirmed paths outside the approved scope, a rename by both names, and none with no scope" {
  outside() {
    jq -L "$REPO_ROOT/bin/lib" -r --argjson scope "$1" --argjson confirmed "${2:-[]}" \
      'include "ledger"; include "upcast"; scope_reasons($scope; $confirmed)'
  }
  local why="and the review that stands for the head does not confirm that the change needs"
  local ways="Have the builder take the change out, or put it to Daniel as a plan ask"
  local changed='[{"path": "src/a.py"}, {"path": "README.md"}, {"path": "docs/x.md"}, {"path": "old.md", "renamed": "src/new.md"}]'
  assert_equal "$(outside '["src/", "README.md"]' <<<"$changed")" \
    "2 changed paths are outside the approved plan's scope (src/, README.md), $why them: docs/x.md, old.md (renamed to src/new.md). $ways"
  assert_equal "$(outside '["src/", "README.md"]' '[{"path": "docs/x.md", "reason": "r"}]' <<<"$changed")" \
    "old.md, renamed to src/new.md, is outside the approved plan's scope (src/, README.md), $why it. $ways"
  assert_equal "$(outside '["src/", "README.md"]' '[{"path": "docs/x.md", "reason": "r"}, {"path": "old.md", "reason": "r"}]' \
    <<<"$changed")" ""
  assert_equal "$(outside null <<<"$changed")" ""
  assert_equal "$(outside '["src/"]' <<<'[{"path": "a\nb"}]')" \
    "\"a\\nb\" is outside the approved plan's scope (src/), $why it. $ways"
  jq -cn '[range(33) | {path: "d/\(.)"}]' | outside '["src/"]' >"$BATS_TEST_TMPDIR/many"
  assert_equal "$(<"$BATS_TEST_TMPDIR/many")" \
    "33 changed paths are outside the approved plan's scope (src/), $why them: $(seq -s ', ' -f 'd/%g' 0 29) and 3 more. $ways"
}

@test "confirmed_paths passes over a guard review, one resumed on a brief that still ends in guard-review-<k> too" {
  # What a reviewer's confirming pass gives after a later pass with no confirmed by one on <brief>.
  confirmed_after() {
    jq -cn --arg brief "$1" '
      def review($session; $brief; $more):
        {event: "launch", role: "reviewer", $session, $brief},
        ({event: "review", verdict: "pass", head: "c1d2e3f4", report: "report-\($session)"} + $more),
        {event: "done", role: "reviewer", $session, report_id: "report-\($session)"};
      review("r0000001"; "brief-review"; {confirmed: [{path: "docs/x.md", reason: "r"}]}),
      review("r0000002"; $brief; {})' |
      jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; confirmed_paths("c1d2e3f4")'
  }
  local first='[{"path":"docs/x.md","reason":"r"}]'
  assert_equal "$(confirmed_after brief-guard-review-1)" "$first"
  assert_equal "$(confirmed_after brief-resume-guard-review-1)" "$first"
  assert_equal "$(confirmed_after brief-rereview-2)" "[]"
}

@test "a standing merge word and its withdrawal meet the contract, each naming a project, a message and its channel" {
  opened_task T7
  local at='"ts":"2026-11-01T02:00:00Z","task":"T7"' said='"message":"1566","channel":"1562"'
  append_as team-log "{$at,\"event\":\"merge-standing\",\"project\":\"all\",$said}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"merge-standing-withdrawn\",\"project\":\"proj\",$said}"
  assert_equal "$status" "0"
  assert_equal "$(after_opened | jq -r .event)" "merge-standing
merge-standing-withdrawn"

  local kind
  for kind in merge-standing merge-standing-withdrawn; do
    append_as team-log "{$at,\"event\":\"$kind\",$said}"
    assert_contains "$output" "$kind needs project"
    append_as team-log "{$at,\"event\":\"$kind\",\"project\":\"proj\",\"message\":\"1566\"}"
    assert_contains "$output" "$kind needs channel"
    append_as team-log "{$at,\"event\":\"$kind\",\"project\":\"proj\",\"channel\":\"1562\"}"
    assert_contains "$output" "$kind needs message"
    append_as team-log "{$at,\"event\":\"$kind\",\"project\":[\"proj\"],$said}"
    assert_contains "$output" "project must be a string, got a list"
    append_as team-log "{$at,\"event\":\"$kind\",\"project\":\"proj\",\"message\":\"1566\",\"channel\":\"#coordinator\"}"
    assert_contains "$output" "channel must be a door's reference"
    append_as team-merge "{$at,\"event\":\"$kind\",\"project\":\"proj\",$said}"
    assert_contains "$output" "$kind events are written by team-log, not team-merge"
  done
  assert_equal "$(after_opened | wc -l)" "2"
}

@test "no caller appends under teamd's own name, even a line the contract takes from teamd" {
  opened_task T7
  local word='{"ts":"2026-11-11T02:00:00Z","task":"T7","event":"plan-approved","by":"Daniel","ask":"plan","message":"1563","plan":{"tasks/T7/plan.md":"ab12"},"scope":["src/"]}'
  check_as_teamd "$word"
  assert_equal "$status" "0"
  append_as teamd "$word"
  assert_equal "$status" "1"
  assert_equal "$output" "teamd: teamd writes its own lines: no caller appends as teamd"
  assert_equal "$(after_opened)" ""
}

@test "a kind with several writers is taken from each of them, and refused from any other" {
  opened_task T7
  append_as team-log '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"asked","id":"q1","text":"Which?"}'
  assert_equal "$status" "0"
  check_as_teamd '{"ts":"2026-10-22T02:00:01Z","task":"T7","event":"answered","id":"q1","answer":"That one"}'
  assert_equal "$status" "0"
  append_as team-log '{"ts":"2026-10-22T02:00:01Z","task":"T7","event":"answered","id":"q1","answer":"That one"}'
  assert_equal "$status" "0"
  append_as team-thread '{"ts":"2026-10-22T02:00:02Z","task":"T7","event":"answered","id":"q1","answer":"That one"}'
  assert_equal "$status" "1"
  assert_contains "$output" "answered events are written by team-log or teamd, not team-thread"
  assert_equal "$(after_opened | jq -r .event)" "asked
answered"
}

@test "team-thread's event passes the strict check" {
  scan_registry
  discord_stub
  run_bin -0 team-thread T7 conventioner "Sign-in limits"
  run_bin -0 team-log --check
}

# The library's unfinished_roles over a task's events, given one JSON event per line.
unfinished_roles() {
  jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; map({ts: "2026-10-24T12:00:00Z", task: "T1"} + .) | unfinished_roles'
}

@test "a builder that delivered a PR is finished: pr ends a builder, as done, review and ticket-done end theirs" {
  assert_equal "$(unfinished_roles <<'EVENTS'
{"event": "launch", "role": "builder"}
{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}
EVENTS
)" '[]'
  # A pr ends no other role.
  assert_equal "$(unfinished_roles <<'EVENTS'
{"event": "launch", "role": "reviewer"}
{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}
EVENTS
)" '["reviewer"]'
  # A builder launched again after its pr, to fix review findings, is unfinished.
  assert_equal "$(unfinished_roles <<'EVENTS'
{"event": "launch", "role": "builder"}
{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}
{"event": "launch", "role": "reviewer"}
{"event": "review", "verdict": "findings", "head": "abc1234"}
{"event": "launch", "role": "builder"}
EVENTS
)" '["builder"]'
}

@test "the unfinished roles are those launched since the latest stowed that no later event ended, never ops" {
  assert_equal "$(unfinished_roles <<'EVENTS'
{"event": "launch", "role": "planner"}
{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": ["planner"], "sessions": ["planner"]}
{"event": "launch", "role": "builder"}
{"event": "launch", "role": "reviewer"}
{"event": "review", "verdict": "pass", "head": "abc1234"}
{"event": "done", "role": "reviewer", "session": "6493aef7"}
{"event": "launch", "role": "ops", "toolkits": ["prod-read"], "request": "https://discord.com/channels/1/2/3"}
EVENTS
)" '["builder"]'
  # A stow leaves nothing unfinished until a launch after it, which brings back only its own role.
  local stowed='{"event": "launch", "role": "builder"}
{"event": "launch", "role": "reviewer"}
{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": ["builder", "reviewer"], "sessions": ["builder", "reviewer"]}'
  assert_equal "$(unfinished_roles <<<"$stowed")" '[]'
  assert_equal "$(unfinished_roles <<EVENTS
$stowed
{"event": "launch", "role": "reviewer"}
EVENTS
)" '["reviewer"]'
}

@test "a builder whose launch ended is unfinished again once a round is handed to it, until its next report" {
  local delivered='{"event": "launch", "role": "builder", "session": "b1"}
{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}'
  local sent='{"event": "review", "verdict": "findings", "head": "abc1234", "sent_back": [1, 2]}'
  local merge='{"event": "resumed", "brief": "brief-merge-base-1"}'
  local merged='{"event": "done", "role": "builder", "session": "b1", "report": "merged dev abc1235"}'
  local pr='{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1236"}'
  assert_equal "$(unfinished_roles <<<"$delivered"$'\n'"$sent")" '["builder"]'
  assert_equal "$(unfinished_roles <<<"$delivered"$'\n'"$sent"$'\n'"$pr")" '[]'
  # A pr that team-next logs after a review's pass is no report of the builder's.
  local marked=${pr/\}/, \"on_pass\": true\}}
  assert_equal "$(unfinished_roles <<<"$delivered"$'\n'"$sent"$'\n'"$marked")" '["builder"]'
  assert_equal "$(unfinished_roles <<<"$delivered"$'\n'"$merge"$'\n'"$marked")" '["builder"]'
  # A merge of the base is a round too, and the done that ends it leaves the builder to the next.
  assert_equal "$(unfinished_roles <<<"$delivered"$'\n'"$merge")" '["builder"]'
  assert_equal "$(unfinished_roles <<<"$delivered"$'\n'"$merge"$'\n'"$merged")" '[]'
  assert_equal "$(unfinished_roles <<<"$delivered"$'\n'"$merge"$'\n'"$merged"$'\n'"$sent")" '["builder"]'
  # A builder whose ticket-done ended its launch before its pr holds the round as well.
  assert_equal "$(unfinished_roles <<<"${delivered/$'\n'/$'\n{"event": "ticket-done", "ticket": "01", "commits": []}\n'}"$'\n'"$sent")" '["builder"]'
  # Nothing sent back, a pass and a park's end hand nobody a round.
  local none
  for none in '{"event": "review", "verdict": "findings", "head": "abc1234"}' \
    '{"event": "review", "verdict": "pass", "head": "abc1234", "sent_back": []}' \
    '{"event": "resumed", "all": true}'; do
    assert_equal "$none $(unfinished_roles <<<"$delivered"$'\n'"$none")" "$none []"
  done
  # A fresh builder launched for the round replaces the one the round brought back, so the role
  # counts once.
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast";
    map({ts: "2026-10-24T12:00:00Z", task: "T1"} + .) | lifecycle.running | map([.role, .session])' \
    <<<"$delivered"$'\n'"$sent"$'\n''{"event": "launch", "role": "builder", "session": "b2"}'$'\n'"$sent")" '[["builder","b2"]]'
}

# The unfinished roles of a task whose events are the arguments.
roles_after() { printf '%s\n' "$@" | unfinished_roles; }

@test "a round is over, its builder no longer unfinished, once a merge leaves no open PR or a planner is launched to redesign" {
  local launch='{"event": "launch", "role": "builder", "session": "b1"}'
  local pr='{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}'
  local other='{"event": "pr", "url": "https://github.com/o/s/pull/4", "head": "def1234"}'
  local sent='{"event": "review", "verdict": "findings", "head": "abc1234", "sent_back": [1]}'
  local merged='{"event": "merged", "url": "https://github.com/o/r/pull/3"}'
  local merged_other='{"event": "merged", "url": "https://github.com/o/s/pull/4"}'
  local planner='{"event": "launch", "role": "planner", "session": "p1"}'
  assert_equal "$(roles_after "$launch" "$pr" "$sent" "$merged")" '[]'
  assert_equal "$(roles_after "$launch" "$pr" "$sent" "${merged%\}}, \"phases_left\": [2]}")" '[]'
  # Another repository's PR still open keeps the round, until it merges too.
  assert_equal "$(roles_after "$launch" "$other" "$pr" "$sent" "$merged")" '["builder"]'
  assert_equal "$(roles_after "$launch" "$other" "$pr" "$sent" "$merged" "$merged_other")" '[]'
  # A merge ends no launch of its own: a builder launched and still at work stays.
  assert_equal "$(roles_after "$launch" "$pr" "$sent" "${launch/b1/b2}" "$merged")" '["builder"]'
  # A redesign's planner takes the round's builder out, whether its plan was approved or not, and
  # leaves a launched builder; a later round finds the builder again.
  assert_equal "$(roles_after "$launch" "$pr" "$sent" "$planner")" '["planner"]'
  assert_equal "$(roles_after "$launch" "$pr" "$sent" '{"event": "plan-approval-withdrawn"}' "$planner")" '["planner"]'
  assert_equal "$(roles_after "$launch" "$planner")" '["builder","planner"]'
  assert_equal "$(roles_after "$launch" "$pr" "$sent" "$planner" "$sent")" '["planner","builder"]'
}

@test "a worker whose launch ended is unfinished again once it answers its STOW, once, until an event ends it" {
  local builder='{"event": "launch", "role": "builder", "session": "b1"}'
  local pr='{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}'
  local answer='{"event": "paused", "cause": "stow", "role": "builder", "session": "b1", "reason": "stow: half done"}'
  local role
  for role in planner reviewer; do
    local launch="{\"event\": \"launch\", \"role\": \"$role\", \"session\": \"w1\"}"
    local done="{\"event\": \"done\", \"role\": \"$role\", \"session\": \"w1\"}"
    local answered="{\"event\": \"paused\", \"cause\": \"stow\", \"role\": \"$role\", \"session\": \"w1\"}"
    assert_equal "$(roles_after "$launch" "$done" "$answered" "$answered")" "[\"$role\"]"
    assert_equal "$(roles_after "$launch" "$done" "$answered" "$done")" '[]'
  done
  assert_equal "$(roles_after "$builder" "$pr" "$answer" "$answer")" '["builder"]'
  # The answer of a launch still running changes nothing.
  assert_equal "$(roles_after "$builder" "$answer")" '["builder"]'
  # Nor does a pr that team-next logs after a review's pass.
  assert_equal "$(roles_after "$builder" "$pr" "$answer" "${pr/\}/, \"on_pass\": true\}}")" '["builder"]'
  # What ends a round ends it: the builder's next report, the last open PR's merge, a redesign.
  local end
  for end in "$pr" '{"event": "done", "role": "builder", "session": "b1"}' \
    '{"event": "ticket-done", "ticket": "01", "commits": []}' \
    '{"event": "merged", "url": "https://github.com/o/r/pull/3"}'; do
    assert_equal "$end $(roles_after "$builder" "$pr" "$answer" "$end")" "$end []"
  done
  assert_equal "$(roles_after "$builder" "$pr" "$answer" '{"event": "launch", "role": "planner", "session": "p1"}')" '["planner"]'
  # An ops session's answer, one with no role and a builder's where none was launched add nobody.
  assert_equal "$(roles_after "$builder" "$pr" "${answer/builder/ops}")" '[]'
  assert_equal "$(roles_after "$builder" "$pr" "${answer/\"role\": \"builder\", /}")" '[]'
  assert_equal "$(roles_after "$answer")" '[]'
  # An answer whose session is no name has no ticket, and fails nothing.
  assert_equal "$(roles_after "$builder" "$pr" "${answer/\"b1\"/7}")" '["builder"]'
}

@test "of two ticket builders whose tickets are done, only the one that answers its STOW is unfinished, until its own ticket-done" {
  local both='{"event": "launch", "role": "builder", "session": "b3", "worktree": "/w/1--03", "ticket": "03"}
{"event": "launch", "role": "builder", "session": "b4", "worktree": "/w/1--04", "ticket": "04"}
{"event": "ticket-done", "ticket": "03", "commits": ["abc1234"]}
{"event": "ticket-done", "ticket": "04", "commits": ["abc1235"]}
{"event": "paused", "cause": "stow", "role": "builder", "session": "b3", "reason": "stow: half done"}'
  assert_equal "$(unfinished_roles <<<"$both")" '["builder"]'
  assert_equal "$(unfinished_roles <<<"$both"$'\n''{"event": "ticket-done", "ticket": "04", "commits": ["abc1236"]}')" '["builder"]'
  assert_equal "$(unfinished_roles <<<"$both"$'\n''{"event": "ticket-done", "ticket": "03", "commits": ["abc1236"]}')" '[]'
}

@test "an answer to a STOW whose work_left is false ends its worker's launch or earlier answer, until findings or work left" {
  local launch='{"event": "launch", "role": "builder", "session": "b1"}'
  local pr='{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}'
  local sent='{"event": "review", "verdict": "findings", "head": "abc1234", "sent_back": [1]}'
  local answer='{"event": "paused", "cause": "stow", "role": "builder", "session": "b1", "reason": "stow: half done"}'
  local nothing=${answer/\}/, \"work_left\": false\}}
  local role
  for role in builder planner reviewer; do
    # A launch put it there, then an answer with work left.
    assert_equal "$role $(roles_after "${launch/builder/$role}" "${nothing/builder/$role}")" "$role []"
    assert_equal "$role $(roles_after "${launch/builder/$role}" "${nothing/builder/$role}" "${answer/builder/$role}")" "$role [\"$role\"]"
    assert_equal "$role $(roles_after "${launch/builder/$role}" "${answer/builder/$role}" "${nothing/builder/$role}")" "$role []"
  done
  # Findings sent back after the answer bring the builder back.
  assert_equal "$(roles_after "$launch" "$pr" "$answer" "$nothing" "$sent")" '["builder"]'
  assert_equal "$(roles_after "$launch" "$nothing" "$sent")" '["builder"]'
  # An answer whose work_left is true reads as one without it, and another cause's says nothing.
  assert_equal "$(roles_after "$launch" "$pr" "${nothing/false/true}")" '["builder"]'
  assert_equal "$(roles_after "$launch" "${nothing/stow/limit}")" '["builder"]'
}

@test "a round handed to the builder stays its unfinished work when its answer to a STOW says nothing is left, until the round is over" {
  local launch='{"event": "launch", "role": "builder", "session": "b1"}'
  local pr='{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}'
  local sent='{"event": "review", "verdict": "findings", "head": "abc1234", "sent_back": [1]}'
  local base='{"event": "resumed", "brief": "brief-merge"}'
  local answer='{"event": "paused", "cause": "stow", "role": "builder", "session": "b1", "reason": "stow: half done"}'
  local nothing=${answer/\}/, \"work_left\": false\}}
  local round end
  for round in "$sent" "$base"; do
    # The round finds its builder ended, still in its launch, or answered with work left.
    assert_equal "$round $(roles_after "$launch" "$pr" "$round" "$nothing" "$nothing")" "$round [\"builder\"]"
    assert_equal "$round $(roles_after "$launch" "$round" "$nothing")" "$round [\"builder\"]"
    assert_equal "$round $(roles_after "$launch" "$pr" "$answer" "$round" "$nothing")" "$round [\"builder\"]"
    assert_equal "$round $(roles_after "$launch" "$pr" "$round" "$answer" "$nothing")" "$round [\"builder\"]"
    # A pr that team-next logs after a review's pass leaves the round handed to the builder.
    assert_equal "$round $(roles_after "$launch" "$pr" "$round" "${pr/\}/, \"on_pass\": true\}}" "$nothing")" "$round [\"builder\"]"
    # Once a report, a launch, a merge or a redesign ended the round, the answer ends what is left.
    for end in "$pr" "$launch" '{"event": "merged", "url": "https://github.com/o/r/pull/3"}' \
      '{"event": "launch", "role": "planner", "session": "p1"}'; do
      assert_equal "$round $end $(roles_after "$launch" "$pr" "$round" "$end" "$answer" "$nothing" | jq -c '. - ["planner"]')" "$round $end []"
      assert_equal "$round $end $(roles_after "$pr" "$launch" "$round" "$end" "$nothing" | jq -c '. - ["planner"]')" "$round $end []"
    done
  done
}

# The roles of a task's stow after its events, one JSON object each, and whether it waits to
# resume: stow_after <event>...
stow_after() {
  printf '%s\n' "$@" | jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast";
    map({ts: "2026-10-24T12:00:00Z", task: "T1"} + .) | lifecycle_fold | [.stow.roles, lifecycle_stowed_awaiting_resume]'
}

@test "an answer to a STOW whose work_left is false ends no launch of another session" {
  local launch='{"event": "launch", "role": "builder", "session": "b1"}'
  local pr='{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}'
  local stowing='{"event": "stowing", "machine": "m", "cause": "handoff", "roles": ["builder"]}'
  local nothing='{"event": "paused", "cause": "stow", "role": "builder", "session": "b1", "reason": "stowed", "work_left": false}'
  local -a pair=("$launch" "$pr" "${launch/b1/b2}" "$stowing" "$nothing")
  assert_equal "$(roles_after "${pair[@]}")" '["builder"]'
  assert_equal "$(stow_after "${pair[@]}")" '[["builder"],false]'
  assert_equal "$(roles_after "${pair[@]}" "${nothing/b1/b2}")" '[]'
  assert_equal "$(stow_after "${pair[@]}" "${nothing/b1/b2}")" '[[],false]'
}

@test "an answer with work left after a stowed that named nobody has the task wait to resume its role, until a launch" {
  local launch='{"event": "launch", "role": "builder", "session": "b1"}'
  local pr='{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}'
  local stowed='{"event": "stowed", "machine": "m", "worktrees": [], "roles": []}'
  local named='{"event": "stowed", "machine": "m", "worktrees": [], "roles": ["builder"]}'
  local answer='{"event": "paused", "cause": "stow", "role": "builder", "session": "b1", "reason": "stowed"}'
  local nothing=${answer/\}/, \"work_left\": false\}}
  assert_equal "$(stow_after "$launch" "$pr" "$stowed")" '[[],false]'
  assert_equal "$(stow_after "$launch" "$pr" "$stowed" "$answer" "$answer")" '[["builder"],true]'
  assert_equal "$(stow_after "$launch" "$pr" "$stowed" "$answer" "$launch")" '[null,false]'
  # One that says nothing is left changes nothing in a stowed.
  assert_equal "$(stow_after "$launch" "$pr" "$stowed" "$nothing")" '[[],false]'
  assert_equal "$(stow_after "$launch" "$named" "$nothing")" '[["builder"],true]'
}

@test "of two ticket builders, one that answers its STOW with nothing left leaves the role to the other" {
  local both='{"event": "launch", "role": "builder", "session": "b3", "worktree": "/w/1--03", "ticket": "03"}
{"event": "launch", "role": "builder", "session": "b4", "worktree": "/w/1--04", "ticket": "04"}
{"event": "paused", "cause": "stow", "role": "builder", "session": "b3", "reason": "stow: nothing left", "work_left": false}'
  assert_equal "$(unfinished_roles <<<"$both")" '["builder"]'
  assert_equal "$(unfinished_roles <<<"$both"$'\n''{"event": "ticket-done", "ticket": "04", "commits": ["abc1236"]}')" '[]'
  assert_equal "$(unfinished_roles <<<"$both"$'\n''{"event": "paused", "cause": "stow", "role": "builder", "session": "b4", "work_left": false}')" '[]'
}

# The library's handed_on_launches over a task's events, given one JSON event per line, each as
# [session, handed_on]: handed_on <role of the new launch, or "" for none>
handed_on() {
  jq -L "$REPO_ROOT/bin/lib" -sc --arg role "$1" \
    'include "ledger"; include "upcast"; map({ts: "2026-10-24T12:00:00Z", task: "T1"} + .) | handed_on_launches($role; "/home/x") | map([.session, .handed_on])'
}

# The launch refusals of a launch of <role> for <ticket> ("" for none), after an approved feature
# task's events given, one JSON object each: refusals_for <role> <ticket> <event>...
refusals_for() {
  local role=$1 ticket=$2
  shift 2
  printf '%s\n' "$@" | jq -L "$REPO_ROOT/bin/lib" -sc --arg role "$role" --arg ticket "$ticket" 'include "ledger"; include "upcast";
    [{event: "opened", path: "feature", project: "proj", branch: "feat/T1-x", worktree: "/w/1"},
     {event: "plan-approved", by: "coordinator"}] + . | map({ts: "2026-11-01T00:00:00Z", task: "T1"} + .)
    | [launch_refusal("T1"; $role; []; false; if $ticket == "" then null else $ticket end)]'
}

@test "an ask that names its tickets refuses only the launches of those tickets' builders, by ticket or brief" {
  local scoped='{"event": "asked", "id": "prune", "text": "Prune phase 2?", "tickets": ["03", "04"]}'
  local whole='{"event": "asked", "id": "store", "text": "Which store?"}'
  local held='["T1 has an unanswered ask, prune, since 2026-11-01T00:00:00Z"]'
  assert_equal "$(refusals_for builder 03 "$scoped")" "$held"
  assert_equal "$(refusals_for builder 04 "$scoped")" "$held"
  # Another ticket, another role and a message that launches nothing go on.
  assert_equal "$(refusals_for builder 02 "$scoped")" "[]"
  assert_equal "$(refusals_for reviewer '' "$scoped")" "[]"
  assert_equal "$(refusals_for '' '' "$scoped")" "[]"
  # An ask that names no tickets holds every launch, as before.
  assert_equal "$(refusals_for builder 02 "$whole")" '["T1 has an unanswered ask, store, since 2026-11-01T00:00:00Z"]'
  # Answered, it holds nothing.
  assert_equal "$(refusals_for builder 03 "$scoped" '{"event": "answered", "id": "prune", "answer": "yes"}')" "[]"
  # A launch's ticket is its ticket, else its build brief's number, a resume's and a -<k> one's too.
  assert_equal "$(jq -nc -L "$REPO_ROOT/bin/lib" 'include "ledger"; include "upcast"; [{ticket: "03"}, {brief: "brief-build-04"},
      {brief: "brief-resume-build-03-2"}, {brief: "brief-deliver"}, {}] | map(launch_ticket)')" '["03","04","03",null,null]'
  # The ledger's own check of a launch reads it so too.
  assert_equal "$(printf '%s\n' "$scoped" | jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast";
      [{event: "opened", path: "feature", project: "proj", branch: "feat/T1-x", worktree: "/w/1"},
       {event: "plan-approved", by: "coordinator"}] + . | map({ts: "2026-11-01T00:00:00Z", task: "T1"} + .)
      | [transition_problems({task: "T1", event: "launch", role: "builder", session: "b1", brief: "brief-build-03"}),
         transition_problems({task: "T1", event: "launch", role: "builder", session: "b2", brief: "brief-build-02"})]')" "$held"
}

@test "a ticket builder ends only by its own done or its ticket's ticket-done, and a task worktree's builder as before" {
  local two='{"event": "launch", "role": "builder", "session": "b3", "worktree": "/w/1--03", "ticket": "03"}
{"event": "launch", "role": "builder", "session": "b4", "worktree": "/w/1--04", "ticket": "04"}'
  # Ticket 03's ticket-done leaves 04's builder unfinished, and builder is named once.
  assert_equal "$(unfinished_roles <<<"$two")" '["builder"]'
  assert_equal "$(unfinished_roles <<EVENTS
$two
{"event": "ticket-done", "ticket": "03", "commits": ["abc1234"]}
{"event": "done", "role": "builder", "session": "b3"}
EVENTS
)" '["builder"]'
  assert_equal "$(unfinished_roles <<EVENTS
$two
{"event": "ticket-done", "ticket": "03", "commits": ["abc1234"]}
{"event": "ticket-done", "ticket": "04", "commits": ["abc1235"]}
EVENTS
)" '[]'
  # A done of its own session ends a ticket builder; a pr or another builder's done does not.
  assert_equal "$(unfinished_roles <<EVENTS
$two
{"event": "done", "role": "builder", "session": "b4"}
{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}
EVENTS
)" '["builder"]'
  # A builder of the task worktree ends by any ticket-done, as before, a ticket builder's too.
  assert_equal "$(unfinished_roles <<'EVENTS'
{"event": "launch", "role": "builder", "session": "b0", "worktree": "/w/1"}
{"event": "launch", "role": "builder", "session": "b3", "worktree": "/w/1--03", "ticket": "03"}
{"event": "ticket-done", "ticket": "03", "commits": ["abc1234"]}
EVENTS
)" '[]'
}

@test "a ticket's ticket-done hands on only its own ticket's builder, with a new launch or none" {
  local two='{"event": "launch", "role": "builder", "session": "b3", "worktree": "/w/1--03", "ticket": "03"}
{"event": "launch", "role": "builder", "session": "b4", "worktree": "/w/1--04", "ticket": "04"}
{"event": "ticket-done", "ticket": "03", "commits": ["abc1234"]}'
  # With no new launch (the heartbeat's finished step), ticket 03's builder is a candidate once its
  # ticket-done follows it, with or without its done; 04's is none.
  assert_equal "$(handed_on '' <<<"$two")" '[["b3",true]]'
  assert_equal "$(handed_on '' <<EVENTS
$two
{"event": "done", "role": "builder", "session": "b3"}
EVENTS
)" '[["b3",true]]'
  # A new builder's launch sees both, and only 03's is handed on.
  assert_equal "$(handed_on builder <<<"$two")" '[["b3",true],["b4",false]]'
  # A pr hands on no ticket builder, but a task worktree's builder as before.
  assert_equal "$(handed_on builder <<'EVENTS'
{"event": "launch", "role": "builder", "session": "b0", "worktree": "/w/1"}
{"event": "launch", "role": "builder", "session": "b3", "worktree": "/w/1--03", "ticket": "03"}
{"event": "pr", "url": "https://github.com/o/r/pull/3", "head": "abc1234"}
EVENTS
)" '[["b0",true],["b3",false]]'
}

@test "a stowed may give its cause, level or handoff, and team-stow alone writes it" {
  local stowed='{"ts":"2026-11-01T14:05:00Z","task":"T7","event":"stowed","machine":"home-pc","worktrees":[],"roles":[],"sessions":[]'
  append_as team-stow "$stowed,\"cause\":\"level\"}"
  assert_equal "$status" "0"
  append_as team-stow "$stowed,\"cause\":\"handoff\"}"
  assert_equal "$status" "0"
  append_as team-stow "$stowed}"
  assert_equal "$status" "0"
  assert_equal "$(jq -r '.cause // "none"' "$TEAM_HOME/ledger.jsonl" | paste -sd ' ')" "level handoff none"
  append_as team-stow "$stowed,\"cause\":\"shutdown\"}"
  assert_equal "$status" "1"
  assert_contains "$output" "cause must be one of level, handoff"
  append_as team-log "$stowed,\"cause\":\"level\"}"
  assert_contains "$output" "stowed events are written by team-stow, not team-log"
  append_as team-handoff "$stowed}"
  assert_contains "$output" "stowed events are written by team-stow, not team-handoff"
}

# Whether the task of the events read from stdin, one JSON object per line, is stowed, waiting to
# resume.
awaiting() {
  jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; map({ts: "2026-11-01T12:00:00Z", task: "T1"} + .) | stowed_awaiting_resume'
}

@test "a task is stowed, waiting to resume, while its latest stowed, for the level or a handoff, names roles and no launch follows it" {
  local launch='{"event": "launch", "role": "builder"}'
  local level='{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": ["builder"], "cause": "level"}'
  local handoff='{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": ["builder"], "cause": "handoff"}'
  local legacy='{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": ["builder"]}'
  local idle='{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": [], "cause": "handoff"}'
  assert_equal "$(awaiting <<<"$launch")" false
  assert_equal "$(printf '%s\n' "$launch" "$level" | awaiting)" true
  assert_equal "$(printf '%s\n' "$launch" "$level" '{"event": "done", "role": "builder"}' | awaiting)" true
  assert_equal "$(printf '%s\n' "$launch" "$level" "$launch" | awaiting)" false
  # A handoff's stow waits too, a stowed with no cause (every line before team-stow) included, so
  # a task the resume could not relaunch comes back when room does.
  assert_equal "$(printf '%s\n' "$launch" "$handoff" | awaiting)" true
  assert_equal "$(printf '%s\n' "$launch" "$legacy" | awaiting)" true
  assert_equal "$(printf '%s\n' "$launch" "$handoff" "$launch" | awaiting)" false
  # A stow with no role to relaunch waits for nothing.
  assert_equal "$(printf '%s\n' "$launch" "$level" "$idle" | awaiting)" false
}

@test "a branch-renamed gives the task's worktree in its project its new branch, in task_branch, open_worktrees and worktree_list" {
  local events='{"event": "opened", "project": "proj", "branch": "feat/T1-x", "worktree": "/w/1", "path": "feature"}
{"event": "worktree-added", "project": "lib", "branch": "feat/T1-lib", "worktree": "/w/2"}
{"event": "branch-renamed", "project": "proj", "branch": "feat/T1-x-fresh"}'
  local lib=(jq -L "$REPO_ROOT/bin/lib" -sc)
  assert_equal "$("${lib[@]}" 'include "ledger"; include "upcast"; [task_branch("proj"), task_branch("lib"), task_branch("other")]' <<<"$events")" \
    '["feat/T1-x-fresh","feat/T1-lib",null]'
  assert_equal "$("${lib[@]}" 'include "ledger"; include "upcast"; map({task: "T1"} + .) | [open_worktrees(.[]; "/home/x") | [.project, .branch]]' <<<"$events")" \
    '[["proj","feat/T1-x-fresh"],["lib","feat/T1-lib"]]'
  assert_equal "$("${lib[@]}" 'include "ledger"; include "upcast"; [worktree_list[] | [.project, .branch]]' <<<"$events")" \
    '[["proj","feat/T1-x-fresh"],["lib","feat/T1-lib"]]'
}

@test "replaced_by gives the branch replacing a PR from its branch-renamed until the next pr event of that repository" {
  local one=https://github.com/o/proj/pull/1 two=https://github.com/o/proj/pull/2 other=https://github.com/o/lib/pull/3
  local events='{"event": "pr", "url": "'$one'", "head": "a1b2c3d"}
{"event": "branch-renamed", "project": "proj", "branch": "feat/T1-v2", "replaces": "'$one'/"}'
  local lib=(jq -L "$REPO_ROOT/bin/lib" -sc)
  replaced() { "${lib[@]}" 'include "ledger"; include "upcast"; map({task: "T1"} + .) | replaced_by($u)' --arg u "$1"; }
  assert_equal "$(replaced "$one" <<<"$events")" '"feat/T1-v2"'
  assert_equal "$(replaced "${one}/" <<<"$events")" '"feat/T1-v2"'
  assert_equal "$(replaced "$two" <<<"$events")" 'null'
  # A pr of another repository does not end it.
  events+=$'\n''{"event": "pr", "url": "'$other'", "head": "b1b2b3b"}'
  assert_equal "$(replaced "$one" <<<"$events")" '"feat/T1-v2"'
  # The new PR's report, a pr of the same repository, ends it.
  events+=$'\n''{"event": "pr", "url": "'$two'", "head": "c1c2c3c"}'
  assert_equal "$(replaced "$one" <<<"$events")" 'null'
  assert_equal "$(replaced "$two" <<<"$events")" 'null'
}

@test "replaced_by_pr gives the PR a new PR replaces, still after the new PR's report, and null for the old PR itself or after a third" {
  local one=https://github.com/o/proj/pull/1 two=https://github.com/o/proj/pull/2 three=https://github.com/o/proj/pull/3 other=https://github.com/o/lib/pull/4
  local events='{"event": "pr", "url": "'$one'", "head": "a1b2c3d"}
{"event": "branch-renamed", "project": "proj", "branch": "feat/T1-v2", "replaces": "'$one'/"}'
  local lib=(jq -L "$REPO_ROOT/bin/lib" -sc)
  replaces() { "${lib[@]}" 'include "ledger"; include "upcast"; map({task: "T1"} + .) | replaced_by_pr($u)' --arg u "$1"; }
  assert_equal "$(replaces "$two" <<<"$events")" "\"$one/\""
  assert_equal "$(replaces "$one" <<<"$events")" 'null'
  assert_equal "$(replaces "$other" <<<"$events")" 'null'
  # The new PR's own report does not end it for that PR: a rerun still finds the old one.
  events+=$'\n''{"event": "pr", "url": "'$two'", "head": "c1c2c3c"}'
  assert_equal "$(replaces "$two" <<<"$events")" "\"$one/\""
  # A third PR of the repository does: the replacement was handed over before it.
  events+=$'\n''{"event": "pr", "url": "'$three'", "head": "d1d2d3d"}'
  assert_equal "$(replaces "$two" <<<"$events")" 'null'
  assert_equal "$(replaces "$three" <<<"$events")" 'null'
}

@test "ticket worktrees: each is keyed by project and ticket, so a move, rename or return touches only its own" {
  local events='{"event": "opened", "project": "proj", "branch": "feat/T1-x", "worktree": "/w/1", "path": "feature"}
{"event": "worktree-added", "project": "lib", "branch": "feat/T1-lib", "worktree": "/w/2"}
{"event": "worktree-added", "project": "proj", "branch": "feat/T1-x--02", "base": "feat/T1-x", "worktree": "/w/3", "ticket": "02"}
{"event": "worktree-added", "project": "proj", "branch": "feat/T1-x--03", "base": "feat/T1-x", "worktree": "/w/4", "ticket": "03"}'
  local lib=(jq -L "$REPO_ROOT/bin/lib" -sc)
  open() { "${lib[@]}" 'include "ledger"; include "upcast"; map({task: "T1"} + .) | [open_worktrees(.[]; "/home/x") | [.project, .ticket, .branch, .worktree]]'; }
  listed() { "${lib[@]}" 'include "ledger"; include "upcast"; [worktree_list[] | [.project, .ticket, .branch, .worktree, .returned]]'; }
  archived() { "${lib[@]}" 'include "ledger"; include "upcast"; map({task: "T1"} + .) | [archived_worktrees("/home/x") | [.ticket, .archive]]'; }
  assert_equal "$(open <<<"$events")" \
    '[["proj",null,"feat/T1-x","/w/1"],["lib",null,"feat/T1-lib","/w/2"],["proj","02","feat/T1-x--02","/w/3"],["proj","03","feat/T1-x--03","/w/4"]]'
  assert_equal "$(archived <<<"$events")" '[[null,"scratch"],[null,"scratch-lib"],["02","scratch--02"],["03","scratch--03"]]'
  # The task's branch is never a ticket branch, though a ticket worktree-added is the latest.
  assert_equal "$("${lib[@]}" 'include "ledger"; include "upcast"; [task_branch("proj"), task_branch("lib")]' <<<"$events")" '["feat/T1-x","feat/T1-lib"]'

  # A rename names no ticket: only the task's own worktree in proj takes it.
  events+=$'\n''{"event": "branch-renamed", "project": "proj", "branch": "feat/T1-x-fresh"}'
  # A move of ticket 03's worktree moves only it, and a move with no ticket only the task's.
  events+=$'\n''{"event": "worktree-moved", "project": "proj", "branch": "feat/T1-x--03", "from": "/w/4", "worktree": "/w/5", "ticket": "03"}'
  events+=$'\n''{"event": "worktree-moved", "project": "proj", "branch": "feat/T1-x-fresh", "from": "/w/1", "worktree": "/w/6"}'
  assert_equal "$(open <<<"$events")" \
    '[["proj",null,"feat/T1-x-fresh","/w/6"],["lib",null,"feat/T1-lib","/w/2"],["proj","02","feat/T1-x--02","/w/3"],["proj","03","feat/T1-x--03","/w/5"]]'
  assert_equal "$(listed <<<"$events")" \
    '[["proj",null,"feat/T1-x-fresh","/w/6",false],["lib",null,"feat/T1-lib","/w/2",false],["proj","02","feat/T1-x--02","/w/3",false],["proj","03","feat/T1-x--03","/w/5",false]]'
  assert_equal "$("${lib[@]}" 'include "ledger"; include "upcast"; task_branch("proj")' <<<"$events")" '"feat/T1-x-fresh"'

  # A return of ticket 02's worktree returns only it; one that names its path with no ticket
  # returns nothing, since the task's own worktree in proj is elsewhere.
  events+=$'\n''{"event": "worktree-returned", "project": "proj", "worktree": "/w/3"}'
  assert_equal "$(open <<<"$events" | jq -c 'map(.[1])')" '[null,null,"02","03"]'
  events+=$'\n''{"event": "worktree-returned", "project": "proj", "worktree": "/w/3", "ticket": "02"}'
  assert_equal "$(open <<<"$events" | jq -c 'map(.[1])')" '[null,null,"03"]'
  assert_equal "$(listed <<<"$events" | jq -c 'map([.[1], .[4]])')" '[[null,false],[null,false],["02",true],["03",false]]'
  assert_equal "$(archived <<<"$events")" '[[null,"scratch"],[null,"scratch-lib"],["03","scratch--03"]]'
}

@test "a ticket on worktree-added, worktree-returned, worktree-moved, rehomed and rehome-failed meets the contract" {
  opened_task T7
  local at='"ts":"2026-10-31T02:00:00Z","task":"T7"'
  append_as team-open "{$at,\"event\":\"worktree-added\",\"project\":\"proj\",\"branch\":\"feat/T7-x--02\",\"base\":\"feat/T7-x\",\"base_sha\":\"abc1234\",\"worktree\":\"/w/2\",\"ticket\":\"02\"}"
  assert_equal "$status" "0"
  append_as team-close "{$at,\"event\":\"worktree-returned\",\"project\":\"proj\",\"worktree\":\"/w/2\",\"ticket\":\"02\"}"
  assert_equal "$status" "0"
  append_as team-open "{$at,\"event\":\"worktree-moved\",\"project\":\"proj\",\"branch\":\"feat/T7-x--02\",\"from\":\"/w/2\",\"worktree\":\"/w/3\",\"machine\":\"m\",\"ticket\":\"02\"}"
  assert_equal "$status" "0"
  append_as team-open "{$at,\"event\":\"rehomed\",\"project\":\"proj\",\"branch\":\"feat/T7-x--02\",\"worktree\":\"/w/3\",\"machine\":\"m\",\"ticket\":\"02\"}"
  assert_equal "$status" "0"
  append_as team-resume "{$at,\"event\":\"rehome-failed\",\"project\":\"proj\",\"branch\":\"feat/T7-x--02\",\"machine\":\"m\",\"reason\":\"r\",\"ticket\":\"02\"}"
  assert_equal "$status" "0"
  append_as team-open "{$at,\"event\":\"worktree-added\",\"project\":\"proj\",\"branch\":\"b\",\"base\":\"b\",\"base_sha\":\"abc1234\",\"worktree\":\"/w/4\",\"ticket\":2}"
  assert_equal "$status" "1"
  assert_contains "$output" "ticket must be a string"
  run_bin -0 team-log --check
}

@test "a branch-renamed meets the contract, written by team-log" {
  opened_task T7
  local at='"ts":"2026-10-31T02:00:00Z","task":"T7"'
  append_as team-log "{$at,\"event\":\"branch-renamed\",\"project\":\"proj\",\"branch\":\"feat/T7-x-fresh\"}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"event\":\"branch-renamed\",\"project\":\"proj\"}"
  assert_contains "$output" "branch-renamed needs branch"
  append_as team-open "{$at,\"event\":\"branch-renamed\",\"project\":\"proj\",\"branch\":\"feat/T7-x-fresh\"}"
  assert_contains "$output" "branch-renamed events are written by team-log or teamd, not team-open"
  assert_equal "$(after_opened | wc -l)" "1"
}

@test "a trial meets the contract, written by team-log" {
  opened_task T7 research
  local at='"ts":"2026-10-31T02:00:00Z","task":"T7","event":"trial"' message='"message":{"door":"discord","id":"1564000000000000020"}'
  append_as team-log "{$at,\"act\":\"started\",$message}"
  assert_equal "$status" "0"
  append_as team-log "{$at,$message}"
  assert_contains "$output" "trial needs act"
  append_as team-log "{$at,\"act\":\"started\",\"setup\":\"lead\",$message}"
  assert_contains "$output" "a trial's setup is only for act dropped or ended, not \"started\""
  append_as team-open "{$at,\"act\":\"started\",$message}"
  assert_contains "$output" "trial events are written by team-log, not team-open"
  assert_equal "$(after_opened | wc -l)" "1"
}

@test "a field its kind gives one writer is refused from the kind's other writers" {
  opened_task T7
  assert_equal "$(jq -c '.kinds.asked.field_writers' "$REPO_ROOT/bin/lib/ledger-contract.json")" '{"script":"teamd","sha256":"teamd"}'
  local hash at='"ts":"2026-10-22T02:00:00Z","task":"T7","event":"asked","id":"fix","text":"Run it?"'
  hash=$(printf '%064d' 0 | tr 0 a)
  check_as_teamd "{$at,\"script\":\"/w/7/fix.sh\",\"sha256\":\"$hash\"}"
  assert_equal "$status" "0"
  append_as team-log "{$at,\"script\":\"/w/7/fix.sh\",\"sha256\":\"$hash\"}"
  assert_equal "$status" "1"
  assert_contains "$output" "an asked's script is written by teamd, not team-log; an asked's sha256 is written by teamd, not team-log"
  append_as team-log "{$at}"
  assert_equal "$status" "0"
  assert_equal "$(after_opened | jq -c '[.id, .script != null]')" '["fix",false]'
  # An answered's item, the waiting list's number, its message, the word teamd read back, and its
  # act_key are teamd's alone.
  assert_equal "$(jq -c '.kinds.answered.field_writers' "$REPO_ROOT/bin/lib/ledger-contract.json")" '{"item":"teamd","message":"teamd","act_key":"teamd"}'
  at='"ts":"2026-10-22T02:00:01Z","task":"T7","event":"answered","id":"fix","answer":"3 yes"'
  append_as team-log "{$at,\"item\":3}"
  assert_equal "$status" "1"
  assert_contains "$output" "an answered's item is written by teamd, not team-log"
  append_as team-log "{$at,\"message\":\"1564000000000000001\"}"
  assert_equal "$status" "1"
  assert_contains "$output" "an answered's message is written by teamd, not team-log"
  append_as team-log "{$at}"
  assert_equal "$status" "0"
  check_as_teamd "{$at,\"message\":\"1564000000000000001\",\"item\":3}"
  assert_equal "$status" "0"
}

@test "ledger_push never fails its caller: a commit that fails with nothing on stderr is the one line with its fallback reason, and the script goes on" {
  git -C "${TEAM_HOME:?}" init -q -b dev
  git -C "${TEAM_HOME:?}" remote add origin "$BATS_TEST_TMPDIR/origin.git"
  opened_task T7
  local script=$BATS_TEST_TMPDIR/bin/team-log
  cat >"$script" <<SCRIPT
#!/usr/bin/env bash
set -euo pipefail
source "$REPO_ROOT/bin/lib/team.sh" "\$@"
commit_records() { return 1; }
ledger_append '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"plan-approved","by":"Daniel"}'
ledger_push
echo "went on"
SCRIPT
  chmod +x "$script"
  guard_sandbox
  run --separate-stderr "$script"
  assert_equal "$status" "0"
  assert_equal "$output" "went on"
  assert_equal "$stderr" "team-log: the ledger is not on origin yet (commit_records failed with no reason); the next checkpoint pushes it"
}

@test "records-push commits and pushes the named records with the message, and never fails its caller: no origin or a bad command line" {
  git init -q --bare -b dev "$BATS_TEST_TMPDIR/origin.git"
  git -C "${TEAM_HOME:?}" init -q -b dev
  git -C "${TEAM_HOME:?}" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  guard_sandbox
  run --separate-stderr "$REPO_ROOT/bin/lib/records-push" "the zone" "commits and pushes no zone" "chore: Daniel's zone Asia/Taipei" zone.json
  assert_equal "$status" "0"
  printf '{"zone": "Asia/Taipei"}\n' >"$TEAM_HOME/zone.json"
  run --separate-stderr "$REPO_ROOT/bin/lib/records-push" "the zone" "commits and pushes no zone" "chore: Daniel's zone Asia/Taipei" zone.json
  assert_equal "$status" "0"
  assert_equal "$stderr" ""
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)" "init"
  git -C "${TEAM_HOME:?}" remote add origin "$BATS_TEST_TMPDIR/origin.git"
  printf '{"zone": "Europe/London"}\n' >"$TEAM_HOME/zone.json"
  run --separate-stderr "$REPO_ROOT/bin/lib/records-push" "the zone" "commits and pushes no zone" "chore: Daniel's zone Europe/London" zone.json
  assert_equal "$status" "0"
  assert_equal "$stderr" ""
  assert_equal "$(git --git-dir="${BATS_TEST_TMPDIR:?}/origin.git" log -1 --format=%s dev)" "chore: Daniel's zone Europe/London"
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  printf '{"zone": "Asia/Tokyo"}\n' >"$TEAM_HOME/zone.json"
  run --separate-stderr "$REPO_ROOT/bin/lib/records-push" "the zone" "commits and pushes no zone" "chore: Daniel's zone Asia/Tokyo" zone.json
  assert_equal "$status" "0"
  assert_contains "$stderr" "records-push: the zone is not on origin yet ("
  assert_contains "$stderr" "the next checkpoint pushes it"
  assert_equal "$(cat "$TEAM_HOME/zone.json")" '{"zone": "Asia/Tokyo"}'
  for words in "a b c" "a b c ../x" "a b c /abs"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$REPO_ROOT/bin/lib/records-push" $words
    assert_equal "$status" "2"
    assert_contains "$stderr" "usage: records-push <noun> <does> <message> <path>..."
  done
}

@test "commit_records sets RECORDS_PUSHED to the branch it pushed, and to empty when it pushed nothing" {
  local origin=$BATS_TEST_TMPDIR/origin.git
  git init -q --bare -b dev "$origin"
  git -C "${TEAM_HOME:?}" init -q -b dev
  git -C "${TEAM_HOME:?}" remote add origin "$origin"
  git -C "${TEAM_HOME:?}" commit -q --allow-empty -m "chore: start"
  git -C "${TEAM_HOME:?}" push -q origin dev
  local script=$BATS_TEST_TMPDIR/bin/team-pushed
  cat >"$script" <<SCRIPT
#!/usr/bin/env bash
set -euo pipefail
source "$REPO_ROOT/bin/lib/team.sh" "\$@"
NET_ERR=\$(team_mktemp)
RECORDS_PUSHED=stale
commit_records "chore: the sandbox's records" >/dev/null
echo "first: [\$RECORDS_PUSHED]"
RECORDS_PUSHED=stale
commit_records "chore: nothing" >/dev/null
echo "nothing: [\$RECORDS_PUSHED]"
echo '{}' >>"\$TEAM_HOME/ledger.jsonl"
commit_records "chore: a ledger line" ledger.jsonl >/dev/null
echo "pushed: [\$RECORDS_PUSHED]"
commit_records "chore: nothing again" >/dev/null
echo "again: [\$RECORDS_PUSHED]"
SCRIPT
  chmod +x "$script"
  guard_sandbox
  run --separate-stderr "$script"
  assert_equal "$status" "0"
  assert_equal "$stderr" ""
  assert_equal "$output" "$(printf '%s\n' "first: [dev]" "nothing: []" "pushed: [dev]" "again: []")"
}

# A ledger whose T1 is closed: its thread, its opened and its closed.
closed_t1() {
  printf '%s\n' \
    '{"ts":"2026-11-01T00:00:00Z","task":"T1","event":"conversation","conversation":"1563"}' \
    '{"ts":"2026-11-01T00:01:00Z","task":"T1","event":"opened","project":"p","path":"feature","type":"feat","title":"x","branch":"feat/T1-x","base":"dev","base_sha":"0000000","worktree":"/w"}' \
    '{"ts":"2026-11-01T09:00:00Z","task":"T1","event":"closed","archive":[],"returned":[],"kept":[]}' \
    >"$TEAM_HOME/ledger.jsonl"
}

@test "a writer outside refusing_writers appends an event the lifecycle table refuses, saying nothing, in either mode" {
  closed_t1
  local stowed='{"ts":"2026-11-02T00:00:00Z","task":"T1","event":"stowed","machine":"home-pc","worktrees":[],"roles":[]}'
  local added='{"ts":"2026-11-02T00:00:00Z","task":"T1","event":"worktree-added","project":"lib","branch":"feat/T1-lib","base":"dev","base_sha":"0000000","worktree":"/w/2"}'
  local from
  for from in null 2026-01-01T00:00:00Z; do
    with_lifecycle_from "$from"
    append_as team-stow "$stowed"
    assert_equal "$status" "0"
    assert_equal "$output" ""
    append_as team-open "$added"
    assert_equal "$status" "0"
    assert_equal "$output" ""
  done
  assert_equal "$(jq -r .event "$TEAM_HOME/ledger.jsonl" | tail -n +4 | paste -sd ' ')" "stowed worktree-added stowed worktree-added"
}

@test "a refusing writer's event the table refuses is warned and logged before lifecycle_from, and refused from it on" {
  closed_t1
  local held='{"ts":"2026-11-02T00:00:00Z","task":"T1","event":"held","reason":"after close"}'
  local problem="T1 is closed, and a closed task takes no held"
  with_lifecycle_from null
  append_as team-log "$held"
  assert_equal "$status" "0"
  assert_equal "$output" "team-log: lifecycle: $problem (logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, not set yet)"
  # A time after the event's ts warns, naming it.
  with_lifecycle_from 2026-11-02T00:00:01Z
  append_as team-log "$held"
  assert_equal "$status" "0"
  assert_equal "$output" "team-log: lifecycle: $problem (logged anyway; bin/lib/lifecycle.json refuses it from its lifecycle_from, 2026-11-02T00:00:01Z)"
  assert_equal "$(jq -r .event "$TEAM_HOME/ledger.jsonl" | tail -n +4 | paste -sd ' ')" "held held"
  # From the event's own ts on, it is refused, and nothing is appended.
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
  with_lifecycle_from 2026-11-02T00:00:00Z
  append_as team-log "$held"
  assert_equal "$status" "1"
  assert_equal "$output" "team-log: refusing a ledger event: lifecycle: $problem"
  # Several problems are one refusal, joined; here the one rule of a task not opened.
  append_as team-ui '{"ts":"2026-11-02T00:00:00Z","task":"T99","event":"walk","state":"on"}'
  assert_equal "$status" "1"
  assert_equal "$output" "team-ui: refusing a ledger event: lifecycle: T99 is not opened (no opened event), and it takes only conversation and opened before its opened, not walk"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
  # An event the table takes is appended with nothing said, refusing or not.
  append_as team-log '{"ts":"2026-11-02T00:00:00Z","task":"T1","event":"merge-standing","project":"p","message":"1564000000000000001","channel":"1562486564871995482"}'
  assert_equal "$status" "0"
  assert_equal "$output" ""
}

@test "the lifecycle check waits for the ledger's lock, which the seconds bound, and appends nothing without it" {
  closed_t1
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
  local held
  exec {held}>>"$TEAM_HOME/ledger.jsonl.lock"
  flock -x "$held"
  with_lifecycle_from null
  append_as team-log '{"ts":"2026-11-02T00:00:00Z","task":"T1","event":"held","reason":"after close"}' 1
  exec {held}>&-
  assert_equal "$status" "1"
  # Refused for the lock, with no warning: the check runs only once the lock is taken.
  assert_equal "$output" "team-log: could not take the ledger's lock within 1s"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"
  # The refusal is the running teamd serve's, which the append started and which waits on the same
  # bash flock.
  [[ -S $(teamd_test_socket) ]]
}

# The team home's resolved path, as teamd names it.
resolved_home() {
  cd -P -- "$TEAM_HOME" && pwd -P
}

# The socket of the teamd serve of TEAM_HOME, as the helpers name it.
home_socket() {
  teamd_test_socket
}

@test "an append while the home's teamd is down waits its seconds and dies with the not-running words, appending nothing" {
  # The run's binary itself, never the launcher, so no service starts.
  TEAM_TEAMD=$TEAMD_FOR_TESTS append_as team-thread \
    '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}' 1
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: teamd is not running for $(resolved_home): teamd service start, or team-timers enable to install it"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "an append whose home's socket reaches the service of another home is refused, appending to neither" {
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "0"
  local first_socket other_socket first=$TEAM_HOME
  first_socket=$(home_socket)
  mkdir -p "$BATS_TEST_TMPDIR/other"
  : >"$BATS_TEST_TMPDIR/other/ledger.jsonl"
  other_socket=$(TEAM_HOME=$BATS_TEST_TMPDIR/other home_socket)
  ln -s "$first_socket" "$other_socket"
  TEAM_HOME=$BATS_TEST_TMPDIR/other TEAM_TEAMD=$TEAMD_FOR_TESTS append_as team-thread \
    '{"ts":"2026-10-22T02:01:00Z","task":"T8","event":"walk-message","message":"1564"}' 1
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: the teamd at $other_socket serves $(resolved_home), not $(TEAM_HOME=$BATS_TEST_TMPDIR/other resolved_home)"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/other/ledger.jsonl")" ""
  assert_equal "$(jq -r .task "$first/ledger.jsonl")" T7
}

@test "an append whose key was appended answers already and writes nothing" {
  # Bash's appends carry no key; the API's caller sends one, here with the machine's own curl.
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "0"
  local curl socket request answer
  curl=$(PATH=${PATH#"$BATS_TEST_TMPDIR/stubs:"} command -v curl)
  socket=$(home_socket)
  request='{"writer":"team-thread","event":{"ts":"2026-10-22T02:01:00Z","task":"T8","event":"walk-message","message":"1564"},"key":"T8-thread"}'
  answer=$("$curl" -q -sS --unix-socket "$socket" -H 'Content-Type: application/json' --data-binary "$request" http://teamd/v1/ledger/append)
  jq -e '.already == false and .task == "T8" and .kind == "walk-message"' <<<"$answer"
  answer=$("$curl" -q -sS --unix-socket "$socket" -H 'Content-Type: application/json' --data-binary "$request" http://teamd/v1/ledger/append)
  jq -e '.already == true and .task == "T8"' <<<"$answer"
  assert_equal "$(jq -r .task "$TEAM_HOME/ledger.jsonl" | paste -sd' ')" "T7 T8"
}

@test "a fenced machine's append is refused with the fence's words, appending nothing" {
  mkdir -p "$HOME/.local/state/agent-team"
  printf '%s\n' '{"since":"2026-10-22T14:00:00Z","holder":"box-2","epoch":4}' >"$HOME/.local/state/agent-team/fenced"
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "1"
  # The sandbox names no machine.
  assert_equal "$output" "team-thread: this machine is fenced since 2026-10-22T14:00:00Z: teamd appends nothing until a take clears the fence"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

# The sha256 of the text on stdin, in lowercase hex.
sha256_of() {
  sha256sum | cut -d' ' -f1
}

@test "a first append to an empty ledger is of the current version, naming its writer, its prev the hash of nothing" {
  : >"$TEAM_HOME/ledger.jsonl"
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  assert_equal "$status" "0"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" \
    "{\"ts\":\"2026-10-22T02:00:00Z\",\"task\":\"T7\",\"event\":\"walk-message\",\"message\":{\"door\":\"discord\",\"id\":\"1563\"},\"writer\":\"team-thread\",\"v\":$(schema_version),\"prev\":\"$(printf '' | sha256_of)\"}"
}

@test "an append after version 0 lines chains from the hash of every byte before it" {
  printf '%s\n' '{"ts": "2026-10-22T01:00:00Z", "task": "T7", "event": "conversation", "conversation": "1562"}' \
    '{"ts":"2026-10-22T01:10:00Z","task":"T8","event":"conversation","conversation":"1563"}' >"$TEAM_HOME/ledger.jsonl"
  local before
  before=$(sha256_of <"$TEAM_HOME/ledger.jsonl")
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T9","event":"walk-message","message":"1564"}'
  assert_equal "$status" "0"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -r '"\(.v) \(.prev)"')" "$(schema_version) $before"
  # The lines before it are left byte for byte.
  assert_equal "$(head -n 1 "$TEAM_HOME/ledger.jsonl")" '{"ts": "2026-10-22T01:00:00Z", "task": "T7", "event": "conversation", "conversation": "1562"}'
}

@test "two appends chain: the second's prev is the hash of the first line without its newline" {
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  append_as team-thread '{"ts":"2026-10-22T02:01:00Z","task":"T8","event":"walk-message","message":"1564"}'
  assert_equal "$status" "0"
  local first
  first=$(sed -n 1p "$TEAM_HOME/ledger.jsonl")
  assert_equal "$(sed -n 2p "$TEAM_HOME/ledger.jsonl" | jq -r .prev)" "$(printf '%s' "$first" | sha256_of)"
  run_bin -0 team-log --check
  assert_equal "$output" "$TEAM_HOME/ledger.jsonl: 2 lines meet the ledger contract"
}

@test "an event that already holds v, writer or prev is refused, appending nothing" {
  local field
  for field in '"v":1' '"writer":"team-thread"' '"prev":"00"'; do
    append_as team-thread "{\"ts\":\"2026-10-22T02:00:00Z\",\"task\":\"T7\",\"event\":\"walk-message\",\"message\":\"1563\",$field}"
    assert_equal "$status" "1"
    assert_equal "$output" "team-thread: refusing a ledger event: v, writer and prev are written by the Rust append, not given"
  done
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" ""
}

@test "a line torn under a running service refuses every append with exit 1, naming its byte, until a restart cuts it" {
  local event='{"ts":"2026-10-22T02:00:00Z","task":"T9","event":"walk-message","message":"1564"}' torn whole
  append_as team-thread '{"ts":"2026-10-22T01:00:00Z","task":"T7","event":"walk-message","message":"1562"}'
  assert_equal "$status" "0"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/whole.jsonl"
  whole=$(wc -c <"$TEAM_HOME/ledger.jsonl" | tr -d ' ')
  torn='{"ts":"2026-10-22T01:10:00Z","task":"T8","ev'
  printf %s "$torn" >>"$TEAM_HOME/ledger.jsonl"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/torn.jsonl"
  append_as team-thread "$event"
  assert_equal "$status" "1"
  assert_equal "$output" "team-thread: the ledger's last line is torn at byte $whole: nothing is appended until teamd starts again (teamd service stop, then teamd service start), which cuts the line and keeps its bytes"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/torn.jsonl"

  teamd_test_stop
  append_as team-thread "$event"
  assert_equal "$status" "0"
  head -n 1 "$TEAM_HOME/ledger.jsonl" | cmp - "$BATS_TEST_TMPDIR/whole.jsonl"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl" | tr -d ' ')" "2"
  assert_equal "$(cat "$HOME/.local/state/agent-team/ledger-torn-$whole-"*)" "$torn"
  run_bin -0 team-log --check
}

@test "team-log --check names a line written by >> after a chained one" {
  append_as team-thread '{"ts":"2026-10-22T02:00:00Z","task":"T7","event":"walk-message","message":"1563"}'
  echo '{"ts":"2026-10-22T02:01:00Z","task":"T8","event":"walk-message","message":"1564"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team-log --check
  assert_equal "$stderr" "$TEAM_HOME/ledger.jsonl:2: carries no v after the chain began at line 1, so it was written outside the Rust append
$TEAM_HOME/ledger.jsonl: 1 of 2 lines break the ledger contract"
}

@test "team_sessions reads T<n>-<role>-NN as that role and ticket, and T<n>-<role> as before" {
  printf '%s\n' '{"ts": "2026-10-22T02:00:00Z", "task": "T7", "event": "opened", "path": "feature"}' \
    '{"ts": "2026-10-22T02:10:00Z", "task": "T7", "event": "launch", "role": "builder", "session": "22222222", "ticket": "02"}' \
    >"$TEAM_HOME/ledger.jsonl"
  run jq -L "$REPO_ROOT/bin/lib" -nRc --slurpfile contract "$REPO_ROOT/bin/lib/ledger-contract.json" --arg home "$HOME" \
    --argjson sessions '[{"id": "22222222", "name": "T7-builder-02", "status": "idle"}, {"id": "33333333", "name": "T7-reviewer", "status": "busy"},
      {"id": "44444444", "name": "T9-builder-003", "status": "idle"}, {"id": "55555555", "name": "T9-merge-base", "status": "idle"}]' \
    'include "ledger"; include "upcast"; $contract[0] as $contract | ledger_events | by_task as $tasks
      | team_sessions($tasks; $sessions)[] | [.task, .role, .ticket, .logged, .task_state]' "$TEAM_HOME/ledger.jsonl"
  assert_equal "$status" 0
  assert_equal "$output" '["T7","builder","02",true,"open"]
["T7","reviewer",null,false,"open"]
["T9","builder-003",null,false,"unknown"]
["T9","merge-base",null,false,"unknown"]'
}

@test "canonical_repo follows a chain of two moves to its end, from a name in any case" {
  local moved=$BATS_TEST_TMPDIR/moved/bin
  mkdir -p "${moved%/bin}"
  copy_bin "$moved"
  # copy_bin links its files, so the table is written anew and never edited in place.
  echo '{"moves": [{"from": "one/app", "to": "Two/app", "on": "2026-11-14"},
    {"from": "two/app", "to": "Three/app", "on": "2026-11-15"}]}' >"$moved/lib/repo-moves.json.new"
  mv -f "$moved/lib/repo-moves.json.new" "$moved/lib/repo-moves.json"
  run -0 jq -L "$moved/lib" -nr --slurpfile contract "$moved/lib/ledger-contract.json" --arg home "$HOME" \
    'include "ledger"; include "upcast";
     ("ONE/App", "two/APP", "three/app", "other/app") | canonical_repo, canonical_repo(repo_ends)'
  assert_equal "$output" "$(printf '%s\n' Three/app Three/app Three/app Three/app three/app three/app other/app other/app)"
}

# A retro or review closed with no launch was opened by mistake, so it is no last one.
@test "retro_status and architecture_status over several retros and reviews, one of each closed with no launch" {
  local events
  events=$(jq -cn '
    def at($day): "2026-01-0\($day)T00:00:00Z";
    def event($day; $task; $kind): {ts: at($day), $task, event: $kind};
    def task($day; $task; $path): event($day; $task; "opened") + {$path};
    [event(1; "T9"; "retro-schedule") + {every_hours: 24, message: "1"},
     event(1; "T9"; "architecture-schedule") + {every_hours: 48, message: "2"},
     task(2; "T1"; "retro"), event(2; "T1"; "launch"), task(2; "T11"; "architecture"), event(2; "T11"; "launch"),
     task(3; "T2"; "retro"), event(3; "T2"; "launch"), event(3; "T1"; "closed"), event(3; "T2"; "closed"),
     task(4; "T3"; "retro"), event(4; "T3"; "closed"), event(4; "T11"; "closed"),
     task(5; "T12"; "architecture"), event(5; "T12"; "closed"),
     task(5; "T13"; "feature"), event(6; "T13"; "closed")]')
  # status <events>: [retro status, architecture status] of <events>, a step landing with T13.
  status() {
    jq -L "$REPO_ROOT/bin/lib" --slurpfile contract "$REPO_ROOT/bin/lib/ledger-contract.json" --arg home "$HOME" -c '
      include "architecture"; include "ledger"; include "upcast"; $contract[0] as $contract
      | [(retro_status | [.last.task, .last.status, .running, .next, .due]),
         (architecture_status({steps: [{step: 1, task: "T13"}], error: null})
          | [.last.task, .last.status, .running, .next, .due, .reasons, .since])]' <<<"$1"
  }
  run -0 status "$events"
  assert_equal "$output" '[["T2","closed",null,"2026-01-04T00:00:00Z",true],["T11","closed",null,"2026-01-04T00:00:00Z",true,["weekly","step 1 (T13)"],"2026-01-04T00:00:00Z"]]'
  # An open one runs, with no launch yet too, so none is due.
  run -0 status "$(jq -c '. + [{ts: "2026-01-07T00:00:00Z", task: "T4", event: "opened", path: "retro"},
    {ts: "2026-01-07T00:00:00Z", task: "T14", event: "opened", path: "architecture"}]' <<<"$events")"
  assert_equal "$output" '[["T4","open","T4","2026-01-08T00:00:00Z",false],["T14","open","T14","2026-01-09T00:00:00Z",false,[],null]]'
}

# <program>'s answer over $tasks, an array of each task's events in the fold's fixture, by the
# library FOLD_LIB when a test set one, else this checkout's: fold_cases <program>
fold_cases() {
  jq -L "${FOLD_LIB:-$REPO_ROOT/bin/lib}" -nRrc --slurpfile contract "$REPO_ROOT/bin/lib/ledger-contract.json" \
    --arg home "$HOME" 'include "ledger"; include "upcast"; $contract[0] as $contract
      | [ledger_events | group_by(.task)[]] as $tasks | '"$1" "$REPO_ROOT/tests/fixtures/fold/ledger.jsonl"
}

@test "lifecycle over a cut of a task's events is what a fresh fold gives, whether or not they kept their fold" {
  # A cut is the array with one event left out, the first included, or a prefix of it.
  run -0 fold_cases '
    def cuts: . as $all | (range(length) as $i | del(.[$i])), (range(length + 1) as $n | $all[:$n]);
    [$tasks[]
     | [., with_fold, (with_folds | select(any(.[]; has("kept fold"))))] as $ways
     | $ways[] | cuts
     | {same: (lifecycle == (map(del(.["kept fold"])) | lifecycle_fold)), folded: any(.[]; has("kept fold"))}]
    | [length > 500, any(.[]; .folded), all(.[]; .same)]'
  assert_equal "$output" "[true,true,true]"
}

@test "with_folds keeps each open task's state on its first event alone, and changes nothing else" {
  run -0 fold_cases '
    ($tasks | add) as $events
    | ($events | with_folds) as $kept
    | [$kept | by_task[] | is_open == (.[0] | has("kept fold")) and all(.[1:][]; has("kept fold") | not)] as $places
    | [($places | length > 5 and all), any($tasks[]; is_open), any($tasks[]; is_open | not),
       ($kept | map(del(.["kept fold"]))) == $events, ([] | with_folds, with_fold)]'
  assert_equal "$output" "[true,true,true,true,[],[]]"
}

@test "a caller that changes an event of a task and keeps the count is stopped by the library that checks each kept fold" {
  local FOLD_LIB FOLDS_BIN
  check_lifecycle_folds
  FOLD_LIB=$FOLDS_BIN/lib
  run -0 --separate-stderr fold_cases '[$tasks[] | with_fold | lifecycle == lifecycle_fold] | all'
  assert_equal "$output" true
  assert_contains "$stderr" KEPT
  run -5 --separate-stderr fold_cases '$tasks[] | with_fold | map(.event |= if . == "opened" then "note" else . end) | phase'
  assert_contains "$stderr" "a kept fold is stale"
  # So is one that puts another event in the place of one it leaves out.
  run -5 --separate-stderr fold_cases '$tasks[] | select(length > 5) | with_fold | .[:-1] + [{task: .[0].task, event: "closed"}] | phase'
  assert_contains "$stderr" "a kept fold is stale"
}

@test "queued_logged works out the moved repositories once for all its lines, and names a queued PR by its repository's new name" {
  local FOLDS_BIN from to lines
  from=$(jq -er '.moves[0].from' "$REPO_ROOT/bin/lib/repo-moves.json")
  to=$(jq -nr -L "$REPO_ROOT/bin/lib" --arg from "$from" 'include "ledger"; include "upcast"; $from | canonical_repo')
  [[ $to != "$from" ]]
  lines=$(jq -nc --arg from "$from" '{ts: "2026-01-01T00:00:00Z", task: "T\(range(3) + 1)", event: "queued", url: "https://github.com/\($from)/pull/5/"}')
  folds_bin 's/^def repo_ends:$/def repo_ends: debug("ENDS") |/'
  run -0 --separate-stderr jq -L "$FOLDS_BIN/lib" -nr --arg lines "$lines" --slurpfile contract "$REPO_ROOT/bin/lib/ledger-contract.json" \
    --arg home "$HOME" 'include "ledger"; include "upcast"; queued_logged($lines) | "\(.task) \(.url)"'
  assert_equal "$output" "T1 https://github.com/$to/pull/5
T2 https://github.com/$to/pull/5
T3 https://github.com/$to/pull/5"
  assert_equal "$(grep -c ENDS <<<"$stderr")" 1
}

# The ruling clause over <events> (a JSON array) with <cap> (a number or null), as the merge line
# and team-close's stderr line print it: rulings_clause_of <events> <cap>
rulings_clause_of() {
  run -0 bash -c 'source "$1/bin/lib/team.sh" && ledger_jq "\$events | rulings_view | rulings_clause($3)" -nr --argjson events "$2"' _ "$REPO_ROOT" "$1" "$2"
}

# A ruling event of the level <level> whose text is <n>: a_ruling <level> <n>
a_ruling() {
  jq -cn --arg level "$1" --arg n "$2" '{ts: "2026-12-17T00:00:00Z", task: "T1", event: "ruling", on: "other", level: $level,
    what: "w\($n)", why: "y\($n)", cost: "c\($n)"}'
}

@test "rulings_view lists the rulings that are not trivial, oldest first, and counts the trivial ones" {
  local events
  events=$(jq -sc '.' < <(
    a_ruling minor 1
    echo '{"ts": "2026-12-17T00:01:00Z", "task": "T1", "event": "ask"}'
    a_ruling trivial 2
    a_ruling major 3
  ))
  run -0 bash -c 'source "$1/bin/lib/team.sh" && ledger_jq "\$events | rulings_view" -nc --argjson events "$2"' _ "$REPO_ROOT" "$events"
  assert_equal "$output" '{"listed":["minor: w1; why: y1; if wrong: c1","major: w3; why: y3; if wrong: c3"],"trivial":1}'
  rulings_clause_of "$events" null
  assert_equal "$output" "(1) minor: w1; why: y1; if wrong: c1 (2) major: w3; why: y3; if wrong: c3; and 1 trivial"
}

@test "rulings_clause says only trivial rulings were not listed, and is empty for none" {
  rulings_clause_of "[$(a_ruling trivial 1), $(a_ruling trivial 2)]" null
  assert_equal "$output" "2 trivial, none listed"
  rulings_clause_of '[{"event": "ask"}]' null
  assert_equal "$output" ""
  rulings_clause_of '[]' 10
  assert_equal "$output" ""
}

@test "rulings_clause shows up to its cap and counts the rest, and shows all of them with a null cap" {
  local events
  events="[$(a_ruling minor 1), $(a_ruling major 2), $(a_ruling minor 3)]"
  rulings_clause_of "$events" 2
  assert_equal "$output" "(1) minor: w1; why: y1; if wrong: c1 (2) major: w2; why: y2; if wrong: c2; and 1 more"
  rulings_clause_of "$events" null
  assert_equal "$output" "(1) minor: w1; why: y1; if wrong: c1 (2) major: w2; why: y2; if wrong: c2 (3) minor: w3; why: y3; if wrong: c3"
  rulings_clause_of "$events" 3
  assert_equal "$output" "(1) minor: w1; why: y1; if wrong: c1 (2) major: w2; why: y2; if wrong: c2 (3) minor: w3; why: y3; if wrong: c3"
  rulings_clause_of "[$(a_ruling trivial 4), $(a_ruling minor 1), $(a_ruling minor 2)]" 1
  assert_equal "$output" "(1) minor: w1; why: y1; if wrong: c1; and 1 more; and 1 trivial"
}

# pick_answers: the answers on stdin, one a line, "<item>|<text>" or "|<text>", as pick_answer reads
# each with a comparison of 3 differences, one "<n> <fix as JSON>" a line.
pick_answers() {
  local answers
  answers=$(jq -Rnc '[inputs | split("|") | {task: "T7", event: "answered", id: "pick-0badcafe", answer: .[1]}
    + (if .[0] == "" then {} else {item: (.[0] | tonumber)} end)]')
  run -0 bash -c 'source "$1/bin/lib/team.sh" && ledger_jq "\$answers[] | [.] | pick_answer(\"pick-0badcafe\"; 3) | \"\(.n) \(.fix)\"" -nr --argjson answers "$2"' \
    _ "$REPO_ROOT" "$answers"
}

@test "pick_answer reads a 1, a 2 and a 3 with names of the list, and accepts nothing on any other word beside them" {
  # What it reads, each answer beside its reading.
  local -a read=("|1=1 []" "|1 Keep it as built.=1 []" "|T7 1=1 []" "|2=2 [1,2,3]" "|2 Fix them all=2 [1,2,3]"
    "|3 d1 d3=3 [1,3]" "|3 d1, d3.=3 [1,3]" "|3 D3 and d1=3 [1,3]" "|3 fix d1 only=3 [1]" "|3: just d2 please=3 [2]"
    "|3 Fix only some: d1 d3=3 [1,3]" "|3 d1, and the rest stay as built=3 [1]" "|**3** d2=3 [2]"
    "5|5 3 d1 d3=3 [1,3]" "5|4 yes, 5 1=1 []")
  # Words that turn a name round, ranges, names off the list, and answers by the waiting list's
  # number that another item may share.
  local -a unread=("|1, but fix d2" "|1 or 2" "|2, not d1" "|3" "|3 d1 d9" "|3 d0" "|3 d2 can stay" "|3 d1 d2 are intended"
    "|3 d3 should stay" "|3 d2 is deliberate" "|3 not d1" "|3 all but d2" "|3 d1-d3" "|3 d1 - d3" "|3 d1 to d3" "|3 d1..d3"
    "|3 d1…d3" "|3 d1?" "|3 d1 2" "|looks good to me" "|" "5|5 1, but fix d2" "5|5 3 d1, 6 d3" "5|5 1, 5 2")
  pick_answers < <(printf '%s\n' "${read[@]%=*}")
  assert_equal "$output" "$(printf '%s\n' "${read[@]##*=}")"
  pick_answers < <(printf '%s\n' "${unread[@]}")
  assert_equal "$(paste -d'|' <(printf '%s\n' "$output") <(printf '%s\n' "${unread[@]}") | grep -v '^? \[\]|')" ""
}
