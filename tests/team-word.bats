#!/usr/bin/env bats
# team word read: Daniel's word read back through teamd's verifier and the test's door-discord, in
# the places its kind counts in (the verifier's table, team_model::verify::ReadKind's), and refused
# in every other place.

load helpers/common

COORDINATOR=1562486564871995482
THREAD=1563000000000000000
ASSISTANT=1570965039278596199
TOPIC=1565336720998928556
ELSEWHERE=1999

setup() {
  sandbox
  discord_stub
  opened_task T14
}

# Read message <id> as a word of <kind>, expecting <status>: read <status> <id> <kind> [<team word
# read option>...]
read_word() {
  run_bin "-$1" team word read "$2" --kind "$3" "${@:4}"
}

@test "a word of a kind that counts in the task's conversation or #coordinator reads there, and nowhere else, nor in a place named" {
  local kind id=1579500000000000000
  for kind in merge plan script-yes lift schedule; do
    daniel_said $((id += 1)) "$THREAD"
    read_word 0 "$id" "$kind" --task T14
    assert_equal "$(jq -r '[.place, .channel, .who, .message.id] | join(" ")' <<<"$output")" \
      "the task's thread $THREAD $THREAD daniel (757) $id"
    daniel_said $((id += 1)) "$COORDINATOR"
    read_word 0 "$id" "$kind" --task T14
    assert_equal "$(jq -r .channel <<<"$output")" "$COORDINATOR"
    daniel_said $((id += 1)) "$ELSEWHERE"
    read_word 1 "$id" "$kind" --task T14
    assert_equal "$output" "message $id is not in the task's conversation or #coordinator"
    read_word 1 "$id" "$kind" --task T14 --place "elsewhere $ELSEWHERE"
    assert_contains "$output" "counts only in the task's conversation or #coordinator, so no --place names another place for it"
  done
}

@test "a reseed word counts in the task's latest conversation or #coordinator, never in a place named" {
  daniel_said 1579500000000000101 "$THREAD"
  read_word 0 1579500000000000101 reseed --task T14
  daniel_said 1579500000000000102 "$ELSEWHERE"
  read_word 1 1579500000000000102 reseed --task T14
  assert_contains "$output" "message 1579500000000000102 is not in "
  read_word 1 1579500000000000102 reseed --task T14 --place "elsewhere $ELSEWHERE"
  assert_contains "$output" "a reseed word counts only in "
  assert_contains "$output" ", so no --place names another place for it"
}

@test "a giving back counts in #coordinator, the task's latest conversation or the channel its line names" {
  daniel_said 1579500000000000201 "$COORDINATOR"
  read_word 0 1579500000000000201 restore --task T14
  daniel_said 1579500000000000202 "$ELSEWHERE"
  read_word 1 1579500000000000202 restore --task T14
  assert_contains "$output" "message 1579500000000000202 is not in #coordinator"
  read_word 0 1579500000000000202 restore --task T14 --place "its channel $ELSEWHERE"
  assert_equal "$(jq -r .channel <<<"$output")" "$ELSEWHERE"
}

@test "an ops request counts in #coordinator or the task's latest conversation, and a place named of another role is refused" {
  daniel_said 1579500000000000301 "$COORDINATOR"
  read_word 0 1579500000000000301 ops --task T14
  daniel_said 1579500000000000302 "$THREAD"
  read_word 0 1579500000000000302 ops --task T14
  daniel_said 1579500000000000303 "$ELSEWHERE"
  read_word 1 1579500000000000303 ops --task T14 --place "elsewhere $ELSEWHERE"
  assert_contains "$output" "message 1579500000000000303 is in "
  assert_contains "$output" "and an ops request counts only in #coordinator or "
}

@test "a load check's request counts in #coordinator alone" {
  daniel_said 1579500000000000401 "$COORDINATOR"
  read_word 0 1579500000000000401 load-check --place "#coordinator $COORDINATOR"
  daniel_said 1579500000000000402 "$ASSISTANT"
  read_word 1 1579500000000000402 load-check --place "#assistant $ASSISTANT"
  assert_contains "$output" "and a load check's request counts only in #coordinator"
}

