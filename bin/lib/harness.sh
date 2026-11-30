# The session commands: the one place that starts, lists, stops and removes a session and reads
# its logs, reads what a launch printed, and names each command in a message. Sourced by
# bin/lib/team.sh, so every script that sources the library has it; it needs nothing of team.sh
# (bash and timeout only), so it may be sourced alone, and twice:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
#
# This file is the Claude Code adapter, the only one: each function runs `claude` from PATH, so the
# tests' claude stub stays the fake at the CLI boundary. Its functions and words are the contract a
# second harness's adapter keeps.
#
# Each verb takes its own options, then its operands; an unknown option, a missing value or a wrong
# operand count prints "harness_<verb>: <reason>" on stderr, runs nothing and returns 2. Otherwise
# it returns the exit code of what it ran (claude's, timeout's 124 or 137, or cd's) and passes
# claude's stdout and stderr through untouched, so a caller puts its own redirections
# (2>"$err", </dev/null, {fd}>&-) on the function call, where they reach claude.
#
# The time limit, for every verb:
#   --timeout <s>       runs the command for at most <s> seconds with timeout, or with no limit
#                       where timeout is not on PATH (macOS without coreutils); 124 when it ran out.
#   --timeout <s> --kill-after <k>
#                       runs it under timeout --kill-after=<k> <s>, which must be on PATH; 124, or
#                       137 when it had to be killed. --kill-after with no --timeout is refused.
#
# It provides:
#   harness_list [--all] [--timeout <s> [--kill-after <s>]]
#                       runs claude agents --json (--all appended when given) and prints the
#                       session list as Claude Code prints it (its shape below).
#   harness_stop [--timeout <s> [--kill-after <s>]] <id>
#                       runs claude stop <id>: the session's process ends, its record stays.
#   harness_remove [--timeout <s> [--kill-after <s>]] <id>
#                       runs claude rm <id>: the session's record goes.
#   harness_logs [--timeout <s> [--kill-after <s>]] <id>
#                       runs claude logs <id>, printing the session's recent output.
#   harness_launch [--dir <path>] [--timeout <s>] <launch option>... [-- <prompt>]
#                       runs claude --bg, then each launch option as its one Claude Code flag (the
#                       table below) in the order given, then the prompt when one follows --, and
#                       prints what Claude Code printed (read it with harness_session_id,
#                       harness_promptless and harness_untrusted). --dir and --timeout may stand
#                       anywhere before -- and are never rendered: --dir runs the launch in a
#                       subshell that first does cd <path>, so the caller's directory never moves
#                       and a failed cd returns its own status with no launch; --timeout is the
#                       time limit above, without --kill-after. More than one word after -- is
#                       refused, and so is --mcp-config or --tools as the last option before a
#                       prompt, since Claude Code reads each as taking several values and would
#                       take the prompt as one.
#   harness_session_id <output>
#                       prints the session id a launch printed, the first standalone run of 8
#                       lowercase hex digits in <output> (a word bounded by its start, its end or
#                       a character outside [A-Za-z0-9_]); returns 1, printing nothing, with none.
#   harness_untrusted <output>
#                       returns 0 when <output> is Claude Code's refusal of an untrusted root
#                       ("Workspace not trusted"), else 1.
#   harness_promptless <output>
#                       returns 0 when <output> says the session started without its prompt
#                       ("send a prompt to start"), else 1.
#
# The launch options, each one Claude Code flag:
#   --name <name>                 --name <name>
#   --model <model>               --model <model>
#   --effort <effort>             --effort <effort>
#   --compact-at <window>         --autocompact <window>
#   --settings <file or JSON>     --settings <file or JSON>
#   --user-settings-only          --setting-sources user
#   --mcp-config <file>           --mcp-config <file>
#   --mcp-only                    --strict-mcp-config
#   --toolkit-dir <dir>           --plugin-dir <dir>
#   --system-prompt-file <file>   --append-system-prompt-file <file>
#   --permissions auto            --permission-mode auto
#   --permissions bypass          --dangerously-skip-permissions
#   --channel <plugin>            --channels <plugin>
#   --restricted                  --restricted
#   --tools <list>                --tools <list>
# --permissions with any other value is refused.
#
# The session list, as the team reads it: a JSON array of objects, each with id (the 8-hex session
# reference every verb takes), name, state (stopped once nothing will wake the session; any other
# value is live), sessionId (the full uuid, which keys its transcripts and session records),
# startedAt (epoch milliseconds), pid, cwd, kind and status. --all adds the sessions whose turn is
# done and that have no process, which a message or a finished shell may still wake.
#
# The words a message names each command with, plain variables (nothing here is readonly):
#   HARNESS_LIST_WORDS      claude agents --json
#   HARNESS_LIST_ALL_WORDS  claude agents --json --all
#   HARNESS_VIEW_WORDS      claude agents
#   HARNESS_STOP_WORDS      claude stop
#   HARNESS_RM_WORDS        claude rm
#   HARNESS_LAUNCH_WORDS    claude --bg
# shellcheck shell=bash

