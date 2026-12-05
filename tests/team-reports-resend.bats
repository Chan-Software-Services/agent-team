#!/usr/bin/env bats
# A report team mcp sends while no teamd serves the team home: team mcp sends it again under its id
# on its schedule, the test's teamd serve starts during the resends, and the report is recorded
# once, under the one id.

load helpers/common

setup() {
  sandbox
  export XDG_RUNTIME_DIR=$BATS_TEST_TMPDIR/run
  mkdir -p "$XDG_RUNTIME_DIR"
  WORKTREES=$BATS_TEST_TMPDIR/w
  plan_registry
  opened
  launched builder b0000001 proj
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

@test "a report sent while no teamd serves is sent again under its id and recorded once when teamd starts" {
  local requests=$BATS_TEST_TMPDIR/requests answer=$BATS_TEST_TMPDIR/answer mcp text id
  assert_equal "$(find "$XDG_RUNTIME_DIR" -name '*.sock')" ""
  {
    echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"bats","version":"1"}}}'
    echo '{"jsonrpc":"2.0","method":"notifications/initialized"}'
    echo '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"report","arguments":{"kind":"paused","fields":{"why":"waiting on the base to settle"}}}}'
  } >"$requests"
  as_launch b0000001 "$TEAM_CLI" mcp --task T7 --session T7-builder --resend-for 20 \
    <"$requests" >"$answer" 2>"$answer.err" 3>&- &
  mcp=$!
  # The first send finds no teamd and the next is a second later, then two seconds after that: two
  # seconds in, team mcp is between its second and third sends, still waiting on an answer.
  sleep 2
  kill -0 "$mcp"
  run -0 "$TEAM_CLI" status
  wait "$mcp"
  assert_equal "$(wc -l <"$answer")" 2
  text=$(sed -n 2p "$answer" | jq -r .result.content[0].text)
  [[ $text == 'recorded: '* ]] || {
    echo "team mcp answered $text; its stderr: $(cat "$answer.err")" >&2
    false
  }
  assert_equal "$(sed -n 2p "$answer" | jq -r .result.isError)" false
  assert_equal "$(jq -c 'select(.event == "paused") | [.cause, .reason]' "$TEAM_HOME/ledger.jsonl")" \
    '["worker","waiting on the base to settle"]'
  id=$(jq -r 'select(.event == "paused") | .report_id' "$TEAM_HOME/ledger.jsonl")
  assert_equal "$(ls "$TEAM_HOME/.scratch/reports/T7")" "$id.json
$id.verdict.json"
  assert_equal "$(jq -r .outcome "$TEAM_HOME/.scratch/reports/T7/$id.verdict.json")" recorded
}
