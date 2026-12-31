#!/usr/bin/env bats
# team-land: one PR landed through its base's merge queue, on a GraphQL stub that steps through the
# queue's states look by look. The real team-ci-wait --merge-group waits on each trial commit's
# checks, from the same stub; the poster of agent-review (team-review-status, or team-review-check
# on the App's project) is the logging stub, but in the last test, which runs the real one's proof
# on a real origin (helpers/queue).

load helpers/common
load helpers/queue
load helpers/github-api

setup() {
  sandbox
  printf '%s\n' '[proj]' 'repo = "owner/proj"' 'path = "projects/proj"' 'base = "dev"' 'delivery = "direct-pr"' \
    'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []' \
    '[proj.pool]' 'provider = "git"' 'slots = ["slots/proj/1"]' >"$TEAM_HOME/projects.toml"
  head=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  merge=0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e
  t1=5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e
  t2=6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f
  url=https://github.com/owner/proj/pull/5
  export GH_DIR=$BATS_TEST_TMPDIR/gh
  mkdir -p "$GH_DIR"
  echo 0 >"$GH_DIR/look"
  github_stub_setup
  # team-ci-wait reads GitHub again at each look, with no time passing but the stub sleep's.
  export TEAM_GITHUB_FRESH_SECONDS=0
  review_app_off
  poster team-review-status "agent-review success"
  land_gh
  stub_sleep
  answer 0 enqueue '{"data": {"enqueuePullRequest": {"mergeQueueEntry": {"id": "MQE_1"}}}}'
  answer 0 dequeue '{"data": {"dequeuePullRequest": {"mergeQueueEntry": {"id": "MQE_1"}}}}'
  # dev is unprotected, so team-ci-wait's read of its rules reads the branch alone.
  answer 0 branch '{"protected": false}'
}

# poster <script> <stdout> [<status>]: the project's poster of agent-review is the logging stub,
# its calls stub_calls <script>.
poster() {
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/$1"
  stub_reply "$1" "$2" "${3:-0}"
}

# answer <look> <what> <answer>: from look <look> on, gh answers <what> (pr, enqueue, dequeue,
# checks-<short trial sha> or job-<job id>) with <answer>: JSON, "fail" (gh cannot reach GitHub)
# or "refuse: <text>" (GitHub's GraphQL error).
answer() {
  printf '%s\n' "$3" >"$GH_DIR/$2.$1"
}

# pr_at <look> <state> [<trial sha> [<removal id> [<reason>]]]: the PR as GraphQL answers it from
# <look> on: its state (OPEN, MERGED with its merge commit, CLOSED), its queue entry on <trial
# sha> ("none": an entry with no trial commit yet; empty: no entry), and its latest removal from
# the queue, with GitHub's reason. Its head is PR_HEAD, else the head the tests land.
pr_at() {
  answer "$1" pr "$(jq -cn --arg state "$2" --arg trial "${3:-}" --arg removal "${4:-}" --arg reason "${5:-}" \
    --arg head "${PR_HEAD:-$head}" --arg merge "$merge" '
    {data: {repository: {pullRequest: {id: "PR_kwDOtest5", state: $state, headRefOid: $head,
      mergeCommit: (if $state == "MERGED" then {oid: $merge} else null end),
      mergeQueueEntry: (if $trial == "" then null else {state: "AWAITING_CHECKS", position: 1,
        enqueuedAt: "2026-11-15T10:00:00Z", headCommit: (if $trial == "none" then null else {oid: $trial} end)} end),
      timelineItems: {nodes: (if $removal == "" then [] else [{id: $removal, createdAt: "2026-11-15T10:30:00Z",
        reason: (if $reason == "" then null else $reason end)}] end)}}}}}')"
}

# check_run <name> <status> [<conclusion> [<run id> <job id>]]: one check run of a trial commit,
# its link an Actions job link when a run is given.
check_run() {
  jq -cn --arg name "$1" --arg status "$2" --arg conclusion "${3:-}" --arg run "${4:-}" --arg job "${5:-}" '{name: $name,
    status: $status, conclusion: (if $conclusion == "" then null else $conclusion end),
    html_url: (if $run == "" then "https://ci.example.invalid/\($name)"
      else "https://github.com/owner/proj/actions/runs/\($run)/job/\($job)" end)}'
}

# trial_checks <look> <trial sha> <check run>...: that trial commit's check runs from <look> on.
trial_checks() {
  local look=$1 sha=$2
  shift 2
  answer "$look" "checks-${sha:0:7}" "$(jq -cs '{total_count: length, check_runs: .}' <<<"$*")"
}

# trial_runs <look> <trial sha> <id>:<name>:<status>...: that trial commit's workflow runs from
# <look> on, as gh api lists them.
trial_runs() {
  local look=$1 sha=$2
  shift 2
  answer "$look" "runs-${sha:0:7}" "$(jq -cn '{total_count: ($ARGS.positional | length), workflow_runs: [$ARGS.positional[]
    | split(":") | {id: (.[0] | tonumber), name: .[1], status: .[2], conclusion: null, updated_at: "2026-11-24T10:00:00Z"}]}' --args "$@")"
}

# job <job id> <step>=<conclusion>...: the Actions job as gh api shows it, on a runner.
job() {
  local id=$1
  shift
  answer 0 "job-$id" "$(jq -cn --argjson id "$id" '{id: $id, runner_name: "runner-1", status: "completed",
    steps: [$ARGS.positional | to_entries[] | (.value | rindex("=")) as $i
      | {name: .value[:$i], status: "completed", number: (.key + 1), conclusion: .value[$i + 1:]}]}' --args "$@")"
}

# merge_run <id> <pr> <head> [<jq filter>]: a run of a trial commit of dev's queue on <head>, as the
# list of merge_group runs shows it: its first attempt, in progress, but as the filter changes it.
merge_run() {
  jq -cn --argjson id "$1" --arg pr "$2" --arg head "$3" '{id: $id, event: "merge_group", status: "in_progress",
    run_attempt: 1, head_branch: "gh-readonly-queue/dev/pr-\($pr)-\("b" * 40)", head_sha: $head}' | jq -c "${4:-.}"
}

# merge_runs <look> <run>...: the runs of the merge_group event from <look> on (none, unless
# planned).
merge_runs() {
  local look=$1
  shift
  answer "$look" merge-runs "$(jq -cs '{total_count: length, workflow_runs: .}' <<<"$*")"
}

# queued <look> [<head>...]: dev's merge queue from <look> on, as the read of the replaced runs gets
# it: an entry on each head ("none": one with no trial commit yet). Each head asked about compares
# with dev as behind it if ON_BASE names it, identical if AT_BASE does, ahead if AHEAD does, else
# diverged.
queued() {
  local look=$1
  shift
  answer "$look" queue "$(jq -cn --arg behind "${ON_BASE:-}" --arg identical "${AT_BASE:-}" --arg ahead "${AHEAD:-}" '
    def named($head; $as): $head | split(" ") | map({(.): $as}) | add // {};
    {compared: (named($behind; "BEHIND") + named($identical; "IDENTICAL") + named($ahead; "AHEAD")),
      data: {repository: {mergeQueue: {entries: {pageInfo: {hasNextPage: false},
        nodes: [$ARGS.positional[] | {headCommit: (if . == "none" then null else {oid: .} end)}]}}}}}' --args "$@")"
}

# The cancels sent, each "<look> <run id>".
cancels() {
  cat "$GH_DIR/cancels" 2>/dev/null || true
}

# gh answers team-land's read of the PR and team-ci-wait's read of its entry (one answer, pr), an
# enqueue (enqueue, its variables kept in $GH_DIR/enqueues), a dequeue (dequeue, its variables kept
# in $GH_DIR/dequeues), a trial commit's check runs, no status, its workflow runs (none, unless
# trial_runs planned some), the runs of the merge_group event (merge-runs: none, unless planned),
# the read of the queue for them (queue, the comparisons with dev made from queued's answer), a
# run's cancel (cancel-<id>: accepted, unless planned; each kept in $GH_DIR/cancels), a job,
# team-ci-wait's read of dev's rules (branch, rules and ruleset-<id>: setup's unprotected dev, else
# planned by rules_require; with none planned the read fails, and team-ci-wait holds the registry's
# checks alone), and a status POST, each from the latest answer at or before the current look;
# team-ci-wait's REST reads (gh api -i, through bin/lib/github-api.sh) in gh api -i's form through
# tests/helpers/github-api.bash. Each call is one line of $GH_DIR/calls, with -i and an -H header
# left out. Anything unplanned fails.
land_gh() {
  stub_script gh <<'EOF'
source "$GITHUB_STUB_HELPER"
github_request "$@"
args=() raw=false
while (($#)); do
  case $1 in
    -i) raw=true ;;
    -H) shift ;;
    *) args+=("$1") ;;
  esac
  shift
