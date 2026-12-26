#!/usr/bin/env bats
# The sandbox's fake service managers (fake_service_managers in tests/helpers/common.bash), where a
# test reads what the machine's own would say: the main process of a loaded launchd job, and whether
# systemd has read a unit as it is and calls it enabled.

load helpers/common

setup() {
  sandbox
  fake_service_managers
  domain=gui/$(id -u)
}

# A launchd plist of job <label> that runs <program> serve, as teamd service ensure writes one on a
# Mac, with <mark> as its definition mark when one is given, at the path it prints: plist <label>
# <program> [<mark>]
plist() {
  local file=$BATS_TEST_TMPDIR/$1.plist environment=()
  [[ -z ${3:-} ]] || environment=($'\t<key>EnvironmentVariables</key>' $'\t<dict>'
    $'\t\t<key>AGENT_TEAM_DEFINITION</key>' $'\t\t'"<string>$3</string>" $'\t</dict>')
  printf '%s\n' '<plist version="1.0">' '<dict>' \
    $'\t<key>Label</key>' $'\t'"<string>$1</string>" \
    $'\t<key>ProgramArguments</key>' $'\t<array>' $'\t\t'"<string>$2</string>" \
    $'\t\t<string>serve</string>' $'\t</array>' "${environment[@]}" '</dict>' '</plist>' >"$file"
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
  # It ends with its test, or by itself once idle, and appends nothing the test did not ask for.
  assert_contains "$(ps -ww -o args= -p "$pid")" "serve --idle-exit 900 --no-heartbeat --no-inbox --no-lease-watch"
  launchctl bootout "$domain/agent-team-teamd"
  gone_or_zombie "$pid"
}

@test "print gives no pid once the door's main process is gone, the job still loaded" {
  local i
  # A program that ends at once, whatever it is given.
  launchctl bootstrap "$domain" "$(plist agent-team-door-discord "$(type -P true)")"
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

@test "print gives the definition mark of the plist as it was loaded, whatever the file says since" {
  launchctl bootstrap "$domain" "$(plist agent-team.caffeinate "$TEAMD_FOR_TESTS" older)"
  plist agent-team.caffeinate "$TEAMD_FOR_TESTS" newer >/dev/null
  assert_contains "$(launchctl print "$domain/agent-team.caffeinate")" \
    $'\tenvironment = {\n\t\tAGENT_TEAM_DEFINITION => older\n\t}'
}

@test "systemctl show gives NeedDaemonReload by the unit file against the last daemon-reload's copy, and UnitFileState by enable and disable" {
  local units=$HOME/.config/systemd/user unit=agent-team-other.service
  mkdir -p "$units"
  # Never read by a daemon-reload, a unit is loaded fresh, as systemd loads one on its first use.
  printf '[Service]\nExecStart=/bin/true\n' >"$units/$unit"
  run -0 systemctl --user show "$unit" -p NeedDaemonReload,UnitFileState
  assert_equal "$output" "$(printf '%s\n' NeedDaemonReload=no UnitFileState=disabled)"
  run -0 systemctl --user daemon-reload
  run -0 systemctl --user enable "$unit"
  run -0 systemctl --user show "$unit" -p NeedDaemonReload,UnitFileState
  assert_equal "$output" "$(printf '%s\n' NeedDaemonReload=no UnitFileState=enabled)"
  printf '[Service]\nExecStart=/bin/false\n' >"$units/$unit"
  run -0 systemctl --user show "$unit" -p NeedDaemonReload
  assert_equal "$output" NeedDaemonReload=yes
  run -0 systemctl --user daemon-reload
  run -0 systemctl --user disable "$unit"
  run -0 systemctl --user show "$unit" -p NeedDaemonReload,UnitFileState
  assert_equal "$output" "$(printf '%s\n' NeedDaemonReload=no UnitFileState=disabled)"
  # A removed unit's copy goes with the next daemon-reload, and its file state is none.
  rm "$units/$unit"
  run -0 systemctl --user daemon-reload
  [[ ! -e $HOME/.fake-systemd/$unit.loaded ]]
  run -0 systemctl --user show "$unit" -p NeedDaemonReload,UnitFileState
  assert_equal "$output" "$(printf '%s\n' NeedDaemonReload=no UnitFileState=)"
}

@test "a fake main process ends with the test that started it, not only with its file" {
  local fixture=$BATS_TEST_TMPDIR/ends.bats
  cat >"$fixture" <<FIXTURE
load '$REPO_ROOT/tests/helpers/common'
setup() { sandbox; fake_service_managers; }
@test "starts one" {
  launchctl bootstrap "gui/\$(id -u)" "\$PLIST"
  launchctl print "gui/\$(id -u)/agent-team-teamd" | sed -n \$'s/^\tpid = //p' >"\$STARTED"
  kill -0 "\$(<"\$STARTED")"
}
@test "finds it gone" { gone_or_zombie "\$(<"\$STARTED")"; }
FIXTURE
  PLIST=$(plist agent-team-teamd "$TEAMD_FOR_TESTS") STARTED=$BATS_TEST_TMPDIR/started \
    run -0 "$REPO_ROOT/tests/vendor/bats-core/bin/bats" "$fixture"
}
