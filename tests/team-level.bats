#!/usr/bin/env bats
# team-level: the team's resource level, its record in the team home's level.jsonl, the budget
# it gives on stored readings, and the limits it sets on the team's slice (the systemctl stub
# fake_service_managers makes) and on the team's containers (the docker stub).

load helpers/common
load helpers/docker

GIB=1073741824
RECORD='' UNITS='' SLICE_STATE=''

setup() {
  sandbox
  docker_stub
  fake_service_managers
  cp "$REPO_ROOT/tests/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  hold_lease home-pc >/dev/null
  RECORD=$TEAM_HOME/level.jsonl
  UNITS=$HOME/.config/systemd/user
  SLICE_STATE=$HOME/.fake-systemd/agent-team.slice
  mkdir -p "$UNITS" "$HOME/.fake-systemd"
  printf '%s\n' '[Unit]' 'Description=the team' '' '[Slice]' >"$UNITS/agent-team.slice"
  stub_reply claude '[]'
  # A fixture id for #coordinator, which no post of team-level's goes to: a change is level.jsonl's
  # line, which the posted digest lists.
  export TEAM_COORDINATOR_CHANNEL=1563000000000000777
  stub_reply curl "curl must not be called" 99
}

# reading <minutes ago> <others GiB> [<others cores>]: a stored reading of a 32 GiB, 12-core
# machine whose other programs use <others GiB> and <others cores> (no CPU read without them),
# the team using 3 GiB and 1.5 cores, with the tasks in $TASKS (a JSON array, default T7's builder
# a1b2c3d4 at 0.5 GiB) and the stacks in $STACKS (a JSON array, default none). With $SWAP_GIB set
# the memory has team_swap at that many GiB, as a reading taken since swap counted has; without,
# it has none, as one stored before. With $TMPFS_GIB set the memory has team_tmpfs the same way,
# which <others GiB> holds. With $LOAD set it keeps that 5-minute load on the 12 cores.
reading() {
  local file=$HOME/.local/state/agent-team/capacity/readings.jsonl
  mkdir -p "${file%/*}"
  jq -cn --arg at "$(date -u -d "@$(($(date +%s) - $1 * 60))" +%FT%TZ)" --argjson others "$2" --arg cores "${3:-}" \
    --argjson stacks "${STACKS:-[]}" --argjson tasks "${TASKS:-null}" --arg swap "${SWAP_GIB:-}" --arg load "${LOAD:-}" \
    --arg tmpfs "${TMPFS_GIB:-}" '
    (32 * 1073741824) as $total | ($others * 1073741824 | floor) as $others
    | {at: $at, os: "linux", docker: true,
       memory: {total: $total, available: ($total - $others - 3 * 1073741824), team: (3 * 1073741824), others: $others}
         + (if $swap == "" then {} else {team_swap: ($swap | tonumber * 1073741824 | floor)} end)
         + (if $tmpfs == "" then {} else {team_tmpfs: ($tmpfs | tonumber * 1073741824 | floor)} end),
       cpu: (if $cores == "" then null else {cpus: 12, seconds: 300, team: 1.5, others: ($cores | tonumber)} end),
       systemd: true, sessions: true,
       tasks: ($tasks // [{task: "T7", memory: (3 * 1073741824), cpu: 1.5, cpu_nsec: null,
                sessions: [{id: "a1b2c3d4", role: "builder", memory: (536870912), cpu_seconds: 10}], stacks: []}]),
       stacks: $stacks, gate: {running: false, memory: 0, cpu_seconds: 0}}
      + (if $load == "" then {} else {load: {five: ($load | tonumber), cpus: 12}} end)' >>"$file"
}

# A level record: change <minutes ago> <mode> <level> [<by>, default Daniel]
change() {
  jq -cn --arg ts "$(date -u -d "@$(($(date +%s) - $1 * 60))" +%FT%TZ)" --arg mode "$2" --arg level "$3" --arg by "${4:-Daniel}" \
    '{ts: $ts, mode: $mode, level: $level, by: $by, machine: "home-pc"}' >>"$RECORD"
}

# The readings so far are gone.
no_readings() {
  rm -f "$HOME/.local/state/agent-team/capacity/readings.jsonl"
}

# The level records' [level, by], one per line.
levels() {
  jq -c '[.level, .by]' "$RECORD"
}

# The slice's use, its working set: its cgroup, as the user manager reports its ControlGroup,
# holds <GiB> beside 2 GiB of page cache, which never counts, and <swap GiB> of swap (default none)
# in memory.swap.current, which the limits do not count either: slice_use <GiB> [<swap GiB>]
slice_use() {
  local path bytes cache=2147483648
  path=$(user_cgroup agent-team.slice)
  bytes=$(jq -n --argjson g "$1" '$g * 1073741824 | floor')
  echo "$path" >"$SLICE_STATE.ControlGroup"
  mkdir -p "$TEAM_CGROUP_ROOT/sys/fs/cgroup$path"
  echo $((bytes + cache)) >"$TEAM_CGROUP_ROOT/sys/fs/cgroup$path/memory.current"
  printf 'anon %d\nfile %d\nshmem 0\n' "$bytes" "$cache" >"$TEAM_CGROUP_ROOT/sys/fs/cgroup$path/memory.stat"
  rm -f "$TEAM_CGROUP_ROOT/sys/fs/cgroup$path/memory.swap.current"
  [[ -z ${2:-} ]] || jq -n --argjson g "$2" '$g * 1073741824 | floor' >"$TEAM_CGROUP_ROOT/sys/fs/cgroup$path/memory.swap.current"
}

# The set-property calls made on the team's slice, one line each, its assignments joined by spaces.
slice_calls() {
  stub_calls systemctl | jq -r 'select(.[1] == "set-property") | .[4:] | join(" ")'
}

# The docker update calls made, one line each.
update_calls() {
  docker_calls | grep '^update' || true
}

# high_and_budget <others GiB> <tmpfs GiB, "" for a reading without it>: sets high and max, the
# limits apply gives the slice on such a reading, and budget, the memory budget status says, in GiB.
high_and_budget() {
  no_readings
  TMPFS_GIB=$2 reading 1 "$1" 2
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 team-level apply
  high=$(slice_calls | jq -Rr --argjson gib "$GIB" 'capture("MemoryHigh=(?<b>[0-9]+)").b | tonumber / $gib')
  max=$(slice_calls | jq -Rr --argjson gib "$GIB" 'capture("MemoryMax=(?<b>[0-9]+)").b | tonumber / $gib')
  run_bin -0 --separate-stderr team-level status --json
  budget=$(jq --argjson gib "$GIB" '.budget.memory_bytes / $gib' <<<"$output")
}

@test "a malformed command line is a usage error" {
  run_bin -2 team-level nope
  assert_contains "$output" "unknown subcommand 'nope'"
  run_bin -2 team-level minor now
  assert_contains "$output" "unexpected argument 'now'"
  run_bin -2 team-level minor --message abc
  assert_contains "$output" "--message takes a Discord message id"
  run_bin -2 team-level status --yaml
  assert_contains "$output" "unexpected argument '--yaml'"
  run_bin -2 team-level auto --message x
  assert_contains "$output" "--message takes a Discord message id"
  run_bin -2 team-level tick now
  assert_contains "$output" "unexpected argument 'now'"
  [[ ! -e $RECORD ]]
}

@test "with no record the team is manual full" {
  reading 1 8 2
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '[.schema, .mode, .level, .share, .last_change]' <<<"$output")" '["team-level/1","manual","full",0.9,null]'
  run_bin -0 team-level
  assert_contains "$output" "Resources: manual, full (90%): "
  assert_contains "$output" "  last change: none recorded, so manual full"
}

