#!/usr/bin/env bats
# shellcheck disable=SC2154 # head and approved are helpers/merge.bash's
# The one table of merge_authority's readers: each case is one ledger and registry of T14's PR #5
# of proj (helpers/merge.bash: green on GitHub, its plan's files real), whose reviewer's pass
# team-next takes, and then team-sweep and team-state --json read it, with GitHub and Discord
# stubbed. Every reader must say the same of the default word: whether it holds on the ledger, with
# the same ledger reasons. team-merge, which reads merge_gates in its place, then merges or refuses
# as the case says, on what the ledger cannot show (Discord, git, the plan's files) as well: where
# the gates differ from the word the readers read, the case gives team-merge's own reasons.

load helpers/common
load helpers/inbox
load helpers/merge
load helpers/proof

COORDINATOR=1562486564871995482

teardown() {
  teamd_test_stop
}

# T14's builder and reviewer launches in its worktree, in the project it was opened in, so
# team-next takes the reviewer's verdict.
launches() {
  local wt=$BATS_TEST_TMPDIR/wt project
  project=$(jq -r 'select(.task == "T14" and .event == "opened") | .project' "$TEAM_HOME/ledger.jsonl" | tail -n 1)
  event T14 launch "{role: \"builder\", session: \"b0000001\", worktree: \"$wt\", toolkits: [], project: \"$project\",
    branch: \"feat/T14-tooling\"}"
  event T14 launch "{role: \"reviewer\", session: \"r0000001\", worktree: \"$wt\", toolkits: [], project: \"$project\",
    branch: \"feat/T14-tooling\"}"
}

# passes: r0000001's verdict report, a pass of $head with no guarded area and every findings count
# 0, sent through team mcp over the socket of a fresh teamd serve that reads the ledger the case
# wrote, as the session's report tool sends it; leaves the report's id in id, for team-next T14
# --report "$id".
passes() {
  teamd_test_stop
  mcp_report T14 r0000001 T14-reviewer "$(jq -cn --arg h "$head" '{kind: "verdict",
    fields: {verdict: "pass", target: $h, guarded: [],
      findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}}}')"
}

# Daniel's message <message> on the stub Discord, in channel <channel> (the task's thread by
# default), from user 757: discord_has <message> [<channel>]
discord_has() {
  daniel_said "$1" "${2:-1563}"
}

# said <kind> <task> <scope> <message> [<channel>]: a merge-default-withdrawn or
# merge-default-restored logged under <task>, in the task's thread by default.
said() {
  event "$2" "$1" "{scope: \"$3\", message: \"$4\", channel: \"${5:-1563}\"}"
}

# Feed the case to every reader and check what each says: readers <holds> <ledger reasons as a JSON
# list> <merge>, team-next --ci's line naming agent-review as GitHub's stub shows it once the checks
# passed (success, or a case's own review_shown: with the reviewer App on, the check team-next
# posts at the pass, team-review-check the stub, is read back from GitHub's stub), <merge> being
# "default" (team-merge merges) or "refused" (it refuses, naming each ledger reason, then any
# further reason given after it): readers <holds> <reasons> <merge> [<team-merge's reason>...]
readers() {
  local holds=$1 reasons=$2 merge=$3
  reader_lines "$holds" "$reasons"
  merged_by_team_merge "$reasons" "$merge" "${@:4}"
}

# What each reader but team-merge says of the default word: reader_lines <holds> <reasons> [again],
# the reviewer's pass taken first unless <again> says a case already ran it. The two readers that
# read more than the ledger before team-merge's first try, team-next (the proofs' audits) and
# team-state (GitHub's files, while the PR awaits the merge), say what a case sets in next_holds,
# state_holds and state_reasons, and next_extra, the text the ask has besides.
reader_lines() {
  local holds=$1 reasons=$2 shown=${review_shown:-success}
  local next_holds=${next_holds:-$holds} state_holds=${state_holds:-$holds} state_reasons=${state_reasons:-$reasons}
  stub_reply claude '[]'

  # team-next takes the reviewer's pass, which arms the checks wait, and the wait, once the checks
  # passed, says what to do with it.
  if [[ ${3:-} != again ]]; then
    passes
    run_bin -0 --separate-stderr team-next T14 --report "$id"
    assert_equal "${lines[-1]%%:*}" "checks"
    ci_wait_ends passed "$head"
  fi
  run_bin -0 --separate-stderr team-next T14 --ci
  if [[ $next_holds == true ]]; then
    assert_equal "${lines[-1]}" \
      "merge on the default word: run team-merge T14 for https://github.com/owner/proj/pull/5 at $head, agent-review $shown, checks green"
  elif [[ -n ${next_extra:-} ]]; then
    assert_contains "${lines[-1]}" "merge ask: https://github.com/owner/proj/pull/5 at $head, "
    assert_contains "${lines[-1]}" "$next_extra"
  else
    assert_equal "${lines[-1]#merge ask: }" "https://github.com/owner/proj/pull/5 at $head, agent-review $shown, checks green"
  fi

  # team-sweep sends the coordinator to the merge only on a default word that holds.
  if [[ $holds == true ]]; then
    run_bin -1 team-sweep
    assert_equal "$output" "T14 merge-due: awaiting the merge of https://github.com/owner/proj/pull/5 on the default word, the approved plan, with no ask open; next: run team-merge T14; on a refusal, the PR joins the waiting list"
  else
    run_bin -0 team-sweep
    assert_equal "$output" ""
  fi

  # team-state says the same, with the same ledger reasons.
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -c '.pr.merge_authority.words[] | select(.word == "default") | [.holds, .reasons]' <<<"$output")" \
    "$(jq -c --argjson holds "$state_holds" '[$holds, .]' <<<"$state_reasons")"

  # The waiting list asks for the PR exactly when the default word does not hold.
  run_bin -0 team inbox
  if [[ $holds == true ]]; then
    [[ $(waiting_items_shown) != *"ready to merge at ${head:0:7}"* ]]
  else
    assert_contains "$(waiting_items_shown)" "T14 The tooling: ready to merge at ${head:0:7} <https://github.com/owner/proj/pull/5>"
  fi
}

