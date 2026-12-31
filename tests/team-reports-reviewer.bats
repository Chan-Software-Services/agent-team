#!/usr/bin/env bats
# The reviewer's verdict, the gate, the plain done and an ops session's done, end to end: team mcp
# sends each report over the test's teamd serve's socket, which takes it as its sender's launch's
# and appends its events, and each kind's events, pending review and refusals are the fixture's.
# A fixture with no_brief_record: true is sent with the reviewer's brief record set aside.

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
  jq -cn --arg head "$HEAD_SHA" '{template: "reviewer-review", values: {head: $head}, outside_scope: ["src/a.rs"]}' >"$TEAM_HOME/tasks/T7/brief-review.json"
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

# A fixture's sender, the session of its role's launch: session_of <role>
session_of() {
  case $1 in
    ops) echo o0000001 ;;
    reviewer) echo r0000001 ;;
    *) echo b0000001 ;;
  esac
}

# Sends one report as the launch of <role> through team mcp on stdin, the test's teamd serve
# running, and leaves team mcp's answer to the tools/call in ANSWER, the report's id in id and its
# record as team report show --json answers it in VERDICT, both empty for a refused report
# (mcp_report): send <role> <arguments JSON>
send() {
  mcp_report T7 "$(session_of "$1")" "T7-$1" "$2"
}

@test "each verdict, gate and done report appends the fixture's events and pends its review, or gives its refusals" {
  local fixture name arguments role before expected pending id
  for fixture in "$FIXTURES"/*.json; do
    name=$(basename "$fixture" .json)
    arguments=$(jq -c '{kind, fields}' "$fixture")
    role=$(jq -r '.role // "builder"' "$fixture")
    before=$(cat "$TEAM_HOME/ledger.jsonl")
    if jq -e '.no_brief_record' "$fixture" >/dev/null; then
      mv "$TEAM_HOME/tasks/T7/brief-review.json" "$BATS_TEST_TMPDIR/brief-review.json"
    fi
    send "$role" "$arguments"
    if jq -e 'has("refused")' "$fixture" >/dev/null; then
      assert_equal "$name: $id $VERDICT" "$name:  "
      assert_equal "$name: $ANSWER" "$name: $(jq -c --arg text "refused: $(jq -r '.refused | join("; ")' "$fixture")" \
        '{jsonrpc: "2.0", id: 2, result: {content: [{type: "text", text: $text}], isError: true}}' <<<null)"
      assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
    else
      expected=$(jq -cS .events "$fixture")
      pending=$(jq -cS .pending "$fixture")
      assert_equal "$name: $(jq -c '[.id, .kind, .session]' <<<"$VERDICT") $(jq -cS '[.events[] | del(.report_id, .report_kind, .report_session)]' <<<"$VERDICT") $(jq -cS .pending <<<"$VERDICT")" \
        "$name: $(jq -cn --arg id "$id" --arg kind "$(jq -r .kind "$fixture")" --arg session "$(session_of "$role")" '[$id, $kind, $session]') $expected $pending"
      assert_equal "$name: $(jq -cSs '[(map([.report_id, .report_kind, .report_session]) | unique), map(del(.ts, .v, .writer, .prev, .report_id, .report_kind, .report_session))]' <(tail -n +"$(($(wc -l <<<"$before") + 1))" "$TEAM_HOME/ledger.jsonl"))" \
        "$name: $(jq -cS --arg id "$id" --arg kind "$(jq -r .kind "$fixture")" --arg session "$(session_of "$role")" '[[[$id, $kind, $session]], .events]' "$fixture")"
    fi
    if [[ -e $BATS_TEST_TMPDIR/brief-review.json ]]; then
      mv "$BATS_TEST_TMPDIR/brief-review.json" "$TEAM_HOME/tasks/T7/brief-review.json"
    fi
  done
}

@test "a resumed reviewer's pass confirms a path that the brief it was resumed on lists" {
  local id confirmed='[{"path":"src/a.rs","reason":"The rule lives here."}]'
  make_team_home >/dev/null
  jq -cn '{template: "resume", values: {role: "reviewer", brief: "tasks/T7/brief-review.md"}}' \
    >"$TEAM_HOME/tasks/T7/brief-resume-reviewer.json"
  jq -cn '{template: "resume-crash", values: {role: "reviewer", brief: "brief-resume-reviewer"}}' \
    >"$TEAM_HOME/tasks/T7/brief-resume-reviewer-2.json"
  launched reviewer r0000001 review brief-resume-reviewer-2
  send reviewer "$(jq -c --arg head "$HEAD_SHA" --argjson confirmed "$confirmed" \
    '{kind, fields: (.fields | .target = $head | .confirmed = $confirmed)}' "$FIXTURES/confirmed.json")"
  assert_equal "$(jq -c '.pending[0].confirmed' <<<"$VERDICT") $ANSWER" "$confirmed $ANSWER"
}

@test "a verdict that sends findings back names --sent-back in its next step, and an ops done logs its length and never its text" {
  local id
  make_team_home >/dev/null
  send reviewer "$(jq -c '{kind, fields}' "$FIXTURES/findings.json")"
  assert_equal "$(jq -r .id <<<"$VERDICT")" "$id"
  assert_equal "$(jq -r .next <<<"$VERDICT")" "team-next T7 --report $id --sent-back <the numbers you send back, or none>"
  assert_equal "$(jq -c '[.pending[0].sent_back, (.pending | length)]' <<<"$VERDICT")" '[null,1]'
  assert_equal "$(grep -c '"event":"review"' "$TEAM_HOME/ledger.jsonl")" 0
  send ops '{"kind":"done","fields":{"report":"customer 4411: refund"}}'
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '[.event, .role, .report_chars, has("report")]')" '["done","ops",21,false]'
  assert_equal "$(grep -rl 'customer 4411' "$TEAM_HOME")" ""
  run -0 bash -c 'source "$1/bin/lib/team.sh" && NET_ERR=$(team_mktemp) && commit_records "chore: the records"' _ "$REPO_ROOT"
  assert_equal "$(git -C "${TEAM_HOME:?}" log --oneline -1 --format=%s)" "chore: the records"
  assert_equal "$(grep -rl --exclude-dir=.git 'customer 4411' "$TEAM_HOME")" ""
  assert_equal "$(git -C "${TEAM_HOME:?}" log -p --all | grep -c 'customer 4411')" 0
}
