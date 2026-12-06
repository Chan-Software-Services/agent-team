#!/usr/bin/env bats
# team-inbox: what waits on Daniel, numbered, written from the ledger to the team home's waiting.md
# and waiting.json, and posted fresh in #coordinator with --post, with a fake Discord
# (tests/helpers/inbox.bash) for the guild's read, the post and the old Waiting on you message's
# retire.

load helpers/common
load helpers/inbox

STATE=inbox.json
# The line after the items saying how they are ranked.
RANKED="-# Ranked by what each answer unblocks: its task while that waits on it, the open tasks blocked on that task, the task's ready tickets and a PR to merge; ties oldest first."

# An opened event of task <task> titled <title>, as team-open logs it.
opened() {
  jq -nc --arg task "$1" --arg title "$2" '{ts: "2026-10-01T10:00:00Z", task: $task, event: "opened", project: "agent-team",
    path: "feature", type: "feat", title: $title, branch: "feat/\($task)", base: "dev", base_sha: "0123456", worktree: "/w/\($task)"}'
}

# Append the events given, one JSON object each, to the ledger, dated in order.
log_events() {
  local event
  for event; do jq -c '{ts: "2026-10-01T11:00:00Z"} + .' <<<"$event" >>"$TEAM_HOME/ledger.jsonl"; done
}

setup() {
  sandbox
  # The registry and the content scanner's values files, so a post gets past the scan.
  scan_registry
  inbox_discord
  state=$HOME/.local/state/agent-team/$STATE
}

# A ledger with something of every kind waiting, and as much that does not: T3's two open asks
# (one with its question's message, one logged by hand) and its settled one, T5's ask with no
# thread to link, T4's PR ready to merge, T6's in review, T8's approved, T9's interview, T10's
# finished one, and closed T11's ask.
waiting_ledger() {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"thread","discord_thread":"3333"}' \
    '{"task":"T3","event":"asked","id":"plan","text":"Approve the plan?\nThe rest of it.","discord_message":"1564000000000000003"}' \
    '{"task":"T3","event":"asked","id":"port","text":"Which port?"}' \
    '{"task":"T3","event":"asked","id":"name","text":"Which name?"}' \
    '{"task":"T3","event":"answered","id":"name","answer":"Kim"}'
  opened T5 "Five" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T5","event":"asked","id":"keep","text":"Keep it?"}'
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"thread","discord_thread":"4444"}' \
    '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  opened T6 "Six" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"6666666aaa"}'
  opened T8 "Eight" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T8","event":"pr","url":"https://github.com/owner/proj/pull/8","head":"8888888aaa"}' \
    '{"task":"T8","event":"review","head":"8888888aaa","verdict":"pass"}' \
    '{"task":"T8","event":"merge-approved","url":"https://github.com/owner/proj/pull/8/","discord_message":"1564000000000000008","head":"8888888aaa"}'
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"interview-thread","discord_thread":"9999"}'
  opened T10 "Ten" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T10","event":"interview-thread","discord_thread":"1010"}' \
    '{"task":"T10","event":"done","role":"planner","session":"abcd1234"}'
  opened T11 "Eleven" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T11","event":"asked","id":"gone","text":"Still there?"}' \
    '{"task":"T11","event":"closed","archive":[],"returned":[],"kept":[]}'
}

# The list's items in waiting.json, one "<n> <key>" per line.
numbers() {
  jq -r '.items[] | "\(.n) \(.key)"' "$TEAM_HOME/waiting.json"
}

# Record the list as posted with the items <filter> picks from waiting.json's (all by default), as
# team-inbox --post records a post.
posted_as() {
  jq --arg at 2026-10-01T12:00:00Z "$(printf '.posted = {at: $at, messages: ["1569000000000000009"], items: [.items[] | %s]}' "${1:-.}")" \
    "$TEAM_HOME/waiting.json" >"$BATS_TEST_TMPDIR/waiting.json"
  mv "$BATS_TEST_TMPDIR/waiting.json" "$TEAM_HOME/waiting.json"
}

@test "with nothing waiting it writes waiting.md and waiting.json, reads the guild once and keeps it, and calls Discord for nothing after" {
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "wrote waiting.md: 0 items"
  assert_equal "$stderr" ""
  assert_equal "$(inbox_calls)" "GET channels/1562486564871995482"
  # The resources and health lines are the post's alone.
  assert_equal "$(waiting_shown)" "**Waiting on you**
Nothing waits on you."
  # The file ends with its newline.
  [[ -z $(tail -c 1 "$TEAM_HOME/waiting.md") ]]
  assert_equal "$(jq -c . "$TEAM_HOME/waiting.json")" '{"schema":"team-waiting/1","items":[],"withdrawn":[],"owed":[],"posted":null}'
  assert_equal "$(jq -c . "$state")" "{\"channel\":\"1562486564871995482\",\"guild\":\"$INBOX_GUILD\"}"

  # The guild is kept, so the next run calls Discord for nothing.
  : >"$STUB_FIXTURES/inbox/calls"
  run_bin -0 team-inbox
  assert_equal "$output" "wrote waiting.md: 0 items"
  assert_equal "$(inbox_calls)" ""
}

@test "it numbers each open task's unsettled asks with their links, its PRs ready to merge and its interviews under way" {
  waiting_ledger
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "wrote waiting.md: 5 items"
  assert_equal "$stderr" ""
  # T4's PR, which holds its task and a merge, leads; the rest each hold a task, all asked at once.
  assert_equal "$(waiting_items_shown)" "- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)
- **3** T3 port: Which port? <#3333> - unblocks 1 (1 task)
- **4** T5 keep: Keep it? - unblocks 1 (1 task)
- **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
  # waiting.json holds each item, its number, key, start, what it unblocks and line, in the order
  # waiting.md shows them.
  assert_equal "$(jq -c '.items[0], .items[1], .items[4]' "$TEAM_HOME/waiting.json")" \
    "{\"n\":1,\"key\":\"pr https://github.com/owner/proj/pull/4\",\"kind\":\"pr\",\"task\":\"T4\",\"title\":\"Four\",\"url\":\"https://github.com/owner/proj/pull/4\",\"since\":\"2026-10-01T11:00:00Z\",\"unblocks\":{\"tasks\":1,\"tickets\":0,\"prs\":1},\"line\":\"- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)\"}
{\"n\":2,\"key\":\"ask T3 plan 2026-10-01T11:00:00Z\",\"kind\":\"ask\",\"task\":\"T3\",\"title\":\"Three\",\"id\":\"plan\",\"text\":\"Approve the plan?\",\"thread\":\"3333\",\"message\":\"1564000000000000003\",\"since\":\"2026-10-01T11:00:00Z\",\"unblocks\":{\"tasks\":1,\"tickets\":0,\"prs\":0},\"line\":\"- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)\"}
{\"n\":5,\"key\":\"interview T9 9999\",\"kind\":\"interview\",\"task\":\"T9\",\"title\":\"Nine\",\"thread\":\"9999\",\"since\":\"2026-10-01T11:00:00Z\",\"unblocks\":{\"tasks\":1,\"tickets\":0,\"prs\":0},\"line\":\"- **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)\"}"
  assert_equal "$(jq -r '.items[] | .line' "$TEAM_HOME/waiting.json")" "$(waiting_items_shown | grep '^- ')"

  # One item is "1 item".
  log_events '{"task":"T3","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T4","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T9","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team-inbox
  assert_equal "$output" "wrote waiting.md: 1 item"
}

@test "a walk under way is numbered as an interview is, by the thread it runs in, once, until it stops, and holds its task" {
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"thread","discord_thread":"9000"}' \
    '{"task":"T9","event":"interview-thread","discord_thread":"9999"}' \
    '{"task":"T9","event":"walk","state":"on","thread":"interview"}'
  opened T12 "Twelve" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T12","event":"thread","discord_thread":"1212"}' \
    '{"task":"T12","event":"walk","state":"on"}'
  opened T14 "Fourteen" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T14","event":"walk","state":"on"}'
  run_bin -0 team-inbox
  assert_equal "$output" "wrote waiting.md: 3 items"
  # An interview walk is no interview too, and a walk with no thread to link still shows.
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: walk under way <#9999> - unblocks 1 (1 task)
- **2** T12 Twelve: walk under way <#1212> - unblocks 1 (1 task)
- **3** T14 Fourteen: walk under way - unblocks 1 (1 task)
$RANKED"
  assert_equal "$(jq -c '.items[0] | {key, kind, thread}' "$TEAM_HOME/waiting.json")" \
    '{"key":"walk T9 2026-10-01T11:00:00Z","kind":"walk","thread":"9999"}'
  # --item names a walk by its task and thread, or its task alone with none.
  run_bin -0 team-inbox --item 1
  assert_equal "$output" "walk T9 9999"
  run_bin -0 team-inbox --item 3
  assert_equal "$output" "walk T14"
  # Stopped, an interview's thread goes back to being an interview, and a task's walk leaves the list.
  log_events '{"task":"T9","event":"walk","state":"off"}' '{"task":"T12","event":"walk","state":"off"}' \
    '{"task":"T14","event":"walk","state":"off"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
  # A walk left on ends with its task.
  log_events '{"task":"T12","event":"walk","state":"on"}' \
    '{"task":"T12","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
}

@test "an open topic is one item, topic under way in its thread, keyed as an interview and counting 0, from its interview-thread to its close" {
  jq -nc '{ts: "2026-10-01T10:00:00Z", task: "T12", event: "opened", project: "agent-team", path: "topic",
    type: "research", title: "Twelve", branch: "research/T12-twelve", base: "dev", base_sha: "0123456",
    worktree: "/w/T12", discord_message: "1564000000000000012", discord_channel: "1562486564871995482"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"interview-thread","discord_thread":"9999"}'
  # Before its thread, a topic waits on nothing.
  run_bin -0 team-inbox
  assert_equal "$output" "wrote waiting.md: 1 item"
  log_events '{"task":"T12","event":"interview-thread","discord_thread":"1212"}' \
    '{"task":"T12","event":"launch","role":"topic","session":"abcd1234","name":"T12-topic"}'
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "wrote waiting.md: 2 items"
  assert_equal "$stderr" ""
  # It holds no task, so it ranks after the interview that does.
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
- **2** T12 Twelve: topic under way <#1212> - unblocks 0
$RANKED"
  assert_equal "$(jq -c '.items[1]' "$TEAM_HOME/waiting.json")" \
    '{"n":2,"key":"interview T12 1212","kind":"interview","task":"T12","title":"Twelve","thread":"1212","topic":true,"since":"2026-10-01T11:00:00Z","unblocks":{"tasks":0,"tickets":0,"prs":0},"line":"- **2** T12 Twelve: topic under way <#1212> - unblocks 0"}'
  run_bin -0 team-inbox --item 2
  assert_equal "$output" "interview T12 1212"
  # A done of its session or of a planner ends no topic, as it ends an interview; its close does.
  log_events '{"task":"T12","event":"done","role":"topic","session":"abcd1234"}' \
    '{"task":"T12","event":"done","role":"planner","session":"abcd1234"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | sed -n 2p)" "- **2** T12 Twelve: topic under way <#1212> - unblocks 0"
  log_events '{"task":"T12","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
}

