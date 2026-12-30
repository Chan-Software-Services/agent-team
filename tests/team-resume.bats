#!/usr/bin/env bats
# team-resume: the machine taking the team over reads the lease, runs the doctor, waits for or
# refuses another machine's fresh lease, pulls the team home and the code checkout, applies the
# config, takes the lease, enables the heartbeat, makes each open task's worktrees here, writes the
# report and starts the coordinator, then the assistant. Two machines: home-pc (this sandbox's HOME)
# opens T1 in a git pool project, home, with a live builder and a pushed commit; laptop
# (make_machine) resumes, from a code checkout of the test's own (code_checkout). The doctor is a
# stub (TEAM_DOCTOR) whose lines a test sets; claude is a stub with a session list per machine, and
# each machine's coordinator Discord access file names Daniel, so claude-assistant starts.

load helpers/common
load helpers/treehouse

setup() {
  sandbox
  home=$(make_repo home)
  printf '.scratch/\n' >"$home/.gitignore"
  git -C "${home:?}" add .gitignore
  git -C "${home:?}" commit -q -m "chore: ignore scratch"
  git -C "${home:?}" push -q origin main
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
  mkdir -p "$HOME/.claude"
  echo "Shared instructions." >"$HOME/.claude/CLAUDE.md"

  # claude: each machine's sessions in its own HOME's sessions.json, with --all too; --bg adds
  # one, but in a root listed in $BATS_TEST_TMPDIR/untrusted; stop marks it stopped (its status
  # and its state, as --all reports it), rm takes it off; no plugins, no marketplaces and no MCP
  # servers.
  echo '[{"id": "3169fcbd", "name": "coordinator", "status": "busy"},
    {"id": "81f08540", "name": "T1-builder", "status": "idle"}]' >"$HOME/sessions.json"
  stub_script claude <<'SH'
list=$HOME/sessions.json
[[ -e $list ]] || echo '[]' >"$list"
case "$*" in
  'agents --json' | 'agents --json --all') cat "$list" ;;
  'stop '*) jq --arg id "$2" 'map(if .id == $id then .status = "stopped" | .state = "stopped" else . end)' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'rm '*) jq --arg id "$2" 'map(select(.id != $id))' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  'plugin list --json' | 'plugin marketplace list --json') echo '[]' ;;
  'mcp list') echo 'No MCP servers configured. Use `claude mcp add` to add a server.' ;;
  '--bg --name '*)
    if grep -qxF "$PWD" "$BATS_TEST_TMPDIR/untrusted" 2>/dev/null; then
      echo "Error: Workspace not trusted. Run claude here once and accept the trust dialog." >&2
      exit 1
    fi
    id=7c3e9a10
    [[ $3 != assistant ]] || id=a55157a7
    jq --arg id "$id" --arg name "$3" '. + [{id: $id, name: $name, status: "idle"}]' "$list" >"$list.next" && mv "$list.next" "$list"
    echo "Started background session $id ($3)" ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 64 ;;
esac
SH

  # The doctor: prints doctor.json (all PASS unless a test writes it), fails on a FAIL, and logs
  # each run with the machine's HOME.
  export TEAM_DOCTOR=$BATS_TEST_TMPDIR/doctor
  cat >"$TEAM_DOCTOR" <<'SH'
#!/usr/bin/env bash
echo "$HOME" >>"$BATS_TEST_TMPDIR/doctor.runs"
cat "$BATS_TEST_TMPDIR/doctor.json"
jq -e 'all(.verdict != "FAIL")' "$BATS_TEST_TMPDIR/doctor.json" >/dev/null
SH
  chmod +x "$TEAM_DOCTOR"
  doctor_says '{"check": "machine", "verdict": "PASS", "reason": "laptop", "fix": ""}' \
    '{"check": "lease", "verdict": "WARN", "reason": "released, epoch 1", "fix": "team lease take"}'

  run_bin -0 team-open home feature feat work "Do the work"
  wt=$HOME/slots/home/1
  echo "spec" >"$wt/.scratch/task/spec.md"
  echo "a" >"$wt/a.txt"
  git -C "${wt:?}" add a.txt
  git -C "${wt:?}" commit -q -m "feat: a"
  head=$(git -C "${wt:?}" rev-parse HEAD)
  # The live builder's launch, as team-worker logs it.
  jq -cn --arg wt "$wt" '{ts: (now | todate), task: "T1", event: "launch", role: "builder", session: "81f08540",
    worktree: $wt, toolkits: [], machine: "home-pc"}' >>"$TEAM_HOME/ledger.jsonl"

  make_machine laptop
  laptop=$BATS_TEST_TMPDIR/machines/laptop
  # laptop's teamd is installed and running, as team-bootstrap leaves a machine.
  on_machine laptop "$TEAMD_FOR_TESTS" service ensure >/dev/null
  daniel_heard "$HOME"
  daniel_heard "$laptop/home"
  code_checkout
}

# The coordinator's Discord access file in <home>, with Daniel's id, which claude-assistant reads.
daniel_heard() {
  echo '{"dmPolicy": "allowlist", "allowFrom": ["757"], "groups": {}, "pending": {}}' \
    >"$1/.claude/channels/discord/access.json"
}

# The report the last run wrote, as its report line names it: reported
reported() {
  sed -n 's/^report: //p' <<<"$output"
}

# A --wait run a failed test left waiting would hold the bats run open for good. It runs from the
# code checkout setup made, $BATS_TEST_TMPDIR/code, so the kill is bound by owner and that path.
teardown() {
  pkill -U "$(id -u)" -f "$BATS_TEST_TMPDIR/code/bin/team-resume" 2>/dev/null || true
}

# doctor_says <check json>...: what the doctor stub prints.
doctor_says() {
  printf '%s\n' "$@" | jq -s . >"$BATS_TEST_TMPDIR/doctor.json"
}

# The refusal of a wait that the relaunch of T1's stopped worker would go past: refused_wait <state>
refused_wait() {
  printf '%s' "team-log: T1's worker $1, and a wait logged now would not keep it from being relaunched: log Daniel's word as held message=<their message id>, ask Daniel a question with team ask, and log a wait on anyone else after the task's stowed or its worker's next launch"
}

# A wait on <who> is refused with <state> and logs nothing: refuses_wait <who> <state>
refuses_wait() {
  local before
  before=$(cat "$TEAM_HOME/ledger.jsonl")
  run_bin -1 --separate-stderr team-log T1 waiting "on=$1" "reason=parked"
  assert_equal "$stderr" "$(refused_wait "$2")"
  assert_equal "$(cat "$TEAM_HOME/ledger.jsonl")" "$before"
}

# The run's lines on what stands on T1: task_lines
task_lines() {
  grep -E '^T1: (on hold|unanswered ask|(waiting|blocked|held)( on| since))' <<<"$output" || true
}

# home-pc hands off, as its coordinator's handoff skill runs it.
hand_off() {
  "$REPO_ROOT/bin/team-handoff" >/dev/null
}

# The coordinator launches on laptop: each claude --bg call laptop made but the assistant's, as
# JSON arguments.
coordinator_launches() {
  stub_calls claude | jq -c 'select(.[0] == "--bg" and .[2] != "assistant")'
}

# The assistant's launches, the same way.
assistant_launches() {
  stub_calls claude | jq -c 'select(.[0] == "--bg" and .[2] == "assistant")'
}

# Everything a refused resume must leave as it was on laptop: its team home's HEAD and status,
# the lease, its units, its Claude config, its slots and its reports.
laptop_state() {
  git -C "${laptop:?}/team" rev-parse HEAD
  git -C "${laptop:?}/team" status --porcelain
  lease_json
  find "$laptop/home/.config/systemd" "$laptop/home/.claude" "$laptop/home/slots" "$laptop/team/tasks" \
    -name sessions.json -prune -o -print 2>/dev/null | sort
}

# A cargo whose build leaves the three binaries, each a program that does nothing.
cargo_builds() {
  stub_command cargo
  stub_script cargo <<'SH'
mkdir -p target/release
for binary in teamd team door-discord; do
  printf '#!/bin/sh\n' >"target/release/$binary"
  chmod +x "target/release/$binary"
done
SH
}

