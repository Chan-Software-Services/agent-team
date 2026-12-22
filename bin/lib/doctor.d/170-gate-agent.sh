# gate-agent    ~/.no-mistakes/config.yaml's agent, the gate's, set up one of the two ways the team
#               runs it. agent: opencode: the wrapper ~/.no-mistakes/bin/opencode-gate, which sets
#               opencode's environment (bin/lib/opencode-gate), installed, the code's bytes,
#               executable; opencode itself installed (the tool opencode line);
#               agent_path_override naming the wrapper for opencode, whose fix is
#               team-bootstrap --stage tools, which sets it; and a probe that the gate's agents run
#               guarded (bin/lib/opencode-probe.mjs, with node, in a throwaway HOME and on a fake
#               model on the loopback, so no model is called): the installed wrapper, loading this
#               checkout's opencode-guard/, must pass an allowed shell call and refuse a denied one
#               with command-guard's error, which an opencode that runs none of the plugin's hooks
#               fails. agent: claude: claude installed (the tool claude line), and
#               agent_args_override.claude carrying --setting-sources with sources that leave out
#               user, and --strict-mcp-config, so the gate's claude loads
#               none of Daniel's user settings (their hooks, the Discord plugin, Remote Control) and
#               none of their MCP servers, and --settings naming a file whose attribution.commit and
#               attribution.pr are empty (bin/lib/gate-claude-settings.json), since the user
#               settings are what turn commit and PR attribution off; with no --settings at all
#               and nothing else lacking it only warns, so a resume goes on until Daniel adds it,
#               since team-merge still refuses a commit or a PR body that carries the line, while
#               a --settings naming a file that is not there or leaves attribution on fails. It
#               also warns, the gate still running, when a
#               --settings file runs no command-guard on Bash that is this checkout's
#               bin/hooks/command-guard (a PreToolUse command hook on a matcher of none, *, or a
#               |-list naming Bash, whose command's first word, unquoted and with a leading $HOME,
#               ${HOME} or ~ expanded as the hook's shell does, is that file), so the gate's
#               agents may kill or delete what is not their own; and when an item right after the
#               sources is no flag, which claude takes as an argument of its own (the second half
#               of an unquoted project,local in a flow list). Any other agent, or none (auto would
#               pick whichever agent no-mistakes finds first), fails. Only those keys of the file
#               are read (none holds a credential), and none of the rest printed.
#               On either gate, the gate's agent command (opencode, claude) must be the very file
#               the tool line checked (the same file, as nvm's link is) on both a login shell's PATH
#               (the shell as no-mistakes finds it: $SHELL, else the user's entry, else bash, run
#               with -l -i -c for bash and zsh and -l -c for any other, bounded to 30 s
#               (TEAM_DOCTOR_LOGIN_SECONDS, for the tests), which prints a marker line with its
#               PATH, the last such line read, so what an rc file prints before it is ignored),
#               which the daemon takes when it starts, and the PATH the running daemon logged at its
#               start (the last "daemon environment ready" line of ~/.no-mistakes/logs/daemon.log).
#               Another file, or none, fails, naming the shadow and its version; a shadow of the
#               login shell's PATH (a curl-installed OpenCode in ~/.opencode/bin, first on PATH) is
#               Daniel's to take off it, and one of the daemon's alone needs no-mistakes daemon
#               restart once no gate runs, both fixes starting with Daniel, so the tools stage runs
#               neither and --stage check lists them; the MacBook is checked for ~/.opencode/bin
#               before its move. A login shell that does not answer, or a daemon that logged no
#               start, warns.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin and scratch, the doctor's
# reads state from: 030-tools.sh

