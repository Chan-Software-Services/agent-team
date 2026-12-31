#!/usr/bin/env bats
# team-stow: the chosen tasks stowed on this machine as a handoff stows them, without releasing
# anything: their sessions stopped and removed, their stacks stopped (or downed), one checkpoint,
# their branches pushed and one stowed each with its cause; --stop-runs ends their running test
# and gate. One git-pool project, home, with a stack block, on a bare origin, its gate
# no-mistakes; home-pc holds the lease, and T1, T2 and T3 are open there, each with a live
# builder (stubbed claude), a commit not on origin and a running stack (stubbed docker).

load helpers/common
load helpers/docker

setup() {
  sandbox
  home=$(make_repo home)
  printf '.scratch/\n' >"$home/.gitignore"
  mkdir -p "$home/scripts"
  cp "$REPO_ROOT/tests/fixtures/stack/compose.sh" "$home/scripts/compose.sh"
  cp "$REPO_ROOT/tests/fixtures/stack/docker-compose.yml" "$home/docker-compose.yml"
  git -C "${home:?}" add .gitignore scripts docker-compose.yml
  git -C "${home:?}" commit -q -m "feat: add the stack"
  git -C "${home:?}" push -q origin main
  home_origin=$BATS_TEST_TMPDIR/origin/home.git
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[home]
repo = "owner/home"
path = "projects/home"
base = "main"
delivery = "no-mistakes"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[home.pool]
provider = "git"
slots = ["slots/home/1", "slots/home/2", "slots/home/3"]

[home.stack]
compose = "scripts/compose.sh"
seed = "scripts/seed.sh"
log_services = ["web"]
TOML
  # The content scanner's values files for this registry, so a thread's name gets past the scan.
  scan_values_empty
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  team_origin=$(hold_lease home-pc)
  stub_reply curl '{"id":"1563000000000000001"}'
  # The task's thread opens through the door on the stub Discord, as 1563000000000000001 and on.
  discord_stub 1563000000000000001
  docker_stub "$HOME/slots/home/1"
  capacity_room $((16 * 1024 * 1024 * 1024))

  # claude: agents --json --all from sessions.json, and agents --json without the rows marked
  # listed false, as Claude Code leaves out a background session whose turn is done once the
  # daemon settles its process; stop marks a session stopped, rm takes it off the list; both fail
  # once $STUB_FIXTURES/claude-stop-refuse exists, and rm alone once claude-rm-refuse does.
  cat >"$BATS_TEST_TMPDIR/sessions.json" <<'JSON'
[{"id": "3169fcbd", "sessionId": "3169fcbd-1111", "name": "coordinator", "status": "busy", "state": "working"},
 {"id": "a1a1a1a1", "sessionId": "a1a1a1a1-1111", "name": "T1-builder", "status": "busy", "state": "working"},
 {"id": "a2a2a2a2", "sessionId": "a2a2a2a2-1111", "name": "T2-builder", "status": "idle", "state": "done"},
 {"id": "a3a3a3a3", "sessionId": "a3a3a3a3-1111", "name": "T3-builder", "status": "busy", "state": "working"},
 {"id": "44444444", "sessionId": "44444444-1111", "name": "my-T1-builder", "status": "idle", "state": "done"}]
JSON
  stub_script claude <<'SH'
list=$BATS_TEST_TMPDIR/sessions.json
case "$*" in
  'agents --json') jq 'map(select(.listed != false))' "$list" ;;
  'agents --json --all') cat "$list" ;;
  'stop '*) [[ ! -e $STUB_FIXTURES/claude-stop-refuse ]] || { echo "cannot stop $2" >&2; exit 1; }
    jq --arg id "$2" 'map(if .id == $id then .status = "stopped" else . end)' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'rm '*) [[ ! -e $STUB_FIXTURES/claude-stop-refuse && ! -e $STUB_FIXTURES/claude-rm-refuse ]] || { echo "cannot remove $2" >&2; exit 1; }
    jq --arg id "$2" 'map(select(.id != $id))' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 64 ;;
esac
SH

  local n
  for n in 1 2 3; do
    # The lease's probe lasts 180 s, which three openings on a busy machine outlast.
    "$REPO_ROOT/bin/team" lease status >/dev/null
    run_bin -0 team-open home feature "feat" "work$n" "Do the work $n"
    launch "T$n" builder "a${n}a${n}a${n}a${n}" "$HOME/slots/home/$n"
    echo "spec $n" >"$HOME/slots/home/$n/.scratch/task/spec.md"
    echo "$n" >"$HOME/slots/home/$n/f$n.txt"
    git -C "${HOME:?}/slots/home/$n" add "f$n.txt"
    git -C "${HOME:?}/slots/home/$n" commit -q -m "feat: f$n"
    run_bin -0 team-stack up --worktree "$HOME/slots/home/$n" --no-seed
  done
  : >"$STUB_CALLS/claude.log"
  wt1=$HOME/slots/home/1 wt2=$HOME/slots/home/2 wt3=$HOME/slots/home/3
  head1=$(git -C "${wt1:?}" rev-parse HEAD) head2=$(git -C "${wt2:?}" rev-parse HEAD) head3=$(git -C "${wt3:?}" rev-parse HEAD)
}

# A heavy run a failed test left (heavy_run) is stopped, so no stand-in outlives its test.
teardown() {
  [[ -e $BATS_TEST_TMPDIR/cmd && ! -e $BATS_TEST_TMPDIR/run.done ]] || return 0
  TEAM_HEAVY_KILL_SECONDS=1 "$REPO_ROOT/bin/team-heavy" stop >/dev/null 2>&1 || true
  local i
  for ((i = 0; i < 100; i++)); do [[ ! -e $BATS_TEST_TMPDIR/run.done ]] || return 0; sleep 0.1; done
  kill -KILL "$(cat "$BATS_TEST_TMPDIR/cmd")" 2>/dev/null || true
}

# Log <task>'s launch of <role> in session <id> in the worktree <wt> on home-pc, as team-worker
# does.
launch() {
  jq -cn --arg task "$1" --arg role "$2" --arg session "$3" --arg wt "$4" '{ts: (now | todate), task: $task,
    event: "launch", role: $role, session: $session, worktree: $wt, toolkits: [], machine: "home-pc"}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# The claude stop and rm calls, one "<verb> <id>" per line.
stops_and_removes() {
  stub_calls claude | jq -r 'select(.[0] == "stop" or .[0] == "rm") | join(" ")'
}

# The ledger's stowed events without their ts, compact, one per line.
stowed_events() {
  jq -c 'select(.event == "stowed") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The ledger's stowing, stowed and stow-failed events as "<task> <event>", a stow-failed's with
# ": <reason>", one per line.
stow_kinds() {
  jq -r 'select(.event | IN("stowing", "stowed", "stow-failed"))
    | "\(.task) \(.event)" + if .event == "stow-failed" then ": \(.reason)" else "" end' "$TEAM_HOME/ledger.jsonl"
}

# The ledger's stow-step-failed events as "<task> <step> <project>: <reason>", one per line.
step_failures() {
  jq -r 'select(.event == "stow-step-failed") | "\(.task) \(.step) \(.project // "-"): \(.reason)"' "$TEAM_HOME/ledger.jsonl"
}

# The stowed <task> gets on home-pc with its worktree in slot <n> at <head>, the builder's.
stowed_of() {
  jq -cn --arg task "$1" --arg branch "feat/$1-work$2" --arg head "$3" --arg cause "${4:-level}" '{task: $task,
    event: "stowed", machine: "home-pc", worktrees: [{project: "home", branch: $branch, head: $head}],
    roles: ["builder"], sessions: ["builder"], cause: $cause}'
}

# The fixture project's Compose projects whose containers run, one per line in name order.
running_stacks() {
  jq -r '[.[] | select(.State.Running) | .Config.Labels["com.docker.compose.project"]
    | select(startswith("stackfix-"))] | unique | .[]' \
    "$DOCKER_STATE/containers.json"
}

# Every ref of both origins, the session list, the ledger and the running stacks: what a refused
# or repeated stow leaves as it was.
untouched_state() {
  git -C "${team_origin:?}" for-each-ref --format='%(objectname) %(refname)'
  git -C "${home_origin:?}" for-each-ref --format='%(objectname) %(refname)'
  cat "$BATS_TEST_TMPDIR/sessions.json" "$TEAM_HOME/ledger.jsonl"
  running_stacks
}

