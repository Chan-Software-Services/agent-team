#!/usr/bin/env bats
# team inbox: what waits on Daniel, numbered by teamd from bin/lib/inbox-rules' items and written to
# the team home's waiting.md, printed with --lines, --json or --item, and posted fresh in
# #coordinator with --post, or as the digest in #assistant with --post --assistant, through the door
# to the stub Discord (discord_stub), the test's door, which team-for-tests starts.
# tests/team-inbox-teamd.bats holds inbox-rules' own cases and team inbox --adopt.

load helpers/common
load helpers/inbox

# The line after the items saying how they are ranked.
RANKED="-# Ranked by what each answer unblocks: its task while that waits on it, the open tasks blocked on that task, the task's ready tickets and a PR to merge; ties oldest first."
# #coordinator's channel and #assistant's.
COORDINATOR=1562486564871995482
ASSISTANT=1570965039278596199

# An opened event of task <task> titled <title>, as team-open logs it.
opened() {
  jq -nc --arg task "$1" --arg title "$2" '{ts: "2026-10-01T10:00:00Z", task: $task, event: "opened", project: "agent-team",
    path: "feature", type: "feat", title: $title, branch: "feat/\($task)", base: "dev", base_sha: "0123456", worktree: "/w/\($task)"}'
}

# Append the events given, one JSON object each, to the ledger, dated in order. They are written by
# hand, outside teamd's append, which teamd reads only when it next plans the list, after the answer
# it is giving: so the test's teamd is stopped, and the next call starts one that reads them all.
log_events() {
  local event
  for event; do jq -c '{ts: "2026-10-01T11:00:00Z"} + .' <<<"$event" >>"$TEAM_HOME/ledger.jsonl"; done
  teamd_test_stop
}

setup() {
  sandbox
  # The registry and the content scanner's values files, so a post gets past the scan.
  scan_registry
  # The guild #coordinator is in, which the asks' links name.
  inbox_guild_kept
}

# A ledger with something of every kind waiting, and as much that does not: T3's two open asks
# (one with its question's message, one logged by hand) and its settled one, T5's ask with no
# thread to link, T4's PR ready to merge, T6's in review, T8's approved, T9's interview, T10's
# finished one, and closed T11's ask.
waiting_ledger() {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"conversation","conversation":"3333"}' \
    '{"task":"T3","event":"asked","id":"plan","text":"Approve the plan?\nThe rest of it.","message":"1564000000000000003"}' \
    '{"task":"T3","event":"asked","id":"port","text":"Which port?"}' \
    '{"task":"T3","event":"asked","id":"name","text":"Which name?"}' \
    '{"task":"T3","event":"answered","id":"name","answer":"Kim"}'
  opened T5 "Five" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T5","event":"asked","id":"keep","text":"Keep it?"}'
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"conversation","conversation":"4444"}' \
    '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  opened T6 "Six" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"6666666aaa"}'
  opened T8 "Eight" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T8","event":"pr","url":"https://github.com/owner/proj/pull/8","head":"8888888aaa"}' \
    '{"task":"T8","event":"review","head":"8888888aaa","verdict":"pass"}' \
    '{"task":"T8","event":"merge-approved","url":"https://github.com/owner/proj/pull/8/","message":"1564000000000000008","head":"8888888aaa"}'
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"interview-conversation","conversation":"9999"}'
  opened T10 "Ten" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T10","event":"interview-conversation","conversation":"1010"}' \
    '{"task":"T10","event":"done","role":"planner","session":"abcd1234"}'
  opened T11 "Eleven" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T11","event":"asked","id":"gone","text":"Still there?"}' \
    '{"task":"T11","event":"closed","archive":[],"returned":[],"kept":[]}'
}

# The list's items as team inbox --json numbers them, one "<n> <key>" per line.
numbers() {
  run_bin -0 team inbox --json
  jq -r '.items[] | "\(.number) \(.key)"' <<<"$output"
}

# The stub Discord's calls of <method> on paths matching <regex>, one JSON line each:
# discord_calls <method> <regex>
discord_calls() {
  [[ -e $DISCORD_STUB_DIR/calls.jsonl ]] || return 0
  jq -c --arg method "$1" --arg path "$2" 'select(.method == $method and (.path | test($path)))' \
    "$DISCORD_STUB_DIR/calls.jsonl"
}

# The channel each message went to, one per line.
channels() {
  discord_calls POST '/messages$' | jq -r '.path | capture("channels/(?<c>[0-9]+)/messages$").c'
}

