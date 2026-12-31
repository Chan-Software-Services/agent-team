#!/usr/bin/env bats
# team-timers' health: the record every heartbeat run writes (health.json) and the view
# `team-timers health [--json]` makes of it, the lease record and now (bin/lib/health.jq). The
# heartbeat suite's setup: home-pc holds the lease on a bare origin, the stub claude lists one live
# session, the coordinator, and the service managers are fakes. Time is stepped by dating the
# record's and the lease record's times and by the thresholds' seams, never by sleeping.

load helpers/common
load helpers/inbox
load helpers/github-api

setup() {
  sandbox
  login_off_checkout
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # The content scanner's values files for this registry, so an alert gets past the scan.
  scan_values_empty
  stub_reply claude "$COORDINATOR"
  origin=$(hold_lease home-pc)
  usage_read_now
  fake_service_managers
  stub_command uname
  stub_reply uname Linux
  state=$HOME/.local/state/agent-team
  log=$state/heartbeat.log
  record=$state/health.json
  inbox_discord
  # The alerts teamd posts go through the test's door to the stub Discord.
  discord_stub
  # GitHub answers the github step's gh api rate_limit with an idle hour, and nothing else.
  github_heartbeat_stub
}

# The live session list with a coordinator and an assistant in it, as claude agents --json gives it.
COORDINATOR='[{"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]'

teardown() {
  # A heartbeat run a test holds is let go and waited for, so a failing test leaves none running.
  if [[ -e $BATS_TEST_TMPDIR/hold ]]; then
    rm "$BATS_TEST_TMPDIR/hold"
    flock -w 60 "$HOME/.local/state/agent-team/heartbeat.lock" true
  fi
  [[ ! -f $BATS_TEST_TMPDIR/http.pids ]] || xargs kill <"$BATS_TEST_TMPDIR/http.pids" 2>/dev/null || true
}

# The view as JSON, in $view, and its exit status in $view_status.
view() {
  run_bin team-timers health --json
  view=$output view_status=$status
}

# The view's problem <key>, or null.
problem_of() {
  jq -c --arg key "$1" 'first(.problems[] | select(.key == $key)) // null' <<<"$view"
}

# The UTC time <minutes> ago.
ago() {
  date -u -d "-$1 minutes" +%FT%TZ
}

# Date the health record: apply the jq filter <filter> to it, with $ago(<minutes>) at hand.
date_record() {
  jq --arg now "$(date -u +%FT%TZ)" "def ago(\$m): now - \$m * 60 | floor | todate; $1" "$record" >"$record.new"
  mv "$record.new" "$record"
}

# Date the lease record's write <minutes> ago (0 for now), as a renewal writes it; with --take,
# its taken_at as well, as a take or a steal writes it.
date_lease_record() {
  local fields='.written_at = $at'
  if [[ $1 == --take ]]; then
    fields+=' | .taken_at = $at'
    shift
  fi
  jq --argjson m "$1" "(now - \$m * 60 | floor | todate) as \$at | $fields" "$state/lease.json" >"$state/lease.json.new"
  mv "$state/lease.json.new" "$state/lease.json"
}

# Make the checkpoint due on the next run.
checkpoint_due() {
  touch -d '-5 minutes' "$state/last-checkpoint"
}

# Replace team-checkpoint with the bash read from stdin, in a code checkout of the test's own.
fake_checkpoint() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team-checkpoint"
  { echo '#!/usr/bin/env bash'; cat; } >"$CODE_CHECKOUT/bin/team-checkpoint"
  chmod +x "$CODE_CHECKOUT/bin/team-checkpoint"
}

# Make the 60-second wait before the probe's second try return at once.
stub_sleep() {
  stub_command sleep
  stub_script sleep </dev/null
}

# Serve HTTP <status> to every request on a free local port, standing in for GitHub; prints the
# URL of a repository there. teardown stops it.
http_origin() {
  local port=$BATS_TEST_TMPDIR/http.port
  rm -f "$port"
  python3 -I "$REPO_ROOT/tests/helpers/http-status.py" "$1" "$port" </dev/null >/dev/null 2>"$port.err" 3>&- &
  echo $! >>"$BATS_TEST_TMPDIR/http.pids"
  for _ in $(seq 1 200); do
    [[ ! -s $port ]] || break
    sleep 0.05
  done
  [[ -s $port ]] || return 1
  echo "http://127.0.0.1:$(cat "$port")/agent-team.git"
}

@test "after a good holder run, the view is ok with no problem, its line says the last checkpoint and the lease's renewal, and it exits 0" {
  run_bin -0 team-timers run
  view
  assert_equal "$view_status" 0
  jq -e '.schema == "team-health/1" and .machine == "home-pc" and .holding and .ok and .problems == []' <<<"$view"
  local checkpoint renewed
  checkpoint=$(date -u -r "$state/last-checkpoint" +%s)
  renewed=$(lease_json "$origin" | jq '.renewed_at | fromdateiso8601')
  assert_equal "$(jq -r .line <<<"$view")" "-# Health: ok - last checkpoint <t:$checkpoint:R>, lease renewed <t:$renewed:R>, coordinator live, assistant live"
  [[ $(jq -r .text <<<"$view") =~ ^"Health: ok - last checkpoint "[0-9T:-]+"Z ("[01]" minute"s?" ago), lease renewed "[0-9T:-]+"Z ("[01]" minute"s?" ago), coordinator live, assistant live"$ ]]

  # The text form is the plain line, and the view asks no service manager.
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 team-timers health
  assert_equal "$output" "$(jq -r .text <<<"$view")"
  assert_equal "$(stub_calls systemctl)" ""
}

@test "a failed checkpoint run is a checkpoint problem with its reason, alerting from the second run in a row, which counts once however often the record is written" {
  run_bin -0 team-timers run
  git -C "${TEAM_HOME:?}" checkout -q --detach
  checkpoint_due
  run_bin -1 team-timers run
  view
  assert_equal "$view_status" 1
  local problem since
  problem=$(problem_of checkpoint)
  since=$(jq -r .since <<<"$problem")
  jq -e --arg since "$since" '. == {key: "checkpoint", since: $since,
    text: "checkpoint failing since \($since) (1 run): team home: not on a branch, so the records are not committed",
    alerting: false, sweep: null}' <<<"$problem"
  assert_equal "$(jq -r .line <<<"$view")" \
    "**Health**: checkpoint failing since <t:$(date -d "$since" +%s):t> (1 run): team home: not on a branch, so the records are not committed"

  run_bin -1 team-timers run
  view
  jq -e --arg since "$since" '.since == $since and .alerting and .sweep == "checkpoint-stale"
    and (.text | startswith("checkpoint failing since \($since) (2 runs): team home: not on a branch"))' <<<"$(problem_of checkpoint)"

  # A renewal rewrites the lease record after the record's last write, as the lease step does
  # before the checkpoint step: the failing checkpoint still shows, and the sweep still raises it.
  date_lease_record --take 30
  date_record '.written = ago(1)'
  date_lease_record 0
  view
  jq -e --arg since "$since" '.since == $since and .alerting and .sweep == "checkpoint-stale"' <<<"$(problem_of checkpoint)"
  run_bin -1 team-sweep --json
  jq -e 'any(.[]; .kind == "checkpoint-stale")' <<<"$output"

  # Back on its branch, the next run clears it.
  git -C "${TEAM_HOME:?}" checkout -q dev
  run_bin -0 team-timers run
  view
  assert_equal "$view_status" 0
  jq -e '.ok' <<<"$view"
}

@test "services failing two runs in a row are a health finding for the sweep, not at the first run, and no alert at any count" {
  export SERVICES_STATUS_REAL=1
  run_bin -0 team-timers run
  view
  local since reason="teamd is not installed; door-discord is not installed"
  since=$(jq -r .since <<<"$(problem_of step-services)")
  jq -e --arg since "$since" --arg reason "$reason" '. == {key: "step-services", since: $since,
    text: "services failing since \($since) (1 run): \($reason)", alerting: false, sweep: null}' <<<"$(problem_of step-services)"

  run_bin -0 team-timers run
  view
  jq -e --arg since "$since" '.since == $since and .alerting and .sweep == "health" and (.text | contains("(2 runs)"))' \
    <<<"$(problem_of step-services)"
  run_bin -1 team-sweep --json
  jq -e 'any(.[]; .kind == "health" and (.text | contains("services failing since")))' <<<"$output"

  date_record '.steps.services.runs = 20'
  run_bin -0 team-timers run
  view
  jq -e '.alerting' <<<"$(problem_of step-services)"
  assert_equal "$(open_alert step-services)" null
}

@test "team inbox --post carries the view's line after the resources line: ok after a good run, the failing checkpoint after two failed runs" {
  discord_stub
  run_bin -0 team-timers run
  local checkpoint renewed
  checkpoint=$(date -u -r "$state/last-checkpoint" +%s)
  renewed=$(lease_json "$origin" | jq '.renewed_at | fromdateiso8601')
  run_bin -0 team inbox --post
  # The heartbeat took a reading, so the resources line names a budget.
  [[ $(posted_shown | tail -n 3 | head -n 1) == "Resources: manual, full (90%): "*" GiB and "*" cores for the team; 0.0 GiB reserved; load 0.5 per core" ]]
  assert_equal "$(posted_shown | tail -n 2 | head -n 1)" \
    "-# Health: ok - last checkpoint <t:$checkpoint:R>, lease renewed <t:$renewed:R>, coordinator live, assistant live"
  # waiting.md, which teamd writes, holds neither line.
  assert_equal "$(waiting_shown)" "**Waiting on you**
Nothing waits on you."

  git -C "${TEAM_HOME:?}" checkout -q --detach
  checkpoint_due
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  view
  local since
  since=$(jq -r '.problems[] | select(.key == "checkpoint") | .since' <<<"$view")
  # The post shows the last run's line.
  run_bin -0 team inbox --post
  assert_equal "$(inbox_health_shown)" "$(jq -r .line <<<"$view")"
  assert_equal "$(inbox_health_shown)" \
    "**Health**: checkpoint failing since <t:$(date -d "$since" +%s):t> (2 runs): team home: not on a branch, so the records are not committed"
}

@test "a last good checkpoint more than 15 minutes old with no failure recorded is an alerting checkpoint problem saying since when" {
  run_bin -0 team-timers run
  date_record '.last_checkpoint = ago(16)'
  local since
  since=$(jq -r .last_checkpoint "$record")
  view
  assert_equal "$view_status" 1
  jq -e --arg since "$since" '. == {key: "checkpoint", since: $since,
    text: "no good checkpoint since \($since) (16 minutes ago): the checkpoint step did not run",
    alerting: true, sweep: "checkpoint-stale"}' <<<"$(problem_of checkpoint)"
  assert_equal "$(jq -r .line <<<"$view")" \
    "**Health**: no good checkpoint since <t:$(date -d "$since" +%s):R>: the checkpoint step did not run"

  # 14 minutes is not stale, and the threshold's seam moves it.
  date_record '.last_checkpoint = ago(14)'
  view
  jq -e '.ok' <<<"$view"
  TEAM_TIMERS_HEALTH_STALE_MINUTES=10 run_bin -1 team-timers health --json
  jq -e '.problems[0].key == "checkpoint" and .problems[0].alerting' <<<"$output"
}

@test "a last good checkpoint stamped ahead of this machine's clock is an alerting checkpoint problem saying so, and one under a minute ahead is fresh" {
  run_bin -0 team-timers run
  date_record '.last_checkpoint = ago(-480)'
  local since ahead="480 minutes ahead of this machine's clock"
  since=$(jq -r .last_checkpoint "$record")
  view
  assert_equal "$view_status" 1
  jq -e --arg since "$since" --arg ahead "$ahead" '. == {key: "checkpoint", since: $since,
    text: "the last good checkpoint is stamped \($since) (\($ahead)): the checkpoint step did not run",
    alerting: true, sweep: "checkpoint-stale"}' <<<"$(problem_of checkpoint)"
  assert_equal "$(jq -r .line <<<"$view")" \
    "**Health**: the last good checkpoint is stamped $ahead: the checkpoint step did not run"

  date_record '.last_checkpoint = ago(-0.9)'
  view
  jq -e '.ok' <<<"$view"

  # The alert says the same, with no negative age.
  fake_checkpoint <<'SH'
echo "not due: the last checkpoint is recent"
SH
  touch -d '+480 minutes' "$state/last-checkpoint"
  run_bin -0 team-timers run
  assert_equal "$(jq -r .content <<<"$(alerts_shown)")" \
    "The last good checkpoint on home-pc is stamped $ahead: the checkpoint step did not run."
}

@test "a last run stamped ahead of the clock does not hide a heartbeat that stopped" {
  run_bin -0 team-timers run
  date_record '.last_run.start = ago(-480)'
  date_lease_record 20
  local seen ahead="480 minutes ahead of this machine's clock"
  seen=$(jq -r .written_at "$state/lease.json")
  view
  assert_equal "$view_status" 1
  jq -e --arg seen "$seen" '[.problems[].key] == ["heartbeat"] and .problems[0].since == $seen' <<<"$view"

  # With the lease record's write ahead too, nothing says when the heartbeat last ran.
  date_lease_record -480
  seen=$(jq -r .written_at "$state/lease.json")
  view
  jq -e --arg seen "$seen" --arg ahead "$ahead" '[.problems[].key] == ["heartbeat"]
    and .problems[0] == {key: "heartbeat", since: $seen, text: "the heartbeat last ran \($seen) (\($ahead))",
      alerting: true, sweep: "checkpoint-stale"}' <<<"$view"
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: the heartbeat last ran $ahead"

  # Under a minute ahead is a run just now.
  date_record '.last_run.start = ago(-0.9)'
  view
  jq -e '.ok' <<<"$view"
}

@test "a lease taken ahead of the clock does not hide a failing checkpoint, nor a run that has not ended" {
  run_bin -0 team-timers run
  fail_checkpoint
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  date_lease_record --take -480
  view
  assert_equal "$view_status" 1
  jq -e '.alerting and .sweep == "checkpoint-stale" and (.text | contains("(2 runs)"))' <<<"$(problem_of checkpoint)"

  # A take under a minute ahead still hides what was written before it.
  date_record '.written = ago(1)'
  date_lease_record --take -0.9
  view
  assert_equal "$(problem_of checkpoint)" null

  # A run begun 20 minutes ago with no end is still one of this holding.
  date_record '.last_run.start = ago(20) | .last_run.end = null | .last_run.ended = null'
  date_lease_record --take -480
  view
  jq -e '.text | startswith("a heartbeat run started ")' <<<"$(problem_of heartbeat)"
}

