#!/usr/bin/env bats
# shellcheck disable=SC2154 # head, approved, own, gh_dir and discord are helpers/merge.bash's
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own
# team-merge on the default word, the task's approved plan: a ready PR merges with no other word,
# and one the word does not hold for comes back to Daniel as the per-head ask.

load helpers/common
load helpers/inbox
load helpers/merge
load helpers/pick
load helpers/proof

COORDINATOR=1562486564871995482

# The plan's spec.md in the task directory.
SPEC() {
  echo "$BATS_TEST_TMPDIR/wt/.scratch/task/spec.md"
}

# The line a post on Daniel's plan names it by, linked: daniel_plan [<channel>]
daniel_plan() {
  echo "you approved, https://discord.com/channels/$INBOX_GUILD/${1:-1563}/1562661774950400000"
}

# The PR is of the team's own project by repo: proj's repo is the origin of the code checkout.
own_by_repo() {
  code_checkout
  git -C "${CODE_CHECKOUT:?}" remote set-url origin git@github.com:Owner/Proj.git
}

# The reason the default word gives on a PR of the team's own project.
OWN_REASON="the team's own project merges unattended only behind the reviewer App's check, which is not set up"

@test "a ready PR on a plan the coordinator approved merges on the default word with no other word" {
  default_word
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(stub_calls gh | jq -c 'select(.[0:2] == ["pr", "merge"])')" \
    "[\"pr\",\"merge\",\"5\",\"--repo\",\"owner/proj\",\"--squash\",\"--match-head-commit\",\"$head\"]"
  assert_equal "$(merged_events)" "$(jq -cn --arg m "$MERGE_SHA" --arg h "$head" --arg by "the plan $COORDINATOR_PLAN" '{task: "T14",
    event: "merged", pr: 5, merge: $m, head: $h, by: $by, project: "proj", branch: "feat/T14-tooling",
    url: "https://github.com/owner/proj/pull/5", approval: "default"}')"
  # No message of Daniel's is read for a plan the coordinator approved.
  assert_equal "$(reads)" ""
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "a ready PR on a plan Daniel approved merges on the default word, their message read back and linked" {
  default_word Daniel
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events)" "$(jq -cn --arg m "$MERGE_SHA" --arg h "$head" '{task: "T14", event: "merged",
    pr: 5, merge: $m, head: $h,
    by: "Discord message 1562661774950400000 in the task'"'"'s thread 1563, from daniel (757)",
    project: "proj", branch: "feat/T14-tooling", message: {door: "discord", id: "1562661774950400000"}, channel: {door: "discord", id: "1563"},
    url: "https://github.com/owner/proj/pull/5", approval: "default"}')"
  assert_equal "$(reads | tail -n 1)" "1563 1562661774950400000"
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "Daniel's approval in #coordinator counts when it is not in the task's thread" {
  default_word Daniel
  approved_by 757 "$COORDINATOR"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .by] | join(" ")')" \
    "default Discord message 1562661774950400000 in #coordinator $COORDINATOR, from daniel (757)"
}

@test "an approval team-log records hashes the plan's files as team-merge does, so the PR merges on it" {
  default_word
  jq -c 'select(.event != "plan-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T14 ruling on=plan level=minor 'what=Approve the plan' 'why=It is small' 'cost=A fix round'
  run_bin -0 team-log T14 plan-approved by=coordinator
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a legacy approval merges a product project's PR with no hash or scope check, as the coordinator's" {
  default_word
  jq -c 'select(.event != "plan-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 plan-approved '{by: "Daniel"}'
  echo "# changed" >"$(SPEC)"
  files src/tooling.py docs/tooling.md
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .by] | join(" ")')" "default the plan $COORDINATOR_PLAN"
  assert_equal "$(reads)" ""
}

@test "a plan changed since its approval is refused, naming each file that differs, is new or is gone, until approved again" {
  default_word
  echo "# T14 spec, edited" >"$(SPEC)"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md): approve it again" "$(ask_per_head)"
  echo docs/ >>"$BATS_TEST_TMPDIR/wt/.scratch/task/scope.txt"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md, .scratch/task/scope.txt): approve it again" \
    "$(ask_per_head)"
  rm "$BATS_TEST_TMPDIR/wt/.scratch/task/scope.txt"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md, .scratch/task/scope.txt): approve it again" \
    "$(ask_per_head)"
  # A file the approval did not hold is named too.
  scope
  echo src/ >"$BATS_TEST_TMPDIR/wt/.scratch/task/scope.txt"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/scope.txt): approve it again" "$(ask_per_head)"
  # Approved again over the plan as it is now, it merges.
  scope src/
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

# T14 as a small fix: the coordinator approves its plan.md alone, and its one builder, launched on
# it, then writes its own spec.md and a ticket it never reports done: small_fix
small_fix() {
  local task_dir=$BATS_TEST_TMPDIR/wt/.scratch/task
  default_word
  rm "$task_dir/spec.md" "$task_dir/scope.txt"
  jq -c 'select(.event != "plan-approved") | if .event == "opened" then .path = "small" else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  plan_approved coordinator
  launched builder b0000001
  mkdir -p "$task_dir/tickets"
  echo "# the builder's own spec" >"$task_dir/spec.md"
  printf '# 01\n\nBlocked by: None\n\n- [x] the fix\n' >"$task_dir/tickets/01-the-fix.md"
}

# A launch of T14's <role> as session <id>: launched <role> <id>
launched() {
  event T14 launch "{role: \"$1\", session: \"$2\", worktree: \"$BATS_TEST_TMPDIR/wt\", toolkits: [], project: \"proj\",
    branch: \"feat/T14-tooling\", machine: \"m\", brief: \"brief\"}"
}

@test "a small fix whose builder wrote its own spec and ticket merges on its approved plan, as the whole task" {
  small_fix
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, has("phases_left")]')" '["default",false]'
  stub_reply claude "[]"
  run_bin -0 team-state T14 --json
  assert_equal "$(jq -r .phase <<<"$output")" merged
}

@test "a small fix approved again once its builder wrote its own spec and ticket still merges as the whole task" {
  small_fix
  run_bin -0 team-log T14 ruling on=plan level=minor 'what=Approve the plan again' 'why=It is small' 'cost=A fix round'
  run_bin -0 team-log T14 plan-approved by=coordinator
  assert_equal "$(jq -c 'select(.event == "plan-approved") | .plan | keys' "$TEAM_HOME/ledger.jsonl" | tail -n 1)" \
    '[".scratch/task/spec.md","tasks/T14/plan.md"]'
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, has("phases_left")]')" '["default",false]'
}

@test "a small fix's own spec excuses no other change of its plan: plan.md, a new scope.txt, or a spec.md its approval named" {
  small_fix
  echo "# T14 plan, edited" >"$TEAM_HOME/tasks/T14/plan.md"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (tasks/T14/plan.md): approve it again" "$(ask_per_head)"
  echo src/ >"$BATS_TEST_TMPDIR/wt/.scratch/task/scope.txt"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (tasks/T14/plan.md, .scratch/task/scope.txt): approve it again" \
    "$(ask_per_head)"
  plan_approved coordinator
  echo "# the builder's own spec, edited" >"$(SPEC)"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md): approve it again" "$(ask_per_head)"
}

@test "a new spec.md is a changed plan on a small task a planner was launched for" {
  small_fix
  launched planner a0000001
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md): approve it again" "$(ask_per_head)"
}

@test "a new spec.md is a changed plan on a feature" {
  small_fix
  jq -c 'if .event == "opened" then .path = "feature" else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md): approve it again" "$(ask_per_head)"
}

@test "a plan whose worktree is not on this machine is refused as changed, since its spec and scope cannot be read" {
  default_word
  mv "$BATS_TEST_TMPDIR/wt" "$BATS_TEST_TMPDIR/elsewhere"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md, .scratch/task/scope.txt): approve it again" \
    "$(ask_per_head)"
}

@test "a withdrawn plan approval is refused, naming the withdrawal, without asking Discord, and an approval again merges" {
  default_word Daniel
  event T14 plan-approval-withdrawn '{message: "1562676874444800000"}'
  refused "T14's plan approval was withdrawn at 2026-10-22T02:00:00Z in Discord message 1562676874444800000: approve the plan again" \
    "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
  assert_equal "$(reads)" ""
  scope src/
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

# A merge-default-<kind> logged under <task> for <scope> in Discord message <message>, in <channel>
# (#coordinator's by default): default_said <kind> <task> <scope> <message> [<channel>]
default_said() {
  event "$2" "merge-default-$1" "{scope: \"$3\", message: \"$4\", channel: \"${5:-$COORDINATOR}\"}"
}

# Message <message> on the stub Discord, in <channel> (#coordinator's by default), by user <author>
# (757, Daniel, by default): discord_has <message> [<channel>] [<author>]
discord_has() {
  jq -n --arg m "$1" --arg c "${2:-$COORDINATOR}" --arg a "${3:-757}" \
    '{id: $m, channel_id: $c, content: "give it back", author: {id: $a, username: "daniel"}}' >"$DISCORD_STUB_DIR/message-${2:-$COORDINATOR}-$1.json"
}

@test "the default word withdrawn for the task, its project or every project is refused, naming the withdrawal, its message never read" {
  default_word
  local scope named before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  for scope in task proj all; do
    case $scope in task) named=T14 ;; proj) named="project proj" ;; all) named="every project" ;; esac
    printf '%s\n' "$before" >"$TEAM_HOME/ledger.jsonl"
    default_said withdrawn "$(if [[ $scope == task ]]; then echo T14; else echo T9; fi)" $scope 1562676874444800000
    refused "the default word was withdrawn for $named at 2026-10-22T02:00:00Z in Discord message 1562676874444800000, and not given back since" \
      "$(ask_per_head ledger)"
    assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
    assert_equal "$(reads)" ""
  done
  # Another task's withdrawal, and another project's, do not touch it.
  printf '%s\n' "$before" >"$TEAM_HOME/ledger.jsonl"
  default_said withdrawn T9 task 1562676874444800000
  default_said withdrawn T9 conv 1562676874444800001
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a giving back read back from Discord in #coordinator or its task's thread gives the default word back" {
  default_word
  default_said withdrawn T9 all 1562676874444800000
  default_said restored T9 all 1562692000000000000
  discord_has 1562692000000000000
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .by] | join(" ")')" "default the plan $COORDINATOR_PLAN"
  # The giving back's message is read, the withdrawal's never.
  assert_equal "$(reads | tail -n 1)" "$COORDINATOR 1562692000000000000"

  # In the thread of the task it was logged under, read there.
  merge_again
  jq -c 'select(.event != "merge-default-restored")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T9 conversation '{conversation: "1999"}'
  default_said restored T9 all 1562692000000000000 1999
  discord_has 1562692000000000000 1999
  rm -f "$DISCORD_STUB_DIR/calls.jsonl"
  run_bin -0 team-merge T14
  assert_equal "$(reads)" "1999 1562692000000000000"
}

@test "a giving back Discord cannot show, by an author who is not Daniel, or in a channel neither #coordinator nor its task's thread holds nothing" {
  default_word
  default_said withdrawn T9 proj 1562676874444800000
  default_said restored T9 all 1562692000000000000
  local given="the default word was given back for every project at 2026-10-22T02:00:00Z in Discord message 1562692000000000000"
  refused "$given, which does not read back: message 1562692000000000000 is not in conversation 1562486564871995482" \
    "$(ask_per_head)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
  discord_has 1562692000000000000 "$COORDINATOR" 999
  refused "$given, which does not read back: message 1562692000000000000 is not Daniel's: its author is daniel (999)"
  # T14's thread is not T9's, so a giving back logged under T9 is never read there.
  jq -c 'select(.event != "merge-default-restored")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  default_said restored T9 all 1562692000000000000 1563
  discord_has 1562692000000000000 1563
  rm -f "$DISCORD_STUB_DIR/calls.jsonl"
  refused "$given, in channel 1563, which is neither #coordinator nor T9's thread"
  assert_equal "$(reads)" ""
}

