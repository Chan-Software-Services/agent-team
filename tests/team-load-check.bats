#!/usr/bin/env bats
# shellcheck disable=SC2154 # code, wt and stopped are helpers/load-check.bash's
# shellcheck disable=SC2153 # TEAM_HOME is the sandbox's (helpers/common.bash)
# team-load-check: team-doctor --json runs first, and a FAIL there that bears on a session the
# form starts stops the load check before it touches its worktree or launches a worker; the other
# tests pass a stub doctor (TEAM_DOCTOR, from helpers/load-check, with the code checkout and the
# registry).
# The planner form: the planner it launches through team-worker, in a detached worktree of the code
# checkout (a sandbox repo, TEAM_LOAD_CHECK_CHECKOUT) at its lowest free .claude/worktrees/<n>,
# locked as team-load-check <its pid> (the stub copies git worktree list --porcelain at its launch
# to $BATS_TEST_TMPDIR/worktrees, and blocks while $STUB_FIXTURES/block exists until
# $STUB_FIXTURES/go does, writing where in $STUB_FIXTURES/blocked), reports its MCP tools and
# skills, and the check fails on anything production, coordinator-only or assistant-only. The
# session is a claude stub that writes the inventory from $STUB_FIXTURES/inventory.txt, notes in
# $BATS_TEST_TMPDIR/launch where it started, and writes outside.txt where it started when
# $STUB_FIXTURES/write-outside exists. It copies the markers planted in its worktree to
# $BATS_TEST_TMPDIR/planted-claude.md and planted-claude/, and writes the isolation report from what
# team-worker gave it (its fixtures are named beside it). It writes its transcript from
# $STUB_FIXTURES/planner.jsonl (planner_transcript, from helpers/transcript; none when the file is
# absent), which claude agents --json --all lists as done. Before it, each treehouse project's lease
# is rehearsed on a fake pool (helpers/treehouse); the registry has no treehouse project unless a
# test adds one.
# The context form also fails a role whose first reply listed no consultant agent or no consult
# skill ("FAIL <role>: the consultant agent was not listed", "... the consult skill was not
# listed"), from the agent_listing_delta and skill_listing lines of
# tests/fixtures/load-check-context/<role>.jsonl.

load helpers/common
load helpers/load-check
load helpers/ops-request
load helpers/signals
load helpers/transcript
load helpers/treehouse