# The id team-current gives an item line: the first 6 hex digits of the sha256 of the line without
# its "- ".
item_id() {
  printf '%s' "${1#- }" | sha256sum | cut -c1-6
}

@test "current.md's ask lines are numbered items of the list, its owe lines are named after it, and --item names a note by its id" {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}'
  mkdir -p "$TEAM_HOME/tasks"
  local research="- ask - open a research task on Fable one-shots? | https://discord.com/channels/1/2/3"
  local domain="- ask T4 which domain for the docs site | ledger 2026-11-01T07:08:11Z"
  printf '%s\n' "# Current items" "$research" "- owe T4 the weekly report, mine to send | 1563000000000000045" \
    "- next T4 open the Node pin task | ledger 2026-11-01T07:08:11Z" "$domain" \
    "- owe - a reply on the docs budget | https://discord.com/channels/1/2/4" >"$TEAM_HOME/tasks/current.md"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$output" "wrote waiting.md: 3 items"
  # They hold no task the ledger knows, so they rank after its items, in current.md's order.
  assert_equal "$(waiting_items_shown)" "- **1** T3 a: A? - unblocks 1 (1 task)
- **2** open a research task on Fable one-shots? <https://discord.com/channels/1/2/3> - unblocks 0
- **3** T4 which domain for the docs site - unblocks 0
$RANKED
-# Owed you: T4 the weekly report, mine to send
-# Owed you: a reply on the docs budget <https://discord.com/channels/1/2/4>"
  assert_equal "$(jq -c '.items[1] | del(.line)' "$TEAM_HOME/waiting.json")" \
    "{\"n\":2,\"key\":\"note $(item_id "$research")\",\"kind\":\"note\",\"task\":\"-\",\"title\":null,\"id\":\"$(item_id "$research")\",\"text\":\"open a research task on Fable one-shots?\",\"where\":\"https://discord.com/channels/1/2/3\",\"list\":\"coordinator\",\"since\":null,\"unblocks\":{\"tasks\":0,\"tickets\":0,\"prs\":0}}"
  run_bin -0 team-inbox --item 3
  assert_equal "$output" "note T4 $(item_id "$domain")"

  # A current.md that cannot be read leaves its lines out, saying why.
  rm "$TEAM_HOME/tasks/current.md"
  mkdir "$TEAM_HOME/tasks/current.md"
  run_bin -0 --separate-stderr team-inbox
  assert_contains "$stderr" "team-inbox: leaves out the asks and owed replies of tasks/current.md, since it cannot be read: "
  assert_equal "$(waiting_items_shown)" "- **1** T3 a: A? - unblocks 1 (1 task)
$RANKED"
}

@test "both lists' asks and owed replies are listed, in either form, the assistant's marked Assistant:" {
  mkdir -p "$TEAM_HOME/tasks" "$TEAM_HOME/assistant"
  local end=" | review 2026-11-18 | added 2026-11-15T10:00:00Z"
  local old_ask="- ask - which domain for the docs site | https://discord.com/channels/1/2/3"
  local new_ask="- ask T4 open a research task on Fable one-shots? | 1563000000000000045$end"
  local until_owe="- owe - the merge news | https://github.com/owner/proj/pull/7 | until pr https://github.com/owner/proj/pull/7 merged | added 2026-11-15T10:00:00Z"
  local own_ask="- ask - which login to use for the docs host | https://discord.com/channels/1/9/3$end"
  local own_owe="- owe T4 the walkthrough of the DNS steps | 1563000000000000046"
  printf '%s\n' "# Current items" "$old_ask" "$new_ask" "$until_owe" \
    "- next T4 open the Node pin task | ledger 2026-11-01T07:08:11Z$end" \
    "- ask - a line of neither form | 1563000000000000045 | soon" >"$TEAM_HOME/tasks/current.md"
  printf '%s\n' "# Assistant items" "$own_ask" "$own_owe" "- owe - no added time | 1563000000000000047 | review 2026-11-18" \
    "- owe T4a a task that is none | 1563000000000000048$end" >"$TEAM_HOME/assistant/current.md"
  run_bin -0 --separate-stderr team-inbox
  # A line team-current reads as an item and this list cannot is left out, and named.
  assert_equal "$stderr" "team-inbox: leaves out 1 ask or owe line of tasks/current.md that is no item as team-current writes one ($(item_id "- ask - a line of neither form | 1563000000000000045 | soon")): team-current check --list coordinator says why
team-inbox: leaves out 2 ask or owe lines of assistant/current.md that are no item as team-current writes one ($(item_id "- owe - no added time | 1563000000000000047 | review 2026-11-18"), $(item_id "- owe T4a a task that is none | 1563000000000000048$end")): team-current check --list assistant says why"
  assert_equal "$output" "wrote waiting.md: 3 items"
  assert_equal "$(waiting_items_shown)" "- **1** which domain for the docs site <https://discord.com/channels/1/2/3> - unblocks 0
- **2** T4 open a research task on Fable one-shots? - unblocks 0
- **3** Assistant: which login to use for the docs host <https://discord.com/channels/1/9/3> - unblocks 0
$RANKED
-# Owed you: the merge news <https://github.com/owner/proj/pull/7>
-# Owed you: Assistant: T4 the walkthrough of the DNS steps"
  # The keys stay note <id>, and each names its list.
  assert_equal "$(jq -c '[.items[] | [.key, .list]]' "$TEAM_HOME/waiting.json")" \
    "[[\"note $(item_id "$old_ask")\",\"coordinator\"],[\"note $(item_id "$new_ask")\",\"coordinator\"],[\"note $(item_id "$own_ask")\",\"assistant\"]]"
  assert_equal "$(jq -c '[.owed[] | .list]' "$TEAM_HOME/waiting.json")" '["coordinator","assistant"]'
  # --item names the assistant's note with its list, and the coordinator's without.
  run_bin -0 team-inbox --item 3
  assert_equal "$output" "note - $(item_id "$own_ask") assistant"
  run_bin -0 team-inbox --item 1
  assert_equal "$output" "note - $(item_id "$old_ask")"
  # The assistant's list alone, with no coordinator's, is listed too; one that cannot be read is
  # left out, saying why, and the other still listed.
  rm "$TEAM_HOME/tasks/current.md"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "wrote waiting.md: 1 item"
  rm "$TEAM_HOME/assistant/current.md"
  mkdir "$TEAM_HOME/assistant/current.md"
  printf '%s\n' "# Current items" "$old_ask" >"$TEAM_HOME/tasks/current.md"
  run_bin -0 --separate-stderr team-inbox
  assert_contains "$stderr" "team-inbox: leaves out the asks and owed replies of assistant/current.md, since it cannot be read: "
  assert_equal "$(waiting_items_shown)" "- **1** which domain for the docs site <https://discord.com/channels/1/2/3> - unblocks 0
$RANKED"
}

# Task <task> of proj, opened at 09:00 in the worktree $BATS_TEST_TMPDIR/<task>, its task directory
# holding the tickets given as "<NN-slug> <blockers>" (None for none).
ticketed() {
  local wt=$BATS_TEST_TMPDIR/$1 spec
  mkdir -p "$wt/.scratch/task/tickets"
  jq -nc --arg task "$1" --arg wt "$wt" '{ts: "2026-10-01T09:00:00Z", task: $task, event: "opened", project: "proj",
    path: "feature", type: "feat", title: "Task \($task)", branch: "feat/\($task)", base: "main", base_sha: "0123456",
    worktree: $wt}' >>"$TEAM_HOME/ledger.jsonl"
  for spec in "${@:2}"; do
    printf '%s\n' "# ${spec%% *}" "" "Blocked by: ${spec#* }" >"$wt/.scratch/task/tickets/${spec%% *}.md"
  done
}

@test "the list is ranked by what each answer unblocks, ties oldest first, each line showing its count, and new items numbered in that order" {
  registry
  # T20's plan ask holds two ready tickets (03 waits on 01); T21's ask holds T23, blocked on T21;
  # T22's and T25's hold their tasks alone, T25's asked first; a launch went past T26's.
  ticketed T20 "01-a None" "02-b None" "03-c 01"
  log_events '{"ts":"2026-10-01T11:00:00Z","task":"T20","event":"asked","id":"plan","text":"Approve the plan?"}'
  ticketed T21
  log_events '{"ts":"2026-10-01T11:30:00Z","task":"T21","event":"asked","id":"a","text":"A?"}'
  ticketed T22
  log_events '{"ts":"2026-10-01T11:45:00Z","task":"T22","event":"asked","id":"b","text":"B?"}'
  ticketed T23
  log_events '{"ts":"2026-10-01T10:00:00Z","task":"T23","event":"blocked","cause":"task","on":"T21","reason":"needs T21 merged"}'
  ticketed T25
  log_events '{"ts":"2026-10-01T10:30:00Z","task":"T25","event":"asked","id":"c","text":"C?"}'
  ticketed T26 "01-a None"
  log_events '{"ts":"2026-10-01T10:15:00Z","task":"T26","event":"asked","id":"d","text":"D?"}' \
    "{\"ts\":\"2026-10-01T10:20:00Z\",\"task\":\"T26\",\"event\":\"launch\",\"role\":\"builder\",\"session\":\"s26\",\"worktree\":\"$BATS_TEST_TMPDIR/T26\",\"toolkits\":[],\"past_ask\":[\"d\"]}"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown)" "- **1** T20 plan: Approve the plan? - unblocks 3 (1 task, 2 tickets)
- **2** T21 a: A? - unblocks 2 (2 tasks)
- **3** T25 c: C? - unblocks 1 (1 task)
- **4** T22 b: B? - unblocks 1 (1 task)
- **5** T26 d: D? - unblocks 0
$RANKED"
  assert_equal "$(jq -c '.items[0] | {since, unblocks}' "$TEAM_HOME/waiting.json")" \
    '{"since":"2026-10-01T11:00:00Z","unblocks":{"tasks":1,"tickets":2,"prs":0}}'

  # Once T21's ask is answered and T20's 01 is done, T20 still leads; a number keeps its item.
  log_events '{"task":"T21","event":"answered","id":"a","answer":"yes"}' \
    '{"task":"T20","event":"ticket-done","ticket":"01","commits":["1f2f4a1"]}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | sed -n 1,2p)" "- **1** T20 plan: Approve the plan? - unblocks 3 (1 task, 2 tickets)
- **3** T25 c: C? - unblocks 1 (1 task)"
}

