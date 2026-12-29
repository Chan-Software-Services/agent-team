#!/usr/bin/env bats
# team-catch-up: makes a clean merge of the base onto a task's reviewed, green PR head in the
# project's primary checkout, pushes it as a fast-forward, sets agent-review on it and logs
# caught-up; and the library's base-merge checks it and team-merge share (base_merge,
# clean_base_merges). proj's origin and primary checkout are real; GitHub is the stub gh, which
# shows origin's tip of PR #5's branch as its head.

load helpers/common

setup() {
  sandbox
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[proj]
repo = "owner/proj"
path = "projects/proj"
base = "dev"
delivery = "direct-pr"
merge_method = "squash"
required_checks = ["test"]
task_dir = ".scratch/task"
docs = []
toolkits = []

[proj.pool]
provider = "git"
slots = ["slots/proj/1", "slots/proj/2"]
TOML
  # The content scanner's values files for this registry, so agent-review's description gets past
  # the scan.
  scan_values_empty
  primary=$(make_repo proj dev)
  # The primary checkout's own identity, which every worktree of it commits with.
  git -C "${primary:?}" config user.name "Proj Builder"
  git -C "${primary:?}" config user.email builder@example.invalid
  export PROJ_ORIGIN=$BATS_TEST_TMPDIR/origin/proj.git GH_DIR=$BATS_TEST_TMPDIR/gh
  mkdir -p "$GH_DIR"
  url=https://github.com/owner/proj/pull/5 branch=feat/T14-tooling
  git -C "${primary:?}" checkout -q -b "$branch"
  commit_file "$primary" src/tool.py "tool"
  git -C "${primary:?}" push -q origin "$branch"
  git -C "${primary:?}" checkout -q dev
  head=$(git -C "${primary:?}" rev-parse "$branch")
  green_pr
  stub_gh
  event T14 opened '{project: "proj", path: "feature", type: "feat", title: "The tooling",
    branch: "feat/T14-tooling", base: "dev", base_sha: "0123456", worktree: "/w/1"}'
  event T14 pr "{url: \"$url\", head: \"$head\", project: \"proj\"}"
  review "$head" pass
}

# commit_file <checkout> <path> <content> [<message>]: commit <content> as <path>.
commit_file() {
  mkdir -p "$(dirname "$1/$2")"
  echo "$3" >"$1/$2"
  git -C "${1:?}" add "$2"
  git -C "${1:?}" commit -q -m "${4:-feat: change $2}"
}

# event <task> <kind> [<jq object of more fields>]
event() {
  jq -cn --arg t "$1" --arg e "$2" "{ts: \"2026-10-22T02:00:00Z\", task: \$t, event: \$e} + (${3:-{\}})" \
    >>"$TEAM_HOME/ledger.jsonl"
}

# review <head> <verdict>
review() {
  event T14 review "{verdict: \"$2\", head: \"$1\"}"
}

# Another task's merge lands on origin's dev, changing <path> (default src/other.py); prints it.
base_moves() {
  push_to_dev "$PROJ_ORIGIN" "${1:-src/other.py}"
}

# PR #5 as GitHub shows it, open on dev with every check green; edit $GH_DIR's files to break one.
green_pr() {
  jq -n --arg branch "$branch" '{number: 5, state: "OPEN", baseRefName: "dev", headRefName: $branch,
    changedFiles: 1}' >"$GH_DIR/pr.json"
  echo '[
    {"name": "test", "bucket": "pass", "state": "SUCCESS"},
    {"name": "lint", "bucket": "pass", "state": "SUCCESS"},
    {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}
  ]' >"$GH_DIR/checks.json"
  echo '[{"name": "lint", "bucket": "pass", "state": "SUCCESS"}]' >"$GH_DIR/required.json"
  echo '{"name": "dev", "protection": {"required_status_checks": {"contexts": ["lint"]}}}' >"$GH_DIR/branch.json"
  echo '[]' >"$GH_DIR/rules.json"
}

