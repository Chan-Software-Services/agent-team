#!/usr/bin/env bats
# shellcheck disable=SC2153 # TOOL_STUBS and the other globals are helpers/doctor.bash's
# team-doctor: the gate daemon line (bin/lib/doctor.d/172-gate-daemon.sh), on the machine
# tests/helpers/doctor.bash builds: no-mistakes a version stub, its daemon status answered by
# gate_daemon_runs, the daemon's /proc under TEAM_CGROUP_ROOT, and on macOS ps's elapsed time.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  only_checks 172-gate-daemon.sh
  tools_at arch
}

restart_fix="Daniel or the coordinator runs no-mistakes daemon restart (never --force) once no gate runs"

@test "the gate daemon line passes while the daemon runs the no-mistakes the tool line checked, or does not run" {
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "PASS gate daemon: the gate's daemon (pid 4242) runs $TOOL_STUBS/no-mistakes"
  # The link is the same file as the checked one, by another path, as a link on PATH is.
  mkdir -p "$BATS_TEST_TMPDIR/other"
  ln -s "$TOOL_STUBS/no-mistakes" "$BATS_TEST_TMPDIR/other/no-mistakes"
  gate_daemon_runs 4242 "$BATS_TEST_TMPDIR/other/no-mistakes"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "PASS gate daemon: the gate's daemon (pid 4242) runs $TOOL_STUBS/no-mistakes"
  echo 'echo "daemon not running"' >"$TOOL_ANSWERS/no-mistakes/daemon_status.sh"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "PASS gate daemon: the gate's daemon is not running, so it runs no old no-mistakes"
}

@test "the gate daemon line warns while no-mistakes is not installed" {
  answer "$(lock_of no-mistakes .version_cmd)"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'gate daemon')" "WARN gate daemon: unknown, since no-mistakes is not installed; fix: the tool no-mistakes line's fix"
}

@test "the gate daemon line warns while the status does not answer, says nothing or says another thing" {
  printf '%s\n' 'exec sleep 30' >"$TOOL_ANSWERS/no-mistakes/daemon_status.sh"
  TEAM_DOCTOR_DAEMON_SECONDS=1 run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "WARN gate daemon: unknown: no-mistakes daemon status did not answer within 1 s; fix: run team-doctor again"
  printf '%s\n' 'echo' 'echo "error: cannot reach the daemon socket"' >"$TOOL_ANSWERS/no-mistakes/daemon_status.sh"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "WARN gate daemon: unknown: no-mistakes daemon status said: error: cannot reach the daemon socket; fix: run team-doctor again"
  printf '%s\n' 'exit 3' >"$TOOL_ANSWERS/no-mistakes/daemon_status.sh"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "WARN gate daemon: unknown: no-mistakes daemon status said: nothing (exit 3); fix: run team-doctor again"
  # A running line with no pid is no pid.
  printf '%s\n' 'echo "daemon running"' >"$TOOL_ANSWERS/no-mistakes/daemon_status.sh"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "WARN gate daemon: unknown: no-mistakes daemon status said: daemon running; fix: run team-doctor again"
}

@test "the gate daemon line fails while the daemon runs a binary deleted since it started, or another no-mistakes" {
  gate_daemon_runs 4242 "$TOOL_STUBS/no-mistakes (deleted)"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'gate daemon')" "FAIL gate daemon: the gate's daemon (pid 4242) still runs $TOOL_STUBS/no-mistakes, deleted since it started, so its gate runs are not the no-mistakes the tool no-mistakes line checked; fix: $restart_fix"
  fake_agent "$BATS_TEST_TMPDIR/old/no-mistakes" 'no-mistakes version v1.0.0'
  gate_daemon_runs 4242 "$BATS_TEST_TMPDIR/old/no-mistakes"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'gate daemon')" "FAIL gate daemon: the gate's daemon (pid 4242) runs $BATS_TEST_TMPDIR/old/no-mistakes, not $TOOL_STUBS/no-mistakes; fix: $restart_fix"
}

@test "the gate daemon line warns while the daemon's executable cannot be read, the process having ended or being another user's" {
  rm -rf "${TEAM_CGROUP_ROOT:?}/proc/4242"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "WARN gate daemon: unknown: /proc/4242/exe cannot be read; fix: run team-doctor again"
}

@test "on macOS the gate daemon line fails while the binary was written after the daemon started" {
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "PASS gate daemon: the gate's daemon (pid 4242) runs $TOOL_STUBS/no-mistakes"
  # ps prints the elapsed time as [[dd-]hh:]mm:ss, and the line reads each form.
  local delta
  for delta in -5 -4000 -200000; do
    daemon_started "$delta"
    run_bin -1 team-doctor
    assert_equal "$(line_of 'gate daemon')" "FAIL gate daemon: the gate's daemon (pid 4242) started before $TOOL_STUBS/no-mistakes was last written, so it may run the old binary; fix: $restart_fix"
  done
  # Started at the moment the binary was written, or after: it runs that binary.
  for delta in 0 4000 200000; do
    daemon_started "$delta"
    run_bin -0 team-doctor
    assert_equal "$(line_of 'gate daemon')" "PASS gate daemon: the gate's daemon (pid 4242) runs $TOOL_STUBS/no-mistakes"
  done
  # An elapsed time it cannot read, or none: unknown.
  echo 'echo "not a time"' >"$TOOL_ANSWERS/ps/-o_etime=_-p_4242.sh"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "WARN gate daemon: unknown: ps gave no elapsed time for pid 4242, or $TOOL_STUBS/no-mistakes cannot be read; fix: run team-doctor again"
  : >"$TOOL_ANSWERS/ps/-o_etime=_-p_4242.sh"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate daemon')" "WARN gate daemon: unknown: ps gave no elapsed time for pid 4242, or $TOOL_STUBS/no-mistakes cannot be read; fix: run team-doctor again"
}
