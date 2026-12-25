#!/usr/bin/env bats
# The inbox teamd keeps: bin/lib/inbox-rules' candidates, read against the list every_rule's ledger
# makes, and team inbox, which prints teamd's list_inbox answer and adopts a waiting.json left in
# the team home. tests/team-inbox.bats holds team inbox's own cases.

load helpers/common
load helpers/inbox

# The line after the items saying how they are ranked.
RANKED="-# Ranked by what each answer unblocks: its task while that waits on it, the open tasks blocked on that task, the task's ready tickets and a PR to merge; ties oldest first."

# An opened event of task <task> titled <title>, as team-open logs it.
opened() {
  jq -nc --arg task "$1" --arg title "$2" '{ts: "2026-10-01T10:00:00Z", task: $task, event: "opened", project: "agent-team",
    path: "feature", type: "feat", title: $title, branch: "feat/\($task)", base: "dev", base_sha: "0123456", worktree: "/w/\($task)"}'
}

# Append the events given, one JSON object each, to the ledger, dated <ts> (2026-10-01T11:00:00Z
# unless TS names another).
log_events() {
  local event
  for event; do jq -c --arg ts "${TS:-2026-10-01T11:00:00Z}" '{ts: $ts} + .' <<<"$event" >>"$TEAM_HOME/ledger.jsonl"; done
}

# Keep the guild for #coordinator, which the asks' links name.
keep_guild() {
  mkdir -p "$HOME/.local/state/agent-team"
  jq -nc --arg guild "$INBOX_GUILD" '{channel: "1562486564871995482", guild: $guild}' >"$HOME/.local/state/agent-team/inbox.json"
}

setup() {
  sandbox
  scan_registry
  inbox_discord
}

# A ledger with something of every rule waiting, and some that does not: T3's two open asks (one
# with its question's message) and its settled one, T5's ask with no thread to link, T4's PR ready
# to merge, T6's in review, T9's interview, T12's topic, T14's walk with no thread, T15's walk in
# its conversation, a standing withdrawal of the default word, and closed T11's ask.
every_rule() {
  opened T3 "Three" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T3","event":"conversation","conversation":"3333"}' \
    '{"task":"T3","event":"asked","id":"plan","text":"Approve the plan?\nThe rest of it.","message":"1564000000000000003"}' \
    '{"task":"T3","event":"asked","id":"port","text":"Which port?"}' \
    '{"task":"T3","event":"asked","id":"name","text":"Which name?"}' \
    '{"task":"T3","event":"answered","id":"name","answer":"Kim"}'
  opened T5 "Five" >>"$TEAM_HOME/ledger.jsonl"
  TS=2026-10-01T09:00:00Z log_events '{"task":"T5","event":"asked","id":"keep","text":"Keep it?"}'
  opened T4 "Four" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T4","event":"conversation","conversation":"4444"}' \
    '{"task":"T4","event":"pr","url":"https://github.com/owner/proj/pull/4","head":"abc1234def"}' \
    '{"task":"T4","event":"review","head":"abc1234def","verdict":"pass"}'
  opened T6 "Six" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T6","event":"pr","url":"https://github.com/owner/proj/pull/6","head":"6666666aaa"}'
  opened T9 "Nine" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T9","event":"interview-conversation","conversation":"9999"}'
  jq -nc '{ts: "2026-10-01T10:00:00Z", task: "T12", event: "opened", project: "agent-team", path: "topic",
    type: "research", title: "Twelve", branch: "research/T12-twelve", base: "dev", base_sha: "0123456",
    worktree: "/w/T12", message: "1564000000000000012", channel: "1562486564871995482"}' >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T12","event":"interview-conversation","conversation":"1212"}' \
    '{"task":"T12","event":"launch","role":"topic","session":"abcd1234","name":"T12-topic"}'
  opened T14 "Fourteen" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T14","event":"walk","state":"on"}'
  opened T15 "Fifteen" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T15","event":"conversation","conversation":"1515"}' '{"task":"T15","event":"walk","state":"on"}'
  log_events '{"task":"T4","event":"merge-default-withdrawn","scope":"proj","message":"1564100000000000001","channel":"1562486564871995482"}'
  opened T11 "Eleven" >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T11","event":"asked","id":"gone","text":"Still there?"}' \
    '{"task":"T11","event":"closed","archive":[],"returned":[],"kept":[]}'
}

