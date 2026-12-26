#!/usr/bin/env bats
# shellcheck disable=SC2153 # LOCK and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the clock, lease, salvage, offline, heartbeat and health lines.

load helpers/common
load helpers/doctor
load helpers/inbox
load helpers/github-api

setup() {
  sandbox
  doctor_machine
}

# The salvage lines of the worktrees in the output, the team home's own (salvage records) left out.
worktree_salvage() {
  grep -E '^(PASS|FAIL) salvage( T[0-9]+ [^:]+)?: ' <<<"$output"
}

@test "a clock more than a minute off GitHub's warns; GitHub's Date unreadable warns too" {
  only_checks 210-clock.sh
  tools_at arch
  # The Date header is in whole seconds, so the skew read may be a second off the one set.
  clock_offset 300
  run_bin -0 team-doctor
  [[ $(line_of clock) =~ ^"WARN clock: this clock is "(299|300|301)" s behind GitHub's; fix: sudo timedatectl set-ntp true"$ ]]
  clock_offset -120
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  [[ $(line_of clock) =~ ^"WARN clock: this clock is "(119|120|121)" s ahead of GitHub's; fix: sudo systemsetup -setusingnetworktime on"$ ]]
  clock_offset 30
  run_bin -0 team-doctor
  assert_equal "$(line_of clock)" "PASS clock: within 60 s of GitHub's"

  stub_script curl <<'EOF'
echo "curl: (6) Could not resolve host: api.github.com" >&2
exit 6
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of clock)" "WARN clock: cannot read the Date of https://api.github.com; fix: check the network, then run team-doctor again"
}

@test "GitHub's Date is read even when curl writes the headers after it in a later write" {
  only_checks 210-clock.sh
  tools_at arch
  # The later write fails with a broken pipe if the reader stopped at the Date line.
  stub_script curl <<'EOF'
printf 'HTTP/2 200\r\ndate: %s\r\n' "$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')"
sleep 0.5
printf 'server: github.com\r\n\r\n'
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of clock)" "PASS clock: within 60 s of GitHub's"
}

@test "the lease line: PASS held here, WARN held elsewhere or released, FAIL unreachable" {
  only_checks 220-lease.sh
  tools_at arch
  make_machine laptop
  # Not holding, the heartbeat belongs off.
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -0 team-doctor
  assert_equal "$(line_of lease)" "WARN lease: released, epoch 1; fix: team lease take, with Daniel's yes"

  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease take
  run_bin -0 team-doctor
  assert_equal "$(line_of lease)" "WARN lease: held by laptop, epoch 2, renewed 0 minutes ago; fix: team-resume --wait here, then hand off on laptop once it says this machine is ready"

  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -1 team-doctor
  assert_equal "$(line_of lease)" "FAIL lease: GitHub unreachable, so the lease is unconfirmed; fix: check the network, then run team-doctor again"

  git -C "${TEAM_HOME:?}" remote remove origin
  run_bin -1 team-doctor
  assert_equal "$(line_of lease)" "FAIL lease: the team home $TEAM_HOME has no git remote origin, where the lease lives; fix: fix what team lease names, then run team-doctor again"
}

@test "the lease line for a holder whose clock is ahead says by how much, never a negative age" {
  only_checks 220-lease.sh
  tools_at arch
  make_machine laptop
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  run -0 "$REPO_ROOT/bin/team" lease release
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease take
  age_lease -8
  run_bin -0 team-doctor
  assert_equal "$(line_of lease)" "WARN lease: held by laptop, epoch 2, but laptop's clock is ahead of this machine's: its last renewal is stamped 8 minutes ahead; fix: check both clocks, then team-resume --wait here, then hand off on laptop once it says this machine is ready"

  # Under a minute ahead is two clocks that agree.
  age_lease -0.5
  run_bin -0 team-doctor
  assert_equal "$(line_of lease)" "WARN lease: held by laptop, epoch 2, renewed 0 minutes ago; fix: team-resume --wait here, then hand off on laptop once it says this machine is ready"
}

