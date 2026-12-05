#!/usr/bin/env bats
# team-timers' quota step: on the holder after the uptime step, team-quota status --json, each
# window past a threshold a notice of the quota source (bin/lib/notice.jq), kept in the notice
# record for the posted digest, never posted, and closed once its window resets. The heartbeat suite's setup:
# home-pc holds the lease on a bare origin, the stub claude lists the coordinator and the assistant,
# the service managers are fakes, and Discord is the inbox helper's fake, which keeps each alert's body. A
# reading is this machine's quota state file, as team-quota line writes it; its resets are in 2036,
# so it never rots, and a reset window is one whose resets_at has passed. Before the status, the step
# runs team-quota usage --if-due, which every test but those of a fake team-quota finds not due:
# setup writes a usage attempt record of just now (usage_read_now), so no test starts the
# sandbox's stub claude as a headless Claude Code.

load helpers/common
load helpers/inbox
load helpers/github-api

setup() {
  sandbox
  login_off_checkout
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # The content scanner's values files for this registry, so an alert gets past the scan.
  scan_values_empty
  stub_reply claude '[{"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]'
  hold_lease home-pc >/dev/null
  fake_service_managers
  stub_command uname
  stub_reply uname Linux
  state=$HOME/.local/state/agent-team
  log=$state/heartbeat.log
  inbox_discord alerts
  inbox_guild_kept
  # GitHub answers the github step's gh api rate_limit with an idle hour, and nothing else.
  github_heartbeat_stub
  # The posts' times are this machine's local time: a zone off UTC by a half hour shows it.
  export TZ=Asia/Kolkata
  usage_read_now
}

WEEK_RESETS=2036-11-17T09:00:00Z
HOUR_RESETS=2036-11-14T18:00:00Z

# Write this machine's reading: reading <week used> [<5-hour used> [<Fable's used>]], read now,
# the week resetting at $WEEK_RESETS (or $week_resets when set) and the 5-hour window at
# $HOUR_RESETS.
reading() {
  mkdir -p "$state"
  jq -cn --arg at "$(date -u +%FT%TZ)" --argjson week "$1" --argjson hour "${2:-10}" --arg fable "${3:-}" \
    --arg week_resets "${week_resets:-$WEEK_RESETS}" --arg hour_resets "$HOUR_RESETS" \
    '{at: $at, machine: "home-pc",
      windows: {five_hour: {used: $hour, resets_at: $hour_resets}, seven_day: {used: $week, resets_at: $week_resets}},
      models: (if $fable == "" then [] else [{name: "Fable", used: ($fable | tonumber), resets_at: $week_resets}] end)}' \
    >"$state/quota.json"
}

# The texts of the alerts the fake Discord was sent, one per line, in order.
alerts_posted() {
  local id
  [[ -f $STUB_FIXTURES/inbox/alerts ]] || return 0
  while read -r id; do jq -r .content "$STUB_FIXTURES/inbox/$id.json"; done <"$STUB_FIXTURES/inbox/alerts"
}

# A reset time as the posts show it: this machine's local day and time.
local_clock() {
  LC_ALL=C date -d "$1" '+%a %H:%M'
}

# The quota notices the record holds, their keys sorted.
quota_keys() {
  jq -c '[.notices[] | select(.source == "quota") | .key] | sort' "$state/notices.json"
}

# The texts of the quota notices the record holds, one per line, by key.
quota_texts() {
  jq -r '[.notices[] | select(.source == "quota")] | sort_by(.key) | .[].text' "$state/notices.json"
}

