#!/usr/bin/env bats
# A session's report, end to end: team mcp sends it over the test's teamd serve's socket, which takes
# it as its sender's launch's, appends its events and keeps it beside its verdict under the team
# home, and each simple kind's events and refusals are the fixture's: its events, or its refused
# problems.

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

# The 8 hex of the launch of <role>: session_of <role>
session_of() {
  if [[ $1 == ops ]]; then echo o0000001; else echo b0000001; fi
}

# Sends one report as the launch of <role> through team mcp on stdin, the test's teamd serve
# running, and leaves team mcp's answer to the tools/call in ANSWER, the report's id in id and its
# record as team report show --json answers it in VERDICT, both empty for a refused report
# (mcp_report): send <role> <arguments JSON>
send() {
  mcp_report T7 "$(session_of "$1")" "T7-$1" "$2"
}

@test "each simple kind's report appends the fixture's events, or gives its refusals" {
  local fixture name arguments role before expected id
  for fixture in "$FIXTURES"/*.json; do
    name=$(basename "$fixture" .json)
    arguments=$(jq -c '{kind, fields}' "$fixture")
    role=$(jq -r '.role // "builder"' "$fixture")
    before=$(cat "$TEAM_HOME/ledger.jsonl")
    send "$role" "$arguments"
    if jq -e 'has("refused")' "$fixture" >/dev/null; then
      assert_equal "$name: $id $VERDICT" "$name:  "
      assert_equal "$name: $ANSWER" "$name: $(jq -c --arg text "refused: $(jq -r '.refused | join("; ")' "$fixture")" \
        '{jsonrpc: "2.0", id: 2, result: {content: [{type: "text", text: $text}], isError: true}}' <<<null)"
      assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
    else
      expected=$(jq -cS .events "$fixture")
      assert_equal "$name: $(jq -c '[.id, .kind, .session]' <<<"$VERDICT") $(jq -cS '[.events[] | del(.report_id, .report_kind, .report_session)]' <<<"$VERDICT")" \
        "$name: $(jq -cn --arg id "$id" --arg kind "$(jq -r .kind "$fixture")" --arg session "$(session_of "$role")" '[$id, $kind, $session]') $expected"
      assert_equal "$name: $(jq -cS --arg kind "$(jq -r .kind "$fixture")" --arg session "$(session_of "$role")" 'select(.report_kind == $kind and .report_session == $session) | del(.ts, .v, .prev, .report_id, .report_kind, .report_session)' <(tail -n +"$(($(wc -l <<<"$before") + 1))" "$TEAM_HOME/ledger.jsonl") | jq -cs .)" \
        "$name: $expected"
    fi
  done
}

@test "a report sent through team mcp lands in the ledger keyed by its id with its kind and session, and team report show reads it back from there" {
  local id
  send builder '{"kind":"failed","fields":{"why":"the toolchain will not install"}}'
  assert_equal "$(jq -r .id <<<"$VERDICT")" "$id"
  assert_equal "$(jq -r .result.content[0].text <<<"$ANSWER")" \
    'recorded: {"task":"T7","event":"failed","reason":"the toolchain will not install"}'
  assert_equal "$(jq -r .result.isError <<<"$ANSWER")" false
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -cS --arg id "$id" 'del(.ts, .v, .prev) | .report_id == $id, del(.report_id)')" \
    'true
{"event":"failed","reason":"the toolchain will not install","report_kind":"failed","report_session":"b0000001","task":"T7"}'
  assert_equal "$(jq -c '[.task, .kind, .session, .name, .pending, .target, .next]' <<<"$VERDICT")" \
    "[\"T7\",\"failed\",\"b0000001\",\"T7-builder\",[],null,\"team-next T7 --report $id\"]"
  assert_equal "$(jq -cS '{id, task, session, session_id, kind, fields}' "$TEAM_HOME/.scratch/reports/T7/$id.json")" \
    "{\"fields\":{\"why\":\"the toolchain will not install\"},\"id\":\"$id\",\"kind\":\"failed\",\"session\":\"T7-builder\",\"session_id\":\"b0000001-0000-4000-8000-000000000000\",\"task\":\"T7\"}"
  run -0 "$TEAM_CLI" report show T7 "$id"
  assert_equal "$(grep -Ev '^(at|event): ' <<<"$output")" "report:   $id
task:     T7
session:  T7-builder, session b0000001
kind:     failed
next:     team-next T7 --report $id"
}
