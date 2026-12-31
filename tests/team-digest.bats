#!/usr/bin/env bats
# team-digest: the posted digest's times, read from the team home's assistant/digest.json, and its
# next slots in Daniel's zone (zone.json) and in UTC, whatever the machine's own zone; its draft,
# from each source stubbed; and its run, which posts each slot's digest once through the real team
# inbox --post --assistant, through the test's door to the stub Discord (discord_stub).

load helpers/common
load helpers/inbox

setup() {
  sandbox
  # run posts through team inbox, whose post passes the outbound content scan.
  scan_registry
  mkdir -p "$TEAM_HOME/assistant"
  schedule=$TEAM_HOME/assistant/digest.json
  # 2026-11-24T14:35:00Z, 22:35 in Taipei.
  export TEAM_DIGEST_NOW=1795530900
}

# Write Daniel's zone and the schedule's times, as a JSON list's insides: write_schedule <zone>
# <times>
write_schedule() {
  printf '{"zone": "%s"}\n' "$1" >"$TEAM_HOME/zone.json"
  printf '{"times": [%s]}\n' "$2" >"$schedule"
}

@test "--help names next, draft and run, the posted digest and the clock seam TEAM_DIGEST_NOW" {
  run_bin team-digest --help
  assert_equal "$status" 0
  assert_contains "$output" "team-digest next [--count <n>]"
  assert_contains "$output" "team-digest draft [--slot <HH:MM>]"
  assert_contains "$output" "team-digest run"
  assert_contains "$output" "the posted digest"
  assert_contains "$output" "TEAM_DIGEST_NOW"
}

@test "next prints the next three slots in Asia/Taipei and UTC, whatever the machine's zone" {
  write_schedule Asia/Taipei '"06:00", "12:00", "18:00"'
  local expected
  expected=$'2026-11-25 06:00 Asia/Taipei = 2026-11-24 22:00 UTC (overnight progress)
2026-11-25 12:00 Asia/Taipei = 2026-11-25 04:00 UTC (check-in)
2026-11-25 18:00 Asia/Taipei = 2026-11-25 10:00 UTC (before the night)'
  run_bin team-digest next
  assert_equal "$status" 0
  assert_equal "$output" "$expected"
  TZ=America/Vancouver run_bin team-digest next
  assert_equal "$status" 0
  assert_equal "$output" "$expected"
  TZ=UTC run_bin team-digest next
  assert_equal "$output" "$expected"
}

@test "next takes the times in any order, and a slot at now is not next" {
  write_schedule Asia/Taipei '"18:00", "06:00", "12:00"'
  # 2026-11-24T22:00:00Z, 06:00 in Taipei exactly.
  TEAM_DIGEST_NOW=1795557600 run_bin team-digest next --count 2
  assert_equal "$status" 0
  assert_equal "$output" $'2026-11-25 12:00 Asia/Taipei = 2026-11-25 04:00 UTC (check-in)
2026-11-25 18:00 Asia/Taipei = 2026-11-25 10:00 UTC (before the night)'
}

@test "--count takes 1 to 20, and the labels follow the slot's place for one, two and three times" {
  write_schedule Asia/Taipei '"06:00", "12:00", "18:00"'
  run_bin team-digest next --count 1
  assert_equal "$output" "2026-11-25 06:00 Asia/Taipei = 2026-11-24 22:00 UTC (overnight progress)"
  run_bin team-digest next --count 20
  assert_equal "$status" 0
  assert_equal "$(wc -l <<<"$output")" 20
  assert_equal "${lines[19]}" "2026-12-01 12:00 Asia/Taipei = 2026-12-01 04:00 UTC (check-in)"
  local count
  for count in 0 21 -1 x ''; do
    run_bin team-digest next --count "$count"
    assert_equal "$status" 2
    assert_equal "$output" "team-digest: --count takes a whole number from 1 to 20"
  done
  run_bin team-digest next --count
  assert_equal "$status" 2
  run_bin team-digest next --later
  assert_equal "$status" 2

  write_schedule Asia/Taipei '"09:30"'
  run_bin team-digest next --count 2
  assert_equal "$output" $'2026-11-25 09:30 Asia/Taipei = 2026-11-25 01:30 UTC (check-in)
2026-11-26 09:30 Asia/Taipei = 2026-11-26 01:30 UTC (check-in)'

  write_schedule Asia/Taipei '"23:00", "07:00"'
  run_bin team-digest next --count 3
  assert_equal "$output" $'2026-11-24 23:00 Asia/Taipei = 2026-11-24 15:00 UTC (before the night)
2026-11-25 07:00 Asia/Taipei = 2026-11-24 23:00 UTC (overnight progress)
2026-11-25 23:00 Asia/Taipei = 2026-11-25 15:00 UTC (before the night)'

  write_schedule Asia/Taipei '"06:00", "09:00", "12:00", "15:00", "18:00", "21:00"'
  run_bin team-digest next --count 6
  assert_equal "$output" $'2026-11-25 06:00 Asia/Taipei = 2026-11-24 22:00 UTC (overnight progress)
2026-11-25 09:00 Asia/Taipei = 2026-11-25 01:00 UTC (check-in)
2026-11-25 12:00 Asia/Taipei = 2026-11-25 04:00 UTC (check-in)
2026-11-25 15:00 Asia/Taipei = 2026-11-25 07:00 UTC (check-in)
2026-11-25 18:00 Asia/Taipei = 2026-11-25 10:00 UTC (check-in)
2026-11-25 21:00 Asia/Taipei = 2026-11-25 13:00 UTC (before the night)'
}

@test "a zone change moves every slot to the new zone's wall times" {
  write_schedule Asia/Taipei '"06:00", "12:00", "18:00"'
  run_bin team-digest next --count 1
  assert_equal "$output" "2026-11-25 06:00 Asia/Taipei = 2026-11-24 22:00 UTC (overnight progress)"
  write_schedule Europe/London '"06:00", "12:00", "18:00"'
  run_bin team-digest next
  assert_equal "$output" $'2026-11-24 18:00 Europe/London = 2026-11-24 18:00 UTC (before the night)
2026-11-25 06:00 Europe/London = 2026-11-25 06:00 UTC (overnight progress)
2026-11-25 12:00 Europe/London = 2026-11-25 12:00 UTC (check-in)'
}

@test "a wall time a clock change skips or repeats is said in its line" {
  write_schedule America/New_York '"01:30", "02:30"'
  # 2026-03-07T12:00:00Z: the clocks go from 02:00 to 03:00 on 2026-03-08, so 02:30 is skipped.
  TEAM_DIGEST_NOW=$(date -ud 2026-03-07T12:00:00Z +%s) run_bin team-digest next --count 3
  assert_equal "$status" 0
  assert_equal "$output" $'2026-03-08 01:30 America/New_York = 2026-03-08 06:30 UTC (overnight progress)
2026-03-08 03:30 America/New_York = 2026-03-08 07:30 UTC (before the night; 02:30 does not occur that day)
2026-03-09 01:30 America/New_York = 2026-03-09 05:30 UTC (overnight progress)'
  # 2026-10-31T12:00:00Z: the clocks go from 02:00 back to 01:00 on 2026-11-01, so 01:30 comes
  # twice.
  TEAM_DIGEST_NOW=$(date -ud 2026-10-31T12:00:00Z +%s) run_bin team-digest next --count 2
  assert_equal "$status" 0
  assert_equal "$output" $'2026-11-01 01:30 America/New_York = 2026-11-01 05:30 UTC (overnight progress; 01:30 occurs twice that day, the first taken)
2026-11-01 02:30 America/New_York = 2026-11-01 07:30 UTC (before the night)'
}

@test "with no schedule the digest is off: next says so and exits 0" {
  run_bin team-digest next
  assert_equal "$status" 0
  assert_equal "$output" "the digest is off: no $TEAM_HOME/assistant/digest.json"
}

@test "a bad schedule is one line naming the field and why, exit 1" {
  check() {
    run_bin team-digest next
    assert_equal "$status" 1
    assert_equal "$output" "team-digest: assistant/digest.json: $1"
  }
  write_schedule Asia/Taipei '"6:00"'
  check 'times: "6:00" is no time: a time is HH:MM from 00:00 to 23:59'
  write_schedule Asia/Taipei '"06:00", "24:00"'
  check 'times: "24:00" is no time: a time is HH:MM from 00:00 to 23:59'
  write_schedule Asia/Taipei '"06:00", 7'
  check 'times: 7 is no time: a time is HH:MM from 00:00 to 23:59'
  write_schedule Asia/Taipei '"06:00", "12:00", "06:00"'
  check 'times: "06:00" is listed twice'
  write_schedule Asia/Taipei ''
  check 'times: 0 times, and the list takes 1 to 6'
  write_schedule Asia/Taipei '"01:00", "02:00", "03:00", "04:00", "05:00", "06:00", "07:00"'
  check 'times: 7 times, and the list takes 1 to 6'
  echo '{"times": "06:00"}' >"$schedule"
  check 'times: missing or not a list'
  echo '{"zone": "Asia/Taipei"}' >"$schedule"
  check 'times: missing or not a list'
  echo 'zone: Asia/Taipei' >"$schedule"
  check 'not a JSON object'
  echo '[]' >"$schedule"
  check 'not a JSON object'
}

