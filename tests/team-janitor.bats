#!/usr/bin/env bats
# team-janitor: the daily reap, report and alerts, on the stub docker (tests/helpers/docker.bash),
# whose fixture machine the reaper finds three stacks to remove on (a team stack whose worktree is
# gone and two expired gate stacks), and curl stubbed, so a test shows the janitor reaches no
# Discord: its alerts are the posted digest's to list (bin/team-digest).

load helpers/common
load helpers/docker

setup() {
  sandbox
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  stack_project shop
  docker_stub "$STACK_WORKTREE"
  reap_machine
  mkdir -p "$HOME/.config/agent-team"
  echo home-pc >"$HOME/.config/agent-team/machine"
  JANITOR=$HOME/.local/state/agent-team/janitor
  TODAY=$(date +%F)
  REPORT=$JANITOR/$TODAY.md
}

# Fail when any docker call of the test pruned: every removal names its object.
teardown() {
  if [[ -n ${DOCKER_STATE:-} ]] && docker_calls | grep -E '(system|volume|image|network|builder|buildx|container) prune'; then
    echo "a docker call pruned" >&2
    return 1
  fi
}

# The section <title> of the report <file> (default the day's): its lines between its heading
# and the next, without the blank lines.
section() {
  awk -v title="## $1" '$0 == title { on = 1; next } /^## / { on = 0 } on && NF' "${2:-$REPORT}"
}

# The report's section headings, in order.
headings() {
  grep '^## ' "${1:-$REPORT}"
}

# A disk with <gb> GB free of the stub df's 1024 GB (999999999 1024-byte blocks).
disk_free_gb() {
  machine_disk_free $(($1 * 1000000000 / 1024))
}

# Add an admission wait of <minutes> that ended <ago> minutes ago to waits.jsonl.
wait_for() {
  mkdir -p "$HOME/.local/state/agent-team/stacks"
  jq -cn --argjson m "$1" --argjson ago "$2" '{start: (now - ($ago + $m) * 60 | floor | todate),
    end: (now - $ago * 60 | floor | todate), project: "shop-1", task: "T22", admitted: true, reasons: ["6 of 6 stacks running (stack_cap 6)"]}' \
    >>"$HOME/.local/state/agent-team/stacks/waits.jsonl"
}

@test "team-janitor answers --help with its header and refuses a malformed command line" {
  run_bin -0 team-janitor --help
  assert_contains "$output" "Usage: team-janitor [--dry-run]"
  run_bin -2 --separate-stderr team-janitor --apply
  assert_equal "$stderr" "team-janitor: usage: team-janitor [--dry-run]"
  assert_equal "$(docker_calls)" ""
}

# Every removal names its object, so no team script prunes (sops/docker.md).
@test "team-janitor runs no prune command" {
  if grep -nE 'docker[^|;&]*(system|volume|image|network|builder|buildx|container) prune' "$REPO_ROOT/bin/team-janitor"; then
    echo "bin/team-janitor prunes" >&2
    return 1
  fi
}