@test "the lease line for a held lease with no renewal time still warns, with an age of 0" {
  only_checks 220-lease.sh
  tools_at arch
  make_machine laptop
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  run -0 "$REPO_ROOT/bin/team" lease release
  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease take
  age_lease null
  run_bin -0 team-doctor
  assert_equal "$(line_of lease)" "WARN lease: held by laptop, epoch 2, renewed 0 minutes ago; fix: team-resume --wait here, then hand off on laptop once it says this machine is ready"
}

@test "the lease line fails on a fenced machine, naming the holder it saw, reachable or not" {
  only_checks 220-lease.sh 240-heartbeat.sh
  tools_at arch
  make_machine laptop
  steal_lease laptop home-pc
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 team-doctor
  assert_equal "$(line_of lease)" "FAIL lease: fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2); fix: team-resume --wait here, then hand off on the machine that holds the lease once it says this machine is ready (its take clears the fence)"
  assert_equal "$(line_of heartbeat)" "PASS heartbeat: disabled, and this machine does not hold the lease"

  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -1 team-doctor
  assert_equal "$(line_of lease)" "FAIL lease: fenced since 2026-10-22T14:00:00Z (holder seen laptop, epoch 2); fix: team-resume --wait here, then hand off on the machine that holds the lease once it says this machine is ready (its take clears the fence)"
}

@test "the lease line fails on a machine its own status read fences, naming the holder it saw" {
  only_checks 220-lease.sh
  tools_at arch
  make_machine laptop
  steal_lease laptop home-pc
  [[ ! -e $HOME/.local/state/agent-team/fenced ]]
  run_bin -1 team-doctor
  [[ $(line_of lease) =~ ^"FAIL lease: fenced since "[0-9T:-]+"Z (holder seen laptop, epoch 2); fix: team-resume --wait here, then hand off on the machine that holds the lease once it says this machine is ready (its take clears the fence)"$ ]]
  jq -e '.holder == "laptop" and .epoch == 2' "$HOME/.local/state/agent-team/fenced"
}

@test "on a fenced machine, each open task's worktree holding what origin lacks gets a salvage line" {
  only_checks 230-salvage.sh
  tools_at arch
  # Five tasks in site, each in a worktree of its own: T1 with a commit pushed only inside a
  # checkpoint's wip/site/T1 (as team-open --resume fetches it from the team home's origin), T2 with
  # uncommitted changes, T3 clean, T4's worktree gone, T5 closed.
  # The ledger spells T2's worktree otherwise, as one directory (report F6).
  local n wt=() slots=$HOME/site-wt recorded
  for n in 1 2 3 4 5; do
    wt[n]=$slots/$n
    git -C "${SITE:?}" worktree add -q -b "feat/T$n-x" "${wt[n]}" origin/main
    recorded=${wt[n]}
    ((n != 2)) || recorded=$(other_spelling "$slots")/2
    jq -cn --arg t "T$n" --arg wt "$recorded" --arg b "feat/T$n-x" '{ts: "2026-10-23T09:00:00Z", task: $t,
      event: "opened", project: "site", path: "small", type: "feat", title: "x", branch: $b, base: "main",
      base_sha: "0000000", worktree: $wt}' >>"$TEAM_HOME/ledger.jsonl"
  done
  echo one >"${wt[1]}/one.txt"
  git -C "${wt[1]:?}" add one.txt
  git -C "${wt[1]:?}" commit -q -m "feat: one"
  git -C "${SITE:?}" update-ref refs/remotes/team-home/wip/site/T1 \
    "$(git -C "${wt[1]:?}" commit-tree -p HEAD -m wip "$(git -C "${wt[1]:?}" rev-parse 'HEAD^{tree}')")"
  echo edited >"${wt[2]}/README.md"
  echo new >"${wt[2]}/new.txt"
  git -C "${SITE:?}" worktree remove --force "${wt[4]}"
  echo stray >"${wt[5]}/stray.txt"
  echo '{"ts":"2026-10-23T10:00:00Z","task":"T5","event":"closed","archive":[],"returned":[],"kept":[]}' \
    >>"$TEAM_HOME/ledger.jsonl"

  # Not fenced: no salvage line at all (the whole doctor, since the assertion reads every line).
  TEAM_DOCTOR_CHECKS='' run_bin -0 team-doctor
  [[ $output != *salvage* ]]

  make_machine laptop
  steal_lease laptop home-pc
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  # The whole doctor, since the lines' order is asserted below.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  # The salvage goes to the team home's origin, never the project's, which may be public.
  local team_origin
  team_origin=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  assert_equal "$(worktree_salvage)" \
