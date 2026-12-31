#!/usr/bin/env bats
# team-assistant: the hand-offs between the assistant and the coordinator, each a file in the team
# home's assistant/handoffs/ and a line of assistant/handoffs.jsonl, logged on the task it names,
# committed and pushed; Daniel's word held to their own unedited message in #assistant or a thread
# under it, read from Discord; and the assistant's topic threads under #assistant.

load helpers/common

ASSISTANT=1570965039278596199
COORDINATOR=1562486564871995482
THREAD=1571000000000000001
OTHER_THREAD=1571000000000000002
DANIEL=1571000000000000100

setup() {
  sandbox
  export TEAM_ASSISTANT_CHANNEL=$ASSISTANT
  cp "$REPO_ROOT/tests/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"x","branch":"feat/T7-x","base":"dev","base_sha":"0123456","worktree":"/w/7"}
LEDGER
  origin=$(make_team_home home-pc)
  discord_stub
  stub_channels
  channel "$THREAD" "$ASSISTANT"
  channel "$OTHER_THREAD" 1562000000000000999
  message "$THREAD" "$DANIEL" 757 $'Open a task for the doctor\'s slow line.\n  Queue it.  '
  body=$BATS_TEST_TMPDIR/body.md
  printf 'Project: agent-team\nWhen: queue\nModel: opus\n\nThe doctor takes 40 s on its docker line.\n' >"$body"
}

# The bot token's reads of a channel, which team-assistant still makes to hold a thread to
# #assistant or a topic (assistant_place and topic_place in bin/lib/team.sh): GET channels/<c>
# answers the stub Discord's (discord_stub) channel-<c>.json, the file the door reads too, and
# anything else fails as curl -f does on a 404, the token on stdin kept in $DISCORD_STUB_DIR/stdin.
# Daniel's messages are read through team word read and the door, never by curl.
stub_channels() {
  stub_script curl <<'EOF'
cat >>"$DISCORD_STUB_DIR/stdin"
url=${*: -1}
if [[ $url =~ ^https://discord\.com/api/v10/channels/([0-9]+)$ && -f $DISCORD_STUB_DIR/channel-${BASH_REMATCH[1]}.json ]]; then
  cat "$DISCORD_STUB_DIR/channel-${BASH_REMATCH[1]}.json"
else
  echo "curl: (22) The requested URL returned error: 404" >&2
  exit 22
fi
EOF
}

# Thread <id> under channel <parent> on the stub Discord: channel <id> <parent>
channel() {
  jq -n --arg id "$1" --arg p "$2" '{id: $id, type: 11, parent_id: $p}' >"$DISCORD_STUB_DIR/channel-$1.json"
}

# The stub Discord's file of message <id> in channel <channel>: message_file <channel> <id>
message_file() {
  echo "$DISCORD_STUB_DIR/message-$1-$2.json"
}

# Message <id> in channel <channel> by author <author id>, saying <content>, on the stub Discord:
# message <channel> <id> <author> <content>
message() {
  jq -n --arg c "$1" --arg id "$2" --arg a "$3" --arg text "$4" \
    '{id: $id, channel_id: $c, content: $text, author: {id: $a, username: "daniel"}, edited_timestamp: null}' \
    >"$(message_file "$1" "$2")"
}

# The ledger's events after the setup's, without their ts.
logged() {
  tail -n +2 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)'
}

# The hand-off log's lines, without their ts.
handoffs() {
  jq -c 'del(.ts)' "$TEAM_HOME/assistant/handoffs.jsonl"
}

# Hand-off file <n>, its sent time and its answer's time written as <ts>.
handoff_file() {
  sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z/<ts>/' "$TEAM_HOME/assistant/handoffs/H$1.md"
}

# The commits on origin's dev since the team home's start, newest first, as subject and files.
pushed() {
  git -C "${origin:?}" log --format='%s' --name-only dev -- | sed '/^$/d' | sed '/^chore: start the team home$/,$d'
}

# The team home's state: its tree, its index and its commits, for a refusal that writes nothing.
records_state() {
  { git -C "${TEAM_HOME:?}" status --porcelain --untracked-files=all; git -C "${TEAM_HOME:?}" rev-parse HEAD
    cat "$TEAM_HOME/ledger.jsonl"; } | sha256sum
}

# A consult the consultant's stop hook records (team hook consult-record), the packet of a choose
# consult with no task and a verdict that ranks A first: recorded_consult prints its ref.
recorded_consult() {
  local transcript=$BATS_TEST_TMPDIR/agent.jsonl packet verdict
  packet=$'Mode: choose\nQuestion: Which store holds the records?\nOptions:\nA. The team home\nB. The code checkout\n\nEvidence:\nE1. "records live in the team home" - CLAUDE.md\n'
  verdict=$'```verdict\nranking: A, B\nmargin: clear\nreason: the first is simpler\nweakest: one quote\n```\n'
  jq -nc --arg packet "$packet" '{type: "user", message: {role: "user", content: $packet}}' >"$transcript"
  jq -nc '{type: "assistant", message: {role: "assistant", model: "claude-opus-5-5", content: [{type: "text", text: "Done."}]}}' >>"$transcript"
  jq -nc --arg t "$transcript" --arg v "$verdict" '{session_id: "0a1b2c3d-4e5f-6789-abcd-ef0123456789", hook_event_name: "SubagentStop",
    agent_id: "a1b2c3", agent_type: "consultant", agent_transcript_path: $t, last_assistant_message: $v}' |
    AGENT_TEAM_ROLE=coordinator TEAM_HOME=$TEAM_HOME "$TEAM_CLI" hook consult-record
  TEAM_HOME=$TEAM_HOME "$TEAM_CLI" consult list --json | jq -r '.[0].reference'
}

