#!/usr/bin/env bats
# team-timers' suite step: last on the holder and on macOS only, bin/lib/nightly-suite step, whose
# own behaviour tests/nightly-suite.bats holds. The heartbeat suite's setup, run as macOS: home-pc
# holds the lease on a bare origin, the stub claude lists the coordinator and the assistant, a usage
# read of the model windows was just taken (usage_read_now), the service managers are fakes, GitHub
# is tests/helpers/github-api.bash's heartbeat stub (an idle hour), and Discord is the inbox
# helper's fake.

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
  github_heartbeat_stub
  as_macos
  state=$HOME/.local/state/agent-team
  inbox_discord alerts
  inbox_guild_kept
  export TEAM_TIMERS_RUN_SECONDS=120
}

# The steps a run's output logged, in order, each run of lines once: steps <output>
steps() {
  sed -E 's/^[^ ]+ ([a-z]+): .*$/\1/' <<<"$1" | uniq | paste -sd ' '
}

# The suite step's lines of <output>, each without its time and step.
suite_lines() {
  sed -nE 's/^[^ ]+ suite: //p' <<<"$1"
}

# The run's team-timers in a code checkout of the test's own, whose bin/lib/nightly-suite is the
# script on stdin.
fake_suite() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/lib/nightly-suite"
  { echo '#!/usr/bin/env bash'; cat; } >"$CODE_CHECKOUT/bin/lib/nightly-suite"
  chmod +x "$CODE_CHECKOUT/bin/lib/nightly-suite"
}

@test "on macOS the holder's run ends with nightly-suite step, which gets 120 s" {
  fake_suite <<'EOF'
echo "limit: $(ps -o args= -p "$PPID")"
EOF
  # The janitor is the step before it, so it is on here.
  mkdir -p "$HOME/.config/agent-team"
  echo '{"heartbeat_janitor": true}' >"$HOME/.config/agent-team/stack.json"
  rm "$CODE_CHECKOUT/bin/team-janitor"
  printf '#!/usr/bin/env bash\necho "called: $*"\n' >"$CODE_CHECKOUT/bin/team-janitor"
  chmod +x "$CODE_CHECKOUT/bin/team-janitor"
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint tmp disk janitor suite"
  [[ $(suite_lines "$output") =~ ^"limit: timeout --kill-after=10 120 ".*"/bin/lib/nightly-suite step"$ ]]
  jq -e '.steps.suite.reason == null' "$state/health.json"
}

@test "a failing suite step fails that step and not the run, and is in the health record" {
  fake_suite <<'EOF'
echo "nightly-suite: cannot read the records" >&2
exit 1
EOF
  run_bin -0 team-timers run
  assert_equal "$(suite_lines "$output")" "failed: nightly-suite: cannot read the records"
  jq -e '.steps.suite.runs == 1 and .steps.suite.reason == "nightly-suite: cannot read the records"
    and .last_run.ended != "failed"' "$state/health.json"
  grep -E "^[0-9T:-]+Z suite: failed: nightly-suite: cannot read the records$" "$state/heartbeat-failures.log"
}

@test "the real step files the night that ended, from the heartbeat" {
  mkdir -p "$state/nightly-suite"
  touch "$state/heartbeat-enabled"
  jq -n --arg log "$state/nightly-suite/2026-11-15.log" \
    '{schema: "nightly-suite/1", night: "2026-11-15", head: ("a" * 40), started_at: "2026-11-15T09:00:00Z",
      ended_at: "2026-11-15T10:00:00Z", outcome: "passed", reason: null, failed_files: [], log: $log,
      filed: false}' >"$state/nightly-suite/2026-11-15.json"
  run_bin -0 team-timers run
  assert_equal "$(suite_lines "$output")" "nightly-suite: filed the night of 2026-11-15: passed"
  jq -e .filed "$state/nightly-suite/2026-11-15.json"
}

@test "the suite step never runs on Linux, or off the holder" {
  fake_suite <<'EOF'
echo "called: $*"
EOF
  stub_reply uname Linux
  run_bin -0 team-timers run
  assert_equal "$(suite_lines "$output")" ""
  jq -e '.steps | has("suite") | not' "$state/health.json"

  stub_reply uname Darwin
  make_machine laptop
  steal_lease laptop home-pc
  run_bin -0 team-timers run
  assert_contains "$output" "fenced home-pc"
  assert_equal "$(suite_lines "$output")" ""
  run_bin -0 team-timers run
  assert_contains "$output" "home-pc is fenced since "
  assert_equal "$(suite_lines "$output")" ""
}
