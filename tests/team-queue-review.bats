#!/usr/bin/env bats
# team queue review: the record of the last queue review, a queue-reviewed ledger event that team
# queue review --done appends, and the due line it gives team queue list --json (the
# queue-review-due finding) and team queue review: due once the weekly quota reset has passed with
# no review since it, else 7 days after the last review when no quota reading can be had; the age of
# a proposal's waits line, which team queue list shows beside each wait; and the weekly Dependabot
# check's finding, due by the same rule, as team-sweep passes it on until team queue dependabot
# --done logs a dependabot-checked event.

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
printf '{"schema":"team-quota/1","windows":[{"name":"five_hour","resets_at":"2099-01-01T00:00:00Z"},{"name":"seven_day","resets_at":"%s"}]}\n' \
  "$(cat "$BATS_TEST_TMPDIR/resets-at")"
SH
}

# Log <id>, approved, proposed <days> days ago with the fields given:
# waits_proposal <days> <id> [<jq object of fields>]
waits_proposal() {
  queue_proposal "$(ago "$1")" "$2" "${3:-{\}}"
  queue_event "$(ago "$1")" team proposal-approved "$2" '{by: "import"}'
}

# list --json's waiting proposals, each as {proposal, days}, one compact line.
ages() {
  guard_sandbox && "$CODE_CHECKOUT/bin/team" queue list --json |
    jq -c '[.waiting[] | {proposal, days: .waits.days}]'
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
  assert_equal "$(jq -c 'select(.event == "queue-reviewed") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" \
    '{"task":"team","event":"queue-reviewed","handoff":"H7"}'
}

