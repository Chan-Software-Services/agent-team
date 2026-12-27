#!/usr/bin/env bats
# team-doctor: the zone line, this machine's zone against Daniel's zone and the zone the team home
# intends for this machine, as `team zone --json` reads them (zone.json, else assistant/digest.json,
# else UTC), on the machine tests/helpers/doctor.bash builds. The machine's own zone is a stubbed
# timedatectl on Linux and a link at /etc/localtime under TEAM_SYSTEM_ROOT on macOS.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  only_checks 216-zone.sh
  rm -f "$TEAM_HOME/zone.json"
  machine_zone Asia/Taipei
}

# zone_json <json>: the team home's zone.json.
zone_json() {
  printf '%s\n' "$1" >"$TEAM_HOME/zone.json"
}

# bridge_zone <zone>: no zone.json, and the zone in the digest's schedule, as before zone.json.
bridge_zone() {
  mkdir -p "$TEAM_HOME/assistant"
  printf '{"zone": "%s", "times": ["06:00"]}\n' "$1" >"$TEAM_HOME/assistant/digest.json"
}

# an_old_team: a team with no zone command, as TEAM_CLI.
an_old_team() {
  local stub
  stub=$(shared old-team <<'EOF'
#!/usr/bin/env bash
echo "error: unrecognized subcommand 'zone'" >&2
exit 2
EOF
  )
  export TEAM_CLI=$stub
}

# The zone line of a run, failing as the zone.json rule or an old team does.
zone_failure() {
  run_bin -1 team-doctor
  assert_equal "$(line_of zone)" "FAIL zone: $1; fix: fix what team zone names (sops/zone.md), then run team-doctor again"
}

linux_fix='sudo timedatectl set-timezone Asia/Taipei'
mac_fix='sudo systemsetup -settimezone Asia/Taipei'
intended='{"zone": "Europe/London", "machines": {"home-pc": "Asia/Taipei"}}'

@test "a machine whose zone is the one zone.json intends for it passes, naming its zone and Daniel's, and changes nothing" {
  zone_json "$intended"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "PASS zone: this machine's zone is Asia/Taipei, as intended; Daniel's zone is Europe/London"
  assert_equal "$(stub_calls timedatectl)" '["show","-p","Timezone","--value"]'
  assert_equal "$(cat "$TEAM_HOME/zone.json")" "$intended"
}

@test "on macOS the machine's zone is the target of /etc/localtime after its zoneinfo/ part" {
  on_macos
  zone_json "$intended"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "PASS zone: this machine's zone is Asia/Taipei, as intended; Daniel's zone is Europe/London"
  assert_equal "$(stub_calls timedatectl)" ""
  rm "$TEAM_SYSTEM_ROOT/etc/localtime"
  ln -s /usr/share/zoneinfo/America/New_York "$TEAM_SYSTEM_ROOT/etc/localtime"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: this machine's zone is America/New_York, but zone.json intends Asia/Taipei for home-pc; fix: $mac_fix"
}

@test "a machine zone that differs from the intended one warns, naming both, with the Linux fix" {
  machine_zone America/New_York
  zone_json "$intended"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: this machine's zone is America/New_York, but zone.json intends Asia/Taipei for home-pc; fix: $linux_fix"
}

@test "a zone.json that names no zone for this machine warns with the --machine fix" {
  local line="WARN zone: zone.json names no zone for this machine (home-pc), whose zone is Asia/Taipei; fix: team zone set Asia/Taipei --machine home-pc"
  zone_json '{"zone": "Europe/London", "machines": {"other-pc": "Asia/Tokyo"}}'
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "$line"
  zone_json '{"zone": "Europe/London"}'
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "$line"
}

@test "with no zone.json and the bridge's zone read, the one fix is team zone set of that zone, never --machine" {
  local line="WARN zone: Daniel's zone is still read from assistant/digest.json (Asia/Taipei), not zone.json; fix: team zone set Asia/Taipei"
  bridge_zone Asia/Taipei
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "$line"
  # A machine zone of another name is no different: there is still no zone.json to name machines in.
  machine_zone America/New_York
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "$line"
}

