#!/usr/bin/env bats
# The ledger relay of a write-confined session: ledger_append in bin/lib/team.sh spools the three
# relayed kinds (attachment-posted, attachment-retracted, walk-message) to AGENT_TEAM_LEDGER_RELAY through
# bin/lib/ledger-relay.sh and refuses every other kind, and bin/hooks/ledger-relay, which Claude
# Code runs outside the domain, appends each spooled event to the ledger as its writer once every
# check holds. Tested by outcome: the real team-post against a stub Discord, the real hook on
# spools as the scripts and a forger would write them, and what the ledger, the spool and the
# refused file hold after; one case runs team-post through a real write domain (skipped below
# Landlock ABI 3).

load helpers/common

setup() {
  sandbox
  unset AGENT_TEAM_CONFINE_WRITES AGENT_TEAM_LEDGER_RELAY LEDGER_WRITER
  WT=$BATS_TEST_TMPDIR/wt IMAGES=$BATS_TEST_TMPDIR/wt/.scratch/task
  RELAY_DIR=$TEAM_SYSTEM_ROOT/tmp/agent-team-T7
  SPOOL=$RELAY_DIR/ledger-relay.jsonl REFUSED=$RELAY_DIR/ledger-relay.refused.jsonl
  mkdir -p "$IMAGES" "$RELAY_DIR"
  chmod 700 "$RELAY_DIR"
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[shop]
repo = "owner/shop"
path = "projects/shop"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[shop.pool]
provider = "treehouse"
lease = "scripts/th-lease.sh"
return = "scripts/th-return.sh"
slots = ["wt"]
TOML
  # The content scan every post runs needs its values files, empty here.
  scan_values_empty
  cat >"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"conversation","conversation":"2222"}
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"opened","project":"shop","branch":"feat/x","base":"main","base_sha":"abc1234","worktree":"$WT"}
{"ts":"2026-10-01T10:00:03Z","task":"T7","event":"interview-conversation","conversation":"5555"}
LEDGER
  echo "Tile 1 is the bar as it is, tile 2 the new one." >"$IMAGES/q.md"
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"$IMAGES/one.png"
  # The stub Discord answers each post with a new message id (1564000000000000001 for the first),
  # users/@me as the bot, a read of a message as the bot's own with an image, a delete with nothing.
  stub_script curl <<'EOF'
cat >/dev/null
url=${*: -1}
case $url in
  */users/@me) echo '{"id":"4242"}' ;;
  */messages/*) [[ " $* " == *" DELETE "* ]] || printf '{"id":"%s","author":{"id":"4242"},"attachments":[{"id":"1"}]}\n' "${url##*/}" ;;
  *) printf '{"id":"%d","channel_id":"5555"}\n' "$((1564000000000000000 + $(wc -l <"$STUB_CALLS/curl.log")))" ;;
esac
EOF
}

# Run <command...> as T7's planner in a write-confined session, as confine.py sets it up:
# confined <run_bin arguments>...
confined() {
  AGENT_TEAM_ROLE=planner AGENT_TEAM_TASK=T7 AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL run_bin "$@"
}

# Run the hook as Claude Code runs it in a session of T7 after a Bash call, or at <event> when
# given: relay [<run_bin option>...] [<event>]
relay() {
  local opts=() event=PostToolUse
  while [[ ${1:-} == -* ]]; do opts+=("$1"); shift; done
  [[ -z ${1:-} ]] || event=$1
  AGENT_TEAM_ROLE=planner AGENT_TEAM_TASK=T7 run_bin "${opts[@]}" hooks/ledger-relay \
    <<<"$(jq -cn --arg event "$event" '{hook_event_name: $event, session_id: "s1", tool_name: "Bash"}')"
}