@test "a PR ready to merge counts its merge, as does an ask naming it, and a task whose tickets cannot be read counts none, saying why" {
  registry
  ready_pr T4 proj 4
  log_events '{"ts":"2026-10-01T12:00:00Z","task":"T4","event":"asked","id":"merge","text":"Merge https://github.com/owner/proj/pull/4?"}'
  ticketed T7 "01-a None" "bad"
  log_events '{"ts":"2026-10-01T10:30:00Z","task":"T7","event":"asked","id":"x","text":"X?"}'
  run_bin -0 --separate-stderr team-inbox
  # The PR, its first pr event at 11:00, is older than the ask about it.
  assert_equal "$(waiting_items_shown | sed -n 1,3p)" "- **1** T4 Task T4: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T4 merge: Merge https://github.com/owner/proj/pull/4? - unblocks 2 (1 task, 1 PR)
- **3** T7 x: X? - unblocks 1 (1 task)"
  assert_equal "$stderr" "team-inbox: counts no ready tickets for T7, since team-tickets failed: team-tickets: $BATS_TEST_TMPDIR/T7/.scratch/task/tickets/bad.md: not named NN-<slug>.md, NN the ticket's two-digit number"
}

@test "an ask naming a PR is listed with the PR, and a merge-approved of it settles both" {
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}' \
    '{"task":"T4","event":"asked","id":"merge","text":"Merge https://github.com/owner/proj/pull/4?"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 merge: Merge https://github.com/owner/proj/pull/4? - unblocks 2 (1 task, 1 PR)
- **2** T4 Four: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED"
  log_events '{"task":"T4","event":"merge-approved","url":"https://github.com/owner/proj/pull/4","discord_message":"1564000000000000004","head":"abc1234def"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "a PR whose latest review, a pass logged through team-log, sent findings back is not ready to merge until a pass sends none" {
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}'
  local counts='findings=blocking:0,correctness:1,security:0,real-data:0,note-change:0,note-before:0'
  run_bin -0 team-log T4 review verdict=pass head=abc1234def "$counts" sent_back=1 guarded=none
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
  run_bin -0 team-log T4 review verdict=pass head=abc1234def "$counts" sent_back=none guarded=none
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "a merged PR, a later commit under review, and a closed task leave the list, and what stands keeps its number" {
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  opened T6 "Six" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6/","head":"6666666aaa"}' \
    '{"task":"T6","event":"review","head":"6666666aaa","verdict":"pass"}'
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"interview-thread","discord_thread":"9999"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T6 Six: ready to merge <https://github.com/owner/proj/pull/6/> - unblocks 2 (1 task, 1 PR)
- **3** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
  # A PR's key drops its URL's trailing slash.
  assert_equal "$(numbers | sed -n 2p)" "2 pr https://github.com/owner/proj/pull/6"
  # Approved at an older head, a PR still waits on Daniel's word for the new one.
  log_events '{"task":"T4","event":"merge-approved","url":"https://github.com/owner/proj/pull/4","discord_message":"1564000000000000004","head":"abc1234def"}' \
    '{"task":"T4","event":"merged","pr":4,"merge":"9999999aaa","head":"abc1234def","by":"x","url":"https://github.com/owner/proj/pull/4"}' \
    '{"task":"T6","event":"merge-approved","url":"https://github.com/owner/proj/pull/6","discord_message":"1564000000000000006","head":"5555555aaa"}' \
    '{"task":"T9","event":"plan-approved","by":"Daniel"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **2** T6 Six: ready to merge <https://github.com/owner/proj/pull/6/> - unblocks 2 (1 task, 1 PR)
$RANKED"
  log_events '{"task":"T6","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "a PR whose per-head word stands through a passing review of a new head is left out, and a review that found something after the word lists it" {
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}' \
    '{"task":"T4","event":"merge-approved","url":"https://github.com/owner/proj/pull/4/","discord_message":"1564000000000000004","head":"abc1234def"}'
  opened T6 "Six" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"6666666aaa"}' \
    '{"task":"T6","event":"review","head":"6666666aaa","verdict":"pass"}' \
    '{"task":"T6","event":"merge-approved","url":"https://github.com/owner/proj/pull/6","discord_message":"1564000000000000006","head":"6666666aaa"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."

  # A merge of the base moves each head on: T4's re-review passes, so the word stands; T6's finds
  # something before it passes, which ends the word, so T6 waits on Daniel's word again.
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"4444444bbb"}' \
    '{"task":"T4","event":"review","head":"4444444bbb","verdict":"pass"}' \
    '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"7777777bbb"}' \
    '{"task":"T6","event":"review","head":"7777777bbb","verdict":"findings","sent_back":["1"]}' \
    '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"8888888ccc"}' \
    '{"task":"T6","event":"review","head":"8888888ccc","verdict":"pass"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T6 Six: ready to merge <https://github.com/owner/proj/pull/6> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "an item keeps its number while it stands, and a new item takes the lowest number no standing item holds" {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"thread","discord_thread":"3333"}' \
    '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}' \
    '{"task":"T3","event":"asked","id":"c","text":"C?"}'
  run_bin -0 team-inbox
  assert_equal "$(numbers)" "1 ask T3 a 2026-10-01T11:00:00Z
2 ask T3 b 2026-10-01T11:00:00Z
3 ask T3 c 2026-10-01T11:00:00Z"
  log_events '{"task":"T3","event":"answered","id":"a","answer":"yes"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **2** T3 b: B? <#3333> - unblocks 1 (1 task)
- **3** T3 c: C? <#3333> - unblocks 1 (1 task)
$RANKED"
  # T2's new ask, asked with T3's and listed first by its task, takes the free 1; T3's next takes 4.
  opened T2 "Two" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T2","event":"asked","id":"d","text":"D?"}' \
    '{"task":"T3","event":"asked","id":"e","text":"E?"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T2 d: D? - unblocks 1 (1 task)
- **2** T3 b: B? <#3333> - unblocks 1 (1 task)
- **3** T3 c: C? <#3333> - unblocks 1 (1 task)
- **4** T3 e: E? <#3333> - unblocks 1 (1 task)
$RANKED"
}

@test "an item that waiting.json keyed by a moved repo's old URL keeps its number, keyed under the new owner" {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}'
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/chanjdaniel/Conventioner/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  run_bin -0 team-inbox
  assert_equal "$(numbers)" "1 pr https://github.com/Chan-Software-Services/Conventioner/pull/4
2 ask T3 a 2026-10-01T11:00:00Z"
  # waiting.json as a run before the move wrote it, the PR keyed by its old URL, and numbered 7.
  jq '.items |= map(if .kind == "pr" then .n = 7 | .key = "pr https://github.com/chanjdaniel/Conventioner/pull/4" else . end)' \
    "$TEAM_HOME/waiting.json" >"$BATS_TEST_TMPDIR/waiting.json"
  mv "$BATS_TEST_TMPDIR/waiting.json" "$TEAM_HOME/waiting.json"
  run_bin -0 team-inbox
  assert_equal "$(numbers)" "7 pr https://github.com/Chan-Software-Services/Conventioner/pull/4
2 ask T3 a 2026-10-01T11:00:00Z"
}

@test "a number the latest post showed is not given to a new item until the next post frees it, and a re-asked id is a new item" {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}'
  run_bin -0 team-inbox
  # A post recorded before posted named its channel has none: its numbers hold all the same.
  posted_as
  jq -e '.posted | has("channel") | not' "$TEAM_HOME/waiting.json"
  # a settles and is asked again: the new ask is a new item, which skips the 1 the post showed.
  log_events '{"task":"T3","event":"answered","id":"a","answer":"no"}' \
    '{"ts":"2026-10-01T12:30:00Z","task":"T3","event":"asked","id":"a","text":"A, again?"}'
  run_bin -0 team-inbox
  assert_equal "$(numbers)" "2 ask T3 b 2026-10-01T11:00:00Z
3 ask T3 a 2026-10-01T12:30:00Z"
  # The run keeps the post as it was.
  assert_equal "$(jq -c '.posted | [.at, .messages, [.items[].n]]' "$TEAM_HOME/waiting.json")" \
    '["2026-10-01T12:00:00Z",["1569000000000000009"],[1,2]]'
  # A post showing 2 and 3 frees 1.
  posted_as
  log_events '{"ts":"2026-10-01T13:00:00Z","task":"T3","event":"asked","id":"c","text":"C?"}'
  run_bin -0 team-inbox
  # Each holds its task alone, so they stand oldest first, whatever their numbers.
  assert_equal "$(waiting_items_shown)" "- **2** T3 b: B? - unblocks 1 (1 task)
- **3** T3 a: A, again? - unblocks 1 (1 task)
- **1** T3 c: C? - unblocks 1 (1 task)
$RANKED"
}

@test "an unreadable waiting.json, or one of another schema, numbers the list afresh and says so; a missing one says nothing" {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}'
  # The numbers come from the file there.
  jq -n '{schema: "team-waiting/1", items: [{n: 7, key: "ask T3 a 2026-10-01T11:00:00Z"}], standing: [], posted: null}' \
    >"$TEAM_HOME/waiting.json"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(numbers)" "7 ask T3 a 2026-10-01T11:00:00Z"

  echo 'not json' >"$TEAM_HOME/waiting.json"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" "team-inbox: numbers the list afresh, since waiting.json cannot be read: jq: parse error: Invalid numeric literal at line 1, column 4"
  assert_equal "$(numbers)" "1 ask T3 a 2026-10-01T11:00:00Z"

  jq -n '{schema: "team-waiting/0", items: [{n: 7, key: "ask T3 a 2026-10-01T11:00:00Z"}]}' >"$TEAM_HOME/waiting.json"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" "team-inbox: numbers the list afresh, since waiting.json cannot be read: its schema is not team-waiting/1"
  assert_equal "$(numbers)" "1 ask T3 a 2026-10-01T11:00:00Z"

  rm "$TEAM_HOME/waiting.json"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(numbers)" "1 ask T3 a 2026-10-01T11:00:00Z"
}

@test "two runs over the same ledger and readings leave both files byte for byte the same, with no time of the run in them" {
  waiting_ledger
  hold_lease home-pc >/dev/null
  run_bin -0 team-inbox
  cp "$TEAM_HOME/waiting.md" "$TEAM_HOME/waiting.json" "$BATS_TEST_TMPDIR/"
  sleep 1
  run_bin -0 team-inbox
  cmp "$BATS_TEST_TMPDIR/waiting.md" "$TEAM_HOME/waiting.md"
  cmp "$BATS_TEST_TMPDIR/waiting.json" "$TEAM_HOME/waiting.json"
  run -1 grep -q '<t:' "$TEAM_HOME/waiting.md"
}

