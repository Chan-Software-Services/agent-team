#!/usr/bin/env bats
# tests/run toolkits, the toolkit tests' part of the code's checks: the files its --changed picks
# and lists, the first line that says why, what it refuses, that servers/install runs before node,
# that the plain form runs as it ever did, and the line for a failed file --changed would have left
# out.
# servers/install and node are logging stubs in a checkout of their own, but for the tests of a
# failed file, which run the real node on test files of a line or two.

load helpers/common

# The heavy-run lock counts as held, since what waits for it is tested in tests/repo.bats.
setup() {
  sandbox
  unset TEAM_HOME GITHUB_ACTIONS TESTS_CHANGED_FILES
  export TEAM_HEAVY_HELD=1
}

# A checkout of its own at <copy>, committed and tagged base: this checkout's bin/ and tests/run,
# the toolkit tests alpha, beta, inner and inmost, the last two on its tests/toolkit-inward, a file
# in each other directory, and a servers/install that logs its call to $STUB_CALLS/ran.
toolkit_checkout() {
  local copy=$1 name
  mkdir -p "$copy/tests/toolkits/helpers" "$copy/toolkits/kit" "$copy/servers" "$copy/sops"
  copy_bin "$copy/bin"
  link_shared tests-run "$REPO_ROOT/tests/run" "$copy/tests/run"
  ln "$(shared toolkits-install <<<$'#!/usr/bin/env bash\necho servers/install >>"$STUB_CALLS/ran"')" "$copy/servers/install"
  for name in alpha beta inner inmost; do
    echo 'import "node:test";' >"$copy/tests/toolkits/$name.test.mjs"
  done
  echo '// a helper' >"$copy/tests/toolkits/helpers/help.mjs"
  printf '%s\n' '# the inward tests' '' $'inward\ttests/toolkits/inner.test.mjs' \
    $'inward\ttests/toolkits/inmost.test.mjs' $'apart\ttests/toolkits/alpha.test.mjs\tbin/lib/team.sh\tnone uses it' \
    >"$copy/tests/toolkit-inward"
  echo '# a kit' >"$copy/toolkits/kit/README.md"
  echo '# the rules' >"$copy/sops/rules.md"
  git -C "${copy:?}" init -q
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm base
  git -C "${copy:?}" tag base
}

# node is a stub that logs each argument to $STUB_CALLS/ran on a line of its own.
stub_node() {
  stub_command node
  stub_script node <<<'printf "%s\n" "$@" >>"$STUB_CALLS/ran"'
}

# <copy> <path>...: each path of the copy changed or made in the working tree, and nothing else.
only_changed() {
  local copy=$1 path
  shift
  git -C "${copy:?}" add -A
  git -C "${copy:?}" read-tree -u --reset base
  for path; do
    mkdir -p "$(dirname "$copy/$path")"
    echo '# changed' >>"$copy/$path"
  done
}

# Each line of stdin after <prefix>, which holds no |.
prefixed() { sed "s|^|$1|"; }

every=$'tests/toolkits/alpha.test.mjs\ntests/toolkits/beta.test.mjs\ntests/toolkits/inmost.test.mjs\ntests/toolkits/inner.test.mjs'
outward=$'tests/toolkits/alpha.test.mjs\ntests/toolkits/beta.test.mjs'

@test "tests/run toolkits --changed --list gives every file for a change to a toolkit path, and every one but the inward tests for any other" {
  local copy=$BATS_TEST_TMPDIR/copy path
  stub_node
  toolkit_checkout "$copy"
  for path in toolkits/kit/README.md toolkits/new servers/new.mjs tests/toolkits/helpers/help.mjs \
    tests/toolkits/alpha.test.mjs .github/workflows/ci.yml tests/ci-base tests/docker-hub-mirror \
    tests/playwright-deps tests/toolkit-inward; do
    only_changed "$copy" "$path"
    run -0 --separate-stderr "$copy/tests/run" toolkits --changed base --list
    assert_equal "$path: $output" "$path: $every"
  done
  # Neither tests/run nor a path that a toolkit path only begins or ends is one.
  for path in sops/rules.md bin/lib/new.sh tests/new.bats .github/workflows/ci.yml.md tests/ci-base.bats \
    docs/toolkits/kit.md toolkits.md; do
    only_changed "$copy" "$path"
    run -0 --separate-stderr "$copy/tests/run" toolkits --changed base --list
    assert_equal "$path: $output" "$path: $outward"
  done
  only_changed "$copy"
  rm "$copy/tests/run"
  ln "$(shared toolkits-run-changed < <(cat "$REPO_ROOT/tests/run" && echo '# changed'))" "$copy/tests/run"
  run -0 --separate-stderr "$copy/tests/run" toolkits --changed base --list
  assert_equal "$output" "$outward"
  # One toolkit path among others is enough, and a deleted one counts.
  only_changed "$copy" sops/rules.md
  rm "$copy/toolkits/kit/README.md"
  run -0 --separate-stderr "$copy/tests/run" toolkits --changed base --list
  assert_equal "$output" "$every"
  [[ ! -e $STUB_CALLS/ran ]]
}

