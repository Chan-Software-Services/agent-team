# team-op-approve and its place, under TEAM_SYSTEM_ROOT: `load helpers/approver` after
# helpers/common. A socket under a test's directory is over macOS's path limit, so a test that
# listens there skips on macOS.
#
# approvers_place makes the place, with nothing listening at it.
#
# listen_at_the_approvers_place binds the socket under TEAM_SYSTEM_ROOT and answers nothing, as a
# connection alone is asked for; it ends at end_approvers_listener, or after 60 s.
#
# approver runs the real team-op-approve, whose op is the toolkit tests' stub, driven by the files
# in $OP_STUB_DIR; a test file that calls it ends it in its teardown.
# shellcheck shell=bash

approvers_place() {
  mkdir -p "$TEAM_SYSTEM_ROOT/run"
  mkdir -m 2750 "$TEAM_SYSTEM_ROOT/run/agent-team-op"
}

listen_at_the_approvers_place() {
  local deadline=$((SECONDS + 10))
  mkdir -p "$TEAM_SYSTEM_ROOT/run/agent-team-op"
  python3 -I -c 'import socket, sys, time
server = socket.socket(socket.AF_UNIX)
server.bind(sys.argv[1])
server.listen(8)
print("listening", flush=True)
time.sleep(60)' "$TEAM_SYSTEM_ROOT/run/agent-team-op/approve.sock" >"$BATS_TEST_TMPDIR/listening" 3>&- &
  approvers_listener=$!
  until [[ -s $BATS_TEST_TMPDIR/listening ]]; do
    ((SECONDS < deadline)) || return 1
    pause 0.05
  done
}

end_approvers_listener() {
  kill "${approvers_listener:?}"
}

# team-op-approve refuses to start off Linux, so a test that runs it is Linux's.
linux_only() {
  [[ $(uname -s) == Linux ]] || skip "team-op-approve runs on Linux alone"
}

# approver [<expect> <send>]...: team-op-approve on a terminal of its own, in the background, where
# each <send> is typed once the terminal shows its <expect>; returns once op-ask hears it. Its pid
# is left in APPROVER and in the file approver.pid.
approver() {
  local steps=() i=0 ask=$REPO_ROOT/bin/lib/op-ask
  while (($#)); do
    steps+=(--expect "$1" --send "$2")
    shift 2
  done
  # shellcheck disable=SC2016 # the inner bash expands them
  PATH=$REPO_ROOT/tests/toolkits/helpers:$PATH \
    python3 -I "$REPO_ROOT/tests/helpers/terminal.py" "${steps[@]}" -- bash -c '
    echo $$ >"$1"
    exec env -u AGENT_TEAM_ROLE -u TMUX "$2"' approver "$BATS_TEST_TMPDIR/approver.pid" \
    "$REPO_ROOT/bin/team-op-approve" \
    >"$BATS_TEST_TMPDIR/terminal" 2>&1 3>&- &
  APPROVER=$!
  until "$ask" --listening 2>/dev/null; do
    ((++i < 200)) || { echo "team-op-approve did not start" >&2; return 1; }
    pause 0.05
  done
}

# Waits for the approver's end: its exit code is left in $ended, what its terminal showed in $shown.
# shellcheck disable=SC2034 # both are the calling test's to read
approver_ends() {
  ended=0
  wait "$APPROVER" || ended=$?
  APPROVER=
  shown=$(cat "$BATS_TEST_TMPDIR/terminal")
}
