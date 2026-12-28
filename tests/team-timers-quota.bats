#!/usr/bin/env bats
# shellcheck disable=SC2153 # WEEK_RESETS and HOUR_RESETS are helpers/common.bash's
# team-timers' quota step: on the holder after the alert step, team-quota status --json, each window
# past a threshold a notice of the quota source, judged by the test's teamd (team notice judge) and
# kept for the posted digest, never posted, and closed once its window resets or a fresh usage read
# holds it under the threshold. The heartbeat suite's setup:
# home-pc holds the lease on a bare origin, the stub claude lists the coordinator and the assistant,
# the service managers are fakes, and the alerts teamd posts go through the test's door to the stub
# Discord. Then the step logs the week's stop, a paused of cause limit on each open task with
# unfinished work while the week's usage is out, and its end. A reading is this machine's quota
# state file, as team-quota line writes it, or, from usage_week, the usage attempt record; its
# resets are in 2036 unless a test sets the week's from now (week_ending), so it never rots, and a
# reset window is one whose resets_at has passed. Before the status, the step runs team-quota usage
# --if-due, which every test but those of a fake team-quota finds not due:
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
  inbox_discord
  # The alerts teamd posts go through the test's door to the stub Discord.
  discord_stub
  # GitHub answers the github step's gh api rate_limit with an idle hour, and nothing else.
  github_heartbeat_stub
  # The posts' resets are Daniel's zone, not the machine's (UTC here): a zone off UTC by a half hour
  # shows it.
  printf '{"zone": "Asia/Kolkata"}\n' >"$TEAM_HOME/zone.json"
  usage_read_now
}

# The texts of the alerts teamd posted to the stub Discord, one per line, in order.
alerts_posted() {
  door_alerts
}

# A reset time as the posts show it: Daniel's day and time (zone.json's zone).
local_clock() {
  LC_ALL=C TZ=$(jq -r .zone "$TEAM_HOME/zone.json") date -d "$1" '+%a %H:%M'
}

# The quota notices teamd keeps, as team notice list --json shows them.
quota_notices() {
  "$REPO_ROOT/bin/team" notice list --json | jq -c '[.notices[] | select(.source == "quota")] | sort_by(.key)'
}

# The quota notices' keys, sorted.
quota_keys() {
  quota_notices | jq -c 'map(.key)'
}

# The texts of the quota notices, one per line, by key.
quota_texts() {
  quota_notices | jq -r '.[].text'
}

# Keep a quota notice of <key> with <text>, as a run long past would have: keep_quota <key> <text>
keep_quota() {
  jq -cn --arg key "$1" --arg text "$2" '[{key: $key, text: $text}]' >"$BATS_TEST_TMPDIR/quota-problems.json"
  "$REPO_ROOT/bin/team" notice judge --source quota --problems "$BATS_TEST_TMPDIR/quota-problems.json" >/dev/null
}

# Replace team-quota with the bash read from stdin, in a code checkout of the test's own, the real
# one kept beside it as team-quota.real. Each call first appends a line to
# $BATS_TEST_TMPDIR/quota-calls:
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

@test "with no reading the step keeps no notice, posts nothing, logs nothing and passes" {
  run_bin -0 team-timers run
  assert_equal "$(alerts_posted)" ""
  run grep ' quota: ' "$log"
  assert_equal "$status" 1
  assert_equal "$(quota_notices)" '[]'
}

@test "the week past 70% is kept for the digest with its local reset time, never posted; the same or a higher reading below 90% keeps it as it is" {
  quota_reading 72
  run_bin -0 team-timers run
  local text
  text="Claude usage: the week is at 72%, past 70%; it resets $(local_clock "$WEEK_RESETS")."
  assert_equal "$(alerts_posted)" ""
  assert_equal "$(quota_keys)" "[\"seven_day/70/$WEEK_RESETS\"]"
  assert_equal "$(quota_texts)" "$text"
  assert_equal "$(quota_notices | jq -r '.[] | "\(.state) \(.posted)"')" "open null"
  assert_equal "$(quota_log)" "quota: seven_day/70/$WEEK_RESETS: kept for the digest"

  run_bin -0 team-timers run
  quota_reading 85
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
  quota_reading 72
  run_bin -0 team-timers run
  quota_reading 91 95 90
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
  quota_reading 93
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "Claude usage: the week is at 93%, past 90%; it resets $(local_clock "$WEEK_RESETS")."
  assert_equal "$(alerts_posted)" ""
}

