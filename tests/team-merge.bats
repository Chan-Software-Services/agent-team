#!/usr/bin/env bats
# shellcheck disable=SC2154 # head, approved, own, code, gh_dir and discord are helpers/merge.bash's
# team-merge: the coordinator's only merge path, on Daniel's recorded word and a green head.

load helpers/common
load helpers/inbox
load helpers/merge
load helpers/proof

@test "a malformed command line is a usage error and an unknown task is refused" {
  run_bin -2 team-merge
  run_bin -2 team-merge 14
  run_bin -2 team-merge T14 --auto
  run_bin -2 team-merge T14 --pr
  run_bin -2 team-merge T14 T15
  run_bin -1 team-merge T99
  assert_contains "$output" "team-merge: unknown task T99: the ledger has no events for it"
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(stub_calls curl)" ""
}

@test "a task with no pr event is refused" {
  event T15 opened '{project: "proj", path: "fix", type: "fix", title: "x", branch: "fix/T15-x",
    base: "dev", base_sha: "0123456", worktree: "/w/2"}'
  run_bin -1 team-merge T15
  assert_equal "$output" "team-merge: T15 has no pr event, so there is no PR to merge"
  assert_equal "$(stub_calls gh)" ""
}

@test "a green, approved PR is merged with the project's method on the exact head and logged" {
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(stub_calls gh | jq -c 'select(.[0:2] == ["pr", "merge"])')" \
    "[\"pr\",\"merge\",\"5\",\"--repo\",\"owner/proj\",\"--squash\",\"--match-head-commit\",\"$head\"]"
  assert_equal "$(merged_events)" "$(jq -cn --arg m "$merge" --arg h "$head" '{task: "T14", event: "merged",
    pr: 5, merge: $m, head: $h,
    by: "Discord message 1562661774950400000 in the task'"'"'s thread 1563, from daniel (757)",
    project: "proj", branch: "feat/T14-tooling", message: {door: "discord", id: "1562661774950400000"}, channel: {door: "discord", id: "1563"},
    url: "https://github.com/owner/proj/pull/5", approval: "head"}')"
  assert_equal "$(jq -c . <<<"$output")" "$(jq -cn --arg m "$merge" --arg h "$head" '{task: "T14",
    pr: "https://github.com/owner/proj/pull/5", merge: $m, head: $h,
    by: "Discord message 1562661774950400000 in the task'"'"'s thread 1563, from daniel (757)"}')"
  # The merge is confirmed by reading the PR again after gh pr merge.
  assert_equal "$(stub_calls gh | jq -r 'select(.[0:2] == ["pr", "view"]) | .[0:2] | join(" ")' | wc -l)" 3
  assert_equal "$(stub_calls gh | jq -c 'select(.[0:2] == ["pr", "view"])' | tail -n 1 | jq -r '.[-1]')" \
    "state,mergeCommit,headRefOid,autoMergeRequest"
  # Daniel's per-head word needs no post: nothing is posted.
  assert_equal "$(posts)" ""
  [[ $stderr != *post* ]]
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "after a PR replaced another, team-merge merges the new one and makes no call naming the old" {
  local six=https://github.com/owner/proj/pull/6
  event T14 branch-renamed '{project: "proj", branch: "feat/T14-fresh", replaces: "https://github.com/owner/proj/pull/5"}'
  event T14 pr "{url: \"$six\", head: \"$head\", project: \"proj\"}"
  event T14 merge-approved "{url: \"$six\", message: \"1562661774950400000\", head: \"$head\"}"
  # GitHub answers for PR 6 alone, so a call naming PR 5 is one it did not plan for.
  pr_field '.number = 6 | .headRefName = "feat/T14-fresh"'
  sed -i 's/^  "pr \(view\|checks\|edit\|merge\) 5 /  "pr \1 6 /; s#/pulls/5/#/pulls/6/#' "$STUB_FIXTURES/gh.sh"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(stub_calls gh | jq -c 'select(.[0:2] == ["pr", "merge"])')" \
    "[\"pr\",\"merge\",\"6\",\"--repo\",\"owner/proj\",\"--squash\",\"--match-head-commit\",\"$head\"]"
  assert_equal "$(stub_calls gh | jq -c 'select(any(.[]; . == "5" or test("pulls?/5(/|$)")))')" ""
  assert_equal "$(merged_events | jq -r '[.pr, .url, .branch] | join(" ")')" "6 $six feat/T14-fresh"
}

@test "team-merge runs every gh call on the owner login, whatever login its session names" {
  # The stub gh logs, beside each call, the login variables it ran with, "unset" for one it did not
  # have, then answers as stub_gh does.
  cat - "$STUB_FIXTURES/gh.sh" >"$STUB_FIXTURES/gh.next" <<'EOF'
printf '%s GH_CONFIG_DIR=<%s> GH_TOKEN=<%s> GITHUB_TOKEN=<%s>\n' "$1 $2" "${GH_CONFIG_DIR-unset}" \
  "${GH_TOKEN-unset}" "${GITHUB_TOKEN-unset}" >>"$STUB_CALLS/gh.env"
EOF
  mv "$STUB_FIXTURES/gh.next" "$STUB_FIXTURES/gh.sh"
  GH_CONFIG_DIR=$HOME/.config/agent-team/gh-worker GH_TOKEN=session-token GITHUB_TOKEN=session-token \
    run_bin -0 team-merge T14
  assert_equal "$(merged_events | wc -l)" 1
  # Each gh call, the merge among them, ran with all three unset.
  assert_equal "$(grep -c '^pr merge ' "$STUB_CALLS/gh.env")" 1
  assert_equal "$(wc -l <"$STUB_CALLS/gh.env")" "$(stub_calls gh | wc -l)"
  assert_equal "$(grep -v ' GH_CONFIG_DIR=<unset> GH_TOKEN=<unset> GITHUB_TOKEN=<unset>$' "$STUB_CALLS/gh.env")" ""
}

# The task's opened event names the story <id>, as team-open --story logs it: story_of <id>
story_of() {
  jq -c --arg s "$1" 'if .event == "opened" then .story = $s else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
}

@test "a merge marks the task's story done with the PR in the project's backlog, naming the file to commit" {
  local file=$TEAM_HOME/projects/proj/backlog/E40-history/F01-the-markets/S02-every-write.md
  backlog_story proj E40-history/F01-the-markets/S02-every-write.md E40/F01/S02 ready "[71]"
  story_of E40/F01/S02
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: marked E40/F01/S02 done with PR 5 in projects/proj/backlog/E40-history/F01-the-markets/S02-every-write.md; the next checkpoint commits it"
  # Only the front matter changes.
  assert_equal "$(cat "$file")" "---
id: E40/F01/S02
title: A story
type: story
status: done
blocked_by: []
pr: [71, 5]
---

## What to build

status: ready
pr: []"
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" --check
}

@test "the story's pr list keeps its own style, an empty one takes the bare number, and a story that reads so already is left as it is" {
  local dir=$TEAM_HOME/projects/proj/backlog/E9-x/F1-y
  story_of E9/F1/S1
  backlog_story proj E9-x/F1-y/S1-z.md E9/F1/S1 in-progress "[#66, #67]"
  run_bin -0 team-merge T14
  assert_equal "$(sed -n 's/^\(status\|pr\): //p' "$dir/S1-z.md" | head -n 2 | paste -sd ' ')" "done [#66, #67, #5]"

  backlog_story proj E9-x/F1-y/S1-z.md E9/F1/S1 ready "[]"
  green_pr
  run_bin -0 team-merge T14
  assert_equal "$(sed -n 's/^\(status\|pr\): //p' "$dir/S1-z.md" | head -n 2 | paste -sd ' ')" "done [5]"

  green_pr
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: E9/F1/S1 reads done with PR 5 already in projects/proj/backlog/E9-x/F1-y/S1-z.md"
  assert_equal "$(sed -n 's/^\(status\|pr\): //p' "$dir/S1-z.md" | head -n 2 | paste -sd ' ')" "done [5]"
}

@test "a story that cannot be marked is said on stderr, and the merge stands" {
  story_of E40/F01/S02
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: PR #5 is merged, but its story E40/F01/S02 is not marked done: proj's backlog has no story E40/F01/S02 (a file projects/proj/backlog/E40-*/F01-*/S02-*.md whose id is E40/F01/S02)"
  assert_equal "$(merged_events | wc -l)" 1

  local file=$TEAM_HOME/projects/proj/backlog/E40-h/F01-m/S02-w.md
  backlog_story proj E40-h/F01-m/S02-w.md E40/F01/S02 ready "#71"
  green_pr
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: PR #5 is merged, but its story E40/F01/S02 is not marked done: its pr: line is no [...] list: pr: #71"
  assert_equal "$(sed -n 's/^status: //p' "$file" | head -n 1)" ready
}

@test "a task with no story changes no backlog file" {
  backlog_story proj E40-h/F01-m/S02-w.md E40/F01/S02
  run_bin -0 --separate-stderr team-merge T14
  [[ $stderr != *story* ]]
  assert_equal "$(sed -n 's/^status: //p' "$TEAM_HOME/projects/proj/backlog/E40-h/F01-m/S02-w.md" | head -n 1)" ready
}

# T14's worktree becomes $wt, on this machine, with an empty tickets/ in its task directory, so
# team-tickets reads T14's tickets from it: in_worktree
in_worktree() {
  wt=$BATS_TEST_TMPDIR/wt
  mkdir -p "$wt/.scratch/task/tickets"
  jq -c --arg wt "$wt" 'if .event == "opened" then .worktree = $wt else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
}

# A ticket of T14 in phase <phase>, finished (a ticket-done of it logged) when asked: ticket <NN>
# <phase> [finished]
ticket() {
  printf '# %s\n\n**Blocked by:** None\n\n**Phase:** %s\n' "$1" "$2" >"$wt/.scratch/task/tickets/$1-part.md"
  [[ ${3:-} != finished ]] || event T14 ticket-done "{ticket: \"$1\", commits: [\"abc1234\"]}"
}

@test "a merge names the phases with a ticket not done as phases_left, so a part merged reads merged-part" {
  in_worktree
  ticket 01 1 finished
  ticket 02 1 finished
  ticket 03 2 finished
  ticket 04 2
  ticket 05 2
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c .phases_left)" "[2]"
  stub_reply claude "[]"
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -r .phase <<<"$output")" merged-part
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" --check
}

@test "the last part's merge, every ticket done, names no phases left and reads merged" {
  in_worktree
  ticket 01 1 finished
  ticket 02 2 finished
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -c .phases_left)" "[]"
  stub_reply claude "[]"
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -r .phase <<<"$output")" merged
}

@test "two tickets one builder built and delivered in one PR, with no DONE <NN>, merge as the whole task: no phases left, merged, the sweep says close it, and --fill launches nothing" {
  in_worktree
  # T515's shape: two tickets with no Phase: line, the second blocked by the first, both ticked by
  # the one builder, whose PR teamd logs from its report.
  printf '# 01\n\nBlocked by: None\n\n- [x] the doc\n' >"$wt/.scratch/task/tickets/01-doc.md"
  printf '# 02\n\nBlocked by: 01\n\n- [x] the check\n' >"$wt/.scratch/task/tickets/02-check.md"
  event T14 plan-approved '{by: "coordinator"}'
  event T14 launch "{role: \"builder\", session: \"b0000001\", worktree: \"$wt\", toolkits: [], project: \"proj\",
    branch: \"feat/T14-tooling\", machine: \"m\", brief: \"brief\"}"
  # The PR report's events as teamd appends them, the PR carrying both ticked tickets, at 02:00 with
  # the fixture's other events, an hour before Daniel's word.
  local ticket report=', report_id: "20261022T020000Z-0a1b2c"'
  for ticket in 01 02; do
    event T14 ticket-done "{ticket: \"$ticket\", commits: [\"$head\"], pr: \"https://github.com/owner/proj/pull/5\"$report}"
  done
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\"$report}"
  run_bin -0 team-tickets T14
  assert_equal "$output" "$(printf '%s\n' "01 done    doc" "02 done    check")"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c .phases_left)" "[]"
  stub_reply claude "[]"
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -r .phase <<<"$output")" merged
  # The sweep tells the task to close, where a merged part had it start a phase already built.
  run_bin -1 team-sweep
  assert_equal "$output" "T14 no-worker: merged and not closed, with no live worker (latest T14-builder b0000001); next: close it with team-close T14"
  # And --fill finds every ticket done, launching no builder.
  run_bin -0 team-next T14 --fill
  assert_equal "$output" "phase 1's tickets are all done: its deliverer comes from the last ticket's DONE"
  assert_equal "$(jq -c 'select(.event == "launch") | .session' "$TEAM_HOME/ledger.jsonl")" '"b0000001"'
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "--bg")')" ""
  check_passes_unchained
}

# T14 as a small task whose approved plan is the coordinator's plan.md alone, as the coordinator
# approves one before the builder is launched, then its <role> (builder by default) launched and
# writing one ticket, never a ticket-done: small_task_with_own_ticket [<role>]
small_task_with_own_ticket() {
  in_worktree
  jq -c 'if .event == "opened" then .path = "small" else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 plan-approved '{by: "coordinator", plan: {"tasks/T14/plan.md": "0a1b2c3d"}}'
  event T14 launch "{role: \"${1:-builder}\", session: \"b0000001\", worktree: \"$wt\", toolkits: [], project: \"proj\",
    branch: \"feat/T14-tooling\", machine: \"m\", brief: \"brief\"}"
  printf '# 01\n\nBlocked by: None\n\n- [ ] wait for the exit\n' >"$wt/.scratch/task/tickets/01-wait-for-exit.md"
}

@test "a small task with no approved ticket plan merges whole whatever tickets its builder wrote: no phases left, so it reads merged" {
  small_task_with_own_ticket
  run_bin -0 team-tickets T14
  assert_equal "$output" "01 ready   wait-for-exit"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c 'has("phases_left")')" false
  [[ $stderr != *tickets* ]]
  stub_reply claude "[]"
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -r .phase <<<"$output")" merged
}

# team queue list's sections, past its room and summary lines and the blank line after them, run
# from a copy of the code whose team-capacity has no plan to read, which is no room and no failure,
# as tests/team-queue.bats does: queue_sections
queue_sections() {
  local code=$BATS_TEST_TMPDIR/queue-code
  if [[ ! -d $code ]]; then
    mkdir -p "$code"
    copy_bin "$code/bin"
    cp -R "$REPO_ROOT/settings" "$code/"
    shared_make stub "$REPO_ROOT/tests/helpers/stub"
    ln -f "$BATS_RUN_TMPDIR/shared/stub" "$code/bin/team-capacity"
    stub_script team-capacity <<'SH'
echo "no plan here" >&2
exit 1
SH
  fi
  teamd_test_stop
  "$code/bin/team" queue list | sed '1,/^$/d'
}

@test "a queue item waiting on a small task's merge is ready once it merges whole, whatever ticket its builder wrote" {
  small_task_with_own_ticket
  printf '# a body\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose next-item --project proj --summary "next" --body "$BATS_TEST_TMPDIR/body.md" \
    --priority 2 --size S --after "T14 merged"
  run_bin -0 team queue approve next-item --by coordinator --reason "a test's"
  assert_contains "$(queue_sections)" "- next-item (proj, priority 2, S): next; waits for T14 merged"
  run_bin -0 team-merge T14
  assert_equal "$(queue_sections)" "## Ready, ranked

1. next-item (proj, priority 2, S): next"
}

@test "a small task whose planner's spec.md was approved and then withdrawn still has a ticket plan, so its merge on Daniel's head word names the phase left" {
  small_task_with_own_ticket planner
  event T14 plan-approved '{by: "coordinator", plan: {"tasks/T14/plan.md": "0a1b2c3d", ".scratch/task/spec.md": "4e5f6a7b"}}'
  event T14 plan-approval-withdrawn '{by: "Daniel", message: "1562661774950400001"}'
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -c .phases_left)" "[1]"
}

