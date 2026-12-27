#!/usr/bin/env bats
# team-stack's network changes and the heavy-run lock, on the stub docker
# (tests/helpers/docker.bash):
# a step that makes or removes a stack's Docker network adds or deletes an address on the host,
# which fails every request a browser on the machine has in flight (net::ERR_NETWORK_CHANGED),
# so it takes the machine's heavy-run lock, ~/.local/state/agent-team/heavy.lock (the sandbox's),
# and a heavy run holding it makes it wait (up) or leave the network for the sweep (a takedown).
# The stub logs each compose call with the lock's holder line while one holds it (heavy).

load helpers/common
load helpers/docker

setup() {
  sandbox
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  stack_project shop
  docker_stub "$STACK_WORKTREE"
  capacity_room $((16 * 1073741824))
  stacks_stand
  HEAVY_LOCK=$HOME/.local/state/agent-team/heavy.lock
  mkdir -p "${HEAVY_LOCK%/*}" "$HOME/.config/agent-team"
  # The sweep reads the live session list while a team stack runs: one busy session in every
  # running team stack's worktree, so it stops none.
  stub_reply claude "$(jq -c --arg wt "$STACK_WORKTREE" '[.[] | .Config.Labels["io.github.chanjdaniel.team.worktree"] // empty
    | select(. != "")] + [$wt] | unique | map({pid: 4242, cwd: ., kind: "background", startedAt: 1761098400000,
      sessionId: "5e55a0b1-1111-4222-8333-444455556666", name: "T7-builder", status: "busy", id: "5e55a0b1", state: null})' \
    "$DOCKER_STATE/containers.json")"
}

teardown() {
  if [[ -n ${HEAVY_PID:-} ]]; then kill "$HEAVY_PID" 2>/dev/null || true; fi
  if [[ -n ${QUEUED_PID:-} ]]; then kill "$QUEUED_PID" 2>/dev/null || true; fi
}

PROJECT=stackfix-shop-1
NETWORK=${PROJECT}_default
HEAVY_LINE='tests/run (pid 4242, T9) since 2026-11-23 09:00:00 +0000'
QUEUED_LINE='tests/run (pid 4343, T10) since 2026-11-23 09:05:00 +0000'

# The ledger opens <task> in the fixture project with the fixture's worktree.
open_task() {
  jq -cn --arg t "$1" --arg wt "$STACK_WORKTREE" '{ts: "2026-11-23T09:00:00Z", task: $t, event: "opened",
    project: "shop", path: "bug", type: "fix", title: "A task", branch: "work", base: "main",
    base_sha: "0000000", worktree: $wt}' >>"$TEAM_HOME/ledger.jsonl"
}

# A heavy run holds the lock, as team-heavy run does, its holder line HEAVY_LINE. HEAVY_PID is the
# one process that holds it (a sleep that took the lock on its own descriptor), so ending it lets
# the lock go; teardown ends it.
hold_heavy() {
  printf '%s\n' "$HEAVY_LINE" >"$HEAVY_LOCK"
  bash -c 'exec 9>>"$1" && flock -x 9 && exec sleep 600' hold "$HEAVY_LOCK" 3>&- &
  HEAVY_PID=$!
  local i
  for ((i = 0; i < 100; i++)); do
    ! flock -n -s "$HEAVY_LOCK" true || { sleep 0.05; continue; }
    return 0
  done
  echo "hold_heavy: the lock was never taken" >&2
  return 1
}

# The heavy run ends.
end_heavy() {
  kill "$HEAVY_PID"
  wait "$HEAVY_PID" 2>/dev/null || true
  HEAVY_PID=''
}

# Whether the lock's holder line is a team-stack up's: an up took the lock, and holds it or held it.
up_took_lock() {
  [[ $(<"$HEAVY_LOCK") == "team-stack up (pid "* ]]
}

# A second heavy run queues for the lock behind a waiting up. It asks for the lock, and waits for
# it as team-heavy run does, only once the up has taken it: flock wakes its waiters in no set
# order, so one asking sooner could start before the up and show nothing. With the lock it writes
# its holder line QUEUED_LINE, then the compose calls made by then into queued.calls, and holds
# the lock. QUEUED_PID is the one process that holds it; teardown ends it.
queue_heavy() {
  (
    exec 9>>"$HEAVY_LOCK"
    wait_for_condition 60 "an up to take the heavy-run lock" up_took_lock || exit 1
    flock -x 9
    printf '%s\n' "$QUEUED_LINE" >"$HEAVY_LOCK"
    compose_locks >"$BATS_TEST_TMPDIR/queued.part"
    mv "$BATS_TEST_TMPDIR/queued.part" "$BATS_TEST_TMPDIR/queued.calls"
    exec sleep 600
  ) 3>&- &
  QUEUED_PID=$!
}

