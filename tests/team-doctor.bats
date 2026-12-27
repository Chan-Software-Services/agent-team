#!/usr/bin/env bats
# shellcheck disable=SC2153 # LOCK and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the machine, team home, git hooks, guard hooks, records hooks, logins and Claude config
# lines, --json, and the checks of bin/lib/doctor.d/ in name order;
# team-doctor-*.bats hold the other lines.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
}

@test "without a machine name the machine line fails with the command that writes one" {
  only_checks 070-machine.sh 220-lease.sh
  tools_at arch
  rm "$HOME/.config/agent-team/machine"
  run_bin -1 team-doctor
  assert_equal "$(line_of machine)" "FAIL machine: this machine has no team name; fix: echo <name> > ~/.config/agent-team/machine"
  assert_equal "$(line_of lease)" "FAIL lease: this machine has no team name to read the lease with; fix: the machine line's fix, then run team-doctor again"
  echo Home_PC >"$HOME/.config/agent-team/machine"
  run_bin -1 team-doctor
  assert_equal "$(line_of machine)" "FAIL machine: ~/.config/agent-team/machine names 'Home_PC', not a lower-case kebab-case name like home-pc; fix: echo <name> > ~/.config/agent-team/machine"
}

@test "the git hooks line fails unless the code checkout's own core.hooksPath is bin/hooks/git, with Daniel's command" {
  only_checks 090-git-hooks.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of 'git hooks')" "PASS git hooks: core.hooksPath is bin/hooks/git"
  local fix="fix: Daniel runs git -C $CODE_CHECKOUT config core.hooksPath bin/hooks/git"
  git -C "${CODE_CHECKOUT:?}" config core.hooksPath .git/hooks
  run_bin -1 team-doctor
  assert_equal "$(line_of 'git hooks')" "FAIL git hooks: core.hooksPath is .git/hooks, not bin/hooks/git; $fix"
  # Set only globally, it does not count: the guard is the code checkout's.
  git -C "${CODE_CHECKOUT:?}" config --unset core.hooksPath
  git config --global core.hooksPath bin/hooks/git
  run_bin -1 team-doctor
  assert_equal "$(line_of 'git hooks')" "FAIL git hooks: core.hooksPath is unset, so git runs none of bin/hooks/git; $fix"
  git config --global --unset core.hooksPath
  # Nor in the team home: the code checkout is the one the line reads.
  git -C "${TEAM_HOME:?}" config core.hooksPath bin/hooks/git
  run_bin -1 team-doctor
  assert_equal "$(line_of 'git hooks')" "FAIL git hooks: core.hooksPath is unset, so git runs none of bin/hooks/git; $fix"
  # Under HOME, the command names the code checkout from ~.
  mv "$CODE_CHECKOUT" "$HOME/agent-team"
  CODE_CHECKOUT=$HOME/agent-team run_bin -1 team-doctor
  assert_equal "$(line_of 'git hooks')" \
    "FAIL git hooks: core.hooksPath is unset, so git runs none of bin/hooks/git; fix: Daniel runs git -C ~/agent-team config core.hooksPath bin/hooks/git"
}

# Put <hook> of the code checkout's bin/hooks/ in place of its shared copy, as the Bash read from
# stdin: guard_is <hook>
guard_is() {
  local hook=$CODE_CHECKOUT/bin/hooks/$1
  rm "$hook"
  { echo '#!/usr/bin/env bash'; cat; } >"$hook"
  chmod +x "$hook"
}

@test "the guard hooks line runs each guard on a harmless call and fails naming each one that does not pass" {
  only_checks 092-guard-hooks.sh
  tools_at arch
  # The content scan reads the owner's details and each registered project's markers.
  scan_registry
  local passes="PASS guard hooks: scratch-only-edits, command-guard, team guard fence, team guard fence --coordinator, team guard fence --assistant and session-records-guard each pass a harmless Bash call (ls), assistant-discord-guard a read of #assistant, reply-scan a harmless reply, and session-records-guard a Read outside the session records"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'guard hooks')" "$passes"
  # --json gives the line too.
  run_bin -0 --separate-stderr team-doctor --json
  jq -e '.[] | select(.check == "guard hooks") | .verdict == "PASS" and .fix == ""' <<<"$output"
  # The Discord guard read #assistant itself, asking Discord nothing.
  assert_equal "$(stub_calls curl)" ""
  # With no team home named, each still decides on ls: team guard fence refuses only what the lease
  # decides, and the Discord guard needs it only for a reply's files; the content scan cannot read
  # the projects' markers, so it would block every reply, and the line says so.
  rm "$HOME/.config/agent-team/home"
  run env -u TEAM_HOME "$CODE_CHECKOUT/bin/team-doctor"
  local fix="fix: fix each hook named, of $CODE_CHECKOUT/bin/hooks or $CODE_CHECKOUT/bin/team's team guard fence, then run team-doctor again"
  assert_equal "$(line_of 'guard hooks')" "FAIL guard hooks: on a harmless call (ls, a read of #assistant, a harmless reply, or a Read outside the session records), reply-scan exited 2 (\"Blocked: the content scan cannot run: neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home; every post is refused until the team home is there, since each project's real-data markers live in it.\"), so each blocks every call it guards; $fix"
  echo "$TEAM_HOME" >"$HOME/.config/agent-team/home"
  # A missing owner's details file blocks every reply too.
  mv "$HOME/.config/agent-team/owner-details.json" "$BATS_TEST_TMPDIR/owner-details.json"
  run_bin -1 team-doctor
  assert_contains "$(line_of 'guard hooks')" "reply-scan exited 2 (\"Blocked: the content scan cannot run: ~/.config/agent-team/owner-details.json is missing, and every post is refused until it is there."
  mv "$BATS_TEST_TMPDIR/owner-details.json" "$HOME/.config/agent-team/owner-details.json"
  # A command of its own that fails inside scratch-only-edits (its read of the cwd) ends as the
  # guard's refusal, which the line quotes; the other guards still pass.
  fails_on_call jq '.cwd // empty'
  run_bin -1 team-doctor
  assert_equal "$(line_of 'guard hooks')" "FAIL guard hooks: on a harmless call (ls, a read of #assistant, a harmless reply, or a Read outside the session records), scratch-only-edits exited 2 (\"Blocked by scratch-only-edits: it failed with exit 5 before it could decide, and a guard that cannot decide refuses; report it as BLOCKED and do not reach it another way.\"), so each blocks every call it guards; $fix"
  rm "$BATS_TEST_TMPDIR/stubs/jq"
  # A guard that dies on its own, with or without a word on stderr, and one past its timeout.
  guard_is scratch-only-edits <<<'echo "line 3: broken" >&2; echo more >&2; exit 1'
  guard_is command-guard <<<'exit 127'
  # A team that answers team guard fence alone, and times out with a role flag.
  printf '#!/usr/bin/env bash\n[[ $# -eq 2 ]] || exit 124\nexit 0\n' >"$BATS_TEST_TMPDIR/team-fence-stub"
  chmod +x "$BATS_TEST_TMPDIR/team-fence-stub"
  TEAM_CLI=$BATS_TEST_TMPDIR/team-fence-stub run_bin -1 team-doctor
  assert_equal "$(line_of 'guard hooks')" "FAIL guard hooks: on a harmless call (ls, a read of #assistant, a harmless reply, or a Read outside the session records), scratch-only-edits exited 1 (\"line 3: broken\"); command-guard exited 127; team guard fence --coordinator did not answer within its 60 s; team guard fence --assistant did not answer within its 60 s, so each blocks every call it guards; $fix"
  # The Discord guard fails on its own input: with no #assistant set, it cannot decide.
  guard_is scratch-only-edits <<<'exit 0'
  guard_is command-guard <<<'exit 0'
  TEAM_ASSISTANT_CHANNEL='' run_bin -1 team-doctor
  assert_equal "$(line_of 'guard hooks')" "FAIL guard hooks: on a harmless call (ls, a read of #assistant, a harmless reply, or a Read outside the session records), assistant-discord-guard exited 2 (\"Blocked: no assistant channel is set (TEAM_ASSISTANT_CHANNEL is empty), so assistant-discord-guard cannot tell #assistant; a guard that cannot decide refuses, so tell Daniel and do not reach it another way.\"), so each blocks every call it guards; $fix"
  # The session records guard fails on its own input too: the others pass a Read it cannot read.
  guard_is session-records-guard <<<'[[ $(jq -r .tool_name) != Read ]] || { echo "Blocked by session-records-guard: broken" >&2; exit 2; }'
  run_bin -1 team-doctor
  assert_equal "$(line_of 'guard hooks')" "FAIL guard hooks: on a harmless call (ls, a read of #assistant, a harmless reply, or a Read outside the session records), session-records-guard exited 2 (\"Blocked by session-records-guard: broken\"), so each blocks every call it guards; $fix"
  # One that fails only on the harmless Bash call is named the same way.
  guard_is session-records-guard <<<'[[ $(jq -r .tool_name) != Bash ]] || { echo "Blocked by session-records-guard: broken on Bash" >&2; exit 2; }'
  run_bin -1 team-doctor
  assert_equal "$(line_of 'guard hooks')" "FAIL guard hooks: on a harmless call (ls, a read of #assistant, a harmless reply, or a Read outside the session records), session-records-guard exited 2 (\"Blocked by session-records-guard: broken on Bash\"), so each blocks every call it guards; $fix"
  # Its real calls are the harmless ls and a Read of a file in the doctor's scratch directory, both
  # by a session that is no UUID.
  guard_is session-records-guard <<<'jq -c . >>"$BATS_TEST_TMPDIR/records-guard-calls"'
  run_bin -0 team-doctor
  assert_equal "$(line_of 'guard hooks')" "$passes"
  assert_equal "$(jq -r '.tool_name + " " + .session_id' "$BATS_TEST_TMPDIR/records-guard-calls")" "Bash team-doctor
