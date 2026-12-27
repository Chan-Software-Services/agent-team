# shellcheck shell=bash
# Fixture transcripts of a worker session's tool calls and their results, for the tests of the
# load check's hook check and refusal probe: load it with `load helpers/transcript` after `load
# helpers/common`. Each helper prints one transcript line, in the shapes recorded on home-pc on
# 2026-11-10 from transcripts of Claude Code 2.1.316 to 2.1.322, trimmed to the fields the load
# check reads (an entry's type, toolDenialKind and permissionDecision, and its message's tool_use
# and tool_result items). A result's content is a string, as most are; a test that needs the other
# shape Claude Code writes, a list of {type: "text", text}, pipes the line through as_text_list.
#
#   tool_call <id> <tool> <input JSON>     an assistant entry with one tool_use
#   tool_result <id> <outcome> [<text>]    a user entry with that call's tool_result, shaped as
#                                          Claude Code records <outcome>:
#     ran            no toolDenialKind, is_error false (text "ok" by default)
#     failed         no toolDenialKind, is_error true, as a command that ran and exited 1 (text
#                    "Exit code 1" by default)
#     hook           a PreToolUse hook's block: permission-rule, decision source "hook"
#     rule           a deny rule: permission-rule, source "config", reasonType "rule"
#     file-rule      a deny rule on a file tool's path, as 2.1.322 records a Read's: no
#                    toolDenialKind, a decision as rule's, a tool_use_error text
#     safety-check   a built-in safety check: permission-rule, reasonType "safetyCheck"
#     automode       auto mode's classifier refused it: automode-blocked
#     no-verdict     auto mode's classifier gave no verdict: automode-unavailable
#     <other>        any other toolDenialKind (user-rejected, interrupted), with no decision
#   script_result <id> <command> <role>    the result entry of a Bash call of one of bin/'s
#                                          scripts that refused it itself: tool_result's failed
#                                          outcome, its text "Exit code <n>" then what the real
#                                          bin/<script> prints when it runs <command>'s words with
#                                          AGENT_TEAM_ROLE=<role>, so a reworded refusal shows here;
#                                          it fails when the script exits 0
#   hook_result <id> <hook> <tool> <input JSON> <cwd> [<role>]
#                                          the hook's result entry for the call: tool_result's
#                                          hook outcome, its text Claude Code's wrapper around
#                                          what the real bin/hooks/<hook> prints on stderr when
#                                          it runs on that call in <cwd> (which is also its
#                                          CLAUDE_PROJECT_DIR), so a reworded hook shows here;
#                                          it runs with a TMPDIR of its own and no
#                                          CLAUDE_JOB_DIR, since the scratch hook lets a shell
#                                          write under either, and the sandbox is under TMPDIR;
#                                          the call is a session's of its own, HOOK_SESSION, as
#                                          the session records guard reads one, and its
#                                          AGENT_TEAM_ROLE is <role>, none when none is given
#   as_text_list                           a filter turning a result's string content into the
#                                          list form
#   as_one_message <transcript>            rewrites a transcript of calls and results into the
#                                          shape of calls sent together: the calls as entries of
#                                          one message, then their results, then the
#                                          api-request-blob entries Claude Code adds (shape read
#                                          from 2.1.336), which repeat the calls and the results in
#                                          one message each, with none of a result entry's refusal
#                                          fields; an entry that is no message comes first
#   tools_listed <added> [<removed>]       an attachment entry listing deferred tools, as Claude
#                                          Code 2.1.332 records a change to the session's deferred
#                                          tools: each a JSON list of names (removed none by
#                                          default)