@test "when the guild cannot be read it links each ask to its thread alone, says why, and exits 0" {
  waiting_ledger
  said merge-default-withdrawn all 1564100000000000001
  echo "403" >"$STUB_FIXTURES/inbox/fail"
  run_bin -0 --separate-stderr team-inbox
  assert_contains "$stderr" "team-inbox: links each ask to its thread alone, since Discord refused the read of #coordinator's channel: curl: (22) The requested URL returned error: 403"
  assert_equal "$(waiting_items_shown | sed -n 2p)" "- **2** T3 plan: Approve the plan? <#3333> - unblocks 1 (1 task)"
  assert_equal "$(waiting_items_shown | tail -n 1)" \
    "-# Default merge word withdrawn for every project since message 1564100000000000001 in <#1562486564871995482>"
  [[ ! -e $state ]]

  # With no token, it asks Discord nothing.
  rm "$STUB_FIXTURES/inbox/fail" "$HOME/.claude/channels/discord/.env"
  : >"$STUB_FIXTURES/inbox/calls"
  run_bin -0 --separate-stderr team-inbox
  assert_contains "$stderr" "team-inbox: links each ask to its thread alone, since no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env"
  assert_equal "$(waiting_items_shown | sed -n 2p)" "- **2** T3 plan: Approve the plan? <#3333> - unblocks 1 (1 task)"
  assert_equal "$(inbox_calls)" ""
}

@test "the old Waiting on you message is edited once to say it is no longer kept, and dropped from inbox.json" {
  inbox_kept
  : >"$STUB_FIXTURES/inbox/calls"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "retired https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000000
wrote waiting.md: 0 items"
  assert_equal "$stderr" ""
  assert_equal "$(inbox_calls)" "PATCH channels/1562486564871995482/messages/1569000000000000000"
  assert_equal "$(jq -c . "$STUB_FIXTURES/inbox/1569000000000000000.json")" \
    '{"content":"**Waiting on you** is no longer kept here: ask the coordinator what waits on you, and it posts the list fresh, numbered so one reply answers several.","allowed_mentions":{"parse":[]},"flags":4}'
  assert_equal "$(jq -c . "$state")" "{\"channel\":\"1562486564871995482\",\"guild\":\"$INBOX_GUILD\"}"

  # A second run edits nothing.
  : >"$STUB_FIXTURES/inbox/calls"
  run_bin -0 team-inbox
  assert_equal "$output" "wrote waiting.md: 0 items"
  assert_equal "$(inbox_calls)" ""
}

@test "an old message Discord no longer has, or another channel's, is dropped with no edit and no line" {
  inbox_kept
  rm "$STUB_FIXTURES/inbox/1569000000000000000.json"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "wrote waiting.md: 0 items"
  assert_equal "$stderr" ""
  assert_equal "$(inbox_calls)" "PATCH channels/1562486564871995482/messages/1569000000000000000"
  assert_equal "$(jq -c . "$state")" "{\"channel\":\"1562486564871995482\",\"guild\":\"$INBOX_GUILD\"}"

  # One kept for another channel is never edited; #coordinator's guild is read and kept.
  jq -n '{channel: "1777", guild: "1550000000000000000", message: "1569000000000000005"}' >"$state"
  : >"$STUB_FIXTURES/inbox/calls"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "wrote waiting.md: 0 items"
  assert_equal "$stderr" ""
  assert_equal "$(inbox_calls)" "GET channels/1562486564871995482"
  assert_equal "$(jq -c . "$state")" "{\"channel\":\"1562486564871995482\",\"guild\":\"$INBOX_GUILD\"}"
}

@test "an old message Discord refuses to edit, or with no token, is kept for the next run, which retires it; the list is written and it exits 0" {
  inbox_kept
  echo "500" >"$STUB_FIXTURES/inbox/fail"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "wrote waiting.md: 0 items"
  assert_equal "$stderr" "team-inbox: the old Waiting on you message https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000000 is not retired yet: Discord refused the edit of message 1569000000000000000: curl: (22) The requested URL returned error: 500; the next run tries again"
  assert_equal "$(jq -r .message "$state")" 1569000000000000000
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."

  rm "$STUB_FIXTURES/inbox/fail"
  mv "$HOME/.claude/channels/discord/.env" "$BATS_TEST_TMPDIR/env"
  : >"$STUB_FIXTURES/inbox/calls"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" "team-inbox: the old Waiting on you message https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000000 is not retired yet: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env; the next run tries again"
  assert_equal "$(inbox_calls)" ""

  mv "$BATS_TEST_TMPDIR/env" "$HOME/.claude/channels/discord/.env"
  run_bin -0 team-inbox
  assert_equal "$output" "retired https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000000
wrote waiting.md: 0 items"
  assert_equal "$(jq -c 'has("message")' "$state")" false
}

# Check the post's foot, its last line: the answer line with something waiting (<waits> given),
# else the posted line, its time this run's: post_foot <line> [waits]
post_foot() {
  local at
  if [[ -n ${2:-} ]]; then
    [[ $1 =~ ^'-# Answer by number, as "1 yes, 2 no"; posted <t:'([0-9]+)':R>'$ ]]
  else
    [[ $1 =~ ^'-# Posted <t:'([0-9]+)':R>'$ ]]
  fi
  at=${BASH_REMATCH[1]}
  ((at <= $(date +%s) && at > $(date +%s) - 60))
}

@test "--post writes the list, then posts it as a new message with the resources line and the foot, pinging no one and previewing nothing" {
  waiting_ledger
  said merge-default-withdrawn all 1564100000000000001
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$output" "wrote waiting.md: 5 items
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000001"
  assert_equal "$(inbox_calls)" "GET channels/1562486564871995482
POST channels/1562486564871995482/messages"
  local body=$STUB_FIXTURES/inbox/1569000000000000001.json
  assert_equal "$(jq -c 'del(.content)' "$body")" '{"allowed_mentions":{"parse":[]},"flags":4}'
  # The post is waiting.md's lines, the resources line, then the foot.
  assert_equal "$(jq -r .content "$body" | sed '$d')" "$(waiting_shown)
Resources: manual, full (90%): no reading of the machine's load yet, so no budget"
  post_foot "$(jq -r .content "$body" | tail -n 1)" waits
  # waiting.json records the post: its time, its message and the items it showed.
  jq -e '.posted | (.at | test("^[0-9-]{10}T[0-9:]{8}Z$")) and .messages == ["1569000000000000001"]' "$TEAM_HOME/waiting.json"
  assert_equal "$(jq -c '.posted.items == .items' "$TEAM_HOME/waiting.json")" true
  # A plain post is #coordinator's, and its record says so.
  assert_equal "$(jq -r .posted.channel "$TEAM_HOME/waiting.json")" 1562486564871995482
  assert_equal "$(posted_shown)" "$(jq -r .content "$body")"

  # The next post is a new message, the old one left as it was; nothing is ever edited.
  : >"$STUB_FIXTURES/inbox/calls"
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$output" "wrote waiting.md: 5 items
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000002"
  assert_equal "$(inbox_calls)" "POST channels/1562486564871995482/messages"
  assert_equal "$(jq -c .posted.messages "$TEAM_HOME/waiting.json")" '["1569000000000000002"]'
  [[ -f $body ]]
}

@test "--post with nothing waiting posts the title, "Nothing waits on you.", the resources line and the posted foot, a withdrawal line or not" {
  inbox_guild_kept
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(posted_shown | sed '$d')" "**Waiting on you**
Nothing waits on you.
Resources: manual, full (90%): no reading of the machine's load yet, so no budget"
  post_foot "$(posted_shown | tail -n 1)"
  assert_equal "$(jq -c '.posted.items' "$TEAM_HOME/waiting.json")" '[]'

  # A withdrawal's line is no item, so nothing waits still.
  said merge-default-withdrawn all 1564100000000000001
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$(posted_shown | sed -n 3p)" "-# Default merge word withdrawn for every project since <https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1564100000000000001>"
  post_foot "$(posted_shown | tail -n 1)"
}

@test "--post the content scanner refuses posts no message and records no post, its checks line last; a plain run scans nothing" {
  inbox_guild_kept
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]}' \
    >"$TEAM_HOME/projects/conventioner/real-data-markers.json"
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"thread","discord_thread":"3333"}' \
    '{"task":"T3","event":"asked","id":"void","text":"Void the order of Larkspur Catering?","discord_message":"1564000000000000003"}'
  run_bin -1 --separate-stderr team-inbox --post
  assert_equal "$output" "wrote waiting.md: 1 item"
  assert_equal "$(tail -n 2 <<<"$stderr")" "Blocked: the post holds a real-data marker of project conventioner (vendor-1); refer to the record by an id or a count instead, and post again.
content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  assert_equal "$(inbox_calls)" ""
  assert_equal "$(jq -c .posted "$TEAM_HOME/waiting.json")" null
  # A post names no task, so nothing is logged.
  assert_equal "$(jq -c 'select(.event == "denied")' "$TEAM_HOME/ledger.jsonl")" ""

  # A plain run posts nothing and scans nothing, even with no owner's details to scan with.
  rm "$HOME/.config/agent-team/owner-details.json"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$output" "wrote waiting.md: 1 item"
  assert_equal "$stderr" ""
  run_bin -1 --separate-stderr team-inbox --post
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner; could not decide at owner."
  assert_equal "$(inbox_calls)" ""
}

@test "--post scans the whole post once, its resources and foot lines included, before the first of several messages" {
  local n
  inbox_guild_kept
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"thread","discord_thread":"3333"}'
  for n in $(seq 1 30); do
    log_events "$(jq -nc --arg id "q$n" --arg text "$(printf "Question $n %.0s" {1..20})" \
      '{task: "T3", event: "asked", id: $id, text: $text, discord_message: "1564000000000000001"}')"
  done
  # The resources line is no line of waiting.md: a marker in it, through the level's reading, is
  # refused before the first message goes.
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "budget", "kind": "text", "value": "no reading of the machine"}]}' \
    >"$TEAM_HOME/projects/conventioner/real-data-markers.json"
  run_bin -1 --separate-stderr team-inbox --post
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  assert_equal "$(inbox_calls)" ""
  scan_values_empty
  run_bin -0 team-inbox --post
  assert_equal "$(inbox_calls | grep -c POST)" 5
}

@test "--post retires the old message too, after it writes the list and before it posts" {
  inbox_kept
  run_bin -0 team-inbox --post
  assert_equal "$output" "retired https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000000
wrote waiting.md: 0 items
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000001"
  assert_equal "$(inbox_calls)" "PATCH channels/1562486564871995482/messages/1569000000000000000
POST channels/1562486564871995482/messages"
}

