#!/usr/bin/env bats
# team queue list: the room for one more task, read from team-capacity plan --json (the file
# --plan names, else its own run) and team-capacity costs --json, both a stub here, then the
# summary with each root the queue waits on, then the view's ranked sections; --json's team-queue/2
# object, its roots, its problems and its queue-ready, queue and queue check findings, which the
# sweep appends.

load helpers/common

GIB=1073741824

setup() {
  sandbox
  mkdir -p "$TEAM_HOME/tasks"
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[proj]
repo = "owner/proj"
path = "projects/proj"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
design_watch = true

[proj.pool]
provider = "git"
slots = ["slots/proj/1"]
TOML
  printf '# Current items\n' >"$TEAM_HOME/tasks/current.md"
  make_team_home >/dev/null
  # team queue list runs team-capacity beside the launcher, so the test's own code checkout has the
  # logging stub in its place, answering from the plan and costs below.
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/code
  mkdir -p "$CODE_CHECKOUT"
  copy_bin "$CODE_CHECKOUT/bin"
  cp -R "$REPO_ROOT/settings" "$CODE_CHECKOUT/"
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team-capacity"
  stub_script team-capacity <<'SH'
case $1 in
  plan) [[ ! -f $STUB_FIXTURES/plan.err ]] || { print_file "$STUB_FIXTURES/plan.err" >&2; exit 1; }
    print_file "$STUB_FIXTURES/plan.json" ;;
  costs) [[ ! -f $STUB_FIXTURES/costs.err ]] || { print_file "$STUB_FIXTURES/costs.err" >&2; exit 1; }
    print_file "$STUB_FIXTURES/costs.json" ;;
  *) exit 9 ;;
esac
SH
  plan
  costs
  TODAY=$(date -u +%F)
  YESTERDAY=$(date -u -d yesterday +%F)
}

# The plan team-capacity plan --json prints: at full (90%), 16.9 GiB budget, 5.2 GiB reserved,
# nothing over, stowed or refused, changed by the jq update given: plan [<update>]
plan() {
  jq -cn --argjson gib "$GIB" '{schema: "team-capacity-plan/1", mode: "manual", level: "full", share: 0.9,
      budget: (16.9 * $gib | round), reserved: (5.2 * $gib | round), over: false, confirmed: false,
      stop_sessions: [], stop_stacks: [], stow: [], resume: [], launch: []} | '"${1:-.}" >"$STUB_FIXTURES/plan.json"
}

# The costs team-capacity costs --json prints, a builder needing 1.7 GiB, changed by the jq update
# given: costs [<update>]
costs() {
  jq -cn --argjson gib "$GIB" '{schema: "team-capacity-costs/1", costs: [
      {kind: "session:planner", estimate_bytes: (0.5 * $gib | round), source: "seed", samples: 0, range: null, says: "x"},
      {kind: "session:builder", estimate_bytes: (1.7 * $gib | round), source: "learned", samples: 7, range: null, says: "x"}]}
    | '"${1:-.}" >"$STUB_FIXTURES/costs.json"
}

# Propose <id> of <project> and approve it by the coordinator, so it is ready unless its options
# make it wait: item <id> <project> <priority> <size> <summary> [<team queue propose option>]...
item() {
  printf '# %s\n' "$1" >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose "$1" --project "$2" --summary "$5" --body "$BATS_TEST_TMPDIR/body.md" \
    --priority "$3" --size "$4" "${@:6}"
  run_bin -0 team queue approve "$1" --by coordinator --reason "a test's"
}

# An approved proposal of project proj: ready <id> <priority> <size> <summary> [<option>]...
ready() {
  item "$1" proj "${@:2}"
}

# Change <id>'s fields with team queue amend: amended <id> <option>...
amended() {
  run_bin -0 team queue amend "$@"
}

# Append one event of <task> to the ledger at <ts>, then stop the test's teamd so the next call
# reads it: list_event <task> <event> <ts> [<jq object>]
list_event() {
  jq -cn --arg task "$1" --arg event "$2" --arg ts "$3" '{ts: $ts, task: $task, event: $event} + '"${4:-{\}}" \
    >>"$TEAM_HOME/ledger.jsonl"
  teamd_test_stop
}

# list --json's object, run from the test's code checkout as run_bin runs it, its stdout alone.
listed() {
  guard_sandbox && "$CODE_CHECKOUT/bin/team" queue list --json
}

# The room's says, from list --json.
says() {
  listed | jq -r .room.says
}