# shellcheck disable=SC2034 # the words are read by the scripts that source the library
{
  HARNESS_LIST_WORDS='claude agents --json'
  HARNESS_LIST_ALL_WORDS='claude agents --json --all'
  HARNESS_VIEW_WORDS='claude agents'
  HARNESS_STOP_WORDS='claude stop'
  HARNESS_RM_WORDS='claude rm'
  HARNESS_LAUNCH_WORDS='claude --bg'
}

# Print "<verb>: <reason>" on stderr and return 2: harness_refuse <verb> <reason>
harness_refuse() {
  echo "$1: $2" >&2
  return 2
}

# Run <command...> under the time limit <seconds> (none when empty) and <kill-after> (none when
# empty), as the header says: harness_bounded <seconds> <kill-after> <command...>
harness_bounded() {
  if [[ -z $1 ]]; then
    "${@:3}"
  elif [[ -n $2 ]]; then
    timeout --kill-after="$2" "$1" "${@:3}"
  elif command -v timeout >/dev/null; then
    timeout "$1" "${@:3}"
  else
    "${@:3}"
  fi
}

# Read a verb's options and operands into the caller's harness_timeout, harness_kill_after,
# harness_all (when <all> is yes) and harness_operands, or refuse as the header says:
# harness_verb_args <verb> <all: yes or no> <arg>...
harness_verb_args() {
  local harness_verb=$1 harness_all_ok=$2
  shift 2
  harness_timeout='' harness_kill_after='' harness_all='' harness_operands=()
  while (($#)); do
    case $1 in
      --timeout | --kill-after)
        (($# > 1)) || { harness_refuse "$harness_verb" "$1 needs a value"; return; }
        if [[ $1 == --timeout ]]; then harness_timeout=$2; else harness_kill_after=$2; fi
        shift 2
        ;;
      --all)
        [[ $harness_all_ok == yes ]] || { harness_refuse "$harness_verb" "unknown option $1"; return; }
        harness_all=1
        shift
        ;;
      -*) harness_refuse "$harness_verb" "unknown option $1"; return ;;
      *) harness_operands+=("$1"); shift ;;
    esac
  done
  [[ -z $harness_kill_after || -n $harness_timeout ]] || harness_refuse "$harness_verb" "--kill-after needs --timeout"
}