@test "--done without a hand-off logs the event without one, twice when run twice" {
  run_bin -0 team queue review --done
  assert_contains "$output" "queue review logged at "
  [[ $output != *"hand-off"* ]]
  run_bin -0 team queue review --done
  assert_equal "$(jq -c 'select(.event == "queue-reviewed") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" \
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
  assert_equal "$(head -n 1 <<<"$output")" "queue review not due: no quota reading and no review yet"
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

# Log <id> as proposed <days> days ago, approved the same day, with the fields given:
# approved_proposal <days> <id> [<jq object of fields>]
approved_proposal() {
  queue_proposal "$(ago "$1")" "$2" "${3:-{\}}"
  queue_event "$(ago "$1")" team proposal-approved "$2" '{by: "coordinator"}'
}

# team queue review's text, the stderr held apart: review_text
review_text() {
  run_bin -0 --separate-stderr team queue review
}

@test "an open task that does not build by merging is moved to --after as closed" {
  approved_proposal 1 g-research '{waits: "T8 done"}'
  opened_task T8 research
  review_text
  assert_equal "$stderr" ""
  assert_contains "$output" "T8 open; move to --after: T8 closed"
}

@test "each waiting proposal is under the hint its wait earns, in the text and in --json" {
  approved_proposal 1 a-ready '{waits: "step 7a"}'
  queue_proposal "$(ago 1)" b-daniel
  approved_proposal 1 c-daniel '{waits: "Daniel'"'"'s word"}'
  approved_proposal 1 d-team '{waits: "the vendor'"'"'s reply"}'
  approved_proposal 5 gone-one
  queue_event "$(ago 1)" team proposal-dropped gone-one '{reason: "a test'"'"'s"}'
  approved_proposal 1 e-stale '{waits: "gone-one"}'
  approved_proposal 1 f-open '{waits: "T7 merged"}'
  opened_task T7
  review_text
  assert_equal "$stderr" ""
  assert_contains "$output" "## Ready now
- a-ready (proj, approved, priority 1, S): "
  assert_contains "$output" "step 7a landed"
  assert_contains "$output" "## Waits on Daniel
- b-daniel (proj, proposed, priority 1, S)"
  assert_contains "$output" "- c-daniel (proj, approved, priority 1, S): "
  assert_contains "$output" "Daniel named"
  assert_contains "$output" "## Waits on the team
- d-team (proj, approved, priority 1, S): "
  assert_contains "$output" "- f-open (proj, approved, priority 1, S): "
  assert_contains "$output" "T7 open; move to --after: T7 merged"
  assert_contains "$output" "## Stale
- e-stale (proj, approved, priority 1, S): "
  assert_contains "$output" "gone-one dropped"
  assert_equal "$(tail -n 1 <<<"$output")" "1 ready now, 2 on Daniel, 2 on the team, 1 stale; 0 clocks within 8 days"
  run_bin -0 team queue review --json
  assert_equal "$(jq -c '[.items[] | [.proposal, .hint]] | sort' <<<"$output")" \
    '[["a-ready","ready"],["b-daniel","daniel"],["c-daniel","daniel"],["d-team","team"],["e-stale","stale"],["f-open","team"]]'
  assert_equal "$(jq -c '.counts' <<<"$output")" '{"ready":1,"daniel":2,"team":2,"stale":1,"clocks":0}'
}

@test "a proposal's clock 3 days out is listed, one 20 days out is not" {
  queue_proposal "$(ago 27)" a-soon
  queue_proposal "$(ago 10)" b-later
  review_text
  assert_contains "$output" "## Clocks
- a-soon: proposed, expires "
  assert_contains "$output" " unless approved"
  [[ $output != *"- b-later: proposed, expires"* ]]
  assert_equal "$(tail -n 1 <<<"$output")" "0 ready now, 2 on Daniel, 0 on the team, 0 stale; 1 clocks within 8 days"
  run_bin -0 team queue review --json
  assert_equal "$(jq -c '[.clocks[] | {proposal, kind, pending}]' <<<"$output")" \
    '[{"proposal":"a-soon","kind":"proposal","pending":null}]'
  assert_equal "$(jq -c '.counts.clocks' <<<"$output")" 1
}

@test "--json holds the schema, the due line, each item's fields and the counts" {
  approved_proposal 1 a-ready '{waits: "step 7a"}'
  quota_reset_ago 10
  run_bin -0 team queue review --json
  assert_equal "$(jq -c 'keys' <<<"$output")" '["clocks","counts","due","items","schema"]'
  assert_equal "$(jq -r '.schema' <<<"$output")" "team-queue-review/1"
  assert_equal "$(jq -c '.due | keys' <<<"$output")" '["basis","due","last","next","reset","says","since"]'
  assert_equal "$(jq -c '.items[0] | keys' <<<"$output")" \
    '["after","hint","kind","named","priority","project","proposal","reasons","size","state","waits"]'
  assert_equal "$(jq -c '.items[0] | {proposal, kind, state, project, priority, size, hint, named}' <<<"$output")" \
    '{"proposal":"a-ready","kind":"work","state":"approved","project":"proj","priority":1,"size":"S","hint":"ready","named":[{"text":"step 7a","kind":"step","state":"landed"}]}'
  assert_equal "$(jq -c '.counts' <<<"$output")" '{"ready":1,"daniel":0,"team":0,"stale":0,"clocks":0}'
  assert_contains "$(jq -r '.due.says' <<<"$output")" "queue review due since "
  local says
  says=$(jq -r '.due.says' <<<"$output")
  run_bin -0 team queue review
  assert_equal "$(head -n 1 <<<"$output")" "$says"
}

@test "with teamd down, review and review --json exit 75" {
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  teamd_test_stop
  run_bin -75 --separate-stderr team queue review
  assert_equal "$output" ""
  run_bin -75 --separate-stderr team queue review --json
  assert_equal "$output" ""
}

@test "a waits line's age is from the event that last set it, never another field's change" {
  waits_proposal 20 a-kept '{waits: "Daniel'"'"'s word"}'
  waits_proposal 20 b-changed '{waits: "the vendor'"'"'s reply"}'
  # Another field of a-kept changes later, and b-changed's waits is set again.
  queue_event "$(ago 3)" team proposal-amended a-kept '{summary: "the kept one, reworded"}'
  queue_event "$(ago 3)" team proposal-amended b-changed '{waits: "the vendor'"'"'s second reply"}'
  assert_equal "$(ages)" '[{"proposal":"a-kept","days":20},{"proposal":"b-changed","days":3}]'
  # The text shows each age beside its wait, before the conditions not met.
  opened_task T7
  waits_proposal 2 d-both '{waits: "the vendor'"'"'s reply", after: ["T7 merged"]}'
  waits_proposal 0 e-today '{waits: "Daniel'"'"'s word"}'
  run_bin -0 --separate-stderr team queue list
  assert_equal "$stderr" ""
  assert_contains "$output" "- a-kept (proj, priority 1, S): the kept one, reworded; waits for Daniel's word (20 days)"
  assert_contains "$output" "- d-both (proj, priority 1, S): the d-both; waits for the vendor's reply (2 days), T7 merged"
  assert_contains "$output" "- e-today (proj, priority 1, S): the e-today; waits for Daniel's word (under a day)"
  # --json gives waits as {text, since, days}, and null for a proposal that waits on nothing.
  waits_proposal 1 f-ready
  run_bin -0 team queue list --json
  assert_equal "$(jq -c '.waiting[] | select(.proposal == "a-kept") | .waits | {text, days, since: (.since | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))}' <<<"$output")" \
    '{"text":"Daniel'"'"'s word","days":20,"since":true}'
  assert_equal "$(jq -c '.ready[] | {proposal, waits}' <<<"$output")" '{"proposal":"f-ready","waits":null}'
}

@test "the view never shows a wait's age, so it does not change from day to day" {
  waits_proposal 20 a-old '{waits: "Daniel'"'"'s word"}'
  # teamd writes the view after a proposal event on the machine that holds the lease.
  "$REPO_ROOT/bin/team" lease take >/dev/null
  run_bin -0 team queue amend a-old --size M
  # teamd writes it after the answer, so the test waits up to 10 seconds for the line.
  local line="- a-old (proj, priority 1, M): the a-old; waits for Daniel's word"
  for _ in {1..100}; do
    [[ $(cat "$TEAM_HOME/tasks/queue.md" 2>/dev/null) != *"$line"* ]] || break
    pause 0.1
  done
  assert_contains "$(cat "$TEAM_HOME/tasks/queue.md")" "$line"
  [[ $(cat "$TEAM_HOME/tasks/queue.md") != *"days)"* ]]
}

@test "a passed reset puts dependabot-due in team-sweep's report until team queue dependabot --done" {
  stub_reply claude '[]'
  quota_reset_ago 10
  # The sweep asks for the list only while the ledger holds a proposal.
  waits_proposal 1 a-item
  run_bin -1 --separate-stderr team-sweep --json
  local found
  found=$(jq -c '.. | objects | select(.kind? == "dependabot-due")' <<<"$output")
  assert_contains "$(jq -r .text <<<"$found")" "dependabot check due since "
  assert_contains "$(jq -r .text <<<"$found")" "run the dependabot skill"
  assert_equal "$(jq -r .next <<<"$found")" "run the dependabot skill"
  run_bin -0 team queue dependabot --done
  assert_contains "$output" "dependabot check logged at "
  run_bin -1 --separate-stderr team-sweep --json
  # The review is still due, so the sweep still reports, without the check.
  assert_equal "$(jq -c '[.. | objects | .kind? | select(. == "queue-review-due" or . == "dependabot-due")]' <<<"$output")" \
    '["queue-review-due"]'
  run_bin -0 --separate-stderr team queue dependabot
  assert_contains "$output" "dependabot check not due: last check "
  assert_equal "$(jq -r 'select(.event == "dependabot-checked") | .task' "$TEAM_HOME/ledger.jsonl")" team
}