@test "each manual word appends one line with by and its message, and a repeat appends none" {
  reading 1 8 2
  run_bin -0 team-level minor --message 1234567890
  assert_equal "$(wc -l <"$RECORD")" 1
  assert_equal "$(jq -c '[.mode, .level, .by, .machine, .discord_message]' "$RECORD")" '["manual","minor","Daniel","home-pc","1234567890"]'
  jq -e '.ts | fromdateiso8601 > now - 60' "$RECORD" >/dev/null
  assert_equal "$output" "Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; 2.0 GiB reserved; load 0.5 per core; nothing needs to stow."

  run_bin -0 team-level minor
  assert_equal "${lines[0]}" "Nothing recorded: the team is already manual, minor."
  assert_equal "$(wc -l <"$RECORD")" 1

  run_bin -0 team-level none
  run_bin -0 team-level full
  assert_equal "$(jq -c '[.level, has("discord_message")]' "$RECORD" | paste -sd' ')" '["minor",true] ["none",false] ["full",false]'

  # manual holds the current level, from automatic mode (written as ticket 05's tick writes it).
  jq -cn '{ts: (now | floor | todate), mode: "auto", level: "minor", by: "auto", machine: "home-pc"}' >>"$RECORD"
  run_bin -0 team-level manual --message 42
  assert_equal "$(tail -n 1 "$RECORD" | jq -c '[.mode, .level, .by, .discord_message]')" '["manual","minor","Daniel","42"]'
  run_bin -0 team-level manual
  assert_equal "${lines[0]}" "Nothing recorded: the team is already manual, minor."
  assert_equal "$(wc -l <"$RECORD")" 5

  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '[.mode, .level, .last_change.by, .last_change.discord_message]' <<<"$output")" '["manual","minor","Daniel","42"]'
}

@test "the budget is the share capped by what the other programs leave, and none's is 0" {
  # 32 GiB and 12 cores; the others use 8 GiB and 2 cores, and 4 GiB and 1 core stay free for
  # them: they leave 20 GiB and 9 cores.
  reading 1 8 2
  run_bin -0 team-level full
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '[.share, .budget]' <<<"$output")" '[0.9,{"memory_bytes":21474836480,"cores":9,"bound_by":{"memory":"others","cores":"others"}}]'
  run_bin -0 team-level minor
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '[.share, .budget]' <<<"$output")" '[0.3,{"memory_bytes":10307921510,"cores":3.6,"bound_by":{"memory":"share","cores":"share"}}]'

  # Each bound wins in turn: the others now use 26 GiB, leaving 2, and 3 cores, leaving 8.
  reading 0 26 3
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '.budget' <<<"$output")" '{"memory_bytes":2147483648,"cores":3.6,"bound_by":{"memory":"others","cores":"share"}}'
  # Leaving less than nothing is 0; a newer reading without CPU keeps the newest one with it.
  reading 0 30
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '.budget' <<<"$output")" '{"memory_bytes":0,"cores":3.6,"bound_by":{"memory":"others","cores":"share"}}'

  run_bin -0 team-level none
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '[.share, .budget.memory_bytes, .budget.cores]' <<<"$output")" '[0,0,0]'
  run_bin -0 team-level status
  assert_contains "$output" "Resources: manual, none (0%): 0.0 GiB and 0.0 cores for the team"
  assert_contains "$output" "  last change: manual none by Daniel at "
}

@test "status shows the reading's and the last change's times in Daniel's zone, and in UTC with UTC after each when zone.json is bad" {
  reading 1 8 2
  run_bin -0 team-level minor
  local at change
  at=$(jq -r '.at' "$HOME/.local/state/agent-team/capacity/readings.jsonl")
  change=$(jq -r '.ts' "$RECORD")
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-level status
  assert_contains "$output" "(the reading at $(TZ=Pacific/Kiritimati date -d "$at" +%H:%M))"
  assert_contains "$output" "  last change: manual minor by Daniel at $(TZ=Pacific/Kiritimati date -d "$change" '+%Y-%m-%d %H:%M') on home-pc"
  [[ $output != *" UTC"* ]]
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-level status
  assert_contains "$output" "(the reading at $(TZ=UTC date -d "$at" +%H:%M) UTC)"
  assert_contains "$output" "  last change: manual minor by Daniel at $(TZ=UTC date -d "$change" '+%Y-%m-%d %H:%M') UTC on home-pc"
}

@test "status: the team's use is its RAM plus its swap, the swap said as part of it, and a reading stored before swap counted has none" {
  # The team's 3 GiB of RAM and 1.5 GiB of swap: 4.5 GiB in use, 1.5 GiB of it in swap.
  SWAP_GIB=1.5 reading 1 8 2
  run_bin -0 --separate-stderr team-level status --stored --json
  assert_equal "$(jq -c '.use' <<<"$output")" "{\"memory_bytes\":$((9 * GIB / 2)),\"swap_bytes\":$((3 * GIB / 2)),\"cores\":1.5}"
  run_bin -0 team-level status --stored
  assert_contains "$output" "  the team uses 4.5 GiB, 1.5 GiB of it in swap, and 1.5 cores (the reading at "
  # The same reading without team_swap: all RAM, none in swap, the swap part still said.
  no_readings
  reading 1 8 2
  run_bin -0 --separate-stderr team-level status --stored --json
  assert_equal "$(jq -c '.use' <<<"$output")" "{\"memory_bytes\":$((3 * GIB)),\"swap_bytes\":0,\"cores\":1.5}"
  run_bin -0 team-level status --stored
  assert_contains "$output" "  the team uses 3.0 GiB, 0.0 GiB of it in swap, and 1.5 cores (the reading at "
}

@test "full cores end the level's line with since when, in Daniel's zone, and status says the load after its cores line" {
  # The load file and both readings: 24 on 12 cores, 2 per core, over the figure of 1.5.
  echo '0 24.00 0 1/200 4242' >"$TEAM_LOADAVG"
  LOAD=24 reading 10 8 2
  LOAD=24 reading 1 8 2
  local at when line
  at=$(head -n 1 "$HOME/.local/state/agent-team/capacity/readings.jsonl" | jq -r .at)
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  when=$(TZ=Pacific/Kiritimati date -d "$at" +%H:%M)
  run_bin -0 team-level minor
  line="Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; 2.0 GiB reserved; load 2 per core, full since $when, so new work waits"
  assert_equal "$output" "$line; nothing needs to stow."
  run_bin -0 --separate-stderr team-level status --stored --json
  assert_equal "$(jq -c '.cpu_load | [.full, .per_core, .since]' <<<"$output")" "[true,2,\"$at\"]"
  run_bin -0 team-level status --stored
  assert_equal "${lines[0]}" "$line"
  assert_equal "$(grep -A1 '^  cores: ' <<<"$output" | tail -n 1)" \
    "  the machine's cores are full since $when: load 24 on 12 cores over 5 minutes, 2 per core, and new work waits at 1.5 or more"

  printf 'not json\n' >"$TEAM_HOME/zone.json"
  run_bin -0 --separate-stderr team-level status --stored
  assert_contains "${lines[0]}" "; load 2 per core, full since $(TZ=UTC date -d "$at" +%H:%M) UTC, so new work waits"

  # No reading says since when: full now, with no time.
  no_readings
  reading 1 8 2
  run_bin -0 --separate-stderr team-level status --stored
  assert_contains "${lines[0]}" "; load 2 per core, full, so new work waits"

  # A load that cannot be read, with no reading either: the line still ends with it, and status
  # still says why.
  no_readings
  rm "$TEAM_LOADAVG"
  run_bin -0 --separate-stderr team-level status --stored
  assert_equal "${lines[0]}" "Resources: manual, minor (30%): no reading of the machine's load yet, so no budget; load unreadable"
  assert_contains "$output" "
  the load average could not be read ($TEAM_LOADAVG cannot be read), so memory alone decides
"
}

