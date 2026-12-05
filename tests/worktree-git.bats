#!/usr/bin/env bats
# The library's one way to run git in a task worktree, a ticket worktree or a pool slot: the
# scripts take a worktree's git directory from the repository's record (worktree_git_dir, wt_run,
# wt_git), and a worktree whose .git file names another git directory is refused
# (worktree_git_refusal); the library's own worktree reads run through them.

setup() {
  load helpers/common
  sandbox
  home=$(make_repo home)
  site=$(make_repo site)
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

[site]
repo = "example/site"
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
EOF
  scan_values_empty
  code=$BATS_TEST_TMPDIR/code
  mkdir -p "$code"
  copy_bin "$code/bin"
  git -C "${code:?}" init -q -b dev
  echo code >"$code/README.md"
  git -C "${code:?}" add README.md
  git -C "${code:?}" commit -q -m "chore: start the code checkout"
  wt=$HOME/slots/home/1
  git -C "${home:?}" worktree add -q "$wt" -b work
  marker=$BATS_TEST_TMPDIR/marker
  export home site code wt marker
}

# lib <snippet>: run <snippet> in a fresh bash that sourced the code checkout's library, as a
# script named worktree-git, with stdout and stderr apart.
lib() {
  run --separate-stderr bash -c 'code=$1 snippet=$2; set --; source "$code/bin/lib/team.sh"; eval "$snippet"' \
    worktree-git "$code" "$1"
}

# redirected <worktree>: redirect_worktree_git, proven live by one plain git status that makes the
# marker, which is then removed.
redirected() {
  redirect_worktree_git "$1"
  git -C "${1:?}" status >/dev/null 2>&1 || true
  [[ -e $marker ]] || {
    echo "a plain git status in the redirected $1 made no marker" >&2
    return 1
  }
  rm "$marker"
}

# refusal <worktree> <git dir> <found>: worktree_git_refusal's line.
refusal() {
  printf '%s\n' "$1/.git $3, not its git directory $2; restore it by hand once you know why it changed: move it aside and write the one line \"gitdir: $2\" to $1/.git"
}

@test "worktree_git_dir takes a worktree's root and git directory from the repository's record, for the root and a path inside it, with and without a project" {
  mkdir -p "$wt/sub/deeper"
  lib 'for p in "$wt" "$wt/sub/deeper" "$wt/not/made/yet"; do worktree_git_dir "$p" && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"; done
    worktree_git_dir "$wt/sub" home && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"
    worktree_git_dir "$wt" site || echo "$WORKTREE_GIT_WHY"'
  assert_equal "$status" 0
  assert_equal "$output" "$wt $home/.git/worktrees/1
$wt $home/.git/worktrees/1
$wt $home/.git/worktrees/1
$wt $home/.git/worktrees/1
$wt is no linked worktree of site's repository"
}

@test "worktree_git_dir picks the deepest root for a path inside a worktree nested in another" {
  git -C "${site:?}" worktree add -q "$wt/inner" -b inner
  mkdir -p "$wt/other"
  lib 'for p in "$wt/inner/x" "$wt/inner" "$wt/other"; do worktree_git_dir "$p" && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"; done'
  assert_equal "$output" "$wt/inner $site/.git/worktrees/inner
$wt/inner $site/.git/worktrees/inner
$wt $home/.git/worktrees/1"
}

