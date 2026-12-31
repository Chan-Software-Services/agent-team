#!/usr/bin/env bats
# The sandbox's door: discord_stub starts tests/helpers/discord-stub and writes the door's token,
# and tests/helpers/door-for-tests starts door-discord serve against it once the test's teamd
# serve answers. The door connects to teamd's stream with its token, calls Discord for nothing
# until a job comes, and ends by itself once idle. The jobs themselves are crates/door-discord's
# tests, against an in-process teamd and a fake Discord.

load helpers/common

setup() {
  sandbox
  discord_stub
}

# The door's log lines, its daily files joined: door_log
door_log() {
  cat "$HOME"/.local/state/agent-team/door-discord/door-discord.log.* 2>/dev/null || true
}

@test "the door connects to teamd's stream with its token and calls Discord for nothing" {
  run --separate-stderr "$REPO_ROOT/tests/helpers/door-for-tests"
  assert_equal "$stderr" ""
  assert_equal "$status" 0
  [[ $(door_log) == *"connected to teamd's stream"* ]]
  [[ $(door_log) != *"cannot connect"* ]]
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  # A second start finds the door running and leaves it be.
  run --separate-stderr "$REPO_ROOT/tests/helpers/door-for-tests"
  assert_equal "$status" 0
  assert_equal "$(door_log | grep -c "connected to teamd's stream")" 1
}

@test "a door that started half its idle time ago or more is stopped and a fresh one started, so none idles out under a command" {
  run --separate-stderr "$REPO_ROOT/tests/helpers/door-for-tests"
  assert_equal "$status" 0
  local old
  old=$(<"$BATS_TEST_TMPDIR/door-discord.pid")
  echo $((EPOCHSECONDS - 30)) >"$BATS_TEST_TMPDIR/door-discord.started"
  run --separate-stderr "$REPO_ROOT/tests/helpers/door-for-tests"
  assert_equal "$status" 0
  run ! kill -0 "$old"
  [[ $(<"$BATS_TEST_TMPDIR/door-discord.pid") != "$old" ]]
  kill -0 "$(<"$BATS_TEST_TMPDIR/door-discord.pid")"
  assert_equal "$(door_log | grep -c "connected to teamd's stream")" 2
}

# True once the second start has reached its flock, or has run to its end without one:
# second_start_waits_or_ended <mark> <pid>
second_start_waits_or_ended() {
  [[ -e $1 ]] || ! kill -0 "$2" 2>/dev/null
}

@test "a start that comes while another has written only its door's pid waits for it, and never stops that door" {
  # The first start is held between the two files it writes about its door, where a second one
  # would take that door for an old one and stop it; DEBUG traps mark where each start is.
  local mark=$BATS_TEST_TMPDIR/mark first second door rc
  cat >"$mark.first.sh" <<'EOF'
trap 'if [[ $BASH_COMMAND == "echo "*started_file* ]]; then
  : >"$MARK.held"
  for ((tick = 0; tick < 600; tick++)); do [[ ! -e $MARK.go ]] || break; sleep 0.05; done
fi' DEBUG
EOF
  cat >"$mark.second.sh" <<'EOF'
trap '[[ $BASH_COMMAND != "flock "* ]] || : >"$MARK.waits"' DEBUG
EOF
  MARK=$mark BASH_ENV=$mark.first.sh "$REPO_ROOT/tests/helpers/door-for-tests" >"$mark.first" 2>&1 3>&- &
  first=$!
  wait_for_condition --alive "$first" 30 "the first start to have written its door's pid" test -e "$mark.held"
  door=$(<"$BATS_TEST_TMPDIR/door-discord.pid")
  MARK=$mark BASH_ENV=$mark.second.sh "$REPO_ROOT/tests/helpers/door-for-tests" >"$mark.second" 2>&1 3>&- &
  second=$!
  wait_for_condition 30 "the second start to wait or end" second_start_waits_or_ended "$mark.waits" "$second"
  : >"$mark.go"
  rc=0
  wait "$first" || rc=$?
  assert_equal "$rc $(<"$mark.first")" "0 "
  wait "$second" || rc=$?
  assert_equal "$rc $(<"$mark.second")" "0 "
  # The first door still serves: it was not stopped, and no other was started.
  kill -0 "$door"
  assert_equal "$(door_log | grep -c "connected to teamd's stream")" 1
}

@test "the door logs neither token" {
  run --separate-stderr "$REPO_ROOT/tests/helpers/door-for-tests"
  assert_equal "$status" 0
  [[ $(door_log) != *"$FAKE_DISCORD_TOKEN"* ]]
  [[ $(door_log) != *"$(<"$HOME/.local/state/agent-team/doors/discord.token")"* ]]
  [[ $(<"$BATS_TEST_TMPDIR/door-discord.out") != *"$FAKE_DISCORD_TOKEN"* ]]
}