# The ledger's lines of <kind>, with no ts, one per line: logged <kind>
logged() {
  jq -c --arg kind "$1" 'select(.event == $kind) | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The latest inbox-posted, with no ts.
last_posted() {
  logged inbox-posted | tail -n 1
}

# The numbers the latest post showed, as one JSON array.
posted_numbers() {
  last_posted | jq -c '[.items[].number]'
}

# The stub Discord answers the next <method> of channels/<channel>/messages with <answer>, its
# {status, body, retry_after?, after?}, and every one after it too when <keep> is given:
# discord_answers <method> <channel> <answer> [keep]
discord_answers() {
  local answer=$3
  [[ -z ${4:-} ]] || answer=$(jq -c '. + {keep: true}' <<<"$answer")
  printf '%s\n' "$answer" >"$DISCORD_STUB_DIR/answer-$1-channels_$2_messages.json"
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

# T3's 30 asks, each 220 characters, so the list goes as several messages; each links to <thread>
# (and to its message) when given: many_asks [<thread>]
many_asks() {
  local n
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  [[ -z ${1:-} ]] || log_events "{\"task\":\"T3\",\"event\":\"conversation\",\"conversation\":\"$1\"}"
  for n in $(seq 1 30); do
    log_events "$(jq -nc --arg id "q$n" --arg text "$(printf "Question $n %.0s" {1..20})" --arg thread "${1:-}" \
      '{task: "T3", event: "asked", id: $id, text: $text} + if $thread == "" then {} else {message: "1564000000000000001"} end')"
  done
}

@test "with nothing waiting it writes waiting.md, and writes no waiting.json and calls Discord for nothing" {
  discord_stub
  run_bin -0 --separate-stderr team inbox
  assert_equal "$output" "wrote waiting.md: 0 items"
  assert_equal "$stderr" ""
  # The resources and health lines are the post's alone.
  assert_equal "$(waiting_shown)" "**Waiting on you**
Nothing waits on you."
  # The file ends with its newline.
  [[ -z $(tail -c 1 "$TEAM_HOME/waiting.md") ]]
  [[ ! -e $TEAM_HOME/waiting.json && ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
}

@test "it numbers each open task's unsettled asks with their links, its PRs ready to merge and its interviews under way" {
  waiting_ledger
  run_bin -0 --separate-stderr team inbox
  assert_equal "$output" "wrote waiting.md: 5 items"
  assert_equal "$stderr" ""
  # T4's PR, which holds its task and a merge, leads; the rest each hold a task, all asked at once.
  assert_equal "$(waiting_items_shown)" "- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)
- **3** T3 port: Which port? <#3333> - unblocks 1 (1 task)
- **4** T5 keep: Keep it? - unblocks 1 (1 task)
- **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
  # --json holds each item, its number, key, start, what it unblocks and line, in the order
  # waiting.md shows them.
  run_bin -0 team inbox --json
  assert_equal "$(jq -c '.items[0], .items[1], .items[4]' <<<"$output")" \
    "{\"number\":1,\"item\":\"request/pr/https://github.com/owner/proj/pull/4\",\"key\":\"pr https://github.com/owner/proj/pull/4\",\"rule\":\"merge-ready\",\"task\":\"T4\",\"text\":\"T4 Four: ready to merge at abc1234\",\"link\":\"https://github.com/owner/proj/pull/4\",\"since\":\"2026-10-01T11:00:00Z\",\"unblocks\":{\"tasks\":1,\"tickets\":0,\"prs\":1},\"name\":\"pr T4 https://github.com/owner/proj/pull/4 at abc1234\",\"line\":\"- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)\"}
{\"number\":2,\"item\":\"request/T3/plan/2026-10-01T11:00:00Z\",\"key\":\"ask T3 plan 2026-10-01T11:00:00Z\",\"rule\":\"ask\",\"task\":\"T3\",\"text\":\"T3 plan: Approve the plan?\",\"link\":\"https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003\",\"since\":\"2026-10-01T11:00:00Z\",\"unblocks\":{\"tasks\":1,\"tickets\":0,\"prs\":0},\"name\":\"ask T3 plan\",\"line\":\"- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)\"}
{\"number\":5,\"item\":\"request/interview/T9/9999\",\"key\":\"interview T9 9999\",\"rule\":\"interview\",\"task\":\"T9\",\"text\":\"T9 Nine: interview under way\",\"link\":\"#9999\",\"since\":\"2026-10-01T11:00:00Z\",\"unblocks\":{\"tasks\":1,\"tickets\":0,\"prs\":0},\"name\":\"interview T9 9999\",\"line\":\"- **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)\"}"
  assert_equal "$(jq -r '.items[] | .line' <<<"$output")" "$(waiting_items_shown | grep '^- ')"
  [[ ! -e $TEAM_HOME/waiting.json ]]

  # One item is "1 item".
  log_events '{"task":"T3","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T4","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T9","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team inbox
  assert_equal "$output" "wrote waiting.md: 1 item"
}

@test "a walk under way is numbered as an interview is, by the thread it runs in, once, until it stops, and holds its task" {
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"conversation","conversation":"9000"}' \
    '{"task":"T9","event":"interview-conversation","conversation":"9999"}' \
    '{"task":"T9","event":"walk","state":"on","conversation_kind":"interview"}'
  opened T12 "Twelve" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T12","event":"conversation","conversation":"1212"}' \
    '{"task":"T12","event":"walk","state":"on"}'
  opened T14 "Fourteen" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T14","event":"walk","state":"on"}'
  run_bin -0 team inbox
  assert_equal "$output" "wrote waiting.md: 3 items"
  # An interview walk is no interview too, and a walk with no thread to link still shows.
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: walk under way <#9999> - unblocks 1 (1 task)
- **2** T12 Twelve: walk under way <#1212> - unblocks 1 (1 task)
- **3** T14 Fourteen: walk under way - unblocks 1 (1 task)
$RANKED"
  run_bin -0 team inbox --json
  assert_equal "$(jq -c '.items[0] | {key, rule, link}' <<<"$output")" \
    '{"key":"walk T9 2026-10-01T11:00:00Z","rule":"walk","link":"#9999"}'
  # --item names a walk by its task and thread, or its task alone with none.
  run_bin -0 team inbox --item 1
  assert_equal "$output" "walk T9 9999"
  run_bin -0 team inbox --item 3
  assert_equal "$output" "walk T14"
  # Stopped, an interview's thread goes back to being an interview, and a task's walk leaves the
  # list.
  log_events '{"task":"T9","event":"walk","state":"off"}' '{"task":"T12","event":"walk","state":"off"}' \
    '{"task":"T14","event":"walk","state":"off"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
  # A walk left on ends with its task.
  log_events '{"task":"T12","event":"walk","state":"on"}' \
    '{"task":"T12","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
}

@test "an open topic is one item, topic under way in its thread, keyed as an interview and counting 0, from its interview-thread to its close" {
  jq -nc '{ts: "2026-10-01T10:00:00Z", task: "T12", event: "opened", project: "agent-team", path: "topic",
    type: "research", title: "Twelve", branch: "research/T12-twelve", base: "dev", base_sha: "0123456",
    worktree: "/w/T12", message: "1564000000000000012", channel: "1562486564871995482"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"interview-conversation","conversation":"9999"}'
  # Before its thread, a topic waits on nothing.
  run_bin -0 team inbox
  assert_equal "$output" "wrote waiting.md: 1 item"
  log_events '{"task":"T12","event":"interview-conversation","conversation":"1212"}' \
    '{"task":"T12","event":"launch","role":"topic","session":"abcd1234","name":"T12-topic"}'
  run_bin -0 --separate-stderr team inbox
  assert_equal "$output" "wrote waiting.md: 2 items"
  assert_equal "$stderr" ""
  # It holds no task, so it ranks after the interview that does.
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
- **2** T12 Twelve: topic under way <#1212> - unblocks 0
$RANKED"
  run_bin -0 team inbox --json
  assert_equal "$(jq -c '.items[1] | del(.item)' <<<"$output")" \
    '{"number":2,"key":"interview T12 1212","rule":"topic","task":"T12","text":"T12 Twelve: topic under way","link":"#1212","since":"2026-10-01T11:00:00Z","unblocks":{"tasks":0,"tickets":0,"prs":0},"name":"interview T12 1212","line":"- **2** T12 Twelve: topic under way <#1212> - unblocks 0"}'
  run_bin -0 team inbox --item 2
  assert_equal "$output" "interview T12 1212"
  # A done of its session or of a planner ends no topic, as it ends an interview; its close does.
  log_events '{"task":"T12","event":"done","role":"topic","session":"abcd1234"}' \
    '{"task":"T12","event":"done","role":"planner","session":"abcd1234"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | sed -n 2p)" "- **2** T12 Twelve: topic under way <#1212> - unblocks 0"
  log_events '{"task":"T12","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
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
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown)" "- **1** T20 plan: Approve the plan? - unblocks 3 (1 task, 2 tickets)
- **2** T21 a: A? - unblocks 2 (2 tasks)
- **3** T25 c: C? - unblocks 1 (1 task)
- **4** T22 b: B? - unblocks 1 (1 task)
- **5** T26 d: D? - unblocks 0
$RANKED"
  run_bin -0 team inbox --json
  assert_equal "$(jq -c '.items[0] | {since, unblocks}' <<<"$output")" \
    '{"since":"2026-10-01T11:00:00Z","unblocks":{"tasks":1,"tickets":2,"prs":0}}'

  # Once T21's ask is answered and T20's 01 is done, T20 still leads; a number keeps its item.
  log_events '{"task":"T21","event":"answered","id":"a","answer":"yes"}' \
    '{"task":"T20","event":"ticket-done","ticket":"01","commits":["1f2f4a1"]}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | sed -n 1,2p)" "- **1** T20 plan: Approve the plan? - unblocks 3 (1 task, 2 tickets)
- **3** T25 c: C? - unblocks 1 (1 task)"
}

@test "a PR ready to merge counts its merge, as does an ask naming it, and a task whose tickets cannot be read counts none" {
  registry
  ready_pr T4 proj 4
  log_events '{"ts":"2026-10-01T12:00:00Z","task":"T4","event":"asked","id":"merge","text":"Merge https://github.com/owner/proj/pull/4?"}'
  ticketed T7 "01-a None" "bad"
  log_events '{"ts":"2026-10-01T10:30:00Z","task":"T7","event":"asked","id":"x","text":"X?"}'
  run_bin -0 team inbox
  # The PR, its first pr event at 11:00, is older than the ask about it.
  assert_equal "$(waiting_items_shown | sed -n 1,3p)" "- **1** T4 Task T4: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T4 merge: Merge https://github.com/owner/proj/pull/4? - unblocks 2 (1 task, 1 PR)
- **3** T7 x: X? - unblocks 1 (1 task)"
}

@test "an ask naming a PR is listed with the PR, and a merge-approved of it settles both" {
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}' \
    '{"task":"T4","event":"asked","id":"merge","text":"Merge https://github.com/owner/proj/pull/4?"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 merge: Merge https://github.com/owner/proj/pull/4? - unblocks 2 (1 task, 1 PR)
- **2** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED"
  log_events '{"task":"T4","event":"merge-approved","url":"https://github.com/owner/proj/pull/4","message":"1564000000000000004","head":"abc1234def"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "a PR whose latest review, a pass logged through team-log, sent findings back is not ready to merge until a pass sends none" {
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}'
  local counts='findings=blocking:0,correctness:1,security:0,real-data:0,note-change:0,note-before:0'
  run_bin -0 team-log T4 review verdict=pass head=abc1234def "$counts" sent_back=1 guarded=none
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
  run_bin -0 team-log T4 review verdict=pass head=abc1234def "$counts" sent_back=none guarded=none
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "a PR whose head passed only before the PR was opened is not ready to merge until a review of the PR passes" {
  # A gated project's order: the head is reviewed, then the gate pushes it and opens the PR.
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  local pr='{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}'
  log_events '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}' \
    '{"task":"T4","event":"gate-run","run":"gate-1","head":"abc1234def","outcome":"pushed"}' \
    "$pr"
  local nothing="**Waiting on you**
Nothing waits on you."
  run_bin -0 team inbox --lines
  assert_equal "$output" "$nothing"

  log_events '{"task":"T4","event":"review","head":"abc1234def","verdict":"findings","sent_back":[2]}'
  run_bin -0 team inbox --lines
  assert_equal "$output" "$nothing"

  # Reported again after a round that only edited its body: still no review of the PR passed.
  log_events "$pr"
  run_bin -0 team inbox --lines
  assert_equal "$output" "$nothing"

  log_events '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  run_bin -0 team inbox --lines
  assert_contains "$output" "T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4>"

  # Logged again over a head a review of the PR passed, a merge of the base's say, it stays ready,
  # whether or not the URL ends in a slash.
  log_events '{"task":"T4","event":"review","head":"fed9876cba","verdict":"pass"}' \
    '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4/","head":"fed9876cba"}'
  run_bin -0 team inbox --lines
  assert_contains "$output" "T4 Four: ready to merge at fed9876 <https://github.com/owner/proj/pull/4/>"

  # Another PR takes its place, and no review of that one has passed.
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/9","head":"fed9876cba"}'
  run_bin -0 team inbox --lines
  assert_equal "$output" "$nothing"
}

@test "a merged PR, a later commit under review, and a closed task leave the list, and what stands keeps its number" {
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  opened T6 "Six" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6/","head":"6666666aaa"}' \
    '{"task":"T6","event":"review","head":"6666666aaa","verdict":"pass"}'
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"interview-conversation","conversation":"9999"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T6 Six: ready to merge at 6666666 <https://github.com/owner/proj/pull/6/> - unblocks 2 (1 task, 1 PR)
- **3** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED"
  # A PR's key drops its URL's trailing slash.
  assert_equal "$(numbers | sed -n 2p)" "2 pr https://github.com/owner/proj/pull/6"
  # Approved at an older head, a PR still waits on Daniel's word for the new one.
  log_events '{"task":"T4","event":"merge-approved","url":"https://github.com/owner/proj/pull/4","message":"1564000000000000004","head":"abc1234def"}' \
    '{"task":"T4","event":"merged","pr":4,"merge":"9999999aaa","head":"abc1234def","by":"x","url":"https://github.com/owner/proj/pull/4"}' \
    '{"task":"T6","event":"merge-approved","url":"https://github.com/owner/proj/pull/6","message":"1564000000000000006","head":"5555555aaa"}' \
    '{"task":"T9","event":"plan-approved","by":"Daniel"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **2** T6 Six: ready to merge at 6666666 <https://github.com/owner/proj/pull/6/> - unblocks 2 (1 task, 1 PR)
$RANKED"
  log_events '{"task":"T6","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."
}

@test "a PR whose per-head word stands through a passing review of a new head is left out, and a review that found something after the word lists it" {
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}' \
    '{"task":"T4","event":"merge-approved","url":"https://github.com/owner/proj/pull/4/","message":"1564000000000000004","head":"abc1234def"}'
  opened T6 "Six" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"6666666aaa"}' \
    '{"task":"T6","event":"review","head":"6666666aaa","verdict":"pass"}' \
    '{"task":"T6","event":"merge-approved","url":"https://github.com/owner/proj/pull/6","message":"1564000000000000006","head":"6666666aaa"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."

  # A merge of the base moves each head on: T4's re-review passes, so the word stands; T6's finds
  # something before it passes, which ends the word, so T6 waits on Daniel's word again.
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"4444444bbb"}' \
    '{"task":"T4","event":"review","head":"4444444bbb","verdict":"pass"}' \
    '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"7777777bbb"}' \
    '{"task":"T6","event":"review","head":"7777777bbb","verdict":"findings","sent_back":["1"]}' \
    '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"8888888ccc"}' \
    '{"task":"T6","event":"review","head":"8888888ccc","verdict":"pass"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T6 Six: ready to merge at 8888888 <https://github.com/owner/proj/pull/6> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "an item keeps its number while it stands, and a new item takes the lowest number no standing item holds" {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"conversation","conversation":"3333"}' \
    '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}' \
    '{"task":"T3","event":"asked","id":"c","text":"C?"}'
  run_bin -0 team inbox
  assert_equal "$(numbers)" "1 ask T3 a 2026-10-01T11:00:00Z
2 ask T3 b 2026-10-01T11:00:00Z
3 ask T3 c 2026-10-01T11:00:00Z"
  log_events '{"task":"T3","event":"answered","id":"a","answer":"yes"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **2** T3 b: B? <#3333> - unblocks 1 (1 task)
- **3** T3 c: C? <#3333> - unblocks 1 (1 task)
$RANKED"
  # T2's new ask, asked with T3's and listed first by its task, takes the free 1; T3's next takes 4.
  opened T2 "Two" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T2","event":"asked","id":"d","text":"D?"}' \
    '{"task":"T3","event":"asked","id":"e","text":"E?"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T2 d: D? - unblocks 1 (1 task)
- **2** T3 b: B? <#3333> - unblocks 1 (1 task)
- **3** T3 c: C? <#3333> - unblocks 1 (1 task)
- **4** T3 e: E? <#3333> - unblocks 1 (1 task)
$RANKED"
}