@test "a small task approved again with a spec.md its builder wrote has no ticket plan, so it merges whole" {
  small_task_with_own_ticket
  event T14 plan-approval-withdrawn '{by: "Daniel", message: "1562661774950400001"}'
  event T14 plan-approved '{by: "Daniel", ask: "plan-T14", message: "1562661774950400002", plan: {"tasks/T14/plan.md": "0a1b2c3d", ".scratch/task/spec.md": "4e5f6a7b"}}'
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -c 'has("phases_left")')" false
}

@test "a small task whose approved plan names its planner's spec.md has a ticket plan, so a ticket not done keeps its merge a part" {
  small_task_with_own_ticket planner
  event T14 plan-approved '{by: "coordinator", plan: {"tasks/T14/plan.md": "0a1b2c3d", ".scratch/task/spec.md": "4e5f6a7b"}}'
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -c .phases_left)" "[1]"
  stub_reply claude "[]"
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -r .phase <<<"$output")" merged-part
}

@test "a task with no tickets logs no phases_left" {
  in_worktree
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c 'has("phases_left")')" false
  [[ $stderr != *tickets* ]]
}

@test "tickets team-tickets cannot read are a line on stderr, and the merge goes on with no phases_left" {
  in_worktree
  printf '# 01\n\nno blockers line\n' >"$wt/.scratch/task/tickets/01-part.md"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: cannot read T14's tickets (team-tickets: $wt/.scratch/task/tickets/01-part.md: no Blocked by: line; write 'Blocked by: None' or 'Blocked by: 01, 03'), so its merged names no phases left"
  assert_equal "$(merged_events | jq -c '[.pr, has("phases_left")]')" "[5,false]"
}

@test "a merged PR leaves the inbox teamd writes to waiting.md" {
  # Reviewed at the head and not yet approved, the PR waits on Daniel.
  jq -c 'select(.event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 review '{head: "a1b2c3d4", verdict: "pass"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | head -n 1)" \
    "- **1** T14 The tooling: ready to merge at a1b2c3d <https://github.com/owner/proj/pull/5> - unblocks 2 (1 task, 1 PR)"
  event T14 merge-approved '{url: "https://github.com/owner/proj/pull/5", message: "1562661774950400000", head: "a1b2c3d4"}'
  run_bin -0 --separate-stderr team-merge T14
  [[ $stderr != *"waiting.md"* ]]
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "the merged event is on origin when the merge ends, and when the steps after it fail" {
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  local team_origin tip
  team_origin=$(hold_lease home-pc)
  tip=$(git -C "${team_origin:?}" rev-parse dev)
  run_bin -0 --separate-stderr team-merge T14
  [[ $stderr != *"not on origin"* ]]
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev^)" "$tip"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: ledger T14 merged"
  assert_equal "$(git -C "${team_origin:?}" diff-tree -r --no-commit-id --name-only dev)" "ledger.jsonl"
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | jq -c 'select(.event == "merged") | del(.ts, .v, .writer, .prev)')" "$(merged_events)"

  # The story cannot be marked, after the merge.
  merge_again
  story_of E40/F01/S02
  tip=$(git -C "${team_origin:?}" rev-parse dev)
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "its story E40/F01/S02 is not marked done"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: ledger T14 merged"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev^)" "$tip"
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | jq -c 'select(.event == "merged") | del(.ts, .v, .writer, .prev)')" "$(merged_events)"
}

@test "the merge writes no waiting.md, which teamd keeps, so one that cannot be written leaves the merge standing and unsaid" {
  waiting_unwritable
  run_bin -0 --separate-stderr team-merge T14
  [[ $stderr != *"waiting.md"* && -d $TEAM_HOME/waiting.md ]]
  assert_equal "$(merged_events | wc -l)" 1
}

@test "the message is read back through team word read's door, never by team-merge with the bot token" {
  run_bin -0 team-merge T14
  assert_equal "$(reads)" "1563 1562661774950400000"
  assert_equal "$(stub_calls curl | jq -c 'select(.[-1] | test("/messages/[0-9]+$"))')" ""
  [[ $output != *"$FAKE_DISCORD_TOKEN"* ]]
}

@test "Daniel's word in #coordinator counts when it is not in the task's thread" {
  approved_by 757 1562486564871995482
  run_bin -0 team-merge T14
  assert_equal "$(reads)" "1563 1562661774950400000
1562486564871995482 1562661774950400000"
  assert_equal "$(merged_events | jq -r .by)" "Discord message 1562661774950400000 in #coordinator 1562486564871995482, from daniel (757)"
}

@test "a task without a thread has its word looked up in #coordinator only" {
  jq -c 'select(.event != "conversation")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  approved_by 757 1562486564871995482
  run_bin -0 team-merge T14
  assert_equal "$(reads | tail -n 1)" "1562486564871995482 1562661774950400000"
}

@test "the PR is the latest pr event, or --pr naming one of the task's pr events" {
  event T14 pr '{url: "https://github.com/owner/proj/pull/6", head: "b2c3d4e5", project: "proj"}'
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: T14 cannot merge PR #6, so nothing changed:"
  no_merge_call

  : >"$STUB_CALLS/gh.log"
  run_bin -0 team-merge T14 --pr https://github.com/owner/proj/pull/5/
  assert_equal "$(merged_events | jq -r .pr)" 5

  run_bin -1 --separate-stderr team-merge --pr https://github.com/owner/proj/pull/7 T14
  assert_equal "$stderr" "team-merge: https://github.com/owner/proj/pull/7 is not one of T14's pr events:
  https://github.com/owner/proj/pull/5
  https://github.com/owner/proj/pull/6"
}

# run_bin runs a copy of bin/ whose moves table (bin/lib/repo-moves.json) has proj's repo moved to
# owner/proj from old-owner/proj, and the ledger names PR #5 under the old owner, as one logged
# before the move does: proj_moved
proj_moved() {
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/moved-code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm -f "$CODE_CHECKOUT/bin/lib/repo-moves.json"
  echo '{"moves": [{"from": "old-owner/proj", "to": "owner/proj", "on": "2026-11-14"}]}' \
    >"$CODE_CHECKOUT/bin/lib/repo-moves.json"
  sed -i 's#https://github.com/owner/proj/#https://github.com/old-owner/proj/#g' "$TEAM_HOME/ledger.jsonl"
}

@test "--pr under either owner of a moved repo picks the PR logged under the other, with the registry under either, and merged carries the URL under the new" {
  proj_moved
  local registry url
  for registry in owner/proj old-owner/proj; do
    sed -i "s#^repo = .*#repo = \"$registry\"#" "$TEAM_HOME/projects.toml"
    for url in https://github.com/old-owner/proj/pull/5 https://github.com/Old-Owner/proj/pull/5/ https://github.com/owner/proj/pull/5; do
      merge_again
      run_bin -0 team-merge T14 --pr "$url"
      assert_equal "$(merged_events | jq -r '"\(.pr) \(.url)"')" "5 https://github.com/owner/proj/pull/5"
      # gh reads and merges the PR under the new owner alone.
      assert_equal "$(stub_calls gh | jq -r '.[] | select(test("/"))' | grep -c old-owner)" 0
    done
  done
  run_bin -1 --separate-stderr team-merge T14 --pr https://github.com/old-owner/proj/pull/7
  assert_equal "$stderr" "team-merge: https://github.com/owner/proj/pull/7 is not one of T14's pr events:
  https://github.com/owner/proj/pull/5"
}

@test "no merge-approved for the PR is refused without asking Discord" {
  jq -c 'if .event == "merge-approved" then .url = "https://github.com/owner/proj/pull/6" else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  refused "no merge-approved event for https://github.com/owner/proj/pull/5: Daniel's word is not recorded"
  assert_equal "$(stub_calls curl)" ""
}

@test "an approval of a PR with the same number in another repo, or naming only the number, does not count" {
  jq -c 'select(.event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 pr '{url: "https://github.com/other/repo/pull/5", head: "b2c3d4e5"}'
  event T14 merge-approved '{url: "https://github.com/other/repo/pull/5", message: "1562661774950400000"}'
  event T14 merge-approved '{pr: 5, message: "1562661774950400000"}'
  run_bin -1 --separate-stderr team-merge T14 --pr https://github.com/owner/proj/pull/5
  assert_contains "$stderr" "  no merge-approved event for https://github.com/owner/proj/pull/5: Daniel's word is not recorded"
  no_merge_call
  assert_equal "$(stub_calls curl)" ""
}

@test "an approval sent before the PR's pr event is refused once the door has read it back" {
  # 1562631575961600000 is 01:00, an hour before the pr event at 02:00.
  jq -c 'if .event == "merge-approved" then .message = "1562631575961600000" else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  daniel_said 1562631575961600000 1563 "merge it"
  refused "message 1562631575961600000 was sent before 2026-10-22T02:00:00Z, the pr event of https://github.com/owner/proj/pull/5, so it is not Daniel's word on this PR"
  assert_equal "$(reads)" "1563 1562631575961600000"
  assert_equal "$(stub_calls curl)" ""
}

@test "Daniel's word on a head merges the PR at that head" {
  moved_head
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .head)" "$approved"
}

@test "Daniel's word on a fix head a review logged, though no pr event did, merges the PR at that head" {
  # The pr event at A, findings, then the fix B, reviewed and passed with no new pr event.
  moved_head own
  jq -c 'select(.event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  review "$approved" findings
  review "$head" pass
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$head\"}"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .head)" "$head"
}

@test "Daniel's word is timed against the first event that logged its head, a review included" {
  moved_head own
  jq -c 'select(.event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  # The review of B at 03:30, after the message at 03:00; a pr event of B after it does not move it.
  ledger_line --arg h "$head" '{ts: "2026-10-22T03:30:00Z", task: "T14", event: "review", verdict: "pass", head: $h}'
  ledger_line --arg h "$head" '{ts: "2026-10-22T04:00:00Z", task: "T14", event: "pr", url: "https://github.com/owner/proj/pull/5", head: $h}'
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$head\"}"
  refused "message 1562661774950400000 was sent before 2026-10-22T03:30:00Z, the review event of https://github.com/owner/proj/pull/5 at ${head:0:7}, so it is not Daniel's word on this PR"
  assert_equal "$(stub_calls curl)" ""
}

@test "Daniel's word holds through a conflicted merge of the base whose passing review was logged after it" {
  moved_head conflict
  review "$head" pass
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .head)" "$head"
}

@test "Daniel's word holds through clean merges of the base with no review after it" {
  moved_head base base
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.head, .approval] | join(" ")')" "$head head"
}

@test "a conflicted merge of the base after Daniel's word with no passing review of it logged after the word is refused, naming why" {
  moved_head conflict
  review "$approved" pass
  review "$head" findings
  refused "the merges of the base since Daniel's word on ${approved:0:7} are not clean: ${head:0:7} conflicted when merged" \
    "the head ${head:0:7} is ${approved:0:7}, Daniel's word, with merges of the base, but no passing review of ${head:0:7} is logged after the word: review it, or ask again"
  [[ $stderr == *"not clean: ${head:0:7} conflicted when merged"$'\n'"  the head ${head:0:7} is ${approved:0:7}"* ]]
  # A pass logged before the word does not count either.
  jq -c 'select(.event != "review" and .event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  review "$head" pass
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$approved\"}"
  refused "the merges of the base since Daniel's word on ${approved:0:7} are not clean: ${head:0:7} conflicted when merged" \
    "the head ${head:0:7} is ${approved:0:7}, Daniel's word, with merges of the base, but no passing review of ${head:0:7} is logged after the word: review it, or ask again"
}

@test "an evil merge of the base, one with a change of its own, after Daniel's word needs a passing review logged after the word" {
  moved_head base evil
  refused "the merges of the base since Daniel's word on ${approved:0:7} are not clean: ${head:0:7} changes more than the merge of its parents" \
    "the head ${head:0:7} is ${approved:0:7}, Daniel's word, with merges of the base, but no passing review of ${head:0:7} is logged after the word: review it, or ask again"
  review "$head" pass
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .head)" "$head"
}

@test "a clean merge of the base after Daniel's word is refused when a review logged after the word found something" {
  moved_head base
  ledger_line --arg h "$head" '{ts: "2026-10-22T05:00:00Z", task: "T14", event: "review", verdict: "findings", head: $h}'
  refused "the review of the head ${head:0:7} at 2026-10-22T05:00:00Z, logged after Daniel's word, found something, so the merges of the base since it need a passing review" \
    "the head ${head:0:7} is ${approved:0:7}, Daniel's word, with merges of the base, but no passing review of ${head:0:7} is logged after the word: review it, or ask again"
  [[ $stderr != *"not clean"* ]]
  # A pass after it holds, as before.
  review "$head" pass
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .head)" "$head"
}

@test "a clean merge of the base after Daniel's word holds though another repository's review logged after the word found something" {
  moved_head base
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T14", event: "launch", role: "reviewer", session: "r0000009", project: "other"}'
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T14", event: "review", verdict: "findings", head: "1234567"}'
  ledger_line '{ts: "2026-10-22T05:00:00Z", task: "T14", event: "done", role: "reviewer", session: "r0000009"}'
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .head)" "$head"
}

@test "Daniel's word holds through a conflicted merge whose passing review was logged after it, then a clean catch-up" {
  moved_head conflict base
  local rereviewed
  rereviewed=$(git -C "${HOME:?}/projects/proj" rev-parse "$head^1")
  review "$rereviewed" pass
  caught_up "$rereviewed"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.head, .approval] | join(" ")')" "$head head"
}

@test "a catch-up after a conflicted merge is refused when that merge's review failed, came before the word, or git shows the catch-up is not clean" {
  moved_head conflict base
  local rereviewed why
  rereviewed=$(git -C "${HOME:?}/projects/proj" rev-parse "$head^1")
  why="the merges of the base since Daniel's word on ${approved:0:7} are not clean: ${rereviewed:0:7} conflicted when merged"
  # A failing review, or a pass the findings of a later review replaced.
  review "$rereviewed" findings
  caught_up "$rereviewed"
  refused "$why"
  review "$rereviewed" pass
  review "$rereviewed" findings
  refused "$why"
  # A pass logged before the word.
  jq -c 'select(.event != "review" and .event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  review "$rereviewed" pass
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$approved\"}"
  refused "$why"
}

@test "a caught-up event is checked against git: a head with a merge of its own past the rereviewed one is refused" {
  moved_head conflict conflict
  local rereviewed why
  rereviewed=$(git -C "${HOME:?}/projects/proj" rev-parse "$head^1")
  review "$rereviewed" pass
  # The ledger says the second merge was clean, and it was not.
  caught_up "$rereviewed"
  refused "the merges of the base since Daniel's word on ${approved:0:7} are not clean: ${rereviewed:0:7} conflicted when merged"
}

@test "a commit of the PR's own after Daniel's word is refused naming it, even with a passing review" {
  moved_head base own base
  review "$head" pass
  refused "the head moved past Daniel's word with ${own:0:7}: ask again"
}

@test "a head that does not hold the one Daniel's word named is refused" {
  moved_head
  jq -c 'if .event == "pr" or .event == "merge-approved" then .head = "0123456789abcdef0123456789abcdef01234567" else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  review "$head" pass
  refused "the head ${head:0:7} does not hold 0123456, the head Daniel's word named: ask again"
}

@test "on agent-team Daniel's word carries through a fix commit whose rereview passed clean, logging carried" {
  carry_case
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.head, .approval, .carried] | join(" ")')" "$head head $approved"
  assert_equal "$(word_refusals)" ""
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "on agent-team Daniel's word does not carry unless the fix's latest review passed after the word" {
  worded_fix
  carry_refused "no review of the head ${head:0:7} is logged, so no reviewer has passed it"
  reviewed "$head" pass
  reviewed "$head" findings
  carry_refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, is findings, not pass"
  unreviewed
  reviewed "$approved" pass
  reviewed "$head" pass
  word_again
  carry_refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, was logged before Daniel's word: review it again, or ask again"
}

