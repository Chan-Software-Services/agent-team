#!/usr/bin/env bats
# team lease: one machine holds the team, through compare-and-swap commits on the lease branch of
# the team home's origin, which each machine's teamd serve writes. Two machines share one bare
# origin: home-pc is the sandbox's own HOME and team home, laptop is built by make_machine.

load helpers/common

# What --accept-ledger asks on the terminal: typed's <expect> for one.
ACCEPT_PROMPT="Type its line count to accept it as the team's record: "

setup() {
  sandbox
  origin=$(make_team_home home-pc)
  make_machine laptop
}

# start_teamd: start the teamd serve of this machine's team home (on_machine says which) when none
# answers, as team-for-tests does, with the test's stubs on its PATH: the fence teamd runs lists and
# stops sessions with claude and disables the heartbeat with systemctl.
start_teamd() {
  (
    # shellcheck source=tests/helpers/teamd-start.bash
    source "$REPO_ROOT/tests/helpers/teamd-start.bash"
    teamd_test_start "${TEAMD_FOR_TESTS:?}"
  )
}

# team_lease [<run option>...] <word>...: run team lease on this machine after start_teamd, with
# bats's run and its options.
team_lease() {
  local opts=()
  while [[ $1 == -* ]]; do opts+=("$1"); shift; done
  start_teamd
  run "${opts[@]}" "${TEAM_CLI_FOR_TESTS:?}" lease "$@"
}

# The same, run in the background with its output to <file>: lease_to <file> <word>...
lease_to() {
  start_teamd
  "${TEAM_CLI_FOR_TESTS:?}" lease "${@:2}" >"$1" 2>&1
}

# team_lease on a terminal that types <line> once it shows <expect> (typed):
# typed_lease <expect> <line> [<run option>...] <word>...
typed_lease() {
  local step=("$1" "$2") opts=()
  shift 2
  while [[ $1 == -* ]]; do opts+=("$1"); shift; done
  start_teamd
  run "${opts[@]}" typed "${step[@]}" -- "${TEAM_CLI_FOR_TESTS:?}" lease "$@"
}

# Steal the lease on machine <name> from its holder <holder>, typing the holder's name on the
# steal's terminal as Daniel would: steal_on <name> <holder>
steal_on() {
  on_machine "$1" typed_lease "$STEAL_PROMPT" "$2" -0 take --steal
}

# typed_lease for a steal that accepts the ledger: types <name> at the steal's prompt, then <count>
# at the acceptance's: typed_both <name> <count> [<run option>...]
typed_both() {
  local steps=("$STEAL_PROMPT" "$1" "$ACCEPT_PROMPT" "$2")
  shift 2
  start_teamd
  run "$@" typed "${steps[@]}" -- "${TEAM_CLI_FOR_TESTS:?}" lease take --steal --accept-ledger
}

# home-pc holds the lease, anchored at two ledger lines that laptop, whose one line is another,
# never pulled: no plain take or steal of laptop's passes the anchor.
lose_home_pc() {
  team_lease -0 take
  printf '%s\n' '{"a": 1}' '{"b": 2}' >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -q -am "test: two ledger lines"
  team_lease -0 anchor --commit "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  laptop_ledger=$BATS_TEST_TMPDIR/machines/laptop/team/ledger.jsonl
  echo '{"c": 3}' >"$laptop_ledger"
}

# What the team home <dir> shows a user: its branch, HEAD, raw index, staged and unstaged changes,
# untracked files and the working tree's contents, read without refreshing the index.
checkout_state() {
  local dir=$1
  git -C "${dir:?}" symbolic-ref HEAD
  git -C "${dir:?}" rev-parse HEAD
  sha256sum <"$dir/.git/index"
  git -C "${dir:?}" --no-optional-locks status --porcelain=v2 --untracked-files=all
  git -C "${dir:?}" --no-optional-locks diff
  git -C "${dir:?}" --no-optional-locks diff --cached
  (cd "$dir" && find . -path ./.git -prune -o -type f -print0 | sort -z | xargs -0 sha256sum)
}

@test "A takes a fresh lease, creating the branch; B is refused naming A, and sees A hold it" {
  run git -C "${origin:?}" rev-parse -q --verify refs/heads/lease
  assert_equal "$status" 1

  team_lease -0 --separate-stderr take
  assert_equal "$output" "home-pc holds the lease, epoch 1"
  lease_json | jq -e '.holder == "home-pc" and .epoch == 1 and .state == "held"
    and .ttl_minutes == 60 and .stolen_from == null and .taken_at == .renewed_at
    and (.renewed_at | fromdateiso8601) > now - 120'
  # A root commit holding only lease.json.
  assert_equal "$(git -C "${origin:?}" rev-list --count lease)" 1
  assert_equal "$(git -C "${origin:?}" ls-tree --name-only lease)" lease.json
  # This machine's record of its last write.
  jq -e --arg tip "$(git -C "${origin:?}" rev-parse lease)" \
    '.commit == $tip and .epoch == 1 and .holder == "home-pc" and .state == "held"' \
    "$HOME/.local/state/agent-team/lease.json"

  on_machine laptop team_lease -75 --separate-stderr take
  assert_contains "$stderr" "held by home-pc (epoch 1), fresh: renewed 0 minutes ago"
  assert_equal "$(git -C "${origin:?}" rev-list --count lease)" 1
  [[ ! -e $BATS_TEST_TMPDIR/machines/laptop/home/.local/state/agent-team/lease.json ]]

  on_machine laptop team_lease -0 status
  assert_contains "$output" "holder: home-pc"
  assert_contains "$output" "state: held"
  assert_contains "$output" "mine: false"
}