@test "with no alert, the janitor reaps, writes the day's report with every section, alerts first, prints its summary and posts nothing" {
  run_bin -0 --separate-stderr team-janitor
  assert_equal "$stderr" ""
  local gone=$HOME/.treehouse/Conventioner-d4c77a/4/Conventioner
  # The reaper ran for real, with this team home.
  docker_calls | grep -qx 'compose -p nmtest-1895520 down -v --remove-orphans'
  assert_equal "$(headings)" "## Alerts
## Disk
## Docker's totals
## Stacks
## Removed
## Kept as not the team's"
  assert_equal "$(head -n 1 "$REPORT")" "# Docker on home-pc, $TODAY"
  [[ $(sed -n 3p "$REPORT") =~ ^Written\ by\ team-janitor\ at\ [0-9]{2}:[0-9]{2},\ after\ team-stack\ reap\ --apply\.$ ]]
  assert_equal "$(section Alerts)" "None."
  assert_equal "$(section Disk)" "214.7 GB free and 102.4 GB used of 1.0 TB (21.0% free), on the file system of /var/lib/docker."
  assert_equal "$(section "Docker's totals" | head -n 3)" "| Type | Count | Active | Size | Reclaimable |
| - | - | - | - | - |
| Images | 7 | 3 | 3.903GB | 1.862GB (47%) |"
  [[ $(section "Docker's totals" | sed -n 4p) == '| Containers | '* ]]
  [[ $(section "Docker's totals" | sed -n 5p) == '| Local Volumes | '* ]]
  # The stacks left after the reap, running and stopped, with class, task, kind, age and memory.
  local stacks
  stacks=$(section Stacks)
  assert_equal "$(sed -n 1,2p <<<"$stacks")" "| Project | Status | Class | Task | Kind | Age | Memory |
| - | - | - | - | - | - | - |"
  [[ $(sed -n 3p <<<"$stacks") =~ ^\|\ conventioner\ \|\ exited\(2\)\ \|\ unowned\ \|\ -\ \|\ -\ \|\ [0-9]+[smhd]\ \|\ -\ \|$ ]]
  [[ $(sed -n 4p <<<"$stacks") =~ ^\|\ conventioner-2\ \|\ running\(2\)\ \|\ team\ \|\ T7\ \|\ dev\ \|\ [0-9]+[smhd]\ \|\ 599.8\ MiB\ \|$ ]]
  [[ $(sed -n 5p <<<"$stacks") == '| conventioner-3 | running(1) | unowned |'* ]]
  assert_equal "$(wc -l <<<"$stacks")" 5
  local removed
  removed=$(section Removed)
  assert_equal "$(sed -n 1p <<<"$removed")" "- stack conventioner-4 (team, 0 B): its worktree $gone is gone; its logs in $HOME/.local/state/agent-team/stacks/logs/conventioner-4-$TODAY"
  assert_equal "$(sed -n 2,3p <<<"$removed")" "- stack nmtest-12822 (gate, 0 B): it has no expires and its newest object was created at 2026-10-21T08:00:00Z, over 2 hours ago
- stack nmtest-1895520 (gate, 509.1 MB): it expired at 2026-10-24T12:55:00Z"
  assert_equal "$(sed -n 4p <<<"$removed")" "Removed 3 objects, 509.1 MB: 1 team stack (0 B), 2 gate stacks (509.1 MB); kept 14 objects that are not the team's, 4.7 GB."
  [[ $(section "Kept as not the team's" | head -n 1) =~ ^-\ stack\ conventioner\ \(unowned,\ 1.5\ GB,\ [0-9]+[smhd]\ old\)$ ]]
  assert_equal "$(section "Kept as not the team's" | wc -l)" 14
  # One paragraph on stdout, alerts first.
  assert_equal "${#lines[@]}" 1
  assert_equal "$output" "No alerts. Removed 3 objects, 509.1 MB: 1 team stack (0 B), 2 gate stacks (509.1 MB); kept 14 objects that are not the team's, 4.7 GB. Disk: 214.7 GB free of 1.0 TB (21.0%). Stacks: 2 running, 1 stopped. Report: ~/.local/state/agent-team/janitor/$TODAY.md."
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(ls "$JANITOR")" "$TODAY.md"
}

@test "free disk under 50 GB or under 15% is an alert, kept in the day's report and posted nowhere" {
  disk_free_gb 40
  run_bin -0 --separate-stderr team-janitor
  assert_equal "$stderr" ""
  local alert="disk: 40.0 GB free of 1.0 TB (3.9%) on the file system of /var/lib/docker, under 15% or 50 GB"
  assert_equal "$(section Alerts)" "- $alert"
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(ls "$JANITOR")" "$TODAY.md"
  [[ $output == "1 alert: $alert. Removed 3 objects"* ]]
  # Over 50 GB but under 15% of the disk is an alert too.
  disk_free_gb 120
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- disk: 120.0 GB free of 1.0 TB (11.7%) on the file system of /var/lib/docker, under 15% or 50 GB"
}

# The disk record of the last team-janitor disk run, as the disk alert reads its Rust part:
# disk_record <kb> <worktree> <largest kb> <seconds ago>; <worktree> is made a directory.
disk_record() {
  mkdir -p "$2"
  jq -n --arg at "$(date -u -d "@$(($(date +%s) - $4))" +%FT%TZ)" --argjson kb "$1" --arg worktree "$2" --argjson largest "$3" \
    '{schema: "team-disk/1", at: $at, ok: true,
      rust: {kb: $kb, cap_kb: 41943040, worktrees: 2, largest: {worktree: $worktree, kb: $largest},
        trimmed_today: {dirs: 0, kb: 0}, over_cap_said: null}}' >"$JANITOR/disk.json"
}

