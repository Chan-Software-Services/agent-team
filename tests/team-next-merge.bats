#!/usr/bin/env bats
# shellcheck disable=SC2154 # primary, wt, sha, url and id are helpers/team-next.bash's
# team-next T7 --ci's passed end: the merge ask and its words (the default word, guarded areas,
# counts that keep the merge Daniel's), the catch-up of a PR behind its base, the merge queue, and
# the builder-merge-base step. The sandbox is helpers/team-next's.

load helpers/common
load helpers/github-api
load helpers/team-next

setup() {
  team_next_sandbox
  teamd_reads_github
}

teardown() {
  teamd_test_stop
}

@test "--ci on checks that passed logs ci passed of the waited head and prints the merge ask's facts, never posting or merging" {
  local count
  reviewing "$sha"
  pr_on_github "$sha"
  ci_wait_ends passed "$sha"
  sends_verdict reviewer pass "$url" "guarded=[\"ci\"]"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$output" "logged ci url=$url head=$sha outcome=passed
merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: ci, so the default word does not hold"
  assert_equal "$(stub_calls team-ci-wait)" "[\"--no-agent-review\",\"--json\",\"$url\",\"$sha\"]"
  assert_equal "$(logged_from $((count + 1)) | jq -c 'del(.task)')" \
    "$(jq -cn --arg url "$url" --arg h "$sha" '{event: "ci", url: $url, head: $h, outcome: "passed"}')"
  assert_equal "$(outside_calls)" ""
  assert_equal "$(bg_calls)" ""
}

@test "a pass with before notes and pending checks names both, a rerun logs nothing twice, and a rerun of --ci logs only a new end" {
  reviewing "$sha"
  printf '%s\n' "4. **note**: four." "5. **note**: five." >"$wt/.scratch/task/review.md"
  pr_on_github "$sha" 0 '[{"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}, {"name": "test", "bucket": "pending", "state": "PENDING"}]'
  sends_verdict reviewer pass "$url" 'findings={"note-before":2}' 'before=[4,5]'
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks pending: test; plain notes queued in proposal proj-t7-review-notes: n4 **note**: four.; n5 **note**: five.; say so in the ask"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "already logged review verdict=pass head=$sha"
  assert_contains "$output" "already logged done role=reviewer session=r0000002"
  assert_equal "$(tail -n 1 <<<"$output")" "$(arm_line "$sha")"
  assert_equal "$(jq -c 'select(.event == "review")' "$TEAM_HOME/ledger.jsonl" | wc -l)" 1
  # --ci again waits again; the same end is logged once, and the merge line printed again.
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(head -n 1 <<<"$output")" "already logged ci url=$url head=$sha outcome=passed"
  assert_contains "$(tail -n 1 <<<"$output")" "merge on the default word: run team-merge T7 for $url at $sha"
  assert_equal "$(stub_calls team-ci-wait | wc -l)" 2
  assert_equal "$(ci_logged)" "[\"$url\",\"$sha\",\"passed\"]"
  # A new end is logged.
  ci_wait_ends deadline "$sha" 75 "team-ci-wait: 90 minutes, and checks still pending on ${sha:0:7}: test (in_progress, run 7 in_progress): run team-ci-wait again to wait on them, or report BLOCKED"
  run_bin -75 --separate-stderr team-next T7 --ci
  assert_equal "$(ci_logged)" "[\"$url\",\"$sha\",\"passed\"]
[\"$url\",\"$sha\",\"pending\"]"
}

# on_origin [<file> <text>]: the PR's branch pushed to origin, and origin's main moved on by a
# commit of another task's that writes <file> (default other.txt) with <text>.
on_origin() {
  local other=$BATS_TEST_TMPDIR/other
  git -C "${wt:?}" push -q origin feat/T7-toil
  git clone -q "$BATS_TEST_TMPDIR/origin/proj.git" "$other"
  echo "${2:-other}" >"$other/${1:-other.txt}"
  git -C "${other:?}" add -A
  git -C "${other:?}" commit -q -m "feat: another task"
  git -C "${other:?}" push -q origin main
}

@test "--ci on a PR behind its base that merges it cleanly prints team-catch-up, with no holder step" {
  on_origin
  reviewing "$sha"
  pr_on_github "$sha" 3
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_contains "$output" "logged ci url=$url head=$sha outcome=passed"
  assert_equal "$(tail -n 2 <<<"$output")" \
    "merge base: $url is 3 behind main, and merges it cleanly: run team-catch-up T7, which needs no rereview (step 6)
then, once the checks pass on its merge: merge on the default word: run team-merge T7 for $url at $sha"
  # It changed no branch, worktree or index: the merge is team-catch-up's to make.
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$sha"
  assert_equal "$(git -C "${primary:?}" status --porcelain)" ""
  assert_equal "$(outside_calls)" ""
}

@test "--ci on a PR behind its base that merges it cleanly still says the review's queued notes, guarded areas and words" {
  on_origin
  reviewing "$sha"
  printf '%s\n' "4. **note**: four." "5. **note**: five." >"$wt/.scratch/task/review.md"
  pr_on_github "$sha" 3
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 2 <<<"$output")" \
    "merge base: $url is 3 behind main, and merges it cleanly: run team-catch-up T7, which needs no rereview (step 6)
then, once the checks pass on its merge: merge on the default word: run team-merge T7 for $url at $sha"
  launched r0000003 brief-review '["browser"]' reviewer
  sends_verdict reviewer pass "$url" "guarded=[\"ci\"]" 'findings={"note-before":2}' 'before=[4,5]'
  passed --report "$id"
  assert_equal "$(tail -n 2 <<<"$output")" \
    "merge base: $url is 3 behind main, and merges it cleanly: run team-catch-up T7, which needs no rereview (step 6)
then, once the checks pass on its merge: merge ask: $url at $sha; the review found guarded areas: ci, so the default word does not hold; plain notes queued in proposal proj-t7-review-notes: n4 **note**: four.; n5 **note**: five.; say so in the ask"
  assert_equal "$(outside_calls)" ""
}

