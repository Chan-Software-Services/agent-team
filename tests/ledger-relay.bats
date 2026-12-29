#!/usr/bin/env bats
# The ledger relay of a write-confined session: ledger_append in bin/lib/team.sh spools the one
# relayed kind, walk-message, to AGENT_TEAM_LEDGER_RELAY through bin/lib/ledger-relay.sh and
# refuses every other kind, and bin/hooks/ledger-relay, which Claude Code runs outside the domain,
# appends each spooled event to the ledger as its writer once every check holds. Tested by
# outcome: scripts that log with the real library, the real hook on spools as the scripts and a
# forger would write them, and what the ledger, the spool and the refused file hold after; one
# case logs through a real write domain (skipped below Landlock ABI 3).

load helpers/common

setup() {
  sandbox
  unset AGENT_TEAM_CONFINE_WRITES AGENT_TEAM_LEDGER_RELAY LEDGER_WRITER
  WT=$BATS_TEST_TMPDIR/wt
  RELAY_DIR=$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T7
  SPOOL=$RELAY_DIR/ledger-relay.jsonl REFUSED=$RELAY_DIR/ledger-relay.refused.jsonl
  mkdir -p "$WT" "$RELAY_DIR"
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
  cat >"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"conversation","conversation":"2222"}
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"opened","project":"shop","branch":"feat/x","base":"main","base_sha":"abc1234","worktree":"$WT"}
{"ts":"2026-10-01T10:00:03Z","task":"T7","event":"interview-conversation","conversation":"5555"}
LEDGER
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
  jq -c --arg kind "$1" 'select(.event == $kind) | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The relay's files beside the spool, one name per line.
relay_files() {
  find "$RELAY_DIR" -mindepth 1 -printf '%P\n' | LC_ALL=C sort
}

# A spool line: <writer> and the event built from <task> <kind> <message id>, the id a
# walk-message's message: line <writer> <task> <kind> <id>
line() {
  jq -cn --arg writer "$1" --arg task "$2" --arg kind "$3" --arg id "$4" '{writer: $writer, event: (
    {ts: "2026-10-01T11:00:00Z", task: $task, event: $kind}
    + if $kind == "walk-message" then {message: $id} else {} end)}'
}

# A script named <name> in the test's own bin, which sources the library and logs each event
# given with ledger_append: logger <name>
logger() {
  mkdir -p "$BATS_TEST_TMPDIR/scripts"
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' "source $(printf %q "$REPO_ROOT/bin/lib/team.sh")" \
    'for event; do ledger_append "$event"; done' >"$BATS_TEST_TMPDIR/scripts/$1"
  chmod +x "$BATS_TEST_TMPDIR/scripts/$1"
}

# Run the logger <name> as a write-confined session's script, as confine.py sets it up, logging
# each event given: confined_log <run option>... <name> <event>...
confined_log() {
  local opts=()
  while [[ ${1:-} == -* ]]; do opts+=("$1"); shift; done
  local name=$1
  shift
  AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL run "${opts[@]}" "$BATS_TEST_TMPDIR/scripts/$name" "$@"
}

# Hold an exclusive lock on <file> from a process of its own until release_lock, so nothing the
# test starts inherits it: hold_lock <file>
hold_lock() {
  local tries=0
  flock -x "$1" sh -c 'n=0; until [ -e "$1" ] || [ $((n += 1)) -gt 600 ]; do sleep 0.05; done
    [ -e "$1" ] || { echo "hold_lock: $1 never appeared" >&2; exit 1; }' sh "$BATS_TEST_TMPDIR/release" 3>&- &
  HOLDER=$!
  while flock -n "$1" true && ((++tries < 200)); do sleep 0.05; done
}

release_lock() {
  : >"$BATS_TEST_TMPDIR/release"
  wait "$HOLDER"
}