@test "on agent-team Daniel's word does not carry when either head's review named a guarded area" {
  worded_fix
  reviewed "$head" pass '{guarded: ["guardrails"]}'
  carry_refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, found the change touching guarded areas: guardrails"
  unreviewed
  reviewed "$approved" pass '{guarded: ["secrets"]}'
  reviewed "$head" pass
  carry_refused "the latest review of the head ${approved:0:7}, at 2026-10-22T02:00:00Z, found the change touching guarded areas: secrets"
}

@test "on agent-team Daniel's word does not carry when any review of the task counted a security or real-data finding, or logged no counts" {
  worded_fix
  # Before the word, though every latest review passed clean.
  unreviewed
  reviewed "$approved" findings '{findings: {security: 1, "real-data": 0}}'
  reviewed "$approved" pass
  word_again
  reviewed "$head" pass
  carry_refused "the review of the head ${approved:0:7}, at 2026-10-22T02:00:00Z, counted 1 security finding: such a finding on the task, even fixed, comes back to Daniel"
  unreviewed
  reviewed "$approved" pass
  reviewed "$head" findings '{findings: {security: 0, "real-data": 2}}'
  reviewed "$head" pass
  carry_refused "the review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, counted 2 real-data findings: such a finding on the task, even fixed, comes back to Daniel"
  unreviewed
  reviewed "$approved" pass
  event T14 review "{verdict: \"pass\", head: \"$head\", guarded: []}"
  carry_refused "the review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, logged no finding counts, so whether it found a security or real-data issue is not known"
}

@test "on agent-team Daniel's word does not carry when the fix touches the short list, or the head his word named did" {
  carry_case bin/team-merge
  carry_refused "bin/team-merge is a guarded path (guardrails): a change there comes back to Daniel"
  # The word's head renames a short-list file away, which the fix's diff no longer shows.
  local primary=$HOME/projects/proj
  git -C "${primary:?}" checkout -q dev
  mkdir -p "$primary/roles"
  echo "a role" >"$primary/roles/builder.md"
  git -C "${primary:?}" add roles/builder.md
  git -C "${primary:?}" commit -q -m "feat: a role"
  git -C "${primary:?}" push -q origin dev
  git -C "${primary:?}" checkout -q feat/T14-tooling
  git -C "${primary:?}" reset -q --hard dev
  git -C "${primary:?}" mv roles/builder.md notes.md
  git -C "${primary:?}" commit -q -m "feat: A again"
  word_names "$(git -C "${primary:?}" rev-parse HEAD)"
  git -C "${primary:?}" push -q -f origin feat/T14-tooling
  : >"$TEAM_HOME/ledger.jsonl"
  event T14 opened '{project: "agent-team", path: "feature", type: "feat", title: "The tooling",
    branch: "feat/T14-tooling", base: "dev", base_sha: "0123456", worktree: "/w/1"}'
  event T14 conversation '{conversation: "1563"}'
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$approved\", project: \"agent-team\"}"
  word_again
  reviewed "$approved" pass
  own_commit src/fix.py
  reviewed "$head" pass
  carry_refused "at ${approved:0:7}, the head Daniel's word named: roles/builder.md, renamed to notes.md, is a guarded path (guardrails): a change there comes back to Daniel"
}

@test "on agent-team Daniel's word does not carry while the default word is withdrawn for the task or a trip stands" {
  carry_case
  event T14 merge-default-withdrawn '{scope: "task", message: "1562692000000000100", channel: "1563"}'
  carry_refused "Daniel's word does not carry through own commits while the default word is off: the default word was withdrawn for T14 at 2026-10-22T02:00:00Z in Discord message 1562692000000000100, and not given back since"
  event T9 merge-breaker-tripped '{scope: "agent-team", url: "https://github.com/owner/proj/pull/3",
    merge: "0123456789abcdef0123456789abcdef01234567", merged_at: "2026-10-21T00:00:00Z",
    revert: "fedcba9876543210fedcba9876543210fedcba98", reverted_at: "2026-10-22T00:00:00Z"}'
  carry_refused "Daniel's word does not carry through own commits while the default word is off: the circuit breaker tripped for project agent-team at 2026-10-22T02:00:00Z: fedcba9 reverted https://github.com/owner/proj/pull/3, merged unattended at 2026-10-21T00:00:00Z, within 7 days; Daniel gives the default word back with merge-default-restored"
}

@test "on agent-team Daniel's word does not carry through a merge of another branch" {
  worded_fix
  local primary=$HOME/projects/proj other
  git -C "${primary:?}" checkout -q -b other dev
  git -C "${primary:?}" commit -q --allow-empty -m "feat: another branch"
  git -C "${primary:?}" push -q origin other
  git -C "${primary:?}" checkout -q feat/T14-tooling
  git -C "${primary:?}" merge -q --no-ff -m "Merge branch 'other'" other
  other=$(git -C "${primary:?}" rev-parse HEAD)
  git -C "${primary:?}" push -q origin feat/T14-tooling
  git -C "${primary:?}" checkout -q dev
  pr_head "$other" a.txt src/fix.py
  reviewed "$head" pass
  refused "the head moved past Daniel's word with ${other:0:7}, a merge of something other than dev: ask again"
  assert_equal "$(jq -r .word <<<"$refusals")" carried
}

@test "on agent-team a word that carries does not after a force-push or a rebase, and the refusal is logged once for the head" {
  carry_case
  local primary=$HOME/projects/proj
  git -C "${primary:?}" commit -q --allow-empty -m "feat: another task on dev"
  git -C "${primary:?}" push -q origin dev
  git -C "${primary:?}" checkout -q feat/T14-tooling
  git -C "${primary:?}" rebase -q dev
  local rewritten
  rewritten=$(git -C "${primary:?}" rev-parse HEAD)
  git -C "${primary:?}" push -q -f origin feat/T14-tooling
  git -C "${primary:?}" checkout -q dev
  pr_head "$rewritten" a.txt src/fix.py
  reviewed "$head" pass
  local moved="the head ${head:0:7} does not hold ${approved:0:7}, the head Daniel's word named: ask again"
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  $moved"
  assert_equal "$(word_refusals)" "$(jq -cn --arg h "$head" --arg a "$approved" --arg r "$moved" '{task: "T14", event: "merge-word-refused",
    url: "https://github.com/owner/proj/pull/5", head: $h, word: "carried", carried: $a, reasons: [$r]}')"
  # Once per head: a run again says the same and logs nothing more.
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  $moved"
  assert_equal "$(word_refusals | wc -l)" 1
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "on agent-team a --holds run logs no refused carry, and one whose append fails says the readers still offer the merge" {
  carry_case bin/team-merge
  run_bin -1 --separate-stderr team-merge T14 --holds "$head"
  assert_equal "$(word_refusals)" ""
  chmod a-w "$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team-merge T14
  chmod u+w "$TEAM_HOME/ledger.jsonl"
  assert_contains "$stderr" "  bin/team-merge is a guarded path (guardrails): a change there comes back to Daniel"
  assert_contains "$stderr" "(Daniel's word does not hold for ${head:0:7}, and its refusal was not logged, so the readers still offer the merge ("
  assert_equal "$(word_refusals)" ""
}

@test "on agent-team a word carries through a fix commit and the clean catch-up of the base after its review" {
  carry_case
  local primary=$HOME/projects/proj from=$head caught
  git -C "${primary:?}" commit -q --allow-empty -m "feat: another task on dev"
  git -C "${primary:?}" push -q origin dev
  git -C "${primary:?}" checkout -q feat/T14-tooling
  git -C "${primary:?}" merge -q --no-ff -m "Merge origin/dev" dev
  git -C "${primary:?}" push -q origin feat/T14-tooling
  caught=$(git -C "${primary:?}" rev-parse HEAD)
  git -C "${primary:?}" checkout -q dev
  pr_head "$caught" a.txt src/fix.py
  caught_up "$from"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.head, .approval, .carried] | join(" ")')" "$head head $approved"
}

@test "on agent-team a split proof audit refuses a carried word, and the word at the proof's own head merges past it" {
  worded_fix
  local primary=$HOME/projects/proj
  own_commit docs/proofs/scan.md "$(proof_text T14 a.txt)"
  as_optimize
  git -C "${primary:?}" checkout -q feat/T14-tooling
  wt=$primary
  proof_audit T14 docs/proofs/scan.md neither
  git -C "${primary:?}" checkout -q dev
  reviewed "$head" pass
  carry_refused "the audit of docs/proofs/scan.md is split: Daniel's word does not carry through own commits past it: ask again"
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$head\"}"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .carried] | join(" ")')" "head "
}

@test "on agent-team a carried word whose message the door cannot read back now is refused and logs nothing" {
  carry_case
  local access=$HOME/.claude/channels/discord/access.json before
  cp "$access" "$BATS_TEST_TMPDIR/access"
  echo '{"allowFrom": "757"}' >"$access"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  cp "$BATS_TEST_TMPDIR/access" "$access"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .carried)" "$approved"
}

@test "on agent-team a PR queued on a carried word, landed with no team-merge waiting after the default word was withdrawn, is logged as carried" {
  carry_case
  with_queue
  event T14 queued "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\"}"
  local primary=$HOME/projects/proj
  # The queue's landing: the branch merged into dev, then deleted.
  git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #5 from owner/feat/T14-tooling" feat/T14-tooling
  git -C "${primary:?}" push -q origin dev
  git -C "${primary:?}" push -q origin --delete feat/T14-tooling
  MERGE_SHA=$(git -C "${primary:?}" rev-parse HEAD)
  event T14 merge-default-withdrawn '{scope: "task", message: "1562692000000000100", channel: "1563"}'
  pr_field ".state = \"MERGED\" | .mergeCommit = {oid: \"$MERGE_SHA\"}"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.merge, .carried] | join(" ")')" "$MERGE_SHA $approved"
}

@test "on agent-team a PR queued on a carried word, landed unwatched while origin cannot be fetched, is still logged as carried" {
  carry_case
  with_queue
  event T14 queued "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\"}"
  event T14 merge-default-withdrawn '{scope: "task", message: "1562692000000000100", channel: "1563"}'
  MERGE_SHA=0123456789abcdef0123456789abcdef01234567
  pr_field ".state = \"MERGED\" | .mergeCommit = {oid: \"$MERGE_SHA\"}"
  git -C "${HOME:?}/projects/proj" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.merge, .carried] | join(" ")')" "$MERGE_SHA $approved"
}

@test "with the reviewer App off, or on another project, a commit of the branch's own still ends Daniel's word" {
  carry_case
  review_app_off
  local moved="the head moved past Daniel's word with ${own:0:7}: ask again"
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  $moved"
  # On the team's own project the refusal is logged with the App off too, so the readers ask.
  assert_equal "$(word_refusals | jq -r '.word + " " + (.reasons | join("; "))')" "carried $moved"
  review_app_on
  : >"$TEAM_HOME/ledger.jsonl"
  event T14 opened '{project: "conventioner", path: "feature", type: "feat", title: "The tooling",
    branch: "feat/T14-tooling", base: "dev", base_sha: "0123456", worktree: "/w/1"}'
  event T14 conversation '{conversation: "1563"}'
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$approved\", project: \"conventioner\"}"
  word_again
  reviewed "$approved" pass
  reviewed "$head" pass
  sed -i 's/^\[agent-team/[conventioner/' "$TEAM_HOME/projects.toml"
  scan_values_empty
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  $moved"
  # The ledger alone shows the word standing through the passing review of the new head, so the
  # refusal is logged here as on the team's own project, and the waiting list asks.
  run_bin -0 team inbox
  assert_contains "$(waiting_items_shown)" "ready to merge at ${head:0:7}"
  assert_equal "$(word_refusals | jq -r '.word + " " + (.reasons | join("; "))')" "carried $moved"
}

@test "Daniel's word at its own head that does not read back puts the PR on the waiting list" {
  moved_head
  passed
  local message=$DISCORD_STUB_DIR/message-1563-1562661774950400000.json
  jq '.edited_timestamp = "2026-10-22T05:00:00.000000+00:00"' "$message" >"$BATS_TEST_TMPDIR/message"
  cp "$BATS_TEST_TMPDIR/message" "$message"
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "message 1562661774950400000 was edited"
  run_bin -0 team inbox
  assert_contains "$(waiting_items_shown)" "ready to merge at ${head:0:7}"
  assert_equal "$(word_refusals | jq -r '.word + " " + .head')" "carried $head"
}