done
set -- "${args[@]}"
# answer <body>: the read's answer, in gh api -i's form for the reader.
answer() {
  if $raw; then github_answer 200 "$1"; fi
  printf '%s\n' "$1"
  exit 0
}
n=$(cat "$GH_DIR/look")
if (($# > 2)); then printf '%s\n' "$1 $2 ${*: -1}"; else printf '%s\n' "$1 $2"; fi >>"$GH_DIR/calls"
case "$1 $2" in
  "api graphql")
    what=pr
    if [[ $4 == *enqueuePullRequest* ]]; then
      what=enqueue
      [[ $4 == *"expectedHeadOid: \$head"* && $4 == *"pullRequestId: \$pr"* ]] || { echo "not the planned mutation" >&2; exit 1; }
      printf '%s\n' "${*:5}" >>"$GH_DIR/enqueues"
    elif [[ $4 == *dequeuePullRequest* ]]; then
      what=dequeue
      [[ $4 == *"dequeuePullRequest(input: {id: \$pr})"* ]] || { echo "not the planned mutation" >&2; exit 1; }
      printf '%s\n' "${*:5}" >>"$GH_DIR/dequeues"
    elif [[ $4 == *"mergeQueue(branch:"* ]]; then
      what=queue
    fi
    ;;
  "api --method") echo '{"state": "success"}'; exit 0 ;;
  "api repos/owner/proj/actions/runs/"*"/cancel")
    [[ $3 == --method && $4 == POST ]] || { echo "not the planned method" >&2; exit 1; }
    id=${2%/cancel} id=${id##*/}
    printf '%s %s\n' "$n" "$id" >>"$GH_DIR/cancels"
    what=cancel-$id
    compgen -G "$GH_DIR/$what.*" >/dev/null || answer '{}'
    ;;
  "api repos/owner/proj/actions/runs?event=merge_group&per_page=100")
    what=merge-runs
    compgen -G "$GH_DIR/$what.*" >/dev/null || answer '{"total_count": 0, "workflow_runs": []}'
    ;;
  "api repos/owner/proj/commits/"*"/check-runs?filter=latest&per_page=100")
    sha=${2#repos/owner/proj/commits/}
    what=checks-${sha:0:7}
    ;;
  "api repos/owner/proj/commits/"*"/status?per_page=100") answer '{"state": "pending", "statuses": []}' ;;
  "api repos/owner/proj/actions/runs?head_sha="*)
    sha=${2#*head_sha=} sha=${sha%%&*}
    what=runs-${sha:0:7}
    compgen -G "$GH_DIR/$what.*" >/dev/null || answer '{"total_count": 0, "workflow_runs": []}'
    ;;
  "api repos/owner/proj/actions/runs?status=in_progress&per_page=1") answer '{"total_count": 0, "workflow_runs": []}' ;;
  "api repos/owner/proj/actions/jobs/"*) what=job-${2##*/} ;;
  "api repos/owner/proj/branches/dev") what=branch ;;
  "api repos/owner/proj/rules/branches/dev") what=rules ;;
  "api repos/owner/proj/rulesets/"*) what=ruleset-${2##*/} ;;
  *) echo "unplanned gh call: $*" >&2; exit 1 ;;
esac
m=$n
while ((m >= 0)) && [[ ! -e $GH_DIR/$what.$m ]]; do m=$((m - 1)); done
if ((m < 0)); then echo "no answer planned for $what at look $n" >&2; exit 1; fi
body=$(cat "$GH_DIR/$what.$m")
case $body in
  fail) echo "error connecting to api.github.com" >&2; exit 1 ;;
  refuse:*) echo '{"errors": []}'; echo "gh:${body#refuse:}" >&2; exit 1 ;;
esac
if [[ $what == queue ]]; then
  body=$(jq -c --arg q "$4" '.compared as $compared | if $compared == null then . else del(.compared)
    | .data.repository.ref = ([$q | scan("(h[0-9]+): compare\\(headRef: \"([0-9a-f]{40})\"\\)")]
      | map({(.[0]): {status: ($compared[.[1]] // "DIVERGED")}}) | add) end' <<<"$body")
fi
answer "$body"
EOF
}

# rules_require <context>...: dev protected by the active ruleset 41 alone, which requires those
# checks, as base_rules reads them.
rules_require() {
  answer 0 branch '{"protected": true}'
  answer 0 rules "$(jq -cn '[{type: "required_status_checks", ruleset_id: 41, ruleset_source_type: "Repository",
    parameters: {strict_required_status_checks_policy: false, required_status_checks: [$ARGS.positional[] | {context: .}]}}]' \
    --args "$@")"
  answer 0 ruleset-41 '{"id": 41, "name": "dev", "bypass_actors": []}'
}

# ci_wait_ends <failure>...: team-ci-wait is the logging stub, each wait ending failed with those
# failures, each {name, class, kind, link, step}, and a line for each.
ci_wait_ends() {
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-ci-wait"
  stub_reply team-ci-wait "$(jq -cs '{schema: "team-ci-wait/1", outcome: "failed", failures: .,
    text: (["team-ci-wait: the checks did not pass:"] + map("  \(.class): \(.name)") | join("\n"))}' <<<"$*")" 1
}

# The stub sleep moves on to the next look, and the reader's clock on by its seconds, and, after
# LOOK_LIMIT looks (default 60), stops the script with exit 99, so a landing that never ends shows
# as that exit. The uname stub keeps it ahead of Homebrew's GNU sleep on macOS.
stub_sleep() {
  stub_command sleep uname
  stub_reply uname Linux
  stub_script sleep <<EOF
n=\$(cat "$GH_DIR/look")
((n < \${LOOK_LIMIT:-60})) || exit 99
echo \$((n + 1)) >"$GH_DIR/look"
echo \$((\$(cat "\$TEAM_GITHUB_CLOCK") + \$1)) >"\$TEAM_GITHUB_CLOCK"
EOF
}

# The look the landing ended at, the enqueues made, and the trial commits agent-review was posted
# on through <script> (default team-review-status), in order.
ended_at() {
  cat "$GH_DIR/look"
}

enqueues() {
  cat "$GH_DIR/enqueues" 2>/dev/null || true
}

dequeues() {
  cat "$GH_DIR/dequeues" 2>/dev/null || true
}

posted_on() {
  stub_calls "${1:-team-review-status}" | jq -r 'join(" ")'
}

# The end's JSON, the last line of what the landing printed, as [outcome, merge, reason, failed].
end_json() {
  local last=${lines[-1]}
  assert_equal "$(jq -r '[.schema, .url, .head, (keys | join(" "))] | join(" ")' <<<"$last")" \
    "team-land/1 $url $head failed head merge outcome reason schema url"
  jq -c '[.outcome, .merge, .reason, .failed]' <<<"$last"
}

# The reads of the looks for replaced runs, in order: "list" and "queue".
looks() {
  sed -n 's/^api repos\/owner\/proj\/actions\/runs?event=merge_group.*/list/p; s/^api graphql ref=refs\/heads\/dev$/queue/p' "$GH_DIR/calls"
}

# land_on_looks <last look>: a landing whose PR waits with no trial commit of its own, so the looks
# are its alone, one a turn, until it shows as merged at <last look>.
land_on_looks() {
  pr_at 0 OPEN none
  pr_at "$1" MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
}

@test "a PR in no queue is enqueued at its head, agent-review posted on its trial commit, and it ends merged with the merge commit" {
  pr_at 0 OPEN
  pr_at 1 OPEN none
  pr_at 2 OPEN "$t1"
  trial_checks 2 "$t1" "$(check_run test in_progress)"
  trial_checks 3 "$t1" "$(check_run test completed success)"
  pr_at 4 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(ended_at)" 4
  assert_equal "$output" "team-land: enqueued $url at a1b2c3d
team-land: set agent-review success on the trial commit 5e5e5e5
team-land: the checks of the trial commit 5e5e5e5: closed
  team-ci-wait: owner/proj#5 is merged: its checks no longer matter
team-land: $url merged as 0e0e0e0
{\"schema\":\"team-land/1\",\"outcome\":\"merged\",\"url\":\"$url\",\"head\":\"$head\",\"merge\":\"$merge\",\"reason\":null,\"failed\":[]}"
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_equal "$(enqueues)" "-f pr=PR_kwDOtest5 -f head=$head"
  assert_equal "$(posted_on)" "--merge-group $url $t1"
  # The wait on the trial commit is team-ci-wait's: the commit's check runs, never the PR's checks.
  grep -Fxq "api repos/owner/proj/commits/$t1/check-runs?filter=latest&per_page=100" "$GH_DIR/calls"
  if grep -E '^pr ' "$GH_DIR/calls"; then return 1; fi
}

@test "a trial commit whose checks all passed is waited on until the queue merges it, with one post and one wait" {
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test completed success)" "$(check_run agent-review completed success)"
  pr_at 9 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(ended_at)" 9
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_contains "$output" "team-land: the checks of the trial commit 5e5e5e5: passed
  team-ci-wait: every check passed on 5e5e5e5: test passed, agent-review passed"
  assert_equal "$(posted_on)" "--merge-group $url $t1"
  assert_equal "$(grep -c "check-runs" "$GH_DIR/calls")" 5
}

@test "a PR the queue rebuilds onto a second trial commit gets agent-review on both, once each, and lands" {
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test in_progress)"
  pr_at 3 OPEN "$t2"
  trial_checks 3 "$t2" "$(check_run test in_progress)"
  pr_at 6 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(ended_at)" 6
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_equal "$(enqueues)" "-f pr=PR_kwDOtest5 -f head=$head"
  assert_equal "$(posted_on)" "--merge-group $url $t1
--merge-group $url $t2"
  assert_contains "$output" "team-land: the checks of the trial commit 5e5e5e5: other-head"
  assert_contains "$output" "its trial commit is now 6f6f6f6, whose checks need a wait of their own"
}

@test "a PR dropped for a failure of its own on the trial commit ends dequeued, with GitHub's reason and the failure, and no second enqueue" {
  pr_at 0 OPEN '' RMQE_old "an earlier drop"
  pr_at 1 OPEN "$t1" RMQE_old "an earlier drop"
  trial_checks 1 "$t1" "$(check_run test in_progress)" "$(check_run data in_progress)"
  trial_checks 2 "$t1" "$(check_run test completed failure 7001 97001)" "$(check_run data completed cancelled 7001 97002)"
  job 97001 "Set up job=success" "Run tests=failure"
  pr_at 2 OPEN '' RMQE_new "failed checks"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(ended_at)" 2
  assert_equal "$(end_json)" '["dequeued",null,"failed checks",[{"name":"test","class":"pr","kind":"failed","link":"https://github.com/owner/proj/actions/runs/7001/job/97001","step":"Run tests"}]]'
  assert_contains "$output" "team-land: the merge queue dropped $url: failed checks"
  assert_contains "$output" "  the PR's: test failed: https://github.com/owner/proj/actions/runs/7001/job/97001"
  assert_equal "$(enqueues)" "-f pr=PR_kwDOtest5 -f head=$head"
  assert_equal "$(posted_on)" "--merge-group $url $t1"
}

@test "a PR the queue merges although its own trial commit's checks failed ends merged, exit 0, naming the failed jobs and their links as merged-over-failure" {
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test in_progress)" "$(check_run data in_progress)"
  trial_checks 2 "$t1" "$(check_run test completed failure 7001 97001)" "$(check_run data completed success 7001 97002)"
  job 97001 "Set up job=success" "Run tests=failure"
  pr_at 4 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(ended_at)" 4
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",\"merged-over-failure: the checks of its own trial commit 5e5e5e5 failed: test\",[{\"name\":\"test\",\"class\":\"pr\",\"kind\":\"failed\",\"link\":\"https://github.com/owner/proj/actions/runs/7001/job/97001\",\"step\":\"Run tests\"}]]"
  assert_contains "$output" "team-land: $url merged as 0e0e0e0"
  assert_contains "$output" "team-land: merged-over-failure: the checks of its own trial commit 5e5e5e5 failed, yet the queue merged it
  test failed (Run tests): https://github.com/owner/proj/actions/runs/7001/job/97001"
}