@test "a walk note in a write-confined session spools its line and leaves the ledger alone; the hook appends it as its writer, at the stop too" {
  logger team-thread
  logger team-ui
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  confined_log -0 --separate-stderr team-thread "$(line x T7 walk-message 901 | jq -c .event)"
  assert_equal "$output$stderr" ""
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  assert_equal "$(jq -c . "$SPOOL")" \
    '{"writer":"team-thread","event":{"ts":"2026-10-01T11:00:00Z","task":"T7","event":"walk-message","message":{"door":"discord","id":"901"}}}'
  local spooled
  spooled=$(jq -c .event "$SPOOL")

  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  # The ledger's new line is the spooled event exactly, its time included, then teamd's chain.
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.v, .writer, .prev)')" "$spooled"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c '[keys_unsorted[-3:], .writer, .v]')" '[["writer","v","prev"],"team-thread",3]'
  assert_equal "$(relay_files)" ""

  confined_log -0 team-ui "$(line x T7 walk-message 902 | jq -c .event)"
  relay -0 Stop
  assert_equal "$(logged walk-message | jq -r .message.id)" "901
902"
  assert_equal "$(relay_files)" ""
  run_bin -0 team-log --check
}

@test "a spool a session left under the name without a user id is relayed, before the new one" {
  local old=$TEAM_SYSTEM_ROOT/tmp/agent-team-T7
  mkdir -m 700 "$old"
  line team-thread T7 walk-message 111 >"$old/ledger-relay.jsonl"
  relay -0
  assert_equal "$(logged walk-message | jq -r .message.id)" 111
  [[ ! -e $old/ledger-relay.jsonl ]]

  line team-thread T7 walk-message 222 >"$old/ledger-relay.jsonl"
  line team-thread T7 walk-message 333 >"$SPOOL"
  relay -0
  assert_equal "$(logged walk-message | jq -r .message.id)" "111
222
333"
  assert_equal "$(find "$old" "$RELAY_DIR" -name 'ledger-relay*.jsonl')" ""

  # A refused line under the old name is said after a Bash call, as one under the new name is.
  line team-thread T8 walk-message 444 >"$old/ledger-relay.jsonl"
  relay -2
  [[ -f $old/ledger-relay.refused.jsonl ]]
}

@test "a write-confined session's ledger_append refuses every other kind, the image lines teamd writes among them, and a writer not the kind's, before it spools" {
  logger team-log
  logger evil
  logger team-thread
  local resumed='{"ts":"2026-10-01T11:00:00Z","task":"T7","event":"resumed"}' image
  image='{"ts":"2026-10-01T11:00:00Z","task":"T7","event":"attachment-posted","conversation_kind":"interview","conversation":"5555","message":"900","file":"one.png"}'
  confined_log -1 team-log "$resumed"
  assert_equal "$output" "team-log: a write-confined session cannot log resumed; only walk-message is relayed"
  confined_log -1 evil "$image"
  assert_equal "$output" "evil: refusing a ledger event: attachment-posted events are written by teamd, not evil"
  confined_log -1 evil "$(line x T7 walk-message 900 | jq -c .event)"
  assert_equal "$output" "evil: refusing a ledger event: walk-message events are written by team-thread or team-ui, not evil"
  confined_log -1 evil 'not json'
  assert_equal "$output" "evil: not a JSON object for the ledger: not json"
  [[ ! -e $SPOOL ]]
  # A session with no spool named logs nothing either.
  AGENT_TEAM_CONFINE_WRITES=1 run -1 "$BATS_TEST_TMPDIR/scripts/team-thread" "$(line x T7 walk-message 900 | jq -c .event)"
  assert_equal "$output" "team-thread: a write-confined session names no relay spool (AGENT_TEAM_LEDGER_RELAY), so it cannot log walk-message"
  assert_equal "$(logged walk-message)$(logged resumed)$(logged attachment-posted)" ""
}