@test "after a handoff, laptop resumes: teamd, doctor, pull, code, config, lease, heartbeat, worktree, report and coordinator" {
  hand_off

  on_machine laptop run_bin -0 --separate-stderr team-resume
  report=$(reported)
  assert_equal "$stderr" ""
  assert_equal "${lines[0]}" "teamd: teamd is running and current"
  assert_equal "${lines[1]}" "teamd: door-discord is running and current"
  assert_equal "${lines[2]}" "github: origin answers; the lease is released by home-pc, epoch 1"
  assert_contains "$output" "doctor: WARN lease: released, epoch 1"
  assert_contains "$output" "doctor: 1 passed, 1 warned"
  assert_contains "$output" "team home: dev fast-forwarded to $(git -C "${team_origin:?}" rev-parse --short=7 dev)"
  assert_contains "$output" "code: dev is up to date at $(git -C "${CODE_ORIGIN:?}" rev-parse --short=7 dev)"
  assert_contains "$output" "lease: laptop holds the lease, epoch 2"
  assert_contains "$output" "heartbeat: "
  # The sandbox's paths are not under /home/<name>, so the recorded slot is not re-rooted: the
  # first free slot of laptop's pool is taken, and the move logged.
  assert_contains "$output" "T1 home: $laptop/home/slots/home/1 on feat/T1-work at ${head:0:7}, moved from $wt, scratch restored from tasks/T1/scratch"
  [[ $report == "$laptop/team/tasks/resume-$(date +%F)-"[0-2][0-9][0-5][0-9][0-5][0-9].json ]]
  assert_contains "$output" "coordinator: started, with the resume skill and the report
Pin the coordinator in \`claude agents\` (Ctrl+T).
assistant: Started background session a55157a7 (assistant)
assistant: started, with its stow note and its digest"
  assert_equal "${lines[-1]}" "Pin the assistant in \`claude agents\` (Ctrl+T)."

  # The doctor ran on laptop, once.
  assert_equal "$(cat "$BATS_TEST_TMPDIR/doctor.runs")" "$laptop/home"

  # The team home is origin's, with the handoff's commit; the config is applied.
  assert_equal "$(git -C "${laptop:?}/team" rev-parse HEAD)" "$(git -C "${team_origin:?}" rev-parse dev)"
  assert_equal "$(cat "$laptop/home/.claude/CLAUDE.md")" "Shared instructions."

  # The lease is laptop's, and its heartbeat runs.
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .state]')" '["laptop",2,"held"]'
  on_machine laptop run -0 "$REPO_ROOT/bin/team-timers" status --json
  assert_equal "$(jq -c '[.installed, .enabled]' <<<"$output")" "[true,true]"

  # The worktree is at home-pc's pushed head, with home-pc's scratch.
  assert_equal "$(git -C "${laptop:?}/home/slots/home/1" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${laptop:?}/home/slots/home/1" branch --show-current)" "feat/T1-work"
  assert_equal "$(cat "$laptop/home/slots/home/1/.scratch/task/spec.md")" "spec"

  # The report.
  assert_equal "$(jq -c '{machine, epoch, stolen_from}' "$report")" '{"machine":"laptop","epoch":2,"stolen_from":null}'
  assert_equal "$(jq -c '.tasks | map({task, roles: .stowed.roles, sessions: .stowed.sessions, from: .stowed.machine, crashed, failures})' "$report")" \
    '[{"task":"T1","roles":["builder"],"sessions":["builder"],"from":"home-pc","crashed":null,"failures":[]}]'
  assert_equal "$(jq -c '.tasks[0].worktrees' "$report")" \
    "[{\"project\":\"home\",\"branch\":\"feat/T1-work\",\"worktree\":\"$laptop/home/slots/home/1\",\"from\":\"$wt\",\"moved\":true,\"head\":\"$head\",\"archive\":\"tasks/T1/scratch\",\"snapshot\":null}]"

  # The coordinator, started from laptop's team home, its prompt naming the report and the skill.
  assert_equal "$(coordinator_launches | wc -l)" 1
  assert_equal "$(coordinator_launches | jq -r '.[1:3] | join(" ")')" "--name coordinator"
  assert_equal "$(coordinator_launches | jq -r 'last')" \
    "You are the coordinator, resuming the team on laptop. Follow the \`resume\` skill with the report $report."
  # The assistant after it, from the team home, its prompt naming its stow note and its digest.
  assert_equal "$(assistant_launches | wc -l)" 1
  assert_equal "$(assistant_launches | jq -r 'last')" \
    "You are the assistant, resuming on laptop. Read assistant/handoff.md first, then follow your digest."
  assert_equal "$(jq -r '.[] | select(.status != "stopped") | .name' "$laptop/home/sessions.json" | sort | paste -sd ' ')" "assistant coordinator"

  # A second run finishes nothing new, and the live coordinator refuses a second start.
  local first
  first=$(cat "$report")
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$output" "lease: laptop holds the lease, epoch 2"
  assert_contains "$stderr" "team-resume: coordinator: a coordinator is already live: session 7c3e9a10"
  assert_equal "$(lease_json | jq -c '[.holder, .epoch]')" '["laptop",2]'
  assert_equal "$(jq -c 'select(.event == "worktree-moved")' "$laptop/team/ledger.jsonl" | wc -l)" 1
  # Each run keeps its own report: the first is still there, as it was.
  local second
  second=$(reported)
  [[ $second == "$laptop/team/tasks/resume-$(date +%F)-"* && $second != "$report" ]]
  assert_equal "$(find "$laptop/team/tasks" -maxdepth 1 -name 'resume-*.json' | sort)" "$(printf '%s\n' "$report" "$second" | sort)"
  assert_equal "$(cat "$report")" "$first"
  assert_equal "$(jq -r .machine "$second")" laptop
}

@test "an assistant that does not start is said, the coordinator left running, and the resume exits 1; a run again starts it" {
  hand_off
  rm "$laptop/home/.claude/channels/discord/access.json"

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: assistant: cannot read Daniel's Discord ids from the allowFrom of ~/.claude/channels/discord/access.json, so the assistant would hear nobody; start it with claude-assistant once that is fixed"
  assert_equal "${lines[-1]}" "Pin the coordinator in \`claude agents\` (Ctrl+T)."
  assert_equal "$(assistant_launches)" ""
  assert_equal "$(jq -r '.[] | "\(.name) \(.status)"' "$laptop/home/sessions.json")" "coordinator idle"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["laptop","held"]'

  # Once fixed, claude-assistant starts it, as the line says.
  daniel_heard "$laptop/home"
  on_machine laptop run_bin -0 claude-assistant
  assert_equal "$(assistant_launches | wc -l)" 1
}

@test "after a shutdown, home-pc resumes itself: the lease again at its epoch, each worktree where it was, and here in the report" {
  "$REPO_ROOT/bin/team-handoff" --here >/dev/null
  # The restart ends every session, the coordinator's too.
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume
  report=$(reported)
  assert_equal "$stderr" ""
  # The shutdown stopped teamd.
  assert_equal "${lines[0]}" "teamd: teamd started"
  assert_contains "$output" "lease: home-pc holds the lease, epoch 1"
  assert_contains "$output" "T1: stowed here on home-pc: a same-machine resume"
  assert_contains "$output" "coordinator: started, with the resume skill and the report"
  # The report says it is a same-machine resume, and the worktree did not move.
  assert_equal "$(jq -c '.tasks | map({task, here, crashed, roles: .stowed.roles, from: .stowed.machine})' "$report")" \
    '[{"task":"T1","here":true,"crashed":null,"roles":["builder"],"from":"home-pc"}]'
  assert_equal "$(jq -c '.tasks[0].worktrees[0] | [.worktree, .moved, .head]' "$report")" "[\"$wt\",false,\"$head\"]"
  assert_equal "$(jq -c 'select(.event == "worktree-moved")' "$TEAM_HOME/ledger.jsonl")" ""
  # The worktree and its scratch are as they were left.
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$head"
  assert_equal "$(cat "$wt/.scratch/task/spec.md")" "spec"
}

@test "after a restart, the roles to relaunch are those launched since the last stow, never that stow's" {
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${TEAM_HOME:?}" add machine
  # Stowed on the laptop, then here a builder that finished and a reviewer the restart ended.
  local event
  while IFS= read -r event; do
    jq -c --arg wt "$wt" '{ts: "2026-10-23T09:00:00Z", task: "T1"} + . | if .event == "launch" then
      . + {worktree: $wt, toolkits: [], machine: "home-pc"} else . end' <<<"$event" >>"$TEAM_HOME/ledger.jsonl"
  done <<'EVENTS'
{"event": "stowed", "machine": "laptop", "worktrees": [], "roles": ["builder"]}
{"event": "launch", "role": "builder", "session": "0b0b0b0b"}
{"event": "done", "role": "builder", "session": "0b0b0b0b"}
{"event": "launch", "role": "reviewer", "session": "0c0c0c0c"}
EVENTS
  git -C "${TEAM_HOME:?}" add ledger.jsonl
  git -C "${TEAM_HOME:?}" commit -q -m "chore: the ledger"
  git -C "${TEAM_HOME:?}" push -q origin dev
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(jq -c '.tasks[0] | {crashed, unstowed}' "$(reported)")" \
    '{"crashed":null,"unstowed":{"roles":["reviewer"]}}'
}

@test "a builder a review brought back after the stow, its launch refused, is to relaunch in place of the reviewer that finished" {
  captured
  # Stowed here with a reviewer and a planner at work; the review then landed with a finding, and
  # the builder's launch had no room.
  local event
  while IFS= read -r event; do
    jq -c --arg wt "$wt" --arg head "$head" '{ts: "2026-10-23T09:00:00Z", task: "T1"} + .
      | if .event == "launch" then . + {worktree: $wt, toolkits: [], machine: "home-pc"} else . end
      | if IN(.event; "pr", "review") then . + {head: $head} else . end' <<<"$event" >>"$TEAM_HOME/ledger.jsonl"
  done <<'EVENTS'
{"event": "pr", "url": "https://github.com/owner/home/pull/1"}
{"event": "launch", "role": "reviewer", "session": "0c0c0c0c"}
{"event": "launch", "role": "planner", "session": "0d0d0d0d"}
{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": ["reviewer", "planner"]}
{"event": "review", "verdict": "findings", "sent_back": [1]}
{"event": "paused", "cause": "room", "role": "builder", "reason": "no room"}
EVENTS
  restarted

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(jq -c '.tasks[0] | {here, crashed, unstowed, roles: .stowed.roles}' "$(reported)")" \
    '{"here":true,"crashed":null,"unstowed":null,"roles":["builder","planner"]}'
}

@test "T278's D5: after a restart with no handoff, home-pc resumes itself: a task last launched here did not crash" {
  # home-pc lost power with T1's builder at work: no stowed, and the restart ended every session.
  # The builder's work since its last commit is in the live worktree.
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${TEAM_HOME:?}" add machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: capture the config"
  git -C "${TEAM_HOME:?}" push -q origin dev
  echo "live" >"$wt/a.txt"
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume
  report=$(reported)
  assert_equal "$stderr" ""
  assert_contains "$output" "lease: home-pc holds the lease, epoch 1"
  [[ $output != *"crashed on"* ]]
  # Its latest launch ran here, so the report has no crash (one last launched on another machine
  # does, as --steal's tests show), and no snapshot is applied over the live worktree.
  assert_equal "$(jq -c '.tasks | map({task, here, stowed, crashed, unstowed})' "$report")" \
    '[{"task":"T1","here":false,"stowed":null,"crashed":null,"unstowed":{"roles":["builder"]}}]'
  assert_equal "$(jq -c '.tasks[0].worktrees[0] | [.worktree, .moved, .head, .snapshot]' "$report")" "[\"$wt\",false,\"$head\",null]"
  assert_equal "$(cat "$wt/a.txt")" "live"
}

@test "a teamd that is stopped is started by the resume's first step, and the resume goes on" {
  hand_off
  on_machine laptop systemctl --user stop agent-team-teamd.service

  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_equal "$stderr" ""
  assert_equal "${lines[0]}" "teamd: teamd started"
  assert_contains "$output" "lease: laptop holds the lease, epoch 2"
}

@test "a teamd that cannot be ensured stops the resume at its first step, with nothing changed" {
  hand_off
  local before
  before=$(laptop_state)
  touch "$laptop/home/.fake-systemd/down"

  on_machine laptop run_bin -1 --separate-stderr team-resume
  [[ $stderr == "team-resume: teamd: systemctl --user "*" failed: Failed to connect to user scope bus"*"; fix it, then run team-resume again" ]]
  assert_equal "$output" ""
  [[ ! -e $BATS_TEST_TMPDIR/doctor.runs ]]
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","released"]'
  assert_equal "$(coordinator_launches)" ""
}

@test "while home-pc holds a fresh lease, the resume refuses and changes nothing" {
  age_lease 4
  # home-pc has moved dev on since laptop cloned it: a pull would change laptop's team home.
  echo "note" >"$TEAM_HOME/manual-steps.md"
  git -C "${TEAM_HOME:?}" add manual-steps.md
  git -C "${TEAM_HOME:?}" commit -q -m "docs: a note"
  git -C "${TEAM_HOME:?}" push -q origin dev
  local before
  before=$(laptop_state)

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: home-pc holds the lease (renewed 4 min ago, seen unchanged here for 0 min): run \`team-resume --wait\` here first, then say 'hand off' to the coordinator there once it says this machine is ready"
  assert_equal "$(laptop_state)" "$before"
  [[ ! -e $laptop/home/.claude/CLAUDE.md ]]
  assert_equal "$(coordinator_launches)" ""
}

@test "a lease last renewed 5 hours ago, which this machine has just begun to watch, is refused with both times and no --steal" {
  age_lease 300
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: home-pc holds the lease (renewed 300 min ago, seen unchanged here for 0 min): run \`team-resume --wait\` here first, then say 'hand off' to the coordinator there once it says this machine is ready"

  on_machine laptop unrenewed 20
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$stderr" "(renewed 300 min ago, seen unchanged here for 20 min)"
}

@test "a holder whose clock is 8 minutes ahead is refused as a clock to check, never as one to take over" {
  age_lease -8
  local before
  before=$(laptop_state)

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: home-pc holds the lease (seen unchanged here for 0 min), and its clock is ahead of this machine's (its last renewal is stamped 8 min ahead): check both clocks, then run \`team-resume --wait\` here and say 'hand off' to the coordinator there once it says this machine is ready"
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(coordinator_launches)" ""
}

@test "--wait on a holder whose clock is 8 minutes ahead says so once, goes on waiting and resumes on its release" {
  local out=$BATS_TEST_TMPDIR/wait.out pid i
  age_lease -8
  TEAM_RESUME_POLL_SECONDS=1 on_machine laptop "$CODE_CHECKOUT/bin/team-resume" --wait >"$out" 2>&1 3>&- &
  pid=$!
  for ((i = 0; i < 60; i++)); do
    grep -q 'waiting for its release' "$out" && break
    sleep 0.5
  done
  # Two reads later it still waits, having said both lines once.
  sleep 2
  kill -0 "$pid"
  assert_equal "$(grep '^lease: ' "$out")" "lease: home-pc's clock is ahead of this machine's (its last renewal is stamped 8 min ahead): check both clocks
lease: home-pc holds the lease (seen unchanged here for 0 min); this machine is ready: say 'hand off' to the coordinator there now (waiting for its release, reading it every 1s; Ctrl+C stops, changing nothing)"

  hand_off
  wait "$pid"
  assert_contains "$(cat "$out")" "lease: laptop holds the lease, epoch 2"
  [[ $(cat "$out") != *--steal* ]]
}

@test "--wait on a dead holder whose clock was 8 minutes ahead ends naming --steal, once the lease has gone unrenewed here past its TTL" {
  local out=$BATS_TEST_TMPDIR/wait.out pid i rc=0
  age_lease -8
  TEAM_RESUME_POLL_SECONDS=1 on_machine laptop "$CODE_CHECKOUT/bin/team-resume" --wait >"$out" 2>&1 3>&- &
  pid=$!
  for ((i = 0; i < 60; i++)); do
    grep -q 'waiting for its release' "$out" && break
    sleep 0.5
  done
  assert_contains "$(cat "$out")" "lease: home-pc's clock is ahead of this machine's (its last renewal is stamped 8 min ahead): check both clocks"
  [[ $(cat "$out") != *--steal* ]]

  on_machine laptop unrenewed 75
  wait "$pid" || rc=$?
  assert_equal "$rc" 1
  assert_contains "$(tail -n 1 "$out")" "team-resume: home-pc holds the lease, but this machine has seen no renewal of it for 75 min: if home-pc is gone for good, run \`team-resume --steal\` here, typing its name when asked"
  assert_equal "$(lease_json | jq -r .holder)" home-pc
}

@test "a held lease with no renewal time is refused naming --wait, never an unbound variable" {
  age_lease null
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$stderr" "run \`team-resume --wait\` here first"
  [[ $stderr != *"unbound variable"* ]]
}

@test "a renewal stamped under a minute ahead is a fresh one, renewed 0 minutes ago" {
  age_lease -0.5
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: home-pc holds the lease (renewed 0 min ago, seen unchanged here for 0 min): run \`team-resume --wait\` here first, then say 'hand off' to the coordinator there once it says this machine is ready"
}

@test "--wait, started before the handoff, says once the doctor passed that this machine is ready, then resumes on the release" {
  local out=$BATS_TEST_TMPDIR/wait.out pid i code_head moved
  # origin's code is ahead: the check before the wait says so, and moves nothing.
  code_head=$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)
  moved=$(push_to_dev "$CODE_ORIGIN" bin/team-new)
  age_lease 300
  TEAM_RESUME_POLL_SECONDS=1 on_machine laptop "$CODE_CHECKOUT/bin/team-resume" --wait >"$out" 2>&1 3>&- &
  pid=$!
  for ((i = 0; i < 60; i++)); do
    grep -q 'waiting for its release' "$out" && break
    sleep 0.5
  done
  # The ready line comes once, after the doctor's and the checks of both checkouts, and is
  # Daniel's cue to say "hand off".
  assert_equal "$(grep -A3 '^doctor: [0-9]' "$out")" "doctor: 1 passed, 1 warned
team home: before the wait: dev is up to date at $(git -C "${laptop:?}/team" rev-parse --short=7 HEAD)
code: before the wait: dev can fast-forward to ${moved:0:7}
lease: home-pc holds the lease (renewed 300 min ago, seen unchanged here for 0 min); this machine is ready: say 'hand off' to the coordinator there now (waiting for its release, reading it every 1s; Ctrl+C stops, changing nothing)"
  # Still waiting a few reads later: nothing taken, nothing pulled.
  sleep 2
  assert_equal "$(lease_json | jq -r .holder)" home-pc
  [[ ! -e $laptop/home/.claude/CLAUDE.md ]]
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$code_head"

  hand_off
  wait "$pid"
  assert_equal "$(grep -c 'this machine is ready' "$out")" 1
  assert_contains "$(cat "$out")" "code: dev fast-forwarded to ${moved:0:7}"
  assert_contains "$(cat "$out")" "lease: released by home-pc, epoch 1"
  assert_contains "$(cat "$out")" "lease: laptop holds the lease, epoch 2"
  # The pull came after the release, so laptop has the handoff's stowed.
  assert_equal "$(jq -c 'select(.event == "stowed") | .roles' "$laptop/team/ledger.jsonl")" '["builder"]'
  assert_equal "$(git -C "${laptop:?}/home/slots/home/1" rev-parse HEAD)" "$head"
  assert_equal "$(coordinator_launches | wc -l)" 1
}

@test "--wait, started while home-pc still holds the team, is a preflight: a doctor FAIL refuses before any wait, and nothing changes" {
  doctor_says '{"check": "trust home", "verdict": "FAIL", "reason": "claude --bg in projects/home says Workspace not trusted", "fix": "Daniel runs claude once in projects/home"}'
  local before
  before=$(laptop_state)

  on_machine laptop run_bin -1 --separate-stderr team-resume --wait
  assert_equal "$stderr" "team-resume: team-doctor reports what this machine lacks; fix each, then run team-resume again (nothing changed, unless a lease read fenced this machine):
  FAIL trust home: claude --bg in projects/home says Workspace not trusted; fix: Daniel runs claude once in projects/home"
  [[ $output != *'this machine is ready'* ]]
  # home-pc still holds the team, so Daniel fixes this before saying "hand off" there.
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","held"]'
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(coordinator_launches)" ""
}

@test "--wait on a machine whose git has no author name or email refuses before the ready line, while the other machine still holds the team" {
  git config --file "${laptop:?}/home/.gitconfig" --remove-section user
  local before
  before=$(laptop_state)

  # The real doctor, not setup's stub. Under timeout: a resume the doctor lets through waits for
  # good on home-pc's lease.
  on_machine laptop run -1 --separate-stderr env TEAM_DOCTOR="$REPO_ROOT/bin/team-doctor" \
    TEAM_DOCTOR_CHECKS=089-git-identity.sh timeout 60 "$CODE_CHECKOUT/bin/team-resume" --wait
  assert_equal "$stderr" "team-resume: team-doctor reports what this machine lacks; fix each, then run team-resume again (nothing changed, unless a lease read fenced this machine):
  FAIL git identity: git has no author name and email, so the lease, the records and every worker's commit fail; fix: git config --global user.name '<your name>' && git config --global user.email '<the address the other machines use>'"
  [[ $output != *'this machine is ready'* ]]
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","held"]'
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(coordinator_launches)" ""
}

@test "--wait refuses before the wait a team home with commits origin's lacks, which the handoff's push would leave diverged" {
  echo "mine" >"$laptop/team/mine.md"
  git -C "${laptop:?}/team" add mine.md
  git -C "${laptop:?}/team" commit -q -m "docs: a commit of its own"
  local before
  before=$(laptop_state)

  on_machine laptop run_bin -1 --separate-stderr team-resume --wait
  assert_equal "$stderr" "team-resume: team home: dev has 1 commit(s) origin's lacks, which the handoff's push would leave diverged; bring it level with origin's dev, then run \`team-resume --wait\` again (checked before the wait: nothing changed, unless a lease read fenced this machine, and home-pc still runs the team)"
  [[ $output != *'this machine is ready'* ]]
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","held"]'
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(coordinator_launches)" ""
}

@test "--wait refuses before the wait a code checkout that has diverged, or that is on a detached HEAD" {
  push_to_dev "$CODE_ORIGIN" README.md >/dev/null
  echo "mine" >"$CODE_CHECKOUT/mine.txt"
  git -C "${CODE_CHECKOUT:?}" add mine.txt
  git -C "${CODE_CHECKOUT:?}" commit -q -m "chore: a commit of its own"
  local before code_head
  before=$(laptop_state) code_head=$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)

  on_machine laptop run_bin -1 --separate-stderr team-resume --wait
  assert_contains "$output" "team home: before the wait: dev is up to date at"
  assert_equal "$stderr" "team-resume: code: dev has diverged from origin's; bring $CODE_CHECKOUT level with origin's dev, then run \`team-resume --wait\` again (checked before the wait: nothing changed, unless a lease read fenced this machine, and home-pc still runs the team)"
  [[ $output != *'this machine is ready'* ]]
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$code_head"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","held"]'
  assert_equal "$(laptop_state)" "$before"

  git -C "${CODE_CHECKOUT:?}" switch -q --detach
  on_machine laptop run_bin -1 --separate-stderr team-resume --wait
  assert_equal "$stderr" "team-resume: code: $CODE_CHECKOUT is on a detached HEAD; check out its branch, then run \`team-resume --wait\` again (checked before the wait: nothing changed, unless a lease read fenced this machine, and home-pc still runs the team)"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","held"]'
}

@test "a gate-agent WARN for a missing --settings does not stop the resume" {
  hand_off
  doctor_says '{"check": "gate-agent", "verdict": "WARN", "reason": "no --settings", "fix": "Daniel sets it"}'
  on_machine laptop run_bin -0 team-resume
  assert_contains "$output" "doctor: WARN gate-agent: no --settings"
  assert_contains "$output" "lease: laptop holds the lease, epoch 2"
}

@test "an own user WARN does not stop the resume" {
  hand_off
  # The real doctor and its own user check alone, on an account in the docker group.
  stub_command id
  stub_script id <<'SH'
case $* in
  -nG | '-nG '*) echo "team docker" ;;
  *) exec /usr/bin/id "$@" ;;
esac
SH

  on_machine laptop run -0 env TEAM_DOCTOR="$REPO_ROOT/bin/team-doctor" \
    TEAM_DOCTOR_CHECKS=038-own-user.sh "$CODE_CHECKOUT/bin/team-resume"
  assert_contains "$output" "doctor: WARN own user: this account is in group docker"
  assert_contains "$output" "lease: laptop holds the lease, epoch 2"
}

@test "a FAIL from the doctor stops the resume before the lease is touched; its lease and heartbeat lines do not" {
  hand_off
  doctor_says '{"check": "tool jq", "verdict": "FAIL", "reason": "1.6, below the minimum 1.8.1", "fix": "pacman -S jq"}' \
    '{"check": "lease", "verdict": "FAIL", "reason": "fenced since 2026-10-23T10:00:00Z", "fix": "team-resume here"}' \
    '{"check": "heartbeat", "verdict": "FAIL", "reason": "enabled, but this machine does not hold the lease", "fix": "team-timers disable"}'
  local before
  before=$(laptop_state)

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: team-doctor reports what this machine lacks; fix each, then run team-resume again (nothing changed, unless a lease read fenced this machine):
  FAIL tool jq: 1.6, below the minimum 1.8.1; fix: pacman -S jq"
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(coordinator_launches)" ""

  # Without the tool's FAIL, the lease and heartbeat lines are the resume's own to put right.
  doctor_says '{"check": "lease", "verdict": "FAIL", "reason": "fenced since 2026-10-23T10:00:00Z", "fix": "team-resume here"}' \
    '{"check": "heartbeat", "verdict": "FAIL", "reason": "enabled, but this machine does not hold the lease", "fix": "team-timers disable"}'
  on_machine laptop run_bin -0 team-resume
  assert_contains "$output" "doctor: 0 passed, 0 warned, lease and heartbeat left to the resume"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["laptop","held"]'
}

@test "an untrusted team home, where the coordinator starts, stops the resume at the doctor with nothing changed" {
  # The real doctor, whose trust team home line alone is passed on: this sandbox's machine lacks
  # what the other lines check.
  {
    echo '#!/usr/bin/env bash'
    printf 'doctor=%q\n' "$REPO_ROOT/bin/team-doctor"
    cat <<'SH'
"$doctor" --json 2>/dev/null </dev/null | jq '[.[] | select(.check == "trust team home")]' >"$BATS_TEST_TMPDIR/doctor.json"
cat "$BATS_TEST_TMPDIR/doctor.json"
jq -e 'length == 1 and all(.verdict != "FAIL")' "$BATS_TEST_TMPDIR/doctor.json" >/dev/null
SH
  } >"$TEAM_DOCTOR"
  hand_off
  echo "$laptop/team" >"$BATS_TEST_TMPDIR/untrusted"
  local before
  before=$(laptop_state)

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: team-doctor reports what this machine lacks; fix each, then run team-resume again (nothing changed, unless a lease read fenced this machine):
  FAIL trust team home: claude --bg in $laptop/team says Workspace not trusted; fix: Daniel runs claude once in $laptop/team and accepts the trust dialog"
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","released"]'
  # Only the doctor's probes started: the team home's, and the project home's.
  assert_equal "$(coordinator_launches | jq -r '.[2]')" "team-doctor-home-trust
team-doctor-trust-home"

  # Once Daniel has trusted it, the same resume goes through, and the coordinator starts there.
  rm "$BATS_TEST_TMPDIR/untrusted"
  on_machine laptop run_bin -0 team-resume
  assert_contains "$output" "doctor: 1 passed, 0 warned"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["laptop","held"]'
  assert_equal "$(coordinator_launches | jq -r '.[2]' | tail -n 1)" coordinator
  assert_equal "$(jq -r '.[].name' "$laptop/home/sessions.json" | paste -sd ' ')" "coordinator assistant"
}

@test "the code checkout's branch is fast-forwarded to origin's after the team home, before the config" {
  hand_off
  moved=$(push_to_dev "$CODE_ORIGIN" bin/team-new)

  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_equal "$stderr" ""
  assert_equal "$(grep -E '^(team home|code|config|lease): ' <<<"$output" | cut -d: -f1 | uniq | paste -sd ' ')" "team home code config lease"
  assert_contains "$output" "code: dev fast-forwarded to ${moved:0:7}"
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$moved"
  [[ -e $CODE_CHECKOUT/bin/team-new ]]
}

@test "a code checkout moved to a commit that changes a build source has its binaries built and teamd ensured" {
  hand_off
  moved=$(push_to_dev "$CODE_ORIGIN" crates/teamd/src/main.rs)
  cargo_builds

  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_contains "$output" "code: dev fast-forwarded to ${moved:0:7}"
  assert_contains "$stderr" "team-resume: teamd built at ${moved:0:7}
team-resume: teamd is running and current
"
  assert_equal "$(stub_calls cargo | wc -l)" 1
}

@test "a follow before the lease is taken moves no ask and adopts no waiting.json, says what to run, and the resume goes on" {
  mkdir -p "$TEAM_HOME/tasks"
  local ask="- ask T3 which way | https://discord.com/channels/1/2/3 | review 2026-12-11 | added 2026-12-08T10:00:00Z"
  printf '%s\n' "# Current items" "$ask" >"$TEAM_HOME/tasks/current.md"
  hand_off
  push_to_dev "$CODE_ORIGIN" crates/teamd/src/main.rs >/dev/null
  cargo_builds
  echo '{"schema": "team-waiting/1", "items": [], "withdrawn": [], "owed": [], "posted": null}' >"$laptop/team/waiting.json"

  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_contains "$stderr" "team-resume: the current lists' asks and owes did not all move into requests: "
  assert_contains "$stderr" "laptop no longer holds the lease: "
  assert_contains "$stderr" "on the holder keep them; run team-current reconcile --migrate-requests, then team inbox --adopt"
  assert_equal "$(<"$laptop/team/tasks/current.md")" "# Current items
$ask"
  [[ -e $laptop/team/waiting.json ]]
  assert_contains "$output" "lease: laptop holds the lease, epoch 2"
}

@test "a follow on the machine that released the lease itself moves no ask and adopts no waiting.json either" {
  mkdir -p "$TEAM_HOME/tasks"
  local ask="- ask T3 which way | https://discord.com/channels/1/2/3 | review 2026-12-11 | added 2026-12-08T10:00:00Z"
  printf '%s\n' "# Current items" "$ask" >"$TEAM_HOME/tasks/current.md"
  hand_off
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","released"]'
  push_to_dev "$CODE_ORIGIN" crates/teamd/src/main.rs >/dev/null
  cargo_builds
  echo '{"schema": "team-waiting/1", "items": [], "withdrawn": [], "owed": [], "posted": null}' >"$TEAM_HOME/waiting.json"
  # The sessions that handed off have ended.
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume
  assert_contains "$stderr" "team-resume: the current lists' asks and owes did not all move into requests: "
  assert_contains "$stderr" "this machine does not hold the lease"
  assert_contains "$stderr" "run team-current reconcile --migrate-requests, then team inbox --adopt"
  assert_equal "$(<"$TEAM_HOME/tasks/current.md")" "# Current items
$ask"
  [[ -e $TEAM_HOME/waiting.json ]]
  assert_equal "$(jq -c 'select(.event == "item-opened")' "$TEAM_HOME/ledger.jsonl")" ""
  assert_contains "$output" "lease: home-pc holds the lease, epoch 1"
}

@test "the code checkout's lock held past the wait refuses the resume at the code step, moving nothing" {
  hand_off
  push_to_dev "$CODE_ORIGIN" README.md >/dev/null
  before=$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)
  lock=$laptop/home/.local/state/agent-team/merge/code-follow.lock
  mkdir -p "${lock%/*}"
  # Shared, as a running team-merge holds it.
  exec {held}>>"$lock"
  flock -s "$held"

  TEAM_MERGE_CODE_WAIT=1 on_machine laptop run_bin -1 --separate-stderr team-resume
  exec {held}>&-
  assert_equal "$stderr" "team-resume: code: another run held $lock past a wait of 1 seconds; run team-resume again once it ends"
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$before"
  assert_equal "$(lease_json | jq -r .state)" released

  # A lock that cannot be opened is said as that, not as held.
  rm "$lock"
  mkdir "$lock"
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$stderr" "team-resume: code: cannot open the lock $lock; fix it, then run team-resume again"
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$before"
}

@test "a code checkout that has diverged refuses the resume before the config and the lease" {
  hand_off
  push_to_dev "$CODE_ORIGIN" README.md >/dev/null
  echo "mine" >"$CODE_CHECKOUT/mine.txt"
  git -C "${CODE_CHECKOUT:?}" add mine.txt
  git -C "${CODE_CHECKOUT:?}" commit -q -m "chore: a commit of its own"
  before=$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)
  # A process the fetch leaves behind, which has the code checkout's lock open.
  cat >"$CODE_CHECKOUT/.git/hooks/reference-transaction" <<SH
#!/usr/bin/env bash
[[ -e "$BATS_TEST_TMPDIR/left" ]] && exit 0
sleep 60 >/dev/null 2>&1 3>&- &
echo \$! >"$BATS_TEST_TMPDIR/left"
SH
  chmod +x "$CODE_CHECKOUT/.git/hooks/reference-transaction"

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$output" "team home: dev fast-forwarded to"
  # The refusal lets the lock go, though that process still runs.
  kill -0 "$(<"$BATS_TEST_TMPDIR/left")"
  run flock -n -x "$laptop/home/.local/state/agent-team/merge/code-follow.lock" true
  kill "$(<"$BATS_TEST_TMPDIR/left")"
  assert_equal "$status" 0
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$output" "team home: "
  assert_equal "$stderr" "team-resume: code: dev has diverged from origin's; bring $CODE_CHECKOUT level with origin's dev, then run team-resume again"
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$before"
  [[ ! -e $laptop/home/.claude/CLAUDE.md ]]
  assert_equal "$(lease_json | jq -r .state)" released
  assert_equal "$(coordinator_launches)" ""
}

@test "local changes in the way refuse the resume at the code step, and others are carried along" {
  hand_off
  moved=$(push_to_dev "$CODE_ORIGIN" tool.sh)
  echo "mine" >"$CODE_CHECKOUT/tool.sh"
  before=$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: code: local changes to tool.sh are in the way; bring $CODE_CHECKOUT level with origin's dev, then run team-resume again"
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" rev-parse HEAD)" "$before"
  assert_equal "$(cat "$CODE_CHECKOUT/tool.sh")" mine

  # Out of the way, a change to another file stays, and the resume goes on.
  rm "$CODE_CHECKOUT/tool.sh"
  echo "edited" >>"$CODE_CHECKOUT/README.md"
  on_machine laptop run_bin -0 team-resume
  assert_contains "$output" "code: dev fast-forwarded to ${moved:0:7}"
  assert_equal "$(tail -n 1 "$CODE_CHECKOUT/README.md")" edited
}

@test "a code checkout on a detached HEAD refuses the resume" {
  hand_off
  git -C "${CODE_CHECKOUT:?}" switch -q --detach

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: code: $CODE_CHECKOUT is on a detached HEAD; check out its branch, then run team-resume again"
  assert_equal "$(lease_json | jq -r .state)" released
}

@test "offline, the resume exits 75 at its github step, before the doctor, changing nothing" {
  hand_off
  git -C "${laptop:?}/team" remote set-url origin "https://127.0.0.1:9/agent-team.git"
  local before
  before=$(laptop_state)

  on_machine laptop run_bin -75 --separate-stderr team-resume
  grep -q '^team-resume: GitHub is unreachable (.*; no resume while the lease is unconfirmed$' <<<"$stderr"
  [[ ! -e $BATS_TEST_TMPDIR/doctor.runs ]]
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(coordinator_launches)" ""
}

@test "right after laptop's teamd was stopped, the resume goes on at its first try, though teamd serves late" {
  hand_off
  on_machine laptop "$TEAMD_FOR_TESTS" service stop >/dev/null
  local manager
  for manager in systemd launchd; do
    mkdir -p "$laptop/home/.fake-$manager"
    echo 1 >"$laptop/home/.fake-$manager/serves-after"
  done

  # The binary itself, whose call starts no teamd for the test.
  TEAM_CLI=$TEAM_CLI_FOR_TESTS on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_equal "$stderr" ""
  assert_equal "${lines[0]}" "teamd: teamd started"
  assert_equal "${lines[2]}" "github: origin answers; the lease is released by home-pc, epoch 1"
  assert_contains "$output" "lease: laptop holds the lease, epoch 2"
  assert_equal "$(coordinator_launches | wc -l)" 1
}

@test "a teamd that ends at its start stops the resume at its first step, with where its log is, changing nothing" {
  hand_off
  on_machine laptop "$TEAMD_FOR_TESTS" service stop >/dev/null
  local before lock held
  before=$(laptop_state)
  # A held instance lock is one way teamd ends before it serves.
  lock=$(echo "$laptop"/home/.local/state/agent-team/teamd-*.lock)
  [[ -f $lock ]]
  exec {held}>>"$lock"
  flock -n "$held"

  # The binary itself, whose call starts no teamd for the test.
  TEAM_CLI=$TEAM_CLI_FOR_TESTS on_machine laptop run_bin -1 --separate-stderr team-resume {held}>&-
  exec {held}>&-
  assert_contains "$stderr" "team-resume: teamd: teamd ended before it served its socket; its log is in "
  assert_contains "$stderr" "; fix it, then run team-resume again"
  [[ ! -e $BATS_TEST_TMPDIR/doctor.runs ]]
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(coordinator_launches)" ""
}

@test "a lease read that exits 75 stops the resume in the lease command's own words, changing nothing" {
  hand_off
  local before
  before=$(laptop_state)

  TEAM_CLI=$REPO_ROOT/tests/helpers/team-lease-75 TEAM_TEST_LEASE_75=status \
    TEAM_TEST_LEASE_75_SAYS="team: showing the last known lease, unconfirmed" \
    on_machine laptop run_bin -75 --separate-stderr team-resume
  assert_contains "$stderr" "team-resume: showing the last known lease, unconfirmed; no resume while the lease is unconfirmed"
  [[ ! -e $BATS_TEST_TMPDIR/doctor.runs ]]
  assert_equal "$(laptop_state)" "$before"
  assert_equal "$(coordinator_launches)" ""
}

@test "a take that exits 75 stops the resume with the command's own words, and laptop's ledger is origin's until it takes the lease" {
  # A post home-pc's teamd claimed and never settled, which the next holder's settles.
  jq -cn '{ts: (now | todate), task: "T1", event: "effect-claimed", effect: "door-post", target: "500",
    key: "post-0a1b2c3d"}' >>"$TEAM_HOME/ledger.jsonl"
  hand_off

  TEAM_CLI=$REPO_ROOT/tests/helpers/team-lease-75 TEAM_TEST_LEASE_75=take \
    on_machine laptop run_bin -75 --separate-stderr team-resume
  assert_contains "$stderr" "team-resume: team lease take exited 75 and said nothing; no resume while the lease is unconfirmed"
  assert_equal "$(lease_json | jq -r .state)" released
  assert_equal "$(coordinator_launches)" ""

  # Neither the stopped resume nor a start of teamd on the pulled ledger changes it.
  git -C "${team_origin:?}" show dev:ledger.jsonl >"$BATS_TEST_TMPDIR/handed-over.jsonl"
  cmp "$laptop/team/ledger.jsonl" "$BATS_TEST_TMPDIR/handed-over.jsonl"
  on_machine laptop teamd_test_stop
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease status
  assert_contains "$(cat "$laptop"/home/.local/state/agent-team/teamd/teamd.log.*)" \
    "the reconciler waits for the lease: laptop has never taken the lease"
  cmp "$laptop/team/ledger.jsonl" "$BATS_TEST_TMPDIR/handed-over.jsonl"

  # Once the resume took the lease the claim is settled, once.
  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_equal "$(jq -c 'select(.key == "post-0a1b2c3d") | [.event, .outcome]' "$laptop/team/ledger.jsonl")" \
    '["effect-claimed",null]
["effect-settled","failed"]'
  cmp -n "$(stat -c %s "$BATS_TEST_TMPDIR/handed-over.jsonl")" "$laptop/team/ledger.jsonl" "$BATS_TEST_TMPDIR/handed-over.jsonl"
}

@test "a task whose worktree cannot be made is in the report with the reason, and the others still resume" {
  run_bin -0 team-open home feature feat other "Other work"
  echo "spec 2" >"$HOME/slots/home/2/.scratch/task/spec.md"
  hand_off
  # laptop has its own commit on T1's branch, which origin lacks.
  local primary=$laptop/home/projects/home
  git -C "${primary:?}" checkout -q -b feat/T1-work
  echo "mine" >"$primary/mine.txt"
  git -C "${primary:?}" add mine.txt
  git -C "${primary:?}" commit -q -m "feat: mine"
  git -C "${primary:?}" checkout -q main

  on_machine laptop run_bin -1 --separate-stderr team-resume
  report=$(reported)
  assert_contains "$stderr" "team-resume: T1 home: not re-homed: "
  assert_contains "$stderr" "salvage/home/T1-laptop"
  assert_contains "$stderr" "team-resume: 1 worktree(s) could not be re-homed; the report names each, and the coordinator says so on Discord"
  assert_contains "$output" "T2 home: $laptop/home/slots/home/1 on feat/T2-other at "
  assert_equal "$(cat "$laptop/home/slots/home/1/.scratch/task/spec.md")" "spec 2"

  assert_equal "$(jq -c '.tasks | map({task, worktrees: (.worktrees | length), failures: (.failures | map({project, branch}))})' "$report")" \
    '[{"task":"T1","worktrees":0,"failures":[{"project":"home","branch":"feat/T1-work"}]},{"task":"T2","worktrees":1,"failures":[]}]'
  assert_contains "$(jq -r '.tasks[0].failures[0].reason' "$report")" "salvage/home/T1-laptop"
  # The coordinator still starts, to say what did not resume.
  assert_equal "$(coordinator_launches | wc -l)" 1

  # The ledger keeps the failure, once, with the first line team-open printed, and team-state
  # shows it until the worktree is made.
  local reason
  reason=$(jq -r '.tasks[0].failures[0].reason' "$report")
  assert_equal "$(jq -c 'select(.event == "rehome-failed") | del(.ts, .v, .writer, .prev)' "$laptop/team/ledger.jsonl")" \
    "$(jq -cn --arg r "${reason%%$'\n'*}" '{task: "T1", event: "rehome-failed", project: "home", branch: "feat/T1-work", machine: "laptop", reason: $r}')"
  on_machine laptop run_bin -0 team-state T1
  assert_contains "$output" " | not re-homed: home on laptop: feat/T1-work here has commits that "
  # Once Daniel drops laptop's commit, team-open --resume (as the resume skill runs it) makes the
  # worktree, and the failure is cleared.
  git -C "${primary:?}" branch -q -D feat/T1-work
  on_machine laptop run_bin -0 team-open --task T1 --resume home
  on_machine laptop run_bin -0 team-state T1 --json
  assert_equal "$(jq -c .rehome_failures <<<"$output")" '[]'
}

@test "a treehouse slot its lease's pre-warm dirties is handed back, so each run again leases no slot more" {
  # conv, a treehouse project, with T2 open in it on home-pc.
  local conv slots=() laptop_slots=() pool=.treehouse/conv-abc123
  conv=$(make_repo conv)
  printf '.scratch/\n' >"$conv/.gitignore"
  git -C "${conv:?}" add .gitignore
  git -C "${conv:?}" commit -q -m "chore: ignore scratch"
  git -C "${conv:?}" push -q origin main
  cat >>"$TEAM_HOME/projects.toml" <<TOML

[conv]
repo = "owner/conv"
path = "projects/conv"
base = "main"
delivery = "no-mistakes"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[conv.pool]
provider = "treehouse"
lease = "scripts/th-lease.sh"
return = "scripts/th-return.sh"
slots = ["$pool/1/conv", "$pool/2/conv"]
TOML
  scan_values_empty
  git -C "${TEAM_HOME:?}" commit -q -m "chore: register conv" projects.toml
  git -C "${TEAM_HOME:?}" push -q origin dev
  slots=("$HOME/$pool/1/conv" "$HOME/$pool/2/conv")
  git -C "${conv:?}" worktree add -q --detach "${slots[0]}" origin/main
  git -C "${conv:?}" worktree add -q --detach "${slots[1]}" origin/main
  printf '%s\n' "${slots[@]}" >"$BATS_TEST_TMPDIR/free"
  fake_pool_commands "$conv"
  run_bin -0 team-open conv feature feat move "Move it"
  git -C "${slots[0]:?}" push -q origin HEAD:refs/heads/feat/T2-move
  hand_off

  # laptop's clone of conv and its own pool, whose pre-warm rewrites a tracked file.
  local lconv=$laptop/home/projects/conv
  git clone -q "$BATS_TEST_TMPDIR/origin/conv.git" "$lconv" 2>/dev/null
  laptop_slots=("$laptop/home/$pool/1/conv" "$laptop/home/$pool/2/conv")
  git -C "${lconv:?}" worktree add -q --detach "${laptop_slots[0]}" origin/main
  git -C "${lconv:?}" worktree add -q --detach "${laptop_slots[1]}" origin/main
  printf '%s\n' "${laptop_slots[@]}" | tee "$BATS_TEST_TMPDIR/free" >"$BATS_TEST_TMPDIR/pool"
  : >"$BATS_TEST_TMPDIR/leases"
  fake_pool_commands "$lconv"
  echo 'echo rewritten >>README.md' >"$BATS_TEST_TMPDIR/prewarm"

  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$stderr" "team-resume: T2 conv: not re-homed: "
  assert_contains "$stderr" "changes to tracked files: README.md"
  assert_contains "$output" "T1 home: $laptop/home/slots/home/1 on feat/T1-work"
  assert_equal "$(pool_leases)" ""

  # Run again, as the header says a stopped resume is: the same refusal, and still no lease.
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$stderr" "team-resume: T2 conv: not re-homed: "
  assert_equal "$(pool_leases)" ""
  assert_equal "$(git -C "${laptop_slots[0]:?}" status --porcelain)$(git -C "${laptop_slots[1]:?}" status --porcelain)" ""
  # One rehome-failed per run, each with only the first line of what team-open printed, which
  # also said it handed the slot back.
  report=$(reported)
  local reason line
  reason=$(jq -r '.tasks[] | select(.task == "T2") | .failures[0].reason' "$report")
  assert_contains "$reason" "handed "
  assert_equal "$(jq -r 'select(.event == "rehome-failed") | "\(.task) \(.project) \(.machine)"' "$laptop/team/ledger.jsonl")" \
    "$(printf 'T2 conv laptop\nT2 conv laptop')"
  local -a logged
  mapfile -t logged < <(jq -r 'select(.event == "rehome-failed") | .reason' "$laptop/team/ledger.jsonl")
  for line in "${logged[@]}"; do
    assert_contains "$line" "the leased slot "
    assert_contains "$line" "changes to tracked files: README.md"
    [[ $line != *handed* ]]
  done
  [[ $reason == "${logged[-1]} "* ]]

  # Once the pre-warm is fixed, the next run finishes the resume in one slot.
  rm "$BATS_TEST_TMPDIR/prewarm"
  echo '[]' >"$laptop/home/sessions.json"
  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_contains "$output" "T2 conv: "
  assert_equal "$(pool_leases | wc -l)" "1"
  assert_equal "$(pool_leases | cut -d' ' -f2)" "T2"
  on_machine laptop run_bin -0 team-state T2 --json
  assert_equal "$(jq -c .rehome_failures <<<"$output")" '[]'
}

@test "a stale lease is refused naming --steal, and --steal takes it with the holder's name typed" {
  # home-pc died without a handoff; the team's config was shared earlier.
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${TEAM_HOME:?}" add machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: capture the config"
  git -C "${TEAM_HOME:?}" push -q origin dev
  on_machine laptop unrenewed 75
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_equal "$stderr" "team-resume: home-pc holds the lease, but this machine has seen no renewal of it for 75 min: if home-pc is gone for good, run \`team-resume --steal\` here, typing its name when asked"
  assert_equal "$(lease_json | jq -r .holder)" home-pc

  resume_by_stealing
  report=$(reported)
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .stolen_from]')" '["laptop",2,"home-pc"]'
  assert_equal "$(jq -r .stolen_from "$report")" home-pc
  assert_equal "$(coordinator_launches | wc -l)" 1
}

@test "after home-pc crashed, --steal resumes T1 from its last checkpoint, and home-pc fences itself and lists what to salvage" {
  # The team's config was shared earlier; home-pc pushed T1's branch and launched its builder.
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${TEAM_HOME:?}" add machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: capture the config"
  git -C "${TEAM_HOME:?}" push -q origin dev
  git -C "${wt:?}" push -q origin HEAD:refs/heads/feat/T1-work
  jq -cn --arg wt "$wt" '{ts: (now | todate), task: "T1", event: "launch", role: "builder", session: "81f08540",
    worktree: $wt, toolkits: [], machine: "home-pc"}' >>"$TEAM_HOME/ledger.jsonl"
  # A checkpoint of a tracked edit and a new file.
  echo "edited" >"$wt/a.txt"
  echo "b" >"$wt/b.txt"
  run_bin -0 team-checkpoint --force
  local wip at checkpoint
  wip=$(git -C "${team_origin:?}" rev-parse wip/home/T1)
  at=$(git -C "${team_origin:?}" show -s --format=%ct "$wip")
  checkpoint=$(git -C "${team_origin:?}" log -1 --format=%ct dev -- tasks/T1/scratch | jq -r 'tonumber | todate')
  # home-pc worked on, then died: no handoff, and no heartbeat run since.
  echo "later" >"$wt/a.txt"
  echo "c" >"$wt/c.txt"
  git -C "${wt:?}" add c.txt
  git -C "${wt:?}" commit -q -m "feat: c"
  on_machine laptop unrenewed 75

  local lt=$laptop/home/slots/home/1
  resume_by_stealing
  report=$(reported)
  assert_equal "$stderr" ""
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .stolen_from]')" '["laptop",2,"home-pc"]'
  assert_contains "$output" "T1 home: applied wip/home/T1 ${wip:0:7} (the checkpoint of $(jq -nr --argjson t "$at" '$t | todate')) to $lt as uncommitted changes"
  assert_contains "$output" "T1: crashed on home-pc, with no handoff since its last launch; resuming from the checkpoint of $checkpoint, to relaunch: builder"
  # The worktree is the pushed branch with the checkpoint's changes uncommitted, not the later ones.
  assert_equal "$(git -C "${lt:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${lt:?}" status --porcelain)" "$(printf '%s\n' " M a.txt" "?? b.txt")"
  assert_equal "$(cat "$lt/a.txt")" "edited"
  [[ ! -e $lt/c.txt ]]
  # The report marks T1 crashed, with the checkpoint's time and the snapshot applied.
  [[ $checkpoint > $(jq -nr --argjson t "$at" '$t | todate') || $checkpoint == $(jq -nr --argjson t "$at" '$t | todate') ]]
  assert_equal "$(jq -c '.tasks[0] | {stowed, crashed}' "$report")" \
    "{\"stowed\":null,\"crashed\":{\"machine\":\"home-pc\",\"checkpoint\":\"$checkpoint\",\"roles\":[\"builder\"]}}"
  assert_equal "$(jq -c '.tasks[0].worktrees[0].snapshot | {commit, parent, applied, reason}' "$report")" \
    "{\"commit\":\"$wip\",\"parent\":\"$head\",\"applied\":true,\"reason\":null}"

  # home-pc boots: its heartbeat's next run finds laptop's lease and fences home-pc.
  run -0 "$REPO_ROOT/bin/team-timers" run
  [[ -e $HOME/.local/state/agent-team/fenced ]]
  # Its doctor then lists what only home-pc holds, with the commands that push it to a salvage
  # branch, and fails; its team home holds nothing origin lacks, the checkpoint having pushed it.
  run -1 --separate-stderr "$REPO_ROOT/bin/team-doctor" --json
  assert_equal "$(jq -c '.[] | select(.check | startswith("salvage")) | [.check, .verdict, .reason, .fix]' <<<"$output")" \
    "$(jq -cn --arg url "$team_origin" '["salvage records", "PASS",
      "the team home holds no records that neither origin'"'"'s dev nor a salvage branch keeps", ""],
      ["salvage T1 home", "FAIL",
      "~/slots/home/1 has 1 commit on no origin branch and uncommitted changes (changes to tracked files: a.txt; untracked files: b.txt)",
      "git -C ~/slots/home/1 add -A && git -C ~/slots/home/1 commit -m \"wip: salvage from home-pc\", then git -C ~/slots/home/1 push \($url) HEAD:refs/heads/salvage/home/T1-home-pc"]')"
}

@test "a crash before T1's branch was ever pushed resumes it from wip/home/T1: the branch's commits, and the checkpoint's changes uncommitted" {
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${TEAM_HOME:?}" add machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: capture the config"
  git -C "${TEAM_HOME:?}" push -q origin dev
  jq -cn --arg wt "$wt" '{ts: (now | todate), task: "T1", event: "launch", role: "builder", session: "81f08540",
    worktree: $wt, toolkits: [], machine: "home-pc"}' >>"$TEAM_HOME/ledger.jsonl"
  # The builder's commit (feat: a) was never pushed; a checkpoint saw it with an uncommitted edit.
  echo "edited" >"$wt/a.txt"
  run_bin -0 team-checkpoint --force
  run -1 git -C "${BATS_TEST_TMPDIR:?}/origin/home.git" rev-parse -q --verify refs/heads/feat/T1-work
  on_machine laptop unrenewed 75

  local lt=$laptop/home/slots/home/1
  resume_by_stealing
  report=$(reported)
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: feat/T1-work is not on origin; it is taken from wip/home/T1, at ${head:0:7}"
  assert_contains "$output" "T1 home: applied wip/home/T1 "
  assert_equal "$(git -C "${lt:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${lt:?}" log -1 --format=%s)" "feat: a"
  assert_equal "$(git -C "${lt:?}" status --porcelain)" " M a.txt"
  assert_equal "$(jq -r '.tasks[0].worktrees[0].snapshot | "\(.parent) \(.applied)"' "$report")" "$head true"
}

@test "a crash relaunches each role whose latest launch since the last stowed nothing ended; no checkpoint is said" {
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${wt:?}" push -q origin HEAD:refs/heads/feat/T1-work
  # A planner before an earlier handoff; since it, a builder that finished its ticket, a reviewer
  # that reviewed, then a builder and a reviewer that nothing ended.
  local event
  while IFS= read -r event; do
    jq -c --arg wt "$wt" '{ts: "2026-10-23T09:00:00Z", task: "T1"} + . | if .event == "launch" then
      . + {session: "81f08540", worktree: $wt, toolkits: [], machine: "home-pc"} else . end' <<<"$event" \
      >>"$TEAM_HOME/ledger.jsonl"
  done <<'EVENTS'
{"event": "launch", "role": "planner"}
{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": ["planner"]}
{"event": "launch", "role": "builder"}
{"event": "ticket-done", "ticket": "01", "commits": ["abc1234"]}
{"event": "launch", "role": "reviewer"}
{"event": "review", "verdict": "findings", "head": "abc1234"}
{"event": "launch", "role": "builder"}
{"event": "launch", "role": "reviewer"}
EVENTS
  git -C "${TEAM_HOME:?}" add ledger.jsonl machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: the ledger"
  git -C "${TEAM_HOME:?}" push -q origin dev
  on_machine laptop unrenewed 75

  resume_by_stealing
  report=$(reported)
  assert_contains "$output" "T1 home: wip/home/T1 not applied: the team home's origin has no wip/home/T1: no checkpoint saved this task's work"
  assert_contains "$output" "T1: crashed on home-pc, with no handoff since its last launch; no checkpoint of it was found, to relaunch: builder, reviewer"
  assert_equal "$(jq -c '.tasks[0].crashed' "$report")" '{"machine":"home-pc","checkpoint":null,"roles":["builder","reviewer"]}'
  assert_equal "$(git -C "${laptop:?}/home/slots/home/1" status --porcelain)" ""
}

@test "a crash in a fix round the builder was handed by message after its pr relaunches it" {
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${wt:?}" push -q origin HEAD:refs/heads/feat/T1-work
  jq -nc --arg head "$head" '{ts: "2026-10-23T09:00:00Z", task: "T1"}
    + ({event: "pr", url: "https://github.com/owner/home/pull/1", head: $head},
       {event: "review", verdict: "findings", head: $head, sent_back: [1]})' >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" add ledger.jsonl machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: the ledger"
  git -C "${TEAM_HOME:?}" push -q origin dev
  on_machine laptop unrenewed 75

  resume_by_stealing
  report=$(reported)
  assert_contains "$output" "no checkpoint of it was found, to relaunch: builder"
  assert_equal "$(jq -c '.tasks[0].crashed.roles' "$report")" '["builder"]'
}

# as_topic: T1 made a topic task, as team-topic open opens one on Daniel's word: its opened of the
# path topic, its launch of the role topic, and its live session T1-topic.
as_topic() {
  jq -c 'if .task != "T1" then .
    elif .event == "opened" then . + {path: "topic", type: "research", message: "1564000000000000514",
      channel: "1561234567890123456"}
    elif .event == "launch" then .role = "topic" else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/ledger.next"
  mv "$TEAM_HOME/ledger.next" "$TEAM_HOME/ledger.jsonl"
  jq 'map(if .name == "T1-builder" then .name = "T1-topic" else . end)' "$HOME/sessions.json" >"$HOME/sessions.next"
  mv "$HOME/sessions.next" "$HOME/sessions.json"
}

@test "a topic stowed at a handoff resumes with its worktree and scratch, and the report names topic to relaunch" {
  as_topic
  hand_off
  on_machine laptop run_bin -0 --separate-stderr team-resume
  report=$(reported)
  assert_contains "$output" "T1 home: $laptop/home/slots/home/1 on feat/T1-work at ${head:0:7}, moved from $wt, scratch restored from tasks/T1/scratch"
  assert_equal "$(cat "$laptop/home/slots/home/1/.scratch/task/spec.md")" "spec"
  assert_equal "$(jq -c '.tasks | map({task, roles: .stowed.roles, sessions: .stowed.sessions, from: .stowed.machine, crashed, failures})' "$report")" \
    '[{"task":"T1","roles":["topic"],"sessions":["topic"],"from":"home-pc","crashed":null,"failures":[]}]'
}

@test "a crashed topic lists topic to relaunch, for a resume-crash brief" {
  as_topic
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${wt:?}" push -q origin HEAD:refs/heads/feat/T1-work
  git -C "${TEAM_HOME:?}" add ledger.jsonl machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: the ledger"
  git -C "${TEAM_HOME:?}" push -q origin dev
  on_machine laptop unrenewed 75

  resume_by_stealing
  report=$(reported)
  assert_contains "$output" "T1: crashed on home-pc, with no handoff since its last launch; no checkpoint of it was found, to relaunch: topic"
  assert_equal "$(jq -c '.tasks[0].crashed.roles' "$report")" '["topic"]'
}

@test "a crashed task whose last launch was ops lists no role to relaunch: Daniel asks again" {
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${wt:?}" push -q origin HEAD:refs/heads/feat/T1-work
  # A planner before an earlier handoff; since it, only an ops session on Daniel's request.
  local event
  while IFS= read -r event; do
    jq -c --arg wt "$wt" '{ts: "2026-10-23T09:00:00Z", task: "T1"} + . | if .event == "launch" then
      . + {session: "81f08540", worktree: $wt, toolkits: [], machine: "home-pc"} else . end' <<<"$event" \
      >>"$TEAM_HOME/ledger.jsonl"
  done <<'EVENTS'
{"event": "launch", "role": "planner"}
{"event": "stowed", "machine": "home-pc", "worktrees": [], "roles": ["planner"]}
{"event": "launch", "role": "ops", "toolkits": ["prod-read"], "request": "https://discord.com/channels/1/2/3"}
EVENTS
  git -C "${TEAM_HOME:?}" add ledger.jsonl machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: the ledger"
  git -C "${TEAM_HOME:?}" push -q origin dev
  on_machine laptop unrenewed 75

  resume_by_stealing
  report=$(reported)
  assert_contains "$output" "T1: crashed on home-pc, with no handoff since its last launch; no checkpoint of it was found, to relaunch: no role"
  assert_equal "$(jq -c '.tasks[0].crashed.roles' "$report")" '[]'
}

# The coordinator's settings deny it; a worker's command-guard refuses it where a command starts.
@test "the coordinator is denied typing team-resume --steal, and a worker's command-guard refuses it" {
  local command
  for command in "team-resume --steal" "$REPO_ROOT/bin/team-resume --steal" "TEAM_LEASE_TTY=/tmp/x bin/team-resume --steal"; do
    denied_in "$REPO_ROOT/coordinator.settings.json" "$command" || { echo "coordinator.settings.json allows: $command" >&2; return 1; }
    run_bin -2 --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$command" '{tool_name: "Bash", tool_input: {command: $c}}')"
    assert_contains "$stderr" "Blocked by command-guard: a lease steal is Daniel's word, through the coordinator"
  done
  if denied_in "$REPO_ROOT/coordinator.settings.json" "team-resume --wait"; then echo "coordinator.settings.json denies: team-resume --wait" >&2; return 1; fi
  run_bin -0 --separate-stderr hooks/command-guard <<<'{"tool_name": "Bash", "tool_input": {"command": "team-resume --wait"}}'
}

@test "a malformed command line is a usage error, and a machine with no name is refused" {
  local args
  for args in "--now" "--wait --steal" "extra" "--unless-stopped extra"; do
    # shellcheck disable=SC2086 # each case is its words
    on_machine laptop run_bin -2 --separate-stderr team-resume $args
    assert_contains "$stderr" "usage: team-resume [--wait | --steal] [--unless-stopped]"
  done
  rm "$laptop/home/.config/agent-team/machine"
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$stderr" "team-resume: this machine has no team name"
  run_bin -0 team-resume --help
  assert_contains "$output" "Usage: team-resume [--wait | --steal] [--unless-stopped]"
}

@test "--unless-stopped reaches claude-coordinator: a stopped coordinator is not started, and the marker stays" {
  hand_off
  local marker=$laptop/home/.local/state/agent-team/coordinator-stopped
  mkdir -p "${marker%/*}"
  echo '{"at": "2026-07-01T10:00:00Z"}' >"$marker"

  on_machine laptop run_bin -1 --separate-stderr team-resume --unless-stopped
  assert_contains "$stderr" "coordinator: the coordinator was stopped with --stop; run claude-coordinator to start it"
  assert_equal "$(coordinator_launches)" ""
  [[ -e $marker ]]

  on_machine laptop run_bin -0 team-resume
  assert_equal "$(coordinator_launches | wc -l)" 1
  [[ ! -e $marker ]]
}

@test "a resume the heartbeat started leaves a heartbeat disabled under its doctor disabled" {
  hand_off
  on_machine laptop run_bin -0 team-timers enable
  local flag=$laptop/home/.local/state/agent-team/heartbeat-enabled
  [[ -e $flag ]]
  sed -i '2i rm -f "$HOME/.local/state/agent-team/heartbeat-enabled"' "$TEAM_DOCTOR"

  on_machine laptop run_bin -0 team-resume --unless-stopped
  assert_contains "$output" "the heartbeat is disabled, and stays so"
  [[ ! -e $flag ]]
}

# The heartbeat starts it from teamd's service, which has no terminal.
@test "with no terminal and no input, a resume reaches its coordinator start" {
  command -v setsid >/dev/null || skip "no setsid to leave the terminal with"
  hand_off

  on_machine laptop run -0 --separate-stderr setsid --wait "${CODE_CHECKOUT:?}/bin/team-resume" --unless-stopped </dev/null
  assert_contains "$output" "coordinator: started, with the resume skill and the report"
  assert_equal "$(coordinator_launches | wc -l)" 1
}

# open_ticket <NN>: T1's ticket NN worktree beside its task worktree on home-pc (team-open
# --ticket, in slot 2), with a commit on its ticket branch, never pushed; prints its path.
open_ticket() {
  local twt
  mkdir -p "$wt/.scratch/task/tickets"
  printf '# %s: t\n\nBlocked by: None\n' "$1" >"$wt/.scratch/task/tickets/$1-t.md"
  twt=$(TEAM_HOME=$TEAM_HOME "$REPO_ROOT/bin/team-open" --task T1 --ticket "$1" 2>/dev/null | jq -r .worktree)
  echo "$1" >"$twt/ticket-$1.txt"
  git -C "${twt:?}" add "ticket-$1.txt"
  git -C "${twt:?}" commit -q -m "feat: ticket $1"
  printf '%s\n' "$twt"
}

@test "T287: after a handoff, laptop re-makes the task worktrees first, then each ticket worktree from its wip ref, each with its ticket" {
  # T1 has ticket 02's worktree in home, and after it a worktree added in a second project, side.
  local side twt thead lt
  side=$(make_repo side)
  printf '.scratch/\n' >"$side/.gitignore"
  git -C "${side:?}" add .gitignore
  git -C "${side:?}" commit -q -m "chore: ignore scratch"
  git -C "${side:?}" push -q origin main
  git clone -q "$BATS_TEST_TMPDIR/origin/side.git" "$laptop/home/projects/side" 2>/dev/null
  local entry
  entry=$(sed -n '/^\[home\]/,$p' "$TEAM_HOME/projects.toml" | sed 's/home/side/g')
  printf '%s\n' "$entry" >>"$TEAM_HOME/projects.toml"
  twt=$(open_ticket 02)
  thead=$(git -C "${twt:?}" rev-parse HEAD)
  echo "ticket 02's note" >"$twt/.scratch/task/note.md"
  run_bin -0 team-open --task T1 --add side feat side
  echo "side spec" >"$HOME/slots/side/1/.scratch/task/spec.md"
  hand_off

  on_machine laptop run_bin -0 --separate-stderr team-resume
  report=$(reported)
  assert_equal "$stderr" ""
  lt=$laptop/home/slots/home/2
  assert_equal "$(grep '^T1 ' <<<"$output" | sed -E 's/ at [0-9a-f]{7},/,/')" "$(printf '%s\n' \
    "T1 home: $laptop/home/slots/home/1 on feat/T1-work, moved from $wt, scratch restored from tasks/T1/scratch" \
    "T1 side: $laptop/home/slots/side/1 on feat/T1-side, moved from $HOME/slots/side/1, scratch restored from tasks/T1/scratch-side" \
    "T1 home--02: $lt on feat/T1-work--02, moved from $twt, scratch restored from tasks/T1/scratch--02")"
  # The ticket worktree is its ticket branch at home-pc's head, which only the wip ref kept, with
  # its own task directory.
  assert_equal "$(git -C "${lt:?}" branch --show-current)" "feat/T1-work--02"
  assert_equal "$(git -C "${lt:?}" rev-parse HEAD)" "$thead"
  assert_equal "$(cat "$lt/.scratch/task/note.md")" "ticket 02's note"
  assert_equal "$(git -C "${BATS_TEST_TMPDIR:?}/origin/home.git" for-each-ref refs/heads/feat/T1-work--02)" ""
  # The report and the ledger name each by its project and ticket.
  assert_equal "$(jq -c '.tasks[0] | {worktrees: (.worktrees | map([.project, .ticket, .branch, .moved])), failures}' "$report")" \
    '{"worktrees":[["home",null,"feat/T1-work",true],["side",null,"feat/T1-side",true],["home","02","feat/T1-work--02",true]],"failures":[]}'
  assert_equal "$(jq -r '.tasks[0].worktrees[2].head' "$report")" "$thead"
  assert_equal "$(jq -c 'select(.event == "worktree-moved") | [.project, .ticket, .worktree]' "$laptop/team/ledger.jsonl")" \
    "$(printf '%s\n' "[\"home\",null,\"$laptop/home/slots/home/1\"]" "[\"side\",null,\"$laptop/home/slots/side/1\"]" \
      "[\"home\",\"02\",\"$lt\"]")"
  on_machine laptop check_passes_unchained
}

@test "T287: a ticket worktree that cannot be re-made is a rehome-failed with its ticket, while the task's worktree resumes" {
  local twt thead
  twt=$(open_ticket 02)
  thead=$(git -C "${twt:?}" rev-parse HEAD)
  hand_off
  # The checkpoint's wip/home/T1--02 is gone from the team home's origin.
  git -C "${team_origin:?}" update-ref -d refs/heads/wip/home/T1--02

  on_machine laptop run_bin -1 --separate-stderr team-resume
  report=$(reported)
  local reason="feat/T1-work--02 is on no origin, a ticket branch being kept only by the checkpoint, and the team home's origin has no wip/home/T1--02, so T1's ticket 02 worktree in home cannot be made here"
  assert_contains "$stderr" "team-resume: T1 home--02: not re-homed: $reason"
  assert_contains "$output" "T1 home: $laptop/home/slots/home/1 on feat/T1-work at "
  assert_equal "$(jq -c '.tasks[0] | {worktrees: (.worktrees | map([.project, .ticket])), failures}' "$report")" \
    "$(jq -cn --arg r "$reason" '{worktrees: [["home", null]], failures: [{project: "home", branch: "feat/T1-work--02", reason: $r, ticket: "02"}]}')"
  assert_equal "$(jq -c 'select(.event == "rehome-failed") | del(.ts, .v, .writer, .prev)' "$laptop/team/ledger.jsonl")" \
    "$(jq -cn --arg r "$reason" '{task: "T1", event: "rehome-failed", project: "home", branch: "feat/T1-work--02", machine: "laptop", reason: $r, ticket: "02"}')"
  # team-state shows it apart from the task's worktree, made since, until the ticket's is made.
  on_machine laptop run_bin -0 team-state T1
  assert_contains "$output" " | not re-homed: home--02 on laptop: $reason"
  git -C "${twt:?}" push -q "$team_origin" "HEAD:refs/heads/wip/home/T1--02"
  on_machine laptop run_bin -0 team-open --task T1 --resume home --ticket 02
  assert_equal "$(git -C "${laptop:?}/home/slots/home/2" rev-parse HEAD)" "$thead"
  on_machine laptop run_bin -0 team-state T1 --json
  assert_equal "$(jq -c .rehome_failures <<<"$output")" '[]'
}

# The ts of T1's latest <event>: ts_of <event>
ts_of() {
  jq -r --arg event "$1" 'select(.task == "T1" and .event == $event) | .ts' "$TEAM_HOME/ledger.jsonl" | tail -n 1
}

@test "T806's order: a wait on Daniel after the topic's stow pause is refused for held, and the resume lists the hold" {
  as_topic
  run_bin -0 team-log T1 paused cause=stow role=topic "reason=stowed"
  refuses_wait Daniel "has stopped (a stow at $(ts_of paused))"
  run_bin -0 team-log T1 held message=1563000000000000900 "reason=Daniel parked it"
  "$REPO_ROOT/bin/team-handoff" --here >/dev/null
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(task_lines)" "T1: on hold, not relaunched: held: Daniel parked it"
  assert_equal "$(jq -c '.tasks[0] | [.hold, .stowed.roles, [.worktrees[].worktree]]' "$(reported)")" \
    "[\"held: Daniel parked it\",[\"topic\"],[\"$wt\"]]"
}

# home-pc ready to restart with no handoff: its config captured, so the resume's apply changes
# nothing.
captured() {
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${TEAM_HOME:?}" add machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: capture the config"
  git -C "${TEAM_HOME:?}" push -q origin dev
}

# home-pc restarted <seconds> from now, after every line logged by then: every session ended.
restarted() {
  TEAM_BOOT_TIME=$(($(date +%s) + ${1:-5}))
  export TEAM_BOOT_TIME
  echo '[]' >"$HOME/sessions.json"
}

# This boot's start, as a refusal names it: boot_at
boot_at() {
  jq -rn --argjson boot "$TEAM_BOOT_TIME" '$boot | todate'
}

# The report's fields on what stands on T1: standing
standing() {
  jq -c '.tasks[0] | {hold, asks, waits}' "$(reported)"
}

# A line of T1's stow: stow_line <stowing|stowed|stow-failed>
stow_line() {
  jq -cn --arg event "$1" '{ts: (now | todate), task: "T1", event: $event, machine: "home-pc", cause: "machine"}
    + {stowing: {roles: ["builder"]}, stowed: {roles: ["builder"], worktrees: []}, "stow-failed": {reason: "no answer"}}[$event]' \
    >>"$TEAM_HOME/ledger.jsonl"
}

# A builder of T1's ticket 02, as team-worker logs its launch.
launch_ticket_builder() {
  jq -cn --arg wt "$wt" '{ts: (now | todate), task: "T1", event: "launch", role: "builder", ticket: "02",
    session: "5d5d5d5d", worktree: $wt, toolkits: [], machine: "home-pc"}' >>"$TEAM_HOME/ledger.jsonl"
}

# A failed step of T1's stow, as team-stow logs it: step_failed <step> <reason> [<project>]
step_failed() {
  jq -cn --arg step "$1" --arg reason "$2" --arg project "${3:-}" \
    '{ts: (now | todate), task: "T1", event: "stow-step-failed", machine: "home-pc", step: $step, reason: $reason}
    + if $project == "" then {} else {project: $project} end' >>"$TEAM_HOME/ledger.jsonl"
}

# What stands on a task, of each kind: Daniel's hold, an ask that names two tickets, two waits
# (one a ticket's) and a blocked: each_kind
each_kind() {
  run_bin -0 team-log T1 held message=1563000000000000900 "reason=Daniel parked it"
  run_bin -0 team-log T1 asked id=a1 "text=Ship tickets 02 and 03?" 'tickets=["02","03"]'
  run_bin -0 team-log T1 waiting on=GitHub "reason=an outage"
  run_bin -0 team-log T1 blocked "reason=no access"
  run_bin -0 team-log T1 waiting on=T7 "reason=ticket 02 needs its fix" session=5d5d5d5d
}

# assert_each_kind: the report and the run's lines give what each_kind logged.
assert_each_kind() {
  assert_equal "$(standing | jq -c 'del(.waits[].since)')" "$(jq -cn '{hold: "held: Daniel parked it",
    asks: [{id: "a1", text: "Ship tickets 02 and 03?", tickets: ["02", "03"]}],
    waits: [{id: "waiting-1", kind: "waiting", on: "GitHub", reason: "an outage", ticket: null},
      {id: "blocked-1", kind: "blocked", on: null, reason: "no access", ticket: null},
      {id: "waiting-2", kind: "waiting", on: "T7", reason: "ticket 02 needs its fix", ticket: "02"}]}')"
  assert_equal "$(task_lines)" "$(printf '%s\n' \
    "T1: on hold, not relaunched: held: Daniel parked it" \
    "T1: unanswered ask a1: Ship tickets 02 and 03? (tickets 02, 03)" \
    "T1: waiting on GitHub since $(standing | jq -r '.waits[0].since'): an outage" \
    "T1: blocked since $(standing | jq -r '.waits[1].since'): no access" \
    "T1: waiting on T7 since $(standing | jq -r '.waits[2].since'): ticket 02 needs its fix (ticket 02)")"
}

@test "a restart's orders: a wait on Daniel is refused with a shutdown's pause and with no park, and every resume lists the hold" {
  captured
  restarted
  refuses_wait Daniel "has stopped (this machine's restart at $(boot_at))"
  run_bin -0 team-log T1 paused cause=shutdown role=builder "reason=shut down"
  refuses_wait Daniel "has stopped (this machine's restart at $(boot_at))"
  run_bin -0 team-log T1 held message=1563000000000000900 "reason=Daniel parked it"

  local boot
  for boot in 5 100; do
    restarted "$boot"
    run_bin -0 --separate-stderr team-resume
    assert_equal "$(jq -c '.tasks[0] | [.hold, .unstowed.roles]' "$(reported)")" '["held: Daniel parked it",["builder"]]'
    assert_equal "$(task_lines)" "T1: on hold, not relaunched: held: Daniel parked it"
  done
}

@test "a task with only a pause, unstowed or stowed, has nothing standing on it" {
  captured
  run_bin -0 team-log T1 paused cause=shutdown role=builder "reason=shut down"
  restarted
  run_bin -0 --separate-stderr team-resume
  assert_equal "$(jq -c '.tasks[0].unstowed.roles' "$(reported)")" '["builder"]'
  assert_equal "$(standing)" '{"hold":null,"asks":[],"waits":[]}'
  assert_equal "$(task_lines)" ""

  echo '[]' >"$HOME/sessions.json"
  "$REPO_ROOT/bin/team-handoff" --here >/dev/null
  echo '[]' >"$HOME/sessions.json"
  run_bin -0 --separate-stderr team-resume
  assert_equal "$(jq -c '.tasks[0].stowed.roles' "$(reported)")" '["builder"]'
  assert_equal "$(standing)" '{"hold":null,"asks":[],"waits":[]}'
  assert_equal "$(task_lines)" ""
}

@test "the report and the run name each failed step of a task's stow since its latest launch, an ops launch apart, once" {
  step_failed stacks "an earlier launch's failure" home
  launch_ticket_builder
  step_failed stacks "docker compose down failed: no such network" home
  step_failed sessions "claude rm failed"
  step_failed stacks "docker compose down failed: no such network" home
  jq -cn '{ts: (now | todate), task: "T1", event: "launch", role: "ops", session: "0d0d0d0d", toolkits: ["prod-read"],
    request: "https://discord.com/channels/1/2/3", machine: "home-pc"}' >>"$TEAM_HOME/ledger.jsonl"
  "$REPO_ROOT/bin/team-handoff" --here >/dev/null
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(jq -c '.tasks[0].stow_failures | map([.machine, .step, .project, .reason])' "$(reported)")" \
    '[["home-pc","stacks","home","docker compose down failed: no such network"],["home-pc","sessions",null,"claude rm failed"]]'
  local at
  at=$(jq -r '.tasks[0].stow_failures[0].ts' "$(reported)")
  assert_contains "$output" "T1: a step of its stow failed on home-pc at $at: stacks of home: docker compose down failed: no such network"
  assert_contains "$output" "T1: a step of its stow failed on home-pc at "
  assert_contains "$output" ": sessions: claude rm failed"
  assert_equal "$(grep -c "a step of its stow failed" <<<"$output")" 2
}

@test "a stowed task's report lists the hold, the asks and every other wait" {
  launch_ticket_builder
  each_kind
  "$REPO_ROOT/bin/team-handoff" --here >/dev/null
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(jq -r '.tasks[0].stowed != null' "$(reported)")" true
  assert_each_kind
}

@test "a task a restart left unstowed lists the same hold, asks and waits" {
  captured
  launch_ticket_builder
  each_kind
  restarted

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(jq -r '.tasks[0].unstowed != null' "$(reported)")" true
  assert_each_kind
}

@test "a crashed task lists the same hold, asks and waits" {
  launch_ticket_builder
  each_kind
  "$REPO_ROOT/bin/team-config" capture >/dev/null
  git -C "${wt:?}" push -q origin HEAD:refs/heads/feat/T1-work
  git -C "${TEAM_HOME:?}" add ledger.jsonl machine
  git -C "${TEAM_HOME:?}" commit -q -m "chore: the ledger"
  git -C "${TEAM_HOME:?}" push -q origin dev
  on_machine laptop unrenewed 75

  resume_by_stealing

  assert_equal "$(jq -r '.tasks[0].crashed != null' "$(reported)")" true
  assert_each_kind
}

@test "an answered ask, a passed one and a wait that ended are in no field" {
  captured
  run_bin -0 team-log T1 asked id=a1 "text=Which port?"
  run_bin -0 team-log T1 answered id=a1 "answer=the first"
  run_bin -0 team-log T1 asked id=a2 "text=Which colour?"
  run_bin -0 team-log T1 waiting on=GitHub "reason=an outage"
  run_bin -0 team-log T1 resumed id=waiting-1
  run_bin -0 team-log T1 blocked "reason=no access"
  jq -cn --arg wt "$wt" '{ts: (now | todate), task: "T1", event: "launch", role: "builder", session: "81f08540",
    worktree: $wt, toolkits: [], machine: "home-pc", past_ask: ["a2"]}' >>"$TEAM_HOME/ledger.jsonl"
  restarted

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(standing)" '{"hold":null,"asks":[],"waits":[]}'
  assert_equal "$(task_lines)" ""
}

@test "a planner's own wait on Daniel from before a restart, or before its stow, is in waits" {
  captured
  jq -c 'if .event == "launch" then .role = "planner" else . end' "$TEAM_HOME/ledger.jsonl" >"$TEAM_HOME/ledger.next"
  mv "$TEAM_HOME/ledger.next" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T1 waiting on=Daniel "reason=interviewing Daniel"
  local waits='{"hold":null,"asks":[],"waits":[{"id":"waiting-1","kind":"waiting","on":"Daniel","reason":"interviewing Daniel","ticket":null}]}'
  restarted

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(standing | jq -c 'del(.waits[].since)')" "$waits"
  assert_equal "$(standing | jq -r '.waits[0].since')" "$(ts_of waiting)"
  assert_equal "$(task_lines)" "T1: waiting on Daniel since $(ts_of waiting): interviewing Daniel"

  echo '[]' >"$HOME/sessions.json"
  "$REPO_ROOT/bin/team-handoff" --here >/dev/null
  echo '[]' >"$HOME/sessions.json"
  run_bin -0 --separate-stderr team-resume
  assert_equal "$(jq -r '.tasks[0].stowed != null' "$(reported)")" true
  assert_equal "$(standing | jq -c 'del(.waits[].since)')" "$waits"
}

@test "after a failed stow, the worker's own wait is in waits, and its ask in asks alone" {
  captured
  stow_line stowing
  stow_line stow-failed
  run_bin -0 team-log T1 resumed all=true
  run_bin -0 team-log T1 waiting on=GitHub "reason=an outage"
  run_bin -0 team-log T1 asked id=a1 "text=Which port?"
  restarted

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(standing | jq -c 'del(.waits[].since)')" \
    '{"hold":null,"asks":[{"id":"a1","text":"Which port?","tickets":null}],"waits":[{"id":"waiting-1","kind":"waiting","on":"GitHub","reason":"an outage","ticket":null}]}'
  assert_equal "$(task_lines | head -n 1)" "T1: unanswered ask a1: Which port?"
}

@test "during a second stow and after its stowed, the ask stays in asks and the wait in waits" {
  captured
  stow_line stowing
  stow_line stowed
  run_bin -0 team-log T1 asked id=a1 "text=Which port?"
  run_bin -0 team-log T1 waiting on=GitHub "reason=an outage"
  stow_line stowing
  echo '[]' >"$HOME/sessions.json"
  local expected='{"hold":null,"asks":[{"id":"a1","text":"Which port?","tickets":null}],"waits":[{"id":"waiting-1","kind":"waiting","on":"GitHub","reason":"an outage","ticket":null}]}'

  run_bin -0 --separate-stderr team-resume
  assert_equal "$(standing | jq -c 'del(.waits[].since)')" "$expected"

  stow_line stowed
  echo '[]' >"$HOME/sessions.json"
  run_bin -0 --separate-stderr team-resume
  assert_equal "$(standing | jq -c 'del(.waits[].since)')" "$expected"
}

@test "past an ops launch, the word and ask before it are listed, and only a wait after it" {
  captured
  stow_line stowed
  run_bin -0 team-log T1 held message=1563000000000000900 "reason=Daniel parked it"
  run_bin -0 team-log T1 asked id=a1 "text=Which port?"
  run_bin -0 team-log T1 waiting on=Jira "reason=before the ops session"
  jq -cn '{ts: (now | todate), task: "T1", event: "launch", role: "ops", session: "0d0d0d0d",
    toolkits: ["prod-read"], request: "https://discord.com/channels/1/2/3"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-log T1 waiting on=GitHub "reason=after it"
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(standing | jq -c 'del(.waits[].since, .waits[].id)')" \
    '{"hold":"held: Daniel parked it","asks":[{"id":"a1","text":"Which port?","tickets":null}],"waits":[{"kind":"waiting","on":"GitHub","reason":"after it","ticket":null}]}'
}

# held_under_way: Daniel's hold logged between a stowing and its stowed, and the resume lists it.
held_under_way() {
  stow_line stowing
  run_bin -0 team-log T1 held message=1563000000000000900 "reason=Daniel parked it"
  stow_line stowed
  echo '[]' >"$HOME/sessions.json"
  run_bin -0 --separate-stderr team-resume
  assert_equal "$(jq -r '.tasks[0].hold' "$(reported)")" "held: Daniel parked it"
}

@test "Daniel's hold logged between a first stowing and its stowed is listed" {
  captured
  held_under_way
}

@test "Daniel's hold logged between a second stowing and its stowed is listed" {
  captured
  stow_line stowing
  stow_line stowed
  held_under_way
}

@test "after a stow on home-pc and one from laptop, the report names the role that waits and the hold logged between them" {
  hand_off
  on_machine laptop run_bin -0 team-resume
  on_machine laptop run_bin -0 team-log T1 held message=1563000000000000900 "reason=Daniel parked it"
  on_machine laptop run_bin -0 team-stow T1
  assert_contains "$output" "stowed: T1 roles builder;"

  # The first run's coordinator is still live, so this run reports and then refuses a second one.
  on_machine laptop run_bin -1 --separate-stderr team-resume
  assert_contains "$stderr" "a coordinator is already live"

  assert_equal "$(jq -c '.tasks[0] | [.stowed.machine, .stowed.roles, .hold]' "$(reported)")" \
    '["laptop",["builder"],"held: Daniel parked it"]'
}

@test "Daniel's hold logged after a failed stow stands through the next stow" {
  captured
  stow_line stowing
  stow_line stow-failed
  run_bin -0 team-log T1 held message=1563000000000000900 "reason=Daniel parked it"
  stow_line stowing
  stow_line stowed
  echo '[]' >"$HOME/sessions.json"

  run_bin -0 --separate-stderr team-resume

  assert_equal "$(jq -c '.tasks[0] | [.hold, .stowed.roles]' "$(reported)")" '["held: Daniel parked it",["builder"]]'
  assert_equal "$(task_lines)" "T1: on hold, not relaunched: held: Daniel parked it"
}
