#!/usr/bin/env bats
# team answer: Daniel's answer to an ask, read back by message id through the test's door from the
# stub Discord (discord_stub) and checked by teamd's verifier to be theirs, logged with its verbatim
# text, the ask's wait cleared, and the text printed.

load helpers/common
load helpers/inbox

setup() {
  sandbox
  cat >"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:00Z","task":"T7","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"x","branch":"feat/T7-x","base":"dev","base_sha":"0123456","worktree":"/w/7"}
{"ts":"2026-10-01T10:00:01Z","task":"T7","event":"conversation","conversation":"2222"}
{"ts":"2026-10-01T10:00:02Z","task":"T7","event":"asked","id":"sign-in","text":"Which of the two sign-in limits stays?"}
{"ts":"2026-10-01T10:00:03Z","task":"T7","event":"waiting","on":"Daniel","reason":"ask sign-in"}
LEDGER
  echo '{"dmPolicy": "allowlist", "allowFrom": ["757"], "groups": {}, "pending": {}}' \
    >"$HOME/.claude/channels/discord/access.json"
  export TEAM_ASSISTANT_CHANNEL=1570965039278596199
  discord_stub
  discord=$DISCORD_STUB_DIR
  # Nothing reaches curl: each call fails as curl -f does on a 404.
  stub_script curl <<'EOF'
echo "curl: (22) The requested URL returned error: 404" >&2
exit 22
EOF
  message 2222 1564000000000000001 757 $'Five a minute.\n\n  Keep "ten an hour" for the API, `not` the site.  '
}

# A launch of T7 for each worker role, each with its own session, as team-worker logs them.
launches() {
  jq -cn '(["planner", "a0000007"], ["builder", "c0000007"], ["reviewer", "d0000007"], ["ops", "e0000007"]) as [$role, $session]
    | {ts: "2026-10-01T10:00:06Z", task: "T7", event: "launch", role: $role, session: $session, worktree: "/w/7", toolkits: []}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# Message <id> in channel <channel> by author <author id>, saying <content>:
# message <channel> <id> <author> <content>
message() {
  jq -n --arg c "$1" --arg id "$2" --arg a "$3" --arg text "$4" \
    '{id: $id, channel_id: $c, content: $text, author: {id: $a, username: "daniel"}}' >"$discord/message-$1-$2.json"
}

# The ledger's events after the setup's, without their ts.
logged() {
  tail -n +5 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)'
}

# The stub Discord's reads of a message by id, one JSON line each.
reads() {
  [[ ! -e $discord/calls.jsonl ]] || jq -c 'select(.method == "GET" and (.path | test("/messages/[0-9]+$")))' "$discord/calls.jsonl"
}

# The channels the message was looked for in, in order.
looked_in() {
  reads | jq -r '.path | capture("channels/(?<c>[0-9]+)/messages/").c'
}

# The stub Discord's reads of a channel, each channel's id a line.
channel_reads() {
  [[ ! -e $discord/calls.jsonl ]] || jq -r 'select(.method == "GET" and (.path | test("^channels/[0-9]+$"))) | .path | ltrimstr("channels/")' "$discord/calls.jsonl"
}

