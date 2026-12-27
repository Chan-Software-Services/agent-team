#!/usr/bin/env bats
# team-thread archive: the pass that archives the team's Discord threads whose work is done, under
# bin/lib/threads.sh's rule (the inbox teamd keeps, team inbox --json, names nothing of the thread,
# and its last message is a day old), on a fake Discord (helpers/discord-threads), whose stub
# Discord archives what the door is asked to. Each test that archives says what the inbox holds
# (waiting), since an inbox that cannot be read archives nothing.

load helpers/common
load helpers/discord-threads
load helpers/signals

DAY=86400
# What a dry run prints for the threads of noted_threads, without --all and with it.
RULE_THREADS="would archive 1563000000000000701 T7's thread: T7
would archive 1563000000000002001 T20's thread: T20
would archive 2 threads, keeps 0"
ALL_THREADS="would archive 1563000000000000701 T7's thread: T7
would archive 1563000000000001001 T10's thread: T10
would archive 1563000000000002001 T20's thread: T20
would archive 3 threads, keeps 0"

setup() {
  sandbox
  threads_discord
}

# A ledger line: event <task> <kind> [<field json>]
event() {
  local more=${3:-'{}'}
  jq -cn --arg task "$1" --arg kind "$2" --argjson more "$more" \
    '{ts: "2026-11-01T10:00:00Z", task: $task, event: $kind} + $more' >>"$TEAM_HOME/ledger.jsonl"
}

# Task <task>'s thread <id> (and interview thread <interview> when given), the task closed under the
# rule, its closed naming them, unless <how> is old (a close from before it) or open (no close):
# task_threads <task> <how> <id> [<interview>]
task_threads() {
  event "$1" conversation "{\"conversation\": \"$3\"}"
  [[ -z ${4:-} ]] || event "$1" interview-conversation "{\"conversation\": \"$4\"}"
  case $2 in
    rule) event "$1" closed "$(jq -cn --args '{archive: [], returned: [], kept: [], conversations: $ARGS.positional}' "$3" ${4:+"$4"})" ;;
    old) event "$1" closed '{"archive": [], "returned": [], "kept": []}' ;;
    open) ;;
  esac
}

# The stub Discord's archive calls, one path per line: patches
patches() {
  [[ ! -e $DISCORD_DIR/calls.jsonl ]] || jq -r 'select(.method == "PATCH") | .path' "$DISCORD_DIR/calls.jsonl"
}

# The assistant's topic <id>, closed with team-assistant thread --close: topic_closed <id>
topic_closed() {
  mkdir -p "$TEAM_HOME/assistant"
  jq -cn --arg id "$1" '{ts: "2026-11-01T10:00:00Z", thread: $id, event: "closed", by: "assistant"}' >>"$TEAM_HOME/assistant/topics.jsonl"
}

@test "a pass archives the threads of the closes under the rule and the closed topics the rule allows, and keeps the rest" {
  task_threads T7 rule 1563000000000000701 1563000000000000702
  thread 1563000000000000701 "$COORDINATOR" "T7 · agent-team · Done" $((2 * DAY))
  thread 1563000000000000702 "$INTERVIEW" "T7 · agent-team · Done" -
  # Its last message is two hours old: Daniel has had no day to read the closing post.
  task_threads T8 rule 1563000000000000801
  thread 1563000000000000801 "$COORDINATOR" "T8 · agent-team · Recent" 7200
  # An ask of T9 waits on Daniel, and T12's thread is where an owed reply points.
  task_threads T9 rule 1563000000000000901
  thread 1563000000000000901 "$COORDINATOR" "T9 · agent-team · Asked" $((3 * DAY))
  task_threads T12 rule 1563000000000001201
  thread 1563000000000001201 "$COORDINATOR" "T12 · agent-team · Owed" $((3 * DAY))
  # A close from before the rule, and an open task.
  task_threads T10 old 1563000000000001001
  thread 1563000000000001001 "$COORDINATOR" "T10 · agent-team · Old" $((30 * DAY))
  task_threads T11 open 1563000000000001101
  thread 1563000000000001101 "$COORDINATOR" "T11 · agent-team · Open" $((30 * DAY))
  # Topics: one closed and quiet, one closed with a reply owed to Daniel linking it, one still open.
  topic_closed 1571000000000000001
  thread 1571000000000000001 "$ASSISTANT" "The doctor's slow line" $((2 * DAY))
  topic_closed 1571000000000000002
  thread 1571000000000000002 "$ASSISTANT" "Release" $((2 * DAY))
  thread 1571000000000000003 "$ASSISTANT" "Still talking" $((2 * DAY))
  waiting '[{"number": 3, "item": "request/T9/plan/x", "key": "ask T9 plan x", "rule": "ask", "task": "T9",
    "text": "T9 plan: Approve?", "link": "https://discord.com/channels/1/1563000000000000901/1",
    "line": "- **3** T9 plan: Approve? <https://discord.com/channels/1/1563000000000000901/1> - unblocks 1 (1 task)"}]' \
    '[{"task": "-", "line": "-# Owed you: Assistant: release <https://discord.com/channels/1/1571000000000000002/9>"},
      {"task": "-", "line": "-# Owed you: the merged list <https://discord.com/channels/1/1563000000000001201/5>"}]'

  run_bin -0 --separate-stderr team-thread archive
  assert_equal "$output" "archived 1563000000000000701 T7's thread: T7 · agent-team · Done