@test "tests/run toolkits --changed picks a test on no line of the list for any change, and lists none, saying so, for no change" {
  local copy=$BATS_TEST_TMPDIR/copy
  toolkit_checkout "$copy"
  echo 'import "node:test";' >"$copy/tests/toolkits/unjudged.test.mjs"
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm 'add a toolkit test'
  git -C "${copy:?}" update-ref refs/remotes/origin/dev HEAD
  run -0 --separate-stderr "$copy/tests/run" toolkits --changed --list
  assert_equal "$output" ""
  assert_equal "$stderr" "toolkits: no path changed since origin/dev, so no file runs"
  echo more >>"$copy/sops/rules.md"
  run -0 --separate-stderr "$copy/tests/run" toolkits --changed --list
  assert_equal "$output" "$outward"$'\ntests/toolkits/unjudged.test.mjs'
  assert_equal "$stderr" ""
}

@test "tests/run toolkits --changed says first which files it runs and how many, then installs the servers and runs them" {
  local copy=$BATS_TEST_TMPDIR/copy flags=$'--test\n--test-timeout=300000\n--test-force-exit'
  stub_node
  toolkit_checkout "$copy"
  run -0 --separate-stderr "$copy/tests/run" toolkits --changed base
  assert_equal "$(head -n 1 <<<"$output")" "toolkits: no path changed since base, so no file runs"
  [[ ! -e $STUB_CALLS/ran ]]

  echo more >>"$copy/sops/rules.md"
  run -0 --separate-stderr "$copy/tests/run" toolkits --changed base
  assert_equal "$(sed '$d' <<<"$output")" "toolkits --changed base: 2 of 4 files, every one but the inward tests, since no toolkit path changed
  ${outward/$'\n'/$'\n  '}"
  assert_equal "$(cat "$STUB_CALLS/ran")" "servers/install"$'\n'"$flags"$'\n'"$(prefixed "$copy/" <<<"$outward")"

  rm "$STUB_CALLS/ran"
  echo more >>"$copy/toolkits/kit/README.md"
  run -0 --separate-stderr "$copy/tests/run" toolkits --changed base
  assert_equal "$(head -n 1 <<<"$output")" "toolkits --changed base: 4 of 4 files, since a toolkit path changed"
  assert_equal "$(cat "$STUB_CALLS/ran")" "servers/install"$'\n'"$flags"$'\n'"$(prefixed "$copy/" <<<"$every")"
}

@test "tests/run toolkits runs servers/install, then node on every file with the flags it had, and prints nothing of its own but the time" {
  local copy=$BATS_TEST_TMPDIR/copy
  stub_node
  toolkit_checkout "$copy"
  run -0 --separate-stderr "$copy/tests/run" toolkits
  [[ $output =~ ^tests/run\ toolkits:\ [0-9]+m\ [0-9]{2}s$ ]]
  assert_equal "$(cat "$STUB_CALLS/ran")" $'servers/install\n--test\n--test-timeout=300000\n--test-force-exit\n'"$(prefixed "$copy/" <<<"$every")"
  # An install that fails is the part's failure, and node never starts.
  rm "$STUB_CALLS/ran" "$copy/servers/install"
  ln "$(shared toolkits-install-fails <<<$'#!/usr/bin/env bash\nexit 1')" "$copy/servers/install"
  run -1 --separate-stderr "$copy/tests/run" toolkits
  [[ ! -e $STUB_CALLS/ran ]]
}

@test "tests/run toolkits --changed refuses a base that is no commit, any word after --list, and a missing origin/dev" {
  local copy=$BATS_TEST_TMPDIR/copy k
  toolkit_checkout "$copy"
  for k in 'x/y' '--list --list' 'base --list x' 'base x' '--shard 1/3' '-x'; do
    # shellcheck disable=SC2086 # each form splits into its words
    run -2 --separate-stderr "$copy/tests/run" toolkits --changed $k
  done
  run -2 --separate-stderr "$copy/tests/run" toolkits --changed x/y
  assert_contains "$stderr" "run: --changed: no commit x/y; usage: tests/run "
  run -2 --separate-stderr "$copy/tests/run" toolkits --list
  run -1 --separate-stderr "$copy/tests/run" toolkits --changed --list
  assert_equal "$stderr" "run: no origin/dev to compare with in $copy: fetch it, or name a base (tests/run toolkits --changed <base>)"
}