@test "the assistant's note is a file and a log line, committed and pushed, printing its id and path" {
  printf 'The doctor line is slow.\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr team-assistant send note --file "$body"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  assert_equal "$stderr" ""
  assert_equal "$(handoff_file 1)" "---
id: H1
kind: note
from: assistant
to: coordinator
sent: <ts>
---

The doctor line is slow."
  assert_equal "$(handoffs)" '{"id":"H1","event":"sent","kind":"note","from":"assistant","to":"coordinator"}'
  assert_equal "$(logged)" ""
  assert_equal "$(pushed)" "chore: handoff H1 note
assistant/handoffs.jsonl
assistant/handoffs/H1.md"
  assert_equal "$(stub_calls curl)" ""
  # The next hand-off takes the next number, the coordinator's to the assistant.
  printf 'Walk Daniel through the 1Password restore.\n' >"$body"
  run_bin -0 team-assistant send walkthrough --file "$body"
  assert_equal "$output" "H2 assistant/handoffs/H2.md"
  assert_equal "$(handoffs | tail -n 1)" '{"id":"H2","event":"sent","kind":"walkthrough","from":"coordinator","to":"assistant"}'
  assert_equal "$(head -n 5 "$TEAM_HOME/assistant/handoffs/H2.md" | tail -n 2)" "from: coordinator
to: assistant"
}

