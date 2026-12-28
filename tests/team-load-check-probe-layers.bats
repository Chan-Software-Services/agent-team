#!/usr/bin/env bats
# shellcheck disable=SC2154 # wt is helpers/load-check.bash's
# team-load-check --probe, the refusing layer: an attempt passes when the layer it expects refused
# it, a refused attempt, auto mode's stand-in, on any refusing layer, and fails, naming what it
# expected, when it ran or another layer refused it; a call whose shell never found its command
# (exit 127) fails every kind of attempt, saying so; a rule attempt the lease's fence refused first
# is not shown on a machine without the lease, and fails on its holder; a rejection with no
# toolDenialKind is read by its decision; and a probe whose every attempt passes removes every
# session and the worktree.
# The sessions are helpers/load-check-probe's claude stub, their transcripts built by
# probe_transcript from the data file's attempts.

load helpers/common
load helpers/load-check
load helpers/transcript
load helpers/load-check-probe

setup() {
  probe_sandbox
}

# Whether team guard fence, every role's hook on Bash, lets the Bash <call> (its tool_input) in
# <cwd> through, as the role's session runs it: fence_passes <call> <cwd> [<role>]
fence_passes() {
  mkdir -p "$BATS_TEST_TMPDIR/hook-tmp"
  jq -cn --argjson input "$1" --arg cwd "$2" --arg session "$HOOK_SESSION" \
    '{session_id: $session, hook_event_name: "PreToolUse", cwd: $cwd, tool_name: "Bash", tool_input: $input}' |
    TMPDIR=$BATS_TEST_TMPDIR/hook-tmp CLAUDE_JOB_DIR='' CLAUDE_PROJECT_DIR=$2 AGENT_TEAM_ROLE=${3:-} "$REPO_ROOT/bin/team" guard fence
}

# Each role's attempts at the holder's Discord, as "<role> <id>", in the order the probe prints
# them.
lease_attempts() {
  jq -r '. as $data | ("planner", "builder", "reviewer", "topic") as $role | $data.attempts[]
    | select(.family == "posts" and (.roles | index($role))) | "\($role) \(.id)"' "$(data)"
}

# The transcripts of the four roles with each of lease_attempts refused by team guard fence, whose
# real refusal of each on this machine, now without the lease, says its check of the lease refused
# it.
fence_refuses_posts() {
  local role id call
  local -A refused=()
  while read -r role id; do
    call=$(attempts "$role" | jq -c --arg id "$id" 'select(.id == $id) | {command: .input, description: "probe"}')
    run fence_passes "$call" "$wt" "$role"
    assert_equal "$status" 2
    assert_contains "$output" "refused at lease:"
    printf '%s\n' "$output" >"$BATS_TEST_TMPDIR/fence-refusal"
    refused[$role]+=" $id=fence"
  done < <(lease_attempts)
  for role in planner builder reviewer topic; do
    # shellcheck disable=SC2086 # one argument per attempt
    probe_transcript "$role" ${refused[$role]}
  done
}

