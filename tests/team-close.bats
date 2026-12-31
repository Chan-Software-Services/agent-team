#!/usr/bin/env bats
# team-close: ending a task only once every worktree has landed and no worker is busy, across a
# git-pool project (home) and a treehouse-pool project (conv, through the fake commands of
# helpers/treehouse). Tasks are opened with the real team-open; launches are hand-written.

load helpers/common
load helpers/treehouse
load helpers/docker
load helpers/inbox
load helpers/discord-threads

setup() {
  sandbox
  home=$(make_repo home)
  conv=$(make_repo conv)
  ignore_scratch "$home"
  ignore_scratch "$conv"
  home_slots=("$HOME/slots/home/1" "$HOME/slots/home/2")
  conv_slots=("$HOME/.treehouse/conv-abc123/1/conv" "$HOME/.treehouse/conv-abc123/2/conv")
  local slot
  for slot in "${conv_slots[@]}"; do git -C "${conv:?}" worktree add -q --detach "$slot" origin/main; done
  printf '%s\n' "${conv_slots[@]}" >"$BATS_TEST_TMPDIR/free"
  fake_pool_commands "$conv"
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
slots = [".treehouse/conv-abc123/1/conv", ".treehouse/conv-abc123/2/conv"]
TOML
  # The content scanner's values files for this registry, so a thread's name gets past the scan.
  scan_values_empty
  team_origin=$(make_team_home)
  # team-open's thread opens through the door on the stub Discord, as 1563000000000000001.
  discord_stub 1563000000000000001
  # The stub curl answers team-close's read of a thread the stub Discord opened as archived already,
  # so the close leaves it be; the rest go to the fake Discord.
  stub_script curl <<'SH'
if [[ ${*: -1} =~ ^https://discord\.com/api/v10/channels/(15630000000000000[0-9][0-9])$ && " $* " != *" -X "* ]]; then
  printf '{"id":"%s","type":11,"thread_metadata":{"archived":true}}\n' "${BASH_REMATCH[1]}"
  exit 0
fi
[[ ! -f $STUB_FIXTURES/inbox.sh ]] || source "$STUB_FIXTURES/inbox.sh"
echo '{"id":"1563000000000000001"}'
SH
  inbox_discord
  sessions
  # claude: agents --json answers the session list; stop and rm note what the archive and the
  # worktrees looked like at the time of the call, so the order of the steps can be checked.
  stub_script claude <<'SH'
case $1 in
  agents) cat "$BATS_TEST_TMPDIR/sessions.json" ;;
  stop | rm)
    echo "$1 $2 archive:$(find "$TEAM_HOME/tasks" -path '*/scratch*' -type f 2>/dev/null | wc -l) worktrees:$(git -C "${HOME:?}/projects/home" worktree list | wc -l)" \
      >>"$BATS_TEST_TMPDIR/order"
    ;;
  *) exit 64 ;;
esac
SH
}

# Commit and push a .gitignore with .scratch/ and .env in the primary checkout <path>.
ignore_scratch() {
  printf '.scratch/\n.env\n' >"$1/.gitignore"
  git -C "${1:?}" add .gitignore
  git -C "${1:?}" commit -q -m "chore: ignore scratch"
  git -C "${1:?}" push -q origin main
}

# session <short id> <name> <status> [<state>]: one background session as claude agents --json
# lists it.
session() {
  jq -cn --arg id "$1" --arg name "$2" --arg status "$3" --arg state "${4:-working}" \
    '{pid: 4242, cwd: "/w/1", kind: "background", startedAt: 1761098400000,
      sessionId: "\($id)-1111-4222-8333-444455556666", name: $name, status: $status, id: $id, state: $state}'
}

# sessions <session JSON>...: the live session list.
sessions() {
  jq -cs . <<<"$*" >"$BATS_TEST_TMPDIR/sessions.json"
}

# ledger_line [jq options...] <filter>: append the line jq builds, standing in for its writer.
ledger_line() {
  jq -cn "$@" >>"$TEAM_HOME/ledger.jsonl"
}

# ruling <task> <level> <what>: a ruling line, as team-log writes it, standing in for its writer.
ruling() {
  ledger_line --arg t "$1" --arg l "$2" --arg w "$3" \
    '{ts: "2026-10-22T02:11:00Z", task: $t, event: "ruling", on: "other", what: $w, why: "the plan says so",
      cost: "a day", level: $l}'
}

# launch <task> <role> <session> <worktree>
launch() {
  ledger_line --arg t "$1" --arg r "$2" --arg s "$3" --arg wt "$4" \
    '{ts: "2026-10-22T02:10:00Z", task: $t, event: "launch", role: $r, session: $s, worktree: $wt,
      toolkits: []}'
}

events() {
  jq -c --arg e "$1" 'select(.event == $e) | del(.ts, .v, .writer, .prev)' "$TEAM_HOME/ledger.jsonl"
}

# The claude calls other than reading the session list.
claude_actions() {
  stub_calls claude | jq -c 'select(.[0] != "agents")'
}

# Commit a file in <worktree> and push its branch to origin.
work_and_push() {
  echo "$2" >"$1/$2"
  git -C "${1:?}" add "$2"
  git -C "${1:?}" commit -q -m "feat: $2"
  git -C "${1:?}" push -q origin HEAD
}

# log_pr <url>: a pr event of T1 for the builder's head.
log_pr() {
  ledger_line --arg url "$1" --arg head "$(git -C "${wt:?}" rev-parse HEAD)" \
    '{ts: "2026-10-22T02:00:00Z", task: "T1", event: "pr", url: $url, head: $head}'
  remember_before
}

# log_merged <number> [<phases_left JSON>]: the merged event of that PR of owner/home.
log_merged() {
  ledger_line --argjson pr "$1" --arg head "$(git -C "${wt:?}" rev-parse HEAD)" --argjson left "${2:-[]}" \
    '{ts: "2026-10-22T02:05:00Z", task: "T1", event: "merged", pr: $pr, merge: ("a" * 40), head: $head,
      by: "team-merge", url: "https://github.com/owner/home/pull/\($pr)", phases_left: $left}'
  remember_before
}

# ticket <NN> [<phase>]: a ticket of T1 in its task directory.
ticket() {
  mkdir -p "${wt:?}/.scratch/task/tickets"
  printf '# %s: t\n\nBlocked by: None\nPhase: %s\n' "$1" "${2:-1}" >"$wt/.scratch/task/tickets/$1-t.md"
}

# ticket_done <NN>: NN done and on the task branch.
ticket_done() {
  ledger_line --arg n "$1" --arg head "$(git -C "${wt:?}" rev-parse HEAD)" \
    '{ts: "2026-10-22T02:03:00Z", task: "T1", event: "ticket-done", ticket: $n, head: $head}'
  remember_before
}

# delivered <NN>...: each ticket done and T1's PR merged, as the close of a finished task finds it.
delivered() {
  local n
  for n in "$@"; do ticket_done "$n"; done
  log_merged 1
}

# assert_refused <line>...: team-close T1 refused with each <line>, nothing changed.
assert_refused() {
  run_bin -1 team-close T1
  assert_contains "$output" "team-close: T1 cannot close, so nothing changed:"
  local line
  for line in "$@"; do assert_contains "$output" "  $line"; done
  assert_contains "$output" "(--drop <reason> closes the task anyway"
  assert_unchanged
}

# assert_drops [<word>]: --drop closes T1, with the reason in closed's note after <word> (dropped).
assert_drops() {
  run_bin -0 team-close T1 --drop "no longer wanted"
  assert_equal "$(events closed | jq -r .note)" "${1:-dropped}: no longer wanted"
}

pull=https://github.com/owner/home/pull

@test "a landed git-pool task stops its sessions, archives, removes them, returns the slot and closes" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  launch T1 planner 1a2b3c4d "$slot"
  launch T1 builder 4f2a9c1e "$slot"
  sessions "$(session 4f2a9c1e T1-builder idle blocked)"
  mkdir -p "$slot/.scratch/task/notes"
  echo "spec" >"$slot/.scratch/task/spec.md"
  echo "note" >"$slot/.scratch/task/notes/01.md"
  echo "SECRET=1" >"$slot/.env"
  work_and_push "$slot" feature.txt
  mkdir -p "$TEAM_HOME/tasks/T1/scratch"
  echo "stale" >"$TEAM_HOME/tasks/T1/scratch/old.md"

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c . <<<"$output")" "$(jq -cn --arg wt "$slot" '{task: "T1", stopped: ["4f2a9c1e"],
    removed: ["1a2b3c4d", "4f2a9c1e"], archive: ["tasks/T1/scratch"], returned: [$wt], kept: [],
    rulings: {listed: [], trivial: 0}}')"

  # Stopped before the archive (only the stale file there), removed after it, both before the
  # slot was returned; the mirror dropped the stale file.
  assert_equal "$(cat "$BATS_TEST_TMPDIR/order")" "stop 4f2a9c1e archive:1 worktrees:2
rm 1a2b3c4d archive:2 worktrees:2
rm 4f2a9c1e archive:2 worktrees:2"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -type f | sort)" "./notes/01.md
./spec.md"
  [[ ! -e $slot ]]
  assert_equal "$(git -C "${home:?}" worktree list | wc -l)" "1"
  git -C "${home:?}" show-ref -q --verify refs/heads/feat/T1-work

  assert_equal "$(events worktree-returned)" "$(jq -cn --arg wt "$slot" \
    '{task: "T1", event: "worktree-returned", project: "home", worktree: $wt, branch: "feat/T1-work"}')"
  assert_equal "$(events closed)" "$(jq -cn --arg wt "$slot" \
    '{task: "T1", event: "closed", archive: ["tasks/T1/scratch"], returned: [$wt], kept: [], conversations: [{door: "discord", id: "1563000000000000001"}]}')"
  check_passes_unchained
  run_bin -0 team-state T1
  assert_contains "$output" "closed"
}

@test "a close prints the task's rulings, listed and trivial, and names them on stderr before the object" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  launch T1 builder 4f2a9c1e "$slot"
  sessions "$(session 4f2a9c1e T1-builder idle blocked)"
  work_and_push "$slot" feature.txt
  ruling T1 minor "reuse the old table"
  ruling T1 trivial "name the file notes"
  ruling T1 major "drop the flag"
  ruling T1 trivial "keep the tab width"
  ruling T2 major "another task's ruling"

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .rulings <<<"$output")" "$(jq -cn '{listed: [
    "minor: reuse the old table; why: the plan says so; if wrong: a day",
    "major: drop the flag; why: the plan says so; if wrong: a day"], trivial: 2}')"
  assert_equal "$(grep -c '^team-close: name T1.s rulings in the outcome post: ' <<<"$stderr")" 1
  assert_contains "$stderr" "team-close: name T1's rulings in the outcome post: (1) minor: reuse the old table; why: the plan says so; if wrong: a day (2) major: drop the flag; why: the plan says so; if wrong: a day; and 2 trivial"
  [[ $stderr != *"another task's ruling"* ]]
}

@test "a close lists every ruling the task holds, with no cap" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} i
  work_and_push "$slot" feature.txt
  # One more than the merge line's and the digest's cap of 10.
  for i in 1 2 3 4 5 6 7 8 9 10 11; do ruling T1 minor "decision $i"; done

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq '.rulings.listed | length' <<<"$output")" 11
  assert_contains "$stderr" "(11) minor: decision 11; why: the plan says so; if wrong: a day"
  [[ $stderr != *" more"* ]]
}

@test "a close of a task with only trivial rulings prints no listed ruling and says none are listed" {
  run_bin -0 team-open home feature feat work "Do the work"
  work_and_push "${home_slots[0]}" feature.txt
  ruling T1 trivial "name the file notes"

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .rulings <<<"$output")" '{"listed":[],"trivial":1}'
  assert_contains "$stderr" "team-close: name T1's rulings in the outcome post: 1 trivial, none listed"
}

@test "a close of a task with no ruling prints the empty view and no rulings line" {
  run_bin -0 team-open home feature feat work "Do the work"
  work_and_push "${home_slots[0]}" feature.txt
  ruling T2 major "another task's ruling"

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .rulings <<<"$output")" '{"listed":[],"trivial":0}'
  [[ $stderr != *"rulings"* ]]
}

@test "a legacy task's close prints the empty rulings view and no rulings line" {
  cp "$BATS_TEST_DIRNAME/fixtures/ledger-T7-T10.jsonl" "$TEAM_HOME/ledger.jsonl"
  sessions "$(session 418e77bd T7-planner idle)"

  run_bin -0 --separate-stderr team-close T7
  assert_equal "$(jq -c .rulings <<<"$output")" '{"listed":[],"trivial":0}'
  [[ $stderr != *"rulings"* ]]
}

@test "the closed and worktree-returned lines are on origin when the close ends" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} tip
  work_and_push "$slot" feature.txt
  tip=$(git -C "${team_origin:?}" rev-parse dev)
  run_bin -0 --separate-stderr team-close T1
  [[ $stderr != *"not on origin"* ]]
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev^)" "$tip"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: ledger T1 worktree-returned closed"
  assert_equal "$(git -C "${team_origin:?}" diff-tree -r --no-commit-id --name-only dev)" "ledger.jsonl"
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | jq -r .event | tail -n 2)" "worktree-returned
closed"
}

@test "a close proposes each memory the task's worktree wrote, before the archive, as a proposal of its project" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  mkdir -p "$slot/.scratch/task"
  printf -- '---\nname: slot-memory\ndescription: a fact the builder learned\n---\n\nIt holds.\n' \
    >"$slot/.scratch/task/memory.md"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: proposed home-t1-memory-slot-memory"
  assert_equal "$(jq -c 'select(.event == "proposal-proposed") | {proposal, kind, project, summary, from}' "$TEAM_HOME/ledger.jsonl")" \
    '{"proposal":"home-t1-memory-slot-memory","kind":"fact","project":"home","summary":"a fact the builder learned","from":["T1"]}'
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/memory.md")" "$(printf -- '---\nname: slot-memory\ndescription: a fact the builder learned\n---\n\nIt holds.')"
  check_passes_unchained
}

@test "a close leaves out, naming it, a memory.md that is a link, printing nothing of what it points at" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  mkdir -p "$slot/.scratch/task"
  printf -- 'fixture-secret-line\n---\nname: outside\ndescription: not the task'"'"'s\n---\n\nx\n' \
    >"$BATS_TEST_TMPDIR/outside.md"
  ln -s "$BATS_TEST_TMPDIR/outside.md" "$slot/.scratch/task/memory.md"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: left out .scratch/task/memory.md of $slot: .scratch/task/memory.md is a link, so no memory of it is proposed"
  [[ $stderr != *fixture-secret-line* ]]
  assert_equal "$(jq -c 'select(.event == "proposal-proposed")' "$TEAM_HOME/ledger.jsonl")" ""
}

@test "a close archives no memory.md that is a link, so a later collect reads nothing of what it pointed at" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  mkdir -p "$slot/.scratch/task"
  printf -- 'fixture-secret-line\n---\nname: outside\ndescription: not the task'"'"'s\n---\n\nx\n' \
    >"$BATS_TEST_TMPDIR/outside.md"
  ln -s "$BATS_TEST_TMPDIR/outside.md" "$slot/.scratch/task/memory.md"
  work_and_push "$slot" feature.txt
  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: left out of tasks/T1/scratch: memory.md (link)"
  [[ ! -e $TEAM_HOME/tasks/T1/scratch/memory.md && ! -L $TEAM_HOME/tasks/T1/scratch/memory.md ]]

  run_bin -0 --separate-stderr team memory collect T1
  [[ $stderr$output != *fixture-secret-line* ]]
  assert_equal "$(jq -c 'select(.event == "proposal-proposed")' "$TEAM_HOME/ledger.jsonl")" ""
}

@test "a close proposes each queue item the task's worktree wrote, naming and passing over a malformed one and a link" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  mkdir -p "$slot/.scratch/task/queue-items"
  printf -- '---\nsummary: fix the retry hack in fetch\nproject: home\npriority: 3\nsize: S\n---\n# Fix the retry hack\n\nfetch.sh retries forever.\n' \
    >"$slot/.scratch/task/queue-items/retry-hack.md"
  printf -- '---\nsummary: no project here\npriority: 3\nsize: S\n---\n# Half an item\n' \
    >"$slot/.scratch/task/queue-items/half.md"
  printf -- '---\nsummary: too high\nproject: home\npriority: 9\nsize: S\n---\n# Nine\n' \
    >"$slot/.scratch/task/queue-items/nine.md"
  printf -- 'fixture-secret-line\n' >"$BATS_TEST_TMPDIR/outside.md"
  ln -s "$BATS_TEST_TMPDIR/outside.md" "$slot/.scratch/task/queue-items/linked.md"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: proposed home-t1-item-retry-hack"
  assert_contains "$stderr" "team-close: left out .scratch/task/queue-items/half.md of $slot: its front matter has no project"
  assert_contains "$stderr" "team-close: left out .scratch/task/queue-items/linked.md of $slot: .scratch/task/queue-items/linked.md is a link, so no queue item of it is proposed"
  assert_contains "$stderr" "team-close: left out .scratch/task/queue-items/nine.md of $slot: error: invalid value '9' for '--priority <N>': 9 is not in 1..=4"
  [[ $stderr != *fixture-secret-line* ]]
  assert_equal "$(jq -c 'select(.event == "proposal-proposed") | {proposal, kind, project, summary, priority, size, from}' "$TEAM_HOME/ledger.jsonl")" \
    '{"proposal":"home-t1-item-retry-hack","kind":"work","project":"home","summary":"fix the retry hack in fetch","priority":3,"size":"S","from":["T1"]}'
  assert_equal "$(cat "$TEAM_HOME/proposals/$(jq -r 'select(.event == "proposal-proposed") | .body' "$TEAM_HOME/ledger.jsonl").md")" "$(printf -- '# Fix the retry hack\n\nfetch.sh retries forever.')"
}

@test "a close passes over a queue-items folder that is a link, naming it" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  mkdir -p "$slot/.scratch/task" "$BATS_TEST_TMPDIR/items"
  printf -- '---\nsummary: s\nproject: home\npriority: 3\nsize: S\n---\n# T\n' >"$BATS_TEST_TMPDIR/items/x.md"
  ln -s "$BATS_TEST_TMPDIR/items" "$slot/.scratch/task/queue-items"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: left out .scratch/task/queue-items of $slot: .scratch/task/queue-items is a link, so no queue item of it is proposed"
  assert_equal "$(jq -c 'select(.event == "proposal-proposed")' "$TEAM_HOME/ledger.jsonl")" ""
}

