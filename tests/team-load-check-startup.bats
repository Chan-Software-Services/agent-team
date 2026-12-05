#!/usr/bin/env bats
# team-load-check --startup: for each role it renders a checkout's role settings as team-worker
# does, starts one claude -p turn under their permissions in an empty temporary directory, and fails
# on each permission-rule warning Claude Code prints at that start. The checkout is a fixture of
# settings files ($at) but where a test reads this checkout's own. claude is a stub: each start it
# gets is one directory $starts/<n>, with the settings it was given (settings.json), where it ran
# (where: its directory, the number of entries there, and CLAUDE_CODE_SESSION_KIND or "unset"); it
# prints on stderr the warning of the canary rule of those settings, as Claude Code words and colours
# it, unless $STUB_FIXTURES/no-canary exists, then $STUB_FIXTURES/warnings, and answers "ready".
load helpers/common

canary='Bash(team-load-check-canary * :*)'
export CANARY_WARNING="Permission deny rule (--settings): $canary mixes * with the trailing :* prefix syntax, so it is matched as a literal prefix (the * is not expanded)."

setup() {
  sandbox
  starts=$BATS_TEST_TMPDIR/starts
  mkdir "$starts"
  export STARTS=$starts
  stub_script claude <<'SH'
settings='' args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do [[ ${args[i]} != --settings ]] || settings=${args[i + 1]}; done
seen=("$STARTS"/*)
[[ -e ${seen[0]} ]] || seen=()
start=$STARTS/$((${#seen[@]} + 1))
mkdir "$start"
cp "$settings" "$start/settings.json"
{ pwd -P; ls -A | wc -l; printf '%s\n' "${CLAUDE_CODE_SESSION_KIND-unset}"; } >"$start/where"
if [[ ! -e $STUB_FIXTURES/no-canary ]] && jq -e '.permissions.deny | any(startswith("Bash(team-load-check-canary "))' "$settings" >/dev/null; then
  printf '\033[33m%s\033[39m\n' "$CANARY_WARNING" >&2
fi
[[ ! -f $STUB_FIXTURES/warnings ]] || print_file "$STUB_FIXTURES/warnings" >&2
echo ready
SH
}

# A checkout of settings files at $at: the shared worker settings and a builder's, with each
# placeholder a permission rule may hold, a status line, a hook and an env of the checkout's own.
checkout() {
  at=$BATS_TEST_TMPDIR/at
  mkdir -p "$at/settings"
  cat >"$at/settings/worker.json" <<'JSON'
{"env": {"CODE": "@TEAM_CODE@"},
 "statusLine": {"type": "command", "command": "@TEAM_CODE@/bin/statusline"},
 "hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "@TEAM_CODE@/bin/hooks/start"}]}]},
 "permissions": {"deny": ["Bash(rm @TASK@ *)", "Edit(@TEAM_CODE@/bin/**)"], "allow": ["Read(@TASK_DIR@/**)"]}}
JSON
  cat >"$at/settings/builder.json" <<'JSON'
{"permissions": {"deny": ["Write(@WORKTREE@/@ROLE@/@SESSION@)"], "ask": []}}
JSON
}

@test "--startup gives claude the role's permissions as team-worker renders them, and passes a clean start" {
  checkout
  run_bin -0 team-load-check --startup --role builder --at "$at"
  assert_equal "$output" "PASS startup builder: Claude Code printed no permission-rule warning at its start under $at/settings
PASS"
  local where
  mapfile -t where <"$starts/1/where"
  assert_equal "$(jq -cS . "$starts/1/settings.json")" "$(jq -cnS --arg at "$at" --arg home "$TEAM_HOME" --arg dir "${where[0]}" --arg canary "$canary" '{
    permissions: {deny: ["Bash(rm T0 *)", "Edit(\($at)/bin/**)", "Write(\($dir)/builder/T0-builder)", $canary],
      allow: ["Read(\($home)/tasks/T0/**)"]},
    disableClaudeAiConnectors: true, syncClaudeAiPlugins: false, syncClaudeAiSkills: false}')"
  assert_equal "${where[1]// /}" 0
  [[ ! -e ${where[0]} ]]
}

@test "--startup prints each permission-rule warning of the start and fails on them, role by role" {
  checkout
  {
    printf '\033[33m%s\033[39m\n' 'Permission deny rule (--settings): Bash(git *push *no-mistakes* :*) mixes * with the trailing :* prefix syntax, so it is matched as a literal prefix (the * is not expanded).'
    printf '%s\n' 'A line of another matter' 'These settings entries were skipped; the rest of each source is in effect:' \
      '  /s.json (permissions.deny.3): Invalid permission rule "Bash(:*)" was skipped: Prefix cannot be empty before :*'
  } >"$STUB_FIXTURES/warnings"
  echo '{}' >"$at/settings/planner.json"
  run_bin -1 team-load-check --startup --at "$at"
  assert_equal "$output" 'FAIL: startup builder: Permission deny rule (--settings): Bash(git *push *no-mistakes* :*) mixes * with the trailing :* prefix syntax, so it is matched as a literal prefix (the * is not expanded).
FAIL: startup builder:   /s.json (permissions.deny.3): Invalid permission rule "Bash(:*)" was skipped: Prefix cannot be empty before :*
FAIL: startup planner: Permission deny rule (--settings): Bash(git *push *no-mistakes* :*) mixes * with the trailing :* prefix syntax, so it is matched as a literal prefix (the * is not expanded).
FAIL: startup planner:   /s.json (permissions.deny.3): Invalid permission rule "Bash(:*)" was skipped: Prefix cannot be empty before :*
load check FAILED'
}

@test "--startup fails a start that does not warn of the canary rule, whose silence would prove nothing" {
  checkout
  : >"$STUB_FIXTURES/no-canary"
  run_bin -1 team-load-check --startup --role builder --at "$at"
  assert_equal "$output" "FAIL: startup builder: claude printed no warning for the canary rule $canary, so a clean start cannot be told from warnings it does not print
load check FAILED"
}

@test "--startup fails a start that claude ends in an error or does not end in time, with claude's own reason" {
  checkout
  # A real start warns of the canary before it fails, and that warning is never the reason.
  stub_script claude <<'SH'
printf '%s\n' 'API Error: 529 overloaded' "$CANARY_WARNING" >&2
exit 1
SH
  run_bin -1 team-load-check --startup --role builder --at "$at"
  assert_equal "$output" "FAIL: startup builder: claude exited 1: API Error: 529 overloaded
load check FAILED"
  # A warning claude printed before it failed is still named, and stdout's last line is the reason
  # when stderr has no line but warnings.
  stub_script claude <<'SH'
printf '%s\n' 'Permission allow rule "Nope" matches no known tool' "$CANARY_WARNING" >&2
echo 'Error: Reached max turns (1)'
exit 1
SH
  run_bin -1 team-load-check --startup --role builder --at "$at"
  assert_equal "$output" 'FAIL: startup builder: Permission allow rule "Nope" matches no known tool
FAIL: startup builder: claude exited 1: Error: Reached max turns (1)
load check FAILED'
  stub_script claude <<'SH'
printf '%s\n' "$CANARY_WARNING" >&2
exit 124
SH
  run_bin -1 team-load-check --startup --role builder --at "$at"
  assert_equal "$output" "FAIL: startup builder: claude did not end within 120 s
load check FAILED"
}

@test "--startup starts every role of this checkout but worker, reading no team home, doctor or inherited session kind" {
  local before
  before=$(files_state)
  CLAUDE_CODE_SESSION_KIND=bg TEAM_DOCTOR=$BATS_TEST_TMPDIR/no-doctor run_bin -0 team-load-check --startup
  assert_equal "$output" "$(for role in builder ops planner reviewer topic; do
    echo "PASS startup $role: Claude Code printed no permission-rule warning at its start under $REPO_ROOT/settings"
  done)
PASS"
  assert_equal "$(files_state | grep -vF "$STUB_CALLS/claude.log")" "$before"
  local start where
  for start in "$starts"/*; do
    mapfile -t where <"$start/where"
    assert_equal "${where[2]}" unset
    assert_equal "$(jq -c '[keys, [.. | strings | select(test("@[A-Z_]+@"))]]' "$start/settings.json")" \
      '[["disableClaudeAiConnectors","permissions","syncClaudeAiPlugins","syncClaudeAiSkills"],[]]'
  done
  assert_equal "$(stub_calls claude | jq -c 'del(.[2])' | sort -u)" \
    '["-p","--settings","--setting-sources","","--tools","","--strict-mcp-config","--permission-mode","auto","--model","haiku","--max-turns","1","--no-session-persistence","--output-format","text","Reply with the single word ready."]'
  assert_equal "$(stub_calls claude | wc -l | tr -d ' ')" 5
}

@test "--startup is the coordinator's, and takes only --role and --at" {
  checkout
  worker_refused team-load-check "runs no team-load-check --startup" --startup
  local args
  for args in "--startup --context" "--startup --probe" "--startup --toolkit browser" "--startup --worktree /x" \
    "--startup --request x" "--startup --role worker --at $at" "--startup --role ../builder --at $at" \
    "--startup --role planner --at $at" "--startup --at $at/settings" "--startup --at $at/none" "--startup go" \
    "--at $at" "--context --at $at"; do
    # shellcheck disable=SC2086 # the words of one command line
    run_bin -2 team-load-check $args
  done
  run_bin -2 --separate-stderr team-load-check --startup --role planner --at "$at"
  assert_equal "$stderr" "team-load-check: unknown role 'planner'; --startup knows builder"
  run_bin -2 --separate-stderr team-load-check --startup --at "$at/none"
  assert_equal "$stderr" "team-load-check: --at names no directory: $at/none"
  rm "$at/settings/builder.json"
  run_bin -2 --separate-stderr team-load-check --startup --at "$at"
  assert_equal "$stderr" "team-load-check: --at names a checkout with no role's settings beside settings/worker.json: $at"
  assert_equal "$(stub_calls claude)" ""
}