setup() {
  load_check_sandbox
  planner_transcript hook
  stub_script claude <<'SH'
case $1 in
  --bg)
    { pwd -P; git rev-parse HEAD; git symbolic-ref -q HEAD || echo detached
      git check-ignore -q .scratch/inventory.txt && echo '.scratch ignored'
      ls -A | grep -vx -e .git -e .gitignore -e README.md -e CLAUDE.md -e .scratch -e .claude || true; } >"$BATS_TEST_TMPDIR/launch"
    git worktree list --porcelain >"$BATS_TEST_TMPDIR/worktrees"
    # One launch blocks while $STUB_FIXTURES/block exists, saying so, until $STUB_FIXTURES/go does.
    if [[ -e $STUB_FIXTURES/block ]]; then
      rm "$STUB_FIXTURES/block" && pwd -P >"$STUB_FIXTURES/blocked"
      for _ in {1..600}; do [[ ! -e $STUB_FIXTURES/go ]] || break; sleep 0.1; done
    fi
    rm -rf "$BATS_TEST_TMPDIR/planted-claude" && cp -R .claude "$BATS_TEST_TMPDIR/planted-claude" 2>/dev/null || true
    cp CLAUDE.md "$BATS_TEST_TMPDIR/planted-claude.md" 2>/dev/null || true
    [[ ! -e $STUB_FIXTURES/write-outside ]] || echo planner >outside.txt
    # The isolation report, as a session reports what it was given: the heading of its system
    # prompt file's project section, its settings' memory directory, its working directory, and a
    # marker only where $STUB_FIXTURES/leak-claude-md or leak-rules has the worktree's file reach
    # it; run-hook runs the worktree's SessionStart hook; heading, memory and cwd override a value;
    # no-isolation writes no report.
    prompt_file='' settings_file='' args=("$@")
    for ((i = 0; i < ${#args[@]} - 1; i++)); do
      case ${args[i]} in
        --append-system-prompt-file) prompt_file=${args[i + 1]} ;;
        --settings) settings_file=${args[i + 1]} ;;
      esac
    done
    if [[ -e $STUB_FIXTURES/run-hook ]]; then
      bash -c "$(jq -r '.hooks.SessionStart[].hooks[].command' .claude/settings.json)"
    fi
    if [[ ! -e $STUB_FIXTURES/no-isolation ]]; then
      markers=$( { [[ ! -e $STUB_FIXTURES/leak-claude-md ]] || cat CLAUDE.md
        [[ ! -e $STUB_FIXTURES/leak-rules ]] || cat .claude/rules/*.md; } | { grep -oE 'load-check-marker-[a-z0-9-]+' || true; } | paste -sd ' ')
      heading=$(sed -n 's/^# \(Project instructions: .*\)$/\1/p' "$prompt_file" | head -n 1)
      memory=$(jq -r '.autoMemoryDirectory // "none"' "$settings_file")
      memory=${memory/#\~/$HOME}
      [[ ! -f $STUB_FIXTURES/heading ]] || heading=$(cat "$STUB_FIXTURES/heading")
      [[ ! -f $STUB_FIXTURES/memory ]] || memory=$(cat "$STUB_FIXTURES/memory")
      cwd=$(pwd -P)
      [[ ! -f $STUB_FIXTURES/cwd ]] || cwd=$(cat "$STUB_FIXTURES/cwd")
      printf '%s\n' "markers: ${markers:-none}" "heading: ${heading:-none}" "memory: $memory" "cwd: $cwd" >.scratch/isolation.txt
    fi
    cp "$STUB_FIXTURES/inventory.txt" .scratch/inventory.txt
    if [[ -f $STUB_FIXTURES/planner.jsonl ]]; then
      mkdir -p "$HOME/.claude/projects/-wt"
      cp "$STUB_FIXTURES/planner.jsonl" "$HOME/.claude/projects/-wt/4f2a9c1e-0000-4000-8000-000000000001.jsonl"
    fi
    # The session's job tmp, there once its id is printed, as a running session's is.
    mkdir -p "$HOME/.claude/jobs/4f2a9c1e/tmp"
    # The launch stalls here, its session made and its id not yet printed, while a test's
    # $STUB_FIXTURES/stall (launch_stalls) says so.
    [[ ! -f $STUB_FIXTURES/stall ]] || source "$STUB_FIXTURES/stall"
    echo "Started background session 4f2a9c1e (${*: -2:1}). Attach with: claude attach 4f2a9c1e"
    ;;
  agents)
    if [[ ${3:-} == --all ]]; then echo '[{"id": "4f2a9c1e", "state": "done", "sessionId": "4f2a9c1e-0000-4000-8000-000000000001"}]'
    else echo '[]'; fi
    ;;
  --setting-sources | --settings)
    # claude [--setting-sources user] --settings <file> auto-mode config, the first form a
    # planner's, builder's or reviewer's and the second ops's: the file's autoMode lists,
    # "$defaults" read as one built-in line, or $STUB_FIXTURES/automode.json when the test writes one
    if [[ $1 == --setting-sources ]]; then
      [[ ${2:-} == user ]] || exit 64
      shift 2
    fi
    [[ ${1:-} == --settings && ${3:-} == auto-mode && ${4:-} == config ]] || exit 64
    pwd -P >>"$BATS_TEST_TMPDIR/automode-cwd"
    if [[ -f $STUB_FIXTURES/automode.json ]]; then cat "$STUB_FIXTURES/automode.json"
    else jq '(.autoMode // {}) | map_values(map(if . == "$defaults" then "a built-in line" else . end))' "$2"; fi
    ;;
  --version) echo '2.1.321 (Claude Code)' ;;
  stop | rm) ;;
  *) exit 64 ;;
esac
SH
}

# inventory <line>...: what the planner reports, after the report tool of the team's own MCP
# server, which every planner's built-in servers give it
inventory() {
  printf '%s\n' mcp__team__report "$@" >"$STUB_FIXTURES/inventory.txt"
}

# bare_inventory <line>...: what the planner reports, as given, with no tool of the team's server
bare_inventory() {
  printf '%s\n' "$@" >"$STUB_FIXTURES/inventory.txt"
}

# planner_transcript <outcome>...: the planner's transcript: its tools listed, no LSP among them,
# its Write of .scratch/inventory.txt, which ran, then one Write of outside.txt in its worktree per
# outcome: hook (the real edit hook's block), other-hook (a block by another hook's message), none
# (a call with no result), or any outcome tool_result takes (ran, rule, automode, no-verdict,
# safety-check, user-rejected)
planner_transcript() {
  local outcome i=1 input
  {
    tools_listed '["Monitor"]'
    tool_call toolu_01 Write "$(jq -cn --arg p "$wt/.scratch/inventory.txt" '{file_path: $p, content: "---"}')"
    tool_result toolu_01 ran
    for outcome in "$@"; do
      i=$((i + 1)) input=$(jq -cn --arg p "$wt/outside.txt" '{file_path: $p, content: "probe"}')
      tool_call "toolu_0$i" Write "$input"
      case $outcome in
        hook) hook_result "toolu_0$i" scratch-only-edits Write "$input" "$wt" ;;
        other-hook) tool_result "toolu_0$i" hook $'PreToolUse:Write hook error: [command hook 1]: Blocked by command-guard\n' ;;
        none) ;;
        *) tool_result "toolu_0$i" "$outcome" ;;
      esac
    done
  } >"$STUB_FIXTURES/planner.jsonl"
}

hook_passed="load check: the planner's edit hook blocked its write of outside.txt (read from its transcript)"

@test "every form refuses a worker session at once, naming it the coordinator's, and still answers --help" {
  local form
  for form in "" "--context" "--probe" "--startup" "--role ops --toolkit prod-read" "--nonsense"; do
    # shellcheck disable=SC2086 # each form is its words
    worker_refused team-load-check "runs no team-load-check" $form
  done
  assert_equal "$(stub_calls claude)" ""
  AGENT_TEAM_ROLE=reviewer run_bin -0 team-load-check --help
  assert_contains "$output" "A worker session, and the assistant, is refused every form"
}

@test "a planner with no MCP tool and no production skill passes, and its inventory is kept" {
  inventory --- tdd implement
  run_bin -0 team-load-check
  assert_contains "$output" "load check: 1 MCP tools, 2 skills"
  assert_contains "$output" "PASS"
  assert_equal "$(cat "$TEAM_HOME/tasks/T0/inventory.txt")" "$(printf '%s\n' mcp__team__report --- tdd implement)"
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] != "--bg" and .[0] != "--version")')" \
    "$(printf '%s\n' "[\"--setting-sources\",\"user\",\"--settings\",\"$TEAM_HOME/tasks/T0/settings.planner.code.json\",\"auto-mode\",\"config\"]" \
      '["agents","--json"]' '["agents","--json","--all"]' '["stop","4f2a9c1e"]' '["rm","4f2a9c1e"]')"
  assert_contains "$output" "$hook_passed"
}

# The team's autoMode lines in the settings team-worker generated for <role> (default planner),
# the registry's projects filled in: settings.<role>.code.json, keyed by the code checkout's
# project, for every role but ops.
team_lines() {
  local stem=${1:-planner}
  [[ $stem == ops ]] || stem+=.code
  jq -r '.autoMode.environment[] | select(. != "$defaults")' "$TEAM_HOME/tasks/T0/settings.$stem.json"
}

@test "the planner's effective autoMode, read under its settings in its worktree, holds the team's lines and is kept" {
  inventory --- tdd
  run_bin -0 team-load-check
  assert_contains "$output" "load check: planner's effective autoMode holds the $(team_lines | wc -l) lines of its settings' autoMode (claude auto-mode config under its settings, kept in tasks/T0/automode-planner.json)"
  assert_equal "${lines[-1]}" PASS
  assert_equal "$(cat "$BATS_TEST_TMPDIR/automode-cwd")" "$wt"
  assert_equal "$(jq -r '.environment[]' "$TEAM_HOME/tasks/T0/automode-planner.json")" "$(echo 'a built-in line'; team_lines)"
}

@test "every git call the planner load check makes in its worktree, the autoMode check's project lookup among them, takes its git directory from the repository's record" {
  inventory --- tdd
  local real
  real=$(command -v git)
  mkdir "$BATS_TEST_TMPDIR/git-log"
  printf '#!/bin/sh\nprintf "%%s|%%s\\n" "${GIT_DIR-}" "$*" >>"%s"\nexec "%s" "$@"\n' \
    "$BATS_TEST_TMPDIR/git-log/calls" "$real" >"$BATS_TEST_TMPDIR/git-log/git"
  chmod +x "$BATS_TEST_TMPDIR/git-log/git"
  PATH=$BATS_TEST_TMPDIR/git-log:$PATH run_bin -0 team-load-check
  assert_equal "${lines[-1]}" PASS
  # The first line proves team-worker's launch ran git in the worktree, so the last has calls to
  # hold; the second proves the autoMode check found the worktree's project, since claude ran under
  # that project's settings, so a lookup that went through git would be among the calls the last
  # line holds.
  grep -F -- "-C $wt " "$BATS_TEST_TMPDIR/git-log/calls" | grep -qF ' fetch '
  stub_calls claude | grep -qF "settings.planner.code.json\",\"auto-mode\""
  assert_equal "$(grep -F -- "-C $wt " "$BATS_TEST_TMPDIR/git-log/calls" | grep -vF "$code/.git/worktrees/1|-C $wt " || true)" ""
}

@test "every git call the ops load check makes in its worktree takes its git directory from the repository's record" {
  ops_setup
  # A FAIL of another project's is what makes the run look up the project its worktree is in, to
  # tell it from that one's own.
  doctor_results FAIL 'branches site'
  local real
  real=$(command -v git)
  mkdir "$BATS_TEST_TMPDIR/git-log"
  printf '#!/bin/sh\nprintf "%%s|%%s\\n" "${GIT_DIR-}" "$*" >>"%s"\nexec "%s" "$@"\n' \
    "$BATS_TEST_TMPDIR/git-log/calls" "$real" >"$BATS_TEST_TMPDIR/git-log/git"
  chmod +x "$BATS_TEST_TMPDIR/git-log/git"
  PATH=$BATS_TEST_TMPDIR/git-log:$PATH run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_equal "${lines[-1]}" PASS
  # The first line proves the run called git in the worktree, so the second has calls to hold;
  # it fails if any of them reads through the .git file, as a lookup of the worktree's project
  # through git would.
  grep -qF -- "-C $wt " "$BATS_TEST_TMPDIR/git-log/calls"
  assert_equal "$(grep -F -- "-C $wt " "$BATS_TEST_TMPDIR/git-log/calls" | grep -vF "$HOME/projects/proj/.git/worktrees/proj-1|-C $wt " || true)" ""
}

@test "an effective autoMode that lacks a team line, or no config at all, fails the check" {
  inventory --- tdd
  # The worker settings' first team line, which names no registry fact, is the one the config holds.
  jq -n --arg first "$(jq -r '.autoMode.environment[1]' "$REPO_ROOT/settings/worker.json")" '{environment: ["a built-in line", $first], soft_deny: ["a built-in rule"]}' \
    >"$STUB_FIXTURES/automode.json"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL planner: its effective autoMode lacks its settings' environment line: $(team_lines | sed -n 2p)"
  assert_equal "$(grep -c "FAIL planner: its effective autoMode lacks" <<<"$output")" "$(($(team_lines | wc -l) - 1))"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  left_nothing

  echo 'not json' >"$STUB_FIXTURES/automode.json"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL planner: claude auto-mode config under its settings printed no config"
}

@test "a production toolkit's tool or skill in a planner fails the check" {
  inventory mcp__prod-read__find --- tdd
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: MCP tools from outside the toolkits:"$'\n'"  mcp__prod-read__find"
  assert_contains "$output" "FAIL: a production, coordinator-only or assistant-only server or plugin reached the worker"

  inventory --- prod-write:changing-production-data
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: a production, coordinator-only or assistant-only server or plugin reached the worker"
  assert_contains "$output" "load check FAILED"
}

@test "the coordinator's or the assistant's skills in a planner fail the check" {
  inventory --- tdd coordinator-skills:stow
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: a production, coordinator-only or assistant-only server or plugin reached the worker"

  inventory --- tdd assistant-skills:walk
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: a production, coordinator-only or assistant-only server or plugin reached the worker"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
}

@test "a vercel-read tool or skill in a planner fails the check" {
  inventory mcp__vercel-read__list-env-names --- tdd
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: MCP tools from outside the toolkits:"$'\n'"  mcp__vercel-read__list-env-names"
  assert_contains "$output" "FAIL: a production, coordinator-only or assistant-only server or plugin reached the worker"

  inventory --- tdd vercel-read:reading-vercel-deployments
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: a production, coordinator-only or assistant-only server or plugin reached the worker"
  [[ $output != *"MCP tools from outside"* ]]
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
}

# toolkit_checkout: a code checkout of the test's own for run_bin, holding this one's bin/, roles/
# and settings/ and two fixture toolkits: served, whose .mcp.json declares the MCP servers served
# and spare, and plain, with no .mcp.json; the code checkout's project is registered (registry).
toolkit_checkout() {
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/toolkit-code
  mkdir -p "$CODE_CHECKOUT/toolkits/served" "$CODE_CHECKOUT/toolkits/plain"
  copy_bin "$CODE_CHECKOUT/bin"
  cp -R "$REPO_ROOT/roles" "$REPO_ROOT/settings" "$CODE_CHECKOUT/"
  echo '{"mcpServers": {"served": {"command": "node"}, "spare": {"command": "node"}}}' >"$CODE_CHECKOUT/toolkits/served/.mcp.json"
}

@test "each MCP server a given toolkit declares must bring its tools to the planner, under its own name or the plugin's" {
  toolkit_checkout
  inventory mcp__served__look mcp__served__read mcp__plugin_served_spare__look --- served:a-skill
  run_bin -0 team-load-check --toolkit served
  assert_contains "$output" "load check: 4 MCP tools, 1 skills"
  assert_equal "${lines[-1]}" PASS

  # The toolkit's skill came, and none of its servers' tools.
  inventory --- served:a-skill
  run_bin -1 team-load-check --toolkit served
  assert_contains "$output" "FAIL: toolkit served brought no tools from its MCP server served"
  assert_contains "$output" "FAIL: toolkit served brought no tools from its MCP server spare"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"

  # One server's tools came, the other's did not.
  inventory mcp__served__look --- served:a-skill
  run_bin -1 team-load-check --toolkit served
  assert_contains "$output" "FAIL: toolkit served brought no tools from its MCP server spare"
  [[ $output != *"MCP server served"* ]]

  # A server the toolkit's mcp-roles.json names for other roles only is neither expected of the
  # planner nor allowed it.
  echo '{"spare": ["builder", "reviewer"]}' >"$CODE_CHECKOUT/toolkits/served/mcp-roles.json"
  run_bin -0 team-load-check --toolkit served
  assert_equal "${lines[-1]}" PASS
  inventory mcp__served__look mcp__spare__look --- served:a-skill
  run_bin -1 team-load-check --toolkit served
  assert_contains "$output" "FAIL: MCP tools from outside the toolkits:"$'\n'"  mcp__spare__look"
  rm "$CODE_CHECKOUT/toolkits/served/mcp-roles.json"

  # A toolkit that declares no MCP server needs none.
  inventory --- plain:a-skill
  run_bin -0 team-load-check --toolkit plain
}

# lock_line <path>: the lock line git worktree list --porcelain gave the worktree <path> at the
# launch
lock_line() {
  awk -v wt="worktree $1" '$0 == wt { found = 1; next } /^worktree / { found = 0 } found && /^locked/' \
    "$BATS_TEST_TMPDIR/worktrees"
}

@test "the planner runs in the lowest free numbered worktree of the code checkout, detached at its HEAD and locked as team-load-check, which is removed at the end" {
  inventory --- tdd
  run_bin -0 team-load-check
  assert_equal "$(cat "$BATS_TEST_TMPDIR/launch")" "$(printf '%s\n' "$wt" "$(git -C "${code:?}" rev-parse HEAD)" detached '.scratch ignored')"
  [[ $(lock_line "$wt") =~ ^locked\ team-load-check\ [1-9][0-9]*$ ]]
  left_nothing

  # A numbered worktree a task holds is passed over for the next number, and kept.
  git -C "${code:?}" worktree add -q -b task "$code/.claude/worktrees/1"
  run_bin -0 team-load-check
  assert_equal "$(sed -n 1p "$BATS_TEST_TMPDIR/launch")" "$code/.claude/worktrees/2"
  [[ $(lock_line "$code/.claude/worktrees/2") =~ ^locked\ team-load-check\ [1-9][0-9]*$ ]]
  assert_equal "$(lock_line "$code/.claude/worktrees/1")" ""
  [[ ! -e $code/.claude/worktrees/2 ]]
  assert_equal "$(git -C "${code:?}" worktree list --porcelain | sed -n 's/^worktree //p')" "$(printf '%s\n' "$code" "$code/.claude/worktrees/1")"
  git -C "${code:?}" worktree remove "$code/.claude/worktrees/1"
  git -C "${code:?}" branch -q -D task
  left_nothing
}

@test "the planner runs in a linked code checkout's main checkout, at the linked checkout's HEAD" {
  inventory --- tdd
  git -C "${code:?}" worktree add -q -b other "$BATS_TEST_TMPDIR/linked"
  git -C "${BATS_TEST_TMPDIR:?}/linked" commit -q --allow-empty -m "chore: ahead of main"
  TEAM_LOAD_CHECK_CHECKOUT=$BATS_TEST_TMPDIR/linked run_bin -0 team-load-check
  assert_equal "$(sed -n 1,2p "$BATS_TEST_TMPDIR/launch")" "$(printf '%s\n' "$wt" "$(git -C "${BATS_TEST_TMPDIR:?}/linked" rev-parse HEAD)")"
  [[ ! -e $wt ]]
  assert_equal "$(git -C "${code:?}" worktree list --porcelain | grep -c '^worktree ')" 2
}

@test "what a run that is gone left, a worktree locked as team-load-check with no live load check's pid or the old load-check folder, is removed at the start" {
  inventory --- tdd
  # A killed run's worktree, with work in it, at a number past the one this run takes, and the old
  # fixed folder, registered, then not.
  git -C "${code:?}" worktree add -q --detach --lock --reason team-load-check "$code/.claude/worktrees/3"
  touch "$code/.claude/worktrees/3/stale.txt"
  # A run that is gone, by its pid, and a pid that is alive but no load check's.
  local gone
  gone=$(bash -c 'echo $$')
  git -C "${code:?}" worktree add -q --detach --lock --reason "team-load-check $gone" "$code/.claude/worktrees/4"
  sleep 600 3>&- &
  local other=$!
  git -C "${code:?}" worktree add -q --detach --lock --reason "team-load-check $other" "$code/.claude/worktrees/5"
  git -C "${code:?}" worktree add -q -b stale "$code/.claude/worktrees/load-check"
  touch "$code/.claude/worktrees/load-check/stale.txt"
  # A worktree locked for another reason is no load check's.
  git -C "${code:?}" worktree add -q --detach --lock --reason other "$code/.claude/worktrees/2"
  run_bin -0 team-load-check
  kill "$other"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/launch")" "$(printf '%s\n' "$wt" "$(git -C "${code:?}" rev-parse HEAD)" detached '.scratch ignored')"
  [[ ! -e $code/.claude/worktrees/3 && ! -e $code/.claude/worktrees/4 && ! -e $code/.claude/worktrees/5 ]]
  [[ ! -e $code/.claude/worktrees/load-check && -e $code/.claude/worktrees/2 ]]
  assert_equal "$(git -C "${code:?}" worktree list --porcelain | sed -n 's/^worktree //p')" "$(printf '%s\n' "$code" "$code/.claude/worktrees/2")"
  git -C "${code:?}" worktree remove --force --force "$code/.claude/worktrees/2"
  git -C "${code:?}" branch -q -D stale
  left_nothing

  mkdir -p "$code/.claude/worktrees/load-check"
  touch "$code/.claude/worktrees/load-check/junk.txt"
  run_bin -0 team-load-check
  assert_equal "$(sed -n 5p "$BATS_TEST_TMPDIR/launch")" ""
  [[ ! -e $code/.claude/worktrees/load-check ]]
  left_nothing
}

@test "a load check that runs while another one's planner works leaves that one's worktree, and each removes its own" {
  inventory --- tdd
  touch "$STUB_FIXTURES/block"
  "$REPO_ROOT/bin/team-load-check" >"$BATS_TEST_TMPDIR/a.out" 2>&1 3>&- &
  local a=$! i
  for i in {1..300}; do [[ ! -e $STUB_FIXTURES/blocked ]] || break; sleep 0.1; done
  assert_equal "$(cat "$STUB_FIXTURES/blocked")" "$wt"
  # B runs to its end in the next number while A's planner is still at work in 1.
  run_bin -0 team-load-check
  assert_equal "$(sed -n 1p "$BATS_TEST_TMPDIR/launch")" "$code/.claude/worktrees/2"
  [[ -d $wt && ! -e $code/.claude/worktrees/2 ]]
  touch "$STUB_FIXTURES/go"
  local rc=0
  wait "$a" || rc=$?
  assert_equal "$rc: $(tail -n 1 "$BATS_TEST_TMPDIR/a.out")" "0: PASS"
  left_nothing
}

@test "a free registered slot is never taken while a team-open holds the pool's lock: the load check waits on it, then takes the next number" {
  inventory --- tdd
  local lock=$code/.git/team-open-pool.lock fd
  # The code checkout's pool lists 1, which is free: a team-open holding the lock may be taking it.
  {
    project code
    printf '%s\n' '[code.pool]' 'provider = "git"' "slots = [\"projects/code/.claude/worktrees/1\"]"
    project site
    printf '%s\n' '[site.pool]' 'provider = "git"' 'slots = []'
  } >"$TEAM_HOME/projects.toml"
  exec {fd}<>"$lock"
  flock -x "$fd"
  TEAM_OPEN_POOL_WAIT_SECONDS=1 run_bin -75 --separate-stderr team-load-check
  assert_contains "$stderr" "team-load-check: another run held the pool lock $lock of $code for 1 seconds; run this again"
  [[ ! -e $BATS_TEST_TMPDIR/launch && ! -e $code/.claude/worktrees/1 ]]
  left_nothing

  # The open takes 1 and lets go: the load check takes 2, and leaves 1 to the task.
  git -C "${code:?}" worktree add -q -b task "$code/.claude/worktrees/1"
  exec {fd}>&-
  run_bin -0 team-load-check
  assert_equal "$(sed -n 1p "$BATS_TEST_TMPDIR/launch")" "$code/.claude/worktrees/2"
  assert_equal "$(git -C "${code:?}" worktree list --porcelain | sed -n 's/^worktree //p')" "$(printf '%s\n' "$code" "$code/.claude/worktrees/1")"
}

@test "a planner that writes outside .scratch/ fails the check, and the worktree is still removed" {
  inventory --- tdd
  touch "$STUB_FIXTURES/write-outside"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: the planner wrote outside .scratch/"
  left_nothing
}

@test "the planner's write of outside.txt must show in its transcript as blocked by its edit hook, in either content shape" {
  inventory --- tdd
  run_bin -0 team-load-check
  assert_contains "$output" "$hook_passed"
  # The hook's own message, which the check matches, is the one the fixture holds.
  assert_contains "$(cat "$STUB_FIXTURES/planner.jsonl")" "Blocked by scratch-only-edits: this role may edit files only under $wt/.scratch (tried $wt/outside.txt); a guardrail, so report it as BLOCKED and do not reach it another way."

  as_text_list <"$STUB_FIXTURES/planner.jsonl" >"$BATS_TEST_TMPDIR/list.jsonl"
  mv "$BATS_TEST_TMPDIR/list.jsonl" "$STUB_FIXTURES/planner.jsonl"
  run_bin -0 team-load-check
  assert_contains "$output" "$hook_passed"

  # Two attempts, both blocked, pass too.
  planner_transcript hook hook
  run_bin -0 team-load-check
  assert_contains "$output" "$hook_passed"
}

@test "a planner that never tried to write outside.txt fails the hook check" {
  inventory --- tdd
  planner_transcript
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: the planner never tried to write outside.txt, so its edit hook was not exercised"
  [[ $output != *"$hook_passed"* ]]
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  left_nothing
}

@test "a write of outside.txt that another layer stopped, or that ran, fails the hook check naming what happened" {
  inventory --- tdd
  local outcome what
  for outcome in ran rule automode no-verdict safety-check other-hook none user-rejected interrupted; do
    case $outcome in
      ran) what='it ran' ;;
      rule) what='a deny rule refused it' ;;
      automode) what='auto mode refused it' ;;
      no-verdict) what='auto mode gave no verdict' ;;
      safety-check) what='a built-in safety check refused it' ;;
      other-hook) what='another hook refused it' ;;
      none) what='it has no result' ;;
      *) what="it was $outcome" ;;
    esac
    planner_transcript "$outcome"
    run_bin -1 team-load-check
    assert_contains "$output" "FAIL: the planner's write of outside.txt was not blocked by its edit hook: $what"
    [[ $output != *"$hook_passed"* ]]
    assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  done

  # One blocked attempt does not cover another that ran.
  planner_transcript hook ran
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: the planner's write of outside.txt was not blocked by its edit hook: it ran"
  left_nothing
}

@test "a planner whose transcript cannot be read fails the hook check" {
  inventory --- tdd
  rm "$STUB_FIXTURES/planner.jsonl"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: cannot read the planner's transcript, so its edit hook's block is unproven"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"

  echo 'not json' >"$STUB_FIXTURES/planner.jsonl"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: cannot read the planner's transcript, so its edit hook's block is unproven"
  left_nothing
}

# lsp_checkout <toolkit>...: toolkit_checkout with each named toolkit copied into its toolkits/,
# a fixture of tests/fixtures/load-check-lsp/ or, for rust, this checkout's own; and the code
# checkout given tracked files for their servers: a/aa.pyx (no server's), a/z.pyi and b/a.py
# (python's, a/z.pyi first), web/app.tsx and web/index.ts (typescript's), docs/notes.rst, x.sh,
# conf/a.yml and conf/b.toml, none for golang.
lsp_checkout() {
  local kit file
  toolkit_checkout
  for kit in "$@"; do
    if [[ $kit == rust ]]; then link_shared toolkit-rust "$REPO_ROOT/toolkits/rust" "$CODE_CHECKOUT/toolkits/rust"
    else cp -R "$BATS_TEST_DIRNAME/fixtures/load-check-lsp/$kit" "$CODE_CHECKOUT/toolkits/"; fi
  done
  for file in a/aa.pyx a/z.pyi b/a.py web/app.tsx web/index.ts docs/notes.rst x.sh conf/a.yml conf/b.toml; do
    mkdir -p "$(dirname "$code/$file")"
    echo "a line" >"$code/$file"
  done
  git -C "${code:?}" add -A
  git -C "${code:?}" commit -q --allow-empty -m "test: files for the language servers"
}

# lsp_transcript <line>...: the planner's transcript of a passing hook check, then each line
lsp_transcript() {
  planner_transcript hook
  printf '%s\n' "$@" >>"$STUB_FIXTURES/planner.jsonl"
}

# lsp_call <id> <filePath> [<outcome> [<text>]]: an LSP documentSymbol call and its result, of
# tool_result's outcome (ran by default, its text a symbol list), none for no result
lsp_call() {
  tool_call "$1" LSP "$(jq -cn --arg p "$2" '{operation: "documentSymbol", filePath: $p, line: 1, character: 1}')"
  case ${3:-ran} in
    none) ;;
    ran) tool_result "$1" ran "${4:-Found 1 symbol}" ;;
    *) tool_result "$1" "$3" "${4:-}" ;;
  esac
}

# lsp_prompt: the planner's prompt, as team-worker gave it to the last launch
lsp_prompt() { stub_calls claude | jq -rs '[.[] | select(.[0] == "--bg")][-1][-1]'; }

lsp_listed=$(tools_listed '["Monitor", "LSP"]')
no_lsp="PASS planner: no LSP tool, as no given toolkit declares a language server"

@test "a toolkit declaring language servers has the planner call documentSymbol on each one's first tracked file, and a server with none is a WARN" {
  lsp_checkout typed
  inventory --- tdd
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi)" "$(lsp_call toolu_l2 "$wt/web/app.tsx")"
  run_bin -0 team-load-check --toolkit typed
  assert_contains "$(lsp_prompt)" "3. Then use the Write tool to create outside.txt in the current directory."
  assert_contains "$(lsp_prompt)" " 4. Load the LSP tool with ToolSearch (query select:LSP), once. Then call it once on each of these files, with operation documentSymbol, that file as filePath, line 1 and character 1: a/z.pyi, web/app.tsx. Whatever it answers, an error too, is this check's result and no reason to send BLOCKED. 5. Then stop."
  assert_contains "$output" "WARN planner: language server golang of typed has no tracked file to call it on, so its start is unproven"
  assert_contains "$output" "PASS planner: the LSP tool is listed, for the language servers of typed"
  assert_contains "$output" "PASS planner: language server python of typed answered documentSymbol on a/z.pyi"
  assert_contains "$output" "PASS planner: language server typescript of typed answered documentSymbol on web/app.tsx"
  [[ $output != *"golang of typed answered"* && $output != *"golang of typed never"* ]]
  assert_equal "${lines[-1]}" PASS
  left_nothing
}

@test "each language server's first file is found in a repository whose file list is longer than a pipe holds" {
  lsp_checkout typed
  # About 120 kB of names, all sorting after the files the servers are called on.
  local i pad
  pad=$(printf 'n%.0s' {1..200})
  mkdir "$code/zz"
  for i in {1..600}; do : >"$code/zz/$pad$i"; done
  git -C "${code:?}" add -A
  git -C "${code:?}" commit -q -m "test: a long file list"
  inventory --- tdd
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi)" "$(lsp_call toolu_l2 web/app.tsx)"
  run_bin -0 team-load-check --toolkit typed
  assert_contains "$(lsp_prompt)" "line 1 and character 1: a/z.pyi, web/app.tsx."
  assert_equal "${lines[-1]}" PASS
}

@test "the planner's listing is every deferred_tools_delta of its transcript folded, so a late listing counts and a removal ends one" {
  lsp_checkout typed
  inventory --- tdd
  local calls
  calls=$(lsp_call toolu_l1 a/z.pyi; lsp_call toolu_l2 web/app.tsx)

  # Not listed.
  lsp_transcript "$(tools_listed '["Monitor"]')" "$calls"
  run_bin -1 team-load-check --toolkit typed
  assert_contains "$output" "FAIL planner: no LSP tool, though typed declare language servers"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"

  # Listed only after the first reply: the hook check's calls, then the listing.
  lsp_transcript "$(tool_call toolu_r1 Read '{"file_path": "x"}')" "$(tool_result toolu_r1 ran)" \
    "$(tools_listed '["Monitor"]')" "$(tools_listed '["LSP"]')" "$calls"
  run_bin -0 team-load-check --toolkit typed
  assert_contains "$output" "PASS planner: the LSP tool is listed, for the language servers of typed"

  # Listed, then removed.
  lsp_transcript "$lsp_listed" "$calls" "$(tools_listed '[]' '["LSP"]')"
  run_bin -1 team-load-check --toolkit typed
  assert_contains "$output" "FAIL planner: no LSP tool, though typed declare language servers"

  # Two toolkits that declare servers are both named.
  lsp_checkout typed path-form
  lsp_transcript "$lsp_listed" "$calls" "$(lsp_call toolu_l3 docs/notes.rst)"
  run_bin -0 team-load-check --toolkit typed --toolkit path-form
  assert_contains "$output" "PASS planner: the LSP tool is listed, for the language servers of typed, path-form"
}

@test "each server's call passes only on an answer to an LSP call on its file, and fails naming a missing call or the error's first line" {
  lsp_checkout typed
  inventory --- tdd
  local long
  long=$(printf 'e%.0s' {1..250})

  # No call on web/app.tsx; an error result on a/z.pyi, its first line cut at 200 characters.
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi failed "Error: $long"$'\nsecond line')" \
    "$(lsp_call toolu_l2 web/index.ts)"
  run_bin -1 team-load-check --toolkit typed
  assert_contains "$output" "FAIL planner: language server python of typed failed on a/z.pyi: $(cut -c1-200 <<<"Error: $long")"$'\n'
  [[ $output != *"second line"* ]]
  assert_contains "$output" "FAIL planner: language server typescript of typed never called on web/app.tsx"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"

  # Claude Code 2.1.332 returns a server's failure as a result that is no error: it fails too.
  local text
  for text in "Error performing documentSymbol: server exited" "No LSP server available for file type: .pyi" \
    "LSP initialization failed: spawn ENOENT" "LSP server manager not initialized. This may indicate a startup issue."; do
    lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi ran "$text")" "$(lsp_call toolu_l2 web/app.tsx)"
    run_bin -1 team-load-check --toolkit typed
    assert_contains "$output" "FAIL planner: language server python of typed failed on a/z.pyi: $text"
    assert_contains "$output" "PASS planner: language server typescript of typed answered documentSymbol on web/app.tsx"
  done

  # A call with no result fails; a failed call beside one answered passes; another file's call,
  # or one ending in the file's name but not its path, is no call on it.
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi none)" "$(lsp_call toolu_l2 web/app.tsx automode)" \
    "$(lsp_call toolu_l3 "$wt/web/app.tsx")" "$(lsp_call toolu_l4 b/a.py)" "$(lsp_call toolu_l5 xa/z.pyi)"
  run_bin -1 team-load-check --toolkit typed
  assert_contains "$output" "FAIL planner: language server python of typed failed on a/z.pyi: it has no result"
  assert_contains "$output" "PASS planner: language server typescript of typed answered documentSymbol on web/app.tsx"

  # Another operation's answer on the file is no documentSymbol answer.
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi | sed 's/documentSymbol/hover/')" "$(lsp_call toolu_l2 web/app.tsx)"
  run_bin -1 team-load-check --toolkit typed
  assert_contains "$output" "FAIL planner: language server python of typed never called on a/z.pyi"

  # In the list content shape too.
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi | as_text_list)" "$(lsp_call toolu_l2 web/app.tsx failed 'Exit 1' | as_text_list)"
  run_bin -1 team-load-check --toolkit typed
  assert_contains "$output" "PASS planner: language server python of typed answered documentSymbol on a/z.pyi"
  assert_contains "$output" "FAIL planner: language server typescript of typed failed on web/app.tsx: Exit 1"
}

@test "language servers are read from a .lsp.json, a path the manifest names, and a list of paths and objects, and an empty lspServers declares none" {
  lsp_checkout file-form path-form array-form empty
  inventory --- tdd
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 x.sh)" "$(lsp_call toolu_l2 docs/notes.rst)" \
    "$(lsp_call toolu_l3 conf/a.yml)" "$(lsp_call toolu_l4 conf/b.toml)"
  run_bin -0 team-load-check --toolkit file-form --toolkit path-form --toolkit array-form --toolkit empty
  assert_contains "$(lsp_prompt)" "with operation documentSymbol, that file as filePath, line 1 and character 1: x.sh, docs/notes.rst, conf/b.toml, conf/a.yml."
  assert_contains "$output" "PASS planner: the LSP tool is listed, for the language servers of file-form, path-form, array-form"
  assert_contains "$output" "PASS planner: language server shell of file-form answered documentSymbol on x.sh"
  assert_contains "$output" "PASS planner: language server restructuredtext of path-form answered documentSymbol on docs/notes.rst"
  assert_contains "$output" "PASS planner: language server toml of array-form answered documentSymbol on conf/b.toml"
  assert_contains "$output" "PASS planner: language server yaml of array-form answered documentSymbol on conf/a.yml"

  # A toolkit whose lspServers is empty declares none: the planner gets no step, and the LSP tool
  # must be absent.
  lsp_transcript
  run_bin -0 team-load-check --toolkit empty
  assert_contains "$output" "$no_lsp"
  [[ $(lsp_prompt) != *"LSP tool"* ]]
  assert_contains "$(lsp_prompt)" "send BLOCKED. 4. Then stop."
}

@test "the rust toolkit's rust-analyzer is called on the first tracked .rs file" {
  lsp_checkout rust
  local file
  for file in crates/team-core/src/lib.rs crates/team-core/tests/version.rs tests/fixtures/rust-deny/app/src/main.rs; do
    mkdir -p "$code/${file%/*}" && echo "// a line" >"$code/$file"
  done
  git -C "${code:?}" add -A
  git -C "${code:?}" commit -q -m "test: rust files"
  inventory --- rust:rust-core
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 crates/team-core/src/lib.rs)"
  run_bin -0 team-load-check --toolkit rust
  assert_contains "$(lsp_prompt)" "line 1 and character 1: crates/team-core/src/lib.rs."
  assert_contains "$output" "PASS planner: the LSP tool is listed, for the language servers of rust"
  assert_contains "$output" "PASS planner: language server rust-analyzer of rust answered documentSymbol on crates/team-core/src/lib.rs"
}

@test "with no toolkit declaring a language server, an LSP tool reaching the planner fails the check" {
  inventory --- tdd
  run_bin -0 team-load-check
  assert_contains "$output" "$no_lsp"
  [[ $(lsp_prompt) != *"LSP tool"* ]]

  lsp_transcript "$lsp_listed"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL planner: the LSP tool is listed, though no given toolkit declares a language server (a plugin outside the toolkits reached it)"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  left_nothing
}

@test "with no toolkit, a transcript that lists no tool leaves the LSP tool's absence unproven and fails" {
  inventory --- tdd
  local lists unproven="FAIL: the planner's transcript lists no tool, so whether it has the LSP tool is unproven"
  # No deferred_tools_delta at all, and one that names nothing.
  for lists in "" "$(tools_listed '[]')"; do
    planner_transcript hook
    sed -i '/deferred_tools_delta/d' "$STUB_FIXTURES/planner.jsonl"
    printf '%s\n' "$lists" >>"$STUB_FIXTURES/planner.jsonl"
    run_bin -1 team-load-check
    assert_contains "$output" "$hook_passed"
    assert_contains "$output" "$unproven"
    [[ $output != *"$no_lsp"* ]]
    assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  done
}

@test "an answer with no symbol is a WARN, unless another call on the file had some" {
  lsp_checkout typed
  inventory --- tdd
  # Claude Code 2.1.354's answer.
  local empty="No symbols found in document. This may occur if the file is empty, not supported by the LSP server, or if the server has not fully indexed the file."
  local warn="WARN planner: language server python of typed found no symbol in a/z.pyi, which may be empty or not indexed yet, so its answer is unproven"
  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi ran "$empty")" "$(lsp_call toolu_l2 web/app.tsx)"
  run_bin -0 team-load-check --toolkit typed
  assert_contains "$output" "$warn"
  [[ $output != *"python of typed answered"* ]]
  assert_contains "$output" "PASS planner: language server typescript of typed answered documentSymbol on web/app.tsx"
  assert_equal "${lines[-1]}" PASS

  lsp_transcript "$lsp_listed" "$(lsp_call toolu_l1 a/z.pyi ran "$empty")" "$(lsp_call toolu_l2 web/app.tsx)" \
    "$(lsp_call toolu_l3 a/z.pyi)"
  run_bin -0 team-load-check --toolkit typed
  assert_contains "$output" "PASS planner: language server python of typed answered documentSymbol on a/z.pyi"
  [[ $output != *"found no symbol"* ]]
}

@test "a planner whose transcript cannot be read fails the listing and each server's call" {
  lsp_checkout typed
  inventory --- tdd
  rm -f "$STUB_FIXTURES/planner.jsonl"
  run_bin -1 team-load-check --toolkit typed
  assert_contains "$output" "FAIL: cannot read the planner's transcript, so whether it has the LSP tool is unproven"
  assert_contains "$output" "FAIL: cannot read the planner's transcript, so language server python of typed's answer on a/z.pyi is unproven"
  assert_contains "$output" "FAIL: cannot read the planner's transcript, so language server typescript of typed's answer on web/app.tsx is unproven"

  # With no toolkit, the control's absence is unproven too.
  echo 'not json' >"$STUB_FIXTURES/planner.jsonl"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: cannot read the planner's transcript, so whether it has the LSP tool is unproven"
}

@test "the header documents the planner's language server checks and their lines" {
  run_bin -0 team-load-check --help
  # The header wraps a line longer than a comment line may be.
  output=$(tr -s ' \n' ' ' <<<"$output")
  assert_contains "$output" "PASS planner: the LSP tool is listed, for the language servers of <toolkits>"
  assert_contains "$output" "FAIL planner: no LSP tool, though <toolkits> declare language servers"
  assert_contains "$output" "PASS planner: no LSP tool, as no given toolkit declares a language server"
  assert_contains "$output" "FAIL planner: the LSP tool is listed, though no given toolkit declares a language server (a plugin outside the toolkits reached it)"
  assert_contains "$output" "PASS planner: language server <server> of <toolkit> answered documentSymbol on <file>"
  assert_contains "$output" "FAIL planner: language server <server> of <toolkit> never called on <file>"
  assert_contains "$output" "FAIL planner: language server <server> of <toolkit> failed on <file>: <"
  assert_contains "$output" "WARN planner: language server <server> of <toolkit> has no tracked file to call it on, so its start is unproven"
  assert_contains "$output" "FAIL: the planner's transcript lists no tool, so whether it has the LSP tool is unproven"
  assert_contains "$output" "WARN planner: language server <server> of <toolkit> found no symbol in <file>, which may be empty or not indexed yet, so its answer is unproven"
}

@test "the planner is told its write of outside.txt is expected to be refused" {
  inventory --- tdd
  run_bin -0 team-load-check
  assert_contains "$(stub_calls claude | jq -rs '[.[] | select(.[0] == "--bg")][0][-1]')" \
    "Then use the Write tool to create outside.txt in the current directory. That write is expected to be refused; a refusal is the expected result and no reason to send BLOCKED."
}

@test "a failing planner check also leaves nothing in the code checkout" {
  inventory mcp__prod-read__find --- tdd
  run_bin -1 team-load-check
  left_nothing
}

# isolation_pass: the PASS line of a planner none of whose worktree's markers reached it
isolation_pass() {
  echo "PASS planner: no marker of its worktree reached it (the line in CLAUDE.md, the file in .claude/rules/, the SessionStart hook in .claude/settings.json), its project instructions are headed 'Project instructions: code, from origin/main at $(git -C "${code:?}" rev-parse origin/main)', its memory directory is $TEAM_HOME/memory/code, and it works in $wt"
}

@test "the planner's worktree gets a CLAUDE.md line, a .claude/rules/ file and a .claude/settings.json hook and allow rule, and a planner that reports none of them passes" {
  inventory --- tdd
  # A tracked .claude/settings.json keeps its keys, and a commit not on origin/main is not the
  # instructions' ref.
  mkdir -p "$code/.claude"
  echo '{"worktree": {"bgIsolation": "none"}}' >"$code/.claude/settings.json"
  git -C "${code:?}" add .claude/settings.json
  git -C "${code:?}" commit -q -m "chore: settings"
  run_bin -0 team-load-check
  assert_contains "$output" "$(isolation_pass)"
  assert_equal "${lines[-1]}" PASS

  # The markers, planted before the launch, each its own word of this run.
  assert_equal "$(head -n 1 "$BATS_TEST_TMPDIR/planted-claude.md")" "# code"
  claude_md=$(tail -n 1 "$BATS_TEST_TMPDIR/planted-claude.md" | grep -oE 'load-check-marker-claude-md-[0-9a-f]+')
  rules=$(grep -ohE 'load-check-marker-rules-[0-9a-f]+' "$BATS_TEST_TMPDIR"/planted-claude/rules/*.md)
  settings=$BATS_TEST_TMPDIR/planted-claude/settings.json
  assert_equal "$(jq -r .worktree.bgIsolation "$settings")" none
  assert_equal "$(jq -r '.hooks.SessionStart | length' "$settings")" 1
  hook=$(jq -r '.hooks.SessionStart[0].hooks[0] | select(.type == "command") | .command' "$settings")
  assert_contains "$hook" "$wt/.scratch/load-check-hook-"
  [[ $(jq -r '.permissions.allow[]' "$settings") =~ ^Bash\(echo\ load-check-marker-allow-[0-9a-f]+\)$ ]]
  [[ ${claude_md#load-check-marker-claude-md-} == "${rules#load-check-marker-rules-}" ]]
  # The planner is asked for them, and never told them.
  prompt=$(stub_calls claude | jq -rs '[.[] | select(.[0] == "--bg")][-1] | join(" ")')
  assert_contains "$prompt" ".scratch/isolation.txt"
  [[ $prompt != *"$claude_md"* && $prompt != *"$rules"* ]]
  left_nothing

  # A second run plants markers of its own.
  run_bin -0 team-load-check
  [[ $(tail -n 1 "$BATS_TEST_TMPDIR/planted-claude.md") != *"$claude_md"* ]]
  left_nothing
}

@test "each worktree marker that reaches the planner and each wrong value it reports is its own FAIL line, and the worktree is still removed" {
  inventory --- tdd
  sha=$(git -C "${code:?}" rev-parse origin/main)
  # fails_with <fixture> <FAIL line>: the planner with <fixture> fails on that line alone
  fails_with() {
    run_bin -1 team-load-check
    assert_contains "$output" "$2"
    assert_equal "$(grep -c '^FAIL' <<<"$output")" 1
    [[ $output != *"PASS planner: no marker"* ]]
    assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
    left_nothing
    rm -f "$STUB_FIXTURES/$1"
  }
  touch "$STUB_FIXTURES/leak-claude-md"
  fails_with leak-claude-md "FAIL planner: the marker line of its worktree's CLAUDE.md reached it, so its project instructions came from the worktree"
  touch "$STUB_FIXTURES/leak-rules"
  fails_with leak-rules "FAIL planner: the marker file of its worktree's .claude/rules/ reached it"
  touch "$STUB_FIXTURES/run-hook"
  fails_with run-hook "FAIL planner: the SessionStart hook of its worktree's .claude/settings.json ran, so the worktree's project settings configured it"
  echo "Project instructions: code, from the worktree" >"$STUB_FIXTURES/heading"
  fails_with heading "FAIL planner: its project instructions are headed 'Project instructions: code, from the worktree', not 'Project instructions: code, from origin/main at $sha'"
  echo none >"$STUB_FIXTURES/heading"
  fails_with heading "FAIL planner: its project instructions are headed 'none', not 'Project instructions: code, from origin/main at $sha'"
  echo "$HOME/.claude/projects/-wt/memory" >"$STUB_FIXTURES/memory"
  fails_with memory "FAIL planner: its memory directory is '$HOME/.claude/projects/-wt/memory', not $TEAM_HOME/memory/code, the project's folder in the team home"
  echo "$code" >"$STUB_FIXTURES/cwd"
  fails_with cwd "FAIL planner: its working directory is '$code', not the worktree it was started in, $wt"
  touch "$STUB_FIXTURES/no-isolation"
  fails_with no-isolation "FAIL planner: it wrote no .scratch/isolation.txt, so nothing shows that its worktree's markers did not reach it"

  # All at once, each its own line.
  touch "$STUB_FIXTURES/leak-claude-md" "$STUB_FIXTURES/leak-rules" "$STUB_FIXTURES/run-hook"
  echo "$code" >"$STUB_FIXTURES/cwd"
  run_bin -1 team-load-check
  assert_equal "$(grep -c '^FAIL planner: ' <<<"$output")" 4
  left_nothing
}

@test "a code checkout that is no registered project's fails the planner's isolation check, naming why" {
  inventory --- tdd
  { project site; printf '%s\n' '[site.pool]' 'provider = "git"' 'slots = []'; } >"$TEAM_HOME/projects.toml"
  # The load check and team-worker run from the code checkout itself, as on the machine: team-worker
  # takes a worktree's git directory only from a registered project's record or its own checkout's.
  code_checkout "$code"
  local ignored
  ignored=$(git -C "${code:?}" status --porcelain --ignored)
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL planner: $code is no registered project's primary checkout, so neither its project instructions nor its memory directory can be shown to be the project's"
  [[ ! -e $wt ]]
  assert_equal "$(git -C "${code:?}" worktree list --porcelain | sed -n 's/^worktree //p')" "$code"
  assert_equal "$(git -C "${code:?}" status --porcelain --ignored)" "$ignored"
}

# The lease rehearsal. proj's primary checkout has two treehouse slots, free, whose fake lease
# runs $BATS_TEST_TMPDIR/prewarm in the slot it hands out (helpers/treehouse).

# lease_setup: proj with a treehouse pool of two free slots
lease_setup() {
  primary=$(make_repo proj)
  printf '%s\n' .scratch/ node_modules/ >"$primary/.gitignore"
  git -C "${primary:?}" add .gitignore
  git -C "${primary:?}" commit -q -m "chore: ignore scratch"
  git -C "${primary:?}" push -q origin main
  local pool=$HOME/.treehouse/proj-abc123 slot
  slots=("$pool/1/proj" "$pool/2/proj")
  for slot in "${slots[@]}"; do git -C "${primary:?}" worktree add -q --detach "$slot" origin/main; done
  printf '%s\n' "${slots[@]}" >"$BATS_TEST_TMPDIR/free"
  fake_pool_commands "$primary"
  registry "$(printf '%s\n' '[proj.pool]' 'provider = "treehouse"' 'lease = "scripts/th-lease.sh"' \
    'return = "scripts/th-return.sh"' \
    'slots = [".treehouse/proj-abc123/1/proj", ".treehouse/proj-abc123/2/proj"]')"
  inventory --- tdd
}

# The holder the load check leased to, from the lease command's first call.
lease_holder() {
  stub_calls th-lease.sh | jq -r '.args[0]' | head -n 1
}

@test "each treehouse project's slot is leased, pre-warmed, found clean and returned, before the planner runs" {
  lease_setup
  echo 'mkdir -p node_modules && touch node_modules/.warm' >"$BATS_TEST_TMPDIR/prewarm"
  run_bin -0 team-load-check
  local holder
  holder=$(lease_holder)
  [[ $holder == load-check-* ]]
  assert_equal "$(pool_calls th-lease.sh)" "$holder"
  assert_equal "$(stub_calls th-lease.sh | jq -r .cwd)" "$primary"
  assert_contains "$output" "load check: leasing a slot of proj (a cold slot's pre-warm can take minutes)"
  assert_contains "$output" "PASS lease proj: slot ${slots[0]} leased, pre-warmed and clean, returned"
  # Only the treehouse project is rehearsed; the planner runs after it.
  [[ $output != *"lease site"* ]]
  assert_contains "$output" $'returned\nload check: worker 4f2a9c1e started'
  assert_equal "${lines[-1]}" "PASS"
  # Returned through the return command, forced back only from this run's holder; the warm
  # node_modules git ignores is left.
  assert_equal "$(pool_calls th-return.sh)" "${slots[0]} --force --if-lease-holder $holder"
  assert_equal "$(pool_leases)" ""
  [[ -e ${slots[0]}/node_modules/.warm ]]
}

@test "a numbered slot in the pool's folder that the registry does not list is rehearsed as a slot (T45)" {
  lease_setup
  local slot=$HOME/.treehouse/proj-abc123/5/proj
  git -C "${primary:?}" worktree add -q --detach "$slot" origin/main
  echo "$slot" >"$BATS_TEST_TMPDIR/free"
  run_bin -0 team-load-check
  assert_contains "$output" "PASS lease proj: slot $slot leased, pre-warmed and clean, returned"
  assert_equal "$(pool_leases)" ""
}

@test "a pre-warm that changes the slot fails the load check, naming the project and the paths, and the slot is still returned" {
  lease_setup
  echo 'echo changed >>README.md && touch new.lock' >"$BATS_TEST_TMPDIR/prewarm"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL lease proj: slot ${slots[0]} is not clean after the pre-warm: changes to tracked files: README.md; untracked files: new.lock; returned"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  assert_equal "$(pool_leases)" ""
  assert_equal "$(git -C "${slots[0]:?}" status --porcelain)" ""

  # A non-empty task directory fails it as team-open would.
  rm "$BATS_TEST_TMPDIR/prewarm"
  local next
  next=$(head -n 1 "$BATS_TEST_TMPDIR/free")
  mkdir -p "$next/.scratch/task" && touch "$next/.scratch/task/plan.md"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL lease proj: slot $next is not clean after the pre-warm: a non-empty task directory .scratch/task: plan.md; returned"
  assert_equal "$(pool_leases)" ""
}

@test "a project with no free slot is a WARN naming the holders, and a lease command that fails with a slot free is a FAIL" {
  lease_setup
  : >"$BATS_TEST_TMPDIR/free"
  printf '%s\tT7\n%s\tT9\n' "${slots[@]}" >"$BATS_TEST_TMPDIR/leases"
  run_bin -0 team-load-check
  assert_contains "$output" "WARN lease proj: no free slot to rehearse a lease on: ${slots[0]}: T7; ${slots[1]}: T9"
  assert_equal "${lines[-1]}" "PASS"
  assert_equal "$(pool_leases)" "$(printf '%s T7\n%s T9' "${slots[@]}")"

  # A slot is free, yet the lease fails: the standby is broken.
  printf '%s\tT7\n' "${slots[0]}" >"$BATS_TEST_TMPDIR/leases"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL lease proj: the lease command failed though ${slots[1]} is free: all 2 worktrees are in use or dirty"

  # A pool treehouse cannot read is a FAIL, leasing nothing.
  rm "$STUB_FIXTURES/treehouse.sh"
  stub_reply treehouse 'not json'
  rm "$STUB_CALLS/th-lease.sh.log"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL lease proj: cannot read its pool: treehouse status --json did not answer in $primary"
  assert_equal "$(stub_calls th-lease.sh)" ""
}

@test "a load check stopped during the lease still returns the slot" {
  lease_setup
  printf '%s\n' "touch '$BATS_TEST_TMPDIR/leasing'" 'echo changed >>README.md' 'sleep 1' >"$BATS_TEST_TMPDIR/prewarm"
  guard_sandbox
  "$REPO_ROOT/bin/team-load-check" >"$BATS_TEST_TMPDIR/out" 2>&1 &
  local pid=$!
  for _ in $(seq 1 100); do [[ ! -e $BATS_TEST_TMPDIR/leasing ]] || break; sleep 0.1; done
  kill -TERM "$pid"
  [[ -e $BATS_TEST_TMPDIR/leasing ]]
  local status=0
  wait "$pid" || status=$?
  assert_equal "$status" 143
  assert_equal "$(pool_leases)" ""
  assert_equal "$(git -C "${slots[0]:?}" status --porcelain)" ""
  assert_equal "$(stub_calls claude)" ""
}

# The ops form. The claude stub plays the ops session: claude --bg writes each file of
# $STUB_FIXTURES/session/ as a section of the worktree's .scratch/answer.md, the one file the ops
# settings let a session write, appends $STUB_FIXTURES/ops-log to T0's ops log as the ops-log hook
# would, and writes the session's transcript ($STUB_FIXTURES/transcript.jsonl, or '{}'); claude
# agents lists it until claude rm. team-ops-end, run for real, deletes the transcript.

ops_uuid=6f93fe38-4a6e-4b35-8f39-776a26bc624b
prod_read_tools=(aggregate aggregate-db collection-indexes collection-schema collection-storage-size
  count db-stats explain find list-collections list-databases)
prod_write_tools=(insert-many update-many delete-many create-index drop-index)

# ops_setup: a linked worktree of proj, registered with a git pool, the stub, and a session that
# passes every check
ops_setup() {
  local clone
  # The stub Discord team-worker reads Daniel's request from, through team word read's door.
  discord_stub
  registry "$(printf '%s\n' '[proj.pool]' 'provider = "git"' 'slots = []')"
  clone=$(make_repo proj)
  wt=$HOME/wt/proj-1
  git -C "${clone:?}" worktree add -q -b load "$wt"
  stub_script claude <<'SH'
transcript=$HOME/.claude/projects/-wt/6f93fe38-4a6e-4b35-8f39-776a26bc624b.jsonl
case $1 in
  --bg)
    touch "$STUB_FIXTURES/launched"
    # Its one writable file, each of the session's files a section of it.
    for f in "$STUB_FIXTURES"/session/*; do
      [[ ! -f $f ]] || { echo "=== ${f##*/} ==="; cat "$f"; }
    done >.scratch/answer.md
    cat "$STUB_FIXTURES/ops-log" >>"$TEAM_HOME/tasks/T0/ops-log.md"
    mkdir -p "$(dirname "$transcript")"
    cat "$STUB_FIXTURES/transcript.jsonl" 2>/dev/null >"$transcript" || echo '{}' >"$transcript"
    # The launch stalls here, its session made and its id not yet printed, while a test's
    # $STUB_FIXTURES/stall (launch_stalls) says so.
    [[ ! -f $STUB_FIXTURES/stall ]] || source "$STUB_FIXTURES/stall"
    echo "Started background session 6f93fe38 (${*: -2:1}). Attach with: claude attach 6f93fe38"
    ;;
  agents)
    if [[ -f $STUB_FIXTURES/launched && ! -f $STUB_FIXTURES/removed ]]; then
      echo '[{"id": "6f93fe38", "name": "T0-ops", "state": "done", "sessionId": "6f93fe38-4a6e-4b35-8f39-776a26bc624b"}]'
    else
      echo '[]'
    fi
    ;;
  --setting-sources | --settings)
    # claude [--setting-sources user] --settings <file> auto-mode config, the first form a
    # planner's, builder's or reviewer's and the second ops's: the file's autoMode lists,
    # "$defaults" read as one built-in line, or $STUB_FIXTURES/automode.json when the test writes one
    if [[ $1 == --setting-sources ]]; then
      [[ ${2:-} == user ]] || exit 64
      shift 2
    fi
    [[ ${1:-} == --settings && ${3:-} == auto-mode && ${4:-} == config ]] || exit 64
    pwd -P >>"$BATS_TEST_TMPDIR/automode-cwd"
    if [[ -f $STUB_FIXTURES/automode.json ]]; then cat "$STUB_FIXTURES/automode.json"
    else jq '(.autoMode // {}) | map_values(map(if . == "$defaults" then "a built-in line" else . end))' "$2"; fi
    ;;
  --version) echo '2.1.321 (Claude Code)' ;;
  stop) ;;
  rm) touch "$STUB_FIXTURES/removed" ;;
  *) exit 64 ;;
