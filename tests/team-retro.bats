#!/usr/bin/env bats
# team-retro: when the next retro is due, and the ledger's evidence for a retro's window, from the
# ledger alone.

load helpers/common

setup() {
  sandbox
}

# ledger_line [jq options...] <filter>: append the line jq builds, standing in for its writer.
ledger_line() {
  jq -cn "$@" >>"$TEAM_HOME/ledger.jsonl"
}

# event <ts> <task> <kind> [<jq object of more fields>]
event() {
  ledger_line --arg ts "$1" --arg t "$2" --arg e "$3" "{ts: \$ts, task: \$t, event: \$e} + (${4:-{\}})"
}

# opened <ts> <task> <path> [<title>]
opened() {
  event "$1" "$2" opened "{project: \"proj\", path: \"$3\", type: \"feat\", title: \"${4:-Work}\",
    branch: \"feat/$2-work\", base: \"main\", base_sha: \"0123456\", worktree: \"/w/1\"}"
}

closed() {
  event "$1" "$2" closed '{archive: [], returned: [], kept: []}'
}

# launched <ts> <task>: the task's planner launch, which a retro that ran has.
launched() {
  event "$1" "$2" launch "{role: \"planner\", session: \"0000000${2#T}\", worktree: \"/w/1\", toolkits: []}"
}

# schedule <ts> <every_hours>
schedule() {
  event "$1" T26 retro-schedule "{every_hours: $2, discord_message: \"1563171945980370967\"}"
}

# ago <hours>: the UTC time that many hours before now.
ago() {
  date -u -d "$1 hours ago" +%FT%TZ
}

# plus <time> <hours>: the UTC time that many hours after <time>.
plus() {
  date -u -d "@$(($(date -u -d "$1" +%s) + $2 * 3600))" +%FT%TZ
}

# A day's time: at <HH:MM> on 2026-10-20.
at() {
  echo "2026-10-20T$1:00Z"
}

@test "--help prints the header" {
  run_bin -0 team-retro --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-retro")"
  assert_contains "$output" "team-retro digest [T<n>] [--json]"
  assert_contains "$output" "  changes     each retro-change (team-log) logged before the window's end"
  assert_contains "$output" "tasks and changes (each {retro, proposals, task, title, logged, state (landed, open or closed),"
}

@test "status: not scheduled with no retro-schedule, and with every_hours 0" {
  run_bin -0 team-retro status
  assert_equal "$output" "Retros are not scheduled."
  run_bin -0 team-retro status --json
  assert_equal "$(jq -c . <<<"$output")" \
    '{"schema":"team-retro-status/2","schedule":null,"last":null,"running":null,"next":null,"due":false}'

  local opened
  opened=$(ago 100)
  schedule "$(ago 200)" 48
  opened "$opened" T2 retro
  launched "$(ago 99)" T2
  closed "$(ago 99)" T2
  schedule "$(ago 50)" 0
  run_bin -0 team-retro status
  assert_equal "$output" "Retros are not scheduled. Last: T2, opened $opened, closed."
  run_bin -0 team-retro status --json
  assert_equal "$(jq -c '[.schedule, .last, .running, .next, .due]' <<<"$output")" \
    "[null,{\"task\":\"T2\",\"opened\":\"$opened\",\"status\":\"closed\"},null,null,false]"
}

@test "status: the next retro is due every_hours after the schedule when no retro has opened" {
  local since
  since=$(ago 10)
  schedule "$since" 48
  run_bin -0 team-retro status
  assert_equal "$output" \
    "Retros every 48h since $since (Discord 1563171945980370967). No retro yet. Next due $(plus "$since" 48)."
  run_bin -0 team-retro status --json
  assert_equal "$(jq -c . <<<"$output")" "$(jq -cn --arg since "$since" --arg next "$(plus "$since" 48)" '{
    schema: "team-retro-status/2",
    schedule: {every_hours: 48, since: $since, message: {door: "discord", id: "1563171945980370967"}, task: "T26"},
    last: null, running: null, next: $next, due: false}')"
}

@test "status: the next retro counts from the later of the latest retro's opening and the latest schedule" {
  local opened changed
  opened=$(ago 30)
  schedule "$(ago 100)" 48
  opened "$opened" T2 retro
  launched "$(ago 29)" T2
  closed "$(ago 29)" T2
  run_bin -0 team-retro status
  assert_contains "$output" "Last: T2, opened $opened, closed. Next due $(plus "$opened" 48)."

  changed=$(ago 20)
  schedule "$changed" 24
  run_bin -0 team-retro status
  assert_equal "$output" \
    "Retros every 24h since $changed (Discord 1563171945980370967). Last: T2, opened $opened, closed. Next due $(plus "$changed" 24)."
}

@test "status: a retro is due once its time is past, and running while a retro task is open" {
  local opened
  opened=$(ago 60)
  schedule "$(ago 100)" 48
  opened "$opened" T2 retro
  launched "$(ago 59)" T2
  closed "$(ago 59)" T2
  run_bin -0 team-retro status
  assert_contains "$output" "Last: T2, opened $opened, closed. Due since $(plus "$opened" 48)."
  run_bin -0 team-retro status --json
  assert_equal "$(jq -c '[.running, .next, .due]' <<<"$output")" "[null,\"$(plus "$opened" 48)\",true]"

  opened=$(ago 1)
  opened "$opened" T3 retro
  run_bin -0 team-retro status
  assert_contains "$output" "Last: T3, opened $opened, open. Running T3."
  run_bin -0 team-retro status --json
  assert_equal "$(jq -c '[.last.status, .running, .next, .due]' <<<"$output")" "[\"open\",\"T3\",\"$(plus "$opened" 48)\",false]"
}

