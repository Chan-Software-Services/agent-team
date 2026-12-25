#!/usr/bin/env bats
# The library's one way to run git in a task worktree, a ticket worktree or a pool slot: the
# scripts take a worktree's git directory from the repository's record (worktree_git_dir, wt_run,
# wt_git), and a worktree whose .git file names another git directory is refused
# (worktree_git_refusal); the library's own worktree reads run through them.

load helpers/common

setup() {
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

# asked <snippet>: run <snippet> as lib does, with two functions of its own. ask <path> [<project>]
# asks worktree_git_dir and prints "<root> <git directory>", the sandbox's directory cut from both,
# or "no: " and why. calls_of <command...> runs the command, its output dropped, and prints each
# realpath it starts and each line it reads, "none" for neither.
asked() {
  # shellcheck disable=SC2016 # the snippet's own shell expands it
  lib '
    ask() {
      local said
      if worktree_git_dir "$@"; then said="$WORKTREE_ROOT $WORKTREE_GIT_DIR"; else said="no: $WORKTREE_GIT_WHY"; fi
      echo "${said//"$BATS_TEST_TMPDIR/"/}"
    }
    calls_of() (
      log=$BATS_TEST_TMPDIR/calls.log
      : >"$log"
      realpath() { echo "realpath ${*: -1}" >>"$log"; command realpath "$@"; }
      read() {
        local read_rc=0
        builtin read "$@" || read_rc=$?
        local -n read_into=${!#}
        echo "read $read_into" >>"$log"
        return "$read_rc"
      }
      "$@" >/dev/null
      [[ -s $log ]] || echo none
      sed "s#$BATS_TEST_TMPDIR/##g" "$log"
    )
    '"$1"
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

@test "worktree_git_dir keeps an answer while its record stands, and refuses once the record is gone" {
  lib 'worktree_git_dir "$wt"; worktree_git_dir "$wt" && echo "$WORKTREE_ROOT $WORKTREE_GIT_DIR"
    mv "$home/.git/worktrees/1/gitdir" "$BATS_TEST_TMPDIR/record"
    worktree_git_dir "$wt" || echo "$WORKTREE_GIT_WHY"'
  assert_equal "$output" "$wt $home/.git/worktrees/1
$wt is no linked worktree of a registered project's repository or of the code checkout's"
}

@test "a second wt_git for a worktree starts no realpath, and another worktree's first call reads no record but its own" {
  git -C "${site:?}" worktree add -q "$HOME/slots/site/1" -b work
  git -C "${home:?}" worktree add -q "$HOME/slots/home/2" -b other
  asked 'wt_git "$wt" rev-parse HEAD >/dev/null
    calls_of wt_git "$wt" rev-parse HEAD
    calls_of wt_git "$HOME/slots/site/1" rev-parse HEAD
    calls_of worktree_git_dir "$HOME/slots/home/2"'
  assert_equal "$stderr" ""
  assert_equal "$output" "read home/slots/home/1/.git
read home/slots/site/1/.git
read home/slots/home/2/.git"
}

@test "worktree_git_dir resolves again a path that is or became a link, one spelled otherwise and a relative one" {
  local two=$HOME/slots/home/2 three=$HOME/slots/home/3 links=$HOME/links
  git -C "${home:?}" worktree add -q "$two" -b two
  git -C "${home:?}" worktree add -q "$three" -b three
  mkdir -p "$links" "$wt/sub"
  ln -s "$wt" "$links/one"
  ln -s "$HOME/slots" "$links/slots"
  # The first call reads every record, so each later one could be answered from it.
  asked 'ask "$wt"
    echo "-- a link, then pointed elsewhere"
    ask "$HOME/links/one"
    ln -sfn "$HOME/slots/home/2" "$HOME/links/one"
    ask "$HOME/links/one"
    ln -sfn "$home" "$HOME/links/one"
    ask "$HOME/links/one"
    echo "-- a link above it, then pointed elsewhere"
    ask "$HOME/links/slots/home/1"
    ln -sfn "$HOME/projects" "$HOME/links/slots"
    ask "$HOME/links/slots/home/1"
    echo "-- an empty, a . and a .. part"
    for p in "$wt/" "$HOME/slots//home/1" "$HOME/slots/./home/1" "$wt/." "$wt/../2" "$wt/sub/.." "$wt/.." "$wt/sub/../../../../projects"; do
      ask "$p"
    done
    echo "-- relative, after a cd"
    cd "$HOME/slots/home"
    ask 1
    cd "$wt"
    ask .
    ask ../2
    cd "$HOME"
    ask 1
    echo "-- the worktree became a link"
    mv "$HOME/slots/home/3" "$HOME/moved"
    ln -s "$HOME/slots/home/2" "$HOME/slots/home/3"
    ask "$HOME/slots/home/3"
    # The record names the worktree through that link too, so both are the folder it leads to.
    echo "-- its parent became one"
    mv "$HOME/slots/home" "$HOME/slots/was"
    ln -s "$HOME/projects" "$HOME/slots/home"
    ask "$wt"'
  assert_equal "$stderr" ""
  local one_is="home/slots/home/1 home/projects/home/.git/worktrees/1" two_is="home/slots/home/2 home/projects/home/.git/worktrees/2"
  local none="is no linked worktree of a registered project's repository or of the code checkout's"
  assert_equal "$output" "$one_is
-- a link, then pointed elsewhere
$one_is
$two_is
no: home/links/one $none
-- a link above it, then pointed elsewhere
$one_is
no: home/links/slots/home/1 $none
-- an empty, a . and a .. part
$one_is
$one_is
$one_is
$one_is
$two_is
$one_is
no: home/slots/home/1/.. $none
no: home/slots/home/1/sub/../../../../projects $none
-- relative, after a cd
$one_is
$one_is
$two_is
no: 1 $none
-- the worktree became a link
$two_is
-- its parent became one
home/projects/1 home/projects/home/.git/worktrees/1"
}

@test "a record that names its root through a link is read again at each call, and followed once the link is pointed elsewhere" {
  local two=$HOME/slots/home/2 record=$home/.git/worktrees/1/gitdir
  git -C "${home:?}" worktree add -q "$two" -b two
  mkdir -p "$HOME/elsewhere"
  ln -s "$wt" "$HOME/link"
  echo "$HOME/link/.git" >"$record"
  asked 'ask "$HOME/slots/home/2"
    calls_of worktree_git_dir "$wt" | grep -c "^read home/link/.git$"
    ask "$wt"
    ask "$HOME/link"
    ln -sfn "$HOME/elsewhere" "$HOME/link"
    ask "$wt"
    ask "$HOME/elsewhere"
    ask "$HOME/slots/home/2"'
  assert_equal "$stderr" ""
  local two_is="home/slots/home/2 home/projects/home/.git/worktrees/2"
  assert_equal "$output" "$two_is
1
home/slots/home/1 home/projects/home/.git/worktrees/1
home/slots/home/1 home/projects/home/.git/worktrees/1
no: home/slots/home/1 is no linked worktree of a registered project's repository or of the code checkout's
home/elsewhere home/projects/home/.git/worktrees/1
$two_is"
}

@test "a record rewritten, removed or added between two calls gives what the records give then, for the path as it is and through a link" {
  local two=$HOME/slots/home/2 three=$HOME/slots/home/3
  git -C "${home:?}" worktree add -q "$two" -b two
  ln -s "$HOME/slots" "$HOME/link"
  ln -s "$wt" "$HOME/one"
  export records=$home/.git/worktrees
  asked 'both() { ask "$HOME/slots/home/$1"; ask "$HOME/link/home/$1"; }
    both 1
    echo "-- rewritten to 3, where 1 was asked for and 2 was not"
    echo "$HOME/slots/home/3/.git" >"$records/1/gitdir"
    echo "$HOME/slots/home/4/.git" >"$records/2/gitdir"
    for n in 1 2 3 4; do both "$n"; done
    ask "$HOME/one"
    echo "-- the two swapped"
    echo "$HOME/slots/home/1/.git" >"$records/2/gitdir"
    echo "$HOME/slots/home/2/.git" >"$records/1/gitdir"
    for n in 1 2 3; do both "$n"; done
    echo "-- one removed"
    rm "$records/1/gitdir"
    for n in 1 2; do both "$n"; done
    echo "-- one added, and one made a directory"
    git -C "$home" worktree add -q "$HOME/slots/home/5" -b five
    both 5
    rm "$records/2/gitdir"
    mkdir "$records/2/gitdir"
    both 1'
  assert_equal "$stderr" ""
  # is <n> <record>: what both prints for the worktree <n> that <record> names, or for none.
  is() {
    local none="is no linked worktree of a registered project's repository or of the code checkout's"
    if [[ -n ${2:-} ]]; then
      printf '%s\n' "home/slots/home/$1 home/projects/home/.git/worktrees/$2"{,}
    else
      printf 'no: %s %s\n' "home/slots/home/$1" "$none" "home/link/home/$1" "$none"
    fi
  }
  assert_equal "$output" "$(
    is 1 1
    echo "-- rewritten to 3, where 1 was asked for and 2 was not"
    is 1 && is 2 && is 3 1 && is 4 2
    echo "no: home/one is no linked worktree of a registered project's repository or of the code checkout's"
    echo "-- the two swapped"
    is 1 2 && is 2 1 && is 3
    echo "-- one removed"
    is 1 2 && is 2
    echo "-- one added, and one made a directory"
    is 5 5 && is 1
  )"
}

@test "a folder inside a nested worktree gets the deepest root, also when the inner worktree came after the first call" {
  asked 'ask "$wt/inner/x"
    ask "$wt"
    git -C "$site" worktree add -q "$wt/inner" -b inner
    ask "$wt/inner/x"
    ask "$wt/inner"
    ask "$wt/other"
    git -C "$site" worktree remove "$wt/inner"
    ask "$wt/inner"
    ask "$wt/inner/x"'
  assert_equal "$stderr" ""
  local outer="home/slots/home/1 home/projects/home/.git/worktrees/1"
  local inner="home/slots/home/1/inner home/projects/site/.git/worktrees/inner"
  assert_equal "$output" "$outer
$outer
$inner
$inner
$outer
$outer
$outer"
}

@test "a worktree asked for with its project, another and none gets each one's own answer in every order, and why is as it was" {
  asked 'why() { ask "$@"; echo "why <${WORKTREE_GIT_WHY/"$wt"/1}>"; }
    for order in "home site -" "home - site" "site home -" "site - home" "- home site" "- site home"; do
      (
        for project in $order $order; do
          if [[ $project == - ]]; then why "$wt"; else why "$wt" "$project"; fi
        done
      ) | LC_ALL=C sort | uniq -c | sed "s/^ *//"
    done'
  assert_equal "$stderr" ""
  assert_equal "$output" "$(for _ in 1 2 3 4 5 6; do
    echo "4 home/slots/home/1 home/projects/home/.git/worktrees/1"
    echo "2 no: home/slots/home/1 is no linked worktree of site's repository"
    # A kept answer leaves in why the refusal it began with, and a first one empties it.
    echo "1 why <1 is no linked worktree of a registered project's repository or of the code checkout's>"
    echo "1 why <1 is no linked worktree of home's repository>"
    echo "2 why <1 is no linked worktree of site's repository>"
    echo "2 why <>"
  done)"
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