Read team-doctor"
  jq -se '.[0].tool_input.command == "ls" and (.[1] | (.tool_input.file_path | endswith("/session-records-guard-probe"))
    and (.cwd as $cwd | .tool_input.file_path | startswith($cwd + "/")))' "$BATS_TEST_TMPDIR/records-guard-calls"
}

@test "the team home line names the team home and what named it: TEAM_HOME or ~/.config/agent-team/home" {
  only_checks 080-team-home.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home')" "PASS team home: $TEAM_HOME, named by TEAM_HOME: a checkout of its own on dev, with an origin"
  # The setting, relative to HOME: the doctor finds the team home as every script does.
  mv "$TEAM_HOME" "$HOME/agent-team-records"
  echo agent-team-records >"$HOME/.config/agent-team/home"
  unset TEAM_HOME
  run "$CODE_CHECKOUT/bin/team-doctor"
  assert_equal "$(line_of 'team home')" \
    "PASS team home: ~/agent-team-records, named by ~/.config/agent-team/home: a checkout of its own on dev, with an origin"
  # TEAM_HOME wins over the setting.
  echo elsewhere >"$HOME/.config/agent-team/home"
  TEAM_HOME=$HOME/agent-team-records run "$CODE_CHECKOUT/bin/team-doctor"
  assert_equal "$(line_of 'team home')" \
    "PASS team home: ~/agent-team-records, named by TEAM_HOME: a checkout of its own on dev, with an origin"
}

@test "the records hooks line fails unless the team home's own core.hooksPath is the code's records-git, by absolute path" {
  only_checks 095-records-hooks.sh
  tools_at arch
  local want=$CODE_CHECKOUT/bin/hooks/records-git
  local fix="fix: Daniel runs git -C $TEAM_HOME config core.hooksPath $want"
  git -C "${TEAM_HOME:?}" config --unset core.hooksPath || true
  run_bin -1 team-doctor
  assert_equal "$(line_of 'records hooks')" \
    "FAIL records hooks: the team home's core.hooksPath is unset, so git runs no data check on its commits; $fix"
  # The code's own hooks are the wrong ones for the records.
  git -C "${TEAM_HOME:?}" config core.hooksPath bin/hooks/git
  run_bin -1 team-doctor
  assert_equal "$(line_of 'records hooks')" \
    "FAIL records hooks: the team home's core.hooksPath is bin/hooks/git, not $want; $fix"
  git -C "${TEAM_HOME:?}" config core.hooksPath "$want/"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'records hooks')" "PASS records hooks: the team home's core.hooksPath is $want"
  # Run from a worktree of the code, the line still names the primary checkout's hooks.
  git -C "${CODE_CHECKOUT:?}" checkout -q -b feat/T1-thing
  git -C "${CODE_CHECKOUT:?}" add -A
  git -C "${CODE_CHECKOUT:?}" commit -q -m "chore: the code"
  git -C "${CODE_CHECKOUT:?}" worktree add -q "$BATS_TEST_TMPDIR/wt" -b feat/T2-other
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/wt run_bin team-doctor
  assert_equal "$(line_of 'records hooks')" "PASS records hooks: the team home's core.hooksPath is $want"
}

@test "with neither TEAM_HOME nor the setting, the team home line fails with the setting's fix" {
  only_checks 080-team-home.sh 085-team-home-fetch.sh 087-team-home-pack.sh 095-records-hooks.sh 180-records.sh 185-trust-team-home.sh 240-heartbeat.sh
  tools_at arch
  rm "$HOME/.config/agent-team/home"
  unset TEAM_HOME
  run -1 "$CODE_CHECKOUT/bin/team-doctor"
  # With no ~/agent-team-records the fix clones it first, since the setting would name a missing
  # directory.
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: neither TEAM_HOME nor ~/.config/agent-team/home names one; fix: clone the team home, then name it: git clone --single-branch --branch dev https://github.com/Chan-Software-Services/agent-team-records.git ~/agent-team-records && git -C ~/agent-team-records remote set-branches --add origin lease && echo agent-team-records > ~/.config/agent-team/home"
  # With no team home there is no fetch or pack to check.
  assert_equal "$(line_of 'team home fetch')" ""
  assert_equal "$(line_of 'team home pack')" ""
  mkdir "$HOME/agent-team-records"
  # The whole doctor, since the heartbeat line shows every check before it ran to its end with no
  # team home.
  TEAM_DOCTOR_CHECKS='' run -1 "$CODE_CHECKOUT/bin/team-doctor"
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: neither TEAM_HOME nor ~/.config/agent-team/home names one; fix: name the team home's checkout, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  # The doctor goes on, the lines that read the team home failing with the same refusal.
  assert_contains "$(line_of records)" "FAIL records: "
  assert_equal "$(line_of 'records hooks')" \
    "FAIL records hooks: no team home to read it from (the team home line); fix: the team home line's fix, then run team-doctor again"
  assert_equal "$(line_of 'trust team home')" "WARN trust team home: not probed, since no team home is named; fix: the team home line's fix"
  assert_contains "$(line_of heartbeat)" "heartbeat: "
  assert_contains "$output" "neither TEAM_HOME nor ~/.config/agent-team/home names the team home; name its checkout there"
}

@test "a team home that is missing, no checkout of its own, without an origin or on a detached HEAD fails the team home line" {
  only_checks 080-team-home.sh
  tools_at arch
  local home=$TEAM_HOME named="named by TEAM_HOME" tmp
  tmp=$BATS_TEST_TMPDIR
  # Missing, named by the variable or by the setting (which no other script gets past).
  TEAM_HOME=$tmp/gone run_bin -1 team-doctor
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: $tmp/gone, $named, is not a directory; fix: clone the team home to $tmp/gone, or set TEAM_HOME to its checkout"
  echo agent-team-records >"$HOME/.config/agent-team/home"
  run -1 env -u TEAM_HOME "$CODE_CHECKOUT/bin/team-doctor"
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: ~/agent-team-records, named by ~/.config/agent-team/home, is not a directory; fix: clone the team home to ~/agent-team-records, or name the team home's checkout, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  : >"$HOME/.config/agent-team/home"
  run -1 env -u TEAM_HOME "$CODE_CHECKOUT/bin/team-doctor"
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: the setting ~/.config/agent-team/home names no team home; fix: name the team home's checkout, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  # The code checkout, a checkout with an origin of its own, holds no records.
  git -C "${CODE_CHECKOUT:?}" remote add origin https://github.com/chanjdaniel/agent-team.git
  TEAM_HOME=$CODE_CHECKOUT run_bin -1 team-doctor
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: $CODE_CHECKOUT, $named, is the code checkout, which holds no records; fix: clone the team home to ~/agent-team-records, then name the team home's checkout, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home"
  # A plain directory, a subdirectory of a checkout, and a worktree of another checkout.
  mkdir -p "$tmp/plain" "$home/tasks"
  TEAM_HOME=$tmp/plain run_bin -1 team-doctor
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: $tmp/plain, $named, is not a git checkout of its own; fix: move it aside, then clone the team home to $tmp/plain"
  TEAM_HOME=$home/tasks run_bin -1 team-doctor
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: $home/tasks, $named, is not a git checkout of its own; fix: move it aside, then clone the team home to $home/tasks"
  git -C "${home:?}" worktree add -q "$tmp/wt"
  TEAM_HOME=$tmp/wt run_bin -1 team-doctor
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: $tmp/wt, $named, is a worktree of $home, not a checkout of its own; fix: move it aside, then clone the team home to $tmp/wt"
  # No origin, then a detached HEAD.
  git -C "${home:?}" remote rename origin elsewhere
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: $home, $named, has no remote origin; fix: git -C $home remote add origin <the team home's repository URL>"
  git -C "${home:?}" remote rename elsewhere origin
  git -C "${home:?}" checkout -q --detach
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home')" \
    "FAIL team home: $home, $named, is on a detached HEAD, so its records would be committed on no branch; fix: git -C $home switch dev"
}