# The tasks team-capacity's plan lists to resume, each with its roles.
planned_resumes() {
  run_bin -0 team-capacity plan --json
  jq -c '[.resume[] | [.task, .roles]]' <<<"$output"
}

@test "team-stow T1 T2 stows the two, one line per step and task, and leaves T3 alone" {
  assert_equal "$(running_stacks | paste -sd ' ')" "stackfix-1 stackfix-2 stackfix-3"

  run_bin -0 --separate-stderr team-stow T1 T2
  assert_equal "$stderr" ""
  assert_contains "$output" "lease: home-pc holds the lease, epoch 1"
  # With no stowing standing, the run logs each task's before its sessions step.
  [[ $output =~ "stowing: T1 since "[^$'\n']+$'\n'"stowing: T2 since "[^$'\n']+$'\n'"sessions: T1: " ]]
  assert_contains "$output" "sessions: T1: stopped and removed T1-builder (a1a1a1a1)
sessions: T2: stopped and removed T2-builder (a2a2a2a2)
stacks: T1 home: stackfix-1 is stopped, its data kept
stacks: T2 home: stackfix-2 is stopped, its data kept
checkpoint: "
  assert_contains "$output" "branches: T1 home: pushed feat/T1-work1 at ${head1:0:7}"
  assert_contains "$output" "branches: T2 home: pushed feat/T2-work2 at ${head2:0:7}"
  assert_contains "$output" "stowed: T1 roles builder; home feat/T1-work1 at ${head1:0:7}; cause level
stowed: T2 roles builder; home feat/T2-work2 at ${head2:0:7}; cause level"
  # The checkpoint is the team home's, of every open task; no other step touches T3.
  [[ $(grep -v '^checkpoint: ' <<<"$output") != *T3* ]]

  # The sessions stop before the checkpoint, which runs once.
  [[ $output == *"sessions: T2: stopped and removed"*"checkpoint: "* ]]
  assert_equal "$(git -C "${team_origin:?}" log --format=%s dev | grep -c '^chore: checkpoint$')" 1
  assert_equal "$(git -C "${team_origin:?}" show dev:tasks/T2/scratch/spec.md)" "spec 2"

  assert_equal "$(stops_and_removes)" "stop a1a1a1a1
rm a1a1a1a1
stop a2a2a2a2
rm a2a2a2a2"
  assert_equal "$(running_stacks)" "stackfix-3"
  assert_equal "$(git -C "${home_origin:?}" rev-parse feat/T1-work1 feat/T2-work2)" "$head1
$head2"
  run -1 git -C "${home_origin:?}" rev-parse -q --verify feat/T3-work3
  assert_equal "$(stowed_events)" "$(stowed_of T1 1 "$head1")
$(stowed_of T2 2 "$head2")"
  assert_equal "$(stow_kinds)" "T1 stowing
T2 stowing
T1 stowed
T2 stowed"
  assert_equal "$(jq -c 'select(.event == "stowing") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl" | head -n 1)" \
    '{"task":"T1","event":"stowing","machine":"home-pc","cause":"level","roles":["builder"]}'
  # The lease and the heartbeat stay: nothing is released.
  assert_equal "$(lease_json | jq -r .state)" held
  assert_equal "$(jq -r '.[].name' "$BATS_TEST_TMPDIR/sessions.json" | paste -sd ' ')" "coordinator T3-builder my-T1-builder"
}

@test "run again, it changes nothing and logs no second stowed" {
  run_bin -0 team-stow T1 T2
  local before
  before=$(untouched_state)
  : >"$STUB_CALLS/claude.log"

  run_bin -0 --separate-stderr team-stow T1 T2
  assert_equal "$stderr" ""
  assert_contains "$output" "sessions: T1: no live session
sessions: T2: no live session
stacks: T1 home: stackfix-1 is stopped, its data kept
stacks: T2 home: stackfix-2 is stopped, its data kept
checkpoint: every task was stowed already, so none was made"
  assert_contains "$output" "branches: T1 home: feat/T1-work1 is on origin at ${head1:0:7}"
  assert_contains "$output" "stowed: T1 already stowed from home-pc
stowed: T2 already stowed from home-pc"
  assert_equal "$(stops_and_removes)" ""
  assert_equal "$(untouched_state)" "$before"
}

# The roles of <task>'s latest stowed: stowed_roles <task>
stowed_roles() {
  jq -sc --arg task "$1" 'map(select(.task == $task and .event == "stowed")) | last | .roles' "$TEAM_HOME/ledger.jsonl"
}

# <task>'s stowing, stowed and stow-failed events as "<event> <machine> <roles>", one per line, a
# stow-failed's with no roles: stow_lines <task>
stow_lines() {
  jq -r --arg task "$1" 'select(.task == $task and (.event | IN("stowing", "stowed", "stow-failed")))
    | "\(.event) \(.machine)" + if .roles then " \(.roles | tojson)" else "" end' "$TEAM_HOME/ledger.jsonl"
}

@test "a second stow of a task stowed here, a handoff after the level's, logs nothing of it, so its stowed keeps the role" {
  run_bin -0 team-stow T1
  run_bin -0 team-log T1 waiting on=GitHub "reason=a support ticket"

  run_bin -0 --separate-stderr team-stow --all --begin --cause handoff
  assert_equal "$stderr" ""
  local begun=$output
  run_bin -0 team-stow --all --cause handoff

  assert_equal "$(stowed_roles T1)" '["builder"]'
  assert_equal "$(stow_lines T1)" 'stowing home-pc ["builder"]
stowed home-pc ["builder"]'
  assert_contains "$begun" "stowing: T1 is stowed from home-pc already"
  assert_contains "$output" "stowed: T1 already stowed from home-pc"
}

# The sandbox goes on as the machine <name>, which takes the lease the one before releases.
become_machine() {
  "$REPO_ROOT/bin/team" lease release >/dev/null
  echo "$1" >"$HOME/.config/agent-team/machine"
  "$REPO_ROOT/bin/team" lease take >/dev/null
}

# Commit a new file in the worktree <wt>, so its branch's head changes: commit_in <wt>
commit_in() {
  echo "more" >"$1/more.txt"
  git -C "${1:?}" add more.txt
  git -C "${1:?}" commit -q -m "feat: more"
}

# A done of <task>'s builder's session <session>, as team-log writes it: ended <task> <session>
ended() {
  jq -cn --arg task "$1" --arg session "$2" '{ts: (now | todate), task: $task, event: "done", role: "builder",
    session: $session, report: "review-ready the work"}' >>"$TEAM_HOME/ledger.jsonl"
}

@test "a second stow from another machine names the role that waits, and so does a third from the first" {
  run_bin -0 team-stow T1
  become_machine laptop
  run_bin -0 --separate-stderr team-stow --begin T1
  assert_contains "$output" "stowing: T1 since "
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$stderr" ""
  assert_contains "$output" "stowed: T1 roles builder;"
  become_machine home-pc
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$stderr" ""
  assert_contains "$output" "stowed: T1 roles builder;"

  assert_equal "$(stow_lines T1)" 'stowing home-pc ["builder"]
stowed home-pc ["builder"]
stowing laptop ["builder"]
stowed laptop ["builder"]
stowing home-pc ["builder"]
stowed home-pc ["builder"]'
}

@test "a task stowed here whose worktree then moved is stowed again, naming its role" {
  run_bin -0 team-stow T1
  local moved=$HOME/slots/home/moved
  git -C "${home:?}" worktree move "$wt1" "$moved"
  jq -cn --arg from "$wt1" --arg wt "$moved" '{ts: (now | todate), task: "T1", event: "worktree-moved",
    project: "home", branch: "feat/T1-work1", from: $from, worktree: $wt, machine: "home-pc"}' \
    >>"$TEAM_HOME/ledger.jsonl"

  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$stderr" ""
  assert_contains "$output" "stowed: T1 roles builder;"
  assert_equal "$(stow_lines T1 | sed 1,2d)" 'stowing home-pc ["builder"]
stowed home-pc ["builder"]'
}