@test "--ci's wait ending as a conflict on a PR the compare shows not behind, whose merge is clean here, still gets the builder-merge-base step" {
  on_origin
  reviewing "$sha"
  pr_on_github "$sha" 0
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  ci_wait_ends passed "$sha"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  ci_wait_ends conflict "$sha" 1 "team-ci-wait: $url conflicts with main at ${sha:0:7}, so no workflow ran its required checks test: merge main into the branch, then wait on the new head's checks"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$output" "logged ci url=$url head=$sha outcome=conflict
merge base: $url is conflicting with main on GitHub (GitHub reports it conflicting, though the merge is clean here), so it merges main first (step 6): render team-brief T7 builder-merge-base, send its path to T7-builder (b0000001, 120k) and log team-log T7 resumed brief=<its file name without .md>, which holds team-sweep's merge-due"
  assert_equal "$(ci_logged)" "[\"$url\",\"$sha\",\"conflict\"]"
}

@test "--ci's wait ending as a conflict prints the builder-merge-base step, never a fix round, and logs ci outcome conflict, which ends the wait" {
  on_origin one.txt "dev's own text"
  reviewing "$sha"
  pr_on_github "$sha" 3
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  ci_wait_ends passed "$sha"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  ci_wait_ends conflict "$sha" 1 "team-ci-wait: $url conflicts with main at ${sha:0:7}, so no workflow ran its required checks test: merge main into the branch, then wait on the new head's checks"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$output" "logged ci url=$url head=$sha outcome=conflict
merge base: $url is 3 behind main and conflicts on one.txt, so it merges main first (step 6): render team-brief T7 builder-merge-base, send its path to T7-builder (b0000001, 120k) and log team-log T7 resumed brief=<its file name without .md>, which holds team-sweep's merge-due"
  assert_equal "$(ci_logged)" "[\"$url\",\"$sha\",\"conflict\"]"
  [[ ! -e $TEAM_HOME/tasks/T7/ci-${sha:0:8}.md ]]
  # The ledger shows the wait ended: no wait to arm in the snapshot and no ci-due finding to raise.
  run_bin -0 --separate-stderr team-state T7 --json
  assert_equal "$(jq -r .checks_wait.state <<<"$output")" conflict
  run_bin -0 --separate-stderr team-snapshot
  [[ $output != *"Checks waits to arm"* ]]
  # Past 250k, the holder stows and a fresh builder takes the brief.
  live b0000001 260000
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge base: $url is 3 behind main and conflicts on one.txt, so it merges main first (step 6): send T7 STOW to T7-builder (b0000001, 260k), then launch a fresh builder on team-brief T7 builder-merge-base"
}