@test "a PR of a moved repo is keyed and linked under its new owner" {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}'
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/chanjdaniel/Conventioner/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  assert_equal "$(numbers)" "1 pr https://github.com/Chan-Software-Services/Conventioner/pull/4
2 ask T3 a 2026-10-01T11:00:00Z"
  assert_equal "$(waiting_items_shown | sed -n 1p)" \
    "- **1** T4 Four: ready to merge at abc1234 <https://github.com/Chan-Software-Services/Conventioner/pull/4> - unblocks 2 (1 task, 1 PR)"
  run_bin -0 team inbox --item 1
  assert_equal "$output" "pr T4 https://github.com/Chan-Software-Services/Conventioner/pull/4 at abc1234"
}

@test "a number a post on its way out shows goes to no other item, before the post is logged and after" {
  discord_stub
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}'
  local hold="$DISCORD_STUB_DIR/hold-POST-channels_${COORDINATOR}_messages" posting tick
  touch "$hold"
  "$REPO_ROOT/bin/team" inbox --post >"$BATS_TEST_TMPDIR/posted" 2>&1 3>&- &
  posting=$!
  for ((tick = 0; tick < 200; tick++)); do
    ! grep -qs '"method":"POST"' "$DISCORD_STUB_DIR/calls.jsonl" || break
    pause 0.05
  done
  grep -q '"method":"POST"' "$DISCORD_STUB_DIR/calls.jsonl"
  # b settles and c is asked while Discord holds the post that shows b as 2.
  run_bin -0 team-log T3 answered id=b answer=no
  run_bin -0 team-log T3 asked id=c text="C?"
  run_bin -0 team inbox --json
  assert_equal "$(jq -r '.items[] | "\(.number) \(.name)"' <<<"$output")" "1 ask T3 a
3 ask T3 c"
  rm "$hold"
  wait "$posting"
  assert_equal "$(posted_numbers)" '[1,2]'
  run_bin -1 --separate-stderr team inbox --item 2
  assert_contains "$stderr" "item 2 no longer waits: the list posted "
  # A post that failed shows nothing, so it keeps no number.
  run_bin -0 team-log T3 answered id=a answer=no
  discord_answers POST "$COORDINATOR" '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}'
  run_bin -1 team inbox --post
  run_bin -0 team inbox --post
  assert_equal "$(posted_numbers)" '[3]'
  run_bin -0 team-log T3 asked id=d text="D?"
  run_bin -0 team inbox --item 1
  assert_equal "$output" "ask T3 d"
}

@test "a number the latest post showed is not given to a new item until the next post frees it, and a re-asked id is a new item" {
  discord_stub
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}'
  run_bin -0 team inbox --post
  assert_equal "$(posted_numbers)" '[1,2]'
  # a settles and is asked again: the new ask is a new item, which skips the 1 the post showed.
  log_events '{"task":"T3","event":"answered","id":"a","answer":"no"}' \
    '{"ts":"2026-10-01T12:30:00Z","task":"T3","event":"asked","id":"a","text":"A, again?"}'
  assert_equal "$(numbers)" "2 ask T3 b 2026-10-01T11:00:00Z
3 ask T3 a 2026-10-01T12:30:00Z"
  # A list keeps the post as it was.
  assert_equal "$(logged inbox-posted | wc -l)" 1
  # A post showing 2 and 3 frees 1.
  run_bin -0 team inbox --post
  assert_equal "$(posted_numbers)" '[2,3]'
  log_events '{"ts":"2026-10-01T13:00:00Z","task":"T3","event":"asked","id":"c","text":"C?"}'
  run_bin -0 team inbox
  # Each holds its task alone, so they stand oldest first, whatever their numbers.
  assert_equal "$(waiting_items_shown)" "- **2** T3 b: B? - unblocks 1 (1 task)
- **3** T3 a: A, again? - unblocks 1 (1 task)
- **1** T3 c: C? - unblocks 1 (1 task)
$RANKED"
}

@test "two runs over the same ledger and readings leave waiting.md byte for byte the same, with no time of the run in it" {
  waiting_ledger
  hold_lease home-pc >/dev/null
  run_bin -0 team inbox
  cp "$TEAM_HOME/waiting.md" "$BATS_TEST_TMPDIR/"
  sleep 1
  teamd_test_stop
  run_bin -0 team inbox
  cmp "$BATS_TEST_TMPDIR/waiting.md" "$TEAM_HOME/waiting.md"
  run -1 grep -q '<t:' "$TEAM_HOME/waiting.md"
}

@test "with no guild kept it links each ask to its thread alone, and names a withdrawal's message in its channel" {
  rm "$HOME/.local/state/agent-team/inbox.json"
  waiting_ledger
  said merge-default-withdrawn all 1564100000000000001
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown | sed -n 2p)" "- **2** T3 plan: Approve the plan? <#3333> - unblocks 1 (1 task)"
  assert_equal "$(waiting_items_shown | tail -n 1)" \
    "-# Default merge word withdrawn for every project since message 1564100000000000001 in <#$COORDINATOR>"
}

@test "--post writes the list, then posts it as a new message with the resources line and the foot, pinging no one and previewing nothing" {
  discord_stub
  waiting_ledger
  said merge-default-withdrawn all 1564100000000000001
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" ""
  assert_equal "$output" "wrote waiting.md: 5 items
posted https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1561000000000001001"
  assert_equal "$(channels)" "$COORDINATOR"
  assert_equal "$(discord_calls POST . | jq -c '.body | del(.content, .nonce, .enforce_nonce)')" '{"allowed_mentions":{"parse":[]},"flags":4}'
  # The post is waiting.md's lines, the resources line, then the foot.
  assert_equal "$(posted_shown | sed '$d')" "$(waiting_shown)
Resources: manual, full (90%): no reading of the machine's load yet, so no budget; load 0.5 per core"
  post_foot "$(posted_shown | tail -n 1)" waits
  # inbox-posted logs the post: its place, its message and the items it showed, as listed.
  assert_equal "$(last_posted | jq -c '[.task, .place, .messages]')" '["team","coordinator",[{"door":"discord","id":"1561000000000001001"}]]'
  run_bin -0 team inbox --json
  assert_equal "$(last_posted | jq -c .items)" "$(jq -c '[.items[] | {number, item, line}]' <<<"$output")"

  # The next post is a new message, the old one left as it was; nothing is ever edited.
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$output" "wrote waiting.md: 5 items
posted https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1561000000000001002"
  assert_equal "$(jq -r .method "$DISCORD_STUB_DIR/calls.jsonl" | paste -sd ' ')" "POST POST"
  assert_equal "$(last_posted | jq -r '.messages[].id')" 1561000000000001002
  [[ -f $DISCORD_STUB_DIR/message-$COORDINATOR-1561000000000001001.json ]]
}

