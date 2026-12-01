#!/usr/bin/env bats
# team-digest: the posted digest's schedule, read from the team home's assistant/digest.json, and
# its next slots in the schedule's zone and in UTC, whatever the machine's own zone.

load helpers/common

setup() {
  sandbox
  mkdir -p "$TEAM_HOME/assistant"
  schedule=$TEAM_HOME/assistant/digest.json
  # 2026-11-24T14:35:00Z, 22:35 in Taipei.
  export TEAM_DIGEST_NOW=1795530900
}

# Write the schedule: a zone and the times, as a JSON list's insides: write_schedule <zone> <times>
write_schedule() {
  printf '{"zone": "%s", "times": [%s]}\n' "$1" "$2" >"$schedule"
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
  # 2026-10-31T12:00:00Z: the clocks go from 02:00 back to 01:00 on 2026-11-01, so 01:30 comes twice.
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
  write_schedule Mars/Olympus '"06:00"'
  check 'zone: "Mars/Olympus" has no zoneinfo file /usr/share/zoneinfo/Mars/Olympus'
  write_schedule Asia '"06:00"'
  check 'zone: "Asia" has no zoneinfo file /usr/share/zoneinfo/Asia'
  local zone
  for zone in ../../../etc/passwd 'Asia/Taipei;id' 'Asia Taipei' '+08:00' ''; do
    write_schedule "$zone" '"06:00"'
    check "zone: \"$zone\" is no zone name: an IANA name holds only letters, digits, _, -, + and /"
  done
  echo '{"times": ["06:00"]}' >"$schedule"
  check 'zone: missing or not a string'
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
  echo '{"zone": "Asia/Taipei", "times": "06:00"}' >"$schedule"
  check 'times: missing or not a list'
  echo 'zone: Asia/Taipei' >"$schedule"
  check 'not a JSON object'
  echo '[]' >"$schedule"
  check 'not a JSON object'
}