# gh answers from $GH_DIR, PR #5's head origin's tip of its branch; a read of the head alone shows
# the PR's first head while $GH_DIR/lag counts down, as GitHub may for a moment after a push. A
# status POST is kept in $GH_DIR/statuses, or refused once $GH_DIR/refuse exists. The head's
# agent-review check runs and commit statuses, read only with the reviewer App on, are none. dev's
# rulesets' rules are $GH_DIR/rules.json, ruleset <id> $GH_DIR/ruleset-<id>.json.
stub_gh() {
  echo "$head" >"$GH_DIR/first-head"
  stub_script gh <<'EOF'
tip=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/feat/T14-tooling")
case "$*" in
  "pr view 5 --repo owner/proj --json headRefOid --jq .headRefOid")
    lag=$(cat "$GH_DIR/lag" 2>/dev/null || echo 0)
    if ((lag > 0)); then
      echo $((lag - 1)) >"$GH_DIR/lag"
      cat "$GH_DIR/first-head"
    else
      echo "$tip"
    fi ;;
  "pr view 5 --repo owner/proj --json "*) jq --arg tip "$tip" '.headRefOid = $tip' "$GH_DIR/pr.json" ;;
  "pr checks 5 --repo owner/proj --required "*) cat "$GH_DIR/required.json" ;;
  "pr checks 5 --repo owner/proj "*) cat "$GH_DIR/checks.json" ;;
  "api repos/owner/proj/compare/"*) echo 1 ;;
  "api repos/owner/proj/branches/dev") cat "$GH_DIR/branch.json" ;;
  "api repos/owner/proj/rules/branches/dev --paginate") cat "$GH_DIR/rules.json" ;;
  "api repos/owner/proj/rulesets/"*) cat "$GH_DIR/ruleset-${2##*/}.json" ;;
  "api --method POST repos/owner/proj/statuses/"*)
    if [[ -e $GH_DIR/refuse ]]; then echo "HTTP 422: Unprocessable Entity" >&2; exit 1; fi
    jq -cn '$ARGS.positional' --args -- "$@" >>"$GH_DIR/statuses"
    echo '{}' ;;
  "api repos/owner/proj/commits/"*"/check-runs?check_name=agent-review&filter=latest&per_page=100")
    echo '{"total_count": 0, "check_runs": []}' ;;
  "api repos/owner/proj/commits/"*"/status") echo '{"state": "pending", "statuses": []}' ;;
  *) echo "unplanned gh call: $*" >&2; exit 1 ;;
esac
EOF
}

# The state a run must leave alone: origin's branch, the primary checkout's refs, HEAD, index and
# working tree, and every worktree of it.
state() {
  git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch"
  git -C "${primary:?}" for-each-ref refs/heads refs/tags
  git -C "${primary:?}" rev-parse HEAD
  git -C "${primary:?}" status --porcelain=v1 --untracked-files=all
  git -C "${primary:?}" worktree list --porcelain
  local wt
  for wt in $(git -C "${primary:?}" worktree list --porcelain | sed -n 's/^worktree //p'); do
    git -C "${wt:?}" status --porcelain=v1 --untracked-files=all
  done
}

# Run team-catch-up T14 expecting a refusal: exit <status> (default 1), stdout empty, stderr
# holding each line given, nothing pushed, set or logged.
refused() {
  local before ledger
  before=$(state) ledger=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-catch-up T14
  assert_equal "$output" ""
  local line
  for line in "$@"; do assert_contains "$stderr" "$line"; done
  assert_equal "$(state)" "$before"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$ledger"
  [[ ! -e $GH_DIR/statuses ]]
}

# Run the library's <function> with <arguments>: library <function> <arguments>...
library() {
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; "${@:2}"' _ "$REPO_ROOT" "$@"
}

@test "a clean catch-up merges the base onto the reviewed head, pushes it, sets agent-review and logs caught-up" {
  local base wt merge before
  base=$(base_moves)
  # A builder's worktree on the branch, which the run must not touch.
  wt=$BATS_TEST_TMPDIR/builder
  git -C "${primary:?}" worktree add -q "$wt" "$branch"
  echo "half done" >"$wt/wip.txt"
  before=$(git -C "${primary:?}" for-each-ref refs/heads; git -C "${primary:?}" rev-parse HEAD
    git -C "${primary:?}" status --porcelain=v1; git -C "${wt:?}" rev-parse HEAD; git -C "${wt:?}" status --porcelain=v1)

  run_bin -0 --separate-stderr team-catch-up T14
  merge=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  [[ $merge != "$head" ]]
  assert_equal "${lines[-2]}" "$merge"
  assert_equal "${lines[-1]}" "next: arm team-next T14 --ci with Bash run_in_background: it waits on the checks of the merge ${merge:0:7} and then merges what was reviewed at ${head:0:7}, or says what holds the merge"
  assert_contains "$output" "merged dev ${base:0:7} cleanly onto ${head:0:7} as ${merge:0:7} and pushed it to $branch"

  # The merge: the head and origin's dev as parents, git's own message, the checkout's identity.
  assert_equal "$(git --git-dir="${PROJ_ORIGIN:?}" rev-list --parents -n 1 "$merge")" "$merge $head $base"
  assert_equal "$(git --git-dir="${PROJ_ORIGIN:?}" log -1 --format=%B "$merge")" "Merge remote-tracking branch 'origin/dev' into $branch"
  assert_equal "$(git --git-dir="${PROJ_ORIGIN:?}" log -1 --format='%an <%ae>|%cn <%ce>' "$merge")" \
    "Proj Builder <builder@example.invalid>|Proj Builder <builder@example.invalid>"
  assert_equal "$(git --git-dir="${PROJ_ORIGIN:?}" show "$merge:src/tool.py")" tool
  [[ -n $(git --git-dir="${PROJ_ORIGIN:?}" show "$merge:src/other.py") ]]

  # agent-review on the merge, through team-review-status.
  assert_equal "$(cat "$GH_DIR/statuses")" \
    "$(jq -cn --arg m "$merge" --arg d "clean merge of dev ${base:0:7} onto ${head:0:7}, reviewed" \
      '["api", "--method", "POST", "repos/owner/proj/statuses/\($m)", "-f", "state=success", "-f", "context=agent-review", "-f", "description=\($d)"]')"
  assert_contains "$stderr" "agent-review success on owner/proj@$merge"

  # caught-up, with the reviewed head, the merge and the base merged.
  assert_equal "$(jq -c 'select(.event == "caught-up") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg url "$url" --arg from "$head" --arg m "$merge" --arg b "$base" \
      '{task: "T14", event: "caught-up", url: $url, from: $from, head: $m, base: $b}')"
  run_bin -0 team-log --check

  # No branch, HEAD, index or worktree of the primary checkout changed.
  assert_equal "$(git -C "${primary:?}" for-each-ref refs/heads; git -C "${primary:?}" rev-parse HEAD
    git -C "${primary:?}" status --porcelain=v1; git -C "${wt:?}" rev-parse HEAD; git -C "${wt:?}" status --porcelain=v1)" "$before"

}