@test "the team home pack line counts the loose objects, and warns at twice the heartbeat's 200 with the fix" {
  only_checks 087-team-home-pack.sh
  tools_at arch
  local home=$TEAM_HOME
  run_bin -0 team-doctor
  [[ $(line_of 'team home pack') =~ ^"PASS team home pack: "[0-9]+" loose objects (the heartbeat packs it at 200), "[0-9.]+" "(bytes|KiB)" in packs"$ ]]
  add_loose 400
  run_bin -0 team-doctor
  [[ $(line_of 'team home pack') =~ ^"WARN team home pack: "[0-9]+" loose objects, ".*" in packs; the lease holder's heartbeat packs it at 200 (team-timers run's pack step); fix: git -C $home gc --quiet"$ ]]
  eval "$(line_of 'team home pack' | sed 's/.*; fix: //')"
  run_bin -0 team-doctor
  [[ $(line_of 'team home pack') =~ ^"PASS team home pack: 0 loose objects (the heartbeat packs it at 200), "[0-9.]+" KiB in packs"$ ]]
}

@test "the team home fetch line passes on a team home cloned to fetch only dev and lease, as SETUP.md clones it" {
  only_checks 085-team-home-fetch.sh
  tools_at arch
  local origin=$BATS_TEST_TMPDIR/origin/agent-team.git clone=$HOME/agent-team-records
  git -C "${origin:?}" branch wip/home/T1 dev
  git clone -q --single-branch --branch dev "$origin" "$clone"
  git -C "${clone:?}" remote set-branches --add origin lease
  git -C "${clone:?}" fetch -q origin
  assert_equal "$(git -C "${clone:?}" for-each-ref --format='%(refname)' refs/remotes | grep -v '/HEAD$')" "refs/remotes/origin/dev
refs/remotes/origin/lease"
  TEAM_HOME=$clone run_bin team-doctor
  assert_equal "$(line_of 'team home fetch')" "PASS team home fetch: fetches only dev and lease"
}

@test "the team home fetch line warns on a team home that fetches every branch, or keeps another's remote-tracking branch, with the fix" {
  only_checks 085-team-home-fetch.sh
  tools_at arch
  local origin=$BATS_TEST_TMPDIR/origin/agent-team.git home=$TEAM_HOME
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home fetch')" "PASS team home fetch: fetches only dev and lease"
  # A default clone's refspec, and the wip/* and salvage/* branches it fetched.
  git -C "${origin:?}" branch wip/home/T1 dev
  git -C "${origin:?}" branch salvage/home/T1-laptop dev
  git -C "${home:?}" config --replace-all remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  git -C "${home:?}" fetch -q origin
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home fetch')" \
    "WARN team home fetch: fetches +refs/heads/*:refs/remotes/origin/*, not only dev and lease, and keeps origin/salvage/home/T1-laptop, origin/wip/home/T1; fix: git -C $home remote set-branches origin dev lease && git -C $home branch -r -d origin/salvage/home/T1-laptop origin/wip/home/T1"
  # The fix, run: the line passes, and a fetch brings no wip/* again.
  eval "$(line_of 'team home fetch' | sed 's/.*; fix: //')"
  git -C "${home:?}" fetch -q origin
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home fetch')" "PASS team home fetch: fetches only dev and lease"
  assert_equal "$(git -C "${home:?}" for-each-ref --format='%(refname)' refs/remotes | grep -v '/HEAD$')" "refs/remotes/origin/dev
refs/remotes/origin/lease"
  # Narrowed, but a leftover branch kept, or a refspec missing.
  git -C "${home:?}" update-ref refs/remotes/origin/wip/home/T1 dev
  git -C "${home:?}" remote set-branches origin dev
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home fetch')" \
    "WARN team home fetch: fetches +refs/heads/dev:refs/remotes/origin/dev, not only dev and lease, and keeps origin/wip/home/T1; fix: git -C $home remote set-branches origin dev lease && git -C $home branch -r -d origin/wip/home/T1"
  git -C "${home:?}" remote set-branches origin dev lease
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home fetch')" \
    "WARN team home fetch: keeps origin/wip/home/T1; fix: git -C $home branch -r -d origin/wip/home/T1"
  git -C "${home:?}" config --unset-all remote.origin.fetch
  git -C "${home:?}" branch -q -r -d origin/wip/home/T1
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home fetch')" \
    "WARN team home fetch: fetches no branch, not only dev and lease; fix: git -C $home remote set-branches origin dev lease"
}

@test "the team home fetch line is left out while the team home line fails" {
  only_checks 085-team-home-fetch.sh
  tools_at arch
  git -C "${TEAM_HOME:?}" remote rename origin elsewhere
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home fetch')" ""
}

@test "the team home history line passes while the team home shares history with origin's dev, level, ahead or behind, reading it as last fetched" {
  only_checks 086-team-home-history.sh
  tools_at arch
  local origin=$BATS_TEST_TMPDIR/origin/agent-team.git home=$TEAM_HOME
  local pass="PASS team home history: shares history with origin's dev"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home history')" "$pass"
  # Ahead, with a records commit of its own.
  echo '{}' >>"$home/ledger.jsonl"
  git -C "${home:?}" add ledger.jsonl
  git -C "${home:?}" commit -q -m "chore: a record"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home history')" "$pass"
  # Behind, once another machine's push is fetched.
  push_to_dev "$origin" tasks/T1/plan.md >/dev/null
  git -C "${home:?}" fetch -q origin
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home history')" "$pass"
  # Rewritten on origin: the line fetches nothing, so it passes until a fetch brings the new dev.
  rewrite_origin_dev
  local before
  before=$(git -C "${home:?}" rev-parse refs/remotes/origin/dev)
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home history')" "$pass"
  assert_equal "$(git -C "${home:?}" rev-parse refs/remotes/origin/dev)" "$before"
  git -C "${home:?}" fetch -q origin
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home history')" \
    "FAIL team home history: $home shares no history with origin's dev, so its history was rewritten since it was cloned (the records rewrite of 2026-10-28, say), and nothing should read or pull it; fix: re-clone it, keeping this one aside, as sops/records-rewrite.md step 10 says: mv $home $home.pre-rewrite, a fresh clone of dev with lease added, its records guard, team-bootstrap --stage machine, and the ignored files carried over; never git pull into this clone"
  # Without origin's dev the line is left out: the fetch line and team-resume say why.
  git -C "${home:?}" update-ref -d refs/remotes/origin/dev
  run_bin -0 team-doctor
  assert_equal "$(line_of 'team home history')" ""
  assert_equal "$(line_of 'team home')" "PASS team home: $home, named by TEAM_HOME: a checkout of its own on dev, with an origin"
}

@test "the team home history line is left out while the team home line fails" {
  only_checks 086-team-home-history.sh
  tools_at arch
  rewrite_origin_dev
  git -C "${TEAM_HOME:?}" fetch -q origin
  git -C "${TEAM_HOME:?}" remote rename origin elsewhere
  run_bin -1 team-doctor
  assert_equal "$(line_of 'team home history')" ""
  assert_contains "$(line_of 'team home')" "FAIL team home: "
}

