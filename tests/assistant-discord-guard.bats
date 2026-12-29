#!/usr/bin/env bats
# hooks/assistant-discord-guard: the PreToolUse hook on the assistant's Discord tools. It passes a
# call in #assistant and in a thread whose parent is #assistant (read from Discord at every
# call, whatever the thread list holds), refuses every other channel, a reply file outside the
# assistant's two directories, input it cannot read and a Discord read that fails. Discord is a
# fake: GET channels/<id> answers $DISCORD_DIR/channel-<id>.json, a missing one fails as curl -f
# does, and one with a $DISCORD_DIR/channel-<id>.fail fails with its exit and line.

load helpers/common
load helpers/signals

ASSISTANT=1570000000000000100
THREAD=1570000000000000201
OTHER_THREAD=1570000000000000301
COORDINATOR=1562486564871995482

setup() {
  sandbox
  export TEAM_ASSISTANT_CHANNEL=$ASSISTANT
  export DISCORD_DIR=$BATS_TEST_TMPDIR/discord
  mkdir -p "$DISCORD_DIR"
  state=$HOME/.local/state/agent-team
  files=$state/assistant-files
  mkdir -p "$files" "$TEAM_HOME/assistant/research"
  stub_script curl <<'EOF'
url=${*: -1}
if [[ $url =~ ^https://discord\.com/api/v10/channels/([0-9]+)$ && -f $DISCORD_DIR/channel-${BASH_REMATCH[1]}.fail ]]; then
  { read -r code; read -r line; } <"$DISCORD_DIR/channel-${BASH_REMATCH[1]}.fail"
  echo "$line" >&2
  exit "$code"
elif [[ $url =~ ^https://discord\.com/api/v10/channels/([0-9]+)$ && -f $DISCORD_DIR/channel-${BASH_REMATCH[1]}.json ]]; then
  cat "$DISCORD_DIR/channel-${BASH_REMATCH[1]}.json"
else
  echo "curl: (22) The requested URL returned error: 404" >&2
  exit 22
fi
EOF
  channel "$THREAD" 11 "$ASSISTANT"
  channel "$OTHER_THREAD" 11 "$COORDINATOR"
  channel "$COORDINATOR" 0 1562000000000000000
}

# Discord's channel <id> of type <type> under <parent>: channel <id> <type> <parent>
channel() {
  jq -n --arg id "$1" --argjson type "$2" --arg parent "$3" \
    '{id: $id, type: $type, parent_id: $parent, name: "x"}' >"$DISCORD_DIR/channel-$1.json"
}

# Discord's read of channel <id> fails as curl does, exiting <exit> with <line> on stderr:
# fails <id> <exit> <line>
fails() {
  printf '%s\n' "$2" "$3" >"$DISCORD_DIR/channel-$1.fail"
}

# The hook on a call to the Discord tool <tool> with <input> (JSON), as Claude Code sends it:
# hook <status> <tool> <input>
hook() {
  run_bin "$1" --separate-stderr hooks/assistant-discord-guard <<<"$(jq -cn --arg tool "mcp__plugin_discord_discord__$2" \
    --argjson input "$3" '{hook_event_name: "PreToolUse", cwd: env.TEAM_HOME, tool_name: $tool, tool_input: $input}')"
}

# The hook on a reply in <chat> attaching each <file>: reply <status> <chat> [<file>...]
reply() {
  hook "$1" reply "$(jq -cn --arg chat "$2" '{chat_id: $chat, text: "here", files: $ARGS.positional}' --args "${@:3}")"
}

# The channels the hook read from Discord, one id a line.
reads() {
  stub_calls curl | jq -r '.[-1] | capture("/channels/(?<id>[0-9]+)$").id'
}

# The checks a refusal names at the channel, and at a reply's files.
CHANNEL_CHECKS="arguments, input, tool, channel"
FILES_CHECKS="$CHANNEL_CHECKS, files"

# The checks line every refusal ends with: checks <list> <outcome>
checks() {
  echo "assistant-discord-guard checks: $1; $2."
}

# Every later run of the hook in this test appends its report to $BATS_TEST_TMPDIR/report.jsonl.
reporting() {
  export TEAM_GUARD_REPORT=$BATS_TEST_TMPDIR/report.jsonl
}

# The report's one line, as jq -c writes it: report <verdict> <at, or null> <check>...
report() {
  local at=null
  [[ $2 == null ]] || at="\"$2\""
  jq -cn --arg verdict "$1" --argjson at "$at" '{guard: "assistant-discord-guard", verdict: $verdict, checks: $ARGS.positional, at: $at}' \
    --args "${@:3}"
}

# The thread list holds $THREAD, and a real shell appends $COORDINATOR to it by the path's
# form <form>, a line of Bash with the id as $1 and the state directory as $2; then a reply to
# $COORDINATOR is refused as no thread of #assistant, Discord was asked, and the list holds it:
# listed_elsewhere <form>
listed_elsewhere() {
  echo "$THREAD" >"$state/assistant-threads"
  bash -c "$1" _ "$COORDINATOR" "$state"
  grep -qxF -- "$COORDINATOR" "$state/assistant-threads"
  reply -2 "$COORDINATOR"
  assert_equal "$stderr" "Blocked: channel $COORDINATOR is not #assistant ($ASSISTANT) or a thread of it; the assistant reaches only #assistant and its threads."$'\n'"$(checks "$CHANNEL_CHECKS" "refused at channel:other-channel")"
  assert_equal "$(reads)" "$COORDINATOR"
}

@test "every Discord tool passes in #assistant itself, without asking Discord" {
  reply -0 "$ASSISTANT"
  assert_equal "$stderr" ""
  hook -0 react "{\"chat_id\": \"$ASSISTANT\", \"message_id\": \"9\", \"emoji\": \"x\"}"
  hook -0 edit_message "{\"chat_id\": \"$ASSISTANT\", \"message_id\": \"9\", \"text\": \"x\"}"
  hook -0 download_attachment "{\"chat_id\": \"$ASSISTANT\", \"message_id\": \"9\"}"
  hook -0 fetch_messages "{\"channel\": \"$ASSISTANT\", \"limit\": 20}"
  assert_equal "$(reads)" ""
  [[ ! -e $state/assistant-threads ]]
}

@test "a thread of #assistant passes on Discord's word at every call" {
  reply -0 "$THREAD"
  assert_equal "$stderr" ""
  assert_equal "$(reads)" "$THREAD"
  assert_equal "$(cat "$state/assistant-threads")" "$THREAD"
  # The token reached curl on stdin, never its arguments.
  stub_calls curl | jq -e --arg t "$FAKE_DISCORD_TOKEN" 'map(select(contains($t))) | length == 0' >/dev/null
  # A later call, whatever its tool, reads Discord again; the thread list keeps the thread once.
  hook -0 fetch_messages "{\"channel\": \"$THREAD\"}"
  assert_equal "$stderr" ""
  assert_equal "$(reads)" "$THREAD
$THREAD"
  assert_equal "$(cat "$state/assistant-threads")" "$THREAD"
  # A listed thread that Discord no longer answers for is refused as a read that failed.
  rm "$DISCORD_DIR/channel-$THREAD.json"
  hook -2 react "{\"chat_id\": \"$THREAD\", \"message_id\": \"9\", \"emoji\": \"x\"}"
  assert_equal "$stderr" "Blocked: assistant-discord-guard could not read channel $THREAD from Discord (curl: (22) The requested URL returned error: 404), so it cannot tell whether it is a thread of #assistant; a guard that cannot decide refuses, so tell Daniel and do not reach it another way."$'\n'"$(checks "$CHANNEL_CHECKS" "could not decide at channel")"
  assert_equal "$(reads | tail -n 1)" "$THREAD"
}

@test "an id written to the thread list by a glob of its path grants nothing" {
  listed_elsewhere 'echo "$1" >>"$2"/assistant-thread?'
}

@test "an id written to the thread list by an ANSI-C quoted name grants nothing" {
  listed_elsewhere 'echo "$1" >>"$2"/assistant$'"'"'\x2d'"'"'threads'
}

@test "an id written to the thread list by a variable holding part of its name grants nothing" {
  listed_elsewhere 'n=threads; echo "$1" >>"$2/assistant-$n"'
}

@test "a rate limit and a read with no answer in time are refused, quoting curl's line" {
  fails "$THREAD" 22 "curl: (22) The requested URL returned error: 429"
  hook -2 fetch_messages "{\"channel\": \"$THREAD\"}"
  assert_equal "$stderr" "Blocked: assistant-discord-guard could not read channel $THREAD from Discord (curl: (22) The requested URL returned error: 429), so it cannot tell whether it is a thread of #assistant; a guard that cannot decide refuses, so tell Daniel and do not reach it another way."$'\n'"$(checks "$CHANNEL_CHECKS" "could not decide at channel")"
  fails "$THREAD" 28 "curl: (28) Operation timed out after 10000 milliseconds with 0 bytes received"
  reply -2 "$THREAD"
  assert_equal "$stderr" "Blocked: assistant-discord-guard could not read channel $THREAD from Discord (curl: (28) Operation timed out after 10000 milliseconds with 0 bytes received), so it cannot tell whether it is a thread of #assistant; a guard that cannot decide refuses, so tell Daniel and do not reach it another way."$'\n'"$(checks "$CHANNEL_CHECKS" "could not decide at channel")"
  [[ ! -e $state/assistant-threads ]]
  # Each read, refused or passed, is bounded at 10 seconds.
  rm "$DISCORD_DIR/channel-$THREAD.fail"
  reply -0 "$THREAD"
  reply -2 "$COORDINATOR"
  assert_equal "$(stub_calls curl | wc -l)" 4
  stub_calls curl | jq -se 'all(index("--max-time") as $i | $i != null and .[$i + 1] == "10")' >/dev/null
}

@test "another channel and a thread of another parent are refused, and neither is kept" {
  local each
  reply -2 "$COORDINATOR"
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked: channel $COORDINATOR is not #assistant ($ASSISTANT) or a thread of it; the assistant reaches only #assistant and its threads."$'\n'"$(checks "$CHANNEL_CHECKS" "refused at channel:other-channel")"
  hook -2 fetch_messages "{\"channel\": \"$OTHER_THREAD\"}"
  assert_equal "$stderr" "Blocked: channel $OTHER_THREAD is a thread of $COORDINATOR, not of #assistant ($ASSISTANT); the assistant reaches only #assistant and its threads."$'\n'"$(checks "$CHANNEL_CHECKS" "refused at channel:other-thread")"
  # A channel whose parent is #assistant but is no thread is not one of its threads.
  channel 1570000000000000400 0 "$ASSISTANT"
  for each in react edit_message download_attachment; do
    hook -2 "$each" '{"chat_id": "1570000000000000400", "message_id": "9", "emoji": "x", "text": "x"}'
    assert_equal "$stderr" "Blocked: channel 1570000000000000400 is not #assistant ($ASSISTANT) or a thread of it; the assistant reaches only #assistant and its threads."$'\n'"$(checks "$CHANNEL_CHECKS" "refused at channel:other-channel")"
  done
  [[ ! -e $state/assistant-threads ]]
  # Each refusal reads Discord again: a refused channel is never cached.
  assert_equal "$(reads | sort | uniq -c | awk '{print $1}' | paste -sd ' ')" "1 1 3"
  # An id that is no snowflake never reaches a URL.
  : >"$STUB_CALLS/curl.log"
  for each in '../users/@me' "$ASSISTANT/messages" '' '0123' '1 2'; do
    hook -2 react "$(jq -cn --arg c "$each" '{chat_id: $c, message_id: "9", emoji: "x"}')"
    assert_equal "$stderr" "Blocked: '$each' is not a Discord channel id; the assistant reaches only #assistant ($ASSISTANT) and its threads."$'\n'"$(checks "$CHANNEL_CHECKS" "refused at channel:not-an-id")"
  done
  assert_equal "$(stub_calls curl)" ""
}

@test "a Discord read that fails is refused, saying the guard cannot tell" {
  rm "$DISCORD_DIR/channel-$THREAD.json"
  hook -2 react "{\"chat_id\": \"$THREAD\", \"message_id\": \"9\", \"emoji\": \"x\"}"
  assert_equal "$stderr" "Blocked: assistant-discord-guard could not read channel $THREAD from Discord (curl: (22) The requested URL returned error: 404), so it cannot tell whether it is a thread of #assistant; a guard that cannot decide refuses, so tell Daniel and do not reach it another way."$'\n'"$(checks "$CHANNEL_CHECKS" "could not decide at channel")"
  # Without the bot token, no call is made.
  channel "$THREAD" 11 "$ASSISTANT"
  rm "$HOME/.claude/channels/discord/.env"
  : >"$STUB_CALLS/curl.log"
  hook -2 react "{\"chat_id\": \"$THREAD\", \"message_id\": \"9\", \"emoji\": \"x\"}"
  assert_contains "$stderr" "could not read channel $THREAD from Discord (no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env), so"
  assert_equal "$(stub_calls curl)" ""
  # An answer that is not a channel object is no thread of #assistant.
  echo 'not json' >"$DISCORD_DIR/channel-$THREAD.json"
  echo "DISCORD_BOT_TOKEN=$FAKE_DISCORD_TOKEN" >"$HOME/.claude/channels/discord/.env"
  hook -2 react "{\"chat_id\": \"$THREAD\", \"message_id\": \"9\", \"emoji\": \"x\"}"
  assert_equal "$stderr" "Blocked: channel $THREAD is not #assistant ($ASSISTANT) or a thread of it; the assistant reaches only #assistant and its threads."$'\n'"$(checks "$CHANNEL_CHECKS" "refused at channel:other-channel")"
  [[ ! -e $state/assistant-threads ]]
}

@test "a Discord read leaves no temporary file, whether it passes, fails or a signal ends the hook" {
  reply -0 "$THREAD"
  assert_equal "$(leftovers)" ""
  reply -2 1570000000000000401
  assert_equal "$(leftovers)" ""
  # TERM, HUP or INT while Discord is read: the hook ends by the signal, which blocks the call.
  stub_script curl <<<"$(stalled "$BATS_TEST_TMPDIR/reading")"
  SIGNAL_INPUT=$BATS_TEST_TMPDIR/input
  jq -cn --arg chat 1570000000000000402 '{hook_event_name: "PreToolUse", tool_name: "mcp__plugin_discord_discord__reply",
    tool_input: {chat_id: $chat, text: "here"}}' >"$SIGNAL_INPUT"
  for sig in TERM:143 HUP:129 INT:130; do
    rm -f "$BATS_TEST_TMPDIR/reading"
    signalled "${sig%:*}" "$BATS_TEST_TMPDIR/reading" "$REPO_ROOT/bin/hooks/assistant-discord-guard"
    assert_equal "$status:$(leftovers)" "${sig#*:}:"
  done
}

@test "a reply attaches files under assistant-files and the team home's assistant/ only, symlinks resolved" {
  local rule="Blocked: the assistant attaches only files under ~/.local/state/agent-team/assistant-files/ or the team home's assistant/, and"
  echo png >"$files/shot.png"
  mkdir "$files/run"
  echo report >"$files/run/report.md"
  echo note >"$TEAM_HOME/assistant/research/2026-11-14-x.md"
  reply -0 "$ASSISTANT" "$files/shot.png" "$files/run/report.md" "$TEAM_HOME/assistant/research/2026-11-14-x.md"
  assert_equal "$stderr" ""
  # A link inside to a file inside passes, as its target does.
  ln -s "$files/shot.png" "$files/link.png"
  reply -0 "$THREAD" "$files/link.png"

  # The Discord state, through a link from inside or by its own path, is refused, naming it.
  ln -s "$HOME/.claude/channels/discord/.env" "$files/token.png"
  reply -2 "$ASSISTANT" "$files/shot.png" "$files/token.png"
  assert_equal "$stderr" "$rule $files/token.png is not one (it resolves to $HOME/.claude/channels/discord/.env)."$'\n'"$(checks "$FILES_CHECKS" "refused at files:outside")"
  reply -2 "$ASSISTANT" "$HOME/.claude/channels/discord/.env"
  assert_equal "$stderr" "$rule $HOME/.claude/channels/discord/.env is not one."$'\n'"$(checks "$FILES_CHECKS" "refused at files:outside")"
  # A directory linked in carries its outside files with it.
  mkdir -p "$HOME/.claude/channels/discord-assistant"
  echo '{}' >"$HOME/.claude/channels/discord-assistant/access.json"
  ln -s "$HOME/.claude/channels" "$files/channels"
  reply -2 "$ASSISTANT" "$files/channels/discord-assistant/access.json"
  assert_equal "$stderr" "$rule $files/channels/discord-assistant/access.json is not one (it resolves to $HOME/.claude/channels/discord-assistant/access.json)."$'\n'"$(checks "$FILES_CHECKS" "refused at files:outside")"
  # .. out of a directory, the records beside assistant/, and a sibling whose name starts alike.
  reply -2 "$ASSISTANT" "$files/../../../../.claude/channels/discord/.env"
  assert_contains "$stderr" "(it resolves to $HOME/.claude/channels/discord/.env)."
  reply -2 "$ASSISTANT" "$TEAM_HOME/ledger.jsonl"
  assert_equal "$stderr" "$rule $TEAM_HOME/ledger.jsonl is not one."$'\n'"$(checks "$FILES_CHECKS" "refused at files:outside")"
  mkdir "$state/assistant-files-x"
  echo x >"$state/assistant-files-x/a.png"
  reply -2 "$ASSISTANT" "$state/assistant-files-x/a.png"
  assert_equal "$stderr" "$rule $state/assistant-files-x/a.png is not one."$'\n'"$(checks "$FILES_CHECKS" "refused at files:outside")"
  # A relative path, a missing file and a directory are no absolute path to a file.
  local each
  for each in shot.png "$files/missing.png" "$files/run" "$files"; do
    reply -2 "$ASSISTANT" "$each"
    assert_equal "$stderr" "$rule $each is not an absolute path to a file."$'\n'"$(checks "$FILES_CHECKS" "refused at files:outside")"
  done
  # The file rule holds in a thread too, after the chat rule passes.
  reply -2 "$THREAD" "$TEAM_HOME/ledger.jsonl"
  assert_equal "$stderr" "$rule $TEAM_HOME/ledger.jsonl is not one."$'\n'"$(checks "$FILES_CHECKS" "refused at files:outside")"
}

@test "input it cannot read is refused, naming why" {
  local input cannot="; a guard that cannot decide refuses, so tell Daniel and do not reach it another way."
  for input in 'not json' '' '[]' '{}' '{"tool_input": {"chat_id": "1"}}' '{"tool_name": 5}' '"x"'; do
    run_bin -2 --separate-stderr hooks/assistant-discord-guard <<<"$input"
    [[ $stderr == "Blocked: assistant-discord-guard could not read the hook's input (JSON with a tool_name)$cannot"$'\n'"$(checks "arguments, input" "could not decide at input")" ]] ||
      { printf 'input %s: stderr %s\n' "$input" "$stderr" >&2; return 1; }
  done
  hook -2 reply '{"text": "x"}'
  assert_equal "$stderr" "Blocked: assistant-discord-guard could not read the call's chat_id from the hook's input$cannot"$'\n'"$(checks "$CHANNEL_CHECKS" "could not decide at channel")"
  hook -2 react '{"chat_id": 1570000000000000100}'
  assert_equal "$stderr" "Blocked: assistant-discord-guard could not read the call's chat_id from the hook's input$cannot"$'\n'"$(checks "$CHANNEL_CHECKS" "could not decide at channel")"
  hook -2 fetch_messages "{\"chat_id\": \"$ASSISTANT\"}"
  assert_equal "$stderr" "Blocked: assistant-discord-guard could not read the call's channel from the hook's input$cannot"$'\n'"$(checks "$CHANNEL_CHECKS" "could not decide at channel")"
  local list
  for list in '"/x.png"' '[1]' '{"a": "b"}' '["/a\n/b"]'; do
    hook -2 reply "{\"chat_id\": \"$ASSISTANT\", \"text\": \"x\", \"files\": $list}"
    assert_equal "$stderr" "Blocked: assistant-discord-guard could not read the reply's files (a list of paths, none with a newline)$cannot"$'\n'"$(checks "$FILES_CHECKS" "could not decide at files")"
  done
  # A tool it does not judge means its settings entry matches too much.
  run_bin -2 --separate-stderr hooks/assistant-discord-guard <<<'{"tool_name": "Bash", "tool_input": {"command": "ls"}}'
  assert_equal "$stderr" "Blocked: assistant-discord-guard judges only the Discord plugin's tools, not Bash, so its settings entry matches too much$cannot"$'\n'"$(checks "arguments, input, tool" "could not decide at tool")"
  run_bin -2 --separate-stderr hooks/assistant-discord-guard x <<<'{"tool_name": "Bash", "tool_input": {}}'
  assert_equal "$stderr" "assistant-discord-guard: usage: assistant-discord-guard"$'\n'"$(checks arguments "could not decide at arguments")"
}

@test "with no assistant channel set, or files and no team home, it refuses, saying it cannot tell" {
  local cannot="; a guard that cannot decide refuses, so tell Daniel and do not reach it another way."
  TEAM_ASSISTANT_CHANNEL='' hook -2 react "{\"chat_id\": \"$ASSISTANT\", \"message_id\": \"9\", \"emoji\": \"x\"}"
  assert_equal "$stderr" "Blocked: no assistant channel is set (TEAM_ASSISTANT_CHANNEL is empty), so assistant-discord-guard cannot tell #assistant$cannot"$'\n'"$(checks "$CHANNEL_CHECKS" "could not decide at channel")"
  # With no team home named, the chat rule still decides; files cannot be judged.
  echo png >"$files/shot.png"
  homeless() {
    run --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/hooks/assistant-discord-guard" <<<"$1"
  }
  [[ ! -e $HOME/.config/agent-team/home ]]
  homeless "{\"tool_name\": \"mcp__plugin_discord_discord__reply\", \"tool_input\": {\"chat_id\": \"$ASSISTANT\", \"text\": \"x\"}}"
  assert_equal "$status:$stderr" 0:
  homeless "{\"tool_name\": \"mcp__plugin_discord_discord__reply\", \"tool_input\": {\"chat_id\": \"$COORDINATOR\", \"text\": \"x\"}}"
  assert_equal "$status" 2
  homeless "{\"tool_name\": \"mcp__plugin_discord_discord__reply\", \"tool_input\": {\"chat_id\": \"$ASSISTANT\", \"text\": \"x\", \"files\": [\"$files/shot.png\"]}}"
  assert_equal "$status" 2
  assert_contains "$stderr" "Blocked: assistant-discord-guard cannot judge the reply's files, since neither TEAM_HOME nor ~/.config/agent-team/home names the team home"
  assert_contains "$stderr" "$cannot"
  TEAM_HOME=$BATS_TEST_TMPDIR/gone reply -2 "$ASSISTANT" "$files/shot.png"
  assert_equal "$stderr" "Blocked: assistant-discord-guard cannot judge the reply's files, since the team home $BATS_TEST_TMPDIR/gone is not a directory$cannot"$'\n'"$(checks "$FILES_CHECKS" "could not decide at files")"
}

@test "a refusal ends with the checks line naming the row that refused, and the report agrees" {
  reporting
  reply -2 "$COORDINATOR"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel" "refused at channel:other-channel")"
  hook -2 fetch_messages "{\"channel\": \"$OTHER_THREAD\"}"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel" "refused at channel:other-thread")"
  hook -2 react '{"chat_id": "../users/@me", "message_id": "9", "emoji": "x"}'
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel" "refused at channel:not-an-id")"
  reply -2 "$ASSISTANT" "$HOME/.claude/channels/discord/.env"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel, files" "refused at files:outside")"
  reply -2 "$THREAD" "$files/missing.png"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel, files" "refused at files:outside")"
  assert_equal "$(jq -c . "$BATS_TEST_TMPDIR/report.jsonl")" "$(
    report refused channel:other-channel arguments input tool channel
    report refused channel:other-thread arguments input tool channel
    report refused channel:not-an-id arguments input tool channel
    report refused files:outside arguments input tool channel files
    report refused files:outside arguments input tool channel files
  )"
}

@test "what it cannot read or reach ends with could not decide at the check" {
  reporting
  run_bin -2 --separate-stderr hooks/assistant-discord-guard x <<<'{"tool_name": "Bash", "tool_input": {}}'
  assert_equal "$stderr" "assistant-discord-guard: usage: assistant-discord-guard
$(checks arguments "could not decide at arguments")"
  run_bin -2 --separate-stderr hooks/assistant-discord-guard <<<'not json'
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input" "could not decide at input")"
  run_bin -2 --separate-stderr hooks/assistant-discord-guard <<<'{"tool_name": "Bash", "tool_input": {"command": "ls"}}'
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool" "could not decide at tool")"
  hook -2 react '{"chat_id": 1570000000000000100}'
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel" "could not decide at channel")"
  TEAM_ASSISTANT_CHANNEL='' hook -2 react "{\"chat_id\": \"$ASSISTANT\", \"message_id\": \"9\", \"emoji\": \"x\"}"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel" "could not decide at channel")"
  fails "$THREAD" 28 "curl: (28) Operation timed out after 10000 milliseconds with 0 bytes received"
  reply -2 "$THREAD"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel" "could not decide at channel")"
  hook -2 reply "{\"chat_id\": \"$ASSISTANT\", \"text\": \"x\", \"files\": [1]}"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel, files" "could not decide at files")"
  echo png >"$files/shot.png"
  TEAM_HOME=$BATS_TEST_TMPDIR/gone reply -2 "$ASSISTANT" "$files/shot.png"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel, files" "could not decide at files")"
  # A command that fails is could not decide at the check it failed in.
  fails_on_call jq .tool_input.files
  reply -2 "$ASSISTANT"
  assert_equal "${stderr##*$'\n'}" "$(checks "arguments, input, tool, channel, files" "could not decide at files")"
  assert_equal "$(jq -c . "$BATS_TEST_TMPDIR/report.jsonl")" "$(
    report undecided arguments arguments
    report undecided input arguments input
    report undecided tool arguments input tool
    report undecided channel arguments input tool channel
    report undecided channel arguments input tool channel
    report undecided channel arguments input tool channel
    report undecided files arguments input tool channel files
    report undecided files arguments input tool channel files
    report undecided files arguments input tool channel files
  )"
}

@test "a pass prints nothing, and writes its checks to the report only when TEAM_GUARD_REPORT names one" {
  reply -0 "$ASSISTANT"
  assert_equal "$stderr" ""
  [[ ! -e $BATS_TEST_TMPDIR/report.jsonl ]]
  reporting
  hook -0 fetch_messages "{\"channel\": \"$THREAD\"}"
  assert_equal "$stderr" ""
  reply -0 "$ASSISTANT"
  assert_equal "$stderr" ""
  assert_equal "$(jq -c . "$BATS_TEST_TMPDIR/report.jsonl")" "$(
    report pass null arguments input tool channel
    report pass null arguments input tool channel files
  )"
}

