#!/usr/bin/env bats
# team owe: what the coordinator or the assistant owes Daniel, a request teamd keeps, added with
# team-current's grammar of close conditions, review dates and wheres, renewed and doned by its
# 6-hex id, closed done once its condition holds, and said in the inbox as "Owed you"; and
# team-current reconcile --migrate-requests, which moves the current lists' ask and owe lines into
# requests.
# tests/team-current.bats holds the lists' next and watch cases.

load helpers/common

# A where in the team home, a Discord id and a link, as the owes name them.
DISCORD=1563000000000000045
LINK=https://discord.com/channels/1/2/3

setup() {
  sandbox
  mkdir -p "$TEAM_HOME/tasks" "$TEAM_HOME/assistant"
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  make_team_home >/dev/null
}

# The id team-current gives an item line: the first 6 hex digits of the sha256 of the line without
# its "- ".
id_of() {
  printf '%s' "${1#- }" | sha256sum | cut -c1-6
}

# The UTC date <n> days from today: days_out <n>
days_out() {
  date -u -d "+$1 days" +%F
}

# The inbox's Owed you lines, one per line.
owed() {
  run_bin -0 team inbox --json
  jq -r '.owes[].line' <<<"$output"
}

# The inbox's items as "<number> <name>", one per line.
named() {
  run_bin -0 team inbox --json
  jq -r '.items[] | "\(.number) \(.name)"' <<<"$output"
}

# The ledger's item-closed lines, with no ts, one per line.
closes() {
  jq -c 'select(.event == "item-closed") | del(.ts, .v, .writer, .prev, .writer, .machine)' "$TEAM_HOME/ledger.jsonl"
}

# Append the events given, one JSON object each, to the ledger by hand, so the test's teamd is
# stopped and the next call starts one that reads them.
log_events() {
  local event
  for event; do jq -c '{ts: "2026-12-01T10:00:00Z"} + .' <<<"$event" >>"$TEAM_HOME/ledger.jsonl"; done
  teamd_test_stop
}

