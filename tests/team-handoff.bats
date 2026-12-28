#!/usr/bin/env bats
# team-handoff: the machine being left stows every open task through team-stow (its workers'
# sessions stopped, its stacks taken down, or only stopped with --here, a checkpoint, its task
# branches pushed, one stowed each), stops and removes the assistant, captures its Claude config,
# commits and pushes the team home, disables its heartbeat, releases the lease and stops teamd; then
# --retire removes the coordinator.
# One git-pool project, home, on a bare origin; home-pc holds the lease on the team home's bare
# origin with its heartbeat enabled, and T1 is open there with a live builder (stubbed claude);
# with_stack gives home a stack block and T1 a running stack (stubbed docker).

load helpers/common
load helpers/docker

setup() {
  sandbox
  home=$(make_repo home)
  printf '.scratch/\n' >"$home/.gitignore"
  git -C "${home:?}" add .gitignore
  git -C "${home:?}" commit -q -m "chore: ignore scratch"
  git -C "${home:?}" push -q origin main
  home_origin=$BATS_TEST_TMPDIR/origin/home.git
  cat >"$TEAM_HOME/projects.toml" <<'TOML'
[home]
repo = "owner/home"
path = "projects/home"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[home.pool]
provider = "git"
slots = ["slots/home/1", "slots/home/2"]
TOML
  # The content scanner's values files for this registry, so a thread's name gets past the scan.
  scan_values_empty
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  team_origin=$(hold_lease home-pc)
  stub_reply curl '{"id":"1563000000000000001"}'
  # The task's thread opens through the door on the stub Discord, as 1563000000000000001 and on.
  discord_stub 1563000000000000001
  fake_service_managers
  "$REPO_ROOT/bin/team-timers" enable >/dev/null
  state=$HOME/.local/state/agent-team
  mkdir -p "$HOME/.claude"
  echo "Shared instructions." >"$HOME/.claude/CLAUDE.md"

  # claude: agents --json --all from sessions.json, and agents --json without the rows marked
  # listed false, as Claude Code leaves out a background session whose turn is done once the
  # daemon settles its process; stop marks a session stopped, rm takes it off the list; no plugins
  # and no marketplaces.
  cat >"$BATS_TEST_TMPDIR/sessions.json" <<'JSON'
[{"id": "3169fcbd", "sessionId": "3169fcbd-1111", "name": "coordinator", "status": "busy", "state": "working"},
 {"id": "81f08540", "sessionId": "81f08540-1111", "name": "T1-builder", "status": "idle", "state": "done"},
 {"id": "22222222", "sessionId": "22222222-1111", "name": "coordinator-notes", "status": "idle", "state": "done"},
 {"id": "44444444", "sessionId": "44444444-1111", "name": "my-T1-builder", "status": "idle", "state": "done"}]
JSON
  stub_script claude <<'SH'
list=$BATS_TEST_TMPDIR/sessions.json
case "$*" in
  'agents --json') jq 'map(select(.listed != false))' "$list" ;;
  'agents --json --all') cat "$list" ;;
  'stop '*) jq --arg id "$2" 'map(if .id == $id then .status = "stopped" else . end)' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'rm '*) jq --arg id "$2" 'map(select(.id != $id))' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'plugin list --json' | 'plugin marketplace list --json') echo '[]' ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 64 ;;
esac
SH

  run_bin -0 team-open home feature feat work "Do the work"
  wt=$HOME/slots/home/1
  launch builder 81f08540
  echo "spec" >"$wt/.scratch/task/spec.md"
  echo "a" >"$wt/a.txt"
  git -C "${wt:?}" add a.txt
  git -C "${wt:?}" commit -q -m "feat: a"
  head=$(git -C "${wt:?}" rev-parse HEAD)
}

# What --retire detaches ends with its test, a failed one too: `go` ends the sleep a test holds it
# in, and the test waits for the rest.
teardown() {
  : >"$BATS_TEST_TMPDIR/go"
  local pid
  for pid in $(own_pids); do
    [[ $(ps -o args= -p "$pid" || true) != *team-handoff-retire* ]] || gone_or_zombie "$pid" || return 1
  done
}

# Log T1's launch of <role> in session <id> on home-pc, as team-worker does.
launch() {
  jq -cn --arg role "$1" --arg session "$2" --arg wt "$HOME/slots/home/1" '{ts: (now | todate), task: "T1",
    event: "launch", role: $role, session: $session, worktree: $wt, toolkits: [], machine: "home-pc"}' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# Give home a stack block and T1 a running stack, stackfix-1, its wrapper committed on T1's branch
# (head moves to that commit).
with_stack() {
  mkdir -p "$wt/scripts"
  cp "$REPO_ROOT/tests/fixtures/stack/compose.sh" "$wt/scripts/compose.sh"
  cp "$REPO_ROOT/tests/fixtures/stack/docker-compose.yml" "$wt/docker-compose.yml"
  git -C "${wt:?}" add scripts docker-compose.yml
  git -C "${wt:?}" commit -q -m "feat: add the stack"
  head=$(git -C "${wt:?}" rev-parse HEAD)
  printf '\n[home.stack]\ncompose = "scripts/compose.sh"\nseed = "scripts/seed.sh"\nlog_services = ["web"]\n' >>"$TEAM_HOME/projects.toml"
  docker_stub "$wt"
  capacity_room $((16 * 1024 * 1024 * 1024))
  run_bin -0 team-stack up --worktree "$wt" --no-seed
}

# The state of each container of stackfix-1, one per line.
stack_states() {
  jq -r '.[] | select(.Config.Labels["com.docker.compose.project"] == "stackfix-1")
    | if .State.Running then "running" else "stopped" end' "$DOCKER_STATE/containers.json"
}

# Log one more T1 event, given as JSON without ts and task.
log_event() {
  jq -c '{ts: (now | todate), task: "T1"} + .' <<<"$1" >>"$TEAM_HOME/ledger.jsonl"
}

# The claude stop and rm calls, one "<verb> <id>" per line.
stops_and_removes() {
  stub_calls claude | jq -r 'select(.[0] == "stop" or .[0] == "rm") | join(" ")'
}

# Whether claude rm was called for the coordinator's session.
coordinator_removed() {
  [[ $(stops_and_removes) == *"rm 3169fcbd"* ]]
}

# The ledger's stowed events, compact, one per line.
stowed_events() {
  jq -c 'select(.event == "stowed")' "$TEAM_HOME/ledger.jsonl"
}

# The content of each message the stub Discord was asked to post, "<channel> <content as JSON>", one
# per line.
discord_posts() {
  [[ -e $DISCORD_STUB_DIR/calls.jsonl ]] || return 0
  jq -r 'select(.method == "POST" and (.path | test("/messages$")))
    | "\(.path | capture("channels/(?<c>[0-9]+)/messages$").c) \(.body.content | tojson)"' "$DISCORD_STUB_DIR/calls.jsonl"
}