# team-merge merges, or refuses naming each reason: merged_by_team_merge <reasons> <merge>
# [<team-merge's reason>...]
merged_by_team_merge() {
  local reasons=$1 merge=$2
  : >"$STUB_CALLS/gh.log"
  if [[ $merge == refused ]]; then
    local all=()
    mapfile -t all < <(jq -r '.[]' <<<"$reasons")
    refused "${all[@]}" "${@:3}"
  else
    run_bin -0 --separate-stderr team-merge T14
    assert_equal "$(merged_events | jq -r .approval)" "$merge"
  fi
}

@test "a coordinator's approval on a product project: the default word holds, and merges" {
  approved_plan coordinator
  launches
  readers true '[]' default
}

@test "Daniel's approval on a product project, read back from their message: the default word holds, and merges" {
  approved_plan Daniel
  event T14 answered '{id: "plan-T14", answer: "yes", message: "1562661774950400000"}'
  launches
  readers true '[]' default
  assert_equal "$(merged_events | jq -r .message.id)" 1562661774950400000
}

@test "a legacy approval, logged before T276 with no plan, is the coordinator's and holds for a product project" {
  approved_plan coordinator
  jq -c 'if .event == "plan-approved" then {ts, task, event, by: "Daniel"} else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  launches
  readers true '[]' default
}

@test "a withdrawn approval: no reader says the default word holds, and team-next takes no verdict" {
  approved_plan coordinator
  launches
  event T14 plan-approval-withdrawn '{message: "1562661774950400001"}'
  local reasons='["T14'"'"'s plan approval was withdrawn at 2026-10-22T02:00:00Z in Discord message 1562661774950400001: approve the plan again"]'
  stub_reply claude '[]'
  passes
  run_bin -1 --separate-stderr team-next T14 --report "$id"
  assert_contains "$stderr" "withdrawn"
  # The sweep sends the coordinator to no merge, only to arm the pass's checks wait, which a
  # withdrawal does not refuse and whose end asks Daniel for the per-head word.
  run_bin -1 team-sweep
  assert_contains "$output" "T14 ci-due: the checks of https://github.com/owner/proj/pull/5 at ${head:0:8} have had no wait end for "
  [[ $output != *merge-due* ]]
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -c '.pr.merge_authority.words[1] | [.holds, .reasons]' <<<"$output")" "$(jq -c '[false, .]' <<<"$reasons")"
  refused "$(jq -r '.[0]' <<<"$reasons")" "$(refusal_foot)"
}

@test "the queued note's case: the team's own project with the coordinator's approval is never due, and refused" {
  review_app_off
  approved_plan coordinator
  proj_checkout
  as_project agent-team
  launches
  readers false '["the team'"'"'s own project merges unattended only behind the reviewer App'"'"'s check, which is not set up"]' refused \
    "$(refusal_foot)"
}

@test "Daniel's approval on the team's own project, with the reviewer App off: the default word does not hold" {
  review_app_off
  approved_plan Daniel
  event T14 answered '{id: "plan-T14", answer: "yes", message: "1562661774950400000"}'
  proj_checkout
  as_project agent-team
  launches
  readers false '["the team'"'"'s own project merges unattended only behind the reviewer App'"'"'s check, which is not set up"]' refused \
    "$(refusal_foot)"
}