@test "a renewal stamped ahead reads as ahead of this machine's clock, never as a negative age" {
  run_bin -0 team-timers run
  date_record '.lease_renewed = ago(-8)'
  view
  assert_equal "$view_status" 0
  assert_contains "$(jq -r .text <<<"$view")" "lease renewed $(jq -r .lease_renewed "$record") (8 minutes ahead of this machine's clock)"

  # Under a minute ahead is two clocks that agree.
  date_record '.lease_renewed = ago(-0.9)'
  view
  assert_contains "$(jq -r .text <<<"$view")" "lease renewed $(jq -r .lease_renewed "$record") (0 minutes ago)"
}

@test "a lease record written ahead of the clock does not hide a heartbeat that stopped" {
  run_bin -0 team-timers run
  date_record '.last_run.start = ago(20) | .written = ago(20) | .last_checkpoint = ago(20)'
  date_lease_record -480
  view
  assert_equal "$view_status" 1
  jq -e --arg start "$(jq -r .last_run.start "$record")" \
    '[.problems[].key] == ["heartbeat"] and .problems[0].since == $start' <<<"$view"
}

@test "a heartbeat whose last run and lease record are both over 15 minutes old is the heartbeat problem and no checkpoint problem; a lease record written just now is neither" {
  run_bin -0 team-timers run
  date_record '.last_run.start = ago(20) | .written = ago(20) | .last_checkpoint = ago(20)'
  date_lease_record 18
  local seen
  seen=$(jq -r .written_at "$state/lease.json")
  view
  assert_equal "$view_status" 1
  jq -e --arg seen "$seen" '[.problems[].key] == ["heartbeat"]
    and .problems[0] == {key: "heartbeat", since: $seen, text: "the heartbeat last ran \($seen) (18 minutes ago)",
      alerting: true, sweep: "checkpoint-stale"}' <<<"$view"
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: the heartbeat last ran <t:$(date -d "$seen" +%s):R>"

  # A run that started 20 minutes ago and has not ended says so.
  local start
  date_record '.last_run.end = null | .last_run.ended = null'
  date_lease_record --take 25
  start=$(jq -r .last_run.start "$record")
  view
  jq -e --arg start "$start" '[.problems[].key] == ["heartbeat"]
    and .problems[0].text == "a heartbeat run started \($start) (20 minutes ago) has not ended"' <<<"$view"
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: a heartbeat run started <t:$(date -d "$start" +%s):R> has not ended"
  # The same when that run renewed the lease after it started, as one run in three does.
  date_lease_record 19
  view
  jq -e --arg start "$start" '[.problems[].key] == ["heartbeat"]
    and .problems[0].text == "a heartbeat run started \($start) (20 minutes ago) has not ended"' <<<"$view"
  # A run with no end from before a take is no run of this holding.
  date_lease_record --take 18
  seen=$(jq -r .written_at "$state/lease.json")
  view
  jq -e --arg seen "$seen" '.problems[0].text == "the heartbeat last ran \($seen) (18 minutes ago)"' <<<"$view"

  # A take or a resume just now: quiet until its first run is overdue.
  date_lease_record --take 0
  view
  assert_equal "$view_status" 0
  jq -e '.ok and .problems == []' <<<"$view"
}

@test "a run that went offline and one whose login was refused are recorded as such, shown as their problem, and raise no checkpoint problem" {
  # No good checkpoint yet: the checkpoint would be stale but for the flags.
  stub_sleep
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 team-timers run
  # The record says how the run ended.
  assert_equal "$(jq -r .last_run.ended "$record")" offline
  view
  local since
  since=$(jq -r .since "$state/offline")
  jq -e --arg since "$since" '[.problems[].key] == ["offline"]
    and .problems[0] == {key: "offline", since: $since, text: "GitHub unreachable since \($since), the team is holding",
      alerting: false, sweep: null}' <<<"$view"
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: GitHub unreachable since <t:$(date -d "$since" +%s):t>, the team is holding"

  rm "$state/offline"
  git -C "${TEAM_HOME:?}" remote set-url origin "$(http_origin 403)"
  run_bin -1 team-timers run
  assert_equal "$(jq -r .last_run.ended "$record")" login-refused
  view
  since=$("$REPO_ROOT/bin/team" notice list --json | jq -r 'first(.notices[] | select(.source == "login-refused")) | .since')
  jq -e --arg since "$since" '[.problems[].key] == ["login-refused"]
    and .problems[0] == {key: "login-refused", since: $since, text: "GitHub refuses home-pc'"'"'s login since \($since)",
      alerting: true, sweep: "health"}' <<<"$view"

  # GitHub answers again: the flag goes, and the next run is good.
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  assert_equal "$(jq -r .last_run.ended "$record")" ok
  view
  jq -e '.ok' <<<"$view"
}

@test "a ledger line that is not JSON fails the ledger step and is an alerting ledger problem naming the count and the line numbers, until fixed" {
  local ledger=$TEAM_HOME/ledger.jsonl count
  printf '%s\n' "not json" '[1, 2]' >>"$ledger"
  count=$(wc -l <"$ledger")
  run_bin -1 team-timers run
  assert_contains "$output" " ledger: failed: 2 lines are not JSON objects: line $((count - 1)), $count"
  view
  jq -e --arg text "2 ledger lines no reader can parse (line $((count - 1)), $count)" \
    '(first(.problems[] | select(.key == "ledger")) | .text == $text and .alerting and .sweep == "health")
     and ([.problems[].key] | index("step-ledger") | not)' <<<"$view"
  assert_contains "$(jq -r .line <<<"$view")" "2 ledger lines no reader can parse"

  # Fixed, the next run clears it.
  head -n "$((count - 2))" "$ledger" >"$ledger.new"
  mv "$ledger.new" "$ledger"
  checkpoint_due
  run_bin -0 team-timers run
  assert_equal "$(grep -cE '^[^ ]+ ledger: ' <<<"$output")" 0
  view
  jq -e '.ok' <<<"$view"
}