# The posted digest's head and tail, as team-digest run writes them for team-inbox --post --assistant.
digest_parts() {
  printf '%s\n' "**Digest: check-in**, Wed 2026-11-25 12:00 Asia/Taipei" >"$BATS_TEST_TMPDIR/head"
  printf '%s\n' "**Merged**" "- T2 Two: <https://github.com/owner/proj/pull/2>" "" "Production: all 2 checks up" >"$BATS_TEST_TMPDIR/tail"
}

DIGEST_FOOT="-# Answer by number in #coordinator, or in the linked thread; the four words count only there."

@test "--post --assistant posts the head, the digest's waiting lines and the tail in #assistant, and records posted with its channel" {
  waiting_ledger
  inbox_kept
  digest_parts
  run_bin -0 --separate-stderr team-inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR/tail"
  assert_equal "$stderr" ""
  assert_equal "$output" "retired https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000000
wrote waiting.md: 5 items
posted https://discord.com/channels/$INBOX_GUILD/1570965039278596199/1569000000000000001"
  # The retire edits #coordinator's old message alone; the post is a new message in #assistant,
  # with no resources line, no health line and no foot of #coordinator's post.
  assert_equal "$(inbox_calls)" "PATCH channels/1562486564871995482/messages/1569000000000000000
POST channels/1570965039278596199/messages"
  local body=$STUB_FIXTURES/inbox/1569000000000000001.json
  assert_equal "$(jq -c 'del(.content)' "$body")" '{"allowed_mentions":{"parse":[]},"flags":4}'
  # Each item without what it unblocks, then the digest's foot, between the head and the tail.
  assert_equal "$(jq -r .content "$body")" "$(cat "$BATS_TEST_TMPDIR/head")

$(waiting_shown | sed -E '/^- \*\*[0-9]+\*\* /s/ - unblocks [0-9]+( \([^()]*\))?$//')
$DIGEST_FOOT

$(cat "$BATS_TEST_TMPDIR/tail")"
  assert_contains "$(jq -r .content "$body")" $'\n'"- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003>"$'\n'
  [[ $(jq -r .content "$body") != *" - unblocks "* ]]
  # waiting.json records the post in #assistant: its channel, its message and the items it showed.
  assert_equal "$(jq -c '.posted | [.channel, .messages]' "$TEAM_HOME/waiting.json")" '["1570965039278596199",["1569000000000000001"]]'
  assert_equal "$(jq -c '.posted.items == .items' "$TEAM_HOME/waiting.json")" true
  # inbox.json still keeps #coordinator alone, so no later run edits the digest.
  assert_equal "$(jq -c . "$state")" "{\"channel\":\"1562486564871995482\",\"guild\":\"$INBOX_GUILD\"}"

  # With --unblocks, as at the before the night slot, each item keeps what it unblocks.
  run_bin -0 team-inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR/tail" --unblocks
  assert_contains "$(posted_shown)" "- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)"
  assert_equal "$(jq -r .posted.channel "$TEAM_HOME/waiting.json")" 1570965039278596199
}

@test "the numbers a digest showed hold until the next post, which may be #coordinator's" {
  inbox_guild_kept
  digest_parts
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}'
  run_bin -0 team-inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR/tail"
  assert_equal "$(jq -c '[.posted.items[].n]' "$TEAM_HOME/waiting.json")" '[1,2]'
  # a settles and c is asked: c skips the 1 the digest showed.
  log_events '{"task":"T3","event":"answered","id":"a","answer":"no"}' \
    '{"task":"T3","event":"asked","id":"c","text":"C?"}'
  run_bin -0 team-inbox
  assert_equal "$(numbers)" "2 ask T3 b 2026-10-01T11:00:00Z
3 ask T3 c 2026-10-01T11:00:00Z"
  # #coordinator's post shows 2 and 3, which frees 1.
  run_bin -0 team-inbox --post
  assert_equal "$(jq -c '.posted | [.channel, [.items[].n]]' "$TEAM_HOME/waiting.json")" '["1562486564871995482",[2,3]]'
  log_events '{"ts":"2026-10-01T12:00:00Z","task":"T3","event":"asked","id":"d","text":"D?"}'
  run_bin -0 team-inbox
  assert_equal "$(numbers | tail -n 1)" "1 ask T3 d 2026-10-01T12:00:00Z"
}

@test "--post --assistant refuses a head or tail it cannot read, and an empty #assistant channel, before writing anything" {
  inbox_guild_kept
  digest_parts
  run_bin -1 --separate-stderr team-inbox --post --assistant --head "$BATS_TEST_TMPDIR/none" --tail "$BATS_TEST_TMPDIR/tail"
  assert_equal "$stderr" "team-inbox: cannot read --head $BATS_TEST_TMPDIR/none"
  run_bin -1 --separate-stderr team-inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR"
  assert_equal "$stderr" "team-inbox: cannot read --tail $BATS_TEST_TMPDIR"
  TEAM_ASSISTANT_CHANNEL='' run_bin -1 --separate-stderr team-inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR/tail"
  assert_equal "$stderr" "team-inbox: no #assistant channel to post the digest in: TEAM_ASSISTANT_CHANNEL is empty"
  [[ ! -e $TEAM_HOME/waiting.md && ! -e $TEAM_HOME/waiting.json ]]
  assert_equal "$(inbox_calls)" ""
}

@test "a post over 2000 characters goes as several messages, each at most 2000, cut only between lines, in order" {
  local n
  inbox_guild_kept
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"thread","discord_thread":"3333"}'
  for n in $(seq 1 30); do
    log_events "$(jq -nc --arg id "q$n" --arg text "$(printf "Question $n %.0s" {1..20})" \
      '{task: "T3", event: "asked", id: $id, text: $text, discord_message: "1564000000000000001"}')"
  done
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" ""
  assert_equal "$output" "wrote waiting.md: 30 items
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000001
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000002
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000003
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000004
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000005"
  assert_equal "$(jq -c .posted.messages "$TEAM_HOME/waiting.json")" \
    '["1569000000000000001","1569000000000000002","1569000000000000003","1569000000000000004","1569000000000000005"]'
  # Each message is at most 2000 characters, packed: the next message's first line would not fit.
  local id next
  for id in 1 2 3 4 5; do
    (($(jq -r '.content | length' "$STUB_FIXTURES/inbox/156900000000000000$id.json") <= 2000))
    if ((id < 5)); then
      next=$(jq -r '.content | split("\n")[0] | length' "$STUB_FIXTURES/inbox/156900000000000000$((id + 1)).json")
      (($(jq -r '.content | length' "$STUB_FIXTURES/inbox/156900000000000000$id.json") + 1 + next > 2000))
    fi
  done
  # Joined, they are the whole post: every line whole, the list's, the resources line, the foot.
  assert_equal "$(posted_shown | sed '$d')" "$(waiting_shown)
Resources: manual, full (90%): no reading of the machine's load yet, so no budget"
  assert_equal "$(posted_shown | grep -c '^- \*\*[0-9]*\*\* T3 q')" 30
  post_foot "$(posted_shown | tail -n 1)" waits
}

@test "a post whose later message fails records the messages that went and the items they showed, and exits as Discord's refusal says" {
  local n
  inbox_guild_kept
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  for n in $(seq 1 30); do
    log_events "$(jq -nc --arg id "q$n" --arg text "$(printf "Question $n %.0s" {1..20})" '{task: "T3", event: "asked", id: $id, text: $text}')"
  done
  # The second message is rate-limited: the first is recorded, with the items its lines showed.
  echo "2 429 3" >"$STUB_FIXTURES/inbox/fail-post"
  run_bin -75 --separate-stderr team-inbox --post
  assert_equal "$output" "wrote waiting.md: 30 items
posted https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1569000000000000001"
  assert_equal "$stderr" "team-inbox: Discord is rate-limiting the bot (429) on the post of the list's message 2 of 4: try again in 3 s"
  assert_equal "$(jq -c .posted.messages "$TEAM_HOME/waiting.json")" '["1569000000000000001"]'
  local shown
  shown=$(jq -r '.posted.items[].n' "$TEAM_HOME/waiting.json" | paste -sd ' ')
  assert_equal "$shown" "$(jq -r .content "$STUB_FIXTURES/inbox/1569000000000000001.json" | sed -nE 's/^- \*\*([0-9]+)\*\* .*/\1/p' | paste -sd ' ')"
  [[ -n $shown && $shown != *30 ]]

  # A refusal of another kind is exit 1, naming Discord's reason.
  echo "2 500" >"$STUB_FIXTURES/inbox/fail-post"
  rm "$STUB_FIXTURES/inbox/posts"
  run_bin -1 --separate-stderr team-inbox --post
  assert_equal "$stderr" "team-inbox: Discord refused the post of the list's message 2 of 4: curl: (22) The requested URL returned error: 500"
  assert_equal "$(jq -c .posted.messages "$TEAM_HOME/waiting.json")" '["1569000000000000002"]'
}

@test "a post whose first message fails records nothing and exits as Discord's refusal says, the files written" {
  inbox_guild_kept
  waiting_ledger
  echo "1 429" >"$STUB_FIXTURES/inbox/fail-post"
  run_bin -75 --separate-stderr team-inbox --post
  assert_equal "$output" "wrote waiting.md: 5 items"
  assert_equal "$stderr" "team-inbox: Discord is rate-limiting the bot (429) on the post of the list: try again later"
  assert_equal "$(jq -c .posted "$TEAM_HOME/waiting.json")" null
  assert_equal "$(waiting_items_shown | sed -n 2p)" "- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)"

  echo "1 403" >"$STUB_FIXTURES/inbox/fail-post"
  run_bin -1 --separate-stderr team-inbox --post
  assert_equal "$stderr" "team-inbox: Discord refused the post of the list: curl: (22) The requested URL returned error: 403"
  assert_equal "$(jq -c .posted "$TEAM_HOME/waiting.json")" null
}

@test "a run after a post skips the numbers it showed for new items, and the next post frees the numbers of the items settled before it" {
  inbox_guild_kept
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}'
  run_bin -0 team-inbox --post
  # a settles and c is asked: c skips the 1 the post showed.
  log_events '{"task":"T3","event":"answered","id":"a","answer":"no"}' \
    '{"task":"T3","event":"asked","id":"c","text":"C?"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **2** T3 b: B? - unblocks 1 (1 task)
- **3** T3 c: C? - unblocks 1 (1 task)
$RANKED"
  # The next post shows 2 and 3, which frees 1 for d.
  run_bin -0 team-inbox --post
  assert_equal "$(jq -c '[.posted.items[].n]' "$TEAM_HOME/waiting.json")" '[2,3]'
  log_events '{"ts":"2026-10-01T12:00:00Z","task":"T3","event":"asked","id":"d","text":"D?"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **2** T3 b: B? - unblocks 1 (1 task)
- **3** T3 c: C? - unblocks 1 (1 task)
- **1** T3 d: D? - unblocks 1 (1 task)
$RANKED"
}

