#!/usr/bin/env bats
# bin/lib/git-tmp-objects: git show, git log and git merge-tree in a task worktree, with every object
# git makes kept in a fresh directory of the caller's TMPDIR and removed at its end, so a
# write-confined session's remerge diff and merge-tree run though it may not write the shared git
# directory. Tested by outcome: what git printed, its exit, the repository's object directory and
# TMPDIR after it. The kernel's side is tests/confine.bats'.

setup() {
  load helpers/common
  sandbox
  repo=$(make_repo home)
  cat >"$TEAM_HOME/projects.toml" <<'EOF'
[home]
repo = "example/home"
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
slots = ["slots/home/1"]
EOF
  scan_values_empty
  wrapper=$REPO_ROOT/bin/lib/git-tmp-objects
  objects=$repo/.git/objects
  wt=$HOME/worktrees/home
  git -C "${repo:?}" worktree add -q "$wt" -b work
  # A merge whose conflict in file.txt was resolved by hand, and a branch, extra, from main.
  printf 'one\n' >"$wt/file.txt"
  git -C "${wt:?}" add file.txt
  git -C "${wt:?}" commit -q -m "feat: one"
  git -C "${wt:?}" branch side
  printf 'ours\n' >"$wt/file.txt"
  git -C "${wt:?}" commit -q -am "feat: ours"
  git -C "${wt:?}" checkout -q side
  printf 'theirs\n' >"$wt/file.txt"
  git -C "${wt:?}" commit -q -am "feat: theirs"
  git -C "${wt:?}" checkout -q work
  git -C "${wt:?}" merge -q side >/dev/null 2>&1 || true
  printf 'hand resolution\n' >"$wt/file.txt"
  git -C "${wt:?}" commit -q -am "Merge branch 'side' into work"
  merge=$(git -C "${wt:?}" rev-parse HEAD)
  git -C "${wt:?}" branch extra main
  echo extra >"$BATS_TEST_TMPDIR/extra.txt"
  git -C "${wt:?}" checkout -q extra
  cp "$BATS_TEST_TMPDIR/extra.txt" "$wt/extra.txt"
  git -C "${wt:?}" add extra.txt
  git -C "${wt:?}" commit -q -m "feat: extra"
  git -C "${wt:?}" checkout -q work
  export repo wrapper objects wt merge
}

teardown() {
  # A test that made the object directory read-only gives it back, so bats can remove it.
  [[ -z ${objects:-} || ! -d $objects ]] || chmod -R u+w "$objects"
}

# Every path under <dir>, sorted: listing <dir>
listing() {
  find "$1" -mindepth 1 | LC_ALL=C sort
}

@test "show --remerge-diff prints the merge's conflict header and its hand hunk, and leaves the repository's objects and TMPDIR as they were" {
  local before tmp_before
  before=$(listing "$objects") tmp_before=$(listing "$TMPDIR")
  run -0 --separate-stderr env -C "$wt" "$wrapper" show --remerge-diff --format= "$merge"
  assert_contains "$output" "remerge CONFLICT (content): Merge conflict in file.txt"
  assert_contains "$output" "+hand resolution"
  assert_equal "$stderr" ""
  assert_equal "$(listing "$objects")" "$before"
  assert_equal "$(listing "$TMPDIR")" "$tmp_before"
  # log takes it too.
  run -0 env -C "$wt" "$wrapper" log -1 --remerge-diff --format=%s "$merge"
  assert_contains "$output" "Merge branch 'side' into work"
  assert_contains "$output" "+hand resolution"
  assert_equal "$(listing "$objects")" "$before"
  assert_equal "$(listing "$TMPDIR")" "$tmp_before"
}

@test "with the repository's object directory read-only, plain git's remerge diff and merge-tree fail and the wrapper's run" {
  [[ $(id -u) != 0 ]] || skip "root writes a read-only directory"
  find "$objects" -type d -exec chmod a-w {} +
  # git 2.56 exits 0 with no diff when it cannot make its temporary object directory.
  run --separate-stderr env -C "$wt" git show --remerge-diff --format= "$merge"
  assert_equal "$output" ""
  assert_contains "$stderr" "unable to create temporary object directory"
  run env -C "$wt" git merge-tree --write-tree extra side
  [[ $status != 0 ]]
  run -0 env -C "$wt" "$wrapper" show --remerge-diff --format= "$merge"
  assert_contains "$output" "+hand resolution"
  run -0 env -C "$wt" "$wrapper" merge-tree --write-tree extra side
  [[ $output =~ ^[0-9a-f]{40}$ ]]
}