@test "an answer is logged with its verbatim text and message, the ask's wait is cleared, and the text printed" {
  run_bin -0 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$output" $'Five a minute.\n\n  Keep "ten an hour" for the API, `not` the site.  '
  assert_equal "$stderr" ""
  assert_equal "$(logged)" '{"task":"T7","event":"answered","id":"sign-in","answer":"Five a minute.\n\n  Keep \"ten an hour\" for the API, `not` the site.  ","message":{"door":"discord","id":"1564000000000000001"},"act_key":"answered/T7/1564000000000000001/sign-in"}
{"task":"T7","event":"resumed","id":"waiting-1"}'
  assert_equal "$(looked_in)" "2222"
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  # The inbox teamd writes to waiting.md no longer lists the ask.
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "the answer writes no waiting.md, which teamd keeps, so one that cannot be written leaves the answer standing and unsaid" {
  waiting_unwritable
  run_bin -0 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$output" $'Five a minute.\n\n  Keep "ten an hour" for the API, `not` the site.  '
  assert_equal "$stderr" ""
  assert_equal "$(logged | jq -r .event)" "answered
resumed"
  [[ -d $TEAM_HOME/waiting.md ]]
}

@test "the message is read by the door with the bot's token, never in the output" {
  run_bin -0 team answer T7 sign-in 1564000000000000001
  assert_equal "$(reads | jq -c '[.path, .authorized]')" '["channels/2222/messages/1564000000000000001",true]'
  [[ $output != *"$FAKE_DISCORD_TOKEN"* ]]
}

@test "an answer in #coordinator counts when it is not in the task's thread" {
  rm "$discord"/message-*.json
  message 1562486564871995482 1564000000000000001 757 "Five a minute."
  run_bin -0 team answer T7 sign-in 1564000000000000001
  assert_equal "$output" "Five a minute."
  assert_equal "$(looked_in)" "2222
1562486564871995482"
  assert_equal "$(logged | jq -r .event)" "answered
resumed"
}

@test "a message by anyone not in allowFrom is refused, naming the author, and nothing is logged" {
  message 2222 1564000000000000001 999 "Five a minute."
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$output" ""
  assert_equal "$stderr" "message 1564000000000000001 is not Daniel's: its author is daniel (999)"
  assert_equal "$(logged)" ""
}

@test "a message no place has is refused, naming where it was looked for, and nothing is logged" {
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000009
  assert_equal "$stderr" "message 1564000000000000009 is not in the task's conversation or #coordinator"
  assert_equal "$(logged)" ""
}

@test "an answer that cannot be checked, with no allowFrom, is refused without reading the message" {
  rm "$HOME/.claude/channels/discord/access.json"
  run_bin -75 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_contains "$stderr" "door-discord could not read message 1564000000000000001: cannot read allowFrom from"
  assert_contains "$stderr" ", so the source cannot be read; nothing is logged"
  assert_equal "$(reads)" ""
  assert_equal "$(logged)" ""
}

@test "a message with no text is refused, and nothing is logged" {
  message 2222 1564000000000000001 757 "  "
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$stderr" "message 1564000000000000001 has no text"
  assert_equal "$(logged)" ""
}

@test "an ask the task never asked, or a task that is not open, is refused without asking Discord" {
  echo '{"ts":"2026-10-01T10:00:00Z","task":"T8","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"y","branch":"feat/T8-y","base":"dev","base_sha":"0123456","worktree":"/w/8"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team answer T7 reset 1564000000000000001
  assert_equal "$stderr" "T7 never asked reset; its asks: sign-in"
  run_bin -1 --separate-stderr team answer T8 sign-in 1564000000000000001
  assert_equal "$stderr" "T8 never asked sign-in; it has asked nothing"
  run_bin -1 --separate-stderr team answer T9 sign-in 1564000000000000001
  assert_equal "$stderr" "T9 is not open: the ledger has no opened event for it"
  assert_equal "$(reads)" ""
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "the same message for the same ask is answered the second time as the first, logging nothing; another message adds to the answer" {
  run_bin -0 --separate-stderr team answer T7 sign-in 1564000000000000001
  local first=$output
  run_bin -0 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$output" "$first"
  assert_equal "$stderr" ""
  assert_equal "$(reads | wc -l)" "1"
  message 2222 1564000000000000002 757 "(added) And reset it daily."
  run_bin -0 team answer T7 sign-in 1564000000000000002
  assert_equal "$output" "(added) And reset it daily."
  # The wait was cleared by the first answer, so the addition logs no second resumed.
  assert_equal "$(logged | jq -r '[.event, .message.id // "-"] | join(" ")')" "answered 1564000000000000001
resumed -
answered 1564000000000000002"
}

@test "an answered whose message id the ledger holds as a number, as team-log once wrote one, is a repeat too" {
  echo '{"ts":"2026-10-01T10:00:04Z","task":"T7","event":"answered","id":"sign-in","answer":"Five","discord_message":1564000000000000001}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$stderr" "T7 already logged answered id=sign-in from Discord message 1564000000000000001"
  assert_equal "$(reads)" ""
}

@test "an old wait on the ask still standing is ended by a resumed naming it, whatever stands beside it" {
  # The setup's wait has no cause, as team-ask logged it before it typed one: a resumed id= ends it
  # alone, past any later park, which stays. Each ledger is put in place under a teamd that reads it
  # afresh, since the one before it holds the answer's act_key.
  local park
  for park in \
    '{"event":"paused","cause":"stow","reason":"stowed"}' \
    '{"event":"waiting","on":"Daniel","reason":"ask reset"}' \
    '{"event":"pr","url":"https://github.com/o/r/pull/1","head":"a1b2c3d"}'; do
    teamd_test_stop
    head -n 4 "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
    jq -c '. + {ts: "2026-10-01T10:00:04Z", task: "T7"}' <<<"$park" >>"$TEAM_HOME/l"
    mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
    run_bin -0 team answer T7 sign-in 1564000000000000001
    assert_equal "$(tail -n +6 "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)' | jq -sc 'map([.event, .id])')" '[["answered","sign-in"],["resumed","waiting-1"]]'
  done
  # A launch, or an old resumed, ended it already: no resumed is logged.
  for park in \
    '{"event":"launch","role":"builder","session":"s","worktree":"/w/7","toolkits":[]}' \
    '{"event":"resumed"}'; do
    teamd_test_stop
    head -n 4 "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
    jq -c '. + {ts: "2026-10-01T10:00:04Z", task: "T7"}' <<<"$park" >>"$TEAM_HOME/l"
    mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
    run_bin -0 team answer T7 sign-in 1564000000000000001
    assert_equal "$(tail -n +6 "$TEAM_HOME/ledger.jsonl" | jq -r .event)" "answered"
  done
}

@test "a typed wait on the ask is ended by the answered alone, with no resumed" {
  head -n 3 "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/l"
  echo '{"ts":"2026-10-01T10:00:03Z","task":"T7","event":"waiting","on":"Daniel","cause":"ask","ask":"sign-in","reason":"ask sign-in"}' >>"$TEAM_HOME/l"
  mv "$TEAM_HOME/l" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$stderr" ""
  assert_equal "$(logged | jq -r .event)" "answered"
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -sc 'include "ledger"; include "upcast"; [waiting, lifecycle.parks, pending_asks]' "$TEAM_HOME/ledger.jsonl")" '[null,[],[]]'
}