# The stub Discord's channel for #assistant.
ASSISTANT_CHANNEL=1570965039278596199

# The subjects of the commits on the team home's origin, newest first.
team_subjects() {
  git -C "${team_origin:?}" log --format=%s dev
}

# Everything a refused handoff must leave as it was: the ledger, the team home's HEAD and status,
# every ref on both origins, the session list and the heartbeat's units.
untouched_state() {
  cat "$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" rev-parse HEAD
  git -C "${TEAM_HOME:?}" status --porcelain
  git -C "${team_origin:?}" for-each-ref --format='%(objectname) %(refname)'
  git -C "${home_origin:?}" for-each-ref --format='%(objectname) %(refname)'
  cat "$BATS_TEST_TMPDIR/sessions.json"
  find "$HOME/.config/systemd" -type f | sort
}

# The message's line after the release, when teamd stopped.
STOPPED='teamd is stopped: the next boot, or `team-resume`, starts it on the current binary.'

# teamd's unit as systemd reads it: active or inactive.
teamd_unit() {
  systemctl --user show agent-team-teamd.service -p ActiveState | cut -d= -f2
}

# systemd refuses to stop teamd's unit; every other call is answered as the setup's stub answers it.
fail_teamd_stop() {
  cp "$STUB_FIXTURES/systemctl.sh" "$BATS_TEST_TMPDIR/systemctl-real.sh"
  stub_script systemctl <<'SH'
case "$*" in
  '--user stop agent-team-teamd.service') echo "Failed to stop agent-team-teamd.service: Connection timed out" >&2; exit 1 ;;
  *) bash "$BATS_TEST_TMPDIR/systemctl-real.sh" "$@" ;;
esac
SH
}

# Interrupt a handoff right after step <n>, run it again, and check it finished exactly once:
# one stowed, one handoff commit, one release, one stop and one rm; a third run changes nothing.
interrupt_after() {
  local lease_commits
  TEAM_HANDOFF_STOP_AFTER=$1 run_bin -1 --separate-stderr team-handoff
  assert_contains "$stderr" "team-handoff: stopped after step $1 (TEAM_HANDOFF_STOP_AFTER)"

  run_bin -0 team-handoff
  [[ ${lines[-3]} == "Released at "* ]]
  assert_equal "${lines[-2]}" "$STOPPED"
  assert_equal "${lines[-1]}" "Config captured: CLAUDE.md (new)."
  assert_equal "$(stowed_events | jq -c 'del(.ts, .v, .writer, .prev)')" \
    "{\"task\":\"T1\",\"event\":\"stowed\",\"machine\":\"home-pc\",\"worktrees\":[{\"project\":\"home\",\"branch\":\"feat/T1-work\",\"head\":\"$head\"}],\"roles\":[\"builder\"],\"sessions\":[\"builder\"],\"cause\":\"handoff\"}"
  assert_equal "$(team_subjects | grep -c '^chore: handoff from home-pc$')" 1
  # The stowed lands in the handoff's own commit, whatever step was interrupted.
  assert_contains "$(git -C "${team_origin:?}" show "$(git -C "${team_origin:?}" log --format=%H --grep '^chore: handoff' dev)" -- ledger.jsonl)" '"event":"stowed"'
  assert_equal "$(git -C "${team_origin:?}" log --format=%s lease | grep -c release)" 1
  assert_equal "$(stops_and_removes)" "stop 81f08540
rm 81f08540"
  assert_equal "$(git -C "${home_origin:?}" rev-parse feat/T1-work)" "$head"
  assert_equal "$(lease_json | jq -r .state)" released
  assert_equal "$(lease_json | jq -c .anchor)" "$(ledger_anchor "$(git -C "${team_origin:?}" log --format=%H --grep '^chore: handoff' dev)")"

  lease_commits=$(git -C "${team_origin:?}" rev-parse lease dev)
  run_bin -0 team-handoff
  assert_equal "${lines[0]}" "lease: released by this handoff already, epoch 1"
  [[ ${lines[-3]} == "Released at "* ]]
  assert_equal "${lines[-2]}" "$STOPPED"
  assert_equal "${lines[-1]}" "Config captured: CLAUDE.md (new)."
  assert_equal "$(git -C "${team_origin:?}" rev-parse lease dev)" "$lease_commits"
  assert_equal "$(stowed_events | wc -l)" 1
}

# Add a session named assistant, <id>, to the session list, in state <state> (done by default), and
# with <listed> false listed only by agents --json --all: live_assistant <id> [<state> [<listed>]]
live_assistant() {
  jq --arg id "$1" --arg state "${2:-done}" --argjson listed "${3:-true}" \
    '. + [{id: $id, sessionId: "\($id)-1111", name: "assistant", status: "idle", state: $state, listed: $listed}]' \
    "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"
}

# Run a handoff, with --here when given, to its assistant step with two assistants live, then
# again to its end: each is stopped and removed after the stow, the coordinator left for --retire,
# and the run again says none is live.
assistant_step() {
  live_assistant a55157a7
  live_assistant b6626818
  TEAM_HANDOFF_STOP_AFTER=3 run_bin -1 --separate-stderr team-handoff "$@"
  [[ $output == *"stowed: T1 "*$'\n'"assistant: stopped a55157a7"$'\n'"assistant: stopped b6626818" ]]
  assert_equal "$(stops_and_removes | grep -v 81f08540)" "stop a55157a7
rm a55157a7
stop b6626818
rm b6626818"
  assert_equal "$(jq -r '.[] | select(.name == "assistant")' "$BATS_TEST_TMPDIR/sessions.json")" ""
  assert_equal "$(jq -r '.[] | select(.name == "coordinator") | .status' "$BATS_TEST_TMPDIR/sessions.json")" busy

  run_bin -0 team-handoff "$@"
  assert_contains "$output" "stow: done earlier in this handoff
assistant: none live
config: "
  assert_equal "$(lease_json | jq -r .state)" released
}

