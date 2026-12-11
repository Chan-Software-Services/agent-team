#!/usr/bin/env bats
# tests/rust-tree-rules, the rules of docs/rust-core.md that the Rust tree's text can show, held
# to the fixture trees under tests/fixtures/rust-tree-rules/: a clean tree passes; a crate without
# the workspace's lints and one whose root lacks #![forbid(unsafe_code)] as its first inner
# attribute, or has no root, are named; a number of 17 digits or more under crates/ or in a .toml
# file of the root is named by its path and line, never quoted; with no argument it reads the
# checkout's own tree, which passes; and a missing tree and a malformed command line are refused.
# Each long number is built as its test runs, so no file of the repository holds one.

load helpers/common

setup() {
  sandbox
}

fixtures=$REPO_ROOT/tests/fixtures/rust-tree-rules
why="(docs/rust-core.md, Comments and unsafe)"
long="a number of 17 digits or more, which could be a real id (docs/rust-core.md, Crates and their rules)"

# A number of <n> digits, and the same with an underscore between each two.
digits() {
  local n=$1 number
  printf -v number '%*s' "$n" ''
  echo "${number// /7}"
}
underscored() {
  local number
  number=$(digits "$1" | sed 's/./_&/g')
  echo "${number#_}"
}

# A copy of the clean fixture, at $tree, for a test to write numbers into.
clean_copy() {
  tree=$BATS_TEST_TMPDIR/tree
  cp -R "$fixtures/clean" "$tree"
}

@test "a tree whose crates take the workspace's lints and forbid unsafe code passes with no output" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/clean"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a crate without [lints] workspace = true is named, a lints table of its own and workspace = false included" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/no-lints"
  assert_equal "$output" "crates/alpha/Cargo.toml: no [lints] with workspace = true, which every crate takes $why
crates/beta/Cargo.toml: no [lints] with workspace = true, which every crate takes $why
crates/gamma/Cargo.toml: no [lints] with workspace = true, which every crate takes $why"
}

@test "a root without #![forbid(unsafe_code)] first among its inner attributes, or no root, is named" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/no-forbid"
  assert_equal "$output" "crates/alpha/src/lib.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why
crates/beta/src/main.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why
crates/delta: no src/lib.rs or src/main.rs, the root that holds #![forbid(unsafe_code)] $why
crates/gamma/src/lib.rs: #![forbid(unsafe_code)] is not its first inner attribute, which every crate's root has $why"
}

@test "a number of 17 digits or more, underscores between them or not, is named by path and line in any file under crates/ and any .toml at the root, never quoted" {
  clean_copy
  mkdir -p "$tree/crates/alpha/tests/fixtures"
  printf '%s\n' 'const SHORT: u64 = 1001;' "const ID: u64 = $(digits 17);" >"$tree/crates/alpha/src/ids.rs"
  printf '%s\n' "const GROUPED: u64 = $(underscored 17);" >"$tree/crates/alpha/src/grouped.rs"
  printf '%s\n' '{}' '{}' "{\"id\": \"x$(digits 40)y\"}" >"$tree/crates/alpha/tests/fixtures/lines.jsonl"
  printf '%s\n' '[workspace]' "# $(digits 19)" >"$tree/Cargo.toml"
  printf '\0\n%s\n' "$(digits 17)" >"$tree/crates/beta/blob.bin"
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" "Cargo.toml:2: $long
crates/alpha/src/grouped.rs:1: $long
crates/alpha/src/ids.rs:2: $long
crates/alpha/tests/fixtures/lines.jsonl:3: $long
crates/beta/blob.bin:2: $long"
  assert_equal "$stderr" ""
}

@test "a number of 16 digits passes, as do a longer one in Cargo.lock and one outside crates/ and the root's .toml files" {
  clean_copy
  mkdir -p "$tree/docs"
  printf '%s\n' "const ID: u64 = $(digits 16);" "const GROUPED: u64 = $(underscored 16);" \
    "const PARTED: &str = \"$(digits 16)__$(digits 16) $(digits 16)-$(digits 16)\";" >"$tree/crates/alpha/src/ids.rs"
  echo "checksum = \"$(digits 64)\"" >"$tree/Cargo.lock"
  digits 19 >"$tree/README.md"
  digits 19 >"$tree/docs/settings.toml"
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$tree"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "with no argument it reads the checkout's own Rust tree, which passes" {
  run -0 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules"
  assert_equal "$output" ""
  assert_equal "$stderr" ""
}

@test "a tree with no crates directory and a malformed command line are refused" {
  run -1 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$BATS_TEST_TMPDIR"
  assert_contains "$stderr" "no crates directory under $BATS_TEST_TMPDIR"
  run -2 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" "$fixtures/clean" more
  assert_contains "$stderr" "usage: tests/rust-tree-rules [<tree>]"
  run -2 --separate-stderr "$REPO_ROOT/tests/rust-tree-rules" --list
}