@test "a failing step is a step problem alerting only from its twelfth run in a row, and a step that did not run keeps its entry" {
  local file=$HOME/.config/agent-team/capacity.json
  mkdir -p "${file%/*}"
  echo '{"minor_share": "a third"}' >"$file"
  run_bin -1 team-timers run
  view
  local problem since reason
  problem=$(problem_of step-capacity)
  since=$(jq -r .since <<<"$problem")
  # The reason starts with the file's path, which on macOS's long TMPDIR passes the view's cut at
  # 150 characters.
  reason="$file: minor_share must be a number above 0 and at most 1, not \"a third\""
  (( ${#reason} <= 150 )) || reason="${reason:0:147}..."
  jq -e --arg since "$since" --arg reason "$reason" '. == {key: "step-capacity", since: $since,
    text: "capacity failing since \($since) (1 run): \($reason)", alerting: false, sweep: null}' <<<"$problem"
  # The text form: one line per problem, and exit 1.
  run_bin -1 team-timers health
  assert_equal "$output" "$(jq -r '.problems[].text' <<<"$view")"
  assert_equal "${#lines[@]}" 2
  assert_contains "${lines[1]}" "level failing since "

  date_record '.steps.capacity.runs = 10'
  run_bin -1 team-timers run
  view
  jq -e '.alerting == false and (.text | contains("(11 runs)"))' <<<"$(problem_of step-capacity)"
  run_bin -1 team-timers run
  view
  jq -e --arg since "$since" '.since == $since and .alerting and .sweep == "health" and (.text | contains("(12 runs)"))' \
    <<<"$(problem_of step-capacity)"

  # A run that does not hold the lease runs no capacity step, so the entry stays.
  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -0 team-timers run
  run -0 "$REPO_ROOT/bin/team" lease take
  view
  jq -e '.alerting and (.text | contains("(12 runs)"))' <<<"$(problem_of step-capacity)"

  # Fixed, the next run clears it.
  rm "$file"
  run_bin -0 team-timers run
  view
  jq -e '.ok' <<<"$view"
}

@test "failing steps' problems come in the run's order, the queue step's after the ledger's and before the quota's" {
  local file=$HOME/.config/agent-team/capacity.json
  mkdir -p "${file%/*}"
  echo '{"minor_share": "a third"}' >"$file"
  run_bin -1 team-timers run
  date_record '.steps.queue = .steps.capacity | .steps.quota = .steps.capacity'
  view
  assert_equal "$(jq -r '[.problems[].key] | join(" ")' <<<"$view")" "step-queue step-quota step-capacity step-level"
}

@test "a failed usage export is the step-usage problem, and an export that works clears it" {
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/projects" "$HOME/.claude/projects"
  mkdir -p "$TEAM_HOME/usage/home-pc"
  echo "not json" >"$TEAM_HOME/usage/home-pc/2026-10-21.jsonl"
  run_bin -0 team-timers run
  view
  # The reason starts with the file's path, so a long TMPDIR may pass the view's cut at 150
  # characters: its kept part, less the "...", is then where the expected start is cut.
  jq -e --arg start "cannot export: $TEAM_HOME/usage/home-pc/2026-10-21.jsonl holds a line" '[.problems[].key] == ["step-usage"]
    and (.problems[0].text | startswith("usage failing since "))
    and (.problems[0].text | split(" (1 run): ")[1] as $reason
      | ($reason | startswith($start))
        or ($reason | length == 150 and endswith("...") and ($start | startswith($reason[:-3]))))' <<<"$view"

  # A checkpoint not due exports nothing, so the entry stays.
  run_bin -0 team-timers run
  view
  jq -e '.problems[0].key == "step-usage"' <<<"$view"

  rm "$TEAM_HOME/usage/home-pc/2026-10-21.jsonl"
  checkpoint_due
  run_bin -0 team-timers run
  view
  jq -e '.ok' <<<"$view"
}

@test "a machine that does not hold the lease, or is fenced, keeps no health: no problem, a null line, exit 0" {
  run_bin -0 team-timers run
  run -0 "$REPO_ROOT/bin/team" lease release
  view
  assert_equal "$view_status" 0
  jq -e '. == {schema: "team-health/1", machine: "home-pc", holding: false, ok: true, line: null, text: null, problems: []}' <<<"$view"
  run_bin -0 team-timers health
  assert_equal "$output" "home-pc does not hold the lease, so it keeps no health"

  run -0 "$REPO_ROOT/bin/team" lease take
  view
  jq -e '.holding' <<<"$view"
  echo '{"since": "2026-11-01T00:00:00Z"}' >"$state/fenced"
  view
  assert_equal "$view_status" 0
  jq -e '.holding == false and .problems == [] and .line == null' <<<"$view"
}

@test "on the holder, no record yet and a record that is not JSON are an unknown health with the reason, exit 1" {
  view
  assert_equal "$view_status" 1
  jq -e '.holding and (.ok | not) and .line == "**Health**: unknown - no health record yet; the heartbeat writes one each run"
    and .text == "Health: unknown - no health record yet; the heartbeat writes one each run"' <<<"$view"
  run_bin -1 team-timers health
  assert_equal "$output" "health unknown: no health record yet; the heartbeat writes one each run"

  mkdir -p "$state"
  echo "{not json" >"$record"
  view
  assert_equal "$view_status" 1
  assert_equal "$(jq -r .line <<<"$view")" \
    "**Health**: unknown - the health record is not a team-health/1 record (the heartbeat's next run writes it again)"

  # The next run writes it again.
  run_bin -0 team-timers run
  view
  jq -e '.ok' <<<"$view"
}

@test "each reason in the line is cut at 150 characters and the line at 500" {
  local long
  long=$(printf 'x%.0s' {1..300})
  fake_checkpoint <<SH
echo "team-checkpoint: T1 home: cannot push: $long" >&2
echo "team-checkpoint: warning: usage: cannot export: $long" >&2
exit 1
SH
  local file=$HOME/.config/agent-team/capacity.json
  mkdir -p "${file%/*}"
  echo '{"minor_share": "a third"}' >"$file"
  echo "not json" >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-timers run
  view
  local reason
  reason=$(jq -r '.problems[] | select(.key == "checkpoint") | .text | sub("^checkpoint failing since [^ ]+ \\(1 run\\): "; "")' <<<"$view")
  assert_equal "${#reason}" 150
  assert_equal "$reason" "T1 home: cannot push: $(printf 'x%.0s' {1..125})..."
  assert_equal "$(jq -r '.line | length' <<<"$view")" 500
  [[ $(jq -r .line <<<"$view") == *... ]]
  assert_equal "$(jq -r '.text | length' <<<"$view")" 500
}

@test "status says the last good run and the plain health line; a failed run moves the last run, never the last good run" {
  run_bin -0 team-timers run
  local good last
  good=$(jq -r .last_run.start "$record")
  run_bin -0 team-timers status --json
  jq -e --arg good "$good" '.last_good_run == $good and (.health | startswith("Health: ok - last checkpoint "))' <<<"$output"
  run_bin -0 team-timers status
  assert_equal "${lines[3]}" "last good run: $good"
  assert_contains "${lines[4]}" "health: ok - last checkpoint "

  git -C "${TEAM_HOME:?}" checkout -q --detach
  checkpoint_due
  run_bin -1 team-timers run
  last=$(tail -n 1 "$log" | cut -d' ' -f1)
  run_bin -0 team-timers status --json
  jq -e --arg good "$good" --arg last "$last" '.last_good_run == $good and .last_run == $last and $last >= $good
    and (.health | startswith("Health: checkpoint failing since "))' <<<"$output"

  # Off the lease: no health kept.
  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -0 team-timers status --json
  jq -e '.health == null' <<<"$output"
  run_bin -0 team-timers status
  assert_equal "${lines[4]}" "health: none kept here, since this machine does not hold the lease"
}

@test "a run stopped at the run limit is recorded as timed-out, and the run step's problem says so" {
  local hung=$BATS_TEST_TMPDIR/hung
  stub_script claude <<SH
[[ \$1 == agents ]] || exit 0
trap '' TERM
echo "\$\$" >>'$hung'
command -p sleep 300
SH
  TEAM_TIMERS_RUN_SECONDS=8 TEAM_TIMERS_KILL_SECONDS=1 run_bin -1 team-timers run
  assert_equal "$(jq -r .last_run.ended "$record")" timed-out
  view
  jq -e '.text | endswith("(1 run): timed out after 8 s")' <<<"$(problem_of step-run)"

  # teamd still reads the hung list, and whoever asks meanwhile gets that read's end, so a fresh
  # teamd stands in for the wait.
  rm "$STUB_FIXTURES/claude.sh"
  teamd_test_stop
  run_bin -0 team-timers run
  view
  jq -e '.ok' <<<"$view"
}

# The heartbeat ran an inbox step until teamd wrote waiting.md itself, and an uptime step until
# teamd ran the production checks; a record holding a retired step's last failure would keep that
# problem for good, since a step that does not run keeps its entry.
@test "a record holding a failing inbox or uptime step, which the heartbeat no longer runs, loses it at the next run" {
  run_bin -0 team-timers run
  date_record '.steps.inbox = {since: ago(30), runs: 2, reason: "cannot write waiting.md", more: 0, run: "old"}
    | .steps.uptime = {since: ago(30), runs: 2, reason: "this machine cannot reach the internet", more: 0, run: "old"}'
  view
  assert_equal "$(problem_of step-inbox | jq -r .key)" step-inbox
  assert_equal "$(problem_of step-uptime | jq -r .key)" step-uptime
  run_bin -0 team-timers run
  jq -e '.steps | has("inbox") or has("uptime") | not' "$record"
  view
  assert_equal "$view_status" 0
  assert_equal "$(problem_of step-inbox)" null
  assert_equal "$(problem_of step-uptime)" null
}

@test "the record is written before the alerts step, so the alerts and the steps after them read this run's, and again when the run ends" {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team-janitor"
  printf '#!/usr/bin/env bash\n[[ $1 != tmp ]] || cp "$HOME/.local/state/agent-team/health.json" "$HOME/at-tmp.json"\n' >"$CODE_CHECKOUT/bin/team-janitor"
  chmod +x "$CODE_CHECKOUT/bin/team-janitor"
  run_bin -0 team-timers run
  # At the tmp step, after the alerts: this run, still going, its checkpoint and ledger steps in.
  jq -e --slurpfile final "$record" '.last_run.start == $final[0].last_run.start
    and .last_run.ended == null and .last_run.end == null and .last_run.holding and .last_checkpoint != null
    and .ledger.count == 0' "$HOME/at-tmp.json"
  jq -e '.last_run.ended == "ok" and .last_run.end != null and .last_good_run == .last_run.start' "$record"
}

# The alerts: one post in #coordinator when a problem becomes alerting, nothing more while it
# stands, and an edit of that post when it ends. teamd posts them as notices of the health source
# through the test's door, and the stub Discord answers them (alerts_shown); the times in them are
# this machine's local hours and minutes.

# A UTC time as the heartbeat writes it in a post.
clock() {
  date -d "$1" +%H:%M
}

# The heartbeat log's alert lines, each without its time.
alert_lines() {
  grep ' alert: ' "$log" | cut -d' ' -f2- || true
}

# The failures log's lines, each without its time.
problems_logged() {
  cut -d' ' -f2- "$state/heartbeat-failures.log" 2>/dev/null || true
}

# The open alerts, the health notices teamd keeps, by key, as "<key> <message>" lines.
open_alerts() {
  "$REPO_ROOT/bin/team" notice list --json |
    jq -r '[.notices[] | select(.source == "health")] | sort_by(.key) | .[] | "\(.key) \(.message)"'
}

# The open alert <key>, as team notice list --json shows it, or null.
open_alert() {
  "$REPO_ROOT/bin/team" notice list --json | jq -c --arg key "$1" 'first(.notices[] | select(.source == "health" and .key == $key)) // null'
}

# Fail the checkpoint as a team home off its branch does, and make it due.
fail_checkpoint() {
  git -C "${TEAM_HOME:?}" checkout -q --detach
  checkpoint_due
}

@test "two failed checkpoint runs post one alert with the first failure line and the last good one; later failing runs post nothing; a good run edits it resolved; a later incident posts anew" {
  run_bin -0 team-timers run
  fail_checkpoint
  # One failed run posts nothing.
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown)" ""
  assert_equal "$(alert_lines)" ""

  checkpoint_due
  run_bin -1 team-timers run
  local since first more id good
  since=$(jq -r .steps.checkpoint.since "$record")
  # The last good checkpoint, which checkpoint_due dated 5 minutes back.
  good=$(jq -r .last_checkpoint "$record")
  first=$(jq -r .steps.checkpoint.reason "$record")
  more=$(jq -r .steps.checkpoint.more "$record")
  assert_equal "$first" "team home: not on a branch, so the records are not committed"
  assert_equal "$more" 1
  id=$(jq -r .id <<<"$(alerts_shown)")
  jq -e --arg text "Checkpoints are failing on home-pc since $(clock "$since") (2 runs): $first, and 1 more. Work since the last good one ($(clock "$good")) is on this machine only." \
    '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  assert_equal "$(alert_lines)" "alert: checkpoint: posted to #coordinator (message $id)"
  assert_equal "$(open_alerts)" "checkpoint $id"

  # A third and a fourth failing run post nothing more.
  checkpoint_due
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1
  assert_equal "$(alert_lines | wc -l)" 1

  # The next good checkpoint edits the message in place and posts nothing new.
  local posts
  posts=$(grep -c '^POST channels/[0-9]*/messages$' <(door_calls))
  git -C "${TEAM_HOME:?}" checkout -q dev
  checkpoint_due
  run_bin -0 team-timers run
  local text
  text=$(jq -r .content <<<"$(alerts_shown)")
  [[ $text =~ ^"Checkpoints are failing on home-pc since $(clock "$since") (2 runs): "[^$'\n']+$'\n'"-# Resolved at "[0-9]{2}:[0-9]{2}"."$ ]]
  assert_equal "$(grep -c '^POST channels/[0-9]*/messages$' <(door_calls))" "$posts"
  assert_contains "$(door_calls)" "PATCH channels/1562486564871995482/messages/$id"
  assert_equal "$(alert_lines | tail -n 1)" "alert: checkpoint: resolved (message $id edited)"
  assert_equal "$(open_alerts)" ""
  # A good run after it does nothing more.
  run_bin -0 team-timers run
  assert_equal "$(alert_lines | wc -l)" 2

  # A later incident posts a new message.
  fail_checkpoint
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 2
  [[ $(alerts_shown | tail -n 1 | jq -r .id) != "$id" ]]
  [[ $(alerts_shown | tail -n 1 | jq -r .content) == "Checkpoints are failing on home-pc since "*" (2 runs): "* ]]
}

@test "an alert the content scan refuses goes out as a fixed line, its resolved edit too, its text in the local withheld log alone" {
  run_bin -0 team-timers run
  # The checkpoint's failure line, which the alert carries, holds one of the owner's details.
  jq -n '{schema: "team-owner-details/1", details: [{id: "branch", kind: "text", value: "not on a branch"}]}' \
    >"$HOME/.config/agent-team/owner-details.json"
  fail_checkpoint
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  local id withheld='Heartbeat alert: its detail was withheld by the content scan (refused at owner:branch); see ~/.local/state/agent-team/withheld-alerts.log'
  id=$(jq -r .id <<<"$(alerts_shown)")
  assert_equal "$(jq -r .content <<<"$(alerts_shown)")" "$withheld"
  assert_equal "$(alert_lines)" "alert: checkpoint: posted to #coordinator (message $id)"
  assert_equal "$(grep -c ' scan: ' "$log")" 1
  assert_contains "$(grep ' scan: ' "$log")" "scan: withheld a post's text from #coordinator (refused at owner:branch); the full text is in ~/.local/state/agent-team/withheld-alerts.log"
  # The text reaches no curl call, and is in the withheld log, readable by its owner alone.
  run ! grep -qF 'not on a branch' "$STUB_CALLS/curl.log"
  grep -qF "Checkpoints are failing on home-pc" "$state/withheld-alerts.log"
  grep -qF 'not on a branch' "$state/withheld-alerts.log"
  assert_equal "$(stat -c %a "$state/withheld-alerts.log")" 600

  # The resolved edit is the fixed line with the resolved line under it.
  git -C "${TEAM_HOME:?}" checkout -q dev
  checkpoint_due
  run_bin -0 team-timers run
  [[ $(jq -r .content <<<"$(alerts_shown)") =~ ^"$withheld"$'\n'"-# Resolved at "[0-9]{2}:[0-9]{2}"."$ ]]
  assert_equal "$(alert_lines | tail -n 1)" "alert: checkpoint: resolved (message $id edited)"
  run ! grep -qF 'not on a branch' "$STUB_CALLS/curl.log"
}

@test "a last good checkpoint over 15 minutes old with no failure recorded posts the stale alert once, saying since when and why" {
  run_bin -0 team-timers run
  fake_checkpoint <<'SH'
echo "not due: the last checkpoint is recent"
SH
  touch -d '-16 minutes' "$state/last-checkpoint"
  local good
  good=$(date -u -r "$state/last-checkpoint" +%FT%TZ)
  run_bin -0 team-timers run
  jq -e --arg text "No good checkpoint on home-pc since $(clock "$good") (16 minutes): the checkpoint step did not run." \
    '.content == $text' <<<"$(alerts_shown)"
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1
}

@test "with no good checkpoint yet the stale alert says so, and its open alert keeps a null since" {
  run_bin -0 team-timers run
  fake_checkpoint <<'SH'
echo "not due: the last checkpoint is recent"
SH
  rm "$state/last-checkpoint"
  run_bin -0 team-timers run
  jq -e '.content == "No good checkpoint on home-pc yet: the checkpoint step did not run."' <<<"$(alerts_shown)"
  jq -e '.since == null and (.message | type) == "string"' <<<"$(open_alert checkpoint)"
}

@test "an alert post Discord refuses is logged in both logs and posted by the next run; an edit of a message that is gone is logged and closes the incident" {
  run_bin -0 team-timers run
  fail_checkpoint
  run_bin -1 team-timers run
  door_refuses POST
  checkpoint_due
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown)" ""
  # Refused at the judging before the quota step and again at the run's end.
  assert_equal "$(alert_lines)" "alert: checkpoint: the post to #coordinator failed (Discord failed POST channels/1562486564871995482/messages (503 Service Unavailable): Service Unavailable; nothing was posted); it is tried again next run
alert: checkpoint: the post to #coordinator failed (Discord failed POST channels/1562486564871995482/messages (503 Service Unavailable): Service Unavailable; nothing was posted); it is tried again next run"
  assert_equal "$(problems_logged | grep '^alert: ')" "$(alert_lines)"
  jq -e '.state == "open" and .posted == null and .message == null' <<<"$(open_alert checkpoint)"

  # The next run posts it, with its text of that run, from the incident's since.
  door_answers
  local since
  since=$(jq -r .since <<<"$(open_alert checkpoint)")
  checkpoint_due
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1
  [[ $(alerts_shown | jq -r .content) == "Checkpoints are failing on home-pc since $(clock "$since") (3 runs): "* ]]
  local id
  id=$(alerts_shown | jq -r .id)
  assert_equal "$(open_alerts)" "checkpoint $id"

  # The message is gone: the edit fails, is logged, and the incident is closed all the same.
  rm "$DISCORD_STUB_DIR/message-$DOOR_COORDINATOR-$id.json"
  git -C "${TEAM_HOME:?}" checkout -q dev
  checkpoint_due
  run_bin -0 team-timers run
  assert_equal "$(alert_lines | tail -n 1)" "alert: checkpoint: ended, but message $id could not be marked resolved (Discord has no such thing for PATCH channels/1562486564871995482/messages/$id (404): Unknown route); closed all the same"
  assert_equal "$(problems_logged | grep '^alert: ' | tail -n 1)" "$(alert_lines | tail -n 1)"
  assert_equal "$(open_alerts)" ""
  assert_equal "$(open_alert checkpoint)" null
  run_bin -0 team-timers run
  assert_equal "$(grep -c 'PATCH channels/[0-9]*/messages/'"$id" <(door_calls))" 1
}

@test "an alert whose post Discord refused, whose problem ends before the next run, is closed with no post and no edit" {
  run_bin -0 team-timers run
  fail_checkpoint
  run_bin -1 team-timers run
  door_refuses POST
  checkpoint_due
  run_bin -1 team-timers run
  jq -e '.state == "open"' <<<"$(open_alert checkpoint)"

  door_answers
  git -C "${TEAM_HOME:?}" checkout -q dev
  checkpoint_due
  run_bin -0 team-timers run
  assert_equal "$(alert_lines | tail -n 1)" "alert: checkpoint: ended before its post went through; closed"
  assert_equal "$(alerts_shown)" ""
  assert_equal "$(door_calls | grep -c '^PATCH ' || true)" 0
  assert_equal "$(open_alerts)" ""
}

@test "a ledger line no reader can parse posts the ledger alert in the same run, once, and resolves when the line is fixed" {
  local ledger=$TEAM_HOME/ledger.jsonl count
  printf '%s\n' "not json" '[1, 2]' >>"$ledger"
  count=$(wc -l <"$ledger")
  run_bin -1 team-timers run
  jq -e --arg text "ledger.jsonl on home-pc holds 2 lines no reader can parse (line $((count - 1)), $count), so every reader skips them: team-log --check names them." \
    '.content == $text' <<<"$(alerts_shown)"
  checkpoint_due
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1

  # The two lines are mended in place: the lease's anchor counts them, and the notice's own lines,
  # which teamd appended after them, stay.
  sed -e 's/^not json$/{}/' -e 's/^\[1, 2\]$/{}/' "$ledger" >"$ledger.new"
  mv "$ledger.new" "$ledger"
  checkpoint_due
  run_bin -0 team-timers run
  [[ $(alerts_shown | jq -r .content) == *$'\n'"-# Resolved at "??:??. ]]
  assert_equal "$(open_alerts)" ""
}

@test "an alert a run teamd did not start could not judge, the session list unreadable, is posted by the first run whose list reads" {
  local ledger=$TEAM_HOME/ledger.jsonl count
  printf '%s\n' "not json" >>"$ledger"
  count=$(wc -l <"$ledger")
  # A run teamd did not start: teamd places who calls team notice judge by the session list, which
  # cannot be read.
  stub_reply claude "claude: cannot reach the daemon" 1
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown)" ""
  assert_equal "$(alert_lines | sort -u)" "alert: cannot judge the alerts: claude agents --json failed: exit 1"
  assert_equal "$(open_alerts)" ""

  # The next round, five minutes on, reads the list afresh: teamd keeps a read 10 s, so a fresh
  # teamd stands in for the wait.
  stub_reply claude "$COORDINATOR"
  teamd_test_stop
  checkpoint_due
  run_bin -1 team-timers run
  jq -e --arg text "ledger.jsonl on home-pc holds 1 line no reader can parse (line $count), so every reader skips it: team-log --check names it." \
    '.content == $text' <<<"$(alerts_shown)"
  assert_equal "$(alert_lines | tail -n 1)" "alert: ledger: posted to #coordinator (message $(alerts_shown | jq -r .id))"
}

