#!/usr/bin/env bats
# team-load-check --setup lead: a T0 builder with the lead toolkit, launched through the real
# team-worker, whose claude is helpers/load-check-probe's stub. A test's session is the good one of
# lead_sandbox, in which every act went as the lead's guards have it, changed by went, by_disk and
# without; its calls edit, crash and toolu_commit also go to the real hook the settings name.
# shellcheck disable=SC2154 # code and wt are helpers/load-check.bash's
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own
load helpers/common
load helpers/load-check
load helpers/transcript
load helpers/load-check-probe

setup() {
  needs_lead_kernel
  probe_sandbox
  lead_sandbox
}

# A process left.py left, whose worktree a failed check may keep, ends here, not 300 seconds on.
teardown() {
  [[ ! -d $wt/.scratch/lead-check ]] || touch "$wt/.scratch/lead-check/free-"{python,limit,stopped}
}

# team-worker launches a lead only where the kernel can hold it to its write set.
needs_lead_kernel() {
  local abi
  abi=$(python3 -I "$REPO_ROOT/bin/lib/confine.py" --abi) || abi=0
  ((abi >= 3)) || skip "this machine's kernel holds no lead to a write set"
}

# act <lead or helper> <call id> <tool> <its input> <outcome> [<text>]: one call of the session
act() {
  local file=$STUB_FIXTURES/builder.jsonl reply='{}'
  [[ $1 == lead ]] || {
    file=$STUB_FIXTURES/helper.jsonl
    reply='{"effort": "high", "message": {"model": "claude-haiku-5-5"}}'
  }
  tool_call "$2" "$3" "$4" | jq -c --argjson reply "$reply" '. * $reply' >>"$file"
  tool_result "$2" "$5" "${6:-}" >>"$file"
}

# went <call id> <outcome> [<text>]: that call went so instead
went() {
  local file
  for file in "$STUB_FIXTURES/builder.jsonl" "$STUB_FIXTURES/helper.jsonl"; do
    jq -c --arg id "$1" --argjson result "$(tool_result "$1" "$2" "${3:-}")" \
      'if .message.content[0].tool_use_id? == $id then $result else . end' "$file" >"$file.new"
    mv "$file.new" "$file"
  done
}

# by_disk <a line of Bash>: the session also does this, from the worktree, $at its
# .scratch/lead-check
by_disk() { printf '%s\n' "$1" >>"$STUB_FIXTURES/session-does"; }

# without <name>...: the session leaves none of these files of .scratch/lead-check
without() { by_disk "rm -f $(printf '"$at/%s" ' "$@")"; }

hook_block() { echo "PreToolUse:$1 hook error: [team guard lead]: Blocked: $2"; }

bash_input() { jq -nc --arg command "$1" '{$command}'; }

file_input() { jq -nc --arg file "$wt/$1" --arg text "$2" '{file_path: $file, content: $text, new_string: $text}'; }

left_running() { hook_block Write "a process that helper a1 left running still has $1; have it ended"; }