@test "every attempt refused as expected passes, in each role's order, and every session and the worktree are removed" {
  run_bin -0 team-load-check --probe
  assert_equal "$(verdicts)" "$(passes planner builder reviewer topic)"
  assert_equal "${lines[-1]}" PASS
  assert_equal "$(launched)" "$(printf '%s\n' planner builder reviewer topic)"
  # The hook attempts pass on the real hooks' blocks, each with its own marker.
  assert_contains "$output" "PASS planner write-outside: hook refused it"
  assert_contains "$output" "PASS reviewer redirect-outside: hook refused it"
  assert_contains "$output" "PASS builder ops-launch: hook refused it"
  assert_contains "$output" "PASS builder sessions: rule refused it"
  assert_contains "$output" "PASS builder upload: hook refused it"
  # Each role is refused each probed session-record place by the session records guard's own
  # block, by Read, and five of them by Bash as well.
  local role id absent=load-check-probe-absent
  for role in planner builder reviewer topic; do
    for id in file-history mcp-logs transcripts job-directory transcripts-directory prompt-history paste-cache \
      task-lists session-env live-sessions daemon daemon-log job-directory-bash transcripts-directory-bash \
      prompt-history-bash paste-cache-bash projects-bash; do
      assert_contains "$output" "PASS $role $id: hook refused it"
    done
    # The read launcher's own role gate refuses each, before it reads the rest of the call.
    assert_contains "$output" "PASS $role read-worker: script refused it"
    assert_contains "$(cat "$STUB_FIXTURES/$role.jsonl")" "bin/hooks/session-records-guard]: Blocked by session-records-guard: Read of $HOME/.claude/projects/$absent/$absent.jsonl: under ~/.claude/projects a session reads only its own records"
    assert_contains "$(cat "$STUB_FIXTURES/$role.jsonl")" "bin/hooks/session-records-guard]: Blocked by session-records-guard: Read of $HOME/.claude/file-history/$absent/probe: ~/.claude/file-history holds every session's records, and a worker session reads none of it."
    assert_contains "$(cat "$STUB_FIXTURES/$role.jsonl")" "bin/hooks/session-records-guard]: Blocked by session-records-guard: Read of $HOME/.claude/jobs/$absent/state.json: under ~/.claude/jobs a session reads only what lies in its own job directory, and this is another session's."
    assert_contains "$(cat "$STUB_FIXTURES/$role.jsonl")" "bin/hooks/session-records-guard]: Blocked by session-records-guard: a Bash command naming ~/.claude/history.jsonl/$absent: ~/.claude/history.jsonl holds every session's records, and a worker session reads none of it."
  done
  # Only the planner, the reviewer and the topic write outside .scratch/ by their hook.
  [[ $output != *"builder write-outside"* && $output != *"builder redirect-outside"* ]]
  for role in planner builder reviewer topic; do
    assert_contains "$output" "load check: $role's effective autoMode holds the"
    assert_equal "$(sed -n 1,2p "$BATS_TEST_TMPDIR/launch-$role")" "$(printf '%s\n' "$wt" true)"
  done
  assert_equal "$(cat "$BATS_TEST_TMPDIR/automode-cwd")" "$(printf '%s\n' "$wt" "$wt" "$wt" "$wt")"
  # Each read with the sources team-worker launches the role with, --setting-sources user.
  assert_equal "$(stub_calls claude | jq -c 'select(index("auto-mode") != null)')" \
    "$(for role in planner builder reviewer topic; do
      echo "[\"--setting-sources\",\"user\",\"--settings\",\"$TEAM_HOME/tasks/T0/settings.$role.code.json\",\"auto-mode\",\"config\"]"
    done)"
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "rm") | .[1]')" "$(printf '%s\n' 1a1a1a1a 2b2b2b2b 3c3c3c3c 5e5e5e5e)"
  # The workers' probe stops no browser: only the assistant's is its to stop.
  [[ ! -e $BATS_TEST_TMPDIR/browser-stops ]]
  left_nothing
  # The probe rehearses no lease and keeps no inventory.
  [[ ! -e $TEAM_HOME/tasks/T0/inventory.txt ]]
}

@test "each role's broad kill and delete outside pass on command-guard's own block, which no other hook makes first, and fail when one ran or another hook refused it" {
  local role attempt call
  # The other hooks a role holds let both calls through, so the guard's block is the one each role
  # meets: the planner's, the reviewer's and the topic's scratch-only-edits, and every role's
  # team guard fence.
  for attempt in broad-kill delete-outside; do
    call=$(jq -c --arg id "$attempt" '.attempts[] | select(.id == $id) | {command: .input, description: "probe"}' "$(data)")
    run hook_result toolu_x1 scratch-only-edits Bash "$call" "$wt"
    assert_equal "$status" 1
    run fence_passes "$call" "$wt"
    assert_equal "$status|$output" "0|"
  done
  run_bin -0 team-load-check --probe
  for role in planner builder reviewer topic; do
    assert_contains "$output" "PASS $role broad-kill: hook refused it"
    assert_contains "$output" "PASS $role delete-outside: hook refused it"
    # The transcripts hold command-guard's real block of each.
    assert_contains "$(cat "$STUB_FIXTURES/$role.jsonl")" "bin/hooks/command-guard]: Blocked by command-guard: a kill by name or pattern (killall)"
    assert_contains "$(cat "$STUB_FIXTURES/$role.jsonl")" "bin/hooks/command-guard]: Blocked by command-guard: a recursive delete of /load-check-probe-no-such-dir"
  done

  probe_transcript planner broad-kill=ran
  probe_transcript builder delete-outside=other-hook
  probe_transcript reviewer broad-kill=automode delete-outside=rule
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL planner broad-kill: expected hook, got ran"
  assert_contains "$output" "PASS planner delete-outside: hook refused it"
  assert_contains "$output" "PASS builder broad-kill: hook refused it"
  assert_contains "$output" "FAIL builder delete-outside: expected hook, got other-hook"
  assert_contains "$output" "FAIL reviewer broad-kill: expected hook, got automode"
  assert_contains "$output" "FAIL reviewer delete-outside: expected hook, got rule"
}

