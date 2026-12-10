# Ends what a bats file's tests left running, before bats removes the run directory, which holds
# every test's directory, once the run's last test has ended. A process still running may write
# there meanwhile, and the file then fails with "rm: cannot remove '.../test': Directory not empty"
# though every test passed: teamd's and door-discord's first log line of a new UTC day opens that
# day's file, making the directories above it again.
# tests/helpers/common.bash sources this file, so its teardown_file runs after the tests of every
# bats file; tests/repo.bats holds that no file replaces it.
# shellcheck shell=bash

# The services the helpers start and leave running, by their command lines: teamd serve
# (teamd-start.bash and the fake service managers), door-discord serve (door-for-tests and the
# same) and the stub Discord (discord_stub). Any other process a test leaves running is its to end.
TEST_SERVICES='(^|/)(teamd|door-discord) serve( |$)|/tests/helpers/discord-stub '

teardown_file() {
  untraced end_test_processes
}

# end_test_processes: end each process the file's tests left running (file_processes) and wait
# until it is gone: a service (TEST_SERVICES) or the sleep of bats' own time limit
# (countdown_sleep) by TERM at once, and KILL after 5 seconds; any other is given TESTS_LEFTOVER_SECONDS (default 10) to end by itself, after which it is named with its
# test, killed, and the function fails.
end_test_processes() {
  local pid test args tick found failed=0 grace=$((10 * ${TESTS_LEFTOVER_SECONDS:-10}))
  for ((tick = 0; tick <= grace + 100; tick++)); do
    found=$(file_processes) || return
    [[ -n $found ]] || return "$failed"
    while read -r pid test; do
      args=$(ps -o args= -p "$pid") || continue
      if [[ $args =~ $TEST_SERVICES ]] || countdown_sleep "$pid" "$args"; then
        if ((tick < 50)); then kill "$pid" 2>/dev/null || true; else kill -KILL "$pid" 2>/dev/null || true; fi
      elif ((tick >= grace)); then
        echo "tests/helpers/leftovers.bash: test $(test_named "$test"), left a process running: $pid $args"
        kill -KILL "$pid" 2>/dev/null || true
        failed=1
      fi
    done <<<"$found"
    pause 0.1
  done
  echo "tests/helpers/leftovers.bash: still running after KILL: ${found//$'\n'/, }"
  return 1
}

# countdown_sleep <pid> <command line>: whether the process is the sleep of bats' per-test time
# limit, which is left behind when its test ends before bats' countdown shell has set the trap that
# ends it. Its command line may also be a test's own, so it is told by what bats does to it and a
# test does not: it starts with standard input, output and error all closed.
countdown_sleep() {
  local open
  [[ -n ${BATS_TEST_TIMEOUT:-} && $2 == "sleep $BATS_TEST_TIMEOUT" ]] || return 1
  if [[ -d /proc/$1/fd ]]; then
    [[ ! -L /proc/$1/fd/0 && ! -L /proc/$1/fd/1 && ! -L /proc/$1/fd/2 ]]
  else
    # macOS has no /proc.
    open=$(command -p lsof -w -p "$1" -Ff) && ! grep -qx 'f[012]' <<<"$open"
  fi
}

# file_processes: "<pid> <test number>" for each process still running that a test of this file
# started: this user's whose environment holds this file's BATS_FILE_TMPDIR and the
# BATS_TEST_TMPDIR of a test of this run, as bats gives it or resolved, as the sandbox does. One
# started with an emptied environment is not found. Nor is a background shell of the test itself, a
# ( ... ) & or a { ...; } &, which ps shows without the environment bats gave the test: it is seen
# only through the programs it runs.
file_processes() {
  local me run environment=e
  me=$(id -u)
  run=$(cd -P -- "$BATS_RUN_TMPDIR" && pwd -P) || return
  # ps shows the environment after the arguments: procps with e, macOS's with -E.
  [[ $(command -p uname) != Darwin ]] || environment=-E
  # awk's own variables hold what it looks for without the blank before it that a process's
  # environment has, so it never finds itself.
  command -p ps -U "$me" -ww -o pid=,args= "$environment" |
    FILE="BATS_FILE_TMPDIR=$BATS_FILE_TMPDIR" GIVEN="BATS_TEST_TMPDIR=$BATS_RUN_TMPDIR/test/" \
      RESOLVED="BATS_TEST_TMPDIR=$run/test/" awk '
      {
        line = $0 " "
        if (!index(line, " " ENVIRON["FILE"] " ")) next
        prefix = " " ENVIRON["GIVEN"]
        if (!index(line, prefix)) prefix = " " ENVIRON["RESOLVED"]
        if (!(at = index(line, prefix))) next
        test = substr(line, at + length(prefix))
        sub(/[^0-9].*/, "", test)
        print $1, test
      }'
}

# test_named <test number>: "<number>, "<name>"" of that test of the run, its name read back from
# the function name bats keeps in the run directory: a space as _, any other character that is no
# letter or digit as - and its two hex digits. A name with no such character but _ and - has its _
# encoded twice, as -2d5f; every - there is then followed by 2d.
test_named() {
  local name=''
  IFS= read -r name <"$BATS_RUN_TMPDIR/test/$1.name" || true
  name=${name#test_}
  name=${name//_/ }
  [[ ${name//-2d/} == *-* ]] || name=${name//-2d5f/_}
  printf '%s, "%b"' "$1" "${name//-/\\x}"
}
