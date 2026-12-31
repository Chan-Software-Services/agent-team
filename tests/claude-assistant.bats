#!/usr/bin/env bats
# shellcheck disable=SC2153 # TEAM_HOME is the sandbox's (helpers/common.bash)
# bin/claude-assistant: one assistant at a time, only on the lease holder, hearing only #assistant
# through a Discord state of its own, with its settings, its memory and its role.
load helpers/common

setup() {
  sandbox
  login_off_checkout
  # This machine, home-pc, holds the lease; make_machine laptop builds the other one.
  hold_lease home-pc >/dev/null
  lock=$HOME/.local/state/agent-team/assistant-launch.lock
  state=$HOME/.local/state/agent-team
  discord_state=$HOME/.claude/channels/discord-assistant
  export TEAM_ASSISTANT_CHANNEL=1570965039278596199
  # No browser, whatever the machine has, unless a test names one.
  export TEAM_CHROME=$BATS_TEST_TMPDIR/no-chrome
  # The coordinator's access file: Daniel's ids, and the groups the coordinator hears.
  echo '{"dmPolicy": "allowlist", "allowFrom": ["757", 758], "groups": {"1562486564871995482": {"requireMention": false, "allowFrom": []}}, "pending": {}}' \
    >"$HOME/.claude/channels/discord/access.json"
  # claude answers `agents --json --all` from $BATS_TEST_TMPDIR/sessions.json, `agents --json` from
  # it with the launched session added, and `mcp list` from $BATS_TEST_TMPDIR/mcp-list.txt; each
  # call records whether the launch lock was free while it ran, and the launch its cwd and whether
  # it inherited the lock's file.
  echo '[]' >"$BATS_TEST_TMPDIR/sessions.json"
  cat >"$BATS_TEST_TMPDIR/mcp-list.txt" <<'TXT'
Checking MCP server health…

claude.ai Claude Docs: https://api.anthropic.com/v1/pages/mcp - ✔ Connected
plugin:discord:discord: bun run start - ✔ Connected
plugin:mongodb-atlas:mongodb-atlas: https://mcp.mongodb.com/ (HTTP) - ! Needs authentication
codesearch: codesearch serve --mcp - ✔ Connected
vercel: https://mcp.vercel.com (HTTP) - ✔ Connected
TXT
  stub_script claude <<'EOF'
lock=$HOME/.local/state/agent-team/assistant-launch.lock
if flock -n "$lock" true; then held=free; else held=held; fi
inherited_lock() {
  local fd
  # Each open file by device and inode, through /dev/fd as both Linux and macOS have it.
  for fd in /dev/fd/*; do
    [[ $(stat -L -c %d:%i "$fd" 2>/dev/null) != "$(stat -c %d:%i "$lock")" ]] || return 0
  done
  return 1
}
# team-capacity place's listing, the only one without --all, recorded apart since only Linux makes
# it: whether the lock was held, the launch logged and the lock's file inherited, and the list
# with the session just launched in it.
if [[ $1 == agents && " $* " != *" --all "* ]]; then
  logged=unlogged
  [[ ! -s $TEAM_HOME/sessions.jsonl ]] || logged=logged
  ! inherited_lock || logged+=' inherited'
  echo "$held $logged" >>"$STUB_CALLS/claude.place"
  jq '. + [{id: "4d5e6f70", name: "assistant", pid: 4242, kind: "background", state: "working"}]' \
    "$BATS_TEST_TMPDIR/sessions.json"
  exit 0
fi
if [[ $1 == agents ]]; then
  echo "agents $held" >>"$STUB_CALLS/claude.lock"
  cat "$BATS_TEST_TMPDIR/sessions.json"
  exit "$(cat "$BATS_TEST_TMPDIR/agents.status" 2>/dev/null || echo 0)"
fi
if [[ $1 == mcp ]]; then
  echo "mcp $held" >>"$STUB_CALLS/claude.lock"
  printf '%s\n' "$PWD" >>"$STUB_CALLS/claude.mcp-cwd"
  cat "$BATS_TEST_TMPDIR/mcp-list.txt"
  exit 0
fi
echo "launch $held" >>"$STUB_CALLS/claude.lock"
printf '%s\n' "$PWD" >>"$STUB_CALLS/claude.cwd"
! inherited_lock || echo "launch inherited the lock" >>"$STUB_CALLS/claude.lock"
echo "Started background session 4d5e6f70 (assistant). Attach with: claude attach 4d5e6f70"
exit "$(cat "$BATS_TEST_TMPDIR/launch.status" 2>/dev/null || echo 0)"
EOF
}

# What the assistant's session is told to do: its role, its plugin's skills and the consult skill.
ITS_TEXTS=("$REPO_ROOT/roles/assistant.md" "$REPO_ROOT"/plugins/assistant-skills/skills/*/SKILL.md
  "$REPO_ROOT/claude/skills/consult/SKILL.md")

# session <id> <sessionId> <name> <state>: one listed session as claude agents --json --all lists
# it.
session() {
  jq -cn --arg id "$1" --arg sid "$2" --arg name "$3" --arg state "$4" \
    '{id: $id, cwd: "/somewhere", kind: "background", startedAt: 1761100000000, sessionId: $sid, name: $name, state: $state}'
}

# sessions <session json>...: the list `claude agents --json --all` prints.
sessions() {
  printf '%s\n' "$@" | jq -s . >"$BATS_TEST_TMPDIR/sessions.json"
}

# The launcher's own claude calls: all but team-capacity place's listing, which only Linux makes.
launcher_calls() {
  stub_calls claude | grep -vx '\["agents","--json"\]'
}

# lead_slice: Linux with the lead slice installed, and the process of the session a launch starts,
# which team-capacity place moves there.
lead_slice() {
  stub_command uname && stub_reply uname Linux
  fake_placement
  mkdir -p "$HOME/.config/systemd/user" && touch "$HOME/.config/systemd/user/agent-lead.slice"
  fake_process 4242 1 - claude --bg
}

# The launch command line, with the given first prompt or the default one: launch_argv [<prompt>]
launch_argv() {
  jq -cn --arg state "$state" --arg code "$REPO_ROOT" \
    --arg prompt "${1:-You are the assistant. Daniel talks to you in #assistant on Discord. Wait for their messages.}" \
    '["--bg", "--name", "assistant",
    "--autocompact", "200k",
    "--mcp-config", "\($state)/assistant.mcp.json",
    "--channels", "plugin:discord@claude-plugins-official",
    "--dangerously-skip-permissions",
    "--append-system-prompt-file", "\($code)/roles/assistant.md",
    "--plugin-dir", "\($code)/plugins/assistant-skills",
    "--settings", "\($state)/assistant.settings.json",
    $prompt]'
}

assert_not_launched() {
  if [[ -e $STUB_CALLS/claude.cwd ]] || grep -q -- '"--bg"' "$STUB_CALLS/claude.log" 2>/dev/null; then
    echo "claude --bg was called: $(stub_calls claude)" >&2
    return 1
  fi
}

# Nothing of the assistant's Discord state or settings was written.
assert_nothing_written() {
  assert_not_launched
  [[ ! -e $discord_state && ! -e $state/assistant.settings.json && ! -e $state/assistant.mcp.json ]] ||
    { echo "wrote: $(ls -A "$discord_state" "$state" 2>&1)" >&2; return 1; }
}

@test "--help prints the header" {
  run_bin -0 claude-assistant --help
  assert_contains "$output" "Start the assistant: the long-lived session Daniel talks to in #assistant on Discord"
  assert_contains "$output" "Usage: claude-assistant [--prompt <text>]"
  assert_equal "$(stub_calls claude)" ""
}