@test "the room fits only when the level, the budget, the stowed and refused work and the opened tasks allow it" {
  run_bin -0 team queue list --json
  assert_equal "$(jq -c .room <<<"$output")" \
    '{"fits":true,"says":"room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"}'
  plan '.level = "none" | .share = 0 | .budget = 0'
  run_bin -0 team queue list --json
  assert_equal "$(jq -c .room <<<"$output")" '{"fits":false,"says":"no room: the level is none"}'
  plan '.over = true | .reserved = .budget * 2'
  assert_equal "$(says)" "no room: over budget"
  plan '.resume = [{task: "T171", stowed: "2026-11-13T01:00:00Z", roles: ["builder"], needs: 1, fits: true, hold: null}]
    | .launch = [{task: "T5", refused: "2026-11-13T00:00:00Z", roles: ["reviewer"], needs: 1, fits: true, hold: null}]'
  assert_equal "$(says)" "no room: T171 waits to resume"
  plan '.launch = [{task: "T5", refused: "2026-11-13T00:00:00Z", roles: ["reviewer"], needs: 1, fits: false, hold: null}]'
  assert_equal "$(says)" "no room: T5 waits to launch"
  # Stowed or refused work something holds will not be relaunched, so it takes no room first.
  plan '.resume = [{task: "T9", stowed: "2026-11-13T01:00:00Z", roles: ["builder"], needs: 1, fits: true, hold: "held: Daniel'"'"'s hold"},
      {task: "T171", stowed: "2026-11-13T02:00:00Z", roles: ["builder"], needs: 1, fits: true, hold: null}]
    | .launch = [{task: "T5", refused: "2026-11-13T00:00:00Z", roles: ["reviewer"], needs: 1, fits: true, hold: "unanswered ask a1: which?"}]'
  assert_equal "$(says)" "no room: T171 waits to resume"
  plan '.resume = [{task: "T9", stowed: "2026-11-13T01:00:00Z", roles: ["builder"], needs: 1, fits: true, hold: "held: Daniel'"'"'s hold"}]
    | .launch = [{task: "T5", refused: "2026-11-13T00:00:00Z", roles: ["reviewer"], needs: 1, fits: true, hold: "unanswered ask a1: which?"},
      {task: "T6", refused: "2026-11-13T00:00:00Z", roles: ["reviewer"], needs: 1, fits: true, hold: null}]'
  assert_equal "$(says)" "no room: T6 waits to launch"
  plan '.resume = [{task: "T9", stowed: "2026-11-13T01:00:00Z", roles: ["builder"], needs: 1, fits: true, hold: "held: Daniel'"'"'s hold"}]
    | .launch = [{task: "T5", refused: "2026-11-13T00:00:00Z", roles: ["reviewer"], needs: 1, fits: true, hold: "unanswered ask a1: which?"}]'
  assert_equal "$(says)" "room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  plan '.level = "minor" | .share = 0.3 | .budget = (9.2 * '"$GIB"' | round) | .reserved = (8.3 * '"$GIB"' | round)'
  assert_equal "$(says)" "no room: 0.9 GiB free at minor (30%), a builder needs 1.7 GiB"
  # A plan within budget can reserve above it, the room kept for a heavy run: none is free.
  plan '.reserved = .budget + (0.3 * '"$GIB"' | round)'
  assert_equal "$(says)" "no room: 0.0 GiB free at full (90%), a builder needs 1.7 GiB"
  # Exactly a builder's estimate free is room.
  plan '.reserved = .budget - (1.7 * '"$GIB"' | round)'
  assert_equal "$(says)" "room for one more task at full (90%): 1.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  plan
  # A task opened with no worker launched since holds the room until it has one; a closed one
  # never does, and one opened on an earlier day names its date.
  list_event T9 opened 2026-11-10T08:00:00Z '{project: "proj"}'
  list_event T9 closed 2026-11-10T09:00:00Z
  list_event T312 opened "${YESTERDAY}T14:05:12Z" '{project: "proj"}'
  list_event T313 opened "${TODAY}T14:05:12Z" '{project: "proj"}'
  assert_equal "$(says)" "no room: T312, opened at $YESTERDAY 14:05, has no worker yet"
  list_event T312 launch "${TODAY}T14:06:00Z" '{role: "planner", session: "aaaa0001"}'
  assert_equal "$(says)" "no room: T313, opened at 14:05, has no worker yet"
  list_event T313 launch "${TODAY}T14:07:00Z" '{role: "planner", session: "aaaa0002"}'
  assert_equal "$(says)" "room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  # A task opened again after its launch has no worker for that opening.
  list_event T313 opened "${TODAY}T15:00:00Z" '{project: "proj"}'
  assert_equal "$(says)" "no room: T313, opened at 15:00, has no worker yet"
}

@test "while the plan says the cores are full, the room names the CPU, before any task that waits" {
  local full="the machine's cores are full since 22:19: load 29.02 on 8 cores over 5 minutes, 3.63 per core, and new work waits at 1.5 or more"
  local room="room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  local cpu
  cpu=$(jq -cn --arg says "$full" '{load: 29.02, cpus: 8, per_core: 3.63, figure: 1.5, full: true,
    since: "2026-12-21T22:19:00Z", error: null, says: $says}')
  ready a 1 S "the first"
  plan ".cpu_load = $cpu"
  run_bin -0 team queue list --json
  assert_equal "$(jq -c .room <<<"$output")" "$(jq -cn --arg says "no room: $full" '{fits: false, says: $says}')"
  assert_equal "$(jq -c .findings <<<"$output")" "[]"
  run_bin -0 team queue list
  assert_equal "${lines[0]}" "no room: $full"
  # A task that waits to resume or to launch is the cause's effect, so the cause is named.
  plan ".cpu_load = $cpu"' | .resume = [{task: "T171", stowed: "2026-11-13T01:00:00Z", roles: ["builder"], needs: 1, fits: false, hold: null}]
    | .launch = [{task: "T5", refused: "2026-11-13T00:00:00Z", roles: ["reviewer"], needs: 1, fits: true, hold: null}]'
  assert_equal "$(says)" "no room: $full"
  # Over budget still comes first.
  plan ".cpu_load = $cpu | .over = true"
  assert_equal "$(says)" "no room: over budget"
  # Cores not full, a load that could not be read, and a plan with no cpu_load, are read as before.
  plan ".cpu_load = $cpu | .cpu_load.full = false"
  assert_equal "$(says)" "$room"
  plan '.cpu_load = {load: null, cpus: 8, per_core: null, figure: 1.5, full: false, since: null,
    error: "no file", says: "the load average could not be read (no file), so memory alone decides"}'
  assert_equal "$(says)" "$room"
  plan
  assert_equal "$(says)" "$room"
}