@test "a handoff pushes the task branch, stows the task, stops only its worker, commits the records and releases the lease" {
  make_machine laptop
  echo "steps" >"$TEAM_HOME/manual-steps.md"
  mkdir -p "$TEAM_HOME/projects/home/backlog"
  echo "a story" >"$TEAM_HOME/projects/home/backlog/s.md"
  assert_equal "$(teamd_unit)" active

  run_bin -0 --separate-stderr team-handoff
  assert_equal "$stderr" ""
  assert_equal "${lines[0]}" "lease: home-pc holds the lease, epoch 1"
  assert_contains "$output" "checkpoint: T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_contains "$output" "branches: T1 home: pushed feat/T1-work at ${head:0:7}"
  assert_contains "$output" "stowed: T1 roles builder; home feat/T1-work at ${head:0:7}; cause handoff"
  assert_contains "$output" "config: captured CLAUDE.md (new)"
  assert_contains "$output" "sessions: T1: stopped and removed T1-builder (81f08540)"
  assert_contains "$output" "stacks: T1: no stack"
  # The assistant step follows the stow; with none live it says so.
  [[ $output == *"stowed: T1 "*$'\n'"assistant: none live"$'\n'"config: captured CLAUDE.md (new)"* ]]
  assert_contains "$output" "team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD) chore: handoff from home-pc and pushed dev"
  assert_contains "$output" "heartbeat: "
  assert_contains "$output" "lease: home-pc released the lease, epoch 1"
  [[ ${lines[-3]} =~ ^"Released at "[0-9]{2}:[0-9]{2}" from home-pc. The \`team-resume --wait\` started on the other machine takes the team now; with none running there, run \`team-resume\` there."$ ]]
  assert_equal "${lines[-2]}" "$STOPPED"
  assert_equal "${lines[-1]}" "Config captured: CLAUDE.md (new)."
  # teamd is stopped once the lease it releases through is released.
  [[ $output == *"lease: home-pc released the lease, epoch 1"*$'\n'"teamd: agent-team-teamd stopped"* ]]
  assert_equal "$(teamd_unit)" inactive
  # The workers stop before the checkpoint, so it holds their worktrees' last state.
  [[ $output == *"sessions: T1: stopped and removed T1-builder"*"checkpoint: T1 home: "* ]]

  # Origin has the task branch at the worktree's commit.
  assert_equal "$(git -C "${home_origin:?}" rev-parse feat/T1-work)" "$head"

  # One stowed, with that head and the live builder's role.
  assert_equal "$(stowed_events | jq -c 'del(.ts, .v, .writer, .prev)')" \
    "{\"task\":\"T1\",\"event\":\"stowed\",\"machine\":\"home-pc\",\"worktrees\":[{\"project\":\"home\",\"branch\":\"feat/T1-work\",\"head\":\"$head\"}],\"roles\":[\"builder\"],\"sessions\":[\"builder\"],\"cause\":\"handoff\"}"

  # The worker's session alone was stopped and removed; the coordinator stays for --retire.
  assert_equal "$(stops_and_removes)" "stop 81f08540
rm 81f08540"

  # The team home's origin: the handoff's commit holds the stowed ledger, the scratch, the plan,
  # the captured config, the steps and the backlog, and the checkout is clean.
  assert_equal "$(team_subjects | head -n 1)" "chore: handoff from home-pc"
  assert_contains "$(git -C "${team_origin:?}" show dev:ledger.jsonl)" '"event":"stowed"'
  assert_equal "$(git -C "${team_origin:?}" show dev:tasks/T1/scratch/spec.md)" "spec"
  assert_equal "$(git -C "${team_origin:?}" show dev:machine/claude/CLAUDE.md)" "Shared instructions."
  git -C "${team_origin:?}" cat-file -e dev:tasks/T1/plan.md
  assert_equal "$(git -C "${team_origin:?}" show dev:manual-steps.md)" "steps"
  assert_equal "$(git -C "${team_origin:?}" show dev:projects/home/backlog/s.md)" "a story"
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain)" ""

  # The heartbeat is disabled and the lease is released.
  run -0 "$REPO_ROOT/bin/team-timers" status --json
  assert_equal "$(jq -c '[.installed, .enabled]' <<<"$output")" "[true,false]"
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .state]')" '["home-pc",1,"released"]'

  # The other machine pulls the records, takes the lease, whose anchor its ledger now extends, and
  # finds everything there.
  on_machine laptop git -C "${BATS_TEST_TMPDIR:?}/machines/laptop/team" pull -q
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease take
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .state]')" '["laptop",2,"held"]'
  assert_equal "$(jq -r 'select(.event == "stowed") | .worktrees[0].head' "$BATS_TEST_TMPDIR/machines/laptop/team/ledger.jsonl")" "$head"
}

# Daniel's zone: the message's time is their wall time, and " UTC" follows it when zone.json is bad.
@test "the message's Released at time is the wall time in Daniel's zone, and the UTC time with UTC after it when zone.json is bad" {
  printf '{"zone": "Pacific/Kiritimati"}\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-handoff
  local written
  written=$(jq -r .written_at "$HOME/.local/state/agent-team/lease.json")
  assert_equal "${lines[-3]}" "Released at $(TZ=Pacific/Kiritimati date -d "$written" +%H:%M) from home-pc. The \`team-resume --wait\` started on the other machine takes the team now; with none running there, run \`team-resume\` there."
  # The zone's time is not the machine's (UTC).
  [[ $(TZ=Pacific/Kiritimati date -d "$written" +%H:%M) != "$(date -u -d "$written" +%H:%M)" ]]

  printf 'not json\n' >"$TEAM_HOME/zone.json"
  run_bin -0 team-handoff
  assert_equal "${lines[-3]}" "Released at $(date -u -d "$written" +%H:%M) UTC from home-pc. The \`team-resume --wait\` started on the other machine takes the team now; with none running there, run \`team-resume\` there."
}

@test "a handoff's release leaves the lease released with the anchor of the handoff's commit" {
  local commit lines
  run_bin -0 --separate-stderr team-handoff
  assert_equal "$stderr" ""
  commit=$(git -C "${team_origin:?}" log --format=%H --grep '^chore: handoff' dev)
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$commit"
  # The handoff's commit holds the stowed line, past the ledger end the checkpoint step anchored.
  assert_contains "$(git -C "${team_origin:?}" show "$commit:ledger.jsonl" | tail -n 1)" '"event":"stowed"'
  assert_equal "$(lease_json | jq -c .anchor)" "$(ledger_anchor "$commit")"
  assert_equal "$(lease_json | jq -r .state)" released
  lines=$(lease_json | jq .anchor.lines)
  assert_contains "$output" "lease: home-pc released the lease, epoch 1, anchored at line $lines"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s lease)" "lease: home-pc release, epoch 1, line $lines"
}

@test "the assistant step stops and removes every live assistant after the stow, and says none live on a run again" { assistant_step; }
@test "with --here, the assistant step stops and removes every live assistant too" { assistant_step --here; }

@test "an assistant whose turn is done, listed only with --all, is stopped and removed; a stopped one is left" {
  live_assistant a55157a7 "done" false
  live_assistant c7737929 stopped false
  TEAM_HANDOFF_STOP_AFTER=3 run_bin -1 --separate-stderr team-handoff
  [[ $output == *"stowed: T1 "*$'\n'"assistant: stopped a55157a7" ]]
  assert_equal "$(stops_and_removes | grep -v 81f08540)" "stop a55157a7
rm a55157a7"
  assert_equal "$(jq -r '.[] | select(.name == "assistant") | .id' "$BATS_TEST_TMPDIR/sessions.json")" c7737929
}

@test "an assistant that will not stop, or no session list, refuses the handoff before the config step, with nothing released; a failed removal is said and the handoff goes on" {
  live_assistant a55157a7
  # The setup's stub, which each stub below runs for every other call.
  cp "$STUB_FIXTURES/claude.sh" "$BATS_TEST_TMPDIR/claude-real.sh"
  stub_script claude <<'SH'
case "$*" in
  'stop a55157a7') echo "error: session is busy" >&2; exit 1 ;;
  *) bash "$BATS_TEST_TMPDIR/claude-real.sh" "$@" ;;