harness_list() {
  local harness_timeout harness_kill_after harness_all harness_operands
  harness_verb_args harness_list yes "$@" || return
  ((${#harness_operands[@]} == 0)) || { harness_refuse harness_list "takes no operand: ${harness_operands[*]}"; return; }
  harness_bounded "$harness_timeout" "$harness_kill_after" claude agents --json ${harness_all:+--all}
}

# Run claude <subcommand> <id> as the verb <verb> with its options: harness_id_verb <verb> <subcommand> <arg>...
harness_id_verb() {
  local harness_verb=$1 harness_subcommand=$2 harness_timeout harness_kill_after harness_all harness_operands
  shift 2
  harness_verb_args "$harness_verb" no "$@" || return
  ((${#harness_operands[@]} == 1)) || { harness_refuse "$harness_verb" "needs one session id"; return; }
  harness_bounded "$harness_timeout" "$harness_kill_after" claude "$harness_subcommand" "${harness_operands[0]}"
}

harness_stop() {
  harness_id_verb harness_stop stop "$@"
}

harness_remove() {
  harness_id_verb harness_remove rm "$@"
}

harness_logs() {
  harness_id_verb harness_logs logs "$@"
}

harness_launch() {
  local harness_dir='' harness_in_dir='' harness_limit='' harness_last=''
  local -a harness_argv=(--bg) harness_prompt=() harness_flag=()
  while (($#)); do
    case $1 in
      --)
        shift
        (($# <= 1)) || { harness_refuse harness_launch "one prompt after --, not $#"; return; }
        harness_prompt=("$@")
        break
        ;;
      --dir | --timeout | --name | --model | --effort | --compact-at | --settings | --mcp-config | --toolkit-dir | \
        --system-prompt-file | --permissions | --channel | --tools)
        (($# > 1)) || { harness_refuse harness_launch "$1 needs a value"; return; }
        case $1 in
          --dir) harness_dir=$2 harness_in_dir=1 ;;
          --timeout) harness_limit=$2 ;;
          --compact-at) harness_argv+=(--autocompact "$2") ;;
          --toolkit-dir) harness_argv+=(--plugin-dir "$2") ;;
          --system-prompt-file) harness_argv+=(--append-system-prompt-file "$2") ;;
          --channel) harness_argv+=(--channels "$2") ;;
          --permissions)
            case $2 in
              auto) harness_argv+=(--permission-mode auto) ;;
              bypass) harness_argv+=(--dangerously-skip-permissions) ;;
              *) harness_refuse harness_launch "--permissions takes auto or bypass, not $2"; return ;;
            esac
            ;;
          *) harness_argv+=("$1" "$2") ;;
        esac
        [[ $1 == --dir || $1 == --timeout ]] || harness_last=$1
        shift 2
        ;;
      --user-settings-only | --mcp-only | --restricted)
        case $1 in
          --user-settings-only) harness_flag=(--setting-sources user) ;;
          --mcp-only) harness_flag=(--strict-mcp-config) ;;
          *) harness_flag=("$1") ;;
        esac
        harness_argv+=("${harness_flag[@]}") harness_last=$1
        shift
        ;;
      *) harness_refuse harness_launch "unknown option $1"; return ;;
    esac
  done
  if ((${#harness_prompt[@]} > 0)) && [[ $harness_last == --mcp-config || $harness_last == --tools ]]; then
    harness_refuse harness_launch "--mcp-config and --tools may not come right before the prompt"
    return
  fi
  if [[ -n $harness_in_dir ]]; then
    (cd "$harness_dir" && harness_bounded "$harness_limit" '' claude "${harness_argv[@]}" ${harness_prompt[@]+"${harness_prompt[@]}"})
  else
    harness_bounded "$harness_limit" '' claude "${harness_argv[@]}" ${harness_prompt[@]+"${harness_prompt[@]}"}
  fi
}

harness_session_id() {
  [[ $1 =~ (^|[^A-Za-z0-9_])([0-9a-f]{8})([^A-Za-z0-9_]|$) ]] || return 1
  printf '%s\n' "${BASH_REMATCH[2]}"
}

harness_untrusted() {
  [[ $1 == *"Workspace not trusted"* ]]
}

harness_promptless() {
  [[ $1 == *"send a prompt to start"* ]]
}
