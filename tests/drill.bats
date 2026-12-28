#!/usr/bin/env bats
# The two-machine drill: the plan's acceptance test of moving the team, end to end through the real
# commands. Each test starts from a fresh pair of machines on one bare team-home origin and one bare
# project origin: home-pc (this sandbox's HOME) holds the lease with its heartbeat enabled, its
# coordinator started by claude-coordinator and its assistant by claude-assistant, and T1 opened in
# the git pool project home with a builder launched by team-worker and its first commit made; laptop
# (make_machine) is the machine the team moves to. claude, gh, curl and op are the sandbox's stubs
# (claude keeps each machine's sessions under its own HOME), and team-resume's doctor is a stub that
# passes (TEAM_DOCTOR): the doctor's own lines are tests/team-doctor*.bats', and the crash test runs
# the real one on home-pc for its salvage lines. The commands run with the worker login off:
# setup's, and every $REPO_ROOT/bin call, from login_off_checkout's copy, run_bin's after setup from
# code_checkout's.
# Scenarios: a clean handoff and resume, one of a task with a ticket worktree whose builder
# --fill relaunches on the other machine, the shutdown (team-handoff --here, then team-resume on
# the same machine after the restart), the records rewrite's cutover (sops/records-rewrite.md)
# with home-pc resuming after its own handoff, a handoff of a worker that never answered STOW, a
# stale lease stolen, a crash between checkpoints, and a GitHub outage held in offline mode.

load helpers/common
load helpers/docker

setup() {
  sandbox
  login_off_checkout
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
  # The team's Claude config, captured earlier: each machine has it, or applies it on resume.
  mkdir -p "$TEAM_HOME/machine/claude" "$HOME/.claude"
  echo "Shared instructions." >"$TEAM_HOME/machine/claude/CLAUDE.md"
  cp "$TEAM_HOME/machine/claude/CLAUDE.md" "$HOME/.claude/CLAUDE.md"
  team_origin=$(hold_lease home-pc)

  # Discord answers every post and thread with an id.
  stub_reply curl '{"id":"1563000000000000001"}'
  # The task's thread opens through the door on the stub Discord, as 1563000000000000001 and on.
  discord_stub 1563000000000000001
  fake_service_managers
  # claude: each machine's sessions in its own HOME's sessions.json; --bg starts one, its id from
  # the machine and the name; stop marks it stopped, rm takes it off; no plugins and no MCP servers.
  stub_script claude <<'SH'
list=$HOME/sessions.json
[[ -e $list ]] || echo '[]' >"$list"
case $1 in
  agents) cat "$list" ;;
  stop) jq --arg id "$2" 'map(if .id == $id then .status = "stopped" else . end)' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  rm) jq --arg id "$2" 'map(select(.id != $id))' "$list" >"$list.next" && mv "$list.next" "$list" ;;
  plugin) echo '[]' ;;
  mcp) echo 'No MCP servers configured. Use `claude mcp add` to add a server.' ;;
  --bg)
    name='' prev=''
    for arg in "$@"; do
      if [[ $prev == --name ]]; then name=$arg; fi
      prev=$arg
    done
    id=$(printf '%s %s' "$HOME" "$name" | sha256sum | cut -c1-8)
    jq --arg id "$id" --arg name "$name" '. + [{id: $id, name: $name, status: "busy", state: "working"}]' \
      "$list" >"$list.next" && mv "$list.next" "$list"
    echo "Started background session $id ($name). Attach with: claude attach $id" ;;
  *) echo "claude stub: unplanned call: $*" >&2; exit 64 ;;
esac
SH
  export TEAM_DOCTOR=$BATS_TEST_TMPDIR/doctor
  cat >"$TEAM_DOCTOR" <<'SH'
#!/usr/bin/env bash
echo '[{"check": "machine", "verdict": "PASS", "reason": "named", "fix": ""}]'
SH
  chmod +x "$TEAM_DOCTOR"

  # home-pc runs the team: the heartbeat, the coordinator, T1 and its builder.
  "$REPO_ROOT/bin/team-timers" enable >/dev/null
  run_bin -0 claude-coordinator "$TEAM_HOME"
  coordinator=$(session_id coordinator)
  # The assistant beside it, its Discord state read from the coordinator's access file.
  daniel_heard "$HOME"
  run_bin -0 claude-assistant
  assistant=$(session_id assistant)
  run_bin -0 team-open home feature feat work "Do the work"
  wt=$HOME/slots/home/1
  run_bin -0 team-thread T1 home "Do the work"
  echo "the brief" >"$TEAM_HOME/tasks/T1/brief.md"
  # Its plan approved, a feature task takes its builder.
  run_bin -0 team-log T1 ruling on=plan level=minor 'what=Approve the plan' 'why=It is small' 'cost=A fix round'
  run_bin -0 team-log T1 plan-approved by=coordinator
  # Its sessions list no pid, so on Linux team-capacity place warns that it cannot place it.
  run_bin -0 --separate-stderr team-worker T1 builder "$wt" -- "Read your brief at $TEAM_HOME/tasks/T1/brief.md"
  builder=$output
  # The builder's first commit, and the task directory it works from.
  echo "spec" >"$wt/.scratch/task/spec.md"
  echo "a" >"$wt/a.txt"
  git -C "${wt:?}" add a.txt
  git -C "${wt:?}" commit -q -m "feat: a"

  make_machine laptop
  laptop=$BATS_TEST_TMPDIR/machines/laptop
  daniel_heard "$laptop/home"
  code_checkout
  lt=$laptop/home/slots/home/1
  state=$HOME/.local/state/agent-team
}