archived 1563000000000000702 T7's interview thread: T7 · agent-team · Done
archived 1571000000000000001 the assistant's topic: The doctor's slow line"
  assert_equal "$stderr" ""
  assert_equal "$(archived_threads)" "1563000000000000701
1563000000000000702
1571000000000000001"
  # Nothing archived is listed again, and one read of the active threads serves the whole pass.
  run_bin -0 team-thread archive
  assert_equal "$output" ""
  assert_equal "$(stub_calls curl | jq -r 'select(.[-1] | endswith("/threads/active")) | .[-1]' | sort -u)" \
    "https://discord.com/api/v10/guilds/$GUILD/threads/active"
}

@test "a dry run archives nothing and says what it would archive and what it keeps, and --all adds the closes from before the rule" {
  task_threads T7 rule 1563000000000000701
  thread 1563000000000000701 "$COORDINATOR" "T7 · agent-team · Done" $((2 * DAY))
  task_threads T8 rule 1563000000000000801
  thread 1563000000000000801 "$COORDINATOR" "T8 · agent-team · Recent" 7200
  task_threads T10 old 1563000000000001001 1563000000000001002
  thread 1563000000000001001 "$COORDINATOR" "T10 · agent-team · Old" $((30 * DAY))
  thread 1563000000000001002 "$INTERVIEW" "T10 · agent-team · Old" $((30 * DAY))
  task_threads T11 open 1563000000000001101
  thread 1563000000000001101 "$COORDINATOR" "T11 · agent-team · Open" $((30 * DAY))
  waiting '[{"number": 2, "item": "request/T10/x/2026-11-01T10:00:00Z", "key": "ask T10 x 2026-11-01T10:00:00Z",
    "rule": "ask", "task": "T10", "text": "T10 x: Which?", "line": "- **2** T10 x: Which? - unblocks 1 (1 task)"}]'

  run_bin -0 --separate-stderr team-thread archive --dry-run
  assert_equal "$output" "would archive 1563000000000000701 T7's thread: T7 · agent-team · Done
keeps 1563000000000000801 T8's thread: its last message is 2 h old, under a day
would archive 1 thread, keeps 1"
  run_bin -0 --separate-stderr team-thread archive --all --dry-run
  assert_equal "$output" "would archive 1563000000000000701 T7's thread: T7 · agent-team · Done
keeps 1563000000000000801 T8's thread: its last message is 2 h old, under a day
keeps 1563000000000001001 T10's thread: item 2 of waiting.md waits on Daniel in it
keeps 1563000000000001002 T10's interview thread: item 2 of waiting.md waits on Daniel in it
would archive 1 thread, keeps 3"
  assert_equal "$(archived_threads)" ""
  assert_equal "$(patches)" ""

  waiting '[]'
  run_bin -0 team-thread archive --all
  assert_equal "$output" "archived 1563000000000000701 T7's thread: T7 · agent-team · Done
archived 1563000000000001001 T10's thread: T10 · agent-team · Old
archived 1563000000000001002 T10's interview thread: T10 · agent-team · Old"
  # The open task's thread is never the pass's.
  [[ $(archived_threads) != *1563000000000001101* ]]
}