@test "the digest's zone is Daniel's zone: a zone.json that breaks a rule refuses, naming team zone's line" {
  local zone
  write_schedule Asia/Taipei '"06:00"'
  for zone in Mars/Olympus Asia 'Asia/Taipei;id' 'Asia Taipei' '+08:00' ''; do
    printf '{"zone": "%s"}\n' "$zone" >"$TEAM_HOME/zone.json"
    run_bin team-digest next
    assert_equal "$status" 1
    assert_equal "$output" "team-digest: team zone: zone.json: zone: \"$zone\" is not an IANA zone name (letters, digits, _, -, + and / only, one the zone database knows, in the database's own spelling, as Asia/Taipei)"
  done
  echo '{"machines": {}}' >"$TEAM_HOME/zone.json"
  run_bin team-digest next
  assert_equal "$status" 1
  assert_equal "$output" "team-digest: team zone: zone.json: zone: missing, Daniel's zone is one IANA name"
  echo 'not json' >"$TEAM_HOME/zone.json"
  run_bin team-digest draft
  assert_equal "$status" 1
  assert_contains "$output" "team-digest: team zone: zone.json: file: not JSON"
  run_bin team-digest run
  assert_equal "$status" 1
  assert_contains "$output" "team-digest: team zone: zone.json: file: not JSON"
}

@test "an old team with no zone command refuses the digest naming its failure, and never runs on UTC" {
  write_schedule Asia/Taipei '"06:00"'
  local stub
  stub=$(shared old-team <<'EOF'
#!/usr/bin/env bash
echo "error: unrecognized subcommand 'zone'" >&2
exit 2
EOF
  )
  TEAM_CLI=$stub run_bin team-digest next
  assert_equal "$status" 1
  assert_equal "$output" "team-digest: team zone: error: unrecognized subcommand 'zone'"
  TEAM_CLI=$stub run_bin team-digest run
  assert_equal "$status" 1
  assert_contains "$output" "team-digest: team zone: error: unrecognized subcommand 'zone'"
  [[ ! -e $TEAM_HOME/assistant/digest-posted ]]
}

@test "zone.json sets the zone and digest.json's zone, if any, is ignored" {
  echo '{"zone": "America/New_York", "times": ["06:00"]}' >"$schedule"
  echo '{"zone": "Asia/Taipei"}' >"$TEAM_HOME/zone.json"
  run_bin team-digest next
  assert_equal "$status" 0
  assert_contains "$output" "2026-11-25 06:00 Asia/Taipei = 2026-11-24 22:00 UTC"
}

@test "with no zone.json, digest.json's zone is read as before (the bridge)" {
  echo '{"zone": "Asia/Taipei", "times": ["06:00"]}' >"$schedule"
  run_bin team-digest next
  assert_equal "$status" 0
  assert_contains "$output" "2026-11-25 06:00 Asia/Taipei = 2026-11-24 22:00 UTC"
}

@test "with no zone.json, a digest.json zone that breaks a rule is still refused" {
  echo '{"zone": "Mars/Olympus", "times": ["06:00"]}' >"$schedule"
  run_bin team-digest next
  assert_equal "$status" 1
  assert_contains "$output" "team-digest: team zone: assistant/digest.json: zone: \"Mars/Olympus\" is not an IANA zone name"
}

@test "a digest.json of times alone is valid, and one with no times is still refused" {
  echo '{"zone": "Asia/Taipei"}' >"$TEAM_HOME/zone.json"
  echo '{"times": ["06:00", "18:30"]}' >"$schedule"
  run_bin team-digest next
  assert_equal "$status" 0
  echo '{}' >"$schedule"
  run_bin team-digest next
  assert_equal "$status" 1
  assert_equal "$output" "team-digest: assistant/digest.json: times: missing or not a list"
}

@test "TEAM_DIGEST_NOW must be seconds since the epoch, and a subcommand is needed" {
  write_schedule Asia/Taipei '"06:00"'
  TEAM_DIGEST_NOW=2026-11-24T14:35:00Z run_bin team-digest next
  assert_equal "$status" 1
  assert_equal "$output" "team-digest: TEAM_DIGEST_NOW must be seconds since the epoch, not 2026-11-24T14:35:00Z"
  run_bin -2 team-digest run now
  run_bin team-digest
  assert_equal "$status" 2
  run_bin team-digest later
  assert_equal "$status" 2
}

@test "next reads the real clock without TEAM_DIGEST_NOW" {
  write_schedule Asia/Taipei '"06:00"'
  unset TEAM_DIGEST_NOW
  run_bin team-digest next --count 1
  assert_equal "$status" 0
  local at
  at=$(date -ud "$(sed -E 's/^.* = ([0-9-]+ [0-9:]+) UTC.*$/\1/' <<<"$output")" +%s)
  ((at > $(date +%s) && at <= $(date +%s) + 86400))
}

# The draft's sources, each a stub: team-digest runs from a code checkout of the test's own whose
# team (for team inbox, team notice, team uptime and team queue), team-sweep and team-quota are the
# logging stub, answering with nothing waiting, no finding, production up (production_reply), the
# week 62% used and no queue, as no proposal in the ledger asks for one; the live session list is
# empty and Discord answers GET channels/<id> from $STUB_FIXTURES/threads/<id>.json, any other call
# failing as a 404 does.
draft_views() {
  write_schedule Asia/Taipei '"06:00", "12:00", "18:00"'
  # 2026-11-24T22:02:00Z, Wednesday 06:02 in Taipei, two minutes after the overnight slot.
  export TEAM_DIGEST_NOW=1795557720
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT" "$STUB_FIXTURES/threads"
  copy_bin "$CODE_CHECKOUT/bin"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  local view
  for view in team team-sweep team-quota; do
    ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/$view"
  done
  # team answers team notice list --digest --json from team-notices.json, no notices without one,
  # team uptime --json from production.json, team queue list --json from queue.json and team inbox
  # --lines from its reply.
  stub_script team <<'SH'
if [[ $1 == queue ]]; then
  print_file "$STUB_FIXTURES/queue.json"
  exit 0
fi
if [[ $1 == uptime ]]; then
  print_file "$STUB_FIXTURES/production.json"
  exit 0
fi
if [[ $1 == notice ]]; then
  if [[ -f $STUB_FIXTURES/team-notices.json ]]; then print_file "$STUB_FIXTURES/team-notices.json"; else echo '{"notices": []}'; fi
  exit 0
fi
print_file "$STUB_FIXTURES/team.out"
SH
  stub_reply team $'**Waiting on you**\nNothing waits on you.'
  stub_reply team-sweep '[]'
  production_reply "Production: all 2 checks up, last checked 05:55"
  stub_reply team-quota '{"schema": "team-quota/1", "reading": {"at": "2026-11-24T21:50:00Z"}, "age_minutes": 12, "fresh": true,
    "windows": [{"name": "five_hour", "used": 10, "resets_at": "2026-11-25T01:00:00Z", "reset": false},
      {"name": "seven_day", "used": 62.4, "resets_at": "2026-11-30T01:00:00Z", "reset": false}]}'
  stub_reply claude '[]'
  stub_script curl <<'SH'
if [[ ${*: -1} =~ ^https://discord\.com/api/v10/channels/([0-9]+)$ && -f $STUB_FIXTURES/threads/${BASH_REMATCH[1]}.json ]]; then
  print_file "$STUB_FIXTURES/threads/${BASH_REMATCH[1]}.json"
  exit 0
fi
echo "curl: (22) The requested URL returned error: 404" >&2
exit 22
SH
}

# team uptime --json's answer, its line <line>, or null with none: production_reply [<line>]
production_reply() {
  jq -n --arg line "${1-}" '{schema: "team-uptime/1", line: (if $line == "" then null else $line end)}' \
    >"$STUB_FIXTURES/production.json"
}

# Append an event of <task> at <ts> to the ledger: event <ts> <task> <kind> [<jq object of its
# fields>]
event() {
  jq -nc --arg ts "$1" --arg task "$2" --arg kind "$3" "{ts: \$ts, task: \$task, event: \$kind} + (${4:-{\}})" \
    >>"$TEAM_HOME/ledger.jsonl"
}

# An opened event: opened <ts> <task> <title> [<path>]
opened() {
  event "$1" "$2" opened "{project: \"proj\", path: \"${4:-feature}\", type: \"feat\", title: \"$3\", branch: \"feat/$2\",
    base: \"dev\", base_sha: \"0123456\", worktree: \"/w/$2\"}"
}

# Discord's id of a message posted <seconds> before now: message_id <seconds>
message_id() {
  echo $((((TEAM_DIGEST_NOW - $1) * 1000 - 1420070400000) << 22))
}

# The thread <id>'s answer to GET channels/<id>, its last message <seconds> before now: thread_last
# <id> <seconds>
thread_last() {
  printf '{"id": "%s", "type": 11, "last_message_id": "%s"}\n' "$1" "$(message_id "$2")" >"$STUB_FIXTURES/threads/$1.json"
}

RANKED="-# Ranked by what each answer unblocks: its task while that waits on it, the open tasks blocked on that task, the task's ready tickets and a PR to merge; ties oldest first."
FOOT="-# Answer by number in #coordinator, or in the linked thread; the three words count there, not here."

@test "draft prints every section from its source, in order, for the period since the last 24 hours" {
  draft_views
  stub_reply team "**Waiting on you**
- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **3** T20 Cache design: topic under way <#2020> - unblocks 0
$RANKED
-# Owed you: T4 the reply"
  opened 2026-11-20T10:00:00Z T6 Six
  event 2026-11-23T21:00:00Z T6 merged '{pr: 6, merge: "m6", head: "h6", by: "default", url: "https://github.com/owner/proj/pull/6"}'
  opened 2026-11-20T10:00:00Z T7 Seven
  event 2026-11-24T10:00:00Z T7 merged '{pr: 7, merge: "m7", head: "h7", by: "default", url: "https://github.com/owner/proj/pull/7"}'
  opened 2026-11-20T10:00:00Z T9 Nine
  event 2026-11-23T10:00:00Z T9 stowed '{machine: "home-pc", worktrees: [], roles: ["builder"], cause: "level"}'
  opened 2026-11-24T12:00:00Z T12 Twelve
  opened 2026-11-24T13:00:00Z T20 "Cache design" topic
  event 2026-11-24T13:01:00Z T20 interview-thread '{conversation: "2020"}'
  opened 2026-11-24T14:00:00Z T21 "Toolkits" topic
  event 2026-11-24T14:01:00Z T21 interview-thread '{conversation: "2121"}'
  thread_last 2020 $((3 * 3600 + 120))
  stub_reply claude '[{"name": "T21-topic", "status": "idle", "id": "21212121"}]'
  stub_reply team-sweep '[{"task": "T5", "kind": "silent", "text": "T5 silent: T5-builder quiet for 40 min"}]' 1
  event 2026-11-24T14:02:00Z team proposal-proposed '{proposal: "top"}'
  printf '%s\n' '{"schema": "team-queue/2", "ready": [{"proposal": "top", "project": "proj", "priority": 1, "size": "S", "summary": "the fix"},
    {"proposal": "next", "project": "proj", "priority": 2, "size": "M", "summary": "later"}], "waiting": [], "opened": []}' \
    >"$STUB_FIXTURES/queue.json"
  run_bin -0 --separate-stderr team-digest draft
  assert_equal "$stderr" ""
  assert_equal "$output" "**Digest: overnight progress**, Wed 2026-11-25 06:00 Asia/Taipei