@test "--ci's wait ending as a conflict with GitHub unreadable is exit 75 asking for the same command again, nothing logged" {
  on_origin one.txt "dev's own text"
  reviewing "$sha"
  pr_on_github "$sha" 3
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  ci_wait_ends passed "$sha"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  ci_wait_ends conflict "$sha" 1 "team-ci-wait: $url conflicts with main at ${sha:0:7}, so no workflow ran its required checks test: merge main into the branch, then wait on the new head's checks"
  stub_script gh <<'SH'
echo "gh: error connecting to api.github.com" >&2
exit 1
SH
  run_bin -75 --separate-stderr team-next T7 --ci
  assert_contains "$stderr" "team-next: GitHub cannot be read for $url ("
  assert_contains "$stderr" "); run the same command again"
  assert_equal "$(ci_logged)" ""
}

@test "--ci on a PR behind its base that conflicts with it prints the builder-merge-base step naming the files" {
  on_origin one.txt "dev's own text"
  reviewing "$sha"
  pr_on_github "$sha" 3
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_contains "$output" "logged ci url=$url head=$sha outcome=passed"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge base: $url is 3 behind main and conflicts on one.txt, so it merges main first (step 6): render team-brief T7 builder-merge-base, send its path to T7-builder (b0000001, 120k) and log team-log T7 resumed brief=<its file name without .md>, which holds team-sweep's merge-due"
  # Past 250k, the holder stows and a fresh builder takes the brief.
  live b0000001 260000
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge base: $url is 3 behind main and conflicts on one.txt, so it merges main first (step 6): send T7 STOW to T7-builder (b0000001, 260k), then launch a fresh builder on team-brief T7 builder-merge-base"
  # Gone, a fresh builder takes it.
  live
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge base: $url is 3 behind main and conflicts on one.txt, so it merges main first (step 6): T7-builder b0000001 is gone, so launch a fresh builder on team-brief T7 builder-merge-base"
  assert_equal "$(outside_calls)" ""
}

@test "--ci on a base with a merge queue gives a PR only behind it the merge line, with no catch-up, and a conflict the builder-merge-base step" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, and sets it for its stub
  export GH_QUEUE=1
  on_origin
  reviewing "$sha"
  pr_on_github "$sha" 3
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_contains "$output" "logged ci url=$url head=$sha outcome=passed"
  [[ $output != *"merge base"* && $output != *team-catch-up* ]]
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks green"
  assert_equal "$(git -C "${primary:?}" status --porcelain)" ""
  # A conflict is still the holder's to merge, queue or not.
  echo "dev's own text" >"${BATS_TEST_TMPDIR:?}/other/one.txt"
  git -C "${BATS_TEST_TMPDIR:?}/other" add -A
  git -C "${BATS_TEST_TMPDIR:?}/other" commit -q -m "feat: one more task"
  git -C "${BATS_TEST_TMPDIR:?}/other" push -q origin main
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge base: $url is 3 behind main and conflicts on one.txt, so it merges main first (step 6): render team-brief T7 builder-merge-base, send its path to T7-builder (b0000001, 120k) and log team-log T7 resumed brief=<its file name without .md>, which holds team-sweep's merge-due"
  assert_equal "$(outside_calls)" ""
}

@test "--ci on a PR the merge queue dropped for a failure of its own prints the builder-merge-base step, never the merge line nor the rules step, until it is reviewed again" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, and sets it for its stub
  export GH_QUEUE=1
  on_origin
  reviewing "$sha"
  pr_on_github "$sha" 0
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "merge on the default word: run team-merge T7"
  # Beside a rules failure too, the PR's own failures lead: a roll-up whose shards the queue
  # cancelled once test failed reads as the rules' with no run open.
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T09:00:00Z", task: "T7", event: "queued", url: $url, head: $head, project: "proj"},
    {ts: "2026-10-23T10:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "failed_checks; e2e never reported on the trial commit, which main'"'"'s rules require",
      failed: [{name: "test", class: "pr", kind: "failed", link: "", step: "Run tests"}, {name: "lint", class: "pr", kind: "failed", link: "", step: ""},
        {name: "e2e", class: "rules", kind: "missing", link: "", step: ""}]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge base: $url failed test and lint on the merge queue's trial merge, which dropped it at 2026-10-23T10:00:00Z, so the builder fixes it on the branch (step 6): render team-brief T7 builder-merge-base, send its path to T7-builder (b0000001, 120k) and log team-log T7 resumed brief=<its file name without .md>, which holds team-sweep's merge-due"
  [[ $output != *"run team-merge"* && $output != *"merge rules:"* ]]
}