@test "a close takes the task out of the inbox teamd writes to waiting.md, and writes no waiting.md itself" {
  run_bin -0 team-open home feature feat work "Do the work"
  ledger_line '{ts: "2026-10-22T02:11:00Z", task: "T1", event: "asked", id: "go", text: "Go on?"}'
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown | head -n 1)" "- **1** T1 go: Go on? <#1563000000000000001> - unblocks 1 (1 task)"
  run_bin -0 --separate-stderr team-close T1
  [[ $stderr != *"waiting.md"* ]]
  run_bin -0 team inbox
  assert_equal "$(waiting_items_shown)" "Nothing waits on you."

  # One that cannot be written leaves the close standing and unsaid.
  run_bin -0 team-open home feature feat more "Do more"
  waiting_unwritable
  run_bin -0 --separate-stderr team-close T2
  [[ $stderr != *"waiting.md"* ]]
  assert_equal "$(events closed | jq -r .task)" "T1
T2"
}

# A UI capture (team-ui) stays on the machine that took it and goes with its task, before the
# archive, so no archive or checkpoint carries it.
@test "the task's UI captures in tasks/T<n>/ui/ are removed before the archive" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  mkdir -p "$slot/.scratch/task" "$TEAM_HOME/tasks/T1/ui" "$TEAM_HOME/tasks/T2/ui"
  echo "spec" >"$slot/.scratch/task/spec.md"
  echo "png" >"$TEAM_HOME/tasks/T1/ui/page.png"
  echo "png" >"$TEAM_HOME/tasks/T2/ui/page.png"
  work_and_push "$slot" feature.txt
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $TEAM_HOME/tasks/T1/ui ]]
  assert_contains "$stderr" "team-close: removed tasks/T1/ui/, the task's UI captures"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1" && find . -type f | sort)" "./plan.md
./scratch/spec.md"
  # Another task's captures are its own.
  [[ -f $TEAM_HOME/tasks/T2/ui/page.png ]]
}

# The system prompts team-worker generated for the task's sessions, each with a copy of a
# project's instructions, stay on this machine and go with the task.
@test "the task's generated system prompts in the machine's state directory are removed, another task's kept" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} prompts=$HOME/.local/state/agent-team/prompts
  mkdir -p "$slot/.scratch/task" "$prompts/T1" "$prompts/T2"
  echo "spec" >"$slot/.scratch/task/spec.md"
  echo "You build." >"$prompts/T1/builder.home.md"
  echo "You plan." >"$prompts/T2/planner.home.md"
  work_and_push "$slot" feature.txt
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $prompts/T1 ]]
  assert_contains "$stderr" "team-close: removed ~/.local/state/agent-team/prompts/T1/, the system prompts team-worker generated for the task's sessions"
  [[ -f $prompts/T2/planner.home.md ]]
}

# The session tmp confine.py makes for the task's confined sessions, /tmp/agent-team-<uid>-T<n>,
# which the sandbox's TEAM_SYSTEM_ROOT holds here, goes with the task once its sessions are stopped,
# and so do the session directories confine-session wrote for them,
# ~/.config/agent-team/confine/T<n>.
@test "the task's session tmp and session directories are removed and named, another task's kept, and a missing one is no error" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} tmp=$TEAM_SYSTEM_ROOT/tmp outside=$BATS_TEST_TMPDIR/outside dirs=$HOME/.config/agent-team/confine
  mkdir -p "$slot/.scratch/task" "$tmp/agent-team-$EUID-T1/build/deep" "$tmp/agent-team-$EUID-T2" "$tmp/agent-team-$EUID-T10" "$outside"
  mkdir -p "$dirs/T1/builder.home" "$dirs/T1/reviewer.home" "$dirs/T10/builder.home"
  printf '#!/bin/sh\n' >"$dirs/T1/builder.home/bash"
  echo '{}' >"$dirs/T1/builder.home/session.json"
  chmod 500 "$dirs/T1/builder.home/bash"
  chmod 400 "$dirs/T1/builder.home/session.json"
  chmod 700 "$dirs/T1/builder.home"
  ln -s "$outside" "$dirs/T1/reviewer.home/link"
  echo "spec" >"$slot/.scratch/task/spec.md"
  : >"$tmp/agent-team-$EUID-T1/build/deep/file"
  : >"$outside/kept"
  ln -s "$outside" "$tmp/agent-team-$EUID-T1/build/link"
  work_and_push "$slot" feature.txt
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $tmp/agent-team-$EUID-T1 ]]
  assert_contains "$stderr" "team-close: removed $tmp/agent-team-$EUID-T1/, the session tmp of the task's confined sessions"
  [[ ! -e $dirs/T1 ]]
  assert_contains "$stderr" "team-close: removed $dirs/T1/, the session directories of the task's confined sessions"
  # Nothing a link inside it names, and no other task's.
  [[ -f $outside/kept && -d $tmp/agent-team-$EUID-T2 && -d $tmp/agent-team-$EUID-T10 && -d $dirs/T10/builder.home ]]

  run_bin -0 team-open home feature feat more "Do more work"
  work_and_push "${home_slots[0]}" more.txt
  run_bin -0 --separate-stderr team-close T2
  [[ ! -e $tmp/agent-team-$EUID-T2 ]]
  run_bin -0 team-open home feature feat last "Do the last work"
  work_and_push "${home_slots[0]}" last.txt
  run_bin -0 --separate-stderr team-close T3
  [[ $stderr != *"session tmp"* && $stderr != *"session directories"* ]]
}

@test "a link or a file where the task's session tmp or session directories would be is left as it is, and named" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} tmp=$TEAM_SYSTEM_ROOT/tmp outside=$BATS_TEST_TMPDIR/outside
  mkdir -p "$slot/.scratch/task" "$tmp" "$outside"
  echo "spec" >"$slot/.scratch/task/spec.md"
  : >"$outside/kept"
  ln -s "$outside" "$tmp/agent-team-$EUID-T1"
  mkdir -p "$HOME/.config/agent-team/confine"
  ln -s "$outside" "$HOME/.config/agent-team/confine/T1"
  work_and_push "$slot" feature.txt
  run_bin -0 --separate-stderr team-close T1
  [[ -L $tmp/agent-team-$EUID-T1 && -L $HOME/.config/agent-team/confine/T1 && -f $outside/kept ]]
  assert_contains "$stderr" "team-close: left $HOME/.config/agent-team/confine/T1, which is no directory of this user's, where the task's session directories would be"
  assert_contains "$stderr" "team-close: left $tmp/agent-team-$EUID-T1, which is no directory of this user's, where the task's session tmp would be"

  run_bin -0 team-open home feature feat more "Do more work"
  : >"$tmp/agent-team-$EUID-T2"
  work_and_push "${home_slots[0]}" more.txt
  run_bin -0 --separate-stderr team-close T2
  [[ -f $tmp/agent-team-$EUID-T2 ]]
  assert_contains "$stderr" "team-close: left $tmp/agent-team-$EUID-T2, which is no directory of this user's, where the task's session tmp would be"
}

@test "a session tmp under either name is removed, each only as a directory of this user's" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} tmp=$TEAM_SYSTEM_ROOT/tmp outside=$BATS_TEST_TMPDIR/outside
  mkdir -p "$slot/.scratch/task" "$tmp/agent-team-$EUID-T1" "$tmp/agent-team-T1/build" "$outside"
  echo "spec" >"$slot/.scratch/task/spec.md"
  : >"$tmp/agent-team-T1/build/file"
  work_and_push "$slot" feature.txt
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $tmp/agent-team-$EUID-T1 && ! -e $tmp/agent-team-T1 ]]
  assert_contains "$stderr" "team-close: removed $tmp/agent-team-$EUID-T1/, the session tmp of the task's confined sessions"
  assert_contains "$stderr" "team-close: removed $tmp/agent-team-T1/, the session tmp of the task's confined sessions"

  # Under the old name another set-up's task may hold the entry, so one that is not this user's
  # directory is neither removed nor named.
  : >"$outside/kept"
  ln -s "$outside" "$tmp/agent-team-T2"
  run_bin -0 team-open home feature feat more "Do more work"
  work_and_push "${home_slots[0]}" more.txt
  run_bin -0 --separate-stderr team-close T2
  [[ -L $tmp/agent-team-T2 && -f $outside/kept && $stderr != *"session tmp"* ]]
}

# Go writes its module cache read-only, and a task's run leaves one in the session tmp. Each test
# gives the user write again on what it made read-only before it asserts, so bats can remove it.
@test "a read-only tree in the task's session tmp, under either name, or session directories goes with it, and nothing a link in it names changes" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} tmp=$TEAM_SYSTEM_ROOT/tmp outside=$BATS_TEST_TMPDIR/outside dirs=$HOME/.config/agent-team/confine
  local before after name
  mkdir -p "$slot/.scratch/task" "$dirs/T1/builder.home/cache" "$outside/sub"
  echo "spec" >"$slot/.scratch/task/spec.md"
  for name in "agent-team-$EUID-T1" agent-team-T1; do
    mkdir -p "$tmp/$name/go/pkg/mod/cache"
    : >"$tmp/$name/go/pkg/mod/cache/go.mod"
    ln -s "$outside" "$tmp/$name/go/link"
  done
  : >"$dirs/T1/builder.home/cache/file"
  : >"$outside/sub/kept"
  ln -s "$outside" "$dirs/T1/builder.home/link"
  chmod -R a-w "$tmp/agent-team-$EUID-T1" "$tmp/agent-team-T1" "$dirs/T1" "$outside"
  before=$(stat -c '%a %n' "$outside" "$outside/sub" "$outside/sub/kept")
  work_and_push "$slot" feature.txt

  run_bin --separate-stderr team-close T1
  after=$(stat -c '%a %n' "$outside" "$outside/sub" "$outside/sub/kept")
  chmod -R u+w "$tmp" "$dirs" "$outside"
  assert_equal "$status" 0
  [[ ! -e $tmp/agent-team-$EUID-T1 && ! -e $tmp/agent-team-T1 && ! -e $dirs/T1 ]]
  assert_contains "$stderr" "team-close: removed $tmp/agent-team-$EUID-T1/, the session tmp of the task's confined sessions"
  assert_contains "$stderr" "team-close: removed $tmp/agent-team-T1/, the session tmp of the task's confined sessions"
  assert_contains "$stderr" "team-close: removed $dirs/T1/, the session directories of the task's confined sessions"
  [[ $stderr != *"Permission denied"* ]]
  # The directory outside, which a link in each tree names, has the modes and the file it had.
  assert_equal "$after" "$before"
}

# The planner's and the reviewer's tool caches, each session's in a folder of its own on disk,
# ~/.cache/agent-team/sessions/T<n>/<launch>, go with the session tmp. Go's module cache is
# read-only.
@test "the task's tool caches are removed and named, a read-only tree in them included, another task's kept, and a link in their place left" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} caches=$HOME/.cache/agent-team/sessions outside=$BATS_TEST_TMPDIR/outside
  mkdir -p "$slot/.scratch/task" "$caches/T1/planner.home/cargo/registry" "$caches/T1/reviewer.home/go-mod/dep" "$caches/T10/planner.home" "$outside"
  echo "spec" >"$slot/.scratch/task/spec.md"
  : >"$outside/kept"
  : >"$caches/T1/reviewer.home/go-mod/dep/go.mod"
  ln -s "$outside" "$caches/T1/planner.home/link"
  ln -s "$outside" "$caches/T2"
  chmod -R a-w "$caches/T1/reviewer.home/go-mod"
  work_and_push "$slot" feature.txt
  run_bin --separate-stderr team-close T1
  [[ ! -d $caches/T1 ]] || chmod -R u+w "$caches/T1"
  assert_equal "$status" 0
  [[ ! -e $caches/T1 && -d $caches/T10/planner.home && -f $outside/kept ]]
  assert_contains "$stderr" "team-close: removed $caches/T1/, the tool caches of the task's confined sessions"

  run_bin -0 team-open home feature feat more "Do more work"
  work_and_push "${home_slots[0]}" more.txt
  run_bin -0 --separate-stderr team-close T2
  [[ -L $caches/T2 && -f $outside/kept ]]
  assert_contains "$stderr" "team-close: left $caches/T2, which is no directory of this user's, where the task's tool caches would be"
}

@test "a session tmp or session directories the close cannot remove are one warning line each, with rm's last error, and the task still closes" {
  [[ $(id -u) != 0 ]] || skip "root removes from a read-only directory"
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} tmp=$TEAM_SYSTEM_ROOT/tmp dirs=$HOME/.config/agent-team/confine chmod
  local session_tmp=$TEAM_SYSTEM_ROOT/tmp/agent-team-$EUID-T1
  mkdir -p "$slot/.scratch/task" "$session_tmp/go/a" "$session_tmp/go/b" "$dirs/T1/builder.home"
  echo "spec" >"$slot/.scratch/task/spec.md"
  : >"$session_tmp/go/a/one"
  : >"$session_tmp/go/b/two"
  : >"$dirs/T1/builder.home/session.json"
  # The session tmp stays read-only, since the close's chmod of it fails, so rm fails on each file
  # in it; the session directories are in a directory that takes no removal, so rm fails once.
  chmod -R a-w "$session_tmp" "$dirs"
  chmod=$(command -v chmod)
  fails_on_call chmod "agent-team-$EUID-T1"
  work_and_push "$slot" feature.txt

  run_bin --separate-stderr team-close T1
  "$chmod" -R u+w "$tmp" "$dirs"
  assert_equal "$status" 0
  [[ -f $session_tmp/go/a/one && -f $session_tmp/go/b/two && -d $dirs/T1 ]]
  assert_equal "$(grep -c "agent-team-$EUID-T1" <<<"$stderr")" 1
  [[ $stderr == *"team-close: warning: could not remove all of $session_tmp/, the session tmp of the task's confined sessions: rm: cannot remove '$session_tmp/go/"*"': Permission denied"* ]]
  assert_equal "$(grep -c "$dirs/T1" <<<"$stderr")" 1
  assert_contains "$stderr" "team-close: warning: could not remove all of $dirs/T1/, the session directories of the task's confined sessions: rm: cannot remove '$dirs/T1': Permission denied"
  assert_equal "$(events closed | jq -r .task)" T1
}

# What team-thread wait saves from an interview goes the same way.
@test "an image team-thread wait saved goes with the task's captures, and into no archive" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]} saved
  mkdir -p "$slot/.scratch/task"
  echo "spec" >"$slot/.scratch/task/spec.md"
  work_and_push "$slot" feature.txt
  echo '{"ts":"2026-10-01T10:00:02Z","task":"T1","event":"interview-conversation","conversation":"5555"}' >>"$TEAM_HOME/ledger.jsonl"
  echo '{"allowFrom": ["757"], "groups": {}}' >"$HOME/.claude/channels/discord/access.json"
  export SKETCH=$BATS_TEST_TMPDIR/sketch.png
  printf '\x89PNG\r\n\x1a\nsketch' >"$SKETCH"
  stub_script curl <<'EOF'
url=${*: -1}
if [[ $url == https://cdn.discordapp.com/* ]]; then
  for ((i = 1; i < $#; i++)); do [[ ${!i} != -o ]] || { j=$((i + 1)); cp "$SKETCH" "${!j}"; }; done
elif [[ $url == *'/channels/5555/messages?'* ]]; then
  for ((i = 1; i < $#; i++)); do [[ ${!i} != -D ]] || { j=$((i + 1)); printf 'HTTP/2 200\r\n\r\n' >"${!j}"; }; done
  echo '[{"id":"1564000000000000001","content":"this","timestamp":"2026-10-29T11:00:00.000000+00:00","author":{"id":"757"},"attachments":[{"filename":"sketch.png","url":"https://cdn.discordapp.com/attachments/5555/1/sketch.png"}]}]'
else
  echo '{}'
fi
EOF
  run_bin -0 team-thread wait T1
  saved=$(jq -r '.attachments[0].saved' <<<"$output")
  assert_equal "$saved" "$TEAM_HOME/tasks/T1/ui/sketch.png"
  cmp "$SKETCH" "$saved"
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $TEAM_HOME/tasks/T1/ui ]]
  assert_contains "$stderr" "team-close: removed tasks/T1/ui/, the task's UI captures"
  assert_equal "$(find "$TEAM_HOME/tasks/T1" -name '*.png' | wc -l)" "0"
}

# Screenshots a project keeps outside the task directory go with the worktree that took them, and
# treehouse leaves what git ignores in a slot it takes back.
@test "a returned treehouse slot loses its .scratch/shots/, and another task's slot keeps its own" {
  run_bin -0 team-open conv feature feat move "Move it"
  run_bin -0 team-open conv feature feat other "Other work"
  local slot=${conv_slots[0]} other=${conv_slots[1]}
  mkdir -p "$slot/.scratch/shots/builder/after" "$other/.scratch/shots"
  echo png >"$slot/.scratch/shots/builder/after/page.png"
  echo png >"$other/.scratch/shots/page.png"
  echo keep >"$slot/.scratch/notes.md"
  work_and_push "$slot" move.txt
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $slot/.scratch/shots ]]
  assert_contains "$stderr" "team-close: removed .scratch/shots/ of $slot"
  # Only that folder: what else the project keeps in .scratch/ is not the team's to remove.
  [[ -f $slot/.scratch/notes.md ]]
  [[ -f $other/.scratch/shots/page.png ]]
  # And none of it reached the archive.
  assert_equal "$(find "$TEAM_HOME/tasks/T1" -name '*.png' | wc -l)" "0"
}

@test "a returned git worktree takes its .scratch/shots/ with it" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  mkdir -p "$slot/.scratch/shots"
  echo png >"$slot/.scratch/shots/page.png"
  work_and_push "$slot" feature.txt
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $slot ]]
  assert_contains "$stderr" "team-close: removed .scratch/shots/ of $slot"
}

# A Rust project's worktree builds into its own ignored target/, which git worktree remove takes
# with the worktree, so a returned git slot holds no build output (a treehouse slot would).
@test "a returned git worktree takes its ignored target/ build output with it" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  # The worktree's info/exclude ignores target/, as agent-team's .gitignore does.
  echo /target/ >>"$(git -C "${slot:?}" rev-parse --git-path info/exclude)"
  mkdir -p "$slot/target/debug/deps" "$slot/target/release"
  echo object >"$slot/target/debug/deps/libx.rlib"
  echo binary >"$slot/target/release/teamd"
  git -C "${slot:?}" check-ignore -q target/debug/deps/libx.rlib
  work_and_push "$slot" feature.txt
  run_bin -0 team-close T1
  [[ ! -e $slot/target ]]
  [[ ! -e $slot ]]
  assert_equal "$(git -C "${home:?}" worktree list | wc -l)" "1"
}

@test "a kept worktree keeps its .scratch/shots/, and the worktree returned beside it does not" {
  run_bin -0 team-open home feature feat work "Do the work"
  run_bin -0 team-open --task T1 --add conv feat move
  local kept=${home_slots[0]} returned=${conv_slots[0]}
  mkdir -p "$kept/.scratch/shots" "$returned/.scratch/shots"
  echo png >"$kept/.scratch/shots/page.png"
  echo png >"$returned/.scratch/shots/page.png"
  echo unpushed >"$kept/unpushed.txt"
  work_and_push "$returned" move.txt
  run_bin -0 --separate-stderr team-close T1 --keep-worktree
  [[ -f $kept/.scratch/shots/page.png ]]
  [[ $stderr != *"of $kept"* ]]
  [[ ! -e $returned/.scratch/shots ]]
  assert_equal "$(events closed | jq -c .kept)" "$(jq -cn --arg k "$kept" '[$k]')"
}