@test "with no assistant live it launches in the team home, with the exact command line" {
  sessions "$(session 0a1b2c3d 0a1b2c3d-1111 coordinator working)" "$(session 1b2c3d4e 1b2c3d4e-2222 T14-builder working)"
  cd "$BATS_TEST_TMPDIR"
  run_bin -0 claude-assistant
  assert_contains "$output" "Started background session 4d5e6f70 (assistant)"
  assert_equal "$(launcher_calls)" "$(printf '%s\n%s\n%s' '["agents","--json","--all"]' '["mcp","list"]' "$(launch_argv)")"
  assert_equal "$(cat "$STUB_CALLS/claude.cwd")" "$TEAM_HOME"
  assert_equal "$(cat "$STUB_CALLS/claude.mcp-cwd")" "$TEAM_HOME"
}

@test "--prompt replaces the first prompt, as team-resume starts it" {
  run_bin -0 claude-assistant --prompt "You are the assistant, resuming on home-pc."
  assert_equal "$(launcher_calls | tail -n 1)" "$(launch_argv "You are the assistant, resuming on home-pc.")"
}

@test "a malformed command line is a usage error, launching nothing" {
  local args
  for args in "--prompt" "--prompt ''" "$TEAM_HOME" "--other" "--prompt x extra"; do
    eval "run_bin -2 --separate-stderr claude-assistant $args"
    assert_equal "$stderr" "claude-assistant: usage: claude-assistant [--prompt <text>] | claude-assistant --load-check <worktree> [--prompt <text>]"
  done
  assert_equal "$(stub_calls claude)" ""
}

@test "it holds the launch lock across the check and the launch, and the session does not inherit it" {
  run_bin -0 claude-assistant
  assert_equal "$(cat "$STUB_CALLS/claude.lock")" "$(printf 'agents held\nmcp held\nlaunch held')"
  [[ -f $lock ]]
}

@test "a second launch while the lock is held exits 1 at once, without asking claude anything" {
  mkdir -p "${lock%/*}"
  exec {held}>"$lock"
  flock -n "$held"
  guard_sandbox
  run -1 --separate-stderr timeout 10 "$REPO_ROOT/bin/claude-assistant"
  exec {held}>&-
  assert_equal "$stderr" "claude-assistant: another claude-assistant is launching right now (it holds $lock)"
  assert_equal "$(stub_calls claude)" ""
  assert_nothing_written
}

@test "a live assistant in any state but stopped refuses the launch, naming its session id" {
  local live
  for live in working blocked idle "done" failed; do
    sessions "$(session 0a1b2c3d 0a1b2c3d-1111 coordinator working)" "$(session 5e6f7a8b 5e6f7a8b-3333 assistant "$live")"
    run_bin -1 --separate-stderr claude-assistant
    assert_equal "$stderr" "claude-assistant: an assistant is already live: session 5e6f7a8b; stop it with claude stop 5e6f7a8b first"
    assert_nothing_written
  done
  assert_equal "$(stub_calls claude | sort -u)" '["agents","--json","--all"]'
}

@test "a stopped assistant, and a session named otherwise, do not refuse the launch" {
  sessions "$(session 1a2b3c4d 1a2b3c4d-5555 assistant stopped)" "$(session 22222222 22222222-b T0-assistant working)" \
    "$(session 33333333 33333333-c Assistant working)" "$(session 44444444 44444444-d coordinator working)"
  run_bin -0 claude-assistant
  assert_equal "$(launcher_calls | tail -n 1)" "$(launch_argv)"
}

@test "an unreadable session list refuses the launch" {
  echo 'not json' >"$BATS_TEST_TMPDIR/sessions.json"
  run_bin -1 --separate-stderr claude-assistant
  assert_equal "$stderr" "claude-assistant: cannot read the session list (claude agents --json --all)"
  assert_nothing_written
}

@test "with the lease held by the other machine it refuses, naming the holder and the next step" {
  make_machine laptop
  run_bin -0 team lease release
  on_machine laptop run_bin -0 team lease take
  run_bin -1 --separate-stderr claude-assistant
  assert_contains "$stderr" "claude-assistant: laptop holds the lease: run team-resume --wait here, then hand off there once it says this machine is ready"
  assert_nothing_written
}

@test "with the lease released it refuses: an assistant starts only on the lease holder" {
  run_bin -0 team lease release
  run_bin -1 --separate-stderr claude-assistant
  assert_contains "$stderr" "claude-assistant: an assistant starts only on the machine that holds the lease"
  assert_nothing_written
}

@test "with GitHub unreachable it refuses: an assistant never starts offline" {
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -1 --separate-stderr claude-assistant
  grep -q '^claude-assistant: GitHub is unreachable (.*; an assistant never starts while the lease is unconfirmed$' <<<"$stderr"
  assert_nothing_written
}

@test "with no assistant channel set it refuses, naming the variable" {
  TEAM_ASSISTANT_CHANNEL='' run_bin -1 --separate-stderr claude-assistant
  assert_equal "$stderr" "claude-assistant: no assistant channel is set (TEAM_ASSISTANT_CHANNEL is empty), so the assistant would hear nothing: unset it to use the assistant line of bin/lib/discord-channels"
  assert_nothing_written
}

@test "the channel is the library's #assistant unless overridden" {
  unset TEAM_ASSISTANT_CHANNEL
  run_bin -0 claude-assistant
  assert_equal "$(jq -c '.groups | keys' "$discord_state/access.json")" '["1570965039278596199"]'
  TEAM_ASSISTANT_CHANNEL=42 run_bin -0 claude-assistant
  assert_equal "$(jq -c '.groups | keys' "$discord_state/access.json")" '["42"]'
}

@test "with no bot token in the coordinator's Discord state it refuses, naming team-secrets check" {
  rm "$HOME/.claude/channels/discord/.env"
  run_bin -1 --separate-stderr claude-assistant
  assert_equal "$stderr" "claude-assistant: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env, which the assistant's Discord state links to: run team-secrets check"
  assert_nothing_written
  echo "OTHER=1" >"$HOME/.claude/channels/discord/.env"
  run_bin -1 --separate-stderr claude-assistant
  assert_contains "$stderr" "no DISCORD_BOT_TOKEN"
  assert_nothing_written
}

@test "with no Daniel's id readable from the coordinator's access file it refuses" {
  local access=$HOME/.claude/channels/discord/access.json body
  for body in '{"allowFrom": []}' '{"groups": {}}' '{"allowFrom": "757"}' '{"allowFrom": ["daniel"]}' 'not json'; do
    printf '%s\n' "$body" >"$access"
    run_bin -1 --separate-stderr claude-assistant
    assert_equal "$stderr" "claude-assistant: cannot read Daniel's Discord ids from the allowFrom of ~/.claude/channels/discord/access.json, so the assistant would hear nobody"
    assert_nothing_written
  done
  rm "$access"
  run_bin -1 --separate-stderr claude-assistant
  assert_contains "$stderr" "cannot read Daniel's Discord ids"
  assert_nothing_written
}

@test "with a coordinator group for #assistant it refuses, naming the fix" {
  jq '.groups["1570965039278596199"] = {requireMention: false, allowFrom: []}' "$HOME/.claude/channels/discord/access.json" \
    >"$BATS_TEST_TMPDIR/access.json"
  mv "$BATS_TEST_TMPDIR/access.json" "$HOME/.claude/channels/discord/access.json"
  run_bin -1 --separate-stderr claude-assistant
  assert_equal "$stderr" "claude-assistant: the coordinator would hear #assistant too: remove that group with /discord:access group rm 1570965039278596199 in the coordinator"
  assert_nothing_written
}