@test "--post shows a PR's latest head, so a head logged after a post shows in the next one and the posted line keeps the head it asked on" {
  discord_stub
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  run_bin -0 team inbox --post
  assert_equal "$(last_posted | jq -r '.items[0].line')" "- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)"
  # A fix logs a new head, and a review of it: the PR keeps its number, and the next list names the
  # new head.
  log_events '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"def5678abc"}' \
    '{"task":"T4","event":"review","head":"def5678abc","verdict":"pass"}'
  run_bin -0 team inbox --post
  assert_equal "$(last_posted | jq -r '.items[0].line')" "- **1** T4 Four: ready to merge at def5678 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)"
  assert_equal "$(logged inbox-posted | jq -r '.items[0].line | capture("at (?<head>[0-9a-f]+) ").head' | paste -sd ' ')" "abc1234 def5678"
  # A review of a head no pr event logs (a fix after findings) is the head the PR asks on too.
  log_events '{"task":"T4","event":"review","head":"0123abc9999","verdict":"pass"}'
  run_bin -0 team inbox --json
  assert_equal "$(jq -r '.items[0] | "\(.name) | \(.text)"' <<<"$output")" "pr T4 https://github.com/owner/proj/pull/4 at 0123abc | T4 Four: ready to merge at 0123abc"
}

@test "--post with no guild kept names each message by its id and channel" {
  rm "$HOME/.local/state/agent-team/inbox.json"
  discord_stub
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$output" "wrote waiting.md: 0 items
posted message 1561000000000001001 in #coordinator"
  assert_equal "$stderr" ""
}

@test "--post with nothing waiting posts the title, Nothing waits on you., the resources line and the posted foot, a withdrawal line or not" {
  discord_stub
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(posted_shown | sed '$d')" "**Waiting on you**
Nothing waits on you.
Resources: manual, full (90%): no reading of the machine's load yet, so no budget; load 0.5 per core"
  post_foot "$(posted_shown | tail -n 1)"
  assert_equal "$(posted_numbers)" '[]'

  # A withdrawal's line is no item, so nothing waits still.
  said merge-default-withdrawn all 1564100000000000001
  run_bin -0 team inbox --post
  assert_equal "$(posted_shown | sed -n 3p)" "-# Default merge word withdrawn for every project since <https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1564100000000000001>"
  post_foot "$(posted_shown | tail -n 1)"
}

@test "--post the content scanner refuses posts no message and logs no post, its checks line last; a plain run scans nothing" {
  discord_stub
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "vendor-1", "kind": "text", "value": "Larkspur Catering"}]}' \
    >"$TEAM_HOME/projects/conventioner/real-data-markers.json"
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"conversation","conversation":"3333"}' \
    '{"task":"T3","event":"asked","id":"void","text":"Void the order of Larkspur Catering?","message":"1564000000000000003"}'
  run_bin -1 --separate-stderr team inbox --post
  assert_equal "$output" ""
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  assert_contains "$stderr" "the post holds a real-data marker of project conventioner (vendor-1)"
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged inbox-posted)" ""

  # A plain run posts nothing and scans nothing, even with no owner's details to scan with.
  rm "$HOME/.config/agent-team/owner-details.json"
  run_bin -0 --separate-stderr team inbox
  assert_equal "$output" "wrote waiting.md: 1 item"
  assert_equal "$stderr" ""
  run_bin -1 --separate-stderr team inbox --post
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner; could not decide at owner."
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
}

@test "--post scans the whole post once, its resources and foot lines included, before the first of several messages" {
  discord_stub
  many_asks 3333
  # The resources line is no line of waiting.md: a marker in it, through the level's reading, is
  # refused before the first message goes.
  echo '{"schema": "team-real-data-markers/1", "markers": [{"id": "budget", "kind": "text", "value": "no reading of the machine"}]}' \
    >"$TEAM_HOME/projects/conventioner/real-data-markers.json"
  run_bin -1 --separate-stderr team inbox --post
  assert_equal "${stderr_lines[-1]}" "content-scan checks: arguments, input, secrets, owner, real-data; refused at real-data:conventioner."
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  scan_values_empty
  run_bin -0 team inbox --post
  assert_equal "$(discord_calls POST . | wc -l)" 5
}

# The posted digest's head and tail, as team-digest run writes them for team inbox --post
# --assistant.
digest_parts() {
  printf '%s\n' "**Digest: check-in**, Wed 2026-11-25 12:00 Asia/Taipei" >"$BATS_TEST_TMPDIR/head"
  printf '%s\n' "**Merged**" "- T2 Two: <https://github.com/owner/proj/pull/2>" "" "Production: all 2 checks up" >"$BATS_TEST_TMPDIR/tail"
}

DIGEST_FOOT="-# Answer by number in #coordinator, or in the linked thread; the four words count there, not here."

@test "--post --assistant posts the head, the digest's waiting lines and the tail in #assistant, and logs inbox-posted with its place" {
  discord_stub
  waiting_ledger
  digest_parts
  run_bin -0 --separate-stderr team inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR/tail"
  assert_equal "$stderr" ""
  assert_equal "$output" "wrote waiting.md: 5 items
posted https://discord.com/channels/$INBOX_GUILD/$ASSISTANT/1561000000000001001"
  # A new message in #assistant, with no resources line, no health line and no foot of
  # #coordinator's post.
  assert_equal "$(channels)" "$ASSISTANT"
  assert_equal "$(discord_calls POST . | jq -c '.body | del(.content, .nonce, .enforce_nonce)')" '{"allowed_mentions":{"parse":[]},"flags":4}'
  # Each item without what it unblocks, then the digest's foot, between the head and the tail.
  assert_equal "$(posted_shown)" "$(cat "$BATS_TEST_TMPDIR/head")

$(waiting_shown | sed -E '/^- \*\*[0-9]+\*\* /s/ - unblocks [0-9]+( \([^()]*\))?$//')
$DIGEST_FOOT

$(cat "$BATS_TEST_TMPDIR/tail")"
  [[ $(posted_shown) != *" - unblocks "* ]]
  # inbox-posted logs the post in #assistant: its place, its message and the items it showed.
  assert_equal "$(last_posted | jq -c '[.place, [.messages[].id], [.items[].number]]')" '["assistant",["1561000000000001001"],[1,2,3,4,5]]'

  # With --unblocks, as at the before-the-night slot, each item keeps what it unblocks.
  run_bin -0 team inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR/tail" --unblocks
  assert_contains "$(posted_shown)" "- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)"
  assert_equal "$(last_posted | jq -r .place)" assistant
}

@test "the numbers a digest showed hold until the next post, which may be #coordinator's" {
  discord_stub
  digest_parts
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}'
  run_bin -0 team inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR/tail"
  assert_equal "$(posted_numbers)" '[1,2]'
  # a settles and c is asked: c skips the 1 the digest showed.
  log_events '{"task":"T3","event":"answered","id":"a","answer":"no"}' \
    '{"task":"T3","event":"asked","id":"c","text":"C?"}'
  assert_equal "$(numbers)" "2 ask T3 b 2026-10-01T11:00:00Z
3 ask T3 c 2026-10-01T11:00:00Z"
  # #coordinator's post shows 2 and 3, which frees 1.
  run_bin -0 team inbox --post
  assert_equal "$(last_posted | jq -c '[.place, [.items[].number]]')" '["coordinator",[2,3]]'
  log_events '{"ts":"2026-10-01T12:00:00Z","task":"T3","event":"asked","id":"d","text":"D?"}'
  assert_equal "$(numbers | tail -n 1)" "1 ask T3 d 2026-10-01T12:00:00Z"
}

@test "--post --assistant refuses a head or tail it cannot read before anything, and fails at the door with no #assistant channel" {
  # With TEAM_ASSISTANT_CHANNEL empty there is no #assistant channel for the door.
  export TEAM_ASSISTANT_CHANNEL=''
  discord_stub
  digest_parts
  run_bin -1 --separate-stderr team inbox --post --assistant --head "$BATS_TEST_TMPDIR/none" --tail "$BATS_TEST_TMPDIR/tail"
  assert_equal "$stderr" "cannot read --head $BATS_TEST_TMPDIR/none"
  run_bin -1 --separate-stderr team inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR"
  assert_equal "$stderr" "cannot read --tail $BATS_TEST_TMPDIR"
  [[ ! -e $TEAM_HOME/waiting.md ]]
  # The door says there is no #assistant channel, and nothing is posted.
  run_bin -1 --separate-stderr team inbox --post --assistant --head "$BATS_TEST_TMPDIR/head" --tail "$BATS_TEST_TMPDIR/tail"
  assert_equal "$stderr" "door-discord could not do the post of the digest: no assistant channel is set: the assistant line of bin/lib/discord-channels, or TEAM_ASSISTANT_CHANNEL"
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged inbox-posted)" ""
}

