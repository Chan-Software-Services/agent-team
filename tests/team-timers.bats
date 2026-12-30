#!/usr/bin/env bats
# team-timers: the heartbeat, `team-timers run` every 5 minutes, which teamd runs on Linux and
# macOS alike, plus caffeinate's LaunchAgent and the bash-era heartbeat job on macOS. A stubbed
# uname picks the OS; the systemctl and launchctl stubs keep each machine's units under its own
# HOME (fake_service_managers), so no test reaches this machine's own systemd.
# home-pc holds the lease on a bare origin.

load helpers/common
load helpers/docker
load helpers/inbox
load helpers/github-api

# The live session list with only the coordinator and the assistant in it, which the coordinator
# step looks for.
COORDINATOR='[{"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]'

setup() {
  sandbox
  login_off_checkout
  # A registry, committed with the team home, for the capacity step's readings, and a claude daemon
  # whose one live session is the coordinator, which the coordinator and capacity steps read.
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  # The content scanner's values files for this registry, so a thread's name gets past the scan.
  scan_values_empty
  stub_reply claude "$COORDINATOR"
  origin=$(hold_lease home-pc)
  usage_read_now
  fake_service_managers
  stub_command uname
  stub_reply uname Linux
  units=$HOME/.config/systemd/user agents=$HOME/Library/LaunchAgents
  log=$HOME/.local/state/agent-team/heartbeat.log
  failures=$HOME/.local/state/agent-team/heartbeat-failures.log
  inbox_discord
  inbox_guild_kept
  # GitHub answers the github step's gh api rate_limit with an idle hour, and nothing else.
  github_heartbeat_stub
  # Every run here ends in seconds, so a run that hangs is stopped at 120 s, never the 70
  # minutes of the default; a test of the time limit itself sets its own.
  export TEAM_TIMERS_RUN_SECONDS=120
}

# The most seconds a test here waits on another process: for a file to be written, or for a
# background run to end.
WAIT_SECONDS=30

# The run limit of a test whose run must reach its hung session list (claude agents) before the
# limit stops it: three times the slowest a run took to reach it on a loaded CI runner, 6.5 s on
# macOS and 1.8 s on Linux (T313), rounded up. The 2 and 3 s limits before it were below what a
# macOS run took.
HANG_RUN_SECONDS=20

# Wait until the file <file> holds something, polling every 0.1 s, and fail past WAIT_SECONDS
# naming <what> (the process that writes it): wait_for_file <file> <what>
wait_for_file() {
  local end=$((SECONDS + WAIT_SECONDS))
  until [[ -s $1 ]]; do
    if ((SECONDS >= end)); then
      echo "timed out after $WAIT_SECONDS s waiting for $2" >&2
      return 1
    fi
    command -p sleep 0.1
  done
}

# Wait for the background process <pid>, a child of the test's shell, and set rc to its exit
# status; past WAIT_SECONDS kill it and fail naming <what>: wait_for_pid <pid> <what>
wait_for_pid() {
  local end=$((SECONDS + WAIT_SECONDS))
  while kill -0 "$1" 2>/dev/null; do
    if ((SECONDS >= end)); then
      kill -KILL "$1" 2>/dev/null || true
      wait "$1" 2>/dev/null || true
      echo "timed out after $WAIT_SECONDS s waiting for $2" >&2
      return 1
    fi
    command -p sleep 0.1
  done
  rc=0
  wait "$1" || rc=$?
}

# The failures log's lines, each without its time.
problems() {
  cut -d' ' -f2- "$failures" 2>/dev/null || true
}

# The commit at the tip of origin's lease branch.
lease_tip() {
  git -C "${origin:?}" rev-parse lease
}

# The PATH a script sees once the library is sourced: on macOS, Homebrew's GNU tools first.
script_path() {
  bash -c 'source "$1/bin/lib/team.sh"; printf "%s\n" "$PATH"' script_path "$REPO_ROOT"
}

# The systemctl calls a test made, one a line, without the show calls that read a unit's state.
systemd_calls() {
  stub_calls systemctl | grep -v '"show"' || true
}

# The heartbeat's old systemd timer and service, as enable wrote them before teamd ran the
# heartbeat, enabled and running.
old_timer_units() {
  mkdir -p "$units" "$HOME/.fake-systemd"
  printf '[Service]\nType=oneshot\nExecStart="%s/bin/team-timers" run\n' "$REPO_ROOT" >"$units/agent-team-heartbeat.service"
  printf '[Timer]\nOnCalendar=*:0/5\n' >"$units/agent-team-heartbeat.timer"
  touch "$HOME/.fake-systemd/agent-team-heartbeat.timer.enabled" "$HOME/.fake-systemd/agent-team-heartbeat.timer.active"
}

plist_head() {
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- Written by team-timers enable; team-timers disable removes it. -->
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$1</string>
EOF
}

expected_heartbeat_plist() {
  local minute
  plist_head agent-team.heartbeat
  cat <<EOF
  <key>ProgramArguments</key>
  <array>
    <string>$REPO_ROOT/bin/team-timers</string>
    <string>run</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>TEAM_HOME</key>
    <string>$TEAM_HOME</string>
    <key>PATH</key>
    <string>$1</string>
    <key>TEAM_HEARTBEAT_JOB</key>
    <string>agent-team.heartbeat</string>
  </dict>
  <key>StandardErrorPath</key>
  <string>$HOME/.local/state/agent-team/heartbeat.err</string>
  <key>StartCalendarInterval</key>
  <array>
EOF
  for minute in 0 5 10 15 20 25 30 35 40 45 50 55; do
    printf '    <dict>\n      <key>Minute</key>\n      <integer>%s</integer>\n    </dict>\n' "$minute"
  done
  printf '  </array>\n</dict>\n</plist>\n'
}

expected_caffeinate_plist() {
  plist_head agent-team.caffeinate
  cat <<'EOF'
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/caffeinate</string>
    <string>-i</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
</dict>
</plist>
EOF
}

# The heartbeat's old LaunchAgent, as enable wrote it before teamd ran the heartbeat on macOS,
# loaded through the launchctl stub.
old_heartbeat_job() {
  mkdir -p "$agents"
  expected_heartbeat_plist "$(script_path)" >"$agents/agent-team.heartbeat.plist"
  launchctl bootstrap "gui/$(id -u)" "$agents/agent-team.heartbeat.plist"
}

# Whether teamd's service is active, as teamd service status --json says.
teamd_active() {
  TEAM_HOME=$TEAM_HOME "$TEAM_TEAMD" service status --json | jq -e .active >/dev/null
}

# On macOS here, teamd's own service is the host's Platform adapter's (the systemctl stub on a
# Linux host): its LaunchAgent is team-platform-macos's to test, and team-timers's part is to run
# teamd service ensure and read teamd service status.

