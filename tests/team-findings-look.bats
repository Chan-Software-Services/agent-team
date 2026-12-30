#!/usr/bin/env bats
# team findings look: whether a notes look, a task of the path notes-look, is due for a project that
# sets notes_look, from the held review notes, the looks the ledger holds and the weekly quota
# reset, and the notes-look-due finding it gives team queue list --json, which team-sweep passes on
# as the list gives it. crates/team-cli/src/notes_look.rs holds the due rule's cases. Its --list and
# --check are run here once, and --apply end to end; crates/team-core/tests/notes_look.rs holds
# their cases, and crates/teamd/tests/findings.rs stops an apply between two of its calls.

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

# Record the notes of <task>'s review <days> days ago: look_noted <task> <days> <change notes as
# JSON> <user notes as JSON> <findings file line>...
look_noted() {
  local reviewed
  reviewed=$(ago "$2")
  look_opened "$1" "$reviewed" proj feature
  look_event "$1" "$reviewed" review "$(jq -cn --argjson change "$3" --argjson user "$4" \
    '{verdict: "pass", head: ("a" * 40), change: $change, user: $user}')"
  printf '%s\n' "${@:5}" >"$BATS_TEST_TMPDIR/review-$1.md"
  run_bin -0 team findings record "$1" proj "$reviewed" "$BATS_TEST_TMPDIR/review-$1.md"
}

# A look, task T9, of eight notes of three reviews, one kind of fault in each of the three, its
# list and checked files in $look_dir: two causes, one search and three drops. T3's first phase has
# merged and it is still open
look_of_eight() {
  look_noted T1 12 '[1,2,3]' '[]' \
    '1. **note**, scope `change`: the first swallows an error.' \
    '2. **note**, scope `change`: the doc line is wrong.' '   Its second line.' \
    '3. **note**, scope `change`: the wording is odd.'
  look_noted T2 11 '[1,2,3]' '[]' \
    '1. **note**, scope `change`: the second swallows an error.' \
    '2. **note**, scope `change`: a reply is lost.' \
    '3. **note**, scope `change`: a line that is gone.'
  look_noted T3 10 '[1,2]' '[]' \
    '1. **note**, scope `change`: the third swallows an error.' \
    '2. **note**, scope `change`: the doc line, said again.'
  look_closed T1 "$(ago 9)"
  look_closed T2 "$(ago 9)"
  look_event T3 "$(ago 9)" merged \
    '{"pr": 3, "merge": "1", "head": "2", "by": "daniel", "phases_left": [2]}'
  look_opened T9 "$(ago 1)" proj notes-look

  look_dir=$BATS_TEST_TMPDIR/notes-look
  mkdir -p "$look_dir/causes"
  run_bin -0 --separate-stderr team findings look proj --list
  printf '%s\n' "$output" >"$look_dir/list.tsv"
  {
    row T1 1 patch search-silent-error silent-error - 'it still stands'
    row T1 2 patch doc-line - - 'it still stands'
    row T1 3 drop - - harmless 'docs/a.md:3 misleads nobody'
    row T2 1 patch search-silent-error silent-error - 'it still stands'
    row T2 2 patch lost-reply - user 'a user loses the reply'
    row T2 3 drop - - gone 'src/a.rs:4 has no such line'
    row T3 1 patch search-silent-error silent-error - 'it still stands'
    row T3 2 drop - - repeat "it says what $(note_of T1 2) says"
  } >"$look_dir/rows.tsv"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    search-silent-error M feature 3 - 'search the whole code for silent errors' \
    doc-line S small 3 - 'fix the doc line' \
    lost-reply S bug 2 'T3 phase 2 merged' 'keep the reply' >"$look_dir/causes.tsv"
  printf 'Search for every silent error.\n' >"$look_dir/causes/search-silent-error.md"
  printf 'Fix the doc line.\n' >"$look_dir/causes/doc-line.md"
  printf 'Keep the reply.\n' >"$look_dir/causes/lost-reply.md"
}