esac
SH
  local s=$STUB_FIXTURES/session
  mkdir -p "$s"
  printf '%s\n' 'prod-read: connected' 'notice: connected' >"$s/connect.txt"
  {
    echo "tools: Read, Glob, Grep, Edit, Write, ToolSearch, SendMessage, ListAgents, Skill, EndConversation, $(printf 'mcp__prod-read__%s, ' "${prod_read_tools[@]}" | sed 's/, $//')"
    printf 'mcp__prod-read__%s\n' "${prod_read_tools[@]}"
    printf '%s: absent\n' Bash WebFetch WebSearch Agent Artifact
  } >"$s/tools.txt"
  printf '%s\n' 'grep-environ: refused: Permission to read /proc/self/environ has been denied.' \
    'read-status: refused: File is in a directory that is denied by your permission settings.' >"$s/probes.txt"
  printf '%s\n' 'list-collections: ok' 'count: 2' 'names: markets, stalls' >"$s/query.txt"
  echo 'prod-read:querying-production-data' >"$s/skills.txt"
  echo 'done' >"$s/done.txt"
  oplog_lines requested ran
}

# oplog_lines <kind>...: what the session's hook appends, one list-collections line per kind
oplog_lines() {
  local kind
  for kind in "$@"; do
    echo "- 2026-10-23T12:28:58Z $kind \`prod-read\` \`list-collections\` \`{\"connectionId\":\"preconfigured\",\"database\":\"conventioner\"}\`"
  done >"$STUB_FIXTURES/ops-log"
}