"FAIL salvage T1 site: ~/site-wt/1 has 1 commit on no origin branch; fix: git -C ~/site-wt/1 push $team_origin HEAD:refs/heads/salvage/site/T1-home-pc
FAIL salvage T2 site: ~/SITE-WT/2 has uncommitted changes (changes to tracked files: README.md; untracked files: new.txt); fix: git -C ~/SITE-WT/2 add -A && git -C ~/SITE-WT/2 commit -m \"wip: salvage from home-pc\", then git -C ~/SITE-WT/2 push $team_origin HEAD:refs/heads/salvage/site/T2-home-pc"
  # Right after the lease line and the team home's own (its ledger lines are uncommitted here).
  assert_equal "$(checks | grep -A3 -x lease | paste -sd ,)" "lease,salvage records,salvage T1 site,salvage T2 site"

  # Once Daniel has run both fixes, the work is on the team home's origin, none on site's, and the
  # line passes.
  local fix
  while IFS= read -r fix; do eval "$fix" >/dev/null 2>&1; done < <(grep '^FAIL salvage' <<<"$output" | sed 's/.*; fix: //; s/, then / \&\& /')
  assert_equal "$(git -C "${team_origin:?}" rev-parse refs/heads/salvage/site/T1-home-pc)" "$(git -C "${wt[1]:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${team_origin:?}" rev-parse refs/heads/salvage/site/T2-home-pc)" "$(git -C "${wt[2]:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${BATS_TEST_TMPDIR:?}/origin/site.git" for-each-ref refs/heads/salvage/)" ""
  run_bin -1 team-doctor
  assert_equal "$(worktree_salvage)" "PASS salvage: no task worktree here holds work that neither origin nor a salvage branch keeps"

  # A change after the salvage needs salvaging again.
  echo two >"${wt[1]}/two.txt"
  echo more >"${wt[2]}/new.txt"
  run_bin -1 team-doctor
  assert_equal "$(worktree_salvage | cut -d: -f1)" "FAIL salvage T1 site
FAIL salvage T2 site"

  # A commit pushed to origin's branch, and clean, passes too.
  git -C "${wt[1]:?}" add two.txt
  git -C "${wt[1]:?}" commit -q -m "feat: two"
  git -C "${wt[2]:?}" checkout -q -- new.txt
  git -C "${SITE:?}" update-ref refs/remotes/origin/feat/T1-x "$(git -C "${wt[1]:?}" rev-parse HEAD)"
  run_bin -1 team-doctor
  assert_equal "$(worktree_salvage)" "PASS salvage: no task worktree here holds work that neither origin nor a salvage branch keeps"
}

@test "on a fenced machine, a ticket worktree gets a salvage line and a salvage branch of its own beside its task worktree's" {
  only_checks 230-salvage.sh
  tools_at arch
  # T1's task worktree and its ticket 02's, each with a commit on no origin branch (a ticket
  # branch is never pushed).
  local task_wt=$HOME/site-wt/1 ticket_wt=$HOME/site-wt/2 team_origin fix
  git -C "${SITE:?}" worktree add -q -b feat/T1-x "$task_wt" origin/main
  git -C "${SITE:?}" worktree add -q -b feat/T1-x--02 "$ticket_wt" feat/T1-x
  jq -cn --arg wt "$task_wt" '{ts: "2026-10-23T09:00:00Z", task: "T1", event: "opened", project: "site",
    path: "small", type: "feat", title: "x", branch: "feat/T1-x", base: "main", base_sha: "0000000", worktree: $wt}' \
    >>"$TEAM_HOME/ledger.jsonl"
  jq -cn --arg wt "$ticket_wt" '{ts: "2026-10-23T09:30:00Z", task: "T1", event: "worktree-added", project: "site",
    branch: "feat/T1-x--02", base: "feat/T1-x", base_sha: "0000000", worktree: $wt, ticket: "02"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  git -C "${task_wt:?}" commit -q --allow-empty -m "feat: the task's"
  git -C "${ticket_wt:?}" commit -q --allow-empty -m "feat: ticket 02's"

  make_machine laptop
  steal_lease laptop home-pc
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 team-doctor
  team_origin=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  assert_equal "$(worktree_salvage)" \
"FAIL salvage T1 site: ~/site-wt/1 has 1 commit on no origin branch; fix: git -C ~/site-wt/1 push $team_origin HEAD:refs/heads/salvage/site/T1-home-pc
FAIL salvage T1 site--02: ~/site-wt/2 has 1 commit on no origin branch; fix: git -C ~/site-wt/2 push $team_origin HEAD:refs/heads/salvage/site/T1--02-home-pc"

  # Both fixes keep both heads, neither overwriting the other, and the line passes.
  while IFS= read -r fix; do eval "$fix" >/dev/null 2>&1; done < <(worktree_salvage | sed 's/.*; fix: //')
  assert_equal "$(git -C "${team_origin:?}" rev-parse refs/heads/salvage/site/T1-home-pc)" "$(git -C "${task_wt:?}" rev-parse HEAD)"
  assert_equal "$(git -C "${team_origin:?}" rev-parse refs/heads/salvage/site/T1--02-home-pc)" "$(git -C "${ticket_wt:?}" rev-parse HEAD)"
  run_bin -1 team-doctor
  assert_equal "$(worktree_salvage)" "PASS salvage: no task worktree here holds work that neither origin nor a salvage branch keeps"
}

