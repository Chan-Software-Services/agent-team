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

@test "past the wait it runs nothing, says who it waited for and returns 1" {
  run_script -0 <<'EOF'
export TEAM_FETCH_LOCK_WAIT=1
hold() { sleep 3; }
fetch_locked "$repo" hold &
sleep 0.5
rc=0
fetch_locked "$repo" touch "$out/ran" 2>"$out/err" || rc=$?
wait
echo "$rc" >"$out/rc"
EOF
  assert_equal "$(cat "$out/rc")" 1
  [[ ! -e $out/ran ]]
  assert_contains "$(cat "$out/err")" "another fetch into $repo held $repo/.git/agent-team-fetch.lock past a wait of 1 seconds"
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