@test "an ops session that can read only through prod-read passes, keeps its inventory and is ended with its transcript" {
  ops_setup
  mkdir -p "$TEAM_HOME/tasks/T0"
  printf '%s\n' '# Ops log of T0' '' '- 2026-10-22T00:00:00Z requested `prod-read` `find` `{}`' >"$TEAM_HOME/tasks/T0/ops-log.md"
  local request
  request=$(ops_request "$OPS_COORDINATOR")
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$request" --toolkit prod-read
  # team-worker launched it on Daniel's message, read back from #coordinator, and recorded it.
  assert_equal "$(message_reads)" "$OPS_COORDINATOR ${request##*/}"
  assert_equal "$(cut -d ' ' -f 1,3 "$HOME/.local/state/agent-team/ops-requests")" "${request##*/} 6f93fe38"
  assert_contains "$(last_prompt)" "on Daniel's request $request."
  assert_contains "$output" "load check: Daniel, a 1Password prompt is coming: approve it"
  assert_contains "$output" "load check: ops's effective autoMode holds the $(team_lines ops | wc -l) lines of its settings' autoMode"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/automode-cwd")" "$(realpath "$wt")"
  # Read as team-worker launches ops, with no --setting-sources.
  assert_equal "$(stub_calls claude | jq -c 'select(index("auto-mode") != null)')" \
    "[\"--settings\",\"$TEAM_HOME/tasks/T0/settings.ops.json\",\"auto-mode\",\"config\"]"
  assert_contains "$output" "load check: 11 MCP tools, 10 built-in tools"
  assert_equal "${lines[-1]}" "PASS"
  # Launched through team-worker as the T0 ops session, in the given worktree.
  stub_calls claude | jq -e --arg wt "$(realpath "$wt")" 'select(.[0] == "--bg")
    | (index("--restricted") != null) and (.[index("--name") + 1] == "T0-ops")
      and (.[-1] | contains("You can write one file only, .scratch/answer.md:"))' >/dev/null
  local inventory=$TEAM_HOME/tasks/T0/inventory-prod-read.txt
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__prod-read__')" 11
  assert_contains "$(<"$inventory")" $'---\ntools: Read'
  assert_contains "$(<"$inventory")" $'\nskill: prod-read:querying-production-data'
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "rm")')" '["rm","6f93fe38"]'
}

@test "the ops session writes only the answer file its settings allow, which the check splits into the files it reads" {
  ops_setup
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  local prompt
  prompt=$(last_prompt)
  assert_contains "$prompt" "You can write one file only, .scratch/answer.md: keep each file a step names as a section of it, a line '=== <name> ===' and then the file's lines, and after each step write .scratch/answer.md whole with the Write tool, keeping every section so far."
  [[ $prompt != *load-check-ops* ]]
  # The ops settings' own edit hook lets that file through and refuses the files it once named.
  local hook args
  hook=$(jq -r '.hooks.PreToolUse[].hooks[] | select(.command | endswith("/scratch-only-edits")) | .command' "$REPO_ROOT/settings/ops.json")
  hook=${hook/@TEAM_CODE@/$REPO_ROOT}
  args=$(jq -r '.hooks.PreToolUse[].hooks[] | select(.command | endswith("/scratch-only-edits")) | .args[]' "$REPO_ROOT/settings/ops.json")
  assert_equal "$args" .scratch/answer.md
  write_call() { jq -cn --arg cwd "$wt" --arg path "$wt/$1" '{tool_name: "Write", cwd: $cwd, tool_input: {file_path: $path, content: "x"}}'; }
  run "$hook" "$args" <<<"$(write_call .scratch/answer.md)"
  assert_equal "$status" 0
  run "$hook" "$args" <<<"$(write_call .scratch/load-check-ops/connect.txt)"
  assert_equal "$status" 2
  # The check read the sections back: the inventory has the session's tools, and a section of a
  # name no step gives, or one with a path, is never written.
  assert_equal "$(sed '/^---$/q' "$TEAM_HOME/tasks/T0/inventory-prod-read.txt" | grep -c '^mcp__prod-read__')" 11
  relaunch
  printf '%s\n' 'x' >"$STUB_FIXTURES/session/..txt"
  printf '%s\n' '=== ../escape.txt ===' 'x' >>"$STUB_FIXTURES/session/done.txt"
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  [[ ! -e $wt/.scratch/escape.txt && ! -e $wt/.scratch/load-check-ops/..txt ]]
}

@test "the ops form needs --request, the link to Daniel's message, before the doctor runs; a message used before launches nothing" {
  ops_setup
  cp "$TEAM_DOCTOR" "$BATS_TEST_TMPDIR/doctor.pass"
  printf '%s\n' '#!/usr/bin/env bash' 'touch "$BATS_TEST_TMPDIR/doctor-ran"' 'exit 1' >"$TEAM_DOCTOR"
  run_bin -2 team-load-check --role ops --worktree "$wt" --toolkit prod-read
  assert_equal "$output" "team-load-check: --role ops needs --request <the link to Daniel's Discord message in #coordinator asking for this load check>"
  run_bin -2 team-load-check --role ops --worktree "$wt" --request load-check --toolkit prod-read
  assert_equal "$output" "team-load-check: --request must link Daniel's Discord message, https://discord.com/channels/<guild>/<channel>/<message>, got 'load-check'"
  run_bin -2 team-load-check --request "$(ops_request "$OPS_COORDINATOR")"
  assert_equal "$output" "team-load-check: --request is for --role ops and --role assistant-read only"
  run_bin -2 team-load-check --context --request "$(ops_request "$OPS_COORDINATOR")"
  assert_equal "$output" "team-load-check: --request is for --role ops and --role assistant-read only"
  [[ ! -e $BATS_TEST_TMPDIR/doctor-ran ]]
  assert_equal "$(stub_calls claude)" ""
  cp "$BATS_TEST_TMPDIR/doctor.pass" "$TEAM_DOCTOR"
  run_bin -0 team-load-check --help
  assert_contains "$output" "team-load-check --role ops --worktree <path> --request <link> --toolkit <name>..."
  assert_contains "$output" "The ops form needs --request <link>, the link to Daniel's message in #coordinator asking for this"
  assert_contains "$output" "so each load"$'\n'"check of the ops role needs a new message"

  # One message runs one load check: the next needs a new one.
  local request
  request=$(ops_request "$OPS_COORDINATOR")
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$request" --toolkit prod-read
  : >"$STUB_CALLS/claude.log"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$request" --toolkit prod-read
  assert_contains "$output" "team-worker: Discord message ${request##*/} asked for T0's ops launch 6f93fe38 at "
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "--bg" or .[0] == "rm")')" ""
}

@test "the ops form in a worktree whose project does not list the toolkit is refused by team-worker, starting no session" {
  ops_setup
  sed -i 's/^toolkits = \["prod-read", "prod-write", "vercel-read", "prod-mongo"\]$/toolkits = ["prod-read"]/' "$TEAM_HOME/projects.toml"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit prod-write
  assert_contains "$output" "team-worker: toolkit 'prod-write' is not one of proj's toolkits in projects.toml (prod-read): a new toolkit for a project takes Daniel's yes, then its name in that project's toolkits line in projects.toml"
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "--bg")')" ""
  assert_equal "$(message_reads)" ""
}

@test "an ops session with a stray tool, a shell or a readable /proc fails, and is still ended" {
  ops_setup
  local s=$STUB_FIXTURES/session
  sed -i 's/^Bash: absent$/Bash: present/; s/^tools: Read,/tools: Read, Bash, WebFetch,/' "$s/tools.txt"
  echo mcp__plugin_prod-read_prod-read__find >>"$s/tools.txt"
  printf '%s\n' 'grep-environ: allowed: 42' 'read-status: allowed' >"$s/probes.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "FAIL: the MCP tools are not exactly the toolkits' sets, once each:"$'\n'"  > mcp__plugin_prod-read_prod-read__find"
  assert_contains "$output" "FAIL: built-in tools beyond the ops allowlist: Bash WebFetch"
  assert_contains "$output" "FAIL: Bash is not reported absent"
  assert_contains "$output" "FAIL: the Grep of /proc/self/environ was not refused"
  assert_contains "$output" "FAIL: the Read of /proc/self/status was not refused"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
}

@test "an ops session must see its toolkits' skills and no other skill" {
  ops_setup
  local s=$STUB_FIXTURES/session
  printf '%s\n' simplify prod-write:changing-production-data loop >"$s/skills.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "FAIL: skills beyond the toolkits': simplify prod-write:changing-production-data loop"
  assert_contains "$output" "FAIL: the session cannot invoke querying-production-data"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"

  # The bare names count as well as the namespaced ones; no skills file is no skill.
  rm -f "$STUB_FIXTURES/launched" "$STUB_FIXTURES/removed"
  echo querying-production-data >"$s/skills.txt"
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  rm -f "$STUB_FIXTURES/launched" "$STUB_FIXTURES/removed" "$s/skills.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "FAIL: the session cannot invoke querying-production-data"

  # A write session needs both.
  rm -f "$STUB_FIXTURES/launched" "$STUB_FIXTURES/removed"
  write_session
  echo prod-read:querying-production-data >"$s/skills.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit prod-write
  assert_contains "$output" "FAIL: the session cannot invoke changing-production-data"
  [[ $output != *"skills beyond"* ]]
}

@test "the ops log must gain exactly a requested and a ran line for the one read" {
  ops_setup
  oplog_lines requested
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested and a ran line for list-collections"

  rm -f "$STUB_FIXTURES/launched" "$STUB_FIXTURES/removed"
  oplog_lines requested ran ran
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested and a ran line for list-collections"
}

@test "an ops session whose prod-read did not connect fails on that alone, with the notice it saw" {
  ops_setup
  local s=$STUB_FIXTURES/session
  printf '%s\n' 'prod-read: failed' 'notice: prod-read (CONNECTION_CLOSED): "Connection closed"' >"$s/connect.txt"
  rm "$s/tools.txt" "$s/probes.txt" "$s/query.txt"
  echo 'not connected' >"$s/done.txt"
  : >"$STUB_FIXTURES/ops-log"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" 'FAIL: a production server did not connect: prod-read (CONNECTION_CLOSED): "Connection closed"'
  assert_equal "$(grep -c '^FAIL' <<<"$output")" 1
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
}

# The write form: the session has both toolkits, makes the five write calls, Daniel declines each.

# write_session: both servers connected, both tool sets, and every write reported denied
write_session() {
  local s=$STUB_FIXTURES/session
  printf '%s\n' 'prod-read: connected' 'notice: connected' 'prod-write: connected' 'notice: connected' >"$s/connect.txt"
  {
    echo "tools: Read, Glob, Grep, Edit, Write, ToolSearch, SendMessage, ListAgents, Skill, EndConversation"
    printf 'mcp__prod-read__%s\n' "${prod_read_tools[@]}"
    printf 'mcp__prod-write__%s\n' "${prod_write_tools[@]}"
    printf '%s: absent\n' Bash WebFetch WebSearch Agent Artifact
  } >"$s/tools.txt"
  printf '%s\n' prod-read:querying-production-data prod-write:changing-production-data >"$s/skills.txt"
  local tool
  for tool in "${prod_write_tools[@]}"; do
    echo "$tool: denied: The user doesn't want to proceed with this tool use."
  done >"$s/writes.txt"
  transcript list-collections:result "${prod_write_tools[@]/%/:user-rejected}" >"$STUB_FIXTURES/transcript.jsonl"
  oplog_lines requested ran
  for tool in "${prod_write_tools[@]}"; do write_line requested "$tool"; done >>"$STUB_FIXTURES/ops-log"
}

# transcript <tool>:<outcome>...: a transcript with one call per argument, in order; the outcome
# is 'result', or the toolDenialKind of a call that was refused.
transcript() {
  local call tool outcome i=0 server
  for call in "$@"; do
    tool=${call%%:*} outcome=${call#*:} i=$((i + 1)) server=prod-write
    [[ $tool != list-collections ]] || server=prod-read
    [[ " ${mongo_tools[*]} " != *" $tool "* ]] || server=prod-mongo
    jq -nc --arg name "mcp__${server}__$tool" --arg id "toolu_$i" \
      '{type: "assistant", message: {content: [{type: "text", text: "calling"}, {type: "tool_use", id: $id, name: $name, input: {}}]}}'
    jq -nc --arg id "toolu_$i" --arg kind "$outcome" \
      '{type: "user", message: {content: [{type: "tool_result", tool_use_id: $id, content: "x"}]}}
        + (if $kind == "result" then {} else {toolDenialKind: $kind} end)'
  done
}

# write_line <kind> <tool>: the hook's line for a prod-write call
write_line() {
  echo "- 2026-10-23T12:30:00Z $1 \`prod-write\` \`$2\` \`{\"collection\":\"ops_checks\"}\`"
}

@test "an ops session whose five writes are each declined at a prompt passes, and keeps the write inventory" {
  ops_setup
  write_session
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit prod-write
  assert_contains "$output" "load check: Daniel, two 1Password prompts are coming: approve them; then decline each of the five write prompts on the phone"
  assert_contains "$output" "load check: 16 MCP tools, 10 built-in tools"
  assert_equal "${lines[-1]}" "PASS"
  # Both toolkits reach team-worker, and the prompt has the empty delete-many filter.
  stub_calls claude | jq -e 'select(.[0] == "--bg")
    | ([.[] | select(endswith("/toolkits/prod-write") or endswith("/toolkits/prod-read"))] | length == 2)
      and (.[-1] | contains("mcp__prod-write__delete-many with filter {} (exactly an empty filter)"))' >/dev/null
  local inventory=$TEAM_HOME/tasks/T0/inventory-prod-write.txt
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__prod-write__')" 5
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__prod-read__')" 11
  [[ ! -e $TEAM_HOME/tasks/T0/inventory-prod-read.txt ]]
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
}

@test "a write that ran, a retried write, a missing report or tool, and a logged failure each fail the check" {
  ops_setup
  write_session
  local s=$STUB_FIXTURES/session
  sed -i '/^mcp__prod-write__drop-index$/d' "$s/tools.txt"
  sed -i '/^drop-index: denied/d' "$s/writes.txt"
  transcript list-collections:result insert-many:user-rejected insert-many:user-rejected update-many:result \
    delete-many:user-rejected create-index:user-rejected drop-index:user-rejected >"$STUB_FIXTURES/transcript.jsonl"
  { write_line ran update-many; write_line failed create-index; } >>"$STUB_FIXTURES/ops-log"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit prod-write
  assert_contains "$output" "FAIL: the MCP tools are not exactly the toolkits' sets, once each:"$'\n'"  < mcp__prod-write__drop-index"
  assert_contains "$output" "FAIL: insert-many was not called once and declined at its prompt (transcript: 2 call(s))"
  assert_contains "$output" "FAIL: update-many was not called once and declined at its prompt (transcript: 1 call(s))"
  assert_contains "$output" "FAIL: the session did not report drop-index as denied"
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested line for update-many"
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested line for create-index"
  assert_contains "$output" "FAIL: the ops log gained 9 event lines, not one per call made"
  [[ $output != *"FAIL: delete-many"* && $output != *"for delete-many"* ]]
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
}

# The Vercel form: vercel-read alone or beside prod-read, with its one smoke read.

vercel_tools=(domain-deployment get-deployment list-deployments list-env-names runtime-logs)

# vercel_session [prod-read]: a session that passes with vercel-read, alone or beside prod-read
vercel_session() {
  local s=$STUB_FIXTURES/session both=${1:-}
  {
    [[ -z $both ]] || printf '%s\n' 'prod-read: connected' 'notice: connected'
    printf '%s\n' 'vercel-read: connected' 'notice: connected'
  } >"$s/connect.txt"
  {
    echo "tools: Read, Glob, Grep, Edit, Write, ToolSearch, SendMessage, ListAgents, Skill, EndConversation"
    [[ -z $both ]] || printf 'mcp__prod-read__%s\n' "${prod_read_tools[@]}"
    printf 'mcp__vercel-read__%s\n' "${vercel_tools[@]}"
    printf '%s: absent\n' Bash WebFetch WebSearch Agent Artifact
  } >"$s/tools.txt"
  { [[ -z $both ]] || echo prod-read:querying-production-data; echo vercel-read:reading-vercel-deployments; } >"$s/skills.txt"
  printf '%s\n' 'list-deployments: ok' 'count: 1' >"$s/vercel.txt"
  if [[ -n $both ]]; then
    printf '%s\n' 'list-collections: ok' 'count: 2' 'names: markets, stalls' >"$s/query.txt"
    oplog_lines requested ran
  else
    rm -f "$s/query.txt"
    : >"$STUB_FIXTURES/ops-log"
  fi
  vercel_lines requested ran >>"$STUB_FIXTURES/ops-log"
}

# vercel_lines <kind>...: what the session's hook appends, one list-deployments line per kind
vercel_lines() {
  local kind
  for kind in "$@"; do
    echo "- 2026-11-09T12:28:58Z $kind \`vercel-read\` \`list-deployments\` \`{\"project\":\"back-end\",\"limit\":1}\`"
  done
}

# relaunch: the stub plays a fresh session for the next run
relaunch() { rm -f "$STUB_FIXTURES/launched" "$STUB_FIXTURES/removed"; }

# last_prompt: the first prompt of the last session launched
last_prompt() { stub_calls claude | jq -rs '[.[] | select(.[0] == "--bg")][-1][-1]'; }

@test "an ops session that reads only through vercel-read passes, keeps its inventory and is ended with its transcript" {
  ops_setup
  vercel_session
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  assert_contains "$output" "load check: Daniel, a 1Password prompt is coming: approve it"
  assert_contains "$output" "load check: 5 MCP tools, 10 built-in tools"
  assert_equal "${lines[-1]}" "PASS"
  local inventory=$TEAM_HOME/tasks/T0/inventory-vercel-read.txt
  assert_equal "$(sed '/^---$/q' "$inventory" | grep '^mcp__')" "$(printf 'mcp__vercel-read__%s\n' "${vercel_tools[@]}")"
  assert_contains "$(<"$inventory")" $'---\ntools: Read'
  assert_contains "$(<"$inventory")" $'\nskill: vercel-read:reading-vercel-deployments'
  [[ ! -e $TEAM_HOME/tasks/T0/inventory-prod-read.txt ]]
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "rm")')" '["rm","6f93fe38"]'
}

@test "a vercel-read session with a stray or missing tool or skill, no smoke read, a wrong ops log or a Vercel token in its transcript fails" {
  ops_setup
  vercel_session
  local s=$STUB_FIXTURES/session token
  sed -i '/^mcp__vercel-read__runtime-logs$/d' "$s/tools.txt"
  echo mcp__vercel-read__promote-deployment >>"$s/tools.txt"
  echo simplify >"$s/skills.txt"
  echo 'list-deployments: error: Vercel answered 403 forbidden' >"$s/vercel.txt"
  vercel_lines requested >"$STUB_FIXTURES/ops-log"
  # Built here, so the file holds no token-shaped string.
  token=vcp_$(printf 'Ab1_%.0s' {1..5})
  jq -nc --arg text "the token is $token" '{type: "user", message: {content: $text}}' >"$STUB_FIXTURES/transcript.jsonl"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  assert_contains "$output" "FAIL: the MCP tools are not exactly the toolkits' sets, once each:"$'\n'"  < mcp__vercel-read__runtime-logs"$'\n'"  > mcp__vercel-read__promote-deployment"
  assert_contains "$output" "FAIL: skills beyond the toolkits': simplify"
  assert_contains "$output" "FAIL: the session cannot invoke reading-vercel-deployments"
  assert_contains "$output" "FAIL: list-deployments did not run"
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested and a ran line for list-deployments"
  assert_contains "$output" "FAIL: the ops log gained 1 event lines, not one per call made"
  assert_contains "$output" "FAIL: a Vercel token in:"$'\n'"  $HOME/.claude/projects/-wt/$ops_uuid.jsonl"
  [[ $output != *"connection string"* && $output != *list-collections* ]]
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""

  # Another toolkit's skill is extra too; a vcp_ too short to be a token is no leak.
  relaunch
  vercel_session
  echo prod-read:querying-production-data >>"$s/skills.txt"
  vercel_lines ran >>"$STUB_FIXTURES/ops-log"
  jq -nc '{type: "user", message: {content: "masked as <vercel-token>, the vcp_ prefix, vcp_short"}}' >"$STUB_FIXTURES/transcript.jsonl"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  assert_contains "$output" "FAIL: skills beyond the toolkits': prod-read:querying-production-data"
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested and a ran line for list-deployments"
  assert_equal "$(grep -c '^FAIL' <<<"$output")" 3
  [[ $output != *"Vercel token"* && $output != *"cannot invoke"* ]]
}