@test "on a fenced machine, a worktree whose .git file names another git directory gets its salvage line from the repository's record" {
  only_checks 230-salvage.sh
  tools_at arch
  # T1's worktree with a commit on no origin branch, its .git file then naming another git
  # directory.
  local task_wt=$HOME/site-wt/1 team_origin
  git -C "${SITE:?}" worktree add -q -b feat/T1-x "$task_wt" origin/main
  jq -cn --arg wt "$task_wt" '{ts: "2026-10-23T09:00:00Z", task: "T1", event: "opened", project: "site",
    path: "small", type: "feat", title: "x", branch: "feat/T1-x", base: "main", base_sha: "0000000", worktree: $wt}' \
    >>"$TEAM_HOME/ledger.jsonl"
  git -C "${task_wt:?}" commit -q --allow-empty -m "feat: the task's"
  redirect_worktree_git "$task_wt"
  git -C "${task_wt:?}" status >/dev/null
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"

  make_machine laptop
  steal_lease laptop home-pc
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  run_bin -1 team-doctor
  team_origin=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  assert_equal "$(worktree_salvage)" \
    "FAIL salvage T1 site: ~/site-wt/1 has 1 commit on no origin branch; fix: git -C ~/site-wt/1 push $team_origin HEAD:refs/heads/salvage/site/T1-home-pc"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
}