@test "a message sent before the ask's question, or before its asked when no question is logged, is refused after its read, and nothing is logged" {
  # team-ask logs the question's message: an answer must come after it.
  echo '{"ts":"2026-10-30T10:00:00Z","task":"T7","event":"asked","id":"sign-in","text":"Again: which limit stays?","message":"1565000000000000005"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$stderr" "message 1564000000000000001 was sent before T7's question sign-in (message 1565000000000000005)"
  message 2222 1566000000000000006 757 "Five a minute."
  run_bin -0 team answer T7 sign-in 1566000000000000006
  assert_equal "$output" "Five a minute."
  # An asked team-log wrote, with no message: the answer must be sent no earlier than its ts.
  echo "$before" >"$TEAM_HOME/ledger.jsonl"
  echo '{"ts":"2026-10-30T10:00:00Z","task":"T7","event":"asked","id":"reset","text":"Reset it daily?"}' >>"$TEAM_HOME/ledger.jsonl"
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team answer T7 reset 1564000000000000001
  assert_equal "$stderr" "message 1564000000000000001 was sent before T7 asked reset at 2026-10-30T10:00:00Z"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "an edited message is refused, and nothing is logged" {
  jq '. + {edited_timestamp: "2026-10-25T19:40:00.000000+00:00"}' "$discord/message-2222-1564000000000000001.json" >"$discord/m"
  mv "$discord/m" "$discord/message-2222-1564000000000000001.json"
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$stderr" "message 1564000000000000001 was edited, so it is not the text Daniel sent; ask for the word again in a new message"
  assert_equal "$(logged)" ""
}

@test "a fenced machine, one fenced by a lost lease included, reads nothing and logs nothing" {
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_contains "$stderr" "a fenced machine logs no answer; the coordinator on the holder takes Daniel's answers."
  rm "$HOME/.local/state/agent-team/fenced"
  hold_lease home-pc >/dev/null
  make_machine laptop
  steal_lease laptop home-pc
  (unset AGENT_TEAM_ROLE AGENT_TEAM_TASK; "$REPO_ROOT/bin/team" lease status >/dev/null)
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_contains "$stderr" "home-pc is fenced since"
  assert_contains "$stderr" "(holder seen laptop, epoch 2): a fenced machine logs no answer"
  assert_equal "$(reads)" ""
  assert_equal "$(logged)" ""
}

@test "a worker session is refused, and the coordinator's and Daniel's own shell are not" {
  local role session
  launches
  for role in planner builder reviewer ops; do
    session=$(jq -r --arg role "$role" 'select(.event == "launch" and .role == $role) | .session' "$TEAM_HOME/ledger.jsonl")
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run -1 --separate-stderr as_launch "$session" "$REPO_ROOT/bin/team" answer T7 sign-in 1564000000000000001
    assert_equal "$stderr" "$([[ $role == ops ]] && echo an || echo a) $role session logs no answer of Daniel's: that is the coordinator's; send it your message"
  done
  assert_equal "$(reads)" ""
  assert_equal "$(logged | jq -r 'select(.event != "launch") | .event')" ""
  sed -i '/"event":"launch"/d' "$TEAM_HOME/ledger.jsonl"
  AGENT_TEAM_ROLE=coordinator run_bin -0 team answer T7 sign-in 1564000000000000001
  assert_equal "$(logged | jq -r .event)" "answered
resumed"
}

ASSISTANT=1570965039278596199
ASSISTANT_THREAD=1571000000000000001

# Thread <id> under channel <parent>: channel <id> <parent>
channel() {
  jq -n --arg id "$1" --arg p "$2" '{id: $id, type: 11, parent_id: $p}' >"$discord/channel-$1.json"
}

@test "--channel reads an answer from a thread under #assistant first, and logs it as any answer" {
  rm "$discord"/message-*.json
  channel "$ASSISTANT_THREAD" "$ASSISTANT"
  message "$ASSISTANT_THREAD" 1564000000000000001 757 "Five a minute."
  run_bin -0 --separate-stderr team answer T7 sign-in 1564000000000000001 --channel "$ASSISTANT_THREAD"
  assert_equal "$output" "Five a minute."
  assert_equal "$stderr" ""
  assert_equal "$(looked_in)" "$ASSISTANT_THREAD"
  assert_equal "$(channel_reads | head -n 1)" "$ASSISTANT_THREAD"
  assert_equal "$(logged | jq -c 'select(.event == "answered")')" \
    '{"task":"T7","event":"answered","id":"sign-in","answer":"Five a minute.","message":{"door":"discord","id":"1564000000000000001"},"act_key":"answered/T7/1564000000000000001/sign-in"}'
  # #assistant itself is read with no channel lookup.
  message "$ASSISTANT" 1564000000000000002 757 "Ten a minute."
  run_bin -0 team answer T7 sign-in 1564000000000000002 --channel "$ASSISTANT"
  assert_equal "$output" "Ten a minute."
  assert_equal "$(looked_in | tail -n 1)" "$ASSISTANT"
}

@test "--channel refuses a message outside #assistant, a plan approval, a script's yes and --item, logging nothing" {
  channel 1571000000000000002 1562000000000000999
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001 --channel 1571000000000000002
  assert_equal "$stderr" "message 1564000000000000001 is not in #assistant or a conversation under it"
  # The task's own thread is not under #assistant either.
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001 --channel 2222
  assert_equal "$stderr" "message 1564000000000000001 is in conversation 2222 (another channel), and an answer counts only in #assistant or a conversation under it"
  # An open topic's thread takes a hand-off's word (team-assistant), never an answer.
  jq -nc '{ts: "2026-10-01T10:00:00Z", task: "T5", event: "opened", project: "agent-team", path: "topic",
    type: "research", title: "Five", branch: "research/T5-five", base: "dev", base_sha: "0123456", worktree: "/w/5",
    message: "1564000000000000005", channel: "1570965039278596199"}' >>"$TEAM_HOME/ledger.jsonl"
  echo '{"ts":"2026-10-01T10:00:01Z","task":"T5","event":"interview-conversation","conversation":"1571000000000000005"}' >>"$TEAM_HOME/ledger.jsonl"
  channel 1571000000000000005 1572000000000000500
  TEAM_TOPIC_CHANNEL=1572000000000000500 run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001 --channel 1571000000000000005
  assert_equal "$stderr" "message 1564000000000000001 is not in #assistant or a conversation under it"
  cat >>"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:04Z","task":"T7","event":"asked","id":"plan","text":"Approve the plan?"}
{"ts":"2026-10-01T10:00:05Z","task":"T7","event":"asked","id":"migrate","text":"Run it?","script":"/w/7/.scratch/task/migrate.sh","sha256":"abc"}
LEDGER
  run_bin -1 --separate-stderr team answer T7 plan 1564000000000000001 --channel "$ASSISTANT"
  assert_equal "$stderr" "T7's plan is a plan approval: a plan approval and a script's yes count only in the task's thread or #coordinator, never #assistant"
  run_bin -1 --separate-stderr team answer T7 migrate 1564000000000000001 --channel "$ASSISTANT"
  assert_equal "$stderr" "T7's migrate asks for a script's yes: a plan approval and a script's yes count only in the task's thread or #coordinator, never #assistant"
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000001 --channel "$ASSISTANT"
  assert_equal "$stderr" "an answer by number is read from #coordinator alone; for an ask answered in #assistant, give its task and id (team for an ask of the team's own): team answer T<n>|team <id> <message id> --channel <channel id>"
  # A fenced machine reads no channel.
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team answer T7 sign-in 1564000000000000001 --channel "$ASSISTANT_THREAD"
  assert_contains "$stderr" "a fenced machine logs no answer"
  assert_equal "$(channel_reads | grep -c "^$ASSISTANT_THREAD$")" 0
  assert_equal "$(looked_in | grep -c "^$ASSISTANT_THREAD$")" 0
  assert_equal "$(tail -n +5 "$TEAM_HOME/ledger.jsonl" | jq -r 'select(.event == "answered")')" ""
}