@test "Daniel's word at its own head that cannot be read now says to run again, though the default word is refused for good" {
  moved_head
  reviewed "$head" pass '{guarded: ["ci"]}'
  echo '{"allowFrom": "757"}' >"$HOME/.claude/channels/discord/access.json"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(tail -n 1 <<<"$stderr")" \
    "  (whether Daniel's word holds for ${head:0:7} cannot be told now: run team-merge T14 again once it can; ask nothing)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "Daniel's word on a head no pr event or review logged is refused without asking Discord" {
  moved_head
  jq -c 'if .event == "merge-approved" then .head = "0123456789abcdef0123456789abcdef01234567" else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  refused "merge-approved names the head 0123456, which no pr event of https://github.com/owner/proj/pull/5, nor a review since, logged: ask again on the PR's head"
  assert_equal "$(stub_calls curl)" ""
}

@test "Daniel's word sent before the pr event of the head it names is refused, though a later pr event logged another" {
  moved_head base
  # The pr event of A at 03:30, after the message at 03:00; one of the PR's head at 02:00.
  jq -c 'if .event == "pr" then .ts = "2026-10-22T03:30:00Z" else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\", project: \"proj\"}"
  review "$head" pass
  refused "message 1562661774950400000 was sent before 2026-10-22T03:30:00Z, the pr event of https://github.com/owner/proj/pull/5 at ${approved:0:7}, so it is not Daniel's word on this PR"
  assert_equal "$(stub_calls curl)" ""
}

@test "a legacy approval with no head holds for the PR's head, as before" {
  moved_head own
  jq -c 'if .event == "merge-approved" then del(.head) else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .head)" "$head"
}

@test "an approval whose message cannot be fetched is refused" {
  rm "$DISCORD_STUB_DIR/message-1563-1562661774950400000.json"
  refused "message 1562661774950400000 is not in the task's conversation or #coordinator"
}

@test "an answer from Discord that is not the approval's message does not count" {
  jq '.id = "1562661774950400001"' "$DISCORD_STUB_DIR/message-1563-1562661774950400000.json" >"$DISCORD_STUB_DIR/x" && mv "$DISCORD_STUB_DIR/x" "$DISCORD_STUB_DIR/message-1563-1562661774950400000.json"
  refused "door-discord could not read message 1562661774950400000: Discord's answer for message 1562661774950400000 in 1563 is not that message; nothing is logged"
}

@test "an approval whose message is not a Discord message id is refused without asking Discord" {
  jq -c 'if .event == "merge-approved" then .message = "1562661774950400000/../x" else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  refused "merge-approved names message '1562661774950400000/../x', which is not a Discord message id"
  assert_equal "$(stub_calls curl)" ""
}

@test "a word the re-check voided or deferred is refused naming that line, with no read of Discord, and one it confirmed holds again" {
  event T14 word-deferred '{word: "merge-approved/T14/1562661774950400000", reason: "door-discord is not connected"}'
  refused "merge-approved names Discord message 1562661774950400000, a word the re-check deferred at 2026-10-22T02:00:00Z, as Discord could not be read (door-discord is not connected): ask Daniel for the word again"
  assert_equal "$(reads)" ""
  event T14 word-confirmed '{word: "merge-approved/T14/1562661774950400000"}'
  event T14 word-voided '{word: "merge-approved/T14/1562661774950400000", reason: "edited"}'
  refused "merge-approved names Discord message 1562661774950400000, a word the re-check voided at 2026-10-22T02:00:00Z (edited): ask Daniel for the word again"
  assert_equal "$(reads)" ""
  jq -c 'select(.event != "word-voided")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-merge T14
  assert_equal "$(reads)" "1563 1562661774950400000"
}

@test "an approval by an author who is not Daniel is refused" {
  approved_by 999
  refused "message 1562661774950400000 is not Daniel's: its author is daniel (999)"
}

@test "an approval the door cannot check, its allowFrom not a list, is refused and nothing is logged" {
  echo '{"allowFrom": "757"}' >"$HOME/.claude/channels/discord/access.json"
  refused "door-discord could not read message 1562661774950400000: cannot read allowFrom from ~/.claude/channels/discord/access.json, so the source cannot be read; nothing is logged"
}

@test "a PR that is not open, is a draft or conflicts is refused" {
  pr_field '.state = "CLOSED"'
  refused "PR #5 is closed, not open"
  pr_field '.state = "OPEN" | .isDraft = true'
  refused "PR #5 is a draft"
  pr_field '.isDraft = false | .mergeable = "CONFLICTING"'
  refused "PR #5 conflicts with its base"
  pr_field '.mergeable = "UNKNOWN"'
  refused "GitHub has not worked out yet whether PR #5 conflicts with its base; try again in a minute"
}

@test "a PR whose body has an open box under ## Before the merge word is refused, naming the first, and one with none passes" {
  # GitHub keeps a body edited in the browser with CRLF line ends.
  pr_field '.body = "Changes.\r\n\r\n## Before the merge word\r\n\r\n- [x] done step\r\n- [ ] open step one\r\n- [ ] open step two\r\n"'
  refused "PR #5's body has steps before the merge word not done: - [ ] open step one; when each is done, tick it in the body and run team-merge again"
  [[ $stderr != *"open step two"* ]]
  local body
  # The section runs to the end of the body and no Markdown is read, so a later heading, an HTML
  # comment or fenced blocks after the heading hide no box.
  for body in \
    '## Notes\n' \
    '<!--\n## an old note\n-->\n' \
    '- ```\n  cmd\n  ```\n\n```\n# the check\n```\n'; do
    pr_field ".body = \"## Before the merge word\\n${body}- [ ] open step\\n\""
    refused "PR #5's body has steps before the merge word not done: - [ ] open step; when each is done, tick it in the body and run team-merge again"
  done
  # So a body that only quotes the heading and a box is refused too.
  pr_field '.body = "```\n## Before the merge word\n- [ ] an example\n```\n"'
  refused "PR #5's body has steps before the merge word not done: - [ ] an example; when each is done, tick it in the body and run team-merge again"
  # A second section of that name never hides the first one's open box.
  pr_field '.body = "## Before the merge word\n- [ ] open step\n## Before the merge word\n- [x] done step\n"'
  refused "PR #5's body has steps before the merge word not done: - [ ] open step; when each is done, tick it in the body and run team-merge again"

  for body in \
    'null' \
    '""' \
    '"## Test plan\n\n- [ ] not a merge step\n"' \
    '"## Test plan\n\n- [ ] not a merge step\n\n## Before the merge word\n\n- [x] done step\n- [X] another done step\n"'; do
    pr_field ".body = $body"
    run_bin -0 --separate-stderr team-merge T14 --holds "$head"
  done
  no_merge_call
}

@test "an attribution line in the PR's body is refused, naming the line, and a body without one passes" {
  pr_field '.body = "Adds a check.\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n"'
  refused "PR #5's body carries an attribution line: 🤖 Generated with [Claude Code](https://claude.com/claude-code); edit the body to drop it and run team-merge again"
  # A body edited in the browser keeps CRLF line ends.
  pr_field '.body = "Adds a check.\r\n\r\nGenerated with Claude Code\r\n"'
  refused "PR #5's body carries an attribution line: Generated with Claude Code; edit the body to drop it and run team-merge again"
  pr_field '.body = "Adds a check.\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n"'
  refused "PR #5's body carries an attribution line: Co-Authored-By: Claude <noreply@anthropic.com>"
  # The longer line Claude Code writes when it has session statistics, with and without its
  # memories.
  pr_field '.body = "Adds a check.\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code) (42% 3-shotted by claude-opus-5-5, 2 memories recalled)\n"'
  refused "PR #5's body carries an attribution line: 🤖 Generated with [Claude Code](https://claude.com/claude-code) (42% 3-shotted by claude-opus-5-5, 2 memories recalled)"
  pr_field '.body = "Adds a check.\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code) (42% 3-shotted by claude-opus-5-5)\n"'
  refused "PR #5's body carries an attribution line: 🤖 Generated with [Claude Code](https://claude.com/claude-code) (42% 3-shotted by claude-opus-5-5)"
  local body
  for body in \
    'null' \
    '"Adds a check.\n\nGenerated with Claude Code (see the docs) and more\n"' \
    '"Adds a check.\n\nA sentence that says it was generated with Claude Code, not a line of its own.\n"' \
    '"Adds a check.\n\nCo-Authored-By: Ada Lovelace <ada@example.com>\n"'; do
    pr_field ".body = $body"
    run_bin -0 --separate-stderr team-merge T14 --holds "$head"
  done
  no_merge_call
}

@test "a PR whose base is not the project's base is refused, so main never changes here" {
  pr_field '.baseRefName = "main"'
  refused "PR #5 targets main, not proj's base dev"
}

@test "a required check missing on the head is refused, whether the server or the project requires it" {
  checks '[{"name": "lint", "bucket": "pass", "state": "SUCCESS"},
    {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}]'
  refused "required check test is missing on the head"
  # On a base with no queue, a head behind its base gets no catch-up step: that is the queue's
  # alone.
  echo 3 >"$gh_dir/behind_by"
  refused "required check test is missing on the head"
  [[ $stderr != *team-catch-up* ]]
  # agent-review is required by the branch's protection, which gh pr checks --required cannot
  # show before it reports.
  checks '[{"name": "lint", "bucket": "pass", "state": "SUCCESS"},
    {"name": "test", "bucket": "pass", "state": "SUCCESS"}]'
  refused "required check agent-review is missing on the head" "agent-review is missing on the head, not success"
}

@test "a required check that has not passed is refused" {
  checks '[{"name": "test", "bucket": "fail", "state": "FAILURE"},
    {"name": "lint", "bucket": "pending", "state": "IN_PROGRESS"},
    {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}]'
  refused "required check lint has not passed on the head" "required check test has not passed on the head"
}

@test "any check failing or pending on the head is refused, required or not" {
  checks '[{"name": "test", "bucket": "pass", "state": "SUCCESS"},
    {"name": "lint", "bucket": "pass", "state": "SUCCESS"},
    {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"},
    {"name": "e2e", "bucket": "cancel", "state": "CANCELLED"},
    {"name": "deploy-preview", "bucket": "pending", "state": "QUEUED"}]'
  refused "checks failing on the head: e2e" "checks pending on the head: deploy-preview"
}

@test "agent-review not success on the head is refused" {
  checks '[{"name": "test", "bucket": "pass", "state": "SUCCESS"},
    {"name": "lint", "bucket": "pass", "state": "SUCCESS"},
    {"name": "agent-review", "bucket": "fail", "state": "FAILURE"}]'
  refused "agent-review is failure on the head, not success"
  # A skipped agent-review passes as a check but is not a review.
  checks '[{"name": "test", "bucket": "pass", "state": "SUCCESS"},
    {"name": "lint", "bucket": "pass", "state": "SUCCESS"},
    {"name": "agent-review", "bucket": "skipping", "state": "SKIPPED"}]'
  refused "agent-review is skipped on the head, not success"
}

@test "an attribution line in any commit of the PR is refused, naming the commit and the line" {
  jq -n --arg head "$head" '[
    {sha: "1111111111111111111111111111111111111111",
     commit: {message: "feat: one\n\nCo-Authored-By: Claude <noreply@anthropic.com>"}},
    {sha: $head, commit: {message: "test: two\n\nCo-Authored-By: Ada Lovelace <ada@example.com>"}}]' \
    >"$gh_dir/commits.json"
  refused "commit 1111111 (feat: one) carries an attribution line: Co-Authored-By: Claude <noreply@anthropic.com>"
  [[ $stderr != *"Ada Lovelace"* ]]
  [[ $stderr == *"team-clean-messages"* ]]
}

@test "commits read across pages are all checked, and a list that does not end at the head is refused" {
  jq -n --arg head "$head" '[{sha: "1111111111111111111111111111111111111111", commit: {message: "feat: one"}}],
    [{sha: $head, commit: {message: "test: two\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)"}}]' \
    >"$gh_dir/commits.json"
  refused "commit a1b2c3d (test: two) carries an attribution line: 🤖 Generated with [Claude Code](https://claude.com/claude-code)"
  echo '[{"sha": "1111111111111111111111111111111111111111", "commit": {"message": "feat: one"}}]' >"$gh_dir/commits.json"
  refused "the PR's commit list ends at 1111111, not at the head a1b2c3d, so not every commit could be checked"
}

@test "a head that moves between the reads is refused" {
  jq '.headRefOid = "b2c3d4e5f60718293a4b5c6d7e8f901234567890"' "$gh_dir/pr.json" >"$gh_dir/pr-again.json"
  refused "the head moved while it was read (a1b2c3d, then b2c3d4e); run team-merge again"
  # With another PR of the task, the reason names this one, as team-merge T14 alone takes the
  # latest.
  local url=https://github.com/owner/proj/pull/5
  second_pr
  run_bin -1 --separate-stderr team-merge T14 --pr "$url"
  assert_contains "$stderr" "  the head moved while it was read (a1b2c3d, then b2c3d4e); run team-merge T14 --pr $url again"
}

@test "a PR whose repo is not a registered project is refused" {
  event T14 pr '{url: "https://github.com/someone/else/pull/9", head: "a1b2c3d4"}'
  run_bin -1 team-merge T14
  assert_equal "$output" "team-merge: PR #9 is in someone/else, which is not a project in projects.toml, so it has no base or merge method"
  no_merge_call
}

@test "GitHub down is a refusal, never a merge" {
  stub_script gh <<'EOF'
echo "error connecting to api.github.com" >&2
exit 1
EOF
  refused "GitHub cannot be read: gh pr view: error connecting to api.github.com"
}

@test "every reason is listed at once" {
  approved_by 999
  pr_field '.isDraft = true | .baseRefName = "main"'
  checks '[{"name": "test", "bucket": "pass", "state": "SUCCESS"}]'
  refused "message 1562661774950400000 is not Daniel's: its author is daniel (999)" "PR #5 is a draft" "PR #5 targets main" \
    "required check lint is missing" "required check agent-review is missing" \
    "agent-review is missing on the head, not success"
}