@test "with no reading with CPU the cores are the share of the machine's" {
  reading 1 8
  run_bin -0 team-level minor
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '.budget | [.cores, .bound_by.cores]' <<<"$output")" '[3.6,"share"]'
  run_bin -0 team-level status
  assert_contains "$output" "  cores: 3.6, bound by the share (no reading of the CPU yet: 30% of 12)"
}

@test "with the machine's figures the budget is base_cores and memory_gib, whatever other programs use" {
  mkdir -p "$HOME/.config/agent-team"
  local file=$HOME/.config/agent-team/capacity.json others
  local figures='[.level, .share, .budget.memory_bytes / 1073741824, .budget.cores]'
  # The keys the figures replace stay in the file, each of which would bind, and are not read.
  echo '{"base_cores": 7.2, "memory_gib": 16, "full_share": 0.2, "reserve_cores": 9, "reserve_gib": 20}' >"$file"
  for others in "0 0" "28 11"; do
    no_readings
    # shellcheck disable=SC2086 # the GiB and the cores, two arguments
    reading 1 $others
    run_bin -0 --separate-stderr team-level status --json
    assert_equal "$(jq -c "$figures" <<<"$output")" '["full",null,16,7.2]'
  done
  run_bin -0 team-level status
  assert_contains "$output" "Resources: manual, full: 16.0 GiB and 7.2 cores for the team; "
  assert_contains "$output" "  memory: 16.0 GiB, this machine's memory_gib, of 32.0 GiB; other programs use 28.0 GiB"
  assert_contains "$output" "  cores: 7.2, this machine's base_cores, of 12; other programs use 11"
  slice_use 1
  run_bin -0 team-level apply
  # With no allowance record the CPU limit is the ceiling, here its default, 0.75 of the 12 cores.
  assert_equal "$(slice_calls)" "CPUQuota=900% MemoryHigh=$((16 * GIB)) MemoryMax=$((17 * GIB))"

  # Minor takes the lower of each figure and minor_share of the machine.
  run_bin -0 team-level minor
  assert_contains "$output" "Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; "
  run_bin -0 team-level status
  assert_contains "$output" "  memory: 9.6 GiB, bound by the share: 30% of 32.0 GiB, under memory_gib's 16 GiB; other programs use 28.0 GiB"
  assert_contains "$output" "  cores: 3.6, bound by the share: 30% of 12, under base_cores' 7.2; other programs use 11"
  echo '{"base_cores": 2, "memory_gib": 8}' >"$file"
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c "$figures" <<<"$output")" '["minor",0.3,8,2]'
  run_bin -0 team-level none
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c "$figures" <<<"$output")" '["none",0,0,0]'

  # One figure alone leaves the other's budget as it is without figures.
  run_bin -0 team-level full
  no_readings
  reading 1 8 1
  echo '{"base_cores": 7.2}' >"$file"
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c "$figures" <<<"$output")" '["full",0.9,20,7.2]'
  echo '{"memory_gib": 16}' >"$file"
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c "$figures" <<<"$output")" '["full",0.9,16,10]'
}

@test "a level change holds the slice and the team's containers to the budget" {
  STACKS='[{"name": "conventioner-2", "class": "team", "task": "T7", "project": "conventioner", "memory": 1073741824, "cpu": 0.1, "limits": 2147483648}]'
  reading 1 8 2
  slice_use 1
  run_bin -0 --separate-stderr team-level minor
  # MemoryHigh: minor's 9.6 GiB less the stack's 2 GiB reserved, MemoryMax 1 GiB above it.
  assert_equal "$(slice_calls)" "CPUQuota=360% MemoryHigh=$((10307921510 - 2 * GIB)) MemoryMax=$((10307921510 - GIB))"
  assert_equal "$(cat "$SLICE_STATE.CPUQuotaPerSecUSec")" "3.600000s"
  # Every running container labelled owner=agent-team, never the gate's or Daniel's.
  assert_equal "$(update_calls)" "update --cpus 3.6 $(jq -r '[.[] | select(.State.Running and .Config.Labels["io.github.chanjdaniel.team.owner"] == "agent-team")] | sort_by(.Created) | reverse | map(.Id) | join(" ")' "$DOCKER_STATE/containers.json")"
  assert_equal "$(jq -c '[.[] | select(.HostConfig.NanoCpus != null) | .Name]' "$DOCKER_STATE/containers.json")" '["/conventioner-2-mongodb-1","/conventioner-2-backend-1"]'
  assert_equal "$(jq -c '{mode, level, cpu_quota_percent, cpus}' "$HOME/.local/state/agent-team/level/applied.json")" '{"mode":"manual","level":"minor","cpu_quota_percent":360,"cpus":3.6}'
  assert_equal "$output" "Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; 4.0 GiB reserved; load 0.5 per core; nothing needs to stow."
  assert_equal "$stderr" ""

  # status splits what is reserved: the builder's use, the room kept for runs beside it (test_gib's
  # one test run of 1.5 GiB) and the stack's 2 GiB of mem_limits.
  run_bin -0 --separate-stderr team-level status --json
  assert_equal "$(jq -c '.reserved_split' <<<"$output")" \
    "{\"sessions_use\":536870912,\"runs\":1610612736,\"admissions\":0,\"stacks\":$((2 * GIB)),\"gates\":0}"
  run_bin -0 team-level status
  assert_contains "$output" "
  reserved 4.0 GiB: sessions' use 0.5 GiB, runs 1.5 GiB, admissions 0.0 GiB, stacks 2.0 GiB, gates 0.0 GiB
"

  # apply says each limit it set.
  run_bin -0 team-level apply
  assert_equal "$output" "held agent-team.slice to CPUQuota=360% MemoryHigh=7.6 GiB MemoryMax=8.6 GiB
held 2 team containers to --cpus 3.6"
}

@test "MemoryMax is never below the slice's use plus 1 GiB, and MemoryHigh never throttles the use down" {
  reading 1 8 2
  slice_use 12
  run_bin -0 team-level minor
  # Over minor's 9.6 GiB: held at the use, 1 GiB above it, until stows bring it down.
  assert_equal "$(slice_calls)" "CPUQuota=360% MemoryHigh=$((12 * GIB)) MemoryMax=$((13 * GIB))"
  # The use falls: MemoryHigh follows it down; a use that grows again is not followed up.
  : >"$STUB_CALLS/systemctl.log"
  slice_use 10.5
  run_bin -0 team-level apply
  slice_use 11
  run_bin -0 team-level apply
  assert_equal "$(slice_calls)" "CPUQuota=360% MemoryHigh=$((21 * GIB / 2)) MemoryMax=$((23 * GIB / 2))
CPUQuota=360% MemoryHigh=$((21 * GIB / 2)) MemoryMax=$((12 * GIB))"
  # Under the budget: the budget's part.
  : >"$STUB_CALLS/systemctl.log"
  slice_use 3
  run_bin -0 team-level apply
  assert_equal "$(slice_calls)" "CPUQuota=360% MemoryHigh=10307921510 MemoryMax=$((10307921510 + GIB))"
}

@test "a slice's swap is not in its limits: MemoryHigh and MemoryMax are the same with 8 GiB of swap as with none" {
  reading 1 8 2
  slice_use 12
  run_bin -0 team-level minor
  assert_equal "$(slice_calls)" "CPUQuota=360% MemoryHigh=$((12 * GIB)) MemoryMax=$((13 * GIB))"
  : >"$STUB_CALLS/systemctl.log"
  slice_use 12 8
  run_bin -0 team-level apply
  assert_equal "$(slice_calls)" "CPUQuota=360% MemoryHigh=$((12 * GIB)) MemoryMax=$((13 * GIB))"
  # Under the budget the same: the budget's part, whatever the swap.
  : >"$STUB_CALLS/systemctl.log"
  slice_use 3 8
  run_bin -0 team-level apply
  assert_equal "$(slice_calls)" "CPUQuota=360% MemoryHigh=10307921510 MemoryMax=$((10307921510 + GIB))"
}