@test "a giving back of all after a project's withdrawal gives that project back (T278 C3); one of another project leaves it withdrawn" {
  default_word
  default_said withdrawn T9 proj 1562676874444800000
  default_said restored T10 all 1562692000000000000
  discord_has 1562692000000000000
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default

  merge_again
  default_said withdrawn T9 all 1562676874444800002
  default_said restored T9 conv 1562692000000000001
  discord_has 1562692000000000001
  refused "the default word was withdrawn for every project at 2026-10-22T02:00:00Z in Discord message 1562676874444800002, and not given back since"
  default_said restored T14 task 1562692000000000003
  discord_has 1562692000000000003
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a task with only the retired plan-time and standing words, and no approved plan, merges nothing unattended" {
  jq -c 'select(.event != "merge-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  passed
  event T14 asked '{id: "plan-T14", text: "Approve the plan, and the merge with it?"}'
  event T14 merge-preapproved '{project: "proj", ask: "plan-T14", message: "1562661774950400000", scope: ["src/"]}'
  event T14 merge-standing "{project: \"all\", message: \"1562661774950400000\", channel: \"$COORDINATOR\"}"
  approved_by 757 "$COORDINATOR"
  refused "no merge-approved event for https://github.com/owner/proj/pull/5: Daniel's word is not recorded" \
    "T14 has no approved plan: no plan-approved is logged" "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 3
  assert_equal "$(reads)" ""
}

@test "an approval of Daniel's sent before the ask it answers is refused once read back, and one answering no ask of the task without asking Discord" {
  default_word Daniel
  # 1562631575961600000 is 01:00, an hour before the ask at 02:00.
  plan_approved Daniel 1562631575961600000
  daniel_said 1562631575961600000 1563 "approved"
  refused "message 1562631575961600000 was sent before 2026-10-22T02:00:00Z, the asked plan-T14, so it is not Daniel's word on this PR" \
    "$(ask_per_head)"
  assert_equal "$(reads)" "1563 1562631575961600000"

  jq -c 'select(.event != "asked")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  plan_approved Daniel
  refused "plan-approved answers the ask plan-T14, which T14 did not log before it" "$(ask_per_head)"
  assert_equal "$(reads)" "1563 1562631575961600000"
}

@test "an approval of Daniel's that Discord cannot show, or by an author who is not Daniel, is refused" {
  default_word Daniel
  rm "$DISCORD_STUB_DIR/message-1563-1562661774950400000.json"
  refused "message 1562661774950400000 is not in the task's conversation or #coordinator" \
    "$(ask_per_head)"
  approved_by 999
  refused "message 1562661774950400000 is not Daniel's: its author is daniel (999)" "$(ask_per_head)"
}

@test "the team's own project is refused on the default word by repo, by name and by path, with any approval, reading nothing more" {
  local by before
  own_by_repo
  for by in coordinator Daniel legacy; do
    default_word "${by/legacy/coordinator}"
    if [[ $by == legacy ]]; then event T14 plan-approved '{by: "Daniel"}'; fi
    files src/tooling.py .github/workflows/test.yml
    echo "# changed" >"$(SPEC)"
    before=$(stub_calls gh | jq -c 'select(.[1] // "" | test("/files"))' | wc -l)
    refused "$OWN_REASON" "$(ask_per_head ledger)"
    # Its one reason: no check of the plan, Daniel's message, the reviews or the paths.
    assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
    assert_equal "$(reads)" ""
    # The one file read is the proof gate's, which a per-head word needs too.
    assert_equal "$(($(stub_calls gh | jq -c 'select(.[1] // "" | test("/files"))' | wc -l) - before))" 1
  done
}

@test "the team's own project by name is refused on the default word, whatever its repo" {
  review_app_off
  default_word Daniel
  as_project agent-team
  refused "$OWN_REASON" "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
}

@test "the team's own project by path is refused on the default word" {
  review_app_off
  merging_the_code
  default_word Daniel
  refused "$OWN_REASON" "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
}

@test "the team's own project is refused on the default word after a per-head word that does not hold, both reasons named" {
  own_by_repo
  default_word Daniel
  event T14 merge-approved '{url: "https://github.com/owner/proj/pull/5", message: "1562661774950400000"}'
  approved_by 999
  refused "message 1562661774950400000 is not Daniel's: its author is daniel (999)" "$OWN_REASON" "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 3
  assert_equal "$(tail -n 1 <<<"$stderr")" "  $(ask_per_head ledger)"
}

@test "the team's own project still merges on the per-head word, its plan approved" {
  own_by_repo
  plan_md T14
  event T14 plan-approved '{by: "Daniel"}'
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .message.id] | join(" ")')" "head 1562661774950400000"
  assert_equal "$(posts)" ""
}

@test "another project merges on the default word with the team's own registered beside it" {
  code_checkout
  git -C "${CODE_CHECKOUT:?}" remote set-url origin https://github.com/owner/agent-team.git
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[agent-team]
repo = "owner/agent-team"
path = "agent-team"
base = "dev"
delivery = "direct-pr"
merge_method = "squash"
required_checks = ["test"]
task_dir = ".scratch/task"
docs = []
toolkits = []

[agent-team.pool]
provider = "git"
slots = ["slots/agent-team/1"]
TOML
  scan_values_empty
  default_word
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.project, .approval] | join(" ")')" "proj default"
  assert_equal "$(posted | jq -r .content | grep -c "on the plan $COORDINATOR_PLAN")" 1
}

@test "a PR from a branch that is not the task's is refused on the default word" {
  default_word
  pr_field '.headRefName = "feat/T15-other"'
  refused "PR #5 comes from feat/T15-other, not feat/T14-tooling, T14's branch for proj" "$(ask_per_head)"
}

@test "a PR from the branch a branch-renamed logged for the task merges on the default word, and one from the old branch does not" {
  default_word
  pr_field '.headRefName = "feat/T14-tooling-fresh"'
  refused "PR #5 comes from feat/T14-tooling-fresh, not feat/T14-tooling, T14's branch for proj" "$(ask_per_head)"
  event T14 branch-renamed '{project: "proj", branch: "feat/T14-tooling-fresh"}'
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .branch] | join(" ")')" "default feat/T14-tooling-fresh"
  merge_again
  pr_field '.headRefName = "feat/T14-tooling"'
  refused "PR #5 comes from feat/T14-tooling, not feat/T14-tooling-fresh, T14's branch for proj" "$(ask_per_head)"
}

@test "the task's branch for a project added by team-open --add is its worktree-added event's" {
  default_word
  jq -c 'if .event == "opened" then .project = "lib" | .branch = "feat/T14-lib" else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 worktree-added '{project: "proj", branch: "feat/T14-tooling", base: "dev", base_sha: "0123456", worktree: "/w/4"}'
  # The plan's task directory is its first project's, lib's, read through the registry.
  refused "the plan's files cannot be read" "$(ask_per_head untold)"
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[lib]
repo = "owner/lib"
path = "projects/lib"
base = "dev"
delivery = "direct-pr"
merge_method = "squash"
required_checks = ["test"]
task_dir = ".scratch/task"
docs = []
toolkits = []

[lib.pool]
provider = "git"
slots = ["slots/lib/1"]
TOML
  scan_values_empty
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .branch] | join(" ")')" "default feat/T14-tooling"
}

@test "a release-shaped PR, the base into another branch, is refused on the default word" {
  default_word
  pr_field '.baseRefName = "main" | .headRefName = "dev"'
  refused "PR #5 targets main, not proj's base dev" "PR #5 comes from dev, not feat/T14-tooling, T14's branch for proj" \
    "$(ask_per_head)"
}

@test "a PR with no review of its head is refused on the default word" {
  default_word
  jq -c 'select(.event != "review")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  passed 0fedcba9876543210
  refused "no review of the head ${head:0:7} is logged, so no reviewer has passed it" "$(ask_per_head ledger)"
}

@test "a PR whose latest review of its head found something is refused on the default word, and a later pass merges it" {
  default_word
  event T14 review "{verdict: \"findings\", head: \"${head:0:8}\",
    findings: {blocking: 0, correctness: 1, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}, guarded: []}"
  refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, is findings, not pass" "$(ask_per_head ledger)"
  passed "${head:0:7}"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a PR whose latest review of its head, a pass logged through team-log, sent findings back is refused on the default word" {
  default_word
  local counts='findings=blocking:0,correctness:1,security:0,real-data:0,note-change:0,note-before:0'
  run_bin -0 team-log T14 review verdict=pass head="$head" "$counts" sent_back=1 guarded=none
  local at
  at=$(jq -r 'select(.event == "review") | .ts' "$TEAM_HOME/ledger.jsonl" | tail -n 1)
  refused "the latest review of the head ${head:0:7}, at $at, is findings, not pass" "$(ask_per_head ledger)"
  # The verify pass that sends nothing back merges it.
  run_bin -0 team-log T14 review verdict=pass head="$head" "$counts" sent_back=none guarded=none
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a latest review of the head that logged no guarded areas, or named some, is refused, naming them" {
  default_word
  event T14 review "{verdict: \"pass\", head: \"$head\",
    findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}}"
  refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, logged no guarded areas, so no reviewer has said the change touches none" \
    "$(ask_per_head ledger)"
  event T14 review "{verdict: \"pass\", head: \"${head:0:7}\",
    findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}, guarded: [\"deploy\", \"secrets\"]}"
  refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, found the change touching guarded areas: deploy, secrets" \
    "$(ask_per_head ledger)"
  passed
  run_bin -0 team-merge T14
}

@test "each of the six guarded areas a review names holds the PR back; a retired one a review logged before names does not" {
  default_word
  local area
  for area in ci migrations deploy permissions secrets guardrails; do
    event T14 review "{verdict: \"pass\", head: \"$head\",
      findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}, guarded: [\"$area\"]}"
    refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, found the change touching guarded areas: $area" \
      "$(ask_per_head ledger)"
  done
  # A review logged before T276 that named dependencies or settings, as team-log took then.
  event T14 review "{verdict: \"pass\", head: \"$head\",
    findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0},
    guarded: [\"dependencies\", \"settings\", \"migrations\"]}"
  refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, found the change touching guarded areas: migrations" \
    "$(ask_per_head ledger)"
  [[ $stderr != *dependencies* && $stderr != *settings* ]]
  event T14 review "{verdict: \"pass\", head: \"$head\",
    findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0},
    guarded: [\"dependencies\", \"settings\"]}"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a review of the task with a security or real-data finding, even fixed later, or with no finding counts, is refused, naming its head and time" {
  default_word
  ledger_line '{ts: "2026-10-21T10:00:00Z", task: "T14", event: "review", verdict: "findings", head: "0fedcba98",
    findings: {blocking: 1, correctness: 0, security: 1, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  ledger_line '{ts: "2026-10-21T11:00:00Z", task: "T14", event: "review", verdict: "findings", head: "1234567ab",
    findings: {blocking: 0, correctness: 0, security: 2, "real-data": 3, "note-change": 1, "note-before": 0}, guarded: []}'
  ledger_line '{ts: "2026-10-21T12:00:00Z", task: "T14", event: "review", verdict: "findings", head: "7654321cd"}'
  ledger_line '{ts: "2026-10-21T13:00:00Z", task: "T15", event: "review", verdict: "findings", head: "abcdef012"}'
  passed
  refused "the review of the head 0fedcba, at 2026-10-21T10:00:00Z, counted 1 security finding: such a finding on the task, even fixed, comes back to Daniel" \
    "the review of the head 1234567, at 2026-10-21T11:00:00Z, counted 2 security findings and 3 real-data findings: such a finding on the task, even fixed, comes back to Daniel" \
    "the review of the head 7654321, at 2026-10-21T12:00:00Z, logged no finding counts, so whether it found a security or real-data issue is not known" \
    "$(ask_per_head ledger)"
  [[ $stderr != *abcdef0* ]]
}

