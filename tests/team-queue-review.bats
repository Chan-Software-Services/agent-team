#!/usr/bin/env bats
# team queue review: the record of the last queue review, a queue-reviewed ledger event that
# team queue review --done appends, and the due line it gives team queue list --json (the
# queue-review-due finding) and team queue review: due once the weekly quota reset has passed with
# no review since it, else 7 days after the last review when no quota reading can be had.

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
  # list runs team-capacity and team-quota beside the launcher, so the test's own code checkout
  # has a stub in each place: no plan to read is no room and no failure.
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
  quota_failing
}

# The time <days> days ago, as a ledger line's ts: ago <days>
ago() {
  date -u -d "-$1 days" +%FT%TZ
}

# team-quota has no reading: it fails, as it does with no login or no network.
quota_failing() {
  stub_script team-quota <<'SH'
echo "no reading" >&2
exit 1
SH
}

# team-quota reads the seven-day window as resetting <days> days ago (a week after it, the next
# reset): quota_reset_ago <days>
quota_reset_ago() {
  printf '%s\n' "$(ago "$1")" >"$BATS_TEST_TMPDIR/resets-at"
  stub_script team-quota <<'SH'
printf '{"schema":"team-quota/1","windows":{"seven_day":{"resets_at":"%s"}}}\n' \
  "$(cat "$BATS_TEST_TMPDIR/resets-at")"
SH
}

# A queue-reviewed event logged by hand <days> days ago: reviewed_ago <days> [<hand-off>]
reviewed_ago() {
  jq -cn --arg ts "$(ago "$1")" --arg handoff "${2-}" \
    '{ts: $ts, task: "team", event: "queue-reviewed"} + (if $handoff == "" then {} else {handoff: $handoff} end)' \
    >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# list --json's findings that name the review, one compact line.
due_findings() {
  guard_sandbox && "$CODE_CHECKOUT/bin/team" queue list --json |
    jq -c '[.findings[] | select(.kind == "queue-review-due")]'
}

@test "a passed reset with no review since gives the due line, and --done takes it away" {
  quota_reset_ago 10
  run_bin -0 team queue list --json
  assert_equal "$(jq -c '[.findings[] | select(.kind == "queue-review-due") | .text] | length' <<<"$output")" 1
  assert_contains "$(jq -r '.findings[] | select(.kind == "queue-review-due") | .text' <<<"$output")" \
    "queue review due since "
  assert_contains "$(jq -r '.findings[] | select(.kind == "queue-review-due") | .text' <<<"$output")" \
    "run the queue-review skill"
  # It comes after queue-ready and queue, the findings team-sweep shows in that order.
  assert_equal "$(jq -r '[.findings[].kind] | last' <<<"$output")" "queue-review-due"
  run_bin -0 team queue review
  assert_contains "$output" "queue review due since "
  run_bin -0 team queue review --done
  assert_contains "$output" "queue review logged at "
  assert_equal "$(due_findings)" "[]"
  run_bin -0 team queue review
  assert_contains "$output" "queue review not due: last review "
}

@test "--done --handoff H7 logs the event with the hand-off, and prints it" {
  run_bin -0 team queue review --done --handoff H7
  assert_contains "$output" "queue review logged at "
  assert_contains "$output" ", hand-off H7"
  assert_equal "$(jq -c 'select(.event == "queue-reviewed") | del(.ts, .v, .prev)' "$TEAM_HOME/ledger.jsonl")" \
    '{"task":"team","event":"queue-reviewed","handoff":"H7"}'
}

@test "--done without a hand-off logs the event without one, twice when run twice" {
  run_bin -0 team queue review --done
  assert_contains "$output" "queue review logged at "
  [[ $output != *"hand-off"* ]]
  run_bin -0 team queue review --done
  assert_equal "$(jq -c 'select(.event == "queue-reviewed") | del(.ts, .v, .prev)' "$TEAM_HOME/ledger.jsonl")" \
    '{"task":"team","event":"queue-reviewed"}
{"task":"team","event":"queue-reviewed"}'
  # The latest of the two is the review the due rule reads.
  run_bin -0 --separate-stderr team queue review --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '.due | {due, last: (.last | del(.ts))}' <<<"$output")" '{"due":false,"last":{"handoff":null}}'
}

@test "a hand-off is H and its number, and --done takes no --json" {
  run_bin -2 team queue review --done --handoff 7
  assert_contains "$output" "--handoff takes a hand-off's id, H<n>"
  run_bin -2 team queue review --handoff H7
  run_bin -2 team queue review --done --json
  assert_equal "$(grep -c queue-reviewed "$TEAM_HOME/ledger.jsonl" || true)" 0
}

@test "a review since the reset is no due line, and one before it is due" {
  quota_reset_ago 10
  reviewed_ago 1 H3
  assert_equal "$(due_findings)" "[]"
  run_bin -0 team queue review --json
  assert_equal "$(jq -c '.due | {due, basis, handoff: .last.handoff}' <<<"$output")" \
    '{"due":false,"basis":"reset","handoff":"H3"}'
  : >"$TEAM_HOME/ledger.jsonl"
  reviewed_ago 5
  run_bin -0 team queue review --json
  assert_equal "$(jq -c '.due | {due, basis}' <<<"$output")" '{"due":true,"basis":"reset"}'
}

@test "a failing team-quota with no review gives no due line, never a failure" {
  assert_equal "$(due_findings)" "[]"
  run_bin -0 --separate-stderr team queue review
  assert_equal "$output" "queue review not due: no quota reading and no review yet"
  run_bin -0 team queue review --json
  assert_equal "$(jq -c '.due | {due, basis, last}' <<<"$output")" '{"due":false,"basis":null,"last":null}'
}

@test "with no quota reading it is due 7 days after the last review" {
  reviewed_ago 8
  run_bin -0 team queue list --json
  assert_contains "$(jq -r '.findings[] | select(.kind == "queue-review-due") | .text' <<<"$output")" \
    "no quota reading: 7 days after the last review at "
  run_bin -0 team queue review --json
  assert_equal "$(jq -c '.due | {due, basis}' <<<"$output")" '{"due":true,"basis":"weekly"}'
  # A review 2 days ago is not due.
  : >"$TEAM_HOME/ledger.jsonl"
  reviewed_ago 2
  assert_equal "$(due_findings)" "[]"
}

@test "list's help names the queue-review-due line" {
  run_bin -0 team queue list --help=full
  assert_contains "$output" "queue-review-due"
}