@test "each forged line is refused, kept and said, with exit 2 after a Bash call and 0 at the stop, and the good lines are appended" {
  {
    line team-thread T17 walk-message 901
    line team-log T7 resumed ''
    jq -cn '{writer: "teamd", event: {ts: "2026-10-01T11:00:00Z", task: "T7", event: "attachment-posted", conversation_kind: "interview", conversation: "5555", message: "902", file: "one.png"}}'
    line team-post T7 walk-message 903
    echo 'not json'
    echo '{"writer":"team-thread","event":{"task":"T7"}} {"writer":"team-thread"}'
    line team-ui T7 walk-message 904
    line team-thread T7 walk-message 905
  } >"$SPOOL"
  cp "$SPOOL" "$BATS_TEST_TMPDIR/spooled"
  relay -2 --separate-stderr
  assert_equal "$output" ""
  assert_equal "$stderr" "ledger-relay: refused a relayed event: its task is T17, not this session's T7
ledger-relay: refused a relayed event: resumed is not a relayed kind; only walk-message is
ledger-relay: refused a relayed event: attachment-posted is not a relayed kind; only walk-message is
ledger-relay: refused a relayed event: walk-message events are written by team-thread or team-ui, not team-post
ledger-relay: refused a relayed event: it is not one JSON object with a writer and an event
ledger-relay: refused a relayed event: it is not one JSON object with a writer and an event"
  assert_equal "$(cat "$REFUSED")" "$(head -n 6 "$BATS_TEST_TMPDIR/spooled")"
  assert_equal "$(jq -c 'select(.task == "T7" and (.event | IN("attachment-posted", "walk-message"))) | .message.id' "$TEAM_HOME/ledger.jsonl")" '"904"
"905"'
  assert_equal "$(logged resumed)" ""
  assert_equal "$(relay_files)" "ledger-relay.refused.jsonl"
  run_bin -0 team-log --check

  # At the stop it says the same and ends 0; a refusal is added to the kept ones.
  line team-thread T8 walk-message 906 >"$SPOOL"
  relay -0 --separate-stderr Stop
  assert_equal "$stderr" "ledger-relay: refused a relayed event: its task is T8, not this session's T7"
  assert_equal "$(wc -l <"$REFUSED")" 7
  assert_equal "$(jq -c 'select(.message.id == "906")' "$TEAM_HOME/ledger.jsonl")" ""
}

@test "while a build holds its lock, or another run the spool directories, one run waits a bounded time in all, however many lines and directories it reads" {
  local code=$BATS_TEST_TMPDIR/code old=$TEAM_SYSTEM_ROOT/tmp/agent-team-T7 held held_old held_new began
  mkdir -p "$code/target"
  mkdir -m 700 "$old"
  copy_bin "$code/bin"
  hook() {
    TEAM_RELAY_WAIT=12 AGENT_TEAM_ROLE=planner AGENT_TEAM_TASK=T7 run "$@" --separate-stderr \
      env -u TEAM_TEAMD timeout 100 "$code/bin/hooks/ledger-relay" <<<'{"hook_event_name": "PostToolUse"}'
  }
  line team-thread T7 walk-message m0 >"$old/ledger-relay.jsonl"
  { line team-thread T7 walk-message m1; line team-thread T7 walk-message m2; line team-thread T7 walk-message m3; } >"$SPOOL"
  exec {held}>>"$code/target/teamd-build.lock"
  flock -x "$held"
  began=$SECONDS
  hook -2
  # Four lines in two directories, each of whose asks alone would wait; a second wait of 12 s ends
  # past 22.
  ((SECONDS - began < 22))
  assert_equal "$(grep -c 'refused a relayed event: teamd is stale: target/release/teamd is not built' <<<"$stderr")" 4

  line team-thread T7 walk-message m4 >"$old/ledger-relay.jsonl"
  line team-thread T7 walk-message m5 >"$SPOOL"
  exec {held_old}<"$old" {held_new}<"$RELAY_DIR"
  flock -x "$held_old"
  flock -x "$held_new"
  began=$SECONDS
  hook -0
  ((SECONDS - began < 22))
  # A directory another run holds keeps its spool for that run or the next.
  [[ -e $old/ledger-relay.jsonl && -e $SPOOL ]]
  exec {held}>&- {held_old}>&- {held_new}>&-
}

