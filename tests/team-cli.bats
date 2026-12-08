#!/usr/bin/env bats
# bin/team: the launcher of team (crates/team-cli), which runs TEAM_CLI or the code checkout's
# target/release/team, built first when stale (team_cli_path), team status's words when no teamd
# serves the team home, and team sessions against the test's own service with a stub claude, run by
# the run's prebuilt team.

load helpers/common

setup() {
  sandbox
  export XDG_RUNTIME_DIR=$BATS_TEST_TMPDIR/run
  mkdir -p "$XDG_RUNTIME_DIR"
}

# A team of the test's own that prints its arguments and TEAM_HOME, as TEAM_CLI: stub_team
stub_team() {
  export TEAM_CLI=$BATS_TEST_TMPDIR/stub-team
  printf '#!/bin/sh\necho "args: $*"\necho "home: ${TEAM_HOME:-none}"\nexit "${TEAM_STUB_EXIT:-0}"\n' >"$TEAM_CLI"
  chmod +x "$TEAM_CLI"
}

@test "bin/team runs TEAM_CLI with every argument as given, TEAM_HOME in its environment, and exits as it does" {
  local home=$TEAM_HOME
  stub_team
  run_bin -0 team status --json
  assert_equal "$output" "args: status --json
home: $home"
  TEAM_STUB_EXIT=75 run_bin -75 team status
  assert_equal "${lines[0]}" "args: status"
}

@test "the team home is read from the setting, as every script reads it, and handed to team" {
  local home=$TEAM_HOME
  stub_team
  mkdir -p "$HOME/.config/agent-team"
  echo "${home#"$HOME"/}" >"$HOME/.config/agent-team/home"
  unset TEAM_HOME
  run -0 "$REPO_ROOT/bin/team" status
  assert_equal "${lines[1]}" "home: $home"
}

@test "with no team home named, a command is refused before team runs, and help still answers" {
  stub_team
  unset TEAM_HOME
  # run, not run_bin, whose sandbox guard refuses an unset TEAM_HOME.
  run -1 --separate-stderr "$REPO_ROOT/bin/team" status
  assert_equal "$stderr" "team: neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  assert_equal "$output" ""
  run -0 "$REPO_ROOT/bin/team" status --help=full --json
  assert_equal "$output" "args: status --help=full --json
home: none"
  # A help flag after -- is an argument, not a request for help.
  run -1 "$REPO_ROOT/bin/team" mcp -- --help
}

@test "a TEAM_CLI that is no executable file is refused, naming it" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own
  export TEAM_CLI=$BATS_TEST_TMPDIR/missing-team
  run_bin -1 --separate-stderr team status
  assert_equal "$stderr" "team: TEAM_CLI names $TEAM_CLI, which is not an executable file"
}

@test "with no TEAM_CLI, the code checkout's team is built when stale, once, and run" {
  local code=$BATS_TEST_TMPDIR/code
  unset TEAM_CLI
  mkdir -p "$code"
  copy_bin "$code/bin"
  mkdir -p "$code/crates/team-cli/src"
  echo 'fn main() {}' >"$code/crates/team-cli/src/main.rs"
  echo '[workspace]' >"$code/Cargo.toml"
  stub_command cargo
  stub_script cargo <<'SH'
mkdir -p target/release
printf '#!/bin/sh\necho "built team: $*"\n' >target/release/team
printf '#!/bin/sh\necho teamd\n' >target/release/teamd
chmod +x target/release/team target/release/teamd
SH
  run -0 "$code/bin/team" status
  assert_equal "$output" "built team: status"
  run -0 "$code/bin/team" status --json
  assert_equal "$output" "built team: status --json"
  assert_equal "$(stub_calls cargo)" '["build","--release","--locked","--bin","teamd","--bin","team","--bin","door-discord","-q"]'
}

# A PreToolUse call of Bash in an indexed worktree of the test's own, as Claude Code sends it, on
# stdin of bin/team hook codegraph-reminder: hook_run <status> <command>
hook_run() {
  local tree=$BATS_TEST_TMPDIR/tree
  if [[ ! -e $tree/.codegraph/codegraph.db ]]; then
    git init -q "$tree"
    mkdir -p "$tree/.codegraph" "$tree/src"
    : >"$tree/.codegraph/codegraph.db"
  fi
  run "$1" --separate-stderr "$REPO_ROOT/bin/team" hook codegraph-reminder \
    <<<"$(jq -cn --arg c "$2" --arg cwd "$tree" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}, cwd: $cwd}')"
}

@test "team hook codegraph-reminder runs with no team home named and prints team's reminder" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS AGENT_TEAM_ROLE=builder
  unset TEAM_HOME
  hook_run -0 "grep -rn foo src"
  assert_equal "$stderr" ""
  assert_equal "$(jq -r .hookSpecificOutput.additionalContext <<<"$output")" 'CodeGraph: this worktree is indexed, so the codegraph_explore tool, or codegraph explore "foo", finds where code is and what calls it in one call; grep stays right for literal text, config and files CodeGraph does not index (bash, Markdown).'
  hook_run -0 "grep -n foo src/a.rs"
  assert_equal "$output:$stderr" ":"
}