# The ledger's lines of <kind>, with no ts and no chain, one per line: logged <kind>
logged() {
  jq -c --arg kind "$1" 'select(.event == $kind) | del(.ts, .v, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The relay's files beside the spool, one name per line.
relay_files() {
  find "$RELAY_DIR" -mindepth 1 -printf '%P\n' | LC_ALL=C sort
}

# A spool line: <writer> and the event built from <task> <kind> <message id>, an image's in the
# Discord thread <channel>, T7's interview thread by default: line <writer> <task> <kind> <id> [<channel>]
line() {
  jq -cn --arg writer "$1" --arg task "$2" --arg kind "$3" --arg id "$4" --arg channel "${5:-5555}" '{writer: $writer, event: (
    {ts: "2026-10-01T11:00:00Z", task: $task, event: $kind}
    + if $kind == "attachment-posted" then {conversation_kind: "interview", conversation: $channel, message: $id, file: "one.png"}
      elif $kind == "attachment-retracted" then {conversation_kind: "interview", conversation: $channel, message: $id}
      elif $kind == "walk-message" then {message: $id}
      else {} end)}'
}

# A script named <name> in the test's own bin, which sources the library and logs each event
# given with ledger_append: logger <name>
logger() {
  mkdir -p "$BATS_TEST_TMPDIR/scripts"
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' "source $(printf %q "$REPO_ROOT/bin/lib/team.sh")" \
    'for event; do ledger_append "$event"; done' >"$BATS_TEST_TMPDIR/scripts/$1"
  chmod +x "$BATS_TEST_TMPDIR/scripts/$1"
}

# Hold an exclusive lock on <file> from a process of its own until release_lock, so nothing the
# test starts inherits it: hold_lock <file>
hold_lock() {
  local tries=0
  flock -x "$1" sh -c 'until [ -e "$1" ]; do sleep 0.05; done' sh "$BATS_TEST_TMPDIR/release" 3>&- &
  HOLDER=$!
  while flock -n "$1" true && ((++tries < 200)); do sleep 0.05; done
}

release_lock() {
  : >"$BATS_TEST_TMPDIR/release"
  wait "$HOLDER"
}

@test "team-post --attach in a write-confined session spools its line and leaves the ledger alone; the hook appends it as team-post, and --retract then finds it" {
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  confined -0 --separate-stderr team-post T7 --thread interview --file "$IMAGES/q.md" --attach "$IMAGES/one.png"
  assert_equal "$output" "1564000000000000001"
  assert_equal "$stderr" ""
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  assert_equal "$(jq -c '.event |= del(.ts)' "$SPOOL")" \
    '{"writer":"team-post","event":{"task":"T7","event":"attachment-posted","conversation_kind":"interview","conversation":{"door":"discord","id":"5555"},"message":{"door":"discord","id":"1564000000000000001"},"file":"one.png"}}'
  local spooled
  spooled=$(jq -c .event "$SPOOL")

  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  # The ledger's new line is the spooled event exactly, its time included, then teamd's chain.
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.v, .prev)')" "$spooled"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '[keys_unsorted[-2:], .v]')" '[["v","prev"],2]'
  assert_equal "$(logged attachment-posted | wc -l)" 1
  assert_equal "$(relay_files)" ""
  run_bin -0 team-log --check

  confined -0 team-post T7 --thread interview --retract 1564000000000000001
  assert_equal "$output" "retracted 1564000000000000001"
  assert_equal "$(logged attachment-retracted)" ""
  relay -0 Stop
  assert_equal "$(logged attachment-retracted)" \
    '{"task":"T7","event":"attachment-retracted","conversation_kind":"interview","conversation":{"door":"discord","id":"5555"},"message":{"door":"discord","id":"1564000000000000001"}}'
  confined -1 team-post T7 --thread interview --retract 1564000000000000001
  assert_equal "$output" "team-post: message 1564000000000000001 of T7 is already retracted"
  run_bin -0 team-log --check
}