@test "on Linux, enable installs and starts teamd as agent-team-teamd with this shell's PATH and writes heartbeat-enabled" {
  run_bin -0 team-timers enable
  assert_equal "$output" "$(printf '%s\n' "teamd installed and started as agent-team-teamd" \
    "door-discord installed and started as agent-team-door-discord" \
    "the heartbeat is enabled: teamd runs $REPO_ROOT/bin/team-timers run every 5 minutes")"
  grep -qx 'ExecStart=.*/target/release/teamd serve' "$units/agent-team-teamd.service"
  grep -qxF "Environment=\"TEAM_HOME=$TEAM_HOME\"" "$units/agent-team-teamd.service"
  grep -qxF "Environment=\"PATH=$PATH\"" "$units/agent-team-teamd.service"
  [[ -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  assert_equal "$(systemd_calls)" "$(printf '%s\n' '["--user","daemon-reload"]' \
    '["--user","enable","agent-team-teamd.service"]' '["--user","start","agent-team-teamd.service"]' \
    '["--user","daemon-reload"]' '["--user","enable","agent-team-door-discord.service"]' \
    '["--user","start","agent-team-door-discord.service"]')"
  # No old timer, no caffeinate and no LaunchAgent on Linux.
  [[ ! -e $units/agent-team-heartbeat.timer && ! -e $agents ]]
  assert_equal "$(stub_calls launchctl)" ""
}

@test "on macOS, enable ensures teamd, writes heartbeat-enabled, and writes and loads caffeinate's LaunchAgent" {
  as_macos
  run_bin -0 team-timers enable
  assert_equal "$output" "$(printf '%s\n' "teamd installed and started as agent-team-teamd" \
    "door-discord installed and started as agent-team-door-discord" \
    "the heartbeat is enabled: teamd runs $REPO_ROOT/bin/team-timers run every 5 minutes, and agent-team.caffeinate keeps this Mac awake while it is enabled")"
  [[ -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  teamd_active
  assert_equal "$(cat "$agents/agent-team.caffeinate.plist")" "$(expected_caffeinate_plist)"
  assert_equal "$(cat "$HOME/.fake-launchd/agent-team.caffeinate")" "$(expected_caffeinate_plist)"
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" \
    "[\"bootstrap\",\"gui/$(id -u)\",\"$agents/agent-team.caffeinate.plist\"]"
  # No heartbeat job of its own: teamd runs the heartbeat.
  [[ ! -e $agents/agent-team.heartbeat.plist && ! -e $HOME/.fake-launchd/agent-team.heartbeat ]]
}

@test "on Linux, enable and disable are idempotent, and disable leaves teamd serving" {
  run_bin -0 team-timers enable
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 team-timers enable
  assert_equal "$output" "$(printf '%s\n' "teamd is running and current" "door-discord is running and current" \
    "the heartbeat is already enabled: teamd runs $REPO_ROOT/bin/team-timers run every 5 minutes")"
  assert_equal "$(systemd_calls)" ""

  run_bin -0 team-timers disable
  assert_equal "$output" "the heartbeat is disabled: teamd keeps serving and runs no heartbeat"
  assert_equal "$(systemd_calls)" ""
  [[ ! -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  [[ -f $units/agent-team-teamd.service && -e $HOME/.fake-systemd/agent-team-teamd.service.active ]]

  run_bin -0 team-timers disable
  assert_equal "$output" "the heartbeat is not installed; nothing to disable"
  assert_equal "$(systemd_calls)" ""
}

@test "on Linux, enable after teamd's unit changed or teamd stopped puts it right, and another PATH is written" {
  run_bin -0 team-timers enable
  # An older definition: rewritten and teamd restarted.
  sed -i 's/ serve$/ serve --old/' "$units/agent-team-teamd.service"
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 team-timers enable
  assert_equal "${lines[0]}" "teamd's unit rewritten and teamd restarted"
  grep -qx 'ExecStart=.*/target/release/teamd serve' "$units/agent-team-teamd.service"
  assert_equal "$(systemd_calls)" "$(printf '%s\n' '["--user","daemon-reload"]' \
    '["--user","enable","agent-team-teamd.service"]' '["--user","restart","agent-team-teamd.service"]')"

  # Stopped by hand: started again.
  rm "$HOME/.fake-systemd/agent-team-teamd.service.active"
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 team-timers enable
  assert_equal "${lines[0]}" "teamd started"
  assert_equal "$(systemd_calls)" '["--user","start","agent-team-teamd.service"]'

  # Enabled again from a shell with more on its PATH (claude installed since): teamd runs with it.
  mkdir -p "$BATS_TEST_TMPDIR/more"
  PATH=$PATH:$BATS_TEST_TMPDIR/more run_bin -0 team-timers enable
  assert_equal "${lines[0]}" "teamd's unit rewritten and teamd restarted"
  grep -qxF "Environment=\"PATH=$PATH:$BATS_TEST_TMPDIR/more\"" "$units/agent-team-teamd.service"
}

@test "on Linux, enable and disable stop and remove the old heartbeat timer and service, leaving a run of it to end" {
  old_timer_units
  run_bin -0 team-timers enable
  assert_equal "${lines[2]}" "the heartbeat is enabled: teamd runs $REPO_ROOT/bin/team-timers run every 5 minutes; agent-team-heartbeat.timer stopped and removed"
  [[ ! -e $units/agent-team-heartbeat.timer && ! -e $units/agent-team-heartbeat.service ]]
  [[ ! -e $HOME/.fake-systemd/agent-team-heartbeat.timer.active ]]
  assert_equal "$(systemd_calls | grep heartbeat)" '["--user","disable","--now","agent-team-heartbeat.timer"]'

  # The fence's disable, with an old timer back and no flag: the service is never stopped.
  run_bin -0 team-timers disable
  old_timer_units
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 team-timers disable
  assert_equal "$output" "the heartbeat is disabled: teamd keeps serving and runs no heartbeat; agent-team-heartbeat.timer stopped and removed"
  assert_equal "$(systemd_calls)" "$(printf '%s\n' '["--user","disable","--now","agent-team-heartbeat.timer"]' '["--user","daemon-reload"]')"
  [[ ! -e $units/agent-team-heartbeat.timer && ! -e $units/agent-team-heartbeat.service ]]
}

@test "on macOS, enable and disable are idempotent, caffeinate's changed or stopped job is put right, and disable leaves teamd serving" {
  as_macos
  local uid enabled
  uid=$(id -u)
  enabled="the heartbeat is enabled: teamd runs $REPO_ROOT/bin/team-timers run every 5 minutes, and agent-team.caffeinate keeps this Mac awake while it is enabled"
  run_bin -0 team-timers enable
  : >"$STUB_CALLS/launchctl.log"
  run_bin -0 team-timers enable
  assert_equal "$output" "$(printf '%s\n' "teamd is running and current" "door-discord is running and current" \
    "the heartbeat is already enabled: teamd runs $REPO_ROOT/bin/team-timers run every 5 minutes, and agent-team.caffeinate keeps this Mac awake while it is enabled")"
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" ""

  # A LaunchAgent an older checkout wrote: rewritten and reloaded.
  echo "<!-- stale -->" >>"$agents/agent-team.caffeinate.plist"
  : >"$STUB_CALLS/launchctl.log"
  run_bin -0 team-timers enable
  assert_equal "${lines[2]}" "$enabled"
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" "$(printf '%s\n' \
    "[\"bootout\",\"gui/$uid/agent-team.caffeinate\"]" \
    "[\"bootstrap\",\"gui/$uid\",\"$agents/agent-team.caffeinate.plist\"]")"
  assert_equal "$(cat "$HOME/.fake-launchd/agent-team.caffeinate")" "$(expected_caffeinate_plist)"

  # Stopped by hand: loaded again.
  launchctl bootout "gui/$uid/agent-team.caffeinate"
  : >"$STUB_CALLS/launchctl.log"
  run_bin -0 team-timers enable
  assert_equal "${lines[2]}" "$enabled"
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" \
    "[\"bootstrap\",\"gui/$uid\",\"$agents/agent-team.caffeinate.plist\"]"

  : >"$STUB_CALLS/launchctl.log"
  run_bin -0 team-timers disable
  assert_equal "$output" "the heartbeat is disabled: teamd keeps serving and runs no heartbeat; agent-team.caffeinate stopped and removed"
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" "[\"bootout\",\"gui/$uid/agent-team.caffeinate\"]"
  [[ ! -e $HOME/.local/state/agent-team/heartbeat-enabled && ! -e $agents/agent-team.caffeinate.plist ]]
  [[ ! -e $HOME/.fake-launchd/agent-team.caffeinate ]]
  teamd_active

  : >"$STUB_CALLS/launchctl.log"
  run_bin -0 team-timers disable
  assert_equal "$output" "the heartbeat is not installed; nothing to disable"
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" ""
  teamd_active
}

# The calls the fake launchctl made to agent-team.heartbeat, each with the lock's and the plist's
# state then, one a line.
heartbeat_calls() {
  cat "$HOME/.fake-launchd/heartbeat-calls" 2>/dev/null || true
}

# Forget the launchctl calls made so far.
forget_launchctl() {
  : >"$STUB_CALLS/launchctl.log"
  rm -f "$HOME/.fake-launchd/heartbeat-calls"
}

@test "on macOS, disable with no run in progress removes caffeinate and the old heartbeat job's LaunchAgent, then stops both, the old job under the run's lock" {
  as_macos
  local uid
  uid=$(id -u)
  run_bin -0 team-timers enable
  old_heartbeat_job
  forget_launchctl
  run_bin -0 --separate-stderr team-timers disable
  assert_equal "$output" "the heartbeat is disabled: teamd keeps serving and runs no heartbeat; agent-team.caffeinate stopped and removed; agent-team.heartbeat stopped and removed"
  assert_equal "$stderr" ""
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" "$(printf '%s\n' \
    "[\"bootout\",\"gui/$uid/agent-team.caffeinate\"]" "[\"bootout\",\"gui/$uid/agent-team.heartbeat\"]")"
  assert_equal "$(heartbeat_calls)" "bootout lock held plist absent"
  [[ ! -e $agents/agent-team.heartbeat.plist && ! -e $agents/agent-team.caffeinate.plist ]]
  [[ ! -e $HOME/.fake-launchd/agent-team.heartbeat && ! -e $HOME/.fake-launchd/agent-team.caffeinate ]]
  # The lock is let go.
  flock -n "$HOME/.local/state/agent-team/heartbeat.lock" true
}

@test "on macOS, disable while a run holds the lock, and disable inside the old heartbeat job, leave that job to unload itself" {
  as_macos
  local uid lock=$HOME/.local/state/agent-team/heartbeat.lock case
  uid=$(id -u)
  mkdir -p "${lock%/*}"
  for case in held-outside free-inside held-inside; do
    rm -f "$HOME/.fake-launchd/agent-team.heartbeat"
    run_bin -0 team-timers enable
    old_heartbeat_job
    forget_launchctl
    case $case in
      held-outside) run -0 --separate-stderr flock "$lock" "$REPO_ROOT/bin/team-timers" disable ;;
      free-inside) TEAM_HEARTBEAT_JOB=agent-team.heartbeat run_bin -0 --separate-stderr team-timers disable ;;
      held-inside) TEAM_HEARTBEAT_JOB=agent-team.heartbeat run -0 --separate-stderr flock "$lock" "$REPO_ROOT/bin/team-timers" disable ;;
    esac
    assert_equal "$output" "the heartbeat is disabled: teamd keeps serving and runs no heartbeat; agent-team.caffeinate stopped and removed; agent-team.heartbeat removed, and unloads itself when its run in progress ends"
    assert_equal "$stderr" ""
    assert_equal "$(stub_calls launchctl | grep -v '"print"')" "[\"bootout\",\"gui/$uid/agent-team.caffeinate\"]"
    assert_equal "$(heartbeat_calls)" ""
    [[ ! -e $agents/agent-team.heartbeat.plist && ! -e $agents/agent-team.caffeinate.plist ]]
    [[ -e $HOME/.fake-launchd/agent-team.heartbeat && ! -e $HOME/.fake-launchd/agent-team.caffeinate ]]
  done
}

@test "on macOS, a run inside the old heartbeat job whose LaunchAgent is gone unloads its job and does nothing else" {
  as_macos
  local uid stub
  uid=$(id -u)
  old_heartbeat_job
  rm "$agents/agent-team.heartbeat.plist"
  for stub in "$STUB_CALLS"/*.log; do : >"$stub"; done
  rm -f "$HOME/.fake-launchd/heartbeat-calls"
  TEAM_HEARTBEAT_JOB=agent-team.heartbeat run_bin -0 --separate-stderr team-timers run
  assert_equal "$output" ""
  assert_equal "$stderr" "team-timers: the heartbeat was disabled, so this run unloads its job and does nothing else"
  assert_equal "$(stub_calls launchctl)" "[\"bootout\",\"gui/$uid/agent-team.heartbeat\"]"
  [[ ! -e $HOME/.fake-launchd/agent-team.heartbeat ]]
  [[ ! -e $log && ! -e $failures && ! -e $HOME/.local/state/agent-team/health.json ]]
  for stub in "$STUB_CALLS"/*.log; do
    [[ $stub == */launchctl.log || $stub == */uname.log ]] || assert_equal "$(basename "$stub"): $(cat "$stub")" "$(basename "$stub"): "
  done
}

@test "on macOS, a run inside the old job whose LaunchAgent goes during it unloads its job last, after its log line, record and alerts" {
  as_macos
  local uid
  uid=$(id -u)
  old_heartbeat_job
  # The coordinator step's session list, read mid-run, is when a handoff's disable removes the
  # plist.
  stub_script claude <<SH
[[ \$1 == agents ]] && rm -f '$agents/agent-team.heartbeat.plist'
echo '$COORDINATOR'
SH
  forget_launchctl
  TEAM_HEARTBEAT_JOB=agent-team.heartbeat run_bin -0 team-timers run
  assert_equal "$(stub_calls launchctl | grep -v '"print"' | tail -n 1)" "[\"bootout\",\"gui/$uid/agent-team.heartbeat\"]"
  assert_equal "$(heartbeat_calls)" "bootout lock free plist absent"
  [[ ! -e $HOME/.fake-launchd/agent-team.heartbeat ]]
  assert_equal "$output" "$(cat "$log")"
  jq -e '.last_run.ended == "ok" and .last_run.holding == true' "$HOME/.local/state/agent-team/health.json"
}

@test "on macOS, a run inside the old job that its time limit stops unloads its job last when its LaunchAgent went" {
  as_macos
  local uid hung=$BATS_TEST_TMPDIR/hung
  uid=$(id -u)
  old_heartbeat_job
  # Only the run's own session list hangs: teamd's, read when the alerts are judged after the
  # time limit, answers.
  stub_script claude <<SH
[[ \$1 == agents ]] || exit 0
[[ -s '$hung' ]] && { echo '[]'; exit 0; }
rm -f '$agents/agent-team.heartbeat.plist'
trap '' TERM
echo "\$\$" >>'$hung'
command -p sleep 30
SH
  forget_launchctl
  TEAM_HEARTBEAT_JOB=agent-team.heartbeat TEAM_TIMERS_RUN_SECONDS=$HANG_RUN_SECONDS TEAM_TIMERS_KILL_SECONDS=1 run_bin -1 team-timers run
  [[ $(tail -n 1 "$log") =~ ^[0-9T:Z-]+" run: failed: timed out after $HANG_RUN_SECONDS s"$ ]]
  [[ -s $hung ]]
  assert_equal "$(still_running "$hung")" ""
  jq -e '.last_run.ended == "timed-out"' "$HOME/.local/state/agent-team/health.json"
  assert_equal "$(stub_calls launchctl | grep -v '"print"' | tail -n 1)" "[\"bootout\",\"gui/$uid/agent-team.heartbeat\"]"
  assert_equal "$(heartbeat_calls)" "bootout lock held plist absent"
}

@test "on macOS, a disable from outside while an old job's run its time limit stopped writes its record leaves the job to unload itself" {
  as_macos
  local uid hung=$BATS_TEST_TMPDIR/hung pid rc
  uid=$(id -u)
  run_bin -0 team-timers enable
  old_heartbeat_job
  # A session list deaf to SIGTERM that marks it in $hung.term, its sleep deaf to it too: the time
  # limit's stop TERMs both, then kills both KILL_SECONDS later. Only that first one hangs: teamd's,
  # read when the alerts are judged after the time limit, answers.
  stub_script claude <<SH
[[ \$1 == agents ]] || exit 0
[[ -s '$hung' ]] && { echo '[]'; exit 0; }
trap "echo TERM >>'$hung.term'" TERM
echo "\$\$" >>'$hung'
(trap '' TERM; command -p sleep 30) &
echo "\$!" >>'$hung'
while kill -0 "\$!" 2>/dev/null; do wait "\$!" || true; done
SH
  forget_launchctl
  TEAM_HEARTBEAT_JOB=agent-team.heartbeat TEAM_TIMERS_RUN_SECONDS=$HANG_RUN_SECONDS TEAM_TIMERS_KILL_SECONDS=4 \
    "$REPO_ROOT/bin/team-timers" run >"$BATS_TEST_TMPDIR/run.out" 2>&1 &
  pid=$!
  wait_for_file "$hung" "the run's session list (claude agents) to hang"
  wait_for_file "$hung.term" "the run's time limit to stop its session list"
  # The time limit has stopped the run, whose lock went with it, and bounded_run is still in its
  # wait before the timed-out log line and record.
  run_bin -0 --separate-stderr team-timers disable
  assert_equal "$output" "the heartbeat is disabled: teamd keeps serving and runs no heartbeat; agent-team.caffeinate stopped and removed; agent-team.heartbeat removed, and unloads itself when its run in progress ends"
  wait_for_pid "$pid" "team-timers run to end once its time limit stopped it"
  assert_equal "$rc" 1
  [[ $(tail -n 1 "$log") =~ ^[0-9T:Z-]+" run: failed: timed out after $HANG_RUN_SECONDS s"$ ]]
  assert_equal "$(still_running "$hung")" ""
  jq -e '.last_run.ended == "timed-out"' "$HOME/.local/state/agent-team/health.json"
  assert_equal "$(stub_calls launchctl | grep -v '"print"' | tail -n 1)" "[\"bootout\",\"gui/$uid/agent-team.heartbeat\"]"
  assert_equal "$(heartbeat_calls)" "bootout lock held plist absent"
  [[ ! -e $HOME/.fake-launchd/agent-team.heartbeat ]]
}

@test "on macOS, disable passes when the old heartbeat job unloads itself between disable's look and its bootout" {
  as_macos
  local uid
  uid=$(id -u)
  run_bin -0 team-timers enable
  old_heartbeat_job
  # The fake's first look at the heartbeat finds it loaded, and the job's run unloads it as it
  # answers.
  { cat <<'SH'
if [[ ${1:-} == print && ${2:-} == */agent-team.heartbeat && ! -e $HOME/.fake-launchd/answered ]]; then
  touch "$HOME/.fake-launchd/answered"
  rm -f "$HOME/.fake-launchd/agent-team.heartbeat"
  echo "$2 = {"
  echo "}"
  exit 0
fi
SH
    cat "$STUB_FIXTURES/launchctl.sh"; } >"$BATS_TEST_TMPDIR/launchctl.sh"
  mv "$BATS_TEST_TMPDIR/launchctl.sh" "$STUB_FIXTURES/launchctl.sh"
  forget_launchctl
  run_bin -0 --separate-stderr team-timers disable
  assert_equal "$output" "the heartbeat is disabled: teamd keeps serving and runs no heartbeat; agent-team.caffeinate stopped and removed; agent-team.heartbeat stopped and removed"
  assert_equal "$stderr" ""
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" "[\"bootout\",\"gui/$uid/agent-team.caffeinate\"]"
  [[ ! -e $agents/agent-team.heartbeat.plist && ! -e $HOME/.fake-launchd/agent-team.heartbeat ]]
}

@test "on macOS, a run inside the old job with its LaunchAgent there, or outside the job, never unloads it" {
  as_macos
  old_heartbeat_job
  forget_launchctl
  TEAM_HEARTBEAT_JOB=agent-team.heartbeat run_bin -0 team-timers run
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" ""

  rm "$agents/agent-team.heartbeat.plist"
  age_lease 20
  run_bin -0 --separate-stderr team-timers run
  assert_equal "$stderr" ""
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" ""
  assert_contains "$output" " lease: home-pc renewed the lease, epoch 1"
  [[ -e $HOME/.fake-launchd/agent-team.heartbeat ]]
}

@test "on macOS, A holds, B steals: A's next run inside the old job fences A, writes its log line and record, and unloads its job last" {
  as_macos
  # The fence's team-timers disable runs in teamd's environment, so the teamd setup's lease take
  # started, before the fake Homebrew, ends here and the next client starts one that sees it.
  teamd_test_stop
  local uid
  uid=$(id -u)
  run_bin -0 team-timers enable
  old_heartbeat_job
  stub_reply curl "curl must not be called" 99
  stub_script claude <<'EOF'
case $1 in
  agents) echo '[{"id": "3169fcbd", "name": "coordinator", "status": "busy"}, {"id": "81f08540", "name": "T5-builder", "status": "busy"}]' ;;
  stop) echo "Stopped $2" ;;
  *) exit 127 ;;
esac
EOF
  make_machine laptop
  steal_lease laptop home-pc
  forget_launchctl
  : >"$STUB_CALLS/claude.log"
  TEAM_HEARTBEAT_JOB=agent-team.heartbeat run_bin -0 team-timers run
  [[ $output =~ ^[0-9T:Z-]+" lease: home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc: stopped coordinator (3169fcbd), T5-builder (81f08540); the heartbeat is disabled: teamd keeps serving and runs no heartbeat; agent-team.caffeinate stopped and removed; agent-team.heartbeat removed, and unloads itself when its run in progress ends; team lease take clears the fence"$ ]]
  assert_equal "$output" "$(tail -n 1 "$log")"
  [[ -e $HOME/.local/state/agent-team/fenced && ! -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  assert_equal "$(stub_calls claude)" "$(printf '%s\n' '["agents","--json","--all"]' '["stop","3169fcbd"]' '["stop","81f08540"]')"
  [[ ! -e $agents/agent-team.heartbeat.plist && ! -e $agents/agent-team.caffeinate.plist ]]
  [[ ! -e $HOME/.fake-launchd/agent-team.caffeinate && ! -e $HOME/.fake-launchd/agent-team.heartbeat ]]
  jq -e '.last_run.ended == "fenced"' "$HOME/.local/state/agent-team/health.json"
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" "$(printf '%s\n' \
    "[\"bootout\",\"gui/$uid/agent-team.caffeinate\"]" "[\"bootout\",\"gui/$uid/agent-team.heartbeat\"]")"
  assert_equal "$(heartbeat_calls)" "bootout lock free plist absent"
  assert_equal "$(stub_calls curl)" ""
}

@test "on macOS, enable removes the old heartbeat job's LaunchAgent and boots the job out under the run's lock, and past TEAM_TIMERS_LOCK_SECONDS leaves it to unload itself" {
  as_macos
  local uid lock=$HOME/.local/state/agent-team/heartbeat.lock enabled
  uid=$(id -u)
  enabled="the heartbeat is enabled: teamd runs $REPO_ROOT/bin/team-timers run every 5 minutes, and agent-team.caffeinate keeps this Mac awake while it is enabled"
  old_heartbeat_job
  forget_launchctl
  run_bin -0 --separate-stderr team-timers enable
  assert_equal "$output" "$(printf '%s\n' "teamd installed and started as agent-team-teamd" \
    "door-discord installed and started as agent-team-door-discord" "$enabled; agent-team.heartbeat stopped and removed")"
  assert_equal "$stderr" ""
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" "$(printf '%s\n' \
    "[\"bootstrap\",\"gui/$uid\",\"$agents/agent-team.caffeinate.plist\"]" "[\"bootout\",\"gui/$uid/agent-team.heartbeat\"]")"
  assert_equal "$(heartbeat_calls)" "bootout lock held plist absent"
  [[ ! -e $agents/agent-team.heartbeat.plist && ! -e $HOME/.fake-launchd/agent-team.heartbeat ]]
  flock -n "$lock" true

  # An enable already done, with the old job back: only the old job is removed.
  old_heartbeat_job
  forget_launchctl
  # A wait with no limit would never end, the outer flock holding the lock it waits for, so no
  # stopwatch is needed: the job is left only once the wait gave up.
  TEAM_TIMERS_LOCK_SECONDS=1 run -0 --separate-stderr flock "$lock" "$REPO_ROOT/bin/team-timers" enable
  assert_equal "$output" "$(printf '%s\n' "teamd is running and current" "door-discord is running and current" \
    "$enabled; agent-team.heartbeat removed, and unloads itself when its run in progress ends")"
  assert_equal "$stderr" "team-timers: a heartbeat run still held its lock after 1 s, so agent-team.heartbeat is left to unload itself when that run ends"
  assert_equal "$(stub_calls launchctl | grep -v '"print"')" ""
  assert_equal "$(heartbeat_calls)" ""
  [[ ! -e $agents/agent-team.heartbeat.plist && -e $HOME/.fake-launchd/agent-team.heartbeat ]]
}

@test "status says installed, enabled, the last run from the heartbeat log, the last good run and health; --json says the same" {
  run_bin -0 team-timers status
  assert_equal "$output" "$(printf '%s\n' 'installed: no' 'enabled: no' 'last run: never' 'last good run: never' \
    'health: unknown - no health record yet; the heartbeat writes one each run')"
  run_bin -0 team-timers status --json
  jq -e '. == {installed: false, enabled: false, current: null, last_run: null, last_good_run: null,
    health: "Health: unknown - no health record yet; the heartbeat writes one each run"}' <<<"$output"

  run_bin -0 team-timers enable
  run_bin -0 team-timers run
  local last
  last=$(tail -n 1 "$log" | cut -d' ' -f1)
  [[ $last =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
  local good health
  good=$(jq -r .last_run.start "$HOME/.local/state/agent-team/health.json")
  health=$(TEAM_HOME=$TEAM_HOME "$REPO_ROOT/bin/team-timers" health | head -n 1)
  run_bin -0 team-timers status
  assert_equal "$output" "$(printf '%s\n' 'installed: yes' 'enabled: yes' "last run: $last" "last good run: $good" "health: ${health#Health: }")"
  run_bin -0 team-timers status --json
  jq -e --arg last "$last" --arg good "$good" --arg health "$health" \
    '. == {installed: true, enabled: true, current: true, last_run: $last, last_good_run: $good, health: $health}' <<<"$output"

  # teamd installed but stopped, or serving with no heartbeat-enabled, is not enabled.
  rm "$HOME/.fake-systemd/agent-team-teamd.service.active"
  run_bin -0 team-timers status
  assert_equal "${lines[0]}" "installed: yes"
  assert_equal "${lines[1]}" "enabled: no"
  run_bin -0 team-timers enable
  run_bin -0 team-timers disable
  run_bin -0 team-timers status --json
  jq -e '.installed and (.enabled | not) and .current' <<<"$output"
}

@test "on macOS, status reads teamd and heartbeat-enabled as on Linux, adds caffeinate's job, and --json has the same keys" {
  as_macos
  local unknown='health: unknown - no health record yet; the heartbeat writes one each run'
  run_bin -0 team-timers status
  assert_equal "$output" "$(printf '%s\n' 'installed: no' 'enabled: no' 'caffeinate: not running' 'last run: never' \
    'last good run: never' "$unknown")"
  run_bin -0 team-timers status --json
  jq -e '. == {installed: false, enabled: false, current: null, last_run: null, last_good_run: null,
    health: "Health: unknown - no health record yet; the heartbeat writes one each run"}' <<<"$output"

  run_bin -0 team-timers enable
  run_bin -0 team-timers status
  assert_equal "$output" "$(printf '%s\n' 'installed: yes' 'enabled: yes' 'caffeinate: running' 'last run: never' \
    'last good run: never' "$unknown")"
  run_bin -0 team-timers status --json
  jq -e 'keys == ["current", "enabled", "health", "installed", "last_good_run", "last_run"]
    and .installed and .enabled and .current == true' <<<"$output"

  # Caffeinate's LaunchAgent as an older checkout wrote it is not current.
  echo "<!-- stale -->" >>"$agents/agent-team.caffeinate.plist"
  run_bin -0 team-timers status --json
  jq -e '.installed and .enabled and .current == false' <<<"$output"
  run_bin -0 team-timers status
  assert_equal "${lines[0]}" "installed: yes, but not as this checkout defines it (team-timers enable rewrites it)"
  run_bin -0 team-timers enable

  # Without caffeinate the heartbeat is not enabled.
  launchctl bootout "gui/$(id -u)/agent-team.caffeinate"
  run_bin -0 team-timers status
  assert_equal "${lines[1]}" "enabled: no"
  assert_equal "${lines[2]}" "caffeinate: not running"
  run_bin -0 team-timers enable

  # Disabled: teamd still installed, serving and current, the heartbeat not enabled.
  run_bin -0 team-timers disable
  run_bin -0 team-timers status --json
  jq -e '.installed and (.enabled | not) and .current' <<<"$output"
}

@test "status on Linux refuses a stale teamd and never builds it" {
  unset TEAM_TEAMD
  stub_command cargo
  # A code checkout whose teamd is older than a source of its own.
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/stale-code
  mkdir -p "$CODE_CHECKOUT/crates/teamd/src" "$CODE_CHECKOUT/target/release"
  copy_bin "$CODE_CHECKOUT/bin"
  printf '#!/bin/sh\necho "{\\"installed\\":true,\\"active\\":true,\\"current\\":true}"\n' >"$CODE_CHECKOUT/target/release/teamd"
  chmod +x "$CODE_CHECKOUT/target/release/teamd"
  touch -d '2001-01-01 00:00 UTC' "$CODE_CHECKOUT/target/release/teamd"
  echo 'fn main() {}' >"$CODE_CHECKOUT/crates/teamd/src/main.rs"
  run_bin -1 team-timers status
  assert_equal "$output" "team-timers: teamd is stale: target/release/teamd is older than crates; a script with no wait builds it, or run cargo build --release --locked --bin teamd in $CODE_CHECKOUT"
  assert_equal "$(stub_calls cargo)" ""
}

@test "status says whether the installed job is the one this checkout defines, the PATH it was enabled with aside" {
  run_bin -0 team-timers enable
  # Another shell's PATH is no change: the job keeps the one enable captured.
  PATH=$PATH:$BATS_TEST_TMPDIR/elsewhere run_bin -0 team-timers status --json
  jq -e '.installed and .enabled and .current == true' <<<"$output"
  run_bin -0 team-timers status
  assert_equal "${lines[0]}" "installed: yes"

  # teamd's unit as an older checkout wrote it.
  sed -i 's/ serve$/ serve --old/' "$units/agent-team-teamd.service"
  run_bin -0 team-timers status --json
  jq -e '.installed and .enabled and .current == false' <<<"$output"
  run_bin -0 team-timers status
  assert_equal "${lines[0]}" "installed: yes, but not as this checkout defines it (team-timers enable rewrites it)"
  run_bin -0 team-timers enable
  run_bin -0 team-timers status --json
  jq -e '.current == true' <<<"$output"

  # Another team home's teamd is not this one's.
  sed -i "s#^Environment=\"TEAM_HOME=.*#Environment=\"TEAM_HOME=$HOME/other-home\"#" "$units/agent-team-teamd.service"
  run_bin -0 team-timers status --json
  jq -e '.current == false' <<<"$output"
}

@test "run on the holder renews only once the last renewal is 15 minutes old" {
  local tip
  tip=$(lease_tip)
  run_bin -0 team-timers run
  # Each step's line in the log too; the checkpoint has its own test.
  assert_equal "$output" "$(cat "$log")"
  [[ $(head -n 1 <<<"$output") =~ ^[0-9T:Z-]+" lease: home-pc holds the lease, epoch 1, renewed 0 minutes ago; no renewal due"$ ]]
  assert_contains "$(tail -n 1 <<<"$output")" " checkpoint: "
  assert_equal "$(lease_tip)" "$tip"

  age_lease 10
  tip=$(lease_tip)
  run_bin -0 team-timers run
  assert_contains "$output" "lease: home-pc holds the lease, epoch 1, renewed 10 minutes ago; no renewal due"
  assert_equal "$(lease_tip)" "$tip"

  age_lease 20
  tip=$(lease_tip)
  run_bin -0 team-timers run
  [[ $(head -n 1 <<<"$output") =~ ^[0-9T:Z-]+" lease: home-pc renewed the lease, epoch 1"$ ]]
  [[ $(lease_tip) != "$tip" ]]
  lease_json | jq -e '.holder == "home-pc" and .epoch == 1 and (.renewed_at | fromdateiso8601) > now - 120'

  # A second run right after makes no lease commit.
  tip=$(lease_tip)
  run_bin -0 team-timers run
  assert_contains "$output" "renewed 0 minutes ago; no renewal due"
  assert_equal "$(lease_tip)" "$tip"
  assert_equal "$(grep -c ' lease: ' "$log")" 4
}

@test "run renews at once a lease of its own stamped ahead of this machine's clock" {
  local tip
  age_lease -8
  tip=$(lease_tip)
  run_bin -0 team-timers run
  [[ $(head -n 1 <<<"$output") =~ ^[0-9T:Z-]+" lease: home-pc renewed the lease, epoch 1"$ ]]
  [[ $(lease_tip) != "$tip" ]]
  lease_json | jq -e '(.renewed_at | fromdateiso8601) <= now'

  # Under a minute ahead is two clocks that agree: no renewal, and no negative age.
  age_lease -0.9
  tip=$(lease_tip)
  run_bin -0 team-timers run
  assert_contains "$output" "lease: home-pc holds the lease, epoch 1, renewed 0 minutes ago; no renewal due"
  assert_equal "$(lease_tip)" "$tip"
}

@test "run on the holder checkpoints each time the last checkpoint is 5 minutes old" {
  local state=$HOME/.local/state/agent-team tip
  mkdir -p "$TEAM_HOME/memory/home" "$state"
  echo "- a note" >"$TEAM_HOME/memory/home/MEMORY.md"
  touch -d '-3 minutes' "$state/last-checkpoint"
  tip=$(git -C "${origin:?}" rev-parse dev)
  run_bin -0 team-timers run
  assert_contains "$output" "lease: home-pc holds the lease"
  [[ $(tail -n 1 <<<"$output") =~ ^[0-9T:Z-]+" checkpoint: not due: the last checkpoint was 3 minutes ago (--force makes one now)"$ ]]
  assert_equal "$(git -C "${origin:?}" rev-parse dev)" "$tip"

  # The heartbeat's next run, 5 minutes on, makes one, and so does the one after.
  touch -d '-5 minutes' "$state/last-checkpoint"
  run_bin -0 team-timers run
  [[ $(grep -v ' checkpoint: stage: ' <<<"$output" | tail -n 2) =~ ^[0-9T:Z-]+" checkpoint: team home: committed "[0-9a-f]+" chore: checkpoint and pushed dev"$'\n'[0-9T:Z-]+" checkpoint: lease: the lease is already anchored at line 0"$ ]]
  assert_equal "$(git -C "${origin:?}" diff-tree -r --no-commit-id --name-only dev)" "memory/home/MEMORY.md"
  assert_equal "$(tail -n 1 "$log")" "$(tail -n 1 <<<"$output")"
  # The memory note, which did not change, is not committed again.
  echo "steps" >"$TEAM_HOME/manual-steps.md"
  touch -d '-5 minutes' "$state/last-checkpoint"
  run_bin -0 team-timers run
  [[ $(grep -v ' checkpoint: stage: ' <<<"$output" | tail -n 2) =~ ^[0-9T:Z-]+" checkpoint: team home: committed "[0-9a-f]+" chore: checkpoint and pushed dev"$'\n'[0-9T:Z-]+" checkpoint: lease: the lease is already anchored at line 0"$ ]]
  assert_equal "$(git -C "${origin:?}" diff-tree -r --no-commit-id --name-only dev)" "manual-steps.md"

  # A machine that does not hold the lease never checkpoints, however old the last one.
  run -0 "$REPO_ROOT/bin/team" lease release
  echo "- another note" >>"$TEAM_HOME/memory/home/MEMORY.md"
  touch -d '-30 minutes' "$state/last-checkpoint"
  tip=$(git -C "${origin:?}" rev-parse dev)
  run_bin -0 team-timers run
  assert_equal "$(grep -c checkpoint: <<<"$output")" 0
  assert_equal "$(git -C "${origin:?}" rev-parse dev)" "$tip"
}

@test "a checkpoint that fails is logged and fails the run" {
  local state=$HOME/.local/state/agent-team
  mkdir -p "$TEAM_HOME/memory/home"
  echo "- a note" >"$TEAM_HOME/memory/home/MEMORY.md"
  git -C "${TEAM_HOME:?}" checkout -q --detach
  run_bin -1 team-timers run
  [[ $(grep -E '^[^ ]+ checkpoint: ' <<<"$output" | tail -n 1) =~ ^[0-9T:Z-]+" checkpoint: failed: team home: not on a branch, so the records are not committed"$ ]]
  [[ ! -e $state/last-checkpoint ]]
}

@test "a failed step's line goes to both logs, the same line in each, and a run with no problem adds nothing to the failures log" {
  run_bin -0 team-timers run
  [[ ! -e $failures ]]

  mkdir -p "$TEAM_HOME/memory/home"
  echo "- a note" >"$TEAM_HOME/memory/home/MEMORY.md"
  git -C "${TEAM_HOME:?}" checkout -q --detach
  touch -d '-5 minutes' "$HOME/.local/state/agent-team/last-checkpoint"
  run_bin -1 team-timers run
  # The ledger's commit and the last one each fail, so two lines, the same in both logs and on
  # stdout.
  local line
  line=$(grep ' checkpoint: failed: ' "$log")
  assert_equal "$(cut -d' ' -f2- <<<"$line")" "checkpoint: failed: team home: not on a branch, so the records are not committed
checkpoint: failed: team home: not on a branch, so the records are not committed"
  assert_equal "$(cat "$failures")" "$line"
  assert_equal "$(grep ' checkpoint: failed: ' <<<"$output")" "$line"

  # Back on its branch: the next run's good lines are in the heartbeat log alone.
  git -C "${TEAM_HOME:?}" checkout -q dev
  touch -d '-5 minutes' "$HOME/.local/state/agent-team/last-checkpoint"
  run_bin -0 team-timers run
  assert_contains "$output" " checkpoint: team home: committed "
  assert_equal "$(cat "$failures")" "$line"
}

# Open T1 in a git-pool project, home, on a bare origin, its task directory holding a nested
# repository and a file over 1 MiB, which the checkpoint's archive leaves out, each named; and
# make the team home's origin refuse every wip ref, so its snapshot push fails.
open_task_refused_wip() {
  open_task
  local dir=$HOME/slots/home/1/.scratch/task
  git init -q "$dir/clone"
  head -c 2M /dev/zero >"$dir/big.bin"
  printf '#!/bin/sh\nwhile read old new ref; do case $ref in refs/heads/wip/*) echo "the test refuses wip" >&2; exit 1 ;; esac; done\n' \
    >"$origin/hooks/pre-receive"
  chmod +x "$origin/hooks/pre-receive"
}

# A task's worktree of the registered project home, with a task directory in it, for a checkpoint to
# snapshot.
open_task() {
  make_repo home >/dev/null
  printf '.scratch/\n' >"$HOME/projects/home/.gitignore"
  git -C "${HOME:?}/projects/home" add .gitignore
  git -C "${HOME:?}/projects/home" commit -q -m "chore: ignore scratch"
  git -C "${HOME:?}/projects/home" push -q origin main
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[home]
repo = "owner/home"
path = "projects/home"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[home.pool]
provider = "git"
slots = ["slots/home/1"]
TOML
  scan_values_empty
  discord_stub 1563000000000000001
  stub_script curl <<'SH'
[[ ! -f $STUB_FIXTURES/inbox.sh ]] || source "$STUB_FIXTURES/inbox.sh"
echo '{"id":"1563000000000000001"}'
SH
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
}

@test "a worktree skipped at the checkpoint's deadline is no failed step while its snapshot is under an hour old, and is one, reaching the health view and the sweep, once it is an hour old" {
  local state=$HOME/.local/state/agent-team
  open_task
  # The heartbeat's checkpoint is the real one, given a deadline of 0 s in place of 120: the
  # worktree is skipped, the records committed.
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  mv "$CODE_CHECKOUT/bin/team-checkpoint" "$CODE_CHECKOUT/bin/team-checkpoint-real"
  printf '#!/usr/bin/env bash\nexec "$(dirname "$0")/team-checkpoint-real" --deadline 0\n' >"$CODE_CHECKOUT/bin/team-checkpoint"
  chmod +x "$CODE_CHECKOUT/bin/team-checkpoint"
  run_bin -0 team-timers run
  assert_contains "$output" " checkpoint: T1 home: skipped: the checkpoint has run "
  [[ ! -e $state/heartbeat-failures.log && -e $state/last-checkpoint ]]
  assert_equal "$(jq -r '.steps | has("checkpoint")' "$state/health.json")" false
  # Run after run skips it, its first skip kept from the first run, and no run is a failure: the
  # health view has no problem, and the sweep, whose open task has no worker, a finding of its
  # own, none of the checkpoint's.
  touch -d '-5 minutes' "$state/last-checkpoint"
  run_bin -0 team-timers run
  assert_contains "$output" " checkpoint: T1 home: skipped: the checkpoint has run "
  [[ ! -e $state/heartbeat-failures.log && -e $state/checkpoint-first ]]
  touch -d '-5 minutes' "$state/last-checkpoint"
  run_bin -0 team-timers run
  run_bin -0 team-timers health --json
  jq -e '.problems == []' <<<"$output"
  run_bin -1 team-sweep --json
  jq -e 'all(.[]; .kind != "checkpoint-stale")' <<<"$output"

  # An hour and ten minutes of skips in a row make its snapshot that old: a failed step.
  printf 'T1 home\t%s\n' "$(($(date +%s) - 4201))" >"$state/checkpoint-first"
  touch -d '-5 minutes' "$state/last-checkpoint"
  run_bin -1 team-timers run
  assert_contains "$(cat "$state/heartbeat-failures.log")" " checkpoint: failed: T1 home: skipped at the deadline of each checkpoint for 70 minutes"
  touch -d '-5 minutes' "$state/last-checkpoint"
  run_bin -1 team-timers run
  run_bin -1 team-timers health --json
  jq -e '.problems[] | select(.key == "checkpoint") | .alerting and .sweep == "checkpoint-stale"' <<<"$output"
  run_bin -1 team-sweep --json
  jq -e 'any(.[]; .kind == "checkpoint-stale" and (.text | contains("T1 home")))' <<<"$output"
}

@test "a failed checkpoint logs its own failure lines, never the archive's notes, which are ordinary lines" {
  open_task_refused_wip
  run_bin -1 team-timers run
  assert_equal "$output" "$(cat "$log")"
  [[ $output =~ " checkpoint: T1 home: left out of tasks/T1/scratch: clone (nested repository)"$'\n'[0-9T:Z-]+" checkpoint: T1 home: left out of tasks/T1/scratch: big.bin (over 1 MiB)"$'\n'[0-9T:Z-]+" checkpoint: T1 home: archived .scratch/task to tasks/T1/scratch"$'\n' ]]
  assert_equal "$(grep -c ' checkpoint: failed: ' <<<"$output")" 1
  [[ $(grep ' checkpoint: failed: ' <<<"$output") =~ ^[0-9T:Z-]+" checkpoint: failed: T1 home: cannot push wip/home/T1 to the team home's origin: failed to push some refs to "[^$'\n']+$ ]]
  [[ $(grep ' failed: ' <<<"$output") != *"left out"* ]]
  [[ ! -e $HOME/.local/state/agent-team/last-checkpoint ]]

  # More failures are more lines, in the checkpoint's order: a detached team home fails its
  # ledger commit, first, and its last commit.
  git -C "${TEAM_HOME:?}" checkout -q --detach
  run_bin -1 team-timers run
  [[ $(grep ' checkpoint: failed: ' <<<"$output") =~ ^[0-9T:Z-]+" checkpoint: failed: team home: not on a branch, so the records are not committed"$'\n'[0-9T:Z-]+" checkpoint: failed: T1 home: cannot push wip/home/T1 to the team home's origin: "[^$'\n']+$'\n'[0-9T:Z-]+" checkpoint: failed: team home: not on a branch, so the records are not committed"$ ]]
}

# Run the heartbeat from a code checkout of the test's own (CODE_CHECKOUT) whose team-checkpoint
# is the bash script on stdin, for a checkpoint no real sandbox makes cheaply: fake_checkpoint
fake_checkpoint() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team-checkpoint"
  { echo '#!/usr/bin/env bash'; cat; } >"$CODE_CHECKOUT/bin/team-checkpoint"
  chmod +x "$CODE_CHECKOUT/bin/team-checkpoint"
}

# The processes whose ids are listed in the file <file> that still run, one line each.
still_running() {
  local pid
  while read -r pid; do
    if [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; then echo "$pid still runs"; fi
  done <"$1"
}

@test "the checkpoint is given a deadline for its worktrees of two fifths of its limit" {
  fake_checkpoint <<'SH'
echo "given: $*"
SH
  run_bin -0 team-timers run
  assert_contains "$output" " checkpoint: given: --deadline 120"
  TEAM_TIMERS_CHECKPOINT_SECONDS=100 run_bin -0 team-timers run
  assert_contains "$output" " checkpoint: given: --deadline 40"
}

@test "a checkpoint with more than 20 problem lines logs 20 of them and a count of the rest" {
  # 23 lines would need 23 broken worktrees.
  fake_checkpoint <<'SH'
for n in {1..22}; do echo "team-checkpoint: T$n home: cannot push wip/home/T$n" >&2; done
echo "team-checkpoint: warning: usage: cannot export" >&2
exit 1
SH
  run_bin -1 team-timers run
  local logged
  logged=$(grep -E '^[^ ]+ checkpoint: ' <<<"$output")
  assert_equal "$(grep -c . <<<"$logged")" 21
  [[ $(head -n 1 <<<"$logged") =~ " checkpoint: failed: T1 home: cannot push wip/home/T1"$ ]]
  [[ $(sed -n 20p <<<"$logged") =~ " checkpoint: failed: T20 home: cannot push wip/home/T20"$ ]]
  [[ $(tail -n 1 <<<"$logged") =~ " checkpoint: failed: and 3 more problem lines"$ ]]
}

@test "a good checkpoint with a warning logs it, and the run still exits 0" {
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/projects" "$HOME/.claude/projects"
  mkdir -p "$TEAM_HOME/usage/home-pc"
  echo "not json" >"$TEAM_HOME/usage/home-pc/2026-10-21.jsonl"
  run_bin -0 team-timers run
  assert_contains "$output" " checkpoint: warning: usage: cannot export: $TEAM_HOME/usage/home-pc/2026-10-21.jsonl holds a line that is no usage line; fix or remove it; the next checkpoint exports it"
  [[ $output != *"checkpoint: failed:"* ]]
  [[ -e $HOME/.local/state/agent-team/last-checkpoint ]]
  assert_equal "$(problems)" "checkpoint: warning: usage: cannot export: $TEAM_HOME/usage/home-pc/2026-10-21.jsonl holds a line that is no usage line; fix or remove it; the next checkpoint exports it"
}

@test "a checkpoint still running at its time limit is stopped with what it started, logged, and the later steps still run" {
  docker_machine
  stack_json '{"heartbeat_janitor": true, "heartbeat_sweep": false}'
  add_loose 200
  # A checkpoint deaf to SIGTERM, as a hung git under it may be, with a child of its own.
  local hung=$BATS_TEST_TMPDIR/hung
  fake_checkpoint <<SH
trap '' TERM
echo "stage: ledger, 0.1 s in (lease check took 0.100 s, cpu 0.010 s)"
echo "stage: T1 home: pushes, 0.2 s in (T1 home: snapshots took 0.100 s, cpu 0.010 s)"
echo "a line before it hangs"
command -p sleep 30 &
echo "\$!" >>'$hung'
echo "\$\$" >>'$hung'
wait
SH
  TEAM_TIMERS_CHECKPOINT_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -1 team-timers run
  assert_equal "$output" "$(cat "$log")"
  # With no good checkpoint yet, its first failure alerts, before the later steps.
  assert_equal "$(steps "$output")" "lease checkpoint alert pack janitor"
  assert_equal "$(grep -E '^[^ ]+ checkpoint: ' <<<"$output" | cut -d' ' -f2-)" "checkpoint: stage: ledger, 0.1 s in (lease check took 0.100 s, cpu 0.010 s)
checkpoint: stage: T1 home: pushes, 0.2 s in (T1 home: snapshots took 0.100 s, cpu 0.010 s)
checkpoint: a line before it hangs
checkpoint: failed: its last stage: T1 home: pushes, 0.2 s in (T1 home: snapshots took 0.100 s, cpu 0.010 s)
checkpoint: failed: timed out after 1 s"
  # The failures log, kept when the heartbeat log's trimming has dropped the stage lines, has the
  # last.
  assert_contains "$(problems)" "checkpoint: failed: its last stage: T1 home: pushes, 0.2 s in"
  [[ -s $(day_report) ]]
  assert_equal "$(grep -c . "$hung")" 2
  assert_equal "$(still_running "$hung")" ""
  flock -n "$HOME/.local/state/agent-team/heartbeat.lock" true
}

@test "a checkpoint that fails, and one that exits 75, are each a failed step: the pack and the janitor still run, and the run exits 1" {
  docker_machine
  stack_json '{"heartbeat_janitor": true, "heartbeat_sweep": false}'
  add_loose 200
  mkdir -p "$TEAM_HOME/memory/home"
  echo "- a note" >"$TEAM_HOME/memory/home/MEMORY.md"
  git -C "${TEAM_HOME:?}" checkout -q --detach
  run_bin -1 team-timers run
  # With no good checkpoint yet, its first failure alerts, before the later steps.
  assert_equal "$(steps "$output")" "lease checkpoint alert pack janitor"
  [[ $(grep ' checkpoint: failed: ' <<<"$output" | head -n 1) =~ ^[0-9T:Z-]+" checkpoint: failed: team home: not on a branch, so the records are not committed"$ ]]
  assert_contains "$(grep ' pack: ' <<<"$output")" "pack: packed "
  [[ -s $(day_report) ]]
  [[ ! -e $HOME/.local/state/agent-team/last-checkpoint ]]

  # 75: another checkpoint still running, or the lease unconfirmed.
  git -C "${TEAM_HOME:?}" checkout -q dev
  rm "$(day_report)"
  add_loose 200
  fake_checkpoint <<'SH'
echo "team-checkpoint: another checkpoint is still running" >&2
exit 75
SH
  run_bin -1 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint pack janitor"
  assert_equal "$(grep ' checkpoint: ' <<<"$output" | cut -d' ' -f2-)" "checkpoint: failed: another checkpoint is still running"
  [[ -s $(day_report) ]]
}

@test "a run still going at its time limit is stopped with everything it started, logged, exits 1, and the next run takes the lock" {
  # A session list that never answers and is deaf to SIGTERM, under a step's own timeout, whose
  # process group the run's own signal does not reach. Only that first one hangs: teamd's, read
  # when the alerts are judged after the time limit, answers.
  local hung=$BATS_TEST_TMPDIR/hung
  stub_script claude <<SH
[[ \$1 == agents ]] || exit 0
[[ -s '$hung' ]] && { echo '[]'; exit 0; }
trap '' TERM
echo "\$\$" >>'$hung'
command -p sleep 30
SH
  local start=$SECONDS
  TEAM_TIMERS_RUN_SECONDS=$HANG_RUN_SECONDS TEAM_TIMERS_KILL_SECONDS=1 run_bin -1 team-timers run
  ((SECONDS - start < HANG_RUN_SECONDS + 17))
  assert_equal "$output" "$(cat "$log")"
  [[ $(tail -n 1 <<<"$output") =~ ^[0-9T:Z-]+" run: failed: timed out after $HANG_RUN_SECONDS s"$ ]]
  (($(grep -c . "$hung") >= 1))
  assert_equal "$(still_running "$hung")" ""
  flock -n "$HOME/.local/state/agent-team/heartbeat.lock" true

  rm "$STUB_FIXTURES/claude.sh"
  stub_reply claude "$COORDINATOR"
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
}

# The ids of the processes this test started (own_pids) whose arguments are exactly "sleep
# $TEAM_TIMERS_RUN_SECONDS", each killed, so a run that leaves one never holds the file's run open.
leftover_timers() {
  local pid
  own_pids | while read -r pid; do
    [[ $(command -p ps -o args= -p "$pid" 2>/dev/null) == "sleep $TEAM_TIMERS_RUN_SECONDS" ]] || continue
    kill -KILL "$pid" 2>/dev/null || true
    echo "$pid"
  done
}

@test "a run leaves no timer behind, even when the process list misses the timer's sleep" {
  # The parent ids' snapshot taken before the timer's sleep was forked: it waits for that sleep,
  # then lists every process but the sleeps. Every other form reads the real table.
  stub_command ps
  stub_script ps <<'SH'
if [[ $* == "-A -o pid=,ppid=" ]]; then
  for ((i = 0; i < 50; i++)); do
    command -p ps -A -o args= | grep -x "sleep $TEAM_TIMERS_RUN_SECONDS" >/dev/null && break
    command -p sleep 0.1
  done
  command -p ps -A -o pid=,ppid=,comm= | awk '$3 != "sleep" && $3 !~ /\/sleep$/ { print $1, $2 }'
  exit 0
fi
command -p ps "$@"
exit
SH
  # A run limit no other run on the machine has, since the test reads every process, another copy
  # of this file's among them: 5000000 plus this test's process id, which no live test shares.
  export TEAM_TIMERS_RUN_SECONDS=$((5000000 + $$))
  local lock=$HOME/.local/state/agent-team/heartbeat.lock
  mkdir -p "${lock%/*}"

  # A run that finds the lock held skips: the outer flock holds the lock until the run ends, so a
  # run that waited for it without a limit would never end. A wait with a limit would pass here,
  # slowly, since no stopwatch judges it.
  flock "$lock" "$REPO_ROOT/bin/team-timers" run >"$BATS_TEST_TMPDIR/out" 2>&1 || true
  assert_contains "$(cat "$BATS_TEST_TMPDIR/out")" "run: another run is still going; skipped"
  assert_equal "$(leftover_timers)" ""

  # And an ordinary run. Its timer sleeps for the run limit above, some 5 million seconds, so a run
  # that waited on it would not return, and no stopwatch is needed to tell that from a run on a
  # loaded machine.
  run_bin -0 team-timers run
  assert_equal "$(leftover_timers)" ""
}

@test "a run on the holder runs no inbox step and writes no waiting.json, teamd keeping the inbox" {
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
  assert_equal "$(inbox_calls)" ""
  [[ ! -e $TEAM_HOME/waiting.json ]]
}

# Append T<n>'s thread and opened, of project agent-team, to <team home>'s ledger (default
# TEAM_HOME), as opened_task does for proj: agent_team_task <task> [<team home>]
agent_team_task() {
  jq -cn --arg task "$1" '"2026-01-01T00:00:00Z" as $ts
    | {ts: $ts, task: $task, event: "conversation", conversation: "1563000000000000000"},
      {ts: $ts, task: $task, event: "opened", project: "agent-team", path: "feature", type: "feat", title: "X",
       branch: "feat/\($task)-x", base: "dev", base_sha: "0000000000000000000000000000000000000000",
       worktree: "/w/\($task)"}' >>"${2:-$TEAM_HOME}/ledger.jsonl"
}

# An approved proposal of agent-team that T<n>'s plan cites on a "From the queue:" line, with
# T<n>'s opened in the ledger, logged by hand under <team home> (default TEAM_HOME), so a home whose
# machine does not hold the lease gets one too; the test's teamd stops, so the next call reads it:
# cited_proposal <id> <task> [<team home>]
cited_proposal() {
  local home=${3:-$TEAM_HOME} hash
  agent_team_task "$2" "$home"
  hash=$(printf '# %s\n' "$1" | sha256sum | cut -d' ' -f1)
  mkdir -p "$home/proposals" "$home/tasks/$2"
  printf '# %s\n' "$1" >"$home/proposals/$hash.md"
  jq -cn --arg id "$1" --arg hash "$hash" '"2026-01-01T00:00:00Z" as $ts
    | {ts: $ts, task: "team", event: "proposal-proposed", proposal: $id, kind: "work", project: "agent-team",
       summary: "the work of \($id)", priority: 2, size: "S", body: $hash},
      {ts: $ts, task: "team", event: "proposal-approved", proposal: $id, by: "coordinator", body: $hash}' \
    >>"$home/ledger.jsonl"
  printf '# Plan\n\n## Why\n\nFrom the queue: `%s`: the work of %s\n' "$1" "$1" >>"$home/tasks/$2/plan.md"
  teamd_test_stop
}

# The proposals linked under <team home> (default TEAM_HOME), "<task> <id>" a line each.
linked() {
  jq -r 'select(.event == "proposal-opened") | "\(.task) \(.proposal)"' "${1:-$TEAM_HOME}/ledger.jsonl"
}

# The next heartbeat round, five minutes after the last: teamd's last read of the session list,
# kept 10 s (team_core::sessions::POLL_EVERY), is stale by then, so the round's first team notice
# judge reads the list afresh. The test's runs come seconds apart, so the next team call starts a
# fresh teamd in its stead.
next_round() {
  teamd_test_stop
}

# laptop's team home drops what the test wrote in it and pulls, as a machine about to steal must:
# the outage's notice lines moved home-pc's ledger, and the lease's anchor with it.
laptop_pulls() {
  git -C "${BATS_TEST_TMPDIR:?}/machines/laptop/team" reset -q --hard
  git -C "${BATS_TEST_TMPDIR:?}/machines/laptop/team" clean -qfd
  git -C "${BATS_TEST_TMPDIR:?}/machines/laptop/team" pull -q
}

# The queue step's lines of a run's output, without their times.
queue_lines() {
  grep -E '^[^ ]+ queue: ' <<<"$1" | cut -d' ' -f3- || true
}

@test "a proposal an open task's plan cites is linked to that task by one heartbeat run, with no hand edit" {
  cited_proposal node-pin T5
  run_bin -0 team-timers run
  assert_equal "$(queue_lines "$output")" "linked node-pin to T5: its plan cites it"
  assert_equal "$(linked)" "T5 node-pin"
  run_bin -0 team-timers run
  assert_equal "$(queue_lines "$output")" ""
  assert_equal "$(linked)" "T5 node-pin"
}

@test "the queue step tidies after the ledger step and before the coordinator step, logging each line as queue: <line>" {
  cited_proposal node-pin T5
  # ledger: a line no reader can parse; coordinator: no session named coordinator is live.
  echo 'not json' >>"$TEAM_HOME/ledger.jsonl"
  stub_reply claude '[]'
  run_bin -1 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint ledger queue coordinator alert"
  assert_equal "$(queue_lines "$output")" "linked node-pin to T5: its plan cites it"
}

@test "the queue step never runs off the lease, offline or on a fenced machine, and runs after the back step" {
  make_machine laptop
  cited_proposal laptop T5 "$BATS_TEST_TMPDIR/machines/laptop/team"
  on_machine laptop run_bin -0 team-timers run
  assert_equal "$(queue_lines "$output")" ""
  assert_equal "$(linked "$BATS_TEST_TMPDIR/machines/laptop/team")" ""

  cited_proposal node-pin T5
  stub_sleep </dev/null
  discord_answers
  cut_origin
  run_bin -75 team-timers run
  run_bin -75 team-timers run
  assert_equal "$(queue_lines "$output")" ""
  assert_equal "$(linked)" ""
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "back checkpoint queue"
  assert_equal "$(linked)" "T5 node-pin"

  laptop_pulls
  steal_lease laptop home-pc
  cited_proposal fenced T6
  run_bin -0 team-timers run
  assert_contains "$output" "fenced home-pc"
  run_bin -0 team-timers run
  assert_contains "$output" "home-pc is fenced since "
  assert_equal "$(queue_lines "$output")" ""
  assert_equal "$(linked)" "T5 node-pin"
}

@test "a queue step that fails is logged with its reason and fails no other step and not the run" {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team"
  printf '#!/bin/sh\nif [ "$1 $2" = "queue tidy" ]; then echo "teamd does not answer" >&2; exit 1; fi\nexec %q "$@"\n' \
    "$REPO_ROOT/bin/team" >"$CODE_CHECKOUT/bin/team"
  chmod +x "$CODE_CHECKOUT/bin/team"
  # While the ledger holds no proposal there is nothing to tidy, so the step asks teamd nothing.
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
  cited_proposal node-pin T5
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint queue"
  assert_equal "$(queue_lines "$output")" "failed: teamd does not answer"
  assert_contains "$(problems)" "queue: failed: teamd does not answer"
  assert_equal "$(jq -r '.steps.queue.reason' "$HOME/.local/state/agent-team/health.json")" "teamd does not answer"
}

@test "TEAM_TIMERS_QUEUE_SECONDS replaces the queue step's 60 s, after which it is stopped with what it started, failing its step alone" {
  local hung=$BATS_TEST_TMPDIR/hung
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team"
  # team queue tidy hangs, deaf to SIGTERM, with a child of its own; every other team call runs
  # as this checkout's does.
  cat >"$CODE_CHECKOUT/bin/team" <<SH
#!/usr/bin/env bash
[[ "\$1 \$2" == "queue tidy" ]] || exec '$REPO_ROOT/bin/team' "\$@"
trap '' TERM
echo "given: \$*"
command -p sleep 3000 &
echo "\$!" >>'$hung'
wait
SH
  chmod +x "$CODE_CHECKOUT/bin/team"
  cited_proposal node-pin T5
  # The sleep runs 3,000 s, past any test limit: a step not stopped holds the run, so the proof is
  # the sleep gone when the run returns, and no stopwatch judges it.
  TEAM_TIMERS_QUEUE_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  assert_equal "$(queue_lines "$output")" "given: queue tidy
failed: timed out after 1 s"
  assert_contains "$(problems)" "queue: failed: timed out after 1 s"
  assert_equal "$(still_running "$hung")" ""
  grep -q '^QUEUE_TIMEOUT=${TEAM_TIMERS_QUEUE_SECONDS:-60}$' "$REPO_ROOT/bin/team-timers"
}

# The services step's lines of a run's output, without their times.
services_lines() {
  grep -E '^[^ ]+ services: ' <<<"$1" | cut -d' ' -f3- || true
}

@test "the services step passes with teamd and door-discord current, and fails its step alone, with why, for one not installed, stopped, outdated or a status it cannot read" {
  export SERVICES_STATUS_REAL=1
  local record=$HOME/.local/state/agent-team/health.json
  run_bin -0 team-timers run
  assert_equal "$(services_lines "$output")" "failed: teamd is not installed; door-discord is not installed"
  assert_contains "$(problems)" "services: failed: teamd is not installed; door-discord is not installed"
  assert_equal "$(jq -r .steps.services.reason "$record")" "teamd is not installed; door-discord is not installed"

  run_bin -0 team-timers enable
  run_bin -0 team-timers run
  assert_equal "$(services_lines "$output")" ""
  assert_equal "$(jq -c .steps.services "$record")" null

  systemctl --user stop agent-team-door-discord.service
  sed -i 's/ serve$/ serve --old/' "$units/agent-team-teamd.service"
  run_bin -0 team-timers run
  assert_equal "$(services_lines "$output")" "failed: teamd is not current; door-discord is not active"
  systemctl --user start agent-team-door-discord.service
  run_bin -0 team-timers enable

  sed -i 's/ serve$/ serve --old/' "$units/agent-team-door-discord.service"
  run_bin -0 team-timers run
  assert_equal "$(services_lines "$output")" "failed: door-discord is not current"
  run_bin -0 team-timers enable

  # A status that does not come back is stopped at the step's time limit, and the run goes on.
  stub_command teamd
  stub_script teamd <<SH
[[ "\$*" != "service status --json" ]] || command -p sleep 3000
exec '$TEAM_TEAMD' "\$@"
SH
  TEAM_TEAMD=$BATS_TEST_TMPDIR/stubs/teamd TEAM_TIMERS_SERVICES_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 \
    run_bin -0 team-timers run
  assert_equal "$(services_lines "$output")" "failed: the service status timed out after 1 s"
  grep -q '^SERVICES_TIMEOUT=${TEAM_TIMERS_SERVICES_SECONDS:-20}$' "$REPO_ROOT/bin/team-timers"

  # A service manager that does not answer: the status's last line on stderr is the reason.
  : >"$HOME/.fake-systemd/down"
  run_bin team-timers run
  assert_contains "$(services_lines "$output")" "Failed to connect to user scope bus"
}

# The lines of the digest step in <output>, each without its time and step.
digest_lines() {
  grep -E '^[^ ]+ digest: ' <<<"$1" | cut -d' ' -f3- || true
}

# Run team-timers from a code checkout of the test's own whose team-digest records each call's
# arguments in $BATS_TEST_TMPDIR/digest-calls and answers with $STUB_FIXTURES/digest.out on stdout,
# digest.err on stderr and digest.status (default 0), and whose team-thread archive prints one
# line, so the order of the two steps shows in the log.
digest_stub() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team-digest" "$CODE_CHECKOUT/bin/team-thread"
  cat >"$CODE_CHECKOUT/bin/team-digest" <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$BATS_TEST_TMPDIR/digest-calls"
[[ ! -f $STUB_FIXTURES/digest.out ]] || cat "$STUB_FIXTURES/digest.out"
[[ ! -f $STUB_FIXTURES/digest.err ]] || cat "$STUB_FIXTURES/digest.err" >&2
exit "$(cat "$STUB_FIXTURES/digest.status" 2>/dev/null || echo 0)"
SH
  printf '%s\n' '#!/usr/bin/env bash' 'echo "archived 1563000000000000701 T7'"'"'s thread: T7 · agent-team · Done"' \
    >"$CODE_CHECKOUT/bin/team-thread"
  chmod +x "$CODE_CHECKOUT/bin/team-digest" "$CODE_CHECKOUT/bin/team-thread"
}

# How many messages the stub Discord holds in #assistant.
assistant_messages() {
  find "$DISCORD_STUB_DIR" -name 'message-1570965039278596199-*.json' | wc -l
}

@test "on the holder the digest step runs team-digest run after the threads step, posting the due digest in #assistant, each line logged" {
  # The real team-digest: a check-in at 12:00 UTC, the sandbox's now, posted by team inbox through
  # the test's door to the stub Discord.
  discord_stub 1569000000000000001
  mkdir -p "$TEAM_HOME/assistant"
  echo '{"zone": "UTC", "times": ["12:00"]}' >"$TEAM_HOME/assistant/digest.json"
  run_bin -0 team-timers run
  assert_equal "$output" "$(cat "$log")"
  local posted
  posted=$(digest_lines "$output" | grep '^posted ')
  [[ $posted =~ ^posted\ the\ check-in\ digest\ due\ 2026-11-15\ 12:00\ UTC:\ https://discord\.com/channels/1560000000000000000/1570965039278596199/1569[0-9]{15}$ ]]
  assert_equal "$(assistant_messages)" 1
  jq -se 'map(.state) == ["posting", "posted"] and .[1].machine == "home-pc"' "$TEAM_HOME/assistant/digests.jsonl"
  jq -e '(.steps | has("digest") | not) and .last_run.ended == "ok"' "$HOME/.local/state/agent-team/health.json"

  # The next run finds the slot posted and logs nothing.
  run_bin -0 team-timers run
  assert_equal "$(digest_lines "$output")" ""
  assert_equal "$(assistant_messages)" 1

  # After the threads step and before the next step that logs.
  digest_stub
  echo "posted the check-in digest due 2026-11-15 12:00 UTC: https://discord.com/channels/1/2/3" >"$STUB_FIXTURES/digest.out"
  run_bin -0 team-timers run
  assert_equal "$(cat "$BATS_TEST_TMPDIR/digest-calls")" "run"
  [[ " $(steps "$output") " == *" threads digest "* ]]
  assert_equal "$(digest_lines "$output")" "posted the check-in digest due 2026-11-15 12:00 UTC: https://discord.com/channels/1/2/3"
}

@test "a digest step that fails fails alone, the run still ending 0, and 12 runs in a row raise step-digest" {
  digest_stub
  echo "team-digest: the check-in digest due 2026-11-15 12:00 UTC is not posted: Discord refused the post of the digest: curl: (22) The requested URL returned error: 500" \
    >"$STUB_FIXTURES/digest.err"
  echo 1 >"$STUB_FIXTURES/digest.status"
  run_bin -0 team-timers run
  local reason="the check-in digest due 2026-11-15 12:00 UTC is not posted: Discord refused the post of the digest: curl: (22) The requested URL returned error: 500"
  assert_equal "$(digest_lines "$output")" "failed: $reason"
  assert_contains "$(problems)" "digest: failed: $reason"
  local state=$HOME/.local/state/agent-team
  jq -e --arg reason "$reason" '.steps.digest.runs == 1 and .steps.digest.reason == $reason and .last_run.ended == "ok"' "$state/health.json"

  jq '.steps.digest.runs = 11' "$state/health.json" >"$state/health.json.new"
  mv "$state/health.json.new" "$state/health.json"
  run_bin -0 team-timers run
  run_bin -1 team-timers health --json
  jq -e 'first(.problems[] | select(.key == "step-digest")) | .alerting and (.text | contains("(12 runs)"))' <<<"$output"

  # A run that posts clears it.
  rm "$STUB_FIXTURES/digest.err" "$STUB_FIXTURES/digest.status"
  run_bin -0 team-timers run
  jq -e '.steps | has("digest") | not' "$state/health.json"
}

@test "TEAM_TIMERS_DIGEST_SECONDS replaces the digest step's 120 s, after which it is stopped with what it started, failing its step alone" {
  local hung=$BATS_TEST_TMPDIR/hung
  digest_stub
  cat >"$CODE_CHECKOUT/bin/team-digest" <<SH
#!/usr/bin/env bash
trap '' TERM
echo "given: \$*"
command -p sleep 3000 &
echo "\$!" >>'$hung'
wait
SH
  # The sleep runs 3,000 s, past any test limit: a step not stopped holds the run, so the proof is
  # the sleep gone when the run returns, and no stopwatch judges it.
  TEAM_TIMERS_DIGEST_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  assert_equal "$(digest_lines "$output")" "given: run
failed: timed out after 1 s"
  assert_contains "$(problems)" "digest: failed: timed out after 1 s"
  assert_equal "$(still_running "$hung")" ""
  grep -q '^DIGEST_TIMEOUT=${TEAM_TIMERS_DIGEST_SECONDS:-120}$' "$REPO_ROOT/bin/team-timers"
}

@test "the digest step never runs off the lease, offline or on a fenced machine" {
  digest_stub
  make_machine laptop
  on_machine laptop run_bin -0 team-timers run
  [[ ! -e $BATS_TEST_TMPDIR/digest-calls ]]

  stub_sleep </dev/null
  discord_answers
  cut_origin
  run_bin -75 team-timers run
  run_bin -75 team-timers run
  [[ ! -e $BATS_TEST_TMPDIR/digest-calls ]]
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"

  steal_lease laptop home-pc
  run_bin -0 team-timers run
  assert_contains "$output" "fenced home-pc"
  run_bin -0 team-timers run
  assert_contains "$output" "home-pc is fenced since "
  [[ ! -e $BATS_TEST_TMPDIR/digest-calls ]]
}

# One ledger line per line on stdin, in order: "launch <task> <role> <session> <worktree>" or
# "<task> <jq object of the event's other fields>".
log_events() {
  local kind more task role session wt
  while read -r kind more; do
    if [[ $kind == launch ]]; then
      read -r task role session wt <<<"$more"
      jq -cn --arg t "$task" --arg r "$role" --arg s "$session" --arg wt "$wt" '{ts: (now | todate), task: $t,
        event: "launch", role: $r, session: $s, worktree: $wt, toolkits: [], machine: "home-pc"}'
    else
      jq -cn --arg t "$kind" "{ts: (now | todate), task: \$t} + ($more)"
    fi
  done >>"$TEAM_HOME/ledger.jsonl"
}

# The claude stub for the finished step: claude agents --json lists $STUB_FIXTURES/agents.json, or
# fails while $STUB_FIXTURES/agents-fail is there; claude stop succeeds unless the id is in
# $STUB_FIXTURES/stop-fails, and hangs, deaf to SIGTERM, when it is in $STUB_FIXTURES/stop-hangs.
finished_stub() {
  : >"$STUB_FIXTURES/stop-fails"
  stub_script claude <<'SH'
if [[ $1 == agents ]]; then
  if [[ -e $STUB_FIXTURES/agents-fail ]]; then echo "cannot reach the daemon" >&2; exit 1; fi
  cat "$STUB_FIXTURES/agents.json"; exit 0
fi
if [[ $1 == stop ]]; then
  if grep -qx "$2" "$STUB_FIXTURES/stop-fails"; then echo "no such session $2" >&2; exit 1; fi
  if grep -qx "$2" "$STUB_FIXTURES/stop-hangs" 2>/dev/null; then echo "$$" >>"$STUB_FIXTURES/stop-pids"; trap '' TERM; exec sleep 3000; fi
  echo "Stopped $2"; exit 0
fi
echo "claude stub: unplanned call: $*" >&2; exit 127
SH
}

# Open tasks' workers, each listed live: T9's idle planner and reviewer, each handed on by a done
# of its session; its idle builder of the first worktree, whose pr is out with no later builder
# launch there; its idle builder of the second worktree, handed on by a ticket-done and the later
# builder launch there, which is idle with nothing of its own since; reviewers handed on by their
# done but busy, waiting for input, starting and with no status; an idle ops session with a done.
# T8's idle planner, with no event of its own since its launch, T6's idle planner, handed on by
# its done but kept until its plan is approved, since a refusal of its tickets goes back to it,
# and closed T7's idle reviewer, handed on by its done.
finished_workers() {
  local wt1=$HOME/slots/proj/1 wt2=$HOME/slots/proj/2
  log_events <<LINES
launch T9 planner 11111111 $wt1
launch T9 builder 22222222 $wt1
launch T9 reviewer 33333333 $wt1
launch T9 builder 44444444 $wt2
launch T9 reviewer 55555555 $wt1
launch T9 reviewer 5a5a5a5a $wt1
launch T9 reviewer 5b5b5b5b $wt1
launch T9 reviewer 5c5c5c5c $wt1
launch T9 ops 66666666 $wt1
T9 {event: "done", role: "planner", session: "11111111"}
T9 {event: "plan-approved", by: "coordinator"}
T9 {event: "pr", url: "https://github.com/o/r/pull/1", head: "abc1234"}
T9 {event: "done", role: "reviewer", session: "33333333"}
T9 {event: "ticket-done", ticket: "01", commits: ["abc1234"]}
launch T9 builder 45454545 $wt2
T9 {event: "done", role: "reviewer", session: "55555555"}
T9 {event: "done", role: "reviewer", session: "5a5a5a5a"}
T9 {event: "done", role: "reviewer", session: "5b5b5b5b"}
T9 {event: "done", role: "reviewer", session: "5c5c5c5c"}
T9 {event: "done", role: "ops", session: "66666666"}
launch T8 planner 77777777 $wt1
launch T6 planner 99999999 $wt1
T6 {event: "done", role: "planner", session: "99999999"}
launch T7 reviewer 88888888 $wt1
T7 {event: "done", role: "reviewer", session: "88888888"}
T7 {event: "closed"}
LINES
  cat >"$STUB_FIXTURES/agents.json" <<'JSON'
[{"id": "11111111", "name": "T9-planner", "status": "idle"},
 {"id": "22222222", "name": "T9-builder", "status": "idle"},
 {"id": "33333333", "name": "T9-reviewer", "status": "idle"},
 {"id": "44444444", "name": "T9-builder", "status": "idle"},
 {"id": "45454545", "name": "T9-builder", "status": "idle"},
 {"id": "55555555", "name": "T9-reviewer", "status": "busy"},
 {"id": "5a5a5a5a", "name": "T9-reviewer", "status": "idle", "state": "blocked"},
 {"id": "5b5b5b5b", "name": "T9-reviewer", "status": "starting"},
 {"id": "5c5c5c5c", "name": "T9-reviewer"},
 {"id": "66666666", "name": "T9-ops", "status": "idle"},
 {"id": "77777777", "name": "T8-planner", "status": "idle"},
 {"id": "99999999", "name": "T6-planner", "status": "idle"},
 {"id": "88888888", "name": "T7-reviewer", "status": "idle"},
 {"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]
JSON
  finished_stub
}

# The ids claude stop was called with, one per line.
stops() {
  stub_calls claude | jq -r 'select(.[0] == "stop") | .[1]'
}

@test "the finished step stops each open task's idle session whose work is handed on, every run on the holder, one line each" {
  finished_workers
  run_bin -0 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint finished"
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" "finished: stopped T9-planner 11111111: its work is handed on
finished: stopped T9-reviewer 33333333: its work is handed on
finished: stopped T9-builder 44444444: its work is handed on"
  # Left, unnamed: the builder whose pr is out, the later builder, the busy, waiting, starting and
  # statusless reviewers, the ops session, T8's planner with no handing-on event, T6's planner
  # before its plan-approved, closed T7's.
  assert_equal "$(stops)" $'11111111\n33333333\n44444444'
  # Once T6's plan is approved, the next run stops its planner (the sessions stopped are gone).
  log_events <<<'T6 {event: "plan-approved", by: "Daniel"}'
  jq '[.[] | select(.id != "11111111" and .id != "33333333" and .id != "44444444")]' "$STUB_FIXTURES/agents.json" >"$BATS_TEST_TMPDIR/agents.json"
  mv "$BATS_TEST_TMPDIR/agents.json" "$STUB_FIXTURES/agents.json"
  run_bin -0 team-timers run
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" "finished: stopped T6-planner 99999999: its work is handed on"
  # With no reading the team is over no budget, so the level step, which logs each stop of its
  # own, logged none: the stops are the finished step's, whatever the level.
}

@test "the finished step reads the lines of the open tasks alone, and stops no closed task's session, whatever its closed is followed by" {
  local wt1=$HOME/slots/proj/1
  # T3 is open, and each closed task has a reviewer whose work is handed on: T4's closed is its last
  # event, T5's is followed by events, an opened among them, and T6 withdrew the default merge word.
  log_events <<LINES
T3 {event: "opened", project: "proj"}
launch T3 reviewer 33330000 $wt1
T3 {event: "done", role: "reviewer", session: "33330000"}
T4 {event: "opened", project: "proj"}
launch T4 reviewer 44440000 $wt1
T4 {event: "done", role: "reviewer", session: "44440000"}
T4 {event: "closed"}
T5 {event: "opened", project: "proj"}
T5 {event: "closed"}
T5 {event: "opened", project: "proj"}
launch T5 reviewer 55550000 $wt1
T5 {event: "done", role: "reviewer", session: "55550000"}
T6 {event: "opened", project: "proj"}
launch T6 reviewer 66660000 $wt1
T6 {event: "done", role: "reviewer", session: "66660000"}
T6 {event: "merge-default-withdrawn", scope: "proj", message: "1564100000000000001", channel: "1562486564871995482"}
T6 {event: "closed"}
LINES
  cat >"$STUB_FIXTURES/agents.json" <<'JSON'
[{"id": "33330000", "name": "T3-reviewer", "status": "idle"},
 {"id": "44440000", "name": "T4-reviewer", "status": "idle"},
 {"id": "55550000", "name": "T5-reviewer", "status": "idle"},
 {"id": "66660000", "name": "T6-reviewer", "status": "idle"},
 {"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]
JSON
  finished_stub
  # With no count of the stat that stands for a filtered read, the reads left are those of a jq
  # given the whole ledger: the ledger step's alone.
  count_ledger_reads
  rm "$BATS_TEST_TMPDIR/stubs/stat"
  run_bin -0 team-timers run
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" "finished: stopped T3-reviewer 33330000: its work is handed on"
  assert_equal "$(stops)" 33330000
  assert_equal "$(ledger_reads team-timers)" 1
}

@test "a run reads the ledger once for the ledger step and once for the finished step" {
  finished_workers
  count_ledger_reads
  run_bin -0 team-timers run
  assert_equal "$(stops)" $'11111111\n33333333\n44444444'
  assert_equal "$(ledger_reads team-timers)" 2
}

@test "a ledger the finished step cannot read is one warning line that names it and why, and no session is stopped" {
  finished_workers
  chmod a-r "$TEAM_HOME/ledger.jsonl"
  [[ ! -r $TEAM_HOME/ledger.jsonl ]] || skip "this user reads any file"
  run_bin -1 team-timers run
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" \
    "finished: warning: cannot read $TEAM_HOME/ledger.jsonl (jq: error: Could not open file $TEAM_HOME/ledger.jsonl: Permission denied), so no finished session was stopped"
  assert_equal "$(stops)" ""
}

@test "the finished step stops a builder a later builder launch of its worktree superseded, though Claude Code calls it blocked, and leaves one at a prompt" {
  local wt1=$HOME/slots/proj/1 wt2=$HOME/slots/proj/2
  # T9's first builder delivered its pr, and a later builder of its worktree has taken it; idle,
  # Claude Code calls it blocked for its last summary, with no dialog open. T8's has a dialog open.
  log_events <<LINES
launch T9 builder 21212121 $wt1
T9 {event: "pr", url: "https://github.com/o/r/pull/1", head: "abc1234"}
launch T9 reviewer 31313131 $wt1
launch T9 builder 41414141 $wt1
launch T8 builder 51515151 $wt2
launch T8 builder 61616161 $wt2
LINES
  cat >"$STUB_FIXTURES/agents.json" <<'JSON'
[{"id": "21212121", "name": "T9-builder", "status": "idle", "state": "blocked"},
 {"id": "31313131", "name": "T9-reviewer", "status": "busy"},
 {"id": "41414141", "name": "T9-builder", "status": "busy"},
 {"id": "51515151", "name": "T8-builder", "status": "idle", "state": "blocked", "waitingFor": "dialog open"},
 {"id": "61616161", "name": "T8-builder", "status": "busy"}]
JSON
  finished_stub
  run_bin -0 team-timers run
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" "finished: stopped T9-builder 21212121: its work is handed on"
  assert_equal "$(stops)" 21212121
}

@test "the finished step never stops a live topic session: not idle with a done logged by hand, nor after a stow and a later launch" {
  local wt1=$HOME/slots/proj/1 wt2=$HOME/slots/proj/2
  # T5 is a topic: its first session stowed and relaunched, both still listed idle; the later one
  # with a done of its own logged by hand. T4's planner beside it, handed on by its done once its
  # plan is approved, is stopped, so the step ran.
  log_events <<LINES
T5 {event: "opened", project: "proj", path: "topic", type: "research", title: "Interfaces", branch: "research/T5-interfaces", base: "main", base_sha: "0123456", worktree: "$wt1", message: "1564000000000000514", channel: "1561234567890123456"}
T5 {event: "interview-conversation", conversation: "1571111111111111111"}
launch T5 topic 12121212 $wt1
T5 {event: "paused", reason: "stowed", cause: "stow", role: "topic", session: "12121212"}
T5 {event: "stowed", machine: "home-pc", cause: "level", roles: ["topic"], sessions: ["topic"], worktrees: []}
launch T5 topic 13131313 $wt1
T5 {event: "done", role: "topic", session: "13131313"}
launch T4 planner 14141414 $wt2
T4 {event: "done", role: "planner", session: "14141414"}
T4 {event: "plan-approved", by: "Daniel"}
LINES
  cat >"$STUB_FIXTURES/agents.json" <<'JSON'
[{"id": "12121212", "name": "T5-topic", "status": "idle"},
 {"id": "13131313", "name": "T5-topic", "status": "idle"},
 {"id": "14141414", "name": "T4-planner", "status": "idle"}]
JSON
  finished_stub
  run_bin -0 team-timers run
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" "finished: stopped T4-planner 14141414: its work is handed on"
  assert_equal "$(stops)" 14141414
}

@test "the finished step stops nothing off the lease or offline" {
  make_machine laptop
  on_machine laptop finished_workers
  finished_workers
  on_machine laptop run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease"
  stub_sleep </dev/null
  cut_origin
  run_bin -75 team-timers run
  run_bin -75 team-timers run
  assert_equal "$(stops)" ""
}

@test "a stop that fails is a warning line and the run goes on; an unreadable session list is one warning line; neither fails the run" {
  finished_workers
  echo 33333333 >"$STUB_FIXTURES/stop-fails"
  run_bin -0 team-timers run
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" "finished: stopped T9-planner 11111111: its work is handed on
finished: warning: could not stop T9-reviewer 33333333 (no such session 33333333)
finished: stopped T9-builder 44444444: its work is handed on"
  assert_equal "$(steps "$output")" "lease checkpoint finished"

  # The coordinator, capacity and level steps read the same list; the coordinator step's failure
  # fails no run, and the capacity and level steps' are what fail this one. teamd reads it too, to
  # name who calls team notice judge, so the alert, quota and github steps cannot judge their
  # notices either: each is a line, and the notices wait for a run whose list reads.
  touch "$STUB_FIXTURES/agents-fail"
  : >"$STUB_CALLS/claude.log"
  run_bin -1 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint coordinator alert quota github finished capacity level alert"
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" \
    "finished: warning: cannot read the live session list (claude agents --json), so no finished session was stopped"
  assert_equal "$(grep -E ' (alert|quota|github): ' <<<"$output" | cut -d ' ' -f 2-)" "alert: cannot judge the alerts: claude agents --json failed: exit 1: cannot reach the daemon
quota: failed: cannot judge the quota notices: claude agents --json failed: exit 1: cannot reach the daemon
github: failed: cannot judge the github notices: claude agents --json failed: exit 1: cannot reach the daemon
alert: cannot judge the alerts: claude agents --json failed: exit 1: cannot reach the daemon"
  assert_equal "$(grep -c ': failed: ' <<<"$output")" 5
  [[ $(grep ' capacity: \| level: ' <<<"$output") == *"failed: "*"failed: "* ]]
  assert_equal "$(stops)" ""
}

@test "a claude stop deaf to its time limit's SIGTERM is killed TEAM_TIMERS_KILL_SECONDS later, a warning line, and the step goes on" {
  finished_workers
  echo 11111111 >"$STUB_FIXTURES/stop-hangs"
  TEAM_TIMERS_FINISHED_CALL_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" "finished: warning: could not stop T9-planner 11111111 (claude stop failed with no reason given)
finished: stopped T9-reviewer 33333333: its work is handed on
finished: stopped T9-builder 44444444: its work is handed on"
  # Killed at 2 s (11 s by default), well before the stub's 3,000, which holds the run, and the
  # test, past any test limit if it is not: the stub is gone when the run returns, and no stopwatch
  # judges it.
  [[ -s $STUB_FIXTURES/stop-pids ]]
  assert_equal "$(still_running "$STUB_FIXTURES/stop-pids")" ""
}

@test "once the finished step has run its time, no stop starts, and the sessions left are one warning line" {
  finished_workers
  TEAM_TIMERS_FINISHED_SECONDS=0 run_bin -0 team-timers run
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" \
    "finished: warning: 3 finished sessions left for the next run: no stop starts 0 s into the step"
  assert_equal "$(stops)" ""
  # The next run stops them.
  run_bin -0 team-timers run
  assert_equal "$(stops)" $'11111111\n33333333\n44444444'
}

@test "run on a machine that does not hold the lease logs and makes no commit" {
  make_machine laptop
  local tip
  tip=$(lease_tip)
  on_machine laptop run_bin -0 team-timers run
  [[ $output =~ ^[0-9T:Z-]+" lease: home-pc holds the lease (epoch 1); nothing to do"$ ]]
  assert_equal "$(lease_tip)" "$tip"

  run -0 "$REPO_ROOT/bin/team" lease release
  tip=$(lease_tip)
  run_bin -0 team-timers run
  assert_contains "$output" "lease: the lease is released (epoch 1); nothing to do"
  assert_equal "$(lease_tip)" "$tip"

  # Taken by laptop, and old enough that its holder would renew it.
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease take
  age_lease 30
  tip=$(lease_tip)
  run_bin -0 team-timers run
  assert_contains "$output" "lease: laptop holds the lease (epoch 2); nothing to do"
  assert_equal "$(lease_tip)" "$tip"
}

# Origin unreachable for the team home: a closed local port.
cut_origin() {
  local home=${1:-${TEAM_HOME:?}}
  git -C "${home:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
}

# git's reason for a cut origin, whose wording after "Failed to connect to 127.0.0.1" changes
# with curl's version ("127.0.0.1:9 ... Could not connect" or "127.0.0.1 port 9 ... Couldn't").
# An ERE, so a pattern holding it goes unquoted after =~.
REFUSED="unable to access 'https://127\\.0\\.0\\.1:9/agent-team\\.git/': Failed to connect to 127\\.0\\.0\\.1[^)]*"

# Make the 60-second wait before the probe's second try return at once, running <script> (read
# from stdin, may be empty) in its place: the uname stub keeps the sandbox's stubs ahead of
# Homebrew's GNU sleep on macOS too.
stub_sleep() {
  stub_command sleep
  stub_script sleep
}

# The stub Discord, which teamd's door posts the notices to, answers each post to #coordinator,
# or refuses each with a 503 when given 503: discord_answers [503]
discord_answers() {
  discord_stub
  if [[ -z ${1:-} ]]; then door_answers; else door_refuses POST; fi
}

# The content of each post to #coordinator the stub Discord took, oldest first, one JSON string
# per line.
posts() {
  local id
  for id in $(door_alert_ids); do jq -c .content "$DISCORD_STUB_DIR/message-$DOOR_COORDINATOR-$id.json"; done
}

# The notice of <source> teamd keeps, as team notice list --json shows it, or null.
notice_of() {
  "$REPO_ROOT/bin/team" notice list --json | jq -c --arg source "$1" 'first(.notices[] | select(.source == $source)) // null'
}

# A UTC time as the heartbeat writes it in a post: this machine's local hours and minutes.
clock() {
  date -d "$1" +%H:%M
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
  if [[ ! -s $port ]]; then
    echo "http_origin: the server wrote no port in 10 s: $(cat "$port.err")" >&2
    return 1
  fi
  echo "http://127.0.0.1:$(cat "$port")/agent-team.git"
}

teardown() {
  [[ ! -f $BATS_TEST_TMPDIR/http.pids ]] || xargs kill <"$BATS_TEST_TMPDIR/http.pids" 2>/dev/null || true
}

@test "a probe that fails once and then answers sets no flag, posts nothing and goes on to the lease" {
  age_lease 20
  stub_sleep <<EOF
git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
EOF
  cut_origin
  run_bin -0 team-timers run
  assert_equal "$(stub_calls sleep)" '["60"]'
  local pattern="^probe: GitHub unreachable \\($REFUSED\\); trying again in 60s$"
  [[ $(sed -n 1p <<<"$output" | cut -d' ' -f2-) =~ $pattern ]]
  assert_contains "$(sed -n 2p <<<"$output")" " probe: GitHub answered the second try"
  assert_contains "$(sed -n 3p <<<"$output")" " lease: home-pc renewed the lease, epoch 1"
  [[ ! -e $HOME/.local/state/agent-team/offline ]]
  assert_equal "$(posts)" ""
  # The failed probe is a problem; its answer and the renewal are not.
  assert_equal "$(cat "$failures")" "$(sed -n 1p <<<"$output")"
}

@test "two failures hold the team from the first failure's time and post once; later runs post nothing more; the lease is untouched" {
  local tip before
  age_lease 20
  tip=$(lease_tip)
  stub_sleep </dev/null
  discord_answers
  cut_origin
  before=$(date -u +%s)
  run_bin -75 team-timers run
  local flag=$HOME/.local/state/agent-team/offline since
  since=$(jq -r .since "$flag")
  (($(date -d "$since" +%s) >= before && $(date -d "$since" +%s) <= $(date -u +%s)))
  # The flag is the hold alone; that #coordinator was told is the offline notice's.
  jq -e 'keys == ["since"]' "$flag"
  jq -e --arg since "$since" '.state == "posted" and .since == $since' <<<"$(notice_of offline)"
  assert_contains "$(sed -n 2p <<<"$output")" " probe: GitHub unreachable since $since (unable to access 'https://127.0.0.1:9/agent-team.git/': Failed to connect"
  assert_contains "$(sed -n 2p <<<"$output")" "); the team is holding; #coordinator is told"
  assert_equal "$(posts)" "$(jq -n --arg t "GitHub unreachable since $(clock "$since") on home-pc; holding the team" '$t')"
  assert_equal "$(lease_tip)" "$tip"
  run -75 --separate-stderr "$REPO_ROOT/bin/team" lease status --json
  assert_equal "$(jq -r .offline_since <<<"$output")" "$since"

  # Still offline: no second try (the team already holds), no post, the same since.
  : >"$STUB_CALLS/sleep.log"
  run_bin -75 team-timers run
  local pattern="^probe: GitHub unreachable since $since \\($REFUSED\\); the team is still holding$"
  [[ $(cut -d' ' -f2- <<<"$output") =~ $pattern ]]
  assert_equal "$(stub_calls sleep)" ""
  assert_equal "$(posts | wc -l)" 1
  assert_equal "$(jq -r .since "$flag")" "$since"
  assert_equal "$(lease_tip)" "$tip"
  # Every line of both runs reports the outage, so the failures log holds them all.
  assert_equal "$(problems | sed -n 3p)" "$(cut -d' ' -f2- <<<"$output")"
  assert_equal "$(cat "$failures")" "$(cat "$log")"
}

@test "the first probe that answers renews at once, clears the flag and posts the window and the tasks with a live worker" {
  stub_sleep </dev/null
  discord_answers
  stub_reply claude '[{"id": "3169fcbd", "name": "coordinator"}, {"id": "a5515700", "name": "assistant"}, {"id": "81f08540", "name": "T8-reviewer"},
    {"id": "a3586a81", "name": "T5-builder"}, {"id": "1baf2408", "name": "T5-planner"}, {"id": "22222222", "name": "my-T9-builder"}]'
  cut_origin
  run_bin -75 team-timers run
  local since tip
  since=$(jq -r .since "$HOME/.local/state/agent-team/offline")

  # Renewed 5 minutes ago, so no renewal would be due but for the outage.
  age_lease 5
  tip=$(lease_tip)
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  [[ $(lease_tip) != "$tip" ]]
  lease_json | jq -e '.holder == "home-pc" and .epoch == 1 and (.renewed_at | fromdateiso8601) > now - 120'
  [[ ! -e $HOME/.local/state/agent-team/offline ]]
  local back
  back=$(sed -nE 's/.* GitHub back at ([^ ]+) .*/\1/p' <<<"$output")
  assert_equal "$(head -n 1 <<<"$output" | cut -d' ' -f2-)" "back: home-pc renewed the lease, epoch 1; GitHub back at $back (unreachable from $since); #coordinator is told"
  assert_equal "$(posts | sed -n 2p)" "$(jq -n --arg t "GitHub back at $(clock "$back") (unreachable from $(clock "$since")); resuming T5, T8" '$t')"

  # The next run is an ordinary one.
  run_bin -0 team-timers run
  assert_contains "$output" "lease: home-pc holds the lease, epoch 1, renewed 0 minutes ago; no renewal due"
  assert_equal "$(posts | wc -l)" 2
}

# The outage and back posts name their times in Daniel's zone, the UTC time marked when zone.json is
# bad.
@test "the outage and back posts say their times in Daniel's zone; a bad zone.json says the UTC time, with UTC after it" {
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  stub_sleep </dev/null
  discord_answers
  stub_reply claude '[{"id": "3169fcbd", "name": "coordinator"}, {"id": "a5515700", "name": "assistant"}, {"id": "a3586a81", "name": "T5-builder"}]'
  cut_origin
  run_bin -75 team-timers run
  local since back
  since=$(jq -r .since "$HOME/.local/state/agent-team/offline")
  assert_equal "$(posts)" "$(jq -n --arg t "GitHub unreachable since $(TZ=Pacific/Kiritimati date -d "$since" +%H:%M) on home-pc; holding the team" '$t')"
  [[ $(TZ=Pacific/Kiritimati date -d "$since" +%H:%M) != "$(clock "$since")" ]]

  age_lease 5
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  back=$(sed -nE 's/.* GitHub back at ([^ ]+) .*/\1/p' <<<"$output")
  assert_equal "$(posts | sed -n 2p)" "$(jq -n --arg t "GitHub back at $(TZ=Pacific/Kiritimati date -d "$back" +%H:%M) (unreachable from $(TZ=Pacific/Kiritimati date -d "$since" +%H:%M)); resuming T5" '$t')"

  # A bad zone.json: the UTC times, each marked.
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  : >"$STUB_CALLS/sleep.log"
  cut_origin
  run_bin -75 team-timers run
  since=$(jq -r .since "$HOME/.local/state/agent-team/offline")
  assert_equal "$(posts | sed -n 3p)" "$(jq -n --arg t "GitHub unreachable since $(TZ=UTC date -d "$since" +%H:%M) UTC on home-pc; holding the team" '$t')"
  age_lease 5
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  back=$(sed -nE 's/.* GitHub back at ([^ ]+) .*/\1/p' <<<"$output")
  assert_equal "$(posts | sed -n 4p)" "$(jq -n --arg t "GitHub back at $(TZ=UTC date -d "$back" +%H:%M) UTC (unreachable from $(TZ=UTC date -d "$since" +%H:%M) UTC); resuming T5" '$t')"
}

@test "an outage post that failed goes out with the back message" {
  stub_sleep </dev/null
  discord_answers 503
  stub_reply claude "$COORDINATOR"
  cut_origin
  run_bin -75 team-timers run
  assert_contains "$output" "the team is holding; the post to #coordinator failed (Discord failed POST channels/1562486564871995482/messages (503 Service Unavailable): Service Unavailable; nothing was posted); it goes with the back message"
  jq -e '.state == "open" and (.tried | type) == "string" and .posted == null' <<<"$(notice_of offline)"
  local since
  since=$(jq -r .since "$HOME/.local/state/agent-team/offline")

  discord_answers
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  local back
  back=$(sed -nE 's/.* GitHub back at ([^ ]+) .*/\1/p' <<<"$output")
  assert_equal "$(posts)" "$(jq -n --arg t "GitHub unreachable since $(clock "$since") on home-pc; holding the team
GitHub back at $(clock "$back") (unreachable from $(clock "$since")); no worker was live, so none was held" '$t')"
  [[ ! -e $HOME/.local/state/agent-team/offline ]]
  assert_equal "$(notice_of offline)" null
}

@test "with a session list that never answers, the back post is still made, saying the list could not be read" {
  stub_sleep </dev/null
  discord_answers
  stub_reply claude "$COORDINATOR"
  cut_origin
  run_bin -75 team-timers run
  local since
  since=$(jq -r .since "$HOME/.local/state/agent-team/offline")

  # The run's first read of the session list is teamd's, which tells who renews the lease, and
  # answers; the second, the back step's, never does; later ones do.
  stub_script claude <<SH
if [[ ! -e '$BATS_TEST_TMPDIR/renewed' ]]; then
  touch '$BATS_TEST_TMPDIR/renewed'
elif [[ ! -e '$BATS_TEST_TMPDIR/hung' ]]; then
  touch '$BATS_TEST_TMPDIR/hung'
  command -p sleep 3000 &
  echo "\$!" >'$BATS_TEST_TMPDIR/hung.pid'
  wait "\$!"
fi
echo '$COORDINATOR'
SH
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  # That read sleeps 3,000 s, past any test limit: a read not stopped holds the run, so the proof is
  # the sleep gone when the run returns, and no stopwatch judges it.
  TEAM_TIMERS_FINISHED_CALL_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  [[ -s $BATS_TEST_TMPDIR/hung.pid ]]
  assert_equal "$(still_running "$BATS_TEST_TMPDIR/hung.pid")" ""
  [[ ! -e $HOME/.local/state/agent-team/offline ]]
  local back
  back=$(sed -nE 's/.* GitHub back at ([^ ]+) .*/\1/p' <<<"$output")
  assert_contains "$(head -n 1 <<<"$output")" "; #coordinator is told"
  assert_equal "$(posts | sed -n 2p)" "$(jq -n --arg t "GitHub back at $(clock "$back") (unreachable from $(clock "$since")); resuming the held tasks (the live session list could not be read)" '$t')"
}

@test "GitHub refusing the login (HTTP 403 or 401) is not offline: logged each run, posted once, no second try" {
  local tip
  tip=$(lease_tip)
  git -C "${TEAM_HOME:?}" remote set-url origin "$(http_origin 403)"
  stub_sleep </dev/null
  discord_answers
  run_bin -1 team-timers run
  [[ $output =~ ^[0-9T:Z-]+" probe: GitHub refuses home-pc's login (unable to access 'http://127.0.0.1:"[0-9]+"/agent-team.git/': The requested URL returned error: 403); not offline; #coordinator is told"$ ]]
  [[ ! -e $HOME/.local/state/agent-team/offline ]]
  assert_equal "$(stub_calls sleep)" ""
  local pattern="^GitHub refuses home-pc's login \\(unable to access 'http://127.0.0.1:[0-9]+/agent-team.git/': The requested URL returned error: 403\\); the heartbeat cannot renew the lease until it is fixed there \\(team-doctor\\)$"
  [[ $(posts | jq -r .) =~ $pattern ]]

  # A credential git cannot ask for (HTTP 401) is the same refusal, and is not posted again.
  git -C "${TEAM_HOME:?}" remote set-url origin "$(http_origin 401)"
  run_bin -1 team-timers run
  [[ $output =~ ^[0-9T:Z-]+" probe: GitHub refuses home-pc's login (could not read Username for 'http://127.0.0.1:"[0-9]+"': terminal prompts disabled); not offline"$ ]]
  assert_equal "$(posts | wc -l)" 1
  assert_equal "$(cat "$failures")" "$(cat "$log")"
  assert_equal "$(wc -l <"$failures")" 2

  # Answering again clears it, so a later refusal is posted again.
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  assert_contains "$(sed -n 1p <<<"$output")" " probe: GitHub accepts home-pc's login again"
  assert_equal "$(notice_of login-refused)" null
  [[ ! -e $HOME/.local/state/agent-team/login-refused ]]
  # No run renewed the lease; the checkpoint anchors it, the notices being ledger lines.
  assert_equal "$(git -C "${origin:?}" log --format=%s "$tip..lease" | grep -vc ' anchor, ' || true)" 0
}

@test "a records login whose file is missing is a refused login, not offline: no flag, no second try, and one post" {
  records_over_https
  rm "$HOME/.config/agent-team/records-token"
  stub_sleep </dev/null
  discord_answers
  run_bin -1 team-timers run
  [[ $output =~ ^[0-9T:Z-]+" probe: GitHub refuses home-pc's login (records login: ~/.config/agent-team/records-token holds no fine-grained token); not offline; #coordinator is told"$ ]]
  [[ ! -e $HOME/.local/state/agent-team/offline ]]
  assert_equal "$(stub_calls sleep)" ""
  assert_equal "$(records_logins)" "ls-remote none lease"
  assert_equal "$(posts | jq -r .)" "GitHub refuses home-pc's login (records login: ~/.config/agent-team/records-token holds no fine-grained token); the heartbeat cannot renew the lease until it is fixed there (team-doctor)"
}

@test "a login refusal whose post Discord refused is posted at the next refused run, once" {
  git -C "${TEAM_HOME:?}" remote set-url origin "$(http_origin 403)"
  stub_sleep </dev/null
  discord_answers 503
  run_bin -1 team-timers run
  [[ $output == *"); not offline; the post to #coordinator failed (Discord failed POST channels/1562486564871995482/messages (503 Service Unavailable): Service Unavailable; nothing was posted); it is tried again next run" ]]
  jq -e '.state == "open" and (.tried | type) == "string"' <<<"$(notice_of login-refused)"

  discord_answers
  run_bin -1 team-timers run
  [[ $output == *"); not offline; #coordinator is told" ]]
  assert_equal "$(posts | wc -l)" 1
  [[ $(posts | jq -r .) == "GitHub refuses home-pc's login ("*"); the heartbeat cannot renew the lease until it is fixed there (team-doctor)" ]]
  jq -e '.state == "posted"' <<<"$(notice_of login-refused)"
  run_bin -1 team-timers run
  [[ $output == *"); not offline" ]]
  assert_equal "$(posts | wc -l)" 1
}

@test "GitHub answering 5xx is a network failure, tried again and then offline" {
  git -C "${TEAM_HOME:?}" remote set-url origin "$(http_origin 503)"
  stub_sleep </dev/null
  discord_answers
  run_bin -75 team-timers run
  assert_equal "$(stub_calls sleep)" '["60"]'
  assert_contains "$output" "The requested URL returned error: 503); the team is holding; #coordinator is told"
  [[ -e $HOME/.local/state/agent-team/offline ]]
}

@test "a machine that does not hold the lease logs an outage and holds nothing" {
  make_machine laptop
  stub_sleep </dev/null
  cut_origin "$BATS_TEST_TMPDIR/machines/laptop/team"
  on_machine laptop run_bin -75 team-timers run
  assert_contains "$output" "; laptop does not hold the lease, so there is no team to hold"
  [[ ! -e $BATS_TEST_TMPDIR/machines/laptop/home/.local/state/agent-team/offline ]]
  assert_equal "$(stub_calls curl)" ""
}

@test "A holds through an outage while B steals: A's first answering probe fences A instead of resuming, and posts nothing more" {
  stub_sleep </dev/null
  discord_answers
  stub_script claude <<'EOF'
case $1 in
  agents) echo '[{"id": "3169fcbd", "name": "coordinator"}, {"id": "81f08540", "name": "T5-builder"}]' ;;
  stop) echo "Stopped $2" ;;
  *) exit 127 ;;
esac
EOF
  run_bin -0 team-timers enable
  cut_origin
  run_bin -75 team-timers run
  assert_equal "$(posts | wc -l)" 1

  make_machine laptop
  steal_lease laptop home-pc
  local tip
  tip=$(lease_tip)
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  [[ $output =~ ^[0-9T:Z-]+" back: home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc: stopped coordinator (3169fcbd), T5-builder (81f08540); the heartbeat is disabled: teamd keeps serving and runs no heartbeat; team lease take clears the fence"$ ]]
  [[ -e $HOME/.local/state/agent-team/fenced && ! -e $HOME/.local/state/agent-team/offline ]]
  assert_equal "$(posts | wc -l)" 1
  assert_equal "$(lease_tip)" "$tip"
}

@test "a machine the back step's renew fences posts nothing and leaves its offline notice to the next holder, which closes it with no post" {
  stub_sleep </dev/null
  discord_answers
  stub_script claude <<'SH'
case $1 in
  agents) echo '[{"id": "3169fcbd", "name": "coordinator"}]' ;;
  stop) echo "Stopped $2" ;;
  *) exit 127 ;;
esac
SH
  run_bin -0 team-timers enable
  cut_origin
  run_bin -75 team-timers run
  jq -e '.state == "posted"' <<<"$(notice_of offline)"
  make_machine laptop
  steal_lease laptop home-pc
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  # The outage post is forgotten, so any post this run makes shows.
  rm "$DISCORD_STUB_DIR/message-$DOOR_COORDINATOR-$(door_alert_ids)".json
  run_bin -0 team-timers run
  [[ -e $HOME/.local/state/agent-team/fenced && ! -e $HOME/.local/state/agent-team/offline ]]
  assert_equal "$(posts)" ""
  # A fenced machine judges no notice, so its holding's offline notice stands for the next holder.
  jq -e '.state == "posted"' <<<"$(notice_of offline)"
  # Daniel takes the lease back here, a new holding, whose first judging closes it with no post.
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease release
  run -0 "$REPO_ROOT/bin/team" lease take
  echo '[]' >"$BATS_TEST_TMPDIR/problems.json"
  run -0 "$REPO_ROOT/bin/team" notice judge --source offline --problems "$BATS_TEST_TMPDIR/problems.json"
  jq -e '[.closed[] | {key, why, told: (.posted | type == "string")}] == [{key: "offline", why: "earlier-holding", told: true}] and .actions == []' <<<"$output"
  assert_equal "$(notice_of offline)" null
  assert_equal "$(posts)" ""
}

@test "A holds, B steals: A's next run fences A, stops only its team sessions, disables the heartbeat and posts nothing" {
  run_bin -0 team-timers enable
  stub_reply curl "curl must not be called" 99
  stub_script claude <<'EOF'
case $1 in
  agents) cat <<'JSON' ;;
[{"id": "3169fcbd", "sessionId": "3169fcbd-1111", "name": "coordinator", "status": "busy", "state": "working"},
 {"id": "81f08540", "sessionId": "81f08540-1111", "name": "T5-builder", "status": "busy", "state": "working"},
 {"id": "a3586a81", "sessionId": "a3586a81-1111", "name": "T12-reviewer", "status": "idle", "state": "done"},
 {"id": "1baf2408", "sessionId": "1baf2408-1111", "name": "sudo-password-faillock", "status": "idle", "state": "done"},
 {"id": "22222222", "sessionId": "22222222-1111", "name": "coordinator-notes", "status": "idle", "state": "done"},
 {"id": "33333333", "sessionId": "33333333-1111", "name": "T5", "status": "idle", "state": "done"},
 {"id": "44444444", "sessionId": "44444444-1111", "name": "my-T5-builder", "status": "idle", "state": "done"},
 {"id": "55555555", "sessionId": "55555555-1111", "status": "idle", "state": "done"}]
JSON
  stop) echo "Stopped $2" ;;
  *) exit 127 ;;
