#!/usr/bin/env bats
# shellcheck disable=SC2154 # lines, output and stderr are bats' run's
# The rule registry's check, team check (crates/team-cli, over crates/team-model's rules): run
# through the bin/team launcher with no team home, on this checkout and on a checkout of the
# test's own. The first case is the one that matters most: the code's own tree holds the registry
# with no problem, so a rule moved or a citation mistyped fails here. The other problems and the
# symbol forms are the Rust tests' (crates/team-model/tests/, crates/team-cli/tests/check.rs and
# crates/team-cli/src/check/tests.rs). team guide reads a checkout and no team home too, so the
# launcher's part of it is held here (the rest is crates/team-cli/tests/guide.rs's).

load helpers/common

setup() {
  sandbox
  # No team home exists: team check reads the code checkout alone.
  rm -rf "${TEAM_HOME:?}"
}

# A git repository of the test's own at $BATS_TEST_TMPDIR/tree, with the files given as
# <path>=<text> pairs: tree <path>=<text>...
tree() {
  local pair
  mkdir -p "$BATS_TEST_TMPDIR/tree"
  git -C "${BATS_TEST_TMPDIR:?}/tree" init -q .
  for pair in "$@"; do
    mkdir -p "$(dirname "$BATS_TEST_TMPDIR/tree/${pair%%=*}")"
    printf '%s\n' "${pair#*=}" >"$BATS_TEST_TMPDIR/tree/${pair%%=*}"
  done
}

@test "team check on this checkout finds no problem" {
  run_bin --separate-stderr team check
  assert_equal "$status" 0
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "team check needs no team home, and the launcher's header lists it" {
  run_bin --separate-stderr team check --root "$REPO_ROOT" --rule registry.home-exists
  assert_equal "$status" 0
  assert_contains "$output" "registry.home-exists: "
  grep -qF '#   team check [--root <dir>] [--rule <id> | --write]' "$REPO_ROOT/bin/team"
}

@test "team guide needs no team home, and the launcher's header lists both forms" {
  tree 'docs/a.md=Intro'
  run_bin --separate-stderr team guide check 2026-01-01 --root "$BATS_TEST_TMPDIR/tree"
  assert_equal "$status" 1
  assert_equal "$stderr" "team guide: $BATS_TEST_TMPDIR/tree/docs/guide/2026-01-01/ holds no edition"
  grep -qF '#   team guide check <date> [--root <dir>] [--write]' "$REPO_ROOT/bin/team"
  grep -qF '#   team guide new <date> --at <sha> [--root <dir>]' "$REPO_ROOT/bin/team"
}

@test "team check names a citation of no rule in a checkout by its file and line" {
  tree 'docs/a.md=Intro
[R:registry.nope] words'
  run_bin --separate-stderr team check --root "$BATS_TEST_TMPDIR/tree"
  assert_equal "$status" 1
  assert_contains "$output" "docs/a.md:2: registry.nope: a citation names no rule of the registry"
}

@test "team check refuses a rule that is not in the registry and a malformed line, with exit 2" {
  run_bin --separate-stderr team check --rule registry.nope
  assert_equal "$status" 2
  assert_equal "$stderr" "team check: no rule registry.nope"
  run_bin --separate-stderr team check --bad
  assert_equal "$status" 2
  assert_equal "$stderr" "team check: usage: team check [--root <dir>] [--rule <id> | --write]"
}