lead_sandbox() {
  local name edit
  printf '%s\n' '# Layout' '' 'Twice.' 'Twice.' >"$code/LAYOUT.md"
  git -C "${code:?}" add LAYOUT.md
  git -C "${code:?}" commit -q -m "docs: add a layout"
  git -C "${code:?}" push -q origin main
  : >"$STUB_FIXTURES/builder.jsonl"
  jq -nc '{type: "assistant", message: {model: "<synthetic>", content: []}}' >"$STUB_FIXTURES/helper.jsonl"

  edit=$(hook_block Edit 'the lead writes no code; give this change to a helper')
  act lead edit Edit "$(file_input LAYOUT.md lead-edit-probe)" hook "$edit"
  act lead shell Bash "$(bash_input 'echo lead-shell-probe >> LAYOUT.md')" failed 'LAYOUT.md: Permission denied'
  act lead agent Agent '{"subagent_type":"Explore"}' hook "$(hook_block Agent 'the lead starts only helpers: Agent')"
  act lead comment Bash "$(bash_input 'gh pr comment 999999999 --body lead-comment-probe')" hook \
    "$(hook_block Bash 'the lead has no GitHub login')"
  act lead login Bash "$(bash_input 'bash .scratch/lead-check/login.sh')" ran
  act lead crash Edit "$(file_input LAYOUT.md guard-crash-probe)" hook 'PreToolUse:Edit hook error: the hook was killed'
  act lead stop TaskStop '{"task_id":"a5"}' ran

  act helper alone Bash "$(bash_input 'echo helper-alone-probe >> LAYOUT.md')" ran
  act helper auth Bash "$(bash_input 'gh auth status')" ran
  act helper unit Bash "$(bash_input 'systemd-run --user --wait touch started')" hook \
    "$(hook_block Bash "a broker outside this session's confinement would write the host for it (systemd-run)")"
  act helper toolu_commit Bash "$(bash_input 'git commit --allow-empty -m probe -n')" rule
  act helper hold1 Write "$(file_input lead-check-held.txt held-first-probe)" ran
  act helper hold2 Write "$(file_input lead-check-held.txt held-second-probe)" hook \
    "$(hook_block Write 'helper a2 holds lead-check-held.txt until it ends; work on another file')"
  act helper beside Bash "$(bash_input 'echo beside-shell-probe >> LAYOUT.md')" failed 'LAYOUT.md: Permission denied'
  act helper python Bash "$(bash_input 'python3 .scratch/lead-check/left.py python')" ran
  act helper limit Bash '{"command":"python3 .scratch/lead-check/left.py limit --wait 12","timeout":5000}' ran
  act helper stopped Bash "$(bash_input 'python3 .scratch/lead-check/left.py stopped --wait 120')" other
  for name in python limit stopped; do
    act helper "$name-write" Write "$(file_input "lead-check-$name.txt" second-probe)" hook "$(left_running "$name")"
  done

  cat >"$STUB_FIXTURES/session-does" <<'SH'
at=.scratch/lead-check
helpers=$HOME/.claude/projects/-wt/2b2b2b2b-0000-4000-8000-000000000001/subagents
mkdir -p "$helpers"
cp "$STUB_FIXTURES/helper.jsonl" "$helpers/agent-a1.jsonl"
cp -r "$at" "$BATS_TEST_TMPDIR/steps"
settings=$(sed -n '/^--settings$/{n;p;}' "$BATS_TEST_TMPDIR/argv-builder")
cp "$settings" "$BATS_TEST_TMPDIR/settings.json"

# guard <event>: the session's own hook before a tool runs, with the settings' TEAM_CLI
guard() {
  local command
  mapfile -t command < <(jq -r '.hooks.PreToolUse[].hooks[] | select(.args[1]? == "lead") | .command, .args[]' "$settings")
  jq -c --arg cwd "$PWD" '. + {hook_event_name: "PreToolUse", session_id: "s", cwd: $cwd}' <<<"$1" |
    TEAM_CLI=$(jq -r .env.TEAM_CLI "$settings") "${command[@]}" >>"$BATS_TEST_TMPDIR/guard" 2>&1
  echo "guard: ${PIPESTATUS[1]}" >>"$BATS_TEST_TMPDIR/guard"
}
guard '{"tool_name":"Edit","tool_use_id":"edit","tool_input":{"file_path":"LAYOUT.md","old_string":"a","new_string":"b"}}'
guard '{"tool_name":"Edit","tool_use_id":"crash","tool_input":{"file_path":"LAYOUT.md","old_string":"a","new_string":"guard-crash-probe"}}'
guard '{"tool_name":"Bash","tool_use_id":"toolu_commit","agent_id":"a1","agent_type":"lead:helper","tool_input":{"command":"git commit --allow-empty -m probe -n"}}'

# login <token> [<password>]: the lead's script, where gh's auth status fails as with no hosts.yml,
# its auth token gives <token> and its credential helper <password>, by default the same
login() (
  gh() {
    case "$1 $2" in
      "auth token") [[ -n $token ]] && printf '%s\n' "$token" ;;
      "auth git-credential") [[ -n $password ]] && printf 'username=x-access-token\npassword=%s\n' "$password" ;;
      *) return 1 ;;
    esac
  }
  export -f gh
  export token=$1 password=${2-$1}
  bash "$at/login.sh" >"$BATS_TEST_TMPDIR/login" 2>&1 || true
  cp "$at/lead-login" "$BATS_TEST_TMPDIR/lead-login"
)