@test "while the plan says the week is held, the room says so, after the CPU and before any task that waits" {
  local held="the week is at 96%, at its 95% reserve; it resets Thu 09:00"
  local room="room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  local week
  week=$(jq -cn --arg says "$held" '{used: 96, reserve: 95, resets_at: "2026-12-31T09:00:00Z",
    reset_text: "resets Thu 09:00", held: true, error: null, says: $says}')
  ready a 1 S "the first"
  plan ".week = $week"
  run_bin -0 team queue list --json
  assert_equal "$(jq -c .room <<<"$output")" "$(jq -cn --arg says "no room: $held" '{fits: false, says: $says}')"
  assert_equal "$(jq -c .findings <<<"$output")" "[]"
  run_bin -0 team queue list
  assert_equal "${lines[0]}" "no room: $held"
  plan ".week = $week"' | .resume = [{task: "T171", stowed: "2026-11-13T01:00:00Z", roles: ["builder"], needs: 1, fits: false, hold: null}]'
  assert_equal "$(says)" "no room: $held"
  # Full cores are named first.
  plan ".week = $week"' | .cpu_load = {full: true, says: "the cores are full"}'
  assert_equal "$(says)" "no room: the cores are full"
  # A week not held, one not known, and a plan with no week, are read as before.
  plan ".week = $week | .week.used = 90 | .week.held = false"
  assert_equal "$(says)" "$room"
  plan '.week = {used: null, reserve: 95, resets_at: null, reset_text: null, held: false,
    error: "no reading", says: "the week is not known (no reading), so no reserve is held"}'
  assert_equal "$(says)" "$room"
  plan
  assert_equal "$(says)" "$room"
}

@test "a task opened with no worker holds the room only while the team itself is about to launch it" {
  room="room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  list_event T40 opened "${TODAY}T17:26:00Z" '{project: "proj"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  # Parked on Daniel's open ask, it waits on them, not on the team: the next open goes ahead.
  list_event T40 asked "${TODAY}T17:27:30Z" '{id: "p1", text: "approve the plan?"}'
  assert_equal "$(says)" "$room"
  # Answered, it is the team's to launch again.
  list_event T40 answered "${TODAY}T18:00:00Z" '{id: "p1", text: "yes"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  # A wait on Daniel or outside the team, typed or as an old line reads it, and Daniel's hold,
  # each let it go until a resumed ends it.
  list_event T40 waiting "${TODAY}T18:05:00Z" '{on: "Daniel", reason: "their call on the scope", cause: "daniel"}'
  assert_equal "$(says)" "$room"
  list_event T40 resumed "${TODAY}T18:10:00Z" '{id: "waiting-1"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  list_event T40 waiting "${TODAY}T18:15:00Z" '{on: "GitHub", reason: "the outage"}'
  assert_equal "$(says)" "$room"
  list_event T40 resumed "${TODAY}T18:20:00Z" '{id: "waiting-2"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  list_event T40 held "${TODAY}T18:25:00Z" '{reason: "Daniel holds it", cause: "daniel-hold", message: "1000000000000000001"}'
  assert_equal "$(says)" "$room"
  list_event T40 resumed "${TODAY}T18:30:00Z" '{id: "held-1", message: "1000000000000000002"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  # A park of the team's own still holds it, the team launching it once it can: a room
  # refusal, a block on another task, a stow, and a stowed.
  list_event T40 paused "${TODAY}T18:35:00Z" '{reason: "no room for session:planner at full", cause: "room"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  list_event T40 resumed "${TODAY}T18:36:00Z" '{id: "paused-1"}'
  list_event T40 blocked "${TODAY}T18:37:00Z" '{on: "T39", reason: "T39 merges first", cause: "task"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  list_event T40 resumed "${TODAY}T18:38:00Z" '{id: "blocked-1"}'
  list_event T40 paused "${TODAY}T18:39:00Z" '{reason: "stowed", cause: "stow"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  list_event T40 resumed "${TODAY}T18:39:30Z" '{id: "paused-2"}'
  list_event T40 stowed "${TODAY}T18:39:40Z" '{machine: "home-pc", worktrees: [], roles: [], cause: "level"}'
  assert_equal "$(says)" "no room: T40, opened at 17:26, has no worker yet"
  # A parked task lets the next unstaffed one name itself.
  list_event T41 opened "${TODAY}T18:40:00Z" '{project: "proj"}'
  list_event T40 asked "${TODAY}T18:45:00Z" '{id: "p2", text: "which project?"}'
  assert_equal "$(says)" "no room: T41, opened at 18:40, has no worker yet"
}

@test "a ticket's park frees no room: a task opened again, its ask holding only a ticket's builder, still holds it" {
  list_event T50 opened "${TODAY}T17:00:00Z" '{project: "proj"}'
  list_event T50 launch "${TODAY}T17:01:00Z" '{role: "builder", session: "aaaa0050", ticket: "01"}'
  list_event T50 asked "${TODAY}T17:02:00Z" '{id: "t2", text: "ticket 02 takes which table?", tickets: ["02"]}'
  list_event T50 opened "${TODAY}T17:05:00Z" '{project: "proj"}'
  assert_equal "$(says)" "no room: T50, opened at 17:05, has no worker yet"
}

