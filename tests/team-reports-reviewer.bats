#!/usr/bin/env bats
# The reviewer's verdict, the gate, the plain done and an ops session's done, end to end: team mcp
# writes each report into the session's outbox, the test's teamd serve appends its events and writes
# its verdict, and each kind's events and refusals are the ones team-log --from-message gives the
# message line the report stands for, a verdict's review read from the verdict's pending. A fixture
# with no_brief_record: true is sent with the reviewer's brief record set aside.

load helpers/common

setup() {
  sandbox
  export XDG_RUNTIME_DIR=$BATS_TEST_TMPDIR/run
  mkdir -p "$XDG_RUNTIME_DIR"
  FIXTURES=$REPO_ROOT/tests/fixtures/reports/reviewer
  WORKTREES=$BATS_TEST_TMPDIR/w
  HEAD_SHA=0123456789abcdef0123456789abcdef01234567
  plan_registry
  opened
  launched builder b0000001 proj
  launched ops o0000001 ops
  launched reviewer r0000001 review brief-review
  mkdir -p "$TEAM_HOME/tasks/T7"
  jq -cn --arg head "$HEAD_SHA" '{template: "reviewer-review", values: {head: $head}}' >"$TEAM_HOME/tasks/T7/brief-review.json"
}

teardown() {
  teamd_test_stop
}

# The registry, with one project, proj, whose agent-review no App posts.
plan_registry() {
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[proj]
repo = "owner/proj"
path = "projects/proj"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
pool = { provider = "git", slots = ["slots/proj/1"] }
TOML
}

# T7 opened in proj, as team-open logs it.
opened() {
  mkdir -p "$WORKTREES/proj"
  jq -cn --arg w "$WORKTREES/proj" \
    '{ts: (now | todate), task: "T7", event: "opened", project: "proj", path: "feature", type: "feat", title: "X",
      branch: "feat/T7-x", base: "dev", base_sha: "0123456", worktree: $w}' >>"$TEAM_HOME/ledger.jsonl"
}

# A launch of T7 in a worktree of its own under WORKTREES, as team-worker logs it, reading <brief>
# when one is given: launched <role> <session> <worktree name> [<brief>]
launched() {
  mkdir -p "$WORKTREES/$3"
  jq -cn --arg role "$1" --arg session "$2" --arg w "$WORKTREES/$3" --arg brief "${4:-}" \
    '{ts: (now | todate), task: "T7", event: "launch", role: $role, session: $session, worktree: $w,
      toolkits: [], project: "proj", branch: "feat/T7-x", machine: "m"}
      + if $brief == "" then {} else {brief: $brief} end' >>"$TEAM_HOME/ledger.jsonl"
}

# A fixture's sender, the launch of its role: worktree_of <role>, session_of <role>
worktree_of() {
  case $1 in
    ops) echo ops ;;
    reviewer) echo review ;;
    *) echo proj ;;
  esac
}
session_of() {
  case $1 in
    ops) echo o0000001 ;;
    reviewer) echo r0000001 ;;
    *) echo b0000001 ;;
  esac
}
outbox() {
  echo "$WORKTREES/$(worktree_of "$1")/.scratch/task/outbox"
}