# Replace team-quota with the bash read from stdin, in a code checkout of the test's own, the real
# one kept beside it as team-quota.real. Each call first appends a line to $BATS_TEST_TMPDIR/quota-calls:
# "<arguments> | TEAM_HOME=<its TEAM_HOME> | stdin=<what its stdin is> | lock=<open or closed>", the
# last two read from /proc (empty where there is none). A usage call then runs
# $BATS_TEST_TMPDIR/usage, which fake_usage writes, or with none prints nothing and exits 0; every
# other call runs the bash read.
fake_quota() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  if [[ ! -d $CODE_CHECKOUT/bin ]]; then
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
    mv "$CODE_CHECKOUT/bin/team-quota" "$CODE_CHECKOUT/bin/team-quota.real"
  fi
  rm -f "$CODE_CHECKOUT/bin/team-quota"
  {
    cat <<'EOF'
#!/usr/bin/env bash
here=${0%/code/bin/team-quota}
stdin='' lock=''
if [[ -d /proc/$$/fd ]]; then
  stdin=$(readlink "/proc/$$/fd/0")
  lock=closed
  # ls may name a descriptor this shell closes while it is listed, the pipe's own among them: said
  # on stderr, that would be the first line the step reads as team-quota's reason.
  ! ls -l "/proc/$$/fd" 2>/dev/null | grep -q 'heartbeat[.]lock' || lock=open
fi
printf '%s | TEAM_HOME=%s | stdin=%s | lock=%s\n' "$*" "$TEAM_HOME" "$stdin" "$lock" >>"$here/quota-calls"
if [[ ${1:-} == usage ]]; then
  [[ ! -f $here/usage ]] || exec bash "$here/usage" "$@"
  exit 0
fi
EOF
    cat
  } >"$CODE_CHECKOUT/bin/team-quota"
  chmod +x "$CODE_CHECKOUT/bin/team-quota"
}

# The fake team-quota's usage: the bash read from stdin, run with usage's arguments.
fake_usage() {
  cat >"$BATS_TEST_TMPDIR/usage"
}

# The calls the fake team-quota had, their arguments only, one per line.
quota_calls() {
  [[ -f $BATS_TEST_TMPDIR/quota-calls ]] || return 0
  sed 's/ | TEAM_HOME=.*//' "$BATS_TEST_TMPDIR/quota-calls"
}

# The heartbeat log's quota lines, their times cut.
quota_log() {
  grep ' quota: ' "$log" | sed -E 's/^[0-9T:-]+Z //' || true
}

@test "notice.jq's table has the quota source for the digest, no end action, and its judging takes no action" {
  run -0 jq -cn -L "$REPO_ROOT/bin/lib" 'include "notice"; notice_sources.quota'
  assert_equal "$output" '{"post":"digest","retry_open":true,"end":null,"unposted_end":false,"retry_end":false}'
  # A new notice and one posted before the move, reminded or not, give no action.
  run -0 jq -cn -L "$REPO_ROOT/bin/lib" 'include "notice";
    notice_empty | .notices["quota/a"] = {source: "quota", key: "a", state: "posted", posted: "2026-01-01T00:00:00Z"}
    | notice_plan("quota"; [{key: "a"}, {key: "b", text: "B"}]; null; "2026-02-01T00:00:00Z"; 60)
    | {actions, opened, b: .record.notices["quota/b"] | {state, text}}'
  assert_equal "$output" '{"actions":[],"opened":["quota/b"],"b":{"state":"open","text":"B"}}'
}

@test "notice.jq's coordinator sources keep posting, and every source names where it goes" {
  run -0 jq -cn -L "$REPO_ROOT/bin/lib" 'include "notice"; notice_sources | map_values(.post)'
  assert_equal "$output" '{"health":"coordinator","offline":"coordinator","login-refused":"coordinator","uptime":"coordinator","quota":"digest","github":"digest","tmp":"digest"}'
  run -0 jq -cn -L "$REPO_ROOT/bin/lib" 'include "notice";
    notice_plan("health"; [{key: "k", text: "T"}]; null; "2026-02-01T00:00:00Z"; null) | [.actions[].do, .opened[]]'
  assert_equal "$output" '["post","health/k"]'
}

@test "with no reading the step keeps no notice, posts nothing, logs nothing and passes" {
  run_bin -0 team-timers run
  assert_equal "$(alerts_posted)" ""
  run grep ' quota: ' "$log"
  assert_equal "$status" 1
  assert_equal "$(jq -c '[.notices[] | select(.source == "quota")]' "$state/notices.json" 2>/dev/null || echo '[]')" '[]'
}