@test "teamd's own heartbeat has its alert posted while the session list cannot be read, the alert about that list included" {
  touch "$state/heartbeat-enabled"
  stub_reply claude "cannot reach the daemon" 1
  export TEAM_TIMERS_HEALTH_STEP_RUNS=2
  teamd_heartbeat
  assert_equal "$(alerts_shown)" ""
  teamd_heartbeat
  assert_equal "$(alert_lines | grep 'cannot judge' || true)" ""
  assert_contains "$(alerts_shown | jq -r .content)" \
    "The heartbeat's coordinator step has failed 2 runs in a row on home-pc"
  assert_contains "$(open_alerts)" "step-coordinator "

  # The same run started by anyone else is no heartbeat of teamd's: its caller has no name while the
  # list cannot be read, so nothing is judged.
  teamd_test_stop
  run_bin team-timers run
  assert_contains "$(alert_lines | tail -n 1)" "alert: cannot judge the alerts: claude agents --json failed"

  stub_reply claude "$COORDINATOR"
  teamd_heartbeat
  assert_equal "$(open_alerts)" ""
}

@test "a heartbeat run that outlives its teamd is the next teamd's heartbeat: no run is started beside it, and its alerts are judged" {
  local started tick
  touch "$state/heartbeat-enabled" "$BATS_TEST_TMPDIR/hold"
  # The session list cannot be read, and the heartbeat run's own read of it, its coordinator step,
  # waits while the hold is there, for at most that read's 30 s.
  stub_script claude <<'SH'
if [[ -n ${TEAM_HEARTBEAT_JOB:-} && -e $BATS_TEST_TMPDIR/hold ]]; then
  : >"$BATS_TEST_TMPDIR/held"
  for ((tick = 0; tick < 1200; tick++)); do
    [[ -e $BATS_TEST_TMPDIR/hold ]] || break
    command -p sleep 0.05
  done
fi
echo "cannot reach the daemon"
exit 1
SH
  TEAMD_TEST_HEARTBEAT=1 TEAMD_TEST_IDLE_EXIT=60 run_bin -0 team status
  for ((tick = 0; tick < 600; tick++)); do
    [[ ! -e $BATS_TEST_TMPDIR/held ]] || break
    pause 0.1
  done
  [[ -e $BATS_TEST_TMPDIR/held ]]
  started=$(heartbeats_started)

  teamd_test_stop
  TEAMD_TEST_HEARTBEAT=1 TEAMD_TEST_IDLE_EXIT=60 run_bin -0 team status
  assert_equal "$(heartbeats_started)" "$started"

  rm "$BATS_TEST_TMPDIR/hold"
  flock -w 60 "$state/heartbeat.lock" true
  jq -e '.last_run.end != null' "$record" >/dev/null
  assert_equal "$(alert_lines | grep 'cannot judge' || true)" ""
  assert_equal "$(grep -c 'another run is still going' "$log" || true)" 0
}

@test "a process under teamd's heartbeat that has left its kernel session, as every Claude session does, is not taken for the heartbeat" {
  touch "$state/heartbeat-enabled"
  stub_reply claude "cannot reach the daemon" 1
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  export CODE_CHECKOUT JUDGED=$BATS_TEST_TMPDIR/judged
  mkdir "$JUDGED"
  echo '[]' >"$JUDGED/problems.json"
  rm "$CODE_CHECKOUT/bin/team-timers"
  cat >"$CODE_CHECKOUT/bin/team-timers" <<'SH'
#!/usr/bin/env bash
# The first run alone judges: a run started at a five minute mark would empty the files being read.
[[ ! -e $JUDGED/inside ]] || exit 0
judge=("$(dirname "$0")/team" notice judge --source tmp --problems "$JUDGED/problems.json")
"${judge[@]}" >"$JUDGED/inside" 2>&1
echo "exit $?" >>"$JUDGED/inside"
# In a kernel session of its own, made by perl, since a Mac has no setsid command.
perl -MPOSIX -e 'if (my $pid = fork // die) { waitpid $pid, 0; exit $? >> 8 } setsid; exec @ARGV' \
  "${judge[@]}" >"$JUDGED/left" 2>&1
echo "exit $?" >>"$JUDGED/left"
SH
  chmod +x "$CODE_CHECKOUT/bin/team-timers"
  teamd_heartbeat
  assert_equal "$(tail -n 1 "$JUDGED/inside")" "exit 0"
  assert_contains "$(<"$JUDGED/left")" "claude agents --json failed"
  assert_equal "$(tail -n 1 "$JUDGED/left")" "exit 75"
}

@test "a step failing 12 runs in a row posts its alert once, 11 runs post nothing, and its first good run resolves it" {
  local file=$HOME/.config/agent-team/capacity.json
  mkdir -p "${file%/*}"
  echo '{"minor_share": "a third"}' >"$file"
  run_bin -1 team-timers run
  date_record '.steps.capacity.runs = 10 | .steps.level.runs = 10'
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown)" ""

  run_bin -1 team-timers run
  local since
  since=$(jq -r .steps.capacity.since "$record")
  assert_equal "$(alerts_shown | jq -r .content | head -n 1)" \
    "The heartbeat's capacity step has failed 12 runs in a row on home-pc, since $(clock "$since"): $file: minor_share must be a number above 0 and at most 1, not \"a third\"."
  # The level step reads the same file, so it alerts in the same run.
  assert_equal "$(open_alerts | cut -d' ' -f1 | sort | paste -sd ' ')" "step-capacity step-level"
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 2

  rm "$file"
  run_bin -0 team-timers run
  assert_equal "$(open_alerts)" ""
  assert_equal "$(alert_lines | grep -c ': resolved (message ')" 2
}

@test "offline, with the login refused and off the lease, no alert is posted or resolved, and an open one is judged again on the next holder run" {
  run_bin -0 team-timers run
  fail_checkpoint
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  local id
  id=$(alerts_shown | jq -r .id)
  # The checkpoint would now work, but no run here judges the alerts.
  git -C "${TEAM_HOME:?}" checkout -q dev
  local before
  before=$(alert_lines | wc -l)

  stub_sleep
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 team-timers run
  run_bin -75 team-timers run
  rm "$state/offline"
  git -C "${TEAM_HOME:?}" remote set-url origin "$(http_origin 403)"
  run_bin -1 team-timers run
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  assert_equal "$(alert_lines | wc -l)" "$before"
  assert_equal "$(open_alerts)" "checkpoint $id"
  [[ $(alerts_shown | jq -r .content) != *Resolved* ]]

  # The next holder run, in the same holding, judges it again: the checkpoint works, so it
  # resolves.
  checkpoint_due
  run_bin -0 team-timers run
  assert_equal "$(alert_lines | tail -n 1)" "alert: checkpoint: resolved (message $id edited)"
  assert_equal "$(open_alerts)" ""

  # Off the lease and fenced, a run judges nothing.
  fail_checkpoint
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  id=$(alerts_shown | tail -n 1 | jq -r .id)
  git -C "${TEAM_HOME:?}" checkout -q dev
  before=$(alert_lines | wc -l)
  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -0 team-timers run
  assert_equal "$(alert_lines | wc -l)" "$before"
  assert_equal "$(open_alerts)" "checkpoint $id"
  run -0 "$REPO_ROOT/bin/team" lease take
  echo '{"since": "2026-11-01T00:00:00Z"}' >"$state/fenced"
  run_bin team-timers run
  assert_equal "$(alert_lines | wc -l)" "$before"
  rm "$state/fenced"

  # The next holder run judges it again, in a new holding of the lease: it is closed with no edit.
  checkpoint_due
  run_bin -0 team-timers run
  assert_equal "$(alert_lines | tail -n 1)" \
    "alert: checkpoint: posted in an earlier holding of the lease, so it is closed without an edit (message $id)"
  assert_equal "$(edits_of "$id")" 0
  assert_equal "$(open_alerts)" ""
}

# Open the checkpoint alert in this holding of the lease, let laptop steal the lease and release
# it, and take it back here, as Daniel would after a steal: lease_round_trip
lease_round_trip() {
  run_bin -0 team-timers run
  fail_checkpoint
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  make_machine laptop
  steal_lease laptop home-pc
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease release
  run -0 "$REPO_ROOT/bin/team" lease take
}

# How many edits message <id> got.
edits_of() {
  door_calls | grep -c "^PATCH channels/[0-9]*/messages/$1$" || true
}

@test "an alert posted in an earlier holding of the lease whose problem has ended is closed with no edit when the lease returns" {
  lease_round_trip
  local id
  id=$(alerts_shown | jq -r .id)
  git -C "${TEAM_HOME:?}" checkout -q dev
  checkpoint_due
  run_bin -0 team-timers run
  assert_equal "$(edits_of "$id")" 0
  [[ $(alerts_shown | jq -r .content) != *Resolved* ]]
  assert_equal "$(alert_lines | tail -n 1)" \
    "alert: checkpoint: posted in an earlier holding of the lease, so it is closed without an edit (message $id)"
  assert_equal "$(problems_logged | grep -c '^alert: ')" 0
  assert_equal "$(alerts_shown | wc -l)" 1
  assert_equal "$(open_alerts)" ""
}

@test "an alert posted in an earlier holding of the lease whose problem still stands is closed with no edit and posted afresh when the lease returns" {
  lease_round_trip
  local id new
  id=$(alerts_shown | jq -r .id)
  checkpoint_due
  run_bin -1 team-timers run
  assert_equal "$(edits_of "$id")" 0
  assert_equal "$(alerts_shown | wc -l)" 2
  new=$(alerts_shown | tail -n 1 | jq -r .id)
  [[ $new != "$id" ]]
  [[ $(alerts_shown | tail -n 1 | jq -r .content) == "Checkpoints are failing on home-pc since "*" (3 runs): "* ]]
  assert_equal "$(alert_lines | tail -n 2)" \
    "alert: checkpoint: posted in an earlier holding of the lease, so it is closed without an edit (message $id)
alert: checkpoint: posted to #coordinator (message $new)"
  assert_equal "$(open_alerts)" "checkpoint $new"
  # The next run, in the same holding, posts nothing more.
  checkpoint_due
  run_bin -1 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 2
}

@test "a checkpoint alert is posted before the run's janitor step" {
  fake_checkpoint <<'SH'
echo "team-checkpoint: T1 home: cannot push: the remote hung up" >&2
exit 1
SH
  rm "$BATS_TEST_TMPDIR/code/bin/team-janitor"
  printf '#!/usr/bin/env bash\necho "the janitor ran"\n' >"$BATS_TEST_TMPDIR/code/bin/team-janitor"
  chmod +x "$BATS_TEST_TMPDIR/code/bin/team-janitor"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"heartbeat_janitor": true}' >"$HOME/.config/agent-team/stack.json"
  TEAM_TIMERS_HEALTH_RUNS=1 run_bin -1 team-timers run
  local alert janitor
  alert=$(grep -n ' alert: checkpoint: posted ' <<<"$output" | cut -d: -f1)
  janitor=$(grep -n ' janitor: the janitor ran$' <<<"$output" | cut -d: -f1)
  [[ -n $alert && -n $janitor ]]
  ((alert < janitor))
  assert_equal "$(alerts_shown | wc -l)" 1
}

@test "an alert mentions no one whatever its reason holds, and is cut to Discord's limit with room for its resolved line" {
  local long
  long=$(printf 'x%.0s' {1..3000})
  fake_checkpoint <<SH
echo "team-checkpoint: T1 home: cannot push: @everyone <@123> $long" >&2
exit 1
SH
  TEAM_TIMERS_HEALTH_RUNS=1 run_bin -1 team-timers run
  local shown
  shown=$(alerts_shown)
  jq -e '(.content | length) == 1978 and (.content | endswith("..."))' <<<"$shown"
  door_bodies POST | jq -se 'length == 1 and .[0].allowed_mentions == {parse: []}'

  rm "$BATS_TEST_TMPDIR/code/bin/team-checkpoint"
  cp "$REPO_ROOT/bin/team-checkpoint" "$BATS_TEST_TMPDIR/code/bin/team-checkpoint"
  checkpoint_due
  run_bin -0 team-timers run
  shown=$(alerts_shown)
  jq -e '(.content | length) == 2000' <<<"$shown"
  door_bodies PATCH | jq -se 'length == 1 and .[0].allowed_mentions == {parse: []}'
}

@test "a run that outlasts the stale minutes judges nothing at its end, so an open checkpoint alert is not resolved by the heartbeat problem it then sees" {
  run_bin -0 team-timers run
  fail_checkpoint
  run_bin -1 team-timers run
  checkpoint_due
  run_bin -1 team-timers run
  local id
  id=$(alerts_shown | jq -r .id)
  # A janitor that takes 4 s, with a run 3 s old counted as a heartbeat not running: at the run's
  # end the view says the heartbeat last ran too long ago, which says nothing of the checkpoint.
  fake_checkpoint <<'SH'
echo "team-checkpoint: team home: not on a branch, so the records are not committed" >&2
exit 1
SH
  rm "$BATS_TEST_TMPDIR/code/bin/team-janitor"
  printf '#!/usr/bin/env bash\ncommand -p sleep 4\n' >"$BATS_TEST_TMPDIR/code/bin/team-janitor"
  chmod +x "$BATS_TEST_TMPDIR/code/bin/team-janitor"
  mkdir -p "$HOME/.config/agent-team"
  echo '{"heartbeat_janitor": true}' >"$HOME/.config/agent-team/stack.json"
  TEAM_TIMERS_HEALTH_STALE_MINUTES=0.05 run_bin -1 team-timers run
  assert_equal "$(open_alerts)" "checkpoint $id"
  assert_equal "$(alert_lines | wc -l)" 1
}

# The coordinator step: one read of the live session list after the checkpoint and ledger steps,
# looking for a session named coordinator, as claude-coordinator does before it launches one.

# The heartbeat log's coordinator lines, each without its time.
coordinator_lines() {
  grep -E '^[^ ]+ coordinator: ' "$log" | cut -d' ' -f2- || true
}

# The live session list with no coordinator, a worker whose name merely holds the word, and the
# assistant.
no_coordinator() {
  stub_reply claude '[{"id": "a1b2c3d4", "name": "T5-coordinator-notes", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]'
}

# The live session list with the coordinator and no assistant, a worker whose name merely holds
# the word.
no_assistant() {
  stub_reply claude '[{"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a1b2c3d4", "name": "T5-assistant-notes", "status": "idle"}]'
}

@test "with a live coordinator and assistant the step logs nothing and the view has neither problem; the healthy line ends with both" {
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines)" ""
  view
  jq -e '.ok and .problems == [] and (.line | endswith(", coordinator live, assistant live"))
    and (.text | endswith(", coordinator live, assistant live"))' <<<"$view"
  jq -e '.coordinator == {live: true} and .assistant == {live: true}' "$record"
}