@test "the default word reads the PR's files across pages, each rename's old path too" {
  default_word
  files src/a.py 'old/b.py=>src/b.py'
  jq -c '.[:1], .[1:]' "$gh_dir/files.json" >"$gh_dir/pages" && mv "$gh_dir/pages" "$gh_dir/files.json"
  refused "old/b.py, renamed to src/b.py, is outside the approved plan's scope: src/" "$(ask_per_head)"
  [[ $stderr != *"src/a.py"* ]]

  files src/a.py 'src/c.py=>src/b.py'
  jq -c '.[:1], .[1:]' "$gh_dir/files.json" >"$gh_dir/pages" && mv "$gh_dir/pages" "$gh_dir/files.json"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a file list shorter than the PR's changed-file count is refused as one not read in full" {
  default_word
  pr_field '.changedFiles = 3'
  refused "GitHub's list of PR #5's files holds 2 files, not its 3 changed files, so not every file could be checked" \
    "$(ask_per_head)"
  pr_field 'del(.changedFiles)'
  refused "GitHub's list of PR #5's files holds 2 files, not its unknown number of changed files, so not every file could be checked" \
    "$(ask_per_head)"
}

@test "each changed file outside the scope is named; a directory entry covers what is under it and a file entry that file only" {
  default_word
  scope src/a/ README.md
  files src/a/b.py src/a/c/d.py src/ab.py README.md docs/README.md README.md.bak
  refused "src/ab.py is outside the approved plan's scope: src/a/, README.md" \
    "docs/README.md is outside the approved plan's scope: src/a/, README.md" \
    "README.md.bak is outside the approved plan's scope: src/a/, README.md" "$(ask_per_head)"
  [[ $stderr != *"src/a/b.py"* && $stderr != *"src/a/c/d.py"* && $stderr != *"  README.md is"* ]]
}

@test "a plan with no scope.txt has no scope check, and the short list still holds" {
  default_word
  scope
  files src/tooling.py docs/tooling.md
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
  merge_again
  files src/tooling.py .github/workflows/test.yml
  refused ".github/workflows/test.yml is a guarded path (ci): a change there comes back to Daniel" "$(ask_per_head)"
}

@test "a path every project's lines guard is named with its areas; test configs, scripts, dependencies, instruction files and auth words in names are not" {
  default_word
  guarded_case \
    .github/workflows/test.yml:ci .circleci/config.yml:ci .gitlab-ci.yml:ci .no-mistakes.yaml:ci \
    ".github/workflows/deploy.yml:ci, deploy" ".github/CODEOWNERS:ci, permissions" docs/CODEOWNERS:permissions \
    back-end/migrations/migrate_roles.py:migrations db/migration/0001.py:migrations schema/init.sql:migrations \
    back-end/reset_database.py:migrations back-end/init_database.py:migrations back-end/mongo-init.js:migrations \
    front-end/vercel.json:deploy back-end/vercel.json:deploy netlify.toml:deploy fly.toml:deploy Procfile:deploy \
    render.yaml:deploy railway.toml:deploy back-end/utils/deployment.py:deploy scripts/deploy.sh:deploy \
    front-end/.env.example:secrets .env:secrets back-end/.env.production:secrets certs/server.pem:secrets \
    certs/client.p12:secrets certs/client.pfx:secrets deploy/id.key:secrets config/credentials.json:secrets \
    back-end/utils/secret_key.py:secrets \
    front-end/e2e/auth.spec.ts back-end/tests/conftest.py front-end/package.json front-end/package-lock.json \
    back-end/requirements.txt pyproject.toml back-end/Dockerfile docker-compose.yml AGENTS.md CLAUDE.md \
    .claude/settings.json .vscode/launch.json .mcp.json back-end/settings.py scripts/nm-test.sh Makefile \
    .husky/pre-push front-end/vite.config.ts front-end/tsconfig.app.json front-end/playwright.config.ts \
    front-end/src/views/LoginView.vue back-end/guards.py back-end/api/permissions.py back-end/utils/tokens.py \
    back-end/utils/session_storage.py src/jwt.ts src/csrf.ts docs/deploy.md back-end/lookup_indexes.py \
    scripts/migrate_users.py db/add_roles_migration.py bin/team-merge bin/lib/team.sh roles/reviewer.md \
    settings/worker.json bin/lib/guarded
}

@test "a camelCase name counts its humps as words, as the snake_case name it stands for" {
  default_word
  guarded_case back-end/resetDatabase.py:migrations back-end/InitDatabase.py:migrations back-end/resetDb.py
}

@test "a Conventioner PR names its auth code and every project's lines; its tests, dependencies, instruction files and views match nothing" {
  default_word
  as_project conventioner
  guarded_case back-end/guards.py:permissions .github/workflows/test.yml:ci back-end/migrations/migrate_roles.py:migrations \
    back-end/vercel.json:deploy back-end/.env.example:secrets \
    back-end/api/applicant_auth.py:permissions back-end/api/permissions.py:permissions \
    back-end/remembered_sign_ins.py:permissions back-end/sign_in_limits.py:permissions \
    back-end/utils/application_token.py:permissions "back-end/utils/configured_secret.py:permissions, secrets" \
    back-end/utils/cors.py:permissions "back-end/utils/secret_key.py:permissions, secrets" \
    "back-end/utils/secretKey.py:permissions, secrets" back-end/utils/security_headers.py:permissions \
    back-end/utils/session_storage.py:permissions back-end/utils/tokens.py:permissions \
    front-end/e2e/auth.spec.ts back-end/tests/conftest.py front-end/package.json AGENTS.md \
    front-end/src/views/LoginView.vue back-end/tests/test_guards.py front-end/guards.py back-end/api/guards.py \
    bin/team-merge settings/worker.json
}

@test "a rename's old path on a project's own line is named, as the new one would be" {
  default_word
  as_project conventioner
  files 'back-end/guards.py=>back-end/access.py'
  scope back-end/
  refused "back-end/guards.py, renamed to back-end/access.py, is a guarded path (permissions): a change there comes back to Daniel" \
    "$(ask_per_head)"
  assert_equal "$(grep -c 'is a guarded path' <<<"$stderr")" 1
}

@test "another project's auth code by Conventioner's names matches nothing, so its PR merges on the default word" {
  default_word
  files back-end/guards.py back-end/utils/tokens.py src/tooling.py
  scope back-end/ src/
  as_project agent-company
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.project, .approval] | join(" ")')" "agent-company default"
}

# The library's file reasons for PR #5 of proj, one per line: file_reasons
file_reasons() {
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; dir=$(mktemp -d "$3/files.XXXXXX")
    pr_file_reasons "$dir" proj owner/proj 5 "$2"; printf "%s\n" "${PR_FILE_REASONS[@]}"' _ "${CODE_CHECKOUT:-$REPO_ROOT}" \
    "$(jq length "$gh_dir/files.json")" "$BATS_TEST_TMPDIR"
}

@test "an agent-team PR's file reasons name its critical list as guardrails, and its other code, docs and tests match nothing" {
  # By repo: proj's repo is the origin of the code checkout team-merge runs from. The default word
  # reads no file of the team's own project while the reviewer App is not set up, so the list is
  # read through the library, as every word that reads files reads it.
  own_by_repo
  local path paths=() expected=()
  for path in bin/team-merge bin/team-checks bin/team-heavy bin/team-review-status bin/team-run-approved \
    bin/team-worker bin/claude-coordinator bin/claude-assistant bin/lib/launch.sh bin/lib/guarded \
    bin/lib/ledger-contract.json bin/lib/data-check bin/lib/records bin/lib/code bin/lib/command_rules.py \
    bin/lib/command_text.py bin/lib/outbound.py bin/lib/kill_rules.py bin/lib/delete_rules.py \
    bin/lib/gate-claude-settings.json bin/lib/gate-rules.md bin/lib/opencode-gate bin/lib/opencode-guard/server.js bin/lib/opencode-guard/package.json bin/lib/confine.py \
    bin/lib/confine-roots bin/lib/confine-writes bin/lib/broker_rules.py bin/lib/ledger-relay.sh bin/lib/confine-shell \
    bin/lib/confine-session bin/lib/test-router bin/hooks/git/pre-push \
    bin/hooks/records-git/pre-commit settings/worker.json settings/reviewer.json coordinator.settings.json \
    assistant.settings.json \
    bin/lib/own-user bin/lib/doctor.d/038-own-user.sh bin/team-op-approve bin/lib/op-ask \
    bin/lib/team.sh bin/lib/guard.sh bin/lib/temp-files.sh bin/lib/platform.sh bin/lib/ledger.jq bin/lib/review-app bin/lib/review-app-repos bin/lib/advisory-checks bin/team-next \
    bin/team-catch-up bin/team-review-check bin/team-land bin/team-log bin/lib/lifecycle.json roles/reviewer.md \
    roles/coordinator.md deny.toml rust-toolchain.toml .cargo/config.toml rust-toolchain .cargo/config \
    crates/team-core/.cargo/config.toml crates/team-core/rust-toolchain.toml bin/lib/teamd.sh bin/lib/sccache-server.sh \
    crates/team-model/src/contract.rs crates/team-core/src/ledger.rs crates/team-platform/src/lock.rs \
    crates/team-platform-linux/src/lib.rs crates/teamd/src/main.rs crates/team-clock/src/clock.rs \
    crates/team-api/src/lib.rs crates/harness-claude-code/src/transcript.rs crates/team-model/rules/authority.toml bin/team; do
    paths+=("$path")
    expected+=("$path is a guarded path (guardrails): a change there comes back to Daniel")
  done
  expected+=(".github/workflows/ci.yml is a guarded path (ci): a change there comes back to Daniel")
  files "${paths[@]}" bin/team-time bin/lib/doctor.d/216-zone.sh sops/docker.md tests/team-time.bats bin/lib/time.jq bin/team-state \
    bin/lib/capacity.jq README.md src/bin/team-merge.md roles.md .github/workflows/ci.yml crates/team-core/Cargo.toml \
    crates/team-core/deny.toml.md crates/team-model/tests/contract.rs crates/team-model/rules/config.toml crates/team-clock/Cargo.toml crates/teamd/Cargo.toml bin/teamd
  file_reasons
  assert_equal "$status" 0
  assert_equal "$output" "$(printf '%s\n' "${expected[@]}")"
}

@test "agent-team's critical paths in another project match nothing, so its PR merges on the default word" {
  default_word
  files bin/team-merge bin/lib/team.sh roles/reviewer.md settings/worker.json bin/lib/guarded
  scope bin/ roles/ settings/
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a changed path with a line break, which grep would read as two, is refused" {
  default_word
  jq -n '[{filename: "src/a.py\n.github/workflows/test.yml", status: "added"}]' >"$gh_dir/files.json"
  pr_field '.changedFiles = 1'
  refused '"src/a.py\n.github/workflows/test.yml" holds a line break, so no guarded pattern can be matched against it' \
    "$(ask_per_head)"
}

@test "a refusal on the default word lists every reason at once, the checks every merge gets among them" {
  default_word
  review "$head" findings
  pr_field '.headRefName = "feat/T15-other"'
  files src/tooling.py .github/workflows/test.yml
  checks '[{"name": "test", "bucket": "fail", "state": "FAILURE"},
    {"name": "agent-review", "bucket": "pending", "state": "IN_PROGRESS"}]'
  jq -n --arg head "$head" '[
    {sha: "1111111111111111111111111111111111111111",
     commit: {message: "feat: one\n\nCo-Authored-By: Claude <noreply@anthropic.com>"}},
    {sha: $head, commit: {message: "test: two"}}]' >"$gh_dir/commits.json"
  refused "PR #5 comes from feat/T15-other, not feat/T14-tooling, T14's branch for proj" \
    "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, is findings, not pass" \
    ".github/workflows/test.yml is a guarded path (ci): a change there comes back to Daniel" \
    "required check lint is missing on the head" "required check test has not passed on the head" \
    "checks failing on the head: test" "checks pending on the head: agent-review" \
    "agent-review is in_progress on the head, not success" \
    "commit 1111111 (feat: one) carries an attribution line: Co-Authored-By: Claude <noreply@anthropic.com>"
  [[ $stderr != *"merge-approved"* ]]
  assert_equal "$(tail -n 1 <<<"$stderr")" "  $(ask_per_head ledger)"
}