@test "Claude Code signed out, or signed in without a claude.ai account, fails the claude login line" {
  only_checks 100-claude-login.sh
  tools_at arch
  stub_script claude <<'EOF'
echo '{"loggedIn": false, "authMethod": "none"}'
exit 1
EOF
  run_bin -1 team-doctor
  assert_equal "$(line_of 'claude login')" "FAIL claude login: not signed in; fix: claude auth login --claudeai"

  stub_script claude <<'EOF'
echo '{"loggedIn": true, "authMethod": "api_key", "apiProvider": "firstParty"}'
EOF
  run_bin -1 team-doctor
  assert_equal "$(line_of 'claude login')" "FAIL claude login: signed in through api_key, not a claude.ai account; fix: claude auth logout, then claude auth login --claudeai"

  stub_script claude <<'EOF'
echo "unexpected" >&2
exit 3
EOF
  run_bin -1 team-doctor
  assert_equal "$(line_of 'claude login')" "FAIL claude login: \`claude auth status\` did not answer (exit 3); fix: install Claude Code (see tool claude), then claude auth login --claudeai"
}

@test "gh signed out fails the github login line" {
  only_checks 110-github-login.sh
  tools_at arch
  stub_script gh <<'EOF'
echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2
exit 1
EOF
  run_bin -1 team-doctor
  assert_equal "$(line_of 'github login')" "FAIL github login: gh auth status finds no working login for github.com; fix: gh auth login --hostname github.com --git-protocol https --web"
}

# review_app_machine: the reviewer App on (review_app_on: id 123456, slug team-reviewer), agent-team
# registered with its base dev, the App's key in place with mode 600, and dev's protection on
# GitHub requiring agent-review from the App, enforced for everyone (protected_by), with no ruleset.
# gh answers its login, the branch, from $STUB_FIXTURES/branch.json, or fails as
# $STUB_FIXTURES/branch.err says, its rulesets' rules from $STUB_FIXTURES/rules.json and ruleset
# <id> from $STUB_FIXTURES/ruleset-<id>.json (ruleset_pin writes both); Conventioner's main, the
# base of a project a test lists (review_app_lists), from $STUB_FIXTURES/listed/ (listed_pin).
review_app_machine() {
  review_app_on
  register agent-team Chan-Software-Services/agent-team direct-pr git
  local registry=$TEAM_HOME/projects.toml
  tac "$registry" | sed '0,/^base = "main"$/s//base = "dev"/' | tac >"$registry.new"
  mv "$registry.new" "$registry"
  mkdir -p "$HOME/.config/agent-team"
  echo "not a real key" >"$HOME/.config/agent-team/review-app.pem"
  chmod 600 "$HOME/.config/agent-team/review-app.pem"
  protected_by 123456 everyone
  echo '[]' >"$STUB_FIXTURES/rules.json"
  stub_script gh <<'EOF'
case $* in
  'auth status --hostname github.com') echo "  - Token: gho_fakefakefakefake" ;;
  'api repos/Chan-Software-Services/agent-team/branches/dev')
    if [[ -f $STUB_FIXTURES/branch.err ]]; then cat "$STUB_FIXTURES/branch.err" >&2; exit 1; fi
    cat "$STUB_FIXTURES/branch.json" ;;
  'api repos/Chan-Software-Services/agent-team/rules/branches/dev --paginate') cat "$STUB_FIXTURES/rules.json" ;;
  'api repos/Chan-Software-Services/agent-team/rulesets/'*) cat "$STUB_FIXTURES/ruleset-${2##*/}.json" ;;
  'api repos/Chan-Software-Services/Conventioner/branches/main') cat "$STUB_FIXTURES/listed/branch.json" ;;
  'api repos/Chan-Software-Services/Conventioner/rules/branches/main --paginate') cat "$STUB_FIXTURES/listed/rules.json" ;;
  'api repos/Chan-Software-Services/Conventioner/rulesets/'*) cat "$STUB_FIXTURES/listed/ruleset-${2##*/}.json" ;;
  *) echo "gh stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

# protected_by <app id|none> <enforcement level>: dev's protection on GitHub, as the branches API
# answers it, requiring the check test beside agent-review from App <app id> (or no agent-review
# at all), with required checks enforced for <enforcement level>.
protected_by() {
  jq -n --arg app "$1" --arg level "$2" '{name: "dev", protected: true, protection: {enabled: true,
    required_status_checks: {enforcement_level: $level, contexts: (["test"] + if $app == "none" then [] else ["agent-review"] end),
      checks: ([{context: "test", app_id: 15368}] + if $app == "none" then [] else [{context: "agent-review", app_id: ($app | tonumber)}] end)}}}' \
    >"$STUB_FIXTURES/branch.json"
}

# ruleset_pin <app id|none> [<actor type>...]: ruleset 7 (dev) on GitHub, requiring test from GitHub
# Actions and agent-review from App <app id> (none: from any source), each <actor type> a bypass
# actor of it with id 1, and classic protection off.
ruleset_pin() {
  jq -n --arg app "$1" '[{type: "required_status_checks", ruleset_id: 7, parameters: {strict_required_status_checks_policy: false,
    required_status_checks: [{context: "test", integration_id: 15368},
      ({context: "agent-review"} + if $app == "none" then {} else {integration_id: ($app | tonumber)} end)]}}]' \
    >"$STUB_FIXTURES/rules.json"
  printf '%s\n' "${@:2}" | jq -R 'select(. != "") | {actor_id: 1, actor_type: ., bypass_mode: "always"}' |
    jq -s '{id: 7, name: "dev", enforcement: "active", bypass_actors: .}' >"$STUB_FIXTURES/ruleset-7.json"
  echo '{"name": "dev", "protected": true, "protection": {"enabled": false,
    "required_status_checks": {"enforcement_level": "off", "contexts": [], "checks": []}}}' >"$STUB_FIXTURES/branch.json"
}

# listed_pin <app id|none> [<actor type>...]: Conventioner's main on GitHub held by its ruleset
# 27548362 (main) alone, as ruleset_pin holds dev: requiring test from GitHub Actions and
# agent-review from App <app id> (none: from any source), each <actor type> a bypass actor of it
# with id 1, and no classic protection.
listed_pin() {
  mkdir -p "$STUB_FIXTURES/listed"
  jq -n --arg app "$1" '[{type: "required_status_checks", ruleset_id: 27548362, parameters: {strict_required_status_checks_policy: false,
    required_status_checks: [{context: "test", integration_id: 15368},
      ({context: "agent-review"} + if $app == "none" then {} else {integration_id: ($app | tonumber)} end)]}}]' \
    >"$STUB_FIXTURES/listed/rules.json"
  printf '%s\n' "${@:2}" | jq -R 'select(. != "") | {actor_id: 1, actor_type: ., bypass_mode: "always"}' |
    jq -s '{id: 27548362, name: "main", enforcement: "active", bypass_actors: .}' >"$STUB_FIXTURES/listed/ruleset-27548362.json"
  echo '{"name": "main", "protected": true, "protection": {"enabled": false,
    "required_status_checks": {"enforcement_level": "off", "contexts": [], "checks": []}}}' >"$STUB_FIXTURES/listed/branch.json"
}

@test "with no bin/lib/review-app the review app line passes, saying the App is off, and reads nothing from GitHub" {
  only_checks 112-review-app.sh
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "PASS review app: off, since no bin/lib/review-app names the reviewer App: the team's own project merges nothing, since its gates need the App's check"
  assert_equal "$(stub_calls gh)" ""
}

@test "the review app line passes with the App's key in place and dev's protection pinning agent-review to it for everyone" {
  only_checks 112-review-app.sh
  review_app_machine
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "PASS review app: the reviewer App team-reviewer (123456) is on: its key ~/.config/agent-team/review-app.pem is in place with mode 600, and dev's protection and rulesets on Chan-Software-Services/agent-team require agent-review from it, enforced for everyone"
  assert_equal "$(stub_calls gh | jq -c .)" '["api","repos/Chan-Software-Services/agent-team/branches/dev"]'$'\n''["api","repos/Chan-Software-Services/agent-team/rules/branches/dev","--paginate"]'
  # A registry still naming the repo's old owner reads its rules where the repo is now, never
  # through GitHub's redirect of the old name.
  sed -i 's#^repo = "Chan-Software-Services/agent-team"#repo = "chanjdaniel/agent-team"#' "$TEAM_HOME/projects.toml"
  : >"$STUB_CALLS/gh.log"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "PASS review app: the reviewer App team-reviewer (123456) is on: its key ~/.config/agent-team/review-app.pem is in place with mode 600, and dev's protection and rulesets on Chan-Software-Services/agent-team require agent-review from it, enforced for everyone"
  assert_equal "$(stub_calls gh | jq -c .)" '["api","repos/Chan-Software-Services/agent-team/branches/dev"]'$'\n''["api","repos/Chan-Software-Services/agent-team/rules/branches/dev","--paginate"]'
}

