#!/usr/bin/env bats
# fetch_locked in bin/lib/team.sh: git fetches into one repository, or a linked worktree of it,
# run one at a time, so two of them never meet on a ref's lock ("cannot lock ref"); the lock
# waits TEAM_FETCH_LOCK_WAIT seconds and past that nothing runs; a process the command leaves
# behind does not hold the lock; with no repository the command runs as it is.

load helpers/common

setup() {
  sandbox
  repo=$BATS_TEST_TMPDIR/repo
  git init -q -b dev "$repo"
  git -C "${repo:?}" commit -q --allow-empty -m "chore: start"
}

# <body>: a script that sources the library and runs the body, with $repo and $out set.
run_script() {
  out=$BATS_TEST_TMPDIR/out
  mkdir -p "$out"
  {
    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' "repo=$repo out=$out" "source $REPO_ROOT/bin/lib/team.sh"
    cat
  } >"$BATS_TEST_TMPDIR/s.sh"
  chmod +x "$BATS_TEST_TMPDIR/s.sh"
  run "$BATS_TEST_TMPDIR/s.sh"
  [[ $status == "${1#-}" ]] || {
    echo "$output" >&2
    false
  }
}

@test "two fetches into one repository at once run one after the other" {
  run_script -0 <<'EOF'
slow() { echo "$1 start" >>"$out/log"; sleep 1; echo "$1 end" >>"$out/log"; }
fetch_locked "$repo" slow a &
fetch_locked "$repo" slow b &
wait
EOF
  # Each one's start follows the other's end, whichever got in first.
  [[ $(awk '{printf "%s ", $2}' "$out/log") == "start end start end " ]] || {
    cat "$out/log" >&2
    false
  }
}

@test "a linked worktree shares its repository's lock" {
  git -C "${repo:?}" worktree add -q -b other "$BATS_TEST_TMPDIR/wt"
  run_script -0 <<'EOF'
slow() { echo "$1 start" >>"$out/log"; sleep 1; echo "$1 end" >>"$out/log"; }
fetch_locked "$repo" slow a &
fetch_locked "$BATS_TEST_TMPDIR/wt" slow b &
wait
EOF
  [[ $(awk '{printf "%s ", $2}' "$out/log") == "start end start end " ]] || {
    cat "$out/log" >&2
    false
  }
}

# Script lines (HOLD): a background fetch_locked that holds the lock for 3 seconds once it has it,
# and the script goes on only when it does (the marker $out/held is written inside the lock), so a
# slow runner never lets the next call take the lock first.
HOLD='hold() { : >"$out/held"; sleep "$1"; }
fetch_locked "$repo" hold 3 &
for _ in $(seq 100); do [[ -e $out/held ]] && break; sleep 0.1; done
[[ -e $out/held ]]'

@test "past the wait it runs nothing, says who it waited for and returns 1" {
  run_script -0 <<EOF
export TEAM_FETCH_LOCK_WAIT=1
$HOLD
rc=0
fetch_locked "\$repo" touch "\$out/ran" 2>"\$out/err" || rc=\$?
echo "\$rc" >"\$out/rc"
wait
EOF
  assert_equal "$(cat "$out/rc")" 1
  [[ ! -e $out/ran ]]
  assert_contains "$(cat "$out/err")" "waiting up to 1 seconds for $repo/.git/agent-team-fetch.lock, held by another fetch into $repo"
  assert_contains "$(cat "$out/err")" "another fetch into $repo held $repo/.git/agent-team-fetch.lock past a wait of 1 seconds"
}

@test "a run that finds the lock held says so once on stderr, and with --stderr the notice stays out of the file" {
  run_script -0 <<EOF
export TEAM_FETCH_LOCK_WAIT=10
hold() { : >"\$out/held"; sleep 2; }
fetch_locked "\$repo" hold &
for _ in \$(seq 100); do [[ -e \$out/held ]] && break; sleep 0.1; done
[[ -e \$out/held ]]
fetch_locked --stderr "\$out/git-err" "\$repo" bash -c 'echo boom >&2' 2>"\$out/err"
EOF
  assert_equal "$(grep -c '^waiting up to 10 seconds for ' "$out/err")" 1
  assert_equal "$(wc -l <"$out/err")" 1
  assert_equal "$(cat "$out/git-err")" "boom"
}

