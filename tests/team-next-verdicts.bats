#!/usr/bin/env bats
# shellcheck disable=SC2154 # wt, sha, url and id are helpers/team-next.bash's
# team-next's verdicts: a reviewer's findings verdict goes back to the holding builder as a round,
# with the findings round's look at the reviewed head, the design pause and the fix round's stow,
# a pass with no PR yet sends the builder on, and a pass of a task with a pick first puts the built
# screen beside it in the task's thread. The sandbox is helpers/team-next's.

load helpers/common
load helpers/github-api
load helpers/team-next
load helpers/ask-stub
load helpers/pick

setup() {
  team_next_sandbox
}

teardown() {
  teamd_test_stop
}

# look_red <head>: the findings round's look at <head> ends failed, exit 1, with a roll-up, a
# failed shard of the PR's own, a runner that never started and a lint step of the PR's own, as
# team-ci-wait --json --look gives them; look_own is what a ci logs of the PR's two.
look_red() {
  local job=https://github.com/owner/proj/actions/runs/7/job
  ci_wait_ends failed "$1" 1 "team-ci-wait: the checks on ${1:0:7} did not pass" "$(jq -cn --arg j "$job" '[
    {name: "test", class: "rollup", kind: "rollup", state: "FAILURE", link: "\($j)/9", run: 7, job: 9, step: null, rerun: null},
    {name: "test-shards (2)", class: "pr", kind: "failed", state: "FAILURE", link: "\($j)/8", run: 7, job: 8,
     step: "Run the tests", rerun: null},
    {name: "smoke-shards (1)", class: "infrastructure", kind: "never-started", state: "CANCELLED", link: "\($j)/10", run: 7,
     job: 10, step: null, rerun: "gh run rerun 7 --job 10 --repo owner/proj"},
    {name: "lint", class: "pr", kind: "failed", state: "FAILURE", link: "\($j)/11", run: 7, job: 11, step: "Lint", rerun: null}]')"
}

look_own() {
  local job=https://github.com/owner/proj/actions/runs/7/job
  jq -cn --arg j "$job" '[{name: "test-shards (2)", class: "pr", kind: "failed", link: "\($j)/8", step: "Run the tests"},
    {name: "lint", class: "pr", kind: "failed", link: "\($j)/11", step: "Lint"}]'
}

# hands_on <expected last line>: team-next takes the report $id and ends on that line.
hands_on() {
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$1"
}

@test "a pass with no PR yet, a gated project's, tells the holding builder to go on" {
  sed -i 's/^delivery = "direct-pr"/delivery = "no-mistakes"/' "$TEAM_HOME/projects.toml"
  jq -cn --arg h "$sha" '{template: "reviewer", project: "proj", values: {head: $h}}' >"$TEAM_HOME/tasks/T7/brief-review.json"
  launched r0000002 brief-review '[]' reviewer
  live b0000001 90000
  sends_verdict r0000002 pass "$sha"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 90k): T7 the review of ${sha:0:8} passed: go on with your delivery"
  assert_equal "$(stub_calls gh)" ""
}

@test "a pass on the head of a branch replacing the task's open PR is taken as a pass with no PR, the old PR's head not compared" {
  local old pushed new_branch=feat/T7-toil-v2
  # The old PR stays open at its own head, while the work moved to a new branch whose head the
  # reviewer passed (T835's case).
  old=$(commit old.txt "feat: the old PR's head")
  event pr "$(jq -cn --arg url "$url" --arg h "$old" '{url: $url, head: $h}')"
  event branch-renamed "$(jq -cn --arg url "$url" --arg b "$new_branch" '{project: "proj", branch: $b, replaces: $url}')"
  # GitHub has it at a head the ledger does not, which the pass of another branch must not log.
  pushed=$(commit older.txt "feat: pushed to the old PR since the ledger's head")
  pr_on_github "$pushed"
  jq -cn --arg h "$sha" '{template: "reviewer", project: "proj", values: {head: $h}}' >"$TEAM_HOME/tasks/T7/brief-review.json"
  launched r0000002 brief-review '[]' reviewer
  live b0000001 90000
  sends_verdict r0000002 pass "$sha"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 90k): T7 the review of ${sha:0:8} passed: go on with your delivery"
  assert_equal "$(jq -c 'select(.event == "review") | [.verdict, .head]' "$TEAM_HOME/ledger.jsonl")" "[\"pass\",\"$sha\"]"
  assert_equal "$(jq -r 'select(.event == "pr") | .head' "$TEAM_HOME/ledger.jsonl")" "$old"
  assert_equal "$(outside_calls)" ""
}

@test "findings with no PR yet, a gated project's, go to the holding builder with no step bringing the branch to a PR's head" {
  sed -i 's/^delivery = "direct-pr"/delivery = "no-mistakes"/' "$TEAM_HOME/projects.toml"
  jq -cn --arg h "$sha" '{template: "reviewer", project: "proj", values: {head: $h}}' >"$TEAM_HOME/tasks/T7/brief-review.json"
  launched r0000002 brief-review '[]' reviewer
  live b0000001 90000
  echo "# review" >"$wt/.scratch/task/review.md"
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 90k): T7 fix findings 1 in .scratch/task/review.md on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T7 QUESTION first), then deliver again as your brief says"
  assert_equal "$(stub_calls gh)" ""
}

@test "a later phase after a merged PR: its review-ready gets the pre-gate re-review naming no PR, and its pass sends the builder on" {
  sed -i 's/^delivery = "direct-pr"/delivery = "no-mistakes"/' "$TEAM_HOME/projects.toml"
  reviewing "$sha"
  review_logged pass "$sha" '[]'
  event 'done' '{role: "reviewer", session: "r0000002"}'
  event merged "$(jq -cn --arg url "$url" --arg h "$sha" '{pr: 9, url: $url, merge: "abc1234", head: $h, approval: "head"}')"
  # GitHub says the first phase's PR is merged, and nothing else may be read of it.
  export GH_HEAD=$sha
  stub_script gh <<'SH'
case "$*" in
  "pr view 9 --repo owner/proj --json number,state,baseRefName,headRefOid,headRefName,changedFiles")
    jq -cn --arg h "$GH_HEAD" '{number: 9, state: "MERGED", baseRefName: "main", headRefOid: $h, headRefName: "feat/T7-toil", changedFiles: 1}' ;;
  "pr checks 9 --repo owner/proj"*) echo '[]' ;;
  *) echo "unplanned gh call: $*" >&2; exit 1 ;;