@test "GitHub still showing the old head for a moment after the push is waited out" {
  base_moves >/dev/null
  echo 2 >"$GH_DIR/lag"
  run_bin -0 --separate-stderr team-catch-up T14
  assert_equal "$(cat "$GH_DIR/lag")" 0
  [[ -s $GH_DIR/statuses ]]
  assert_equal "$(jq -c 'select(.event == "caught-up") | .head' "$TEAM_HOME/ledger.jsonl" | wc -l)" 1
}

@test "an agent-review that cannot be set is said with its command; the pushed merge is still logged, exit 1" {
  local merge base
  base=$(base_moves)
  touch "$GH_DIR/refuse"
  run_bin -1 --separate-stderr team-catch-up T14
  merge=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  [[ $merge != "$head" ]]
  assert_contains "$stderr" "team-catch-up: pushed ${merge:0:7} to $branch, but setting agent-review on it failed: team-review-status: GitHub refused the status on owner/proj@$merge"
  assert_contains "$stderr" "run: team-review-status $url $merge success 'clean merge of dev ${base:0:7} onto ${head:0:7}, reviewed'"
  assert_equal "$(jq -c 'select(.event == "caught-up") | .head' "$TEAM_HOME/ledger.jsonl")" "\"$merge\""

  # When GitHub never shows the merge as the head, the wait ends too.
  rm "$GH_DIR/refuse"
  base_moves src/third.py >/dev/null
  review "$merge" pass
  echo 99 >"$GH_DIR/lag" && echo "$merge" >"$GH_DIR/first-head"
  export TEAM_CATCH_UP_WAIT=1
  run_bin -1 --separate-stderr team-catch-up T14
  assert_contains "$stderr" "but setting agent-review on it failed: GitHub still shows ${merge:0:7} as the head of $url after 1s"
  assert_equal "$(jq -c 'select(.event == "caught-up")' "$TEAM_HOME/ledger.jsonl" | wc -l)" 2
}

@test "a merge that conflicts makes nothing, naming the files and the builder's step" {
  base_moves src/tool.py >/dev/null
  refused "team-catch-up: $url conflicts with dev on src/tool.py: the holder merges it (builder-merge-base), then a rereview"
}

@test "a head that holds the base already is nothing to merge, and changes nothing" {
  local before
  before=$(state)
  run_bin -0 --separate-stderr team-catch-up T14
  assert_equal "$output" "team-catch-up: $url holds dev already; nothing to merge"
  assert_equal "$(state)" "$before"
  [[ $(jq -c 'select(.event == "caught-up")' "$TEAM_HOME/ledger.jsonl") == "" ]]
  [[ ! -e $GH_DIR/statuses ]]
}

@test "a head that holds the base already and lacks a required check is refused, naming it, since no merge brings it" {
  echo '{"name": "dev", "protection": {"required_status_checks": {"contexts": ["lint", "CodeQL"]}}}' >"$GH_DIR/branch.json"
  refused "team-catch-up: $url holds dev already, so no merge brings the required check CodeQL it lacks: a rerun of its workflow on the head, or a push, does"
}

@test "a head whose latest review did not pass on it exactly is refused" {
  base_moves >/dev/null
  review "$head" findings
  refused "team-catch-up: T14 cannot catch up PR #5, so nothing changed:" \
    "  the latest review of T14 (of ${head:0:7}) found something, not a pass: fix and review it first"

  review 1234567 pass
  refused "  the latest review of T14 passed on 1234567, not on the head ${head:0:7}: review the head first"

  # The head moved past the review: a commit pushed since.
  review "$head" pass
  local clone=$BATS_TEST_TMPDIR/moved
  git clone -q "$PROJ_ORIGIN" "$clone"
  git -C "${clone:?}" checkout -q "$branch"
  commit_file "$clone" src/tool.py "tool 2"
  git -C "${clone:?}" push -q origin "$branch"
  local moved
  moved=$(git -C "${clone:?}" rev-parse HEAD)
  refused "  the latest review of T14 passed on ${head:0:7}, not on the head ${moved:0:7}: review the head first"

  jq -c 'select(.event != "review")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  refused "  no review of T14 is logged: review the head first"
}

