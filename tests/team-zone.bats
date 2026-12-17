#!/usr/bin/env bats
# bin/lib/team.sh's daniel_zone: Daniel's zone for a script, from team zone --name (crates/team-cli)
# once per process, and the zone UTC with DANIEL_ZONE_FALLBACK set when it cannot be read. The
# binary is the run's prebuilt team, a stub that logs its calls, or none; crates/team-cli/tests/zone.rs
# holds what team zone itself prints.

# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own
load helpers/common

setup() {
  sandbox
  real_cli=$TEAM_CLI_FOR_TESTS
  calls=$BATS_TEST_TMPDIR/team-calls
}

# zone_is <json>: the team home's zone.json.
zone_is() {
  printf '%s\n' "$1" >"$TEAM_HOME/zone.json"
}

# fake_team <body>: a team of the test's own as TEAM_CLI, which logs its arguments, then runs <body>.
fake_team() {
  printf '#!/usr/bin/env bash\necho "$*" >>%q\n%s\n' "$calls" "$1" >"$BATS_TEST_TMPDIR/fake-team"
  chmod +x "$BATS_TEST_TMPDIR/fake-team"
  export TEAM_CLI=$BATS_TEST_TMPDIR/fake-team
}

# in_script <body>: <body>, run in a Bash that has sourced the library, as one process.
in_script() {
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; eval "$2"' _ "$REPO_ROOT" "$1"
}

@test "daniel_zone gives the zone of zone.json, with no fallback set" {
  TEAM_CLI=$real_cli
  export TEAM_CLI
  zone_is '{"zone": "Asia/Taipei"}'
  in_script 'daniel_zone; echo "fallback=${DANIEL_ZONE_FALLBACK:-}"'
  assert_equal "$status $output" "0 Asia/Taipei
fallback="
  assert_equal "$stderr" ""
}

@test "daniel_zone asks team zone --name once per process, as a direct call, and its variable holds the zone after" {
  fake_team 'echo Asia/Taipei'
  in_script 'daniel_zone >/dev/null; daniel_zone; daniel_zone; echo "held=$DANIEL_ZONE"'
  assert_equal "$status $output" "0 Asia/Taipei
Asia/Taipei
held=Asia/Taipei"
  assert_equal "$(<"$calls")" "zone --name"
}

@test "daniel_zone gives UTC with no fallback set when there is no zone.json" {
  TEAM_CLI=$real_cli
  export TEAM_CLI
  in_script 'daniel_zone; echo "fallback=${DANIEL_ZONE_FALLBACK:-}"'
  assert_equal "$status $output" "0 UTC
fallback="
}

@test "daniel_zone gives UTC with DANIEL_ZONE_FALLBACK set when zone.json is bad" {
  TEAM_CLI=$real_cli
  export TEAM_CLI
  zone_is '{"zone": "Mars/Olympus"}'
  in_script 'daniel_zone; echo "fallback=$DANIEL_ZONE_FALLBACK"'
  assert_equal "$status $output" "0 UTC
fallback=1"
  zone_is 'not json'
  in_script 'daniel_zone; echo "fallback=$DANIEL_ZONE_FALLBACK"'
  assert_equal "$status $output" "0 UTC
fallback=1"
}

@test "daniel_zone gives UTC with DANIEL_ZONE_FALLBACK set from an old team that has no zone command" {
  fake_team 'echo "error: unrecognized subcommand '"'zone'"'" >&2; exit 2'
  in_script 'daniel_zone; echo "fallback=$DANIEL_ZONE_FALLBACK"'
  assert_equal "$status $output" "0 UTC
fallback=1"
}

@test "daniel_zone gives UTC with DANIEL_ZONE_FALLBACK set when no team can be named" {
  export TEAM_CLI=$BATS_TEST_TMPDIR/absent
  in_script 'daniel_zone; echo "fallback=$DANIEL_ZONE_FALLBACK"'
  assert_equal "$status $output" "0 UTC
fallback=1"
}

# wall-clock: freshness compares file times, which a test sets through touch -d from the moved
# clock while a bare touch writes the real one.
# bats test_tags=wall-clock
@test "daniel_zone with seconds builds no team: a missing or a stale binary gives UTC with the fallback set" {
  local code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code/crates/team-cli/src"
  copy_bin "$code/bin"
  echo 'fn main() {}' >"$code/crates/team-cli/src/main.rs"
  echo '[workspace]' >"$code/Cargo.toml"
  stub_command cargo
  unset TEAM_CLI
  zone_is '{"zone": "Asia/Taipei"}'
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; daniel_zone 1; echo "fallback=$DANIEL_ZONE_FALLBACK"' _ "$code"
  assert_equal "$status $output" "0 UTC
fallback=1"
  mkdir -p "$code/target/release"
  printf '#!/bin/sh\necho Asia/Taipei\n' >"$code/target/release/team"
  chmod +x "$code/target/release/team"
  touch -d '1 hour ago' "$code/target/release/team"
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh"; daniel_zone 1; echo "fallback=$DANIEL_ZONE_FALLBACK"' _ "$code"
  assert_equal "$status $output" "0 UTC
fallback=1"
  assert_equal "$(stub_calls cargo)" ""
}

@test "daniel_zone with seconds runs team zone --name bounded to 2 seconds, and a team that does not answer in time gives UTC with the fallback set, without being waited for" {
  fake_team 'echo Asia/Taipei'
  stub_command timeout
  stub_script timeout <<'SH'
exit 124
SH
  in_script 'daniel_zone 1; echo "fallback=$DANIEL_ZONE_FALLBACK"'
  assert_equal "$status $output" "0 UTC
fallback=1"
  assert_equal "$(stub_calls timeout)" "[\"2\",\"$TEAM_CLI\",\"zone\",\"--name\"]"
  [[ ! -e $calls ]]
}

@test "daniel_zone with seconds gives the zone of a team that answers in time" {
  fake_team 'echo Asia/Taipei'
  in_script 'daniel_zone 1; echo "fallback=${DANIEL_ZONE_FALLBACK:-}"'
  assert_equal "$status $output" "0 Asia/Taipei
fallback="
}
