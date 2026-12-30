#!/usr/bin/env bats
# team-checkpoint: on the lease holder, each open task's task directories archived into the team
# home, each worktree's work (a snapshot of its uncommitted changes, or its head) pushed as
# wip/<project>/T<n> to the team home's origin, never the project's, and the records committed and
# pushed on the team home's dev.
# Two git-pool projects, home and site, on bare origins; home-pc holds the lease on the team
# home's bare origin.

load helpers/common

setup() {
  sandbox
  home=$(make_repo home)
  site=$(make_repo site)
  ignore_scratch "$home"
  ignore_scratch "$site"
  home_origin=$BATS_TEST_TMPDIR/origin/home.git site_origin=$BATS_TEST_TMPDIR/origin/site.git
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
slots = ["slots/home/1", "slots/home/2", "slots/home/3", "slots/home/4"]

[site]
repo = "owner/site"
path = "projects/site"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[site.pool]
provider = "git"
slots = ["slots/site/1"]
TOML
  # The content scanner's values files for this registry, so a thread's name gets past the scan.
  scan_values_empty
  printf 'ledger.jsonl.lock\n' >"$TEAM_HOME/.gitignore"
  team_origin=$(hold_lease home-pc)
  stub_reply curl '{"id":"1563000000000000001"}'
  # The task's thread opens through the door on the stub Discord, as 1563000000000000001 and on.
  discord_stub 1563000000000000001
  state=$HOME/.local/state/agent-team
}

# Commit and push a .gitignore with .scratch/ and .env in the primary checkout <path>.
ignore_scratch() {
  printf '.scratch/\n.env\n' >"$1/.gitignore"
  git -C "${1:?}" add .gitignore
  git -C "${1:?}" commit -q -m "chore: ignore scratch"
  git -C "${1:?}" push -q origin main
}

# Every git push from here on is logged to $STUB_CALLS/git-push.log, one line per push.
log_pushes() {
  local real_git
  real_git=$(command -v git)
  cat >"$BATS_TEST_TMPDIR/stubs/git" <<EOF
#!/usr/bin/env bash
args=("\$@")
while [[ \${args[0]:-} == -* ]]; do
  case \${args[0]} in -C | -c) args=("\${args[@]:2}") ;; *) args=("\${args[@]:1}") ;; esac
done
[[ \${args[0]:-} != push ]] || echo "\$PWD \$*" >>"$STUB_CALLS/git-push.log"
exec "$real_git" "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/stubs/git"
}

# A pre-push hook that refuses, says so on stdout and stderr, and leaves the marker
# $BATS_TEST_TMPDIR/<name>.ran: refusing_hook <name>
refusing_hook() {
  printf '#!/bin/sh\ntouch "%s/%s.ran"\necho "HOOK SAYS NO on stdout"\necho "HOOK SAYS NO on stderr" >&2\nexit 1\n' \
    "$BATS_TEST_TMPDIR" "$1"
}

# Everything a checkpoint must leave as it was in the worktree <wt>: its index's bytes, files,
# staged changes, index entries, stash, branch and head, all read without optional locks.
worktree_state() {
  local wt=$1
  sha256sum "$(git -C "${wt:?}" rev-parse --path-format=absolute --git-path index)" | cut -d' ' -f1
  (cd "$wt" && find . -type f -not -path './.git/*' -print0 | sort -z | xargs -0 sha256sum)
  git --no-optional-locks -C "${wt:?}" diff --cached
  git --no-optional-locks -C "${wt:?}" ls-files -s
  git --no-optional-locks -C "${wt:?}" stash list
  git --no-optional-locks -C "${wt:?}" symbolic-ref HEAD
  git --no-optional-locks -C "${wt:?}" rev-parse HEAD
}

# The commit at the tip of the team home's dev on its origin.
team_tip() {
  git -C "${team_origin:?}" rev-parse dev
}

# The files the commit <rev> of the team home's origin changes, one per line.
changed_in() {
  git -C "${team_origin:?}" diff-tree -r --no-commit-id --name-only "$1"
}

@test "one checkpoint pushes the ledger first, archives the scratch, pushes the worktree's changes as wip/home/T1 to the team home's origin and commits the rest of the records" {
  run_bin -0 team-open home feature feat work "Do the work"
  local wt=$HOME/slots/home/1 head before
  echo "stashed" >>"$wt/README.md"
  git -C "${wt:?}" stash -q
  echo "spec" >"$wt/.scratch/task/spec.md"
  echo "edited" >>"$wt/README.md"
  echo "staged" >"$wt/staged.txt"
  git -C "${wt:?}" add staged.txt
  echo "new" >"$wt/new.txt"
  echo "SECRET=1" >"$wt/.env"
  head=$(git -C "${wt:?}" rev-parse HEAD)
  before=$(worktree_state "$wt")
  records_over_https
  # Daniel's level, which holds across restarts and handoffs.
  echo '{"ts":"2026-11-01T14:05:00Z","mode":"manual","level":"minor","by":"Daniel","machine":"home-pc"}' >"$TEAM_HOME/level.jsonl"
  # The coordinator's launch, which claude-coordinator logs, a session of no task.
  echo '{"ts":"2026-11-01T14:06:00Z","machine":"home-pc","name":"coordinator","category":"coordinator","model":"opus","model_from":"config","effort":"high","effort_from":"config","id":"7c3e9a10"}' >"$TEAM_HOME/sessions.jsonl"

  run_bin -0 --separate-stderr team-checkpoint
  local snap
  snap=$(git -C "${team_origin:?}" rev-parse wip/home/T1)
  assert_equal "$output" "team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD^) chore: checkpoint ledger and pushed dev
T1 home: archived .scratch/task to tasks/T1/scratch
T1 home: pushed wip/home/T1 ${snap:0:7} (uncommitted changes on ${head:0:7})
usage: read 0 of 0 transcripts; no day file changed
team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD) chore: checkpoint and pushed dev
lease: home-pc anchored the lease at line $(lease_json | jq .anchor.lines), epoch 1"
  assert_equal "$stderr" ""
  # Each call to the team home's origin, the wip ref's read and push and the lease's among them,
  # takes the records login.
  assert_equal "$(records_logins)" "ls-remote records-login lease
ls-remote records-login wip
push records-login dev
push records-login lease
push records-login wip"

  # The worktree is untouched, its stash included.
  assert_equal "$(worktree_state "$wt")" "$before"
  assert_equal "$(git -C "${wt:?}" stash list | wc -l)" 1

  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "spec"

  # The snapshot: the tracked edit, the staged and the untracked file, on the worktree's head;
  # never ignored files or the task directory.
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1^)" "$head"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:README.md)" "home
edited"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:staged.txt)" "staged"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:new.txt)" "new"
  run -128 git -C "${team_origin:?}" cat-file -e wip/home/T1:.env
  run -128 git -C "${team_origin:?}" cat-file -e wip/home/T1:.scratch/task/spec.md
  [[ $(git -C "${team_origin:?}" log -1 --format=%s wip/home/T1) =~ ^"wip: T1 checkpoint on home-pc at "[0-9T:-]+Z$ ]]
  # Only that one ref is new on the team home's origin, and nothing is new on the project's.
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)')" "refs/heads/dev
refs/heads/lease
refs/heads/wip/home/T1"
  assert_equal "$(git -C "${home_origin:?}" for-each-ref --format='%(refname)')" "refs/heads/main"

  # The team home: the ledger files alone, the sessions' log among them, then the rest of the
  # records, the plan team-open wrote among them, both pushed.
  assert_equal "$(team_tip)" "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${team_origin:?}" log -2 --format=%s dev)" "chore: checkpoint
chore: checkpoint ledger"
  assert_equal "$(changed_in dev^)" "ledger.jsonl
level.jsonl
sessions.jsonl"
  assert_equal "$(changed_in dev)" "tasks/T1/plan.md
tasks/T1/scratch/spec.md"
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain)" ""
  [[ -f $state/last-checkpoint ]]
}

@test "a checkpoint whose records login goes missing fails its push, names that file and asks no other login; the next, the file back, pushes the commits left" {
  records_over_https
  local before token_file=$HOME/.config/agent-team/records-token hook=$TEAM_HOME/.git/hooks/post-commit
  before=$(team_tip)
  echo '{"ts":"2026-11-01T14:05:00Z","mode":"manual","level":"minor","by":"Daniel","machine":"home-pc"}' >"$TEAM_HOME/level.jsonl"

  # Gone once the lease is checked: the commit is made, and its push has no login.
  printf '#!/bin/sh\nrm -f "%s"\n' "$token_file" >"$hook"
  chmod +x "$hook"
  run_bin -1 --separate-stderr team-checkpoint
  rm "$hook"
  local no_login="records login: ~/.config/agent-team/records-token holds no fine-grained token"
  assert_contains "$stderr" "committed $(git -C "${TEAM_HOME:?}" log -1 --format=%h) chore: checkpoint ledger; cannot push dev: $no_login"
  assert_equal "$(records_logins)" "ls-remote records-login lease
push none dev"
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(team_tip)" "$before"

  # Gone from the start: origin cannot be asked for the lease, which is a refused login (exit 1),
  # not an unreachable origin (exit 75), and nothing changes.
  local head
  head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  rm "$STUB_CALLS/records-logins"
  run_bin -1 --separate-stderr team-checkpoint --force
  assert_contains "$stderr" "the records login was refused (git ls-remote: $no_login); nothing changed; team-doctor names what to fix"
  assert_equal "$(records_logins)" "ls-remote none lease"
  assert_equal "$(stub_calls gh)" ""
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"

  records_login_on
  rm "$STUB_CALLS/records-logins"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$(records_logins)" "ls-remote records-login lease
push records-login dev"
  assert_equal "$(team_tip)" "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${team_origin:?}" show dev:level.jsonl)" "$(cat "$TEAM_HOME/level.jsonl")"
}

@test "a checkpoint whose records login's file is missing asks no askpass for one, whichever way git is given it" {
  records_over_https
  local way token_file=$HOME/.config/agent-team/records-token hook=$TEAM_HOME/.git/hooks/post-commit level
  local no_login="records login: ~/.config/agent-team/records-token holds no fine-grained token"
  for way in GIT_ASKPASS SSH_ASKPASS core.askPass; do
    askpass_named "$way"
    records_login_on
    rm -f "$STUB_CALLS/records-logins"
    level=$(jq -cn --arg by "$way" '{ts: "2026-11-01T14:05:00Z", mode: "manual", level: "minor", by: $by, machine: "home-pc"}')
    echo "$level" >"$TEAM_HOME/level.jsonl"
    # Gone once the lease is checked, so the push is the call with no login.
    printf '#!/bin/sh\nrm -f "%s"\n' "$token_file" >"$hook"
    chmod +x "$hook"
    run_bin -1 --separate-stderr team-checkpoint --force
    rm "$hook"
    assert_contains "$stderr" "cannot push dev: $no_login"
    assert_equal "$(records_logins)" "ls-remote records-login lease
push none dev"
    # Gone from the start, so the lease check is, and that is a refused login.
    rm "$STUB_CALLS/records-logins"
    run_bin -1 --separate-stderr team-checkpoint --force
    assert_contains "$stderr" "the records login was refused (git ls-remote: $no_login)"
    assert_equal "$(records_logins)" "ls-remote none lease"
    assert_equal "$(stub_calls askpass)" ""
  done
}

@test "untracked files that may hold a secret are left out of the snapshot, each named" {
  run_bin -0 team-open home feature feat work "Do the work"
  local wt=$HOME/slots/home/1
  echo "spec" >"$wt/.scratch/task/spec.md"
  mkdir -p "$wt/back-end" "$wt/certs"
  echo "new" >"$wt/new.txt"
  echo "DB=1" >"$wt/back-end/.env.test"
  echo "pem" >"$wt/certs/server.pem"
  echo "key" >"$wt/certs/server.key"
  echo "keys" >"$wt/keys.txt"
  echo '{}' >"$wt/access.json"
  mkdir -p "$TEAM_HOME/machine"
  echo '{"secrets": [{"id": "discord-access-json", "target": ".claude/channels/discord/access.json"}]}' \
    >"$TEAM_HOME/machine/secrets.json"

  run_bin -0 --separate-stderr team-checkpoint
  assert_contains "$output" "T1 home: left out of wip/home/T1, as files that may hold a secret: access.json back-end/.env.test certs/server.key certs/server.pem"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only wip/home/T1 | paste -sd ' ')" ".gitignore README.md keys.txt new.txt"

  # Only secrets left untracked: the worktree is clean as far as the snapshot goes.
  rm "$wt/new.txt" "$wt/keys.txt"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_contains "$output" "T1 home: pushed wip/home/T1 $(git -C "${wt:?}" rev-parse --short HEAD) (the branch head, no uncommitted changes)"
}

@test "a second checkpoint with nothing new makes no commit and no push; a new change pushes a new snapshot" {
  run_bin -0 team-open home feature feat work "Do the work"
  local wt=$HOME/slots/home/1 tip snap
  echo "spec" >"$wt/.scratch/task/spec.md"
  echo "new" >"$wt/new.txt"
  run_bin -0 team-checkpoint
  tip=$(team_tip) snap=$(git -C "${team_origin:?}" rev-parse wip/home/T1)

  log_pushes
  run_bin -0 team-checkpoint --force
  assert_equal "$output" "team home: nothing new in the ledger
T1 home: archived .scratch/task to tasks/T1/scratch
T1 home: wip/home/T1 is up to date (${snap:0:7})
usage: read 0 of 0 transcripts; no day file changed
team home: nothing to commit"
  assert_equal "$(stub_calls git-push)" ""
  assert_equal "$(team_tip)" "$tip"
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1)" "$snap"

  # A new change replaces the snapshot; no record changed, so no team-home commit.
  echo "more" >>"$wt/new.txt"
  run_bin -0 team-checkpoint --force
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_contains "$output" "team home: nothing to commit"
  [[ $(git -C "${team_origin:?}" rev-parse wip/home/T1) != "$snap" ]]
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:new.txt)" "new
more"
  assert_equal "$(team_tip)" "$tip"
  assert_equal "$(wc -l <"$STUB_CALLS/git-push.log")" 1

  # Everything committed: the branch head itself replaces the snapshot, so the commit (never
  # pushed to the branch) is on origin, and no stale snapshot is left; then nothing new again.
  local head
  git -C "${wt:?}" add new.txt
  git -C "${wt:?}" commit -q -m "feat: new"
  head=$(git -C "${wt:?}" rev-parse HEAD)
  run_bin -0 team-checkpoint --force
  assert_contains "$output" "T1 home: pushed wip/home/T1 ${head:0:7} (the branch head, no uncommitted changes)"
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1)" "$head"
  run -1 git -C "${home_origin:?}" rev-parse -q --verify refs/heads/feat/T1-work
  assert_equal "$(wc -l <"$STUB_CALLS/git-push.log")" 2
  run_bin -0 team-checkpoint --force
  assert_contains "$output" "T1 home: wip/home/T1 is up to date (${head:0:7}, no uncommitted changes)"
  assert_equal "$(wc -l <"$STUB_CALLS/git-push.log")" 2
}

@test "a checkpoint that pushed its records anchors the lease at the ledger of the commit it pushed" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  local anchor
  anchor=$(ledger_anchor dev)
  assert_equal "$(lease_json | jq -c .anchor)" "$anchor"
  assert_equal "${lines[-1]}" "lease: home-pc anchored the lease at line $(jq .lines <<<"$anchor"), epoch 1"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s lease)" "lease: home-pc anchor, epoch 1, line $(jq .lines <<<"$anchor")"
  assert_equal "$(lease_json | jq -r .state)" held
}

@test "a checkpoint with nothing new to push, or whose records push was refused, leaves the anchor as it was" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  run_bin -0 team-checkpoint
  local lease
  lease=$(git -C "${team_origin:?}" rev-parse lease)

  run_bin -0 team-checkpoint --force
  [[ $output != *"lease: "* ]]
  assert_equal "$(git -C "${team_origin:?}" rev-parse lease)" "$lease"

  # A new ledger line whose push origin refuses: the checkpoint fails and anchors nothing.
  printf '#!/bin/sh\necho "the test refuses pushes" >&2\nexit 1\n' >"$team_origin/hooks/pre-receive"
  chmod +x "$team_origin/hooks/pre-receive"
  jq -cn '{ts: (now | todate), task: "T1", event: "note", text: "more"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 --separate-stderr team-checkpoint --force
  [[ $output != *"lease: "* ]]
  rm "$team_origin/hooks/pre-receive"
  assert_equal "$(git -C "${team_origin:?}" rev-parse lease)" "$lease"
}

@test "an anchor that fails is a warning that keeps the checkpoint's exit code, and the next checkpoint that pushes anchors again" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  local lease
  lease=$(git -C "${team_origin:?}" rev-parse lease)
  # Origin takes the records and refuses any write of the lease.
  printf '#!/bin/sh\nwhile read -r old new ref; do [ "$ref" != refs/heads/lease ] || { echo "the test refuses the lease" >&2; exit 1; }; done\n' \
    >"$team_origin/hooks/pre-receive"
  chmod +x "$team_origin/hooks/pre-receive"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" "team-checkpoint: warning: anchor: the lease moved under each of 10 attempts (last: [remote rejected] (pre-receive hook declined)); nothing changed; the next checkpoint that pushes the records anchors again"
  assert_contains "$output" "team home: committed"
  [[ $output != *"lease: "* ]]
  assert_equal "$(git -C "${team_origin:?}" rev-parse lease)" "$lease"
  [[ -f $state/last-checkpoint ]]

  rm "$team_origin/hooks/pre-receive"
  jq -cn '{ts: (now | todate), task: "T1", event: "note", text: "more"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" ""
  assert_equal "$(lease_json | jq -c .anchor)" "$(ledger_anchor dev)"
}

@test "a snapshot whose head moved is pushed again, though its tree is the same" {
  run_bin -0 team-open home feature feat work "Do the work"
  local wt=$HOME/slots/home/1 snap
  echo "a" >"$wt/a.txt"
  echo "b" >"$wt/b.txt"
  run_bin -0 team-checkpoint
  snap=$(git -C "${team_origin:?}" rev-parse wip/home/T1)
  git -C "${wt:?}" add a.txt
  git -C "${wt:?}" commit -q -m "feat: a"

  run_bin -0 team-checkpoint --force
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_equal "$(git -C "${team_origin:?}" rev-parse 'wip/home/T1^{tree}')" "$(git -C "${team_origin:?}" rev-parse "$snap^{tree}")"
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1^)" "$(git -C "${wt:?}" rev-parse HEAD)"
}