@test "A and B race take on a released lease 10 times: one wins each time, the loser exits 75 naming it" {
  local round a b winner loser
  team_lease -0 take
  team_lease -0 release
  on_machine laptop start_teamd
  for round in $(seq 10); do
    lease_to "$BATS_TEST_TMPDIR/a.out" take &
    a=$!
    on_machine laptop lease_to "$BATS_TEST_TMPDIR/b.out" take &
    b=$!
    wait "$a" && a=0 || a=$?
    wait "$b" && b=0 || b=$?
    if [[ $a == 0 && $b == 75 ]]; then
      winner=home-pc loser=b
    elif [[ $a == 75 && $b == 0 ]]; then
      winner=laptop loser=a
    else
      echo "round $round: home-pc exit $a ($(cat "$BATS_TEST_TMPDIR/a.out")), laptop exit $b ($(cat "$BATS_TEST_TMPDIR/b.out"))" >&2
      return 1
    fi
    assert_equal "$(lease_json | jq -r '.holder + " " + .state')" "$winner held"
    assert_contains "$(cat "$BATS_TEST_TMPDIR/$loser.out")" "held by $winner"
    if [[ $winner == home-pc ]]; then
      team_lease -0 release
    else
      on_machine laptop team_lease -0 release
    fi
  done
}

@test "A releases, B takes with epoch + 1, and A's renew and check say A no longer holds it" {
  team_lease -0 take
  team_lease -0 release
  assert_equal "$output" "home-pc released the lease, epoch 1"
  lease_json | jq -e '.holder == "home-pc" and .state == "released" and .epoch == 1'
  team_lease -1 --separate-stderr check
  assert_contains "$stderr" "the lease is released"

  on_machine laptop team_lease -0 take
  assert_equal "$output" "laptop holds the lease, epoch 2"
  lease_json | jq -e '.holder == "laptop" and .state == "held" and .epoch == 2 and .stolen_from == null'
  on_machine laptop team_lease -0 check
  assert_equal "$output" "laptop holds the lease, epoch 2"

  team_lease -1 --separate-stderr renew
  assert_contains "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2"
  team_lease -1 --separate-stderr check
  assert_contains "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2"
  team_lease -1 --separate-stderr release
  assert_contains "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2"
  lease_json | jq -e '.holder == "laptop" and .state == "held" and .epoch == 2'
}

@test "the holder renews and re-takes without changing the epoch, and release is idempotent" {
  team_lease -0 take
  local taken
  taken=$(lease_json | jq -r .taken_at)
  age_lease 20
  team_lease -0 renew
  assert_equal "$output" "home-pc renewed the lease, epoch 1"
  lease_json | jq -e --arg taken "$taken" '.epoch == 1 and .taken_at == $taken
    and (.renewed_at | fromdateiso8601) > now - 120'
  team_lease -0 take
  assert_equal "$output" "home-pc holds the lease, epoch 1"
  team_lease -0 release
  team_lease -0 release
  assert_equal "$output" "the lease is already released (last held by home-pc, epoch 1)"
  team_lease -1 --separate-stderr renew
  assert_contains "$stderr" "the lease is released"
  # Taken back by its last holder: the holder did not change, so neither does the epoch.
  team_lease -0 take
  assert_equal "$output" "home-pc holds the lease, epoch 1"
}

@test "a stale lease is still refused; a steal needs the holder's name typed on the terminal" {
  local shown
  team_lease -0 take
  age_lease 75

  # The holder's stamp alone makes it stale on no machine.
  on_machine laptop team_lease -75 --separate-stderr take
  assert_contains "$stderr" "held by home-pc (epoch 1), fresh: renewed 75 minutes ago, seen unchanged here for 0 minutes"

  on_machine laptop unrenewed 75
  on_machine laptop team_lease -1 --separate-stderr take
  assert_contains "$stderr" "held by home-pc (epoch 1), stale: renewed 75 minutes ago, seen unchanged here for 75 minutes"
  assert_contains "$stderr" "team lease take --steal"

  # A wrong name, or none, refuses.
  on_machine laptop typed_lease "$STEAL_PROMPT" laptop -1 --separate-stderr take --steal
  assert_contains "$stderr" "'laptop' is not the holder's name, home-pc; nothing stolen"
  on_machine laptop typed_lease "$STEAL_PROMPT" "" -1 --separate-stderr take --steal
  assert_contains "$stderr" "'' is not the holder's name, home-pc; nothing stolen"
  lease_json | jq -e '.holder == "home-pc" and .epoch == 1'

  on_machine laptop typed_lease "$STEAL_PROMPT" home-pc -0 --separate-stderr take --steal
  assert_equal "$output" "laptop holds the lease, epoch 2, stolen from home-pc"
  lease_json | jq -e '.holder == "laptop" and .epoch == 2 and .state == "held" and .stolen_from == "home-pc"'
  # The terminal was shown the holder, the epoch and the last renewal, then asked for the name.
  shown=$(cat "$BATS_TEST_TMPDIR/terminal")
  assert_contains "$shown" "holder: home-pc, epoch 1, renewed"
  assert_contains "$shown" "(75 minutes ago, seen unchanged here for 75 minutes, stale)"
  assert_contains "$shown" "$STEAL_PROMPT"

  # A fresh lease can be stolen the same way.
  typed_lease "$STEAL_PROMPT" laptop -0 take --steal
  lease_json | jq -e '.holder == "home-pc" and .epoch == 3 and .stolen_from == "laptop"'
}

@test "a live holder whose clock is 8 minutes ahead is fresh: a take elsewhere is a conflict" {
  team_lease -0 take
  age_lease -8

  on_machine laptop team_lease -75 --separate-stderr take
  assert_contains "$stderr" "held by home-pc (epoch 1), fresh"
  lease_json | jq -e '.holder == "home-pc" and .epoch == 1'
}