# The task's stack up, the heavy run ended only once up says it waits for it, however slow the
# machine. Fails unless up exits 0, and sets output and stderr as run does.
up_past_heavy() {
  guard_sandbox
  "$REPO_ROOT/bin/team-stack" up --worktree "$STACK_WORKTREE" --no-seed \
    >"$BATS_TEST_TMPDIR/past.out" 2>"$BATS_TEST_TMPDIR/past.err" 3>&- &
  local up=$! i rc=0
  for ((i = 0; i < 1200; i++)); do
    ! grep -q 'waiting up to' "$BATS_TEST_TMPDIR/past.err" || break
    kill -0 "$up" 2>/dev/null || break
    sleep 0.05
  done
  end_heavy
  wait "$up" || rc=$?
  output=$(<"$BATS_TEST_TMPDIR/past.out")
  stderr=$(<"$BATS_TEST_TMPDIR/past.err")
  assert_equal "$rc" 0
}

# The compose calls made, one "<call without -f> | <holder line or free>" per line.
compose_locks() {
  docker_compose_env | jq -r '"\(.call | sub(" -f [^ ]+"; "")) | \(.heavy // "free")"'
}

# The names of the fixture stack's objects left, one per line: containers, volumes, networks.
stack_left() {
  jq -r --arg p "$PROJECT" '.[] | select(.Config.Labels["com.docker.compose.project"] == $p) | .Name' "$DOCKER_STATE/containers.json"
  jq -r --arg p "$PROJECT" '.[] | select(.Labels["com.docker.compose.project"] == $p) | .Name' "$DOCKER_STATE/volumes.json"
  jq -r --arg p "$PROJECT" '.[] | select(.Labels["com.docker.compose.project"] == $p) | .Name' "$DOCKER_STATE/networks.json"
}

# The fixture stack's anonymous volume, the one its web container mounts at /cache.
stack_anonymous() {
  jq -r --arg name "/$PROJECT-web-1" '.[] | select(.Name == $name) | .Mounts[] | select(.Destination == "/cache") | .Name' \
    "$DOCKER_STATE/containers.json"
}

@test "up makes a new stack's network with the heavy-run lock held, and lets it go before it starts the stack" {
  open_task T22
  run_bin -0 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  local calls
  calls=$(compose_locks)
  assert_equal "$(wc -l <<<"$calls")" 3
  assert_equal "$(sed -n 1p <<<"$calls")" "compose config --format json | free"
  [[ $(sed -n 2p <<<"$calls") =~ ^compose\ up\ --no-start\ \|\ team-stack\ up\ \(pid\ [0-9]+,\ $PROJECT\)\ since\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9:]{8}\ [+-][0-9]{4}$ ]]
  assert_equal "$(sed -n 3p <<<"$calls")" "compose up -d --wait | free"
  assert_equal "$output" "team-stack: $PROJECT is up for T22, not seeded: --no-seed"
  # The holder line is not team-heavy's own form, so team-heavy stop never takes its pid for a
  # run's.
  run_bin -0 team-heavy stop
  assert_equal "$output" "nothing to stop"
}

@test "an up of the task's running or stopped stack, its network there, takes no lock and waits for no heavy run" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  hold_heavy
  local before
  before=$(docker_compose_env | wc -l)
  run_bin -0 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  run_bin -0 team-stack stop --worktree "$STACK_WORKTREE"
  run_bin -0 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  assert_equal "$stderr" ""
  assert_equal "$(compose_locks | tail -n "+$((before + 1))" | grep -c -- '--no-start' || true)" 0
  [[ $(jq -r --arg n "/$PROJECT-web-1" '.[] | select(.Name == $n) | .State.Running' "$DOCKER_STATE/containers.json") == true ]]
}

@test "up of a new stack waits while a heavy run holds the lock, saying once for whom, and starts it when the run ends" {
  open_task T22
  printf '{"wait_minutes": 1}\n' >"$HOME/.config/agent-team/stack.json"
  hold_heavy
  up_past_heavy
  assert_equal "$stderr" "team-stack: waiting up to 1 minutes for the heavy-run lock, held by $HEAVY_LINE, before $PROJECT's network is made: a network made or removed while a heavy run's browser loads a page fails its requests (net::ERR_NETWORK_CHANGED)"
  assert_equal "$output" "team-stack: $PROJECT is up for T22, not seeded: --no-seed"
  [[ $(compose_locks | sed -n 2p) == "compose up --no-start | team-stack up (pid "* ]]
}