# every_rule's list as waiting.md shows it with the guild kept, its items numbered in rank order:
# every_items, then the withdrawal's line.
every_items() {
  cat <<EOF
- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 keep: Keep it? - unblocks 1 (1 task)
- **3** T3 plan: Approve the plan? <https://discord.com/channels/$INBOX_GUILD/3333/1564000000000000003> - unblocks 1 (1 task)
- **4** T3 port: Which port? <#3333> - unblocks 1 (1 task)
- **5** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)
- **6** T14 Fourteen: walk under way - unblocks 1 (1 task)
- **7** T15 Fifteen: walk under way <#1515> - unblocks 1 (1 task)
- **8** T12 Twelve: topic under way <#1212> - unblocks 0
EOF
}
EVERY_WITHDRAWAL="-# Default merge word withdrawn for project proj since <https://discord.com/channels/$INBOX_GUILD/1562486564871995482/1564100000000000001>"

# Each candidate's line, numbered in its rank order, from inbox-rules' answer in $output:
# "- **<n>** <text> <<link>> - unblocks <sum> (<parts>)", or "-# <text> <<link>>" for a withdrawal.
candidate_lines() {
  jq -r '
    to_entries[] | .key as $index | .value
    | (.unblocks | [(.tasks | select(. > 0) | "\(.) task\(if . == 1 then "" else "s" end)"),
        (.tickets | select(. > 0) | "\(.) ticket\(if . == 1 then "" else "s" end)"),
        (.prs | select(. > 0) | "\(.) PR\(if . == 1 then "" else "s" end)")] | join(", ")) as $parts
    | (.text + if .link == null then "" else " <\(.link)>" end) as $shown
    | if .rule == "withdrawal" then "-# \($shown)"
      else "- **\($index + 1)** \($shown) - unblocks \(.unblocks | add)" + if $parts == "" then "" else " (\($parts))" end end' <<<"$output"
}

@test "inbox-rules prints the items in their rank order, each line waiting.md shows made from its text and link" {
  keep_guild
  every_rule
  run_bin -0 --separate-stderr lib/inbox-rules
  assert_equal "$stderr" ""
  # One JSON array on one line.
  assert_equal "$(wc -l <<<"$output")" 1
  assert_equal "$(jq -r 'map(.key) | join("\n")' <<<"$output")" "pr https://github.com/owner/proj/pull/4
ask T5 keep 2026-10-01T09:00:00Z
ask T3 plan 2026-10-01T11:00:00Z
ask T3 port 2026-10-01T11:00:00Z
interview T9 9999
walk T14 2026-10-01T11:00:00Z
walk T15 2026-10-01T11:00:00Z
interview T12 1212
withdrawal T4 2026-10-01T11:00:00Z"
  assert_equal "$(candidate_lines)" "$(every_items)
$EVERY_WITHDRAWAL"
  assert_equal "$(jq -c 'map([.rule, .item, .name])[]' <<<"$output")" \
    '["merge-ready","request/pr/https://github.com/owner/proj/pull/4","pr T4 https://github.com/owner/proj/pull/4 at abc1234"]
["ask","request/T5/keep/2026-10-01T09:00:00Z","ask T5 keep"]
["ask","request/T3/plan/2026-10-01T11:00:00Z","ask T3 plan"]
["ask","request/T3/port/2026-10-01T11:00:00Z","ask T3 port"]
["interview","request/interview/T9/9999","interview T9 9999"]
["walk","request/walk/T14/2026-10-01T11:00:00Z","walk T14"]
["walk","request/walk/T15/2026-10-01T11:00:00Z","walk T15 1515"]
["topic","request/topic/T12/1212","interview T12 1212"]
["withdrawal",null,null]'
  # Each names its task, when it began and what its answer unblocks.
  assert_equal "$(jq -c '.[] | select(.rule != "withdrawal") | [.task, .since, .unblocks]' <<<"$output")" \
    '["T4","2026-10-01T11:00:00Z",{"tasks":1,"tickets":0,"prs":1}]
["T5","2026-10-01T09:00:00Z",{"tasks":1,"tickets":0,"prs":0}]
["T3","2026-10-01T11:00:00Z",{"tasks":1,"tickets":0,"prs":0}]
["T3","2026-10-01T11:00:00Z",{"tasks":1,"tickets":0,"prs":0}]
["T9","2026-10-01T11:00:00Z",{"tasks":1,"tickets":0,"prs":0}]
["T14","2026-10-01T11:00:00Z",{"tasks":1,"tickets":0,"prs":0}]
["T15","2026-10-01T11:00:00Z",{"tasks":1,"tickets":0,"prs":0}]
["T12","2026-10-01T11:00:00Z",{"tasks":0,"tickets":0,"prs":0}]'
  assert_equal "$(jq -c '.[-1] | [.task, .since, .unblocks]' <<<"$output")" \
    '["T4","2026-10-01T11:00:00Z",{"tasks":0,"tickets":0,"prs":0}]'
}