# The coordinator's Discord access file in <home>, with Daniel's id, which claude-assistant reads.
daniel_heard() {
  echo '{"dmPolicy": "allowlist", "allowFrom": ["757"], "groups": {}, "pending": {}}' \
    >"$1/.claude/channels/discord/access.json"
}

# The id of home-pc's session named <name>.
session_id() {
  jq -r --arg name "$1" '.[] | select(.name == $name) | .id' "$HOME/sessions.json"
}

# Whether home-pc has no session named coordinator.
coordinator_removed() {
  [[ -z $(session_id coordinator) ]]
}

# Each claude --bg call laptop made (one naming a file under its HOME), as JSON arguments.
laptop_launches() {
  stub_calls claude | jq -c --arg home "$laptop/home/" 'select(.[0] == "--bg" and any(.[]; startswith($home)))'
}

# The name of each session laptop launched, one per line.
laptop_launched() {
  laptop_launches | jq -r '.[index("--name") + 1]'
}

# The status of each of home-pc's sessions, "<name> <status>", one per line.
home_pc_sessions() {
  jq -r '.[] | "\(.name) \(.status)"' "$HOME/sessions.json"
}

# The ledger's events of <kind> on <machine>'s team home, compact, without their times.
events_of() {
  jq -c --arg kind "$1" 'select(.event == $kind) | del(.ts, .v, .writer, .prev)' "$2/ledger.jsonl"
}

# The report the last team-resume wrote, as its report line names it: reported
reported() {
  sed -n 's/^report: //p' <<<"$output"
}

# home-pc's team guard fence hook on a call to <tool> with <input> (JSON), as Claude Code sends it:
# fence_hook <status> <tool> <input>
fence_hook() {
  run_bin "$1" --separate-stderr team guard fence <<<"$(jq -cn --arg tool "$2" --argjson input "$3" \
    '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: $tool, tool_input: $input}')"
}

# The content of each of the bot's messages in #coordinator on the stub Discord, where teamd posts
# the heartbeat's notices, oldest first, one JSON string per line.
posts() {
  find "${DISCORD_STUB_DIR:?}" -maxdepth 1 -name 'message-1562486564871995482-*.json' -print0 |
    xargs -0r jq -c 'select(.author.bot == true) | {id, content}' | jq -sc 'sort_by((.id | length), .id) | .[].content'
}

@test "handoff and resume: home-pc stows T1 and releases; laptop takes the lease at epoch 2, T1's worktree and its coordinator" {
  # On STOW the builder commits what is unfinished and writes handoff.md; the handoff pushes it.
  echo "half" >"$wt/b.txt"
  git -C "${wt:?}" add b.txt
  git -C "${wt:?}" commit -q -m "wip: b is half done"
  echo "next: finish b" >"$wt/.scratch/task/handoff.md"
  local head
  head=$(git -C "${wt:?}" rev-parse HEAD)

  run_bin -0 team-handoff
  [[ ${lines[-3]} == "Released at "*" from home-pc. The \`team-resume --wait\` started on the other machine takes the team now; with none running there, run \`team-resume\` there." ]]
  assert_equal "${lines[-2]}" "teamd is stopped: the next boot, or \`team-resume\`, starts it on the current binary."
  assert_equal "${lines[-1]}" "Config captured: nothing."
  assert_equal "$(git -C "${home_origin:?}" rev-parse feat/T1-work)" "$head"
  # The builder's session and the assistant's went; the coordinator retires itself after posting.
  assert_contains "$output" "assistant: stopped $assistant"
  assert_equal "$(home_pc_sessions)" "coordinator busy"

  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_equal "$stderr" ""
  report=$(reported)
  assert_contains "$output" "lease: laptop holds the lease, epoch 2"
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .state, .stolen_from]')" '["laptop",2,"held",null]'

  # laptop's worktree is at home-pc's pushed head, with home-pc's scratch and the builder's note.
  assert_equal "$(git -C "${lt:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${lt:?}" branch --show-current)" "feat/T1-work"
  assert_equal "$(git -C "${lt:?}" status --porcelain)" ""
  assert_equal "$(cat "$lt/.scratch/task/spec.md")" "spec"
  assert_equal "$(cat "$lt/.scratch/task/handoff.md")" "next: finish b"

  # The ledger, as laptop has it: home-pc's stowed, then laptop's move of the worktree (the
  # sandbox's paths are not under /home/<name>, so the slot is laptop's own, not re-rooted).
  assert_equal "$(events_of stowed "$laptop/team")" \
    "{\"task\":\"T1\",\"event\":\"stowed\",\"machine\":\"home-pc\",\"worktrees\":[{\"project\":\"home\",\"branch\":\"feat/T1-work\",\"head\":\"$head\"}],\"roles\":[\"builder\"],\"sessions\":[\"builder\"],\"cause\":\"handoff\"}"
  assert_equal "$(events_of worktree-moved "$laptop/team")" \
    "{\"task\":\"T1\",\"event\":\"worktree-moved\",\"project\":\"home\",\"branch\":\"feat/T1-work\",\"from\":\"$wt\",\"worktree\":\"$lt\",\"machine\":\"laptop\"}"

  # laptop's heartbeat runs, and its coordinator was started with the resume skill and the report.
  on_machine laptop run -0 "$REPO_ROOT/bin/team-timers" status --json
  assert_equal "$(jq -c '[.installed, .enabled]' <<<"$output")" "[true,true]"
  assert_equal "$(laptop_launched | paste -sd ' ')" "coordinator assistant"
  assert_equal "$(laptop_launches | jq -r last | head -n 1)" \
    "You are the coordinator, resuming the team on laptop. Follow the \`resume\` skill with the report $report."
  assert_equal "$(laptop_launches | jq -r last | tail -n 1)" \
    "You are the assistant, resuming on laptop. Read assistant/handoff.md first, then follow your digest."
  assert_equal "$(jq -c '.tasks | map({task, here, roles: .stowed.roles, crashed, failures})' "$report")" \
    '[{"task":"T1","here":false,"roles":["builder"],"crashed":null,"failures":[]}]'
}