@test "merge-tree --write-tree prints a tree the repository does not hold afterwards, and its objects leave TMPDIR with it" {
  local before tmp_before tree
  before=$(listing "$objects") tmp_before=$(listing "$TMPDIR")
  run -0 --separate-stderr env -C "$wt" "$wrapper" merge-tree --write-tree extra side
  tree=$output
  [[ $tree =~ ^[0-9a-f]{40}$ ]]
  run -1 git -C "${wt:?}" cat-file -e "$tree"
  assert_equal "$(listing "$objects")" "$before"
  assert_equal "$(listing "$TMPDIR")" "$tmp_before"
  # The tree is the merge of the two: plain git, which writes it, makes the same one.
  assert_equal "$(git -C "${wt:?}" merge-tree --write-tree extra side)" "$tree"
}

@test "a git that fails keeps its exit and its error, and leaves TMPDIR as it was" {
  local tmp_before
  tmp_before=$(listing "$TMPDIR")
  run --separate-stderr env -C "$wt" "$wrapper" show no-such-revision
  assert_equal "$status" 128
  assert_equal "$output" ""
  assert_contains "$stderr" "no-such-revision"
  assert_equal "$(listing "$TMPDIR")" "$tmp_before"
}

@test "an alternate the caller's environment names is still read" {
  local other blob
  other=$BATS_TEST_TMPDIR/other
  git init -q "$other"
  blob=$(echo "only in other" | git -C "${other:?}" hash-object -w --stdin)
  run -0 env -C "$wt" GIT_ALTERNATE_OBJECT_DIRECTORIES="$other/.git/objects" "$wrapper" show "$blob"
  assert_equal "$output" "only in other"
  run -128 env -C "$wt" "$wrapper" show "$blob"
}

@test "-C <dir> runs it in that worktree from anywhere, its pathspecs read there" {
  local sub
  sub=$wt/sub
  mkdir -p "$sub"
  run -0 env -C "$BATS_TEST_TMPDIR" "$wrapper" -C "$wt" show --remerge-diff --format= "$merge" -- file.txt
  assert_contains "$output" "remerge CONFLICT (content): Merge conflict in file.txt"
  assert_contains "$output" "+hand resolution"
  # From a directory inside the worktree, a pathspec is that directory's.
  run -0 env -C "$BATS_TEST_TMPDIR" "$wrapper" -C "$sub" show --remerge-diff --format= "$merge" -- file.txt
  assert_equal "$output" ""
  run -0 env -C "$BATS_TEST_TMPDIR" "$wrapper" -C "$sub" show --remerge-diff --format= "$merge" -- ../file.txt
  assert_contains "$output" "+hand resolution"
}

@test "another command, a word before it but -C <dir>, or none, is refused before git runs, exit 2" {
  local refusal='git-tmp-objects runs only git show, git log and git merge-tree, as `git-tmp-objects [-C <dir>] show|log|merge-tree ...`'
  local args
  for args in "fetch origin" "update-ref refs/heads/x HEAD" "-c core.pager=x show" "--git-dir=x show" \
    "-C" "-C $wt" "-C $wt -C $wt show" "-C $wt fetch" ""; do
    # shellcheck disable=SC2086 # each case is its words
    run --separate-stderr env -C "$wt" "$wrapper" $args
    assert_equal "$args: $status: $output: $stderr" "$args: 2: : $refusal"
  done
  run -0 git -C "${wt:?}" rev-parse -q --verify refs/heads/work
}

@test "a directory no repository's record names as a linked worktree is refused, exit 1" {
  local why
  for dir in "$BATS_TEST_TMPDIR" "$repo"; do
    why="$dir is no linked worktree of a registered project's repository or of the code checkout's"
    run --separate-stderr env -C "$dir" "$wrapper" show HEAD
    assert_equal "$status: $output: $stderr" "1: : git-tmp-objects: $why; run it in your task's worktree"
    run --separate-stderr env -C "$BATS_TEST_TMPDIR" "$wrapper" -C "$dir" show HEAD
    assert_equal "$status: $output: $stderr" "1: : git-tmp-objects: $why; run it in your task's worktree"
  done
}

@test "a repository whose object directory's path holds : is refused, exit 1, naming the path" {
  local colon=$HOME/projects/co:lon colon_wt=$HOME/worktrees/colon
  cat >>"$TEAM_HOME/projects.toml" <<'EOF'

[colon]
repo = "example/colon"
path = "projects/co:lon"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[colon.pool]
provider = "git"
slots = ["slots/colon/1"]
EOF
  git init -q -b main "$colon"
  git -C "${colon:?}" commit -q --allow-empty -m "chore: start"
  git -C "${colon:?}" worktree add -q "$colon_wt" -b work
  run --separate-stderr env -C "$colon_wt" "$wrapper" show HEAD
  assert_equal "$status: $output" "1: "
  assert_equal "$stderr" "git-tmp-objects: the repository's object directory $colon/.git/objects holds : or \", which git's list of alternate object directories cannot carry"
}

@test "--help prints the usage and runs nothing" {
  run -0 env -C "$BATS_TEST_TMPDIR" "$wrapper" --help
  assert_contains "$output" "Usage: git-tmp-objects [-C <dir>] show|log|merge-tree [<git arguments>...]"
}