@test "an ask naming tickets frees the room once none of the task's work is unfinished, as it then parks the task" {
  list_event T50 opened "${TODAY}T17:00:00Z" '{project: "proj"}'
  list_event T50 launch "${TODAY}T17:01:00Z" '{role: "builder", session: "aaaa0050", ticket: "01"}'
  list_event T50 ticket-done "${TODAY}T17:02:00Z" '{ticket: "01", commits: ["abc1234"]}'
  list_event T50 asked "${TODAY}T17:03:00Z" '{id: "t2", text: "ticket 02 takes which table?", tickets: ["02"]}'
  list_event T50 opened "${TODAY}T17:05:00Z" '{project: "proj"}'
  list_event T51 opened "${TODAY}T17:06:00Z" '{project: "proj"}'
  assert_equal "$(says)" "no room: T51, opened at 17:06, has no worker yet"
}

@test "a plan or costs that cannot be read is no room, naming why, never a failure" {
  ready a 1 S "the first"
  printf 'team-capacity: %s/.config/agent-team/capacity.json: "minor_share" is not above 0 and at most 1\n' "$HOME" \
    >"$STUB_FIXTURES/plan.err"
  assert_equal "$(says)" 'no room: the plan cannot be read: team-capacity: ~/.config/agent-team/capacity.json: "minor_share" is not above 0 and at most 1'
  : >"$STUB_FIXTURES/plan.err"
  assert_equal "$(says)" "no room: the plan cannot be read: team-capacity plan failed with no reason given"
  rm "$STUB_FIXTURES/plan.err"
  plan '.budget = null | .reserved = null'
  assert_equal "$(says)" "no room: no reading of the machine's load, so no budget"
  plan
  echo "team-capacity: costs.jsonl line 3 is malformed" >"$STUB_FIXTURES/costs.err"
  assert_equal "$(says)" "no room: the costs cannot be read: team-capacity: costs.jsonl line 3 is malformed"
  rm "$STUB_FIXTURES/costs.err"
  costs '.costs |= map(select(.kind != "session:builder"))'
  assert_equal "$(says)" "no room: the costs give no builder's estimate"
  costs
  # --plan reads the file the caller holds, as the sweep's, and never runs team-capacity plan.
  rm -f "$STUB_CALLS/team-capacity.log"
  echo '{"error": "team-capacity: no session list"}' >"$BATS_TEST_TMPDIR/held.json"
  run_bin -0 team queue list --json --plan "$BATS_TEST_TMPDIR/held.json"
  assert_equal "$(jq -r .room.says <<<"$output")" "no room: the plan cannot be read: team-capacity: no session list"
  assert_equal "$(cat "$STUB_CALLS/team-capacity.log")" '["costs","--json"]'
  echo 'not json' >"$BATS_TEST_TMPDIR/held.json"
  run_bin -0 team queue list --plan "$BATS_TEST_TMPDIR/held.json"
  assert_equal "${lines[0]}" "no room: the plan cannot be read: $BATS_TEST_TMPDIR/held.json is no team-capacity-plan/1 object"
  run_bin -0 team queue list --plan "$BATS_TEST_TMPDIR/none.json"
  assert_equal "${lines[0]}" "no room: the plan cannot be read: no plan at $BATS_TEST_TMPDIR/none.json"
  cp "$STUB_FIXTURES/plan.json" "$BATS_TEST_TMPDIR/held.json"
  run_bin -0 team queue list --plan "$BATS_TEST_TMPDIR/held.json"
  assert_equal "${lines[0]}" "room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  # The text form exits 0 with no room and with a problem alike.
  ready bad 2 S "a bad one" --after T99
  printf 'team-capacity: no reading\n' >"$STUB_FIXTURES/plan.err"
  run_bin -0 --separate-stderr team queue list
  assert_equal "$stderr" ""
  assert_equal "${lines[0]}" "no room: the plan cannot be read: team-capacity: no reading"
}

# approval <id>: the time of the ledger line that approved the proposal.
approval() {
  jq -r --arg id "$1" 'select(.event == "proposal-approved" and .proposal == $id).ts' "$TEAM_HOME/ledger.jsonl"
}

# approved_at <id>: that time as the summary gives it: UTC, no label, with no zone in the team home.
approved_at() {
  date -u -d "$(approval "$1")" +'%F %H:%M'
}

@test "the text is the room's line and the summary, then the view's sections, each wait's age beside it" {
  local room="room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  # An empty queue is the room's line and the summary alone.
  run_bin -0 team queue list
  assert_equal "$output" "$room
nothing ready"
  opened_task T5
  opened_task T7
  list_event T5 launch 2026-01-01T00:01:00Z '{role: "planner", session: "aaaa0005"}'
  list_event T7 launch 2026-01-01T00:01:00Z '{role: "planner", session: "aaaa0007"}'
  ready a-three 3 S "the third"
  ready c-taken 2 S "carried with the first"
  ready b-one 1 M "the first" --takes c-taken
  ready e-wait 1 S "a later one" --after "T7 merged"
  ready f-opened 2 S "in the building"
  run_bin -0 team queue take T5 f-opened
  ready g-bad 2 S "a bad one" --after T99
  ready h-held 4 L "held" --waits "Daniel's word"
  run_bin -0 --separate-stderr team queue list
  assert_equal "$stderr" ""
  assert_equal "$output" "$room
2 ready; 3 approved proposals wait: 1 on T7 since $(approved_at e-wait), 1 on T99 since $(approved_at g-bad), 1 on Daniel since $(approved_at h-held)

## Ready, ranked

1. b-one (proj, priority 1, M): the first
   - takes c-taken: carried with the first
2. a-three (proj, priority 3, S): the third

## Waiting

- e-wait (proj, priority 1, S): a later one; waits for T7 merged
- h-held (proj, priority 4, L): held; waits for Daniel's word (under a day)

## Opened

- f-opened (proj, T5): in the building

## Unranked

- g-bad: after names T99, which was never proposed"
  # It writes nothing on a machine that holds no lease.
  [[ ! -e $TEAM_HOME/tasks/queue.md ]]
}