@test "handoff with a ticket worktree: home-pc stows T1 with ticket 02's builder in its own worktree; laptop re-makes it from its wip ref and --fill relaunches that builder" {
  # T1's plan builds two tickets at once; --fill gives ticket 02 its worktree and builder, which
  # commits there and is stowed with the task.
  mkdir -p "$wt/.scratch/task/tickets"
  printf '%s\n' two.txt three.txt >"$wt/.scratch/task/scope.txt"
  printf '# 02: two\n\nBlocked by: None\nTouches: two.txt\n\n- [ ] it works\n' >"$wt/.scratch/task/tickets/02-two.md"
  printf '# 03: three\n\nBlocked by: 02\nTouches: three.txt\n\n- [ ] it works\n' >"$wt/.scratch/task/tickets/03-three.md"
  run_bin -0 team-log T1 ruling on=plan level=minor 'what=Approve the plan' 'why=It is small' 'cost=A fix round'
  run_bin -0 team-log T1 plan-approved by=coordinator parallel=2
  run_bin -0 --separate-stderr team-next T1 --fill
  local twt=$HOME/slots/home/2 lt2=$laptop/home/slots/home/2 thead old
  assert_equal "$(head -n 1 <<<"$output")" "worktree $twt for ticket 02"
  assert_equal "$(tail -n 1 <<<"$output")" "launched T1-builder-02 $(session_id T1-builder-02)"
  old=$(session_id T1-builder-02)
  echo "two" >"$twt/two.txt"
  git -C "${twt:?}" add two.txt
  git -C "${twt:?}" commit -q -m "feat: two"
  thead=$(git -C "${twt:?}" rev-parse HEAD)

  run_bin -0 --separate-stderr team-handoff
  assert_contains "$output" "T1 home--02: feat/T1-work--02 is kept as wip/home/T1--02 at ${thead:0:7}, never pushed"
  assert_equal "$(home_pc_sessions)" "coordinator busy"
  assert_equal "$(git -C "${home_origin:?}" for-each-ref refs/heads/feat/T1-work--02)" ""

  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home--02: $lt2 on feat/T1-work--02 at ${thead:0:7}, moved from $twt, scratch restored from tasks/T1/scratch--02"
  assert_equal "$(git -C "${lt2:?}" rev-parse HEAD)" "$thead"

  # On laptop, --fill relaunches ticket 02's stowed builder in its re-made worktree, which still
  # fills phase 1's cap of 2 with 03 blocked on it, and launches nothing else.
  on_machine laptop run_bin -0 --separate-stderr team-next T1 --fill
  local stowed_at
  stowed_at=$(jq -r 'select(.event == "stowed") | .ts' "$laptop/team/ledger.jsonl" | tail -n 1)
  assert_equal "$output" "ticket 02's builder $old was stowed at $stowed_at: it resumes in $lt2
brief $laptop/team/tasks/T1/brief-resume-build-02.md
launched T1-builder-02 $(jq -r '.[] | select(.name == "T1-builder-02") | .id' "$laptop/home/sessions.json")
nothing to launch: 02 running in session $old; 03 blocked on 02"
  assert_equal "$(laptop_launches | jq -r '.[index("--name") + 1]' | tail -n 1)" "T1-builder-02"
  assert_equal "$(laptop_launches | jq -r last | tail -n 1)" "Read your brief at $laptop/team/tasks/T1/brief-resume-build-02.md"
  local brief=$laptop/team/tasks/T1/brief-resume-build-02.md
  grep -qF "resuming the task after the handoff from home-pc at $stowed_at." "$brief"
  grep -qF 'The uncommitted changes the stow found in the worktree: there were none.' "$brief"
  grep -qF 'Worktree: `~/slots/home/2`, branch `feat/T1-work--02`' "$brief"
  grep -qF 'You build in a ticket worktree of your own' "$brief"
  assert_equal "$(jq -c 'select(.event == "launch") | [.ticket, .machine, .brief]' "$laptop/team/ledger.jsonl" | tail -n 1)" \
    '["02","laptop","brief-resume-build-02"]'
  on_machine laptop run_bin -0 team-log --check
}