@test "the slice's own /tmp files are not taken from its limit as other programs' memory, and the budget still counts them" {
  local high max budget
  STACKS='[{"name": "conventioner-2", "class": "team", "task": "T7", "project": "conventioner", "memory": 1073741824, "cpu": 0.1, "limits": 2147483648}]'
  slice_use 1
  # 32 GiB less the others' 14 and the 4 kept free is 14, less the stack's 2.
  high_and_budget 14 ""
  assert_equal "$high $max $budget" "12 13 14"
  # 6 of the others' 14 GiB are the slice's own files: the limit has them back, the budget not.
  high_and_budget 14 6
  assert_equal "$high $max $budget" "18 19 14"
  # A budget already at 0 gives back no more than the reading leaves: 32 less 19 and 4, less 2.
  high_and_budget 29 10
  assert_equal "$high $max $budget" "7 8 0"
  # Files of more than the others' memory count as all of it: 32 less 4, less 2.
  high_and_budget 1 3
  assert_equal "$high $max $budget" "26 27 27"
}

@test "the slice's limit with its /tmp files given back stays within the level's share less the stacks' part" {
  STACKS='[{"name": "conventioner-2", "class": "team", "task": "T7", "project": "conventioner", "memory": 1073741824, "cpu": 0.1, "limits": 2147483648}]'
  slice_use 1
  # The others leave 8 GiB of 32, 18 without the slice's files: more than minor's 9.6.
  TMPFS_GIB=10 reading 1 20 2
  run_bin -0 team-level minor
  assert_equal "$(slice_calls)" "CPUQuota=360% MemoryHigh=$((10307921510 - 2 * GIB)) MemoryMax=$((10307921510 - GIB))"
}

@test "at none the CPU quota and the containers keep min_cores and an empty slice keeps min_gib" {
  reading 1 8 2
  slice_use 0
  run_bin -0 team-level none
  assert_equal "$(slice_calls)" "CPUQuota=100% MemoryHigh=$((2 * GIB)) MemoryMax=$((3 * GIB))"
  assert_equal "$(update_calls | cut -d' ' -f1-3)" "update --cpus 1"
  # The floors are capacity.json's.
  : >"$STUB_CALLS/systemctl.log"
  echo '{"min_cores": 0.5, "min_gib": 1}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-level apply
  assert_equal "$(slice_calls)" "CPUQuota=50% MemoryHigh=$GIB MemoryMax=$((2 * GIB))"
  assert_equal "$(cat "$SLICE_STATE.CPUQuotaPerSecUSec")" "500ms"
}

@test "a slice that is not installed is said with its fix, and the containers are still held" {
  reading 1 8 2
  rm "$UNITS/agent-team.slice"
  run_bin -0 --separate-stderr team-level minor
  assert_equal "$stderr" "team-level: agent-team.slice is not installed, so the team's sessions, heavy runs and gate runs are not held; fix: team-capacity install (Daniel's yes)"
  assert_equal "$(slice_calls)" ""
  assert_equal "$(update_calls | cut -d' ' -f1-3)" "update --cpus 3.6"
  # apply too, and passes: there was nothing to set on the slice.
  run_bin -0 --separate-stderr team-level apply
  assert_equal "$output" "held 2 team containers to --cpus 3.6"
}

@test "a limit that cannot be set is said, the record stands, and apply fails" {
  reading 1 8 2
  docker_down
  run_bin -0 --separate-stderr team-level minor
  assert_contains "$stderr" "team-level: Docker does not answer, so no team container's CPU is held (Cannot connect to the Docker daemon"
  assert_equal "$(jq -r .level "$RECORD")" minor
  # Docker down holds nothing to hold; a refused set-property fails apply.
  run_bin -0 --separate-stderr team-level apply
  touch "$HOME/.fake-systemd/down"
  run_bin -1 --separate-stderr team-level apply
  assert_contains "$stderr" "team-level: could not set agent-team.slice's limits (systemctl --user set-property: Failed to connect to user scope bus"
}

@test "a Docker that does not answer within TEAM_DOCKER_SECONDS is said and waited for no longer" {
  reading 1 8 2
  export TEAM_DOCKER_SECONDS=1
  docker_hang_call ps
  run_bin -0 --separate-stderr team-level minor
  assert_equal "$stderr" "team-level: Docker does not answer within 1 s, so no team container's CPU is held"
  assert_equal "$(jq -r .level "$RECORD")" minor
  rm "$DOCKER_STATE/hang-ps"
  docker_hang_call update
  run_bin -1 --separate-stderr team-level apply
  assert_equal "$stderr" "team-level: could not hold the team's containers to --cpus 3.6 (docker update: Docker does not answer within 1 s)"
}

@test "on macOS only the containers' CPU is held" {
  as_macos
  reading 1 8 2
  run_bin -0 --separate-stderr team-level minor
  assert_equal "$stderr" "team-level: no cgroups on macOS: only the team's containers' CPU is held"
  assert_equal "$(slice_calls)" ""
  assert_equal "$(update_calls | cut -d' ' -f1-3)" "update --cpus 3.6"
}

@test "a change and apply refuse on a machine that does not hold the lease; status still reads" {
  reading 1 8 2
  make_machine laptop
  steal_lease laptop home-pc
  run_bin -1 team-level minor
  assert_contains "$output" "laptop holds the lease"
  run_bin -1 team-level apply
  assert_contains "$output" "laptop holds the lease"
  [[ ! -e $RECORD ]]
  run_bin -0 team-level status
  assert_contains "$output" "Resources: manual, full (90%)"
}

@test "a line of level.jsonl that is not a level record is refused, naming it" {
  reading 1 8 2
  run_bin -0 team-level minor
  echo '{"mode": "manual", "level": "half"}' >>"$RECORD"
  echo 'not json' >>"$RECORD"
  run_bin -1 team-level status
  assert_equal "$output" "team-level: $RECORD has lines that are not level records ({ts, mode, level, by, machine}): line 2, 3; fix or remove them, then run it again"
  run_bin -1 team-level none
  assert_equal "$(wc -l <"$RECORD")" 3
}

@test "with no reading at all the budget is unknown and no limit is set" {
  run_bin -0 --separate-stderr team-level status --json --stored
  assert_equal "$(jq -c '[.budget.memory_bytes, .reading, .use]' <<<"$output")" '[null,null,{"memory_bytes":null,"swap_bytes":null,"cores":null}]'
  assert_equal "$(jq -r .says <<<"$output")" "manual, full (90%): no reading of the machine's load yet, so no budget; load 0.5 per core"
  # A machine whose memory cannot be read gives no reading to take either.
  export TEAM_MEMINFO=$BATS_TEST_TMPDIR/no-meminfo
  run_bin -1 --separate-stderr team-level apply
  assert_contains "$stderr" "team-level: no reading of the machine's load, so no limit is set: team-capacity sample says why it takes none"
  assert_equal "$(slice_calls)" ""
}

# On reading's 32 GiB, 12-core machine, with 4 GiB and 1 core kept free for the other programs:
# 8 GiB and 2 cores leave (32 - 8 - 4) / 32 = 0.625 and (12 - 2 - 1) / 12 = 0.75, full;
# 16 GiB leave 0.375, minor; 25 GiB leave 0.09, none.