@test "--ci on a PR the merge queue dropped for a check the base's rules require prints the rules step, never the merge line nor the merge-base step, until it is queued again" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, and sets it for its stub
  export GH_QUEUE=1
  on_origin
  reviewing "$sha"
  pr_on_github "$sha" 0
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "merge on the default word: run team-merge T7"
  # Rules failures beside infrastructure: the rules step alone, naming only the rules checks.
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T09:00:00Z", task: "T7", event: "queued", url: $url, head: $head, project: "proj"},
    {ts: "2026-10-23T10:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "Analyze (actions) and e2e never reported on the trial commit, which main'"'"'s rules require",
      failed: [{name: "Analyze (actions)", class: "rules", kind: "missing", link: "", step: ""}, {name: "lint", class: "infrastructure", kind: "setup", link: "", step: "Set up job"},
        {name: "e2e", class: "rules", kind: "missing", link: "", step: ""}]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local rules_step="merge rules: $url was dropped by the merge queue at 2026-10-23T10:00:00Z: Analyze (actions) and e2e never reported on its trial commit, which main's rules require; the base's rules require a check no workflow makes on a trial commit: run team-doctor (its merge queue line), fix the workflow's merge_group trigger or ask Daniel to change owner/proj's ruleset, then run team-merge T7 again"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "$rules_step"
  [[ $output != *"run team-merge T7 for"* ]]
  [[ $output != *"merge base:"* ]]
  [[ $output != *"merge ask:"* ]]
  # Behind its base too: still the rules step, no catch-up and no merge-base brief.
  pr_on_github "$sha" 3
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "$rules_step"
  [[ $output != *"merge base:"* ]]
  # Queued again once the rules are fixed: the merge line is back.
  pr_on_github "$sha" 0
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T11:00:00Z", task: "T7", event: "queued", url: $url, head: $head, project: "proj"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_contains "$(tail -n 1 <<<"$output")" "merge on the default word: run team-merge T7 for $url"
  [[ $output != *"merge rules:"* ]]
  # A check the project's required_checks alone require is said as theirs, with team-merge's step
  # for them.
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T12:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "",
      failed: [{name: "data", class: "rules", kind: "missing", link: "", step: "", source: "required_checks"}]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "merge rules: $url was dropped by the merge queue at 2026-10-23T12:00:00Z: data never reported on its trial commit, which the project's required_checks require; the project's required_checks require a check no workflow makes on a trial commit: fix the workflow's merge_group trigger or the project's required_checks in the registry, then run team-merge T7 again"
}

@test "--ci on a PR the merge queue dropped for a runner backlog says the runners are the wait and names team-merge once they are back, and after any other drop the merge line" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, and sets it for its stub
  export GH_QUEUE=1
  on_origin
  reviewing "$sha"
  pr_on_github "$sha" 0
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  local merge_line="merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks green"
  assert_equal "$(tail -n 1 <<<"$output")" "$merge_line"
  # runners_line <time>: the line after a runner backlog drop at <time>.
  runners_line() {
    echo "merge runners: $url was dropped by the merge queue at $1: the queue gave up waiting on checks the runners had not run: tell Daniel, who may raise the check timeout of owner/proj's merge queue while the backlog stands, and run team-merge T7 again once they say the runners are back"
  }
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T09:00:00Z", task: "T7", event: "queued", url: $url, head: $head, project: "proj"},
    {ts: "2026-10-23T10:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "failed_checks",
      failed: [{name: "e2e shard 1/2", class: "infrastructure", kind: "queued", link: "", step: ""}, {name: "e2e", class: "infrastructure", kind: "missing", link: "", step: ""},
        {name: "test", class: "rollup", kind: "rollup", link: "", step: ""}]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "$(runners_line 2026-10-23T10:00:00Z)"
  [[ $output != *"merge on the default word:"* && $output != *"merge ask:"* && $output != *"merge base:"* ]]
  # Behind its base on a base with a queue, which needs no catch-up: still the runners.
  pr_on_github "$sha" 3
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "$(runners_line 2026-10-23T10:00:00Z)"
  [[ $output != *"merge base:"* && $output != *team-catch-up* ]]
  # The queue's own check timeout, with no failure read on the trial commit.
  pr_on_github "$sha" 0
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T11:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "checks_timed_out"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "$(runners_line 2026-10-23T11:00:00Z)"
  # A completed failure of its own beside a job still queued: the trial run did not finish, so the
  # runners' step and no merge-base round.
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T11:30:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "checks_timed_out",
      failed: [{name: "knowledge-graph", class: "pr", kind: "failed", link: "", step: "No comment above the baseline"},
        {name: "e2e shard 1/2", class: "infrastructure", kind: "queued", link: "", step: ""}]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "$(runners_line 2026-10-23T11:30:00Z)"
  [[ $output != *"merge base:"* ]]
  # Any other drop, as a setup failure's: the merge line as before.
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T12:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "failed_checks",
      failed: [{name: "lint", class: "infrastructure", kind: "setup", link: "", step: "Set up job"}]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "$merge_line"
  [[ $output != *"runners"* ]]
  # Queued again once the runners are back: the merge line.
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T13:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "checks_timed_out"},
    {ts: "2026-10-23T14:00:00Z", task: "T7", event: "queued", url: $url, head: $head, project: "proj"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "$merge_line"
  # A conflict is still the holder's to merge first, since team-merge would refuse it.
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T15:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "checks_timed_out"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  echo "dev's own text" >"${BATS_TEST_TMPDIR:?}/other/one.txt"
  git -C "${BATS_TEST_TMPDIR:?}/other" add -A
  git -C "${BATS_TEST_TMPDIR:?}/other" commit -q -m "feat: one more task"
  git -C "${BATS_TEST_TMPDIR:?}/other" push -q origin main
  pr_on_github "$sha" 3
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_contains "$(tail -n 1 <<<"$output")" "merge base: $url is 3 behind main and conflicts on one.txt"
}

