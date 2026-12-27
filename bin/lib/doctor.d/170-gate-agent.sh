# gate-agent    ~/.no-mistakes/config.yaml's agent, the gate's, the one the code names
#               (bin/lib/gate-models.json's "agent", claude or opencode; a file that names neither,
#               or is not read, fails) and set up the way the team runs that agent. Another agent,
#               a list of several, none (auto would pick whichever agent no-mistakes finds
#               first), or an agent in a form the read leaves to Daniel (bin/lib/gate-config.awk:
#               a top-level line that is no plain key, the key given twice, a tab in the
#               indentation, among others), which is said to be unread and never to be absent,
#               fails, whatever else is set up right, and so does a review_agents role
#               (reviewer, fixer, reviewer_after_round, fixer_after_round) on another agent. The
#               file's models, where it names them, are compared too, and a difference only warns,
#               since the gate still runs on its agent: "steps_model" with
#               agent_config.<agent>.model, and "review_model" with each review_agents role's
#               model, a role that is not set or names no model running on agent_config's, and a
#               later-round role compared only when set; on a Claude gate a --model among
#               agent_args_override.claude's flags wins over both keys, as no-mistakes has it, and
#               is compared with both. The warning names each difference, what config.yaml has and
#               what the file names, and is added to a warning of the checks below, never to a
#               failure of theirs. review_agents in a form the read leaves to Daniel
#               (bin/lib/gate-config.awk) fails, as unread, its roles' agents unchecked, unless a
#               role read before it is on another agent, which is said instead, and agent_config
#               in such a form warns as unread, its model unchecked, unless a check fails, the
#               file names no model or a --model flag wins over it. Not read: agent_model's routes
#               of an opencode gate's steps, an opencode gate's own --model flag, and a
#               repository's .no-mistakes.yaml, which may name another agent for its own runs.
#               agent: opencode: the wrapper ~/.no-mistakes/bin/opencode-gate, which sets
#               opencode's environment (bin/lib/opencode-gate), installed, the code's bytes,
#               executable; opencode itself installed (the tool opencode line);
#               agent_path_override naming the wrapper for opencode, whose fix is
#               team-bootstrap --stage tools, which sets it; and a probe that the gate's agents run
#               guarded (bin/lib/opencode-probe.mjs, with node, in a throwaway HOME and on a fake
#               model on the loopback, so no model is called): the installed wrapper, loading this
#               checkout's opencode-guard/, must pass an allowed shell call and refuse a denied one
#               with command-guard's error, which an opencode that runs none of the plugin's hooks
#               fails, and must offer the probe's model no tool the plugin's list
#               (opencode-guard/tools.js) has no row for, which a later opencode's new tool
#               fails by its name, the plugin refusing it until it is judged. agent: claude:
#               claude installed (the tool claude line), and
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
#               of an unquoted project,local in a flow list). Only those keys of the file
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
# shellcheck disable=SC2154 # bin, scratch and gate_restart, the doctor's, and what gate_daemon sets
# reads state from: 030-tools.sh