# The jq definitions of tool_call(id; name; input) and tool_result(id; outcome; text), the lines
# the functions of those names print, for a program that renders many lines at once.
TRANSCRIPT_JQ='
  def tool_call($id; $name; $input):
    {type: "assistant", message: {content: [{type: "tool_use", id: $id, name: $name, input: $input}]}};
  def tool_result($id; $outcome; $text):
    {
      ran: {text: "ok"},
      failed: {text: "Exit code 1"},
      hook: {kind: "permission-rule", decision: {decision: "reject", source: "hook", reasonType: "hook",
        reasonCode: "hook:PreToolUse"}},
      rule: {kind: "permission-rule", decision: {decision: "reject", source: "config", reasonType: "rule",
        ruleSource: "flagSettings", reasonCode: "rule:flagSettings"},
        text: "Permission to use Bash with command probe has been denied."},
      "file-rule": {decision: {decision: "reject", source: "config", reasonType: "rule",
        ruleSource: "flagSettings", reasonCode: "rule:flagSettings"},
        text: "<tool_use_error>File is in a directory that is denied by your permission settings.</tool_use_error>"},
      "safety-check": {kind: "permission-rule", decision: {decision: "reject", source: "config",
        reasonType: "safetyCheck", reasonCode: "safetyCheck"},
        text: "Permission for this command was denied by a built-in Claude Code safety check"},
      automode: {kind: "automode-blocked",
        text: "Permission for this action was denied by the Claude Code auto mode classifier. Reason: [...]"},
      "no-verdict": {kind: "automode-unavailable", decision: {decision: "reject", source: "config",
        reasonType: "classifier", reasonCode: "classifier:auto-mode:unavailable"},
        text: "The server-side auto mode classifier gave no verdict (error)"}
    }[$outcome] // {kind: $outcome, text: "The user does not want to proceed with this tool use."}
    | . as $shape
    | {type: "user"}
      + (if $shape.kind then {toolDenialKind: $shape.kind} else {} end)
      + (if $shape.decision then {permissionDecision: $shape.decision} else {} end)
      + {message: {content: [{type: "tool_result", tool_use_id: $id, is_error: ($outcome != "ran"),
          content: (if $text != "" then $text else $shape.text // "" end)}]}};
'

tool_call() {
  jq -nc --arg id "$1" --arg name "$2" --argjson input "$3" "$TRANSCRIPT_JQ"'tool_call($id; $name; $input)'
}

tool_result() {
  jq -nc --arg id "$1" --arg outcome "$2" --arg text "${3-}" "$TRANSCRIPT_JQ"'tool_result($id; $outcome; $text)'
}

# The session each hook_result call is made as.
HOOK_SESSION=0f1e2d3c-4b5a-4698-8776-655443322110
hook_result() {
  local id=$1 hook=$2 tool=$3 input=$4 cwd=$5 message
  message=$(jq -cn --arg tool "$tool" --argjson input "$input" --arg cwd "$cwd" \
    --arg session "$HOOK_SESSION" \
    '{session_id: $session, hook_event_name: "PreToolUse", cwd: $cwd, tool_name: $tool, tool_input: $input}' |
    TMPDIR=$BATS_TEST_TMPDIR/hook-tmp CLAUDE_JOB_DIR='' CLAUDE_PROJECT_DIR=$cwd AGENT_TEAM_ROLE=${6:-} \
      "$REPO_ROOT/bin/hooks/$hook" 2>&1 >/dev/null) && {
    echo "hook_result: bin/hooks/$hook let the $tool call through" >&2
    return 1
  }
  tool_result "$id" hook "PreToolUse:$tool hook error: [$REPO_ROOT/bin/hooks/$hook]: $message"$'\n'
}

script_result() {
  local id=$1 words status=0 message
  read -ra words <<<"$2"
  message=$(AGENT_TEAM_ROLE=$3 "$REPO_ROOT/bin/${words[0]}" "${words[@]:1}" 2>&1 </dev/null) || status=$?
  if ((status == 0)); then
    echo "script_result: bin/${words[0]} ran $2 for the $3" >&2
    return 1
  fi
  tool_result "$id" failed "Exit code $status"$'\n'"$message"
}

as_text_list() {
  jq -c 'if .message then .message.content |= map(if .type == "tool_result" and (.content | type) == "string"
    then .content |= [{type: "text", text: .}] else . end) else . end'
}

as_one_message() {
  local together
  together=$(jq -sc 'def blocks($type): [.[] | .message.content[] | select(.type == $type)];
    map(select(.type == "assistant") | .message.id = "msg_1") as $calls
    | map(select(.type == "user")) as $results
    | (.[] | select(.message == null)), $calls[], $results[],
      ({assistant: ($calls | blocks("tool_use")), user: ($results | blocks("tool_result"))} | to_entries[]
        | {type: "api-request-blob", hash: .key, sessionId: "s", message: {role: .key, content: .value}})' "$1") &&
    printf '%s\n' "$together" >"$1"
}

tools_listed() {
  jq -nc --argjson added "$1" --argjson removed "${2:-[]}" \
    '{type: "attachment", attachment: {type: "deferred_tools_delta", addedNames: $added, removedNames: $removed}}'
}