@test "a PR the queue merges while a check of its own trial commit has failed and another still runs ends merged-over-failure, with that check failed" {
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test in_progress)" "$(check_run data in_progress)"
  trial_checks 2 "$t1" "$(check_run test completed failure 7001 97001)" "$(check_run data in_progress)"
  job 97001 "Set up job=success" "Run tests=failure"
  pr_at 3 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",\"merged-over-failure: the checks of its own trial commit 5e5e5e5 failed: test\",[{\"name\":\"test\",\"class\":\"pr\",\"kind\":\"failed\",\"link\":\"https://github.com/owner/proj/actions/runs/7001/job/97001\",\"step\":\"Run tests\"}]]"
  assert_contains "$output" "  test failed (Run tests): https://github.com/owner/proj/actions/runs/7001/job/97001"
}

# Conventioner's trial run of 2026-12-15: its jobs waited for runners past team-ci-wait's queued
# clock, which ended that wait failed, and then took them and passed, so the queue merged the PR.
@test "through the real team-ci-wait, a PR the queue merges while its trial commit's jobs were still queued, past the queued clock, ends merged plainly: a job not completed is no failure" {
  rules_require backend e2e
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run backend completed success 7001 97002)" "$(check_run "e2e shard 1/2" queued '' 7001 97011)"
  trial_runs 1 "$t1" 7001:Test:queued
  pr_at 14 MERGED
  TEAM_CI_WAIT_QUEUED_SECONDS=60 run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_contains "$output" "  infrastructure: e2e shard 1/2 is still queued after"
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  [[ $output != *"merged-over-failure"* ]]
}

@test "a PR the queue merges after the wait ended failed on a job of its own that completed, beside a job still queued, ends merged-over-failure naming the completed job alone" {
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test completed failure 7001 97001)" "$(check_run data queued '' 7001 97002)"
  trial_runs 1 "$t1" 7001:Test:queued
  job 97001 "Set up job=success" "Run tests=failure"
  pr_at 14 MERGED
  TEAM_CI_WAIT_QUEUED_SECONDS=60 run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",\"merged-over-failure: the checks of its own trial commit 5e5e5e5 failed: test\",[{\"name\":\"test\",\"class\":\"pr\",\"kind\":\"failed\",\"link\":\"https://github.com/owner/proj/actions/runs/7001/job/97001\",\"step\":\"Run tests\"}]]"
  [[ $output != *"data failed"* ]]
}

@test "a PR whose first trial commit failed for another PR's change, rebuilt onto a second that passes, merges plainly with no merged-over-failure" {
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test in_progress)" "$(check_run data in_progress)"
  trial_checks 2 "$t1" "$(check_run test completed failure 7001 97001)" "$(check_run data completed success 7001 97002)"
  job 97001 "Set up job=success" "Run tests=failure"
  pr_at 3 OPEN "$t2"
  trial_checks 3 "$t2" "$(check_run test completed success)" "$(check_run data completed success)"
  pr_at 5 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  [[ $output != *"merged-over-failure"* ]]
}

@test "a PR dropped with only infrastructure failures is enqueued at the same head once more, and lands" {
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test in_progress)"
  # test rolls up its shard, which failed in setup: no failure is the PR's own.
  trial_checks 2 "$t1" "$(check_run test completed failure 7001 97001)" "$(check_run "test-shards (2)" completed failure 7001 97002)"
  job 97002 "Set up job=failure"
  pr_at 2 OPEN '' RMQE_1 "failed checks"
  pr_at 3 OPEN "$t2" RMQE_1 "failed checks"
  trial_checks 3 "$t2" "$(check_run test in_progress)"
  pr_at 5 MERGED '' RMQE_1 "failed checks"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(ended_at)" 5
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_equal "$(enqueues)" "-f pr=PR_kwDOtest5 -f head=$head
-f pr=PR_kwDOtest5 -f head=$head"
  assert_contains "$output" "team-land: only infrastructure failed on the trial commit: enqueued $url at a1b2c3d once more"
  assert_equal "$(posted_on)" "--merge-group $url $t1
--merge-group $url $t2"
}

@test "a PR dropped twice with only infrastructure failures ends dequeued after its one more enqueue, naming the second drop's failures" {
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test completed failure 7001 97001)"
  job 97001 "Set up job=failure"
  pr_at 2 OPEN '' RMQE_1 "failed checks"
  pr_at 3 OPEN "$t2" RMQE_1 "failed checks"
  trial_checks 3 "$t2" "$(check_run data completed failure 7002 97003)"
  job 97003 "Run actions/checkout@v4=failure"
  pr_at 4 OPEN '' RMQE_2 "failed checks again"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(ended_at)" 4
  assert_equal "$(end_json)" '["dequeued",null,"failed checks again",[{"name":"data","class":"infrastructure","kind":"setup","link":"https://github.com/owner/proj/actions/runs/7002/job/97003","step":"Run actions/checkout@v4"}]]'
  assert_equal "$(enqueues | wc -l)" 2
  # The one more enqueue that GitHub refuses ends it too, saying so after GitHub's reason.
  echo 0 >"$GH_DIR/look"
  rm "$GH_DIR/enqueues"
  answer 2 enqueue "refuse: Pull request is not mergeable"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(ended_at)" 2
  assert_equal "$(jq -c '[.[0, 2], (.[3] | map(.name))]' <<<"$(end_json)")" \
    '["dequeued","failed checks; enqueuing a1b2c3d once more failed: Pull request is not mergeable",["test"]]'
}

