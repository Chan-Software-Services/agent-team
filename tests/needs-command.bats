#!/usr/bin/env bats
# needs_command (tests/helpers/common.bash), which a test that needs a tool CI installs calls:
# with the tool on PATH the test runs; without it, under CI=true, the test fails naming the tool,
# and on a developer's machine, without CI, it skips. The first cases run it in an inner bats file;
# the last run the two cases that call it, the real-gitleaks case of tests/pre-commit.bats and the
# backreference case of tests/team-doctor-worker-login.bats, with their tool off PATH.
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own

load helpers/common

setup() {
  sandbox
}

# inner_bats <command>: an inner bats file whose one test calls needs_command <command> "<why>"
# and then prints "ran", run with that tool off PATH when <command> is "missing" and with `sh`
# for the one on PATH otherwise; its run directory is made in $BATS_TEST_TMPDIR/inner-tmp.
inner_bats() {
  local file=$BATS_TEST_TMPDIR/inner.bats
  printf '%s\n' "load '$TESTS_DIR/helpers/common'" \
    "@test \"the case\" {" \
    "  needs_command $1 \"the case runs it\"" \
    "  echo ran" \
    "}" >"$file"
  mkdir "$BATS_TEST_TMPDIR/inner-tmp"
  TMPDIR=$BATS_TEST_TMPDIR/inner-tmp run "$TESTS_DIR/vendor/bats-core/bin/bats" "$file"
}

@test "with the command on PATH the case runs, under CI=true or not" {
  CI=true inner_bats sh
  assert_equal "$status" 0
  assert_contains "$output" "ok 1 the case"
  [[ $output != *skip* ]]
  rm -rf "${BATS_TEST_TMPDIR:?}/inner-tmp"
  CI='' inner_bats sh
  assert_equal "$status" 0
  [[ $output != *skip* ]]
}

@test "with no such command, under CI=true the case fails naming the tool, and says CI installs it" {
  CI=true inner_bats no-such-tool-for-tests
  assert_equal "$status" 1
  assert_contains "$output" "not ok 1 the case"
  assert_contains "$output" "no-such-tool-for-tests is not on PATH, and CI installs it: the case runs it"
}

@test "with no such command and no CI, the case is skipped saying so" {
  CI='' inner_bats no-such-tool-for-tests
  assert_equal "$status" 0
  assert_contains "$output" "ok 1 the case # skip no no-such-tool-for-tests on PATH"
}

@test "without_command leaves each directory of PATH as it was but for the one command" {
  without_command sh
  run -127 sh -c true
  run -0 ls /
}

# The real case of <file> matching <name>, on a PATH without <tool>, under CI=true or not.
real_case() {
  local file=$1 name=$2 tool=$3 ci=$4
  mkdir -p "$BATS_TEST_TMPDIR/inner-tmp"
  without_command "$tool"
  CI=$ci TMPDIR=$BATS_TEST_TMPDIR/inner-tmp run "$TESTS_DIR/vendor/bats-core/bin/bats" "$TESTS_DIR/$file" -f "$name"
}

@test "the real-gitleaks case fails naming gitleaks under CI=true without it, and skips without CI" {
  real_case pre-commit.bats 'with the real gitleaks' gitleaks true
  assert_equal "$status" 1
  assert_contains "$output" "gitleaks is not on PATH, and CI installs it"
  rm -rf "${BATS_TEST_TMPDIR:?}/inner-tmp"
  real_case pre-commit.bats 'with the real gitleaks' gitleaks ''
  assert_equal "$status" 0
  assert_contains "$output" "# skip no gitleaks on PATH"
}

@test "the backreference case fails naming cc under CI=true without it, and skips without CI" {
  [[ $(command -p uname -s) == Linux ]] || skip "the case is Linux's"
  real_case team-doctor-worker-login.bats 'no backreference' cc true
  assert_equal "$status" 1
  assert_contains "$output" "cc is not on PATH, and CI installs it"
  rm -rf "${BATS_TEST_TMPDIR:?}/inner-tmp"
  real_case team-doctor-worker-login.bats 'no backreference' cc ''
  assert_equal "$status" 0
  assert_contains "$output" "# skip no cc on PATH"
}