@test "shutdown: home-pc hands off to itself with --here, its stack stopped and every session gone; after the restart team-resume there takes the lease back at the same level" {
  # home gets a stack, committed on T1's branch, and T1's builder starts it; Daniel set level
  # minor by hand, which the shutdown keeps.
  mkdir -p "$wt/scripts"
  cp "$REPO_ROOT/tests/fixtures/stack/compose.sh" "$wt/scripts/compose.sh"
  cp "$REPO_ROOT/tests/fixtures/stack/docker-compose.yml" "$wt/docker-compose.yml"
  git -C "${wt:?}" add scripts docker-compose.yml
  git -C "${wt:?}" commit -q -m "feat: add the stack"
  printf '\n[home.stack]\ncompose = "scripts/compose.sh"\nseed = "scripts/seed.sh"\nlog_services = ["web"]\n' >>"$TEAM_HOME/projects.toml"
  docker_stub "$wt"
  capacity_room $((16 * 1024 * 1024 * 1024)) minor
  git -C "${TEAM_HOME:?}" add projects.toml level.jsonl
  git -C "${TEAM_HOME:?}" commit -q -m "chore: home's stack, and level minor"
  git -C "${TEAM_HOME:?}" push -q origin dev
  run_bin -0 team-stack up --worktree "$wt" --no-seed
  echo "next: finish the stack" >"$wt/.scratch/task/handoff.md"
  local head level
  head=$(git -C "${wt:?}" rev-parse HEAD)
  level=$(cat "$TEAM_HOME/level.jsonl")

  # The shutdown: the builder stopped, the stack stopped with its data kept, the lease released,
  # and the coordinator retired once it has posted the message.
  run_bin -0 --separate-stderr team-handoff --here
  assert_contains "$output" "sessions: T1: stopped and removed T1-builder ($builder)"
  assert_contains "$output" "stacks: T1 home: stackfix-1 is stopped, its data kept"
  [[ ${lines[-3]} == "Released at "*" from home-pc for a restart here. After the restart, run \`team-resume\` here." ]]
  assert_equal "${lines[-2]}" "teamd is stopped: the next boot, or \`team-resume\`, starts it on the current binary."
  TEAM_HANDOFF_RETIRE_SECONDS=0 run_bin -0 team-handoff --retire
  wait_for_condition 11 "the retired coordinator's session to be removed" coordinator_removed
  assert_equal "$(home_pc_sessions)" ""
  assert_equal "$(jq -r '[.[] | select(.Config.Labels["com.docker.compose.project"] == "stackfix-1") | .State.Running] | unique | .[]' \
    "$DOCKER_STATE/containers.json")" false
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .state]')" '["home-pc",1,"released"]'
  run -0 "$REPO_ROOT/bin/team-timers" status --json
  assert_equal "$(jq -c .enabled <<<"$output")" false
  assert_equal "$(git -C "${home_origin:?}" rev-parse feat/T1-work)" "$head"

  # After the restart: team-resume on home-pc takes the lease again (its epoch kept, as no other
  # machine held it), finds T1's worktree in place and starts the coordinator, the level still
  # Daniel's minor.
  run_bin -0 --separate-stderr team-resume
  assert_equal "$stderr" ""
  report=$(reported)
  # The shutdown stopped teamd, and the resume's first step starts it.
  assert_equal "${lines[0]}" "teamd: teamd started"
  assert_contains "$output" "lease: home-pc holds the lease, epoch 1"
  assert_contains "$output" "T1: stowed here on home-pc: a same-machine resume"
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .state, .stolen_from]')" '["home-pc",1,"held",null]'
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${wt:?}" status --porcelain)" ""
  assert_equal "$(cat "$wt/.scratch/task/handoff.md")" "next: finish the stack"
  assert_equal "$(jq -c '.tasks | map({task, here, roles: .stowed.roles, crashed, failures,
    worktrees: [.worktrees[] | {worktree, moved}]})' "$report")" \
    "[{\"task\":\"T1\",\"here\":true,\"roles\":[\"builder\"],\"crashed\":null,\"failures\":[],\"worktrees\":[{\"worktree\":\"$wt\",\"moved\":false}]}]"
  assert_equal "$(cat "$TEAM_HOME/level.jsonl")" "$level"
  run -0 "$REPO_ROOT/bin/team-timers" status --json
  assert_equal "$(jq -c '[.installed, .enabled]' <<<"$output")" "[true,true]"
  assert_equal "$(session_id coordinator | wc -l)" 1
  assert_equal "$(session_id assistant | wc -l)" 1
  # The stack waits, stopped with its data, for the builder the resume skill relaunches.
  assert_equal "$(jq -r '[.[] | select(.Config.Labels["com.docker.compose.project"] == "stackfix-1") | .State.Running] | unique | .[]' \
    "$DOCKER_STATE/containers.json")" false
}