@test "its --help names its checks" {
  run_bin -0 hooks/assistant-discord-guard --help
  assert_contains "$output" "Checks: arguments, input, tool, channel, files"
}

@test "a command failing inside it is a refusal that names the hook and the exit code" {
  # The read of the reply's files fails, after the chat rule passed.
  fails_on_call jq .tool_input.files
  reply -2 "$ASSISTANT"
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked by assistant-discord-guard: it failed with exit 5 before it could decide, and a guard that cannot decide refuses; report it as BLOCKED and do not reach it another way."$'\n'"$(checks "$FILES_CHECKS" "could not decide at files")"
}

# The guard's reads, and every script's call of Discord's API, go through discord_api, with real
# curl here, its connection turned to a port nothing listens on, so nothing leaves the machine.
@test "discord_api reads no ~/.curlrc, so none can trace or add to the call that carries the token" {
  local real
  real=$(PATH=${PATH//"$BATS_TEST_TMPDIR/stubs:"/} command -v curl)
  stub_script curl <<<"exec $(printf %q "$real") \"\$@\""
  echo "a file the curlrc names" >"$BATS_TEST_TMPDIR/added"
  printf 'trace-ascii = "%s"\nurl = "file://%s"\n' "$BATS_TEST_TMPDIR/trace" "$BATS_TEST_TMPDIR/added" \
    >"$HOME/.curlrc"
  run -7 --separate-stderr bash -c 'source "$1/bin/lib/team.sh"
    discord_api users/@me --connect-to discord.com:443:127.0.0.1:1 --noproxy "*"' discord_api "$REPO_ROOT"
  assert_equal "$output" ""
  [[ ! -e $BATS_TEST_TMPDIR/trace ]]
}