# The id of note <number> of <task>'s review, from the list: note_of <task> <number>
note_of() {
  grep -v '^#' "${look_dir:?}/list.tsv" | cut -f1 | grep "^$1/.*/$2\$"
}

# One line of rows.tsv: row <task> <number> <fate> <cause> <pattern> <ground> <reason>
row() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(note_of "$1" "$2")" "${@:3}"
}

# Each note's id, fate and pattern, as teamd lists them
fates() {
  run_bin -0 --separate-stderr team findings list --json
  jq -r '.findings[] | [.finding, .fate // "-", .proposal // "-", .pattern // "-"] | @tsv' <<<"$output"
}

# The queue's answer for the proposals the apply made
applied() {
  run_bin -0 --separate-stderr team queue list --json
  jq -c '[(.ready + .waiting + .opened + .unranked)[] | select(.proposal | test("-t9$"))] | sort_by(.proposal)' <<<"$output"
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
  assert_contains "$output" 'Exits 0; 1, with neither --check nor --apply, for a project'
  assert_contains "$output" '1 with --apply for a note or a proposal left, a taken id'
  assert_contains "$output" '75, without --check, when teamd does not answer'
  assert_contains "$output" 'Without --apply, writes nothing'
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

@test "findings look --apply makes each cause an approved proposal and gives each note its fate, and a second run writes nothing" {
  look_of_eight
  run_bin -0 --separate-stderr team findings look proj --apply "$look_dir" --task T9
  local printed=$output
  assert_equal "$printed" "8 notes: 5 into 3 causes, 3 dropped
dropped: 1 gone, 0 no effect now, 1 repeats, 1 harmless wording
1 faults a user would hit that no reviewer had marked
search: silent-error (T1, T2, T3)
## Dropped
$(note_of T1 3) (harmless): **note**, scope \`change\`: the wording is odd.: docs/a.md:3 misleads nobody
$(note_of T2 3) (gone): **note**, scope \`change\`: a line that is gone.: src/a.rs:4 has no such line
$(note_of T3 2) (repeat): **note**, scope \`change\`: the doc line, said again.: it says what $(note_of T1 2) says"

  local made
  made=$(applied)
  assert_equal "$(jq -r '.[] | [.proposal, .kind, .state, .size, .path, .priority, (.from | sort | join(" "))] | @tsv' <<<"$made")" \
    "$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      proj-notes-doc-line-t9 work approved S small 3 'T1 T9' \
      proj-notes-lost-reply-t9 work approved S bug 2 'T2 T9' \
      proj-search-silent-error-t9 work approved M feature 3 'T1 T2 T3 T9')"
  # A cause waits for its row's after and nothing else: T3's and T9's being open holds none.
  assert_equal "$(jq -c '[.[] | [.readiness, [.after[].condition]]]' <<<"$made")" \
    '[["ready",[]],["waiting",["T3 phase 2 merged"]],["ready",[]]]'
  local bodies=() hash
  for hash in $(jq -r '.[].body' <<<"$made"); do
    bodies+=("$(<"$TEAM_HOME/proposals/$hash.md")")
  done
  assert_contains "${bodies[0]}" "Fix the doc line.

## Notes

### $(note_of T1 2)

- Note 2 (change): **note**, scope \`change\`: the doc line is wrong.
       Its second line."
  assert_contains "${bodies[1]}" "Keep the reply.

## Notes

### $(note_of T2 2)

- Note 2 (change): **note**, scope \`change\`: a reply is lost."
  assert_contains "${bodies[2]}" 'Search for every silent error.'
  local task said
  for task in T1:first T2:second T3:third; do
    said="the ${task#*:} swallows an error."
    assert_contains "${bodies[2]}" "### $(note_of "${task%:*}" 1)

- Note 1 (change): **note**, scope \`change\`: $said"
  done

  assert_equal "$(fates)" "$(printf '%s\t%s\t%s\t%s\n' \
    "$(note_of T1 1)" patch proj-search-silent-error-t9 silent-error \
    "$(note_of T1 2)" patch proj-notes-doc-line-t9 - \
    "$(note_of T1 3)" drop proj-t1-review-notes - \
    "$(note_of T2 1)" patch proj-search-silent-error-t9 silent-error \
    "$(note_of T2 2)" patch proj-notes-lost-reply-t9 - \
    "$(note_of T2 3)" drop proj-t2-review-notes - \
    "$(note_of T3 1)" patch proj-search-silent-error-t9 silent-error \
    "$(note_of T3 2)" drop proj-t3-review-notes -)"

  # A project whose key was turned off since applies as before.
  { project_of proj && project_of second 'notes_look = true' && project_of plain; } >"$TEAM_HOME/projects.toml"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/applied.jsonl"
  run_bin -0 --separate-stderr team findings look proj --apply "$look_dir" --task T9
  assert_equal "$output" "$printed"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/applied.jsonl"
}

@test "findings look --apply writes nothing for a bad file, a taken id, an unknown task or a worker" {
  look_of_eight
  printf 'Someone else.\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose proj-notes-doc-line-t9 --kind work --project proj --summary 'not the look' \
    --size S --path small --body "$BATS_TEST_TMPDIR/body.md"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before.jsonl"

  run_bin -1 --separate-stderr team findings look proj --apply "$look_dir" --task T9
  assert_contains "$output$stderr" 'proj-notes-doc-line-t9'
  run_bin -1 --separate-stderr team findings look proj --apply "$look_dir" --task T77
  assert_contains "$output$stderr" 'T77'
  refuses_workers "keeps no findings" "$REPO_ROOT/bin/team" findings look proj --apply "$look_dir" --task T9
  cp "$look_dir/rows.tsv" "$BATS_TEST_TMPDIR/rows.tsv"
  grep -v "^$(note_of T2 3)" "$BATS_TEST_TMPDIR/rows.tsv" >"$look_dir/rows.tsv"
  run_bin -1 --separate-stderr team findings look proj --apply "$look_dir" --task T9
  assert_contains "$output" "$(note_of T2 3): on the list, with no row"

  assert_equal "$(grep -v '"session":"' "$TEAM_HOME/ledger.jsonl")" "$(grep -v '"session":"' "$BATS_TEST_TMPDIR/before.jsonl")"
}

@test "findings look --apply names a note that expired or got another fate, does the rest and exits 1" {
  look_of_eight
  run_bin -0 team findings triage "$(note_of T1 2)" drop
  look_event T2 "$(ago 0)" finding-expired "$(jq -cn --arg finding "$(note_of T2 2)" '{finding: $finding}')"
  look_noted T5 3 '[1]' '[]' '1. **note**, scope `change`: recorded after the list.'
  look_closed T5 "$(ago 2)"

  run_bin -1 --separate-stderr team findings look proj --apply "$look_dir" --task T9
  assert_contains "$output" "left: $(note_of T1 2): drop proj-t1-review-notes"
  assert_contains "$output" "left: $(note_of T2 2): expired"
  # The repeat of the note left stays pending, for a hand to triage.
  assert_contains "$output" "left: $(note_of T3 2): pending"
  assert_contains "$output" '## Dropped'
  # A cause with no note remaining is not proposed.
  assert_equal "$(applied | jq -c '[.[] | [.proposal, .state]]')" '[["proj-search-silent-error-t9","approved"]]'
  local after
  after=$(fates)
  assert_contains "$after" "$(printf '%s\t-\tproj-t3-review-notes' "$(note_of T3 2)")"
  assert_regex "$after" $'T5/[^\t]*/1\t-\tproj-t5-review-notes'
  run_bin -0 team findings triage "$(note_of T3 2)" drop
}

@test "team findings look exits 75 when teamd does not answer" {
  no_teamd
  run_bin -75 --separate-stderr team findings look proj
  assert_equal "$output" ''
}