@test "a disk alert names Rust build output when it is a tenth of the used space, in the worktree that holds the most" {
  # On macOS the alert's directory is the home directory, which the fixture worktrees share a
  # device with; the stub df's used space is 102.4 GB.
  as_macos
  disk_free_gb 40
  local alert="disk: 40.0 GB free of 1.0 TB (3.9%) on the file system of $HOME, under 15% or 50 GB"
  local worktree=$HOME/projects/rusty/.claude/worktrees/1
  # No record: the alert as it was.
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- $alert"
  mkdir -p "$JANITOR"
  # A tenth of the used space and the worktree on the disk's device: the clause.
  disk_record 20000000 "$worktree" 15000000 60
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- $alert; Rust build output holds 20.5 GB of it, the most in $worktree (15.4 GB); team-janitor disk trims it past its cap"
  [[ $output == *"1 alert: $alert; Rust build output holds 20.5 GB of it"* ]]
  # Exactly a tenth is enough.
  disk_record 10000000 "$worktree" 9000000 60
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- $alert; Rust build output holds 10.2 GB of it, the most in $worktree (9.2 GB); team-janitor disk trims it past its cap"
  # A record 25 hours old, a total under a tenth, a worktree on another device (/proc's), a null
  # total and no largest worktree: the alert as it was.
  disk_record 20000000 "$worktree" 15000000 $((25 * 3600))
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- $alert"
  disk_record 9999999 "$worktree" 9000000 60
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- $alert"
  disk_record 20000000 /proc 15000000 60
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- $alert"
  jq '.rust.kb = null' "$JANITOR/disk.json" >"$JANITOR/disk.new" && mv "$JANITOR/disk.new" "$JANITOR/disk.json"
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- $alert"
  jq '.rust.kb = 20000000 | .rust.largest = null' "$JANITOR/disk.json" >"$JANITOR/disk.new" && mv "$JANITOR/disk.new" "$JANITOR/disk.json"
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- $alert"
  # Plenty of room is no alert, Rust output or not.
  disk_record 20000000 "$worktree" 15000000 60
  disk_free_gb 400
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "None."
}

@test "on macOS the disk is the home directory's, where Docker Desktop keeps its disk image" {
  as_macos
  disk_free_gb 40
  run_bin -0 team-janitor
  [[ $(section Disk) == *"on the file system of $HOME." ]]
  [[ $(section Alerts) == *"on the file system of $HOME, under 15% or 50 GB" ]]
}

@test "a container killed for memory in the last 24 hours is an alert, naming it and when" {
  docker_event oom conventioner-2-backend-1 3600
  docker_event oom conventioner-3-backend-1 $((25 * 3600))
  docker_event die conventioner-2-mongodb-1 60
  run_bin -0 team-janitor
  local at
  at=$(date -d "@$(jq -r '.[0].time' "$DOCKER_STATE/events.json")" +%H:%M)
  local alert="oom: 1 container killed for memory in the last 24 hours: conventioner-2-backend-1 at $at"
  assert_equal "$(section Alerts)" "- $alert"
  assert_equal "$(stub_calls curl)" ""
  # The last 24 hours, by the clock.
  local since until
  read -r since until < <(docker_calls | sed -n -E 's/^events --since ([0-9]+) --until ([0-9]+) --filter event=oom --format json$/\1 \2/p')
  assert_equal "$((until - since))" 86400
}

@test "the memory-kill alert's time is Daniel's wall time, and the UTC time with UTC after it when zone.json is bad" {
  docker_event oom conventioner-2-backend-1 3600
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-janitor
  local epoch
  epoch=$(jq -r '.[0].time' "$DOCKER_STATE/events.json")
  assert_equal "$(section Alerts)" "- oom: 1 container killed for memory in the last 24 hours: conventioner-2-backend-1 at $(TZ=Pacific/Kiritimati date -d "@$epoch" +%H:%M)"
  [[ $(TZ=Pacific/Kiritimati date -d "@$epoch" +%H:%M) != "$(date -d "@$epoch" +%H:%M)" ]]
  printf 'not json\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- oom: 1 container killed for memory in the last 24 hours: conventioner-2-backend-1 at $(TZ=UTC date -d "@$epoch" +%H:%M) UTC"
}

@test "admission waits adding up to more than an hour in the last 24 hours are an alert; an hour or less is not" {
  wait_for 40 30
  wait_for 20 600
  wait_for 120 $((25 * 60))
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "None."
  # A wait that began before the last 24 hours counts only its part inside them.
  wait_for 120 $((24 * 60 - 5))
  run_bin -0 team-janitor
  assert_equal "$(section Alerts)" "- waits: stacks waited 65 minutes for room in the last 24 hours, over an hour (3 waits, 0 not admitted)"
}