@test "--ci's merge steps name team-merge --pr in a task with a PR in another repository, since team-merge alone takes the latest pr event's" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, and sets it for its stub
  export GH_QUEUE=1
  on_origin
  reviewing "$sha"
  pr_on_github "$sha" 0
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T09:00:00Z", task: "T7", event: "pr", url: "https://github.com/owner/other/pull/3", head: "0123456"},
    {ts: "2026-10-23T10:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "checks_timed_out"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge runners: $url was dropped by the merge queue at 2026-10-23T10:00:00Z: the queue gave up waiting on checks the runners had not run: tell Daniel, who may raise the check timeout of owner/proj's merge queue while the backlog stands, and run team-merge T7 --pr $url again once they say the runners are back"
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T11:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "failed_checks",
      failed: [{name: "lint", class: "infrastructure", kind: "setup", link: "", step: "Set up job"}]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge on the default word: run team-merge T7 --pr $url for $url at $sha, agent-review success, checks green"
  jq -cn --arg url "$url" --arg head "$sha" '{ts: "2026-10-23T12:00:00Z", task: "T7", event: "dequeued", url: $url, head: $head, reason: "",
      failed: [{name: "e2e", class: "rules", kind: "missing", link: "", step: ""}]}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge rules: $url was dropped by the merge queue at 2026-10-23T12:00:00Z: e2e never reported on its trial commit, which main's rules require; the base's rules require a check no workflow makes on a trial commit: run team-doctor (its merge queue line), fix the workflow's merge_group trigger or ask Daniel to change owner/proj's ruleset, then run team-merge T7 --pr $url again"
}

@test "--ci on a PR behind its base whose merge cannot be read prints the builder-merge-base step with the reason" {
  # The branch is not on origin, so the fetch fails.
  reviewing "$sha"
  pr_on_github "$sha" 3
  live b0000001 120000
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_contains "$output" "logged ci url=$url head=$sha outcome=passed"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge base: $url is 3 behind main (whether the merge is clean is not known: the PR's branch feat/T7-toil and main cannot be fetched into $primary: fatal: couldn't find remote ref refs/heads/feat/T7-toil), so it merges main first (step 6): render team-brief T7 builder-merge-base, send its path to T7-builder (b0000001, 120k) and log team-log T7 resumed brief=<its file name without .md>, which holds team-sweep's merge-due"
  # A head git cannot read once fetched: base_merge's line is the reason.
  on_origin
  reviewing 0123456789abcdef0123456789abcdef01234567
  pr_on_github 0123456789abcdef0123456789abcdef01234567 3
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge base: $url is 3 behind main (whether the merge is clean is not known: merge-tree: 0123456789abcdef0123456789abcdef01234567 - not something we can merge), so it merges main first (step 6): render team-brief T7 builder-merge-base, send its path to T7-builder (b0000001, 120k) and log team-log T7 resumed brief=<its file name without .md>, which holds team-sweep's merge-due"
  assert_equal "$(outside_calls)" ""
}

