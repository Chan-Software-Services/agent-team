#!/usr/bin/env bats
# team findings look: whether a notes look, a task of the path notes-look, is due for a project that
# sets notes_look, from the held review notes, the looks the ledger holds and the weekly quota
# reset, and the notes-look-due finding it gives team queue list --json, which team-sweep passes on
# as the list gives it. crates/team-cli/src/notes_look.rs holds the due rule's cases. Its --list and
# --check are run here once, and crates/team-core/tests/notes_look.rs holds their cases.

load helpers/common

setup() {
  sandbox
  stub_reply claude '[]'
  mkdir -p "$TEAM_HOME/tasks"
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  project_of proj 'notes_look = true' >"$TEAM_HOME/projects.toml"
  project_of second 'notes_look = true' >>"$TEAM_HOME/projects.toml"
  project_of plain >>"$TEAM_HOME/projects.toml"
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  make_team_home >/dev/null
  # list runs team-capacity and team-quota beside the launcher, and findings look team-quota alone,
  # so the test's own code checkout has a stub in each place: no plan to read is no room and no
  # failure.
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

# A registry entry: project_of <name> [<line>...]
project_of() {
  printf '%s\n' "[$1]" "repo = \"owner/$1\"" "path = \"projects/$1\"" 'base = "main"' 'delivery = "direct-pr"' \
    'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []' \
    "${@:2}" "[$1.pool]" 'provider = "git"' "slots = [\"slots/$1/1\"]"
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

# Append one event to the ledger: look_event <task> <ts> <name> [<fields as JSON>]
look_event() {
  local more='{}'
  [[ -z ${4:-} ]] || more=$4
  jq -cn --arg task "$1" --arg ts "$2" --arg name "$3" --argjson more "$more" \
    '{ts: $ts, task: $task, event: $name} + $more' >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# Log a task opened on a path: look_opened <task> <ts> <project> <path>
look_opened() {
  look_event "$1" "$2" opened "$(jq -cn --arg project "$3" --arg path "$4" --arg task "$1" \
    '{project: $project, path: $path, type: "docs", title: "T", branch: "research/\($task)-x", base: "main",
      base_sha: ("0" * 40), worktree: "/w/\($task)"}')"
}

# Close a task: look_closed <task> <ts>
look_closed() {
  look_event "$1" "$2" closed "{\"worktree\":\"/w/$1\"}"
}

# A held note: <days> days ago the review of <task> left it in <project>'s review-notes proposal of
# that task, which teamd proposes here; <task> closed then, so a look may read it:
# look_held <project> <task> <days>
look_held() {
  local reviewed proposal=$1-${2,,}-review-notes
  reviewed=$(ago "$3")
  look_opened "$2" "$reviewed" "$1" feature
  printf 'The notes of %s.\n' "$2" >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose "$proposal" --kind review-notes --project "$1" --summary "the notes of $2" \
    --body "$BATS_TEST_TMPDIR/body.md"
  look_event "$2" "$reviewed" finding-recorded "$(jq -cn --arg finding "$2/$reviewed/1" --arg proposal "$proposal" \
    '{finding: $finding, proposal: $proposal, note: "change", design: false}')"
  look_closed "$2" "$reviewed"
}

# Stop the test's teamd and have no command start another: no_teamd
no_teamd() {
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  teamd_test_stop
}

# The findings of the list's answer that are a look's: due
due() {
  run_bin -0 --separate-stderr team queue list --json
  jq -c '[.findings[] | select(.kind == "notes-look-due")]' <<<"$output"
}

@test "a note older than the reset with no look is due, and the list's finding comes before the audit's" {
  quota_reset_ago 10
  look_held proj T1 12
  run_bin -0 --separate-stderr team queue list --json
  assert_equal "$(jq -c '[.findings[].kind] | .[-3:]' <<<"$output")" \
    '["notes-look-due","queue-audit-due","queue-review-due"]'
  local found
  found=$(due)
  assert_regex "$(jq -r '.[].text' <<<"$found")" \
    '^notes look due for proj since [0-9T:-]+Z: 1 notes wait: run the notes-look skill$'
  assert_equal "$(jq -c 'map(del(.text))' <<<"$found")" \
    '[{"task":null,"kind":"notes-look-due","session":"proj","name":null,"next":"run the notes-look skill"}]'
  run_bin -0 team findings look proj
  assert_regex "$output" '^notes look due since [0-9T:-]+Z: 1 notes wait \(no look yet\)$'
}

@test "team findings look says when no note waits, and when the next look comes for one of after the reset" {
  quota_reset_ago 1
  run_bin -0 team findings look proj
  assert_equal "$output" 'notes look not due: no note waits'
  look_held proj T1 0
  run_bin -0 team findings look proj
  assert_regex "$output" '^notes look not due: 1 notes wait, the oldest from [0-9T:-]+Z; the next look after the reset at [0-9T:-]+Z$'
  run -0 due
  assert_equal "$output" '[]'
}

@test "an open look is named, and a closed one is the last look of a due line only if it reported done" {
  quota_reset_ago 10
  look_held proj T1 12
  local before
  before=$(ago 13)
  look_opened T8 "$before" proj notes-look
  look_event T8 "$(ago 12)" "done" '{"role":"planner"}'
  look_closed T8 "$(ago 12)"
  run_bin -0 team findings look proj
  assert_regex "$output" "^notes look due since [0-9T:-]+Z: 1 notes wait \\(last look T8, opened $before\\)\$"
  local now
  now=$(ago 0)
  look_opened T9 "$now" proj notes-look
  run_bin -0 team findings look proj
  assert_equal "$output" "notes look open: T9, opened $now"
  run -0 due
  assert_equal "$output" '[]'
  look_closed T9 "$(ago 0)"
  run_bin -0 team findings look proj
  assert_regex "$output" "^notes look due since [0-9T:-]+Z: 1 notes wait \\(last look T8, opened $before\\)\$"
  run -0 due
  assert_equal "$(jq -c '[.[].session]' <<<"$output")" '["proj"]'
}

@test "each project that sets notes_look has a look of its own, and only the due one has a finding" {
  quota_reset_ago 10
  look_held proj T1 12
  look_held second T2 1
  run -0 due
  assert_equal "$(jq -c '[.[].session]' <<<"$output")" '["proj"]'
  run_bin -0 team findings look second
  assert_regex "$output" '^notes look not due: 1 notes wait'
}

@test "team findings look refuses a project that does not set notes_look, and one the registry does not hold, by name" {
  run_bin -1 team findings look plain
  assert_contains "$output" 'plain does not set notes_look'
  run_bin -1 team findings look nobody
  assert_contains "$output" 'nobody'
  project_of both 'notes_look = true' 'design_watch = true' >>"$TEAM_HOME/projects.toml"
  run_bin -1 team findings look both
  assert_contains "$output" 'both sets design_watch beside notes_look'
}

@test "team-sweep --json prints the look's finding as the list gives it" {
  quota_reset_ago 10
  # The sweep asks for the list only while the ledger holds a proposal, which a held note has.
  look_held proj T1 12
  run_bin -0 --separate-stderr team queue list --json
  local listed
  listed=$(jq -cS '.. | objects | select(.kind? == "notes-look-due")' <<<"$output")
  [[ -n $listed ]]
  run_bin -1 --separate-stderr team-sweep --json
  assert_equal "$(jq -cS '.. | objects | select(.kind? == "notes-look-due")' <<<"$output")" "$listed"
}

@test "the help names the finding, and findings look's exit codes" {
  run_bin -0 team queue list --help=full
  assert_contains "$output" 'notes-look-due'
  run_bin -0 team findings look --help=full
  assert_contains "$output" 'notes look open: T<n>, opened <ts>'
  assert_contains "$output" 'Exits 0; 1, without --check, for a project'
  assert_contains "$output" '75, without --check, when teamd does not answer'
  assert_contains "$output" '--check reads DIR alone, with no teamd'
  assert_contains "$output" 'finding, fate, cause, pattern, ground and reason'
}

@test "team findings look --list prints the notes a look reads, and --check reads its files with no teamd" {
  look_held proj T1 12
  run_bin -0 --separate-stderr team findings look proj --list
  local files=$BATS_TEST_TMPDIR/notes-look finding
  mkdir -p "$files/causes"
  printf '%s\n' "$output" >"$files/list.tsv"
  assert_contains "$output" '# project proj'
  assert_contains "$output" '# notes 1, shards 1'
  finding=$(grep -v '^#' "$files/list.tsv" | cut -f1)
  [[ $finding == T1/*/1 ]]
  printf '%s\tpatch\tdoc-line\t-\t-\tit still stands\n' "$finding" >"$files/rows.tsv"
  printf 'doc-line\tS\tsmall\t3\t-\tfix the line\n' >"$files/causes.tsv"
  printf 'Fix the line.\n' >"$files/causes/doc-line.md"

  # A builder, which may keep no finding, reads the list, checks the files and counts.
  refuses_workers "keeps no findings" "$REPO_ROOT/bin/team" findings triage "$finding" drop
  local call
  for call in 'look proj' 'look proj --list' "look proj --check $files" 'numbers proj --since 2026-10-01T00:00:00Z'; do
    # shellcheck disable=SC2086 # the words of one call
    AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run -0 as_launch c0000007 "$REPO_ROOT/bin/team" findings $call
  done

  no_teamd
  run_bin -0 --separate-stderr team findings look proj --check "$files"
  assert_equal "$output" "1 notes: 1 into 1 causes, 0 dropped
dropped: 0 gone, 0 no effect now, 0 repeats, 0 harmless wording
0 faults a user would hit that no reviewer had marked
search: none"
  : >"$files/rows.tsv"
  run_bin -1 --separate-stderr team findings look proj --check "$files"
  assert_contains "$output" "$finding: on the list, with no row"
  assert_contains "$output" "causes.tsv:1: no note's cause is doc-line"
}

@test "team findings look exits 75 when teamd does not answer" {
  no_teamd
  run_bin -75 --separate-stderr team findings look proj
  assert_equal "$output" ''
}