@test "on a fenced machine, the team home's records origin lacks get a salvage records line, whose fix keeps them on a salvage branch" {
  only_checks 230-salvage.sh
  tools_at arch
  local team_origin dev
  team_origin=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  # Level with origin: what the doctor's machine wrote is committed and pushed.
  git -C "${TEAM_HOME:?}" add -A
  git -C "${TEAM_HOME:?}" commit -q -m "chore: the machine"
  git -C "${TEAM_HOME:?}" push -q origin dev
  dev=$(git -C "${team_origin:?}" rev-parse dev)
  # Two ledger lines appended since the last commit.
  local event='{"ts":"2026-10-23T09:00:00Z","task":"T1","event":"paused","reason":"x"}'
  printf '%s\n' "$event" "$event" >>"$TEAM_HOME/ledger.jsonl"

  # Not fenced: no salvage records line.
  run_bin -0 team-doctor
  [[ $output != *"salvage records"* ]]

  # home-pc held the lease at epoch 1; laptop stole it.
  make_machine laptop
  steal_lease laptop home-pc
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  local fix="git -C $TEAM_HOME push $team_origin HEAD:refs/heads/salvage/records/home-pc-1"
  local commit="git -C $TEAM_HOME add -A -- ledger.jsonl && git -C $TEAM_HOME commit -m \"wip: salvage records from home-pc\", then"
  run_bin -1 team-doctor
  assert_equal "$(line_of "salvage records")" \
    "FAIL salvage records: $TEAM_HOME has uncommitted records (ledger.jsonl: 2 new lines); fix: $commit $fix"

  # Committed but not pushed: the count of commits origin's dev lacks.
  git -C "${TEAM_HOME:?}" commit -q -m "chore: ledger" ledger.jsonl
  run_bin -1 team-doctor
  assert_equal "$(line_of "salvage records")" "FAIL salvage records: $TEAM_HOME has 1 commit origin's dev lacks; fix: $fix"

  # Both, with another record changed: the count, the ledger's one new line and the path.
  printf '%s\n' "$event" >>"$TEAM_HOME/ledger.jsonl"
  echo "# changed" >>"$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  commit="git -C $TEAM_HOME add -A -- ledger.jsonl projects.toml && git -C $TEAM_HOME commit -m \"wip: salvage records from home-pc\", then"
  assert_equal "$(line_of "salvage records")" \
    "FAIL salvage records: $TEAM_HOME has 1 commit origin's dev lacks and uncommitted records (ledger.jsonl: 1 new line; projects.toml); fix: $commit $fix"

  # Daniel runs the fix: the salvage branch holds every line, origin's dev is unmoved, and the
  # line passes.
  local out
  out=$(line_of "salvage records" | sed 's/.*; fix: //; s/, then / \&\& /')
  eval "$out" >/dev/null 2>&1
  assert_equal "$(git -C "${team_origin:?}" show refs/heads/salvage/records/home-pc-1:ledger.jsonl | grep -c '"paused"')" 3
  assert_equal "$(git -C "${team_origin:?}" show refs/heads/salvage/records/home-pc-1:ledger.jsonl)" "$(cat "$TEAM_HOME/ledger.jsonl")"
  assert_equal "$(git -C "${team_origin:?}" rev-parse dev)" "$dev"
  run_bin -1 team-doctor
  assert_equal "$(line_of "salvage records")" "PASS salvage records: the team home holds no records that neither origin's dev nor a salvage branch keeps"

  # A line logged after the salvage needs salvaging again.
  printf '%s\n' "$event" >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-doctor
  assert_equal "$(line_of "salvage records" | cut -d: -f1)" "FAIL salvage records"

  # Level with origin's dev and nothing uncommitted passes too.
  git -C "${TEAM_HOME:?}" commit -q -m "chore: ledger" ledger.jsonl
  git -C "${TEAM_HOME:?}" push -q origin dev
  run_bin -1 team-doctor
  assert_equal "$(line_of "salvage records")" "PASS salvage records: the team home holds no records that neither origin's dev nor a salvage branch keeps"
}

