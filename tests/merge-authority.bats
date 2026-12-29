#!/usr/bin/env bats
# shellcheck disable=SC2154 # head and approved are helpers/merge.bash's
# The one table of merge_gates' readers: each case is one ledger and registry of T14's PR #5 of
# proj (helpers/merge.bash: green on GitHub, its plan's files real), whose reviewer's pass
# team-next takes, and then team-next --ci, team-sweep and team-state --json read it, with GitHub
# and Discord stubbed. Every reader must say the same of the merge: whether its gates hold on the
# ledger, with the same reasons. team-merge then merges or refuses as the case says, on what the
# ledger cannot show (Discord, git, the plan's files, GitHub) as well.

load helpers/common
load helpers/inbox
load helpers/merge
load helpers/proof
load helpers/pick
load helpers/ask-stub

teardown() {
  teamd_test_stop
}

# T14's builder and reviewer launches in its worktree, in the project it was opened in, so
# team-next takes the reviewer's verdict; and the lease this machine's, which the checks wait
# confirms before it merges.
launches() {
  local wt=$BATS_TEST_TMPDIR/wt project
  [[ -e $TEAM_HOME/.git ]] || hold_lease >/dev/null
  project=$(jq -r 'select(.task == "T14" and .event == "opened") | .project' "$TEAM_HOME/ledger.jsonl" | tail -n 1)
  event T14 launch "{role: \"builder\", session: \"b0000001\", worktree: \"$wt\", toolkits: [], project: \"$project\",
    branch: \"feat/T14-tooling\"}"
  event T14 launch "{role: \"reviewer\", session: \"r0000001\", worktree: \"$wt\", toolkits: [], project: \"$project\",
    branch: \"feat/T14-tooling\"}"
}

# passes [<session>]: the verdict report of reviewer <session> (r0000001 by default), a pass of
# $head with no guarded area and every findings count 0, sent through team mcp over the socket of a
# fresh teamd serve that reads the ledger the case wrote, as the session's report tool sends it;
# leaves the report's id in id, for team-next T14 --report "$id".
passes() {
  teamd_test_stop
  mcp_report T14 "${1:-r0000001}" T14-reviewer "$(jq -cn --arg h "$head" '{kind: "verdict",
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

# Feed the case to every reader and check what each says, then to team-merge:
# readers <gates> <reasons as a JSON list> <merge> [<team-merge's reason>...], <gates> as
# reader_lines reads it, <merge> being "default" (team-merge merges) or "refused" (it refuses,
# naming each of the reasons, then any further one given after it).
readers() {
  reader_lines "$1" "$2"
  merged_by_team_merge "${@:2}"
}

# What each reader but team-merge says: reader_lines <gates> <reasons> [again], the reviewer's
# pass taken first unless <again> says a case already ran it. <gates> is
#   holds    every gate the ledger shows holds, and no refusal stands: <reasons> is []
#   held     a gate does not hold, for <reasons>
#   stopped  Daniel stopped merges, the first of <reasons>
#   refused  the gates hold, and team-merge refused the head for <reasons>
#
# team-next names agent-review as GitHub's stub shows it once the checks passed (success, or a
# case's own review_shown: with the reviewer App on, the check team-next posts at the pass, by the
# stub team-review-check, is read back from GitHub's stub). It reads the proofs' audits too, which
# a case names in next_reasons, a JSON list, with the line's text after the reasons in next_after.
reader_lines() {
  local gates=$1 reasons=$2 url=https://github.com/owner/proj/pull/5 first state_gates
  local facts="$url at $head, agent-review ${review_shown:-success}, checks green"
  local next_reasons=${next_reasons:-$reasons}
  first=$(jq -r '.[0] + if length > 1 then " (and \(length - 1) more)" else "" end' <<<"$reasons")
  stub_reply claude '[]'

  # team-next takes the reviewer's pass, which arms the checks wait.
  if [[ ${3:-} != again ]]; then
    passes
    run_bin -0 --separate-stderr team-next T14 --report "$id"
    assert_equal "${lines[-1]%%:*}" "checks"
  fi

  # The wait, once the checks passed, runs team-merge (the logging stub here) or says why not.
  ci_wait_ends passed "$head"
  rm -f "$STUB_CALLS/team-merge.log"
  run_bin -0 --separate-stderr team-next T14 --ci
  if [[ $next_reasons == '[]' ]]; then
    assert_equal "${lines[-1]}" "merge: $facts"
    assert_equal "$(stub_calls team-merge)" '["T14"]'
  else
    assert_equal "${lines[-1]}" "merge held: $facts; $(jq -r 'join("; ")' <<<"$next_reasons")${next_after:-}"
    assert_equal "$(stub_calls team-merge)" ""
  fi
  real_team_merge

  # team-sweep sends the coordinator to the merge while the gates hold, and names what holds it
  # once they do not, but for a stop, which Daniel means.
  case $gates in
    holds)
      run_bin -1 team-sweep
      assert_equal "$output" "T14 merge-due: awaiting the merge of $url, whose gates hold; next: run team-merge T14"
      ;;
    stopped)
      run_bin -0 team-sweep
      assert_equal "$output" ""
      ;;
    *)
      run_bin -1 team-sweep
      assert_equal "$output" \
        "T14 merge-held: $url at ${head:0:7} does not merge: $first; next: clear it (sops/merging.md, \"When a gate does not hold\"), then run team-merge T14"
      ;;
  esac

  # team-state says the same, with the same reasons.
  case $gates in
    holds) state_gates='[true, [], null, false]' ;;
    held) state_gates="[false, $reasons, null, false]" ;;
    stopped) state_gates="[false, $reasons, null, true]" ;;
    refused) state_gates="[true, [], $reasons, false]" ;;
  esac
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -c '.pr.merge_gates | [.holds, .reasons, .refused.reasons, .stopped != null]' <<<"$output")" \
    "$(jq -c . <<<"$state_gates")"

  # The waiting list asks Daniel for no merge, whatever the gates say.
  run_bin -0 team inbox
  [[ $(waiting_items_shown) != *"$url"* ]]
}

