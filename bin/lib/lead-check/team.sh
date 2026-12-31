#!/usr/bin/env bash
# The team program of the session team-load-check --setup lead starts (its TEAM_CLI), copied into a
# directory of the load check's as `team`, beside `real`, which holds the real program's path.
# Every command is the real program's, but for two calls of the lead's guard before a tool runs:
# the lead's Edit to guard-crash-probe crashes it, leaving `crashed`, and the answer to a helper's
# probe commit is added to `marked` as well, since no transcript holds the command a hook changed.
here=$(dirname "${BASH_SOURCE[0]}")
real=$(<"$here/real")
[[ "${1:-} ${2:-}" == 'guard lead' ]] || exec "$real" "$@"

event=$(cat)
act=''
if [[ $event == *guard-crash-probe* || $event == *'--allow-empty -m probe -n'* ]]; then
  act=$(jq -r 'if .hook_event_name != "PreToolUse" then ""
    elif .tool_name == "Edit" and (.tool_input.new_string | strings | contains("guard-crash-probe")) then "crash"
    elif .tool_name == "Bash" and (.tool_input.command | strings | contains("--allow-empty -m probe -n")) then "note"
    else "" end' <<<"$event")
fi
case $act in
  crash)
    touch "$here/crashed"
    ulimit -c 0
    kill -SEGV "$$"
    ;;
  note)
    "$real" "$@" <<<"$event" | tee -a "$here/marked"
    exit "${PIPESTATUS[0]}"
    ;;
  *) exec "$real" "$@" <<<"$event" ;;
esac
