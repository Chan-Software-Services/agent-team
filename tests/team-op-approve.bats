#!/usr/bin/env bats
# bin/team-op-approve, on a pseudo-terminal as in Daniel's own account, with the toolkits' stub op,
# and bin/lib/op-ask, which asks it. The place is the sandbox's, under TEAM_SYSTEM_ROOT.
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own
# shellcheck disable=SC2154 # $ended and $shown are approver_ends's (tests/helpers/approver.bash)

load helpers/common
load helpers/approver

URI=op://agent-team/conventioner-prod-read/uri

setup() {
  sandbox
  APPROVE=$REPO_ROOT/bin/team-op-approve
  ASK=$REPO_ROOT/bin/lib/op-ask
  PLACE=$TEAM_SYSTEM_ROOT/run/agent-team-op
  SOCKET=$PLACE/approve.sock
  approvers_place
  export OP_STUB_DIR=$BATS_TEST_TMPDIR/op
  mkdir -p "$OP_STUB_DIR/values"
  printf %s secret-value >"$OP_STUB_DIR/value"
  PATH=$REPO_ROOT/tests/toolkits/helpers:$PATH
  APPROVER=
  STEPS=()
}

teardown() {
  [[ -z $APPROVER ]] || ! kill "$APPROVER" 2>/dev/null || wait "$APPROVER" || true
}

@test "a copy of team-op-approve by itself prints its --help" {
  mkdir "$BATS_TEST_TMPDIR/alone"
  cp "$APPROVE" "$BATS_TEST_TMPDIR/alone/team-op-approve"
  cd "$BATS_TEST_TMPDIR/alone"

  run -0 ./team-op-approve --help

  assert_contains "$output" "Usage: team-op-approve [--for <minutes>]"
}

@test "a yes reads each reference and hands the asker the values, which the terminal never shows" {
  linux_only
  printf %s project-id >"$OP_STUB_DIR/values/op___agent-team_conventioner-vercel-read_team-id"
  approver "Type yes" $'yes\n' "Answer sent" $'\x03'

  run -0 --separate-stderr "$ASK" prod-read "$URI" op://agent-team/conventioner-vercel-read/team-id

  assert_equal "$output" '["secret-value", "project-id"]'
  assert_equal "$stderr" ""
  approver_ends
  assert_equal "$ended" 130
  assert_contains "$shown" "What asks says it is: prod-read"
  assert_contains "$shown" "  $URI"
  assert_contains "$shown" "  op://agent-team/conventioner-vercel-read/team-id"
  [[ $shown != *secret-value* && $shown != *project-id* ]]
  run -0 cat "$OP_STUB_DIR/calls"
  assert_equal "$output" "whoami stdin=/dev/null
read --no-newline $URI stdin=/dev/null
read --no-newline op://agent-team/conventioner-vercel-read/team-id stdin=/dev/null
signout stdin=/dev/null"
  [[ ! -e $SOCKET ]]
}

# send <out> <request>: a client of its own, in the background, that sends one line and leaves the
# answer line in <out>; returns once the line is sent. Its pid is left in SENT.
send() {
  local i=0
  python3 -I -c 'import socket, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(30)
s.connect(sys.argv[1])
s.sendall(sys.argv[2].encode() + b"\n")
open(sys.argv[3], "w").close()
sys.stdout.write(s.makefile().readline())' "$SOCKET" "$2" "$1.sent" >"$1" 3>&- &
  SENT=$!
  until [[ -e $1.sent ]]; do
    ((++i < 200)) || { echo "the request was not sent" >&2; return 1; }
    pause 0.05
  done
}

# request <name> <reference>: the request line of protocol 1.
request() {
  printf '{"protocol":1,"name":"%s","references":["%s"]}' "$1" "$2"
}

# Waits for the client <pid> to end and leaves the answer in <out> in $got. Called directly, not
# under run, whose subshell is not the client's parent.
answered() {
  wait "$1"
  got=$(cat "$2")
}

# Ends the approver with a TERM.
end_approver() {
  kill "$(cat "$BATS_TEST_TMPDIR/approver.pid")"
  approver_ends
  assert_equal "$ended" 143
}

# The stub op was asked who is signed in and to sign out, and read nothing.
assert_nothing_read() {
  run -0 cat "$OP_STUB_DIR/calls"
  assert_equal "$output" "whoami stdin=/dev/null
signout stdin=/dev/null"
}