# The release binary opens the controlling terminal alone: TEAM_LEASE_TTY is for a debug build's
# own tests, so a process with no terminal names no file that types for it.
@test "with no terminal neither a steal nor --accept-ledger goes through, whatever TEAM_LEASE_TTY names" {
  command -v setsid >/dev/null || skip "no setsid to leave the terminal with"
  local tty=$BATS_TEST_TMPDIR/tty
  team_lease -0 take
  on_machine laptop start_teamd
  echo home-pc >"$tty"
  TEAM_LEASE_TTY=$tty on_machine laptop run -1 --separate-stderr setsid --wait "${TEAM_CLI_FOR_TESTS:?}" lease take --steal
  assert_contains "$stderr" "no terminal to confirm the steal on (/dev/tty)"
  TEAM_LEASE_TTY=$tty on_machine laptop run -1 --separate-stderr setsid --wait "${TEAM_CLI_FOR_TESTS:?}" lease take --steal --accept-ledger
  assert_contains "$stderr" "no terminal to confirm the steal on (/dev/tty)"
  lease_json | jq -e '.holder == "home-pc" and .epoch == 1'

  echo '{"a": 1}' >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -q -am "test: a ledger line"
  team_lease -0 release --commit "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  echo 0 >"$tty"
  TEAM_LEASE_TTY=$tty on_machine laptop run -1 --separate-stderr setsid --wait "${TEAM_CLI_FOR_TESTS:?}" lease take --accept-ledger
  assert_contains "$stderr" "no terminal to confirm the ledger on (/dev/tty)"
  lease_json | jq -e '.holder == "home-pc" and .state == "released"'
}

@test "with origin unreachable, status shows the last known lease unconfirmed and nothing changes" {
  team_lease -0 take
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  local tip record refs
  tip=$(git -C "${origin:?}" rev-parse lease)
  record=$(cat "$HOME/.local/state/agent-team/lease.json")
  refs=$(git -C "${TEAM_HOME:?}" for-each-ref)

  team_lease -75 --separate-stderr status
  assert_equal "${lines[0]}" "UNCONFIRMED: the lease could not be read from GitHub; this is the last known lease"
  assert_contains "$output" "holder: home-pc"
  assert_contains "$output" "confirmed: false"
  assert_contains "$stderr" "GitHub is unreachable"
  team_lease -75 --separate-stderr status --json
  jq -e '.holder == "home-pc" and .epoch == 1 and .confirmed == false and .mine == true' <<<"$output"

  local command
  for command in check take renew release; do
    team_lease -75 --separate-stderr "$command"
    assert_equal "$output" ""
    assert_contains "$stderr" "GitHub is unreachable (git ls-remote:"
    assert_contains "$stderr" "nothing changed"
  done
  assert_equal "$(git -C "${origin:?}" rev-parse lease)" "$tip"
  assert_equal "$(cat "$HOME/.local/state/agent-team/lease.json")" "$record"
  assert_equal "$(git -C "${TEAM_HOME:?}" for-each-ref)" "$refs"
}

@test "with GitHub answering an error, status shows the last known lease as one it could not read, with git's cause, and exits 75" {
  records_over_https
  team_lease -0 take
  records_answer 500

  team_lease -75 --separate-stderr status
  assert_equal "${lines[0]}" "UNCONFIRMED: the lease could not be read from GitHub; this is the last known lease"
  assert_contains "$output" "holder: home-pc"
  assert_contains "$output" "confirmed: false"
  assert_contains "$stderr" "The requested URL returned error: 500"
}

@test "with the records login refused, status shows the last known lease unconfirmed, names the refused login and exits 1" {
  records_over_https
  team_lease -0 take
  rm "$HOME/.config/agent-team/records-token"

  team_lease -1 --separate-stderr status
  assert_equal "${lines[0]}" "UNCONFIRMED: the records login was refused; this is the last known lease"
  assert_contains "$output" "holder: home-pc"
  assert_contains "$output" "confirmed: false"
  assert_contains "$stderr" "the records login was refused (git ls-remote: records login:"
  [[ $output$stderr != *unreachable* ]]
  team_lease -1 --separate-stderr status --json
  jq -e '.holder == "home-pc" and .confirmed == false and .mine == true' <<<"$output"
}

@test "with no teamd, status shows this machine's last known lease unconfirmed and every other subcommand exits 75" {
  team_lease -0 take
  teamd_test_stop
  local tip record
  tip=$(git -C "${origin:?}" rev-parse lease)
  record=$(cat "$HOME/.local/state/agent-team/lease.json")

  run -75 --separate-stderr "${TEAM_CLI_FOR_TESTS:?}" lease status
  assert_equal "${lines[0]}" "UNCONFIRMED: teamd does not answer; this is the last known lease"
  assert_contains "$output" "holder: home-pc"
  assert_contains "$output" "mine: true"
  assert_contains "$output" "confirmed: false"
  assert_contains "$stderr" "teamd is not running for"
  assert_contains "$stderr" "showing the last known lease, unconfirmed"
  run -75 --separate-stderr "${TEAM_CLI_FOR_TESTS:?}" lease status --json
  jq -e '.holder == "home-pc" and .epoch == 1 and .state == "held" and .confirmed == false and .mine == true' <<<"$output"

  local command
  for command in check take renew release "anchor --commit $tip" "take --steal" "take --accept-ledger"; do
    # shellcheck disable=SC2086 # the words of each command
    run -75 --separate-stderr "${TEAM_CLI_FOR_TESTS:?}" lease $command
    assert_equal "$output" ""
    assert_contains "$stderr" "teamd is not running for"
  done
  assert_equal "$(git -C "${origin:?}" rev-parse lease)" "$tip"
  assert_equal "$(cat "$HOME/.local/state/agent-team/lease.json")" "$record"

  # A machine that never held it shows the lease released.
  on_machine laptop run -75 --separate-stderr "${TEAM_CLI_FOR_TESTS:?}" lease status --json
  jq -e '.holder == null and .state == "released" and .mine == false and .confirmed == false' <<<"$output"
}