@test "a write-confined session's ledger_append refuses every other kind, and a writer not the kind's, before it spools" {
  logger team-log
  logger evil
  local resumed='{"ts":"2026-10-01T11:00:00Z","task":"T7","event":"resumed"}'
  AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL run -1 "$BATS_TEST_TMPDIR/scripts/team-log" "$resumed"
  assert_equal "$output" "team-log: a write-confined session cannot log resumed; only attachment-posted, attachment-retracted and walk-message are relayed"
  AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL run -1 "$BATS_TEST_TMPDIR/scripts/evil" "$(line x T7 attachment-posted 900 | jq -c .event)"
  assert_equal "$output" "evil: refusing a ledger event: attachment-posted events are written by team-post, not evil"
  AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL run -1 "$BATS_TEST_TMPDIR/scripts/evil" 'not json'
  assert_equal "$output" "evil: not a JSON object for the ledger: not json"
  [[ ! -e $SPOOL ]]
  # A session with no spool named logs nothing either.
  logger team-post
  AGENT_TEAM_CONFINE_WRITES=1 run -1 "$BATS_TEST_TMPDIR/scripts/team-post" "$(line x T7 attachment-posted 900 | jq -c .event)"
  assert_equal "$output" "team-post: a write-confined session names no relay spool (AGENT_TEAM_LEDGER_RELAY), so it cannot log attachment-posted"
  assert_equal "$(logged attachment-posted)$(logged resumed)" ""
}

@test "each forged line is refused, kept and said, with exit 2 after a Bash call and 0 at the stop, and the good lines are appended" {
  {
    line team-post T17 attachment-posted 901
    line team-log T7 resumed ''
    line team-ui T7 attachment-posted 902
    line team-post T7 walk-message 903
    echo 'not json'
    echo '{"writer":"team-post","event":{"task":"T7"}} {"writer":"team-post"}'
    line team-post T7 attachment-posted 907 2222
    line team-post T7 attachment-retracted 908 9999
    line team-post T7 attachment-posted 904
    line team-thread T7 walk-message 905
  } >"$SPOOL"
  cp "$SPOOL" "$BATS_TEST_TMPDIR/spooled"
  relay -2 --separate-stderr
  assert_equal "$output" ""
  assert_equal "$stderr" "ledger-relay: refused a relayed event: its task is T17, not this session's T7
ledger-relay: refused a relayed event: resumed is not a relayed kind; only attachment-posted, attachment-retracted and walk-message are
ledger-relay: refused a relayed event: attachment-posted events are written by team-post, not team-ui
ledger-relay: refused a relayed event: walk-message events are written by team-thread or team-ui, not team-post
ledger-relay: refused a relayed event: it is not one JSON object with a writer and an event
ledger-relay: refused a relayed event: it is not one JSON object with a writer and an event
ledger-relay: refused a relayed event: its Discord thread is 2222, not T7's interview thread 5555
ledger-relay: refused a relayed event: its Discord thread is 9999, not T7's interview thread 5555"
  assert_equal "$(cat "$REFUSED")" "$(head -n 8 "$BATS_TEST_TMPDIR/spooled")"
  assert_equal "$(jq -c 'select(.task == "T7" and (.event | IN("attachment-posted", "walk-message"))) | .message.id' "$TEAM_HOME/ledger.jsonl")" '"904"
"905"'
  assert_equal "$(logged resumed)" ""
  assert_equal "$(relay_files)" "ledger-relay.refused.jsonl"
  run_bin -0 team-log --check

  # At the stop it says the same and ends 0; a refusal is added to the kept ones.
  line team-post T8 attachment-posted 906 >"$SPOOL"
  relay -0 --separate-stderr Stop
  assert_equal "$stderr" "ledger-relay: refused a relayed event: its task is T8, not this session's T7"
  assert_equal "$(wc -l <"$REFUSED")" 9
  assert_equal "$(jq -c 'select(.message.id == "906")' "$TEAM_HOME/ledger.jsonl")" ""
}