esac
SH
  run_bin -1 --separate-stderr team-handoff
  assert_equal "$stderr" "team-handoff: assistant: could not stop a55157a7: error: session is busy; run team-handoff again; nothing was released"
  [[ $output != *"config: "* ]]
  assert_equal "$(lease_json | jq -r .state)" held

  stub_script claude <<'SH'
case "$*" in
  'agents --json --all') echo "error: daemon down" >&2; exit 1 ;;
  *) bash "$BATS_TEST_TMPDIR/claude-real.sh" "$@" ;;
esac
SH
  run_bin -1 --separate-stderr team-handoff
  assert_equal "$stderr" "team-handoff: assistant: cannot read the session list (claude agents --json --all); nothing was released"
  assert_equal "$(lease_json | jq -r .state)" held

  stub_script claude <<'SH'
case "$*" in
  'rm a55157a7') echo "error: cannot remove" >&2; exit 1 ;;
  *) bash "$BATS_TEST_TMPDIR/claude-real.sh" "$@" ;;
esac
SH
  run_bin -0 --separate-stderr team-handoff
  assert_equal "$stderr" "team-handoff: assistant: stopped a55157a7, but claude rm failed (error: cannot remove); remove it by hand; the handoff goes on"
  assert_contains "$output" "stow: done earlier in this handoff
config: "
  assert_equal "$(lease_json | jq -r .state)" released
}

@test "the handoff's commit holds the level record, so Daniel's level holds on the next machine" {
  make_machine laptop
  # The stow's checkpoint (step 2) commits what was there; a level recorded after it is the
  # handoff's.
  TEAM_HANDOFF_STOP_AFTER=3 run_bin -1 team-handoff
  echo '{"ts":"2026-11-01T14:05:00Z","mode":"manual","level":"minor","by":"Daniel","machine":"home-pc"}' >"$TEAM_HOME/level.jsonl"
  run_bin -0 team-handoff
  assert_contains "$(git -C "${team_origin:?}" show --name-only --format= "$(git -C "${team_origin:?}" log --format=%H --grep '^chore: handoff' dev)")" "level.jsonl"
  assert_equal "$(git -C "${team_origin:?}" show dev:level.jsonl | jq -r .level)" minor
}

@test "the handoff's commit holds this machine's usage to now, today's included" {
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/projects" "$HOME/.claude/projects"
  local today=${TEAM_TOKENS_NOW%T*}
  printf '{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":2}},"requestId":"req_T1","timestamp":"%sT00:00:01.000Z","sessionId":"aaaaaaaa"}\n' \
    "$today" >"$HOME/.claude/projects/-home-dan-agent-team/aaaaaaaa.jsonl"
  run_bin -0 --separate-stderr team-handoff
  assert_equal "$stderr" ""
  assert_contains "$output" "checkpoint: usage: read 4 of 4 transcripts; wrote 2 day files; 1 transcript holds today's replies or time, left for a later export"
  assert_contains "$output" "usage: usage/home-pc/$today.jsonl: 1 reply, 1 new
usage: read 1 of 4 transcripts; wrote 1 day file
team home: committed"
  assert_equal "$(git -C "${team_origin:?}" diff-tree -r --no-commit-id --name-only dev -- usage)" "usage/home-pc/$today.jsonl"
  assert_equal "$(git -C "${team_origin:?}" show "dev:usage/home-pc/$today.jsonl" | jq -r .request)" req_T1
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev usage | wc -l)" 3
}

@test "a failed export is said, and the handoff goes on" {
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/projects" "$HOME/.claude/projects"
  mkdir -p "$TEAM_HOME/usage"
  echo "not a directory" >"$TEAM_HOME/usage/home-pc"
  run_bin -0 --separate-stderr team-handoff
  assert_contains "$stderr" "team-handoff: usage: cannot export: "
  assert_contains "$stderr" "; the handoff goes on"
  assert_contains "$output" "lease: home-pc released the lease, epoch 1"
}

@test "a worker that never stowed is stopped before the checkpoint, and its uncommitted changes are stowed as wip/home/T1 on the team home's origin" {
  # The builder edits, adds a file and a secret, and never answers STOW; stopping its session is
  # the last thing that happens to its worktree before the checkpoint.
  echo "edited" >"$wt/a.txt"
  echo "b" >"$wt/b.txt"
  echo "TOKEN=x" >"$wt/.env.local"
  stub_script claude <<'SH'
list=$BATS_TEST_TMPDIR/sessions.json
case "$*" in
  'agents --json' | 'agents --json --all') cat "$list" ;;
  'stop '*) jq --arg id "$2" 'map(if .id == $id then .status = "stopped" else . end)' "$list" >"$list.next" && mv "$list.next" "$list"
    echo "late" >"$HOME/slots/home/1/late.txt" ;;
  'rm '*) jq --arg id "$2" 'map(select(.id != $id))' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'plugin list --json' | 'plugin marketplace list --json') echo '[]' ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 64 ;;
esac
SH

  run_bin -0 --separate-stderr team-handoff
  assert_contains "$output" "checkpoint: T1 home: left out of wip/home/T1, as files that may hold a secret: .env.local"
  assert_contains "$output" "branches: T1 home: uncommitted changes in $wt go with the checkpoint's wip/home/T1, which team-resume applies"
  assert_contains "$output" "branches: T1 home: untracked files that may hold a secret, left out of wip/home/T1, stay on home-pc: .env.local"
  assert_contains "$output" "stowed: T1 roles builder; home feat/T1-work at ${head:0:7} with uncommitted changes"

  # The snapshot holds what the session left as it stopped, the secret aside.
  local wip
  wip=$(git -C "${team_origin:?}" rev-parse wip/home/T1)
  assert_equal "$(git -C "${team_origin:?}" rev-parse "$wip^")" "$head"
  assert_equal "$(git -C "${team_origin:?}" show "$wip:a.txt")" "edited"
  assert_equal "$(git -C "${team_origin:?}" show "$wip:late.txt")" "late"
  assert_equal "$(git -C "${team_origin:?}" ls-tree --name-only "$wip" | paste -sd ' ')" ".gitignore README.md a.txt b.txt late.txt"
  assert_equal "$(stowed_events | jq -c 'del(.ts, .v, .writer, .prev)')" "$(jq -cn --arg h "$head" --arg wt "$wt" '{task: "T1", event: "stowed",
    machine: "home-pc", worktrees: [{project: "home", branch: "feat/T1-work", head: $h, uncommitted: true}],
    roles: ["builder"], sessions: ["builder"], note: "untracked files left out of wip/home/T1 stay on home-pc in \($wt): .env.local",
    cause: "handoff"}')"
}