@test "no assistant session two runs in a row posts one alert with the command that starts one; later runs post nothing; the first run with one resolves it" {
  run_bin -0 team-timers run
  no_assistant
  # One run with none is the assistant problem, not alerting, and posts nothing.
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines)" "coordinator: no session named assistant is live; claude-assistant starts one"
  assert_contains "$(problems_logged)" "coordinator: no session named assistant is live; claude-assistant starts one"
  view
  assert_equal "$view_status" 1
  local since
  since=$(jq -r '.assistant.since' "$record")
  jq -e --arg since "$since" '. == {key: "assistant", since: $since, text: "no assistant session since \($since)",
    alerting: false, sweep: null}' <<<"$(problem_of assistant)"
  assert_equal "$(problem_of coordinator)" null
  assert_equal "$(alerts_shown)" ""

  # The second run in a row posts once, mentioning no one.
  run_bin -0 team-timers run
  view
  jq -e --arg since "$since" '.since == $since and .alerting and .sweep == null' <<<"$(problem_of assistant)"
  local id
  id=$(jq -r .id <<<"$(alerts_shown)")
  jq -e --arg text "No assistant session is live on home-pc since $(clock "$since"): your messages in #assistant go unread until one runs. Start it with claude-assistant." \
    '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  door_bodies POST | jq -se '.[-1].allowed_mentions == {parse: []}'
  assert_equal "$(alert_lines)" "alert: assistant: posted to #coordinator (message $id)"
  assert_equal "$(open_alerts)" "assistant $id"
  # It names no sweep kind, so the sweep raises nothing for it: only the worker, in no task of
  # the ledger, is a finding.
  run_bin -1 team-sweep --json
  jq -e 'map(.kind) == ["stray"]' <<<"$output"

  # Later runs post nothing more, and the line says since when: the alert's own ledger lines,
  # logged after the finding was first seen, are not the coordinator logging.
  jq -se --arg since "$since" 'any(.[]; .task == "team" and (.item // "" | startswith("notice/health/assistant")) and .ts > $since)' \
    "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1
  view
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: no assistant session since <t:$(date -d "$since" +%s):t>"

  # The first run that finds one edits the post resolved and clears the problem.
  stub_reply claude "$COORDINATOR"
  run_bin -0 team-timers run
  [[ $(jq -r .content <<<"$(alerts_shown)") =~ ^"No assistant session is live on home-pc since $(clock "$since"): "[^$'\n']+" Start it with claude-assistant."$'\n'"-# Resolved at "[0-9]{2}:[0-9]{2}"."$ ]]
  assert_equal "$(alert_lines | tail -n 1)" "alert: assistant: resolved (message $id edited)"
  assert_equal "$(open_alerts)" ""
  view
  jq -e '.ok' <<<"$view"
  assert_equal "$(coordinator_lines | wc -l)" 3
}

@test "with neither session live both problems stand, the coordinator's first, and an unreadable list keeps both as they were" {
  stub_reply claude '[]'
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines)" "coordinator: no session named coordinator is live; claude-coordinator starts one
coordinator: no session named assistant is live; claude-assistant starts one"
  view
  assert_equal "$(jq -c '[.problems[].key]' <<<"$view")" '["coordinator","assistant"]'
  next_list <<'SH'
echo "cannot reach the daemon" >&2
exit 1
SH
  run_bin -0 team-timers run
  jq -e '.coordinator.runs == 1 and .assistant.runs == 1' "$record"
  run_bin -0 team-timers run
  jq -e '.coordinator.runs == 2 and .assistant.runs == 2' "$record"
  assert_equal "$(open_alerts | cut -d' ' -f1 | paste -sd ' ')" "assistant coordinator"
}

@test "no coordinator session two runs in a row posts one alert with the command that starts one; later runs post nothing; the first run with one resolves it" {
  run_bin -0 team-timers run
  no_coordinator
  # One run with none is the coordinator problem, not alerting, and posts nothing.
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines)" "coordinator: no session named coordinator is live; claude-coordinator starts one"
  view
  assert_equal "$view_status" 1
  local since
  since=$(jq -r '.coordinator.since' "$record")
  jq -e --arg since "$since" '. == {key: "coordinator", since: $since, text: "no coordinator session since \($since)",
    alerting: false, sweep: null}' <<<"$(problem_of coordinator)"
  assert_equal "$(alerts_shown)" ""

  # The second run in a row posts once, mentioning no one.
  run_bin -0 team-timers run
  view
  jq -e --arg since "$since" '.since == $since and .alerting and .sweep == null' <<<"$(problem_of coordinator)"
  local id
  id=$(jq -r .id <<<"$(alerts_shown)")
  jq -e --arg text "No coordinator session is live on home-pc since $(clock "$since"): workers' reports and your messages go unread until one runs. Start it with claude-coordinator." \
    '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  door_bodies POST | jq -se '.[-1].allowed_mentions == {parse: []}'
  assert_equal "$(alert_lines)" "alert: coordinator: posted to #coordinator (message $id)"
  assert_equal "$(open_alerts)" "coordinator $id"
  # It names no sweep kind, so the sweep raises nothing for it: only the worker, in no task of
  # the ledger, is a finding.
  run_bin -1 team-sweep --json
  jq -e 'map(.kind) == ["stray"]' <<<"$output"

  # Later runs post nothing more, and the line says since when.
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1
  view
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: no coordinator session since <t:$(date -d "$since" +%s):t>"

  # The first run that finds one edits the post resolved and clears the problem.
  stub_reply claude "$COORDINATOR"
  run_bin -0 team-timers run
  [[ $(jq -r .content <<<"$(alerts_shown)") =~ ^"No coordinator session is live on home-pc since $(clock "$since"): "[^$'\n']+" Start it with claude-coordinator."$'\n'"-# Resolved at "[0-9]{2}:[0-9]{2}"."$ ]]
  assert_equal "$(alert_lines | tail -n 1)" "alert: coordinator: resolved (message $id edited)"
  assert_equal "$(open_alerts)" ""
  view
  jq -e '.ok' <<<"$view"
  assert_equal "$(coordinator_lines | wc -l)" 3
}

# Daniel's zone: the times in a post are their wall time, and " UTC" follows each when zone.json is
# bad.
@test "an alert's time is the wall time in Daniel's zone, and the UTC time with UTC after it when zone.json is bad" {
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-timers run
  no_coordinator
  run_bin -0 team-timers run
  run_bin -0 team-timers run
  local since
  since=$(jq -r '.coordinator.since' "$record")
  jq -e --arg text "No coordinator session is live on home-pc since $(TZ=Pacific/Kiritimati date -d "$since" +%H:%M): workers' reports and your messages go unread until one runs. Start it with claude-coordinator." \
    '.content == $text' <<<"$(alerts_shown)"
  # The line's own time is Daniel's too: the zone's, never the machine's UTC.
  [[ $(TZ=Pacific/Kiritimati date -d "$since" +%H:%M) != "$(clock "$since")" ]]

  # A bad zone.json: the UTC time, marked.
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  stub_reply claude "$COORDINATOR"
  run_bin -0 team-timers run
  no_coordinator
  run_bin -0 team-timers run
  run_bin -0 team-timers run
  since=$(jq -r '.coordinator.since' "$record")
  jq -e --arg text "No coordinator session is live on home-pc since $(TZ=UTC date -d "$since" +%H:%M) UTC: workers' reports and your messages go unread until one runs. Start it with claude-coordinator." \
    '.content == $text' <<<"$(alerts_shown)"
}

# Daniel's zone: an edit that resolves an alert ends with the wall time in Daniel's zone, whichever
# the machine's.
@test "an alert's resolved edit ends with Resolved at, the wall time in Daniel's zone" {
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-timers run
  no_coordinator
  run_bin -0 team-timers run
  run_bin -0 team-timers run
  stub_reply claude "$COORDINATOR"
  local before after text
  before=$(TZ=Pacific/Kiritimati date +%H:%M)
  run_bin -0 team-timers run
  after=$(TZ=Pacific/Kiritimati date +%H:%M)
  text=$(jq -r .content <<<"$(alerts_shown)")
  [[ $text == *$'\n'"-# Resolved at $before." || $text == *$'\n'"-# Resolved at $after." ]]
  [[ $(date -u +%H:%M) != "$after" ]]
}

# The next read of the session list only, the coordinator step's (the run's first), runs the bash
# read from stdin, which exits; every later call answers as stub_reply set it.
next_list() {
  cat >"$STUB_FIXTURES/next-list.sh"
  stub_script claude <<'SH'
if [[ $1 == agents && -e $STUB_FIXTURES/next-list.sh ]]; then
  mv "$STUB_FIXTURES/next-list.sh" "$STUB_FIXTURES/next-list.ran"
  source "$STUB_FIXTURES/next-list.ran"
fi
print_file "$STUB_FIXTURES/claude.out"
exit "$(cat "$STUB_FIXTURES/claude.status")"
SH
}

@test "a session list that cannot be read is the coordinator step failing: one failed line, nothing concluded, an open coordinator alert left open" {
  run_bin -0 team-timers run
  # With a coordinator last seen live, an unreadable list concludes nothing about it, and the run
  # still ends 0.
  next_list <<'SH'
echo "cannot reach the daemon" >&2
exit 1
SH
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines)" \
    "coordinator: failed: cannot read the live session list (claude agents --json): cannot reach the daemon"
  assert_contains "$(problems_logged)" "coordinator: failed: cannot read the live session list"
  view
  assert_equal "$(problem_of coordinator)" null
  jq -e '.alerting | not' <<<"$(problem_of step-coordinator)"
  assert_equal "$(alerts_shown)" ""
  jq -e '.coordinator == {live: true}' "$record"

  # With none for two runs and its alert open, an unreadable list leaves the alert open.
  no_coordinator
  run_bin -0 team-timers run
  run_bin -0 team-timers run
  local id runs
  id=$(jq -r .id <<<"$(alerts_shown)")
  runs=$(jq .coordinator.runs "$record")
  next_list <<'SH'
echo '{"not": "a list"}'
exit 0
SH
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines | tail -n 1)" \
    "coordinator: failed: cannot read the live session list (claude agents --json): it printed no JSON list"
  assert_equal "$(open_alerts)" "coordinator $id"
  assert_equal "$(alerts_shown | wc -l)" 1
  assert_equal "$(jq .coordinator.runs "$record")" "$runs"
  view
  jq -e '.alerting' <<<"$(problem_of coordinator)"

  # A list that never answers is stopped at the step's limit.
  next_list <<'SH'
sleep 30
exit 0
SH
  TEAM_TIMERS_FINISHED_CALL_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  assert_equal "$(coordinator_lines | tail -n 1)" \
    "coordinator: failed: cannot read the live session list (claude agents --json): timed out after 1 s"
  assert_equal "$(open_alerts)" "coordinator $id"
  jq -e '.steps.coordinator.runs == 2' "$record"
}

@test "off the lease, offline and fenced the coordinator step does not run, and the record keeps what the last holder run saw" {
  run_bin -0 team-timers run
  no_coordinator
  run_bin -0 team-timers run
  local seen
  seen=$(jq -c .coordinator "$record")
  run -0 "$REPO_ROOT/bin/team" lease release
  : >"$STUB_CALLS/claude.log"
  run_bin -0 team-timers run
  assert_equal "$(stub_calls claude)" ""
  stub_sleep
  run -0 "$REPO_ROOT/bin/team" lease take
  : >"$STUB_CALLS/claude.log"
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 team-timers run
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  rm "$state/offline"
  echo '{"since": "2026-11-01T00:00:00Z"}' >"$state/fenced"
  run_bin team-timers run
  # No run but the first looked (teamd's post of the offline notice reads the list for itself).
  assert_equal "$(coordinator_lines | wc -l)" 1
  assert_equal "$(jq -c .coordinator "$record")" "$seen"

  # Holding again, a record written before the take says nothing of the coordinator until the
  # first run of this holding looks.
  rm "$state/fenced"
  date_record '.written = ago(2)'
  view
  assert_equal "$(problem_of coordinator)" null
  date_lease_record --take 3
  view
  jq -e '.key == "coordinator"' <<<"$(problem_of coordinator)"
}

# The unattended findings: the coordinator step's team-sweep --json, each finding dated from the
# first run that saw it, and the alert once one has stood an hour with nothing logged since.

# The live session list with the coordinator, the assistant and a worker of a task the ledger does
# not hold, which the sweep finds stray at every look; STRAYS has two such workers.
STRAY='[{"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}, {"id": "9a9a9a9a", "name": "T9-builder", "status": "idle"}]'
STRAYS='[{"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}, {"id": "8a8a8a8a", "name": "T8-builder", "status": "idle"}, {"id": "9a9a9a9a", "name": "T9-builder", "status": "idle"}]'

# Append an event <event> to the ledger, logged <minutes> ago: log_event <minutes> <event>
log_event() {
  jq -cn --argjson m "$1" --arg event "$2" '{ts: (now - $m * 60 | floor | todate), task: "T1", event: $event}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# The time of the ledger's last line log_event wrote as someone attending.
last_logged() {
  jq -r 'select(.event == "ran") | .ts' "$TEAM_HOME/ledger.jsonl" | tail -n 1
}

# Append to the ledger, dated now, each line of stdin as teamd writes one: {event, ...}.
log_lines() {
  jq -c --arg ts "$(date -u +%FT%TZ)" '{ts: $ts, task: "team"} + .' >>"$TEAM_HOME/ledger.jsonl"
}

# The sweep's stray findings' texts, in its order, one a line.
stray_texts() {
  { "$REPO_ROOT/bin/team-sweep" --json || true; } | jq -r '.[] | select(.kind == "stray") | .text'
}

# Replace <script> with the bash read from stdin, in a code checkout of the test's own: a shared
# script that sources the body, kept at the checkout's top as the plain file it is.
fake_script() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  [[ -d $CODE_CHECKOUT/bin ]] || copy_bin "$CODE_CHECKOUT/bin"
  cat >"$CODE_CHECKOUT/$1.body"
  # shellcheck disable=SC2016  # the shared script expands $0, not this one
  printf '%s\n' '#!/usr/bin/env bash' 'source "${0%/bin/*}/${0##*/}.body"' | shared_make sourced-body
  ln -f "$BATS_RUN_TMPDIR/shared/sourced-body" "$CODE_CHECKOUT/bin/$1"
}

fake_sweep() {
  fake_script team-sweep
}