# Conventioner's e2e on 2026-11-24: the roll-up job is listed nowhere while the shards it needs
# wait for a runner, so the trial commit's checks end on infrastructure, never on the rules.
@test "through the real team-ci-wait, a required roll-up not listed while its shards wait for runners is infrastructure: the PR stays in the queue and is enqueued once more" {
  rules_require backend e2e
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run backend completed success 7001 97002)" "$(check_run "e2e shard 1/2" queued '' 7001 97011)"
  trial_runs 1 "$t1" 7001:Test:queued
  pr_at 12 OPEN '' RMQE_1 "failed checks"
  pr_at 13 OPEN "$t2" RMQE_1 "failed checks"
  trial_checks 13 "$t2" "$(check_run backend completed success 7003 97032)" "$(check_run e2e completed success 7003 97030)"
  pr_at 20 MERGED '' RMQE_1 "failed checks"
  TEAM_CI_WAIT_QUEUED_SECONDS=60 run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_contains "$output" "  infrastructure: e2e was not reported on the trial commit while its workflow run 7001 (Test) is still queued there"
  [[ $output != *"  rules: "* && $output != *"took $url out"* ]]
  assert_equal "$(dequeues)" ""
  assert_contains "$output" "team-land: only infrastructure failed on the trial commit: enqueued $url at a1b2c3d once more"
  assert_equal "$(enqueues | wc -l)" 2
}

@test "a check dev's rules require that never reports on the trial commit takes the PR out of the queue at once, never enqueued again" {
  rules_require test "Analyze (python)"
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test completed success)"
  # The queue would drop it only at the check's timeout; team-land does not wait for that.
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" '["dequeued",null,"Analyze (python) never reported on the trial commit, which dev'"'"'s rules require",[{"name":"Analyze (python)","class":"rules","kind":"missing","link":null,"step":null,"source":"rules"}]]'
  assert_contains "$output" "  rules: Analyze (python) was not reported on the trial commit, though dev's rules require it: no workflow makes it on a merge queue's trial commit"
  assert_contains "$output" "team-land: took $url out of the merge queue: Analyze (python) never reported on the trial commit, which dev's rules require"
  assert_equal "$(dequeues)" "-f pr=PR_kwDOtest5"
  assert_equal "$(enqueues)" "-f pr=PR_kwDOtest5 -f head=$head"
  # The header says the drop and its next step.
  run_bin -0 team-land --help
  output=$(tr -s ' \n#' ' ' <<<"$output")
  assert_contains "$output" "a wait that ends with any rules failure, whatever else failed, has the PR taken out of the queue at once"
  assert_contains "$output" "A rules drop is never enqueued again: the next step is the base's rules, the project's required_checks or the workflow's merge_group trigger, which team-merge names."
  assert_contains "$output" "then each line that wait printed on stderr (as that the base's rules could not be read)"
}

@test "through the real team-ci-wait, a required check never reported beside a failed one takes the PR out with both, and one the project alone requires is said as its, with the rules read's failure" {
  rules_require test "Analyze (python)"
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test completed failure 7001 97001)"
  job 97001 "Set up job=success" "Run tests=failure"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" '["dequeued",null,"Analyze (python) never reported on the trial commit, which dev'"'"'s rules require",[{"name":"test","class":"pr","kind":"failed","link":"https://github.com/owner/proj/actions/runs/7001/job/97001","step":"Run tests"},{"name":"Analyze (python)","class":"rules","kind":"missing","link":null,"step":null,"source":"rules"}]]'
  assert_equal "$(dequeues)" "-f pr=PR_kwDOtest5"
  assert_equal "$(enqueues)" "-f pr=PR_kwDOtest5 -f head=$head"
  # The rules cannot be read, and the registry requires data, which no check lists: the wait's
  # stderr line is said under its result, and data is the project's required_checks'.
  echo 0 >"$GH_DIR/look"
  rm "$GH_DIR"/enqueues "$GH_DIR"/dequeues "$GH_DIR"/pr.* "$GH_DIR"/branch.* "$GH_DIR"/rules.* "$GH_DIR"/ruleset-41.*
  sed -i 's/^required_checks = .*/required_checks = ["data"]/' "$TEAM_HOME/projects.toml"
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  trial_checks 1 "$t1" "$(check_run test completed success)"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" '["dequeued",null,"data never reported on the trial commit, which the project'"'"'s required_checks require",[{"name":"data","class":"rules","kind":"missing","link":null,"step":null,"source":"required_checks"}]]'
  assert_contains "$output" "
  team-ci-wait: dev's rules on owner/proj could not be read, so only the registry's required checks are held: gh api repos/owner/proj/branches/dev: "
  assert_equal "$(dequeues)" "-f pr=PR_kwDOtest5"
}

@test "a rules failure beside others takes the PR out at once, and a drop of rules and infrastructure is never enqueued again" {
  # rules beside a failure of the PR's own: out at once, every failure kept.
  ci_wait_ends '{"name": "test", "class": "pr", "kind": "failed", "link": "https://ci.example.invalid/test", "step": "Run tests"}' \
    '{"name": "CodeQL", "class": "rules", "kind": "missing", "link": null, "step": null}' \
    '{"name": "Analyze (python)", "class": "rules", "kind": "missing", "link": null, "step": null}'
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(ended_at)" 1
  assert_equal "$(end_json | jq -c '[.[0], .[2], [.[3][] | .class]]')" '["dequeued","CodeQL and Analyze (python) never reported on the trial commit, which dev'"'"'s rules require",["pr","rules","rules"]]'
  assert_equal "$(dequeues)" "-f pr=PR_kwDOtest5"
  # rules beside infrastructure, with a dequeue GitHub refuses: tried again at each look, and when
  # the queue drops the PR meanwhile it is not enqueued again, as infrastructure alone would be.
  echo 0 >"$GH_DIR/look"
  rm "$GH_DIR"/enqueues "$GH_DIR"/dequeues "$GH_DIR"/pr.*
  ci_wait_ends '{"name": "data", "class": "infrastructure", "kind": "setup", "link": "https://ci.example.invalid/data", "step": "Set up job"}' \
    '{"name": "Analyze (python)", "class": "rules", "kind": "missing", "link": null, "step": null}'
  answer 0 dequeue "refuse: Pull request cannot be dequeued now"
  pr_at 0 OPEN
  pr_at 1 OPEN "$t1"
  pr_at 3 OPEN '' RMQE_1 "failed checks"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json | jq -c '[.[0], .[2], [.[3][] | .class]]')" '["dequeued","failed checks; Analyze (python) never reported on the trial commit, which dev'"'"'s rules require",["infrastructure","rules"]]'
  assert_equal "$(dequeues | wc -l)" 2
  assert_equal "$(enqueues)" "-f pr=PR_kwDOtest5 -f head=$head"
  [[ $output != *"enqueued $url at a1b2c3d once more"* ]]
}

@test "a PR already in the queue is waited on with no second enqueue, and one already merged ends merged at once" {
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  pr_at 2 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(ended_at)" 2
  assert_equal "${lines[0]}" "team-land: $url is already in the merge queue: waiting on it, with no second enqueue"
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_equal "$(enqueues)" ""
  assert_equal "$(posted_on)" "--merge-group $url $t1"
  echo 0 >"$GH_DIR/look"
  pr_at 0 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(ended_at)" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_equal "$(enqueues)" ""
  assert_equal "$(posted_on | wc -l)" 1
}

@test "at the deadline it exits 75, waiting, with the PR left in the queue, and a rerun goes on waiting" {
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  TEAM_LAND_DEADLINE_SECONDS=0 run_bin team-land "$url" "$head"
  assert_equal "$status" 75
  assert_equal "$(ended_at)" 0
  assert_equal "$(end_json)" "[\"waiting\",null,\"$url is still in the merge queue after 0 minutes: run team-land again to go on waiting\",[]]"
  assert_contains "$output" "team-land: the checks of the trial commit 5e5e5e5: deadline"
  assert_equal "$(enqueues)" ""
  # A PR it enqueued itself is left there too.
  pr_at 0 OPEN
  TEAM_LAND_DEADLINE_SECONDS=0 run_bin team-land "$url" "$head"
  assert_equal "$status" 75
  assert_equal "$(jq -r '.[0]' <<<"$(end_json)")" waiting
  assert_equal "$(enqueues)" "-f pr=PR_kwDOtest5 -f head=$head"
  # The team holding offline is a wait too, before GitHub is read.
  rm "$GH_DIR/calls" "$GH_DIR/enqueues"
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T13:05:00Z", "posted": true}' >"$HOME/.local/state/agent-team/offline"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 75
  assert_equal "$(jq -r '.[0]' <<<"$(end_json)")" waiting
  assert_contains "$(jq -r '.[2]' <<<"$(end_json)")" "GitHub is unreachable (since "
  [[ ! -e $GH_DIR/calls ]]
  rm "$HOME/.local/state/agent-team/offline"
  TEAM_LAND_DEADLINE_SECONDS=x run_bin team-land "$url" "$head"
  assert_equal "$status" 2
}

