#!/usr/bin/env bats
# bin/lib/gate-rules.md: the rules every agent of the gate reads, its CPU load cap, its scratch
# under the worktree's .scratch/gate/, its kill by the agent's own pid, its names without a
# task's and when a script that changes data is only read; the SessionStart hook of
# bin/lib/gate-claude-settings.json that loads them on a Claude Code gate, run here as Claude Code
# runs a hook's command; and that file's deny rules, the email migration's judged by the suite's
# model of how Claude Code matches a rule (denied_in) and the list held to settings/worker.json's.
# tests/opencode-gate.bats holds the instructions that load the rules on an opencode gate.

load helpers/common

setup() {
  sandbox
  RULES=$HOME/agent-team/bin/lib/gate-rules.md
  mkdir -p "${RULES%/*}"
  cp "$REPO_ROOT/bin/lib/gate-rules.md" "$RULES"
}

# gate_rules_drift <gate settings file>: a line for each way the file's deny rules differ from the
# rules of settings/worker.json that guard production and real data, which are all of the workers'
# rules but the groups left out below. It prints nothing when the two lists agree.
gate_rules_drift() {
  local gate=$1 rule pattern left
  local -A of_gate=() of_workers=()
  # A pattern for each group of the workers' rules the gate's file leaves out, read as an extended
  # regular expression against the whole rule. None of them guards production or real data.
  local -a workers=() left_out=(
    # Whole tools a worker session has no use for.
    '^[A-Za-z]+$'
    # A worker's branch and history: the base branch, the lease, a reset, a clean, a skipped hook.
    '^Bash\(git (-C \* )?push '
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
    '^Bash\(gh(-axi)? (pr merge|api)'
    '^Bash\(team( |-thread |-run-approved )'
    'team-clean-messages'
    # The team's own secrets and credential files, and a project's .env files.
    '\.claude/channels|agent-team/(review-app|owner-details|records-token|withheld-alerts|\*\.pem)'
    '^(Read|Edit)\((~/\.claude|~/\.config/gh|//\*\*/\.env)'
    # The prototype browser of a builder.
    '9222|CHROME_DEVTOOLS|agent-team[-/]proto|host\.sock'
  )
  while IFS= read -r rule; do of_gate[$rule]=1; done < <(jq -r '.permissions.deny[]' "$gate")
  while IFS= read -r rule; do
    of_workers[$rule]=1
    workers+=("$rule")
  done < <(jq -r '.permissions.deny[]' "$REPO_ROOT/settings/worker.json")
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
  assert_contains "$rules" 'Only read a script whose run changes data (a migration, a seeder, a reset) when the run'"'"'s intent says it is not run or the project'"'"'s production would be its target'
  assert_contains "$rules" 'never run it, and never import it, a loop that imports each changed module included'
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
# settings/worker.json reaches it: its own settings file refuses what reaches production or real
# data. Conventioner's email migration rewrites every account's address.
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

# The gate's list is a copy, so it is checked against its source: a rule settings/worker.json
# gains that matches no left-out pattern, or one the gate's file loses, fails here by name.
@test "a Claude Code gate's deny rules are the workers' rules that guard production and real data, and a rule taken out, added or of a left-out group is named" {
  local settings=$REPO_ROOT/bin/lib/gate-claude-settings.json copy=$BATS_TEST_TMPDIR/gate.json
  run -0 gate_rules_drift "$settings"
  assert_equal "$output" ''

  jq '.permissions.deny -= ["Bash(*uv run* *migrate_user_emails*)"]' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_equal "$output" "the gate lacks the workers' rule: Bash(*uv run* *migrate_user_emails*)"

  jq '.permissions.deny += ["Bash(*pytest*)"]' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_equal "$output" 'the gate denies what no worker is denied: Bash(*pytest*)'

  jq '.permissions.deny += ["Bash(team ask *)"]' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_equal "$output" 'the gate holds a rule of a group it leaves out: Bash(team ask *)'

  jq 'del(.permissions)' "$settings" >"$copy"
  run -0 gate_rules_drift "$copy"
  assert_contains "$output" "no deny rule read from $copy or from the workers' settings"
  assert_contains "$output" "the gate lacks the workers' rule: Bash(vercel*)"
}