@test "TEAM_DIGEST_NOW must be seconds since the epoch, and run is not built yet" {
  write_schedule Asia/Taipei '"06:00"'
  TEAM_DIGEST_NOW=2026-11-24T14:35:00Z run_bin team-digest next
  assert_equal "$status" 1
  assert_equal "$output" "team-digest: TEAM_DIGEST_NOW must be seconds since the epoch, not 2026-11-24T14:35:00Z"
  run_bin team-digest run
  assert_equal "$status" 2
  assert_equal "$output" "team-digest: team-digest run is not built yet"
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
# team-inbox, team-sweep, team-uptime, team-quota and team-queue are the logging stub, answering
# with nothing waiting, no finding, production up, the week 62% used and no queue; the live session
# list is empty and Discord answers GET channels/<id> from $STUB_FIXTURES/threads/<id>.json, any
# other call failing as a 404 does.
draft_views() {
  write_schedule Asia/Taipei '"06:00", "12:00", "18:00"'
  # 2026-11-24T22:02:00Z, Wednesday 06:02 in Taipei, two minutes after the overnight slot.
  export TEAM_DIGEST_NOW=1795557720
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT" "$STUB_FIXTURES/threads"
  copy_bin "$CODE_CHECKOUT/bin"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  local view
  for view in team-inbox team-sweep team-uptime team-quota team-queue; do
    ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/$view"
  done
  stub_reply team-inbox $'**Waiting on you**\nNothing waits on you.'
  stub_reply team-sweep '[]'
  stub_reply team-uptime '{"schema": "team-uptime/1", "line": "Production: all 2 checks up, last checked 05:55"}'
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

# Append an event of <task> at <ts> to the ledger: event <ts> <task> <kind> [<jq object of its fields>]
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

# The thread <id>'s answer to GET channels/<id>, its last message <seconds> before now: thread_last <id> <seconds>
thread_last() {
  printf '{"id": "%s", "type": 11, "last_message_id": "%s"}\n' "$1" "$(message_id "$2")" >"$STUB_FIXTURES/threads/$1.json"
}

RANKED="-# Ranked by what each answer unblocks: its task while that waits on it, the open tasks blocked on that task, the task's ready tickets and a PR to merge; ties oldest first."
FOOT="-# Answer by number in #coordinator, or in the linked thread; the four words count only there."

@test "draft prints every section from its source, in order, for the period since the last 24 hours" {
  draft_views
  stub_reply team-inbox "**Waiting on you**
- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **3** T20 Instagram ingest: topic under way <#2020> - unblocks 0
$RANKED
-# Owed you: T4 the reply"
  opened 2026-11-20T10:00:00Z T6 Six
  event 2026-11-23T21:00:00Z T6 merged '{pr: 6, merge: "m6", head: "h6", by: "default", url: "https://github.com/owner/proj/pull/6"}'
  opened 2026-11-20T10:00:00Z T7 Seven
  event 2026-11-24T10:00:00Z T7 merged '{pr: 7, merge: "m7", head: "h7", by: "default", url: "https://github.com/owner/proj/pull/7"}'
  opened 2026-11-20T10:00:00Z T9 Nine
  event 2026-11-23T10:00:00Z T9 stowed '{machine: "home-pc", worktrees: [], roles: ["builder"], cause: "level"}'
  opened 2026-11-24T12:00:00Z T12 Twelve
  opened 2026-11-24T13:00:00Z T20 "Instagram ingest" topic
  event 2026-11-24T13:01:00Z T20 interview-thread '{discord_thread: "2020"}'
  opened 2026-11-24T14:00:00Z T21 "Toolkits" topic
  event 2026-11-24T14:01:00Z T21 interview-thread '{discord_thread: "2121"}'
  thread_last 2020 $((3 * 3600 + 120))
  stub_reply claude '[{"name": "T21-topic", "status": "idle", "id": "21212121"}]'
  stub_reply team-sweep '[{"task": "T5", "kind": "silent", "text": "T5 silent: T5-builder quiet for 40 min"}]' 1
  mkdir -p "$TEAM_HOME/tasks/queued"
  stub_reply team-queue '{"schema": "team-queue/1", "ready": [{"file": "top.md", "project": "proj", "priority": 1, "size": "S", "summary": "the fix"},
    {"file": "next.md", "project": "proj", "priority": 2, "size": "M", "summary": "later"}], "waiting": [], "opened": []}'
  run_bin -0 --separate-stderr team-digest draft
  assert_equal "$stderr" ""
  assert_equal "$output" "**Digest: overnight progress**, Wed 2026-11-25 06:00 Asia/Taipei

**Waiting on you**
- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4>
- **3** T20 Instagram ingest: topic under way <#2020>
$RANKED
-# Owed you: T4 the reply
$FOOT

**Merged**
- T7 Seven: <https://github.com/owner/proj/pull/7>

**Opened and queued**
- T12 Twelve (feature)
- T20 Instagram ingest (topic)
- T21 Toolkits (topic)
- Queue: 2 ready; next: top.md (proj, priority 1, S): the fix

**Stuck**
- T5 silent: T5-builder quiet for 40 min
- T9 Nine: stowed, waiting to resume

Production: all 2 checks up, last checked 05:55

**Usage and warnings**
- Week: 38% left, resets Mon 09:00

**Topics**
- T20 Instagram ingest <#2020>: session none, last message 3 h ago
- T21 Toolkits <#2121>: session live, last message unknown"
  # Each source was asked as the spec says, and each topic's thread once.
  assert_equal "$(stub_calls team-inbox)" '["--lines"]'
  assert_equal "$(stub_calls team-sweep)" '["--json"]'
  assert_equal "$(stub_calls team-uptime)" '["status","--json"]'
  assert_equal "$(stub_calls team-quota)" '["status","--json"]'
  assert_equal "$(stub_calls team-queue)" '["list","--json"]'
  assert_equal "$(stub_calls curl | jq -r '.[-1]')" "https://discord.com/api/v10/channels/2020
https://discord.com/api/v10/channels/2121"
}

