#!/usr/bin/env bats
# team-timers' github step: on the holder after the quota step, gh api rate_limit (which GitHub does
# not count), its core and graphql written to bin/lib/github-api.sh's budget.json, and each of them
# past 70% or 90% of its hour's limit a notice of the github source, judged by the test's teamd
# (team notice judge) and kept for the posted digest, never posted, its text naming the top spenders
# of the reader's call log and what no log accounts for, and closed once its reset passes. The
# heartbeat suite's setup, as team-timers-quota.bats has it: home-pc holds the lease on a bare
# origin, the stub claude lists the coordinator and the assistant, a usage read of the model windows
# was just taken (usage_read_now), so the quota step starts no Claude Code, and the alerts teamd
# posts go through the test's door to the stub Discord. GitHub is helpers/github-api.bash's stub on
# its own clock, which the step reads as now.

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
  usage_read_now
  fake_service_managers
  stub_command uname
  stub_reply uname Linux
  state=$HOME/.local/state/agent-team
  log=$state/heartbeat.log
  github=$state/github
  inbox_discord
  # The alerts teamd posts go through the test's door to the stub Discord.
  discord_stub
  # GitHub's answers: its rate_limit reading of the planned budgets, and nothing else.
  github_heartbeat_stub
  # The posts' times are Daniel's wall time, a zone 14 hours off this machine's UTC.
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  export TEAM_TIMERS_RUN_SECONDS=120
  now=$(github_now)
  reset=$((now + 1800))
}

# The texts of the alerts teamd posted to the stub Discord, one per line, in order.
alerts_posted() {
  door_alerts
}

# The github notices teamd keeps, as team notice list --json shows them, by key.
github_notices() {
  "$REPO_ROOT/bin/team" notice list --json | jq -c '[.notices[] | select(.source == "github")] | sort_by(.key)'
}

# The github notices' keys, sorted.
github_keys() {
  github_notices | jq -c 'map(.key)'
}

# The texts of the github notices, one per line, by key.
github_texts() {
  github_notices | jq -r '.[].text'
}

# An epoch time as the notice keys write it, and as the posts show it.
utc() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
local_clock() { TZ=Pacific/Kiritimati date -d "@$1" +%H:%M; }

# One line of the reader's call log: logged <seconds before now> <by> <for or ""> <resource>
# [<counted>], in the day's file of its time, as bin/lib/github-api.sh's gh_log writes it, in
# $github, the owner login's state unless the call sets it to another login's.
logged() {
  local at=$((now - $1))
  mkdir -p "$github"
  jq -cn --arg at "$(utc "$at")" --arg by "$2" --arg for "$3" --arg r "$4" --argjson counted "${5:-true}" \
    '{at: $at, by: $by, for: (if $for == "" then null else $for end), method: "GET", endpoint: "repos/owner/proj/pulls/1",
      status: 200, resource: $r, used: null, counted: $counted}' >>"$github/calls-$(date -u -d "@$at" +%F).jsonl"
}

# The calls the stub gh received, as its arguments joined by spaces, one per line.
gh_calls() {
  [[ -f $STUB_CALLS/gh.log ]] || return 0
  jq -r 'join(" ")' "$STUB_CALLS/gh.log"
}

@test "health.jq's steps have github after quota, before finished" {
  run -0 jq -cn -L "$REPO_ROOT/bin/lib" 'include "health"; health_steps | .[index("quota"):index("finished") + 1]'
  assert_equal "$output" '["quota","github","finished"]'
}

@test "a reading under 70% writes budget.json, posts nothing, logs nothing and passes" {
  github_budget core 5000 3400 "$reset"
  github_budget graphql 5000 10 "$reset"
  run_bin -0 team-timers run
  assert_equal "$(gh_calls)" "api rate_limit"
  assert_equal "$(alerts_posted)" ""
  run grep ' github: ' "$log"
  assert_equal "$status" 1
  jq -e --argjson reset "$reset" --argjson now "$now" '
    .core == {limit: 5000, remaining: 1600, used: 3400, reset: $reset, at: $now}
    and .graphql == {limit: 5000, remaining: 4990, used: 10, reset: $reset, at: $now}' "$github/budget.json"
}