@test "the week past 70% is kept for the digest with its local reset time, never posted; the same or a higher reading below 90% keeps it as it is" {
  reading 72
  run_bin -0 team-timers run
  local text
  text="Claude usage: the week is at 72%, past 70%; it resets $(local_clock "$WEEK_RESETS")."
  assert_equal "$(alerts_posted)" ""
  assert_equal "$(quota_keys)" "[\"seven_day/70/$WEEK_RESETS\"]"
  assert_equal "$(quota_texts)" "$text"
  assert_equal "$(jq -r '.notices[] | select(.source == "quota") | "\(.state) \(.posted)"' "$state/notices.json")" "open null"
  assert_equal "$(quota_log)" "quota: seven_day/70/$WEEK_RESETS: kept for the digest"

  run_bin -0 team-timers run
  reading 85
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "$text"
  # Logged once, at its opening.
  assert_equal "$(quota_log | wc -l)" 1

  # A lease taken again is a new holding, which opens a crossing of the same window no more.
  run -0 "$REPO_ROOT/bin/team" lease release
  run -0 "$REPO_ROOT/bin/team" lease take
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "$text"
  assert_equal "$(alerts_posted)" ""
}

@test "crossing 90% replaces the week's 70% notice, and the 5-hour window and Fable's week at 90% each keep their own text" {
  reading 72
  run_bin -0 team-timers run
  reading 91 95 90
  run_bin -0 team-timers run
  local week hour
  week=$(local_clock "$WEEK_RESETS") hour=$(local_clock "$HOUR_RESETS")
  # The week's 70% notice, never posted, closes once its 90% one is wanted.
  assert_equal "$(quota_keys)" "[\"five_hour/90/$HOUR_RESETS\",\"model:Fable/90/$WEEK_RESETS\",\"seven_day/90/$WEEK_RESETS\"]"
  assert_equal "$(quota_texts)" "Claude usage: the 5-hour window is at 95%, past 90%; it resets $hour.
Claude usage: Fable's week is at 90%, past 90%; it resets $week.
Claude usage: the week is at 91%, past 90%; it resets $week."
  grep -E "quota: seven_day/70/$WEEK_RESETS: closed \(a higher threshold of its window was crossed\)$" "$log"

  run_bin -0 team-timers run
  assert_equal "$(alerts_posted)" ""
}

@test "a first reading already past 90% keeps the one crossing, not 70% as well" {
  reading 93
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "Claude usage: the week is at 93%, past 90%; it resets $(local_clock "$WEEK_RESETS")."
  assert_equal "$(alerts_posted)" ""
}

@test "a lower reading after a higher one in the same window changes nothing: a crossing kept stays until its window resets" {
  reading 91
  run_bin -0 team-timers run
  # A newer reading below 90%, as another machine whose clock runs behind can give.
  reading 89
  run_bin -0 team-timers run
  reading 91
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "Claude usage: the week is at 91%, past 90%; it resets $(local_clock "$WEEK_RESETS")."
  assert_equal "$(quota_keys)" "[\"seven_day/90/$WEEK_RESETS\"]"
  run grep ' quota: .*closed' "$log"
  assert_equal "$status" 1
  assert_equal "$(alerts_posted)" ""
}

@test "a kept crossing whose window reset with no higher one is closed as reset, not as passed by a higher one" {
  reading 72
  run_bin -0 team-timers run
  # Its reset comes, and the next week's reading is below 70%.
  sed -i "s/$WEEK_RESETS/2026-01-05T09:00:00Z/g" "$state/notices.json"
  week_resets=2036-11-24T09:00:00Z reading 60
  run_bin -0 team-timers run
  assert_equal "$(alerts_posted)" ""
  assert_equal "$(quota_keys)" "[]"
  grep -E "quota: seven_day/70/2026-01-05T09:00:00Z: closed \(its window reset\)$" "$log"
}