@test "auto records automatic mode at the level it picks now and acknowledges it" {
  reading 1 16 2
  run_bin -0 team-level auto --message 1234567890
  assert_equal "$output" "Resources: auto, now minor (30%): 9.6 GiB and 3.6 cores for the team; 2.0 GiB reserved; load 0.5 per core; nothing needs to stow."
  assert_equal "$(jq -c '[.mode, .level, .by, .machine, .discord_message, .reading.pick, .reading.free]' "$RECORD")" \
    '["auto","minor","Daniel","home-pc","1234567890","minor",0.38]'
  assert_equal "$(jq -r .reason "$RECORD")" "other programs use 16.0 GiB of 32.0 GiB and 2.0 of 12 cores"
  # It applies the new level's limits at once.
  assert_equal "$(slice_calls | cut -d' ' -f1)" "CPUQuota=360%"
  # Already automatic: the level is auto's to change, so nothing is recorded.
  reading 0 8 2
  run_bin -0 team-level auto
  assert_equal "${lines[0]}" "Nothing recorded: the team is already auto, now minor."
  assert_equal "$(wc -l <"$RECORD")" 1
  run_bin -0 team-level status
  assert_contains "$output" "Resources: auto, now minor (30%): "
  assert_contains "$output" "  last change: auto minor by Daniel at "
  # From manual none, on memory alone (the newest reading has no CPU): full.
  run_bin -0 team-level none
  reading 0 8
  run_bin -0 team-level auto
  assert_equal "$(tail -n 1 "$RECORD" | jq -c '[.mode, .level, .by, .reason]')" '["auto","full","Daniel","other programs use 8.0 GiB of 32.0 GiB"]'
}

@test "tick drops the level at once on one reading that picks lower, and prints the change, posting none" {
  change 30 auto full
  reading 10 8 2
  reading 5 8 2
  reading 1 16 2
  run_bin -0 --separate-stderr team-level tick
  [[ $output =~ ^"Resources: auto lowered the team to minor (30%) at "[0-9]{2}:[0-9]{2}": other programs use 16.0 GiB of 32.0 GiB and 2.0 of 12 cores; nothing needs to stow"$ ]]
  assert_equal "$(levels | paste -sd' ')" '["full","Daniel"] ["minor","auto"]'
  assert_equal "$(tail -n 1 "$RECORD" | jq -c '[.mode, .reason, .reading.others_memory, .reading.pick]')" \
    "[\"auto\",\"other programs use 16.0 GiB of 32.0 GiB and 2.0 of 12 cores\",$((16 * GIB)),\"minor\"]"
  assert_equal "$(stub_calls curl)" ""
  [[ ! -e $HOME/.local/state/agent-team/level/posted.json ]]
  # The new level's limits are applied in the same step.
  assert_equal "$(slice_calls | cut -d' ' -f1)" "CPUQuota=360%"
  # Another reading picking none drops again, at once, though the last change is a minute old.
  reading 0 25 2
  run_bin -0 --separate-stderr team-level tick
  [[ $output =~ ^"Resources: auto lowered the team to none (0%) at "[0-9:]{5}": other programs use 25.0 GiB of 32.0 GiB and 2.0 of 12 cores; nothing needs to stow"$ ]]
  assert_equal "$(levels | tail -n 1)" '["none","auto"]'
  # A reading that picks the same level changes nothing and prints nothing.
  reading 0 25 2
  run_bin -0 --separate-stderr team-level tick
  assert_equal "$output" ""
  assert_equal "$(wc -l <"$RECORD")" 3
  assert_equal "$(stub_calls curl)" ""
}

@test "tick raises the level only after rise_minutes of readings above it, to the lowest of their picks" {
  change 60 auto none auto
  # Higher picks for less than rise_minutes (15): the reading 20 minutes ago still picks none.
  reading 20 25 2
  reading 14 8 2
  reading 10 8 2
  reading 5 8 2
  reading 1 8 2
  run_bin -0 --separate-stderr team-level tick
  assert_equal "$output" ""
  assert_equal "$(wc -l <"$RECORD")" 1
  # No reading rise_minutes old: one spike never raises it.
  no_readings
  reading 1 8 2
  run_bin -0 --separate-stderr team-level tick
  assert_equal "$output" ""
  assert_equal "$(wc -l <"$RECORD")" 1
  # Readings picking higher for rise_minutes: raised to the lowest pick among them, minor.
  no_readings
  reading 20 8 2
  reading 15 16 3
  reading 10 8 2
  reading 5 8 2
  reading 1 8 2
  run_bin -0 --separate-stderr team-level tick
  [[ $output =~ ^"Resources: auto raised the team to minor (30%) at "[0-9:]{5}": other programs use 16.0 GiB of 32.0 GiB and 3.0 of 12 cores; nothing needs to stow"$ ]]
  assert_equal "$(levels | tail -n 1)" '["minor","auto"]'
  # The change is less than rise_minutes old, so full's readings wait.
  no_readings
  reading 20 8 2
  reading 10 8 2
  reading 1 8 2
  run_bin -0 --separate-stderr team-level tick
  assert_equal "$output" ""
  assert_equal "$(levels | tail -n 1)" '["minor","auto"]'
  # Once it is, they raise it to full; rise_minutes is capacity.json's.
  change 16 auto minor auto
  echo '{"rise_minutes": 30}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 --separate-stderr team-level tick
  assert_equal "$output" ""
  rm "$HOME/.config/agent-team/capacity.json"
  run_bin -0 --separate-stderr team-level tick
  [[ $output =~ ^"Resources: auto raised the team to full (90%) at "[0-9:]{5}": other programs use 8.0 GiB of 32.0 GiB and 2.0 of 12 cores; nothing needs to stow"$ ]]
  assert_equal "$(levels | tail -n 1)" '["full","auto"]'
}

@test "a kept line of an older team-level is left unposted" {
  mkdir -p "$HOME/.local/state/agent-team/level"
  echo '{"pending": [{"ts": "2026-01-01T00:00:00Z", "content": "Resources: auto lowered the team to minor"}]}' \
    >"$HOME/.local/state/agent-team/level/posted.json"
  change 30 auto full
  reading 1 16 2
  run_bin -0 --separate-stderr team-level tick
  assert_equal "$stderr" ""
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(levels | tail -n 1)" '["minor","auto"]'
}

@test "in manual mode tick changes no level and still applies the limits" {
  change 30 manual minor
  reading 1 25 2
  run_bin -0 --separate-stderr team-level tick
  assert_equal "$output" ""
  assert_equal "$(levels)" '["minor","Daniel"]'
  assert_equal "$(slice_calls | cut -d' ' -f1)" "CPUQuota=360%"
  assert_equal "$(stub_calls curl)" ""
  # With no record at all: manual full's limits, and still no record.
  rm "$RECORD"
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 --separate-stderr team-level tick
  [[ ! -e $RECORD ]]
  assert_equal "$(slice_calls | cut -d' ' -f1)" "CPUQuota=900%"
}

@test "with no reading of the last 15 minutes tick changes no level and says so" {
  change 60 auto full auto
  reading 20 25 2
  run_bin -0 --separate-stderr team-level tick
  assert_equal "$output" "no reading of the machine's load in the last 15 minutes, so auto keeps the team at full"
  assert_equal "$(wc -l <"$RECORD")" 1
  # The limits are still applied, from the newest reading.
  assert_equal "$(slice_calls | cut -d' ' -f1)" "CPUQuota=900%"
  # tick takes no reading itself: the heartbeat's capacity step does.
  assert_equal "$(wc -l <"$HOME/.local/state/agent-team/capacity/readings.jsonl")" 1
}

@test "tick refuses on a machine that does not hold the lease" {
  change 30 auto full
  reading 1 25 2
  make_machine laptop
  steal_lease laptop home-pc
  run_bin -1 team-level tick
  assert_contains "$output" "laptop holds the lease"
  assert_equal "$(wc -l <"$RECORD")" 1
}

# work_event <task> <kind> [<jq object of more fields>]: a ledger line of <task>, standing in for
# its writer.
work_event() {
  jq -cn --arg t "$1" --arg e "$2" "{ts: (now | floor | todate), task: \$t, event: \$e} + (${3:-{\}})" >>"$TEAM_HOME/ledger.jsonl"
}