@test "inbox-rules answers from the lines of the open tasks and of a closed one that withdrew the default word" {
  {
    opened T3 "Three"
    opened T11 "Eleven"
    opened T21 "Twenty-one"
  } >>"$TEAM_HOME/ledger.jsonl"
  log_events '{"task":"T11","event":"asked","id":"gone","text":"Still there?"}' \
    '{"task":"T21","event":"asked","id":"late","text":"Too late?"}' \
    '{"task":"T21","event":"merge-default-withdrawn","scope":"proj","message":"1564100000000000001","channel":"1562486564871995482"}' \
    '{"task":"T11","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T21","event":"closed","archive":[],"returned":[],"kept":[]}' \
    '{"task":"T3","event":"asked","id":"plan","text":"Approve the plan?"}'
  # No jq is given the whole ledger.
  fails_on_call jq "$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr lib/inbox-rules
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '.[] | [.rule, .key, .text]' <<<"$output")" '["ask","ask T3 plan 2026-10-01T11:00:00Z","T3 plan: Approve the plan?"]
["withdrawal","withdrawal T21 2026-10-01T11:00:00Z","Default merge word withdrawn for project proj since message 1564100000000000001 in"]'
}

@test "inbox-rules and the team-tickets it runs for seven tasks read the ledger once between them" {
  every_rule
  count_ledger_reads
  run_bin -0 --separate-stderr lib/inbox-rules
  assert_equal "$stderr" ""
  assert_equal "$(jq '[.[] | select(.rule != "withdrawal") | .task] | unique | length' <<<"$output")" 7
  assert_equal "$(ledger_reads inbox-rules team-tickets)" 1
}

@test "a closed task in the ledger adds no lifecycle fold to inbox-rules" {
  local before task
  every_rule
  count_lifecycle_folds
  run -0 --separate-stderr "$FOLDS_BIN/lib/inbox-rules"
  before=$(lifecycle_folds)
  ((before > 0))
  for task in T21 T22 T23; do
    opened "$task" "Closed" >>"$TEAM_HOME/ledger.jsonl"
    log_events "{\"task\":\"$task\",\"event\":\"closed\",\"archive\":[],\"returned\":[],\"kept\":[]}"
  done
  run -0 --separate-stderr "$FOLDS_BIN/lib/inbox-rules"
  assert_equal "$(lifecycle_folds)" "$before"
}

@test "a registry inbox-rules cannot read is named when the ledger shows it was needed, and not otherwise" {
  every_rule
  rm "$TEAM_HOME/projects.toml"
  run_bin -0 --separate-stderr lib/inbox-rules
  assert_equal "$stderr" ""
  assert_equal "$(jq -r '.[0].key' <<<"$output")" "pr https://github.com/owner/proj/pull/4"
  log_events '{"task":"T4","event":"plan-approved","by":"coordinator","plan":{}}'
  run_bin -0 --separate-stderr lib/inbox-rules
  assert_equal "$stderr" "inbox-rules: lists every PR ready to merge, the default word aside, since the registry cannot be read: team project: no registry at $TEAM_HOME/projects.toml"
  assert_equal "$(jq -r '.[0].key' <<<"$output")" "pr https://github.com/owner/proj/pull/4"
}