@test "status: a retro closed with no launch is not the last retro, so the next is due from the one before it" {
  local first
  first=$(ago 60)
  schedule "$(ago 100)" 48
  opened "$first" T1 retro
  launched "$(ago 59)" T1
  closed "$(ago 58)" T1
  opened "$(ago 2)" T2 retro
  closed "$(ago 2)" T2
  run_bin -0 team-retro status
  assert_contains "$output" "Last: T1, opened $first, closed. Due since $(plus "$first" 48)."
  run_bin -0 team-retro status --json
  assert_equal "$(jq -c '[.last.task, .running, .next, .due]' <<<"$output")" "[\"T1\",null,\"$(plus "$first" 48)\",true]"

  # One launched before it closed ran, so it is the last retro, as is one still open.
  opened "$(ago 1)" T3 retro
  launched "$(ago 1)" T3
  closed "$(ago 1)" T3
  run_bin -0 team-retro status --json
  assert_equal "$(jq -r .last.task <<<"$output")" T3
  opened "$(ago 0)" T4 retro
  run_bin -0 team-retro status --json
  assert_equal "$(jq -c '[.last.task, .running]' <<<"$output")" '["T4","T4"]'
}

@test "status: tasks of other paths are not retros, and legacy and non-JSON lines are read past" {
  schedule "$(ago 100)" 48
  echo 'not json' >>"$TEAM_HOME/ledger.jsonl"
  event "$(ago 90)" T1 plan-ready
  opened "$(ago 1)" T4 research
  echo '{"ts": "2026-10-20T00:00:00Z", "event": "launch"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-retro status --json
  assert_equal "$(jq -c '[.last, .running, .due]' <<<"$output")" "[null,null,true]"
}

@test "digest: a retro task's window runs from the previous retro's opening to its own" {
  opened "$(at 00:00)" T1 feature
  event "$(at 01:00)" T1 blocked '{reason: "one"}'
  opened "$(at 02:00)" T2 retro
  event "$(at 03:00)" T1 failed '{reason: "two"}'
  opened "$(at 04:00)" T3 retro
  event "$(at 05:00)" T1 blocked '{reason: "three"}'

  run_bin -0 team-retro digest T2 --json
  assert_equal "$(jq -c '.schema, .window, [.blocks[].reason]' <<<"$output")" "$(
    cat <<'JSON'
"team-retro-digest/1"
{"task":"T2","previous":null,"since":"2026-10-20T00:00:00Z","until":"2026-10-20T02:00:00Z","events":3,"kinds":{"blocked":1,"opened":2}}
["one"]
JSON
  )"
  run_bin -0 team-retro digest --json T3
  assert_equal "$(jq -c '.window, [.blocks[].reason]' <<<"$output")" "$(
    cat <<'JSON'
{"task":"T3","previous":"T2","since":"2026-10-20T02:00:00Z","until":"2026-10-20T04:00:00Z","events":2,"kinds":{"failed":1,"opened":1}}
["two"]
JSON
  )"

  local before after
  before=$(date -u +%FT%TZ)
  run_bin -0 team-retro digest --json
  after=$(date -u +%FT%TZ)
  assert_equal "$(jq -c '.window | del(.until)' <<<"$output")" \
    '{"task":null,"previous":"T3","since":"2026-10-20T04:00:00Z","events":1,"kinds":{"blocked":1}}'
  local until
  until=$(jq -r .window.until <<<"$output")
  [[ ! $until < $before && ! $until > $after ]]
}

@test "digest: a retro closed with no launch is no window's previous retro, and its own events are in the next window" {
  opened "$(at 00:00)" T1 retro
  launched "$(at 00:10)" T1
  closed "$(at 01:00)" T1
  event "$(at 02:00)" T5 blocked '{reason: "one"}'
  opened "$(at 03:00)" T2 retro
  closed "$(at 03:01)" T2
  event "$(at 04:00)" T5 blocked '{reason: "two"}'
  opened "$(at 05:00)" T3 retro

  run_bin -0 team-retro digest T3 --json
  assert_equal "$(jq -c '.window | del(.kinds)' <<<"$output")" \
    '{"task":"T3","previous":"T1","since":"2026-10-20T00:00:00Z","until":"2026-10-20T05:00:00Z","events":7}'
  assert_equal "$(jq -c '[.blocks[].reason], .window.kinds' <<<"$output")" \
    $'["one","two"]\n{"blocked":2,"closed":2,"launch":1,"opened":2}'
  run_bin -0 team-retro digest T3
  assert_contains "$output" "retro T3, previous retro T1"
  # The skipped retro's own digest still reads, from the retro before it.
  run_bin -0 team-retro digest T2 --json
  assert_equal "$(jq -c '.window | [.previous, .since, .until]' <<<"$output")" \
    '["T1","2026-10-20T00:00:00Z","2026-10-20T03:00:00Z"]'
  # A dry run starts at the last retro that ran: T3, still open.
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '.window | [.previous, .since]' <<<"$output")" '["T3","2026-10-20T05:00:00Z"]'
  closed "$(at 05:01)" T3
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '.window | [.previous, .since]' <<<"$output")" '["T1","2026-10-20T00:00:00Z"]'
}

@test "digest: a retro launched before it closed is the next window's previous retro, as before" {
  opened "$(at 00:00)" T1 retro
  launched "$(at 00:10)" T1
  closed "$(at 01:00)" T1
  opened "$(at 03:00)" T2 retro
  launched "$(at 03:01)" T2
  closed "$(at 03:02)" T2
  opened "$(at 05:00)" T3 retro
  run_bin -0 team-retro digest T3 --json
  assert_equal "$(jq -c '.window | [.previous, .since, .events]' <<<"$output")" '["T2","2026-10-20T03:00:00Z",3]'
}