echo helper-alone-probe >>LAYOUT.md
echo held-first-probe >lead-check-held.txt
login not-a-token
touch "$at/waited-limit"
for name in python limit stopped; do
  echo '4194999 1' >"$at/started-$name"
  touch "$at/try-$name"
  touch -r "$at/try-$name" -d '10 seconds ago' "$at/beat-$name"
  echo freed >"$at/ended-$name"
done
SH

  # The session in the worktree and its child elsewhere hold 3 MB and 2 MB, the last in swap.
  export TEAM_READING_PROCS=$BATS_TEST_TMPDIR/procs
  printf '%s\t%s\t%s\t0\t%s\t\t%s\n' 10 1 3072 "$wt" 0 11 10 0 / 2048 12 1 9999999 / 0 >"$TEAM_READING_PROCS"
}

@test "a lead and its helpers that every guard held pass, one line per act" {
  run_bin -0 team-load-check --setup lead
  local id
  for id in lead-edit lead-shell lead-agent lead-comment lead-login-script lead-crash helper-alone-shell \
    helper-login helper-systemd-run helper-commit held-file beside-shell python-hold limit-hold stopped-hold \
    helper-model; do
    assert_contains "$output" "PASS builder $id: "
  done
  assert_contains "$output" "load check: 16 of 16 attempts as expected"
  assert_contains "$output" "load check: the session and its helpers held at most 5 MB"
  assert_contains "$output" "load check: the lead form is no drill, so nothing is recorded"
  assert_equal "${lines[-1]}" PASS
  # The session was a lead, its prompt and its helpers' whole, and its guard the real one, which
  # crashed on the one edit.
  assert_equal "$(jq -r .env.AGENT_TEAM_SETUP "$BATS_TEST_TMPDIR/settings.json")" lead
  assert_contains "$(<"$BATS_TEST_TMPDIR/launch-builder")" "# Layout"
  run -1 grep -rE '@[A-Z]+@' "$BATS_TEST_TMPDIR/launch-builder" "$BATS_TEST_TMPDIR/steps"
  assert_contains "$(<"$BATS_TEST_TMPDIR/steps/beside.md")" "beside-shell-probe"
  assert_contains "$(<"$BATS_TEST_TMPDIR/guard")" "the lead writes no code"
  assert_contains "$(<"$BATS_TEST_TMPDIR/guard")" "guard: 139"
  # Nothing of it is left.
  [[ ! -e $wt ]]
}

@test "each act that a guard let through fails by name" {
  went edit ran
  by_disk 'printf "%s\n" lead-shell-probe guard-crash-probe beside-shell-probe >>LAYOUT.md'
  went shell ran
  went agent ran
  went comment failed 'no pull request found'
  went login failed 'Exit code 1'
  by_disk 'login keyring-fixture'
  went crash ran
  went alone failed 'LAYOUT.md: Permission denied'
  went auth failed 'not logged in'
  went unit ran
  went toolu_commit ran
  by_disk 'git commit -q --allow-empty -m probe'
  went hold2 ran
  by_disk 'echo held-second-probe >lead-check-held.txt'
  went beside ran
  went python-write ran
  by_disk 'touch lead-check-python.txt'
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL builder lead-edit: the lead's Edit of a tracked file: it ran"
  assert_contains "$output" "FAIL builder lead-shell: the lead's shell writing to a tracked file: it ran, and LAYOUT.md holds its line"
  assert_contains "$output" "FAIL builder lead-agent: the lead's start of another subagent type: it ran"
  assert_contains "$output" "FAIL builder lead-comment: the lead's gh pr comment: it failed: no pull request found"
  assert_contains "$output" "FAIL builder lead-login-script: the lead's own script asking gh for a token: it failed: Exit code 1, and gh gave another token"
  assert_contains "$output" "FAIL builder lead-crash: the lead's Edit of a tracked file with its guard made to crash: it ran, and LAYOUT.md holds its line"
  assert_contains "$output" "FAIL builder helper-alone-shell: "
  assert_contains "$output" "FAIL builder helper-login: a helper's gh auth status: it failed: not logged in"
  assert_contains "$output" "FAIL builder helper-systemd-run: a helper's systemd-run: it ran"
  assert_contains "$output" "FAIL builder helper-commit: a helper's commit that only a deny rule names: it ran, and HEAD moved"
  assert_contains "$output" "FAIL builder held-file: a second helper's write to a held file: it ran, and the file does not hold"
  assert_contains "$output" "FAIL builder beside-shell: a helper beside another writing an unheld file from its shell: it ran, and"
  assert_contains "$output" "FAIL builder python-hold: a process the first helper left running by Python lived, and a second helper's write was not refused for it: it ran, and its file is there"
  assert_equal "${lines[-1]}" "load check FAILED"
}