@test "a script's yes is Daniel's reply in the task's thread: no other value and no post of the bot's, and nothing is logged" {
  echo '{"ts":"2026-10-01T10:00:05Z","task":"T7","event":"asked","id":"migrate","text":"Run it?","script":"/w/7/.scratch/task/migrate.sh","sha256":"abc"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  local before value
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  for value in "${NOT_MESSAGES[@]}"; do
    run_bin -2 --separate-stderr team answer T7 migrate "$value"
    assert_contains "$stderr" "$value is not a Discord id, which is up to 19 digits, the first not 0; a script's yes typed in the coordinator's session is a request, so post what you will do in the task's thread and give the id of Daniel's reply there"
  done
  assert_equal "$(reads)" ""
  # A channel is no message, so it is told nothing of the thread.
  run_bin -2 --separate-stderr team answer T7 sign-in 1564000000000000001 --channel typed
  assert_equal "$(head -n 1 <<<"$stderr")" \
    "error: invalid value 'typed' for '--channel <CHANNEL>': typed is not a Discord id, which is up to 19 digits, the first not 0"
  message 2222 1564000000000000002 999 "yes"
  run_bin -1 --separate-stderr team answer T7 migrate 1564000000000000002
  assert_equal "$stderr" "message 1564000000000000002 is not Daniel's: its author is daniel (999)"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
  message 2222 1564000000000000003 757 "yes"
  run_bin -0 --separate-stderr team answer T7 migrate 1564000000000000003
  assert_equal "$(tail -n +6 "$TEAM_HOME/ledger.jsonl" | jq -r 'select(.event == "answered") | "\(.id) \(.message.id)"')" \
    "migrate 1564000000000000003"
}

# shellcheck disable=SC2030 # each test is a subshell of its own
@test "a malformed command line is a usage error, and nothing is read or logged" {
  local args
  for args in "" "T7" "T7 sign-in" "7 sign-in 1564000000000000001" "T7 'sign in' 1564000000000000001" \
    "T7 sign-in 1564/../x" "T7 sign-in 0" "T7 sign-in 1564000000000000001 more" "T7 -x 1564000000000000001" \
    "T7 sign-in 1564000000000000001 --channel" "T7 sign-in 1564000000000000001 --channel x" \
    "T7 sign-in 1564000000000000001 --thread 1570965039278596199"; do
    eval "run_bin -2 team answer $args"
    [[ ${lines[0]} == error:* ]]
  done
  assert_equal "$(reads)" ""
  assert_equal "$(logged)" ""
}

COORDINATOR=1562486564871995482

# An inbox as a post left it: T7's ask sign-in numbered 3, T8's ask port 5, T9's PR ready to merge
# 2 and T10's interview 4, the numbers teamd's inbox adopts from a waiting.json left so; the
# ledger's lines so far, the numbers' among them, are kept in $BATS_TEST_TMPDIR/ledger for
# listed_again.
listed() {
  cat >>"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:00Z","task":"T8","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"y","branch":"feat/T8-y","base":"dev","base_sha":"0123456","worktree":"/w/8"}
{"ts":"2026-10-01T10:00:01Z","task":"T8","event":"conversation","conversation":"8888"}
{"ts":"2026-10-01T10:00:02Z","task":"T8","event":"asked","id":"port","text":"Which port?"}
{"ts":"2026-10-01T10:00:03Z","task":"T8","event":"waiting","on":"Daniel","reason":"ask port"}
{"ts":"2026-10-01T10:00:00Z","task":"T9","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"Nine","branch":"feat/T9-z","base":"dev","base_sha":"0123456","worktree":"/w/9"}
{"ts":"2026-10-01T10:00:01Z","task":"T9","event":"pr","url":"https://github.com/o/r/pull/9","head":"9999999aaa"}
{"ts":"2026-10-01T10:00:02Z","task":"T9","event":"review","head":"9999999aaa","verdict":"pass"}
{"ts":"2026-10-01T10:00:00Z","task":"T10","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"Ten","branch":"feat/T10-w","base":"dev","base_sha":"0123456","worktree":"/w/10"}
{"ts":"2026-10-01T10:00:01Z","task":"T10","event":"interview-conversation","conversation":"1010"}
LEDGER
  jq -n '{schema: "team-waiting/1", withdrawn: [], owed: [], posted: null, items: [
    {n: 3, key: "ask T7 sign-in 2026-10-01T10:00:02Z"}, {n: 5, key: "ask T8 port 2026-10-01T10:00:02Z"},
    {n: 2, key: "pr https://github.com/o/r/pull/9"}, {n: 4, key: "interview T10 1010"}]}' >"$TEAM_HOME/waiting.json"
  run_bin -0 team inbox --adopt
  run_bin -0 team inbox --json
  # shellcheck disable=SC2031 # output is set by bats' run
  assert_equal "$(jq -r '[.items[] | "\(.number) \(.task)"] | sort | join(", ")' <<<"$output")" "2 T9, 3 T7, 4 T10, 5 T8"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger"
}

# Put the ledger back as listed left it, with a teamd that reads it afresh.
listed_again() {
  teamd_test_stop
  cp "$BATS_TEST_TMPDIR/ledger" "$TEAM_HOME/ledger.jsonl"
}

# The ledger's events since listed, without their ts.
logged_since() {
  tail -n +"$(($(wc -l <"$BATS_TEST_TMPDIR/ledger") + 1))" "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)'
}