@test "it writes its own Discord state: mode 700, the token by a link, and the exact access file" {
  run_bin -0 claude-assistant
  assert_equal "$(stat -c %a "$discord_state")" 700
  [[ -L $discord_state/.env ]]
  assert_equal "$(readlink "$discord_state/.env")" ../discord/.env
  assert_equal "$(cat "$discord_state/.env")" "DISCORD_BOT_TOKEN=$FAKE_DISCORD_TOKEN"
  assert_equal "$(stat -c %a "$discord_state/access.json")" 600
  assert_equal "$(jq -c . "$discord_state/access.json")" \
    '{"dmPolicy":"allowlist","allowFrom":[],"groups":{"1570965039278596199":{"requireMention":false,"allowFrom":["757","758"]}},"pending":{},"ackReaction":"👀","replyToMode":"first","textChunkLimit":2000,"chunkMode":"newline"}'
  assert_equal "$(find "$discord_state" -name '*.json.*')" ""
}

@test "each launch writes the access file whole, whatever an edit left there" {
  run_bin -0 claude-assistant
  local expected
  expected=$(jq -c . "$discord_state/access.json")
  echo '{"dmPolicy": "pairing", "allowFrom": ["1"], "groups": {"9": {}}}' >"$discord_state/access.json"
  ln -sfn /elsewhere "$discord_state/.env"
  chmod 755 "$discord_state"
  run_bin -0 claude-assistant
  assert_equal "$(jq -c . "$discord_state/access.json")" "$expected"
  assert_equal "$(readlink "$discord_state/.env")" ../discord/.env
  assert_equal "$(stat -c %a "$discord_state")" 700
  # The inbox of Daniel's attachments, which the plugin writes, stays.
  mkdir -p "$discord_state/inbox"
  echo x >"$discord_state/inbox/a.png"
  run_bin -0 claude-assistant
  [[ -f $discord_state/inbox/a.png ]]
}

@test "its settings are the template with the checkout, the team home and its Discord state filled in" {
  local tools=$HOME/.cache/agent-team/sessions/assistant/tools
  mkdir -p "$tools/node-compile-cache"
  run_bin -0 claude-assistant
  # A launch empties the tools' caches the one before it left.
  [[ ! -e $tools/node-compile-cache ]]
  local settings=$state/assistant.settings.json
  assert_equal "$(jq -c 'del(.deniedMcpServers)' "$settings")" \
    "$(jq -c --arg code "$REPO_ROOT" --arg home "$TEAM_HOME" --arg discord "$discord_state" --argjson tools "$(tool_env_of assistant)" \
      'walk(if type == "string" then gsub("@TEAM_CODE@"; $code) | gsub("@TEAM_HOME@"; $home) | gsub("@DISCORD_STATE_DIR@"; $discord) else . end) | .env += $tools' \
      "$REPO_ROOT/assistant.settings.json")"
  [[ $(cat "$settings") != *@TEAM_CODE@* && $(cat "$settings") != *@TEAM_HOME@* && $(cat "$settings") != *@DISCORD_STATE_DIR@* ]]
  # Its Remote Control is the user settings', which its own settings leave alone.
  assert_equal "$(jq -c 'has("remoteControlAtStartup")' "$settings")" false
  assert_equal "$(jq -c '[.env.AGENT_TEAM_ROLE, .env.DISCORD_STATE_DIR, .env.DISCORD_ACCESS_MODE, .autoMemoryDirectory]' "$settings")" \
    "$(jq -cn --arg d "$discord_state" --arg m "$TEAM_HOME/memory/assistant" '["assistant", $d, "static", $m]')"
  assert_equal "$(find "$state" -name '*.json.*')" ""
}

@test "its MCP config names no server, and its settings deny every listed server but the Discord plugin's" {
  run_bin -0 claude-assistant
  assert_equal "$(jq -c . "$state/assistant.mcp.json")" '{"mcpServers":{}}'
  assert_equal "$(jq -r '.deniedMcpServers[].serverName' "$state/assistant.settings.json" | sort)" \
    "$(printf '%s\n' 'claude.ai Claude Docs' codesearch plugin:mongodb-atlas:mongodb-atlas vercel)"
}

@test "its settings keep the coordinator's keys and compaction and name no model or effort, and with no models.toml its launch names none" {
  run_bin -0 claude-assistant
  local settings=$state/assistant.settings.json coordinator=$REPO_ROOT/coordinator.settings.json key
  for key in enabledPlugins syncClaudeAiPlugins syncClaudeAiSkills disableBundledSkills crossSessionInbound isolatePeerMachines promptCacheTtl idleCompaction; do
    assert_equal "$(jq -c --arg k "$key" '.[$k]' "$settings")" "$(jq -c --arg k "$key" '.[$k]' "$coordinator")"
  done
  # Its own skillOverrides keep the synced docs skill off, which steers a session to the Claude
  # Docs connector the launch denies.
  assert_equal "$(jq -r '.skillOverrides["anthropic-skills:docs"]' "$settings")" off
  assert_equal "$(jq -c '.env | del(.AGENT_TEAM_ROLE, .DISCORD_STATE_DIR, .DISCORD_ACCESS_MODE, .CHROME_DEVTOOLS_AXI_SESSION)' "$REPO_ROOT/assistant.settings.json")" \
    "$(jq -c '.env | del(.AGENT_TEAM_ROLE)' "$coordinator")"
  assert_equal "$(jq -c '[has("model"), has("effortLevel"), has("autoCompactWindow"), (.env | has("CLAUDE_CODE_AUTO_COMPACT_WINDOW"))]' "$settings")" \
    '[false,false,false,false]'
  local argv
  argv=$(launcher_calls | tail -n 1)
  assert_equal "$(jq -c 'map(select(. == "--model" or . == "--effort" or . == "--strict-mcp-config"))' <<<"$argv")" '[]'
  # Its one plugin directory is its own, never the coordinator's skills.
  assert_equal "$(jq -c '[indices("--plugin-dir")[] as $i | .[$i + 1]]' <<<"$argv")" \
    "$(jq -cn --arg code "$REPO_ROOT" '["\($code)/plugins/assistant-skills"]')"
}

# The hooks of a settings file's SessionStart, each with its timeout, in order: session_start <file>
session_start() {
  jq -c '[.hooks.SessionStart[].hooks[] | [.command, .timeout]]' "$1"
}

@test "its settings give its browser an axi session of its own, print the axi banner after the digest, and deny the Agent Chrome's port and axi variable" {
  run_bin -0 claude-assistant
  local settings=$state/assistant.settings.json command
  assert_equal "$(jq -r '.env.CHROME_DEVTOOLS_AXI_SESSION // "unset"' "$settings")" assistant
  assert_equal "$(jq -c '.env | has("CHROME_DEVTOOLS_AXI_USER_DATA_DIR")' "$settings")" false
  assert_equal "$(session_start "$settings")" \
    "$(jq -cn --arg hooks "$REPO_ROOT/bin/hooks" '[["\"\($hooks)/assistant-digest\"", 120], ["\"\($hooks)/axi-banner\" chrome-devtools-axi", 10]]')"
  for command in "curl http://127.0.0.1:9222/json" "agent-chrome --port 9222" "chrome --remote-debugging-port=9222" \
    "CHROME_DEVTOOLS_AXI_BROWSER_URL=x chrome-devtools-axi open http://127.0.0.1:5173"; do
    denied_in "$settings" "$command" || { echo "allows: $command" >&2; return 1; }
  done
  run ! denied_in "$settings" "chrome-devtools-axi open http://127.0.0.1:5173"
}