@test "a line already in the task's events is skipped, so a rerun appends nothing twice" {
  line team-thread T7 walk-message 901 >"$SPOOL"
  relay -0
  line team-thread T7 walk-message 901 >"$SPOOL"
  line team-thread T7 walk-message 902 >>"$SPOOL"
  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  assert_equal "$(logged walk-message | jq -r .message.id)" "901
902"

  # A line logged before version 3 names no writer.
  line team-thread T7 walk-message 903 >"$SPOOL"
  jq -c '.event + {v: 2, prev: "00"}' "$SPOOL" >>"$TEAM_HOME/ledger.jsonl"
  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  assert_equal "$(logged walk-message | jq -r .message.id | grep -c 903)" 1
}

@test "a kill mid-run leaves the taken spool, and the next run appends each event of it once, before the new spool" {
  line team-thread T7 walk-message 901 >"$SPOOL"
  line team-ui T7 walk-message 902 >>"$SPOOL"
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
  assert_equal "$(logged walk-message)" ""

  # A run that appended the first line before it was killed: the line is in the ledger already.
  jq -c .event "$RELAY_DIR"/ledger-relay.[0-9]*.jsonl | head -n 1 >>"$TEAM_HOME/ledger.jsonl"
  line team-thread T7 walk-message 903 >"$SPOOL"
  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  assert_equal "$(logged walk-message | jq -r .message.id)" "901
902
903"
  assert_equal "$(relay_files)" ""
}