@test "an image line of any of the task's interview threads is appended, an earlier one's included, and one of no thread of the task's refused" {
  # A reseeded interview opens a new thread; a retract goes to the thread that holds the post.
  echo '{"ts":"2026-10-01T10:30:00Z","task":"T7","event":"interview-conversation","conversation":"6666"}' >>"$TEAM_HOME/ledger.jsonl"
  {
    line team-post T7 attachment-retracted 901 5555
    line team-post T7 attachment-posted 902 5555
    line team-post T7 attachment-posted 903 6666
    line team-post T7 attachment-posted 904 9999
    line team-post T7 attachment-posted 905 2222
  } >"$SPOOL"
  relay -2 --separate-stderr
  assert_equal "$stderr" "ledger-relay: refused a relayed event: its Discord thread is 9999, not one of T7's interview threads 5555, 6666
ledger-relay: refused a relayed event: its Discord thread is 2222, not one of T7's interview threads 5555, 6666"
  assert_equal "$(jq -r 'select(.task == "T7" and (.event | IN("attachment-posted", "attachment-retracted"))) | "\(.event) \(.conversation.id) \(.message.id)"' \
    "$TEAM_HOME/ledger.jsonl")" "attachment-retracted 5555 901
attachment-posted 5555 902
attachment-posted 6666 903"
  assert_equal "$(jq -r .event.message "$REFUSED")" "904
905"
  run_bin -0 team-log --check
}

@test "a line already in the task's events is skipped, so a rerun appends nothing twice" {
  line team-post T7 attachment-posted 901 >"$SPOOL"
  relay -0
  line team-post T7 attachment-posted 901 >"$SPOOL"
  line team-post T7 attachment-posted 902 >>"$SPOOL"
  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  assert_equal "$(logged attachment-posted | jq -r .message.id)" "901
902"
}

@test "a kill mid-run leaves the taken spool, and the next run appends each event of it once, before the new spool" {
  line team-post T7 attachment-posted 901 >"$SPOOL"
  line team-thread T7 walk-message 902 >>"$SPOOL"
  # The ledger's lock is held, so the hook stops at its first append, where it is killed.
  local pid
  hold_lock "$TEAM_HOME/ledger.jsonl.lock"
  AGENT_TEAM_ROLE=planner AGENT_TEAM_TASK=T7 setsid "$REPO_ROOT/bin/hooks/ledger-relay" \
    <<<'{"hook_event_name":"PostToolUse"}' 3>&- >"$BATS_TEST_TMPDIR/killed.out" 2>&1 &
  pid=$!
  local tries=0
  until [[ -n $(compgen -G "$RELAY_DIR/ledger-relay.[0-9]*.jsonl") ]] || ((++tries > 200)); do sleep 0.05; done
  sleep 0.3
  kill -KILL -- "-$pid"
  wait "$pid" || true
  release_lock
  assert_equal "$(relay_files | sed -E 's/[0-9]+/<pid>/')" "ledger-relay.<pid>.jsonl"
  assert_equal "$(logged attachment-posted)$(logged walk-message)" ""

  # A run that appended the first line before it was killed: the line is in the ledger already.
  jq -c .event "$RELAY_DIR"/ledger-relay.[0-9]*.jsonl | head -n 1 >>"$TEAM_HOME/ledger.jsonl"
  line team-post T7 attachment-posted 903 >"$SPOOL"
  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  assert_equal "$(jq -r 'select(.event | IN("attachment-posted", "walk-message")) | .message.id' "$TEAM_HOME/ledger.jsonl")" "901
902
903"
  assert_equal "$(relay_files)" ""
}