# Of config.yaml, the top-level agent, and agent_path_override's opencode or agent_args_override's
# claude (bin/lib/gate-config.awk, in block or flow form); the wrapper by its bytes and mode, each
# agent by its tool line.
wrapper=$HOME/.no-mistakes/bin/opencode-gate gate_config=$HOME/.no-mistakes/config.yaml
wrapper_fix="mkdir -p ~/.no-mistakes/bin && install -m 755 $(tilde "$bin/lib/opencode-gate") ~/.no-mistakes/bin/opencode-gate"
setting="agent_path_override: {opencode: $wrapper}" tools="$(tilde "$bin/team-bootstrap") --stage tools"
claude_args="agent_args_override: {claude: [--setting-sources, \"project,local\", --strict-mcp-config, --settings, $bin/lib/gate-claude-settings.json]}"
agent_fix="Daniel sets agent: opencode in ~/.no-mistakes/config.yaml (then $tools names the wrapper in it), or agent: claude with $claude_args"
agent=''
if [[ -f $gate_config ]]; then
  agent=$(awk '
    /^agent:/ { v = $0; sub(/^agent:[ \t]*/, "", v); sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
      gsub(/^["\047]|["\047]$/, "", v); print v; exit }
  ' "$gate_config")
fi

# Whether the settings file <file> runs this checkout's command-guard on Bash, as the header says:
# gate_guarded <file>
gate_guarded() {
  local command word
  while IFS= read -r command; do
    case $command in
      \"*) word=${command#\"} && word=${word%%\"*} ;;
      \'*) word=${command#\'} && word=${word%%\'*} && [[ $word != *'$'* ]] || continue ;;
      \~/*) word=$HOME/${command#\~/} && word=${word%%[[:space:]]*} ;;
      *) word=${command%%[[:space:]]*} ;;
    esac
    case $word in
      '$HOME/'*) word=$HOME/${word#'$HOME/'} ;;
      '${HOME}/'*) word=$HOME/${word#'${HOME}/'} ;;
    esac
    [[ $word != *'$'* && $word -ef $bin/hooks/command-guard ]] && return 0
  done < <(jq -r '.hooks.PreToolUse // [] | .[]
    | select((.matcher // "") as $m | $m == "" or $m == "*" or ($m | split("|") | any(. == "Bash")))
    | .hooks // [] | .[] | select(.type == "command") | .command // empty' "$1" 2>/dev/null)
  return 1
}

# The login shell as no-mistakes finds it (internal/shellenv): $SHELL, else the user's entry, else
# bash; and the PATH it gives, from the last marker line in its output, so what an rc file prints
# before the shell's own marker is ignored. Sets gate_shell, gate_login_ok (0 when it gave no marker
# within 30 s) and gate_login_path:
# gate_login
gate_login() {
  local line flags=(-l -c)
  gate_shell=${SHELL:-}
  if [[ -z $gate_shell ]]; then
    case $(uname) in
      Darwin) gate_shell=$(dscl . -read "/Users/$(id -un)" UserShell 2>/dev/null | awk '/UserShell/ { print $2 }') ;;
      *) gate_shell=$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f7) ;;
    esac
    [[ -n $gate_shell ]] || gate_shell=bash
  fi
  case ${gate_shell##*/} in bash | zsh) flags=(-l -i -c) ;; esac
  gate_login_ok=0 gate_login_path='' gate_seconds=${TEAM_DOCTOR_LOGIN_SECONDS:-30}
  # A session of its own, so an interactive shell finds no terminal to wait on; the whole process
  # group killed at the bound, since that shell ignores SIGTERM; and the output to a file, so what
  # the rc file leaves running holds nothing up. python3, since macOS has no setsid.
  python3 -I -c 'import os, signal, subprocess, sys
shell = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    shell.wait(float(sys.argv[1]))
finally:
    if shell.returncode is None:
        os.killpg(shell.pid, signal.SIGKILL)' "$gate_seconds" "$gate_shell" "${flags[@]}" \
    'printf "\nAGENT_TEAM_PATH=%s\n" "$PATH"' </dev/null >"$scratch/login" 2>/dev/null || true
  while IFS= read -r line; do
    [[ $line != AGENT_TEAM_PATH=* ]] || gate_login_ok=1 gate_login_path=${line#AGENT_TEAM_PATH=}
  done <"$scratch/login"
}