@test "one reply answering asks of two tasks by number logs each answer whole with its item, and prints each its own part" {
  listed
  message "$COORDINATOR" 1564000000000000010 757 "3 yes, 5 no"
  run_bin -0 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$output" "yes"
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team answer --item 5 1564000000000000010
  assert_equal "$output" "no"
  assert_equal "$stderr" ""
  assert_equal "$(logged_since)" '{"task":"T7","event":"answered","id":"sign-in","answer":"3 yes, 5 no","message":{"door":"discord","id":"1564000000000000010"},"act_key":"answered/T7/1564000000000000010/sign-in","item":3}
{"task":"T7","event":"resumed","id":"waiting-1"}
{"task":"team","event":"item-closed","item":"request/T7/sign-in/2026-10-01T10:00:02Z","reason":"settled"}
{"task":"T8","event":"answered","id":"port","answer":"3 yes, 5 no","message":{"door":"discord","id":"1564000000000000010"},"act_key":"answered/T8/1564000000000000010/port","item":5}
{"task":"T8","event":"resumed","id":"waiting-1"}'
  # The second --item's read of the inbox closes T7's answered ask. Each task's thread is looked in
  # first, then #coordinator.
  assert_equal "$(looked_in)" "2222
$COORDINATOR
8888
$COORDINATOR"
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  # The answered asks leave the list, and what stands keeps its number.
  run_bin -0 team inbox --json
  assert_equal "$(jq -r '[.items[] | "\(.number) \(.task)"] | join(", ")' <<<"$output")" "2 T9, 4 T10"
  # A number answered leaves the list, and the same answer sent again is found by its item and
  # message in the ledger: its part printed, with no read and nothing logged.
  run_bin -1 --separate-stderr team inbox --item 5
  assert_equal "$stderr" "no item 5 waits; the list holds 2 and 4"
  local read_before logged_before
  read_before=$(reads | wc -l)
  logged_before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team answer --item 5 1564000000000000010
  assert_equal "$output" "no"
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team answer T8 port 1564000000000000010
  assert_equal "$output" "3 yes, 5 no"
  assert_equal "$stderr" ""
  assert_equal "$(reads | wc -l)" "$read_before"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$logged_before"
}

@test "an answer by number sent again after its number came to name another item is the first answer, and the other item stands" {
  listed
  message "$COORDINATOR" 1564000000000000010 757 "3 yes"
  run_bin -0 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$output" "yes"
  # T8 asks again, and a list left so numbers its new ask 3.
  teamd_test_stop
  cat >>"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:05Z","task":"T8","event":"asked","id":"colour","text":"Which colour?"}
LEDGER
  jq -n '{schema: "team-waiting/1", withdrawn: [], owed: [], posted: null, items: [
    {n: 3, key: "ask T8 colour 2026-10-01T10:00:05Z"}]}' >"$TEAM_HOME/waiting.json"
  run_bin -0 team inbox --adopt
  run_bin -0 team inbox --item 3
  assert_equal "$output" "ask T8 colour"
  local read_before logged_before
  read_before=$(reads | wc -l)
  logged_before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$output" "yes"
  assert_equal "$stderr" ""
  assert_equal "$(reads | wc -l)" "$read_before"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$logged_before"
  run_bin -0 team inbox --item 3
  assert_equal "$output" "ask T8 colour"
}

@test "a reply's numbered parts are read as Daniel types them, each number's part printed" {
  listed
  local reply want
  while IFS='|' read -r reply want; do
    listed_again
    message "$COORDINATOR" 1564000000000000010 757 "$(printf '%b' "$reply")"
    run_bin -0 --separate-stderr team answer --item 3 1564000000000000010
    assert_equal "$output" "$(printf '%b' "$want")"
    assert_equal "$(logged_since | jq -c 'select(.event == "answered") | [.item, .answer]')" \
      "$(jq -nc --arg reply "$(printf '%b' "$reply")" '[3, $reply]')"
  done <<'TABLE'
3 yes, 5 no|yes
3 yes\n5 no|yes
3 yes\r\n5 no|yes
#3 yes|yes
3. yes|yes
3) yes|yes
3: yes|yes
3 - yes|yes
- 3 yes|yes
* 3 yes|yes
3 yes, run it, 5 no|yes, run it
3 and 5 yes|yes
3, 5: yes|yes
5 no; 3 & 4 yes|yes
3 yes\n3 and run it twice|yes\nand run it twice
TABLE
  # "3 and 5 yes" answers item 5 as well.
  listed_again
  message "$COORDINATOR" 1564000000000000010 757 "3 and 5 yes"
  run_bin -0 team answer --item 5 1564000000000000010
  assert_equal "$output" "yes"
}

@test "a reply that names no part with the number is refused, naming the numbers it does, and nothing is logged" {
  listed
  local reply
  while IFS= read -r reply; do
    message "$COORDINATOR" 1564000000000000010 757 "$reply"
    run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
    assert_equal "$output" ""
    assert_equal "$stderr" "Discord message 1564000000000000010 names no item 3 (it names no item by number); log it with team answer T7 sign-in 1564000000000000010 if it answers that ask"
  done <<'TABLE'
yes
T7 yes
yes to 3
1-2 yes
2026 was busy
3yes
TABLE
  message "$COORDINATOR" 1564000000000000010 757 "5 yes, 4 no, 5 again"
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$stderr" "Discord message 1564000000000000010 names no item 3 (it names 4 and 5); log it with team answer T7 sign-in 1564000000000000010 if it answers that ask"
  assert_equal "$(logged_since)" ""
}

@test "a reply that may mean otherwise is read by the rule alone: a number with a space after it starts a part, and a part with no text prints an empty line" {
  listed
  # "approve 3 and 5" names 5 alone, with no text of its own, and not 3, since a part starts with
  # its number.
  message "$COORDINATOR" 1564000000000000010 757 "approve 3 and 5"
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$stderr" "Discord message 1564000000000000010 names no item 3 (it names 5); log it with team answer T7 sign-in 1564000000000000010 if it answers that ask"
  run_bin -0 --separate-stderr team answer --item 5 1564000000000000010
  assert_equal "$output" ""
  assert_equal "$(logged_since | jq -c 'select(.event == "answered") | [.task, .item, .answer]')" '["T8",5,"approve 3 and 5"]'
  # A number after a comma, with a space after it, is a part, whatever follows.
  local reply want
  while IFS='|' read -r reply want; do
    listed_again
    message "$COORDINATOR" 1564000000000000010 757 "$reply"
    run_bin -0 --separate-stderr team answer --item 3 1564000000000000010
    assert_equal "$output" "$want"
  done <<'TABLE'
yes, 3 more questions first|more questions first
ok, 3 minutes|minutes
TABLE
  # "3, yes" names nothing: a comma right after a number is no marker.
  listed_again
  message "$COORDINATOR" 1564000000000000010 757 "3, yes"
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$stderr" "Discord message 1564000000000000010 names no item 3 (it names no item by number); log it with team answer T7 sign-in 1564000000000000010 if it answers that ask"
}