@test "records rewrite: home-pc hands off, dev is rewritten and force-pushed, home-pc re-clones its team home and resumes T1 on the same machine" {
  # A bare repository copied into the records, on dev; the builder's stow, as above.
  mkdir -p "$TEAM_HOME/tasks/T1/old.git"
  echo "ref: refs/heads/main" >"$TEAM_HOME/tasks/T1/old.git/HEAD"
  echo "kept" >"$TEAM_HOME/tasks/T1/notes.md"
  git -C "${TEAM_HOME:?}" add tasks/T1
  git -C "${TEAM_HOME:?}" commit -q -m "chore: an old copy beside T1's notes"
  git -C "${TEAM_HOME:?}" push -q origin dev
  echo "half" >"$wt/b.txt"
  git -C "${wt:?}" add b.txt
  git -C "${wt:?}" commit -q -m "wip: b is half done"
  echo "next: finish b" >"$wt/.scratch/task/handoff.md"
  local head
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run_bin -0 team-handoff
  # The coordinator retires, as its handoff skill ends, so the same machine can start one again.
  TEAM_HANDOFF_RETIRE_SECONDS=0 run_bin -0 team-handoff --retire
  wait_for_condition 11 "the retired coordinator's session to be removed" coordinator_removed
  assert_equal "$(home_pc_sessions)" ""

  # The freeze holds: the lease is released and the team home is clean. Daniel's check of it, with
  # teamd stopped by the handoff (the test's own serve, which the fake systemd does not run, is
  # ended here), reads the last known lease. Daniel runs the rewrite, then the force push it
  # printed.
  teamd_test_stop
  run -75 --separate-stderr "$TEAM_CLI_FOR_TESTS" lease status
  assert_equal "${lines[0]}" "UNCONFIRMED: teamd does not answer; this is the last known lease"
  assert_contains "$output" "state: released"
  assert_equal "$(lease_json | jq -r .state)" released
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain)" ""
  local old new
  old=$(git -C "${team_origin:?}" rev-parse dev)
  run_bin -0 team-records-rewrite "$BATS_TEST_TMPDIR/rewrite"
  assert_contains "$output" "verify: failures: 0"
  new=$(git -C "${BATS_TEST_TMPDIR:?}/rewrite/rewrite.git" rev-parse dev)
  eval "$(grep -A1 '^The force push' <<<"$output" | tail -n1)" 2>/dev/null
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$new"

  # The re-clone, as sops/records-rewrite.md says: the old checkout moved aside, a clone of dev and
  # lease, and the files git ignores carried over.
  mv "$TEAM_HOME" "$TEAM_HOME.pre-rewrite"
  git clone -q --single-branch --branch dev "$team_origin" "$TEAM_HOME"
  git -C "${TEAM_HOME:?}" remote set-branches --add origin lease
  git -C "${TEAM_HOME:?}" fetch -q origin
  git -C "${TEAM_HOME:?}.pre-rewrite" ls-files -z --others --ignored --exclude-standard |
    rsync -a --from0 --files-from=- "$TEAM_HOME.pre-rewrite/" "$TEAM_HOME/"
  # Only the dropped path differs, and the handoff's capture's empty skills folder, which git never
  # holds.
  assert_equal "$(diff -rq --exclude=.git "$TEAM_HOME.pre-rewrite" "$TEAM_HOME")" \
    "Only in $TEAM_HOME.pre-rewrite/machine/claude: skills
Only in $TEAM_HOME.pre-rewrite/tasks/T1: old.git"
  [[ -z $(ls -A "$TEAM_HOME.pre-rewrite/machine/claude/skills") ]]

  # home-pc resumes as it handed off: the lease, the heartbeat, T1's worktree and the coordinator.
  run_bin -0 --separate-stderr team-resume
  assert_equal "$stderr" ""
  assert_contains "$output" "lease: home-pc holds the lease"
  assert_equal "$(lease_json | jq -c '[.holder, .state]')" '["home-pc","held"]'
  assert_equal "$(git -C "${wt:?}" rev-parse HEAD)" "$head"
  assert_equal "$(cat "$wt/.scratch/task/handoff.md")" "next: finish b"
  assert_equal "$(jq -c '.tasks | map({task, roles: .stowed.roles, failures})' "$(reported)")" \
    '[{"task":"T1","roles":["builder"],"failures":[]}]'
  # The team home is on the new history, with what the resume committed on top.
  git -C "${TEAM_HOME:?}" merge-base --is-ancestor "$new" HEAD
  run ! git -C "${TEAM_HOME:?}" merge-base --is-ancestor "$old" HEAD
  assert_equal "$(git -C "${TEAM_HOME:?}" config --get-all remote.origin.fetch)" "+refs/heads/dev:refs/remotes/origin/dev
