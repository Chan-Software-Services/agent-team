# A fake Discord for the bash scripts' own bot-token read of a channel, for the tests of every
# script that makes one: `load helpers/inbox`, then call inbox_discord after the test's own curl
# stub, if it has one. Every post goes through the door to the stub Discord (discord_stub) instead.
#
# inbox_discord writes $STUB_FIXTURES/inbox.sh, which answers that call and exits, and returns at
# once for any other call. A curl stub of the test's own sources it first, with the line
#   [[ ! -f $STUB_FIXTURES/inbox.sh ]] || source "$STUB_FIXTURES/inbox.sh"
# and without one, inbox_discord installs a curl stub that fails every other call as curl -f does
# on a 404. The fake answers GET channels/<c> with {id: <c>, guild_id: <INBOX_GUILD>}.
# Each call is a line "GET channels/<c>" in $STUB_FIXTURES/inbox/calls. With
# $STUB_FIXTURES/inbox/fail holding a status, every one of them fails with it.
# shellcheck shell=bash

INBOX_GUILD=1560000000000000000

inbox_discord() {
  mkdir -p "$STUB_FIXTURES/inbox"
  cat >"$STUB_FIXTURES/inbox.sh" <<'EOF'
if [[ " $* " != *' -X '* && ${*: -1} =~ ^https://discord\.com/api/v10/channels/([0-9]+)$ ]]; then
  inbox_channel=${BASH_REMATCH[1]}
  echo "GET channels/$inbox_channel" >>"$STUB_FIXTURES/inbox/calls"
  if [[ -s $STUB_FIXTURES/inbox/fail ]]; then
    echo "curl: (22) The requested URL returned error: $(<"$STUB_FIXTURES/inbox/fail")" >&2
    exit 22
  fi
  jq -n --arg c "$inbox_channel" '{id: $c, guild_id: "1560000000000000000", type: 0}'
  exit 0
fi
EOF
  [[ -f $STUB_FIXTURES/curl.sh || -f $STUB_FIXTURES/curl.out || -f $STUB_FIXTURES/curl.status ]] ||
    stub_script curl <<'EOF'
source "$STUB_FIXTURES/inbox.sh"
echo "curl: (22) The requested URL returned error: 404" >&2
exit 22
EOF
}

# The waiting list as teamd last wrote it, the team home's waiting.md.
waiting_shown() {
  cat "$TEAM_HOME/waiting.md"
}

# The list's lines but its title: the items and section headings and the standing word lines.
waiting_items_shown() {
  waiting_shown | sed '1d'
}

# The latest post of team inbox --post, its messages' contents joined by newlines, as the stub
# Discord (discord_stub) holds the messages the ledger's latest inbox-posted names.
posted_shown() {
  local id
  jq -nr '[inputs | select(.event == "inbox-posted")] | last | .messages[]?.id' "$TEAM_HOME/ledger.jsonl" |
    while read -r id; do
      jq -r .content "$DISCORD_STUB_DIR"/message-*-"$id".json
    done
}

# The latest post's health line, none when it has none.
inbox_health_shown() {
  posted_shown | sed -nE '/^(-# Health|\*\*Health\*\*): /p'
}

# The calls to the fake Discord, one "<method> <path>" per line.
inbox_calls() {
  cat "$STUB_FIXTURES/inbox/calls" 2>/dev/null || true
}

# The heartbeat's alerts in #coordinator, in the order they were posted, each as the stub Discord
# now holds it ({id, content}), one JSON object per line.
alerts_shown() {
  local id
  for id in $(door_alert_ids); do jq -c '{id, content}' "$DISCORD_STUB_DIR/message-$DOOR_COORDINATOR-$id.json"; done
}

# #coordinator's guild kept in inbox.json, which team inbox --post and bin/lib/inbox-rules read for
# their links, so they call Discord for nothing.
inbox_guild_kept() {
  mkdir -p "$HOME/.local/state/agent-team"
  jq -n --arg guild "$INBOX_GUILD" '{channel: "1562486564871995482", guild: $guild}' \
    >"$HOME/.local/state/agent-team/inbox.json"
}

# Make the team home's waiting.md a directory, so teamd cannot write the list.
waiting_unwritable() {
  rm -f "$TEAM_HOME/waiting.md"
  mkdir "$TEAM_HOME/waiting.md"
}

# The notices teamd posts (team notice judge: the heartbeat's alerts, the offline and login-refused
# notices) go through the test's door to the stub Discord (discord_stub, called first in the test's
# own shell), whose #coordinator these read.
DOOR_COORDINATOR=1562486564871995482

# The ids of the bot's messages in #coordinator on the stub Discord, one per line, oldest first.
door_alert_ids() {
  [[ -d ${DISCORD_STUB_DIR:-} ]] || return 0
  find "$DISCORD_STUB_DIR" -maxdepth 1 -name "message-$DOOR_COORDINATOR-*.json" -print0 |
    xargs -0r jq -r 'select(.author.bot == true) | .id' | sort -n
}

# The texts of the bot's messages in #coordinator on the stub Discord, one per line, oldest first,
# each as it stands now (an edit replaces its text).
door_alerts() {
  local id
  for id in $(door_alert_ids); do jq -r .content "$DISCORD_STUB_DIR/message-$DOOR_COORDINATOR-$id.json"; done
}

# The stub Discord's calls, one "<method> <path>" per line, in order.
door_calls() {
  [[ ! -e ${DISCORD_STUB_DIR:-}/calls.jsonl ]] || jq -r '"\(.method) \(.path)"' "$DISCORD_STUB_DIR/calls.jsonl"
}

# door_message <id> <text>: a message of the bot's, <id> in #coordinator on the stub Discord, saying
# <text>, as an alert an earlier run posted.
door_message() {
  jq -n --arg id "$1" --arg c "$DOOR_COORDINATOR" --arg text "$2" \
    '{id: $id, channel_id: $c, content: $text, author: {id: "1561000000000000002", username: "team-bot", bot: true}}' \
    >"$DISCORD_STUB_DIR/message-$DOOR_COORDINATOR-$1.json"
}

# door_refuses <POST | PATCH> [<message>]: the stub Discord answers every post to #coordinator (or
# edit of <message>) with a 503 until door_answers.
door_refuses() {
  local path=channels_${DOOR_COORDINATOR}_messages
  [[ -z ${2:-} ]] || path+=_$2
  jq -n '{status: 503, body: {message: "Service Unavailable", code: 0}, keep: true}' \
    >"$DISCORD_STUB_DIR/answer-$1-$path.json"
}

# door_answers: the stub Discord answers by its rules again, after door_refuses.
door_answers() {
  rm -f "$DISCORD_STUB_DIR"/answer-*-channels_"$DOOR_COORDINATOR"_messages*.json
}

# The posts teamd claimed in the ledger, the key of each on its own line: it claims a post before it
# asks the door for it, so none here is none tried, whether or not a door ran.
post_claims() {
  jq -r 'select(.event == "effect-claimed" and .effect == "door-post") | .key' "$TEAM_HOME/ledger.jsonl"
}

# The bodies of the stub Discord's <METHOD> calls, one JSON object per line, in order.
door_bodies() {
  [[ ! -e ${DISCORD_STUB_DIR:-}/calls.jsonl ]] || jq -c --arg method "$1" 'select(.method == $method) | .body' "$DISCORD_STUB_DIR/calls.jsonl"
}