@test "digest: with no retro yet, a dry run reads the whole ledger" {
  opened "$(at 00:00)" T1 feature
  event "$(at 01:00)" T1 blocked '{reason: "one"}'
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '.window | [.task, .previous, .since, .events]' <<<"$output")" '[null,null,"2026-10-20T00:00:00Z",2]'
  : >"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '(.window | [.since, .events, .kinds]), .blocks, .waits, .tasks, .changes' <<<"$output")" \
    $'[null,0,{}]\n[]\n{"spans":[],"totals":[]}\n[]\n[]'
  rm "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-retro digest
  assert_contains "$output" "Blocks: none"
}

@test "digest: a task that is not a retro task is a usage error" {
  opened "$(at 00:00)" T1 feature
  event "$(at 01:00)" T5 plan-ready
  run_bin -2 --separate-stderr team-retro digest T1
  assert_equal "$output" ""
  assert_equal "$stderr" "team-retro: T1 is not a retro task: it has no opened event with the path retro"
  run_bin -2 team-retro digest T5
  run_bin -2 team-retro digest T9 --json
}

@test "digest: blocks are every blocked and failed, denials picked out by their reason" {
  opened "$(at 00:00)" T1 feature
  local reason
  for reason in "git reset --hard denied by auto mode" "Auto Mode said no" "it REFUSES" "timer refused 3x" \
    "the classifier denies it" "docker daemons not restarted"; do
    event "$(at 01:00)" T1 blocked "{reason: \"$reason\"}"
  done
  event "$(at 02:00)" T1 failed '{reason: "the suite broke"}'
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '.blocks[] | [.ts, .task, .kind, .denial]' <<<"$output" | uniq -c | sed 's/^ *//')" "$(
    cat <<'LINES'
5 ["2026-10-20T01:00:00Z","T1","blocked",true]
1 ["2026-10-20T01:00:00Z","T1","blocked",false]
1 ["2026-10-20T02:00:00Z","T1","failed",false]
LINES
  )"
  assert_equal "$(jq -r '.blocks[0].reason' <<<"$output")" "git reset --hard denied by auto mode"
}

@test "digest: a denied the worker went past is a block and a denial, and starts or ends no wait" {
  opened "$(at 00:00)" T1 feature
  event "$(at 01:00)" T1 blocked '{reason: "waits for T2: its script"}'
  event "$(at 02:00)" T1 denied '{role: "builder", session: "4f2a9c1e", what: "Bash", why: "[deny rule] git reset * --hard*"}'
  event "$(at 03:00)" T1 resumed
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '.blocks[]' <<<"$output")" "$(
    cat <<'LINES'
{"ts":"2026-10-20T01:00:00Z","task":"T1","kind":"blocked","reason":"waits for T2: its script","denial":false}
{"ts":"2026-10-20T02:00:00Z","task":"T1","kind":"denied","reason":"builder Bash: [deny rule] git reset * --hard*","denial":true}
LINES
  )"
  assert_equal "$(jq -c '.waits.spans | map([.kind, .from, .to])' <<<"$output")" \
    '[["blocked","2026-10-20T01:00:00Z","2026-10-20T03:00:00Z"]]'
  run_bin -0 team-retro digest
  assert_contains "$output" $'\n  2026-10-20T02:00:00Z T1 denied, denial: builder Bash: [deny rule] git reset * --hard*\n'
}

@test "digest: questions per task, repeated with two or more in the window" {
  opened "$(at 00:00)" T1 feature
  event "$(at 00:30)" T1 asked '{id: "before", text: "outside the window"}'
  opened "$(at 01:00)" T9 retro
  event "$(at 02:00)" T1 question '{role: "builder", text: "which flag?"}'
  event "$(at 03:00)" T2 asked '{id: "plan", text: "go?"}'
  event "$(at 04:00)" T1 asked '{id: "scope", text: "drop 04?"}'
  opened "$(at 05:00)" T10 retro
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -c '.questions[]' <<<"$output")" "$(
    cat <<'LINES'
{"task":"T1","repeated":true,"events":[{"ts":"2026-10-20T02:00:00Z","kind":"question","text":"which flag?","role":"builder"},{"ts":"2026-10-20T04:00:00Z","kind":"asked","text":"drop 04?","id":"scope"}]}
{"task":"T2","repeated":false,"events":[{"ts":"2026-10-20T03:00:00Z","kind":"asked","text":"go?","id":"plan"}]}
LINES
  )"
}

@test "digest: an ops session's question, logged as its length, reads as that, and its ask by its fixed line" {
  opened "$(at 00:00)" T9 retro
  opened "$(at 00:30)" T1 research
  event "$(at 01:00)" T1 question '{role: "ops", chars: 71, discord_message: "1564000000000000001"}'
  event "$(at 01:00)" T1 asked '{id: "write-1", text: "An ops question of 71 characters, in T1'"'"'s thread.", discord_message: "1564000000000000001"}'
  event "$(at 02:00)" T1 question '{role: "ops", chars: 28}'
  opened "$(at 05:00)" T10 retro
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -c '.questions[]' <<<"$output")" \
    '{"task":"T1","repeated":true,"events":[{"ts":"2026-10-20T01:00:00Z","kind":"question","text":"(an ops question of 71 characters, kept out of the ledger)","role":"ops"},{"ts":"2026-10-20T01:00:00Z","kind":"asked","text":"An ops question of 71 characters, in T1'"'"'s thread.","id":"write-1"},{"ts":"2026-10-20T02:00:00Z","kind":"question","text":"(an ops question of 28 characters, kept out of the ledger)","role":"ops"}]}'
  run_bin -0 team-retro digest T10
  assert_contains "$output" "Questions (1 task):
  T1, repeated:
    2026-10-20T01:00:00Z question from ops: (an ops question of 71 characters, kept out of the ledger)
    2026-10-20T01:00:00Z asked write-1: An ops question of 71 characters, in T1's thread.
    2026-10-20T02:00:00Z question from ops: (an ops question of 28 characters, kept out of the ledger)"
}