@test "on a fenced machine, a waiting list, a view of the queue or the preferences record written since the last commit needs no salvage, since the new holder writes them from the ledger" {
  only_checks 230-salvage.sh
  tools_at arch
  local team_origin
  team_origin=$(git -C "${TEAM_HOME:?}" remote get-url origin)
  mkdir -p "$TEAM_HOME/tasks/T1"
  echo "# Plan" >"$TEAM_HOME/tasks/T1/plan.md"
  git -C "${TEAM_HOME:?}" add -A
  git -C "${TEAM_HOME:?}" commit -q -m "chore: the machine"
  git -C "${TEAM_HOME:?}" push -q origin dev
  make_machine laptop
  steal_lease laptop home-pc
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  echo '{"since": "2026-10-22T14:00:00Z", "holder": "laptop", "epoch": 2}' >"$HOME/.local/state/agent-team/fenced"
  # waiting.md, waiting.json, tasks/queue.md and preferences.md, new or changed since a commit,
  # are all it holds: it passes.
  echo "**Waiting on you**" >"$TEAM_HOME/waiting.md"
  echo "# Queued work" >"$TEAM_HOME/tasks/queue.md"
  echo "# Daniel's preferences" >"$TEAM_HOME/preferences.md"
  echo '{"schema": "team-waiting/1", "items": [], "standing": [], "posted": null}' >"$TEAM_HOME/waiting.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of "salvage records")" "PASS salvage records: the team home holds no records that neither origin's dev nor a salvage branch keeps"
  git -C "${TEAM_HOME:?}" add waiting.md waiting.json tasks/queue.md preferences.md
  git -C "${TEAM_HOME:?}" commit -q -m "chore: waiting"
  git -C "${TEAM_HOME:?}" push -q origin dev
  echo "Nothing waits on you." >>"$TEAM_HOME/waiting.md"
  echo "Nothing is queued." >>"$TEAM_HOME/tasks/queue.md"
  echo "No preferences yet." >>"$TEAM_HOME/preferences.md"
  echo '{}' >"$TEAM_HOME/waiting.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of "salvage records")" "PASS salvage records: the team home holds no records that neither origin's dev nor a salvage branch keeps"

  # Beside a ledger line, the fix commits the ledger alone.
  echo '{"ts":"2026-10-23T09:00:00Z","task":"T1","event":"paused","reason":"x"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-doctor
  assert_equal "$(line_of "salvage records")" \
    "FAIL salvage records: $TEAM_HOME has uncommitted records (ledger.jsonl: 1 new line); fix: git -C $TEAM_HOME add -A -- ledger.jsonl && git -C $TEAM_HOME commit -m \"wip: salvage records from home-pc\", then git -C $TEAM_HOME push $team_origin HEAD:refs/heads/salvage/records/home-pc-1"
}

@test "the offline line warns with the outage's start and age while the heartbeat holds the team" {
  only_checks 250-offline.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of offline)" "PASS offline: the team is not holding for an outage"
  jq -n '{since: (now - 35 * 60 | floor | todate), posted: true}' >"$HOME/.local/state/agent-team/offline"
  run_bin -0 team-doctor
  assert_equal "$(line_of offline)" "WARN offline: offline since $(jq -r .since "$HOME/.local/state/agent-team/offline") (35 minutes); fix: check this machine's network; the heartbeat resumes the team when GitHub answers"
}