@test "every check every merge gets refuses on a default word that holds, with no ask line" {
  default_word
  local reason
  # Each broken fact and the reason it gives; the PR is green again between them.
  while IFS='|' read -r fact reason; do
    green_pr
    case $fact in
      check) checks '[{"name": "test", "bucket": "fail", "state": "FAILURE"}, {"name": "lint", "bucket": "pass", "state": "SUCCESS"}, {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}]' ;;
      pending) checks '[{"name": "test", "bucket": "pass", "state": "SUCCESS"}, {"name": "lint", "bucket": "pending", "state": "IN_PROGRESS"}, {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}]' ;;
      missing) checks '[{"name": "test", "bucket": "pass", "state": "SUCCESS"}, {"name": "agent-review", "bucket": "pass", "state": "SUCCESS"}]' ;;
      review) checks '[{"name": "test", "bucket": "pass", "state": "SUCCESS"}, {"name": "lint", "bucket": "pass", "state": "SUCCESS"}, {"name": "agent-review", "bucket": "fail", "state": "FAILURE"}]' ;;
      draft) pr_field '.isDraft = true' ;;
      conflict) pr_field '.mergeable = "CONFLICTING"' ;;
      base) pr_field '.baseRefName = "main"' ;;
      moved) jq '.headRefOid = "0000000000000000000000000000000000000000"' "$gh_dir/pr.json" >"$gh_dir/pr-again.json" ;;
      attributed) jq -n --arg head "$head" '[{sha: $head, commit: {message: "test: two\n\nCo-Authored-By: Claude <noreply@anthropic.com>"}}]' >"$gh_dir/commits.json" ;;
    esac
    refused "$reason"
    rm -f "$gh_dir/pr-again.json"
    [[ $stderr != *"(Daniel's"* ]]
  done <<'CASES'
check|checks failing on the head: test
pending|checks pending on the head: lint
missing|required check lint is missing on the head
review|agent-review is failure on the head, not success
draft|PR #5 is a draft
conflict|PR #5 conflicts with its base
base|PR #5 targets main, not proj's base dev
moved|the head moved while it was read
attributed|commit a1b2c3d (test: two) carries an attribution line: Co-Authored-By: Claude <noreply@anthropic.com>
CASES
}

@test "a project's local checks run on the default word's head, and a failing one is refused" {
  with_local_checks
  default_word
  echo 1 >"$GH_DIR/check.status"
  refused "the local checks did not pass on the head ${head:0:7} (team-checks exit 1):"
  [[ $stderr != *"(Daniel's"* ]]
  echo 0 >"$GH_DIR/check.status"
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .local_checks]')" '["default",["./check.sh"]]'
}