@test "an agent-review that cannot be posted is tried again at each look, and named in the reason when the queue drops the PR" {
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  stub_script team-review-status <<'SH'
if (($(cat "$GH_DIR/look") < 2)); then
  echo "team-review-status: the merge queue entry of owner/proj#5 cannot be read: gh api graphql: HTTP 502; nothing set" >&2
  exit 75
fi
echo "agent-review success"
SH
  pr_at 4 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(ended_at)" 4
  # Said once, tried at looks 0, 1 and 2, and waited on only once posted.
  assert_equal "$(grep -c "agent-review was not posted" <<<"$output")" 1
  assert_contains "$output" "team-land: agent-review was not posted on the trial commit 5e5e5e5: the merge queue entry of owner/proj#5 cannot be read: gh api graphql: HTTP 502; nothing set; trying again at each look"
  assert_equal "$(posted_on | wc -l)" 3
  assert_contains "$output" "team-land: set agent-review success on the trial commit 5e5e5e5"
  # Never posted: no wait on its checks, and the drop names why. With no removal shown by GitHub,
  # the PR is taken as dropped after 2 minutes of looks.
  echo 0 >"$GH_DIR/look"
  rm "$GH_DIR"/pr.* "$GH_DIR/calls"
  pr_at 0 OPEN "$t1"
  pr_at 2 OPEN ''
  poster team-review-status "" 75
  rm -f "$STUB_FIXTURES/team-review-status.sh"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(ended_at)" 6
  assert_equal "$(end_json)" '["dequeued",null,"GitHub shows no removal and no reason; agent-review was not posted on the trial commit 5e5e5e5: team-review-status failed",[]]'
  if grep check-runs "$GH_DIR/calls"; then return 1; fi
  assert_equal "$(dequeues)" ""
}

@test "an agent-review the poster refuses on a trial commit takes the PR out of the queue and ends dequeued, unless the entry moved on" {
  pr_at 0 OPEN "$t1"
  stub_script team-review-status <<'SH'
echo "team-review-status: 5e5e5e5 changes more than the merge of its parents; nothing set" >&2
exit 1
SH
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(ended_at)" 0
  assert_equal "$(end_json)" '["dequeued",null,"agent-review was not posted on the trial commit 5e5e5e5: 5e5e5e5 changes more than the merge of its parents; nothing set",[]]'
  assert_contains "$output" "team-land: took $url out of the merge queue: agent-review was not posted on the trial commit 5e5e5e5"
  assert_equal "$(dequeues)" "-f pr=PR_kwDOtest5"
  assert_equal "$(posted_on | wc -l)" 1
  # A PR GitHub does not let out is said once, and tried again at each look, until the queue ends
  # it.
  rm "$GH_DIR/dequeues"
  answer 0 dequeue "refuse: the pull request is locked"
  pr_at 3 OPEN '' RMQE_1 "the checks timed out"
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(ended_at)" 3
  assert_equal "$(grep -c "could not be taken out of the merge queue (gh api graphql: the pull request is locked); trying again at each look" <<<"$output")" 1
  assert_equal "$(dequeues | wc -l)" 3
  # The entry on another trial commit by the time it is read again: the refusal was of a commit
  # the queue left, so nothing is taken out, and the next look posts on the new one.
  echo 0 >"$GH_DIR/look"
  rm "$GH_DIR"/pr.* "$GH_DIR/dequeues" "$STUB_CALLS/team-review-status.log"
  answer 0 dequeue '{"data": {"dequeuePullRequest": {"mergeQueueEntry": {"id": "MQE_1"}}}}'
  pr_at 0 OPEN "$t1"
  stub_script team-review-status <<SH
if [[ \$3 == $t1 ]]; then
  cp "$GH_DIR/pr.moved" "$GH_DIR/pr.0"
  echo "team-review-status: 5e5e5e5 is not the trial commit of owner/proj#5's queue entry, which is 6f6f6f6; nothing set" >&2
  exit 1
fi
echo "agent-review success"
SH
  pr_at 0 OPEN "$t2"
  mv "$GH_DIR/pr.0" "$GH_DIR/pr.moved"
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t2" "$(check_run test in_progress)"
  pr_at 2 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(dequeues)" ""
  assert_equal "$(posted_on)" "--merge-group $url $t1
--merge-group $url $t2"
}

@test "with --task the merge is held again before each trial commit's agent-review, and one that no longer holds takes the PR out of the queue" {
  # Held on each new trial commit, once each, and posted on while it holds.
  poster team-merge ""
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  pr_at 2 OPEN "$t2"
  trial_checks 2 "$t2" "$(check_run test in_progress)"
  pr_at 4 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(stub_calls team-merge | jq -r 'join(" ")')" "T14 --pr $url --holds $head
T14 --pr $url --holds $head"
  assert_equal "$(posted_on | wc -l)" 2
  assert_equal "$(dequeues)" ""
  # The task held while it waited: the second trial commit gets no agent-review, and the PR is taken
  # out of the queue with team-merge's reasons.
  echo 0 >"$GH_DIR/look"
  rm "$STUB_CALLS/team-merge.log" "$STUB_CALLS/team-review-status.log"
  stub_script team-merge <<'SH'
if (($(cat "$GH_DIR/look") < 2)); then exit 0; fi
{
  echo "team-merge: T14 cannot merge PR #5, so nothing changed:"
  echo "  Daniel holds T14 since 2026-11-15T10:00:00Z: wait for the demo"
  echo "  the latest review of a1b2c3d has findings"
  echo "  (clear each reason, then run team-merge T14 again)"
} >&2
exit 1
SH
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(ended_at)" 2
  assert_equal "$(end_json)" '["dequeued",null,"the merge of T14 does not hold now, so agent-review is not posted on the trial commit 6f6f6f6: Daniel holds T14 since 2026-11-15T10:00:00Z: wait for the demo; the latest review of a1b2c3d has findings",[]]'
  assert_equal "$(posted_on)" "--merge-group $url $t1"
  assert_equal "$(dequeues)" "-f pr=PR_kwDOtest5"
  # A merge that cannot be told now (GitHub unread) posts nothing and takes nothing out: held
  # again at each look, said once.
  echo 0 >"$GH_DIR/look"
  rm "$STUB_CALLS/team-review-status.log" "$GH_DIR/dequeues" "$GH_DIR"/pr.*
  stub_script team-merge <<'SH'
if (($(cat "$GH_DIR/look") >= 2)); then exit 0; fi
{
  echo "team-merge: T14 cannot merge PR #5, so nothing changed:"
  echo "  GitHub cannot be read: gh pr view: error connecting to api.github.com"
} >&2
exit 75
SH
  pr_at 0 OPEN "$t1"
  pr_at 3 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(grep -c "whether the merge of T14 still holds cannot be told now: GitHub cannot be read: gh pr view: error connecting to api.github.com; trying again at each look" <<<"$output")" 1
  assert_equal "$(posted_on)" "--merge-group $url $t1"
  assert_equal "$(dequeues)" ""
  # Without --task nothing is held: the landing alone, as the drill runs it.
  run_bin -2 team-land --task 14 "$url" "$head"
}

# holds_until <look> [<reason>]: team-merge --holds ends 75 with <reason> (default: GitHub has not
# worked out the conflict) before look <look>, and 0 from it on.
holds_until() {
  poster team-merge ""
  printf '%s\n' "${2:-GitHub has not worked out yet whether PR #5 conflicts with its base; try again in a minute}" >"$GH_DIR/hold-reason"
  stub_script team-merge <<SH
if ((\$(cat "$GH_DIR/look") >= $1)); then exit 0; fi
{
  echo "team-merge: T14 cannot merge PR #5, so nothing changed:"
  echo "  \$(cat "$GH_DIR/hold-reason")"
} >&2
exit 75
SH
}

# thread_poster: stands in for team post behind bin/team (TEAM_CLI), keeping each post's arguments
# and the text of the file it posts in $GH_DIR/thread-posts; every other verb runs the test's team.
thread_poster() {
  cat >"$BATS_TEST_TMPDIR/team-cli" <<SH
#!/usr/bin/env bash
if [[ \$1 == post ]]; then
  shift
  printf '%s\n' "\$*" >>"$GH_DIR/thread-posts"
  cat "\${@: -1}" >>"$GH_DIR/thread-posts"
  echo 1001
  exit 0
fi
exec $(printf %q "$TEAM_CLI") "\$@"
SH
  chmod +x "$BATS_TEST_TMPDIR/team-cli"
  export TEAM_CLI=$BATS_TEST_TMPDIR/team-cli
}

# The look log of PR 5, and the ledger's events of a kind, compact.
land_log() {
  cat "$HOME/.local/state/agent-team/merge/land/owner/proj/5.log" 2>/dev/null || true
}
kind_events() {
  jq -c --arg kind "$1" 'select(.event == $kind) | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl" 2>/dev/null || true
}