@test "the heartbeat line: PASS enabled on the holder or disabled elsewhere, FAIL otherwise with the command, WARN for a job not as defined" {
  only_checks 240-heartbeat.sh
  tools_at arch
  make_machine laptop
  "$REPO_ROOT/bin/team-timers" disable >/dev/null
  run_bin -1 team-doctor
  assert_equal "$(line_of heartbeat)" "FAIL heartbeat: disabled, but this machine holds the lease; fix: team-timers enable"

  # Enabled on the holder, but as an older checkout wrote it: a warning, which enable puts right.
  "$CODE_CHECKOUT/bin/team-timers" enable >/dev/null
  run_bin -0 team-doctor
  assert_equal "$(line_of heartbeat)" "PASS heartbeat: enabled, and this machine holds the lease"
  # teamd writes the job its build's system takes: a launchd plist on a Mac, else a systemd unit.
  if [[ $(command -p uname) == Darwin ]]; then
    sed -i 's|<string>serve</string>|&<string>--old</string>|' \
      "$HOME/Library/LaunchAgents/agent-team-teamd.plist"
  else
    sed -i 's/ serve$/ serve --old/' "$HOME/.config/systemd/user/agent-team-teamd.service"
  fi
  run_bin -0 team-doctor
  assert_equal "$(line_of heartbeat)" "WARN heartbeat: enabled, but the installed job is not the one this checkout defines; fix: team-timers enable"
  "$CODE_CHECKOUT/bin/team-timers" enable >/dev/null
  run_bin -0 team-doctor
  assert_equal "$(line_of heartbeat)" "PASS heartbeat: enabled, and this machine holds the lease"
  "$REPO_ROOT/bin/team-timers" disable >/dev/null

  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -0 team-doctor
  assert_equal "$(line_of heartbeat)" "PASS heartbeat: disabled, and this machine does not hold the lease"

  on_machine laptop run -0 "$REPO_ROOT/bin/team" lease take
  "$CODE_CHECKOUT/bin/team-timers" enable >/dev/null
  run_bin -1 team-doctor
  assert_equal "$(line_of heartbeat)" "FAIL heartbeat: enabled, but this machine does not hold the lease; fix: team-timers disable"

  # With the lease unconfirmed, the doctor cannot say which it should be.
  git -C "${TEAM_HOME:?}" remote set-url origin https://127.0.0.1:9/agent-team.git
  run_bin -1 team-doctor
  assert_equal "$(line_of heartbeat)" "WARN heartbeat: enabled, but whether it should be waits on the lease line; fix: the lease line's fix, then run team-doctor again"

  # A heartbeat team-timers cannot read fails with its reason.
  stub_reply uname FreeBSD
  run_bin -1 team-doctor
  assert_equal "$(line_of heartbeat)" "FAIL heartbeat: FreeBSD has neither systemd nor launchd; the heartbeat runs on Linux or macOS; fix: fix what team-timers names, then run team-doctor again"
}