@test "up of a new stack exits 75 naming the holder when the heavy run outlasts wait_minutes, and makes nothing" {
  open_task T22
  printf '{"wait_minutes": 0.03}\n' >"$HOME/.config/agent-team/stack.json"
  hold_heavy
  run_bin -75 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  assert_contains "$stderr" "team-stack: the heavy-run lock is still held by $HEAVY_LINE after 0.03 minutes, so team-stack up stops before $PROJECT's network is made; run it again once the heavy run ends"
  assert_equal "$(compose_locks)" "compose config --format json | $HEAVY_LINE"
  assert_equal "$(stack_left)" ""
  # It waited before its admission, so it made none.
  assert_equal "$(jq -c '.[]' "$HOME/.local/state/agent-team/capacity/admitted.json" 2>/dev/null || true)" ""
}

@test "a heavy run queued on the lock behind a waiting stack does not start before that stack's network is made" {
  open_task T22
  printf '{"wait_minutes": 1}\n' >"$HOME/.config/agent-team/stack.json"
  hold_heavy
  queue_heavy
  # The queued run holds the lock from when it gets it until this test ends, so an up that gave
  # its turn away would wait for it and exit 75.
  up_past_heavy
  assert_equal "$output" "team-stack: $PROJECT is up for T22, not seeded: --no-seed"
  wait_for_condition 60 "the queued heavy run to take the lock" test -e "$BATS_TEST_TMPDIR/queued.calls"
  [[ $(sed -n 2p "$BATS_TEST_TMPDIR/queued.calls") == "compose up --no-start | team-stack up (pid "* ]]
  assert_equal "$(<"$HEAVY_LOCK")" "$QUEUED_LINE"
}

@test "a stack with room for itself but for no heavy run beside it keeps its turn too: its own hold of the lock counts as no heavy run" {
  open_task T22
  printf '{"wait_minutes": 1}\n' >"$HOME/.config/agent-team/stack.json"
  # Room for the stack's 0.1 GiB, and not for a heavy run's 5 GiB: an admission that counted the
  # up's own hold as a heavy run would refuse it, and the queued run would take its turn.
  capacity_room $((2 * 1073741824))
  hold_heavy
  queue_heavy
  up_past_heavy
  assert_equal "$output" "team-stack: $PROJECT is up for T22, not seeded: --no-seed"
  wait_for_condition 60 "the queued heavy run to take the lock" test -e "$BATS_TEST_TMPDIR/queued.calls"
  [[ $(sed -n 2p "$BATS_TEST_TMPDIR/queued.calls") == "compose up --no-start | team-stack up (pid "* ]]
  assert_equal "$(<"$HEAVY_LOCK")" "$QUEUED_LINE"
}

@test "an up waiting for the heavy run before its network is made holds no admission lock, so an up of a stopped stack with its network goes on" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  run_bin -0 team-stack stop --worktree "$STACK_WORKTREE"
  # A wait that the other up, below, ends well within, however slow the machine.
  printf '{"wait_minutes": 2}\n' >"$HOME/.config/agent-team/stack.json"
  hold_heavy
  # A new instance's up waits for the run.
  guard_sandbox
  "$REPO_ROOT/bin/team-stack" up --worktree "$STACK_WORKTREE" --instance a --no-seed \
    >"$BATS_TEST_TMPDIR/a.out" 2>"$BATS_TEST_TMPDIR/a.err" 3>&- &
  local waiting=$! i rc=0
  for ((i = 0; i < 1200; i++)); do
    ! grep -q 'waiting up to' "$BATS_TEST_TMPDIR/a.err" || break
    sleep 0.05
  done
  assert_contains "$(cat "$BATS_TEST_TMPDIR/a.err")" "before $PROJECT-a's network is made"
  # The stopped stack, whose network is there, is up while the other up still waits, saying
  # nothing of a wait of its own. Had the other held the admission lock, this one would have
  # ended only after it.
  run_bin -0 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  kill -0 "$waiting"
  assert_equal "$stderr" ""
  assert_equal "$output" "team-stack: $PROJECT is up for T22, not seeded: --no-seed"
  # The heavy run ends, and the waiting up goes on.
  end_heavy
  wait "$waiting" || rc=$?
  assert_equal "$rc" 0
  assert_equal "$(cat "$BATS_TEST_TMPDIR/a.out")" "team-stack: $PROJECT-a is up for T22, not seeded: --no-seed"
}