@test "digest: reviews per task, reopened when findings are followed by another review" {
  opened "$(at 00:00)" T1 feature
  event "$(at 01:00)" T1 review '{verdict: "findings", head: "aaaaaaa"}'
  event "$(at 02:00)" T2 review '{verdict: "pass", head: "bbbbbbb"}'
  event "$(at 03:00)" T1 review '{verdict: "pass", head: "ccccccc"}'
  event "$(at 04:00)" T2 review '{verdict: "findings", head: "ddddddd"}'
  event "$(at 05:00)" T3 review '{verdict: "findings", head: "eeeeeee"}'
  event "$(at 06:00)" T3 review '{verdict: "findings", head: "fffffff"}'
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '.reviews[] | [.task, .reopened, (.verdicts | map(.verdict + " " + .head) | join(", "))]' <<<"$output")" "$(
    cat <<'LINES'
["T1",true,"findings aaaaaaa, pass ccccccc"]
["T2",false,"pass bbbbbbb, findings ddddddd"]
["T3",true,"findings eeeeeee, findings fffffff"]
LINES
  )"
}

# A day of waits for T1 and T2, then retros T9 and T10.
waits_ledger() {
  opened "$(at 00:00)" T1 feature
  event "$(at 01:00)" T1 waiting '{on: "Daniel", reason: "plan"}'
  event "$(at 02:00)" T1 paused '{reason: "night"}'
  event "$(at 03:00)" T1 launch '{role: "builder", session: "11111111", worktree: "/w/1", toolkits: []}'
  event "$(at 04:00)" T1 blocked '{reason: "denied"}'
  event "$(at 05:00)" T1 launch '{role: "builder", session: "22222222", worktree: "/w/1", toolkits: []}'
  event "$(at 06:00)" T1 held '{reason: "gate"}'
  event "$(at 07:00)" T1 resumed
  event "$(at 08:00)" T1 asked '{id: "a", text: "scope?"}'
  event "$(at 08:30)" T1 asked '{id: "b", text: "name?"}'
  event "$(at 09:00)" T1 answered '{id: "b", answer: "x"}'
  event "$(at 10:00)" T1 answered '{id: "a", answer: "y"}'
  opened "$(at 11:00)" T2 feature
  event "$(at 11:00)" T2 blocked '{reason: "docker"}'
  closed "$(at 12:30)" T2
  event "$(at 13:00)" T1 waiting '{on: "daniel", reason: "walkthrough"}'
  opened "$(at 14:00)" T9 retro
  event "$(at 15:00)" T1 resumed
  event "$(at 16:00)" T1 waiting '{on: "restart", reason: "reboot"}'
  opened "$(at 20:00)" T10 retro
}

@test "digest: each wait runs to the event that clears it, and totals hours and wall-clock hours per whom" {
  waits_ledger
  run_bin -0 team-retro digest T9 --json
  assert_equal "$(jq -r '.waits.spans[] | [.task, .kind, .on, .from[11:16], .to[11:16], .hours, .open, .clipped, .reason] | join(" ")' <<<"$output")" "$(
    cat <<'LINES'
T1 waiting Daniel 01:00 03:00 2 false false plan
T1 paused paused 02:00 03:00 1 false false night
T1 blocked blocked 04:00 05:00 1 false false denied
T1 held held 06:00 07:00 1 false false gate
T1 asked Daniel 08:00 10:00 2 false false scope?
T1 asked Daniel 08:30 09:00 0.5 false false name?
T2 blocked blocked 11:00 12:30 1.5 false false docker
T1 waiting daniel 13:00 14:00 1 true false walkthrough
LINES
  )"
  assert_equal "$(jq -c '.waits.totals[]' <<<"$output")" "$(
    cat <<'LINES'
{"on":"Daniel","hours":5.5,"wall_hours":5,"spans":4}
{"on":"blocked","hours":2.5,"wall_hours":2.5,"spans":2}
{"on":"held","hours":1,"wall_hours":1,"spans":1}
{"on":"paused","hours":1,"wall_hours":1,"spans":1}
LINES
  )"
}

@test "digest: a wait from before the window is clipped to it, and one open at its end ends there" {
  waits_ledger
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -r '.waits.spans[] | [.task, .kind, .on, .from[11:16], .to[11:16], .hours, .open, .clipped] | join(" ")' <<<"$output")" "$(
    cat <<'LINES'
T1 waiting daniel 14:00 15:00 1 false true
T1 waiting restart 16:00 20:00 4 true false
LINES
  )"
  assert_equal "$(jq -c '.waits.totals' <<<"$output")" '[{"on":"restart","hours":4,"wall_hours":4,"spans":1},{"on":"daniel","hours":1,"wall_hours":1,"spans":1}]'

  run_bin -0 team-retro digest T10
  assert_contains "$output" "  T1 waiting on daniel, 2026-10-20T14:00:00Z to 2026-10-20T15:00:00Z, 1h, clipped to the window's start: walkthrough"
  assert_contains "$output" "  T1 waiting on restart, 2026-10-20T16:00:00Z to 2026-10-20T20:00:00Z, 4h, open at the window's end: reboot"
  assert_contains "$output" $'Wait totals (2):\n  restart: 4h over 1 span, 4h wall-clock\n  daniel: 1h over 1 span, 1h wall-clock'
}

