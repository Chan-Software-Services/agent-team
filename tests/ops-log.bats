#!/usr/bin/env bats
# hooks/ops-log: the ops session's PreToolUse, PostToolUse and PostToolUseFailure hook appends
# every production tool call to the task's ops log, masked and without results, and blocks any
# production call it cannot log, a read included, ending its refusal with its checks line.

load helpers/common

setup() {
  sandbox
  taskdir=$TEAM_HOME/tasks/T7
  log=$taskdir/ops-log.md
  mkdir -p "$taskdir"
  wt=$HOME/wt
  mkdir -p "$wt"
  export CLAUDE_PROJECT_DIR=$wt
}

# hook_input <event> <tool name> <tool input JSON> [<extra fields JSON>]: the JSON Claude Code
# sends the hook for an MCP tool call, as the hooks docs record it.
hook_input() {
  jq -cn --arg event "$1" --arg tool "$2" --argjson input "$3" --argjson extra "${4:-{\}}" --arg cwd "$wt" '{
    session_id: "0b5c1f7e-3d7a-4f7e-9c51-2a7d1e0c9b44",
    transcript_path: "/home/u/.claude/projects/-home-u-wt/0b5c1f7e-3d7a-4f7e-9c51-2a7d1e0c9b44.jsonl",
    cwd: $cwd, permission_mode: "auto", hook_event_name: $event,
    tool_name: $tool, tool_input: $input, tool_use_id: "toolu_01ABC123",
    mcp_server: {name: ($tool | split("__")[1]), source: "dynamic"}} + $extra'
}

# hook <expected status> <hook input>: run the hook on that input, as Claude Code does.
hook() {
  run_bin "$1" --separate-stderr hooks/ops-log "$taskdir" <<<"$2"
}

TIME='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'

# The log's lines after its header, with each line's time replaced by TIME.
entries() {
  tail -n +3 "$log" | sed -E "s/^- $TIME /- TIME /"
}

READ_INPUT='{"database":"conventioner","collection":"markets","filter":{"phase":"open"},"projection":{"_id":1,"phase":1},"limit":20}'

@test "a read is logged as requested, then ran, without its result" {
  hook -0 "$(hook_input PreToolUse mcp__prod-read__find "$READ_INPUT")"
  assert_equal "$output$stderr" ""
  hook -0 "$(hook_input PostToolUse mcp__prod-read__find "$READ_INPUT" \
    '{"tool_response": [{"type": "text", "text": "{\"_id\": \"65a1\", \"phase\": \"open\", \"owner\": \"Secret Owner\"}"}], "duration_ms": 41}')"
  assert_equal "$output$stderr" ""
  assert_equal "$(head -n 1 "$log")" '# Ops log of T7'
  assert_equal "$(sed -n 2p "$log")" ''
  assert_equal "$(entries)" "- TIME requested \`prod-read\` \`find\` \`$READ_INPUT\`