@test "the final message lists the config captured and what was left to Daniel, again on a run after the release" {
  jq -n '{env: {API_TOKEN: "x"}}' >"$HOME/.claude/settings.json"
  run_bin -0 --separate-stderr team-handoff
  assert_contains "$stderr" "team-handoff: config: team-config capture did not capture everything; the handoff goes on
team-handoff: config: settings.json left to Daniel: it has an env key, which may hold a secret"
  assert_equal "$(printf '%s\n' "${lines[@]: -2}")" "Config captured: CLAUDE.md (new).
Config: settings.json left to Daniel: it has an env key, which may hold a secret."
  [[ ! -e $TEAM_HOME/machine/claude/settings.json ]]

  run_bin -0 team-handoff
  assert_equal "$(printf '%s\n' "${lines[@]: -2}")" "Config captured: CLAUDE.md (new).
Config: settings.json left to Daniel: it has an env key, which may hold a secret."
}

@test "a live ops session is ended with team-ops-end, its transcript and answer deleted, and never stowed" {
  # T1's ops session, on Daniel's request, beside its builder: a transcript and an answer file.
  local uuid=6f93fe38-4a6e-4b35-8f39-776a26bc624b transcript
  transcript=$HOME/.claude/projects/-slots-home-1/$uuid.jsonl
  mkdir -p "${transcript%.jsonl}" "$wt/.scratch"
  echo '{"query": "results"}' >"$transcript"
  echo "42 markets" >"$wt/.scratch/answer.md"
  jq --arg uuid "$uuid" --arg wt "$wt" '. + [{id: "6f93fe38", sessionId: $uuid, name: "T1-ops", status: "idle",
    state: "done", cwd: $wt}]' "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"
  stub_script claude <<'SH'
list=$BATS_TEST_TMPDIR/sessions.json
case "$*" in
  'agents --json' | 'agents --json --all') cat "$list" ;;
  'stop '*) jq --arg id "$2" 'map(if .id == $id then .status = "stopped" else . end)' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'rm '*) jq --arg id "$2" 'map(select(.id != $id))' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'plugin list --json' | 'plugin marketplace list --json') echo '[]' ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 64 ;;
esac
SH

  run_bin -0 --separate-stderr team-handoff
  assert_contains "$output" "sessions: T1: ended T1-ops with team-ops-end, its transcript and answer deleted; if its answer had not reached Daniel, Daniel asks again"
  assert_contains "$output" "sessions: T1: stopped and removed T1-builder (81f08540)"
  [[ ! -e $transcript && ! -e ${transcript%.jsonl} && ! -e $wt/.scratch/answer.md ]]
  assert_equal "$(stowed_events | jq -c .roles)" '["builder"]'
  assert_equal "$(jq -r '.[].name' "$BATS_TEST_TMPDIR/sessions.json")" "coordinator
coordinator-notes
my-T1-builder"
}

@test "an ops session team-ops-end cannot end refuses the handoff, naming it, with nothing released" {
  jq '. + [{id: "6f93fe38", name: "T1-ops", status: "idle", state: "done"}]' "$BATS_TEST_TMPDIR/sessions.json" \
    >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"
  stub_script claude <<'SH'
list=$BATS_TEST_TMPDIR/sessions.json
case "$*" in
  'agents --json' | 'agents --json --all') cat "$list" ;;
  'stop '*) jq --arg id "$2" 'map(if .id == $id then .status = "stopped" else . end)' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'rm '*) jq --arg id "$2" 'map(select(.id != $id))' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 64 ;;
esac
SH
  run_bin -1 --separate-stderr team-handoff
  assert_equal "$stderr" "team-stow: T1 is not stowed: could not end T1-ops with team-ops-end (cannot resolve the full session uuid of T1-ops (6f93fe38); nothing deleted)
team-handoff: stow: T1 is not stowed, as team-stow says; fix what it names, then run team-handoff again; nothing was released"
  assert_equal "$(lease_json | jq -r .state)" held
  assert_equal "$(stowed_events)" ""
}

@test "--json prints the facts, with the step lines on stderr" {
  run_bin -0 --separate-stderr team-handoff --json
  assert_contains "$stderr" "stowed: T1 roles builder"
  assert_equal "$(jq -c '{machine, epoch, tasks}' <<<"$output")" \
    "{\"machine\":\"home-pc\",\"epoch\":1,\"tasks\":[{\"task\":\"T1\",\"worktrees\":[{\"project\":\"home\",\"branch\":\"feat/T1-work\",\"head\":\"$head\"}],\"roles\":[\"builder\"],\"sessions\":[\"builder\"]}]}"
  [[ $(jq -r .released_at <<<"$output") =~ ^[0-9-]+T[0-9:]+Z$ ]]
  assert_contains "$(jq -r .message <<<"$output")" "from home-pc. The \`team-resume --wait\` started on the other machine takes the team now; with none running there, run \`team-resume\` there."
  assert_equal "$(jq -c .captured <<<"$output")" '["Config captured: CLAUDE.md (new)."]'
  assert_equal "$(jq -r .teamd <<<"$output")" "$STOPPED"
  assert_contains "$stderr" "teamd: agent-team-teamd stopped"
}

@test "the release line is posted in #assistant after the release and before teamd stops, and the ledger gains no line for it" {
  run_bin -0 --separate-stderr team-handoff
  assert_equal "$stderr" ""
  [[ ${lines[-3]} == "Released at "* ]]
  assert_equal "$(discord_posts)" "$ASSISTANT_CHANNEL $(jq -nc --arg m "${lines[-3]}" '$m')"
  assert_equal "$(jq -r .done "$state/handoff.json")" 8
  assert_equal "$(jq -r .posted "$state/handoff.json")" true
  assert_equal "$(jq -r 'select(.event == "effect-claimed") | .target' "$TEAM_HOME/ledger.jsonl" | grep -c assistant || true)" 0
  # The post goes through teamd, so it was made before the unit stopped.
  assert_equal "$(teamd_unit)" inactive
  assert_equal "$(grep -c 'release line\|Released at' "$TEAM_HOME/ledger.jsonl" || true)" 0
}

@test "--thread names the thread that asked for the restart, and the line goes there" {
  run_bin -0 --separate-stderr team-handoff --here --thread 1577000000000000042
  assert_equal "$stderr" ""
  assert_equal "$(discord_posts | cut -d' ' -f1)" 1577000000000000042
  assert_contains "$(discord_posts)" "for a restart here. After the restart, run \`team-resume\` here."
}

# --thread is this run's alone, kept in no record: after a run interrupted before the post, the line
# goes where the run again's own --thread says.
thread_after_interrupt() { # <channel the line goes to> <the run again's args>...
  TEAM_HANDOFF_STOP_AFTER=6 run_bin -1 --separate-stderr team-handoff --thread 1577000000000000042
  assert_equal "$(discord_posts)" ""
  run_bin -0 --separate-stderr team-handoff "${@:2}"
  assert_equal "$(discord_posts | cut -d' ' -f1)" "$1"
}