@test "a post pushes waiting.json and waiting.md to the team home's origin at once, and one it cannot push exits 0 and says so" {
  local origin
  origin=$(hold_lease)
  inbox_guild_kept
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}'
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" ""
  # A holder that steals the lease after a crash reads origin's waiting.json, so the post's
  # reservation is there at once, its commit holding the two files alone.
  assert_equal "$(git -C "${origin:?}" log -1 --format=%s dev)" "chore: waiting list posted"
  assert_equal "$(git -C "${origin:?}" show --format= --name-only dev | sort)" "$(printf '%s\n' waiting.json waiting.md)"
  assert_equal "$(git -C "${origin:?}" show dev:waiting.json | jq -c '[.posted.items[].n]')" '[1]'
  assert_equal "$(git -C "${origin:?}" show dev:waiting.md)" "$(cat "$TEAM_HOME/waiting.md")"

  # A plain run pushes nothing: the checkpoint commits what it wrote.
  log_events '{"task":"T3","event":"asked","id":"b","text":"B?"}'
  run_bin -0 team-inbox
  assert_equal "$(git -C "${origin:?}" show dev:waiting.json | jq -c '[.items[].n]')" '[1]'

  # Held offline, it does not try; with origin unreachable, the push fails; either way the post
  # stands, recorded here, and the next checkpoint pushes it.
  echo '{"since": "2026-11-10T10:00:00Z"}' >"$HOME/.local/state/agent-team/offline"
  run_bin -0 --separate-stderr team-inbox --post
  assert_contains "$stderr" "team-inbox: the post's numbers are not on origin yet (GitHub is unreachable since "
  assert_contains "$stderr" ", and the team is holding); the next checkpoint pushes them"
  assert_equal "$(jq -c .posted.messages "$TEAM_HOME/waiting.json")" '["1569000000000000002"]'
  rm "$HOME/.local/state/agent-team/offline"
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/nowhere.git"
  run_bin -0 --separate-stderr team-inbox --post
  assert_contains "$stderr" "team-inbox: the post's numbers are not on origin yet ("
  assert_contains "$stderr" "); the next checkpoint pushes them"
  assert_equal "$(jq -c .posted.messages "$TEAM_HOME/waiting.json")" '["1569000000000000003"]'
  assert_equal "$(git -C "${origin:?}" show dev:waiting.json | jq -c .posted.messages)" '["1569000000000000001"]'
}

@test "--post without the token refuses before writing anything, and a failed guild read refuses as Discord's refusal says" {
  waiting_ledger
  mv "$HOME/.claude/channels/discord/.env" "$BATS_TEST_TMPDIR/env"
  run_bin -1 --separate-stderr team-inbox --post
  assert_equal "$stderr" "team-inbox: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env"
  assert_equal "$output" ""
  assert_equal "$(inbox_calls)" ""
  [[ ! -e $TEAM_HOME/waiting.md && ! -e $TEAM_HOME/waiting.json ]]

  mv "$BATS_TEST_TMPDIR/env" "$HOME/.claude/channels/discord/.env"
  echo "429 7" >"$STUB_FIXTURES/inbox/fail"
  run_bin -75 --separate-stderr team-inbox --post
  assert_equal "$stderr" "team-inbox: Discord is rate-limiting the bot (429) on the read of #coordinator's channel: try again in 7 s"
  [[ ! -e $TEAM_HOME/waiting.md ]]
  echo "403" >"$STUB_FIXTURES/inbox/fail"
  run_bin -1 --separate-stderr team-inbox --post
  assert_equal "$stderr" "team-inbox: Discord refused the read of #coordinator's channel: curl: (22) The requested URL returned error: 403"
  [[ ! -e $TEAM_HOME/waiting.md ]]
  assert_equal "$(inbox_calls | sort -u)" "GET channels/1562486564871995482"
}

@test "a list it cannot write is exit 1 naming the file" {
  mkdir "$TEAM_HOME/waiting.md"
  run_bin -1 --separate-stderr team-inbox
  assert_contains "$stderr" "team-inbox: cannot write $TEAM_HOME/waiting.md: "
  assert_equal "$output" ""
  # No temporary file is left in the team home.
  assert_equal "$(find "$TEAM_HOME" -maxdepth 1 -name '.waiting*')" ""
}

# A registry of proj, conv and agent-team, the team's own project, in place of the setup's, with the
# content scanner's values files for it.
registry() {
  local name
  rm "$TEAM_HOME/projects.toml"
  for name in proj conv agent-team; do
    cat >>"$TEAM_HOME/projects.toml" <<TOML
[$name]
repo = "owner/$name"
path = "projects/$name"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[$name.pool]
provider = "git"
slots = ["slots/$name/1"]

TOML
  done
  scan_values_empty
}

# Task <task> of <project>, its PR <n> in that project's repo reviewed and passed, ready to merge.
ready_pr() {
  jq -nc --arg task "$1" --arg project "$2" '{ts: "2026-10-01T10:00:00Z", task: $task, event: "opened",
    project: $project, path: "feature", type: "feat", title: "Task \($task)", branch: "feat/\($task)",
    base: "main", base_sha: "0123456", worktree: "/w/\($task)"}' >>"$TEAM_HOME/ledger.jsonl"
  log_events "{\"task\":\"$1\",\"event\":\"pr\",\"url\":\"https://github.com/owner/$2/pull/$3\",\"head\":\"abc1234def\"}" \
    "{\"task\":\"$1\",\"event\":\"review\",\"head\":\"abc1234def\",\"verdict\":\"pass\",\"guarded\":[],
      \"findings\":{\"blocking\":0,\"correctness\":0,\"security\":0,\"real-data\":0,\"note-change\":0,\"note-before\":0}}"
}

# Task <task> of <project>, its PR <n> ready to merge, its plan approved by the coordinator.
approved_pr() {
  ready_pr "$@"
  log_events "{\"task\":\"$1\",\"event\":\"plan-approved\",\"by\":\"coordinator\",\"plan\":{\"tasks/$1/plan.md\":\"0000\"}}"
}

# said <kind> <scope> <message> [<channel>] [<task>]: Daniel's withdrawal of the default merge word
# (merge-default-withdrawn) or its giving back (merge-default-restored) for <scope> (task, a
# project or all), in #coordinator by default, logged under T4.
said() {
  log_events "$(jq -nc --arg kind "$1" --arg scope "$2" --arg message "$3" --arg channel "${4:-1562486564871995482}" \
    --arg task "${5:-T4}" '{task: $task, event: $kind, scope: $scope, discord_message: $message, discord_channel: $channel}')"
}

@test "a PR the default word covers waits on no word of Daniel's, while the team's own project's and one with no approval are listed" {
  registry
  approved_pr T4 proj 4
  approved_pr T5 conv 5
  approved_pr T6 agent-team 6
  ready_pr T7 proj 7
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown)" "- **1** T6 Task T6: ready to merge <https://github.com/owner/agent-team/pull/6> - unblocks 2 (1 task, 1 PR)
- **2** T7 Task T7: ready to merge <https://github.com/owner/proj/pull/7> - unblocks 2 (1 task, 1 PR)
$RANKED"

  # A refused default merge comes back as an ask naming the PR's URL, which merge-approved settles.
  log_events '{"task":"T4","event":"asked","id":"merge-4","text":"Merge https://github.com/owner/proj/pull/4 at abc1234?"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | head -n 1)" \
    "- **3** T4 merge-4: Merge https://github.com/owner/proj/pull/4 at abc1234? - unblocks 2 (1 task, 1 PR)"
  assert_equal "$(waiting_items_shown | grep -c 'pull/4')" 1
  log_events '{"task":"T4","event":"merge-approved","url":"https://github.com/owner/proj/pull/4","discord_message":"1564000000000000003","head":"abc1234def"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/4')" 0

  # A review that found a guarded area brings its PR back.
  log_events '{"task":"T5","event":"review","head":"abc1234def","verdict":"pass","guarded":["ci"],
    "findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0}}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | grep 'pull/5')" "- **3** T5 Task T5: ready to merge <https://github.com/owner/conv/pull/5> - unblocks 2 (1 task, 1 PR)"
}

@test "a PR in the merge queue is left out of the PRs ready to merge, until the queue drops it" {
  registry
  ready_pr T7 proj 7
  ready_pr T8 conv 8
  # Listed while no word covers it on the ledger, as a PR whose default word was withdrawn since
  # team-merge queued it would be.
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
  log_events '{"task":"T7","event":"queued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","project":"proj"}'
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 0
  assert_equal "$(waiting_items_shown | grep -c 'pull/8')" 1
  log_events '{"task":"T7","event":"dequeued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","reason":"GitHub gives no reason"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
}

@test "a PR the merge queue dropped for a failure of its own is not listed as ready to merge, until a head is logged after the drop" {
  registry
  ready_pr T7 proj 7
  log_events '{"task":"T7","event":"queued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","project":"proj"}' \
    '{"task":"T7","event":"dequeued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","reason":"GitHub gives no reason",
      "failed":[{"name":"test","class":"pr","kind":"check","link":"","step":""}]}'
  # The round is the builder's: Daniel's word on the head that failed its trial merge is not asked for.
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 0
  # The fixed head, reviewed and passed, waits on the word again.
  log_events '{"task":"T7","event":"pr","url":"https://github.com/owner/proj/pull/7","head":"bcd2345efa"}' \
    '{"task":"T7","event":"review","head":"bcd2345efa","verdict":"pass","guarded":[],
      "findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0}}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
}

@test "a PR the merge queue dropped for a check the base's rules require is not listed as ready to merge, until it is queued again, and Daniel's word on its head still stands" {
  registry
  ready_pr T7 proj 7
  ready_pr T8 proj 8
  # T8 has Daniel's per-head word; T7 none, so it waits on one.
  log_events '{"task":"T8","event":"merge-approved","url":"https://github.com/owner/proj/pull/8","discord_message":"1564000000000000008","head":"abc1234def"}'
  local pr
  for pr in 7 8; do
    log_events "{\"task\":\"T$pr\",\"event\":\"queued\",\"url\":\"https://github.com/owner/proj/pull/$pr\",\"head\":\"abc1234def\",\"project\":\"proj\"}" \
      "{\"task\":\"T$pr\",\"event\":\"dequeued\",\"url\":\"https://github.com/owner/proj/pull/$pr\",\"head\":\"abc1234def\",
        \"reason\":\"Analyze (python) never reported on the trial commit, which main's rules require\",
        \"failed\":[{\"name\":\"Analyze (python)\",\"class\":\"rules\",\"kind\":\"missing\",\"link\":\"\",\"step\":\"\"}]}"
  done
  # The fix is the base's rules or a workflow: no word is asked on the PR until it is queued again.
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown | grep -c 'pull/[78]')" 0
  # Queued again once the rules are fixed and dropped for no failure of its own, T7 waits on the
  # word again, while Daniel's word on T8's same head still stands.
  for pr in 7 8; do
    log_events "{\"task\":\"T$pr\",\"event\":\"queued\",\"url\":\"https://github.com/owner/proj/pull/$pr\",\"head\":\"abc1234def\",\"project\":\"proj\"}" \
      "{\"task\":\"T$pr\",\"event\":\"dequeued\",\"url\":\"https://github.com/owner/proj/pull/$pr\",\"head\":\"abc1234def\",\"reason\":\"GitHub gives no reason\"}"
  done
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
  assert_equal "$(waiting_items_shown | grep -c 'pull/8')" 0
}