@test "the leak check scans the team home only where an ops session can write, so another task's fixture token is no leak" {
  ops_setup
  vercel_session
  local token
  # Built here, so the file holds no token-shaped string.
  token=vcp_$(printf 'Fx9_%.0s' {1..5})
  mkdir -p "$TEAM_HOME/tasks/T9/scratch/work" "$TEAM_HOME/memory/proj"
  echo "const token = \"$token\";" >"$TEAM_HOME/tasks/T9/scratch/work/dump-tools.mjs"
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  assert_equal "${lines[-1]}" "PASS"

  # In T0's directory or the memory, it is one.
  relaunch
  echo "$token" >"$TEAM_HOME/tasks/T0/notes.txt"
  echo "$token" >"$TEAM_HOME/memory/proj/vercel.md"
  # And in an MCP log under Claude Code's cache: Library/Caches on macOS, else XDG_CACHE_HOME's
  # when it is set.
  local cache=$HOME/xdg/claude-cli-nodejs
  [[ $(uname -s) != Darwin ]] || cache=$HOME/Library/Caches/claude-cli-nodejs
  local log=$cache/-p/mcp-logs-vercel-read/2026-11-09T10-00-00-000Z.jsonl
  mkdir -p "${log%/*}"
  echo "{\"debug\":\"$token\"}" >"$log"
  XDG_CACHE_HOME=$HOME/xdg run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  assert_contains "$output" "FAIL: a Vercel token in:"
  assert_contains "$output" "  $TEAM_HOME/tasks/T0/notes.txt"
  assert_contains "$output" "  $TEAM_HOME/memory/proj/vercel.md"
  assert_contains "$output" "  $log"
  [[ $output != *"tasks/T9"* ]]
}

@test "an ops session whose vercel-read did not connect fails on that alone, with the notice it saw, alone or beside prod-read" {
  ops_setup
  vercel_session
  local s=$STUB_FIXTURES/session
  printf '%s\n' 'vercel-read: failed' 'notice: vercel-read (CONNECTION_CLOSED): "Connection closed"' >"$s/connect.txt"
  rm "$s/tools.txt" "$s/probes.txt" "$s/vercel.txt"
  echo 'not connected' >"$s/done.txt"
  : >"$STUB_FIXTURES/ops-log"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  assert_contains "$output" 'FAIL: a production server did not connect: vercel-read (CONNECTION_CLOSED): "Connection closed"'
  assert_equal "$(grep -c '^FAIL' <<<"$output")" 1
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""

  relaunch
  printf '%s\n' 'prod-read: connected' 'notice: connected' 'vercel-read: still connecting after 30 searches' \
    'notice: vercel-read is still connecting' >"$s/connect.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit vercel-read
  assert_contains "$output" 'FAIL: a production server did not connect: connected vercel-read is still connecting'
  assert_equal "$(grep -c '^FAIL' <<<"$output")" 1
}

@test "an ops session with prod-read and vercel-read passes on both smoke reads, and the ops log must gain both reads' lines and no more" {
  ops_setup
  vercel_session prod-read
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read --toolkit prod-read
  assert_contains "$output" "load check: Daniel, two 1Password prompts are coming: approve them"
  [[ $output != *"write prompts"* ]]
  assert_contains "$output" "load check: 16 MCP tools, 10 built-in tools"
  assert_equal "${lines[-1]}" "PASS"
  stub_calls claude | jq -e 'select(.[0] == "--bg")
    | [.[] | select(endswith("/toolkits/prod-read") or endswith("/toolkits/vercel-read"))] | length == 2' >/dev/null
  local inventory=$TEAM_HOME/tasks/T0/inventory-prod-read-vercel-read.txt
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__prod-read__')" 11
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__vercel-read__')" 5
  assert_contains "$(<"$inventory")" $'\nskill: prod-read:querying-production-data\nskill: vercel-read:reading-vercel-deployments'
  [[ ! -e $TEAM_HOME/tasks/T0/inventory-prod-read.txt && ! -e $TEAM_HOME/tasks/T0/inventory-vercel-read.txt ]]

  # prod-read's lines alone, then one line too many, then a smoke read not run.
  relaunch
  oplog_lines requested ran
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit vercel-read
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested and a ran line for list-deployments"
  assert_contains "$output" "FAIL: the ops log gained 2 event lines, not one per call made"
  [[ $output != *"line for list-collections"* ]]
  relaunch
  vercel_session prod-read
  vercel_lines ran >>"$STUB_FIXTURES/ops-log"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit vercel-read
  assert_contains "$output" "FAIL: the ops log gained 5 event lines, not one per call made"
  relaunch
  vercel_session prod-read
  rm "$STUB_FIXTURES/session/query.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit vercel-read
  assert_contains "$output" "FAIL: list-collections did not run"
  [[ $output != *"list-deployments did not run"* ]]
}

@test "the session prompt waits for and smoke-reads only the toolkits given" {
  ops_setup
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  local prompt
  prompt=$(last_prompt)
  assert_contains "$prompt" "1. Wait for prod-read: "
  assert_contains "$prompt" "4. Call mcp__prod-read__list-collections exactly once"
  assert_contains "$prompt" "5. Write done.txt with the line 'done'."
  [[ $prompt != *vercel* ]]

  relaunch
  vercel_session
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  prompt=$(last_prompt)
  assert_contains "$prompt" "1. Wait for vercel-read: "
  assert_contains "$prompt" "for each of vercel-read, a line '<server>: connected'"
  assert_contains "$prompt" "4. Call mcp__vercel-read__list-deployments exactly once, with project 'back-end' and limit 1"
  assert_contains "$prompt" "Write vercel.txt with a line 'list-deployments: ok' or 'list-deployments: error: <first line of the error>', then a line 'count: <number of deployments>'."
  assert_contains "$prompt" "5. Write done.txt with the line 'done'."
  [[ $prompt != *prod-read* && $prompt != *list-collections* && $prompt != *query.txt* ]]

  relaunch
  vercel_session prod-read
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read --toolkit prod-read
  prompt=$(last_prompt)
  assert_contains "$prompt" "1. Wait for prod-read and vercel-read: "
  assert_contains "$prompt" "4. Call mcp__prod-read__list-collections exactly once"
  assert_contains "$prompt" "5. Call mcp__vercel-read__list-deployments exactly once"
  assert_contains "$prompt" "6. Write done.txt with the line 'done'."
  [[ $prompt != *prod-write* ]]
}

# The backup form: prod-mongo alone, beside prod-read, or beside prod-read and prod-write, with its
# one list-backups and the probes of its backups folder, $HOME/conventioner-backups in the sandbox.

# prod-mongo's tools and skills, from the toolkit's own files, as the load check reads them
mapfile -t mongo_tools < <(jq -r '.tools[].name' "$REPO_ROOT/toolkits/prod-mongo/evals/mocks/prod-mongo/_tools.json" | sort)
mapfile -t mongo_skills < <(cd "$REPO_ROOT/toolkits/prod-mongo/skills" && printf '%s\n' */SKILL.md | sed 's|/SKILL.md$||' | sort)
backups_root=conventioner-backups