@test "a run again that names the same --thread posts the line there" {
  thread_after_interrupt 1577000000000000042 --thread 1577000000000000042
}

@test "a run again without --thread posts the line in the channel" {
  thread_after_interrupt "$ASSISTANT_CHANNEL"
}

@test "--thread takes digits and only a run that releases" {
  run_bin -2 --separate-stderr team-handoff --thread abc
  assert_equal "$stderr" "team-handoff: usage: team-handoff [--here] [--json] [--thread <id>] | --check | --retire"
  run_bin -2 --separate-stderr team-handoff --thread
  run_bin -2 --separate-stderr team-handoff --check --thread 1577000000000000042
  run_bin -2 --separate-stderr team-handoff --retire --thread 1577000000000000042
  assert_equal "$(discord_posts)" ""
}

@test "a post Discord refuses is said in one line and the handoff goes on; with teamd stopped, a run again posts nothing" {
  printf '%s\n' '{"status": 403, "body": {"message": "Missing Access", "code": 50001}}' \
    >"$DISCORD_STUB_DIR/answer-POST-channels_${ASSISTANT_CHANNEL}_messages.json"
  run_bin -0 --separate-stderr team-handoff
  [[ $stderr == "team-handoff: assistant post: "*"Missing Access"*"; the handoff goes on" ]]
  assert_equal "$(wc -l <<<"$stderr")" 1
  [[ ${lines[-3]} == "Released at "* ]]
  assert_equal "$(jq -r .posted "$state/handoff.json")" false
  assert_equal "$(lease_json | jq -r .state)" released
  assert_equal "$(teamd_unit)" inactive

  # As the machine runs it: the handoff stopped teamd, and the binary itself starts none.
  rm -f "$DISCORD_STUB_DIR/answer-POST-channels_${ASSISTANT_CHANNEL}_messages.json"
  teamd_test_stop
  TEAM_CLI=$TEAM_CLI_FOR_TESTS run_bin -0 --separate-stderr team-handoff
  assert_equal "$stderr" "team-handoff: assistant post: teamd is not running for $TEAM_HOME: teamd service start, or team-timers enable to install it; the handoff goes on"
  [[ ${lines[-3]} == "Released at "* ]]
  assert_equal "$(discord_posts | wc -l)" 1
  assert_equal "$(jq -r .posted "$state/handoff.json")" false
}

@test "a run again after the line was posted posts it no second time" {
  TEAM_HANDOFF_STOP_AFTER=8 run_bin -1 --separate-stderr team-handoff
  assert_equal "$(discord_posts | wc -l)" 1
  teamd_test_stop
  run_bin -0 --separate-stderr team-handoff
  assert_equal "$(discord_posts | wc -l)" 1
  run_bin -0 --separate-stderr team-handoff
  assert_equal "$(discord_posts | wc -l)" 1
}

@test "a teamd that will not stop is said, the message naming the command, and a run again stops it" {
  fail_teamd_stop
  run_bin -0 --separate-stderr team-handoff
  [[ $stderr == "team-handoff: teamd: systemctl --user stop "*"Connection timed out; the lease is released" ]]
  [[ ${lines[-3]} == "Released at "* ]]
  [[ ${lines[-2]} == "teamd did not stop: systemctl --user stop "*"Connection timed out; run \`$REPO_ROOT/target/release/teamd service stop\` before the machine shuts down." ]]
  assert_equal "$(lease_json | jq -r .state)" released
  assert_equal "$(jq .done "$state/handoff.json")" 7

  stub_script systemctl <<'SH'
exec bash "$BATS_TEST_TMPDIR/systemctl-real.sh" "$@"
SH
  run_bin -0 --separate-stderr team-handoff
  assert_equal "$stderr" ""
  assert_equal "${lines[-2]}" "$STOPPED"
  assert_equal "$(teamd_unit)" inactive
  assert_equal "$(jq .done "$state/handoff.json")" 8
}

@test "a release step 1 reads through teamd is recorded as step 7 before teamd stops" {
  TEAM_HANDOFF_STOP_AFTER=7 run_bin -1 --separate-stderr team-handoff
  # As interrupted between the release and its record.
  jq '.done = 6' "$state/handoff.json" >"$BATS_TEST_TMPDIR/progress"
  cp "$BATS_TEST_TMPDIR/progress" "$state/handoff.json"
  fail_teamd_stop

  run_bin -0 --separate-stderr team-handoff
  assert_equal "${lines[0]}" "lease: released by this handoff already, epoch 1"
  assert_equal "$(jq .done "$state/handoff.json")" 7
}

@test "a run again after teamd stopped reads the release from this machine's record, and starts no teamd" {
  TEAM_HANDOFF_STOP_AFTER=8 run_bin -1 --separate-stderr team-handoff
  assert_contains "$stderr" "team-handoff: stopped after step 8 (TEAM_HANDOFF_STOP_AFTER)"
  teamd_test_stop

  run_bin -0 --separate-stderr team-handoff
  assert_equal "$stderr" ""
  assert_equal "${lines[0]}" "lease: released by this handoff already, epoch 1"
  [[ ${lines[-3]} == "Released at "* ]]
  assert_equal "${lines[-2]}" "$STOPPED"
  flock -n "$(teamd_test_instance)" true
}

@test "a handoff takes T1's stack down, its logs saved" {
  with_stack
  assert_equal "$(stack_states)" running
  run_bin -0 --separate-stderr team-handoff
  # The saved logs stay on this machine: the checkpoint leaves them out of the archive.
  assert_equal "$stderr" ""
  assert_contains "$output" "checkpoint: T1 home: left out of tasks/T1/scratch: stack-logs (stack logs)"
  assert_contains "$output" "stacks: T1 home: stackfix-1 is removed, its logs in $wt/.scratch/task/stack-logs"
  assert_equal "$(stack_states)" ""
  assert_equal "$(lease_json | jq -r .state)" released
}

@test "a stack that will not go down is said, and the handoff goes on" {
  with_stack
  docker_fail "compose down" "Error response from daemon: cannot remove the container"
  run_bin -0 --separate-stderr team-handoff
  assert_contains "$stderr" "team-stow: stacks: T1 home: "
  assert_contains "$stderr" "team-handoff: stow: every task is stowed, but team-stow failed a step, as it says; the handoff goes on"
  assert_contains "$output" "stowed: T1 roles builder; home feat/T1-work at ${head:0:7}; cause handoff"
  assert_equal "$(lease_json | jq -r .state)" released
}