@test "a reading whose window has reset closes the old notice, and the new week is kept afresh" {
  reading 75
  run_bin -0 team-timers run
  # Its reset comes: the record's notice now names a time that has passed, as the reading does.
  sed -i "s/$WEEK_RESETS/2026-01-05T09:00:00Z/g" "$state/notices.json"
  week_resets=2026-01-05T09:00:00Z reading 75
  run_bin -0 team-timers run
  assert_equal "$(quota_keys)" "[]"
  grep -E "quota: seven_day/70/2026-01-05T09:00:00Z: closed \(its window reset\)$" "$log"
  assert_equal "$(cat "$STUB_FIXTURES/inbox/calls" 2>/dev/null | grep -c '^PATCH ' || true)" 0

  # The next week's crossing is a new key, so it is kept again.
  week_resets=2036-11-24T09:00:00Z reading 71
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "Claude usage: the week is at 71%, past 70%; it resets $(local_clock 2036-11-24T09:00:00Z)."
  assert_equal "$(alerts_posted)" ""
}

@test "a notice posted before the move to the digest is kept as it is, never reminded or posted again" {
  reading 72
  mkdir -p "$state"
  jq -n --arg key "seven_day/70/$WEEK_RESETS" '{schema: "team-notices/1", written: null, upgraded: ["health", "offline", "login-refused", "uptime"],
    notices: {("quota/" + $key): {source: "quota", key: $key, state: "posted", since: null, text: "old text", holding: null,
      opened: "2026-01-01T00:00:00Z", tried: null, posted: "2026-01-01T00:00:00Z", message: "1", reminded: null, ended: null, detail: null}}}' \
    >"$state/notices.json"
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "old text"
  assert_equal "$(alerts_posted)" ""
  assert_equal "$(quota_log)" ""
}

@test "a failing team-quota is the step failing, and 12 runs in a row raise step-quota in the health view" {
  fake_quota <<'EOF'
echo "team-quota: the team home cannot be read" >&2
exit 1
EOF
  run_bin -1 team-timers run
  grep -E "^[0-9T:-]+Z quota: failed: the team home cannot be read$" "$log"
  run_bin -1 team-timers health --json
  jq -e '.problems | map(select(.key == "step-quota")) | length == 1 and (.[0].text | test("^quota failing since .* \\(1 run\\): the team home cannot be read$")) and (.[0].alerting | not)' <<<"$output"

  jq '.steps.quota.runs = 10' "$state/health.json" >"$state/health.json.new"
  mv "$state/health.json.new" "$state/health.json"
  run_bin -1 team-timers run
  run_bin -1 team-timers run
  run_bin -1 team-timers health --json
  jq -e 'first(.problems[] | select(.key == "step-quota")) | .alerting and .sweep == "health" and (.text | contains("(12 runs)"))' <<<"$output"
  assert_contains "$(alerts_posted)" "The heartbeat's quota step has failed 12 runs in a row on home-pc"
}

@test "a team-quota that hangs is stopped after the step's limit, and one that prints no status fails the step" {
  fake_quota <<'EOF'
exec sleep 30
EOF
  TEAM_TIMERS_QUOTA_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -1 team-timers run
  grep -E "quota: failed: team-quota status timed out after 1 s$" "$log"

  fake_quota <<'EOF'
echo "not json"
EOF
  run_bin -1 team-timers run
  grep -E "quota: failed: team-quota status printed no team-quota/1 object$" "$log"
}

@test "the step reads the model windows with team-quota usage --if-due before the status, TEAM_HOME passed and stdin and the run's lock closed" {
  fake_quota <<'EOF'
exec "$0.real" "$@"
EOF
  run_bin -0 team-timers run
  # The capacity step reads the status again later in the run.
  assert_equal "$(quota_calls | head -n 2)" "usage --if-due
status --json"
  local call
  while IFS= read -r call; do
    assert_contains "$call" " | TEAM_HOME=$TEAM_HOME | "
    if [[ -d /proc/self/fd ]]; then
      assert_contains "$call" " | stdin=/dev/null | lock=closed"
    fi
  done <"$BATS_TEST_TMPDIR/quota-calls"
  # A usage that prints nothing logs nothing.
  assert_equal "$(quota_log)" ""
}

