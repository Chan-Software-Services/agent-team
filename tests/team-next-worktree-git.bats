#!/usr/bin/env bats
# shellcheck disable=SC2154 # wt, sha, url, id and primary are helpers/team-next.bash's
# team-next takes a worktree's git directory from the repository's record: its git in the task
# and ticket worktrees runs with that directory pinned, and a review's hand-off to the live holder
# is refused when the task worktree's .git file names another git directory. Each test proves the
# redirect live first (redirect_worktree_git), then asserts the marker absent. The sandbox is
# helpers/team-next's.

load helpers/common
load helpers/github-api
load helpers/team-next

setup() {
  team_next_sandbox
}

teardown() {
  teamd_test_stop
}

# redirected <worktree>: the worktree's .git file names another git directory, the fixture proved
# live by a plain git status, which makes the marker, then the marker removed.
redirected() {
  redirect_worktree_git "$1"
  git -C "${1:?}" status >/dev/null 2>&1 || true
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"
}

# findings_ready: a gated project's review of $sha with no PR yet, its findings in review.md, and
# the holder b0000001 live at 90k, under the mark; send_findings reports that review's findings
# verdict, a blocking one.
findings_ready() {
  sed -i 's/^delivery = "direct-pr"/delivery = "no-mistakes"/' "$TEAM_HOME/projects.toml"
  jq -cn --arg h "$sha" '{template: "reviewer", project: "proj", values: {head: $h}}' >"$TEAM_HOME/tasks/T7/brief-review.json"
  launched r0000002 brief-review '[]' reviewer
  live b0000001 90000
  echo "# review" >"$wt/.scratch/task/review.md"
}

send_findings() {
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
}

# The holder's fix line for findings 1 in review.md.
holder_line() {
  echo "send to T7-builder (b0000001, 90k): T7 fix findings 1 in .scratch/task/review.md on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T7 QUESTION first), then deliver again as your brief says"
}

@test "a findings verdict whose holder's task worktree .git file names another git directory is refused, with nothing logged and no line sent" {
  local count gitdir why
  findings_ready
  gitdir=$(sed -n 's/^gitdir: //p' "$wt/.git")
  redirected "$wt"
  send_findings
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  why="$wt/.git names $BATS_TEST_TMPDIR/redirect/.git, not its git directory $gitdir; restore it by hand"
  why+=" once you know why it changed: move it aside and write the one line \"gitdir: $gitdir\" to $wt/.git"
  assert_equal "$stderr" "team-next: $why, so T7-builder takes no hand-off there"
  [[ $output != *"send to"* ]]
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$count"
}

@test "the same findings verdict on an untouched task worktree sends the holder's fix line as before" {
  findings_ready
  send_findings
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(holder_line)"
}

@test "a pass with no PR yet is not sent on to a holder whose task worktree .git file names another git directory" {
  local count
  findings_ready
  redirected "$wt"
  sends_verdict r0000002 pass "$sha"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-next T7 --report "$id"
  assert_contains "$stderr" ", so T7-builder takes no hand-off there"
  [[ $output != *"send to"* ]]
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$count"
}

@test "--ci on a failure of the PR's own is not handed to a holder whose task worktree .git file names another git directory" {
  local count
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  red_checks "$sha"
  redirected "$wt"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-next T7 --ci
  assert_contains "$stderr" ", so T7-builder takes no hand-off there"
  [[ $output != *"send to"* ]]
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$count"
}

@test "a holder that is gone is told to be recovered as before: the check is on the live holder's hand-off alone" {
  findings_ready
  echo '[]' >"$STUB_FIXTURES/agents"
  redirected "$wt"
  send_findings
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "T7-builder b0000001 is gone: recover it"
}

@test "--fill's move to origin's base runs its git with the task worktree's recorded git directory" {
  local other=$BATS_TEST_TMPDIR/other old base_tip merge_tip
  fill_ready 2
  ticket 02-second "Blocked by: 01" "Phase: 2" "Touches: two.txt"
  ticket 03-third "Blocked by: None" "Phase: 2" "Touches: three.txt"
  ticket 04-fourth "Blocked by: None" "Phase: 2" "Touches: four.txt"
  git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #9 from owner/feat/T7-toil" feat/T7-toil
  git -C "${primary:?}" push -q origin main
  merge_tip=$(git -C "${primary:?}" rev-parse HEAD)
  git clone -q "$BATS_TEST_TMPDIR/origin/proj.git" "$other"
  echo t9 >"$other/t9.txt"
  git -C "${other:?}" add t9.txt
  git -C "${other:?}" commit -q -m "feat: another task's change"
  git -C "${other:?}" push -q origin main
  base_tip=$(git -C "${other:?}" rev-parse HEAD)
  event merged "$(jq -cn --arg m "$merge_tip" '{pr: 9, merge: $m, head: "h0", by: "team-merge", project: "proj", phases_left: [2]}')"
  old=$(git -C "${wt:?}" rev-parse HEAD)
  redirected "$wt"
  run_bin -0 --separate-stderr team-next T7 --fill
  assert_equal "$(head -n 1 <<<"$output")" \
    "brought phase 2's task branch to origin/main: feat/T7-toil ${old:0:8}..${base_tip:0:8} in $wt"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(git -C "${primary:?}" rev-parse refs/heads/feat/T7-toil)" "$base_tip"
}

# integrate_ready: T7 at cap 2, --fill having launched 02 in slots/proj/2, and 02's work committed
# there; prints 02's head.
integrate_ready() {
  local tw
  fill_ready 2
  ticket 02-second "Blocked by: 01" "Touches: two.txt"
  ticket 03-third "Blocked by: 02" "Touches: three.txt"
  run_bin -0 team-next T7 --fill
  tw=$(ticket_wt 02)
  echo 02 >"$tw/two.txt"
  git -C "${tw:?}" add two.txt
  git -C "${tw:?}" commit -q -m "feat: ticket 02"
  sed -i 's/- \[ \] it works/- [x] it works/' "$tw/.scratch/task/tickets/02-"*.md
  git -C "${tw:?}" rev-parse HEAD
}

@test "a ticket-done report's checks run their git with the ticket worktree's recorded git directory" {
  local head tw old
  head=$(integrate_ready)
  tw=$(ticket_wt 02) old=$(git -C "${wt:?}" rev-parse HEAD)
  echo stray >"$tw/stray.txt"
  redirected "$tw"
  sends builder:02 ticket-done ticket=02 commits="[\"${head:0:8}\"]" "line=the second"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "your worktree has uncommitted changes (stray.txt)"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$old"
}

@test "a ticket-done report lands on a task worktree with its git run with the recorded git directory" {
  local head
  head=$(integrate_ready)
  redirected "$wt"
  sends builder:02 ticket-done ticket=02 commits="[\"${head:0:8}\"]" "line=the second"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "integrated ticket 02: feat/T7-toil"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(git -C "${primary:?}" rev-parse refs/heads/feat/T7-toil)" "$head"
}