@test "a heavy run that starts while a new stack's up waits for room sends it back to the heavy wait, its admission let go" {
  open_task T22
  printf '{"wait_minutes": 1}\n' >"$HOME/.config/agent-team/stack.json"
  capacity_room $((16 * 1073741824)) none
  guard_sandbox
  TEAM_STACK_RECHECK_SECONDS=1 "$REPO_ROOT/bin/team-stack" up --worktree "$STACK_WORKTREE" --no-seed \
    >"$BATS_TEST_TMPDIR/up.out" 2>"$BATS_TEST_TMPDIR/up.err" 3>&- &
  local up=$! i rc=0
  for ((i = 0; i < 200; i++)); do
    ! grep -q 'no room for' "$BATS_TEST_TMPDIR/up.err" || break
    sleep 0.05
  done
  # A heavy run starts, then the level gives room: the up is admitted, finds the lock taken, and
  # waits.
  hold_heavy
  capacity_room $((16 * 1073741824)) full
  for ((i = 0; i < 200; i++)); do
    ! grep -q 'for the heavy-run lock' "$BATS_TEST_TMPDIR/up.err" || break
    sleep 0.05
  done
  assert_contains "$(cat "$BATS_TEST_TMPDIR/up.err")" "team-stack: waiting up to 1 minutes for the heavy-run lock, held by $HEAVY_LINE, before $PROJECT's network is made"
  assert_equal "$(jq -c '.[]' "$HOME/.local/state/agent-team/capacity/admitted.json" 2>/dev/null || true)" ""
  assert_equal "$(compose_locks | grep -c -- '--no-start' || true)" 0
  end_heavy
  wait "$up" || rc=$?
  assert_equal "$rc" 0
  assert_equal "$(cat "$BATS_TEST_TMPDIR/up.out")" "team-stack: $PROJECT is up for T22, not seeded: --no-seed"
  [[ $(compose_locks | grep -- '--no-start') == "compose up --no-start | team-stack up (pid "* ]]
}

@test "up waits for the heavy run before it takes down another task's stack, and takes it down under the lock" {
  (cd "$STACK_WORKTREE" && TEAM_OWNER=agent-team TEAM_TASK=T7 TEAM_KIND=dev TEAM_WORKTREE="$STACK_WORKTREE" TEAM_EXPIRES='' \
    TH_DIR="$STACK_WORKTREE" scripts/compose.sh up -d --wait) >/dev/null
  open_task T22
  printf '{"wait_minutes": 0.03}\n' >"$HOME/.config/agent-team/stack.json"
  hold_heavy
  run_bin -75 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  # T7's stack is untouched.
  [[ $(jq -r --arg n "/$PROJECT-web-1" '.[] | select(.Name == $n) | .Config.Labels["io.github.chanjdaniel.team.task"]' "$DOCKER_STATE/containers.json") == T7 ]]
  end_heavy
  run_bin -0 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  assert_equal "$(compose_locks | grep -E '^compose -p .* down|--no-start' | sed -E 's/\(pid [0-9]+/(pid <pid>/; s/ since .*//')" \
    "compose -p $PROJECT down -v --remove-orphans | team-stack up (pid <pid>, $PROJECT)
compose up --no-start | team-stack up (pid <pid>, $PROJECT)"
}

@test "a heavy run queued behind an up that takes another task's stack down first does not start before the new stack's network is made" {
  (cd "$STACK_WORKTREE" && TEAM_OWNER=agent-team TEAM_TASK=T7 TEAM_KIND=dev TEAM_WORKTREE="$STACK_WORKTREE" TEAM_EXPIRES='' \
    TH_DIR="$STACK_WORKTREE" scripts/compose.sh up -d --wait) >/dev/null
  open_task T22
  printf '{"wait_minutes": 1}\n' >"$HOME/.config/agent-team/stack.json"
  hold_heavy
  queue_heavy
  # The queued run holds the lock from when it gets it until this test ends, so an up that let
  # the lock go after its takedown would wait for it and exit 75, T7's stack gone and none made.
  up_past_heavy
  assert_equal "$output" "team-stack: $PROJECT is up for T22, not seeded: --no-seed"
  wait_for_condition 60 "the queued heavy run to take the lock" test -e "$BATS_TEST_TMPDIR/queued.calls"
  assert_equal "$(grep -E '^compose -p .* down|--no-start' "$BATS_TEST_TMPDIR/queued.calls" | sed -E 's/\(pid [0-9]+/(pid <pid>/; s/ since .*//')" \
    "compose -p $PROJECT down -v --remove-orphans | team-stack up (pid <pid>, $PROJECT)
compose up --no-start | team-stack up (pid <pid>, $PROJECT)"
  assert_equal "$(<"$HEAVY_LOCK")" "$QUEUED_LINE"
}

