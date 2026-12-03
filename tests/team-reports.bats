#!/usr/bin/env bats
# A session's report, end to end: team mcp writes it into the session's outbox, the test's teamd
# serve appends its events and writes its verdict, and each simple kind's events and refusals are the
# ones team-log --from-message gives the message line the report stands for.

load helpers/common

setup() {
  sandbox
  export XDG_RUNTIME_DIR=$BATS_TEST_TMPDIR/run
  mkdir -p "$XDG_RUNTIME_DIR"
  FIXTURES=$REPO_ROOT/tests/fixtures/reports/simple
  WORKTREES=$BATS_TEST_TMPDIR/w
  plan_registry
  opened
  launched builder b0000001 proj
  launched ops o0000001 ops
}

teardown() {
  teamd_test_stop
}

# The registry, with one project, proj.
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

# A launch of T7 in a worktree of its own under WORKTREES, as team-worker logs it:
# launched <role> <session> <worktree name>
launched() {
  mkdir -p "$WORKTREES/$3"
  jq -cn --arg role "$1" --arg session "$2" --arg w "$WORKTREES/$3" \
    '{ts: (now | todate), task: "T7", event: "launch", role: $role, session: $session, worktree: $w,
      toolkits: [], project: "proj", branch: "feat/T7-x", machine: "m"}' >>"$TEAM_HOME/ledger.jsonl"
}

# The outbox of the launch of <role>: outbox <role>
outbox() {
  if [[ $1 == ops ]]; then echo "$WORKTREES/ops/.scratch/task/outbox"; else echo "$WORKTREES/proj/.scratch/task/outbox"; fi
}

# The 8 hex of the launch of <role>: session_of <role>
session_of() {
  if [[ $1 == ops ]]; then echo o0000001; else echo b0000001; fi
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

# The message line a report of a simple kind stands for: message <arguments JSON>
message() {
  jq -r '.fields as $f | "T7 " + {
      question: "QUESTION \($f.text)",
      blocked: "BLOCKED \($f.what) \($f.why)",
      "allowed-way": "BLOCKED \($f.what) \($f.why); took its allowed way\(if $f.way then ": \($f.way)" else "" end)",
      "need-toolkit": "NEED toolkit \($f.name)",
      paused: "PAUSED \($f.why)",
      failed: "FAILED \($f.why)",
      injection: "INJECTION \($f.where) \($f.what)"
    }[.kind]' <<<"$1"
}

@test "each simple kind's report gives the events team-log gives its message line, and each of its refusals" {
  local fixture name arguments role line before expected
  for fixture in "$FIXTURES"/*.json; do
    name=$(basename "$fixture" .json)
    arguments=$(jq -c '{kind, fields}' "$fixture")
    role=$(jq -r '.role // "builder"' "$fixture")
    line=$(message "$arguments")
    before=$(cat "$TEAM_HOME/ledger.jsonl")
    if jq -e 'has("refused")' "$fixture" >/dev/null; then
      run_bin -1 team-log T7 --from-message "$line" --from "$(session_of "$role")" --print
      send "$role" "$arguments"
      assert_equal "$name: $(jq -c '[.outcome, .events, .problems]' <<<"$VERDICT")" \
        "$name: $(jq -c '["refused", [], .refused]' "$fixture")"
      assert_equal "$name: $ANSWER" "$name: $(jq -c --arg text "refused: $(jq -r '.refused | join("; ")' "$fixture")" \
        '{jsonrpc: "2.0", id: 2, result: {content: [{type: "text", text: $text}], isError: true}}' <<<null)"
      assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
    else
      run_bin -0 team-log T7 --from-message "$line" --from "$(session_of "$role")" --print
      expected=$(jq -cS 'del(.ts, .v, .prev)' <<<"$output" | jq -cs .)
      send "$role" "$arguments"
      assert_equal "$name: $(jq -c .outcome <<<"$VERDICT") $(jq -cS '[.events[] | del(.ts, .v, .prev, .report_id)]' <<<"$VERDICT")" \
        "$name: \"recorded\" $expected"
      assert_equal "$name: $(jq -cS 'del(.ts, .v, .prev, .report_id)' <(tail -n +"$(($(wc -l <<<"$before") + 1))" "$TEAM_HOME/ledger.jsonl") | jq -cs .)" \
        "$name: $expected"
    fi
    rm "$(outbox "$role")"/*.json
  done
}

@test "a report sent through team mcp lands in the ledger keyed by its id, and its verdict reads recorded" {
  local id box
  box=$(outbox builder)
  send builder '{"kind":"failed","fields":{"why":"the toolchain will not install"}}'
  id=$(jq -r .id <<<"$VERDICT")
  assert_equal "$(jq -r .result.content[0].text <<<"$ANSWER")" \
    'recorded: {"task":"T7","event":"failed","reason":"the toolchain will not install"}'
  assert_equal "$(jq -r .result.isError <<<"$ANSWER")" false
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -cS --arg id "$id" 'del(.ts, .v, .prev) | .report_id == $id, del(.report_id)')" \
    'true
{"event":"failed","reason":"the toolchain will not install","task":"T7"}'
  assert_equal "$(jq -c '[.outcome, .pending, .problems, .next]' <<<"$VERDICT")" \
    "[\"recorded\",[],[],\"team-next T7 --report $id\"]"
  assert_equal "$(jq -cS '{id, task, session, session_id, kind, fields}' "$box/$id.json")" \
    "{\"fields\":{\"why\":\"the toolchain will not install\"},\"id\":\"$id\",\"kind\":\"failed\",\"session\":\"T7-builder\",\"session_id\":\"b0000001-0000-4000-8000-000000000000\",\"task\":\"T7\"}"
  "$TEAM_CLI" status >/dev/null
  run -0 "$TEAM_CLI" report show T7 "$id" --json
  assert_equal "$(jq -c '[.report.id, .verdict.outcome]' <<<"$output")" "[\"$id\",\"recorded\"]"
}