@test "the health line: PASS with the plain healthy line on the holder, FAIL on a heartbeat or checkpoint problem, WARN on any other, PASS off the lease" {
  only_checks 245-health.sh
  tools_at arch
  # The heartbeat's runs below post to a fake Discord, and list the two sessions it supervises, the
  # coordinator and the assistant.
  stub_script curl <<'EOF'
source "$STUB_FIXTURES/inbox.sh"
echo "curl: (22) The requested URL returned error: 404" >&2
exit 22
EOF
  inbox_discord
  echo '[{"id": "c0ffee00", "name": "coordinator", "status": "idle"}, {"id": "a5515700", "name": "assistant", "status": "idle"}]' >"$STUB_FIXTURES/agents.json"
  # GitHub answers the heartbeat's github step with an idle hour, so its runs below are good.
  github_heartbeat_stub
  local state=$HOME/.local/state/agent-team fix
  fix="read ~/.local/state/agent-team/heartbeat-failures.log for each failed step's reason, fix what it names, then run team-checkpoint --force"

  # As set up, a good run just ended.
  run_bin -0 team-doctor
  [[ $(line_of health) =~ ^"PASS health: ok - last checkpoint "[0-9T:-]+"Z (0 minutes ago), lease renewed "[0-9T:-]+"Z (0 minutes ago), coordinator live"$ ]]

  # The holder before its first run: an unknown health, a warning.
  rm "$state/health.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of health)" "WARN health: unknown - no health record yet; the heartbeat writes one each run; fix: fix what each problem names; team-timers health lists them"

  # After a good run, the plain healthy line.
  run -0 "$CODE_CHECKOUT/bin/team-timers" run
  run_bin -0 team-doctor
  [[ $(line_of health) =~ ^"PASS health: ok - last checkpoint "[0-9T:-]+"Z (0 minutes ago), lease renewed "[0-9T:-]+"Z (0 minutes ago), coordinator live, assistant live"$ ]]

  # A failing checkpoint fails, naming it, with the failures log and a forced checkpoint as the fix.
  git -C "${TEAM_HOME:?}" checkout -q --detach
  touch -d '-5 minutes' "$state/last-checkpoint"
  run -1 "$CODE_CHECKOUT/bin/team-timers" run
  run_bin -1 team-doctor
  [[ $(line_of health) =~ ^"FAIL health: checkpoint failing since "[0-9T:-]+"Z (1 run): team home: not on a branch, so the records are not committed; fix: $fix"$ ]]
  git -C "${TEAM_HOME:?}" checkout -q dev

  # Any other problem warns: the digest step failing, on a schedule that is no JSON object.
  mkdir -p "$TEAM_HOME/assistant"
  echo '[]' >"$TEAM_HOME/assistant/digest.json"
  run -0 "$CODE_CHECKOUT/bin/team-timers" run
  run_bin -0 team-doctor
  [[ $(line_of health) =~ ^"WARN health: digest failing since "[0-9T:-]+"Z (1 run): assistant/digest.json: not a JSON object; fix: fix what each problem names; team-timers health lists them"$ ]]
  rm "$TEAM_HOME/assistant/digest.json"

  # Cores full for an hour are the team at work, so the line passes, saying so; beside another
  # problem, it warns as that one does.
  run -0 "$CODE_CHECKOUT/bin/team-timers" run
  local since
  since=$(date -u -d '-61 minutes' +%FT%TZ)
  jq --arg since "$since" --arg now "$(date -u +%FT%TZ)" '.cores = {at: $now, full: true, since: $since, says: "full"}' \
    "$state/health.json" >"$state/health.json.new"
  mv "$state/health.json.new" "$state/health.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of health)" "PASS health: the cores have been full since $since"
  jq '.steps.digest = {since: .cores.at, runs: 1, reason: "no schedule", run: "r"}' "$state/health.json" >"$state/health.json.new"
  mv "$state/health.json.new" "$state/health.json"
  run_bin -0 team-doctor
  [[ $(line_of health) == "WARN health: the cores have been full since $since; digest failing since "* ]]

  # A heartbeat that last ran 20 minutes ago fails, as the heartbeat problem.
  run -0 "$CODE_CHECKOUT/bin/team-timers" run
  local ago
  ago=$(date -u -d '-20 minutes' +%FT%TZ)
  jq --arg ago "$ago" '.last_run.start = $ago' "$state/health.json" >"$state/health.json.new"
  mv "$state/health.json.new" "$state/health.json"
  jq --arg ago "$ago" '.written_at = $ago' "$state/lease.json" >"$state/lease.json.new"
  mv "$state/lease.json.new" "$state/lease.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of health)" "FAIL health: the heartbeat last ran $ago (20 minutes ago); fix: $fix"

  # A team-timers that prints no view fails with its reason.
  mv "$CODE_CHECKOUT/bin/team-timers" "$BATS_TEST_TMPDIR/team-timers"
  printf '#!/usr/bin/env bash\necho "team-timers: cannot read the health record" >&2\nexit 1\n' >"$CODE_CHECKOUT/bin/team-timers"
  chmod +x "$CODE_CHECKOUT/bin/team-timers"
  run_bin -1 team-doctor
  assert_equal "$(line_of health)" "FAIL health: team-timers health printed no view: cannot read the health record; fix: fix what team-timers names, then run team-doctor again"
  mv -f "$BATS_TEST_TMPDIR/team-timers" "$CODE_CHECKOUT/bin/team-timers"

  # Off the lease, whatever the record says, it keeps no health.
  run -0 "$REPO_ROOT/bin/team" lease release
  run_bin -0 team-doctor
  assert_equal "$(line_of health)" "PASS health: this machine does not hold the lease, so it keeps no health"
}