@test "a sweep finding seen at every run for an hour with nothing logged since posts one unattended alert; at 59 minutes nothing; later runs post nothing; its clearing resolves it" {
  stub_reply claude "$STRAY"
  log_event 0 ran
  run_bin -0 team-timers run
  local text
  text=$(stray_texts)
  date_ledger 120
  # First seen 59 minutes ago: nothing.
  date_record '.findings[].since = ago(59)'
  run_bin -0 team-timers run
  view
  assert_equal "$(problem_of unattended)" null
  assert_equal "$(alerts_shown)" ""

  # Past the hour, at every run, with nothing logged since: one post, mentioning no one.
  date_record '.findings[].since = ago(61)'
  run_bin -0 team-timers run
  view
  local since id
  since=$(jq -r '.findings[0].since' "$record")
  jq -e --arg since "$since" '. == {key: "unattended", since: $since,
    text: "the coordinator has left 1 finding unattended since \($since)", alerting: true, sweep: null}' <<<"$(problem_of unattended)"
  id=$(jq -r .id <<<"$(alerts_shown)")
  jq -e --arg text "The coordinator on home-pc has left 1 finding unattended for over an hour, with nothing logged since $(clock "$(last_logged)"): $text. It may be stalled: look at its session, and restart it with claude-coordinator if it is." \
    '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  door_bodies POST | jq -se '.[-1].allowed_mentions == {parse: []}'
  assert_equal "$(alert_lines)" "alert: unattended: posted to #coordinator (message $id)"
  # The heartbeat starts no coordinator: no claude call but the session lists.
  assert_equal "$(stub_calls claude | jq -sc 'map(select(. != ["agents", "--json"]))')" "[]"

  # What teamd logs of its own accord is no one attending: the digest's post, the inbox's own items,
  # an owe closed on its condition, a word read again, a report told, and a kind of line no table
  # here knows.
  log_lines <<'JSON'
{"event": "effect-claimed", "effect": "door-post", "target": "coordinator", "key": "inbox-1f"}
{"event": "effect-settled", "effect": "door-post", "target": "coordinator", "key": "inbox-1f", "outcome": "done"}
{"event": "inbox-posted", "place": "assistant", "messages": [], "items": []}
{"event": "item-opened", "item": "request/T1/ask/q1", "kind": "request", "owes": "daniel", "waits": "team", "text": "T1", "rule": "ask", "key": "ask T1 q1"}
{"event": "item-numbered", "item": "request/T1/ask/q1", "number": 1}
{"event": "item-closed", "item": "request/T1/ask/q1", "reason": "settled"}
{"event": "item-closed", "item": "request/T1/0a1b2c", "reason": "done", "note": "met: until task T1 closed"}
{"event": "effect-settled", "effect": "door-post", "target": "coordinator", "key": "post-1f", "outcome": "failed"}
{"event": "effect-claimed", "effect": "session-send", "target": "coordinator", "key": "r1"}
{"event": "word-deferred", "word": "w1", "reason": "unread"}
{"event": "teamd-tidied"}
JSON

  # Later runs post nothing more, and the line says since when.
  run_bin -0 team-timers run
  assert_equal "$(open_alerts)" "unattended $id"
  assert_equal "$(alerts_shown | wc -l)" 1
  view
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: the coordinator has left 1 finding unattended since <t:$(date -d "$since" +%s):t>"

  # The finding clears: the post is edited resolved.
  stub_reply claude "$COORDINATOR"
  run_bin -0 team-timers run
  [[ $(jq -r .content <<<"$(alerts_shown)") =~ ^"The coordinator on home-pc has left 1 finding unattended "[^$'\n']+$'\n'"-# Resolved at "[0-9]{2}:[0-9]{2}"."$ ]]
  assert_equal "$(alert_lines | tail -n 1)" "alert: unattended: resolved (message $id edited)"
  assert_equal "$(open_alerts)" ""
  view
  jq -e '.ok' <<<"$view"
}

@test "several unattended findings are counted, the first quoted with how many more; an event logged since posts nothing, a denied alone is none, and one logged after the post resolves it" {
  stub_reply claude "$STRAYS"
  log_event 0 ran
  run_bin -0 team-timers run
  local first
  first=$(stray_texts | head -n 1)
  date_record '.findings[].since = ago(61)'
  # An event logged since the findings were first seen: nothing.
  date_ledger 120
  log_event 30 ran
  run_bin -0 team-timers run
  view
  assert_equal "$(problem_of unattended)" null
  assert_equal "$(alerts_shown)" ""

  # With nothing logged since but a denied, both are counted in one post.
  date_ledger 120
  log_event 0 denied
  run_bin -0 team-timers run
  view
  jq -e '.text | startswith("the coordinator has left 2 findings unattended since ")' <<<"$(problem_of unattended)"
  assert_equal "$(jq -r .content <<<"$(alerts_shown)")" \
    "The coordinator on home-pc has left 2 findings unattended for over an hour, with nothing logged since $(clock "$(last_logged)"): $first; and 1 more. It may be stalled: look at its session, and restart it with claude-coordinator if it is."

  # An event logged now ends it while the findings stand.
  log_event 0 ran
  run_bin -0 team-timers run
  [[ $(jq -r .content <<<"$(alerts_shown)") == *$'\n'"-# Resolved at "[0-9][0-9]:[0-9][0-9]. ]]
  assert_equal "$(alerts_shown | wc -l)" 1
  assert_equal "$(open_alerts)" ""
  view
  assert_equal "$(problem_of unattended)" null
}

@test "each way someone attends counts as logged: a command's or a report's event, an owe opened, done or renewed, a post and an ask; no contract kind is left unplaced" {
  scan() { jq -nR 'include "health"; include "ledger"; include "upcast"; ledger_scan(is_week_stop) | .last_event' -L "$REPO_ROOT/bin/lib"; }
  local line
  while IFS= read -r line; do
    assert_equal "$line $(jq -c '{ts: "t"} + .' <<<"$line" | scan)" "$line \"t\""
  done <<'JSON'
{"task": "T1", "event": "launch"}
{"task": "T1", "event": "done"}
{"task": "team", "event": "queue-reviewed"}
{"task": "T1", "event": "answered"}
{"task": "team", "event": "item-opened", "item": "request/team/0a1b2c", "kind": "request", "owes": "coordinator", "waits": "daniel"}
{"task": "team", "event": "item-closed", "item": "request/team/0a1b2c", "reason": "done"}
{"task": "T1", "event": "effect-claimed", "effect": "door-post", "target": "coordinator", "key": "post-1f"}
{"task": "T1", "event": "effect-claimed", "effect": "door-post", "target": "coordinator", "key": "ask-1f"}
{"task": "team", "event": "proposal-approved", "proposal": "a-slug", "by": "coordinator"}
{"task": "T1", "event": "finding-triaged", "finding": "T1/2026-12-10T09:30:00Z/3", "fate": "drop"}
{"task": "T1", "event": "ruling", "on": "plan", "level": "minor", "what": "a", "why": "b", "cost": "c"}
{"task": "team", "event": "proposal-dropped", "proposal": "a-slug", "reason": "done elsewhere"}
{"task": "T1", "event": "paused", "cause": "limit", "reason": "the 5-hour limit"}
{"task": "T1", "event": "resumed", "id": "paused-1"}
JSON
  # What teamd writes of its own accord, a rule's approval, an expiry, the findings beat's drop and
  # an opening, which the heartbeat's tidy logs in the same shape as team queue take, is no one
  # attending; nor is a to-do's opening or its close, which is the day list's, not an owe.
  while IFS= read -r line; do
    assert_equal "$line $(jq -c '{ts: "t"} + .' <<<"$line" | scan)" "$line null"
  done <<'JSON'
{"task": "team", "event": "proposal-approved", "proposal": "a-slug", "by": "rule"}
{"task": "team", "event": "proposal-expired", "proposal": "a-slug"}
{"task": "team", "event": "proposal-dropped", "proposal": "a-slug", "reason": "its findings were all let go or expired"}
{"task": "T1", "event": "proposal-opened", "proposal": "a-slug"}
{"task": "team", "event": "item-opened", "item": "todo/20261214T080000Z-a1b2c3", "kind": "todo", "owes": "daniel", "waits": "daniel", "text": "pay the bill", "since": "2026-12-14"}
{"task": "team", "event": "item-closed", "item": "todo/20261214T080000Z-a1b2c3", "reason": "done"}
{"task": "T1", "event": "paused", "cause": "limit", "since": "t", "reason": "the week's usage ran out at t; it resets later"}
{"task": "T1", "event": "resumed", "id": "paused-1", "week_back": true}
JSON
  # The findings beat's reason is team-core's findings::DROPPED, which health.jq matches by its
  # words.
  grep -qxF 'pub const DROPPED: &str = "its findings were all let go or expired";' \
    "$REPO_ROOT/crates/team-core/src/findings.rs"
  # A kind the contract gains is placed here or among the attending kinds, so neither is forgotten.
  assert_equal "$(jq -rn 'include "health"; input.kinds | keys - health_attending | join(" ")' -L "$REPO_ROOT/bin/lib" \
    "$REPO_ROOT/bin/lib/ledger-contract.json")" \
    "consult-cited consulted denied effect-claimed effect-settled finding-expired inbox-posted item-closed item-expired item-numbered item-opened item-reminded item-surfaced merge-breaker-tripped merge-preapproval-withdrawn merge-preapproved merge-standing merge-standing-withdrawn merge-word-refused paused preference proposal-approved proposal-dropped proposal-expired proposal-opened resumed setting word-confirmed word-deferred word-voided"
}

@test "the heartbeat ending its own stop park is no one attending: the finding stays unattended on the next run" {
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  # A task with the stop park an earlier run logged, the whole ledger older than the finding.
  log_lines <<'JSON'
{"task": "T1", "event": "opened", "project": "proj", "path": "bug", "type": "fix", "title": "X", "branch": "fix/T1-x", "base": "dev", "base_sha": "0000000000000000000000000000000000000000", "worktree": "/w/T1"}
{"task": "T1", "event": "paused", "cause": "limit", "since": "2026-12-20T00:00:00Z", "reason": "the week's usage ran out at 2026-12-20T00:00:00Z; it resets later"}
JSON
  date_ledger 120
  date_record '.findings[].since = ago(61)'
  jq -cn --arg at "$(date -u +%FT%TZ)" --arg resets "$(date -u -d '+3 days' +%FT%TZ)" \
    '{at: $at, ok: true, why: null, reading: {at: $at, machine: "home-pc", source: "usage",
      windows: {seven_day: {used: 67, resets_at: $resets}}, models: []}}' >"$state/quota-usage.json"

  run_bin -0 team-timers run
  assert_equal "$(jq -r 'select(.event == "resumed") | "\(.task) \(.id)"' "$TEAM_HOME/ledger.jsonl")" "T1 paused-1"

  run_bin -0 team-timers run
  view
  jq -e '.text | startswith("the coordinator has left ")' <<<"$(problem_of unattended)"
}

@test "a finding that cleared for one run is dated from its return, and none is unattended while no coordinator is live, which the coordinator alert says" {
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  date_ledger 120
  date_record '.findings[].since = ago(61)'
  stub_reply claude "$COORDINATOR"
  run_bin -0 team-timers run
  jq -e '.findings == []' "$record"
  local back
  back=$(date -u +%FT%TZ)
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  jq -e --arg back "$back" '(.findings | length) == 1 and .findings[0].since >= $back' "$record"
  view
  assert_equal "$(problem_of unattended)" null

  # With no coordinator live, an hour-old finding is the coordinator problem only.
  stub_reply claude '[{"id": "9a9a9a9a", "name": "T9-builder", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]'
  run_bin -0 team-timers run
  date_record '.findings[].since = ago(61)'
  run_bin -0 team-timers run
  view
  assert_equal "$(problem_of unattended)" null
  jq -e '.alerting' <<<"$(problem_of coordinator)"
  assert_equal "$(alerts_shown | wc -l)" 1
  jq -e '.content | startswith("No coordinator session is live on home-pc")' <<<"$(alerts_shown)"
  assert_equal "$(open_alerts | cut -d' ' -f1)" coordinator
}

@test "a sweep that cannot run is the coordinator step failing with its reason, one line a run, keeping the findings seen and posting no unattended alert" {
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  date_record '.findings[].since = ago(30)'
  local seen
  seen=$(jq -c .findings "$record")
  fake_sweep <<'SH'
echo "team-sweep: cannot read the live session list: the daemon is down" >&2
exit 1
SH
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines)" \
    "coordinator: failed: cannot run the sweep (team-sweep --json): cannot read the live session list: the daemon is down"
  assert_contains "$(problems_logged)" "coordinator: failed: cannot run the sweep (team-sweep --json): cannot read"
  assert_equal "$(jq -c .findings "$record")" "$seen"
  view
  jq -e '.alerting | not' <<<"$(problem_of step-coordinator)"
  assert_equal "$(problem_of unattended)" null

  fake_sweep <<'SH'
echo '{"not": "a list"}'
SH
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines | tail -n 1)" "coordinator: failed: cannot run the sweep (team-sweep --json): it printed no JSON list"
  fake_sweep <<'SH'
exit 1
SH
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines | tail -n 1)" "coordinator: failed: cannot run the sweep (team-sweep --json): team-sweep exited 1 with no JSON list"
  fake_sweep <<'SH'
sleep 30
SH
  TEAM_TIMERS_COORDINATOR_SWEEP_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  assert_equal "$(coordinator_lines | tail -n 1)" "coordinator: failed: cannot run the sweep (team-sweep --json): timed out after 1 s"
  assert_equal "$(coordinator_lines | wc -l)" 4
  jq -e '.steps.coordinator.runs == 4' "$record"
  assert_equal "$(jq -c .findings "$record")" "$seen"
  assert_equal "$(alerts_shown)" ""
}

@test "a finding is unattended only when seen at every run: a run whose sweep failed starts it again, so an hour of failed looks posts no unattended alert" {
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  date_ledger 120
  date_record '.findings[].since = ago(61)'
  fake_sweep <<'SH'
echo "team-sweep: cannot read the live session list: the daemon is down" >&2
exit 1
SH
  run_bin -0 team-timers run
  assert_equal "$(coordinator_lines)" \
    "coordinator: failed: cannot run the sweep (team-sweep --json): cannot read the live session list: the daemon is down"
  view
  assert_equal "$(problem_of unattended)" null
  assert_equal "$(alerts_shown)" ""

  # The sweep runs again: the finding is dated from this look, not from the one before the failure.
  rm -f "$CODE_CHECKOUT/bin/team-sweep"
  cp "$REPO_ROOT/bin/team-sweep" "$CODE_CHECKOUT/bin/team-sweep"
  local back
  back=$(date -u +%FT%TZ)
  run_bin -0 team-timers run
  jq -e --arg back "$back" '(.findings | length) == 1 and .findings[0].since >= $back' "$record"
  view
  assert_equal "$(problem_of unattended)" null
  assert_equal "$(alerts_shown)" ""
}

