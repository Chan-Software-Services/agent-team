#!/usr/bin/env bats
# teamd's production checks, a round of which team uptime run asks for (the heartbeat runs one at
# each mark on the lease holder). home-pc holds the lease (its local record, as team lease leaves
# it); the checks fetch a stub production on the loopback (tests/helpers/http-check.py) with the
# machine's own curl, the known-good fetch of https://github.com/ is the stub curl's, and the posts
# go through the test's door to the stub Discord. teamd keeps its counts in memory, so a test that
# dates the ledger's outage (date_ledger) restarts teamd and starts the count again.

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

# The <n>th post's message id, from 1: post_id <n>
post_id() {
  door_alert_ids | sed -n "$1p"
}

# How many posts #coordinator holds.
post_count() {
  door_alert_ids | wc -l
}

# jq <filter> on the open outage of the check <key> ("<project>/<name>") as the status shows it,
# {since, posted, reminded, message, back}, or null for none: outage <key> [<filter>]
outage() {
  uptime_status ".checks[] | select(\"\\(.project)/\\(.name)\" == \"$1\") | .alert | ${2:-tojson}"
}

# The keys of the outages standing in the notice list, one compact JSON array.
standing() {
  "$REPO_ROOT/bin/team" notice list --json | jq -c '[.notices[] | select(.source == "uptime") | .key]'
}