@test "a refused gh pr merge (the head moved) logs nothing" {
  echo 'echo "GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)" >&2; exit 1' \
    >"$gh_dir/merge.sh"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "Head branch was modified"
  assert_contains "$stderr" "team-merge: gh pr merge did not merge PR #5"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "a PR left unmerged with auto-merge on has auto-merge turned off and logs nothing" {
  cat >"$gh_dir/merge.sh" <<'EOF'
if [[ " $* " == *" --disable-auto "* ]]; then
  jq '.autoMergeRequest = null' "$GH_DIR/pr.json" >"$GH_DIR/pr.next" && mv "$GH_DIR/pr.next" "$GH_DIR/pr.json"
else
  jq '.autoMergeRequest = {enabledAt: "2026-10-22T03:00:00Z"}' "$GH_DIR/pr.json" >"$GH_DIR/pr.next" && mv "$GH_DIR/pr.next" "$GH_DIR/pr.json"
  echo "! Pull request owner/proj#5 will be automatically merged when all requirements are met" >&2
fi
EOF
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: PR #5 is still open after gh pr merge, with auto-merge on; turned auto-merge off"
  assert_equal "$(stub_calls gh | jq -c 'select(.[0:2] == ["pr", "merge"])' | tail -n 1)" \
    '["pr","merge","5","--repo","owner/proj","--disable-auto"]'
  assert_equal "$(jq -c .autoMergeRequest "$gh_dir/pr.json")" null
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "gh pr merge is never given --auto or --admin" {
  run_bin -0 team-merge T14
  assert_equal "$(stub_calls gh | jq -c 'select(.[0:2] == ["pr", "merge"]) | map(select(. == "--auto" or . == "--admin"))')" "[]"
}

@test "coordinator.settings.json denies gh pr merge, gh-axi pr merge and the API's merge, and no settings file allows a merge" {
  jq -e '.permissions.deny | index("Bash(gh pr merge*)") and index("Bash(gh-axi pr merge*)")
    and index("Bash(gh api*pulls/*/merge*)")' \
    "$REPO_ROOT/coordinator.settings.json"
  local file
  for file in "$REPO_ROOT/coordinator.settings.json" "$REPO_ROOT"/settings/*.json; do
    jq -e '[.permissions.allow[]? | select(test("merge"))] == []' "$file"
  done
}

@test "a project's local checks run on the PR's exact head before the merge, and the merged event records them" {
  with_local_checks
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-checks: running ./check.sh on ${head:0:7}"
  # It ran once, in a checkout of the head that is gone after.
  assert_equal "$(wc -l <"$GH_DIR/ran")" 1
  assert_equal "$(cut -d' ' -f2 "$GH_DIR/ran")" "$head"
  [[ ! -e $(cut -d' ' -f1 "$GH_DIR/ran") ]]
  assert_equal "$(proj_worktrees)" "$HOME/projects/proj"
  assert_equal "$(merged_events | jq -c '[.head, .local_checks]')" "[\"$head\",[\"./check.sh\"]]"
  TEAM_HOME=$TEAM_HOME run -0 "$REPO_ROOT/bin/team-log" --check
}

@test "a project's local checks run under the heavy-run lock, and wait for another holder" {
  with_local_checks
  echo "\"$REPO_ROOT/bin/team-heavy\" status >>\"\$GH_DIR/heavy\"" >"$GH_DIR/check.extra"
  run_bin -0 --separate-stderr team-merge T14
  [[ $(cat "$GH_DIR/heavy") =~ ^held\ by\ team-merge\ T14:\ ./check.sh\ on\ ${head:0:7}\ \(pid\ [0-9]+\)\ since\  ]]
}

@test "a local check that cannot take the heavy-run lock is refused, naming its holder" {
  with_local_checks
  mkdir -p "$HOME/.local/state/agent-team"
  exec {held}<>"$HOME/.local/state/agent-team/heavy.lock"
  echo "first (pid 1) since 2026-10-25 10:00:00 +0000" >"$HOME/.local/state/agent-team/heavy.lock"
  flock -x "$held"
  TEAM_HEAVY_WAIT_MINUTES=0 refused "local check './check.sh' could not run on the head ${head:0:7} yet (exit 75, try again later); its whole log is ~/.cache/agent-team/checks/proj/$head/1-check-sh.log"
  assert_contains "$stderr" "team-heavy: the heavy-run lock is held by first (pid 1) since 2026-10-25 10:00:00 +0000"
  exec {held}<&-
  [[ ! -e $GH_DIR/ran ]]
}

@test "a local check that fails is refused with its log's path, its failure lines and its last lines, and nothing merges" {
  with_local_checks
  echo 3 >"$GH_DIR/check.status"
  { echo 'echo "--- FAIL: TestKept (0.00s)"' && echo 'seq 30'; } >"$GH_DIR/check.extra"
  refused "local check './check.sh' failed on the head ${head:0:7} (exit 3); its whole log is ~/.cache/agent-team/checks/proj/$head/1-check-sh.log"
  assert_contains "$stderr" "        its earlier lines that name a failure:
          --- FAIL: TestKept (0.00s)
        its last lines:
          1"
  assert_equal "$(grep -c '^[0-9]' "$HOME/.cache/agent-team/checks/proj/$head/1-check-sh.log")" 30
  assert_equal "$(proj_worktrees)" "$HOME/projects/proj"
}

@test "a head that moves while the local checks run is refused" {
  with_local_checks
  # GitHub's PR moves to another head while the check runs.
  echo 'jq ".headRefOid = \"5555555555555555555555555555555555555555\"" "$GH_DIR/pr.json" >"$GH_DIR/pr.next" && mv "$GH_DIR/pr.next" "$GH_DIR/pr.json"' \
    >"$GH_DIR/check.extra"
  refused "the head moved while the local checks ran (${head:0:7}, then 5555555); run team-merge again"
  # With another PR of the task, the reason names this one.
  local url=https://github.com/owner/proj/pull/5
  green_pr
  second_pr
  run_bin -1 --separate-stderr team-merge T14 --pr "$url"
  assert_contains "$stderr" "  the head moved while the local checks ran (${head:0:7}, then 5555555); run team-merge T14 --pr $url again"
}

@test "local checks never run while another reason refuses the merge" {
  with_local_checks
  checks '[{"name": "test", "bucket": "fail", "state": "FAILURE"}, {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}]'
  refused "checks failing on the head: test"
  [[ ! -e $GH_DIR/ran ]]
}

@test "a default word withdrawn while the local checks run merges nothing" {
  with_local_checks
  default_word
  echo "jq -cn '{ts: \"2026-10-22T04:00:00Z\", task: \"T14\", event: \"merge-default-withdrawn\", scope: \"task\", message: \"1562676874444800000\", channel: \"1563\"}' >>'$TEAM_HOME/ledger.jsonl'" \
    >"$GH_DIR/check.extra"
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "the default word was withdrawn for T14 at 2026-10-22T04:00:00Z in Discord message 1562676874444800000, and not given back since"
  no_merge_call
  assert_equal "$(merged_events)" ""
  assert_equal "$(wc -l <"$GH_DIR/ran")" 1
}

@test "after a merge of its own project, the code checkout's base is fast-forwarded to origin's, untracked files aside" {
  merging_the_code
  echo "a note" >"$code/notes.txt"
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$merge"
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$(git -C "${PROJ_ORIGIN:?}" rev-parse dev)"
  assert_equal "$(cat "$code/tool.sh")" tool
  assert_equal "$(grep -c 'code checkout' <<<"$stderr")" 1
  assert_contains "$stderr" "team-merge: the code checkout $code: dev fast-forwarded to ${merge:0:7}
team-merge: teamd built at ${merge:0:7}"
  # teamd is built in the code checkout, from the merged sources.
  assert_equal "$(stub_calls cargo)" '["build","--release","--locked","--bin","teamd","--bin","team","--bin","door-discord","-q"]'
  [[ -x $code/target/release/teamd ]]
}

@test "a binary the merged code adds to teamd's build is built by the merge that brings it" {
  merging_the_code
  local start=$BATS_TEST_TMPDIR/start
  mkdir -p "$start/bin/lib"
  cp "$REPO_ROOT/bin/lib/teamd.sh" "$start/bin/lib/teamd.sh"
  git -C "${start:?}" add bin/lib/teamd.sh
  git -C "${start:?}" commit -q -m "feat: the build"
  git -C "${start:?}" push -q origin dev
  # The checkout's untracked copy gives way to the base's.
  rm -f "${code:?}/bin/lib/teamd.sh"
  git -C "${code:?}" pull -q --ff-only origin dev
  rework_pr "sed -i 's/--bin door-discord -q)/--bin door-discord --bin extra -q)/' bin/lib/teamd.sh"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(stub_calls cargo)" '["build","--release","--locked","--bin","teamd","--bin","team","--bin","door-discord","--bin","extra","-q"]'
}

@test "a teamd that does not build after the fast-forward is said, with the next append to build it, and the merge exits 0" {
  merging_the_code
  touch "$STUB_FIXTURES/cargo-fails"
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$merge"
  assert_equal "$(merged_events | wc -l)" 1
  assert_contains "$stderr" "team-merge: the code checkout $code: dev fast-forwarded to ${merge:0:7}
team-merge: cannot build teamd: error: could not compile \`teamd\` (bin \"teamd\") due to 1 previous error; the log: $code/target/teamd-build.log; run cargo build --release --locked --bin teamd in $code; the next append builds it"
}

@test "after teamd's build, teamd service ensure writes the door's token and installs and starts teamd and door-discord, saying both lines, and with no old timer nothing moves" {
  merging_the_code
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_contains "$stderr" "team-merge: teamd built at ${merge:0:7}
team-merge: teamd installed and started as agent-team-teamd
team-merge: door-discord installed and started as agent-team-door-discord"
  [[ -f $HOME/.config/systemd/user/agent-team-teamd.service && -e $HOME/.fake-systemd/agent-team-teamd.service.active ]]
  # The unit runs this checkout's teamd, with the team home and the PATH of the merge's shell.
  grep -qx "ExecStart=$REPO_ROOT/target/release/teamd serve" "$HOME/.config/systemd/user/agent-team-teamd.service"
  grep -qx "Environment=\"TEAM_HOME=$TEAM_HOME\"" "$HOME/.config/systemd/user/agent-team-teamd.service"
  # The door's unit runs this checkout's door-discord, with its token written first.
  grep -qx "ExecStart=$REPO_ROOT/target/release/door-discord serve" "$HOME/.config/systemd/user/agent-team-door-discord.service"
  [[ -e $HOME/.fake-systemd/agent-team-door-discord.service.active && -s $HOME/.local/state/agent-team/doors/discord.token ]]
  [[ $stderr != *heartbeat* && ! -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
}

@test "a merge that finds the old heartbeat timer installed moves the heartbeat into teamd, once" {
  merging_the_code
  local units=$HOME/.config/systemd/user
  mkdir -p "$units" "$HOME/.fake-systemd"
  printf '[Service]\nType=oneshot\nExecStart="%s/bin/team-timers" run\n' "$code" >"$units/agent-team-heartbeat.service"
  printf '[Timer]\nOnCalendar=*:0/5\n' >"$units/agent-team-heartbeat.timer"
  touch "$HOME/.fake-systemd/agent-team-heartbeat.timer.enabled" "$HOME/.fake-systemd/agent-team-heartbeat.timer.active"
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_contains "$stderr" "team-merge: teamd built at ${merge:0:7}
team-merge: teamd installed and started as agent-team-teamd
team-merge: door-discord installed and started as agent-team-door-discord
team-merge: the heartbeat moved into teamd"
  [[ -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  [[ ! -e $units/agent-team-heartbeat.timer && ! -e $units/agent-team-heartbeat.service ]]
  [[ ! -e $HOME/.fake-systemd/agent-team-heartbeat.timer.active ]]
}

@test "a merge with a waiting.json left in the team home adopts its numbers into teamd's inbox once" {
  merging_the_code
  jq -nc '{schema: "team-waiting/1", items: [], withdrawn: [], owed: [], posted: null}' >"$TEAM_HOME/waiting.json"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: door-discord installed and started as agent-team-door-discord
team-merge: the inbox adopted waiting.json's numbers"
  [[ ! -e $TEAM_HOME/waiting.json && -e $TEAM_HOME/waiting.md ]]
  # Once: no waiting.json is left, so the next merge adopts nothing.
  merge_again
  run_bin -0 --separate-stderr team-merge T14
  [[ $stderr != *adopt* ]]
}

@test "an adopt that fails is said with the command to run, and the waiting.json stays" {
  merging_the_code
  jq -nc '{schema: "team-waiting/0"}' >"$TEAM_HOME/waiting.json"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: the inbox did not adopt waiting.json's numbers: waiting.json cannot be read: its schema is not team-waiting/1; run team inbox --adopt"
  [[ -e $TEAM_HOME/waiting.json ]]
}

@test "a merge with queue files left in the team home imports them into proposals once" {
  merging_the_code
  mkdir -p "$TEAM_HOME/tasks/queued"
  cp "$REPO_ROOT"/tests/fixtures/queue/{node-pin,index}.md "$TEAM_HOME/tasks/queued/"
  run_bin -0 --separate-stderr team-merge T14
  # Each line the import said comes first, so a note it left out of the triage is seen.
  assert_contains "$stderr" "team-merge: door-discord installed and started as agent-team-door-discord
team-merge: imported tasks/queued/node-pin.md as proposal node-pin"
  assert_contains "$stderr" "
team-merge: the queue files moved into proposals"
  [[ -z $(find "$TEAM_HOME/tasks/queued" -type f) ]]
  assert_equal "$(jq -r 'select(.event | startswith("proposal-")) | "\(.event) \(.proposal)"' "$TEAM_HOME/ledger.jsonl")" \
    "proposal-proposed node-pin
proposal-approved node-pin"
  # Once: no queue file is left, so the next merge imports nothing.
  merge_again
  run_bin -0 --separate-stderr team-merge T14
  [[ $stderr != *"queue files"* ]]
}

@test "an import that leaves a queue file is said with its problem and the command to run, and the file stays" {
  merging_the_code
  mkdir -p "$TEAM_HOME/tasks/queued"
  printf -- '---\nsummary: x\nproject: proj\npriority: 5\nsize: S\n---\n' >"$TEAM_HOME/tasks/queued/bad.md"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: the queue files did not all move into proposals: tasks/queued/bad.md: priority 5 is not 1, 2, 3 or 4, so it is not imported: fix it and run team queue import again; run team queue import"
  [[ -e $TEAM_HOME/tasks/queued/bad.md ]]
}

@test "a merge with ask and owe lines in the current lists moves them into requests once, keeping next and watch" {
  merging_the_code
  mkdir -p "$TEAM_HOME/tasks"
  printf '%s\n' "# Current items" \
    "- ask T3 which way | https://discord.com/channels/1/2/3 | review 2026-12-11 | added 2026-12-08T10:00:00Z" \
    "- next T3 the plan | Discord 1569000000000000002 | review 2026-12-11 | added 2026-12-08T10:00:00Z" \
    "- owe - the weekly digest | Discord 1569000000000000003 | until task T4 closed | added 2026-12-08T10:00:00Z" \
    >"$TEAM_HOME/tasks/current.md"
  printf 'ledger.jsonl.lock\n' >>"$TEAM_HOME/.gitignore"
  make_team_home >/dev/null
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: the current lists' asks and owes moved into requests"
  assert_equal "$(cat "$TEAM_HOME/tasks/current.md")" "# Current items
- next T3 the plan | Discord 1569000000000000002 | review 2026-12-11 | added 2026-12-08T10:00:00Z"
  assert_equal "$(jq -r 'select(.event == "item-opened") | .item' "$TEAM_HOME/ledger.jsonl" | sort | cut -d/ -f1,2)" "request/T3
request/team"
  # Once: no ask or owe line is left, so the next merge moves nothing.
  merge_again
  run_bin -0 --separate-stderr team-merge T14
  [[ $stderr != *requests* ]]
}

@test "a current list's ask that a left waiting.json numbers keeps its number through the merge, or waits with it when its list does not move" {
  merging_the_code
  mkdir -p "$TEAM_HOME/tasks"
  local ask="ask T3 which way | https://discord.com/channels/1/2/3 | review 2026-12-11 | added 2026-12-08T10:00:00Z" id
  id=$(printf '%s' "$ask" | sha256sum | cut -c1-6)
  printf '%s\n' "# Current items" "- $ask" "- ask T3 no end" >"$TEAM_HOME/tasks/current.md"
  jq -nc --arg key "note $id" '{schema: "team-waiting/1", items: [{n: 4, key: $key, line: "- **4** T3 which way"}],
    withdrawn: [], owed: [], posted: null}' >"$TEAM_HOME/waiting.json"
  printf 'ledger.jsonl.lock\n' >>"$TEAM_HOME/.gitignore"
  make_team_home >/dev/null
  # A line that moves nowhere keeps the numbers waiting beside it.
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: the current lists' asks and owes did not all move into requests: "
  assert_contains "$stderr" "; run team-current reconcile --migrate-requests, then team inbox --adopt"
  [[ -e $TEAM_HOME/waiting.json && $stderr != *"the inbox adopted"* ]]
  sed -i '/no end/d' "$TEAM_HOME/tasks/current.md"
  merge_again
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: the inbox adopted waiting.json's numbers"
  run_bin -0 team inbox --item 4
  assert_equal "$output" "note T3 $id"
}

@test "a cutover that fails is said with its reason and the command to run, and the merge exits 0" {
  merging_the_code
  local units=$HOME/.config/systemd/user
  mkdir -p "$units" "$HOME/.local/state/agent-team/heartbeat-enabled"
  printf '[Timer]\nOnCalendar=*:0/5\n' >"$units/agent-team-heartbeat.timer"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | wc -l)" 1
  assert_contains "$stderr" "team-merge: teamd installed and started as agent-team-teamd
team-merge: door-discord installed and started as agent-team-door-discord
team-merge: the heartbeat did not move into teamd: "
  assert_contains "$stderr" "; run team-timers enable"
  [[ -e $units/agent-team-heartbeat.timer ]]
}

@test "a teamd service ensure that fails is said with its reason, the merge exits 0, and nothing moves" {
  merging_the_code
  local units=$HOME/.config/systemd/user
  mkdir -p "$units" "$HOME/.fake-systemd"
  printf '[Timer]\nOnCalendar=*:0/5\n' >"$units/agent-team-heartbeat.timer"
  touch "$HOME/.fake-systemd/down"
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_equal "$(merged_events | wc -l)" 1
  [[ $stderr =~ "team-merge: teamd built at ${merge:0:7}"$'\n'"team-merge: teamd service ensure failed: "[^$'\n']*"Failed to connect to user scope bus"[^$'\n']*"; once that is fixed, run teamd service ensure" ]]
  [[ $stderr != *"ensure failed: team-merge: "* && $stderr != *heartbeat* ]]
  [[ -e $units/agent-team-heartbeat.timer && ! -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
}

@test "a teamd service ensure that says lines and then fails has its lines said, then the failure line" {
  merging_the_code
  local units=$HOME/.config/systemd/user stub=$BATS_TEST_TMPDIR/teamd-stub
  mkdir -p "$units"
  printf '[Timer]\nOnCalendar=*:0/5\n' >"$units/agent-team-heartbeat.timer"
  # Only `service ensure` is a stand-in: every other call, the ledger's appends among them, is
  # teamd's own.
  cat >"$stub" <<SH
#!/usr/bin/env bash
if [[ \$1 == service && \$2 == ensure ]]; then
  echo "teamd installed and started as agent-team-teamd"
  echo "target/release/door-discord is not built; run cargo build --release --locked --bin door-discord in /code" >&2
  exit 1
fi
exec "$TEAM_TEAMD" "\$@"
SH
  chmod +x "$stub"
  TEAM_TEAMD=$stub run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: teamd installed and started as agent-team-teamd
team-merge: teamd service ensure failed: target/release/door-discord is not built; run cargo build --release --locked --bin door-discord in /code; once that is fixed, run teamd service ensure"
}

@test "a machine fenced by the time teamd is built runs no teamd service ensure and moves nothing, saying why" {
  merging_the_code
  local units=$HOME/.config/systemd/user
  mkdir -p "$units"
  printf '[Timer]\nOnCalendar=*:0/5\n' >"$units/agent-team-heartbeat.timer"
  touch "$STUB_FIXTURES/fence-at-build"
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_contains "$stderr" "team-merge: teamd built at ${merge:0:7}
team-merge: teamd service ensure skipped: this machine is fenced since 2026-12-01T00:00:00Z (holder seen box-2, epoch 4)"
  assert_equal "$(stub_calls systemctl)" ""
  [[ ! -e $units/agent-team-teamd.service && -e $units/agent-team-heartbeat.timer ]]
}

@test "on macOS, after teamd's build, teamd service ensure runs and both its lines are said as on Linux, and with no old job nothing moves" {
  merging_the_code
  as_macos
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_contains "$stderr" "team-merge: teamd built at ${merge:0:7}
team-merge: teamd installed and started as agent-team-teamd
team-merge: door-discord installed and started as agent-team-door-discord"
  [[ $stderr != *heartbeat* && ! -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  assert_equal "$(stub_calls launchctl)" ""
}

@test "on macOS, a merge that finds the old agent-team.heartbeat job moves the heartbeat into teamd, once" {
  merging_the_code
  as_macos
  local agents=$HOME/Library/LaunchAgents
  mkdir -p "$agents" "$HOME/.fake-launchd"
  printf '<plist><dict><key>Label</key>\n<string>agent-team.heartbeat</string></dict></plist>\n' \
    >"$agents/agent-team.heartbeat.plist"
  cp "$agents/agent-team.heartbeat.plist" "$HOME/.fake-launchd/agent-team.heartbeat"
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_contains "$stderr" "team-merge: teamd built at ${merge:0:7}
team-merge: teamd installed and started as agent-team-teamd
team-merge: door-discord installed and started as agent-team-door-discord
team-merge: the heartbeat moved into teamd"
  [[ -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  [[ ! -e $agents/agent-team.heartbeat.plist && ! -e $HOME/.fake-launchd/agent-team.heartbeat ]]
  assert_equal "$(cut -d " " -f 1-3 "$HOME/.fake-launchd/heartbeat-calls")" "bootout lock held"
  # Once: the old job is gone, so the next merge's ensure moves nothing.
  merge_again
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: teamd is running and current
team-merge: door-discord is running and current"
  [[ $stderr != *heartbeat* ]]
  assert_equal "$(cut -d " " -f 1-3 "$HOME/.fake-launchd/heartbeat-calls")" "bootout lock held"
}

@test "on macOS, a machine fenced by the time teamd is built runs no teamd service ensure and moves nothing, saying why" {
  merging_the_code
  as_macos
  local agents=$HOME/Library/LaunchAgents
  mkdir -p "$agents"
  printf '<plist><dict><key>Label</key>\n<string>agent-team.heartbeat</string></dict></plist>\n' \
    >"$agents/agent-team.heartbeat.plist"
  touch "$STUB_FIXTURES/fence-at-build"
  run_bin -0 --separate-stderr team-merge T14
  merge=$(jq -r .merge <<<"$output")
  assert_contains "$stderr" "team-merge: teamd built at ${merge:0:7}
team-merge: teamd service ensure skipped: this machine is fenced since 2026-12-01T00:00:00Z (holder seen box-2, epoch 4)"
  assert_equal "$(stub_calls systemctl)$(stub_calls launchctl)" ""
  [[ -e $agents/agent-team.heartbeat.plist ]]
}

@test "a code checkout on another branch is left as it is, saying why and how, and the merge exits 0" {
  merging_the_code
  git -C "${code:?}" switch -q -c feat/elsewhere
  before=$(git -C "${code:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | wc -l)" 1
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$before"
  assert_equal "$(git -C "${code:?}" rev-parse dev)" "$before"
  # A checkout left as it is builds no teamd.
  assert_equal "$(stub_calls cargo)" ""
  assert_contains "$stderr" "team-merge: the code checkout $code is left as it is: it is on feat/elsewhere, not dev; to bring in the merged code: git -C $code switch dev && git -C $code pull --ff-only origin dev"
}

@test "a code checkout on a detached HEAD is left as it is" {
  merging_the_code
  git -C "${code:?}" switch -q --detach
  before=$(git -C "${code:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$before"
  assert_contains "$stderr" "team-merge: the code checkout $code is left as it is: it is on a detached HEAD, not dev; to bring in the merged code: git -C $code switch dev && git -C $code pull --ff-only origin dev"
}

@test "a code checkout with local changes is left as it is, even when they are not in the way" {
  merging_the_code
  echo "edited" >>"$code/README.md"
  before=$(git -C "${code:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$before"
  assert_equal "$(tail -n 1 "$code/README.md")" edited
  assert_contains "$stderr" "team-merge: the code checkout $code is left as it is: it has local changes to README.md; to bring in the merged code: git -C $code switch dev && git -C $code pull --ff-only origin dev"
}

@test "a code checkout whose base has diverged from origin's is left as it is" {
  merging_the_code
  echo "mine" >"$code/mine.txt"
  git -C "${code:?}" add mine.txt
  git -C "${code:?}" commit -q -m "chore: a commit of its own"
  before=$(git -C "${code:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$before"
  assert_contains "$stderr" "team-merge: the code checkout $code is left as it is: dev has diverged from origin's; to bring in the merged code: git -C $code switch dev && git -C $code pull --ff-only origin dev"
}

@test "an untracked file in the way leaves the code checkout as it is" {
  merging_the_code
  echo "mine" >"$code/tool.sh"
  before=$(git -C "${code:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$before"
  assert_equal "$(cat "$code/tool.sh")" mine
  assert_contains "$stderr" "team-merge: the code checkout $code is left as it is: local changes to tool.sh are in the way; to bring in the merged code: git -C $code switch dev && git -C $code pull --ff-only origin dev"
}

@test "the code checkout is the merged project's primary checkout however the registry spells it (report F6)" {
  merging_the_code
  local other
  other=$(other_spelling "$code")
  sed -i "s|^path = \"agent-team\"\$|path = \"${other##*/}\"|" "$TEAM_HOME/projects.toml"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$(jq -r .merge <<<"$output")"
}

@test "a merge of any other project leaves the code checkout alone, another task landing or not" {
  code_checkout
  push_to_dev "$CODE_ORIGIN" bin-change.txt >/dev/null
  before=$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$before"
  [[ $stderr != *"code checkout"* ]]
  [[ -z $(git -C "${CODE_CHECKOUT:?}" for-each-ref refs/remotes/origin/dev --contains "$(git -C "${CODE_ORIGIN:?}" rev-parse dev)") ]]
  held=$(hold_merge_lock T99)
  merge_again
  run_bin -0 --separate-stderr team-merge T14
  release_merge_lock "$held"
  assert_equal "$(merged_events | wc -l)" 1
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$before"
  [[ $stderr != *"code checkout"* ]]
}

# T14's team-merge landing PR #5 through the queue, from the code checkout, in the background: its
# stub team-land notes the path it ran from in $GH_DIR/land.path, says it is landing by
# $GH_DIR/landing, waits for the file $GH_DIR/land.go, 300 seconds at most, then notes what its own
# bin/lib/land-marker holds in $GH_DIR/land.marker and ends as land says. The run's stdout, stderr
# and exit are kept in $BATS_TEST_TMPDIR/landing.out, .err and .exit, and landing_pid is its pid,
# once team-land is waiting: landing_in_background
landing_in_background() {
  with_queue
  cat - "$GH_DIR/land.sh" >"$GH_DIR/land.next" <<'SH'
echo "$0" >"$GH_DIR/land.path"
: >"$GH_DIR/landing"
for ((looks = 0; looks < 6000; looks++)); do
  [[ ! -e $GH_DIR/land.go ]] || break
  sleep 0.05
done
[[ -e $GH_DIR/land.go ]] || { echo "team-land: no land.go after 300 seconds" >&2; exit 1; }
cat "$(dirname "$0")/lib/land-marker" >"$GH_DIR/land.marker"
SH
  mv "$GH_DIR/land.next" "$GH_DIR/land.sh"
  guard_sandbox || return 1
  { rc=0
    "$CODE_CHECKOUT/bin/team-merge" T14 >"$BATS_TEST_TMPDIR/landing.out" 2>"$BATS_TEST_TMPDIR/landing.err" || rc=$?
    echo "$rc" >"$BATS_TEST_TMPDIR/landing.exit"; } 3>&- &
  landing_pid=$!
  local waited
  for ((waited = 0; waited < 600; waited++)); do
    [[ ! -e $GH_DIR/landing ]] || return 0
    kill -0 "$landing_pid" 2>/dev/null || break
    pause 0.05
  done
  echo "the landing run never reached team-land:" >&2
  cat "$BATS_TEST_TMPDIR/landing.err" >&2
  return 1
}

# landing_ends: the code lock's hold landing_held, when the test has one, is let go, the landing
# run's team-land goes on, and the run ends. It waits only for the lock's holder to be gone and for
# the run, whatever step the run is at: a file that says go needs no reader.
landing_ends() {
  if [[ -n ${landing_held:-} ]]; then
    release_merge_lock "$landing_held" || true
    landing_held=''
  fi
  [[ -n ${landing_pid:-} ]] || return 0
  : >"$GH_DIR/land.go"
  wait "$landing_pid" || true
  landing_pid=''
}

# A landing run a failed test left at any step, and its hold on the code lock, end with it.
teardown() {
  landing_ends
}

@test "while another team-merge is landing, a team-merge that ends follows the code checkout at once, and the landing run ends from its own copy of bin/" {
  merging_the_code
  echo copied >"$code/bin/lib/land-marker"
  landing_in_background
  # Another PR of the code checkout's project merged meanwhile, its follow left due.
  push_to_dev "$PROJ_ORIGIN" other-change.txt >/dev/null
  merge=$(git -C "${PROJ_ORIGIN:?}" rev-parse dev)
  mkdir -p "$HOME/.local/state/agent-team/merge"
  echo dev >"$HOME/.local/state/agent-team/merge/code-follow-due"
  # A run refused at once ends while T14 is still landing, and follows the checkout, once.
  run_bin -1 --separate-stderr team-merge T99
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$merge"
  assert_equal "$stderr" "team-merge: unknown task T99: the ledger has no events for it
team-merge: the code checkout $code: dev fast-forwarded to ${merge:0:7}
team-merge: teamd built at ${merge:0:7}
team-merge: teamd installed and started as agent-team-teamd
team-merge: door-discord installed and started as agent-team-door-discord"
  run_bin -1 --separate-stderr team-merge T99
  assert_equal "$stderr" "team-merge: unknown task T99: the ledger has no events for it"
  # The follow changes the checkout's bin/ under the landing run, which reads none of it.
  echo followed >"$code/bin/lib/land-marker"
  landing_ends
  assert_equal "$(cat "$BATS_TEST_TMPDIR/landing.exit")" 0
  assert_equal "$(merged_events | wc -l)" 1
  assert_equal "$(cat "$GH_DIR/land.marker")" copied
  land_path=$(cat "$GH_DIR/land.path")
  [[ $land_path == */bin/team-land && $land_path != "$code/"* ]]
  # The copy goes with the run.
  [[ ! -e ${land_path%/bin/team-land} ]]
}

@test "a landing holds no code lock, and as it ends the run waits for a follow before it reads and logs" {
  merging_the_code
  echo copied >"$code/bin/lib/land-marker"
  # The run's first shared flock after team-land ended is the wait this test is of. The stub tries
  # the same descriptor without waiting first and writes to $GH_DIR/retaking whether the lock is
  # held, then runs the call as it was given and writes its status to $GH_DIR/retaken.
  local real_flock
  real_flock=$(command -v flock)
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command flock
  stub_script flock <<SH
if [[ \$1 != -s || ! -e \$GH_DIR/land.marker || -e \$GH_DIR/retaking ]]; then exec "$real_flock" "\$@"; fi
if "$real_flock" -s -n "\${!#}"; then echo free >"\$GH_DIR/retaking"; else echo held >"\$GH_DIR/retaking"; fi
rc=0
"$real_flock" "\$@" || rc=\$?
echo "\$rc" >"\$GH_DIR/retaken"
exit "\$rc"
SH
  landing_in_background
  # Taken at once (no wait), so the landing holds none.
  landing_held=$(hold_code_lock -x)
  : >"$GH_DIR/land.go"
  for ((waited = 0; waited < 600; waited++)); do
    [[ ! -s $GH_DIR/retaking ]] || break
    pause 0.05
  done
  assert_equal "$(cat "$GH_DIR/retaking")" held
  kill -0 "$landing_pid"
  assert_equal "$(merged_events | wc -l)" 0
  landing_ends
  # It waited until it had the lock, and never went on without it.
  assert_equal "$(cat "$GH_DIR/retaken")" 0
  assert_equal "$(cat "$BATS_TEST_TMPDIR/landing.exit")" 0
  assert_equal "$(merged_events | wc -l)" 1
}

@test "a team-merge that cannot copy the code checkout's bin/ is exit 75, changing nothing; a --holds run from a copy copies nothing, and waits for a follow" {
  merging_the_code
  # A team-merge's copy, as team-land's --holds runs meet it.
  snap=$BATS_TEST_TMPDIR/snap
  mkdir "$snap"
  cp -R "$code/bin" "$snap/bin"
  echo "$code" >"$snap/snapshot-of"
  : >"$code/bin/lib/unreadable"
  chmod 000 "$code/bin/lib/unreadable"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -75 --separate-stderr team-merge T14
  assert_equal "$stderr" "team-merge: cannot copy the code checkout's bin/ to run from (cp: cannot open '$code/bin/lib/unreadable' for reading: Permission denied); run team-merge T14 again"
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  guard_sandbox
  run -0 --separate-stderr "$snap/bin/team-merge" T14 --holds "$head"
  held=$(hold_code_lock -x)
  # shellcheck disable=SC2030,SC2031 # this test's own
  export TEAM_MERGE_CODE_WAIT=1
  run -75 --separate-stderr "$snap/bin/team-merge" T14 --holds "$head"
  release_merge_lock "$held"
  assert_equal "$stderr" "team-merge: another team-merge is following the code checkout, and $HOME/.local/state/agent-team/merge/code-follow.lock stayed held past a wait of 1 seconds; run team-merge T14 --holds $head again"
  # Not its run's copy, so it is left.
  [[ -f $snap/bin/team-merge ]]
  chmod 600 "$code/bin/lib/unreadable"
}

@test "two merges of the code checkout's project that end together follow one after the other: one fast-forwards, the other finds it up to date" {
  merging_the_code
  slow_ref_updates
  two_merges_at_once
  [[ "$(cat "$BATS_TEST_TMPDIR/run-1.exit") $(cat "$BATS_TEST_TMPDIR/run-2.exit")" == "0 0" ]] || {
    echo "run 1 (exit $(cat "$BATS_TEST_TMPDIR/run-1.exit")) stderr:" >&2
    cat "$BATS_TEST_TMPDIR/run-1.err" >&2
    echo "run 2 (exit $(cat "$BATS_TEST_TMPDIR/run-2.exit")) stderr:" >&2
    cat "$BATS_TEST_TMPDIR/run-2.err" >&2
  }
  assert_equal "$(cat "$BATS_TEST_TMPDIR/run-1.exit") $(cat "$BATS_TEST_TMPDIR/run-2.exit")" "0 0"
  merge=$(git -C "${PROJ_ORIGIN:?}" rev-parse dev)
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$merge"
  stderr=$(cat "$BATS_TEST_TMPDIR"/run-[12].err)
  assert_equal "$(grep -c "^team-merge: the code checkout $code: dev fast-forwarded to ${merge:0:7}\$" <<<"$stderr")" 1
  assert_equal "$(grep -c "^team-merge: the code checkout $code: dev is up to date at ${merge:0:7}\$" <<<"$stderr")" 1
  [[ $stderr != *"left as it is"* && $stderr != *"follows the base when"* ]]
}

@test "a team-merge before its merge lock holds the follow back; one that holds it past the wait leaves the checkout for it to follow" {
  merging_the_code
  before=$(git -C "${code:?}" rev-parse HEAD)
  held=$(hold_code_lock -s)
  # shellcheck disable=SC2030,SC2031 # the test's own wait, read by the run below
  export TEAM_MERGE_CODE_WAIT=1
  run_bin -0 --separate-stderr team-merge T14
  release_merge_lock "$held"
  assert_equal "$(merged_events | wc -l)" 1
  assert_equal "$(git -C "${code:?}" rev-parse HEAD)" "$before"
  assert_contains "$stderr" "team-merge: the code checkout $code follows the base when the next team-merge ends (another team-merge held $HOME/.local/state/agent-team/merge/code-follow.lock past a wait of 1 seconds)"
  assert_equal "$(stub_calls cargo)" ""
}

@test "a team-merge started while another follows the code checkout waits for it, and past the wait changes nothing, exit 75" {
  merging_the_code
  held=$(hold_code_lock -x)
  # shellcheck disable=SC2031 # this test's own
  export TEAM_MERGE_CODE_WAIT=1
  run_bin -75 --separate-stderr team-merge T14
  release_merge_lock "$held"
  assert_equal "$stderr" "team-merge: another team-merge is following the code checkout, and $HOME/.local/state/agent-team/merge/code-follow.lock stayed held past a wait of 1 seconds; run team-merge T14 again"
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(merged_events | wc -l)" 0
}

# rework_pr <command>: PR #5's branch starts again from the base as it now is, <command>, run in
# its clone, makes the PR's change, and head is that commit.
rework_pr() {
  local pr_clone=$BATS_TEST_TMPDIR/pr
  git -C "${pr_clone:?}" fetch -q origin
  git -C "${pr_clone:?}" reset -q --hard origin/dev
  (cd "${pr_clone:?}" && eval "$1")
  git -C "${pr_clone:?}" add -A
  git -C "${pr_clone:?}" commit -q -m "feat: the change"
  git -C "${pr_clone:?}" push -q -f origin feat/T14-tooling
  head=$(git -C "${pr_clone:?}" rev-parse HEAD)
  green_pr
}

# The code checkout's base with tools/hook.sh hooked by the coordinator's settings and the shared
# worker settings, pushed to origin's dev and followed by the code checkout, and PR #5's branch on
# it with <change>, Bash run in the branch's clone, committed; after merging_the_code: hooking
# <change>
hooking() {
  local start=$BATS_TEST_TMPDIR/start
  mkdir -p "$start/tools" "$start/settings"
  printf '#!/usr/bin/env bash\nexec true\n' >"$start/tools/hook.sh"
  chmod +x "$start/tools/hook.sh"
  echo '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "\"@TEAM_CODE@/tools/hook.sh\""}]}]}}' \
    >"$start/coordinator.settings.json"
  echo '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "@TEAM_CODE@/tools/hook.sh", "args": []}]}]}}' \
    >"$start/settings/worker.json"
  echo '{"permissions": {}}' >"$start/settings/builder.json"
  git -C "${start:?}" add -A
  git -C "${start:?}" commit -q -m "feat: the hooks"
  git -C "${start:?}" push -q origin dev
  # The checkout's untracked copies of the code give way to the base's.
  rm -f "${code:?}/coordinator.settings.json" "${code:?}/settings/worker.json" "${code:?}/settings/builder.json"
  git -C "${code:?}" pull -q --ff-only origin dev
  rework_pr "$1"
}

# team-merge's own reads of the session list (claude agents --json --all): the stub claude's calls,
# but for teamd's look-up of who reads Daniel's word through team word read (claude agents --json).
session_reads() {
  stub_calls claude | jq -c 'select(. != ["agents", "--json"])'
}

# The live session list claude agents answers with, one "<name> <short id> <state>" each:
# live_list <session>...
live_list() {
  stub_reply claude "$(printf '%s\n' "$@" | jq -Rnc '[inputs | split(" ") | {name: .[0], id: .[1], sessionId: "\(.[1])-0000", state: .[2]}]')"
}

@test "a merge of the code checkout's project that would take a hooked script from running sessions is refused, naming it" {
  merging_the_code
  hooking 'git rm -q tools/hook.sh'
  refused "the merge would break running sessions' hooks: tools/hook.sh would be gone, though hooks in coordinator.settings.json, settings/worker.json run it: leave a shim at that path that calls the new command: #!/usr/bin/env bash and the one line exec \"\$(dirname \"\${BASH_SOURCE[0]}\")/<path to it from there>\" <its words> \"\$@\""
}

@test "a merge that moves a hooked script and leaves a shim at its old path merges" {
  merging_the_code
  # shellcheck disable=SC2016 # Bash the helper runs in the branch's clone
  hooking 'git mv tools/hook.sh tools/new.sh
    printf "#!/usr/bin/env bash\nexec \"\$(dirname \"\${BASH_SOURCE[0]}\")/new.sh\" \"\$@\"\n" >tools/hook.sh
    chmod +x tools/hook.sh'
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | wc -l)" 1
  [[ $stderr != *relaunch* ]]
}