# Sends one report as the launch of <role> through team mcp on stdin, the test's teamd serve
# running, and leaves team mcp's answer to the tools/call in ANSWER and the verdict in VERDICT:
# send <role> <arguments JSON>
send() {
  local role=$1 arguments=$2 box
  box=$(outbox "$role")
  "$TEAM_CLI" status >/dev/null
  run -0 --separate-stderr env CLAUDE_CODE_SESSION_ID="$(session_of "$role")-0000-4000-8000-000000000000" \
    "$TEAM_CLI" mcp --task T7 --session "T7-$role" --outbox "$box" < <(
      echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"bats","version":"1"}}}'
      echo '{"jsonrpc":"2.0","method":"notifications/initialized"}'
      jq -cn --argjson arguments "$arguments" '{jsonrpc: "2.0", id: 2, method: "tools/call", params: {name: "report", arguments: $arguments}}'
    )
  assert_equal "${#lines[@]}" 2
  ANSWER=${lines[1]}
  VERDICT=$(cat "$box"/*.verdict.json)
}

# The message line a report of these kinds stands for: message <arguments JSON>
message() {
  jq -r '.fields as $f
    | def list($key): if $f | has($key) then " \($key)=\($f[$key] | if length == 0 then "none" else map(tostring) | join(",") end)" else "" end;
    "T7 DONE " + if .kind == "verdict" then
      "\($f.verdict) \($f.target) findings=\($f.findings | to_entries | map("\(.key):\(.value)") | join(","))"
        + list("change") + list("before") + list("design") + list("guarded") + list("widening")
        + if $f.memory then " memory=\($f.memory)" else "" end
    elif .kind == "gate" then "gate \($f.pairs | to_entries | map("\(.key)=\(.value)") | join(" "))"
    else $f.report end' <<<"$1"
}

@test "each verdict, gate and done report gives the events and pending review team-log gives its message line, and each of its refusals" {
  local fixture name arguments role line before expected pending
  for fixture in "$FIXTURES"/*.json; do
    name=$(basename "$fixture" .json)
    arguments=$(jq -c '{kind, fields}' "$fixture")
    role=$(jq -r '.role // "builder"' "$fixture")
    line=$(message "$arguments")
    before=$(cat "$TEAM_HOME/ledger.jsonl")
    if jq -e '.no_brief_record' "$fixture" >/dev/null; then
      mv "$TEAM_HOME/tasks/T7/brief-review.json" "$BATS_TEST_TMPDIR/brief-review.json"
    fi
    if jq -e 'has("refused")' "$fixture" >/dev/null; then
      run_bin -1 team-log T7 --from-message "$line" --from "$(session_of "$role")" --print
      send "$role" "$arguments"
      assert_equal "$name: $(jq -c '[.outcome, .events, .pending, .problems]' <<<"$VERDICT")" \
        "$name: $(jq -c '["refused", [], [], .refused]' "$fixture")"
      assert_equal "$name: $ANSWER" "$name: $(jq -c --arg text "refused: $(jq -r '.refused | join("; ")' "$fixture")" \
        '{jsonrpc: "2.0", id: 2, result: {content: [{type: "text", text: $text}], isError: true}}' <<<null)"
      assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
    else
      run_bin -0 team-log T7 --from-message "$line" --from "$(session_of "$role")" --print
      expected=$(jq -cS 'select(.event != "review") | del(.ts, .v, .prev)' <<<"$output" | jq -cs .)
      pending=$(jq -cS 'select(.event == "review") | del(.ts, .v, .prev)' <<<"$output" | jq -cs .)
      send "$role" "$arguments"
      assert_equal "$name: $(jq -c .outcome <<<"$VERDICT") $(jq -cS '[.events[] | del(.ts, .v, .prev, .report_id)]' <<<"$VERDICT") $(jq -cS .pending <<<"$VERDICT")" \
        "$name: \"recorded\" $expected $pending"
      assert_equal "$name: $(jq -cS 'del(.ts, .v, .prev, .report_id)' <(tail -n +"$(($(wc -l <<<"$before") + 1))" "$TEAM_HOME/ledger.jsonl") | jq -cs .)" \
        "$name: $expected"
    fi
    rm "$(outbox "$role")"/*.json
    if [[ -e $BATS_TEST_TMPDIR/brief-review.json ]]; then
      mv "$BATS_TEST_TMPDIR/brief-review.json" "$TEAM_HOME/tasks/T7/brief-review.json"
    fi
  done
}

@test "a verdict that sends findings back names --sent-back in its next step, and an ops done logs its length and never its text" {
  local box id
  send reviewer "$(jq -c '{kind, fields}' "$FIXTURES/findings.json")"
  id=$(jq -r .id <<<"$VERDICT")
  assert_equal "$(jq -r .next <<<"$VERDICT")" "team-next T7 --report $id --sent-back <the numbers you send back, or none>"
  assert_equal "$(jq -c '[.pending[0].sent_back, (.pending | length)]' <<<"$VERDICT")" '[null,1]'
  assert_equal "$(grep -c '"event":"review"' "$TEAM_HOME/ledger.jsonl")" 0
  box=$(outbox ops)
  send ops '{"kind":"done","fields":{"report":"customer 4411: refund"}}'
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '[.event, .role, .report_chars, has("report")]')" '["done","ops",21,false]'
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl" "$box"/*.verdict.json | grep -c 'customer 4411')" 0
}