+refs/heads/lease:refs/remotes/origin/lease"
}

@test "a worker that never answers STOW: the handoff stops it, then checkpoints; laptop resumes with its uncommitted work, and its first checkpoint keeps it" {
  # The builder pushed its commit, then edits a.txt and adds b.txt, and never stows.
  git -C "${wt:?}" push -q origin HEAD:refs/heads/feat/T1-work
  local head
  head=$(git -C "${wt:?}" rev-parse HEAD)
  echo "edited" >"$wt/a.txt"
  echo "b" >"$wt/b.txt"

  run_bin -0 team-handoff
  [[ $output == *"sessions: T1: stopped and removed T1-builder ($builder)"*"checkpoint: T1 home: pushed wip/home/T1 "* ]]
  assert_contains "$output" "stowed: T1 roles builder; home feat/T1-work at ${head:0:7} with uncommitted changes"
  assert_equal "$(home_pc_sessions)" "coordinator busy"

  on_machine laptop run_bin -0 --separate-stderr team-resume
  assert_equal "$stderr" ""
  report=$(reported)
  assert_contains "$output" "T1 home: applied wip/home/T1 "
  # laptop's worktree is the pushed branch with the builder's uncommitted work, as it left it.
  assert_equal "$(git -C "${lt:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${lt:?}" status --porcelain)" "$(printf '%s\n' " M a.txt" "?? b.txt")"
  assert_equal "$(cat "$lt/a.txt")" "edited"
  assert_equal "$(jq -c '.tasks[0] | {crashed, roles: .stowed.roles, applied: [.worktrees[].snapshot.applied]}' "$report")" \
    '{"crashed":null,"roles":["builder"],"applied":[true]}'

  # laptop's first checkpoint finds that very work in its worktree, so wip/home/T1 keeps it.
  local wip
  wip=$(git -C "${team_origin:?}" rev-parse wip/home/T1)
  on_machine laptop run_bin -0 team-checkpoint --force
  assert_contains "$output" "T1 home: wip/home/T1 is up to date (${wip:0:7})"
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1)" "$wip"
  assert_equal "$(git -C "${team_origin:?}" rev-parse "$wip^")" "$head"
  assert_equal "$(git -C "${team_origin:?}" show "$wip:a.txt")" "edited"
  assert_equal "$(git -C "${team_origin:?}" show "$wip:b.txt")" "b"
}

@test "stale lease: laptop takes it only once it is stale and with --steal; home-pc's next heartbeat fences it, and its hook blocks a reply and a push" {
  # A fresh lease is a conflict (75), to retry once the holder releases; a stale one is refused (1).
  on_machine laptop run_bin -75 --separate-stderr team lease take
  # The minutes are the run's own age, which a slow machine takes past 0.
  [[ $stderr =~ "the lease is held by home-pc (epoch 1), fresh: renewed "[0-9]+" minutes ago" ]]

  age_lease 61
  on_machine laptop unrenewed 61
  on_machine laptop run_bin -1 --separate-stderr team lease take
  assert_contains "$stderr" "the lease is held by home-pc (epoch 1), stale: renewed 61 minutes ago, seen unchanged here for 61 minutes"
  assert_equal "$(lease_json | jq -c '[.holder, .epoch]')" '["home-pc",1]'

  steal_lease laptop home-pc
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .state, .stolen_from]')" '["laptop",2,"held","home-pc"]'

  # home-pc's heartbeat fires: it fences home-pc, stops its coordinator and its builder, turns
  # itself off and posts nothing.
  : >"$STUB_CALLS/curl.log"
  run_bin -0 team-timers run
  assert_contains "$output" "lease: home-pc no longer holds the lease: laptop holds it (epoch 2); fenced home-pc: stopped coordinator ($coordinator), assistant ($assistant), T1-builder ($builder)"
  jq -e '.holder == "laptop" and .epoch == 2' "$state/fenced"
  assert_equal "$(home_pc_sessions)" "$(printf '%s\n' "coordinator stopped" "assistant stopped" "T1-builder stopped")"
  # The heartbeat is off, while teamd's unit stays installed and serving.
  run -0 "$REPO_ROOT/bin/team-timers" status --json
  assert_equal "$(jq -c '[.installed, .enabled]' <<<"$output")" "[true,false]"
  assert_equal "$(stub_calls curl)" ""
  assert_equal "$(lease_json | jq -c '[.holder, .epoch]')" '["laptop",2]'

  # Were the coordinator to reply on Discord, or the builder to push, home-pc's hook blocks it.
  fence_hook -2 mcp__plugin_discord_discord__reply '{"chat_id": "1563", "text": "on it"}'
  assert_contains "$stderr" "Blocked: home-pc is fenced since "
  fence_hook -2 Bash "$(jq -cn --arg c "git -C $wt push origin HEAD" '{command: $c}')"
  assert_contains "$stderr" "Blocked: home-pc is fenced since "
}

