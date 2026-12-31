#!/usr/bin/env bats
# tests/toolkit-reads, the check that no inward test of tests/toolkit-inward uses a file outside
# toolkits/, servers/ and tests/toolkits/, but as an apart line allows. The checkout's own list
# passes, and a copy of the checkout fails for each way a line stops being true. The forms of path
# it reads, what counts for nothing and the lines it refuses are held on a tree of a few files.

load helpers/common

setup() {
  sandbox
}

# A tree at $tree with one inward test, a toolkit it uses nothing of, and files outside. It is a
# git checkout, since the check asks git for the files; nothing need be committed.
small_tree() {
  tree=$BATS_TEST_TMPDIR/tree
  mkdir -p "$tree"/{tests/toolkits/helpers,toolkits/kit/lib,servers/look,bin/lib,sops}
  git -C "${tree:?}" init -q
  echo 'import "node:test";' >"$tree/tests/toolkits/one.test.mjs"
  echo 'export const a = 1;' | tee "$tree/toolkits/kit/lib/a.mjs" >"$tree/servers/look/server.mjs"
  echo ':' >"$tree/bin/lib/team.sh"
  cp "$tree/bin/lib/team.sh" "$tree/bin/tool"
  echo '# the rules' | tee "$tree/README.md" >"$tree/sops/rules.md"
  printf 'inward\ttests/toolkits/one.test.mjs\n' >"$tree/tests/toolkit-inward"
}

# <text>: the inward test holds that text alone.
one_test() { printf '%s\n' "$1" >"$tree/tests/toolkits/one.test.mjs"; }

one=tests/toolkits/one.test.mjs

@test "tests/toolkit-reads passes the checkout's own list, with no argument" {
  run -0 --separate-stderr "$REPO_ROOT/tests/toolkit-reads"
  assert_equal "$output" ""
}

