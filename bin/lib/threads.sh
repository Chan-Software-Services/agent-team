# The archiving of the Discord threads the team makes, sourced after team.sh by team-thread,
# team-close and team-assistant:
#
#   # shellcheck source=bin/lib/threads.sh
#   source "$TEAM_LIB/threads.sh"
#
# Discord no longer archives a thread on its auto_archive_duration, which now says only how long a
# quiet thread stays in the channel list, so the team archives its own threads once their work is
# done, under one rule: a thread is archived only when the inbox teamd keeps (the list waiting.md
# shows, its owed replies included) names nothing of it and its last message is at
# least a day old. An archived thread stays readable and searchable, and a new message opens it
# again. It provides:
#   THREAD_QUIET_SECONDS    how old a thread's last message must be before it is archived: a day.
#   THREAD_FENCE            what a machine that is fenced or lost the lease does not do here, for
#                           lease_refusal: "archives no thread; the coordinator on the holder does."
#   THREAD_LATER            what becomes of a thread kept in view: "the heartbeat archives it once
#                           the rule allows (team-thread archive)".
#   thread_waiting          reads team inbox --json's items and owed replies into THREAD_WAITING,
#                           one JSON list; fails, saying why on stderr, when teamd cannot answer,
#                           or the rules it keeps the list by last failed ("what waits on Daniel
#                           may have changed since the list was kept: the derived items are as of
#                           <time>: <why>"). So nothing is archived on a list that cannot be
#                           known, or may be stale.
#   thread_hold <thread> <task or ""> <last message id or "">
#                           prints why the thread stays in view, or fails when the rule archives
#                           it: "item <n> of waiting.md waits on Daniel in it" for an item of its
#                           task (a task's thread) or one holding its id as a whole run of digits
#                           (a thread, a where, a link), "a reply owed to Daniel in waiting.md is
#                           of it" for an owed reply so, or "its last message is <n> h old, under
#                           a day", the age read from the message's id (the thread's own, the time
#                           it was made, with none). Reads THREAD_WAITING.
#   thread_read <thread>    prints Discord's channel object of the thread.
#   thread_bot              prints the bot's user id (GET users/@me), the owner_id of each thread
#                           the team opens; fails with the reason on stderr.
#   thread_settle <thread> <task or ""> [<channel JSON>]
#                           archives one thread whose work is done when the rule allows it now:
#                           prints "archived", or "archived already" when Discord has it so, and
#                           succeeds; else prints why it stays in view and fails: the fence's
#                           refusal (lease_refusal, THREAD_FENCE), or, each followed by
#                           "; THREAD_LATER", no token, a thread Discord could not read
#                           ("Discord could not be read: <why>"), an inbox thread_waiting
#                           refuses, thread_hold's why, or "the archive was not done: <why>",
#                           the last line team conversation archive said.
#                           Reads the thread from Discord unless <channel JSON> is given, and
#                           archives it through team conversation archive (bin/team: teamd has
#                           door-discord archive it), which checks the fence again.
# Each read of Discord goes through discord_api with a 20 s limit; the callers check the fence
# (lease_refusal) before any of them, as thread_settle does itself.

# shellcheck shell=bash
# shellcheck disable=SC2034 # read by the scripts that source this file
THREAD_QUIET_SECONDS=86400
THREAD_CALL_SECONDS=20
THREAD_FENCE="archives no thread; the coordinator on the holder does."
THREAD_LATER="the heartbeat archives it once the rule allows (team-thread archive)"