@test "each look that did not post agent-review is logged with the trial commit, the step, the exit and the reason line" {
  reason="GitHub has not worked out yet whether PR #5 conflicts with its base; try again in a minute"
  holds_until 3
  thread_poster
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test completed success)"
  pr_at 4 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(land_log | wc -l)" 3
  assert_equal "$(land_log | cut -f 2-)" "$t1	hold	75	$reason
$t1	hold	75	$reason
$t1	hold	75	$reason"
  [[ $(land_log | cut -f 1 | sort -u) =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z ]]
  # Under the limit, nothing is said in the thread or the ledger.
  [[ ! -e $GH_DIR/thread-posts ]]
  assert_equal "$(kind_events trial-unmarked)$(kind_events trial-marked)" ""
  # A post the poster cannot make now is logged as the post's, without --task too.
  echo 0 >"$GH_DIR/look"
  rm "$HOME/.local/state/agent-team/merge/land/owner/proj/5.log"
  stub_script team-review-status <<SH
if ((\$(cat "$GH_DIR/look") < 2)); then echo "team-review-status: GitHub cannot be read: gh api: error connecting to api.github.com" >&2; exit 75; fi
SH
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(land_log | cut -f 2-)" "$t1	post	75	GitHub cannot be read: gh api: error connecting to api.github.com
$t1	post	75	GitHub cannot be read: gh api: error connecting to api.github.com"
}

# wall-clock: a look log's age is its file's time, which the kernel writes from the real clock, so
# with the clock moved ahead the PR's own log written now is untouched for a year and removed.
# bats test_tags=wall-clock
@test "the look logs are bounded when a run starts: the PR's to its last 1000 lines, and any untouched for 30 days removed" {
  local land=$HOME/.local/state/agent-team/merge/land
  mkdir -p "$land/owner/proj" "$land/owner/other"
  seq 1200 | sed "s/^/2026-11-15T10:00:00Z\t$t1\thold\t75\tline /" >"$land/owner/proj/5.log"
  echo old >"$land/owner/other/7.log"
  touch -d '40 days ago' "$land/owner/other/7.log"
  echo recent >"$land/owner/other/8.log"
  touch -d '20 days ago' "$land/owner/other/8.log"
  pr_at 0 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(land_log | wc -l)" 1000
  assert_equal "$(land_log | head -n 1 | cut -f 5)" "line 201"
  assert_equal "$(land_log | tail -n 1 | cut -f 5)" "line 1200"
  [[ ! -e $land/owner/other/7.log ]]
  assert_equal "$(cat "$land/owner/other/8.log")" recent
}

@test "a trial commit unmarked for 10 minutes of looks with the same reason is said once in the thread and the ledger, its other checks green, and marked once it posts" {
  reason="GitHub has not worked out yet whether PR #5 conflicts with its base; try again in a minute"
  # Unmarked at looks 0 to 21: 20 looks after the first make 10 minutes, at look 20.
  holds_until 22
  thread_poster
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test completed success)"
  pr_at 23 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(land_log | wc -l)" 22
  assert_equal "$(grep -c '^T14 --file ' "$GH_DIR/thread-posts")" 1
  assert_contains "$(cat "$GH_DIR/thread-posts")" "PR $url has had no agent-review on its merge queue trial commit 5e5e5e5 for 10 minutes"
  assert_contains "$(cat "$GH_DIR/thread-posts")" "$reason"
  assert_contains "$(cat "$GH_DIR/thread-posts")" "Its other checks: every check passed on 5e5e5e5: test passed"
  assert_contains "$(cat "$GH_DIR/thread-posts")" "team-land tries again at each look, and logs each in ~/.local/state/agent-team/merge/land/owner/proj/5.log."
  assert_contains "$output" "team-land: PR $url has had no agent-review on its merge queue trial commit 5e5e5e5 for 10 minutes"
  assert_equal "$(kind_events trial-unmarked | jq -c 'del(.since)')" \
    "{\"task\":\"T14\",\"event\":\"trial-unmarked\",\"url\":\"$url\",\"head\":\"$head\",\"trial\":\"$t1\",\"reason\":\"$reason\",\"checks\":\"passed\"}"
  assert_equal "$(kind_events trial-unmarked | jq -r .since)" "$(land_log | head -n 1 | cut -f 1)"
  assert_equal "$(kind_events trial-marked)" "{\"task\":\"T14\",\"event\":\"trial-marked\",\"url\":\"$url\",\"head\":\"$head\",\"trial\":\"$t1\"}"
  # The look at the other checks is team-ci-wait's, once, leaving agent-review out.
  assert_equal "$(grep -c "check-runs" "$GH_DIR/calls")" 3
}

@test "a trial-unmarked ends with the trial-marked of the next trial commit posted on, when the queue rebuilt the entry, and a new trial commit unmarked is said again" {
  holds_until 22
  thread_poster
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test completed success)"
  pr_at 22 OPEN "$t2"
  trial_checks 22 "$t2" "$(check_run test in_progress)"
  pr_at 24 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(kind_events trial-unmarked | jq -r '[.trial, .checks] | join(" ")')" "$t1 passed"
  assert_equal "$(kind_events trial-marked | jq -r .trial)" "$t2"
  assert_equal "$(posted_on)" "--merge-group $url $t2"
  # The rebuilt entry's trial commit unmarked for 10 minutes of its own looks is said once more,
  # its count started again at its first look, and marked once it posts.
  echo 0 >"$GH_DIR/look"
  rm "$GH_DIR/thread-posts" "$TEAM_HOME/ledger.jsonl" "$STUB_CALLS/team-review-status.log" "$GH_DIR"/pr.* "$GH_DIR"/checks-*
  holds_until 46
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test completed success)"
  pr_at 22 OPEN "$t2"
  trial_checks 22 "$t2" "$(check_run test completed success)"
  pr_at 47 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(grep -c '^T14 --file ' "$GH_DIR/thread-posts")" 2
  assert_equal "$(kind_events trial-unmarked | jq -r '[.trial, .checks] | join(" ")')" "$t1 passed
$t2 passed"
  assert_equal "$(kind_events trial-marked | jq -r .trial)" "$t2"
  assert_equal "$(posted_on)" "--merge-group $url $t2"
}

@test "once said with its checks unknown, a later look at a trial commit's checks GitHub cannot read takes one read, not team-ci-wait's grace" {
  holds_until 30
  thread_poster
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  # From the alert's look on, GitHub answers no read of the trial commit's checks.
  answer 20 "checks-${t1:0:7}" fail
  pr_at 31 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(kind_events trial-unmarked | jq -r .checks)" unknown
  # The alert's look keeps its grace, 4 looks of reads; each later look reads once, 30 s apart:
  # looks 0 to 20 unmarked, then 25 to 29.
  assert_equal "$(land_log | wc -l)" 26
}

@test "no alert before 10 minutes of looks with the same reason: a changed reason starts the count again" {
  # Reason A at looks 0 to 9, reason B at looks 10 to 29: 30 looks unmarked, never 20 with one
  # reason.
  holds_until 30 "GitHub cannot be read: gh pr view: error connecting to api.github.com"
  stub_script sleep <<EOS
n=\$(cat "$GH_DIR/look")
((n < 60)) || exit 99
echo \$((n + 1)) >"$GH_DIR/look"
((n + 1 != 10)) || echo "GitHub has not worked out yet whether PR #5 conflicts with its base; try again in a minute" >"$GH_DIR/hold-reason"
echo \$((\$(cat "\$TEAM_GITHUB_CLOCK") + \$1)) >"\$TEAM_GITHUB_CLOCK"
EOS
  thread_poster
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test completed success)"
  pr_at 31 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(land_log | wc -l)" 30
  assert_equal "$(land_log | cut -f 5 | uniq -c | awk '{print $1}' | paste -sd ' ')" "10 20"
  [[ ! -e $GH_DIR/thread-posts ]]
  assert_equal "$(kind_events trial-unmarked)$(kind_events trial-marked)" ""
}

@test "an alert while the other checks still run logs them pending, and once more when a later look shows them green, with no second post" {
  holds_until 26
  thread_poster
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  trial_checks 23 "$t1" "$(check_run test completed success)"
  pr_at 27 MERGED
  run_bin team-land --task T14 "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(grep -c '^T14 --file ' "$GH_DIR/thread-posts")" 1
  assert_contains "$(cat "$GH_DIR/thread-posts")" "still pending: test"
  assert_equal "$(kind_events trial-unmarked | jq -r .checks | paste -sd ' ')" "pending passed"
  assert_equal "$(kind_events trial-marked | wc -l)" 1
  # Without --task the alert is said on stdout alone.
  echo 0 >"$GH_DIR/look"
  rm "$GH_DIR/thread-posts" "$TEAM_HOME/ledger.jsonl"
  stub_script team-review-status <<SH
if ((\$(cat "$GH_DIR/look") < 22)); then echo "team-review-status: GitHub cannot be read" >&2; exit 75; fi
SH
  pr_at 27 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(grep -c "has had no agent-review on its merge queue trial commit 5e5e5e5 for 10 minutes" <<<"$output")" 1
  [[ ! -e $GH_DIR/thread-posts && ! -s $TEAM_HOME/ledger.jsonl ]]
}

