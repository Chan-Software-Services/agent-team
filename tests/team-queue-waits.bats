#!/usr/bin/env bats
# A proposal's waits line and its age: from the ledger event that last set it, a
# proposal-proposed or a proposal-amended naming waits, shown by team queue list beside each wait
# and never in tasks/queue.md; and team queue waits, the count of the waits older than N days
# with their proposals.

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
  # list runs team-capacity beside the launcher, so the test's own code checkout has a stub in its
  # place; its plan and costs cannot be read, which is no room and no failure.
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  cp -R "$REPO_ROOT/settings" "$CODE_CHECKOUT/"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-capacity"
  stub_script team-capacity <<'SH'
echo "no plan here" >&2
exit 1
SH
}

# The time <days> days ago, as a ledger line's ts: ago <days>
ago() {
  date -u -d "-$1 days" +%FT%TZ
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

@test "waits counts the waits older than N days with their proposals, never one with only after or an opened one" {
  opened_task T5
  waits_proposal 30 a-old '{waits: "Daniel'"'"'s word"}'
  waits_proposal 30 b-after '{after: ["T7 merged"]}'
  waits_proposal 30 c-opened '{waits: "the vendor'"'"'s reply"}'
  queue_event "$(ago 29)" T5 proposal-opened c-opened
  waits_proposal 30 d-older '{waits: "the vendor'"'"'s reply"}'
  queue_event "$(ago 12)" team proposal-amended a-old '{waits: "Daniel'"'"'s word on the price"}'
  waits_proposal 2 e-new '{waits: "the outside event"}'
  run_bin -0 --separate-stderr team queue waits
  assert_equal "$stderr" ""
  assert_equal "$output" "2 waits older than 7 days
- d-older: 30 days: the vendor's reply
- a-old: 12 days: Daniel's word on the price"
  run_bin -0 team queue waits --older 1
  assert_equal "$output" "3 waits older than 1 day
- d-older: 30 days: the vendor's reply
- a-old: 12 days: Daniel's word on the price
- e-new: 2 days: the outside event"
  run_bin -0 team queue waits --older 20
  assert_equal "$output" "1 wait older than 20 days
- d-older: 30 days: the vendor's reply"
  run_bin -0 team queue waits --json
  assert_equal "$(jq -c '{schema, days, count, says, waits: [.waits[] | {proposal, waits, days}]}' <<<"$output")" \
    '{"schema":"team-queue-waits/2","days":7,"count":2,"says":"2 waits older than 7 days","waits":[{"proposal":"d-older","waits":"the vendor'"'"'s reply","days":30},{"proposal":"a-old","waits":"Daniel'"'"'s word on the price","days":12}]}'
  # None older is the count's line alone; so is a queue with nothing in it.
  run_bin -0 team queue waits --older 40
  assert_equal "$output" "0 waits older than 40 days"
  for id in a-old d-older e-new; do
    queue_event "$(ago 0)" team proposal-dropped "$id" '{reason: "a test'"'"'s"}'
  done
  run_bin -0 team queue waits
  assert_equal "$output" "0 waits older than 7 days"
}

@test "waits runs in an assistant session as for the coordinator, writing nothing" {
  waits_proposal 20 a-old '{waits: "Daniel'"'"'s word"}'
  assistant_reads 0 team queue waits
  assert_equal "${lines[0]}" "1 wait older than 7 days"
  assistant_reads 0 team queue waits --older 3 --json
  assert_equal "$(jq -r .says <<<"$output")" "1 wait older than 3 days"
}

@test "waits refuses a malformed command line" {
  run_bin -2 team queue waits --older
  run_bin -2 team queue waits --older x
  run_bin -2 team queue waits --older -1
  run_bin -2 team queue waits --older 3 --older 4
  run_bin -2 team queue waits --json --json
  run_bin -2 team queue waits extra
}