@test "after following a merge that changes hooks, team-merge names the live sessions that started with others, and who relaunches them" {
  merging_the_code
  # shellcheck disable=SC2016 # Bash the helper runs in the branch's clone
  hooking 'echo "{\"hooks\": {}}" >coordinator.settings.json
    echo "{\"hooks\": {\"Stop\": []}}" >settings/builder.json'
  event T20 opened '{project: "proj", path: "fix", type: "fix", title: "x"}'
  event T21 opened '{project: "proj", path: "fix", type: "fix", title: "y"}'
  event T21 closed '{}'
  # Idle sessions count, since a message wakes them with the hooks they started with; a stopped one,
  # a closed task's, a load check's probe, a role whose settings kept their hooks and one that is no
  # team session do not.
  live_list "coordinator c0000001 done" "assistant a0000001 working" "T20-builder-02 b0000001 working" \
    "T20-builder b0000002 stopped" "T20-reviewer e0000001 working" "T21-builder b0000003 done" "T0-builder b0000004 working" "mine f0000001 working"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: the merge's follow changed the hooks of these live sessions, which keep the ones they started with until relaunched: coordinator, T20-builder-02
team-merge: relaunch on a resume brief each that has work left: T20-builder-02
team-merge: tell Daniel to relaunch: coordinator"
  assert_equal "$(session_reads)" '["agents","--json","--all"]'
  # The list is read as the checkout moves, before the build, during which a new launch could start.
  [[ $stderr == *"fast-forwarded"*"tell Daniel to relaunch"*"teamd built at"* ]]
}

