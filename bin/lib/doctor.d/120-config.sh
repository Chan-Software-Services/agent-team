# config        `team-config diff`: warns on each way this machine's Claude config differs from
#               the team home's machine/claude/, but for a marketplace or plugin missing here, an
#               unanswered `claude plugin list` and memory. A built-in plugin (<name>@builtin) still
#               listed in plugins.txt is such a difference, a warning that names its removal. Its
#               fix names, first, each agent to give its model in the team home's models.toml
#               (an item agent <name> no model), or that file to make readable (agent <name>
#               models.toml unreadable), as sops/models.md says; then each line of plugins.txt and
#               each skill to remove from machine/claude/. Neither team-config apply nor capture
#               does any of these, and those two are the fix for any other difference.
# plugins       Fails while a marketplace or plugin of machine/claude/plugins.txt is missing here
#               (`team-config diff`), with the commands that add them. A built-in plugin is never
#               missing, listed or not, so none is offered an install.
# memory        `team-config diff`: warns while a registered project with its primary checkout
#               here does not keep its auto memory in the team home's memory/<project>/.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin and err, the doctor's

# The config, plugins and memory lines: one team-config diff.
rc=0
config=$(TEAM_HOME=$TEAM_HOME bounded 60 "$bin/team-config" diff --json 2>"$err" </dev/null) || rc=$?
if ((rc > 1)) || ! jq -e 'type == "array"' <<<"$config" >/dev/null 2>&1; then
  reason=$(first_error)
  reason=${reason:-team-config diff exited $rc}
  report config WARN "$reason" "fix what team-config names, then run team-doctor again"
  report plugins FAIL "unknown, since team-config diff did not answer: $reason" "the config line's fix"
  report memory WARN "unknown, since team-config diff did not answer: $reason" "the config line's fix"
else
  # The config differences (each but a missing marketplace or plugin, an unanswered plugin list
  # and memory); whether claude plugin list answered; the plugins and marketplaces missing; the
  # commands that add them; the memory differences; what models.toml is to gain and the removals
  # the config differences ask for; and whether any config difference asks for neither.
  mapfile -d '' -t config_parts < <(jq --raw-output0 --arg models "$TEAM_HOME/models.toml" '
    def removal: .state | startswith("is built in: ") or startswith("is the code");
    def modelless: (.item | startswith("agent "))
      and (.state == "no model" or .state == "models.toml unreadable");
    [.[] | select(.state != "not installed" and .state != "not added" and .item != "plugins"
      and (.item | startswith("memory ") | not))] as $config |
    ([$config[] | "\(.item) \(.state)"] | join(", ")),
    (any(.[]; .item == "plugins") | tostring),
    ([.[] | select(.state == "not installed" or .state == "not added") | .item] | join(", ")),
    ([.[] | select(.state == "not added") | "claude plugin marketplace add \(.item | ltrimstr("marketplace "))"]
      + [.[] | select(.state == "not installed") | "claude plugin install \(.item | ltrimstr("plugin ")) --scope user"]
      | join("; ")),
    ([.[] | select(.item | startswith("memory ")) | "\(.item) \(.state)"] | join(", ")),
    ([(select(any($config[]; modelless and .state == "models.toml unreadable")) |
        "make \($models) readable, as sops/models.md says"),
      ([$config[] | select(modelless and .state == "no model") | .item | ltrimstr("agent ")] |
        select(length > 0) |
        "give \(join(" and ")) \(if length > 1 then "each " else "" end)its model in \($models), as sops/models.md says"),
      ([$config[] | select(removal and (.item | startswith("plugin "))) | .item] |
        select(length > 0) |
        "remove the line\(if length > 1 then "s" else "" end) \(join(", ")) from machine/claude/plugins.txt"),
      ([$config[] | select(removal and (.item | startswith("skill "))) |
        "machine/claude/skills/\(.item | ltrimstr("skill "))/"] |
        select(length > 0) | "remove \(join(", "))")] | join("; ")),
    (any($config[]; (removal or modelless) | not) | tostring)' <<<"$config")
  config_others=${config_parts[0]} plugins_missing=${config_parts[2]} memory=${config_parts[4]}
  if [[ -z $config_others ]]; then
    report config PASS "this machine's Claude config is the team home's"
  else
    fix=${config_parts[5]}
    if [[ ${config_parts[6]} == true ]]; then
      fix+=${fix:+; }"team-config diff --full, then team-config apply (take the team home's) or team-config capture (keep this machine's)"
    fi
    report config WARN "$config_others" "$fix"
  fi
  if [[ ${config_parts[1]} == true ]]; then
    report plugins FAIL "\`claude plugin list\` did not answer" "install Claude Code and sign in (the tool claude and claude login lines)"
  elif [[ -z $plugins_missing ]]; then
    report plugins PASS "every marketplace and plugin of plugins.txt is installed"
  else
    report plugins FAIL "missing $plugins_missing" "${config_parts[3]}"
  fi
  if [[ -z $memory ]]; then
    report memory PASS "every project here keeps its auto memory in the team home"
  else
    report memory WARN "$memory" "team-config apply"
  fi
fi