@test "the review app line reads agent-review's pin in a ruleset of dev, and fails on a bypass actor of it or the pin missing from it" {
  only_checks 112-review-app.sh
  review_app_machine
  ruleset_pin 123456
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "PASS review app: the reviewer App team-reviewer (123456) is on: its key ~/.config/agent-team/review-app.pem is in place with mode 600, and dev's protection and rulesets on Chan-Software-Services/agent-team require agent-review from it, enforced for everyone"
  assert_equal "$(stub_calls gh | jq -c 'select(.[1] | test("/rulesets/"))')" '["api","repos/Chan-Software-Services/agent-team/rulesets/7"]'
  ruleset_pin 123456 RepositoryRole
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's ruleset dev (7) on Chan-Software-Services/agent-team lets RepositoryRole 1 (always) merge past its required checks; fix: Daniel removes the bypass actors of ruleset dev (7) on Chan-Software-Services/agent-team"
  ruleset_pin none
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's protection and rulesets on Chan-Software-Services/agent-team do not require agent-review from the reviewer App 123456, so GitHub does not hold its check; fix: Daniel takes step 6 of sops/merging.md, agent-review pinned to App 123456 in dev's required checks"
  # Classic protection beside the ruleset pins it as well, and its admins rule still holds.
  ruleset_pin 123456
  protected_by 123456 non_admins
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's protection on Chan-Software-Services/agent-team enforces its required checks for non_admins, not everyone, so an administrator could merge past them; fix: Daniel turns on enforce_admins in dev's protection on Chan-Software-Services/agent-team"
  ruleset_pin none
  protected_by 123456 everyone
  run_bin -0 team-doctor
  rm "$STUB_FIXTURES/ruleset-7.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's rules on Chan-Software-Services/agent-team cannot be read from GitHub: gh api repos/Chan-Software-Services/agent-team/rulesets/7: cat: $STUB_FIXTURES/ruleset-7.json: No such file or directory; fix: the github login line's fix, then run team-doctor again"
}

@test "the review app line fails on a malformed bin/lib/review-app, naming it" {
  only_checks 112-review-app.sh
  review_app_machine
  printf 'slug=team-reviewer\nid=123456\n' >"$CODE_CHECKOUT/bin/lib/review-app"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: $CODE_CHECKOUT/bin/lib/review-app is not one id=<n> line and one slug=<s> line; fix: give bin/lib/review-app its two lines through a PR to dev"
}

@test "the review app line fails on the App's key missing, not a file or off mode 600, before reading GitHub" {
  only_checks 112-review-app.sh
  review_app_machine
  local key=$HOME/.config/agent-team/review-app.pem on="the reviewer App team-reviewer (123456) is on, but its key ~/.config/agent-team/review-app.pem"
  chmod 644 "$key"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: $on is mode 644, not 600; fix: Daniel runs chmod 600 ~/.config/agent-team/review-app.pem"
  rm "$key"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: $on is missing; fix: Daniel runs team-secrets restore in their own terminal"
  mkdir "$key"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: $on is not a file; fix: move aside what is at ~/.config/agent-team/review-app.pem, then Daniel runs team-secrets restore in their own terminal"
  assert_equal "$(stub_calls gh)" ""
}

@test "the review app line fails unless dev's protection pins agent-review to the committed id, enforced for everyone" {
  only_checks 112-review-app.sh
  review_app_machine
  local pin_fix="fix: Daniel takes step 6 of sops/merging.md, agent-review pinned to App 123456 in dev's required checks"
  protected_by none everyone
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's protection and rulesets on Chan-Software-Services/agent-team do not require agent-review from the reviewer App 123456, so GitHub does not hold its check; $pin_fix"
  protected_by 15368 everyone
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's protection and rulesets on Chan-Software-Services/agent-team do not require agent-review from the reviewer App 123456, so GitHub does not hold its check; $pin_fix"
  # A commit status's context alone, with no check pinned to an App, holds nothing.
  jq '.protection.required_status_checks.checks |= map(select(.context != "agent-review"))' "$STUB_FIXTURES/branch.json" >"$BATS_TEST_TMPDIR/branch.json"
  mv "$BATS_TEST_TMPDIR/branch.json" "$STUB_FIXTURES/branch.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's protection and rulesets on Chan-Software-Services/agent-team do not require agent-review from the reviewer App 123456, so GitHub does not hold its check; $pin_fix"
  protected_by 123456 non_admins
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's protection on Chan-Software-Services/agent-team enforces its required checks for non_admins, not everyone, so an administrator could merge past them; fix: Daniel turns on enforce_admins in dev's protection on Chan-Software-Services/agent-team"
  echo '{"name": "dev", "protected": false}' >"$STUB_FIXTURES/branch.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's protection and rulesets on Chan-Software-Services/agent-team do not require agent-review from the reviewer App 123456, so GitHub does not hold its check; $pin_fix"
}

@test "the review app line fails when GitHub cannot be read or no registered project is the team's own" {
  only_checks 112-review-app.sh
  review_app_machine
  echo "HTTP 404: Branch not found (https://api.github.com/repos/Chan-Software-Services/agent-team/branches/dev)" >"$STUB_FIXTURES/branch.err"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's rules on Chan-Software-Services/agent-team cannot be read from GitHub: gh api repos/Chan-Software-Services/agent-team/branches/dev: HTTP 404: Branch not found (https://api.github.com/repos/Chan-Software-Services/agent-team/branches/dev); fix: the github login line's fix, then run team-doctor again"
  # The registry without agent-team: conventioner and site, neither the team's own.
  sed -i '/^\[agent-team/,$d' "$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: the reviewer App team-reviewer (123456) is on, but no registered project is the team's own, so no base's rules are read; fix: register agent-team in projects.toml (team project --help=full)"
}

@test "the review app line reads each listed project's base after the team's own, and fails on its pin missing with step 3 of the listed projects' steps" {
  only_checks 112-review-app.sh
  review_app_machine
  review_app_lists Chan-Software-Services/Conventioner
  local key="its key ~/.config/agent-team/review-app.pem is in place with mode 600"
  listed_pin 123456
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "PASS review app: the reviewer App team-reviewer (123456) is on: $key, and dev's protection and rulesets on Chan-Software-Services/agent-team, main's protection and rulesets on Chan-Software-Services/Conventioner require agent-review from it, enforced for everyone"
  assert_equal "$(stub_calls gh | jq -r '.[1]')" "repos/Chan-Software-Services/agent-team/branches/dev
repos/Chan-Software-Services/agent-team/rules/branches/dev
repos/Chan-Software-Services/Conventioner/branches/main
repos/Chan-Software-Services/Conventioner/rules/branches/main
repos/Chan-Software-Services/Conventioner/rulesets/27548362"
  listed_pin none
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: main's protection and rulesets on Chan-Software-Services/Conventioner do not require agent-review from the reviewer App 123456, so GitHub does not hold its check; fix: Daniel pins agent-review to App 123456 in main's required checks on Chan-Software-Services/Conventioner, step 3 of sops/merging.md's \"Other projects behind the reviewer App\""
  listed_pin 999
  run_bin -1 team-doctor
  assert_contains "$(line_of 'review app')" "FAIL review app: main's protection and rulesets on Chan-Software-Services/Conventioner do not require agent-review from the reviewer App 123456"
  # Its bypass actor has the team's own fix.
  listed_pin 123456 Integration
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: main's ruleset main (27548362) on Chan-Software-Services/Conventioner lets Integration 1 (always) merge past its required checks; fix: Daniel removes the bypass actors of ruleset main (27548362) on Chan-Software-Services/Conventioner"
  # The team's own base is read first, and keeps step 6.
  protected_by none everyone
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "FAIL review app: dev's protection and rulesets on Chan-Software-Services/agent-team do not require agent-review from the reviewer App 123456, so GitHub does not hold its check; fix: Daniel takes step 6 of sops/merging.md, agent-review pinned to App 123456 in dev's required checks"
  # With nothing listed, or the App off, Conventioner's base is not read.
  protected_by 123456 everyone
  review_app_lists
  : >"$STUB_CALLS/gh.log"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "PASS review app: the reviewer App team-reviewer (123456) is on: $key, and dev's protection and rulesets on Chan-Software-Services/agent-team require agent-review from it, enforced for everyone"
  assert_equal "$(stub_calls gh | jq -r '.[1]' | grep -c Conventioner || true)" 0
}