@test "--ci after a team-catch-up waits on the merge's checks, and its merge line names the reviewed head" {
  local merge=fedcba9876543210fedcba9876543210fedcba98
  reviewing "$sha"
  pr_on_github "$sha"
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  # team-catch-up made the merge from the reviewed head, and GitHub shows it as the PR's head.
  event caught-up "$(jq -cn --arg url "$url" --arg h "$sha" --arg m "$merge" '{url: $url, from: $h, head: $m,
    base: "1111111111111111111111111111111111111111"}')"
  pr_on_github "$merge"
  ci_wait_ends passed "$merge"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$output" "logged ci url=$url head=$merge outcome=passed
merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks green"
  assert_equal "$(stub_calls team-ci-wait | tail -n 1)" "[\"--no-agent-review\",\"--json\",\"$url\",\"$merge\"]"
  assert_equal "$(ci_logged)" "[\"$url\",\"$sha\",\"passed\"]
[\"$url\",\"$merge\",\"passed\"]"
}

@test "--ci after a pass while the default word holds says to merge on it, unless the review found guarded areas or the default is withdrawn" {
  reviewing "$sha"
  pr_on_github "$sha"
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks green"
  # A later review that found a guarded area brings the merge back to Daniel.
  launched r0000003 brief-review '["browser"]' reviewer
  sends_verdict reviewer pass "$url" "guarded=[\"ci\",\"secrets\"]"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: ci, secrets, so the default word does not hold"
  # A withdrawal of the default word for the task's project, logged under another task, holds it
  # back; its giving back for every project lets it merge again.
  launched r0000004 brief-review '["browser"]' reviewer
  jq -cn '{ts: "2026-11-01T10:00:00Z", task: "T6", event: "merge-default-withdrawn", scope: "proj",
    message: "1563000000000000046", channel: "1563000000000000012"}' >>"$TEAM_HOME/ledger.jsonl"
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "merge ask: $url at $sha, agent-review success, checks green"
  launched r0000005 brief-review '["browser"]' reviewer
  event merge-default-restored '{scope: "all", message: "1563000000000000047", channel: "1563000000000000012"}'
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks green"
  # A guarded area a review names only from the areas retired since (T276) holds nothing back.
  launched r0000006 brief-review '["browser"]' reviewer
  event review "$(jq -cn --arg h "$sha" '{verdict: "pass", head: $h, guarded: ["settings"],
    findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}}')"
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks green"
  assert_equal "$(outside_calls)" ""
}

@test "a pass counting findings that go back prints no merge line: refused until --sent-back sends them, then routed as findings are" {
  local back count
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  echo "# review" >"$wt/.scratch/task/review.md"
  local why="the pass counts 1 correctness finding, which goes back to the builder before the merge (step 5), so there is no merge yet: run it again with --sent-back <their numbers>, and the round goes as a DONE findings' does, through the holder or builder-round"
  sends_verdict reviewer pass "$url" 'findings={"security":1}'
  refused "the pass counts 1 security finding, which goes back" T7 --report "$id"
  sends_verdict reviewer pass "$url" 'findings={"correctness":1,"note-change":2}' 'change=[2,3]'
  back=$id
  refused "$why" T7 --report "$back"
  refused "$why" T7 --sent-back none --report "$back"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --sent-back 1,2,3 --report "$back"
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event == "review") | {verdict, sent_back}')" '{"verdict":"findings","sent_back":[1,2,3]}'
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 120k): T7 fix findings 1, 2 and 3 in .scratch/task/review.md on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T7 QUESTION first), then deliver again as your brief says$(ff_step)"
  # No merge line: the fix message's only merge is its ff-only step.
  [[ ${output//git merge --ff-only/} != *merge* ]]
  # The holder's stow launches the round, as after findings.
  sends builder paused why=stowed
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "brief $TEAM_HOME/tasks/T7/brief-round-1.md"
  assert_equal "$(record round-1 | jq -r .values.findings)" "1, 2 and 3"
  assert_equal "$(outside_calls)" ""
}

@test "a pass's fix message and its round's brief name the same findings file, a tie in mtime broken by name" {
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  echo "# review" >"$wt/.scratch/task/review.md"
  echo "# rereview" >"$wt/.scratch/task/rereview-2.md"
  touch -d 2026-11-01T10:00:00Z "$wt/.scratch/task/review.md" "$wt/.scratch/task/rereview-2.md"
  sends_verdict reviewer pass "$url" 'findings={"correctness":1}'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 120k): T7 fix findings 1 in .scratch/task/rereview-2.md on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T7 QUESTION first), then deliver again as your brief says$(ff_step)"
  sends builder paused why=stowed
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(record round-1 | jq -r .values.findings_file)" .scratch/task/rereview-2.md
}

