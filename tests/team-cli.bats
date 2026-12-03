#!/usr/bin/env bats
# bin/team: the launcher of team (crates/team-cli), which runs TEAM_CLI or the code checkout's
# target/release/team, built first when stale (team_cli_path), and team status's words when no
# teamd serves the team home, run by the run's prebuilt team.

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
  assert_equal "$(stub_calls cargo)" '["build","--release","--locked","--bin","teamd","--bin","team","-q"]'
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

@test "team answers help at each level, and refuses another with exit 2" {
  run_bin -0 team status --help
  assert_equal "${lines[0]}" "Print whether teamd serves, its ledger, the replay check, the effects standing and the schedule"
  assert_equal "${lines[-1]}" "Full help: team status --help=full"
  run_bin -0 team --help=full --json
  assert_equal "$(jq -r '.command + " " + .detail' <<<"$output")" "team full"
  run_bin -2 --separate-stderr team status --help=long
  assert_equal "$stderr" "team status: --help=long is not a help level: give --help, --help=brief or --help=full"
}