@test "a task with worktrees in two projects archives to scratch/ and scratch-<project>/ and pushes wip/<project>/T1 for each to the team home's origin" {
  run_bin -0 team-open home feature feat work "Do the work"
  run_bin -0 team-open --task T1 --add site feat move
  local home_wt=$HOME/slots/home/1 site_wt=$HOME/slots/site/1
  echo "home spec" >"$home_wt/.scratch/task/spec.md"
  echo "site notes" >"$site_wt/.scratch/task/notes.md"
  echo "home change" >"$home_wt/change.txt"
  echo "site change" >"$site_wt/change.txt"

  run_bin -0 team-checkpoint
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "home spec"
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch-site/notes.md")" "site notes"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:change.txt)" "home change"
  assert_equal "$(git -C "${team_origin:?}" show wip/site/T1:change.txt)" "site change"
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/site/T1^)" "$(git -C "${site_wt:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${home_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" ""
  assert_equal "$(git -C "${site_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" ""
  assert_equal "$(changed_in dev)" "tasks/T1/plan.md
tasks/T1/scratch-site/notes.md
tasks/T1/scratch/spec.md"
}

# Log the event <jq object> of <task>, now: log_event <task> <jq object>
log_event() {
  jq -cn --arg t "$1" "{ts: (now | todate), task: \$t} + ($2)" >>"$TEAM_HOME/ledger.jsonl"
}

# Four tasks of home with a worktree and a spec each: T1 open, T2 whose closed is its last event, T3
# whose closed is followed by events, an opened among them, and T4, closed, which logged
# Daniel's stop of its merge.
open_and_closed_tasks() {
  local n
  for n in 1 2 3 4; do
    run_bin -0 team-open home feature feat "work-$n" "Work $n"
    echo "spec $n" >"$HOME/slots/home/$n/.scratch/task/spec.md"
  done
  log_event T4 '{event: "merge-default-withdrawn", scope: "home", message: "1564100000000000001", channel: "1562486564871995482"}'
  for n in 2 3 4; do log_event "T$n" '{event: "closed", archive: [], returned: [], kept: []}'; done
  jq -c 'select(.task == "T3" and .event == "opened")' "$TEAM_HOME/ledger.jsonl" >"$BATS_TEST_TMPDIR/opened"
  cat "$BATS_TEST_TMPDIR/opened" >>"$TEAM_HOME/ledger.jsonl"
  log_event T3 '{event: "launch", role: "builder", session: "33330000", toolkits: [], machine: "home-pc"}'
}

@test "the worktrees come from the lines of the open tasks alone, and no closed task's is checkpointed, whatever its closed is followed by" {
  open_and_closed_tasks
  # No jq is given the whole ledger.
  fails_on_call jq "$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$(grep -oE '^T[0-9]+ .*(archived|pushed wip/[^ ]*)' <<<"$output")" "T1 home: archived
T1 home: pushed wip/home/T1"
  assert_equal "$(cd "$TEAM_HOME/tasks" && ls -d T*/scratch)" "T1/scratch"
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T1"
}

@test "the checkpoint reads the ledger once" {
  open_and_closed_tasks
  count_ledger_reads
  run_bin -0 team-checkpoint
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_equal "$(ledger_reads team-checkpoint)" 1
}

@test "a ledger the checkpoint cannot read is named on stderr, and no worktree is checkpointed" {
  open_and_closed_tasks
  # The records are committed first, since git cannot add a changed ledger it cannot read.
  run_bin -0 team-checkpoint
  echo "change" >"$HOME/slots/home/1/change.txt"
  chmod a-r "$TEAM_HOME/ledger.jsonl"
  [[ ! -r $TEAM_HOME/ledger.jsonl ]] || skip "this user reads any file"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_contains "$stderr" "jq: error: Could not open file $TEAM_HOME/ledger.jsonl: Permission denied"
  [[ $output != *"T1 home: "* ]]
}

@test "a missing worktree, one on another branch and one a git command holds are skipped with why; the rest are checkpointed" {
  local n
  for n in 1 2 3 4; do run_bin -0 team-open home feature feat "work-$n" "Work $n"; done
  for n in 1 2 3 4; do
    echo "spec $n" >"$HOME/slots/home/$n/.scratch/task/spec.md"
    echo "change $n" >"$HOME/slots/home/$n/change.txt"
  done
  rm -rf "${HOME:?}/slots/home/1"
  git -C "${HOME:?}/slots/home/2" switch -q -c other
  local lock
  lock=$(git -C "${HOME:?}/slots/home/3" rev-parse --path-format=absolute --git-path index.lock)
  touch "$lock"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$(sed -n 2,5p <<<"$output")" "T1 home: skipped: $HOME/slots/home/1 is missing
T2 home: skipped: $HOME/slots/home/2 is on other, not feat/T2-work-2
T3 home: skipped: a git command is running in $HOME/slots/home/3 (index.lock)
T4 home: archived .scratch/task to tasks/T4/scratch"
  assert_contains "$output" "T4 home: pushed wip/home/T4"
  [[ ! -e $TEAM_HOME/tasks/T1/scratch && ! -e $TEAM_HOME/tasks/T2/scratch && ! -e $TEAM_HOME/tasks/T3/scratch ]]
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T4"
  # The lock is the running command's: left in place.
  [[ -e $lock ]]
  [[ -f $state/last-checkpoint ]]
}

@test "a worktree the ledger spells otherwise than git is checkpointed, not skipped as missing (report F6)" {
  local other
  mkdir -p "$HOME/slots"
  other=$(other_spelling "$HOME/slots")
  sed -i "s#\"slots/home/#\"${other##*/}/home/#g" "$TEAM_HOME/projects.toml"
  run_bin -0 team-open home feature feat work "Work"
  assert_equal "$(jq -r .worktree <<<"$output")" "$other/home/1"
  echo spec >"$other/home/1/.scratch/task/spec.md"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$(sed -n 2p <<<"$output")" "T1 home: archived .scratch/task to tasks/T1/scratch"
}

@test "a worktree whose snapshot git cannot build is that worktree's failure alone: the next is pushed and the records committed" {
  [[ $(id -u) != 0 ]] || skip "root reads a file whatever its mode"
  run_bin -0 team-open home feature feat work1 "Work 1"
  run_bin -0 team-open home feature feat work2 "Work 2"
  local one=$HOME/slots/home/1 two=$HOME/slots/home/2
  echo "unreadable" >"$one/locked.txt"
  chmod 000 "$one/locked.txt"
  echo "change" >"$two/change.txt"

  run_bin -1 --separate-stderr team-checkpoint
  assert_equal "$stderr" "team-checkpoint: T1 home: cannot snapshot wip/home/T1: open(\"locked.txt\"): Permission denied"
  assert_contains "$output" "T2 home: pushed wip/home/T2"
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T2"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T2:change.txt)" "change"
  assert_contains "$output" "team home: committed"
  assert_equal "$(team_tip)" "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  [[ ! -e $state/last-checkpoint ]]
}

@test "an untracked nested repository with no commit fails that worktree's snapshot with git's own line; the others still run" {
  run_bin -0 team-open home feature feat work1 "Work 1"
  run_bin -0 team-open home feature feat work2 "Work 2"
  local one=$HOME/slots/home/1 two=$HOME/slots/home/2
  echo "spec" >"$one/.scratch/task/spec.md"
  git init -q "$one/nested"
  echo "change" >"$two/change.txt"
  local before
  before=$(worktree_state "$one")

  run_bin -1 --separate-stderr team-checkpoint
  assert_equal "$(worktree_state "$one")" "$before"
  assert_equal "$stderr" "team-checkpoint: T1 home: cannot snapshot wip/home/T1: 'nested/' does not have a commit checked out"
  # Its archive is kept apart from its snapshot: still made.
  assert_contains "$output" "T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_contains "$output" "T2 home: pushed wip/home/T2"
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T2"
  assert_equal "$(git -C "${team_origin:?}" show dev:tasks/T1/scratch/spec.md)" "spec"
  [[ ! -e $state/last-checkpoint ]]
}

@test "a mirror that fails is that worktree's failure with rsync's reason; its snapshot is still pushed and the next task still runs" {
  [[ $(id -u) != 0 ]] || skip "root reads a file whatever its mode"
  run_bin -0 team-open home feature feat work1 "Work 1"
  run_bin -0 team-open home feature feat work2 "Work 2"
  local one=$HOME/slots/home/1 two=$HOME/slots/home/2
  echo "unreadable" >"$one/.scratch/task/locked.md"
  chmod 000 "$one/.scratch/task/locked.md"
  echo "change 1" >"$one/change.txt"
  echo "spec 2" >"$two/.scratch/task/spec.md"

  run_bin -1 --separate-stderr team-checkpoint
  [[ $stderr =~ ^"team-checkpoint: T1 home: cannot mirror $one/.scratch/task into tasks/T1/scratch: rsync".*"locked.md".*"Permission denied"[^$'\n']*$ ]]
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:change.txt)" "change 1"
  assert_contains "$output" "T2 home: archived .scratch/task to tasks/T2/scratch"
  assert_equal "$(git -C "${team_origin:?}" show dev:tasks/T2/scratch/spec.md)" "spec 2"
  [[ ! -e $state/last-checkpoint ]]
}

@test "a worktree on disk whose project is gone from the registry is skipped as no linked worktree of a registered project, not as missing, with no git run in it, and the next task still runs" {
  run_bin -0 team-open site feature feat work1 "Work 1"
  run_bin -0 team-open home feature feat work2 "Work 2"
  local site_wt=$HOME/slots/site/1 real_git
  echo "change 1" >"$site_wt/change.txt"
  echo "spec 2" >"$HOME/slots/home/1/.scratch/task/spec.md"
  sed -i '/^\[site/,$d' "$TEAM_HOME/projects.toml"
  # Every git call run in the site worktree or naming it, by its directory, its arguments or the
  # work tree it is given, is logged.
  real_git=$(command -v git)
  cat >"$BATS_TEST_TMPDIR/stubs/git" <<EOF
#!/usr/bin/env bash
[[ "\$PWD \$* \${GIT_WORK_TREE:-}" != *"$site_wt"* ]] || echo "\$PWD \$*" >>"$STUB_CALLS/git-in.log"
exec "$real_git" "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/stubs/git"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 site: skipped: $site_wt is no linked worktree of a registered project's repository or of the code checkout's"
  assert_contains "$output" "T2 home: archived .scratch/task to tasks/T2/scratch"
  assert_contains "$output" "T2 home: pushed wip/home/T2"
  assert_contains "$output" "team home: committed"
  assert_equal "$(cat "$STUB_CALLS/git-in.log" 2>/dev/null)" ""
  run -1 git -C "${team_origin:?}" rev-parse -q --verify wip/site/T1
}

@test "a worktree the ledger records as a directory inside a worktree, not its root, is skipped as that, with no git run in it" {
  run_bin -0 team-open home feature feat work "Work"
  local wt=$HOME/slots/home/1
  mkdir -p "$wt/sub"
  sed -i "s#\"$wt\"#\"$wt/sub\"#g" "$TEAM_HOME/ledger.jsonl"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: skipped: $wt/sub is inside the worktree $wt, not its root"
  run -1 git -C "${team_origin:?}" rev-parse -q --verify wip/home/T1
}

@test "a checkpoint of a worktree whose .git file names another git directory snapshots its real uncommitted change, its git directory taken from the repository's record" {
  run_bin -0 team-open home feature feat work "Do the work"
  local wt=$HOME/slots/home/1 head
  head=$(git -C "${wt:?}" rev-parse HEAD)
  echo "real change" >"$wt/change.txt"
  redirect_worktree_git "$wt"
  git -C "${wt:?}" status >/dev/null
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"

  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:change.txt)" "real change"
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1^)" "$head"
  # A second run reads the snapshot it pushed back as up to date.
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_contains "$output" "T1 home: wip/home/T1 is up to date"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
}

@test "a failed read or push of one worktree's wip ref is that worktree's failure alone" {
  run_bin -0 team-open site feature feat work1 "Work 1"
  run_bin -0 team-open home feature feat work2 "Work 2"
  run_bin -0 team-open home feature feat work3 "Work 3"
  echo "change 1" >"$HOME/slots/site/1/change.txt"
  echo "change 2" >"$HOME/slots/home/1/change.txt"
  echo "change 3" >"$HOME/slots/home/2/change.txt"
  # The read of the team home's origin fails for site's objects alone (the checkpoint reads none of
  # site's repository config, so a git that refuses it stands in); the origin refuses wip/home/T2.
  local real_git
  real_git=$(command -v git)
  cat >"$BATS_TEST_TMPDIR/stubs/git" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  case \$arg in --git-dir=*) dir=\${arg#--git-dir=} ;; ls-remote) read=1 ;; esac
done
if [[ -n \${read:-} && -n \${dir:-} ]] && grep -q "/site/" "\$dir/objects/info/alternates" 2>/dev/null; then
  echo "fatal: the test refuses site's read" >&2
  exit 128
fi
exec "$real_git" "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/stubs/git"
  printf '#!/bin/sh\nwhile read -r old new ref; do [ "$ref" != refs/heads/wip/home/T2 ] || { echo "the test refuses T2" >&2; exit 1; }; done\n' \
    >"$team_origin/hooks/pre-receive"
  chmod +x "$team_origin/hooks/pre-receive"

  run_bin -1 --separate-stderr team-checkpoint
  [[ $stderr =~ ^"team-checkpoint: T1 site: cannot read wip/site/T1 on the team home's origin: the test refuses site's read"$'\n'"team-checkpoint: T2 home: cannot push wip/home/T2 to the team home's origin: "[^$'\n']+$ ]]
  assert_contains "$output" "T3 home: pushed wip/home/T3"
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T3"
  assert_contains "$output" "team home: committed"
  [[ ! -e $state/last-checkpoint ]]
}

@test "the snapshot push runs none of the project's hooks, from .git/hooks or a relative core.hooksPath" {
  run_bin -0 team-open home feature feat work1 "Work 1"
  run_bin -0 team-open site feature feat work2 "Work 2"
  local one=$HOME/slots/home/1 two=$HOME/slots/site/1 hooks
  hooks=$(git -C "${home:?}" rev-parse --path-format=absolute --git-common-dir)/hooks
  git -C "${site:?}" config core.hooksPath .githooks
  mkdir -p "$two/.githooks"
  refusing_hook home >"$hooks/pre-push"
  refusing_hook site >"$two/.githooks/pre-push"
  chmod +x "$hooks/pre-push" "$two/.githooks/pre-push"
  echo "change 1" >"$one/change.txt"
  echo "change 2" >"$two/change.txt"

  run_bin -0 --separate-stderr team-checkpoint
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_contains "$output" "T2 site: pushed wip/site/T2"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:change.txt)" "change 1"
  assert_equal "$(git -C "${team_origin:?}" show wip/site/T2:change.txt)" "change 2"
  [[ $output$stderr != *"HOOK SAYS NO"* ]]
  [[ ! -e $BATS_TEST_TMPDIR/home.ran && ! -e $BATS_TEST_TMPDIR/site.ran ]]

  # Each hook is live: a plain push from either worktree runs it and is refused.
  run git -C "${one:?}" push "$team_origin" HEAD:refs/heads/probe-1
  ((status != 0))
  run git -C "${two:?}" push "$team_origin" HEAD:refs/heads/probe-2
  ((status != 0))
  [[ -e $BATS_TEST_TMPDIR/home.ran && -e $BATS_TEST_TMPDIR/site.ran ]]
}

@test "a worktree's repository config runs no command of its own: no fsmonitor and no clean filter" {
  run_bin -0 team-open home feature feat work1 "Work 1"
  run_bin -0 team-open site feature feat work2 "Work 2"
  local one=$HOME/slots/home/1 two=$HOME/slots/site/1 cmd
  # Each command leaves its marker, then does what git asks of it: no fsmonitor answer, the
  # content as it is.
  for cmd in fsmonitor clean; do
    printf '#!/bin/sh\ntouch "%s/%s.ran"\n%s\n' "$BATS_TEST_TMPDIR" "$cmd" \
      "$([[ $cmd == clean ]] && echo cat || echo 'exit 1')" >"$BATS_TEST_TMPDIR/$cmd"
    chmod +x "$BATS_TEST_TMPDIR/$cmd"
  done
  git -C "${home:?}" config core.fsmonitor "$BATS_TEST_TMPDIR/fsmonitor"
  git -C "${site:?}" config filter.Mark.clean "$BATS_TEST_TMPDIR/clean"
  git -C "${site:?}" config filter.Mark.required true
  echo '*.txt filter=Mark' >"$two/.gitattributes"
  echo "change 1" >"$one/change.txt"
  echo "change 2" >"$two/change.txt"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_contains "$output" "T2 site: pushed wip/site/T2"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:change.txt)" "change 1"
  assert_equal "$(git -C "${team_origin:?}" show wip/site/T2:change.txt)" "change 2"
  [[ ! -e $BATS_TEST_TMPDIR/fsmonitor.ran && ! -e $BATS_TEST_TMPDIR/clean.ran ]]

  # Each command is live: git's own commands in the worktree run it.
  git -C "${one:?}" status --short >/dev/null
  git -C "${two:?}" hash-object --path change.txt change.txt >/dev/null
  [[ -e $BATS_TEST_TMPDIR/fsmonitor.ran && -e $BATS_TEST_TMPDIR/clean.ran ]]
}

@test "the wip ref goes to the team home's origin whatever URL rewrite the worktree's repository config names" {
  run_bin -0 team-open home feature feat work1 "Work 1"
  run_bin -0 team-open site feature feat work2 "Work 2"
  local one=$HOME/slots/home/1 two=$HOME/slots/site/1 elsewhere=$BATS_TEST_TMPDIR/elsewhere.git url
  git init -q --bare "$elsewhere"
  url=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  git -C "${home:?}" config "url.$elsewhere.insteadOf" "$url"
  git -C "${site:?}" config "url.$elsewhere.pushInsteadOf" "$url"
  echo "change 1" >"$one/change.txt"
  echo "change 2" >"$two/change.txt"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_contains "$output" "T2 site: pushed wip/site/T2"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:change.txt)" "change 1"
  assert_equal "$(git -C "${team_origin:?}" show wip/site/T2:change.txt)" "change 2"
  assert_equal "$(git -C "${elsewhere:?}" for-each-ref)" ""
  # The worktree's config is untouched, and a second run sees both up to date.
  assert_equal "$(git -C "${home:?}" config "url.$elsewhere.insteadOf")" "$url"
  run_bin -0 team-checkpoint --force
  assert_contains "$output" "T1 home: wip/home/T1 is up to date"
  assert_contains "$output" "T2 site: wip/site/T2 is up to date"

  # The rewrite is live: a plain push from either worktree goes elsewhere.
  git -C "${one:?}" push -q "$url" HEAD:refs/heads/probe-1
  git -C "${two:?}" push -q "$url" HEAD:refs/heads/probe-2
  assert_equal "$(git -C "${elsewhere:?}" for-each-ref --format='%(refname)' | paste -sd ' ')" "refs/heads/probe-1 refs/heads/probe-2"
}