# TESTS_CHANGED_FILES is the list --changed would give, so a failure it lacks is one --changed would
# have missed. It is a count and no check: the run prints and exits as without it. Each file fails
# in a way of its own: a test, the process's end before a test reported, a test with a passing
# subtest, a suite's after hook. The todo test's failure fails no run. environ prints its
# environment through a failure, listed so that it gets no line of its own.
@test "tests/run toolkits names each failed file that TESTS_CHANGED_FILES does not list, however it failed, and no exit code or test sees it" {
  local copy=$BATS_TEST_TMPDIR/copy list=$BATS_TEST_TMPDIR/changed text name missed
  toolkit_checkout "$copy"
  rm "$copy"/tests/toolkits/*.test.mjs
  echo 'import { test } from "node:test"; test("quick", () => {});' >"$copy/tests/toolkits/quick.test.mjs"
  echo 'import { test } from "node:test"; test("todo", { todo: true }, () => { throw new Error("x"); });' >"$copy/tests/toolkits/todo.test.mjs"
  printf 'tests/toolkits/environ.test.mjs' >"$list"
  TESTS_CHANGED_FILES=$list run -0 --separate-stderr "$copy/tests/run" toolkits
  [[ $output != *"left it out"* && $output != *TESTS_CHANGED_FILES* ]]

  echo 'import { test } from "node:test"; test("missed", () => { throw new Error("x"); }); test("too", () => { throw new Error("y"); });' >"$copy/tests/toolkits/missed.test.mjs"
  echo 'process.exit(3);' >"$copy/tests/toolkits/early.test.mjs"
  echo 'import { test } from "node:test"; test("parent", async (t) => { await t.test("child", () => {}); throw new Error("x"); });' >"$copy/tests/toolkits/parent.test.mjs"
  echo 'import { after, describe, test } from "node:test"; describe("suite", () => { after(() => { throw new Error("x"); }); test("one", () => {}); });' >"$copy/tests/toolkits/suite.test.mjs"
  echo 'import { test } from "node:test"; test("environ", () => { throw new Error(`env: ${Object.keys(process.env).filter((k) => k.startsWith("TESTS") || k === "TEAM_HEAVY_HELD")}.`); });' >"$copy/tests/toolkits/environ.test.mjs"
  missed=''
  for name in early missed parent suite; do
    missed+="tests/toolkits/$name.test.mjs failed, and --changed would have left it out"$'\n'
  done
  TESTS_CHANGED_FILES=$list run -1 --separate-stderr "$copy/tests/run" toolkits
  assert_equal "$(grep 'left it out' <<<"$output")" "${missed%$'\n'}"
  assert_contains "$output" "env: TEAM_HEAVY_HELD."
  [[ $output != *TESTS_CHANGED_FILES* ]]
  assert_contains "$output" "✖ missed"
  GITHUB_ACTIONS=true TESTS_CHANGED_FILES=$list run -1 --separate-stderr "$copy/tests/run" toolkits
  assert_equal "$(grep 'left it out' <<<"$output")" "$(prefixed '::warning title=toolkit file left out::' <<<"${missed%$'\n'}")"
  assert_equal "$(ls -A "$TMPDIR")" ""

  # A list that cannot be read is one warning, and a run without the variable says nothing of it.
  text="tests/run: cannot read TESTS_CHANGED_FILES, $list.none, so no failed file is held to it"
  TESTS_CHANGED_FILES=$list.none run -1 --separate-stderr "$copy/tests/run" toolkits
  assert_equal "$(grep -E 'TESTS_CHANGED_FILES|left it out' <<<"$output")" "$text"
  GITHUB_ACTIONS=true TESTS_CHANGED_FILES=$list.none run -1 --separate-stderr "$copy/tests/run" toolkits
  assert_equal "$(grep -E 'TESTS_CHANGED_FILES|left it out' <<<"$output")" "::warning title=toolkit changed list unread::$text"
  run -1 --separate-stderr "$copy/tests/run" toolkits
  [[ $output != *"left it out"* && $output != *TESTS_CHANGED_FILES* ]]
}