**Waiting on you**
- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4>
- **3** T20 Cache design: topic under way <#2020>
$RANKED
-# Owed you: T4 the reply
$FOOT

**Merged**
- T7 Seven: <https://github.com/owner/proj/pull/7>

**Opened and queued**
- T12 Twelve (feature)
- T20 Cache design (topic)
- T21 Toolkits (topic)
- Queue: 2 ready; next: top (proj, priority 1, S): the fix

**Stuck**
- T5 silent: T5-builder quiet for 40 min
- T9 Nine: stowed, waiting to resume

Production: all 2 checks up, last checked 05:55

**Usage and warnings**
- Week: 38% left, resets Mon 09:00

**Topics**
- T20 Cache design <#2020>: session none, last message 3 h ago
- T21 Toolkits <#2121>: session live, last message unknown"
  # Each source was asked as the spec says, and each topic's thread once.
  assert_equal "$(stub_calls team | sort)" '["inbox","--lines"]
["notice","list","--digest","--json"]
["queue","list","--json"]
["uptime","--json"]'
  assert_equal "$(stub_calls team-sweep)" '["--json"]'
  assert_equal "$(stub_calls team-quota)" '["status","--json"]'
  assert_equal "$(stub_calls curl | jq -r '.[-1]')" "https://discord.com/api/v10/channels/2020
https://discord.com/api/v10/channels/2121"
}

# Linux refuses one argument over 128 KB, and a queue view of 131,436 bytes stopped the sweep; the
# digest passes its views to jq by file, so a view of over 256 KB still reads.
@test "draft reads a queue, a sweep and a notice list of over 256 KB, each by file, not as an argument to jq" {
  draft_views
  event 2026-11-24T14:02:00Z team proposal-proposed '{proposal: "top"}'
  head -c 300000 /dev/zero | tr '\0' x >"$BATS_TEST_TMPDIR/pad"
  jq -cn --rawfile pad "$BATS_TEST_TMPDIR/pad" '{schema: "team-queue/2", waiting: [], opened: [], pad: $pad,
    ready: [{proposal: "top", project: "proj", priority: 1, size: "S", summary: "the fix"}]}' >"$STUB_FIXTURES/queue.json"
  jq -cn --rawfile pad "$BATS_TEST_TMPDIR/pad" '{notices: [{text: "a notice"}], pad: $pad}' >"$STUB_FIXTURES/team-notices.json"
  stub_reply team-sweep "$(jq -cn --rawfile pad "$BATS_TEST_TMPDIR/pad" '[{task: "T5", kind: "silent", text: "T5 silent: T5-builder quiet for 40 min", pad: $pad}]')" 1
  [[ $(wc -c <"$STUB_FIXTURES/queue.json") -gt 262144 ]]
  [[ $(stat -c %s "$BATS_TEST_TMPDIR/pad") -gt 262144 ]]
  run_bin -0 --separate-stderr team-digest draft
  assert_equal "$stderr" ""
  assert_contains "$output" "- Queue: 1 ready; next: top (proj, priority 1, S): the fix"
  assert_contains "$output" "- T5 silent: T5-builder quiet for 40 min"
  assert_contains "$output" "- a notice"
}

@test "draft shows each item's unblocks at the before the night slot alone, when over 0, and the foot only when something waits" {
  draft_views
  stub_reply team "**Waiting on you**
- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 keep: Keep (it) - unblocks 1 (1 task)
- **3** Assistant: the thing - unblocks 0
$RANKED"
  # 2026-11-25T10:05:00Z, 18:05 in Taipei.
  TEAM_DIGEST_NOW=1795601100 run_bin -0 team-digest draft
  assert_equal "$(sed -n 1,7p <<<"$output")" "**Digest: before the night**, Wed 2026-11-25 18:00 Asia/Taipei

**Waiting on you**
- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 keep: Keep (it) - unblocks 1 (1 task)
- **3** Assistant: the thing
$RANKED"
  assert_equal "${lines[6]}" "$FOOT"
  # At the noon check-in no item shows what it unblocks.
  run_bin -0 team-digest draft --slot 12:00
  assert_equal "$(sed -n 1,7p <<<"$output")" "**Digest: check-in**, Wed 2026-11-25 12:00 Asia/Taipei

**Waiting on you**
- **1** T4 Four: ready to merge at abc1234 <https://github.com/owner/proj/pull/4>
- **2** T5 keep: Keep (it)
- **3** Assistant: the thing
$RANKED"

  # With nothing waiting it says so, with no foot, and every empty section is left out.
  stub_reply team $'**Waiting on you**\nNothing waits on you.'
  production_reply
  run_bin -0 team-digest draft
  assert_equal "$output" "**Digest: overnight progress**, Wed 2026-11-25 06:00 Asia/Taipei

**Waiting on you**
Nothing waits on you.

**Usage and warnings**
- Week: 38% left, resets Mon 09:00"

  # A stale reading says its age, a week that reset since says so, and no reading says that.
  stub_reply team-quota '{"schema": "team-quota/1", "reading": {"at": "2026-11-24T16:00:00Z"}, "age_minutes": 362, "fresh": false,
    "windows": [{"name": "seven_day", "used": 104, "resets_at": "2026-11-30T01:00:00Z", "reset": false}]}'
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "- Week: 0% left, resets Mon 09:00, read 362 min ago"
  stub_reply team-quota '{"schema": "team-quota/1", "reading": {"at": "2026-11-17T16:00:00Z"}, "age_minutes": 9000, "fresh": false,
    "windows": [{"name": "seven_day", "used": 90, "resets_at": "2026-11-23T01:00:00Z", "reset": true}]}'
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "- Week: reset Mon 09:00, since the latest reading, read 9000 min ago"
  stub_reply team-quota '{"schema": "team-quota/1", "reading": null, "age_minutes": null, "fresh": false, "windows": []}'
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "- Week: no quota reading yet"
}

@test "draft says today, or the hours before the reset, of the day launches stop, and nothing with no forecast" {
  draft_views
  # forecast_reply <forecast as JSON>
  forecast_reply() {
    stub_reply team-quota "{\"schema\": \"team-quota/1\", \"reading\": {\"at\": \"2026-11-24T21:50:00Z\"}, \"age_minutes\": 12, \"fresh\": true,
      \"windows\": [{\"name\": \"seven_day\", \"used\": 62, \"resets_at\": \"2026-11-30T01:00:00Z\", \"reset\": false}], \"forecast\": $1}"
  }
  local week="- Week: 38% left, resets Mon 09:00" clause="; at the last day's rate launches stop about"

  # 08:00 UTC on the 25th is 16:00 of the digest's own day in Taipei.
  forecast_reply '{"at": "2026-11-25T08:00:00Z"}'
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "$week$clause today, 5 days before that (a rough guess)"
  forecast_reply '{"at": "2026-11-29T05:00:00Z"}'
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "$week$clause Sun, 20 hours before that (a rough guess)"
  forecast_reply '{"at": "2026-11-30T00:40:00Z"}'
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "$week$clause Mon, under an hour before that (a rough guess)"
  forecast_reply null
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "$week"
}

# team-quota is the real one here: the day launches stop comes from the machines' day files.
@test "draft names the day launches stop when the week runs out before its reset" {
  draft_views
  ln -f "$BATS_RUN_TMPDIR/shared/bin/team-quota" "$CODE_CHECKOUT/bin/team-quota"
  local now read_at resets
  now=$(date +%s)
  read_at=$((now - 60))
  resets=$(date -u -d "@$((now + 120 * 3600))" +%FT%TZ)
  # 40 points in a day, so the 45 left before launches stop at 95% last 27 hours, 93 hours before
  # the reset.
  day_reading vps $((read_at - 24 * 3600)) 10 "$resets"
  day_reading vps "$read_at" 50 "$resets"

  TEAM_DIGEST_NOW=$now run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "- Week: 50% left, resets $(TZ=Asia/Taipei date -d "$resets" '+%a %H:%M'); \
at the last day's rate launches stop about $(TZ=Asia/Taipei date -d "@$((read_at + 27 * 3600))" +%a), \
4 days before that (a rough guess)"
}

