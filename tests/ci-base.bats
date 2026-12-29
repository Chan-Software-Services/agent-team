#!/usr/bin/env bats
# tests/ci-base, which CI's jobs ask for the commit a run reads its changes from: on a small
# checkout of its own for each test, what it prints and exits with for each event, base branch and
# WHOLE, and for each history it can take no base from.

load helpers/common

setup() {
  sandbox
  # A checkout as CI makes one: dev at `forked`, and a branch from it with one commit of its own.
  checkout=$BATS_TEST_TMPDIR/checkout
  git init -q -b work "$checkout"
  mkdir "$checkout/tests"
  link_shared ci-base "$REPO_ROOT/tests/ci-base" "$checkout/tests/ci-base"
  forked=$(commit_on "" "the fork")
  git -C "${checkout:?}" update-ref refs/remotes/origin/dev "$forked"
  own=$(commit_on "$forked" "the branch's own")
  git -C "${checkout:?}" update-ref HEAD "$own"
}

# A new commit with these parents, none for "", printed as its full sha and checked out nowhere:
# commit_on "<parent>..." <message>
commit_on() {
  local parent parents=() tree
  for parent in $1; do parents+=(-p "$parent"); done
  tree=$(git -C "${checkout:?}" mktree </dev/null)
  git -C "${checkout:?}" commit-tree "${parents[@]}" -m "$2" "$tree"
}

# dev gets a commit the branch has not, then HEAD is the merge commit GitHub makes of the two; sets
# dev to dev's head.
pull_request_checkout() {
  dev=$(commit_on "$forked" "dev moves on")
  git -C "${checkout:?}" update-ref refs/remotes/origin/dev "$dev"
  git -C "${checkout:?}" update-ref HEAD "$(commit_on "$dev $own" "the pull request's merge")"
}

# The script in the checkout, with these variables alone of the three it reads:
# ci_base [<name>=<value>]...
ci_base() {
  run --separate-stderr env -u GITHUB_EVENT_NAME -u GITHUB_BASE_REF -u WHOLE "$@" \
    "$checkout/tests/ci-base"
}

# Each file of the checkout, .git included, with its mode, time and contents.
checkout_state() {
  find "$checkout" -printf '%p %m %T@\n' | LC_ALL=C sort
  find "$checkout" -type f -exec sha256sum {} + | LC_ALL=C sort
}

@test "a pull request to dev gives the first parent of its merge commit, whatever WHOLE says" {
  pull_request_checkout
  ci_base GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev
  assert_equal "$status:$output:$stderr" "0:$dev:"
  ci_base GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev WHOLE=true
  assert_equal "$status:$output:$stderr" "0:$dev:"
}

@test "a pull request to dev is refused when HEAD has one parent, none or three" {
  local head
  for head in "$own" "$(commit_on "" "a root")" "$(commit_on "$forked $own $(commit_on "" "a root")" "three")"; do
    git -C "${checkout:?}" update-ref HEAD "$head"
    ci_base GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev
    assert_equal "$status:$output" "1:"
    assert_contains "$stderr" "HEAD, $head, is no pull request's merge commit"
  done
}

@test "a run by hand gives the merge base of origin/dev and HEAD, the last dev commit a branch took in" {
  ci_base GITHUB_EVENT_NAME=workflow_dispatch WHOLE=false
  assert_equal "$status:$output:$stderr" "0:$forked:"
  # dev moves on twice and the branch takes the first in, so that one is the base.
  local taken later
  taken=$(commit_on "$forked" "dev, taken in")
  later=$(commit_on "$taken" "dev, not taken in")
  git -C "${checkout:?}" update-ref refs/remotes/origin/dev "$later"
  ci_base GITHUB_EVENT_NAME=workflow_dispatch
  assert_equal "$status:$output:$stderr" "0:$forked:"
  git -C "${checkout:?}" update-ref HEAD "$(commit_on "$own $taken" "the branch takes dev in")"
  ci_base GITHUB_EVENT_NAME=workflow_dispatch
  assert_equal "$status:$output:$stderr" "0:$taken:"
}

@test "a run by hand gives nothing with WHOLE true, or with HEAD on origin/dev already" {
  ci_base GITHUB_EVENT_NAME=workflow_dispatch WHOLE=true
  assert_equal "$status:$output:$stderr" "0::"
  # HEAD is dev's own head, then a commit behind it.
  git -C "${checkout:?}" update-ref refs/remotes/origin/dev "$own"
  ci_base GITHUB_EVENT_NAME=workflow_dispatch WHOLE=false
  assert_equal "$status:$output:$stderr" "0::"
  git -C "${checkout:?}" update-ref HEAD "$forked"
  ci_base GITHUB_EVENT_NAME=workflow_dispatch WHOLE=false
  assert_equal "$status:$output:$stderr" "0::"
}