esac
EOF
  make_machine laptop
  steal_lease laptop home-pc
  local tip
  tip=$(lease_tip)
  : >"$STUB_CALLS/claude.log"

  run_bin -0 team-timers run
  [[ $output =~ ^[0-9T:Z-]+" lease: home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc: stopped coordinator (3169fcbd), T5-builder (81f08540), T12-reviewer (a3586a81); the heartbeat is disabled: teamd keeps serving and runs no heartbeat; team lease take clears the fence"$ ]]
  assert_equal "$output" "$(tail -n 1 "$log")"
  jq -e '.holder == "laptop" and .epoch == 2 and ((.since | fromdateiso8601) > now - 120)' "$HOME/.local/state/agent-team/fenced"
  assert_equal "$(stub_calls claude)" "$(printf '%s\n' '["agents","--json","--all"]' '["stop","3169fcbd"]' '["stop","81f08540"]' '["stop","a3586a81"]')"
  [[ ! -e $HOME/.local/state/agent-team/heartbeat-enabled ]]
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(lease_tip)" "$tip"

  # The next run, were the heartbeat still to fire, only makes sure it is off.
  : >"$STUB_CALLS/claude.log"
  run_bin -0 team-timers run
  assert_contains "$output" "lease: home-pc is fenced since "
  assert_contains "$output" " (holder seen laptop, epoch 2); the heartbeat is not installed; nothing to disable"
  assert_equal "$(stub_calls claude)" ""
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(lease_tip)" "$tip"
}

