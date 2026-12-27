# The fake Discord of the thread archiving tests (bin/lib/threads.sh), loaded after helpers/common
# by their files, once sandbox has run: threads_discord makes it. The scripts' own reads go through
# the curl stub, and the archives they ask of team conversation archive through the test's door to
# the stub Discord (discord_stub), the two sharing the fixture directory DISCORD_DIR, the stub
# Discord's DISCORD_STUB_DIR, so a thread the door archives reads as archived to the curl stub.
#   GET channels/<id>             answers $DISCORD_DIR/channel-<id>.json (404 without one);
#                                 #coordinator's names the guild, GUILD.
#   GET users/@me                 the bot's user, BOT, which owns each thread the thread helper
#                                 makes unless told another owner.
#   GET guilds/GUILD/threads/active
#                                 {threads: [...]}, each channel file of a thread (type 11) not
#                                 archived, as Discord lists them, in no order.
#   anything else                 fails as curl -f does on a 404.
# The stub Discord archives a thread on PATCH channels/<id> (tests/helpers/discord-stub says how),
# adding its id to $DISCORD_DIR/archived, refusing it with a 403 once $DISCORD_DIR/refuse-<id>
# exists, and answering once with a 429 (retry-after: 0) while $DISCORD_DIR/limit-<id> exists.

COORDINATOR=1562486564871995482
INTERVIEW=1565336720998928556
ASSISTANT=1570965039278596199
# Fixture ids, padded: the guild and the bot's user.
GUILD=1561000000000000001
BOT=1561000000000000002

threads_discord() {
  discord_stub
  export DISCORD_DIR=$DISCORD_STUB_DIR
  export TEAM_ASSISTANT_CHANNEL=$ASSISTANT TEAM_INTERVIEW_CHANNEL=$INTERVIEW
  # The stub's quoted heredoc expands nothing of this file, so it reads the ids from its
  # environment.
  export THREADS_GUILD=$GUILD THREADS_BOT=$BOT
  jq -n --arg id "$COORDINATOR" --arg g "$GUILD" '{id: $id, type: 0, guild_id: $g}' >"$DISCORD_DIR/channel-$COORDINATOR.json"
  stub_script curl <<'EOF'
url=${*: -1} method=GET headers='' args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case ${args[i]} in
    -X) method=${args[i + 1]} ;;
    -D) headers=${args[i + 1]} ;;
  esac
done
cat >/dev/null
fail() {
  [[ -z $headers ]] || printf 'HTTP/2 %s\r\n' "$1" >"$headers"
  echo "curl: (22) The requested URL returned error: $1" >&2
  exit 22
}
api=https://discord.com/api/v10
if [[ $method == GET && $url =~ ^$api/channels/([0-9]+)$ && -f $DISCORD_DIR/channel-${BASH_REMATCH[1]}.json ]]; then
  cat "$DISCORD_DIR/channel-${BASH_REMATCH[1]}.json"
elif [[ $method == GET && $url == "$api/users/@me" ]]; then
  jq -n --arg id "$THREADS_BOT" '{id: $id, bot: true}'
elif [[ $method == GET && $url == "$api/guilds/$THREADS_GUILD/threads/active" ]]; then
  jq -s '{threads: map(select(.type == 11 and .thread_metadata.archived != true)), members: []}' "$DISCORD_DIR"/channel-*.json
else
  fail 404
fi
EOF
}

# The Discord id of a moment <seconds> ago, made at that moment, its low bits <n> (0 to 4194303) so
# two of one moment differ: snowflake <seconds ago> [<n>]
snowflake() {
  echo $((((($(date +%s) - $1) * 1000 - 1420070400000) << 22) + ${2:-0}))
}

# A public thread <id> under <parent>, named <name>, whose last message was sent <seconds> ago, or
# with none when <seconds> is -, opened by the user <owner> (the bot, BOT, when not given):
# thread <id> <parent> <name> <seconds ago> [<owner>]
thread() {
  local last=null
  [[ $4 == - ]] || last="\"$(snowflake "$4" 7)\""
  jq -n --arg id "$1" --arg p "$2" --arg name "$3" --argjson last "$last" --arg g "$GUILD" --arg owner "${5:-$BOT}" \
    '{id: $id, type: 11, guild_id: $g, parent_id: $p, owner_id: $owner, name: $name, last_message_id: $last,
      thread_metadata: {archived: false, auto_archive_duration: 1440, locked: false}}' >"$DISCORD_DIR/channel-$1.json"
}

# The ids of the threads archived, in the order they were: archived_threads
archived_threads() {
  cat "$DISCORD_DIR/archived" 2>/dev/null || true
}

# What teamd's inbox answers team inbox --json with, which thread_waiting (bin/lib/threads.sh)
# reads, through a team of the test's own (TEAM_CLI) that prints it and hands every other command
# to the test's team: <items> and <owes> in teamd's shapes (JSON lists, empty when not given; an
# item {number, task, line, rule, unblocks, ...}, an owe {task, line}), an item with no number
# taking its n: waiting <items> [<owes>]. Without it, team inbox --json is teamd's own, which runs
# bin/lib/inbox-rules on the ledger.
waiting() {
  inbox_team
  rm -f "$BATS_TEST_TMPDIR/inbox-team/fails"
  jq -n --argjson items "${1:-[]}" --argjson owes "${2:-[]}" '{as_of: "2026-11-15T12:00:00Z", failure: null,
    items: [$items[] | .number = (.number // .n)], owes: $owes, withdrawals: [], ranking: null, posted: null}' \
    >"$BATS_TEST_TMPDIR/inbox-team/inbox.json"
}

# The same team, whose team inbox --json fails as one that cannot reach teamd does (exit 75, "team
# inbox: <why>" on stderr), or, with --stale, answers with the inbox's rules last failing for <why>,
# its derived items as of 2026-11-15T12:00:00Z: waiting_unread [--stale] <why>
waiting_unread() {
  inbox_team
  if [[ $1 == --stale ]]; then
    rm -f "$BATS_TEST_TMPDIR/inbox-team/fails"
    jq -n --arg why "$2" '{as_of: "2026-11-15T12:00:00Z", failure: $why, items: [], owes: [], withdrawals: [],
      ranking: null, posted: null}' >"$BATS_TEST_TMPDIR/inbox-team/inbox.json"
  else
    echo "team inbox: $1" >"$BATS_TEST_TMPDIR/inbox-team/fails"
  fi
}

# Make TEAM_CLI the team of waiting and waiting_unread, once a test, over the test's own.
inbox_team() {
  local dir=$BATS_TEST_TMPDIR/inbox-team
  [[ ! -x $dir/team ]] || return 0
  mkdir -p "$dir"
  {
    echo '#!/usr/bin/env bash'
    printf 'dir=%q team=%q\n' "$dir" "$TEAM_CLI"
    cat <<'EOF'
if [[ $* == "inbox --json" ]]; then
  if [[ -f $dir/fails ]]; then
    cat "$dir/fails" >&2
    exit 75
  fi
  exec cat "$dir/inbox.json"
fi
exec "$team" "$@"
EOF
  } >"$dir/team"
  chmod +x "$dir/team"
  export TEAM_CLI=$dir/team
}