@test "a pass in the PR's project stands for its catch-up though another repository's review found something after it" {
  local merge
  base_moves >/dev/null
  # The pass is proj's, its reviewer's done naming a launch in proj; other's reviewer then found
  # something in its own repository.
  event T14 launch '{role: "reviewer", session: "r0000001", project: "proj"}'
  event T14 'done' '{role: "reviewer", session: "r0000001"}'
  event T14 launch '{role: "reviewer", session: "r0000002", project: "other"}'
  review 1234567 findings
  event T14 'done' '{role: "reviewer", session: "r0000002"}'
  run_bin -0 --separate-stderr team-catch-up T14
  merge=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  assert_equal "$(jq -c 'select(.event == "caught-up") | {from, head}' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg from "$head" --arg m "$merge" '{from: $from, head: $m}')"
  # proj's own findings, logged after its pass, are refused as before.
  event T14 launch '{role: "reviewer", session: "r0000003", project: "proj"}'
  review "$merge" findings
  event T14 'done' '{role: "reviewer", session: "r0000003"}'
  base_moves src/third.py >/dev/null
  rm -- "$GH_DIR/statuses"
  refused "  the latest review of T14 (of ${merge:0:7}) found something, not a pass: fix and review it first"
}

@test "a head an earlier catch-up made is caught up again on the same review, which team-state shows" {
  local first second base
  base_moves >/dev/null
  run_bin -0 --separate-stderr team-catch-up T14
  first=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")

  # The base moves again before anyone reviews the first merge: the second stands on the same
  # review.
  base=$(base_moves src/third.py)
  run_bin -0 --separate-stderr team-catch-up T14
  second=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  assert_equal "$(git --git-dir="${PROJ_ORIGIN:?}" rev-list --parents -n 1 "$second")" "$second $first $base"
  assert_contains "$output" "merged dev ${base:0:7} cleanly onto ${first:0:7} as ${second:0:7} and pushed it to $branch"
  assert_equal "${lines[-1]}" "next: arm team-next T14 --ci with Bash run_in_background: it waits on the checks of the merge ${second:0:7} and then merges what was reviewed at ${head:0:7}, or says what holds the merge"
  assert_equal "$(jq -c 'select(.event == "caught-up") | [.from, .head]' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg h "$head" --arg f "$first" --arg s "$second" '[$h, $f], [$h, $s]')"
  assert_equal "$(tail -n 1 "$GH_DIR/statuses" | jq -r '.[-1]')" "description=clean merge of dev ${base:0:7} onto ${first:0:7}, reviewed"
  run_bin -0 team-log --check

  stub_reply claude "[]"
  run_bin -0 --separate-stderr team-state T14 --json
  assert_equal "$(jq -c '.pr | [.head, .ledger_head, .head_moved, .caught_up]' <<<"$output")" \
    "$(jq -cn --arg s "$second" --arg h "$head" '[$s, $h, true, true]')"

  # A review of the caught-up head that found something stands for it, not the one before.
  base_moves src/fourth.py >/dev/null
  review "$second" findings
  rm "$GH_DIR/statuses"
  refused "  the latest review of T14 (of ${second:0:7}) found something, not a pass: fix and review it first"
}

@test "a head a caught-up event names is refused when git shows its merge is not clean" {
  local clone=$BATS_TEST_TMPDIR/evil evil
  base_moves >/dev/null
  git clone -q "$PROJ_ORIGIN" "$clone"
  git -C "${clone:?}" checkout -q "$branch"
  git -C "${clone:?}" merge -q --no-ff --no-commit origin/dev >/dev/null 2>&1
  echo evil >"$clone/evil.txt"
  git -C "${clone:?}" add evil.txt
  git -C "${clone:?}" commit -q -m "Merge remote-tracking branch 'origin/dev' into $branch"
  git -C "${clone:?}" push -q origin "$branch"
  evil=$(git -C "${clone:?}" rev-parse HEAD)
  event T14 caught-up "{url: \"$url\", from: \"$head\", head: \"$evil\", base: \"$head\"}"
  base_moves src/third.py >/dev/null
  refused "team-catch-up: the head ${evil:0:7} does not stand on the review of ${head:0:7}, which team-catch-up made it from: ${evil:0:7} changes more than the merge of its parents"
}

@test "a red or pending required check, a closed PR or another base is refused with every reason at once, a missing check named in none" {
  base_moves >/dev/null
  echo '[
    {"name": "test", "bucket": "pending", "state": "PENDING"},
    {"name": "docs", "bucket": "fail", "state": "FAILURE"}
  ]' >"$GH_DIR/checks.json"
  jq '.state = "CLOSED" | .baseRefName = "main"' "$GH_DIR/pr.json" >"$GH_DIR/pr.next" && mv "$GH_DIR/pr.next" "$GH_DIR/pr.json"
  refused "team-catch-up: T14 cannot catch up PR #5, so nothing changed:" \
    "  PR #5 is closed, not open" \
    "  PR #5 targets main, not proj's base dev" \
    "  required check test has not passed on the head" \
    "  checks failing on the head: docs" \
    "  checks pending on the head: test"
  # A check missing on the head is no reason of its own: the merge's checks bring it.
  [[ $stderr != *lint* ]]
}