@test "a machine that released the lease is not fenced when another takes it" {
  run_bin -0 team-timers enable
  make_machine laptop
  run -0 "$REPO_ROOT/bin/team" lease release
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease take
  : >"$STUB_CALLS/claude.log"
  run_bin -0 team-timers run
  assert_contains "$output" "lease: laptop holds the lease (epoch 2); nothing to do"
  [[ ! -e $HOME/.local/state/agent-team/fenced ]]
  assert_equal "$(stub_calls claude)" ""
}

@test "a lost status with no fence line of its own names a released lease as released, not held" {
  # teamd's watch fences the machine after the fence step ran: the status reads it fenced already.
  local since=2026-12-01T00:00:00Z
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team"
  cat >"$CODE_CHECKOUT/bin/team" <<SH
#!/usr/bin/env bash
if [[ "\$*" != "lease status --json" ]]; then exec '$REPO_ROOT/bin/team' "\$@"; fi
echo '{"since": "$since", "holder": "laptop", "epoch": 2}' >"\$HOME/.local/state/agent-team/fenced"
echo '{"holder": "laptop", "state": "released", "epoch": 2, "mine": false, "lost": true, "fenced": "$since", "fenced_now": null}'
SH
  chmod +x "$CODE_CHECKOUT/bin/team"
  run_bin -0 team-timers run
  assert_contains "$output" " lease: the lease is released (epoch 2); home-pc is fenced since $since (holder seen laptop, epoch 2)"
  [[ $output != *"holds the lease"* ]]
}