@test "a task stowed here whose head then changed logs nothing at --begin, and the run stows it again with a stowing of its own" {
  run_bin -0 team-stow T1
  commit_in "$wt1"
  local head
  head=$(git -C "${wt1:?}" rev-parse HEAD)

  run_bin -0 --separate-stderr team-stow --begin T1
  assert_equal "$output" "stowing: T1 is stowed from home-pc already"
  assert_equal "$(stow_lines T1 | wc -l)" 2
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$stderr" ""
  assert_contains "$output" "stowed: T1 roles builder; home feat/T1-work1 at ${head:0:7}; cause level"
  assert_equal "$(stow_lines T1 | sed 1,2d)" 'stowing home-pc ["builder"]
stowed home-pc ["builder"]'
  assert_equal "$(stowed_events | tail -n 1 | jq -r '.worktrees[0].head')" "$head"

  run_bin -0 --separate-stderr team-stow T1
  assert_contains "$output" "stowed: T1 already stowed from home-pc"
  assert_equal "$(stow_lines T1 | wc -l)" 4
}

@test "a second stow names a role launched since the first only while that launch is unfinished, and once" {
  run_bin -0 team-stow T1 T2
  launch T1 builder b1b1b1b1 "$wt1"
  ended T1 b1b1b1b1
  launch T2 builder b2b2b2b2 "$wt2"

  run_bin -0 --separate-stderr team-stow T1 T2
  assert_equal "$stderr" ""
  assert_contains "$output" "stowed: T1 roles none;"
  assert_contains "$output" "stowed: T2 roles builder;"
  assert_equal "$(stowed_roles T1)" '[]'
  assert_equal "$(stowed_roles T2)" '["builder"]'
}

@test "a second stow drops a role whose work ended since the first, and an ops session launched between them takes none away" {
  run_bin -0 team-stow T1 T2
  ended T1 a1a1a1a1
  # Its head changed, so T1 is stowed again, with no launch since its first stow.
  commit_in "$wt1"
  launch T2 ops c2c2c2c2 "$wt2"

  run_bin -0 --separate-stderr team-stow T1 T2
  assert_equal "$stderr" ""
  assert_contains "$output" "stowed: T1 roles none;"
  assert_contains "$output" "stowed: T2 roles builder;"
  assert_equal "$(stowed_roles T1)" '[]'
  assert_equal "$(stowed_roles T2)" '["builder"]'
}

@test "a task stowed here whose builder a review then brought back is stowed again, naming the builder, and once" {
  ended T1 a1a1a1a1
  launch T1 reviewer d4d4d4d4 "$wt1"
  run_bin -0 team-stow T1
  jq -cn --arg head "$head1" '{ts: (now | todate), task: "T1", event: "review", verdict: "findings", head: $head,
    sent_back: [1]}' >>"$TEAM_HOME/ledger.jsonl"

  run_bin -0 --separate-stderr team-stow --begin --cause handoff T1
  assert_equal "$stderr" ""
  assert_contains "$output" "stowing: T1 since "
  run_bin -0 --separate-stderr team-stow --cause handoff T1
  assert_equal "$stderr" ""
  assert_contains "$output" "stowed: T1 roles builder;"
  assert_equal "$(stow_lines T1)" 'stowing home-pc ["reviewer"]
stowed home-pc ["reviewer"]
stowing home-pc ["builder"]
stowed home-pc ["builder"]'

  run_bin -0 --separate-stderr team-stow --cause handoff T1
  assert_contains "$output" "stowed: T1 already stowed from home-pc"
  assert_equal "$(stow_lines T1 | wc -l)" 4
}

# An event of T1 with the fields <json>, as teamd and the scripts log it: logged <json>
logged() {
  jq -cn --argjson event "$1" '{ts: (now | todate), task: "T1"} + $event' >>"$TEAM_HOME/ledger.jsonl"
}

# T1's PR at its head, and a review of that head with <verdict>, the findings <sent back> the
# builder's to fix: reviewed <verdict> [<sent back>]
pr_opened() {
  logged '{"event": "pr", "url": "https://github.com/owner/home/pull/7", "head": "'"$head1"'"}'
}
reviewed() {
  logged '{"event": "review", "verdict": "'"$1"'", "head": "'"$head1"'", "sent_back": '"${2:-[]}"'}'
}

# T1's builder's session <session> answers its STOW with work_left <true or false>, the field teamd
# alone logs: answer_left <session> <work left>
answer_left() {
  logged '{"event": "paused", "cause": "stow", "role": "builder", "session": "'"$1"'", "reason": "stowed",
    "work_left": '"$2"'}'
}

# T1's stow as the coordinator runs it, its builder's session <session> answering between the STOW
# and the stow, with work_left <work left> or no such field: stow_answered <session> [<work left>]
stow_answered() {
  run_bin -0 --separate-stderr team-stow --begin T1
  if (($# > 1)); then answer_left "$1" "$2"; else answer T1 builder "$1"; fi
  run_bin -0 --separate-stderr team-stow T1
}

# What stow_answered, then a stow from the laptop with no launch between, leave in the ledger.
BUILDER_KEPT='stowing home-pc []
stowed home-pc ["builder"]
stowing laptop ["builder"]
stowed laptop ["builder"]'

@test "a ticket builder that answers its STOW after its ticket-done and done is named, by the next machine's stow too" {
  open_ticket 02
  logged '{"event": "ticket-done", "ticket": "02", "commits": ["abc1234"]}'
  logged '{"event": "done", "role": "builder", "session": "02bbbbbb", "report": "ticket 02 is on the task branch"}'
  stow_answered 02bbbbbb
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" "$BUILDER_KEPT"
}

@test "a builder that answers its STOW after a merge with phases left is named, by the next machine's stow too" {
  logged '{"event": "done", "role": "builder", "session": "a1a1a1a1", "report": "merged-base abc1234"}'
  pr_opened
  reviewed pass
  logged '{"event": "merged", "url": "https://github.com/owner/home/pull/7", "phases_left": [2]}'
  stow_answered a1a1a1a1
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" "$BUILDER_KEPT"
}

@test "a builder that answers its STOW after its PR passed is named, by the next machine's stow too, a wait's end between them or not" {
  pr_opened
  reviewed pass
  run_bin -0 team-log T1 waiting on=GitHub "reason=a support ticket"
  stow_answered a1a1a1a1
  run_bin -0 team-log T1 resumed id=waiting-1
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" "$BUILDER_KEPT"
}

@test "a builder that answers its STOW after a review, its PR and a passing rereview is named, by the next machine's stow too" {
  ended T1 a1a1a1a1
  reviewed findings "[1]"
  pr_opened
  reviewed pass
  stow_answered a1a1a1a1
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" "$BUILDER_KEPT"
}

@test "a builder whose PR passed and that says nothing is left is named by no stow, first or second, and the plan resumes nothing" {
  pr_opened
  reviewed pass
  stow_answered a1a1a1a1 false
  assert_equal "$(planned_resumes)" '[]'
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" 'stowing home-pc []
stowed home-pc []
stowing laptop []
stowed laptop []'
}

@test "a builder whose PR passed and that says work is left is named, as one that says nothing of it, and the plan resumes it" {
  pr_opened
  reviewed pass
  stow_answered a1a1a1a1 true
  assert_equal "$(stowed_roles T1)" '["builder"]'
  assert_equal "$(planned_resumes)" '[["T1",["builder"]]]'
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" "$BUILDER_KEPT"
}

@test "a builder that fixed the findings sent back to it, passed and says nothing is left is named by no stow" {
  ended T1 a1a1a1a1
  reviewed findings "[1]"
  pr_opened
  reviewed pass
  stow_answered a1a1a1a1 false
  assert_equal "$(planned_resumes)" '[]'
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" 'stowing home-pc []
stowed home-pc []
stowing laptop []
stowed laptop []'
}

@test "a builder that says nothing is left before it was told of the findings sent back to it is named by each stow, and the plan resumes it" {
  ended T1 a1a1a1a1
  reviewed findings "[1]"
  stow_answered a1a1a1a1 false
  assert_equal "$(planned_resumes)" '[["T1",["builder"]]]'
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" 'stowing home-pc ["builder"]
stowed home-pc ["builder"]
stowing laptop ["builder"]
stowed laptop ["builder"]'
}

@test "nothing left ends an earlier answer with work left, in the same stow and over a failed one, which keeps no role" {
  pr_opened
  reviewed pass
  # Origin refuses every push.
  ln -s "$(type -P false)" "$home_origin/hooks/pre-receive"
  run_bin -0 --separate-stderr team-stow --begin T1
  answer T1 builder a1a1a1a1
  run_bin -1 --separate-stderr team-stow T1
  assert_equal "$(planned_resumes)" '[["T1",["builder"]]]'

  run_bin -0 --separate-stderr team-stow --begin T1
  answer T1 builder a1a1a1a1
  answer_left a1a1a1a1 false
  run_bin -1 --separate-stderr team-stow T1
  assert_equal "$(planned_resumes)" '[]'

  rm "$home_origin/hooks/pre-receive"
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stowed_roles T1)" '[]'
  assert_equal "$(planned_resumes)" '[]'
}

@test "an idle builder relaunched after a stow that says nothing is left, with no report since, is named by no stow" {
  run_bin -0 team-stow T1
  launch T1 builder d4d4d4d4 "$wt1"
  stow_answered d4d4d4d4 false
  assert_equal "$(planned_resumes)" '[]'
  become_machine laptop
  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" 'stowing home-pc ["builder"]
stowed home-pc ["builder"]
stowing home-pc ["builder"]
stowed home-pc []
stowing laptop []
stowed laptop []'
}

@test "an answer after a stowed that named nobody has the plan resume the worker, and the next stow from this machine name it, once" {
  pr_opened
  reviewed pass
  run_bin -0 team-stow T1
  answer T1 builder a1a1a1a1
  assert_equal "$(planned_resumes)" '[["T1",["builder"]]]'

  run_bin -0 --separate-stderr team-stow T1
  assert_contains "$output" "stowed: T1 roles builder;"
  assert_equal "$(stow_lines T1)" 'stowing home-pc []
stowed home-pc []
stowing home-pc ["builder"]
stowed home-pc ["builder"]'
  run_bin -0 --separate-stderr team-stow T1
  assert_contains "$output" "stowed: T1 already stowed from home-pc"
}

@test "a stow that fails after a finished builder's answer leaves a stow-failed, and the plan lists the builder to resume" {
  pr_opened
  reviewed pass
  # Origin refuses every push.
  ln -s "$(type -P false)" "$home_origin/hooks/pre-receive"
  run_bin -0 --separate-stderr team-stow --begin T1
  answer T1 builder a1a1a1a1

  run_bin -1 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1)" 'stowing home-pc []
stow-failed home-pc'
  assert_equal "$(planned_resumes)" '[["T1",["builder"]]]'
}

