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
  assert_contains "$output" "team-digest draft"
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

@test "TEAM_DIGEST_NOW must be seconds since the epoch, and draft and run are not built yet" {
  write_schedule Asia/Taipei '"06:00"'
  TEAM_DIGEST_NOW=2026-11-24T14:35:00Z run_bin team-digest next
  assert_equal "$status" 1
  assert_equal "$output" "team-digest: TEAM_DIGEST_NOW must be seconds since the epoch, not 2026-11-24T14:35:00Z"
  local sub
  for sub in draft run; do
    run_bin team-digest "$sub"
    assert_equal "$status" 2
    assert_equal "$output" "team-digest: team-digest $sub is not built yet"
  done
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