@test "tests/toolkit-reads fails a copy of the checkout for each way its list stops being true, naming the way to the file" {
  local copy=$BATS_TEST_TMPDIR/checkout list chrome=tests/toolkits/chrome-helper.test.mjs
  local capture=toolkits/frontend/scripts/ui-capture
  mkdir "$copy"
  git -C "${REPO_ROOT:?}" ls-files -co --exclude-standard -z -- toolkits servers tests/toolkits tests/toolkit-inward bin sops .gitignore README.md |
    (cd "$REPO_ROOT" && xargs -0 cp --parents -t "$copy")
  git -C "${copy:?}" init -q
  list=$(<"$copy/tests/toolkit-inward")
  run -0 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$copy"

  # The test itself, a file it imports, and a file of a directory it names.
  mkdir "$copy/toolkits/new"
  echo 'export const team = "bin/lib/team.sh";' >"$copy/toolkits/new/uses.mjs"
  cp "$copy/$chrome" "$BATS_TEST_TMPDIR/chrome"
  echo 'const team = "bin/lib/team.sh";' >>"$copy/$chrome"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$copy"
  assert_equal "$output" "$chrome: names bin/lib/team.sh, and has no apart line"
  { cat "$BATS_TEST_TMPDIR/chrome" && echo 'import "../../toolkits/new/uses.mjs";'; } >"$copy/$chrome"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$copy"
  assert_equal "$output" "$chrome > toolkits/new/uses.mjs: names bin/lib/team.sh, and has no apart line"
  { cat "$BATS_TEST_TMPDIR/chrome" && echo 'const kit = join(repoRoot, "toolkits", "new");'; } >"$copy/$chrome"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$copy"
  assert_equal "$output" "$chrome > toolkits/new/uses.mjs: names bin/lib/team.sh, and has no apart line"
  cp "$BATS_TEST_TMPDIR/chrome" "$copy/$chrome"

  # A test that uses the team's files, put on the list, and one that is not there.
  printf '%s\n' "$list" $'inward\ttests/toolkits/frontend.test.mjs' $'inward\ttests/toolkits/gone.test.mjs' >"$copy/tests/toolkit-inward"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$copy"
  [[ $'\n'$output == *$'\ntests/toolkits/frontend.test.mjs: names '*'sops/machine-setup.md, and has no apart line'* ]]
  assert_contains "$output" "tests/toolkit-inward: no test file tests/toolkits/gone.test.mjs"

  # An apart line nothing reaches, and one whose paths are fewer or more than its file names.
  printf '%s\n' "$list" $'apart\ttoolkits/new/uses.mjs\tbin/lib/team.sh\tno reason' >"$copy/tests/toolkit-inward"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$copy"
  assert_equal "$output" "tests/toolkit-inward: no inward test reaches toolkits/new/uses.mjs, so its apart line goes"
  printf '%s\n' "$list" >"$copy/tests/toolkit-inward"
  cp "$copy/$capture" "$BATS_TEST_TMPDIR/capture"
  echo 'cat "$root/sops/merging.md"' >>"$copy/$capture"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$copy"
  [[ $output == tests/toolkits/*".test.mjs > "*"$capture: names bin/lib/team.sh, sops/merging.md, and its apart line has bin/lib/team.sh" ]]
  sed 's|bin/lib/team\.sh||g' "$BATS_TEST_TMPDIR/capture" >"$copy/$capture"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$copy"
  [[ $output == tests/toolkits/*".test.mjs > "*"$capture: names nothing outside, and its apart line has bin/lib/team.sh" ]]
}

@test "tests/toolkit-reads finds an outside path in each form it reads" {
  local text paths
  small_tree
  # Each row is a line of the inward test and the paths it names.
  while IFS='|' read -r text paths; do
    one_test "$text"
    run --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
    assert_equal "$text: $status $output" "$text: 1 $one: names $paths, and has no apart line"
  done <<'EOF'
import "../../bin/lib/team.sh";|bin/lib/team.sh
export { a } from '../../bin/tool';|bin/tool
const a = "bin/lib/team.sh";|bin/lib/team.sh
run("$0/bin/lib/team.sh");|bin/lib/team.sh
run(`${root}/bin/lib/team.sh`);|bin/lib/team.sh
run("$here/../../../bin/tool --now");|bin/tool
throw new Error("see sops/rules.md.");|sops/rules.md
run("bash", ["bin/lib"]);|bin/lib/
run(`bin/lib/${name}`);|bin/lib/
run(`bin/lib/te${name}`);|bin/lib/
run(`${root}/bin`);|bin/
run("cat $root/bin/*");|bin/
run(`${root}/README.md`);|README.md
run("cat $root/README.md");|README.md
join(root, "README.md");|README.md
join(root, "bin", "lib", "team.sh");|bin/lib/team.sh
join(root, "bin", "lib", "none.sh");|bin/lib/
join(root, "bin", name);|bin/
join(root, "bin/lib", `${name}.sh`);|bin/lib/
join(root, `bin/lib/${name}`);|bin/lib/
join(root, 'bin');|bin/
join("bin", "tool");|bin/tool
resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "bin", "tool");|bin/tool
resolve(here, "..", "bin", "tool");|bin/tool
path.join(root, "sops", "rules.md"), join(root, "bin", "tool");|bin/tool, sops/rules.md
const a = 1; // see sops/rules.md|sops/rules.md
EOF
  # A call over several lines.
  one_test $'join(\n  root,\n  "bin", // the scripts\n  "tool",\n);'
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  assert_equal "$output" "$one: names bin/tool, and has no apart line"
}

@test "tests/toolkit-reads takes one of the three directories named alone for an outside path, and follows any other" {
  local text paths
  small_tree
  while IFS='|' read -r text paths; do
    one_test "$text"
    run --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
    assert_equal "$text: $status $output" "$text: 1 $one: names $paths, and has no apart line"
  done <<'EOF'
join(root, "toolkits");|toolkits/
join(root, "toolkits", name);|toolkits/
join(root, "servers", "none.mjs");|servers/
run(`${root}/servers`);|servers/
run(`toolkits/${name}/lib`);|toolkits/
run("ls tests/toolkits/*.test.mjs");|tests/toolkits/
join(root, "tests", "toolkits");|tests/toolkits/
EOF
  # A directory under one of them stands for every file below it.
  one_test 'join(root, "toolkits", "kit");'
  run -0 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  echo 'run("bin/tool");' >"$tree/toolkits/kit/lib/a.mjs"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  assert_equal "$output" "$one > toolkits/kit/lib/a.mjs: names bin/tool, and has no apart line"
}

@test "tests/toolkit-reads counts nothing for a comment, a file it does not read, a path that is not there and a word that is no path" {
  local text
  small_tree
  while IFS= read -r text; do
    one_test "$text"
    run --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
    assert_equal "$text: $status $output" "$text: 0 "
  done <<'EOF'
  // see bin/tool
/* bin/tool */
const a = "bin/none.sh";
const a = "/usr/bin/env, installed in servers/";
const a = "README.md";
join(root, "..", "..");
lines.join("bin");
join(root, "servers", "node_modules", "effect");
run("$root/servers/node_modules/bin/tool");
EOF
  one_test $'/* one\n * bin/tool\n */'
  run -0 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  # A shell script's comments; a private field of a class is no comment.
  one_test 'join(root, "toolkits", "kit");'
  printf '%s\n' '#!/usr/bin/env bash' '# see bin/tool' >"$tree/toolkits/kit/run"
  run -0 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  echo '#tool = "bin/tool";' >"$tree/toolkits/kit/field.mjs"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  assert_equal "$output" "$one > toolkits/kit/field.mjs: names bin/tool, and has no apart line"
  rm "$tree/toolkits/kit/field.mjs"
  # Markdown, a lock file, an image and a font.
  echo 'bin/tool' | tee "$tree/toolkits/kit/README.md" "$tree/toolkits/kit/package-lock.json" \
    "$tree/toolkits/kit/mark.svg" >"$tree/toolkits/kit/face.woff2"
  run -0 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
}

@test "tests/toolkit-reads holds an apart line to its file's paths, and follows that file's other paths" {
  small_tree
  one_test 'import "../../toolkits/kit/lib/a.mjs";'
  printf '%s\n' 'import "../../../servers/look/server.mjs";' 'run("bin/tool"); run("bin/lib/team.sh");' >"$tree/toolkits/kit/lib/a.mjs"
  printf 'apart\ttoolkits/kit/lib/a.mjs\tbin/tool, bin/lib/team.sh\tonly run by hand\n' >>"$tree/tests/toolkit-inward"
  run -0 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  assert_equal "$output" ""
  echo 'run("sops/rules.md");' >"$tree/servers/look/server.mjs"
  run -1 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  assert_equal "$output" "$one > toolkits/kit/lib/a.mjs > servers/look/server.mjs: names sops/rules.md, and has no apart line"
}

@test "tests/toolkit-reads refuses a line of neither kind, a second line for one file, a tree with no list and a malformed command line" {
  local line
  small_tree
  while IFS= read -r line; do
    printf '# the list\n\ninward\t%s\n%b\n' "$one" "$line" >"$tree/tests/toolkit-inward"
    run --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
    assert_equal "$line: $status" "$line: 1"
    assert_contains "$output" "tests/toolkit-inward:4: "
  done <<'EOF'
outward\ttests/toolkits/one.test.mjs
inward
inward\ttoolkits/kit/lib/a.mjs
inward\ttests/toolkits/one.test.mjs
apart\ttoolkits/kit/lib/a.mjs\tbin/tool
apart\ttoolkits/kit/lib/a.mjs\tbin/tool\t
EOF
  rm "$tree/tests/toolkit-inward"
  run -2 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree"
  assert_contains "$stderr" "no $tree/tests/toolkit-inward"
  run -2 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" "$tree" more
  assert_contains "$stderr" "usage: tests/toolkit-reads [<tree>]"
  run -2 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" --list
  run -0 --separate-stderr "$REPO_ROOT/tests/toolkit-reads" --help
  assert_contains "$output" "What it cannot see"
}