@test "a status line's lower reading after a higher one in the same window changes nothing: a crossing kept stays" {
  quota_reading 91
  run_bin -0 team-timers run
  # A newer reading below 90%, as another machine whose clock runs behind can give.
  quota_reading 89
  run_bin -0 team-timers run
  quota_reading 91
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "Claude usage: the week is at 91%, past 90%; it resets $(local_clock "$WEEK_RESETS")."
  assert_equal "$(quota_keys)" "[\"seven_day/90/$WEEK_RESETS\"]"
  run grep ' quota: .*closed' "$log"
  assert_equal "$status" 1
  assert_equal "$(alerts_posted)" ""
}

@test "a kept crossing whose window reset with no higher one is closed as reset, not as passed by a higher one" {
  # A crossing kept a week ago, whose reset has come, and the next week's reading is below 70%.
  keep_quota seven_day/70/2026-01-05T09:00:00Z "Claude usage: the week is at 72%, past 70%; it resets Mon 14:30."
  week_resets=2036-11-24T09:00:00Z quota_reading 60
  run_bin -0 team-timers run
  assert_equal "$(alerts_posted)" ""
  assert_equal "$(quota_keys)" "[]"
  grep -E "quota: seven_day/70/2026-01-05T09:00:00Z: closed \(its window reset\)$" "$log"
}

@test "a reading whose window has reset closes the old notice, and the new week is kept afresh" {
  # A crossing kept a week ago, whose reset has come, as the reading's has.
  keep_quota seven_day/70/2026-01-05T09:00:00Z "Claude usage: the week is at 75%, past 70%; it resets Mon 14:30."
  week_resets=2026-01-05T09:00:00Z quota_reading 75
  run_bin -0 team-timers run
  assert_equal "$(quota_keys)" "[]"
  grep -E "quota: seven_day/70/2026-01-05T09:00:00Z: closed \(its window reset\)$" "$log"
  assert_equal "$(door_calls | grep -c '^PATCH ' || true)" 0

  # The next week's crossing is a new key, so it is kept again.
  week_resets=2036-11-24T09:00:00Z quota_reading 71
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "Claude usage: the week is at 71%, past 70%; it resets $(local_clock 2036-11-24T09:00:00Z)."
  assert_equal "$(alerts_posted)" ""
}

@test "a notice posted before the move to the digest, left in notices.json, is moved once and kept as it is, never reminded or posted again" {
  quota_reading 72
  mkdir -p "$state"
  jq -n --arg key "seven_day/70/$WEEK_RESETS" '{schema: "team-notices/1", written: null, upgraded: ["health", "offline", "login-refused", "uptime"],
    notices: {("quota/" + $key): {source: "quota", key: $key, state: "posted", since: null, text: "old text", holding: null,
      opened: "2026-01-01T00:00:00Z", tried: null, posted: "2026-01-01T00:00:00Z", message: "1", reminded: null, ended: null, detail: null}}}' \
    >"$state/notices.json"
  # teamd moves a left notices.json at its start, so the test's, started by setup's lease take,
  # starts again.
  teamd_test_stop
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "old text"
  assert_equal "$(quota_notices | jq -r '.[] | "\(.state) \(.message)"')" "posted 1"
  assert_equal "$(alerts_posted)" ""
  assert_equal "$(quota_log)" ""
  [[ -e $state/notices.json.moved ]]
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
  TEAM_TIMERS_LIMIT_LOOK_SECONDS=1 TEAM_TIMERS_QUOTA_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -1 team-timers run
  grep -E "quota: failed: team-quota status timed out after 1 s$" "$log"

  fake_quota <<'EOF'
echo "not json"
EOF
  run_bin -1 team-timers run
  grep -E "quota: failed: team-quota status printed no team-quota/1 object$" "$log"
}

