#!/usr/bin/env bats
# team queue audit: whether a queue audit, a task of the path queue-audit, is due, from the
# audits the ledger holds and the weekly quota reset, and the queue-audit-due finding it gives
# team queue list --json, which team-sweep passes on as the list gives it; the list of every item
# an audit reads, with its verdicts of the audit before; and the check of the rows it leaves.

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
  # list runs team-capacity and team-quota beside the launcher, and audit team-quota alone, so the
  # test's own code checkout has a stub in each place: no plan to read is no room and no failure.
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
# $ts; its worktree is $WORKTREE where that is set: audit_ago <days> <task> [<jq filter>]
audit_ago() {
  jq -cn --arg ts "$(ago "$1")" --arg task "$2" --arg worktree "${WORKTREE:-/w/$2}" '
    {ts: $ts, task: $task, event: "opened", project: "proj", path: "queue-audit", type: "docs", title: "Queue audit",
     branch: "research/\($task)-x", base: "main", base_sha: "0000000000000000000000000000000000000000",
     worktree: $worktree}, '"${3:-empty}" >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# The lines of an audit after its opening: its planner's done, an ask to Daniel, their answer, and
# its close.
PLANNER_DONE='{ts: $ts, task: $task, event: "done", role: "planner"}'
ASKED='{ts: $ts, task: $task, event: "asked", id: "\($task)-q", text: "Which?"}'
ANSWERED='{ts: $ts, task: $task, event: "answered", id: "\($task)-q", answer: "The first."}'
CLOSED='{ts: $ts, task: $task, event: "closed", worktree: "/w/\($task)"}'

# Propose an item of the project proj, its body its own name: propose <id> [<option>...]
propose() {
  printf 'The body of %s.\n' "$1" >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 --separate-stderr team queue propose "$1" --project proj --summary "the summary of $1" \
    --body "$BATS_TEST_TMPDIR/body.md" "${@:2}"
}

# Write the rows an audit left, each argument a row, its columns parted by "|":
# rows <file> <row>...
rows() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "${@:2}" | tr '|' '\t' >"$1"
}

# A column of the list in $output, as <item>=<value> words: column <name>
column() {
  awk -F '\t' -v name="$1" '
    $1 == "# columns" { for (i = 2; i <= NF; i++) if ($i == name) at = i - 1; next }
    /^#/ { next }
    { printf "%s%s=%s", sep, $1, $at; sep = " " }' <<<"$output"
}

# Stop teamd, and have team run with none to start: no_teamd
no_teamd() {
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  teamd_test_stop
}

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
  no_teamd
  run_bin -75 --separate-stderr team queue audit
  assert_equal "$output" ""
}