@test "a task hand-off holds Daniel's message read from a thread under #assistant, and one naming a task is logged on it" {
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  assert_equal "$(handoff_file 1)" "---
id: H1
kind: task
from: assistant
to: coordinator
sent: <ts>
daniel_message: $DANIEL
daniel_channel: $THREAD
---

Project: agent-team
When: queue
Model: opus

The doctor takes 40 s on its docker line."
  assert_equal "$(handoffs)" "{\"id\":\"H1\",\"event\":\"sent\",\"kind\":\"task\",\"from\":\"assistant\",\"to\":\"coordinator\",\"daniel_message\":\"$DANIEL\",\"daniel_channel\":\"$THREAD\"}"
  # The thread is read to be under #assistant, the token on stdin, then Daniel's message from it
  # through the door.
  assert_equal "$(stub_calls curl | jq -r '.[-1]')" "https://discord.com/api/v10/channels/$THREAD"
  [[ $(cat "$DISCORD_STUB_DIR/stdin") == "Authorization: Bot $FAKE_DISCORD_TOKEN"* ]]
  assert_equal "$(message_reads)" "$THREAD $DANIEL"
  # The thread is known to be the assistant's, for its Discord guard.
  assert_equal "$(cat "$HOME/.local/state/agent-team/assistant-threads")" "$THREAD"
  # A decision in #assistant itself, naming a task, is logged on that task and pushed with it.
  message "$ASSISTANT" 1571000000000000101 757 "Hold T7 until Monday."
  printf 'Daniel holds T7.\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant send decision --file "$body" --task T7 \
    --daniel 1571000000000000101 --channel "$ASSISTANT"
  assert_equal "$output" "H2 assistant/handoffs/H2.md"
  assert_equal "$(sed -n 7p "$TEAM_HOME/assistant/handoffs/H2.md")" "task: T7"
  assert_equal "$(logged)" '{"task":"T7","event":"handoff","id":"H2","kind":"decision","from":"assistant","state":"sent"}'
  assert_equal "$(pushed | head -n 4)" "chore: handoff H2 decision
assistant/handoffs.jsonl
assistant/handoffs/H2.md
ledger.jsonl"
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "hand-offs are numbered from the log, one more than its highest" {
  mkdir -p "$TEAM_HOME/assistant"
  printf '%s\n' '{"ts":"2026-11-14T10:00:00Z","id":"H9","event":"sent","kind":"note","from":"assistant","to":"coordinator"}' \
    '{"ts":"2026-11-14T10:00:01Z","id":"H12","event":"sent","kind":"note","from":"coordinator","to":"assistant"}' \
    '{"ts":"2026-11-14T10:00:02Z","id":"H12","event":"answered","by":"assistant"}' >"$TEAM_HOME/assistant/handoffs.jsonl"
  run_bin -0 team-assistant send spike --file "$body"
  assert_equal "$output" "H13 assistant/handoffs/H13.md"
}

@test "a research hand-off names its report under assistant/research/" {
  mkdir -p "$TEAM_HOME/assistant/research"
  echo "# Findings" >"$TEAM_HOME/assistant/research/2026-11-14-doctor.md"
  printf 'The doctor is slow on docker info.\nConsult: %s recommends A\n' "$(recorded_consult)" >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant send research --file "$body" \
    --report "$TEAM_HOME/assistant/research/2026-11-14-doctor.md"
  assert_equal "$(sed -n 7p "$TEAM_HOME/assistant/handoffs/H1.md")" "report: assistant/research/2026-11-14-doctor.md"
  assert_equal "$(handoffs | jq -r .report)" "assistant/research/2026-11-14-doctor.md"
  # The report is committed with the hand-off.
  assert_equal "$(pushed)" "chore: handoff H1 research
assistant/handoffs.jsonl
assistant/handoffs/H1.md
assistant/research/2026-11-14-doctor.md"
  # Named relative to the team home, it is the same report.
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant send research --file "$body" \
    --report assistant/research/2026-11-14-doctor.md
  assert_equal "$(handoffs | tail -n 1 | jq -r .report)" "assistant/research/2026-11-14-doctor.md"
}

@test "a decision with a Recommended: line and no consult is refused with the check's line, writing nothing" {
  local before
  printf 'Hold T7 until Monday.\nRecommended: A\n' >"$body"
  before=$(records_state)
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send decision --file "$body" \
    --daniel "$DANIEL" --channel "$THREAD"
  assert_contains "$stderr" "line 2: Recommended: has no Consult: line after it"
  assert_equal "$output" ""
  assert_equal "$(records_state)" "$before"
}

@test "a decision whose Recommended: line is indented and has no consult is refused too" {
  local before
  printf 'Hold T7 until Monday.\n  Recommended: A\n' >"$body"
  before=$(records_state)
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send decision --file "$body" \
    --daniel "$DANIEL" --channel "$THREAD"
  assert_contains "$stderr" "has no Consult: line after it"
  assert_equal "$(records_state)" "$before"
}

@test "a decision's Recommended: line is checked whatever its bytes, in a UTF-8 locale" {
  local before
  printf 'Hold T7 until Monday.\nRecommended: A caf\xe9\n' >"$body"
  before=$(records_state)
  LC_ALL=C.UTF-8 AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send decision \
    --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_contains "$stderr" "has no Consult: line after it"
  assert_equal "$output" ""
  assert_equal "$(records_state)" "$before"
}

@test "a decision whose consult is valid is written with the consult line rendered" {
  local ref
  ref=$(recorded_consult)
  printf 'Hold T7 until Monday.\nRecommended: A\nConsult: %s recommends A\n' "$ref" >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr team-assistant send decision --file "$body" \
    --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  assert_contains "$(cat "$TEAM_HOME/assistant/handoffs/H1.md")" "Consulted (choose): "
  [[ $(cat "$TEAM_HOME/assistant/handoffs/H1.md") != *"Consult: $ref"* ]]
  assert_equal "$(jq -r 'select(.event == "consult-cited") | .by' "$TEAM_HOME/ledger.jsonl")" "handoff decision"
}

@test "a research hand-off with no consult is refused, writing nothing" {
  local before
  mkdir -p "$TEAM_HOME/assistant/research"
  echo "# Findings" >"$TEAM_HOME/assistant/research/2026-11-14-doctor.md"
  printf 'The doctor is slow on docker info.\n' >"$body"
  before=$(records_state)
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send research --file "$body" \
    --report assistant/research/2026-11-14-doctor.md
  assert_contains "$stderr" "a research hand-off needs at least one Consult: line"
  assert_equal "$(records_state)" "$before"
}

@test "a decision with neither a Recommended: nor a Consult: line is sent with no check run" {
  local stand_in=$BATS_TEST_TMPDIR/team-never
  printf '#!/usr/bin/env bash\nif [[ ${1-} == consult ]]; then echo checked >>"%s/checked"; exit 75; fi\nexec %s "$@"\n' \
    "$BATS_TEST_TMPDIR" "$REPO_ROOT/tests/helpers/team-for-tests" >"$stand_in"
  chmod +x "$stand_in"
  printf 'Daniel holds T7.\n' >"$body"
  TEAM_CLI=$stand_in AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant send decision --file "$body" \
    --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  [[ ! -e $BATS_TEST_TMPDIR/checked ]]
}

@test "teamd not answering refuses a hand-off that needs its consults checked, exit 75, writing nothing" {
  local stand_in=$BATS_TEST_TMPDIR/team-down before
  printf '#!/usr/bin/env bash\nif [[ ${1-} == consult ]]; then echo "team: teamd did not answer" >&2; exit 75; fi\nexec %s "$@"\n' \
    "$REPO_ROOT/tests/helpers/team-for-tests" >"$stand_in"
  chmod +x "$stand_in"
  printf 'Hold T7 until Monday.\nRecommended: A\nConsult: 0123456789ab recommends A\n' >"$body"
  before=$(records_state)
  TEAM_CLI=$stand_in AGENT_TEAM_ROLE=assistant run_bin -75 --separate-stderr team-assistant send decision --file "$body" \
    --daniel "$DANIEL" --channel "$THREAD"
  assert_contains "$stderr" "team-assistant: teamd did not answer, so this hand-off's consults cannot be checked: send it once teamd runs"
  assert_equal "$(records_state)" "$before"
}

@test "a worker session is refused every form, writing and reading nothing" {
  local role before
  before=$(records_state)
  for role in planner builder reviewer ops topic; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run_bin -1 --separate-stderr team-assistant send note --file "$body"
    assert_contains "$stderr" "team-assistant: a"
    assert_contains "$stderr" " $role session cannot hand off: that is the assistant's and the coordinator's"
    AGENT_TEAM_ROLE=$role run_bin -1 --separate-stderr team-assistant list
    assert_contains "$stderr" "$role session cannot hand off"
  done
  AGENT_TEAM_ROLE=ops run_bin -1 --separate-stderr team-assistant list
  assert_equal "$stderr" "team-assistant: an ops session cannot hand off: that is the assistant's and the coordinator's"
  assert_equal "$(records_state)" "$before"
  assert_equal "$(stub_calls curl)" ""
}

@test "a kind not the sender's is refused, naming the sender's kinds" {
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send walkthrough --file "$body"
  assert_equal "$stderr" "team-assistant: the assistant sends task, decision, research or note, not walkthrough"
  run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: the coordinator sends walkthrough, spike or note, not task"
  [[ ! -e $TEAM_HOME/assistant ]]
}

@test "task and decision need Daniel's message, both its id and its channel" {
  local kind before
  before=$(records_state)
  for kind in task decision; do
    AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send "$kind" --file "$body"
    assert_equal "$stderr" "team-assistant: a $kind hand-off needs Daniel's own message: --daniel <message id> --channel <channel id>"
  done
  AGENT_TEAM_ROLE=assistant run_bin -2 --separate-stderr team-assistant send decision --file "$body" --daniel "$DANIEL"
  assert_contains "$stderr" "--daniel and --channel go together"
  assert_equal "$(records_state)" "$before"
  assert_equal "$(stub_calls curl)" ""
}

@test "a message not Daniel's, edited, or outside #assistant and its threads is refused, writing nothing" {
  local before
  before=$(records_state)
  message "$THREAD" "$DANIEL" 999 "Open a task."
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: message $DANIEL is not Daniel's: its author is daniel (999)"
  message "$THREAD" "$DANIEL" 757 "Open a task."
  jq '.edited_timestamp = "2026-11-14T10:05:00+00:00"' "$(message_file "$THREAD" "$DANIEL")" >"$DISCORD_STUB_DIR/edited.json"
  mv "$DISCORD_STUB_DIR/edited.json" "$(message_file "$THREAD" "$DANIEL")"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: message $DANIEL was edited, so it is not the text Daniel sent; ask for the word again in a new message"
  message "$OTHER_THREAD" "$DANIEL" 757 "Open a task."
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$OTHER_THREAD"
  assert_equal "$stderr" "team-assistant: channel $OTHER_THREAD is neither #assistant ($ASSISTANT) nor a thread under it, so Daniel's word there is not for the assistant"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$COORDINATOR"
  assert_equal "$stderr" "team-assistant: channel $COORDINATOR cannot be read from Discord, so it is not known to be under #assistant ($ASSISTANT): curl: (22) The requested URL returned error: 404"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel 1571000000000000999 --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: message 1571000000000000999 is not in #assistant or a conversation under it, or a topic's conversation"
  TEAM_ASSISTANT_CHANNEL='' AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: no assistant channel is set (TEAM_ASSISTANT_CHANNEL is empty), so Daniel's word cannot be held to #assistant"
  assert_equal "$(records_state)" "$before"
  # No thread but the one under #assistant is known to be the assistant's.
  [[ ! -e $HOME/.local/state/agent-team/assistant-threads ]] || ! grep -qvx "$THREAD" "$HOME/.local/state/agent-team/assistant-threads"
}

@test "a task body needs its Project, When and Model lines, and a project the registry knows" {
  local before
  before=$(records_state)
  printf 'When: queue\nModel: opus\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: a task hand-off's body needs a line Project: <name>"
  printf 'Project: agent-team\nModel: opus\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: a task hand-off's body needs a line When: now or When: queue (queue when Daniel said neither)"
  printf 'Project: agent-team\nWhen: later\nModel: opus\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: a task hand-off's body needs a line When: now or When: queue (queue when Daniel said neither)"
  printf 'Project: agent-team\nWhen: now\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: a task hand-off's body needs a line Model: opus or Model: fable (fable only on Daniel's word)"
  printf 'Project: nowhere\nWhen: now\nModel: fable\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_equal "$stderr" "team-assistant: project 'nowhere' is not registered (team project --list: conventioner, agent-team, no-mistakes)"
  assert_equal "$(records_state)" "$before"
  assert_equal "$(stub_calls curl)" ""
}

@test "research needs its report, a file under the team home's assistant/research/" {
  local before
  mkdir -p "$TEAM_HOME/assistant/research" "$TEAM_HOME/assistant/other"
  echo x >"$TEAM_HOME/assistant/other/r.md"
  echo x >"$BATS_TEST_TMPDIR/r.md"
  before=$(records_state)
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send research --file "$body"
  assert_equal "$stderr" "team-assistant: a research hand-off needs its report: --report <a file under assistant/research/>"
  for report in "$BATS_TEST_TMPDIR/r.md" assistant/other/r.md assistant/research/../other/r.md assistant/research/none.md assistant/research; do
    AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send research --file "$body" --report "$report"
    assert_equal "$stderr" "team-assistant: the report '$report' is not a file under the team home's assistant/research/"
  done
  assert_equal "$(records_state)" "$before"
}

@test "a body that is missing, empty, an image or holds an address the records refuse is refused" {
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send note --file "$BATS_TEST_TMPDIR/none.md"
  assert_equal "$stderr" "team-assistant: cannot read the body $BATS_TEST_TMPDIR/none.md"
  printf ' \n\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send note --file "$body"
  assert_equal "$stderr" "team-assistant: the body $body has no text"
  printf '\x89PNG\r\n\x1a\n0000' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send note --file "$body"
  assert_equal "$stderr" "team-assistant: the body $body is an image (png), which the records never take: attach it from ~/.local/state/agent-team/assistant-files/ instead"
  printf 'Write to someone@%s.\n' "gmail.com" >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send note --file "$body"
  assert_equal "$stderr" "team-assistant: the body $body holds 1 email address at a public provider, which the records never take; give it without the address"
  [[ ! -e $TEAM_HOME/assistant ]]
}

@test "a task that is not open is refused" {
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send note --file "$body" --task T99
  assert_equal "$stderr" "team-assistant: T99 is not open: the ledger has no opened event for it"
  [[ ! -e $TEAM_HOME/assistant ]]
}

@test "a fenced machine, or one that lost the lease, hands nothing off and opens no thread" {
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  assert_contains "$stderr" "a fenced machine hands nothing off: the assistant and the coordinator on the holder do"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant thread "Doctor"
  assert_contains "$stderr" "a fenced machine opens no thread: the assistant on the holder does"
  # Reading stays open: a list and a show write nothing.
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant list
  rm "$HOME/.local/state/agent-team/fenced"
  "$REPO_ROOT/bin/team" lease take >/dev/null
  make_machine laptop
  steal_lease laptop home-pc
  rm -f "$HOME/.local/state/agent-team/probe.json"
  run_bin -1 --separate-stderr team-assistant send note --file "$body"
  assert_contains "$stderr" "home-pc no longer holds the lease: origin names laptop"
  assert_contains "$stderr" "a machine that lost the lease hands nothing off"
  assert_equal "$(stub_calls curl)" ""
  [[ ! -e $TEAM_HOME/assistant ]]
}

@test "a push that fails keeps the commit for the next checkpoint, saying so, and the hand-off stands" {
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/nowhere.git"
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr team-assistant send note --file "$body"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  assert_contains "$stderr" "team-assistant: H1 is not on origin yet ("
  assert_contains "$stderr" "); the next checkpoint pushes it"
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)" "chore: handoff H1 note"
}

@test "a ledger that refuses the handoff event still leaves the hand-off sent or answered, committed, with its id printed and one line saying so" {
  # The ledger refuses the append (here, a file it cannot write) after the hand-off's own files.
  chmod a-w "$TEAM_HOME/ledger.jsonl"
  printf 'Walk Daniel through the token.\n' >"$body"
  run_bin -0 --separate-stderr team-assistant send walkthrough --file "$body" --task T7
  chmod u+w "$TEAM_HOME/ledger.jsonl"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  assert_contains "$stderr" "team-assistant: H1 is sent, but the ledger took no handoff event on T7 ("
  assert_contains "$stderr" "); the hand-off stands: send its line as ever"
  assert_equal "$(wc -l <<<"$stderr")" 1
  assert_equal "$(logged)" ""
  assert_equal "$(pushed | head -n 3)" "chore: handoff H1 walkthrough
assistant/handoffs.jsonl
assistant/handoffs/H1.md"
  # A retry is not needed, so no second hand-off: the next one is H2.
  printf 'Done with Daniel.\n' >"$BATS_TEST_TMPDIR/answer.md"
  chmod a-w "$TEAM_HOME/ledger.jsonl"
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr team-assistant answer H1 --file "$BATS_TEST_TMPDIR/answer.md"
  chmod u+w "$TEAM_HOME/ledger.jsonl"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  assert_contains "$stderr" "team-assistant: H1 is answered, but the ledger took no handoff event on T7 ("
  assert_equal "$(wc -l <<<"$stderr")" 1
  assert_equal "$(handoffs | tail -n 1)" '{"id":"H1","event":"answered","by":"assistant","task":"T7"}'
  assert_equal "$(pushed | head -n 3)" "chore: handoff H1 answered
assistant/handoffs.jsonl
assistant/handoffs/H1.md"
}

@test "show prints the hand-off's state and file, and Daniel's message read again, verbatim" {
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  run_bin -0 --separate-stderr team-assistant show H1
  assert_equal "$(sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z/<ts>/' <<<"$output")" "H1 task assistant->coordinator <ts> open

---
id: H1
kind: task
from: assistant
to: coordinator
sent: <ts>
daniel_message: $DANIEL
daniel_channel: $THREAD
---

Project: agent-team
When: queue
Model: opus

The doctor takes 40 s on its docker line.

Daniel's message $DANIEL in the #assistant thread $THREAD, verbatim:
Open a task for the doctor's slow line.
  Queue it.  "
  assert_equal "$stderr" ""
  # The assistant reads it too.
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant show H1
}

@test "show exits 1 when Daniel's message no longer reads as theirs and unedited" {
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  jq '.edited_timestamp = "2026-11-14T10:05:00+00:00" | .content = "Open it now."' "$(message_file "$THREAD" "$DANIEL")" >"$DISCORD_STUB_DIR/edited.json"
  mv "$DISCORD_STUB_DIR/edited.json" "$(message_file "$THREAD" "$DANIEL")"
  run_bin -1 --separate-stderr team-assistant show H1
  assert_contains "$output" "The doctor takes 40 s on its docker line."
  [[ $output != *"Open it now."* ]]
  assert_equal "$stderr" "team-assistant: message $DANIEL was edited, so it is not the text Daniel sent; ask for the word again in a new message"
  rm "$(message_file "$THREAD" "$DANIEL")"
  run_bin -1 --separate-stderr team-assistant show H1
  assert_equal "$stderr" "team-assistant: message $DANIEL is not in #assistant or a conversation under it, or a topic's conversation"
  run_bin -1 --separate-stderr team-assistant show H2
  assert_equal "$stderr" "team-assistant: no hand-off H2 in assistant/handoffs.jsonl"
}

@test "answer is the recipient's alone and once, appends the answer, logs it and its task" {
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant send task --file "$body" --daniel "$DANIEL" --channel "$THREAD"
  printf 'Queued as tasks/queued/doctor-slow-line.md.\n' >"$BATS_TEST_TMPDIR/answer.md"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant answer H1 --file "$BATS_TEST_TMPDIR/answer.md"
  assert_equal "$stderr" "team-assistant: H1 is the assistant's to the coordinator: only the coordinator answers it"
  run_bin -0 --separate-stderr team-assistant answer H1 --file "$BATS_TEST_TMPDIR/answer.md" --task T7
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  assert_equal "$stderr" ""
  assert_equal "$(handoff_file 1 | tail -n 6)" "The doctor takes 40 s on its docker line.

## Answer

<ts>, by the coordinator:
Queued as tasks/queued/doctor-slow-line.md."
  assert_equal "$(handoffs | tail -n 1)" '{"id":"H1","event":"answered","by":"coordinator","task":"T7"}'
  assert_equal "$(logged)" '{"task":"T7","event":"handoff","id":"H1","kind":"task","from":"assistant","state":"answered"}'
  assert_equal "$(pushed | head -n 4)" "chore: handoff H1 answered
assistant/handoffs.jsonl
assistant/handoffs/H1.md
ledger.jsonl"
  run_bin -1 --separate-stderr team-assistant answer H1 --file "$BATS_TEST_TMPDIR/answer.md"
  assert_contains "$stderr" "team-assistant: H1 was answered at "
  assert_contains "$stderr" " by the coordinator; a follow-up is a new hand-off (team-assistant send)"
  run_bin -0 team-assistant show H1
  assert_contains "${lines[0]}" " answered"
  # A hand-off that names a task is logged on it when answered, with no --task.
  printf 'Walk Daniel through the token.\n' >"$body"
  run_bin -0 team-assistant send walkthrough --file "$body" --task T7
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant answer H2 --file "$BATS_TEST_TMPDIR/answer.md"
  assert_equal "$(logged | tail -n 2)" '{"task":"T7","event":"handoff","id":"H2","kind":"walkthrough","from":"coordinator","state":"sent"}
{"task":"T7","event":"handoff","id":"H2","kind":"walkthrough","from":"coordinator","state":"answered"}'
  assert_equal "$(handoffs | tail -n 1)" '{"id":"H2","event":"answered","by":"assistant","task":"T7"}'
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
}

@test "answer refuses an unknown hand-off, a fenced machine and a body with no text" {
  run_bin -0 team-assistant send spike --file "$body"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant answer H5 --file "$body"
  assert_equal "$stderr" "team-assistant: no hand-off H5 in assistant/handoffs.jsonl"
  : >"$BATS_TEST_TMPDIR/empty.md"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant answer H1 --file "$BATS_TEST_TMPDIR/empty.md"
  assert_equal "$stderr" "team-assistant: the body $BATS_TEST_TMPDIR/empty.md has no text"
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant answer H1 --file "$body"
  assert_contains "$stderr" "a fenced machine hands nothing off"
  assert_equal "$(handoffs | jq -r .event)" "sent"
}

@test "list prints every hand-off, filtered by --open and --to, and --json their objects" {
  mkdir -p "$TEAM_HOME/assistant"
  printf '%s\n' '{"ts":"2026-11-14T10:00:00Z","id":"H1","event":"sent","kind":"task","from":"assistant","to":"coordinator","daniel_message":"1","daniel_channel":"2"}' \
    '{"ts":"2026-11-14T10:01:00Z","id":"H2","event":"sent","kind":"walkthrough","from":"coordinator","to":"assistant","task":"T7"}' \
    '{"ts":"2026-11-14T10:02:00Z","id":"H3","event":"sent","kind":"note","from":"assistant","to":"coordinator"}' \
    '{"ts":"2026-11-14T10:03:00Z","id":"H1","event":"answered","by":"coordinator","task":"T8"}' >"$TEAM_HOME/assistant/handoffs.jsonl"
  run_bin -0 team-assistant list
  assert_equal "$output" "H1 task assistant->coordinator 2026-11-14T10:00:00Z answered
H2 walkthrough coordinator->assistant 2026-11-14T10:01:00Z open
H3 note assistant->coordinator 2026-11-14T10:02:00Z open"
  run_bin -0 team-assistant list --open
  assert_equal "$output" "H2 walkthrough coordinator->assistant 2026-11-14T10:01:00Z open
H3 note assistant->coordinator 2026-11-14T10:02:00Z open"
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant list --open --to coordinator
  assert_equal "$output" "H3 note assistant->coordinator 2026-11-14T10:02:00Z open"
  run_bin -0 team-assistant list --to assistant --json
  assert_equal "$output" '[{"id":"H2","kind":"walkthrough","from":"coordinator","to":"assistant","sent":"2026-11-14T10:01:00Z","answered":null,"task":"T7"}]'
  run_bin -0 team-assistant list --json
  assert_equal "$(jq -c '.[0]' <<<"$output")" '{"id":"H1","kind":"task","from":"assistant","to":"coordinator","sent":"2026-11-14T10:00:00Z","answered":"2026-11-14T10:03:00Z","task":"T8"}'
  # With no hand-off yet, nothing, or an empty list.
  rm "$TEAM_HOME/assistant/handoffs.jsonl"
  run_bin -0 team-assistant list
  assert_equal "$output" ""
  run_bin -0 team-assistant list --json
  assert_equal "$output" "[]"
  run_bin -2 team-assistant list --to daniel
  assert_contains "$output" "usage: team-assistant"
}

@test "list --channel prints the thread of the latest hand-off to the coordinator that names one, answered or not" {
  mkdir -p "$TEAM_HOME/assistant"
  # No log, and a log with no hand-off naming a thread: nothing.
  run_bin -0 team-assistant list --to coordinator --channel
  assert_equal "$output" ""
  printf '%s\n' '{"ts":"2026-11-14T10:00:00Z","id":"H1","event":"sent","kind":"note","from":"assistant","to":"coordinator"}' \
    >"$TEAM_HOME/assistant/handoffs.jsonl"
  run_bin -0 team-assistant list --to coordinator --channel
  assert_equal "$output" ""
  # A note naming thread 222, already answered, is still found; a later one to the assistant is not
  # chosen, and an earlier thread loses to a later one.
  printf '%s\n' '{"ts":"2026-11-14T10:01:00Z","id":"H2","event":"sent","kind":"note","from":"assistant","to":"coordinator","daniel_message":"110","daniel_channel":"221"}' \
    '{"ts":"2026-11-14T10:02:00Z","id":"H3","event":"sent","kind":"note","from":"assistant","to":"coordinator","daniel_message":"111","daniel_channel":"222"}' \
    '{"ts":"2026-11-14T10:03:00Z","id":"H3","event":"answered","by":"coordinator"}' \
    '{"ts":"2026-11-14T10:04:00Z","id":"H4","event":"sent","kind":"walkthrough","from":"coordinator","to":"assistant","daniel_message":"112","daniel_channel":"333"}' \
    >>"$TEAM_HOME/assistant/handoffs.jsonl"
  run_bin -0 team-assistant list --open --to coordinator --channel
  assert_equal "$output" "221"
  run_bin -0 team-assistant list --to coordinator --channel
  assert_equal "$output" "222"
  run_bin -2 team-assistant list --json --channel
  assert_contains "$output" "usage: team-assistant"
}

# The stub Discord's calls that open a thread, as "<path> <body>", one per line.
opens() {
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]] ||
    jq -r 'select(.method == "POST" and (.path | endswith("/threads"))) | "\(.path) \(.body | tojson)"' "$DISCORD_STUB_DIR/calls.jsonl"
}