@test "core past 70% is kept for the digest, never posted, with its local reset, the top three spenders with their subjects counted, and the rest not logged" {
  github_budget core 5000 3600 "$reset"
  logged 600 team-ci-wait owner/proj#1 core
  logged 500 team-ci-wait owner/proj#2 core
  logged 400 team-ci-wait owner/proj#2 core
  logged 300 team-ci-run "owner/proj fix/a" core
  logged 200 team-ci-run "owner/proj fix/a" core
  logged 100 team-next "" core
  # A fourth with as many calls as the third, which a tie puts after it by name.
  logged 90 team-state owner/proj#3 core
  # Uncounted, another resource, and before the hour's window: none of them is spent here.
  logged 80 team-ci-wait owner/proj#4 core false
  logged 70 team-ci-wait owner/proj#5 graphql
  logged 4000 team-ci-wait owner/proj#6 core
  run_bin -0 team-timers run
  local key text
  key=core/70/$(utc "$reset")
  text="GitHub's API: core requests at 72% of 5,000 for the hour, past 70%; it resets at $(local_clock "$reset"). Most: team-ci-wait 3 (2), team-ci-run 2 (1), team-next 1 (0); 3,593 not logged (workers' own gh and other scripts)."
  assert_equal "$(alerts_posted)" ""
  assert_equal "$(github_texts)" "$text"
  assert_equal "$(github_keys)" "[\"$key\"]"
  assert_equal "$(grep ' github: ' "$log" | sed -E 's/^[0-9T:-]+Z //')" "github: $key: kept for the digest"

  # The same window at a higher reading below 90% keeps it as it is.
  github_budget core 5000 4000 "$reset"
  run_bin -0 team-timers run
  assert_equal "$(github_texts)" "$text"
  assert_equal "$(alerts_posted)" ""
}

@test "a bad zone.json shows the reset time in UTC, with UTC after it" {
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  github_budget core 5000 3600 "$reset"
  logged 200 team-ci-run "owner/proj fix/a" core
  run_bin -0 team-timers run
  assert_equal "$(github_texts)" "GitHub's API: core requests at 72% of 5,000 for the hour, past 70%; it resets at $(TZ=UTC date -d "@$reset" +%H:%M) UTC. Most: team-ci-run 1 (1); 3,599 not logged (workers' own gh and other scripts)."
}

@test "past 90% in the same window replaces the 70% notice, a lower reading after changes nothing, and the reset closes it" {
  github_budget core 5000 3600 "$reset"
  run_bin -0 team-timers run
  github_budget core 5000 4600 "$reset"
  run_bin -0 team-timers run
  local at
  at=$(local_clock "$reset")
  assert_equal "$(github_texts)" "GitHub's API: core requests at 92% of 5,000 for the hour, past 90%; it resets at $at. 4,600 not logged (workers' own gh and other scripts)."
  assert_equal "$(github_keys)" "[\"core/90/$(utc "$reset")\"]"
  grep -E "github: core/70/$(utc "$reset"): closed \(a higher threshold of its window was crossed\)$" "$log"

  # A lower reading of the same window, as a later one never is but a stale one may be.
  github_budget core 5000 3700 "$reset"
  run_bin -0 team-timers run
  assert_equal "$(github_keys)" "[\"core/90/$(utc "$reset")\"]"

  # The reset passes: the new hour reads low, and the notice closes.
  github_clock $((reset + 1))
  now=$((reset + 1))
  github_budget core 5000 100 $((now + 3600))
  run_bin -0 team-timers run
  assert_equal "$(github_keys)" "[]"
  grep -E "github: core/90/$(utc "$reset"): closed \(its window reset\)$" "$log"
  assert_equal "$(alerts_posted)" ""
  assert_equal "$(door_calls | grep -c '^POST \|^PATCH ' || true)" 0
}

@test "a first reading already past 90% keeps that one crossing alone, GraphQL points worded so, the rest left out when 0" {
  github_budget graphql 10 10 "$reset"
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do logged "$((i * 10))" team-ci-run "owner/proj fix/b" graphql; done
  run_bin -0 team-timers run
  assert_equal "$(github_texts)" "GitHub's API: GraphQL points at 100% of 10 for the hour, past 90%; it resets at $(local_clock "$reset"). Most: team-ci-run 10 (1)."
  assert_equal "$(github_keys)" "[\"graphql/90/$(utc "$reset")\"]"
}