@test "a PR whose queued names a head it has since moved past is listed as ready to merge again, with no dequeued logged" {
  registry
  ready_pr T7 proj 7
  log_events '{"task":"T7","event":"queued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","project":"proj"}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 0
  # A push took it out of the queue while no team-merge waited; its new head is reviewed and passed.
  log_events '{"task":"T7","event":"pr","url":"https://github.com/owner/proj/pull/7","head":"bcd2345efa"}' \
    '{"task":"T7","event":"review","head":"bcd2345efa","verdict":"pass","guarded":[],
      "findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0}}'
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
}

@test "the team's own project's PR is listed whatever approval it has, by its repo or its path as well as by its name" {
  registry
  approved_pr T4 proj 4
  approved_pr T5 conv 5
  # conv's path is the code checkout run_bin runs from, whose origin is proj's repo.
  export CODE_CHECKOUT
  CODE_CHECKOUT=$(make_repo conv)
  copy_bin "$CODE_CHECKOUT/bin"
  git -C "${CODE_CHECKOUT:?}" remote set-url origin https://github.com/Owner/proj/
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown)" "- **1** T4 Task T4: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 Task T5: ready to merge <https://github.com/owner/conv/pull/5> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "each withdrawal that stands is named after the items, and its PRs are listed until it is given back" {
  registry
  approved_pr T4 proj 4
  approved_pr T5 conv 5
  log_events '{"task":"T5","event":"thread","discord_thread":"5555"}'
  said merge-default-withdrawn proj 1564100000000000001
  said merge-default-withdrawn task 1564100000000000002 5555 T5
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_shown)" "**Waiting on you**
- **1** T4 Task T4: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 Task T5: ready to merge <https://github.com/owner/conv/pull/5> - unblocks 2 (1 task, 1 PR)
$RANKED
-# Default merge word withdrawn for project proj since <https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1564100000000000001>
-# Default merge word withdrawn for T5 since <https://discord.com/channels/$INBOX_GUILD/5555/1564100000000000002>"
  assert_equal "$(jq -c '.withdrawn | map([.task, .scope, .discord_message])' "$TEAM_HOME/waiting.json")" \
    '[["T4","proj","1564100000000000001"],["T5","task","1564100000000000002"]]'

  # T5's giving back leaves proj's withdrawal standing, and T5's PR merges on the default word.
  said merge-default-restored task 1564100000000000003 5555 T5
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Task T4: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED
-# Default merge word withdrawn for project proj since <https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1564100000000000001>"

  # A withdrawal of every project is one line, and a giving back of all ends every withdrawal
  # (T278's C3).
  said merge-default-withdrawn all 1564100000000000004
  run_bin -0 team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Task T4: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 Task T5: ready to merge <https://github.com/owner/conv/pull/5> - unblocks 2 (1 task, 1 PR)
$RANKED
-# Default merge word withdrawn for every project since <https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1564100000000000004>"
  said merge-default-restored all 1564100000000000005
  run_bin -0 team-inbox
  assert_equal "$(waiting_shown)" "**Waiting on you**
Nothing waits on you."
}

@test "the retired words' events are history: they leave no PR out and name nothing" {
  registry
  ready_pr T4 proj 4
  log_events '{"task":"T4","event":"merge-standing","project":"all","discord_message":"1564100000000000001","discord_channel":"1562486564871995482"}' \
    '{"task":"T4","event":"merge-preapproved","project":"proj","ask":"plan","discord_message":"1564000000000000001","scope":["src/"]}'
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_shown)" "**Waiting on you**
- **1** T4 Task T4: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "with an approved plan awaiting merge and the registry unreadable, every PR ready to merge is listed and stderr says why" {
  rm "$TEAM_HOME/projects.toml"
  approved_pr T4 proj 4
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Task T4: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED"
  assert_equal "$stderr" "team-inbox: lists every PR ready to merge, the default word aside, since the registry cannot be read: team-project: no registry at $TEAM_HOME/projects.toml"
  # Nor is it read with no approved plan awaiting merge.
  : >"$TEAM_HOME/ledger.jsonl"
  ready_pr T4 proj 4
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
}

@test "the post's resources line follows the items, naming the open tasks stowed, waiting to resume" {
  waiting_ledger
  # Manual minor on a 32 GiB machine with 12 GiB left to the team: 9.6 GiB and 3.6 cores.
  capacity_room $((12 * 1073741824)) minor
  export TEAM_READING_CPUS=12
  # T5 and T12 were stowed for the level and T6 for a handoff, all three waiting to resume; T9 was
  # relaunched since, and closed T11 is gone.
  local task
  opened T12 "Twelve" >>"$TEAM_HOME/ledger.jsonl"
  for task in T5 T6 T9 T11 T12; do
    log_events "$(jq -nc --arg task "$task" --arg cause "$([[ $task == T6 ]] && echo handoff || echo level)" \
      '{task: $task, event: "stowed", machine: "home-pc", worktrees: [], roles: ["builder"], cause: $cause}')"
  done
  log_events '{"task":"T9","event":"launch","role":"builder","session":"99999999","worktree":"/w/T9","toolkits":[]}'
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(posted_shown | tail -n 4 | head -n 3)" "- **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED
Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; 0.0 GiB reserved; T5, T6 and T12 stowed, waiting to resume"
  # waiting.md holds no resources line.
  assert_equal "$(waiting_shown | tail -n 1)" "$RANKED"
  assert_equal "$(inbox_resources_shown)" "Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; 0.0 GiB reserved; T5, T6 and T12 stowed, waiting to resume"
}

@test "when team-level fails the post's resources line is left out, and stderr says why; a plain run asks it nothing" {
  echo 'not json' >"$TEAM_HOME/level.jsonl"
  run_bin -0 --separate-stderr team-inbox
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team-inbox --post
  assert_contains "$stderr" "team-inbox: leaves out the resources line, since team-level status failed: team-level: "
  assert_contains "$stderr" "level.jsonl has lines that are not level records"
  assert_equal "$(posted_shown | sed '$d')" "**Waiting on you**
Nothing waits on you."
}

# Replace team-timers with the bash read from stdin, in a code checkout of the test's own.
fake_timers() {
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm -f "$CODE_CHECKOUT/bin/team-timers"
  { echo '#!/usr/bin/env bash'; cat; } >"$CODE_CHECKOUT/bin/team-timers"
  chmod +x "$CODE_CHECKOUT/bin/team-timers"
}

@test "on the lease holder the post's health line follows the resources line, and before any record it is an unknown health" {
  hold_lease home-pc >/dev/null
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" ""
  # With no record and no reading, the team is at manual full with no budget yet.
  assert_equal "$(posted_shown | sed '$d')" "**Waiting on you**
Nothing waits on you.
Resources: manual, full (90%): no reading of the machine's load yet, so no budget
**Health**: unknown - no health record yet; the heartbeat writes one each run"
  assert_equal "$(inbox_health_shown)" "**Health**: unknown - no health record yet; the heartbeat writes one each run"
  assert_equal "$(waiting_shown)" "**Waiting on you**
Nothing waits on you."
}

@test "on a machine that is named but does not hold the lease the view has no line, so the post is as it was" {
  run_bin -0 team-inbox --post
  local before
  before=$(posted_shown | sed '$d')
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(posted_shown | sed '$d')" "$before"
  assert_equal "$(inbox_health_shown)" ""
}

@test "with the health view unreadable, the post's health line is an unknown health with its reason, stderr says why, and it exits 0" {
  hold_lease home-pc >/dev/null
  fake_timers <<'EOF'
echo "not a view"
echo "team-timers: something first" >&2
echo "team-timers: cannot read the health record $HOME/.local/state/agent-team/health.json" >&2
exit 1
EOF
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" "team-inbox: shows the health as unknown, since team-timers health printed no view: team-timers: cannot read the health record ~/.local/state/agent-team/health.json"
  assert_equal "$(inbox_health_shown)" \
    "**Health**: unknown - team-timers: cannot read the health record ~/.local/state/agent-team/health.json"

  # A view printed with exit 1, a view with problems, is shown as it is.
  fake_timers <<'EOF'
echo '{"schema": "team-health/1", "machine": "home-pc", "holding": true, "ok": false, "line": "**Health**: the heartbeat last ran <t:1:R>", "problems": []}'
exit 1
EOF
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(inbox_health_shown)" "**Health**: the heartbeat last ran <t:1:R>"

  # A team-timers that prints nothing and says nothing.
  fake_timers <<<'exit 3'
  run_bin -0 --separate-stderr team-inbox --post
  assert_equal "$stderr" "team-inbox: shows the health as unknown, since team-timers health printed no view: team-timers health exited 3 with no view"
  assert_equal "$(inbox_health_shown)" "**Health**: unknown - team-timers health exited 3 with no view"
}

@test "a list longer than one Discord message is written whole, each line cut as its clip says" {
  local n
  opened T3 "$(printf 'Title %.0s' {1..30})" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"thread","discord_thread":"3333"}' \
    '{"task":"T3","event":"pr","url":"https://github.com/owner/proj/pull/3","head":"abc1234def"}' \
    '{"task":"T3","event":"review","head":"abc1234def","verdict":"pass"}'
  for n in $(seq 1 30); do
    log_events "$(jq -nc --arg id "q$n" --arg text "$(printf "Question $n %.0s" {1..20})" \
      '{task: "T3", event: "asked", id: $id, text: $text, discord_message: "1564000000000000001"}')"
  done
  run_bin -0 team-inbox
  assert_equal "$output" "wrote waiting.md: 31 items"
  (($(wc -c <"$TEAM_HOME/waiting.md") > 2000))
  assert_equal "$(grep -c '^- \*\*[0-9]*\*\* T3 q' "$TEAM_HOME/waiting.md")" 30
  # An ask's text is cut to 150 characters, a title to 80; the PR, which also counts its merge,
  # ranks first.
  [[ $(grep -m 1 '^- \*\*2\*\* ' "$TEAM_HOME/waiting.md") == "- **2** T3 q1: $(printf "Question 1 %.0s" {1..20} | cut -c 1-147)... <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000001> - unblocks 1 (1 task)" ]]
  assert_equal "$(grep 'pull/3' "$TEAM_HOME/waiting.md")" \
    "- **1** T3 $(printf 'Title %.0s' {1..30} | cut -c 1-77)...: ready to merge <https://github.com/owner/proj/pull/3> - unblocks 2 (1 task, 1 PR)"
}