@test "a head lacking only checks the base newly requires is caught up, naming each check its merge must bring" {
  local base merge
  base=$(base_moves)
  # dev's protection and a ruleset now require CodeQL and Analyze (python), which no run made on
  # the head, since only a commit pushed after the base required them gets them.
  echo '{"name": "dev", "protection": {"required_status_checks": {"contexts": ["lint", "CodeQL"]}}}' >"$GH_DIR/branch.json"
  echo '[{"type": "required_status_checks", "ruleset_id": 42, "parameters": {"required_status_checks": [
    {"context": "Analyze (python)", "integration_id": 15368}]}}]' >"$GH_DIR/rules.json"
  echo '{"id": 42, "name": "dev", "bypass_actors": []}' >"$GH_DIR/ruleset-42.json"
  run_bin -0 --separate-stderr team-catch-up T14
  merge=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  [[ $merge != "$head" ]]
  assert_contains "$output" "merged dev ${base:0:7} cleanly onto ${head:0:7} as ${merge:0:7} and pushed it to $branch"
  assert_contains "$output" "team-catch-up: the head lacked the required checks Analyze (python) and CodeQL, which the checks of the merge ${merge:0:7} must bring: team-merge refuses it while one is missing"
  assert_equal "${lines[-2]}" "$merge"
  [[ -s $GH_DIR/statuses ]]
  assert_equal "$(jq -c 'select(.event == "caught-up") | [.from, .head, .base]' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --args '$ARGS.positional' "$head" "$merge" "$base")"
  # One lacked check whose name holds " and " is one check, counted, not told by its text.
  base_moves src/third.py >/dev/null
  review "$merge" pass
  echo '{"name": "dev", "protection": {"required_status_checks": {"contexts": ["lint", "Build and test"]}}}' >"$GH_DIR/branch.json"
  echo '[]' >"$GH_DIR/rules.json"
  run_bin -0 --separate-stderr team-catch-up T14
  assert_contains "$output" "team-catch-up: the head lacked the required check Build and test, which the checks of the merge "
}

@test "a head lacking a newly required check is still refused while another check failed or is pending, naming it" {
  base_moves >/dev/null
  echo '{"name": "dev", "protection": {"required_status_checks": {"contexts": ["lint", "CodeQL"]}}}' >"$GH_DIR/branch.json"
  jq '.[1].bucket = "fail" | .[1].state = "FAILURE"' "$GH_DIR/checks.json" >"$GH_DIR/checks.next"
  mv "$GH_DIR/checks.next" "$GH_DIR/checks.json"
  refused "team-catch-up: T14 cannot catch up PR #5, so nothing changed:" \
    "  required check lint has not passed on the head" \
    "  checks failing on the head: lint"
  [[ $stderr != *CodeQL* ]]
  jq '.[1].bucket = "pending" | .[1].state = "PENDING"' "$GH_DIR/checks.json" >"$GH_DIR/checks.next"
  mv "$GH_DIR/checks.next" "$GH_DIR/checks.json"
  refused "team-catch-up: T14 cannot catch up PR #5, so nothing changed:" \
    "  required check lint has not passed on the head" \
    "  checks pending on the head: lint"
  [[ $stderr != *CodeQL* ]]
}

@test "a branch that moves on origin while the merge is made refuses the push, and nothing is logged" {
  base_moves >/dev/null
  # Another push lands on the branch just before this one reaches origin.
  cat >"$primary/.git/hooks/pre-push" <<EOF
#!/usr/bin/env bash
clone=\$(mktemp -d "$BATS_TEST_TMPDIR/race.XXXXXX")
git clone -q "$PROJ_ORIGIN" "\$clone"
git -C "\$clone" checkout -q "$branch"
echo race >"\$clone/race.txt"
git -C "\$clone" add race.txt
git -C "\$clone" commit -q -m "fix: a builder's push"
git -C "\$clone" push -q origin "$branch"
git -C "\$clone" rev-parse HEAD >"$BATS_TEST_TMPDIR/raced"
EOF
  chmod +x "$primary/.git/hooks/pre-push"
  local ledger
  ledger=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-catch-up T14
  assert_equal "$output" ""
  assert_contains "$stderr" "team-catch-up: $branch moved on origin while the merge was made; nothing pushed: run it again"
  assert_equal "$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")" "$(cat "$BATS_TEST_TMPDIR/raced")"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$ledger"
  [[ ! -e $GH_DIR/statuses ]]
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

@test "--pr under either owner of a moved repo catches up the PR logged under the other, with the registry under either, and caught-up carries the URL under the new" {
  proj_moved
  local registry pr
  for registry in owner/proj old-owner/proj; do
    sed -i "s#^repo = .*#repo = \"$registry\"#" "$TEAM_HOME/projects.toml"
    for pr in https://github.com/old-owner/proj/pull/5 https://github.com/owner/proj/pull/5/; do
      base_moves >/dev/null
      run_bin -0 --separate-stderr team-catch-up T14 --pr "$pr"
      assert_equal "$(jq -r 'select(.event == "caught-up") | .url' "$TEAM_HOME/ledger.jsonl" | tail -n 1)" "$url"
    done
  done
  # Four catch-ups, each logged under the new owner; gh was asked only there (its stub refuses
  # any other repo), and agent-review set there.
  assert_equal "$(jq -r 'select(.event == "caught-up") | .url' "$TEAM_HOME/ledger.jsonl" | sort -u)" "$url"
  assert_equal "$(jq -r 'select(.event == "caught-up")' "$TEAM_HOME/ledger.jsonl" | jq -s length)" 4
  assert_equal "$(jq -r '.[3] | sub("[0-9a-f]{40}$"; "<merge>")' "$GH_DIR/statuses" | uniq -c | sed 's/^ *//')" \
    "4 repos/owner/proj/statuses/<merge>"
  run_bin -1 --separate-stderr team-catch-up T14 --pr https://github.com/old-owner/proj/pull/6
  assert_contains "$stderr" "https://github.com/owner/proj/pull/6 is not one of T14's pr events:"
}