@test "with the worker login on, each login's reading goes to its own budget, and each crossing is kept under its own key and spenders" {
  worker_login_on
  local worker=$state/github-worker at
  at=$(local_clock "$reset")
  github_budget core 5000 1000 "$reset"
  github_budget --worker core 5000 3600 "$reset"
  github_budget --worker graphql 5000 10 "$reset"
  logged 300 team-ci-run "owner/proj fix/a" core
  github=$worker logged 200 team-ci-wait owner/proj#1 core
  github=$worker logged 100 team-ci-wait owner/proj#2 core
  run_bin -0 team-timers run
  assert_equal "$(gh_calls)" "api rate_limit
api rate_limit"
  jq -e '.core.used == 1000 and .graphql.used == 0' "$github/budget.json"
  jq -e '.core.used == 3600 and .graphql.used == 10' "$worker/budget.json"
  assert_equal "$(github_texts)" "GitHub's API on the worker login team-worker-bot: core requests at 72% of 5,000 for the hour, past 70%; it resets at $at. Most: team-ci-wait 2 (2); 3,598 not logged (workers' own gh and other scripts)."
  assert_equal "$(github_keys)" "[\"worker/core/70/$(utc "$reset")\"]"
  grep -E "github: worker/core/70/$(utc "$reset"): kept for the digest$" "$log"

  # The owner login crossing the same threshold of the same window is a notice of its own.
  github_budget core 5000 3700 "$reset"
  run_bin -0 team-timers run
  assert_equal "$(github_texts)" "GitHub's API: core requests at 74% of 5,000 for the hour, past 70%; it resets at $at. Most: team-ci-run 1 (1); 3,699 not logged (Daniel's own gh and other scripts).
GitHub's API on the worker login team-worker-bot: core requests at 72% of 5,000 for the hour, past 70%; it resets at $at. Most: team-ci-wait 2 (2); 3,598 not logged (workers' own gh and other scripts)."
  assert_equal "$(github_keys)" "[\"core/70/$(utc "$reset")\",\"worker/core/70/$(utc "$reset")\"]"
  # Neither is posted, and the reset closes both.
  run_bin -0 team-timers run
  assert_equal "$(alerts_posted)" ""
  github_clock $((reset + 1))
  now=$((reset + 1))
  github_budget core 5000 0 $((now + 3600))
  github_budget --worker core 5000 0 $((now + 3600))
  run_bin -0 team-timers run
  assert_equal "$(github_keys)" "[]"
  grep -E "github: worker/core/70/$(utc "$reset"): closed \(its window reset\)$" "$log"
  jq -e '.steps | has("github") | not' "$state/health.json"
}

@test "a worker login named but not on this machine, or whose read fails, fails the step, the owner's reading still written and judged" {
  worker_login_on
  rm "$HOME/.config/agent-team/gh-worker/hosts.yml"
  github_budget core 5000 3600 "$reset"
  run_bin -0 team-timers run
  assert_equal "$(gh_calls)" "api rate_limit"
  grep -E "github: failed: the worker login team-worker-bot is not on this machine \(~/.config/agent-team/gh-worker/hosts.yml is missing\)$" "$log"
  jq -e '.core.used == 3600' "$github/budget.json"
  assert_equal "$(github_keys)" "[\"core/70/$(utc "$reset")\"]"
  jq -e '.steps.github.runs == 1' "$state/health.json"

  # Its file back, a read on it that fails is the step failing, named so.
  worker_login_on
  stub_script gh <<'STUB'
source "$GITHUB_STUB_HELPER"
github_request "$@"
[[ -z $(github_account) ]] || github_offline
github_rate_limit
STUB
  github_budget core 5000 4600 "$reset"
  run_bin -0 team-timers run
  grep -E "github: failed: gh api rate_limit on the worker login team-worker-bot: error connecting to api.github.com$" "$log"
  [[ ! -e $state/github-worker/budget.json ]]
  jq -e '.steps.github.runs == 2' "$state/health.json"
  # The owner's reading of that run is written and judged all the same.
  jq -e '.core.used == 4600' "$github/budget.json"
  assert_equal "$(github_keys)" "[\"core/90/$(utc "$reset")\"]"
}

@test "an owner read that fails fails the step, the worker login's reading still written and judged" {
  worker_login_on
  github_budget --worker core 5000 3600 "$reset"
  stub_script gh <<'STUB'
source "$GITHUB_STUB_HELPER"
github_request "$@"
[[ -n $(github_account) ]] || github_offline
github_rate_limit
STUB
  run_bin -0 team-timers run
  grep -E "^[0-9T:-]+Z github: failed: gh api rate_limit: error connecting to api.github.com$" "$log"
  [[ ! -e $github/budget.json ]]
  jq -e '.core.used == 3600' "$state/github-worker/budget.json"
  assert_equal "$(github_keys)" "[\"worker/core/70/$(utc "$reset")\"]"
  grep -E "github: worker/core/70/$(utc "$reset"): kept for the digest$" "$log"
  jq -e '.steps.github.runs == 1' "$state/health.json"
}