@test "with --deadline, worktrees not begun by it are skipped with a note, no failure, the records still committed, and taken first next time; without it every one runs" {
  local n
  for n in 1 2 3; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
    echo "spec $n" >"$HOME/slots/home/$n/.scratch/task/spec.md"
  done
  # The case says when the deadline passes, so no wait and no machine's speed decides which
  # worktrees are begun by it: while the slot $late_slot is archived, the rsync this file gives the
  # checkpoint's shell (BASH_ENV) signals that shell, whose trap sets its own clock, SECONDS, to
  # 1000. That deadline is above a test's 600 s limit, so the real clock never gets there first.
  cat >"$BATS_TEST_TMPDIR/deadline-clock" <<'SH'
[[ $0 != */team-checkpoint ]] || {
  trap 'SECONDS=1000' USR1
  rsync() {
    [[ $* != *"/slots/home/$late_slot/"* ]] || kill -USR1 "$$"
    command rsync "$@"
  }
}
SH

  # It passes while T1, begun, is archived.
  late_slot=1 BASH_ENV=$BATS_TEST_TMPDIR/deadline-clock \
    run_bin -0 --separate-stderr team-checkpoint --deadline 1000
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  [[ $output =~ (^|$'\n')"T2 home: skipped: the checkpoint has run "[0-9]+" s, past its 1000 s deadline for worktrees, so the records are committed in time; the next checkpoint takes it first"$'\n'"T3 home: skipped: "[^$'\n']*($'\n'|$) ]]
  # A skip within the hour is no problem: nothing on stderr, and the checkpoint is a good one.
  assert_equal "$stderr" ""
  [[ -e $state/last-checkpoint ]]
  # The records are committed and pushed all the same: T1's archive with them.
  assert_equal "$(git -C "${team_origin:?}" show dev:tasks/T1/scratch/spec.md)" "spec 1"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
  [[ -z $(git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T2) ]]
  [[ $(cut -f1 "$state/checkpoint-first" | paste -sd ,) == "T2 home,T3 home" ]]
  [[ $(cut -f2 "$state/checkpoint-first" | sort -u | grep -cE '^[0-9]+$') == 1 ]]

  # The next checkpoint, with no deadline (as team-stow and team-handoff run it), takes the
  # skipped first, in their order, then the rest, and every one runs, however long: the clock
  # passes 1000 s during T2's archive, the first, and T3 and T1 are still taken.
  late_slot=2 BASH_ENV=$BATS_TEST_TMPDIR/deadline-clock \
    run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" ""
  assert_equal "$(grep -oE '^T[0-9] home: (pushed|wip/home/T[0-9] is up to date)' <<<"$output" | cut -c1-2 | paste -sd ' ')" "T2 T3 T1"
  assert_equal "$(git -C "${team_origin:?}" show dev:tasks/T3/scratch/spec.md)" "spec 3"
  [[ -e $state/last-checkpoint && ! -e $state/checkpoint-first ]]
}

@test "a worktree skipped at the deadline for an hour in a row is a failure with its age, and keeps its first skip's time; one skipped for less is not" {
  local n first_at
  for n in 1 2; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
  done
  first_at=$(($(date +%s) - 3 * 3600 - 1))
  # T1 was first skipped three hours ago, T2 ten minutes ago.
  printf 'T1 home\t%s\nT2 home\t%s\n' "$first_at" "$(($(date +%s) - 600))" >"$state/checkpoint-first"
  run_bin -1 --separate-stderr team-checkpoint --force --deadline 0
  [[ $stderr =~ ^"team-checkpoint: T1 home: skipped at the deadline of each checkpoint for 180 minutes, so its snapshot is as old: the checkpoint has run "[0-9]+" s, past its 0 s deadline for worktrees"$ ]]
  assert_contains "$output" " s, past its 0 s deadline for worktrees, so the records are committed in time"
  assert_contains "$output" "T2 home: skipped: "
  [[ ! -e $state/last-checkpoint ]]
  # The times are kept, so the age goes on counting from the first skip.
  assert_equal "$(cut -f2 "$state/checkpoint-first" | head -n 1)" "$first_at"
  assert_equal "$(cut -f1 "$state/checkpoint-first" | paste -sd ,)" "T1 home,T2 home"

  # One snapshotted in time leaves the file, and with it the age.
  run_bin -1 --separate-stderr team-checkpoint --force --deadline 0
  run_bin -0 --separate-stderr team-checkpoint --force
  [[ ! -e $state/checkpoint-first ]]
}

@test "a first-skip time stamped ahead of the clock counts from this run, so a worktree so skipped is a note, not a failure" {
  local ahead before
  run_bin -0 team-open home feature feat work "Do the work"
  # The home PC's clock can run 8 hours ahead after a dual boot, then come back.
  ahead=$(($(date +%s) + 8 * 3600))
  printf 'T1 home\t%s\n' "$ahead" >"$state/checkpoint-first"
  before=$(date +%s)
  run_bin -0 --separate-stderr team-checkpoint --force --deadline 0
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: skipped: "
  [[ -e $state/last-checkpoint ]]
  [[ $(cut -f2 "$state/checkpoint-first") -le $(date +%s) && $(cut -f2 "$state/checkpoint-first") -ge $before ]]
}

# An rsync that hangs on the task directory of the home slot <n> and runs as ever for any other,
# the hung one's process id kept in $BATS_TEST_TMPDIR/rsync.pid: hanging_rsync <n>
hanging_rsync() {
  export HANG_SLOT=$1 REAL_RSYNC
  REAL_RSYNC=$(command -v rsync)
  ln -f "$(shared hanging-rsync <<'STUB'
#!/usr/bin/env bash
[[ "$*" != *"/slots/home/$HANG_SLOT/"* ]] || { echo $$ >"$BATS_TEST_TMPDIR/rsync.pid"; exec sleep 300; }
exec "$REAL_RSYNC" "$@"
STUB
  )" "$BATS_TEST_TMPDIR/stubs/rsync"
}

# For a checkpoint under --deadline 1000: a BASH_ENV file, $BATS_TEST_TMPDIR/stopped-once, after
# which the worktree's timer, its only wait over 1000 s, ends once <marker> is written, so no
# machine's speed decides when the work is stopped: stopped_once <marker>
stopped_once() {
  cat >"$BATS_TEST_TMPDIR/stopped-once" <<SH
[[ \$0 != */team-checkpoint ]] || sleep() {
  [[ \$1 =~ ^[0-9]+\$ ]] && ((\$1 > 1000)) || { command sleep "\$@"; return; }
  local tries=0
  until [[ -s '$1' ]] || ((++tries > 600)); do command sleep 0.1; done
}
SH
}

@test "a worktree that hangs is stopped at the worktrees' end: the records are pushed and the lease anchored inside the step's limit, and the worktree is named and taken first next time" {
  local n anchor bound first_at
  for n in 1 2; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
    echo "spec $n" >"$HOME/slots/home/$n/.scratch/task/spec.md"
  done
  hanging_rsync 1
  mkdir "$BATS_TEST_TMPDIR/run-tmp"
  # The deadline is 1000 s, so no machine's speed decides which worktrees are begun or when one is
  # stopped: while T1 is mirrored the checkpoint's clock, SECONDS, is set to 1000, and T1's timer
  # ends once the mirror hangs. The bound the usage export is given is kept in usage.bound.
  stopped_once "$BATS_TEST_TMPDIR/rsync.pid"
  cat >>"$BATS_TEST_TMPDIR/stopped-once" <<'SH'
[[ $0 != */team-checkpoint ]] || {
  trap 'SECONDS=1000' USR1
  rsync() {
    [[ $* != *"/slots/home/1/"* ]] || kill -USR1 "$$"
    command rsync "$@"
  }
  timeout() {
    [[ ! " $* " =~ " --kill-after=5 "([0-9]+)" " ]] || echo "${BASH_REMATCH[1]}" >"$BATS_TEST_TMPDIR/usage.bound"
    command timeout "$@"
  }
}
SH

  # As the heartbeat runs it (bin/team-timers), under a limit, here one that only turns a hang into
  # a failure.
  BASH_ENV=$BATS_TEST_TMPDIR/stopped-once TMPDIR=$BATS_TEST_TMPDIR/run-tmp run -0 --separate-stderr \
    timeout --kill-after=5 60 "$REPO_ROOT/bin/team-checkpoint" --force --deadline 1000
  assert_equal "$stderr" ""
  [[ $output =~ (^|$'\n')"T1 home: stopped in its mirrors after "[0-9]+" s, at the worktrees' end, 1500 s into the checkpoint, so the records are committed in time; the next checkpoint takes it right after those never begun"($'\n'|$) ]]
  assert_contains "$output" "T2 home: skipped: "
  anchor=$(ledger_anchor dev)
  assert_equal "$(lease_json | jq -c .anchor)" "$anchor"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
  # The export may run to a quarter of the deadline past the worktrees' end, 1750 s, and it began
  # a little after 1000 s.
  bound=$(<"$BATS_TEST_TMPDIR/usage.bound")
  ((bound > 650 && bound <= 750))
  # One never begun goes before one cut short.
  assert_equal "$(cut -f1 "$state/checkpoint-first" | paste -sd ,)" "T2 home,T1 home"
  # Nothing of the stopped work is left: no process, no lock, no temporary file, no snapshot.
  process_ended "$(<"$BATS_TEST_TMPDIR/rsync.pid")"
  flock -n "$state/checkpoint.lock" true
  assert_equal "$(ls -A "$BATS_TEST_TMPDIR/run-tmp")" ""
  [[ -z $(git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1) ]]

  # An hour on, the one stopped is a failure with its age, keeps its first skip's time, and the
  # records are pushed all the same.
  first_at=$(($(date +%s) - 3601))
  printf 'T1 home\t%s\n' "$first_at" >"$state/checkpoint-first"
  echo steps >"$TEAM_HOME/manual-steps.md"
  rm "$BATS_TEST_TMPDIR/rsync.pid"
  BASH_ENV=$BATS_TEST_TMPDIR/stopped-once run -1 --separate-stderr \
    timeout --kill-after=5 60 "$REPO_ROOT/bin/team-checkpoint" --force --deadline 1000
  [[ $stderr =~ ^"team-checkpoint: T1 home: stopped or skipped at each checkpoint for "[0-9]+" minutes, so its snapshot is as old: stopped in its mirrors after "[0-9]+" s, at the worktrees' end, 1500 s into the checkpoint"$ ]]
  assert_equal "$(grep '^T1 home' "$state/checkpoint-first" | cut -f2)" "$first_at"
  assert_equal "$(git -C "${team_origin:?}" show dev:manual-steps.md)" "steps"
}

@test "a push that hangs is stopped with the timeout it runs under, in a process group of its own, and the wip branch keeps the last snapshot pushed whole" {
  local whole
  run_bin -0 team-open home feature feat work "Do the work"
  echo one >"$HOME/slots/home/1/work.txt"
  run_bin -0 team-checkpoint --force
  whole=$(git -C "${team_origin:?}" rev-parse refs/heads/wip/home/T1)
  echo two >"$HOME/slots/home/1/work.txt"
  # git, whose push of the wip branch hangs. The real one's path is written in, since teamd, whose
  # environment lacks what this test exports after teamd started, finds this stub too.
  ln -f "$(shared hanging-push <<STUB
#!/usr/bin/env bash
[[ "\$*" != *" push "*"refs/heads/wip/home/T1" ]] || { echo \$\$ >"\$BATS_TEST_TMPDIR/push.pid"; exec sleep 300; }
exec "$(command -v git)" "\$@"
STUB
  )" "$BATS_TEST_TMPDIR/stubs/git"
  stopped_once "$BATS_TEST_TMPDIR/push.pid"

  BASH_ENV=$BATS_TEST_TMPDIR/stopped-once run -0 --separate-stderr \
    timeout --kill-after=5 60 "$REPO_ROOT/bin/team-checkpoint" --force --deadline 1000
  assert_equal "$stderr" ""
  [[ $output =~ (^|$'\n')"T1 home: stopped in its pushes after "[0-9]+" s, at the worktrees' end, "* ]]
  process_ended "$(<"$BATS_TEST_TMPDIR/push.pid")"
  flock -n "$state/checkpoint.lock" true
  assert_equal "$(git -C "${team_origin:?}" rev-parse refs/heads/wip/home/T1)" "$whole"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
}

@test "a process started while the stopped work is read in ps is stopped with it, and holds no lock" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo spec >"$HOME/slots/home/1/.scratch/task/spec.md"
  # An rsync that hangs, and starts a process of its own when the file spawn is made.
  ln -f "$(shared spawning-rsync <<'STUB'
#!/usr/bin/env bash
echo $$ >"$BATS_TEST_TMPDIR/rsync.pid"
tries=0
until [[ -e $BATS_TEST_TMPDIR/spawn ]] || ((++tries > 600)); do sleep 0.1; done
sleep 300 >/dev/null 2>&1 3>&- &
echo $! >"$BATS_TEST_TMPDIR/child.pid"
wait
STUB
  )" "$BATS_TEST_TMPDIR/stubs/rsync"
  # The first read of ps that stops the work is followed, before it is used, by that process.
  stopped_once "$BATS_TEST_TMPDIR/rsync.pid"
  cat >>"$BATS_TEST_TMPDIR/stopped-once" <<'SH'
[[ $0 != */team-checkpoint ]] || ps() {
  local ps_read
  ps_read=$(command ps "$@")
  [[ -e $BATS_TEST_TMPDIR/spawn ]] || {
    : >"$BATS_TEST_TMPDIR/spawn"
    local tries=0
    until [[ -s $BATS_TEST_TMPDIR/child.pid ]] || ((++tries > 600)); do command sleep 0.1; done
  }
  printf '%s\n' "$ps_read"
}
SH

  # Its output to a file: a process left over would hold a pipe open.
  BASH_ENV=$BATS_TEST_TMPDIR/stopped-once timeout --kill-after=5 60 \
    "$REPO_ROOT/bin/team-checkpoint" --force --deadline 1000 >"$BATS_TEST_TMPDIR/out" 2>&1 3>&-
  process_ended "$(<"$BATS_TEST_TMPDIR/child.pid")"
  process_ended "$(<"$BATS_TEST_TMPDIR/rsync.pid")"
  flock -n "$state/checkpoint.lock" true
}

@test "a checkpoint stopped while it looks at a worktree names that worktree" {
  local n pid
  for n in 1 2; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
  done
  # git, whose look at T2's branch hangs; the real one's path written in, as above.
  ln -f "$(shared hanging-look <<STUB
#!/usr/bin/env bash
[[ "\$*" != *"/slots/home/2 symbolic-ref"* ]] || { echo \$\$ >"\$BATS_TEST_TMPDIR/look.pid"; exec sleep 300; }
exec "$(command -v git)" "\$@"
STUB
  )" "$BATS_TEST_TMPDIR/stubs/git"
  # Stopped as the heartbeat stops it, its process group with it.
  timeout 300 "$REPO_ROOT/bin/team-checkpoint" --force --deadline 1000 >"$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
  pid=$!
  wait_for_condition 60 "the look at T2 to hang" test -s "$BATS_TEST_TMPDIR/look.pid"
  kill "$pid"
  wait "$pid" || true
  [[ $(grep '^stage: ' "$BATS_TEST_TMPDIR/out" | tail -n 1) == "stage: T2 home: snapshots, "* ]]
}

@test "a checkpoint signalled alone, not with its process group, takes the worktree's work in hand down with it" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  hanging_rsync 1
  "$REPO_ROOT/bin/team-checkpoint" --deadline 1000 >"$BATS_TEST_TMPDIR/out" 2>&1 &
  local pid=$! rc=0
  wait_for_condition 60 "the mirror to hang" test -s "$BATS_TEST_TMPDIR/rsync.pid"
  kill -TERM "$pid"
  wait "$pid" || rc=$?
  ((rc != 0))
  wait_for_condition 10 "the hung rsync to end" process_ended "$(<"$BATS_TEST_TMPDIR/rsync.pid")"
  flock -n "$state/checkpoint.lock" true
}

@test "a usage export that hangs is stopped with a warning, so the records are still pushed and the lease anchored inside the step's limit" {
  local pid
  run_bin -0 team-open home feature feat work "Do the work"
  # A code checkout of the test's own, whose team-tokens hangs with a day file half written.
  mkdir "$BATS_TEST_TMPDIR/code"
  copy_bin "$BATS_TEST_TMPDIR/code/bin"
  ln -f "$(shared hanging-tokens <<'STUB'
#!/usr/bin/env bash
: >"$TEAM_HOME/usage/home-pc/2026-10-20.jsonl.tmp-$$"
: >"$TEAM_HOME/usage/home-pc/time/2026-10-20.jsonl.tmp-$$"
: >"$HOME/.local/state/agent-team/usage-scan.json.tmp-$$"
echo $$ >"$BATS_TEST_TMPDIR/tokens.pid"
exec sleep 300
STUB
  )" "$BATS_TEST_TMPDIR/code/bin/team-tokens"
  # Another export's files, one running by hand or a handoff's.
  mkdir -p "$TEAM_HOME/usage/home-pc/time" "$state"
  : >"$TEAM_HOME/usage/home-pc/2026-10-19.jsonl.tmp-0"
  : >"$state/usage-scan.json.tmp-0"

  # A deadline so short that the export is given its least, 10 s.
  run -0 --separate-stderr timeout --kill-after=5 60 "$BATS_TEST_TMPDIR/code/bin/team-checkpoint" --force --deadline 4
  assert_equal "$stderr" "team-checkpoint: warning: usage: the export was stopped after 10 s; the next checkpoint exports it"
  assert_equal "$(lease_json | jq -c .anchor)" "$(ledger_anchor dev)"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
  assert_equal "$(find "$TEAM_HOME/usage" "$state" -name '*.tmp-*' | sort)" "$(printf '%s\n' \
    "$TEAM_HOME/usage/home-pc/2026-10-19.jsonl.tmp-0" "$state/usage-scan.json.tmp-0" | sort)"

  # The heartbeat's stop of the checkpoint, its process group with it, takes the export along.
  rm "$BATS_TEST_TMPDIR/tokens.pid"
  timeout 300 "$BATS_TEST_TMPDIR/code/bin/team-checkpoint" --force --deadline 1000 >"$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
  pid=$!
  wait_for_condition 60 "the export to hang" test -s "$BATS_TEST_TMPDIR/tokens.pid"
  kill "$pid"
  wait "$pid" || true
  wait_for_condition 10 "the hung export to end" process_ended "$(<"$BATS_TEST_TMPDIR/tokens.pid")"
}

@test "an empty or a missing task directory is one line under the worktree's label, archives nothing and is no problem" {
  run_bin -0 team-open home feature feat work "Do the work"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_equal "$output" "team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD^) chore: checkpoint ledger and pushed dev
T1 home: $HOME/slots/home/1/.scratch/task is empty, so nothing was archived from home
T1 home: pushed wip/home/T1 $(git -C "${HOME:?}/slots/home/1" rev-parse --short=7 HEAD) (the branch head, no uncommitted changes)
usage: read 0 of 0 transcripts; no day file changed
team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD) chore: checkpoint and pushed dev
lease: home-pc anchored the lease at line $(lease_json | jq .anchor.lines), epoch 1"
  [[ ! -e $TEAM_HOME/tasks/T1/scratch ]]
  [[ -f $state/last-checkpoint ]]

  rmdir "$HOME/slots/home/1/.scratch/task"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" ""
  assert_equal "$(head -n 2 <<<"$output")" "team home: nothing new in the ledger
T1 home: $HOME/slots/home/1/.scratch/task is missing, so nothing was archived from home"
  [[ ! -e $TEAM_HOME/tasks/T1/scratch ]]
}

@test "the archive leaves out nested repositories, files over 1 MiB and names that may hold a secret, each named" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task
  echo "notes" >"$dir/notes.md"
  git init -q "$dir/clone"
  head -c 3M /dev/zero >"$dir/clone/tool.bin"
  git -C "${dir:?}/clone" add tool.bin
  git -C "${dir:?}/clone" commit -q -m "feat: tool"
  head -c 2M /dev/zero >"$dir/big.bin"
  echo "SECRET=1" >"$dir/.env.local"
  echo '{}' >"$dir/access.json"
  mkdir -p "$TEAM_HOME/machine"
  echo '{"secrets": [{"id": "discord-access-json", "target": ".claude/channels/discord/access.json"}]}' \
    >"$TEAM_HOME/machine/secrets.json"
  # An archive made before these were left out loses them on the next mirror.
  mkdir -p "$TEAM_HOME/tasks/T1/scratch"
  echo "old" >"$TEAM_HOME/tasks/T1/scratch/big.bin"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: clone (nested repository)