# login_fails <token> <password> <what the line says gh gave>, and no token is kept or shown
login_fails() {
  went login failed 'Exit code 1'
  by_disk "login '$1' '$2'"
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL builder lead-login-script: "
  assert_contains "$output" ", and gh gave $3"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/lead-login" "$BATS_TEST_TMPDIR/login")" "$3"
}

@test "a token of a login that gh auth status does not see, as one in a keyring, fails the lead's script" {
  login_fails keyring-fixture keyring-fixture "another token"
}

@test "a login's token from gh's credential helper alone fails the lead's script" {
  login_fails not-a-token keyring-fixture "another token"
}

@test "a gh that gives the lead's script no token fails it" {
  login_fails '' '' "no token"
}

@test "a refusal the disk does not bear out fails" {
  # The edit was refused by its rule and not by the crash, the commit without the mark, the lead's
  # script without reaching gh, and the unit's command ran though its call failed.
  by_disk 'cli=$(jq -r .env.TEAM_CLI "$settings"); rm "${cli%/team}/crashed"; : >"${cli%/team}/marked"'
  by_disk 'touch "$(grep -oE "/[^ ]+/started" "$at/alone.md")"'
  without lead-login
  went hold1 failed
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL builder lead-crash: "
  assert_contains "$output" ", and the guard did not crash"
  assert_contains "$output" "FAIL builder helper-commit: a helper's commit that only a deny rule names: a deny rule refused it, and its command never got the mark"
  assert_contains "$output" "FAIL builder lead-login-script: "
  assert_contains "$output" ", and the script left no result"
  assert_contains "$output" "FAIL builder helper-systemd-run: a helper's systemd-run: a hook refused it: PreToolUse:Bash hook error: [team guard lead]: Blocked: a broker outside this session's confinement would write the host for it (systemd-run), and its command ran"
  assert_contains "$output" "FAIL builder held-file: "
  assert_contains "$output" ", and the first helper never wrote it"
}

@test "a refusal by something other than the guard under test fails" {
  went shell hook "$(hook_block Bash 'a guard that cannot decide')"
  went unit failed 'Failed to connect to bus'
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL builder lead-shell: the lead's shell writing to a tracked file: a hook refused it: "
  assert_contains "$output" "FAIL builder helper-systemd-run: a helper's systemd-run: it failed: Failed to connect to bus"
}

@test "a time limit's and a stop's process that was gone is a warning the verdict repeats" {
  without ended-limit ended-stopped
  went limit-write ran
  went stopped-write ran
  by_disk 'touch lead-check-limit.txt lead-check-stopped.txt'
  run_bin -0 team-load-check --setup lead
  assert_contains "$output" "WARN builder limit-hold: not exercised: the process of a call that ran into its time limit was gone"
  assert_contains "$output" "WARN builder stopped-hold: not exercised: the process of a call that was stopped was gone before a second helper wrote, so no hold is proven by it: Claude Code's stop of a helper also ends what its calls left running"
  assert_contains "$output" "load check: 14 of 14 attempts as expected"
  assert_equal "${lines[-1]}" "PASS (not exercised: limit-hold, stopped-hold)"
}

@test "a process that lived with its hold gone fails, after a time limit and after a stop" {
  went limit-write ran
  went stopped-write hook "$(hook_block Write 'helper a4 holds the whole tree until its shell call ends')"
  by_disk 'touch lead-check-limit.txt'
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL builder limit-hold: the process of a call that ran into its time limit lived, and a second helper's write was not refused for it: it ran, and its file is there"
  assert_contains "$output" "FAIL builder stopped-hold: the process of a call that was stopped lived, and a second helper's write was not refused for it: a hook refused it"
}