@test "a trial commit, a pull request to main and an unknown event each give nothing, whatever WHOLE says" {
  # On a merge commit of two parents, which a pull request to dev would have a base from.
  pull_request_checkout
  local whole
  for whole in WHOLE= WHOLE=false WHOLE=true; do
    ci_base GITHUB_EVENT_NAME=merge_group "$whole"
    assert_equal "$status:$output:$stderr" "0::"
    # The queue's own branch named as the base is no pull request either.
    ci_base GITHUB_EVENT_NAME=merge_group GITHUB_BASE_REF=dev "$whole"
    assert_equal "$status:$output:$stderr" "0::"
    ci_base GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=main "$whole"
    assert_equal "$status:$output:$stderr" "0::"
    ci_base GITHUB_EVENT_NAME=pull_request "$whole"
    assert_equal "$status:$output:$stderr" "0::"
    ci_base GITHUB_EVENT_NAME=push GITHUB_BASE_REF=dev "$whole"
    assert_equal "$status:$output:$stderr" "0::"
    ci_base "$whole"
    assert_equal "$status:$output:$stderr" "0::"
  done
}

@test "a run by hand with no origin/dev, or no merge base with it, exits 1 with the reason and no base" {
  git -C "${checkout:?}" update-ref refs/remotes/origin/dev "$(commit_on "" "a history of its own")"
  ci_base GITHUB_EVENT_NAME=workflow_dispatch
  assert_equal "$status:$output" "1:"
  assert_contains "$stderr" "origin/dev and HEAD, $own, have no merge base"
  git -C "${checkout:?}" update-ref -d refs/remotes/origin/dev
  ci_base GITHUB_EVENT_NAME=workflow_dispatch
  assert_equal "$status:$output" "1:"
  # git's own words, then the script's.
  assert_contains "$stderr" "fatal: Not a valid object name refs/remotes/origin/dev"
  assert_contains "$stderr" "git could not read the merge base of origin/dev and HEAD, $own"
}

@test "a shallow checkout exits 1 with the reason and no base, though its HEAD shows both parents" {
  pull_request_checkout
  # The history cut at the merge's parents, as actions/checkout's fetch-depth: 2 cuts it.
  printf '%s\n' "$dev" "$own" >"$checkout/.git/shallow"
  ci_base GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev
  assert_equal "$status:$output" "1:"
  assert_contains "$stderr" "the checkout is shallow"
  ci_base GITHUB_EVENT_NAME=workflow_dispatch
  assert_equal "$status:$output" "1:"
  assert_contains "$stderr" "the checkout is shallow"
}

@test "a HEAD with no commit, or a directory that is no checkout, exits 1 with git's reason and no base" {
  git -C "${checkout:?}" update-ref -d HEAD
  ci_base GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev
  assert_equal "$status:$output" "1:"
  assert_contains "$stderr" "fatal: bad revision 'HEAD'"
  assert_contains "$stderr" "git could not read HEAD"
  rm -rf "${checkout:?}/.git"
  ci_base GITHUB_EVENT_NAME=workflow_dispatch
  assert_equal "$status:$output" "1:"
  assert_contains "$stderr" "not a git repository"
}

@test "it writes nothing in the checkout and needs no team home, from any directory" {
  pull_request_checkout
  unset TEAM_HOME
  local before
  before=$(checkout_state)
  cd "$BATS_TEST_TMPDIR"
  ci_base GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev
  assert_equal "$status:$output:$stderr" "0:$dev:"
  ci_base GITHUB_EVENT_NAME=workflow_dispatch
  assert_equal "$status:$output:$stderr" "0:$dev:"
  assert_equal "$(checkout_state)" "$before"
}

@test "--help prints the header, which says what nothing printed means, and an argument is refused" {
  run --separate-stderr "$checkout/tests/ci-base" --help
  assert_equal "$status" 0
  assert_contains "$output" "Usage: tests/ci-base"
  assert_contains "$output" "everything runs"
  assert_contains "$output" "nothing narrower is ever a fallback"
  run --separate-stderr "$checkout/tests/ci-base" dev
  assert_equal "$status:$output:$stderr" "2::usage: tests/ci-base"
}