@test "the step reads the model windows with team-quota usage --if-due before the status, and every read, the coordinator step's too, has TEAM_HOME passed and stdin and the run's lock closed" {
  fake_quota <<'EOF'
exec "$0.real" "$@"
EOF
  run_bin -0 team-timers run
  # The coordinator step reads the status first, twice (team-capacity plan's read of the week,
  # then its own), and the level step again later in the run.
  assert_equal "$(quota_calls | head -n 4)" "status --json
status --json
usage --if-due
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
  quota_reading 72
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
  quota_reading 92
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
  quota_reading 72
  # The read is killed when the run returns: one not killed would hold the run, and the test, for
  # 3,000 s, past any test limit, so no stopwatch judges it and a loaded machine fails nothing.
  TEAM_TIMERS_QUOTA_USAGE_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  [[ -s $BATS_TEST_TMPDIR/usage.pid ]]
  if kill -0 "$(cat "$BATS_TEST_TMPDIR/usage.pid")" 2>/dev/null; then false; fi
  assert_equal "$(quota_log | grep -v -e ': kept for the digest$' -e ': closed (.*)$')" "quota: usage read timed out after 1 s"
  # The first two status reads are the coordinator step's, team-capacity plan's the first.
  assert_equal "$(quota_calls | head -n 4)" "status --json
status --json
usage --if-due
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

# Append a ledger line of <task>, standing in for its writer: task_event <task> <kind> [<jq object
# of more fields>]
task_event() {
  jq -cn --arg t "$1" --arg e "$2" "{ts: (now | todate), task: \$t, event: \$e} + (${3:-{\}})" \
    >>"$TEAM_HOME/ledger.jsonl"
}

# A launch of <role> on <task> that no event has ended: launched <task> <role> [<session>]
launched() {
  task_event "$1" launch "{role: \"$2\", session: \"${3:-$1-$2}\", worktree: \"/w/$1\", toolkits: []}"
}

# An open task, and with <role>, a launch of it: running_task <task> [<role>]
running_task() {
  task_event "$1" opened "{project: \"proj\", path: \"bug\", type: \"fix\", title: \"X\", branch: \"fix/$1-x\",
    base: \"dev\", base_sha: \"0000000000000000000000000000000000000000\", worktree: \"/w/$1\"}"
  [[ -z ${2:-} ]] || launched "$1" "$2"
}

# The ledger's paused and resumed lines, one per line, without ts, v, writer and prev.
parks() {
  jq -c 'select(.event == "paused" or .event == "resumed") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The park the heartbeat logs for <task>, the week having run out at <at>: week_park <task> <at>
week_park() {
  jq -cn --arg task "$1" --arg at "$2" \
    --arg reason "the week's usage ran out at $2; it resets $(local_clock "${week_resets:-$WEEK_RESETS}")" \
    '{task: $task, event: "paused", cause: "limit", since: $at, reason: $reason}'
}

@test "the week out logs one paused of cause limit for each open task with unfinished work, and no other" {
  running_task T1 builder
  running_task T2
  running_task T3 builder
  task_event T3 closed
  # One waiting on Daniel with a session still running is out of usage too.
  running_task T10 planner
  task_event T10 waiting '{cause: "daniel", on: "Daniel", reason: "a question"}'
  running_task T4 reviewer
  quota_reading 100
  local at
  at=$(jq -r .at "$state/quota.json")

  run_bin -0 team-timers run
  assert_equal "$(parks)" "$(week_park T1 "$at" && week_park T4 "$at" && week_park T10 "$at")"
  assert_equal "$(quota_log | grep -e 'logged the limit' -e 'the week is back')" \
    "quota: seven_day/$WEEK_RESETS: logged the limit on 3 tasks"
}

# The line that ends <task>'s park of <id>: week_back <task> <id>
week_back() {
  jq -cn --arg task "$1" --arg id "$2" '{task: $task, event: "resumed", id: $id, week_back: true}'
}

# The "Usage and warnings" section a digest posted now would hold.
digest_warnings() {
  mkdir -p "$TEAM_HOME/assistant"
  printf '{"times": ["06:00"]}\n' >"$TEAM_HOME/assistant/digest.json"
  "$REPO_ROOT/bin/team-digest" draft | sed -n '/^\*\*Usage and warnings\*\*$/,/^$/p'
}

@test "a usage reading under a notice's threshold before its window's reset ends it, and the digest says it no more" {
  quota_reading 91
  run_bin -0 team-timers run
  assert_contains "$(digest_warnings)" "the week is at 91%, past 90%"

  # A limit reset took the week down, its reset date the same.
  usage_week 28
  run_bin -0 team-timers run
  local warnings
  warnings=$(digest_warnings)
  assert_contains "$warnings" "- Week: 72% left"
  assert_equal "$(grep 'the week is at' <<<"$warnings")" ""
  assert_equal "$(quota_notices)" '[]'
}

@test "a usage fall ends the week's and a model's notice with one line each, and a climb past again tells each once" {
  usage_fable=90 usage_week 91
  run_bin -0 team-timers run
  assert_equal "$(quota_keys)" "[\"model:Fable/90/$WEEK_RESETS\",\"seven_day/90/$WEEK_RESETS\"]"

  # The week falls between its thresholds, Fable's under its one.
  usage_fable=10 usage_week 75
  run_bin -0 team-timers run
  run_bin -0 team-timers run
  assert_equal "$(quota_keys)" "[\"seven_day/70/$WEEK_RESETS\"]"
  assert_equal "$(quota_log | grep 'the usage fell' | sort)" "quota: model:Fable/90/$WEEK_RESETS: closed (the usage fell)
quota: seven_day/90/$WEEK_RESETS: closed (the usage fell)"

  usage_fable=92 usage_week 93
  run_bin -0 team-timers run
  run_bin -0 team-timers run
  local week
  week=$(local_clock "$WEEK_RESETS")
  assert_equal "$(quota_texts)" "Claude usage: Fable's week is at 92%, past 90%; it resets $week.
Claude usage: the week is at 93%, past 90%; it resets $week."
  # Each opening and close once: the three openings before the climb, and its two.
  assert_equal "$(quota_log | grep -c 'kept for the digest')" 5
  assert_equal "$(quota_log | grep -c ': closed')" 3
  assert_equal "$(alerts_posted)" ""
}

@test "a usage read that is over 30 minutes old, of another reset date or not there ends no notice" {
  usage_week 91
  run_bin -0 team-timers run
  local text
  text=$(quota_texts)

  usage_week 28 31
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "$text"

  week_resets=2036-11-24T09:00:00Z usage_week 28
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "$text"

  # No usage reading at all: a status line's lower reading alone.
  usage_read_now
  quota_reading 28
  run_bin -0 team-timers run
  assert_equal "$(quota_texts)" "$text"
  run grep ' quota: .*closed' "$log"
  assert_equal "$status" 1
}

@test "a status line still showing the old usage opens nothing again that a usage fall ended" {
  quota_reading 91
  run_bin -0 team-timers run
  # The usage read is the older of the two readings, so the status's windows show the status line's.
  usage_week 28 1
  quota_reading 91
  run_bin -0 team-timers run
  run_bin -0 team-timers run
  assert_equal "$(quota_notices)" '[]'
  assert_equal "$(quota_log)" "quota: seven_day/90/$WEEK_RESETS: kept for the digest
quota: seven_day/90/$WEEK_RESETS: closed (the usage fell)"
}

# The log lines of the week's stop and its end, none included.
stop_log() {
  quota_log | grep -e 'logged the limit' -e 'the week is back' || true
}

# Sets the week's reset to <when> from now, as date -d reads it: week_ending <when>. A park of today
# was logged within the window of a week ending '+3 days'.
week_ending() {
  week_resets=$(date -u -d "$1" +%FT%TZ)
}

# The usage read's record, holding a reading of the week at <used>, taken <minutes> ago (none:
# now), and of Fable's week at $usage_fable when that is set, resetting with the week:
# usage_week <used> [<minutes>]
usage_week() {
  jq -cn --arg now "$(date -u +%FT%TZ)" --arg at "$(date -u -d "-${2:-0} minutes" +%FT%TZ)" \
    --argjson week "$1" --arg fable "${usage_fable:-}" --arg resets "${week_resets:-$WEEK_RESETS}" \
    '{at: $now, ok: true, why: null, reading: {at: $at, machine: "home-pc", source: "usage",
      windows: {seven_day: {used: $week, resets_at: $resets}},
      models: (if $fable == "" then [] else [{name: "Fable", used: ($fable | tonumber), resets_at: $resets}] end)}}' \
    >"$state/quota-usage.json"
}