@test "crash: home-pc checkpoints, works on and dies; laptop steals and resumes from the checkpoint, and home-pc's doctor lists the rest to salvage" {
  git -C "${wt:?}" push -q origin HEAD:refs/heads/feat/T1-work
  local head
  head=$(git -C "${wt:?}" rev-parse HEAD)
  # The builder edits a.txt and adds b.txt; home-pc's heartbeat checkpoints them, with Daniel's
  # answer to the plan's ask.
  echo "edited" >"$wt/a.txt"
  echo "b" >"$wt/b.txt"
  run_bin -0 team-log T1 asked id=plan text="Approve the plan?"
  run_bin -0 team-log T1 answered id=plan answer=yes
  run_bin -0 team-timers run
  assert_contains "$output" "checkpoint: T1 home: pushed wip/home/T1 "
  # It works on (a commit and an edit no checkpoint saw, Daniel's approval, which is pushed at
  # once, and a park, which waits for the next checkpoint), then dies: no handoff, no heartbeat.
  echo "c" >"$wt/c.txt"
  git -C "${wt:?}" add c.txt
  git -C "${wt:?}" commit -q -m "feat: c"
  echo "later" >"$wt/a.txt"
  local approval=$(((($(date -u +%s) + 60 - 1420070400) * 1000) << 22))
  daniel_said "$approval"
  run_bin -0 team-log T1 plan-approved by=Daniel ask=plan message="$approval"
  run_bin -0 team-log T1 paused cause=worker reason="waiting on Daniel"
  on_machine laptop unrenewed 75

  resume_by_stealing
  assert_equal "$stderr" ""
  assert_equal "$(lease_json | jq -c '[.holder, .epoch, .stolen_from]')" '["laptop",2,"home-pc"]'
  assert_contains "$output" "T1: crashed on home-pc, with no handoff since its last launch; resuming from the checkpoint of "
  # The approval reached origin before home-pc died, so laptop's ledger has it after the first
  # one, the plan's; the park did not.
  assert_equal "$(jq -sc '[.[] | select(.task == "T1" and (.event == "plan-approved" or .event == "paused")) | [.event, .by]]' "$BATS_TEST_TMPDIR/machines/laptop/team/ledger.jsonl")" \
    '[["plan-approved","coordinator"],["plan-approved","Daniel"]]'
  # laptop's worktree is the pushed branch with the checkpoint's changes uncommitted, none later.
  assert_equal "$(git -C "${lt:?}" rev-parse HEAD)" "$head"
  assert_equal "$(git -C "${lt:?}" status --porcelain)" "$(printf '%s\n' " M a.txt" "?? b.txt")"
  assert_equal "$(cat "$lt/a.txt")" "edited"
  [[ ! -e $lt/c.txt ]]
  assert_equal "$(cat "$lt/.scratch/task/spec.md")" "spec"
  assert_equal "$(laptop_launched | paste -sd ' ')" "coordinator assistant"

  # home-pc comes back: its heartbeat fences it, and its doctor fails, listing what only home-pc
  # holds (the park in its ledger, the later commit and edit, but not the waiting list written
  # since its checkpoint, whose items laptop writes again from the ledger) with the commands that
  # push it to a salvage branch.
  run -0 "$REPO_ROOT/bin/team-timers" run
  [[ -e $state/fenced ]]
  run -1 --separate-stderr "$REPO_ROOT/bin/team-doctor" --json
  assert_equal "$(jq -c '.[] | select(.check | startswith("salvage")) | [.check, .verdict, .reason, .fix]' <<<"$output")" \
    "$(jq -cn --arg url "$team_origin" --arg home "$TEAM_HOME" '["salvage records", "FAIL",
      "\($home) has uncommitted records (ledger.jsonl: 1 new line)",
      "git -C \($home) add -A -- ledger.jsonl && git -C \($home) commit -m \"wip: salvage records from home-pc\", then git -C \($home) push \($url) HEAD:refs/heads/salvage/records/home-pc-1"],
      ["salvage T1 home", "FAIL",
      "~/slots/home/1 has 1 commit on no origin branch and uncommitted changes (changes to tracked files: a.txt; untracked files: b.txt)",
      "git -C ~/slots/home/1 add -A && git -C ~/slots/home/1 commit -m \"wip: salvage from home-pc\", then git -C ~/slots/home/1 push \($url) HEAD:refs/heads/salvage/home/T1-home-pc"]')"
  # Daniel runs them: the work is on the team home's origin only, the park on a salvage branch
  # beside its dev, and the lines pass.
  local fix check
  for check in "salvage records" "salvage T1 home"; do
    fix=$(jq -r --arg check "$check" '.[] | select(.check == $check) | .fix' <<<"$output")
    eval "${fix%%, then *}" >/dev/null 2>&1
    eval "${fix#*, then }" >/dev/null 2>&1
  done
  assert_equal "$(git -C "${team_origin:?}" show refs/heads/salvage/records/home-pc-1:ledger.jsonl | jq -sc '[.[] | select(.task == "T1" and .event == "paused") | .reason]')" \
    '["waiting on Daniel"]'
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | jq -sc '[.[] | select(.event == "paused")]')" '[]'
  assert_equal "$(git -C "${team_origin:?}" rev-parse refs/heads/salvage/home/T1-home-pc)" "$(git -C "${wt:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${team_origin:?}" show refs/heads/salvage/home/T1-home-pc:a.txt)" "later"
  assert_equal "$(git -C "${home_origin:?}" for-each-ref refs/heads/salvage/)" ""
  run -1 --separate-stderr "$REPO_ROOT/bin/team-doctor" --json
  assert_equal "$(jq -c '[.[] | select(.check | startswith("salvage")) | [.check, .verdict]]' <<<"$output")" \
    '[["salvage records","PASS"],["salvage","PASS"]]'
}