@test "--ci after a pass: a security or real-data count on any review of the task, or a review with no counts, keeps the merge Daniel's" {
  review_logged findings 0123456 '[1]' '{"security": 1}'
  launched b0000002 brief-round-1 '["browser"]'
  reviewing "$sha"
  pr_on_github "$sha"
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review of 0123456 at 2026-11-01T10:00:00Z counted 1 security finding, so the default word does not hold"
  # A review that logged no counts, and a real-data one, are named too.
  event review '{verdict: "findings", head: "89abcde", sent_back: [2], guarded: []}'
  review_logged findings fedcba9 '[1]' '{"real-data": 2}'
  launched r0000003 brief-review '["browser"]' reviewer
  sends_verdict reviewer pass "$url" "guarded=[\"ci\"]"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: ci, so the default word does not hold; the review of 0123456 at 2026-11-01T10:00:00Z counted 1 security finding, the review of 89abcde at 2026-11-01T10:00:00Z logged no counts and the review of fedcba9 at 2026-11-01T10:00:00Z counted 2 real-data findings, so the default word does not hold"
  assert_equal "$(outside_calls)" ""
}

@test "--ci after a pass on a PR of the team's own project prints the merge ask, its guarded areas holding back no default word" {
  # proj's repo is the code checkout's origin, so proj is the team's own.
  code_checkout
  git -C "${CODE_CHECKOUT:?}" remote set-url origin git@github.com:owner/proj.git
  reviewing "$sha"
  pr_on_github "$sha"
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "merge ask: $url at $sha, agent-review success, checks green"
  launched r0000003 brief-review '["browser"]' reviewer
  sends_verdict reviewer pass "$url" "guarded=[\"guardrails\"]"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: guardrails"
  [[ $output != *"default word"* ]]
}

@test "--ci's merge line names a check that no merge waits on when it failed or still runs, and none when it passed" {
  local macos='{"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}, {"name": "rust-macos", "bucket": "BUCKET", "state": "S"}'
  code_checkout
  git -C "${CODE_CHECKOUT:?}" remote set-url origin git@github.com:owner/proj.git
  reviewing "$sha"
  pr_on_github "$sha" 0 "[${macos/BUCKET/fail}]"
  sends_verdict reviewer pass "$url"
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; no merge waits on rust-macos, which failed, so fix it in a task of its own"
  pr_on_github "$sha" 0 "[${macos/BUCKET/pending}]"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; no merge waits on rust-macos, which is still running, so read its end later and fix a failure in a task of its own"
  pr_on_github "$sha" 0 "[${macos/BUCKET/pass}]"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "merge ask: $url at $sha, agent-review success, checks green"
}

# ruled <on> <level> <text> [<ref>]: a ruling of T7 in the ledger, its what, why and cost built from <text>.
ruled() {
  event ruling "$(jq -cn --arg on "$1" --arg level "$2" --arg t "$3" --arg ref "${4:-}" \
    '{on: $on, level: $level, what: "w \($t)", why: "y \($t)", cost: "c \($t)"} + (if $ref == "" then {} else {ref: $ref} end)')"
}

# A merge ask with guarded areas, the default word never holding: the review passed with guarded ci.
ask_ready() {
  reviewing "$sha"
  pr_on_github "$sha"
  sends_verdict reviewer pass "$url" "guarded=[\"ci\"]"
}

@test "the merge ask lists the task's rulings in order, counts the trivial ones, and says to pass them on in the ask" {
  ask_ready
  ruled plan minor one
  ruled other trivial skip
  ruled other major two
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: ci, so the default word does not hold; rulings: (1) minor: w one; why: y one; if wrong: c one (2) major: w two; why: y two; if wrong: c two; and 1 trivial; say so in the ask"
}