@test "with no zone.json and no zone in the digest, the zone is not set and the one fix is team zone set, never --machine" {
  local line="WARN zone: Daniel's zone is not set, so every time shows UTC; fix: team zone set <Daniel's zone>"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "$line"
  mkdir -p "$TEAM_HOME/assistant"
  printf '{"times": ["06:00"]}\n' >"$TEAM_HOME/assistant/digest.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "$line"
}

@test "a machine zone that cannot be read warns naming what failed" {
  local fix="check that timedatectl show -p Timezone answers, then run team-doctor again"
  zone_json "$intended"
  stub_script timedatectl <<'EOF'
echo "Failed to connect to system scope bus via local transport: Host is down" >&2
exit 1
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: cannot read this machine's zone: Failed to connect to system scope bus via local transport: Host is down; fix: $fix"
  stub_script timedatectl <<'EOF'
exit 1
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: cannot read this machine's zone: timedatectl failed and said nothing; fix: $fix"
  stub_script timedatectl <<'EOF'
echo
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: cannot read this machine's zone: timedatectl printed no zone; fix: $fix"
}

@test "on macOS an /etc/localtime that is missing, no link, or links outside zoneinfo/ warns" {
  local fix="check that /etc/localtime is a link into a zoneinfo/ directory, then run team-doctor again"
  on_macos
  zone_json "$intended"
  rm "$TEAM_SYSTEM_ROOT/etc/localtime"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: cannot read this machine's zone: /etc/localtime is missing; fix: $fix"
  echo data >"$TEAM_SYSTEM_ROOT/etc/localtime"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: cannot read this machine's zone: /etc/localtime is no link; fix: $fix"
  rm "$TEAM_SYSTEM_ROOT/etc/localtime"
  ln -s /etc/elsewhere "$TEAM_SYSTEM_ROOT/etc/localtime"
  run_bin -0 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: cannot read this machine's zone: /etc/localtime links to /etc/elsewhere, not into a zoneinfo/ directory; fix: $fix"
}

@test "a zone.json that breaks a rule fails, naming team zone's line" {
  echo 'not json' >"$TEAM_HOME/zone.json"
  zone_failure "team zone: zone.json: file: not JSON: expected ident at line 1 column 2"
  zone_json '{"zone": "Mars/Olympus"}'
  zone_failure 'team zone: zone.json: zone: "Mars/Olympus" is not an IANA zone name (letters, digits, _, -, + and / only, one the zone database knows, in the database'\''s own spelling, as Asia/Taipei)'
  zone_json '{"machines": {}}'
  zone_failure "team zone: zone.json: zone: missing, Daniel's zone is one IANA name"
}

@test "an assistant/digest.json whose zone breaks the rule fails with no zone.json" {
  bridge_zone 'Mars/Olympus'
  zone_failure 'team zone: assistant/digest.json: zone: "Mars/Olympus" is not an IANA zone name (letters, digits, _, -, + and / only, one the zone database knows, in the database'\''s own spelling, as Asia/Taipei)'
}

@test "an old team with no zone command fails naming its failure" {
  zone_json "$intended"
  an_old_team
  zone_failure "team zone: error: unrecognized subcommand 'zone'"
}

@test "a machine with no team name cannot say its intended zone, and an OS the os check fails leaves no zone line" {
  zone_json "$intended"
  rm "$HOME/.config/agent-team/machine"
  run_bin -1 team-doctor
  assert_equal "$(line_of zone)" "WARN zone: this machine has no team name, so the zone zone.json intends for it cannot be read; fix: give it one as the machine line says, then run team-doctor again"
  printf '%s\n' 'PRETTY_NAME="Debian GNU/Linux"' 'ID=debian' >"$TEAM_OS_RELEASE"
  echo home-pc >"$HOME/.config/agent-team/machine"
  run_bin -1 team-doctor
  assert_equal "$(checks)" $'os\nmachine'
}