@test "with --stderr, past the wait the file holds the reason as a fatal line and nothing else" {
  run_script -0 <<EOF
export TEAM_FETCH_LOCK_WAIT=1
$HOLD
echo 'error: stale' >"\$out/git-err"
rc=0
fetch_locked --stderr "\$out/git-err" "\$repo" touch "\$out/ran" 2>"\$out/err" || rc=\$?
echo "\$rc" >"\$out/rc"
wait
EOF
  assert_equal "$(cat "$out/rc")" 1
  [[ ! -e $out/ran ]]
  assert_equal "$(cat "$out/git-err")" "fatal: another fetch into $repo held $repo/.git/agent-team-fetch.lock past a wait of 1 seconds"
  assert_contains "$(cat "$out/err")" "waiting up to 1 seconds"
  [[ $(cat "$out/err") != *"held $repo/.git/agent-team-fetch.lock past"* ]]
}

@test "fast_forward past the wait returns 75 naming the lock, whatever an earlier call left in NET_ERR" {
  run_script -0 <<EOF
export TEAM_FETCH_LOCK_WAIT=1
NET_ERR=\$out/net-err
echo "fatal: couldn't find remote ref dev" >"\$NET_ERR"
$HOLD
rc=0
fast_forward "\$repo" dev 2>/dev/null || rc=\$?
echo "\$rc" >"\$out/rc"
echo "\$FF_REASON" >"\$out/reason"
wait
EOF
  assert_equal "$(cat "$out/rc")" 75
  assert_equal "$(cat "$out/reason")" "cannot fetch dev: another fetch into $repo held $repo/.git/agent-team-fetch.lock past a wait of 1 seconds"
}

@test "a fetch of a ref from a linked worktree and one from the repository, both holding it for a while, both get it" {
  origin=$BATS_TEST_TMPDIR/origin.git
  git init -q --bare -b dev "$origin"
  git -C "${repo:?}" remote add origin "$origin"
  git -C "${repo:?}" push -q origin dev
  git -C "${repo:?}" fetch -q origin
  git -C "${repo:?}" worktree add -q -b other "$BATS_TEST_TMPDIR/wt"
  git clone -q "$origin" "$BATS_TEST_TMPDIR/clone"
  git -C "${BATS_TEST_TMPDIR:?}/clone" commit -q --allow-empty -m "chore: next"
  git -C "${BATS_TEST_TMPDIR:?}/clone" push -q origin dev
  mkdir -p "$repo/.git/hooks"
  cat >"$repo/.git/hooks/reference-transaction" <<'SH'
#!/usr/bin/env bash
if [[ $1 == prepared ]] && grep -q ' refs/remotes/origin/'; then sleep 2; fi
exit 0
SH
  chmod +x "$repo/.git/hooks/reference-transaction"
  run_script -0 <<'EOF'
want=refs/heads/dev:refs/remotes/origin/dev
fetch_locked "$repo" git -C "$repo" fetch -q origin "+$want" 2>"$out/a" &
a=$!
fetch_locked "$BATS_TEST_TMPDIR/wt" git -C "$BATS_TEST_TMPDIR/wt" fetch -q origin "+$want" 2>"$out/b" &
b=$!
ra=0 rb=0
wait "$a" || ra=$?
wait "$b" || rb=$?
echo "$ra $rb" >"$out/rc"
EOF
  assert_equal "$(cat "$out/rc")" "0 0"
  assert_equal "$(git -C "${repo:?}" rev-parse refs/remotes/origin/dev)" "$(git -C "${origin:?}" rev-parse dev)"
}

@test "a process the command leaves behind does not hold the lock" {
  run_script -0 <<'EOF'
export TEAM_FETCH_LOCK_WAIT=1
left() { (sleep 5 &) ; }
fetch_locked "$repo" left
fetch_locked "$repo" touch "$out/ran"
EOF
  [[ -e $out/ran ]]
}

@test "the command's own status comes back, and with no repository it runs as it is" {
  run_script -0 <<'EOF'
rc=0
fetch_locked "$repo" bash -c 'exit 7' || rc=$?
echo "$rc" >"$out/rc"
fetch_locked "$out" touch "$out/ran"
EOF
  assert_equal "$(cat "$out/rc")" 7
  [[ -e $out/ran ]]
}