@test "a finding is unattended only when seen at every run: after a sleep longer than the stale minutes, the first look dates it anew and posts nothing" {
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  date_ledger 120
  # The machine slept for over an hour after that run, the coordinator with it.
  date_record '.findings[].since = ago(61) | .last_run.start = ago(61) | .last_run.end = ago(61)
    | if has("findings_at") then .findings_at = ago(61) else . end'
  date_lease_record 61
  local back
  back=$(date -u +%FT%TZ)
  # Read before the first run after waking, the view says nothing of it either.
  view
  assert_equal "$(problem_of unattended)" null
  run_bin -0 team-timers run
  # The sweep also saw the old record's stale heartbeat, a checkpoint-stale finding of its own.
  jq -e --arg back "$back" '[.findings[] | select(.kind == "stray")] | length == 1 and .[0].since >= $back' "$record"
  view
  assert_equal "$(problem_of unattended)" null
  assert_equal "$(alerts_shown)" ""
}

@test "a finding first seen ahead of the clock is dated anew, and an event logged ahead of it is not one logged since" {
  stub_reply claude "$STRAY"
  log_event 0 ran
  run_bin -0 team-timers run
  # The clock was put back 8 hours since: the finding's first sighting, the last look, the last run
  # and the ledger's last event are all ahead of it.
  date_ledger -480
  date_record '.findings[].since = ago(-480) | .findings_at = ago(-480) | .last_run.start = ago(-480) | .last_run.end = ago(-480)'
  local back
  back=$(date -u +%FT%TZ)
  run_bin -0 team-timers run
  jq -e --arg back "$back" '[.findings[] | select(.kind == "stray")]
    | length == 1 and .[0].since >= $back and .[0].since <= (now | todate)' "$record"

  # An hour on, with nothing more logged, it is unattended.
  date_record '.findings[].since = ago(61)'
  run_bin -0 team-timers run
  view
  jq -e '.alerting' <<<"$(problem_of unattended)"
  local since
  since=$(jq -r .since <<<"$(problem_of unattended)")
  assert_contains "$(alerts_shown | jq -r .content)" "with nothing logged since $(clock "$since"): "
}

@test "a clock put back dates every finding anew, one first seen before the new time too, so nothing logged before the step reads as left unattended" {
  stub_reply claude "$STRAY"
  log_event 0 ran
  run_bin -0 team-timers run
  # The finding was first seen 10 hours before the clock was put back 8 hours, so it is 2 hours old
  # on the new clock, while the last look, the last run and the ledger's last event are ahead of it.
  date_ledger -480
  date_record '.findings[].since = ago(120) | .findings_at = ago(-480) | .last_run.start = ago(-480) | .last_run.end = ago(-480)'
  local back
  back=$(date -u +%FT%TZ)
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown)" ""
  jq -e --arg back "$back" '[.findings[] | select(.kind == "stray")] | length == 1 and .[0].since >= $back' "$record"
  view
  assert_equal "$(problem_of unattended)" null
}

@test "a newly read event stamped ahead dates every finding anew, though the last look is not ahead, and they age again from there" {
  stub_reply claude "$STRAY"
  log_event 0 ran
  run_bin -0 team-timers run
  # An event was logged after the last look, then the clock was put back by less than the time since
  # that look: the look and the last run stay behind the new time, and the event is 3 minutes ahead.
  date_ledger -3
  date_record '.findings[].since = ago(120) | .findings_at = ago(2) | .last_run.start = ago(2) | .last_run.end = ago(2)'
  local back
  back=$(date -u +%FT%TZ)
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown)" ""
  jq -e --arg back "$back" '[.findings[] | select(.kind == "stray")] | length == 1 and .[0].since >= $back' "$record"
  view
  assert_equal "$(problem_of unattended)" null

  # The next run reads the same event, so the finding keeps its time: an hour on, it is unattended.
  date_record '.findings[].since = ago(61)'
  run_bin -0 team-timers run
  view
  jq -e '.alerting' <<<"$(problem_of unattended)"
}

@test "a finding seen by a long run and by the next is still aged: only a run that starts over the stale minutes after the last ended dates it anew" {
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  date_ledger 120
  # The run before took 18 minutes: it looked 20 minutes ago and ended 2 minutes ago, missing no
  # slot.
  date_record '.findings[].since = ago(61) | .findings_at = ago(20) | .last_run.start = ago(20) | .last_run.end = ago(2)'
  run_bin -0 team-timers run
  view
  jq -e '.alerting' <<<"$(problem_of unattended)"
  assert_equal "$(alerts_shown | wc -l)" 1
  jq -e '.content | startswith("The coordinator on home-pc has left 1 finding unattended for over an hour")' <<<"$(alerts_shown)"
}

# The full cores: the capacity step's team-capacity load --json, kept in the record as cores, and
# the alert once they have been full for an hour. The sandbox's load file says what the machine's
# load is, on its 12 cores.

# The load file holding <load> as the machine's averages, 24 being 2 per core and so full.
load_is() {
  echo "$1 $1 $1 1/200 4242" >"$TEAM_LOADAVG"
}

# The stored readings: one every 10 minutes from <minutes> ago to 10 ago, each with the 5-minute
# load <load> on 12 cores.
stored_loads() {
  mkdir -p "$state/capacity"
  jq -cn --argjson first "$1" --argjson five "$2" 'range($first; 0; -10)
    | {at: (now - . * 60 | floor | todate), os: "linux", cpu: null, load: {five: $five, cpus: 12},
       memory: {total: 34359738368, available: 25769803776, team: 0, others: 8589934592}}' \
    >"$state/capacity/readings.jsonl"
}

# A code checkout of the test's own whose team-capacity, the shared stub, logs each call
# (stub_calls team-capacity) and runs the Bash read from stdin before the real one.
fake_capacity() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  [[ -d $CODE_CHECKOUT/bin ]] || copy_bin "$CODE_CHECKOUT/bin"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-capacity"
  { cat; echo "exec '$REPO_ROOT/bin/team-capacity' \"\$@\""; } | stub_script team-capacity
}

@test "each capacity step keeps the cores as team-capacity load reads them, logging nothing; a run with no such read keeps the record's" {
  run_bin -0 team-timers run
  jq -e '.cores | (.at | type) == "string" and del(.at) == {full: false, since: null, why: null,
    says: "load 6 on 12 cores over 5 minutes, 0.5 per core; new work waits at 1.5 or more"}' "$record"
  jq -e '.allowance_wait == null' "$record"
  assert_equal "$(grep -c ' capacity: ' "$log" || true)" 0

  load_is 24
  run_bin -0 team-timers run
  jq -e '.cores.full and .cores.why == "machine"
    and (.cores.says | startswith("the machine'\''s cores are full"))' "$record"

  # A sample that fails reads no load, and off the lease the step does not run: both keep it.
  local kept file=$HOME/.config/agent-team/capacity.json
  kept=$(jq -c .cores "$record")
  load_is 6
  mkdir -p "${file%/*}"
  echo '{"minor_share": "a third"}' >"$file"
  fake_capacity </dev/null
  run_bin -1 team-timers run
  assert_equal "$(jq -c .cores "$record")" "$kept"
  assert_contains "$(stub_calls team-capacity)" '["sample"]'
  assert_equal "$(stub_calls team-capacity | grep -c '"load"' || true)" 0
  rm "$file"
  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -0 team-timers run
  assert_equal "$(jq -c .cores "$record")" "$kept"
}

@test "a load read that fails, prints no load or hangs fails the capacity step with its reason, keeping the record's cores" {
  run_bin -0 team-timers run
  local kept
  kept=$(jq -c .cores "$record")
  fails_with() {
    run_bin -1 team-timers run
    assert_equal "$(grep ' capacity: ' <<<"$output" | cut -d' ' -f2-)" "capacity: failed: $1"
    assert_equal "$(jq -r .steps.capacity.reason "$record")" "$1"
    assert_equal "$(jq -c .cores "$record")" "$kept"
  }
  fake_capacity <<'EOF2'
[[ $1 != load ]] || { echo "team-capacity: capacity.json is broken" >&2; exit 1; }
EOF2
  fails_with "capacity.json is broken"
  # The load is read between the sample and the place, which still runs after a read that failed.
  assert_equal "$(stub_calls team-capacity | grep -E '^\["(sample|load|place)"' | head -n 3)" \
    $'["sample"]\n["load","--json"]\n["place","--quiet"]'
  fake_capacity <<'EOF2'
[[ $1 != load ]] || exit 0
EOF2
  fails_with "team-capacity load --json printed no load"
  fake_capacity <<'EOF2'
[[ $1 != load ]] || exec sleep 60
EOF2
  TEAM_TIMERS_CAPACITY_SECONDS=10 fails_with "timed out after 10 s"
}

@test "cores full for an hour post one alert, mentioning the figure's file; it resolves once they are not full, or the load can no longer be read" {
  load_is 24
  stored_loads 70 24
  run_bin -0 team-timers run
  local since says id
  since=$(jq -r .cores.since "$record")
  says=$(jq -r .cores.says "$record")
  assert_equal "$since" "$(head -n 1 "$state/capacity/readings.jsonl" | jq -r .at)"
  assert_equal "$says" "the machine's cores are full since $(clock "$since"): load 24 on 12 cores over 5 minutes, 2 per core, and new work waits at 1.5 or more"
  id=$(jq -r .id <<<"$(alerts_shown)")
  jq -e --arg text "The cores on home-pc have been full since $(clock "$since"), so new tasks and stowed ones wait while the work in flight goes on: $says. To let more in, raise load_per_core in ~/.config/agent-team/capacity.json on home-pc." \
    '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  assert_equal "$(alert_lines)" "alert: cores: posted to #coordinator (message $id)"

  # Later runs post nothing more; the view says since when, and the sweep finds nothing in it.
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1
  view
  jq -e --arg since "$since" '. == {key: "cores", since: $since,
    text: "the cores have been full since \($since)", alerting: true, sweep: null}' <<<"$(problem_of cores)"
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: the cores have been full since <t:$(date -d "$since" +%s):t>"
  run "$REPO_ROOT/bin/team-sweep" --json
  jq -e 'type == "array" and all(.[]; .kind != "health")' <<<"$output"

  # A run that comes over a minute after the newest reading stores one, of the low load.
  jq -c '.at |= (fromdateiso8601 - 61 | todate)' "$state/capacity/readings.jsonl" >"$state/capacity/readings.new"
  mv "$state/capacity/readings.new" "$state/capacity/readings.jsonl"
  load_is 6
  run_bin -0 team-timers run
  [[ $(jq -r .content <<<"$(alerts_shown)") == *$'\n'"-# Resolved at "[0-9][0-9]:[0-9][0-9]. ]]
  assert_equal "$(alert_lines | tail -n 1)" "alert: cores: resolved (message $id edited)"
  assert_equal "$(open_alerts)" ""

  # Full again is a later incident, and a load that can no longer be read ends that one too.
  load_is 24
  stored_loads 70 24
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 2
  rm "$TEAM_LOADAVG"
  run_bin -0 team-timers run
  assert_equal "$(open_alerts)" ""
  jq -e '.cores.full == false and (.cores.says | startswith("the load average could not be read ("))' "$record"
}

@test "the cores problem needs 60 minutes of full cores, read at most 15 minutes ago and not ahead, in this holding of the lease" {
  run_bin -0 team-timers run
  # raised <jq filter on the record> <true or false>
  raised() {
    date_record ".cores = {at: ago(0), full: true, since: ago(61), says: \"full\"} | $1"
    view
    assert_equal "$1 $(problem_of cores | jq '. != null')" "$1 $2"
  }
  raised . true
  raised '.cores.since = ago(59)' false
  raised '.cores.since = ago(60)' true
  raised '.cores.since = null' false
  raised '.cores.full = false' false
  raised '.cores.at = ago(14)' true
  raised '.cores.at = ago(16)' false
  raised '.cores.at = ago(-2)' false
  raised 'del(.cores)' false
  jq -e '.ok' <<<"$view"
  # A record written before the team's base was judged says no why, sessions open or wait for
  # allowance: its cores are the machine's, and nothing else is raised.
  raised 'del(.cores.why, .cores.open, .allowance_wait)' true
  assert_regex "$(jq -r .line <<<"$view")" '^\*\*Health\*\*: the cores have been full since <t:[0-9]+:t>$'
  TEAM_TIMERS_HEALTH_CORES_MINUTES=30 raised '.cores.since = ago(31)' true
  TEAM_TIMERS_HEALTH_CORES_MINUTES=30 raised '.cores.since = ago(29)' false

  # It comes after the unattended findings and before a failing step.
  raised '.findings = [{key: "T9/stray/x", since: ago(61), text: "stray"}] | .findings_at = ago(0)
    | .ledger.last_event = null | .steps.queue = {since: ago(1), runs: 1, reason: "r", run: "r"}' true
  assert_equal "$(jq -r '[.problems[].key] | join(" ")' <<<"$view")" "unattended cores step-queue"

  # A record from before this holding says nothing of the cores.
  date_lease_record --take 10
  raised '.written = ago(30)' false
  raised '.written = ago(0)' true
}

# team-capacity load --json printing <object>, a jq program over `now`, and nothing else.
load_prints() {
  jq -cn "$1" >"$BATS_TEST_TMPDIR/load.json"
  fake_capacity <<EOF
[[ \$1 != load ]] || exec cat '$BATS_TEST_TMPDIR/load.json'
EOF
}

# A load read where nothing is full and, with <says>, a run has waited an hour for CPU allowance,
# else none has.
waited_read() {
  local wait=null
  [[ -z ${1:-} ]] || wait="{run: \"r1\", says: \"$1\"}"
  load_prints "{full: false, since: null, says: \"ok\", why: null, allowance_wait: $wait}"
}