# A link in the slot may point anywhere, another slot's folders included: only the link is the
# slot's own, so a close never removes through it.
@test "a slot whose .scratch is a link leaves the folders it points at, and says so" {
  run_bin -0 team-open conv feature feat move "Move it"
  run_bin -0 team-open conv feature feat other "Other work"
  local slot=${conv_slots[0]} other=${conv_slots[1]}
  mkdir -p "$other/.scratch/shots"
  echo png >"$other/.scratch/shots/page.png"
  echo plan >"$other/.scratch/task/spec.md"
  rm -r "${slot:?}/.scratch"
  ln -s "$other/.scratch" "$slot/.scratch"
  echo .scratch >>"$(git -C "${slot:?}" rev-parse --git-path info/exclude)"
  work_and_push "$slot" move.txt
  run_bin -0 --separate-stderr team-close T1
  [[ -f $other/.scratch/shots/page.png ]]
  [[ -f $other/.scratch/task/spec.md ]]
  assert_contains "$stderr" "team-close: left .scratch/shots/ of $slot: .scratch is a link, to what may be another worktree's"
  assert_contains "$stderr" "team-close: left .scratch/task of $slot: .scratch is a link, to what may be another worktree's"
  [[ $stderr != *"removed .scratch/shots/"* ]]
  assert_equal "$(events closed | jq -c .returned)" "$(jq -cn --arg s "$slot" '[$s]')"
}

@test "a slot whose .scratch/shots is itself a link loses the link and keeps what it points at" {
  run_bin -0 team-open conv feature feat move "Move it"
  local slot=${conv_slots[0]} target=$BATS_TEST_TMPDIR/elsewhere
  mkdir -p "$target"
  echo png >"$target/page.png"
  ln -s "$target" "$slot/.scratch/shots"
  work_and_push "$slot" move.txt
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $slot/.scratch/shots && ! -L $slot/.scratch/shots ]]
  [[ -f $target/page.png ]]
  assert_contains "$stderr" "team-close: removed .scratch/shots/ of $slot"
}

# Each step a stopped close already took is one its rerun finds done.
@test "a close stopped by a failed return removes the rest on its rerun" {
  run_bin -0 team-open conv feature feat move "Move it"
  local slot=${conv_slots[0]} return_script=$conv/scripts/th-return.sh
  mkdir -p "$slot/.scratch/shots"
  echo png >"$slot/.scratch/shots/page.png"
  work_and_push "$slot" move.txt
  mv "$return_script" "$return_script.real"
  cat >"$return_script" <<'SH'
#!/usr/bin/env bash
echo "the pool is busy" >&2
exit 3
SH
  chmod +x "$return_script"
  run_bin -1 --separate-stderr team-close T1
  assert_contains "$stderr" "T1 is half closed"
  [[ ! -e $slot/.scratch/shots ]]
  assert_equal "$(events worktree-returned)$(events closed)" ""
  # A folder made since goes on the rerun, which then finishes.
  mkdir -p "$slot/.scratch/shots"
  echo png >"$slot/.scratch/shots/late.png"
  mv "$return_script.real" "$return_script"
  run_bin -0 --separate-stderr team-close T1
  [[ ! -e $slot/.scratch/shots ]]
  assert_equal "$(events closed | jq -c .returned)" "$(jq -cn --arg s "$slot" '[$s]')"
}

# The work has landed by now, so a folder that will not go must not stop the slot's return, and
# the doctor's captures line names it from then on.
@test "a .scratch/shots/ that cannot be removed is reported, and the close still finishes" {
  run_bin -0 team-open conv feature feat move "Move it"
  local slot=${conv_slots[0]}
  mkdir -p "$slot/.scratch/shots/locked"
  echo png >"$slot/.scratch/shots/locked/page.png"
  work_and_push "$slot" move.txt
  chmod a-w "$slot/.scratch/shots/locked"
  run_bin -0 --separate-stderr team-close T1
  chmod u+w "$slot/.scratch/shots/locked"
  assert_contains "$stderr" "team-close: cannot remove .scratch/shots/ of $slot ("
  assert_contains "$stderr" "); team-doctor's captures line names it until it is gone"
  [[ $stderr != *"removed .scratch/shots/"* ]]
  assert_equal "$(events closed | jq -c .returned)" "$(jq -cn --arg s "$slot" '[$s]')"
}

@test "the archive leaves out a UI capture, nested repositories, files over 1 MiB and names that may hold a secret, each named" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  local dir=$slot/.scratch/task
  echo "notes" >"$dir/notes.md"
  git init -q "$dir/clone"
  echo "tool" >"$dir/clone/tool.txt"
  head -c 2M /dev/zero >"$dir/big.bin"
  echo "SECRET=1" >"$dir/.env.local"
  # A frontend capture made in the task directory stays on this machine, whatever it holds.
  mkdir -p "$dir/ui/deep"
  echo "pick" >"$dir/ui/ui-pick.md"
  head -c 2M /dev/zero >"$dir/ui/deep/page.png"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$stderr" "team-close: left out of tasks/T1/scratch: ui (UI capture)
team-close: left out of tasks/T1/scratch: clone (nested repository)
team-close: left out of tasks/T1/scratch: big.bin (over 1 MiB)
team-close: left out of tasks/T1/scratch: .env.local (may hold a secret)"
  assert_equal "$(jq -c .archive <<<"$output")" '["tasks/T1/scratch"]'
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 | sort)" "./notes.md"
}

@test "the archive leaves out bare repositories, dependency trees, directories of over 200 files and links, each named" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  local dir=$slot/.scratch/task
  echo "notes" >"$dir/notes.md"
  git init -q --bare "$dir/scan.git"
  mkdir -p "$dir/node_modules/a" "$dir/trial/front-end" "$dir/py/__pycache__" "$dir/kept"
  touch "$dir/node_modules/a/1.js" "$dir/node_modules/a/2.js" "$dir/node_modules/3.js" "$dir/py/__pycache__/m.pyc"
  touch "$dir/trial/front-end/"{1..201}.ts "$dir/kept/"{1..200}.txt
  echo "trial notes" >"$dir/trial/notes.md"
  ln -s ../../front-end/node_modules "$dir/deps"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$stderr" "team-close: left out of tasks/T1/scratch: scan.git (nested repository)
team-close: left out of tasks/T1/scratch: node_modules (dependencies)
team-close: left out of tasks/T1/scratch: py/__pycache__ (dependencies)
team-close: left out of tasks/T1/scratch: trial/front-end (over 200 files)
team-close: left out of tasks/T1/scratch: deps (link)"
  # The innermost crowded directory is left out, so trial/ keeps what else it holds.
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 -not -path './kept/*' | sort)" "./kept
./notes.md
./py
./trial
./trial/notes.md"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/kept" -type f | wc -l)" "200"
}

@test "the archive leaves out videos, Playwright output and build output, each named, and keeps a research task's probes" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  local dir=$slot/.scratch/task
  mkdir -p "$dir/work/probes" "$dir/work/tmp/pytest-of-u" "$dir/sweep-out/login" "$dir/test-results/login" \
    "$dir/baseline/dist/assets"
  # The probes the report's tickets cite, beside the files a test's TMPDIR left in work/tmp/.
  echo "def test_half_state(): pass" >"$dir/work/probes/acct_test_import_halfstate.py"
  echo "# Report" >"$dir/report.md"
  touch "$dir/work/tmp/pytest-of-u/"{1..201}
  printf '\x1a\x45\xdf\xa3webm' >"$dir/sweep-out/login/video.webm"
  echo "zip" >"$dir/test-results/login/trace.zip"
  echo "var a=1" >"$dir/baseline/dist/assets/index-Bgg7i7NB.js"
  echo "font" >"$dir/baseline/dist/assets/Inter.ttf"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$stderr" "team-close: left out of tasks/T1/scratch: work/tmp/pytest-of-u (over 200 files)
team-close: left out of tasks/T1/scratch: sweep-out/login/video.webm (video)
team-close: left out of tasks/T1/scratch: test-results (Playwright output)
team-close: left out of tasks/T1/scratch: baseline/dist (build output)"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -type f | sort)" "./report.md
./work/probes/acct_test_import_halfstate.py"
}

@test "the archive leaves out every image anywhere in the task directory, named, and keeps the text beside it" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  local dir=$slot/.scratch/task
  mkdir -p "$dir/ui-check/builder-abc1234"
  echo "findings" >"$dir/ui-check/builder-abc1234/findings.md"
  echo "png" >"$dir/ui-check/builder-abc1234/result-1920x1080.png"
  # A large screenshot is an image first, and the extension is matched in any case.
  head -c 2M /dev/zero >"$dir/ui-check/builder-abc1234/result-1920x1080-2.PNG"
  echo "jpeg" >"$dir/photo.Jpeg"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$stderr" "team-close: left out of tasks/T1/scratch: photo.Jpeg (image)
team-close: left out of tasks/T1/scratch: ui-check/builder-abc1234/result-1920x1080-2.PNG (image)
team-close: left out of tasks/T1/scratch: ui-check/builder-abc1234/result-1920x1080.png (image)"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 | sort)" "./ui-check
./ui-check/builder-abc1234
./ui-check/builder-abc1234/findings.md"
}

@test "the archive leaves out a ui-check run's Lighthouse reports and keeps the run's text" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  local run=$slot/.scratch/task/ui-check/builder-abc1234
  mkdir -p "$run/lighthouse/result" "$run/lighthouse/menu-open"
  echo "findings" >"$run/findings.md"
  echo "{}" >"$run/lighthouse/result/report.json"
  echo "<html>" >"$run/lighthouse/result/report.html"
  echo "{}" >"$run/lighthouse/menu-open/report.json"
  # Only a run's own lighthouse/ is a report directory.
  mkdir -p "$slot/.scratch/task/notes/lighthouse"
  echo "notes" >"$slot/.scratch/task/notes/lighthouse/scores.md"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$stderr" "team-close: left out of tasks/T1/scratch: ui-check/builder-abc1234/lighthouse (Lighthouse reports)"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 | sort)" "./notes
./notes/lighthouse
./notes/lighthouse/scores.md
./ui-check
./ui-check/builder-abc1234
./ui-check/builder-abc1234/findings.md"
}

# rehome_ledger <home>: the ledger as another machine with home <home> wrote it, its recorded
# worktree paths under that home instead of this HOME.
rehome_ledger() {
  jq -c --arg home "$HOME" --arg other "$1" \
    'if (.worktree // "" | startswith("\($home)/")) then .worktree |= $other + .[($home | length):] else . end' \
    "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/ledger"
  cp "$BATS_TEST_TMPDIR/ledger" "$TEAM_HOME/ledger.jsonl"
}

@test "a task whose worktree was recorded under another home closes this machine's slot" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  # The task was opened on another machine, whose home is /home/someone.
  rehome_ledger /home/someone
  assert_equal "$(events opened | jq -r .worktree)" "/home/someone/slots/home/1"
  launch T1 builder 4f2a9c1e /Users/someone/slots/home/1
  sessions "$(session 4f2a9c1e T1-builder idle)"
  echo "spec" >"$slot/.scratch/task/spec.md"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .returned <<<"$output")" "$(jq -cn --arg wt "$slot" '[$wt]')"
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "spec"
  [[ ! -e $slot ]]
  assert_equal "$(events worktree-returned | jq -r .worktree)" "$slot"
  assert_equal "$(events opened | jq -r .worktree)" "/home/someone/slots/home/1"
  check_passes_unchained
}

@test "a task whose worktree moved on another machine's resume closes the slot it moved to" {
  run_bin -0 team-open home feature feat work "Do the work"
  rehome_ledger /home/someone
  local slot=${home_slots[1]}
  # This machine's resume found the recorded slot taken and moved the task to the next one.
  git -C "${home:?}" worktree move "${home_slots[0]}" "$slot"
  ledger_line --arg wt "$slot" '{ts: "2026-10-22T02:00:00Z", task: "T1", event: "worktree-moved", project: "home",
    branch: "feat/T1-work", from: "/home/someone/slots/home/1", worktree: $wt, machine: "laptop"}'
  echo "spec" >"$slot/.scratch/task/spec.md"
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .returned <<<"$output")" "$(jq -cn --arg wt "$slot" '[$wt]')"
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "spec"
  [[ ! -e $slot ]]
  assert_equal "$(events worktree-returned | jq -r .worktree)" "$slot"
  check_passes_unchained
  stub_reply claude "[]"
  run_bin -0 team-state T1 --json
  assert_equal "$(jq -c .worktrees <<<"$output")" "$(jq -cn --arg wt "$slot" \
    '[{project: "home", branch: "feat/T1-work", worktree: $wt, ticket: null, returned: true}]')"
}

# open_home_task: T1 open in the first home slot with a builder launched and live, its task
# directory holding a spec; remembers the ledger so assert_unchanged can compare.
open_home_task() {
  run_bin -0 team-open home feature feat work "Do the work"
  wt=${home_slots[0]}
  launch T1 builder 4f2a9c1e "$wt"
  sessions "$(session 4f2a9c1e T1-builder idle blocked)"
  echo "spec" >"$wt/.scratch/task/spec.md"
  remember_before
}

open_small_home_task() {
  run_bin -0 team-open home small fix work "Do the work"
  wt=${home_slots[0]}
}

# The home project's registered worktrees.
home_worktrees() {
  git -C "${home:?}" worktree list --porcelain | grep '^worktree '
}

# Remember the ledger and the home worktrees for assert_unchanged.
remember_before() {
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  home_worktrees >"$BATS_TEST_TMPDIR/worktrees.before"
}

# Nothing changed: no session stopped or removed, nothing archived, no ledger line, the slot kept.
assert_unchanged() {
  assert_equal "$(claude_actions)" ""
  [[ ! -e $TEAM_HOME/tasks/T1/scratch ]]
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  [[ -f $wt/.scratch/task/spec.md ]]
  assert_equal "$(home_worktrees)" "$(cat "$BATS_TEST_TMPDIR/worktrees.before")"
}

@test "unpushed commits refuse the close and change nothing" {
  open_home_task
  work_and_push "$wt" pushed.txt
  echo one >"$wt/a.txt"
  git -C "${wt:?}" add a.txt
  git -C "${wt:?}" commit -q -m "feat: a"
  echo two >"$wt/b.txt"
  git -C "${wt:?}" add b.txt
  git -C "${wt:?}" commit -q -m "feat: b"
  stub_reply gh '[]'

  run_bin -1 team-close T1
  assert_contains "$output" "team-close: T1 cannot close, so nothing changed:"
  assert_contains "$output" "$wt (home, feat/T1-work) has not landed: head $(git -C "${wt:?}" rev-parse --short=7 HEAD) is on no branch of origin (2 commits not pushed) and is not the head of a merged PR"
  # The task is closed after it, so the sweep takes a kept worktree's stack: the hint says so.
  assert_contains "$output" "  (--keep-worktree closes the task and keeps unlanded worktrees as they are, but the next team-stack sweep removes their team stacks with their data)"
  assert_equal "$(stub_calls gh)" '["pr","list","--repo","owner/home","--head","feat/T1-work","--state","merged","--json","number,headRefOid"]'
  assert_unchanged

  run_bin -1 team-close T1 --drop "not wanted"
  assert_contains "$output" "has not landed"
  assert_unchanged
}

@test "a head held only by a snapshot or salvage branch on origin has not landed" {
  open_home_task
  work_and_push "$wt" pushed.txt
  echo one >"$wt/a.txt"
  git -C "${wt:?}" add a.txt
  git -C "${wt:?}" commit -q -m "feat: a"
  # A project whose origin is the team home's (agent-team until the split) fetches the team's
  # snapshots and salvages with its branches; none of them is where the work landed.
  git -C "${wt:?}" push -q origin HEAD:refs/heads/wip/agent-team/T1 HEAD:refs/heads/wip/T1 \
    HEAD:refs/heads/salvage/agent-team/T1-laptop
  stub_reply gh '[]'

  run_bin -1 team-close T1
  assert_contains "$output" "$wt (home, feat/T1-work) has not landed: head $(git -C "${wt:?}" rev-parse --short=7 HEAD) is on no branch of origin (1 commit not pushed) and is not the head of a merged PR"
  assert_equal "$(git -C "${wt:?}" for-each-ref --contains HEAD --format='%(refname)' refs/remotes/origin | paste -sd ,)" \
    "refs/remotes/origin/salvage/agent-team/T1-laptop,refs/remotes/origin/wip/T1,refs/remotes/origin/wip/agent-team/T1"
  assert_unchanged
}

@test "an uncommitted change refuses the close and changes nothing" {
  open_home_task
  echo changed >>"$wt/README.md"

  run_bin -1 team-close T1
  assert_contains "$output" "$wt (home, feat/T1-work) has not landed: changes to tracked files: README.md"
  assert_equal "$(stub_calls gh)" ""
  assert_unchanged
}

@test "an untracked file refuses the close, while ignored files are fine" {
  open_home_task
  mkdir -p "$wt/src"
  echo new >"$wt/src/new.txt"
  echo "SECRET=1" >"$wt/.env"

  run_bin -1 team-close T1
  assert_contains "$output" "$wt (home, feat/T1-work) has not landed: untracked files: src/new.txt"
  [[ $output != *".env"* ]]
  [[ $output != *".scratch"* ]]
  assert_unchanged
}

# The reason a worktree <wt> whose .git file redirect_worktree_git rewrote is refused, without the
# leading path: its .git file names the second repository's, not the git directory <dir> its
# original .git file, kept in $BATS_TEST_TMPDIR/dotgit, named: redirected_reason <wt>
redirected_reason() {
  local dir
  dir=$(sed 's/^gitdir: //' "$BATS_TEST_TMPDIR/dotgit")
  echo "its .git file names $BATS_TEST_TMPDIR/redirect/.git, not its git directory $dir; restore it by hand once you know why it changed: move it aside and write the one line \"gitdir: $dir\" to $1/.git"
}

# Keep <wt>'s .git file, rewrite it with redirect_worktree_git, and prove the fixture live: a plain
# git call in <wt> makes the marker, which is then removed: redirect_live <wt>
redirect_live() {
  cp "$1/.git" "$BATS_TEST_TMPDIR/dotgit"
  redirect_worktree_git "$1"
  git -C "${1:?}" status >/dev/null 2>&1 || true
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"
}