@test "draft shows each item's unblocks at the before the night slot alone, when over 0, and the foot only when something waits" {
  draft_views
  stub_reply team-inbox "**Waiting on you**
- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 keep: Keep (it) - unblocks 1 (1 task)
- **3** Assistant: the thing - unblocks 0
$RANKED"
  # 2026-11-25T10:05:00Z, 18:05 in Taipei.
  TEAM_DIGEST_NOW=1795601100 run_bin -0 team-digest draft
  assert_equal "$(sed -n 1,7p <<<"$output")" "**Digest: before the night**, Wed 2026-11-25 18:00 Asia/Taipei

**Waiting on you**
- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4> - unblocks 2 (1 task, 1 PR)
- **2** T5 keep: Keep (it) - unblocks 1 (1 task)
- **3** Assistant: the thing
$RANKED"
  assert_equal "${lines[6]}" "$FOOT"
  # At the noon check-in no item shows what it unblocks.
  run_bin -0 team-digest draft --slot 12:00
  assert_equal "$(sed -n 1,7p <<<"$output")" "**Digest: check-in**, Wed 2026-11-25 12:00 Asia/Taipei

**Waiting on you**
- **1** T4 Four: ready to merge <https://github.com/owner/proj/pull/4>
- **2** T5 keep: Keep (it)
- **3** Assistant: the thing
$RANKED"

  # With nothing waiting it says so, with no foot, and every empty section is left out.
  stub_reply team-inbox $'**Waiting on you**\nNothing waits on you.'
  stub_reply team-uptime '{"schema": "team-uptime/1", "line": null}'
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
  # A digest posted at 13:30Z leaves the merges after it, and a posting line or a bad line counts for nothing.
  printf '%s\n' '{"slot": "2026-11-24T10:00:00Z", "state": "posted", "machine": "home-pc", "at": "2026-11-24T13:30:00Z", "messages": ["1"]}' \
    '{"slot": "2026-11-24T22:00:00Z", "state": "posting", "machine": "home-pc", "at": "2026-11-24T22:00:30Z"}' 'not json' \
    >"$TEAM_HOME/assistant/digests.jsonl"
  run_bin -0 team-digest draft
  assert_equal "$(sed -n '/^\*\*Merged/,/^$/p' <<<"$output")" "**Merged**
$(for i in $(seq 39 46); do echo "- T$i Task $i: <https://github.com/owner/proj/pull/$i>"; done)"
}

@test "a source that fails is its section's unread line, and the draft still prints" {
  draft_views
  opened 2026-11-24T13:00:00Z T20 "Instagram ingest" topic
  event 2026-11-24T13:01:00Z T20 interview-thread '{discord_thread: "2020"}'
  mkdir -p "$TEAM_HOME/tasks/queued"
  stub_script team-inbox <<<'echo "team-inbox: a planner session edits nothing in Discord" >&2; exit 1'
  stub_script team-sweep <<<'echo "team-sweep: cannot read the live session list" >&2; exit 1'
  stub_script team-uptime <<SH
echo "team-uptime: something first" >&2
echo "team-uptime: $HOME/.local/state/agent-team/uptime.json is not a team-uptime/1 state" >&2
exit 1
SH
  stub_reply team-quota 'not json'
  stub_script team-queue <<<'echo "team-queue: cannot read the queue" >&2; exit 1'
  stub_reply claude 'not json' 1
  run_bin -0 --separate-stderr team-digest draft
  assert_equal "$stderr" ""
  assert_equal "$output" "**Digest: overnight progress**, Wed 2026-11-25 06:00 Asia/Taipei

-# Waiting on you unread: a planner session edits nothing in Discord

**Opened and queued**
- T20 Instagram ingest (topic)
-# Opened and queued unread: cannot read the queue

**Stuck**
-# Stuck unread: cannot read the live session list

-# Production unread: ~/.local/state/agent-team/uptime.json is not a team-uptime/1 state

**Usage and warnings**
-# Usage and warnings unread: team-quota status printed no team-quota/1 object

**Topics**
- T20 Instagram ingest <#2020>: session unknown, last message unknown"
}

@test "draft writes nothing and posts nothing: Discord gets GETs alone, and the team home and HOME are as they were" {
  draft_views
  opened 2026-11-24T13:00:00Z T20 "Instagram ingest" topic
  event 2026-11-24T13:01:00Z T20 interview-thread '{discord_thread: "2020"}'
  thread_last 2020 600
  local before
  before=$(find "$TEAM_HOME" "$HOME" -type f -print0 | sort -z | xargs -0r sha256sum)
  run_bin -0 team-digest draft
  assert_equal "${lines[-1]}" "- T20 Instagram ingest <#2020>: session none, last message 10 min ago"
  assert_equal "$(find "$TEAM_HOME" "$HOME" -type f -print0 | sort -z | xargs -0r sha256sum)" "$before"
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
  asked=$(stub_calls team-inbox | wc -l)
  run_bin -0 team-digest draft
  assert_equal "$output" "the digest is off: no $TEAM_HOME/assistant/digest.json"
  assert_equal "$(stub_calls team-inbox | wc -l)" "$asked"
}