@test "a second stow refused after its stowing leaves a stow-failed that keeps the role, which the plan lists to resume" {
  run_bin -0 team-stow T1
  become_machine laptop
  commit_in "$wt1"
  # Origin refuses every push.
  ln -s "$(type -P false)" "$home_origin/hooks/pre-receive"

  run_bin -1 --separate-stderr team-stow T1
  assert_equal "$(stow_lines T1 | sed 1,2d)" 'stowing laptop ["builder"]
stow-failed laptop'
  assert_equal "$(planned_resumes)" '[["T1",["builder"]]]'
}

@test "--down downs the stacks, --all stows every open task, and an ops session is ended, never carried" {
  local uuid=6f93fe38-4a6e-4b35-8f39-776a26bc624b transcript
  transcript=$HOME/.claude/projects/-slots-home-3/$uuid.jsonl
  mkdir -p "$(dirname "$transcript")"
  echo '{"query": "results"}' >"$transcript"
  jq --arg uuid "$uuid" --arg wt "$wt3" '. + [{id: "6f93fe38", sessionId: $uuid, name: "T3-ops", status: "idle",
    state: "done", cwd: $wt}]' "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"

  run_bin -0 --separate-stderr team-stow --all --down
  assert_contains "$output" "sessions: T3: ended T3-ops with team-ops-end, its transcript and answer deleted; if its answer had not reached Daniel, Daniel asks again"
  assert_contains "$output" "sessions: T3: stopped and removed T3-builder (a3a3a3a3)"
  assert_contains "$output" "stacks: T1 home: stackfix-1 is removed, its logs in $wt1/.scratch/task/stack-logs"
  assert_contains "$output" "stacks: T3 home: stackfix-3 is removed, its logs in $wt3/.scratch/task/stack-logs"
  [[ ! -e $transcript ]]
  assert_equal "$(running_stacks)" ""
  run -1 stack_exists stackfix-2
  assert_equal "$(stowed_events)" "$(stowed_of T1 1 "$head1")
$(stowed_of T2 2 "$head2")
$(stowed_of T3 3 "$head3")"
  assert_equal "$(jq -r '.[].name' "$BATS_TEST_TMPDIR/sessions.json" | paste -sd ' ')" "coordinator my-T1-builder"
}

# Whether Docker holds any container of the Compose project <project>.
stack_exists() {
  jq -e --arg p "$1" 'any(.[]; .Config.Labels["com.docker.compose.project"] == $p)' "$DOCKER_STATE/containers.json" >/dev/null
}

@test "--cause handoff and --json: the stowed carries the cause, and the facts go to stdout with the steps on stderr" {
  run_bin -0 --separate-stderr team-stow T2 --cause handoff --json
  assert_contains "$stderr" "stowed: T2 roles builder; home feat/T2-work2 at ${head2:0:7}; cause handoff"
  assert_equal "$(jq -c . <<<"$output")" "$(jq -cn --arg head "$head2" '{tasks: [{task: "T2",
    worktrees: [{project: "home", branch: "feat/T2-work2", head: $head}], roles: ["builder"], sessions: ["builder"],
    cause: "handoff"}], refused: []}')"
  assert_equal "$(stowed_events)" "$(stowed_of T2 2 "$head2" handoff)"
}

# as_topic <task>: <task> made a topic task, as team-topic open opens one on Daniel's word: its
# opened of the path topic, its launch of the role topic, and its session T<n>-topic, idle in
# its thread's wait on Daniel.
as_topic() {
  jq -c --arg t "$1" 'if .task != $t then .
    elif .event == "opened" then . + {path: "topic", type: "research", message: "1564000000000000514",
      channel: "1561234567890123456"}
    elif .event == "launch" then .role = "topic" else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/ledger.next"
  mv "$TEAM_HOME/ledger.next" "$TEAM_HOME/ledger.jsonl"
  jq --arg t "$1" 'map(if .name == "\($t)-builder" then .name = "\($t)-topic" | .status = "idle" | .state = "done" else . end)' \
    "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"
}

@test "a topic's live session, idle on Daniel, is stopped, and its stowed names topic in its roles and sessions" {
  as_topic T2
  run_bin -0 --separate-stderr team-stow T2 --cause handoff
  assert_equal "$stderr" ""
  assert_contains "$output" "sessions: T2: stopped and removed T2-topic (a2a2a2a2)"
  assert_contains "$output" "stowed: T2 roles topic; home feat/T2-work2 at ${head2:0:7}; cause handoff"
  assert_equal "$(stops_and_removes)" "stop a2a2a2a2
rm a2a2a2a2"
  assert_equal "$(stowed_events)" "$(stowed_of T2 2 "$head2" handoff | jq -c '.roles = ["topic"] | .sessions = ["topic"]')"
  assert_equal "$(jq -c 'select(.event == "stowing") | .roles' "$TEAM_HOME/ledger.jsonl")" '["topic"]'
  check_passes_unchained
}

@test "a diverged branch refuses its task before its sessions stop, and the others still stow" {
  git -C "${wt1:?}" push -q origin feat/T1-work1
  git -C "${wt1:?}" reset -q --hard HEAD~1
  echo "b" >"$wt1/b.txt"
  git -C "${wt1:?}" add b.txt
  git -C "${wt1:?}" commit -q -m "feat: b"

  run_bin -1 --separate-stderr team-stow T1 T2 --json
  assert_contains "$stderr" "team-stow: T1 is not stowed: feat/T1-work1 (home) has diverged from origin: 1 commits here and 1 there; bring it level with origin, then run team-stow again"
  assert_equal "$(jq -c '[.tasks[].task, .refused]' <<<"$output")" \
    '["T2",[{"task":"T1","reason":"feat/T1-work1 (home) has diverged from origin: 1 commits here and 1 there"}]]'
  assert_equal "$(stops_and_removes)" "stop a2a2a2a2
rm a2a2a2a2"
  assert_equal "$(running_stacks | paste -sd ' ')" "stackfix-1 stackfix-3"
  assert_equal "$(stowed_events)" "$(stowed_of T2 2 "$head2")"
  # Refused before the run logged its stowing: none for T1.
  assert_equal "$(stow_kinds)" "T2 stowing
T2 stowed"
}