@test "--pr names one of the task's PRs; anything else is refused" {
  run_bin -1 --separate-stderr team-catch-up T14 --pr https://github.com/owner/proj/pull/6
  assert_contains "$stderr" "https://github.com/owner/proj/pull/6 is not one of T14's pr events:"
  run_bin -2 team-catch-up
  run_bin -2 team-catch-up T14 --pr
  run_bin -2 team-catch-up 14
  run_bin -1 --separate-stderr team-catch-up T15
}

@test "base_merge prints a clean merge's tree, a conflict's paths, and git's error, changing no ref" {
  local base refs
  base_moves >/dev/null
  git -C "${primary:?}" fetch -q origin
  refs=$(git -C "${primary:?}" for-each-ref)
  library base_merge "$primary" "$head" origin/dev
  assert_equal "$status" 0
  assert_equal "$(git -C "${primary:?}" cat-file -t "$output")" tree
  assert_equal "$(git -C "${primary:?}" ls-tree -r --name-only "$output" | tr '\n' ' ')" "README.md src/other.py src/tool.py "

  base_moves src/tool.py >/dev/null
  git -C "${primary:?}" fetch -q origin
  refs=$(git -C "${primary:?}" for-each-ref)
  library base_merge "$primary" "$head" origin/dev
  assert_equal "$status" 1
  assert_equal "$output" src/tool.py

  library base_merge "$primary" "$head" origin/nothing
  assert_equal "$status" 2
  assert_contains "$output" "origin/nothing"
  assert_equal "$(git -C "${primary:?}" for-each-ref)" "$refs"
}

@test "clean_base_merges holds for clean merges of the base alone, naming the first commit that is not" {
  local wt=$BATS_TEST_TMPDIR/wt from clean conflicted evil own stray
  git -C "${primary:?}" worktree add -q "$wt" "$branch"
  from=$head
  # Clean merges of the base hold, however many.
  base_moves >/dev/null
  git -C "${wt:?}" pull -q --no-rebase --no-edit origin dev
  base_moves src/more.py >/dev/null
  git -C "${wt:?}" pull -q --no-rebase --no-edit origin dev
  clean=$(git -C "${wt:?}" rev-parse HEAD)
  git -C "${primary:?}" fetch -q origin
  library clean_base_merges "$primary" "$from" "$clean" origin/dev
  assert_equal "$status" 0
  assert_equal "$output" ""
  library clean_base_merges "$primary" "$from" "$from" origin/dev
  assert_equal "$status" 0

  # A commit of the branch's own.
  commit_file "$wt" src/tool.py "tool 2"
  own=$(git -C "${wt:?}" rev-parse HEAD)
  library clean_base_merges "$primary" "$from" "$own" origin/dev
  assert_equal "$status" 1
  assert_equal "$output" "${own:0:7} is a commit of its own"

  # An "evil" merge: clean, with a change of its own folded in.
  git -C "${wt:?}" reset -q --hard "$clean"
  base_moves src/evil.py >/dev/null
  git -C "${primary:?}" fetch -q origin
  git -C "${wt:?}" merge -q --no-commit origin/dev
  echo sneaked >"$wt/src/sneaked.py"
  git -C "${wt:?}" add src/sneaked.py
  git -C "${wt:?}" commit -q --no-edit
  evil=$(git -C "${wt:?}" rev-parse HEAD)
  library clean_base_merges "$primary" "$from" "$evil" origin/dev
  assert_equal "$status" 1
  assert_equal "$output" "${evil:0:7} changes more than the merge of its parents"

  # A merge of a branch that is not the base: that branch's commit is one of its own.
  git -C "${wt:?}" reset -q --hard "$clean"
  git -C "${primary:?}" checkout -q -b stray origin/dev
  commit_file "$primary" src/stray.py stray
  git -C "${primary:?}" checkout -q dev
  git -C "${wt:?}" merge -q --no-edit --no-ff stray
  stray=$(git -C "${wt:?}" rev-parse HEAD)
  library clean_base_merges "$primary" "$from" "$stray" origin/dev
  assert_equal "$status" 1
  assert_equal "$output" "$(git -C "${primary:?}" rev-parse stray | cut -c1-7) is a commit of its own"

  # A merge whose conflict was resolved.
  git -C "${wt:?}" reset -q --hard "$clean"
  base_moves src/tool.py >/dev/null
  git -C "${primary:?}" fetch -q origin
  git -C "${wt:?}" pull -q --no-rebase --no-edit origin dev >/dev/null 2>&1 || true
  echo resolved >"$wt/src/tool.py"
  git -C "${wt:?}" add src/tool.py
  git -C "${wt:?}" commit -q --no-edit
  conflicted=$(git -C "${wt:?}" rev-parse HEAD)
  library clean_base_merges "$primary" "$from" "$conflicted" origin/dev
  assert_equal "$status" 1
  assert_equal "$output" "${conflicted:0:7} conflicted when merged"

  # A head that does not hold the one it is judged from.
  library clean_base_merges "$primary" "$own" "$clean" origin/dev
  assert_equal "$status" 1
  assert_equal "$output" "${clean:0:7} does not hold ${own:0:7}"
}