@test "a usage reading under 100% before the reset ends each stop park" {
  week_ending '+3 days'
  running_task T1 builder
  running_task T4 reviewer
  quota_reading 100
  run_bin -0 team-timers run
  local out
  out=$(parks)

  # T4 is closed with its stop park standing.
  task_event T4 closed
  usage_week 67
  run_bin -0 team-timers run
  assert_equal "$(parks)" "$(printf '%s\n' "$out" && week_back T1 paused-1)"
  assert_equal "$(stop_log)" "quota: seven_day/$week_resets: logged the limit on 2 tasks
quota: seven_day/$week_resets: the week is back, resumed 1 task"
}

# A stop park of <task> logged by an earlier run, its since <at>: stopped <task> <at>
stopped() {
  task_event "$1" paused "$(week_park "$1" "$2" | jq -c '{cause, since, reason}')"
}

@test "a week that has reset ends the stop parks, on the first run after it" {
  week_ending '-1 minute'
  running_task T1 builder
  stopped T1 "$(date -u -d '-1 hour' +%FT%TZ)"
  quota_reading 100

  run_bin -0 team-timers run
  assert_equal "$(parks | tail -n 1)" "$(week_back T1 paused-1)"
  assert_equal "$(stop_log)" "quota: seven_day/$week_resets: the week is back, resumed 1 task"
}