@test "run without a machine name logs why and exits 1" {
  rm "$HOME/.config/agent-team/machine"
  run_bin -1 team-timers run
  assert_contains "$output" "run: this machine has no team name; write one with: echo <name> > ~/.config/agent-team/machine"
  assert_equal "$(tail -n 1 "$log")" "$output"
}

@test "run keeps the heartbeat log to its last 1000 lines once it passes 2000, and skips while another run holds its lock" {
  mkdir -p "${log%/*}"
  seq 1 2500 | sed 's/^/2020-01-01T00:00:00Z old line /' >"$log"
  run_bin -0 team-timers run
  # The kept lines, then the run's lease and checkpoint lines (its ledger commit, its usage export
  # and its last commit), the checkpoint's stage lines aside: kept by lines, never by age.
  assert_equal "$(grep -vc ' checkpoint: stage: ' "$log")" 1004
  assert_equal "$(head -n 1 "$log")" "2020-01-01T00:00:00Z old line 1501"
  [[ ! -e $failures ]]

  local tip
  age_lease 20
  tip=$(lease_tip)
  flock "${log%/*}/heartbeat.lock" "$REPO_ROOT/bin/team-timers" run >"$BATS_TEST_TMPDIR/out" || true
  assert_contains "$(cat "$BATS_TEST_TMPDIR/out")" "run: another run is still going; skipped"
  assert_equal "$(lease_tip)" "$tip"
  assert_equal "$(problems)" "run: another run is still going; skipped"
}