@test "status --json carries every field, and check exits 0 held, 1 not held" {
  team_lease -0 status --json
  jq -e '. == {holder: null, epoch: 0, state: "released", taken_at: null, renewed_at: null,
    ttl_minutes: 60, stolen_from: null, anchor: null, stale: false, age_minutes: null,
    unchanged_minutes: null, mine: false, lost: false, fenced: null, offline_since: null,
    confirmed: true, fenced_now: null}' <<<"$output"
  team_lease -1 --separate-stderr check
  assert_contains "$stderr" "the lease is released"

  team_lease -0 take
  team_lease -0 check
  assert_equal "$output" "home-pc holds the lease, epoch 1"
  age_lease 61
  unrenewed 62
  team_lease -0 status --json
  jq -e '(keys | sort) == (["holder", "epoch", "state", "taken_at", "renewed_at", "ttl_minutes",
      "stolen_from", "anchor", "stale", "age_minutes", "unchanged_minutes", "mine", "lost", "fenced",
      "offline_since", "confirmed", "fenced_now"] | sort)
    and .holder == "home-pc" and .epoch == 1 and .state == "held" and .stale == true
    and .age_minutes == 61 and .unchanged_minutes == 62 and .mine == true and .lost == false
    and .fenced == null and .offline_since == null and .confirmed == true' <<<"$output"
  on_machine laptop team_lease -0 status --json
  jq -e '.mine == false and .holder == "home-pc"' <<<"$output"
  on_machine laptop team_lease -1 --separate-stderr check
  assert_contains "$stderr" "laptop does not hold the lease: home-pc holds it (epoch 1"

  local state=$HOME/.local/state/agent-team
  echo '{"since": "2026-10-22T13:05:00Z"}' >"$state/offline"
  team_lease -0 status --json
  jq -e '.offline_since == "2026-10-22T13:05:00Z"' <<<"$output"
  team_lease -0 status
  assert_contains "$output" "offline_since: 2026-10-22T13:05:00Z"
  # A state file with no since readable dates from its modification time.
  local file
  for file in offline fenced; do
    printf '%s\n' '{"since": 7}' >"$state/$file"
    touch -d 2026-10-22T14:00:00Z "$state/$file"
  done
  team_lease -0 status --json
  jq -e '.offline_since == "2026-10-22T14:00:00Z" and .fenced == "2026-10-22T14:00:00Z"' <<<"$output"
  echo 'not json' >"$state/offline"
  touch -d 2026-10-22T15:00:00Z "$state/offline"
  team_lease -0 status --json
  jq -e '.offline_since == "2026-10-22T15:00:00Z"' <<<"$output"
}

@test "anchor and release --commit write the ledger's line count and head at that commit into the lease" {
  team_lease -0 take
  printf '%s\n' '{"a": 1}' '{"b": 2}' >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -q -am "test: two ledger lines"
  local commit
  commit=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  team_lease -0 anchor --commit "$commit"
  lease_json | jq -e '.anchor.lines == 2 and (.anchor.head | type) == "string" and .epoch == 1 and .state == "held"'
  # The same anchor again writes nothing.
  local tip
  tip=$(git -C "${origin:?}" rev-parse lease)
  team_lease -0 anchor --commit "$commit"
  assert_equal "$(git -C "${origin:?}" rev-parse lease)" "$tip"
  team_lease -0 status --json
  jq -e '.anchor.lines == 2' <<<"$output"

  printf '%s\n' '{"c": 3}' >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -q -am "test: a third ledger line"
  team_lease -0 release --commit "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  assert_equal "$output" "home-pc released the lease, epoch 1, anchored at line 3"
  lease_json | jq -e '.anchor.lines == 3 and .state == "released"'
  team_lease -2 anchor
}

@test "a take on a ledger that does not extend the anchor is refused; --accept-ledger takes on its line count typed" {
  team_lease -0 take
  printf '%s\n' '{"a": 1}' '{"b": 2}' >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -q -am "test: two ledger lines"
  team_lease -0 release --commit "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"

  # laptop's team home was never pulled: its ledger is empty.
  on_machine laptop team_lease -1 --separate-stderr take
  assert_contains "$stderr" "the team home's ledger does not extend the lease's anchor (line 2, head"
  assert_contains "$stderr" "team lease take --accept-ledger on Daniel's terminal"
  on_machine laptop typed_lease "$ACCEPT_PROMPT" 2 -1 --separate-stderr take --accept-ledger
  assert_contains "$stderr" "'2' is not the ledger's line count, 0; nothing taken"
  lease_json | jq -e '.holder == "home-pc" and .state == "released"'

  on_machine laptop typed_lease "$ACCEPT_PROMPT" 0 -0 take --accept-ledger
  assert_contains "$output" "laptop holds the lease, epoch 2"
  lease_json | jq -e '.holder == "laptop" and .epoch == 2 and .state == "held"'
  # The pass is a ledger event of the team's own, which teamd appends.
  jq -e 'select(.event == "ledger-accepted") | .task == "team" and .anchor.lines == 2 and .ledger.lines == 0' \
    "$BATS_TEST_TMPDIR/machines/laptop/team/ledger.jsonl"
}