@test "an up that takes another task's stack down and has no network of its own to make lets the heavy-run lock go before the stack starts" {
  (cd "$STACK_WORKTREE" && TEAM_OWNER=agent-team TEAM_TASK=T7 TEAM_KIND=dev TEAM_WORKTREE="$STACK_WORKTREE" TEAM_EXPIRES='' \
    TH_DIR="$STACK_WORKTREE" scripts/compose.sh up -d --wait) >/dev/null
  open_task T22
  stack_external_network
  run_bin -0 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  # The first up is T7's own, above.
  assert_equal "$(compose_locks | grep -E '^compose -p .* down|^compose up' | sed -E 's/\(pid [0-9]+/(pid <pid>/; s/ since .*//')" \
    "compose up -d --wait | free
compose -p $PROJECT down -v --remove-orphans | team-stack up (pid <pid>, $PROJECT)
compose up -d --wait | free"
}

@test "down with the lock free takes it for compose down, which removes the network" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  run_bin -0 --separate-stderr team-stack down --worktree "$STACK_WORKTREE"
  assert_equal "$stderr" ""
  [[ $(compose_locks | tail -n 1) =~ ^compose\ -p\ $PROJECT\ down\ -v\ --remove-orphans\ \|\ team-stack\ down\ \(pid\ [0-9]+,\ $PROJECT\)\ since\  ]]
  assert_equal "$(stack_left)" ""
}

@test "down while a heavy run holds the lock removes the containers and volumes now and leaves the network for the sweep" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  local anonymous id
  anonymous=$(stack_anonymous)
  id=$(jq -r --arg n "/$PROJECT-web-1" '.[] | select(.Name == $n) | .Id' "$DOCKER_STATE/containers.json")
  hold_heavy
  run_bin -0 --separate-stderr team-stack down --worktree "$STACK_WORKTREE"
  assert_equal "$output" "team-stack: $PROJECT is removed, its logs in $STACK_WORKTREE/.scratch/task/stack-logs"
  assert_equal "$stderr" "team-stack: $PROJECT's network $NETWORK is left for team-stack sweep to remove once the heavy-run lock is free: it is held by $HEAVY_LINE, and a network removed now would fail that run's browser requests (net::ERR_NETWORK_CHANGED)"
  assert_equal "$(docker_calls | grep -E '^compose -p [^ ]+ down' || true)" ""
  assert_contains "$(docker_calls)" "rm --force --volumes $id"
  assert_contains "$(docker_calls)" "volume rm ${PROJECT}_data"
  assert_equal "$(stack_left)" "$NETWORK"
  assert_equal "$(jq -r --arg n "$anonymous" '.[] | select(.Name == $n) | .Name' "$DOCKER_STATE/volumes.json")" ""
  # Its record is gone, as after any down.
  [[ ! -e $HOME/.local/state/agent-team/stacks/$PROJECT.json ]]
}

@test "down while only a reader's shared lock holds the heavy-run lock waits for it, and removes the network with compose down" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  # A reader (team-heavy status) holds it shared for 2 seconds.
  bash -c 'exec 9<"$1" && flock -s 9 && exec sleep 2' reader "$HEAVY_LOCK" 3>&- &
  local reader=$! i
  for ((i = 0; i < 100; i++)); do
    ! flock -n -x "$HEAVY_LOCK" true || { sleep 0.05; continue; }
    break
  done
  run -1 flock -n -x "$HEAVY_LOCK" true
  run_bin -0 --separate-stderr team-stack down --worktree "$STACK_WORKTREE"
  assert_equal "$stderr" ""
  [[ $(compose_locks | tail -n 1) =~ ^compose\ -p\ $PROJECT\ down\ -v\ --remove-orphans\ \|\ team-stack\ down\ \(pid\ [0-9]+,\ $PROJECT\)\ since\  ]]
  assert_equal "$(stack_left)" ""
  wait "$reader" || true
}

