#!/usr/bin/env bats
# teamd's production checks, a round of which team uptime run asks for (the heartbeat runs one at
# each mark on the lease holder). home-pc holds the lease (its local record, as team lease leaves
# it); the checks fetch a stub production on the loopback (tests/helpers/http-check.py) with the
# machine's own curl, the known-good fetch of https://github.com/ is the stub curl's, and the posts
# go through the test's door to the stub Discord.

load helpers/common
load helpers/inbox
load helpers/uptime

setup() {
  sandbox
  hold_lease home-pc >/dev/null
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # The content scanner's values files for this registry, so a post gets past the scan.
  scan_values_empty
  stub_reply claude '[{"id": "c0ffee00", "name": "coordinator", "status": "idle"}]'
  uptime_curl
  discord_stub
  base=$(uptime_server)
}

teardown() {
  uptime_teardown
}

# A UTC time as the posts write it: this machine's local hours and minutes.
clock() {
  date -d "$1" +%H:%M
}

# Conventioner's API check on the stub, answering <status> with <body>.
api_check() {
  uptime_check conventioner api "$base/api" '"status":"ok"'
  uptime_answer api "$1" "$2"
}

@test "with no checks in the registry a round fetches nothing, posts nothing and prints nothing" {
  run_bin -0 team uptime run
  assert_equal "$output" ""
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(uptime_requests)" ""
}

@test "a check that is up prints nothing, posts nothing and shows up in the status" {
  api_check 200 '{"status":"ok","db":"up"}'
  run_bin -0 team uptime run
  assert_equal "$output" ""
  assert_equal "$(uptime_posts)" ""
  assert_equal "$(uptime_status .schema)" team-uptime/1
  assert_equal "$(uptime_status '.checks[0] | [.project, .name, .url, .expect, .state, .failures, .since, .reason, .alert] | @json')" \
    "$(jq -nc --arg url "$base/api" '["conventioner", "api", $url, "\"status\":\"ok\"", "up", 0, null, null, null]')"
  uptime_status '.checks[0].checked | fromdateiso8601 > now - 60' | grep -qx true
}

@test "a second failure posts one Production down, mentioning no one and with no preview, and opens the alert" {
  api_check 503 'Service Unavailable'
  run_bin -0 team uptime run
  local since
  since=$(uptime_status '.checks[0].since')
  assert_equal "$output" "conventioner/api: failed: HTTP 503 (1 in a row, since $since)"
  assert_equal "$(uptime_posts)" ""
  run_bin -0 team uptime run
  local id
  id=$(door_alert_ids)
  assert_equal "$output" "conventioner/api: failed: HTTP 503 (2 in a row, since $since)
posted to #coordinator (message $id): down: conventioner/api"
  assert_equal "$(uptime_posts)" "Production down: conventioner api (<$base/api>) since $(clock "$since"), 2 checks in a row from home-pc: HTTP 503."
  assert_equal "$(door_bodies POST | jq -c '[.allowed_mentions, .flags]')" '[{"parse":[]},4]'
  assert_equal "$(uptime_status '.checks[0] | [.state, .alert.since, .alert.message, .alert.reminded, .alert.back] | @json')" \
    "$(jq -nc --arg since "$since" --arg id "$id" '["down", $since, $id, null, null]')"
}