@test "the review app line fails on a malformed bin/lib/review-app-repos naming it, before reading the registry, and reads no list while the App is off" {
  only_checks 112-review-app.sh
  review_app_machine
  local list=$CODE_CHECKOUT/bin/lib/review-app-repos
  local fail="FAIL review app: $list is not one <owner>/<name> line per repository; fix: give bin/lib/review-app-repos one <owner>/<name> line per repository through a PR to dev"
  review_app_lists Chan-Software-Services/Conventioner https://github.com/owner/site
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "$fail"
  assert_equal "$(stub_calls gh)" ""
  rm "$list"
  mkdir "$list"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "$fail"
  # Before the registry: a registry that cannot be read is not what the line names.
  echo 'nonsense = [' >>"$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'review app')" "$fail"
  review_app_off
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "PASS review app: off, since no bin/lib/review-app names the reviewer App: the team's own project merges nothing, since its gates need the App's check"
}

@test "the review app line warns, once every base passes, on each listed repository no registered project has" {
  only_checks 112-review-app.sh
  review_app_machine
  listed_pin 123456
  local pass="the reviewer App team-reviewer (123456) is on: its key ~/.config/agent-team/review-app.pem is in place with mode 600, and dev's protection and rulesets on Chan-Software-Services/agent-team, main's protection and rulesets on Chan-Software-Services/Conventioner require agent-review from it, enforced for everyone"
  review_app_lists Chan-Software-Services/Conventioner owner/typo
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "WARN review app: $pass; bin/lib/review-app-repos lists owner/typo, which no registered project has, so its agent-review is not held; fix: register it in projects.toml or remove it from bin/lib/review-app-repos through a PR to dev"
  review_app_lists owner/typo Chan-Software-Services/Conventioner other/missing
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "WARN review app: $pass; bin/lib/review-app-repos lists owner/typo, other/missing, which no registered project has, so their agent-review is not held; fix: register them in projects.toml or remove them from bin/lib/review-app-repos through a PR to dev"
  # A failing base is named first.
  listed_pin none
  run_bin -1 team-doctor
  assert_contains "$(line_of 'review app')" "FAIL review app: main's protection and rulesets on Chan-Software-Services/Conventioner do not require"
  # Matched as the bar matches: in any case, and at the end of the repository's moves, so the team's
  # own listed under its old owner is registered.
  listed_pin 123456
  review_app_lists chan-software-services/conventioner chanjdaniel/agent-team
  run_bin -0 team-doctor
  assert_equal "$(line_of 'review app')" "PASS review app: $pass"
}

@test "the config line warns on each difference but the plugins, with team-config's commands" {
  only_checks 120-config.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of config)" "PASS config: this machine's Claude config is the team home's"
  # A skill the code ships, left in machine/claude/: only its removal there clears the line.
  mkdir -p "$CODE_CHECKOUT/claude/skills/consult" "$TEAM_HOME/machine/claude/skills/consult"
  echo "The code's." >"$CODE_CHECKOUT/claude/skills/consult/SKILL.md"
  cp -R "$CODE_CHECKOUT/claude/skills/consult" "$HOME/.claude/skills/"
  echo "An older copy." >"$TEAM_HOME/machine/claude/skills/consult/SKILL.md"
  run_bin -0 team-doctor
  assert_equal "$(line_of config)" "WARN config: skill consult is the code's: remove it from machine/claude/; fix: remove machine/claude/skills/consult/"
  mv "$TEAM_HOME/machine/claude/skills/consult" "$BATS_TEST_TMPDIR/consult"
  echo '{"model": "sonnet"}' >"$HOME/.claude/settings.json"
  rm -r "${HOME:?}/.claude/skills/tdd"
  echo '[{"id": "discord@claude-plugins-official", "scope": "user", "enabled": false}]' >"$STUB_FIXTURES/plugins.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of config)" "WARN config: settings.json differs, skill tdd missing; fix: team-config diff --full, then team-config apply (take the team home's) or team-config capture (keep this machine's)"
  mv "$BATS_TEST_TMPDIR/consult" "$TEAM_HOME/machine/claude/skills/consult"
  run_bin -1 team-doctor
  assert_equal "$(line_of config)" "WARN config: settings.json differs, skill consult is the code's: remove it from machine/claude/, skill tdd missing; fix: remove machine/claude/skills/consult/; team-config diff --full, then team-config apply (take the team home's) or team-config capture (keep this machine's)"
  # Without the team home's config, the line says what team-config said.
  rm -r "${TEAM_HOME:?}/machine/claude"
  run_bin -1 team-doctor
  assert_equal "$(line_of config)" "WARN config: no machine/claude/ in $TEAM_HOME; run team-config capture on the machine whose config the team shares; fix: fix what team-config names, then run team-doctor again"
  assert_contains "$(line_of plugins)" "FAIL plugins: unknown, since team-config diff did not answer: no machine/claude/"
}

@test "the config line's fix for an agent that models.toml gives no model names that file, ahead of team-config's commands for any other difference" {
  only_checks 120-config.sh
  tools_at arch
  local name commands
  commands="team-config diff --full, then team-config apply (take the team home's) or team-config capture (keep this machine's)"
  mkdir -p "$CODE_CHECKOUT/claude/agents"
  for name in assistant consultant; do
    printf '%s\n' '---' "name: $name" 'model: @MODEL@' '---' 'Answer.' >"$CODE_CHECKOUT/claude/agents/$name.md"
  done
  # Neither apply nor capture gives an agent its model, so they are no fix of these items.
  echo '"default" = { effort = "high" }' >"$TEAM_HOME/models.toml"
  run_bin -0 team-doctor
  assert_equal "$(line_of config)" "WARN config: agent assistant no model, agent consultant no model; fix: give assistant and consultant each its model in $TEAM_HOME/models.toml, as sops/models.md says"
  rm "$CODE_CHECKOUT/claude/agents/assistant.md"
  run_bin -0 team-doctor
  assert_equal "$(line_of config)" "WARN config: agent consultant no model; fix: give consultant its model in $TEAM_HOME/models.toml, as sops/models.md says"
  echo '{"model": "sonnet"}' >"$HOME/.claude/settings.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of config)" "WARN config: settings.json differs, agent consultant no model; fix: give consultant its model in $TEAM_HOME/models.toml, as sops/models.md says; $commands"
  # A models.toml that cannot be read gives no agent a model either.
  echo 'default = [' >"$TEAM_HOME/models.toml"
  run_bin -0 team-doctor
  assert_equal "$(line_of config)" "WARN config: settings.json differs, agent consultant models.toml unreadable; fix: make $TEAM_HOME/models.toml readable, as sops/models.md says; $commands"
}