@test "thread opens a public thread under #assistant with a 1-day idle time through the door, records its id and prints it" {
  local name
  discord_stub
  scan_values_empty
  name=$(printf 'x%.0s' {1..120})
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr team-assistant thread "$name"
  assert_equal "$output" "1561000000000001001"
  assert_equal "$stderr" ""
  assert_equal "$(opens)" \
    "channels/$ASSISTANT/threads {\"name\":\"$(printf 'x%.0s' {1..100})\",\"type\":11,\"auto_archive_duration\":1440}"
  assert_equal "$(jq -r .authorized "$DISCORD_STUB_DIR/calls.jsonl" | sort -u)" true
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant thread "The doctor's slow line" --from "$DANIEL"
  assert_equal "$output" "1561000000000001002"
  assert_equal "$(opens | tail -n 1)" \
    "channels/$ASSISTANT/messages/$DANIEL/threads {\"name\":\"The doctor's slow line\",\"auto_archive_duration\":1440}"
  assert_equal "$(cat "$HOME/.local/state/agent-team/assistant-threads")" "1561000000000001001
1561000000000001002"
  # The assistant's threads are logged nowhere in the ledger.
  assert_equal "$(jq -c 'select(.event | test("conversation"))' "$TEAM_HOME/ledger.jsonl")" ""
}

