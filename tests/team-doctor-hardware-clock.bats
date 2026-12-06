#!/usr/bin/env bats
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the hardware-clock line, whether the hardware clock keeps UTC and this boot's clock
# was not stepped back, read from a stubbed timedatectl and journalctl.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  only_checks 215-hardware-clock.sh
}

pass="PASS hardware-clock: the hardware clock keeps UTC and this boot's clock was not stepped back over 10 minutes"
registry_fix='on a machine that also boots Windows, run once in an admin Windows prompt: reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f; otherwise set the firmware clock to UTC'
unread_journal="WARN hardware-clock: cannot read this boot's journal; fix: check that journalctl -b 0 reads, then run team-doctor again"

# journal_is <offset>...: this boot's journal, one entry a second of its monotonic time, each
# entry's realtime that second of 2026 plus its <offset> in seconds.
journal_is() {
  local offset at=0 entry entries=()
  for offset; do
    at=$((at + 1))
    printf -v entry '{"__REALTIME_TIMESTAMP":"%d","__MONOTONIC_TIMESTAMP":"%d"}' \
      "$(((1767225600 + at + offset) * 1000000))" "$((at * 1000000))"
    entries+=("$entry")
  done
  stub_reply journalctl "$(printf '%s\n' "${entries[@]}")"
}

# stepped <time>: the warning of a clock stepped back <time> after boot.
stepped() {
  echo "WARN hardware-clock: this boot's clock was stepped back $1 after boot: the hardware clock was ahead, as Windows leaves it when it keeps the hardware clock in local time; fix: $registry_fix"
}

@test "a hardware clock that keeps UTC, on a boot whose clock was not stepped back, passes" {
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$pass"
  assert_equal "$(stub_calls timedatectl)" '["show","-p","LocalRTC","--value"]'
  assert_equal "$(stub_calls journalctl)" '["-b","0","-o","json","--output-fields=__REALTIME_TIMESTAMP,__MONOTONIC_TIMESTAMP","--no-pager"]'
}

@test "a hardware clock that keeps local time warns, naming timedatectl set-local-rtc, whatever the journal shows" {
  stub_reply timedatectl yes
  journal_is 28801 0
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "WARN hardware-clock: the hardware clock keeps local time (LocalRTC=yes), so each boot starts off by the zone's offset until NTP steps it; fix: sudo timedatectl set-local-rtc 0"
}

@test "a boot whose clock was stepped back over 10 minutes warns with its largest step, naming the Windows registry fix" {
  journal_is 28801 28801 0 0
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$(stepped '8 h 0 min')"
  journal_is 601 0
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$(stepped '0 h 10 min')"
  journal_is 1000 300 4259 300
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$(stepped '1 h 5 min')"
}

@test "a step back of 10 minutes or less passes, as do small steps that add up to more and a suspend's rise" {
  local offsets
  for offsets in "599 0" "600 0" "800 400 0" "0 36000 36000"; do
    # shellcheck disable=SC2086 # the offsets, each its own argument
    journal_is $offsets
    run_bin -0 team-doctor
    assert_equal "$(line_of hardware-clock)" "$pass"
  done
}

@test "only the first 20,000 entries of the journal are read, and journalctl cut off there by the pipe still counts" {
  # 25,000 entries, the clock an hour ahead before entry <journal-step>, and the end SIGPIPE
  # gives journalctl.
  stub_script journalctl <<'EOF'
awk -v step="$(<"$STUB_FIXTURES/journal-step")" 'BEGIN {
  for (i = 1; i <= 25000; i++)
    printf "{\"__REALTIME_TIMESTAMP\":\"%d000000\",\"__MONOTONIC_TIMESTAMP\":\"%d000000\"}\n",
      1767225600 + i + (i < step ? 3600 : 0), i
}' 2>/dev/null || true
exit 141
EOF
  echo 20000 >"$STUB_FIXTURES/journal-step"
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$(stepped '1 h 0 min')"
  echo 20001 >"$STUB_FIXTURES/journal-step"
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$pass"
}

@test "a timedatectl that fails warns that it cannot read the hardware clock, with its last stderr line" {
  local fix="check that timedatectl answers, then run team-doctor again"
  stub_script timedatectl <<'EOF'
echo "System has not been booted with systemd as init system (PID 1). Can't operate." >&2
echo "Failed to connect to system scope bus via local transport: Host is down" >&2
exit 1
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "WARN hardware-clock: cannot read whether the hardware clock keeps local time: Failed to connect to system scope bus via local transport: Host is down; fix: $fix"
  stub_script timedatectl <<'EOF'
exit 1
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "WARN hardware-clock: cannot read whether the hardware clock keeps local time: timedatectl failed and said nothing; fix: $fix"
}

@test "a journal that journalctl fails on, that holds no entry or that jq cannot read warns that it cannot read it" {
  journal_is 0 0
  echo 1 >"$STUB_FIXTURES/journalctl.status"
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$unread_journal"
  stub_reply journalctl ''
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$unread_journal"
  stub_reply journalctl '-- No entries --'
  run_bin -0 team-doctor
  assert_equal "$(line_of hardware-clock)" "$unread_journal"
}

@test "on macOS, and on an OS the os check fails, there is no hardware-clock line" {
  on_macos
  run_bin -0 team-doctor
  assert_equal "$(checks)" os
  echo Linux >"$STUB_FIXTURES/uname.out"
  printf '%s\n' 'PRETTY_NAME="Debian GNU/Linux"' 'ID=debian' >"$TEAM_OS_RELEASE"
  run_bin -1 team-doctor
  assert_equal "$(checks)" os
  assert_equal "$(stub_calls timedatectl)$(stub_calls journalctl)" ""
}