@test "a post over 2000 characters goes as several messages, each at most 2000, cut only between lines, in order" {
  discord_stub
  many_asks 3333
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" ""
  assert_equal "$output" "wrote waiting.md: 30 items
posted https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1561000000000001001
posted https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1561000000000001002
posted https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1561000000000001003
posted https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1561000000000001004
posted https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1561000000000001005"
  assert_equal "$(last_posted | jq -c '[.messages[].id]')" \
    '["1561000000000001001","1561000000000001002","1561000000000001003","1561000000000001004","1561000000000001005"]'
  # Each message is at most 2000 characters, packed: the next message's first line would not fit.
  local sizes firsts n
  mapfile -t sizes < <(discord_calls POST . | jq -r '.body.content | length')
  mapfile -t firsts < <(discord_calls POST . | jq -r '.body.content | split("\n")[0] | length')
  assert_equal "${#sizes[@]}" 5
  for n in 0 1 2 3 4; do
    ((sizes[n] <= 2000))
    ((n == 4 || sizes[n] + 1 + firsts[n + 1] > 2000))
  done
  # Joined, they are the whole post: every line whole, the list's, the resources line, the foot.
  assert_equal "$(posted_shown | sed '$d')" "$(waiting_shown)
Resources: manual, full (90%): no reading of the machine's load yet, so no budget; load 0.5 per core"
  assert_equal "$(posted_shown | grep -c '^- \*\*[0-9]*\*\* T3 q')" 30
  post_foot "$(posted_shown | tail -n 1)" waits
}

@test "a post whose later message fails logs the messages that went and the items they showed, and exits as Discord's refusal says" {
  discord_stub
  many_asks
  # The second message is rate-limited past the job's deadline: the first is logged, with the
  # items its lines showed.
  discord_answers POST "$COORDINATOR" '{"status": 429, "body": {"message": "You are being rate limited.", "retry_after": 3600, "global": false}, "retry_after": 3600, "after": 1}'
  run_bin -75 --separate-stderr team inbox --post
  assert_equal "$output" ""
  assert_equal "$stderr" "door-discord could not do the post of the list's message 2 of 4: Discord is rate-limiting the bot (429) on POST channels/$COORDINATOR/messages: try again in 3600 s, past the job's deadline; message 2 of 4 was not posted, and the 1 before it went: 1561000000000001001"
  assert_equal "$(last_posted | jq -c '[.messages[].id]')" '["1561000000000001001"]'
  local shown
  shown=$(last_posted | jq -r '.items[].number' | paste -sd ' ')
  assert_equal "$shown" "$(jq -r .content "$DISCORD_STUB_DIR/message-$COORDINATOR-1561000000000001001.json" | sed -nE 's/^- \*\*([0-9]+)\*\* .*/\1/p' | paste -sd ' ')"
  [[ -n $shown && $shown != *30 ]]

  # A refusal of another kind is exit 1, naming Discord's reason.
  discord_answers POST "$COORDINATOR" '{"status": 403, "body": {"message": "Missing Access", "code": 50001}, "after": 1}'
  run_bin -1 --separate-stderr team inbox --post
  assert_equal "$stderr" "door-discord could not do the post of the list's message 2 of 4: Discord refused POST channels/$COORDINATOR/messages (403 Forbidden): Missing Access; message 2 of 4 was not posted, and the 1 before it went: 1561000000000001002"
  assert_equal "$(last_posted | jq -c '[.messages[].id]')" '["1561000000000001002"]'
}

@test "a post whose first message fails logs no inbox-posted and exits as Discord's refusal says, waiting.md written" {
  discord_stub
  waiting_ledger
  discord_answers POST "$COORDINATOR" '{"status": 429, "body": {"message": "You are being rate limited.", "retry_after": 3600, "global": false}, "retry_after": 3600}'
  run_bin -75 --separate-stderr team inbox --post
  assert_equal "$output" ""
  assert_equal "$stderr" "door-discord could not do the post of the list: Discord is rate-limiting the bot (429) on POST channels/$COORDINATOR/messages: try again in 3600 s, past the job's deadline; nothing was posted"
  assert_equal "$(logged inbox-posted)" ""
  assert_equal "$(waiting_items_shown | sed -n 2p)" "- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)"

  discord_answers POST "$COORDINATOR" '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}'
  run_bin -1 --separate-stderr team inbox --post
  assert_equal "$stderr" "door-discord could not do the post of the list: Discord refused POST channels/$COORDINATOR/messages (403 Forbidden): Missing Access; nothing was posted"
  assert_equal "$(logged inbox-posted)" ""
}

@test "a list after a post skips the numbers it showed for new items, and the next post frees the numbers of the items settled before it" {
  discord_stub
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T3","event":"asked","id":"b","text":"B?"}'
  run_bin -0 team inbox --post
  # a settles and c is asked: c skips the 1 the post showed.
  log_events '{"task":"T3","event":"answered","id":"a","answer":"no"}' \
    '{"task":"T3","event":"asked","id":"c","text":"C?"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **2** T3 b: B? - unblocks 1 (1 task)
- **3** T3 c: C? - unblocks 1 (1 task)
$RANKED"
  # The next post shows 2 and 3, which frees 1 for d.
  run_bin -0 team inbox --post
  assert_equal "$(posted_numbers)" '[2,3]'
  log_events '{"ts":"2026-10-01T12:00:00Z","task":"T3","event":"asked","id":"d","text":"D?"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **2** T3 b: B? - unblocks 1 (1 task)
- **3** T3 c: C? - unblocks 1 (1 task)
- **1** T3 d: D? - unblocks 1 (1 task)
$RANKED"
}

@test "a post's inbox-posted is pushed to the team home's origin at once, as team ask's lines are" {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"asked","id":"a","text":"A?"}'
  local origin
  origin=$(hold_lease)
  discord_stub
  run_bin -0 team inbox --post
  # A holder that steals the lease after a crash reads origin's ledger, so the post's numbers are
  # there at once.
  assert_equal "$(git -C "${origin:?}" show dev:ledger.jsonl | jq -c 'select(.event == "inbox-posted") | [.items[].number]')" '[1]'
}

@test "--post without the token is refused at the door, nothing posted and no inbox-posted logged" {
  discord_stub
  waiting_ledger
  mv "$HOME/.claude/channels/discord/.env" "$BATS_TEST_TMPDIR/env"
  teamd_test_stop
  run_bin -1 --separate-stderr team inbox --post
  assert_equal "$stderr" "door-discord could not do the post of the list: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env"
  assert_equal "$output" ""
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged inbox-posted)" ""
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
  log_events "$(jq -nc --arg kind "$1" --arg scope "$2" --arg message "$3" --arg channel "${4:-$COORDINATOR}" \
    --arg task "${5:-T4}" '{task: $task, event: $kind, scope: $scope, message: $message, channel: $channel}')"
}

@test "a PR the default word covers waits on no word of Daniel's, while the team's own project's and one with no approval are listed" {
  registry
  approved_pr T4 proj 4
  approved_pr T5 conv 5
  approved_pr T6 agent-team 6
  ready_pr T7 proj 7
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown)" "- **1** T6 Task T6: ready to merge at abc1234 <https://github.com/owner/agent-team/pull/6> - unblocks 2 (1 task, 1 PR)
- **2** T7 Task T7: ready to merge at abc1234 <https://github.com/owner/proj/pull/7> - unblocks 2 (1 task, 1 PR)
$RANKED"

  # A refused default merge comes back as an ask naming the PR's URL, which merge-approved settles.
  log_events '{"task":"T4","event":"asked","id":"merge-4","text":"Merge https://github.com/owner/proj/pull/4 at abc1234?"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | head -n 1)" \
    "- **3** T4 merge-4: Merge https://github.com/owner/proj/pull/4 at abc1234? - unblocks 2 (1 task, 1 PR)"
  assert_equal "$(waiting_items_shown | grep -c 'pull/4')" 1
  log_events '{"task":"T4","event":"merge-approved","url":"https://github.com/owner/proj/pull/4","message":"1564000000000000003","head":"abc1234def"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/4')" 0

  # A review that found a guarded area brings its PR back.
  log_events '{"task":"T5","event":"review","head":"abc1234def","verdict":"pass","guarded":["ci"],
    "findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0}}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep 'pull/5')" "- **3** T5 Task T5: ready to merge at abc1234 <https://github.com/owner/conv/pull/5> - unblocks 2 (1 task, 1 PR)"
}

@test "a PR in the merge queue is left out of the PRs ready to merge, until the queue drops it" {
  registry
  ready_pr T7 proj 7
  ready_pr T8 conv 8
  # Listed while no word covers it on the ledger, as a PR whose default word was withdrawn since
  # team-merge queued it would be.
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
  log_events '{"task":"T7","event":"queued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","project":"proj"}'
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 0
  assert_equal "$(waiting_items_shown | grep -c 'pull/8')" 1
  log_events '{"task":"T7","event":"dequeued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","reason":"GitHub gives no reason"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
}

