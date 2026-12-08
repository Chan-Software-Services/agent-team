# Daniel's message asking for an ops launch, for the tests of every script that launches one
# (team-worker and team-load-check's ops form): `load helpers/ops-request` after helpers/common.
#
# ops_request [--author <id>] [--ago <seconds>] <channel> prints the link to a new message in
# <channel> on the stub Discord, by <id> (757, Daniel, by default), sent <seconds> ago (60 by
# default), whose id holds that time as Discord's ids do. The test calls discord_stub first, in its
# own shell (setup), since a command substitution keeps none of its exports; the script reads the
# message through team word read's door. Each message is $DISCORD_STUB_DIR/message-<c>-<m>.json, so
# a test may remove or rewrite one.
# shellcheck shell=bash

# The Discord channel #coordinator, as the library names it.
# shellcheck disable=SC2034 # read by the tests that load this helper
OPS_COORDINATOR=1562486564871995482

ops_request() {
  local author=757 ago=60 n ms id
  while [[ $1 == --* ]]; do
    case $1 in
      --author) author=$2 ;;
      --ago) ago=$2 ;;
    esac
    shift 2
  done
  # A Discord id holds the milliseconds since 2015-01-01 above its low 22 bits; the low bits keep
  # each message of the test its own id.
  n=$(($(cat "$DISCORD_STUB_DIR/ops-count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$DISCORD_STUB_DIR/ops-count"
  ms=$(($(date +%s%3N) - ago * 1000))
  id=$((((ms - 1420070400000) << 22) | n))
  jq -n --arg c "$1" --arg id "$id" --arg a "$author" \
    '{id: $id, channel_id: $c, content: "Please count the stalls.", author: {id: $a, username: "daniel"}}' \
    >"$DISCORD_STUB_DIR/message-$1-$id.json"
  echo "https://discord.com/channels/1560000000000000000/$1/$id"
}