@test "the plugins line fails on each marketplace or plugin of plugins.txt missing here, with the commands that add them, and never on a built-in one" {
  only_checks 120-config.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of plugins)" "PASS plugins: every marketplace and plugin of plugins.txt is installed"
  # A built-in plugin comes and goes with a flag of Claude Code's: one still listed, its flag off,
  # is a config difference naming its removal, never a missing plugin.
  cp "$TEAM_HOME/machine/claude/plugins.txt" "$BATS_TEST_TMPDIR/plugins.txt"
  echo 'plugin cc-plugin-easel@builtin' >>"$TEAM_HOME/machine/claude/plugins.txt"
  run_bin -0 team-doctor
  assert_equal "$(line_of plugins)" "PASS plugins: every marketplace and plugin of plugins.txt is installed"
  assert_equal "$(line_of config)" "WARN config: plugin cc-plugin-easel@builtin is built in: remove it from plugins.txt; fix: remove the line plugin cc-plugin-easel@builtin from machine/claude/plugins.txt"
  run ! grep -F "claude plugin install" <<<"$output"
  # Its flag on it is the same, and one shown that plugins.txt does not list is no difference.
  cp "$STUB_FIXTURES/plugins.json" "$BATS_TEST_TMPDIR/plugins.json"
  jq '. + [{id: "cc-plugin-easel@builtin", scope: "user"}, {id: "cc-plugin-verbs@builtin", scope: "user"}]' \
    "$BATS_TEST_TMPDIR/plugins.json" >"$STUB_FIXTURES/plugins.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of plugins)" "PASS plugins: every marketplace and plugin of plugins.txt is installed"
  assert_equal "$(line_of config)" "WARN config: plugin cc-plugin-easel@builtin is built in: remove it from plugins.txt; fix: remove the line plugin cc-plugin-easel@builtin from machine/claude/plugins.txt"
  run ! grep -F "claude plugin install" <<<"$output"
  cp "$BATS_TEST_TMPDIR/plugins.json" "$STUB_FIXTURES/plugins.json"
  cp "$HOME/.claude/settings.json" "$BATS_TEST_TMPDIR/settings.json"
  echo '{"model": "sonnet"}' >"$HOME/.claude/settings.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of config)" "WARN config: settings.json differs, plugin cc-plugin-easel@builtin is built in: remove it from plugins.txt; fix: remove the line plugin cc-plugin-easel@builtin from machine/claude/plugins.txt; team-config diff --full, then team-config apply (take the team home's) or team-config capture (keep this machine's)"
  cp "$BATS_TEST_TMPDIR/settings.json" "$HOME/.claude/settings.json"
  echo 'plugin cc-plugin-verbs@builtin' >>"$TEAM_HOME/machine/claude/plugins.txt"
  run_bin -0 team-doctor
  assert_contains "$(line_of config)" "; fix: remove the lines plugin cc-plugin-easel@builtin, plugin cc-plugin-verbs@builtin from machine/claude/plugins.txt"
  cp "$BATS_TEST_TMPDIR/plugins.txt" "$TEAM_HOME/machine/claude/plugins.txt"
  echo '[]' >"$STUB_FIXTURES/marketplaces.json"
  echo '[{"id": "discord@claude-plugins-official", "scope": "user", "enabled": false},
    {"id": "ponder@claude-plugins-official", "scope": "user", "enabled": true}]' >"$STUB_FIXTURES/plugins.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of plugins)" "FAIL plugins: missing marketplace anthropics/claude-plugins-official, plugin mongodb-atlas@claude-plugins-official; fix: claude plugin marketplace add anthropics/claude-plugins-official; claude plugin install mongodb-atlas@claude-plugins-official --scope user"
  # A plugin installed here only is a config difference, not a failure.
  assert_equal "$(line_of config)" "WARN config: plugin ponder@claude-plugins-official not in plugins.txt; fix: team-config diff --full, then team-config apply (take the team home's) or team-config capture (keep this machine's)"
  echo 'not json' >"$STUB_FIXTURES/plugins.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of plugins)" "FAIL plugins: \`claude plugin list\` did not answer; fix: install Claude Code and sign in (the tool claude and claude login lines)"
}

@test "the memory line warns on each project whose auto memory is not in the team home, with team-config apply" {
  only_checks 120-config.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of memory)" "PASS memory: every project here keeps its auto memory in the team home"
  local conv=$HOME/projects/conv key
  register conv owner/conv direct-pr git
  key=${conv//[^A-Za-z0-9]/-}
  mkdir -p "$HOME/.claude/projects/$key/memory"
  echo "Deploys go through CI." >"$HOME/.claude/projects/$key/memory/deploys.md"
  run_bin -0 team-doctor
  assert_equal "$(line_of memory)" "WARN memory: memory conv setting missing, memory conv settings.local.json not ignored by git, memory conv notes left in ~/.claude/projects/$key/memory/; fix: team-config apply"
  # The config line is about the Claude config alone.
  assert_equal "$(line_of config)" "PASS config: this machine's Claude config is the team home's"
  "$REPO_ROOT/bin/team-config" apply >/dev/null
  run_bin -0 team-doctor
  assert_equal "$(line_of memory)" "PASS memory: every project here keeps its auto memory in the team home"
  # team-config not answering leaves the line unknown.
  echo 'junk = [' >>"$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  assert_contains "$(line_of memory)" "WARN memory: unknown, since team-config diff did not answer: "
}

@test "the discord line fails while user settings turn the Discord plugin on, and asks claude from /" {
  # With the plugins line, whose FAIL is the third run's exit 1.
  only_checks 120-config.sh 130-discord.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of discord)" "PASS discord: the Discord plugin is off in user settings"
  echo '[{"id": "discord@claude-plugins-official", "scope": "user", "enabled": true},
    {"id": "mongodb-atlas@claude-plugins-official", "scope": "user", "enabled": true}]' >"$STUB_FIXTURES/plugins.json"
  echo 'echo "$PWD" >>"$STUB_CALLS/claude.pwd"' >>"$STUB_FIXTURES/claude.sh"
  run_bin -1 team-doctor
  assert_equal "$(line_of discord)" "FAIL discord: the Discord plugin is on in user settings, so every session logs in to Discord; fix: claude plugin disable discord@claude-plugins-official --scope user"
  grep -qx / "$STUB_CALLS/claude.pwd"
  echo '[{"id": "mongodb-atlas@claude-plugins-official", "scope": "user", "enabled": true}]' >"$STUB_FIXTURES/plugins.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of discord)" "PASS discord: the Discord plugin is not installed, so it is off (the plugins line says whether it should be)"
  echo 'not json' >"$STUB_FIXTURES/plugins.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of discord)" "FAIL discord: \`claude plugin list\` printed no plugin list (exit 0); fix: install Claude Code and sign in (the tool claude and claude login lines)"
}

@test "the own settings line warns while this machine has no autoMode.environment of its own" {
  only_checks 140-own-settings.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of 'own settings')" "PASS own settings: autoMode.environment set for this machine"
  echo '{"model": "opus"}' >"$HOME/.claude/settings.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'own settings')" "WARN own settings: autoMode.environment not set here, so auto mode's classifier knows nothing of this machine; fix: write this machine's own in ~/.claude/settings.json (\`claude auto-mode defaults\` shows the form); team-config keeps it"
  echo 'not json' >"$HOME/.claude/settings.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'own settings')" "WARN own settings: $HOME/.claude/settings.json is not JSON; fix: fix what team-config names, then run team-doctor again"
}

@test "--json prints one array of {check, verdict, reason, fix}, the same verdicts as the lines" {
  tools_at arch
  answer "jq --version" "jq-1.6"
  run_bin -1 team-doctor
  local text=$output
  run_bin -1 --separate-stderr team-doctor --json
  jq -e 'type == "array" and all(.[]; keys == ["check", "fix", "reason", "verdict"] and (.verdict | IN("PASS", "WARN", "FAIL")))' <<<"$output"
  assert_equal "$(jq -r '.[] | "\(.verdict) \(.check)"' <<<"$output")" "$(sed -E 's/^(....) ([^:]+): .*/\1 \2/' <<<"$text")"
  jq -e '.[] | select(.check == "tool jq") == {check: "tool jq", verdict: "FAIL", reason: "1.6, below the minimum 1.8.1", fix: "sudo pacman -S --needed jq"}' <<<"$output"
  jq -e '.[] | select(.check == "machine") == {check: "machine", verdict: "PASS", reason: "home-pc", fix: ""}' <<<"$output"
}