# work_task <task> [<role>:<session>...]: <task> opened in Conventioner in the worktree ~/wt/<task>,
# and each worker launched in it.
work_task() {
  local spec
  work_event "$1" opened "{project: \"conventioner\", path: \"feature\", type: \"feat\", title: \"Work\",
    branch: \"feat/$1-work\", base: \"dev\", base_sha: \"abc1234\", worktree: \"$HOME/wt/$1\"}"
  for spec in "${@:2}"; do
    work_event "$1" launch "{role: \"${spec%%:*}\", session: \"${spec#*:}\", worktree: \"$HOME/wt/$1\", toolkits: [],
      project: \"conventioner\", branch: \"feat/$1-work\"}"
  done
}

# live_sessions_are <id> <name> <status>...: the sessions claude agents --json lists, each working
# in ~/wt/<its task>; claude stop <id> stops one (logged by the stub), and fails for an id named
# in $STUB_FIXTURES/stop-refused.
live_sessions_are() {
  local list=$STUB_FIXTURES/agents.json
  echo '[]' >"$list"
  while (($# >= 3)); do
    jq -c --arg id "$1" --arg name "$2" --arg status "$3" --arg cwd "$HOME/wt/${2%%-*}" \
      '. + [{pid: 4242, id: $id, name: $name, status: $status, cwd: $cwd, kind: "background",
             sessionId: "\($id)-1111-4222-8333-444455556666"}]' "$list" >"$list.new"
    mv "$list.new" "$list"
    shift 3
  done
  stub_script claude <<'SH'
case "$*" in
  'agents --json') cat "$STUB_FIXTURES/agents.json" ;;
  'stop '*) ! grep -qx "$2" "$STUB_FIXTURES/stop-refused" 2>/dev/null || { echo "cannot stop $2" >&2; exit 1; } ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 64 ;;
esac
SH
}

@test "a level change's acknowledgement ends with the tasks that must stow, or that nothing needs to" {
  reading 1 8 2
  work_task T7 builder:a1b2c3d4
  work_task T9 planner:b9b9b9b9
  live_sessions_are a1b2c3d4 T7-builder busy b9b9b9b9 T9-planner idle
  run_bin -0 team-level minor
  assert_equal "$output" "Resources: manual, minor (30%): 9.6 GiB and 3.6 cores for the team; 2.0 GiB reserved; load 0.5 per core; nothing needs to stow."
  # At none every task with a live worker stows, said in task number order.
  run_bin -0 team-level none
  assert_equal "$output" "Resources: manual, none (0%): 0.0 GiB and 0.0 cores for the team; 2.0 GiB reserved; load 0.5 per core; T7 and T9 stow."
  run_bin -0 team-level none
  assert_equal "${lines[1]}" "Resources: manual, none (0%): 0.0 GiB and 0.0 cores for the team; 2.0 GiB reserved; load 0.5 per core; T7 and T9 stow."
  # The automatic change's line names them too.
  change 30 auto full auto
  reading 0 25 2
  run_bin -0 team-level tick
  [[ ${lines[0]} =~ ^"Resources: auto lowered the team to none (0%) at "[0-9:]{5}": other programs use 25.0 GiB of 32.0 GiB and 2.0 of 12 cores; T7 and T9 stow"$ ]]
  assert_equal "$(stub_calls curl)" ""
  # A plan that fails leaves the record standing, said on stderr (the other programs now leave
  # minor 3 GiB).
  echo 'not json' >"$STUB_FIXTURES/agents.json"
  run_bin -0 --separate-stderr team-level minor
  assert_equal "$(levels | tail -n 1)" '["minor","Daniel"]'
  assert_equal "$output" "Resources: manual, minor (30%): 3.0 GiB and 3.6 cores for the team; 2.0 GiB reserved; load 0.5 per core; what must stow is unknown."
  assert_equal "$stderr" "team-level: the stow plan failed: team-capacity: cannot read the live session list (claude agents --json)"
}

@test "tick stops exactly the plan's finished sessions and idle stacks once over budget is confirmed, logging each" {
  # bin/ copied, its team-stack a stub that logs each call, so the stop is the call it gets.
  local code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code"
  copy_bin "$code/bin"
  rm -f "$code/bin/team-stack"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >>"$BATS_TEST_TMPDIR/team-stack.calls"' \
    '[[ ! -e $BATS_TEST_TMPDIR/team-stack.refuse ]] || { echo "team-stack: docker compose stop failed" >&2; exit 1; }' \
    >"$code/bin/team-stack"
  chmod +x "$code/bin/team-stack"
  # T7's reviewer and T9's planner are done; T7's builder is busy beside T7's stack, T9's builder
  # idle, so T9's stack has no busy session. Minor leaves 9.6 GiB; the work reserves 14.
  work_task T7 builder:a1b2c3d4 reviewer:r7r7r7r7
  work_event T7 "done" '{role: "reviewer", session: "r7r7r7r7"}'
  work_task T9 planner:p9p9p9p9 builder:b9b9b9b9
  work_event T9 "done" '{role: "planner", session: "p9p9p9p9"}'
  live_sessions_are a1b2c3d4 T7-builder busy r7r7r7r7 T7-reviewer idle p9p9p9p9 T9-planner idle b9b9b9b9 T9-builder idle
  local stacks tasks
  stacks=$(jq -cn --arg home "$HOME" '["T7", "T9"] | map({name: "conventioner-\(.[1:])", class: "team", task: ., project: "conventioner",
    worktree: "\($home)/wt/\(.)", kind: "dev", memory: (2 * 1073741824), cpu: 0, limits: (3 * 1073741824)})')
  tasks=$(jq -cn 'def s($id; $role; $g): {id: $id, role: $role, memory: ($g * 1073741824), cpu_seconds: 1};
    [{task: "T7", memory: 0, cpu: null, cpu_nsec: null, sessions: [s("a1b2c3d4"; "builder"; 4), s("r7r7r7r7"; "reviewer"; 1)], stacks: []},
     {task: "T9", memory: 0, cpu: null, cpu_nsec: null, sessions: [s("p9p9p9p9"; "planner"; 1), s("b9b9b9b9"; "builder"; 2)], stacks: []}]')
  change 60 manual minor
  # One reading over budget after one within it: nothing stops yet.
  reading 10 8 2
  STACKS=$stacks TASKS=$tasks reading 5 8 2
  run "$code/bin/team-level" tick
  assert_equal "$status" 0
  assert_equal "$output" ""
  assert_equal "$(stub_calls claude | jq -c 'select(.[0] == "stop")')" ""
  [[ ! -e $BATS_TEST_TMPDIR/team-stack.calls ]]

  # A second reading over it: the two finished sessions and T9's stack stop, nothing else.
  STACKS=$stacks TASKS=$tasks reading 0 8 2
  run "$code/bin/team-level" tick
  assert_equal "$status" 0
  assert_equal "$output" "stopped T7-reviewer r7r7r7r7, its work handed on, to bring the team under its budget at minor (30%): frees 1.0 GiB
stopped T9-planner p9p9p9p9, its work handed on, to bring the team under its budget at minor (30%): frees 1.0 GiB
stopped conventioner-9 of T9, no busy session in its worktree, to bring the team under its budget at minor (30%): frees 3.0 GiB"
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] == "stop") | .[1]')" "r7r7r7r7
p9p9p9p9"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/team-stack.calls")" "stop --worktree $HOME/wt/T9"

  # A stop that fails is said on stderr and fails the step; the others still stop.
  : >"$STUB_CALLS/claude.log"
  echo r7r7r7r7 >"$STUB_FIXTURES/stop-refused"
  touch "$BATS_TEST_TMPDIR/team-stack.refuse"
  run --separate-stderr "$code/bin/team-level" tick
  assert_equal "$status" 1
  assert_equal "$output" "stopped T9-planner p9p9p9p9, its work handed on, to bring the team under its budget at minor (30%): frees 1.0 GiB"
  assert_equal "$stderr" "team-level: could not stop T7-reviewer r7r7r7r7 (cannot stop r7r7r7r7)