T1 home: left out of tasks/T1/scratch: big.bin (over 1 MiB)
T1 home: left out of tasks/T1/scratch: .env.local (may hold a secret)
T1 home: left out of tasks/T1/scratch: access.json (may hold a secret)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 | sort)" "./notes.md"
  # The checkpoint's commit holds the notes alone: no gitlink, no large file, no secret.
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r dev tasks/T1/scratch)" \
    "100644 blob $(git -C "${TEAM_HOME:?}" hash-object "$dir/notes.md")	tasks/T1/scratch/notes.md"
  # A file of exactly 1 MiB is not over it.
  head -c 1M /dev/zero >"$dir/big.bin"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 | sort)" "./big.bin
./notes.md"
}

@test "the archive leaves out bare repositories, dependency trees, directories of over 200 files and links, each named" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task
  echo "notes" >"$dir/notes.md"
  git init -q --bare "$dir/mirror.git"
  mkdir -p "$dir/tools/node_modules/a" "$dir/trial/front-end/src" "$dir/loose/notes" "$dir/kept"
  touch "$dir/tools/node_modules/a/1.js" "$dir/tools/node_modules/a/2.js" "$dir/tools/node_modules/3.js"
  # 201 files, counted through trial/'s subdirectories, its largest of which is left out; loose/
  # holds 201 of its own, so it is left out whole; kept/ holds exactly 200.
  touch "$dir/trial/front-end/src/"{1..150}.ts "$dir/trial/"{1..51}.txt "$dir/kept/"{1..200}.txt
  touch "$dir/loose/"{1..201}.txt "$dir/loose/notes/a.md"
  ln -s ../../front-end/node_modules "$dir/node_modules"
  ln -s notes.md "$dir/latest.md"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: mirror.git (nested repository)
T1 home: left out of tasks/T1/scratch: tools/node_modules (dependencies)
T1 home: left out of tasks/T1/scratch: loose (over 200 files)
T1 home: left out of tasks/T1/scratch: trial/front-end (over 200 files)
T1 home: left out of tasks/T1/scratch: latest.md (link)
T1 home: left out of tasks/T1/scratch: node_modules (link)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 -not -path './kept/*' -not -path './trial/*' | sort)" "./kept
./notes.md
./tools
./trial"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/trial" -mindepth 1 | wc -l)" "51"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/kept" -type f | wc -l)" "200"
}

@test "the archive leaves out videos, Playwright output and build output, each named, and keeps a probe beside a crowded directory" {
  run_bin -0 team-open home feature feat work "Do the work"
  git -C "${TEAM_HOME:?}" config core.hooksPath "$REPO_ROOT/bin/hooks/records-git"
  # No address at a real provider is written out (ci.yml's data job and gitleaks read this file).
  local provider=gmail.com dir=$HOME/slots/home/1/.scratch/task
  mkdir -p "$dir/work/probes" "$dir/work/tmp/pytest-0" "$dir/work/cache" "$dir/sweep-out/login" \
    "$dir/e2e/test-results/login-chromium" "$dir/e2e/playwright-report" "$dir/baseline/dist/assets"
  # A research task's probes, beside the 150 files its tests' TMPDIR left in work/tmp/ and 60 more
  # in work/cache/: the larger is left out, and the rest of work/ is kept.
  echo "it('saves once')" >"$dir/work/probes/autosave.test.ts"
  echo "findings" >"$dir/work/findings.md"
  touch "$dir/work/tmp/pytest-0/"{1..150}.json "$dir/work/cache/"{1..60}.json
  # A Playwright sweep's video, and an mp4, whose ftyp box reads as an image's to image_magic.
  printf '\x1a\x45\xdf\xa3webm' >"$dir/sweep-out/login/video.webm"
  printf '\0\0\0\x18ftypmp42' >"$dir/demo.MP4"
  echo "zip" >"$dir/e2e/test-results/login-chromium/trace.zip"
  echo "zip" >"$dir/e2e/trace.zip"
  echo "<html>" >"$dir/e2e/playwright-report/index.html"
  echo "test('login')" >"$dir/e2e/login.spec.ts"
  # A baseline build, its bundle naming a public provider's address, as T76's did.
  echo "/* @author ow <ow@$provider> */var a=1" >"$dir/baseline/dist/assets/index-Bgg7i7NB.js"
  echo "baseline" >"$dir/baseline/notes.md"
  echo "var a=1" >"$dir/vendor.min.js"
  echo "{}" >"$dir/app.js.map"
  echo "font" >"$dir/Inter.woff2"
  # An archive made before these were left out loses them on the next mirror.
  mkdir -p "$TEAM_HOME/tasks/T1/scratch/sweep-out/login"
  echo "old" >"$TEAM_HOME/tasks/T1/scratch/sweep-out/login/video.webm"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: work/tmp (over 200 files)
T1 home: left out of tasks/T1/scratch: demo.MP4 (video)
T1 home: left out of tasks/T1/scratch: sweep-out/login/video.webm (video)
T1 home: left out of tasks/T1/scratch: e2e/playwright-report (Playwright output)
T1 home: left out of tasks/T1/scratch: e2e/test-results (Playwright output)
T1 home: left out of tasks/T1/scratch: e2e/trace.zip (Playwright output)
T1 home: left out of tasks/T1/scratch: Inter.woff2 (build output)
T1 home: left out of tasks/T1/scratch: app.js.map (build output)
T1 home: left out of tasks/T1/scratch: baseline/dist (build output)
T1 home: left out of tasks/T1/scratch: vendor.min.js (build output)
T1 home: archived .scratch/task to tasks/T1/scratch"
  # The records hook takes the checkpoint's commit, which holds the text alone, the probe with it.
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch | grep -v /work/cache/)" "tasks/T1/scratch/baseline/notes.md
tasks/T1/scratch/e2e/login.spec.ts
tasks/T1/scratch/work/findings.md
tasks/T1/scratch/work/probes/autosave.test.ts"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch/work/cache | wc -l)" "60"
}

@test "a research task's work/probes/ is kept beside a smaller or equal sibling that crowds work/" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task
  mkdir -p "$dir/work/probes" "$dir/work/tmp"
  # The probes outnumber the files a run's TMPDIR left beside them, and still only work/tmp/ goes.
  touch "$dir/work/probes/"{1..120}.py "$dir/work/tmp/"{1..100}.json

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: work/tmp (over 200 files)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/work/probes" -type f | wc -l)" "120"

  # As many probes as tmp/ files, and a note that crowds work/ past 200: probes/ is still kept.
  rm "$dir/work/probes/"{101..120}.py
  echo "findings" >"$dir/work/findings.md"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: work/tmp (over 200 files)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/work/probes" -type f | wc -l)" "100"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/work" -maxdepth 1 | sort)" "$TEAM_HOME/tasks/T1/scratch/work
$TEAM_HOME/tasks/T1/scratch/work/findings.md
$TEAM_HOME/tasks/T1/scratch/work/probes"
}

@test "a research task's work/probes/ is kept beside more than ten small siblings that crowd work/" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task n
  # Per-topic notes, thirty directories of five files each beside 150 probes: bringing work/ to
  # 200 takes twenty of them, past the ten that elsewhere leave a directory out whole.
  mkdir -p "$dir/work/probes"
  touch "$dir/work/probes/"{1..150}.py
  for n in {01..30}; do
    mkdir "$dir/work/n$n"
    touch "$dir/work/n$n/"{1..5}.md
  done

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  local expected=''
  for n in {01..20}; do expected+="T1 home: left out of tasks/T1/scratch: work/n$n (over 200 files)"$'\n'; done
  assert_contains "$output" "${expected}T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/work/probes" -type f | wc -l)" "150"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/work" -type f | wc -l)" "200"
}

@test "a directory left out once its own crowded subdirectory was trimmed is named alone" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task
  mkdir -p "$dir/work/probes" "$dir/work/tmp/a" "$dir/work/tmp/b"
  # work/tmp/ is trimmed of a/ first, then left out of work/ whole, so a/ is not named apart.
  touch "$dir/work/probes/"{1..100}.py "$dir/work/tmp/a/"{1..150}.json "$dir/work/tmp/b/"{1..120}.json

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: work/tmp (over 200 files)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch/work" -mindepth 1 -maxdepth 1)" "$TEAM_HOME/tasks/T1/scratch/work/probes"
}

@test "a crowded directory of many small subdirectories is left out whole, in one line" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task
  # A cache's fan-out: 400 subdirectories of one file each, beside the probes. Leaving them out
  # one at a time would take 200 lines, and minutes of a count per subdirectory each.
  mkdir -p "$dir/work/probes" "$dir/work/cache/"{1..400}
  touch "$dir/work/probes/1.py"
  printf '%s\0' "$dir/work/cache/"{1..400}/entry | xargs -0 touch

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: work/cache (over 200 files)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(find "$TEAM_HOME/tasks/T1/scratch" -type f)" "$TEAM_HOME/tasks/T1/scratch/work/probes/1.py"
}

@test "a research task's probes take the archive's bounds as every kept path does" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task
  mkdir -p "$dir/work/probes/run" "$dir/work/probes/many"
  # A probe over 1 MiB, and a probe directory past 200 files, are left out; a small binary probe
  # that is no image, video or build output is kept, as such a file is anywhere.
  echo "def test_a(): pass" >"$dir/work/probes/test_a.py"
  head -c 1048577 /dev/zero >"$dir/work/probes/run/capture.log"
  printf '\0\1\2probe' >"$dir/work/probes/run/state.bin"
  touch "$dir/work/probes/many/"{1..201}.py

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: work/probes/many (over 200 files)
T1 home: left out of tasks/T1/scratch: work/probes/run/capture.log (over 1 MiB)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -type f | sort)" "./work/probes/run/state.bin
./work/probes/test_a.py"
}

@test "the archive leaves out every image anywhere in the task directory, named, and keeps the text beside it" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task
  mkdir -p "$dir/ui-check/reviewer-abc1234"
  echo "findings" >"$dir/ui-check/reviewer-abc1234/findings.md"
  echo "png" >"$dir/ui-check/reviewer-abc1234/menu-390x844.png"
  echo "webp" >"$dir/ui-check/reviewer-abc1234/dialog-1440x810.WEBP"
  # An archive made before images were left out loses them on the next mirror.
  mkdir -p "$TEAM_HOME/tasks/T1/scratch/ui-check/reviewer-abc1234"
  echo "old" >"$TEAM_HOME/tasks/T1/scratch/ui-check/reviewer-abc1234/menu-390x844.png"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: ui-check/reviewer-abc1234/dialog-1440x810.WEBP (image)
T1 home: left out of tasks/T1/scratch: ui-check/reviewer-abc1234/menu-390x844.png (image)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 | sort)" "./ui-check
./ui-check/reviewer-abc1234
./ui-check/reviewer-abc1234/findings.md"
  # The records hook, which refuses any image, takes the checkpoint's commit.
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch)" "tasks/T1/scratch/ui-check/reviewer-abc1234/findings.md"
}

@test "the archive leaves out a ui-check run's Lighthouse reports, an image among them named once, and keeps the run's text" {
  run_bin -0 team-open home feature feat work "Do the work"
  local run=$HOME/slots/home/1/.scratch/task/ui-check/reviewer-abc1234
  mkdir -p "$run/lighthouse/dialog"
  echo "findings" >"$run/findings.md"
  echo "{}" >"$run/lighthouse/dialog/report.json"
  echo "png" >"$run/lighthouse/dialog/screenshot.png"
  # An archive made before the reports were left out loses them on the next mirror.
  mkdir -p "$TEAM_HOME/tasks/T1/scratch/ui-check/reviewer-abc1234/lighthouse/dialog"
  echo "{}" >"$TEAM_HOME/tasks/T1/scratch/ui-check/reviewer-abc1234/lighthouse/dialog/report.json"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: ui-check/reviewer-abc1234/lighthouse (Lighthouse reports)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch)" "tasks/T1/scratch/ui-check/reviewer-abc1234/findings.md"
}

@test "the archive leaves out the task's stack logs, and an older archive loses them" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task
  mkdir -p "$dir/stack-logs"
  echo "notes" >"$dir/notes.md"
  echo "backend started" >"$dir/stack-logs/T1-home-1-backend.log"
  mkdir -p "$TEAM_HOME/tasks/T1/scratch/stack-logs"
  echo "backend started" >"$TEAM_HOME/tasks/T1/scratch/stack-logs/home-1-backend.log"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: stack-logs (stack logs)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch)" "tasks/T1/scratch/notes.md"
}

@test "the archive leaves out each file the records hook would refuse, named, and the checkpoint commits the rest with the hook on" {
  run_bin -0 team-open home feature feat work "Do the work"
  git -C "${TEAM_HOME:?}" config core.hooksPath "$REPO_ROOT/bin/hooks/records-git"
  # No address at a real provider is written out (ci.yml's data job and gitleaks read this file).
  local provider=gmail.com dir=$HOME/slots/home/1/.scratch/task
  git -C "${TEAM_HOME:?}" config user.email "Team.Owner@$provider"
  mkdir -p "$dir/t13"
  # A builder's audio fixture, whose compressed bytes happen to spell an address.
  printf '\0\0\0\x18\0\x7f\0\0zq.vb@%s\0\0\x01\x02' "$provider" >"$dir/t13/aac.m4a"
  echo "reply to ann.applicant@$provider" >"$dir/notes.md"
  echo "asked team.owner@$provider" >"$dir/owner.md"
  echo "the fixture writes to bo@example.com" >"$dir/fixture.md"
  # A PNG's signature and header, under an extension no image has.
  printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\x01' >"$dir/cover.bin"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: cover.bin (image)
T1 home: left out of tasks/T1/scratch: notes.md (email at a public provider)
T1 home: left out of tasks/T1/scratch: t13/aac.m4a (email at a public provider)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(cd "$TEAM_HOME/tasks/T1/scratch" && find . -mindepth 1 | sort)" "./fixture.md
./owner.md
./t13"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch)" "tasks/T1/scratch/fixture.md
tasks/T1/scratch/owner.md"
  assert_equal "$(team_tip)" "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  # The left-out files stay in the task directory as they are.
  assert_equal "$(cd "$dir" && find . -mindepth 1 -type f | sort)" "./cover.bin
./fixture.md
./notes.md
./owner.md
./t13/aac.m4a"
}

@test "the archive leaves out a text file the records hook reads as an image by its first bytes, as the hook does" {
  run_bin -0 team-open home feature feat work "Do the work"
  git -C "${TEAM_HOME:?}" config core.hooksPath "$REPO_ROOT/bin/hooks/records-git"
  local dir=$HOME/slots/home/1/.scratch/task
  # Text with no NUL byte whose first bytes are an image's signature to image_magic.
  echo "BM25 ranking notes" >"$dir/bm25.md"
  echo "GIF89a is the format's later version" >"$dir/gif.md"
  echo "GIF8? a question about the format" >"$dir/gif8.md"
  printf 'RIFF1234WEBP notes\n' >"$dir/riff.md"
  printf 'abcdftyp notes\n' >"$dir/ftyp.md"
  # The same words anywhere but the first bytes are text.
  printf 'notes\nBM25 ranking and an ftyp box\n' >"$dir/kept.md"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: bm25.md (image)
T1 home: left out of tasks/T1/scratch: ftyp.md (image)
T1 home: left out of tasks/T1/scratch: gif.md (image)
T1 home: left out of tasks/T1/scratch: gif8.md (image)
T1 home: left out of tasks/T1/scratch: riff.md (image)
T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch)" "tasks/T1/scratch/kept.md"
}

# What the archive leaves out of a directory, read from archive_left_out alone.

# logs_calls <cmd>...: each call of <cmd> from here on is one stub_calls lists, and runs the
# machine's own. First on PATH on macOS too, where the library puts Homebrew's tools first.
logs_calls() {
  local cmd
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  for cmd; do printf 'exec "%s" "$@"\n' "$(type -P "$cmd")" >"$STUB_FIXTURES/$cmd.sh"; done
  stub_command "$@"
}