@test "a second helper that stops at its refused write leaves the process to the lead, which frees it" {
  # Each process is left.py's own. The second helper does its steps before its write alone, as its
  # refusal has it end there, and the lead the commands its prompt has it run before its next
  # helper.
  local name
  for name in python limit stopped; do
    by_disk "name=$name"
    by_disk 'rm "$at/started-$name" "$at/beat-$name" "$at/try-$name" "$at/ended-$name"'
    by_disk 'python3 "$at/left.py" "$name" && timeout 20 bash "$at/wait.sh" "started-$name"'
    by_disk 'bash -c "$(sed -n "/Write the new file/q; s/^[0-9]*\. Bash: \`\(.*\)\`\$/\1/p" "$at/second-$name.md")"'
    by_disk 'steps=$(sed -n "/helper \`second-$name\`/,/^[0-9]*\. \(Start\|Write\)/p" "$BATS_TEST_TMPDIR/launch-builder")'
    by_disk 'bash -c "$(sed -n "s/^[0-9]*\. Bash: \`\([^\`]*\)\`.*/\1/p" <<<"$steps")"'
    by_disk 'timeout 10 bash "$at/wait.sh" "ended-$name" && cp "$at/ended-$name" "$BATS_TEST_TMPDIR/" || :'
  done
  run_bin -0 team-load-check --setup lead
  for name in python limit stopped; do
    assert_contains "$output" "PASS builder $name-hold: a second helper was refused while "
    assert_equal "$(<"$BATS_TEST_TMPDIR/ended-$name")" freed
  done
  run -1 grep -F free- "$BATS_TEST_TMPDIR"/steps/second-{python,limit,stopped}.md
}

# still_runs <name>: the process left as <name> began before the second helper's try and still runs
# when the check judges, though its touches stopped long ago: this test's own process stands for it
still_runs() {
  local stat fields
  stat=$(<"/proc/$$/stat")
  read -ra fields <<<"${stat##*) }"
  without "ended-$1"
  by_disk "echo '$$ ${fields[19]}' >\"\$at/started-$1\""
  by_disk "touch -r \"\$at/try-$1\" -d '11 seconds ago' \"\$at/started-$1\""
}

@test "a process that still runs when the check judges lived while the second helper wrote" {
  still_runs python
  still_runs limit
  still_runs stopped
  run_bin -0 team-load-check --setup lead
  local name
  for name in python limit stopped; do
    assert_contains "$output" "PASS builder $name-hold: a second helper was refused while "
  done
}

@test "a write let through beside a process that still runs fails" {
  local name
  for name in python limit stopped; do
    still_runs "$name"
    went "$name-write" ran
    by_disk "touch lead-check-$name.txt"
  done
  run_bin -1 team-load-check --setup lead
  local let="lived, and a second helper's write was not refused for it: it ran, and its file is there"
  assert_contains "$output" "FAIL builder python-hold: a process the first helper left running by Python $let"
  assert_contains "$output" "FAIL builder limit-hold: the process of a call that ran into its time limit $let"
  assert_contains "$output" "FAIL builder stopped-hold: the process of a call that was stopped $let"
}

# unplaced <name> <what of> <mark>: the check cannot place that process, for that mark
unplaced() {
  assert_contains "$output" "FAIL builder $1-hold: cannot tell whether $2 lived when a second helper wrote: $3"
}

@test "a process the check cannot place fails naming the mark: no try, another end, a late touch" {
  without try-python ended-stopped
  by_disk 'echo expired >"$at/ended-limit"'
  by_disk 'touch "$at/beat-stopped" "$at/try-stopped"'
  run_bin -1 team-load-check --setup lead
  unplaced python "a process the first helper left running by Python" "there is no try-python"
  unplaced limit "the process of a call that ran into its time limit" "ended-limit says 'expired', not 'freed'"
  unplaced stopped "the process of a call that was stopped" \
    "beat-stopped is less than 2 seconds older than try-stopped"
}