@test "refused in a worker session, whatever its role, before any read; --help and the coordinator are not" {
  worker_refused team-catch-up "catches no branch up" T14
  worker_refused team-catch-up "catches no branch up" T14 --pr "$url"
  AGENT_TEAM_ROLE=builder run_bin -0 team-catch-up --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-catch-up")"
}

@test "the coordinator's catch-up sets agent-review through team-review-status" {
  base_moves >/dev/null
  AGENT_TEAM_ROLE=coordinator AGENT_TEAM_TASK='' run_bin -0 --separate-stderr team-catch-up T14
  assert_contains "$stderr" "agent-review success on owner/proj@"
  [[ -s $GH_DIR/statuses ]]
}

# proj is the team's own project (its repo the code checkout's origin), with the reviewer App on
# and team-review-check the stub, which keeps how many caught-up events the ledger held when called.
own_app() {
  code_checkout
  git -C "${CODE_CHECKOUT:?}" remote set-url origin git@github.com:owner/proj.git
  review_app_on
  stub_script team-review-check <<'SH'
grep -c '"event":"caught-up"' "$TEAM_HOME/ledger.jsonl" >>"$STUB_FIXTURES/caught-up-at-post"
echo 4243
SH
}

@test "with the reviewer App on, a clean catch-up logs caught-up, then posts the App's check on the merge, setting no status" {
  local base merge description
  own_app
  base=$(base_moves)
  run_bin -0 --separate-stderr team-catch-up T14
  merge=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  [[ $merge != "$head" ]]
  description="clean merge of dev ${base:0:7} onto ${head:0:7}, reviewed"
  assert_equal "$(stub_calls team-review-check)" "$(jq -cn --arg url "$url" --arg m "$merge" --arg d "$description" '[$url, $m, "success", $d]')"
  assert_equal "$(cat "$STUB_FIXTURES/caught-up-at-post")" 1
  assert_contains "$stderr" "team-catch-up: posted agent-review success on ${merge:0:7} as the reviewer App's check run 4243"
  [[ ! -e $GH_DIR/statuses ]]
  assert_equal "${lines[-2]}" "$merge"
  assert_equal "$(jq -c 'select(.event == "caught-up") | .head' "$TEAM_HOME/ledger.jsonl")" "\"$merge\""

  # A check that cannot be posted is said with its command; the merge is pushed and logged, exit 1.
  stub_script team-review-check <<'SH'
echo "team-review-check: GitHub refused POST /repos/owner/proj/check-runs (HTTP 422)" >&2
exit 1
SH
  review "$merge" pass
  base=$(base_moves src/third.py)
  run_bin -1 --separate-stderr team-catch-up T14
  local next
  next=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  [[ $next != "$merge" ]]
  assert_contains "$stderr" "team-catch-up: pushed ${next:0:7} to $branch, but setting agent-review on it failed: team-review-check: GitHub refused POST /repos/owner/proj/check-runs (HTTP 422)"
  assert_contains "$stderr" "run: team-review-check $url $next success 'clean merge of dev ${base:0:7} onto ${merge:0:7}, reviewed'"
  assert_equal "$(jq -c 'select(.event == "caught-up")' "$TEAM_HOME/ledger.jsonl" | wc -l)" 2
  [[ ! -e $GH_DIR/statuses ]]
}

@test "with the reviewer App on, a project bin/lib/review-app-repos lists gets the App's check on its clean merge; one it does not list gets the status" {
  local base merge next
  # A copy of bin/ that is no checkout of proj, so proj is not the team's own: only the list holds
  # it.
  review_app_on
  review_app_lists owner/proj
  base=$(base_moves)
  run_bin -0 --separate-stderr team-catch-up T14
  merge=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  [[ $merge != "$head" ]]
  assert_equal "$(stub_calls team-review-check)" "$(jq -cn --arg url "$url" --arg m "$merge" \
    --arg d "clean merge of dev ${base:0:7} onto ${head:0:7}, reviewed" '[$url, $m, "success", $d]')"
  assert_contains "$stderr" "team-catch-up: posted agent-review success on ${merge:0:7} as the reviewer App's check run 4242"
  [[ ! -e $GH_DIR/statuses ]]

  # The list naming another repository: the next clean merge gets the commit status, as before.
  review_app_lists owner/other
  review "$merge" pass
  base_moves src/third.py >/dev/null
  run_bin -0 --separate-stderr team-catch-up T14
  next=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  [[ $next != "$merge" ]]
  assert_equal "$(stub_calls team-review-check | wc -l)" 1
  assert_contains "$stderr" "agent-review success on owner/proj@${next:0:7}"
  [[ -s $GH_DIR/statuses ]]
}