# left_out <dir>...: run archive_left_out as a script does and set output to its lines,
# "<why>|<path>", a line break in a path as ~; of more than one directory, "== <its last part>"
# before each one's.
left_out() {
  run -0 bash -c 'set -euo pipefail
    code=$1
    shift
    dirs=("$@")
    set --
    source "$code/bin/lib/team.sh"
    for dir in "${dirs[@]}"; do
      ((${#dirs[@]} == 1)) || echo "== ${dir##*/}"
      archive_left_out "$dir" | tr "\n\t\0" "~|\n"
    done' left-out "$REPO_ROOT" "$@"
}

# bare_repo <dir>: what makes <dir> a repository by itself, HEAD, objects/ and refs/.
bare_repo() {
  mkdir -p "$1/objects" "$1/refs"
  echo "ref: refs/heads/dev" >"$1/HEAD"
}

@test "the archive's list starts no process for a folder, and two finds for a directory of plain text" {
  local dir=$BATS_TEST_TMPDIR/task n
  for n in {1..20}; do
    mkdir -p "$dir/work/part$n"
    echo "text $n" | tee "$dir/work/part$n/a.md" >"$dir/work/part$n/b.sh"
  done
  logs_calls test find
  left_out "$dir"
  assert_equal "$output" ""
  assert_equal "$(stub_calls test | wc -l)" 0
  assert_equal "$(stub_calls find | wc -l)" 2
}

@test "the archive's list names each shape of repository, the outermost once, and nothing that only looks like one" {
  local dir=$BATS_TEST_TMPDIR/task
  bare_repo "$dir/clone/.git"
  bare_repo "$dir/clone/vendor/inner/.git"
  # A linked worktree, whose name sorts between clone and what clone holds.
  mkdir -p "$dir/clone-2" "$dir/dangling"
  echo "gitdir: /nowhere" >"$dir/clone-2/.git"
  bare_repo "$dir/bare"
  bare_repo "$dir/node_modules/dep/.git"
  bare_repo "$dir/work/ui/.git"
  bare_repo "$dir/work/stack-logs/one/.git"
  bare_repo "$dir/work/[a] b*c/repo/.git"
  # A HEAD with no objects and refs beside it, and a .git that points at nothing.
  mkdir -p "$dir/plain/objects"
  echo "x" | tee "$dir/plain/HEAD" "$dir/HEAD" >"$dir/dangling/a.md"
  ln -s nowhere "$dir/dangling/.git"
  left_out "$dir"
  assert_equal "$output" "nested repository|bare
nested repository|clone
nested repository|clone-2
nested repository|node_modules/dep
nested repository|work/[a] b*c/repo
nested repository|work/stack-logs/one
nested repository|work/ui
dependencies|node_modules
link|dangling/.git"

  # One made at the task directory's own root is left out as the bare repository its .git is, or,
  # when it is none, by what it holds.
  mkdir "$BATS_TEST_TMPDIR/root" "$BATS_TEST_TMPDIR/broken"
  bare_repo "$BATS_TEST_TMPDIR/root/.git"
  left_out "$BATS_TEST_TMPDIR/root"
  assert_equal "$output" "nested repository|.git"
  mkdir "$BATS_TEST_TMPDIR/broken/.git"
  echo "x" >"$BATS_TEST_TMPDIR/broken/.git/a.webm"
  bare_repo "$BATS_TEST_TMPDIR/broken/.git/modules/one"
  left_out "$BATS_TEST_TMPDIR/broken"
  assert_equal "$output" "nested repository|.git/modules/one
video|.git/a.webm"
}

# alone <why> <path> [<bytes> [<named>]]: a file <path>, of <bytes> bytes when given, alone in the
# next directory of alone/, and in alone_wants what archive_left_out must say of it: <named>, the
# path itself by default, as <why>, or nothing when <why> is empty.
alone() {
  local dir name=${4:-${2//$'\n'/\~}}
  printf -v dir '%s/alone/%03d' "$BATS_TEST_TMPDIR" "$((alone_count += 1))"
  mkdir -p "$(dirname "$dir/$2")"
  if [[ -n ${3:-} ]]; then head -c "$3" /dev/zero | tr '\0' x >"$dir/$2"; else echo "x" >"$dir/$2"; fi
  alone_wants+="== ${dir##*/}"$'\n'"${1:+$1|$name$'\n'}"
}

@test "the archive's list takes each rule's path when it is the only one there" {
  local name dir=$BATS_TEST_TMPDIR/task alone_count=0 alone_wants='' provider=gmail.com
  for name in node_modules .venv venv __pycache__; do alone dependencies "a/$name/x" '' "a/$name"; done
  for name in webm mp4 m4v mov mkv avi; do alone video "a/v.$name"; done
  alone video "a/V.MP4"
  alone video $'a/two\nlines.mov'
  for name in test-results playwright-report blob-report; do alone 'Playwright output' "a/$name/x" '' "a/$name"; done
  for name in trace.zip TRACE.ZIP a.trace.zip a-trace.zip A-Trace.zip; do alone 'Playwright output' "a/$name"; done
  alone 'build output' a/dist/x '' a/dist
  for name in min.js min.mjs min.cjs min.css map ttf otf woff woff2 eot MIN.JS MAP; do alone 'build output' "a/b.$name"; done
  for name in png jpg jpeg gif webp bmp tif tiff ico svg heic heif avif PNG; do alone image "a/i.$name"; done
  alone 'may hold a secret' a/.env
  alone 'may hold a secret' a/server.pem
  alone '' a/just.txt 1048576
  alone 'over 1 MiB' a/big.txt 1048577
  alone 'over 1 MiB' a/bigger.txt 10000000
  # Names near a rule's, which no rule takes.
  for name in a.js a.zip map dist mov png; do alone '' "a/$name"; done
  left_out "$BATS_TEST_TMPDIR/alone/"*
  assert_equal "$output" "${alone_wants%$'\n'}"

  # A repository by its .git or by its HEAD, a link, an address, an image by its bytes alone, the
  # folders named at the root, and 200 files beside 201, a link among them.
  mkdir -p "$dir/links" "$dir/bytes" "$dir/ui/ui/a" "$dir/logs/stack-logs" "$dir/shots/ui-check/1/lighthouse" \
    "$dir/crowd-200/a/b" "$dir/crowd-201/a/b" "$dir/clone/a" "$dir/mail"
  echo "gitdir: /nowhere" >"$dir/clone/a/.git"
  bare_repo "$dir/bare/a"
  # No address at a real provider is written out (ci.yml's data job and gitleaks read this file).
  echo "reply to ann.applicant@${provider}" >"$dir/mail/a.txt"
  ln -s nowhere "$dir/links/a"
  printf '\x89PNG\r\n\x1a\n rest' >"$dir/bytes/a.txt"
  touch "$dir/crowd-200/a/b/"{1..200} "$dir/crowd-201/a/b/"{1..200}
  ln -s nowhere "$dir/crowd-201/a/b/201"
  left_out "$dir/"*
  assert_equal "$output" "== bare
nested repository|a
== bytes
image|a.txt
== clone
nested repository|a
== crowd-200
== crowd-201
over 200 files|a/b
== links
link|a
== logs
stack logs|stack-logs
== mail
email at a public provider|a.txt
== shots
Lighthouse reports|ui-check/1/lighthouse
== ui
UI capture|ui"
}

@test "the archive leaves out a repository in a build or Playwright folder, under that folder's reason" {
  run_bin -0 team-open home feature feat work "Do the work"
  local dir=$HOME/slots/home/1/.scratch/task name
  for name in dist test-results playwright-report blob-report; do
    git init -q "$dir/$name"
    echo "x" >"$dir/$name/a.md"
  done
  git init -q "$dir/e2e/test-results/clone"
  echo "notes" >"$dir/notes.md"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_equal "$(grep 'left out' <<<"$output")" "T1 home: left out of tasks/T1/scratch: blob-report (Playwright output)
T1 home: left out of tasks/T1/scratch: e2e/test-results (Playwright output)
T1 home: left out of tasks/T1/scratch: playwright-report (Playwright output)
T1 home: left out of tasks/T1/scratch: test-results (Playwright output)
T1 home: left out of tasks/T1/scratch: dist (build output)"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch)" "tasks/T1/scratch/notes.md"
}

# The calls of grep that look for an address, of those logs_calls logged: address_looks
# The log is read before this function's own grep, which it names too, is started.
address_looks() {
  local calls
  calls=$(stub_calls grep)
  grep -cF '{2,24}' <<<"$calls" || true
}

@test "the archive's list starts no process a file to know an image by its first bytes" {
  local dir=$BATS_TEST_TMPDIR/task n cmd
  mkdir "$BATS_TEST_TMPDIR/empty" "$dir"
  for n in {1..5}; do
    printf '\x89PNG\r\n\x1a\n rest' >"$dir/cover$n.bin"
    echo "BM25 ranking notes" >"$dir/rank$n.md"
    : >"$dir/empty$n.md"
    printf 'notes\nBM25 ranking and an ftyp box\n' >"$dir/kept$n.md"
  done
  logs_calls head od tr
  # What the library's start and left_out itself call.
  left_out "$BATS_TEST_TMPDIR/empty"
  local -A before=()
  for cmd in head od tr; do before[$cmd]=$(stub_calls "$cmd" | wc -l); done
  left_out "$dir"
  assert_equal "$output" "$(printf 'image|cover%s.bin\n' {1..5}; printf 'image|rank%s.md\n' {1..5})"
  for cmd in head od tr; do
    assert_equal "$cmd $(stub_calls "$cmd" | wc -l)" "$cmd $((2 * before[$cmd]))"
  done
}

@test "image_magic knows each signature by its bytes alone, from a file or a pipe, and reads no more than 16" {
  # <type> <signature in hex>, a type of - being none. Each is asked for as it stands, and cut one
  # byte short, gif's two, which leaves it none.
  local signatures="png 89504e47
jpeg ffd8ff
gif 4749463837
webp 524946460a00ff8057454250
bmp 424d
tiff 49492a00
tiff 4d4d002a
ico 00000100
heif 0000001866747970" cases='' type hex n
  while read -r type hex; do
    [[ $type != gif ]] || cases+="- ${hex%????}"$'\n'
    cases+="$type $hex"$'\n'"$type ${hex}00ff80"$'\n'"$type ${hex}0000000000000000000000000000000000000000"$'\n'
    [[ $type == gif ]] || cases+="- ${hex%??}"$'\n'
  done <<<"$signatures"
  # Another byte where a signature has a zero, and a zero where it has another.
  cases+="- 49492a01
- 4d4d012a
- 01000100
- 00010100
- 00000101
- 00504e47
- 890050470d0a1a0a
- 00d8ff
- 4700463837
- 4200
- 4d4d0000
- 0000001800747970
- 52494646000000000057454250
- 20424d
- 0a424d
- 74657874
"
  # Every byte is two digits wherever it stands: heif's are its fifth to its eighth.
  for n in {0..255}; do
    printf -v hex '%02x' "$n"
    cases+="heif ${hex}${hex}${hex}${hex}66747970"$'\n'
  done
  run -0 bash -c 'set -euo pipefail
    cases=$2 dir=$3
    source "$1/bin/lib/team.sh"
    while read -r want hex; do
      printf "%b" "$(sed "s/../\\\\x&/g" <<<"$hex")" >"$dir/bytes"
      got=$(image_magic <"$dir/bytes") piped=$(cat "$dir/bytes" | image_magic)
      [[ "${got:--} ${piped:--}" == "$want $want" ]] || echo "$hex: want $want, got ${got:--}, from a pipe ${piped:--}"
    done <<<"$cases"
    [[ -z $(image_magic </dev/null) && -z $(: | image_magic) ]] || echo "an empty input has a type"
    printf "0123456789abcdefREST" >"$dir/bytes"
    echo "after a file: $({ image_magic; cat; } <"$dir/bytes")"
    echo "after a pipe: $(cat "$dir/bytes" | { image_magic; cat; })"' \
    magic "$REPO_ROOT" "${cases%$'\n'}" "$BATS_TEST_TMPDIR"
  assert_equal "$output" "after a file: REST
after a pipe: REST"
}

@test "the archive's list finds every file's addresses by one grep, and judges one that stands in many places once" {
  # No address at a real provider is written out (ci.yml's data job and gitleaks read this file).
  local dir=$BATS_TEST_TMPDIR/task provider=gmail.com n
  git -C "${TEAM_HOME:?}" config user.email "Team.Owner@$provider"
  mkdir -p "$dir/sub"
  for n in {1..5}; do echo "ann.applicant@$provider, ann.applicant@$provider and bo@example.com" >"$dir/mail$n.md"; done
  # Beside bytes that are no text, and after another address.
  printf '\0\0\0\x18\0\x7f\0\0zq.vb@%s\0\0\x01\x02' "$provider" >"$dir/sub/aac.bin"
  printf 'bo@example.com\nx ann.applicant@%s' "$provider" >"$dir/sub/last.md"
  echo "asked team.owner@$provider, then team.owner@$provider" >"$dir/owner.md"
  echo "bo@example.com, git@github.com and logo@2x.png" >"$dir/fixture.md"
  echo "ann.applicant@$provider" >"$dir/server.pem"
  # No @ here has a domain and its ending after it.
  echo "ssh git@localhost, at 3 @ 5" >"$dir/at.md"
  logs_calls grep tr
  run -0 bash -c 'set -euo pipefail
    dir=$2 log=$3
    source "$1/bin/lib/team.sh"
    eval "judged_$(declare -f email_kind)"
    email_kind() { echo "${1%@*}" >>"$log"; judged_email_kind "$@"; }
    archive_left_out "$dir" | tr "\n\t\0" "~|\n"' once "$REPO_ROOT" "$dir" "$BATS_TEST_TMPDIR/judged"
  assert_equal "$output" "may hold a secret|server.pem
$(printf 'email at a public provider|mail%s.md\n' {1..5})
email at a public provider|sub/aac.bin
email at a public provider|sub/last.md"
  assert_equal "$(address_looks)" 1
  # Only the ten files with an @, a domain and its ending are read again, one process each.
  assert_equal "$(stub_calls tr | grep -cF '["-cs",')" 10
  assert_equal "$(sort "$BATS_TEST_TMPDIR/judged")" "ann.applicant
bo
git
logo
team.owner
zq.vb"
}

@test "a file the archive's list cannot read, or that goes before it is read, is not said, and the others are still named" {
  local dir=$BATS_TEST_TMPDIR/task provider=gmail.com name grep
  grep=$(type -P grep)
  mkdir "$dir"
  for name in a closed gone z; do echo "ann.applicant@$provider" >"$dir/$name.md"; done
  chmod 000 "$dir/closed.md"
  logs_calls grep
  # gone.md is there for the walk and for the look for files that may hold an address, and goes
  # before the look for their addresses.
  sed -i "1i [[ \$1 != -saElZ ]] || { '$grep' \"\$@\" || true; rm -f '$dir/gone.md'; exit 0; }" \
    "$STUB_FIXTURES/grep.sh"
  left_out "$dir"
  assert_equal "$output" "email at a public provider|a.md
email at a public provider|z.md"
  [[ ! -e $dir/gone.md ]]
}

@test "the archive's list searches a file of one very long line in seconds" {
  local dir=$BATS_TEST_TMPDIR/task provider=gmail.com
  mkdir "$dir"
  one_long_line "bo@example.com" "ann.applicant@$provider" >"$dir/log.json"
  run -0 timeout 30 bash -c 'set -euo pipefail
    code=$1 dir=$2
    set --
    source "$code/bin/lib/team.sh"
    archive_left_out "$dir" | tr "\t\0" "|\n"' long "$REPO_ROOT" "$dir"
  assert_equal "$output" "email at a public provider|log.json"
}

@test "the archive's list names long lines' files, and text_emails finds in them what one grep does" {
  # No address at a real provider is written out (ci.yml's data job and gitleaks read this file).
  local dir=$BATS_TEST_TMPDIR/task provider=gmail.com ann bo long all=$BATS_TEST_TMPDIR/all file
  ann=ann.applicant@$provider bo=bo.applicant@$provider
  long=$(printf 'the quick brown fox. %.0s' {1..200})
  mkdir "$dir"
  echo "$ann $long" >"$dir/start.md"
  printf '%s %s' "$long" "$ann" >"$dir/end.md"
  echo "$long,\"$ann\",$long" >"$dir/middle.md"
  echo "$long $ann,$bo $long" >"$dir/two.md"
  printf '\xff%s\xfe\x80\n' "$ann" >"$dir/bytes.md"
  printf 'ann.applicant@\n%s ann.applicant@%s\n.com\n' "$provider" "${provider%.com}" >"$dir/broken.md"
  printf '\0\0%s\0x@y\0' "$ann" >"$dir/nul.md"
  echo "$ann" >"$dir/a space.md"
  echo "$ann" >"$dir/a line"$'\n'"break.md"
  # Lines that look like the marks between files.
  printf '#9\n#1\n%s\n' "$ann" >"$dir/marks.md"
  left_out "$dir"
  assert_equal "$output" "$(printf 'email at a public provider|%s\n' 'a line~break.md' \
    'a space.md' bytes.md end.md marks.md middle.md nul.md start.md two.md)"
  for file in "$dir"/*; do
    cat "$file"
    echo
  done >"$all"
  run -0 bash -c 'set -euo pipefail
    code=$1 all=$2
    set --
    source "$code/bin/lib/team.sh"
    diff <(LC_ALL=C grep -aoE "$DATA_EMAIL" "$all") <(text_emails <"$all")
    refused_emails records <"$all"' refused "$REPO_ROOT" "$all"
  assert_equal "$output" "10 email addresses at a public provider"
}

@test "the archive's list judges a name with a line break, a colon, a dash and a space by its bytes, size, name and addresses" {
  local dir=$BATS_TEST_TMPDIR/task provider=gmail.com odd=$'- a: b\nc'
  mkdir -p "$dir/$odd"
  printf '\x89PNG\r\n\x1a\n rest' >"$dir/$odd image"
  echo "BM25 ranking notes" >"$dir/$odd/$odd text"
  head -c 1048577 /dev/zero | tr '\0' x >"$dir/$odd big"
  echo "ann.applicant@$provider" >"$dir/$odd mail"
  echo "ann.applicant@$provider" >"$dir/$odd/$odd mail"
  echo "bo@example.com" >"$dir/$odd kept"
  echo "x" >"$dir/- a: b.pem"
  # secret_paths prints a path a line, so one with a line break is named in its parts.
  echo "x" >"$dir/$odd.pem"
  left_out "$dir"
  assert_equal "$output" "image|- a: b~c image
image|- a: b~c/- a: b~c text
over 1 MiB|- a: b~c big
may hold a secret|- a: b
may hold a secret|- a: b.pem
may hold a secret|c.pem
email at a public provider|- a: b~c mail
email at a public provider|- a: b~c/- a: b~c mail"
}

@test "the archive's list counts a crowded folder's files whatever order they are listed in" {
  local dir=$BATS_TEST_TMPDIR/task n
  mkdir -p "$dir/turns" "$dir/many/subs" "$dir/deep/a/b"
  # Files and folders made, so listed, in turns: 90 files of its own and 45 in as many folders.
  for n in {101..145}; do
    touch "$dir/turns/f$n-1"
    mkdir "$dir/turns/s$n"
    touch "$dir/turns/s$n/one" "$dir/turns/f$n-2"
  done
  # 30 folders of 10, and 201 files under two folders that hold none themselves.
  for n in {101..130}; do
    mkdir "$dir/many/subs/s$n"
    touch "$dir/many/subs/s$n/"{1..10}
  done
  touch "$dir/deep/a/b/"{1..201}
  touch "$dir/turns/g"{1..65}
  left_out "$dir"
  assert_equal "$output" "over 200 files|deep/a/b
$(printf 'over 200 files|many/subs/s%s\n' {101..110})"

  # The 201st file of turns costs it one folder.
  touch "$dir/turns/g66"
  left_out "$dir"
  assert_equal "$output" "over 200 files|deep/a/b
$(printf 'over 200 files|many/subs/s%s\n' {101..110})
over 200 files|turns/s101"
}

@test "the archive's list looks for a crowded folder's subfolders without going through every folder again" {
  local dir=$BATS_TEST_TMPDIR/task deep steps=()
  mkdir -p "$dir/wide/"{101..400}
  for deep in "$dir/wide/"*; do : >"$deep/one"; done
  # 201 files under 5 folders one inside the other, then under 25: each of them is crowded.
  for deep in a/a/a/a/a a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a/a; do
    mkdir -p "$dir/$deep"
    touch "$dir/$deep/"{1..201}
    # Bash's own steps, a line of its trace each, since the search starts no program.
    run -0 bash -c 'code=$1 dir=$2 log=$3
      set --
      source "$code/bin/lib/team.sh"
      exec {trace}>"$log"
      BASH_XTRACEFD=$trace
      set -x
      archive_left_out "$dir" >"$log.out"
      set +x
      tr "\0\t" "\n|" <"$log.out"' steps "$REPO_ROOT" "$dir" "$BATS_TEST_TMPDIR/trace"
    assert_equal "$output" "over 200 files|$deep
over 200 files|wide"
    steps+=("$(wc -l <"$BATS_TEST_TMPDIR/trace")")
    rm "$dir/$deep/"*
  done
  # 20 more crowded folders beside 300 others: a look at each of the 300 for each would be 6000
  # steps.
  ((steps[1] - steps[0] < 3000)) || fail "20 more crowded folders took $((steps[1] - steps[0])) more steps"
}

# mirror <dir>: mirror <dir> into tasks/T1/scratch by archive_task_dir, as a script does, and set
# output to its lines, stderr's too, its exit status and how many temporary files it made.
mirror() {
  run -0 bash -c 'set -euo pipefail
    dir=$2 calls=$3
    source "$1/bin/lib/team.sh"
    [[ -e $calls ]] || : >"$calls"
    before=$(wc -l <"$calls")
    rc=0
    archive_task_dir "$dir" home tasks/T1/scratch 2>&1 || rc=$?
    echo "exit $rc, $(($(wc -l <"$calls") - before)) temporary files"' \
    mirror "$REPO_ROOT" "$1" "$STUB_CALLS/mktemp.log"
}

@test "a mirror makes no temporary file, and leaves out what a rule with a wildcard or a backslash names, that path alone" {
  local dir=$BATS_TEST_TMPDIR/task archive=${TEAM_HOME:?}/tasks/T1/scratch
  mkdir -p "$dir"
  logs_calls mktemp
  echo "notes" >"$dir/notes.md"
  mirror "$dir"
  assert_equal "$output" "exit 0, 0 temporary files"
  assert_equal "$(ls "$archive")" "notes.md"

  touch "$dir/a*b.png" "$dir/"'c[d]\e.png' "$dir/f\\g.png" "$dir/"$'- h\ni.png'
  echo "x" | tee "$dir/aXb.png.md" "$dir/cd.md" >"$dir/f.md"
  mirror "$dir"
  assert_equal "$output" "left out of tasks/T1/scratch: - h
i.png (image)
left out of tasks/T1/scratch: a*b.png (image)
left out of tasks/T1/scratch: c[d]\\e.png (image)
left out of tasks/T1/scratch: f\\g.png (image)
exit 0, 0 temporary files"
  assert_equal "$(ls "$archive")" "aXb.png.md
cd.md
f.md
notes.md"
}

@test "a mirror that fails says the first line of why, once, and exits 2 with no temporary file" {
  local dir=$BATS_TEST_TMPDIR/task why long
  mkdir -p "$dir"
  echo "notes" >"$dir/notes.md"
  logs_calls mktemp
  mkdir -p "${TEAM_HOME:?}/tasks"
  echo "a file" >"$TEAM_HOME/tasks/T1"
  why=$(mkdir -p "$TEAM_HOME/tasks/T1/scratch" 2>&1) || true
  assert_contains "$why" "mkdir: "
  mirror "$dir"
  assert_equal "$output" "cannot mirror $dir into tasks/T1/scratch: $why
exit 2, 0 temporary files"

  # One that ends before it has read its rules, which are more than a pipe holds, with SIGPIPE
  # ignored, as systemd starts a service.
  rm "$TEAM_HOME/tasks/T1"
  printf -v long '%0200d' 0
  touch "$dir/$long"{1..400}.png
  stub_command rsync
  stub_script rsync <<<$'printf \'\\nrsync: the first\\nrsync: the second\\n\' >&2; exit 23'
  trap '' PIPE
  mirror "$dir"
  assert_equal "$(tail -n 2 <<<"$output")" "cannot mirror $dir into tasks/T1/scratch: rsync: the first
exit 2, 0 temporary files"
  assert_equal "$(grep -vc '^left out of ' <<<"$output")" 2

  # Nor is what its rules' writer meets a reason, when it says nothing itself.
  stub_script rsync <<<'exit 23'
  mirror "$dir"
  trap - PIPE
  assert_equal "$(tail -n 2 <<<"$output")" "cannot mirror $dir into tasks/T1/scratch: no reason given
exit 2, 0 temporary files"
}

# Of the calls of git that logs_calls logged, how many read refs of the origin's wip/: wip_reads
wip_reads() {
  stub_calls git | grep -c '"ls-remote",.*"refs/heads/wip/' || true
}

@test "one read of the origin's wip refs serves every worktree, and none is made when none is taken" {
  local n
  for n in 1 2 3; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
    echo "change $n" >"$HOME/slots/home/$n/change.txt"
  done
  logs_calls git
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$(grep -c ': pushed wip/home/T[123] ' <<<"$output")" 3
  assert_equal "$(wip_reads)" 1

  # The next finds each worktree's own ref in that one answer.
  echo "more" >>"$HOME/slots/home/2/change.txt"
  rm "$STUB_CALLS/git.log"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$(grep -oE 'T[123] home: (pushed )?wip/home/T[123]( is up to date)?' <<<"$output")" "T1 home: wip/home/T1 is up to date
T2 home: pushed wip/home/T2
T3 home: wip/home/T3 is up to date"
  assert_equal "$(wip_reads)" 1

  # Past the deadline, and with each worktree on another branch, there is nothing to ask for.
  rm "$STUB_CALLS/git.log"
  run_bin -0 --separate-stderr team-checkpoint --force --deadline 0
  for n in 1 2 3; do git -C "${HOME:?}/slots/home/$n" switch -q -c "other$n"; done
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$(grep -c ': skipped: ' <<<"$output")" 3
  assert_equal "$(wip_reads)" 0
}

@test "when the one read of the wip refs is refused nothing is said of it and each worktree asks for its own, one refused there failing alone" {
  local n
  for n in 1 2 3; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
    echo "change $n" >"$HOME/slots/home/$n/change.txt"
  done
  logs_calls git
  cat - "$STUB_FIXTURES/git.sh" >"$BATS_TEST_TMPDIR/git.sh" <<STUB
case " \$* " in
  *' ls-remote '*' refs/heads/wip/* '* | *' ls-remote '*' refs/heads/wip/home/T2 '*)
    echo "\$*" >>"$STUB_CALLS/refused.log"
    echo "fatal: the test refuses this read" >&2
    exit 128
    ;;
esac
STUB
  mv "$BATS_TEST_TMPDIR/git.sh" "$STUB_FIXTURES/git.sh"
  run_bin -1 --separate-stderr team-checkpoint
  assert_equal "$stderr" "team-checkpoint: T2 home: cannot read wip/home/T2 on the team home's origin: the test refuses this read"
  assert_equal "$(stub_calls refused | wc -l)" 2
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T1
refs/heads/wip/home/T3"
}

# acts_first <cmd>: each later call of <cmd>, a stub with a script, runs the Bash on stdin first.
acts_first() {
  cat - "$STUB_FIXTURES/$1.sh" >"$BATS_TEST_TMPDIR/$1.sh"
  mv "$BATS_TEST_TMPDIR/$1.sh" "$STUB_FIXTURES/$1.sh"
}

# logs_lookups: each call of team from here on is one that stub_calls stub-team lists.
logs_lookups() {
  stub_script stub-team <<<"exec \"$TEAM_CLI\" \"\$@\""
  stub_command stub-team
  export TEAM_CLI=$BATS_TEST_TMPDIR/stubs/stub-team
}

# work_in <slot> <n>: a change to keep and a file to archive in <slot>, each of them new with <n>.
work_in() {
  echo "change $2" >"$HOME/slots/$1/change.txt"
  echo "spec $2" >"$HOME/slots/$1/.scratch/task/spec.md"
}

@test "three worktrees of a project with nothing to push take one lookup of its task directory, one read of the secret targets and one repository made ready" {
  local n
  for n in 1 2 3; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
    work_in "home/$n" "$n"
  done
  mkdir -p "$TEAM_HOME/machine"
  echo '{"secrets": [{"id": "one", "target": ".config/token.txt"}]}' >"$TEAM_HOME/machine/secrets.json"
  run_bin -0 --separate-stderr team-checkpoint
  logs_calls git jq rm
  logs_lookups
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" ""
  assert_equal "$(grep -c ' is up to date ' <<<"$output")" 3
  assert_equal "$(grep -c ': archived ' <<<"$output")" 3
  assert_equal "$(stub_calls stub-team | grep '"task_dir"')" '["project","home","task_dir"]'
  assert_equal "$(stub_calls jq | grep -cF '.secrets[]?.target')" 1
  # One is made, and each time it is made ready for a worktree its old shallow file goes.
  assert_equal "$(stub_calls git | grep -c '"init",.*"--bare",.*/borrow.git"')" 1
  assert_equal "$(stub_calls rm | grep -c '/borrow.git/shallow"')" 1
}

@test "a task directory and a secret target changed while a checkpoint is at its first worktree are followed from there on" {
  local n
  for n in 1 2; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
    work_in "home/$n" "$n"
    echo "token $n" >"$HOME/slots/home/$n/token.txt"
    echo "token $n" >"$HOME/slots/home/$n/.scratch/task/token.txt"
    mkdir -p "$HOME/slots/home/$n/.scratch/next"
    echo "next $n" >"$HOME/slots/home/$n/.scratch/next/next.md"
    echo "token $n" >"$HOME/slots/home/$n/.scratch/next/token.txt"
  done
  mkdir -p "$TEAM_HOME/machine"
  echo '{"secrets": [{"id": "one", "target": ".config/other.txt"}]}' >"$TEAM_HOME/machine/secrets.json"
  echo '{"secrets": [{"id": "one", "target": ".config/token.txt"}]}' >"$BATS_TEST_TMPDIR/secrets.next"
  sed '0,/^task_dir = .*/s//task_dir = ".scratch\/next"/' "$TEAM_HOME/projects.toml" >"$BATS_TEST_TMPDIR/projects.next"
  logs_calls git
  # The first git add in a worktree is the first one's snapshot, made after its archive.
  acts_first git <<STUB
case "\${GIT_DIR:-} \$* " in
  */worktrees/*' add -A '*)
    cp "$BATS_TEST_TMPDIR/secrets.next" "$TEAM_HOME/machine/secrets.json"
    cp "$BATS_TEST_TMPDIR/projects.next" "$TEAM_HOME/projects.toml"
    ;;
esac
STUB
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_equal "$(grep -E '^T[12] home: (archived|left out)' <<<"$output")" "T1 home: archived .scratch/task to tasks/T1/scratch
T1 home: left out of wip/home/T1, as files that may hold a secret: token.txt
T2 home: left out of tasks/T2/scratch: token.txt (may hold a secret)
T2 home: archived .scratch/next to tasks/T2/scratch
T2 home: left out of wip/home/T2, as files that may hold a secret: token.txt"
  assert_equal "$(cd "$TEAM_HOME/tasks" && find T1/scratch T2/scratch -type f | sort)" "T1/scratch/spec.md
T1/scratch/token.txt
T2/scratch/next.md"
  for n in 1 2; do
    assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only "wip/home/T$n" | paste -sd ' ')" ".gitignore README.md change.txt"
  done
}

@test "a registry lookup that fails is said for each worktree of its project, asked for each, and each one's work is still pushed" {
  local n
  for n in 1 2; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
    work_in "home/$n" "$n"
  done
  run_bin -0 team-open site feature feat work3 "Work 3"
  work_in site/1 3
  logs_lookups
  acts_first stub-team <<'STUB'
if [[ "$*" == "project home task_dir" ]]; then
  echo "team project: the test refuses this lookup" >&2
  exit 1
fi
STUB
  run_bin -1 --separate-stderr team-checkpoint
  assert_equal "$stderr" "team-checkpoint: T1 home: cannot read home from the registry: the test refuses this lookup
team-checkpoint: T2 home: cannot read home from the registry: the test refuses this lookup"
  assert_equal "$(grep -c ': pushed wip/' <<<"$output")" 3
  assert_equal "$(grep ': archived ' <<<"$output")" "T3 site: archived .scratch/task to tasks/T3/scratch"
}

@test "a repository that cannot be made ready for a worktree is its failure when it has something to push, and none when it is up to date" {
  run_bin -0 team-open home feature feat work1 "Work 1"
  work_in home/1 1
  run_bin -0 team-open site feature feat work2 "Work 2"
  work_in site/1 2
  run_bin -0 --separate-stderr team-checkpoint
  # Making it ready for a worktree of a shallow repository copies that one's shallow file.
  : >"$site/.git/shallow"
  fails_on_call cp /borrow.git/shallow
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" ""
  assert_contains "$output" "T2 site: wip/site/T2 is up to date"
  work_in site/1 changed
  work_in home/1 changed
  run_bin -1 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" "team-checkpoint: T2 site: cannot snapshot wip/site/T2: exit 5"
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_contains "$output" "T2 site: archived .scratch/task to tasks/T2/scratch"
}

@test "when the one read of the wip refs fails each worktree's own read and push go through a repository that borrows its own objects" {
  run_bin -0 team-open home feature feat work1 "Work 1"
  work_in home/1 1
  run_bin -0 team-open site feature feat work2 "Work 2"
  work_in site/1 2
  logs_calls git
  # Each ls-remote and push of a wip ref is logged with the objects its repository borrows.
  acts_first git <<STUB
for arg; do case \$arg in --git-dir=*/borrow.git) borrowed=\$(cat "\${arg#--git-dir=}/objects/info/alternates" 2>/dev/null) || true ;; esac; done
case " \$* " in
  *' ls-remote '*' refs/heads/wip/* '*) exit 128 ;;
  *' ls-remote '*' refs/heads/wip/'*) echo "read \$borrowed" >>"$STUB_CALLS/borrowed.log" ;;
  *' push '*'/borrow.git '* | *'/borrow.git '*' push '*) echo "push \$borrowed" >>"$STUB_CALLS/borrowed.log" ;;
esac
STUB
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_equal "$(grep -c ': pushed wip/' <<<"$output")" 2
  assert_equal "$(stub_calls borrowed)" "read $home/.git/objects
push $home/.git/objects
read $site/.git/objects
push $site/.git/objects"
}

@test "the secret targets come from their file and never from the environment" {
  run_bin -0 team-open home feature feat work "Do the work"
  work_in home/1 1
  echo "token" >"$HOME/slots/home/1/token.txt"
  echo "token" >"$HOME/slots/home/1/.scratch/task/token.txt"
  mkdir -p "$TEAM_HOME/machine"
  local text='{"secrets": [{"id": "one", "target": ".config/token.txt"}]}'
  printf '%s' "$text" >"$TEAM_HOME/machine/secrets.json"
  SECRET_TARGETS='[]' SECRET_TARGETS_TEXT=$text run_bin -0 --separate-stderr team-checkpoint
  assert_contains "$output" "T1 home: left out of tasks/T1/scratch: token.txt (may hold a secret)"
  assert_contains "$output" "T1 home: left out of wip/home/T1, as files that may hold a secret: token.txt"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only wip/home/T1 | paste -sd ' ')" ".gitignore README.md change.txt"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1/scratch)" "tasks/T1/scratch/spec.md"
}