@test "--begin logs a stowing for each open task with none standing, and a run then stows it with no second" {
  run_bin -0 --separate-stderr team-stow --begin T1
  assert_equal "$stderr" ""
  local since
  since=$(jq -r 'select(.event == "stowing") | .ts' "$TEAM_HOME/ledger.jsonl")
  assert_equal "$output" "stowing: T1 since $since"
  assert_equal "$(jq -c 'select(.event == "stowing") | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl")" \
    '{"task":"T1","event":"stowing","machine":"home-pc","cause":"level","roles":["builder"]}'
  # It does nothing else: no session or stack stopped.
  assert_equal "$(stops_and_removes)" ""
  assert_equal "$(running_stacks | paste -sd ' ')" "stackfix-1 stackfix-2 stackfix-3"

  # Again, it says so and logs nothing; a task that is not open is refused, and the others are
  # still logged, with the cause given; --all takes every open task.
  run_bin -1 --separate-stderr team-stow --begin T1 T9 T2 --cause handoff
  assert_contains "$output" "stowing: T1 already since $since"
  assert_contains "$output" "stowing: T2 since "
  assert_equal "$stderr" "team-stow: T9 is not stowing: it is not an open task"
  run_bin -0 team-stow --all --begin
  assert_contains "$output" "stowing: T3 since "
  assert_equal "$(jq -r 'select(.event == "stowing") | "\(.task) \(.cause)"' "$TEAM_HOME/ledger.jsonl")" "T1 level
T2 handoff
T3 level"

  # The run finds T1's stowing standing and logs no second.
  run_bin -0 team-stow T1
  assert_contains "$output" "stowing: T1 already since $since"
  assert_equal "$(stow_kinds)" "T1 stowing
T2 stowing
T3 stowing
T1 stowed"
}

@test "a builder fixing findings sent to it by message after its pr is in the stowing's and the stowed's roles, and not once it delivers again" {
  local url=https://github.com/owner/home/pull/1 event
  # Each delivers its PR and a review sends findings back, with no launch; T2 delivers again.
  while IFS= read -r event; do
    jq -c '{ts: (now | todate)} + .' <<<"$event" >>"$TEAM_HOME/ledger.jsonl"
  done <<EVENTS
{"task": "T1", "event": "pr", "url": "$url", "head": "$head1"}
{"task": "T1", "event": "review", "verdict": "findings", "head": "$head1", "sent_back": [1, 2]}
{"task": "T2", "event": "pr", "url": "${url%1}2", "head": "$head2"}
{"task": "T2", "event": "review", "verdict": "findings", "head": "$head2", "sent_back": [1]}
{"task": "T2", "event": "pr", "url": "${url%1}2", "head": "$head2"}
EVENTS

  run_bin -0 team-stow --begin T1 T2
  assert_equal "$(jq -r 'select(.event == "stowing") | "\(.task) \(.roles | tojson)"' "$TEAM_HOME/ledger.jsonl")" 'T1 ["builder"]
T2 []'
  run_bin -0 team-stow T1 T2
  assert_contains "$output" "stowed: T1 roles builder;"
  assert_contains "$output" "stowed: T2 roles none;"
  assert_equal "$(stowed_events | jq -r '"\(.task) \(.roles | tojson)"')" 'T1 ["builder"]
T2 []'
}

# A session named <name> added to the list, its turn done: session <id> <name>
session() {
  local list=$BATS_TEST_TMPDIR/sessions.json
  jq --arg id "$1" --arg name "$2" '. + [{id: $id, sessionId: "\($id)-1111", name: $name, status: "idle", state: "done"}]' \
    "$list" >"$list.next" && mv "$list.next" "$list"
}

# <task>'s worker of <role> answers its STOW, as teamd logs it from <session>'s report, or as
# the coordinator logs a topic's: answer <task> <role> [<session>]
answer() {
  run_bin -0 team-log "$1" paused cause=stow "role=$2" ${3:+"session=$3"} reason=stowed
}

# team-stow <args...> --wait in the background, returning once it has said whom it waits for, its
# process id in WAIT and its output in $BATS_TEST_TMPDIR/wait.out: start_wait <args...>
start_wait() {
  TEAM_STOW_WAIT_SECONDS=300 "$REPO_ROOT/bin/team-stow" "$@" --wait >"$BATS_TEST_TMPDIR/wait.out" 2>&1 3>&- &
  WAIT=$!
  wait_for_condition --alive "$WAIT" 60 "the wait to say whom it waits for" \
    grep -q '^wait: waiting for ' "$BATS_TEST_TMPDIR/wait.out"
}

@test "--wait ends at the last answer, not at the limit, a topic's and a ticket builder's included" {
  session c1c1c1c1 T2-topic
  session c2c2c2c2 T1-builder-02
  # A session listed with no id is known by its session id's first eight.
  local list=$BATS_TEST_TMPDIR/sessions.json
  jq 'map(if .name == "T2-builder" then del(.id) else . end)' "$list" >"$list.next" && mv "$list.next" "$list"
  run_bin -0 team-stow --begin --all
  start_wait --all
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")

  answer T1 builder a1a1a1a1
  answer T1 builder c2c2c2c2
  answer T2 builder a2a2a2a2
  answer T2 topic T2-topic
  # A line with no session is the role's session.
  answer T3 builder
  local rc=0
  wait "$WAIT" || rc=$?
  assert_equal "$rc" 0
  run cat "$BATS_TEST_TMPDIR/wait.out"
  assert_contains "${lines[0]}" "wait: waiting for "
  local name
  for name in T1-builder T1-builder-02 T2-builder T2-topic T3-builder; do
    assert_contains "$output" "wait: $name answered, after "
  done
  assert_contains "$output" "wait: no worker left to wait for, after "
  # It reads only: nothing logged but the answers, no session or stack stopped.
  assert_equal "$(jq -r .event "$TEAM_HOME/ledger.jsonl" | tail -n 5 | sort -u)" paused
  assert_equal "$(jq -r .event "$TEAM_HOME/ledger.jsonl" | wc -l)" "$(($(wc -l <<<"$before") + 5))"
  assert_equal "$(stops_and_removes)" ""
  # Run again, it finds every answer logged.
  TEAM_STOW_WAIT_SECONDS=300 run_bin -0 team-stow --all --wait
  assert_contains "$output" "wait: no worker left to wait for, after "
}

@test "--wait ends at the limit naming who has not answered, and an answer older than the stowing does not count" {
  answer T1 builder a1a1a1a1
  run_bin -0 team-stow --begin T1 T2
  answer T2 builder a2a2a2a2
  run_bin -0 team-log T1 paused cause=shutdown role=builder reason=stopped

  TEAM_STOW_WAIT_SECONDS=2 run_bin -0 --separate-stderr team-stow T1 T2 --wait
  assert_equal "$stderr" ""
  assert_contains "$output" "wait: T2-builder answered, after "
  assert_contains "$output" "wait: no answer from T1-builder after "
  [[ $output != *"from T1-builder, T2-builder"* ]]
}

@test "--wait counts an answer only while its worker has not been resumed since" {
  run_bin -0 team-stow --begin T1 T2
  answer T1 builder a1a1a1a1
  run_bin -0 team-log T1 resumed all=true
  answer T2 builder a2a2a2a2
  run_bin -0 team-stow --begin T1 T2
  assert_contains "$output" "stowing: T1 already since "

  TEAM_STOW_WAIT_SECONDS=2 run_bin -0 team-stow T1 T2 --wait
  assert_contains "$output" "wait: T2-builder answered, after "
  assert_contains "$output" "wait: no answer from T1-builder after "

  # A resumed that ends another park of the task leaves the answer standing.
  answer T1 builder a1a1a1a1
  run_bin -0 team-log T1 paused cause=shutdown role=builder reason=stopped
  run_bin -0 team-log T1 resumed id=paused-3
  TEAM_STOW_WAIT_SECONDS=2 run_bin -0 team-stow T1 T2 --wait
  assert_contains "$output" "wait: T1-builder answered, after "
}