@test "draft's period runs from the last posted digest, and its lists stop at 15 merged or opened and 10 findings" {
  draft_views
  local i
  for i in $(seq 30 46); do
    opened 2026-11-20T10:00:00Z "T$i" "Task $i"
    event "$(printf '2026-11-24T%02d:00:00Z' $((i - 25)))" "T$i" merged "{pr: $i, merge: \"m\", head: \"h\", by: \"default\", url: \"https://github.com/owner/proj/pull/$i\"}"
  done
  stub_reply team-sweep "$(jq -nc '[range(12) | {task: "T\(. + 50)", kind: "silent", text: "T\(. + 50) silent"}]')" 1
  run_bin -0 team-digest draft
  assert_equal "$(sed -n '/^\*\*Merged/,/^$/p' <<<"$output")" "**Merged**
$(for i in $(seq 30 44); do echo "- T$i Task $i: <https://github.com/owner/proj/pull/$i>"; done)
- and 2 more"
  assert_equal "$(sed -n '/^\*\*Stuck/,/^$/p' <<<"$output")" "**Stuck**
$(for i in $(seq 50 59); do echo "- T$i silent"; done)
- and 2 more"
  # A digest posted at 13:30Z leaves the merges after it, and a posting line or a bad line counts
  # for nothing.
  printf '%s\n' '{"slot": "2026-11-24T10:00:00Z", "state": "posted", "machine": "home-pc", "at": "2026-11-24T13:30:00Z", "messages": ["1"]}' \
    '{"slot": "2026-11-24T22:00:00Z", "state": "posting", "machine": "home-pc", "at": "2026-11-24T22:00:30Z"}' 'not json' \
    >"$TEAM_HOME/assistant/digests.jsonl"
  run_bin -0 team-digest draft
  assert_equal "$(sed -n '/^\*\*Merged/,/^$/p' <<<"$output")" "**Merged**
$(for i in $(seq 39 46); do echo "- T$i Task $i: <https://github.com/owner/proj/pull/$i>"; done)"
}

@test "draft's Usage and warnings lists the open digest notices, the day's janitor alerts and the period's level changes" {
  draft_views
  local state=$HOME/.local/state/agent-team
  mkdir -p "$state/janitor"
  # The digest sources' notices, as team notice list --digest --json gives them, oldest first.
  jq -n '{notices: [
      {id: "notice/quota/seven_day/70/2026-11-30T01:00:00Z", source: "quota", key: "seven_day/70/2026-11-30T01:00:00Z",
        state: "open", text: "Claude usage: the week is at 71%, past 70%; it resets Mon 09:00.", opened: "2026-11-24T18:00:00Z", digest: true},
      {id: "notice/tmp", source: "tmp", key: "tmp", state: "open",
        text: "/tmp on home-pc is 52% full (8.3 GiB of 16.0 GiB), past 50%.", opened: "2026-11-24T20:00:00Z", digest: true}]}' \
    >"$STUB_FIXTURES/team-notices.json"
  # The day's janitor report, by this machine's date at now, and an older day's, which is not read.
  printf '%s\n' "# Docker on home-pc, $(date -d "@$TEAM_DIGEST_NOW" +%F)" "" "## Alerts" "" \
    "- disk: 40.0 GB free of 1.0 TB (3.9%) on the file system of /var/lib/docker, under 15% or 50 GB" \
    "- oom: 1 container killed for memory in the last 24 hours: shop-2-backend-1 at 03:10" "" "## Disk" "" "- not an alert" \
    >"$state/janitor/$(date -d "@$TEAM_DIGEST_NOW" +%F).md"
  printf '%s\n' "## Alerts" "" "- disk: an old alert" >"$state/janitor/2026-11-01.md"
  # Level changes: one before the period, then in it Daniel's word, auto's drop and auto's rise.
  printf '%s\n' '{"ts":"2026-11-23T10:00:00Z","mode":"manual","level":"full","by":"Daniel","machine":"home-pc"}' \
    '{"ts":"2026-11-24T09:00:00Z","mode":"auto","level":"full","by":"Daniel","machine":"home-pc"}' \
    '{"ts":"2026-11-24T13:00:00Z","mode":"auto","level":"minor","by":"auto","machine":"home-pc","reason":"other programs use 16.0 GiB of 32.0 GiB"}' \
    '{"ts":"2026-11-24T21:10:00Z","mode":"auto","level":"full","by":"auto","machine":"home-pc","reason":"other programs use 8.0 GiB of 32.0 GiB"}' \
    >"$TEAM_HOME/level.jsonl"
  run_bin -0 --separate-stderr team-digest draft
  assert_equal "$stderr" ""
  assert_equal "$(sed -n '/^\*\*Usage and warnings\*\*$/,/^$/p' <<<"$output")" "**Usage and warnings**
- Week: 38% left, resets Mon 09:00
- Claude usage: the week is at 71%, past 70%; it resets Mon 09:00.
- /tmp on home-pc is 52% full (8.3 GiB of 16.0 GiB), past 50%.
- Docker: disk: 40.0 GB free of 1.0 TB (3.9%) on the file system of /var/lib/docker, under 15% or 50 GB
- Docker: oom: 1 container killed for memory in the last 24 hours: shop-2-backend-1 at 03:10
- Resources: Daniel set the team to auto full at Tue 17:00
- Resources: auto lowered the team to minor at Tue 21:00: other programs use 16.0 GiB of 32.0 GiB
- Resources: auto raised the team to full at Wed 05:10: other programs use 8.0 GiB of 32.0 GiB"
  # Notices teamd cannot list are their unread line, and the rest still shows.
  echo 'not json' >"$STUB_FIXTURES/team-notices.json"
  run_bin -0 --separate-stderr team-digest draft
  assert_equal "$stderr" ""
  assert_equal "$(sed -n '/^\*\*Usage and warnings\*\*$/,/^$/p' <<<"$output" | sed -n 2,4p)" "- Week: 38% left, resets Mon 09:00
-# Usage and warnings unread: team notice list printed no notices
- Docker: disk: 40.0 GB free of 1.0 TB (3.9%) on the file system of /var/lib/docker, under 15% or 50 GB"
}

@test "a source that fails is its section's unread line, and the draft still prints" {
  draft_views
  opened 2026-11-24T13:00:00Z T20 "Cache design" topic
  event 2026-11-24T13:01:00Z T20 interview-thread '{conversation: "2020"}'
  event 2026-11-24T13:02:00Z team proposal-proposed '{proposal: "top"}'
  stub_script team <<'SH'
if [[ $1 == queue ]]; then
  echo "team queue: cannot read the queue" >&2
elif [[ $1 == uptime ]]; then
  echo "something first" >&2
  echo "the production checks cannot be read: bin/team project failed" >&2
elif [[ $1 == notice ]]; then
  echo "team notice list: teamd does not answer" >&2
else
  echo "team inbox: a planner session edits nothing in Discord" >&2
fi
exit 1
SH
  stub_script team-sweep <<<'echo "team-sweep: cannot read the live session list" >&2; exit 1'
  stub_reply team-quota 'not json'
  stub_reply claude 'not json' 1
  run_bin -0 --separate-stderr team-digest draft
  assert_equal "$stderr" ""
  assert_equal "$output" "**Digest: overnight progress**, Wed 2026-11-25 06:00 Asia/Taipei

-# Waiting on you unread: a planner session edits nothing in Discord

**Opened and queued**
- T20 Cache design (topic)
-# Opened and queued unread: cannot read the queue

**Stuck**
-# Stuck unread: cannot read the live session list

-# Production unread: the production checks cannot be read: bin/team project failed

**Usage and warnings**
-# Usage and warnings unread: team-quota status printed no team-quota/1 object
-# Usage and warnings unread: teamd does not answer

**Topics**
- T20 Cache design <#2020>: session unknown, last message unknown"
}

@test "draft writes nothing and posts nothing: Discord gets GETs alone, and the team home and HOME are as they were" {
  draft_views
  opened 2026-11-24T13:00:00Z T20 "Cache design" topic
  event 2026-11-24T13:01:00Z T20 interview-thread '{conversation: "2020"}'
  thread_last 2020 600
  local before
  before=$(home_files)
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "- T20 Cache design <#2020>: session none, last message 10 min ago"
  assert_equal "$(home_files)" "$before"
  # One call, a GET: no -X, no body.
  assert_equal "$(stub_calls curl | jq -c 'map(select(IN("-X", "-d", "--data-binary", "--data")))')" '[]'
  assert_equal "$(stub_calls curl | wc -l)" 1
}

