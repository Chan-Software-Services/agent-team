# The builders' autocompaction trial, for team-worker (sops/model-trials.md, "The builders'
# autocompaction trial"): each task's builders compact in one arm, the trial's window or the
# context mark's, and the team home's autocompact-trial switches the trial off.
# Sourced after team.sh: source "$TEAM_LIB/autocompact-trial.sh"
#
# AUTOCOMPACT_TRIAL_WINDOW: the trial arm's auto-compaction window, as claude --autocompact takes
# it.
# The other arm is the context mark's (bin/lib/context-mark).
#
# autocompact_trial: prints on or off, from the team home's autocompact-trial, whose lines but
# comments (#) and empty ones are one trial=on or trial=off line; on when there is no such file.
# Fails, printing nothing, on anything else, and on a file that cannot be read, with one line on
# stderr: that the file is malformed, and what it needs.
#
# autocompact_arm <task> <model> <mark window>: prints the arm of a builder launch of <task> on
# <model> (the model it launches on, as its launch event logs it): the autocompact_arm of the task's
# first builder launch in the ledger, nothing when that one logged none (the task is out of the
# trial); with no builder launch of the task yet, the opposite of the latest task's whose first
# builder launch logged one on the same model family: <mark window> after the trial's window, the
# trial's window after any other (a mark's, the current one or an earlier), and <mark window> for a
# family's first. A model's family is opus, sonnet, haiku or fable when its name holds one, else the
# model as logged (default, say).

# shellcheck shell=bash
AUTOCOMPACT_TRIAL_WINDOW=120k

autocompact_trial() {
  local file=$TEAM_HOME/autocompact-trial line words=()
  if [[ ! -e $file ]]; then
    echo on
    return 0
  fi
  if [[ -f $file && -r $file ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
      [[ -z $line || $line == '#'* ]] || words+=("$line")
    done <"$file"
  fi
  if ((${#words[@]} == 1)) && [[ ${words[0]} =~ ^trial=(on|off)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  echo "${0##*/}: $file is malformed: it needs one trial=on or trial=off line, or no file for on" >&2
  return 1
}

autocompact_arm() {
  [[ -e $TEAM_HOME/ledger.jsonl ]] || {
    printf '%s\n' "$3"
    return 0
  }
  jq -rRn --arg task "$1" --arg model "$2" --arg mark "$3" --arg trial "$AUTOCOMPACT_TRIAL_WINDOW" '
    def family: ascii_downcase | ((capture("(?<f>opus|sonnet|haiku|fable)") | .f) // .);
    # Each task'"'"'s first builder launch, in ledger order.
    (reduce (inputs | fromjson? | select(type == "object" and .event == "launch" and .role == "builder"
        and (.task | type) == "string")) as $e ({seen: {}, firsts: []};
      if .seen[$e.task] then . else .seen[$e.task] = true | .firsts += [$e] end) | .firsts) as $firsts
    | ($firsts | map(select(.task == $task)) | first) as $own
    | if $own then ($own.autocompact_arm | strings) // ""
      else ([$firsts[] | select((.autocompact_arm | type) == "string" and ((.model | strings) // "default" | family) == ($model | family))]
          | last | .autocompact_arm) as $latest
        | if $latest == null or $latest == $trial then $mark else $trial end
      end' "$TEAM_HOME/ledger.jsonl"
}