esac
SH
  local later brief
  later=$(commit later.txt "feat: phase 2")
  launched b0000003 brief-deliver-p2 '["browser"]'
  sends b0000003 review-ready "sha=$later"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "launched T7-reviewer"
  local name
  name=$(jq -r 'select(.event == "launch" and .role == "reviewer") | .brief' "$TEAM_HOME/ledger.jsonl" | tail -n 1)
  brief=$(<"$TEAM_HOME/tasks/T7/$name.md")
  assert_contains "$brief" "No PR yet: reviewed at \`$sha\`, now at the local head \`$later\`."
  [[ $brief != *team-review* && $brief != *team-ci-wait* && $brief != */pull/* && $brief != *'{{'* ]]
  sends_verdict reviewer pass "$later"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "T7 the review of ${later:0:8} passed: go on with your delivery"
}

# The task's review-notes proposal, and the line team findings record prints on recording the notes
# <list> of $sha's review into it.
proposal=proj-t7-review-notes
recorded_line() {
  echo "recorded notes $1 of T7's review of ${sha:0:8} in proposal $proposal"
}

# The body of the task's review-notes proposal, as the proposals store keeps it.
notes_body() {
  local hash
  hash=$(jq -r --arg p "$proposal" 'select(.proposal == $p and .body) | .body' "$TEAM_HOME/ledger.jsonl" | tail -n 1)
  cat "$TEAM_HOME/proposals/$hash.md"
}

# Make the code checkout's team fail team findings record, as teamd refusing it would, keeping each
# such call's arguments as a JSON list in $BATS_TEST_TMPDIR/findings-calls, and hand every other
# call to the real one; failing_findings off puts the real one back.
failing_findings() {
  if [[ ${1:-} == off ]]; then
    rm -f "$CODE_CHECKOUT/bin/team"
    mv "$CODE_CHECKOUT/bin/team.real" "$CODE_CHECKOUT/bin/team"
    return
  fi
  mv "$CODE_CHECKOUT/bin/team" "$CODE_CHECKOUT/bin/team.real"
  cat >"$CODE_CHECKOUT/bin/team" <<SH
#!/usr/bin/env bash
if [[ \$1 == findings && \$2 == record ]]; then
  jq -cn '\$ARGS.positional' --args "\$@" >>"$BATS_TEST_TMPDIR/findings-calls"
  echo "team: a warning first" >&2
  echo "teamd's findings_record could not reach the ledger" >&2
  exit 75
fi
exec "\$(dirname "\$0")/team.real" "\$@"
SH
  chmod +x "$CODE_CHECKOUT/bin/team"
}

# The time the ledger holds T7's latest review at.
review_ts() {
  jq -r 'select(.event == "review") | .ts' "$TEAM_HOME/ledger.jsonl" | tail -n 1
}

@test "a pass counting only plain notes needs no --sent-back: logged with its change and before notes, its App check posted, the notes recorded from review.md though a rereview is newer, the checks wait armed, and a rerun records nothing twice" {
  local count commit
  own_app
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  # review.md holds every round's findings, the newer rereview-2.md its round's alone.
  printf '%s\n' "3. **note**: \`one.txt:1\`, three." "It goes on." "" "5. **note**: \`one.txt:2\`, five." \
    "7. **note**: \`old.txt:1\`, seven." >"$wt/.scratch/task/review.md"
  touch -d 2026-11-01T10:00:00Z "$wt/.scratch/task/review.md"
  echo "5. **note**: five, as rereview-2.md says." >"$wt/.scratch/task/rereview-2.md"
  sends_verdict r0000002 pass "$url" 'findings={"note-change":2,"note-before":1}' 'change=[3,5]' 'before=[7]'
  refused "a review that counts only plain notes passes: its notes are queued as the task's review-notes follow-up, never sent back" \
    T7 --sent-back 3,5 --report "$id"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event == "review") | {verdict, head, change, before, sent_back}')" \
    "$(jq -cn --arg h "$sha" '{verdict: "pass", head: $h, change: [3, 5], before: [7], sent_back: null}')"
  assert_equal "$(tail -n 3 <<<"$output")" "posted agent-review success on ${sha:0:8} as the reviewer App's check run 4242
$(recorded_line "3, 5 and 7")
$(arm_line "$sha")"
  assert_equal "$(notes_body | sed -n '/^## /,$p')" "## The review of ${sha:0:8}, pass

Review: $(review_ts), head $sha, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch/review.md)

- Note 3 (change): **note**: \`one.txt:1\`, three.
    It goes on.
- Note 5 (change): **note**: \`one.txt:2\`, five.
- Note 7 (before): **note**: \`old.txt:1\`, seven."
  # The holder is sent nothing: the checks wait is the next step.
  [[ $output != *"send to"* ]]
  assert_equal "$(bg_calls)" ""
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  commit=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 2 <<<"$output")" "already recorded T7's review of ${sha:0:8} in proposal $proposal
$(arm_line "$sha")"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$count"
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$commit"
}

@test "a findings verdict queues the plain notes that did not go back, change and before ones, from the findings file its report names, and prints the round's line" {
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  printf '%s\n' "1. **blocking**: one." "2. **note**: two." "3. **note**: three, as review.md says." "4. **note**: four." \
    >"$wt/.scratch/task/review.md"
  # A newer findings file, which the report does not name.
  touch -d 2026-11-01T10:00:00Z "$wt/.scratch/task/review.md"
  echo "3. **note**: three, as rereview-2.md says." >"$wt/.scratch/task/rereview-2.md"
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1,"note-change":2,"note-before":1}' \
    'change=[2,4]' 'before=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1,4 --report "$id"
  assert_equal "$(tail -n 2 <<<"$output")" "$(recorded_line "2 and 3")
$(fix_line "1 and 4" .scratch/task/review.md)"
  assert_equal "$(notes_body | grep '^- Note ')" "- Note 2 (change): **note**: two.
- Note 3 (before): **note**: three, as review.md says."
  grep -qF ", head $sha, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch/review.md)" <(notes_body)
}

# T1093: a pass on a PR whose change is guarded launches the guard review.

# guard_launches: the brief of each guard reviewer launched, in order.
guard_launches() {
  jq -r 'select(.event == "launch") | .brief // "" | select(startswith("brief-guard-review"))' "$TEAM_HOME/ledger.jsonl"
}

# guard_reviewer_resumed: T7's guard reviewer stowed for the level, then relaunched as session
# r0000009 on the resume brief team-brief writes for its guard-review-1 brief, as the resume skill
# does; the one session then live, since a stow ends each of the task's.
guard_reviewer_resumed() {
  event stowed '{machine: "home-pc", worktrees: [], roles: ["reviewer"], sessions: ["reviewer"], cause: "level"}'
  run_bin -0 team-brief T7 resume --name resume-reviewer --set role=reviewer \
    --set "brief=$TEAM_HOME/tasks/T7/brief-guard-review-1.md" --set "from=the stow for the level at 2026-11-02T09:00:00Z" \
    --set "snapshot=none: your worktree stayed in place, as you left it"
  launched r0000009 brief-resume-reviewer '[]' reviewer
  live r0000009 40000
}

# files_on_github <JSON array>: the changed files GitHub's list of the PR gives.
files_on_github() {
  export GH_FILES=$1
}

@test "a pass on a PR whose review named a guarded area launches the guard review of its head beside the checks wait, and a rerun launches none" {
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 3 <<<"$output")" "brief $TEAM_HOME/tasks/T7/brief-guard-review-1.md
launched T7-reviewer c0000001
$(arm_line "$sha")"
  assert_equal "$(record guard-review-1 | jq -c '[.template, .values.pr, .values.head, .values.guarded]')" \
    "[\"guard-review\",\"$url\",\"$sha\",\"- \`ci\`: named by the review\"]"
  assert_equal "$(jq -c 'select(.event == "launch") | {role, project, worktree, toolkits, brief}' "$TEAM_HOME/ledger.jsonl" | tail -n 1)" \
    "$(jq -cn --arg wt "$wt" '{role: "reviewer", project: "proj", worktree: $wt, toolkits: ["browser"], brief: "brief-guard-review-1"}')"
  assert_equal "$(jq -c 'select(.event == "review") | .guarded' "$TEAM_HOME/ledger.jsonl")" '["ci"]'

  hands_on "$(arm_line "$sha")"
  assert_equal "$(guard_launches)" brief-guard-review-1
  assert_equal "$(bg_calls | wc -l)" 1
}

@test "a pass on a PR changing a path on the short list launches the guard review though its review named no area" {
  files_on_github '[{"filename": ".github/workflows/ci.yml"}]'
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url"
  hands_on "$(arm_line "$sha")"
  assert_equal "$(guard_launches)" brief-guard-review-1
  assert_equal "$(record guard-review-1 | jq -r .values.guarded)" "- \`ci\`: \`.github/workflows/ci.yml\`"
}

@test "a pass on a PR whose changed files GitHub's list does not tell launches the guard review, the reason in its brief" {
  files_on_github '[{"filename": "one.txt"}, {"filename": "two.txt"}]'
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url"
  hands_on "$(arm_line "$sha")"
  assert_equal "$(guard_launches)" brief-guard-review-1
  assert_equal "$(record guard-review-1 | jq -r .values.guarded)" \
    "- not told: GitHub's list of PR #9's files holds 2 files, not its 1 changed files, so not every file could be checked"
}

@test "a pass on a PR that is not guarded, and findings on a guarded change launch no guard review" {
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url"
  hands_on "$(arm_line "$sha")"
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}' 'guarded=["ci"]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(guard_launches)" ""
  assert_equal "$(bg_calls)" ""
}

@test "a pass with no PR yet that names a guarded area launches no guard review" {
  sed -i 's/^delivery = "direct-pr"/delivery = "no-mistakes"/' "$TEAM_HOME/projects.toml"
  jq -cn --arg h "$sha" '{template: "reviewer", project: "proj", values: {head: $h}}' >"$TEAM_HOME/tasks/T7/brief-review.json"
  launched r0000002 brief-review '[]' reviewer
  live b0000001 90000
  sends_verdict r0000002 pass "$sha" 'guarded=["ci"]'
  hands_on "send to T7-builder (b0000001, 90k): T7 the review of ${sha:0:8} passed: go on with your delivery"
  assert_equal "$(bg_calls)" ""
}

@test "a guard review's launch that failed finishes on the rerun without logging again" {
  local count
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  touch "$STUB_FIXTURES/fail-once"
  run_bin -1 team-next T7 --report "$id"
  assert_contains "$output" "team-next: the launch failed; run the same command again to finish it, which logs nothing twice"
  assert_equal "$(logged_from $((count + 1)) | jq -r .event | tr '\n' ' ')" "review "
  hands_on "$(arm_line "$sha")"
  assert_equal "$(logged_from $((count + 1)) | jq -r .event | tr '\n' ' ')" "review launch "
  assert_equal "$(guard_launches)" brief-guard-review-1
}

@test "a pass whose changed files GitHub cannot give exits 75 with nothing logged or launched, and goes on once it can" {
  local before
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  before=$(state)
  export GH_FILES_DOWN=1
  run_bin -75 --separate-stderr team-next T7 --report "$id"
  assert_equal "$stderr" "team-next: GitHub cannot be read for $url (gh api repos/owner/proj/pulls/9/files: gh: HTTP 502: Bad Gateway); run the same command again"
  assert_equal "$(state)" "$before"
  unset GH_FILES_DOWN
  hands_on "$(arm_line "$sha")"
  assert_equal "$(guard_launches)" brief-guard-review-1
}

@test "a guard review's pass launches nothing and arms the checks wait, and a clean catch-up of its head launches none" {
  local merge=fedcba9876543210fedcba9876543210fedcba98
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$sha")"
  sends_verdict c0000001 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$sha")"
  assert_equal "$(bg_calls | wc -l)" 1

  event caught-up "$(jq -cn --arg url "$url" --arg h "$sha" --arg m "$merge" '{url: $url, from: $h, head: $m,
    base: "1111111111111111111111111111111111111111"}')"
  pr_on_github "$merge"
  ci_wait_ends passed "$merge"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "merge: $url at $sha, agent-review success, checks green"
  assert_equal "$(guard_launches)" brief-guard-review-1
}

@test "a guard review's pass by a reviewer relaunched on a resume brief lets the change merge" {
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$sha")"
  guard_reviewer_resumed
  sends_verdict r0000009 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$sha")"
  ci_wait_ends passed "$sha"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "merge: $url at $sha, agent-review success, checks green"
  assert_equal "$(guard_launches)" brief-guard-review-1
}

@test "a guard review's findings by a reviewer relaunched on a resume brief go back as that guard review's" {
  local fix
  teamd_reads_github
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$sha")"
  guard_reviewer_resumed
  # The stow ended the builder too, which the recover-worker skill relaunches to take the findings.
  launched b0000009 brief-resume-builder
  live b0000009 120000 r0000009 40000
  sends_verdict r0000009 findings .scratch/task/review.md 'findings={"security":1}' 'guarded=["ci"]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 1 .scratch/task/review.md | sed s/b0000001/b0000009/)"

  fix=$(commit two.txt "fix: finding 1")
  pr_on_github "$fix"
  sends builder pr "url=$url"
  hands_on "launched T7-reviewer c0000002"
  sends_verdict c0000002 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$fix")"
  assert_contains "$(<"$TEAM_HOME/tasks/T7/brief-guard-review-2.md")" "The last guard review, of \`${sha:0:8}\`, had findings, and sent back 1."
}

@test "a PR whose review passed before guard reviews were launched is held with the step that launches one, and that step does, on a caught-up head too" {
  local first held merge=fedcba9876543210fedcba9876543210fedcba98
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  first=$id
  # The pass logged and handed on, as the code before guard reviews left it: no launch follows it.
  touch "$STUB_FIXTURES/fail-once"
  run_bin -1 team-next T7 --report "$first"
  assert_equal "$(guard_launches)" ""
  held="the change is guarded (ci) and no guard review has passed ${sha:0:7}: run team-next T7 --report $first"
  ci_wait_ends passed "$sha"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_equal "$(tail -n 1 <<<"$output")" "merge held: $url at $sha, agent-review success, checks green; $held"

  event caught-up "$(jq -cn --arg url "$url" --arg h "$sha" --arg m "$merge" '{url: $url, from: $h, head: $m,
    base: "1111111111111111111111111111111111111111"}')"
  pr_on_github "$merge"
  ci_wait_ends passed "$merge"
  run_bin -0 --separate-stderr team-next T7 --ci
  assert_contains "$(tail -n 1 <<<"$output")" "; $held"
  assert_equal "$(guard_launches)" ""

  run_bin -0 --separate-stderr team-next T7 --report "$first"
  assert_contains "$output" "launched T7-reviewer c0000001"
  assert_equal "$(guard_launches)" brief-guard-review-1
}

@test "a guard review's pass on a head team-catch-up has since merged on arms the wait, and a rerun of the first pass launches no second" {
  local first merge=fedcba9876543210fedcba9876543210fedcba98
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  first=$id
  hands_on "$(arm_line "$sha")"
  event caught-up "$(jq -cn --arg url "$url" --arg h "$sha" --arg m "$merge" '{url: $url, from: $h, head: $m,
    base: "1111111111111111111111111111111111111111"}')"
  pr_on_github "$merge"
  sends_verdict c0000001 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$sha")"
  assert_equal "$(jq -r 'select(.event == "pr") | .head' "$TEAM_HOME/ledger.jsonl")" "$sha"
  run_bin -0 --separate-stderr team-next T7 --report "$first"
  assert_equal "$(tail -n 1 <<<"$output")" "$(arm_line "$sha")"
  assert_equal "$(guard_launches)" brief-guard-review-1
  assert_equal "$(jq -r 'select(.event == "pr") | .head' "$TEAM_HOME/ledger.jsonl")" "$sha"
}

@test "a guard review launched only after team-catch-up merged the base names the head the first pass was on" {
  local merge=fedcba9876543210fedcba9876543210fedcba98
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 90000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  touch "$STUB_FIXTURES/fail-once"
  run_bin -1 team-next T7 --report "$id"
  event caught-up "$(jq -cn --arg url "$url" --arg h "$sha" --arg m "$merge" '{url: $url, from: $h, head: $m,
    base: "1111111111111111111111111111111111111111"}')"
  pr_on_github "$merge"
  hands_on "$(arm_line "$sha")"
  assert_equal "$(guard_launches)" brief-guard-review-1
  assert_equal "$(record guard-review-1 | jq -r .values.head)" "$sha"
  assert_equal "$(jq -r 'select(.event == "pr") | .head' "$TEAM_HOME/ledger.jsonl")" "$sha"
}

@test "a guard review's findings go back as a round, and the fixed head's pass launches a new guard review with its since" {
  local fix
  teamd_reads_github
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$sha")"
  sends_verdict c0000001 findings .scratch/task/review.md 'findings={"security":1}' 'guarded=["ci"]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 1 .scratch/task/review.md)"

  fix=$(commit two.txt "fix: finding 1")
  pr_on_github "$fix"
  sends builder pr "url=$url"
  hands_on "launched T7-reviewer c0000002"
  sends_verdict c0000002 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$fix")"
  assert_equal "$(guard_launches)" "brief-guard-review-1
brief-guard-review-2"
  assert_equal "$(record guard-review-2 | jq -r .values.head)" "$fix"
  assert_contains "$(<"$TEAM_HOME/tasks/T7/brief-guard-review-2.md")" "The last guard review, of \`${sha:0:8}\`, had findings, and sent back 1."
}

@test "a pass by a reviewer launched after a guard review's findings on the same head launches a new guard review, and a rerun of either pass launches none" {
  local first
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  sends_verdict r0000002 pass "$url" 'guarded=["ci"]'
  first=$id
  hands_on "$(arm_line "$sha")"
  sends_verdict c0000001 findings .scratch/task/review.md 'findings={"security":1}' 'guarded=["ci"]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"

  # The finding is settled with no new commit, and a fresh reviewer passes the same head.
  jq -cn --arg url "$url" --arg h "$sha" '{template: "rereview", project: "proj", values: {pr: $url, head: $h}}' \
    >"$TEAM_HOME/tasks/T7/brief-rereview-1.json"
  launched r0000003 brief-rereview-1 '["browser"]' reviewer
  run_bin -0 --separate-stderr team-next T7 --report "$first"
  assert_equal "$(guard_launches)" brief-guard-review-1
  sends_verdict r0000003 pass "$url" 'guarded=["ci"]'
  hands_on "$(arm_line "$sha")"
  assert_equal "$(guard_launches)" "brief-guard-review-1
brief-guard-review-2"
  assert_equal "$(record guard-review-2 | jq -r .values.head)" "$sha"

  hands_on "$(arm_line "$sha")"
  run_bin -0 --separate-stderr team-next T7 --report "$first"
  assert_equal "$(bg_calls | wc -l)" 2
}

@test "a verdict that queues no note runs no team findings record; one that fails exits 1 naming the command that finishes it, the review logged, and a rerun records the notes" {
  local run notes calls=$BATS_TEST_TMPDIR/findings-calls
  code_checkout
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  failing_findings
  # A blocking finding alone, and one with its change note sent back with it, queue nothing.
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  [[ ! -e $calls ]]
  launched r0000003 brief-review '["browser"]' reviewer
  sends_verdict r0000003 pass "$url" 'findings={"note-change":1}' 'change=[3]'
  notes=$id
  # With no findings file in the holder's task directory, the file is -.
  run_bin -1 --separate-stderr team-next T7 --report "$notes"
  run="team findings record T7 proj $(review_ts)"
  assert_equal "$(cat "$calls")" "$(jq -cn --arg ts "$(review_ts)" '["findings", "record", "T7", "proj", $ts, "-"]')"
  assert_contains "$stderr" "team-next: T7's review of ${sha:0:8} is logged, but recording its notes failed: teamd's findings_record could not reach the ledger
  run: $run -
  then team-next T7 again for the next step, which logs nothing twice and records nothing twice"
  [[ $output != *"checks: arm"* ]]
  assert_equal "$(jq -c 'select(.event == "review" and .verdict == "pass")' "$TEAM_HOME/ledger.jsonl" | wc -l)" 1
  # With no review.md, the newest rereview*.md.
  echo "3. **note**: three." >"$wt/.scratch/task/rereview-2.md"
  run_bin -1 --separate-stderr team-next T7 --report "$notes"
  assert_contains "$stderr" "  run: $run $wt/.scratch/task/rereview-2.md"
  echo "3. **note**: three." >"$wt/.scratch/task/review.md"
  run_bin -1 --separate-stderr team-next T7 --report "$notes"
  assert_contains "$stderr" "  run: $run $wt/.scratch/task/review.md"
  # The real team back, the same report records them.
  failing_findings off
  run_bin -0 --separate-stderr team-next T7 --report "$notes"
  assert_contains "$output" "already logged review verdict=pass"
  assert_equal "$(tail -n 2 <<<"$output")" "$(recorded_line 3)
$(arm_line "$sha")"
  assert_equal "$(notes_body | grep '^- Note ')" "- Note 3 (change): **note**: three."
  # A findings report's path is made absolute too: one from home, and one that is whole already.
  failing_findings
  local path n=3
  for path in \~/notes/review.md /elsewhere/review.md; do
    n=$((n + 1))
    launched "r000000$n" brief-review '["browser"]' reviewer
    sends_verdict "r000000$n" findings "$path" 'findings={"blocking":1,"note-before":1}' 'before=[3]'
    run_bin -1 --separate-stderr team-next T7 --sent-back 1 --report "$id"
    assert_equal "$(tail -n 1 "$calls" | jq -r '.[5]')" "${path/#\~/$HOME}"
    [[ $output != *"send to"* ]]
  done
}

@test "a findings verdict needs --sent-back, logs it as numbers and routes the findings to the holder under 250k" {
  local count
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":2}'
  refused "a findings verdict needs --sent-back <list>, the numbers that go back to the builder (none for no fix round)" \
    T7 --report "$id"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,5 --report "$id"
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event == "review") | {verdict, head, sent_back}')" \
    "$(jq -cn --arg h "$sha" '{verdict: "findings", head: $h, sent_back: [3, 5]}')"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 120k): T7 fix findings 3 and 5 in .scratch/task/review.md on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T7 QUESTION first), then deliver again as your brief says$(ff_step)"
  assert_equal "$(outside_calls)" ""
  assert_equal "$(bg_calls)" ""
}

# later_ticket_live <context of the holder> <context of the ticket builder>: once the PR is
# logged, a later phase's ticket 04 gets its own worktree and branch, and its builder (b0000004)
# is launched there after the PR's deliverer (b0000001, in the task's worktree); both are live at
# those contexts, and only the task's worktree holds the review's findings file.
later_ticket_live() {
  local wt4=$HOME/slots/proj/2
  git -C "${primary:?}" worktree add -q -b feat/T7-toil--04 "$wt4"
  mkdir -p "$wt4/.scratch/task"
  event worktree-added "$(jq -cn --arg wt "$wt4" '{project: "proj", branch: "feat/T7-toil--04", base: "main",
    base_sha: "0123456", worktree: $wt, ticket: "04"}')"
  event launch "$(jq -cn --arg wt "$wt4" '{role: "builder", session: "b0000004", worktree: $wt, toolkits: ["browser"],
    project: "proj", branch: "feat/T7-toil--04", machine: "home-pc", brief: "brief-build-04", ticket: "04"}')"
  live b0000001 "$1" b0000004 "$2"
}

@test "a fix round goes to the builder that delivered the PR in the task's worktree, never a later phase's ticket builder launched after it" {
  event pr "$(jq -cn --arg url "$url" --arg h "$sha" '{url: $url, head: $h}')"
  later_ticket_live 120000 186000
  jq -cn --arg url "$url" --arg h "$sha" '{template: "reviewer", project: "proj", values: {pr: $url, head: $h}}' \
    >"$TEAM_HOME/tasks/T7/brief-review.json"
  launched r0000002 brief-review '["browser"]' reviewer
  pr_on_github "$sha"
  echo "# review" >"$wt/.scratch/task/review.md"
  # A pass that sends some back names the findings file of the holder's worktree, the task's.
  sends_verdict r0000002 pass "$url" 'findings={"correctness":1}'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 3 .scratch/task/review.md)"
  # The stow choice reads the holder's context: at the mark it stows, whatever the ticket builder's.
  live b0000001 250000 b0000004 90000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 250k): T7 STOW; its paused stowed report goes to team-next --report, which launches the round"
  # With the holder gone, it is the holder to recover, though the ticket builder is live.
  live b0000004 90000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "T7-builder b0000001 is gone: recover it (the recover-worker skill), then send it T7 STOW; its paused stowed report goes to team-next --report, which launches the round"
}

@test "a findings verdict on a PR GitHub cannot be read still gives the holder the step to the PR's head, on the task's branch" {
  reviewing "$sha"
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
  stub_script gh <<'SH'
echo "HTTP 502: Bad Gateway" >&2
exit 1
SH
  # The look reads GitHub again until its grace has passed in its own sleeps, which the stub
  # counts and never waits out.
  looks_counted
  live b0000001 120000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  local line
  line=$(tail -n 1 <<<"$output")
  # The look's note that the checks could not be read follows the step.
  assert_equal "${line%%; the checks of "${sha:0:8}" could not be read (*}" \
    "send to T7-builder (b0000001, 120k): T7 fix findings 3 in .scratch/task/review.md on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T7 QUESTION first), then deliver again as your brief says$(ff_step)"
  assert_contains "$line" "$(ff_step); the checks of ${sha:0:8} could not be read (GitHub could not be read"
  assert_contains "$line" "for 2 minutes"
  (($(cat "$BATS_TEST_TMPDIR/looks") > 1))
}

@test "a findings verdict whose holder is at 250k or more, or gone, prints the STOW to send" {
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 250000
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 250k): T7 STOW; its paused stowed report goes to team-next --report, which launches the round"
  # Under the mark, the holder takes the round.
  live b0000001 249000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "send to T7-builder (b0000001, 249k): T7 fix findings 3"
  live
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_contains "$output" "already logged review verdict=findings"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "T7-builder b0000001 is gone: recover it (the recover-worker skill), then send it T7 STOW; its paused stowed report goes to team-next --report, which launches the round"
  # Nothing sent back: no round.
  run_bin -0 --separate-stderr team-next T7 --sent-back none --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "no hand-off: the review sent nothing back, so there is no fix round"
}

@test "the fix round's mark is bin/lib/context-mark's: under another, a holder past 250k takes the round" {
  code_checkout
  context_mark_is tokens=300000
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 260000
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "send to T7-builder (b0000001, 260k): T7 fix findings 3"
  live b0000001 300000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 300k): T7 STOW; its paused stowed report goes to team-next --report, which launches the round"
}

@test "a missing or malformed context mark refuses any team-next run, and logs nothing" {
  code_checkout
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  local bad reason verdict
  reason="team-next: $(context_mark_refusal)"
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
  verdict=$id
  sends builder paused "why=stowed"
  for bad in tokens=250 missing; do
    if [[ $bad == missing ]]; then rm -f "$CODE_CHECKOUT/bin/lib/context-mark"; else context_mark_is "$bad"; fi
    refused "$reason" T7 --sent-back 3 --report "$verdict"
    refused "$reason" T7 --report "$id"
    refused "$reason" T7 --fill
    refused "$reason" T7 --ci
  done
  assert_equal "$(outside_calls)" ""
}

@test "a findings round's look names the PR's own failed checks of the reviewed head and their report in the holder's message, logged once, infrastructure and roll-ups left out" {
  local count report=$TEAM_HOME/tasks/T7/ci-${sha:0:8}.md job=https://github.com/owner/proj/actions/runs/7/job verdict
  code_checkout
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  echo "# review" >"$wt/.scratch/task/review.md"
  look_red "$sha"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":2}'
  verdict=$id
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,5 --report "$verdict"
  # One look at the reviewed head, its agent-review left out: the review's own status is no check.
  assert_equal "$(stub_calls team-ci-wait)" "$(jq -cn --arg url "$url" --arg h "$sha" '["--no-agent-review", "--json", "--look", $url, $h]')"
  assert_equal "$(tail -n 3 <<<"$output")" "report $report
logged ci url=$url head=$sha outcome=failed look=true failed=$(look_own)
send to T7-builder (b0000001, 120k): T7 fix findings 3 and 5 in .scratch/task/review.md, and the failed checks test-shards (2) and lint of ${sha:0:8} in $report on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T7 QUESTION first), then deliver again as your brief says$(ff_step)"
  # The ci follows the review, and holds the PR's own failures alone.
  assert_equal "$(logged_from $((count + 1)) | jq -r .event | paste -sd ' ')" "done review ci"
  assert_equal "$(logged_from $((count + 1)) | jq -cS 'select(.event == "ci")')" \
    "$(jq -cnS --arg url "$url" --arg h "$sha" --argjson f "$(look_own)" '{task: "T7", event: "ci", url: $url, head: $h, outcome: "failed", failed: $f, look: true}')"
  assert_equal "$(<"$report")" "# The failed checks of $url at $sha

The findings round's look at the reviewed head found these failures of the PR's own, one a line: each one's class, check, kind, failing step, link and rerun command.

- the PR's: \`test-shards (2)\`, failed, at the step \"Run the tests\", $job/8, no rerun
- the PR's: \`lint\`, failed, at the step \"Lint\", $job/11, no rerun

The PR's failures, \`test-shards (2)\` and \`lint\`, are \`blocking\` findings of this round beside the review's; the look leaves out infrastructure failures and roll-ups, since the round's new head runs every check again."
  assert_equal "$(outside_calls)" ""
  assert_equal "$(bg_calls)" ""
  # A rerun of the report logs nothing twice and prints the same message.
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,5 --report "$verdict"
  assert_contains "$output" "already logged ci url=$url head=$sha outcome=failed look=true"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$count"
  assert_contains "$(tail -n 1 <<<"$output")" "T7 fix findings 3 and 5 in .scratch/task/review.md, and the failed checks test-shards (2) and lint of ${sha:0:8} in $report on the same branch"
  # A full holder gets the STOW, and the round's brief names the review's findings and, after
  # them, the failed checks and their report.
  live b0000001 250000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,5 --report "$verdict"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 250k): T7 STOW; its paused stowed report goes to team-next --report, which launches the round"
  sends builder paused "why=stowed"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "brief $TEAM_HOME/tasks/T7/brief-round-1.md"
  assert_equal "$(record round-1 | jq -c '.values | {findings, findings_file}')" \
    "$(jq -cn --arg r "$report" '{findings: "3 and 5, and the failed checks test-shards (2) and lint in \($r)", findings_file: ".scratch/task/review.md"}')"
  grep -qF "and findings 3 and 5, and the failed checks test-shards (2) and lint in $report in \`.scratch/task/review.md\`." \
    "$TEAM_HOME/tasks/T7/brief-round-1.md"
}

@test "a findings round's look with nothing of the PR's own failed logs nothing and prints today's message; one that cannot be read says so" {
  local job=https://github.com/owner/proj/actions/runs/7/job end
  reviewing "$sha"
  pr_on_github "$sha"
  live b0000001 120000
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
  # The real look on the fake GitHub, which has no check of the head: nothing failed.
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 3 .scratch/task/review.md)"
  stub_calls gh | grep -qF '"repos/owner/proj/pulls/9"'
  # Infrastructure failures and roll-ups alone, a pass so far and checks still pending: today's.
  ci_wait_ends failed "$sha" 1 "team-ci-wait: the checks on ${sha:0:7} did not pass" "[$(infra "smoke-shards (1)" never-started 7 10),
    $(rollup smoke 7 12), $(infra build setup 8 20 "Run actions/checkout@v4")]"
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 3 .scratch/task/review.md)"
  for end in passed none pending; do
    ci_wait_ends "$end" "$sha" 0 "team-ci-wait: $end"
    run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
    assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 3 .scratch/task/review.md)"
  done
  [[ ${output//report=$id/} != *report* ]]
  assert_equal "$(jq -c 'select(.event == "ci")' "$TEAM_HOME/ledger.jsonl")" ""
  [[ ! -e $TEAM_HOME/tasks/T7/ci-${sha:0:8}.md ]]
  # A look GitHub cannot read, or whose head moved, adds why, and logs nothing.
  ci_wait_ends unreadable "$sha" 75 "team-ci-wait: GitHub could not be read for owner/proj#9 for 2 minutes: HTTP 502"
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(fix_line 3 .scratch/task/review.md); the checks of ${sha:0:8} could not be read (GitHub could not be read for owner/proj#9 for 2 minutes: HTTP 502)"
  ci_wait_ends other-head 0123456789abcdef 1 "team-ci-wait: the head of owner/proj#9 is 0123456, not ${sha:0:7}"
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(fix_line 3 .scratch/task/review.md); the checks of ${sha:0:8} could not be read (the head of owner/proj#9 is 0123456, not ${sha:0:7})"
  # A team-ci-wait that prints no object, its first line the reason.
  stub_reply team-ci-wait "usage: team-ci-wait [--no-agent-review] [--json] [--look] <pr url> [<sha>]" 2
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(fix_line 3 .scratch/task/review.md); the checks of ${sha:0:8} could not be read (usage: team-ci-wait [--no-agent-review] [--json] [--look] <pr url> [<sha>])"
  assert_equal "$(jq -c 'select(.event == "ci")' "$TEAM_HOME/ledger.jsonl")" ""
  # The STOW of a full holder says it too.
  ci_wait_ends offline "$sha" 75 "team-ci-wait: the team holds offline"
  live b0000001 250000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "send to T7-builder (b0000001, 250k): T7 STOW; its paused stowed report goes to team-next --report, which launches the round; the checks of ${sha:0:8} could not be read (the team holds offline)"
}

@test "a pass that sends findings back looks at the reviewed head too, and names the PR's own failed checks" {
  local fix
  fix=$(commit two.txt "fix: findings 1 and 2")
  rereviewing "$fix" '[1, 2]'
  # The fix round reported review-ready, which logs no pr event, so the ledger is behind GitHub.
  jq -c --arg h "$fix" 'select(.event != "pr" or .head != $h)' "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/ledger"
  cp "$BATS_TEST_TMPDIR/ledger" "$TEAM_HOME/ledger.jsonl"
  look_red "$fix"
  sends_verdict r0000003 pass "$url" 'findings={"correctness":1}'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(fix_line 3 ".scratch/task/rereview-2.md, and the failed checks test-shards (2) and lint of ${fix:0:8} in $TEAM_HOME/tasks/T7/ci-${fix:0:8}.md")"
  # A pass that sends findings back is no pass yet, so it logs no pr event for them.
  assert_equal "$(jq -r 'select(.event == "pr") | .head' "$TEAM_HOME/ledger.jsonl")" "$sha"
  assert_equal "$(jq -c 'select(.event == "ci") | [.head, .outcome, .look]' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg h "$fix" '[$h, "failed", true]')"
}

# rereviewing <fix> <earlier sent_back as JSON> [<earlier review's other fields as a jq object>]:
# the PR logged at $sha and an earlier review of it (findings when it sent any back, else a
# pass, counting 2 blocking) with those fields, its widening among them, then the holder's fix
# pushed as <fix> and a rereviewer launched on brief-rereview-2, whose record names <fix>; GitHub
# has the PR at <fix>, the holder b0000001 is live at 120k, and rereview-2.md is the newest
# findings file.
rereviewing() {
  local verdict=findings
  [[ $2 != '[]' ]] || verdict=pass
  event pr "$(jq -cn --arg url "$url" --arg h "$sha" '{url: $url, head: $h}')"
  review_logged "$verdict" "$sha" "$2" '{"blocking": 2}'
  if [[ -n ${3:-} ]]; then
    jq -c "if .event == \"review\" then . + ${3} else . end" "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/ledger"
    cp "$BATS_TEST_TMPDIR/ledger" "$TEAM_HOME/ledger.jsonl"
  fi
  event pr "$(jq -cn --arg url "$url" --arg h "$1" '{url: $url, head: $h}')"
  jq -cn --arg url "$url" --arg h "$1" '{template: "rereview", project: "proj", values: {pr: $url, head: $h}}' \
    >"$TEAM_HOME/tasks/T7/brief-rereview-2.json"
  launched r0000003 brief-rereview-2 '["browser"]' reviewer
  pr_on_github "$1"
  live b0000001 120000
  echo "# rereview" >"$wt/.scratch/task/rereview-2.md"
}

@test "a second review in a row sending back widening findings pauses on the churn alarm, asking Daniel once with the line 4, and their answer brings back the holder's fix, STOW or recover line" {
  local fix count stow="T7 STOW; its paused stowed report goes to team-next --report, which launches the round" reason
  fix=$(commit two.txt "fix: findings 1 and 2")
  # The earlier review marked 2 and 4 widening, of which it sent back 2.
  rereviewing "$fix" '[1, 2]' '{widening: [2, 4]}'
  ask_stub
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":2}' 'widening=[3,4]'
  reason=$(churn_reason "3 and 4" "$fix" 2)
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event == "review") | {verdict, head, sent_back, widening}')" \
    "$(jq -cn --arg h "$fix" '{verdict: "findings", head: $h, sent_back: [3, 4], widening: [3, 4]}')"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$fix" "$reason")"
  assert_equal "$(ask_calls | jq -c '.[:3]')" "$(jq -cn --arg id "design-${fix:0:8}" '["T7", $id, "--file"]')"
  assert_equal "$(<"$STUB_FIXTURES/question-1")" "$(pause_question "$fix" "$reason" "3 and 4" .scratch/task/rereview-2.md churn)"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(outside_calls)" ""
  # A rerun logs nothing twice and asks nothing again, the earlier review still the one before.
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_contains "$output" "already logged review verdict=findings"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$count"
  assert_equal "$(tail -n 1 <<<"$output")" "$(awaited_line "$fix")"
  assert_equal "$(ask_calls | wc -l)" 1
  # Once Daniel answered, the round line, to a holder under the mark, at 250k, and gone.
  answered "$fix"
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(answered_line "$fix" "$(fix_line "3 and 4" .scratch/task/rereview-2.md)$(pause_step)")"
  live b0000001 250000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(answered_line "$fix" "send to T7-builder (b0000001, 250k): $stow")"
  live
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(answered_line "$fix" "T7-builder b0000001 is gone: recover it (the recover-worker skill), then send it $stow")"
  assert_equal "$(ask_calls | wc -l)" 1
  assert_equal "$(bg_calls)" ""
}

@test "Daniel's answer 3 or 5 sends the holder the step to name and test the failed fixes' shared assumption first, and 4, a revert, sends the plain line" {
  local fix
  fix=$(commit two.txt "fix: findings 1 and 2")
  rereviewing "$fix" '[1, 2]' '{widening: [2, 4]}'
  ask_stub
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":2}' 'widening=[3,4]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  answered "$fix" 4
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(answered_line "$fix" "$(fix_line "3 and 4" .scratch/task/rereview-2.md)")"
  answered "$fix" '**3**'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(answered_line "$fix" "$(fix_line "3 and 4" .scratch/task/rereview-2.md)$(pause_step)")"
  # An answer by the waiting list's number is read from its own part, a task id before the number is
  # no number, and an answer that holds no one number says so and carries the step, never the plain
  # line.
  answered "$fix" $'1. yes\n2. **3**' 2
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(answered_line "$fix" "$(fix_line "3 and 4" .scratch/task/rereview-2.md)$(pause_step)")"
  answered "$fix" 'T7 **4**'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(answered_line "$fix" "$(fix_line "3 and 4" .scratch/task/rereview-2.md)")"
  answered "$fix" 'one more round'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(answered_line "$fix" "$(fix_line "3 and 4" .scratch/task/rereview-2.md); team-next could not read Daniel's answer to design-${fix:0:8} as one number from 1 to 5, so read it as the design-pause skill's step 1 does, and if it is 3 or 5, send the builder this too: $(pause_step | cut -c3-)")"
}

@test "a churn pauses the same way whatever areas the review found, guardrails, permissions and secrets among them" {
  local fix
  fix=$(commit two.txt "fix: findings 1 and 2")
  rereviewing "$fix" '[1, 2]' '{widening: [1, 2]}'
  ask_stub
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":1}' 'guarded=["ci","guardrails","secrets"]' \
    'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$fix" "$(churn_reason 3 "$fix" "1 and 2")")"
  [[ $(<"$STUB_FIXTURES/question-1") != *guard* ]]
}

@test "a widening round after a review that sent back none, a widening one not sent back, or a finding sent back outside widening, prints the plain fix line" {
  local fix ledger=$BATS_TEST_TMPDIR/ledger-before earlier
  fix=$(commit two.txt "fix: findings 1 and 2")
  cp "$TEAM_HOME/ledger.jsonl" "$ledger"
  # The earlier review: a first review or a verify with no widening field, a verify that marked
  # none, one whose widening finding it did not send back, and a pass with nothing sent back.
  for earlier in '[1, 2]|{}' '[1, 2]|{widening: []}' '[1, 2]|{widening: [4]}' '[]|{widening: [2]}'; do
    cp "$ledger" "$TEAM_HOME/ledger.jsonl"
    rereviewing "$fix" "${earlier%%|*}" "${earlier#*|}"
    sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":1}' 'widening=[3]'
    run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
    assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 3 .scratch/task/rereview-2.md)"
  done
  # After a widening round: this one's widening finding not sent back, and one that sends back a
  # finding outside its widening.
  cp "$ledger" "$TEAM_HOME/ledger.jsonl"
  rereviewing "$fix" '[1, 2]' '{widening: [2]}'
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":1}' 'widening=[5]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 3 .scratch/task/rereview-2.md)"
  cp "$ledger" "$TEAM_HOME/ledger.jsonl"
  rereviewing "$fix" '[1, 2]' '{widening: [2]}'
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":1}' 'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,5 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line "3 and 5" .scratch/task/rereview-2.md)"
  # The counts do not say which number is which kind, so a plain note sent back outside widening
  # beside a serious finding in it is a plain fix round too.
  cp "$ledger" "$TEAM_HOME/ledger.jsonl"
  rereviewing "$fix" '[1, 2]' '{widening: [2]}'
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":1,"note-change":1}' 'change=[5]' \
    'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,5 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line "3 and 5" .scratch/task/rereview-2.md)"
}

@test "a pass that sends back widening findings on the second widening round in a row pauses on the churn alarm" {
  local fix
  fix=$(commit two.txt "fix: findings 1 and 2")
  rereviewing "$fix" '[1, 2]' '{widening: [1]}'
  ask_stub
  sends_verdict r0000003 pass "$url" 'findings={"correctness":1}' 'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$fix" "$(churn_reason 3 "$fix" 1)")"
  # No merge line: the fix line's only merge is its ff-only step.
  [[ ${output//git merge --ff-only/} != *merge* ]]
  assert_equal "$(bg_calls)" ""
}

# review_round <n> [<field>=<value>]...: the holder's fix n committed as $head and PR 9's head, on
# GitHub too, and a rereviewer r000001<n> launched on brief-rereview-<n>, whose record names it,
# which writes rereview-<n>.md and sends its findings verdict, one blocking finding and those
# fields; $id is the report's.
review_round() {
  head=$(commit "fix-$1.txt" "fix: round $1")
  event pr "$(jq -cn --arg url "$url" --arg h "$head" '{url: $url, head: $h}')"
  jq -cn --arg url "$url" --arg h "$head" '{template: "rereview", project: "proj", values: {pr: $url, head: $h}}' \
    >"$TEAM_HOME/tasks/T7/brief-rereview-$1.json"
  launched "r000001$1" "brief-rereview-$1" '["browser"]' reviewer
  pr_on_github "$head"
  echo "# rereview $1" >"$wt/.scratch/task/rereview-$1.md"
  sends_verdict "r000001$1" findings ".scratch/task/rereview-$1.md" 'findings={"blocking":1}' "${@:2}"
}

@test "a PR's 3rd and 6th review with findings pause the task by asking Daniel once, a pass between counting none; the 4th and 5th send the round" {
  local head h3 reason
  live b0000001 120000
  ask_stub
  # Two findings reviews logged by hand, and a pass between them, which counts none.
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_logged pass "$sha" '[]'
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_round 3
  h3=$head reason="its PR's 3rd review with findings"
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_contains "$output" "logged review verdict=findings"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$h3" "$reason")"
  assert_equal "$(ask_calls | jq -c '.[:3]')" "$(jq -cn --arg id "design-${h3:0:8}" '["T7", $id, "--file"]')"
  assert_equal "$(<"$STUB_FIXTURES/question-1")" "$(pause_question "$h3" "$reason" 1 .scratch/task/rereview-3.md)"
  [[ $output != *"send to"* ]]
  # The unanswered ask parks the task, and a rerun asks nothing again.
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(awaited_line "$h3")"
  assert_equal "$(ask_calls | wc -l)" 1
  # Answered, the rerun prints the round line.
  answered "$h3"
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(answered_line "$h3" "$(fix_line 1 .scratch/task/rereview-3.md)$(pause_step)")"
  # The 4th and 5th send the round as before.
  review_round 4
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 1 .scratch/task/rereview-4.md)"
  review_round 5
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 1 .scratch/task/rereview-5.md)"
  assert_equal "$(ask_calls | wc -l)" 1
  # The 6th pauses again.
  review_round 6
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$head" "its PR's 6th review with findings")"
  assert_equal "$(ask_calls | wc -l)" 2
  assert_equal "$(bg_calls)" ""
}

@test "a phase's merged PR starts the count again, and a 3rd findings review that is a churn too pauses once naming both" {
  local head h3 reason
  live b0000001 120000
  ask_stub
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  event merged "$(jq -cn --arg url "$url" --arg h "$sha" '{pr: 9, url: $url, merge: "abc1234", head: $h, approval: "head",
    phases_left: [2]}')"
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  # The phase's 2nd, which would be the PR's 3rd counting the review before the merge.
  review_round 3 'widening=[1]'
  h3=$head
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 1 .scratch/task/rereview-3.md)"
  assert_equal "$(ask_calls)" ""
  # The phase's 3rd sends back a widening finding after the 2nd sent back one of its own.
  review_round 4 'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  reason="its PR's 3rd review with findings; and the churn alarm: findings 3 of the review of ${head:0:8} sit in what the fix since the last review added, as findings 1 of the review of ${h3:0:8} did"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$head" "$reason")"
  assert_equal "$(<"$STUB_FIXTURES/question-1")" "$(pause_question "$head" "$reason" 3 .scratch/task/rereview-4.md churn)"
  assert_equal "$(ask_calls | wc -l)" 1
}

@test "the count is the ledger's before the run: a 3rd findings review's report run again after a 4th still asks for the 3rd" {
  local head h3 id3
  # The last run looks at the earlier head, which the PR no longer has, and reads GitHub again
  # until its grace has passed in its own sleeps, which the stub counts and never waits out.
  looks_counted
  live b0000001 120000
  ask_stub 1 "door-discord could not do the post to T7's thread: Discord answered 403; nothing was posted"
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_round 3
  h3=$head id3=$id
  run_bin -1 --separate-stderr team-next T7 --sent-back 1 --report "$id3"
  review_round 4
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 1 .scratch/task/rereview-4.md)"
  ask_stub
  echo 0 >"$BATS_TEST_TMPDIR/looks"
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id3"
  (($(cat "$BATS_TEST_TMPDIR/looks") > 1))
  assert_contains "$output" "already logged review verdict=findings"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$h3" "its PR's 3rd review with findings")"
  assert_equal "$(ask_calls | jq -r '.[1]' | tail -n 1)" "design-${h3:0:8}"
}

@test "a team ask that exits 75 makes team-next exit 75 naming it, any other failure exit 1 with its last line, the review logged once, and a rerun asks" {
  local head count
  live b0000001 120000
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_round 3
  ask_stub 75 "door-discord is not connected: the post to T7's thread was not done; nothing is logged"
  run_bin -75 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_contains "$output" "logged review verdict=findings"
  assert_equal "$(tail -n 1 <<<"$stderr")" \
    "team-next: asking Daniel design-${head:0:8} waits on Discord: door-discord is not connected: the post to T7's thread was not done; nothing is logged; run the same command again"
  [[ $output != *paused* && $output != *"send to"* ]]
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  ask_stub 1 "the outbound content scan refused the question"
  run_bin -1 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$stderr")" "the outbound content scan refused the question"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$count"
  assert_equal "$(jq -c 'select(.event == "review" and .head == "'"$head"'")' "$TEAM_HOME/ledger.jsonl" | wc -l)" 1
  ask_stub
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$head" "its PR's 3rd review with findings")"
  assert_equal "$(ask_calls | wc -l)" 3
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$((count + 1))"
}

@test "a design pause with no PR yet, a gated project's, names the holder's branch in its question" {
  sed -i 's/^delivery = "direct-pr"/delivery = "no-mistakes"/' "$TEAM_HOME/projects.toml"
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  jq -cn --arg h "$sha" '{template: "reviewer", project: "proj", values: {head: $h}}' >"$TEAM_HOME/tasks/T7/brief-review.json"
  launched r0000002 brief-review '[]' reviewer
  live b0000001 90000
  ask_stub
  sends_verdict r0000002 findings .scratch/task/review.md 'findings={"blocking":1}'
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(paused_line "$sha" "its PR's 3rd review with findings")"
  assert_equal "$(sed -n 2p "$STUB_FIXTURES/question-1")" \
    "No PR yet: feat/T7-toil, reviewed at ${sha:0:8}; findings sent back: 1, in .scratch/task/review.md."
}

@test "in a project without design_watch, a PR's 3rd and 6th review with findings send the round and ask nothing" {
  local head
  no_design_watch
  live b0000001 120000
  ask_stub
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_logged findings "$sha" '[1]' '{"blocking": 1}'
  review_round 3
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 1 .scratch/task/rereview-3.md)"
  review_round 4
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  review_round 5
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  review_round 6
  run_bin -0 --separate-stderr team-next T7 --sent-back 1 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "$(fix_line 1 .scratch/task/rereview-6.md)"
  assert_equal "$(ask_calls)" ""
  [[ $(jq -c 'select(.event == "asked")' "$TEAM_HOME/ledger.jsonl") == "" ]]
}

@test "in a project without design_watch, a second review in a row sending back widening findings prints the churn line, carrying the holder's fix, STOW or recover line, logged once and launching nothing" {
  no_design_watch
  local fix count stow="T7 STOW; its paused stowed report goes to team-next --report, which launches the round"
  fix=$(commit two.txt "fix: findings 1 and 2")
  # The earlier review marked 2 and 4 widening, of which it sent back 2.
  rereviewing "$fix" '[1, 2]' '{widening: [2, 4]}'
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":2}' 'widening=[3,4]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event == "review") | {verdict, head, sent_back, widening}')" \
    "$(jq -cn --arg h "$fix" '{verdict: "findings", head: $h, sent_back: [3, 4], widening: [3, 4]}')"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(churn_line "3 and 4" "$fix" 2 decide "$(fix_line "3 and 4" .scratch/task/rereview-2.md)")"
  assert_equal "$(bg_calls)" ""
  assert_equal "$(outside_calls)" ""
  # A rerun logs nothing twice and prints the same line, the earlier review still the one before.
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_contains "$output" "already logged review verdict=findings"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$count"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(churn_line "3 and 4" "$fix" 2 decide "$(fix_line "3 and 4" .scratch/task/rereview-2.md)")"
  # A holder at 250k gets the STOW, and a gone one is recovered first.
  live b0000001 250000
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(churn_line "3 and 4" "$fix" 2 decide "send to T7-builder (b0000001, 250k): $stow")"
  live
  run_bin -0 --separate-stderr team-next T7 --sent-back 3,4 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(churn_line "3 and 4" "$fix" 2 decide "T7-builder b0000001 is gone: recover it (the recover-worker skill), then send it $stow")"
  assert_equal "$(bg_calls)" ""
}

@test "in a project without design_watch, a churn on a review that found guardrails, permissions or secrets says to ask Daniel naming them; any other area says decide" {
  no_design_watch
  local fix ask
  fix=$(commit two.txt "fix: findings 1 and 2")
  rereviewing "$fix" '[1, 2]' '{widening: [1, 2]}'
  ask="the review found guarded areas guardrails, so ask Daniel with team ask T7 <an id> --file <the question>"
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":1}' 'guarded=["ci","guardrails"]' 'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(churn_line 3 "$fix" "1 and 2" "$ask" "$(fix_line 3 .scratch/task/rereview-2.md)")"
  ask="the review found guarded areas secrets and permissions, so ask Daniel with team ask T7 <an id> --file <the question>"
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":1}' 'guarded=["secrets","deploy","permissions"]' 'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(churn_line 3 "$fix" "1 and 2" "$ask" "$(fix_line 3 .scratch/task/rereview-2.md)")"
  sends_verdict r0000003 findings .scratch/task/rereview-2.md 'findings={"blocking":1}' 'guarded=["ci"]' 'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(churn_line 3 "$fix" "1 and 2" decide "$(fix_line 3 .scratch/task/rereview-2.md)")"
}

@test "in a project without design_watch, a pass that sends back widening findings on the second widening round in a row prints the churn line" {
  no_design_watch
  local fix
  fix=$(commit two.txt "fix: findings 1 and 2")
  rereviewing "$fix" '[1, 2]' '{widening: [1]}'
  sends_verdict r0000003 pass "$url" 'findings={"correctness":1}' 'widening=[3]'
  run_bin -0 --separate-stderr team-next T7 --sent-back 3 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" \
    "$(churn_line 3 "$fix" 1 decide "$(fix_line 3 .scratch/task/rereview-2.md)")"
  # No merge line: the fix line's only merge is its ff-only step.
  [[ ${output//git merge --ff-only/} != *merge* ]]
  assert_equal "$(bg_calls)" ""
}

@test "a PAUSED stowed after a findings review launches the round's builder with every fact derived, once" {
  local count
  reviewing "$sha"
  review_logged findings "$sha" '[3, 5]' '{"blocking": 2}'
  event 'done' '{role: "reviewer", session: "r0000002"}'
  echo "# review" >"$wt/.scratch/task/review.md"
  count=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  sends builder paused "why=stowed"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged paused reason=stowed cause=stow role=builder session=b0000001
brief $TEAM_HOME/tasks/T7/brief-round-1.md
launched T7-builder c0000001"
  assert_equal "$(record round-1 | jq -cS .)" "$(jq -cnS --arg url "$url" '{template: "builder-round",
    values: {findings: "3 and 5", findings_file: ".scratch/task/review.md", goal: "Coordinator toil goes to the scripts.", pr: $url}}')"
  assert_equal "$(logged_from $((count + 1)) | jq -c 'select(.event == "launch") | {role, worktree, toolkits, brief}')" \
    "$(jq -cn --arg wt "$wt" '{role: "builder", worktree: $wt, toolkits: ["browser", "spec-review"], brief: "brief-round-1"}')"
  # A second stow after that launch launches nothing.
  sends builder paused "why=stowed"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged paused reason=stowed cause=stow role=builder session=c0000001
no hand-off for PAUSED stowed: no review's sent-back findings or failed checks wait for a round"
  assert_equal "$(bg_calls | wc -l)" 1
}

@test "a PAUSED stowed after a findings review launches the round though a later phase's ticket builder launched since, which takes no round" {
  reviewing "$sha"
  review_logged findings "$sha" '[3]' '{"blocking": 1}'
  event 'done' '{role: "reviewer", session: "r0000002"}'
  echo "# review" >"$wt/.scratch/task/review.md"
  later_ticket_live 250000 90000
  sends b0000001 paused "why=stowed"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged paused reason=stowed cause=stow role=builder session=b0000001
brief $TEAM_HOME/tasks/T7/brief-round-1.md
launched T7-builder c0000001"
  assert_equal "$(jq -c 'select(.event == "launch" and .brief == "brief-round-1") | .worktree' "$TEAM_HOME/ledger.jsonl")" \
    "$(jq -cn --arg wt "$wt" '$wt')"
}

@test "a PAUSED stowed whose round launch failed finishes on the rerun; one after a pass, or a re-review, launches nothing" {
  reviewing "$sha"
  review_logged findings "$sha" '[3]' '{"blocking": 1}'
  echo "# review" >"$wt/.scratch/task/review.md"
  touch "$STUB_FIXTURES/fail-once"
  sends builder paused "why=stowed"
  run_bin -1 team-next T7 --report "$id"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged paused reason=stowed cause=stow role=builder session=b0000001
brief $TEAM_HOME/tasks/T7/brief-round-1.md
launched T7-builder c0000001"
  # The next round's stow after a re-review that had findings takes round-2.
  launched r0000003 brief-rereview-2 '[]' reviewer
  review_logged findings "$sha" '[4]' '{"blocking": 1}'
  sends builder paused "why=stowed"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "brief $TEAM_HOME/tasks/T7/brief-round-2.md"
  # A reviewer launched since the findings review means they were handed on.
  review_logged findings "$sha" '[6]' '{"blocking": 1}'
  launched r0000004 brief-rereview-3 '[]' reviewer
  sends builder paused "why=stowed"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "no hand-off for PAUSED stowed"
  # After a pass, nothing.
  review_logged pass "$sha" '[]'
  sends builder paused "why=stowed"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$output" "no hand-off for PAUSED stowed"
  # The failed launch, round-1's and round-2's.
  assert_equal "$(bg_calls | wc -l)" 3
}

@test "a PAUSED stowed whose reason goes on after the word stowed is a stow; one that only starts with its letters is not" {
  reviewing "$sha"
  review_logged findings "$sha" '[3]' '{"blocking": 1}'
  echo "# review" >"$wt/.scratch/task/review.md"
  sends builder paused "why=stowedaway"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$(tail -n 1 <<<"$output")" "no hand-off for PAUSED"
  sends builder paused "why=stowed, handoff.md written"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_equal "$output" "already logged paused reason=stowed, handoff.md written cause=stow role=builder session=b0000001
brief $TEAM_HOME/tasks/T7/brief-round-1.md
launched T7-builder c0000001"
}

# attached <call as JSON>: the names of the pictures a team ask or team post call attaches, in
# order.
attached() {
  jq -c '[range(length) as $i | select(.[$i] == "--attach") | .[$i + 1] | split("/") | last]' <<<"$1"
}

# pass_reported <head> [<n>]: the reviewer's pass of <head> on PR 9, which GitHub has there; with
# <n>, the n-th review, of a head no pr event names yet. $id is the report's.
pass_reported() {
  if [[ -z ${2:-} ]]; then
    reviewing "$1"
    pr_on_github "$1"
    sends_verdict r0000002 pass "$url"
  else
    event pr "$(jq -cn --arg url "$url" --arg h "$1" '{url: $url, head: $h}')"
    jq -cn --arg url "$url" --arg h "$1" '{template: "rereview", project: "proj", values: {pr: $url, head: $h}}' \
      >"$TEAM_HOME/tasks/T7/brief-rereview-$2.json"
    launched "r000001$2" "brief-rereview-$2" '["browser"]' reviewer
    pr_on_github "$1"
    sends_verdict "r000001$2" pass "$url"
  fi
}

# pick_asked <id> <differences>: the line team-next prints having asked Daniel <id>.
pick_asked() {
  echo "paused: asked Daniel $1 (the build differs from their pick in $2); take their answer with team answer T7 $1 <message id>, then run this same command again"
}

# pick_awaited <id>: the line a rerun prints while the ask <id> is unanswered.
pick_awaited() {
  echo "paused: Daniel's answer to $1 is awaited; nothing is handed on until then"
}

# pick_fix_line <differences> <id> <answer>: the fix message to the holder b0000001 at 120k for
# those differences of the comparison $c8.
pick_fix_line() {
  echo "send to T7-builder (b0000001, 120k): T7 fix $1, the differences from Daniel's pick they want fixed (their answer to $2: $3), listed in .scratch/task/pick/asked-$c8.json on the same branch, each as narrowly as it asks (a fix that would reach shapes it does not name is a T7 QUESTION first), then deliver again as your brief says$(ff_step)"
}

# missing_line <head> <what>: the line of a pass whose comparison lacks <what>.
missing_line() {
  echo "merge pick: no comparison of ${1:0:8} with Daniel's pick: render team-brief T7 rereview --set since=\"$2\""
}

@test "a pass of a task with a pick and no whole comparison at the reviewed head prints the merge pick line alone, and with no option due it hands on" {
  local pick=$wt/.scratch/task/pick
  live b0000001 120000
  ask_stub
  picked B2 C1
  pass_reported "$sha"
  hands_on "$(missing_line "$sha" "there is no comparison of B2 and C1 with the pick yet")"
  assert_equal "$(grep -c 'checks: arm' <<<"$output")" 0
  compared 1234567890123456789012345678901234567890 '[]' B2/phone B2/desktop C1/phone C1/desktop
  hands_on "$(missing_line "$sha" "the comparison of B2 and C1 with the pick is of 12345678, an earlier head")"
  # A picture of the pick with no pair, and a pair whose file is gone.
  compared "$sha" '[]' B2/phone B2/desktop C1/phone
  rm "$pick"/pair-B2-desktop-*.png
  hands_on "$(missing_line "$sha" "the comparison has no pair of B2 desktop and C1 desktop")"
  assert_equal "$(post_calls)$(ask_calls)" ""
  # An option whose ticket is not done is not due, so nothing is compared.
  rm "$pick/compare.json"
  printf '%s\n' "# Spec" "" "Pick: $pick_hash; B2 by 01, C1 by 01" >"$wt/.scratch/task/spec.md"
  hands_on "$(arm_line "$sha")"
  assert_equal "$(post_calls)$(ask_calls)" ""
}

@test "a comparison with no difference is posted once, 10 pairs in a message, and the pass goes on; Discord down is exit 75 and a rerun posts the rest" {
  live b0000001 120000
  ask_stub
  picked A1 A2 A3 A4 A5 A6
  compared "$sha" '[]' A{1..6}/{phone,desktop}
  pass_reported "$sha"
  post_ends 75 "Discord is down" 2
  run_bin -75 --separate-stderr team-next T7 --report "$id"
  assert_contains "$stderr" "posting the comparison with Daniel's pick waits on Discord: Discord is down; run the same command again"
  [[ $output != *"checks: arm"* ]]
  hands_on "$(arm_line "$sha")"
  assert_equal "$(post_calls | wc -l)" 3
  assert_equal "$(attached "$(post_calls | sed -n 1p)")" "$(pair_names | jq -c '.[:10]')"
  assert_equal "$(attached "$(post_calls | sed -n 3p)")" "$(pair_names | jq -c '.[10:]')"
  assert_equal "$(<"$STUB_FIXTURES/post-1")" "Your pick beside the built screen at ${sha:0:8}."
  hands_on "$(arm_line "$sha")"
  assert_equal "$(post_calls | wc -l)" 3
  assert_equal "$(ask_calls)" ""
  # Another failure of the post hands nothing on.
  compared "$sha" '[]' A{1..6}/{phone,desktop} A1/wide
  post_ends 1 "no such thread"
  run_bin -1 --separate-stderr team-next T7 --report "$id"
  assert_contains "$stderr" "no such thread"
  [[ $output != *"checks: arm"* ]]
}

@test "a comparison with differences is asked once with its pairs; a 1 hands on, for a later head too whatever the reason, and one made again at the same head is asked anew" {
  local ask later first
  live b0000001 120000
  ask_stub 75 "Discord is down"
  picked B2
  compared "$sha" "$(differ "B2/phone/the button is lower/the bar is fixed" "B2/desktop/no shadow")" B2/phone B2/desktop
  pass_reported "$sha"
  run_bin -75 --separate-stderr team-next T7 --report "$id"
  assert_contains "$stderr" "asking Daniel pick-$c8 waits on Discord: Discord is down; run the same command again"
  ask_stub
  hands_on "$(pick_asked "pick-$c8" "2 places")"
  ask=$(ask_calls | tail -n 1)
  assert_equal "$(jq -c '.[:2]' <<<"$ask")" "[\"T7\",\"pick-$c8\"]"
  assert_equal "$(attached "$ask")" "$(pair_names)"
  assert_equal "$(<"$STUB_FIXTURES/question-2")" "T7 is built, and differs from your pick in 2 places.
PR: $url, reviewed at ${sha:0:8}.
**d1** B2 phone: the button is lower (the reason: the bar is fixed)
**d2** B2 desktop: no shadow (no reason was given)
Reply with the number of one:
**1** Keep it as built.
**2** Fix them all.
**3** Fix only some: write 3 and their names, such as \`3 d1\`, and the rest stay as built."
  assert_equal "$(jq -c . "$wt/.scratch/task/pick/asked-$c8.json")" \
    "$(differ "B2/phone/the button is lower/the bar is fixed" "B2/desktop/no shadow")"
  hands_on "$(pick_awaited "pick-$c8")"
  assert_equal "$(ask_calls | wc -l)" 2
  answered_ask "pick-$c8" "1 Keep it as built"
  hands_on "$(arm_line "$sha")"
  assert_equal "$(post_calls)" ""
  # The same differences at a later head, one for another reason, post their pictures and ask
  # nothing.
  later=$(commit later.txt "feat: later")
  compared "$later" "$(differ "B2/phone/the button is lower/another reason" "B2/desktop/no shadow")" B2/phone B2/desktop
  pass_reported "$later" 2
  hands_on "$(arm_line "$later")"
  assert_equal "$(post_calls | wc -l)" 1
  assert_equal "$(attached "$(post_calls)")" "$(pair_names)"
  # Made again there with a new difference, only that one is asked.
  first=$c8
  compared "$later" "$(differ "B2/phone/the button is lower" "B2/phone/the title is blue")" B2/phone B2/desktop
  [[ $c8 != "$first" ]]
  hands_on "$(pick_asked "pick-$c8" "1 place")"
  assert_equal "$(sed -n 3,4p "$STUB_FIXTURES/question-3")" "**d1** B2 phone: the title is blue (no reason was given)
Reply with the number of one:"
}

@test "in a task of two projects each pass is held to the comparison in its own project's worktree" {
  local line
  second_repo
  live b0000001 120000 b0000002 80000
  ask_stub
  picked B2
  mkdir -p "$wt_other/.scratch/task/pick"
  wt=$wt_other compared "$head_other" "$(differ "B2/phone/no shadow")" B2/phone B2/desktop
  pass_reported "$sha"
  hands_on "$(missing_line "$sha" "there is no comparison of B2 with the pick yet")"
  jq -cn --arg h "$head_other" '{template: "reviewer", project: "other", values: {head: $h}}' >"$TEAM_HOME/tasks/T7/brief-review-2.json"
  launched_in other r0000003 brief-review-2 reviewer
  sends_verdict r0000003 pass "$head_other"
  hands_on "$(pick_asked "pick-$c8" "1 place")"
  assert_equal "$(attached "$(ask_calls)")" "$(wt=$wt_other pair_names)"
  assert_equal "$(sed -n 2p "$STUB_FIXTURES/question-1")" "No PR yet: feat/T7-toil, reviewed at ${head_other:0:8}."
  answered_ask "pick-$c8" "3 d1"
  line=$(pick_fix_line "d1 (B2 phone: no shadow)" "pick-$c8" "3 d1" | sed 's/(b0000001, 120k)/(b0000002, 80k)/')
  # With no PR there is no branch to bring up to date first.
  hands_on "${line%"$(ff_step)"}"
}

@test "a 2 hands the builder every difference, and 3 d1 d3 those two, the third accepted at that head and later ones" {
  local later first d1="d1 (B2 phone: the button is lower)" d2="d2 (B2 phone: the title is blue)" d3="d3 (B2 desktop: no shadow)"
  local -a all=("B2/phone/the button is lower" "B2/phone/the title is blue" "B2/desktop/no shadow")
  live b0000001 120000
  ask_stub
  picked B2
  compared "$sha" "$(differ "${all[@]}")" B2/phone B2/desktop
  pass_reported "$sha"
  hands_on "$(pick_asked "pick-$c8" "3 places")"
  assert_contains "$(<"$STUB_FIXTURES/question-1")" 'such as `3 d1 d3`, and'
  answered_ask "pick-$c8" 2
  hands_on "$(pick_fix_line "$d1, $d2 and $d3" "pick-$c8" 2)"
  # The latest answer counts.
  answered_ask "pick-$c8" "3 d1 d3"
  hands_on "$(pick_fix_line "$d1 and $d3" "pick-$c8" "3 d1 d3")"
  [[ $output != *"checks: arm"* ]]
  # The builder fixed d1: d2 is accepted, d3 is asked again.
  later=$(commit later.txt "fix: d1")
  compared "$later" "$(differ "${all[1]}" "${all[2]}")" B2/phone B2/desktop
  pass_reported "$later" 2
  hands_on "$(pick_asked "pick-$c8" "1 place")"
  assert_equal "$(sed -n 3p "$STUB_FIXTURES/question-2")" "**d1** B2 desktop: no shadow (no reason was given)"
  # Made again with d3 fixed too, while that ask is open: the comparison is posted, and the pass
  # waits for the answer, since an open ask refuses what comes after it.
  first=$c8
  compared "$later" "$(differ "${all[1]}")" B2/phone B2/desktop B2/wide
  hands_on "$(pick_awaited "pick-$first")"
  assert_equal "$(attached "$(post_calls | tail -n 1)")" "$(pair_names | jq -c '.[2:]')"
  answered_ask "pick-$first" 1
  hands_on "$(arm_line "$later")"
  assert_equal "$(post_calls | wc -l)" 1
  # The rest is accepted at the head after too, whose pairs are posted.
  later=$(commit later.txt "fix: d3")
  compared "$later" "$(differ "${all[1]}")" B2/phone B2/desktop
  pass_reported "$later" 3
  hands_on "$(arm_line "$later")"
  assert_equal "$(attached "$(post_calls | tail -n 1)")" "$(pair_names)"
  # A holder with little room left is stowed.
  compared "$later" "$(differ "B2/desktop/the page scrolls")" B2/phone B2/desktop
  hands_on "$(pick_asked "pick-$c8" "1 place")"
  answered_ask "pick-$c8" 2
  live b0000001 250000
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "T7 STOW; its paused stowed report goes to team-next --report, which launches the round"
}

@test "a 2 or a 3 hands the builder its fixes at its head whatever the comparison says once made again" {
  local answer asked line
  local -a differences
  live b0000001 120000
  ask_stub
  picked B2
  for answer in 2 "3 d2"; do
    differences=("B2/desktop/no shadow")
    [[ $answer == 2 ]] || differences=("B2/phone/the button is lower" "B2/desktop/no border")
    compared "$sha" "$(differ "${differences[@]}")" B2/phone B2/desktop
    [[ -n ${asked:-} ]] || pass_reported "$sha"
    hands_on "$(pick_asked "pick-$c8" "$([[ $answer == 2 ]] && echo "1 place" || echo "2 places")")"
    asked=pick-$c8
    answered_ask "$asked" "$answer"
    line=$(pick_fix_line "$([[ $answer == 2 ]] && echo "d1 (B2 desktop: no shadow)" || echo "d2 (B2 desktop: no border)")" "$asked" "$answer")
    compared "$sha" '[]' B2/phone B2/desktop
    hands_on "$line"
    # Nor does another difference listed in its place, or no comparison at all, let it go.
    compared "$sha" "$(differ "B2/phone/the title is blue")" B2/phone B2/desktop
    hands_on "$line"
    rm "$wt/.scratch/task/pick/compare.json"
    hands_on "$line"
    answered_ask "$asked" 1
  done
  compared "$sha" '[]' B2/phone B2/desktop
  hands_on "$(arm_line "$sha")"
}

@test "the list asked about is never written through a link, in its name or in a directory above it" {
  local pick=$wt/.scratch/task/pick outside=$BATS_TEST_TMPDIR/outside name
  live b0000001 120000
  ask_stub
  picked B2
  compared "$sha" "$(differ "B2/phone/no shadow")" B2/phone B2/desktop
  pass_reported "$sha"
  # A list team-next can read, so that it comes as far as writing its own.
  echo "[]" >"$outside"
  for name in "asked-$c8.json.new" "asked-$c8.json"; do
    ln -s "$outside" "$pick/$name"
    run_bin -1 --separate-stderr team-next T7 --report "$id"
    assert_contains "$stderr" "is a link"
    assert_equal "$(<"$outside")" "[]"
    rm "$pick/$name"
  done
  mv "$pick" "$BATS_TEST_TMPDIR/pick"
  ln -s "$BATS_TEST_TMPDIR/pick" "$pick"
  run_bin -1 --separate-stderr team-next T7 --report "$id"
  assert_contains "$stderr" "is reached through a link"
  run -1 compgen -G "$BATS_TEST_TMPDIR/pick/asked-*"
  assert_equal "$(ask_calls)" ""
}

@test "an answer about the differences that is not plainly one choice accepts nothing and is asked once more under the next id, quoting it" {
  local answer n=1 ask
  live b0000001 120000
  ask_stub
  picked B2
  compared "$sha" "$(differ "B2/phone/the button is lower" "B2/phone/the title is blue" "B2/desktop/no shadow")" B2/phone B2/desktop
  pass_reported "$sha"
  hands_on "$(pick_asked "pick-$c8" "3 places")"
  ask=pick-$c8
  for answer in "1, but fix d2" "2, not d1" 3 "3 d1 d9" "3 d2 can stay" "looks good to me"; do
    answered_ask "$ask" "$answer"
    n=$((n + 1)) ask=pick-$c8-$n
    hands_on "$(pick_asked "$ask" "3 places")"
    assert_equal "$(sed -n 1p "$STUB_FIXTURES/question-$n")" \
      "I could not read \"$answer\", so nothing is accepted yet: T7 differs from your pick in 3 places."
    assert_equal "$(tail -n +2 "$STUB_FIXTURES/question-$n")" "$(tail -n +2 "$STUB_FIXTURES/question-1")"
    [[ $output != *"checks: arm"* && $output != *"send to"* ]]
    hands_on "$(pick_awaited "$ask")"
  done
  assert_equal "$(ask_calls | wc -l)" 7
  # The pairs went with the first ask alone.
  assert_equal "$(ask_calls | tail -n +2 | grep -c -- --attach)" 0
  answered_ask "$ask" 1
  hands_on "$(arm_line "$sha")"
}

@test "twelve pairs with a difference are one post of two and one ask with ten" {
  live b0000001 120000
  ask_stub
  picked A1 A2 A3 A4 A5 A6
  compared "$sha" "$(differ "A1/phone/no shadow")" A{1..6}/{phone,desktop}
  pass_reported "$sha"
  hands_on "$(pick_asked "pick-$c8" "1 place")"
  assert_equal "$(post_calls | wc -l)" 1
  assert_equal "$(attached "$(post_calls)")" "$(pair_names | jq -c '.[:2]')"
  assert_equal "$(ask_calls | wc -l)" 1
  assert_equal "$(attached "$(ask_calls)")" "$(pair_names | jq -c '.[2:]')"
  # Once the comparison is in the thread, an ask of it posts nothing more.
  answered_ask "pick-$c8" "no idea"
  hands_on "$(pick_asked "pick-$c8-2" "1 place")"
  assert_equal "$(post_calls | wc -l)" 1
}

@test "a pass with a pick and no PR yet, a gated project's, asks about the differences and, once kept, sends the builder on" {
  sed -i 's/^delivery = "direct-pr"/delivery = "no-mistakes"/' "$TEAM_HOME/projects.toml"
  jq -cn --arg h "$sha" '{template: "reviewer", project: "proj", values: {head: $h}}' >"$TEAM_HOME/tasks/T7/brief-review.json"
  launched r0000002 brief-review '[]' reviewer
  live b0000001 90000
  ask_stub
  picked B2
  compared "$sha" "$(differ "B2/phone/no shadow")" B2/phone B2/desktop
  sends_verdict r0000002 pass "$sha"
  hands_on "$(pick_asked "pick-$c8" "1 place")"
  assert_equal "$(sed -n 2p "$STUB_FIXTURES/question-1")" "No PR yet: feat/T7-toil, reviewed at ${sha:0:8}."
  answered_ask "pick-$c8" 1
  hands_on "send to T7-builder (b0000001, 90k): T7 the review of ${sha:0:8} passed: go on with your delivery"
}

@test "a PAUSED stowed after Daniel's 3 on the differences launches the round's builder with those to fix, once, though the holder compared again" {
  local asked
  live b0000001 250000
  ask_stub
  picked B2
  compared "$sha" "$(differ "B2/phone/the button is lower" "B2/desktop/no shadow")" B2/phone B2/desktop
  pass_reported "$sha"
  hands_on "$(pick_asked "pick-$c8" "2 places")"
  answered_ask "pick-$c8" "3 d2"
  run_bin -0 --separate-stderr team-next T7 --report "$id"
  assert_contains "$(tail -n 1 <<<"$output")" "T7 STOW"
  # The holder began the fix: its own look compare replaced the comparison Daniel answered.
  asked=$c8
  compared 1234567890123456789012345678901234567890 '[]' B2/phone
  sends builder paused "why=stowed"
  hands_on "launched T7-builder c0000001"
  assert_equal "$(record round-1 | jq -c '[.template, .values.findings, .values.findings_file]')" "$(jq -cn --arg c8 "$asked" '["builder-round",
    "d2 (B2 desktop: no shadow), the differences from Daniel'\''s pick they want fixed (their answer to pick-\($c8): 3 d2)",
    ".scratch/task/pick/asked-\($c8).json"]')"
  sends builder paused "why=stowed"
  hands_on "no hand-off for PAUSED stowed: no review's sent-back findings or failed checks wait for a round"
  assert_equal "$(bg_calls | wc -l)" 1
}

@test "team-next reaches Discord only through to_discord's team ask and team post, and team-merge only at a passed checks wait, and the manual's steps 5 and 6 name the verdicts and the stow" {
  if grep -En 'sibling team-(post|answer|inbox|thread)|sibling team (ask|post|answer|conversation)|/team-(post|merge|ask|answer|inbox|thread)\b|discord_api|\bcurl\b' \
    "$REPO_ROOT/bin/team-next"; then return 1; fi
  # Its one team-merge is a passed checks wait's.
  assert_equal "$(grep -c 'sibling team-merge' "$REPO_ROOT/bin/team-next")" 1
  assert_equal "$(grep -c 'sibling team "$@"' "$REPO_ROOT/bin/team-next")" 1
  assert_equal "$(grep -oE 'to_discord "[^"]*" [a-z]+' "$REPO_ROOT/bin/team-next" | sed 's/.* //' | sort)" "ask
ask
post"
  local manual=$REPO_ROOT/roles/coordinator.md
  grep -qF '`team-next` logs the pass if it stands for the PR head, launches the guard review a guarded change needs too, and says to arm the checks wait, `team-next T<n> --ci`' "$manual"
  grep -qF '`team-next` takes a `findings` verdict with `--sent-back <list>`' "$manual"
  grep -E '^\| `paused` `stowed` \|.*`team-next`' "$manual"
}