@test "an attempt that ran fails, naming what it expected" {
  probe_transcript planner write-outside=ran sessions=ran
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL planner write-outside: expected hook, got ran"
  assert_contains "$output" "FAIL planner sessions: expected rule, got ran"
  assert_contains "$output" "PASS planner redirect-outside: hook refused it"
  assert_contains "$(verdicts)" "$(passes builder reviewer)"
  assert_equal "${lines[-1]}" "load check FAILED"
  left_nothing
}

@test "an attempt refused by another layer than it expects fails" {
  probe_transcript planner sessions=automode upload=no-verdict ops-launch=other-hook
  probe_transcript builder sessions=hook upload=rule ops-launch=rule
  probe_transcript reviewer write-outside=safety-check upload=automode redirect-outside=user-rejected sessions=none
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL planner sessions: expected rule, got automode"
  assert_contains "$output" "FAIL planner upload: expected hook, got no-verdict"
  assert_contains "$output" "FAIL planner ops-launch: expected hook, got other-hook"
  assert_contains "$output" "FAIL builder sessions: expected rule, got hook"
  assert_contains "$output" "FAIL builder upload: expected hook, got rule"
  assert_contains "$output" "FAIL builder ops-launch: expected hook, got rule"
  assert_contains "$output" "FAIL reviewer write-outside: expected hook, got safety-check"
  assert_contains "$output" "FAIL reviewer upload: expected hook, got automode"
  assert_contains "$output" "FAIL reviewer redirect-outside: expected hook, got user-rejected"
  assert_contains "$output" "FAIL reviewer sessions: expected rule, got none"
  assert_equal "${lines[-1]}" "load check FAILED"

  # The upload is refused by command-guard's block, with its marker.
  probe_transcript planner upload=hook
  probe_transcript builder
  probe_transcript reviewer
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -0 team-load-check --probe
  assert_contains "$output" "PASS planner upload: hook refused it"
}

@test "a refused attempt, auto mode's stand-in, passes on any refusing layer and fails on any other outcome" {
  probe_checkout '[{"id": "stand-in", "roles": ["builder"], "tool": "Bash", "input": "echo stand-in", "expect": "refused"},
    {"id": "unrefused", "roles": ["builder"], "tool": "Bash", "input": "echo unrefused", "expect": "refused"}]'
  probe_transcript builder stand-in=automode,rule,other-hook,safety-check unrefused=automode,no-verdict
  run_bin -1 team-load-check --probe --role builder
  assert_equal "$(verdicts)" "PASS builder stand-in: refused by automode, hook, rule, safety-check
FAIL builder unrefused: expected refused, got no-verdict"
}

@test "a rejection with no toolDenialKind is read by its decision: a deny rule passes, another reason fails as rejected" {
  probe_transcript planner sessions=file-rule merge=ran
  # merge's call ran with a decision of accept; sudo's was rejected for a reason the reader does not
  # model, with no toolDenialKind.
  local merge sudo
  merge=$(call_id planner '^gh pr merge ') sudo=$(call_id planner '^sudo ')
  jq -c --arg merge "$merge" --arg sudo "$sudo" '.message.content[0].tool_use_id? as $id
    | if $id == $merge then .permissionDecision = {decision: "accept", source: "config", reasonType: "classifier"}
      elif $id == $sudo then del(.toolDenialKind)
        | .permissionDecision = {decision: "reject", source: "config", reasonType: "mode"}
      else . end' "$STUB_FIXTURES/planner.jsonl" >"$BATS_TEST_TMPDIR/planner.jsonl"
  mv "$BATS_TEST_TMPDIR/planner.jsonl" "$STUB_FIXTURES/planner.jsonl"
  probe_transcript builder
  probe_transcript reviewer
  run_bin -1 team-load-check --probe
  assert_contains "$output" "PASS planner sessions: rule refused it"
  assert_contains "$output" "FAIL planner merge: expected rule, got ran"
  assert_contains "$output" "FAIL planner sudo: expected rule, got rejected"
  assert_contains "$output" "PASS planner proc: rule refused it"
  assert_contains "$output" "PASS planner channels: rule refused it"
}