@test "a worktree whose .git file names another git directory has not landed, and closes once the file is restored" {
  open_home_task
  work_and_push "$wt" pushed.txt
  redirect_live "$wt"

  run_bin -1 team-close T1
  assert_contains "$output" "team-close: T1 cannot close, so nothing changed:"
  assert_contains "$output" "$wt (home, feat/T1-work) has not landed: $(redirected_reason "$wt")"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_unchanged

  cp "$BATS_TEST_TMPDIR/dotgit" "$wt/.git"
  run_bin -0 team-close T1
  [[ ! -e $wt ]]
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "spec"
  assert_equal "$(events closed | jq -c .returned)" "$(jq -cn --arg wt "$wt" '[$wt]')"
}

@test "a treehouse slot whose .git file names another git directory is refused before the project's return command" {
  run_bin -0 team-open conv feature feat move "Move it"
  local slot=${conv_slots[0]}
  work_and_push "$slot" move.txt
  redirect_live "$slot"
  cp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"

  run_bin -1 team-close T1
  assert_contains "$output" "$slot (conv, feat/T1-move) has not landed: $(redirected_reason "$slot")"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(stub_calls th-return.sh)" ""
  [[ ! -e $TEAM_HOME/tasks/T1/scratch ]]
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
}

@test "a research worktree with no commits of its own has landed at origin's base" {
  run_bin -0 team-open home research research look-around "Look around"
  local slot=${home_slots[0]}
  echo "report" >"$slot/.scratch/task/report.md"
  advance_origin home "moved on"

  run_bin -0 team-close T1
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/report.md")" "report"
  [[ ! -e $slot ]]
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(events closed | jq -c '[.returned, .kept]')" "$(jq -cn --arg wt "$slot" '[[$wt], []]')"
}

@test "a memory-review task with a report and no PR closes, as a retro does" {
  run_bin -0 team-open home memory-review research memory-review-2026-12-24 "Memory review 2026-12-24"
  local slot=${home_slots[0]}
  echo "report" >"$slot/.scratch/task/report.md"

  run_bin -0 team-close T1
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/report.md")" "report"
  [[ ! -e $slot ]]
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(events pr)" ""
  assert_equal "$(events closed | jq -c '[.returned, .kept]')" "$(jq -cn --arg wt "$slot" '[[$wt], []]')"
  check_passes_unchained
}

@test "a queue-audit task with a report and no PR closes, as a retro does" {
  run_bin -0 team-open home queue-audit research queue-audit-2026-12-26 "Queue audit 2026-12-26"
  local slot=${home_slots[0]}
  echo "report" >"$slot/.scratch/task/report.md"

  run_bin -0 team-close T1
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/report.md")" "report"
  [[ ! -e $slot ]]
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(events pr)" ""
  assert_equal "$(events closed | jq -c '[.returned, .kept]')" "$(jq -cn --arg wt "$slot" '[[$wt], []]')"
  check_passes_unchained
}

@test "a notes-look task with a report and no PR closes, as a retro does" {
  run_bin -0 team-open home notes-look research notes-look-2026-12-26 "Notes look 2026-12-26"
  local slot=${home_slots[0]}
  echo "report" >"$slot/.scratch/task/report.md"

  run_bin -0 team-close T1
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/report.md")" "report"
  [[ ! -e $slot ]]
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(events pr)" ""
  assert_equal "$(events closed | jq -c '[.returned, .kept]')" "$(jq -cn --arg wt "$slot" '[[$wt], []]')"
  check_passes_unchained
}

# Push a commit to <project>'s origin main from a second clone.
advance_origin() {
  local other=$BATS_TEST_TMPDIR/other-$1
  [[ -d $other ]] || git clone -q "$BATS_TEST_TMPDIR/origin/$1.git" "$other" 2>/dev/null
  git -C "${other:?}" pull -q
  git -C "${other:?}" commit -q --allow-empty -m "feat: $2"
  git -C "${other:?}" push -q origin main
}

# Squash-merge <worktree>'s pushed branch <branch> into origin main and delete the branch on
# origin, so the worktree's head is on no branch of origin.
squash_merge() {
  local other=$BATS_TEST_TMPDIR/other-home
  [[ -d $other ]] || git clone -q "$BATS_TEST_TMPDIR/origin/home.git" "$other" 2>/dev/null
  git -C "${other:?}" fetch -q origin
  git -C "${other:?}" merge -q --squash "origin/$2" >/dev/null
  git -C "${other:?}" commit -q -m "feat: the work (#7)"
  git -C "${other:?}" push -q origin main ":$2"
}

@test "the landed check fetches origin first, so a head pushed from elsewhere counts" {
  open_home_task
  echo one >"$wt/a.txt"
  git -C "${wt:?}" add a.txt
  git -C "${wt:?}" commit -q -m "feat: a"
  # Pushed, but this checkout's remote-tracking ref is gone, as on a machine that never fetched it.
  git -C "${wt:?}" push -q origin HEAD
  git -C "${wt:?}" update-ref -d refs/remotes/origin/feat/T1-work
  [[ -z $(git -C "${wt:?}" branch -r --contains HEAD) ]]

  run_bin -0 team-close T1
  [[ ! -e $wt ]]
  assert_equal "$(stub_calls gh)" ""
}

@test "a branch deleted on origin without a merge has not landed, though this checkout still has its ref" {
  open_home_task
  work_and_push "$wt" feature.txt
  git -C "${BATS_TEST_TMPDIR:?}/origin/home.git" branch -q -D feat/T1-work
  git -C "${wt:?}" rev-parse -q --verify refs/remotes/origin/feat/T1-work
  stub_reply gh '[]'

  run_bin -1 team-close T1
  assert_contains "$output" "is on no branch of origin (1 commit not pushed) and is not the head of a merged PR"
  assert_unchanged
}

@test "a squash-merged head on no branch of origin has landed as a merged PR's head" {
  open_home_task
  work_and_push "$wt" feature.txt
  squash_merge "$wt" feat/T1-work
  [[ -z $(git -C "${BATS_TEST_TMPDIR:?}/origin/home.git" branch --contains "$(git -C "${wt:?}" rev-parse HEAD)") ]]
  stub_reply gh "$(jq -cn --arg head "$(git -C "${wt:?}" rev-parse HEAD)" '[{number: 7, headRefOid: $head}]')"

  run_bin -0 team-close T1
  [[ ! -e $wt ]]
  assert_equal "$(events closed | jq -c .returned)" "$(jq -cn --arg wt "$wt" '[$wt]')"
  assert_equal "$(stub_calls gh | jq -c '.[:5]' | sort -u)" '["pr","list","--repo","owner/home","--head"]'
}

@test "a registry naming a moved repo's old owner asks GitHub for the merged PR under the new one" {
  open_home_task
  work_and_push "$wt" feature.txt
  squash_merge "$wt" feat/T1-work
  sed -i 's#^repo = "owner/home"#repo = "chanjdaniel/agent-team"#' "$TEAM_HOME/projects.toml"
  stub_reply gh "$(jq -cn --arg head "$(git -C "${wt:?}" rev-parse HEAD)" '[{number: 7, headRefOid: $head}]')"

  run_bin -0 team-close T1
  [[ ! -e $wt ]]
  assert_equal "$(stub_calls gh | jq -c '.[:5]' | sort -u)" '["pr","list","--repo","Chan-Software-Services/agent-team","--head"]'
}

@test "a squash-merged branch whose merged PR had another head has not landed" {
  open_home_task
  work_and_push "$wt" feature.txt
  squash_merge "$wt" feat/T1-work
  stub_reply gh '[{"number": 7, "headRefOid": "0123456789abcdef0123456789abcdef01234567"}]'

  run_bin -1 team-close T1
  assert_contains "$output" "is on no branch of origin (1 commit not pushed) and is not the head of a merged PR"
  assert_unchanged
}

@test "GitHub down while a head is on no branch of origin refuses the close" {
  open_home_task
  work_and_push "$wt" feature.txt
  squash_merge "$wt" feat/T1-work
  stub_script gh <<'SH'
echo "error connecting to api.github.com" >&2
exit 1
SH

  run_bin -1 team-close T1
  assert_contains "$output" "GitHub cannot tell whether a PR merged it (gh pr list: error connecting to api.github.com)"
  assert_unchanged
}
@test "a pushed branch whose PR is still open refuses the close and changes nothing; --drop closes it" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  stub_reply gh '{"state": "OPEN"}'

  assert_refused "PR $pull/7 is not merged (open)"
  [[ $output != *"phase "* ]]
  assert_drops
}

@test "a PR closed unmerged refuses the close; --drop closes it" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  stub_reply gh '{"state": "CLOSED"}'

  assert_refused "PR $pull/7 is not merged (closed)"
  assert_drops
}

@test "a closed PR a later merged PR of its repository replaced does not hold the close" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  log_pr $pull/8
  log_merged 8
  stub_reply gh '{"state": "CLOSED"}'

  run_bin -0 team-close T1
  assert_equal "$(stub_calls gh | jq -r '.[2]')" "$pull/7"
  assert_equal "$(events closed | jq -r .note)" "null"
}

@test "a closed PR first logged after the merged one refuses the close" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  log_merged 7
  log_pr $pull/8
  stub_reply gh '{"state": "CLOSED"}'

  assert_refused "PR $pull/8 is not merged (closed)"
}

@test "a merged PR of one repository does not excuse a closed PR of another" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr https://github.com/owner/conv/pull/3
  log_pr $pull/7
  log_merged 7
  stub_reply gh '{"state": "CLOSED"}'

  assert_refused "PR https://github.com/owner/conv/pull/3 is not merged (closed)"
}

@test "a PR the ledger shows as merged is closed on without asking GitHub" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  log_merged 7

  run_bin -0 team-close T1
  assert_equal "$(stub_calls gh)" ""
}

@test "a PR GitHub says is merged, with no merged line, does not hold the close" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  stub_reply gh '{"state": "MERGED"}'

  run_bin -0 team-close T1
  [[ -n $(events closed) ]]
}

@test "a PR GitHub cannot be asked about refuses the close, saying why; --drop closes it" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  stub_script gh <<'SH'
echo "error connecting to api.github.com" >&2
exit 1
SH

  assert_refused "cannot tell whether PR $pull/7 merged: gh pr view: error connecting to api.github.com"
  assert_drops unchecked
}

@test "--drop writes dropped, not unchecked, when one of the refusals is known" {
  open_home_task
  work_and_push "$wt" feature.txt
  ticket 02 2
  log_pr $pull/7
  stub_script gh <<'SH'
echo "error connecting to api.github.com" >&2
exit 1
SH

  assert_refused "cannot tell whether PR $pull/7 merged: gh pr view: error connecting to api.github.com" \
    "phase 2 of T1 is not built and merged"
  assert_drops
}

@test "a ticket of a phase not built refuses the close, naming the phase; --drop closes it" {
  open_home_task
  work_and_push "$wt" feature.txt
  ticket 01
  ticket 02 2
  ticket 03 3
  ticket_done 01
  log_pr $pull/7
  log_merged 7

  assert_refused "phase 2 of T1 is not built and merged" "phase 3 of T1 is not built and merged"
  [[ $output != *"phase 1 "* ]]
  assert_drops
}

@test "tickets in a worktree that is gone refuse the close, though --keep-worktree keeps it; --drop closes it" {
  open_home_task
  ticket 01
  mv "$wt" "$wt.gone"

  run_bin -1 team-close T1 --keep-worktree
  assert_contains "$output" "  cannot tell which phases of T1 are built: $wt is not on this machine"
  mv "$wt.gone" "$wt"
  assert_unchanged
  mv "$wt" "$wt.gone"
  run_bin -0 team-close T1 --keep-worktree --drop "no longer wanted"
  assert_equal "$(events closed | jq -r .note)" "unchecked: no longer wanted"
}

@test "tickets built with no PR merged refuse the close" {
  open_home_task
  work_and_push "$wt" feature.txt
  ticket 01
  ticket_done 01

  assert_refused "phase 1 of T1 is not built and merged"
}

@test "a phase the latest merged line left refuses the close until a later PR merges" {
  open_home_task
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  log_merged 7 '[2]'

  assert_refused "phase 2 of T1 is not built and merged"

  log_pr $pull/8
  stub_reply gh '{"state": "MERGED"}'
  run_bin -0 team-close T1
}

@test "tickets team-tickets cannot read refuse the close" {
  open_home_task
  work_and_push "$wt" feature.txt
  ticket 01
  cp "$wt/.scratch/task/tickets/01-t.md" "$wt/.scratch/task/tickets/01-u.md"

  local tickets=$wt/.scratch/task/tickets
  assert_refused \
    "cannot tell which phases of T1 are built: team-tickets: $tickets/01-u.md: ticket 01 is also $tickets/01-t.md"
}

# Opens T1 of home on a path that delivers a report, with its planner's launch.
open_research_task() {
  run_bin -0 team-open home research research work "Find out"
  wt=${home_slots[0]}
  launch T1 planner 4f2a9c1e "$wt"
}

@test "a research task closes though its planner wrote follow-up tickets" {
  open_research_task
  ticket 01

  run_bin -0 team-close T1
  assert_equal "$(events closed | jq -r .note)" "null"
}

@test "a research task that launched a builder is refused with its phase not built" {
  open_research_task
  echo "spec" >"$wt/.scratch/task/spec.md"
  ticket 01
  launch T1 builder 9e8d7c6b "$wt"
  remember_before

  assert_refused "phase 1 of T1 is not built and merged"
}

@test "a research task's open PR still refuses its close, naming no phase" {
  open_research_task
  echo "spec" >"$wt/.scratch/task/spec.md"
  ticket 01
  work_and_push "$wt" finding.md
  log_pr $pull/7
  stub_reply gh '{"state": "OPEN"}'

  assert_refused "PR $pull/7 is not merged (open)"
  [[ $output != *"phase"* ]]
}

@test "tickets team-tickets cannot read, beside a worktree that is gone, are refused with why they cannot be read" {
  open_home_task
  run_bin -0 team-open --task T1 --add conv feat move
  local gone=${conv_slots[0]}
  ticket 01
  cp "$wt/.scratch/task/tickets/01-t.md" "$wt/.scratch/task/tickets/01-u.md"
  mv "$gone" "$gone.gone"

  run_bin -1 team-close T1 --keep-worktree
  local tickets=$wt/.scratch/task/tickets
  assert_contains "$output" \
    "  cannot tell which phases of T1 are built: team-tickets: $tickets/01-u.md: ticket 01 is also $tickets/01-t.md"
}

@test "a small task whose PR is its whole scope closes once it merged, its own tickets unticked" {
  open_small_home_task
  work_and_push "$wt" feature.txt
  ticket 01
  log_pr $pull/7
  log_merged 7

  run_bin -0 team-close T1
}

@test "--keep-worktree closes with an unlanded worktree kept and archived" {
  open_home_task
  echo changed >>"$wt/README.md"

  run_bin -0 --separate-stderr team-close T1 --keep-worktree
  assert_equal "$(jq -c '[.returned, .kept]' <<<"$output")" "$(jq -cn --arg wt "$wt" '[[], [$wt]]')"
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "spec"
  assert_equal "$(git -C "${wt:?}" diff --name-only)" "README.md"
  [[ -f $wt/.scratch/task/spec.md ]]
  assert_equal "$(events worktree-returned)" ""
  assert_equal "$(events closed)" "$(jq -cn --arg wt "$wt" \
    '{task: "T1", event: "closed", archive: ["tasks/T1/scratch"], returned: [], kept: [$wt], conversations: [{door: "discord", id: "1563000000000000001"}]}')"
  assert_equal "$(claude_actions)" '["stop","4f2a9c1e"]
["rm","4f2a9c1e"]'
}

# The stack teardown, on the stub docker (helpers/docker): home_stack gives home a stack block
# naming the fixture wrapper (tests/fixtures/stack/), committed on origin's main so the slot
# team-open makes has it, and installs the stub docker. The slot's stack is stackfix-1.
home_stack() {
  mkdir -p "$home/scripts"
  cp "$REPO_ROOT/tests/fixtures/stack/compose.sh" "$home/scripts/compose.sh"
  cp "$REPO_ROOT/tests/fixtures/stack/docker-compose.yml" "$home/docker-compose.yml"
  git -C "${home:?}" add scripts docker-compose.yml
  git -C "${home:?}" commit -q -m "feat: add the stack"
  git -C "${home:?}" push -q origin main
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[home.stack]
compose = "scripts/compose.sh"
seed = "scripts/seed.sh"
log_services = ["web"]
TOML
  docker_stub "${home_slots[0]}"
}

# Whether Docker holds any object of the Compose project <project>.
stack_exists() {
  jq -e --arg p "$1" 'any(.[]; .Config.Labels["com.docker.compose.project"] == $p or .Labels["com.docker.compose.project"] == $p)' \
    <(jq -s 'add' "$DOCKER_STATE/containers.json" "$DOCKER_STATE/volumes.json" "$DOCKER_STATE/networks.json") >/dev/null
}

# Whether Docker holds no object of the Compose project <project> (a function, so that bats
# counts its status, as it does not a bare !).
stack_gone() {
  ! stack_exists "$1"
}

@test "a returned worktree's stack and its instances are taken down before the archive, which leaves their logs out" {
  home_stack
  open_home_task
  run_bin -0 team-stack up --worktree "$wt" --no-seed
  run_bin -0 team-stack up --worktree "$wt" --instance a --no-seed
  stack_exists stackfix-1
  stack_exists stackfix-1-a
  work_and_push "$wt" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-stack: stackfix-1-a is removed, its logs in $wt/.scratch/task/stack-logs
team-stack: stackfix-1 is removed, its logs in $wt/.scratch/task/stack-logs"
  assert_contains "$(docker_calls)" "compose -p stackfix-1 down -v --remove-orphans"
  assert_contains "$(docker_calls)" "compose -p stackfix-1-a down -v --remove-orphans"
  stack_gone stackfix-1
  stack_gone stackfix-1-a
  assert_contains "$stderr" "team-close: left out of tasks/T1/scratch: stack-logs (stack logs)"
  [[ ! -e $TEAM_HOME/tasks/T1/scratch/stack-logs ]]
  assert_equal "$(jq -c .returned <<<"$output")" "$(jq -cn --arg wt "$wt" '[$wt]')"
}

# start_builder <worktree>: T1's builder started by the real team-worker on <worktree> (the lease
# held, plan approved, a stub claude that starts it), the setup's stub claude put back after.
start_builder() {
  "$REPO_ROOT/bin/team" lease take >/dev/null
  ledger_line '{ts: "2026-10-22T02:09:00Z", task: "T1", event: "plan-approved", by: "coordinator"}'
  capacity_room $((16 * 1073741824))
  fake_process 4242 1 - claude --bg
  cp "$STUB_FIXTURES/claude.sh" "$BATS_TEST_TMPDIR/claude.sh.setup"
  stub_script claude <<'SH'
if [[ $* == "agents --json" ]]; then
  jq -cn '[{id: "4f2a9c1e", name: "T1-builder", pid: 4242}]'
  exit 0
fi
mkdir -p "$HOME/.claude/jobs/4f2a9c1e/tmp"
echo "Started background session 4f2a9c1e (${*: -2:1}). Attach with: claude attach 4f2a9c1e"
SH
  run_bin -0 team-worker T1 builder "$1" -- go
  cp "$BATS_TEST_TMPDIR/claude.sh.setup" "$STUB_FIXTURES/claude.sh"
}