@test "--list prints every item of the queue whatever its readiness, and writes nothing" {
  propose e-ready --kind review-notes
  run_bin -0 team queue approve e-ready --by coordinator --reason "fit to build"
  propose d-taken
  propose c-carrier --takes d-taken
  propose b-opened --kind review-notes
  run_bin -0 team queue approve b-opened --by coordinator --reason "fit to build"
  audit_ago 1 T7
  run_bin -0 team queue take T7 b-opened
  propose a-dated --after 2099-01-01
  local hash
  hash=$(jq -r 'select(.proposal == "a-dated") | .body' "$TEAM_HOME/ledger.jsonl")
  rm "$TEAM_HOME/proposals/$hash.md"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")

  run_bin -0 --separate-stderr team queue audit --list
  assert_regex "${lines[0]}" '^# queue audit list [0-9T:-]+Z$'
  assert_equal "${lines[1]}" '# earlier audit none'
  assert_equal "${lines[2]}" '# items 5, shards 1'
  assert_equal "${lines[3]}" "$(printf '# columns\titem\tshard\tproject\treadiness\tstate\tkind\tpriority\tsize\topened\ttakes\tmoved\twaits\tbody\tbefore\tsummary')"
  assert_equal "$(column readiness | tr ' ' '\n' | sort | paste -sd ' ')" \
    'a-dated=unranked b-opened=opened c-carrier=waiting d-taken=taken e-ready=ready'
  assert_equal "$(column opened | tr ' ' '\n' | sort | paste -sd ' ')" \
    'a-dated=- b-opened=T7 c-carrier=- d-taken=- e-ready=-'
  assert_contains "$(column takes)" 'c-carrier=d-taken'
  assert_equal "$(column before | tr ' ' '\n' | cut -d= -f2 | sort -u)" '-'
  assert_contains "$output" 'the summary of e-ready'
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "--list takes each item's earlier verdict from the archive of the last closed audit" {
  audit_ago 12 T6 "$PLANNER_DONE, $CLOSED"
  audit_ago 5 T7 "$PLANNER_DONE, $CLOSED"
  local archived=$TEAM_HOME/tasks/T7/scratch/queue-audit/rows.tsv
  rows "$TEAM_HOME/tasks/T6/scratch/queue-audit/rows.tsv" 'a-item|OK|-|T6|-'
  rows "$archived" 'a-item|FIX|coordinator|T6|mend its text' 'gone-item|DONE|daniel|T6|drop it'
  propose a-item
  propose b-item

  run_bin -0 --separate-stderr team queue audit --list
  assert_regex "${lines[1]}" '^# earlier audit T7, opened [0-9T:-]+Z$'
  assert_equal "$(column before)" 'a-item=FIX b-item=-'

  rows "$archived" 'a-item|WRONG|coordinator|T6|mend its text'
  run_bin -0 --separate-stderr team queue audit --list
  assert_regex "${lines[1]}" '^# earlier audit T7, opened [0-9T:-]+Z, its rows not read: line 1: no verdict is `WRONG`$'
  assert_equal "$(column before)" 'a-item=- b-item=-'

  rm "$archived"
  run_bin -0 --separate-stderr team queue audit --list
  assert_regex "${lines[1]}" '^# earlier audit T7, opened [0-9T:-]+Z, its rows not read: .*rows\.tsv: No such file'
  assert_equal "$(column before)" 'a-item=- b-item=-'
}

@test "--list takes them from the worktree of a newer audit that still waits on Daniel" {
  audit_ago 12 T6 "$PLANNER_DONE, $CLOSED"
  rows "$TEAM_HOME/tasks/T6/scratch/queue-audit/rows.tsv" 'a-item|OK|-|T6|-'
  WORKTREE=$BATS_TEST_TMPDIR/tree audit_ago 5 T7 "$PLANNER_DONE, $ASKED"
  rows "$BATS_TEST_TMPDIR/tree/.scratch/task/queue-audit/rows.tsv" 'a-item|MET|daniel|T6|ask for it'
  propose a-item

  run_bin -0 --separate-stderr team queue audit --list
  assert_regex "${lines[1]}" '^# earlier audit T7, opened [0-9T:-]+Z$'
  assert_equal "$(column before)" 'a-item=MET'

  rm -r "${BATS_TEST_TMPDIR:?}/tree"
  run_bin -0 --separate-stderr team queue audit --list
  assert_regex "${lines[1]}" '^# earlier audit T7, opened [0-9T:-]+Z, its rows not read: '
  assert_equal "$(column before)" 'a-item=-'
}

@test "--list made again by an audit whose planner is done compares it with the one before, not itself" {
  audit_ago 12 T6 "$PLANNER_DONE, $CLOSED"
  rows "$TEAM_HOME/tasks/T6/scratch/queue-audit/rows.tsv" 'a-item|OK|-|T6|-'
  WORKTREE=$BATS_TEST_TMPDIR/tree audit_ago 5 T7 "$PLANNER_DONE"
  rows "$BATS_TEST_TMPDIR/tree/.scratch/task/queue-audit/rows.tsv" 'a-item|MET|daniel|T6|ask for it'
  propose a-item

  run_bin -0 --separate-stderr team queue audit --list
  assert_regex "${lines[1]}" '^# earlier audit T6, opened [0-9T:-]+Z$'
  assert_equal "$(column before)" 'a-item=OK'
}

@test "--list compares with an older audit that Daniel has answered and that is not closed yet" {
  audit_ago 12 T5 "$PLANNER_DONE, $CLOSED"
  rows "$TEAM_HOME/tasks/T5/scratch/queue-audit/rows.tsv" 'a-item|OK|-|T5|-'
  WORKTREE=$BATS_TEST_TMPDIR/tree audit_ago 5 T6 "$PLANNER_DONE, $ASKED, $ANSWERED"
  rows "$BATS_TEST_TMPDIR/tree/.scratch/task/queue-audit/rows.tsv" 'a-item|MET|daniel|T5|ask for it'
  audit_ago 1 T7
  propose a-item

  run_bin -0 --separate-stderr team queue audit --list
  assert_regex "${lines[1]}" '^# earlier audit T6, opened [0-9T:-]+Z$'
  assert_equal "$(column before)" 'a-item=MET'
}

@test "--check judges the rows against the list with no teamd and no team home" {
  propose a-item
  propose b-item
  propose c-item
  local list=$BATS_TEST_TMPDIR/list.tsv rows=$BATS_TEST_TMPDIR/rows.tsv
  run_bin -0 --separate-stderr team queue audit --list
  printf '%s\n' "$output" >"$list"
  no_teamd

  rows "$rows" 'a-item|OK|-|bin/team:12|-' 'b-item|FIX|coordinator|PR 12|mend its text' \
    'c-item|UNREAD|-|its body is gone|-'
  run_bin -0 --separate-stderr team queue audit --check "$rows" --against "$list"
  assert_equal "$output" '3 items: 1 OK, 1 FIX, 1 not read
1 faults, with no earlier audit to compare with
1 for the coordinator, 0 for Daniel
not read: c-item: its body is gone'

  # bin/team asks for a team home before it runs team, which needs none here.
  local checked=$output
  run -0 --separate-stderr env -u TEAM_HOME HOME="$BATS_TEST_TMPDIR/no-home" \
    "$TEAM_CLI_FOR_TESTS" queue audit --check "$rows" --against "$list"
  assert_equal "$output" "$checked"

  rows "$rows" 'a-item|OK|-|it looks fine|-' 'b-item|DONE|coordinator|PR 12|drop it'
  run_bin -1 --separate-stderr team queue audit --check "$rows" --against "$list"
  assert_equal "$output" 'line 1: the evidence names nothing a reader can check
line 2: DONE takes the who `daniel`, not `coordinator`
c-item: on the list, with no row'

  run_bin -1 --separate-stderr team queue audit --check "$rows" --against "$rows"
  assert_contains "$stderr" "$rows: line 1 is not the one"
  run_bin -1 --separate-stderr team queue audit --check "$rows.none" --against "$list"
  assert_contains "$stderr" "cannot read $rows.none"
}

@test "the forms of the audit exclude each other, and --help names all three" {
  run_bin -2 team queue audit --list --check rows.tsv --against list.tsv
  run_bin -2 team queue audit --list --against list.tsv
  run_bin -2 team queue audit --check rows.tsv
  run_bin -2 team queue audit --against list.tsv
  run_bin -0 team queue audit --help=full
  local said
  for said in '--list' '--check <ROWS>' '--against <LIST>' OK FIX MET DONE MOOT STALLED DUP NEVER UNREAD \
    'item, shard, project, readiness, state' 'item, verdict, who, evidence, action' '80000 bytes' 'left over' 'Exits 0'; do
    assert_contains "$output" "$said"
  done
}