@test "no line carries a secret, and the doctor reads no credential file, ~/.claude.json or ~/.claude/channels/ but access.json" {
  tools_at arch
  echo '{"claudeAiOauth": {"accessToken": "sk-ant-oat-fake-secret"}}' >"$HOME/.claude/.credentials.json"
  echo '{"oauthAccount": {"emailAddress": "daniel@example.invalid"}}' >"$HOME/.claude.json"
  mkdir -p "$HOME/.config/gh"
  echo 'github.com: {oauth_token: gho_fakefakefakefake}' >"$HOME/.config/gh/hosts.yml"
  run_bin -0 team-doctor
  local text=$output
  run_bin -0 team-doctor --json
  local secret
  for secret in sk-ant-oat-fake-secret daniel@example.invalid org-secret-0000 gho_fakefakefakefake "$FAKE_DISCORD_TOKEN" dummy-secret-value "$DANIEL_ID"; do
    [[ $text$output != *"$secret"* ]] || { echo "the doctor printed $secret" >&2; return 1; }
  done
  # The code, its comments aside, names none of them, but the Discord plugin's access.json, whose
  # ids the discord access line never prints, and its tools' names, a call the guard hooks line
  # hands assistant-discord-guard.
  local lib=$REPO_ROOT/bin/lib interview assistant reader
  interview=$lib/doctor.d/167-interview-channel.sh assistant=$lib/doctor.d/168-assistant-channel.sh
  reader=$lib/channel-access.sh
  run -1 grep -nE 'credentials|\.claude\.json|channels|hosts\.yml|discord_|[Kk]eychain|security find' \
    <(for file in "$REPO_ROOT/bin/team-doctor" "$lib"/doctor.d/*.sh; do
      [[ $file == "$interview" || $file == "$assistant" ]] || grep -hv '^[[:space:]]*#' "$file"; done |
      sed 's|~/\.claude/channels/discord/access\.json||g; s|\$HOME/\.claude/channels/discord/access\.json||g; s|mcp__plugin_discord_discord__[a-z_]*||g')
  # The two channel lines alone use the bot token, only through their shared reader's Discord
  # calls, which asks whether there is one and reads Discord with it; neither calls Discord itself.
  run -1 grep -nE 'credentials|\.claude\.json|hosts\.yml|[Kk]eychain|security find|DISCORD_BOT_TOKEN=|\.env"' \
    "$interview" "$assistant" "$reader"
  local file
  for file in "$interview" "$assistant"; do
    assert_equal "$(grep -v '^[[:space:]]*#' "$file" | grep -oE 'discord_[a-z_]+' | sort -u | paste -sd ' ')" ""
    grep -q '^  channel_report ' "$file"
  done
  assert_equal "$(grep -v '^[[:space:]]*#' "$reader" | grep -oE 'discord_[a-z_]+' | sort -u | paste -sd ' ')" "discord_api discord_token"
}

@test "each file of bin/lib/doctor.d/ is a check, run in the order of its name, with its lines of --help" {
  tools_at arch
  # The sandbox's doctor.d/ is a directory of its own, its files links: add files, never edit one.
  local checks_dir=$CODE_CHECKOUT/bin/lib/doctor.d
  printf '%s\n' '# early         A check dropped in between the first two.' '# shellcheck shell=bash' '' \
    'report early PASS "after os"' >"$checks_dir/015-early.sh"
  printf '%s\n' '# late          A check dropped in after the last,' '#               on two lines.' '# shellcheck shell=bash' '' \
    'report late WARN "after disk" "nothing"' >"$checks_dir/999-late.sh"
  # A directive of shellcheck's can run to a second line, then a line of what the check reads: none
  # of them is a line of --help.
  printf '%s\n' '# wide          A check with a directive of shellcheck'"'"'s that runs on.' \
    '# shellcheck disable=SC2154 # a reason that runs' '# on to a second line' '#' \
    '# reads state from: 010-os.sh' '' 'report wide PASS "after early"' >"$checks_dir/016-wide.sh"
  run_bin -0 team-doctor
  assert_equal "$(checks | head -n 3)" $'os\nearly\nwide'
  assert_equal "$(checks | tail -n 2)" $'disk\nlate'
  assert_equal "$(line_of late)" "WARN late: after disk; fix: nothing"
  local order
  order=$(checks)
  run_bin -0 --separate-stderr team-doctor --json
  assert_equal "$(jq -r '.[].check' <<<"$output")" "$order"
  run_bin -0 team-doctor --help
  assert_equal "$(grep -A 2 '^  os  ' <<<"$output" | tail -n 1)" "  early         A check dropped in between the first two."
  assert_equal "$(tail -n 2 <<<"$output")" $'  late          A check dropped in after the last,\n                on two lines.'
  assert_equal "$(grep '^  wide  ' <<<"$output")" "  wide          A check with a directive of shellcheck's that runs on."
  assert_equal "$(grep -c 'a reason that runs\|on to a second line\|reads state from' <<<"$output" || true)" 0
}

@test "TEAM_DOCTOR_CHECKS runs the checks it names and those they read state from, each line as in a whole run, and refuses a name that is no check" {
  tools_at arch
  run_bin -0 team-doctor
  # Ages move on between one run and the next, so the lines are compared without them.
  local ageless='s/[0-9]+ (minutes|min) ago/N \1 ago/g'
  local whole check read reads own declared
  whole=$(sed -E "$ageless" <<<"$output")
  local -A alone=()
  # Each check alone prints lines of the whole run, in its order: its own (none for the Homebrew and
  # power checks on Arch, nor the salvage check with nothing to salvage, nor the Rust and teamd
  # checks in a code checkout without rust-toolchain.toml, nor the walk view check on a host with a
  # screen) and those it reads state from. A check that prints nothing without its state (the docker
  # check with no os, say) shows a lost reads line by printing no line of its own, so each other
  # check must print one beyond those its declared checks print alone.
  for check in "$CODE_CHECKOUT"/bin/lib/doctor.d/*.sh; do
    TEAM_DOCTOR_CHECKS=${check##*/} run_bin -0 team-doctor
    output=$(sed -E "$ageless" <<<"$output")
    assert_equal "$(grep -xFf <(printf '%s\n' "$output") <<<"$whole")" "$output"
    alone[${check##*/}]=$output
    reads=''
    read -ra declared <<<"$(sed -n '/^#/!q; s/^# reads state from: //p' "$check")"
    for read in "${declared[@]}"; do
      reads+=${alone[$read]}$'\n'
    done
    own=$(printf '%s' "$output" | grep -cvxFf <(printf '%s' "$reads") || true)
    [[ ${check##*/} == @(020-homebrew|035-rust|036-teamd|192-walk-view|230-salvage|248-power).sh ]] || ((own > 0)) || {
      echo "${check##*/} alone prints no line of its own: $output" >&2
      return 1
    }
  done
  # The heartbeat line reads the lease line's holding, which reads the machine line's name: on the
  # holder it passes only with both, run once each in name order, however named.
  TEAM_DOCTOR_CHECKS='240-heartbeat.sh 070-machine.sh 240-heartbeat.sh' run_bin -0 team-doctor
  assert_equal "$(checks)" $'machine\nlease\nheartbeat'
  assert_equal "$(line_of heartbeat)" "$(grep '^PASS heartbeat: ' <<<"$whole")"
  # So does a check dropped in, by the line that declares it; a declared check that is no file is
  # refused as a named one is.
  local checks_dir=$CODE_CHECKOUT/bin/lib/doctor.d
  printf '%s\n' '# early         Leaves its state.' '# shellcheck shell=bash' '' 'early_state=left' \
    'report early PASS "left"' >"$checks_dir/015-early.sh"
  printf '%s\n' '# reader        Reads it.' '# shellcheck shell=bash' '# reads state from: 015-early.sh' '' \
    'report reader PASS "${early_state:-none}"' >"$checks_dir/016-reader.sh"
  printf '%s\n' '# typo          Reads a check that is not there.' '# reads state from: 011-none.sh' '' \
    'report typo PASS "never"' >"$checks_dir/017-typo.sh"
  TEAM_DOCTOR_CHECKS=016-reader.sh run_bin -0 team-doctor
  assert_equal "$output" $'PASS early: left\nPASS reader: left'
  run_bin -0 team-doctor --help
  assert_equal "$(grep -A 1 '^  reader  ' <<<"$output" | tail -n 1)" "  typo          Reads a check that is not there."
  local name
  for name in 999-none.sh 070-machine ../team.sh 017-typo.sh; do
    TEAM_DOCTOR_CHECKS="070-machine.sh $name" run_bin -2 --separate-stderr team-doctor
    assert_equal "$output" ""
    assert_equal "$stderr" "team-doctor: TEAM_DOCTOR_CHECKS names ${name/017-typo.sh/011-none.sh}, no check file of bin/lib/doctor.d/"
  done
}

@test "team-doctor refuses arguments other than --json" {
  run_bin -2 --separate-stderr team-doctor --yes
  assert_equal "$stderr" "team-doctor: usage: team-doctor [--json]"
}
