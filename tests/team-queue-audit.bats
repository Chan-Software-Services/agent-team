#!/usr/bin/env bats
# team queue audit: whether a queue audit, a task of the path queue-audit, is due, from the
# audits the ledger holds and the weekly quota reset, and the queue-audit-due finding it gives
# team queue list --json, which team-sweep passes on as the list gives it.

load helpers/common

setup() {
  sandbox
  stub_reply claude '[]'
  mkdir -p "$TEAM_HOME/tasks"
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  printf '%s\n' '[proj]' 'repo = "owner/proj"' 'path = "projects/proj"' 'base = "main"' 'delivery = "direct-pr"' \
    'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []' \
    '[proj.pool]' 'provider = "git"' 'slots = ["slots/proj/1"]' >"$TEAM_HOME/projects.toml"
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  make_team_home >/dev/null
  # list and audit run team-capacity and team-quota beside the launcher, so the test's own code
  # checkout has a stub in each place: no plan to read is no room and no failure.
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  cp -R "$REPO_ROOT/settings" "$CODE_CHECKOUT/"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-capacity"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-quota"
  stub_script team-capacity <<'SH'
echo "no plan here" >&2
exit 1
SH
  stub_script team-quota <<'SH'
echo "no reading" >&2
exit 1
SH
}

# The time <days> days ago, as a ledger line's ts: ago <days>
ago() {
  date -u -d "-$1 days" +%FT%TZ
}

# team-quota reads the seven-day window as resetting <days> days ago (a week after it, the next
# reset): quota_reset_ago <days>
quota_reset_ago() {
  printf '%s\n' "$(ago "$1")" >"$BATS_TEST_TMPDIR/resets-at"
  stub_script team-quota <<'SH'
printf '{"schema":"team-quota/1","windows":[{"name":"five_hour","resets_at":"2099-01-01T00:00:00Z"},{"name":"seven_day","resets_at":"%s"}]}\n' \
  "$(cat "$BATS_TEST_TMPDIR/resets-at")"
SH
}

# Log an audit opened <days> days ago, then the lines the filter gives for it, each of $task and
# $ts: audit_ago <days> <task> [<jq filter>]
audit_ago() {
  jq -cn --arg ts "$(ago "$1")" --arg task "$2" '
    {ts: $ts, task: $task, event: "opened", project: "proj", path: "queue-audit", type: "docs", title: "Queue audit",
     branch: "research/\($task)-x", base: "main", base_sha: "0000000000000000000000000000000000000000",
     worktree: "/w/\($task)"}, '"${3:-empty}" >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# The lines of an audit that ended: its planner's done, where one is wanted, and its close.
PLANNER_DONE='{ts: $ts, task: $task, event: "done", role: "planner"}'
CLOSED='{ts: $ts, task: $task, event: "closed", worktree: "/w/\($task)"}'

@test "a passed reset with no audit gives the due line, and the finding just before the review's" {
  quota_reset_ago 10
  run_bin -0 --separate-stderr team queue audit
  local line=$output
  assert_regex "$line" '^queue audit due since [0-9TZ:-]+ \(the week.s reset; last audit none\)$'
  run_bin -0 --separate-stderr team queue list --json
  assert_equal "$(jq -c '[.findings[].kind] | .[-2:]' <<<"$output")" '["queue-audit-due","queue-review-due"]'
  assert_equal "$(jq -c '.findings[] | select(.kind == "queue-audit-due")' <<<"$output")" \
    "$(jq -cn --arg line "$line" '{task: null, kind: "queue-audit-due", session: null, name: null,
      next: "run the queue-audit skill", text: "\($line): run the queue-audit skill"}')"
}

@test "with no quota reading and no audit yet it is not due, and the list has no finding" {
  run_bin -0 --separate-stderr team queue audit
  assert_equal "$output" "queue audit not due: no quota reading and no audit yet"
  run_bin -0 --separate-stderr team queue list --json
  assert_equal "$(jq -c '[.findings[] | select(.kind == "queue-audit-due")]' <<<"$output")" "[]"
}

@test "an open audit is named, and one closed before its planner reported done does not count" {
  quota_reset_ago 3
  audit_ago 9 T2 "$PLANNER_DONE, $CLOSED"
  audit_ago 2 T3 "$CLOSED"
  run_bin -0 --separate-stderr team queue audit
  assert_regex "$output" '^queue audit due since [0-9TZ:-]+ \(the week.s reset; last audit T2 opened [0-9TZ:-]+\)$'
  audit_ago 1 T4
  run_bin -0 --separate-stderr team queue audit
  assert_regex "$output" '^queue audit open: T4, opened [0-9TZ:-]+$'
}

@test "team-sweep --json prints the finding as the list gives it" {
  quota_reset_ago 10
  # The sweep asks for the list only while the ledger holds a proposal.
  printf 'Do the work.\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose a-item --project proj --priority 1 --summary "an item" --size S --body "$BATS_TEST_TMPDIR/body.md"
  run_bin -0 --separate-stderr team queue list --json
  local listed
  listed=$(jq -cS '.findings[] | select(.kind == "queue-audit-due")' <<<"$output")
  assert_contains "$listed" "queue audit due since "
  run_bin -1 --separate-stderr team-sweep --json
  assert_equal "$(jq -cS '.. | objects | select(.kind? == "queue-audit-due")' <<<"$output")" "$listed"
}

@test "the help names the finding and says the audit writes nothing" {
  run_bin -0 team queue list --help=full
  assert_contains "$output" "queue-audit-due"
  run_bin -0 team queue audit --help=full
  assert_contains "$output" "It writes nothing."
}

@test "with teamd down, audit exits 75" {
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  teamd_test_stop
  run_bin -75 --separate-stderr team queue audit
  assert_equal "$output" ""
}