@test "a standing merge word counts in #coordinator alone, in no thread and in no place named" {
  daniel_said 1579500000000000411 "$COORDINATOR"
  read_word 0 1579500000000000411 delegate --task T14
  assert_equal "$(jq -r '.channel' <<<"$output")" "$COORDINATOR"
  daniel_said 1579500000000000412 "$THREAD"
  read_word 1 1579500000000000412 delegate --task T14
  assert_contains "$output" "message 1579500000000000412 is not in #coordinator"
  read_word 1 1579500000000000412 delegate --task T14 --place "elsewhere $ELSEWHERE"
  assert_contains "$output" "counts only in #coordinator, so no --place names another place for it"
}

@test "a topic's request and a production read's request count in #assistant alone" {
  local kind words id=1579500000000000500
  for kind in topic production-read; do
    words="a topic's request"
    [[ $kind == topic ]] || words="a production read's request"
    daniel_said $((id += 1)) "$ASSISTANT"
    read_word 0 "$id" "$kind" --place "#assistant $ASSISTANT"
    daniel_said $((id += 1)) "$COORDINATOR"
    read_word 1 "$id" "$kind" --place "#coordinator $COORDINATOR"
    assert_contains "$output" "and $words counts only in #assistant"
  done
}

@test "an optimize request counts in #coordinator and #assistant, and nowhere else" {
  daniel_said 1579500000000000551 "$COORDINATOR"
  read_word 0 1579500000000000551 optimize --place "#coordinator $COORDINATOR"
  daniel_said 1579500000000000552 "$ASSISTANT"
  read_word 0 1579500000000000552 optimize --place "#assistant $ASSISTANT"
  daniel_said 1579500000000000553 "$ELSEWHERE"
  read_word 1 1579500000000000553 optimize --place "elsewhere $ELSEWHERE"
  assert_contains "$output" "and an optimize request counts only in #assistant or a conversation under it, or #coordinator"
}

@test "Daniel's word to the assistant counts in #assistant or a topic's thread, and nowhere else" {
  daniel_said 1579500000000000601 "$ASSISTANT"
  read_word 0 1579500000000000601 assistant --place "#assistant $ASSISTANT"
  # A topic's thread is under the channel the interviews' threads are under too, so it counts as the
  # topic's with its task named, a topic whose latest interview thread it is.
  local thread=1565400000000000001
  opened_task T15 topic
  jq -cn --arg thread "$thread" '{ts: "2026-01-01T00:00:01Z", task: "T15", event: "interview-conversation", conversation: $thread}' >>"$TEAM_HOME/ledger.jsonl"
  jq -n --arg id "$thread" --arg parent "$TOPIC" '{id: $id, type: 11, parent_id: $parent}' >"$DISCORD_STUB_DIR/channel-$thread.json"
  daniel_said 1579500000000000602 "$thread"
  read_word 0 1579500000000000602 assistant --task T15 --place "the topic thread $thread"
  assert_equal "$(jq -r .place <<<"$output")" "the topic thread $thread"
  read_word 1 1579500000000000602 assistant --task T14 --place "the topic thread $thread"
  assert_equal "$output" "message 1579500000000000602 is in conversation $thread (an interview), and Daniel's word to the assistant counts only in #assistant or a conversation under it, or a topic's conversation"
  daniel_said 1579500000000000603 "$COORDINATOR"
  read_word 1 1579500000000000603 assistant --place "#coordinator $COORDINATOR"
  assert_contains "$output" "and Daniel's word to the assistant counts only in #assistant or a conversation under it, or a topic's conversation"
}

@test "--since a message bounds by its time, two of one second told apart by their ids, and --since a time as before, each judged after the read" {
  local word=1579500000000000702
  daniel_said "$word" "$COORDINATOR"
  # 1579500000000000701 and ...703 were sent in the word's own second, the one before it and the one
  # after.
  read_word 0 "$word" merge --task T14 --since 1579500000000000701
  read_word 1 "$word" merge --task T14 --since 1579500000000000703
  assert_equal "$output" "message $word was sent before message 1579500000000000703"
  read_word 0 "$word" merge --task T14 --since 2026-12-07T14:09:05Z
  read_word 1 "$word" merge --task T14 --since 2026-12-07T14:09:06Z
  assert_equal "$output" "message $word was sent before 2026-12-07T14:09:06Z"
  assert_equal "$(message_reads | grep -c "^$COORDINATOR $word\$")" 4
}