@test "a lost machine's lease is taken on a ledger that does not extend the anchor by its holder's name and the line count typed" {
  local shown
  lose_home_pc

  # Each way alone is refused, and the two that meet what the other passes name both together.
  on_machine laptop team_lease -75 --separate-stderr take
  assert_contains "$stderr" "steal it with team lease take --steal in your own terminal"
  on_machine laptop team_lease -1 --separate-stderr take --steal
  assert_contains "$stderr" "or pass it with team lease take --steal --accept-ledger on Daniel's terminal"
  on_machine laptop typed_lease "$ACCEPT_PROMPT" 1 -75 --separate-stderr take --accept-ledger
  assert_contains "$stderr" "or steal it with team lease take --steal --accept-ledger in your own terminal"
  lease_json | jq -e '.holder == "home-pc" and .epoch == 1'

  on_machine laptop typed_both home-pc 1 -0 --separate-stderr
  assert_equal "$output" "laptop holds the lease, epoch 2, stolen from home-pc, accepting the ledger at line 1"
  lease_json | jq -e '.holder == "laptop" and .epoch == 2 and .state == "held" and .stolen_from == "home-pc"
    and .anchor.lines == 1'
  assert_equal "$(lease_json | jq -r .anchor.head)" "$(head -n 1 "$laptop_ledger" | tr -d '\n' | sha256sum | cut -d' ' -f1)"
  shown=$(cat "$BATS_TEST_TMPDIR/terminal")
  assert_contains "$shown" "holder: home-pc, epoch 1, renewed"
  assert_contains "$shown" "The team home's ledger has 1 lines and does not extend the lease's anchor (line 2, head"
  assert_equal "$(jq -c 'select(.event == "ledger-accepted") | [.task, .epoch, .anchor.lines, .ledger.lines]' "$laptop_ledger")" \
    '["team",2,2,1]'
}

@test "a steal that accepts the ledger stops at a wrong name, and a wrong or empty count writes nothing" {
  local tip count
  lose_home_pc
  tip=$(git -C "${origin:?}" rev-parse lease)

  on_machine laptop typed_lease "$STEAL_PROMPT" laptop -1 --separate-stderr take --steal --accept-ledger
  assert_contains "$stderr" "'laptop' is not the holder's name, home-pc; nothing stolen"
  [[ $(<"$BATS_TEST_TMPDIR/terminal") != *"line count"* ]]
  for count in 2 ""; do
    on_machine laptop typed_both home-pc "$count" -1 --separate-stderr
    assert_contains "$stderr" "'$count' is not the ledger's line count, 1; nothing taken"
  done
  assert_equal "$(git -C "${origin:?}" rev-parse lease)" "$tip"
  assert_equal "$(cat "$laptop_ledger")" '{"c": 3}'
}

@test "a steal that accepts the ledger asks for the line count alone when no other machine holds the lease" {
  lose_home_pc
  team_lease -0 release
  on_machine laptop typed_lease "$ACCEPT_PROMPT" 1 -0 --separate-stderr take --steal --accept-ledger
  assert_equal "$output" "laptop holds the lease, epoch 2, accepting the ledger at line 1"
  [[ $(<"$BATS_TEST_TMPDIR/terminal") != *"$STEAL_PROMPT"* ]]
  lease_json | jq -e '.holder == "laptop" and .epoch == 2 and .stolen_from == null and .anchor.lines == 1'
}

@test "a fenced machine fails check and renew until its take clears the fence" {
  local state=$HOME/.local/state/agent-team
  team_lease -0 take
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$state/fenced"
  team_lease -0 status --json
  jq -e '.fenced == "2026-10-22T14:00:00Z"' <<<"$output"
  team_lease -1 --separate-stderr check
  assert_contains "$stderr" "home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2); team lease take clears it"
  team_lease -1 --separate-stderr renew
  assert_contains "$stderr" "home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2)"
  team_lease -0 take
  [[ ! -e $state/fenced ]]
  team_lease -0 check
}

@test "status or renew on a machine whose lease was stolen fences it, and only a take clears the fence" {
  local state=$HOME/.local/state/agent-team
  stub_script claude <<'EOF'
case $1 in
  agents) echo '[{"id": "3169fcbd", "name": "coordinator"}, {"id": "a55157a7", "name": "assistant"}, {"id": "81f08540", "name": "T5-builder"}, {"id": "1baf2408", "name": "notes"}]' ;;
  stop) [[ $2 != 81f08540 ]] || { echo "error: no such session" >&2; exit 1; } ;;
esac
EOF
  team_lease -0 take
  team_lease -0 status --json
  jq -e '.lost == false' <<<"$output"
  steal_on laptop home-pc
  on_machine laptop team_lease -0 status --json
  jq -e '.lost == false and .mine == true' <<<"$output"
  local stops
  stops=$(printf '%s\n' '["agents","--json","--all"]' '["stop","3169fcbd"]' '["stop","a55157a7"]' '["stop","81f08540"]')
  : >"$STUB_CALLS/claude.log"

  # A status that reads the lease lost fences at once, and a second fences nothing more.
  team_lease -0 status --json
  jq -e '.lost == true and .mine == false and .fenced != null' <<<"$output"
  jq -e '.holder == "laptop" and .epoch == 2' "$state/fenced"
  assert_equal "$(stub_calls claude)" "$stops"
  team_lease -0 status --json
  jq -e '.lost == true and .fenced != null' <<<"$output"
  assert_equal "$(stub_calls claude)" "$stops"

  : >"$STUB_CALLS/claude.log"
  team_lease -1 --separate-stderr renew
  assert_equal "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc: stopped coordinator (3169fcbd), assistant (a55157a7); the heartbeat is not installed; nothing to disable; could not stop T5-builder (81f08540): claude stop 81f08540 failed: exit 1: error: no such session; team lease take clears the fence"
  jq -e '.holder == "laptop" and .epoch == 2' "$state/fenced"
  # The renew lists the sessions for its caller before it reads the lease.
  assert_equal "$(stub_calls claude)" '["agents","--json"]'$'\n'"$stops"
  lease_json | jq -e '.holder == "laptop"'
  # A check that still reads the lease lost fences again, as every lost read does.
  team_lease -1 --separate-stderr check
  assert_contains "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc:"
  jq -e '.holder == "laptop" and .epoch == 2' "$state/fenced"

  # Taken again, once laptop releases it: the fence is gone.
  on_machine laptop team_lease -0 release
  team_lease -0 take
  [[ ! -e $state/fenced ]]
  team_lease -0 status --json
  jq -e '.lost == false and .mine == true and .fenced == null and .epoch == 3' <<<"$output"
}