@test "another run holding the lock for the wait is exit 75" {
  local lock
  mkdir -p "$HOME/.local/state/agent-team"
  exec {lock}>>"$HOME/.local/state/agent-team/inbox.lock"
  flock "$lock"
  TEAM_INBOX_LOCK_SECONDS=0 run_bin -75 --separate-stderr team-inbox
  assert_equal "$stderr" "team-inbox: another run has held $HOME/.local/state/agent-team/inbox.lock for 0s; try again later"
  [[ ! -e $TEAM_HOME/waiting.md ]]
  exec {lock}>&-
}

@test "a fenced machine refuses before any call to Discord, and writes nothing" {
  mkdir -p "$HOME/.local/state/agent-team"
  echo '{"since": "2026-10-29T10:00:00Z"}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team-inbox
  assert_contains "$stderr" "is fenced since 2026-10-29T10:00:00Z: a fenced machine posts nothing to Discord"
  assert_equal "$(stub_calls curl)" ""
  [[ ! -e $TEAM_HOME/waiting.md ]]
}

@test "a worker session refuses before any call to Discord, and writes nothing" {
  local role
  for role in planner builder reviewer ops; do
    AGENT_TEAM_ROLE=$role AGENT_TEAM_TASK=T7 run_bin -1 --separate-stderr team-inbox
    assert_equal "$stderr" "team-inbox: a $role session edits nothing in Discord: that is the coordinator's; send it your message"
  done
  assert_equal "$(stub_calls curl)" ""
  [[ ! -e $TEAM_HOME/waiting.md ]]
}

@test "--item names the standing item a number stands for, by its kind, reading waiting.json alone" {
  waiting_ledger
  run_bin -0 team-inbox
  local calls
  calls=$(inbox_calls)
  run_bin -0 --separate-stderr team-inbox --item 2
  assert_equal "$output" "ask T3 plan"
  assert_equal "$stderr" ""
  run_bin -0 team-inbox --item 4
  assert_equal "$output" "ask T5 keep"
  run_bin -0 team-inbox --item 1
  assert_equal "$output" "pr T4 https://github.com/owner/proj/pull/4"
  run_bin -0 team-inbox --item 5
  assert_equal "$output" "interview T9 9999"
  assert_equal "$(inbox_calls)" "$calls"

  # It takes no lock, and a fenced machine's own check is left to the team guard fence hook.
  local lock
  exec {lock}>>"$HOME/.local/state/agent-team/inbox.lock"
  flock "$lock"
  echo '{"since": "2026-10-29T10:00:00Z"}' >"$HOME/.local/state/agent-team/fenced"
  TEAM_INBOX_LOCK_SECONDS=0 run_bin -0 team-inbox --item 3
  assert_equal "$output" "ask T3 port"
  exec {lock}>&-
  assert_equal "$(inbox_calls)" "$calls"
}

@test "--item on a number the latest post showed and that settled since says what it was" {
  waiting_ledger
  run_bin -0 team-inbox
  posted_as
  log_events '{"task":"T9","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team-inbox
  run_bin -1 --separate-stderr team-inbox --item 5
  assert_equal "$output" ""
  assert_equal "$stderr" "team-inbox: item 5 no longer waits: the list posted 2026-10-01T12:00:00Z showed it as - **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)"
}

@test "--item on a number nothing holds names the numbers that wait, or that nothing does" {
  waiting_ledger
  run_bin -0 team-inbox
  run_bin -1 --separate-stderr team-inbox --item 7
  assert_equal "$stderr" "team-inbox: no item 7 waits; the list holds 1, 2, 3, 4 and 5"
  log_events '{"task":"T3","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T5","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T9","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team-inbox
  run_bin -1 --separate-stderr team-inbox --item 5
  assert_equal "$stderr" "team-inbox: no item 5 waits; the list holds 1"
  log_events '{"task":"T4","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team-inbox
  run_bin -1 --separate-stderr team-inbox --item 1
  assert_equal "$stderr" "team-inbox: no item 1 waits; nothing waits"
  # Two numbers are joined by "and" alone.
  jq '.items = [{n: 2, kind: "ask", task: "T3", id: "a"}, {n: 6, kind: "ask", task: "T3", id: "b"}]' \
    "$TEAM_HOME/waiting.json" >"$BATS_TEST_TMPDIR/w" && mv "$BATS_TEST_TMPDIR/w" "$TEAM_HOME/waiting.json"
  run_bin -1 --separate-stderr team-inbox --item 1
  assert_equal "$stderr" "team-inbox: no item 1 waits; the list holds 2 and 6"
}

@test "--item with no waiting.json, or one it cannot read, says so" {
  run_bin -1 --separate-stderr team-inbox --item 1
  assert_equal "$stderr" "team-inbox: no waiting list yet; team-inbox writes it"
  echo '{"schema": "team-waiting/1", "items": [' >"$TEAM_HOME/waiting.json"
  run_bin -1 --separate-stderr team-inbox --item 1
  assert_contains "$stderr" "team-inbox: waiting.json cannot be read: "
  assert_contains "$stderr" "; team-inbox writes it afresh"
  echo '{"schema": "team-waiting/0", "items": []}' >"$TEAM_HOME/waiting.json"
  run_bin -1 --separate-stderr team-inbox --item 1
  assert_equal "$stderr" "team-inbox: waiting.json cannot be read: its schema is not team-waiting/1; team-inbox writes it afresh"
  assert_equal "$(stub_calls curl)" ""
}

@test "--item in a worker session is refused" {
  waiting_ledger
  run_bin -0 team-inbox
  AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run_bin -1 --separate-stderr team-inbox --item 1
  assert_equal "$stderr" "team-inbox: a builder session edits nothing in Discord: that is the coordinator's; send it your message"
}

@test "--item runs in an assistant session as for the coordinator, writing nothing, and every other form is refused to it" {
  waiting_ledger
  run_bin -0 team-inbox
  assistant_reads 0 team-inbox --item 1
  assert_equal "$output" "pr T4 https://github.com/owner/proj/pull/4"
  assistant_reads 1 team-inbox --item 999
  assert_contains "$stderr" "team-inbox: no item 999 waits; the list holds "
  local before args
  before=$(files_state)
  for args in "" --post; do
    # shellcheck disable=SC2086 # each word an argument
    AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-inbox $args
    assert_equal "$stderr" "team-inbox: an assistant session edits nothing in Discord: that is the coordinator's; send it your message"
  done
  assert_equal "$(files_state)" "$before"
}

# Each file under the team home and HOME with its sha256, one per line: what a run that writes
# nothing leaves as it was.
home_files() {
  find "$TEAM_HOME" "$HOME" -type f -print0 | sort -z | xargs -0r sha256sum
}

@test "--lines prints the waiting lines as --post shows them, numbered as a run would number them, writing no file and posting nothing" {
  waiting_ledger
  said merge-default-withdrawn all 1564100000000000001
  local before
  before=$(home_files)
  run_bin -0 --separate-stderr team-inbox --lines
  local shown=$output
  assert_equal "$stderr" ""
  # It reads the guild for the asks' links, and keeps it nowhere.
  assert_equal "$(inbox_calls)" "GET channels/1562486564871995482"
  assert_equal "$(home_files)" "$before"
  [[ ! -e $state && ! -e $TEAM_HOME/waiting.md && ! -e $TEAM_HOME/waiting.json ]]
  assert_contains "$shown" "- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)"

  # The post shows the same lines first, and waiting.md holds them.
  run_bin -0 team-inbox --post
  assert_equal "$(posted_shown | head -n "$(wc -l <<<"$shown")")" "$shown"
  assert_equal "$(waiting_shown)" "$shown"

  # A new item takes the number a run would give it, past the numbers the post showed.
  log_events '{"task":"T5","event":"asked","id":"more","text":"One more?"}'
  run_bin -0 --separate-stderr team-inbox --lines
  shown=$output
  assert_contains "$shown" "- **6** T5 more: One more? - unblocks 1 (1 task)"
  : >"$STUB_FIXTURES/inbox/calls"
  before=$(home_files)
  run_bin -0 team-inbox --lines
  assert_equal "$(inbox_calls)" ""
  assert_equal "$(home_files)" "$before"
  run_bin -0 team-inbox
  assert_equal "$(waiting_shown)" "$shown"
}

@test "--lines with nothing waiting says so, takes no lock and runs on a fenced machine, as --item does" {
  inbox_guild_kept
  local lock
  exec {lock}>>"$HOME/.local/state/agent-team/inbox.lock"
  flock "$lock"
  echo '{"since": "2026-10-29T10:00:00Z"}' >"$HOME/.local/state/agent-team/fenced"
  TEAM_INBOX_LOCK_SECONDS=0 run_bin -0 --separate-stderr team-inbox --lines
  exec {lock}>&-
  assert_equal "$output" "**Waiting on you**
Nothing waits on you."
  assert_equal "$stderr" ""
  assert_equal "$(inbox_calls)" ""
}

@test "--lines runs in an assistant session as for the coordinator, writing nothing, and a worker session is refused it" {
  waiting_ledger
  inbox_guild_kept
  run_bin -0 team-inbox
  assistant_reads 0 team-inbox --lines
  assert_equal "$output" "$(waiting_shown)"
  worker_refused team-inbox "edits nothing in Discord" --lines
}

@test "--help prints the header, and any argument but --post, its digest form, --lines or --item <n> from 1 to 999 is a usage error" {
  run_bin -0 team-inbox --help
  assert_contains "$output" "Usage: team-inbox [--post [--assistant --head <file> --tail <file> [--unblocks]] | --lines | --item <n>]"
  local args
  for args in --now "--post --post" "--post x" --item "--item 0" "--item 1000" "--item 01" "--item x" "--item -1" \
    "--item 1 2" "--post --item 1" "--item 1 --post" "--lines --post" "--lines x" "--post --lines" \
    --assistant "--post --assistant" "--post --assistant --head h" "--post --assistant --tail t" \
    "--post --head h --tail t" "--post --unblocks" "--post --assistant --head h --tail t --assistant" \
    "--post --assistant --head h --head h --tail t" "--post --assistant --head h --tail" \
    "--post --assistant --head h --tail t --unblocks --unblocks" "--lines --assistant --head h --tail t" \
    "--post --assistant --head h --tail t --lines"; do
    # shellcheck disable=SC2086 # each word an argument
    run_bin -2 team-inbox $args
    assert_contains "$output" "usage: team-inbox [--post [--assistant --head <file> --tail <file> [--unblocks]] | --lines | --item <n>]"
  done
  run_bin -0 team-inbox
  run_bin -1 team-inbox --item 999
}