@test "a malformed worker-login constant stops the run at the lease step with its refusal, asking GitHub nothing" {
  worker_login_on
  printf '%s\n' login=team-worker-bot login=another-bot >"$CODE_CHECKOUT/bin/lib/worker-login"
  github_budget core 5000 1000 "$reset"
  # teamd serves CODE_CHECKOUT and its lease reads the same constant, so the run ends at the lease
  # step, before the github step.
  run_bin -1 team-timers run
  assert_equal "$(gh_calls)" ""
  grep -F "lease: not checked: $CODE_CHECKOUT/bin/lib/worker-login is not one login=<a GitHub login> line" "$log"
  [[ ! -e $github/budget.json ]]
  [[ ! -e $state/github-worker/budget.json ]]
  jq -e '.steps.lease.runs == 1 and (.steps | has("github") | not)' "$state/health.json"
}

@test "a failing read is the step failing alone, and 12 runs in a row raise step-github in the health view" {
  stub_script gh <<'EOF'
source "$GITHUB_STUB_HELPER"
github_request "$@"
github_offline
EOF
  run_bin -0 team-timers run
  grep -E "^[0-9T:-]+Z github: failed: gh api rate_limit: error connecting to api.github.com$" "$log"
  [[ ! -e $github/budget.json ]]
  run_bin -1 team-timers health --json
  jq -e '.problems | map(select(.key == "step-github")) | length == 1 and (.[0].text | test("^github failing since .* \\(1 run\\): gh api rate_limit: error connecting to api.github.com$")) and (.[0].alerting | not)' <<<"$output"

  jq '.steps.github.runs = 11' "$state/health.json" >"$state/health.json.new"
  mv "$state/health.json.new" "$state/health.json"
  run_bin -0 team-timers run
  run_bin -1 team-timers health --json
  jq -e 'first(.problems[] | select(.key == "step-github")) | .alerting and (.text | contains("(12 runs)"))' <<<"$output"
  assert_contains "$(alerts_posted)" "The heartbeat's github step has failed 12 runs in a row on home-pc"
}

@test "a read that hangs is stopped after the step's limit, and one that prints no reading fails the step" {
  stub_script gh <<'EOF'
exec 3>&-
exec sleep 30
EOF
  TEAM_TIMERS_GITHUB_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  grep -E "github: failed: gh api rate_limit timed out after 1 s$" "$log"

  stub_script gh <<'EOF'
echo "not json"
EOF
  run_bin -0 team-timers run
  grep -E "github: failed: gh api rate_limit printed no rate limit reading$" "$log"
}

@test "a judging team notice judge fails is the step failing" {
  github_budget core 5000 3600 "$reset"
  # A code checkout of the test's own, whose team fails the github source's judging alone.
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  mv "$CODE_CHECKOUT/bin/team" "$CODE_CHECKOUT/bin/team.real"
  cat >"$CODE_CHECKOUT/bin/team" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == "notice judge --source github "* ]]; then
  echo "team notice judge refused: the test refuses it" >&2
  exit 1
fi
exec "${0%/team}/team.real" "$@"
EOF
  chmod +x "$CODE_CHECKOUT/bin/team"
  # It fails the step alone, never the run.
  run_bin -0 team-timers run
  grep -E "github: failed: cannot judge the github notices: team notice judge refused: the test refuses it$" "$log"
  assert_equal "$(github_keys)" "[]"
  assert_equal "$(alerts_posted)" ""
}

@test "a worker session judges no notice" {
  echo '[{"key": "github-core", "text": "GitHub is at 99%", "since": "2026-10-01T10:00:00Z"}]' >"$BATS_TEST_TMPDIR/problems.json"
  teamd_test_stop
  refuses_workers "judges no notice" "$REPO_ROOT/bin/team" notice judge --source github --problems "$BATS_TEST_TMPDIR/problems.json"
}

@test "an offline run and one off the lease make no read" {
  github_budget core 5000 4600 "$reset"
  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -0 team-timers run
  assert_equal "$(gh_calls)" ""

  run -0 "$REPO_ROOT/bin/team" lease take
  mkdir -p "$state"
  jq -cn --arg since "$(date -u +%FT%TZ)" '{since: $since}' >"$state/offline"
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 team-timers run
  assert_equal "$(gh_calls)" ""
  assert_equal "$(alerts_posted)" ""
}