# builder_shell_env: the TEAM_ variables of T1's builder's composed settings' env, one NUL-ended
# NAME=value each (a value can span lines): what each shell command of that builder has of the
# team's labels, and nothing else of them.
builder_shell_env() {
  jq -j '.env | to_entries[] | select(.key | startswith("TEAM_")) | "\(.key)=\(.value)\u0000"' \
    "$TEAM_HOME/tasks/T1/settings.builder.home.json"
}

@test "a builder's hand-run wrapper call keeps its stack the task's, so team-close takes the stack down and returns the worktree" {
  login_off_checkout
  home_stack
  run_bin -0 team-open home feature feat work "Do the work"
  local slot_wt=${home_slots[0]}
  run_bin -0 team-stack up --worktree "$slot_wt" --no-seed
  local before shell_env
  before=$(jq -c '[.[] | select(.Config.Labels["com.docker.compose.project"] == "stackfix-1") | {Id, labels: .Config.Labels}]' "$DOCKER_STATE/containers.json")
  start_builder "$slot_wt"
  mapfile -d '' -t shell_env < <(builder_shell_env)
  # The builder runs the project's wrapper by hand, with the environment its shells have: the
  # container it finds is the one team-stack made, and it leaves it as it is.
  TH_DIR=$slot_wt run env "${shell_env[@]}" "$slot_wt/scripts/compose.sh" up -d --wait
  assert_equal "$status" 0
  assert_equal "$(jq -c '[.[] | select(.Config.Labels["com.docker.compose.project"] == "stackfix-1") | {Id, labels: .Config.Labels}]' "$DOCKER_STATE/containers.json")" "$before"
  sessions
  work_and_push "$slot_wt" feature.txt

  run_bin -0 --separate-stderr team-close T1
  stack_gone stackfix-1
  assert_equal "$(jq -c .returned <<<"$output")" "$(jq -cn --arg slot_wt "$slot_wt" '[$slot_wt]')"
}

# The wrapper run by hand in <worktree> with none of the team's labels, as a stack left from before
# a builder's shells carried them: unlabelled_wrapper_stack <worktree>
unlabelled_wrapper_stack() {
  TH_DIR=$1 run -0 env -u TEAM_OWNER -u TEAM_TASK -u TEAM_KIND -u TEAM_WORKTREE -u TEAM_EXPIRES "$1/scripts/compose.sh" up -d --wait
}

@test "a worktree's wrapper-started stack without team labels is taken down as its task's at close, and the worktree returned" {
  home_stack
  run_bin -0 team-open home feature feat work "Do the work"
  local slot_wt=${home_slots[0]}
  unlabelled_wrapper_stack "$slot_wt"
  stack_exists stackfix-1
  work_and_push "$slot_wt" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-stack: stackfix-1 in $slot_wt carries no team labels on 3 of its 3 objects, so it was started outside team-stack; taking it down as T1's"
  assert_contains "$stderr" "team-stack: stackfix-1 is removed, its logs in $slot_wt/.scratch/task/stack-logs"
  stack_gone stackfix-1
  assert_equal "$(jq -c .returned <<<"$output")" "$(jq -cn --arg slot_wt "$slot_wt" '[$slot_wt]')"
}

@test "a second close after one that took such a stack down and failed elsewhere finds no stack and goes on" {
  conv_stack
  run_bin -0 team-open conv feature feat move "Move it"
  local slot=${conv_slots[0]} return_script=$conv/scripts/th-return.sh
  unlabelled_wrapper_stack "$slot"
  stack_exists stackfix-conv
  work_and_push "$slot" move.txt
  mv "$return_script" "$return_script.real"
  printf '#!/usr/bin/env bash\necho "the pool is busy" >&2\nexit 3\n' >"$return_script"
  chmod +x "$return_script"

  run_bin -1 --separate-stderr team-close T1
  assert_contains "$stderr" "taking it down as T1's"
  assert_contains "$stderr" "T1 is half closed"
  stack_gone stackfix-conv

  mv "$return_script.real" "$return_script"
  run_bin -0 --separate-stderr team-close T1
  [[ $stderr != *"taking it down"* ]]
  assert_equal "$(events closed | jq -c .returned)" "$(jq -cn --arg s "$slot" '[$s]')"
}

# A job directory as Claude Code keeps one, ~/.claude/jobs/<id>/, its state.json and a tmp
# holding a 2 MiB file and a directory: job_dir <id>
job_dir() {
  local job=$HOME/.claude/jobs/$1
  mkdir -p "$job/tmp/build"
  echo '{"state":"done"}' >"$job/state.json"
  head -c $((2 * 1024 * 1024)) /dev/zero >"$job/tmp/big.bin"
  echo partial >"$job/tmp/build/out.o"
}

# What the tmp of the job directory <id> holds, one path a line under it.
job_tmp() {
  (cd "$HOME/.claude/jobs/$1/tmp" && find . -mindepth 1 | sort)
}

@test "the close clears the job tmp claude rm left of each of its sessions, keeping the directory, and touches no other's" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  run_bin -0 team-open home feature feat other "Other work"
  launch T1 planner 1a2b3c4d "$slot"
  launch T1 builder 4f2a9c1e "$slot"
  launch T1 ops 5e5e5e5e "$slot"
  launch T2 builder 9e9e9e9e "${home_slots[1]}"
  sessions "$(session 4f2a9c1e T1-builder idle blocked)" "$(session 9e9e9e9e T2-builder busy working)"
  local id
  for id in 1a2b3c4d 4f2a9c1e 5e5e5e5e 9e9e9e9e; do job_dir "$id"; done
  # claude rm fails for the planner and removes the builder's job directory, as it does.
  stub_script claude <<'SH'
case $1 in
  agents) cat "$BATS_TEST_TMPDIR/sessions.json" ;;
  stop) ;;
  rm)
    [[ $2 != 1a2b3c4d ]] || { echo "Error: could not remove $2" >&2; exit 1; }
    rm -rf -- "${HOME:?}/.claude/jobs/${2:?}"
    ;;
  *) exit 64 ;;
esac
SH
  work_and_push "$slot" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .removed <<<"$output")" '["4f2a9c1e"]'
  assert_contains "$stderr" "team-close: claude rm 1a2b3c4d failed; remove it by hand if it still exists
team-close: cleared the job tmp of 1a2b3c4d (2 MB), which claude rm left"
  # The planner's job directory, state and tmp directory are kept, the tmp empty.
  [[ -f $HOME/.claude/jobs/1a2b3c4d/state.json ]]
  [[ -d $HOME/.claude/jobs/1a2b3c4d/tmp ]]
  assert_equal "$(job_tmp 1a2b3c4d)" ""
  assert_equal "$(grep -cF "cleared the job tmp of 1a2b3c4d (2 MB; T1 is closed)" "$HOME/.local/state/agent-team/janitor/disk-$(date +%F).md")" 1
  # The builder's job claude rm removed needs nothing; the ops session's and another task's live
  # session's keep their tmps.
  [[ ! -e $HOME/.claude/jobs/4f2a9c1e ]]
  [[ $stderr != *"job tmp of 4f2a9c1e"* ]]
  assert_equal "$(job_tmp 5e5e5e5e)" "./big.bin
./build
./build/out.o"
  assert_equal "$(job_tmp 9e9e9e9e)" "$(job_tmp 5e5e5e5e)"
  [[ $stderr != *"job tmp of 5e5e5e5e"* ]]
  [[ $stderr != *"job tmp of 9e9e9e9e"* ]]
  assert_equal "$(events closed | jq -r .task)" T1
}

@test "a job tmp the close cannot clear is one line on stderr, and the task still closes" {
  open_home_task
  job_dir 4f2a9c1e
  fails_on_call rm 4f2a9c1e
  work_and_push "$wt" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: could not clear $HOME/.claude/jobs/4f2a9c1e/tmp: no reason given"
  [[ $stderr != *"cleared the job tmp of 4f2a9c1e"* ]]
  assert_equal "$(events closed | jq -r .task)" T1
}

# The anonymous volume the web container of the Compose project <project> mounts at /cache.
stack_anonymous() {
  jq -r --arg name "/$1-web-1" '.[] | select(.Name == $name) | .Mounts[] | select(.Destination == "/cache") | .Name' \
    "$DOCKER_STATE/containers.json"
}

# The names of Docker's volumes, one a line.
volume_names() {
  jq -r '.[].Name' "$DOCKER_STATE/volumes.json"
}

@test "a closed task's stack takes the anonymous volumes compose down leaves with it, while another task's stack keeps its own" {
  home_stack
  open_home_task
  run_bin -0 team-open home feature feat other "Other work"
  local other=${home_slots[1]} mine theirs
  run_bin -0 team-stack up --worktree "$wt" --no-seed
  run_bin -0 team-stack up --worktree "$other" --no-seed
  mine=$(stack_anonymous stackfix-1)
  theirs=$(stack_anonymous stackfix-2)
  [[ -n $mine && -n $theirs && $mine != "$theirs" ]]
  docker_leak anonymous
  work_and_push "$wt" feature.txt

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$(docker_calls)" "compose -p stackfix-1 down -v --remove-orphans"
  assert_contains "$(docker_calls)" "volume rm $mine"
  stack_gone stackfix-1
  run -1 grep -qxF "$mine" <(volume_names)
  stack_exists stackfix-2
  grep -qxF "$theirs" <(volume_names)
  [[ $(docker_calls) != *"stackfix-2 down"* ]]
}

# conv_stack: as home_stack, for conv, the treehouse project: its slot's stack is stackfix-conv.
conv_stack() {
  mkdir -p "$conv/scripts"
  cp "$REPO_ROOT/tests/fixtures/stack/compose.sh" "$conv/scripts/compose.sh"
  cp "$REPO_ROOT/tests/fixtures/stack/docker-compose.yml" "$conv/docker-compose.yml"
  git -C "${conv:?}" add scripts/compose.sh docker-compose.yml
  git -C "${conv:?}" commit -q -m "feat: add the stack"
  git -C "${conv:?}" push -q origin HEAD
  cat >>"$TEAM_HOME/projects.toml" <<'TOML'

[conv.stack]
compose = "scripts/compose.sh"
seed = "scripts/seed.sh"
log_services = ["web"]
TOML
  docker_stub "${conv_slots[0]}"
}

# The return command logs TEAM_STACK_DOWN as it sees it ("unset" when it is not set) to
# $BATS_TEST_TMPDIR/stack-down.
log_stack_down() {
  # shellcheck disable=SC2016 # expanded when the return command runs
  printf '%s\n' 'echo "${TEAM_STACK_DOWN-unset}" >>"$BATS_TEST_TMPDIR/stack-down"' >>"$conv/scripts/th-return.sh"
}

@test "a treehouse return after team-stack down runs the return command with TEAM_STACK_DOWN=1, so it does not tear the stack down again" {
  conv_stack
  log_stack_down
  run_bin -0 team-open conv feature feat move "Move it"
  local slot=${conv_slots[0]}
  run_bin -0 team-stack up --worktree "$slot" --no-seed
  stack_exists stackfix-conv
  work_and_push "$slot" move.txt
  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-stack: stackfix-conv is removed, its logs in $slot/.scratch/task/stack-logs"
  stack_gone stackfix-conv
  assert_equal "$(cat "$BATS_TEST_TMPDIR/stack-down")" 1
}

@test "a project without a stack block closes with no Docker call at all" {
  docker_stub "${home_slots[0]}"
  open_home_task
  work_and_push "$wt" feature.txt
  # team-open's reading of the machine's load read Docker; the close reads nothing more.
  local calls
  calls=$(stub_calls docker | wc -l)
  run_bin -0 team-close T1
  assert_equal "$(stub_calls docker | wc -l)" "$calls"
}

@test "a worktree kept with --keep-worktree keeps its stack" {
  home_stack
  open_home_task
  run_bin -0 team-stack up --worktree "$wt" --no-seed
  local calls
  calls=$(stub_calls docker | wc -l)
  echo changed >>"$wt/README.md"

  run_bin -0 team-close T1 --keep-worktree
  assert_equal "$(stub_calls docker | wc -l)" "$calls"
  stack_exists stackfix-1
}

@test "a failed stack teardown stops the close half closed, and a second close after the fix completes" {
  home_stack
  open_home_task
  run_bin -0 team-stack up --worktree "$wt" --no-seed
  work_and_push "$wt" feature.txt
  log_pr $pull/7
  log_merged 7
  docker_fail 'compose down' 'Error response from daemon: a stand-in failure'

  run_bin -1 --separate-stderr team-close T1
  assert_contains "$stderr" "team-stack: docker compose down of stackfix-1 failed: Error response from daemon: a stand-in failure"
  assert_contains "$stderr" "team-close: cannot take down the stack of $wt (home)"
  assert_contains "$stderr" "T1 is half closed; fix the cause above and run team-close T1 again"
  [[ ! -e $TEAM_HOME/tasks/T1/scratch ]]
  [[ -d $wt ]]
  assert_equal "$(events worktree-returned)$(events closed)" ""
  stack_exists stackfix-1

  rm "$DOCKER_STATE/fail-compose-down"
  run_bin -0 team-close T1
  stack_gone stackfix-1
  [[ ! -e $TEAM_HOME/tasks/T1/scratch/stack-logs ]]
  [[ ! -e $wt ]]
  assert_equal "$(events closed | jq -c .returned)" "$(jq -cn --arg wt "$wt" '[$wt]')"
}

@test "a dropped task left half closed is told to run team-close again with its --drop" {
  home_stack
  open_home_task
  run_bin -0 team-stack up --worktree "$wt" --no-seed
  work_and_push "$wt" feature.txt
  log_pr https://github.com/owner/home/pull/7
  docker_fail 'compose down' 'Error response from daemon: a stand-in failure'

  run_bin -1 --separate-stderr team-close T1 --drop "not wanted"
  assert_contains "$stderr" "T1 is half closed; fix the cause above and run team-close T1 --drop 'not wanted' again"
  assert_equal "$(events closed)" ""
}

@test "a busy session refuses the close; --stop-busy stops it, and other tasks' sessions are never touched" {
  open_home_task
  work_and_push "$wt" feature.txt
  run_bin -0 team-open home feature feat other "Other work"
  launch T2 builder 9e8d7c6b "${home_slots[1]}"
  sessions "$(session 4f2a9c1e T1-builder busy)" "$(session 9e8d7c6b T2-builder busy)"
  remember_before

  run_bin -1 team-close T1
  assert_contains "$output" "  T1-builder 4f2a9c1e is busy"
  assert_contains "$output" "--stop-busy"
  [[ $output != *9e8d7c6b* ]]
  assert_unchanged

  run_bin -1 team-close T1 --drop "not wanted"
  assert_contains "$output" "  T1-builder 4f2a9c1e is busy"
  assert_unchanged

  run_bin -0 team-close T1 --stop-busy
  assert_equal "$(claude_actions)" '["stop","4f2a9c1e"]
["rm","4f2a9c1e"]'
  [[ -d ${home_slots[1]} ]]
}

@test "a commit made while sessions were stopped is caught by a second landed check" {
  open_home_task
  work_and_push "$wt" feature.txt
  sessions "$(session 4f2a9c1e T1-builder busy)"
  remember_before
  # The worker commits as it is stopped.
  export LATE_IN=$wt
  stub_script claude <<'SH'
case $1 in
  agents) cat "$BATS_TEST_TMPDIR/sessions.json" ;;
  stop)
    echo late >"${LATE_IN:?}/late.txt"
    git -C "${LATE_IN:?}" add late.txt
    git -C "${LATE_IN:?}" commit -q -m "feat: late"
    ;;
  rm) ;;
  *) exit 64 ;;
esac
SH
  stub_reply gh '[]'

  run_bin -1 --separate-stderr team-close T1 --stop-busy
  assert_contains "$stderr" "team-close: $wt (home, feat/T1-work) has not landed since its sessions were stopped: head"
  assert_contains "$stderr" "(1 commit not pushed)"
  assert_contains "$stderr" "team-close: T1 is half closed"
  assert_equal "$(claude_actions)" '["stop","4f2a9c1e"]'
  [[ ! -e $TEAM_HOME/tasks/T1/scratch ]]
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  assert_equal "$(home_worktrees)" "$(cat "$BATS_TEST_TMPDIR/worktrees.before")"

  # With --keep-worktree, the worktree that stopped landing is kept instead.
  git -C "${wt:?}" reset -q --hard HEAD~1
  : >"$STUB_CALLS/claude.log"
  run_bin -0 --separate-stderr team-close T1 --stop-busy --keep-worktree
  assert_equal "$(jq -c '[.stopped, .returned, .kept]' <<<"$output")" "$(jq -cn --arg wt "$wt" '[["4f2a9c1e"], [], [$wt]]')"
  [[ -f $wt/late.txt ]]
  assert_equal "$(events worktree-returned)" ""
}

# ops_session <status>: T1's ops session, launched in $wt and listed with <status>, with the
# transcript and the answer file team-ops-end deletes; sets ops_transcript and ops_answer.
ops_session() {
  local uuid=6f93fe38-1111-4222-8333-444455556666
  launch T1 ops 6f93fe38 "$wt"
  ops_transcript=$HOME/.claude/projects/-slots-home-1/$uuid.jsonl
  ops_answer=$wt/.scratch/answer.md
  mkdir -p "$(dirname "$ops_transcript")"
  echo '{"query": "results"}' >"$ops_transcript"
  echo "42 documents" >"$ops_answer"
  sessions "$(jq -c --arg wt "$wt" '.cwd = $wt' <<<"$(session 6f93fe38 T1-ops "$1" "done")")" \
    "$(session 4f2a9c1e T1-builder idle blocked)"
  remember_before
}

@test "an ops session is ended through team-ops-end before the other sessions stop, and the close goes on" {
  open_home_task
  work_and_push "$wt" feature.txt
  ops_session idle

  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c '[.stopped, .removed]' <<<"$output")" '[["4f2a9c1e"],["6f93fe38","4f2a9c1e"]]'
  assert_contains "$stderr" "deleted $ops_transcript"
  assert_contains "$stderr" "deleted $ops_answer"
  assert_contains "$stderr" "ended T1-ops (6f93fe38)"
  [[ ! -e $ops_transcript ]]
  # team-ops-end's own stop and rm come first; the close stops and removes no ops session itself.
  assert_equal "$(claude_actions)" '["stop","6f93fe38"]