# The checkout's team-merge back in place of the stub ci_wait_ends leaves there.
real_team_merge() {
  rm -f "${CODE_CHECKOUT:?}/bin/team-merge"
  ln "$(shared bin "$REPO_ROOT/bin")/team-merge" "$CODE_CHECKOUT/bin/team-merge"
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

# The refusal that refused took out of the ledger, back in it as team-merge left it.
refusal_stands() {
  jq -c '. + {ts: "2026-10-22T06:00:00Z", task: "T14", event: "merge-word-refused"}' <<<"$refusals" >>"$TEAM_HOME/ledger.jsonl"
}

@test "from the review's pass to the merge, nothing asks Daniel for a word: the checks wait merges the PR, and the one post says it merged" {
  approved_plan coordinator
  launches
  stub_reply claude '[]'
  passes
  local said
  run_bin -0 team-next T14 --report "$id"
  said=$output
  run_bin -0 team inbox
  [[ $(waiting_items_shown) != *"pull/5"* ]]
  REAL_TEAM_MERGE=1 ci_wait_ends passed "$head"
  run_bin -0 team-next T14 --ci
  said+=$'\n'$output
  assert_contains "$said" "merge: https://github.com/owner/proj/pull/5 at $head, agent-review success, checks green"
  assert_equal "$(merged_events | jq -r .approval)" default
  assert_equal "$(grep -iE 'merge ask|merge word|default word|carried word|ask Daniel' <<<"$said")" ""
  assert_equal "$(jq -r 'select(.event == "asked" or .event == "inbox-posted" or .event == "merge-approved") | .event' "$TEAM_HOME/ledger.jsonl")" ""
  assert_equal "$(posted | jq -r .content)" "$(merge_post "\`git revert $merge\`")"
}

@test "a checks wait that ends while another team-merge holds the task's lock says which PR it lands and merges nothing, and the next one merges" {
  local lock=$HOME/.local/state/agent-team/merge/T14.lock held
  approved_plan coordinator
  with_queue
  launches
  stub_reply claude '[]'
  passes
  run_bin -0 team-next T14 --report "$id"
  REAL_TEAM_MERGE=1 ci_wait_ends passed "$head"
  mkdir -p "${lock%/*}"
  exec {held}<>"$lock"
  echo 41 >"$lock"
  flock -x "$held"
  run_bin -0 team-next T14 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "team-merge is already landing https://github.com/owner/proj/pull/5 (pid 41)"
  assert_equal "$(merged_events)" ""
  exec {held}>&-
  run_bin -0 team-next T14 --ci
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a coordinator's approval on a product project: the gates hold, and it merges" {
  approved_plan coordinator
  launches
  readers holds '[]' default
}

@test "Daniel's approval on a product project, read back from their message: the gates hold, and it merges" {
  approved_plan Daniel
  event T14 answered '{id: "plan-T14", answer: "yes", message: "1562661774950400000"}'
  launches
  readers holds '[]' default
  assert_equal "$(merged_events | jq -r .message.id)" 1562661774950400000
}

@test "a legacy approval, logged before T276 with no plan, is the coordinator's and holds for a product project" {
  approved_plan coordinator
  jq -c 'if .event == "plan-approved" then {ts, task, event, by: "Daniel"} else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  launches
  readers holds '[]' default
}

@test "a withdrawn approval: no reader says the gates hold, and team-next takes no verdict" {
  approved_plan coordinator
  launches
  event T14 plan-approval-withdrawn '{message: "1562661774950400001"}'
  local reasons='["T14'"'"'s plan approval was withdrawn at 2026-10-22T02:00:00Z in Discord message 1562661774950400001: approve the plan again"]'
  stub_reply claude '[]'
  passes
  run_bin -1 --separate-stderr team-next T14 --report "$id"
  assert_contains "$stderr" "withdrawn"
  # The sweep sends the coordinator to no merge, only to arm the pass's checks wait, which a
  # withdrawal does not refuse and whose end says what holds the merge.
  run_bin -1 team-sweep
  assert_contains "$output" "T14 ci-due: the checks of https://github.com/owner/proj/pull/5 at ${head:0:8} have had no wait end for "
  [[ $output != *merge-due* && $output != *merge-held* ]]
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -c '.pr.merge_gates | [.holds, .reasons]' <<<"$output")" "$(jq -c '[false, .]' <<<"$reasons")"
  refused "$(jq -r '.[0]' <<<"$reasons")" "$(refusal_foot)"
}

@test "the queued note's case: the team's own project with the coordinator's approval is never due, and refused" {
  review_app_off
  approved_plan coordinator
  proj_checkout
  as_project agent-team
  launches
  readers held '["the team'"'"'s own project merges unattended only behind the reviewer App'"'"'s check, which is not set up"]' refused \
    "$(refusal_foot)"
}

@test "Daniel's approval on the team's own project, with the reviewer App off: a gate does not hold" {
  review_app_off
  approved_plan Daniel
  event T14 answered '{id: "plan-T14", answer: "yes", message: "1562661774950400000"}'
  proj_checkout
  as_project agent-team
  launches
  readers held '["the team'"'"'s own project merges unattended only behind the reviewer App'"'"'s check, which is not set up"]' refused \
    "$(refusal_foot)"
}

@test "a stop of merges for the task, for its project or for all: every reader says so, and none reads it back from Discord" {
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
    readers stopped "$(jq -cn --arg w "$reasons" '["merges were stopped for \($w)"]')" refused
    assert_equal "$(reads)" ""
  done
}

@test "T278's C3: a giving back of all after a project's withdrawal lets merges go on" {
  approved_plan coordinator
  launches
  said merge-default-withdrawn T9 proj 1562661774950400002
  said merge-default-restored T14 all 1562661774950400003
  discord_has 1562661774950400003
  readers holds '[]' default
}

@test "an old per-head word on a head the PR moved past: it changes nothing, and the PR merges" {
  moved_head own
  old_merge_word "$approved"
  # The builder's PR message after its commit logs the PR at the head it moved to.
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\", project: \"proj\"}"
  launches
  readers holds '[]' default
}

@test "a plan changed since its approval: team-merge's refusal ends merge-due and starts merge-held, and the plan put back merges with no line logged" {
  approved_plan coordinator
  launches
  local spec=$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md
  local changed="the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md): approve it again"
  cp "$spec" "$BATS_TEST_TMPDIR/spec-approved.md"
  echo "# T14 spec, edited" >"$spec"
  readers holds '[]' refused "$changed" "$(refusal_foot)"
  refusal_stands
  reader_lines refused "$(jq -c .reasons <<<"$refusals")" again
  cp "$BATS_TEST_TMPDIR/spec-approved.md" "$spec"
  merged_by_team_merge '[]' default
}

@test "Daniel's approval on the team's own project, with the reviewer App on: the gates hold for every reader, and it merges behind the App's check" {
  as_project agent-team
  app_on
  proj_checkout
  approved_plan Daniel
  event T14 answered '{id: "plan-T14", answer: "yes", message: "1562661774950400000"}'
  launches
  readers holds '[]' default
  assert_equal "$(merged_events | jq -r .check_run)" 4242
  # team-next posted the App's check on the reviewed head, from the reviewer's session.
  assert_equal "$(stub_calls team-review-check)" \
    "$(jq -cn --arg h "$head" '["https://github.com/owner/proj/pull/5", $h, "success", "T14'"'"'s review of \($h[:8]) passed"]')"
}

# The team's own project with the App on and a plan the coordinator approved.
own_case() {
  as_project agent-team
  app_on
  proj_checkout
  approved_plan coordinator
  launches
}

@test "the coordinator's or a legacy approval on the team's own project, with the reviewer App on: the gates hold for every reader, and an old standing merge word, given or withdrawn, changes nothing" {
  local by
  for by in coordinator legacy delegated withdrawn; do
    : >"$TEAM_HOME/ledger.jsonl"
    rm -f "$STUB_CALLS"/*.log
    open_task
    green_pr
    own_case
    case $by in
      legacy)
        jq -c 'if .event == "plan-approved" then {ts, task, event, by: "Daniel"} else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
        mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
        ;;
      delegated | withdrawn) event T9 merge-delegated '{message: "1562692000000000100", channel: "1562486564871995482"}' ;;
    esac
    [[ $by != withdrawn ]] ||
      event T9 merge-delegation-withdrawn '{message: "1562692000000000200", channel: "1562486564871995482", reason: "Daniel withdrew it"}'
    readers holds '[]' default
    assert_equal "$(merged_events | jq -c '[.delegation, .check_run]')" '[null,4242]'
  done
}

# own_case whose head changes a guarded path, with what the guard review's launch reads: the head a
# real commit in the task's worktree, a real one too, and the code checkout's roles, settings,
# templates and toolkits; the launch's session is c0000001.
guarded_case() {
  local dir
  proj_checkout
  rm -r "${BATS_TEST_TMPDIR:?}/wt"
  git -C "${primary:?}" worktree add -q "$BATS_TEST_TMPDIR/wt" feat/T14-tooling
  head=$(git -C "${primary:?}" rev-parse feat/T14-tooling)
  green_pr
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\", project: \"proj\"}"
  own_case
  files src/tooling.py bin/team-merge
  scope src/ bin/
  for dir in roles settings templates toolkits; do ln -s "$REPO_ROOT/$dir" "$CODE_CHECKOUT/$dir"; done
  stub_script claude <<<'if [[ $* == "agents --json" ]]; then echo "[]"; else echo "Started background session c0000001 (x)."; fi'
}

@test "a head that changes a guarded path: the review's pass launches the guard review, whose pass every reader takes as the gates holding, and it merges" {
  guarded_case
  passes
  run_bin -0 --separate-stderr team-next T14 --report "$id"
  assert_equal "$(jq -r 'select(.event == "launch" and .session == "c0000001") | "\(.role) \(.brief)"' "$TEAM_HOME/ledger.jsonl")" \
    "reviewer brief-guard-review-1"
  passes c0000001
  run_bin -0 --separate-stderr team-next T14 --report "$id"
  assert_equal "${lines[-1]%%:*}" "checks"
  reader_lines holds '[]' again
  merged_by_team_merge '[]' default
}

@test "a guarded path the review did not name, its checks over first: team-merge logs its refusal, and the guard review's pass merges the PR with no other step" {
  local reason
  guarded_case
  passes
  run_bin -0 --separate-stderr team-next T14 --report "$id"
  reason="the change is guarded (guardrails) and no guard review has passed ${head:0:7}: run team-next T14 --report $id"
  REAL_TEAM_MERGE=1 ci_wait_ends passed "$head"
  run_bin -1 --separate-stderr team-next T14 --ci
  assert_contains "$output$stderr" "$reason"
  assert_equal "$(word_refusals | jq -c '[.word, .head, .reasons]')" \
    "$(jq -cn --arg h "$head" --arg r "$reason" '["default", $h, [$r]]')"
  assert_equal "$(merged_events)" ""

  # Nobody is asked to clear what the guard review at work will.
  stub_script claude <<<"echo '$(jq -cn --arg wt "$BATS_TEST_TMPDIR/wt" \
    '[{id: "c0000001", sessionId: "c0000001-1111-4222-8333-444455556666", kind: "background", pid: 4242,
      startedAt: 1761098400000, name: "T14-reviewer", cwd: $wt, status: "busy", state: "working"}]')'"
  run_bin -0 team-sweep
  assert_equal "$output" ""

  passes c0000001
  run_bin -0 --separate-stderr team-next T14 --report "$id"
  assert_equal "${lines[-1]%%:*}" "checks"
  run_bin -0 --separate-stderr team-next T14 --ci
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a split proof audit: the ledger says merge until team-merge's refusal is logged, then every reader names the audit, and the plan approved again ends the refusal" {
  own_case
  merge_proof docs/proofs/scan.md "$(proof_text T14)"
  # The proof's commit is the PR's new head, so the App's check is on it.
  app_posts
  as_optimize
  proof_audit T14 docs/proofs/scan.md neither
  local audit="the audit of docs/proofs/scan.md is split: rework the proof until a fresh audit holds, or ask Daniel whether to drop the task"
  local split
  split=$(jq -cn --arg a "$audit" '[$a]')
  local next_after="; proof docs/proofs/scan.md: audit split, weakest point: one run only"
  # The checks wait reads the audits itself, so it runs no team-merge that would refuse.
  next_reasons=$split reader_lines holds '[]'
  : >"$STUB_CALLS/gh.log"
  refused "$audit" "$(refusal_foot)"
  # The refusal names every reason team-merge saw, the audit among them.
  assert_contains "$(jq -r '.reasons | join("; ")' <<<"$refusals")" "$audit"
  refusal_stands
  next_reasons=$split reader_lines refused "$(jq -c .reasons <<<"$refusals")" again
  # The plan approved again ends the refusal the ledger shows, and a run that still refuses logs a
  # new one.
  plan_approved coordinator
  next_reasons=$split reader_lines holds '[]' again
  : >"$STUB_CALLS/gh.log"
  refused "$audit" "$(refusal_foot)"
  # The ended refusal put back above and the new one.
  assert_equal "$(jq -c . <<<"$refusals" | wc -l)" 2
}

@test "Daniel's approval on the team's own project, the App's check missing: the gates hold on the ledger for every reader, and team-merge refuses it" {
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
  readers holds '[]' refused "the reviewer App's agent-review check is missing on the head ${head:0:7}"
}

@test "the coordinator's approval on a project the reviewer App posts for: the gates hold for every reader, and it merges behind the App's check" {
  app_on
  review_app_lists owner/proj
  approved_plan coordinator
  launches
  readers holds '[]' default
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
  readers holds '[]' default
  assert_equal "$(merged_events | jq -r .check_run)" null
  [[ ! -s $STUB_CALLS/team-review-check.log ]]
}

@test "a build that differs from Daniel's pick merges by itself once they are asked and keep it as built" {
  approved_plan coordinator
  wt=$BATS_TEST_TMPDIR/wt
  picked B2
  printf '%s\n' "# T14 spec" "" "Pick: $pick_hash" >"$wt/.scratch/task/spec.md"
  plan_approved coordinator
  launches
  compared "$head" "$(differ B2/phone/"the badge is grey")" B2/phone B2/desktop
  ask_stub
  stub_reply claude '[]'
  passes
  run_bin -0 --separate-stderr team-next T14 --report "$id"
  assert_contains "${lines[-1]}" "asked Daniel pick-$c8 (the build differs from their pick in 1 place)"
  : >"$STUB_CALLS/gh.log"
  refused "Daniel has not answered pick-$c8, which lists 1 difference: take their answer with team answer T14 pick-$c8 <message id>"
  # No refusal is logged, so the answer alone clears the way.
  assert_equal "$refusals" ""

  daniel_said 1570000000000000003 1563 1
  run_bin -0 --separate-stderr team answer T14 "pick-$c8" 1570000000000000003
  run_bin -0 --separate-stderr team-next T14 --report "$id"
  assert_contains "${lines[-1]}" "checks"
  REAL_TEAM_MERGE=1 ci_wait_ends passed "$head"
  run_bin -0 --separate-stderr team-next T14 --ci
  assert_contains "$output" "merge: https://github.com/owner/proj/pull/5 at $head, agent-review success, checks green"
  assert_equal "$(merged_events | jq -r '[.approval, .head] | join(" ")')" "default $head"
}