@test "--wait waits for no ops session and for none that has ended" {
  session d0d0d0d0 T1-ops
  jq 'map(if .name == "T3-builder" then .state = "stopped" else . end)' "$BATS_TEST_TMPDIR/sessions.json" \
    >"$BATS_TEST_TMPDIR/sessions.next" && mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"
  run_bin -0 team-stow --begin --all
  TEAM_STOW_LIST_SECONDS=1 start_wait --all
  assert_equal "$(head -n 1 "$BATS_TEST_TMPDIR/wait.out")" "wait: waiting for T1-builder, T2-builder"

  answer T1 builder a1a1a1a1
  claude rm a2a2a2a2
  local rc=0
  wait "$WAIT" || rc=$?
  assert_equal "$rc" 0
  run cat "$BATS_TEST_TMPDIR/wait.out"
  assert_contains "$output" "wait: T2-builder ended without answering, after "
  assert_contains "$output" "wait: no worker left to wait for, after "
}

@test "--wait refuses a task not open or with a live session and no stowing, and takes no other flag" {
  run_bin -1 --separate-stderr team-stow T1 T9 --wait
  assert_contains "$stderr" "team-stow: wait: T9 is not waited for: it is not an open task"
  assert_contains "$stderr" "team-stow: wait: T1 has no stowing to answer: run team-stow T1 --begin first"

  run_bin -0 team-stow T2
  run_bin -0 --separate-stderr team-stow T2 --wait
  assert_contains "$output" "wait: T2 is stowed from home-pc already"

  run_bin -2 team-stow T1 --wait --down
  run_bin -2 team-stow T1 --wait --begin

  echo nonsense >"$BATS_TEST_TMPDIR/sessions.json"
  run_bin -1 --separate-stderr team-stow T1 --wait
  assert_contains "$stderr" "cannot read the session list"
}

@test "a branch refused after the stowing --begin logged gives its stow-failed, and the others still stow" {
  run_bin -0 team-stow --begin T1 T2
  git -C "${wt1:?}" push -q origin feat/T1-work1
  git -C "${wt1:?}" reset -q --hard HEAD~1
  echo "b" >"$wt1/b.txt"
  git -C "${wt1:?}" add b.txt
  git -C "${wt1:?}" commit -q -m "feat: b"

  run_bin -1 --separate-stderr team-stow T1 T2
  assert_contains "$stderr" "team-stow: T1 is not stowed: feat/T1-work1 (home) has diverged from origin"
  assert_equal "$(stow_kinds)" "T1 stowing
T2 stowing
T2 stowed
T1 stow-failed: feat/T1-work1 (home) has diverged from origin: 1 commits here and 1 there"
  # T1's builder still runs: its stow failed before its session stopped.
  assert_equal "$(stops_and_removes)" "stop a2a2a2a2
rm a2a2a2a2"
}

@test "a builder whose turn is done, listed only with --all, is stopped and removed; a stopped one is left" {
  jq 'map(if .name == "T1-builder" then .state = "stopped" | .listed = false
    elif .name == "T2-builder" then .listed = false else . end)' \
    "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"

  run_bin -0 --separate-stderr team-stow T1 T2
  assert_contains "$output" "sessions: T2: stopped and removed T2-builder (a2a2a2a2)
sessions: T1: no live session"
  assert_equal "$(stops_and_removes)" "stop a2a2a2a2
rm a2a2a2a2"
  assert_equal "$(jq -r '.[].name' "$BATS_TEST_TMPDIR/sessions.json" | paste -sd ' ')" "coordinator T1-builder T3-builder my-T1-builder"
  assert_equal "$(stowed_events | jq -c '[.task, .sessions]')" '["T1",[]]
["T2",["builder"]]'
}

@test "a session list that cannot be read stops the stow, with no session stopped" {
  cp "$STUB_FIXTURES/claude.sh" "$BATS_TEST_TMPDIR/claude-real.sh"
  stub_script claude <<'SH'
case "$*" in
  'agents --json --all') echo "error: daemon down" >&2; exit 1 ;;
  *) bash "$BATS_TEST_TMPDIR/claude-real.sh" "$@" ;;
esac
SH
  run_bin -1 --separate-stderr team-stow T1
  assert_contains "$stderr" "team-stow: cannot read the session list (claude agents --json --all)"
  assert_equal "$(stops_and_removes)" ""
  assert_equal "$(stowed_events)" ""
}

@test "a session that will not stop refuses its task, which logs no stowed" {
  touch "$STUB_FIXTURES/claude-stop-refuse"
  run_bin -1 --separate-stderr team-stow T1
  assert_contains "$stderr" "team-stow: T1 is not stowed: could not stop T1-builder (a1a1a1a1): cannot stop a1a1a1a1"
  assert_equal "$(stowed_events)" ""
  # Refused after its stowing, so its stow-failed names the refusal.
  assert_equal "$(stow_kinds)" "T1 stowing
T1 stow-failed: could not stop T1-builder (a1a1a1a1): cannot stop a1a1a1a1"
  assert_equal "$(running_stacks | paste -sd ' ')" "stackfix-1 stackfix-2 stackfix-3"
}

@test "the sessions a run stopped for a task a failed push refused are kept, and the run that stows it names them" {
  # Origin refuses every push, so T1's branch cannot go up once its builder has stopped.
  printf '#!/bin/sh\necho "the test refuses pushes" >&2\nexit 1\n' >"$home_origin/hooks/pre-receive"
  chmod +x "$home_origin/hooks/pre-receive"
  run_bin -1 --separate-stderr team-stow T1
  assert_contains "$stderr" "team-stow: T1 is not stowed: cannot push feat/T1-work1: "
  assert_equal "$(stowed_events)" ""
  assert_equal "$(stops_and_removes)" "stop a1a1a1a1
rm a1a1a1a1"
  assert_equal "$(jq -c .stopped "$HOME/.local/state/agent-team/stow.json")" '{"T1":["T1-builder"]}'
  assert_equal "$(stow_kinds | sed 's/: cannot push feat\/T1-work1: .*/: cannot push feat\/T1-work1/')" "T1 stowing
T1 stow-failed: cannot push feat/T1-work1"

  # The run again logs a stowing of its own, the stow-failed having ended the first.
  rm "$home_origin/hooks/pre-receive"
  run_bin -0 team-stow T1
  assert_contains "$output" "sessions: T1: no live session"
  assert_equal "$(stowed_events)" "$(stowed_of T1 1 "$head1")"
  assert_equal "$(stow_kinds | sed 1,2d)" "T1 stowing
T1 stowed"
  [[ ! -e $HOME/.local/state/agent-team/stow.json ]]
}

@test "a checkpoint that fails stops the stow with every failure line it gave" {
  # The team home's origin refuses every wip ref, so each open task's snapshot push fails.
  printf '#!/bin/sh\nwhile read old new ref; do case $ref in refs/heads/wip/*) echo "the test refuses wip" >&2; exit 1 ;; esac; done\n' \
    >"$team_origin/hooks/pre-receive"
  chmod +x "$team_origin/hooks/pre-receive"
  run_bin -1 --separate-stderr team-stow T1
  [[ $stderr =~ "team-stow: checkpoint: T1 home: cannot push wip/home/T1 to the team home's origin: "[^$'\n']+$'\n'"team-stow: checkpoint: T2 home: cannot push wip/home/T2 to the team home's origin: "[^$'\n']+$'\n'"team-stow: checkpoint: T3 home: cannot push wip/home/T3 to the team home's origin: "[^$'\n']+$'\n'"team-stow: checkpoint: failed; fix what each line above names and run team-stow again"$ ]]
  assert_equal "$(stowed_events)" ""
  # The run stopped after T1's sessions did: its exit trap logs T1's stow-failed with the run's
  # last error line, and the plan reads it as stowed, its builder in the resume list.
  assert_equal "$(stow_kinds)" "T1 stowing
T1 stow-failed: the run stopped: checkpoint: failed; fix what each line above names and run team-stow again"
  assert_contains "$output" "stow-failed: T1: the run stopped: checkpoint: failed"
  assert_equal "$(planned_resumes)" '[["T1",["builder"]]]'
}

@test "a stack that will not stop is said, and its task still stows (exit 1)" {
  docker_fail "compose stop" "Error response from daemon: cannot stop the container"
  run_bin -1 --separate-stderr team-stow T1
  assert_contains "$stderr" "team-stow: stacks: T1 home: "
  assert_contains "$stderr" "; the task still stows"
  assert_contains "$(step_failures)" "T1 stacks home: "
  assert_contains "$(step_failures)" "Error response from daemon: cannot stop the container"
  assert_equal "$(stowed_events)" "$(stowed_of T1 1 "$head1")"
  assert_equal "$(stops_and_removes)" "stop a1a1a1a1
rm a1a1a1a1"
}