@test "a changed toolkit's hooks name the workers launched with it, and those no launch tells of" {
  merging_the_code
  hooking 'mkdir -p toolkits/tk/hooks
    echo "{\"hooks\": {\"Stop\": []}}" >toolkits/tk/hooks/hooks.json'
  event T20 opened '{project: "proj", path: "fix", type: "fix", title: "x"}'
  event T20 launch '{role: "builder", session: "b0000001", toolkits: ["tk"]}'
  event T20 launch '{role: "reviewer", session: "e0000001", toolkits: ["other"]}'
  live_list "T20-builder b0000001 working" "T20-reviewer e0000001 working" "T20-planner d0000001 working" \
    "assistant a0000001 working"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "until relaunched: T20-builder, T20-planner
team-merge: relaunch on a resume brief each that has work left: T20-builder, T20-planner"
  [[ $stderr != *"tell Daniel"* ]]
}

@test "a toolkit's changed settings name the workers launched with it, and no other toolkit's" {
  merging_the_code
  hooking 'mkdir -p toolkits/lead
    echo "{\"hooks\": {\"Stop\": []}}" >toolkits/lead/settings.json'
  event T20 opened '{project: "proj", path: "fix", type: "fix", title: "x"}'
  event T20 launch '{role: "builder", session: "b0000001", toolkits: ["lead"]}'
  event T20 launch '{role: "reviewer", session: "e0000001", toolkits: ["other"]}'
  live_list "T20-builder b0000001 working" "T20-reviewer e0000001 working"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "until relaunched: T20-builder
team-merge: relaunch on a resume brief each that has work left: T20-builder"
}

@test "a name with earlier rounds still listed is said once, judged by its latest launch alone" {
  merging_the_code
  hooking 'mkdir -p toolkits/tk/hooks
    echo "{\"hooks\": {\"Stop\": []}}" >toolkits/tk/hooks/hooks.json'
  event T20 opened '{project: "proj", path: "fix", type: "fix", title: "x"}'
  event T20 launch '{role: "builder", session: "b0000001", toolkits: ["tk"]}'
  event T20 launch '{role: "reviewer", session: "e0000001", toolkits: ["tk"]}'
  event T20 launch '{role: "builder", session: "b0000002", toolkits: []}'
  event T20 launch '{role: "reviewer", session: "e0000002", toolkits: ["tk"]}'
  live_list "T20-builder b0000002 working" "T20-builder b0000001 done" "T20-reviewer e0000001 done" \
    "T20-reviewer e0000002 working"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "until relaunched: T20-reviewer
team-merge: relaunch on a resume brief each that has work left: T20-reviewer"
}

@test "a merge that changes no hook names no session and reads no session list" {
  merging_the_code
  hooking 'echo "words" >tool.sh'
  live_list "coordinator c0000001 working"
  run_bin -0 --separate-stderr team-merge T14
  [[ $stderr != *relaunch* ]]
  assert_equal "$(session_reads)" ""
}

@test "a session list that cannot be read after a change of hooks is said, and the merge exits 0" {
  merging_the_code
  # shellcheck disable=SC2016 # Bash the helper runs in the branch's clone
  hooking 'echo "{\"hooks\": {}}" >coordinator.settings.json'
  # teamd's look-up of who reads the word lists the sessions as ever; the follow's read of them all
  # fails.
  stub_script claude <<'SH'
if [[ $* == "agents --json --all" ]]; then echo "no daemon"; exit 1; fi
echo "[]"
SH
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | wc -l)" 1
  assert_contains "$stderr" "team-merge: the merge's follow changed the hooks of coordinator.settings.json, but the live sessions cannot be read (claude agents --json --all): relaunch every session that started with them"
}

@test "a per-head merge reads the file list once, for the proof gate alone" {
  run_bin -0 team-merge T14
  assert_equal "$(stub_calls gh | jq -c 'select(.[1] | test("/files$"))' | wc -l)" 1
}

@test "a per-head word on an old head with a commit of its own since falls to the default word, which merges (T278 C6)" {
  moved_head own
  both_words 1562661774950400000 "$approved"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .head, .by] | join(" ")')" "default $head the plan $COORDINATOR_PLAN"
  assert_equal "$(posted | jq -r .content | grep -c "on the plan $COORDINATOR_PLAN")" 1
}

@test "a per-head word whose message is not Daniel's falls to a default word that holds" {
  both_words
  approved_by 999
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .by] | join(" ")')" "default the plan $COORDINATOR_PLAN"
}

@test "a per-head word that holds merges on its head and never reads the default word" {
  both_words
  # The plan changed and a guarded path changed: the default word would not hold.
  echo "# T14 spec, edited" >"$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md"
  files src/tooling.py .github/workflows/test.yml
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .message.id] | join(" ")')" "head 1562661774950400000"
  assert_equal "$(posts)" ""
  # The one file read is the proof gate's, never the default word's paged one.
  assert_equal "$(stub_calls gh | jq -c 'select(.[1] // "" | test("/files"))' | wc -l)" 1
}

@test "a per-head word that holds is refused for a red check alone, with no default reason and no ask line" {
  both_words
  checks '[{"name": "test", "bucket": "fail", "state": "FAILURE"},
    {"name": "lint", "bucket": "pass", "state": "SUCCESS"}, {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}]'
  refused "required check test has not passed on the head" "checks failing on the head: test"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
  [[ $stderr != *"(Daniel's"* ]]
}

@test "when neither word holds, both words' reasons are named once, the ask line last" {
  moved_head own
  both_words 1562661774950400000 "$approved"
  files src/tooling.py .github/workflows/test.yml
  checks '[{"name": "test", "bucket": "fail", "state": "FAILURE"},
    {"name": "lint", "bucket": "pass", "state": "SUCCESS"}, {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}]'
  refused "the head moved past Daniel's word with ${own:0:7}: ask again" \
    ".github/workflows/test.yml is a guarded path (ci): a change there comes back to Daniel" \
    "checks failing on the head: test" "$(ask_per_head)"
  local reason
  for reason in "the head moved past Daniel's word with ${own:0:7}: ask again" \
    ".github/workflows/test.yml is a guarded path (ci): a change there comes back to Daniel" \
    "checks failing on the head: test" "$(ask_per_head)"; do
    assert_equal "$(grep -cFx "  $reason" <<<"$stderr")" 1
  done
  assert_equal "$(tail -n 1 <<<"$stderr")" "  $(ask_per_head)"
}

@test "a per-head word sent before the pr event falls to the default word, both words' reasons named when it does not hold" {
  both_words 1562631575961600000
  daniel_said 1562631575961600000 1563 "merge it"
  review "$head" findings
  refused "message 1562631575961600000 was sent before 2026-10-22T02:00:00Z, the pr event of https://github.com/owner/proj/pull/5, so it is not Daniel's word on this PR" \
    "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, is findings, not pass" "$(ask_per_head ledger)"
  [[ $stderr != *"no merge-approved"* ]]
}

@test "refused in a worker session, whatever its role, before any read; --help and the coordinator are not" {
  worker_refused team-merge "merges no PR" T14
  worker_refused team-merge "merges no PR" T14 --pr https://github.com/owner/proj/pull/5
  AGENT_TEAM_ROLE=builder run_bin -0 team-merge --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-merge")"
  AGENT_TEAM_ROLE=coordinator run_bin -1 team-merge T99
  assert_equal "$output" "team-merge: unknown task T99: the ledger has no events for it"
}

# The reviewer App's cases: T14's PR of agent-team (by name) with the App on (app_on), on the word
# <word>: head, Daniel's per-head word (open_task's), or default, the plan Daniel approved.
app_case() {
  as_project agent-team
  app_on
  if [[ $1 == default ]]; then default_word Daniel; fi
}

@test "with the reviewer App on, an agent-team PR is refused on every word with only a commit status of agent-review, a passing review or not" {
  local word
  for word in head default; do
    : >"$TEAM_HOME/ledger.jsonl"
    open_task
    app_case "$word"
    # A forged pass: the review event and the status, but no check run of the App's.
    event T14 review "{verdict: \"pass\", head: \"$head\", guarded: [],
      findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}}"
    app_runs
    agent_review_status success
    refused "agent-review on the head is a commit status by chanjdaniel, not the reviewer App's check"
    # The status alone, with no review of the head: on the default word, both reasons.
    jq -c 'select(.event != "review")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
    : >"$STUB_CALLS/gh.log"
    if [[ $word == head ]]; then
      refused "agent-review on the head is a commit status by chanjdaniel, not the reviewer App's check"
    else
      refused "agent-review on the head is a commit status by chanjdaniel, not the reviewer App's check" \
        "no review of the head ${head:0:7} is logged"
    fi
  done
}

@test "with the reviewer App on, a PR of a project it posts for is refused on every word with only a commit status of agent-review, and merges on the status with the App off" {
  local word
  for word in head default; do
    : >"$TEAM_HOME/ledger.jsonl"
    rm -f "$STUB_CALLS/gh.log"
    open_task
    app_on
    review_app_lists owner/proj
    # The coordinator's approval, which holds for a listed project as for any other.
    if [[ $word == default ]]; then default_word coordinator; fi
    event T14 review "{verdict: \"pass\", head: \"$head\", guarded: [],
      findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}}"
    app_runs
    agent_review_status success
    refused "agent-review on the head is a commit status by chanjdaniel, not the reviewer App's check"
  done
  # With the App off, the same list holds the project to the status, as before.
  review_app_off
  : >"$STUB_CALLS/gh.log"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run]')" '["default",null]'
  [[ -z $(stub_calls gh | jq -c 'select(.[1] // "" | test("/commits/"))') ]]
}