@test "a withdrawal for the task, for its project or for all holds the default word back, read by no reader" {
  local scope reasons
  for scope in task proj all; do
    : >"$TEAM_HOME/ledger.jsonl"
    rm -f "$STUB_CALLS"/*.log
    open_task
    approved_plan coordinator
    launches
    if [[ $scope == task ]]; then said merge-default-withdrawn T14 task 1562661774950400002; else said merge-default-withdrawn T9 "$scope" 1562661774950400002; fi
    case $scope in
      task) reasons=T14 ;;
      proj) reasons="project proj" ;;
      all) reasons="every project" ;;
    esac
    reasons+=" at 2026-10-22T02:00:00Z in Discord message 1562661774950400002, and not given back since"
    reader_lines false "$(jq -cn --arg w "$reasons" '["the default word was withdrawn for \($w)"]')"
    merged_by_team_merge "$(jq -cn --arg w "$reasons" '["merges were stopped for \($w)"]')" refused
    assert_equal "$(reads)" ""
  done
}

@test "T278's C3: a giving back of all after a project's withdrawal gives the default word back, read back from Discord" {
  approved_plan coordinator
  launches
  said merge-default-withdrawn T9 proj 1562661774950400002
  said merge-default-restored T14 all 1562661774950400003
  discord_has 1562661774950400003
  readers true '[]' default
}

@test "an old per-head word on a head the PR moved past: every reader names the default word, and the PR merges" {
  moved_head own
  old_merge_word "$approved"
  # The builder's PR message after its commit logs the PR at the head it moved to.
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\", project: \"proj\"}"
  launches
  readers true '[]' default
}

@test "a plan changed since its approval holds on the ledger for every reader, and team-merge refuses it, to approve it again" {
  approved_plan coordinator
  launches
  echo "# T14 spec, edited" >"$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md"
  readers true '[]' refused \
    "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md): approve it again" "$(refusal_foot)"
}

@test "Daniel's approval on the team's own project, with the reviewer App on: the default word holds for every reader, and merges behind the App's check" {
  as_project agent-team
  app_on
  proj_checkout
  approved_plan Daniel
  event T14 answered '{id: "plan-T14", answer: "yes", message: "1562661774950400000"}'
  launches
  readers true '[]' default
  assert_equal "$(merged_events | jq -r .check_run)" 4242
  # team-next posted the App's check on the reviewed head, from the reviewer's session.
  assert_equal "$(stub_calls team-review-check)" \
    "$(jq -cn --arg h "$head" '["https://github.com/owner/proj/pull/5", $h, "success", "T14'"'"'s review of \($h[:8]) passed"]')"
}

@test "the coordinator's or a legacy approval on the team's own project, with the reviewer App on and no standing word: no reader says the default word holds, and team-merge merges" {
  local by reasons
  for by in coordinator legacy; do
    : >"$TEAM_HOME/ledger.jsonl"
    rm -f "$STUB_CALLS"/*.log
    open_task
    green_pr
    as_project agent-team
    app_on
    proj_checkout
    approved_plan coordinator
    if [[ $by == legacy ]]; then
      jq -c 'if .event == "plan-approved" then {ts, task, event, by: "Daniel"} else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
      mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
      reasons="the team's own project merges unattended only on a plan Daniel approved, and T14's approval at 2026-10-22T02:00:00Z is a legacy one, logged with no plan: ask Daniel to approve it"
    else
      reasons="the team's own project merges unattended on a plan the coordinator approved only under Daniel's standing merge word, which is not given: ask Daniel to approve T14's plan, or for the per-head word"
    fi
    launches
    reader_lines false "$(jq -cn --arg r "$reasons" '[$r]')"
    merged_by_team_merge '[]' default
  done
}

# The team's own project with the App on and a plan the coordinator approved, under Daniel's
# standing merge word (message 1562692000000000100 in #coordinator, logged under T9).
standing_case() {
  as_project agent-team
  app_on
  proj_checkout
  approved_plan coordinator
  event T9 merge-delegated "{message: \"1562692000000000100\", channel: \"$COORDINATOR\"}"
  discord_has 1562692000000000100 "$COORDINATOR"
  launches
}

@test "the coordinator's approval on the team's own project, under Daniel's old standing merge word: the default word holds for every reader, and the merge does not name it" {
  standing_case
  readers true '[]' default
  assert_equal "$(merged_events | jq -c '[.by, .delegation, .check_run]')" "$(jq -cn --arg by "the plan $COORDINATOR_PLAN" '[$by, null, 4242]')"
  # team-state names the standing word in the default word's facts.
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -r '.pr.merge_authority.words[] | select(.word == "default") | .facts.delegation.message | .id // .' <<<"$output")" 1562692000000000100
}

@test "Daniel's withdrawal of the standing merge word, logged, turns every reader to asking, naming when and in which message, and team-merge merges" {
  standing_case
  event T9 merge-delegation-withdrawn "{message: \"1562692000000000200\", channel: \"$COORDINATOR\", reason: \"Daniel withdrew it\"}"
  reader_lines false '["the team'"'"'s own project merges unattended on a plan the coordinator approved only under Daniel'"'"'s standing merge word, which Daniel withdrew at 2026-10-22T02:00:00Z in Discord message 1562692000000000200: ask Daniel to approve T14'"'"'s plan, or for the per-head word"]'
  merged_by_team_merge '[]' default
}

@test "the standing merge word's reasons and the readers agree with the App off: nothing changes" {
  review_app_off
  proj_checkout
  as_project agent-team
  approved_plan coordinator
  event T9 merge-delegated "{message: \"1562692000000000100\", channel: \"$COORDINATOR\"}"
  discord_has 1562692000000000100 "$COORDINATOR"
  launches
  readers false '["the team'"'"'s own project merges unattended only behind the reviewer App'"'"'s check, which is not set up"]' refused "$(refusal_foot)"
}

@test "a head on the short list: the ledger says merge, team-state, which reads GitHub's files, still asks, and team-merge merges" {
  standing_case
  files src/tooling.py bin/team-merge
  scope src/ bin/
  state_holds=false state_reasons='["bin/team-merge is a guarded path (guardrails): a change there comes back to Daniel"]' reader_lines true '[]'
  merged_by_team_merge '[]' default
}

@test "a split proof audit: the ledger says merge until team-merge's first try logs the refusal, then the readers ask, and the plan approved again ends the refusal" {
  standing_case
  merge_proof docs/proofs/scan.md "$(proof_text T14)"
  as_optimize
  proof_audit T14 docs/proofs/scan.md neither
  local audit="the audit of docs/proofs/scan.md is split: rework the proof until a fresh audit holds, or ask Daniel whether to drop the task"
  # team-next's merge ask names the audit before the try, as it does today.
  next_holds=false next_extra="audit split" reader_lines true '[]'
  : >"$STUB_CALLS/gh.log"
  refused "$audit" "$(refusal_foot)"
  jq -c '. + {ts: "2026-10-22T06:00:00Z", task: "T14", event: "merge-word-refused"}' <<<"$refusals" >>"$TEAM_HOME/ledger.jsonl"
  local why
  # The refusal names every reason team-merge saw, the audit among them.
  assert_contains "$(jq -r '.reasons | join("; ")' <<<"$refusals")" "$audit"
  why=$(jq -r --arg h "${head:0:7}" '"team-merge refused the default word at \($h) at 2026-10-22T06:00:00Z: \(.reasons | join("; ")): ask Daniel for the per-head word"' <<<"$refusals" | jq -Rc .)
  next_extra="audit split" reader_lines false "$(jq -cn --argjson why "$why" '[$why]')" again
  # The plan approved again ends the refusal the ledger shows, and a run that still refuses logs a
  # new one.
  plan_approved coordinator
  next_holds=false next_extra="audit split" reader_lines true '[]' again
  : >"$STUB_CALLS/gh.log"
  refused "$audit" "$(refusal_foot)"
  # The ended refusal put back above and the new one.
  assert_equal "$(jq -c . <<<"$refusals" | wc -l)" 2
}

@test "Daniel's approval on the team's own project, the App's check missing: it holds on the ledger for every reader, and team-merge refuses it" {
  as_project agent-team
  app_on
  app_runs
  proj_checkout
  approved_plan Daniel
  event T14 answered '{id: "plan-T14", answer: "yes", message: "1562661774950400000"}'
  launches
  # The check team-next posts at the pass is not on GitHub's stub, so the checks wait's line names
  # it missing, as team-merge does.
  local review_shown=missing
  readers true '[]' refused "the reviewer App's agent-review check is missing on the head ${head:0:7}"
}

@test "the coordinator's approval on a project the reviewer App posts for: the default word holds for every reader, and merges behind the App's check" {
  app_on
  review_app_lists owner/proj
  approved_plan coordinator
  launches
  readers true '[]' default
  assert_equal "$(merged_events | jq -r .check_run)" 4242
  assert_equal "$(merged_events | jq -r .by)" "the plan $COORDINATOR_PLAN"
  # team-next posted the App's check on the reviewed head, as on the team's own project.
  assert_equal "$(stub_calls team-review-check)" \
    "$(jq -cn --arg h "$head" '["https://github.com/owner/proj/pull/5", $h, "success", "T14'"'"'s review of \($h[:8]) passed"]')"
}

@test "a listed project with the reviewer App off reads the commit status, as an unlisted one does" {
  review_app_off
  review_app_lists owner/proj
  approved_plan coordinator
  launches
  readers true '[]' default
  assert_equal "$(merged_events | jq -r .check_run)" null
  [[ ! -s $STUB_CALLS/team-review-check.log ]]
}