@test "a lease that is not renewed reaches the failures log" {
  age_lease 20
  printf '#!/bin/sh\nwhile read old new ref; do case $ref in refs/heads/lease) echo "the test refuses the lease" >&2; exit 1 ;; esac; done\n' \
    >"$origin/hooks/pre-receive"
  chmod +x "$origin/hooks/pre-receive"
  # Refused under each try, the renew gives up as it does when GitHub is unreachable.
  run_bin -75 team-timers run
  assert_contains "$output" " lease: not renewed: the lease moved under each of 10 attempts "
  assert_equal "$(cat "$failures")" "$(grep ' lease: not renewed: ' "$log")"
}

# A session list that cannot be read: claude agents --json exits 1. In place of its answer it runs
# <script> first, read from stdin, may be empty.
unreadable_session_list() {
  {
    cat
    printf '%s\n' 'echo "claude: the session list is down" >&2' 'exit 1'
  } | stub_script claude
}

# A checkpoint due: the last one was made 6 minutes ago.
checkpoint_due() {
  mkdir -p "$HOME/.local/state/agent-team"
  touch -d '-6 minutes' "$HOME/.local/state/agent-team/last-checkpoint"
}

@test "a renewal refused for an unreadable session list leaves the holder's checkpoint and later steps running" {
  local tip why="not renewed: claude agents --json failed: exit 1: claude: the session list is down"
  age_lease 20
  checkpoint_due
  unreadable_session_list </dev/null
  tip=$(lease_tip)
  run_bin -1 team-timers run
  assert_equal "$(lease_tip)" "$tip"
  assert_contains "$(head -n 1 <<<"$output")" " lease: $why"
  assert_contains "$(sed -n 2p <<<"$output")" " checkpoint: "
  assert_contains "$output" " coordinator: failed: cannot read the live session list (claude agents --json): claude: the session list is down"
  jq -e --arg why "$why" '.steps.lease.reason == $why and .last_run.holding' "$HOME/.local/state/agent-team/health.json"
}

@test "a renewal refused since teamd cannot start claude leaves the holder's checkpoint and later steps running" {
  local tip bare=$BATS_TEST_TMPDIR/bare why="not renewed: could not start claude: No such file or directory (os error 2)"
  age_lease 20
  checkpoint_due
  # The test's service runs with a PATH that holds git and no claude.
  teamd_test_stop
  mkdir "$bare"
  ln -s "$(command -v git)" "$bare/git"
  printf '#!%s\nif [[ $1 == serve ]]; then PATH=%q; fi\nexec %q "$@"\n' "$(command -v bash)" "$bare" "$TEAMD_FOR_TESTS" >"$bare/teamd"
  chmod +x "$bare/teamd"
  tip=$(lease_tip)
  TEAMD_FOR_TESTS=$bare/teamd run_bin -1 team-timers run
  assert_equal "$(lease_tip)" "$tip"
  assert_contains "$(head -n 1 <<<"$output")" " lease: $why"
  assert_contains "$(sed -n 2p <<<"$output")" " checkpoint: "
  jq -e --arg why "$why" '.steps.lease.reason == $why and .last_run.holding' "$HOME/.local/state/agent-team/health.json"
}

# run_listing <answer>: the heartbeat on the holder, its renewal and its checkpoint due, while
# claude agents --json answers <answer>. One answer a test: teamd gives a list it read in the last
# 10 seconds again, a failed reading too.
run_listing() {
  age_lease 20
  checkpoint_due
  stub_script claude <<<"echo '$1'"
  run_bin -1 team-timers run
}

@test "a renewal refused for a session list that is not JSON leaves the holder's later steps running" {
  run_listing 'the list is down'
  assert_contains "$(head -n 1 <<<"$output")" " lease: not renewed: the session list from claude agents --json is not JSON: "
  assert_contains "$(sed -n 2p <<<"$output")" " checkpoint: "
}

@test "a renewal refused for a session list that is not a JSON array leaves the holder's later steps running" {
  run_listing '{}'
  assert_contains "$(head -n 1 <<<"$output")" " lease: not renewed: the session list from claude agents --json is not a JSON array"
  assert_contains "$(sed -n 2p <<<"$output")" " checkpoint: "
}

@test "a renewal refused for an unreadable session list ends the run when origin cannot say who holds the lease" {
  age_lease 20
  checkpoint_due
  # The origin goes while the list is read, so the check that follows the refusal has no answer.
  unreadable_session_list <<SH
git -C '${TEAM_HOME:?}' remote set-url origin https://127.0.0.1:9/agent-team.git
SH
  run_bin -75 team-timers run
  assert_contains "$output" " lease: not renewed: claude agents --json failed: exit 1: claude: the session list is down"
  assert_equal "$(wc -l <<<"$output")" 1
}