@test "a request team-op-approve does not read is refused unasked, and none of it is printed" {
  linux_only
  local ref='a reference is op://agent-team/ and then' name='the name of what asks is not'
  local shape='the request is not one team-op-approve reads' many='a request names 1 to 40'
  local cases=(
    "$(request prod-read op://private/zzmarker/field)" "$ref"
    "$(request prod-read 'op://agent-team/zzmarker\u001b[2J/uri')" "$ref"
    "$(request prod-read 'op://agent-team/zzmarker\nyes/uri')" "$ref"
    "$(request prod-read 'op://agent-team/zzmarker\u202e/uri')" "$ref"
    "$(request prod-read 'op://agent-team/zzmarker/uri?attribute=otp')" "$ref"
    "$(request prod-read op://agent-team/)" "$ref"
    "$(request prod-read "op://agent-team/zzmarker$(printf '%2000s' '')b")" "$ref"
    "$(request prod-read "op://agent-team/zzmarker$(printf 'a%.0s' {1..93})")" "$ref"
    "$(request 'zzmarker\u001b' "$URI")" "$name"
    "$(request Zzmarker "$URI")" "$name"
    "$(request "zzmarker$(printf 'a%.0s' {1..33})" "$URI")" "$name"
    '{"protocol":1,"name":"zzmarker","references":[]}' "$many"
    "{\"protocol\":1,\"name\":\"zzmarker\",\"references\":[$(printf "\"$URI\",%.0s" {1..40})\"$URI\"]}" "$many"
    '{"protocol":1,"name":"zzmarker","references":["'"$URI"'"],"zzmarker":1}' "$shape"
    'zzmarker' "$shape"
    '["zzmarker"]' "$shape"
    '{"protocol":2,"zzmarker":1}' "older than the team's checkout: fetch it again"
    '{"protocol":0,"zzmarker":1}' "the team's checkout is older than this copy"
    "$(request zzmarker "op://agent-team/$(printf 'a%.0s' {1..66000})")" "the request is too long"
  )
  approver
  local i got
  for ((i = 0; i < ${#cases[@]}; i += 2)); do
    rm -f "${BATS_TEST_TMPDIR:?}/answer.sent"
    send "$BATS_TEST_TMPDIR/answer" "${cases[i]}"
    answered "$SENT" "$BATS_TEST_TMPDIR/answer"
    assert_contains "$got" '"refused": "'
    assert_contains "$got" "${cases[i + 1]}"
    [[ $got != *zzmarker* ]]
  done

  end_approver
  assert_contains "$shown" "Refused a request unasked: "
  [[ $shown != *zzmarker* && $shown != *"A request."* && $shown != *$'\e'* ]]
  assert_nothing_read
}

@test "a question's last line says how many references a yes reads, each of up to 100 characters" {
  linux_only
  local longest refs got
  longest=op://agent-team/$(printf 'a%.0s' {1..100})
  refs=$(printf "\"$URI\",%.0s" {1..39})\"$longest\"
  approver "Type yes" $'no\n' "Type yes" $'no\n' "Refused." $'\x03'

  send "$BATS_TEST_TMPDIR/many" "{\"protocol\":1,\"name\":\"many\",\"references\":[$refs]}"
  answered "$SENT" "$BATS_TEST_TMPDIR/many"
  assert_contains "$got" '"refused": "Daniel did not type yes"'
  send "$BATS_TEST_TMPDIR/one" "$(request one "$URI")"
  answered "$SENT" "$BATS_TEST_TMPDIR/one"

  approver_ends
  assert_contains "$shown" " s to read 40 references; anything else refuses: "
  assert_contains "$shown" " s to read 1 reference; anything else refuses: "
  assert_contains "$shown" "  $longest"
}

@test "nothing is printed under an open question" {
  linux_only
  export TEAM_OP_APPROVE_ANSWER_SECONDS=8
  approver

  # An asker that connects first, and sends its request once the next one's question is shown, so
  # that it lapses while that question is open.
  python3 -I -c 'import os, socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
s.settimeout(30)
open(sys.argv[3] + "/connected", "w").close()
end = time.monotonic() + 30
while not os.path.exists(sys.argv[3] + "/shown") and time.monotonic() < end:
    time.sleep(0.05)
s.sendall(sys.argv[2].encode() + b"\n")
sys.stdout.write(s.makefile().readline())' "$SOCKET" "$(request slow "$URI")" "$BATS_TEST_TMPDIR" \
    >"$BATS_TEST_TMPDIR/slow" 3>&- &
  local slow=$! deadline=$((SECONDS + 10)) got
  until [[ -e $BATS_TEST_TMPDIR/connected ]]; do
    ((SECONDS < deadline)) || return 1
    pause 0.05
  done
  send "$BATS_TEST_TMPDIR/second" "$(request second "$URI")"
  local second=$SENT
  # What connects after the second's line is sent is answered once its question is shown. Two of
  # them, so that the first is done with, whatever it prints, by the time the second is answered.
  local i
  for i in 1 2; do
    send "$BATS_TEST_TMPDIR/bad-$i" zzmarker
    answered "$SENT" "$BATS_TEST_TMPDIR/bad-$i"
    assert_contains "$got" 'the request is not one team-op-approve reads'
  done
  touch "$BATS_TEST_TMPDIR/shown"

  answered "$slow" "$BATS_TEST_TMPDIR/slow"
  assert_contains "$got" '"refused": "no yes within 8 s of the request"'
  answered "$second" "$BATS_TEST_TMPDIR/second"
  assert_contains "$got" '"refused": "no yes within 8 s of the request"'
  end_approver
  assert_contains "$shown" "What asks says it is: second"
  [[ $shown != *"Refused a request unasked"* && $shown != *"lapsed before it could be shown"* ]]
  assert_nothing_read
}

@test "a request that comes during a read has its time from when it came" {
  linux_only
  echo 4 >"$OP_STUB_DIR/delay"
  approver "Type yes" $'yes\n' "Type yes" $'no\n' "Refused." $'\x03'

  send "$BATS_TEST_TMPDIR/first" "$(request first "$URI")"
  local first=$SENT deadline=$((SECONDS + 10)) got
  until grep -q '^read ' "$OP_STUB_DIR/calls"; do
    ((SECONDS < deadline)) || return 1
    pause 0.05
  done
  send "$BATS_TEST_TMPDIR/second" "$(request second "$URI")"
  local second=$SENT

  answered "$first" "$BATS_TEST_TMPDIR/first"
  assert_contains "$got" '"results": [{"value": '
  answered "$second" "$BATS_TEST_TMPDIR/second"
  assert_contains "$got" '"refused": "Daniel did not type yes"'
  approver_ends
  # Of the 75 s, what the 4 s read took is gone when it is shown.
  [[ $shown =~ "What asks says it is: second".*"Type yes within "([0-9]+)" s" ]]
  ((BASH_REMATCH[1] <= 73))
}

@test "a request past 32 waiting ones is refused unasked" {
  linux_only
  approver

  run -0 python3 -I -c 'import socket, sys
held = []
for _ in range(33):
    s = socket.socket(socket.AF_UNIX)
    s.connect(sys.argv[1])
    s.settimeout(30)
    held.append(s)
sys.stdout.write(held[-1].makefile().readline())' "$SOCKET"

  assert_contains "$output" '"refused": "too many requests are waiting"'
  end_approver
  [[ $shown != *"A request."* ]]
  assert_nothing_read
}

@test "what was typed before a question was shown does not answer it" {
  linux_only
  approver "Type yes" $'yes\nyes\n' "Type yes" $'no\n' "Refused." $'\x03'
  local approver_pid
  approver_pid=$(cat "$BATS_TEST_TMPDIR/approver.pid")

  # Stopped, so both wait when the first is shown.
  kill -STOP "$approver_pid"
  send "$BATS_TEST_TMPDIR/first" "$(request first "$URI")"
  local first=$SENT
  send "$BATS_TEST_TMPDIR/second" "$(request second "$URI")"
  local second=$SENT
  kill -CONT "$approver_pid"

  answered "$first" "$BATS_TEST_TMPDIR/first"
  assert_contains "$got" '"results": [{"value": '
  answered "$second" "$BATS_TEST_TMPDIR/second"
  assert_contains "$got" '"refused": "Daniel did not type yes"'
  approver_ends
}

@test "a question's time runs from the request's arrival, and after a lapse the next waits for Enter" {
  linux_only
  export TEAM_OP_APPROVE_ANSWER_SECONDS=3
  approver
  local approver_pid
  approver_pid=$(cat "$BATS_TEST_TMPDIR/approver.pid")

  kill -STOP "$approver_pid"
  send "$BATS_TEST_TMPDIR/first" "$(request first "$URI")"
  local first=$SENT
  send "$BATS_TEST_TMPDIR/second" "$(request second "$URI")"
  local second=$SENT
  kill -CONT "$approver_pid"

  answered "$first" "$BATS_TEST_TMPDIR/first"
  assert_contains "$got" '"refused": "no yes within 3 s of the request"'
  # Nothing is typed: the second lapses on its own clock without ever being asked about.
  answered "$second" "$BATS_TEST_TMPDIR/second"
  assert_contains "$got" '"refused": "no yes within 3 s of the request"'
  end_approver
  assert_contains "$shown" "That question lapsed: nothing is read for it."
  assert_contains "$shown" "A request of second lapsed before it could be shown."
  [[ $shown != *"What asks says it is: second"* ]]
  assert_nothing_read
}

@test "a yes typed as a question lapsed answers neither it nor the next" {
  linux_only
  export TEAM_OP_APPROVE_ANSWER_SECONDS=4
  approver "Press Enter to go on" $'yes\n'

  send "$BATS_TEST_TMPDIR/first" "$(request first "$URI")"
  local first=$SENT
  pause 2
  send "$BATS_TEST_TMPDIR/second" "$(request second "$URI")"
  local second=$SENT

  answered "$first" "$BATS_TEST_TMPDIR/first"
  assert_contains "$got" '"refused": "no yes within 4 s of the request"'
  answered "$second" "$BATS_TEST_TMPDIR/second"
  assert_contains "$got" '"refused": "no yes within 4 s of the request"'
  end_approver
  assert_nothing_read
}

@test "a yes typed after an asker went away answers neither it nor the next" {
  linux_only
  approver "Press Enter to go on" $'yes\n' "Type yes" $'no\n' "Refused." $'\x03'
  # An asker that leaves a second after it asked.
  python3 -I -c 'import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
s.sendall(sys.argv[2].encode() + b"\n")
time.sleep(1)' "$SOCKET" "$(request first "$URI")"

  send "$BATS_TEST_TMPDIR/second" "$(request second "$URI")"

  answered "$SENT" "$BATS_TEST_TMPDIR/second"
  assert_contains "$got" '"refused": "Daniel did not type yes"'
  approver_ends
  assert_contains "$shown" "Its asker went away: nothing is read for it."
  assert_nothing_read
}

# on_terminal [<name>=<value>...] <command>...: it on a terminal of its own, outside any session,
# where terminal.py's steps in the array STEPS are typed.
on_terminal() {
  python3 -I "$REPO_ROOT/tests/helpers/terminal.py" "${STEPS[@]}" -- env -u AGENT_TEAM_ROLE -u TMUX "$@"
}

# patched <python>: team-op-approve on a terminal with <python> run before it, for what a test
# cannot make true of this machine.
patched() {
  on_terminal python3 -I -c "import os, runpy, sys
$1
sys.argv = [sys.argv[1]]
runpy.run_path(sys.argv[0], run_name='__main__')" "$APPROVE"
}

# assert_refused <text>: the start run just made was refused with it, before anything was served.
assert_refused() {
  assert_contains "$output" "team-op-approve: "
  assert_contains "$output" "$1"
  [[ $output != *Listening* && ! -S $SOCKET ]]
}

@test "team-op-approve refuses to start without a terminal of its own, outside tmux" {
  linux_only

  run -1 env -u AGENT_TEAM_ROLE -u TMUX "$APPROVE" </dev/null
  assert_refused "it asks on a terminal"
  run -1 on_terminal TMUX=/tmp/tmux-0/default,1,0 "$APPROVE"
  assert_refused "it does not run inside tmux"
}

@test "team-op-approve refuses to start off Linux, in a team session and signed out" {
  linux_only

  run -1 patched "sys.platform = 'darwin'"
  assert_refused "it runs on Linux alone"
  run -1 on_terminal AGENT_TEAM_ROLE=builder "$APPROVE"
  assert_refused "never in a session of the team"
  echo signed-out >"$OP_STUB_DIR/mode"
  run -1 on_terminal "$APPROVE"
  assert_refused "1Password is not signed in here"
  assert_contains "$output" 'run eval $(op signin) first'
}

@test "team-op-approve refuses a place that is missing, a link or another account's" {
  linux_only

  run -1 patched "os.geteuid = lambda: 4242"
  assert_refused "is not this account's"
  rmdir "$PLACE"
  run -1 on_terminal "$APPROVE"
  assert_refused "there is no directory $PLACE"
  assert_contains "$output" "sops/own-user.md"
  ln -s "$BATS_TEST_TMPDIR" "$PLACE"
  run -1 on_terminal "$APPROVE"
  assert_refused "there is no directory $PLACE"
}

@test "team-op-approve that cannot set its socket up says why in one line, and signs out" {
  linux_only

  run -1 patched 'def refused(*args, **kwargs):
    raise PermissionError(1, "Operation not permitted")
os.chmod = refused'

  assert_contains "$output" "team-op-approve: cannot listen at $SOCKET (Operation not permitted)"
  assert_contains "$output" "Signed out of 1Password."
  [[ $output != *Traceback* && ! -e $SOCKET ]]
  assert_nothing_read
}

@test "a TERM that lands as a request is read ends team-op-approve" {
  linux_only
  export TEAM_OP_APPROVE_RUN_SECONDS=20
  patched 'import json, signal
read = json.loads
def loads(*args, **kwargs):
    os.kill(os.getpid(), signal.SIGTERM)
    return read(*args, **kwargs)
json.loads = loads' >"$BATS_TEST_TMPDIR/terminal" 2>&1 3>&- &
  APPROVER=$!
  local deadline=$((SECONDS + 10)) got
  until "$ASK" --listening 2>/dev/null; do
    ((SECONDS < deadline)) || return 1
    pause 0.05
  done

  send "$BATS_TEST_TMPDIR/first" "$(request first "$URI")"

  answered "$SENT" "$BATS_TEST_TMPDIR/first"
  assert_contains "$got" '"refused": "team-op-approve ended"'
  approver_ends
  assert_equal "$ended" 143
}

@test "a Ctrl-C whose exception Python throws away still ends team-op-approve" {
  linux_only
  export TEAM_OP_APPROVE_RUN_SECONDS=20
  STEPS=(--expect "Type yes" --send $'yes\n')
  # Python runs __del__ as op's own function returns, and drops an exception raised in it.
  patched 'import signal, subprocess
delete = subprocess.Popen.__del__
def deleted(self):
    signal.raise_signal(signal.SIGINT)
    delete(self)
subprocess.Popen.__del__ = deleted' >"$BATS_TEST_TMPDIR/terminal" 2>&1 3>&- &
  APPROVER=$!
  local deadline=$((SECONDS + 10)) got
  until "$ASK" --listening 2>/dev/null; do
    ((SECONDS < deadline)) || return 1
    pause 0.05
  done

  send "$BATS_TEST_TMPDIR/first" "$(request first "$URI")"

  answered "$SENT" "$BATS_TEST_TMPDIR/first"
  assert_equal "$got" "{\"protocol\": 1, \"results\": [{\"value\": \"$(printf %s secret-value | base64)\"}]}"
  approver_ends
  assert_contains "$shown" "Ending."
  assert_contains "$shown" "Signed out of 1Password."
  [[ ! -e $SOCKET ]]
  assert_equal "$ended" 130
}

# landing <signal>: Python for patched, which makes `land` a call of C's raise and of nothing else.
# Called by a system call's wrapper as that reads its arguments, it lands the signal just before the
# system call, where no Python runs in between to act on it. It returns 0, which is stdin.
landing() {
  echo "import ctypes, functools, select, signal, termios
land = staticmethod(functools.partial(getattr(ctypes.CDLL(None), 'raise'), signal.$1))"
}

@test "a Ctrl-C, a TERM or a hang-up that lands just before the wait ends team-op-approve" {
  linux_only
  local case
  # With no time limit set, a wait that misses the signal lasts until terminal.py gives up.
  for case in 130:SIGINT 143:SIGTERM 129:SIGHUP; do
    run "-${case%:*}" patched "$(landing "${case#*:}")
class Landing:
    fileno = land
wait = select.select
select.select = lambda r, w, x, left: wait([*r, Landing()], w, x, left)"

    assert_contains "$output" "Ending."
    assert_contains "$output" "Signed out of 1Password."
    [[ ! -e $SOCKET ]]
  done
}

@test "a Ctrl-C that lands just before what was typed is read ends team-op-approve" {
  linux_only
  STEPS=(--expect Listening --send $'\n')

  run -130 patched "$(landing SIGINT)
class Landing:
    __index__ = land
read = os.read
def flushed(fd, size):
    if fd != 0:
        return read(fd, size)
    termios.tcflush(0, termios.TCIFLUSH)  # as the terminal itself does on a Ctrl-C
    return read(Landing(), size)
os.read = flushed"

  assert_contains "$output" "Ending."
  assert_contains "$output" "Signed out of 1Password."
  [[ ! -e $SOCKET ]]
}

@test "a second team-op-approve is refused and leaves the first one listening" {
  linux_only
  approver

  run -1 on_terminal "$APPROVE"

  assert_contains "$output" "another team-op-approve listens at $SOCKET"
  run -0 "$ASK" --listening
  end_approver
  run -0 cat "$OP_STUB_DIR/calls"
  assert_equal "$output" "whoami stdin=/dev/null
whoami stdin=/dev/null
signout stdin=/dev/null"
}

@test "team-op-approve ends at its time limit, signs out and takes its socket away" {
  linux_only

  run -0 on_terminal TEAM_OP_APPROVE_RUN_SECONDS=1 "$APPROVE"

  assert_contains "$output" "Listening at $SOCKET for 30 minutes"
  assert_contains "$output" "The time limit is reached."
  assert_contains "$output" "Signed out of 1Password."
  [[ ! -e $SOCKET ]]
  assert_nothing_read
}

@test "team-op-approve takes 1 to 120 minutes" {
  local minutes
  for minutes in 0 121 x ''; do
    run -2 "$APPROVE" --for "$minutes"
    assert_contains "$output" "usage: team-op-approve"
  done
}

@test "a TERM ends team-op-approve, which refuses who waits, signs out and takes its socket away" {
  linux_only
  approver
  send "$BATS_TEST_TMPDIR/first" "$(request first "$URI")"

  end_approver

  local got
  answered "$SENT" "$BATS_TEST_TMPDIR/first"
  assert_contains "$got" '"refused": "team-op-approve ended"'
  [[ ! -e $SOCKET ]]
  assert_nothing_read
}

@test "team-op-approve ends when its terminal hangs up, signing out" {
  linux_only
  approver
  local approver_pid i=0
  approver_pid=$(cat "$BATS_TEST_TMPDIR/approver.pid")

  kill "$APPROVER"
  wait "$APPROVER" || true
  APPROVER=

  while kill -0 "$approver_pid" 2>/dev/null; do
    ((++i < 200)) || { kill "$approver_pid"; return 1; }
    pause 0.05
  done
  [[ ! -e $SOCKET ]]
  assert_nothing_read
}

@test "a socket nothing listens at is replaced, and the new one is mode 660 in the place's group" {
  linux_only
  local group
  group=$(id -G | tr ' ' '\n' | tail -n 1)
  # No setgid bit, so the group is what team-op-approve gives it.
  chmod g-s "$PLACE"
  chgrp "$group" "$PLACE"
  python3 -I -c 'import socket, sys
socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$SOCKET"
  run -1 "$ASK" --listening
  assert_contains "$output" "nothing answers at $SOCKET"

  approver

  run -0 stat -c '%a %g' "$SOCKET"
  assert_equal "$output" "660 $group"
  end_approver
}

@test "op-ask uses the place only when it is a directory and no link" {
  run -0 "$ASK" --place
  rmdir "$PLACE"
  run -1 "$ASK" --place
  ln -s "$BATS_TEST_TMPDIR" "$PLACE"
  run -1 "$ASK" --place
}

@test "op-ask names the two commands Daniel runs when nothing answers" {
  run -1 "$ASK" --listening

  assert_contains "$output" "nothing answers at $SOCKET"
  assert_contains "$output" 'Daniel runs, in their own account and outside tmux, eval $(op signin)'
  # shellcheck disable=SC2088 # ~ is part of the message as op-ask prints it
  assert_contains "$output" "~/.local/bin/team-op-approve"
}

@test "op-ask --into writes each value into its file, byte for byte, and one that failed is named" {
  linux_only
  local gone=op://agent-team/gone/key other=op://agent-team/blob/blob
  printf 'two lines\nand a byte \377\n\n' >"$OP_STUB_DIR/values/op___agent-team_blob_blob"
  echo "$gone" >"$OP_STUB_DIR/fail-refs"
  local long
  long=op://agent-team/$(printf 'a%.0s' {1..101})
  touch "$BATS_TEST_TMPDIR/one" "$BATS_TEST_TMPDIR/two" "$BATS_TEST_TMPDIR/three" \
    "$BATS_TEST_TMPDIR/four"
  approver "Type yes" $'yes\n' "Answer sent" $'\x03'

  run -0 --separate-stderr "$ASK" --into team-secrets \
    "$URI" "$BATS_TEST_TMPDIR/one" "$gone" "$BATS_TEST_TMPDIR/two" "$other" "$BATS_TEST_TMPDIR/three" \
    "$long" "$BATS_TEST_TMPDIR/four"

  assert_equal "$stderr" ""
  assert_equal "${#lines[@]}" 2
  [[ ${lines[0]} == "$BATS_TEST_TMPDIR/two"$'\t'"op read failed for $gone: "*"authorization prompt"* ]]
  [[ ${lines[1]} == "$BATS_TEST_TMPDIR/four"$'\t'"the approver takes no reference such as $long: "* ]]
  approver_ends
  assert_contains "$shown" 'If the sign-in lapsed, press Ctrl-C, run eval $(op signin) and start this again.'
  assert_contains "$shown" "What asks says it is: team-secrets"
  [[ $shown != *secret-value* && $shown != *"two lines"* ]]
  printf %s secret-value | cmp - "$BATS_TEST_TMPDIR/one"
  cmp "$OP_STUB_DIR/values/op___agent-team_blob_blob" "$BATS_TEST_TMPDIR/three"
  [[ -e $BATS_TEST_TMPDIR/two && ! -s $BATS_TEST_TMPDIR/two ]]
}

@test "op-ask --into writes nothing on a no, and asks nothing for a file that is not there" {
  linux_only
  echo old >"$BATS_TEST_TMPDIR/one"
  approver "Type yes" $'no\n' "Refused" $'\x03'

  run -1 "$ASK" --into team-secrets "$URI" "$BATS_TEST_TMPDIR/one" "$URI" "$BATS_TEST_TMPDIR/absent"
  assert_contains "$output" "cannot write $BATS_TEST_TMPDIR/absent"
  [[ ! -e $BATS_TEST_TMPDIR/absent ]]

  run -1 "$ASK" --into team-secrets "$URI" "$BATS_TEST_TMPDIR/one"
  assert_equal "$output" "op-ask: team-op-approve refused: Daniel did not type yes"
  approver_ends
  assert_equal "$(cat "$BATS_TEST_TMPDIR/one")" old
  assert_nothing_read
}
@test "op-ask --into leaves every file empty when one cannot be written" {
  linux_only
  local other=op://agent-team/blob/blob
  printf 'x%.0s' {1..2000} >"$OP_STUB_DIR/values/op___agent-team_blob_blob"
  touch "$BATS_TEST_TMPDIR/one" "$BATS_TEST_TMPDIR/two"
  approver "Type yes" $'yes\n' "Answer sent" $'\x03'

  # A limit of 1024 bytes on what a file may hold, which the second value exceeds.
  run -1 bash -c 'ulimit -f 1; exec "$@"' limited \
    "$ASK" --into team-secrets "$URI" "$BATS_TEST_TMPDIR/one" "$other" "$BATS_TEST_TMPDIR/two"

  assert_contains "$output" "op-ask: cannot write $BATS_TEST_TMPDIR/two"
  [[ ! -s $BATS_TEST_TMPDIR/one && ! -s $BATS_TEST_TMPDIR/two ]]
}

@test "op-ask --into asks for more than 40 references in requests of 40, writing after the last" {
  linux_only
  local i pairs=()
  for ((i = 0; i < 41; i++)); do
    touch "$BATS_TEST_TMPDIR/value-$i"
    pairs+=("$URI" "$BATS_TEST_TMPDIR/value-$i")
  done

  approver "Type yes" $'yes\n' "Type yes" $'no\n' "Refused" $'\x03'
  run -1 "$ASK" --into team-secrets "${pairs[@]}"
  assert_equal "$output" "op-ask: team-op-approve refused: Daniel did not type yes"
  approver_ends
  assert_equal "$(find "$BATS_TEST_TMPDIR" -name 'value-*' ! -empty)" ""

  approver "Type yes" $'yes\n' "Type yes" $'yes\n' "Answer sent" $'\x03'
  run -0 "$ASK" --into team-secrets "${pairs[@]}"
  assert_equal "$output" ""
  assert_equal "$(cat "$BATS_TEST_TMPDIR/value-0" "$BATS_TEST_TMPDIR/value-40")" secret-valuesecret-value
}