@test "at the deadline the reason says where the PR was at the last look: not shown in the queue, or GitHub unread" {
  pr_at 0 OPEN
  answer 1 pr fail
  TEAM_LAND_DEADLINE_SECONDS=0 run_bin team-land "$url" "$head"
  assert_equal "$status" 75
  assert_equal "$(end_json)" "[\"waiting\",null,\"$url is not shown in the merge queue after 0 minutes: run team-land again to go on waiting\",[]]"
  # The first look reads the queued PR; the deadline, 10 seconds on, which the stub sleep really
  # waits so a slow first look stays ahead of it, comes on a look GitHub does not answer.
  rm "$GH_DIR"/pr.*
  pr_at 0 OPEN none
  answer 1 pr fail
  local real_sleep
  real_sleep=$(PATH=/usr/bin:/bin command -v sleep)
  stub_script sleep <<EOF
echo \$((\$(cat "$GH_DIR/look") + 1)) >"$GH_DIR/look"
exec "$real_sleep" 10
EOF
  TEAM_LAND_DEADLINE_SECONDS=10 run_bin team-land "$url" "$head"
  assert_equal "$status" 75
  assert_equal "$(ended_at)" 1
  assert_equal "$(end_json)" "[\"waiting\",null,\"GitHub could not be read at the last look, so whether $url is in the merge queue is not known, after 0 minutes: run team-land again to go on waiting\",[]]"
}