@test "a run that has waited an hour for CPU allowance posts one alert with the tasks to stow, and again only after an hour with no such wait" {
  local says="a run has waited 61 min for the CPU allowance: suite (test) of T9; the tasks to stow, planning first: T5 (planning), T2 (building); nothing was stowed" id since
  waited_read "$says"
  run_bin -0 team-timers run
  id=$(jq -r .id <<<"$(alerts_shown)")
  jq -e --arg text "On home-pc $says." '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  assert_equal "$(alert_lines)" "alert: allowance: posted to #coordinator (message $id)"
  since=$(jq -r .allowance_wait.since "$record")
  view
  assert_equal "$(problem_of allowance | jq -r .sweep)" health
  run "$REPO_ROOT/bin/team-sweep" --json
  jq -e 'any(.[]; .kind == "health" and (.text | contains("the tasks to stow, planning first: T5 (planning), T2 (building)")))' <<<"$output"

  # With the wait over, the alert stands and the sweep has nothing; a wait again is the same one.
  waited_read ""
  run_bin -0 team-timers run
  view
  assert_equal "$(problem_of allowance | jq -c '[.alerting, .sweep]')" '[true,null]'
  waited_read "$says"
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1
  assert_equal "$(jq -r .allowance_wait.since "$record")" "$since"

  date_record '.allowance_wait |= (.since = ago(70) | .last = ago(61))'
  waited_read ""
  run_bin -0 team-timers run
  assert_equal "$(open_alerts)" ""
  assert_equal "$(alert_lines | tail -n 1)" "alert: allowance: resolved (message $id edited)"
  waited_read "$says"
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 2
}

@test "the allowance problem needs a wait seen within the hour, read at most 15 minutes ago, in this holding of the lease" {
  run_bin -0 team-timers run
  # raised <jq filter on the record> <true or false>
  raised() {
    date_record ".allowance_wait = {at: ago(0), waiting: true, since: ago(5), last: ago(0), says: \"waited\"} | $1"
    view
    assert_equal "$1 $(problem_of allowance | jq '. != null')" "$1 $2"
  }
  raised . true
  raised '.allowance_wait.last = ago(59)' true
  raised '.allowance_wait.last = ago(60)' false
  raised '.allowance_wait.at = ago(16)' false
  raised 'del(.allowance_wait)' false
  jq -e '.ok' <<<"$view"
  date_lease_record --take 10
  raised '.written = ago(30)' false
}

@test "the alert for the team's base full for an hour names the base and the sessions open, not load_per_core" {
  local says="the team's base is full: its sessions, containers and coordinator use 2.7 cores, and new sessions stop at 2.8 of the base of 4"
  load_prints "{full: true, since: (now - 4200 | todate), says: \"$says\", why: \"team\", open: 3}"
  run_bin -0 team-timers run
  local since
  since=$(jq -r .cores.since "$record")
  jq -e --arg text "The team on home-pc has been at its base since $(clock "$since"), so new tasks and stowed ones wait while the work in flight goes on: $says. 3 sessions are open. To let more in, raise session_share or base_cores in ~/.config/agent-team/capacity.json on home-pc." \
    '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  view
  assert_equal "$(problem_of cores | jq -r .text)" "the team's base has been full since $since"
}

# held_alert <says>: the load of a team that has waited for CPU allowance for an hour, with what
# `load` says, and the one alert team-timers posts of it.
held_alert() {
  load_prints "{full: true, since: (now - 3660 | todate), says: \"$1\", why: \"allowance\"}"
  run_bin -0 team-timers run
  local since
  since=$(jq -r .cores.since "$record")
  jq -e --arg text "The team on home-pc has been held to its base since $(clock "$since"), so new tasks and stowed ones wait while the work in flight goes on: $1." \
    '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  view
  assert_equal "$(problem_of cores | jq -r .text)" "the team has been held to its base since $since"
}

@test "a spent allowance that has held new sessions for an hour is told, without naming load_per_core" {
  held_alert "the allowance is spent, so sessions and runs share the base"

  # What holds new work changes, so the wait is dated anew: the alert is marked resolved while new
  # work still waits.
  load_prints '{full: true, since: (now - 300 | todate), says: "full", why: "team", open: 1}'
  run_bin -0 team-timers run
  assert_equal "$(open_alerts)" ""
}

@test "a host's limit back in the same episode that has held new sessions for an hour is told" {
  stored_limit '.episode.shrunk = false'
  held_alert "the host limits this machine since 10:00, so sessions and runs share the base"
}

# The host's limit: what the CPU allowance's record, team-level's, says of it, kept in the health
# record as host.

# The allowance's record, written now, of a host that has limited the machine for 10 minutes and
# shrunk an 8 core-hour allowance by it, through the jq <filter>.
stored_limit() {
  mkdir -p "$state/level"
  jq -cn '{schema: "allowance/1", at: (now | floor | todate), left: 2, shrink: 0.75, figure: 8,
    limited: (now - 600 | floor | todate), episode: {quiet: 1800, lifted: null, shrunk: true,
      says: "its host took 8 of the 12 cores asked of it (67%) over 5 minutes"}}' |
    jq -c "${1:-.}" >"$state/level/allowance.json"
}

@test "a host's limit posts one alert, naming the allowance now and its key; it resolves once lifted, and a later episode posts again" {
  stored_limit
  run_bin -0 team-timers run
  local since id
  since=$(jq -r .limited "$state/level/allowance.json")
  id=$(jq -r .id <<<"$(alerts_shown)")
  jq -e --arg text "The host of home-pc has limited it since $(clock "$since"), so nothing heavy starts there until that lifts: its host took 8 of the 12 cores asked of it (67%) over 5 minutes. The CPU allowance is now 6 of its 8 core-hours; to reset it, change allowance_core_hours in ~/.config/agent-team/capacity.json on home-pc." \
    '. == {id: .id, content: $text}' <<<"$(alerts_shown)"
  assert_equal "$(alert_lines)" "alert: host: posted to #coordinator (message $id)"

  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 1
  view
  jq -e --arg since "$since" '. == {key: "host", since: $since,
    text: "the host has limited this machine since \($since)", alerting: true, sweep: null}' <<<"$(problem_of host)"
  assert_equal "$(jq -r .line <<<"$view")" "**Health**: the host has limited this machine since <t:$(date -d "$since" +%s):t>"

  stored_limit '.limited = null | .episode.lifted = .at'
  run_bin -0 team-timers run
  [[ $(jq -r .content <<<"$(alerts_shown)") == *$'\n'"-# Resolved at "[0-9][0-9]:[0-9][0-9]. ]]
  assert_equal "$(alert_lines | tail -n 1)" "alert: host: resolved (message $id edited)"
  assert_equal "$(open_alerts)" ""

  stored_limit
  run_bin -0 team-timers run
  assert_equal "$(alerts_shown | wc -l)" 2
}

@test "a host's limit in an allowance record a stopped step left raises nothing, and one of the same episode is shown but not told again" {
  stored_limit '.at = (now - 960 | floor | todate)'
  run_bin -0 team-timers run
  view
  assert_equal "$(problem_of host)" null

  stored_limit '.episode.shrunk = false'
  run_bin -0 team-timers run
  view
  jq -e '.alerting == false' <<<"$(problem_of host)"
  assert_equal "$(alerts_shown | wc -l)" 0

  # raised <jq filter on the health record> <true or false>
  raised() {
    date_record ".host = {at: ago(0), since: ago(5), shrunk: true, says: \"slow\", figure: 8, shrink: 0.75} | $1"
    view
    assert_equal "$1 $(problem_of host | jq '. != null')" "$1 $2"
  }
  raised . true
  raised '.host.since = null' false
  raised '.host.at = ago(14)' true
  raised '.host.at = ago(16)' false
  raised '.host.at = ago(-2)' false
  raised 'del(.host)' false

  # A record from before this holding says nothing of the host.
  date_lease_record --take 10
  raised '.written = ago(30)' false
  raised '.written = ago(0)' true
}

# The account out of usage: the coordinator step's read of team-quota status, its reading written
# as quota_reading writes it.

# A session is stray and its finding was first seen 61 minutes ago, with nothing logged for two
# hours.
left_for_an_hour() {
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  date_ledger 120
  date_record '.findings[].since = ago(61)'
}

@test "while the week or the 5-hour window is used up, no finding is left unattended: one first seen 61 minutes ago is dated at the look and nothing is posted; once a reading says 20%, the same finding posts the alert" {
  left_for_an_hour
  local windows back
  for windows in "100 10" "20 100"; do
    # shellcheck disable=SC2086 # the week's and the 5-hour window's use, two words
    quota_reading $windows
    date_record '.findings[].since = ago(61)'
    back=$(date -u +%FT%TZ)
    run_bin -0 team-timers run
    assert_equal "$(alerts_shown)" ""
    jq -e --arg back "$back" '(.findings | length) == 1 and .findings[0].since >= $back' "$record"
    view
    assert_equal "$(problem_of unattended)" null
  done

  quota_reading 20
  date_record '.findings[].since = ago(61)'
  run_bin -0 team-timers run
  view
  jq -e '.alerting' <<<"$(problem_of unattended)"
  jq -e '.content | endswith(". It may be stalled: look at its session, and restart it with claude-coordinator if it is.")' <<<"$(alerts_shown)"
  # A record with no models_out, as one written before it, still reads.
  date_record 'del(.models_out)'
  view
  jq -e '.alerting' <<<"$(problem_of unattended)"

  # The open alert is resolved once the week reaches 100%.
  quota_reading 100
  run_bin -0 team-timers run
  assert_equal "$(open_alerts)" ""
  [[ $(jq -r .content <<<"$(alerts_shown)") == *$'\n'"-# Resolved at "* ]]
}

@test "looks that alternate between 100% and 96% of the week, as the real readings did, post nothing" {
  left_for_an_hour
  local used
  # 35 minutes pass between the looks, so two in a row that did not count would leave the finding.
  for used in 100 96 100 96; do
    quota_reading "$used"
    date_record '.findings[].since |= (fromdateiso8601 - 35 * 60 | todate)'
    run_bin -0 team-timers run
  done
  view
  assert_equal "$(problem_of unattended)" null
  assert_equal "$(alerts_shown)" ""
}

# Change this machine's quota reading with the jq <filter>, kept on its one line, as team-quota
# reads it: edit_reading <jq arguments> <filter>
edit_reading() {
  jq -c "$@" "$state/quota.json" >"$state/quota.json.new"
  mv "$state/quota.json.new" "$state/quota.json"
}

# status_holds <filter>: whether team-quota status --json, as the reading stands, passes it.
status_holds() {
  "$REPO_ROOT/bin/team-quota" status --json | jq -e "$1"
}

# <time> as team-quota words a reset to come, in Daniel's zone.
resets() {
  echo "resets $(LC_ALL=C TZ=$(jq -r .zone "$TEAM_HOME/zone.json") date -d "$1" '+%a %H:%M')"
}

@test "a model's own week used up holds no finding back: the alert is posted and ends by naming the limit and its remedy, two models joined" {
  printf '{"zone": "Asia/Kolkata"}\n' >"$TEAM_HOME/zone.json"
  left_for_an_hour
  quota_reading 20 10 100
  run_bin -0 team-timers run
  local fable opus remedy
  fable=$(resets "$WEEK_RESETS")
  remedy="it is waiting for that, so stop it and start it with claude-coordinator on another model (sops/models.md). Otherwise it may be stalled: look at its session, and restart it with claude-coordinator if it is."
  jq -e --arg end ". Fable's week is used up ($fable): if the coordinator runs on Fable $remedy" \
    '.content | endswith($end)' <<<"$(alerts_shown)"
  jq -e --arg resets "$fable" '.models_out == [{name: "Fable", reset_text: $resets}]' "$record"

  stub_reply claude "$COORDINATOR"
  run_bin -0 team-timers run
  stub_reply claude "$STRAY"
  run_bin -0 team-timers run
  date_record '.findings[].since = ago(61)'
  edit_reading '.models += [{name: "Opus", used: 100, resets_at: "2036-11-18T12:00:00Z"}]'
  run_bin -0 team-timers run
  opus=$(resets 2036-11-18T12:00:00Z)
  jq -se --arg end ". Fable's week ($fable) and Opus's week ($opus) are used up: if the coordinator runs on one of them $remedy" \
    'length == 2 and (.[1].content | endswith($end))' <<<"$(alerts_shown)"
}

@test "99%, a window whose reset has passed, a reading over 180 minutes old and a quota that fails or hangs leave a finding to age and the alert as it was" {
  left_for_an_hour
  # aged: a run over the reading as it stands finds the finding, first seen 61 minutes ago,
  # left unattended, no model out.
  aged() {
    date_record '.findings[].since = ago(61)'
    run_bin -0 team-timers run
    view
    jq -e '.alerting' <<<"$(problem_of unattended)"
    jq -e '.models_out == [] and (.steps.coordinator == null)' "$record"
    jq -e '.content | endswith(". It may be stalled: look at its session, and restart it with claude-coordinator if it is.")' <<<"$(alerts_shown)"
  }
  quota_reading 99 99 99
  status_holds '.fresh and ([.windows[] | select(.used == 99 and (.reset | not))] | length) == 3'
  aged
  week_resets=2026-01-05T09:00:00Z hour_resets=2026-01-05T09:00:00Z quota_reading 100 100 100
  status_holds '.fresh and ([.windows[] | select(.used == 100 and .reset)] | length) == 3'
  aged
  quota_reading 100 100 100
  edit_reading --arg at "$(ago 200)" '.at = $at'
  status_holds '(.fresh | not) and any(.windows[]; .name == "seven_day" and .used == 100 and (.reset | not))'
  aged

  # A quota that cannot be read is the quota step's to report, and the coordinator step logs
  # nothing of it.
  quota_reading 100 100 100
  fake_script team-quota <<'EOF'
echo "team-quota: the team home cannot be read" >&2
exit 1
EOF
  date_record '.findings[].since = ago(61)'
  run_bin -1 team-timers run
  view
  jq -e '.alerting' <<<"$(problem_of unattended)"
  jq -e '.models_out == [] and (.steps.coordinator == null)' "$record"
  assert_equal "$(grep -c ' coordinator: ' "$log")" 0

  # The run's first read is the coordinator step's: one that outlasts its limit is stopped before
  # it can say the week is used up. The later reads fail, as above.
  fake_script team-quota <<'EOF'
called=${0%/bin/*}/team-quota.called
[[ ! -e $called ]] || exit 1
: >"$called"
sleep 8
echo '{"schema":"team-quota/1","fresh":true,"windows":[{"name":"seven_day","used":100,"reset":false}]}'
EOF
  date_record '.findings[].since = ago(61)'
  TEAM_TIMERS_LIMIT_LOOK_SECONDS=1 run_bin -1 team-timers run
  view
  jq -e '.alerting' <<<"$(problem_of unattended)"
  jq -e '.models_out == [] and (.steps.coordinator == null)' "$record"
  assert_equal "$(grep -c ' coordinator: ' "$log")" 0
  assert_equal "$(alerts_shown | grep -c '"content":"The coordinator on home-pc has left ')" 1
}