@test "the fence stops an assistant whose turn is done, which only agents --json --all lists, and leaves a stopped one" {
  stub_script claude <<'EOF'
case "$*" in
  'agents --json') echo '[{"id": "3169fcbd", "name": "coordinator"}]' ;;
  'agents --json --all') echo '[{"id": "3169fcbd", "name": "coordinator", "state": "working"},
    {"id": "a55157a7", "name": "assistant", "state": "done"}, {"id": "c7737929", "name": "assistant", "state": "stopped"}]' ;;
  stop*) ;;
esac
EOF
  team_lease -0 take
  steal_on laptop home-pc
  team_lease -1 --separate-stderr renew
  assert_contains "$stderr" "fenced home-pc: stopped coordinator (3169fcbd), assistant (a55157a7);"
  assert_equal "$(stub_calls claude | grep stop)" "$(printf '%s\n' '["stop","3169fcbd"]' '["stop","a55157a7"]')"
}

@test "the fence stops a builder and a coordinator whose turn is done, which only agents --json --all lists, and leaves the stopped ones" {
  stub_script claude <<'EOF'
case "$*" in
  'agents --json') echo '[{"id": "77777777", "name": "T5-reviewer"}]' ;;
  'agents --json --all') echo '[{"id": "3169fcbd", "name": "coordinator", "state": "done"},
    {"id": "81f08540", "name": "T5-builder", "state": "done"}, {"id": "77777777", "name": "T5-reviewer", "state": "working"},
    {"id": "99999999", "name": "T5-builder", "state": "stopped"}, {"id": "c7737929", "name": "coordinator", "state": "stopped"},
    {"id": "1baf2408", "name": "notes", "state": "done"}]' ;;
  stop*) ;;
esac
EOF
  team_lease -0 take
  steal_on laptop home-pc
  : >"$STUB_CALLS/claude.log"
  team_lease -1 --separate-stderr renew
  assert_equal "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc: stopped coordinator (3169fcbd), T5-builder (81f08540), T5-reviewer (77777777); the heartbeat is not installed; nothing to disable; team lease take clears the fence"
  assert_equal "$(stub_calls claude)" "$(printf '%s\n' '["agents","--json"]' '["agents","--json","--all"]' '["stop","3169fcbd"]' '["stop","81f08540"]' '["stop","77777777"]')"
}

@test "with the full session list unreadable the fence stops what the plain list names and says so" {
  stub_script claude <<'EOF'
case "$*" in
  'agents --json --all') echo "error: unknown option --all" >&2; exit 1 ;;
  'agents --json') echo '[{"id": "3169fcbd", "name": "coordinator"}, {"id": "81f08540", "name": "T5-builder"}]' ;;
  stop*) ;;
esac
EOF
  team_lease -0 take
  steal_on laptop home-pc
  : >"$STUB_CALLS/claude.log"
  team_lease -1 --separate-stderr renew
  assert_equal "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc: stopped coordinator (3169fcbd), T5-builder (81f08540); the heartbeat is not installed; nothing to disable; could not read the session list with --all (claude agents --json --all), so a session whose turn is done may still run: stop it with claude stop <id>; team lease take clears the fence"
  assert_equal "$(stub_calls claude)" "$(printf '%s\n' '["agents","--json"]' '["agents","--json","--all"]' '["agents","--json"]' '["stop","3169fcbd"]' '["stop","81f08540"]')"
}

@test "with neither session list readable the fence stops nothing and says so" {
  team_lease -0 take
  steal_on laptop home-pc
  stub_script claude <<'EOF'
case "$*" in
  agents*) echo "error: the daemon is not running" >&2; exit 1 ;;
  stop*) ;;
esac
EOF
  # A check, since a renew is refused while teamd cannot list the sessions for its caller.
  team_lease -1 --separate-stderr check
  assert_equal "$stderr" "home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc: no team session was live; the heartbeat is not installed; nothing to disable; could not read the live session list (claude agents --json), so no session was stopped; team lease take clears the fence"
  assert_equal "$(stub_calls claude | grep -c stop)" 0
}

@test "the fence ends an ops session with team-ops-end, deleting its transcript; one it cannot end is stopped and said" {
  local uuid=6f93fe38-4a6e-4b35-8f39-776a26bc624b transcript
  transcript=$HOME/.claude/projects/-wt/$uuid.jsonl
  mkdir -p "${transcript%/*}"
  echo '{"query": "results"}' >"$transcript"
  stub_script claude <<EOF
case \$1 in
  agents) echo '[{"id": "81f08540", "name": "T5-builder"}, {"id": "6f93fe38", "sessionId": "$uuid", "name": "T5-ops"},
    {"id": "aaaaaaaa", "name": "T6-ops"}]' ;;
  stop | rm) ;;