- TIME ran \`prod-read\` \`find\` \`$READ_INPUT\`"
  grep -Eq "^- $TIME requested " "$log"
  run -1 grep -q -e 65a1 -e 'Secret Owner' -e tool_response "$log"
}

@test "a write that ran is logged, with every email address in its input masked at any depth" {
  local input='{"database":"conventioner","collection":"users","filter":{"email":"Ann.Lee+x@Example.co.uk","$or":[{"contact":{"emails":["bo@ex.io","not an address"]}},{"note":"mail cy_d@sub.ex.org now"}]},"update":{"$set":{"owner":"dee@ex.com"}},"regex":"^eve\\.f@ex\\.com$"}'
  hook -0 "$(hook_input PreToolUse mcp__prod-write__update-many "$input")"
  hook -0 "$(hook_input PostToolUse mcp__prod-write__update-many "$input" \
    '{"tool_response": [{"type": "text", "text": "Matched 1 document, modified 1: gus@ex.com"}]}')"
  local masked='{"database":"conventioner","collection":"users","filter":{"email":"<email>","$or":[{"contact":{"emails":["<email>","not an address"]}},{"note":"mail <email> now"}]},"update":{"$set":{"owner":"<email>"}},"regex":"^<email>$"}'
  assert_equal "$(entries)" "- TIME requested \`prod-write\` \`update-many\` \`$masked\`
- TIME ran \`prod-write\` \`update-many\` \`$masked\`"
  run -1 grep -q -e @ -e Matched "$log"
}

@test "a write's phone numbers are masked in any common form, and its dates, ids, UUIDs, epochs and counts are kept" {
  local input='{"database":"conventioner","collection":"vendors","filter":{"_id":"65a1f3c2b9e8d7a6f5e4d3c2","id":"12345678-1234-4abc-8def-123456789012","market_id":"6c1e9a4e-2b7d-4f0c-9d3e-8a1b2c3d4e5f","since":"2026-10-23T12:28:00Z","day":"2026-10-23","at":"1729700000000"},"update":{"$set":{"phone":"+1 604 555 0101","alt":["(604) 555-0102","6045550103","604.555.0105"],"note":"call +16045550104 or room 12, ref x6045550106"}},"limit":20}'
  hook -0 "$(hook_input PreToolUse mcp__prod-write__update-many "$input")"
  local masked='{"database":"conventioner","collection":"vendors","filter":{"_id":"65a1f3c2b9e8d7a6f5e4d3c2","id":"12345678-1234-4abc-8def-123456789012","market_id":"6c1e9a4e-2b7d-4f0c-9d3e-8a1b2c3d4e5f","since":"2026-10-23T12:28:00Z","day":"2026-10-23","at":"1729700000000"},"update":{"$set":{"phone":"<phone>","alt":["<phone>","<phone>","<phone>"],"note":"call <phone> or room 12, ref x6045550106"}},"limit":20}'
  assert_equal "$(entries)" "- TIME requested \`prod-write\` \`update-many\` \`$masked\`"
  run -1 grep -q -e '555 0101' -e '555-0102' -e 6045550103 -e +16045550104 -e '555.0105' "$log"
}

@test "a failed write is logged with its error's first line, masked, and nothing else of the error" {
  local input='{"database":"conventioner","collection":"ops_checks","filter":{"_id":"65a1"},"update":{"$set":{"by":"hal@ex.com"}}}'
  hook -0 "$(hook_input PostToolUseFailure mcp__prod-write__update-one "$input" \
    '{"error": "MongoServerError: Document failed validation for ivy.k@ex.com\n{\"failingDocument\": {\"owner\": \"jo@ex.com\", \"name\": \"Jo Private\"}}", "is_interrupt": false}')"
  assert_equal "$output$stderr" ""
  assert_equal "$(entries)" "- TIME failed \`prod-write\` \`update-one\` \`{\"database\":\"conventioner\",\"collection\":\"ops_checks\",\"filter\":{\"_id\":\"65a1\"},\"update\":{\"\$set\":{\"by\":\"<email>\"}}}\` error \`MongoServerError: Document failed validation for <email>\`"
  run -1 grep -q -e @ -e failingDocument -e 'Jo Private' "$log"
}

@test "any production call whose log cannot be written is blocked at log:unwritten, a read included" {
  local input='{"database":"conventioner","collection":"ops_checks","filter":{"_id":"65a1"},"update":{"$set":{"n":1}}}'
  local line='ops-log checks: arguments, input, log; refused at log:unwritten.'
  mkdir "$log"
  hook -2 "$(hook_input PreToolUse mcp__prod-write__update-one "$input")"
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked: this production call could not be logged to $log, so it does not run."$'\n'"$line"
  # A read is refused as a write is: no production call runs unrecorded.
  hook -2 "$(hook_input PreToolUse mcp__prod-read__find "$READ_INPUT")"
  assert_equal "$stderr" "Blocked: this production call could not be logged to $log, so it does not run."$'\n'"$line"
  # After the call, a lost line is shown to the agent (exit 2 does not block there), a read's too.
  local name
  for name in mcp__prod-write__update-one mcp__prod-read__find; do
    hook -2 "$(hook_input PostToolUse "$name" "$input" '{"tool_response": []}')"
    assert_equal "$stderr" "ops-log: this production call ran but could not be logged to $log; say so in your report."$'\n'"$line"
    hook -2 "$(hook_input PostToolUseFailure "$name" "$input" '{"error": "x", "is_interrupt": false}')"
    assert_equal "$stderr" "ops-log: this production call failed but could not be logged to $log; say so in your report."$'\n'"$line"
  done
}

@test "a call is blocked when its input cannot be read, could not decide at input" {
  local line='ops-log checks: arguments, input; could not decide at input.' raw
  for raw in 'not json' '[]' '{"hook_event_name": "PreToolUse", "tool_input": {}}' \
    '{"tool_name": "mcp__prod-read__find", "tool_input": {}}' '{"hook_event_name": "PreToolUse", "tool_name": "Read", "tool_input": {}}'; do
    hook -2 "$raw"
    assert_equal "$output" ""
    assert_equal "$stderr" "Blocked: ops-log could not read this call's event (JSON naming a production tool and its hook event), so it cannot log it and the call does not run."$'\n'"$line"
  done
  [[ ! -e $log ]]
  # After the call, an event it cannot read is a line it could not log.
  hook -2 '{"hook_event_name": "PostToolUse", "tool_input": {}}'
  assert_equal "$stderr" "ops-log: this production call ran but could not be logged to $log; say so in your report."$'\n'"$line"
  # A missing log directory is a log that cannot be written.
  rm -r "${taskdir:?}"
  hook -2 "$(hook_input PreToolUse mcp__prod-write__insert-many '{"documents":[]}')"
  assert_equal "${stderr##*$'\n'}" 'ops-log checks: arguments, input, log; refused at log:unwritten.'
}

@test "on a machine that names no team home every call is refused, could not decide at input, and a call that ran is reported as unlogged" {
  [[ ! -e $HOME/.config/agent-team/home ]]
  local why="ops-log runs only on a machine that names its team home: neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  local checks="ops-log checks: arguments, input; could not decide at input."
  run -2 --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/hooks/ops-log" "$taskdir" <<<"$(hook_input PreToolUse mcp__prod-read__find '{}')"
  assert_equal "$output" ""
  assert_equal "$stderr" "Blocked: $why"$'\n'"$checks"
  # After the call, it has already run: the agent is told it went unlogged, to say so in its report.
  run -2 --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/hooks/ops-log" "$taskdir" <<<"$(hook_input PostToolUse mcp__prod-write__update-many '{}')"
  assert_equal "$output" ""
  assert_equal "$stderr" "ops-log: this production call ran but could not be logged to $log; say so in your report."$'\n'"$why"$'\n'"$checks"
  run -2 --separate-stderr env -u TEAM_HOME "$REPO_ROOT/bin/hooks/ops-log" "$taskdir" <<<"$(hook_input PostToolUseFailure mcp__prod-read__find '{}' '{"error": "x"}')"
  assert_equal "$stderr" "ops-log: this production call failed but could not be logged to $log; say so in your report."$'\n'"$why"$'\n'"$checks"
  [[ ! -e $log ]]
}

@test "a wrong argument refuses every call, could not decide at arguments, and --help names its checks" {
  run_bin -2 --separate-stderr hooks/ops-log "$taskdir" extra <<<"$(hook_input PreToolUse mcp__prod-read__find '{}')"
  assert_equal "${stderr##*$'\n'}" 'ops-log checks: arguments; could not decide at arguments.'
  run_bin -2 --separate-stderr hooks/ops-log <<<"$(hook_input PreToolUse mcp__prod-read__find '{}')"
  assert_equal "${stderr##*$'\n'}" 'ops-log checks: arguments; could not decide at arguments.'
  [[ ! -e $log ]]
  run_bin -0 hooks/ops-log --help
  assert_contains "$output" "Checks: arguments, input, log"
  assert_contains "$output" "ops-log checks: arguments, input, log; refused at log:unwritten."
}

@test "a logged call passes in silence, and writes its checks to the report only when one is named" {
  hook -0 "$(hook_input PreToolUse mcp__prod-read__find "$READ_INPUT")"
  assert_equal "$output$stderr" ""
  local report=$BATS_TEST_TMPDIR/report.jsonl
  TEAM_GUARD_REPORT=$report hook -0 "$(hook_input PostToolUse mcp__prod-read__find "$READ_INPUT" '{"tool_response": []}')"
  assert_equal "$output$stderr" ""
  assert_equal "$(jq -c . "$report")" '{"guard":"ops-log","verdict":"pass","checks":["arguments","input","log"],"at":null}'
  mkdir -p "$BATS_TEST_TMPDIR/unwritable/ops-log.md"
  TEAM_GUARD_REPORT=$report run_bin -2 --separate-stderr hooks/ops-log "$BATS_TEST_TMPDIR/unwritable" <<<"$(hook_input PreToolUse mcp__prod-read__find '{}')"
  assert_equal "$(tail -n 1 "$report" | jq -c .)" '{"guard":"ops-log","verdict":"refused","checks":["arguments","input","log"],"at":"log:unwritten"}'
}

@test "the plugin form of a tool name is logged with its toolkit, and an unknown server counts as a write" {
  hook -0 "$(hook_input PreToolUse mcp__plugin_prod-read_prod-read__count '{"collection":"markets"}')"
  hook -0 "$(hook_input PreToolUse mcp__plugin_prod-write_prod-write__delete-many '{"collection":"ops_checks"}')"
  assert_equal "$(entries)" '- TIME requested `prod-read` `count` `{"collection":"markets"}`
- TIME requested `prod-write` `delete-many` `{"collection":"ops_checks"}`'
  rm "$log"
  mkdir "$log"
  hook -2 "$(hook_input PreToolUse mcp__plugin_prod-read_prod-read__count '{}')"
  hook -2 "$(hook_input PreToolUse mcp__prod-readwrite__count '{}')"
}

@test "a vercel-read call is logged as a read in both name forms, its input masked, and blocked when its line is lost" {
  local input='{"project":"back-end","deployment":"dpl_8xYz","levels":["error"],"note":"from ann@ex.com, +1 604 555 0101"}'
  local masked='{"project":"back-end","deployment":"dpl_8xYz","levels":["error"],"note":"from <email>, <phone>"}'
  hook -0 "$(hook_input PreToolUse mcp__vercel-read__runtime-logs "$input")"
  hook -0 "$(hook_input PostToolUse mcp__vercel-read__runtime-logs "$input" \
    '{"tool_response": [{"type": "text", "text": "Read 3 log lines: boot refused SESSION_SECRET"}]}')"
  hook -0 "$(hook_input PostToolUseFailure mcp__plugin_vercel-read_vercel-read__get-deployment '{"project":"front-end","deployment":"dpl_1"}' \
    '{"error": "get-deployment: Vercel answered 403 forbidden for bo@ex.io\nsecond line", "is_interrupt": false}')"
  hook -0 "$(hook_input PreToolUse mcp__plugin_vercel-read_vercel-read__domain-deployment '{}')"
  assert_equal "$output$stderr" ""
  assert_equal "$(entries)" "- TIME requested \`vercel-read\` \`runtime-logs\` \`$masked\`
- TIME ran \`vercel-read\` \`runtime-logs\` \`$masked\`
- TIME failed \`vercel-read\` \`get-deployment\` \`{\"project\":\"front-end\",\"deployment\":\"dpl_1\"}\` error \`get-deployment: Vercel answered 403 forbidden for <email>\`
- TIME requested \`vercel-read\` \`domain-deployment\` \`{}\`"
  run -1 grep -q -e @ -e SESSION_SECRET -e 'second line' "$log"

  rm "$log"
  mkdir "$log"
  local event
  for event in PreToolUse PostToolUse PostToolUseFailure; do
    hook -2 "$(hook_input "$event" mcp__vercel-read__list-deployments '{"project":"back-end"}')"
    assert_equal "${stderr##*$'\n'}" 'ops-log checks: arguments, input, log; refused at log:unwritten.'
    hook -2 "$(hook_input "$event" mcp__plugin_vercel-read_vercel-read__list-env-names '{"project":"back-end"}')"
    assert_equal "${stderr##*$'\n'}" 'ops-log checks: arguments, input, log; refused at log:unwritten.'
  done
  # A server the hook cannot name is still a write it blocks.
  hook -2 "$(hook_input PreToolUse mcp__vercel-write__list-deployments '{}')"
  hook -2 "$(hook_input PreToolUse mcp__plugin_vercel-read_vercel-write__list-deployments '{}')"
}

@test "a prod-mongo call is logged in both name forms, and blocked when its requested line is lost, as a write is" {
  hook -0 "$(hook_input PreToolUse mcp__prod-mongo__backup '{}')"
  hook -0 "$(hook_input PostToolUse mcp__prod-mongo__backup '{}' \
    '{"tool_response": [{"type": "text", "text": "backup: took 2026-11-09T081502Z, 5 collections, 10 documents"}]}')"
  hook -0 "$(hook_input PostToolUseFailure mcp__plugin_prod-mongo_prod-mongo__restore-drill '{"backup":"2026-11-09T081502Z"}' \
    '{"error": "restore-drill: failed: the count of accounts (ann@ex.com) differs\nsecond line", "is_interrupt": false}')"
  hook -0 "$(hook_input PreToolUse mcp__plugin_prod-mongo_prod-mongo__list-backups '{}')"
  assert_equal "$output$stderr" ""
  assert_equal "$(entries)" '- TIME requested `prod-mongo` `backup` `{}`
- TIME ran `prod-mongo` `backup` `{}`
- TIME failed `prod-mongo` `restore-drill` `{"backup":"2026-11-09T081502Z"}` error `restore-drill: failed: the count of accounts (<email>) differs`
- TIME requested `prod-mongo` `list-backups` `{}`'
  run -1 grep -q -e @ -e 'took 2026' -e 'second line' "$log"

  rm "$log"
  mkdir "$log"
  local name
  for name in mcp__prod-mongo__backup mcp__plugin_prod-mongo_prod-mongo__list-backups; do
    hook -2 "$(hook_input PreToolUse "$name" '{}')"
    assert_equal "$output" ""
    assert_contains "$stderr" "Blocked: this production call could not be logged to $log, so it does not run."
    # After the call, a lost line is shown to the agent.
    hook -2 "$(hook_input PostToolUse "$name" '{}' '{"tool_response": []}')"
    assert_contains "$stderr" "ops-log: this production call ran but could not be logged to $log; say so in your report."
    hook -2 "$(hook_input PostToolUseFailure "$name" '{}' '{"error": "x", "is_interrupt": false}')"
    assert_contains "$stderr" "ops-log: this production call failed but could not be logged to $log; say so in your report."
  done
}

@test "an input holding backticks stays one code span" {
  hook -0 "$(hook_input PreToolUse mcp__prod-read__find '{"filter":{"name":"a`b``c"}}')"
  assert_equal "$(entries)" '- TIME requested `prod-read` `find` ```{"filter":{"name":"a`b``c"}}```'
}