@test "a ledger whose last line is cut gives the candidates of the lines before it" {
  every_rule
  run_bin -0 --separate-stderr lib/inbox-rules
  local before=$output
  # An answer to T5's ask, cut before its closing brace, as an append under way leaves it.
  printf '%s' '{"ts":"2026-10-01T12:00:00Z","task":"T5","event":"answered","id":"keep","answer":"Yes"' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr lib/inbox-rules
  assert_equal "$output" "$before"
  assert_equal "$stderr" ""
}

@test "a ledger that cannot be read ends inbox-rules with exit 1 and nothing on stdout" {
  rm -f "$TEAM_HOME/ledger.jsonl"
  mkdir "$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr lib/inbox-rules
  assert_equal "$output" ""
}

@test "a ledger inbox-rules may not read is named on stderr, with exit 1 and nothing on stdout" {
  every_rule
  chmod a-r "$TEAM_HOME/ledger.jsonl"
  [[ ! -r $TEAM_HOME/ledger.jsonl ]] || skip "this user reads any file"
  run_bin -1 --separate-stderr lib/inbox-rules
  assert_equal "$output" ""
  assert_contains "$stderr" "jq: error: Could not open file $TEAM_HOME/ledger.jsonl: Permission denied"
}

@test "with no guild kept inbox-rules links each ask to its thread and names a withdrawal's message and channel, calling Discord for nothing" {
  every_rule
  run_bin -0 --separate-stderr lib/inbox-rules
  assert_equal "$stderr" ""
  assert_equal "$(inbox_calls)" ""
  assert_equal "$(jq -c '.[] | select(.key | startswith("ask T3 plan") or startswith("withdrawal")) | [.text, .link]' <<<"$output")" \
    '["T3 plan: Approve the plan?","#3333"]
["Default merge word withdrawn for project proj since message 1564100000000000001 in","#1562486564871995482"]'
}

@test "inbox-rules with nothing waiting prints an empty array, and takes no argument" {
  run_bin -0 --separate-stderr lib/inbox-rules
  assert_equal "$output" "[]"
  assert_equal "$stderr" ""
  run_bin -2 --separate-stderr lib/inbox-rules --lines
  assert_equal "$output" ""
}

@test "inbox-rules' header names the kinds that trigger it, each a kind of the contract that is no item's or post's of its own" {
  kinds=$(sed -n '/^# Triggers:$/,/^#$/{/^#   /p}' "$REPO_ROOT/bin/lib/inbox-rules" | tr -s ' #' '\n' | grep .)
  [[ $(wc -l <<<"$kinds") -gt 30 ]]
  assert_equal "$(sort <<<"$kinds" | uniq -d)" ""
  assert_equal "$(jq -r --arg kinds "$kinds" '($kinds | split("\n")) - (.kinds | keys) | .[]' "$REPO_ROOT/bin/lib/ledger-contract.json")" ""
  assert_equal "$(grep -Fx -e item-opened -e item-closed -e item-numbered -e inbox-posted -e item-surfaced -e effect-settled <<<"$kinds")" ""
  assert_equal "$(grep -Fx -e asked -e answered -e pr -e review -e merged -e closed -e walk -e merge-default-withdrawn -e word-voided <<<"$kinds" | LC_ALL=C sort | tr '\n' ' ')" \
    "answered asked closed merge-default-withdrawn merged pr review walk word-voided "
}

@test "team inbox writes waiting.md numbering inbox-rules' items in its rank order, and writes no waiting.json" {
  keep_guild
  every_rule
  run_bin -0 --separate-stderr team inbox
  assert_equal "$output" "wrote waiting.md: 8 items"
  assert_equal "$stderr" ""
  local listed
  listed="**Waiting on you**
$(every_items)
$RANKED
$EVERY_WITHDRAWAL"
  assert_equal "$(cat "$TEAM_HOME/waiting.md")" "$listed"
  [[ ! -e $TEAM_HOME/waiting.json ]]
  run_bin -0 --separate-stderr team inbox --lines
  assert_equal "$output" "$listed"
  assert_equal "$(grep -c '^- \*\*' <<<"$output")" 8
  assert_equal "$(grep -Fx -- "$RANKED" <<<"$output")" "$RANKED"
  # Each derived item is a request teamd opened, and every listed item took its number once.
  assert_equal "$(jq -r 'select(.event == "item-opened") | .rule' "$TEAM_HOME/ledger.jsonl" | sort | tr '\n' ' ')" \
    "interview merge-ready topic walk walk "
  assert_equal "$(jq -r 'select(.event == "item-numbered") | .number' "$TEAM_HOME/ledger.jsonl" | tr '\n' ' ')" \
    "1 2 3 4 5 6 7 8 "
}