@test "with the reviewer App on, a check posted whose token was not revoked is said as posted, and the catch-up succeeds" {
  local base merge
  own_app
  stub_script team-review-check <<'SH'
echo 4243
echo "team-review-check: revoking the App's token failed: GitHub answered HTTP 500: Server Error; it expires on its own within the hour" >&2
exit 1
SH
  base=$(base_moves)
  run_bin -0 --separate-stderr team-catch-up T14
  merge=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  assert_contains "$stderr" "team-catch-up: posted agent-review success on ${merge:0:7} as the reviewer App's check run 4243, but revoking the App's token failed: GitHub answered HTTP 500: Server Error; it expires on its own within the hour"
  [[ $stderr != *"run: team-review-check"* ]]
  assert_equal "${lines[-2]}" "$merge"
}

@test "a check the base's protection pins to an App is required as its contexts are, so one missing on the head is refused" {
  base_moves >/dev/null
  echo '{"name": "dev", "protection": {"required_status_checks": {"contexts": ["lint"],
    "checks": [{"context": "lint", "app_id": 15368}, {"context": "agent-review", "app_id": 123456}]}}}' >"$GH_DIR/branch.json"
  echo '[{"name": "test", "bucket": "pass", "state": "SUCCESS"}, {"name": "lint", "bucket": "pass", "state": "SUCCESS"}]' \
    >"$GH_DIR/checks.json"
  refused "team-catch-up: T14 cannot catch up PR #5, so nothing changed:" \
    "  required check agent-review is missing on the head"
}

@test "a check a ruleset of the base requires is required as the protection's are, and rules that cannot be read change nothing" {
  base_moves >/dev/null
  echo '{"name": "dev", "protected": true, "protection": {"enabled": false, "required_status_checks": {"contexts": []}}}' \
    >"$GH_DIR/branch.json"
  echo '[{"type": "required_status_checks", "ruleset_id": 42, "parameters": {"required_status_checks": [
    {"context": "lint", "integration_id": 15368}, {"context": "agent-review", "integration_id": 123456}]}}]' >"$GH_DIR/rules.json"
  echo '{"id": 42, "name": "dev", "bypass_actors": []}' >"$GH_DIR/ruleset-42.json"
  echo '[{"name": "test", "bucket": "pass", "state": "SUCCESS"}, {"name": "lint", "bucket": "pass", "state": "SUCCESS"}]' \
    >"$GH_DIR/checks.json"
  refused "team-catch-up: T14 cannot catch up PR #5, so nothing changed:" \
    "  required check agent-review is missing on the head"
  rm "$GH_DIR/ruleset-42.json"
  refused "team-catch-up: GitHub cannot be read: gh api repos/owner/proj/rulesets/42: cat: "
}

@test "on a base with a merge queue a clean catch-up is refused naming team-merge, a conflict as on any base, and a head that holds the base is nothing to merge" {
  echo '[{"type": "merge_queue", "ruleset_id": 42, "parameters": {"merge_method": "MERGE"}}]' >"$GH_DIR/rules.json"
  echo '{"id": 42, "name": "dev", "bypass_actors": []}' >"$GH_DIR/ruleset-42.json"
  run_bin -0 --separate-stderr team-catch-up T14
  assert_equal "$output" "team-catch-up: $url holds dev already; nothing to merge"
  base_moves >/dev/null
  refused "team-catch-up: dev merges through its queue, which needs no catch-up: run team-merge T14"
  base_moves src/tool.py >/dev/null
  refused "team-catch-up: $url conflicts with dev on src/tool.py: the holder merges it (builder-merge-base), then a rereview"
}

@test "on a base with a merge queue a head lacking a newly required check is caught up, since team-merge queues no head without it" {
  local base merge
  base=$(base_moves)
  echo '[{"type": "merge_queue", "ruleset_id": 42, "parameters": {"merge_method": "MERGE"}},
    {"type": "required_status_checks", "ruleset_id": 42, "parameters": {"required_status_checks": [
    {"context": "lint", "integration_id": 15368}, {"context": "Analyze (python)", "integration_id": 15368}]}}]' >"$GH_DIR/rules.json"
  echo '{"id": 42, "name": "dev", "bypass_actors": []}' >"$GH_DIR/ruleset-42.json"
  run_bin -0 --separate-stderr team-catch-up T14
  merge=$(git --git-dir="${PROJ_ORIGIN:?}" rev-parse "refs/heads/$branch")
  [[ $merge != "$head" ]]
  assert_equal "$(git --git-dir="${PROJ_ORIGIN:?}" rev-list --parents -n 1 "$merge")" "$merge $head $base"
  assert_contains "$output" "team-catch-up: the head lacked the required check Analyze (python), which the checks of the merge ${merge:0:7} must bring: team-merge refuses it while one is missing"
  assert_equal "$(jq -c 'select(.event == "caught-up") | .head' "$TEAM_HOME/ledger.jsonl")" "\"$merge\""
}