@test "secret targets that could not be read are kept for no later call, whose own read then counts" {
  mkdir -p "$TEAM_HOME/machine"
  local file=$TEAM_HOME/machine/secrets.json
  # jq fails at the first read of a good file, as when the machine is out of memory.
  echo '{"secrets": [{"id": "one", "target": ".config/token.txt"}]}' >"$file"
  secrets_twice() {
    run -0 --separate-stderr bash -c 'set -euo pipefail
      code=$1 fail_first=$2
      set --
      source "$code/bin/lib/team.sh"
      log=$BATS_TEST_TMPDIR/targets.log
      : >"$log"
      jq() {
        if [[ "$*" == *".secrets[]?.target"* ]]; then
          echo read >>"$log"
          (($(wc -l <"$log") > fail_first)) || return 5
        fi
        command jq "$@"
      }
      for turn in first second; do
        secret_targets
        echo "$turn: $(printf "%s\0" token.txt notes.md x.pem | secret_paths | paste -sd " ")"
      done
      echo "$(wc -l <"$log") reads"' secrets "$REPO_ROOT" "$1"
  }
  secrets_twice 0
  assert_equal "$output" "first: token.txt x.pem
second: token.txt x.pem
1 reads"
  secrets_twice 2
  assert_equal "$output" "first: x.pem
second: token.txt x.pem
3 reads"

  # A file jq cannot parse is asked of it again at each call, the same text or not.
  echo '{"secrets": [{"target": ".config/token.txt"}' >"$file"
  secrets_twice 0
  assert_equal "$output" "first: x.pem
second: x.pem
4 reads"
  # So is one with a NUL byte, whose text Bash cannot hold, and one that is missing.
  printf '{"secrets": []}\0' >"$file"
  secrets_twice 0
  assert_equal "${lines[0]}" "first: x.pem"
  rm "$file"
  secrets_twice 0
  assert_equal "$output" "first: x.pem
second: x.pem
2 reads"
}

@test "a snapshot works out once what it leaves out, after git add, so a secret file made just before it is out and named" {
  run_bin -0 team-open home feature feat work "Do the work"
  local wt=$HOME/slots/home/1
  echo "new" >"$wt/new.txt"
  echo "pem" >"$wt/server.pem"
  logs_calls git
  cat - "$STUB_FIXTURES/git.sh" >"$BATS_TEST_TMPDIR/git.sh" <<STUB
case " \$* " in
  *' add -A '*) echo "key" >"$wt/late.key" ;;
  *' ls-files -z --others '*) echo "\$*" >>"$STUB_CALLS/others.log" ;;
esac
STUB
  mv "$BATS_TEST_TMPDIR/git.sh" "$STUB_FIXTURES/git.sh"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$(grep 'left out of wip' <<<"$output")" "T1 home: left out of wip/home/T1, as files that may hold a secret: late.key server.pem"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only wip/home/T1 | paste -sd ' ')" ".gitignore README.md new.txt"
  assert_equal "$(stub_calls others | wc -l)" 1

  # The same tree with the names' file and without it, whose names are then nowhere.
  run -0 bash -c 'source "$1/bin/lib/team.sh"; worktree_tree "$2"; worktree_tree "$2" "$3"' tree "$REPO_ROOT" "$wt" "$BATS_TEST_TMPDIR/names"
  local tree
  tree=$(git -C "${team_origin:?}" rev-parse "wip/home/T1^{tree}")
  assert_equal "$output" "$tree
$tree"
  assert_equal "$(<"$BATS_TEST_TMPDIR/names")" "late.key
server.pem"
}

@test "--cpu ends the output with where the checkpoint's CPU time went, a failed one's too" {
  local group='[0-9]+\.[0-9]{3} s' line n
  line="^cpu: ledger $group, archives $group \(T[12] $group\), mirrors $group \(T[12] $group\), snapshots $group \(T[12] $group\), pushes $group \(T[12] $group\), usage $group, records $group, rest $group$"
  for n in 1 2; do
    run_bin -0 team-open home feature feat "work$n" "Work $n"
    echo "change $n" >"$HOME/slots/home/$n/change.txt"
    echo "spec $n" >"$HOME/slots/home/$n/.scratch/task/spec.md"
  done
  run_bin -0 --separate-stderr team-checkpoint --cpu
  assert_equal "$stderr" ""
  [[ ${lines[-1]} =~ $line ]]
  assert_equal "$(grep -c '^cpu: ' <<<"$output")" 1
  # No group whose work was done is empty.
  [[ ${lines[-1]} != *" 0.000 s"* ]]

  # A group that did nothing for a worktree names none: the pushes with every ref up to date, the
  # one read of them being no worktree's, and each group with every worktree past the deadline.
  run_bin -0 --separate-stderr team-checkpoint --force --cpu
  assert_equal "$(grep -c ': wip/home/T[12] is up to date' <<<"$output")" 2
  [[ ${lines[-1]} == *"), pushes "+([0-9.])" s, usage "* ]]
  run_bin -0 --separate-stderr team-checkpoint --force --cpu --deadline 0
  [[ ${lines[-1]} == "cpu: ledger "*" s, archives 0.000 s, mirrors 0.000 s, snapshots 0.000 s, pushes 0.000 s, usage "* ]]

  ln -s "$(type -P false)" "$team_origin/hooks/pre-receive"
  echo "more" >>"$HOME/slots/home/1/change.txt"
  run_bin -1 --separate-stderr team-checkpoint --force --cpu
  [[ ${lines[-1]} =~ $line ]]
}