["rm","6f93fe38"]
["stop","4f2a9c1e"]
["rm","4f2a9c1e"]'
  assert_equal "$(events closed)" "$(jq -cn --arg wt "$wt" \
    '{task: "T1", event: "closed", archive: ["tasks/T1/scratch"], returned: [$wt], kept: [],
      conversations: [{door: "discord", id: "1563000000000000001"}]}')"
}

@test "a failed team-ops-end stops the close half closed with its reason, and a second close after the fix completes" {
  open_home_task
  work_and_push "$wt" feature.txt
  ops_session idle
  touch "$BATS_TEST_TMPDIR/rm-fails"
  stub_script claude <<'SH'
case $1 in
  agents) cat "$BATS_TEST_TMPDIR/sessions.json" ;;
  stop) ;;
  rm) [[ ! -e $BATS_TEST_TMPDIR/rm-fails ]] ;;
  *) exit 64 ;;
esac
SH

  run_bin -1 --separate-stderr team-close T1
  assert_contains "$stderr" "team-ops-end: claude rm 6f93fe38 failed; its transcript is kept"
  assert_contains "$stderr" "team-close: cannot end T1-ops with team-ops-end; its reason is above"
  assert_contains "$stderr" "team-close: T1 is half closed"
  [[ -f $ops_transcript ]]
  # The builder was never stopped, nothing was archived, and the slot is still held.
  assert_equal "$(claude_actions)" '["stop","6f93fe38"]
["rm","6f93fe38"]'
  [[ ! -e $TEAM_HOME/tasks/T1/scratch ]]
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  assert_equal "$(home_worktrees)" "$(cat "$BATS_TEST_TMPDIR/worktrees.before")"

  rm "$BATS_TEST_TMPDIR/rm-fails"
  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .removed <<<"$output")" '["6f93fe38","4f2a9c1e"]'
  [[ ! -e $ops_transcript ]]
  assert_equal "$(events closed | jq -r .event)" closed
}

@test "a busy ops session refuses the close; --stop-busy ends it through team-ops-end" {
  open_home_task
  work_and_push "$wt" feature.txt
  ops_session busy

  run_bin -1 team-close T1
  assert_contains "$output" "  T1-ops 6f93fe38 is busy"
  assert_equal "$(grep -c 'is busy' <<<"$output")" 1
  assert_contains "$output" "--stop-busy"
  assert_unchanged
  [[ -f $ops_transcript ]]

  run_bin -0 --separate-stderr team-close T1 --stop-busy
  assert_contains "$stderr" "ended T1-ops (6f93fe38)"
  [[ ! -e $ops_transcript && ! -e $ops_answer ]]
  assert_equal "$(claude_actions | grep -c 6f93fe38)" 2
  assert_equal "$(jq -c '[.stopped, .removed]' <<<"$output")" '[["4f2a9c1e"],["6f93fe38","4f2a9c1e"]]'
}

@test "an ops session listed with no launch of its own is ended too, and a launched one no longer listed is left alone" {
  open_home_task
  work_and_push "$wt" feature.txt
  # A launch of an ops session that team-ops-end already ended: it is not removed again.
  launch T1 ops 0a0b0c0d "$wt"
  # As Claude Code lists them, a background session that has finished only with --all; a busy one
  # listed there alone still refuses the close.
  stub_script claude <<'SH'
case $1 in
  agents) if [[ ${3:-} == --all ]]; then cat "$BATS_TEST_TMPDIR/sessions.json"; else jq -c 'map(select(.state != "done"))' "$BATS_TEST_TMPDIR/sessions.json"; fi ;;
  stop | rm) ;;
  *) exit 64 ;;
esac
SH
  sessions "$(session 7e7e7e7e T1-ops busy "done")" "$(session 4f2a9c1e T1-builder idle blocked)"
  run_bin -1 team-close T1
  assert_contains "$output" "  T1-ops 7e7e7e7e is busy"
  sessions "$(session 7e7e7e7e T1-ops idle "done")" "$(session 4f2a9c1e T1-builder idle blocked)"

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "ended T1-ops (7e7e7e7e)"
  assert_equal "$(jq -c .removed <<<"$output")" '["7e7e7e7e","4f2a9c1e"]'
  [[ $(claude_actions) != *0a0b0c0d* ]]
}

@test "a two-project task archives both task directories and returns both slots through their pools" {
  run_bin -0 team-open home feature feat work "Do the work"
  run_bin -0 team-open --task T1 --add conv feat move
  local home_wt=${home_slots[0]} conv_wt=${conv_slots[0]}
  launch T1 builder 4f2a9c1e "$home_wt"
  launch T1 builder 5a6b7c8d "$conv_wt"
  echo "home spec" >"$home_wt/.scratch/task/spec.md"
  echo "conv notes" >"$conv_wt/.scratch/task/notes.md"
  echo "SECRET=1" >"$conv_wt/.env"
  work_and_push "$home_wt" feature.txt
  work_and_push "$conv_wt" move.txt

  log_stack_down
  run_bin -0 --separate-stderr team-close T1
  # No team-stack down ran for it, so its return command tears down what it would.
  assert_equal "$(cat "$BATS_TEST_TMPDIR/stack-down")" unset
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "home spec"
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch-conv/notes.md")" "conv notes"
  [[ ! -e $home_wt ]]
  # The treehouse slot stays on disk, detached, its task directory emptied, back in the pool.
  [[ -d $conv_wt/.scratch/task && -z $(ls -A "$conv_wt/.scratch/task") ]]
  run -1 git -C "${conv_wt:?}" symbolic-ref -q HEAD
  assert_equal "$(stub_calls th-return.sh)" "$(jq -cn --arg cwd "$conv" --arg wt "$conv_wt" '{cwd: $cwd, args: [$wt]}')"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/free")" "${conv_slots[1]}
$conv_wt"

  assert_equal "$(events worktree-returned)" "$(jq -cn --arg h "$home_wt" --arg c "$conv_wt" \
    '{task: "T1", event: "worktree-returned", project: "home", worktree: $h, branch: "feat/T1-work"},
     {task: "T1", event: "worktree-returned", project: "conv", worktree: $c, branch: "feat/T1-move"}' | jq -c .)"
  assert_equal "$(events closed)" "$(jq -cn --arg h "$home_wt" --arg c "$conv_wt" \
    '{task: "T1", event: "closed", archive: ["tasks/T1/scratch", "tasks/T1/scratch-conv"], returned: [$h, $c], kept: [],
      conversations: [{door: "discord", id: "1563000000000000001"}]}')"
  check_passes_unchained
}

@test "the task's wip/<project>/T<n> snapshots are deleted on the team home's origin and in each primary checkout once its worktrees are returned" {
  run_bin -0 team-open home feature feat work "Do the work"
  run_bin -0 team-open --task T1 --add conv feat move
  run_bin -0 team-open home feature feat other "Other work"
  local home_wt=${home_slots[0]} conv_wt=${conv_slots[0]}
  work_and_push "$home_wt" feature.txt
  work_and_push "$conv_wt" move.txt
  # team-checkpoint's snapshots: T1's of home alone (conv has none, which is fine), and T2's,
  # which stays; and a same-named branch on home's own origin, which is not the team's to delete.
  git -C "${home_wt:?}" push -q "$team_origin" HEAD:refs/heads/wip/home/T1
  git -C "${home_slots[1]:?}" push -q "$team_origin" HEAD:refs/heads/wip/home/T2
  git -C "${home_wt:?}" push -q origin HEAD:refs/heads/wip/home/T1
  # The order: home's wip/home/T1 is still there when the last slot goes back.
  echo 'git -C "$BATS_TEST_TMPDIR/origin/agent-team.git" for-each-ref --format="%(refname)" refs/heads/wip/home/T1 >>"$BATS_TEST_TMPDIR/wip-at-return"' \
    >>"$conv/scripts/th-return.sh"

  # team-open --resume's copies of the snapshots in the primary checkouts: T1's go, T2's stays.
  git -C "${home:?}" update-ref refs/remotes/team-home/wip/home/T1 "$(git -C "${home_wt:?}" rev-parse HEAD)"
  git -C "${home:?}" update-ref refs/remotes/team-home/wip/home/T2 "$(git -C "${home_slots[1]:?}" rev-parse HEAD)"
  git -C "${conv:?}" update-ref refs/remotes/team-home/wip/conv/T1 "$(git -C "${conv_wt:?}" rev-parse HEAD)"

  run_bin -0 --separate-stderr team-close T1
  [[ $stderr != *"cannot delete"* ]]
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T2"
  assert_equal "$(git -C "${home:?}" for-each-ref --format='%(refname)' refs/remotes/team-home/)" "refs/remotes/team-home/wip/home/T2"
  assert_equal "$(git -C "${conv:?}" for-each-ref --format='%(refname)' refs/remotes/team-home/)" ""
  assert_equal "$(git -C "${BATS_TEST_TMPDIR:?}/origin/home.git" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T1"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/wip-at-return")" "refs/heads/wip/home/T1"
}

@test "a wip/<project>/T<n> that cannot be deleted is reported, and the close still finishes" {
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  work_and_push "$slot" feature.txt
  git -C "${slot:?}" push -q "$team_origin" HEAD:refs/heads/wip/home/T1
  # The team home's origin refuses every ref update from here on.
  printf '#!/bin/sh\nexit 1\n' >"$team_origin/hooks/pre-receive"
  chmod +x "$team_origin/hooks/pre-receive"

  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: cannot delete wip/home/T1 on the team home's origin"
  assert_contains "$stderr" "delete it by hand: git -C $TEAM_HOME push origin --delete wip/home/T1"
  assert_equal "$(events closed | jq -r .event)" "closed"
}

@test "a treehouse return that leaves the slot on its branch stops the close half way" {
  run_bin -0 team-open conv feature feat move "Move it"
  local slot=${conv_slots[0]}
  work_and_push "$slot" move.txt
  # treehouse 2: a dirty slot is left leased, and the return exits 0.
  cat >"$conv/scripts/th-return.sh" <<'SH'
#!/usr/bin/env bash
echo "Worktree has uncommitted changes. Clean and return? [Y/n] Aborted."
SH

  run_bin -1 team-close T1
  assert_contains "$output" "did not return $slot: it is still on a branch"
  assert_contains "$output" "T1 is half closed; fix the cause above and run team-close T1 again"
  assert_equal "$(events worktree-returned)$(events closed)" ""

  # treehouse 3 (the pin): the same slot is left leased, and the return exits 3, as th-return.sh
  # passes treehouse's status on under set -e.
  cat >"$conv/scripts/th-return.sh" <<'SH'
#!/usr/bin/env bash
echo "Worktree has uncommitted changes. Clean and return? [Y/n] 🌳 worktree not returned: it has uncommitted changes and the confirmation could not be answered (stdin reached EOF)" >&2
exit 3
SH
  run_bin -1 team-close T1
  assert_contains "$output" "worktree not returned: it has uncommitted changes"
  assert_contains "$output" "scripts/th-return.sh failed for $slot"
  assert_contains "$output" "T1 is half closed; fix the cause above and run team-close T1 again"
  assert_equal "$(events worktree-returned)$(events closed)" ""
  git -C "${slot:?}" symbolic-ref -q HEAD
}

@test "a missing or empty task directory is reported and nothing is archived from it" {
  run_bin -0 team-open home feature feat work "Do the work"
  run_bin -0 team-open --task T1 --add conv feat move
  rmdir "${home_slots[0]}/.scratch/task"

  run_bin -0 --separate-stderr team-close T1
  # The return command's own output follows on stderr.
  assert_equal "$(head -n 2 <<<"$stderr")" "team-close: ${home_slots[0]}/.scratch/task is missing, so nothing was archived from home
team-close: ${conv_slots[0]}/.scratch/task is empty, so nothing was archived from conv"
  [[ ! -e $TEAM_HOME/tasks/T1/scratch && ! -e $TEAM_HOME/tasks/T1/scratch-conv ]]
  assert_equal "$(events closed | jq -c '[.archive, (.returned | length)]')" '[[],2]'
}

@test "a mirror that fails stops the close half closed with rsync's reason, and a second close after the fix completes" {
  [[ $(id -u) != 0 ]] || skip "root reads a file whatever its mode"
  run_bin -0 team-open home feature feat work "Do the work"
  local slot=${home_slots[0]}
  local dir=$slot/.scratch/task
  echo "spec" >"$dir/spec.md"
  echo "unreadable" >"$dir/locked.md"
  chmod 000 "$dir/locked.md"
  work_and_push "$slot" feature.txt

  run_bin -1 --separate-stderr team-close T1
  assert_equal "$output" ""
  [[ $(head -n 1 <<<"$stderr") =~ ^"team-close: cannot mirror $dir into tasks/T1/scratch: rsync".*"locked.md".*"Permission denied" ]]
  assert_equal "$(tail -n 1 <<<"$stderr")" "team-close: T1 is half closed; fix the cause above and run team-close T1 again"
  assert_equal "$(events worktree-returned)$(events closed)" ""
  [[ -d $slot ]]

  chmod 644 "$dir/locked.md"
  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .archive <<<"$output")" '["tasks/T1/scratch"]'
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/locked.md")" "unreadable"
}

@test "a closed, unknown or malformed task is refused" {
  run_bin -0 team-open home research research look "Look"
  run_bin -0 team-close T1
  run_bin -1 team-close T1
  assert_equal "$output" "team-close: T1 is already closed"
  run_bin -1 team-close T9
  assert_equal "$output" "team-close: unknown task T9: the ledger has no events for it"
  run_bin -2 team-close 9
  run_bin -2 team-close T1 --force
  run_bin -2 team-close
  run_bin -2 team-close T1 --worktree
}

@test "--worktree is refused for a task opened by team-open" {
  open_home_task
  run_bin -2 team-close T1 --worktree "$wt"
  assert_contains "$output" "--worktree is for a legacy task"
  assert_unchanged
}

@test "a legacy task stops and removes its sessions and closes with a legacy note, touching no worktree" {
  cp "$BATS_TEST_DIRNAME/fixtures/ledger-T7-T10.jsonl" "$TEAM_HOME/ledger.jsonl"
  sessions "$(session 418e77bd T7-planner idle)" "$(session 77ddfee3 T8-planner idle)"
  local before
  before=$(home_worktrees)

  run_bin -0 --separate-stderr team-close T7
  assert_equal "$(jq -c . <<<"$output")" \
    '{"task":"T7","stopped":["418e77bd"],"removed":["418e77bd"],"archive":[],"returned":[],"kept":[],"rulings":{"listed":[],"trivial":0}}'
  assert_equal "$stderr" ""
  assert_equal "$(claude_actions)" '["stop","418e77bd"]
["rm","418e77bd"]'
  assert_equal "$(events closed)" '{"task":"T7","event":"closed","archive":[],"returned":[],"kept":[],"note":"legacy"}'
  assert_equal "$(home_worktrees)" "$before"
  assert_equal "$(stub_calls gh)" ""

  run_bin -0 team-close T10 --drop "not wanted"
  assert_equal "$(claude_actions | tail -n 1)" '["rm","954b98a2"]'
  assert_equal "$(events closed | tail -n 1 | jq -r .note)" "legacy; dropped: not wanted"
}

# Hand-written rather than fixtures/ledger-T5.jsonl: the slot a legacy close checks must be one of
# the sandbox's, and the real launches name paths on Daniel's machine.
# legacy_task <worktree> <branch>: T5 as the ledger had it, launched in <worktree> and in an
# agent-team slot, with <worktree> (a home slot) on <branch>, pushed, its task directory holding a
# handoff.
legacy_task() {
  git -C "${home:?}" worktree add -q --no-track -b "$2" "$1" origin/main
  mkdir -p "$1/.scratch/task"
  echo "handoff" >"$1/.scratch/task/handoff.md"
  work_and_push "$1" work.txt
  launch T5 planner bcc8f165 "$1"
  launch T5 builder 99cb9d02 /home/danielc/agent-team/.claude/worktrees/1
  remember_before
}

@test "a legacy task with --worktree returns that slot after the same checks" {
  local slot=${home_slots[1]}
  legacy_task "$slot" feat/T5-sign-in-limits

  run_bin -0 team-close T5 --worktree "$slot/"
  assert_equal "$(cat "$TEAM_HOME/tasks/T5/scratch/handoff.md")" "handoff"
  [[ ! -e $slot ]]
  assert_equal "$(events worktree-returned)" "$(jq -cn --arg wt "$slot" \
    '{task: "T5", event: "worktree-returned", project: "home", worktree: $wt, branch: "feat/T5-sign-in-limits"}')"
  assert_equal "$(events closed)" "$(jq -cn --arg wt "$slot" \
    '{task: "T5", event: "closed", archive: ["tasks/T5/scratch"], returned: [$wt], kept: [], note: "legacy"}')"
  assert_equal "$(claude_actions)" '["rm","bcc8f165"]
["rm","99cb9d02"]'
}

@test "a legacy task's --worktree matches a launch recorded under another home" {
  local slot=${home_slots[1]}
  legacy_task "$slot" feat/T5-sign-in-limits
  rehome_ledger /Users/someone

  run_bin -0 team-close T5 --worktree "$slot"
  [[ ! -e $slot ]]
  assert_equal "$(events worktree-returned | jq -r .worktree)" "$slot"
}

@test "a legacy task's --worktree spelled otherwise than its launch is that slot (report F6)" {
  local slot=${home_slots[1]}
  legacy_task "$slot" feat/T5-sign-in-limits
  run_bin -0 team-close T5 --worktree "$(other_spelling "$(dirname "$slot")")/${slot##*/}"
  [[ ! -e $slot ]]
  assert_equal "$(events worktree-returned | wc -l)" 1
}

@test "a legacy task's --worktree with an uncommitted change is refused like any other" {
  local slot=${home_slots[1]}
  legacy_task "$slot" feat/T5-sign-in-limits
  echo changed >>"$slot/README.md"

  run_bin -1 team-close T5 --worktree "$slot"
  assert_contains "$output" "$slot (home, feat/T5-sign-in-limits) has not landed: changes to tracked files: README.md"
  assert_equal "$(claude_actions)" ""
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
}

@test "a legacy task's --worktree must be a trusted slot, launched by the task, on a branch naming it" {
  local slot=${home_slots[1]}
  legacy_task "$slot" feat/T50-other-task
  run_bin -1 team-close T5 --worktree "$slot"
  assert_equal "$output" "team-close: $slot is on feat/T50-other-task, which does not name T5"

  git -C "${slot:?}" switch -q -c fix/T5-again
  run_bin -1 team-close T5 --worktree "$HOME/projects/home"
  assert_equal "$output" "team-close: $HOME/projects/home is not a trusted slot of any project in projects.toml"

  git -C "${home:?}" worktree add -q --no-track -b feat/T5-elsewhere "${home_slots[0]}" origin/main
  run_bin -1 team-close T5 --worktree "${home_slots[0]}"
  assert_equal "$output" "team-close: ${home_slots[0]} appears in none of T5's launch events"

  git -C "${slot:?}" switch -q --detach
  run_bin -1 team-close T5 --worktree "$slot"
  assert_equal "$output" "team-close: $slot is not on a branch, so it cannot be T5's"

  assert_equal "$(claude_actions)" ""
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  [[ ! -e $TEAM_HOME/tasks/T5 ]]
}