@test "a status line's reading of a later window ends the stop parks" {
  week_ending '+6 days'
  running_task T1 builder
  stopped T1 "$(date -u -d '-2 days' +%FT%TZ)"
  quota_reading 3

  run_bin -0 team-timers run
  assert_equal "$(parks | tail -n 1)" "$(week_back T1 paused-1)"
}

@test "a status line under 100% in the park's own window ends and logs nothing" {
  week_ending '+3 days'
  running_task T1 builder
  quota_reading 100
  usage_week 100
  run_bin -0 team-timers run
  local out
  out=$(parks)

  # Older usage than the account's own reading, which is under 60 minutes old.
  quota_reading 98
  run_bin -0 team-timers run
  assert_equal "$(parks)" "$out"

  # And with no usage reading under 60 minutes old, so the status line's stands in.
  usage_week 100 120
  run_bin -0 team-timers run
  assert_equal "$(parks)" "$out"
  assert_equal "$(stop_log)" "quota: seven_day/$week_resets: logged the limit on 1 task"
}

@test "with no reading of the week, a standing stop park stays and nothing is logged" {
  running_task T1 builder
  stopped T1 "$(date -u -d '-1 hour' +%FT%TZ)"
  local out
  out=$(parks)

  run_bin -0 team-timers run
  assert_equal "$(parks)" "$out"
  assert_equal "$(stop_log)" ""
}