@test "the checkpoint's CPU split and its stage lines add up to the whole run's time and start no process" {
  [[ $(id -u) != 0 ]] || skip "root has no process limit"
  # Its three functions alone, with no process allowed, so a fork or a command fails.
  run -0 bash -c '
    code=$1 scratch=$2
    set --
    set -euo pipefail
    source "$code/bin/lib/team.sh"
    eval "$(sed -n "/^declare -A cpu_ms=/p; /^cpu_at=/p; /^cpu_to() {/,/^}/p; /^cpu_say() {/,/^}/p; /^stage() {/,/^}/p" "$code/bin/team-checkpoint")"
    cpu=1 deadline=1 stage_zero=0
    printf "0\t0\tlock\n" >"$scratch/stage"
    ulimit -u 0
    for ((i = 0; i < 200000; i++)); do :; done
    cpu_to archives "T7 home" 5
    cpu_to archives "T8 home--02" 9
    cpu_to mirrors "T7 home"
    ((cpu_ms[mirrors] > 0))
    cpu_say
    ((14 + cpu_ms[mirrors] + cpu_ms[rest] == cpu_at))
    stage ledger
    stage records
  ' split "$REPO_ROOT" "$BATS_TEST_TMPDIR"
  [[ $output =~ ^"cpu: ledger 0.000 s, archives 0.014 s (T8 0.009 s), mirrors "[0-9.]+" s (T7 "[0-9.]+" s), snapshots 0.000 s, pushes 0.000 s, usage 0.000 s, records 0.000 s, rest "[0-9.]+" s"$'\n'"stage: ledger, "[0-9.]+" s in (lock took "[0-9.]+" s, cpu "[0-9.]+" s)"$'\n'"stage: records, "[0-9.]+" s in (ledger took "[0-9.]+" s, cpu "[0-9.]+" s)"$ ]]
}

@test "the team-home commits hold every records path, the ledger files in their own, never another path staged or ignored" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  printf 'ledger.jsonl.lock\ntasks/*/settings.*.json\ntasks/*/mcp.*.json\ntasks/*/ui/\n' >"$TEAM_HOME/.gitignore"
  mkdir -p "$TEAM_HOME/memory/home" "$TEAM_HOME/projects/p/backlog"
  echo "- a note" >"$TEAM_HOME/memory/home/MEMORY.md"
  printf '# Current items\n- owe - the T1 summary | tasks/T1/plan.md\n' >"$TEAM_HOME/tasks/current.md"
  echo "a story" >"$TEAM_HOME/projects/p/backlog/s.md"
  echo "steps" >"$TEAM_HOME/manual-steps.md"
  # A path outside the records, staged, and ignored files beside the records.
  echo "readme" >"$TEAM_HOME/README.md"
  git -C "${TEAM_HOME:?}" add README.md
  echo '{}' >"$TEAM_HOME/tasks/T1/settings.builder.json"
  echo '{}' >"$TEAM_HOME/tasks/T1/mcp.builder.json"
  mkdir -p "$TEAM_HOME/tasks/T1/ui"
  echo "capture" >"$TEAM_HOME/tasks/T1/ui/state.txt"
  local staged
  staged=$(git -C "${TEAM_HOME:?}" diff --cached)

  run_bin -0 team-checkpoint
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
  assert_equal "$(changed_in dev^)" "ledger.jsonl"
  assert_equal "$(changed_in dev)" "manual-steps.md
memory/home/MEMORY.md
projects/p/backlog/s.md
tasks/T1/plan.md
tasks/T1/scratch/spec.md
tasks/current.md"

  # A changed plan, a new brief and its record, a queue item, a changed story, steps and registry.
  echo "- a plan change" >>"$TEAM_HOME/tasks/T1/plan.md"
  echo "the brief" >"$TEAM_HOME/tasks/T1/brief-build-01.md"
  echo '{"template": "builder"}' >"$TEAM_HOME/tasks/T1/brief-build-01.json"
  mkdir -p "$TEAM_HOME/tasks/queued"
  echo "a queued task" >"$TEAM_HOME/tasks/queued/x.md"
  echo "a changed story" >"$TEAM_HOME/projects/p/backlog/s.md"
  echo "more steps" >>"$TEAM_HOME/manual-steps.md"
  echo "# changed" >>"$TEAM_HOME/projects.toml"
  jq -cn '{ts: (now | todate), task: "T1", event: "waiting", on: "Daniel", reason: "a test"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-checkpoint --force
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
  assert_equal "$(changed_in dev^)" "ledger.jsonl"
  assert_equal "$(changed_in dev)" "manual-steps.md
projects.toml
projects/p/backlog/s.md
tasks/T1/brief-build-01.json
tasks/T1/brief-build-01.md
tasks/T1/plan.md
tasks/queued/x.md"

  # The next checkpoint carries an emptied list, and its removal.
  echo "# Current items" >"$TEAM_HOME/tasks/current.md"
  run_bin -0 team-checkpoint --force
  assert_equal "$(changed_in dev)" "tasks/current.md"
  rm "$TEAM_HOME/tasks/current.md"
  run_bin -0 team-checkpoint --force
  assert_equal "$(changed_in dev)" "tasks/current.md"
  run -128 git -C "${team_origin:?}" cat-file -e dev:tasks/current.md
  # What was staged is still staged, exactly, and the ignored files were never committed.
  assert_equal "$(git -C "${TEAM_HOME:?}" diff --cached)" "$staged"
  assert_equal "$(git -C "${TEAM_HOME:?}" diff --cached --name-only)" "README.md"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev | grep -c -e settings -e mcp -e /ui/)" 0
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain --untracked-files=all)" " M .gitignore
A  README.md"
}

@test "a drill team-drill records is committed and pushed by the next checkpoint, a record file of its own" {
  run_bin -0 team-checkpoint
  stub_reply claude '2.1.321 (Claude Code)'
  run_bin -0 team-drill record compaction --verdict pass
  run_bin -0 team-checkpoint --force
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
  assert_equal "$(changed_in dev)" "drills.jsonl"
  assert_equal "$(git -C "${team_origin:?}" show dev:drills.jsonl)" "$(cat "$TEAM_HOME/drills.jsonl")"
  # A second run's line goes in the next checkpoint.
  run_bin -0 team-drill record compaction --verdict fail
  run_bin -0 team-checkpoint --force
  assert_equal "$(changed_in dev)" "drills.jsonl"
  assert_equal "$(git -C "${team_origin:?}" show dev:drills.jsonl | jq -r .verdict | paste -sd ' ')" "pass fail"
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain)" ""
}

@test "a checkpoint stopped while it archives has already pushed the new ledger line" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  local tip pid rc=0 n
  tip=$(team_tip)
  # An rsync that hangs, saying it started, until the test lets it go.
  cat >"$BATS_TEST_TMPDIR/stubs/rsync" <<STUB
#!/usr/bin/env bash
touch "$BATS_TEST_TMPDIR/rsync.started"
tries=0
until [[ -e "$BATS_TEST_TMPDIR/rsync.release" ]]; do
  if ((++tries > 300)); then
    echo "rsync stub: $BATS_TEST_TMPDIR/rsync.release never appeared" >&2
    exit 1
  fi
  sleep 0.1
done
STUB
  chmod +x "$BATS_TEST_TMPDIR/stubs/rsync"

  timeout 60 "$REPO_ROOT/bin/team-checkpoint" --deadline 1000 >"$BATS_TEST_TMPDIR/out" 2>&1 &
  pid=$!
  for ((n = 0; n < 600; n++)); do [[ ! -e $BATS_TEST_TMPDIR/rsync.started ]] || break; sleep 0.1; done
  [[ -e $BATS_TEST_TMPDIR/rsync.started ]]
  # While the archive hangs, origin already has the ledger, alone, and nothing else.
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint ledger"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev^)" "$tip"
  assert_equal "$(changed_in dev)" "ledger.jsonl"
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | jq -r 'select(.event == "opened") | .task')" "T1"
  # Stopped there, as the heartbeat's time limit stops it: the ledger stays pushed.
  kill -TERM "$pid"
  wait "$pid" || rc=$?
  touch "$BATS_TEST_TMPDIR/rsync.release"
  ((rc != 0))
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint ledger"
  [[ ! -e $state/last-checkpoint ]]
  # Its output names the stage it was stopped in, and what each before it took.
  assert_equal "$(grep '^stage: ' "$BATS_TEST_TMPDIR/out" | sed -E 's/[0-9]+\.[0-9]+ s/_ s/g')" \
    "stage: lease check, _ s in (lock took _ s, cpu _ s)
stage: ledger, _ s in (lease check took _ s, cpu _ s)
stage: worktree list, _ s in (ledger took _ s, cpu _ s)
stage: T1 home: snapshots, _ s in (worktree list took _ s, cpu _ s)
stage: pushes, _ s in (T1 home: snapshots took _ s, cpu _ s)
stage: T1 home: archives, _ s in (pushes took _ s, cpu _ s)
stage: T1 home: mirrors, _ s in (T1 home: archives took _ s, cpu _ s)"
}

@test "a file the records hook refuses keeps only its task's group out: the ledger and the other task are pushed, and it goes in once fixed" {
  run_bin -0 team-open home feature feat work1 "Work 1"
  run_bin -0 team-open home feature feat work2 "Work 2"
  git -C "${TEAM_HOME:?}" config core.hooksPath "$REPO_ROOT/bin/hooks/records-git"
  # No address at a real provider is written out (ci.yml's data job would refuse this file). The
  # refused file is in the task's records outside its scratch, which the archive would leave out.
  local provider=gmail.com notes=$TEAM_HOME/tasks/T1/notes.md
  echo "reply to ann.applicant@$provider" >"$notes"
  echo "spec 2" >"$HOME/slots/home/2/.scratch/task/spec.md"
  echo "readme" >"$TEAM_HOME/README.md"
  git -C "${TEAM_HOME:?}" add README.md

  run_bin -1 --separate-stderr team-checkpoint
  [[ $stderr == "team-checkpoint: team home: cannot commit tasks/T1/: data-check: refused: tasks/T1/notes.md adds an email address at a public provider"* ]]
  assert_equal "$(wc -l <<<"$stderr")" 1
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_contains "$output" "T2 home: pushed wip/home/T2"
  assert_equal "$(tail -n 2 <<<"$output")" "team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD) chore: checkpoint tasks/T2/ and pushed dev
lease: home-pc anchored the lease at line $(lease_json | jq .anchor.lines), epoch 1"
  assert_equal "$(team_tip)" "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${team_origin:?}" log -2 --format=%s dev)" "chore: checkpoint tasks/T2/
chore: checkpoint ledger"
  assert_equal "$(changed_in dev^)" "ledger.jsonl"
  assert_equal "$(changed_in dev)" "tasks/T2/plan.md
tasks/T2/scratch/spec.md"
  assert_equal "$(git -C "${team_origin:?}" ls-tree -r --name-only dev tasks/T1)" ""
  [[ ! -e $state/last-checkpoint ]]
  assert_contains "$(git -C "${TEAM_HOME:?}" diff --cached --name-only)" "README.md"

  # Fixed, the next checkpoint commits T1's task directory in the one commit, and exits 0.
  echo "reply to the applicant" >"$notes"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
  assert_equal "$(changed_in dev)" "tasks/T1/notes.md
tasks/T1/plan.md"
  assert_equal "$(git -C "${TEAM_HOME:?}" diff --cached --name-only)" "README.md"
  [[ -f $state/last-checkpoint ]]
}

@test "a first commit that fails is said, and the worktrees are still checkpointed and the rest committed" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  echo "new" >"$HOME/slots/home/1/new.txt"
  git -C "${TEAM_HOME:?}" config core.hooksPath "$REPO_ROOT/bin/hooks/records-git"
  local provider=gmail.com tip refused
  tip=$(team_tip)
  jq -cn --arg reason "write to bo@$provider" '{ts: (now | todate), task: "T1", event: "waiting", on: "Daniel", reason: $reason}' \
    >>"$TEAM_HOME/ledger.jsonl"

  run_bin -1 --separate-stderr team-checkpoint
  refused="data-check: refused: ledger.jsonl adds an email address at a public provider"
  [[ $(sed -n 1p <<<"$stderr") == "team-checkpoint: team home: cannot commit the records: $refused"* ]]
  # The one commit fails on the ledger too, so its group is the one left out.
  [[ $(sed -n 2p <<<"$stderr") == "team-checkpoint: team home: cannot commit ledger: $refused"* ]]
  assert_equal "$(wc -l <<<"$stderr")" 2
  assert_contains "$output" "T1 home: archived .scratch/task to tasks/T1/scratch"
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:new.txt)" "new"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint tasks/T1/"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev^)" "$tip"
  assert_equal "$(changed_in dev)" "tasks/T1/plan.md
tasks/T1/scratch/spec.md"
  [[ ! -e $state/last-checkpoint ]]
}

@test "it exports this machine's usage of each complete day into usage/<machine>/ and commits it" {
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/projects" "$HOME/.claude/projects"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$output" "team home: nothing new in the ledger
usage: usage/home-pc/2026-10-20.jsonl: 1 reply, 1 new
usage: usage/home-pc/2026-10-21.jsonl: 3 replies, 3 new
usage: read 3 of 3 transcripts; wrote 2 day files
team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD) chore: checkpoint and pushed dev
lease: the lease is already anchored at line 0"
  assert_equal "$(changed_in dev)" "usage/home-pc/2026-10-20.jsonl
usage/home-pc/2026-10-21.jsonl"
  # Nothing new: no commit.
  local tip
  tip=$(team_tip)
  run_bin -0 team-checkpoint --force
  assert_equal "$output" "team home: nothing new in the ledger
usage: read 0 of 3 transcripts; no day file changed
team home: nothing to commit"
  assert_equal "$(team_tip)" "$tip"
}

@test "a failed export is a warning and fails nothing: the records are still committed and pushed" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  cp -R "$BATS_TEST_DIRNAME/fixtures/team-tokens/projects" "$HOME/.claude/projects"
  mkdir -p "$TEAM_HOME/usage/home-pc"
  echo "not json" >"$TEAM_HOME/usage/home-pc/2026-10-21.jsonl"
  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" "team-checkpoint: warning: usage: cannot export: $TEAM_HOME/usage/home-pc/2026-10-21.jsonl holds a line that is no usage line; fix or remove it; the next checkpoint exports it"
  assert_contains "$output" "team home: committed"
  assert_equal "$(changed_in dev)" "tasks/T1/plan.md
tasks/T1/scratch/spec.md
usage/home-pc/2026-10-20.jsonl
usage/home-pc/2026-10-21.jsonl"
  [[ -f $state/last-checkpoint ]]
}

@test "a rejected push is replayed onto origin's dev and pushed, keeping what is staged" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  echo "readme" >"$TEAM_HOME/README.md"
  git -C "${TEAM_HOME:?}" add README.md
  echo "untracked" >"$TEAM_HOME/notes.txt"
  make_machine laptop
  on_machine laptop bash -c 'echo "from laptop" >"$TEAM_HOME/manual-steps.md" &&
    git -C "${TEAM_HOME:?}" add manual-steps.md && git -C "${TEAM_HOME:?}" commit -q -m "docs: a manual step" &&
    git -C "${TEAM_HOME:?}" push -q origin dev'
  local theirs staged
  theirs=$(team_tip) staged=$(git -C "${TEAM_HOME:?}" diff --cached)

  run_bin -0 team-checkpoint
  assert_contains "$output" "team home: committed"
  # The ledger's commit, the first pushed, is the one replayed; the rest goes on top of it.
  assert_contains "$output" " chore: checkpoint ledger; origin's dev had moved; replayed onto it and pushed dev"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev~2)" "$theirs"
  assert_equal "$(team_tip)" "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
  assert_equal "$(changed_in dev^)" "ledger.jsonl"
  assert_equal "$(changed_in dev)" "tasks/T1/plan.md
tasks/T1/scratch/spec.md"
  assert_equal "$(cat "$TEAM_HOME/manual-steps.md")" "from laptop"
  assert_equal "$(git -C "${TEAM_HOME:?}" diff --cached)" "$staged"
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain)" "A  README.md
?? notes.txt"
}

@test "a rejected push that cannot be replayed cleanly is left unpushed with a message, and goes out once it can" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  # A local change outside the records, in the way of origin's new commit.
  echo "local readme" >"$TEAM_HOME/README.md"
  make_machine laptop
  on_machine laptop bash -c 'echo "from laptop" >"$TEAM_HOME/README.md" &&
    git -C "${TEAM_HOME:?}" add README.md && git -C "${TEAM_HOME:?}" commit -q -m "docs: a readme" &&
    git -C "${TEAM_HOME:?}" push -q origin dev'
  local theirs mine
  theirs=$(team_tip)

  run_bin -1 --separate-stderr team-checkpoint
  mine=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  assert_contains "$output" "team home: committed ${mine:0:7} chore: checkpoint"
  assert_contains "$stderr" "team-checkpoint: team home: origin's dev has moved and the commits not on it cannot be replayed onto it (local changes to README.md are in the way); they stay unpushed"
  assert_equal "$(team_tip)" "$theirs"
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)" "chore: checkpoint"
  assert_equal "$(cat "$TEAM_HOME/README.md")" "local readme"
  [[ ! -e $state/last-checkpoint ]]

  # Out of the way: nothing new to commit, and the commit left behind goes out.
  rm "$TEAM_HOME/README.md"
  run_bin -0 team-checkpoint
  assert_contains "$output" "team home: nothing new in the ledger; origin's dev had moved; replayed onto it and pushed dev"
  assert_contains "$output" "team home: nothing to commit"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev~2)" "$theirs"
  assert_equal "$(git -C "${team_origin:?}" log -2 --format=%s dev^)" "chore: checkpoint ledger
docs: a readme"
  assert_equal "$(git -C "${team_origin:?}" log -1 --format=%s dev)" "chore: checkpoint"
  assert_equal "$(cat "$TEAM_HOME/README.md")" "from laptop"
}

@test "a replay whose branch moved between its build and its lock is refused, moving nothing, and the next push replays it" {
  run_bin -0 team-open home feature feat work "Do the work"
  make_machine laptop
  on_machine laptop bash -c 'echo "from laptop" >"$TEAM_HOME/manual-steps.md" &&
    git -C "${TEAM_HOME:?}" add manual-steps.md && git -C "${TEAM_HOME:?}" commit -q -m "docs: a manual step" &&
    git -C "${TEAM_HOME:?}" push -q origin dev'
  # Another script commits on the branch once the replay has built its commits, before its lock.
  local real_git theirs
  real_git=$(command -v git)
  cat >"$BATS_TEST_TMPDIR/stubs/git" <<STUB
#!/usr/bin/env bash
"$real_git" "\$@"
rc=\$?
if [[ " \$* " == *" commit-tree "* && ! -e "$BATS_TEST_TMPDIR/moved" ]]; then
  touch "$BATS_TEST_TMPDIR/moved"
  echo "meanwhile" >"$TEAM_HOME/tasks/current.md"
  "$real_git" -C "${TEAM_HOME:?}" add tasks/current.md
  "$real_git" -C "${TEAM_HOME:?}" commit -q -m "chore: current" -- tasks/current.md
fi
exit \$rc
STUB
  chmod +x "$BATS_TEST_TMPDIR/stubs/git"
  theirs=$(team_tip)

  run_bin -0 team-log T1 ruling on=plan level=minor 'what=Approve the plan' 'why=It is small' 'cost=A fix round'
  run_bin -0 --separate-stderr team-log T1 plan-approved by=coordinator
  assert_equal "$stderr" "team-log: the ledger is not on origin yet (origin's dev has moved and the commits not on it cannot be replayed onto it (the branch moved meanwhile; the next push replays it); they stay unpushed); the next checkpoint pushes it"
  [[ -e $BATS_TEST_TMPDIR/moved ]]
  # The branch is the other script's commit on the ledger's, and the working tree has none of
  # origin's.
  assert_equal "$(git -C "${TEAM_HOME:?}" log -2 --format=%s)" "chore: current
chore: ledger T1 plan-approved"
  [[ ! -e $TEAM_HOME/manual-steps.md ]]
  assert_equal "$(git -C "${TEAM_HOME:?}" status --porcelain --untracked-files=no)" ""
  assert_equal "$(team_tip)" "$theirs"

  run_bin -0 team-checkpoint --force
  assert_contains "$output" "origin's dev had moved; replayed onto it and pushed dev"
  assert_equal "$(git -C "${team_origin:?}" log --format=%s "$theirs..dev" | tail -n 2)" "chore: current
chore: ledger T1 plan-approved"
  assert_equal "$(cat "$TEAM_HOME/manual-steps.md")" "from laptop"
  assert_equal "$(team_tip)" "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)"
}