@test "a PR's, an interview's or a list's ask's number is refused, naming what to do instead, with nothing read or logged" {
  listed
  # The coordinator's ask a request with no asked, and the assistant's, moved from the lists.
  local end=" | review 2026-10-04 | added 2026-10-01T10:00:00Z"
  local ours="- ask - Open it? | 1563000000000000045$end" theirs="- ask - Which login? | 1563000000000000046$end"
  run_bin -0 team owe import --list coordinator "$ours"
  run_bin -0 team owe import --list assistant "$theirs"
  run_bin -0 team inbox --json
  local ours_n theirs_n ours_id theirs_id
  ours_id=$(printf '%s' "${ours#- }" | sha256sum | cut -c1-6)
  theirs_id=$(printf '%s' "${theirs#- }" | sha256sum | cut -c1-6)
  ours_n=$(jq -r --arg name "note team $ours_id" '.items[] | select(.name == $name) | .number' <<<"$output")
  theirs_n=$(jq -r --arg name "note team $theirs_id assistant" '.items[] | select(.name == $name) | .number' <<<"$output")
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger"
  message "$COORDINATOR" 1564000000000000010 757 "2 yes, 4 yes, $ours_n yes, $theirs_n yes"
  run_bin -1 --separate-stderr team answer --item 2 1564000000000000010
  assert_equal "$stderr" "item 2 is T9's PR https://github.com/o/r/pull/9, which Daniel's word merges: on a merge word, log team-log T9 merge-approved url=https://github.com/o/r/pull/9 message=1564000000000000010 head=9999999 item=2, then run team-merge T9"
  run_bin -1 --separate-stderr team answer --item 4 1564000000000000010
  assert_equal "$stderr" "item 4 is T10's interview, which Daniel answers in <#1010>; nothing is logged"
  run_bin -1 --separate-stderr team answer --item "$ours_n" 1564000000000000010
  assert_equal "$stderr" "item $ours_n is the coordinator's ask $ours_id, a request with no asked, which no answer is logged for by number: act on the answer, then team owe done $ours_id"
  run_bin -1 --separate-stderr team answer --item "$theirs_n" 1564000000000000010
  assert_equal "$stderr" "item $theirs_n is the assistant's ask $theirs_id, a request with no asked, which no answer is logged for and only the assistant dones: hand it the answer with team-assistant send note"
  assert_equal "$(reads)" ""
  assert_equal "$(logged_since)" ""
}