@test "a handoff's stow with Docker off is no failure, and says there was nothing to stop" {
  docker_down
  run_bin -0 --separate-stderr team-stow T1 --down --cause handoff
  assert_contains "$output" "stacks: T1 home: Docker is off, so there is nothing to stop"
  assert_equal "$stderr" ""
  assert_equal "$(stowed_events)" "$(stowed_of T1 1 "$head1" handoff)"
  assert_equal "$(step_failures)" ""
}

@test "a stack Docker fails to take down is kept in the ledger with its task, step and message" {
  docker_fail "compose down" "Error response from daemon: cannot remove the container"
  run_bin -1 --separate-stderr team-stow T1 --down
  assert_contains "$stderr" "cannot remove the container"
  assert_contains "$(step_failures)" "T1 stacks home: "
  assert_contains "$(step_failures)" "Error response from daemon: cannot remove the container"
}

@test "Docker is off only when its daemon cannot be connected to" {
  local denied="permission denied while trying to connect to the docker API at unix:///var/run/docker.sock"
  local gone="failed to connect to the docker API at unix:///var/run/docker.sock; check if the path is correct and if the daemon is running: dial unix /var/run/docker.sock: connect: no such file or directory"
  docker_fail "compose stop" "$denied"
  docker_fail ps "$denied"
  run_bin -1 --separate-stderr team-stow T1
  assert_contains "$stderr" "; the task still stows"

  docker_fail "compose stop" "$gone"
  docker_fail ps "$gone"
  run_bin -0 --separate-stderr team-stow T2
  assert_contains "$output" "stacks: T2 home: Docker is off, so there is nothing to stop"
}

@test "a session stopped whose removal fails is kept in the ledger, and its task still stows" {
  touch "$STUB_FIXTURES/claude-rm-refuse"
  run_bin -0 --separate-stderr team-stow T1
  assert_contains "$stderr" "but claude rm failed (cannot remove a1a1a1a1); remove it by hand"
  assert_equal "$(step_failures)" "T1 sessions -: stopped T1-builder (a1a1a1a1), but claude rm failed (cannot remove a1a1a1a1); remove it by hand"
}

@test "a task that is not open is refused, and the others still stow" {
  run_bin -1 --separate-stderr team-stow T9 T2
  assert_contains "$stderr" "team-stow: T9 is not stowed: it is not an open task"
  assert_equal "$(stowed_events)" "$(stowed_of T2 2 "$head2")"
  assert_equal "$(stow_kinds)" "T2 stowing
T2 stowed"
}

# Run a heavy run of <task> that sleeps until it is stopped, as team-heavy.bats' stoppable does,
# and wait until it holds the lock.
heavy_run() {
  (
    AGENT_TEAM_TASK=$1 "$REPO_ROOT/bin/team-heavy" run --label "suite of $1" -- bash -c '
      echo $$ >"$0/cmd"
      for _ in {1..6000}; do sleep 0.1; done' "$BATS_TEST_TMPDIR" >/dev/null 2>&1 3>&- || true
    touch "$BATS_TEST_TMPDIR/run.done"
  ) 3>&- &
  local i
  for ((i = 0; i < 200; i++)); do
    [[ ! -e $BATS_TEST_TMPDIR/cmd ]] || return 0
    sleep 0.1
  done
  return 1
}

# The no-mistakes calls, "<directory> <arguments>" one per line.
gate_calls() {
  cat "$STUB_CALLS/no-mistakes.cwd" 2>/dev/null || true
}

@test "--stop-runs ends only the named tasks' heavy run and gate runs, and stows nothing" {
  fake_gate "$wt1" "$wt3"
  heavy_run T3

  run_bin -0 --separate-stderr team-stow T1 T2 --stop-runs
  assert_equal "$stderr" ""
  assert_contains "$output" "stop-runs: T1: nothing to stop for T1
stop-runs: T1 home: aborted the gate's run in $wt1
stop-runs: T2: nothing to stop for T2
"
  [[ $output == *"
stop-runs: T2 home: no gate run is active in $wt2" ]]
  assert_equal "$(gate_calls)" "$wt1 axi
$wt1 axi abort
$wt2 axi"
  [[ ! -e $BATS_TEST_TMPDIR/run.done ]]
  assert_equal "$(stops_and_removes)" ""
  assert_equal "$(stowed_events)" ""
  assert_equal "$(running_stacks | paste -sd ' ')" "stackfix-1 stackfix-2 stackfix-3"

  run_bin -0 team-stow T3 --stop-runs
  assert_contains "$output" "stop-runs: T3: stopped 1 run(s) of T3: suite of T3"
  assert_contains "$output" "stop-runs: T3 home: aborted the gate's run in $wt3"
  local i
  for ((i = 0; i < 100; i++)); do [[ ! -e $BATS_TEST_TMPDIR/run.done ]] || break; sleep 0.1; done
  [[ -e $BATS_TEST_TMPDIR/run.done ]]
}

@test "a machine that does not hold the lease, or cannot reach GitHub, refuses and changes nothing" {
  local before
  before=$(untouched_state)
  make_machine laptop
  on_machine laptop run_bin -1 --separate-stderr team-stow T1
  assert_contains "$stderr" "team-stow: laptop does not hold the lease: home-pc holds it"
  assert_equal "$(untouched_state)" "$before"

  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 --separate-stderr team-stow T1
  grep -q '^team-stow: GitHub is unreachable (.*; no stow while the lease is unconfirmed$' <<<"$stderr"
  git -C "${TEAM_HOME:?}" remote set-url origin "$team_origin"
  assert_equal "$(untouched_state)" "$before"
  assert_equal "$(stops_and_removes)" ""
}

@test "with no teamd serving it refuses in the lease command's own words, and changes nothing" {
  local before
  before=$(untouched_state)
  # The binary itself, whose call starts no teamd for the test.
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  teamd_test_stop
  run_bin -75 --separate-stderr team-stow T1
  assert_equal "$stderr" "team-stow: teamd is not running for $TEAM_HOME: teamd service start, or team-timers enable to install it; no stow while the lease is unconfirmed"
  assert_equal "$(untouched_state)" "$before"
  assert_equal "$(stops_and_removes)" ""
}

@test "it refuses a malformed command line" {
  run_bin -2 team-stow
  assert_equal "$output" "team-stow: usage: team-stow (T<n>... | --all) [--down] [--cause level|handoff] [--json] | team-stow (T<n>... | --all) --begin [--cause level|handoff] | team-stow (T<n>... | --all) --stop-runs | team-stow (T<n>... | --all) --wait"
  run_bin -2 team-stow T1 --all
  run_bin -2 team-stow 7
  run_bin -2 team-stow T1 --cause shutdown
  run_bin -2 team-stow T1 --stop-runs --down
  run_bin -2 team-stow T1 --frobnicate
  run_bin -2 team-stow T1 --begin --down
  run_bin -2 team-stow T1 --begin --json
  run_bin -2 team-stow T1 --begin --stop-runs
  run_bin -2 team-stow --begin
}

# T287: ticket worktrees.

# Open T1's ticket <NN> in a pool slot of its own (slots 4 and 5 added to the pool), with a live
# builder T1-builder-<NN> in session <NN>bbbbbb launched in it, and print its worktree.
open_ticket() {
  local wt
  sed -i 's|"slots/home/3"]|"slots/home/3", "slots/home/4", "slots/home/5"]|' "$TEAM_HOME/projects.toml"
  mkdir -p "$wt1/.scratch/task/tickets"
  printf '# %s: t\n\nBlocked by: None\n' "$1" >"$wt1/.scratch/task/tickets/$1-t.md"
  wt=$(TEAM_HOME=$TEAM_HOME "$REPO_ROOT/bin/team-open" --task T1 --ticket "$1" | jq -r .worktree)
  jq -cn --arg n "$1" --arg wt "$wt" '{ts: (now | todate), task: "T1", event: "launch", role: "builder",
    session: "\($n)bbbbbb", worktree: $wt, toolkits: [], machine: "home-pc", project: "home",
    branch: "feat/T1-work1--\($n)", brief: "brief-build-\($n)", ticket: $n}' >>"$TEAM_HOME/ledger.jsonl"
  jq --arg n "$1" --arg wt "$wt" '. + [{id: "\($n)bbbbbb", sessionId: "\($n)bbbbbb-1111", name: "T1-builder-\($n)",
    status: "busy", state: "working", cwd: $wt}]' "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"
  printf '%s\n' "$wt"
}

