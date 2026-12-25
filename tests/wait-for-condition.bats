#!/usr/bin/env bats
# wait_for_condition (tests/helpers/common.bash), the tests' shared bounded wait: it asks a command
# until it succeeds, pausing between asks, and a wait that runs out fails there, saying what it
# waited for. The asks are counted by the condition and the pauses by a stub of the machine's
# sleep, so no case here reads a clock, and only the case of a test's own sleep stub pauses for
# real, twice.
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own

load helpers/common

setup() {
  sandbox
}

# from_ask <n>: a condition that holds from its <n>th ask on, each ask a line of
# $BATS_TEST_TMPDIR/asks.
from_ask() {
  echo ask >>"$BATS_TEST_TMPDIR/asks"
  (($(wc -l <"$BATS_TEST_TMPDIR/asks") >= $1))
}

# before_ask <n>: a condition that holds until its <n>th ask, each ask counted as from_ask's.
before_ask() {
  echo ask >>"$BATS_TEST_TMPDIR/asks"
  (($(wc -l <"$BATS_TEST_TMPDIR/asks") < $1))
}

# How many times the condition was asked.
asks() {
  wc -l <"$BATS_TEST_TMPDIR/asks"
}

# counted_pauses: from here on a pause takes no time and is one line of pauses' output, the
# seconds it was asked for.
counted_pauses() {
  stub_command sleep
  : >"$STUB_FIXTURES/sleep.out"
  # shellcheck disable=SC2034 # pause (tests/helpers/common.bash) runs it
  PAUSE_SLEEP=$BATS_TEST_TMPDIR/stubs/sleep
}

pauses() {
  stub_calls sleep | jq -r '.[0]'
}

# A process that has ended and been waited for: sets ended to its pid.
ended_process() {
  (:) 3>&- &
  ended=$!
  wait "$ended"
}

# The hand-written loop this helper replaces often left out its last step, the check after it, so
# a wait that ran out went on and the test failed later on another line.
@test "a condition that never comes true fails after its bound, saying what it waited for" {
  counted_pauses
  run -1 --separate-stderr wait_for_condition 2 "the coordinator's session to go" from_ask 1000
  assert_equal "$stderr" "waited 2 s for the coordinator's session to go"
  assert_equal "$output" ""
  # 20 pauses of 0.05 s for each second, and an ask before each and after the last.
  assert_equal "$(pauses | sort | uniq -c | tr -s ' ')" " 40 0.05"
  assert_equal "$(asks)" 41
}

@test "a condition that holds at the first ask ends the wait at once, with no pause" {
  counted_pauses
  run -0 --separate-stderr wait_for_condition 30 "the file" from_ask 1
  assert_equal "$stderr$output" ""
  assert_equal "$(asks)" 1
  assert_equal "$(pauses)" ""
}

@test "a condition that comes true at a later ask ends the wait then" {
  counted_pauses
  run -0 --separate-stderr wait_for_condition 30 "the file" from_ask 3
  assert_equal "$stderr$output" ""
  assert_equal "$(asks)" 3
  assert_equal "$(pauses)" "0.05
0.05"
}

@test "with ! the wait is for the command to fail" {
  counted_pauses
  run -0 --separate-stderr wait_for_condition 30 "the process to end" ! before_ask 3
  assert_equal "$stderr$output" ""
  assert_equal "$(asks)" 3
  run -1 --separate-stderr wait_for_condition 1 "the process to end" ! true
  assert_equal "$stderr" "waited 1 s for the process to end"
}

@test "a wait ends at once when the process it needs has ended" {
  local ended
  counted_pauses
  ended_process
  run -1 --separate-stderr wait_for_condition --alive "$ended" 30 "the holder to take the lock" from_ask 1000
  assert_equal "$stderr" "stopped waiting for the holder to take the lock: process $ended ended"
  assert_equal "$(pauses)" ""
  # While it runs the wait goes on: this shell is the process.
  run -0 --separate-stderr wait_for_condition --alive "$BASHPID" 30 "the holder to take the lock" from_ask 5
  assert_equal "$stderr$output" ""
}

@test "a process that made the condition true as its last act is no failure" {
  local ended
  counted_pauses
  ended_process
  # False at the first ask, true by the one after the process is seen gone.
  run -0 --separate-stderr wait_for_condition --alive "$ended" 30 "the holder to take the lock" from_ask 2
  assert_equal "$stderr$output" ""
  assert_equal "$(asks)" 2
  assert_equal "$(pauses)" ""
}

@test "a test's sleep stub does not reach the wait" {
  stub_command sleep
  run -0 --separate-stderr wait_for_condition 30 "the file" from_ask 3
  assert_equal "$stderr$output" ""
  assert_equal "$(stub_calls sleep)" ""
}

@test "the condition's output is dropped, and it runs in the caller's shell" {
  local reader=''
  noisy() {
    echo "to stdout"
    echo "to stderr" >&2
  }
  sets_reader() {
    reader=42
  }
  run -0 --separate-stderr wait_for_condition 30 "the reader" noisy
  assert_equal "$stderr$output" ""
  wait_for_condition 30 "the reader" sets_reader
  assert_equal "$reader" 42
}

@test "a command that is none, or seconds that are no number, is a usage error" {
  local usage='usage: wait_for_condition [--alive <pid>] <seconds> <what> [!] <command>...'
  counted_pauses
  # Under ! a command that cannot run would read as one that failed, and the wait would pass.
  run -2 --separate-stderr wait_for_condition 30 "the file to go" ! no-such-command
  assert_equal "$stderr" "wait_for_condition: no-such-command is no function, builtin or program (a [[ ]] or a pipeline goes in a function)
$usage"
  run -2 --separate-stderr wait_for_condition 30 "the file" '[[' -e file ']]'
  assert_equal "$stderr" "wait_for_condition: [[ is no function, builtin or program (a [[ ]] or a pipeline goes in a function)
$usage"
  local seconds
  for seconds in soon 0 0.5 -1 ''; do
    run -2 --separate-stderr wait_for_condition "$seconds" "the file" true
    assert_equal "$stderr" "wait_for_condition: <seconds> is a whole number from 1, got '$seconds'
$usage"
  done
  run -2 --separate-stderr wait_for_condition 30 "the file"
  assert_equal "$stderr" "wait_for_condition: no command to ask
$usage"
  run -2 --separate-stderr wait_for_condition 30 "the file" !
  assert_equal "$stderr" "wait_for_condition: no command to ask
$usage"
  run -2 --separate-stderr wait_for_condition --alive holder 30 "the file" true
  assert_equal "$stderr" "wait_for_condition: --alive takes a process id, got 'holder'
$usage"
  assert_equal "$(pauses)" ""
}