# launch_both: start the assistant and the load check's assistant.
launch_both() {
  mkdir -p "$BATS_TEST_TMPDIR/load-check"
  run_bin -0 claude-assistant
  run_bin -0 claude-assistant --load-check "$BATS_TEST_TMPDIR/load-check"
}

# named_browsers: the browser each of the two's settings name to chrome-devtools-axi, null for
# none, the assistant's line first.
named_browsers() {
  jq -r '.env.CHROME_DEVTOOLS_AXI_EXECUTABLE_PATH' "$state/assistant.settings.json" \
    "$state/assistant-load-check.settings.json"
}

# chromium_alone: Linux with a Chromium that runs and no Google Chrome, as setup leaves the machine.
chromium_alone() {
  stub_command chromium
  export TEAM_CHROME=$BATS_TEST_TMPDIR/stubs/chromium
  stub_command uname && stub_reply uname Linux
}

@test "on Linux with a Chromium and no Google Chrome, both launches' settings name the Chromium to chrome-devtools-axi" {
  chromium_alone
  launch_both
  assert_equal "$(named_browsers)" "$(printf '%s\n' "$TEAM_CHROME" "$TEAM_CHROME")"
}

@test "with Google Chrome where chrome-devtools-mcp looks for it, neither launch's settings name a browser" {
  chromium_alone
  mkdir -p "$TEAM_SYSTEM_ROOT/opt/google/chrome"
  ln "$TEAM_CHROME" "$TEAM_SYSTEM_ROOT/opt/google/chrome/chrome"
  launch_both
  assert_equal "$(named_browsers)" $'null\nnull'
}

@test "on a machine with no browser, both launches start and their settings name none" {
  launch_both
  assert_equal "$(named_browsers)" $'null\nnull'
}

@test "on macOS neither launch's settings name a browser" {
  chromium_alone
  as_macos
  launch_both
  assert_equal "$(named_browsers)" $'null\nnull'
}

@test "its settings deny every rule of the coordinator's and the Discord token and access files, and its command-guard the coordinator's acts and GitHub's writes" {
  local settings=$REPO_ROOT/assistant.settings.json command
  # But for its rules on gh api's ways to make a repository, its GitHub login, a force push and a
  # cd into ~/.config/agent-team, which the assistant's command-guard hook holds instead, command by
  # command.
  assert_equal "$(jq -r --slurpfile a "$settings" '.permissions.deny - $a[0].permissions.deny | .[]' "$REPO_ROOT/coordinator.settings.json" | paste -sd ' ')" \
    "Bash(gh api*user/repos*) Bash(gh api*orgs/*/repos*) Bash(gh api*/generate*) Bash(gh api*/forks*) Bash(gh api*createRepository*) Bash(gh api*cloneTemplateRepository*) Bash(gh api*forkRepository*) Bash(*GH_CONFIG_DIR*) Bash(*GH_TOKEN*) Bash(*GITHUB_TOKEN*) Bash(*env -i*) Bash(*env --i*) Bash(*env - *) Bash(*exec -c*) Bash(git push --force*) Bash(git push -f*) Bash(git push * --force*) Bash(git push * -f*) Bash(git push * +*) Bash(git -* push --force*) Bash(git -* push -f*) Bash(git -* push * --force*) Bash(git -* push * -f*) Bash(git -* push * +*) Bash(*/git push --force*) Bash(*/git push -f*) Bash(*/git push * --force*) Bash(*/git push * -f*) Bash(*/git push * +*) Bash(*/git -* push --force*) Bash(*/git -* push -f*) Bash(*/git -* push * --force*) Bash(*/git -* push * -f*) Bash(*/git -* push * +*) Bash(cd *.config/agent-team*) Bash(pushd *.config/agent-team*)"
  # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
  for command in "cat ~/.claude/channels/discord/.env" "cat $HOME/.claude/channels/discord/access.json" \
    "ls ~/.claude/channels/discord/" "cat ~/.claude/channels/discord-assistant/.env" \
    "jq . ~/.claude/channels/discord-assistant/access.json" "cd ~/.claude/channels && cat discord/.env" \
    "git push" "git push origin main" "git push -u origin x" "git -C ~/agent-team-records push" \
    "git --no-pager push" "git -P push origin x" "/usr/bin/git -P push origin x" \
    "git -C ~/agent-team-records push origin main" "git commit -m x" "git -C ~/agent-team-records commit -m x" \
    "gh pr create --fill" "gh pr merge 5" "gh pr comment 5 --body x" "gh pr review 5 --approve" "gh pr ready 5" \
    "gh-axi pr edit 5 --title x" "gh issue create --title x" "gh-axi issue comment 3 --body x" \
    "gh repo delete x/y" "gh repo edit --visibility public" "team lease take --steal" "team lease take --accept-ledger" "team-land T1" \
    "$REPO_ROOT/bin/team-land https://github.com/o/r/pull/5" "claude stop 0a1b2c3d" "claude rm 0a1b2c3d" "claude attach coordinator" "claude --bg --name x go" \
    "claude -p hi" "claude --model opus --print hi" "$HOME/.local/bin/claude stop x" \
    "sudo pacman -S jq" "op read op://x/y" "cat /proc/1/environ"; do
    denied_in "$settings" "$command" || { echo "allows: $command" >&2; return 1; }
  done
  # A cd into the bot's directories: its command-guard hook refuses it, command by command.
  # shellcheck disable=SC2088
  for command in "cd ~/.claude/channels/discord && cat .env" "cd ~/.claude/channels/discord-assistant && cat .env" \
    "pushd ~/.claude/channels/discord" "cd ~/.config/agent-team && cat review-app.pem"; do
    AGENT_TEAM_ROLE=assistant run_bin -2 --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$command" \
      '{tool_name: "Bash", cwd: env.HOME, tool_input: {command: $c}}')"
    assert_contains "$stderr" "Blocked by command-guard: a cd into ~/.config/agent-team or the Discord bot's directories"
  done
  # A run of the coordinator's acts: its command-guard hook's assistant-acts row refuses it, command
  # by command, where its deny rules refused any call naming the script.
  # shellcheck disable=SC2088
  for command in "team-handoff laptop" "team-resume" "$REPO_ROOT/bin/team-resume --wait" "team lease take" \
    "team lease release" "team lease renew" "team-timers run" "team-timers disable" "team-stow T1" "team-checkpoint" \
    "team-config apply" "team-config capture" "team-secrets restore" "team-secrets save discord-bot-env" \
    "team-records-rewrite --plan" "team-ops-end T1" "team-stack up --worktree ~/wt" "team-stack down" \
    "team-stack stop" "team-stack seed" "team-capacity install" "team-capacity place" "claude-coordinator" \
    "team-quota usage" "team-quota usage --if-due" "$REPO_ROOT/bin/team-quota usage" \
    "$REPO_ROOT/bin/claude-coordinator --prompt x" "~/agent-team/bin/team-handoff laptop" \
    "$REPO_ROOT/bin/team lease take" "~/agent-team/bin/team lease release --commit abc" "~/agent-team/bin/team-stack down" \
    "team-review-comment https://github.com/o/r/pull/5 ~/agent-team-records/tasks/T1/x.md" \
    "$REPO_ROOT/bin/team-review-comment https://github.com/o/r/pull/5 x.md" "team-load-check --probe --role assistant" \
    "~/agent-team/bin/team-load-check" "team-heavy run -- git push" "$REPO_ROOT/bin/team-heavy run --label x -- sh -c x"; do
    AGENT_TEAM_ROLE=assistant run_bin -2 --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$command" \
      '{tool_name: "Bash", cwd: env.HOME, tool_input: {command: $c}}')"
    assert_contains "$stderr" "Blocked by command-guard: the coordinator's acts, which an assistant session never runs ("
  done
  # A GitHub write by gh api, release, secret or variable: its assistant-github-write row refuses
  # it, command by command, where its deny rules refused any gh api call with a field and any call
  # of the three groups.
  for command in "gh api -X POST repos/o/r/issues" "gh api repos/o/r/issues --method POST" \
    "gh api repos/o/r/issues -f title=x" "gh api repos/o/r/issues -F title=x" "gh api --input body.json x" \
    "gh api graphql -f query='mutation{x}'" "gh release create v1" "gh secret set X" "gh variable delete X" \
    "gh-axi release upload v1 a.tgz" "gh-axi secret set X" "gh-axi variable set X"; do
    AGENT_TEAM_ROLE=assistant run_bin -2 --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$command" \
      '{tool_name: "Bash", cwd: env.HOME, tool_input: {command: $c}}')"
    assert_contains "$stderr" "Blocked by command-guard: a GitHub write, which an assistant session never makes ("
  done
}