@test "down's takedown of the worktree's instances while a heavy run holds the lock leaves each instance's network for the sweep" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --instance a --no-seed
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  hold_heavy
  run_bin -0 --separate-stderr team-stack down --worktree "$STACK_WORKTREE"
  assert_contains "$output" "team-stack: $PROJECT-a is removed, its logs in $STACK_WORKTREE/.scratch/task/stack-logs"
  assert_contains "$stderr" "team-stack: $PROJECT-a's network $PROJECT-a_default is left for team-stack sweep to remove once the heavy-run lock is free"
  assert_equal "$(docker_calls | grep -E '^compose -p [^ ]+ down' || true)" ""
  assert_equal "$(jq -r --arg p "$PROJECT-a" '.[] | select(.Config.Labels["com.docker.compose.project"] == $p) | .Name' "$DOCKER_STATE/containers.json")" ""
  assert_equal "$(jq -r '.[] | "\(.project) \(.name)"' "$HOME/.local/state/agent-team/stacks/networks-left.json" | LC_ALL=C sort)" \
    "$PROJECT $NETWORK
$PROJECT-a $PROJECT-a_default"
}

@test "an up of the task's stopped stack whose network Docker lacks makes it with the heavy-run lock, waiting for a heavy run first" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  run_bin -0 team-stack stop --worktree "$STACK_WORKTREE"
  docker_state networks --arg n "$NETWORK" 'map(select(.Name != $n))'
  printf '{"wait_minutes": 1}\n' >"$HOME/.config/agent-team/stack.json"
  hold_heavy
  local before
  before=$(docker_compose_env | wc -l)
  up_past_heavy
  assert_equal "$stderr" "team-stack: waiting up to 1 minutes for the heavy-run lock, held by $HEAVY_LINE, before $PROJECT's network is made: a network made or removed while a heavy run's browser loads a page fails its requests (net::ERR_NETWORK_CHANGED)"
  [[ $(compose_locks | tail -n "+$((before + 1))" | grep -- '--no-start') == "compose up --no-start | team-stack up (pid "* ]]
}

@test "under a heavy run (TEAM_HEAVY_HELD) up and down take no lock: the run holds it" {
  open_task T22
  hold_heavy
  TEAM_HEAVY_HELD=1 run_bin -0 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  assert_equal "$stderr" ""
  TEAM_HEAVY_HELD=1 run_bin -0 --separate-stderr team-stack down --worktree "$STACK_WORKTREE"
  assert_equal "$stderr" ""
  # Every call saw the run's own holder line.
  assert_equal "$(compose_locks | grep -E 'no-start|down' | sed 's/.* | //' | sort -u)" "$HEAVY_LINE"
  assert_equal "$(stack_left)" ""
}

@test "an up of the task's stack whose network a down left makes its stack on that network" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  hold_heavy
  run_bin -0 team-stack down --worktree "$STACK_WORKTREE"
  end_heavy
  run_bin -0 --separate-stderr team-stack up --worktree "$STACK_WORKTREE" --no-seed
  [[ $(jq -r --arg n "/$PROJECT-web-1" '.[] | select(.Name == $n) | .State.Running' "$DOCKER_STATE/containers.json") == true ]]
  assert_equal "$(jq -r --arg n "$NETWORK" '[.[] | select(.Name == $n)] | length' "$DOCKER_STATE/networks.json")" 1
}

@test "sweep removes a team stack's network no container uses once the heavy run ends, logging the line, and leaves it while one runs" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  hold_heavy
  run_bin -0 team-stack down --worktree "$STACK_WORKTREE"
  run_bin -0 --separate-stderr team-stack sweep
  assert_equal "$output" ""
  assert_equal "$stderr" ""
  assert_equal "$(stack_left)" "$NETWORK"
  end_heavy
  run_bin -0 --separate-stderr team-stack sweep
  assert_equal "$stderr" ""
  [[ $output =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z\ removed\ network\ $NETWORK\ of\ $PROJECT:\ no\ container\ uses\ it$ ]]
  assert_equal "$(cat "$HOME/.local/state/agent-team/stacks/sweep.log")" "$output"
  assert_equal "$(stack_left)" ""
  assert_contains "$(docker_calls)" "network rm"
  assert_equal "$(jq -c . "$HOME/.local/state/agent-team/stacks/networks-left.json")" "[]"
}