@test "add prints the owe's id, the inbox says it as Owed you, renew supersedes a review owe, and done removes it" {
  run_bin -0 --separate-stderr team owe add T4 the weekly report, mine to send --where "$DISCORD" --review
  local id=$output
  [[ $id =~ ^[0-9a-f]{6}$ ]]
  assert_equal "$stderr" ""
  assert_equal "$(jq -c 'select(.event == "item-opened") | {task, item, kind, owes, waits, text, where, review}' "$TEAM_HOME/ledger.jsonl")" \
    "{\"task\":\"team\",\"item\":\"request/T4/$id\",\"kind\":\"request\",\"owes\":\"coordinator\",\"waits\":\"daniel\",\"text\":\"the weekly report, mine to send\",\"where\":\"$DISCORD\",\"review\":\"$(days_out 3)\"}"
  run_bin -0 team owe add - a reply on the docs budget --where "$LINK" --until "file notes/budget.md"
  local reply=$output
  assert_equal "$(owed)" "-# Owed you: T4 the weekly report, mine to send
-# Owed you: a reply on the docs budget <$LINK>"
  run_bin -0 team inbox --lines
  assert_contains "$output" "-# Owed you: T4 the weekly report, mine to send"

  sleep 1
  run_bin -0 team owe renew "${id:0:4}" --review-by "$(days_out 5)" --reason "Daniel is away"
  local renewed=${output#renewed "$id" as }
  renewed=${renewed%%:*}
  [[ $renewed =~ ^[0-9a-f]{6}$ && $renewed != "$id" ]]
  [[ $output == "renewed $id as $renewed: owe T4 the weekly report, mine to send | $DISCORD | review $(days_out 5) | added "* ]]
  run_bin -1 --separate-stderr team owe renew "$reply" --review --reason later
  assert_equal "$stderr" "$reply closes on its condition (until file notes/budget.md), so it takes no review date; done it once it is done"
  run_bin -0 team owe "done" "$renewed"
  [[ $output == "removed $renewed owe T4 the weekly report, mine to send | $DISCORD | review $(days_out 5) | added "* ]]
  assert_equal "$(owed)" "-# Owed you: a reply on the docs budget <$LINK>"
  assert_equal "$(closes | jq -c '{item, reason}')" "{\"item\":\"request/T4/$id\",\"reason\":\"superseded\"}
{\"item\":\"request/T4/$renewed\",\"reason\":\"done\"}"
  run_bin -1 --separate-stderr team owe "done" "$renewed"
  assert_contains "$stderr" "$renewed"
}

@test "add takes team-current's grammar and wheres, and each session keeps its own list alone" {
  run_bin -1 --separate-stderr team owe add T4 x --where "$DISCORD" --until "merged T4"
  assert_contains "$stderr" "the condition 'merged T4' is not one of: handoff H<n> answered, task T<n> opened|closed|merged, ledger T<n> <kind>, pr <GitHub PR URL> merged, or file <path>"
  run_bin -1 --separate-stderr team owe add T4 x --where /tmp/notes.md --review
  assert_contains "$stderr" "the where '/tmp/notes.md' is a temp path"
  run_bin -1 --separate-stderr team owe add T4 x --where "$DISCORD" --review-by "$(days_out 8)"
  assert_contains "$stderr" "$(days_out 8)"
  run_bin -1 --separate-stderr team owe add T4a x --where "$DISCORD" --review
  assert_contains "$stderr" "the task is T<n> or -, not 'T4a'"
  run_bin -2 team owe add T4 x --where "$DISCORD" --review --until "task T4 closed"
  run_bin -2 team owe add T4 x --where "$DISCORD"
  run_bin -1 --separate-stderr team owe add T4 x --where "$DISCORD" --review --list assistant
  assert_contains "$stderr" "assistant/current.md's owes are the assistant's"
  AGENT_TEAM_ROLE=assistant run_bin -0 team owe add T4 the walkthrough --where "$DISCORD" --review
  local theirs=$output
  run_bin -1 --separate-stderr team owe "done" "$theirs"
  assert_contains "$stderr" "assistant/current.md's owes are the assistant's"
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team owe add T4 x --where "$DISCORD" --review --list coordinator
  assert_contains "$stderr" "tasks/current.md's owes are the coordinator's"
  assert_equal "$(owed)" "-# Owed you: Assistant: T4 the walkthrough"
  AGENT_TEAM_ROLE=assistant run_bin -0 team owe "done" "$theirs"
  assert_equal "$(owed)" ""
}

@test "a worker session keeps no owe: add, done and renew each refuse it and log nothing" {
  run_bin -0 team owe add - the weekly report --where "$DISCORD" --review
  local owe=$output
  teamd_test_stop
  refuses_workers "keeps no owe" "$REPO_ROOT/bin/team" owe add - another --where "$DISCORD" --review
  refuses_workers "keeps no owe" "$REPO_ROOT/bin/team" owe "done" "$owe"
  refuses_workers "keeps no owe" "$REPO_ROOT/bin/team" owe renew "$owe" --review --reason away
}

@test "an owe closes done once its condition holds in the records, at the inbox's next listing" {
  run_bin -0 team owe add - the budget --where "$DISCORD" --until "file notes/budget.md"
  local file=$output
  run_bin -0 team owe add T4 the T4 news --where "$DISCORD" --until "task T4 closed"
  local task=$output
  run_bin -0 team owe add - the walkthrough --where "$DISCORD" --until "handoff H3 answered"
  local handoff=$output
  assert_equal "$(owed | wc -l)" 3
  mkdir -p "$TEAM_HOME/notes"
  echo budget >"$TEAM_HOME/notes/budget.md"
  assert_equal "$(owed)" "-# Owed you: T4 the T4 news
-# Owed you: the walkthrough"
  log_events '{"task":"T4","event":"opened","project":"agent-team","path":"feature","type":"feat","title":"Four","branch":"feat/T4","base":"dev","base_sha":"0123456","worktree":"/w/T4"}' \
    '{"task":"T4","event":"closed","archive":[],"returned":[],"kept":[]}'
  echo '{"ts":"2026-12-01T10:00:00Z","event":"answered","id":"H3"}' >>"$TEAM_HOME/assistant/handoffs.jsonl"
  assert_equal "$(owed)" ""
  assert_equal "$(closes)" "{\"task\":\"team\",\"event\":\"item-closed\",\"item\":\"request/team/$file\",\"reason\":\"done\",\"note\":\"met: until file notes/budget.md\"}
{\"task\":\"team\",\"event\":\"item-closed\",\"item\":\"request/T4/$task\",\"reason\":\"done\",\"note\":\"met: until task T4 closed\"}
{\"task\":\"team\",\"event\":\"item-closed\",\"item\":\"request/team/$handoff\",\"reason\":\"done\",\"note\":\"met: until handoff H3 answered\"}"
}

@test "reconcile --migrate-requests moves both lists' asks and owes into requests, one commit a list, and a rerun moves nothing" {
  local end=" | review 2026-11-18 | added 2026-11-15T10:00:00Z"
  local old_ask="- ask - which domain for the docs site | $LINK"
  local new_ask="- ask T4 open a research task on Fable one-shots? | $DISCORD$end"
  local until_owe="- owe - the merge news | https://github.com/owner/proj/pull/7 | until pr https://github.com/owner/proj/pull/7 merged | added 2026-11-15T10:00:00Z"
  local next="- next T4 open the Node pin task | ledger 2026-11-01T07:08:11Z$end"
  local own_ask="- ask - which login to use for the docs host | https://discord.com/channels/1/9/3$end"
  local own_owe="- owe T4 the walkthrough of the DNS steps | 1563000000000000046$end"
  local bad="- owe T4a a task that is none | 1563000000000000048$end"
  printf '%s\n' "# Current items" "$old_ask" "$new_ask" "$until_owe" "$next" >"$TEAM_HOME/tasks/current.md"
  printf '%s\n' "# Assistant items" "$own_ask" "$bad" "$own_owe" >"$TEAM_HOME/assistant/current.md"
  git -C "${TEAM_HOME:?}" add -A
  git -C "${TEAM_HOME:?}" commit -qm "chore: items"
  local head
  head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-current reconcile --migrate-requests
  # Each list's moves follow its commit's line. The old-form ask takes a review 3 days out, so a
  # new id; the rest keep theirs.
  [[ ${lines[0]} == "team home: committed "*" chore: current moved 3 items to requests"* ]]
  [[ ${lines[1]} =~ ^moved\ [0-9a-f]{6}$ && ${lines[1]} != "moved $(id_of "$old_ask")" ]]
  assert_equal "${lines[*]:2:2}" "moved $(id_of "$new_ask") moved $(id_of "$until_owe")"
  [[ ${lines[4]} == "team home: committed "*" chore: current moved 2 items to requests"* ]]
  assert_equal "${lines[*]:5}" "moved $(id_of "$own_ask") moved $(id_of "$own_owe")"
  assert_equal "$stderr" "team-current: kept $(id_of "$bad"): task 'T4a' is not T<n> or -"
  assert_equal "$(cat "$TEAM_HOME/tasks/current.md")" "# Current items
$next"
  assert_equal "$(cat "$TEAM_HOME/assistant/current.md")" "# Assistant items
$bad"
  assert_equal "$(git -C "${TEAM_HOME:?}" log --reverse --format=%s "$head..HEAD")" "chore: current moved 3 items to requests
chore: current moved 2 items to requests"
  # The asks are numbered items, the assistant's marked Assistant: and named with its list.
  local old_id=${lines[1]#moved }
  run_bin -0 team inbox --json
  assert_equal "$(jq -r '.items[] | "\(.number) \(.name) \(.text)"' <<<"$output")" "1 note team $old_id which domain for the docs site
2 note T4 $(id_of "$new_ask") T4 open a research task on Fable one-shots?
3 note team $(id_of "$own_ask") assistant Assistant: which login to use for the docs host"
  assert_equal "$(owed)" "-# Owed you: the merge news <https://github.com/owner/proj/pull/7>
-# Owed you: Assistant: T4 the walkthrough of the DNS steps"
  run_bin -0 team inbox --item 3
  assert_equal "$output" "note team $(id_of "$own_ask") assistant"

  head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  run_bin -0 --separate-stderr team-current reconcile --migrate-requests
  assert_equal "$output" ""
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
  # A line already a request is removed, as when the commit after its move failed.
  printf '%s\n' "$new_ask" >>"$TEAM_HOME/tasks/current.md"
  run_bin -0 team-current reconcile --migrate-requests --list coordinator
  assert_equal "${lines[-1]}" "moved $(id_of "$new_ask")"
  assert_equal "$(cat "$TEAM_HOME/tasks/current.md")" "# Current items
$next"
  assert_equal "$(jq -c 'select(.event == "item-opened")' "$TEAM_HOME/ledger.jsonl" | wc -l)" 5
}

@test "the coordinator's moved ask closes with team owe done, and team-current add refuses a new one" {
  local ask="- ask - which domain | $DISCORD | review 2026-11-18 | added 2026-11-15T10:00:00Z"
  printf '%s\n' "# Current items" "$ask" >"$TEAM_HOME/tasks/current.md"
  git -C "${TEAM_HOME:?}" commit -qam "chore: items"
  run_bin -0 team-current reconcile --migrate-requests
  assert_equal "$(named)" "1 note team $(id_of "$ask")"
  run_bin -0 team owe "done" "$(id_of "$ask")"
  assert_equal "$output" "removed $(id_of "$ask") ${ask#- }"
  assert_equal "$(named)" ""
  run_bin -1 --separate-stderr team-current add ask - which domain --where "$DISCORD" --review
  assert_equal "$stderr" "team-current: an ask is team ask, and an owe team owe add (T738 Q1)"
}

@test "list prints each open owe's inbox line, one list's with --list, and teamd's answer with --json" {
  run_bin -0 --separate-stderr team owe list
  assert_equal "$output$stderr" ""
  run_bin -0 team owe list --json
  assert_equal "$output" '{"owes":[]}'

  run_bin -0 team owe add T4 the weekly report --where "$DISCORD" --review
  local mine=$output
  run_bin -0 team owe list
  assert_equal "$output" "-# Owed you: T4 the weekly report"
  run_bin -0 team owe list --list assistant
  assert_equal "$output" ""

  AGENT_TEAM_ROLE=assistant run_bin -0 team owe add - the walkthrough --where "$LINK" --review
  local theirs=$output
  run_bin -0 team owe list
  assert_equal "$output" "-# Owed you: T4 the weekly report
-# Owed you: Assistant: the walkthrough <$LINK>"
  run_bin -0 team owe list --list coordinator
  assert_equal "$output" "-# Owed you: T4 the weekly report"
  run_bin -0 team owe list --list assistant
  assert_equal "$output" "-# Owed you: Assistant: the walkthrough <$LINK>"

  run_bin -0 team owe list --json
  assert_equal "$(jq -r '.owes[] | "\(.by) \(.item)"' <<<"$output")" "coordinator request/T4/$mine
assistant request/team/$theirs"
  local all=$output
  run_bin -0 team inbox --json
  assert_equal "$(jq -c .owes <<<"$all")" "$(jq -c .owes <<<"$output")"
  run_bin -0 team owe list --list assistant --json
  assert_equal "$(jq -r '.owes[].by' <<<"$output")" assistant
}