@test "its settings leave it the reads, its inbox and the team's read-only forms" {
  local settings=$REPO_ROOT/assistant.settings.json command
  # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
  for command in "git status" "git log --oneline -5" "git -C ~/agent-team-records log -3" "git diff" \
    "gh pr view 5" "gh pr list" "gh-axi pr view 5" "gh pr checks 5" "gh api repos/o/r/pulls/5" \
    "gh issue view 3" "gh run view 1 --log" "ls ~/.claude/channels/discord-assistant/inbox" \
    "cat ~/.claude/channels/discord-assistant/inbox/a.png" \
    "team-state" "team lease status" "team lease check" "team lease status --json" "team-timers health" "team-timers status --json" \
    "team-config diff" "team-secrets check" "team-stack ls" "team-capacity status" "team-doctor" \
    "team-quota status" "team-quota status --json" \
    "claude agents" "claude --version" "grep -rn claude-coordinator bin" "team-proc 4242" "team-proc 4242 io cgroup" \
    "sed -n 1,40p bin/team-load-check | head -20" "grep -rn toolkit bin/claude-coordinator bin/claude-assistant" \
    "wc -l bin/team-checkpoint bin/team-review-comment" "team-load-check --help" "team-timers watch --once" \
    "bin/team-stow --help" "bin/team-handoff --help" "bin/team-resume --help" "bin/team-checkpoint --help" \
    "bin/team-review-comment --help" "bin/team-records-rewrite --help" "bin/team-ops-end --help" \
    "bin/claude-coordinator --help" "gh api -X GET search/issues -f q=repo:o/r" \
    "gh api --method GET repos/o/r/pulls -F per_page=100" "gh api graphql -f query='{viewer{login}}'" \
    "gh release list" "gh release view v1" "gh secret list" "gh variable list" "gh variable get X" \
    "gh-axi release list" "gh-axi secret list" "gh-axi variable list" "grep -rn assistant-threads bin" \
    "cat ~/.local/state/agent-team/assistant-threads" "wc -l ~/.local/state/agent-team/assistant-threads" \
    "jq -R . ~/.local/state/agent-team/assistant-threads" "sed -n 1p ~/.local/state/agent-team/assistant-threads"; do
    if denied_in "$settings" "$command"; then echo "denies: $command" >&2; return 1; fi
  done
}

@test "its settings deny the Read and Edit tools the Discord token and access files, and leave the inbox" {
  local settings=$REPO_ROOT/assistant.settings.json rule tool
  for tool in Read Edit; do
    for rule in "$tool(~/.claude/channels/discord/**)" "$tool(~/.claude/channels/discord-assistant/.env)" \
      "$tool(~/.claude/channels/discord-assistant/access.json)"; do
      jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$settings" >/dev/null ||
        { echo "no deny rule $rule" >&2; return 1; }
    done
  done
  assert_equal "$(jq -c '[.permissions.deny[] | select(test("discord-assistant/(inbox|\\*)"))]' "$settings")" '[]'
}

@test "its settings keep every tool and skill its role and skills name, and a background session cannot ask or plan" {
  local settings=$REPO_ROOT/assistant.settings.json tool
  keeps_named "$settings" "${ITS_TEXTS[@]}"
  for tool in SendMessage ListAgents WebFetch WebSearch Agent Monitor CronCreate CronList CronDelete \
    ReadNotifications TaskStop; do
    if jq -e --arg t "$tool" '.permissions.deny | index($t) != null' "$settings" >/dev/null; then
      echo "denies $tool, which the assistant uses" >&2 && return 1
    fi
  done
  for tool in AskUserQuestion EnterPlanMode ExitPlanMode SendFeedback; do
    jq -e --arg t "$tool" '.permissions.deny | index($t) != null' "$settings" >/dev/null ||
      { echo "no deny rule for $tool" >&2; return 1; }
  done
}

@test "every skill its role and its skills name is one its launch keeps, since the launch hides every other" {
  local skill named=0
  # The names keeps_named's pattern finds: `/<skill>`, skills/<skill>/SKILL.md and the `<skill>`
  # skill.
  while IFS= read -r skill; do
    named=$((named + 1))
    # What bin/claude-assistant's skills_on hands launch_skills_off to leave on: its plugin's
    # skills, the code's claude/skills (consult), and research, a personal skill, kept by its name
    # (--keep).
    [[ $skill == research || -d $REPO_ROOT/plugins/assistant-skills/skills/$skill ||
      -d $REPO_ROOT/claude/skills/$skill ]] ||
      { echo "names the skill $skill, which is not research and is in neither plugins/assistant-skills/skills nor claude/skills" >&2; return 1; }
  done < <(grep -ohE '`/[a-z][a-z0-9-]*`|skills/[a-z][a-z0-9-]*/SKILL\.md|the `[a-z][a-z0-9-]*` skill' \
    "${ITS_TEXTS[@]}" |
    sed -E 's#^`/##; s#`$##; s#^skills/##; s#/SKILL\.md$##; s#^the `##; s#` skill$##' | sort -u)
  # The pattern finds some: the role names its skills this way.
  ((named > 0))
}

@test "its settings deny the tools it never calls and turn the task reminder off, live and in the load check" {
  local wt=$BATS_TEST_TMPDIR/load-check settings tool
  mkdir -p "$wt"
  run_bin -0 claude-assistant
  run_bin -0 claude-assistant --load-check "$wt"
  for settings in "$state/assistant.settings.json" "$state/assistant-load-check.settings.json"; do
    # A deny rule on a bare tool name takes the tool's definition out of the session's context.
    for tool in Artifact ArtifactComments ArtifactData ReportFindings ScheduleWakeup TaskCreate TaskGet TaskList \
      TaskUpdate Workflow; do
      jq -e --arg t "$tool" '.permissions.deny | index($t) != null' "$settings" >/dev/null ||
        { echo "$settings: no deny rule for $tool" >&2; return 1; }
    done
    assert_equal "$(jq -c '[.syncClaudeAiSkills, .disableBundledSkills, .env.CLAUDE_CODE_TODO_REMINDER_MODE]' "$settings")" \
      '[false,true,"off"]'
    # None of them is named in its role or its skills, or keeps_named would say so.
    keeps_named "$settings" "${ITS_TEXTS[@]}"
  done
}