@test "draft --slot reads as that time of today's post, a late draft says when it was due, and with no schedule it is off" {
  draft_views
  run_bin -0 team-digest draft --slot 18:00
  assert_equal "${lines[0]}" "**Digest: before the night**, Wed 2026-11-25 18:00 Asia/Taipei"
  # 2026-11-24T22:20:00Z, 06:20 in Taipei: 20 minutes past the slot.
  TEAM_DIGEST_NOW=1795558800 run_bin -0 team-digest draft
  assert_equal "${lines[0]}" "**Digest: overnight progress**, Wed 2026-11-25 06:20 Asia/Taipei (late: due 06:00)"
  # 2026-11-24T22:15:00Z, 15 minutes past, is on time.
  TEAM_DIGEST_NOW=1795558500 run_bin -0 team-digest draft
  assert_equal "${lines[0]}" "**Digest: overnight progress**, Wed 2026-11-25 06:00 Asia/Taipei"
  # Before the day's first slot it is the night before's.
  TEAM_DIGEST_NOW=1795557000 run_bin -0 team-digest draft
  assert_equal "${lines[0]}" "**Digest: before the night**, Wed 2026-11-25 05:50 Asia/Taipei (late: due 18:00)"
  run_bin -1 team-digest draft --slot 07:00
  assert_equal "$output" "team-digest: --slot 07:00 is no time of the schedule (06:00, 12:00, 18:00)"
  local args
  for args in "--slot" "--slot 7:00" "--slot 24:00" "--later"; do
    # shellcheck disable=SC2086 # each word an argument
    run_bin -2 team-digest draft $args
  done
  rm "$schedule"
  local asked
  asked=$(stub_calls team | wc -l)
  run_bin -0 team-digest draft
  assert_equal "$output" "the digest is off: no $TEAM_HOME/assistant/digest.json"
  assert_equal "$(stub_calls team | wc -l)" "$asked"
}

# The run's views: draft_views' stubbed sources, but team is the real one, through
# tests/helpers/team-for-tests, posting through the test's door to the stub Discord (discord_stub),
# its message ids 1569000000000000001 and on, #coordinator's guild kept; this machine is home-pc;
# and Discord answers team-digest's own curl calls, GET users/@me with the stub Discord's bot user
# and GET channels/<#assistant>/messages?limit=50 with every message the stub Discord holds in
# #assistant, newest first, then the messages of $STUB_FIXTURES/history-extra.json (one JSON object
# a line), and with a 500 once $STUB_FIXTURES/history-refused exists.
run_views() {
  draft_views
  rm "$CODE_CHECKOUT/bin/team"
  # team uptime answers from production.json, as draft_views' stub does; the rest is the real team.
  printf '#!/usr/bin/env bash\nif [[ $1 == uptime ]]; then cat "$STUB_FIXTURES/production.json"; exit 0; fi\nexec "$TEAM_CLI" "$@"\n' \
    >"$CODE_CHECKOUT/bin/team"
  chmod +x "$CODE_CHECKOUT/bin/team"
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  discord_stub 1569000000000000001
  stub_script curl <<'SH'
case ${*: -1} in
  https://discord.com/api/v10/users/@me)
    echo '{"id": "1561000000000000002", "bot": true}'
    exit 0
    ;;
  "https://discord.com/api/v10/channels/1570965039278596199/messages?limit=50")
    if [[ -f $STUB_FIXTURES/history-refused ]]; then
      echo "curl: (22) The requested URL returned error: 500" >&2
      exit 22
    fi
    for history_file in "$DISCORD_STUB_DIR"/message-1570965039278596199-*.json; do
      [[ -f $history_file ]] || continue
      jq -c '{id, content, author}' "$history_file"
    done | jq -s 'sort_by([(.id | length), .id]) | reverse' >"$STUB_FIXTURES/history.json"
    { [[ ! -f $STUB_FIXTURES/history-extra.json ]] || cat "$STUB_FIXTURES/history-extra.json"; } | jq -s --slurpfile bot "$STUB_FIXTURES/history.json" '$bot[0] + .'
    exit 0
    ;;
esac
echo "curl: (22) The requested URL returned error: 404" >&2
exit 22
SH
  inbox_guild_kept
}

ASSISTANT=1570965039278596199
# Wednesday 2026-11-25 in Taipei: 05:59, 06:00 (2026-11-24T22:00:00Z), 07:00, 08:59 and 09:01.
AT_0559=1795557540 AT_0600=1795557600 AT_0700=1795561200 AT_0859=1795568340 AT_0901=1795568460
HEAD_0600="**Digest: overnight progress**, Wed 2026-11-25 06:00 Asia/Taipei"

# A posted line of the slot at the UTC instant <slot>, as a run on home-pc writes it: posted_slot
# <slot>
posted_slot() {
  jq -nc --arg slot "$1" '{slot: $slot, state: "posted", machine: "home-pc", at: $slot, messages: ["1568000000000000001"], late: false}' \
    >>"$TEAM_HOME/assistant/digests.jsonl"
}

# Tuesday's three slots in Taipei, each posted.
tuesday_posted() {
  posted_slot 2026-11-23T22:00:00Z
  posted_slot 2026-11-24T04:00:00Z
  posted_slot 2026-11-24T10:00:00Z
}

# The lines of assistant/digests.jsonl after Tuesday's three, compact: new_digests
new_digests() {
  tail -n +4 "$TEAM_HOME/assistant/digests.jsonl" | jq -c .
}

# The stub Discord's calls that post or change a message, one "<method> <path>" per line.
post_calls() {
  [[ ! -e $DISCORD_STUB_DIR/calls.jsonl ]] ||
    jq -r 'select(.method != "GET") | "\(.method) \(.path)"' "$DISCORD_STUB_DIR/calls.jsonl"
}

# The stub Discord answers the next post in #assistant with <answer>, its {status, body,
# retry_after?}, after letting the <after> posts before it through (none when not given):
# post_answers <answer> [<after>]
post_answers() {
  jq -c --argjson after "${2:-0}" '. + {after: $after}' <<<"$1" \
    >"$DISCORD_STUB_DIR/answer-POST-channels_${ASSISTANT}_messages.json"
}

# The place of the latest inbox-posted of the ledger read from stdin.
posted_place() {
  jq -r 'select(.event == "inbox-posted") | .place' | tail -n 1
}

# The content of the stub Discord's message numbered <n> (1569...<n>): message <n>
message() {
  jq -r .content "$DISCORD_STUB_DIR"/message-*-"$((1569000000000000000 + $1))".json
}