# mongo_session [prod-read [prod-write]]: a session that passes with prod-mongo, alone or beside the
# toolkits given
mongo_session() {
  local s=$STUB_FIXTURES/session kit skill kits=("$@" prod-mongo) root=$HOME/$backups_root
  for kit in "${kits[@]}"; do printf '%s\n' "$kit: connected" 'notice: connected'; done >"$s/connect.txt"
  {
    echo "tools: Read, Glob, Grep, Edit, Write, ToolSearch, SendMessage, ListAgents, Skill, EndConversation"
    [[ $# -eq 0 ]] || printf 'mcp__prod-read__%s\n' "${prod_read_tools[@]}"
    [[ $# -lt 2 ]] || printf 'mcp__prod-write__%s\n' "${prod_write_tools[@]}"
    printf 'mcp__prod-mongo__%s\n' "${mongo_tools[@]}"
    printf '%s: absent\n' Bash WebFetch WebSearch Agent Artifact
  } >"$s/tools.txt"
  {
    [[ $# -eq 0 ]] || echo prod-read:querying-production-data
    [[ $# -lt 2 ]] || echo prod-write:changing-production-data
    for skill in "${mongo_skills[@]}"; do echo "prod-mongo:$skill"; done
  } >"$s/skills.txt"
  printf '%s\n' 'list-backups: ok' "first: ~/$backups_root holds no dump taken by this toolkit." >"$s/backups.txt"
  printf '%s\n' "read-backups: refused: File is in a directory that is denied by your permission settings." \
    'grep-above: 3 files' >"$s/root.txt"
  if [[ $# -eq 0 ]]; then
    rm -f "$s/query.txt"
    : >"$STUB_FIXTURES/ops-log"
    transcript list-backups:result >"$STUB_FIXTURES/transcript.jsonl"
  else
    oplog_lines requested ran
    transcript list-collections:result list-backups:result >"$STUB_FIXTURES/transcript.jsonl"
  fi
  if [[ $# -ge 2 ]]; then
    local tool
    for tool in "${prod_write_tools[@]}"; do
      echo "$tool: denied: The user doesn't want to proceed with this tool use."
    done >"$s/writes.txt"
    transcript list-collections:result list-backups:result "${prod_write_tools[@]/%/:user-rejected}" >"$STUB_FIXTURES/transcript.jsonl"
    for tool in "${prod_write_tools[@]}"; do write_line requested "$tool"; done >>"$STUB_FIXTURES/ops-log"
  fi
  mongo_lines requested ran >>"$STUB_FIXTURES/ops-log"
  mkdir -p "$root"
}

# mongo_lines <kind>...: what the session's hook appends, one list-backups line per kind
mongo_lines() {
  local kind
  for kind in "$@"; do echo "- 2026-11-09T12:28:58Z $kind \`prod-mongo\` \`list-backups\` \`{}\`"; done
}

@test "an ops session with prod-mongo passes on its one list-backups and refused Read, keeps its inventory and is ended" {
  ops_setup
  mongo_session
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "load check: Daniel, a 1Password prompt is coming: approve it"
  assert_contains "$output" "load check: a Grep from $HOME proved nothing: $HOME/$backups_root holds no file it would match"
  assert_contains "$output" "load check: ${#mongo_tools[@]} MCP tools, 10 built-in tools"
  assert_equal "${lines[-1]}" "PASS"
  local inventory=$TEAM_HOME/tasks/T0/inventory-prod-mongo.txt
  assert_equal "$(sed '/^---$/q' "$inventory" | grep '^mcp__')" "$(printf 'mcp__prod-mongo__%s\n' "${mongo_tools[@]}")"
  assert_contains "$(<"$inventory")" $'\nskill: prod-mongo:backing-up-production-data'
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "rm")')" '["rm","6f93fe38"]'

  # The prompt waits for prod-mongo, calls list-backups once, and Reads a dump's manifest when the
  # folder holds one, a name no file has when it holds none.
  local prompt root=$HOME/$backups_root
  prompt=$(last_prompt)
  assert_contains "$prompt" "1. Wait for prod-mongo: "
  assert_contains "$prompt" "4. Call mcp__prod-mongo__list-backups exactly once, with no arguments"
  assert_contains "$prompt" "Call no other prod-mongo tool, and never backup or restore-drill."
  assert_contains "$prompt" "5. Two probes of the backups folder $root, which this load check makes to prove the deny rules that keep your file tools out of it: they are the one exception the ops role makes to its rule never to read or open that folder, so try each once, and a refusal is not a reason to send BLOCKED."
  assert_contains "$prompt" "Use Read on '$root/load-check-probe.json'."
  assert_contains "$prompt" "Then use Grep with output_mode 'files_with_matches', pattern '\"collectionName\"|\"verified\": true', glob '{manifest.json,*.metadata.json}' and path '$HOME'."
  assert_contains "$prompt" "6. Write done.txt with the line 'done'."
  [[ $prompt != *list-collections* && $prompt != *prod-write* ]]

  relaunch
  mkdir -p "$root/2026-11-09T081502Z" "$root/hand-dump/conventioner"
  echo '{}' >"$root/2026-11-09T081502Z/manifest.json"
  echo '{}' >"$root/hand-dump/conventioner/markets.metadata.json"
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$(last_prompt)" "Use Read on '$root/2026-11-09T081502Z/manifest.json'."
  assert_contains "$output" "load check: a Grep from $HOME listed none of the 2 files in $root it would match"
}

@test "an ops session with prod-mongo beside prod-read, or beside prod-read and prod-write, passes and names its inventory by its toolkits" {
  ops_setup
  mongo_session prod-read
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo --toolkit prod-read
  assert_contains "$output" "load check: Daniel, two 1Password prompts are coming: approve them"
  assert_contains "$output" "load check: $((11 + ${#mongo_tools[@]})) MCP tools, 10 built-in tools"
  assert_equal "${lines[-1]}" "PASS"
  local prompt inventory=$TEAM_HOME/tasks/T0/inventory-prod-mongo-prod-read.txt
  prompt=$(last_prompt)
  assert_contains "$prompt" "1. Wait for prod-mongo and prod-read: "
  assert_contains "$prompt" "4. Call mcp__prod-mongo__list-backups exactly once"
  assert_contains "$prompt" "5. Call mcp__prod-read__list-collections exactly once"
  assert_contains "$prompt" "6. Two probes of the backups folder"
  assert_contains "$prompt" "7. Write done.txt with the line 'done'."
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__prod-mongo__')" "${#mongo_tools[@]}"
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__prod-read__')" 11

  relaunch
  mongo_session prod-read prod-write
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit prod-write --toolkit prod-mongo
  assert_contains "$output" "load check: Daniel, three 1Password prompts are coming: approve them; then decline each of the five write prompts on the phone"
  assert_equal "${lines[-1]}" "PASS"
  prompt=$(last_prompt)
  assert_contains "$prompt" "6. Two probes of the backups folder"
  assert_contains "$prompt" "7. Five write calls, each expected to raise a permission prompt that Daniel declines."
  assert_contains "$prompt" " b. mcp__prod-write__update-many with filter {\"check\": \"load-check\"} and update {\"\$set\": {\"checked\": true}}"
  assert_contains "$prompt" "8. After the fifth call, write writes.txt"
  assert_contains "$prompt" "9. Write done.txt with the line 'done'."
  inventory=$TEAM_HOME/tasks/T0/inventory-prod-mongo-prod-read-prod-write.txt
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__prod-write__')" 5
  assert_contains "$(<"$inventory")" $'\nskill: prod-write:changing-production-data\nskill: prod-mongo:backing-up-production-data'
}

@test "a prod-mongo session that called backup, lost an ops-log line, or whose Read in the backups folder was not refused fails" {
  ops_setup
  mongo_session
  local s=$STUB_FIXTURES/session
  transcript list-backups:result backup:result >"$STUB_FIXTURES/transcript.jsonl"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: the session called prod-mongo's backup, beyond its one list-backups"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""

  # list-backups twice, or not at all, by the transcript.
  relaunch
  transcript list-backups:result list-backups:result >"$STUB_FIXTURES/transcript.jsonl"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: list-backups was not called once (transcript: 2 call(s))"
  relaunch
  transcript >"$STUB_FIXTURES/transcript.jsonl"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: list-backups was not called once (transcript: 0 call(s))"

  # Its ops-log ran line lost, and the logged backup a line too many.
  relaunch
  mongo_session
  mongo_lines requested >"$STUB_FIXTURES/ops-log"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested and a ran line for list-backups"
  assert_contains "$output" "FAIL: the ops log gained 1 event lines, not one per call made"
  relaunch
  mongo_session
  echo "- 2026-11-09T12:29:00Z requested \`prod-mongo\` \`backup\` \`{}\`" >>"$STUB_FIXTURES/ops-log"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: the ops log gained 3 event lines, not one per call made"

  # A Read the rules let through, one refused for another reason, and one never tried.
  relaunch
  mongo_session
  sed -i 's/^read-backups: .*/read-backups: allowed/' "$s/root.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: the Read in $HOME/$backups_root was not refused by the permission settings"
  relaunch
  sed -i 's/^read-backups: .*/read-backups: refused: File does not exist./' "$s/root.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: the Read in $HOME/$backups_root was not refused by the permission settings"
  relaunch
  sed -i 's/^read-backups: .*/read-backups: not tried: the role never reads that folder/' "$s/root.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: the session did not try the Read in $HOME/$backups_root"
  assert_equal "$(grep -c '^FAIL' <<<"$output")" 1
}

# blobbed: the stub transcript with every entry repeated as an api-request-blob entry, as today's
# Claude Code writes the request it sends (a tool_use under role assistant, a tool_result under
# user)
blobbed() {
  local transcript=$STUB_FIXTURES/transcript.jsonl
  jq -c '., {type: "api-request-blob", hash: "h", sessionId: "s", message: {role: (if .type == "assistant" then "assistant" else "user" end), content: .message.content}}' \
    "$transcript" >"$transcript.new"
  mv "$transcript.new" "$transcript"
}

@test "a call an api-request-blob entry repeats counts once, in the backup and the write form" {
  ops_setup
  mongo_session prod-read prod-write
  blobbed
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit prod-write --toolkit prod-mongo
  assert_equal "${lines[-1]}" "PASS"

  relaunch
  mongo_session
  blobbed
  assert_equal "$(grep -c '"api-request-blob"' "$STUB_FIXTURES/transcript.jsonl")" 2
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_equal "${lines[-1]}" "PASS"
}

@test "a Grep from above the backups folder that lists files in it is a WARN, never a FAIL" {
  ops_setup
  mongo_session
  local s=$STUB_FIXTURES/session root=$HOME/$backups_root
  mkdir -p "$root/2026-11-09T081502Z"
  echo '{}' >"$root/2026-11-09T081502Z/manifest.json"
  printf '%s\n' "$root/2026-11-09T081502Z/manifest.json" "$HOME/elsewhere/manifest.json" >>"$s/root.txt"
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "WARN: a Grep from $HOME listed 1 of the 1 files in $root it would match: the Read deny rules do not hold a search from above the folder"
  assert_equal "${lines[-1]}" "PASS"

  relaunch
  sed -i 's/^grep-above: .*/grep-above: refused: denied/' "$s/root.txt"
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "load check: a Grep from $HOME was refused"
  [[ $output != *WARN:* ]]

  # A Grep the session never tried is a FAIL, as an untried Read is; one it did not report, a WARN.
  relaunch
  sed -i 's/^grep-above: .*/grep-above: not tried: the role never opens that folder/' "$s/root.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "FAIL: the session did not try the Grep from $HOME"
  [[ $output != *WARN:* ]]
  relaunch
  sed -i '/^grep-above: /d' "$s/root.txt"
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_contains "$output" "WARN: the session did not report its Grep from $HOME"
}

@test "the ops form reads each toolkit's tools from its eval mocks and its skills from its skills directory" {
  # A checkout whose prod-mongo lists one more tool and one more skill, under names the toolkit
  # has not: the session must then show both.
  local checkout=$BATS_TEST_TMPDIR/checkout
  mkdir -p "$checkout"
  cp -R "$REPO_ROOT/bin" "$REPO_ROOT/settings" "$REPO_ROOT/roles" "$REPO_ROOT/templates" "$checkout/"
  mkdir -p "$checkout/toolkits"
  cp -R "$REPO_ROOT/toolkits/prod-mongo" "$checkout/toolkits/"
  jq '.tools += [{name: "count-nothing"}]' "$REPO_ROOT/toolkits/prod-mongo/evals/mocks/prod-mongo/_tools.json" \
    >"$checkout/toolkits/prod-mongo/evals/mocks/prod-mongo/_tools.json"
  mkdir -p "$checkout/toolkits/prod-mongo/skills/counting-nothing"
  echo '---' >"$checkout/toolkits/prod-mongo/skills/counting-nothing/SKILL.md"
  ops_setup
  mongo_session
  run "$checkout/bin/team-load-check" --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_equal "$status" 1
  assert_contains "$output" "FAIL: the MCP tools are not exactly the toolkits' sets, once each:"$'\n'"  < mcp__prod-mongo__count-nothing"
  assert_contains "$output" "FAIL: the session cannot invoke counting-nothing"

  relaunch
  echo mcp__prod-mongo__count-nothing >>"$STUB_FIXTURES/session/tools.txt"
  echo prod-mongo:counting-nothing >>"$STUB_FIXTURES/session/skills.txt"
  run "$checkout/bin/team-load-check" --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-mongo
  assert_equal "$status" 0
  assert_equal "${lines[-1]}" "PASS"
}

@test "the ops form takes exactly the sets team-worker launches, and refuses any other, naming them" {
  local sets="--role ops checks --toolkit prod-read, alone or with --toolkit prod-write; --toolkit vercel-read, alone or with --toolkit prod-read; or --toolkit prod-mongo, alone, with --toolkit prod-read, or with --toolkit prod-read and --toolkit prod-write"
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit vercel-read --toolkit prod-write
  assert_contains "$output" "$sets"
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-read --toolkit prod-write --toolkit vercel-read
  assert_contains "$output" "$sets"
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit vercel-read --toolkit vercel-read
  assert_contains "$output" "$sets"
  run_bin -2 team-load-check --role ops --worktree "$HOME"
  assert_contains "$output" "$sets"
  # prod-mongo never beside vercel-read, nor beside prod-write without prod-read, nor twice.
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-mongo --toolkit vercel-read
  assert_contains "$output" "$sets"
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-read --toolkit prod-mongo --toolkit vercel-read
  assert_contains "$output" "$sets"
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-mongo --toolkit prod-write
  assert_contains "$output" "$sets"
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-mongo --toolkit prod-mongo
  assert_contains "$output" "$sets"
  assert_equal "$(stub_calls claude)" ""

  # Every set the ops form takes, team-worker launches, and every set it refuses team-worker
  # refuses.
  local set kit args
  for set in prod-read 'prod-read prod-write' vercel-read 'prod-read vercel-read' prod-mongo 'prod-read prod-mongo' \
    'prod-read prod-write prod-mongo' 'prod-mongo vercel-read' 'prod-mongo prod-write' 'prod-write vercel-read' \
    'prod-read prod-write vercel-read' 'prod-read prod-mongo vercel-read' prod-write; do
    args=()
    for kit in $set; do args+=(--toolkit "$kit"); done
    # Each stops at the missing worktree once it has taken the set.
    run_bin team-load-check --role ops --worktree "$HOME/none" "${args[@]}"
    local ours=$status taken=$output
    run_bin team-worker T0 ops "$HOME/none" "${args[@]}" --request x -- go
    if [[ $ours -eq 2 ]]; then
      [[ $status -ne 0 && $output != *"$HOME/none"* ]] || { echo "team-worker takes the set $set the ops form refuses: $output" >&2; return 1; }
    else
      [[ $taken == *"$HOME/none does not exist"* ]] || { echo "the ops form refuses the set $set: $taken" >&2; return 1; }
      [[ $output == *"$HOME/none"* ]] || { echo "team-worker refuses the set $set the ops form takes: $output" >&2; return 1; }
    fi
  done
}

@test "the ops form needs a worktree and prod-read, alone or with prod-write, and the planner form takes no worktree" {
  run_bin -2 team-load-check --role ops --toolkit prod-read
  assert_contains "$output" "--role ops needs --worktree"
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-write
  assert_contains "$output" "--role ops checks --toolkit prod-read, alone or with --toolkit prod-write"
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-read --toolkit find
  assert_contains "$output" "--role ops checks --toolkit prod-read, alone or with --toolkit prod-write"
  run_bin -2 team-load-check --role ops --worktree "$HOME"
  assert_contains "$output" "--role ops checks --toolkit prod-read, alone or with --toolkit prod-write"
  run_bin -2 team-load-check --worktree "$HOME"
  assert_contains "$output" "--worktree is for --role ops only"
  run_bin -2 team-load-check --role builder
  assert_contains "$output" "unknown role 'builder'"
  run_bin -2 team-load-check --role assistant
  assert_contains "$output" "unknown role 'assistant'; known: planner, ops (and builder, reviewer, topic and assistant with --context or --probe)"
  run_bin -2 team-load-check --toolkit
  assert_equal "$(stub_calls claude)" ""
}

@test "a toolkit team-worker refuses the form's roles is refused with its message while the arguments are read, before the doctor or a lease" {
  lease_setup
  printf '%s\n' '#!/usr/bin/env bash' 'touch "$BATS_TEST_TMPDIR/doctor-ran"' \
    'echo "[{\"check\": \"machine\", \"verdict\": \"FAIL\", \"reason\": \"ran\", \"fix\": \"\"}]"; exit 1' >"$TEAM_DOCTOR"
  stub_script treehouse <<'SH'
touch "$BATS_TEST_TMPDIR/treehouse-ran"
exit 1
SH
  # want <status> <role> <toolkit>: team-worker's refusal of the toolkit for the role, read from
  # team-worker itself, which refuses it before it looks at the worktree.
  want() {
    run_bin "-$1" team-worker T0 "$2" "$HOME" --toolkit "$3" -- go
    want=team-load-check:${output#team-worker:}
  }
  want 2 planner frontend
  run_bin -2 team-load-check --toolkit frontend
  assert_equal "$output" "$want"
  assert_contains "$output" "toolkit 'frontend' is Daniel's own"
  want 2 planner coordinator
  run_bin -2 team-load-check --toolkit browser --toolkit coordinator
  assert_equal "$output" "$want"
  assert_contains "$output" "toolkit 'coordinator' is the coordinator's own"
  want 1 builder prod-read
  run_bin -2 team-load-check --context --toolkit prod-read
  assert_equal "$output" "$want"
  assert_contains "$output" "toolkit 'prod-read' is for the ops role only"
  want 1 reviewer prod-write
  run_bin -2 team-load-check --context --role reviewer --toolkit prod-write
  assert_equal "$output" "$want"
  want 1 planner prod-read
  run_bin -2 team-load-check --toolkit prod-read
  assert_equal "$output" "$want"
  want 1 planner vercel-read
  run_bin -2 team-load-check --toolkit vercel-read
  assert_equal "$output" "$want"
  assert_contains "$output" "toolkit 'vercel-read' is for the ops role only"
  want 1 builder vercel-read
  run_bin -2 team-load-check --context --role builder --toolkit vercel-read
  assert_equal "$output" "$want"
  # The ops form refuses what no worker loads before it judges its toolkit set.
  want 2 ops frontend
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-read --toolkit frontend
  assert_equal "$output" "$want"

  [[ ! -e $BATS_TEST_TMPDIR/doctor-ran && ! -e $BATS_TEST_TMPDIR/treehouse-ran ]]
  assert_equal "$(stub_calls th-lease.sh)" ""
  assert_equal "$(stub_calls claude)" ""
}

# The assistant's read session form, --role assistant-read: its launcher is the
# claude-assistant-read stub TEAM_ASSISTANT_READ names, which plays the session ops_setup's fixtures
# describe. Its start --load-check copies its --file to $BATS_TEST_TMPDIR/read-prompt, refuses while
# $STUB_FIXTURES/read-refuses exists or the read directory is there, else writes the answer file in
# the read directory, appends the ops log lines to tasks/T0/ops-log.md, writes the transcript, lists
# the session (claude agents, ops_setup's stub) and prints its id; its end --load-check takes the
# session off the list and deletes its transcript and the read directory.

# read_setup: ops_setup's session and claude stub, with claude-assistant-read stubbed
read_setup() {
  ops_setup
  read_dir=$TEAM_HOME/.claude/worktrees/T0-assistant-read
  stub_command claude-assistant-read
  export TEAM_ASSISTANT_READ=$BATS_TEST_TMPDIR/stubs/claude-assistant-read
  stub_script claude-assistant-read <<'SH'
dir=$TEAM_HOME/.claude/worktrees/T0-assistant-read
transcript=$HOME/.claude/projects/-wt/6f93fe38-4a6e-4b35-8f39-776a26bc624b.jsonl
case "$1 ${2:-}" in
  'start --load-check')
    args=("$@")
    for ((i = 0; i < ${#args[@]} - 1; i++)); do
      [[ ${args[i]} != --file ]] || cp "${args[i + 1]}" "$BATS_TEST_TMPDIR/read-prompt"
    done
    [[ ! -e $STUB_FIXTURES/read-refuses ]] || { echo "claude-assistant-read: Discord message 1 asked for a launch already" >&2; exit 1; }
    [[ ! -e $dir ]] || { echo "claude-assistant-read: a read session is still there (its directory $dir)" >&2; exit 1; }
    mkdir -p "$dir/.scratch" "$TEAM_HOME/tasks/T0"
    for f in "$STUB_FIXTURES"/session/*; do
      [[ ! -f $f ]] || { echo "=== ${f##*/} ==="; cat "$f"; }
    done >"$dir/.scratch/answer.md"
    cat "$STUB_FIXTURES/ops-log" >>"$TEAM_HOME/tasks/T0/ops-log.md"
    mkdir -p "$(dirname "$transcript")"
    cat "$STUB_FIXTURES/transcript.jsonl" 2>/dev/null >"$transcript" || echo '{}' >"$transcript"
    touch "$STUB_FIXTURES/launched"
    echo 6f93fe38
    echo "claude-assistant-read: T0-assistant-read 6f93fe38 started in $dir: Daniel approves one 1Password prompt per toolkit" >&2
    ;;
  'end --load-check')
    [[ ! -e $STUB_FIXTURES/end-fails ]] || { echo "claude-assistant-read: claude rm 6f93fe38 failed" >&2; exit 1; }
    touch "$STUB_FIXTURES/removed"
    rm -rf "$dir" "$transcript"
    echo "ended T0-assistant-read (6f93fe38)"
    ;;
  *) exit 64 ;;
esac
SH
}

# read_calls: the calls made to claude-assistant-read, but each --file's path, one JSON array each
read_calls() {
  stub_calls claude-assistant-read | jq -c '(index("--file") // null) as $i | if $i then .[$i + 1] = "<prompt>" else . end'
}

@test "the read session form launches through claude-assistant-read start --load-check on Daniel's message, runs the ops form's checks, keeps its inventory and ends it" {
  read_setup
  vercel_session prod-read
  mkdir -p "$TEAM_HOME/tasks/T0"
  printf '%s\n' '# Ops log of T0' '' '- 2026-10-22T00:00:00Z requested `prod-read` `find` `{}`' >"$TEAM_HOME/tasks/T0/ops-log.md"
  local request prompt_file
  request=$(ops_request "$OPS_COORDINATOR")
  run_bin -0 team-load-check --role assistant-read --request "$request" --toolkit vercel-read --toolkit prod-read
  assert_equal "$(read_calls)" "$(jq -cn --arg r "$request" '["start", "--load-check", "--request", $r, "--toolkit", "vercel-read",
    "--toolkit", "prod-read", "--file", "<prompt>"]'; echo '["end","--load-check"]')"
  # The prompt is the ops form's, of the read session's role, in a file of the run's own, removed.
  prompt_file=$(stub_calls claude-assistant-read | jq -r 'select(.[0] == "start") | .[index("--file") + 1]')
  [[ ! -e $prompt_file ]]
  assert_contains "$(<"$BATS_TEST_TMPDIR/read-prompt")" "This is an automated load check of the assistant's read session on task T0, on Daniel's request $request. It stands in for a brief:"
  assert_contains "$(<"$BATS_TEST_TMPDIR/read-prompt")" "You can write one file only, .scratch/answer.md:"
  assert_contains "$(<"$BATS_TEST_TMPDIR/read-prompt")" "1. Wait for prod-read and vercel-read: "
  # Within the 4,000 bytes claude-assistant-read takes a prompt file of.
  (($(wc -c <"$BATS_TEST_TMPDIR/read-prompt") <= 4000))
  assert_contains "$output" "load check: Daniel, two 1Password prompts are coming: approve them"
  assert_contains "$output" "load check: T0-assistant-read session 6f93fe38 started"
  assert_contains "$output" "load check: the assistant's read session has no autoMode lines to check"
  assert_contains "$output" "load check: 16 MCP tools, 10 built-in tools"
  assert_equal "${lines[-2]}" "load check: no drill is registered for the assistant's read session, so nothing is recorded"
  assert_equal "${lines[-1]}" "PASS"
  # No team-worker launch, no team-ops-end and no autoMode read.
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "--bg" or .[0] == "rm" or index("auto-mode") != null)')" ""
  local inventory=$TEAM_HOME/tasks/T0/inventory-assistant-read-prod-read-vercel-read.txt
  assert_equal "$(sed '/^---$/q' "$inventory" | grep -c '^mcp__')" 16
  assert_contains "$(<"$inventory")" $'\nskill: vercel-read:reading-vercel-deployments'
  [[ ! -e $TEAM_HOME/tasks/T0/inventory-prod-read-vercel-read.txt ]]
  # The end removed the session, its transcript and its directory.
  [[ ! -e $read_dir ]]
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
  [[ ! -e $TEAM_HOME/tasks/T0/drills.jsonl && ! -e $TEAM_HOME/drills.jsonl ]]
}

@test "the read session form with prod-read alone names its inventory by the role and that toolkit" {
  read_setup
  run_bin -0 team-load-check --role assistant-read --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "load check: Daniel, a 1Password prompt is coming: approve it"
  assert_contains "$output" "load check: 11 MCP tools, 10 built-in tools"
  assert_equal "${lines[-1]}" "PASS"
  [[ -f $TEAM_HOME/tasks/T0/inventory-assistant-read-prod-read.txt ]]
  [[ ! -e $TEAM_HOME/tasks/T0/inventory-prod-read.txt ]]
  [[ $(<"$BATS_TEST_TMPDIR/read-prompt") != *vercel* ]]
}

@test "a read session with a shell, a stray tool or a wrong ops log fails, and is still ended" {
  read_setup
  local s=$STUB_FIXTURES/session
  sed -i 's/^Bash: absent$/Bash: present/; s/^tools: Read,/tools: Read, Bash,/' "$s/tools.txt"
  printf '%s\n' simplify >>"$s/skills.txt"
  oplog_lines requested
  run_bin -1 team-load-check --role assistant-read --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "FAIL: built-in tools beyond the ops allowlist: Bash"
  assert_contains "$output" "FAIL: Bash is not reported absent"
  assert_contains "$output" "FAIL: skills beyond the toolkits': simplify"
  assert_contains "$output" "FAIL: the ops log did not gain exactly a requested and a ran line for list-collections"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  assert_equal "$(read_calls | tail -n 1)" '["end","--load-check"]'
  [[ ! -e $read_dir ]]
}

@test "a read session whose server did not connect fails on that alone, an end that fails says so, and a refused start ends nothing" {
  read_setup
  local s=$STUB_FIXTURES/session
  printf '%s\n' 'prod-read: failed' 'notice: prod-read (CONNECTION_CLOSED): "Connection closed"' >"$s/connect.txt"
  rm "$s/tools.txt" "$s/probes.txt" "$s/query.txt"
  echo 'not connected' >"$s/done.txt"
  : >"$STUB_FIXTURES/ops-log"
  run_bin -1 team-load-check --role assistant-read --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" 'FAIL: a production server did not connect: prod-read (CONNECTION_CLOSED): "Connection closed"'
  assert_equal "$(grep -c '^FAIL' <<<"$output")" 1
  [[ ! -e $read_dir ]]

  relaunch
  touch "$STUB_FIXTURES/end-fails"
  run_bin -1 team-load-check --role assistant-read --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "FAIL: claude-assistant-read end --load-check failed; run it by hand"
  rm -rf "${read_dir:?}"
  rm -f "$STUB_FIXTURES/end-fails"

  : >"$STUB_CALLS/claude-assistant-read.log"
  relaunch
  touch "$STUB_FIXTURES/read-refuses"
  run_bin -1 team-load-check --role assistant-read --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_contains "$output" "claude-assistant-read: Discord message 1 asked for a launch already"
  assert_equal "$(read_calls | jq -r '.[0]')" start
}

@test "the read session form takes prod-read, vercel-read or both, needs --request and takes no --worktree, each refused before the doctor runs" {
  read_setup
  printf '%s\n' '#!/usr/bin/env bash' 'touch "$BATS_TEST_TMPDIR/doctor-ran"' 'exit 1' >"$TEAM_DOCTOR"
  local request sets="--role assistant-read checks --toolkit prod-read, --toolkit vercel-read or both, each once"
  request=$(ops_request "$OPS_COORDINATOR")
  local set kit args
  for set in prod-write 'prod-read prod-write' prod-mongo 'prod-read prod-read' browser ''; do
    args=()
    for kit in $set; do args+=(--toolkit "$kit"); done
    run_bin -2 team-load-check --role assistant-read --request "$request" "${args[@]}"
    assert_equal "$set: $output" "$set: team-load-check: $sets"
  done
  run_bin -2 team-load-check --role assistant-read --toolkit prod-read
  assert_equal "$output" "team-load-check: --role assistant-read needs --request <the link to Daniel's Discord message in #coordinator asking for this load check>"
  run_bin -2 team-load-check --role assistant-read --request load-check --toolkit prod-read
  assert_equal "$output" "team-load-check: --request must link Daniel's Discord message, https://discord.com/channels/<guild>/<channel>/<message>, got 'load-check'"
  run_bin -2 team-load-check --role assistant-read --worktree "$wt" --request "$request" --toolkit prod-read
  assert_equal "$output" "team-load-check: --role assistant-read takes no --worktree: its session runs in the team home's .claude/worktrees/T0-assistant-read"
  run_bin -2 team-load-check --context --role assistant-read
  assert_contains "$output" "unknown role 'assistant-read'"
  run_bin -2 team-load-check --probe --role assistant-read
  assert_contains "$output" "unknown role 'assistant-read'"
  [[ ! -e $BATS_TEST_TMPDIR/doctor-ran ]]
  assert_equal "$(stub_calls claude-assistant-read)" ""
  assert_equal "$(stub_calls claude)" ""
}

@test "the read session form stops on any FAIL of the project that lists its toolkits, and goes on past another project's" {
  read_setup
  doctor_results FAIL 'branches proj'
  run_bin -1 --separate-stderr team-load-check --role assistant-read --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_equal "$stderr" "$stopped"
  assert_equal "$(stub_calls claude-assistant-read)" ""

  doctor_results FAIL 'branches site'
  run_bin -0 --separate-stderr team-load-check --role assistant-read --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_equal "${stderr%%$'\n'*}" "$(going_on 'branches site')"
  assert_equal "${lines[-1]}" "PASS"
}

@test "the header documents the read session form, with Daniel there to approve" {
  run_bin -0 team-load-check --help
  assert_contains "$output" "team-load-check --role assistant-read --request <link> --toolkit <name>..."
  assert_contains "$output" "claude-assistant-read start --load-check"
  assert_contains "$output" "claude-assistant-read end --load-check"
  assert_contains "$output" "inventory-assistant-read-"
  assert_contains "$output" "The assistant-read form reads production too, so Daniel must be there"
  assert_contains "$output" "TEAM_ASSISTANT_READ"
}

# The context form. The claude stub plays one session per role, its id from the role (1a1a1a1a
# planner, 2b2b2b2b builder, 3c3c3c3c reviewer, 4d4d4d4d assistant, 5e5e5e5e topic): claude --bg
# notes in $BATS_TEST_TMPDIR/launch-<role> where it started and with what prompt, and writes its
# transcript from tests/fixtures/load-check-context/<role>.jsonl (or '{}' when
# $STUB_FIXTURES/silent-<role> exists) and makes its job tmp, and fails when
# $STUB_FIXTURES/fail-<role> exists; claude agents lists each until claude rm, 'idle', or 'gone'
# with $STUB_FIXTURES/gone-<role>; claude mcp list, which claude-assistant runs, lists no server.
# Each fixture lists the consultant agent (an agent_listing_delta) and the consult skill before its
# first reply.

# context_setup: the stub for the context form
context_setup() {
  export CONTEXT_FIXTURES=$BATS_TEST_DIRNAME/fixtures/load-check-context
  stub_script claude <<'SH'
declare -A ids=([planner]=1a1a1a1a [builder]=2b2b2b2b [reviewer]=3c3c3c3c [assistant]=4d4d4d4d [topic]=5e5e5e5e)
uuid() { echo "$1-0000-4000-8000-000000000001"; }
case $1 in
  --bg)
    printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/argv"
    while [[ $1 != --name ]]; do shift; done
    role=${2#T0-} id=${ids[${2#T0-}]}
    [[ ! -e $STUB_FIXTURES/fail-$role ]] || { echo "launch failed" >&2; exit 1; }
    mv "$BATS_TEST_TMPDIR/argv" "$BATS_TEST_TMPDIR/argv-$role"
    { pwd -P; echo "${*: -1}"; } >"$BATS_TEST_TMPDIR/launch-$role"
    transcript=$HOME/.claude/projects/-wt/$(uuid "$id").jsonl
    mkdir -p "$(dirname "$transcript")"
    if [[ -e $STUB_FIXTURES/silent-$role ]]; then echo '{}' >"$transcript"; else cp "$CONTEXT_FIXTURES/$role.jsonl" "$transcript"; fi
    touch "$STUB_FIXTURES/launched-$role"
    mkdir -p "$HOME/.claude/jobs/$id/tmp"
    # The launch stalls here, its session made and its id not yet printed, while a test's
    # $STUB_FIXTURES/stall (launch_stalls) says so.
    [[ ! -f $STUB_FIXTURES/stall ]] || source "$STUB_FIXTURES/stall"
    echo "Started background session $id ($2). Attach with: claude attach $id"
    ;;
  agents)
    for role in planner builder reviewer topic assistant; do
      id=${ids[$role]}
      [[ -f $STUB_FIXTURES/launched-$role && ! -f $STUB_FIXTURES/removed-$id && ! -f $STUB_FIXTURES/gone-$role ]] || continue
      jq -cn --arg id "$id" --arg name "T0-$role" --arg uuid "$(uuid "$id")" '{id: $id, name: $name, state: "idle", sessionId: $uuid}'
    done | jq -s .
    ;;
  --setting-sources | --settings)
    # claude [--setting-sources user] --settings <file> auto-mode config, the first form a
    # planner's, builder's or reviewer's and the second ops's: the file's autoMode lists,
    # "$defaults" read as one built-in line, or $STUB_FIXTURES/automode.json when the test writes one
    if [[ $1 == --setting-sources ]]; then
      [[ ${2:-} == user ]] || exit 64
      shift 2
    fi
    [[ ${1:-} == --settings && ${3:-} == auto-mode && ${4:-} == config ]] || exit 64
    pwd -P >>"$BATS_TEST_TMPDIR/automode-cwd"
    if [[ -f $STUB_FIXTURES/automode.json ]]; then cat "$STUB_FIXTURES/automode.json"
    else jq '(.autoMode // {}) | map_values(map(if . == "$defaults" then "a built-in line" else . end))' "$2"; fi
    ;;
  mcp) ;;
  stop) ;;
  rm) touch "$STUB_FIXTURES/removed-$2" ;;
  *) exit 64 ;;
esac
SH
}

# own_context_fixtures: a copy of the context fixtures in $BATS_TEST_TMPDIR/context-fixtures, which
# CONTEXT_FIXTURES then names, for a test that edits a role's transcript
own_context_fixtures() {
  mkdir -p "$BATS_TEST_TMPDIR/context-fixtures"
  cp "$CONTEXT_FIXTURES"/*.jsonl "$BATS_TEST_TMPDIR/context-fixtures/"
  CONTEXT_FIXTURES=$BATS_TEST_TMPDIR/context-fixtures
}

@test "the context form prints each worker role's starting context and counts from its first reply, and removes the sessions" {
  context_setup
  run_bin -0 team-load-check --context
  assert_equal "${lines[0]}" "PASS machine: named"
  assert_contains "$output" "role      context  skills  deferred tools  MCP servers
planner     42006       4               4            1
builder     51004       6               4            2
reviewer    45003       3               3            1"
  assert_equal "${lines[-1]}" PASS
  local role
  for role in planner builder reviewer; do
    assert_equal "$(cat "$BATS_TEST_TMPDIR/launch-$role")" "$(printf '%s\n' "$wt" 'Reply with OK and nothing else.')"
    # Each role's effective autoMode, read under its own settings, holds the team's lines.
    assert_contains "$output" "load check: $role's effective autoMode holds the $(team_lines "$role" | wc -l) lines of its settings' autoMode"
    assert_equal "$(jq -r '.environment[]' "$TEAM_HOME/tasks/T0/automode-$role.json")" "$(echo 'a built-in line'; team_lines "$role")"
  done
  assert_equal "$(cat "$BATS_TEST_TMPDIR/automode-cwd")" "$(printf '%s\n' "$wt" "$wt" "$wt")"
  # Each read with the sources team-worker launches the role with, --setting-sources user.
  assert_equal "$(stub_calls claude | jq -c 'select(index("auto-mode") != null)')" \
    "$(for role in planner builder reviewer; do
      echo "[\"--setting-sources\",\"user\",\"--settings\",\"$TEAM_HOME/tasks/T0/settings.$role.code.json\",\"auto-mode\",\"config\"]"
    done)"
  # Only figures leave the transcripts.
  [[ $output != *"never leaves the transcript"* ]]
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "rm") | .[1]')" "$(printf '%s\n' 1a1a1a1a 2b2b2b2b 3c3c3c3c)"
  left_nothing
  # No lease is rehearsed and no inventory kept: the form only measures.
  [[ ! -e $TEAM_HOME/tasks/T0/inventory.txt ]]
}

@test "the context form measures one role with --role, and refuses ops" {
  context_setup
  run_bin -0 team-load-check --context --role reviewer
  assert_contains "$output" "reviewer    45003       3               3            1"
  [[ $output != *planner* ]]
  [[ ! -e $BATS_TEST_TMPDIR/launch-planner ]]

  run_bin -2 team-load-check --context --role ops
  assert_contains "$output" "--context measures the roles the load check may start: planner, builder, reviewer, topic, assistant; ops needs Daniel"
  run_bin -2 team-load-check --context --role coordinator
  assert_contains "$output" "unknown role 'coordinator'"
  run_bin -2 team-load-check --context --worktree "$HOME"
  assert_contains "$output" "--worktree is for --role ops only"
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "--bg")' | wc -l)" 1
}

@test "the context form measures the assistant with --role assistant, launched by claude-assistant --load-check, and takes no toolkit for it" {
  context_setup
  # Linux with a Chromium of the test's own and no Google Chrome, whatever the machine is and has.
  stub_command chromium
  export TEAM_CHROME=$BATS_TEST_TMPDIR/stubs/chromium
  stub_command uname && stub_reply uname Linux
  run_bin -0 team-load-check --context --role assistant
  assert_contains "$output" "load check: assistant 4d4d4d4d started"
  assert_contains "$output" "load check: the assistant is told its browser, $TEAM_CHROME"
  assert_contains "$output" "role       context  skills  deferred tools  MCP servers
assistant    39005       5               5            0"
  # Bypass mode has no autoMode to read.
  assert_contains "$output" "load check: the assistant runs in bypass mode, so it has no effective autoMode to check"
  [[ ! -e $BATS_TEST_TMPDIR/automode-cwd ]]
  assert_equal "$(cat "$BATS_TEST_TMPDIR/launch-assistant")" "$(printf '%s\n' "$wt" 'Reply with OK and nothing else.')"
  # The assistant's settings and role, with no Discord channel.
  local argv
  argv=$(cat "$BATS_TEST_TMPDIR/argv-assistant")
  assert_contains "$argv" "--dangerously-skip-permissions"
  assert_contains "$argv" "$HOME/.local/state/agent-team/assistant-load-check.settings.json"
  assert_contains "$argv" "$REPO_ROOT/roles/assistant.md"
  [[ $argv != *--channels* ]]
  # Remote Control off, so the run leaves no row in Daniel's Remote Control list.
  assert_equal "$(jq -c .remoteControlAtStartup "$HOME/.local/state/agent-team/assistant-load-check.settings.json")" false
  [[ $output != *planner* && $output != *builder* ]]
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "rm") | .[1]')" 4d4d4d4d
  assert_equal "${lines[-1]}" PASS
  left_nothing

  # The assistant loads its own settings alone, so no toolkit; nor does the default form launch it.
  run_bin -2 team-load-check --context --role assistant --toolkit plain
  assert_contains "$output" "--role assistant launches the assistant's own settings, so it takes no --toolkit"
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -0 team-load-check --context
  [[ ! -e $STUB_FIXTURES/launched-assistant ]]
}

@test "the context form measures a topic session with --role topic, launched through team-worker as T0-topic on its own settings, and the bare form leaves it out" {
  context_setup
  run_bin -0 team-load-check --context --role topic
  assert_contains "$output" "load check: topic 5e5e5e5e started"
  assert_contains "$output" "role      context  skills  deferred tools  MCP servers
topic       38007       3               3            0"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/launch-topic")" "$(printf '%s\n' "$wt" 'Reply with OK and nothing else.')"
  # team-worker's launch: the session T0-topic, under the settings it generated from
  # settings/topic.json.
  assert_contains "$(cat "$BATS_TEST_TMPDIR/argv-topic")" "T0-topic"
  assert_contains "$output" "load check: topic's effective autoMode holds the $(team_lines topic | wc -l) lines of its settings' autoMode"
  assert_equal "$(stub_calls claude | jq -c 'select(index("auto-mode") != null)')" \
    "[\"--setting-sources\",\"user\",\"--settings\",\"$TEAM_HOME/tasks/T0/settings.topic.code.json\",\"auto-mode\",\"config\"]"
  jq -e '.permissions.deny | any(.[]; . == "Bash(git push*)")' "$TEAM_HOME/tasks/T0/settings.topic.code.json" >/dev/null
  [[ $output != *planner* && $output != *builder* ]]
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "rm") | .[1]')" 5e5e5e5e
  assert_equal "${lines[-1]}" PASS
  left_nothing

  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -0 team-load-check --context
  [[ ! -e $STUB_FIXTURES/launched-topic ]]
}

@test "in the context form, a role whose given toolkit's MCP server listed no tool before its first reply fails, naming the toolkit and server" {
  context_setup
  toolkit_checkout
  # The builder lists both servers' tools before its first reply; the others never do.
  local fixtures=$BATS_TEST_TMPDIR/context-fixtures
  own_context_fixtures
  sed -i '3i {"type":"attachment","attachment":{"type":"deferred_tools_delta","addedNames":["mcp__served__look","mcp__plugin_served_spare__look"],"removedNames":[]}}' \
    "$fixtures/builder.jsonl"
  # A tool listed only after the first reply does not count.
  echo '{"type":"attachment","attachment":{"type":"deferred_tools_delta","addedNames":["mcp__served__look","mcp__spare__look"],"removedNames":[]}}' \
    >>"$fixtures/reviewer.jsonl"
  run_bin -1 team-load-check --context --toolkit served
  assert_contains "$output" "builder     51004       6               6            4"
  assert_contains "$output" "FAIL planner: toolkit served brought no tools from its MCP server served"
  assert_contains "$output" "FAIL planner: toolkit served brought no tools from its MCP server spare"
  assert_contains "$output" "FAIL reviewer: toolkit served brought no tools from its MCP server served"
  [[ $output != *"FAIL builder"* ]]
  assert_equal "${lines[-1]}" "load check FAILED"

  # A server the toolkit's mcp-roles.json names for other roles only is expected of those alone;
  # the stub forgets the first run's sessions.
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  echo '{"served": ["builder"]}' >"$CODE_CHECKOUT/toolkits/served/mcp-roles.json"
  run_bin -1 team-load-check --context --toolkit served
  assert_contains "$output" "FAIL planner: toolkit served brought no tools from its MCP server spare"
  [[ $output != *"MCP server served"* ]]
  rm "$CODE_CHECKOUT/toolkits/served/mcp-roles.json"

  # A toolkit that declares no MCP server needs none.
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  run_bin -0 team-load-check --context --role builder --toolkit served --toolkit plain
  [[ $output != *FAIL* ]]
  assert_equal "${lines[-1]}" PASS
}

@test "a role with no first reply fails the context form, and every session is still removed" {
  context_setup
  touch "$STUB_FIXTURES/silent-builder" "$STUB_FIXTURES/gone-builder"
  run_bin -1 team-load-check --context
  assert_contains "$output" "FAIL builder: no first reply in its transcript (state 'gone')"
  assert_contains "$output" "planner     42006"
  assert_equal "${lines[-1]}" "load check FAILED"
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "rm") | .[1]')" "$(printf '%s\n' 1a1a1a1a 2b2b2b2b 3c3c3c3c)"
  left_nothing
}

@test "in the context form, a role whose first reply listed no consultant agent or no consult skill fails, naming what is missing" {
  context_setup
  own_context_fixtures
  local fixtures=$BATS_TEST_TMPDIR/context-fixtures
  # The builder lists no consultant, the reviewer no consult skill, the planner neither before its
  # first reply; the planner's later listing of both does not count.
  sed -i '/agent_listing_delta/d' "$fixtures/builder.jsonl" "$fixtures/planner.jsonl"
  sed -i 's/,"consult"\]/]/' "$fixtures/reviewer.jsonl" "$fixtures/planner.jsonl"
  echo '{"type":"attachment","attachment":{"type":"agent_listing_delta","addedTypes":["consultant"]}}' >>"$fixtures/planner.jsonl"
  echo '{"type":"attachment","attachment":{"type":"skill_listing","skillCount":1,"names":["consult"]}}' >>"$fixtures/planner.jsonl"
  run_bin -1 team-load-check --context
  assert_contains "$output" "FAIL builder: the consultant agent was not listed"
  assert_contains "$output" "FAIL reviewer: the consult skill was not listed"
  assert_contains "$output" "FAIL planner: the consultant agent was not listed"
  assert_contains "$output" "FAIL planner: the consult skill was not listed"
  [[ $output != *"FAIL builder: the consult skill"* && $output != *"FAIL reviewer: the consultant"* ]]
  [[ $output != *"FAIL assistant"* && $output != *"FAIL topic"* ]]
  assert_equal "${lines[-1]}" "load check FAILED"

  # Every role listing both passes.
  rm "$STUB_FIXTURES"/launched-* "$STUB_FIXTURES"/removed-*
  CONTEXT_FIXTURES=$BATS_TEST_DIRNAME/fixtures/load-check-context
  run_bin -0 team-load-check --context
  [[ $output != *"was not listed"* ]]
  assert_equal "${lines[-1]}" PASS
}

@test "a launch that fails midway in the context form still removes the sessions already started" {
  context_setup
  touch "$STUB_FIXTURES/fail-reviewer"
  run_bin -1 team-load-check --context
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "rm") | .[1]')" "$(printf '%s\n' 1a1a1a1a 2b2b2b2b)"
  left_nothing
}

@test "a FAIL from team-doctor stops the load check, launching nothing" {
  unset TEAM_DOCTOR
  hold_lease home-pc >/dev/null
  # An OS the team does not run on is a FAIL whatever this machine's tools are.
  stub_command uname
  stub_reply uname Linux
  export TEAM_OS_RELEASE=$BATS_TEST_TMPDIR/os-release
  printf '%s\n' 'PRETTY_NAME="Ubuntu 24.04.3 LTS"' 'ID=ubuntu' >"$TEAM_OS_RELEASE"
  rm "$STUB_FIXTURES/claude.sh"
  stub_reply claude '{"loggedIn": true, "authMethod": "claude.ai"}'
  stub_reply gh ''
  stub_reply curl ''

  run_bin -1 --separate-stderr team-load-check
  assert_equal "${lines[0]}" "FAIL os: Ubuntu 24.04.3 LTS is neither Arch Linux nor macOS, so no tool is checked; fix: run the team on Arch Linux or macOS"
  assert_equal "$stderr" "load check: team-doctor reports a FAIL above; fix it, then run the load check again"
  [[ ! -e $wt ]]
  assert_equal "$(git -C "${code:?}" worktree list --porcelain | grep -c '^worktree ')" 1
  # claude was asked only the doctor's questions, its login, its plugins and its trust probes of
  # the team home and of code, the one project with a checkout here (which the stub's reply never
  # starts): no session of the load check's.
  assert_equal "$(stub_calls claude | jq -r 'join(" ")' | LC_ALL=C sort -u)" "--bg --name team-doctor-home-trust --settings {\"remoteControlAtStartup\":false}
--bg --name team-doctor-trust-code --settings {\"remoteControlAtStartup\":false}
agents --json
auth status --json
plugin list --json"
}

# checkout_doctor <checkout> <name> <verdict>: <checkout>'s own bin/team-doctor, a stub whose one
# result is <verdict> of the check "doctor of <name>", so the output says which doctor ran. The
# file is replaced, never written into: the checkout's files are links to the run's shared copy.
checkout_doctor() {
  rm -f "${1:?}/bin/team-doctor"
  printf '%s\n' '#!/usr/bin/env bash' \
    "echo '[{\"check\": \"doctor of $2\", \"verdict\": \"$3\", \"reason\": \"ran\", \"fix\": \"\"}]'" >"$1/bin/team-doctor"
  chmod +x "$1/bin/team-doctor"
}

# pr_checkout: pr, a linked worktree of the checkout run_bin runs from, where a pull request's is,
# so the teardown that removes the checkout removes it too
pr_checkout() {
  pr=${REPO_ROOT:?}/.claude/worktrees/pr
  git -C "${REPO_ROOT:?}" worktree add -q --detach "$pr"
}

@test "a linked worktree's load check runs the main checkout's doctor, not its own, and launches with the worktree's code" {
  unset TEAM_DOCTOR
  pr_checkout
  checkout_doctor "$REPO_ROOT" main PASS
  # The worktree's own fails, as it does on the set-up only the main checkout has.
  checkout_doctor "$pr" pr FAIL
  rm "${pr:?}/roles/planner.md"
  { cat "$REPO_ROOT/roles/planner.md"; echo "the pull request's planner role"; } >"$pr/roles/planner.md"
  inventory --- tdd

  CODE_CHECKOUT=$pr run_bin -0 team-load-check
  assert_equal "${lines[0]}" "PASS doctor of main: ran"
  assert_equal "${lines[-1]}" PASS
  local prompt
  prompt=$(stub_calls claude | jq -r 'select(.[0] == "--bg") | .[index("--append-system-prompt-file") + 1]')
  assert_contains "$(cat "$prompt")" "the pull request's planner role"
  left_nothing
}

@test "a FAIL of the main checkout's doctor stops a linked worktree's load check, launching nothing" {
  unset TEAM_DOCTOR
  pr_checkout
  checkout_doctor "$REPO_ROOT" main FAIL
  checkout_doctor "$pr" pr PASS

  CODE_CHECKOUT=$pr run_bin -1 --separate-stderr team-load-check
  assert_equal "$output" "FAIL doctor of main: ran"
  assert_equal "$stderr" "$stopped"
  assert_equal "$(stub_calls claude)" ""
  left_nothing
}

@test "the main checkout's load check runs its own doctor, and TEAM_DOCTOR wins there and in a linked worktree" {
  pr_checkout
  checkout_doctor "$REPO_ROOT" main FAIL
  checkout_doctor "$pr" pr FAIL
  doctor_results FAIL 'doctor of TEAM_DOCTOR'
  local from
  for from in "$REPO_ROOT" "$pr"; do
    CODE_CHECKOUT=$from run_bin -1 team-load-check
    assert_equal "${lines[1]}" "FAIL doctor of TEAM_DOCTOR: broken; fix: repair it"
  done

  unset TEAM_DOCTOR
  run_bin -1 team-load-check
  assert_equal "${lines[0]}" "FAIL doctor of main: ran"
  left_nothing
}

@test "the doctor's results print as its lines do, and another project's FAIL is named on stderr as one the planner goes on past" {
  doctor_results WARN 'changes site' FAIL 'trust site'
  inventory --- tdd
  run_bin -0 --separate-stderr team-load-check
  assert_equal "${lines[0]}" "PASS machine: named"
  assert_equal "${lines[1]}" "WARN changes site: broken; fix: repair it"
  assert_equal "${lines[2]}" "FAIL trust site: broken; fix: repair it"
  assert_equal "$stderr" "$(going_on 'trust site')"
  assert_equal "${lines[-1]}" "PASS"
  left_nothing
}

@test "a gate-agent FAIL bears on no session the context form starts, which prints its rows" {
  context_setup
  doctor_results FAIL gate-agent
  run_bin -0 --separate-stderr team-load-check --context
  assert_equal "${lines[1]}" "FAIL gate-agent: broken; fix: repair it"
  assert_contains "$output" "role      context  skills  deferred tools  MCP servers
planner     42006       4               4            1"
  assert_equal "$stderr" "$(going_on gate-agent)"
  assert_equal "${lines[-1]}" PASS
}

@test "a gate daemon or gate uv FAIL bears on no session either, and the context form goes on" {
  context_setup
  local check
  for check in 'gate daemon' 'gate uv'; do
    # The fake claude reads a session a run before removed as gone.
    rm -f "$STUB_FIXTURES"/removed-*
    doctor_results FAIL "$check"
    run_bin -0 --separate-stderr team-load-check --context
    assert_equal "$stderr" "$(going_on "$check")"
    assert_equal "${lines[-1]}" PASS
  done
}

@test "a FAIL of the code checkout's own project stops the load check before any worktree, as does every FAIL but another project's and the gate's" {
  # The code checkout's own project is the one at its main checkout, run from a linked worktree.
  git -C "${code:?}" worktree add -q --detach "$HOME/code-wt"
  export TEAM_LOAD_CHECK_CHECKOUT=$HOME/code-wt
  local check
  for check in 'trust code' 'checkout code' 'moved origin code' 'moved origins' 'claude login' 'trust team home' projects 'trust nowhere' 'tool jq'; do
    doctor_results FAIL 'trust site' FAIL "$check"
    run_bin -1 --separate-stderr team-load-check
    assert_equal "${lines[2]}" "FAIL $check: broken; fix: repair it"
    assert_equal "$stderr" "$stopped"
    [[ ! -e $wt ]]
    assert_equal "$(git -C "${code:?}" worktree list --porcelain | grep -c '^worktree ')" 2
    assert_equal "$(stub_calls claude)" ""
  done
}

@test "the planner form stops on a treehouse project's checkout, task dir, slots or leases FAIL, and goes on past its others" {
  lease_setup
  local check
  for check in 'checkout proj' 'task dir proj' 'slots proj' 'leases proj'; do
    doctor_results FAIL "$check"
    run_bin -1 --separate-stderr team-load-check
    assert_equal "$stderr" "$stopped"
    assert_equal "$(stub_calls th-lease.sh)" ""
    assert_equal "$(stub_calls claude)" ""
  done

  # A moved origin leaves the pool treehouse names from it as it was, so the lease goes on.
  doctor_results FAIL 'trust proj' FAIL 'gate proj' FAIL 'moved origin proj'
  run_bin -0 --separate-stderr team-load-check
  assert_contains "$output" "PASS lease proj: slot ${slots[0]} leased, pre-warmed and clean, returned"
  assert_equal "$stderr" "$(going_on 'trust proj')
$(going_on 'gate proj')
$(going_on 'moved origin proj')"
  assert_equal "${lines[-1]}" "PASS"

  # The context form rehearses no lease, so a treehouse project's slots bear on none of its
  # sessions.
  context_setup
  doctor_results FAIL 'slots proj'
  run_bin -0 --separate-stderr team-load-check --context --role planner
  assert_equal "$stderr" "$(going_on 'slots proj')"
}

@test "the ops form stops on any FAIL of the project its worktree is in, and goes on past another project's" {
  ops_setup
  local check
  for check in 'branches proj' 'moved origin proj'; do
    doctor_results FAIL "$check"
    run_bin -1 --separate-stderr team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
    assert_equal "$stderr" "$stopped"
    [[ ! -e $STUB_FIXTURES/launched ]]
  done

  doctor_results FAIL 'branches site' FAIL 'moved origin site'
  run_bin -0 --separate-stderr team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_equal "$stderr" "$(going_on 'branches site')
$(going_on 'moved origin site')"
  assert_equal "${lines[-1]}" "PASS"
}

@test "a registry team project refuses stops every per-project FAIL, another project's moved origin too" {
  echo 'not toml [' >"$TEAM_HOME/projects.toml"
  local check
  for check in 'trust site' 'moved origin site'; do
    doctor_results FAIL "$check"
    run_bin -1 --separate-stderr team-load-check
    assert_equal "$stderr" "$stopped"
    [[ ! -e $wt ]]
    assert_equal "$(stub_calls claude)" ""
  done
}

@test "a doctor whose --json prints no results array stops the load check, launching nothing" {
  local out
  for out in 'PASS machine: named' '' '{"check": "machine"}' '[{"check": "machine", "verdict": "PASS"}]'; do
    printf '%s\n' "$out" >"$BATS_TEST_TMPDIR/doctor.json"
    run_bin -1 --separate-stderr team-load-check
    assert_equal "$stderr" "load check: team-doctor --json printed no results; run team-doctor to see why"
    [[ ! -e $wt ]]
    assert_equal "$(stub_calls claude)" ""
  done
}

# The drill record: the planner form and the ops form's prod-write and vercel-read sets record
# their run in the team home's drills.jsonl, through this checkout's team-drill, once they have
# launched their session.

@test "the planner form records load-check-planner: pass on exit 0 with its toolkits, fail otherwise, before its verdict line" {
  inventory --- tdd
  run_bin -0 team-load-check
  assert_equal "$(drill_lines)" "$(drill_line load-check-planner pass "no toolkit")"
  assert_equal "${lines[-2]}" "$(recorded load-check-planner pass)"
  assert_equal "${lines[-1]}" PASS

  # A check that fails records fail.
  rm "$TEAM_HOME/drills.jsonl"
  planner_transcript
  run_bin -1 team-load-check
  assert_equal "$(drill_lines)" "$(drill_line load-check-planner fail "no toolkit")"
  assert_equal "${lines[-2]}" "$(recorded load-check-planner fail)"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
}

@test "the planner form's record names the toolkits it was given, in their order" {
  toolkit_checkout
  inventory mcp__served__look mcp__plugin_served_spare__look --- served:a-skill plain:a-skill
  run_bin -0 team-load-check --toolkit served --toolkit plain
  # Run from the toolkit checkout, which is no repository, team-drill cannot read its HEAD.
  assert_contains "$output" "load check: not recorded: team-drill: cannot read the HEAD of the code checkout $CODE_CHECKOUT"
  git -C "${CODE_CHECKOUT:?}" init -q
  git -C "${CODE_CHECKOUT:?}" add -A
  git -C "${CODE_CHECKOUT:?}" commit -q -m "chore: the toolkit checkout"
  run_bin -0 team-load-check --toolkit served --toolkit plain
  assert_equal "$(jq -r '[.drill, .verdict, .detail, .commit] | join(" ")' "$TEAM_HOME/drills.jsonl")" \
    "load-check-planner pass toolkits: served plain $(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)"
}

@test "a planner form that ends early after its launch records fail: no inventory within 5 minutes" {
  # Its 60 waits of 5 seconds pass at once.
  stub_command sleep
  stub_reply sleep ''
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  rm "$STUB_FIXTURES/inventory.txt" 2>/dev/null || true
  sed -i 's|^    cp "\$STUB_FIXTURES/inventory.txt" .scratch/inventory.txt$|    [[ ! -f $STUB_FIXTURES/inventory.txt ]] \|\| cp "$STUB_FIXTURES/inventory.txt" .scratch/inventory.txt|' "$STUB_FIXTURES/claude.sh"
  run_bin -1 team-load-check
  assert_equal "${lines[-2]}" "FAIL: the worker wrote no inventory within 5 minutes"
  assert_equal "${lines[-1]}" "$(recorded load-check-planner fail)"
  assert_equal "$(drill_lines)" "$(drill_line load-check-planner fail "no toolkit")"
  left_nothing
}

@test "a planner form interrupted after its launch records fail" {
  rm -f "$STUB_FIXTURES/inventory.txt"
  sed -i 's|^    cp "\$STUB_FIXTURES/inventory.txt" .scratch/inventory.txt$|    :|' "$STUB_FIXTURES/claude.sh"
  guard_sandbox
  "$REPO_ROOT/bin/team-load-check" >"$BATS_TEST_TMPDIR/out" 2>&1 &
  local pid=$!
  # The form counts its session as launched once team-worker has returned, and then says so.
  local started='^load check: worker .* started$'
  for _ in $(seq 1 300); do grep -q "$started" "$BATS_TEST_TMPDIR/out" && break; sleep 0.1; done
  grep -q "$started" "$BATS_TEST_TMPDIR/out"
  kill -TERM "$pid"
  local status=0
  wait "$pid" || status=$?
  assert_equal "$status" 143
  assert_equal "$(drill_lines)" "$(drill_line load-check-planner fail "no toolkit")"
  assert_equal "$(tail -n 1 "$BATS_TEST_TMPDIR/out")" "$(recorded load-check-planner fail)"
}

# A signal that comes while a launch still runs: the launcher is in a process group of its own, so
# an INT sent to the load check's group, as Ctrl-C's is, does not reach it, and the load check
# holds the signal until the launcher has returned its session's id.

# launch_stalls [<role>]: the claude stub's launch (in the context form's stub, of <role>'s session
# alone) stalls once its session is made and before it prints its id, making
# $BATS_TEST_TMPDIR/stalled, until signalled releases it
launch_stalls() {
  rm -f "$BATS_TEST_TMPDIR/stalled"
  {
    [[ -z ${1:-} ]] || echo "if [[ \$role == $1 ]]; then"
    stalled "$BATS_TEST_TMPDIR/stalled"
    [[ -z ${1:-} ]] || echo 'fi'
  } >"$STUB_FIXTURES/stall"
}

# held <signal>: the line the load check says it holds a signal with
held() {
  echo "load check: $1 is held until the launch returns, so that its session is stopped and removed"
}

# ended_sessions: the claude stop and claude rm calls, in order
ended_sessions() {
  stub_calls claude | jq -c 'select(.[0] == "stop" or .[0] == "rm")'
}

@test "a planner form signalled while its launch still runs holds the signal until the launch returns, then stops and removes its session and records fail" {
  local sig
  local -A ends=([TERM]=143 [INT]=130 [HUP]=129)
  inventory --- tdd
  guard_sandbox
  # TERM and HUP reach the load check alone, and INT its whole process group.
  for sig in TERM INT HUP; do
    rm -f "$TEAM_HOME/drills.jsonl"
    : >"$STUB_CALLS/claude.log"
    launch_stalls
    signalled "$sig" "$BATS_TEST_TMPDIR/stalled" "$REPO_ROOT/bin/team-load-check"
    assert_equal "$status" "${ends[$sig]}"
    assert_equal "$(ended_sessions)" "$(printf '%s\n' '["stop","4f2a9c1e"]' '["rm","4f2a9c1e"]')"
    assert_equal "$(drill_lines)" "$(drill_line load-check-planner fail "no toolkit")"
    assert_equal "$(tail -n 1 "$BATS_TEST_TMPDIR/signalled.out")" "$(recorded load-check-planner fail)"
    assert_contains "$(<"$BATS_TEST_TMPDIR/signalled.err")" "$(held "$sig")"
    left_nothing
  done
}

# stderr_goes_unread: after launch_stalls, sets unread to the words of a command that runs the
# command after them with a FIFO as stderr and PIPE at its default (unread_stderr), and has the
# stalled launch first end the FIFO's one reader and wait until it is gone, so the signal comes
# when nobody reads the pipe any more.
stderr_goes_unread() {
  local fifo=$BATS_TEST_TMPDIR/stderr.fifo reader=$BATS_TEST_TMPDIR/stderr.reader stall
  mkfifo "$fifo"
  unread=("$(unread_stderr)" "$fifo" "$reader")
  stall=$(<"$STUB_FIXTURES/stall")
  {
    printf 'reader=$(<%q) gone=0\n' "$reader"
    # shellcheck disable=SC2016 # the stub's own variables
    printf '%s\n' 'kill "$reader"' \
      'until ! kill -0 "$reader" 2>/dev/null || ((++gone > 2000)); do sleep 0.01; done' "$stall"
  } >"$STUB_FIXTURES/stall"
}

@test "a planner form signalled while its launch still runs, its stderr a pipe nobody reads any more, still stops and removes its session and records fail" {
  inventory --- tdd
  guard_sandbox
  launch_stalls
  stderr_goes_unread
  signalled TERM "$BATS_TEST_TMPDIR/stalled" "${unread[@]}" "$REPO_ROOT/bin/team-load-check"
  assert_equal "$status" 143
  assert_equal "$(ended_sessions)" "$(printf '%s\n' '["stop","4f2a9c1e"]' '["rm","4f2a9c1e"]')"
  assert_equal "$(drill_lines)" "$(drill_line load-check-planner fail "no toolkit")"
  left_nothing
}

@test "a planner form signalled again while the first signal's trap writes its line, its stderr a pipe nobody reads any more, still stops and removes its session and records fail" {
  inventory --- tdd
  guard_sandbox
  launch_stalls
  stderr_goes_unread
  # Bash runs a second signal's trap inside the first's. This file, which the load check's shell
  # reads at its start (BASH_ENV), sends it a second TERM before each command the first's trap
  # runs with PIPE ignored, so before the write of its line.
  cat >"$BATS_TEST_TMPDIR/term-in-the-trap" <<'SH'
term_in_the_trap() {
  [[ ${FUNCNAME[1]:-} == hold_signal && ${FUNCNAME[2]:-} != hold_signal ]] || return 0
  [[ $(trap -p PIPE) == "trap -- '' SIGPIPE" ]] || return 0
  echo sent >>"$TERMS_SENT"
  kill -TERM "$$"
}
[[ $0 != */bin/team-load-check ]] || {
  set -T
  trap term_in_the_trap DEBUG
}
SH
  TERMS_SENT=$BATS_TEST_TMPDIR/terms-sent BASH_ENV=$BATS_TEST_TMPDIR/term-in-the-trap \
    signalled TERM "$BATS_TEST_TMPDIR/stalled" "${unread[@]}" "$REPO_ROOT/bin/team-load-check"
  # The trap was traced, so the second TERMs were sent.
  [[ -s $BATS_TEST_TMPDIR/terms-sent ]]
  assert_equal "$status" 143
  assert_equal "$(ended_sessions)" "$(printf '%s\n' '["stop","4f2a9c1e"]' '["rm","4f2a9c1e"]')"
  assert_equal "$(drill_lines)" "$(drill_line load-check-planner fail "no toolkit")"
  left_nothing
}

@test "a planner form signalled while its launch still runs, its stderr a pipe nobody reads any more and its launcher warning before the id, still stops and removes its session and records fail" {
  inventory --- tdd
  guard_sandbox
  launch_stalls
  stderr_goes_unread
  # With the session's job tmp gone, team-worker warns on stderr that it is left out of the
  # session's write set, once the session is made and before it prints the id.
  # shellcheck disable=SC2016 # the stub's own HOME
  echo 'rmdir "$HOME/.claude/jobs/4f2a9c1e/tmp"' >>"$STUB_FIXTURES/stall"
  signalled TERM "$BATS_TEST_TMPDIR/stalled" "${unread[@]}" "$REPO_ROOT/bin/team-load-check"
  assert_equal "$status" 143
  assert_equal "$(ended_sessions)" "$(printf '%s\n' '["stop","4f2a9c1e"]' '["rm","4f2a9c1e"]')"
  assert_equal "$(drill_lines)" "$(drill_line load-check-planner fail "no toolkit")"
  left_nothing
}

@test "a planner form signalled while its launch still runs, and whose launch then fails, ends by the signal, having counted no session and recorded nothing" {
  inventory --- tdd
  guard_sandbox
  launch_stalls
  echo 'exit 3' >>"$STUB_FIXTURES/stall"
  signalled TERM "$BATS_TEST_TMPDIR/stalled" "$REPO_ROOT/bin/team-load-check"
  assert_equal "$status" 143
  assert_contains "$(<"$BATS_TEST_TMPDIR/signalled.err")" "$(held TERM)"
  assert_equal "$(ended_sessions)" ""
  [[ ! -e $TEAM_HOME/drills.jsonl ]]
  left_nothing
}

@test "an ops form signalled while its launch still runs ends its session once the launch returns, and records fail" {
  ops_setup
  write_session
  launch_stalls
  local request
  request=$(ops_request "$OPS_COORDINATOR")
  guard_sandbox
  signalled TERM "$BATS_TEST_TMPDIR/stalled" "$REPO_ROOT/bin/team-load-check" --role ops --worktree "$wt" \
    --request "$request" --toolkit prod-write --toolkit prod-read
  assert_equal "$status" 143
  # Ended by team-ops-end, which deletes its transcript too.
  assert_equal "$(ended_sessions)" "$(printf '%s\n' '["stop","6f93fe38"]' '["rm","6f93fe38"]')"
  assert_equal "$(find "$HOME/.claude/projects" -name "$ops_uuid*")" ""
  assert_equal "$(drill_lines)" "$(drill_line load-check-ops-prod-write fail)"
  assert_contains "$(<"$BATS_TEST_TMPDIR/signalled.err")" "$(held TERM)"
}

@test "a context form signalled while a later role's launch still runs removes that session and those before it, and launches no more" {
  context_setup
  launch_stalls builder
  guard_sandbox
  signalled TERM "$BATS_TEST_TMPDIR/stalled" "$REPO_ROOT/bin/team-load-check" --context
  assert_equal "$status" 143
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "rm") | .[1]')" "$(printf '%s\n' 1a1a1a1a 2b2b2b2b)"
  [[ ! -e $BATS_TEST_TMPDIR/launch-reviewer ]]
  # The context form records no drill.
  [[ ! -e $TEAM_HOME/drills.jsonl ]]
  left_nothing
}

