#!/usr/bin/env bats
# Which files are shell files, bin/lib/shell-files.sh's one rule, held across its three readers: the
# tests' source checks' list (tests/helpers/shell_source.py's shell_files, which tests/guard-paths,
# tests/bound-kills, tests/bare-negations and tests/bounded-waits read; tests/test-executables reads
# the same list), the git pre-commit hook's staged list and tests/run's shellcheck list. Each is run
# over one tree of every shape of file, and the tests' source files are the same list in all three;
# the one wider scope, the list of tests/run's shellcheck over bin/, servers/, toolkits/ and
# tests/fixtures/, is named.

load helpers/common

setup() {
  sandbox
  export CHECK_LOG=$BATS_TEST_TMPDIR/log
  mkdir -p "$CHECK_LOG"
}

# make_files <dir>: in <dir>, one file of each shape, under tests/ and elsewhere: the ones a shell
# file is by its name (.sh, .bash, .bats) or by its first line (a sh or bash shebang), a file of
# neither, a script of another language, a directory the rule leaves out (tests/vendor,
# tests/fixtures), and shell files outside tests/.
make_files() {
  local dir=$1 path
  mkdir -p "$dir/tests/helpers" "$dir/tests/vendor/bats" "$dir/tests/fixtures/deep" "$dir/bin" \
    "$dir/servers/node_modules/pkg" "$dir/servers/.cache" "$dir/servers/api" "$dir/toolkits/kit"
  for path in tests/a.bats tests/b.sh tests/helpers/c.bash tests/vendor/bats/d.sh tests/fixtures/e.sh \
    tests/fixtures/deep/f.bats bin/g.sh servers/node_modules/pkg/h.sh servers/.cache/i.sh servers/api/j.sh \
    toolkits/kit/k.bash; do
    echo 'echo hi' >"$dir/$path"
  done
  printf '#!/usr/bin/env bash\necho hi\n' >"$dir/tests/shebang-env-bash"
  printf '#!/bin/sh\necho hi\n' >"$dir/tests/shebang-sh"
  printf '#!/usr/bin/env python3\nprint(1)\n' >"$dir/tests/python-script"
  printf 'plain text\n' >"$dir/tests/notes.txt"
  printf '#!/bin/bash\necho hi\n' >"$dir/tests/vendor/bats/shebang"
  printf '#!/usr/bin/env bash\necho hi\n' >"$dir/tests/fixtures/shebang"
  printf '#!/usr/bin/env bash\necho hi\n' >"$dir/bin/g-shebang"
}

# make_tree <dir>: <dir> a committed repository (branch work) of make_files' files.
make_tree() {
  make_files "$1"
  git -C "${1:?}" init -q -b work
  git -C "${1:?}" add -A
  git -C "${1:?}" -c user.name=t -c user.email=t@example.test commit -qm base
}

# The tests' source files of make_tree, as the three readers must list them.
TESTS_SOURCE=$'tests/a.bats\ntests/b.sh\ntests/helpers/c.bash\ntests/shebang-env-bash\ntests/shebang-sh'

# checkout <dir>: <dir> a checkout of its own, committed on branch work and tagged base: this
# checkout's bin/, tests/run, a stub of each of the pre-commit hook's checks that logs what it is
# given to $CHECK_LOG/<check>.args, and make_files' files, which are not committed yet.
checkout() {
  local dir=$1 check
  mkdir -p "$dir/tests"
  copy_bin "$dir/bin"
  link_shared tests-run "$REPO_ROOT/tests/run" "$dir/tests/run"
  for check in guard-paths bound-kills bare-negations bounded-waits test-executables; do
    printf '%s\n' '#!/usr/bin/env bash' "printf '%s\\n' \"\$@\" >>\"\$CHECK_LOG/\${0##*/}.args\"" |
      shared_make "shell-files/$check"
    ln -f "$BATS_RUN_TMPDIR/shared/shell-files/$check" "$dir/tests/$check"
  done
  git -C "${dir:?}" init -q -b work
  git -C "${dir:?}" add -A
  git -C "${dir:?}" -c user.name=t -c user.email=t@example.test commit -qm base
  git -C "${dir:?}" tag base
  make_files "$dir"
}

@test "the tests' source files are the same list from shell_source.py's reader and the hook" {
  local tree=$BATS_TEST_TMPDIR/tree hook=$BATS_TEST_TMPDIR/hook
  make_tree "$tree"
  run -0 python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
from shell_source import shell_files
print("\n".join(path for path, _ in shell_files(sys.argv[2])))' "$REPO_ROOT/tests/helpers" "$tree"
  assert_equal "$output" "$TESTS_SOURCE"

  # A commit of the whole tree stages every file; the hook's checks that take files, stubs, are
  # given the same list.
  checkout "$hook"
  comment_check_stub
  git -C "${hook:?}" add -A
  git -C "${hook:?}" config core.hooksPath "$hook/bin/hooks/git"
  run -0 --separate-stderr git -C "${hook:?}" -c user.name=t -c user.email=t@example.test commit -qm 'chore: the tree'
  assert_equal "$(grep -vx -e --check "$CHECK_LOG/guard-paths.args")" "$TESTS_SOURCE"
  assert_equal "$(cat "$CHECK_LOG/bound-kills.args")" "$TESTS_SOURCE"
  assert_equal "$(cat "$CHECK_LOG/bare-negations.args")" "$TESTS_SOURCE"
  assert_equal "$(cat "$CHECK_LOG/bounded-waits.args")" "$TESTS_SOURCE"
  # test-executables reads the index itself, so it is given no list.
  assert_equal "$(cat "$CHECK_LOG/test-executables.args")" "--staged"
}

@test "tests/run's shellcheck list holds the tests' source files, and is its own wider scope beyond them: tests/fixtures, bin, servers and toolkits, never tests/vendor, servers/node_modules or servers/.*" {
  local copy=$BATS_TEST_TMPDIR/copy
  checkout "$copy"
  git -C "${copy:?}" add -A
  git -C "${copy:?}" -c user.name=t -c user.email=t@example.test commit -qm tree
  # A changed .shellcheckrc names every script; the checkout's own bin/ and tests/ files are left
  # out.
  echo '# changed' >"$copy/.shellcheckrc"
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  local listed=$output
  assert_equal "$(grep -E '^tests/' <<<"$listed" | grep -vE '^tests/(run|guard-paths|bound-kills|bare-negations|bounded-waits|test-executables|fixtures/)')" "$TESTS_SOURCE"
  assert_equal "$(grep -vE '^(bin/|tests/)' <<<"$listed")" $'servers/api/j.sh\ntoolkits/kit/k.bash'
  assert_equal "$(grep -E '^(bin/g|tests/fixtures/)' <<<"$listed" | LC_ALL=C sort)" $'bin/g-shebang\nbin/g.sh\ntests/fixtures/deep/f.bats\ntests/fixtures/e.sh\ntests/fixtures/shebang'
  [[ $listed != *tests/vendor/* && $listed != *node_modules* && $listed != *servers/.cache* ]]
}

@test "the shape of a shell file is written once, in bin/lib/shell-files.sh, and no reader repeats it" {
  cd "$REPO_ROOT"
  run -0 git grep -lE '#!\.\*\\b\(ba\)\?sh|\*\.sh \|\| .* == \*\.bats|"\.sh", "\.bash", "\.bats"' -- bin tests ':(exclude)tests/shell-files.bats' ':(exclude)tests/vendor'
  assert_equal "$output" "bin/lib/shell-files.sh"
}