@test "with the reviewer App on, an agent-team PR is refused on every word with another App's check, the App's on another sha, or its latest a failure" {
  local word
  for word in head default; do
    : >"$TEAM_HOME/ledger.jsonl"
    rm -f "$STUB_CALLS/gh.log"
    open_task
    app_case "$word"
    # A workflow job named agent-review is GitHub Actions', App 15368.
    app_runs "$(app_run 5150 success 15368)"
    refused "agent-review on the head is a check run of App 15368 (github-actions), not the reviewer App's check"
    : >"$STUB_CALLS/gh.log"
    app_runs "$(app_run 4242 success 123456 1111111111111111111111111111111111111111)"
    refused "the reviewer App's agent-review check is missing on the head ${head:0:7}"
    : >"$STUB_CALLS/gh.log"
    app_runs "$(app_run 4242 success)" "$(app_run 4243 failure)"
    refused "the reviewer App's agent-review check is failure on the head ${head:0:7}, not success"
  done
}

@test "with the reviewer App on, an agent-team PR merges on the per-head word behind the App's check, no pin needed, logging the check run" {
  app_case head
  pinned none everyone
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run]')" '["head",4242]'
  # The App's check runs and the head's statuses are read for the head itself.
  assert_equal "$(stub_calls gh | jq -c 'select(.[1] // "" | test("/commits/"))')" "$(jq -cn --arg h "$head" '
    ["api", "repos/owner/proj/commits/\($h)/check-runs?check_name=agent-review&filter=latest&per_page=100"],
    ["api", "repos/owner/proj/commits/\($h)/status"]')"
}

@test "with the reviewer App off, an agent-team PR merges on the per-head word on the status, as before, reading no check run" {
  review_app_off
  as_project agent-team
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run]')" '["head",null]'
  [[ -z $(stub_calls gh | jq -c 'select(.[1] // "" | test("/commits/"))') ]]
}

@test "with the reviewer App on, another project's PR merges on the status as before, reading no check run" {
  app_on
  app_runs
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run]')" '["head",null]'
  [[ -z $(stub_calls gh | jq -c 'select(.[1] // "" | test("/commits/"))') ]]
  # And on the default word.
  merge_again
  : >"$TEAM_HOME/ledger.jsonl"
  open_task
  default_word
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run]')" '["default",null]'
}

@test "a check the base's protection pins to an App is required, though its contexts leave it out" {
  jq '.protection.required_status_checks = {contexts: ["lint"], checks: [{context: "lint", app_id: 15368},
    {context: "deploy", app_id: 15368}]}' "$gh_dir/branch.json" >"$gh_dir/branch.next" && mv "$gh_dir/branch.next" "$gh_dir/branch.json"
  refused "required check deploy is missing on the head"
}

@test "a check a ruleset of the base requires is required as the protection's are, and a base whose rules cannot be read merges nothing" {
  pinned --ruleset none
  jq '.[0].parameters.required_status_checks += [{context: "deploy", integration_id: 15368}]' "$gh_dir/rules.json" \
    >"$gh_dir/rules.next" && mv "$gh_dir/rules.next" "$gh_dir/rules.json"
  refused "required check deploy is missing on the head"
  : >"$STUB_CALLS/gh.log"
  green_pr
  rm "$gh_dir/rules.json"
  refused "GitHub cannot be read: gh api repos/owner/proj/rules/branches/dev: cat: "
  : >"$STUB_CALLS/gh.log"
  green_pr
  pinned --ruleset none
  rm "$gh_dir/ruleset-42.json"
  refused "GitHub cannot be read: gh api repos/owner/proj/rulesets/42: cat: "
}

@test "a base GitHub calls unprotected has no rules read, so a private repository whose rulesets GitHub refuses to read still merges" {
  echo '{"name": "dev", "protected": false, "protection": {"enabled": false,
    "required_status_checks": {"enforcement_level": "off", "contexts": [], "checks": []}}}' >"$gh_dir/branch.json"
  rm "$gh_dir/rules.json"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .event)" merged
  assert_equal "$(stub_calls gh | jq -c 'select(.[1] // "" | test("/rules/|/rulesets/"))')" ""
}

# The check of the macOS Rust job (bin/lib/advisory-checks) on PR #5's head, in <bucket>.
macos_on_head() {
  jq --arg bucket "$1" '. + [{name: "rust-macos", bucket: $bucket, state: ($bucket | ascii_upcase)}]' "$gh_dir/checks.json" \
    >"$gh_dir/checks.next" && mv "$gh_dir/checks.next" "$gh_dir/checks.json"
}

@test "an agent-team PR merges with the macOS job red or still pending, which no merge waits on" {
  local bucket
  review_app_off
  as_project agent-team
  for bucket in fail pending; do
    macos_on_head "$bucket"
    run_bin -0 team-merge T14
    assert_equal "$(merged_events | wc -l)" 1
    merge_again
  done
}

@test "a required check red beside the macOS job refuses the agent-team merge, naming it alone, and another project's check of its name refuses" {
  review_app_off
  as_project agent-team
  macos_on_head fail
  jq 'map(if .name == "test" then .bucket = "fail" | .state = "FAILURE" else . end)' "$gh_dir/checks.json" \
    >"$gh_dir/checks.next" && mv "$gh_dir/checks.next" "$gh_dir/checks.json"
  refused "required check test has not passed on the head" "checks failing on the head: test"
  [[ $stderr != *rust-macos* ]]
  merge_again
  sed -i 's/^\[agent-team/[proj/' "$TEAM_HOME/projects.toml"
  jq -c 'if .project == "agent-team" then .project = "proj" else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  macos_on_head fail
  refused "checks failing on the head: rust-macos"
}

# merge_proof_pr [<covers>...]: PR #5 holds the proof docs/proofs/scan.md covering those paths, on
# proj's origin, with the optimize path logged for T14.
merge_proof_pr() {
  merge_proof docs/proofs/scan.md "$(proof_text T14 "$@")"
  as_optimize
}

@test "an optimize PR with no proof is refused before any effect, and a feature PR with no proof is merged as before" {
  merge_proof src/tooling.py "print('x')"
  as_optimize
  team_logged
  refused "the PR adds or changes no proof under docs/proofs/, which an optimize task's PR carries"
  sed -i 's/"path":"optimize"/"path":"feature"/' "$TEAM_HOME/ledger.jsonl"
  : >"$STUB_CALLS/team-logged.log"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | wc -l)" 1
  [[ $(team_calls) != *proof* ]]
}

@test "an optimize PR whose proof lacks a section, or covers a path its head lacks, is refused naming it" {
  proof_text T14 | sed '/^## Gap/,$d' >"$BATS_TEST_TMPDIR/short"
  merge_proof docs/proofs/scan.md "$(<"$BATS_TEST_TMPDIR/short")"
  as_optimize
  refused "docs/proofs/scan.md: "
  assert_contains "$stderr" "Gap"
  merge_proof_pr src/missing.rs
  merge_again
  refused "docs/proofs/scan.md covers src/missing.rs, which ${head:0:8} does not hold"
}

@test "an optimize PR whose proof has no audit, a stale one or an unbound one is refused, and merges once it is audited" {
  merge_proof_pr
  refused "no audit of docs/proofs/scan.md@"
  proof_audit T14 docs/proofs/scan.md claim 0000000000000000000000000000000000000000
  : >"$STUB_CALLS/gh.log"
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "names blob 000000000000, not the head's"
  proof_audit T14 docs/proofs/scan.md claim "" altered
  : >"$STUB_CALLS/gh.log"
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "words its claim or negation otherwise than team proof packet writes them"
  no_merge_call
  proof_audit T14 docs/proofs/scan.md claim
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | wc -l)" 1
}

@test "an optimize PR's merge is refused when teamd does not answer, and --holds says 75 since that cannot be told now" {
  merge_proof_pr
  stub_command team-down
  printf '%s\n' 'if [[ $1 == proof ]]; then exit 75; fi' "exec \"$TEAM_CLI\" \"\$@\"" >"$STUB_FIXTURES/team-down.sh"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  TEAM_CLI=$BATS_TEST_TMPDIR/stubs/team-down run_bin -75 --separate-stderr team-merge T14 --holds "$head"
  assert_contains "$stderr" "the proofs the PR carries cannot be checked: teamd does not answer"
  TEAM_CLI=$BATS_TEST_TMPDIR/stubs/team-down run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "the proofs the PR carries cannot be checked: teamd does not answer"
  no_merge_call
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "the per-head word merges an optimize PR past a split or reversed audit" {
  merge_proof_pr
  proof_audit T14 docs/proofs/scan.md neither
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" head
  merge_again
  proof_audit T14 docs/proofs/scan.md negation
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" head
}

@test "a bug task's PR that changes a proof unaudited is refused as an optimize task's is" {
  merge_proof_pr
  sed -i 's/"path":"optimize"/"path":"bug"/' "$TEAM_HOME/ledger.jsonl"
  refused "no audit of docs/proofs/scan.md@"
}

# The library's <code> run in a fresh Bash that sources bin/lib/team.sh as every script does, with
# the test's stubs first on PATH and the lock directory in merge_dir: lock_library <-exit> <code>
lock_library() {
  merge_dir=$HOME/.local/state/agent-team/merge
  TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs run "$1" --separate-stderr bash -c 'set -euo pipefail; source "$1/bin/lib/team.sh"; eval "$2"' library "$REPO_ROOT" "$2"
}

# The looks the last lock_library took at the processes' open files, one line each: open_file_looks
open_file_looks() {
  stub_calls find | jq -c 'select(any(.[]; test("^/proc/[0-9]+/fd$")))'
}

# A find that logs each call and runs the machine's own: logging_find
logging_find() {
  local real
  real=$(command -v find)
  stub_command find
  stub_script find <<<"exec \"$real\" \"\$@\""
}

@test "every held merge lock is found by one look at the processes, however many lock files are left" {
  [[ -d /proc/self/fd ]] || skip "the machine has no /proc: the lsof cases hold it"
  local one two
  one=$(hold_merge_lock T3)
  two=$(hold_merge_lock T20)
  echo 4242 >"$HOME/.local/state/agent-team/merge/T14.lock"
  logging_find
  lock_library -0 merge_locks_held
  release_merge_lock "$one"
  release_merge_lock "$two"
  assert_equal "$output" '["T20","T3"]'
  assert_equal "$stderr" ""
  assert_equal "$(open_file_looks | wc -l)" 1
}

# held_says '<task>...': each <task> with whether merge_lock_held says it is held, one line, after
# <code> run in the same shell: held_says '<task>...' [<code>]
held_says() {
  lock_library -0 "${2:-}
    for task in $1; do if merge_lock_held \"\$task\"; then printf '%s held ' \"\$task\"; else printf '%s free ' \"\$task\"; fi; done"
}

@test "a run that keeps one look in MERGE_LOCKS_HELD is answered from it, with no look more, and one with no lock held keeps it too" {
  local pid answers looks
  pid=$(hold_merge_lock T3)
  logging_find
  held_says "T3 T14 T1" 'MERGE_LOCKS_HELD='"'"'["T14"]'"'"
  answers=$output
  held_says "T3" 'MERGE_LOCKS_HELD="[]"'
  answers+=$output
  looks=$(open_file_looks | wc -l)
  # The list itself is always a fresh look.
  lock_library -0 'MERGE_LOCKS_HELD="[]"; merge_locks_held'
  release_merge_lock "$pid"
  assert_equal "$answers" "T3 free T14 held T1 free T3 free "
  assert_equal "$looks" 0
  assert_equal "$output" '["T3"]'
}

@test "a MERGE_LOCKS_HELD a run inherits is never read, nor handed on" {
  local pid one all
  pid=$(hold_merge_lock T3)
  echo 4242 >"$HOME/.local/state/agent-team/merge/T14.lock"
  export MERGE_LOCKS_HELD='["T14"]'
  held_says "T3 T14"
  one=$output
  lock_library -0 merge_locks_held
  all=$output
  # Set by the run itself, it stays in the run.
  lock_library -0 'MERGE_LOCKS_HELD="[]"; bash -c '"'"'echo "${MERGE_LOCKS_HELD-unset}"'"'"
  release_merge_lock "$pid"
  assert_equal "$one$all$output" 'T3 held T14 free ["T3"]unset'
}

@test "a lock file nobody holds, one that is not there, no lock directory and a directory reached through a link" {
  local pid none free other linked
  merge_dir=$HOME/.local/state/agent-team/merge
  logging_find
  held_says "T3"
  none=$output
  lock_library -0 merge_locks_held
  none+=$output
  mkdir -p "$merge_dir"
  echo 4242 >"$merge_dir/T14.lock"
  held_says "T14 T3"
  free=$output
  lock_library -0 merge_locks_held
  free+=$output
  # Taken between two calls of one run, the second sees it.
  lock_library -0 'merge_lock_held T14 || printf "free "; exec 9>>"$HOME/.local/state/agent-team/merge/T14.lock"
    merge_lock_held T14 && printf "held "'
  free+=$output
  # Held, but of no task's name; and a directory of a task's name.
  pid=$(hold_file_lock "$merge_dir/T0.lock" -x)
  mkdir "$merge_dir/T7.lock"
  lock_library -0 merge_locks_held
  release_merge_lock "$pid"
  other=$output
  # The lock directory is a link: a process's open file is named by its real path.
  mv "$merge_dir" "$BATS_TEST_TMPDIR/real merge"
  ln -s "$BATS_TEST_TMPDIR/real merge" "$merge_dir"
  pid=$(hold_merge_lock T3)
  held_says "T3 T14"
  linked=$output
  lock_library -0 merge_locks_held
  release_merge_lock "$pid"
  linked+=$output
  assert_equal "$none" "T3 free []"
  assert_equal "$free" "T14 free T3 free []free held "
  assert_equal "$other" "[]"
  assert_equal "$linked" 'T3 held T14 free ["T3"]'
}

@test "on a machine with no /proc, one lsof is asked of every lock file, and names the held though it exits 1 for the one that is not" {
  local real
  merge_dir=$HOME/.local/state/agent-team/merge
  mkdir -p "$merge_dir" "$BATS_TEST_TMPDIR/no-proc"
  touch "$merge_dir"/T{3,14,20}.lock
  real=$(realpath "$merge_dir")
  export TEAM_PROC=$BATS_TEST_TMPDIR/no-proc
  stub_command lsof
  # As lsof -F n prints two processes, one with T3's lock open twice, and T20's not open.
  stub_script lsof <<SH
printf '%s\\n' p4242 f9 "n$real/T3.lock" f10 "n$real/T3.lock" p4243 f9 "n$real/T14.lock"
exit 1
SH
  lock_library -0 merge_locks_held
  assert_equal "$output$stderr" '["T14","T3"]'
  assert_equal "$(stub_calls lsof)" "[\"-F\",\"n\",\"--\",\"$real/T14.lock\",\"$real/T20.lock\",\"$real/T3.lock\"]"
  held_says "T3 T20"
  assert_equal "$output" "T3 held T20 free "
  # One that cannot be run holds nothing.
  stub_script lsof <<<'exit 127'
  lock_library -0 merge_locks_held
  assert_equal "$output$stderr" "[]"
}

@test "the answers a run inherits for the snapshot's shared reads change no merge: the default word is read from the ledger" {
  default_word
  mkdir "$BATS_TEST_TMPDIR/inherited-rules"
  echo 1 >"$BATS_TEST_TMPDIR/inherited-rules/owner%2Fproj main.status"
  touch "$BATS_TEST_TMPDIR/inherited-rules/owner%2Fproj main.out" "$BATS_TEST_TMPDIR/inherited-rules/owner%2Fproj main.err"
  echo '[{"ts":"2026-10-22T03:00:00Z","task":"T14","event":"merge-default-withdrawn","scope":"all","message":{"door":"discord","id":"1"}}]' \
    >"$BATS_TEST_TMPDIR/inherited-events"
  export DEFAULT_EVENTS_FILE=$BATS_TEST_TMPDIR/inherited-events BASE_RULES_DIR=$BATS_TEST_TMPDIR/inherited-rules
  MERGE_LOCKS_HELD='["T14"]' run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}