team-level: could not stop conventioner-9 of T9 (team-stack: docker compose stop failed)"

  # Without the slice, tick never says so (apply and a change do), and a failed stop's reason
  # comes first, before the limits' own lines, so the heartbeat logs it.
  rm "$UNITS/agent-team.slice"
  docker_down
  run --separate-stderr "$code/bin/team-level" tick
  assert_equal "$status" 1
  assert_equal "${stderr%%$'\n'*}" "team-level: could not stop T7-reviewer r7r7r7r7 (cannot stop r7r7r7r7)"
  [[ $stderr != *"not installed"* ]]
  assert_contains "$stderr" "team-level: Docker does not answer, so no team container's CPU is held"
  # Nor on macOS.
  as_macos
  run --separate-stderr "$code/bin/team-level" tick
  assert_equal "$status" 1
  assert_equal "${stderr%%$'\n'*}" "team-level: could not stop T7-reviewer r7r7r7r7 (cannot stop r7r7r7r7)"
  [[ $stderr != *"macOS"* ]]
}

@test "a worker session's change of the level is refused, whatever its role; its status reads as today" {
  reading 1 8 2
  local word
  for word in full minor none manual auto apply tick; do worker_refused team-level "changes no resource level" "$word"; done
  worker_refused team-level "changes no resource level" minor --message 123
  [[ ! -e $RECORD ]]
  local form today
  for form in "status --json --stored" "status --stored" "status --json" ""; do
    # shellcheck disable=SC2086 # each form is its words
    run_bin -0 --separate-stderr team-level $form
    today=$output
    # shellcheck disable=SC2086
    AGENT_TEAM_ROLE=builder AGENT_TEAM_TASK=T7 run_bin -0 --separate-stderr team-level $form
    assert_equal "$output" "$today"
  done
  AGENT_TEAM_ROLE=coordinator run_bin -0 --separate-stderr team-level minor
  assert_equal "$(jq -c '[.mode, .level]' "$RECORD")" '["manual","minor"]'
}

@test "tick keeps the CPU allowance's record, which status reads and never writes" {
  local record=$HOME/.local/state/agent-team/level/allowance.json
  mkdir -p "$HOME/.config/agent-team"
  echo '{"base_cores": 4, "ceiling_cores": 8, "allowance_core_hours": 5}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 --separate-stderr team-capacity sample
  run_bin -0 --separate-stderr team-capacity status --json
  jq -e '.allowance.left == 2.5' <<<"$output" >/dev/null
  [[ ! -e $record ]]
  run_bin -0 --separate-stderr team-level tick
  jq -e '.schema == "allowance/1" and .left == 2.5 and .shrink == 1 and (.at | fromdateiso8601) > now - 600' \
    "$record" >/dev/null
}

# A counter's cgroup <path> under the sandbox's cgroup root, at <cpu seconds>: cpu_counter <path>
# <seconds>
cpu_counter() {
  mkdir -p "$TEAM_CGROUP_ROOT$1"
  printf 'usage_usec %s\nuser_usec 0\n' "$(($2 * 1000000))" >"$TEAM_CGROUP_ROOT$1/cpu.stat"
}

# The workers' slice's CPU, the team container's and teamd's unit's, each in CPU seconds:
# counted_cpu <workers> <container> <teamd>
counted_cpu() {
  local teamd
  teamd=$(user_cgroup agent-team-teamd.service)
  cpu_counter "/sys/fs/cgroup$(user_cgroup agent-team.slice)" "$1"
  cpu_counter /sys/fs/cgroup/system.slice/docker-aaa.scope "$2"
  cpu_counter "/sys/fs/cgroup$teamd" "$3"
  echo "$teamd" >"$HOME/.fake-systemd/agent-team-teamd.service.ControlGroup"
}

# Decision 4's machine: a base of 4 cores, a ceiling of 9 and an allowance of 5 core-hours, a team
# container in a control group of its own and teamd's unit, every counter at 0, and the reading
# that says what to count.
burst_machine() {
  mkdir -p "$HOME/.config/agent-team"
  echo '{"base_cores": 4, "ceiling_cores": 9, "allowance_core_hours": 5}' >"$HOME/.config/agent-team/capacity.json"
  docker_state containers 'map(if .Name == "/conventioner-2-backend-1" then .State.Pid = 501 else . end)'
  printf '501\t1\t1024\t0\t\t/system.slice/docker-aaa.scope\n' >>"$TEAM_READING_PROCS"
  counted_cpu 0 0 0
  run_bin -0 --separate-stderr team-capacity sample
}

# The quota the last tick set, and applied.json's, is <percent> and up to 5 more: an hour-old record
# is a few seconds older by the time tick reads it, so the mean use it works out is a little lower:
# assert_quota <percent>
assert_quota() {
  local set
  set=$(slice_calls | grep -o 'CPUQuota=[0-9]*%' | tr -dc 0-9)
  if ((set < $1 || set > $1 + 5)); then
    echo "CPUQuota=$set%, expected $1% to $(($1 + 5))%"
    return 1
  fi
  assert_equal "$(jq '.cpu_quota_percent' "$HOME/.local/state/agent-team/level/applied.json")" "$set"
}

# The allowance's record of an hour ago, with <left> core-hours and every counter at 0:
# hour_old_record <left> [<filter>]
hour_old_record() {
  mkdir -p "$HOME/.local/state/agent-team/level"
  jq -cn --argjson left "$1" '{schema: "allowance/1", at: (now - 3600 | floor | todate), left: $left, shrink: 1,
    limited: null, burst: null,
    counters: {workers: 0, teamd: 0, "container:/system.slice/docker-aaa.scope": 0}} | '"${2:-.}" \
    >"$HOME/.local/state/agent-team/level/allowance.json"
}

@test "tick holds the workers to the ceiling with allowance and to the base without, less the containers and the coordinator's side" {
  burst_machine
  # An hour of one core of containers' and half of one of teamd's since the record.
  hour_old_record 1
  counted_cpu 0 3600 1800
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 --separate-stderr team-level tick
  assert_quota 750
  assert_contains "$(update_calls)" "update --cpus 9 "
  assert_equal "$(jq '.cpus' "$HOME/.local/state/agent-team/level/applied.json")" 9
  # The same hour with six more core-hours of the workers', which empties it.
  hour_old_record 0.2
  counted_cpu 21600 3600 1800
  : >"$STUB_CALLS/systemctl.log"
  : >"$STUB_CALLS/docker.log"
  run_bin -0 --separate-stderr team-level tick
  assert_quota 250
  assert_contains "$(update_calls)" "update --cpus 4 "
  assert_equal "$(jq '.cpus' "$HOME/.local/state/agent-team/level/applied.json")" 4
}

@test "tick leaves the workers min_cores when containers use the whole limit, and holds no container under it" {
  burst_machine
  jq '.min_cores = 5' "$HOME/.config/agent-team/capacity.json" >"$BATS_TEST_TMPDIR/capacity.json"
  cp "$BATS_TEST_TMPDIR/capacity.json" "$HOME/.config/agent-team/capacity.json"
  # An hour in which containers that wake up use nine cores, of a ceiling of nine.
  hour_old_record 4
  counted_cpu 0 32400 0
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 --separate-stderr team-level tick
  # The allowance paid for it, so the limit is the base, under min_cores: 5 for each.
  assert_equal "$(slice_calls | grep -o 'CPUQuota=[0-9]*%')" "CPUQuota=500%"
  assert_contains "$(update_calls)" "update --cpus 5 "
  assert_equal "$(jq -c '[.cpu_quota_percent, .cpus]' "$HOME/.local/state/agent-team/level/applied.json")" '[500,5]'
}