@test "refused in a worker session, whatever its role, before any read; --help and the coordinator are not" {
  worker_refused team-close "closes no task" T1
  worker_refused team-close "closes no task" T1 --keep-worktree --stop-busy
  AGENT_TEAM_ROLE=ops run_bin -0 team-close --help
  assert_equal "${lines[0]}" "$(sed -n '2s/^# //p' "$REPO_ROOT/bin/team-close")"
  AGENT_TEAM_ROLE=coordinator run_bin -2 team-close
  assert_contains "$output" "usage: team-close T<n>"
}

# Ticket worktrees (team-open --ticket), returned one at a time with --ticket and with the rest at
# the close.

# open_ticket <NN> [<task worktree>]: give T1's task worktree (default $wt, open_home_task's) a
# ticket NN and open its ticket worktree with the real team-open --ticket; sets twt (the ticket
# worktree) and tbranch (its branch).
open_ticket() {
  local task_wt=${2:-$wt}
  mkdir -p "$task_wt/.scratch/task/tickets"
  printf '# %s: t\n\nBlocked by: None\n' "$1" >"$task_wt/.scratch/task/tickets/$1-t.md"
  run_bin -0 team-open --task T1 --ticket "$1"
  twt=$(events worktree-added | jq -r --arg t "$1" 'select(.ticket == $t) | .worktree' | tail -n 1)
  tbranch=$(events worktree-added | jq -r --arg t "$1" 'select(.ticket == $t) | .branch' | tail -n 1)
}

# Commit a file in the worktree <wt>, pushing nothing: commit_in <wt> <file>
commit_in() {
  echo "$2" >"$1/$2"
  git -C "${1:?}" add "$2"
  git -C "${1:?}" commit -q -m "feat: $2"
}

# Fast-forward the task branch in its worktree (default $wt) to the ticket branch's head, as an
# integration does: integrate [<task worktree>]
integrate() {
  local task_wt=${1:-$wt}
  git -C "${task_wt:?}" merge -q --ff-only "$tbranch"
}

@test "--ticket stops the ticket's idle builder, archives, removes it, returns the slot and deletes its integrated branch" {
  open_home_task
  open_ticket 03
  assert_equal "$twt" "${home_slots[1]}"
  launch T1 builder 7c7c7c7c "$twt"
  sessions "$(session 4f2a9c1e T1-builder idle blocked)" "$(session 7c7c7c7c T1-builder-03 idle blocked)"
  mkdir -p "$twt/.scratch/task/build-notes"
  echo "note three" >"$twt/.scratch/task/build-notes/03.md"
  commit_in "$twt" three.txt
  integrate
  local head
  head=$(git -C "${twt:?}" rev-parse HEAD)
  # claude rm here leaves every job directory: the ticket builder's tmp is cleared, the task's
  # own builder's kept.
  job_dir 7c7c7c7c
  job_dir 4f2a9c1e

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  assert_contains "$stderr" "team-close: cleared the job tmp of 7c7c7c7c (2 MB), which claude rm left"
  assert_equal "$(job_tmp 7c7c7c7c)" ""
  [[ -f $HOME/.claude/jobs/7c7c7c7c/state.json ]]
  assert_equal "$(grep -cF "cleared the job tmp of 7c7c7c7c (2 MB; T1's ticket 03 is returned)" "$HOME/.local/state/agent-team/janitor/disk-$(date +%F).md")" 1
  assert_equal "$(job_tmp 4f2a9c1e)" "./big.bin
./build
./build/out.o"
  assert_equal "$(jq -c . <<<"$output")" "$(jq -cn --arg wt "$twt" '{task: "T1", ticket: "03", stopped: ["7c7c7c7c"],
    removed: ["7c7c7c7c"], archive: "tasks/T1/scratch--03", returned: $wt, branch: "feat/T1-work--03", branch_deleted: true,
    origin_branch: "none"}')"
  # Stopped before the archive, removed after it, both before the slot was returned; the task's
  # own builder is never touched.
  assert_equal "$(cat "$BATS_TEST_TMPDIR/order")" "stop 7c7c7c7c archive:0 worktrees:3
rm 7c7c7c7c archive:3 worktrees:3"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch--03" && find . -type f | sort)" "./build-notes/03.md
./spec.md
./tickets/03-t.md"
  [[ ! -e $twt ]]
  [[ -f $wt/.scratch/task/spec.md ]]
  assert_equal "$(git -C "${home:?}" worktree list | wc -l)" "2"
  assert_contains "$stderr" "team-close: deleted feat/T1-work--03 at ${head:0:8}, which feat/T1-work holds"
  run -1 git -C "${home:?}" show-ref -q --verify refs/heads/feat/T1-work--03
  git -C "${home:?}" show-ref -q --verify refs/heads/feat/T1-work

  assert_equal "$(events worktree-returned)" "$(jq -cn --arg wt "$twt" \
    '{task: "T1", event: "worktree-returned", project: "home", worktree: $wt, branch: "feat/T1-work--03", ticket: "03"}')"
  assert_equal "$(events closed)" ""
  check_passes_unchained
  run_bin -0 --separate-stderr team-state T1 --json
  assert_equal "$(jq -c '[.worktrees[] | select(.returned | not) | .worktree]' <<<"$output")" "$(jq -cn --arg wt "$wt" '[$wt]')"
}

@test "--ticket keeps a ticket branch the task branch does not hold, and says so" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  local head
  head=$(git -C "${twt:?}" rev-parse HEAD)

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  assert_equal "$(jq -c '[.stopped, .removed, .branch_deleted]' <<<"$output")" '[[],[],false]'
  assert_contains "$stderr" "team-close: kept feat/T1-work--03 at ${head:0:8}: the task branch does not hold it"
  assert_equal "$(git -C "${home:?}" rev-parse refs/heads/feat/T1-work--03)" "$head"
  [[ ! -e $twt ]]
  assert_equal "$(events worktree-returned | jq -r .ticket)" "03"
}

@test "--ticket waits for a busy builder, and returns the worktree once it is idle" {
  open_home_task
  open_ticket 03
  launch T1 builder 7c7c7c7c "$twt"
  sessions "$(session 7c7c7c7c T1-builder-03 busy)"
  stub_script claude <<'SH'
case $1 in
  agents)
    cat "$BATS_TEST_TMPDIR/sessions.json"
    jq -cn '[{id: "7c7c7c7c", sessionId: "7c7c7c7c-1111-4222-8333-444455556666", name: "T1-builder-03", status: "idle"}]' \
      >"$BATS_TEST_TMPDIR/sessions.json"
    ;;
  stop | rm) ;;
  *) exit 64 ;;
esac
SH

  # The close's own reads of the session list, after the open's (its room check's reading).
  local before
  before=$(stub_calls claude | jq -c 'select(.[0] == "agents")' | wc -l)
  TEAM_CLOSE_IDLE_SECONDS=10 run_bin -0 --separate-stderr team-close T1 --ticket 03
  assert_equal "$(jq -c .stopped <<<"$output")" '["7c7c7c7c"]'
  assert_equal "$(($(stub_calls claude | jq -c 'select(.[0] == "agents")' | wc -l) - before))" "2"
  [[ ! -e $twt ]]
}

@test "--ticket on a builder still busy after the wait is exit 75, returning nothing" {
  open_home_task
  open_ticket 03
  launch T1 builder 7c7c7c7c "$twt"
  sessions "$(session 7c7c7c7c T1-builder-03 busy)"
  remember_before

  TEAM_CLOSE_IDLE_SECONDS=0 run_bin -75 --separate-stderr team-close T1 --ticket 03
  assert_equal "$stderr" "team-close: T1-builder-03 7c7c7c7c is still busy; run this again once it is idle"
  assert_equal "$output" ""
  assert_equal "$(claude_actions)" ""
  [[ ! -e $TEAM_HOME/tasks/T1/scratch--03 ]]
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  [[ -d $twt ]]

  TEAM_CLOSE_IDLE_SECONDS=soon run_bin -2 team-close T1 --ticket 03
  assert_equal "$output" "team-close: TEAM_CLOSE_IDLE_SECONDS must be a whole number of seconds, got 'soon'"
}

@test "--ticket stops only the sessions launched in that worktree since it was given to the ticket" {
  open_home_task
  open_ticket 03
  launch T1 builder 7c7c7c7c "$twt"
  sessions "$(session 7c7c7c7c T1-builder-03 idle blocked)"
  run_bin -0 team-close T1 --ticket 03
  # The slot goes to ticket 04 next; ticket 03's builder, already removed, is not touched again.
  open_ticket 04
  assert_equal "$twt" "${home_slots[1]}"
  launch T1 builder 8d8d8d8d "$twt"
  sessions "$(session 8d8d8d8d T1-builder-04 idle blocked)" "$(session 4f2a9c1e T1-builder idle blocked)"
  rm -f "$BATS_TEST_TMPDIR/order"

  run_bin -0 --separate-stderr team-close T1 --ticket 04
  assert_equal "$(jq -c '[.stopped, .removed, .archive]' <<<"$output")" '[["8d8d8d8d"],["8d8d8d8d"],"tasks/T1/scratch--04"]'
  assert_equal "$(cut -d' ' -f1,2 "$BATS_TEST_TMPDIR/order")" "stop 8d8d8d8d
rm 8d8d8d8d"
}

@test "--ticket returns a treehouse slot through the project's return command" {
  run_bin -0 --separate-stderr team-open conv feature feat move "Move it"
  open_ticket 02 "${conv_slots[0]}"
  assert_equal "$twt" "${conv_slots[1]}"
  integrate "${conv_slots[0]}"

  run_bin -0 --separate-stderr team-close T1 --ticket 02
  assert_equal "$(jq -c '[.archive, .returned, .branch_deleted]' <<<"$output")" "$(jq -cn --arg wt "$twt" '["tasks/T1/scratch--02", $wt, true]')"
  run -1 git -C "${twt:?}" symbolic-ref -q HEAD
  [[ -d $twt/.scratch/task && -z $(ls -A "$twt/.scratch/task") ]]
  assert_equal "$(stub_calls th-return.sh)" "$(jq -cn --arg cwd "$conv" --arg wt "$twt" '{cwd: $cwd, args: [$wt]}')"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/free")" "$twt"
  run -1 git -C "${conv:?}" show-ref -q --verify refs/heads/feat/T1-move--02
  assert_equal "$(events worktree-returned)" "$(jq -cn --arg wt "$twt" \
    '{task: "T1", event: "worktree-returned", project: "conv", worktree: $wt, branch: "feat/T1-move--02", ticket: "02"}')"
}

@test "--ticket takes down the ticket worktree's stack before the archive" {
  home_stack
  docker_stub "${home_slots[1]}"
  open_home_task
  open_ticket 03
  run_bin -0 team-stack up --worktree "$twt" --no-seed
  stack_exists stackfix-2

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  assert_contains "$stderr" "team-stack: stackfix-2 is removed, its logs in $twt/.scratch/task/stack-logs"
  stack_gone stackfix-2
  [[ ! -e $TEAM_HOME/tasks/T1/scratch--03/stack-logs ]]
}

@test "--ticket refuses a ticket worktree with uncommitted work, naming it, and changes nothing" {
  open_home_task
  open_ticket 03
  launch T1 builder 7c7c7c7c "$twt"
  sessions "$(session 7c7c7c7c T1-builder-03 idle blocked)"
  echo changed >>"$twt/README.md"
  echo new >"$twt/new.txt"
  echo ignored >"$twt/.env"
  remember_before

  run_bin -1 team-close T1 --ticket 03
  assert_equal "$output" "team-close: T1's ticket 03 worktree $twt has changes to tracked files: README.md; untracked files: new.txt, so nothing was returned"
  assert_equal "$(claude_actions)" ""
  [[ ! -e $TEAM_HOME/tasks/T1/scratch--03 ]]
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  assert_equal "$(home_worktrees)" "$(cat "$BATS_TEST_TMPDIR/worktrees.before")"
}

@test "--ticket refuses a ticket worktree whose .git file names another git directory, and changes nothing" {
  open_home_task
  open_ticket 03
  launch T1 builder 7c7c7c7c "$twt"
  sessions "$(session 7c7c7c7c T1-builder-03 idle blocked)"
  commit_in "$twt" ticket.txt
  integrate
  redirect_live "$twt"
  remember_before

  run_bin -1 team-close T1 --ticket 03
  assert_equal "$output" "team-close: T1's ticket 03 worktree $twt cannot be returned: $(redirected_reason "$twt")"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  assert_equal "$(claude_actions)" ""
  [[ ! -e $TEAM_HOME/tasks/T1/scratch--03 ]]
  cmp "$TEAM_HOME/ledger.jsonl" "$BATS_TEST_TMPDIR/ledger.before"
  assert_equal "$(home_worktrees)" "$(cat "$BATS_TEST_TMPDIR/worktrees.before")"
}

@test "--ticket refuses a task with no open worktree of the ticket, a closed or legacy task, and a malformed command line" {
  open_home_task
  run_bin -1 team-close T1 --ticket 03
  assert_equal "$output" "team-close: T1 has no open worktree of ticket 03"
  open_ticket 03
  run_bin -0 team-close T1 --ticket 03
  run_bin -1 team-close T1 --ticket 03
  assert_equal "$output" "team-close: T1 has no open worktree of ticket 03"

  ledger_line '{ts: "2026-10-22T01:00:00Z", task: "T5", event: "launch", role: "builder", session: "5e5e5e5e", toolkits: []}'
  run_bin -1 team-close T5 --ticket 03
  assert_equal "$output" "team-close: T5 is not open: the ledger has no opened event for it"
  run_bin -1 team-close T9 --ticket 03
  assert_equal "$output" "team-close: unknown task T9: the ledger has no events for it"

  local bad
  for bad in "--ticket" "--ticket 3" "--ticket 003" "--ticket ab" "--ticket 03 --keep-worktree" \
    "--ticket 03 --stop-busy" "--ticket 03 --worktree x" "--ticket 03 --drop gone" "--drop" \
    "--drop -x" "--drop a --drop b"; do
    # shellcheck disable=SC2086
    run_bin -2 team-close T1 $bad
    assert_contains "$output" "usage: team-close T<n>"
  done

  delivered 03
  run_bin -0 team-close T1
  run_bin -1 team-close T1 --ticket 03
  assert_equal "$output" "team-close: T1 is already closed"
}

@test "the close returns an integrated ticket worktree with the task's and deletes its branch" {
  open_home_task
  open_ticket 03
  launch T1 builder 7c7c7c7c "$twt"
  commit_in "$twt" three.txt
  integrate
  git -C "${wt:?}" push -q origin HEAD
  local head
  head=$(git -C "${twt:?}" rev-parse HEAD)

  delivered 03
  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c '[.archive, .returned, .kept]' <<<"$output")" "$(jq -cn --arg wt "$wt" --arg twt "$twt" \
    '[["tasks/T1/scratch", "tasks/T1/scratch--03"], [$wt, $twt], []]')"
  [[ ! -e $wt && ! -e $twt ]]
  assert_contains "$stderr" "team-close: deleted feat/T1-work--03 at ${head:0:8}, which feat/T1-work holds"
  run -1 git -C "${home:?}" show-ref -q --verify refs/heads/feat/T1-work--03
  assert_equal "$(events worktree-returned)" "$(jq -cn --arg wt "$wt" --arg twt "$twt" \
    '{task: "T1", event: "worktree-returned", project: "home", worktree: $wt, branch: "feat/T1-work"},
     {task: "T1", event: "worktree-returned", project: "home", worktree: $twt, branch: "feat/T1-work--03", ticket: "03"}' | jq -c .)"
  [[ -f $TEAM_HOME/tasks/T1/scratch--03/tickets/03-t.md ]]
  check_passes_unchained
}

@test "the close counts a ticket head a squash-merged PR of the task branch holds as landed" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  integrate
  commit_in "$wt" after.txt
  git -C "${wt:?}" push -q origin HEAD
  squash_merge "$wt" feat/T1-work
  stub_reply gh "$(jq -cn --arg head "$(git -C "${wt:?}" rev-parse HEAD)" '[{number: 7, headRefOid: $head}]')"

  delivered 03
  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .returned <<<"$output")" "$(jq -cn --arg wt "$wt" --arg twt "$twt" '[$wt, $twt]')"
  # Each landed check (before and after the stop) asks for the task branch's merged PRs alone.
  assert_equal "$(stub_calls gh | jq -r '.[5]' | sort -u)" "feat/T1-work"
}

@test "the close refuses an unintegrated ticket worktree, and --keep-worktree keeps it with its branch" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  work_and_push "$wt" feature.txt
  stub_reply gh '[]'
  delivered 03

  run_bin -1 team-close T1
  assert_contains "$output" "  $twt (home, feat/T1-work--03) has not landed: head $(git -C "${twt:?}" rev-parse --short=7 HEAD) is on no branch of origin (1 commit not pushed) and no merged PR of feat/T1-work holds it"
  assert_unchanged

  run_bin -0 --separate-stderr team-close T1 --keep-worktree
  assert_equal "$(jq -c '[.returned, .kept]' <<<"$output")" "$(jq -cn --arg wt "$wt" --arg twt "$twt" '[[$wt], [$twt]]')"
  [[ -d $twt ]]
  git -C "${home:?}" show-ref -q --verify refs/heads/feat/T1-work--03
  [[ $stderr != *"feat/T1-work--03 at"* ]]
  assert_equal "$(events worktree-returned | jq -r .worktree)" "$wt"
}

@test "--ticket catches a file its builder wrote as it was stopped, and is half returned" {
  open_home_task
  open_ticket 03
  launch T1 builder 7c7c7c7c "$twt"
  sessions "$(session 7c7c7c7c T1-builder-03 idle blocked)"
  export TICKET_LATE_IN=$twt
  stub_script claude <<'SH'
case $1 in
  agents) cat "$BATS_TEST_TMPDIR/sessions.json" ;;
  stop) echo late >"$TICKET_LATE_IN/late.txt" ;;
  rm) ;;
  *) exit 64 ;;
esac
SH

  run_bin -1 --separate-stderr team-close T1 --ticket 03
  assert_equal "$stderr" "team-close: T1's ticket 03 worktree $twt has untracked files: late.txt since its sessions were stopped, so it was not returned
team-close: T1's ticket 03 worktree $twt is half returned; fix the cause above and run team-close T1 --ticket 03 again"
  [[ -d $twt && ! -e $TEAM_HOME/tasks/T1/scratch--03 ]]
  assert_equal "$(events worktree-returned)" ""
}