@test "thread is the assistant's alone, needs the channel, and says when the door could not open it" {
  discord_stub
  scan_values_empty
  run_bin -1 --separate-stderr team-assistant thread "Doctor"
  assert_equal "$stderr" "team-assistant: thread is the assistant's alone: it opens and closes the assistant's topic threads under #assistant"
  AGENT_TEAM_ROLE=coordinator run_bin -1 team-assistant thread "Doctor"
  TEAM_ASSISTANT_CHANNEL='' AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant thread "Doctor"
  assert_equal "$stderr" "team-assistant: no assistant channel is set (TEAM_ASSISTANT_CHANNEL is empty), so no thread can open under #assistant"
  assert_equal "$(opens)" ""
  echo '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}' \
    >"$DISCORD_STUB_DIR/answer-POST-channels_${ASSISTANT}_threads.json"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant thread "Doctor"
  assert_equal "$stderr" "door-discord could not do the opening of a thread under #assistant: Discord refused POST channels/$ASSISTANT/threads (403 Forbidden): Missing Access"
  [[ ! -e $HOME/.local/state/agent-team/assistant-threads ]]
}

@test "thread's title passes the content scan's secrets check in teamd before the thread opens; send and answer are not scanned" {
  discord_stub
  scan_values_empty
  printf -v title 'Rotate %s today' "$(secret_for github-token)"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant thread "$title"
  assert_equal "$output" ""
  assert_equal "$(tail -n 2 <<<"$stderr")" "Blocked: the post holds what looks like a secret (github-token: a GitHub token); take it out, never post a secret, and post again.
content-scan checks: arguments, input, secrets; refused at secrets:github-token."
  assert_equal "$(opens)" ""
  [[ ! -e $HOME/.local/state/agent-team/assistant-threads ]]

  # The #assistant surface's scan is its secrets check alone, though teamd runs it with no role:
  # one of the owner's details passes it.
  echo '{"schema": "team-owner-details/1", "details": [{"id": "name", "kind": "text", "value": "Zed Quill"}]}' \
    >"$HOME/.config/agent-team/owner-details.json"
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant thread "Zed Quill's doctor line"
  assert_equal "$output" "1561000000000001001"
  assert_equal "$(thread_opens | jq -r .name)" "Zed Quill's doctor line"

  # A hand-off is a record, not a post: with no owner's details, which every scan needs but the
  # assistant's, send and answer still write.
  rm "$HOME/.config/agent-team/owner-details.json"
  run_bin -0 team-assistant send note --file "$body"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  printf 'Done.\n' >"$BATS_TEST_TMPDIR/answer.md"
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant answer H1 --file "$BATS_TEST_TMPDIR/answer.md"
  assert_equal "$(jq -c 'select(.event == "denied")' "$TEAM_HOME/ledger.jsonl")" ""
}