@test "worktree_git_dir reads a gitdir record relative to the worktree's git directory" {
  realpath --relative-to="$home/.git/worktrees/1" "$wt/.git" >"$home/.git/worktrees/1/gitdir"
  [[ $(cat "$home/.git/worktrees/1/gitdir") == ../* ]]
  lib 'worktree_git_dir "$wt/README.md" && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"'
  assert_equal "$output" "$wt $home/.git/worktrees/1"
}

@test "worktree_git_dir finds a worktree of the code checkout only with no project" {
  git -C "${code:?}" worktree add -q "$BATS_TEST_TMPDIR/code-wt" -b side
  lib 'worktree_git_dir "$BATS_TEST_TMPDIR/code-wt" && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"
    worktree_git_dir "$BATS_TEST_TMPDIR/code-wt" home || echo "$WORKTREE_GIT_WHY"'
  assert_equal "$output" "$BATS_TEST_TMPDIR/code-wt $code/.git/worktrees/code-wt
$BATS_TEST_TMPDIR/code-wt is no linked worktree of home's repository"
}

@test "worktree_git_dir never reads the worktree's .git file" {
  redirect_worktree_git "$wt"
  lib 'worktree_git_dir "$wt" && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"'
  assert_equal "$output" "$wt $home/.git/worktrees/1"
  rm "$wt/.git"
  lib 'worktree_git_dir "$wt" && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"'
  assert_equal "$output" "$wt $home/.git/worktrees/1"
  [[ ! -e $marker ]]
}

@test "worktree_git_dir keeps what it found for the process" {
  lib 'worktree_git_dir "$wt"; mv "$home/.git/worktrees/1/gitdir" "$BATS_TEST_TMPDIR/record"
    worktree_git_dir "$wt" && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"'
  assert_equal "$output" "$wt $home/.git/worktrees/1"
  lib 'worktree_git_dir "$wt" || echo "$WORKTREE_GIT_WHY"'
  assert_equal "$output" "$wt is no linked worktree of a registered project's repository or of the code checkout's"
}

@test "a path no registered repository's record names sets WORKTREE_GIT_WHY, and wt_run runs nothing and returns 128" {
  other=$(make_repo other)
  git -C "${other:?}" worktree add -q "$HOME/slots/other/1" -b work
  lib 'for p in "$HOME/slots/other/1" "$home" "$BATS_TEST_TMPDIR/nowhere"; do worktree_git_dir "$p" || echo "$? $WORKTREE_GIT_WHY"; done
    worktree_git_dir "$HOME/slots/other/1" home || echo "$? $WORKTREE_GIT_WHY"'
  assert_equal "$stderr" ""
  assert_equal "$output" "1 $HOME/slots/other/1 is no linked worktree of a registered project's repository or of the code checkout's
1 $home is no linked worktree of a registered project's repository or of the code checkout's
1 $BATS_TEST_TMPDIR/nowhere is no linked worktree of a registered project's repository or of the code checkout's
1 $HOME/slots/other/1 is no linked worktree of home's repository"
  lib 'wt_run "$HOME/slots/other/1" touch "$BATS_TEST_TMPDIR/ran"; echo "status $?"'
  assert_equal "$output" "status 128"
  assert_equal "$stderr" "worktree-git: $HOME/slots/other/1 is no linked worktree of a registered project's repository or of the code checkout's"
  [[ ! -e $BATS_TEST_TMPDIR/ran ]]
}

@test "wt_run gives the command alone the worktree's git directory and root" {
  mkdir -p "$wt/sub"
  lib 'wt_run "$wt/sub" sh -c '\''echo "$GIT_DIR $GIT_WORK_TREE"'\''; echo "after ${GIT_DIR-unset} ${GIT_WORK_TREE-unset}"'
  assert_equal "$output" "$home/.git/worktrees/1 $wt
after unset unset"
}

@test "worktree_git_refusal prints nothing on an untouched worktree or one whose relative line names its git directory" {
  lib 'worktree_git_refusal "$wt"; worktree_git_refusal "$wt" home'
  assert_equal "$status" 0
  assert_equal "$output" ""
  printf 'gitdir: %s\n' "$(realpath --relative-to="$wt" "$home/.git/worktrees/1")" >"$wt/.git"
  lib 'worktree_git_refusal "$wt/sub"'
  assert_equal "$status" 0
  assert_equal "$output" ""
}

@test "worktree_git_refusal names what the worktree's .git file is when it does not name its git directory" {
  local gd=$home/.git/worktrees/1 found
  mv "$wt/.git" "$BATS_TEST_TMPDIR/dot-git"
  lib 'worktree_git_refusal "$wt"'
  assert_equal "$output" "$(refusal "$wt" "$gd" "is missing")"
  ln -s "$BATS_TEST_TMPDIR/dot-git" "$wt/.git"
  lib 'worktree_git_refusal "$wt"'
  assert_equal "$output" "$(refusal "$wt" "$gd" "is a link")"
  rm "$wt/.git"
  mkdir "$wt/.git"
  lib 'worktree_git_refusal "$wt"'
  assert_equal "$output" "$(refusal "$wt" "$gd" "is a directory")"
  rmdir "$wt/.git"
  mkfifo "$wt/.git"
  lib 'worktree_git_refusal "$wt"'
  assert_equal "$output" "$(refusal "$wt" "$gd" "is no regular file")"
  rm "$wt/.git"
  for found in '' 'hello' 'gitdir:'; do
    printf '%s\n' "$found" >"$wt/.git"
    lib 'worktree_git_refusal "$wt"'
    assert_equal "$output" "$(refusal "$wt" "$gd" "holds no gitdir line")"
  done
  redirect_worktree_git "$wt"
  lib 'worktree_git_refusal "$wt"; echo "status $?"'
  assert_equal "$output" "$(refusal "$wt" "$gd" "names $BATS_TEST_TMPDIR/redirect/.git")
status 0"
  printf 'gitdir: ../../../elsewhere\n' >"$wt/.git"
  lib 'worktree_git_refusal "$wt"'
  assert_equal "$output" "$(refusal "$wt" "$gd" "names ../../../elsewhere")"
  # What the file names is repeated with each control character and semicolon replaced.
  printf 'gitdir: /no;where\techo\033[0m x #\n' >"$wt/.git"
  lib 'worktree_git_refusal "$wt"'
  assert_equal "$output" "$(refusal "$wt" "$gd" "names /no?where?echo?[0m x #")"
  lib 'worktree_git_refusal "$BATS_TEST_TMPDIR/nowhere" home; echo "status $?"'
  assert_equal "$output" "$BATS_TEST_TMPDIR/nowhere is no linked worktree of home's repository
status 0"
  [[ ! -e $marker ]]
}

@test "wt_git on a worktree whose .git file names another git directory runs in the worktree's own" {
  echo change >>"$wt/README.md"
  echo new >"$wt/new.txt"
  redirected "$wt"
  lib 'wt_git "$wt" status --porcelain'
  assert_equal "$status" 0
  assert_equal "$output" " M README.md
?? new.txt"
  [[ ! -e $marker ]]
}

@test "worktree_changes on a worktree whose .git file names another git directory reports its real changes" {
  echo change >>"$wt/README.md"
  echo new >"$wt/new.txt"
  redirected "$wt"
  lib 'worktree_changes "$wt"'
  assert_equal "$status" 0
  assert_equal "$output" "changes to tracked files: README.md
untracked files: new.txt"
  [[ ! -e $marker ]]
  lib 'worktree_changes "$BATS_TEST_TMPDIR/nowhere"; echo "status $?"'
  assert_equal "$output" "status 128"
  assert_equal "$stderr" "worktree-git: $BATS_TEST_TMPDIR/nowhere is no linked worktree of a registered project's repository or of the code checkout's"
}

@test "worktree_tree on a worktree whose .git file names another git directory builds its real tree" {
  echo change >>"$wt/README.md"
  echo new >"$wt/new.txt"
  echo secret >"$wt/.env"
  redirected "$wt"
  lib 'worktree_tree "$wt"'
  assert_equal "$status" 0
  [[ ! -e $marker ]]
  local tree=$output
  assert_equal "$(git -C "${home:?}" ls-tree --name-only "$tree" | paste -sd ' ')" "README.md new.txt"
  assert_equal "$(git -C "${home:?}" show "$tree:README.md")" "home
change"
  assert_equal "$(git -C "${home:?}" show "$tree:new.txt")" "new"
}

@test "slot_changes on a slot whose .git file names another git directory prints the refusal first, then its real changes" {
  echo change >>"$wt/README.md"
  echo new >"$wt/new.txt"
  mkdir -p "$wt/.scratch/task"
  echo notes >"$wt/.scratch/task/notes.md"
  redirected "$wt"
  lib 'slot_changes "$home" "$wt" .scratch/task'
  assert_equal "$status" 0
  assert_equal "$output" "$(refusal "$wt" "$home/.git/worktrees/1" "names $BATS_TEST_TMPDIR/redirect/.git")
changes to tracked files: README.md
untracked files: .scratch/task/notes.md new.txt
a non-empty task directory .scratch/task: notes.md"
  [[ ! -e $marker ]]
}

@test "slot_changes prints nothing for a clean slot and fails for a path no record names or another repository's worktree" {
  lib 'slot_changes "$home" "$wt" .scratch/task'
  assert_equal "$status" 0
  assert_equal "$output" ""
  mkdir -p "$BATS_TEST_TMPDIR/plain"
  lib 'slot_changes "$home" "$BATS_TEST_TMPDIR/plain" .scratch/task'
  assert_equal "$status" 1
  assert_equal "$output" "the leased slot $BATS_TEST_TMPDIR/plain is not a git worktree"
  git -C "${site:?}" worktree add -q "$HOME/slots/site/1" -b work
  lib 'slot_changes "$home" "$HOME/slots/site/1" .scratch/task'
  assert_equal "$status" 1
  assert_equal "$output" "the leased slot $HOME/slots/site/1 is not a worktree of $home"
}