@test "sweep removes only the networks a takedown left: never a team network nobody left, and not one a stack took up again" {
  # A team network of a Compose project no container uses, which no takedown left.
  docker_state networks '. + [{Name: "stackfix-old-1_default", Id: ("d" * 64), Created: "2026-10-24T09:00:00.000000000+00:00",
    Scope: "local", Driver: "bridge", Labels: {"com.docker.compose.network": "default", "com.docker.compose.project": "stackfix-old-1",
      "io.github.chanjdaniel.team.owner": "agent-team", "io.github.chanjdaniel.team.task": "T23", "io.github.chanjdaniel.team.kind": "dev"}}]'
  run_bin -0 --separate-stderr team-stack sweep
  assert_equal "$output$stderr" ""
  assert_equal "$(docker_calls | grep -c '^network rm' || true)" 0
  # The task's stack taken down during a heavy run, then up again on its network.
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  hold_heavy
  run_bin -0 team-stack down --worktree "$STACK_WORKTREE"
  end_heavy
  assert_equal "$(jq -r '.[].name' "$HOME/.local/state/agent-team/stacks/networks-left.json")" "$NETWORK"
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  run_bin -0 --separate-stderr team-stack sweep
  assert_equal "$output$stderr" ""
  assert_equal "$(docker_calls | grep -c '^network rm' || true)" 0
  assert_equal "$(jq -c . "$HOME/.local/state/agent-team/stacks/networks-left.json")" "[]"
  assert_equal "$(jq -r '[.[] | select(.Name == "stackfix-old-1_default" or .Name == $n)] | length' --arg n "$NETWORK" "$DOCKER_STATE/networks.json")" 2
}

# The machine's stored readings, written anew: one a minute for the last 35 minutes, the fixture's
# running gate stack nmtest-1895520 idle in each, as team-capacity sample stores them.
idle_gate_readings() {
  local dir=$HOME/.local/state/agent-team/capacity ago
  mkdir -p "$dir"
  : >"$dir/readings.jsonl"
  for ((ago = 35; ago >= 0; ago--)); do
    jq -cn --argjson ago "$ago" --arg wt "$HOME/.no-mistakes/worktrees/01KQ3V2M8Z/Conventioner" '
      (32 * 1073741824) as $total
      | {at: (now - $ago * 60 | floor | todate), os: "linux", docker: true,
         memory: {total: $total, available: (16 * 1073741824), team: 0, others: (12 * 1073741824)}, cpu: null,
         systemd: true, sessions: true, tasks: [], heavy: null, gate: {running: false, memory: 0, cpu_seconds: 0},
         stacks: [{name: "nmtest-1895520", class: "gate", task: null, project: null, worktree: $wt, kind: "gate",
           memory: 315621376, cpu: 0.0012, limits: 536870912, in_use: false}]}' >>"$dir/readings.jsonl"
  done
}

@test "sweep's removal of an idle gate stack while a heavy run holds the lock leaves its network listed, and a later sweep removes it" {
  local gate=nmtest-1895520 network=nmtest-1895520_conventioner_network
  idle_gate_readings
  hold_heavy
  run_bin -0 --separate-stderr team-stack sweep
  assert_contains "$output" "removed gate stack $gate: no process in use in it"
  assert_contains "$stderr" "team-stack: $gate's network $network is left for team-stack sweep to remove once the heavy-run lock is free"
  assert_equal "$(jq -r '.[] | "\(.project) \(.name)"' "$HOME/.local/state/agent-team/stacks/networks-left.json")" "$gate $network"
  assert_equal "$(jq -r --arg n "$network" '[.[] | select(.Name == $n)] | length' "$DOCKER_STATE/networks.json")" 1
  end_heavy
  run_bin -0 --separate-stderr team-stack sweep
  assert_equal "$stderr" ""
  [[ $output =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z\ removed\ network\ $network\ of\ $gate:\ no\ container\ uses\ it$ ]]
  assert_equal "$(jq -r --arg n "$network" '[.[] | select(.Name == $n)] | length' "$DOCKER_STATE/networks.json")" 0
  assert_equal "$(jq -c . "$HOME/.local/state/agent-team/stacks/networks-left.json")" "[]"
}