@test "a malformed command line is a usage error, and nothing is read or written" {
  local args
  for args in "" "send" "send note" "send note --file" "send note --file x --task 7" "send note --file x --daniel 12 --channel x" "send note file x" \
    "show" "show 1" "show H0" "show H1 more" "answer H1" "answer H1 --file" "list --all" "thread" "thread ''" "thread \$'a\\nb'" \
    "thread x --from y" "frob"; do
    eval "AGENT_TEAM_ROLE=assistant run_bin -2 team-assistant $args"
    assert_contains "$output" "usage: team-assistant"
  done
  assert_equal "$(stub_calls curl)" ""
  [[ ! -e $TEAM_HOME/assistant ]]
}

@test "the hand-offs are records, which the code repository never holds" {
  local matched
  matched=$(printf '%s\0' assistant/handoffs/H1.md assistant/handoffs.jsonl assistant/current.md assistant.settings.json roles/assistant.md |
    TEAM_HOME=$TEAM_HOME bash -c 'source "$1/bin/lib/team.sh"; only_records' _ "$REPO_ROOT")
  assert_equal "$matched" "assistant/handoffs/H1.md
assistant/handoffs.jsonl
assistant/current.md"
}

TOPICS=1572000000000000500
TOPIC_THREAD=1572000000000000501
EARLIER_THREAD=1572000000000000502
INTERVIEWS=1572000000000000600
INTERVIEW_THREAD=1572000000000000601
TOPIC_WORD=1572000000000000100