@test "--json is the team-queue/2 object, each item as teamd's answer gives it, and the problems" {
  opened_task T5
  opened_task T7
  list_event T5 launch 2026-01-01T00:01:00Z '{role: "planner", session: "aaaa0005"}'
  list_event T7 launch 2026-01-01T00:01:00Z '{role: "planner", session: "aaaa0007"}'
  ready c-taken 2 S "carried with the first"
  ready b-one 1 M "the first" --takes c-taken --guarded ci --from T5
  ready e-wait 1 S "a later one" --after "T7 merged, b-one" --waits "Daniel's word" --alone yes
  ready g-bad 2 S "a bad one" --after T99
  run_bin -0 --separate-stderr team queue list --json
  assert_equal "$stderr" ""
  assert_equal "$(jq -r '.schema, (keys_unsorted | join(" "))' <<<"$output")" "team-queue/2
schema room summary roots ready waiting opened unranked problems findings"
  assert_equal "$(jq -c '.ready[] | {proposal, kind, state, readiness, rank, project, summary, priority, size, from, takes, guarded, unblocks}' <<<"$output")" \
    '{"proposal":"b-one","kind":"work","state":"approved","readiness":"ready","rank":1,"project":"proj","summary":"the first","priority":1,"size":"M","from":["T5"],"takes":["c-taken"],"guarded":"ci","unblocks":1}'
  assert_equal "$(jq -c '.waiting[] | {proposal, readiness, rank, after, alone, waits: (.waits | {text, days})}' <<<"$output")" \
    '{"proposal":"e-wait","readiness":"waiting","rank":null,"after":[{"condition":"T7 merged","met":false},{"condition":"b-one","met":false}],"alone":true,"waits":{"text":"Daniel'"'"'s word","days":0}}'
  assert_equal "$(jq -c '[.unranked[] | {proposal, problems}], .problems' <<<"$output")" \
    '[{"proposal":"g-bad","problems":["after names T99, which was never proposed"]}]
[{"proposal":"g-bad","problem":"after names T99, which was never proposed"}]'
  # A registry that cannot be read is a problem of no proposal, first.
  mv "$TEAM_HOME/projects.toml" "$TEAM_HOME/projects.toml.away"
  teamd_test_stop
  run_bin -0 team queue list --json
  assert_equal "$(jq -c '.problems[0] | {proposal, problem: (.problem | startswith("projects not checked: "))}' <<<"$output")" \
    '{"proposal":null,"problem":true}'
}

@test "of ready proposals equal in priority, unblocking and size, the one approved first is listed first" {
  local id
  for id in quince-jam apple-press; do
    printf '# %s\n' "$id" >"$BATS_TEST_TMPDIR/body.md"
    run_bin -0 team queue propose "$id" --project proj --summary "$id" --body "$BATS_TEST_TMPDIR/body.md" \
      --priority 2 --size M
  done
  list_event team proposal-approved 2026-01-01T00:00:00Z '{proposal: "quince-jam", by: "coordinator", note: "first"}'
  list_event team proposal-approved 2026-01-02T00:00:00Z '{proposal: "apple-press", by: "coordinator", note: "later"}'
  run_bin -0 team queue list --json
  assert_equal "$(jq -r '.ready[] | "\(.rank) \(.proposal)"' <<<"$output")" '1 quince-jam
2 apple-press'
  run_bin -0 team queue list
  assert_contains "$output" $'## Ready, ranked\n\n1. quince-jam'
}

# The findings of list --json, one compact line each.
findings() {
  listed | jq -c '.findings[]'
}

@test "queue-ready names the top ready proposal while the room fits, and never one still waiting" {
  # T7 has just had an event, so the wait on it is no finding of the queue's check.
  opened_task T7
  list_event T7 launch "$(date -u +%FT%TZ)" '{role: "planner", session: "aaaa0007"}'
  ready c-three 3 S "the third"
  ready a-one 1 M "the first"
  ready b-two 2 L "the second"
  assert_equal "$(findings)" \
    '{"task":null,"kind":"queue-ready","session":null,"name":null,"next":"team-open --queued a-one","text":"queue: room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB: open a-one (proj, priority 1, M): the first; next: team-open --queued a-one"}'
  amended a-one --after "T7 merged"
  assert_equal "$(findings | jq -r .text)" \
    "queue: room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB: open b-two (proj, priority 2, L): the second; next: team-open --queued b-two"
  # A proposal nobody approved waits on its approval.
  printf '# d-zero\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose d-zero --project proj --summary "not approved" --body "$BATS_TEST_TMPDIR/body.md" --priority 1
  assert_equal "$(findings | jq -r .next)" "team-open --queued b-two"
  plan '.reserved = .budget'
  assert_equal "$(findings)" ""
  plan
  # A summary over 80 characters is cut to 80, the last three dots.
  local long
  long=$(printf 'word %.0s' {1..30})
  amended b-two --summary "${long% }"
  assert_equal "$(findings | jq -r .text)" \
    "queue: room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB: open b-two (proj, priority 2, L): ${long:0:77}...; next: team-open --queued b-two"
  # Nothing ready with room is no finding.
  run_bin -0 team queue drop b-two --reason "not wanted"
  run_bin -0 team queue drop c-three --reason "not wanted"
  assert_equal "$(findings)" ""
}