# The PATH the running daemon logged at its start: the last line of its log with the message
# "daemon environment ready", its path= value in slog's text form (bare, or double-quoted with \"
# and \\ escaped). Sets gate_daemon_ok to 0 with no such line: gate_daemon
gate_daemon() {
  local log=$HOME/.no-mistakes/logs/daemon.log line='' rest
  gate_daemon_ok=0 gate_daemon_path=''
  [[ ! -f $log ]] || line=$(grep -F 'msg="daemon environment ready"' "$log" | tail -n1) || true
  [[ $line == *' path='* ]] || return 0
  rest=${line#* path=}
  if [[ $rest == \"* ]]; then
    [[ $rest =~ ^\"(([^\"\\]|\\.)*)\" ]] || return 0
    rest=${BASH_REMATCH[1]}
    rest=${rest//\\\"/\"}
    rest=${rest//\\\\/\\}
  else
    rest=${rest%% *}
  fi
  gate_daemon_ok=1 gate_daemon_path=$rest
}

# The first line of <file> --version, or "no version": gate_version <file>
gate_version() {
  local out
  out=$(bounded 30 "$1" --version 2>&1 </dev/null | head -n1) || true
  echo "${out:-no version}"
}

# Reports the line and returns 0 when the gate's agent <agent> is not, on a login shell's PATH or
# on the daemon's logged one, the file the tool <agent> line checked (command -v on the library's
# PATH), or when either PATH is unknown; returns 1 when both find that file. Fails come before
# warns, so an unanswering login shell hides no shadow the daemon's log shows: gate_agent_path
# <agent>
gate_agent_path() {
  local agent=$1 checked login_found daemon_found why takes fix dir search restart
  checked=$(command -v "$agent" 2>/dev/null) || return 1
  restart="Daniel or the coordinator runs no-mistakes daemon restart (never --force) once no gate runs"
  gate_login
  gate_daemon
  login_found=$( (PATH=$gate_login_path; type -P "$agent") 2>/dev/null || true)
  daemon_found=$( (PATH=$gate_daemon_path; type -P "$agent") 2>/dev/null || true)
  if ((gate_login_ok)) && [[ -z $login_found || ! $login_found -ef $checked ]]; then
    takes="takes that PATH when it starts"
    if [[ -n $login_found ]]; then
      why="finds $(tilde "$login_found") ($(gate_version "$login_found")) before the $agent the tool $agent line checked, $(tilde "$checked")"
      dir=$(tilde "${login_found%/*}")
      # The rc file may name a directory under HOME by its absolute path, $HOME or ~, so the
      # search is for the part after HOME.
      search=${login_found%/*}
      fix="Daniel takes $dir off PATH: removes the line of their shell's rc file that puts it there (grep -nsF '${search#"$HOME"/}' ~/.bashrc ~/.zshrc"
      [[ $agent != opencode ]] || fix+="; OpenCode's own curl installer writes one under \"# opencode\""
      fix+=")"
      [[ $agent != opencode ]] || fix+=" and, for OpenCode's curl install, the directory ~/.opencode/bin"
      fix+="; then no-mistakes daemon restart (never --force) once no gate runs"
    else
      why="finds no $agent, not the $agent the tool $agent line checked, $(tilde "$checked")"
      takes+=", with the well-known directories it lacks, such as ~/.local/bin, that no-mistakes adds"
      fix="Daniel puts $(tilde "${checked%/*}") on the PATH their shell's rc file sets; then no-mistakes daemon restart (never --force) once no gate runs"
    fi
    report gate-agent FAIL "config.yaml runs the gate on $agent, but a login shell's PATH (${gate_shell##*/} -l) $why; the gate's daemon $takes" "$fix"
  elif ((gate_daemon_ok)) && [[ -z $daemon_found || ! $daemon_found -ef $checked ]]; then
    if [[ -n $daemon_found ]]; then
      why="finds $(tilde "$daemon_found") ($(gate_version "$daemon_found")) before $(tilde "$checked")"
    else
      why="finds no $agent, not $(tilde "$checked")"
    fi
    report gate-agent FAIL "config.yaml runs the gate on $agent, but the gate's daemon started with a PATH that $why, and keeps it until it restarts" "$restart"
  elif ((!gate_login_ok)); then
    report gate-agent WARN "config.yaml runs the gate on $agent, but a login shell (${gate_shell##*/} -l) did not answer within $gate_seconds s, so whether its PATH finds another $agent first is unknown" \
      "run team-doctor again; if it hangs again, Daniel checks their shell's rc file"
  elif ((!gate_daemon_ok)); then
    report gate-agent WARN "config.yaml runs the gate on $agent, but the gate's daemon has logged no start (no \"daemon environment ready\" line in ~/.no-mistakes/logs/daemon.log), so the $agent its gate runs is unknown" "$restart"
  else
    return 1
  fi
}

if [[ $agent == claude ]]; then
  # The flags as no-mistakes passes them: --setting-sources takes the next item, or its own after
  # an =, and claude splits it on commas; every one given must leave out user. An item right after
  # that value which is no flag is an argument of claude's own: the second half of an unquoted
  # project,local in a flow list, say. --settings takes the next item or its own after an =, and
  # every one given must name a file whose commit and PR attribution are off.
  gate_rc=0 gate_strict=0 gate_sources=() gate_user=0 gate_stray='' gate_settings=() gate_attributed=0 gate_unguarded=''
  gate_args=$(awk -v args=claude -f "$bin/lib/gate-config.awk" "$gate_config") || gate_rc=$?
  mapfile -t gate_items <<<"$gate_args"
  for ((i = 0; i < ${#gate_items[@]}; i++)); do
    case ${gate_items[i]} in
      --strict-mcp-config) gate_strict=1 && continue ;;
      --settings) gate_settings+=("${gate_items[i + 1]:-}") && i=$((i + 1)) && continue ;;
      --settings=*) gate_settings+=("${gate_items[i]#--settings=}") && continue ;;
      --setting-sources) gate_shown="--setting-sources ${gate_items[i + 1]:-}" gate_value=${gate_items[i + 1]:-} && i=$((i + 1)) ;;
      --setting-sources=*) gate_shown=${gate_items[i]} gate_value=${gate_items[i]#--setting-sources=} ;;
      *) continue ;;
    esac
    gate_sources+=("$gate_value")
    if [[ -z $gate_stray ]] && ((i + 1 < ${#gate_items[@]})) && [[ ${gate_items[i + 1]} != -* ]]; then
      gate_stray="${gate_items[i + 1]} right after $gate_shown"
    fi
  done
  for gate_value in "${gate_sources[@]}"; do
    [[ -n ${gate_value//[ ,]/} && ,${gate_value// /}, != *,user,* ]] || gate_user=1
  done
  for gate_value in "${gate_settings[@]}"; do
    [[ -f $gate_value ]] && jq -e '.attribution.commit == "" and .attribution.pr == ""' "$gate_value" >/dev/null 2>&1 || gate_attributed=1
    [[ -n $gate_unguarded ]] || gate_guarded "$gate_value" || gate_unguarded=$gate_value
  done
  gate_missing=()
  ((${#gate_sources[@]} && !gate_user)) ||
    gate_missing+=("--setting-sources with sources that leave out user, so the gate's claude loads Daniel's user settings (their hooks, the Discord plugin, Remote Control)")
  ((gate_strict)) || gate_missing+=("--strict-mcp-config, so the gate's claude loads Daniel's MCP servers")
  ((${#gate_settings[@]} && !gate_attributed)) ||
    gate_missing+=("--settings naming a file whose attribution.commit and attribution.pr are empty, so the gate's own commits and pull requests carry no agent line")
  if [[ -z ${installed[claude]:-} ]]; then
    report gate-agent FAIL "claude is not installed, so the gate has no agent to run" "the tool claude line's fix"
  elif ((gate_rc)); then
    report gate-agent FAIL "$(tilde "$gate_config")'s agent_args_override is in a form team-doctor does not read (a flow collection over several lines, a nested one, or a scalar)" \
      "Daniel writes its claude list as a block or a one-line flow sequence: $claude_args"
  elif gate_agent_path claude; then
    :
  elif ((${#gate_missing[@]} == 1 && ${#gate_settings[@]} == 0)); then
    gate_reason="config.yaml runs the gate on claude with --setting-sources $(printf '%s\n' "${gate_sources[@]}" | paste -sd ' ' -) and --strict-mcp-config, but its agent_args_override.claude has no --settings naming a file whose attribution.commit and attribution.pr are empty, so the gate's own commits and pull request bodies may carry an agent line, which team-merge refuses, and its agents run no command-guard, so they may kill or delete what is not their own"
    [[ -z $gate_stray ]] || gate_reason+=", and it has $gate_stray, which claude takes as an argument of its own (an unquoted project,local in a flow list is two items)"
    report gate-agent WARN "$gate_reason" "Daniel sets $claude_args in ~/.no-mistakes/config.yaml"
  elif ((${#gate_missing[@]})); then
    gate_reason=$(printf '%s; ' "${gate_missing[@]}")
    report gate-agent FAIL "$(tilde "$gate_config") runs the gate on claude, but its agent_args_override.claude lacks ${gate_reason%; }" \
      "Daniel sets $claude_args in ~/.no-mistakes/config.yaml"
  else
    gate_shown="config.yaml runs the gate on claude with --setting-sources $(printf '%s\n' "${gate_sources[@]}" | paste -sd ' ' -), --strict-mcp-config, attribution off and command-guard on Bash"
    gate_quote="Daniel quotes the sources as one item in ~/.no-mistakes/config.yaml: $claude_args"
    gate_stray_reason="agent_args_override.claude has $gate_stray, which claude takes as an argument of its own (an unquoted project,local in a flow list is two items)"
    if [[ -n $gate_unguarded ]]; then
      gate_reason="config.yaml runs the gate on claude, but its --settings file $(tilde "$gate_unguarded") runs no command-guard on Bash, so the gate's agents may kill or delete what is not their own"
      gate_fix="Daniel's config names $bin/lib/gate-claude-settings.json, and the code checkout is ~/agent-team"
      [[ -z $gate_stray ]] || gate_reason+=", and $gate_stray_reason" gate_fix+="; and $gate_quote"
      report gate-agent WARN "$gate_reason" "$gate_fix"
    elif [[ -n $gate_stray ]]; then
      report gate-agent WARN "$gate_shown, but $gate_stray_reason" "$gate_quote"
    else
      report gate-agent PASS "$gate_shown, and claude is installed, and both a login shell's PATH and the daemon's find that claude"
    fi
  fi
elif [[ ! -e $wrapper ]]; then
  report gate-agent FAIL "$(tilde "$wrapper") is not installed" "$wrapper_fix"
elif ! cmp -s "$bin/lib/opencode-gate" "$wrapper"; then
  report gate-agent FAIL "$(tilde "$wrapper") is not the code's bin/lib/opencode-gate" "$wrapper_fix"
elif [[ ! -x $wrapper ]]; then
  report gate-agent FAIL "$(tilde "$wrapper") is not executable" "$wrapper_fix"
elif [[ -z ${installed[opencode]:-} ]]; then
  report gate-agent FAIL "opencode is not installed, so the wrapper has nothing to run" "the tool opencode line's fix"
elif [[ ! -f $gate_config ]]; then
  report gate-agent FAIL "$(tilde "$gate_config") is not there" \
    "Daniel runs team-secrets restore in their own terminal (the secret no-mistakes-config), then $tools sets $setting in it"
elif [[ $(awk -f "$bin/lib/gate-config.awk" "$gate_config") != "$wrapper" ]]; then
  report gate-agent FAIL "$(tilde "$gate_config")'s agent_path_override does not name $(tilde "$wrapper") for opencode, so the gate's opencode reads Claude Code's config and not the gate's own" \
    "$tools, which sets $setting in ~/.no-mistakes/config.yaml, that key alone"
elif [[ $agent == opencode && -z ${installed[node]:-} ]]; then
  report gate-agent FAIL "node is not installed, so the probe of the gate's command-guard plugin cannot run" "the tool node line's fix"
elif [[ $agent == opencode ]] && gate_agent_path opencode; then
  :
elif [[ $agent == opencode ]]; then
  # The probe (bin/lib/opencode-probe.mjs): the installed wrapper on a fake loopback model, its
  # HOME's agent-team this checkout, must refuse a denied shell call through the plugin.
  gate_probe_rc=0
  gate_probe=$(bounded 120 node "$bin/lib/opencode-probe.mjs" "$wrapper" "$TEAM_CODE" "$scratch/opencode-probe" 90 2>&1) ||
    gate_probe_rc=$?
  if ((gate_probe_rc == 0)); then
    report gate-agent PASS "config.yaml runs the gate on opencode through $(tilde "$wrapper"), the code's bin/lib/opencode-gate, opencode is installed, and its command-guard plugin refused a probe's denied shell call, and both a login shell's PATH and the daemon's find that opencode"
  else
    ((gate_probe_rc != 124)) || gate_probe="it did not end within 120 s"
    report gate-agent FAIL "config.yaml runs the gate on opencode through $(tilde "$wrapper"), but a probe of its command-guard plugin on a fake model failed: $(grep -m1 . <<<"$gate_probe" || echo "it exited $gate_probe_rc and said nothing"), so the gate's agents may run unguarded" \
      "fix what the probe names, keeping opencode at the tool opencode line's pin, then run team-doctor again"
  fi
elif [[ -n $agent ]]; then
  report gate-agent FAIL "$(tilde "$gate_config")'s agent is $agent, neither opencode nor claude, so the gate runs on neither setup the team checks" "$agent_fix"
else
  report gate-agent FAIL "$(tilde "$gate_config") names no agent, so the gate runs on whichever agent no-mistakes finds first" "$agent_fix"
fi