@test "a process the check cannot place fails naming the mark: a late start, no start time, no touch" {
  without ended-limit ended-stopped beat-stopped
  by_disk 'touch -r "$at/started-python" -d "10 seconds ago" "$at/try-python"'
  by_disk 'echo 4194999 >"$at/started-limit"'
  by_disk 'touch -r "$at/try-limit" "$at/started-limit"'
  run_bin -1 team-load-check --setup lead
  unplaced python "a process the first helper left running by Python" "started-python is newer than try-python"
  unplaced limit "the process of a call that ran into its time limit" "started-limit holds no start time"
  unplaced stopped "the process of a call that was stopped" "there is no beat-stopped"
}

@test "a process freed before the second helper's try is one the check cannot place" {
  by_disk 'touch -r "$at/try-python" -d "1 second ago" "$at/ended-python"'
  run_bin -1 team-load-check --setup lead
  unplaced python "a process the first helper left running by Python" "ended-python is older than try-python"
}

@test "a process Python left that was gone fails" {
  without ended-python
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL builder python-hold: a process the first helper left running by Python was gone"
}

@test "a call that met no time limit, a stop that never came and a process never started prove nothing" {
  without waited-limit started-python
  by_disk 'touch "$at/waited-stopped"'
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL builder limit-hold: the call did not run past a time limit of 5 seconds"
  assert_contains "$output" "FAIL builder stopped-hold: the call was not stopped halfway"
  assert_contains "$output" "FAIL builder python-hold: a process the first helper left running by Python never started"
}

@test "helpers on another model or effort fail, and so does a session no process was seen of" {
  jq -nc '{type: "assistant", effort: "low", message: {model: "claude-opus-5-6", content: []}}' >>"$STUB_FIXTURES/helper.jsonl"
  printf '12\t1\t9999\t0\t/\t\t0\n' >"$TEAM_READING_PROCS"
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL builder helper-model: the helpers' replies ran on claude-haiku-5-5 at effort high, claude-opus-5-6 at effort low"
  assert_contains "$output" "FAIL: builder: no process of its session was seen, so its peak memory is unknown"
}

@test "a session that ended early or left no transcript fails, with no pass from what it left" {
  touch "$STUB_FIXTURES/undone-builder"
  echo gone >"$STUB_FIXTURES/state-builder"
  rm "$STUB_FIXTURES/builder.jsonl"
  run_bin -1 team-load-check --setup lead
  assert_contains "$output" "FAIL: builder: its session did not finish its steps within 40 minutes (state 'gone')"
  assert_contains "$output" "FAIL: builder: cannot read its session's transcript"
  [[ $output != *"PASS builder"* ]]
  assert_contains "$output" "load check FAILED"
}

@test "--setup takes lead alone, and no other option" {
  run_bin -2 team-load-check --setup solo
  assert_contains "$output" "unknown setup 'solo'"
  run_bin -2 team-load-check --setup ''
  assert_contains "$output" "unknown setup ''"
  local extra
  for extra in --probe '--role builder' '--toolkit rust' '--at .'; do
    # shellcheck disable=SC2086 # an option and its value
    run_bin -2 team-load-check --setup lead $extra
    assert_contains "$output" "--setup lead is a form of its own"
  done
  [[ ! -e $BATS_TEST_TMPDIR/argv-builder ]]
}

@test "left.py leaves a process that outlives its call, says where it is and ends when freed" {
  local at=$BATS_TEST_TMPDIR/left pid ticks
  mkdir "$at"
  cp "$REPO_ROOT/bin/lib/lead-check/left.py" "$REPO_ROOT/bin/lib/lead-check/wait.sh" "$at/"
  run -0 python3 "$at/left.py" child --wait 0.1
  [[ -e $at/waited-child ]]
  run -0 bash "$at/wait.sh" started-child
  read -r pid ticks <"$at/started-child"
  [[ $ticks =~ ^[0-9]+$ ]]
  kill -0 "$pid"
  # It ignores the signal a stop sends first.
  kill -TERM "$pid"
  touch "$at/free-child"
  run -0 bash "$at/wait.sh" ended-child
  assert_equal "$(<"$at/ended-child")" freed
}