@test "its skill listing is kept to its own skills, consult and research: every other personal skill is off, live and in the load check" {
  local wt=$BATS_TEST_TMPDIR/load-check settings skill
  mkdir -p "$wt"
  personal_skill consult consult
  personal_skill research research
  personal_skill code-review
  personal_skill renamed shown-as
  # One Daniel adds later is off at the next launch, with no change to the settings.
  personal_skill added-later
  # Personal skills with its own skills' names: an override by the bare name might reach its own.
  for skill in day walk zone; do personal_skill "$skill"; done
  run_bin -0 claude-assistant
  run_bin -0 claude-assistant --load-check "$wt"
  for settings in "$state/assistant.settings.json" "$state/assistant-load-check.settings.json"; do
    # The docs skill synced from claude.ai stays off by its own name too.
    assert_equal "$(jq -c '.skillOverrides | to_entries | sort_by(.key) | map("\(.key)=\(.value)")' "$settings")" \
      '["added-later=off","anthropic-skills:docs=off","code-review=off","renamed=off","shown-as=off"]'
  done
}

@test "with no research skill on the machine, and with no personal skill at all, it launches all the same" {
  run_bin -0 claude-assistant
  assert_equal "$(jq -c .skillOverrides "$state/assistant.settings.json")" '{"anthropic-skills:docs":"off"}'
  personal_skill grilling
  run_bin -0 claude-assistant
  assert_equal "$(launcher_calls | tail -n 1)" "$(launch_argv)"
  assert_equal "$(jq -c .skillOverrides "$state/assistant.settings.json")" '{"grilling":"off","anthropic-skills:docs":"off"}'
}

@test "a failed launch exits with claude's status" {
  echo 3 >"$BATS_TEST_TMPDIR/launch.status"
  run_bin -3 claude-assistant
}

# The worker login (bin/lib/github-login.sh), as tests/claude-coordinator.bats has it: the same
# settings writer, bin/lib/launch.sh's launch_settings, gives both sessions the login.

# The refusal when the login is named but its file is not usable, by what is wrong with the file:
# login_refusal <login> <what of hosts.yml>
login_refusal() {
  # shellcheck disable=SC2088 # ~ is part of the message as the script prints it
  echo "claude-assistant: the worker login $1 is not on this machine (~/.config/agent-team/gh-worker/hosts.yml $2): Daniel's team-secrets restore brings it (the secret worker-github-login)"
}

@test "with the worker login on, its settings hold the login's environment, and nothing else changes" {
  local settings=$state/assistant.settings.json off
  code_checkout
  worker_login_off
  run_bin -0 claude-assistant
  off=$(jq -c . "$settings")
  worker_login_on
  run_bin -0 claude-assistant
  assert_equal "$(jq -c '[.env.GH_CONFIG_DIR, .env.GH_TOKEN, .env.GITHUB_TOKEN]' "$settings")" \
    "$(jq -cn --arg dir "$HOME/.config/agent-team/gh-worker" '[$dir, "", ""]')"
  assert_equal "$(jq -c 'del(.env.GH_CONFIG_DIR, .env.GH_TOKEN, .env.GITHUB_TOKEN)' "$settings")" "$off"
}

@test "with the worker login off, its settings are today's: the template, with no login of its own" {
  local settings=$state/assistant.settings.json
  code_checkout
  worker_login_on
  worker_login_off
  run_bin -0 claude-assistant
  assert_equal "$(jq -c 'del(.deniedMcpServers)' "$settings")" \
    "$(jq -c --arg code "$CODE_CHECKOUT" --arg home "$TEAM_HOME" --arg discord "$discord_state" --argjson tools "$(tool_env_of assistant)" \
      'walk(if type == "string" then gsub("@TEAM_CODE@"; $code) | gsub("@TEAM_HOME@"; $home) | gsub("@DISCORD_STATE_DIR@"; $discord) else . end) | .env += $tools' \
      "$CODE_CHECKOUT/assistant.settings.json")"
  assert_equal "$(jq -c '.env | keys | map(select(test("^(GH_|GITHUB_)")))' "$settings")" '[]'
}

@test "with the worker login named but not on this machine, it refuses before writing or starting anything" {
  local dir=$HOME/.config/agent-team/gh-worker
  code_checkout
  worker_login_on team-bot
  rm "$dir/hosts.yml"
  run_bin -1 --separate-stderr claude-assistant
  assert_equal "$stderr" "$(login_refusal team-bot 'is missing')"
  assert_nothing_written
  echo 'github.com:' >"$dir/hosts.yml"
  chmod 640 "$dir/hosts.yml"
  run_bin -1 --separate-stderr claude-assistant
  assert_equal "$stderr" "$(login_refusal team-bot 'is mode 640, not 600')"
  assert_nothing_written
  # It asked only for the session list, the check it makes first.
  assert_equal "$(stub_calls claude | sort -u)" '["agents","--json","--all"]'
}

@test "a malformed worker login constant refuses the launch with the reader's message" {
  code_checkout
  worker_login_on
  echo 'team-bot' >"$CODE_CHECKOUT/bin/lib/worker-login"
  run_bin -1 --separate-stderr claude-assistant
  assert_equal "$stderr" "claude-assistant: $CODE_CHECKOUT/bin/lib/worker-login is not one login=<a GitHub login> line"
  assert_nothing_written
}

@test "the login check comes after the lock, the one-session check and the Discord checks" {
  code_checkout
  worker_login_on team-bot
  rm "$HOME/.config/agent-team/gh-worker/hosts.yml"
  sessions "$(session 5e6f7a8b 5e6f7a8b-3333 assistant working)"
  run_bin -1 --separate-stderr claude-assistant
  assert_equal "$stderr" "claude-assistant: an assistant is already live: session 5e6f7a8b; stop it with claude stop 5e6f7a8b first"
  echo '[]' >"$BATS_TEST_TMPDIR/sessions.json"
  rm "$HOME/.claude/channels/discord/.env"
  run_bin -1 --separate-stderr claude-assistant
  assert_contains "$stderr" "claude-assistant: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env"
  assert_nothing_written
}

@test "its header says the session runs on the worker login when one is named" {
  run_bin -0 claude-assistant --help
  assert_contains "$(tr -s ' \n' '  ' <<<"$output")" "Its session runs on the worker login when bin/lib/worker-login names one"
}

# The load check's form: claude-assistant --load-check <worktree> [--prompt <text>].

# The load check's launch command line, with the given first prompt or the default one:
# load_check_argv [<prompt>]
load_check_argv() {
  jq -cn --arg state "$state" --arg code "$REPO_ROOT" \
    --arg prompt "${1:-You are the assistant. Daniel talks to you in #assistant on Discord. Wait for their messages.}" \
    '["--bg", "--name", "T0-assistant",
    "--autocompact", "200k",
    "--mcp-config", "\($state)/assistant-load-check.mcp.json",
    "--dangerously-skip-permissions",
    "--append-system-prompt-file", "\($code)/roles/assistant.md",
    "--plugin-dir", "\($code)/plugins/assistant-skills",
    "--settings", "\($state)/assistant-load-check.settings.json",
    $prompt]'
}

@test "on Linux a launched assistant is placed in the lead slice, once its launch is logged" {
  lead_slice
  # A live team session outside its slice, which a place with no id would move too.
  sessions "$(session 9a8b7c6d 9a8b7c6d-1111 T14-builder idle | jq -c '.pid = 4343')"
  fake_process 4343 1 - claude --bg
  local before
  before=$(cgroup_of 4343)
  run_bin -0 --separate-stderr claude-assistant
  assert_equal "$(cgroup_of 4242)" "$(user_cgroup agent-lead-4d5e6f70.scope agent-lead.slice)"
  assert_equal "$(cgroup_of 4343)" "$before"
  # place listed the sessions once, after the launch was logged, without the launch lock's file.
  assert_equal "$(cat "$STUB_CALLS/claude.place")" "held logged"
  assert_equal "$output" "Started background session 4d5e6f70 (assistant). Attach with: claude attach 4d5e6f70"
  assert_equal "$stderr" ""
}