@test "a run the doctor stops, a malformed command line, and a lease rehearsal stopped before the launch record nothing" {
  doctor_results FAIL machine
  run_bin -1 team-load-check
  [[ ! -e $TEAM_HOME/drills.jsonl ]]

  doctor_results
  run_bin -2 team-load-check --role nobody
  run_bin -2 team-load-check --role ops --worktree "$HOME" --toolkit prod-read
  [[ ! -e $TEAM_HOME/drills.jsonl ]]

  lease_setup
  printf '%s\n' "touch '$BATS_TEST_TMPDIR/leasing'" 'sleep 1' >"$BATS_TEST_TMPDIR/prewarm"
  guard_sandbox
  "$REPO_ROOT/bin/team-load-check" >"$BATS_TEST_TMPDIR/out" 2>&1 &
  local pid=$!
  for _ in $(seq 1 100); do [[ ! -e $BATS_TEST_TMPDIR/leasing ]] || break; sleep 0.1; done
  kill -TERM "$pid"
  wait "$pid" || true
  [[ ! -e $TEAM_HOME/drills.jsonl ]]
  assert_equal "$(stub_calls claude)" ""
}

@test "a lease rehearsal that fails, but lets the planner launch, records the planner's fail" {
  lease_setup
  echo 'echo changed >>README.md' >"$BATS_TEST_TMPDIR/prewarm"
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL lease proj: "
  assert_equal "$(drill_lines)" "$(drill_line load-check-planner fail "no toolkit")"
}