@test "a PR the merge queue dropped for a failure of its own is not listed as ready to merge, until a head is logged after the drop" {
  registry
  ready_pr T7 proj 7
  log_events '{"task":"T7","event":"queued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","project":"proj"}' \
    '{"task":"T7","event":"dequeued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","reason":"GitHub gives no reason",
      "failed":[{"name":"test","class":"pr","kind":"check","link":"","step":""}]}'
  # The round is the builder's: Daniel's word on the head that failed its trial merge is not asked
  # for.
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 0
  # The fixed head, reviewed and passed, waits on the word again.
  log_events '{"task":"T7","event":"pr","url":"https://github.com/owner/proj/pull/7","head":"bcd2345efa"}' \
    '{"task":"T7","event":"review","head":"bcd2345efa","verdict":"pass","guarded":[],
      "findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0}}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
}

@test "a PR the merge queue dropped for a check the base's rules require is not listed as ready to merge, until it is queued again, and Daniel's word on its head still stands" {
  registry
  ready_pr T7 proj 7
  ready_pr T8 proj 8
  # T8 has Daniel's per-head word; T7 none, so it waits on one.
  log_events '{"task":"T8","event":"merge-approved","url":"https://github.com/owner/proj/pull/8","message":"1564000000000000008","head":"abc1234def"}'
  local pr
  for pr in 7 8; do
    log_events "{\"task\":\"T$pr\",\"event\":\"queued\",\"url\":\"https://github.com/owner/proj/pull/$pr\",\"head\":\"abc1234def\",\"project\":\"proj\"}" \
      "{\"task\":\"T$pr\",\"event\":\"dequeued\",\"url\":\"https://github.com/owner/proj/pull/$pr\",\"head\":\"abc1234def\",
        \"reason\":\"Analyze (python) never reported on the trial commit, which main's rules require\",
        \"failed\":[{\"name\":\"Analyze (python)\",\"class\":\"rules\",\"kind\":\"missing\",\"link\":\"\",\"step\":\"\"}]}"
  done
  # The fix is the base's rules or a workflow: no word is asked on the PR until it is queued again.
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown | grep -c 'pull/[78]')" 0
  # Queued again once the rules are fixed and dropped for no failure of its own, T7 waits on the
  # word again, while Daniel's word on T8's same head still stands.
  for pr in 7 8; do
    log_events "{\"task\":\"T$pr\",\"event\":\"queued\",\"url\":\"https://github.com/owner/proj/pull/$pr\",\"head\":\"abc1234def\",\"project\":\"proj\"}" \
      "{\"task\":\"T$pr\",\"event\":\"dequeued\",\"url\":\"https://github.com/owner/proj/pull/$pr\",\"head\":\"abc1234def\",\"reason\":\"GitHub gives no reason\"}"
  done
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
  assert_equal "$(waiting_items_shown | grep -c 'pull/8')" 0
}

@test "a PR whose queued names a head it has since moved past is listed as ready to merge again, with no dequeued logged" {
  registry
  ready_pr T7 proj 7
  log_events '{"task":"T7","event":"queued","url":"https://github.com/owner/proj/pull/7","head":"abc1234def","project":"proj"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 0
  # A push took it out of the queue while no team-merge waited; its new head is reviewed and passed.
  log_events '{"task":"T7","event":"pr","url":"https://github.com/owner/proj/pull/7","head":"bcd2345efa"}' \
    '{"task":"T7","event":"review","head":"bcd2345efa","verdict":"pass","guarded":[],
      "findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0}}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/7')" 1
}

@test "the team's own project's PR is listed whatever approval it has, by its repo or its path as well as by its name" {
  registry
  approved_pr T4 proj 4
  approved_pr T5 conv 5
  # conv's path is the code checkout the test's teamd runs from, whose origin is proj's repo.
  export CODE_CHECKOUT
  # shellcheck disable=SC2030 # each test is a subshell of its own
  CODE_CHECKOUT=$(make_repo conv)
  copy_bin "$CODE_CHECKOUT/bin"
  git -C "${CODE_CHECKOUT:?}" remote set-url origin https://github.com/Owner/proj/
  teamd_test_stop
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_items_shown)" "- **1** T4 Task T4: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 Task T5: ready to merge at abc1234 <https://github.com/owner/conv/pull/5> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "each withdrawal that stands is named after the items, and its PRs are listed until it is given back" {
  registry
  approved_pr T4 proj 4
  approved_pr T5 conv 5
  log_events '{"task":"T5","event":"conversation","conversation":"5555"}'
  said merge-default-withdrawn proj 1564100000000000001
  said merge-default-withdrawn task 1564100000000000002 5555 T5
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_shown)" "**Waiting on you**
- **1** T4 Task T4: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 Task T5: ready to merge at abc1234 <https://github.com/owner/conv/pull/5> - unblocks 2 (1 task, 1 PR)
$RANKED
-# Default merge word withdrawn for project proj since <https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1564100000000000001>
-# Default merge word withdrawn for T5 since <https://discord.com/channels/$INBOX_GUILD/5555/1564100000000000002>"
  run_bin -0 team inbox --json
  assert_equal "$(jq -c '.withdrawals | map(.task)' <<<"$output")" '["T4","T5"]'

  # T5's giving back leaves proj's withdrawal standing, and T5's PR merges on the default word.
  said merge-default-restored task 1564100000000000003 5555 T5
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Task T4: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED
-# Default merge word withdrawn for project proj since <https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1564100000000000001>"

  # A withdrawal of every project is one line, and a giving back of all ends every withdrawal.
  said merge-default-withdrawn all 1564100000000000004
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Task T4: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 Task T5: ready to merge at abc1234 <https://github.com/owner/conv/pull/5> - unblocks 2 (1 task, 1 PR)
$RANKED
-# Default merge word withdrawn for every project since <https://discord.com/channels/$INBOX_GUILD/$COORDINATOR/1564100000000000004>"
  said merge-default-restored all 1564100000000000005
  run_bin -0 team inbox
  assert_equal "$(waiting_shown)" "**Waiting on you**
Nothing waits on you."
}

@test "a trip of the circuit breaker is named after the items, linking the reverted PR, and its project's PRs are listed until it is given back" {
  registry
  approved_pr T4 proj 4
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | grep -c 'pull/4')" 0
  log_events "$(jq -nc '{task: "T4", event: "merge-breaker-tripped", ts: "2026-10-22T05:00:00Z", scope: "proj",
    url: "https://github.com/owner/proj/pull/3", merge: "1111111111111111111111111111111111111111", merged_at: "2026-10-22T03:00:00Z",
    revert: "abcdef0123456789abcdef0123456789abcdef01", reverted_at: "2026-10-22T04:00:00Z"}')"
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_shown)" "**Waiting on you**
- **1** T4 Task T4: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED
-# Default merge word off for project proj since 2026-10-22T05:00:00Z: the circuit breaker, abcdef0 reverted <https://github.com/owner/proj/pull/3>"
  said merge-default-restored proj 1564100000000000003
  run_bin -0 team inbox
  assert_equal "$(waiting_shown)" "**Waiting on you**
Nothing waits on you."
}