@test "GitHub back while the session list cannot be read: the holder clears the hold, tells #coordinator and checkpoints, its lease step failed" {
  local tip since back logged why="not renewed: claude agents --json failed: exit 1: claude: the session list is down"
  stub_sleep </dev/null
  discord_answers
  stub_reply claude "$COORDINATOR"
  cut_origin
  run_bin -75 team-timers run
  since=$(jq -r .since "$HOME/.local/state/agent-team/offline")

  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  checkpoint_due
  unreadable_session_list </dev/null
  tip=$(lease_tip)
  # A run by hand, whose team notice judge teamd refuses for the same list: the hold stays, for the
  # next run teamd can tell to end.
  run_bin -75 team-timers run
  assert_equal "$(jq -r .since "$HOME/.local/state/agent-team/offline")" "$since"
  assert_equal "$(posts | wc -l)" 1
  assert_contains "$(sed -n 1p <<<"$output")" " back: GitHub answers; $why"
  assert_equal "$(sed -n 2p <<<"$output" | cut -d' ' -f2-)" "back: team notice judge did not end the offline notice (${why#not renewed: }); the team is still holding"
  assert_equal "$(wc -l <<<"$output")" 2

  # The heartbeat teamd itself starts, the one caller it can tell with no session list.
  touch "$HOME/.local/state/agent-team/heartbeat-enabled"
  logged=$(wc -l <"$log")
  teamd_heartbeat
  output=$(tail -n "+$((logged + 1))" "$log")
  assert_contains "$(cat "$HOME"/.local/state/agent-team/teamd/teamd.log.* | grep 'heartbeat: the run started at ' | tail -n 1)" " with exit 1"
  assert_equal "$(lease_tip)" "$tip"
  [[ ! -e $HOME/.local/state/agent-team/offline ]]
  assert_equal "$(notice_of offline)" null
  back=$(sed -nE 's/.* GitHub back at ([^ ]+) .*/\1/p' <<<"$output")
  assert_contains "$(sed -n 1p <<<"$output")" " back: GitHub answers; $why"
  assert_equal "$(sed -n 2p <<<"$output" | cut -d' ' -f2-)" "back: the lease is not renewed; GitHub back at $back (unreachable from $since); #coordinator is told"
  assert_equal "$(posts | sed -n 2p)" "$(jq -n --arg t "GitHub back at $(clock "$back") (unreachable from $(clock "$since")); resuming the held tasks (the live session list could not be read)" '$t')"
  assert_contains "$(sed -n 3p <<<"$output")" " checkpoint: "
  jq -e --arg why "$why" '.steps.lease.reason == $why and .last_run.holding' "$HOME/.local/state/agent-team/health.json"
}

@test "GitHub back while the session list cannot be read: the hold stays when another machine took the lease, or origin cannot say who holds it" {
  local outage offline=$HOME/.local/state/agent-team/offline
  local refused=" back: GitHub answers, but the renew did not: claude agents --json failed: exit 1: claude: the session list is down; the team is still holding"
  stub_sleep </dev/null
  discord_answers
  stub_reply claude "$COORDINATOR"
  cut_origin
  run_bin -75 team-timers run
  checkpoint_due
  outage=$(posts)

  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  unreadable_session_list <<SH
git -C '${TEAM_HOME:?}' remote set-url origin https://127.0.0.1:9/agent-team.git
SH
  run_bin -75 team-timers run
  assert_contains "$output" "$refused"
  assert_equal "$(wc -l <<<"$output")" 1
  [[ -e $offline ]]

  # Daniel steals from a machine whose session list answers.
  make_machine laptop
  stub_script claude <<<"echo '$COORDINATOR'"
  steal_lease laptop home-pc
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  unreadable_session_list </dev/null
  run_bin -75 team-timers run
  assert_contains "$output" "$refused"
  assert_equal "$(wc -l <<<"$output")" 1
  [[ -e $offline ]]
  # The check that found the theft fenced this machine, as every lease command's read does.
  [[ -e $HOME/.local/state/agent-team/fenced ]]
  assert_equal "$(posts)" "$outage"
}