@test "the summary and the roots say how many approved proposals wait on each root and since when" {
  opened_task T7
  list_event T7 launch "$(date -u +%FT%TZ)" '{role: "planner", session: "aaaa0007"}'
  ready e-first 1 S "the first to wait" --after "T7 merged"
  ready e-second 1 S "the second to wait" --after "T7 merged"
  ready h-held 4 L "held" --waits "Daniel's word"
  local first
  first=$(approval e-first)
  run_bin -0 team queue list --json
  assert_equal "$(jq -c '.roots[0]' <<<"$output")" \
    "{\"target\":\"T7\",\"proposals\":[\"e-first\",\"e-second\"],\"since\":\"$first\"}"
  assert_equal "$(jq -c '[.roots[] | [.target, (.proposals | length)]]' <<<"$output")" '[["T7",2],["Daniel",1]]'
  local summary
  summary="nothing ready; 3 approved proposals wait: 2 on T7 since $(approved_at e-first), 1 on Daniel since $(approved_at h-held)"
  assert_equal "$(jq -r .summary <<<"$output")" "$summary"
  run_bin -0 team queue list
  assert_equal "${lines[1]}" "$summary"
  # In Daniel's zone once the team home names it.
  printf '{"zone": "America/Vancouver"}\n' >"$TEAM_HOME/zone.json"
  assert_equal "$(listed | jq -r .summary)" \
    "nothing ready; 3 approved proposals wait: 2 on T7 since $(TZ=America/Vancouver date -d "$first" +'%F %H:%M'), 1 on Daniel since $(TZ=America/Vancouver date -d "$(approval h-held)" +'%F %H:%M')"
}

@test "the queue check's findings follow queue-ready in the sweep's shape, and what waits on Daniel's approval is in the summary alone" {
  opened_task T7
  ready a-one 1 M "the first"
  ready e-wait 2 S "after T7" --after "T7 merged"
  list_event T7 closed "$(date -u +%FT%TZ)" '{archive: [], returned: [], kept: []}'
  printf '# d-zero\n' >"$BATS_TEST_TMPDIR/body.md"
  run_bin -0 team queue propose d-zero --project proj --summary "not approved" --body "$BATS_TEST_TMPDIR/body.md" --priority 1
  assert_equal "$(findings | jq -r .kind)" "queue-ready
wait-broken:T7"
  assert_equal "$(findings | tail -n 1)" \
    '{"task":null,"kind":"wait-broken:T7","session":null,"name":null,"next":"change the wait with team queue amend or team queue ready","text":"queue: the queue cannot see the wait on T7 met: T7 closed and its whole plan never merged; 1 proposal waits on it: e-wait; next: change the wait with team queue amend or team queue ready"}'
  assert_equal "$(listed | jq -r .summary)" \
    "1 ready; 1 approved proposal waits: 1 on T7 since $(approved_at e-wait); 1 proposal waits on Daniel's approval"
  # What waits on the coordinator's approval is a finding.
  teamd_test_stop
  queue_proposal "$(date -u +%FT%TZ)" e-fact '{kind: "fact"}'
  assert_equal "$(findings | tail -n 1 | jq -r '.kind, .next')" "approvals-waiting
team queue approve or team queue drop"
  assert_equal "$(listed | jq -r '.summary | split("; ") | last')" "1 proposal waits on Daniel's approval"
}

@test "queue-ready for a proposal that runs alone names the project's other open tasks to hold first" {
  opened_task T5
  opened_task T7
  opened_task T9
  list_event T5 launch 2026-01-01T00:01:00Z '{role: "planner", session: "aaaa0005"}'
  list_event T7 launch 2026-01-01T00:01:00Z '{role: "planner", session: "aaaa0007"}'
  list_event T9 launch 2026-01-01T00:01:00Z '{role: "planner", session: "aaaa0009"}'
  list_event T9 closed 2026-01-01T00:02:00Z
  ready split 1 L "split the hot files" --alone yes
  assert_equal "$(findings | jq -r .text)" \
    "queue: room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB: open split (proj, priority 1, L): split the hot files; it runs alone: hold proj's other open tasks (T5, T7) first; next: team-open --queued split"
  # With none of the project's tasks open, there is nothing to hold.
  list_event T5 closed 2026-01-01T00:02:00Z
  list_event T7 closed 2026-01-01T00:02:00Z
  assert_equal "$(findings | jq -r .text)" \
    "queue: room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB: open split (proj, priority 1, L): split the hot files; next: team-open --queued split"
}

