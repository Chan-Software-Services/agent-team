#!/usr/bin/env bats
# bin/lib/gate-rules.md: the rules every agent of the gate reads, its CPU load cap, its scratch
# under the worktree's .scratch/gate/, its kill by the agent's own pid, its names without a
# task's, when a script that changes data is only read and its read of the repository's
# AGENTS.md; the SessionStart hook of bin/lib/gate-claude-settings.json that loads them on a
# Claude Code gate, run here as Claude Code runs a hook's command; and that file's deny rules,
# the Bash ones on the email migration, the owner's details file and the log of withheld posts
# judged by the suite's model of how Claude Code matches a rule (denied_in), the Read and Edit
# ones on those two files looked up by name, and the list held to settings/worker.json's.
# tests/opencode-gate.bats holds the instructions that load the rules on an opencode gate.

load helpers/common

setup() {
  sandbox
  RULES=$HOME/agent-team/bin/lib/gate-rules.md
  mkdir -p "${RULES%/*}"
  cp "$REPO_ROOT/bin/lib/gate-rules.md" "$RULES"
}

# gate_rules_drift <gate settings file> [<workers' settings file>]: a line for each way the file's
# deny rules differ from the rules of the workers' file, settings/worker.json unless one is named,
# that deny a whole tool or guard production and real data, which are all of the workers' rules but
# the groups left out below. It prints nothing when the two lists agree.
gate_rules_drift() {
  local gate=$1 workers_file=${2:-$REPO_ROOT/settings/worker.json} rule pattern left
  local -A of_gate=() of_workers=()
  # A pattern for each group of the workers' rules the gate's file leaves out, read as an extended
  # regular expression against the whole rule. None of them guards production or real data. A whole
  # tool that is denied to the workers and that a gate step needs gets a pattern of its own here,
  # its name alone ('^Name$'), with the reason; none does today.
  local -a workers=() left_out=(
    # A worker's branch and history: the base branch, the lease, a reset, a clean, a skipped hook.
    '^Bash\((\*/)?git (-\* )?push '
    '^Bash\(git (reset |clean|branch -D)'
    '--no-verify|^Bash\(git commit .*-n'
    # Git's hooks path and config.
    'hooks[Pp]ath|GIT_CONFIG_|^Bash\(git (-C \* )?config \*-section'
    # The gate's own directory, where its agents' worktrees are, and its git remote.
    'no-mistakes'
    # The machine: root, ssh keys, Docker's prunes, /proc.
    'sudo'
    '\.ssh'
    '^Bash\((\*/)?docker .*prune'
    '/proc/'
    # A role's rules: sessions a worker starts, merges, the team's own scripts and threads.
    '^Bash\((\*/)?claude '
    '^Bash\((\*/)?teamd session launch'
    '^Bash\(gh(-axi)? (pr merge|api)'
    '^Bash\(team( |-thread |-run-approved )'
    'team-clean-messages'
    # The credential files: the team's own, Claude Code's and gh's.
    '\.claude/channels|agent-team/(review-app|records-token|\*\.pem)'
    '^(Read|Edit)\((~/\.claude|~/\.config/gh)'
    # A project's .env files, by the three names the workers' file has, so that a later rule on
    # another, such as .env.production, is not passed as left out.
    '^(Read|Edit)\(//\*\*/\.env(\.(\*\.)?local)?\)$'
    # The prototype browser of a builder.
    '9222|CHROME_DEVTOOLS|agent-team[-/]proto|host\.sock'
    # The walk view of a headless host and an opened prototype: their port, units and runtime
    # directories.
    ':7979|agent-team-(walk-view|look)'
  )
  while IFS= read -r rule; do of_gate[$rule]=1; done < <(jq -r '.permissions.deny[]' "$gate")
  while IFS= read -r rule; do
    of_workers[$rule]=1
    workers+=("$rule")
  done < <(jq -r '.permissions.deny[]' "$workers_file")
  if ((${#of_gate[@]} == 0 || ${#workers[@]} == 0)); then
    echo "no deny rule read from $gate or from the workers' settings"
  fi
  for rule in "${!of_gate[@]}"; do
    [[ -n ${of_workers[$rule]:-} ]] || echo "the gate denies what no worker is denied: $rule"
  done
  for rule in "${workers[@]}"; do
    left=
    for pattern in "${left_out[@]}"; do
      if [[ $rule =~ $pattern ]]; then
        left=1
        break
      fi
    done
    if [[ -n ${of_gate[$rule]:-} && -n $left ]]; then
      echo "the gate holds a rule of a group it leaves out: $rule"
    elif [[ -z ${of_gate[$rule]:-} && -z $left ]]; then
      echo "the gate lacks the workers' rule: $rule"
    fi
  done
}

@test "the rules hold the team's load cap with its timeout, the scratch under .scratch/gate/, the kill by the agent's own pid, names without a task's, and a script that changes data only read" {
  local rules
  rules=$(<"$REPO_ROOT/bin/lib/gate-rules.md")
  assert_contains "$rules" 'Add at most 4 busy CPU cores of load of your own beyond the project'"'"'s own test command'
  assert_contains "$rules" 'never one per core or `nproc`, and give it a timeout no longer than the run it loads.'
  assert_contains "$rules" 'under your worktree'"'"'s `.scratch/gate/`, never under `/tmp`: `mkdir -p .scratch/gate && mktemp -d "$PWD/.scratch/gate/<name>.XXXXXX"`'
  assert_contains "$rules" 'Start each server from inside that directory, note its pid (`$!`)'
  assert_contains "$rules" 'and remove the directory by the path `mktemp` printed.'
  assert_contains "$rules" 'stop it by that pid alone once its run ends, never by `pkill`, `killall` or a kill of a `pgrep` or `ps` search'
  assert_contains "$rules" 'never after the branch, a task or ticket id (such as `TEAM_TASK`'"'"'s value)'
  assert_contains "$rules" 'Read, and never run or import, a script whose run changes data (a migration, a seeder, a reset) when the run'"'"'s intent says it is not run, or when running it here would reach the project'"'"'s production'
  assert_contains "$rules" 'a run against your worktree'"'"'s own local stack is fine unless the intent rules it out.'
  assert_contains "$rules" 'An import runs the file'"'"'s top level, so a loop that imports each changed module leaves such a script out.'
}

@test "the rules send an agent to the repository's AGENTS.md before it judges or changes anything, since an opencode gate loads none at the worktree's top" {
  local rules
  rules=$(<"$REPO_ROOT/bin/lib/gate-rules.md")
  assert_contains "$rules" '- Before you judge or change the repository, read the `AGENTS.md` at its top when there is one: it holds the project'"'"'s own rules, and it may not be in your prompt.'
}

@test "a Claude Code gate's agents read the rules at each session start, its compactions and resumes included" {
  local settings=$REPO_ROOT/bin/lib/gate-claude-settings.json command
  # One entry with no matcher, which Claude Code runs on every source of a session's start.
  run -0 jq -c '[.hooks.SessionStart[] | {matcher, types: [.hooks[].type]}]' "$settings"
  assert_equal "$output" '[{"matcher":null,"types":["command"]}]'
  command=$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$settings")
  # Claude Code runs a hook's command in a shell, which expands its $HOME, and adds what it
  # prints to the session's context.
  run -0 bash -c "$command" </dev/null
  assert_equal "$output" "$(<"$RULES")"
}

# The gate's Claude loads no user settings and is not started by team-worker, so no deny rule of
# settings/worker.json reaches it: its own settings file holds a copy of those that deny a whole
# tool or guard production and real data. Conventioner's email migration rewrites every account's
# address.
@test "a Claude Code gate's agents are denied running the email migration script, while reading and searching it and an ordinary test run stay allowed" {
  local settings=$REPO_ROOT/bin/lib/gate-claude-settings.json command
  while IFS= read -r command; do
    denied_in "$settings" "$command" || { echo "not denied: $command" >&2; return 1; }
  done <<'COMMANDS'
python back-end/migrations/migrate_user_emails.py --apply
cd back-end && python3 -m migrations.migrate_user_emails
scripts/th-compose.sh exec api python migrations/migrate_user_emails.py
scripts/th-compose.sh run --rm api migrate_user_emails
uv run back-end/migrations/migrate_user_emails.py
COMMANDS
  while IFS= read -r command; do
    if denied_in "$settings" "$command"; then echo "denied: $command" >&2; return 1; fi
  done <<'COMMANDS'
cat back-end/migrations/migrate_user_emails.py
grep -n email back-end/migrations/migrate_user_emails.py
git log -p -- back-end/migrations/migrate_user_emails.py
pytest
pytest back-end/tests/test_migrate_user_emails.py
uv run pytest
npm test
git log
scripts/th-compose.sh up -d
scripts/th-compose.sh exec api pytest
COMMANDS
}

# Neither file is a credential: one holds the owner's address, phone and email, the other the texts
# of team-timers' notices that the content scan withheld, and a gate agent writes text that goes to
# public repositories.
@test "a Claude Code gate's agents are denied the owner's details file and the log of withheld posts, while a search for either name stays allowed" {
  local settings=$REPO_ROOT/bin/lib/gate-claude-settings.json command rule
  while IFS= read -r command; do
    denied_in "$settings" "$command" || { echo "not denied: $command" >&2; return 1; }
  done <<'COMMANDS'
cat ~/.config/agent-team/owner-details.json
jq . $HOME/.config/agent-team/owner-details.json
cat ~/.local/state/agent-team/withheld-alerts.log
tail -n 5 $HOME/.local/state/agent-team/withheld-alerts.log
COMMANDS
  # denied_in reads the Bash rules alone, so the Read and Edit tools' rules are looked up by name.
  while IFS= read -r rule; do
    jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$settings" >/dev/null ||
      { echo "no rule: $rule" >&2; return 1; }
  done <<'RULES'
Read(~/.config/agent-team/owner-details*)
Edit(~/.config/agent-team/owner-details*)
Read(~/.local/state/agent-team/withheld-alerts*)
Edit(~/.local/state/agent-team/withheld-alerts*)
RULES
  while IFS= read -r command; do
    if denied_in "$settings" "$command"; then echo "denied: $command" >&2; return 1; fi
  done <<'COMMANDS'
grep -rn owner-details.json bin sops
grep -rn withheld-alerts.log bin sops
ls ~/.local/state/agent-team
COMMANDS
}

# The gate's list is a copy, so it is checked against its source: a rule settings/worker.json
# gains that matches no left-out pattern, or one the gate's file loses, fails here by name.
@test "a Claude Code gate's deny rules are the workers' whole tools and their rules that guard production and real data, and a rule taken out, added or of a left-out group is named" {
  local settings=$REPO_ROOT/bin/lib/gate-claude-settings.json copy=$BATS_TEST_TMPDIR/gate.json
  run -0 gate_rules_drift "$settings"
  assert_equal "$output" ''

  jq '.permissions.deny -= ["Bash(*uv run* *migrate_user_emails*)"]' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_equal "$output" "the gate lacks the workers' rule: Bash(*uv run* *migrate_user_emails*)"

  # A whole tool: one the gate's list loses, and one the workers' list alone gains.
  jq '.permissions.deny -= ["RemoteTrigger"]' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_equal "$output" "the gate lacks the workers' rule: RemoteTrigger"
  jq '.permissions.deny += ["SendPostcard"]' "$REPO_ROOT/settings/worker.json" >"$copy"
  run -0 gate_rules_drift "$settings" "$copy"
  assert_equal "$output" "the gate lacks the workers' rule: SendPostcard"

  jq '.permissions.deny += ["Bash(*pytest*)"]' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_equal "$output" 'the gate denies what no worker is denied: Bash(*pytest*)'

  jq '.permissions.deny += ["Bash(team ask *)"]' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_equal "$output" 'the gate holds a rule of a group it leaves out: Bash(team ask *)'

  # A .env file of another name than the three left out is no part of that group.
  jq '.permissions.deny += ["Read(//**/.env.production)"]' "$REPO_ROOT/settings/worker.json" >"$copy"
  run -0 gate_rules_drift "$settings" "$copy"
  assert_equal "$output" "the gate lacks the workers' rule: Read(//**/.env.production)"

  jq 'del(.permissions)' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_contains "$output" "no deny rule read from $copy or from the workers' settings"
  assert_contains "$output" "the gate lacks the workers' rule: Bash(vercel*)"
}