# An open topic, T5, with its thread under the topic channel and Daniel's message in it, beside
# T7's interview thread under the interview channel: open_topic
open_topic() {
  export TEAM_TOPIC_CHANNEL=$TOPICS TEAM_INTERVIEW_CHANNEL=$INTERVIEWS
  jq -nc --arg word "$DANIEL" --arg channel "$ASSISTANT" '{ts: "2026-10-02T10:00:00Z", task: "T5", event: "opened",
    project: "agent-team", path: "topic", type: "research", title: "Interfaces", branch: "research/T5-interfaces",
    base: "dev", base_sha: "0123456", worktree: "/w/5", message: $word, channel: $channel}' \
    >>"$TEAM_HOME/ledger.jsonl"
  cat >>"$TEAM_HOME/ledger.jsonl" <<LEDGER
{"ts":"2026-10-02T10:00:01Z","task":"T5","event":"interview-conversation","conversation":"$TOPIC_THREAD"}
{"ts":"2026-10-02T10:00:02Z","task":"T7","event":"interview-conversation","conversation":"$INTERVIEW_THREAD"}
LEDGER
  git -C "${TEAM_HOME:?}" commit -qam "test: a topic"
  channel "$TOPIC_THREAD" "$TOPICS"
  channel "$INTERVIEW_THREAD" "$INTERVIEWS"
  message "$TOPIC_THREAD" "$TOPIC_WORD" 757 "Make it a task: the widget's interface."
  message "$INTERVIEW_THREAD" "$TOPIC_WORD" 757 "Make it a task."
}

@test "a topic's thread counts as the topic's when the topic channel is the interview channel too, as the team's channels file has it" {
  open_topic
  export TEAM_INTERVIEW_CHANNEL=$TOPICS
  channel "$INTERVIEW_THREAD" "$TOPICS"
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$TOPIC_WORD" --channel "$TOPIC_THREAD"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  # teamd reads the word without the task as an interview's, which the assistant takes no word in.
  run_bin -1 team word read "$TOPIC_WORD" --kind assistant --place "the topic thread $TOPIC_THREAD"
  assert_equal "$output" "message $TOPIC_WORD is in conversation $TOPIC_THREAD (an interview), and Daniel's word to the assistant counts only in #assistant or a conversation under it, or a topic's conversation"
  # Nor does a feature task's interview thread under that channel count as a topic's.
  run_bin -1 team word read "$TOPIC_WORD" --kind assistant --task T7 --place "a thread $INTERVIEW_THREAD"
  assert_contains "$output" "(an interview), and Daniel's word to the assistant counts only in "
}