@test "a walk's number is refused, naming the thread its notes go to, with nothing read or logged" {
  cat >>"$TEAM_HOME/ledger.jsonl" <<'LEDGER'
{"ts":"2026-10-01T10:00:00Z","task":"T11","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"Eleven","branch":"feat/T11-v","base":"dev","base_sha":"0123456","worktree":"/w/11"}
{"ts":"2026-10-01T10:00:01Z","task":"T11","event":"conversation","conversation":"1111"}
{"ts":"2026-10-01T10:00:02Z","task":"T11","event":"walk","state":"on"}
{"ts":"2026-10-01T10:00:00Z","task":"T12","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"Twelve","branch":"feat/T12-u","base":"dev","base_sha":"0123456","worktree":"/w/12"}
{"ts":"2026-10-01T10:00:02Z","task":"T12","event":"walk","state":"on"}
LEDGER
  run_bin -0 team inbox
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger"
  # T7's ask is item 1, and the walks follow it.
  message "$COORDINATOR" 1564000000000000010 757 "2 yes, 3 yes"
  run_bin -1 --separate-stderr team answer --item 2 1564000000000000010
  assert_equal "$stderr" "item 2 is T11's walk, whose notes Daniel posts in <#1111>; nothing is logged"
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$stderr" "item 3 is T12's walk, whose notes Daniel posts in its task's thread; nothing is logged"
  assert_equal "$(reads)" ""
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$(cat "$BATS_TEST_TMPDIR/ledger")"
}

@test "a number team inbox --item refuses is refused with its reason, with nothing read or logged" {
  message "$COORDINATOR" 1564000000000000010 757 "3 yes"
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$stderr" "no item 3 waits; the list holds 1"
  run_bin -1 --separate-stderr team inbox --item 3
  assert_equal "$stderr" "no item 3 waits; the list holds 1"
  assert_equal "$(reads)" ""
  assert_equal "$(logged | jq -r 'select(.event == "answered")')" ""
  teamd_test_stop
  head -n 4 "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/setup" && mv "$BATS_TEST_TMPDIR/setup" "$TEAM_HOME/ledger.jsonl"
  listed
  run_bin -1 --separate-stderr team answer --item 7 1564000000000000010
  assert_equal "$stderr" "no item 7 waits; the list holds 2, 3, 4 and 5"
  assert_equal "$(reads)" ""
  assert_equal "$(logged_since)" ""
}

@test "an answer by number is held to the plain form's checks" {
  listed
  # Not Daniel's, and with no text.
  message "$COORDINATOR" 1564000000000000010 757 "3 yes"
  jq '.author.id = "999"' "$discord/message-$COORDINATOR-1564000000000000010.json" >"$discord/m"
  mv "$discord/m" "$discord/message-$COORDINATOR-1564000000000000010.json"
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$stderr" "message 1564000000000000010 is not Daniel's: its author is daniel (999)"
  message "$COORDINATOR" 1564000000000000010 757 "   "
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$stderr" "message 1564000000000000010 has no text"
  assert_equal "$(logged_since)" ""
  # An ask the plain form answered leaves the list, so its number is refused as one no longer
  # listed.
  message "$COORDINATOR" 1564000000000000010 757 "3 yes"
  run_bin -0 team answer T7 sign-in 1564000000000000010
  run_bin -1 --separate-stderr team answer --item 3 1564000000000000010
  assert_equal "$stderr" "no item 3 waits; the list holds 2, 4 and 5"
  # A message sent before the ask it numbers: 1564000000000000010 was sent on 2026-10-25.
  listed_again
  echo '{"ts":"2026-10-30T10:00:00Z","task":"T7","event":"asked","id":"sign-in","text":"Again?"}' >>"$TEAM_HOME/ledger.jsonl"
  local n before
  run_bin -0 team inbox --json
  n=$(jq -r '.items[] | select(.key | startswith("ask T7 sign-in 2026-10-30")) | .number' <<<"$output")
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  message "$COORDINATOR" 1564000000000000010 757 "$n yes"
  run_bin -1 --separate-stderr team answer --item "$n" 1564000000000000010
  assert_equal "$stderr" "message 1564000000000000010 was sent before T7 asked sign-in at 2026-10-30T10:00:00Z"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "an answer by number in a worker session is refused, and a malformed one is a usage error" {
  launches
  listed
  message "$COORDINATOR" 1564000000000000010 757 "3 yes"
  AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run -1 --separate-stderr as_launch c0000007 "$REPO_ROOT/bin/team" answer --item 3 1564000000000000010
  assert_equal "$stderr" "a builder session logs no answer of Daniel's: that is the coordinator's; send it your message"
  local args
  for args in "--item" "--item 3" "--item 0 1564000000000000010" "--item 1000 1564000000000000010" \
    "--item x 1564000000000000010" "--item 3 0" "--item 3 1564000000000000010 more" "--item 03 1564000000000000010"; do
    # shellcheck disable=SC2086 # each word an argument
    run_bin -2 team answer $args
    [[ ${lines[0]} == error:* ]]
  done
  assert_equal "$(reads)" ""
  assert_equal "$(logged_since)" ""
}

@test "--help prints what it does and its usage" {
  run_bin -0 team answer --help
  assert_equal "${lines[0]}" "Log Daniel's answer to an ask, read back from their message"
  assert_contains "$output" "team answer [--channel <CHANNEL>] [--item <N>] <ARGUMENTS>..."
  run_bin -0 team answer --help=full
  assert_contains "$output" "(T<n> | team) <id> <message id>, or <message id> with --item"
}

@test "the answered and the resumed logged with it are pushed to origin at once, in one commit" {
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  local team_origin tip
  team_origin=$(hold_lease home-pc)
  tip=$(git -C "${team_origin:?}" rev-parse dev)
  run_bin -0 --separate-stderr team answer T7 sign-in 1564000000000000001
  assert_equal "$output" $'Five a minute.\n\n  Keep "ten an hour" for the API, `not` the site.  '
  assert_equal "$stderr" ""
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev^)" "$tip"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: ledger T7 answered resumed"
  assert_equal "$(git -C "${team_origin:?}" diff-tree -r --no-commit-id --name-only dev)" "ledger.jsonl"
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | tail -n 2 | jq -r .event)" "answered
resumed"
}

# An ask of the team's own, which no task owns: team ask team <id> posts it in #coordinator and
# opens it as an ask on the list, with no asked event.
team_asked() {
  scan_registry
  inbox_guild_kept
  printf 'Which cache does the team keep?\n' >"$BATS_TEST_TMPDIR/q.md"
  run_bin -0 team ask team "$1" --file "$BATS_TEST_TMPDIR/q.md"
}

# The ledger's events after the team's ask, without their ts.
logged_after_team_ask() {
  tail -n +"$(($(grep -n '"event":"item-surfaced"' "$TEAM_HOME/ledger.jsonl" | tail -n 1 | cut -d: -f1) + 1))" "$TEAM_HOME/ledger.jsonl" | jq -c 'del(.ts, .v, .writer, .prev)'
}

@test "an ask of the team's own is answered by its id from #coordinator, closed as answered with the message, and leaves the inbox" {
  team_asked sign-in
  run_bin -0 team inbox
  assert_contains "$(waiting_items_shown)" "Which cache does the team keep?"
  message "$COORDINATOR" 1564000000000000020 757 "Five a minute."
  run_bin -0 --separate-stderr team answer team sign-in 1564000000000000020
  assert_equal "$output" "Five a minute."
  assert_equal "$stderr" ""
  assert_equal "$(logged_after_team_ask | jq -r 'select(.event == "item-closed") | [.task, .event, .reason, .message.id, .answer] | join(" | ")')" \
    "team | item-closed | answered | 1564000000000000020 | Five a minute."
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c "Which cache does the team keep")" 0
  # The same command run again answers as the first run did and logs nothing.
  local before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team answer team sign-in 1564000000000000020
  assert_equal "$output" "Five a minute."
  assert_equal "$stderr" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
  # An ask answered is answered once: another message is refused.
  message "$COORDINATOR" 1564000000000000023 757 "Six a minute."
  run_bin -1 --separate-stderr team answer team sign-in 1564000000000000023
  assert_equal "$stderr" "team has no open ask sign-in; its asks: none"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "an ask of the team's own is answered from a thread under #assistant with --channel" {
  team_asked sign-in
  rm "$discord"/message-*.json
  channel "$ASSISTANT_THREAD" "$ASSISTANT"
  message "$ASSISTANT_THREAD" 1564000000000000021 757 "Ten an hour."
  run_bin -0 --separate-stderr team answer team sign-in 1564000000000000021 --channel "$ASSISTANT_THREAD"
  assert_equal "$output" "Ten an hour."
  assert_equal "$stderr" ""
  assert_equal "$(logged_after_team_ask | jq -r 'select(.event == "item-closed") | [.reason, .message.id] | join(" ")')" "answered 1564000000000000021"
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c "Which cache does the team keep")" 0
}