@test "an archive leaves no temporary file, whether it passes, Discord refuses it or a signal ends the pass" {
  task_threads T7 rule 1563000000000000701 1563000000000000702
  thread 1563000000000000701 "$COORDINATOR" "T7 · agent-team · Done" $((2 * DAY))
  thread 1563000000000000702 "$COORDINATOR" "T7 · agent-team · Done" $((2 * DAY))
  touch "$DISCORD_DIR/refuse-1563000000000000702"
  waiting '[]'
  run_bin -1 team-thread archive
  assert_equal "$(archived_threads)" 1563000000000000701
  assert_equal "$(leftovers)" ""
  # TERM, HUP or INT while the door archives a thread: the pass ends by the signal.
  rm "$DISCORD_DIR/refuse-1563000000000000702"
  {
    echo '#!/usr/bin/env bash'
    echo 'if [[ "$1 $2" == "conversation archive" ]]; then'
    stalled "$BATS_TEST_TMPDIR/archiving"
    echo '  exit 0'
    echo 'fi'
    printf 'exec %q "$@"\n' "$REPO_ROOT/tests/helpers/team-for-tests"
  } >"$BATS_TEST_TMPDIR/team-stalled"
  chmod +x "$BATS_TEST_TMPDIR/team-stalled"
  for sig in TERM:143 HUP:129 INT:130; do
    rm -f "$BATS_TEST_TMPDIR/archiving"
    TEAM_CLI=$BATS_TEST_TMPDIR/team-stalled signalled "${sig%:*}" "$BATS_TEST_TMPDIR/archiving" "$REPO_ROOT/bin/team-thread" archive
    assert_equal "$status:$(leftovers)" "${sig#*:}:"
  done
}

@test "an inbox teamd cannot answer, or whose rules last failed, archives nothing, saying why" {
  task_threads T7 rule 1563000000000000701
  thread 1563000000000000701 "$COORDINATOR" "T7 · agent-team · Done" $((2 * DAY))
  waiting_unread "teamd is not running: no socket at /run/teamd.sock"
  run_bin -1 --separate-stderr team-thread archive
  assert_equal "$stderr" "team-thread: archives no thread: team inbox could not be read, so what waits on Daniel is not known: teamd is not running: no socket at /run/teamd.sock"
  waiting_unread --stale "inbox-rules: no ledger"
  run_bin -1 --separate-stderr team-thread archive
  assert_equal "$stderr" "team-thread: archives no thread: what waits on Daniel may have changed since the list was kept: the derived items are as of 2026-11-15T12:00:00Z: inbox-rules: no ledger"
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(archived_threads)" ""
  # Once the inbox answers, the thread is archived.
  waiting '[]'
  run_bin -0 team-thread archive
  assert_equal "$(archived_threads)" "1563000000000000701"
}

@test "a refused archive fails the pass after the rest, and a 429 is waited out" {
  task_threads T7 rule 1563000000000000701
  thread 1563000000000000701 "$COORDINATOR" "T7 · agent-team · Done" $((2 * DAY))
  task_threads T8 rule 1563000000000000801
  thread 1563000000000000801 "$COORDINATOR" "T8 · agent-team · Done" $((2 * DAY))
  waiting '[]'
  touch "$DISCORD_DIR/refuse-1563000000000000701" "$DISCORD_DIR/limit-1563000000000000801"
  run_bin -1 --separate-stderr team-thread archive
  assert_equal "$output" "archived 1563000000000000801 T8's thread: T8 · agent-team · Done"
  assert_equal "$stderr" "team-thread: could not archive 1563000000000000701 T7's thread: door-discord could not do the archive of conversation 1563000000000000701: Discord refused PATCH channels/1563000000000000701 (403 Forbidden): Missing Permissions"
  assert_equal "$(patches)" "channels/1563000000000000701
channels/1563000000000000801
channels/1563000000000000801"
}

@test "a Discord that cannot be read archives nothing, saying why" {
  task_threads T7 rule 1563000000000000701
  thread 1563000000000000701 "$COORDINATOR" "T7 · agent-team · Done" $((2 * DAY))
  waiting '[]'
  rm "$DISCORD_DIR/channel-$COORDINATOR.json"
  run_bin -1 --separate-stderr team-thread archive
  assert_equal "$stderr" "team-thread: cannot read #coordinator's guild from Discord: curl: (22) The requested URL returned error: 404"
  : >"$HOME/.claude/channels/discord/.env"
  run_bin -1 --separate-stderr team-thread archive
  assert_equal "$stderr" "team-thread: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env"
  assert_equal "$(archived_threads)" ""
}

@test "a fenced machine archives nothing, and a worker session is refused" {
  task_threads T7 rule 1563000000000000701
  thread 1563000000000000701 "$COORDINATOR" "T7 · agent-team · Done" $((2 * DAY))
  local state=$HOME/.local/state/agent-team
  mkdir -p "$state"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$state/fenced"
  run_bin -1 --separate-stderr team-thread archive --dry-run
  assert_equal "$stderr" "team-thread: this machine is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine archives no thread; the coordinator on the holder does."
  assert_equal "$(stub_calls curl)" ""
  rm "$state/fenced"
  worker_refused team-thread "archives no Discord thread" archive
}