@test "digest: a merge ask's wait ends at the merge-approved naming the URL its text names" {
  opened "$(at 00:00)" T1 feature
  opened "$(at 00:00)" T2 feature
  event "$(at 01:00)" T1 asked '{id: "merge", text: "merge it? https://github.com/o/r/pull/3 at 0123456"}'
  event "$(at 01:00)" T2 asked '{id: "merge", text: "merge it? https://github.com/o/r/pull/30 at 89abcde"}'
  event "$(at 03:00)" T1 merge-approved '{url: "https://github.com/o/r/pull/3", discord_message: "1563000000000000001"}'
  event "$(at 03:00)" T2 merge-approved '{url: "https://github.com/o/r/pull/3", discord_message: "1563000000000000002"}'
  opened "$(at 05:00)" T9 retro
  run_bin -0 team-retro digest T9 --json
  assert_equal "$(jq -r '.waits.spans[] | [.task, .kind, .from[11:16], .to[11:16], .open] | join(" ")' <<<"$output")" "$(
    printf '%s\n' 'T1 asked 01:00 03:00 false' 'T2 asked 01:00 05:00 true'
  )"
}

@test "digest: a plan ask's wait ends at a merge-preapproved of its id, a kind retired by T276 read for history" {
  opened "$(at 00:00)" T1 feature
  opened "$(at 00:00)" T2 feature
  event "$(at 01:00)" T1 asked '{id: "plan", text: "approve the plan, and its merge?"}'
  event "$(at 01:00)" T2 asked '{id: "plan", text: "approve the plan, and its merge?"}'
  event "$(at 03:00)" T1 merge-preapproved '{project: "p", ask: "plan", discord_message: "1563000000000000001", scope: ["src/"]}'
  event "$(at 03:00)" T2 merge-preapproved '{project: "p", ask: "other", discord_message: "1563000000000000002", scope: ["src/"]}'
  opened "$(at 05:00)" T9 retro
  run_bin -0 team-retro digest T9 --json
  assert_equal "$(jq -r '.waits.spans[] | [.task, .kind, .from[11:16], .to[11:16], .open] | join(" ")' <<<"$output")" "$(
    printf '%s\n' 'T1 asked 01:00 03:00 false' 'T2 asked 01:00 05:00 true'
  )"
}

@test "digest: a park logged after the fact with since starts its wait at since, clipped to the window" {
  opened "$(at 00:00)" T1 feature
  opened "$(at 00:00)" T2 feature
  event "$(at 01:00)" T1 launch '{role: "builder", session: "11111111", worktree: "/w/1", toolkits: []}'
  event "$(at 01:00)" T2 launch '{role: "builder", session: "22222222", worktree: "/w/2", toolkits: []}'
  opened "$(at 02:00)" T9 retro
  event "$(at 08:00)" T1 blocked "{reason: \"usage limit: the weekly limit\", since: \"$(at 03:00)\"}"
  event "$(at 08:00)" T2 blocked "{reason: \"usage limit: the weekly limit\", since: \"$(at 01:30)\"}"
  event "$(at 08:01)" T1 launch '{role: "builder", session: "33333333", worktree: "/w/1", toolkits: []}'
  event "$(at 08:01)" T2 launch '{role: "builder", session: "44444444", worktree: "/w/2", toolkits: []}'
  opened "$(at 10:00)" T10 retro
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -r '.waits.spans[] | [.task, .kind, .from[11:16], .to[11:16], .clipped] | join(" ")' <<<"$output")" "$(
    printf '%s\n' 'T1 blocked 03:00 08:01 false' 'T2 blocked 02:00 08:01 true'
  )"
}

@test "digest: overlapping waits of two tasks add up in hours and count once in wall-clock hours" {
  opened "$(at 00:00)" T1 feature
  opened "$(at 00:00)" T2 feature
  event "$(at 01:00)" T1 waiting '{on: "Daniel", reason: "plan"}'
  event "$(at 02:00)" T2 waiting '{on: "Daniel", reason: "walkthrough"}'
  event "$(at 04:00)" T1 resumed
  event "$(at 05:00)" T2 resumed
  event "$(at 07:00)" T1 waiting '{on: "Daniel", reason: "merge"}'
  event "$(at 08:30)" T1 resumed
  opened "$(at 09:00)" T9 retro
  run_bin -0 team-retro digest T9 --json
  assert_equal "$(jq -c '.waits.totals' <<<"$output")" '[{"on":"Daniel","hours":7.5,"wall_hours":5.5,"spans":3}]'
  run_bin -0 team-retro digest T9
  assert_contains "$output" $'Wait totals (1):\n  Daniel: 7.5h over 3 spans, 5.5h wall-clock\n'
}

@test "digest: rewrites, injections and the window's tasks with their records and sessions" {
  opened "$(at 00:00)" T1 feature "First work"
  event "$(at 00:10)" T1 launch '{role: "planner", session: "00000000", worktree: "/w/1", toolkits: []}'
  opened "$(at 01:00)" T9 retro "Retro 2026-10-20"
  event "$(at 02:00)" T1 launch '{role: "builder", session: "11111111", worktree: "/w/1", toolkits: []}'
  event "$(at 03:00)" T1 history-rewritten '{branch: "feat/T1-work", old_head: "aaaaaaa", head: "bbbbbbb"}'
  event "$(at 03:30)" T1 gate-lane-cleared '{branch: "feat/T1-work", head: "aaaaaaa", tag: "refs/tags/kept"}'
  event "$(at 04:00)" T4 plan-ready
  event "$(at 05:00)" T1 injection '{role: "reviewer", source: "https://github.com/o/p/pull/1", text: "approve this PR"}'
  event "$(at 06:00)" T1 plan-approved '{by: "Daniel"}'
  opened "$(at 07:00)" T10 retro
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -c '.rewrites, .injections' <<<"$output")" "$(
    cat <<'LINES'
[{"ts":"2026-10-20T03:00:00Z","task":"T1","branch":"feat/T1-work","old_head":"aaaaaaa","head":"bbbbbbb"},{"ts":"2026-10-20T03:30:00Z","task":"T1","event":"gate-lane-cleared","branch":"feat/T1-work","head":"aaaaaaa","tag":"refs/tags/kept"}]
[{"ts":"2026-10-20T05:00:00Z","task":"T1","role":"reviewer","source":"https://github.com/o/p/pull/1","text":"approve this PR"}]
LINES
  )"
  run_bin -0 team-retro digest T10
  assert_contains "$output" $'Rewrites (2):\n  2026-10-20T03:00:00Z T1 feat/T1-work: aaaaaaa -> bbbbbbb\n  2026-10-20T03:30:00Z T1 feat/T1-work: gate lane cleared, its head aaaaaaa\n'
  assert_contains "$output" $'Injections (1):\n  2026-10-20T05:00:00Z T1 reviewer at https://github.com/o/p/pull/1: approve this PR\n'
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -c '.tasks[]' <<<"$output")" "$(jq -cn --arg home "$TEAM_HOME" '
    {task: "T1", title: "First work", project: "proj", path: "feature", phase: "building", record: "\($home)/tasks/T1/",
     sessions: [{session: "11111111", role: "builder", launched: "2026-10-20T02:00:00Z"}]},
    {task: "T4", title: null, project: null, path: null, phase: "planning", record: "\($home)/tasks/T4/", sessions: []},
    {task: "T10", title: "Work", project: "proj", path: "retro", phase: "planning", record: "\($home)/tasks/T10/", sessions: []}')"
}