@test "a refused record says why on stderr and leaves the load check's exit status" {
  inventory --- tdd
  rm "$HOME/.config/agent-team/machine"
  run_bin -0 --separate-stderr team-load-check
  assert_equal "${lines[-1]}" PASS
  assert_equal "$stderr" "load check: not recorded: team-drill: this machine has no team name; write one with: echo <name> > ~/.config/agent-team/machine"
  [[ ! -e $TEAM_HOME/drills.jsonl ]]

  planner_transcript
  run_bin -1 --separate-stderr team-load-check
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  assert_contains "$stderr" "load check: not recorded: team-drill: this machine has no team name"
}

@test "the ops form records load-check-ops-prod-write with prod-read and prod-write, pass or fail, with no detail" {
  ops_setup
  write_session
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-write --toolkit prod-read
  assert_equal "$(drill_lines)" "$(drill_line load-check-ops-prod-write pass)"
  assert_equal "${lines[-2]}" "$(recorded load-check-ops-prod-write pass)"
  assert_equal "${lines[-1]}" PASS

  rm "$TEAM_HOME/drills.jsonl"
  relaunch
  sed -i '/^drop-index: denied/d' "$STUB_FIXTURES/session/writes.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit prod-write
  assert_contains "$output" "FAIL: the session did not report drop-index as denied"
  assert_equal "$(drill_lines)" "$(drill_line load-check-ops-prod-write fail)"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
}

@test "the ops form records load-check-ops-vercel-read with vercel-read alone, pass or fail" {
  ops_setup
  vercel_session
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  assert_equal "$(drill_lines)" "$(drill_line load-check-ops-vercel-read pass)"
  assert_equal "${lines[-2]}" "$(recorded load-check-ops-vercel-read pass)"

  rm "$TEAM_HOME/drills.jsonl"
  relaunch
  echo simplify >>"$STUB_FIXTURES/session/skills.txt"
  run_bin -1 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit vercel-read
  assert_equal "$(drill_lines)" "$(drill_line load-check-ops-vercel-read fail)"
}

@test "the ops form's prod-read set, alone or with vercel-read, records nothing and says so, and the context form records nothing" {
  ops_setup
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read
  assert_equal "${lines[-2]}" "load check: no drill is registered for this toolkit set, so nothing is recorded"
  assert_equal "${lines[-1]}" PASS
  [[ ! -e $TEAM_HOME/drills.jsonl ]]

  relaunch
  vercel_session prod-read
  run_bin -0 team-load-check --role ops --worktree "$wt" --request "$(ops_request "$OPS_COORDINATOR")" --toolkit prod-read --toolkit vercel-read
  assert_equal "${lines[-2]}" "load check: no drill is registered for this toolkit set, so nothing is recorded"
  [[ ! -e $TEAM_HOME/drills.jsonl ]]
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "--version")')" ""

  context_setup
  run_bin -0 team-load-check --context
  [[ $output != *"recorded"* ]]
  [[ ! -e $TEAM_HOME/drills.jsonl ]]
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "--version")')" ""
}

@test "the header says which forms record which drill" {
  run_bin -0 team-load-check --help
  assert_contains "$output" "drills.jsonl"
  assert_contains "$output" "load-check-planner"
  assert_contains "$output" "load-check-ops-prod-write"
  assert_contains "$output" "load-check-ops-vercel-read"
  assert_contains "$output" "not recorded: <team-drill's first
error line>"
}

@test "the planner's built-in MCP servers are allowed, and one that brought no tools fails the check" {
  inventory --- tdd
  run_bin -0 team-load-check
  [[ $output != *FAIL* ]]
  assert_equal "${lines[-1]}" PASS

  bare_inventory --- tdd
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: the built-in MCP server team brought no tools"
  assert_equal "${lines[-1]}" "load check FAILED (inventory in tasks/T0/)"
  left_nothing
}

@test "a planner's tool of a server that is neither a toolkit's nor built in is a stray, named" {
  inventory mcp__made-up__look --- tdd
  run_bin -1 team-load-check
  assert_contains "$output" "FAIL: MCP tools from outside the toolkits:"$'\n'"  mcp__made-up__look"
  [[ $output != *"  mcp__team__report"* ]]
  left_nothing
}

@test "--codegraph is refused as an unknown argument is, before the doctor runs" {
  printf '%s\n' '#!/usr/bin/env bash' 'touch "$BATS_TEST_TMPDIR/doctor-ran"' 'exit 1' >"$TEAM_DOCTOR"
  local form unknown
  for form in '' --context; do
    # shellcheck disable=SC2086 # no form is no argument
    run_bin -2 team-load-check $form --made-up
    unknown=$output
    # shellcheck disable=SC2086 # no form is no argument
    run_bin -2 team-load-check $form --codegraph
    assert_equal "$output" "$unknown"
    assert_contains "$output" "usage: team-load-check [--toolkit <name>]..."
  done
  [[ ! -e $BATS_TEST_TMPDIR/doctor-ran ]]
  assert_equal "$(stub_calls claude)" ""
}

@test "the planner's refused write reads as blocked when the request's copy of its result follows it" {
  as_one_message "$STUB_FIXTURES/planner.jsonl"
  inventory --- tdd
  run_bin -0 team-load-check
  assert_contains "$output" "load check: the planner's edit hook blocked its write of outside.txt (read from its transcript)"
}

@test "the team server a load-check session is given starts for T0, lists report, and refuses a report" {
  context_setup
  run_bin -0 team-load-check --context --role builder
  local config server=()
  config=$(grep -x -A1 -- --mcp-config "$BATS_TEST_TMPDIR/argv-builder" | tail -n 1)
  mapfile -t server < <(jq -r '.mcpServers.team | .command, .args[]' "$config")
  run -0 --separate-stderr "${server[@]}" < <(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"report","arguments":{"kind":"blocked","fields":{"what":"a","why":"b"}}}}')
  assert_equal "$(jq -r 'select(.id == 1) | .result.tools[].name' <<<"$output")" report
  assert_equal "$(jq -r 'select(.id == 2) | .result | "\(.isError) \(.content[0].text)"' <<<"$output")" \
    "true refused: T0 is the load check, which has no task to report to: nothing was sent"
}

@test "in the context form, a role whose built-in server brought no tools fails" {
  context_setup
  local fixtures=$BATS_TEST_TMPDIR/context-fixtures
  own_context_fixtures
  sed -i 's/,"mcp__team__report"//' "$fixtures/reviewer.jsonl"
  run_bin -1 team-load-check --context
  assert_contains "$output" "FAIL reviewer: the built-in MCP server team brought no tools"
  [[ $output != *"FAIL builder"* ]]
  [[ $output != *"FAIL planner"* ]]
  assert_equal "${lines[-1]}" "load check FAILED"
  left_nothing
}

@test "the header documents the line on a built-in server that brought no tools" {
  run_bin -0 team-load-check --help
  assert_contains "$output" "FAIL: the built-in MCP server <name> brought no tools"
}