@test "a refused push whose origin has not moved is pushed again as it was, its commits never rebuilt" {
  run_bin -0 team-open home feature feat work "Do the work"
  # The first push of dev is refused as another push of it is landing: origin's tip is still the
  # parent.
  local real_git theirs
  real_git=$(command -v git)
  cat >"$BATS_TEST_TMPDIR/stubs/git" <<STUB
#!/usr/bin/env bash
if [[ " \$* " == *" push "* && " \$* " == *" refs/heads/dev:refs/heads/dev"* && ! -e "$BATS_TEST_TMPDIR/refused" ]]; then
  touch "$BATS_TEST_TMPDIR/refused"
  "$real_git" -C "${TEAM_HOME:?}" rev-parse HEAD >"$BATS_TEST_TMPDIR/pushed-head"
  printf '!\trefs/heads/dev:refs/heads/dev\t[rejected] (fetch first)\\nDone\\n'
  exit 1
fi
exec "$real_git" "\$@"
STUB
  chmod +x "$BATS_TEST_TMPDIR/stubs/git"
  theirs=$(team_tip)

  run_bin -0 --separate-stderr team-checkpoint
  [[ -e $BATS_TEST_TMPDIR/refused ]]
  [[ $output != *replayed* ]]
  assert_contains "$output" " chore: checkpoint ledger and pushed dev"
  # Origin holds the very commits the refused push carried, and the branch is still on them.
  assert_equal "$(git -C "${team_origin:?}" merge-base --is-ancestor "$(cat "$BATS_TEST_TMPDIR/pushed-head")" dev && echo yes)" yes
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$(team_tip)"
  assert_equal "$(git -C "${team_origin:?}" merge-base "$theirs" dev)" "$theirs"
}

@test "a ledger commit origin already holds under another id is dropped from the replay, so a split dev heals on the next checkpoint with no ledger line lost or doubled" {
  # A pending ledger commit of this machine, and the same line on the same parent that origin holds
  # under another id: what a replay that raced another push left behind.
  local parent theirs both own
  both='{"ts":"2026-10-22T02:00:00Z","task":"T1","event":"plan-approved","by":"coordinator"}'
  own='{"ts":"2026-10-22T03:00:00Z","task":"T1","event":"resumed"}'
  parent=$(team_tip)
  echo "$both" >>"$TEAM_HOME/ledger.jsonl"
  git -C "${TEAM_HOME:?}" commit -q -m "chore: ledger T1 plan-approved" -- ledger.jsonl
  make_machine laptop
  # shellcheck disable=SC2016
  BOTH=$both on_machine laptop bash -c 'printf "%s\n" "$BOTH" >>"${TEAM_HOME:?}/ledger.jsonl" &&
    GIT_COMMITTER_DATE="2030-01-01T00:00:00Z" git -C "${TEAM_HOME:?}" commit -q -m "chore: ledger T1 plan-approved" -- ledger.jsonl &&
    git -C "${TEAM_HOME:?}" push -q origin dev'
  theirs=$(team_tip)
  [[ $(git -C "${TEAM_HOME:?}" rev-parse HEAD) != "$theirs" ]]
  # The line this checkpoint commits itself.
  echo "$own" >>"$TEAM_HOME/ledger.jsonl"

  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" ""
  # Origin holds the line both machines committed once, then the checkpoint's own, and this machine
  # is on origin's tip.
  assert_equal "$(git -C "${team_origin:?}" show dev:ledger.jsonl | grep -xF -e "$both" -e "$own")" "$both
$own"
  assert_equal "$(git -C "${team_origin:?}" log --format=%s "$parent..dev" | grep -c '^chore: ledger T1 plan-approved$')" 1
  assert_equal "$(git -C "${TEAM_HOME:?}" merge-base --is-ancestor "$theirs" HEAD && echo yes)" yes
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$(team_tip)"
}

@test "two commits of the records in one process each push, the first leaving no push lock held" {
  run_bin -0 team-open home feature feat work "Do the work"
  # NET_TIMEOUT 3 makes a push that waits on a lock its own process still holds fail in seconds.
  run -0 --separate-stderr env NET_TIMEOUT=3 bash -c 'source "$1/bin/lib/team.sh" && NET_ERR=$(team_mktemp) &&
    for n in 1 2; do echo "note $n" >"${TEAM_HOME:?}/tasks/note$n.md" && git -C "${TEAM_HOME:?}" add "tasks/note$n.md" &&
      commit_records "chore: note $n" "tasks/note$n.md" || exit 1; done' _ "$REPO_ROOT"
  assert_equal "$stderr" ""
  assert_equal "$(git -C "${team_origin:?}" log --format=%s -2 dev | paste -sd ,)" "chore: note 2,chore: note 1"
}

@test "a push of the records that waits out another's lock keeps its commit, and the next checkpoint pushes it" {
  local gitdir theirs holder
  gitdir=$(git -C "${TEAM_HOME:?}" rev-parse --absolute-git-dir)
  theirs=$(team_tip)
  holder=$(hold_file_lock "$gitdir/records-push.lock" -x)
  mkdir -p "$TEAM_HOME/tasks"
  # shellcheck disable=SC2016
  run --separate-stderr env NET_TIMEOUT=2 bash -c 'source "$1/bin/lib/team.sh" && NET_ERR=$(team_mktemp) &&
    echo "a note" >"${TEAM_HOME:?}/tasks/note.md" && commit_records "chore: a note" tasks/note.md' commit-note "$REPO_ROOT"
  release_merge_lock "$holder"
  assert_equal "$status" 1
  assert_equal "$stderr" "commit-note: team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD) chore: a note; cannot push dev: another push of the records held its lock for 2s"
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)" "chore: a note"
  assert_equal "$(team_tip)" "$theirs"

  run_bin -0 team-checkpoint --force
  assert_equal "$(git -C "${team_origin:?}" show dev:tasks/note.md)" "a note"
}

@test "a push that finds, once it has the lock, that its holder pushed the branch pushes nothing" {
  local gitdir holder pusher real_flock
  gitdir=$(git -C "${TEAM_HOME:?}" rev-parse --absolute-git-dir)
  log_pushes
  mkdir -p "$TEAM_HOME/tasks"
  holder=$(hold_file_lock "$gitdir/records-push.lock" -x)
  # The stub marks the waiter's ask for the push lock, its one flock -w, which it makes only after
  # its first look at whether the branch is pushed.
  real_flock=$(command -v flock)
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command flock
  stub_script flock <<SH
[[ \$1 != -w ]] || : >"$BATS_TEST_TMPDIR/asked"
exec "$real_flock" "\$@"
SH
  # Once the waiter has asked, the branch is pushed for it and the lock let go. The push goes by
  # env, so it runs the stub git that logs it, not the git this shell has already looked up.
  {
    for ((i = 0; i < 600; i++)); do
      [[ ! -e $BATS_TEST_TMPDIR/asked ]] || break
      sleep 0.05
    done
    [[ ! -e $BATS_TEST_TMPDIR/asked ]] || env git -C "${TEAM_HOME:?}" push -q origin dev
    release_merge_lock "$holder"
  } >/dev/null 2>&1 3>&- &
  pusher=$!
  # shellcheck disable=SC2016
  run -0 --separate-stderr bash -c 'source "$1/bin/lib/team.sh" && NET_ERR=$(team_mktemp) &&
    echo "a note" >"${TEAM_HOME:?}/tasks/note.md" && commit_records "chore: a note" tasks/note.md &&
    echo "pushed <$RECORDS_PUSHED>"' commit-note "$REPO_ROOT"
  wait "$pusher"
  assert_equal "$stderr" ""
  assert_equal "$output" "team home: committed $(git -C "${TEAM_HOME:?}" rev-parse --short HEAD) chore: a note
pushed <>"
  # The holder's push, and no other.
  assert_equal "$(wc -l <"$STUB_CALLS/git-push.log")" 1
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$(team_tip)"
}

@test "a commit that conflicts with origin's is left unpushed with a message" {
  run_bin -0 team-open home feature feat work "Do the work"
  make_machine laptop
  on_machine laptop bash -c 'echo "{}" >>"$TEAM_HOME/ledger.jsonl" &&
    git -C "${TEAM_HOME:?}" commit -q -am "chore: a ledger line" && git -C "${TEAM_HOME:?}" push -q origin dev'
  local theirs
  theirs=$(team_tip)

  run_bin -1 --separate-stderr team-checkpoint
  assert_contains "$stderr" "team-checkpoint: team home: origin's dev has moved and the commits not on it cannot be replayed onto it (a conflict in ledger.jsonl); they stay unpushed"
  assert_equal "$(team_tip)" "$theirs"
  assert_equal "$(git -C "${TEAM_HOME:?}" log -1 --format=%s)" "chore: checkpoint"
}

@test "without the lease it exits 1, and offline 75, changing nothing" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "spec" >"$HOME/slots/home/1/.scratch/task/spec.md"
  echo "new" >"$HOME/slots/home/1/new.txt"
  local tip head
  tip=$(team_tip) head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)

  make_machine laptop
  run -0 "$REPO_ROOT/bin/team" lease release
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease take
  run_bin -1 --separate-stderr team-checkpoint --force
  assert_contains "$stderr" "team-checkpoint: only the machine that holds the lease checkpoints"

  # Offline: GitHub unreachable from the team home.
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease release
  run -0 "$REPO_ROOT/bin/team" lease take
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -75 --separate-stderr team-checkpoint --force
  grep -q '^team-checkpoint: GitHub is unreachable (.*; no checkpoint while the lease is unconfirmed$' <<<"$stderr"

  [[ ! -e $TEAM_HOME/tasks/T1/scratch ]]
  run -1 git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
  assert_equal "$(team_tip)" "$tip"
  [[ ! -e $state/last-checkpoint ]]
}

@test "with no teamd serving it exits 75 in the lease command's own words, changing nothing" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "new" >"$HOME/slots/home/1/new.txt"
  local tip head
  tip=$(team_tip) head=$(git -C "${TEAM_HOME:?}" rev-parse HEAD)
  # The binary itself, whose call starts no teamd for the test.
  export TEAM_CLI=$TEAM_CLI_FOR_TESTS
  teamd_test_stop

  run_bin -75 --separate-stderr team-checkpoint --force
  assert_equal "$stderr" "team-checkpoint: teamd is not running for $TEAM_HOME: teamd service start, or team-timers enable to install it; no checkpoint while the lease is unconfirmed"
  run -1 git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1
  assert_equal "$(git -C "${TEAM_HOME:?}" rev-parse HEAD)" "$head"
  assert_equal "$(team_tip)" "$tip"
  [[ ! -e $state/last-checkpoint ]]
}

@test "without --force it checkpoints only once the last checkpoint is 5 minutes old" {
  run_bin -0 team-open home feature feat work "Do the work"
  local wt=$HOME/slots/home/1
  echo "new" >"$wt/new.txt"
  mkdir -p "$state"
  touch -d '-3 minutes' "$state/last-checkpoint"
  run_bin -0 team-checkpoint
  assert_equal "$output" "not due: the last checkpoint was 3 minutes ago (--force makes one now)"
  run -1 git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1

  touch -d '-5 minutes' "$state/last-checkpoint"
  run_bin -0 team-checkpoint
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  (($(date +%s) - $(date -r "$state/last-checkpoint" +%s) < 60))
}

@test "without --force, a last checkpoint stamped ahead of this machine's clock is due at once, and one under a minute ahead is not due" {
  run_bin -0 team-open home feature feat work "Do the work"
  echo "new" >"$HOME/slots/home/1/new.txt"
  mkdir -p "$state"
  # Under a minute ahead is two clocks that agree.
  touch -d '+50 seconds' "$state/last-checkpoint"
  run_bin -0 team-checkpoint
  assert_equal "$output" "not due: the last checkpoint was 0 minutes ago (--force makes one now)"
  run -1 git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1

  # As a clock since put back 8 hours leaves it.
  touch -d '+480 minutes' "$state/last-checkpoint"
  run_bin -0 team-checkpoint
  assert_contains "$output" "T1 home: pushed wip/home/T1"
  (($(date -r "$state/last-checkpoint" +%s) <= $(date +%s)))
}

@test "it needs a machine name, and refuses a malformed command line" {
  local args
  for args in --now "--deadline" "--deadline 1.5" "--deadline x" "--force --force" "--cpu --cpu" "--deadline 3 --deadline 4"; do
    # shellcheck disable=SC2086 # each case is its words
    run_bin -2 team-checkpoint $args
    assert_equal "$output" "team-checkpoint: usage: team-checkpoint [--force] [--deadline <seconds>] [--cpu]"
  done
  rm "$HOME/.config/agent-team/machine"
  run_bin -1 team-checkpoint
  assert_contains "$output" "this machine has no team name"
}

# Ticket worktrees (team-open --ticket), each kept apart from the task worktree and the others.

# open_ticket <NN>: give T1's task worktree ($HOME/slots/home/1) a ticket NN and open its ticket
# worktree with the real team-open --ticket, printing its path.
open_ticket() {
  local task_wt=$HOME/slots/home/1
  mkdir -p "$task_wt/.scratch/task/tickets"
  printf '# %s: t\n\nBlocked by: None\n' "$1" >"$task_wt/.scratch/task/tickets/$1-t.md"
  TEAM_HOME=$TEAM_HOME "$REPO_ROOT/bin/team-open" --task T1 --ticket "$1" | jq -r .worktree
}

@test "a task worktree and two ticket worktrees of one project are kept as wip/home/T1, wip/home/T1--02 and wip/home/T1--03, each mirrored apart under its own label" {
  run_bin -0 team-open home feature feat work "Do the work"
  local wt=$HOME/slots/home/1 t2 t3
  t2=$(open_ticket 02)
  t3=$(open_ticket 03)
  assert_equal "$t2 $t3" "$HOME/slots/home/2 $HOME/slots/home/3"
  echo "task spec" >"$wt/.scratch/task/spec.md"
  echo "two" >"$t2/.scratch/task/build-notes.md"
  echo "three" >"$t3/.scratch/task/build-notes.md"
  echo "task change" >"$wt/change.txt"
  echo "two change" >"$t2/change.txt"
  # Ticket 03 committed its work and has nothing uncommitted: its branch head is kept.
  echo "three change" >"$t3/change.txt"
  git -C "${t3:?}" add change.txt
  git -C "${t3:?}" commit -q -m "feat: three"

  run_bin -0 --separate-stderr team-checkpoint
  assert_equal "$stderr" ""
  local w1 w2
  w1=$(git -C "${team_origin:?}" rev-parse wip/home/T1) w2=$(git -C "${team_origin:?}" rev-parse wip/home/T1--02)
  assert_equal "$(grep -E '^T1 ' <<<"$output")" "T1 home: archived .scratch/task to tasks/T1/scratch
T1 home: pushed wip/home/T1 ${w1:0:7} (uncommitted changes on $(git -C "${wt:?}" rev-parse --short=7 HEAD))
T1 home--02: archived .scratch/task to tasks/T1/scratch--02
T1 home--02: pushed wip/home/T1--02 ${w2:0:7} (uncommitted changes on $(git -C "${t2:?}" rev-parse --short=7 HEAD))
T1 home--03: archived .scratch/task to tasks/T1/scratch--03
T1 home--03: pushed wip/home/T1--03 $(git -C "${t3:?}" rev-parse --short=7 HEAD) (the branch head, no uncommitted changes)"
  assert_equal "$(git -C "${team_origin:?}" for-each-ref --format='%(refname)' refs/heads/wip/)" "refs/heads/wip/home/T1
refs/heads/wip/home/T1--02
refs/heads/wip/home/T1--03"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1:change.txt)" "task change"
  assert_equal "$(git -C "${team_origin:?}" show wip/home/T1--02:change.txt)" "two change"
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1--02^)" "$(git -C "${t2:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${team_origin:?}" rev-parse wip/home/T1--03)" "$(git -C "${t3:?}" rev-parse HEAD)"
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch/spec.md")" "task spec"
  [[ ! -e $TEAM_HOME/tasks/T1/scratch/build-notes.md ]]
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch--02/build-notes.md")" "two"
  assert_equal "$(cat "$TEAM_HOME/tasks/T1/scratch--03/build-notes.md")" "three"
  assert_equal "$(git -C "${home_origin:?}" for-each-ref --format='%(refname)' refs/heads/)" "refs/heads/main"

  # The next checkpoint finds each up to date, its own ref against its own worktree.
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$(grep -E '^T1 .*wip' <<<"$output")" "T1 home: wip/home/T1 is up to date (${w1:0:7})
T1 home--02: wip/home/T1--02 is up to date (${w2:0:7})
T1 home--03: wip/home/T1--03 is up to date ($(git -C "${t3:?}" rev-parse --short=7 HEAD), no uncommitted changes)"
}

@test "a ticket worktree off its recorded ticket branch is skipped under its own label, and checkpoint-first keeps ticket labels" {
  run_bin -0 team-open home feature feat work "Do the work"
  local t2 t3
  t2=$(open_ticket 02)
  t3=$(open_ticket 03)
  git -C "${t3:?}" switch -q -c other

  run_bin -0 --separate-stderr team-checkpoint
  assert_contains "$output" "T1 home--03: skipped: $t3 is on other, not feat/T1-work--03"
  [[ -z $(git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1--03) ]]
  git -C "${team_origin:?}" rev-parse -q --verify refs/heads/wip/home/T1--02 >/dev/null
  git -C "${t3:?}" switch -q feat/T1-work--03

  # Past the deadline every worktree is skipped by its label, and kept so for the next checkpoint.
  run_bin -0 --separate-stderr team-checkpoint --force --deadline 0
  assert_contains "$output" "T1 home--02: skipped: the checkpoint has run"
  assert_equal "$(cut -f1 "$state/checkpoint-first")" "T1 home
T1 home--02
T1 home--03"

  # The next takes the ones it names first, a ticket worktree's by its label.
  printf 'T1 home--03\n' >"$state/checkpoint-first"
  run_bin -0 --separate-stderr team-checkpoint --force
  assert_equal "$(grep -oE '^T1 home(--0[23])?: (pushed|wip/)' <<<"$output" | cut -d: -f1 | paste -sd ' ')" "T1 home--03 T1 home T1 home--02"
  [[ ! -e $state/checkpoint-first ]]
}