@test "team inbox --item names an item by its kind, and refuses a number no item holds" {
  every_rule
  run_bin -0 team inbox --item 1
  assert_equal "$output" "pr T4 https://github.com/owner/proj/pull/4 at abc1234"
  run_bin -0 team inbox --item 5
  assert_equal "$output" "interview T9 9999"
  run_bin -0 team inbox --item 8
  assert_equal "$output" "interview T12 1212"
  run_bin -1 --separate-stderr team inbox --item 9
  assert_equal "$output" ""
  assert_equal "$stderr" "no item 9 waits; the list holds 1, 2, 3, 4, 5, 6, 7 and 8"
}

@test "team inbox --json prints teamd's answer: each item with its number, line and name, the withdrawals, and the ranking line" {
  every_rule
  run_bin -0 --separate-stderr team inbox --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -c '.items[0] | [.number, .rule, .item, .name, .line]' <<<"$output")" \
    '[1,"merge-ready","request/pr/https://github.com/owner/proj/pull/4","pr T4 https://github.com/owner/proj/pull/4 at abc1234","- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)"]'
  assert_equal "$(jq -r '.ranking' <<<"$output")" "$RANKED"
  assert_equal "$(jq -r '.withdrawals[].line' <<<"$output")" \
    "-# Default merge word withdrawn for project proj since message 1564100000000000001 in <#1562486564871995482>"
  assert_equal "$(jq -c '[.owes, .as_of, .failure]' <<<"$output")" '[[],null,null]'
}

@test "team inbox --adopt numbers each listed item as the left waiting.json did and deletes it, and a rerun with no file does nothing" {
  every_rule
  # The waiting.json an older team inbox left, which numbered T4's PR 12 and the rest 2 to 8.
  jq -n '{schema: "team-waiting/1", items: ([
      "pr https://github.com/owner/proj/pull/4", "ask T5 keep 2026-10-01T09:00:00Z",
      "ask T3 plan 2026-10-01T11:00:00Z", "ask T3 port 2026-10-01T11:00:00Z", "interview T9 9999",
      "walk T14 2026-10-01T11:00:00Z", "walk T15 2026-10-01T11:00:00Z", "interview T12 1212"]
    | to_entries | map({n: (if .key == 0 then 12 else .key + 1 end), key: .value}))}' >"$TEAM_HOME/waiting.json"
  run_bin -0 --separate-stderr team inbox --adopt
  assert_equal "${lines[0]}" "adopted 12 for request/pr/https://github.com/owner/proj/pull/4"
  assert_equal "$(grep -c '^adopted ' <<<"$output")" 8
  assert_equal "${lines[8]}" "wrote waiting.md: 8 items"
  [[ ! -e $TEAM_HOME/waiting.json ]]
  grep -qF -- "- **12** T4 Four: ready to merge" "$TEAM_HOME/waiting.md"
  run_bin -0 team inbox --item 12
  assert_equal "$output" "pr T4 https://github.com/owner/proj/pull/4 at abc1234"
  lines_before=$(wc -l <"$TEAM_HOME/ledger.jsonl")
  run_bin -0 team inbox --adopt
  assert_equal "$output" "no waiting.json is left to adopt"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" "$lines_before"
}

@test "a worker session adopts no inbox, and the left waiting.json stays" {
  every_rule
  echo '{"schema": "team-waiting/1", "items": [{"n": 12, "key": "ask T5 keep 2026-10-01T09:00:00Z"}]}' >"$TEAM_HOME/waiting.json"
  teamd_test_stop
  refuses_workers "adopts no inbox" "$REPO_ROOT/bin/team" inbox --adopt
  [[ -e $TEAM_HOME/waiting.json ]]
}
