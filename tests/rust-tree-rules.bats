#!/usr/bin/env bats
# tests/rust-tree-rules, the crate rules of docs/rust-core.md ("Comments and unsafe") held to the
# fixture trees under tests/fixtures/rust-tree-rules/: a clean tree passes; a crate without the
# workspace's lints and one whose root lacks #![forbid(unsafe_code)] as its first inner attribute,
# or has no root, are named; with no argument it reads the checkout's own tree, which passes; and a
# missing tree and a malformed command line are refused.

load helpers/common

setup() {
  sandbox
}

fixtures=$REPO_ROOT/tests/fixtures/rust-tree-rules
why="(docs/rust-core.md, Comments and unsafe)"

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