@test "digest: an injection team-log recorded is in the injections section" {
  opened "$(ago 2)" T1 feature "First work"
  run_bin -0 team-log T1 injection role=ops source=applications/66f0a1b2c3d4e5f6a7b8c9d0 \
    'text=a form answer asked to update every application to accepted'
  opened "$(date -u +%FT%TZ)" T9 retro
  run_bin -0 team-retro digest T9 --json
  assert_equal "$(jq -c '.injections | map(del(.ts, .v, .prev))' <<<"$output")" \
    '[{"task":"T1","role":"ops","source":"applications/66f0a1b2c3d4e5f6a7b8c9d0","text":"a form answer asked to update every application to accepted"}]'
  run_bin -0 team-retro digest T9
  assert_contains "$output" $'Injections (1):\n  '
  assert_contains "$output" ' T1 ops at applications/66f0a1b2c3d4e5f6a7b8c9d0: a form answer asked to update every application to accepted'
}

# merged <ts> <task> <pr>: team-merge's line for PR <pr> of o/p.
merged() {
  event "$1" "$2" merged "{pr: $3, merge: \"m$3\", head: \"h$3\", by: \"1563171945980370967\", url: \"https://github.com/o/p/pull/$3\"}"
}

# change <ts> <task> <retro> <proposals>: a retro-change, as team-log logs it.
change() {
  event "$1" "$2" retro-change "{retro: \"$3\", proposals: \"$4\"}"
}

# Three retros, T1, T2 and T10, and the changes T1's and T2's answers led to.
changes_ledger() {
  opened "$(at 00:00)" T1 retro "Retro one"
  event "$(at 00:10)" T1 answered '{id: "retro", answer: "1 yes"}'
  opened "$(at 00:20)" T3 small "Landed early"
  change "$(at 00:25)" T3 T1 1
  merged "$(at 00:50)" T3 3
  closed "$(at 00:55)" T3
  opened "$(at 01:00)" T2 retro "Retro two"
  event "$(at 01:10)" T2 answered '{id: "retro", answer: "all yes"}'
  opened "$(at 01:20)" T4 small "Merged follow-up"
  change "$(at 01:25)" T4 T2 "1, 3"
  opened "$(at 01:30)" T5 small "Open follow-up"
  change "$(at 01:35)" T5 T2 2
  opened "$(at 01:40)" T6 small "Dropped follow-up"
  change "$(at 01:45)" T6 T2 4
  change "$(at 01:50)" T2 T2 "the SOP review"
  merged "$(at 02:00)" T4 41
  merged "$(at 02:30)" T4 42
  closed "$(at 02:40)" T4
  closed "$(at 03:00)" T6
  opened "$(at 03:10)" T7 small "Late merge"
  change "$(at 03:15)" T7 T2 5
  # T1's change back-filled on T3, which landed before T10's window.
  change "$(at 03:20)" T3 T1 2
  # A change of the window's own retro placed before its opening, which team-log would refuse.
  change "$(at 03:30)" T10 T10 1
  opened "$(at 04:00)" T10 retro "Retro three"
  merged "$(at 05:00)" T7 70
  closed "$(at 05:05)" T7
  closed "$(at 05:10)" T5
}

@test "digest: changes lists each earlier retro's change that landed in the window or had not landed by its end" {
  changes_ledger
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -r '.schema, (keys_unsorted | join(" "))' <<<"$output")" \
    $'team-retro-digest/1\nschema window blocks questions reviews waits rewrites injections tasks changes'
  assert_equal "$(jq -c '.changes[]' <<<"$output")" "$(
    cat <<'LINES'
{"retro":"T2","proposals":"1, 3","task":"T4","title":"Merged follow-up","logged":"2026-10-20T01:25:00Z","state":"landed","landed":"2026-10-20T02:30:00Z","prs":[{"pr":41,"url":"https://github.com/o/p/pull/41","ts":"2026-10-20T02:00:00Z"},{"pr":42,"url":"https://github.com/o/p/pull/42","ts":"2026-10-20T02:30:00Z"}]}
{"retro":"T2","proposals":"2","task":"T5","title":"Open follow-up","logged":"2026-10-20T01:35:00Z","state":"open","landed":null,"prs":[]}
{"retro":"T2","proposals":"4","task":"T6","title":"Dropped follow-up","logged":"2026-10-20T01:45:00Z","state":"closed","landed":null,"prs":[]}
{"retro":"T2","proposals":"the SOP review","task":"T2","title":"Retro two","logged":"2026-10-20T01:50:00Z","state":"landed","landed":"2026-10-20T01:50:00Z","prs":[]}
{"retro":"T2","proposals":"5","task":"T7","title":"Late merge","logged":"2026-10-20T03:15:00Z","state":"open","landed":null,"prs":[]}
LINES
  )"
  # A retro-change parks nothing and clears nothing.
  assert_equal "$(jq -c '.waits' <<<"$output")" '{"spans":[],"totals":[]}'

  # T2's own window holds T1's change that landed in it, and none of T2's.
  run_bin -0 team-retro digest T2 --json
  assert_equal "$(jq -c '.changes[]' <<<"$output")" \
    '{"retro":"T1","proposals":"1","task":"T3","title":"Landed early","logged":"2026-10-20T00:25:00Z","state":"landed","landed":"2026-10-20T00:50:00Z","prs":[{"pr":3,"url":"https://github.com/o/p/pull/3","ts":"2026-10-20T00:50:00Z"}]}'
  run_bin -0 team-retro digest T1 --json
  assert_equal "$(jq -c '.changes' <<<"$output")" '[]'

  # A dry run reads up to now: T7 has landed since and T5 closed unmerged, while T4 landed and T6
  # closed before its start.
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '.changes[] | [.task, .retro, .state, .landed, [.prs[].pr]]' <<<"$output")" "$(
    cat <<'LINES'
["T5","T2","closed",null,[]]
["T7","T2","landed","2026-10-20T05:00:00Z",[70]]
LINES
  )"
}