@test "the door exits once no job came for its idle time, which files_state and home_files leave out" {
  DOOR_TEST_IDLE_EXIT=1 run --separate-stderr "$REPO_ROOT/tests/helpers/door-for-tests"
  assert_equal "$status" 0
  local pid tick before home
  pid=$(<"$BATS_TEST_TMPDIR/door-discord.pid")
  before=$(files_state) home=$(home_files)
  for ((tick = 0; tick < 100; tick++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.05
  done
  run ! kill -0 "$pid"
  [[ $(door_log) == *"no job came for the idle time, so door-discord exits"* ]]
  # The door logged its exit, as a test's door may under any run a test holds to changing nothing.
  assert_equal "$(files_state)" "$before"
  assert_equal "$(home_files)" "$home"
}

@test "the door refuses to start without its token, saying how to make one" {
  rm "$HOME/.local/state/agent-team/doors/discord.token"
  # The runtime directory teamd service ensure writes into the door's unit; the door needs one to
  # start.
  TEAM_RUNTIME_DIR=$BATS_TEST_TMPDIR/run run --separate-stderr "$DOOR_DISCORD_FOR_TESTS" serve --idle-exit 1
  assert_equal "$status" 1
  [[ $stderr == "door-discord: cannot read the door's token at $HOME/.local/state/agent-team/doors/discord.token: "*"; teamd door token --door discord writes it" ]]
}

@test "the door refuses a Discord base off loopback and plain https" {
  TEAM_RUNTIME_DIR=$BATS_TEST_TMPDIR/run TEAM_DISCORD_API=http://example.invalid/api/v10 run --separate-stderr "$DOOR_DISCORD_FOR_TESTS" serve --idle-exit 1
  assert_equal "$status" 1
  assert_equal "$stderr" "door-discord: TEAM_DISCORD_API is honoured only when it starts with http://127.0.0.1: or https://, not http://example.invalid/api/v10"
}

@test "the stub Discord answers a route from its fixtures and records the call" {
  local real
  real=$(type -ap curl | grep -vF "$BATS_TEST_TMPDIR/stubs/" | head -n 1)
  echo '{"id": "1561000000000000300", "type": 11, "parent_id": "1562486564871995482"}' \
    >"$DISCORD_STUB_DIR/channel-1561000000000000300.json"
  run --separate-stderr "$real" -q -sS --noproxy '*' -H @- "$TEAM_DISCORD_API/channels/1561000000000000300" \
    <<<"Authorization: Bot $FAKE_DISCORD_TOKEN"
  assert_equal "$status" 0
  assert_equal "$(jq -r .parent_id <<<"$output")" 1562486564871995482
  assert_equal "$(<"$DISCORD_STUB_DIR/calls.jsonl")" \
    '{"method":"GET","path":"channels/1561000000000000300","authorized":true}'
  run --separate-stderr "$real" -q -sS --noproxy '*' -o /dev/null -w '%{http_code}' -X POST \
    -H 'Content-Type: application/json' -d '{"content":"hi"}' "$TEAM_DISCORD_API/channels/1562486564871995482/messages"
  assert_equal "$output" 200
  assert_equal "$(tail -n 1 "$DISCORD_STUB_DIR/calls.jsonl")" \
    '{"method":"POST","path":"channels/1562486564871995482/messages","authorized":false,"body":{"content":"hi"}}'
}

@test "discord_stub waits for the stub Discord in a test whose sleep is a stub that fails at once" {
  stub_command sleep
  stub_script sleep <<'EOF'
exit 99
EOF
  # The setup's own sleeps hashed the machine's; the stub is the one PATH finds from here.
  hash -r
  rm "$DISCORD_STUB_DIR/port"
  unset TEAM_DISCORD_API
  discord_stub
  [[ $TEAM_DISCORD_API == "http://127.0.0.1:$(<"$DISCORD_STUB_DIR/port")/api/v10" ]]
  # pause itself waits its whole time past the stub, and says nothing.
  local start
  start=${EPOCHREALTIME//[.,]/}
  run --separate-stderr pause 0.2
  assert_equal "$status" 0
  assert_equal "$stderr" ""
  ((${EPOCHREALTIME//[.,]/} - start >= 200000))
}

@test "the stub Discord lives as long as the shell it is tied to, past any idle time, and exits with it" {
  local dir=$BATS_TEST_TMPDIR/tied owner stub tick
  mkdir -p "$dir"
  sleep 30 &
  owner=$!
  "$REPO_ROOT/tests/helpers/discord-stub" "$dir" --idle-exit 0.2 --while "$owner" </dev/null >/dev/null 2>&1 &
  stub=$!
  for ((tick = 0; tick < 100; tick++)); do [[ ! -s $dir/port ]] || break; sleep 0.05; done
  [[ -s $dir/port ]]
  # No call comes for well past the idle time, and the stub still answers.
  sleep 1
  kill -0 "$stub"
  kill "$owner"
  wait "$owner" 2>/dev/null || true
  for ((tick = 0; tick < 100; tick++)); do kill -0 "$stub" 2>/dev/null || break; sleep 0.05; done
  run ! kill -0 "$stub"
  # discord_stub ties the test's stub to the test's own shell.
  pgrep -u "$(id -u)" -f -- "discord-stub $BATS_TEST_TMPDIR/discord-api --while $BASHPID" >/dev/null
}