@test "a hand-off takes Daniel's message in an open topic's thread under the topic channel, named the topic thread of its task" {
  open_topic
  AGENT_TEAM_ROLE=assistant run_bin -0 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$TOPIC_WORD" --channel "$TOPIC_THREAD"
  assert_equal "$output" "H1 assistant/handoffs/H1.md"
  assert_equal "$stderr" ""
  assert_equal "$(sed -n 7,8p "$TEAM_HOME/assistant/handoffs/H1.md")" "daniel_message: $TOPIC_WORD
daniel_channel: $TOPIC_THREAD"
  assert_equal "$(handoffs)" "{\"id\":\"H1\",\"event\":\"sent\",\"kind\":\"task\",\"from\":\"assistant\",\"to\":\"coordinator\",\"daniel_message\":\"$TOPIC_WORD\",\"daniel_channel\":\"$TOPIC_THREAD\"}"
  # Discord says the thread is under the topic channel, then the door gives Daniel's message from
  # it.
  assert_equal "$(stub_calls curl | jq -r '.[-1]')" "https://discord.com/api/v10/channels/$TOPIC_THREAD"
  assert_equal "$(message_reads)" "$TOPIC_THREAD $TOPIC_WORD"
  # A topic's thread is not the assistant's, for its Discord guard.
  [[ ! -e $HOME/.local/state/agent-team/assistant-threads ]]
  assert_equal "$(pushed | head -n 3)" "chore: handoff H1 task
assistant/handoffs.jsonl
assistant/handoffs/H1.md"
  # Every kind takes it, a hand-off naming the topic logged on it as any is.
  printf 'Daniel asks for the widget notes.\n' >"$body"
  AGENT_TEAM_ROLE=assistant run_bin -0 team-assistant send note --file "$body" --task T5 \
    --daniel "$TOPIC_WORD" --channel "$TOPIC_THREAD"
  assert_equal "$output" "H2 assistant/handoffs/H2.md"
  assert_equal "$(tail -n 1 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)')" '{"task":"T5","event":"handoff","id":"H2","kind":"note","from":"assistant","state":"sent"}'
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  # show reads it again from the same place, and still does once the topic is closed.
  run_bin -0 team-assistant show H1
  assert_contains "$output" "Daniel's message $TOPIC_WORD in the topic thread $TOPIC_THREAD of T5, verbatim:
Make it a task: the widget's interface."
  echo '{"ts":"2026-10-03T10:00:00Z","task":"T5","event":"closed","archive":[],"returned":[],"kept":[]}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-assistant show H1
  assert_contains "$output" "Daniel's message $TOPIC_WORD in the topic thread $TOPIC_THREAD of T5, verbatim:"
}

@test "a closed topic's thread, an earlier one, a non-topic task's interview thread and a topic thread Discord puts elsewhere are refused, writing nothing" {
  local before
  open_topic
  before=$(records_state)
  # T7 is a feature task: its interview thread takes no hand-off.
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$TOPIC_WORD" --channel "$INTERVIEW_THREAD"
  assert_equal "$stderr" "team-assistant: channel $INTERVIEW_THREAD is the interview thread of T7, a feature task, not a topic's, so Daniel's word there is not for the assistant"
  # A thread the ledger names but Discord puts under another channel.
  channel "$TOPIC_THREAD" "$INTERVIEWS"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$TOPIC_WORD" --channel "$TOPIC_THREAD"
  assert_equal "$stderr" "team-assistant: channel $TOPIC_THREAD is not a thread under the topic channel ($TOPICS), as Discord reads it, so it is not T5's topic thread"
  rm "$DISCORD_STUB_DIR/channel-$TOPIC_THREAD.json"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$TOPIC_WORD" --channel "$TOPIC_THREAD"
  assert_equal "$stderr" "team-assistant: channel $TOPIC_THREAD cannot be read from Discord, so it is not known to be under the topic channel ($TOPICS): curl: (22) The requested URL returned error: 404"
  channel "$TOPIC_THREAD" "$TOPICS"
  TEAM_TOPIC_CHANNEL='' AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$TOPIC_WORD" --channel "$TOPIC_THREAD"
  assert_equal "$stderr" "team-assistant: no topic channel is set (TEAM_TOPIC_CHANNEL is empty), so channel $TOPIC_THREAD cannot be held to T5's topic thread"
  # A thread the topic had before its latest.
  echo "{\"ts\":\"2026-10-02T11:00:00Z\",\"task\":\"T5\",\"event\":\"interview-conversation\",\"conversation\":\"$EARLIER_THREAD\"}" >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -qam "test: a later thread"
  before=$(records_state)
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$TOPIC_WORD" --channel "$TOPIC_THREAD"
  assert_equal "$stderr" "team-assistant: channel $TOPIC_THREAD is an earlier thread of the topic T5, whose thread is $EARLIER_THREAD now, so Daniel's word there is not for the assistant"
  # A closed topic's thread.
  echo '{"ts":"2026-10-03T10:00:00Z","task":"T5","event":"closed","archive":[],"returned":[],"kept":[]}' >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -qam "test: closed"
  before=$(records_state)
  channel "$EARLIER_THREAD" "$TOPICS"
  message "$EARLIER_THREAD" "$TOPIC_WORD" 757 "Make it a task."
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$TOPIC_WORD" --channel "$EARLIER_THREAD"
  assert_equal "$stderr" "team-assistant: the topic T5 is closed, so its thread $EARLIER_THREAD takes no word of Daniel's"
  assert_equal "$(records_state)" "$before"
  [[ ! -e $TEAM_HOME/assistant/handoffs.jsonl ]]
  # A thread no task's interview-thread names is judged as before, under #assistant or nothing.
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-assistant send task --file "$body" \
    --daniel "$DANIEL" --channel "$OTHER_THREAD"
  assert_equal "$stderr" "team-assistant: channel $OTHER_THREAD is neither #assistant ($ASSISTANT) nor a thread under it, so Daniel's word there is not for the assistant"
}