@test "a failed removal is an alert, with Docker's reason as it gave it, the others still made, and the run exits 1" {
  # A backslash in the reason reaches the report unescaped.
  docker_fail 'compose down' 'Error response from daemon: removal of container nmtest-12822-backend-1 is already in progress on \\.\pipe\docker_engine'
  run_bin -1 --separate-stderr team-janitor
  local alert='removal: 3 removals failed: stack conventioner-4 (team, 0 B): docker compose down of conventioner-4 failed: Error response from daemon: removal of container nmtest-12822-backend-1 is already in progress on \\.\pipe\docker_engine'

  [[ $(section Alerts) == "- $alert; "* ]]
  assert_equal "$(section Removed | grep -c '^- could not remove ')" 3
  assert_equal "$(section Removed | tail -n 1)" "Removed nothing; 3 removals failed; kept 14 objects that are not the team's, 4.7 GB."
  assert_equal "$(stub_calls curl)" ""
  assert_contains "$stderr" "team-stack: could not remove stack conventioner-4 (team, 0 B): docker compose down of conventioner-4 failed"
  [[ $output == "1 alert: $alert; "* ]]
}

@test "a reaper that fails says why in the report, and a part of the report that cannot be read says why too, exit 1" {
  docker_fail 'system df' "Error response from daemon: a disk usage operation is already running"
  run_bin -1 --separate-stderr team-janitor
  local reason="Error response from daemon: a disk usage operation is already running"
  assert_equal "$(section Removed)" "The reaper failed: docker system df failed: $reason."
  assert_equal "$(section "Kept as not the team's")" "None."
  assert_equal "$(section "Docker's totals")" "Could not be read: docker system df: $reason."
  # The rest is still reported.
  [[ $(section Stacks | sed -n 3p) == '| conventioner | '* ]]
  assert_equal "$stderr" "team-stack: docker system df failed: $reason"
  [[ $output == "No alerts. The reaper failed: docker system df failed: $reason. Disk: "* ]]
}

@test "a second run on the same day replaces the day's report with every alert it finds, posting none" {
  disk_free_gb 40
  run_bin -0 team-janitor
  docker_event oom conventioner-2-backend-1 60
  run_bin -0 team-janitor
  assert_equal "$(ls "$JANITOR")" "$TODAY.md"
  assert_equal "$(section Alerts | sed -E 's/^(- [a-z]+): .*/\1/')" "- disk
- oom"
  # The second run's reaper found nothing left to remove.
  assert_equal "$(section Removed)" "Nothing to remove; kept 14 objects that are not the team's, 4.7 GB."
  assert_equal "$(stub_calls curl)" ""
}

@test "Docker not answering is in the report and the summary, nothing posted, exit 1" {
  disk_free_gb 40
  docker_down
  run_bin -1 --separate-stderr team-janitor
  local reason="Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?"
  assert_equal "$(section Alerts)" "- Docker does not answer ($reason), so nothing was reaped and nothing of Docker is reported"
  assert_equal "$(headings)" "## Alerts"
  assert_equal "$output" "Docker does not answer ($reason), so nothing was reaped and nothing of Docker is reported. Report: ~/.local/state/agent-team/janitor/$TODAY.md."
  assert_equal "$stderr" "team-janitor: Docker does not answer: $reason"
  assert_equal "$(stub_calls curl)" ""
}

@test "--dry-run runs the reaper's dry run and writes the day's dry-run report beside the real one" {
  run_bin -0 team-janitor
  local real
  real=$(cat "$REPORT")
  : >"$STUB_CALLS/docker.log"
  # Back to the fixture's machine, so the dry run has stacks to remove.
  docker_stub "$STACK_WORKTREE"
  reap_machine
  disk_free_gb 40
  run_bin -0 team-janitor --dry-run
  local dry=$JANITOR/$TODAY-dry-run.md
  assert_equal "$(head -n 1 "$dry")" "# Docker on home-pc, $TODAY (dry run)"
  [[ $(sed -n 3p "$dry") == *", after team-stack reap --dry-run, which removed nothing." ]]
  assert_equal "$(headings "$dry")" "## Alerts
## Disk
## Docker's totals
## Stacks
## Would remove
## Kept as not the team's"
  [[ $(section Alerts "$dry") == "- disk: "*"under 15% or 50 GB" ]]
  assert_equal "$(section 'Would remove' "$dry" | tail -n 1)" "Would remove 3 objects, 509.1 MB: 1 team stack (0 B), 2 gate stacks (509.1 MB); kept 14 objects that are not the team's, 4.7 GB."
  [[ $output == "1 alert: disk: "*". Would remove 3 objects, "*"Report: ~/.local/state/agent-team/janitor/$TODAY-dry-run.md." ]]
  # Nothing removed, the real report untouched.
  if docker_calls | grep -E '^(compose -p [^ ]+ (down|stop)|volume rm|image rm|network rm)'; then return 1; fi
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(cat "$REPORT")" "$real"
}