@test "two spoolers and the hook at once lose no line and append none twice" {
  logger team-post
  local writer pids=() i
  for writer in 1 2; do
    (
      for i in {10..29}; do
        AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL "$BATS_TEST_TMPDIR/scripts/team-post" \
          "$(line team-post T7 attachment-posted "$writer$i" | jq -c .event)"
      done
    ) 3>&- &
    pids+=($!)
  done
  (
    while [[ ! -e $BATS_TEST_TMPDIR/spooled ]]; do
      AGENT_TEAM_ROLE=planner AGENT_TEAM_TASK=T7 "$REPO_ROOT/bin/hooks/ledger-relay" <<<'{"hook_event_name":"PostToolUse"}'
    done
  ) 3>&- 2>"$BATS_TEST_TMPDIR/hooks.err" &
  local hooks=$!
  wait "${pids[0]}"
  wait "${pids[1]}"
  : >"$BATS_TEST_TMPDIR/spooled"
  wait "$hooks"
  relay -0
  assert_equal "$(cat "$BATS_TEST_TMPDIR/hooks.err")" ""
  assert_equal "$(logged attachment-posted | jq -r .message.id | LC_ALL=C sort)" "$(printf '%s\n' 1{10..29} 2{10..29} | LC_ALL=C sort)"
  assert_equal "$(relay_files)" ""
}

@test "a spooler that waited on the lock of a spool the hook took meanwhile writes the new spool, never the taken one" {
  [[ -d /proc/self/fd ]] || skip "this machine has no /proc to see the spooler open the spool"
  logger team-post
  : >"$SPOOL"
  local pid tries=0
  hold_lock "$SPOOL"
  AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL "$BATS_TEST_TMPDIR/scripts/team-post" \
    "$(line x T7 attachment-posted 901 | jq -c .event)" 3>&- &
  pid=$!
  until find "/proc/$pid/fd" -lname "$SPOOL" 2>/dev/null | grep -q . || ((++tries > 200)); do sleep 0.05; done
  sleep 0.2
  # As the hook takes it: renamed under the lock, then the lock released.
  mv "$SPOOL" "$RELAY_DIR/ledger-relay.1.jsonl"
  release_lock
  wait "$pid"
  assert_equal "$(jq -r .event.message.id "$SPOOL")" 901
  assert_equal "$(cat "$RELAY_DIR/ledger-relay.1.jsonl")" ""
}

@test "with no spool, a spool that is a link, or a role that is not write-confined, the hook does nothing; an unconfined session's ledger_append writes the ledger as ever" {
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T9 run_bin -0 hooks/ledger-relay <<<'{"hook_event_name":"PostToolUse"}'
  line team-post T7 attachment-posted 901 >"$BATS_TEST_TMPDIR/elsewhere"
  ln -s "$BATS_TEST_TMPDIR/elsewhere" "$SPOOL"
  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  rm "$SPOOL"

  # A session of a role that is not write-confined never relays the task's spool, even a forged
  # line, so a refusal is never said to a session that did not spool it; the spool waits for one.
  line team-post T7 attachment-posted 902 9999 >"$SPOOL"
  local role
  for role in builder ops coordinator ''; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run_bin -0 --separate-stderr hooks/ledger-relay <<<'{"hook_event_name":"PostToolUse"}'
    assert_equal "$output$stderr" ""
  done
  assert_equal "$(relay_files)" "ledger-relay.jsonl"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  for role in topic reviewer; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run_bin -2 --separate-stderr hooks/ledger-relay <<<'{"hook_event_name":"PostToolUse"}'
    assert_equal "$stderr" "ledger-relay: refused a relayed event: its Discord thread is 9999, not T7's interview thread 5555"
    line team-post T7 attachment-posted 902 9999 >"$SPOOL"
  done
  rm "$SPOOL" "$REFUSED"

  AGENT_TEAM_ROLE=planner AGENT_TEAM_TASK=T7 run_bin -0 team-post T7 --thread interview --file "$IMAGES/q.md" --attach "$IMAGES/one.png"
  assert_equal "$(logged attachment-posted | jq -r .message.id)" "1564000000000000001"
  assert_equal "$(relay_files)" ""
}