@test "a default merge on the coordinator's plan posts to the task's thread alone once merged is logged" {
  default_word
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(jq -r .merge <<<"$output")" "$MERGE_SHA"
  # Nothing in #coordinator: the posted digest lists the merge from the merged event.
  assert_equal "$(posts)" "1563 $(merge_post "$COORDINATOR_PLAN" "\`git revert $MERGE_SHA\`" | jq -Rsc 'rtrimstr("\n")')"
  assert_equal "$(merged_events | jq -r .merge)" "$MERGE_SHA"
  assert_equal "$(posted_after_merged)" after
  [[ $stderr != *post* ]]
  # No guild is read for a post that links no message.
  assert_equal "$(inbox_calls)" ""
}

@test "a default merge on Daniel's plan links their message, with the guild read from #coordinator's channel" {
  default_word Daniel
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(posts)" "1563 $(merge_post "$(daniel_plan)" "\`git revert $MERGE_SHA\`" | jq -Rsc 'rtrimstr("\n")')"
  assert_equal "$(inbox_calls)" "GET channels/$COORDINATOR"
}

@test "the post's revert is the project's merge method's: git revert -m 1 for a merge, the rebased commits' range for a rebase" {
  default_word
  sed -i 's/^merge_method = "squash"$/merge_method = "merge"/' "$TEAM_HOME/projects.toml"
  run_bin -0 team-merge T14
  assert_equal "$(posted | jq -r .content | tail -n 1)" \
    "To revert: the Revert button on the PR's page opens a revert PR; or, on dev, \`git revert -m 1 $MERGE_SHA\`."

  merge_again
  sed -i 's/^merge_method = "merge"$/merge_method = "rebase"/' "$TEAM_HOME/projects.toml"
  # The PR's two commits and a merge of the base, which a rebase leaves out.
  jq -n --arg head "$head" '[
    {sha: "1111111111111111111111111111111111111111", commit: {message: "feat: one"}, parents: [{sha: "0123456"}]},
    {sha: "2222222222222222222222222222222222222222", commit: {message: "Merge dev"}, parents: [{sha: "1111111"}, {sha: "3333333"}]},
    {sha: $head, commit: {message: "test: two"}, parents: [{sha: "2222222"}]}]' >"$gh_dir/commits.json"
  run_bin -0 team-merge T14
  assert_equal "$(posted | jq -r .content | tail -n 1)" \
    "To revert: the Revert button on the PR's page opens a revert PR; or, on dev, \`git revert $MERGE_SHA~2..$MERGE_SHA\`, the 2 rebased commits."
}

@test "a default merge with no thread posts nothing, saying so, and the merged event stands for the digest" {
  default_word Daniel
  jq -c 'select(.event != "conversation")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  approved_by 757 "$COORDINATOR"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(posts)" ""
  assert_equal "$(merged_events | jq -r .approval)" default
  assert_contains "$stderr" "team-merge: T14 has no Discord thread, so Daniel hears of the merge in the posted digest alone"
}

@test "a default merge's post links Daniel's message with the guild inbox.json keeps, and names it when no guild is known" {
  default_word Daniel
  inbox_guild_kept
  run_bin -0 team-merge T14
  # The guild is kept, so Discord is called for nothing.
  assert_equal "$(inbox_calls)" ""
  assert_equal "$(posted | jq -r .content | head -n 1)" "$(merge_post "$(daniel_plan)" x | head -n 1)"

  # A guild Discord does not name leaves the message named, not linked, saying why.
  merge_again
  rm "$HOME/.local/state/agent-team/inbox.json"
  echo 500 >"$STUB_FIXTURES/inbox/fail"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(posted | jq -r .content | head -n 1)" \
    "T14 The tooling: merged https://github.com/owner/proj/pull/5 on the plan you approved, Discord message 1562661774950400000 in the task's thread 1563, from daniel (757)"
  assert_contains "$stderr" "team-merge: the post names Daniel's message without a link: Discord named no guild for #coordinator: curl: (22) The requested URL returned error: 500"
}

@test "a post that fails leaves the merge logged and the exit 0, and prints the failure and its text" {
  default_word
  echo '{"status": 500, "body": {"message": "Internal Server Error", "code": 0}, "keep": true}' \
    >"$DISCORD_STUB_DIR/answer-POST-channels_1563_messages.json"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
  assert_equal "$(posts)" ""
  assert_contains "$stderr" "team-merge: PR #5 is merged, but its post to the task's thread 1563 failed (door-discord could not do the post to T14's thread: Discord failed POST channels/1563/messages (500 Internal Server Error): Internal Server Error; nothing was posted); post this text with team post T14 --file <its file>:
$(merge_post "$COORDINATOR_PLAN" "\`git revert $MERGE_SHA\`")"
  [[ $stderr != *"post to #coordinator"* ]]
}

@test "on a fenced machine nothing is merged, with the fence's words, and nothing logged or posted" {
  default_word
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team-merge T14
  no_merge_call
  assert_equal "$(merged_events)" ""
  assert_equal "$(posts)" ""
  assert_equal "$stderr" "team-merge: this machine is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): teamd appends nothing until a take clears the fence, so PR #5 was not merged"
}

@test "with no teamd serving the team home nothing is merged, with team status's words, and nothing logged or posted" {
  default_word
  TEAM_CLI=$TEAM_CLI_FOR_TESTS run_bin -1 --separate-stderr team-merge T14
  no_merge_call
  assert_equal "$(merged_events)" ""
  assert_equal "$(posts)" ""
  assert_equal "$stderr" "team-merge: teamd does not answer (teamd is not running for $TEAM_HOME: teamd service start, or team-timers enable to install it), so PR #5 was not merged"
}

@test "a giving back that cannot be read back now is a reason that cannot be told now: nothing is logged, and the next run merges" {
  default_word
  default_said withdrawn T9 all 1562676874444800000
  default_said restored T9 all 1562692000000000000
  discord_has 1562692000000000000
  local access=$HOME/.claude/channels/discord/access.json before
  cp "$access" "$BATS_TEST_TMPDIR/access"
  echo '{"allowFrom": "757"}' >"$access"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "in Discord message 1562692000000000000, which cannot be read back now: "
  assert_contains "$stderr" "$(ask_per_head untold)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  cp "$BATS_TEST_TMPDIR/access" "$access"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

# The default word on a head team-catch-up made: PR #5 is A with what moved_head adds (<step>...),
# the merge-approved gone, the plan approved, the review of A passed with no guarded area, and
# caught-up naming the PR's head as made from A: caught_up_default <step>...
caught_up_default() {
  moved_head "$@"
  default_word
  jq -c 'select(.event != "review")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  passed "$approved"
  caught_up
}

@test "a head team-catch-up made cleanly from a passing, unguarded review merges on the default word with no rereview" {
  caught_up_default base
  run_bin -0 team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .head] | join(" ")')" "default $head"
}

@test "a caught-up head is still refused on the default word for a guarded path, or a later review of the head it was made from that found something" {
  caught_up_default base
  files src/tooling.py .github/workflows/test.yml
  refused ".github/workflows/test.yml is a guarded path (ci): a change there comes back to Daniel" "$(ask_per_head)"

  # The review that stands for the caught-up head is named with both heads.
  files src/tooling.py
  ledger_line --arg h "$approved" '{ts: "2026-10-22T05:00:00Z", task: "T14", event: "review", verdict: "findings", head: $h,
    findings: {blocking: 1, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0}, guarded: []}'
  refused "the latest review of the head ${approved:0:7} (caught up to ${head:0:7}), at 2026-10-22T05:00:00Z, is findings, not pass" \
    "$(ask_per_head ledger)"
}

@test "a caught-up head that cannot be fetched is a reason that cannot be told now: nothing is logged, and the next run merges" {
  caught_up_default base
  local primary=$HOME/projects/proj url before
  url=$(git -C "${primary:?}" remote get-url origin)
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  the head ${head:0:7} cannot be fetched into "
  assert_contains "$stderr" "$(ask_per_head untold)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  git -C "${primary:?}" remote set-url origin "$url"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "a head a caught-up event names is refused on the default word when git shows its merge is not clean" {
  caught_up_default base evil
  refused "the head ${head:0:7} does not stand on the review of ${approved:0:7}, which team-catch-up made it from: ${head:0:7} changes more than the merge of its parents" \
    "$(ask_per_head)"

  # With no caught-up event, the review of A does not stand for the head at all.
  jq -c 'select(.event != "caught-up")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  refused "no review of the head ${head:0:7} is logged, so no reviewer has passed it" "$(ask_per_head ledger)"
  [[ $stderr != *"does not stand on the review"* ]]
}

@test "a caught-up head whose own review is logged is judged on that review, not on the review of the head it was made from" {
  caught_up_default base
  ledger_line --arg h "$head" '{ts: "2026-10-22T05:00:00Z", task: "T14", event: "review", verdict: "findings", head: $h,
    findings: {blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 1, "note-before": 0},
    sent_back: [1], guarded: ["secrets"]}'
  refused "the latest review of the head ${head:0:7}, at 2026-10-22T05:00:00Z, is findings, not pass" \
    "the latest review of the head ${head:0:7}, at 2026-10-22T05:00:00Z, found the change touching guarded areas: secrets" \
    "$(ask_per_head ledger)"
  [[ $stderr != *"caught up to"* ]]
}

# T14's plan holds Daniel's pick of <option>..., each due in this PR, and is approved, and the
# review of $head passed: picked_default <option>...
picked_default() {
  default_word
  with_pick "$@"
}

# The plan's pick alone, on the default word a test has set up: with_pick <option>...
with_pick() {
  wt=$BATS_TEST_TMPDIR/wt
  picked "$@"
  pick_named "Pick: $pick_hash"
}

# The approved spec's Pick: line is <line>, or it has none: pick_named [<line>]
pick_named() {
  printf '%s\n' "# T14 spec" "" "$@" >"$(SPEC)"
  plan_approved coordinator
}

# The comparison's pairs are in T14's thread.
pairs_posted() {
  local file
  for file in $(pair_names | jq -r '.[]'); do
    event T14 attachment-posted "{conversation_kind: \"task\", conversation: {door: \"discord\", id: \"1563\"},
      message: {door: \"discord\", id: \"1570000000000000001\"}, file: \"$file\"}"
  done
}

# Daniel is asked about the comparison's differences, as team-next asks: asked_about [<ask id>]
asked_about() {
  jq -c .differences "$wt/.scratch/task/pick/compare.json" >"$wt/.scratch/task/pick/asked-$c8.json"
  event T14 asked "{id: \"${1:-pick-$c8}\"}"
}

# Daniel's answer to an ask of it: answers <text> [<ask id>]
answers() {
  event T14 answered "{id: \"${2:-pick-$c8}\", answer: \"$1\", message: \"1570000000000000003\"}"
}

# team-merge T14 merges on the default word.
merges_by_itself() {
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r '[.approval, .head] | join(" ")')" "default $head"
}

@test "a PR that builds Daniel's pick is refused while no comparison is of the reviewed head" {
  picked_default B2
  refused "no comparison of ${head:0:8} with Daniel's pick: render team-brief T14 rereview --set since=\"there is no comparison of B2 with the pick yet\""
  compared 1234567890123456789012345678901234567890 '[]' B2/phone B2/desktop
  pairs_posted
  refused "no comparison of ${head:0:8} with Daniel's pick: render team-brief T14 rereview --set since=\"the comparison of B2 with the pick is of 12345678, an earlier head\""
  event T14 merge-approved '{url: "https://github.com/owner/proj/pull/5", message: "1562661774950400000"}'
  refused "no comparison of ${head:0:8} with Daniel's pick: render team-brief T14 rereview --set since=\"the comparison of B2 with the pick is of 12345678, an earlier head\""
}

@test "a comparison that lacks a pair, or whose pair is no longer on disk, refuses the merge" {
  picked_default B2
  compared "$head" '[]' B2/phone
  pairs_posted
  refused "no comparison of ${head:0:8} with Daniel's pick: render team-brief T14 rereview --set since=\"the comparison has no pair of B2 desktop\""
  compared "$head" '[]' B2/phone B2/desktop
  pairs_posted
  rm "${wt:?}"/.scratch/task/pick/pair-B2-phone-*.png
  refused "no comparison of ${head:0:8} with Daniel's pick: render team-brief T14 rereview --set since=\"the comparison has no pair of B2 phone\""
}

@test "a pair's picture changed since the comparison refuses the merge" {
  picked_default B2
  compared "$head" '[]' B2/phone B2/desktop
  pairs_posted
  echo "another picture" | tee "${wt:?}"/.scratch/task/pick/pair-B2-phone-*.png >/dev/null
  refused "no comparison of ${head:0:8} with Daniel's pick: render team-brief T14 rereview --set since=\"the comparison has no pair of B2 phone\""
}

@test "a comparison with no difference merges by itself once each of its pairs is in the thread" {
  picked_default B2
  compared "$head" '[]' B2/phone B2/desktop
  refused "the comparison of ${head:0:8} is not in the thread: run team-next T14 --report <the passing review's report id>, which posts it"
  pairs_posted
  merges_by_itself
}

@test "listed differences refuse the merge until an answer of Daniel's accepts each of them" {
  picked_default B2
  compared "$head" "$(differ 'B2/phone/the header is taller' 'B2/desktop/no shadow')" B2/phone B2/desktop
  pairs_posted
  refused "Daniel has not answered pick-$c8, which lists 2 differences: run team-next T14 --report <the passing review's report id>, which asks them"
  asked_about
  refused "Daniel has not answered pick-$c8, which lists 2 differences: take their answer with team answer T14 pick-$c8 <message id>"
  answers "what?"
  refused "Daniel has not answered pick-$c8, which lists 2 differences: run team-next T14 --report <the passing review's report id>, which asks them"
  asked_about "pick-$c8-2"
  refused "Daniel has not answered pick-$c8-2, which lists 2 differences: take their answer with team answer T14 pick-$c8-2 <message id>"
  answers 1 "pick-$c8-2"
  merges_by_itself
}

@test "an answer that asks for fixes refuses the merge, and one kept as built opens it later" {
  picked_default B2
  compared "$head" "$(differ 'B2/phone/the header is taller')" B2/phone B2/desktop
  pairs_posted
  asked_about
  answers 2
  refused "Daniel asked for fixes in pick-$c8: run team-next T14 --report <the passing review's report id>, which hands them to the builder"
  answers 1
  merges_by_itself
}

@test "an answer that asks for fixes holds the merge at its head whatever the comparison says once made again" {
  local answer asked
  local -a differences
  picked_default B2
  for answer in 2 "3 d2"; do
    differences=('B2/desktop/no shadow')
    [[ $answer == 2 ]] || differences=('B2/phone/the header is taller' 'B2/desktop/no border')
    compared "$head" "$(differ "${differences[@]}")" B2/phone B2/desktop
    pairs_posted
    asked_about
    asked=pick-$c8
    answers "$answer"
    compared "$head" '[]' B2/phone B2/desktop
    pairs_posted
    refused "Daniel asked for fixes in $asked: run team-next T14 --report <the passing review's report id>, which hands them to the builder"
    # Nor does another difference listed in its place, or no comparison at all, let it go.
    compared "$head" "$(differ 'B2/phone/the title is blue')" B2/phone B2/desktop
    refused "Daniel asked for fixes in $asked: run team-next T14 --report <the passing review's report id>, which hands them to the builder"
    rm "${wt:?}/.scratch/task/pick/compare.json"
    refused "Daniel asked for fixes in $asked: run team-next T14 --report <the passing review's report id>, which hands them to the builder"
    answers 1 "$asked"
  done
  compared "$head" '[]' B2/phone B2/desktop
  merges_by_itself
}

@test "an ask about an earlier comparison holds the merge until Daniel answers it" {
  local asked
  picked_default B2
  compared "$head" "$(differ 'B2/phone/the header is taller')" B2/phone B2/desktop
  asked_about
  asked=$c8
  compared "$head" '[]' B2/phone B2/desktop
  pairs_posted
  refused "Daniel has not answered pick-$asked, asked about another comparison: take their answer with team answer T14 pick-$asked <message id>"
  answers 1 "pick-$asked"
  merges_by_itself
}

@test "a pick that is not the one the approved plan names, or is gone, refuses the merge" {
  local reason="the pick is not the one the plan names: put .scratch/task/pick back as the plan's approval had it, or write the line team-tickets T14 --check names in spec.md and have the plan approved again"
  picked_default B2
  compared "$head" '[]' B2/phone B2/desktop
  pairs_posted
  picked B2 C1
  refused "$reason"
  rm "${wt:?}/.scratch/task/pick/pick.json"
  refused "$reason"
}

@test "a head team-catch-up made cleanly keeps its review's comparison with the pick" {
  caught_up_default base
  with_pick B2
  compared "$approved" '[]' B2/phone B2/desktop
  pairs_posted
  merges_by_itself
}

@test "a caught-up head git shows to change more than the base's merge needs its own comparison" {
  caught_up_default base evil
  with_pick B2
  compared "$approved" '[]' B2/phone B2/desktop
  pairs_posted
  refused "no comparison of ${head:0:8} with Daniel's pick (${head:0:7} changes more than the merge of its parents): render team-brief T14 rereview --set since=\"the comparison with the pick is of ${approved:0:8}, an earlier head\""
}

@test "a caught-up head git shows to change more, with no comparison, is refused for that alone" {
  caught_up_default base evil
  with_pick B2
  refused "no comparison of ${head:0:8} with Daniel's pick: render team-brief T14 rereview --set since=\"there is no comparison of B2 with the pick yet\""
  assert_equal "$(grep -c "no comparison of" <<<"$stderr")" 1
}

@test "what a caught-up head's comparison wants is cleared by a rereview, since its pass is of an earlier head" {
  local again
  caught_up_default base
  with_pick B2
  again="render team-brief T14 rereview --set since=\"the comparison with the pick is of ${approved:0:8}, an earlier head\""
  compared "$approved" "$(differ 'B2/phone/the header is taller')" B2/phone B2/desktop
  refused "the comparison of ${head:0:8} is not in the thread: $again" \
    "Daniel has not answered pick-$c8, which lists 1 difference: $again"
  asked_about
  refused "Daniel has not answered pick-$c8, which lists 1 difference: take their answer with team answer T14 pick-$c8 <message id>"
  answers 2
  refused "Daniel asked for fixes in pick-$c8: $again"
}

@test "a caught-up head that cannot be fetched is not judged against the pick yet" {
  caught_up_default base
  with_pick B2
  compared "$approved" '[]' B2/phone B2/desktop
  pairs_posted
  git -C "${HOME:?}/projects/proj" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  the head ${head:0:7} cannot be fetched into $HOME/projects/proj to check it against the comparison of ${approved:0:7} with Daniel's pick: "
}

@test "a phase that builds no picked screen merges with no comparison, and the phase that builds it is held" {
  default_word
  with_pick B2
  mkdir -p "$wt/.scratch/task/tickets"
  printf '# 01\n\nBlocked by: None\n' >"$wt/.scratch/task/tickets/01-store.md"
  printf '# 02\n\nBlocked by: None\nPhase: 2\n' >"$wt/.scratch/task/tickets/02-screen.md"
  pick_named "Pick: $pick_hash; B2 by 02"
  event T14 ticket-done '{ticket: "01", commits: ["a1b2c3d"]}'
  merges_by_itself
  assert_equal "$(merged_events | jq -c .phases_left)" "[2]"

  # The next phase's PR, as GitHub shows it.
  rm -f "${STUB_CALLS:?}/gh.log"
  green_pr
  event T14 ticket-done '{ticket: "02", commits: ["a1b2c3e"]}'
  refused "no comparison of ${head:0:8} with Daniel's pick: render team-brief T14 rereview --set since=\"there is no comparison of B2 with the pick yet\""
}

# T14's PR of agent-team (by name) with the reviewer App on (app_on), its plan approved by
# <by> (Daniel by default): app_default [<by>]
app_default() {
  as_project agent-team
  app_on
  default_word "${1:-Daniel}"
  proj_checkout
}

# The reasons the default word gives the team's own project with the App on, for a plan not
# Daniel's: the coordinator's, or a legacy approval.
OWN_COORDINATOR="the team's own project merges unattended on a plan the coordinator approved only under Daniel's standing merge word, which is not given: ask Daniel to approve T14's plan, or for the per-head word"
OWN_LEGACY="the team's own project merges unattended only on a plan Daniel approved, and T14's approval at 2026-10-22T02:00:00Z is a legacy one, logged with no plan: ask Daniel to approve it"

@test "with the reviewer App on, its check on the head and dev's pin, an agent-team PR on Daniel's plan merges on the default word, logging the check run" {
  app_default
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events)" "$(jq -cn --arg m "$MERGE_SHA" --arg h "$head" '{task: "T14", event: "merged",
    pr: 5, merge: $m, head: $h,
    by: "Discord message 1562661774950400000 in the task'"'"'s thread 1563, from daniel (757)",
    project: "agent-team", branch: "feat/T14-tooling", message: {door: "discord", id: "1562661774950400000"}, channel: {door: "discord", id: "1563"},
    url: "https://github.com/owner/proj/pull/5", approval: "default", check_run: 4242}')"
  assert_equal "$(reads | tail -n 1)" "1563 1562661774950400000"
  assert_equal "$(posts | wc -l)" 1
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "with the reviewer App on, an agent-team PR is refused on the default word unless dev's protection pins agent-review to the App, enforced for everyone" {
  app_default
  pinned none everyone
  refused "dev's protection and rulesets do not require agent-review from the reviewer App 123456, so GitHub does not hold its check: the team's own project merges unattended only once it does" \
    "$(ask_per_head)"
  : >"$STUB_CALLS/gh.log"
  green_pr
  pinned 15368 everyone
  refused "dev's protection and rulesets do not require agent-review from the reviewer App 123456"
  : >"$STUB_CALLS/gh.log"
  green_pr
  pinned 123456 non_admins
  refused "dev's protection enforces its required checks for non_admins, not everyone, so an administrator could merge past them"
  # The App's check is still required, on the default word as on every word.
  : >"$STUB_CALLS/gh.log"
  green_pr
  pinned 123456 everyone
  app_runs
  refused "the reviewer App's agent-review check is missing on the head ${head:0:7}"
}

@test "with the reviewer App on, agent-review pinned to the App in a ruleset of dev, with no classic protection, holds the default word's pin" {
  app_default
  unprotected
  pinned --ruleset 123456
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run]')" '["default",4242]'
  assert_equal "$(stub_calls gh | jq -c 'select(.[1] // "" | test("/rule"))')" \
    '["api","repos/owner/proj/rules/branches/dev","--paginate"]'$'\n''["api","repos/owner/proj/rulesets/42"]'
}

@test "with the reviewer App on, classic protection requiring agent-review from any source and a ruleset pinning it to the App hold the default word's pin together" {
  app_default
  pinned none everyone
  pinned --ruleset 123456
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run]')" '["default",4242]'
}

@test "with the reviewer App on, an agent-team PR is refused on the default word when a ruleset of dev leaves agent-review unpinned or lets an actor bypass it" {
  app_default
  unprotected
  pinned --ruleset none
  refused "dev's protection and rulesets do not require agent-review from the reviewer App 123456, so GitHub does not hold its check: the team's own project merges unattended only once it does"
  : >"$STUB_CALLS/gh.log"
  green_pr
  unprotected
  pinned --ruleset 123456 "RepositoryRole 5" "OrganizationAdmin -"
  refused "dev's ruleset dev (42) lets RepositoryRole 5 (always), OrganizationAdmin (always) merge past its required checks"
  # A ruleset whose bypass actors this token cannot see is read as bypassed.
  : >"$STUB_CALLS/gh.log"
  green_pr
  unprotected
  pinned --ruleset 123456
  jq 'del(.bypass_actors)' "$gh_dir/ruleset-42.json" >"$gh_dir/ruleset.next" && mv "$gh_dir/ruleset.next" "$gh_dir/ruleset-42.json"
  refused "dev's ruleset dev (42) has bypass actors that cannot be read, so who may merge past its required checks is not known"
  # Classic protection beside the ruleset is held to everyone as before.
  : >"$STUB_CALLS/gh.log"
  green_pr
  pinned 123456 non_admins
  pinned --ruleset 123456
  refused "dev's protection enforces its required checks for non_admins, not everyone, so an administrator could merge past them"
}

@test "with the reviewer App on, a project it posts for merges on the coordinator's plan only once dev pins agent-review to the App, the reason naming the project" {
  app_on
  review_app_lists owner/proj
  default_word coordinator
  pinned none everyone
  refused "dev's protection and rulesets do not require agent-review from the reviewer App 123456, so GitHub does not hold its check: proj merges unattended only once it does" \
    "$(ask_per_head)"
  : >"$STUB_CALLS/gh.log"
  green_pr
  unprotected
  pinned --ruleset 123456 "RepositoryRole 5"
  refused "dev's ruleset dev (42) lets RepositoryRole 5 (always) merge past its required checks"
  : >"$STUB_CALLS/gh.log"
  green_pr
  pinned 123456 non_admins
  refused "dev's protection enforces its required checks for non_admins, not everyone, so an administrator could merge past them"
  : >"$STUB_CALLS/gh.log"
  green_pr
  pinned 123456 everyone
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run, .by]')" '["default",4242,"the plan the coordinator approved at 2026-10-22T02:00:00Z"]'
}

@test "with the reviewer App on, an unlisted project's default word reads no pin, as before" {
  app_on
  review_app_lists owner/other
  default_word coordinator
  pinned none everyone
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .check_run]')" '["default",null]'
}

@test "with the reviewer App on, an agent-team PR on a plan the coordinator approved, or a legacy approval, is refused on the default word, naming Daniel's approval" {
  app_default coordinator
  refused "$OWN_COORDINATOR" "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
  jq -c 'select(.event != "plan-approved")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  event T14 plan-approved '{by: "Daniel"}'
  : >"$STUB_CALLS/gh.log"
  refused "$OWN_LEGACY" "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
}

# Daniel's standing merge word in Discord message <message> (default 1562692000000000100) in
# #coordinator, logged under T9, with the message on the stub Discord: standing_word [<message>]
standing_word() {
  local message=${1:-1562692000000000100}
  event T9 merge-delegated "{message: \"$message\", channel: \"$COORDINATOR\"}"
  discord_has "$message"
}

# What a post on the coordinator's plan under the standing word names it by, linked.
standing_plan() {
  echo "the coordinator approved at 2026-10-22T02:00:00Z, under your standing merge word https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/${1:-1562692000000000100}"
}

@test "under Daniel's standing merge word, an agent-team PR on a plan the coordinator approved merges on the default word, reading the word back and naming it" {
  app_default coordinator
  standing_word
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events)" "$(jq -cn --arg m "$MERGE_SHA" --arg h "$head" '{task: "T14", event: "merged",
    pr: 5, merge: $m, head: $h,
    by: "the plan the coordinator approved at 2026-10-22T02:00:00Z, under Daniel'"'"'s standing merge word (Discord message 1562692000000000100)",
    project: "agent-team", branch: "feat/T14-tooling",
    url: "https://github.com/owner/proj/pull/5", approval: "default",
    delegation: {door: "discord", id: "1562692000000000100"}, check_run: 4242}')"
  assert_equal "$(reads | tail -n 1)" "$COORDINATOR 1562692000000000100"
  assert_equal "$(posts)" "1563 $(merge_post "$(standing_plan)" "\`git revert $MERGE_SHA\`" | jq -Rsc 'rtrimstr("\n")')"
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "a standing merge word does not move what the default word holds the PR to: a short-list path, a changed plan, a guarded review or a security finding is refused, naming why" {
  app_default coordinator
  standing_word
  files src/tooling.py bin/team-merge
  scope src/ bin/
  refused "bin/team-merge is a guarded path (guardrails): a change there comes back to Daniel" "$(ask_per_head)"
  assert_equal "$(jq -c '[.word, .url, .head, (.reasons | length)]' <<<"$refusals")" \
    "$(jq -cn --arg h "$head" '["default", "https://github.com/owner/proj/pull/5", $h, 1]')"
  files src/tooling.py
  echo "# changed" >"$(SPEC)"
  : >"$STUB_CALLS/gh.log"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md): approve it again" "$(ask_per_head)"
  scope src/
  event T14 review "{verdict: \"pass\", head: \"$head\",
    findings: {blocking: 0, correctness: 0, security: 0, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}, guarded: [\"deploy\"]}"
  : >"$STUB_CALLS/gh.log"
  refused "the latest review of the head ${head:0:7}, at 2026-10-22T02:00:00Z, found the change touching guarded areas: deploy" "$(ask_per_head ledger)"
  passed
  event T14 review "{verdict: \"pass\", head: \"0fedcba9876543210\",
    findings: {blocking: 0, correctness: 0, security: 1, \"real-data\": 0, \"note-change\": 0, \"note-before\": 0}, guarded: []}"
  : >"$STUB_CALLS/gh.log"
  refused "the review of the head 0fedcba, at 2026-10-22T02:00:00Z, counted 1 security finding: such a finding on the task, even fixed, comes back to Daniel" "$(ask_per_head ledger)"
}

@test "a standing merge word does not carry to another project: the team's own is the only one it names" {
  app_on
  review_app_lists owner/proj
  default_word coordinator
  standing_word
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c '[.approval, .by, .delegation]')" '["default","the plan the coordinator approved at 2026-10-22T02:00:00Z",null]'
  assert_equal "$(reads)" ""
}

@test "a standing merge word Daniel withdrew refuses the coordinator's plan, naming when and in which message" {
  app_default coordinator
  standing_word
  event T9 merge-delegation-withdrawn "{message: \"1562692000000000200\", channel: \"$COORDINATOR\", reason: \"Daniel withdrew it\"}"
  refused "the team's own project merges unattended on a plan the coordinator approved only under Daniel's standing merge word, which Daniel withdrew at 2026-10-22T02:00:00Z in Discord message 1562692000000000200: ask Daniel to approve T14's plan, or for the per-head word" \
    "$(ask_per_head ledger)"
  assert_equal "$(reads)" ""
  # Given again, it stands again.
  standing_word 1562692000000000300
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .delegation.id)" 1562692000000000300
}

@test "a standing merge word that does not read back is withdrawn by the run that refuses it, so every reader stops counting it" {
  app_default coordinator
  standing_word
  local why
  for why in "not Daniel's" edited deleted "out of place"; do
    jq -c 'select(.event != "merge-delegation-withdrawn")' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
    rm -f "$DISCORD_STUB_DIR"/message-*-1562692000000000100.json
    case $why in
      "not Daniel's") discord_has 1562692000000000100 "$COORDINATOR" 999; why="message 1562692000000000100 is not Daniel's: its author is daniel (999)" ;;
      edited)
        jq -n --arg c "$COORDINATOR" '{id: "1562692000000000100", channel_id: $c, content: "merge", edited_timestamp: "2026-10-22T05:00:00.000000+00:00",
          author: {id: "757", username: "daniel"}}' >"$DISCORD_STUB_DIR/message-$COORDINATOR-1562692000000000100.json"
        why='message 1562692000000000100 was edited' ;;
      deleted) why="message 1562692000000000100 is not in #coordinator" ;;
      "out of place")
        discord_has 1562692000000000100 1563
        why="message 1562692000000000100 is not in #coordinator" ;;
    esac
    run_bin -1 --separate-stderr team-merge T14
    assert_contains "$stderr" "  Daniel's standing merge word, Discord message 1562692000000000100, does not read back: "
    assert_contains "$stderr" "$why"
    no_merge_call
    local withdrawn
    withdrawn=$(jq -c 'select(.event == "merge-delegation-withdrawn") | [.message, .channel, (.reason | startswith("Daniel'"'"'s standing merge word, Discord message 1562692000000000100, does not read back: "))]' "$TEAM_HOME/ledger.jsonl")
    assert_equal "$withdrawn" "[{\"door\":\"discord\",\"id\":\"1562692000000000100\"},{\"door\":\"discord\",\"id\":\"$COORDINATOR\"},true]"
    # No merge-word-refused: the withdrawal itself is what every reader now sees
    # (tests/merge-authority.bats).
    assert_equal "$(word_refusals)" ""
  done
}

@test "a standing merge word the door cannot read back is a reason that cannot be told now: nothing is logged and the word stands" {
  app_default coordinator
  standing_word
  echo '{"allowFrom": "757"}' >"$HOME/.claude/channels/discord/access.json"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  Daniel's standing merge word, Discord message 1562692000000000100, cannot be read back now: "
  assert_contains "$stderr" "$(ask_per_head untold)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "with the reviewer App off, a standing merge word changes nothing: the team's own project has its one not-set-up reason" {
  review_app_off
  as_project agent-team
  default_word coordinator
  standing_word
  refused "$OWN_REASON" "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
  assert_equal "$(reads)" ""
}

@test "a refusal of the default word the ledger could not foresee is logged once for the head, and a run under --holds logs none" {
  app_default Daniel
  files src/tooling.py bin/team-merge
  scope src/ bin/
  run_bin -1 --separate-stderr team-merge T14 --holds "$head"
  assert_contains "$stderr" "$(ask_per_head holds)"
  assert_equal "$(word_refusals)" ""
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "$(ask_per_head)"
  assert_equal "$(word_refusals | jq -c '[.word, .url, .head, .reasons]')" \
    "$(jq -cn --arg h "$head" '["default", "https://github.com/owner/proj/pull/5", $h, ["bin/team-merge is a guarded path (guardrails): a change there comes back to Daniel"]]')"
  # The ledger now asks for the PR at that head, so a second run logs nothing more.
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "$(ask_per_head ledger)"
  assert_equal "$(word_refusals | wc -l)" 1
}

@test "with the reviewer App on, an agent-team PR's default word reads its files: its critical list comes back to Daniel, and a changed plan is refused" {
  app_default
  files src/tooling.py bin/team-merge bin/lib/review-app
  scope src/ bin/
  refused "bin/team-merge is a guarded path (guardrails): a change there comes back to Daniel" \
    "bin/lib/review-app is a guarded path (guardrails): a change there comes back to Daniel" "$(ask_per_head)"
  [[ $stderr != *"src/tooling.py is a guarded path"* ]]
  files src/tooling.py
  echo "# changed" >"$(SPEC)"
  : >"$STUB_CALLS/gh.log"
  refused "the plan changed since its approval at 2026-10-22T02:00:00Z (.scratch/task/spec.md): approve it again"
}

@test "with the reviewer App off, an agent-team PR on Daniel's plan has the one not-set-up reason, whatever the check runs show" {
  review_app_off
  as_project agent-team
  default_word Daniel
  refused "$OWN_REASON" "$(ask_per_head ledger)"
  assert_equal "$(grep -c '^  ' <<<"$stderr")" 2
  [[ -z $(stub_calls gh | jq -c 'select(.[1] // "" | test("/commits/"))') ]]
  assert_equal "$(stub_calls gh | jq -c 'select(.[1] // "" | test("/files"))' | wc -l)" 1
}

# default_proof <audit stronger>: the default word on PR #5, which holds the proof
# docs/proofs/scan.md, audited as <stronger> says (claim, neither or negation), the plan's scope
# taking in docs/.
default_proof() {
  merge_proof docs/proofs/scan.md "$(proof_text T14)"
  default_word
  scope src/ docs/
  as_optimize
  proof_audit T14 docs/proofs/scan.md "$1"
}

@test "an optimize PR whose audit holds merges on the default word" {
  default_proof claim
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r .approval)" default
}

@test "the default word is refused on a split or reversed audit, coming back to Daniel for the per-head word" {
  default_proof neither
  refused "the audit of docs/proofs/scan.md is split: the waiting list asks Daniel for the per-head word; post the proof and the consultant's verdict side by side in the task's thread with the merge line's notes" \
    "$(ask_per_head)"
  merge_again
  proof_audit T14 docs/proofs/scan.md negation
  refused "the audit of docs/proofs/scan.md is reversed: the waiting list asks Daniel for the per-head word; post the proof and the consultant's verdict side by side in the task's thread with the merge line's notes" \
    "$(ask_per_head)"
}

@test "the default word is refused on an optimize PR with no audit, and a bug task's PR changing a proof unaudited" {
  merge_proof docs/proofs/scan.md "$(proof_text T14)"
  default_word
  scope src/ docs/
  as_optimize
  refused "no audit of docs/proofs/scan.md@"
  sed -i 's/"path":"optimize"/"path":"bug"/' "$TEAM_HOME/ledger.jsonl"
  : >"$STUB_CALLS/gh.log"
  refused "no audit of docs/proofs/scan.md@"
}

# The circuit breaker. proj's primary checkout ($primary) a real repository, dev its base, and PR
# #5's head a commit on origin's feat/T14-tooling: breaker_repo
breaker_repo() {
  proj_checkout
  head=$(git -C "${primary:?}" rev-parse feat/T14-tooling)
  green_pr
}

# A commit in $primary writing a line to <file>, with <message>: commit_file <file> <message>
commit_file() {
  echo "$2" >>"${primary:?}/$1"
  git -C "${primary:?}" add "$1"
  git -C "${primary:?}" commit -q -m "$2"
}

# T9's PR #3 of <project> ($UNATTENDED_PROJECT, else agent-team) merged into origin's dev as a
# merge commit bringing one commit in, the merge made at <date> (now by default), and its merged
# event under Daniel's standing merge word, or with <fields> in place of that: unattended
# [<fields>] [<date>]. Sets merged_as (the merge commit) and brought (the commit it brought in).
unattended() {
  local project=${UNATTENDED_PROJECT:-agent-team} fields=${1:-'approval: "default", delegation: {door: "discord", id: "1562692000000000100"}'}
  git -C "${primary:?}" checkout -q -b feat/T9-change dev
  commit_file t9.py "feat: T9's change"
  brought=$(git -C "${primary:?}" rev-parse HEAD)
  git -C "${primary:?}" checkout -q dev
  GIT_COMMITTER_DATE=${2:-$(date -u +%FT%TZ)} git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #3 from owner/feat/T9-change" feat/T9-change
  git -C "${primary:?}" push -q origin dev
  merged_as=$(git -C "${primary:?}" rev-parse HEAD)
  event T9 opened "{project: \"$project\", path: \"feature\", type: \"feat\", title: \"The change\",
    branch: \"feat/T9-change\", base: \"dev\", base_sha: \"0123456\", worktree: \"/w/9\"}"
  event T9 merged "{pr: 3, url: \"https://github.com/owner/proj/pull/3\", merge: \"$merged_as\", head: \"$brought\",
    by: \"the plan\", project: \"$project\", branch: \"feat/T9-change\", $fields}"
}

# A commit on origin's dev with <message>, made at <date> (now by default): on_dev <message>
# [<date>]. Sets reverting, its sha.
on_dev() {
  GIT_COMMITTER_DATE=${2:-$(date -u +%FT%TZ)} git -C "${primary:?}" commit -q --allow-empty -m "$1"
  git -C "${primary:?}" push -q origin dev
  reverting=$(git -C "${primary:?}" rev-parse HEAD)
}

# git revert -m 1 of the unattended merge on origin's dev, its message git's own. Sets reverting.
revert_merge() {
  git -C "${primary:?}" revert -m 1 --no-edit "$merged_as" >/dev/null
  git -C "${primary:?}" push -q origin dev
  reverting=$(git -C "${primary:?}" rev-parse HEAD)
}

# The breaker's trips as logged, without their ts, one per line.
trips() {
  jq -c 'select(.event == "merge-breaker-tripped") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The trip of the unattended merge by $reverting, as logged without its ts: trip [<project>]
# [<merged_at>]
trip() {
  jq -cn --arg p "${1:-agent-team}" --arg m "$merged_as" --arg at "${2:-2026-10-22T02:00:00Z}" --arg r "$reverting" \
    --arg rat "$(TZ=UTC git -C "${primary:?}" log -1 --date='format-local:%Y-%m-%dT%H:%M:%SZ' --format=%cd "$reverting")" \
    '{task: "T9", event: "merge-breaker-tripped", scope: $p, url: "https://github.com/owner/proj/pull/3", merge: $m,
      merged_at: $at, revert: $r, reverted_at: $rat}'
}

# The reason a trip by $reverting gives, from its sha on: tripped_reason
tripped_reason() {
  echo "${reverting:0:7} reverted https://github.com/owner/proj/pull/3, merged unattended at 2026-10-22T02:00:00Z, within 7 days; Daniel gives the default word back with merge-default-restored"
}

# agent-team's PR #5 on the default word, the coordinator's plan under Daniel's standing word, the
# primary checkout real, with an unattended merge on dev: breaker_default
breaker_default() {
  breaker_repo
  app_default coordinator
  standing_word
  unattended
}

# team-merge on the default word refuses nothing for the breaker and logs no trip.
no_trip() {
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r 'select(.task == "T14") | .approval')" default
  assert_equal "$(trips)" ""
  [[ $stderr != *"circuit breaker"* ]]
}

# PR #5 is the revert of the unattended merge: its branch from dev with the merge, holding the
# revert commit $reverting, which GitHub lists among the PR's commits.
revert_pr() {
  git -C "${primary:?}" checkout -q -B feat/T14-tooling dev
  git -C "${primary:?}" revert -m 1 --no-edit "$merged_as" >/dev/null
  git -C "${primary:?}" push -q -f origin feat/T14-tooling
  head=$(git -C "${primary:?}" rev-parse HEAD)
  reverting=$head
  git -C "${primary:?}" checkout -q dev
  green_pr
  jq --arg m "$(git -C "${primary:?}" log -1 --format=%B "$head")" \
    --arg d "$(TZ=UTC git -C "${primary:?}" log -1 --date='format-local:%Y-%m-%dT%H:%M:%SZ' --format=%cd "$head")" \
    '.[1].commit = {message: $m, committer: {date: $d}}' "$gh_dir/commits.json" >"$gh_dir/commits.next"
  mv "$gh_dir/commits.next" "$gh_dir/commits.json"
}

@test "git revert -m 1 of an unattended merge on dev trips the circuit breaker before the next default merge, which is refused" {
  breaker_default
  # The merged event's clock runs ahead of the commits', which bounds nothing.
  jq -c --arg at "$(date -u -d '+8 hours' +%FT%TZ)" 'if .event == "merged" then .ts = $at else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l" && mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  local at
  at=$(jq -r 'select(.event == "merged") | .ts' "$TEAM_HOME/ledger.jsonl")
  revert_merge
  run_bin -1 --separate-stderr team-merge T14
  no_merge_call
  assert_equal "$(trips)" "$(trip agent-team "$at")"
  assert_contains "$stderr" "  the circuit breaker tripped for project agent-team at "
  assert_contains "$stderr" "${reverting:0:7} reverted https://github.com/owner/proj/pull/3, merged unattended at $at, within 7 days; Daniel gives the default word back with merge-default-restored"
  assert_contains "$stderr" "$(ask_per_head ledger)"
  assert_equal "$(word_refusals)" ""
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "a hand-written revert naming a commit the unattended merge brought in by 8 characters, and going on, trips" {
  breaker_default
  on_dev "fix: undo the change

This reverts commit ${brought:0:8}, whose rule was wrong."
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(trips)" "$(trip)"
  assert_contains "$stderr" "$(tripped_reason)"
}

@test "a commit naming the merge that does not hold it trips nothing" {
  breaker_repo
  app_default coordinator
  standing_word
  # A branch from before the merge, merged in after it.
  git -C "${primary:?}" checkout -q -b feat/T8-early dev
  unattended
  git -C "${primary:?}" checkout -q feat/T8-early
  git -C "${primary:?}" commit -q --allow-empty -m "fix: something else

This reverts commit $merged_as."
  git -C "${primary:?}" checkout -q dev
  git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #2 from owner/feat/T8-early" feat/T8-early
  git -C "${primary:?}" push -q origin dev
  no_trip
}

@test "a branch's revert of its own earlier commit, merged with it, trips nothing" {
  breaker_repo
  app_default coordinator
  standing_word
  git -C "${primary:?}" checkout -q -b feat/T9-change dev
  commit_file t9.py "feat: T9's change"
  git -C "${primary:?}" revert --no-edit HEAD >/dev/null
  git -C "${primary:?}" checkout -q dev
  git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #3 from owner/feat/T9-change" feat/T9-change
  git -C "${primary:?}" push -q origin dev
  event T9 opened '{project: "agent-team", path: "feature", type: "feat", title: "The change",
    branch: "feat/T9-change", base: "dev", base_sha: "0123456", worktree: "/w/9"}'
  event T9 merged "{pr: 3, url: \"https://github.com/owner/proj/pull/3\", merge: \"$(git -C "${primary:?}" rev-parse HEAD)\",
    project: \"agent-team\", approval: \"default\", delegation: {door: \"discord\", id: \"1562692000000000100\"}}"
  no_trip
}

@test "a revert more than 7 days after the merge, or of a merge on the per-head word, on Daniel's own plan approval or of another project, trips nothing" {
  breaker_repo
  app_default coordinator
  standing_word
  local before fields
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  # Made 8 days after its merge, by the two commits' committer dates.
  unattended '' "$(date -u -d '9 days ago' +%FT%TZ)"
  on_dev "revert: it

This reverts commit $merged_as." "$(date -u -d '1 day ago' +%FT%TZ)"
  no_trip
  for fields in 'approval: "head"' 'approval: "default"' conventioner; do
    merge_again
    pinned 123456 everyone
    printf '%s\n' "$before" >"$TEAM_HOME/ledger.jsonl"
    git -C "${primary:?}" branch -q -M feat/T9-change "feat/T9-done-$RANDOM"
    if [[ $fields == conventioner ]]; then
      UNATTENDED_PROJECT=conventioner unattended
    else
      unattended "$fields"
    fi
    revert_merge
    no_trip
  done
}

@test "a revert of a merge on a carried word trips" {
  breaker_repo
  app_default coordinator
  standing_word
  unattended 'approval: "head", carried: {from: "0123456"}'
  revert_merge
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(trips)" "$(trip)"
}

@test "a revert of an unattended merge on dev refuses a carried word in the run that logs its trip" {
  carry_case
  primary=$HOME/projects/proj
  unattended
  revert_merge
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(trips)" "$(trip | jq -c 'del(.ts)')"
  assert_contains "$stderr" "  Daniel's word does not carry through own commits while the default word is off: the circuit breaker tripped for project agent-team at "
  assert_equal "$(word_refusals | jq -r .word)" carried
  assert_equal "$(merged_events | jq -r 'select(.task == "T14")')" ""
}

@test "a fetch that fails refuses a carried word as one that cannot be told now, logging nothing" {
  carry_case
  git -C "${HOME:?}/projects/proj" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  the head ${head:0:7} cannot be fetched into "
  assert_equal "$(grep -c 'moved past' <<<"$stderr")" 0
  assert_contains "$stderr" "(whether Daniel's word holds for ${head:0:7} cannot be told now: run team-merge T14 again once it can; ask nothing)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "a run on the per-head word at its own head logs the trip, says it and merges" {
  breaker_repo
  own_by_repo
  plan_md T14
  event T14 plan-approved '{by: "Daniel"}'
  UNATTENDED_PROJECT=proj unattended
  revert_merge
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(trips)" "$(trip proj)"
  assert_contains "$stderr" "team-merge: the circuit breaker tripped for proj: ${reverting:0:7} reverts https://github.com/owner/proj/pull/3, merged unattended at 2026-10-22T02:00:00Z, so the default word is off there until Daniel gives it back (team-log T9 merge-default-restored scope=proj message=<id> channel=<id>): tell Daniel"
  assert_equal "$(merged_events | jq -r 'select(.task == "T14") | .approval')" head
}

@test "a --holds run refuses the default word on a new revert and appends nothing, and the next run appends the trip" {
  breaker_default
  revert_merge
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14 --holds "$head"
  assert_contains "$stderr" "$(tripped_reason)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(trips)" "$(trip)"
}

@test "a second run, and a run after Daniel gives the default word back, trip nothing more, and the giving back lifts the trip" {
  breaker_default
  revert_merge
  run_bin -1 --separate-stderr team-merge T14
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(trips)" "$(trip)"
  assert_contains "$stderr" "$(tripped_reason)"
  discord_has 1562692000000000000
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" T9 merge-default-restored scope=agent-team message=1562692000000000000 "channel=$COORDINATOR"
  assert_equal "$status" 0
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(trips)" "$(trip)"
  assert_equal "$(merged_events | jq -r 'select(.task == "T14") | .approval')" default
}

@test "a fetch that fails refuses the default word as one that cannot be told now, and leaves a per-head word as it is" {
  breaker_default
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  whether a revert of an unattended merge tripped the circuit breaker cannot be told: fatal: "
  assert_contains "$stderr" "$(ask_per_head untold)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  event T14 merge-approved '{url: "https://github.com/owner/proj/pull/5", message: "1562661774950400000"}'
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r 'select(.task == "T14") | .approval')" head
}

@test "merging a revert PR of an unattended merge trips the circuit breaker after the merge, which stands" {
  breaker_repo
  unattended
  revert_pr
  app_default coordinator
  standing_word
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r 'select(.task == "T14") | .approval')" default
  assert_equal "$(trips)" "$(trip)"
  assert_equal "$(jq -r 'select(.event == "merged" or .event == "merge-breaker-tripped") | .task + " " + .event' "$TEAM_HOME/ledger.jsonl" | paste -sd,)" \
    "T9 merged,T14 merged,T9 merge-breaker-tripped"
  assert_contains "$stderr" "team-merge: the circuit breaker tripped for agent-team: ${head:0:7} reverts https://github.com/owner/proj/pull/3, merged unattended at 2026-10-22T02:00:00Z, so the default word is off there until Daniel gives it back (team-log T9 merge-default-restored scope=agent-team message=<id> channel=<id>): tell Daniel"
}

@test "a PR the queue landed, its branch deleted on origin, is logged merged on the default word, the breaker read from the base" {
  breaker_default
  with_queue
  event T14 queued "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\"}"
  # The queue's landing: the branch merged into dev, then deleted.
  git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #5 from owner/feat/T14-tooling" feat/T14-tooling
  git -C "${primary:?}" push -q origin dev
  git -C "${primary:?}" push -q origin --delete feat/T14-tooling
  pr_field ".state = \"MERGED\" | .mergeCommit = {oid: \"$MERGE_SHA\"}"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r 'select(.task == "T14") | .approval')" default
  [[ $stderr != *"cannot be told"* ]]
}

@test "a run that cannot read the PR still logs the trip of a revert on the base" {
  breaker_default
  revert_merge
  rm "$gh_dir/pr.json"
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(trips)" "$(trip)"
}

@test "a trip that could not be logged refuses the default word, saying to run again and not that the PR is listed" {
  breaker_default
  revert_merge
  chmod a-w "$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team-merge T14
  chmod u+w "$TEAM_HOME/ledger.jsonl"
  assert_contains "$stderr" "team-merge: the circuit breaker's trip for ${reverting:0:7} reverting https://github.com/owner/proj/pull/3 was not logged ("
  assert_contains "$stderr" "(Daniel's default word does not hold, and the circuit breaker's trip was not logged ("
  [[ $stderr != *"on the waiting list"* ]]
}

@test "a PR merged while the base cannot be fetched, a revert among its commits the checkout lacks, says the breaker cannot be told" {
  breaker_default
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  event T14 merge-approved '{url: "https://github.com/owner/proj/pull/5", message: "1562661774950400000"}'
  jq --arg m "revert: it

This reverts commit $merged_as." '.[1] = {sha: "2222222222222222222222222222222222222222", commit: {message: $m, committer: {date: (now | todate)}}}' \
    "$gh_dir/commits.json" >"$gh_dir/commits.next"
  mv "$gh_dir/commits.next" "$gh_dir/commits.json"
  jq --arg head "$head" '. + [{sha: $head, commit: {message: "test: two"}}]' "$gh_dir/commits.json" >"$gh_dir/commits.next"
  mv "$gh_dir/commits.next" "$gh_dir/commits.json"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: PR #5 is merged, but whether it reverts an unattended merge cannot be told: "
}

@test "a trip is committed to the records under the reverted merge's task" {
  breaker_default
  revert_merge
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  local team_origin
  team_origin=$(hold_lease home-pc)
  run_bin -1 --separate-stderr team-merge T14
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: ledger T9 merge-breaker-tripped"
}

@test "a PR queued on the standing word, landed with no team-merge waiting after the word was withdrawn, is logged as unattended" {
  breaker_default
  with_queue
  event T14 queued "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\"}"
  git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #5 from owner/feat/T14-tooling" feat/T14-tooling
  git -C "${primary:?}" push -q origin dev
  event T9 merge-delegation-withdrawn "{message: \"1562692000000000200\", channel: \"$COORDINATOR\", reason: \"Daniel withdrew it\"}"
  pr_field ".state = \"MERGED\" | .mergeCommit = {oid: \"$MERGE_SHA\"}"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r 'select(.task == "T14") | .delegation | if type == "object" then .id else . end')" 1562692000000000100
}

# T14's queued PR #5 landed by the queue with no team-merge waiting, GitHub naming its merge commit.
landed_unwatched() {
  git -C "${primary:?}" merge -q --no-ff -m "Merge pull request #5 from owner/feat/T14-tooling" feat/T14-tooling
  git -C "${primary:?}" push -q origin dev
  pr_field ".state = \"MERGED\" | .mergeCommit = {oid: \"$MERGE_SHA\"}"
}

@test "a PR queued on Daniel's plan approval, withdrawn before the queue landed it, is not logged under the standing word" {
  breaker_repo
  app_default Daniel
  standing_word
  with_queue
  event T14 queued "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\"}"
  ledger_line '{ts: "2026-10-22T06:00:00Z", task: "T14", event: "plan-approval-withdrawn", message: "1562692000000000300"}'
  landed_unwatched
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -c 'select(.task == "T14") | [.head, .delegation, .carried]')" "[\"$head\",null,null]"
}

@test "a PR queued on the standing word, its per-head word naming a head the branch dropped, landed unwatched, is logged as unattended" {
  breaker_default
  local dropped
  dropped=$(git -C "${primary:?}" commit-tree "$head^{tree}" -p "$head^" -m "feat: rewritten away")
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$dropped\", project: \"agent-team\"}"
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$dropped\"}"
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\", project: \"agent-team\"}"
  with_queue
  event T14 queued "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\"}"
  event T9 merge-delegation-withdrawn "{message: \"1562692000000000200\", channel: \"$COORDINATOR\", reason: \"Daniel withdrew it\"}"
  landed_unwatched
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(merged_events | jq -r 'select(.task == "T14") | .delegation | if type == "object" then .id else . end')" 1562692000000000100
}

@test "a PR queued on the standing word, landed unwatched when Daniel's per-head word at its own head cannot be read, is counted as the standing word's" {
  breaker_repo
  app_default coordinator
  standing_word
  event T14 pr "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\", project: \"agent-team\"}"
  event T14 review "{verdict: \"pass\", head: \"$head\", target: \"https://github.com/owner/proj/pull/5\", findings: {}, guarded: [\"ci\"], project: \"agent-team\"}"
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$head\"}"
  with_queue
  event T14 queued "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\"}"
  landed_unwatched
  echo '{"allowFrom": "757"}' >"$HOME/.claude/channels/discord/access.json"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "cannot read allowFrom"
  assert_equal "$(merged_events | jq -r 'select(.task == "T14")
    | [.approval, .carried, (.delegation | if type == "object" then .id else . end)] | join(" ")')" "  1562692000000000100"
}

@test "with the reviewer App on, an agent-team PR whose head moved past the per-head word still tries the default word" {
  moved_head own
  app_default
  event T14 merge-approved "{url: \"https://github.com/owner/proj/pull/5\", message: \"1562661774950400000\", head: \"$approved\"}"
  pinned none everyone
  run_bin -1 --separate-stderr team-merge T14
  assert_contains "$stderr" "  the head moved past Daniel's word with ${own:0:7}: ask again"
  assert_contains "$stderr" "  dev's protection and rulesets do not require agent-review from the reviewer App 123456"
}