@test "sweep leaves a leftover stack that is down to its network while a heavy run holds the lock, and the next sweep removes it" {
  local gate=nmtest-1895520 network=nmtest-1895520_conventioner_network
  docker_state containers 'map(select(.Config.Labels["com.docker.compose.project"] != $p))' --arg p "$gate"
  docker_state volumes 'map(select(.Labels["com.docker.compose.project"] != $p))' --arg p "$gate"
  rmdir "$GATE_RUN"
  hold_heavy
  run_bin -0 --separate-stderr team-stack sweep
  assert_equal "$output$stderr" ""
  assert_equal "$(jq -r --arg n "$network" '[.[] | select(.Name == $n)] | length' "$DOCKER_STATE/networks.json")" 1
  end_heavy
  run_bin -0 --separate-stderr team-stack sweep
  assert_equal "$stderr" ""
  assert_contains "$output" "removed gate stack $gate: its worktree $GATE_RUN is gone, its test data removed"
  assert_equal "$(jq -r --arg n "$network" '[.[] | select(.Name == $n)] | length' "$DOCKER_STATE/networks.json")" 0
}

@test "sweep removes a leftover stack's containers while a heavy run holds the lock, and its network on the next sweep" {
  local gate=nmtest-1895520 network=nmtest-1895520_conventioner_network
  rmdir "$GATE_RUN"
  hold_heavy
  run_bin -0 --separate-stderr team-stack sweep
  assert_contains "$stderr" "network $network is left for team-stack sweep to remove once the heavy-run lock is free"
  assert_contains "$output" "removed gate stack $gate: its worktree $GATE_RUN is gone, its test data removed"
  assert_equal "$(jq -r --arg p "$gate" '[.[] | select(.Config.Labels["com.docker.compose.project"] == $p)] | length' \
    "$DOCKER_STATE/containers.json")" 0
  assert_equal "$(jq -r --arg n "$network" '[.[] | select(.Name == $n)] | length' "$DOCKER_STATE/networks.json")" 1
  end_heavy
  run_bin -0 --separate-stderr team-stack sweep
  assert_equal "$stderr" ""
  assert_contains "$output" "$network"
  assert_equal "$(jq -r --arg n "$network" '[.[] | select(.Name == $n)] | length' "$DOCKER_STATE/networks.json")" 0
}

@test "a network removal the sweep cannot make is named on stderr, and the sweep exits 1" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  hold_heavy
  run_bin -0 team-stack down --worktree "$STACK_WORKTREE"
  end_heavy
  docker_refuse "$(jq -r --arg n "$NETWORK" '.[] | select(.Name == $n) | .Id' "$DOCKER_STATE/networks.json")" "Error response from daemon: it would not go"
  run_bin -1 --separate-stderr team-stack sweep
  assert_equal "$stderr" "team-stack: could not remove network $NETWORK of $PROJECT: Error response from daemon: it would not go"
  assert_equal "$output" ""
  # It stays on the list for the next sweep.
  assert_equal "$(jq -r '.[].name' "$HOME/.local/state/agent-team/stacks/networks-left.json")" "$NETWORK"
}

@test "reap --apply leaves a team network while a heavy run holds the lock, neither removed nor failed, and removes it after" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  hold_heavy
  run_bin -0 team-stack down --worktree "$STACK_WORKTREE"
  TEAM_STACK_REAP_PROJECTS=$PROJECT run_bin -0 --separate-stderr team-stack reap --apply
  assert_contains "$output" "left network $NETWORK (team): no container uses it; a heavy run holds the heavy-run lock ($HEAVY_LINE), so a later reap --apply removes it once the run ends"
  assert_contains "$output" "team-stack: nothing to remove"
  assert_equal "$(stack_left)" "$NETWORK"
  end_heavy
  TEAM_STACK_REAP_PROJECTS=$PROJECT run_bin -0 team-stack reap --apply
  assert_contains "$output" "removed network $NETWORK (team): no container uses it"
  assert_equal "$(stack_left)" ""
}

@test "the reaper's removal of a team stack while a heavy run holds the lock leaves only its network" {
  open_task T22
  run_bin -0 team-stack up --worktree "$STACK_WORKTREE" --no-seed
  jq -cn '{ts: "2026-11-23T10:00:00Z", task: "T22", event: "closed"}' >>"$TEAM_HOME/ledger.jsonl"
  hold_heavy
  TEAM_STACK_REAP_PROJECTS=$PROJECT run_bin -0 --separate-stderr team-stack reap --apply
  assert_contains "$output" "removed stack $PROJECT (team"
  assert_contains "$stderr" "team-stack: $PROJECT's network $NETWORK is left for team-stack sweep to remove once the heavy-run lock is free"
  assert_equal "$(stack_left)" "$NETWORK"
}