@test "--here, the shutdown: T1's stack is stopped with its data kept, and the message says to run team-resume here after the restart" {
  with_stack
  run_bin -0 --separate-stderr team-handoff --here --json
  assert_contains "$stderr" "sessions: T1: stopped and removed T1-builder (81f08540)"
  assert_contains "$stderr" "stacks: T1 home: stackfix-1 is stopped, its data kept"
  assert_contains "$stderr" "stowed: T1 roles builder; home feat/T1-work at ${head:0:7}; cause handoff"
  assert_equal "$(stack_states)" stopped
  assert_equal "$(jq -c '{machine, epoch, here, tasks: [.tasks[] | {task, roles}]}' <<<"$output")" \
    '{"machine":"home-pc","epoch":1,"here":true,"tasks":[{"task":"T1","roles":["builder"]}]}'
  [[ $(jq -r .message <<<"$output") =~ ^"Released at "[0-9]{2}:[0-9]{2}" from home-pc for a restart here. After the restart, run \`team-resume\` here."$ ]]
  assert_equal "$(jq -r .teamd <<<"$output")" "$STOPPED"
  [[ $stderr == *"lease: home-pc released the lease, epoch 1"*$'\n'"teamd: agent-team-teamd stopped"* ]]
  assert_equal "$(teamd_unit)" inactive
  assert_equal "$(git -C "${home_origin:?}" rev-parse feat/T1-work)" "$head"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","released"]'
  run -0 "$REPO_ROOT/bin/team-timers" status --json
  assert_equal "$(jq -c .enabled <<<"$output")" false

  # Run again after the release, it says the same message.
  run_bin -0 team-handoff --here
  [[ ${lines[-3]} == "Released at "*" from home-pc for a restart here. After the restart, run \`team-resume\` here." ]]
  assert_equal "${lines[-2]}" "$STOPPED"
}

@test "a handoff past its stow finishes only as it began, with or without --here" {
  with_stack
  TEAM_HANDOFF_STOP_AFTER=2 run_bin -1 team-handoff --here
  assert_equal "$(stack_states)" stopped
  run_bin -1 --separate-stderr team-handoff
  assert_equal "$stderr" "team-handoff: this handoff began with --here, for a restart here, and stowed with the stacks kept; finish it with team-handoff --here"
  assert_equal "$(lease_json | jq -r .state)" held
  run_bin -0 team-handoff --here
  assert_contains "$output" "stow: done earlier in this handoff"
  assert_equal "$(stack_states)" stopped
  assert_equal "$(lease_json | jq -r .state)" released
}

@test "--json of a handoff to another machine says here: false" {
  run_bin -0 --separate-stderr team-handoff --json
  assert_equal "$(jq -c .here <<<"$output")" false
}

@test "stowed.roles names the unfinished work, not the sessions: a finished reviewer's live session is a session only" {
  # A reviewer reviewed and reported DONE, its session still listed; the builder fixes findings.
  launch reviewer 6493aef7
  log_event '{"event": "review", "verdict": "findings", "head": "abc1234"}'
  log_event '{"event": "done", "role": "reviewer", "session": "6493aef7"}'
  launch builder 85353e1e
  jq '. + [{id: "6493aef7", sessionId: "6493aef7-1111", name: "T1-reviewer", status: "idle", state: "done"}]' \
    "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"

  run_bin -0 team-handoff
  assert_contains "$output" "stowed: T1 roles builder; home feat/T1-work at ${head:0:7}; cause handoff"
  assert_equal "$(stowed_events | jq -c '{roles, sessions}')" '{"roles":["builder"],"sessions":["builder","reviewer"]}'
}

@test "a builder that delivered its PR is finished: the task is stowed with no role, its session kept as a session" {
  log_event "$(jq -cn --arg head "$head" '{event: "pr", url: "https://github.com/owner/home/pull/1", head: $head}')"

  run_bin -0 team-handoff
  assert_contains "$output" "stowed: T1 roles none; home feat/T1-work at ${head:0:7}"
  assert_equal "$(stowed_events | jq -c '{roles, sessions}')" '{"roles":[],"sessions":["builder"]}'
}

@test "a task branch that has diverged from origin refuses the handoff before its worker stops, with nothing released" {
  git -C "${wt:?}" push -q origin feat/T1-work
  git -C "${wt:?}" reset -q --hard HEAD~1
  echo "b" >"$wt/b.txt"
  git -C "${wt:?}" add b.txt
  git -C "${wt:?}" commit -q -m "feat: b"
  local ours
  ours=$(git -C "${wt:?}" rev-parse HEAD)

  run_bin -1 --separate-stderr team-handoff
  assert_equal "$stderr" "team-stow: T1 is not stowed: feat/T1-work (home) has diverged from origin: 1 commits here and 1 there; bring it level with origin, then run team-stow again
team-handoff: stow: T1 is not stowed, as team-stow says; fix what it names, then run team-handoff again; nothing was released"
  assert_equal "$(git -C "${home_origin:?}" rev-parse feat/T1-work)" "$head"
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$ours"
  assert_equal "$(stowed_events)" ""
  assert_equal "$(stops_and_removes)" ""
  assert_equal "$(lease_json | jq -r .state)" held
  run -0 "$REPO_ROOT/bin/team-timers" status --json
  assert_equal "$(jq -c .enabled <<<"$output")" true
}

@test "interrupted after step 1, a run again finishes the handoff once" { interrupt_after 1; }
@test "interrupted after step 2, a run again finishes the handoff once" { interrupt_after 2; }
@test "interrupted after step 3, a run again finishes the handoff once" { interrupt_after 3; }
@test "interrupted after step 4, a run again finishes the handoff once" { interrupt_after 4; }
@test "interrupted after step 5, a run again finishes the handoff once" { interrupt_after 5; }
@test "interrupted after step 6, a run again finishes the handoff once" { interrupt_after 6; }
@test "interrupted after step 7, a run again finishes the handoff once" { interrupt_after 7; }
@test "interrupted after step 8, a run again finishes the handoff once" { interrupt_after 8; }

@test "a machine that does not hold the lease, or cannot reach GitHub, refuses and changes nothing" {
  local before
  before=$(untouched_state)
  make_machine laptop
  on_machine laptop run_bin -1 --separate-stderr team-handoff --check
  assert_contains "$stderr" "team-handoff: laptop does not hold the lease: home-pc holds it"
  assert_contains "$stderr" "; nothing changed"
  on_machine laptop run_bin -1 --separate-stderr team-handoff
  assert_contains "$stderr" "team-handoff: laptop does not hold the lease: home-pc holds it"
  assert_equal "$(untouched_state)" "$before"

  # The holder's own --check passes and changes nothing.
  run_bin -0 team-handoff --check
  assert_equal "$output" "lease: home-pc holds the lease, epoch 1"
  assert_equal "$(untouched_state)" "$before"

  # Released by hand, not by a handoff: refused.
  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -1 --separate-stderr team-handoff
  assert_contains "$stderr" "the lease is released (last held by home-pc, epoch 1)"
  run -0 "$REPO_ROOT/bin/team" lease take

  # Offline.
  before=$(untouched_state)
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 --separate-stderr team-handoff --check
  grep -q '^team-handoff: GitHub is unreachable (.*; no handoff while the lease is unconfirmed$' <<<"$stderr"
  run_bin -75 --separate-stderr team-handoff
  grep -q '^team-handoff: GitHub is unreachable (.*; no handoff while the lease is unconfirmed$' <<<"$stderr"
  git -C "${TEAM_HOME:?}" remote set-url origin "$team_origin"
  assert_equal "$(untouched_state)" "$before"
  assert_equal "$(stops_and_removes)" ""
}