thread_waiting() {
  local read
  if ! read=$(TEAM_HOME=$TEAM_HOME "$(dirname "$TEAM_LIB")/team" inbox --json 2>&1 </dev/null); then
    echo "team inbox could not be read, so what waits on Daniel is not known: $(grep -m 1 . <<<"$read" | sed -E 's/^team inbox: //' || echo "it printed nothing")" >&2
    return 1
  fi
  if ! read=$(jq -c 'select(type == "object" and (.items | type) == "array")
    | if .failure != null then "the derived items are as of \(.as_of): \(.failure)"
      else [.items[] | {item: (. + {n: .number})}] + [(.owes // [])[] | {owed: .}] end' <<<"$read" 2>/dev/null) ||
    [[ -z $read ]]; then
    echo "team inbox --json printed no inbox, so what waits on Daniel is not known" >&2
    return 1
  fi
  if [[ $read != \[* ]]; then
    echo "what waits on Daniel may have changed since the list was kept: $(jq -r . <<<"$read")" >&2
    return 1
  fi
  THREAD_WAITING=$read
}

thread_hold() {
  local thread=$1 task=$2 last=${3:-$1} why age
  [[ $thread =~ ^[1-9][0-9]{0,18}$ ]] || {
    echo "its id $thread is no Discord id"
    return 0
  }
  why=$(jq -r --arg id "$thread" --arg task "$task" '
    def names: ($task != "" and .task? == $task)
      or any(.. | strings; test("(^|[^0-9])" + $id + "([^0-9]|$)"));
    [(.[] | select(.item and (.item | names)) | "item \(.item.n) of waiting.md waits on Daniel in it"),
      (.[] | select(.owed and (.owed | names)) | "a reply owed to Daniel in waiting.md is of it")]
    | first // empty' <<<"$THREAD_WAITING" 2>/dev/null) || why="the inbox's list cannot be read"
  if [[ -n $why ]]; then
    echo "$why"
    return 0
  fi
  [[ $last =~ ^[1-9][0-9]{0,18}$ ]] || last=$thread
  age=$(($(date +%s) - ((last >> 22) / 1000 + 1420070400)))
  ((age >= THREAD_QUIET_SECONDS)) && return 1
  echo "its last message is $((age / 3600)) h old, under a day"
}

thread_read() {
  discord_api "channels/$1" --max-time "$THREAD_CALL_SECONDS"
}

thread_bot() {
  local id
  id=$(discord_api users/@me --max-time "$THREAD_CALL_SECONDS" | jq -r 'objects | .id | strings | select(test("^[0-9]+$"))') &&
    [[ -n $id ]] || {
    echo "Discord named no user for the bot" >&2
    return 1
  }
  echo "$id"
}

thread_settle() {
  local id=$1 task=$2 channel=${3:-} why error
  if why=$(lease_refusal "$THREAD_FENCE"); then
    echo "$why"
    return 1
  fi
  if ! discord_token >/dev/null; then
    echo "no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env; $THREAD_LATER"
    return 1
  fi
  error=$(team_mktemp)
  if [[ -z $channel ]] && ! channel=$(thread_read "$id" 2>"$error"); then
    channel=''
  fi
  if ! jq -e '.thread_metadata | type == "object"' <<<"$channel" >/dev/null 2>&1; then
    why="Discord could not be read: $(grep -m 1 . "$error" || echo "its answer is no thread"); $THREAD_LATER"
  elif jq -e '.thread_metadata.archived == true' <<<"$channel" >/dev/null; then
    team_tmp_rm "$error"
    echo "archived already"
    return 0
  elif ! thread_waiting 2>"$error"; then
    why="$(<"$error"); $THREAD_LATER"
  elif why=$(thread_hold "$id" "$task" "$(jq -r '.last_message_id // empty | tostring' <<<"$channel")"); then
    why="$why; $THREAD_LATER"
  elif TEAM_HOME=$TEAM_HOME "$(dirname "$TEAM_LIB")/team" conversation archive "$id" >/dev/null 2>"$error"; then
    team_tmp_rm "$error"
    echo "archived"
    return 0
  else
    why="the archive was not done: $(grep . "$error" | tail -n 1 || echo "no reason given"); $THREAD_LATER"
  fi
  team_tmp_rm "$error"
  echo "$why"
  return 1
}