@test "the merge ask with trivial rulings alone counts them, none listed, and with no ruling adds no clause" {
  ask_ready
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: ci, so the default word does not hold"
  ruled other trivial a
  ruled other trivial b
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: ci, so the default word does not hold; rulings: 2 trivial, none listed; say so in the ask"
}

@test "the merge ask lists ten of eleven listed rulings and counts the rest" {
  local i
  ask_ready
  for i in 1 2 3 4 5 6 7 8 9 10 11; do ruled other minor "r$i"; done
  passed --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "(10) minor: w r10; why: y r10; if wrong: c r10; and 1 more; say so in the ask"
  [[ $(tail -n 1 <<<"$output") != *"r11"* ]]
}

@test "the merge ask leaves out a ruling logged before the task's latest merged, of any project, and lists one after it" {
  ask_ready
  ruled other minor before
  event merged '{project: "other"}'
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: ci, so the default word does not hold"
  ruled other minor after
  passed --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "; rulings: (1) minor: w after; why: y after; if wrong: c after; say so in the ask"
  [[ $(tail -n 1 <<<"$output") != *"w before"* ]]
}

@test "the default word's merge line carries the rulings, ending with the post's relay wording, never say so in the ask" {
  reviewing "$sha"
  pr_on_github "$sha"
  sends_verdict reviewer pass "$url"
  ruled plan minor one
  ruled other trivial skip
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks green; rulings: (1) minor: w one; why: y one; if wrong: c one; and 1 trivial; tell Daniel of them when you tell them of the merge, in your post to the task's thread with team post T7 --file <text>"
}

@test "the merge line names each worker question and launch past an ask that no ruling answers, and nothing when none is missing" {
  ask_ready
  event question '{role: "builder", text: "which way?", report_id: "20261101T100000Z-aaaaaa"}'
  event question '{role: "builder", text: "which file?", report_id: "20261101T100001Z-bbbbbb"}'
  event launch '{role: "builder", session: "b0000009", worktree: "/x", project: "proj", past_ask: ["ask-1", "ask-2"]}'
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge ask: $url at $sha, agent-review success, checks green; the review found guarded areas: ci, so the default word does not hold; with no ruling: questions 20261101T100000Z-aaaaaa, 20261101T100001Z-bbbbbb (name any that was not put to Daniel); launches past asks ask-1, ask-2; say so in the ask"
  # A ruling on a question and one on a past ask answer theirs; the rulings are listed beside the flag.
  ruled question minor one 20261101T100000Z-aaaaaa
  ruled past-ask minor two ask-1
  passed --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "; rulings: (1) minor: w one; why: y one; if wrong: c one (2) minor: w two; why: y two; if wrong: c two; with no ruling: questions 20261101T100001Z-bbbbbb (name any that was not put to Daniel); launches past asks ask-2; say so in the ask"
  ruled question trivial three 20261101T100001Z-bbbbbb
  ruled past-ask trivial four ask-2
  passed --report "$id"
  [[ $(tail -n 1 <<<"$output") != *"with no ruling"* ]]
}

@test "a worker question put to Daniel with team ask --from, before the role's next question report, is left out of the flag" {
  ask_ready
  event question '{role: "builder", text: "which way?", report_id: "20261101T100000Z-aaaaaa"}'
  event question '{role: "builder", text: "Which way, Daniel?"}'
  event asked '{id: "q1", message: "1563000000000000050", channel: "1563000000000000012"}'
  event answered '{id: "q1", by: "Daniel"}'
  event question '{role: "builder", text: "which file?", report_id: "20261101T100001Z-bbbbbb"}'
  event question '{role: "reviewer", text: "no pair"}'
  passed --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "; with no ruling: questions 20261101T100001Z-bbbbbb (name any that was not put to Daniel); say so in the ask"
  [[ $(tail -n 1 <<<"$output") != *"aaaaaa"* ]]
}

@test "the flag stands on the default word's line with no ruling, ending with the post's relay wording" {
  reviewing "$sha"
  pr_on_github "$sha"
  sends_verdict reviewer pass "$url"
  event question '{role: "builder", text: "which way?", report_id: "20261101T100000Z-aaaaaa"}'
  passed --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "merge on the default word: run team-merge T7 for $url at $sha, agent-review success, checks green; with no ruling: questions 20261101T100000Z-aaaaaa (name any that was not put to Daniel); tell Daniel of them when you tell them of the merge, in your post to the task's thread with team post T7 --file <text>"
}