esac
EOF
  team_lease -0 take
  steal_on laptop home-pc

  team_lease -1 --separate-stderr renew
  assert_contains "$stderr" "fenced home-pc: stopped T5-builder (81f08540), T5-ops (6f93fe38, ended by team-ops-end), T6-ops (aaaaaaaa)"
  assert_contains "$stderr" "could not end T6-ops (aaaaaaaa) with team-ops-end (team-ops-end: cannot resolve the full session uuid of T6-ops (aaaaaaaa); nothing deleted), so its transcript is kept: run team-ops-end T6"
  [[ ! -e $transcript ]]
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "stop" or .[0] == "rm") | join(" ")')" "stop 81f08540
stop 6f93fe38
rm 6f93fe38
stop aaaaaaaa"
}

@test "a machine that released, or never held, the lease is not lost when another holds it" {
  team_lease -0 take
  team_lease -0 release
  on_machine laptop team_lease -0 take
  team_lease -0 status --json
  jq -e '.lost == false and .mine == false' <<<"$output"
  team_lease -1 --separate-stderr renew
  assert_contains "$stderr" "home-pc no longer holds the lease: laptop holds it"
  [[ ! -e $HOME/.local/state/agent-team/fenced ]]
  assert_equal "$(stub_calls claude | jq -c 'select(. != ["agents", "--json"])')" ""

  make_machine desk
  on_machine desk team_lease -0 status --json
  jq -e '.lost == false' <<<"$output"
}

@test "a lease the record does not match is not this machine's to renew or check" {
  team_lease -0 take
  rm "$HOME/.local/state/agent-team/lease.json"
  team_lease -1 --separate-stderr check
  assert_contains "$stderr" "the lease names home-pc at epoch 1, but this machine has no record of taking it"
  team_lease -1 --separate-stderr renew
  assert_contains "$stderr" "run team lease take to take it again"
  team_lease -0 take
  team_lease -0 check
}

@test "the team home's branch, index and working tree are the same after every command" {
  # A checkout mid-work: a staged change, an unstaged change and an untracked file.
  echo staged >"$TEAM_HOME/staged.txt"
  git -C "${TEAM_HOME:?}" add staged.txt
  echo unstaged >>"$TEAM_HOME/ledger.jsonl"
  echo untracked >"$TEAM_HOME/untracked.txt"
  local before args
  before=$(checkout_state "$TEAM_HOME")
  for args in "status" "status --json" "take" "check" "renew" "release" "take" "check"; do
    # shellcheck disable=SC2086 # the words of each command
    team_lease $args
    assert_equal "$status" 0
    assert_equal "$(checkout_state "$TEAM_HOME")" "$before"
  done
  on_machine laptop team_lease -0 status
  on_machine laptop team_lease -75 take
  steal_on laptop home-pc
  team_lease -1 check
  team_lease -1 renew
  assert_equal "$(checkout_state "$TEAM_HOME")" "$before"
}

@test "git log lease shows one commit per change, naming the action, the machine and the epoch" {
  team_lease -0 take
  team_lease -0 renew
  team_lease -0 release
  team_lease -0 release
  on_machine laptop team_lease -0 take
  # Refusals and malformed commands write nothing.
  team_lease -75 take
  on_machine laptop team_lease -2 release --bogus
  typed_lease "$STEAL_PROMPT" laptop -0 take --steal
  team_lease -2 status --json --bogus
  assert_equal "$(git -C "${origin:?}" log --format=%s lease)" "$(printf '%s\n' \
    "lease: home-pc steal from laptop, epoch 3" \
    "lease: laptop take, epoch 2" \
    "lease: home-pc release, epoch 1" \
    "lease: home-pc renew, epoch 1" \
    "lease: home-pc take, epoch 1")"
  # Every commit holds lease.json alone, on a branch of its own history.
  assert_equal "$(git -C "${origin:?}" log --format='%P' lease | tail -n 1)" ""
  assert_equal "$(git -C "${origin:?}" log --format= --name-only lease | sort -u | grep .)" lease.json
  # The team home's own view of origin follows.
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse origin/lease)" "$(git -C "${origin:?}" rev-parse lease)"
}

@test "lease commands on one machine wait for each other's lock" {
  local state=$HOME/.local/state/agent-team start
  mkdir -p "$state"
  start_teamd
  flock -x "$state/lease.lock" sleep 2 &
  local holder=$!
  # Once the holder has the lock, however long a busy machine takes to start it, up to 10 s.
  wait_for_condition 10 "the holder to take the lock" lock_held "$state/lease.lock"
  start=$(date +%s%N)
  team_lease -0 take
  wait "$holder"
  # It waited for the lock's holder before taking the lease.
  (($(date +%s%N) - start >= 1000000000))
  [[ -f $state/lease.lock ]]
}

@test "team lease refuses a malformed command line, a team home with no origin and a machine with no name" {
  team_lease -2 --separate-stderr
  assert_contains "$stderr" "Usage: team lease <COMMAND>"
  team_lease -2 frob
  team_lease -2 take --steal --again
  team_lease -2 status --steal
  team_lease -2 renew --json
  team_lease -2 release --commit
  team_lease -2 anchor
  git -C "${TEAM_HOME:?}" remote remove origin
  team_lease -1 --separate-stderr status
  assert_contains "$stderr" "the team home $TEAM_HOME has no git remote origin"
  rm "$HOME/.config/agent-team/machine"
  team_lease -1 --separate-stderr status
  assert_contains "$stderr" "this machine has no team name"
}

@test "an assistant is refused take, renew and release in today's words, and its status, check and --help answer" {
  team_lease -0 take
  local tip command
  tip=$(git -C "${origin:?}" rev-parse lease)
  for command in take "take --steal" "take --steal --accept-ledger" renew release "release --commit $tip"; do
    # shellcheck disable=SC2086 # the words of each command
    AGENT_TEAM_ROLE=assistant team_lease -1 --separate-stderr $command
    assert_equal "$stderr" "an assistant session runs no team lease ${command%% *}: that is the coordinator's; send it your message"
  done
  assert_equal "$(git -C "${origin:?}" rev-parse lease)" "$tip"
  AGENT_TEAM_ROLE=assistant team_lease -0 status
  assert_contains "$output" "holder: home-pc"
  AGENT_TEAM_ROLE=assistant team_lease -0 check
  assert_equal "$output" "home-pc holds the lease, epoch 1"
  AGENT_TEAM_ROLE=assistant team_lease -0 take --help
  assert_contains "$output" "team lease take [--steal] [--accept-ledger]"
}