@test "archive takes only --all and --dry-run" {
  for args in "archive T7" "archive --now" "archive --all --frob"; do
    # shellcheck disable=SC2086 # each form's words
    run_bin -2 team-thread $args
    assert_contains "$output" "team-thread archive [--all] [--dry-run]"
  done
  assert_equal "$(stub_calls curl)" ""
}

@test "with no thread whose work is done, a pass asks Discord nothing and needs no inbox" {
  task_threads T11 open 1563000000000001101
  thread 1563000000000001101 "$COORDINATOR" "T11 · agent-team · Open" $((30 * DAY))
  run_bin -0 team-thread archive
  assert_equal "$output" ""
  run_bin -0 team-thread archive --all --dry-run
  assert_equal "$output" "would archive 0 threads, keeps 0"
  assert_equal "$(stub_calls curl)" ""
}

# log_ledger_lines: from here on, each jq that runs a program over the ledger's events logs how many
# lines it is given, the lines of its last argument, to $STUB_CALLS/ledger-lines.
log_ledger_lines() {
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  command -v jq >"$STUB_FIXTURES/jq.real"
  stub_command jq
  stub_script jq <<'STUB'
IFS= read -r real <"$STUB_FIXTURES/jq.real"
[[ "$*" != *'| ledger_events | '* ]] || wc -l <"${!#}" >>"$STUB_CALLS/ledger-lines"
exec "$real" "$@"
STUB
}

# Four tasks with a quiet thread each and forty notes: T7 closed under the rule, T10 before it, T11
# open, and T20 closed under the rule with its thread, its interview thread and its closing logged
# under the older kind and field names.
noted_threads() {
  local task
  task_threads T7 rule 1563000000000000701
  task_threads T10 old 1563000000000001001
  task_threads T11 open 1563000000000001101
  event T20 thread '{"discord_thread": "1563000000000002001"}'
  event T20 interview-thread '{"discord_thread": "1563000000000002002"}'
  event T20 closed '{"archive": [], "returned": [], "kept": [], "threads": ["1563000000000002001", "1563000000000002002"]}'
  for task in T7 T10 T11 T20; do
    thread "156300000000000$(printf %02d "${task#T}")01" "$COORDINATOR" "$task" $((2 * DAY))
    jq -cn --arg task "$task" 'range(40) | {ts: "2026-11-01T10:00:00Z", task: $task, event: "note", text: "note \(.)"}' \
      >>"$TEAM_HOME/ledger.jsonl"
  done
  waiting '[]'
}

@test "a pass parses only the ledger's closings and conversations, and names a thread logged under the older names" {
  noted_threads
  log_ledger_lines
  run_bin -0 --separate-stderr team-thread archive --dry-run
  assert_equal "$output" "$RULE_THREADS"
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team-thread archive --all --dry-run
  assert_equal "$output" "$ALL_THREADS"
  assert_equal "$stderr" ""
  # The three closings and the five threads, of 168 lines.
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 168
  assert_equal "$(<"$STUB_CALLS/ledger-lines")" $'8\n8'
}

@test "a pass reads the whole ledger when the filter of its lines fails, says so, and names the same threads" {
  noted_threads
  log_ledger_lines
  fails_on_call stat %s
  local said="team-thread: ledger_read: the filter of the ledger's lines failed: reading all of it"
  run_bin -0 --separate-stderr team-thread archive --dry-run
  assert_equal "$output" "$RULE_THREADS"
  assert_equal "$stderr" "$said"
  run_bin -0 --separate-stderr team-thread archive --all --dry-run
  assert_equal "$output" "$ALL_THREADS"
  assert_equal "$stderr" "$said"
  [[ -s $STUB_CALLS/stat.failed ]]
  assert_equal "$(<"$STUB_CALLS/ledger-lines")" $'168\n168'
}

@test "with no ledger a pass fails with jq's error, archiving nothing" {
  rm -f "$TEAM_HOME/ledger.jsonl"
  topic_closed 1571000000000000001
  thread 1571000000000000001 "$ASSISTANT" "Release" $((2 * DAY))
  waiting '[]'
  run_bin -2 --separate-stderr team-thread archive
  assert_equal "$output" ""
  assert_equal "$stderr" "jq: error: Could not open file $TEAM_HOME/ledger.jsonl: No such file or directory"
  assert_equal "$(archived_threads)" ""
}