@test "two hooks at once never interleave a line, and the header is written once" {
  local input pids=() pid
  input=$(hook_input PreToolUse mcp__prod-read__aggregate "{\"pipeline\":[{\"\$match\":{\"pad\":\"$(head -c 100000 /dev/zero | tr '\0' x)\"}}]}")
  for _ in $(seq 1 30); do
    "$REPO_ROOT/bin/hooks/ops-log" "$taskdir" <<<"$input" &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do wait "$pid"; done
  assert_equal "$(grep -c '^# Ops log of T7$' "$log")" 1
  assert_equal "$(grep -cE "^- $TIME requested \`prod-read\` \`aggregate\` \`\\{.*\\}\`\$" "$log")" 30
  assert_equal "$(wc -l <"$log")" 32
}

@test "the ops settings wire the hook for every production, backup and Vercel tool in both name forms" {
  local s=$REPO_ROOT/settings/ops.json event name
  for event in PreToolUse PostToolUse PostToolUseFailure; do
    assert_equal "$(jq -c --arg e "$event" '[.hooks[$e][] | select(.hooks[].command | endswith("/bin/hooks/ops-log"))]
      | map({matcher, args: .hooks[0].args}) ' "$s")" \
      '[{"matcher":"^mcp__.*(prod-(read|write|mongo)|vercel-read).*__","args":["@TASK_DIR@"]}]'
  done
  # Claude Code tests a matcher holding other characters than letters, digits, _, -, | and spaces
  # as an unanchored JavaScript regular expression; this one means the same in ERE.
  for name in mcp__prod-read__find mcp__prod-write__update-many mcp__plugin_prod-read_prod-read__find \
    mcp__plugin_prod-write_prod-write__delete-one mcp__vercel-read__list-deployments \
    mcp__plugin_vercel-read_vercel-read__runtime-logs mcp__prod-mongo__backup \
    mcp__plugin_prod-mongo_prod-mongo__list-backups; do
    grep -Eq "$(jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | endswith("/bin/hooks/ops-log")) | .matcher' "$s")" <<<"$name" ||
      { echo "the matcher misses $name" >&2; return 1; }
  done
  for name in mcp__other__find Read mcp__prod_read__find mcp__vercel_read__list-deployments mcp__prod_mongo__backup; do
    run -1 grep -Eq "$(jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | endswith("/bin/hooks/ops-log")) | .matcher' "$s")" <<<"$name"
  done
  # A failing or timed-out hook blocks the call instead of letting an unlogged write through.
  assert_equal "$(jq -r '.hooks.PreToolUse[] | select(.hooks[0].command | endswith("/bin/hooks/ops-log")) | .hooks[0].onFailure' "$s")" block
}