@test "team hook, with a missing, stale or failing team, exits 0 printing nothing and builds nothing" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own
  export AGENT_TEAM_ROLE=builder
  unset TEAM_HOME
  TEAM_CLI=$BATS_TEST_TMPDIR/team-gone hook_run -0 "grep -rn foo src"
  assert_equal "$output:$stderr" ":"
  # A code checkout with no team built, and no TEAM_CLI to stand in for it.
  mkdir "$BATS_TEST_TMPDIR/code"
  copy_bin "$BATS_TEST_TMPDIR/code/bin"
  printf '#!/usr/bin/env bash\necho "cargo $*" >>"%s"\nexit 1\n' "$STUB_CALLS/cargo.log" >"$BATS_TEST_TMPDIR/stubs/cargo"
  chmod +x "$BATS_TEST_TMPDIR/stubs/cargo"
  TEAM_CLI='' run -0 --separate-stderr "$BATS_TEST_TMPDIR/code/bin/team" hook codegraph-reminder <<<'{}'
  assert_equal "$output:$stderr" ":"
  [[ ! -e $STUB_CALLS/cargo.log ]]
  # A team that fails, loudly.
  printf '#!/bin/sh\necho out; echo err >&2; exit 70\n' >"$BATS_TEST_TMPDIR/team-fails"
  chmod +x "$BATS_TEST_TMPDIR/team-fails"
  TEAM_CLI=$BATS_TEST_TMPDIR/team-fails hook_run -0 "grep -rn foo src"
  assert_equal "$output:$stderr" ":"
}

@test "team status, with no teamd serving the team home, exits 75 with the words to start one" {
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  run_bin -75 --separate-stderr team status
  assert_equal "$stderr" "teamd is not running for $TEAM_HOME: teamd service start, or team-timers enable to install it"
  assert_equal "$output" ""
  run_bin -75 --separate-stderr team status --json
  assert_equal "$stderr" "teamd is not running for $TEAM_HOME: teamd service start, or team-timers enable to install it"
}

@test "team sessions prints the sandbox's service's sessions from the ledger and one claude agents list" {
  stub_reply claude '[{"id":"bbbb2222","name":"T1-builder-01","state":"working","sessionId":"bbbb2222-0000"},
 {"id":"cccc3333","name":"T1-reviewer","state":"stopped","sessionId":"cccc3333-0000"},
 {"id":"eeee5555","name":"coordinator","state":"blocked","sessionId":"eeee5555-0000"}]'
  cat >"$TEAM_HOME/ledger.jsonl" <<'JSONL'
{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"launch","role":"builder","session":"aaaa1111","toolkits":[],"worktree":"/work/T1-01","ticket":"01","brief":"brief-build-01"}
{"ts":"2026-12-01T00:01:00Z","task":"T1","event":"launch","role":"builder","session":"bbbb2222","toolkits":[],"worktree":"/work/T1-01","ticket":"01","brief":"brief-resume-build-01"}
{"ts":"2026-12-01T00:02:00Z","task":"T1","event":"launch","role":"reviewer","session":"cccc3333","toolkits":[],"worktree":"/work/T1"}
{"ts":"2026-12-01T00:03:00Z","task":"T2","event":"launch","role":"planner","session":"dddd4444","toolkits":[],"worktree":"/work/T2"}
{"ts":"2026-12-01T00:04:00Z","task":"T2","event":"closed"}
JSONL
  run_bin -0 team sessions
  assert_equal "$output" "T1-builder-01 bbbb2222 resumed busy
T1-reviewer cccc3333 launched gone
coordinator eeee5555 waiting-on-permission
assistant - gone"
  run_bin -0 team sessions --json
  assert_equal "$(jq -c '[.sessions[] | [.task, .name, .session, .role, .ticket, .worktree, .life, .activity]], .coordinator.session, .assistant' <<<"$output")" '[["T1","T1-builder-01","bbbb2222","builder","01","/work/T1-01","resumed","busy"],["T1","T1-reviewer","cccc3333","reviewer",null,"/work/T1","launched","gone"]]
"eeee5555"
{"name":"assistant","session":null,"activity":"gone","quiet":null,"running":null}'
  assert_equal "$(stub_calls claude)" '["agents","--json"]'
  teamd_test_stop
}

@test "team answers help at each level, and refuses another with exit 2" {
  run_bin -0 team status --help
  assert_equal "${lines[0]}" "Print whether teamd serves, its ledger, the replay check, the effects standing and the schedule"
  assert_equal "${lines[-1]}" "Full help: team status --help=full"
  run_bin -0 team --help=full --json
  assert_equal "$(jq -r '.command + " " + .detail' <<<"$output")" "team full"
  run_bin -2 --separate-stderr team status --help=long
  assert_equal "$stderr" "team status: --help=long is not a help level: give --help, --help=brief or --help=full"
}