@test "the retired words' events are history: they leave no PR out and name nothing" {
  registry
  ready_pr T4 proj 4
  log_events "{\"task\":\"T4\",\"event\":\"merge-standing\",\"project\":\"all\",\"message\":\"1564100000000000001\",\"channel\":\"$COORDINATOR\"}" \
    '{"task":"T4","event":"merge-preapproved","project":"proj","ask":"plan","message":"1564000000000000001","scope":["src/"]}'
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  assert_equal "$(waiting_shown)" "**Waiting on you**
- **1** T4 Task T4: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "with an approved plan awaiting merge and the registry unreadable, every PR ready to merge is listed" {
  rm "$TEAM_HOME/projects.toml"
  approved_pr T4 proj 4
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "- **1** T4 Task T4: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
$RANKED"
}

@test "the post's resources line follows the items, naming the open tasks stowed, waiting to resume" {
  discord_stub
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
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(posted_shown | tail -n 4 | head -n 3)" "- **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
$RANKED
Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; 0.0 GiB reserved; load 0.5 per core; T5, T6 and T12 stowed, waiting to resume"
  # waiting.md holds no resources line.
  assert_equal "$(waiting_shown | tail -n 1)" "$RANKED"
}

@test "with the cores full the post's resources line says since when, in Daniel's zone, and that new work waits" {
  discord_stub
  # Manual minor on a 32 GiB machine with 12 GiB left to the team: 9.6 GiB and 3.6 cores.
  capacity_room $((12 * 1073741824)) minor
  # The load file and the reading: 24 on 12 cores, 2 per core, over the figure of 1.5.
  echo '0 24.00 0 1/200 4242' >"$TEAM_LOADAVG"
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl at
  jq -c '.load = {five: 24, cpus: 12}' "$file" >"$file.new"
  mv "$file.new" "$file"
  at=$(jq -r .at "$file")
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(posted_shown | sed '$d')" "**Waiting on you**
Nothing waits on you.
Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; 0.0 GiB reserved; load 2 per core, full since $(TZ=Pacific/Kiritimati date -d "$at" +%H:%M), so new work waits"
}

@test "when team-level fails the post's resources line is left out, and stderr says why; a plain run asks it nothing" {
  discord_stub
  echo 'not json' >"$TEAM_HOME/level.jsonl"
  run_bin -0 --separate-stderr team inbox
  assert_equal "$stderr" ""
  run_bin -0 --separate-stderr team inbox --post
  assert_contains "$stderr" "team inbox: leaves out the resources line, since team-level status failed: "
  assert_contains "$stderr" "level.jsonl has lines that are not level records"
  assert_equal "$(posted_shown | sed '$d')" "**Waiting on you**
Nothing waits on you."
}

# Replace team-timers with the bash read from stdin, in a code checkout of the test's own, which the
# next teamd runs from.
fake_timers() {
  # shellcheck disable=SC2031 # each test is a subshell of its own
  export CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  rm -f "$CODE_CHECKOUT/bin/team-timers"
  { echo '#!/usr/bin/env bash'; cat; } >"$CODE_CHECKOUT/bin/team-timers"
  chmod +x "$CODE_CHECKOUT/bin/team-timers"
  teamd_test_stop
}

@test "on the lease holder the post's health line follows the resources line, and before any record it is an unknown health" {
  hold_lease home-pc >/dev/null
  discord_stub
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" ""
  # With no record and no reading, the team is at manual full with no budget yet.
  assert_equal "$(posted_shown | sed '$d')" "**Waiting on you**
Nothing waits on you.
Resources: manual, full (90%): no reading of the machine's load yet, so no budget; load 0.5 per core
**Health**: unknown - no health record yet; the heartbeat writes one each run"
  assert_equal "$(waiting_shown)" "**Waiting on you**
Nothing waits on you."
}

@test "on a machine that is named but does not hold the lease the view has no line, so the post is as it was" {
  discord_stub
  run_bin -0 team inbox --post
  local before
  before=$(posted_shown | sed '$d')
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  teamd_test_stop
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(posted_shown | sed '$d')" "$before"
  assert_equal "$(inbox_health_shown)" ""
}

@test "with the health view unreadable, the post's health line is an unknown health with its reason, stderr says why, and it exits 0" {
  hold_lease home-pc >/dev/null
  discord_stub
  fake_timers <<'EOF'
echo "not a view"
echo "team-timers: something first" >&2
echo "team-timers: cannot read the health record $HOME/.local/state/agent-team/health.json" >&2
exit 1
EOF
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" "team inbox: shows the health as unknown, since team-timers health printed no view: team-timers: cannot read the health record ~/.local/state/agent-team/health.json"
  assert_equal "$(inbox_health_shown)" \
    "**Health**: unknown - team-timers: cannot read the health record ~/.local/state/agent-team/health.json"

  # A view printed with exit 1, a view with problems, is shown as it is.
  fake_timers <<'EOF'
echo '{"schema": "team-health/1", "machine": "home-pc", "holding": true, "ok": false, "line": "**Health**: the heartbeat last ran <t:1:R>", "problems": []}'
exit 1
EOF
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" ""
  assert_equal "$(inbox_health_shown)" "**Health**: the heartbeat last ran <t:1:R>"

  # A team-timers that prints nothing and says nothing.
  fake_timers <<<'exit 3'
  run_bin -0 --separate-stderr team inbox --post
  assert_equal "$stderr" "team inbox: shows the health as unknown, since team-timers health printed no view: team-timers health exited 3 with no view"
  assert_equal "$(inbox_health_shown)" "**Health**: unknown - team-timers health exited 3 with no view"
}

@test "a list longer than one Discord message is written whole, each line cut as its clip says" {
  local n
  opened T3 "$(printf 'Title %.0s' {1..30})" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"conversation","conversation":"3333"}' \
    '{"task":"T3","event":"pr","url":"https://github.com/owner/proj/pull/3","head":"abc1234def"}' \
    '{"task":"T3","event":"review","head":"abc1234def","verdict":"pass"}'
  for n in $(seq 1 30); do
    log_events "$(jq -nc --arg id "q$n" --arg text "$(printf "Question $n %.0s" {1..20})" \
      '{task: "T3", event: "asked", id: $id, text: $text, message: "1564000000000000001"}')"
  done
  run_bin -0 team inbox
  assert_equal "$output" "wrote waiting.md: 31 items"
  (($(wc -c <"$TEAM_HOME/waiting.md") > 2000))
  assert_equal "$(grep -c '^- \*\*[0-9]*\*\* T3 q' "$TEAM_HOME/waiting.md")" 30
  # An ask's text is cut to 150 characters, a title to 80; the PR, which also counts its merge,
  # ranks first.
  assert_equal "$(grep -m 1 '^- \*\*2\*\* ' "$TEAM_HOME/waiting.md")" \
    "- **2** T3 q1: $(printf "Question 1 %.0s" {1..20} | cut -c 1-147)... <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000001> - unblocks 1 (1 task)"
  assert_equal "$(grep 'pull/3' "$TEAM_HOME/waiting.md")" \
    "- **1** T3 $(printf 'Title %.0s' {1..30} | cut -c 1-77)...: ready to merge at abc1234 <https://github.com/owner/proj/pull/3> - unblocks 2 (1 task, 1 PR)"
}

@test "a fenced machine posts nothing and logs nothing, while it still prints and names the list it numbered and leaves waiting.md as it was" {
  discord_stub
  waiting_ledger
  mkdir -p "$HOME/.local/state/agent-team"
  # The list was numbered before the fence; a fenced teamd appends nothing.
  run_bin -0 team inbox
  echo '{"since": "2026-10-29T10:00:00Z"}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 --separate-stderr team inbox --post
  assert_contains "$stderr" "is fenced since 2026-10-29T10:00:00Z: a fenced machine posts nothing to Discord"
  assert_equal "$output" ""
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged inbox-posted)" ""
  local shown
  shown=$(waiting_shown)
  echo kept >"$TEAM_HOME/waiting.md"
  run_bin -0 team inbox
  assert_equal "$output" "waiting.md is not written, since this machine does not hold the lease: 5 items"
  assert_equal "$(cat "$TEAM_HOME/waiting.md")" kept
  run_bin -0 team inbox --lines
  assert_equal "$output" "$shown"
  run_bin -0 team inbox --item 3
  assert_equal "$output" "ask T3 port"
}

@test "a worker session posts nothing and logs nothing" {
  discord_stub
  waiting_ledger
  teamd_test_stop
  refuses_workers "edits nothing in Discord" "$REPO_ROOT/bin/team" inbox --post
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_equal "$(logged inbox-posted)" ""
}

@test "--item names the standing item a number stands for, by its kind, and calls Discord for nothing" {
  discord_stub
  waiting_ledger
  run_bin -0 team inbox
  run_bin -0 --separate-stderr team inbox --item 2
  assert_equal "$output" "ask T3 plan"
  assert_equal "$stderr" ""
  run_bin -0 team inbox --item 4
  assert_equal "$output" "ask T5 keep"
  run_bin -0 team inbox --item 1
  assert_equal "$output" "pr T4 https://github.com/owner/proj/pull/4 at abc1234"
  run_bin -0 team inbox --item 5
  assert_equal "$output" "interview T9 9999"
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
}

@test "--item on a number the latest post showed and that settled since says what it was" {
  discord_stub
  waiting_ledger
  run_bin -0 team inbox --post
  local at
  at=$(jq -r 'select(.event == "inbox-posted") | .ts' "$TEAM_HOME/ledger.jsonl")
  log_events '{"task":"T9","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -1 --separate-stderr team inbox --item 5
  assert_equal "$output" ""
  assert_equal "$stderr" "item 5 no longer waits: the list posted $at showed it as - **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)"
}

@test "--item on a number nothing holds names the numbers that wait, or that nothing does" {
  waiting_ledger
  run_bin -0 team inbox
  run_bin -1 --separate-stderr team inbox --item 7
  assert_equal "$stderr" "no item 7 waits; the list holds 1, 2, 3, 4 and 5"
  log_events '{"task":"T3","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T5","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T9","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -1 --separate-stderr team inbox --item 5
  assert_equal "$stderr" "no item 5 waits; the list holds 1"
  log_events '{"task":"T4","event":"closed","archive":[],"returned":[],"kept":[]}'
  run_bin -1 --separate-stderr team inbox --item 1
  assert_equal "$stderr" "no item 1 waits; nothing waits"
  # Two numbers are joined by "and" alone.
  opened T2 "Two" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T2","event":"asked","id":"a","text":"A?"}' \
    '{"task":"T2","event":"asked","id":"b","text":"B?"}' \
    '{"task":"T2","event":"asked","id":"c","text":"C?"}'
  run_bin -0 team inbox
  log_events '{"task":"T2","event":"answered","id":"a","answer":"yes"}'
  run_bin -1 --separate-stderr team inbox --item 1
  assert_equal "$stderr" "no item 1 waits; the list holds 2 and 3"
}

@test "--item and --lines run in an assistant session as for the coordinator, writing nothing" {
  waiting_ledger
  run_bin -0 team inbox
  assistant_reads 0 team inbox --item 1
  assert_equal "$output" "pr T4 https://github.com/owner/proj/pull/4 at abc1234"
  assistant_reads 1 team inbox --item 999
  assert_contains "$stderr" "no item 999 waits; the list holds "
  assistant_reads 0 team inbox --lines
  assert_equal "$output" "$(waiting_shown)"
}