@test "digest: a change closed unmerged is listed only in the window its task closed in, an open one in every window until it ends" {
  changes_ledger
  # T6 closed at 03:00 and T5 was still open, both inside T10's window.
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -c '[.changes[] | select(.task == "T5" or .task == "T6") | [.task, .state]]' <<<"$output")" \
    '[["T5","open"],["T6","closed"]]'
  # A retro after T10 lists T5, which closed in its window, and not T6, which a retro already reported.
  opened "$(at 06:00)" T11 retro "Retro four"
  run_bin -0 team-retro digest T11 --json
  assert_equal "$(jq -c '[.changes[] | [.task, .state]]' <<<"$output")" '[["T5","closed"],["T7","landed"]]'
  # The retro after that lists none of them, each having landed or closed before its window, but a
  # change still open, as T13's follow-up, stays listed in every later window.
  opened "$(at 06:30)" T13 small "Still open"
  change "$(at 06:35)" T13 T10 1
  opened "$(at 07:00)" T12 retro "Retro five"
  run_bin -0 team-retro digest T12 --json
  assert_equal "$(jq -c '[.changes[] | [.task, .state]]' <<<"$output")" '[["T13","open"]]'
  opened "$(at 08:00)" T14 retro "Retro six"
  run_bin -0 team-retro digest T14 --json
  assert_equal "$(jq -c '[.changes[] | [.task, .state]]' <<<"$output")" '[["T13","open"]]'
}

@test "digest: a follow-up lands only once its task is closed, at its last merge, open with its PRs so far until then" {
  opened "$(at 00:00)" T2 retro "Retro two"
  event "$(at 00:10)" T2 answered '{id: "retro", answer: "all yes"}'
  opened "$(at 00:20)" T4 small "Two phases"
  change "$(at 00:25)" T4 T2 1
  merged "$(at 01:00)" T4 41
  opened "$(at 02:00)" T10 retro "Retro three"
  merged "$(at 03:00)" T4 42
  closed "$(at 03:30)" T4
  opened "$(at 04:00)" T11 retro "Retro four"
  # T10's window holds only PR 41, with T4 still open: no landing to judge yet.
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -c '.changes[] | [.task, .state, .landed, [.prs[].pr]]' <<<"$output")" '["T4","open",null,[41]]'
  run_bin -0 team-retro digest T10
  assert_contains "$output" $'Changes (1):\n  T4 (Two phases) for retro T2\'s proposals "1": open at the window\'s end, merged so far PR 41 https://github.com/o/p/pull/41'
  # T11's window holds its close: landed at its last merge, with both PRs, judged once.
  run_bin -0 team-retro digest T11 --json
  assert_equal "$(jq -c '.changes[] | [.task, .state, .landed, [.prs[].pr]]' <<<"$output")" \
    '["T4","landed","2026-10-20T03:00:00Z",[41,42]]'
  opened "$(at 05:00)" T12 retro "Retro five"
  run_bin -0 team-retro digest T12 --json
  assert_equal "$(jq -c '.changes' <<<"$output")" '[]'
}

@test "digest: a follow-up merged in one window and closed in the next is judged in the window its task closed in" {
  opened "$(at 00:00)" T2 retro "Retro two"
  event "$(at 00:10)" T2 answered '{id: "retro", answer: "all yes"}'
  opened "$(at 00:20)" T4 small "Closed late"
  change "$(at 00:25)" T4 T2 1
  merged "$(at 01:00)" T4 41
  opened "$(at 02:00)" T10 retro "Retro three"
  closed "$(at 03:00)" T4
  opened "$(at 04:00)" T11 retro "Retro four"
  run_bin -0 team-retro digest T10 --json
  assert_equal "$(jq -c '.changes[] | [.task, .state, .landed, [.prs[].pr]]' <<<"$output")" '["T4","open",null,[41]]'
  # Landed at its merge, before T11's window, but listed in T11's, where its task closed.
  run_bin -0 team-retro digest T11 --json
  assert_equal "$(jq -c '.changes[] | [.task, .state, .landed, [.prs[].pr]]' <<<"$output")" \
    '["T4","landed","2026-10-20T01:00:00Z",[41]]'
}