# teamd knows a worker by the process that calls, not by what it types or sets.
@test "a worker's process is refused every lease command that writes, and its status and check answer" {
  local tip words
  jq -cn '{ts: "2026-10-01T10:00:06Z", task: "T7", event: "launch", role: "builder", session: "c0000007",
    worktree: "/w/7", toolkits: []}' >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -q -am "test: a builder's launch"
  team_lease -0 take
  tip=$(git -C "${origin:?}" rev-parse lease)
  for words in take "take --steal" "take --steal --accept-ledger" renew release "anchor --commit $(git -C "${TEAM_HOME:?}" rev-parse HEAD)"; do
    start_teamd
    # shellcheck disable=SC2086 # the words of each command
    run --separate-stderr as_launch c0000007 "${TEAM_CLI_FOR_TESTS:?}" lease $words
    assert_equal "$status $stderr" "1 a builder session runs no team lease ${words%% *}: that is the coordinator's; send it your message"
    assert_equal "$(git -C "${origin:?}" rev-parse lease)" "$tip"
  done
  run -0 as_launch c0000007 "${TEAM_CLI_FOR_TESTS:?}" lease status
  assert_contains "$output" "holder: home-pc"
  run -0 as_launch c0000007 "${TEAM_CLI_FOR_TESTS:?}" lease check
  assert_equal "$output" "home-pc holds the lease, epoch 1"
}

# as_coordinator <command>...: runs <command> as a process of a session listed as coordinator,
# which the ledger never launched, as as_launch runs one of a launch: run it under run.
as_coordinator() {
  local list=$BATS_TEST_TMPDIR/teamd-sessions.json status=0
  jq -cn --argjson pid "$BASHPID" '[{id: "c0000001", sessionId: "c0000001-0000-4000-8000-000000000000",
    name: "coordinator", pid: $pid, kind: "background", status: "busy", state: "working"}]' >"$list.next"
  mv "$list.next" "$list"
  "$@" || status=$?
  rm -f "$list"
  return "$status"
}

@test "the coordinator's own process, a session the ledger never launched, renews the lease" {
  jq -cn '{ts: "2026-10-01T10:00:06Z", task: "T7", event: "launch", role: "builder", session: "c0000007",
    worktree: "/w/7", toolkits: []}' >>"$TEAM_HOME/ledger.jsonl"
  team_lease -0 take
  age_lease 75
  run -0 --separate-stderr as_coordinator "${TEAM_CLI_FOR_TESTS:?}" lease renew
  assert_equal "$output" "home-pc renewed the lease, epoch 1"
  lease_json | jq -e '.holder == "home-pc" and (.renewed_at | fromdateiso8601) > now - 120'
}

# The coordinator's settings deny a steal; a worker's command-guard refuses one where a command
# starts, so its settings deny none.
@test "the coordinator is denied typing a steal and a worker's command-guard refuses one, and both are denied a push to the lease ref" {
  local file command
  for command in "team lease take --steal" "$REPO_ROOT/bin/team lease take --steal" \
    "TEAM_LEASE_TTY=/tmp/x team lease take --steal" "cd ~/agent-team && bin/team lease take --steal" \
    "team lease take --accept-ledger" "$REPO_ROOT/bin/team lease take --accept-ledger" \
    "team lease take --steal --accept-ledger" "team lease take --accept-ledger --steal"; do
    denied_in "$REPO_ROOT/coordinator.settings.json" "$command" || { echo "coordinator.settings.json allows: $command" >&2; return 1; }
    run_bin -2 --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$command" '{tool_name: "Bash", tool_input: {command: $c}}')"
    assert_contains "$stderr" "Blocked by command-guard: a lease steal is Daniel's word, through the coordinator"
  done
  for file in "$REPO_ROOT/coordinator.settings.json" "$REPO_ROOT/settings/worker.json"; do
    for command in "git push origin lease" "git push -u origin lease" "git push origin HEAD:lease" \
      "git push origin abc123:refs/heads/lease" "git push origin :lease" "git push origin --delete lease" \
      "git push origin lease --force-with-lease" "git --no-pager push origin HEAD:lease" \
      "/usr/bin/git -P push origin lease"; do
      denied_in "$file" "$command" || { echo "${file##*/} allows: $command" >&2; return 1; }
    done
    for command in "team lease take" "team lease status --json" "git push origin feat/T20-lease-drill" \
      "git push -u origin feat/T17-portability"; do
      if denied_in "$file" "$command"; then echo "${file##*/} denies: $command" >&2; return 1; fi
    done
  done
}

@test "T287: the fence stops a ticket builder, T7-builder-02, beside its task's other workers" {
  stub_script claude <<'EOF2'
case $1 in
  agents) echo '[{"id": "22222222", "name": "T7-builder-02"}, {"id": "33333333", "name": "T7-builder-03"},
    {"id": "77777777", "name": "T7-reviewer"}, {"id": "1baf2408", "name": "notes"}]' ;;
  stop) ;;
esac
EOF2
  team_lease -0 take
  steal_on laptop home-pc
  team_lease -1 --separate-stderr renew
  assert_contains "$stderr" "fenced home-pc: stopped T7-builder-02 (22222222), T7-builder-03 (33333333), T7-reviewer (77777777);"
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "stop") | .[1]')" "22222222
33333333
77777777"
}