@test "each line usage prints is logged, and a failed or locked usage read neither fails the step nor stops the week's notice" {
  fake_quota <<'EOF'
exec "$0.real" "$@"
EOF
  fake_usage <<'EOF'
echo "model windows not read: Claude Code gave no get_usage answer within 45 s"
echo "a second line"
exit 1
EOF
  reading 72
  run_bin -0 team-timers run
  assert_equal "$(quota_log | grep -v -e ': kept for the digest$' -e ': closed (.*)$')" "quota: model windows not read: Claude Code gave no get_usage answer within 45 s
quota: a second line"
  assert_equal "$(quota_texts)" "Claude usage: the week is at 72%, past 70%; it resets $(local_clock "$WEEK_RESETS")."
  run grep ' quota: failed' "$log"
  assert_equal "$status" 1

  # A line on stderr is logged too.
  : >"$log"
  fake_usage <<'EOF'
echo "team-quota: the reading could not be appended to the day file; the attempt record keeps it" >&2
EOF
  run_bin -0 team-timers run
  assert_equal "$(quota_log | grep -v -e ': kept for the digest$' -e ': closed (.*)$')" "quota: team-quota: the reading could not be appended to the day file; the attempt record keeps it"

  # Another read holding the lock: exit 75, its stderr line logged by no one.
  : >"$log"
  fake_usage <<'EOF'
echo "another usage read is running" >&2
exit 75
EOF
  reading 92
  run_bin -0 team-timers run
  assert_equal "$(quota_log | grep -v -e ': kept for the digest$' -e ': closed (.*)$')" ""
  assert_equal "$(quota_texts)" "Claude usage: the week is at 92%, past 90%; it resets $(local_clock "$WEEK_RESETS")."
  run_bin -0 team-timers health --json
  jq -e '[.problems[] | select(.key == "step-quota")] == []' <<<"$output"
}

@test "a usage read that hangs is stopped after its limit and killed later, and the step still judges the status" {
  fake_quota <<'EOF'
exec "$0.real" "$@"
EOF
  # It ignores the stop, so only the kill ends it.
  fake_usage <<'EOF'
trap '' TERM
echo "$$" >"$BATS_TEST_TMPDIR/usage.pid"
exec sleep 3000
EOF
  reading 72
  # The read is killed when the run returns: one not killed would hold the run, and the test, for 3,000 s,
  # past any test limit, so no stopwatch judges it and a loaded machine fails nothing.
  TEAM_TIMERS_QUOTA_USAGE_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  [[ -s $BATS_TEST_TMPDIR/usage.pid ]]
  if kill -0 "$(cat "$BATS_TEST_TMPDIR/usage.pid")" 2>/dev/null; then false; fi
  assert_equal "$(quota_log | grep -v -e ': kept for the digest$' -e ': closed (.*)$')" "quota: usage read timed out after 1 s"
  assert_equal "$(quota_calls | head -n 2)" "usage --if-due
status --json"
  assert_equal "$(quota_texts)" "Claude usage: the week is at 72%, past 70%; it resets $(local_clock "$WEEK_RESETS")."
}

@test "a fresh Fable window from the usage read of the same run keeps Fable's 90% notice" {
  fake_quota <<'EOF'
exec "$0.real" "$@"
EOF
  # As team-quota usage records a good answer: the attempt record's reading, read now.
  fake_usage <<EOF
jq -cn --arg at "\$(date -u +%FT%TZ)" '{at: \$at, ok: true, why: null,
  reading: {at: \$at, machine: "home-pc", source: "usage",
    windows: {seven_day: {used: 60, resets_at: "$WEEK_RESETS"}},
    models: [{name: "Fable", used: 96, resets_at: "$WEEK_RESETS"}]}}' >"\$HOME/.local/state/agent-team/quota-usage.json"
echo "model windows read: Fable 96% (resets $(local_clock "$WEEK_RESETS"))"
EOF
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "Claude usage: Fable's week is at 96%, past 90%; it resets $(local_clock "$WEEK_RESETS")."
  assert_equal "$(quota_keys)" "[\"model:Fable/90/$WEEK_RESETS\"]"
  grep -xF "quota: model windows read: Fable 96% (resets $(local_clock "$WEEK_RESETS"))" <(quota_log)
}