@test "the failures log keeps 30 days: a line 31 days old is gone after the next run, one 29 days old stays" {
  mkdir -p "${log%/*}"
  {
    echo "$(date -u -d '-31 days' +%FT%TZ) checkpoint: failed: an old failure"
    echo "$(date -u -d '-29 days' +%FT%TZ) tmp: failed: a recent failure"
  } >"$failures"
  run_bin -0 team-timers run
  assert_equal "$(problems)" "tmp: failed: a recent failure"
  assert_equal "$(find "${failures%/*}" -name "heartbeat-failures.log.*")" ""

  # TEAM_TIMERS_FAILURES_DAYS is the age kept.
  TEAM_TIMERS_FAILURES_DAYS=28 run_bin -0 team-timers run
  assert_equal "$(cat "$failures")" ""
}

# The machine's stack settings, ~/.config/agent-team/stack.json under <home> (default HOME):
# stack_json <JSON> [<home>]
stack_json() {
  mkdir -p "${2:-$HOME}/.config/agent-team"
  printf '%s\n' "$1" >"${2:-$HOME}/.config/agent-team/stack.json"
}

# The stub docker's fixture machine (tests/helpers/docker.bash) with no live session, so the
# sweep stops its running team stack conventioner-2 of T7 and removes the two stacks that are
# over, conventioner-4 and nmtest-1895520, and the reaper removes those two and nmtest-12822,
# for its age.
docker_machine() {
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  stack_project shop
  # The content scanner's values files for this registry, shop's among them, so a thread's name and
  # an alert get past the scan.
  scan_values_empty
  docker_stub "$STACK_WORKTREE"
  reap_machine
  stub_reply claude "$COORDINATOR"
  discord_answers
}

# The steps a run's output logged, in order, each run of lines once: steps <output>
steps() {
  sed -E 's/^[^ ]+ ([a-z]+): .*$/\1/' <<<"$1" | uniq | paste -sd ' '
}

# The docker calls made but the read-only ones of team-stack ls --json, which the capacity step's
# reading makes on the holder, and the level step's, which holds the team's containers to the
# level's CPU every run.
docker_acts() {
  docker_calls | grep -vE '^(compose ls --all --format json|ps --all --quiet --no-trunc|inspect --type container .*|stats --no-stream --format json .*)$' |
    grep -vE '^(ps --quiet --filter label=io\.github\.chanjdaniel\.team\.owner=agent-team|update --cpus [0-9.]+ [0-9a-f ]+)$' || true
}

# The readings the capacity step took under <home> (default HOME), one per line.
readings() {
  cat "${1:-$HOME}/.local/state/agent-team/capacity/readings.jsonl" 2>/dev/null || true
}

# The day's janitor report, by local date.
day_report() {
  echo "$HOME/.local/state/agent-team/janitor/$(date +%F).md"
}

# What the Docker janitor wrote in its state directory, one name per line: everything there but
# the disk sweep's record and day files (disk.json, disk-<date>.md), which every run's disk step
# may write beside it.
janitor_files() {
  find "$HOME/.local/state/agent-team/janitor" -mindepth 1 ! -name 'disk.json' ! -name 'disk-*.md' -printf '%f\n' 2>/dev/null || true
}

@test "every step that logs on the holder logs in one run, in the heartbeat's order" {
  docker_machine
  stack_json '{"heartbeat_sweep": true, "heartbeat_janitor": true}'
  # coordinator: no session named coordinator is listed; finished: T7's idle reviewer, handed on
  # by its done, stopped; capacity: the same session, still listed by the stub and outside its
  # slice, placed.
  log_events <<LINES
launch T7 reviewer a1b2c3d4 $HOME/slots/proj/1
T7 {event: "done", role: "reviewer", session: "a1b2c3d4"}
LINES
  fake_placement
  fake_process 100 99 - claude
  stub_reply claude '[{"pid": 100, "id": "a1b2c3d4", "name": "T7-reviewer", "status": "idle"}]'
  # level: automatic mode at none for an hour over readings that span rise_minutes, so it rises.
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl minutes
  mkdir -p "${file%/*}"
  for minutes in 25 20 15 10 5; do
    jq -cn --arg at "$(date -u -d "$minutes minutes ago" +%FT%TZ)" \
      '{at: $at, os: "linux", memory: {total: 34359738368, available: 25769803776, team: 0, others: 8589934592}, cpu: null}' >>"$file"
  done
  jq -cn --arg ts "$(date -u -d '1 hour ago' +%FT%TZ)" '{ts: $ts, mode: "auto", level: "none", by: "auto", machine: "home-pc"}' \
    >"$TEAM_HOME/level.jsonl"
  # tmp: a stale no-mistakes leftover under the sandbox's /tmp root, on a tmpfs 10% full.
  mkdir -p "$TEAM_SYSTEM_ROOT/tmp/nm-cli-home-1"
  touch -d '125 minutes ago' "$TEAM_SYSTEM_ROOT/tmp/nm-cli-home-1"
  echo "tmpfs 17179869184 1717986919 rw,usrquota" >"$BATS_TEST_TMPDIR/df"
  # shellcheck disable=SC2030,SC2031 # each test is a subshell of its own
  export TEAM_TMP_DF=$BATS_TEST_TMPDIR/df
  # stacks: the sweep stops the idle conventioner-2; checkpoint: always a line; pack: 200 loose
  # objects; janitor: no report of today yet.
  add_loose 200
  run_bin -0 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint coordinator tmp finished capacity level stacks pack janitor"
}

@test "the stacks step is on without stack.json and without its key, and off while heartbeat_sweep is false; the janitor step stays off" {
  docker_machine
  stack_json '{"heartbeat_sweep": false, "idle_minutes": 0}'
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
  assert_equal "$(docker_acts)" ""
  [[ ! -e $HOME/.local/state/agent-team/stacks ]]
  # A file holding only other keys, as a machine that set its memory floor has.
  stack_json '{"memory_floor_gib": 1}'
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint stacks"
  assert_equal "$(docker_calls | sed -n 's/^compose -p \(.*\) stop$/\1/p')" conventioner-2
  # No file at all: the stopped stack runs again, and the sweep stops it again.
  rm "$HOME/.config/agent-team/stack.json"
  docker_state containers 'map(if .Config.Labels["com.docker.compose.project"] == "conventioner-2"
    then .State |= . + {Running: true, Status: "running"} else . end)'
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint stacks"
  assert_equal "$(docker_calls | grep -c '^compose -p conventioner-2 stop$')" 2
  assert_equal "$(janitor_files)" ""
}

@test "with heartbeat_sweep on, the stacks step sweeps after the level step, a log line per line the sweep prints" {
  docker_machine
  stack_json '{"heartbeat_sweep": true}'
  run_bin -0 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint stacks"
  assert_equal "$(grep ' stacks: ' <<<"$output" | cut -d ' ' -f 3-)" "$(cat "$HOME/.local/state/agent-team/stacks/sweep.log")"
  [[ $(grep ' stopped ' <<<"$output") =~ ^[0-9T:Z-]+" stacks: "[0-9T:Z-]+" stopped conventioner-2 of T7 in $STACK_WORKTREE: not seen busy since its start at "[0-9T:Z-]+" (idle_minutes 30), its data kept"$ ]]
  assert_contains "$output" " removed team stack conventioner-4: its worktree "
  assert_equal "$(docker_calls | sed -n 's/^compose -p \(.*\) stop$/\1/p')" conventioner-2
  # A sweep that stops and removes nothing prints nothing, so the step logs nothing; the janitor
  # stays off.
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
  assert_equal "$(janitor_files)" ""
}

@test "with heartbeat_janitor on, the janitor step runs team-janitor after the checkpoint, once a local day" {
  docker_machine
  # The sweep, on by default, would remove two of the three stacks the janitor is to remove.
  stack_json '{"heartbeat_janitor": true, "heartbeat_sweep": false}'
  local report
  report=$(day_report)
  # A dry run's report is no run of the day.
  mkdir -p "${report%/*}"
  echo "# a preview" >"${report%.md}-dry-run.md"
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint janitor"
  assert_equal "$(grep -c ' janitor: ' <<<"$output")" 1
  [[ $(tail -n 1 <<<"$output") =~ ^[0-9T:Z-]+" janitor: No alerts. Removed 3 objects, ".*" Report: ~/.local/state/agent-team/janitor/$(date +%F).md."$ ]]
  [[ -s $report ]]
  docker_calls | grep -qx 'compose -p conventioner-4 down -v --remove-orphans'
  # Today's report is there, so the next runs leave Docker alone.
  local calls
  calls=$(docker_acts | wc -l)
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
  assert_equal "$(docker_acts | wc -l)" "$calls"
}

@test "a failing step is logged with its reason, the steps after it still run, and the run exits 1" {
  docker_machine
  stack_json '{"heartbeat_sweep": true, "heartbeat_janitor": true}'
  stub_script claude <<'EOF'
echo "claude: the session list is down" >&2
exit 1
EOF
  run_bin -1 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint coordinator alert quota github finished capacity level stacks janitor alert"
  # The coordinator step cannot look for a coordinator, which fails the step, never the run.
  assert_equal "$(grep -E '^[^ ]+ coordinator: ' <<<"$output" | cut -d ' ' -f 2-)" \
    "coordinator: failed: cannot read the live session list (claude agents --json): claude: the session list is down"
  # The finished step warns and stops nothing, never failing the run.
  assert_equal "$(grep ' finished: ' <<<"$output" | cut -d ' ' -f 2-)" \
    "finished: warning: cannot read the live session list (claude agents --json), so no finished session was stopped"
  # The capacity step's reading still went in, without the sessions; its place failed.
  assert_equal "$(grep ' capacity: ' <<<"$output" | cut -d ' ' -f 2-)" \
    "capacity: failed: claude: the session list is down"
  # The level step applied the limits, but its stow plan needs the session list.
  assert_equal "$(grep ' level: ' <<<"$output" | cut -d ' ' -f 2-)" \
    "level: failed: the stow plan failed: team-capacity: cannot read the live session list (claude agents --json)"
  assert_equal "$(jq -c .sessions "$HOME/.local/state/agent-team/capacity/readings.jsonl")" false
  [[ $(grep ' stacks: failed: ' <<<"$output") =~ ^[0-9T:Z-]+" stacks: failed: ".*"the session list is down" ]]
  assert_contains "$(grep ' janitor: ' <<<"$output")" "No alerts."
  # teamd names team notice judge's caller from the same list, so no step judges its notices.
  assert_equal "$(grep -cE ' (alert: cannot judge the alerts|(quota|github): failed: cannot judge the [a-z]+ notices): claude agents --json failed: ' <<<"$output")" 4
  [[ -s $(day_report) ]]

  # Docker not answering: the sweep has nothing to sweep, which it logs nothing for, and the
  # janitor fails, its report then the day's, so it is not run again that day.
  rm "$STUB_FIXTURES/claude.sh"
  stub_reply claude "$COORDINATOR"
  rm "$(day_report)"
  docker_down
  next_round
  run_bin -1 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint janitor"
  [[ $(tail -n 1 <<<"$output") =~ ^[0-9T:Z-]+" janitor: failed: Docker does not answer: " ]]
  assert_contains "$(grep ' janitor: ' <<<"$output" | head -n 1)" "Docker does not answer ("
  [[ -s $(day_report) ]]
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
}

@test "the pack step packs the team home on the holder once it has 200 loose objects, unreachable ones too" {
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
  add_loose 150
  add_loose 60 --unreachable
  (($(loose_count) >= 200))
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint pack"
  [[ $(tail -n 1 <<<"$output") =~ ^[0-9T:Z-]+" pack: packed "[0-9]+" loose objects; 0 left loose, "[0-9.]+" "[KMG]iB" in packs"$ ]]
  assert_equal "$(tail -n 1 "$log")" "$(tail -n 1 <<<"$output")"
  assert_equal "$(loose_count)" 0
  add_loose 190
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"

  # A machine that does not hold the lease never packs.
  run -0 "$REPO_ROOT/bin/team" lease release
  add_loose 300
  run_bin -0 team-timers run
  assert_equal "$(grep -c ' pack: ' <<<"$output")" 0
}

# wall-clock: git trusts a gc.pid only while its file time is under 12 hours older than now, and
# the file time is the real clock's, so with the clock moved ahead git runs the gc it should refuse.
# bats test_tags=wall-clock
@test "a pack that fails is logged with git's reason, the steps after it still run, and the run exits 1" {
  docker_machine
  stack_json '{"heartbeat_janitor": true, "heartbeat_sweep": false}'
  add_loose 200
  # Another gc running, as git records it: a live process on this host.
  echo "$$ $(command -p uname -n)" >"$TEAM_HOME/.git/gc.pid"
  run_bin -1 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint pack janitor"
  [[ $(grep ' pack: ' <<<"$output") =~ " pack: failed: fatal: gc is already running on machine " ]]
}

@test "a hung Docker stops each step at its time limit, logged, and the run still checkpoints and frees its lock" {
  docker_machine
  stack_json '{"heartbeat_sweep": true, "heartbeat_janitor": true}'
  docker_hang
  # A reading of a minute ago, so the level step has limits to apply and reaches Docker.
  mkdir -p "$HOME/.local/state/agent-team/capacity"
  jq -cn --arg at "$(date -u -d '1 minute ago' +%FT%TZ)" \
    '{at: $at, os: "linux", memory: {total: 34359738368, available: 25769803776, team: 0, others: 8589934592}, cpu: null}' \
    >"$HOME/.local/state/agent-team/capacity/readings.jsonl"
  # Each step's limit starts when the step does, and the step must still reach its docker call
  # before it is stopped, which a loaded runner delays by seconds (32 copies of this test on 10
  # cores left a step stopped before its call, with 1 s for capacity, sweep and janitor and 4 s for
  # level, about 14 times what they take on an idle machine). So each limit is a generous 6 s (the
  # level step's 4 times that, since it first checks the lease and reads the budget), all well
  # inside their own 30 s for Docker; the hung calls stay until the limit, which makes this test
  # take their sum, 42 s, still under the run's 120 s limit from setup.
  TEAM_TIMERS_CAPACITY_SECONDS=6 TEAM_TIMERS_LEVEL_SECONDS=24 TEAM_TIMERS_SWEEP_SECONDS=6 \
    TEAM_TIMERS_JANITOR_SECONDS=6 run_bin -1 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint capacity level stacks janitor"
  [[ $(grep ' capacity: ' <<<"$output") =~ ^[0-9T:Z-]+" capacity: failed: timed out after 6 s"$ ]]
  [[ $(grep ' level: ' <<<"$output") =~ ^[0-9T:Z-]+" level: failed: timed out after 24 s"$ ]]
  [[ $(grep ' stacks: ' <<<"$output") =~ ^[0-9T:Z-]+" stacks: failed: timed out after 6 s"$ ]]
  [[ $(tail -n 1 <<<"$output") =~ ^[0-9T:Z-]+" janitor: failed: timed out after 6 s"$ ]]
  # Nothing they started is left waiting, and the janitor stopped wrote no report, so the next
  # run starts it again.
  local pid
  [[ $(grep -c . "$DOCKER_STATE/hung") == 4 ]]
  while read -r pid; do
    if [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; then
      echo "docker call $pid still waits"
      return 1
    fi
  done <"$DOCKER_STATE/hung"
  [[ ! -e $(day_report) ]]
  flock -n "$HOME/.local/state/agent-team/heartbeat.lock" true
}

@test "a malformed stack.json fails each step with the reason, never the run, and the checkpoint still runs" {
  docker_machine
  local file=$HOME/.config/agent-team/stack.json
  stack_json '{"heartbeat_sweep": "yes", "heartbeat_janitor": true}'
  run_bin -1 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint stacks janitor"
  [[ $(grep ' stacks: ' <<<"$output") =~ ^[0-9T:Z-]+" stacks: failed: $file: heartbeat_sweep must be true or false, not \"yes\""$ ]]
  [[ $(grep ' janitor: ' <<<"$output") =~ ^[0-9T:Z-]+" janitor: failed: $file: heartbeat_sweep must be true or false, not \"yes\""$ ]]
  stack_json '{"heartbeat_sweep": true,'
  run_bin -1 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint stacks janitor"
  assert_contains "$(grep ' stacks: ' <<<"$output")" " stacks: failed: $file is not JSON: "
  stack_json '[true]'
  run_bin -1 team-timers run
  [[ $(grep ' janitor: ' <<<"$output") =~ " janitor: failed: $file is not one JSON object"$ ]]
  assert_equal "$(docker_acts)" ""
}

@test "the heartbeat has no slots step: the capacity step takes the one reading, at most one a minute, before the level step" {
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
  assert_equal "$(readings | jq -c '[.os, .docker, .memory.total]')" '["linux",false,34359738368]'
  [[ ! -e $HOME/.local/state/agent-team/slots ]]
  run_bin -0 team-timers run
  assert_equal "$(readings | wc -l)" 1
  # Each step that logs says so in the run's order: capacity, then level.
  local file=$HOME/.config/agent-team/capacity.json
  echo '{"minor_share": 2}' >"$file"
  run_bin -1 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint capacity level"
  run_bin -0 team-timers --help
  [[ $output != *slots* ]]
}

@test "the capacity step takes a reading with the team's use per task on the holder every run, logging only the sessions it placed" {
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl
  assert_equal "$(jq -c '[.os, .systemd, .sessions, .tasks]' "$file")" '["linux",true,true,[]]'
  # A live team session outside its slice is placed, and that is logged.
  fake_placement
  fake_process 100 99 - claude
  stub_reply claude '[{"pid": 100, "id": "a1b2c3d4", "name": "T7-builder", "status": "idle"}, {"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]'
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint capacity"
  assert_equal "$(grep ' capacity: ' <<<"$output" | cut -d ' ' -f 2-)" "capacity: placed T7-builder a1b2c3d4 in agent-team-T7-a1b2c3d4.scope (1 process)"
  # Off the lease, none.
  make_machine laptop
  on_machine laptop run_bin -0 team-timers run
  [[ ! -e $BATS_TEST_TMPDIR/machines/laptop/home/.local/state/agent-team/capacity/readings.jsonl ]]
}

@test "a capacity step whose capacity.json is malformed is logged with the reason, its place still runs, and the run exits 1" {
  local file=$HOME/.config/agent-team/capacity.json
  mkdir -p "${file%/*}"
  echo '{"minor_share": "a third"}' >"$file"
  # Each read of the session list notes who made it: the run's steps, or teamd naming who calls
  # team notice judge.
  stub_script claude <<SH
printf '%s\\n' "\$(ps -o comm= -p "\$PPID")" >>'$BATS_TEST_TMPDIR/readers'
echo '$COORDINATOR'
SH
  run_bin -1 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint capacity level"
  [[ $(grep ' capacity: ' <<<"$output") =~ ^[0-9T:Z-]+" capacity: failed: $file: minor_share must be a number above 0 and at most 1, not \"a third\""$ ]]
  [[ $(grep ' level: ' <<<"$output") =~ ^[0-9T:Z-]+" level: failed: $file: minor_share must be a number above 0 and at most 1, not \"a third\""$ ]]
  [[ ! -e $HOME/.local/state/agent-team/capacity/readings.jsonl ]]
  # The coordinator step's session list and its sweep's, the finished step's and the place's.
  assert_equal "$(grep -vcx teamd "$BATS_TEST_TMPDIR/readers")" 4
}

@test "neither step runs off the lease, while another run holds the lock, offline or on a fenced machine; both run after the back step" {
  docker_machine
  stack_json '{"heartbeat_sweep": true, "heartbeat_janitor": true}'
  local state=$HOME/.local/state/agent-team calls
  make_machine laptop
  stack_json '{"heartbeat_sweep": true, "heartbeat_janitor": true}' "$BATS_TEST_TMPDIR/machines/laptop/home"
  on_machine laptop run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease"
  assert_equal "$(readings "$BATS_TEST_TMPDIR/machines/laptop/home")" ""

  mkdir -p "$state"
  run flock "$state/heartbeat.lock" "$REPO_ROOT/bin/team-timers" run
  assert_equal "$(steps "$output")" "run"

  stub_sleep </dev/null
  discord_answers
  cut_origin
  run_bin -75 team-timers run
  assert_equal "$(steps "$output")" "probe"
  run_bin -75 team-timers run
  assert_equal "$(steps "$output")" "probe"
  assert_equal "$(docker_calls)" ""
  assert_equal "$(readings)" ""

  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "back checkpoint stacks janitor"
  assert_equal "$(readings | wc -l)" 1

  laptop_pulls
  steal_lease laptop home-pc
  calls=$(docker_calls | wc -l)
  run_bin -0 team-timers run
  assert_contains "$output" "fenced home-pc"
  assert_equal "$(steps "$output")" "lease"
  run_bin -0 team-timers run
  assert_contains "$output" "home-pc is fenced since "
  assert_equal "$(steps "$output")" "lease"
  assert_equal "$(docker_calls | wc -l)" "$calls"
}

@test "watch prints a line when the offline flag appears and when it goes, checking every 60 s, and nothing in between" {
  local flag=$HOME/.local/state/agent-team/offline
  mkdir -p "${flag%/*}"
  # Each wait moves the outage on: it starts, holds, ends, then the stub stops the watch.
  stub_sleep <<EOF2
n=\$(cat "$BATS_TEST_TMPDIR/waits" 2>/dev/null || echo 0)
echo \$((n + 1)) >"$BATS_TEST_TMPDIR/waits"
case \$n in
  0) echo '{"since": "2026-10-23T13:05:00Z", "posted": true}' >"$flag" ;;
  1) ;;
  2) rm "$flag" ;;
  *) exit 143 ;;
esac
EOF2
  run_bin -143 --separate-stderr team-timers watch
  assert_equal "$stderr" ""
  assert_equal "$output" "GitHub unreachable since 2026-10-23T13:05:00Z; the team is holding
GitHub answers again (unreachable from 2026-10-23T13:05:00Z); the hold is over"
  assert_equal "$(stub_calls sleep)" '["60"]
["60"]
["60"]
["60"]'
}

@test "watch prints the hold at once when the flag is there as it starts, and reads an unreadable flag's time from the file" {
  local flag=$HOME/.local/state/agent-team/offline
  mkdir -p "${flag%/*}"
  echo '{"since": "2026-10-23T13:05:00Z", "posted": false}' >"$flag"
  stub_sleep <<<'exit 143'
  run_bin -143 team-timers watch
  assert_equal "$output" "GitHub unreachable since 2026-10-23T13:05:00Z; the team is holding"
  echo 'not json' >"$flag"
  touch -d 2026-10-23T14:00:00Z "$flag"
  run_bin -143 team-timers watch
  assert_equal "$output" "GitHub unreachable since 2026-10-23T14:00:00Z; the team is holding"
}

@test "watch --once prints the hold starting and exits 0, checking every 60 s" {
  local flag=$HOME/.local/state/agent-team/offline
  mkdir -p "${flag%/*}"
  # The outage starts during the second wait; a fifth wait would stop the stub with 143.
  stub_sleep <<EOF2
n=\$(cat "$BATS_TEST_TMPDIR/waits" 2>/dev/null || echo 0)
echo \$((n + 1)) >"$BATS_TEST_TMPDIR/waits"
case \$n in
  1) echo '{"since": "2026-10-23T13:05:00Z", "posted": true}' >"$flag" ;;
  4) exit 143 ;;
esac
EOF2
  run_bin -0 --separate-stderr team-timers watch --once
  assert_equal "$stderr" ""
  assert_equal "$output" "GitHub unreachable since 2026-10-23T13:05:00Z; the team is holding"
  assert_equal "$(stub_calls sleep)" '["60"]
["60"]'
}

@test "watch --once takes a hold already on as no change, and prints its end and exits 0" {
  local flag=$HOME/.local/state/agent-team/offline
  mkdir -p "${flag%/*}"
  echo '{"since": "2026-10-23T13:05:00Z", "posted": false}' >"$flag"
  stub_sleep <<EOF2
n=\$(cat "$BATS_TEST_TMPDIR/waits" 2>/dev/null || echo 0)
echo \$((n + 1)) >"$BATS_TEST_TMPDIR/waits"
case \$n in
  2) rm "$flag" ;;
  4) exit 143 ;;
esac
EOF2
  run_bin -0 team-timers watch --once
  assert_equal "$output" "GitHub answers again (unreachable from 2026-10-23T13:05:00Z); the hold is over"
  assert_equal "$(stub_calls sleep | grep -c .)" 3
}

@test "watch --once never ends while the flag stays as it found it" {
  local flag=$HOME/.local/state/agent-team/offline
  stub_sleep <<EOF2
n=\$(cat "$BATS_TEST_TMPDIR/waits" 2>/dev/null || echo 0)
echo \$((n + 1)) >"$BATS_TEST_TMPDIR/waits"
((n < 5)) || exit 143
EOF2
  run_bin -143 team-timers watch --once
  assert_equal "$output" ""
  # The same with a hold on all along.
  mkdir -p "${flag%/*}"
  echo '{"since": "2026-10-23T13:05:00Z", "posted": true}' >"$flag"
  rm "$BATS_TEST_TMPDIR/waits"
  run_bin -143 team-timers watch --once
  assert_equal "$output" ""
}

@test "enable refuses on an OS other than Linux or macOS" {
  stub_reply uname FreeBSD
  run_bin -1 --separate-stderr team-timers enable
  assert_equal "$stderr" "team-timers: FreeBSD has neither systemd nor launchd; the heartbeat runs on Linux or macOS"
}

@test "enable takes a TEAM_HOME a service file would need escaped on Linux and macOS alike, teamd's service quoting it" {
  # teamd's adapter escapes what its service file carries (on macOS the plist's, in its own tests);
  # caffeinate's LaunchAgent carries no path of the team's.
  local odd
  odd=$BATS_TEST_TMPDIR/team\&co
  mkdir "$odd"
  as_macos
  TEAM_HOME=$odd run_bin -0 team-timers enable
  grep -qxF "Environment=\"TEAM_HOME=$odd\"" "$units/agent-team-teamd.service"
  assert_equal "$(cat "$agents/agent-team.caffeinate.plist")" "$(expected_caffeinate_plist)"

  TEAM_HOME=$odd run_bin -0 team-timers disable
  stub_reply uname Linux
  TEAM_HOME=$odd run_bin -0 team-timers enable
  grep -qxF "Environment=\"TEAM_HOME=$odd\"" "$units/agent-team-teamd.service"
}

@test "team-timers refuses a malformed command line" {
  local args
  for args in "" "start" "enable --now" "status --yes" "health --once" "health --json --json" "run now" "run --once" \
    "watch --json" "watch --once --once"; do
    # shellcheck disable=SC2086 # each case is its words
    run_bin -2 --separate-stderr team-timers $args
    assert_equal "$stderr" "team-timers: usage: team-timers enable [--keep-disabled] | disable | status [--json] | health [--json] | run | watch [--once]"
  done
}

@test "no test reaches this machine's service managers: systemctl and launchctl are the sandbox's stubs" {
  assert_equal "$(command -v systemctl)" "$BATS_TEST_TMPDIR/stubs/systemctl"
  assert_equal "$(command -v launchctl)" "$BATS_TEST_TMPDIR/stubs/launchctl"
}

@test "the level step runs team-level tick after the capacity step, logging an automatic change it posts nowhere" {
  discord_answers
  fake_placement
  fake_process 100 99 - claude
  stub_reply claude '[{"pid": 100, "id": "a1b2c3d4", "name": "T7-builder", "status": "idle"}, {"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]'
  # Automatic mode at none for an hour, and a stored reading of the last hour each 5 minutes,
  # the other programs using 8 GiB of 32: the readings span rise_minutes, so it rises to full.
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl minutes
  mkdir -p "${file%/*}"
  for minutes in 25 20 15 10 5; do
    jq -cn --arg at "$(date -u -d "$minutes minutes ago" +%FT%TZ)" \
      '{at: $at, os: "linux", memory: {total: 34359738368, available: 25769803776, team: 0, others: 8589934592}, cpu: null}' >>"$file"
  done
  jq -cn --arg ts "$(date -u -d '1 hour ago' +%FT%TZ)" '{ts: $ts, mode: "auto", level: "none", by: "auto", machine: "home-pc"}' \
    >"$TEAM_HOME/level.jsonl"
  run_bin -0 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint capacity level"
  [[ $(grep ' level: ' <<<"$output") =~ ^[0-9T:Z-]+" level: Resources: auto raised the team to full (90%) at "[0-9:]{5}": other programs use "[0-9.]+" GiB of 32.0 GiB; nothing needs to stow"$ ]]
  # The change is level.jsonl's line, which the posted digest lists; nothing reaches #coordinator.
  assert_equal "$(posts)" ""
  assert_equal "$(jq -c '[.mode, .level, .by]' <(tail -n 1 "$TEAM_HOME/level.jsonl"))" '["auto","full","auto"]'
  # The level record went into the checkpoint.
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s -- level.jsonl)" "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)"
  # A run with nothing to change logs nothing for it.
  run_bin -0 team-timers run
  assert_equal "$(steps "$output")" "lease checkpoint"
}

@test "a level step that fails is logged with its reason, and the steps after it still run" {
  docker_machine
  stack_json '{"heartbeat_sweep": true}'
  echo 'not a level record' >"$TEAM_HOME/level.jsonl"
  run_bin -1 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint level stacks"
  [[ $(grep ' level: ' <<<"$output") =~ ^[0-9T:Z-]+" level: failed: $TEAM_HOME/level.jsonl has lines that are not level records ".*"line 1; fix or remove them, then run it again"$ ]]
  # The sweep after it still ran.
  assert_equal "$(docker_calls | sed -n 's/^compose -p \(.*\) stop$/\1/p')" conventioner-2
}

current_lines() {
  grep -E '^[^ ]+ current: ' <<<"$1" | cut -d' ' -f3- || true
}

@test "the current step reconciles both lists after the ledger step and before the queue step, logging each line as current: <line>" {
  jq -cn '{ts: "2026-11-15T09:00:00Z", task: "T5", event: "merged", url: "https://github.com/owner/proj/pull/5"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local closing="owe T5 the news of T5 | ledger 2026-11-15T08:00:00Z | until task T5 merged | added 2026-11-15T08:00:00Z"
  local old="ask - which login for the docs host | 1563000000000000046"
  mkdir -p "$TEAM_HOME/tasks" "$TEAM_HOME/assistant"
  printf '%s\n' '# Current items' "- $closing" >"$TEAM_HOME/tasks/current.md"
  printf '%s\n' '# Assistant items' "- $old" >"$TEAM_HOME/assistant/current.md"
  git -C "${TEAM_HOME:?}" add -A
  git -C "${TEAM_HOME:?}" commit -qm "test: the lists"
  # ledger: a line no reader can parse, so the steps around it log.
  cited_proposal node-pin T6
  echo 'not json' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-timers run
  assert_equal "$output" "$(cat "$log")"
  assert_equal "$(steps "$output")" "lease checkpoint ledger current queue alert"
  local all lines
  all=$(current_lines "$output")
  # Each commit's own line is logged too, one per list changed.
  assert_equal "$(grep -c '^team home: committed [0-9a-f]* chore: current \(closed\|migrated\) .* and pushed dev$' <<<"$all")" 2
  lines=$(grep -v '^team home: ' <<<"$all")
  assert_equal "$(sed -n 1p <<<"$lines")" "closed $(printf '%s' "$closing" | sha256sum | cut -c1-6): task T5 merged"
  [[ $(sed -n 2p <<<"$lines") =~ ^"migrated $(printf '%s' "$old" | sha256sum | cut -c1-6) as "[0-9a-f]{6}": review "[0-9-]{10}$ ]]
  assert_equal "$(sed -n '2,$p' "$TEAM_HOME/tasks/current.md")" ""
  grep -q "^- $old | review " "$TEAM_HOME/assistant/current.md"
  # Each change is committed and pushed; the next run has nothing to log.
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain -- tasks/current.md assistant/current.md)" ""
  run_bin -1 team-timers run
  assert_equal "$(current_lines "$output")" ""
}

@test "a current step stopped while GitHub hangs on a pr item has already committed the closes the records settle" {
  jq -cn '{ts: "2026-11-15T09:00:00Z", task: "T5", event: "merged", url: "https://github.com/owner/proj/pull/5"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local pr="owe - the merge news | https://github.com/owner/proj/pull/7 | until pr https://github.com/owner/proj/pull/7 merged | added 2026-11-15T08:00:00Z"
  local closing="owe T5 the news of T5 | ledger 2026-11-15T08:00:00Z | until task T5 merged | added 2026-11-15T08:00:00Z"
  mkdir -p "$TEAM_HOME/tasks"
  printf '%s\n' '# Current items' "- $pr" "- $closing" >"$TEAM_HOME/tasks/current.md"
  git -C "${TEAM_HOME:?}" add -A
  git -C "${TEAM_HOME:?}" commit -qm "test: the list"
  # A GitHub that hangs on the PR's state, far past the step's limit, and answers every other call.
  # The stopped step leaves that call running, so it also ends when the test says so.
  stub_script gh <<'EOF'
[[ "$1 $2" == "pr view" ]] || exit 0
exec 3>&-
tries=0
until [[ -e $STUB_FIXTURES/gh-release ]] || ((++tries > 200)); do command -p sleep 0.1; done
EOF
  TEAM_TIMERS_CURRENT_SECONDS=8 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  touch "$STUB_FIXTURES/gh-release"
  local lines
  lines=$(current_lines "$output" | grep -v '^team home: ')
  assert_equal "$lines" "closed $(printf '%s' "$closing" | sha256sum | cut -c1-6): task T5 merged
failed: timed out after 8 s"
  assert_equal "$(sed -n '2,$p' "$TEAM_HOME/tasks/current.md")" "- $pr"
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s -- tasks/current.md)" \
    "chore: current closed $(printf '%s' "$closing" | sha256sum | cut -c1-6): task T5 merged"
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain -- tasks/current.md)" ""
}

@test "the current step logs what a reconcile that went well says on stderr, an item it kept unchecked, as a problem line" {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team-current"
  cat >"$CODE_CHECKOUT/bin/team-current" <<'SH'
#!/usr/bin/env bash
echo "closed 3f9a1c: task T5 merged"
echo "team-current: kept 4b2d7e: cannot check pr https://github.com/o/r/pull/9 merged: gh: Not Found" >&2
echo >&2
echo "team-current: kept 5c3e8f: cannot check task T6 closed: the ledger could not be read" >&2
SH
  chmod +x "$CODE_CHECKOUT/bin/team-current"
  run_bin -0 team-timers run
  assert_equal "$(current_lines "$output")" "closed 3f9a1c: task T5 merged
kept 4b2d7e: cannot check pr https://github.com/o/r/pull/9 merged: gh: Not Found
kept 5c3e8f: cannot check task T6 closed: the ledger could not be read"
  assert_equal "$(current_lines "$(cat "$log")")" "$(current_lines "$output")"
  # The lines from stderr are problems, kept in the failures log; the step itself went well.
  assert_contains "$(problems)" "current: kept 4b2d7e: cannot check pr https://github.com/o/r/pull/9 merged: gh: Not Found"
  assert_contains "$(problems)" "current: kept 5c3e8f: cannot check task T6 closed: the ledger could not be read"
  [[ $(problems) != *"closed 3f9a1c"* ]]
  jq -e '.steps.current == null or .steps.current.reason == null' "$HOME/.local/state/agent-team/health.json"
}

@test "a current step that fails or outlasts TEAM_TIMERS_CURRENT_SECONDS is logged with its reason, failing its step alone and not the run" {
  local hung=$BATS_TEST_TMPDIR/hung
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team-current"
  cat >"$CODE_CHECKOUT/bin/team-current" <<'SH'
#!/usr/bin/env bash
echo "given: $*"
echo "team-current: tasks/current.md: not committed, so the change is undone" >&2
exit 1
SH
  chmod +x "$CODE_CHECKOUT/bin/team-current"
  run_bin -0 team-timers run
  assert_equal "$(current_lines "$output")" "given: reconcile
failed: tasks/current.md: not committed, so the change is undone"
  assert_contains "$(problems)" "current: failed: tasks/current.md: not committed, so the change is undone"
  assert_equal "$(jq -r '.steps.current.reason' "$HOME/.local/state/agent-team/health.json")" \
    "tasks/current.md: not committed, so the change is undone"

  cat >"$CODE_CHECKOUT/bin/team-current" <<SH
#!/usr/bin/env bash
trap '' TERM
command -p sleep 3000 &
echo "\$!" >>'$hung'
wait
SH
  # The sleep runs 3,000 s, past any test limit: a step not stopped holds the run, so the proof is
  # the sleep gone when the run returns, and no stopwatch judges it.
  TEAM_TIMERS_CURRENT_SECONDS=1 TEAM_TIMERS_KILL_SECONDS=1 run_bin -0 team-timers run
  assert_equal "$(current_lines "$output")" "failed: timed out after 1 s"
  assert_equal "$(still_running "$hung")" ""
  jq -e '.steps.current.runs == 2' "$HOME/.local/state/agent-team/health.json"
  grep -q '^CURRENT_TIMEOUT=${TEAM_TIMERS_CURRENT_SECONDS:-120}$' "$REPO_ROOT/bin/team-timers"
}

@test "the current step never runs off the lease, offline or on a fenced machine" {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm "$CODE_CHECKOUT/bin/team-current"
  printf '%s\n' '#!/usr/bin/env bash' "echo ran >>'$BATS_TEST_TMPDIR/current.ran'" >"$CODE_CHECKOUT/bin/team-current"
  chmod +x "$CODE_CHECKOUT/bin/team-current"
  make_machine laptop
  on_machine laptop run_bin -0 team-timers run
  [[ ! -e $BATS_TEST_TMPDIR/current.ran ]]

  stub_sleep </dev/null
  discord_answers
  cut_origin
  run_bin -75 team-timers run
  run_bin -75 team-timers run
  [[ ! -e $BATS_TEST_TMPDIR/current.ran ]]
  git -C "${TEAM_HOME:?}" remote set-url origin "${origin:?}"
  run_bin -0 team-timers run
  assert_equal "$(cat "$BATS_TEST_TMPDIR/current.ran")" "ran"

  laptop_pulls
  steal_lease laptop home-pc
  run_bin -0 team-timers run
  assert_contains "$output" "fenced home-pc"
  run_bin -0 team-timers run
  assert_equal "$(cat "$BATS_TEST_TMPDIR/current.ran")" "ran"
}