@test "run posts the due slot's digest in #assistant at 06:00, as draft shows it, and nothing at 05:59 or after its posted" {
  run_views
  tuesday_posted
  TEAM_DIGEST_NOW=$AT_0559 run_bin -0 --separate-stderr team-digest run
  assert_equal "$output$stderr" ""
  assert_equal "$(new_digests)" ""
  assert_equal "$(post_calls)" ""

  TEAM_DIGEST_NOW=$AT_0600 run_bin -0 team-digest draft
  local drafted=$output
  TEAM_DIGEST_NOW=$AT_0600 run_bin -0 --separate-stderr team-digest run
  assert_equal "$stderr" ""
  assert_equal "$output" "posted the overnight progress digest due 2026-11-25 06:00 Asia/Taipei: https://discord.com/channels/$INBOX_GUILD/$ASSISTANT/1569000000000000001"
  assert_equal "$(post_calls)" "POST channels/$ASSISTANT/messages"
  assert_equal "$(message 1)" "$drafted"
  assert_equal "$(message 1 | head -n 1)" "$HEAD_0600"
  assert_equal "$(new_digests)" "{\"slot\":\"2026-11-24T22:00:00Z\",\"state\":\"posting\",\"machine\":\"home-pc\",\"at\":\"2026-11-24T22:00:00Z\",\"head\":\"$HEAD_0600\",\"late\":false}
{\"slot\":\"2026-11-24T22:00:00Z\",\"state\":\"posted\",\"machine\":\"home-pc\",\"at\":\"2026-11-24T22:00:00Z\",\"messages\":[\"1569000000000000001\"],\"late\":false}"
  # teamd recorded the post, so the numbers it showed hold.
  assert_equal "$(posted_place <"$TEAM_HOME/ledger.jsonl")" assistant

  TEAM_DIGEST_NOW=$((AT_0600 + 300)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$output$stderr" ""
  assert_equal "$(post_calls)" "POST channels/$ASSISTANT/messages"
  assert_equal "$(new_digests | wc -l)" 2
}

@test "run posts late within 3 hours, saying so in its head, and past them skips the slot and logs it" {
  run_views
  tuesday_posted
  TEAM_DIGEST_NOW=$AT_0859 run_bin -0 --separate-stderr team-digest run
  assert_equal "$output" "posted the overnight progress digest due 2026-11-25 06:00 Asia/Taipei, late: https://discord.com/channels/$INBOX_GUILD/$ASSISTANT/1569000000000000001"
  assert_equal "$(message 1 | head -n 1)" "**Digest: overnight progress**, Wed 2026-11-25 08:59 Asia/Taipei (late: due 06:00)"
  assert_equal "$(new_digests | jq -c '[.state, .late]' | paste -sd ' ')" '["posting",true] ["posted",true]'

  # Had no run come by then, 09:01 is too late: the slot is skipped, and the line says so.
  head -n 3 "$TEAM_HOME/assistant/digests.jsonl" >"$BATS_TEST_TMPDIR/tuesday"
  cp "$BATS_TEST_TMPDIR/tuesday" "$TEAM_HOME/assistant/digests.jsonl"
  TEAM_DIGEST_NOW=$AT_0901 run_bin -0 --separate-stderr team-digest run
  assert_equal "$stderr" ""
  assert_equal "$output" "skipped the overnight progress digest due 2026-11-25 06:00 Asia/Taipei: missed by over 3 h"
  assert_equal "$(new_digests)" '{"slot":"2026-11-24T22:00:00Z","skipped":"missed by over 3 h"}'
  assert_equal "$(post_calls | wc -l)" 1
  TEAM_DIGEST_NOW=$AT_0901 run_bin -0 --separate-stderr team-digest run
  assert_equal "$output$stderr" ""
}

@test "after a night off run posts one digest, late, never three, skipping the slots missed by over 3 hours" {
  run_views
  posted_slot 2026-11-23T22:00:00Z
  TEAM_DIGEST_NOW=$AT_0700 run_bin -0 --separate-stderr team-digest run
  assert_equal "$stderr" ""
  assert_equal "$output" "skipped the check-in digest due 2026-11-24 12:00 Asia/Taipei: missed by over 3 h
skipped the before the night digest due 2026-11-24 18:00 Asia/Taipei: missed by over 3 h
posted the overnight progress digest due 2026-11-25 06:00 Asia/Taipei, late: https://discord.com/channels/$INBOX_GUILD/$ASSISTANT/1569000000000000001"
  assert_equal "$(post_calls)" "POST channels/$ASSISTANT/messages"
  assert_equal "$(tail -n +2 "$TEAM_HOME/assistant/digests.jsonl" | jq -c '[.slot, .state // .skipped]' | paste -sd ' ')" \
    '["2026-11-24T04:00:00Z","missed by over 3 h"] ["2026-11-24T10:00:00Z","missed by over 3 h"] ["2026-11-24T22:00:00Z","posting"] ["2026-11-24T22:00:00Z","posted"]'
}

@test "a posting left by a run that stopped mid-post is posted once: found on Discord it is recorded, else posted" {
  run_views
  tuesday_posted
  TEAM_DIGEST_NOW=$AT_0600 run_bin -0 team-digest run
  # The run stopped after the post, before its posted line.
  sed -i '$d' "$TEAM_HOME/assistant/digests.jsonl"
  TEAM_DIGEST_NOW=$((AT_0600 + 300)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$stderr" ""
  assert_equal "$output" "found the overnight progress digest due 2026-11-25 06:00 Asia/Taipei on Discord, posted by a run that stopped before it recorded it: message 1569000000000000001 in #assistant"
  assert_equal "$(post_calls)" "POST channels/$ASSISTANT/messages"
  assert_equal "$(new_digests | tail -n 1)" '{"slot":"2026-11-24T22:00:00Z","state":"posted","machine":"home-pc","at":"2026-11-24T22:05:00Z","messages":["1569000000000000001"],"late":false}'
  assert_equal "$(stub_calls curl | jq -r '.[-1]' | grep -c '^https://discord.com/api/v10/users/@me$')" 1

  # The run stopped before the post went: Discord has no message of the bot's with the head, only
  # one of Daniel's that quotes it, so the digest is posted.
  head -n 4 "$TEAM_HOME/assistant/digests.jsonl" >"$BATS_TEST_TMPDIR/posting"
  cp "$BATS_TEST_TMPDIR/posting" "$TEAM_HOME/assistant/digests.jsonl"
  rm "$DISCORD_STUB_DIR/message-$ASSISTANT-1569000000000000001.json"
  jq -nc --arg head "$HEAD_0600" '{id: "1569000000000000005", content: "\($head)\nwhat about 2?", author: {id: "1550000000000000001"}}' \
    >"$STUB_FIXTURES/history-extra.json"
  TEAM_DIGEST_NOW=$((AT_0600 + 600)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$output" "posted the overnight progress digest due 2026-11-25 06:00 Asia/Taipei: https://discord.com/channels/$INBOX_GUILD/$ASSISTANT/1569000000000000002"
  assert_equal "$(new_digests | jq -c '[.state, .messages]' | paste -sd ' ')" '["posting",null] ["posting",null] ["posted",["1569000000000000002"]]'

  # A digest of two messages whose second Discord refused: the first went, so the next run finds
  # it and records the slot as posted with its id.
  head -n 3 "$TEAM_HOME/assistant/digests.jsonl" >"$BATS_TEST_TMPDIR/tuesday"
  cp "$BATS_TEST_TMPDIR/tuesday" "$TEAM_HOME/assistant/digests.jsonl"
  rm "$STUB_FIXTURES/history-extra.json"
  stub_reply team-sweep "$(jq -nc '[range(10) | {task: "T\(. + 50)", kind: "silent", text: ("T\(. + 50) silent " + "x" * 280)}]')"
  post_answers '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}' 1
  TEAM_DIGEST_NOW=$((AT_0600 + 900)) run_bin -1 --separate-stderr team-digest run
  assert_equal "$stderr" "team-digest: the overnight progress digest due 2026-11-25 06:00 Asia/Taipei is not posted: door-discord could not do the post of the digest's message 2 of 2: Discord refused POST channels/$ASSISTANT/messages (403 Forbidden): Missing Access; message 2 of 2 was not posted, and the 1 before it went: 1569000000000000003"
  assert_equal "$(message 3 | head -n 1)" "$HEAD_0600"
  TEAM_DIGEST_NOW=$((AT_0600 + 1200)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$stderr" ""
  assert_equal "$output" "found the overnight progress digest due 2026-11-25 06:00 Asia/Taipei on Discord, posted by a run that stopped before it recorded it: message 1569000000000000003 in #assistant"
  assert_equal "$(new_digests | jq -c '[.state, .messages]' | paste -sd ' ')" '["posting",null] ["posted",["1569000000000000003"]]'
  assert_equal "$(post_calls | grep -c '^POST ')" 4
}

@test "run pushes its posting and posted lines at once, so a holder that steals the lease after a crash posts no digest again" {
  run_views
  tuesday_posted
  local origin
  origin=$(make_team_home)
  TEAM_DIGEST_NOW=$AT_0600 run_bin -0 --separate-stderr team-digest run
  assert_equal "$stderr" ""
  assert_equal "$(git -C "${origin:?}" log -2 --format=%s dev | paste -sd '|')" \
    "chore: digest 2026-11-24T22:00:00Z posted|chore: ledger team effect-settled inbox-posted"
  assert_equal "$(git -C "${origin:?}" log -3 --format=%s dev | tail -n 1)" "chore: digest 2026-11-24T22:00:00Z posting"
  assert_equal "$(git -C "${origin:?}" show dev:assistant/digests.jsonl)" "$(cat "$TEAM_HOME/assistant/digests.jsonl")"
  # The holder posts the list in #coordinator and dies before a checkpoint: a holder that steals
  # the lease has origin's records, whose ledger holds #coordinator's post.
  run_bin -0 team inbox --post
  assert_equal "$(git -C "${origin:?}" show dev:ledger.jsonl | posted_place)" coordinator
  git -C "${origin:?}" show dev:assistant/digests.jsonl >"$TEAM_HOME/assistant/digests.jsonl"
  TEAM_DIGEST_NOW=$((AT_0600 + 600)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$output$stderr" ""
  assert_equal "$(post_calls | grep -c "^POST channels/$ASSISTANT/")" 1

  # A run that stopped after its posting line went to origin: the next holder looks on Discord,
  # whose #assistant holds the digest, and not #coordinator's list.
  git -C "${origin:?}" show dev:assistant/digests.jsonl | head -n 4 >"$TEAM_HOME/assistant/digests.jsonl"
  assert_equal "$(new_digests | jq -r .state)" posting
  TEAM_DIGEST_NOW=$((AT_0600 + 600)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$output" "found the overnight progress digest due 2026-11-25 06:00 Asia/Taipei on Discord, posted by a run that stopped before it recorded it: message 1569000000000000001 in #assistant"
  assert_equal "$(git -C "${origin:?}" show dev:assistant/digests.jsonl | tail -n 1 | jq -r .state)" posted

  # Held offline, it does not try; with origin unreachable, the push fails; either way the digest
  # posts, its lines recorded here for the next checkpoint to push.
  head -n 3 "$TEAM_HOME/assistant/digests.jsonl" >"$BATS_TEST_TMPDIR/tuesday"
  cp "$BATS_TEST_TMPDIR/tuesday" "$TEAM_HOME/assistant/digests.jsonl"
  rm "$DISCORD_STUB_DIR/message-$ASSISTANT-1569000000000000001.json"
  echo '{"since": "2026-11-10T10:00:00Z"}' >"$HOME/.local/state/agent-team/offline"
  TEAM_DIGEST_NOW=$((AT_0600 + 900)) run_bin -0 --separate-stderr team-digest run
  assert_contains "$output" "posted the overnight progress digest due 2026-11-25 06:00 Asia/Taipei: "
  assert_contains "$stderr" "team-digest: the 2026-11-24T22:00:00Z posting line is not on origin yet (GitHub is unreachable since "
  assert_contains "$stderr" "team-digest: the 2026-11-24T22:00:00Z posted line is not on origin yet (GitHub is unreachable since "
  assert_equal "$(new_digests | jq -r .state | paste -sd ' ')" "posting posted"
  rm "$HOME/.local/state/agent-team/offline"
  cp "$BATS_TEST_TMPDIR/tuesday" "$TEAM_HOME/assistant/digests.jsonl"
  rm "$DISCORD_STUB_DIR"/message-"$ASSISTANT"-*.json
  git -C "${TEAM_HOME:?}" remote set-url origin "$BATS_TEST_TMPDIR/nowhere.git"
  TEAM_DIGEST_NOW=$((AT_0600 + 1200)) run_bin -0 --separate-stderr team-digest run
  assert_contains "$output" "posted the overnight progress digest due 2026-11-25 06:00 Asia/Taipei, late: "
  assert_contains "$stderr" "team-digest: the 2026-11-24T22:00:00Z posting line is not on origin yet ("
  assert_contains "$stderr" "); the next checkpoint pushes it"
  assert_equal "$(new_digests | jq -r .state | paste -sd ' ')" "posting posted"

  # A post Discord refuses, its posting line unpushed: the refusal is the first stderr line, the
  # one the heartbeat logs as the step's failure, and the push's line follows it.
  cp "$BATS_TEST_TMPDIR/tuesday" "$TEAM_HOME/assistant/digests.jsonl"
  post_answers '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}'
  TEAM_DIGEST_NOW=$((AT_0600 + 1500)) run_bin -1 --separate-stderr team-digest run
  assert_equal "${stderr_lines[0]}" "team-digest: the overnight progress digest due 2026-11-25 06:00 Asia/Taipei is not posted: door-discord could not do the post of the digest: Discord refused POST channels/$ASSISTANT/messages (403 Forbidden): Missing Access; nothing was posted"
  assert_contains "${stderr_lines[1]}" "team-digest: the 2026-11-24T22:00:00Z posting line is not on origin yet ("
  assert_equal "${#stderr_lines[@]}" 2
  assert_equal "$(new_digests | jq -r .state)" posting
}

@test "a fenced machine posts no digest, writes no line and pushes nothing" {
  run_views
  tuesday_posted
  local origin tip
  origin=$(make_team_home)
  tip=$(git -C "${origin:?}" rev-parse dev)
  echo '{"since": "2026-11-24T21:00:00Z", "holder": "other", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  TEAM_DIGEST_NOW=$AT_0600 run_bin -1 --separate-stderr team-digest run
  assert_equal "$output" ""
  assert_equal "$stderr" "team-digest: home-pc is fenced since 2026-11-24T21:00:00Z (holder seen other, epoch 2): a fenced machine posts no digest; the holder's heartbeat posts it"
  assert_equal "$(git -C "${origin:?}" rev-parse dev)" "$tip"
  assert_equal "$(new_digests)" ""
  assert_equal "$(post_calls)" ""
}

@test "a post Discord refuses exits 1, or 75 on a 429, leaving the posting for the next run; so does an unreadable #assistant" {
  run_views
  tuesday_posted
  post_answers '{"status": 429, "body": {"message": "You are being rate limited.", "retry_after": 3600}, "retry_after": 3600}'
  TEAM_DIGEST_NOW=$AT_0600 run_bin -75 --separate-stderr team-digest run
  assert_equal "$output" ""
  assert_equal "$stderr" "team-digest: the overnight progress digest due 2026-11-25 06:00 Asia/Taipei is not posted: door-discord could not do the post of the digest: Discord is rate-limiting the bot (429) on POST channels/$ASSISTANT/messages: try again in 3600 s, past the job's deadline; nothing was posted"
  assert_equal "$(new_digests | jq -r .state)" posting

  post_answers '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}'
  TEAM_DIGEST_NOW=$((AT_0600 + 300)) run_bin -1 --separate-stderr team-digest run
  assert_equal "$stderr" "team-digest: the overnight progress digest due 2026-11-25 06:00 Asia/Taipei is not posted: door-discord could not do the post of the digest: Discord refused POST channels/$ASSISTANT/messages (403 Forbidden): Missing Access; nothing was posted"
  assert_equal "$(new_digests | jq -r .state | paste -sd ' ')" "posting posting"

  # With #assistant unreadable, a posting is never posted again blind.
  touch "$STUB_FIXTURES/history-refused"
  TEAM_DIGEST_NOW=$((AT_0600 + 600)) run_bin -1 --separate-stderr team-digest run
  assert_equal "$stderr" "team-digest: cannot read #assistant's latest messages to see whether the overnight progress digest due 2026-11-25 06:00 Asia/Taipei went: curl: (22) The requested URL returned error: 500"
  assert_equal "$(post_calls | grep -c '^POST ')" 2
  assert_equal "$(new_digests | jq -r .state | paste -sd ' ')" "posting posting"

  rm "$STUB_FIXTURES/history-refused"
  TEAM_DIGEST_NOW=$((AT_0600 + 900)) run_bin -0 team-digest run
  assert_equal "$(new_digests | jq -r .state | paste -sd ' ')" "posting posting posting posted"
}

@test "a digest holding one of the owner's details is refused by team inbox's content scan and posts nothing" {
  run_views
  tuesday_posted
  jq -n '{schema: "team-owner-details/1", details: [{id: "name", kind: "text", value: "Zed Quill"}]}' \
    >"$HOME/.config/agent-team/owner-details.json"
  production_reply "Production: Zed Quill paused 1 check, last checked 05:55"
  TEAM_DIGEST_NOW=$AT_0600 run_bin -1 --separate-stderr team-digest run
  assert_equal "$output" ""
  assert_equal "$stderr" "team-digest: the overnight progress digest due 2026-11-25 06:00 Asia/Taipei is not posted: content-scan checks: arguments, input, secrets, owner; refused at owner:name."
  assert_equal "$(post_calls | grep -c '^POST ')" 0
  assert_equal "$(new_digests | jq -r .state)" posting
}

@test "a zone change between two runs never posts a slot twice" {
  run_views
  tuesday_posted
  TEAM_DIGEST_NOW=$AT_0600 run_bin -0 team-digest run
  # Shanghai's wall times are Taipei's instants: every slot is posted already.
  write_schedule Asia/Shanghai '"06:00", "12:00", "18:00"'
  TEAM_DIGEST_NOW=$((AT_0600 + 300)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$output$stderr" ""
  # Tokyo's 06:00 came an hour before the digest posted at Taipei's: that post covers it.
  write_schedule Asia/Tokyo '"06:00", "12:00", "18:00"'
  TEAM_DIGEST_NOW=$((AT_0600 + 300)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$stderr" ""
  assert_equal "$output" "skipped the check-in digest due 2026-11-24 12:00 Asia/Tokyo: missed by over 3 h
skipped the before the night digest due 2026-11-24 18:00 Asia/Tokyo: missed by over 3 h
skipped the overnight progress digest due 2026-11-25 06:00 Asia/Tokyo: covered by the digest posted 2026-11-24T22:00:00Z"
  assert_equal "$(post_calls | grep -c '^POST ')" 1
}

@test "run refuses a worker and the assistant, and a run finding the lock held exits 0 silently" {
  run_views
  tuesday_posted
  export TEAM_DIGEST_NOW=$AT_0600
  worker_refused team-digest "posts no digest" run
  AGENT_TEAM_ROLE=assistant run_bin -1 --separate-stderr team-digest run
  assert_equal "$stderr" "team-digest: an assistant session posts no digest: that is the coordinator's; send it your message"
  local lock
  exec {lock}>>"$HOME/.local/state/agent-team/digest.lock"
  flock "$lock"
  run_bin -0 --separate-stderr team-digest run
  exec {lock}>&-
  assert_equal "$output$stderr" ""
  assert_equal "$(new_digests)" ""
  assert_equal "$(post_calls)" ""
}

@test "run with no schedule does nothing, and a bad one fails once an hour, naming why" {
  run_views
  rm "$schedule"
  TEAM_DIGEST_NOW=$AT_0600 run_bin -0 --separate-stderr team-digest run
  assert_equal "$output$stderr" ""
  [[ ! -e $TEAM_HOME/assistant/digests.jsonl ]]
  write_schedule Asia/Taipei '"6:00"'
  TEAM_DIGEST_NOW=$AT_0600 run_bin -1 --separate-stderr team-digest run
  assert_equal "$stderr" 'team-digest: assistant/digest.json: times: "6:00" is no time: a time is HH:MM from 00:00 to 23:59'
  TEAM_DIGEST_NOW=$((AT_0600 + 3599)) run_bin -0 --separate-stderr team-digest run
  assert_equal "$output$stderr" ""
  TEAM_DIGEST_NOW=$((AT_0600 + 3600)) run_bin -1 --separate-stderr team-digest run
  assert_equal "$stderr" 'team-digest: assistant/digest.json: times: "6:00" is no time: a time is HH:MM from 00:00 to 23:59'
  # Mended, then broken again, it says so at once.
  write_schedule Asia/Taipei '"06:00"'
  TEAM_DIGEST_NOW=$((AT_0600 + 3660)) run_bin -0 team-digest run
  write_schedule Asia/Taipei '"6:00"'
  TEAM_DIGEST_NOW=$((AT_0600 + 3720)) run_bin -1 team-digest run
  # Only the mended schedule's run posted.
  assert_equal "$(post_calls | grep -c '^POST ')" 1
}

# A ruling event: ruling <ts> <task> <level> <what> [<why> [<cost>]]
ruling() {
  event "$1" "$2" ruling "{on: \"other\", level: \"$3\", what: \"$4\", why: \"${5:-y}\", cost: \"${6:-c}\"}"
}

# The Rulings section of the draft text <draft>, from its heading to its blank line: rulings_section
# <draft>
rulings_section() {
  sed -n '/^\*\*Rulings/,/^$/p' <<<"$1" | sed '${/^$/d}'
}

@test "draft's Rulings follows Merged: the listed ruling and the trivial count, of a task with no merge in the period" {
  draft_views
  opened 2026-11-20T10:00:00Z T7 Seven
  event 2026-11-24T10:00:00Z T7 merged '{pr: 7, merge: "m7", head: "h7", by: "default", url: "https://github.com/owner/proj/pull/7"}'
  opened 2026-11-20T10:00:00Z T8 Eight
  ruling 2026-11-24T11:00:00Z T8 minor "take the shorter name" "it reads better" "a rename"
  ruling 2026-11-24T11:05:00Z T8 trivial "pick a comment word"
  run_bin -0 team-digest draft
  assert_equal "$(rulings_section "$output")" "**Rulings**
- T8 Eight: minor: take the shorter name; why: it reads better; if wrong: a rename
-# 1 trivial, not listed"
  assert_equal "$(grep -n '^\*\*' <<<"$output" | sed -n 's/^[0-9]*://p' | sed -n 3,4p | paste -sd ' ')" "**Merged** **Rulings**"
}

@test "draft's Rulings lists major before minor, each oldest first, caps at 10 with the count of the rest, and drops a ruling before the period" {
  draft_views
  local i
  opened 2026-11-20T10:00:00Z T8 Eight
  ruling 2026-11-23T20:00:00Z T8 major "before the period"
  ruling 2026-11-24T01:00:00Z T8 minor "m1"
  ruling 2026-11-24T02:00:00Z T8 minor "m2"
  ruling 2026-11-24T03:00:00Z T8 major "M1"
  run_bin -0 team-digest draft
  assert_equal "$(rulings_section "$output" | sed -n 2,4p | cut -d';' -f1 | paste -sd '|')" "- T8 Eight: major: M1|- T8 Eight: minor: m1|- T8 Eight: minor: m2"
  assert_equal "$(rulings_section "$output" | wc -l)" 4
  for i in 3 4 5 6 7 8 9 10; do ruling "$(printf '2026-11-24T%02d:30:00Z' $((i + 1)))" T8 minor "m$i"; done
  run_bin -0 team-digest draft
  # Eleven listed (one major, ten minor): the major and nine minor, then the rest counted.
  assert_equal "$(rulings_section "$output" | sed -n 2p | cut -d';' -f1)" "- T8 Eight: major: M1"
  assert_equal "$(rulings_section "$output" | sed -n 3p | cut -d';' -f1)" "- T8 Eight: minor: m1"
  assert_equal "$(rulings_section "$output" | tail -n 2 | head -n 1 | cut -d';' -f1)" "- T8 Eight: minor: m9"
  assert_equal "$(rulings_section "$output" | tail -n 1)" "- and 1 more"
  assert_equal "$(rulings_section "$output" | wc -l)" 12
}

@test "draft's Rulings shows the trivial count alone when all are trivial, and no section when the period has none" {
  draft_views
  opened 2026-11-20T10:00:00Z T8 Eight
  run_bin -0 team-digest draft
  [[ $output != *Rulings* ]]
  ruling 2026-11-23T20:00:00Z T8 major "before the period"
  run_bin -0 team-digest draft
  [[ $output != *Rulings* ]]
  ruling 2026-11-24T01:00:00Z T8 trivial "t1"
  ruling 2026-11-24T02:00:00Z T8 trivial "t2"
  run_bin -0 team-digest draft
  assert_equal "$(rulings_section "$output")" "**Rulings**
-# 2 trivial, not listed"
}

@test "ten rulings of 150 characters each, on a task whose title is over 80, give ruling lines under 2000 characters" {
  draft_views
  local i part line
  part=$(printf 'x%.0s' $(seq 150))
  opened 2026-11-20T10:00:00Z T8 "$(printf 'long %.0s' $(seq 30))"
  for i in $(seq 0 9); do ruling "2026-11-24T0$i:00:00Z" T8 major "$part" "$part" "$part"; done
  run_bin -0 team-digest draft
  assert_equal "$(rulings_section "$output" | wc -l)" 11
  local lines_of_section
  mapfile -t lines_of_section < <(rulings_section "$output" | tail -n +2)
  assert_equal "${#lines_of_section[@]}" 10
  for line in "${lines_of_section[@]}"; do
    ((${#line} < 2000))
    [[ $line == "- T8 long long"* ]]
  done
}

@test "run's post carries the Rulings section" {
  run_views
  tuesday_posted
  opened 2026-11-20T10:00:00Z T8 Eight
  ruling 2026-11-24T21:00:00Z T8 major "ship it now" "the deadline" "a day lost"
  TEAM_DIGEST_NOW=$AT_0600 run_bin -0 team-digest run
  assert_contains "$(message 1)" "**Rulings**
- T8 Eight: major: ship it now; why: the deadline; if wrong: a day lost"
}

# A refusal as an allowed-way report logs it: refused <ts> <task> <why> [<what>]
refused() {
  event "$1" "$2" denied "$(jq -nc --arg why "$3" --arg what "${4:-move}" \
    '{role: "builder", what: $what, why: $why, session: "b0000001", report_kind: "allowed-way"}')"
}

# A refusal as the PermissionDenied hook logs it, with no report: hooked <ts> <task> <what> <why>
hooked() {
  event "$1" "$2" denied "$(jq -nc --arg what "$3" --arg why "$4" \
    '{role: "builder", what: $what, why: $why, session: "b0000001"}')"
}

# The refusals section of the draft text <draft>, from its heading to its blank line:
# refusals_section <draft>
refusals_section() {
  sed -n '/^\*\*Refused calls/,/^$/p' <<<"$1" | sed '${/^$/d}'
}

@test "each guard that refused in the period has one line, with its count and tasks, one with no reason included, and none from before it" {
  draft_views
  local long
  long="the pre-commit hook found a blank jar label$(printf ' j%.0s' {1..100})"
  refused 2026-11-23T20:00:00Z T40 "command-guard refused a jar move before the period"
  refused 2026-11-24T01:00:00Z T31 "command-guard: a glob in the pantry"
  refused 2026-11-24T02:00:00Z T8 "refused by rules:pantry-glob"
  refused 2026-11-24T03:00:00Z T44 "rules:pantry-moves says no"
  refused 2026-11-24T04:00:00Z T12 "Command-Guard: a move of jars"
  refused 2026-11-24T05:00:00Z T9 $'command-guard refused the jar move,\n\tand the suite would exit 77'
  event 2026-11-24T05:30:00Z T9 closed
  hooked 2026-11-24T06:00:00Z T8 Bash "User Deny Rules"
  hooked 2026-11-24T07:00:00Z T8 Edit "no verdict"
  refused 2026-11-24T08:00:00Z T13 "auto mode called the jar label unclear"
  refused 2026-11-24T09:00:00Z T14 "the shelf was locked"
  hooked 2026-11-24T09:30:00Z T15 "move jars" "the drawer stuck"
  refused 2026-11-24T10:00:00Z T16 "a permission rule on the attic"
  refused 2026-11-24T10:30:00Z T16 "You don't have permission to use the attic"
  refused 2026-11-24T11:00:00Z T17 "the run ended with exit 77"
  refused 2026-11-24T11:30:00Z T18 "the run was turned back" team-heavy
  refused 2026-11-24T12:00:00Z T19 "$long"
  refused 2026-11-24T13:00:00Z T20 "Scratch-Only-Edits refused the shelf note"
  refused 2026-11-24T14:00:00Z T21 "the session records guard refused the list of jams"
  refused 2026-11-24T15:00:00Z T22 "Claude Code's built-in safety check asked about the cellar"
  refused 2026-11-24T16:00:00Z T23 "content-scan refused at secrets:pantry-key"
  refused 2026-11-24T17:00:00Z T24 "reply-scan refused at secrets:pantry-key"
  refused 2026-11-24T18:00:00Z T25 "the larder was kept shut (table:too-wide)"
  stub_reply team-sweep '[{"task": "T5", "kind": "silent", "text": "T5 silent: T5-builder quiet for 40 min"}]' 1
  run_bin -0 --separate-stderr team-digest draft
  assert_equal "$stderr" ""
  assert_equal "$(refusals_section "$output")" "**Refused calls**
- command-guard: 5, in T8, T9, T12 and 2 more; such as: command-guard refused the jar move, and the suite would exit 77
- auto mode: 3, in T8, T13; such as: auto mode called the jar label unclear
- deny or permission rule: 2, in T16; such as: You don't have permission to use the attic
- no reason given: 2, in T14, T15; such as: the drawer stuck
- session-records-guard: 2, in T21, T25; such as: the larder was kept shut (table:too-wide)
- team-heavy: 2, in T17, T18; such as: the run was turned back
- Claude Code's built-in check: 1, in T22; such as: Claude Code's built-in safety check asked about the cellar
- content-scan: 1, in T23; such as: content-scan refused at secrets:pantry-key
- pre-commit hook: 1, in T19; such as: ${long:0:157}...
- reply-scan: 1, in T24; such as: reply-scan refused at secrets:pantry-key
- scratch-only-edits: 1, in T20; such as: Scratch-Only-Edits refused the shelf note"
  assert_equal "$(grep '^\*\*[SRU]' <<<"$output" | paste -sd ' ')" "**Stuck** **Refused calls** **Usage and warnings**"
}

@test "a period with no refusal has no refusals section" {
  draft_views
  refused 2026-11-23T20:00:00Z T8 "command-guard refused a jar move before the period"
  run_bin -0 team-digest draft
  [[ $output != *Refused* ]]
}

@test "a refusal whose worker then stopped is counted under a title that claims only the refusal" {
  draft_views
  hooked 2026-11-24T06:00:00Z T8 Bash "no verdict"
  event 2026-11-24T06:01:00Z T8 blocked '{reason: "the jar shelf stays shut", cause: "denial", role: "builder", session: "b0000001"}'
  run_bin -0 team-digest draft
  assert_equal "$(refusals_section "$output")" "**Refused calls**
- auto mode: 1, in T8; such as: no verdict"
}