# A jq that keeps the ledger lines the week's stop's read is given, in $BATS_TEST_TMPDIR/week-read,
# and runs the real one.
watch_week_read() {
  local real_jq
  real_jq=$(command -v jq)
  stub_command jq
  stub_script jq <<SH
[[ \$* == *week_stop_events* ]] || exec "$real_jq" "\$@"
if [[ -f \${!#} ]]; then
  cat "\${!#}" >>"$BATS_TEST_TMPDIR/week-read"
  exec "$real_jq" "\$@"
fi
tee -a "$BATS_TEST_TMPDIR/week-read" | "$real_jq" "\$@"
SH
}

# The tasks of the ledger lines that read was given since the last call, none included.
week_read_tasks() {
  [[ -f $BATS_TEST_TMPDIR/week-read ]] || return 0
  jq -r '.task // empty' "$BATS_TEST_TMPDIR/week-read" | sort -u
  rm "$BATS_TEST_TMPDIR/week-read"
}

@test "the week's stop reads no ledger with no reading or no stop park, and only a stopped task's events once the week is back" {
  week_ending '+3 days'
  running_task T1 builder
  running_task T4 reviewer
  watch_week_read
  run_bin -0 team-timers run
  test ! -e "$BATS_TEST_TMPDIR/week-read"

  quota_reading 99
  run_bin -0 team-timers run
  assert_equal "$(week_read_tasks)" ''

  stopped T1 "$(date -u -d '-1 hour' +%FT%TZ)"
  usage_week 67
  run_bin -0 team-timers run
  assert_equal "$(week_read_tasks)" T1
  assert_equal "$(parks | tail -n 1)" "$(week_back T1 paused-1)"
}

@test "a second run logs nothing, and nor does a week at 99% with no stop park standing" {
  running_task T1 builder
  quota_reading 99
  run_bin -0 team-timers run
  assert_equal "$(parks)" ""
  assert_equal "$(stop_log)" ""

  quota_reading 100
  run_bin -0 team-timers run
  local out
  out=$(parks)
  run_bin -0 team-timers run
  assert_equal "$(parks)" "$out"
  assert_equal "$(stop_log)" "quota: seven_day/$WEEK_RESETS: logged the limit on 1 task"
}

@test "a week out again after an early lift is logged again, and so is a task a launch resumed" {
  week_ending '+3 days'
  running_task T1 builder
  running_task T4 reviewer
  usage_week 100
  run_bin -0 team-timers run
  usage_week 67
  run_bin -0 team-timers run
  usage_week 100
  run_bin -0 team-timers run
  assert_equal "$(parks | jq -r '"\(.task) \(.event)"')" "T1 paused
T4 paused
T1 resumed
T4 resumed
T1 paused
T4 paused"

  # The launch ends T1's stop park, and the week is still out.
  launched T1 builder T1-builder-2
  run_bin -0 team-timers run
  assert_equal "$(parks | jq -r '"\(.task) \(.event)"' | tail -n +7)" "T1 paused"
  check_passes_unchained
}

@test "a usage limit logged by hand is never resumed by the step" {
  week_ending '+3 days'
  running_task T1 builder
  task_event T1 paused '{cause: "limit", reason: "the usage limit"}'
  usage_week 100
  run_bin -0 team-timers run
  usage_week 67
  run_bin -0 team-timers run
  # The one it ends is its own, the second park of the task.
  assert_equal "$(parks | jq -c 'select(.event == "resumed")')" "$(week_back T1 paused-2)"
}

# A teamd that refuses to append a line of <task> and passes every other call to the test's:
# refusing_teamd <task>, then run with TEAM_TEAMD=$REFUSING_TEAMD.
refusing_teamd() {
  stub_command teamd-refusing
  REFUSING_TEAMD=$BATS_TEST_TMPDIR/stubs/teamd-refusing
  {
    printf 'refused=%q\nreal=%q\n' "\"task\":\"$1\"" "$REPO_ROOT/tests/helpers/teamd-for-tests"
    cat <<'SH'
[[ "$1 $2" == 'ledger append' ]] || exec "$real" "$@"
input=$(cat)
if [[ $input == *"$refused"* ]]; then echo "teamd: refused for the test" >&2; exit 1; fi
"$real" "$@" <<<"$input"
SH
  } >"$STUB_FIXTURES/teamd-refusing.sh"
}

@test "an append that fails fails the step with its reason, and the next run logs the rest and no task twice" {
  running_task T1 builder
  running_task T4 reviewer
  running_task T10 planner
  quota_reading 100
  local at
  at=$(jq -r .at "$state/quota.json")
  refusing_teamd T4

  TEAM_TEAMD=$REFUSING_TEAMD run_bin -1 team-timers run
  assert_equal "$(parks)" "$(week_park T1 "$at")"
  grep -E "quota: failed: cannot log the week's stop: .*teamd: refused for the test$" "$log"
  assert_equal "$(stop_log)" "quota: seven_day/$WEEK_RESETS: logged the limit on 1 task"

  run_bin -0 team-timers run
  assert_equal "$(parks)" "$(week_park T1 "$at" && week_park T4 "$at" && week_park T10 "$at")"
}

@test "notices that cannot be judged do not stop the week's stop, and the step's failure names both reasons when both fail" {
  running_task T1 builder
  quota_reading 100
  local at
  at=$(jq -r .at "$state/quota.json")
  # teamd reads the session list to name who judges, so with none readable it judges nothing.
  echo 1 >"$STUB_FIXTURES/claude.status"

  run_bin -1 team-timers run
  assert_equal "$(parks)" "$(week_park T1 "$at")"
  grep -E "quota: failed: cannot judge the quota notices: claude agents --json failed: [^;]*$" "$log"

  running_task T4 reviewer
  refusing_teamd T4
  TEAM_TEAMD=$REFUSING_TEAMD run_bin -1 team-timers run
  grep -E "quota: failed: cannot judge the quota notices: claude agents --json failed: [^;]*; cannot log the week's stop: .*refused for the test$" "$log"
  check_passes_unchained
}

@test "team-time gives the stop's hours to the usage limit" {
  running_task T1 builder
  quota_reading 100
  run_bin -0 team-timers run
  local since
  since=$(jq -r 'select(.event == "paused") | .since' "$TEAM_HOME/ledger.jsonl")

  run_bin -0 team-time --json --until "$(date -u -d "$since 2 hours" +%FT%TZ)"
  assert_equal "$(jq -c '.tasks[0].hours["wait:limit"]' <<<"$output")" 2
}