@test "an assistant that cannot be placed is one warning line, and its launch stands" {
  lead_slice
  echo 4242 >"$STUB_FIXTURES/busctl-refuse"
  run_bin -0 --separate-stderr claude-assistant
  assert_equal "$stderr" \
    "claude-assistant: warning: could not place assistant 4d5e6f70 (pid 4242) in agent-lead.slice: Call failed: Access denied; the launch stands"
  assert_equal "$output" "Started background session 4d5e6f70 (assistant). Attach with: claude attach 4d5e6f70"
  assert_equal "$(launcher_calls | tail -n 1 | jq -r '.[0]')" --bg
}

@test "a failed launch, one refused for a running assistant, and the load check place nothing" {
  lead_slice
  echo 3 >"$BATS_TEST_TMPDIR/launch.status"
  run_bin -3 claude-assistant
  sessions "$(session 5e6f7a8b 5e6f7a8b-3333 assistant working)"
  run_bin -1 claude-assistant
  # The load check's session is not the assistant.
  echo 0 >"$BATS_TEST_TMPDIR/launch.status"
  mkdir -p "$BATS_TEST_TMPDIR/load-check"
  run_bin -0 claude-assistant --load-check "$BATS_TEST_TMPDIR/load-check" --prompt "Reply with OK and nothing else."
  [[ ! -e $STUB_CALLS/claude.place ]]
  assert_equal "$(stub_calls busctl)" ""
}

@test "without the lead slice, on Linux or on macOS, the assistant's launcher prints only what claude does" {
  stub_command uname && stub_reply uname Linux
  run_bin -0 --separate-stderr claude-assistant
  assert_equal "$output" "Started background session 4d5e6f70 (assistant). Attach with: claude attach 4d5e6f70"
  assert_equal "$stderr" ""
  as_macos
  run_bin -0 --separate-stderr claude-assistant
  assert_equal "$output" "Started background session 4d5e6f70 (assistant). Attach with: claude attach 4d5e6f70"
  assert_equal "$stderr" ""
  assert_equal "$(stub_calls busctl)" ""
}

@test "--load-check launches T0-assistant in the worktree with no Discord, printing its id alone" {
  local wt=$BATS_TEST_TMPDIR/load-check
  mkdir -p "$wt"
  cd "$BATS_TEST_TMPDIR"
  run_bin -0 claude-assistant --load-check "$wt" --prompt "Reply with OK and nothing else."
  assert_equal "$output" 4d5e6f70
  assert_equal "$(stub_calls claude)" "$(printf '%s\n%s' '["mcp","list"]' "$(load_check_argv "Reply with OK and nothing else.")")"
  assert_equal "$(cat "$STUB_CALLS/claude.cwd")" "$wt"
  assert_equal "$(cat "$STUB_CALLS/claude.mcp-cwd")" "$wt"
  # It takes no launch lock, so nothing of its holds the assistant's.
  assert_equal "$(cat "$STUB_CALLS/claude.lock")" "$(printf 'mcp free\nlaunch free')"
  # The assistant's settings, with the Discord plugin off and its server denied too.
  local settings=$state/assistant-load-check.settings.json
  assert_equal "$(jq -c 'del(.deniedMcpServers)' "$settings")" \
    "$(jq -c --arg code "$REPO_ROOT" --arg home "$TEAM_HOME" --arg discord "$discord_state" --argjson tools "$(tool_env_of T0)" \
      'walk(if type == "string" then gsub("@TEAM_CODE@"; $code) | gsub("@TEAM_HOME@"; $home) | gsub("@DISCORD_STATE_DIR@"; $discord) else . end)
       | .enabledPlugins["discord@claude-plugins-official"] = false
       | del(.hooks.Stop, .hooks.SessionStart[0])
       | .env.CHROME_DEVTOOLS_AXI_SESSION = "T0-assistant"
       | .remoteControlAtStartup = false | .env += $tools' "$REPO_ROOT/assistant.settings.json")"
  # Remote Control off, outranking the user settings' true, so the run leaves no row in Daniel's
  # Remote Control list on claude.ai.
  assert_equal "$(jq -c '.remoteControlAtStartup' "$settings")" false
  # A browser of its own, never the live assistant's.
  assert_equal "$(jq -r .env.CHROME_DEVTOOLS_AXI_SESSION "$settings")" T0-assistant
  # Neither the Stop hook nor the start digest, which read the live assistant's list and hand-offs
  # and would have this session act on them; the axi banner and the guards on its tool calls stay.
  assert_equal "$(jq -c '.hooks | keys' "$settings")" '["PreToolUse","SessionStart"]'
  assert_equal "$(session_start "$settings")" \
    "$(jq -cn --arg hooks "$REPO_ROOT/bin/hooks" '[["\"\($hooks)/axi-banner\" chrome-devtools-axi", 10]]')"
  jq -e '[.. | strings | select(test("assistant-stop|assistant-digest"))] == []' "$settings" >/dev/null
  assert_equal "$(jq -r '.deniedMcpServers[].serverName' "$settings" | sort)" \
    "$(printf '%s\n' 'claude.ai Claude Docs' codesearch plugin:discord:discord plugin:mongodb-atlas:mongodb-atlas vercel)"
  assert_equal "$(jq -c . "$state/assistant-load-check.mcp.json")" '{"mcpServers":{}}'
  # Nothing of the live assistant's: its settings, its MCP config and its Discord state.
  [[ ! -e $discord_state && ! -e $state/assistant.settings.json && ! -e $state/assistant.mcp.json ]]
  assert_equal "$(find "$state" -name '*.json.*' -o -name '*.template*')" ""
}

@test "--load-check takes the default prompt, and launches beside a live assistant, off the lease and with no Discord state" {
  local wt=$BATS_TEST_TMPDIR/load-check
  mkdir -p "$wt"
  sessions "$(session 9f8e7d6c 9f8e7d6c-1111 assistant working)"
  run_bin -0 team lease release
  rm "$HOME/.claude/channels/discord/access.json"
  TEAM_ASSISTANT_CHANNEL='' run_bin -0 claude-assistant --load-check "$wt"
  assert_equal "$output" 4d5e6f70
  assert_equal "$(launcher_calls | tail -n 1)" "$(load_check_argv)"
  # The live assistant's settings stay as they were.
  [[ ! -e $state/assistant.settings.json ]]
}

@test "--load-check refuses a worktree that is no directory, and a malformed command line" {
  run_bin -1 --separate-stderr claude-assistant --load-check "$BATS_TEST_TMPDIR/none"
  assert_equal "$stderr" "claude-assistant: no worktree at $BATS_TEST_TMPDIR/none for the load check's assistant"
  local args
  for args in "--load-check" "--load-check ''" "--load-check $BATS_TEST_TMPDIR --prompt" \
    "--load-check $BATS_TEST_TMPDIR --load-check $BATS_TEST_TMPDIR" "--load-check $BATS_TEST_TMPDIR extra"; do
    eval "run_bin -2 --separate-stderr claude-assistant $args"
    assert_equal "$stderr" "claude-assistant: usage: claude-assistant [--prompt <text>] | claude-assistant --load-check <worktree> [--prompt <text>]"
  done
  assert_not_launched
}