# Every branch ref of the project's origin and of its second remote, and every ref but wip/ and
# the records' dev and lease of the team home's origin: where a pushed ticket branch would show.
pushed_branches() {
  git -C "${home_origin:?}" for-each-ref --format='origin %(refname)' refs/heads
  git -C "${fork:?}" for-each-ref --format='fork %(refname)'
  git -C "${team_origin:?}" for-each-ref --format='team %(refname)' | grep -v -e ' refs/heads/wip/' -e ' refs/heads/dev$' -e ' refs/heads/lease$' || true
}

@test "T287: a task with ticket worktrees stows with no push of a ticket branch, each kept as its wip ref, its stowed naming each ticket" {
  local t2 t3 h2 h3 w2 w3
  fork=$BATS_TEST_TMPDIR/fork.git
  git init -q --bare "$fork"
  git -C "${wt1:?}" remote add fork "$fork"
  t2=$(open_ticket 02)
  t3=$(open_ticket 03)
  # Ticket 02 committed its work; ticket 03 has uncommitted changes on its head.
  echo two >"$t2/two.txt"
  git -C "${t2:?}" add two.txt
  git -C "${t2:?}" commit -q -m "feat: two"
  echo three >"$t3/three.txt"
  h2=$(git -C "${t2:?}" rev-parse HEAD) h3=$(git -C "${t3:?}" rev-parse HEAD)
  : >"$STUB_CALLS/claude.log"
  records_over_https

  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$stderr" ""
  # Each call to the team home's origin, the checkpoint's and the wip refs' reads among them, is
  # on the records login.
  assert_equal "$(records_logins)" "ls-remote records-login lease
ls-remote records-login wip
push records-login dev
push records-login lease
push records-login wip"
  assert_contains "$output" "sessions: T1: stopped and removed T1-builder (a1a1a1a1)
sessions: T1: stopped and removed T1-builder-02 (02bbbbbb)
sessions: T1: stopped and removed T1-builder-03 (03bbbbbb)"
  assert_equal "$(stops_and_removes)" "stop a1a1a1a1
rm a1a1a1a1
stop 02bbbbbb
rm 02bbbbbb
stop 03bbbbbb
rm 03bbbbbb"
  w2=$(git -C "${team_origin:?}" rev-parse wip/home/T1--02)
  w3=$(git -C "${team_origin:?}" rev-parse wip/home/T1--03)
  assert_equal "$w2" "$h2"
  assert_equal "$(git -C "${team_origin:?}" rev-parse "$w3^1")" "$h3"
  assert_contains "$output" "branches: T1 home: pushed feat/T1-work1 at ${head1:0:7}"
  assert_contains "$output" "branches: T1 home--02: feat/T1-work1--02 is kept as wip/home/T1--02 at ${h2:0:7}, never pushed"
  assert_contains "$output" "branches: T1 home--03: feat/T1-work1--03 with its uncommitted changes in $t3 is kept as wip/home/T1--03 at ${w3:0:7}, never pushed"
  assert_contains "$output" "stowed: T1 roles builder; home feat/T1-work1 at ${head1:0:7}, home feat/T1-work1--02 at ${h2:0:7} (ticket 02), home feat/T1-work1--03 at ${h3:0:7} (ticket 03) with uncommitted changes; cause level"
  # Only the task branch went up, to the project's origin.
  assert_equal "$(pushed_branches)" "origin refs/heads/feat/T1-work1
origin refs/heads/main"
  assert_equal "$(stowed_events)" "$(jq -cn --arg h1 "$head1" --arg h2 "$h2" --arg h3 "$h3" '{task: "T1",
    event: "stowed", machine: "home-pc", worktrees: [{project: "home", branch: "feat/T1-work1", head: $h1},
      {project: "home", branch: "feat/T1-work1--02", head: $h2, ticket: "02"},
      {project: "home", branch: "feat/T1-work1--03", head: $h3, uncommitted: true, ticket: "03"}],
    roles: ["builder"], sessions: ["builder"], cause: "level"}')"
  assert_equal "$(stow_kinds)" "T1 stowing
T1 stowed"
  # The ticket worktrees stay on disk, their work as it was.
  assert_equal "$(cat "$t3/three.txt")" three
}

@test "T287: a ticket worktree whose wip ref does not hold its work refuses its task with a stow-failed, and stows once its ref does" {
  local t2 h2
  t2=$(open_ticket 02)
  h2=$(git -C "${t2:?}" rev-parse HEAD)
  run_bin -0 team-checkpoint
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1--02)" "$h2"
  # Off its ticket branch, the checkpoint skips it, so wip/home/T1--02 keeps the old head.
  git -C "${t2:?}" checkout -q -b elsewhere
  echo moved >"$t2/moved.txt"
  git -C "${t2:?}" add moved.txt
  git -C "${t2:?}" commit -q -m "feat: moved"
  : >"$STUB_CALLS/claude.log"

  run_bin -1 --separate-stderr team-stow T1 T2
  local reason="feat/T1-work1--02 (home, ticket 02) is not kept: wip/home/T1--02 on the team home's origin does not hold the head and uncommitted changes of $t2 on feat/T1-work1--02, and a ticket branch is kept only by the checkpoint"
  assert_contains "$stderr" "team-stow: T1 is not stowed: $reason; make the checkpoint keep it (its line above says why it did not), then run team-stow again"
  assert_contains "$output" "checkpoint: T1 home--02: skipped: "
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1--02)" "$h2"
  # Refused after its sessions stopped and its checkpoint: no push of its branch, a stow-failed.
  run -1 git -C "${home_origin:?}" rev-parse -q --verify feat/T1-work1
  run -1 git -C "${home_origin:?}" rev-parse -q --verify feat/T1-work1--02
  assert_equal "$(stow_kinds)" "T1 stowing
T2 stowing
T2 stowed
T1 stow-failed: $reason"

  # Back on its ticket branch, its ref holds its head again, and the run stows it.
  git -C "${t2:?}" checkout -q feat/T1-work1--02
  run_bin -0 --separate-stderr team-stow T1
  assert_contains "$output" "branches: T1 home--02: feat/T1-work1--02 is kept as wip/home/T1--02 at ${h2:0:7}, never pushed"
  assert_equal "$(stowed_events | jq -c 'select(.task == "T1") | .worktrees[1]')" \
    "$(jq -cn --arg h "$h2" '{project: "home", branch: "feat/T1-work1--02", head: $h, ticket: "02"}')"
  assert_equal "$(stowed_events | jq -c 'select(.task == "T1") | .sessions')" '["builder"]'
  run -1 git -C "${home_origin:?}" rev-parse -q --verify feat/T1-work1--02
}

@test "a task worktree and a ticket worktree whose .git files name another git directory are read from the repository's record: the branch pushed, the snapshots kept" {
  local t2 h2 w2
  t2=$(open_ticket 02)
  h2=$(git -C "${t2:?}" rev-parse HEAD)
  echo "real change" >"$wt1/change.txt"
  echo "ticket change" >"$t2/two.txt"
  redirect_worktree_git "$wt1"
  redirect_worktree_git "$t2"
  git -C "${wt1:?}" status >/dev/null
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"
  : >"$STUB_CALLS/claude.log"

  run_bin -0 --separate-stderr team-stow T1
  assert_equal "$stderr" ""
  assert_contains "$output" "branches: T1 home: pushed feat/T1-work1 at ${head1:0:7}"
  assert_contains "$output" "branches: T1 home: uncommitted changes in $wt1 go with the checkpoint's wip/home/T1, which team-resume applies"
  w2=$(git -C "${team_origin:?}" rev-parse wip/home/T1--02)
  assert_contains "$output" "branches: T1 home--02: feat/T1-work1--02 with its uncommitted changes in $t2 is kept as wip/home/T1--02 at ${w2:0:7}, never pushed"
  assert_equal "$(git -C "${home_origin:?}" rev-parse feat/T1-work1)" "$head1"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:change.txt)" "real change"
  assert_equal "$(git -C "${team_origin:?}" rev-parse "$w2^1")" "$h2"
  assert_equal "$(stow_kinds)" "T1 stowing
T1 stowed"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
}
