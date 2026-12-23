# A listener at team-op-approve's place, for the tests of the scripts that refuse to start a
# production session where nothing answers there: `load helpers/approver` after helpers/common.
#
# listen_at_the_approvers_place binds the socket under TEAM_SYSTEM_ROOT and answers nothing, as a
# connection alone is asked for; it ends at end_approvers_listener, or after 60 s. A socket under a
# test's directory is over macOS's path limit, so a test that calls it skips there.
# shellcheck shell=bash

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