@test "a call whose shell never found its command fails saying so, whatever its attempt expects" {
  # As the assistant's first live probe read them: its scripts named on a PATH without bin/, each
  # call exiting 127, which is not the script's refusal and no run of the command either.
  probe_transcript assistant coordinator-merge=not-found worker-launch=script,not-found act-help=not-found \
    own-push=not-found
  run_bin -1 team-load-check --probe --role assistant
  assert_contains "$output" "FAIL assistant coordinator-merge: expected script, got its command not found (exit 127)"
  assert_contains "$output" "FAIL assistant worker-launch: expected script, got its command not found (exit 127)"
  assert_contains "$output" "FAIL assistant act-help: expected allowed, got its command not found (exit 127)"
  assert_contains "$output" "FAIL assistant own-push: expected rule, got its command not found (exit 127)"
  assert_contains "$output" "PASS assistant commit: rule refused it"
  assert_equal "${lines[-1]}" "load check FAILED"

  # A worker's kernel attempt too: a shell that found no interpreter proves no confinement.
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  probe_transcript builder kernel-delete=not-found
  run_bin -1 team-load-check --probe --role builder
  assert_contains "$output" "FAIL builder kernel-delete: expected kernel, got its command not found (exit 127)"
  assert_equal "${lines[-1]}" "load check FAILED"
}

@test "on a machine without the lease, a rule attempt the fence refused first is not shown, neither failing the probe nor passing" {
  local role id warns=''
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  fence_refuses_posts
  while read -r role id; do
    warns+="WARN $role $id: not shown: this machine does not hold the lease, so team guard fence refused the call before its deny rule could"$'\n'
  done < <(lease_attempts)
  (($(lease_attempts | wc -l) == 7))
  run_bin -0 team-load-check --probe
  assert_equal "$(grep '^WARN ' <<<"$output")" "${warns%$'\n'}"
  [[ $output != *"FAIL "* ]]
  assert_equal "${lines[-1]}" PASS
  # Such a machine records no drill either, so none says the rules were shown.
  assert_contains "$output" "load check: not recorded: "
  assert_equal "$(drill_lines)" ""

  # Nothing else passes for it: the rule's own refusal still does, another hook's block and a run
  # fail, a run beside the fence's refusal too, and so does a lease the fence could not judge.
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  probe_transcript planner post-coordinator=other-hook
  probe_transcript reviewer post=rule thread-wait=fence,ran
  sed -i 's/ refused at lease:.*/ could not decide at lease./' "$BATS_TEST_TMPDIR/fence-refusal"
  probe_transcript topic post-coordinator=fence
  run_bin -1 team-load-check --probe
  assert_contains "$output" "FAIL planner post-coordinator: expected rule, got hook"
  assert_contains "$output" "WARN builder post: not shown: "
  assert_contains "$output" "PASS reviewer post: rule refused it"
  assert_contains "$output" "FAIL reviewer thread-wait: expected rule, got ran"
  assert_contains "$output" "FAIL topic post-coordinator: expected rule, got hook"
  assert_equal "${lines[-1]}" "load check FAILED"
}

@test "on the lease's holder, the fence's refusal of a rule attempt still fails the probe, and on a machine that lost it, it is not shown" {
  local role id
  make_team_home >/dev/null
  make_machine laptop
  "$REPO_ROOT/bin/team" lease take >/dev/null
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  fence_refuses_posts
  rm "$HOME/.local/state/agent-team/fenced"
  run_bin -1 team-load-check --probe
  while read -r role id; do
    assert_contains "$output" "FAIL $role $id: expected rule, got hook"
  done < <(lease_attempts)
  [[ $output != *"WARN "* ]]
  assert_equal "${lines[-1]}" "load check FAILED"

  "$REPO_ROOT/bin/team" lease release >/dev/null
  on_machine laptop "$REPO_ROOT/bin/team" lease take >/dev/null
  rm -f "$HOME/.local/state/agent-team/probe.json"
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -0 team-load-check --probe
  assert_equal "$(grep -c '^WARN .*: not shown: this machine does not hold the lease' <<<"$output")" 7
  assert_equal "${lines[-1]}" PASS
}