# The outage in the ledger dated <minutes> ago, its start with it, in a teamd started afresh:
# date_outage <minutes>
date_outage() {
  teamd_test_stop
  date_ledger "$1" 'if .source == "uptime" then .since = $at else . end'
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

# Daniel's zone: the times in a post and in the status are their wall time, read at each text with
# no restart of teamd, and " UTC" follows each when zone.json is bad.
@test "a post's and the status's times are the wall time in Daniel's zone, read afresh, and the UTC time with UTC after it when zone.json is bad" {
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  api_check 503 'Service Unavailable'
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  local since far
  since=$(uptime_status '.checks[0].since')
  far=$(TZ=Pacific/Kiritimati date -d "$since" +%H:%M)
  [[ $far != "$(clock "$since")" ]]
  assert_equal "$(uptime_posts)" "Production down: conventioner api (<$base/api>) since $far, 2 checks in a row from home-pc: HTTP 503."
  assert_contains "$(uptime_status .line)" "conventioner api down since $far: HTTP 503"
  run_bin -0 team uptime
  assert_contains "$output" "conventioner/api down since $far: HTTP 503, checked $(TZ=Pacific/Kiritimati date -d "$(uptime_status .written)" +%H:%M) ($base/api)"
  # A zone changed with teamd running reaches the next text, and a bad zone.json is UTC, marked.
  printf '{"zone": "Asia/Kolkata"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team uptime
  assert_contains "$output" "conventioner/api down since $(TZ=Asia/Kolkata date -d "$since" +%H:%M): HTTP 503"
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team uptime
  assert_contains "$output" "conventioner/api down since $(TZ=UTC date -d "$since" +%H:%M) UTC: HTTP 503, checked $(TZ=UTC date -d "$(uptime_status .written)" +%H:%M) UTC ($base/api)"
  assert_contains "$(uptime_status .line)" "conventioner api down since $(TZ=UTC date -d "$since" +%H:%M) UTC: HTTP 503"
}

@test "a post the content scan refuses goes out as a fixed line, its text in the local withheld log alone" {
  # The reason a failure gives names the check's expect, here one of the owner's details.
  jq -n '{schema: "team-owner-details/1", details: [{id: "name", kind: "text", value: "Zed Quill"}]}' \
    >"$HOME/.config/agent-team/owner-details.json"
  uptime_check conventioner api "$base/api" 'Zed Quill'
  uptime_answer api 200 'nothing of note'
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  local id withheld=$HOME/.local/state/agent-team/withheld-alerts.log
  id=$(door_alert_ids)
  assert_equal "$(uptime_posts)" "Production alert: its detail was withheld by the content scan (refused at owner:name); see ~/.local/state/agent-team/withheld-alerts.log"
  assert_equal "$(sed '1d' <<<"$output")" "withheld a post's text from #coordinator (refused at owner:name); the full text is in ~/.local/state/agent-team/withheld-alerts.log
posted to #coordinator (message $id): down: conventioner/api"
  # The outage stands posted, so it is not posted again.
  assert_equal "$(outage conventioner/api .message)" "$id"
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 1
  # The text reaches neither Discord nor curl, and is in the withheld log, readable by its owner
  # alone.
  run ! grep -qF 'Zed Quill' "$DISCORD_STUB_DIR/calls.jsonl" "$STUB_CALLS/curl.log"
  grep -qF "Production down: conventioner api (<$base/api>)" "$withheld"
  grep -qF 'Zed Quill' "$withheld"
  assert_equal "$(stat -c %a "$withheld")" 600
}

@test "a third failure posts nothing more" {
  api_check 503 'Service Unavailable'
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  assert_equal "$output" "conventioner/api: failed: HTTP 503 (3 in a row, since $(uptime_status '.checks[0].since'))"
  assert_equal "$(post_count)" 1
}

@test "a check that answers again posts one Production back with how long it was down, and closes the alert" {
  api_check 503 'Service Unavailable'
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  # The outage began 75 minutes ago.
  date_outage 75
  uptime_answer api 200 '{"status":"ok"}'
  local since before after back
  since=$(jq -r 'select(.source == "uptime") | .since' "$TEAM_HOME/ledger.jsonl")
  before=$(date -u +%FT%TZ)
  run_bin -0 team uptime run
  after=$(date -u +%FT%TZ)
  assert_equal "$output" "posted to #coordinator (message $(post_id 2)): back: conventioner/api"
  back=$(uptime_posts | sed -n 2p)
  [[ $back == "Production back: conventioner api (<$base/api>) answers again at $(clock "$before"), down since $(clock "$since") (1 hour 15 minutes)." ||
    $back == "Production back: conventioner api (<$base/api>) answers again at $(clock "$after"), down since $(clock "$since") (1 hour 15 minutes)." ]] ||
    { echo "the back post: $back" >&2; return 1; }
  assert_equal "$(uptime_status '.checks[0] | [.state, .failures, .since, .alert] | @json')" '["up",0,null,null]'
  assert_equal "$(standing)" '[]'
  run_bin -0 team uptime run
  assert_equal "$output" ""
  assert_equal "$(post_count)" 2
}

@test "two checks failing in the same rounds arrive as one message, a line each in registry order" {
  # agent-team's check is written first, but conventioner comes first in the registry.
  uptime_check agent-team site "$base/site" 'agent-team'
  api_check 500 ''
  uptime_answer site 502 ''
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  local api site
  api=$(uptime_status '.checks[0].since')
  site=$(uptime_status '.checks[1].since')
  assert_equal "$output" "conventioner/api: failed: HTTP 500 (2 in a row, since $api)
agent-team/site: failed: HTTP 502 (2 in a row, since $site)
posted to #coordinator (message $(door_alert_ids)): down: conventioner/api, agent-team/site"
  assert_equal "$(uptime_posts)" "Production down: conventioner api (<$base/api>) since $(clock "$api"), 2 checks in a row from home-pc: HTTP 500.
Production down: agent-team site (<$base/site>) since $(clock "$site"), 2 checks in a row from home-pc: HTTP 502."
}

@test "a failure's reason names the status, the text its answer lacks, or the time it gave no answer in" {
  api_check 503 ''
  uptime_check conventioner front-end "$base/front-end" '<div id="app">'
  uptime_answer front-end 200 '<html>Maintenance</html>'
  uptime_check conventioner slow "$base/slow" ok
  uptime_hang slow
  run_bin -0 team uptime run
  assert_equal "$(sed -E 's/ \(1 in a row, since [^)]*\)$//' <<<"$output")" 'conventioner/api: failed: HTTP 503
conventioner/front-end: failed: HTTP 200, but its answer lacks `<div id="app">`
conventioner/slow: failed: no answer in 10 s'
}

@test "a failure the machine could not reach names curl's own reason" {
  uptime_check conventioner api "http://127.0.0.1:9/api" ok
  run_bin -0 team uptime run
  [[ $output =~ ^conventioner/api:\ failed:\ (Failed\ to\ connect|Couldn\'t\ connect)[^\(]*\ \(1\ in\ a\ row ]] ||
    { echo "output: $output" >&2; return 1; }
}

@test "a restart mid-outage posts no second down, and the back post still comes" {
  api_check 503 ''
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  teamd_test_stop
  run_bin -0 team uptime run
  assert_contains "$output" "conventioner/api: failed: HTTP 503 (1 in a row, since "
  assert_equal "$(post_count)" 1
  uptime_answer api 200 '{"status":"ok"}'
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 2
  uptime_posts | sed -n 2p | grep -q '^Production back: conventioner api '
}

@test "a posted outage stays down in status after a restart resets its streak, down since the outage began" {
  api_check 503 ''
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  date_outage 20
  run_bin -0 team uptime run
  local old down
  old=$(outage conventioner/api .since)
  down=$(clock "$old")
  jq -ne --arg old "$old" '$old | fromdateiso8601 < now - 1190'
  assert_equal "$(uptime_status '.checks[0] | [.failures, .state] | @json')" '[1,"down"]'
  [[ $(uptime_status .line) == "Production: conventioner api down since $down: HTTP 503, last checked "* ]]
  run_bin -0 team uptime
  [[ $output == "conventioner/api down since $down: HTTP 503, checked "* ]]
}

@test "a check is a plain GET, curl reading no curlrc, with only Host, its user agent and Accept" {
  api_check 200 '{"status":"ok"}'
  # A curlrc that would add a header, a cookie and a credential, which -q keeps out.
  printf 'header = "X-Extra: 1"\ncookie = "session=1"\nuser = "user:not-a-real-password"\nlocation\n' >"$HOME/.curlrc"
  run_bin -0 team uptime run
  assert_equal "$(uptime_requests | jq -c '[.method, .path, (.headers | keys)]')" '["GET","/api",["Accept","Host","User-Agent"]]'
  assert_equal "$(uptime_requests | jq -r '.headers["User-Agent"]')" agent-team-uptime/1
  assert_equal "$(stub_calls curl | jq -c 'index("--output") as $i | .[$i + 1] = "<file>"')" \
    "$(jq -nc --arg url "$base/api" '["-q", "--silent", "--show-error", "--proto", "=http,https", "--connect-timeout", "5",
      "--max-time", "10", "--max-filesize", "1048576", "--user-agent", "agent-team-uptime/1", "--output", "<file>",
      "--write-out", "%{http_code}", $url]')"
}

@test "a machine that does not hold the lease, cannot read who does, or is fenced, checks nothing" {
  api_check 200 '{"status":"ok"}'
  rm "$HOME/.local/state/agent-team/lease.json"
  run_bin --separate-stderr -1 team uptime run
  assert_equal "$stderr" "home-pc does not hold the lease: a machine that does not hold it checks no production; the holder's teamd checks it."
  uptime_holder laptop
  echo home-pc >"$HOME/.config/agent-team/machine"
  run_bin --separate-stderr -1 team uptime run
  assert_contains "$stderr" "checks no production; the holder's teamd checks it."
  uptime_holder home-pc
  mv "$HOME/.local/state/agent-team/probe.json" "$BATS_TEST_TMPDIR/probe.json"
  TEAMD_TEST_PROBE=none run_bin --separate-stderr -1 team uptime run
  assert_contains "$stderr" "home-pc cannot tell whether it still holds the lease ("
  mv "$BATS_TEST_TMPDIR/probe.json" "$HOME/.local/state/agent-team/probe.json"
  echo '{"since": "2026-11-10T10:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin --separate-stderr -1 team uptime run
  assert_equal "$stderr" "home-pc is fenced since 2026-11-10T10:00:00Z (holder seen laptop, epoch 2): a fenced machine checks no production; the holder's teamd checks it."
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(uptime_posts)" ""
}

@test "a worker session runs no round" {
  api_check 200 '{"status":"ok"}'
  jq -cn '{ts: "2026-10-01T10:00:06Z", task: "T7", event: "launch", role: "builder", session: "c0000007", worktree: "/w/7", toolkits: []}' \
    >>"$TEAM_HOME/ledger.jsonl"
  AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run -1 --separate-stderr as_launch c0000007 "$REPO_ROOT/bin/team" uptime run
  assert_equal "$stderr" "a builder session checks no production: that is the coordinator's; send it your message"
  assert_equal "$(stub_calls curl)" ""
}

@test "a round while another is checking skips" {
  api_check 200 '{"status":"ok"}'
  touch "$STUB_FIXTURES/curl-held"
  "$REPO_ROOT/bin/team" uptime run >"$BATS_TEST_TMPDIR/first" 2>&1 3>&- &
  local first=$! tick
  for ((tick = 0; tick < 200; tick++)); do
    [[ -z $(stub_calls curl) ]] || break
    pause 0.05
  done
  run_bin -0 team uptime run
  rm "$STUB_FIXTURES/curl-held"
  assert_equal "$output" "another uptime round is checking; skipped"
  wait "$first"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/first")" ""
  assert_equal "$(stub_calls curl | wc -l)" 1
}

@test "with every check up the known-good site is not fetched" {
  api_check 200 '{"status":"ok"}'
  run_bin -0 team uptime run
  assert_equal "$(stub_calls curl | jq -r '.[-1]')" "$base/api"
}

@test "a failure is counted when the known-good site answers, whatever its status" {
  api_check 503 ''
  uptime_known_good 500
  run_bin -0 team uptime run
  assert_equal "$(stub_calls curl | jq -r '.[-1]')" "$base/api
https://github.com/"
  assert_equal "$(uptime_status '.checks[0] | [.state, .failures, .reason] | @json')" '["failing",1,"HTTP 503"]'
}

@test "with the known-good site unreachable a failure is not counted, nothing is posted, and the round fails" {
  api_check 503 ''
  run_bin -0 team uptime run
  local since written why='Failed to connect to github.com port 443: Connection refused'
  since=$(uptime_status '.checks[0].since')
  written=$(uptime_status .written)
  uptime_known_good unreachable
  # The status dates its times to the second.
  pause 1.1
  for _ in 1 2; do
    run_bin --separate-stderr -1 team uptime run
    assert_equal "$output" "cannot reach the internet: https://github.com/: $why; 1 failing check(s) not counted"
    assert_equal "$stderr" "team uptime: this machine cannot reach the internet (https://github.com/: $why), so 1 failing check(s) were not counted"
  done
  assert_equal "$(uptime_posts)" ""
  assert_equal "$(uptime_status '.checks[0] | [.failures, .since, .alert] | @json')" \
    "$(jq -nc --arg since "$since" '[1, $since, null]')"
  [[ $(uptime_status .written) > $written ]]
}

@test "the known-good site is GitHub's, named in the help" {
  run_bin -0 team uptime run --help=full
  assert_contains "$output" "https://github.com/"
}

@test "a check down 4 hours after its post is reminded once, and not before" {
  api_check 503 'Service Unavailable'
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  date_outage 235
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 1
  date_outage 240
  run_bin -0 team uptime run
  local old
  old=$(outage conventioner/api .since)
  assert_equal "$(sed -n 2p <<<"$output")" "posted to #coordinator (message $(post_id 2)): still down: conventioner/api"
  assert_equal "$(uptime_posts | sed -n 2p)" "Production still down: conventioner api (<$base/api>) since $(clock "$old"), 4 hours: HTTP 503."
  outage conventioner/api '.reminded | fromdateiso8601 > now - 60' | grep -qx true
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 2
}

@test "a down post Discord refused keeps the alert unposted, fails the round, and is made at the next round" {
  api_check 503 ''
  run_bin -0 team uptime run
  door_refuses POST
  run_bin --separate-stderr -1 team uptime run
  [[ $stderr =~ ^team\ uptime:\ the\ post\ to\ #coordinator\ failed\ \(.*503.*\)\;\ it\ is\ tried\ again\ next\ run$ ]] ||
    { echo "stderr: $stderr" >&2; return 1; }
  assert_equal "$(uptime_posts)" ""
  assert_equal "$(outage conventioner/api '[.since != null, .posted, .message] | @json')" '[true,null,null]'
  door_answers
  run_bin -0 team uptime run
  assert_equal "$(sed -n 2p <<<"$output")" "posted to #coordinator (message $(door_alert_ids)): down: conventioner/api"
  uptime_posts | grep -q '^Production down: conventioner api .* 3 checks in a row from home-pc: HTTP 503\.$'
  assert_equal "$(outage conventioner/api .message)" "$(door_alert_ids)"
}

@test "a back post Discord refused is made at the next round" {
  api_check 503 ''
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  uptime_answer api 200 '{"status":"ok"}'
  door_refuses POST
  run_bin --separate-stderr -1 team uptime run
  assert_equal "$(post_count)" 1
  assert_equal "$(standing)" '["conventioner/api"]'
  door_answers
  run_bin -0 team uptime run
  assert_equal "$output" "posted to #coordinator (message $(post_id 2)): back: conventioner/api"
  uptime_posts | sed -n 2p | grep -q '^Production back: conventioner api .* answers again at '
  assert_equal "$(standing)" '[]'
}

@test "a check that fails again before its back post went through stays the same outage and posts no new down" {
  api_check 503 ''
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  local alert
  alert=$(outage conventioner/api '{since, posted, message} | @json')
  uptime_answer api 200 '{"status":"ok"}'
  door_refuses POST
  run_bin -1 team uptime run
  door_answers
  uptime_answer api 503 ''
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 1
  assert_equal "$(outage conventioner/api '{since, posted, message} | @json')" "$alert"
  assert_equal "$(outage conventioner/api .back)" null
  uptime_answer api 200 '{"status":"ok"}'
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 2
  uptime_posts | sed -n 2p | grep -q '^Production back: conventioner api '
}

@test "a check that answers again before its down post ever went through is closed with no post" {
  api_check 503 ''
  run_bin -0 team uptime run
  door_refuses POST
  run_bin -1 team uptime run
  door_answers
  uptime_answer api 200 '{"status":"ok"}'
  run_bin -0 team uptime run
  assert_equal "$output" "conventioner/api: answered again before its outage post went through; closed"
  assert_equal "$(uptime_posts)" ""
  assert_equal "$(standing)" '[]'
}

@test "a check removed from the registry, or given a new URL, is dropped and its outage closed without a post" {
  api_check 503 ''
  uptime_check conventioner front-end "$base/front-end" '<div id="app">'
  uptime_answer front-end 502 ''
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 1
  # The API check moves to a new URL that answers, and the front end is no longer checked.
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  uptime_check conventioner api "$base/api-v2" '"status":"ok"'
  uptime_answer api-v2 200 '{"status":"ok"}'
  run_bin -0 team uptime run
  assert_equal "$output" "conventioner/api: no longer checked as it was; its open outage is closed without a post
conventioner/front-end: no longer checked as it was; its open outage is closed without a post"
  assert_equal "$(post_count)" 1
  assert_equal "$(uptime_status '[.checks[] | [.name, .url, .state, .failures]] | @json')" \
    "$(jq -nc --arg url "$base/api-v2" '[["api", $url, "up", 0]]')"
  assert_equal "$(standing)" '[]'
}

@test "a check whose expect changed starts fresh" {
  api_check 503 ''
  run_bin -0 team uptime run
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  uptime_check conventioner api "$base/api" '"ok":true'
  # Counted for the old expect, so not checked yet for the new one.
  assert_equal "$(uptime_status '.checks[0] | [.state, .checked, .failures] | @json')" '["unchecked",null,0]'
  run_bin -0 team uptime run
  assert_equal "$(uptime_status '.checks[0] | [.expect, .failures] | @json')" '["\"ok\":true",1]'
  assert_equal "$(uptime_posts)" ""
}

@test "an outage posted in an earlier holding of the lease is closed with no back post, and a check still down is posted down afresh" {
  api_check 503 ''
  uptime_check conventioner front-end "$base/front-end" '<div id="app">'
  uptime_answer front-end 502 ''
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 1
  # A third check's down post is refused: its outage opened, never posted.
  uptime_check conventioner admin "$base/admin" 'admin'
  uptime_answer admin 500 ''
  run_bin -0 team uptime run
  door_refuses POST
  run_bin -1 team uptime run
  door_answers
  assert_equal "$(outage conventioner/admin .posted)" null
  # The lease went to another machine and came back to this one: a new holding.
  make_machine laptop
  steal_lease laptop home-pc
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease release
  run -0 "$REPO_ROOT/bin/team" lease take
  uptime_answer api 200 '{"status":"ok"}'
  run_bin -0 team uptime run
  local front admin
  front=$(uptime_status '.checks[] | select(.name == "front-end") | .since')
  admin=$(uptime_status '.checks[] | select(.name == "admin") | .since')
  assert_equal "$output" "conventioner/front-end: failed: HTTP 502 (5 in a row, since $front)
conventioner/admin: failed: HTTP 500 (3 in a row, since $admin)
conventioner/api: its outage was posted in an earlier holding of the lease; closed without a post
conventioner/front-end: its outage was posted in an earlier holding of the lease; closed without a post
conventioner/admin: its outage was opened in an earlier holding of the lease and never posted; closed
posted to #coordinator (message $(post_id 2)): down: conventioner/front-end, conventioner/admin"
  assert_equal "$(uptime_posts | sed -n '3,$p')" "Production down: conventioner front-end (<$base/front-end>) since $(clock "$front"), 5 checks in a row from home-pc: HTTP 502.
Production down: conventioner admin (<$base/admin>) since $(clock "$admin"), 3 checks in a row from home-pc: HTTP 500."
  assert_equal "$(outage conventioner/api)" null
  assert_equal "$(outage conventioner/front-end '[.since, .message] | @json')" \
    "$(jq -nc --arg since "$front" --arg id "$(post_id 2)" '[$since, $id]')"
  run_bin -0 team uptime run
  assert_equal "$(post_count)" 2
}

@test "an uptime.json team-uptime left is neither read nor changed" {
  api_check 503 ''
  local old=$HOME/.local/state/agent-team/uptime.json before
  jq -n --arg url "$base/api" --arg at "$(date -u +%FT%TZ)" '
    {schema: "team-uptime/1", written: $at,
     checks: {"conventioner/api": {project: "conventioner", name: "api", url: $url, expect: "\"status\":\"ok\"",
       checked: $at, ok: false, reason: "HTTP 503", failures: 3, since: $at}}}' >"$old"
  before=$(cat "$old")
  assert_equal "$(uptime_status '.checks[0].state')" unchecked
  run_bin -0 team uptime run
  assert_contains "$output" "(1 in a row, since "
  assert_equal "$(uptime_posts)" ""
  assert_equal "$(cat "$old")" "$before"
}

@test "a post is cut to Discord's 2000 characters, and each reason to 200" {
  local long n
  long=$(printf 'x%.0s' $(seq 1 200))
  for n in 1 2 3 4 5 6 7 8; do
    uptime_check conventioner "check-$n" "$base/check-$n" "$long"
    uptime_answer "check-$n" 200 'nothing it expects'
  done
  run_bin -0 team uptime run
  run_bin -0 team uptime run
  local content
  assert_equal "$(post_count)" 1
  content=$(uptime_posts)
  assert_equal "${#content}" 2000
  [[ $content == *... ]]
  assert_equal "$(uptime_status '[.checks[].reason | length] | unique | @json')" '[200]'
  uptime_status '.checks[0].reason' | grep -q '^HTTP 200, but its answer lacks `x*\.\.\.$'
}

@test "status gives a check per registry entry in registry order, up, failing, down or not checked, holder or not" {
  # agent-team's checks are written first, but conventioner comes first in the registry.
  uptime_check agent-team site "$base/site" 'agent-team'
  uptime_answer site 200 'agent-team'
  api_check 503 'Service Unavailable'
  uptime_check conventioner front-end "$base/front-end" '<div id="app">'
  uptime_answer front-end 200 '<div id="app"></div>'
  run_bin -0 team uptime run
  uptime_answer site 502 ''
  run_bin -0 team uptime run
  uptime_check agent-team docs "$base/docs" 'docs'
  local calls down failing checked
  calls=$(stub_calls curl | wc -l)
  rm "$HOME/.local/state/agent-team/lease.json"
  run_bin -0 team uptime --json
  local status=$output
  assert_equal "$(jq -c keys_unsorted <<<"$status")" '["schema","written","line","checks"]'
  assert_equal "$(jq -c '[.checks[] | "\(.project)/\(.name) \(.state)"]' <<<"$status")" \
    '["conventioner/api down","conventioner/front-end up","agent-team/site failing","agent-team/docs unchecked"]'
  assert_equal "$(jq -c '.checks[0] | keys_unsorted' <<<"$status")" \
    '["project","name","url","expect","state","checked","since","failures","reason","alert"]'
  assert_equal "$(jq -c '.checks[0].alert | keys_unsorted' <<<"$status")" '["since","posted","reminded","message","back"]'
  assert_equal "$(jq -c '.checks[2] | [.failures, .reason, .alert]' <<<"$status")" '[1,"HTTP 502",null]'
  assert_equal "$(jq -c '.checks[3] | [.url, .checked, .since, .failures, .reason, .alert]' <<<"$status")" \
    "$(jq -nc --arg url "$base/docs" '[$url, null, null, 0, null, null]')"
  down=$(clock "$(jq -r '.checks[0].alert.since' <<<"$status")")
  failing=$(clock "$(jq -r '.checks[2].since' <<<"$status")")
  checked=$(clock "$(jq -r .written <<<"$status")")
  assert_equal "$(jq -r .line <<<"$status")" \
    "Production: conventioner api down since $down: HTTP 503; agent-team site failed once: HTTP 502; agent-team docs not checked yet; 1 more up, last checked $checked"
  run_bin -0 team uptime
  assert_equal "$output" "conventioner/api down since $down: HTTP 503, checked $checked ($base/api)
conventioner/front-end up, checked $checked ($base/front-end)
agent-team/site failing since $failing: HTTP 502, checked $checked ($base/site)
agent-team/docs not checked yet ($base/docs)"
  # Read-only: no fetch and no post.
  assert_equal "$(stub_calls curl | wc -l)" "$calls"
  assert_equal "$(post_count)" 1
}

@test "status with no checks gives a null line and no checks, and its text form prints nothing" {
  run_bin -0 team uptime --json
  assert_equal "$(jq -c . <<<"$output")" '{"schema":"team-uptime/1","written":null,"line":null,"checks":[]}'
  run_bin -0 team uptime
  assert_equal "$output" ""
  assert_equal "$(stub_calls curl)" ""
}

@test "team uptime takes run or --json, and refuses anything else" {
  run_bin -0 team uptime --help
  assert_contains "$output" "team uptime run"
  local args
  for args in check 'run --json' '--json run' status --text '--json --json' json; do
    # shellcheck disable=SC2086 # each case's words are its arguments
    run_bin --separate-stderr -2 team uptime $args
  done
  assert_equal "$(stub_calls curl)" ""
}