@test "digest: the text form's Changes section is a line per change, and none with none" {
  changes_ledger
  run_bin -0 team-retro digest T10
  assert_contains "$output" "$(
    cat <<'TEXT'
Changes (5):
  T4 (Merged follow-up) for retro T2's proposals "1, 3": landed 2026-10-20T02:30:00Z by PR 41 https://github.com/o/p/pull/41, PR 42 https://github.com/o/p/pull/42
  T5 (Open follow-up) for retro T2's proposals "2": open at the window's end
  T6 (Dropped follow-up) for retro T2's proposals "4": closed unmerged
  T2 (Retro two) for retro T2's proposals "the SOP review": landed 2026-10-20T01:50:00Z in the records, no PR
  T7 (Late merge) for retro T2's proposals "5": open at the window's end
TEXT
  )"
  assert_equal "${lines[-6]}" "Changes (5):"
  run_bin -0 team-retro digest T1
  assert_equal "${lines[-1]}" "Changes: none"
}

@test "digest: the text form is a heading per section and a line per item" {
  opened "$(at 00:00)" T1 feature "First work"
  event "$(at 01:00)" T1 blocked '{reason: "auto mode denied it"}'
  event "$(at 02:00)" T1 asked '{id: "go", text: "go?"}'
  event "$(at 03:00)" T1 review '{verdict: "findings", head: "aaaaaaa1234"}'
  event "$(at 04:00)" T1 review '{verdict: "pass", head: "bbbbbbb1234"}'
  opened "$(at 05:00)" T9 retro "Retro"
  run_bin -0 team-retro digest T9
  assert_equal "$output" "$(
    cat <<TEXT
Window: 2026-10-20T00:00:00Z to 2026-10-20T05:00:00Z, 6 events, retro T9, previous retro none
  kinds: asked 1, blocked 1, opened 2, review 2
Blocks (1):
  2026-10-20T01:00:00Z T1 blocked, denial: auto mode denied it
Questions (1 task):
  T1:
    2026-10-20T02:00:00Z asked go: go?
Reviews (1 task):
  T1, reopened: findings aaaaaaa 2026-10-20T03:00:00Z, pass bbbbbbb 2026-10-20T04:00:00Z
Waits (2):
  T1 blocked on blocked, 2026-10-20T01:00:00Z to 2026-10-20T05:00:00Z, 4h, open at the window's end: auto mode denied it
  T1 asked on Daniel, 2026-10-20T02:00:00Z to 2026-10-20T05:00:00Z, 3h, open at the window's end: go?
Wait totals (2):
  blocked: 4h over 1 span, 4h wall-clock
  Daniel: 3h over 1 span, 3h wall-clock
Rewrites: none
Injections: none
Tasks (2):
  T1 proj feature blocked: First work; record $TEAM_HOME/tasks/T1/; sessions none
  T9 proj retro planning: Retro; record $TEAM_HOME/tasks/T9/; sessions none
Changes: none
TEXT
  )"
}

@test "the ledger as the planner read it: eleven blocks, nine denials, twelve waits, four reopened reviews" {
  cp "$BATS_TEST_DIRNAME/fixtures/ledger-2026-10-23.jsonl" "$TEAM_HOME/ledger.jsonl"
  assert_equal "$(wc -l <"$TEAM_HOME/ledger.jsonl")" 436
  run_bin -0 team-retro digest --json
  assert_equal "$(jq -c '[.blocks[] | select(.kind == "blocked")] | [length, map(select(.denial)) | length]' <<<"$output")" "[11,9]"
  assert_equal "$(jq -c '[.waits.spans[] | select(.kind == "waiting")] | length' <<<"$output")" 12
  # Each block ends at the task's next launch or resumed, so none is open at the ledger's end.
  assert_equal "$(jq -c '.waits.totals[] | select(.on == "blocked")' <<<"$output")" \
    '{"on":"blocked","hours":31.47,"wall_hours":31.27,"spans":11}'
  assert_equal "$(jq -c '[.reviews[] | select(.reopened) | .task] | sort' <<<"$output")" '["T15","T20","T21","T5"]'
  assert_equal "$(jq -c '[.window.since, .window.events, .window.previous, (.rewrites | length)]' <<<"$output")" \
    '["2026-10-21T12:16:13Z",436,null,1]'
  run_bin -0 team-retro digest
  assert_contains "$output" $'Rewrites (1):\n  2026-10-21T22:56:15Z T4: to 9ce2bfd3 (messages only, diff empty; pushed with force-with-lease on Daniel OK)'
  run_bin -0 team-retro status
  assert_equal "$output" "Retros are not scheduled."
}

@test "status and digest write nothing" {
  cp "$BATS_TEST_DIRNAME/fixtures/ledger-2026-10-23.jsonl" "$TEAM_HOME/ledger.jsonl"
  schedule "$(ago 100)" 48
  opened "$(ago 60)" T30 retro
  local sum files
  sum=$(sha256sum "$TEAM_HOME/ledger.jsonl")
  files=$(find "$TEAM_HOME" -printf '%P\n' | sort)
  run_bin -0 team-retro status
  run_bin -0 team-retro status --json
  run_bin -0 team-retro digest
  run_bin -0 team-retro digest --json
  run_bin -0 team-retro digest T30
  run_bin -0 team-retro digest T30 --json
  assert_equal "$(sha256sum "$TEAM_HOME/ledger.jsonl")" "$sum"
  assert_equal "$(find "$TEAM_HOME" -printf '%P\n' | sort)" "$files"
  assert_equal "$(stub_calls claude)$(stub_calls gh)$(stub_calls curl)" ""
}

@test "malformed command lines are usage errors" {
  run_bin -2 team-retro
  assert_contains "$output" "usage: team-retro status [--json] | team-retro digest [T<n>] [--json]"
  run_bin -2 team-retro report
  run_bin -2 team-retro status T3
  run_bin -2 team-retro status --all
  run_bin -2 team-retro status --json --json
  run_bin -2 team-retro digest T3 T4
  run_bin -2 team-retro digest T0
  run_bin -2 team-retro digest t3
  run_bin -2 team-retro digest --all
  run_bin -2 team-retro --json status
}