@test "crash after a post: the numbers home-pc's latest post showed stay reserved on laptop, which steals the lease before any checkpoint" {
  run_bin -0 team-timers run
  assert_contains "$output" "checkpoint: "
  # After that checkpoint, home-pc asks A and posts the list, where Daniel reads A as item 1;
  # A settles (an answer is pushed at once), and home-pc dies.
  mkdir -p "$state"
  jq -n '{channel: "1562486564871995482", guild: "1560000000000000000"}' >"$state/inbox.json"
  run_bin -0 team-log T1 asked id=a text="Approve A?"
  run_bin -0 team inbox --post
  run_bin -0 team inbox --json
  assert_equal "$(jq -c '[.posted.items[] | [.number, (.item | split("/")[2])]]' <<<"$output")" '[[1,"a"]]'
  run_bin -0 team-log T1 answered id=a answer=yes
  on_machine laptop unrenewed 75

  resume_by_stealing
  # laptop asks B: 1 is still the number Daniel saw on A, so B takes 2.
  on_machine laptop run_bin -0 team-log T1 asked id=b text="Approve B?"
  on_machine laptop run_bin -0 team inbox --json
  assert_equal "$(jq -c '[.items[] | [.number, (.item | split("/")[2])]]' <<<"$output")" '[[2,"b"]]'
}

@test "outage: home-pc's heartbeat holds the team offline, posting once and changing nothing on origin; when GitHub is back it renews, clears the hold and posts the window" {
  # The probe's 60-second wait returns at once, and every other wait runs its time, the
  # checkpoint's bound on a worktree among them; the uname stub keeps the sandbox's stubs ahead of
  # Homebrew's GNU sleep on macOS (as in tests/team-timers.bats).
  local real_sleep
  real_sleep=$(command -v sleep)
  stub_command sleep
  stub_script sleep <<<"[[ \$1 == 60 ]] || exec '$real_sleep' \"\$@\""
  stub_command uname
  stub_reply uname Linux
  # A renewal and a checkpoint are both due: the builder has uncommitted work.
  echo "edited" >"$wt/a.txt"
  age_lease 20
  local lease dev origin
  lease=$(lease_json)
  dev=$(git -C "${team_origin:?}" rev-parse dev)
  origin=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  : >"$STUB_CALLS/curl.log"

  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 team-timers run
  assert_contains "$output" "probe: GitHub unreachable since "
  assert_contains "$output" "the team is holding; #coordinator is told"
  local since
  since=$(jq -r .since "$state/offline")
  run_bin -75 team-timers run
  assert_contains "$output" "the team is still holding"
  assert_equal "$(posts)" "$(jq -n --arg t "GitHub unreachable since $(date -d "$since" +%H:%M) on home-pc; holding the team" '$t')"

  # The builder's push and gh are held by the hook, with the hold's instructions.
  fence_hook -2 Bash "$(jq -cn --arg c "git -C $wt push origin HEAD" '{command: $c}')"
  assert_contains "$stderr" "the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
  fence_hook -2 Bash '{"command": "gh pr view 6"}'
  assert_contains "$stderr" "the team is holding"
  fence_hook -0 Bash '{"command": "git -C . commit -m wip"}'

  # Nothing changed on origin: no checkpoint (no wip ref, no team-home commit), the same lease.
  run -1 git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$dev"
  assert_equal "$(lease_json)" "$lease"

  # GitHub is back: the next heartbeat renews at once, clears the flag and posts the window, then
  # checkpoints.
  git -C "${TEAM_HOME:?}" remote set-url origin "$origin"
  run_bin -0 team-timers run
  local back
  back=$(sed -nE 's/.* GitHub back at ([^ ]+) .*/\1/p' <<<"$output")
  [[ ! -e $state/offline ]]
  lease_json | jq -e '.holder == "home-pc" and .epoch == 1 and (.renewed_at | fromdateiso8601) > now - 120'
  assert_equal "$(posts | sed -n 2p)" \
    "$(jq -n --arg t "GitHub back at $(date -d "$back" +%H:%M) (unreachable from $(date -d "$since" +%H:%M)); resuming T1" '$t')"
  assert_equal "$(posts | wc -l)" 2
  git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1
}