@test "ledger_append reads LEDGER_WRITER only in the relay hook itself" {
  local event
  event=$(line x T7 attachment-posted 901 | jq -c .event)
  logger team-thread
  LEDGER_WRITER=team-post run -1 "$BATS_TEST_TMPDIR/scripts/team-thread" "$event"
  assert_equal "$output" "team-thread: refusing a ledger event: attachment-posted events are written by team-post, not team-thread"
  # A script of the same name elsewhere is not the hook.
  logger ledger-relay
  LEDGER_WRITER=team-post run -1 "$BATS_TEST_TMPDIR/scripts/ledger-relay" "$event"
  assert_equal "$output" "ledger-relay: refusing a ledger event: attachment-posted events are written by team-post, not ledger-relay"
  assert_equal "$(logged attachment-posted)" ""
}

@test "settings/worker.json runs the hook in exec form after each Bash call and at the stop, with 30 seconds" {
  assert_equal "$(jq -c '[.hooks.PostToolUse[] | select(.hooks[].command | endswith("/ledger-relay")) | {matcher, hooks}]' "$REPO_ROOT/settings/worker.json")" \
    '[{"matcher":"Bash","hooks":[{"type":"command","command":"@TEAM_CODE@/bin/hooks/ledger-relay","args":[],"timeout":30}]}]'
  assert_equal "$(jq -c '[.hooks.Stop[] | .hooks[] | select(.command | endswith("/ledger-relay"))]' "$REPO_ROOT/settings/worker.json")" \
    '[{"type":"command","command":"@TEAM_CODE@/bin/hooks/ledger-relay","args":[],"timeout":30}]'
}

@test "team-post in a real write domain spools its line, and the lease probe teamd writes for it, outside the domain, says nothing" {
  local confine=$REPO_ROOT/bin/lib/confine.py abi main git sdir server
  abi=$(python3 -I "$confine" --abi)
  ((abi >= 3)) || skip "this machine's Landlock ABI is $abi, and the write domain needs 3"
  hold_lease home-pc >/dev/null
  rm -f "$HOME/.local/state/agent-team/probe.json"
  rmdir "${RELAY_DIR:?}"
  main=$(make_repo main)
  rm -rf "${WT:?}"
  git -C "${main:?}" worktree add -q "$WT" -b task
  mkdir -p "$IMAGES"
  echo "Tile 1 is the bar as it is." >"$IMAGES/q.md"
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"$IMAGES/one.png"
  git=$(realpath "$main/.git")
  sdir=$HOME/.config/agent-team/confine/T7/topic.test
  server=$BATS_TEST_TMPDIR/server.js
  echo 'console.log(1);' >"$server"
  run -0 "$REPO_ROOT/bin/lib/confine-session" write --dir "$sdir" --task T7 --worktree "$WT" --git-dir "$git" \
    --team-home "$TEAM_HOME" --home "$HOME" --session-tmp "$RELAY_DIR" --role topic --axi-session T7-topic \
    --ui "$TEAM_HOME/tasks/T7/ui" --chrome-mcp "$server"
  # The stub Discord keeps its calls in the session tmp, the one place it may write.
  mkdir -p "$RELAY_DIR/calls"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  STUB_CALLS=$RELAY_DIR/calls AGENT_TEAM_ROLE=topic AGENT_TEAM_TASK=T7 run --separate-stderr env -C "$WT" "$sdir/bash" \
    "$(printf '%q ' "$REPO_ROOT/bin/team-post" T7 --thread interview --file "$IMAGES/q.md" --attach "$IMAGES/one.png")"
  assert_equal "$status: $output: $stderr" "0: 1564000000000000001: "
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  assert_equal "$(jq -r .reachable "$HOME/.local/state/agent-team/probe.json")" true
  assert_equal "$(jq -r '.writer + " " + .event.event' "$SPOOL")" "team-post attachment-posted"

  relay -0
  assert_equal "$(logged attachment-posted | jq -r .message.id)" "1564000000000000001"
}