@test "two spoolers and the hook at once lose no line and append none twice" {
  logger team-thread
  local writer pids=() i
  for writer in 1 2; do
    (
      for i in {10..29}; do
        AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL "$BATS_TEST_TMPDIR/scripts/team-thread" \
          "$(line team-thread T7 walk-message "$writer$i" | jq -c .event)"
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
  assert_equal "$(logged walk-message | jq -r .message.id | LC_ALL=C sort)" "$(printf '%s\n' 1{10..29} 2{10..29} | LC_ALL=C sort)"
  assert_equal "$(relay_files)" ""
}

@test "a spooler that waited on the lock of a spool the hook took meanwhile writes the new spool, never the taken one" {
  [[ -d /proc/self/fd ]] || skip "this machine has no /proc to see the spooler open the spool"
  logger team-thread
  : >"$SPOOL"
  local pid tries=0
  hold_lock "$SPOOL"
  AGENT_TEAM_CONFINE_WRITES=1 AGENT_TEAM_LEDGER_RELAY=$SPOOL "$BATS_TEST_TMPDIR/scripts/team-thread" \
    "$(line x T7 walk-message 901 | jq -c .event)" 3>&- &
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
  line team-thread T7 walk-message 901 >"$BATS_TEST_TMPDIR/elsewhere"
  ln -s "$BATS_TEST_TMPDIR/elsewhere" "$SPOOL"
  relay -0 --separate-stderr
  assert_equal "$output$stderr" ""
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  rm "$SPOOL"

  # A session of a role that is not write-confined never relays the task's spool, even a forged
  # line, so a refusal is never said to a session that did not spool it; the spool waits for one.
  line team-thread T17 walk-message 902 >"$SPOOL"
  local role
  for role in builder ops coordinator ''; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run_bin -0 --separate-stderr hooks/ledger-relay <<<'{"hook_event_name":"PostToolUse"}'
    assert_equal "$output$stderr" ""
  done
  assert_equal "$(relay_files)" "ledger-relay.jsonl"
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  for role in topic reviewer; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run_bin -2 --separate-stderr hooks/ledger-relay <<<'{"hook_event_name":"PostToolUse"}'
    assert_equal "$stderr" "ledger-relay: refused a relayed event: its task is T17, not this session's T7"
    line team-thread T17 walk-message 902 >"$SPOOL"
  done
  rm "$SPOOL" "$REFUSED"

  logger team-thread
  AGENT_TEAM_ROLE=planner AGENT_TEAM_TASK=T7 run -0 "$BATS_TEST_TMPDIR/scripts/team-thread" "$(line x T7 walk-message 903 | jq -c .event)"
  assert_equal "$(logged walk-message | jq -r .message.id)" "903"
  assert_equal "$(relay_files)" ""
}

@test "ledger_append reads LEDGER_WRITER only in the relay hook itself" {
  local event
  event=$(line x T7 walk-message 901 | jq -c .event)
  logger evil
  LEDGER_WRITER=team-thread run -1 "$BATS_TEST_TMPDIR/scripts/evil" "$event"
  assert_equal "$output" "evil: refusing a ledger event: walk-message events are written by team-thread or team-ui, not evil"
  # A script of the same name elsewhere is not the hook.
  logger ledger-relay
  LEDGER_WRITER=team-thread run -1 "$BATS_TEST_TMPDIR/scripts/ledger-relay" "$event"
  assert_equal "$output" "ledger-relay: refusing a ledger event: walk-message events are written by team-thread or team-ui, not ledger-relay"
  assert_equal "$(logged walk-message)" ""
}

@test "settings/worker.json runs the hook in exec form after each Bash call and at the stop, with 30 seconds" {
  assert_equal "$(jq -c '[.hooks.PostToolUse[] | select(.hooks[].command | endswith("/ledger-relay")) | {matcher, hooks}]' "$REPO_ROOT/settings/worker.json")" \
    '[{"matcher":"Bash","hooks":[{"type":"command","command":"@TEAM_CODE@/bin/hooks/ledger-relay","args":[],"timeout":30}]}]'
  assert_equal "$(jq -c '[.hooks.Stop[] | .hooks[] | select(.command | endswith("/ledger-relay"))]' "$REPO_ROOT/settings/worker.json")" \
    '[{"type":"command","command":"@TEAM_CODE@/bin/hooks/ledger-relay","args":[],"timeout":30}]'
}

@test "a walk note in a real write domain spools its line, and the hook appends it" {
  local confine=$REPO_ROOT/bin/lib/confine.py abi main git sdir server
  abi=$(python3 -I "$confine" --abi)
  ((abi >= 3)) || skip "this machine's Landlock ABI is $abi, and the write domain needs 3"
  rmdir "${RELAY_DIR:?}"
  main=$(make_repo main)
  rm -rf "${WT:?}"
  git -C "${main:?}" worktree add -q "$WT" -b task
  git=$(realpath "$main/.git")
  sdir=$HOME/.config/agent-team/confine/T7/topic.test
  server=$BATS_TEST_TMPDIR/server.js
  echo 'console.log(1);' >"$server"
  run -0 "$REPO_ROOT/bin/lib/confine-session" write --dir "$sdir" --task T7 --worktree "$WT" --git-dir "$git" \
    --team-home "$TEAM_HOME" --home "$HOME" --session-tmp "$RELAY_DIR" --role topic --axi-session T7-topic \
    --ui "$TEAM_HOME/tasks/T7/ui" --chrome-mcp "$server"
  logger team-thread
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  AGENT_TEAM_ROLE=topic AGENT_TEAM_TASK=T7 run --separate-stderr env -C "$WT" "$sdir/bash" \
    "$(printf '%q ' "$BATS_TEST_TMPDIR/scripts/team-thread" "$(line x T7 walk-message 901 | jq -c .event)")"
  assert_equal "$status: $output: $stderr" "0: : "
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/before"
  assert_equal "$(jq -r '.writer + " " + .event.event' "$SPOOL")" "team-thread walk-message"

  relay -0
  assert_equal "$(logged walk-message | jq -r .message.id)" "901"
}
