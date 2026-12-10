#!/usr/bin/env bats
# The sandbox's fake service managers (fake_service_managers in tests/helpers/common.bash), where a
# test reads what the machine's own would say: the main process of a loaded launchd job.

load helpers/common

setup() {
  sandbox
  fake_service_managers
  domain=gui/$(id -u)
}

# A launchd plist of job <label> that runs <program> serve, as teamd service ensure writes one on a
# Mac, at the path it prints: plist <label> <program>
plist() {
  local file=$BATS_TEST_TMPDIR/$1.plist
  printf '%s\n' '<plist version="1.0">' '<dict>' \
    $'\t<key>Label</key>' $'\t'"<string>$1</string>" \
    $'\t<key>ProgramArguments</key>' $'\t<array>' $'\t\t'"<string>$2</string>" \
    $'\t\t<string>serve</string>' $'\t</array>' '</dict>' '</plist>' >"$file"
  echo "$file"
}

# The pid job <label>'s print gives, or nothing: printed_pid <label>
printed_pid() {
  launchctl print "$domain/$1" | sed -n $'s/^\tpid = //p'
}

# Whether process <pid>'s file is <file>, as teamd service ensure judges a service current: runs
# <pid> <file>
runs() {
  if [[ -d /proc/$$ ]]; then
    [[ /proc/$1/exe -ef $2 ]]
  else
    [[ $(lsof -n -P -w -a -p "$1" -d txt -F n | sed -n 's/^n//p' | head -n 1) -ef $2 ]]
  fi
}

# Within 5 s, process <pid>'s file is <file>, which it is only once the start's exec is done:
# comes_to_run <pid> <file>
comes_to_run() {
  local i
  for ((i = 0; i < 100; i++)); do
    ! runs "$1" "$2" || return 0
    pause 0.05
  done
  echo "process $1 does not run $2" >&2
  return 1
}

@test "a bootstrap of teamd's plist starts the plist's program, print gives its id and bootout ends it" {
  launchctl bootstrap "$domain" "$(plist agent-team-teamd "$TEAMD_FOR_TESTS")"
  local pid
  pid=$(printed_pid agent-team-teamd)
  comes_to_run "$pid" "$TEAMD_FOR_TESTS"
  # It ends by itself once idle, so a test that never stops it leaves nothing.
  assert_contains "$(ps -ww -o args= -p "$pid")" "serve --idle-exit 120"
  launchctl bootout "$domain/agent-team-teamd"
  gone_or_zombie "$pid"
}

@test "kickstart leaves a running main process, and with -k ends it and starts the program anew" {
  launchctl bootstrap "$domain" "$(plist agent-team-teamd "$TEAMD_FOR_TESTS")"
  local first second
  first=$(printed_pid agent-team-teamd)
  comes_to_run "$first" "$TEAMD_FOR_TESTS"
  launchctl kickstart "$domain/agent-team-teamd"
  assert_equal "$(printed_pid agent-team-teamd)" "$first"
  launchctl kickstart -k "$domain/agent-team-teamd"
  second=$(printed_pid agent-team-teamd)
  [[ $second != "$first" ]]
  gone_or_zombie "$first"
  comes_to_run "$second" "$TEAMD_FOR_TESTS"
  launchctl bootout "$domain/agent-team-teamd"
  gone_or_zombie "$second"
}

@test "print gives no pid once the door's main process is gone, the job still loaded" {
  local program=$BATS_TEST_TMPDIR/door-discord i
  printf '#!/bin/sh\nexit 0\n' >"$program"
  chmod +x "$program"
  launchctl bootstrap "$domain" "$(plist agent-team-door-discord "$program")"
  for ((i = 0; i < 100; i++)); do
    [[ -n $(printed_pid agent-team-door-discord) ]] || break
    pause 0.05
  done
  assert_equal "$(printed_pid agent-team-door-discord)" ""
  assert_contains "$(launchctl print "$domain/agent-team-door-discord")" "state = "
}

@test "a job that is neither teamd nor the door runs nothing, and print gives it the pid 4242" {
  launchctl bootstrap "$domain" "$(plist agent-team.caffeinate "$TEAMD_FOR_TESTS")"
  assert_equal "$(printed_pid agent-team.caffeinate)" 4242
  [[ ! -e $HOME/.fake-launchd/agent-team.caffeinate.MainPID ]]
  launchctl bootout "$domain/agent-team.caffeinate"
  run -113 launchctl print "$domain/agent-team.caffeinate"
}