@test "--lines prints the waiting lines as --post shows them, numbered as a list would number them, posting nothing" {
  discord_stub
  waiting_ledger
  said merge-default-withdrawn all 1564100000000000001
  run_bin -0 --separate-stderr team inbox --lines
  local shown=$output
  assert_equal "$stderr" ""
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]]
  assert_contains "$shown" "- **2** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)"

  # The post shows the same lines first, and waiting.md holds them.
  run_bin -0 team inbox --post
  assert_equal "$(posted_shown | head -n "$(wc -l <<<"$shown")")" "$shown"
  assert_equal "$(waiting_shown)" "$shown"

  # A new item takes the number a list would give it, past the numbers the post showed.
  log_events '{"task":"T5","event":"asked","id":"more","text":"One more?"}'
  run_bin -0 --separate-stderr team inbox --lines
  shown=$output
  assert_contains "$shown" "- **6** T5 more: One more? - unblocks 1 (1 task)"
  run_bin -0 team inbox
  assert_equal "$(waiting_shown)" "$shown"
}

@test "--lines with nothing waiting says so" {
  run_bin -0 --separate-stderr team inbox --lines
  assert_equal "$output" "**Waiting on you**
Nothing waits on you."
  assert_equal "$stderr" ""
}

@test "--help prints the usage, and any argument but --post, its digest form, --lines, --json or --item <n> from 1 to 999 is a usage error" {
  run_bin -0 team inbox --help
  assert_contains "$output" "Usage:
  team inbox [--lines] [--item <N>] [--json] [--adopt] [--post] [--assistant] [--head <FILE>] [--tail <FILE>] [--unblocks]"
  local args
  for args in --now "--post --post" "--post x" --item "--item 0" "--item 1000" "--item 01" "--item x" "--item -1" \
    "--item 1 2" "--post --item 1" "--item 1 --post" "--lines --post" "--lines x" "--post --lines" \
    --assistant "--post --assistant" "--post --assistant --head h" "--post --assistant --tail t" \
    "--post --head h --tail t" "--post --unblocks" "--post --assistant --head h --tail t --assistant" \
    "--post --assistant --head h --head h --tail t" "--post --assistant --head h --tail" \
    "--post --assistant --head h --tail t --unblocks --unblocks" "--lines --assistant --head h --tail t" \
    "--post --assistant --head h --tail t --lines" "--json --post" "--json --lines" \
    "--json --assistant --head h --tail t"; do
    # shellcheck disable=SC2086 # each word an argument
    run_bin -2 --separate-stderr team inbox $args
    [[ $stderr == error:* ]]
  done
  run_bin -0 team inbox
  run_bin -1 team inbox --item 999
}


# <task>'s PR <n> at the head aaaaaaa, passed with every findings count 0 and no guarded area,
# Daniel's word on it, then a fix reviewed with findings (at most <counts> of them) and a second
# reviewed clean at ccccccc: worded_then_fixed <task> <n> [<findings counts JSON object>]
worded_then_fixed() {
  local url=https://github.com/owner/proj/pull/$2 counts
  counts=$(jq -cn --argjson more "${3:-{\}}" '{blocking: 0, correctness: 0, security: 0, "real-data": 0, "note-change": 0, "note-before": 0} + $more')
  opened "$1" "Task $1" >>"$TEAM_HOME/ledger.jsonl"
  log_events "{\"task\":\"$1\",\"event\":\"pr\",\"url\":\"$url\",\"head\":\"aaaaaaa\"}" \
    "{\"task\":\"$1\",\"event\":\"review\",\"head\":\"aaaaaaa\",\"verdict\":\"pass\",\"guarded\":[],\"findings\":$counts}" \
    "{\"task\":\"$1\",\"event\":\"merge-approved\",\"url\":\"$url\",\"message\":\"156400000000000000$2\",\"head\":\"aaaaaaa\"}" \
    "{\"task\":\"$1\",\"event\":\"review\",\"head\":\"bbbbbbb\",\"verdict\":\"findings\",\"sent_back\":[\"1\"],\"findings\":$counts}" \
    "{\"task\":\"$1\",\"event\":\"pr\",\"url\":\"$url\",\"head\":\"ccccccc\"}" \
    "{\"task\":\"$1\",\"event\":\"review\",\"head\":\"ccccccc\",\"verdict\":\"pass\",\"guarded\":[],\"findings\":$counts}"
}

# The PRs the waiting list says are ready to merge, their tasks on one line.
ready_tasks() {
  run_bin -0 team inbox
  waiting_items_shown | grep -o 'T[0-9]* Task T[0-9]*: ready to merge' | cut -d' ' -f1 | sort -V | tr '\n' ' '
}

@test "on the team's own project with the App on, the waiting list leaves out a PR whose word carries on the ledger and lists one whose word does not" {
  review_app_on
  worded_then_fixed T4 4
  worded_then_fixed T6 6 '{"security": 1}'
  worded_then_fixed T8 8
  # team-merge refused to carry T8's word to its latest head.
  log_events '{"task":"T8","event":"merge-word-refused","url":"https://github.com/owner/proj/pull/8","head":"ccccccc","word":"carried","carried":"aaaaaaa","reasons":["x"]}'
  worded_then_fixed T12 12
  log_events '{"task":"T12","event":"merge-default-withdrawn","scope":"task","message":"1564000000000000099","channel":"1562486564871995482"}'
  assert_equal "$(ready_tasks)" "T6 T8 T12 "
  # A head logged after a refusal is judged again.
  log_events '{"task":"T8","event":"review","head":"ddddddd","verdict":"pass","guarded":[],"findings":{"blocking":0,"correctness":0,"security":0,"real-data":0,"note-change":0,"note-before":0}}'
  assert_equal "$(ready_tasks)" "T6 T12 "
  # With the App off the word carries nowhere.
  review_app_off
  log_events '{"task":"T4","event":"review","head":"eeeeeee","verdict":"pass"}'
  assert_equal "$(ready_tasks)" "T4 T6 T8 T12 "
}

@test "inbox-rules folds each open task's events once, however many of its rules read the state" {
  local task
  for task in T3 T4 T5; do
    opened "$task" "$task" >>"$TEAM_HOME/ledger.jsonl"
    log_events "{\"task\":\"$task\",\"event\":\"plan-approved\",\"by\":\"coordinator\",\"plan\":{}}" \
      "{\"task\":\"$task\",\"event\":\"pr\",\"url\":\"https://github.com/owner/proj/pull/${task#T}\",\"head\":\"abc1234def\"}" \
      "{\"task\":\"$task\",\"event\":\"review\",\"head\":\"abc1234def\",\"verdict\":\"pass\"}" \
      "{\"task\":\"$task\",\"event\":\"asked\",\"id\":\"keep\",\"text\":\"Keep it?\"}"
  done
  log_events '{"task":"T4","event":"denied"}' '{"task":"T5","event":"walk-message"}'
  count_lifecycle_folds
  run -0 --separate-stderr "$FOLDS_BIN/lib/inbox-rules"
  assert_equal "$(jq -c 'map(.rule) | group_by(.) | map([.[0], length])' <<<"$output")" '[["ask",3],["merge-ready",3]]'
  assert_equal "$(lifecycle_folds)" 3
}

@test "inbox-rules gives the same items by a kept fold, a fresh one and the whole ledger, and hands team-tickets the events as read" {
  local FOLDS_BIN said task
  waiting_ledger
  opened T14 "Fourteen" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T14","event":"walk","state":"on"}' '{"task":"T14","event":"walk-message"}' \
    '{"task":"T3","event":"denied","role":"builder"}' '{"task":"T3","event":"note","text":"the last"}'
  opened T12 "Twelve" | jq -c '.path = "topic"' >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T12","event":"interview-conversation","conversation":"1212"}' \
    '{"task":"T12","event":"launch","role":"topic","session":"abcd1234","name":"T12-topic"}' \
    '{"task":"T11","event":"merge-default-withdrawn","scope":"proj","message":"1564100000000000001"}'
  # The library that folds afresh wherever it gives a kept fold back, its team-tickets a stub that
  # keeps the events it is handed.
  check_lifecycle_folds
  rm "$FOLDS_BIN/team-tickets"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln "$BATS_RUN_TMPDIR/shared/stub" "$FOLDS_BIN/team-tickets"
  stub_script team-tickets <<'STUB'
[[ "$2 $3" == "--json --events" ]]
print_file "$4" >"$STUB_CALLS/events.$1"
echo '[]'
STUB
  run -0 --separate-stderr "$REPO_ROOT/bin/lib/inbox-rules"
  assert_equal "$stderr" ""
  said=$output
  assert_equal "$(jq -r 'map("\(.task) \(.rule)") | sort | join(", ")' <<<"$said")" \
    "T11 withdrawal, T12 topic, T14 walk, T3 ask, T3 ask, T4 merge-ready, T5 ask, T9 interview"
  [[ $said != *"kept fold"* ]]
  run -0 --separate-stderr "$FOLDS_BIN/lib/inbox-rules"
  assert_equal "$output" "$said"
  assert_contains "$stderr" KEPT
  assert_equal "$(grep -v KEPT <<<"$stderr")" ""
  for task in T3 T12 T14; do
    assert_equal "$(jq -c . "$STUB_CALLS/events.$task")" \
      "$(bash -c 'source "$1/bin/lib/team.sh"; task_event_array "$2"' _ "$REPO_ROOT" "$task")"
  done
  fails_on_call awk ledger-lines.awk
  run -0 --separate-stderr "$REPO_ROOT/bin/lib/inbox-rules"
  assert_equal "$output" "$said"
  assert_equal "$stderr" "inbox-rules: ledger_read: the filter of the ledger's lines failed: reading all of it"
}