# Of config.yaml, the top-level agent, agent_path_override's opencode or agent_args_override's
# claude, and the models of agent_config and review_agents (bin/lib/gate-config.awk, in block or
# flow form); the wrapper by its bytes and mode, each agent by its tool line.
wrapper=$HOME/.no-mistakes/bin/opencode-gate gate_config=$HOME/.no-mistakes/config.yaml
wrapper_fix="mkdir -p ~/.no-mistakes/bin && install -m 755 $(tilde "$bin/lib/opencode-gate") ~/.no-mistakes/bin/opencode-gate"
setting="agent_path_override: {opencode: $wrapper}" tools="$(tilde "$bin/team-bootstrap") --stage tools"
claude_args="agent_args_override: {claude: [--setting-sources, \"project,local\", --strict-mcp-config, --settings, $bin/lib/gate-claude-settings.json]}"
# What the gate runs on, as the code names it (bin/lib/gate-models.json): its agent, and the model
# of its steps and of its reviewer and fixer where the file names them; gate_keys is those models
# as config.yaml's keys, and gate_runs as the PASS says them. gate_read is 0, and nothing of the
# file used, when it is not there, is not JSON or gives one of those three keys a value that is
# neither a string nor null.
gate_file=$bin/lib/gate-models.json
mapfile -t gate_want < <(jq -r '.agent, .steps_model, .review_model
  | if type == "string" then . elif . == null then "" else error("not a name") end' "$gate_file" 2>/dev/null) || true
want_agent=${gate_want[0]:-} want_steps=${gate_want[1]:-} want_review=${gate_want[2]:-}
gate_read=1
((${#gate_want[@]} == 3)) || gate_read=0 want_agent='' want_steps='' want_review=''
gate_keys='' gate_runs='' gate_roles=''
if [[ -n $want_steps ]]; then
  gate_keys="agent_config: {$want_agent: {model: $want_steps}}" gate_runs="every step on $want_steps"
fi
if [[ -n $want_review ]]; then
  gate_roles="review_agents: {reviewer: {agent: $want_agent, model: $want_review}, fixer: {agent: $want_agent, model: $want_review}}"
  gate_keys+="${gate_keys:+ and }$gate_roles" gate_runs+="${gate_runs:+ and }its reviewer and fixer on $want_review"
fi
case $want_agent in
  claude) agent_fix="Daniel sets agent: claude in ~/.no-mistakes/config.yaml, with $claude_args${gate_keys:+, $gate_keys}" ;;
  *) agent_fix="Daniel sets agent: opencode in ~/.no-mistakes/config.yaml${gate_keys:+, with $gate_keys} (then $tools names the wrapper in it)" ;;
esac
agent='' agent_unread=0 gate_unread='' gate_others=() gate_notes=() gate_later=0 gate_flag=''
# What the reads of config.yaml leave to Daniel, as the line says it of a key it could not read.
gate_form="is in a form team-doctor does not read (a line that is no plain key, list item or comment where it reads, a key given twice, a tab in the indentation, a flow collection over several lines, or a collection or an anchor where a name should be)"
gate_plain="each top-level line of the file a plain key, a comment or blank"
# The agent as config.yaml has it: a name, or a list as [a, b], which no-mistakes tries in order; a
# list of one is that agent. agent_unread is 1 when the key is in a form the read leaves to Daniel.
if [[ -f $gate_config ]]; then
  gate_names=$(awk -v names=agent -f "$bin/lib/gate-config.awk" "$gate_config") || agent_unread=1
  agent=${gate_names//$'\n'/, }
  [[ $gate_names != *$'\n'* ]] || agent="[$agent]"
fi

# One scalar of config.yaml by its path, exit 3 for a form left to Daniel (bin/lib/gate-config.awk):
# gate_scalar <path>
gate_scalar() {
  awk -v get="$1" -f "$bin/lib/gate-config.awk" "$gate_config"
}

# What config.yaml runs the gate's <agent> on, against the file. Sets gate_unread when review_agents
# is in a form the read leaves to Daniel, and reads no further; gate_others, each review role on
# another agent or with a model and no agent; gate_notes, each model that differs, with what
# config.yaml has and what the file names, and, when the file names a model and there is no
# <flag model>, an agent_config in such a form, whose model is then unchecked; and gate_later,
# whether a later-round role is set on <agent>. <flag model> is a --model among
# agent_args_override's flags, which no-mistakes lets win over both keys. A review role with no
# model runs on agent_config's, as one that is not set does: gate_models <agent> [<flag model>]
gate_models() {
  local agent=$1 flag=${2:-} steps='' unread=0 role role_agent role_model what runs
  [[ -z $want_steps$want_review ]] || steps=$(gate_scalar "agent_config.$agent.model") || unread=1
  if ((unread)); then
    [[ -n $flag ]] ||
      gate_notes+=("agent_config $gate_form, so the model its steps run on is unchecked")
  fi
  if [[ -n $flag ]]; then
    [[ -z $want_steps || $flag == "$want_steps" ]] ||
      gate_notes+=("agent_args_override.$agent's --model $flag wins over agent_config.$agent.model, so every step runs on $flag, not $want_steps")
    [[ -z $want_review || $flag == "$want_review" ]] ||
      gate_notes+=("agent_args_override.$agent's --model $flag wins over review_agents' models, so its reviewer and fixer run on $flag, not $want_review")
  elif ((unread)); then
    :
  elif [[ -n $want_steps && -z $steps ]]; then
    gate_notes+=("agent_config.$agent.model is not set, so every step runs on $agent's own default model, not $want_steps")
  elif [[ -n $want_steps && $steps != "$want_steps" ]]; then
    gate_notes+=("agent_config.$agent.model is $steps, not $want_steps")
  fi
  for role in reviewer fixer reviewer_after_round fixer_after_round; do
    if ! role_agent=$(gate_scalar "review_agents.$role.agent") || ! role_model=$(gate_scalar "review_agents.$role.model"); then
      gate_unread=review_agents
      return 0
    fi
    if [[ -z $role_agent$role_model ]]; then
      # A later-round role that is not set changes nothing.
      [[ $role != *_after_round ]] || continue
      what="review_agents.$role is not set" runs=$steps
    elif [[ $role_agent != "$agent" ]]; then
      gate_others+=("review_agents.$role.agent is ${role_agent:-not set, though its model is}")
      continue
    else
      [[ $role != *_after_round ]] || gate_later=1
      what="review_agents.$role names no model" runs=$steps
    fi
    [[ -n $want_review && -z $flag ]] || continue
    if [[ -n $role_model ]]; then
      [[ $role_model == "$want_review" ]] || gate_notes+=("review_agents.$role.model is $role_model, not $want_review")
    elif ((unread)); then
      gate_notes+=("$what, so that role runs on agent_config's model, which is unchecked")
    elif [[ $runs != "$want_review" ]]; then
      [[ -n $runs ]] || runs="$agent's own default model"
      gate_notes+=("$what, so that role runs on $runs, not $want_review")
    fi
  done
  return 0
}

# Reports the line and returns 0 when config.yaml puts a review role on another agent than the
# gate's or gives one a model and no agent, or its review_agents is in a form the read leaves to
# Daniel, so the roles' agents are unchecked; returns 1 otherwise: gate_agents <agent>
gate_agents() {
  local others
  if ((${#gate_others[@]})); then
    others=$(printf '%s, ' "${gate_others[@]}")
    report gate-agent FAIL "$(tilde "$gate_config")'s agent is $1, but ${others%, }, and the gate's reviewer and fixer run on $1 too ($(tilde "$gate_file"))" \
      "Daniel puts every review_agents role on $1 in ~/.no-mistakes/config.yaml${gate_roles:+: $gate_roles}"
  elif [[ -n $gate_unread ]]; then
    report gate-agent FAIL "$(tilde "$gate_config")'s $gate_unread $gate_form, so the agent its reviewer and fixer run on is unchecked" \
      "Daniel writes it once, as a block mapping of plain keys indented with spaces or a one-line flow mapping, $gate_plain${gate_roles:+: $gate_roles}"
  else
    return 1
  fi
}

# Reports the line on what the checks before it found, with the models that differ (gate_notes): a
# FAIL as it is, a WARN with them added, and a PASS as a WARN that names them; a PASS with none
# says the models the file names: gate_report <verdict> <reason> [<fix>]
gate_report() {
  local verdict=$1 reason=$2 fix=${3:-} notes
  if [[ $verdict != FAIL ]] && ((${#gate_notes[@]})); then
    notes=$(printf '%s; ' "${gate_notes[@]}")
    if [[ $verdict == PASS ]]; then reason+=", but "; else reason+="; and "; fi
    reason+="${notes%; } ($(tilde "$gate_file") names what the gate runs on)"
    fix+="${fix:+; and }Daniel sets $gate_keys in ~/.no-mistakes/config.yaml"
    ((!gate_later)) || fix+=", any later-round role (reviewer_after_round, fixer_after_round) on that model too"
    [[ -z $gate_flag ]] || fix+=", and takes --model out of agent_args_override.$agent"
    verdict=WARN
  elif [[ $verdict == PASS && -n $gate_runs ]]; then
    reason+=", with $gate_runs"
  fi
  report gate-agent "$verdict" "$reason" "$fix"
}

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
  local agent=$1 checked login_found daemon_found why takes fix dir search
  checked=$(command -v "$agent" 2>/dev/null) || return 1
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
    gate_report FAIL "config.yaml runs the gate on $agent, but a login shell's PATH (${gate_shell##*/} -l) $why; the gate's daemon $takes" "$fix"
  elif ((gate_daemon_ok)) && [[ -z $daemon_found || ! $daemon_found -ef $checked ]]; then
    if [[ -n $daemon_found ]]; then
      why="finds $(tilde "$daemon_found") ($(gate_version "$daemon_found")) before $(tilde "$checked")"
    else
      why="finds no $agent, not $(tilde "$checked")"
    fi
    gate_report FAIL "config.yaml runs the gate on $agent, but the gate's daemon started with a PATH that $why, and keeps it until it restarts" "$gate_restart"
  elif ((!gate_login_ok)); then
    gate_report WARN "config.yaml runs the gate on $agent, but a login shell (${gate_shell##*/} -l) did not answer within $gate_seconds s, so whether its PATH finds another $agent first is unknown" \
      "run team-doctor again; if it hangs again, Daniel checks their shell's rc file"
  elif ((!gate_daemon_ok)); then
    gate_report WARN "config.yaml runs the gate on $agent, but the gate's daemon has logged no start (no \"daemon environment ready\" line in ~/.no-mistakes/logs/daemon.log), so the $agent its gate runs is unknown" "$gate_restart"
  else
    return 1
  fi
}

if [[ $want_agent != claude && $want_agent != opencode ]]; then
  gate_reason="names ${want_agent:-no agent} for the gate to run on"
  ((gate_read)) || gate_reason="is not read (not there, not JSON, or a value of it that is no string)"
  report gate-agent FAIL "$(tilde "$gate_file") $gate_reason, and team-doctor checks a claude gate or an opencode one" \
    "Daniel has the code's file fixed (never the tools stage): its \"agent\" is claude or opencode, and a model it names a string"
elif [[ $want_agent == opencode && ! -e $wrapper ]]; then
  report gate-agent FAIL "$(tilde "$wrapper") is not installed" "$wrapper_fix"
elif [[ $want_agent == opencode ]] && ! cmp -s "$bin/lib/opencode-gate" "$wrapper"; then
  report gate-agent FAIL "$(tilde "$wrapper") is not the code's bin/lib/opencode-gate" "$wrapper_fix"
elif [[ $want_agent == opencode && ! -x $wrapper ]]; then
  report gate-agent FAIL "$(tilde "$wrapper") is not executable" "$wrapper_fix"
elif [[ $want_agent == opencode && -z ${installed[opencode]:-} ]]; then
  report gate-agent FAIL "opencode is not installed, so the wrapper has nothing to run" "the tool opencode line's fix"
elif [[ ! -f $gate_config ]]; then
  gate_restore="Daniel runs team-secrets restore in their own terminal (the secret no-mistakes-config)"
  [[ $want_agent != opencode ]] || gate_restore+=", then $tools sets $setting in it"
  report gate-agent FAIL "$(tilde "$gate_config") is not there" "$gate_restore"
elif [[ $want_agent == opencode && $(awk -f "$bin/lib/gate-config.awk" "$gate_config") != "$wrapper" ]]; then
  report gate-agent FAIL "$(tilde "$gate_config")'s agent_path_override does not name $(tilde "$wrapper") for opencode, so the gate's opencode reads Claude Code's config and not the gate's own" \
    "$tools, which sets $setting in ~/.no-mistakes/config.yaml, that key alone"
elif ((agent_unread)); then
  report gate-agent FAIL "$(tilde "$gate_config")'s agent $gate_form, so the agent the gate runs on is unchecked" \
    "Daniel writes agent: $want_agent once in ~/.no-mistakes/config.yaml, $gate_plain"
elif [[ -z $agent ]]; then
  report gate-agent FAIL "$(tilde "$gate_config") names no agent, so the gate runs on whichever agent no-mistakes finds first, not on $want_agent ($(tilde "$gate_file"))" "$agent_fix"
elif [[ $agent != "$want_agent" ]]; then
  report gate-agent FAIL "$(tilde "$gate_config")'s agent is $agent, but the gate runs on $want_agent ($(tilde "$gate_file"))" "$agent_fix"
elif [[ $agent == claude ]]; then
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
      --model) gate_flag=${gate_items[i + 1]:-} && i=$((i + 1)) && continue ;;
      --model=*) gate_flag=${gate_items[i]#--model=} && continue ;;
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
  gate_models claude "$gate_flag"
  if gate_agents claude; then
    :
  elif [[ -z ${installed[claude]:-} ]]; then
    report gate-agent FAIL "claude is not installed, so the gate has no agent to run" "the tool claude line's fix"
  elif ((gate_rc)); then
    report gate-agent FAIL "$(tilde "$gate_config")'s agent_args_override is in a form team-doctor does not read (a flow collection over several lines, a nested one, or a scalar)" \
      "Daniel writes its claude list as a block or a one-line flow sequence: $claude_args"
  elif gate_agent_path claude; then
    :
  elif ((${#gate_missing[@]} == 1 && ${#gate_settings[@]} == 0)); then
    gate_reason="config.yaml runs the gate on claude with --setting-sources $(printf '%s\n' "${gate_sources[@]}" | paste -sd ' ' -) and --strict-mcp-config, but its agent_args_override.claude has no --settings naming a file whose attribution.commit and attribution.pr are empty, so the gate's own commits and pull request bodies may carry an agent line, which team-merge refuses, and its agents run no command-guard, so they may kill or delete what is not their own"
    [[ -z $gate_stray ]] || gate_reason+=", and it has $gate_stray, which claude takes as an argument of its own (an unquoted project,local in a flow list is two items)"
    gate_report WARN "$gate_reason" "Daniel sets $claude_args in ~/.no-mistakes/config.yaml"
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
      gate_report WARN "$gate_reason" "$gate_fix"
    elif [[ -n $gate_stray ]]; then
      gate_report WARN "$gate_shown, but $gate_stray_reason" "$gate_quote"
    else
      gate_report PASS "$gate_shown, and claude is installed, and both a login shell's PATH and the daemon's find that claude"
    fi
  fi
elif [[ -z ${installed[node]:-} ]]; then
  report gate-agent FAIL "node is not installed, so the probe of the gate's command-guard plugin cannot run" "the tool node line's fix"
elif gate_models opencode && gate_agents opencode; then
  :
elif gate_agent_path opencode; then
  :
else
  # The probe (bin/lib/opencode-probe.mjs): the installed wrapper on a fake loopback model, its
  # HOME's agent-team this checkout, must refuse a denied shell call through the plugin.
  gate_probe_rc=0
  gate_probe=$(bounded 120 node "$bin/lib/opencode-probe.mjs" "$wrapper" "$TEAM_CODE" "$scratch/opencode-probe" 90 2>&1) ||
    gate_probe_rc=$?
  if ((gate_probe_rc == 0)); then
    gate_report PASS "config.yaml runs the gate on opencode through $(tilde "$wrapper"), the code's bin/lib/opencode-gate, opencode is installed, and its command-guard plugin refused a probe's denied shell call, and both a login shell's PATH and the daemon's find that opencode"
  elif ((gate_probe_rc == 3)); then
    # The probe's own status for a proven guard whose tool list misses a tool opencode offers.
    report gate-agent FAIL "config.yaml runs the gate on opencode through $(tilde "$wrapper") and its command-guard plugin refused a probe's denied shell call, but $(grep -m1 . <<<"$gate_probe" || echo "opencode offers its agents a tool the gate's tool list has no row for")" \
      "judge each tool named and give it a row in bin/lib/opencode-guard/tools.js, a guarded path changed by a reviewed PR, then run team-doctor again"
  else
    ((gate_probe_rc != 124)) || gate_probe="it did not end within 120 s"
    report gate-agent FAIL "config.yaml runs the gate on opencode through $(tilde "$wrapper"), but a probe of its command-guard plugin on a fake model failed: $(grep -m1 . <<<"$gate_probe" || echo "it exited $gate_probe_rc and said nothing"), so the gate's agents may run unguarded" \
      "fix what the probe names, keeping opencode at the tool opencode line's pin, then run team-doctor again"
  fi
fi