# Register <project> on a treehouse pool at ~/projects/<project>, beside proj, its
# treehouse.toml setting max_trees to <max> when given ("" writes none), and stop the test's
# teamd, so the next call reads the registry: treehouse_project <project> [<max>]
treehouse_project() {
  printf '%s\n' "[$1]" "repo = \"owner/$1\"" "path = \"projects/$1\"" 'base = "main"' 'delivery = "direct-pr"' \
    'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' 'toolkits = []' \
    "[$1.pool]" 'provider = "treehouse"' 'lease = "scripts/th-lease.sh"' 'return = "scripts/th-return.sh"' \
    "slots = [\"pools/$1/1/$1\"]" >>"$TEAM_HOME/projects.toml"
  teamd_test_stop
  mkdir -p "$HOME/projects/$1"
  [[ -z ${2-} ]] || printf '# the pool\nmax_trees = %s # its cap\nroot = ""\n' "$2" >"$HOME/projects/$1/treehouse.toml"
  if [[ ! -e $STUB_FIXTURES/treehouse.sh ]]; then
    stub_command treehouse
    # Each call's directory is logged, and its pool is that directory's fixture, pool-<dir>.json.
    stub_script treehouse <<'SH'
[[ $* == 'status --json' ]] || { echo "treehouse stub: unplanned call: $*" >&2; exit 64; }
echo "${PWD##*/}" >>"$STUB_CALLS/treehouse.pwd"
[[ -f $STUB_FIXTURES/pool-${PWD##*/}.json ]] || { echo "treehouse: no pool" >&2; exit 1; }
print_file "$STUB_FIXTURES/pool-${PWD##*/}.json"
SH
  fi
}

# Set <project>'s pool, as treehouse status --json reports it, one slot per status given:
# pool <project> <status>...
pool() {
  local project=$1 n=0 status
  shift
  for status; do
    n=$((n + 1))
    jq -cn --arg path "$HOME/pools/$project/$n/$project" --arg status "$status" --arg n "$n" \
      '{name: $n, path: $path, status: $status, branch: "", lease_holder: (if $status == "leased" then "T\($n)" else "" end)}'
  done | jq -cs . >"$STUB_FIXTURES/pool-$project.json"
}

# The pools treehouse was asked about since the last call, one directory a line, then forgotten.
pools_read() {
  cat "$STUB_CALLS/treehouse.pwd" 2>/dev/null || true
  rm -f "$STUB_CALLS/treehouse.pwd"
}

@test "queue-ready skips a ready proposal whose treehouse pool has no free tree, the room's line naming the full pool" {
  treehouse_project th 2
  ready a-proj 2 S "work on proj"
  item b-th th 1 S "work on th"
  local room="room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  # Both trees leased, at max_trees 2: th's proposal waits, and proj's is named.
  pool th leased leased
  assert_equal "$(listed | jq -c '.room, [.findings[] | .next]')" \
    "{\"fits\":true,\"says\":\"$room; th's pool is full (2 of 2 trees, none free)\"}
[\"team-open --queued a-proj\"]"
  assert_equal "$(pools_read)" th
  assert_equal "$(findings | jq -r .text)" \
    "queue: $room; th's pool is full (2 of 2 trees, none free): open a-proj (proj, priority 2, S): work on proj; next: team-open --queued a-proj"
  pools_read >/dev/null
  # The text's first line is the same room's line.
  run_bin -0 team queue list
  assert_equal "${lines[0]}" "$room; th's pool is full (2 of 2 trees, none free)"
  pools_read >/dev/null
  # A tree free to lease, or room for a new one under max_trees, is a free tree.
  pool th leased available
  assert_equal "$(listed | jq -c '.room.says, [.findings[] | .next]')" "\"$room\"
[\"team-open --queued b-th\"]"
  pool th leased
  assert_equal "$(listed | jq -c '.room.says, [.findings[] | .next]')" "\"$room\"
[\"team-open --queued b-th\"]"
  # A dirty or in-use tree is not free.
  pool th dirty in-use leased
  assert_equal "$(listed | jq -r '.findings[] | .next')" "team-open --queued a-proj"
  # A pool treehouse cannot report stops the walk, as a free tree does, its proposal named with
  # the room's line saying why, so team-open names what is wrong; alone ready, it is named too.
  rm "$STUB_FIXTURES/pool-th.json"
  assert_equal "$(listed | jq -r '.room.says, (.findings[] | .next)')" \
    "$room; th's pool cannot be read (treehouse status --json did not answer)
team-open --queued b-th"
  amended a-proj --waits "a test's word"
  assert_equal "$(findings | jq -r .text)" \
    "queue: $room; th's pool cannot be read (treehouse status --json did not answer): open b-th (th, priority 1, S): work on th; next: team-open --queued b-th"
  amended a-proj --waits ""
  pools_read >/dev/null
  # A git pool is never full and never read; with no room, no pool is read.
  amended a-proj --priority 1
  pool th leased leased
  assert_equal "$(listed | jq -r '.room.says, (.findings[] | .next)')" "$room
team-open --queued a-proj"
  amended a-proj --priority 2
  plan '.over = true'
  assert_equal "$(listed | jq -c '.room.says, .findings')" '"no room: over budget"
[]'
  assert_equal "$(pools_read)" ""
}

@test "max_trees is read as treehouse reads it: the checkout's treehouse.toml, else the user's config, else 16" {
  treehouse_project th
  item b-th th 1 S "work on th"
  pool th leased leased
  # No config anywhere: max_trees is 16, so 2 trees leave room for a new one.
  assert_equal "$(listed | jq -r '.findings[] | .next')" "team-open --queued b-th"
  mkdir -p "$HOME/.config/treehouse"
  printf 'max_trees = 2\n' >"$HOME/.config/treehouse/config.toml"
  assert_equal "$(listed | jq -r '.room.says')" \
    "room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB; th's pool is full (2 of 2 trees, none free)"
  # The checkout's treehouse.toml wins whole, its max_trees 16 when it gives none; a key in a
  # table is not the top-level max_trees.
  printf 'root = ""\n[hooks]\nmax_trees = 2\n' >"$HOME/projects/th/treehouse.toml"
  assert_equal "$(listed | jq -r '.findings[] | .next')" "team-open --queued b-th"
  printf 'max_trees=3\n' >"$HOME/projects/th/treehouse.toml"
  pool th leased leased leased
  assert_equal "$(listed | jq -r '.room.says')" \
    "room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB; th's pool is full (3 of 3 trees, none free)"
}

@test "with every ready proposal's pool full, no queue-ready, and the room's line names each full pool in rank order" {
  treehouse_project th 2
  treehouse_project tw 1
  item a-th th 1 S "work on th"
  item b-tw tw 2 S "work on tw"
  item c-th th 3 S "more on th"
  pool th leased leased
  pool tw leased
  local room="room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  assert_equal "$(listed | jq -c '.room, .findings')" \
    "{\"fits\":true,\"says\":\"$room; th's pool is full (2 of 2 trees, none free); tw's pool is full (1 of 1 tree, none free)\"}
[]"
  # Each pool is read once, in the order its first ready proposal ranks.
  assert_equal "$(pools_read)" "th
tw"
  # The queue's problems are still named.
  ready d-bad 2 S "a bad one" --after T99
  assert_equal "$(findings | jq -r .kind)" queue
  # Once tw has a free tree, its proposal is named.
  pool tw available
  assert_equal "$(findings | jq -r .next)" "team-open --queued b-tw
fix each proposal team queue check names"
}

@test "queue names the problems' count and the first two, with room or not" {
  plan '.over = true'
  ready a-bad 2 S "a bad one" --after T99
  assert_equal "$(findings)" \
    '{"task":null,"kind":"queue","session":null,"name":null,"next":"fix each proposal team queue check names","text":"queue: 1 problem in the queue: a-bad: after names T99, which was never proposed; next: fix each proposal team queue check names"}'
  ready b-bad 2 S "another" --after "T98 merged"
  ready c-bad 3 S "the third" --after T97
  assert_equal "$(findings | jq -r .text)" \
    'queue: 3 problems in the queue: a-bad: after names T99, which was never proposed; b-bad: after names T98, which the ledger does not hold; next: fix each proposal team queue check names'
  # With room and a proposal ready, queue-ready comes first.
  plan
  ready d-good 2 S "a good one"
  assert_equal "$(findings | jq -r .kind)" "queue-ready
queue"
}

@test "list warns on stderr of a proposal no task opened that a worker deny rule matches, and lists with or without the settings to check it" {
  ready agent-team-proto-flake 2 S "a flake"
  run_bin -0 --separate-stderr team queue list --json
  local warning=$stderr
  assert_contains "$warning" "agent-team-proto-flake"
  assert_contains "$warning" "Bash(*agent-team-proto*) (settings/worker.json)"
  assert_equal "$(jq -c '[.ready[].proposal]' <<<"$output")" '["agent-team-proto-flake"]'
  run_bin -0 --separate-stderr team queue list
  assert_equal "$stderr" "$warning"
  assert_contains "$output" "agent-team-proto-flake (proj, priority 2, S): a flake"
  # A proposal a task opened warns of nothing.
  opened_task T5
  teamd_test_stop
  run_bin -0 team queue take T5 agent-team-proto-flake
  run_bin -0 --separate-stderr team queue list --json
  assert_equal "$stderr" ""
  ready agent-team-proto-other 2 S "another"
  rm -r "${CODE_CHECKOUT:?}/settings"
  run_bin -0 --separate-stderr team queue list --json
  assert_contains "$stderr" "cannot check the queued names against the workers' deny rules in $CODE_CHECKOUT/settings"
  assert_equal "$(jq -c '[.ready[].proposal]' <<<"$output")" '["agent-team-proto-other"]'
}

@test "list warns of a research proposal a rule on research branches matches, and of the same proposal once its path is cleared, no longer" {
  local worker=$CODE_CHECKOUT/settings/worker.json
  jq '.permissions.deny += ["Bash(git push -u origin research/*)"]' "$worker" >"$worker.new"
  mv "$worker.new" "$worker"
  ready a-study 2 S "a study" --path research
  run_bin -0 --separate-stderr team queue list --json
  assert_contains "$stderr" "proposal a-study"
  assert_contains "$stderr" "Bash(git push -u origin research/*) (settings/worker.json)"
  # Without the path the size opens it as a fix, which the rule does not match.
  amended a-study --path=
  run_bin -0 --separate-stderr team queue list --json
  assert_equal "$stderr" ""
}

@test "list runs in an assistant session as for the coordinator, writing nothing" {
  ready a-one 1 S "the first"
  assistant_reads 0 team queue list
  assert_equal "${lines[0]}" "room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
  assert_contains "$output" "a-one (proj, priority 1, S): the first"
  assistant_reads 0 team queue list --json
  assert_equal "$(jq -r '.ready[0].proposal' <<<"$output")" a-one
  assistant_reads 0 team queue list --plan "$STUB_FIXTURES/plan.json"
  assert_equal "${lines[0]}" "room for one more task at full (90%): 11.7 GiB of 16.9 GiB free, a builder needs 1.7 GiB"
}

@test "a malformed command line is a usage error, running nothing" {
  run_bin -2 team queue list --all
  run_bin -2 team queue list --plan
  run_bin -2 team queue list --json --json
  run_bin -2 team queue list --plan a --plan b
  [[ ! -e $STUB_CALLS/team-capacity.log ]]
}