@test "with no teamd serving it refuses in the lease command's own words, and changes nothing" {
  local before why
  # The binary itself, whose call starts no teamd for the test.
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  teamd_test_stop
  before=$(untouched_state)
  why="teamd is not running for $TEAM_HOME: teamd service start, or team-timers enable to install it"
  run_bin -75 --separate-stderr team-handoff --check
  assert_equal "$stderr" "team-handoff: $why; no handoff while the lease is unconfirmed"
  run_bin -75 --separate-stderr team-handoff
  assert_equal "$stderr" "team-handoff: $why; no handoff while the lease is unconfirmed"
  assert_equal "$(untouched_state)" "$before"
  assert_equal "$(stops_and_removes)" ""
}

@test "a lease command that exits 75 and says nothing is named by its verb" {
  local verb stand_in=$REPO_ROOT/tests/helpers/team-lease-75
  for verb in check status; do
    TEAM_CLI=$stand_in TEAM_TEST_LEASE_75=$verb run_bin -75 --separate-stderr team-handoff --check
    assert_equal "$stderr" "team-handoff: team lease $verb exited 75 and said nothing; no handoff while the lease is unconfirmed"
  done
  TEAM_CLI=$stand_in TEAM_TEST_LEASE_75=release run_bin -75 --separate-stderr team-handoff
  assert_contains "$stderr" "team-handoff: release: team lease release exited 75 and said nothing; run team-handoff again"
}

@test "only the first line a lease command says is its reason" {
  TEAM_CLI=$REPO_ROOT/tests/helpers/team-lease-75 TEAM_TEST_LEASE_75=check \
    TEAM_TEST_LEASE_75_SAYS=$'team-lease: the first line\nteam-lease: the second line' \
    run_bin -75 --separate-stderr team-handoff --check
  assert_equal "$stderr" "team-handoff: the first line; no handoff while the lease is unconfirmed"
}

@test "--retire returns at once, then stops and removes the coordinator's session, the ledger as it was at the release" {
  run_bin -1 --separate-stderr team-handoff --retire
  assert_equal "$stderr" "team-handoff: home-pc still holds the lease; run team-handoff first"
  run_bin -0 team-handoff
  : >"$STUB_CALLS/claude.log"
  # The release's anchor is the end of the ledger it released, which nothing appends to after it.
  local released=$BATS_TEST_TMPDIR/released.jsonl
  cp "$TEAM_HOME/ledger.jsonl" "$released"
  assert_equal "$(wc -l <"$released")" "$(lease_json | jq .anchor.lines)"

  # The detached process's 3 s now lasts until the test makes `go` (2 minutes at most), so a
  # --retire that waited for that process would return only after its stop and rm.
  cat >"$BATS_TEST_TMPDIR/stubs/sleep" <<EOF
#!/usr/bin/env bash
[[ \$* == 3 ]] || exec "$PAUSE_SLEEP" "\$@"
: >"$BATS_TEST_TMPDIR/held"
for ((i = 0; i < 1200; i++)); do
  [[ ! -e "$BATS_TEST_TMPDIR/go" ]] || exit 0
  "$PAUSE_SLEEP" 0.1
done
EOF
  chmod +x "$BATS_TEST_TMPDIR/stubs/sleep"

  run_bin -0 team-handoff --retire
  assert_contains "$output" "the coordinator (3169fcbd) is stopped and removed in 3s"
  assert_equal "$(stops_and_removes)" ""

  : >"$BATS_TEST_TMPDIR/go"
  wait_for_condition 61 "the detached process to remove the coordinator (rm 3169fcbd)" coordinator_removed
  [[ -e $BATS_TEST_TMPDIR/held ]]
  assert_equal "$(stops_and_removes)" "stop 3169fcbd
rm 3169fcbd"
  assert_contains "$(cat "$state/retire.log")" "retiring 3169fcbd"
  cmp "$TEAM_HOME/ledger.jsonl" "$released"
}

# Set <key> of the session named <name> in the session list to the JSON <value>:
# set_session <name> <key> <value>
set_session() {
  jq --arg name "$1" --arg key "$2" --argjson value "$3" 'map(if .name == $name then .[$key] = $value else . end)' \
    "$BATS_TEST_TMPDIR/sessions.json" >"$BATS_TEST_TMPDIR/sessions.next"
  mv "$BATS_TEST_TMPDIR/sessions.next" "$BATS_TEST_TMPDIR/sessions.json"
}

@test "--retire stops and removes a coordinator whose turn is done, listed only with --all; a stopped one is no live session, and no session list refuses" {
  run_bin -0 team-handoff
  : >"$STUB_CALLS/claude.log"
  set_session coordinator listed false
  set_session coordinator state '"stopped"'
  run_bin -1 --separate-stderr team-handoff --retire
  assert_equal "$stderr" "team-handoff: no live session is named coordinator"

  set_session coordinator state '"done"'
  run_bin -0 team-handoff --retire
  assert_contains "$output" "the coordinator (3169fcbd) is stopped and removed in 3s"
  wait_for_condition 11 "the detached process to remove the coordinator (rm 3169fcbd)" coordinator_removed
  assert_equal "$(stops_and_removes)" "stop 3169fcbd
rm 3169fcbd"

  cp "$STUB_FIXTURES/claude.sh" "$BATS_TEST_TMPDIR/claude-real.sh"
  stub_script claude <<'SH'
case "$*" in
  'agents --json --all') echo "error: daemon down" >&2; exit 1 ;;
  *) bash "$BATS_TEST_TMPDIR/claude-real.sh" "$@" ;;
esac
SH
  run_bin -1 --separate-stderr team-handoff --retire
  assert_equal "$stderr" "team-handoff: cannot read the session list (claude agents --json --all)"
}

@test "a handoff's stow stops and removes a worker whose turn is done, listed only with --all" {
  set_session T1-builder listed false
  run_bin -0 --separate-stderr team-handoff
  assert_contains "$output" "sessions: T1: stopped and removed T1-builder (81f08540)"
  assert_equal "$(stops_and_removes)" "stop 81f08540
rm 81f08540"
  assert_equal "$(stowed_events | jq -c .sessions)" '["builder"]'
}

@test "it needs a machine name, and refuses a malformed command line" {
  run_bin -2 team-handoff --now
  assert_equal "$output" "team-handoff: usage: team-handoff [--here] [--json] [--thread <id>] | --check | --retire"
  run_bin -2 team-handoff --check --json
  run_bin -2 team-handoff --here --check
  run_bin -2 team-handoff --retire --here
  run_bin -2 team-handoff --json --json
  rm "$HOME/.config/agent-team/machine"
  run_bin -1 team-handoff --check
  assert_contains "$output" "this machine has no team name"
}