@test "tick takes containers that woke since the last look off the workers' quota and charges them to the allowance" {
  burst_machine
  hour_old_record 2
  counted_cpu 0 0 0
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 --separate-stderr team-level tick
  assert_quota 900
  # The containers wake up, at six cores for the hour up to the next look.
  local record=$HOME/.local/state/agent-team/level/allowance.json before
  jq '.at = (now - 3600 | floor | todate)' "$record" >"$record.new" && mv "$record.new" "$record"
  before=$(jq '.left' "$record")
  counted_cpu 0 21600 0
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 --separate-stderr team-level tick
  assert_quota 300
  # Six core-hours used and the base's four filled in.
  assert_equal "$(jq --argjson before "$before" '$before - .left | . * 10 | round / 10' "$record")" 2
}

@test "check passes the quota tick set with allowance and without, and warns on one it did not set" {
  burst_machine
  local quota="agent-team.slice's CPU quota"
  hour_old_record 1
  run_bin -0 --separate-stderr team-level tick
  run_bin team-capacity check
  [[ $output != *"$quota"* ]]
  hour_old_record 0.2
  counted_cpu 21600 3600 1800
  run_bin -0 --separate-stderr team-level tick
  run_bin team-capacity check
  [[ $output != *"$quota"* ]]
  systemctl --user set-property --runtime agent-team.slice CPUQuota=50%
  run_bin team-capacity check
  assert_contains "$output" "$quota is 50%, not the level's "
}

@test "tick holds the workers to the base while the host limits the machine, whatever is left of the allowance" {
  local record=$HOME/.local/state/agent-team/level/allowance.json
  burst_machine
  hour_old_record 5 '.limited = .at'
  counted_cpu 21600 3600 1800
  run_bin -0 --separate-stderr team-level tick
  assert_quota 250
  jq -e '.limited != null and .left > 1 and .burst.on and .burst.base_since != null' "$record" >/dev/null
}

@test "tick sets the quota before the allowance's record says the limit is the ceiling again" {
  burst_machine
  # A spent allowance that the hour since fills back in.
  hour_old_record 0 '.burst = {on: false, base_since: .at, base_seconds: 0}'
  # The record as it stands when the quota is set.
  mv "$STUB_FIXTURES/systemctl.sh" "$STUB_FIXTURES/systemctl.real.sh"
  stub_script systemctl <<'SH'
[[ ${2:-} != set-property ]] || cp "$HOME/.local/state/agent-team/level/allowance.json" "$HOME/record-at-set.json"
source "$STUB_FIXTURES/systemctl.real.sh"
SH
  run_bin -0 --separate-stderr team-level tick
  assert_quota 900
  assert_equal "$(jq '.burst.on' "$HOME/record-at-set.json")" false
  assert_equal "$(jq '.burst.on' "$HOME/.local/state/agent-team/level/allowance.json")" true
}

@test "tick keeps the limit that admission and the slowed line read at the base until the quota is set" {
  local record=$HOME/.local/state/agent-team/level/allowance.json since
  burst_machine
  # A spent allowance that the hour since fills back in, and a user manager that is down.
  hour_old_record 0 '.burst = {on: false, base_since: .at, base_seconds: 0}'
  since=$(jq -r .burst.base_since "$record")
  touch "$HOME/.fake-systemd/down"
  run_bin -1 --separate-stderr team-level tick
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq '.cores.ceiling' <<<"$output")" false
  assert_equal "$(jq -r .burst.base_since "$record")" "$since"
  # A second look that cannot set it holds the same.
  run_bin -1 --separate-stderr team-level tick
  assert_equal "$(jq -r .burst.base_since "$record")" "$since"
  # Once it is set, the limit is the ceiling again.
  rm "$HOME/.fake-systemd/down"
  run_bin -0 --separate-stderr team-level tick
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq '.cores.ceiling' <<<"$output")" true
  assert_equal "$(jq '.burst.base_since' "$record")" null
}

@test "tick holds new work to the base it works out though the quota cannot be set after the ceiling" {
  burst_machine
  # An allowance the look finds spent, after a record at the ceiling, and a user manager down.
  hour_old_record -0.1 '.at = (now | floor | todate) | .burst = {on: true}'
  touch "$HOME/.fake-systemd/down"
  run_bin -1 --separate-stderr team-level tick
  run_bin -0 --separate-stderr team-capacity load --json
  assert_equal "$(jq -r .why <<<"$output")" allowance
}

@test "tick keeps the base after the host's limit lifts until the quota is set" {
  local record=$HOME/.local/state/agent-team/level/allowance.json since
  local readings=$HOME/.local/state/agent-team/capacity/readings.jsonl
  burst_machine
  # A limit of an hour ago, and half an hour of readings with no steal time, which lifts it.
  hour_old_record 5 '.limited = .at | .burst = {on: true, base_since: .at, base_seconds: 0}'
  since=$(jq -r .burst.base_since "$record")
  jq -c 'range(1800; -1; -300) as $ago | .at = (now - $ago | floor | todate)
    | .cpu = {cpus: 12, seconds: 300, team: 0, stacks: 0, others: 0, steal: 0, busy: 1, idle: 0}' "$readings" >"$readings.new"
  mv "$readings.new" "$readings"
  touch "$HOME/.fake-systemd/down"
  run_bin -1 --separate-stderr team-level tick
  assert_equal "$(jq '.limited' "$record")" null
  run_bin -0 --separate-stderr team-capacity status --json
  assert_equal "$(jq '.cores.ceiling' <<<"$output")" false
  assert_equal "$(jq -r .burst.base_since "$record")" "$since"
  # A run that starts now is slowed by the limit the slice holds, and its last line says whose.
  assert_equal "$(jq -Rs -L "$REPO_ROOT/bin/lib" 'include "capacity"; include "stack"; host_limited_since(now + 60)' "$record")" true
}

@test "tick says a quota it cannot set and still writes the allowance's record" {
  burst_machine
  hour_old_record 1
  local record=$HOME/.local/state/agent-team/level/allowance.json before
  before=$(jq -r .at "$record")
  touch "$HOME/.fake-systemd/down"
  run_bin -1 --separate-stderr team-level tick
  assert_contains "$stderr" "team-level: could not set agent-team.slice's limits (systemctl --user set-property: Failed to connect to user scope bus"
  [[ $(jq -r .at "$record") != "$before" ]]
}

# Whether the run's command holds: run_holds <dir>
run_holds() { [[ -e $1/held ]]; }

@test "a run live as the allowance empties runs on under the base tick sets, and ends with its own status, signalled by nobody" {
  local dir=$BATS_TEST_TMPDIR
  burst_machine
  hour_old_record 1
  run_bin -0 --separate-stderr team-level tick
  assert_quota 900
  # The run's command marks that it holds and any signal it gets, and ends with 7 once released.
  # shellcheck disable=SC2016 # expanded by the run's bash
  "$REPO_ROOT/bin/team-heavy" run --wait 0 -- bash -c 'trap "echo >>\"$0/signalled\"" INT TERM HUP
    touch "$0/held"
    for _ in {1..600}; do [[ ! -e $0/release ]] || exit 7; sleep 0.1; done
    exit 9' "$dir" 2>"$dir/run.err" 3>&- &
  local run=$! status=0
  wait_for_condition --alive "$run" 30 "the run's command to start" run_holds "$dir"
  # The hour that empties it.
  hour_old_record 0.2
  counted_cpu 21600 3600 1800
  : >"$STUB_CALLS/systemctl.log"
  run_bin -0 --separate-stderr team-level tick
  assert_quota 250
  [[ $(slice_calls) != *kill* && $(cat "$STUB_CALLS/systemctl.log") != *" stop "* ]]
  # Long enough under the base for a whole second of it.
  sleep 1.1
  touch "$dir/release"
  wait "$run" || status=$?
  assert_equal "$status" 7
  [[ ! -e $dir/signalled ]]
  assert_equal "$(tail -n 1 "$dir/run.err")" "team-heavy: this run was slowed for 1 of its 1 minute, since the allowance was empty: a time limit in it may be what failed, so run it again before you read it as a broken test"
}