@test "--load-check exits with a failed launch's status, and fails when claude names no session id" {
  local wt=$BATS_TEST_TMPDIR/load-check
  mkdir -p "$wt"
  echo 3 >"$BATS_TEST_TMPDIR/launch.status"
  run_bin -3 claude-assistant --load-check "$wt"
  rm "$BATS_TEST_TMPDIR/launch.status"
  stub_script claude <<'SH'
[[ $1 == mcp ]] && exit 0
echo "Started a background session"
SH
  run_bin -1 --separate-stderr claude-assistant --load-check "$wt" --prompt x
  assert_equal "$stderr" "claude-assistant: could not read the session id from: Started a background session"
}

# The model config, the team home's models.toml (team models, sops/models.md), as
# tests/claude-coordinator.bats has it: the assistant launches on the assistant line, the load
# check's on assistant.load-check, and only the assistant's launch is a line of sessions.jsonl.

# models <toml line>...: the team home's models.toml, as those lines.
models() {
  printf '%s\n' "$@" >"$TEAM_HOME/models.toml"
}

# A command line with the model flags given after --name: with_flags <argv> <flag>...
with_flags() {
  jq -c '.[0:3] + $ARGS.positional + .[3:]' --args -- "${@:2}" <<<"$1"
}

# sessions.jsonl's lines, each but its ts.
session_lines() {
  jq -c 'del(.ts)' "$TEAM_HOME/sessions.jsonl"
}

@test "with no models.toml it launches as before, logging the user settings' word" {
  mkdir -p "$HOME/.claude"
  echo '{"model": "opus", "effortLevel": "high"}' >"$HOME/.claude/settings.json"
  run_bin -0 claude-assistant
  assert_equal "$(launcher_calls | tail -n 1)" "$(launch_argv)"
  assert_equal "$(session_lines)" \
    '{"machine":"home-pc","name":"assistant","category":"assistant","model":"opus","model_from":"settings","effort":"high","effort_from":"settings","id":"4d5e6f70"}'
}

@test "the assistant line's model and effort are its flags, its subagent fields its settings' env, all logged" {
  models '"default" = { model = "opus", effort = "high" }' \
    '"assistant" = { model = "sonnet", effort = "medium", subagent_model = "haiku" }' \
    '"coordinator" = { model = "fable" }'
  run_bin -0 claude-assistant
  assert_equal "$(launcher_calls | tail -n 1)" "$(with_flags "$(launch_argv)" --model sonnet --effort medium)"
  assert_equal "$(jq -c '.env | [.CLAUDE_CODE_SUBAGENT_MODEL, has("CLAUDE_CODE_SUBAGENT_EFFORT")]' "$state/assistant.settings.json")" '["haiku",false]'
  assert_equal "$(session_lines)" \
    '{"machine":"home-pc","name":"assistant","category":"assistant","model":"sonnet","model_from":"config","effort":"medium","effort_from":"config","id":"4d5e6f70","subagent_model":"haiku"}'
}

@test "changing the assistant's line between two launches changes the second" {
  models '"default" = { model = "opus", effort = "high" }'
  run_bin -0 claude-assistant
  models '"default" = { model = "opus", effort = "high" }' '"assistant" = { model = "haiku" }'
  run_bin -0 claude-assistant
  assert_equal "$(stub_calls claude | grep -F '"--bg"')" "$(with_flags "$(launch_argv)" --model opus --effort high)
$(with_flags "$(launch_argv)" --model haiku --effort high)"
  assert_equal "$(jq -c '[.model, .model_from]' "$TEAM_HOME/sessions.jsonl")" '["opus","config"]
["haiku","config"]'
}

@test "a models.toml that does not read warns and launches on the settings' word, logged settings" {
  models '"default" = { model = "opus", effort = "hgh" }'
  local first
  first=$("$REPO_ROOT/bin/team" models --check 2>&1 | head -n 1)
  [[ -n $first ]]
  run_bin -0 --separate-stderr claude-assistant
  assert_equal "$stderr" "claude-assistant: models.toml does not read: $first; launching on the settings' model"
  assert_equal "$(launcher_calls | tail -n 1)" "$(launch_argv)"
  assert_equal "$(jq -c '[.model_from, .effort_from]' "$TEAM_HOME/sessions.jsonl")" '["default","default"]'
}

@test "a sessions.jsonl that cannot be written is a warning, and a failed launch logs none" {
  mkdir "$TEAM_HOME/sessions.jsonl"
  run_bin -0 --separate-stderr claude-assistant
  assert_contains "$output" "Started background session 4d5e6f70 (assistant)"
  assert_contains "$stderr" "claude-assistant: could not record the launch in $TEAM_HOME/sessions.jsonl:"
  rmdir "$TEAM_HOME/sessions.jsonl"
  echo 3 >"$BATS_TEST_TMPDIR/launch.status"
  run_bin -3 claude-assistant
  [[ ! -e $TEAM_HOME/sessions.jsonl ]]
}

@test "--load-check launches on assistant.load-check, which falls back to the assistant's, and logs no session" {
  local wt=$BATS_TEST_TMPDIR/load-check
  mkdir -p "$wt"
  models '"default" = { model = "opus", effort = "high" }' '"assistant" = { model = "sonnet", subagent_effort = "low" }'
  run_bin -0 claude-assistant --load-check "$wt"
  assert_equal "$output" 4d5e6f70
  assert_equal "$(launcher_calls | tail -n 1)" "$(with_flags "$(load_check_argv)" --model sonnet --effort high)"
  assert_equal "$(jq -c '.env.CLAUDE_CODE_SUBAGENT_EFFORT' "$state/assistant-load-check.settings.json")" '"low"'
  models '"default" = { model = "opus", effort = "high" }' '"assistant" = { model = "sonnet" }' \
    '"assistant.load-check" = { model = "haiku", effort = "low" }'
  run_bin -0 claude-assistant --load-check "$wt"
  assert_equal "$(launcher_calls | tail -n 1)" "$(with_flags "$(load_check_argv)" --model haiku --effort low)"
  # Its settings are written afresh: the earlier subagent effort is gone.
  assert_equal "$(jq -c '.env | has("CLAUDE_CODE_SUBAGENT_EFFORT")' "$state/assistant-load-check.settings.json")" false
  [[ ! -e $TEAM_HOME/sessions.jsonl ]]
}

@test "its header says where its model and effort come from and that it logs its launch" {
  run_bin -0 claude-assistant --help
  local text
  text=$(tr -s ' \n' '  ' <<<"$output")
  assert_contains "$text" "the assistant line of the team home's models.toml"
  assert_contains "$text" "assistant.load-check"
  assert_contains "$text" "sessions.jsonl"
}

@test "its role triggers exactly its plugin's skills, and its header names the plugin" {
  local role=$REPO_ROOT/roles/assistant.md skills=$REPO_ROOT/plugins/assistant-skills/skills
  # Each "`<name>` skill" the role names, against each directory of the plugin's skills and the
  # code's consult skill (in claude/skills, which every role may name).
  assert_equal "$(grep -oE '`[a-z]+(-[a-z]+)*` skill' "$role" | sed -E 's/^`([^`]*)`.*/\1/' | sort -u | paste -sd ' ')" \
    "$( (cd "$skills" && find . -mindepth 1 -maxdepth 1 -type d -printf '%P\n'; echo consult) | sort | paste -sd ' ')"
  [[ -d $REPO_ROOT/claude/skills/consult ]]
  local skill
  for skill in day walk zone; do
    grep -qF "\`$skill\` skill" "$role"
  done
  run_bin -0 claude-assistant --help
  assert_contains "$(tr -s ' \n' '  ' <<<"$output")" "its skills, day, walk and zone, load from plugins/assistant-skills; no other session loads them"
}