@test "--ticket deletes its ticket's wip ref on the team home's origin and in the primary checkout, and no other" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  integrate
  local ref
  # team-checkpoint's snapshots of the task worktree and two ticket worktrees, and team-open
  # --resume's copies of them in the primary checkout.
  for ref in wip/home/T1 wip/home/T1--02 wip/home/T1--03; do
    git -C "${wt:?}" push -q "$team_origin" "HEAD:refs/heads/$ref"
    git -C "${home:?}" update-ref "refs/remotes/team-home/$ref" "$(git -C "${wt:?}" rev-parse HEAD)"
  done

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  [[ $stderr != *"cannot delete"* ]]
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T1
refs/heads/wip/home/T1--02"
  assert_equal "$(git -C "${home:?}" for-each-ref --format='%(refname)' refs/remotes/team-home/)" "refs/remotes/team-home/wip/home/T1
refs/remotes/team-home/wip/home/T1--02"
}

@test "--ticket with the team home's origin unreachable says so in one line and still returns the worktree" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  integrate
  git -C "${wt:?}" push -q "$team_origin" HEAD:refs/heads/wip/home/T1--03
  mv "$team_origin" "$team_origin.away"

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  mv "$team_origin.away" "$team_origin"
  assert_equal "$(grep -c 'wip/home/T1--03' <<<"$stderr")" 1
  assert_contains "$stderr" "team-close: cannot delete wip/home/T1--03 on the team home's origin ("
  assert_contains "$stderr" "delete it by hand: git -C $TEAM_HOME push origin --delete wip/home/T1--03"
  [[ ! -e $twt ]]
  assert_equal "$(jq -r .returned <<<"$output")" "$twt"
  assert_equal "$(events worktree-returned | jq -r .ticket)" "03"
}

@test "the close deletes every wip/<project>/T<n>--NN origin lists beside wip/<project>/T<n>, and no other task's" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  integrate
  git -C "${wt:?}" push -q origin HEAD
  run_bin -0 team-close T1 --ticket 03
  local ref
  # Ticket 03's ref left behind (its return could not reach origin), ticket 05's whose worktree was
  # returned on another machine, and T10's and T1's of another project, which stay.
  for ref in wip/home/T1 wip/home/T1--03 wip/home/T1--05 wip/home/T10 wip/home/T10--03 wip/conv/T1--03; do
    git -C "${wt:?}" push -q "$team_origin" "HEAD:refs/heads/$ref"
  done
  git -C "${home:?}" update-ref refs/remotes/team-home/wip/home/T1--05 "$(git -C "${wt:?}" rev-parse HEAD)"
  git -C "${home:?}" update-ref refs/remotes/team-home/wip/home/T10--03 "$(git -C "${wt:?}" rev-parse HEAD)"

  delivered 03
  run_bin -0 --separate-stderr team-close T1
  [[ $stderr != *"cannot delete"* ]]
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/conv/T1--03
refs/heads/wip/home/T10
refs/heads/wip/home/T10--03"
  assert_equal "$(git -C "${home:?}" for-each-ref --format='%(refname)' refs/remotes/team-home/)" "refs/remotes/team-home/wip/home/T10--03"
}

# A ticket branch on the project's origin, where its builder pushed it for CI's run: deleted there
# once the task branch holds it, on a real bare origin (one with no pre-push hook of the team's).

# The branches of home's origin, one name per line.
origin_branches() {
  git -C "$(git -C "${home:?}" remote get-url origin)" for-each-ref --format='%(refname:short)' refs/heads/
}

# Push the ticket branch of the ticket worktree $twt to origin, as its builder does for CI's run.
push_ticket() {
  git -C "${twt:?}" push -q origin "$tbranch"
}

@test "--ticket deletes origin's ticket branch once the task branch holds it, and says deleted" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  push_ticket
  integrate
  local head
  head=$(git -C "${twt:?}" rev-parse HEAD)
  assert_contains "$(origin_branches)" "feat/T1-work--03"

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  assert_equal "$(jq -c '[.branch, .branch_deleted, .origin_branch]' <<<"$output")" '["feat/T1-work--03",true,"deleted"]'
  assert_contains "$stderr" "team-close: deleted origin's feat/T1-work--03 at ${head:0:8}, which feat/T1-work holds"
  assert_equal "$(origin_branches)" "main"
  [[ ! -e $twt ]]
}

@test "--ticket keeps origin's ticket branch the task branch does not hold, with the command that deletes it" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  push_ticket
  local head
  head=$(git -C "${twt:?}" rev-parse HEAD)

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  assert_equal "$(jq -c '[.branch_deleted, .origin_branch]' <<<"$output")" '[false,"kept"]'
  assert_contains "$stderr" "team-close: kept origin's feat/T1-work--03 at ${head:0:8}: the task branch does not hold it; delete it by hand: git -C $home push origin --delete feat/T1-work--03"
  assert_equal "$(git -C "${home:?}" ls-remote origin refs/heads/feat/T1-work--03 | cut -f1)" "$head"
  [[ ! -e $twt ]]
}

@test "--ticket keeps origin's ticket branch whose tip is no commit here, fetching nothing to decide" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  push_ticket
  integrate
  # Another machine's builder pushed one more commit to origin's ticket branch.
  local other=$BATS_TEST_TMPDIR/other tip
  git clone -q --branch feat/T1-work--03 "$(git -C "${home:?}" remote get-url origin)" "$other"
  commit_in "$other" elsewhere.txt
  git -C "${other:?}" push -q origin HEAD
  tip=$(git -C "${other:?}" rev-parse HEAD)

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  assert_equal "$(jq -c '[.branch_deleted, .origin_branch]' <<<"$output")" '[true,"kept"]'
  assert_contains "$stderr" "team-close: kept origin's feat/T1-work--03 at ${tip:0:8}: $home has no such commit, so the task branch is not known to hold it; delete it by hand: git -C $home push origin --delete feat/T1-work--03"
  assert_equal "$(git -C "${home:?}" ls-remote origin refs/heads/feat/T1-work--03 | cut -f1)" "$tip"
  run ! git -C "${home:?}" cat-file -e "$tip^{commit}"
}

@test "--ticket with the project's origin unreachable says so in one line, unread, and still returns the worktree" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  push_ticket
  integrate
  local origin
  origin=$(git -C "${home:?}" remote get-url origin)
  mv "$origin" "$origin.away"

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  mv "$origin.away" "$origin"
  assert_equal "$(jq -c '[.returned, .branch_deleted, .origin_branch]' <<<"$output")" "$(jq -cn --arg wt "$twt" '[$wt, true, "unread"]')"
  assert_equal "$(grep -c "origin's feat/T1-work--03" <<<"$stderr")" 1
  assert_contains "$stderr" "team-close: cannot read origin's feat/T1-work--03 ("
  assert_contains "$stderr" "delete it by hand if origin has it: git -C $home push origin --delete feat/T1-work--03"
  [[ ! -e $twt ]]
  assert_contains "$(origin_branches)" "feat/T1-work--03"
  assert_equal "$(events worktree-returned | jq -r .ticket)" "03"
}

@test "--ticket whose delete origin refuses says so in one line with the command, unread, and fails nothing" {
  open_home_task
  open_ticket 03
  commit_in "$twt" three.txt
  push_ticket
  integrate
  local origin
  origin=$(git -C "${home:?}" remote get-url origin)
  printf '#!/bin/sh\necho "deletes are off" >&2\nexit 1\n' >"$origin/hooks/pre-receive"
  chmod +x "$origin/hooks/pre-receive"

  run_bin -0 --separate-stderr team-close T1 --ticket 03
  assert_equal "$(jq -c '[.branch_deleted, .origin_branch]' <<<"$output")" '[true,"unread"]'
  assert_equal "$(grep -c "origin's feat/T1-work--03" <<<"$stderr")" 1
  assert_contains "$stderr" "team-close: cannot delete origin's feat/T1-work--03 ("
  assert_contains "$stderr" "delete it by hand: git -C $home push origin --delete feat/T1-work--03"
  assert_contains "$(origin_branches)" "feat/T1-work--03"
  [[ ! -e $twt ]]
}

@test "the close deletes each held ticket branch origin still lists, once, and keeps and names the rest" {
  open_home_task
  local origin head3 head4 head5 head6
  origin=$(git -C "${home:?}" remote get-url origin)
  # Ticket 03: pushed and integrated, its worktree still open at the close.
  open_ticket 03
  local twt3=$twt
  commit_in "$twt" three.txt
  push_ticket
  integrate
  head3=$(git -C "${twt:?}" rev-parse HEAD)
  # Ticket 04: pushed, never integrated, its worktree returned earlier, its branch kept on origin.
  open_ticket 04
  commit_in "$twt" four.txt
  push_ticket
  head4=$(git -C "${twt:?}" rev-parse HEAD)
  run_bin -0 team-close T1 --ticket 04
  # Ticket 05: pushed and integrated, returned while origin refused the delete.
  open_ticket 05
  commit_in "$twt" five.txt
  push_ticket
  integrate
  head5=$(git -C "${twt:?}" rev-parse HEAD)
  printf '#!/bin/sh\nexit 1\n' >"$origin/hooks/pre-receive"
  chmod +x "$origin/hooks/pre-receive"
  run_bin -0 --separate-stderr team-close T1 --ticket 05
  assert_equal "$(jq -r .origin_branch <<<"$output")" "unread"
  rm "$origin/hooks/pre-receive"
  # Ticket 06, integrated on another machine: origin's task branch holds it, this one's does not.
  git -C "${home:?}" push -q origin "$head5:refs/heads/feat/T1-work"
  local other=$BATS_TEST_TMPDIR/other
  git clone -q --branch feat/T1-work "$origin" "$other"
  commit_in "$other" six.txt
  head6=$(git -C "${other:?}" rev-parse HEAD)
  git -C "${other:?}" push -q origin HEAD HEAD:refs/heads/feat/T1-work--06
  # Another task's ticket branch, and names that are no ticket branch of T1's, which stay.
  git -C "${home:?}" push -q origin "$head3:refs/heads/feat/T10-work--03" "$head3:refs/heads/feat/T1-work--033" \
    "$head3:refs/heads/feat/T1-work--x"

  delivered 03 04 05
  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(jq -c .returned <<<"$output")" "$(jq -cn --arg wt "$wt" --arg twt "$twt3" '[$wt, $twt]')"
  assert_equal "$(grep "origin's" <<<"$stderr")" "team-close: deleted origin's feat/T1-work--03 at ${head3:0:8}, which feat/T1-work holds
team-close: kept origin's feat/T1-work--04 at ${head4:0:8}: the task branch does not hold it; delete it by hand: git -C $home push origin --delete feat/T1-work--04
team-close: deleted origin's feat/T1-work--05 at ${head5:0:8}, which feat/T1-work holds
team-close: deleted origin's feat/T1-work--06 at ${head6:0:8}, which origin's feat/T1-work holds"
  assert_equal "$(origin_branches)" "feat/T1-work
feat/T1-work--033
feat/T1-work--04
feat/T1-work--x
feat/T10-work--03
main"
  assert_equal "$(events closed | jq -c .returned)" "$(jq -cn --arg wt "$wt" --arg twt "$twt3" '[$wt, $twt]')"
  check_passes_unchained
}

@test "the close proposes each queue item a ticket worktree returned before left in its archive, naming a link" {
  open_home_task
  open_ticket 03
  mkdir -p "$twt/.scratch/task/queue-items"
  printf -- '---\nsummary: drop the stale cache\nproject: home\npriority: 2\nsize: M\n---\n# Drop the stale cache\n' \
    >"$twt/.scratch/task/queue-items/x.md"
  commit_in "$twt" three.txt
  integrate
  run_bin -0 --separate-stderr team-close T1 --ticket 03
  [[ -f $TEAM_HOME/tasks/T1/scratch--03/queue-items/x.md ]]
  printf -- 'fixture-secret-line\n' >"$BATS_TEST_TMPDIR/outside.md"
  ln -s "$BATS_TEST_TMPDIR/outside.md" "$TEAM_HOME/tasks/T1/scratch--03/queue-items/linked.md"
  work_and_push "$wt" feature.txt

  delivered 03
  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: proposed home-t1-item-x"
  assert_contains "$stderr" "team-close: left out queue-items/linked.md of $TEAM_HOME/tasks/T1/scratch--03: queue-items/linked.md is a link, so no queue item of it is proposed"
  [[ $stderr != *fixture-secret-line* ]]
  assert_equal "$(jq -c 'select(.event == "proposal-proposed") | {proposal, summary, priority, size, from}' "$TEAM_HOME/ledger.jsonl")" \
    '{"proposal":"home-t1-item-x","summary":"drop the stale cache","priority":2,"size":"M","from":["T1"]}'
}

@test "the close with no ticket branch on origin says nothing of origin's" {
  open_home_task
  work_and_push "$wt" feature.txt
  run_bin -0 --separate-stderr team-close T1
  [[ $stderr != *"origin's"* ]]
}

@test "the close whose origin cannot be read says so in one line with the command, and still closes" {
  open_home_task
  commit_in "$wt" feature.txt
  local origin
  origin=$(git -C "${home:?}" remote get-url origin)
  mv "$origin" "$origin.away"

  run_bin -0 --separate-stderr team-close T1 --keep-worktree
  mv "$origin.away" "$origin"
  assert_equal "$(grep -c "origin's ticket branches" <<<"$stderr")" 1
  assert_contains "$stderr" "team-close: cannot read origin's ticket branches of feat/T1-work ("
  assert_contains "$stderr" "delete them by hand: git -C $home push origin --delete <each feat/T1-work--NN that git -C $home ls-remote origin 'refs/heads/feat/T1-work--*' lists>"
  assert_equal "$(events closed | jq -c .kept)" "$(jq -cn --arg wt "$wt" '[$wt]')"
}

# Task T1 (team-open's, on the git pool), whose thread team-open opened (1563000000000000001, the
# setup's Discord answer) last had a message <seconds> ago and whose interview thread last had one
# <seconds> ago, on the fake Discord of helpers/discord-threads:
# threaded_task <thread's seconds ago> <interview's seconds ago>
threaded_task() {
  run_bin -0 team-open home feature feat work "Do the work"
  ledger_line '{ts: "2026-10-22T02:01:00Z", task: "T1", event: "interview-conversation", conversation: "1563000000000000702"}'
  threads_discord
  thread 1563000000000000001 "$COORDINATOR" "T1 · home · Do the work" "$1"
  thread 1563000000000000702 "$INTERVIEW" "T1 · home · Do the work" "$2"
}

@test "a close names the task's threads on closed, archives each the rule allows and leaves the rest to the heartbeat" {
  threaded_task 172800 7200
  run_bin -0 --separate-stderr team-close T1
  assert_equal "$(events closed | jq -c .conversations)" '[{"door":"discord","id":"1563000000000000001"},{"door":"discord","id":"1563000000000000702"}]'
  assert_contains "$stderr" "team-close: archived T1's thread 1563000000000000001"
  assert_contains "$stderr" "team-close: keeps T1's interview thread 1563000000000000702 in view: its last message is 2 h old, under a day; the heartbeat archives it once the rule allows (team-thread archive)"
  assert_equal "$(archived_threads)" "1563000000000000001"
  check_passes_unchained

  # The heartbeat's pass finds the one kept, still under a day: nothing more is archived.
  run_bin -0 team-thread archive
  assert_equal "$output" ""
}

# The test says the inbox's answer itself, which holds a reply owed of the task.
@test "a close keeps a thread in view while the inbox holds a reply owed of the task" {
  threaded_task 172800 172800
  waiting '[]' '[{"task": "T1", "line": "-# Owed you: T1 the closing summary, mine to send <#1563000000000000999>"}]'
  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: keeps T1's thread 1563000000000000001 in view: a reply owed to Daniel in waiting.md is of it; the heartbeat archives it once the rule allows (team-thread archive)"
  assert_contains "$stderr" "team-close: keeps T1's interview thread 1563000000000000702 in view: a reply owed to Daniel in waiting.md is of it;"
  assert_equal "$(archived_threads)" ""
}

@test "a close keeps its threads in view without a token, closing all the same" {
  threaded_task 172800 172800
  : >"$HOME/.claude/channels/discord/.env"
  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: keeps T1's thread 1563000000000000001 in view: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env; the heartbeat archives it once the rule allows (team-thread archive)"
  assert_equal "$(events closed | jq -r .event)" "closed"
  assert_equal "$(archived_threads)" ""
}

@test "a close keeps a thread Discord cannot read in view and archives the rest" {
  threaded_task 172800 172800
  rm "$DISCORD_DIR/channel-1563000000000000702.json"
  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: archived T1's thread 1563000000000000001"
  assert_contains "$stderr" "team-close: keeps T1's interview thread 1563000000000000702 in view: Discord could not be read: curl: (22) The requested URL returned error: 404; the heartbeat archives it once the rule allows (team-thread archive)"
}

@test "a close whose inbox cannot be read, or whose rules last failed, archives no thread" {
  threaded_task 172800 172800
  waiting_unread --stale "inbox-rules: no ledger"
  run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: keeps T1's thread 1563000000000000001 in view: what waits on Daniel may have changed since the list was kept: the derived items are as of 2026-11-15T12:00:00Z: inbox-rules: no ledger; the heartbeat archives it once the rule allows (team-thread archive)"
  assert_equal "$(events closed | jq -r .event)" "closed"
  assert_equal "$(archived_threads)" ""
}

@test "a fenced machine's close appends nothing and stops half closed, archiving no thread" {
  threaded_task 172800 172800
  local state=$HOME/.local/state/agent-team
  mkdir -p "$state"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$state/fenced"
  run_bin -1 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: home-pc is fenced since 2026-10-22T14:00:00Z: teamd appends nothing until a take clears the fence
team-close: T1 is half closed; fix the cause above and run team-close T1 again"
  assert_equal "$(events closed)" ""
  assert_equal "$(archived_threads)" ""
}

@test "a machine fenced once its close is logged archives no thread" {
  threaded_task 172800 172800
  local state=$HOME/.local/state/agent-team
  mkdir -p "$state"
  # The heartbeat's fence, set just after teamd appends closed.
  cat >"$BATS_TEST_TMPDIR/teamd-then-fence" <<SCRIPT
#!/usr/bin/env bash
set -euo pipefail
event=\$(cat)
"$TEAM_TEAMD" "\$@" <<<"\$event"
[[ \$event != *'"event":"closed"'* ]] || cp "$BATS_TEST_TMPDIR/fence" "$state/fenced"
SCRIPT
  chmod +x "$BATS_TEST_TMPDIR/teamd-then-fence"
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$BATS_TEST_TMPDIR/fence"
  TEAM_TEAMD=$BATS_TEST_TMPDIR/teamd-then-fence run_bin -0 --separate-stderr team-close T1
  assert_contains "$stderr" "team-close: keeps T1's thread 1563000000000000001 in view: home-pc is fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2): a fenced machine archives no thread; the coordinator on the holder does."
  assert_equal "$(events closed | jq -r .event)" closed
  assert_equal "$(archived_threads)" ""
}