@test "refused, exit 1, with nothing enqueued: a head that is not the PR's, a closed PR, a PR GitHub cannot read, and an enqueue GitHub refuses" {
  PR_HEAD=$t2 pr_at 0 OPEN
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" "[\"refused\",null,\"the head of $url is 6f6f6f6, not a1b2c3d: nothing enqueued\",[]]"
  pr_at 0 CLOSED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" "[\"refused\",null,\"$url is closed: nothing enqueued\",[]]"
  answer 0 pr fail
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" '["refused",null,"GitHub cannot be read: gh api graphql: error connecting to api.github.com: nothing enqueued",[]]'
  answer 0 pr '{"data": {"repository": {"pullRequest": null}}}'
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" '["refused",null,"GitHub cannot be read: gh api graphql: no such pull request: nothing enqueued",[]]'
  assert_equal "$(enqueues)" ""
  # GitHub refuses the enqueue where gh pr merge would turn auto-merge on: checks still pending.
  pr_at 0 OPEN
  answer 0 enqueue "refuse: Required status check \"test\" is expected."
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" '["refused",null,"GitHub refused to enqueue https://github.com/owner/proj/pull/5 at a1b2c3d: Required status check \"test\" is expected.",[]]'
  assert_equal "$(ended_at)" 0
  assert_equal "$(posted_on)" ""
}

@test "a worker session is refused before anything is read, and a malformed command line exits 2" {
  pr_at 0 OPEN
  local role
  for role in planner builder reviewer ops; do
    AGENT_TEAM_ROLE=$role run_bin team-land "$url" "$head"
    assert_equal "$status" 1
    assert_equal "$output" "team-land: a $role session lands no PR: that is the coordinator's; send it your message"
  done
  run_bin team-land "$url"
  assert_equal "$status" 2
  run_bin team-land "$url" a1b2c3d
  assert_equal "$status" 2
  assert_contains "$output" "the head is a full 40-hex commit sha"
  run_bin team-land https://github.com/owner/proj/issues/5 "$head"
  assert_equal "$status" 2
  run_bin team-land https://github.com/other/repo/pull/5 "$head"
  assert_equal "$status" 1
  assert_contains "$output" "other/repo is no registered project's repo"
  [[ ! -e $GH_DIR/calls ]]
  # The coordinator's own session lands.
  pr_at 0 MERGED
  AGENT_TEAM_ROLE=coordinator run_bin team-land "$url" "$head"
  assert_equal "$status" 0
}

@test "on the project whose agent-review the reviewer App posts, each trial commit gets the App's check run, a failed revoke aside" {
  # A code checkout whose origin is the project's, in place of setup's bare copy of bin/.
  rm -r "${CODE_CHECKOUT:?}"
  unset CODE_CHECKOUT
  code_checkout
  git -C "${CODE_CHECKOUT:?}" remote set-url origin git@github.com:owner/proj.git
  review_app_on
  poster team-review-status "" 1
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  pr_at 2 OPEN "$t2"
  trial_checks 2 "$t2" "$(check_run test in_progress)"
  pr_at 4 MERGED
  # The second post's token revoke fails after the check run's id: posted all the same.
  stub_script team-review-check <<'SH'
if [[ $3 == 5e5e5e5* ]]; then echo 4242; exit 0; fi
echo 4243
echo "team-review-check: the installation token could not be revoked: HTTP 500" >&2
exit 1
SH
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_equal "$(posted_on team-review-check)" "--merge-group $url $t1
--merge-group $url $t2"
  assert_equal "$(posted_on team-review-status)" ""
  assert_contains "$output" "team-land: posted agent-review success on the trial commit 5e5e5e5 as the reviewer App's check run 4242"
  assert_contains "$output" "team-land: posted agent-review success on the trial commit 6f6f6f6 as the reviewer App's check run 4243, but the installation token could not be revoked: HTTP 500"
}

@test "a project bin/lib/review-app-repos lists, with the App on, gets the App's check run on each trial commit; one it does not list keeps the status" {
  review_app_on
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  pr_at 2 MERGED
  # Listed in another case: the list is matched in any case.
  review_app_lists Owner/Proj
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_equal "$(posted_on team-review-check)" "--merge-group $url $t1"
  assert_equal "$(posted_on team-review-status)" ""
  assert_contains "$output" "team-land: posted agent-review success on the trial commit 5e5e5e5 as the reviewer App's check run 4242"
  # The same landing with the list naming another repository: the commit status, as before.
  echo 0 >"$GH_DIR/look"
  rm -f "$STUB_CALLS/team-review-check.log" "$STUB_CALLS/team-review-status.log"
  review_app_lists owner/other
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_equal "$(posted_on team-review-status)" "--merge-group $url $t1"
  assert_equal "$(posted_on team-review-check)" ""
  assert_contains "$output" "team-land: set agent-review success on the trial commit 5e5e5e5"
}

@test "a PR found merged at another head than the one it lands is refused, never reported merged at that head" {
  pr_at 0 OPEN "$t1"
  trial_checks 0 "$t1" "$(check_run test in_progress)"
  PR_HEAD=$t2 pr_at 1 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(end_json)" "[\"refused\",null,\"$url was merged at 6f6f6f6, not at the head a1b2c3d this run lands: check it on GitHub\",[]]"
}

@test "through the real team-ci-wait, a replaced trial run is cancelled after two looks, and not after one, and only once" {
  pr_at 0 OPEN "$t2"
  trial_checks 0 "$t2" "$(check_run test in_progress)"
  merge_runs 0 "$(merge_run 11 5 "$t1")" "$(merge_run 12 5 "$t2")"
  queued 0 "$t2"
  pr_at 4 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(cancels)" "1 11"
  assert_contains "$output" "cancelled the trial run 11 of #5: the merge queue replaced its trial commit 5e5e5e5"
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  run_bin team-ci-wait --cancel-replaced "$BATS_TEST_TMPDIR/replaced.json" "$url"
  assert_equal "$status" 2
  assert_contains "$output" "--cancel-replaced goes with a wait on a --merge-group trial commit"
}

@test "a live entry's run is never cancelled, also when its entry shows only after a look that listed it" {
  merge_runs 0 "$(merge_run 12 5 "$t2")"
  queued 0 none
  queued 1 none "$t2"
  land_on_looks 5
  assert_equal "$(cancels)" ""
  # Each look lists the runs before it reads the queue.
  assert_equal "$(looks | head -n 4 | tr '\n' ' ')" "list queue list queue "
}

# A head that landed is behind the base's tip, or is the tip. A dropped commit built on the tip is
# ahead of it.
@test "a run whose head is on the base is left alone, its tip included, and one ahead of it is cancelled" {
  local tip=1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f1f ahead=2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a
  merge_runs 0 "$(merge_run 11 5 "$t1")" "$(merge_run 13 4 "$merge")" "$(merge_run 15 3 "$tip")" \
    "$(merge_run 16 2 "$ahead")"
  ON_BASE=$merge AT_BASE=$tip AHEAD=$ahead queued 0 "$t2"
  land_on_looks 3
  assert_equal "$(cancels)" $'1 11\n1 16'
}

@test "a run found replaced, then live, waits two looks again" {
  merge_runs 0 "$(merge_run 11 5 "$t1")"
  queued 0 "$t2"
  queued 1 "$t1"
  queued 2 "$t2"
  land_on_looks 5
  assert_equal "$(cancels)" "3 11"
}

@test "a cancel GitHub's rate limit refused is sent again by a later look" {
  merge_runs 0 "$(merge_run 11 5 "$t1")"
  queued 0 "$t2"
  answer 0 cancel-11 "refuse: You have exceeded a secondary rate limit. (HTTP 403)"
  answer 2 cancel-11 '{}'
  land_on_looks 10
  assert_equal "$(cancels | cut -d' ' -f2 | tr '\n' ' ')" "11 11 "
  assert_equal "$(grep -c "could not be cancelled" <<<"$output")" 0
  assert_equal "$(grep -c "cancelled the trial run 11 of #5" <<<"$output")" 1
}

@test "a run of another base's queue, one of another event and one that ended are left alone" {
  merge_runs 0 "$(merge_run 11 5 "$t1" '.head_branch |= sub("/dev/"; "/dev/next/")')" \
    "$(merge_run 13 5 "$t1" '.event = "pull_request"')" \
    "$(merge_run 14 5 "$t1" '.status = "completed"')" \
    "$(merge_run 15 5 "$t1" '.status = "queued"')"
  queued 0 "$t2"
  land_on_looks 3
  assert_equal "$(cancels)" "1 15"
}

@test "with no trial run live, a look lists the runs and reads nothing more" {
  merge_runs 0 "$(merge_run 14 5 "$t1" '.status = "completed"')"
  land_on_looks 3
  assert_equal "$(looks | tr '\n' ' ')" "list list list "
}

@test "a failed list leaves the landing's outcome as it was" {
  answer 0 merge-runs fail
  land_on_looks 3
  assert_equal "$(cancels)" ""
  assert_equal "$(grep -c "the merge queue's runs cannot be read: .*error connecting.*; no run is cancelled" <<<"$output")" 1
}

@test "a failed or partial read of the queue cancels nothing, and the two looks start again" {
  local look=1 bad whole='"entries": {"pageInfo": {"hasNextPage": false}, "nodes": []}'
  merge_runs 0 "$(merge_run 11 5 "$t1")"
  queued 0 "$t2"
  # A good look between each two bad ones: none of them is the second of two in a row.
  for bad in fail \
    "{\"errors\": [{\"message\": \"x\"}], \"data\": {\"repository\": {\"mergeQueue\": {$whole}, \"ref\": {\"h0\": {\"status\": \"DIVERGED\"}}}}}" \
    '{"data": {"repository": {"mergeQueue": {"entries": {"pageInfo": {"hasNextPage": true}, "nodes": []}}, "ref": {"h0": {"status": "DIVERGED"}}}}}' \
    '{"data": {"repository": {"mergeQueue": null, "ref": {"h0": {"status": "DIVERGED"}}}}}' \
    "{\"data\": {\"repository\": {\"mergeQueue\": {$whole}, \"ref\": null}}}" \
    "{\"data\": {\"repository\": {\"mergeQueue\": {$whole}, \"ref\": {}}}}" \
    '{}'; do
    answer "$look" queue "$bad"
    queued $((look + 1)) "$t2"
    look=$((look + 2))
  done
  land_on_looks $((look + 2))
  assert_equal "$(cancels)" "$look 11"
  assert_equal "$(grep -c "the merge queue of dev cannot be read: .*; no run is cancelled" <<<"$output")" 1
  assert_equal "$(grep -c "the merge queue of dev was not read whole; no run is cancelled" <<<"$output")" 6
}

@test "a refused cancel leaves the outcome as it was, is said once and is not sent again" {
  merge_runs 0 "$(merge_run 11 5 "$t1")"
  queued 0 "$t2"
  answer 0 cancel-11 "refuse: Cannot cancel a workflow run that is completed. (HTTP 409)"
  land_on_looks 5
  assert_equal "$(cancels)" "1 11"
  assert_equal "$(grep -c "the replaced trial run 11 of #5 could not be cancelled: .*(HTTP 409)" <<<"$output")" 1
}

@test "a rerun attempt is cancelled again" {
  merge_runs 0 "$(merge_run 11 5 "$t1")"
  merge_runs 3 "$(merge_run 11 5 "$t1" '.run_attempt = 2')"
  queued 0 "$t2"
  land_on_looks 7
  assert_equal "$(cancels)" $'1 11\n4 11'
}

# A dropped connection, a server's error, a timeout and a throttle say nothing of the run.
@test "a cancel that failed for a passing reason is sent again by a later look, its failure said once" {
  merge_runs 0 "$(merge_run 11 5 "$t1")"
  queued 0 "$t2"
  answer 0 cancel-11 fail
  answer 2 cancel-11 "refuse: Server Error (HTTP 502)"
  answer 3 cancel-11 "refuse: Request Timeout (HTTP 408)"
  answer 4 cancel-11 "refuse: Too Many Requests (HTTP 429)"
  answer 5 cancel-11 '{}'
  land_on_looks 10
  assert_equal "$(cancels | tr '\n' ',')" "1 11,2 11,3 11,4 11,5 11,"
  assert_equal "$(grep -c "could not be cancelled" <<<"$output")" 1
  assert_equal "$(grep -c "cancelled the trial run 11 of #5" <<<"$output")" 1
}

@test "two looks at once do not cancel" {
  # The looks move on, the clock does not.
  stub_script sleep <<SLEEP
echo \$((\$(cat "$GH_DIR/look") + 1)) >"$GH_DIR/look"
SLEEP
  merge_runs 0 "$(merge_run 11 5 "$t1")"
  queued 0 "$t2"
  land_on_looks 3
  assert_equal "$(cancels)" ""
}

@test "a dropped PR's trial run is cancelled before the landing ends" {
  ci_wait_ends
  pr_at 0 OPEN "$t1"
  pr_at 2 OPEN '' RMQE_new "failed checks"
  merge_runs 0 "$(merge_run 11 5 "$t1")"
  queued 0 "$t1"
  queued 2 none
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_contains "$(end_json)" '["dequeued",null,"failed checks'
  assert_equal "$(cancels)" "3 11"
  assert_equal "$(ended_at)" 3
}

@test "with the real team-review-status, a trial commit that is the reviewed head merged cleanly gets the status and the PR lands; one that is not gets none and leaves the queue" {
  ln -f "$BATS_RUN_TMPDIR/shared/bin/team-review-status" "$CODE_CHECKOUT/bin/team-review-status"
  queue_repo proj
  land_gh
  jq -cn --arg url "$url" --arg head "$QUEUE_HEAD" '
    {task: "T9", event: "opened", project: "proj"},
    {task: "T9", event: "pr", url: $url, project: "proj", head: $head},
    {task: "T9", event: "review", verdict: "pass", head: $head, ts: "2026-11-14T09:00:00Z"}' >>"$TEAM_HOME/ledger.jsonl"
  head=$QUEUE_HEAD
  local trial bad
  trial=$(trial_commit "$QUEUE_BASE" "$QUEUE_HEAD")
  # team-review-status reads the entry through its own query, whose answer names the base too.
  entry_at() {
    answer "$1" pr "$(jq -c --arg base "$QUEUE_BASE" '.data.repository.pullRequest.mergeQueueEntry.baseCommit = {oid: $base}' "$GH_DIR/pr.$1")"
  }
  pr_at 0 OPEN "$trial"
  entry_at 0
  trial_checks 0 "$trial" "$(check_run test in_progress)"
  pr_at 2 MERGED
  run_bin team-land "$url" "$head"
  assert_equal "$status" 0
  assert_equal "$(end_json)" "[\"merged\",\"$merge\",null,[]]"
  assert_contains "$output" "team-land: set agent-review success on the trial commit ${trial:0:7}"
  assert_equal "$(grep -c "^api --method " "$GH_DIR/calls")" 1
  grep -Fxq "api --method description=the merge queue's clean merge of the reviewed head ${QUEUE_HEAD:0:7}" "$GH_DIR/calls"
  # A trial commit that holds more than the merge: no status, and the PR is taken out of the
  # queue, naming it.
  echo 0 >"$GH_DIR/look"
  rm "$GH_DIR"/pr.* "$GH_DIR/calls"
  bad=$(trial_commit "$QUEUE_BASE" "$QUEUE_HEAD" "$QUEUE_HEAD")
  pr_at 0 OPEN "$bad"
  entry_at 0
  run_bin team-land "$url" "$head"
  assert_equal "$status" 1
  assert_equal "$(dequeues)" "-f pr=PR_kwDOtest5"
  assert_equal "$(end_json)" "[\"dequeued\",null,\"agent-review was not posted on the trial commit ${bad:0:7}: ${bad:0:7} changes more than the merge of its parents; nothing set\",[]]"
  if grep "^api --method " "$GH_DIR/calls"; then return 1; fi
}