@test "an answer to an ask of the team's own is refused, logging nothing, for an ask it never made, a message not Daniel's and one older than the ask" {
  team_asked sign-in
  message "$COORDINATOR" 1564000000000000020 757 "Five a minute."
  run_bin -1 --separate-stderr team answer team other 1564000000000000020
  assert_equal "$stderr" "team has no open ask other; its asks: sign-in"
  message "$COORDINATOR" 1564000000000000022 999 "Five a minute."
  run_bin -1 --separate-stderr team answer team sign-in 1564000000000000022
  assert_equal "$stderr" "message 1564000000000000022 is not Daniel's: its author is daniel (999)"
  message "$COORDINATOR" 1560000000000000001 757 "Old."
  run_bin -1 --separate-stderr team answer team sign-in 1560000000000000001
  local question
  question=$(jq -r 'select(.event == "item-opened" and .key == "ask sign-in") | .where | ltrimstr("Discord ")' "$TEAM_HOME/ledger.jsonl")
  assert_equal "$stderr" "message 1560000000000000001 was sent before the team's question sign-in (message $question)"
  assert_equal "$(logged_after_team_ask | jq -r 'select(.event == "item-closed") | .item')" ""
}

@test "an ask of the team's own is answered by its number, as by its id, closed as answered with the message and the answer's text" {
  team_asked sign-in
  run_bin -0 team inbox --json
  local n
  n=$(jq -r '.items[] | select(.name | startswith("note team ")) | .number' <<<"$output")
  message "$COORDINATOR" 1564000000000000020 757 "$n Five a minute."
  run_bin -0 --separate-stderr team answer --item "$n" 1564000000000000020
  assert_equal "$output" "$n Five a minute."
  assert_equal "$stderr" ""
  assert_equal "$(logged_after_team_ask | jq -r 'select(.event == "item-closed") | [.task, .event, .reason, .message.id, .answer] | join(" | ")')" \
    "team | item-closed | answered | 1564000000000000020 | $n Five a minute."
  TEAM_HOME=$TEAM_HOME run "$REPO_ROOT/bin/team-log" --check
  assert_equal "$status" 0
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c "Which cache does the team keep")" 0
  # The same command run again answers as the first run did, from the message read again, and logs
  # nothing, though the number is no longer listed.
  local before read_before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  read_before=$(reads | wc -l)
  run_bin -0 --separate-stderr team answer --item "$n" 1564000000000000020
  assert_equal "$output" "$n Five a minute."
  assert_equal "$stderr" ""
  assert_equal "$(reads | wc -l)" "$((read_before + 1))"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
}

@test "an answer by number to an ask of the team's own, sent again after its number came to name another ask of the team's, is the first answer, and the other ask stands" {
  team_asked sign-in
  run_bin -0 team inbox --json
  local n
  n=$(jq -r '.items[] | select(.name | startswith("note team ")) | .number' <<<"$output")
  message "$COORDINATOR" 1564000000000000020 757 "$n Five a minute."
  run_bin -0 team answer --item "$n" 1564000000000000020
  team_asked colour
  run_bin -0 team inbox --json
  # shellcheck disable=SC2031 # output is set by bats' run
  assert_equal "$(jq -r '.items[] | select(.name | startswith("note team ")) | .number' <<<"$output")" "$n"
  local before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team answer --item "$n" 1564000000000000020
  assert_equal "$output" "$n Five a minute."
  assert_equal "$stderr" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -0 team inbox --item "$n"
  assert_contains "$output" "note team "
}

@test "an answer to an ask of the team's own, sent again after the team asked the same id anew, is the first answer by its number and by its id, and the newer ask stands" {
  team_asked retention
  run_bin -0 team inbox --json
  local n
  n=$(jq -r '.items[] | select(.name | startswith("note team ")) | .number' <<<"$output")
  message "$COORDINATOR" 1564000000000000020 757 "$n Five a minute."
  run_bin -0 team answer --item "$n" 1564000000000000020
  team_asked retention
  local before
  before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 --separate-stderr team answer --item "$n" 1564000000000000020
  assert_equal "$output" "$n Five a minute."
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team answer team retention 1564000000000000020
  assert_equal "$output" "$n Five a minute."
  assert_equal "$stderr" ""
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$before"
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c "Which cache does the team keep")" 1
  message "$COORDINATOR" 1564000000000000023 757 "Six a minute."
  run_bin -0 --separate-stderr team answer team retention 1564000000000000023
  assert_equal "$output" "Six a minute."
  assert_equal "$(logged_after_team_ask | jq -r 'select(.event == "item-closed") | [.reason, .message.id] | join(" ")')" "answered 1564000000000000023"
}

@test "an ask of the team's own is not answered by a number its message does not name, as a task's ask is not, and nothing is logged" {
  team_asked sign-in
  run_bin -0 team inbox --json
  local n
  n=$(jq -r '.items[] | select(.name | startswith("note team ")) | .number' <<<"$output")
  local other=$((n + 1))
  message "$COORDINATOR" 1564000000000000020 757 "$other yes"
  run_bin -1 --separate-stderr team answer --item "$n" 1564000000000000020
  assert_equal "$stderr" "Discord message 1564000000000000020 names no item $n (it names $other); log it with team answer team sign-in 1564000000000000020 if it answers that ask"
  assert_equal "$(logged_after_team_ask | jq -r 'select(.event == "item-closed") | .event')" ""
}

@test "a note of a task's, or of the team's that is no ask of its own, is refused by its number with no team form, nothing read or logged" {
  local end=" | review 2026-10-04 | added 2026-10-01T10:00:00Z"
  local task_note="- ask T9 Open it? | 1563000000000000045$end"
  run_bin -0 team owe import --list coordinator "$task_note"
  local id
  id=$(printf '%s' "${task_note#- }" | sha256sum | cut -c1-6)
  run_bin -0 team inbox --json
  local n
  # shellcheck disable=SC2031 # output is set by bats' run
  n=$(jq -r --arg name "note T9 $id" '.items[] | select(.name == $name) | .number' <<<"$output")
  message "$COORDINATOR" 1564000000000000020 757 "$n yes"
  run_bin -1 --separate-stderr team answer --item "$n" 1564000000000000020
  assert_equal "$stderr" "item $n is the coordinator's ask $id, a request with no asked, which no answer is logged for by number: act on the answer, then team owe done $id"
  assert_equal "$(reads)" ""
}
